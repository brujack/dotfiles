BeforeAll {
  # Save the home-related environment first, so AfterAll can restore it even if the rest of
  # BeforeAll fails (R12).
  $script:savedEnv = @{
    HOME        = $env:HOME
    USERPROFILE = $env:USERPROFILE
    APPDATA     = $env:APPDATA
  }
  $script:savedProviderHome = (Get-PSProvider FileSystem).Home

  # Every command that could install or change repository state, and every command the
  # profile runs at its top level, is stubbed if absent and mocked before anything else
  # runs. The stubs this file defines are recorded so AfterAll removes exactly those.
  $script:definedStubs = @()
  $script:installNames = @('Install-Module', 'Update-Module', 'Save-Module', 'Set-PSRepository', 'Install-PSResource')
  foreach ($name in $script:installNames) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force, [switch]$AcceptLicense) }
      $script:definedStubs += $name
    }
  }
  # The native-command stubs bind no parameters: their arguments (such as --hook) land in
  # $args, which is also what a mock of a real application sees in a ParameterFilter.
  $script:profileStubs = @{
    'starship'                 = { }
    'starship.exe'             = { }
    'zoxide'                   = { }
    'zoxide.exe'               = { }
    'Set-PSReadLineOption'     = { param([switch]$HistorySearchCursorMovesToEnd) }
    'Set-PSReadLineKeyHandler' = { param($Key, $Function, $ScriptBlock) }
    'Set-PsFzfOption'          = { param($PSReadlineChordProvider, $PSReadlineChordReverseHistory, [switch]$TabExpansion) }
    'Invoke-FzfTabCompletion'  = { }
  }
  foreach ($name in $script:profileStubs.Keys) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value $script:profileStubs[$name]
      $script:definedStubs += $name
    }
  }

  $script:profilePath = (Resolve-Path (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'profile.ps1')).Path
  $script:realPinFile = (Resolve-Path (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath '..', 'powershell_module_pins.psd1')).Path
  $global:ProfileTestPins = @{}
  $data = Import-PowerShellDataFile -LiteralPath $script:realPinFile
  foreach ($g in 'Common', 'Unix') { foreach ($k in $data[$g].Keys) { $global:ProfileTestPins[$k] = $data[$g][$k] } }
  $script:unixModules = @('Microsoft.PowerShell.UnixTabCompletion', 'posh-awsp', 'posh-git', 'PSFzf', 'Terminal-Icons')
  $script:windowsModules = @('posh-awsp', 'posh-git', 'PSFzf', 'Terminal-Icons')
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
  foreach ($name in $script:definedStubs) {
    Remove-Item -LiteralPath "function:$name" -ErrorAction SilentlyContinue
  }
  foreach ($v in 'ProfileTestPins', 'PsrImports', 'PsrWarnings', 'PsrHide', 'PsrVersions', 'PsrNotInstalled') {
    Remove-Variable -Name $v -Scope Global -ErrorAction SilentlyContinue
  }
}

BeforeAll {
  $script:setupMocks = {
  $global:PsrImports = @()
  $global:PsrWarnings = @()
  $global:PsrHide = @()          # modules the Get-Module mock reports as not installed
  $global:PsrVersions = @{}      # per-module installed version, default: the pin
  $global:PsrNotInstalled = @()  # commands Get-Command reports as absent

  foreach ($name in $script:installNames) { Mock $name { } }
  foreach ($name in @('starship', 'starship.exe', 'zoxide', 'zoxide.exe')) { Mock $name { '# init' } }
  Mock Get-Command {
    if ($global:PsrNotInstalled -contains $Name) { return $null }
    [PSCustomObject]@{ Name = $Name }
  }
  Mock Invoke-Expression { }
  Mock Set-PSReadLineOption { }
  Mock Set-PSReadLineKeyHandler { }
  Mock Set-PsFzfOption { }
  Mock Invoke-FzfTabCompletion { }
  Mock Import-Module { $global:PsrImports += [PSCustomObject]@{ Name = $Name; RequiredVersion = $RequiredVersion } }
  Mock Write-Warning { $global:PsrWarnings += $Message }
  # Every module is installed at its pinned version unless the test says otherwise.
  Mock Get-Module {
    foreach ($n in @($Name)) {
      if ($global:PsrHide -contains $n) { continue }
      $v = if ($global:PsrVersions.ContainsKey($n)) { $global:PsrVersions[$n] } else { $global:ProfileTestPins[[string]$n] }
      if ($v) { [PSCustomObject]@{ Name = $n; Version = [version]$v } }
    }
  }
  Mock Set-Location { }
  Mock Get-ChildItem { }
  }
}

