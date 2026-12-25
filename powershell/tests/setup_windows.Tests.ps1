BeforeAll {
  # Save the home-related environment first, so AfterAll can restore it even if the rest of
  # BeforeAll fails (R12).
  $script:savedEnv = @{
    HOME        = $env:HOME
    USERPROFILE = $env:USERPROFILE
    APPDATA     = $env:APPDATA
  }
  $script:savedProviderHome = (Get-PSProvider FileSystem).Home

  # Stub commands that don't exist on macOS so dot-sourcing and mocking work. The ones this
  # file defines are recorded and removed again in AfterAll.
  $script:stubbedNames = @('Get-WindowsOptionalFeature', 'Enable-WindowsOptionalFeature',
    'Set-NetFirewallProfile', 'Get-NetFirewallProfile', 'Install-Module', 'Update-Module',
    'Set-PSRepository', 'New-ScheduledTaskAction', 'New-ScheduledTaskTrigger',
    'New-ScheduledTaskPrincipal', 'New-ScheduledTaskSettingsSet', 'Register-ScheduledTask') | Where-Object { -Not (Get-Command $_ -ErrorAction SilentlyContinue) }
  if (-Not (Get-Command Get-WindowsOptionalFeature -ErrorAction SilentlyContinue)) {
    function global:Get-WindowsOptionalFeature { [CmdletBinding()] param([switch]$Online, [string]$FeatureName) }
  }
  if (-Not (Get-Command Enable-WindowsOptionalFeature -ErrorAction SilentlyContinue)) {
    function global:Enable-WindowsOptionalFeature { [CmdletBinding()] param([switch]$Online, [string]$FeatureName, [switch]$NoRestart, [switch]$All) }
  }
  if (-Not (Get-Command Set-NetFirewallProfile -ErrorAction SilentlyContinue)) {
    function global:Set-NetFirewallProfile {
      # Stub of the real cmdlet: its parameter is named Profile and the production call binds it by that name.
      [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidAssignmentToAutomaticVariable', '', Justification='Stub mirrors the real cmdlet parameter name Profile')]
      [CmdletBinding()]
      param([string[]]$Profile, [string]$Enabled)
    }
  }
  if (-Not (Get-Command Get-NetFirewallProfile -ErrorAction SilentlyContinue)) {
    function global:Get-NetFirewallProfile {
      [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidAssignmentToAutomaticVariable', '', Justification='Stub mirrors the real cmdlet parameter name Profile')]
      [CmdletBinding()]
      param([string[]]$Profile)
    }
  }
  foreach ($name in @('Install-Module', 'Update-Module', 'Set-PSRepository')) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force) }
    }
  }
  # ScheduledTasks module cmdlets exist only on Windows; stubs carry the parameters production binds.
  if (-Not (Get-Command New-ScheduledTaskAction -ErrorAction SilentlyContinue)) {
    function global:New-ScheduledTaskAction { [CmdletBinding()] param([string]$Execute, [string]$Argument) }
  }
  if (-Not (Get-Command New-ScheduledTaskTrigger -ErrorAction SilentlyContinue)) {
    function global:New-ScheduledTaskTrigger { [CmdletBinding()] param([switch]$AtStartup) }
  }
  if (-Not (Get-Command New-ScheduledTaskPrincipal -ErrorAction SilentlyContinue)) {
    function global:New-ScheduledTaskPrincipal { [CmdletBinding()] param([string]$UserId, [string]$LogonType) }
  }
  if (-Not (Get-Command New-ScheduledTaskSettingsSet -ErrorAction SilentlyContinue)) {
    function global:New-ScheduledTaskSettingsSet { [CmdletBinding()] param([switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries) }
  }
  if (-Not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
    function global:Register-ScheduledTask { [CmdletBinding()] param([string]$TaskName, $Action, $Trigger, $Principal, $Settings, [switch]$Force) }
  }
  # Native commands are shadowed by throwing global functions, always: a function outranks an
  # Application or ExternalScript (npm.ps1) in command resolution, and Pester cannot mock
  # those, so a missed mock could otherwise reach the real binary. The Mocks below wrap these.
  function global:choco        { throw "unmocked call: choco $args" }
  function global:wsl          { throw "unmocked call: wsl $args" }
  function global:shutdown.exe { throw "unmocked call: shutdown.exe $args" }
  function global:git          { throw "unmocked call: git $args" }
  function global:npm          { throw "unmocked call: npm $args" }
  . "$PSScriptRoot/../setup_windows.ps1"

  # Home guard (R9): every function below resolves its paths through Get-DotfilesHome and
  # $env:APPDATA, so both are moved into TestDrive before any test runs and the file refuses to
  # run otherwise. AfterAll restores APPDATA.
  # Compared as resolved paths, so 'TestDrive/..' and sibling prefixes are refused; an
  # unresolvable path fails closed.
  # Expected paths are built exactly as production builds them: one Join-Path per segment,
  # so a literal "/" never stands in for the platform separator.
  function Join-Segment {
    param([string]$Base, [string]$Rest)
    $p = $Base
    foreach ($part in ($Rest -split '/')) { $p = Join-Path $p $part }
    $p
  }
  function Test-UnderTestDrive {
    param([string]$Path)
    try {
      $td = [IO.Path]::GetFullPath($TestDrive)
      $full = [IO.Path]::GetFullPath($Path)
    } catch { return $false }
    $full -eq $td -or $full.StartsWith($td + [IO.Path]::DirectorySeparatorChar)
  }
  function Assert-TestDriveHome {
    if (-not ((Test-UnderTestDrive (Get-DotfilesHome)) -and (Test-UnderTestDrive $env:APPDATA) -and
          (Test-UnderTestDrive $script:DocumentsOverride))) {
      throw 'real-effect tests refuse a home, AppData or Documents outside TestDrive'
    }
  }
  $script:DotfilesHomeOverride = Join-Path $TestDrive 'home'
  $env:APPDATA = Join-Path $TestDrive 'appdata'
  $script:DocumentsOverride = Join-Path $TestDrive 'documents'
  Assert-TestDriveHome
  # Not cruncher: a test that runs the real Invoke-DotfilesSetup must never reach the sshd or WSL steps.
  $script:ComputerNameOverride = 'test-host'
  $script:WslConfigPathOverride = Join-Path $TestDrive 'wslconfig-guard'
  $script:aiConfigPath = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config'

  # Writes a key-file fixture: openssh-key-v1 magic, then the big-endian length-prefixed cipher
  # name, base64-wrapped between the armour lines. No real key material (R21 needs only the header).
  function New-SshKeyFileFixture {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Test helper writing only the path it is given, under TestDrive')]
    param([string]$Path, [string]$Cipher = 'none')
    $cipherBytes = [Text.Encoding]::ASCII.GetBytes($Cipher)
    $length = [byte[]]@(0, 0, 0, [byte]$cipherBytes.Length)
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0") + $length + $cipherBytes + [byte[]](1..16)
    $b64 = [Convert]::ToBase64String($body)
    Set-Content -LiteralPath $Path -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), $b64, ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
  }

  # Real-effect helpers. Every one re-checks the TestDrive guard before it deletes or writes
  # anything, so a stray override fails before a single path under it is touched.
  function Reset-TestHome {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Test helper guarded by Assert-TestDriveHome; there is no -WhatIf semantics to honour')]
    param()
    Assert-TestDriveHome
    foreach ($root in @((Get-DotfilesHome), $env:APPDATA, $script:DocumentsOverride)) {
      if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
      $null = New-Item -ItemType Directory -Path $root
    }
  }
  function New-ConfigFixture {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Test helper writing only under the TestDrive home; there is no -WhatIf semantics to honour')]
    param()
    Reset-TestHome
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config'
    foreach ($d in @('.claude/skills', '.claude/commands', '.claude/standards', '.cursor/rules',
        '.cursor/skills-cursor', '.cursor/User/snippets', '../dotfiles')) {
      $null = New-Item -ItemType Directory -Path (Join-Path $ai $d) -Force
    }
    foreach ($f in @('.claude/settings.json', '.claude/CLAUDE.md', '.cursor/User/settings.json', '.cursor/User/keybindings.json')) {
      Set-Content -LiteralPath (Join-Path $ai $f) -Value "fixture $f"
    }
    Set-Content -LiteralPath (Join-Segment $ai '../dotfiles/.gitconfig_windows') -Value 'windows gitconfig'
  }
  # Links of a directory that this platform really creates: junctions only exist on Windows.
  function Get-RealLink {
    param([string]$Path)
    $types = if ($IsWindows) { @('SymbolicLink', 'Junction') } else { @('SymbolicLink') }
    @(Get-ChildItem -LiteralPath $Path -Force -Recurse | Where-Object { $_.LinkType -in $types })
  }

  # The default mocks below shadow the COM wrappers, so keep their real bodies for the
  # "COM update wrappers" tests, which exercise them.
  $global:RealUpdateWrapper = @{
    'Get-UpdateSearcher'  = ${function:Get-UpdateSearcher}
    'Get-UpdateSession'   = ${function:Get-UpdateSession}
    'Get-UpdateInstaller' = ${function:Get-UpdateInstaller}
  }

  # Update-PowerShellModule is mocked below, so keep its real body for its own test.
  $global:RealUpdatePowerShellModule = ${function:Update-PowerShellModule}
  $global:RealInvokeDotfilesSetup = ${function:Invoke-DotfilesSetup}
  $global:RealInvokeDotfilesUpdate = ${function:Invoke-DotfilesUpdate}
  # Invoke-SshKeygen is mocked below, so keep its real body for its own test.
  $global:RealInvokeSshKeygen = ${function:Invoke-SshKeygen}
  # Invoke-Gh is mocked below, so keep its real body for its own test.
  $global:RealInvokeGh = ${function:Invoke-Gh}

  # Fail closed: every command that changes the machine throws unless a test mocks it with a
  # -ParameterFilter that matches the call. An unfiltered inner mock would replace these
  # defaults, so inner mocks of these commands must always be filtered. The Get-Update*
  # wrappers are script functions, so they are mocked here, after the dot-source.
  Mock choco                          { throw "unmocked call: choco $args" }
  Mock Enable-WindowsOptionalFeature  { throw "unmocked call: Enable-WindowsOptionalFeature $args" }
  Mock Set-NetFirewallProfile         { throw "unmocked call: Set-NetFirewallProfile $args" }
  Mock Get-NetFirewallProfile         { throw "unmocked call: Get-NetFirewallProfile $args" }
  Mock Get-WindowsOptionalFeature     { throw "unmocked call: Get-WindowsOptionalFeature $args" }
  Mock Import-Module                  { throw "unmocked call: Import-Module $args" } -ParameterFilter { $Name -eq 'Dism' }
  Mock Get-ItemProperty               { throw "unmocked call: Get-ItemProperty $args" }
  Mock Get-ExecutionPolicy            { throw "unmocked call: Get-ExecutionPolicy $args" }
  Mock Get-UpdateSession              { throw "unmocked call: Get-UpdateSession $args" }
  Mock Get-UpdateSearcher             { throw "unmocked call: Get-UpdateSearcher $args" }
  Mock Get-UpdateInstaller            { throw "unmocked call: Get-UpdateInstaller $args" }
  Mock 'shutdown.exe'                 { throw "unmocked call: shutdown.exe $args" }
  Mock Set-ItemProperty               { throw "unmocked call: Set-ItemProperty $args" }
  Mock Set-ExecutionPolicy            { throw "unmocked call: Set-ExecutionPolicy $args" }
  Mock wsl                            { throw "unmocked call: wsl $args" }
  Mock git                            { throw "unmocked call: git $args" }
  Mock npm                            { throw "unmocked call: npm $args" }
  Mock Install-Module                 { throw "unmocked call: Install-Module $args" }
  Mock Update-Module                  { throw "unmocked call: Update-Module $args" }
  Mock Set-PSRepository               { throw "unmocked call: Set-PSRepository $args" }
  Mock Update-PowerShellModule        { throw "unmocked call: Update-PowerShellModule $args" }
  Mock Register-ScheduledTask         { throw "unmocked call: Register-ScheduledTask $args" }
  Mock Invoke-SshKeygen               { throw "unmocked call: Invoke-SshKeygen $ArgumentList" }
  Mock Invoke-Gh                      { throw "unmocked call: Invoke-Gh $ArgumentList" }

}

AfterAll {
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
  Remove-Variable -Name RealUpdateWrapper, RealInvokeSshKeygen, RealInvokeGh -Scope Global -ErrorAction SilentlyContinue
  foreach ($name in @($script:stubbedNames) + @('choco', 'wsl', 'shutdown.exe', 'git', 'npm')) {
    Remove-Item -LiteralPath "function:$name" -ErrorAction SilentlyContinue
  }
}

Describe "Get-ChocoPackageList" {
  It "returns the data file's entries in order, without duplicates" {
    $expected = @((Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'choco_packages.psd1')).Packages)
    $actual = @(Get-ChocoPackageList)
    $actual.Count | Should -BeGreaterThan 0
    $actual | Should -Be $expected
    @($actual | Select-Object -Unique).Count | Should -Be $actual.Count
  }

  It "lists git (Chocolatey owns Git updates) and none of the packages removed on purpose" {
    $actual = @(Get-ChocoPackageList)
    $actual | Should -Contain 'git'
    $actual | Should -Not -Contain 'powershell-core'
    $actual | Should -Not -Contain 'boxstarter'
    $actual | Should -Not -Contain 'spotify'
    $actual | Should -Not -Contain 'atom'
  }

  It "fails naming the path when the data file is missing" {
    $missing = Join-Path -Path $TestDrive -ChildPath 'no-such' -AdditionalChildPath 'choco_packages.psd1'
    Mock Get-ChocoPackageListPath { $missing }
    { Get-ChocoPackageList } | Should -Throw "choco_packages.psd1 not found at $missing"
  }

  It "fails naming the path when the data file is unreadable" {
    $bad = Join-Path -Path $TestDrive -ChildPath 'bad.psd1'
    Set-Content -LiteralPath $bad -Value '@{ Packages = ('
    Mock Get-ChocoPackageListPath { $bad }
    { Get-ChocoPackageList } | Should -Throw "choco_packages.psd1 not found at $bad"
  }
}

Describe "Get-ChocoExitOutcome" {
  BeforeEach {
    $script:RebootRequired = $false
    $script:RestartInProgress = $false
  }
  It "returns ok for 0 and sets no flag" {
    Get-ChocoExitOutcome -Code 0 | Should -Be 'ok'
    $script:RebootRequired | Should -BeFalse
    $script:RestartInProgress | Should -BeFalse
  }
  It "returns reboot for 3010 and sets only RebootRequired" {
    Get-ChocoExitOutcome -Code 3010 | Should -Be 'reboot'
    $script:RebootRequired | Should -BeTrue
    $script:RestartInProgress | Should -BeFalse
  }
  It "returns restart for 1641 and sets both flags" {
    Get-ChocoExitOutcome -Code 1641 | Should -Be 'restart'
    $script:RebootRequired | Should -BeTrue
    $script:RestartInProgress | Should -BeTrue
  }
  It "returns failed for <code> and sets no flag" -ForEach @(@{ code = 1 }, @{ code = 2 }, @{ code = -1 }) {
    Get-ChocoExitOutcome -Code $code | Should -Be 'failed'
    $script:RebootRequired | Should -BeFalse
    $script:RestartInProgress | Should -BeFalse
  }
}

Describe "Install-ChocolateyPackage" {
  BeforeEach {
    $script:out = [System.Collections.Generic.List[string]]::new()
    $script:calls = [System.Collections.Generic.List[string]]::new()
    $script:RebootRequired = $false
    $script:RestartInProgress = $false
    $script:chocoVersion = '2.7.5'
    $script:chocoInstalled = @()
    $script:listExit = 0
    $script:pinExit = 0
    $script:installExit = @{}
    Mock Write-Information { $script:out.Add("$MessageData") }
    Mock Get-ChocoPackageList { 'alpha', 'beta', 'gamma' }
    Mock Get-Command { [PSCustomObject]@{ Name = 'choco.exe' } } -ParameterFilter { $Name -eq 'choco.exe' }
    Mock choco {
      $global:LASTEXITCODE = 0
      $script:calls.Add('version')
      $script:chocoVersion
    } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--version' }
    Mock choco {
      $script:calls.Add('list')
      $global:LASTEXITCODE = $script:listExit
      $script:chocoInstalled | ForEach-Object { "$_|1.0.0" }
    } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--limit-output' }
    Mock choco {
      $script:calls.Add($args -join ' ')
      $global:LASTEXITCODE = $script:pinExit
    } -ParameterFilter { $args.Count -eq 4 -and $args[0] -eq 'pin' -and $args[1] -eq 'add' -and $args[2] -eq '-n' -and $args[3] -eq 'powershell-core' }
    Mock choco {
      $script:calls.Add("install $($args[1])")
      $code = $script:installExit[$args[1]]
      $global:LASTEXITCODE = if ($null -eq $code) { 0 } else { $code }
    } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[2] -eq '-y' }
  }

  It "fails with the bootstrap hint when choco.exe is absent, running no choco command" {
    Mock Get-Command { $null } -ParameterFilter { $Name -eq 'choco.exe' }
    { Install-ChocolateyPackage } | Should -Throw 'Chocolatey not found; run bootstrap.ps1'
    Should -Invoke choco -Times 0 -Exactly
  }

  It "fails below Chocolatey 2 naming the version, before listing or installing" {
    $script:chocoVersion = '1.4.0'
    { Install-ChocolateyPackage } | Should -Throw 'Chocolatey 2 or later is required (found 1.4.0)'
    $script:calls | Should -Be @('version')
  }

  It "accepts Chocolatey 2 and later" {
    $script:chocoVersion = '2.0.0'
    { Install-ChocolateyPackage } | Should -Not -Throw
  }

  It "lists once, installs only the missing packages and matches names case-insensitively" {
    $script:chocoInstalled = @('ALPHA')
    Install-ChocolateyPackage
    Should -Invoke choco -Exactly -Times 1 -ParameterFilter { $args[0] -eq 'list' }
    $script:calls | Should -Be @('version', 'list', 'install beta', 'install gamma')
    $script:out | Should -Be @('Installed beta', 'Installed gamma')
  }

  It "never runs a per-package local list" {
    Install-ChocolateyPackage
    Should -Invoke choco -Exactly -Times 0 -ParameterFilter { $args -contains '--local-only' }
  }

  It "treats exit 0 as installed with no reboot" {
    Install-ChocolateyPackage
    $script:out | Should -Contain 'Installed alpha'
    $script:RebootRequired | Should -BeFalse
  }

  It "treats exit 3010 as installed and records a reboot" {
    $script:installExit['beta'] = 3010
    { Install-ChocolateyPackage } | Should -Not -Throw
    $script:out | Should -Contain 'Installed beta'
    $script:RebootRequired | Should -BeTrue
    $script:RestartInProgress | Should -BeFalse
    $script:calls | Should -Contain 'install gamma'
  }

  It "on exit 1641 records the restart, stops the loop and does not fail the step" {
    $script:installExit['beta'] = 1641
    { Install-ChocolateyPackage } | Should -Not -Throw
    $script:out | Should -Contain 'Installed beta; restart in progress'
    $script:RestartInProgress | Should -BeTrue
    $script:RebootRequired | Should -BeTrue
    $script:calls | Should -Not -Contain 'install gamma'
  }

  It "reports another exit code, continues with the next package and fails the step after the loop" {
    $script:installExit['beta'] = 5
    { Install-ChocolateyPackage } | Should -Throw '*beta*'
    $script:out | Should -Contain 'Failed to install beta: exit 5'
    $script:out | Should -Contain 'Installed gamma'
    $script:calls | Should -Contain 'install gamma'
    $script:RestartInProgress | Should -BeFalse
  }

  It "fails the step when the list command fails, installing nothing" {
    $script:listExit = 1
    { Install-ChocolateyPackage } | Should -Throw '*choco list*'
    Should -Invoke choco -Exactly -Times 0 -ParameterFilter { $args[0] -eq 'install' }
  }

  It "pins powershell-core before any install when it is installed" {
    $script:chocoInstalled = @('powershell-core')
    Install-ChocolateyPackage
    $script:calls | Should -Be @('version', 'list', 'pin add -n powershell-core', 'install alpha', 'install beta', 'install gamma')
  }

  It "does not pin when powershell-core is not installed" {
    Install-ChocolateyPackage
    Should -Invoke choco -Exactly -Times 0 -ParameterFilter { $args[0] -eq 'pin' }
  }

  It "fails the step on a non-zero pin exit before installing anything" {
    $script:chocoInstalled = @('powershell-core')
    $script:pinExit = 1
    { Install-ChocolateyPackage } | Should -Throw '*pin*'
    Should -Invoke choco -Exactly -Times 0 -ParameterFilter { $args[0] -eq 'install' }
  }

  It "is not fooled by a stale LASTEXITCODE from an earlier command" {
    $global:LASTEXITCODE = 1
    { Install-ChocolateyPackage } | Should -Not -Throw
  }
}

Describe "Invoke-ChocolateyUpgrade" {
  BeforeEach {
    $script:out = [System.Collections.Generic.List[string]]::new()
    $script:calls = [System.Collections.Generic.List[string]]::new()
    $script:RebootRequired = $false
    $script:RestartInProgress = $false
    $script:chocoInstalled = @()
    $script:pinExit = 0
    $script:upgradeExit = 0
    Mock Write-Information { $script:out.Add("$MessageData") }
    Mock choco {
      $script:calls.Add('list')
      $global:LASTEXITCODE = 0
      $script:chocoInstalled | ForEach-Object { "$_|1.0.0" }
    } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--limit-output' }
    Mock choco {
      $script:calls.Add('pin')
      $global:LASTEXITCODE = $script:pinExit
    } -ParameterFilter { $args.Count -eq 4 -and $args[0] -eq 'pin' -and $args[1] -eq 'add' -and $args[2] -eq '-n' -and $args[3] -eq 'powershell-core' }
    Mock choco {
      $script:calls.Add('upgrade')
      $global:LASTEXITCODE = $script:upgradeExit
    } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' }
  }

  It "upgrades all with exit 0 and records no reboot" {
    Invoke-ChocolateyUpgrade
    $script:calls | Should -Be @('list', 'upgrade')
    $script:RebootRequired | Should -BeFalse
  }

  It "treats 3010 as success and records a reboot" {
    $script:upgradeExit = 3010
    { Invoke-ChocolateyUpgrade } | Should -Not -Throw
    $script:RebootRequired | Should -BeTrue
    $script:RestartInProgress | Should -BeFalse
  }

  It "on 1641 records the restart in progress without failing" {
    $script:upgradeExit = 1641
    { Invoke-ChocolateyUpgrade } | Should -Not -Throw
    $script:RestartInProgress | Should -BeTrue
    $script:RebootRequired | Should -BeTrue
  }

  It "fails on any other code naming it" {
    $script:upgradeExit = 7
    { Invoke-ChocolateyUpgrade } | Should -Throw '*exit 7*'
  }

  It "pins powershell-core before the upgrade when it is installed" {
    $script:chocoInstalled = @('powershell-core')
    Invoke-ChocolateyUpgrade
    $script:calls | Should -Be @('list', 'pin', 'upgrade')
  }

  It "fails before upgrading when the pin fails" {
    $script:chocoInstalled = @('powershell-core')
    $script:pinExit = 1
    { Invoke-ChocolateyUpgrade } | Should -Throw '*pin*'
    $script:calls | Should -Not -Contain 'upgrade'
  }
}

Describe "Install-WindowsUpdate" {
  BeforeEach {
    Mock 'shutdown.exe' { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq '/t' -and $args[1] -eq '0' -and $args[2] -eq '/r' }
  }

  It "calls Download and Install when updates are found" {
    $script:downloadCalled = $false
    $script:installCalled  = $false
    $script:installResult  = [PSCustomObject]@{ rebootRequired = $false }

    $fakeDownloader = [PSCustomObject]@{ Updates = $null }
    $fakeDownloader | Add-Member -MemberType ScriptMethod -Name 'Download' -Value {
      $script:downloadCalled = $true
    }

    $fakeInstaller = [PSCustomObject]@{ Updates = $null }
    $fakeInstaller | Add-Member -MemberType ScriptMethod -Name 'Install' -Value {
      $script:installCalled = $true
      return $script:installResult
    }

    $fakeUpdates       = @([PSCustomObject]@{ Title = 'Security Update 1' })
    $fakeSearchResult  = [PSCustomObject]@{ Updates = $fakeUpdates }
    $fakeSearcher      = [PSCustomObject]@{}
    $fakeSearcher | Add-Member -MemberType ScriptMethod -Name 'Search' -Value {
      return $script:searchResult
    }

    $fakeSession = [PSCustomObject]@{}
    $fakeSession | Add-Member -MemberType ScriptMethod -Name 'CreateUpdateDownloader' -Value {
      return $script:downloader
    }

    $script:searchResult = $fakeSearchResult
    $script:downloader   = $fakeDownloader
    $script:searcher     = $fakeSearcher
    $script:session      = $fakeSession
    $script:installer    = $fakeInstaller

    Mock Get-UpdateSearcher  { return $script:searcher  } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateSession   { return $script:session   } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateInstaller { return $script:installer } -ParameterFilter { $args.Count -eq 0 }

    Install-WindowsUpdate

    $script:downloadCalled | Should -Be $true
    $script:installCalled  | Should -Be $true
    Should -Invoke Get-UpdateSearcher  -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke Get-UpdateSession   -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke Get-UpdateInstaller -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke 'shutdown.exe' -Exactly -Times 0
  }

  It "skips Download and Install when no updates are found" {
    $script:downloadCalled = $false
    $script:installCalled  = $false

    $fakeDownloader = [PSCustomObject]@{ Updates = $null }
    $fakeDownloader | Add-Member -MemberType ScriptMethod -Name 'Download' -Value {
      $script:downloadCalled = $true
    }

    $fakeInstaller = [PSCustomObject]@{ Updates = $null }
    $fakeInstaller | Add-Member -MemberType ScriptMethod -Name 'Install' -Value {
      $script:installCalled = $true
      return [PSCustomObject]@{ rebootRequired = $false }
    }

    $fakeSearchResult = [PSCustomObject]@{ Updates = @() }
    $fakeSearcher     = [PSCustomObject]@{}
    $fakeSearcher | Add-Member -MemberType ScriptMethod -Name 'Search' -Value {
      return $script:searchResult
    }

    $fakeSession = [PSCustomObject]@{}
    $fakeSession | Add-Member -MemberType ScriptMethod -Name 'CreateUpdateDownloader' -Value {
      return $script:downloader
    }

    $script:searchResult = $fakeSearchResult
    $script:downloader   = $fakeDownloader
    $script:searcher     = $fakeSearcher
    $script:session      = $fakeSession
    $script:installer    = $fakeInstaller

    Mock Get-UpdateSearcher  { return $script:searcher  } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateSession   { return $script:session   } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateInstaller { return $script:installer } -ParameterFilter { $args.Count -eq 0 }

    Install-WindowsUpdate

    $script:downloadCalled | Should -Be $false
    $script:installCalled  | Should -Be $false
    Should -Invoke Get-UpdateSearcher  -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke Get-UpdateSession   -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke Get-UpdateInstaller -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke 'shutdown.exe' -Exactly -Times 0
  }

  It "calls shutdown only with -Reboot when rebootRequired is true" {
    $script:installResult = [PSCustomObject]@{ rebootRequired = $true }

    $fakeDownloader = [PSCustomObject]@{ Updates = $null }
    $fakeDownloader | Add-Member -MemberType ScriptMethod -Name 'Download' -Value { }

    $fakeInstaller = [PSCustomObject]@{ Updates = $null }
    $fakeInstaller | Add-Member -MemberType ScriptMethod -Name 'Install' -Value {
      return $script:installResult
    }

    $fakeUpdates      = @([PSCustomObject]@{ Title = 'Update 1' })
    $fakeSearchResult = [PSCustomObject]@{ Updates = $fakeUpdates }
    $fakeSearcher     = [PSCustomObject]@{}
    $fakeSearcher | Add-Member -MemberType ScriptMethod -Name 'Search' -Value {
      return $script:searchResult
    }

    $fakeSession = [PSCustomObject]@{}
    $fakeSession | Add-Member -MemberType ScriptMethod -Name 'CreateUpdateDownloader' -Value {
      return $script:downloader
    }

    $script:searchResult = $fakeSearchResult
    $script:downloader   = $fakeDownloader
    $script:searcher     = $fakeSearcher
    $script:session      = $fakeSession
    $script:installer    = $fakeInstaller

    Mock Get-UpdateSearcher  { return $script:searcher  } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateSession   { return $script:session   } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateInstaller { return $script:installer } -ParameterFilter { $args.Count -eq 0 }

    Install-WindowsUpdate -Reboot

    Should -Invoke Get-UpdateSearcher  -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke Get-UpdateSession   -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke Get-UpdateInstaller -Exactly -Times 1 -ParameterFilter { $args.Count -eq 0 }
    Should -Invoke 'shutdown.exe' -Exactly -Times 1 -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq '/t' -and $args[1] -eq '0' -and $args[2] -eq '/r' }
  }

  Context "restart collection" {
    BeforeEach {
      $script:RebootRequired = $false
      $fakeDownloader = [PSCustomObject]@{ Updates = $null }
      $fakeDownloader | Add-Member -MemberType ScriptMethod -Name 'Download' -Value { }
      $fakeInstaller = [PSCustomObject]@{ Updates = $null }
      $fakeInstaller | Add-Member -MemberType ScriptMethod -Name 'Install' -Value { return $script:installResult }
      $fakeSearcher = [PSCustomObject]@{}
      $fakeSearcher | Add-Member -MemberType ScriptMethod -Name 'Search' -Value {
        return [PSCustomObject]@{ Updates = @([PSCustomObject]@{ Title = 'Update 1' }) }
      }
      $fakeSession = [PSCustomObject]@{}
      $fakeSession | Add-Member -MemberType ScriptMethod -Name 'CreateUpdateDownloader' -Value { return $script:downloader }
      $script:downloader = $fakeDownloader
      $script:searcher = $fakeSearcher
      $script:session = $fakeSession
      $script:installer = $fakeInstaller
      Mock Get-UpdateSearcher  { return $script:searcher }
      Mock Get-UpdateSession   { return $script:session }
      Mock Get-UpdateInstaller { return $script:installer }
    }

    It "collects the restart instead of calling shutdown.exe without -Reboot" {
      $script:installResult = [PSCustomObject]@{ rebootRequired = $true }
      Install-WindowsUpdate
      $script:RebootRequired | Should -BeTrue
      Should -Invoke 'shutdown.exe' -Exactly -Times 0
    }

    It "collects nothing and does not shut down with -Reboot when no restart is needed" {
      $script:installResult = [PSCustomObject]@{ rebootRequired = $false }
      Install-WindowsUpdate -Reboot
      $script:RebootRequired | Should -BeFalse
      Should -Invoke 'shutdown.exe' -Exactly -Times 0
    }
  }
}

