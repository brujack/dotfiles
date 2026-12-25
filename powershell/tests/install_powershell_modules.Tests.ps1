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

Describe "Remove-OldModuleVersion" {
  BeforeAll {
    # Create <root>/<name>/<version> as PowerShellGet leaves it. -Needs goes into the manifest,
    # -InfoNeeds into PSGetModuleInfo.xml, which is where Az keeps its exact list.
    function script:New-FakeModule {
      param([string]$Name, [string]$Version, [string]$Needs = '', [object[]]$InfoNeeds = @())
      $dir = Join-Path $script:root $Name -AdditionalChildPath $Version
      $null = New-Item -ItemType Directory -Path $dir -Force
      Set-Content -LiteralPath (Join-Path $dir "$Name.psd1") -Value "@{ ModuleVersion = '$Version'; RequiredModules = @($Needs) }"
      $info = Join-Path $dir 'PSGetModuleInfo.xml'
      [PSCustomObject]@{ Name = $Name; Dependencies = $InfoNeeds } | Export-Clixml -LiteralPath $info
      # Install-Module hides this file on Windows and macOS; Linux has no such attribute.
      if (-not $IsLinux) { (Get-Item -LiteralPath $info -Force).Attributes = 'Hidden' }
    }
    function script:Get-Left {
      param([string]$Name)
      (Get-ChildItem -LiteralPath (Join-Path $script:root $Name) | Sort-Object Name).Name -join ' '
    }
  }
  BeforeEach {
    $script:root = Join-Path $TestDrive ([guid]::NewGuid())
    $null = New-Item -ItemType Directory -Path $script:root
    Mock Write-Warning { }
  }
  It "keeps only the newest version, compared as numbers" {
    '1.9.0', '1.10.0', '1.2.3' | ForEach-Object { New-FakeModule -Name 'Solo' -Version $_ }
    New-FakeModule -Name 'Single' -Version '0.1'
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Solo'   | Should -Be '1.10.0'
    Get-Left 'Single' | Should -Be '0.1'
  }
  It "keeps the version dotfiles pins, for user, Unix and test modules, beside a newer one" {
    $unix = 'Microsoft.PowerShell.UnixTabCompletion'
    $unixPin = (Get-ModulePin -Unix:$true)[$unix]
    $unixPin, '0.0.1', '99.0.0' | ForEach-Object { New-FakeModule -Name $unix -Version $_ }
    $pin = (Get-ModulePin -Unix:$true)['posh-git']
    $pin, '0.0.1', '99.0.0' | ForEach-Object { New-FakeModule -Name 'posh-git' -Version $_ }
    $data = Import-PowerShellDataFile -LiteralPath (Join-Path (Split-Path -Parent $script:installScript) 'powershell_module_pins.psd1')
    $data.Test['Pester'], '0.0.1', '99.0.0' | ForEach-Object { New-FakeModule -Name 'Pester' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left $unix      | Should -Be "$unixPin 99.0.0"
    Get-Left 'posh-git' | Should -Be "$pin 99.0.0"
    Get-Left 'Pester'   | Should -Be "$($data.Test['Pester']) 99.0.0"
  }
  It "keeps an exact version that PSGetModuleInfo.xml names when the manifest names none, as Az does" {
    New-FakeModule -Name 'Meta' -Version '11.2.0' -InfoNeeds @([ordered]@{ Name = 'Part'; RequiredVersion = '6.13.0' })
    '6.2.0', '6.13.0', '6.14.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '6.13.0 6.14.0'
  }
  It "keeps an exact version that the manifest names" {
    New-FakeModule -Name 'Meta' -Version '1.0' -Needs "@{ ModuleName = 'Part'; RequiredVersion = '1.0' }, 'Other'"
    '1.0', '2.0', '3.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Other' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part'  | Should -Be '1.0 3.0'
    Get-Left 'Other' | Should -Be '2.0'
  }
  It "keeps the newest version inside a range, from either file" {
    New-FakeModule -Name 'A' -Version '1.0' -Needs "@{ ModuleName = 'Part'; ModuleVersion = '1.0'; MaximumVersion = '2.5' }"
    New-FakeModule -Name 'B' -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; MinimumVersion = '1.0'; MaximumVersion = '1.5' })
    '1.0', '1.5', '2.0', '2.5', '3.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '1.5 2.5 3.0'
  }
  It "keeps every version of a module whose need it cannot turn into plain versions: <Case>" -ForEach @(
    @{ Case = 'PSResourceGet range'; Need = @{ Name = 'Part'; VersionRange = '[1.0, 1.0]' } }
    @{ Case = 'prerelease exact';    Need = @{ Name = 'Part'; RequiredVersion = '1.0.0-beta' } }
    @{ Case = 'wildcard maximum';    Need = @{ Name = 'Part'; MaximumVersion = '1.*' } }
    @{ Case = 'unknown minimum';     Need = @{ Name = 'Part'; MinimumVersion = 'one' } }
  ) {
    New-FakeModule -Name 'Meta' -Version '1.0' -InfoNeeds @($Need)
    '1.0', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Solo' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '1.0 1.5 2.0'
    Get-Left 'Solo' | Should -Be '2.0'
  }
  It "reads the manifest of a hand-copied module without a version folder, and one named in another case" {
    $null = New-Item -ItemType Directory -Path (Join-Path $script:root 'Hand')
    Set-Content -LiteralPath (Join-Path $script:root 'Hand/hand.psd1') -Value "@{ RequiredModules = @(@{ ModuleName = 'Part'; RequiredVersion = '1.0' }) }"
    '1.0', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '1.0 2.0'
  }
  It "keeps the newest complete version when a newer one is only half installed: missing <Missing>" -ForEach @(
    @{ Missing = 'Part.psd1' }, @{ Missing = 'PSGetModuleInfo.xml' }
  ) {
    '1.0', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-Item -LiteralPath (Join-Path $script:root 'Part' -AdditionalChildPath '2.0', $Missing) -Force
    New-FakeModule -Name 'Meta' -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; MinimumVersion = '1.0' })
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '1.5 2.0'
  }
  It "does not let a half-installed version stand in for a complete one" {
    # No module needs Half, so only the newest rule can keep 1.5.
    '1.0', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Half' -Version $_ }
    Remove-Item -LiteralPath (Join-Path $script:root 'Half/2.0/Half.psd1')
    # Part 3.0 is the newest, so only the need of Meta can keep 1.5.
    '1.0', '1.5', '2.0', '3.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-Item -LiteralPath (Join-Path $script:root 'Part/2.0/Part.psd1')
    New-FakeModule -Name 'Meta' -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; MinimumVersion = '1.0'; MaximumVersion = '2.5' })
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Half' | Should -Be '1.5 2.0'
    Get-Left 'Part' | Should -Be '1.5 2.0 3.0'
  }
  It "counts a range's own limits as inside it" {
    New-FakeModule -Name 'A' -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; MinimumVersion = '1.5'; MaximumVersion = '1.6' })
    New-FakeModule -Name 'B' -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; MinimumVersion = '1.1'; MaximumVersion = '1.2' })
    '1.0', '1.2', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '1.2 1.5 2.0'
  }
  It "ends when two modules need each other" {
    New-FakeModule -Name 'A' -Version '1.0' -InfoNeeds @(@{ Name = 'B'; RequiredVersion = '1.0' })
    New-FakeModule -Name 'B' -Version '1.0' -InfoNeeds @(@{ Name = 'A'; RequiredVersion = '1.0' })
    '2.0', '3.0' | ForEach-Object { New-FakeModule -Name 'A' -Version $_; New-FakeModule -Name 'B' -Version $_ }
    New-FakeModule -Name 'Top' -Version '1.0' -InfoNeeds @(@{ Name = 'A'; RequiredVersion = '1.0' })
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'A' | Should -Be '1.0 3.0'
    Get-Left 'B' | Should -Be '1.0 3.0'
  }
  It "keeps a version folder that Install-Module did not make, and what it needs" {
    # A flat module whose own data folders look like versions, and a hand-copied old version.
    $null = New-Item -ItemType Directory -Path (Join-Path $script:root 'Flat/4.0'), (Join-Path $script:root 'Flat/6.0')
    Set-Content -LiteralPath (Join-Path $script:root 'Flat/Flat.psd1') -Value "@{ RequiredModules = @(@{ ModuleName = 'Part'; RequiredVersion = '1.0' }) }"
    New-FakeModule -Name 'Copied' -Version '1.0' -Needs "@{ ModuleName = 'Part'; RequiredVersion = '1.5' }"
    Remove-Item -LiteralPath (Join-Path $script:root 'Copied/1.0/PSGetModuleInfo.xml') -Force
    New-FakeModule -Name 'Copied' -Version '2.0'
    '1.0', '1.5', '1.7', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Flat'   | Should -Be '4.0 6.0 Flat.psd1'
    Get-Left 'Copied' | Should -Be '1.0 2.0'
    Get-Left 'Part'   | Should -Be '1.0 1.5 2.0'
  }
  It "keeps <_> modules and versions, and what they need" -ForEach @(
    if ($IsLinux -or $IsMacOS) { 'SymbolicLink' } else { 'SymbolicLink', 'Junction' }
  ) {
    $dev = Join-Path $TestDrive "dev-$([guid]::NewGuid())"
    $null = New-Item -ItemType Directory -Path "$dev/Mod/1.0", "$dev/Mod/2.0", "$dev/Ver"
    Set-Content -LiteralPath "$dev/Mod/1.0/Mod.psd1" -Value "@{ RequiredModules = @(@{ ModuleName = 'Part'; RequiredVersion = '1.0' }) }"
    Set-Content -LiteralPath "$dev/Mod/2.0/Mod.psd1" -Value '@{ }'
    # Complete installs behind the links, so that being a link is all that protects them.
    'Mod/1.0', 'Mod/2.0', 'Ver' | ForEach-Object { [PSCustomObject]@{ Dependencies = @() } | Export-Clixml -LiteralPath "$dev/$_/PSGetModuleInfo.xml" }
    Set-Content -LiteralPath "$dev/Ver/Tool.psd1" -Value "@{ RequiredModules = @(@{ ModuleName = 'Part'; RequiredVersion = '1.5' }) }"
    $null = New-Item -ItemType $_ -Path (Join-Path $script:root 'Mod') -Target (Join-Path $dev 'Mod')
    New-FakeModule -Name 'Tool' -Version '2.0'
    $null = New-Item -ItemType $_ -Path (Join-Path $script:root 'Tool/0.5') -Target (Join-Path $dev 'Ver')
    '1.0', '1.5', '1.7', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Test-Path "$dev/Mod/1.0/Mod.psd1" | Should -BeTrue
    Test-Path (Join-Path $script:root 'Tool/0.5/Tool.psd1') | Should -BeTrue
    Get-Left 'Part' | Should -Be '1.0 1.5 2.0'
  }
  It "reads the needs of a hidden module" {
    $name = if ($IsLinux -or $IsMacOS) { '.Hidden' } else { 'Hidden' }
    New-FakeModule -Name $name -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; RequiredVersion = '1.0' })
    if (-not ($IsLinux -or $IsMacOS)) { (Get-Item -LiteralPath (Join-Path $script:root $name)).Attributes = 'Directory,Hidden' }
    '1.0', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Part' | Should -Be '1.0 2.0'
  }
  It "removes nothing and warns when a folder cannot be listed: <Folder>" -Skip:(-not ($IsLinux -or $IsMacOS) -or (id -u) -eq 0) -ForEach @(
    @{ Folder = 'Closed' }, @{ Folder = 'Closed/1.0' }
  ) {
    New-FakeModule -Name 'Closed' -Version '1.0' -InfoNeeds @(@{ Name = 'Part'; RequiredVersion = '1.0' })
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Part' -Version $_ }
    $closed = Join-Path $script:root $Folder
    try {
      chmod 000 $closed
      Remove-OldModuleVersion -Root $script:root
    } finally { chmod 700 $closed }
    Get-Left 'Part' | Should -Be '1.0 2.0'
    Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like 'No old module version is removed*' }
  }
  It "follows the needs of a version it kept only because another module needs it" {
    New-FakeModule -Name 'Top' -Version '1.0' -InfoNeeds @(@{ Name = 'Mid'; RequiredVersion = '1.0' })
    New-FakeModule -Name 'Mid' -Version '1.0' -InfoNeeds @(@{ Name = 'Low'; RequiredVersion = '1.0' })
    New-FakeModule -Name 'Mid' -Version '2.0'
    '1.0', '1.5', '2.0' | ForEach-Object { New-FakeModule -Name 'Low' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Mid' | Should -Be '1.0 2.0'
    Get-Left 'Low' | Should -Be '1.0 2.0'
  }
  It "ignores the needs of a version it removes" {
    New-FakeModule -Name 'Top' -Version '1.0' -InfoNeeds @(@{ Name = 'Low'; RequiredVersion = '1.0' })
    New-FakeModule -Name 'Top' -Version '2.0'
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Low' -Version $_ }
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Low' | Should -Be '2.0'
  }
  It "removes nothing and warns when it cannot read the <File> of a version it keeps" -ForEach @(
    @{ File = 'Broken.psd1' }, @{ File = 'PSGetModuleInfo.xml' }
  ) {
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Solo' -Version $_ }
    New-FakeModule -Name 'Broken' -Version '1.0'
    Set-Content -LiteralPath (Join-Path $script:root 'Broken' -AdditionalChildPath '1.0', $File) -Value '@{ not closed <' -Force
    Remove-OldModuleVersion -Root $script:root
    Get-Left 'Solo' | Should -Be '1.0 2.0'
    Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Broken 1.0*' }
  }
  It "leaves files, links and folders that are not a plain version alone" {
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Solo' -Version $_ }
    $null = New-Item -ItemType Directory -Path (Join-Path $script:root 'Solo/en-US'), (Join-Path $script:root 'Flat')
    # A complete copy kept by hand under a name that is not a version.
    Copy-Item -LiteralPath (Join-Path $script:root 'Solo/1.0') -Destination (Join-Path $script:root 'Solo/1.0-saved') -Recurse -Force
    Set-Content -LiteralPath (Join-Path $script:root 'Flat/Flat.psm1') -Value ''
    if ($IsLinux -or $IsMacOS) {
      $away = Join-Path $TestDrive "away-$([guid]::NewGuid())"
      $null = New-Item -ItemType Directory -Path $away
      $null = New-Item -ItemType SymbolicLink -Path (Join-Path $script:root 'Solo/0.5') -Target $away
    }
    Remove-OldModuleVersion -Root $script:root
    Test-Path (Join-Path $script:root 'Solo/1.0')       | Should -BeFalse
    Test-Path (Join-Path $script:root 'Solo/en-US')     | Should -BeTrue
    Test-Path (Join-Path $script:root 'Solo/1.0-saved') | Should -BeTrue
    Test-Path (Join-Path $script:root 'Flat/Flat.psm1') | Should -BeTrue
    if ($IsLinux -or $IsMacOS) { Test-Path (Join-Path $script:root 'Solo/0.5') | Should -BeTrue }
  }
  It "warns and goes on when one folder cannot be removed" {
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Aaa' -Version $_; New-FakeModule -Name 'Bbb' -Version $_ }
    $script:locked = Join-Path $script:root 'Aaa' -AdditionalChildPath '1.0'
    Mock Remove-Item {
      if ($LiteralPath -eq $script:locked) { throw 'in use' }
      [System.IO.Directory]::Delete([string]$LiteralPath, $true)
    }
    { Remove-OldModuleVersion -Root $script:root } | Should -Not -Throw
    Get-Left 'Aaa' | Should -Be '1.0 2.0'
    Get-Left 'Bbb' | Should -Be '2.0'
    Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Aaa 1.0*in use*' }
  }
  It "warns when the system refuses the removal" -Skip:(-not ($IsLinux -or $IsMacOS) -or (id -u) -eq 0) {
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Solo' -Version $_ }
    $module = Join-Path $script:root 'Solo'
    try {
      chmod 500 $module "$module/1.0"
      Remove-OldModuleVersion -Root $script:root
    } finally { chmod 700 $module "$module/1.0" }
    Get-Left 'Solo' | Should -Be '1.0 2.0'
    Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like 'Could not remove old module version Solo 1.0*' }
  }
  It "removes nothing with -WhatIf, and accepts a folder that does not exist" {
    '1.0', '2.0' | ForEach-Object { New-FakeModule -Name 'Solo' -Version $_ }
    Remove-OldModuleVersion -Root $script:root -WhatIf
    Get-Left 'Solo' | Should -Be '1.0 2.0'
    Remove-OldModuleVersion -Root (Join-Path $script:root 'absent')
    Should -Invoke Write-Warning -Times 0 -Exactly
  }
}

Describe "Get-UserModuleRoot" {
  It "is the folder PowerShell itself puts first in PSModulePath" {
    $saved = $env:DOTFILES_PS_MODULES
    try {
      $env:DOTFILES_PS_MODULES = $null
      # A fresh child, because this process may have been started with another PSModulePath.
      $first = & (Join-Path $PSHOME 'pwsh') -NoProfile -Command '$env:PSModulePath.Split([System.IO.Path]::PathSeparator)[0]'
      Get-UserModuleRoot | Should -Be $first
    } finally { $env:DOTFILES_PS_MODULES = $saved }
  }
  It "honours DOTFILES_PS_MODULES and says so, because that folder is deleted from" {
    Mock Write-Warning { }
    Get-UserModuleRoot | Should -Be $env:DOTFILES_PS_MODULES
    Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like "*DOTFILES_PS_MODULES*$env:DOTFILES_PS_MODULES*" }
  }
}