Describe "profile.ps1 loaded whole" {
  BeforeEach { . $script:setupMocks }
  It "-OnUnix `$true initialises starship and zoxide by their Unix names" {
    . $script:profilePath -OnUnix $true

    Should -Invoke starship -Exactly -Times 1 -ParameterFilter { $args[0] -eq 'init' -and $args[1] -eq 'powershell' }
    Should -Invoke zoxide -Exactly -Times 1 -ParameterFilter { $args -contains 'init' -and $args -contains 'powershell' }
    Should -Invoke starship.exe -Exactly -Times 0
    Should -Invoke zoxide.exe -Exactly -Times 0
    Should -Invoke Invoke-Expression -Exactly -Times 2
  }

  It "-OnUnix `$false initialises starship and zoxide by their .exe names" {
    . $script:profilePath -OnUnix $false

    Should -Invoke starship.exe -Exactly -Times 1 -ParameterFilter { $args[0] -eq 'init' -and $args[1] -eq 'powershell' }
    Should -Invoke zoxide.exe -Exactly -Times 1 -ParameterFilter { $args -contains 'init' -and $args -contains 'powershell' }
    Should -Invoke starship -Exactly -Times 0
    Should -Invoke zoxide -Exactly -Times 0
    Should -Invoke Invoke-Expression -Exactly -Times 2
  }

  It "feeds the init text to Invoke-Expression" {
    . $script:profilePath -OnUnix $true
    Should -Invoke Invoke-Expression -Exactly -Times 2 -ParameterFilter { "$Command" -like '# init*' }
  }

  It "uses the zoxide pwd hook on PowerShell 6 and later" {
    . $script:profilePath -OnUnix $true
    Should -Invoke zoxide -Exactly -Times 1 -ParameterFilter { $args -contains '--hook' -and $args -contains 'pwd' }
  }

  It "passes the init arguments in order: starship init powershell, zoxide init --hook pwd powershell" {
    . $script:profilePath -OnUnix $true
    Should -Invoke starship -Exactly -Times 1 -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'init' -and $args[1] -eq 'powershell' }
    Should -Invoke zoxide -Exactly -Times 1 -ParameterFilter {
      $args.Count -eq 4 -and $args[0] -eq 'init' -and $args[1] -eq '--hook' -and $args[2] -eq 'pwd' -and $args[3] -eq 'powershell'
    }
  }

  It "-OnUnix `$<value> says so when starship and zoxide are missing" -ForEach @(
    @{ Value = $true;  Names = @('starship', 'zoxide');         Tail = '' }
    @{ Value = $false; Names = @('starship.exe', 'zoxide.exe'); Tail = '.exe' }
  ) {
    $global:PsrNotInstalled = $Names
    $out = . $script:profilePath -OnUnix $Value
    $out | Should -Contain "starship$Tail not installed"
    $out | Should -Contain "zoxide$Tail not installed"
    Should -Invoke Invoke-Expression -Exactly -Times 0
  }

  It "-OnUnix `$<Value> writes nothing to the error stream for a missing tool" -ForEach @(
    @{ Value = $true;  Names = @('starship', 'zoxide') }
    @{ Value = $false; Names = @('starship.exe', 'zoxide.exe') }
  ) {
    $global:PsrNotInstalled = $Names
    # A real Get-Command writes a non-terminating error for a missing name unless told not to.
    Mock Get-Command {
      if ($global:PsrNotInstalled -contains $Name) {
        if ($PSBoundParameters['ErrorAction'] -ne 'SilentlyContinue') { Write-Error "not found: $Name" }
        return $null
      }
      [PSCustomObject]@{ Name = $Name }
    }
    $errs = @(. $script:profilePath -OnUnix $Value 2>&1 | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    $errs.Count | Should -Be 0
  }

  It "skips the PSFzf options and the Tab handler when PSFzf is not loaded" {
    $global:PsrHide = @('PSFzf')
    Mock Get-Module { if ($Name -eq 'PSFzf') { return $null } }
    . $script:profilePath -OnUnix $true
    Should -Invoke Set-PsFzfOption -Exactly -Times 0
    Should -Invoke Set-PSReadLineKeyHandler -Exactly -Times 0 -ParameterFilter { $Key -eq 'Tab' }
    Should -Invoke Set-PSReadLineKeyHandler -Exactly -Times 1 -ParameterFilter { $Key -eq 'UpArrow' }
  }

  It "sets the PSReadLine and PSFzf options" {
    . $script:profilePath -OnUnix $true
    Should -Invoke Set-PSReadLineKeyHandler -Exactly -Times 1 -ParameterFilter { $Key -eq 'UpArrow' -and $Function -eq 'HistorySearchBackward' }
    Should -Invoke Set-PSReadLineKeyHandler -Exactly -Times 1 -ParameterFilter { $Key -eq 'Tab' -and $null -ne $ScriptBlock }
    Should -Invoke Set-PSReadLineOption -Exactly -Times 1 -ParameterFilter { $HistorySearchCursorMovesToEnd }
    Should -Invoke Set-PsFzfOption -Exactly -Times 1 -ParameterFilter { $PSReadlineChordProvider -eq 'Ctrl+t' -and $PSReadlineChordReverseHistory -eq 'Ctrl+r' }
    Should -Invoke Set-PsFzfOption -Exactly -Times 1 -ParameterFilter { $TabExpansion }
  }

  It "imports the Unix module list on load with -OnUnix `$true" {
    . $script:profilePath -OnUnix $true
    Should -Invoke Get-Module -Exactly -Times 1 -ParameterFilter { $ListAvailable }
    $global:PsrImports.Name | Sort-Object | Should -Be ($script:unixModules | Sort-Object)
  }

  It "imports the Windows module list on load with -OnUnix `$false" {
    . $script:profilePath -OnUnix $false
    Should -Invoke Get-Module -Exactly -Times 1 -ParameterFilter { $ListAvailable }
    $global:PsrImports.Name | Sort-Object | Should -Be ($script:windowsModules | Sort-Object)
  }

  It "with no -OnUnix picks the host's starship and zoxide names and module list" {
    $hostUnix = [bool]($IsLinux -or $IsMacOS)
    . $script:profilePath

    $used = if ($hostUnix) { @('starship', 'zoxide') } else { @('starship.exe', 'zoxide.exe') }
    $unused = if ($hostUnix) { @('starship.exe', 'zoxide.exe') } else { @('starship', 'zoxide') }
    Should -Invoke $used[0] -Exactly -Times 1 -ParameterFilter { $args[0] -eq 'init' -and $args[1] -eq 'powershell' }
    Should -Invoke $used[1] -Exactly -Times 1 -ParameterFilter { $args -contains 'init' -and $args -contains 'powershell' }
    Should -Invoke $unused[0] -Exactly -Times 0
    Should -Invoke $unused[1] -Exactly -Times 0
    $expected = if ($hostUnix) { $script:unixModules } else { $script:windowsModules }
    $global:PsrImports.Name | Sort-Object | Should -Be ($expected | Sort-Object)
  }

  It "does not leave `$OnUnix defined after loading" {
    . $script:profilePath -OnUnix $true
    Get-Variable -Name OnUnix -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
  }

  It "can be dot-sourced twice without an alias error" {
    { $ErrorActionPreference = 'Stop'; . $script:profilePath -OnUnix $true; . $script:profilePath -OnUnix $true } | Should -Not -Throw
  }

  It "keeps no AWS helper or module in the profile" {
    . $script:profilePath -OnUnix $true
    foreach ($fn in 'AWSProfilePrd', 'AWSProfileTest', 'ShowIdleDisconnect') {
      Get-Item -LiteralPath "function:$fn" -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
    $global:PsrImports.Name | Should -Not -Contain 'AWSPowerShell.NetCore'
  }
}

Describe "Initialize-ShellTool" {
  # Define only the function under test, so loading the profile does not add calls to the mocks.
  # The cases use the name $Unix because the profile removes its own $OnUnix.
  BeforeEach {
    . $script:setupMocks
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:profilePath, [ref]$null, [ref]$null)
    $def = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Initialize-ShellTool' }, $true)
    . ([scriptblock]::Create($def.Extent.Text))
  }

  It "OnUnix `$<Unix> runs <Exe> with exactly the init arguments and evaluates its output" -ForEach @(
    @{ Unix = $true;  Exe = 'zoxide' }
    @{ Unix = $false; Exe = 'zoxide.exe' }
  ) {
    Mock $Exe { 'line one'; 'line two' }
    Mock Invoke-Expression { }
    Initialize-ShellTool -Name zoxide -InitArgs init, --hook, pwd, powershell -OnUnix $Unix

    Should -Invoke $Exe -Exactly -Times 1 -ParameterFilter {
      $args.Count -eq 4 -and $args[0] -eq 'init' -and $args[1] -eq '--hook' -and $args[2] -eq 'pwd' -and $args[3] -eq 'powershell'
    }
    $expected = ('line one', 'line two' | Out-String)
    Should -Invoke Invoke-Expression -Exactly -Times 1 -ParameterFilter { "$Command" -eq $expected }
  }

  It "OnUnix `$<Unix> says <Exe> not installed and evaluates nothing" -ForEach @(
    @{ Unix = $true;  Exe = 'zoxide' }
    @{ Unix = $false; Exe = 'zoxide.exe' }
  ) {
    $global:PsrNotInstalled = @($Exe)
    $out = Initialize-ShellTool -Name zoxide -InitArgs init, powershell -OnUnix $Unix
    $out | Should -Contain "$Exe not installed"
    Should -Invoke $Exe -Exactly -Times 0
    Should -Invoke Invoke-Expression -Exactly -Times 0
  }
}