Describe "Set-MachineSetting" {
  BeforeEach {
    $script:RebootRequired = $false
    $script:out = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { $script:out.Add("$MessageData") }
    $script:fw = @{ Domain = $false; Public = $false; Private = $false }
    $script:rdp = 0
    $script:features = @{ 'Microsoft-Hyper-V' = 'Enabled'; 'Containers-DisposableClientVM' = 'Enabled' }
    $script:restartNeeded = $false
    $script:eaps = [System.Collections.Generic.List[string]]::new()
    Mock Get-NetFirewallProfile {
      $script:eaps.Add("Get-NetFirewallProfile=$ErrorActionPreference")
      foreach ($n in 'Domain', 'Public', 'Private') { [PSCustomObject]@{ Name = $n; Enabled = $script:fw[$n] } }
    }
    Mock Get-ItemProperty {
      $script:eaps.Add("Get-ItemProperty=$ErrorActionPreference")
      [PSCustomObject]@{ fDenyTSConnections = $script:rdp }
    } -ParameterFilter { $Path -eq 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -and $Name -eq 'fDenyTSConnections' }
    Mock Get-WindowsOptionalFeature {
      $script:eaps.Add("Get-WindowsOptionalFeature=$ErrorActionPreference")
      # Like DISM: asking for one feature the edition lacks is an error; the list call returns what exists.
      if ($FeatureName -and -not $script:features.ContainsKey($FeatureName)) { throw "feature $FeatureName not found" }
      foreach ($n in $script:features.Keys) { [PSCustomObject]@{ FeatureName = $n; State = $script:features[$n] } }
    }
    Mock Set-NetFirewallProfile { $script:eaps.Add("Set-NetFirewallProfile=$ErrorActionPreference") } -ParameterFilter { $Enabled -eq 'False' }
    Mock Set-ItemProperty { $script:eaps.Add("Set-ItemProperty=$ErrorActionPreference") } -ParameterFilter {
      $Path -eq 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -and $Name -eq 'fDenyTSConnections'
    }
    Mock Enable-WindowsOptionalFeature {
      $script:eaps.Add("Enable-WindowsOptionalFeature=$ErrorActionPreference")
      [PSCustomObject]@{ RestartNeeded = $script:restartNeeded }
    } -ParameterFilter { $Online -and $FeatureName -in @('Microsoft-Hyper-V', 'Containers-DisposableClientVM') }
    Mock Import-DismModule { }
  }

  Context "DISM module" {
    It "loads DISM before the first feature read" {
      $script:order = [System.Collections.Generic.List[string]]::new()
      Mock Import-DismModule { $script:order.Add('import') }
      Mock Get-WindowsOptionalFeature {
        $script:order.Add('read')
        foreach ($n in $script:features.Keys) { [PSCustomObject]@{ FeatureName = $n; State = $script:features[$n] } }
      }
      Set-MachineSetting
      $script:order | Should -Be @('import', 'read')
    }

    It "fails the step and changes nothing when DISM cannot be loaded" {
      $script:rdp = 1
      $script:features = @{ 'Microsoft-Hyper-V' = 'Disabled'; 'Containers-DisposableClientVM' = 'Enabled' }
      Mock Import-DismModule { throw 'dism import boom' }
      { Set-MachineSetting -Apply } | Should -Throw '*dism import boom*'
      Should -Invoke Get-WindowsOptionalFeature -Times 0 -Exactly
      Should -Invoke Set-ItemProperty -Times 0 -Exactly
      Should -Invoke Enable-WindowsOptionalFeature -Times 0 -Exactly
    }
  }

  Context "-Apply applies" {
    It "sets every differing setting with -ErrorAction Stop, -All and -NoRestart" {
      $script:fw = @{ Domain = $true; Public = $true; Private = $true }
      $script:rdp = 1
      $script:features = @{ 'Microsoft-Hyper-V' = 'Disabled'; 'Containers-DisposableClientVM' = 'DisabledWithPayloadRemoved' }
      Set-MachineSetting -Apply
      Should -Invoke Set-NetFirewallProfile -Times 1 -Exactly -ParameterFilter { ($Profile -join ',') -eq 'Domain,Public,Private' -and $Enabled -eq 'False' }
      Should -Invoke Set-ItemProperty -Times 1 -Exactly -ParameterFilter { $Value -eq 0 }
      Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly -ParameterFilter { $FeatureName -eq 'Microsoft-Hyper-V' -and $NoRestart -and $All }
      Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly -ParameterFilter { $FeatureName -eq 'Containers-DisposableClientVM' -and $NoRestart -and $All }
      foreach ($cmd in 'Get-NetFirewallProfile', 'Get-ItemProperty', 'Get-WindowsOptionalFeature', 'Set-NetFirewallProfile', 'Set-ItemProperty', 'Enable-WindowsOptionalFeature') {
        $script:eaps | Should -Contain "$cmd=Stop"
      }
      $script:eaps | Where-Object { $_ -notlike '*=Stop' } | Should -BeNullOrEmpty
      $script:out | Should -Contain 'Enabled feature Microsoft-Hyper-V'
    }

    It "changes nothing and prints nothing when every setting already matches" {
      Set-MachineSetting -Apply
      Should -Invoke Set-NetFirewallProfile -Times 0 -Exactly
      Should -Invoke Set-ItemProperty -Times 0 -Exactly
      Should -Invoke Enable-WindowsOptionalFeature -Times 0 -Exactly
      $script:out | Should -BeNullOrEmpty
    }

    It "emits nothing on the output stream (feature objects are discarded)" {
      $script:features = @{ 'Microsoft-Hyper-V' = 'Disabled'; 'Containers-DisposableClientVM' = 'Enabled' }
      $result = @(Set-MachineSetting -Apply)
      $result.Count | Should -Be 0
    }

    It "sets the reboot flag when a feature needs a restart" {
      $script:features = @{ 'Microsoft-Hyper-V' = 'Disabled'; 'Containers-DisposableClientVM' = 'Enabled' }
      $script:restartNeeded = $true
      Set-MachineSetting -Apply
      $script:RebootRequired | Should -BeTrue
    }

    It "leaves the reboot flag alone when no feature needs a restart" {
      $script:features = @{ 'Microsoft-Hyper-V' = 'Disabled'; 'Containers-DisposableClientVM' = 'Enabled' }
      Set-MachineSetting -Apply
      $script:RebootRequired | Should -BeFalse
    }
  }

  Context "feature states" {
    It "treats <state> as enabled" -ForEach @(@{ state = 'Enabled' }, @{ state = 'EnablePending' }) {
      $script:features = @{ 'Microsoft-Hyper-V' = $state; 'Containers-DisposableClientVM' = $state }
      Set-MachineSetting
      $script:out | Should -BeNullOrEmpty
    }

    It "treats <state> as not enabled" -ForEach @(
      @{ state = 'Disabled' }, @{ state = 'DisablePending' }, @{ state = 'DisabledWithPayloadRemoved' }) {
      $script:features = @{ 'Microsoft-Hyper-V' = $state; 'Containers-DisposableClientVM' = 'Enabled' }
      Set-MachineSetting -Apply
      Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly -ParameterFilter { $FeatureName -eq 'Microsoft-Hyper-V' }
    }

    It "prints a note and skips a feature the edition lacks" {
      $script:features = @{ 'Containers-DisposableClientVM' = 'Enabled' }
      Set-MachineSetting
      $script:out | Should -Contain 'note: Microsoft-Hyper-V not available on this edition'
      Should -Invoke Enable-WindowsOptionalFeature -Times 0 -Exactly
    }

    It "does not fail the step for a feature the edition lacks" {
      $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
      $script:features = @{ 'Containers-DisposableClientVM' = 'Enabled' }
      Invoke-Step -Name 'Set-MachineSetting' -Action { Set-MachineSetting -Apply }
      $script:FailedSteps.Count | Should -Be 0
      Should -Invoke Get-WindowsOptionalFeature -Times 1 -Exactly
    }

    It "reports no drift for a feature the edition lacks" {
      $script:features = @{ 'Containers-DisposableClientVM' = 'Enabled' }
      Set-MachineSetting
      $script:out | Should -Be @('note: Microsoft-Hyper-V not available on this edition')
    }
  }

  Context "without -Apply reports drift" {
    It "prints all four drift lines and changes nothing" {
      $script:fw = @{ Domain = $false; Public = $true; Private = $false }
      $script:rdp = 1
      $script:features = @{ 'Microsoft-Hyper-V' = 'Disabled'; 'Containers-DisposableClientVM' = 'Enabled' }
      { Set-MachineSetting } | Should -Not -Throw
      $script:out | Should -Be @(
        'drift: firewall Public enabled'
        'drift: rdp disabled'
        'drift: feature Microsoft-Hyper-V not enabled'
        'run setup_windows.ps1 -setup -Enforce to apply')
      Should -Invoke Set-NetFirewallProfile -Times 0 -Exactly
      Should -Invoke Set-ItemProperty -Times 0 -Exactly
      Should -Invoke Enable-WindowsOptionalFeature -Times 0 -Exactly
      $script:RebootRequired | Should -BeFalse
    }

    It "names every firewall profile that is enabled" {
      $script:fw = @{ Domain = $true; Public = $true; Private = $true }
      Set-MachineSetting
      $script:out | Should -Contain 'drift: firewall Domain enabled'
      $script:out | Should -Contain 'drift: firewall Public enabled'
      $script:out | Should -Contain 'drift: firewall Private enabled'
    }

    It "prints nothing when there is no drift" {
      Set-MachineSetting
      $script:out | Should -BeNullOrEmpty
    }

    It "applies with -Apply" {
      $script:rdp = 1
      Set-MachineSetting -Apply
      Should -Invoke Set-ItemProperty -Times 1 -Exactly
      $script:out | Should -Not -Contain 'run setup_windows.ps1 -setup -Enforce to apply'
    }
  }

  Context "a setting that cannot be read" {
    It "fails on a firewall read error and changes nothing" {
      Mock Get-NetFirewallProfile { throw 'firewall read boom' }
      { Set-MachineSetting -Apply } | Should -Throw '*firewall read boom*'
      Should -Invoke Set-ItemProperty -Times 0 -Exactly
      Should -Invoke Enable-WindowsOptionalFeature -Times 0 -Exactly
    }
    It "fails on an RDP read error" {
      Mock Get-ItemProperty { throw 'rdp read boom' } -ParameterFilter { $Name -eq 'fDenyTSConnections' }
      { Set-MachineSetting -Apply } | Should -Throw '*rdp read boom*'
    }
    It "fails on a feature read error" {
      Mock Get-WindowsOptionalFeature { throw 'feature read boom' }
      { Set-MachineSetting -Apply } | Should -Throw '*feature read boom*'
    }
  }
}

Describe "Import-DismModule" {
  BeforeEach {
    Mock Import-Module { } -ParameterFilter { $Name -eq 'Dism' }
  }

  It "loads DISM through Windows PowerShell on PowerShell 7 (Core)" {
    Import-DismModule -Edition 'Core'
    Should -Invoke Import-Module -Times 1 -Exactly -ParameterFilter {
      $Name -eq 'Dism' -and $UseWindowsPowerShell -and $PesterBoundParameters['ErrorAction'] -eq 'Stop' -and $PesterBoundParameters['WarningAction'] -eq 'SilentlyContinue'
    }
  }

  It "does nothing on Windows PowerShell 5.1 (Desktop), where DISM is native" {
    Import-DismModule -Edition 'Desktop'
    Should -Invoke Import-Module -Times 0 -Exactly
  }

  It "defaults to the running edition" {
    Import-DismModule
    $expected = if ($PSVersionTable.PSEdition -eq 'Core') { 1 } else { 0 }
    Should -Invoke Import-Module -Times $expected -Exactly
  }

  It "propagates a load failure" {
    Mock Import-Module { throw 'compat session boom' } -ParameterFilter { $Name -eq 'Dism' }
    { Import-DismModule -Edition 'Core' } | Should -Throw '*compat session boom*'
  }
}

Describe "setup marker in the registry" {
  BeforeEach {
    $script:MarkerKeyOverride = 'HKLM:\Test\dotfiles'
    Mock Test-Path { $true }
    Mock New-Item { }
    Mock Set-ItemProperty { }
    Mock Get-ItemProperty { [PSCustomObject]@{ SetupApplied = '2026-01-01' } } -ParameterFilter { $Path -eq 'HKLM:\Test\dotfiles' -and $Name -eq 'SetupApplied' }
  }
  AfterEach { $script:MarkerKeyOverride = $null }

  Context "Test-SetupMarker" {
    It "is true when the SetupApplied value exists" {
      Test-SetupMarker | Should -BeTrue
    }
    It "reads with -ErrorAction SilentlyContinue" {
      Test-SetupMarker | Out-Null
      Should -Invoke Get-ItemProperty -Times 1 -Exactly -ParameterFilter { $ErrorAction -eq 'SilentlyContinue' }
    }
    It "is false when the key or value is absent" {
      Mock Get-ItemProperty { $null } -ParameterFilter { $Name -eq 'SetupApplied' }
      Test-SetupMarker | Should -BeFalse
    }
    It "is false when the property object lacks the value" {
      Mock Get-ItemProperty { [PSCustomObject]@{ Other = 1 } } -ParameterFilter { $Name -eq 'SetupApplied' }
      Test-SetupMarker | Should -BeFalse
    }
    It "defaults to HKLM:\SOFTWARE\dotfiles" {
      $script:MarkerKeyOverride = $null
      Mock Get-ItemProperty { [PSCustomObject]@{ SetupApplied = 'x' } } -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\dotfiles' }
      Test-SetupMarker | Should -BeTrue
    }
  }

  Context "Write-SetupMarker" {
    It "writes the UTC date as SetupApplied with -ErrorAction Stop" {
      $today = [DateTime]::UtcNow.ToString('yyyy-MM-dd')
      Write-SetupMarker
      Should -Invoke Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
        $Path -eq 'HKLM:\Test\dotfiles' -and $Name -eq 'SetupApplied' -and $Value -eq $today -and $ErrorAction -eq 'Stop'
      }
    }
    It "creates nothing when the key exists" {
      Write-SetupMarker
      Should -Invoke New-Item -Times 0 -Exactly
    }
    It "creates an absent key with -Force and -ErrorAction Stop first" {
      Mock Test-Path { $false }
      Write-SetupMarker
      Should -Invoke New-Item -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\Test\dotfiles' -and $Force -and $ErrorAction -eq 'Stop' }
      Should -Invoke Set-ItemProperty -Times 1 -Exactly
    }
    It "fails when the key cannot be created, and writes no value" {
      Mock Test-Path { $false }
      Mock New-Item { throw 'denied' }
      { Write-SetupMarker } | Should -Throw '*denied*'
      Should -Invoke Set-ItemProperty -Times 0 -Exactly
    }
    It "fails when the value cannot be written" {
      Mock Set-ItemProperty { throw 'denied' }
      { Write-SetupMarker } | Should -Throw '*denied*'
    }
  }
}

Describe "ConvertTo-NormalisedPath" {
  It "keeps the separator of a root path" {
    $root = [IO.Path]::GetPathRoot((Get-Location).Path)
    ConvertTo-NormalisedPath $root | Should -Be $root
  }

  It "returns an empty path unchanged" {
    ConvertTo-NormalisedPath '' | Should -Be ''
  }
}

Describe "Test-IsLinkTo" {
  BeforeEach {
    Reset-TestHome
    $script:work = Join-Path (Get-DotfilesHome) 'work'
    $null = New-Item -ItemType Directory -Path $script:work
    $script:target = Join-Path $script:work 'target.json'
    Set-Content -LiteralPath $script:target -Value 'target data'
    $script:other = Join-Path $script:work 'other.json'
    Set-Content -LiteralPath $script:other -Value 'other data'
  }

  It "is true for a symlink whose stored target is the target" {
    $link = Join-Path $script:work 'link.json'
    $null = New-Item -ItemType SymbolicLink -Path $link -Target $script:target
    Test-IsLinkTo -Item (Get-Item -LiteralPath $link -Force) -Target $script:target | Should -BeTrue
  }

  It "compares normalised paths, so a trailing separator or dot segment still matches" {
    $link = Join-Path $script:work 'link.json'
    $null = New-Item -ItemType SymbolicLink -Path $link -Target $script:target
    $spelled = Join-Path (Join-Path $script:work '.') 'target.json'
    Test-IsLinkTo -Item (Get-Item -LiteralPath $link -Force) -Target $spelled | Should -BeTrue
  }

  It "is false for a symlink to a different target" {
    $link = Join-Path $script:work 'link.json'
    $null = New-Item -ItemType SymbolicLink -Path $link -Target $script:other
    Test-IsLinkTo -Item (Get-Item -LiteralPath $link -Force) -Target $script:target | Should -BeFalse
  }

  It "is false for a relative stored target" {
    $link = Join-Path $script:work 'rel.json'
    $null = New-Item -ItemType SymbolicLink -Path $link -Target 'target.json'
    # GetFullPath resolves against the .NET process directory, so with it set to the link's
    # directory the relative target would equal the absolute one if the rooted check were gone.
    $savedDir = [Environment]::CurrentDirectory
    [Environment]::CurrentDirectory = $script:work
    try {
      Test-IsLinkTo -Item (Get-Item -LiteralPath $link -Force) -Target $script:target | Should -BeFalse
    } finally {
      [Environment]::CurrentDirectory = $savedDir
    }
  }

  # No test isolates the LinkType check: every real non-link item measured has a null Target
  # (a regular file, and a hard link on both Linux and windows-2025 pwsh 7, dotfiles#510 CI),
  # so the null-target short-circuit already returns false and a missing LinkType check
  # cannot be observed. The check stays as a guard for reparse points that carry a Target.

  It "is false for a regular file, whose LinkType is null" {
    $item = Get-Item -LiteralPath $script:target -Force
    $item.LinkType | Should -BeNullOrEmpty
    Test-IsLinkTo -Item $item -Target $script:target | Should -BeFalse
  }
}

