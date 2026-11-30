BeforeAll {
  # Save the home-related environment first, so AfterAll can restore it even if the rest of
  # BeforeAll fails (R12).
  $script:savedEnv = @{
    HOME        = $env:HOME
    USERPROFILE = $env:USERPROFILE
    APPDATA     = $env:APPDATA
  }
  $script:savedProviderHome = (Get-PSProvider FileSystem).Home

  # Stubs for commands absent on some hosts; nothing here touches PSGallery. Every command
  # that could install or change repository state is mocked BEFORE any dot-source, so a
  # broken guard in the script under test can never reach the real cmdlets.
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
  $script:installScript = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'install_powershell_modules.ps1'
  # Dot-sourcing must only define functions; the guard keeps Install-PinnedModule from running.
  . $script:installScript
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

Describe "dot-sourcing install_powershell_modules.ps1" {
  It "does not install anything or touch repository trust" {
    # Mock, dot-source and assert all in this scope so the calls the file makes are counted.
    # Install-Module, Set-PSRepository and Update-Module keep the throwing defaults from the
    # top-level BeforeAll: any call fails the test, and Should -Invoke counts them.
    Mock Write-Output     { }
    Mock Get-Module       { $null }
    . $script:installScript
    Should -Invoke Install-Module   -Times 0 -Exactly
    Should -Invoke Set-PSRepository -Times 0 -Exactly
    Should -Invoke Update-Module    -Times 0 -Exactly
  }
}

Describe "Get-ModulePin" {
  It "pins every module to a version" {
    foreach ($v in (Get-ModulePin -Unix:$true).Values) {
      { [version]$v } | Should -Not -Throw
    }
  }
  It "includes UnixTabCompletion only on the Unix list" {
    (Get-ModulePin -Unix:$true).Keys  | Should -Contain 'Microsoft.PowerShell.UnixTabCompletion'
    (Get-ModulePin -Unix:$false).Keys | Should -Not -Contain 'Microsoft.PowerShell.UnixTabCompletion'
  }
  It "no longer lists the renamed UnixCompleters module" {
    (Get-ModulePin -Unix:$true).Keys | Should -Not -Contain 'Microsoft.PowerShell.UnixCompleters'
  }
}

Describe "Install-PinnedModule" {
  BeforeEach {
    Mock Install-Module   { } -ParameterFilter { $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force -and $RequiredVersion -match '^\d+(\.\d+)+$' }
    Mock Write-Output     { }
    Mock Get-Module       { $null }
    # Default: a PowerShellGet that supports -AcceptLicense.
    Mock Get-Command { [PSCustomObject]@{ Parameters = @{ AcceptLicense = $true } } } -ParameterFilter { $Name -eq 'Install-Module' }
  }

  It "never changes PSGallery trust" {
    Install-PinnedModule
    Should -Invoke Set-PSRepository -Times 0
  }

  It "installs every module pinned, from PSGallery, for CurrentUser" {
    Install-PinnedModule
    $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
    Should -Invoke Install-Module -Times $pins.Count -Exactly
    Should -Invoke Install-Module -Times $pins.Count -Exactly -ParameterFilter {
      $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force -and
      $RequiredVersion -eq $pins[[string]$Name]
    }
  }

  It "never installs a name that is not in the pin table" {
    Install-PinnedModule
    $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
    Should -Invoke Install-Module -Times 0 -ParameterFilter { -not $pins.Contains([string]$Name) }
  }

  It "skips a module whose exact pinned version is already installed" {
    Mock Get-Module {
      [PSCustomObject]@{ Name = 'posh-git'; Version = [version]'1.1.0' }
    } -ParameterFilter { $Name -eq 'posh-git' }
    Install-PinnedModule
    Should -Invoke Install-Module -Times 0 -ParameterFilter { $Name -eq 'posh-git' }
  }

  It "installs the pin when only a different version is installed" {
    Mock Get-Module {
      [PSCustomObject]@{ Name = 'posh-git'; Version = [version]'0.7.3' }
    } -ParameterFilter { $Name -eq 'posh-git' }
    Install-PinnedModule
    Should -Invoke Install-Module -Times 1 -Exactly -ParameterFilter {
      $Name -eq 'posh-git' -and $RequiredVersion -eq '1.1.0'
    }
  }

  It "passes -AcceptLicense when Install-Module supports it" {
    Install-PinnedModule
    Should -Invoke Install-Module -Times 1 -ParameterFilter { $AcceptLicense }
    Should -Invoke Install-Module -Times 0 -ParameterFilter { -not $AcceptLicense }
  }

  It "omits -AcceptLicense when Install-Module lacks it (Windows PowerShell 5.1)" {
    Mock Get-Command { [PSCustomObject]@{ Parameters = @{} } } -ParameterFilter { $Name -eq 'Install-Module' }
    Install-PinnedModule
    $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
    Should -Invoke Install-Module -Times $pins.Count -Exactly -ParameterFilter { -not $AcceptLicense }
  }
}

Describe "Install-PinnedModule failures (R22)" {
  BeforeEach {
    Mock Install-Module   { } -ParameterFilter { $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force -and $RequiredVersion -match '^\d+(\.\d+)+$' }
    Mock Write-Output     { }
    Mock Get-Module       { $null }
    Mock Get-Command { [PSCustomObject]@{ Parameters = @{ AcceptLicense = $true } } } -ParameterFilter { $Name -eq 'Install-Module' }
  }

  It "continues after a failed module, installs the rest and names the failure" {
    Mock Install-Module { throw 'gallery down' } -ParameterFilter { $Name -eq 'posh-git' -and $RequiredVersion -match '^\d+(\.\d+)+$' }
    $pins = Get-ModulePin -Unix:($IsLinux -or $IsMacOS)
    { Install-PinnedModule } | Should -Throw -ExpectedMessage 'failed to install module(s): posh-git'
    Should -Invoke Install-Module -Times $pins.Count -Exactly
  }

  It "names every failed module, in pin order" {
    Mock Install-Module { throw 'gallery down' } -ParameterFilter { $Name -in @('posh-git', 'Az') -and $RequiredVersion -match '^\d+(\.\d+)+$' }
    $thrown = $null
    try { Install-PinnedModule } catch { $thrown = $_.Exception.Message }
    $names = @('Az', 'posh-git') | Where-Object { (Get-ModulePin -Unix:($IsLinux -or $IsMacOS)).Contains($_) }
    $thrown | Should -Be ('failed to install module(s): ' + ($names -join ', '))
  }

  It "passes -ErrorAction Stop to Install-Module" {
    Mock Install-Module { if ($ErrorActionPreference -ne 'Stop') { throw 'not Stop' } } -ParameterFilter { $RequiredVersion -match '^\d+(\.\d+)+$' }
    { Install-PinnedModule } | Should -Not -Throw
  }

  It "does not throw when every module installs" {
    { Install-PinnedModule } | Should -Not -Throw
  }
}

Describe "install_powershell_modules.ps1 exit codes (R22)" {
  It "exits 0 when every module installs" {
    $r = Invoke-ModuleScriptChild -Script $script:installScript -FixtureRoot (Join-Path $TestDrive 'child-ok')
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 0
  }
  It "exits 1 and names the failed module when one install fails" {
    $r = Invoke-ModuleScriptChild -Script $script:installScript -FixtureRoot (Join-Path $TestDrive 'child-fail') -FailNames 'posh-git'
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'failed to install module\(s\): posh-git'
  }
}