Describe "profile navigation helpers and aliases" {
  BeforeEach { . $script:setupMocks }
  It "BackOne goes up one directory" {
    . $script:profilePath -OnUnix $true
    BackOne
    Should -Invoke Set-Location -Exactly -Times 1 -ParameterFilter { $Path -eq '..' }
  }

  It "BackTwo goes up two directories" {
    . $script:profilePath -OnUnix $true
    BackTwo
    Should -Invoke Set-Location -Exactly -Times 1 -ParameterFilter { $Path -eq '../..' }
  }

  It "ShowIcons lists the current directory including hidden files" {
    . $script:profilePath -OnUnix $true
    ShowIcons
    Should -Invoke Get-ChildItem -Exactly -Times 1 -ParameterFilter { $Path -eq '.' -and $Force }
  }

  It "defines <Alias> as an alias of <Target>" -ForEach @(
    @{ Alias = '..';  Target = 'BackOne' }
    @{ Alias = '...'; Target = 'BackTwo' }
    @{ Alias = 'll';  Target = 'ShowIcons' }
    @{ Alias = 'vim'; Target = 'nvim' }
  ) {
    . $script:profilePath -OnUnix $true
    (Get-Alias -Name $Alias).Definition | Should -Be $Target
  }
}

Describe "Import-PinnedModule" {
  BeforeEach {
    . $script:setupMocks
    # Load the profile, then forget what loading itself recorded.
    . $script:profilePath -OnUnix $true
    $global:PsrImports = @()
    $global:PsrWarnings = @()
  }

  It "imports the Unix list with -RequiredVersion from the pin table" {
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    $global:PsrImports.Name | Sort-Object | Should -Be ($script:unixModules | Sort-Object)
    foreach ($i in $global:PsrImports) { $i.RequiredVersion | Should -Be $global:ProfileTestPins[[string]$i.Name] }
    $global:PsrWarnings | Should -BeNullOrEmpty
  }

  It "imports the Windows list, without the Unix completer, with -OnUnix `$false" {
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $false
    $global:PsrImports.Name | Sort-Object | Should -Be ($script:windowsModules | Sort-Object)
    $global:PsrImports.Name | Should -Not -Contain 'Microsoft.PowerShell.UnixTabCompletion'
  }

  It "with no -OnUnix imports the host's list" {
    $hostUnix = [bool]($IsLinux -or $IsMacOS)
    Import-PinnedModule -PinFile $script:realPinFile
    $expected = if ($hostUnix) { $script:unixModules } else { $script:windowsModules }
    $global:PsrImports.Name | Sort-Object | Should -Be ($expected | Sort-Object)
  }

  It "never lists AWSPowerShell.NetCore for either value" {
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $false
    $global:PsrImports.Name | Should -Not -Contain 'AWSPowerShell.NetCore'
  }

  It "scans the installed modules once per call" {
    Should -Invoke Get-Module -Exactly -Times 1 -ParameterFilter { $ListAvailable }   # the profile's own load
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    Should -Invoke Get-Module -Exactly -Times 2 -ParameterFilter { $ListAvailable }
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $false
    Should -Invoke Get-Module -Exactly -Times 3 -ParameterFilter { $ListAvailable }
  }

  It "never imports without -RequiredVersion" {
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    $global:PsrImports | Where-Object { -not $_.RequiredVersion } | Should -BeNullOrEmpty
  }

  It "skips and warns with the remedy when the pinned version is not installed" {
    $global:PsrHide = @('posh-git')
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    $global:PsrImports.Name | Should -Not -Contain 'posh-git'
    @($global:PsrWarnings).Count | Should -Be 1
    $global:PsrWarnings[0] | Should -BeLike "*posh-git*install_powershell_modules.ps1*"
    @($global:PsrImports).Count | Should -Be ($script:unixModules.Count - 1)
  }

  It "does not fall back to a different installed version" {
    $global:PsrVersions = @{ 'posh-git' = '0.7.3' }
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    $global:PsrImports.Name | Should -Not -Contain 'posh-git'
    @($global:PsrWarnings).Count | Should -Be 1
  }

  It "matches an installed module by name, not by version alone" {
    # posh-git (pinned 1.1.0) is absent while Terminal-Icons sits at 1.1.0: a scan result
    # matched on version alone would import posh-git from Terminal-Icons's entry.
    $global:PsrHide = @('posh-git')
    $global:PsrVersions = @{ 'Terminal-Icons' = '1.1.0' }
    Import-PinnedModule -PinFile $script:realPinFile -OnUnix $true
    $global:PsrImports.Name | Should -Not -Contain 'posh-git'
    @($global:PsrWarnings | Where-Object { $_ -like "*'posh-git'*install_powershell_modules.ps1*" }).Count | Should -Be 1
  }

  It "skips and warns for a module that has no pin" {
    $pinFile = Join-Path $TestDrive 'pins.psd1'
    Set-Content -LiteralPath $pinFile -Value "@{ Common = @{ 'posh-git' = '1.1.0' }; Unix = @{} }"
    Import-PinnedModule -PinFile $pinFile -OnUnix $true
    @($global:PsrImports).Count | Should -Be 1
    $global:PsrImports[0].Name | Should -Be 'posh-git'
    $global:PsrImports[0].RequiredVersion | Should -Be '1.1.0'
    @($global:PsrWarnings | Where-Object { $_ -like '*no pin*' }).Count | Should -Be ($script:unixModules.Count - 1)
  }
}