Describe "Get-AiConfigPath and Get-DotfilesRepoPath" {
  It "resolve to the ai-config and dotfiles checkouts under the home" {
    Get-AiConfigPath | Should -Be (Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config')
    Get-DotfilesRepoPath | Should -Be (Join-Segment (Get-DotfilesHome) 'git-repos/personal/dotfiles')
  }
}

Describe "rethrown errors" {
  BeforeEach { New-ConfigFixture }

  It "Set-GitConfigLink keeps the original exception type and message from New-SafeLink" {
    Mock New-SafeLink { throw [System.IO.IOException]::new('disk exploded') }
    $caught = $null
    try { Set-GitConfigLink } catch { $caught = $_ }
    $caught.Exception | Should -BeOfType ([System.IO.IOException])
    $caught.Exception.Message | Should -Be 'disk exploded'
  }
}

Describe "Install-WSL" {
  BeforeAll {
    # The caller's real value, restored in AfterAll so no test leaks WSL_UTF8.
    $script:realWslUtf8 = [Environment]::GetEnvironmentVariable('WSL_UTF8')
    $script:plainStatus = "WSL version: 2.3.26`nDefault Version: 2`nKernel version: 5.15.0"
  }
  AfterAll {
    if ($null -eq $script:realWslUtf8) {
      Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    } else {
      $env:WSL_UTF8 = $script:realWslUtf8
    }
  }
  BeforeEach {
    $script:seenWslUtf8 = 'not-called'
    Mock wsl { } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' }
  }

  It "skips wsl --install when WSL2 is already the default (plain output)" {
    Mock wsl { $script:plainStatus } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
  }

  It "skips wsl --install when the output is NUL-interleaved (UTF-16LE read as text)" {
    Mock wsl { ($script:plainStatus.ToCharArray() | ForEach-Object { "$_`0" }) -join '' } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
  }

  It "calls wsl --install once when the output lacks Default Version: 2" {
    Mock wsl { "Default Distribution: Ubuntu`nDefault Version: 1" } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 1 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
  }

  It "sets WSL_UTF8=1 while reading wsl --status" {
    Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    Mock wsl { $script:seenWslUtf8 = $env:WSL_UTF8; $script:plainStatus } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    $script:seenWslUtf8 | Should -Be '1'
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
  }

  It "restores WSL_UTF8 to its previous value" {
    $env:WSL_UTF8 = 'x'
    Mock wsl { $script:plainStatus } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    $env:WSL_UTF8 | Should -Be 'x'
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
  }

  It "throws and still restores WSL_UTF8 (was set) when wsl --status fails" {
    $env:WSL_UTF8 = 'x'
    Mock wsl { throw 'status failed' } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    { Install-WSL } | Should -Throw '*status failed*'
    $env:WSL_UTF8 | Should -Be 'x'
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
  }

  It "throws and removes WSL_UTF8 (was unset) when wsl --status fails" {
    Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    Mock wsl { throw 'status failed' } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    { Install-WSL } | Should -Throw '*status failed*'
    Test-Path -LiteralPath 'Env:WSL_UTF8' | Should -BeFalse
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
  }

  It "removes WSL_UTF8 again when it was unset" {
    Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    Mock wsl { $script:plainStatus } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    Test-Path -LiteralPath 'Env:WSL_UTF8' | Should -BeFalse
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' } -Times 1 -Exactly
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 0 -Exactly
  }

  It "runs wsl --install inside the WSL_UTF8 window and collects the restart" {
    $script:RebootRequired = $false
    Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    Mock wsl { "Default Version: 1" } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Mock wsl { $script:seenWslUtf8 = $env:WSL_UTF8 } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' }
    Install-WSL
    $script:seenWslUtf8 | Should -Be '1'
    $script:RebootRequired | Should -BeTrue
    Test-Path -LiteralPath 'Env:WSL_UTF8' | Should -BeFalse
  }

  It "strips NULs from wsl --install output" {
    Mock wsl { "Default Version: 1" } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Mock wsl { "i`0n`0s`0t`0" } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' }
    $result = @(Install-WSL)
    ($result -join '') | Should -Be 'inst'
  }

  It "does not collect a restart when WSL2 is already the default" {
    $script:RebootRequired = $false
    Mock wsl { $script:plainStatus } -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--status' }
    Install-WSL
    $script:RebootRequired | Should -BeFalse
  }
}

Describe "Get-DotfilesHome" {
  It "returns the override when one is set" {
    Get-DotfilesHome | Should -Be (Join-Path $TestDrive 'home')
  }

  It "returns the user profile folder when no override is set" {
    $saved = $script:DotfilesHomeOverride
    try {
      $script:DotfilesHomeOverride = $null
      Get-DotfilesHome | Should -Be ([Environment]::GetFolderPath('UserProfile'))
    } finally {
      $script:DotfilesHomeOverride = $saved
    }
  }

  It "refuses a home that resolves outside TestDrive through .." {
    $saved = $script:DotfilesHomeOverride
    try {
      $script:DotfilesHomeOverride = Join-Path $TestDrive '..'
      { Assert-TestDriveHome } | Should -Throw '*outside TestDrive*'
      $script:DotfilesHomeOverride = "$TestDrive-sibling"
      { Assert-TestDriveHome } | Should -Throw '*outside TestDrive*'
    } finally {
      $script:DotfilesHomeOverride = $saved
    }
  }

  It "refuses real-effect helpers once the override points outside TestDrive" {
    $saved = $script:DotfilesHomeOverride
    $marker = Join-Path $TestDrive 'must-survive.txt'
    Set-Content -LiteralPath $marker -Value 'x'
    try {
      $script:DotfilesHomeOverride = Join-Path ([IO.Path]::GetTempPath()) 'not-test-drive'
      { Reset-TestHome } | Should -Throw '*outside TestDrive*'
      { New-ConfigFixture } | Should -Throw '*outside TestDrive*'
    } finally {
      $script:DotfilesHomeOverride = $saved
    }
    Test-Path -LiteralPath (Join-Path ([IO.Path]::GetTempPath()) 'not-test-drive') | Should -BeFalse
    Test-Path -LiteralPath $marker | Should -BeTrue
  }
}

Describe "New-DirectoryStructure" {
  BeforeEach { Reset-TestHome }

  It "creates .config and git-repos/personal under the home" {
    New-DirectoryStructure | Out-Null
    Test-Path -LiteralPath (Join-Path (Get-DotfilesHome) '.config') -PathType Container | Should -BeTrue
    Test-Path -LiteralPath (Join-Segment (Get-DotfilesHome) 'git-repos/personal') -PathType Container | Should -BeTrue
  }

  It "reports each directory it creates" {
    $out = New-DirectoryStructure
    @($out).Count | Should -Be 2
    $out[0] | Should -BeLike 'The directory [[]*.config] has been created.'
  }

  It "leaves existing directories and their contents alone" {
    $keep = Join-Segment (Get-DotfilesHome) '.config/keep.txt'
    $null = New-Item -ItemType Directory -Path (Join-Path (Get-DotfilesHome) '.config')
    Set-Content -LiteralPath $keep -Value 'kept'
    $out = New-DirectoryStructure
    @($out).Count | Should -Be 1
    Get-Content -LiteralPath $keep | Should -Be 'kept'
  }

  It "is idempotent: a second run creates nothing" {
    New-DirectoryStructure | Out-Null
    @(New-DirectoryStructure).Count | Should -Be 0
  }

  It "keeps the original exception type and message when New-Item fails" {
    Mock New-Item { throw [System.IO.IOException]::new('mkdir exploded') }
    $caught = $null
    try { New-DirectoryStructure } catch { $caught = $_ }
    $caught.Exception | Should -BeOfType ([System.IO.IOException])
    $caught.Exception.Message | Should -Be 'mkdir exploded'
  }

  It "rethrows when a directory cannot be created" {
    # .NET rejects a NUL in a path on every OS, so the real New-Item fails and writes nothing.
    $saved = $script:DotfilesHomeOverride
    try {
      $script:DotfilesHomeOverride = Join-Path $TestDrive "bad`0home"
      (Get-DotfilesHome).StartsWith($TestDrive) | Should -BeTrue
      { New-DirectoryStructure 2>$null } | Should -Throw '*Null character in path*'
    } finally {
      $script:DotfilesHomeOverride = $saved
    }
  }
}

Describe "Set-GitConfigLink" {
  BeforeEach { New-ConfigFixture }

  It "links the home gitconfig to the repo's windows gitconfig" {
    Set-GitConfigLink | Out-Null
    $dest = Join-Path (Get-DotfilesHome) '.gitconfig'
    $item = Get-Item -LiteralPath $dest -Force
    $item.LinkType | Should -Be 'SymbolicLink'
    $item.Target | Should -Be (Join-Segment (Get-DotfilesHome) 'git-repos/personal/dotfiles/.gitconfig_windows')
    Get-Content -LiteralPath $dest | Should -Be 'windows gitconfig'
  }

  It "backs up a regular gitconfig once and links in its place" {
    $dest = Join-Path (Get-DotfilesHome) '.gitconfig'
    Set-Content -LiteralPath $dest -Value 'mine'
    Set-GitConfigLink | Out-Null
    Get-Content -LiteralPath "$dest.bak" | Should -Be 'mine'
    (Get-Item -LiteralPath $dest -Force).LinkType | Should -Be 'SymbolicLink'
    Set-GitConfigLink | Out-Null
    Get-Content -LiteralPath "$dest.bak" | Should -Be 'mine'
  }

  It "fails naming the missing source and leaves the home gitconfig alone" {
    $dest = Join-Path (Get-DotfilesHome) '.gitconfig'
    Set-Content -LiteralPath $dest -Value 'old'
    $source = Join-Segment (Get-DotfilesHome) 'git-repos/personal/dotfiles/.gitconfig_windows'
    Remove-Item -LiteralPath $source -Force
    { Set-GitConfigLink } | Should -Throw ".gitconfig_windows not found at $source"
    Get-Content -LiteralPath $dest | Should -Be 'old'
    Test-Path -LiteralPath "$dest.bak" | Should -BeFalse
  }

  It "deletes nothing at the destination" {
    Mock Remove-Item { throw 'Remove-Item must not run' }
    Mock New-SafeLink { }
    { Set-GitConfigLink } | Should -Not -Throw
    Should -Invoke Remove-Item -Times 0 -Exactly
  }
}

Describe "Invoke-DotfilesSetup" {
  BeforeEach {
    $script:markerPresent = $false
    Mock Test-SetupMarker                      { $script:markerPresent }
    Mock Write-SetupMarker                     { }
    $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
    Mock Set-MachineSetting                   { }
    Mock Install-ChocolateyPackage             { }
    Mock Update-SessionPath                    { }
    Mock Set-ExplorerOption                    { }
    Mock Install-WSL                           { }
    Mock Set-UserExecutionPolicy               { }
    Mock New-DirectoryStructure                { }
    Mock Set-GitConfigLink                        { }
    Mock Initialize-SshUserKey                 { }
    Mock Install-AiConfig                      { }
    Mock Set-ClaudeConfig                      { }
    Mock Set-CursorConfig                      { }
    Mock Set-PowerShellProfile                 { }
    Mock Set-NpmGlobalPackages                 { }
  }

  It "calls Set-MachineSetting" {
    Invoke-DotfilesSetup
    Should -Invoke Set-MachineSetting -Times 1 -Exactly
  }
  It "passes -Apply when there is no marker" {
    Invoke-DotfilesSetup
    Should -Invoke Set-MachineSetting -Times 1 -Exactly -ParameterFilter { $Apply }
  }
  It "does not pass -Apply when the marker is present and -Enforce is absent" {
    $script:markerPresent = $true
    Invoke-DotfilesSetup
    Should -Invoke Set-MachineSetting -Times 1 -Exactly -ParameterFilter { -not $Apply }
  }
  It "passes -Apply with -Enforce even when the marker is present" {
    $script:markerPresent = $true
    Invoke-DotfilesSetup -Enforce
    Should -Invoke Set-MachineSetting -Times 1 -Exactly -ParameterFilter { $Apply }
  }
  It "reads the marker once" {
    Invoke-DotfilesSetup
    Should -Invoke Test-SetupMarker -Times 1 -Exactly
  }
  It "calls Install-ChocolateyPackage" {
    Invoke-DotfilesSetup
    Should -Invoke Install-ChocolateyPackage -Times 1 -Exactly
  }
  It "calls Update-SessionPath and Set-ExplorerOption" {
    Invoke-DotfilesSetup
    Should -Invoke Update-SessionPath -Times 1 -Exactly
    Should -Invoke Set-ExplorerOption -Times 1 -Exactly
  }
  It "calls Install-WSL" {
    Invoke-DotfilesSetup
    Should -Invoke Install-WSL -Times 1 -Exactly
  }
  It "calls Set-UserExecutionPolicy" {
    Invoke-DotfilesSetup
    Should -Invoke Set-UserExecutionPolicy -Times 1 -Exactly
  }
  It "calls New-DirectoryStructure" {
    Invoke-DotfilesSetup
    Should -Invoke New-DirectoryStructure -Times 1 -Exactly
  }
  It "calls Set-GitConfigLink" {
    Invoke-DotfilesSetup
    Should -Invoke Set-GitConfigLink -Times 1 -Exactly
  }
  It "calls Initialize-SshUserKey" {
    Invoke-DotfilesSetup
    Should -Invoke Initialize-SshUserKey -Times 1 -Exactly
  }
  It "calls Install-AiConfig" {
    Invoke-DotfilesSetup
    Should -Invoke Install-AiConfig -Times 1 -Exactly
  }
  It "calls Set-ClaudeConfig" {
    Invoke-DotfilesSetup
    Should -Invoke Set-ClaudeConfig -Times 1 -Exactly
  }
  It "calls Set-CursorConfig" {
    Invoke-DotfilesSetup
    Should -Invoke Set-CursorConfig -Times 1 -Exactly
  }
  It "calls Set-PowerShellProfile" {
    Invoke-DotfilesSetup
    Should -Invoke Set-PowerShellProfile -Times 1 -Exactly
  }
  It "records a failed step when the profile cannot be linked and still runs npm" {
    $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { }
    Mock Set-PowerShellProfile { throw 'link refused' }
    { Invoke-DotfilesSetup } | Should -Not -Throw
    $script:FailedSteps | Should -Be @('Set-PowerShellProfile')
    Should -Invoke Set-NpmGlobalPackages -Times 1 -Exactly
  }
  It "calls Set-NpmGlobalPackages" {
    Invoke-DotfilesSetup
    Should -Invoke Set-NpmGlobalPackages -Times 1 -Exactly
  }

  Context "marker" {
    BeforeEach { Mock Write-Information { } }

    It "writes the marker when the settings step recorded no failure" {
      Invoke-DotfilesSetup
      Should -Invoke Write-SetupMarker -Times 1 -Exactly
    }

    It "does not write the marker when the settings step failed" {
      Mock Set-MachineSetting { throw 'settings boom' }
      Invoke-DotfilesSetup
      Should -Invoke Write-SetupMarker -Times 0 -Exactly
      $script:FailedSteps | Should -Contain 'Set-MachineSetting'
    }

    It "still writes the marker when a later step failed but settings did not" {
      Mock Install-WSL { throw 'wsl boom' }
      Invoke-DotfilesSetup
      Should -Invoke Write-SetupMarker -Times 1 -Exactly
    }

    It "does not write the marker when settings only reported drift" {
      $script:markerPresent = $true
      Invoke-DotfilesSetup
      Should -Invoke Write-SetupMarker -Times 0 -Exactly
    }

    It "rewrites an existing marker with -Enforce" {
      $script:markerPresent = $true
      Invoke-DotfilesSetup -Enforce
      Should -Invoke Write-SetupMarker -Times 1 -Exactly
    }

    It "runs the marker write before the package step" {
      $script:seq = [System.Collections.Generic.List[string]]::new()
      Mock Write-SetupMarker { $script:seq.Add('marker') }
      Mock Install-ChocolateyPackage { $script:seq.Add('choco') }
      Invoke-DotfilesSetup
      $script:seq -join ',' | Should -Be 'marker,choco'
    }
  }
}

Describe "Test-IsCruncher" {
  AfterEach { $script:ComputerNameOverride = 'test-host' }

  It "is true for cruncher in any case" {
    foreach ($name in 'cruncher', 'CRUNCHER', 'Cruncher') {
      $script:ComputerNameOverride = $name
      Test-IsCruncher | Should -BeTrue
    }
  }
  It "is false for another name, including one that merely contains cruncher" {
    foreach ($name in 'workstation', 'cruncher2', 'xcruncher') {
      $script:ComputerNameOverride = $name
      Test-IsCruncher | Should -BeFalse
    }
  }
  It "reads COMPUTERNAME when no override is set" {
    $saved = $env:COMPUTERNAME
    try {
      $script:ComputerNameOverride = $null
      $env:COMPUTERNAME = 'CRUNCHER'
      Test-IsCruncher | Should -BeTrue
      $env:COMPUTERNAME = 'laptop'
      Test-IsCruncher | Should -BeFalse
    }
    finally {
      $script:ComputerNameOverride = 'test-host'
      if ($null -eq $saved) { Remove-Item -LiteralPath 'Env:COMPUTERNAME' -ErrorAction SilentlyContinue } else { $env:COMPUTERNAME = $saved }
    }
  }
}

Describe "Get-WslConfigPath" {
  It "uses the override when set" {
    $script:WslConfigPathOverride = Join-Path $TestDrive 'override-wslconfig'
    Get-WslConfigPath | Should -Be (Join-Path $TestDrive 'override-wslconfig')
  }
  It "falls back to .wslconfig under USERPROFILE" {
    $saved = $env:USERPROFILE
    $savedOverride = $script:WslConfigPathOverride
    try {
      $script:WslConfigPathOverride = $null
      $env:USERPROFILE = Join-Path $TestDrive 'profile'
      Get-WslConfigPath | Should -Be (Join-Path (Join-Path $TestDrive 'profile') '.wslconfig')
    }
    finally {
      $env:USERPROFILE = $saved
      $script:WslConfigPathOverride = $savedOverride
    }
  }
}

Describe "Set-IniValue" {
  It "appends the section and key to an empty file" {
    $r = @(Set-IniValue -Line @() -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1')
    $r | Should -Be @('[wsl2]', 'vmIdleTimeout=-1')
  }
  It "replaces an existing key in place, matching section and key case-insensitively" {
    $in = @('[general]', 'a=1', '[WSL2]', 'x=1', 'VMIDLETIMEOUT = 5', 'y=2')
    $r = @(Set-IniValue -Line $in -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1')
    $r | Should -Be @('[general]', 'a=1', '[WSL2]', 'x=1', 'vmIdleTimeout=-1', 'y=2')
  }
  It "leaves a line that already has the value untouched, spacing included" {
    $in = @('[wsl2]', 'vmIdleTimeout = -1')
    @(Set-IniValue -Line $in -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1') | Should -Be $in
  }
  It "appends a missing key after the last line of its section, before the next section" {
    $in = @('[wsl2]', 'memory=8GB', '', '[general]', 'g=1')
    $r = @(Set-IniValue -Line $in -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1')
    $r | Should -Be @('[wsl2]', 'memory=8GB', 'vmIdleTimeout=-1', '', '[general]', 'g=1')
  }
  It "appends a missing section after a blank line and keeps every other line" {
    $in = @('# comment', '[wsl2]', 'memory=8GB')
    $r = @(Set-IniValue -Line $in -Section 'general' -Key 'instanceIdleTimeout' -Value '-1')
    $r | Should -Be @('# comment', '[wsl2]', 'memory=8GB', '', '[general]', 'instanceIdleTimeout=-1')
  }
  It "replaces the key in every occurrence of a duplicated section" {
    $in = @('[wsl2]', 'vmIdleTimeout=5', '[x]', 'a=1', '[wsl2]', 'vmIdleTimeout=7')
    $r = @(Set-IniValue -Line $in -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1')
    $r | Should -Be @('[wsl2]', 'vmIdleTimeout=-1', '[x]', 'a=1', '[wsl2]', 'vmIdleTimeout=-1')
  }
  It "recognises a section header with a trailing comment" {
    $in = @('[wsl2] # networking', 'vmIdleTimeout=5', '[general]')
    $r = @(Set-IniValue -Line $in -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1')
    $r | Should -Be @('[wsl2] # networking', 'vmIdleTimeout=-1', '[general]')
  }
  It "treats a value that differs only in case as different" {
    $r = @(Set-IniValue -Line @('[wsl2]', 'networkingMode=Mirrored') -Section 'wsl2' -Key 'networkingMode' -Value 'mirrored')
    # -BeExactly on the joined text: Should -Be compares strings case-insensitively.
    ($r -join "`n") | Should -BeExactly (@('[wsl2]', 'networkingMode=mirrored') -join "`n")
  }
  It "does not treat a commented-out key as the key" {
    $in = @('[wsl2]', '# vmIdleTimeout=5')
    $r = @(Set-IniValue -Line $in -Section 'wsl2' -Key 'vmIdleTimeout' -Value '-1')
    $r | Should -Be @('[wsl2]', '# vmIdleTimeout=5', 'vmIdleTimeout=-1')
  }
}

Describe "Set-WslConfig" {
  BeforeEach {
    $script:wslConfig = Join-Path $TestDrive 'wslconfig'
    if (Test-Path -LiteralPath $script:wslConfig) { Remove-Item -LiteralPath $script:wslConfig -Force }
    $script:WslConfigPathOverride = $script:wslConfig
    $script:info = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { $script:info.Add("$MessageData") }
    Mock wsl { throw "unmocked call: wsl $args" }
  }
  AfterEach { $script:WslConfigPathOverride = Join-Path $TestDrive 'wslconfig-guard' }

  It "creates the file with the three keys when it is absent, as UTF-8 without a BOM" {
    Set-WslConfig
    [IO.File]::ReadAllLines($script:wslConfig) | Should -Be @(
      '[wsl2]', 'networkingMode=mirrored', 'vmIdleTimeout=-1', '', '[general]', 'instanceIdleTimeout=-1')
    ([IO.File]::ReadAllBytes($script:wslConfig))[0] | Should -Not -Be 0xEF
  }
  It "keeps other keys, other sections and comments" {
    [IO.File]::WriteAllText($script:wslConfig, "# mine`r`n[wsl2]`r`nmemory=8GB`r`n[interop]`r`nenabled=true`r`n")
    Set-WslConfig
    $lines = [IO.File]::ReadAllLines($script:wslConfig)
    $lines | Should -Contain '# mine'
    $lines | Should -Contain 'memory=8GB'
    $lines | Should -Contain '[interop]'
    $lines | Should -Contain 'enabled=true'
    $lines | Should -Contain 'networkingMode=mirrored'
    $lines | Should -Contain 'vmIdleTimeout=-1'
    $lines | Should -Contain 'instanceIdleTimeout=-1'
  }
  It "replaces a differing value in place" {
    [IO.File]::WriteAllText($script:wslConfig, "[wsl2]`r`nnetworkingMode=nat`r`nmemory=8GB`r`nvmIdleTimeout=-1`r`n[general]`r`ninstanceIdleTimeout=-1`r`n")
    Set-WslConfig
    [IO.File]::ReadAllLines($script:wslConfig) | Should -Be @(
      '[wsl2]', 'networkingMode=mirrored', 'memory=8GB', 'vmIdleTimeout=-1', '[general]', 'instanceIdleTimeout=-1')
  }
  It "does not write when the file already holds the three values" {
    $text = "[wsl2]`r`nnetworkingMode=mirrored`r`nvmIdleTimeout=-1`r`n`r`n[general]`r`ninstanceIdleTimeout=-1`r`n"
    [IO.File]::WriteAllText($script:wslConfig, $text)
    $old = [DateTime]::new(2000, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
    (Get-Item -LiteralPath $script:wslConfig).LastWriteTimeUtc = $old
    Set-WslConfig
    (Get-Item -LiteralPath $script:wslConfig).LastWriteTimeUtc | Should -Be $old
    [IO.File]::ReadAllText($script:wslConfig) | Should -Be $text
  }
  It "rewrites a value that differs only in case" {
    [IO.File]::WriteAllText($script:wslConfig, "[wsl2]`r`nnetworkingMode=Mirrored`r`nvmIdleTimeout=-1`r`n[general]`r`ninstanceIdleTimeout=-1`r`n")
    Set-WslConfig
    # -ccontains: Should -Contain compares case-insensitively and would accept the old value.
    $lines = [IO.File]::ReadAllLines($script:wslConfig)
    ($lines -ccontains 'networkingMode=mirrored') | Should -BeTrue
    ($lines -ccontains 'networkingMode=Mirrored') | Should -BeFalse
  }
  It "keeps LF line endings for an LF file" {
    [IO.File]::WriteAllText($script:wslConfig, "[wsl2]`nmemory=8GB`n")
    Set-WslConfig
    $raw = [IO.File]::ReadAllText($script:wslConfig)
    $raw | Should -Not -Match "`r"
    $raw | Should -Be "[wsl2]`nmemory=8GB`nnetworkingMode=mirrored`nvmIdleTimeout=-1`n`n[general]`ninstanceIdleTimeout=-1`n"
  }
  It "keeps CRLF line endings for a CRLF file" {
    [IO.File]::WriteAllText($script:wslConfig, "[wsl2]`r`nmemory=8GB`r`n")
    Set-WslConfig
    $raw = [IO.File]::ReadAllText($script:wslConfig)
    $raw | Should -Be "[wsl2]`r`nmemory=8GB`r`nnetworkingMode=mirrored`r`nvmIdleTimeout=-1`r`n`r`n[general]`r`ninstanceIdleTimeout=-1`r`n"
  }
  It "says the change applies after wsl --shutdown and never calls wsl" {
    Set-WslConfig
    $script:info | Should -Contain 'WSL networking changes apply after: wsl --shutdown'
    Should -Invoke wsl -Times 0 -Exactly
  }
}

Describe "Get-WslDefaultDistro" {
  BeforeEach {
    $script:lxss = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    Mock Get-ItemProperty { throw "unmocked Get-ItemProperty $Path" }
  }
  It "throws naming the key when DistributionName cannot be read" {
    Mock Get-ItemProperty { [pscustomobject]@{ DefaultDistribution = '{abc}' } } -ParameterFilter { $Path -eq $script:lxss }
    Mock Get-ItemProperty { throw 'no such value' } -ParameterFilter { $Path -eq "$($script:lxss)\{abc}" }
    { Get-WslDefaultDistro } | Should -Throw '*DistributionName*{abc}*'
  }
  It "returns the DistributionName of the key named by DefaultDistribution" {
    Mock Get-ItemProperty { [pscustomobject]@{ DefaultDistribution = '{abc}' } } -ParameterFilter { $Path -eq $script:lxss }
    Mock Get-ItemProperty { [pscustomobject]@{ DistributionName = 'Ubuntu-26.04' } } -ParameterFilter { $Path -eq "$($script:lxss)\{abc}" }
    Get-WslDefaultDistro | Should -Be 'Ubuntu-26.04'
  }
  It "throws naming the key when the Lxss key cannot be read" {
    Mock Get-ItemProperty { throw 'no such key' } -ParameterFilter { $Path -eq $script:lxss }
    { Get-WslDefaultDistro } | Should -Throw '*Lxss*'
  }
  It "throws naming the key when no default distribution is set" {
    Mock Get-ItemProperty { [pscustomobject]@{ DefaultDistribution = $null } } -ParameterFilter { $Path -eq $script:lxss }
    { Get-WslDefaultDistro } | Should -Throw '*DefaultDistribution*'
  }
}

Describe "Register-WslBootTask" {
  BeforeEach {
    $script:registered = [System.Collections.Generic.List[object]]::new()
    Mock Get-WslDefaultDistro { 'Ubuntu-26.04' }
    Mock New-ScheduledTaskAction { [pscustomobject]@{ Execute = $Execute; Argument = $Argument } }
    Mock New-ScheduledTaskTrigger { [pscustomobject]@{ AtStartup = [bool]$AtStartup } }
    Mock New-ScheduledTaskPrincipal { [pscustomobject]@{ UserId = $UserId; LogonType = "$LogonType" } }
    Mock New-ScheduledTaskSettingsSet { [pscustomobject]@{ Battery = [bool]$AllowStartIfOnBatteries; NoStop = [bool]$DontStopIfGoingOnBatteries } }
    # The doubles above are pscustomobjects, so the mock sits on the untyped wrapper, not on the
    # real cmdlet (whose CimInstance[] conversion rejects them on Windows).
    Mock Invoke-RegisterScheduledTask { $script:registered.Add([pscustomobject]@{ TaskName = $TaskName; Action = $Action; Trigger = $Trigger; Principal = $Principal; Settings = $Settings }) }
    Mock Write-Information { }
  }

  It "registers dotfiles-wsl-boot with wsl.exe, an at-startup trigger, an S4U principal and battery-safe settings" {
    Register-WslBootTask
    $script:registered.Count | Should -Be 1
    $t = $script:registered[0]
    $t.TaskName | Should -Be 'dotfiles-wsl-boot'
    $t.Action.Execute | Should -Be 'wsl.exe'
    $t.Action.Argument | Should -Be '-d Ubuntu-26.04 --exec /bin/true'
    $t.Trigger.AtStartup | Should -BeTrue
    $t.Principal.LogonType | Should -Be 'S4U'
    $t.Principal.UserId | Should -Be "$($env:USERDOMAIN)\$($env:USERNAME)"
    $t.Settings.Battery | Should -BeTrue
    $t.Settings.NoStop | Should -BeTrue
  }
  It "registers nothing and fails when the default distribution is unknown" {
    Mock Get-WslDefaultDistro { throw 'no default distribution' }
    { Register-WslBootTask } | Should -Throw '*no default distribution*'
    Should -Invoke Invoke-RegisterScheduledTask -Times 0 -Exactly
  }
}

Describe "Invoke-RegisterScheduledTask" {
  # Runs only where Register-ScheduledTask is this file's untyped stub: on Windows the real
  # cmdlet's CimInstance[] conversion rejects any double, which is why the wrapper exists.
  It "passes every part through and forces replacement of an earlier definition" -Skip:$IsWindows {
    $script:taskCall = $null
    Mock Register-ScheduledTask { $script:taskCall = [pscustomobject]@{ TaskName = $TaskName; Action = $Action; Trigger = $Trigger; Principal = $Principal; Settings = $Settings; Force = [bool]$Force } }
    Invoke-RegisterScheduledTask -TaskName 't' -Action 'a' -Trigger 'tr' -Principal 'p' -Settings 's'
    $script:taskCall.TaskName | Should -Be 't'
    $script:taskCall.Action | Should -Be 'a'
    $script:taskCall.Trigger | Should -Be 'tr'
    $script:taskCall.Principal | Should -Be 'p'
    $script:taskCall.Settings | Should -Be 's'
    $script:taskCall.Force | Should -BeTrue
  }
  # -ErrorAction Stop is what turns a non-terminating registration error into a throw that
  # fails the setup step; without it the step would report success.
  It "throws when registration writes an error" -Skip:$IsWindows {
    Mock Register-ScheduledTask { Write-Error 'access denied' }
    { Invoke-RegisterScheduledTask -TaskName 't' -Action 'a' -Trigger 'tr' -Principal 'p' -Settings 's' } | Should -Throw '*access denied*'
  }
}

Describe "Invoke-DotfilesSetup on cruncher" {
  BeforeEach {
    $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
    $script:order = [System.Collections.Generic.List[string]]::new()
    $script:info = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { $script:info.Add("$MessageData") }
    Mock Test-SetupMarker { $false }
    foreach ($name in @('Set-MachineSetting', 'Write-SetupMarker', 'Install-ChocolateyPackage', 'Update-SessionPath',
        'Set-ExplorerOption', 'Set-UserExecutionPolicy', 'Install-WSL', 'Install-OpenSshServer', 'Set-OpenSshServerConfig',
        'Set-WslConfig', 'Register-WslBootTask', 'New-DirectoryStructure', 'Set-GitConfigLink', 'Initialize-SshUserKey', 'Install-AiConfig',
        'Set-ClaudeConfig', 'Set-CursorConfig', 'Set-PowerShellProfile', 'Set-NpmGlobalPackages')) {
      Mock $name ([scriptblock]::Create("`$script:order.Add('$name')"))
    }
  }
  AfterEach { $script:ComputerNameOverride = 'test-host' }

  It "runs the four steps right after Install-WSL, in order" {
    $script:ComputerNameOverride = 'cruncher'
    Invoke-DotfilesSetup
    $script:order -join ',' | Should -Be ('Set-MachineSetting,Write-SetupMarker,Install-ChocolateyPackage,Update-SessionPath,' +
      'Set-ExplorerOption,Set-UserExecutionPolicy,Install-WSL,Install-OpenSshServer,Set-OpenSshServerConfig,Set-WslConfig,' +
      'Register-WslBootTask,New-DirectoryStructure,Set-GitConfigLink,Initialize-SshUserKey,Install-AiConfig,Set-ClaudeConfig,' +
      'Set-CursorConfig,Set-PowerShellProfile,Set-NpmGlobalPackages')
  }
  It "runs none of the four on another machine and says why" {
    $script:ComputerNameOverride = 'workstation'
    Invoke-DotfilesSetup
    foreach ($name in 'Install-OpenSshServer', 'Set-OpenSshServerConfig', 'Set-WslConfig', 'Register-WslBootTask') {
      Should -Invoke $name -Times 0 -Exactly
    }
    $script:info | Should -Contain 'skip: OpenSSH server and WSL networking run on cruncher only'
  }
  It "skips the sshd configuration after the install step failed and still runs the WSL steps" {
    $script:ComputerNameOverride = 'cruncher'
    Mock Install-OpenSshServer { throw 'msi boom' }
    Invoke-DotfilesSetup
    Should -Invoke Set-OpenSshServerConfig -Times 0 -Exactly
    Should -Invoke Set-WslConfig -Times 1 -Exactly
    Should -Invoke Register-WslBootTask -Times 1 -Exactly
    $script:FailedSteps | Should -Be @('Install-OpenSshServer')
    $script:info | Should -Contain 'skip: Set-OpenSshServerConfig after Install-OpenSshServer failed'
  }
  It "configures sshd when an earlier unrelated step had already failed" {
    $script:ComputerNameOverride = 'cruncher'
    $script:FailedSteps.Add('Set-ExplorerOption')
    Invoke-DotfilesSetup
    Should -Invoke Set-OpenSshServerConfig -Times 1 -Exactly
  }
}

Describe "Invoke-DotfilesUpdate" {
  BeforeEach {
    $script:RestartInProgress = $false
    Mock choco                 { $global:LASTEXITCODE = 0 } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--limit-output' }
    Mock choco                 { $global:LASTEXITCODE = 0 } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' }
    Mock Install-WindowsUpdate { }
    Mock Install-AiConfig      { }
    Mock Set-PowerShellProfile { }
    Mock Update-PowerShellModule { }
    Mock Set-NpmGlobalPackages { }
    Mock Write-Output          { }
  }

  It "runs choco upgrade all -y" {
    Invoke-DotfilesUpdate
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "calls Install-WindowsUpdate" {
    Invoke-DotfilesUpdate
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "updates the PowerShell modules through the wrapper, not the current directory" {
    Invoke-DotfilesUpdate
    Should -Invoke Update-PowerShellModule -Times 1 -Exactly
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "calls Set-PowerShellProfile so a provisioned machine gets the profile" {
    Invoke-DotfilesUpdate
    Should -Invoke Set-PowerShellProfile -Times 1 -Exactly
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "calls Install-AiConfig to pull latest config" {
    Invoke-DotfilesUpdate
    Should -Invoke Install-AiConfig -Times 1 -Exactly
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "calls Set-NpmGlobalPackages to update npm globals" {
    Invoke-DotfilesUpdate
    Should -Invoke Set-NpmGlobalPackages -Times 1 -Exactly
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "warns and carries on when the profile cannot be linked" {
    Mock Set-PowerShellProfile { throw 'link refused' }
    Mock Write-Warning { }
    { Invoke-DotfilesUpdate } | Should -Not -Throw
    Should -Invoke Write-Warning -ParameterFilter { $Message -like 'PowerShell profile not linked:*link refused*' } -Times 1 -Exactly
    Should -Invoke Set-NpmGlobalPackages -Times 1 -Exactly
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "passes -Reboot to Install-WindowsUpdate" {
    Invoke-DotfilesUpdate -Reboot
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly -ParameterFilter { $Reboot }
  }
  It "does not pass -Reboot by default" {
    Invoke-DotfilesUpdate
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly -ParameterFilter { -not $Reboot }
  }
}

Describe "Invoke-DotfilesUpdate chocolatey outcomes" {
  BeforeEach {
    $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
    $script:RestartInProgress = $false
    $script:RebootRequired = $false
    $script:upgradeExit = 0
    Mock Write-Information { }
    Mock choco { $global:LASTEXITCODE = 0 } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--limit-output' }
    Mock choco { $global:LASTEXITCODE = $script:upgradeExit } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' }
    Mock Install-WindowsUpdate { }
    Mock Install-AiConfig { }
    Mock Set-PowerShellProfile { }
    Mock Update-PowerShellModule { }
    Mock Set-NpmGlobalPackages { }
  }

  It "fails only the choco step on another exit code and runs the later steps" {
    $script:upgradeExit = 9
    Invoke-DotfilesUpdate
    $script:FailedSteps | Should -Be @('choco upgrade')
    Should -Invoke Update-PowerShellModule -Times 1 -Exactly
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly
  }

  It "ends -update with no later step on 1641" {
    $script:upgradeExit = 1641
    Invoke-DotfilesUpdate
    $script:FailedSteps.Count | Should -Be 0
    Should -Invoke Update-PowerShellModule -Times 0 -Exactly
    Should -Invoke Install-AiConfig -Times 0 -Exactly
    Should -Invoke Set-NpmGlobalPackages -Times 0 -Exactly
    Should -Invoke Install-WindowsUpdate -Times 0 -Exactly
  }

  It "runs the later steps after 3010" {
    $script:upgradeExit = 3010
    Invoke-DotfilesUpdate
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly
    $script:RebootRequired | Should -BeTrue
  }
}

Describe "COM update wrappers" {
  # On macOS/Linux, New-Object lacks the -ComObject parameter entirely, so
  # parameter binding fails before any mock can intercept. We override
  # New-Object as a global function inside this Describe so the script's
  # `New-Object -ComObject ...` calls resolve to our stub.
  BeforeAll {
    function global:New-Object {
      param(
        [Parameter(Position=0)] [string]$TypeName,
        [string]$ComObject,
        [object[]]$ArgumentList,
        [hashtable]$Property
      )
      [PSCustomObject]@{ ComObject = $ComObject; TypeName = $TypeName }
    }
    # Route the mocked wrappers to their real bodies, which call the New-Object stub above.
    Mock Get-UpdateSearcher  { & $global:RealUpdateWrapper['Get-UpdateSearcher']  } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateSession   { & $global:RealUpdateWrapper['Get-UpdateSession']   } -ParameterFilter { $args.Count -eq 0 }
    Mock Get-UpdateInstaller { & $global:RealUpdateWrapper['Get-UpdateInstaller'] } -ParameterFilter { $args.Count -eq 0 }
  }
  AfterAll {
    Remove-Item -LiteralPath "function:New-Object" -ErrorAction SilentlyContinue
  }

  It "Get-UpdateSearcher creates Microsoft.Update.Searcher COM object" {
    $result = Get-UpdateSearcher
    $result.ComObject | Should -Be 'Microsoft.Update.Searcher'
  }
  It "Get-UpdateSession creates Microsoft.Update.Session COM object" {
    $result = Get-UpdateSession
    $result.ComObject | Should -Be 'Microsoft.Update.Session'
  }
  It "Get-UpdateInstaller creates Microsoft.Update.Installer COM object" {
    $result = Get-UpdateInstaller
    $result.ComObject | Should -Be 'Microsoft.Update.Installer'
  }
}

Describe "COM update wrappers stub cleanup" {
  It "leaves the real New-Object cmdlet in place once the stub's Describe has finished" {
    (Get-Command New-Object).CommandType | Should -Be 'Cmdlet'
  }
}

Describe "New-SafeLink" {
  BeforeEach {
    Reset-TestHome
    $script:work = Join-Path (Get-DotfilesHome) 'work'
    $null = New-Item -ItemType Directory -Path $script:work
    $script:target = Join-Path $script:work 'target.json'
    Set-Content -LiteralPath $script:target -Value 'target data'
    $script:link = Join-Path $script:work 'link.json'
  }

  It "creates a symlink to the target when the link is absent" {
    $out = New-SafeLink -Target $script:target -Link $script:link
    $item = Get-Item -LiteralPath $script:link -Force
    $item.LinkType | Should -Be 'SymbolicLink'
    $item.Target | Should -Be $script:target
    Get-Content -LiteralPath $script:link | Should -Be 'target data'
    $out | Should -BeLike 'Linked: *'
  }

  It "creates a junction to a directory target" -Skip:(-not $IsWindows) {
    $dir = Join-Path $script:work 'dir'
    $null = New-Item -ItemType Directory -Path $dir
    $jl = Join-Path $script:work 'junc'
    New-SafeLink -Target $dir -Link $jl -Junction | Out-Null
    $item = Get-Item -LiteralPath $jl -Force
    $item.LinkType | Should -Be 'Junction'
    @($item.Target)[0] | Should -Be $dir
  }

  It "relinks a link whose stored target is relative, even when the cwd makes it resolve to the target" {
    $home1 = Get-DotfilesHome
    $null = New-Item -ItemType SymbolicLink -Path $script:link -Target 'work/target.json'
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    # GetFullPath resolves against the .NET process directory, which Set-Location does not move.
    $savedDir = [Environment]::CurrentDirectory
    [Environment]::CurrentDirectory = $home1
    try {
      $out = New-SafeLink -Target $script:target -Link $script:link
    } finally {
      [Environment]::CurrentDirectory = $savedDir
    }
    Should -Invoke New-Item -Times 1 -Exactly
    (Get-Item -LiteralPath $script:link -Force).Target | Should -Be $script:target
    $out | Should -BeLike 'Linked: *'
  }

  It "leaves a correct symlink alone and creates nothing" {
    New-SafeLink -Target $script:target -Link $script:link | Out-Null
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    $out = New-SafeLink -Target $script:target -Link $script:link
    Should -Invoke New-Item -Times 0 -Exactly
    $out | Should -BeLike 'Already linked: *'
    (Get-Item -LiteralPath $script:link -Force).Target | Should -Be $script:target
  }

  It "leaves a correct junction alone and creates nothing" -Skip:(-not $IsWindows) {
    $dir = Join-Path $script:work 'dir'
    $null = New-Item -ItemType Directory -Path $dir
    $jl = Join-Path $script:work 'junc'
    New-SafeLink -Target $dir -Link $jl -Junction | Out-Null
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    New-SafeLink -Target $dir -Link $jl -Junction | Out-Null
    Should -Invoke New-Item -Times 0 -Exactly
  }

  It "treats a target with a . segment as already linked (normalised)" {
    New-SafeLink -Target $script:target -Link $script:link | Out-Null
    $dotted = Join-Path (Join-Path $script:work '.') 'target.json'
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    New-SafeLink -Target $dotted -Link $script:link | Out-Null
    Should -Invoke New-Item -Times 0 -Exactly
    (Get-Item -LiteralPath $script:link -Force).Target | Should -Be $script:target
  }

  It "treats a target with a trailing separator as already linked (normalised)" {
    $dir = Join-Path $script:work 'dir'
    $null = New-Item -ItemType Directory -Path $dir
    $dl = Join-Path $script:work 'dirlink'
    New-SafeLink -Target $dir -Link $dl | Out-Null
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    New-SafeLink -Target ($dir + [IO.Path]::DirectorySeparatorChar) -Link $dl | Out-Null
    Should -Invoke New-Item -Times 0 -Exactly
    (Get-Item -LiteralPath $dl -Force).Target | Should -Be $dir
  }

  It "treats a junction target with a . segment as already linked (normalised)" -Skip:(-not $IsWindows) {
    $dir = Join-Path $script:work 'dir'
    $null = New-Item -ItemType Directory -Path $dir
    $jl = Join-Path $script:work 'junc'
    New-SafeLink -Target $dir -Link $jl -Junction | Out-Null
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    New-SafeLink -Target (Join-Path (Join-Path $script:work '.') 'dir') -Link $jl -Junction | Out-Null
    Should -Invoke New-Item -Times 0 -Exactly
    @((Get-Item -LiteralPath $jl -Force).Target)[0] | Should -Be $dir
  }

  It "repoints a link whose target changed, without touching either target" {
    $other = Join-Path $script:work 'other.json'
    Set-Content -LiteralPath $other -Value 'other data'
    New-SafeLink -Target $script:target -Link $script:link | Out-Null
    New-SafeLink -Target $other -Link $script:link | Out-Null
    (Get-Item -LiteralPath $script:link -Force).Target | Should -Be $other
    Get-Content -LiteralPath $script:target | Should -Be 'target data'
    Get-Content -LiteralPath $other | Should -Be 'other data'
    Test-Path -LiteralPath "$($script:link).bak" | Should -BeFalse
  }

  It "keeps a real file as .bak before linking" {
    Set-Content -LiteralPath $script:link -Value 'user data'
    $out = New-SafeLink -Target $script:target -Link $script:link
    Get-Content -LiteralPath "$($script:link).bak" | Should -Be 'user data'
    (Get-Item -LiteralPath $script:link -Force).LinkType | Should -Be 'SymbolicLink'
    $out | Should -Contain "Backed up: $($script:link) -> $($script:link).bak"
  }

  # A OneDrive Files On-Demand placeholder has the ReparsePoint attribute but is neither a
  # symlink nor a junction (LinkType and Target are $null); it holds the user's data.
  It "backs up an item that only carries the ReparsePoint attribute instead of deleting it" {
    Set-Content -LiteralPath $script:link -Value 'placeholder data'
    $script:deleteCalls = 0
    $placeholder = [PSCustomObject]@{
      Attributes = [IO.FileAttributes]'Archive, ReparsePoint'
      LinkType   = $null
      Target     = $null
    }
    $placeholder | Add-Member -MemberType ScriptMethod -Name Delete -Value { $script:deleteCalls++ }
    $linkPath = $script:link
    Mock Get-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('Get-Item') @PesterBoundParameters }
    Mock Get-Item { $placeholder }.GetNewClosure() -ParameterFilter { $LiteralPath -eq $linkPath }
    $out = New-SafeLink -Target $script:target -Link $script:link
    $script:deleteCalls | Should -Be 0
    Get-Content -LiteralPath "$($script:link).bak" | Should -Be 'placeholder data'
    $out | Should -Contain "Backed up: $($script:link) -> $($script:link).bak"
  }

  It "keeps a real directory and its contents as .bak before linking" {
    $null = New-Item -ItemType Directory -Path $script:link
    Set-Content -LiteralPath (Join-Path $script:link 'inside.txt') -Value 'inside'
    New-SafeLink -Target $script:target -Link $script:link | Out-Null
    Get-Content -LiteralPath (Join-Path "$($script:link).bak" 'inside.txt') | Should -Be 'inside'
    (Get-Item -LiteralPath $script:link -Force).LinkType | Should -Be 'SymbolicLink'
  }

  It "throws and changes nothing when .bak already exists" {
    Set-Content -LiteralPath $script:link -Value 'user data'
    Set-Content -LiteralPath "$($script:link).bak" -Value 'earlier backup'
    { New-SafeLink -Target $script:target -Link $script:link } | Should -Throw '*already exists*'
    Get-Content -LiteralPath $script:link | Should -Be 'user data'
    Get-Content -LiteralPath "$($script:link).bak" | Should -Be 'earlier backup'
    (Get-Item -LiteralPath $script:link -Force).LinkType | Should -BeNullOrEmpty
  }

  # An empty -Target makes the real New-Item throw on every OS, with no mock.
  It "restores the backup and rethrows when link creation fails" {
    Set-Content -LiteralPath $script:link -Value 'user data'
    { New-SafeLink -Target '' -Link $script:link } | Should -Throw
    Get-Content -LiteralPath $script:link | Should -Be 'user data'
    (Get-Item -LiteralPath $script:link -Force).LinkType | Should -BeNullOrEmpty
    Test-Path -LiteralPath "$($script:link).bak" | Should -BeFalse
  }

  It "restores nothing when creation fails after only a link was removed" {
    New-SafeLink -Target $script:target -Link $script:link | Out-Null
    { New-SafeLink -Target '' -Link $script:link } | Should -Throw
    Test-Path -LiteralPath "$($script:link).bak" | Should -BeFalse
    Get-Item -LiteralPath $script:link -Force -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    Get-Content -LiteralPath $script:target | Should -Be 'target data'
  }

  It "removes only the link, never the old target's contents, when relinking a directory" {
    $old = Join-Path $script:work 'old-dir'
    $new = Join-Path $script:work 'new-dir'
    $null = New-Item -ItemType Directory -Path $old, $new
    Set-Content -LiteralPath (Join-Path $old 'keep.txt') -Value 'keep'
    $dl = Join-Path $script:work 'dirlink'
    New-SafeLink -Target $old -Link $dl -Junction:$IsWindows | Out-Null
    # Remove-Item -Recurse can walk into a link's target under Windows PowerShell 5.1, and on
    # Linux it removes the link alone, so the data check cannot tell the two apart: assert the
    # link is removed without Remove-Item at all.
    Mock Remove-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('Remove-Item') @PesterBoundParameters }
    New-SafeLink -Target $new -Link $dl -Junction:$IsWindows | Out-Null
    Should -Invoke Remove-Item -Times 0 -Exactly
    Get-Content -LiteralPath (Join-Path $old 'keep.txt') | Should -Be 'keep'
    @((Get-Item -LiteralPath $dl -Force).Target)[0] | Should -Be $new
  }
}

Describe "Install-AiConfig" {
  BeforeEach {
    $global:LASTEXITCODE = 0
    Mock git          { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq $script:aiConfigPath }
    Mock git          { } -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq $script:aiConfigPath -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' }
    Mock Write-Output { }
    Mock Test-Path    { $false }
  }

  It "calls git clone when ai-config directory is absent" {
    Mock Test-Path { $false } -ParameterFilter { $Path -eq $script:aiConfigPath }
    Install-AiConfig
    Should -Invoke git -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq $script:aiConfigPath } -Times 1 -Exactly
    Should -Invoke git -ParameterFilter { $args -contains 'pull' } -Times 0 -Exactly
  }

  It "calls git pull when ai-config directory is present" {
    Mock Test-Path { $true } -ParameterFilter { $Path -eq $script:aiConfigPath }
    Install-AiConfig
    Should -Invoke git -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq $script:aiConfigPath -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' } -Times 1 -Exactly
    Should -Invoke git -ParameterFilter { $args -contains 'clone' } -Times 0 -Exactly
  }

  It "throws when git clone fails" {
    Mock Test-Path { $false } -ParameterFilter { $Path -eq $script:aiConfigPath }
    Mock git { $global:LASTEXITCODE = 1 } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq $script:aiConfigPath }
    { Install-AiConfig } | Should -Throw -ExpectedMessage 'git clone failed with exit code 1: register %USERPROFILE%\.ssh\github_rsa.pub on GitHub (see Initialize-SshUserKey), then re-run'
    Should -Invoke git -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq $script:aiConfigPath } -Times 1 -Exactly
  }

  It "throws when git pull fails" {
    Mock Test-Path { $true } -ParameterFilter { $Path -eq $script:aiConfigPath }
    Mock git { $global:LASTEXITCODE = 1 } -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq $script:aiConfigPath -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' }
    { Install-AiConfig } | Should -Throw '*git pull failed*'
    Should -Invoke git -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq $script:aiConfigPath -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' } -Times 1 -Exactly
  }
}

Describe "Set-ClaudeConfig" {
  BeforeEach { New-ConfigFixture }

  It "creates the claude directory and links every item to the ai-config copy" {
    Set-ClaudeConfig | Out-Null
    $claude = Join-Path (Get-DotfilesHome) '.claude'
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.claude'
    foreach ($f in @('settings.json', 'CLAUDE.md')) {
      $item = Get-Item -LiteralPath (Join-Path $claude $f) -Force
      $item.LinkType | Should -Be 'SymbolicLink'
      $item.Target | Should -Be (Join-Path $ai $f)
      Get-Content -LiteralPath $item.FullName | Should -Be "fixture .claude/$f"
    }
  }

  It "links the directories as junctions" -Skip:(-not $IsWindows) {
    Set-ClaudeConfig | Out-Null
    foreach ($d in @('skills', 'commands', 'standards')) {
      $item = Get-Item -LiteralPath (Join-Segment (Get-DotfilesHome) ".claude/$d") -Force
      $item.LinkType | Should -Be 'Junction'
      @($item.Target)[0] | Should -Be (Join-Segment (Get-DotfilesHome) "git-repos/personal/ai-config/.claude/$d")
    }
  }

  It "keeps an existing settings.json as a backup" {
    $claude = Join-Path (Get-DotfilesHome) '.claude'
    $null = New-Item -ItemType Directory -Path $claude
    Set-Content -LiteralPath (Join-Path $claude 'settings.json') -Value 'mine'
    Set-ClaudeConfig | Out-Null
    Get-Content -LiteralPath (Join-Path $claude 'settings.json.bak') | Should -Be 'mine'
  }

  It "asks for one junction per directory, each to the matching ai-config directory" {
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    Set-ClaudeConfig | Out-Null
    $claude = Join-Path (Get-DotfilesHome) '.claude'
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.claude'
    foreach ($d in @('skills', 'commands', 'standards')) {
      $want = Join-Path $ai $d
      $at = Join-Path $claude $d
      Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' -and $Target -eq $want -and $Path -eq $at } -Times 1 -Exactly
    }
    Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' } -Times 3 -Exactly
  }

  It "is idempotent: a second run creates no link and every link still resolves" {
    Set-ClaudeConfig | Out-Null
    $claude = Join-Path (Get-DotfilesHome) '.claude'
    $links = Get-RealLink -Path $claude
    $links.Count | Should -BeGreaterThan 0
    $links.Count | Should -Be $(if ($IsWindows) { 5 } else { 2 })
    $targets = @{}
    foreach ($l in $links) { $targets[$l.FullName] = @($l.Target)[0] }

    if ($IsWindows) {
      Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
      Set-ClaudeConfig | Out-Null
      Should -Invoke New-Item -Times 0 -Exactly
    } else {
      # Junction creation still calls New-Item on Linux (and does nothing), so spy on all calls.
      Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
      Set-ClaudeConfig | Out-Null
      Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'SymbolicLink' } -Times 0 -Exactly
    }

    foreach ($path in $targets.Keys) {
      $now = Get-Item -LiteralPath $path -Force
      @($now.Target)[0] | Should -Be $targets[$path]
      Test-Path -LiteralPath $path | Should -BeTrue
    }
  }
}

Describe "Set-CursorConfig" {
  BeforeEach { New-ConfigFixture }

  It "creates the cursor and AppData Cursor User directories and links the files" {
    Set-CursorConfig | Out-Null
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.cursor'
    $user = Join-Segment $env:APPDATA 'Cursor/User'
    Test-Path -LiteralPath (Join-Path (Get-DotfilesHome) '.cursor') -PathType Container | Should -BeTrue
    foreach ($f in @('settings.json', 'keybindings.json')) {
      $item = Get-Item -LiteralPath (Join-Path $user $f) -Force
      $item.LinkType | Should -Be 'SymbolicLink'
      $item.Target | Should -Be (Join-Segment $ai "User/$f")
      Get-Content -LiteralPath $item.FullName | Should -Be "fixture .cursor/User/$f"
    }
  }

  It "links the directories as junctions" -Skip:(-not $IsWindows) {
    Set-CursorConfig | Out-Null
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.cursor'
    foreach ($d in @('rules', 'skills-cursor')) {
      $item = Get-Item -LiteralPath (Join-Segment (Get-DotfilesHome) ".cursor/$d") -Force
      $item.LinkType | Should -Be 'Junction'
      @($item.Target)[0] | Should -Be (Join-Path $ai $d)
    }
    $snip = Get-Item -LiteralPath (Join-Segment $env:APPDATA 'Cursor/User/snippets') -Force
    $snip.LinkType | Should -Be 'Junction'
    @($snip.Target)[0] | Should -Be (Join-Segment $ai 'User/snippets')
  }

  It "asks for one junction per directory, each to the matching ai-config directory" {
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    Set-CursorConfig | Out-Null
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.cursor'
    $cursor = Join-Path (Get-DotfilesHome) '.cursor'
    $user = Join-Segment $env:APPDATA 'Cursor/User'
    $pairs = @(
      @((Join-Path $ai 'rules'), (Join-Path $cursor 'rules')),
      @((Join-Path $ai 'skills-cursor'), (Join-Path $cursor 'skills-cursor')),
      @((Join-Segment $ai 'User/snippets'), (Join-Segment $user 'snippets')))
    foreach ($pair in $pairs) {
      $want = $pair[0]; $at = $pair[1]
      Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' -and $Target -eq $want -and $Path -eq $at } -Times 1 -Exactly
    }
    Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' } -Times 3 -Exactly
  }

  It "is idempotent: a second run creates no link and every link still resolves" {
    Set-CursorConfig | Out-Null
    $links = @(Get-RealLink -Path (Join-Path (Get-DotfilesHome) '.cursor')) + @(Get-RealLink -Path (Join-Path $env:APPDATA 'Cursor'))
    $links.Count | Should -BeGreaterThan 0
    $links.Count | Should -Be $(if ($IsWindows) { 5 } else { 2 })
    $targets = @{}
    foreach ($l in $links) { $targets[$l.FullName] = @($l.Target)[0] }

    if ($IsWindows) {
      Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
      Set-CursorConfig | Out-Null
      Should -Invoke New-Item -Times 0 -Exactly
    } else {
      # Junction creation still calls New-Item on Linux (and does nothing), so spy on all calls.
      Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
      Set-CursorConfig | Out-Null
      Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'SymbolicLink' } -Times 0 -Exactly
    }

    foreach ($path in $targets.Keys) {
      $now = Get-Item -LiteralPath $path -Force
      @($now.Target)[0] | Should -Be $targets[$path]
      Test-Path -LiteralPath $path | Should -BeTrue
    }
  }

  # ai-config tracks no .cursor/plugins: Cursor creates it as its own plugin cache, so a fresh
  # clone has none and a link to it failed with "Could not find item" (cruncher, 2026-12-19).
  It "succeeds on a fresh ai-config clone that has no .cursor/plugins and leaves ~/.cursor/plugins alone" {
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.cursor'
    Test-Path -LiteralPath (Join-Path $ai 'plugins') | Should -BeFalse
    { Set-CursorConfig } | Should -Not -Throw
    Test-Path -LiteralPath (Join-Segment (Get-DotfilesHome) '.cursor/plugins') | Should -BeFalse
  }
}

Describe "ai-config dependency of the link steps" {
  BeforeEach {
    New-ConfigFixture
    Remove-Item -LiteralPath $script:aiConfigPath -Recurse -Force
    Mock New-SafeLink { }
    Mock New-Item { throw 'New-Item must not run' }
  }

  It "Set-ClaudeConfig refuses and creates nothing when ai-config is missing" {
    { Set-ClaudeConfig } | Should -Throw "ai-config missing at $script:aiConfigPath"
    Should -Invoke New-Item -Times 0 -Exactly
    Should -Invoke New-SafeLink -Times 0 -Exactly
  }

  It "Set-CursorConfig refuses and creates nothing when ai-config is missing" {
    { Set-CursorConfig } | Should -Throw "ai-config missing at $script:aiConfigPath"
    Should -Invoke New-Item -Times 0 -Exactly
    Should -Invoke New-SafeLink -Times 0 -Exactly
  }
}

Describe "link paths passed to New-SafeLink" {
  BeforeEach {
    New-ConfigFixture
    Mock New-SafeLink { }
  }

  It "Set-ClaudeConfig passes exactly the Join-Path form of every target and link" {
    Set-ClaudeConfig | Out-Null
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.claude'
    $claude = Join-Path (Get-DotfilesHome) '.claude'
    foreach ($n in @('settings.json', 'CLAUDE.md', 'skills', 'commands', 'standards')) {
      $want = Join-Path $ai $n
      $at = Join-Path $claude $n
      Should -Invoke New-SafeLink -ParameterFilter { $Target -ceq $want -and $Link -ceq $at } -Times 1 -Exactly
    }
    Should -Invoke New-SafeLink -Times 5 -Exactly
  }

  It "Set-CursorConfig passes exactly the Join-Path form of every target and link" {
    Set-CursorConfig | Out-Null
    $ai = Join-Segment (Get-DotfilesHome) 'git-repos/personal/ai-config/.cursor'
    $cursor = Join-Path (Get-DotfilesHome) '.cursor'
    $user = Join-Segment $env:APPDATA 'Cursor/User'
    $pairs = @(
      @((Join-Path $ai 'rules'), (Join-Path $cursor 'rules')),
      @((Join-Path $ai 'skills-cursor'), (Join-Path $cursor 'skills-cursor')),
      @((Join-Segment $ai 'User/settings.json'), (Join-Path $user 'settings.json')),
      @((Join-Segment $ai 'User/keybindings.json'), (Join-Path $user 'keybindings.json')),
      @((Join-Segment $ai 'User/snippets'), (Join-Path $user 'snippets')))
    foreach ($pair in $pairs) {
      $want = $pair[0]; $at = $pair[1]
      Should -Invoke New-SafeLink -ParameterFilter { $Target -ceq $want -and $Link -ceq $at } -Times 1 -Exactly
    }
    Should -Invoke New-SafeLink -Times 5 -Exactly
  }
}

Describe "Set-NpmGlobalPackages" {
  BeforeEach {
    $script:npmInstalled = '{}'
    $script:npmInstallExit = 0
    # npm ls prints the installed tree (or {} with exit 1 when absent); install sets the exit code.
    Mock npm { $global:LASTEXITCODE = 0; $script:npmInstalled } -ParameterFilter { $args[0] -eq 'ls' }
    Mock npm { $global:LASTEXITCODE = $script:npmInstallExit } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq '-g' -and $args[2] -eq "firecrawl-cli@$FirecrawlCliVersion" }
    Mock Write-Output  { }
    Mock Write-Warning { }
    Mock Get-Command { [PSCustomObject]@{ Name = 'node' } } -ParameterFilter { $Name -eq 'node' }
  }

  It "installs firecrawl-cli pinned to `$FirecrawlCliVersion when node is available" {
    $FirecrawlCliVersion | Should -Match '^\d+\.\d+\.\d+$'
    Set-NpmGlobalPackages
    Should -Invoke npm -ParameterFilter {
      $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq '-g' -and $args[2] -eq "firecrawl-cli@$FirecrawlCliVersion"
    } -Times 1 -Exactly
    Should -Invoke npm -ParameterFilter { $args[0] -eq 'install' -and $args -contains 'firecrawl-cli' } -Times 0 -Exactly
  }

  It "skips the install when the pinned version is already installed" {
    $script:npmInstalled = '{"dependencies":{"firecrawl-cli":{"version":"' + $FirecrawlCliVersion + '"}}}'
    Set-NpmGlobalPackages
    Should -Invoke npm -ParameterFilter { $args[0] -eq 'install' } -Times 0 -Exactly
  }

  It "installs when a different version is installed" {
    $script:npmInstalled = '{"dependencies":{"firecrawl-cli":{"version":"0.0.1"}}}'
    Set-NpmGlobalPackages
    Should -Invoke npm -ParameterFilter { $args[0] -eq 'install' } -Times 1 -Exactly
  }

  It "installs when the listing is not JSON" {
    $script:npmInstalled = 'npm ERR! something'
    Set-NpmGlobalPackages
    Should -Invoke npm -ParameterFilter { $args[0] -eq 'install' } -Times 1 -Exactly
  }

  It "fails the step when npm install exits non-zero" {
    $script:npmInstallExit = 1
    { Set-NpmGlobalPackages } | Should -Throw '*npm install failed*1*'
  }

  It "does not fail on a stale non-zero exit code when the install succeeds" {
    $global:LASTEXITCODE = 5
    { Set-NpmGlobalPackages } | Should -Not -Throw
  }

  It "never reaches a real npm.ps1 or git executable first on PATH, whatever mock matched" {
    $bin = Join-Path $TestDrive 'fakebin'
    $marker = Join-Path $TestDrive 'real-command-ran.txt'
    $null = New-Item -ItemType Directory -Path $bin
    Set-Content -LiteralPath (Join-Path $bin 'npm.ps1') -Value "Set-Content -LiteralPath '$marker' -Value npm"
    if ($IsWindows) {
      Set-Content -LiteralPath (Join-Path $bin 'git.cmd') -Value "@echo git> `"$marker`""
    } else {
      $fakeGit = Join-Path $bin 'git'
      Set-Content -LiteralPath $fakeGit -Value "#!/bin/sh`necho git > '$marker'"
      [IO.File]::SetUnixFileMode($fakeGit, [IO.UnixFileMode]'UserRead, UserWrite, UserExecute')
    }
    # The PATH and marker half below only discriminates on Windows, where npm is an npm.ps1
    # ExternalScript Pester cannot mock; on Linux the root Mock was created while npm resolved
    # to an Application, so it intercepts regardless. The function:global pin is what bites
    # everywhere. Pester cannot mock an ExternalScript, so the shadows must be real functions.
    foreach ($cmd in 'choco', 'wsl', 'shutdown.exe', 'git', 'npm') {
      Test-Path -LiteralPath "function:global:$cmd" | Should -BeTrue -Because "$cmd must be shadowed by a global function"
    }
    $savedPath = $env:PATH
    try {
      $env:PATH = $bin + [IO.Path]::PathSeparator + $savedPath
      # Mock after the PATH change, so Pester resolves npm with the fake script first, as on a
      # Windows runner where npm is npm.ps1: only the throwing global function keeps it safe.
      Mock npm { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq '-g' }
      Mock Get-Command { [PSCustomObject]@{ Name = 'node' } } -ParameterFilter { $Name -eq 'node' }
      Set-NpmGlobalPackages
      Should -Invoke npm -Exactly -Times 1 -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' }
      # A call no mock matches reaches the throwing default, not the fake script or executable.
      { npm install -g firecrawl-cli --force } | Should -Throw '*unmocked call: npm*'
      { git status } | Should -Throw '*unmocked call: git*'
    } finally {
      $env:PATH = $savedPath
    }
    Test-Path -LiteralPath $marker | Should -BeFalse
  }

  It "skips npm and warns when node is not in PATH" {
    Mock Get-Command { $null } -ParameterFilter { $Name -eq 'node' }
    Set-NpmGlobalPackages
    Should -Invoke npm           -Times 0 -Exactly
    Should -Invoke Write-Warning -Times 1
  }
}

Describe "Invoke-Main" {
  BeforeEach {
    $script:calls = @()
    $script:out = [System.Collections.Generic.List[string]]::new()
    Mock Invoke-DotfilesSetup  { $script:calls += 'setup' }
    Mock Invoke-DotfilesUpdate { $script:calls += 'update' }
    Mock Write-Information { $script:out.Add("$MessageData") }
    $script:PackagedPwshMessage = 'setup_windows.ps1 cannot run under the Microsoft Store pwsh, which cannot write HKLM; run it with: & "$env:ProgramFiles\PowerShell\7\pwsh.exe" -File setup_windows.ps1 <switches> (bootstrap.ps1 installs that pwsh)'
  }

  Context "checks" {
    It "refuses Windows PowerShell with the bootstrap message" {
      Invoke-Main -Setup -Edition 'Desktop' -IsElevated $true -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1')
      $script:calls | Should -BeNullOrEmpty
    }
    It "refuses a non-elevated Windows session" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $false -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('setup_windows.ps1 must run as Administrator')
      $script:calls | Should -BeNullOrEmpty
    }
    It "does not check elevation off Windows" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $false -OnWindows $false | Should -Be 0
      $script:out | Should -BeNullOrEmpty
    }
    It "checks the edition before elevation" {
      Invoke-Main -Setup -Edition 'Desktop' -IsElevated $false -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1')
    }
    It "checks elevation before the switches" {
      Invoke-Main -Edition 'Core' -IsElevated $false -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('setup_windows.ps1 must run as Administrator')
    }
    It "refuses <name> with the packaged-pwsh message" -ForEach @(
      @{ name = '-Setup';  a = @{ Setup = $true } }
      @{ name = '-Update'; a = @{ Update = $true } }
    ) {
      $args2 = $a
      Invoke-Main @args2 -Edition 'Core' -IsElevated $true -OnWindows $true `
        -PSHomePath 'C:\Program Files\WindowsApps\Microsoft.PowerShell_7.7.1.0_x64__8wekyb3d8bbwe' | Should -Be 1
      $script:out | Should -Be @($script:PackagedPwshMessage)
      $script:calls | Should -BeNullOrEmpty
    }
    It "matches the WindowsApps directory case-insensitively" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true `
        -PSHomePath 'C:\PROGRAM FILES\windowsapps\Microsoft.PowerShell_7.7.1.0_x64__8wekyb3d8bbwe' | Should -Be 1
      $script:calls | Should -BeNullOrEmpty
    }
    It "accepts the MSI pwsh under Program Files\PowerShell\7" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true -PSHomePath 'C:\Program Files\PowerShell\7' | Should -Be 0
      $script:calls | Should -Be @('setup')
      $script:out | Should -BeNullOrEmpty
    }
    It "does not refuse a path that only contains WindowsApps in a longer name" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true -PSHomePath 'C:\Tools\MyWindowsAppsKit\pwsh' | Should -Be 0
      $script:calls | Should -Be @('setup')
    }
    It "checks the edition before the packaged host" {
      Invoke-Main -Setup -Edition 'Desktop' -IsElevated $true -OnWindows $true -PSHomePath 'C:\Program Files\WindowsApps\x' | Should -Be 1
      $script:out | Should -Be @('setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1')
    }
    It "checks the packaged host before elevation" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $false -OnWindows $true -PSHomePath 'C:\Program Files\WindowsApps\x' | Should -Be 1
      $script:out | Should -Be @($script:PackagedPwshMessage)
    }
    It "does not check the packaged host off Windows" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $false -PSHomePath 'C:\Program Files\WindowsApps\x' | Should -Be 0
      $script:out | Should -BeNullOrEmpty
    }
    It "defaults -PSHomePath to `$PSHOME" {
      Mock Test-PackagedPowerShell { $true } -ParameterFilter { $Path -eq $PSHOME }
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      $script:out | Should -Be @($script:PackagedPwshMessage)
    }
  }

  Context "switch rules" {
    It "refuses <name> with the usage line" -ForEach @(
      @{ name = 'no switch';           a = @{} }
      @{ name = '-Setup -Update';      a = @{ Setup = $true; Update = $true } }
      @{ name = '-Enforce alone';      a = @{ Enforce = $true } }
      @{ name = '-Reboot alone';       a = @{ Reboot = $true } }
      @{ name = '-Update -Enforce';    a = @{ Update = $true; Enforce = $true } }
      @{ name = '-Setup -Reboot';      a = @{ Setup = $true; Reboot = $true } }
      @{ name = '-Setup -Update -Enforce -Reboot'; a = @{ Setup = $true; Update = $true; Enforce = $true; Reboot = $true } }
    ) {
      $args2 = $a
      Invoke-Main @args2 -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]')
      $script:calls | Should -BeNullOrEmpty
    }
    It "accepts <name>" -ForEach @(
      @{ name = '-Setup';          a = @{ Setup = $true };                    want = @('setup') }
      @{ name = '-Setup -Enforce'; a = @{ Setup = $true; Enforce = $true };   want = @('setup') }
      @{ name = '-Update';         a = @{ Update = $true };                   want = @('update') }
      @{ name = '-Update -Reboot'; a = @{ Update = $true; Reboot = $true };   want = @('update') }
    ) {
      $args2 = $a
      Invoke-Main @args2 -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 0
      $script:calls | Should -Be $want
      $script:out | Should -BeNullOrEmpty
    }
    It "validates the switches off Windows too" {
      Invoke-Main -Setup -Update -Edition 'Core' -IsElevated $true -OnWindows $false | Should -Be 1
      $script:out | Should -Be @('usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]')
    }
    It "runs nothing off Windows with valid switches" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $false | Should -Be 0
      $script:calls | Should -BeNullOrEmpty
    }
    It "defaults -OnWindows to the host platform" {
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true | Should -Be 0
      if ($IsWindows) { $script:calls | Should -Be @('setup') } else { $script:calls | Should -BeNullOrEmpty }
    }
  }

  Context "elevation" {
    It "Test-IsElevated is true off Windows" -Skip:$IsWindows {
      Test-IsElevated | Should -BeTrue
    }
    It "Invoke-Main uses Test-IsElevated by default and refuses when it is false" {
      Mock Test-IsElevated { $false }
      Invoke-Main -Setup -Edition 'Core' -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('setup_windows.ps1 must run as Administrator')
      $script:calls | Should -BeNullOrEmpty
    }
  }

  Context "failure summary and exit code" {
    It "returns 1 and prints the summary when a step failed" {
      Mock Invoke-DotfilesSetup { Invoke-Step -Name 'one' -Action { throw 'boom' }; Invoke-Step -Name 'two' -Action { throw 'bang' } }
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      $script:out | Should -Be @('failed: one: boom', 'failed: two: bang', '2 step(s) failed: one, two')
    }
    It "prints reboot required from finally even when the run throws" {
      Mock Invoke-DotfilesUpdate { $script:RebootRequired = $true; throw 'escaped' }
      { Invoke-Main -Update -Edition 'Core' -IsElevated $true -OnWindows $true } | Should -Throw '*escaped*'
      $script:out | Should -Contain 'reboot required'
    }
    It "resets all four run-state variables at the start of each run" {
      $script:FailedSteps.Add('stale')
      $script:SkippedSteps.Add('stale')
      $script:RebootRequired = $true
      $script:RestartInProgress = $true
      Mock Invoke-DotfilesUpdate { }
      Invoke-Main -Update -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 0
      $script:FailedSteps.Count | Should -Be 0
      $script:SkippedSteps.Count | Should -Be 0
      $script:RebootRequired | Should -BeFalse
      $script:RestartInProgress | Should -BeFalse
      $script:out | Should -Not -Contain 'reboot required'
    }
    It "prints reboot required: restart in progress, and not the short line, after a 1641" {
      Mock Invoke-DotfilesSetup { $script:RebootRequired = $true; $script:RestartInProgress = $true }
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      $script:out | Should -Contain 'reboot required: restart in progress'
      $script:out | Should -Not -Contain 'reboot required'
    }
    It "returns 1 and names every later step as not run when the package step hits 1641 in -setup" {
      Mock Invoke-DotfilesSetup { & $global:RealInvokeDotfilesSetup @PesterBoundParameters }
      Mock Test-SetupMarker { $false }
      Mock Set-MachineSetting { }
      Mock Write-SetupMarker { }
      Mock Install-ChocolateyPackage { $script:RebootRequired = $true; $script:RestartInProgress = $true }
      Mock Update-SessionPath { }
      Mock Set-ExplorerOption { }
      Mock Set-UserExecutionPolicy { }
      Mock Install-WSL { }
      Mock New-DirectoryStructure { }
      Mock Set-GitConfigLink { }
      Mock Initialize-SshUserKey { }
      Mock Install-AiConfig { }
      Mock Set-ClaudeConfig { }
      Mock Set-CursorConfig { }
      Mock Set-PowerShellProfile { }
      Mock Set-NpmGlobalPackages { }
      Mock Out-Host { }
      Invoke-Main -Setup -Enforce -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      $i = $script:out.IndexOf('reboot required: restart in progress')
      $i | Should -BeGreaterOrEqual 0
      $script:out[$i + 1] | Should -Be ('12 step(s) not run: Update-SessionPath, Set-ExplorerOption, Set-UserExecutionPolicy, Install-WSL, ' +
        'New-DirectoryStructure, Set-GitConfigLink, Initialize-SshUserKey, Install-AiConfig, Set-ClaudeConfig, Set-CursorConfig, Set-PowerShellProfile, Set-NpmGlobalPackages')
    }
    It "returns 1 and names every later step as not run when choco upgrade hits 1641 in -update" {
      Mock Invoke-DotfilesUpdate { & $global:RealInvokeDotfilesUpdate @PesterBoundParameters }
      Mock choco { $global:LASTEXITCODE = 0 } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--limit-output' }
      Mock choco { $global:LASTEXITCODE = 1641 } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' }
      Mock Update-PowerShellModule { }
      Mock Install-AiConfig { }
      Mock Set-PowerShellProfile { }
      Mock Set-NpmGlobalPackages { }
      Mock Install-WindowsUpdate { }
      Mock Write-Output { }
      Mock Out-Host { }
      Invoke-Main -Update -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      $i = $script:out.IndexOf('reboot required: restart in progress')
      $i | Should -BeGreaterOrEqual 0
      $script:out[$i + 1] | Should -Be '5 step(s) not run: Update-PowerShellModule, Install-AiConfig, Set-PowerShellProfile, Set-NpmGlobalPackages, Install-WindowsUpdate'
      Should -Invoke Install-WindowsUpdate -Times 0 -Exactly
    }
    It "does not carry a restart in progress into the next run" {
      Mock Invoke-DotfilesSetup { $script:RestartInProgress = $true }
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Out-Null
      Mock Invoke-DotfilesSetup { }
      $script:out.Clear()
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 0
      $script:out | Should -BeNullOrEmpty
    }
    It "does not carry failures from one run into the next" {
      Mock Invoke-DotfilesSetup { Invoke-Step -Name 'one' -Action { throw 'boom' } }
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 1
      Mock Invoke-DotfilesSetup { }
      $script:out.Clear()
      Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true | Should -Be 0
      $script:out | Should -BeNullOrEmpty
    }
    It "returns a bare integer even when a step writes output" {
      Mock Invoke-DotfilesSetup { Write-Output 'chatty' }
      Mock Out-Host { }
      $r = @(Invoke-Main -Setup -Edition 'Core' -IsElevated $true -OnWindows $true)
      $r.Count | Should -Be 1
      $r[0] | Should -Be 0
    }
  }

  Context "the script as a process" {
    BeforeAll {
      $script:scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'setup_windows.ps1'
      function script:Invoke-ChildPwsh {
        param([string[]]$PwshArgs)
        $home2 = Join-Path $TestDrive 'guard-home'
        $null = New-Item -ItemType Directory -Path $home2 -Force
        $saved = @{ HOME = $env:HOME; USERPROFILE = $env:USERPROFILE; APPDATA = $env:APPDATA }
        try {
          $env:HOME = $home2; $env:USERPROFILE = $home2; $env:APPDATA = $home2
          $out = & pwsh -NoProfile @PwshArgs 2>&1
          [pscustomobject]@{ Code = $LASTEXITCODE; Out = @($out) }
        } finally {
          foreach ($k in $saved.Keys) { Set-Item -LiteralPath "Env:$k" -Value $saved[$k] }
        }
      }
    }
    It "-Enforce alone prints the usage line and exits 1 before any step (the guard maps switches by name)" {
      $r = Invoke-ChildPwsh -PwshArgs @('-File', $script:scriptPath, '-Enforce')
      $r.Code | Should -Be 1
      $r.Out | Should -Be @('usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]')
    }
    It "with no switch prints the usage line and exits 1" {
      $r = Invoke-ChildPwsh -PwshArgs @('-File', $script:scriptPath)
      $r.Code | Should -Be 1
      $r.Out | Should -Be @('usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]')
    }
    # Windows CI would run the real setup here (N5); off Windows the same call stops at the platform check.
    It "-Setup reaches Invoke-Main through the guard: exits 0 and prints nothing off Windows" -Skip:$IsWindows {
      $r = Invoke-ChildPwsh -PwshArgs @('-File', $script:scriptPath, '-Setup')
      $r.Code | Should -Be 0
      $r.Out.Count | Should -Be 0
    }
    # The next three are -Skip:$IsWindows: on Windows a guard mapping regression would run a real
    # -setup or -update (N5); off Windows the same call stops at the platform check.
    It "-Update -Enforce prints the usage line and exits 1 (guard passes both switches)" -Skip:$IsWindows {
      $r = Invoke-ChildPwsh -PwshArgs @('-File', $script:scriptPath, '-Update', '-Enforce')
      $r.Code | Should -Be 1
      $r.Out | Should -Be @('usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]')
    }
    It "-Setup -Reboot prints the usage line and exits 1 (guard passes both switches)" -Skip:$IsWindows {
      $r = Invoke-ChildPwsh -PwshArgs @('-File', $script:scriptPath, '-Setup', '-Reboot')
      $r.Code | Should -Be 1
      $r.Out | Should -Be @('usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]')
    }
    It "-Update reaches Invoke-Main through the guard: exits 0 and prints nothing off Windows" -Skip:$IsWindows {
      $r = Invoke-ChildPwsh -PwshArgs @('-File', $script:scriptPath, '-Update')
      $r.Code | Should -Be 0
      $r.Out.Count | Should -Be 0
    }
    It "dot-sourcing runs nothing, even with a switch that would be refused" {
      $r = Invoke-ChildPwsh -PwshArgs @('-Command', ". '$($script:scriptPath)' -Enforce; exit 0")
      $r.Code | Should -Be 0
      $r.Out.Count | Should -Be 0
    }
  }
}

