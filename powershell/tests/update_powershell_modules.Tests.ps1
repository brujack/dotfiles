BeforeAll {
  # Save the home-related environment first, so AfterAll can restore it even if the rest of
  # BeforeAll fails (R12).
  $script:savedEnv = @{
    HOME        = $env:HOME
    USERPROFILE = $env:USERPROFILE
    APPDATA     = $env:APPDATA
    DOTFILES_PS_MODULES = $env:DOTFILES_PS_MODULES
  }
  # Remove-OldModuleVersion deletes: no test may reach the real module folder.
  $env:DOTFILES_PS_MODULES = Join-Path ([System.IO.Path]::GetTempPath()) "no-modules-$PID"
  $script:savedProviderHome = (Get-PSProvider FileSystem).Home

  # Every command that could install or change repository state is stubbed if absent and
  # mocked BEFORE any dot-source or script run.
  foreach ($name in @('Install-Module', 'Update-Module', 'Save-Module', 'Set-PSRepository', 'Install-PSResource')) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force, [switch]$AcceptLicense) }
    }
  }
  # Fail closed: these throw unless a test mocks them with a -ParameterFilter that matches
  # the call. An unfiltered inner mock would replace these defaults, so inner mocks of
  # Install-Module must always be filtered, and Update-Module and Set-PSRepository are never
  # mocked again (a call to either is a failure).
  Mock Install-Module   { throw "unmocked call: Install-Module $args" }
  Mock Update-Module    { throw "unmocked call: Update-Module $args" }
  Mock Set-PSRepository { throw "unmocked call: Set-PSRepository $args" }
  Mock Save-Module      { throw "unmocked call: Save-Module $args" }
  Mock Install-PSResource { throw "unmocked call: Install-PSResource $args" }
  Mock Write-Output { }
  Mock Get-Module   { $null }
  # Only to get Get-ModulePin; the guard stops it installing anything.
  . (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'install_powershell_modules.ps1')
  $script:updateScript = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'update_powershell_modules.ps1'
  # Run a module script in a child pwsh whose HOME, USERPROFILE, PSModulePath and Documents sit
  # on a fixture. Install-Module and Get-Module are replaced by functions defined in the child
  # BEFORE the script runs, so the child can never reach PSGallery or the real module store.
  # -FailNames lists the modules whose fake install throws. Bounded by a timeout; an overrun
  # child is killed by PID (only the one started here).
  function global:Invoke-ModuleScriptChild {
    param([string]$Script, [string]$FixtureRoot, [string[]]$FailNames = @(), [int]$TimeoutSeconds = 90)
    $fxHome = Join-Path $FixtureRoot 'home'
    $fxModules = Join-Path $FixtureRoot 'modules'
    $fxDocs = Join-Path $FixtureRoot 'documents'
    $null = New-Item -ItemType Directory -Path $fxHome, $fxModules, $fxDocs -Force
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $failList = ($FailNames | ForEach-Object { & $q $_ }) -join ','
    $fake = 'function Install-Module { [CmdletBinding()] param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force, [switch]$AcceptLicense) if (@(' + $failList + ') -contains $Name) { throw "fake failure for $Name" } }; ' +
      'function Get-Module { [CmdletBinding()] param($Name, [switch]$ListAvailable) }; ' +
      'function Update-Module { throw "unmocked call: Update-Module" }; function Set-PSRepository { throw "unmocked call: Set-PSRepository" }; ' +
      'function Save-Module { throw "unmocked call: Save-Module" }; function Install-PSResource { throw "unmocked call: Install-PSResource" }; '
    $command = $fake + '$env:PSModulePath = ' + (& $q $fxModules) + '; & ' + (& $q $Script) + '; exit $LASTEXITCODE'
    $psi = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'pwsh'))
    foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', $command)) { $psi.ArgumentList.Add($a) }
    $psi.WorkingDirectory = $fxHome
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.Environment['HOME'] = $fxHome
    $psi.Environment['USERPROFILE'] = $fxHome
    $psi.Environment['DOTFILES_PS_DOCUMENTS'] = $fxDocs
    $psi.Environment['PSModulePath'] = $fxModules
    $psi.Environment['DOTFILES_PS_MODULES'] = $fxModules
    foreach ($xdg in @('XDG_DATA_HOME', 'XDG_CONFIG_HOME', 'XDG_CACHE_HOME')) {
      $psi.Environment[$xdg] = Join-Path $fxHome $xdg
    }
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.StandardInput.Close()
    $stdout = $proc.StandardOutput.ReadToEndAsync()
    $stderr = $proc.StandardError.ReadToEndAsync()
    $timedOut = -not $proc.WaitForExit($TimeoutSeconds * 1000)
    if ($timedOut) { $proc.Kill($true); $proc.WaitForExit() }
    [PSCustomObject]@{ ExitCode = $proc.ExitCode; TimedOut = $timedOut; Output = ($stdout.Result + $stderr.Result) }
  }
}