Describe "Get-ModulePinFile" {
  BeforeEach { . $script:setupMocks; . $script:profilePath -OnUnix $true }

  It "finds the pin file next to a regular profile.ps1" {
    $dir = Join-Path $TestDrive 'plain'
    $null = New-Item -ItemType Directory -Path $dir
    $profileFile = Join-Path $dir 'profile.ps1'
    Set-Content -LiteralPath $profileFile -Value '# profile'
    Get-ModulePinFile -ProfilePath $profileFile | Should -Be (Join-Path $dir 'powershell_module_pins.psd1')
  }

  It "follows a symlinked profile.ps1 to the repo directory" {
    $repo = Join-Path $TestDrive 'repo'
    $cfg  = Join-Path $TestDrive 'config'
    $null = New-Item -ItemType Directory -Path $repo, $cfg
    Set-Content -LiteralPath (Join-Path $repo 'profile.ps1') -Value '# profile'
    $link = Join-Path $cfg 'profile.ps1'
    $null = New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path $repo 'profile.ps1')
    Get-ModulePinFile -ProfilePath $link | Should -Be (Join-Path $repo 'powershell_module_pins.psd1')
  }
}

Describe "profile reached through a symlink" {
  BeforeEach { . $script:setupMocks }
  It "finds the pin file by default (no -PinFile) via the profile's own path" {
    $repo = Join-Path $TestDrive 'linkrepo'
    $cfg  = Join-Path $TestDrive 'linkcfg'
    $null = New-Item -ItemType Directory -Path $repo, $cfg
    Copy-Item -LiteralPath $script:realPinFile -Destination (Join-Path $repo 'powershell_module_pins.psd1')
    Copy-Item -LiteralPath $script:profilePath -Destination (Join-Path $repo 'profile.ps1')
    $link = Join-Path $cfg 'profile.ps1'
    $null = New-Item -ItemType SymbolicLink -Path $link -Target (Join-Path $repo 'profile.ps1')

    . $link -OnUnix $true

    $global:PsrImports.Name | Sort-Object | Should -Be ($script:unixModules | Sort-Object)
    $global:PsrWarnings | Should -BeNullOrEmpty
  }
}