Describe "Invoke-Step" {
  BeforeEach {
    $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
    $script:out = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { $script:out.Add("$MessageData") }
  }

  It "runs the action and records nothing on success" {
    $script:ran = $false
    Invoke-Step -Name 'ok' -Action { $script:ran = $true }
    $script:ran | Should -BeTrue
    $script:FailedSteps.Count | Should -Be 0
  }
  It "prints failed: name: message, records the step and does not throw" {
    { Invoke-Step -Name 'bad' -Action { throw 'it broke' } } | Should -Not -Throw
    $script:out | Should -Be @('failed: bad: it broke')
    $script:FailedSteps | Should -Be @('bad')
  }
  It "turns a non-terminating error from a script function into a failed step" {
    function Write-NonTerminating { Write-Error 'soft failure' }
    Invoke-Step -Name 'soft' -Action { Write-NonTerminating; $script:after = 'ran' }
    $script:FailedSteps | Should -Be @('soft')
    $script:out | Should -Be @('failed: soft: soft failure')
  }
  It "reports a script-module function's non-terminating error when called with -ErrorAction Stop" {
    $null = New-Module -Name WcModuleFake -ScriptBlock { function Get-WcFake { [CmdletBinding()] param() Write-Error 'module failure' } }
    try {
      Invoke-Step -Name 'mod' -Action { Get-WcFake -ErrorAction Stop }
    } finally { Remove-Item -Path function:Get-WcFake }
    $script:FailedSteps | Should -Be @('mod')
    $script:out | Should -Be @('failed: mod: module failure')
  }
  It "keeps its Stop preference local" {
    $before = $ErrorActionPreference
    Invoke-Step -Name 'x' -Action { }
    $ErrorActionPreference | Should -Be $before
  }
}