AfterAll {
  Remove-Item -LiteralPath 'function:Invoke-ModuleScriptChild' -ErrorAction SilentlyContinue
  if ($null -ne $script:savedEnv) {
    foreach ($name in $script:savedEnv.Keys) {
      if ($null -eq $script:savedEnv[$name]) {
        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
      } else {
        Set-Item -LiteralPath "Env:$name" -Value $script:savedEnv[$name]
      }
    }
    (Get-PSProvider FileSystem).Home = $script:savedProviderHome
  }
}

Describe "update_powershell_modules.ps1" {
  BeforeEach {
    Mock Install-Module   { } -ParameterFilter { $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force -and $RequiredVersion -match '^\d+(\.\d+)+$' }
    Mock Write-Output     { }
    Mock Get-Module       { $null }
  }

  It "never calls Update-Module, which would move modules past the pins" {
    & $script:updateScript
    Should -Invoke Update-Module -Times 0
  }

  It "enforces the pins by installing each pinned module" {
    & $script:updateScript
    $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
    Should -Invoke Install-Module -Times $pins.Count -Exactly -ParameterFilter {
      $RequiredVersion -eq $pins[[string]$Name]
    }
  }

  It "does nothing when every pinned version is already installed" {
    Mock Get-Module {
      $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
      [PSCustomObject]@{ Name = $Name; Version = [version]$pins[[string]$Name] }
    }
    & $script:updateScript
    Should -Invoke Install-Module -Times 0
  }

  It "removes old module versions after a good update, and none when an install failed" {
    $fixture = Join-Path $TestDrive 'prune'
    $old = Join-Path $fixture 'modules' -AdditionalChildPath 'Solo', '1.0'
    $new = Join-Path $fixture 'modules' -AdditionalChildPath 'Solo', '2.0'
    $null = New-Item -ItemType Directory -Path $old, $new
    # The two files that make a version complete.
    $old, $new | ForEach-Object {
      Set-Content -LiteralPath (Join-Path $_ 'Solo.psd1') -Value '@{ }'
      [PSCustomObject]@{ Dependencies = @() } | Export-Clixml -LiteralPath (Join-Path $_ 'PSGetModuleInfo.xml')
    }
    $r = Invoke-ModuleScriptChild -Script $script:updateScript -FixtureRoot $fixture -FailNames 'posh-git'
    $r.ExitCode | Should -Be 1
    Test-Path $old | Should -BeTrue
    $r = Invoke-ModuleScriptChild -Script $script:updateScript -FixtureRoot $fixture
    $r.ExitCode | Should -Be 0 -Because $r.Output
    Test-Path $old | Should -BeFalse
    Test-Path $new | Should -BeTrue
  }
  It "never changes PSGallery trust" {
    & $script:updateScript
    Should -Invoke Set-PSRepository -Times 0
  }
}

Describe "update_powershell_modules.ps1 exit codes (R22)" {
  It "exits 0 when every module installs" {
    $r = Invoke-ModuleScriptChild -Script $script:updateScript -FixtureRoot (Join-Path $TestDrive 'child-ok')
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 0
  }
  It "exits 1 and names the failed module when one install fails" {
    $r = Invoke-ModuleScriptChild -Script $script:updateScript -FixtureRoot (Join-Path $TestDrive 'child-fail') -FailNames 'posh-git'
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'failed to install module\(s\): posh-git'
  }
}