Describe "Get-UpdateModulesScriptPath" {
  # Update-PowerShellModule runs this path with &, and the real script installs modules, so
  # the test checks the path it resolves and never runs it.
  It "names update_powershell_modules.ps1 at the repo root, whatever the cwd" {
    $path = Get-UpdateModulesScriptPath
    Test-Path -LiteralPath $path -PathType Leaf | Should -BeTrue
    Split-Path -Leaf $path | Should -Be 'update_powershell_modules.ps1'
    [IO.Path]::GetFullPath((Split-Path -Parent $path)) | Should -Be ([IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..')))
  }
}

Describe "Update-PowerShellModule" {
  # The real updater installs modules, so a fixture script stands in for it. A decoy of the
  # same name sits in the cwd: only the path Get-UpdateModulesScriptPath names may run.
  It "runs the script that Get-UpdateModulesScriptPath names, not one in the cwd" {
    $fixtureDir = Join-Path $TestDrive 'updater-fixture'
    $decoyDir = Join-Path $TestDrive 'updater-decoy'
    $null = New-Item -ItemType Directory -Path $fixtureDir, $decoyDir
    $marker = Join-Path $TestDrive 'updater-marker.txt'
    $fixture = Join-Path $fixtureDir 'fixture_updater.ps1'
    Set-Content -LiteralPath $fixture -Value "Set-Content -LiteralPath '$marker' -Value 'fixture ran'"
    Set-Content -LiteralPath (Join-Path $decoyDir 'update_powershell_modules.ps1') -Value "Set-Content -LiteralPath '$marker' -Value 'decoy ran'"
    Mock Get-UpdateModulesScriptPath { $fixture }.GetNewClosure()
    # The file-level default mock replaces Update-PowerShellModule, so run the real body
    # captured before the mocks.
    $real = $global:RealUpdatePowerShellModule
    Push-Location -LiteralPath $decoyDir
    try { & $real } finally { Pop-Location }
    Get-Content -LiteralPath $marker | Should -Be 'fixture ran'
    Should -Invoke Get-UpdateModulesScriptPath -Times 1 -Exactly
  }

  It "ignores a stale `$LASTEXITCODE from an earlier native command (R22)" {
    $fixture = Join-Path $TestDrive 'updater-quiet.ps1'
    Set-Content -LiteralPath $fixture -Value '$null = 1'
    Mock Get-UpdateModulesScriptPath { $fixture }.GetNewClosure()
    $real = $global:RealUpdatePowerShellModule
    $global:LASTEXITCODE = 3010
    try { { & $real } | Should -Not -Throw } finally { $global:LASTEXITCODE = 0 }
  }

  It "throws when the updater script exits non-zero (R22)" {
    $fixture = Join-Path $TestDrive 'updater-fails.ps1'
    Set-Content -LiteralPath $fixture -Value 'exit 2'
    Mock Get-UpdateModulesScriptPath { $fixture }.GetNewClosure()
    $real = $global:RealUpdatePowerShellModule
    { & $real } | Should -Throw -ExpectedMessage '*2*'
  }

  It "passes when the updater script exits 0 (R22)" {
    $fixture = Join-Path $TestDrive 'updater-ok.ps1'
    Set-Content -LiteralPath $fixture -Value 'exit 0'
    Mock Get-UpdateModulesScriptPath { $fixture }.GetNewClosure()
    $real = $global:RealUpdatePowerShellModule
    { & $real } | Should -Not -Throw
  }
}

Describe "Set-PowerShellProfile" {
  BeforeEach {
    Reset-TestHome
    $script:psDir = Join-Path $script:DocumentsOverride 'PowerShell'
    $script:allHosts = Join-Path $script:psDir 'profile.ps1'
    $script:curHost = Join-Path $script:psDir 'Microsoft.PowerShell_profile.ps1'
    $script:repoProfile = Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'dotfiles', 'profile.ps1'
    $null = New-Item -ItemType Directory -Path (Split-Path $script:repoProfile) -Force
    Set-Content -LiteralPath $script:repoProfile -Value 'repo profile'
  }

  It "creates the PowerShell directory when absent and links profile.ps1 to the repo profile" {
    Test-Path -LiteralPath $script:psDir | Should -BeFalse
    $script:warned = @()
    Mock Write-Warning { $script:warned += [string]$Message }
    # An absent CurrentHost file is the normal case: nothing to warn about or back up, and
    # a non-terminating error becomes a thrown one here.
    $savedPref = $ErrorActionPreference
    $ErrorActionPreference = 'Stop'
    try { Set-PowerShellProfile | Out-Null } finally { $ErrorActionPreference = $savedPref }
    $script:warned | Should -BeNullOrEmpty
    Get-ChildItem -LiteralPath $script:psDir -Force -Filter '*.bak*' | Should -BeNullOrEmpty
    $item = Get-Item -LiteralPath $script:allHosts -Force
    $item.LinkType | Should -Be 'SymbolicLink'
    @($item.Target)[0] | Should -Be $script:repoProfile
    Get-Content -LiteralPath $script:allHosts | Should -Be 'repo profile'
  }

  It "removes a CurrentHost link to the repo profile and leaves the repo profile alone" {
    $null = New-Item -ItemType Directory -Path $script:psDir -Force
    $null = New-Item -ItemType SymbolicLink -Path $script:curHost -Target $script:repoProfile
    Set-PowerShellProfile | Out-Null
    Test-Path -LiteralPath $script:curHost | Should -BeFalse
    Get-ChildItem -LiteralPath $script:psDir -Force -Filter 'Microsoft.PowerShell_profile*' | Should -BeNullOrEmpty
    Get-Content -LiteralPath $script:repoProfile | Should -Be 'repo profile'
  }

  It "renames a foreign CurrentHost file with its content intact and a warning naming the new path" {
    $null = New-Item -ItemType Directory -Path $script:psDir -Force
    Set-Content -LiteralPath $script:curHost -Value 'hand copy'
    $script:warned = @()
    Mock Write-Warning { $script:warned += [string]$Message }
    Set-PowerShellProfile | Out-Null
    Test-Path -LiteralPath $script:curHost | Should -BeFalse
    $bak = @(Get-ChildItem -LiteralPath $script:psDir -Force -Filter 'Microsoft.PowerShell_profile.ps1.bak-*')
    $bak.Count | Should -Be 1
    $bak[0].Name | Should -Match '^Microsoft\.PowerShell_profile\.ps1\.bak-\d{8}T\d{6}Z$'
    Get-Content -LiteralPath $bak[0].FullName | Should -Be 'hand copy'
    @($script:warned | Where-Object { $_ -like "*$($bak[0].FullName)*" }).Count | Should -Be 1
  }

  It "names the backup with the UTC instant, not the local one" {
    $null = New-Item -ItemType Directory -Path $script:psDir -Force
    Set-Content -LiteralPath $script:curHost -Value 'hand copy'
    # A fake clock whose local rendering differs from its UTC one, so a box whose zone is UTC
    # still tells the two apart.
    $clock = [pscustomobject]@{}
    $clock | Add-Member -MemberType ScriptMethod -Name ToString -Value { param($f) 'LOCAL' } -Force
    $clock | Add-Member -MemberType ScriptMethod -Name ToUniversalTime -Value {
      $u = [pscustomobject]@{}
      $u | Add-Member -MemberType ScriptMethod -Name ToString -Value { param($f) ([datetime]::new(2026, 11, 29, 13, 4, 5)).ToString($f) } -Force
      $u
    } -Force
    Mock Get-Date { $clock }
    Mock Write-Warning { }
    Set-PowerShellProfile | Out-Null
    Test-Path -LiteralPath "$($script:curHost).bak-20261129T130405Z" | Should -BeTrue
  }

  It "renames a CurrentHost link with a relative target instead of deleting it" {
    $null = New-Item -ItemType Directory -Path $script:psDir -Force
    # Relative to the link's own directory it names a file that does not exist; against the
    # repo profile's directory as cwd it would look like the repo profile.
    $null = New-Item -ItemType SymbolicLink -Path $script:curHost -Target 'profile.ps1'
    Mock Write-Warning { }
    $oldCwd = [Environment]::CurrentDirectory
    try {
      [Environment]::CurrentDirectory = Split-Path -Parent $script:repoProfile
      Set-PowerShellProfile | Out-Null
    } finally { [Environment]::CurrentDirectory = $oldCwd }
    Test-Path -LiteralPath $script:curHost | Should -BeFalse
    @(Get-ChildItem -LiteralPath $script:psDir -Force -Filter 'Microsoft.PowerShell_profile.ps1.bak-*').Count | Should -Be 1
  }

  It "renames a CurrentHost link to some other target instead of deleting it" {
    $other = Join-Path $script:DocumentsOverride 'other.ps1'
    $null = New-Item -ItemType Directory -Path $script:psDir -Force
    Set-Content -LiteralPath $other -Value 'other'
    $null = New-Item -ItemType SymbolicLink -Path $script:curHost -Target $other
    Mock Write-Warning { }
    Set-PowerShellProfile | Out-Null
    Test-Path -LiteralPath $script:curHost | Should -BeFalse
    @(Get-ChildItem -LiteralPath $script:psDir -Force -Filter 'Microsoft.PowerShell_profile.ps1.bak-*').Count | Should -Be 1
    Get-Content -LiteralPath $other | Should -Be 'other'
  }

  It "moves a foreign regular profile.ps1 to profile.ps1.bak with its content intact" {
    $null = New-Item -ItemType Directory -Path $script:psDir -Force
    Set-Content -LiteralPath $script:allHosts -Value 'old profile'
    Set-PowerShellProfile | Out-Null
    Get-Content -LiteralPath "$($script:allHosts).bak" | Should -Be 'old profile'
    (Get-Item -LiteralPath $script:allHosts -Force).LinkType | Should -Be 'SymbolicLink'
  }

  It "is idempotent: a second run creates no link and changes nothing" {
    Set-PowerShellProfile | Out-Null
    Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }
    Set-PowerShellProfile | Out-Null
    Should -Invoke New-Item -Times 0 -Exactly
    @(Get-ChildItem -LiteralPath $script:psDir -Force).Count | Should -Be 1
    @((Get-Item -LiteralPath $script:allHosts -Force).Target)[0] | Should -Be $script:repoProfile
  }
}

Describe "Set-ExplorerOption" {
  BeforeEach {
    $script:RegistryRootOverride = 'HKCU:\Test\CurrentVersion'
    $script:out = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { $script:out.Add("$MessageData") }
    Mock Test-Path { $true }
    Mock New-Item { throw "unmocked call: New-Item $args" }
    Mock Set-ItemProperty { }
  }
  AfterEach { $script:RegistryRootOverride = $null }

  It "writes <name>=<value> under <key>" -ForEach @(
    @{ key = 'Explorer\Advanced';     name = 'Hidden';          value = 1 }
    @{ key = 'Explorer\Advanced';     name = 'HideFileExt';     value = 0 }
    @{ key = 'Explorer\Advanced';     name = 'ShowSuperHidden'; value = 1 }
    @{ key = 'Explorer\CabinetState'; name = 'FullPath';        value = 1 }
  ) {
    Set-ExplorerOption
    $expectedPath = "HKCU:\Test\CurrentVersion\$key"
    $settingName = $name
    $settingValue = $value
    Should -Invoke Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
      $Path -eq $expectedPath -and $Name -eq $settingName -and $Value -eq $settingValue
    }
  }
  It "passes -ErrorAction Stop on every write" {
    Set-ExplorerOption
    Should -Invoke Set-ItemProperty -Times 4 -Exactly -ParameterFilter { $ErrorAction -eq 'Stop' }
  }
  It "creates an absent key before writing" {
    Mock Test-Path { $false }
    Mock New-Item { }
    Set-ExplorerOption
    Should -Invoke New-Item -Times 2 -Exactly -ParameterFilter { $Force -and $ErrorAction -eq 'Stop' }
  }
  It "creates nothing when the keys exist" {
    Set-ExplorerOption
    Should -Invoke New-Item -Times 0 -Exactly
  }
  It "prints the restart note" {
    Set-ExplorerOption
    $script:out | Should -Contain 'note: Explorer settings apply after Explorer restarts or you sign in again'
  }
  It "fails when a write fails" {
    Mock Set-ItemProperty { throw 'denied' }
    { Set-ExplorerOption } | Should -Throw '*denied*'
  }
}

Describe "Set-UserExecutionPolicy" {
  BeforeEach {
    $script:out = [System.Collections.Generic.List[string]]::new()
    Mock Write-Information { $script:out.Add("$MessageData") }
    Mock Get-ExecutionPolicy { 'Restricted' }
    Mock Set-ExecutionPolicy { }
  }
  It "skips when the policy is already Unrestricted" {
    Mock Get-ExecutionPolicy { 'Unrestricted' }
    Set-UserExecutionPolicy
    Should -Invoke Set-ExecutionPolicy -Times 0 -Exactly
  }
  It "reads the CurrentUser scope" {
    Set-UserExecutionPolicy
    Should -Invoke Get-ExecutionPolicy -Times 1 -Exactly -ParameterFilter { $Scope -eq 'CurrentUser' }
  }
  It "sets Unrestricted for CurrentUser with -Force" {
    Set-UserExecutionPolicy
    Should -Invoke Set-ExecutionPolicy -Times 1 -Exactly -ParameterFilter {
      $ExecutionPolicy -eq 'Unrestricted' -and $Scope -eq 'CurrentUser' -and $Force
    }
  }
  It "prints a note and does not fail on an ExecutionPolicyOverride error" {
    Mock Set-ExecutionPolicy {
      $ex = [System.Security.SecurityException]::new('overridden')
      throw [System.Management.Automation.ErrorRecord]::new($ex, 'ExecutionPolicyOverride,Microsoft.PowerShell.Commands.SetExecutionPolicyCommand',
        [System.Management.Automation.ErrorCategory]::PermissionDenied, 'Unrestricted')
    }
    { Set-UserExecutionPolicy } | Should -Not -Throw
    $script:out | Should -Contain 'note: execution policy overridden by a higher scope'
  }
  It "still fails on any other error" {
    Mock Set-ExecutionPolicy {
      $ex = [System.UnauthorizedAccessException]::new('access denied')
      throw [System.Management.Automation.ErrorRecord]::new($ex, 'SomethingElse',
        [System.Management.Automation.ErrorCategory]::PermissionDenied, 'Unrestricted')
    }
    { Set-UserExecutionPolicy } | Should -Throw '*access denied*'
    $script:out | Should -Not -Contain 'note: execution policy overridden by a higher scope'
  }
}

Describe "Update-SessionPath" {
  BeforeEach {
    $script:savedPath = $env:Path
    $script:savedModulePath = $env:PSModulePath
    $env:Path = 'old'
    $env:PSModulePath = 'modules-before'
    Mock Get-EnvironmentPath { if ($Scope -eq 'Machine') { 'C:\machine' } else { 'C:\user' } }
  }
  AfterEach {
    $env:Path = $script:savedPath
    $env:PSModulePath = $script:savedModulePath
  }
  It "sets Path to machine plus user" {
    Update-SessionPath
    $env:Path | Should -Be 'C:\machine;C:\user'
  }
  It "drops empty entries and duplicates, so no empty element puts the current directory on Path" {
    Mock Get-EnvironmentPath { if ($Scope -eq 'Machine') { 'C:\machine;;C:\shared;' } else { '' } }
    Update-SessionPath
    $env:Path | Should -Be 'C:\machine;C:\shared'
  }
  It "keeps the first of two duplicate entries across machine and user" {
    Mock Get-EnvironmentPath { if ($Scope -eq 'Machine') { 'C:\machine;C:\shared' } else { 'C:\shared;C:\user' } }
    Update-SessionPath
    $env:Path | Should -Be 'C:\machine;C:\shared;C:\user'
  }
  It "leaves PSModulePath untouched" {
    Update-SessionPath
    $env:PSModulePath | Should -Be 'modules-before'
    Should -Invoke Get-EnvironmentPath -Times 0 -Exactly -ParameterFilter { $Name -eq 'PSModulePath' }
  }
}

Describe "setup and update order and failure paths" {
  Context "Invoke-DotfilesSetup call order" {
    It "calls its 14 steps in source order on a machine that is not cruncher" {
      $script:order = [System.Collections.Generic.List[string]]::new()
      foreach ($name in @('Set-MachineSetting', 'Install-ChocolateyPackage', 'Update-SessionPath',
          'Set-ExplorerOption', 'Set-UserExecutionPolicy', 'Install-WSL', 'New-DirectoryStructure', 'Set-GitConfigLink', 'Initialize-SshUserKey', 'Install-AiConfig', 'Set-ClaudeConfig',
          'Set-CursorConfig', 'Set-PowerShellProfile', 'Set-NpmGlobalPackages')) {
        $sb = [scriptblock]::Create("`$script:order.Add('$name')")
        Mock $name $sb
      }
      Mock Test-SetupMarker { $false }
      Mock Write-SetupMarker { }

      Invoke-DotfilesSetup

      $script:order -join ',' | Should -Be ('Set-MachineSetting,Install-ChocolateyPackage,Update-SessionPath,' +
        'Set-ExplorerOption,Set-UserExecutionPolicy,Install-WSL,New-DirectoryStructure,Set-GitConfigLink,Initialize-SshUserKey,Install-AiConfig,Set-ClaudeConfig,' +
        'Set-CursorConfig,Set-PowerShellProfile,Set-NpmGlobalPackages')
    }
  }

  Context "Invoke-DotfilesSetup after a restart in progress" {
    It "runs no step after the package step reports 1641" {
      $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
      $script:RestartInProgress = $false
      $script:order = [System.Collections.Generic.List[string]]::new()
      foreach ($name in @('Set-MachineSetting', 'Write-SetupMarker', 'Update-SessionPath', 'Set-ExplorerOption',
          'Set-UserExecutionPolicy', 'Install-WSL', 'New-DirectoryStructure', 'Set-GitConfigLink', 'Initialize-SshUserKey', 'Install-AiConfig', 'Set-ClaudeConfig', 'Set-CursorConfig',
          'Set-PowerShellProfile', 'Set-NpmGlobalPackages')) {
        $sb = [scriptblock]::Create("`$script:order.Add('$name')")
        Mock $name $sb
      }
      Mock Install-ChocolateyPackage { $script:order.Add('choco'); $script:RestartInProgress = $true }
      Invoke-DotfilesSetup -Enforce
      $script:order -join ',' | Should -Be 'Set-MachineSetting,Write-SetupMarker,choco'
      $script:RestartInProgress = $false
    }
  }

  Context "Invoke-DotfilesUpdate" {
    BeforeEach {
      $script:RestartInProgress = $false
      $script:order = [System.Collections.Generic.List[string]]::new()
      Mock choco { $global:LASTEXITCODE = 0 } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--limit-output' }
      Mock choco { $global:LASTEXITCODE = 0; $script:order.Add('choco') } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' }
      Mock Update-PowerShellModule { $script:order.Add('modules') }
      Mock Install-AiConfig { $script:order.Add('ai-config') }
      Mock Set-PowerShellProfile { $script:order.Add('profile') }
      Mock Set-NpmGlobalPackages { $script:order.Add('npm') }
      Mock Install-WindowsUpdate { $script:order.Add('windows-update') }
      Mock Write-Output { }
    }

    It "runs choco, modules, ai-config, profile, npm, Windows Update in that order" {
      Invoke-DotfilesUpdate
      $script:order -join ',' | Should -Be 'choco,modules,ai-config,profile,npm,windows-update'
    }

    It "records the module update failure with its message and still runs the later steps" {
      $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
      $script:out = [System.Collections.Generic.List[string]]::new()
      Mock Write-Information { $script:out.Add("$MessageData") }
      Mock Update-PowerShellModule { $script:order.Add('modules'); throw [System.IO.IOException]::new('module update boom') }
      { Invoke-DotfilesUpdate } | Should -Not -Throw
      $script:order -join ',' | Should -Be 'choco,modules,ai-config,profile,npm,windows-update'
      $script:FailedSteps | Should -Be @('Update-PowerShellModule')
      $script:out | Should -Contain 'failed: Update-PowerShellModule: module update boom'
    }
  }

  Context "Install-WindowsUpdate when the search throws" {
    It "propagates the error and downloads, installs and reboots nothing" {
      $searcher = [PSCustomObject]@{}
      $searcher | Add-Member -MemberType ScriptMethod -Name 'Search' -Value { throw 'search unavailable' }
      $script:failingSearcher = $searcher
      Mock Get-UpdateSearcher { $script:failingSearcher }
      Mock Get-UpdateSession { }
      Mock Get-UpdateInstaller { }
      Mock 'shutdown.exe' { }

      { Install-WindowsUpdate } | Should -Throw -ExpectedMessage '*search unavailable*'

      Should -Invoke Get-UpdateSession -Times 0 -Exactly
      Should -Invoke Get-UpdateInstaller -Times 0 -Exactly
      Should -Invoke 'shutdown.exe' -Times 0 -Exactly
    }
  }

  Context "Set-PowerShellProfile with no Documents override" {
    It "links under the real MyDocuments folder and writes nothing" {
      $savedDocs = $script:DocumentsOverride
      $script:linkCalls = @()
      $script:joinStandIn = $false
      try {
        $docs = [Environment]::GetFolderPath('MyDocuments')
        # On Windows the folder is never empty, so the real Join-Path runs and a wrong folder
        # choice changes the expected path: the powershell-windows job is what proves the branch.
        # On Linux every special folder is empty, so there this test proves only one link and no
        # writes, not which folder was chosen.
        if ($IsWindows) { $docs | Should -Not -BeNullOrEmpty }
        if ([string]::IsNullOrEmpty($docs)) {
          # .NET on Linux returns an empty MyDocuments when no XDG documents dir is set, and the
          # real Join-Path rejects an empty path. A global stand-in tolerates it for this test only
          # (removed in finally); the expected value below is built through the same stand-in.
          function global:Join-Path {
            param([string]$Path, [string]$ChildPath)
            if ([string]::IsNullOrEmpty($Path)) { return $ChildPath }
            & $ExecutionContext.InvokeCommand.GetCmdlet('Join-Path') -Path $Path -ChildPath $ChildPath
          }
          $script:joinStandIn = $true
        }
        Remove-Variable -Name DocumentsOverride -Scope Script
        Mock Test-Path { $true }
        Mock New-Item { throw 'unexpected New-Item' }
        Mock New-SafeLink { $script:linkCalls += $Link }
        Mock Get-Item { $null }
        Mock Move-Item { throw 'unexpected Move-Item' }

        Set-PowerShellProfile

        $expected = Join-Path (Join-Path $docs 'PowerShell') 'profile.ps1'
        $script:linkCalls.Count | Should -Be 1
        $script:linkCalls[0] | Should -Be $expected
        Should -Invoke New-Item -Times 0 -Exactly
        Should -Invoke Move-Item -Times 0 -Exactly
      } finally {
        $script:DocumentsOverride = $savedDocs
        if ($script:joinStandIn) { Remove-Item -Path function:Join-Path }
      }
    }
  }
}

Describe "OpenSSH server install" {
  BeforeEach {
    $global:LASTEXITCODE = 0
    $script:RebootRequired = $false
    Mock Start-Process { throw "unmocked Start-Process $FilePath" }
    $script:OpenSshInstallDirOverride = Join-Path $TestDrive 'openssh-install'
    $script:OpenSshDownloadDirOverride = Join-Path $TestDrive 'openssh-download'
    foreach ($d in @($script:OpenSshInstallDirOverride, $script:OpenSshDownloadDirOverride)) {
      if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
      $null = New-Item -ItemType Directory -Path $d
    }
  }
  AfterAll {
    Remove-Variable -Name OpenSshInstallDirOverride, OpenSshDownloadDirOverride -Scope Script -ErrorAction SilentlyContinue
  }

  Context "pins" {
    It "pins the MSI to one version, URL and sha256" {
      $OpenSshMsiVersion | Should -Be '10.4.0.0'
      $OpenSshMsiUrl | Should -Be 'https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi'
      $OpenSshMsiSha256 | Should -Be '788d8643464a01eb63640a2fd746f9ed23d106b5a901a35f88dc8cd40e446ac9'
      $OpenSshMinVersion | Should -Be ([version]'9.0')
      $OpenSshTargetVersion | Should -Be ([version]'10.4')
    }
  }

  Context "Get-OpenSshInstallDir" {
    It "returns the override when set" {
      Get-OpenSshInstallDir | Should -Be $script:OpenSshInstallDirOverride
    }
    It "falls back to OpenSSH under ProgramFiles" {
      $saved = $env:ProgramFiles
      $savedOverride = $script:OpenSshInstallDirOverride
      try {
        $env:ProgramFiles = Join-Path $TestDrive 'pf'
        $script:OpenSshInstallDirOverride = $null
        Get-OpenSshInstallDir | Should -Be (Join-Path $env:ProgramFiles 'OpenSSH')
      } finally {
        $script:OpenSshInstallDirOverride = $savedOverride
        if ($null -eq $saved) { Remove-Item Env:ProgramFiles -ErrorAction SilentlyContinue } else { $env:ProgramFiles = $saved }
      }
    }
  }

  Context "Invoke-OpenSshTool" {
    It "runs the tool from the install dir, joins output with LF and returns the exit code" {
      # pwsh stands in for an OpenSSH binary: a real native process, run from its own directory.
      $exe = [Environment]::ProcessPath
      $script:OpenSshInstallDirOverride = Split-Path -Parent $exe
      $result = Invoke-OpenSshTool -Tool (Split-Path -Leaf $exe) -ArgumentList @('-NoProfile', '-Command', "'one'; 'two'; exit 3")
      $result.Output | Should -Be "one`ntwo"
      $result.ExitCode | Should -Be 3
    }
  }

  Context "Invoke-OpenSshTool stderr" {
    It "captures stderr output and a non-zero exit under ErrorActionPreference Stop" {
      $exe = [Environment]::ProcessPath
      $script:OpenSshInstallDirOverride = Split-Path -Parent $exe
      $saved = $ErrorActionPreference
      try {
        $ErrorActionPreference = 'Stop'
        $savedNative = $PSNativeCommandUseErrorActionPreference
        $PSNativeCommandUseErrorActionPreference = $true
        $result = Invoke-OpenSshTool -Tool (Split-Path -Leaf $exe) -ArgumentList @('-NoProfile', '-Command', "[Console]::Error.WriteLine('OpenSSH_for_Windows_10.4p1'); exit 1")
      } finally {
        $ErrorActionPreference = $saved
        $PSNativeCommandUseErrorActionPreference = $savedNative
      }
      $result.Output | Should -BeLike '*OpenSSH_for_Windows_10.4p1*'
      $result.ExitCode | Should -Be 1
    }
  }

  Context "Get-OpenSshServerVersion" {
    It "returns null when sshd.exe is absent" {
      Mock Invoke-OpenSshTool { throw 'unexpected Invoke-OpenSshTool' }
      Get-OpenSshServerVersion | Should -BeNullOrEmpty
      Should -Invoke Invoke-OpenSshTool -Times 0 -Exactly
    }
    It "parses the major and minor version from sshd -V" {
      Set-Content -LiteralPath (Join-Path $script:OpenSshInstallDirOverride 'sshd.exe') -Value 'x'
      Mock Invoke-OpenSshTool { [pscustomobject]@{ Output = 'OpenSSH_for_Windows_10.4p1, LibreSSL 3.8.2'; ExitCode = 0 } }
      Get-OpenSshServerVersion | Should -Be ([version]'10.4')
      Should -Invoke Invoke-OpenSshTool -ParameterFilter { $Tool -eq 'sshd.exe' -and $ArgumentList -contains '-V' } -Times 1 -Exactly
    }
    It "returns null for unparseable output" {
      Set-Content -LiteralPath (Join-Path $script:OpenSshInstallDirOverride 'sshd.exe') -Value 'x'
      Mock Invoke-OpenSshTool { [pscustomobject]@{ Output = 'garbage'; ExitCode = 1 } }
      Get-OpenSshServerVersion | Should -BeNullOrEmpty
    }
  }

  Context "Invoke-Msiexec" {
    It "returns 0 on success and does not request a reboot" {
      Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
      Invoke-Msiexec -Path 'C:\x.msi' | Should -Be 0
      $script:RebootRequired | Should -BeFalse
      Should -Invoke Start-Process -ParameterFilter { $FilePath -eq 'msiexec.exe' -and $ArgumentList -contains '/qn' -and $ArgumentList -contains '/norestart' } -Times 1 -Exactly
    }
    It "treats 3010 as success and sets RebootRequired" {
      Mock Start-Process { [pscustomobject]@{ ExitCode = 3010 } }
      Invoke-Msiexec -Path 'C:\x.msi' | Should -Be 3010
      $script:RebootRequired | Should -BeTrue
    }
    It "throws on any other exit code, naming the path" {
      Mock Start-Process { [pscustomobject]@{ ExitCode = 1603 } }
      { Invoke-Msiexec -Path 'C:\x.msi' } | Should -Throw "*msiexec /i 'C:\x.msi' failed: exit 1603*"
    }
    It "quotes a path containing a space" {
      Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
      $null = Invoke-Msiexec -Path 'C:\Temp Dir\x.msi'
      Should -Invoke Start-Process -ParameterFilter { $ArgumentList -contains '"C:\Temp Dir\x.msi"' } -Times 1 -Exactly
    }
  }

  Context "Install-OpenSshServer" {
    BeforeEach {
      $script:chocoNames = @()
      $script:chocoUninstallExit = 0
      $script:versions = @($null, $OpenSshTargetVersion)
      $script:versionCalls = 0
      $script:hash = $OpenSshMsiSha256.ToUpper()
      $script:calls = [System.Collections.Generic.List[string]]::new()
      Mock Get-ChocoInstalledName { $script:chocoNames }
      Mock choco { $script:calls.Add('choco'); $global:LASTEXITCODE = $script:chocoUninstallExit }
      Mock Get-OpenSshServerVersion {
        $i = [Math]::Min($script:versionCalls, $script:versions.Count - 1)
        $script:versionCalls++
        $script:versions[$i]
      }
      Mock Invoke-WebRequest { $script:calls.Add('download'); Set-Content -LiteralPath $OutFile -Value 'msi' }
      Mock Get-FileHash { [pscustomobject]@{ Hash = $script:hash } }
      Mock Invoke-Msiexec { $script:calls.Add('msiexec'); 0 }
      Mock Write-Output { }
    }

    It "downloads the pinned URL, verifies, installs and removes the MSI" {
      Install-OpenSshServer
      Should -Invoke Invoke-WebRequest -ParameterFilter { $Uri -eq $OpenSshMsiUrl } -Times 1 -Exactly
      Should -Invoke Invoke-Msiexec -Times 1 -Exactly
      Get-ChildItem -LiteralPath $script:OpenSshDownloadDirOverride | Should -BeNullOrEmpty
      $script:calls | Should -Be @('download', 'msiexec')
    }

    It "compares the hash case-insensitively" {
      $script:hash = $OpenSshMsiSha256.ToLower()
      { Install-OpenSshServer } | Should -Not -Throw
      Should -Invoke Invoke-Msiexec -Times 1 -Exactly
    }

    It "throws on a sha256 mismatch, deletes the file and never runs msiexec" {
      $script:hash = 'AB' * 32
      { Install-OpenSshServer } | Should -Throw "*OpenSSH MSI sha256 mismatch for *$OpenSshMsiVersion.msi from ${OpenSshMsiUrl}: expected $OpenSshMsiSha256, got $($script:hash)*"
      Should -Invoke Invoke-Msiexec -Times 0 -Exactly
      Get-ChildItem -LiteralPath $script:OpenSshDownloadDirOverride | Should -BeNullOrEmpty
    }

    It "does nothing when sshd is already at the pinned major.minor" {
      $script:versions = @($OpenSshTargetVersion)
      Install-OpenSshServer
      Should -Invoke Invoke-WebRequest -Times 0 -Exactly
      Should -Invoke Invoke-Msiexec -Times 0 -Exactly
      Should -Invoke Write-Output -ParameterFilter { $InputObject -eq "OpenSSH server $OpenSshTargetVersion already installed" } -Times 1 -Exactly
    }

    It "reinstalls when sshd is one minor below the pinned version" {
      $below = [version]"$($OpenSshTargetVersion.Major).$($OpenSshTargetVersion.Minor - 1)"
      $script:versions = @($below, $OpenSshTargetVersion)
      Install-OpenSshServer
      Should -Invoke Invoke-Msiexec -Times 1 -Exactly
    }

    It "warns but does not uninstall when sshd is current and choco still lists openssh" {
      $script:versions = @($OpenSshTargetVersion)
      $script:chocoNames = @('openssh')
      Mock Write-Warning { }
      Install-OpenSshServer
      Should -Invoke Write-Warning -ParameterFilter { $Message -like "*'openssh'*uninstall script has not been checked*left installed*" } -Times 1 -Exactly
      Should -Invoke choco -Times 0 -Exactly
    }

    It "warns once and does not throw when the Chocolatey check fails on the skip path" {
      $script:versions = @($OpenSshTargetVersion)
      Mock Get-ChocoInstalledName { throw 'choco list failed: exit 1' }
      Mock Write-Warning { }
      { Install-OpenSshServer } | Should -Not -Throw
      Should -Invoke Write-Warning -ParameterFilter { $Message -eq 'could not check Chocolatey for openssh: choco list failed: exit 1' } -Times 1 -Exactly
      Should -Invoke Write-Warning -Times 1 -Exactly
    }

    It "does not warn when sshd is current and choco has no openssh" {
      $script:versions = @($OpenSshTargetVersion)
      Mock Write-Warning { }
      Install-OpenSshServer
      Should -Invoke Write-Warning -Times 0 -Exactly
    }

    It "reinstalls when sshd is older than the pinned major.minor" {
      $script:versions = @([version]'9.5', $OpenSshTargetVersion)
      Install-OpenSshServer
      Should -Invoke Invoke-Msiexec -Times 1 -Exactly
    }

    It "makes no choco call when the hash mismatches and openssh is installed in choco" {
      $script:chocoNames = @('openssh')
      $script:hash = 'AB' * 32
      { Install-OpenSshServer } | Should -Throw '*sha256 mismatch*'
      Should -Invoke choco -Times 0 -Exactly
    }

    It "uninstalls Chocolatey openssh once, after the download and before msiexec" {
      $script:chocoNames = @('git', 'openssh')
      Install-OpenSshServer
      Should -Invoke choco -ParameterFilter { $args[0] -eq 'uninstall' -and $args[1] -eq 'openssh' -and $args -contains '-y' } -Times 1 -Exactly
      $script:calls | Should -Be @('download', 'choco', 'msiexec')
    }

    It "does not call choco when openssh is not a Chocolatey package" {
      $script:chocoNames = @('git')
      Install-OpenSshServer
      Should -Invoke choco -Times 0 -Exactly
    }

    It "throws when the Chocolatey uninstall fails and does not run msiexec" {
      $script:chocoNames = @('openssh')
      $script:chocoUninstallExit = 1
      { Install-OpenSshServer } | Should -Throw '*choco uninstall openssh failed: exit 1*'
      Should -Invoke Invoke-Msiexec -Times 0 -Exactly
    }

    It "throws when the installed sshd is below 9.0" {
      $script:versions = @($null, [version]'8.1')
      { Install-OpenSshServer } | Should -Throw "*sshd 8.1 in $($script:OpenSshInstallDirOverride) is below 9.0*"
    }

    It "throws when sshd cannot be read after install" {
      $script:versions = @($null)
      { Install-OpenSshServer } | Should -Throw "*sshd.exe not found or its version unreadable in $($script:OpenSshInstallDirOverride) after install*"
    }

    It "accepts a post-install sshd at the 9.0 floor" {
      $script:versions = @($null, [version]'9.0')
      { Install-OpenSshServer } | Should -Not -Throw
    }

    It "does not clear RebootRequired set by msiexec" {
      $script:RebootRequired = $true
      Install-OpenSshServer
      $script:RebootRequired | Should -BeTrue
    }

    It "propagates a msiexec failure and still removes the MSI" {
      Mock Invoke-Msiexec { throw 'msiexec exit 1603' }
      { Install-OpenSshServer } | Should -Throw '*msiexec exit 1603*'
      Get-ChildItem -LiteralPath $script:OpenSshDownloadDirOverride | Should -BeNullOrEmpty
    }

    It "downloads to the system temp dir when no override is set" {
      $saved = $script:OpenSshDownloadDirOverride
      try {
        $script:OpenSshDownloadDirOverride = $null
        Mock Invoke-WebRequest { $script:calls.Add($OutFile) }
        Mock Remove-Item { }
        Mock Get-FileHash { throw 'stop after download' }
        { Install-OpenSshServer } | Should -Throw '*stop after download*'
        $script:calls[0] | Should -BeLike ((Join-Path ([IO.Path]::GetTempPath()) 'OpenSSH-Win64-v10.4.0.0.msi'))
      } finally {
        $script:OpenSshDownloadDirOverride = $saved
      }
    }
  }
}

Describe "OpenSSH server configuration" {
  BeforeAll {
    # Windows-only service cmdlets are absent on Linux pwsh; stubs let Pester mock them. The ones
    # defined here are removed again in AfterAll.
    $script:sshStubbed = @('Set-Service', 'Restart-Service', 'Get-Service', 'Get-Acl', 'Set-Acl') | Where-Object { -Not (Get-Command $_ -ErrorAction SilentlyContinue) }
    foreach ($name in $script:sshStubbed) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $StartupType, $InputObject, $LiteralPath, $AclObject) }
    }
    # Resolved before any Mock exists: a mocked cmdlet's default body calls the real one through these.
    $script:realCopyItem = Get-Command Copy-Item -CommandType Cmdlet
    $script:realMoveItem = Get-Command Move-Item -CommandType Cmdlet
    $script:expectedConfig = @(
      '# Rendered by dotfiles setup_windows.ps1 (Set-OpenSshServerConfig); local edits are overwritten.'
      'Port 2222'
      'HostKey __PROGRAMDATA__/ssh/ssh_host_rsa_key'
      'KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*'
      'HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256'
      'PubkeyAuthentication yes'
      'PasswordAuthentication no'
      'KbdInteractiveAuthentication no'
      'AuthorizedKeysFile .ssh/authorized_keys'
      'Subsystem sftp sftp-server.exe'
      'Match Group administrators'
      '       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys'
    ) -join "`n"
    $script:expectedConfig += "`n"
  }
  BeforeAll {
    function Add-RegistryKey {
      param([string]$Name, [string]$Content)
      Set-Content -LiteralPath (Join-Path $script:SshKeysRegistryOverride $Name) -Value $Content
    }
  }
  AfterAll {
    foreach ($name in $script:sshStubbed) { Remove-Item -LiteralPath "function:$name" -ErrorAction SilentlyContinue }
    Remove-Variable -Name OpenSshInstallDirOverride, OpenSshDataDirOverride, SshKeysRegistryOverride -Scope Script -ErrorAction SilentlyContinue
  }
  BeforeEach {
    $global:LASTEXITCODE = 0
    $script:OpenSshInstallDirOverride = Join-Path $TestDrive 'ssh-install'
    $script:OpenSshDataDirOverride = Join-Path $TestDrive 'ssh-data'
    $script:SshKeysRegistryOverride = Join-Path $TestDrive 'ssh-registry'
    foreach ($d in @($script:OpenSshInstallDirOverride, $script:OpenSshDataDirOverride, $script:SshKeysRegistryOverride)) {
      if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
      $null = New-Item -ItemType Directory -Path $d
    }
    $script:dataDir = $script:OpenSshDataDirOverride
    $script:rsaKey = Join-Path $script:dataDir 'ssh_host_rsa_key'
    $script:sshdConfig = Join-Path $script:dataDir 'sshd_config'
    $script:adminKeys = Join-Path $script:dataDir 'administrators_authorized_keys'
    $script:utf8 = [Text.UTF8Encoding]::new($false)

    $script:calls = [System.Collections.Generic.List[string]]::new()
    $script:lfBits = '4096'
    $script:lfExit = 0
    $script:keygenExit = 0
    $script:keygenOutput = ''
    $script:sshdTestExit = 0
    $script:sshdTestOutput = ''
    $script:aclOwner = 'S-1-5-32-544'
    $script:aclSids = @('S-1-5-18', 'S-1-5-32-544')
    $script:aclProtected = $true
    $script:aclAllow = @('S-1-5-18', 'S-1-5-32-544')
    $script:aclDeny = @()
    $script:serviceStatus = 'Running'
    $script:restartCreates = $null
    $script:keygenArgs = $null
    Mock Invoke-OpenSshTool {
      if ($Tool -eq 'ssh-keygen.exe' -and $ArgumentList -contains '-lf') {
        $script:calls.Add('keygen-lf')
        return [pscustomobject]@{ Output = "$($script:lfBits) SHA256:abc comment (RSA)"; ExitCode = $script:lfExit }
      }
      if ($Tool -eq 'ssh-keygen.exe') {
        $script:calls.Add('keygen')
        $script:keygenArgs = $ArgumentList
        $path = $ArgumentList[($ArgumentList.IndexOf('-f') + 1)]
        if ($script:keygenExit -eq 0) {
          Set-Content -LiteralPath $path -Value 'new private'
          Set-Content -LiteralPath "$path.pub" -Value 'new public'
        } else {
          Set-Content -LiteralPath $path -Value 'partial private'
        }
        return [pscustomobject]@{ Output = $script:keygenOutput; ExitCode = $script:keygenExit }
      }
      if ($Tool -eq 'sshd.exe') {
        $script:calls.Add('sshd')
        $script:sshdArgs = $ArgumentList
        return [pscustomobject]@{ Output = $script:sshdTestOutput; ExitCode = $script:sshdTestExit }
      }
      throw "unexpected Invoke-OpenSshTool $Tool"
    }
    Mock Set-OpenSshAcl { $script:calls.Add("acl:$(Split-Path -Leaf $Path)"); $script:aclSddl = $Sddl }
    Mock Get-OpenSshAclSummary { [pscustomobject]@{ Owner = $script:aclOwner; Sid = $script:aclSids; FullControlAllow = $script:aclAllow; Deny = $script:aclDeny; Protected = $script:aclProtected } }
    Mock Set-Service { $script:calls.Add('set-service') }
    Mock Restart-Service {
      $script:calls.Add('restart')
      if ($script:restartCreates) { Set-Content -LiteralPath (Join-Path $script:dataDir $script:restartCreates) -Value 'default key' }
    }
    Mock Get-Service { [pscustomobject]@{ Status = $script:serviceStatus } }
    Mock Write-Output { }
  }

  Context "Get-OpenSshDataDir" {
    It "returns the override when set" {
      Get-OpenSshDataDir | Should -Be $script:OpenSshDataDirOverride
    }
    It "falls back to ssh under ProgramData" {
      $saved = $env:ProgramData
      $savedOverride = $script:OpenSshDataDirOverride
      try {
        $env:ProgramData = Join-Path $TestDrive 'pd'
        $script:OpenSshDataDirOverride = $null
        Get-OpenSshDataDir | Should -Be (Join-Path $env:ProgramData 'ssh')
      } finally {
        $script:OpenSshDataDirOverride = $savedOverride
        if ($null -eq $saved) { Remove-Item Env:ProgramData -ErrorAction SilentlyContinue } else { $env:ProgramData = $saved }
      }
    }
  }

  Context "Get-OpenSshRsaBits" {
    It "returns 0 without running ssh-keygen when the key is absent" {
      Get-OpenSshRsaBits -Path (Join-Path $script:dataDir 'missing.pub') | Should -Be 0
      Should -Invoke Invoke-OpenSshTool -Times 0 -Exactly
    }
    It "returns the first field of ssh-keygen -lf" {
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'x'
      $script:lfBits = '3072'
      Get-OpenSshRsaBits -Path "$($script:rsaKey).pub" | Should -Be 3072
      Should -Invoke Invoke-OpenSshTool -ParameterFilter { $Tool -eq 'ssh-keygen.exe' -and $ArgumentList -contains '-lf' -and $ArgumentList -contains "$($script:rsaKey).pub" } -Times 1 -Exactly
    }
    It "returns 0 when ssh-keygen fails" {
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'x'
      $script:lfExit = 1
      Get-OpenSshRsaBits -Path "$($script:rsaKey).pub" | Should -Be 0
    }
    It "returns 0 when the output is unparseable" {
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'x'
      $script:lfBits = 'not-a-number'
      Get-OpenSshRsaBits -Path "$($script:rsaKey).pub" | Should -Be 0
    }
  }

  Context "New-OpenSshHostKey" {
    It "backs up a 3072-bit pair and generates a 4096-bit key" {
      Set-Content -LiteralPath $script:rsaKey -Value 'old private'
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
      $script:lfBits = '3072'
      $record = New-OpenSshHostKey
      $record.Backups.Count | Should -Be 2
      $script:keygenArgs | Should -Be @('-q', '-t', 'rsa', '-b', '4096', '-N', '', '-f', $script:rsaKey)
      (Get-Content -LiteralPath $script:rsaKey -Raw).Trim() | Should -Be 'new private'
      $backups = @(Get-ChildItem -LiteralPath $script:dataDir -Filter 'ssh_host_rsa_key*.bak-*')
      $backups.Count | Should -Be 2
      ($backups | Where-Object Name -Match '^ssh_host_rsa_key\.bak-\d{8}T\d{6}Z$' | Get-Content -Raw).Trim() | Should -Be 'old private'
      ($backups | Where-Object Name -Match '^ssh_host_rsa_key\.pub\.bak-\d{8}T\d{6}Z$' | Get-Content -Raw).Trim() | Should -Be 'old public'
    }
    It "regenerates a 4096-bit public key whose private key is missing" {
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
      New-OpenSshHostKey | Should -Not -BeNullOrEmpty
      $script:calls | Should -Contain 'keygen'
    }
    It "leaves a 4096-bit key alone" {
      Set-Content -LiteralPath $script:rsaKey -Value 'old private'
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
      New-OpenSshHostKey | Should -BeNullOrEmpty
      $script:calls | Should -Not -Contain 'keygen'
      @(Get-ChildItem -LiteralPath $script:dataDir -Filter '*.bak-*').Count | Should -Be 0
      (Get-Content -LiteralPath $script:rsaKey -Raw).Trim() | Should -Be 'old private'
    }
    It "throws naming the directory when the data directory is missing" {
      Remove-Item -LiteralPath $script:dataDir -Recurse -Force
      { New-OpenSshHostKey } | Should -Throw "*OpenSSH data dir $($script:dataDir) missing: install the OpenSSH MSI first*"
      $script:calls.Count | Should -Be 0
      Test-Path -LiteralPath $script:dataDir | Should -BeFalse
    }
    It "generates a key without backups when none exists" {
      New-OpenSshHostKey
      $script:calls | Should -Contain 'keygen'
      (Get-Content -LiteralPath $script:rsaKey -Raw).Trim() | Should -Be 'new private'
      @(Get-ChildItem -LiteralPath $script:dataDir -Filter '*.bak-*').Count | Should -Be 0
    }
    It "restores the backups and throws when ssh-keygen fails" {
      Set-Content -LiteralPath $script:rsaKey -Value 'old private'
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
      $script:lfBits = '3072'
      $script:keygenExit = 1
      $script:keygenOutput = 'keygen exploded'
      { New-OpenSshHostKey } | Should -Throw "*ssh-keygen failed generating $($script:rsaKey): exit 1*keygen exploded*"
      (Get-Content -LiteralPath $script:rsaKey -Raw).Trim() | Should -Be 'old private'
      (Get-Content -LiteralPath "$($script:rsaKey).pub" -Raw).Trim() | Should -Be 'old public'
      @(Get-ChildItem -LiteralPath $script:dataDir -Filter '*.bak-*').Count | Should -Be 0
    }
    It "reports a failed restore after a keygen failure" {
      Set-Content -LiteralPath $script:rsaKey -Value 'old private'
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
      $script:lfBits = '3072'
      $script:keygenExit = 1
      Mock Move-Item { & $script:realMoveItem -LiteralPath $LiteralPath -Destination $Destination }
      Mock Move-Item { throw 'locked' } -ParameterFilter { $Destination -eq $script:rsaKey }
      { New-OpenSshHostKey } | Should -Throw '*ssh-keygen failed*rollback also failed: could not restore*locked*'
    }
    It "undoes the first move when the second move fails" {
      Set-Content -LiteralPath $script:rsaKey -Value 'old private'
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
      $script:lfBits = '3072'
      Mock Move-Item { & $script:realMoveItem -LiteralPath $LiteralPath -Destination $Destination }
      Mock Move-Item { throw 'pub locked' } -ParameterFilter { $LiteralPath -eq "$($script:rsaKey).pub" }
      { New-OpenSshHostKey } | Should -Throw '*pub locked*'
      (Get-Content -LiteralPath $script:rsaKey -Raw).Trim() | Should -Be 'old private'
      $script:calls | Should -Not -Contain 'keygen'
    }
    It "removes a partial key when ssh-keygen fails with no previous key" {
      $script:keygenExit = 1
      { New-OpenSshHostKey } | Should -Throw '*ssh-keygen failed*'
      Test-Path -LiteralPath $script:rsaKey | Should -BeFalse
    }
  }

  Context "Get-OpenSshAdminKeyLine" {
    It "reads fleet and the two legacy files, first line of each, in ordinal file-name order" {
      # Names differ by more than case (Windows and APFS fold case): ordinal puts Z before a, culture order a before Z.
      Add-RegistryKey 'a.fleet.pub' "ssh-ed25519 BBBB b-comment`nssh-ed25519 SECONDLINE x"
      Add-RegistryKey 'Z.fleet.pub' 'ssh-ed25519 UPPER upper-comment'
      Add-RegistryKey 'legacy-shared.home.pub' 'ssh-rsa HOME home'
      Add-RegistryKey 'legacy-shared.fleet-ed25519.pub' 'ssh-ed25519 LEGACY legacy'
      Add-RegistryKey 'laptop.github.pub' 'ssh-ed25519 GITHUB gh'
      Add-RegistryKey 'other.pub' 'ssh-ed25519 OTHER o'
      @(Get-OpenSshAdminKeyLine) | Should -Be @(
        'ssh-ed25519 UPPER upper-comment',
        'ssh-ed25519 BBBB b-comment',
        'ssh-ed25519 LEGACY legacy',
        'ssh-rsa HOME home')
    }
    It "accepts ecdsa- and sk- key types" {
      Add-RegistryKey 'a.fleet.pub' 'ecdsa-sha2-nistp256 AAA a'
      Add-RegistryKey 'b.fleet.pub' 'sk-ssh-ed25519@openssh.com BBB b'
      @(Get-OpenSshAdminKeyLine).Count | Should -Be 2
    }
    It "works with only fleet files when the legacy files are absent" {
      Add-RegistryKey 'a.fleet.pub' 'ssh-ed25519 AAA a'
      @(Get-OpenSshAdminKeyLine) | Should -Be @('ssh-ed25519 AAA a')
    }
    It "keeps the first of a duplicate key, whatever its comment" {
      Add-RegistryKey 'a.fleet.pub' 'ssh-ed25519 SAMEKEY first'
      Add-RegistryKey 'b.fleet.pub' 'ssh-ed25519 SAMEKEY second'
      Add-RegistryKey 'c.fleet.pub' 'ssh-ed25519 OTHERKEY third'
      @(Get-OpenSshAdminKeyLine) | Should -Be @('ssh-ed25519 SAMEKEY first', 'ssh-ed25519 OTHERKEY third')
    }
    It "throws naming the file when the first line is not a public key" {
      Add-RegistryKey 'bad.fleet.pub' '# a comment, not a key'
      { Get-OpenSshAdminKeyLine } | Should -Throw "*first line of*bad.fleet.pub*"
    }
    It "throws naming the file when a key file is empty" {
      Set-Content -LiteralPath (Join-Path $script:SshKeysRegistryOverride 'empty.fleet.pub') -Value $null
      { Get-OpenSshAdminKeyLine } | Should -Throw '*empty.fleet.pub*'
    }
    It "throws when no key file matches" {
      Add-RegistryKey 'laptop.github.pub' 'ssh-ed25519 GITHUB gh'
      { Get-OpenSshAdminKeyLine } | Should -Throw "*no ssh public keys found in $($script:SshKeysRegistryOverride)*"
    }
    It "throws when the registry directory is missing" {
      Remove-Item -LiteralPath $script:SshKeysRegistryOverride -Recurse -Force
      { Get-OpenSshAdminKeyLine } | Should -Throw "*no ssh public keys found in $($script:SshKeysRegistryOverride)*"
    }
    It "defaults to keys/ssh in the dotfiles checkout" {
      $saved = $script:SshKeysRegistryOverride
      try {
        $script:SshKeysRegistryOverride = $null
        $dir = Join-Path (Get-DotfilesRepoPath) 'keys'
        $dir = Join-Path $dir 'ssh'
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'x.fleet.pub') -Value 'ssh-ed25519 DEFAULT d'
        @(Get-OpenSshAdminKeyLine) | Should -Be @('ssh-ed25519 DEFAULT d')
      } finally {
        $script:SshKeysRegistryOverride = $saved
        Assert-TestDriveHome
        Remove-Item -LiteralPath (Join-Path (Get-DotfilesHome) 'git-repos') -Recurse -Force -ErrorAction SilentlyContinue
      }
    }
  }

  Context "Get-OpenSshConfigText" {
    It "equals the specified config byte for byte" {
      Get-OpenSshConfigText | Should -BeExactly $script:expectedConfig
    }
    It "uses LF line ends and ends with one LF" {
      $text = Get-OpenSshConfigText
      $text | Should -Not -Match "`r"
      $text.EndsWith("`n") | Should -BeTrue
      $text.EndsWith("`n`n") | Should -BeFalse
    }
  }

  Context "Remove-OpenSshStrayHostKey" {
    It "deletes non-RSA host keys and keeps the RSA pair and other files" {
      foreach ($n in @('ssh_host_rsa_key', 'ssh_host_rsa_key.pub', 'ssh_host_ed25519_key', 'ssh_host_ed25519_key.pub',
          'ssh_host_ecdsa_key', 'ssh_host_ecdsa_key.pub', 'ssh_host_dsa_key', 'ssh_host_rsa_key.bak-20260101T000000Z',
          'sshd_config', 'ssh_host_ed25519_key.notakey')) {
        Set-Content -LiteralPath (Join-Path $script:dataDir $n) -Value 'x'
      }
      Remove-OpenSshStrayHostKey
      @(Get-ChildItem -LiteralPath $script:dataDir | Sort-Object Name | ForEach-Object Name) | Should -Be @(
        'ssh_host_ed25519_key.notakey', 'ssh_host_rsa_key', 'ssh_host_rsa_key.bak-20260101T000000Z', 'ssh_host_rsa_key.pub', 'sshd_config')
      Should -Invoke Write-Output -ParameterFilter { $InputObject -like '*ssh_host_ed25519_key.pub*' } -Times 1 -Exactly
    }
    It "does nothing when the data directory is absent" {
      Remove-Item -LiteralPath $script:dataDir -Recurse -Force
      { Remove-OpenSshStrayHostKey } | Should -Not -Throw
    }
  }

  Context "Set-OpenSshServerConfig" {
    BeforeEach {
      Add-RegistryKey 'a.fleet.pub' 'ssh-ed25519 AAA a'
      Add-RegistryKey 'b.fleet.pub' 'ssh-ed25519 BBB b'
      Set-Content -LiteralPath $script:rsaKey -Value 'old private'
      Set-Content -LiteralPath "$($script:rsaKey).pub" -Value 'old public'
    }

    It "writes both files as BOM-less UTF-8, restricts the ACL, checks sshd, enables and restarts" {
      Set-OpenSshServerConfig
      $bytes = [IO.File]::ReadAllBytes($script:sshdConfig)
      $bytes | Should -Be $script:utf8.GetBytes($script:expectedConfig)
      $bytes[0] | Should -Not -Be 0xEF
      $keysBytes = [IO.File]::ReadAllBytes($script:adminKeys)
      $keysBytes | Should -Be $script:utf8.GetBytes("ssh-ed25519 AAA a`nssh-ed25519 BBB b`n")
      $script:sshdArgs | Should -Be @('-t', '-f', $script:sshdConfig)
      Should -Invoke Set-Service -ParameterFilter { $Name -eq 'sshd' -and $StartupType -eq 'Automatic' } -Times 1 -Exactly
      Should -Invoke Restart-Service -ParameterFilter { $Name -eq 'sshd' } -Times 1 -Exactly
      $script:calls | Should -Be @('keygen-lf', 'acl:administrators_authorized_keys', 'acl:ssh_host_rsa_key', 'sshd', 'set-service', 'restart')
    }

    It "backs up and replaces a changed sshd_config" {
      [IO.File]::WriteAllBytes($script:sshdConfig, $script:utf8.GetBytes("Port 22`n"))
      Set-OpenSshServerConfig
      [IO.File]::ReadAllBytes($script:sshdConfig) | Should -Be $script:utf8.GetBytes($script:expectedConfig)
      $backup = @(Get-ChildItem -LiteralPath $script:dataDir -Filter 'sshd_config.bak-*')
      $backup.Count | Should -Be 1
      [IO.File]::ReadAllBytes($backup[0].FullName) | Should -Be $script:utf8.GetBytes("Port 22`n")
    }

    It "writes nothing and does not restart when both files are unchanged and sshd is running" {
      Set-OpenSshServerConfig
      $old = [DateTime]::new(2020, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
      foreach ($f in @($script:sshdConfig, $script:adminKeys)) { (Get-Item -LiteralPath $f).LastWriteTimeUtc = $old }
      $script:calls.Clear()
      Set-OpenSshServerConfig
      foreach ($f in @($script:sshdConfig, $script:adminKeys)) { (Get-Item -LiteralPath $f).LastWriteTimeUtc | Should -Be $old }
      @(Get-ChildItem -LiteralPath $script:dataDir -Filter '*.bak-*').Count | Should -Be 0
      $script:calls | Should -Not -Contain 'restart'
      $script:calls | Should -Contain 'sshd'
      $script:calls | Should -Contain 'set-service'
    }

    It "restarts unchanged files when the service is not running" {
      Set-OpenSshServerConfig
      $script:calls.Clear()
      $script:serviceStatus = 'Stopped'
      Set-OpenSshServerConfig
      $script:calls | Should -Contain 'restart'
    }

    It "restores the previous sshd_config and removes a new admin keys file when sshd -t fails" {
      [IO.File]::WriteAllBytes($script:sshdConfig, $script:utf8.GetBytes("Port 22`n"))
      $script:sshdTestExit = 1
      $script:sshdTestOutput = 'bad config line 3'
      { Set-OpenSshServerConfig } | Should -Throw "*sshd -t failed on $($script:sshdConfig): exit 1: bad config line 3*"
      [IO.File]::ReadAllBytes($script:sshdConfig) | Should -Be $script:utf8.GetBytes("Port 22`n")
      Test-Path -LiteralPath $script:adminKeys | Should -BeFalse
      $script:calls | Should -Not -Contain 'restart'
      $script:calls | Should -Not -Contain 'set-service'
    }

    It "stops before overwriting sshd_config when its backup copy fails" {
      [IO.File]::WriteAllBytes($script:sshdConfig, $script:utf8.GetBytes("Port 22`n"))
      Mock Copy-Item { & $script:realCopyItem -LiteralPath $LiteralPath -Destination $Destination }
      Mock Copy-Item { Write-Error 'backup disk full' } -ParameterFilter { $Destination -like '*.bak-*' }
      { Set-OpenSshServerConfig } | Should -Throw '*backup disk full*'
      [IO.File]::ReadAllBytes($script:sshdConfig) | Should -Be $script:utf8.GetBytes("Port 22`n")
      $script:calls | Should -Not -Contain 'sshd'
    }

    It "restores a previous admin keys file when sshd -t fails" {
      [IO.File]::WriteAllBytes($script:adminKeys, $script:utf8.GetBytes("ssh-ed25519 OLD old`n"))
      $script:sshdTestExit = 1
      { Set-OpenSshServerConfig } | Should -Throw '*sshd -t failed*'
      [IO.File]::ReadAllBytes($script:adminKeys) | Should -Be $script:utf8.GetBytes("ssh-ed25519 OLD old`n")
    }

    It "removes a new sshd_config that had no predecessor when sshd -t fails" {
      $script:sshdTestExit = 1
      { Set-OpenSshServerConfig } | Should -Throw '*sshd -t failed*'
      Test-Path -LiteralPath $script:sshdConfig | Should -BeFalse
    }

    It "applies the protected ACL to the admin keys file and the private host key, not the public key" {
      Set-OpenSshServerConfig
      Should -Invoke Set-OpenSshAcl -ParameterFilter { $Path -eq $script:adminKeys -and $Sddl -eq 'O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)' } -Times 1 -Exactly
      Should -Invoke Set-OpenSshAcl -ParameterFilter { $Path -eq $script:rsaKey -and $Sddl -eq 'O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)' } -Times 1 -Exactly
      Should -Invoke Set-OpenSshAcl -Times 2 -Exactly
    }

    It "throws naming the path when the ACL read-back holds a third SID, removing the new admin keys file and not running sshd" {
      $script:aclSids = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-11')
      { Set-OpenSshServerConfig } | Should -Throw "*ACL on $($script:adminKeys) is not SYSTEM and Administrators only with Allow FullControl*S-1-5-11*"
      Test-Path -LiteralPath $script:adminKeys | Should -BeFalse
      Test-Path -LiteralPath $script:sshdConfig | Should -BeFalse
      $script:calls | Should -Not -Contain 'sshd'
      $script:calls | Should -Not -Contain 'restart'
    }

    It "restores the previous host key pair when validation fails after regeneration" {
      $script:lfBits = '3072'
      $script:sshdTestExit = 1
      { Set-OpenSshServerConfig } | Should -Throw '*sshd -t failed*'
      (Get-Content -LiteralPath $script:rsaKey -Raw).Trim() | Should -Be 'old private'
      (Get-Content -LiteralPath "$($script:rsaKey).pub" -Raw).Trim() | Should -Be 'old public'
      @(Get-ChildItem -LiteralPath $script:dataDir -Filter '*.bak-*' | Where-Object Name -Like 'ssh_host_rsa_key*').Count | Should -Be 0
    }

    It "restarts when only the host key was regenerated and sshd is running" {
      Set-OpenSshServerConfig
      $script:calls.Clear()
      $script:lfBits = '3072'
      Set-OpenSshServerConfig
      $script:calls | Should -Contain 'keygen'
      $script:calls | Should -Contain 'restart'
    }

    It "appends a rollback failure to the original error" {
      [IO.File]::WriteAllBytes($script:sshdConfig, $script:utf8.GetBytes("Port 22`n"))
      $script:sshdTestExit = 1
      Mock Copy-Item { & $script:realCopyItem -LiteralPath $LiteralPath -Destination $Destination -Force:$Force }
      Mock Copy-Item { throw 'disk full' } -ParameterFilter { $Destination -eq $script:sshdConfig }
      { Set-OpenSshServerConfig } | Should -Throw "*sshd -t failed on*rollback also failed: could not restore $($script:sshdConfig): disk full*"
    }

    It "throws before touching anything when the data directory is missing" {
      Remove-Item -LiteralPath $script:dataDir -Recurse -Force
      { Set-OpenSshServerConfig } | Should -Throw '*install the OpenSSH MSI first*'
      $script:calls.Count | Should -Be 0
    }

    It "throws on an empty registry before writing or generating anything" {
      Get-ChildItem -LiteralPath $script:SshKeysRegistryOverride | Remove-Item
      Remove-Item -LiteralPath $script:rsaKey, "$($script:rsaKey).pub"
      { Set-OpenSshServerConfig } | Should -Throw '*no ssh public keys found*'
      @(Get-ChildItem -LiteralPath $script:dataDir).Count | Should -Be 0
      $script:calls.Count | Should -Be 0
    }

    It "removes stray host keys, including one created by the restart, after the restart" {
      Set-Content -LiteralPath (Join-Path $script:dataDir 'ssh_host_ed25519_key') -Value 'x'
      Set-Content -LiteralPath (Join-Path $script:dataDir 'ssh_host_ecdsa_key.pub') -Value 'x'
      $script:restartCreates = 'ssh_host_ecdsa_key'
      Set-OpenSshServerConfig
      @(Get-ChildItem -LiteralPath $script:dataDir -Filter 'ssh_host_*' | ForEach-Object Name | Sort-Object) | Should -Be @('ssh_host_rsa_key', 'ssh_host_rsa_key.pub')
    }

    It "leaves a stray host key in place when sshd -t fails (removal waits for validation and restart)" {
      Set-Content -LiteralPath (Join-Path $script:dataDir 'ssh_host_ed25519_key') -Value 'x'
      $script:sshdTestExit = 1
      { Set-OpenSshServerConfig } | Should -Throw '*sshd -t failed*'
      Test-Path -LiteralPath (Join-Path $script:dataDir 'ssh_host_ed25519_key') | Should -BeTrue
    }

    It "removes a stray key created by the restart even when it is the only one" {
      $script:restartCreates = 'ssh_host_ed25519_key'
      Set-OpenSshServerConfig
      Test-Path -LiteralPath (Join-Path $script:dataDir 'ssh_host_ed25519_key') | Should -BeFalse
    }
  }
}

Describe "OpenSSH ACL helpers" {
  BeforeAll {
    $script:aclStubbed = @('Get-Acl', 'Set-Acl') | Where-Object { -Not (Get-Command $_ -ErrorAction SilentlyContinue) }
    foreach ($name in $script:aclStubbed) {
      Set-Item -Path "function:global:$name" -Value { param($LiteralPath, $AclObject) }
    }
    $script:sddl = 'O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)'
  }
  AfterAll {
    foreach ($name in $script:aclStubbed) { Remove-Item -LiteralPath "function:$name" -ErrorAction SilentlyContinue }
  }
  BeforeEach {
    $script:aclOwner = 'S-1-5-32-544'
    $script:aclSids = @('S-1-5-18', 'S-1-5-32-544')
    $script:aclProtected = $true
    $script:aclAllow = @('S-1-5-18', 'S-1-5-32-544')
    $script:aclDeny = @()
    Mock Set-OpenSshAcl { }
    Mock Get-OpenSshAclSummary { [pscustomobject]@{ Owner = $script:aclOwner; Sid = $script:aclSids; FullControlAllow = $script:aclAllow; Deny = $script:aclDeny; Protected = $script:aclProtected } }
  }

  Context "Set-OpenSshProtectedAcl" {
    It "applies the SDDL and accepts SYSTEM and Administrators only" {
      { Set-OpenSshProtectedAcl -Path 'p' } | Should -Not -Throw
      Should -Invoke Set-OpenSshAcl -ParameterFilter { $Path -eq 'p' -and $Sddl -eq $script:sddl } -Times 1 -Exactly
    }
    It "accepts SYSTEM as owner" {
      $script:aclOwner = 'S-1-5-18'
      { Set-OpenSshProtectedAcl -Path 'p' } | Should -Not -Throw
    }
    It "throws naming the path when the read-back holds a third SID" {
      $script:aclSids = @('S-1-5-18', 'S-1-5-32-544', 'S-1-1-0')
      { Set-OpenSshProtectedAcl -Path 'the-path' } | Should -Throw '*ACL on the-path is not SYSTEM and Administrators only with Allow FullControl*S-1-1-0*'
    }
    It "throws when the owner is neither Administrators nor SYSTEM" {
      $script:aclOwner = 'S-1-5-21-1-2-3-1001'
      { Set-OpenSshProtectedAcl -Path 'the-path' } | Should -Throw '*ACL on the-path*owner S-1-5-21-1-2-3-1001*'
    }
    It "throws when the DACL is empty" {
      $script:aclSids = @()
      $script:aclAllow = @()
      { Set-OpenSshProtectedAcl -Path 'the-path' } | Should -Throw '*ACL on the-path*allowed full control ,*'
    }
    It "throws when Administrators is only denied" {
      $script:aclSids = @('S-1-5-18', 'S-1-5-32-544')
      $script:aclAllow = @('S-1-5-18')
      $script:aclDeny = @('S-1-5-32-544')
      { Set-OpenSshProtectedAcl -Path 'the-path' } | Should -Throw '*ACL on the-path*denied S-1-5-32-544*'
    }
    It "throws when a Deny ACE sits beside both Allow ACEs" {
      $script:aclDeny = @('S-1-5-18')
      { Set-OpenSshProtectedAcl -Path 'the-path' } | Should -Throw '*ACL on the-path*denied S-1-5-18*'
    }
    It "throws when the access rules are not protected from inheritance" {
      $script:aclProtected = $false
      { Set-OpenSshProtectedAcl -Path 'the-path' } | Should -Throw '*ACL on the-path*protected False*'
    }
  }

  Context "Set-OpenSshAcl and Get-OpenSshAclSummary" {
    It "passes a FileSecurity built from the SDDL to Set-Acl" {
      Mock New-OpenSshFileSecurity { [pscustomobject]@{ BuiltFrom = $Sddl } }
      Mock Set-Acl { $script:applied = $AclObject }
      $real = ${function:Set-OpenSshAcl}
      & $real -Path 'x' -Sddl $script:sddl
      Should -Invoke Set-Acl -ParameterFilter { $LiteralPath -eq 'x'  } -Times 1 -Exactly
      $script:applied.BuiltFrom | Should -Be $script:sddl
    }
    It "surfaces the real Set-Acl error" {
      Mock New-OpenSshFileSecurity { [pscustomobject]@{} }
      Mock Set-Acl { [CmdletBinding()] param($LiteralPath, $AclObject) Write-Error 'set-acl boom' }
      { & ${function:Set-OpenSshAcl} -Path 'x' -Sddl $script:sddl } | Should -Throw '*set-acl boom*'
    }
    It "surfaces the real Get-Acl error" {
      Mock Get-Acl { [CmdletBinding()] param($LiteralPath) Write-Error 'get-acl boom' }
      { & ${function:Get-OpenSshAclSummary} -Path 'x' } | Should -Throw '*get-acl boom*'
    }
    It "summarises owner, SIDs, allow-rule SIDs, allowed full control, denies and protection from Get-Acl by SID" {
      $security = [pscustomobject]@{ AreAccessRulesProtected = $true }
      # Like the real object, answers with a name unless the caller asks for SecurityIdentifier.
      $security | Add-Member -MemberType ScriptMethod -Name GetOwner -Value {
        param($type)
        [pscustomobject]@{ Value = $(if ($type -eq [Security.Principal.SecurityIdentifier]) { 'S-1-5-32-544' } else { 'BUILTIN\Administrators' }) }
      }
      $security | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value {
        param($inherited, $explicit, $type)
        $bySid = $type -eq [Security.Principal.SecurityIdentifier]
        $full = [Security.AccessControl.FileSystemRights]::FullControl
        $read = [Security.AccessControl.FileSystemRights]::Read
        $rows = @(
          @{ Sid = 'S-1-5-18'; Name = 'NT AUTHORITY\SYSTEM'; Type = 'Allow'; Rights = $full },
          @{ Sid = 'S-1-1-0'; Name = 'Everyone'; Type = 'Allow'; Rights = $read },
          @{ Sid = 'S-1-5-32-544'; Name = 'BUILTIN\Administrators'; Type = 'Deny'; Rights = $full })
        foreach ($row in $rows) {
          [pscustomobject]@{
            IdentityReference = [pscustomobject]@{ Value = $(if ($bySid) { $row.Sid } else { $row.Name }) }
            AccessControlType = $row.Type
            FileSystemRights  = $row.Rights
          }
        }
      }
      Mock Get-Acl { $security }
      $summary = & ${function:Get-OpenSshAclSummary} -Path 'x'
      Should -Invoke Get-Acl -ParameterFilter { $LiteralPath -eq 'x'  } -Times 1 -Exactly
      $summary.Owner | Should -Be 'S-1-5-32-544'
      @($summary.Sid | Sort-Object) | Should -Be @('S-1-1-0', 'S-1-5-18', 'S-1-5-32-544')
      @($summary.AllowSid | Sort-Object) | Should -Be @('S-1-1-0', 'S-1-5-18')
      @($summary.FullControlAllow) | Should -Be @('S-1-5-18')
      @($summary.Deny) | Should -Be @('S-1-5-32-544')
      $summary.Protected | Should -BeTrue
    }
  }
}

Describe "Invoke-OpenSshTool argument passing" {
  It "delivers an empty argument to the tool even when the caller set Legacy passing" -Skip:($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows) {
    $script:OpenSshInstallDirOverride = Join-Path $TestDrive 'argv-install'
    $null = New-Item -ItemType Directory -Path $script:OpenSshInstallDirOverride -Force
    $stub = Join-Path $script:OpenSshInstallDirOverride 'ssh-keygen.exe'
    # A shell script standing in for the binary: prints each argv entry between brackets.
    Set-Content -LiteralPath $stub -Value "#!/bin/sh`nfor a in `"`$@`"; do printf '[%s]\n' `"`$a`"; done"
    chmod +x $stub
    try {
      $PSNativeCommandArgumentPassing = 'Legacy'
      $result = Invoke-OpenSshTool -Tool 'ssh-keygen.exe' -ArgumentList @('-N', '', '-f', 'k')
    } finally {
      $PSNativeCommandArgumentPassing = 'Standard'
      Remove-Variable -Name OpenSshInstallDirOverride -Scope Script -ErrorAction SilentlyContinue
    }
    $result.Output | Should -Be "[-N]`n[]`n[-f]`n[k]"
  }
}

Describe "Get-SshUserKeyName" {
  AfterEach { $script:ComputerNameOverride = 'test-host' }
  It "lower-cases the computer name and appends -win" {
    $script:ComputerNameOverride = 'CRUNCHER'
    Get-SshUserKeyName | Should -Be 'cruncher-win'
  }
  It "reads COMPUTERNAME when no override is set" {
    $saved = $env:COMPUTERNAME
    try {
      $script:ComputerNameOverride = $null
      $env:COMPUTERNAME = 'Some-PC'
      Get-SshUserKeyName | Should -Be 'some-pc-win'
    } finally {
      if ($null -eq $saved) { Remove-Item Env:COMPUTERNAME -ErrorAction SilentlyContinue } else { $env:COMPUTERNAME = $saved }
    }
  }
}

Describe "Get-SshKeyFileCipher" {
  BeforeEach { $script:keyPath = Join-Path $TestDrive 'cipher_key' }
  It "returns none for an unencrypted key" {
    New-SshKeyFileFixture -Path $script:keyPath -Cipher 'none'
    Get-SshKeyFileCipher -Path $script:keyPath | Should -Be 'none'
  }
  It "returns the cipher name of an encrypted key" {
    New-SshKeyFileFixture -Path $script:keyPath -Cipher 'aes256-ctr'
    Get-SshKeyFileCipher -Path $script:keyPath | Should -Be 'aes256-ctr'
  }
  It "refuses a PEM key without the openssh armour" {
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN RSA ' + 'PRIVATE KEY-----'), 'AAAA', ('-----END RSA ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "refuses a wrong magic even when the length-prefixed cipher after it is valid" {
    # Only the magic check can reject this body: the rest is a well-formed "none" cipher field.
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v2`0") + [byte[]]@(0, 0, 0, 4) + [Text.Encoding]::ASCII.GetBytes('none') + [byte[]](1..16)
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), [Convert]::ToBase64String($body), ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "refuses a body that is not base64" {
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), '!!!not base64!!!', ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "reads the length big-endian: an upper byte of 1 means 256, which overruns the body" {
    # Reading only the low byte would give length 0 and return an empty cipher name.
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0") + [byte[]]@(0, 0, 1, 0) + [byte[]](1..16)
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), [Convert]::ToBase64String($body), ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "refuses a length whose low byte is a valid 4 but whose big-endian value is 65540" {
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0") + [byte[]]@(0, 1, 0, 4) + [Text.Encoding]::ASCII.GetBytes('none') + [byte[]](1..16)
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), [Convert]::ToBase64String($body), ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "refuses a length with the high bit set instead of throwing ArgumentOutOfRange" {
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0") + [byte[]]@(0x80, 0, 0, 4) + [Text.Encoding]::ASCII.GetBytes('none') + [byte[]](1..16)
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), [Convert]::ToBase64String($body), ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "refuses a body shorter than the magic plus the length field" {
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0") + [byte[]]@(0, 0)
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), [Convert]::ToBase64String($body), ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
  It "refuses a body truncated inside the cipher field" {
    $body = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0") + [byte[]]@(0, 0, 0, 10) + [byte[]]@(65, 66)
    Set-Content -LiteralPath $script:keyPath -Value @(('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'), [Convert]::ToBase64String($body), ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    { Get-SshKeyFileCipher -Path $script:keyPath } | Should -Throw "$($script:keyPath) is not an openssh-key-v1 key"
  }
}

Describe "Get-SshKeygenPath and Invoke-SshKeygen" {
  AfterEach { $script:SshKeygenPathOverride = $null }
  It "returns the override when set" {
    $script:SshKeygenPathOverride = Join-Path $TestDrive 'fake-ssh-keygen'
    Get-SshKeygenPath | Should -Be $script:SshKeygenPathOverride
  }
  It "falls back to Git's bundled ssh-keygen under ProgramFiles" {
    $saved = $env:ProgramFiles
    try {
      $env:ProgramFiles = Join-Path $TestDrive 'pf'
      Get-SshKeygenPath | Should -Be (Join-Path $env:ProgramFiles 'Git\usr\bin\ssh-keygen.exe')
    } finally {
      if ($null -eq $saved) { Remove-Item Env:ProgramFiles -ErrorAction SilentlyContinue } else { $env:ProgramFiles = $saved }
    }
  }
  It "runs the resolved binary, joins output with LF, returns the exit code and keeps an empty argument under Legacy" {
    # pwsh stands in for ssh-keygen: a real native process that reports how many arguments reached it.
    $script:SshKeygenPathOverride = [Environment]::ProcessPath
    $probe = Join-Path $TestDrive 'argc.ps1'
    Set-Content -LiteralPath $probe -Value '"argc=$($args.Count)"; "first=[$($args[0])]"; exit 3'
    $PSNativeCommandArgumentPassing = 'Legacy'
    $result = & $global:RealInvokeSshKeygen -ArgumentList @('-NoProfile', '-File', $probe, '', 'x')
    $result.Output | Should -Be "argc=2`nfirst=[]"
    $result.ExitCode | Should -Be 3
  }
}

Describe "Get-SshUserKeyInstallLine" {
  AfterEach { $script:DotfilesHomeOverride = Join-Path $TestDrive 'home' }
  It "escapes a single quote in the profile path for the printed shell line" {
    $script:DotfilesHomeOverride = Join-Path $TestDrive "O'Brien"
    $line = Get-SshUserKeyInstallLine -Purpose 'github' -Name 'cruncher-win'
    $line | Should -BeLike "*wslpath -u '*O'\''Brien'*"
    $line | Should -Not -BeLike "*O'Brien*"
  }
  It "builds the install command from the profile, purpose and registry name" {
    $line = Get-SshUserKeyInstallLine -Purpose 'fleet' -Name 'cruncher-win'
    $line | Should -Be "install -m 644 `"`$(wslpath -u '$(Get-DotfilesHome)')/.ssh/fleet_rsa.pub`" keys/ssh/cruncher-win.fleet.pub"
  }
}

Describe "Invoke-SshUserKeyPurpose" {
  BeforeAll {
    function Invoke-Purpose {
      param([string]$Purpose = 'github')
      $captured = @(Invoke-SshUserKeyPurpose -Purpose $Purpose -Name $script:name -SshDir $script:sshDir -Registry $script:registry 6>&1)
      $script:info = @($captured | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
      $captured | Where-Object { $_ -isnot [Management.Automation.InformationRecord] } | Select-Object -Last 1
    }
    function New-ExistingKey {
      [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Test helper writing only under TestDrive')]
      param([string]$Purpose = 'github', [string]$Cipher = 'none', [string]$PubLine = $script:derivedLine)
      New-SshKeyFileFixture -Path (Join-Path $script:sshDir "${Purpose}_rsa") -Cipher $Cipher
      if ($PubLine) { Set-Content -LiteralPath (Join-Path $script:sshDir "${Purpose}_rsa.pub") -Value $PubLine }
    }
  }
  BeforeEach {
    $global:LASTEXITCODE = 0
    $script:name = 'cruncher-win'
    $script:sshDir = Join-Path $TestDrive 'purpose-ssh'
    $script:registry = Join-Path $TestDrive 'purpose-registry'
    foreach ($d in @($script:sshDir, $script:registry)) {
      if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
      $null = New-Item -ItemType Directory -Path $d
    }
    $script:derivedLine = 'ssh-rsa AAAAderivedbody derived-comment'
    $script:keygenState = @{ GenerateExit = 0; DeriveExit = 0; DeriveOutput = $script:derivedLine }
    # Generation writes a key-file fixture and a .pub, as the real ssh-keygen does.
    Mock Invoke-SshKeygen {
      $key = $ArgumentList[[array]::IndexOf($ArgumentList, '-f') + 1]
      if ($keygenState.GenerateExit -eq 0) {
        New-SshKeyFileFixture -Path $key -Cipher 'none'
        Set-Content -LiteralPath "$key.pub" -Value $derivedLine
      }
      [pscustomobject]@{ Output = 'generate output'; ExitCode = $keygenState.GenerateExit }
    } -ParameterFilter { $ArgumentList -contains '-t' }
    Mock Invoke-SshKeygen {
      [pscustomobject]@{ Output = $keygenState.DeriveOutput; ExitCode = $keygenState.DeriveExit }
    } -ParameterFilter { $ArgumentList -contains '-y' }
  }
  Context "generation" {
    It "generates with the exact argument list when key, .pub and registry file are all absent" {
      $result = Invoke-Purpose -Purpose 'github'
      $key = Join-Path $script:sshDir 'github_rsa'
      $date = Get-Date -Format 'yyyy-MM-dd'
      Should -Invoke Invoke-SshKeygen -Times 1 -Exactly -ParameterFilter {
        ($ArgumentList -join '|') -eq (@('-q', '-t', 'rsa', '-b', '4096', '-N', '', '-f', $key, '-C', "bruce@cruncher-win github $date") -join '|') -and $ArgumentList[5] -ceq '-N' -and $ArgumentList[6] -ceq ''
      }
      $result.Ok | Should -BeTrue
      $result.Generated | Should -BeTrue
      $result.Purpose | Should -Be 'github'
      $result.PubLine | Should -Be $script:derivedLine
    }
    It "proves the generated key with -y -P '' -f <key>" {
      $null = Invoke-Purpose -Purpose 'fleet'
      $key = Join-Path $script:sshDir 'fleet_rsa'
      Should -Invoke Invoke-SshKeygen -Times 1 -Exactly -ParameterFilter {
        ($ArgumentList -join '|') -eq (@('-y', '-P', '', '-f', $key) -join '|')
      }
    }
    It "fails the purpose when ssh-keygen exits non-zero" {
      $script:keygenState.GenerateExit = 1
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Generated | Should -BeFalse
      $result.Error | Should -BeLike "*ssh-keygen*github_rsa*generate output*"
    }
    It "never regenerates an existing key" {
      New-ExistingKey
      $result = Invoke-Purpose
      Should -Invoke Invoke-SshKeygen -Times 0 -Exactly -ParameterFilter { $ArgumentList -contains '-t' }
      $result.Ok | Should -BeTrue
      $result.Generated | Should -BeFalse
    }
  }

  Context "refusals" {
    It "refuses a .pub without its private key and runs nothing" {
      Set-Content -LiteralPath (Join-Path $script:sshDir 'github_rsa.pub') -Value $script:derivedLine
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -Be "$(Join-Path $script:sshDir 'github_rsa').pub exists without its private key; move it aside, then re-run"
      Should -Invoke Invoke-SshKeygen -Times 0 -Exactly
    }
    It "refuses a registered github .pub with no private key, naming the GitHub step" {
      Set-Content -LiteralPath (Join-Path $script:registry 'cruncher-win.github.pub') -Value $script:derivedLine
      $result = Invoke-Purpose -Purpose 'github'
      $result.Ok | Should -BeFalse
      $result.Error | Should -Be 'keys/ssh/cruncher-win.github.pub already exists; not generating; to rotate: git rm and commit keys/ssh/cruncher-win.github.pub from a Linux or WSL checkout, git pull this checkout, delete the old key at https://github.com/settings/keys, then re-run'
      Should -Invoke Invoke-SshKeygen -Times 0 -Exactly
    }
    It "omits the GitHub sentence for fleet" {
      Set-Content -LiteralPath (Join-Path $script:registry 'cruncher-win.fleet.pub') -Value $script:derivedLine
      $result = Invoke-Purpose -Purpose 'fleet'
      $result.Error | Should -Be 'keys/ssh/cruncher-win.fleet.pub already exists; not generating; to rotate: git rm and commit keys/ssh/cruncher-win.fleet.pub from a Linux or WSL checkout, git pull this checkout, then re-run'
    }
    It "fails a PEM key as not an openssh-key-v1 key" {
      Set-Content -LiteralPath (Join-Path $script:sshDir 'github_rsa') -Value @(('-----BEGIN RSA ' + 'PRIVATE KEY-----'), 'AAAA', ('-----END RSA ' + 'PRIVATE KEY-----'))
      Set-Content -LiteralPath (Join-Path $script:sshDir 'github_rsa.pub') -Value $script:derivedLine
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -Be "$(Join-Path $script:sshDir 'github_rsa') is not an openssh-key-v1 key"
    }
    It "fails an encrypted key and names the rotation" {
      New-ExistingKey -Cipher 'aes256-ctr'
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -Be "$(Join-Path $script:sshDir 'github_rsa') is encrypted (cipher aes256-ctr); delete it and its .pub by hand, rotate keys/ssh/cruncher-win.github.pub, then re-run"
      Should -Invoke Invoke-SshKeygen -Times 0 -Exactly
    }
    It "fails when the -y derivation exits non-zero" {
      New-ExistingKey
      $script:keygenState.DeriveExit = 1
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $key = Join-Path $script:sshDir 'github_rsa'
      $result.Error | Should -Be "$key.pub is missing or does not match its private key; rewrite it with ssh-keygen -y -f $key, then re-run"
    }
    It "fails when -y exits 0 with no output and the .pub is absent" {
      New-ExistingKey -PubLine ''
      $script:keygenState.DeriveOutput = ''
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -BeLike '*github_rsa.pub is missing or does not match its private key*'
    }
    It "takes the key line from -y output that begins with a stderr line" {
      New-ExistingKey
      $script:keygenState.DeriveOutput = "Warning: something on stderr`n$($script:derivedLine)"
      $result = Invoke-Purpose
      $result.Error | Should -BeNullOrEmpty
      $result.Ok | Should -BeTrue
    }
    It "fails when the .pub is absent for an existing key" {
      New-ExistingKey -PubLine ''
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -BeLike '*github_rsa.pub is missing or does not match its private key*'
    }
    It "fails when the .pub differs from the derived key" {
      New-ExistingKey -PubLine 'ssh-rsa AAAAotherbody other'
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -BeLike '*github_rsa.pub is missing or does not match its private key*'
    }
    It "fails a registry file holding a foreign key with R5's rotation text" {
      New-ExistingKey
      Set-Content -LiteralPath (Join-Path $script:registry 'cruncher-win.github.pub') -Value 'ssh-rsa AAAAforeign wsl-cruncher'
      $result = Invoke-Purpose
      $result.Ok | Should -BeFalse
      $result.Error | Should -Be 'keys/ssh/cruncher-win.github.pub already exists; not generating; to rotate: git rm and commit keys/ssh/cruncher-win.github.pub from a Linux or WSL checkout, git pull this checkout, delete the old key at https://github.com/settings/keys, then re-run'
    }
  }

  Context "registry instruction" {
    It "prints the .pub line and the install command when the registry file is absent" {
      New-ExistingKey
      $result = Invoke-Purpose
      $result.Ok | Should -BeTrue
      $script:info | Should -Contain $script:derivedLine
      $script:info | Should -Contain (Get-SshUserKeyInstallLine -Purpose 'github' -Name 'cruncher-win')
    }
    It "prints nothing when the registry file already holds this key" {
      New-ExistingKey
      Set-Content -LiteralPath (Join-Path $script:registry 'cruncher-win.github.pub') -Value 'ssh-rsa AAAAderivedbody a-different-comment'
      $result = Invoke-Purpose
      $result.Ok | Should -BeTrue
      $script:info.Count | Should -Be 0
    }
    It "prints nothing for a purpose that failed" {
      New-ExistingKey -Cipher 'aes256-ctr'
      $null = Invoke-Purpose
      $script:info.Count | Should -Be 0
    }
    It "never writes under the registry directory" {
      New-ExistingKey
      $before = @(Get-ChildItem -LiteralPath $script:registry -Recurse -Force | ForEach-Object { $_.FullName })
      $null = Invoke-Purpose
      $null = Invoke-Purpose -Purpose 'fleet'
      $after = @(Get-ChildItem -LiteralPath $script:registry -Recurse -Force | ForEach-Object { $_.FullName })
      $after.Count | Should -Be $before.Count
    }
  }
}

Describe "Initialize-SshUserKey" {
  BeforeAll {
    # Runs the step and splits its information stream from its output; returns the error text or $null.
    function Invoke-InitStep {
      $script:thrown = $null
      $script:info = @()
      try {
        $captured = @(Initialize-SshUserKey 6>&1)
        $script:info = @($captured | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
      } catch {
        $script:thrown = $_.Exception.Message
      }
    }
  }
  BeforeEach {
    Reset-TestHome
    $script:CurrentUserSidOverride = 'S-1-5-21-1-2-3-1001'
    $script:ComputerNameOverride = 'cruncher'
    $script:userHome = Get-DotfilesHome
    $script:sshDir = Join-Path $script:userHome '.ssh'
    $repoSsh = Join-Segment (Get-DotfilesRepoPath) '.ssh'
    $null = New-Item -ItemType Directory -Path $repoSsh -Force
    Set-Content -LiteralPath (Join-Path $repoSsh 'config') -Value 'tracked config'
    Set-Content -LiteralPath (Join-Path $repoSsh 'known_hosts_fleet') -Value 'tracked fleet hosts'
    $script:registry = Join-Path $TestDrive 'init-registry'
    if (Test-Path -LiteralPath $script:registry) { Remove-Item -LiteralPath $script:registry -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $script:registry
    $script:SshKeysRegistryOverride = $script:registry
    # Per-purpose outcomes the mocked rule function returns; every purpose, passing or failed, gets a key and a .pub on disk.
    $script:purposes = @{
      github = @{ Ok = $true; Generated = $false; Error = $null }
      fleet  = @{ Ok = $true; Generated = $false; Error = $null }
    }
    $script:ran = [System.Collections.Generic.List[string]]::new()
    Mock Invoke-SshUserKeyPurpose {
      $script:ran.Add($Purpose)
      $outcome = $script:purposes[$Purpose]
      # The key and .pub stay on disk even for a failed purpose, so only R23's Ok check (not a missing file) can skip later steps.
      $null = New-Item -ItemType Directory -Path $SshDir -Force
      Set-Content -LiteralPath (Join-Path $SshDir "${Purpose}_rsa") -Value 'key'
      Set-Content -LiteralPath (Join-Path $SshDir "${Purpose}_rsa.pub") -Value "ssh-rsa AAAA$Purpose comment"
      [pscustomobject]@{ Purpose = $Purpose; Ok = $outcome.Ok; Generated = $outcome.Generated; Error = $outcome.Error; PubLine = "ssh-rsa AAAA$Purpose comment" }
    }
    $script:aclSummary = [pscustomobject]@{ Owner = $script:CurrentUserSidOverride; AllowSid = @($script:CurrentUserSidOverride, 'S-1-5-18') }
    Mock Get-OpenSshAclSummary { $script:aclSummary }
    # gh absent unless a Context says otherwise.
    Mock Invoke-Gh { $null } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
  }
  AfterEach {
    $script:SshKeysRegistryOverride = $null
    $script:CurrentUserSidOverride = $null
    $script:ComputerNameOverride = 'test-host'
  }

  Context "config and known_hosts_fleet" {
    It "creates .ssh and copies the tracked config when the destination is absent" {
      Invoke-InitStep
      Get-Content -LiteralPath (Join-Path $script:sshDir 'config') | Should -Be 'tracked config'
    }
    It "never overwrites an existing config" {
      $null = New-Item -ItemType Directory -Path $script:sshDir
      Set-Content -LiteralPath (Join-Path $script:sshDir 'config') -Value 'operator config'
      Invoke-InitStep
      Get-Content -LiteralPath (Join-Path $script:sshDir 'config') | Should -Be 'operator config'
    }
    It "copies known_hosts_fleet when the destination is absent" {
      Invoke-InitStep
      Get-Content -LiteralPath (Join-Path $script:sshDir 'known_hosts_fleet') | Should -Be 'tracked fleet hosts'
    }
    It "replaces known_hosts_fleet when its bytes differ" {
      $null = New-Item -ItemType Directory -Path $script:sshDir
      Set-Content -LiteralPath (Join-Path $script:sshDir 'known_hosts_fleet') -Value 'stale hosts'
      Invoke-InitStep
      Get-Content -LiteralPath (Join-Path $script:sshDir 'known_hosts_fleet') | Should -Be 'tracked fleet hosts'
    }
    It "leaves known_hosts_fleet untouched when the bytes are equal" {
      $null = New-Item -ItemType Directory -Path $script:sshDir
      $dest = Join-Path $script:sshDir 'known_hosts_fleet'
      Copy-Item -LiteralPath (Join-Segment (Get-DotfilesRepoPath) '.ssh/known_hosts_fleet') -Destination $dest
      $stamp = [datetime]::new(2020, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
      (Get-Item -LiteralPath $dest).LastWriteTimeUtc = $stamp
      Invoke-InitStep
      (Get-Item -LiteralPath $dest).LastWriteTimeUtc.Ticks | Should -Be $stamp.Ticks
    }
    It "records a missing tracked file as a failure and still runs both purposes" {
      Remove-Item -LiteralPath (Join-Segment (Get-DotfilesRepoPath) '.ssh/known_hosts_fleet')
      Invoke-InitStep
      $script:ran -join ',' | Should -Be 'github,fleet'
      $script:thrown | Should -BeLike '*known_hosts_fleet*'
    }
  }

  Context "purposes" {
    It "runs github then fleet with the key name, .ssh directory and registry" {
      Invoke-InitStep
      $script:ran -join ',' | Should -Be 'github,fleet'
      $script:thrown | Should -BeNullOrEmpty
      Should -Invoke Invoke-SshUserKeyPurpose -Times 2 -Exactly -ParameterFilter { $Name -eq 'cruncher-win' -and $SshDir -eq $script:sshDir -and $Registry -eq $script:registry }
    }
    It "runs fleet and throws once naming both when both purposes fail" {
      $script:purposes.github = @{ Ok = $false; Generated = $false; Error = 'github boom' }
      $script:purposes.fleet = @{ Ok = $false; Generated = $false; Error = 'fleet boom' }
      Invoke-InitStep
      $script:ran -join ',' | Should -Be 'github,fleet'
      $script:thrown | Should -BeLike '*github boom*'
      $script:thrown | Should -BeLike '*fleet boom*'
    }
    It "continues to fleet when the rule function throws for github" {
      Mock Invoke-SshUserKeyPurpose { if ($Purpose -eq 'github') { throw 'github exploded' }; [pscustomobject]@{ Purpose = $Purpose; Ok = $true; Generated = $false; Error = $null; PubLine = 'x y' } }
      Invoke-InitStep
      Should -Invoke Invoke-SshUserKeyPurpose -Times 1 -Exactly -ParameterFilter { $Purpose -eq 'fleet' }
      $script:thrown | Should -BeLike '*github exploded*'
    }
  }

  Context "GitHub registration" {
    BeforeEach {
      $script:ghCalls = [System.Collections.Generic.List[string]]::new()
      $script:ghList = [pscustomobject]@{ Output = ''; ExitCode = 0 }
      $script:ghAdd = [pscustomobject]@{ Output = 'added'; ExitCode = 0 }
      Mock Invoke-Gh { $script:ghCalls.Add($ArgumentList -join ' '); $script:ghList } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
      Mock Invoke-Gh { $script:ghCalls.Add($ArgumentList -join ' '); $script:ghAdd } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'add' }
    }
    It "lists keys then adds github_rsa.pub with the name and date as title when it is not listed" {
      Invoke-InitStep
      $pub = Join-Path $script:sshDir 'github_rsa.pub'
      $title = "cruncher-win $(Get-Date -Format 'yyyy-MM-dd')"
      $script:ghCalls | Should -Be @('ssh-key list', "ssh-key add $pub --title $title")
      $script:thrown | Should -BeNullOrEmpty
    }
    It "passes the title as one argument" {
      Invoke-InitStep
      Should -Invoke Invoke-Gh -Times 1 -Exactly -ParameterFilter { $ArgumentList[1] -eq 'add' -and $ArgumentList.Count -eq 5 -and $ArgumentList[3] -eq '--title' -and $ArgumentList[4] -like 'cruncher-win ????-??-??' }
    }
    It "does not add a key already listed as an authentication key with the same body" {
      $script:ghList = [pscustomobject]@{ Output = "other`tssh-rsa AAAAother`t2026-01-01`t1`tauthentication`nmine`tssh-rsa AAAAgithub`t2026-01-01`t2`tauthentication"; ExitCode = 0 }
      Invoke-InitStep
      $script:ghCalls | Should -Be @('ssh-key list')
      $script:thrown | Should -BeNullOrEmpty
    }
    It "adds when the same body is listed only as a signing key" {
      $script:ghList = [pscustomobject]@{ Output = "mine`tssh-rsa AAAAgithub`t2026-01-01`t2`tsigning"; ExitCode = 0 }
      Invoke-InitStep
      $script:ghCalls.Count | Should -Be 2
    }
    It "fails the step when gh ssh-key add fails" {
      $script:ghAdd = [pscustomobject]@{ Output = 'HTTP 422'; ExitCode = 1 }
      Invoke-InitStep
      $script:thrown | Should -BeLike '*gh ssh-key add*HTTP 422*'
    }
    It "fails the step when gh ssh-key add cannot run at all" {
      Mock Invoke-Gh { $null } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'add' }
      Invoke-InitStep
      $script:thrown | Should -BeLike '*gh ssh-key add*'
    }
    It "prints the two hint lines and does not fail when gh is absent in a run that generated github_rsa" {
      Mock Invoke-Gh { $null } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
      $script:purposes.github.Generated = $true
      Invoke-InitStep
      $pub = Join-Path $script:sshDir 'github_rsa.pub'
      $script:info | Should -Contain 'gh auth login -s admin:public_key'
      $script:info | Should -Contain "then re-run, or add $pub at https://github.com/settings/ssh/new"
      $script:thrown | Should -BeNullOrEmpty
    }
    It "prints the hint lines and does not fail when gh ssh-key list fails in a run that generated github_rsa" {
      $script:ghList = [pscustomobject]@{ Output = 'missing scope'; ExitCode = 1 }
      $script:purposes.github.Generated = $true
      Invoke-InitStep
      $script:info | Should -Contain 'gh auth login -s admin:public_key'
      $script:thrown | Should -BeNullOrEmpty
      $script:ghCalls | Should -Be @('ssh-key list')
    }
    It "prints nothing and does not fail when gh is absent in a later run" {
      Mock Invoke-Gh { $null } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
      Invoke-InitStep
      $script:info.Count | Should -Be 0
      $script:thrown | Should -BeNullOrEmpty
    }
    It "skips registration for a failed github purpose" {
      $script:purposes.github = @{ Ok = $false; Generated = $false; Error = 'github boom' }
      Invoke-InitStep
      Should -Invoke Invoke-Gh -Times 0 -Exactly
    }
    It "skips registration when github_rsa.pub is absent" {
      Mock Invoke-SshUserKeyPurpose { [pscustomobject]@{ Purpose = $Purpose; Ok = $true; Generated = $false; Error = $null; PubLine = 'x y' } }
      Invoke-InitStep
      Should -Invoke Invoke-Gh -Times 0 -Exactly
    }
    It "registers github even when fleet failed, and reports fleet" {
      $script:purposes.fleet = @{ Ok = $false; Generated = $false; Error = 'fleet boom' }
      Invoke-InitStep
      $script:ghCalls.Count | Should -Be 2
      $script:thrown | Should -BeLike '*fleet boom*'
    }
  }


  Context "gh throwing" {
    It "treats a throwing gh ssh-key list like an absent gh: no failure, hint only in the generating run" {
      Mock Invoke-Gh { throw 'gh crashed' } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
      $script:purposes.github.Generated = $true
      Invoke-InitStep
      $script:thrown | Should -BeNullOrEmpty
      $script:info | Should -Contain 'gh auth login -s admin:public_key'
      Should -Invoke Invoke-Gh -Times 0 -Exactly -ParameterFilter { $ArgumentList[1] -eq 'add' }
    }
    It "prints no hint for a throwing gh ssh-key list in a later run" {
      Mock Invoke-Gh { throw 'gh crashed' } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
      Invoke-InitStep
      $script:thrown | Should -BeNullOrEmpty
      $script:info.Count | Should -Be 0
    }
    It "records a throwing gh ssh-key add as a failure and still runs the ACL check" {
      Mock Invoke-Gh { [pscustomobject]@{ Output = ''; ExitCode = 0 } } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'list' }
      Mock Invoke-Gh { throw 'gh add crashed' } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' -and $ArgumentList[1] -eq 'add' }
      Invoke-InitStep
      $script:thrown | Should -BeLike '*gh add crashed*'
      Should -Invoke Get-OpenSshAclSummary -Times 2 -Exactly
    }
  }

  Context "ACL check" {
    It "accepts keys owned by the current user, SYSTEM and Administrators with allow rules for the same set" {
      $script:aclSummary = [pscustomobject]@{ Owner = $script:CurrentUserSidOverride; AllowSid = @($script:CurrentUserSidOverride, 'S-1-5-18', 'S-1-5-32-544') }
      Invoke-InitStep
      $script:thrown | Should -BeNullOrEmpty
      Should -Invoke Get-OpenSshAclSummary -Times 1 -Exactly -ParameterFilter { $Path -eq (Join-Path $script:sshDir 'github_rsa') }
      Should -Invoke Get-OpenSshAclSummary -Times 1 -Exactly -ParameterFilter { $Path -eq (Join-Path $script:sshDir 'fleet_rsa') }
    }
    It "names the file, the owner SID, /setowner and the grant repair when only the owner offends" {
      $script:aclSummary = [pscustomobject]@{ Owner = 'S-1-5-21-9-9-9-500'; AllowSid = @($script:CurrentUserSidOverride) }
      Invoke-InitStep
      $key = Join-Path $script:sshDir 'github_rsa'
      $user = [Environment]::UserName
      $expected = "$key is accessible to SID S-1-5-21-9-9-9-500, so Windows ssh refuses it; repair with: icacls $key /setowner `"$user`"; icacls $key /inheritance:r /grant:r `"${user}:F`""
      # Exact message, then the end or the next key's failure: a wildcard pattern hides a stray or duplicated repair.
      $script:thrown | Should -Match ([regex]::Escape($expected) + '($|; \S+ is accessible)')
      $script:thrown | Should -Not -BeLike '*/remove:g*'
    }
    It "names the allow SID and /remove:g, with no /setowner, when only an allow rule offends" {
      $script:aclSummary = [pscustomobject]@{ Owner = $script:CurrentUserSidOverride; AllowSid = @($script:CurrentUserSidOverride, 'S-1-1-0') }
      Invoke-InitStep
      $key = Join-Path $script:sshDir 'fleet_rsa'
      $user = [Environment]::UserName
      $expected = "$key is accessible to SID S-1-1-0, so Windows ssh refuses it; repair with: icacls $key /inheritance:r /grant:r `"${user}:F`"; icacls $key /remove:g *S-1-1-0"
      $script:thrown | Should -Match ([regex]::Escape($expected) + '($|; \S+ is accessible)')
      $script:thrown | Should -Not -BeLike '*/setowner*'
    }
    It "lists the repairs in order, one /remove:g per offending allow SID, when owner and allow rules offend" {
      $script:aclSummary = [pscustomobject]@{ Owner = 'S-1-5-21-9-9-9-500'; AllowSid = @('S-1-1-0', 'S-1-5-11', 'S-1-1-0') }
      Invoke-InitStep
      $key = Join-Path $script:sshDir 'github_rsa'
      $user = [Environment]::UserName
      $expected = "$key is accessible to SID S-1-5-21-9-9-9-500, S-1-1-0, S-1-5-11, so Windows ssh refuses it; repair with: icacls $key /setowner `"$user`"; icacls $key /inheritance:r /grant:r `"${user}:F`"; icacls $key /remove:g *S-1-1-0; icacls $key /remove:g *S-1-5-11"
      $script:thrown | Should -Match ([regex]::Escape($expected) + '($|; \S+ is accessible)')
    }
    It "names an owner SID that also holds an allow rule once" {
      $script:aclSummary = [pscustomobject]@{ Owner = 'S-1-1-0'; AllowSid = @('S-1-1-0') }
      Invoke-InitStep
      $key = Join-Path $script:sshDir 'github_rsa'
      $user = [Environment]::UserName
      $expected = "$key is accessible to SID S-1-1-0, so Windows ssh refuses it; repair with: icacls $key /setowner `"$user`"; icacls $key /inheritance:r /grant:r `"${user}:F`"; icacls $key /remove:g *S-1-1-0"
      $script:thrown | Should -Match ([regex]::Escape($expected) + '($|; \S+ is accessible)')
    }
    It "ignores deny rules because only allow SIDs are reported" {
      $script:aclSummary = [pscustomobject]@{ Owner = $script:CurrentUserSidOverride; AllowSid = @($script:CurrentUserSidOverride); Deny = @('S-1-1-0') }
      Invoke-InitStep
      $script:thrown | Should -BeNullOrEmpty
    }
    It "skips the ACL check for a failed purpose and a key it did not examine" {
      $script:purposes.github = @{ Ok = $false; Generated = $false; Error = 'github boom' }
      Invoke-InitStep
      Should -Invoke Get-OpenSshAclSummary -Times 1 -Exactly
      Should -Invoke Get-OpenSshAclSummary -Times 0 -Exactly -ParameterFilter { $Path -like '*github_rsa' }
    }
    It "runs the ACL check after registration, so an offending ACL never blocks it" {
      $script:ghCalls = [System.Collections.Generic.List[string]]::new()
      Mock Invoke-Gh { $script:ghCalls.Add($ArgumentList -join ' '); [pscustomobject]@{ Output = ''; ExitCode = 0 } } -ParameterFilter { $ArgumentList[0] -eq 'ssh-key' }
      $script:aclSummary = [pscustomobject]@{ Owner = 'S-1-5-21-9-9-9-500'; AllowSid = @() }
      Invoke-InitStep
      $script:ghCalls.Count | Should -Be 2
      $script:thrown | Should -BeLike '*S-1-5-21-9-9-9-500*'
    }
    It "records an unreadable ACL as a failure naming the file" {
      Mock Get-OpenSshAclSummary { throw 'acl unreadable' }
      Invoke-InitStep
      $script:thrown | Should -BeLike '*github_rsa*acl unreadable*'
    }
  }

}

Describe "Invoke-Gh" {
  It "returns null when gh does not resolve" {
    Mock Get-Command { $null } -ParameterFilter { $Name -eq 'gh' }
    Mock Invoke-NativeTool { throw 'unexpected native call' }
    & $global:RealInvokeGh -ArgumentList @('ssh-key', 'list') | Should -BeNull
    Should -Invoke Invoke-NativeTool -Times 0 -Exactly
  }
  It "runs the resolved gh by absolute path and returns its output and exit code" {
    Mock Get-Command { [pscustomobject]@{ Source = '/opt/gh/gh' } } -ParameterFilter { $Name -eq 'gh' }
    Mock Invoke-NativeTool { [pscustomobject]@{ Output = 'listed'; ExitCode = 0 } } -ParameterFilter { $Path -eq '/opt/gh/gh' -and ($ArgumentList -join '|') -eq 'ssh-key|list' }
    $result = & $global:RealInvokeGh -ArgumentList @('ssh-key', 'list')
    $result.Output | Should -Be 'listed'
    $result.ExitCode | Should -Be 0
    Should -Invoke Invoke-NativeTool -Times 1 -Exactly
  }
}

Describe "Invoke-SshKeygen real binary" -Tag RealKeygen {
  It "generates an unencrypted key with an empty passphrase under Standard passing" -Skip:([Environment]::OSVersion.Platform -ne 'Win32NT') {
    $script:SshKeygenPathOverride = $null
    $key = Join-Path $TestDrive 'real_rsa'
    $result = & $global:RealInvokeSshKeygen -ArgumentList @('-q', '-t', 'rsa', '-b', '2048', '-N', '', '-f', $key, '-C', 'bruce@test-win github 2026-01-01')
    $result.ExitCode | Should -Be 0
    Get-SshKeyFileCipher -Path $key | Should -Be 'none'
    $derived = & $global:RealInvokeSshKeygen -ArgumentList @('-y', '-P', '', '-f', $key)
    $derived.ExitCode | Should -Be 0
    ($derived.Output -split ' ')[1] | Should -Be ((Get-Content -LiteralPath "$key.pub" -TotalCount 1) -split ' ')[1]
  }
}
