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
  $script:stubbedNames = @('Get-Boxstarter', 'Get-WindowsOptionalFeature', 'Enable-WindowsOptionalFeature',
    'Set-NetFirewallProfile', 'Set-WindowsExplorerOptions', 'Install-Module', 'Update-Module',
    'Set-PSRepository') | Where-Object { -Not (Get-Command $_ -ErrorAction SilentlyContinue) }
  if (-Not (Get-Command Get-Boxstarter -ErrorAction SilentlyContinue)) {
    function global:Get-Boxstarter { }
  }
  if (-Not (Get-Command Get-WindowsOptionalFeature -ErrorAction SilentlyContinue)) {
    function global:Get-WindowsOptionalFeature { param([switch]$Online, [string]$FeatureName) }
  }
  if (-Not (Get-Command Enable-WindowsOptionalFeature -ErrorAction SilentlyContinue)) {
    function global:Enable-WindowsOptionalFeature { param([switch]$Online, [string]$FeatureName) }
  }
  if (-Not (Get-Command Set-NetFirewallProfile -ErrorAction SilentlyContinue)) {
    function global:Set-NetFirewallProfile { param([string[]]$Profile, [string]$Enabled) }
  }
  if (-Not (Get-Command Set-WindowsExplorerOptions -ErrorAction SilentlyContinue)) {
    function global:Set-WindowsExplorerOptions {
      param([switch]$EnableShowHiddenFilesFoldersDrives, [switch]$EnableShowProtectedOSFiles,
        [switch]$EnableShowFileExtensions, [switch]$EnableShowFullPathInTitleBar)
    }
  }
  foreach ($name in @('Install-Module', 'Update-Module', 'Set-PSRepository')) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force) }
    }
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

  # The default mocks below shadow the COM wrappers, so keep their real bodies for the
  # "COM update wrappers" tests, which exercise them.
  $global:RealUpdateWrapper = @{
    'Get-UpdateSearcher'  = ${function:Get-UpdateSearcher}
    'Get-UpdateSession'   = ${function:Get-UpdateSession}
    'Get-UpdateInstaller' = ${function:Get-UpdateInstaller}
  }

  # Fail closed: every command that changes the machine throws unless a test mocks it with a
  # -ParameterFilter that matches the call. An unfiltered inner mock would replace these
  # defaults, so inner mocks of these commands must always be filtered. The Get-Update*
  # wrappers are script functions, so they are mocked here, after the dot-source.
  Mock choco                          { throw "unmocked call: choco $args" }
  Mock Enable-WindowsOptionalFeature  { throw "unmocked call: Enable-WindowsOptionalFeature $args" }
  Mock Set-NetFirewallProfile         { throw "unmocked call: Set-NetFirewallProfile $args" }
  Mock Set-WindowsExplorerOptions     { throw "unmocked call: Set-WindowsExplorerOptions $args" }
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
  Remove-Variable -Name RealUpdateWrapper -Scope Global -ErrorAction SilentlyContinue
  foreach ($name in @($script:stubbedNames) + @('choco', 'wsl', 'shutdown.exe', 'git', 'npm')) {
    Remove-Item -LiteralPath "function:$name" -ErrorAction SilentlyContinue
  }
}

Describe "Install-ChocolateyPackage" {
  BeforeAll {
    # Lower-case hex SHA256 of the given bytes, in the pin's format.
    function global:Set-PinFor([byte[]]$Bytes) {
      $h = [Security.Cryptography.SHA256]::Create()
      try { $hex = [BitConverter]::ToString($h.ComputeHash($Bytes)).Replace('-', '') } finally { $h.Dispose() }
      return $hex.ToLower()
    }
  }
  AfterAll {
    Remove-Item -LiteralPath "function:Set-PinFor" -ErrorAction SilentlyContinue
    Remove-Variable -Name bootstrapBytes -Scope Global -ErrorAction SilentlyContinue
  }
  BeforeEach {
    $global:bootstrapBytes = [Text.Encoding]::UTF8.GetBytes('Write-Output stub')
    Mock Invoke-Expression { }
    Mock Get-Boxstarter { }
    Mock Set-ExecutionPolicy { } -ParameterFilter { $ExecutionPolicy -eq 'Bypass' -and $Scope -eq 'Process' }
    Mock New-Object {
      $fakeWC = [PSCustomObject]@{}
      $fakeWC | Add-Member -MemberType ScriptMethod -Name 'DownloadData' -Value { param($Url) , $global:bootstrapBytes }
      return $fakeWC
    } -ParameterFilter { $TypeName -eq 'System.Net.WebClient' }
    Mock Write-Output { }
  }

  It "runs exactly the hashed bytes, decoded, when the SHA256 matches the pin" {
    Mock Get-Command { return $null } -ParameterFilter { $Name -eq 'choco.exe' }
    Mock choco { @() } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--local-only' }
    Mock choco { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[2] -eq '-y' }
    $BoxstarterBootstrapperSha256 = Set-PinFor $global:bootstrapBytes
    Install-ChocolateyPackage
    Should -Invoke Invoke-Expression -ParameterFilter { [string]::Equals($Command, 'Write-Output stub', [StringComparison]::Ordinal) } -Times 1 -Exactly
    Should -Invoke Get-Boxstarter -Times 1 -Exactly
    Should -Invoke Set-ExecutionPolicy -Times 1 -Exactly -ParameterFilter { $ExecutionPolicy -eq 'Bypass' -and $Scope -eq 'Process' }
    Should -Invoke choco -Times 0 -Exactly -ParameterFilter { $args[0] -eq 'upgrade' }
  }

  It "strips a UTF-8 BOM before executing" {
    Mock Get-Command { return $null } -ParameterFilter { $Name -eq 'choco.exe' }
    Mock choco { @() } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--local-only' }
    Mock choco { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[2] -eq '-y' }
    $global:bootstrapBytes = [byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes('Write-Output stub')
    $BoxstarterBootstrapperSha256 = Set-PinFor $global:bootstrapBytes
    Install-ChocolateyPackage
    Should -Invoke Invoke-Expression -ParameterFilter { [string]::Equals($Command, 'Write-Output stub', [StringComparison]::Ordinal) } -Times 1 -Exactly
  }

  It "throws naming expected and actual hash and never executes on mismatch" {
    Mock Get-Command { return $null } -ParameterFilter { $Name -eq 'choco.exe' }
    $actual = (Set-PinFor $global:bootstrapBytes).ToUpper()
    { Install-ChocolateyPackage } | Should -Throw "*$BoxstarterBootstrapperSha256*$actual*"
    Should -Invoke Invoke-Expression -Times 0
    Should -Invoke Get-Boxstarter    -Times 0
    Should -Invoke choco             -Times 0 -Exactly
  }

  It "skips the download entirely when choco.exe is already present" {
    Mock Get-Command {
      return [PSCustomObject]@{ Name = 'choco.exe' }
    } -ParameterFilter { $Name -eq 'choco.exe' }
    Mock choco { @() } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--local-only' }
    Mock choco { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[2] -eq '-y' }
    Install-ChocolateyPackage
    Should -Invoke New-Object        -Times 0
    Should -Invoke Invoke-Expression -Times 0
    Should -Invoke Get-Boxstarter    -Times 0
    Should -Invoke Set-ExecutionPolicy -Times 0 -Exactly
  }

  It "calls choco install for packages not in the installed list" {
    Mock Get-Command {
      return [PSCustomObject]@{ Name = 'choco.exe' }
    } -ParameterFilter { $Name -eq 'choco.exe' }
    Mock choco { @() } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--local-only' }
    Mock choco { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[2] -eq '-y' }
    Install-ChocolateyPackage
    # Nothing is installed, so each package is installed once, with -y.
    Should -Invoke choco -Exactly -Times 1 -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq 'zoxide' -and $args[2] -eq '-y' }
    Should -Invoke choco -Exactly -Times 1 -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq 'git' -and $args[2] -eq '-y' }
    Should -Invoke choco -Exactly -Times 0 -ParameterFilter { $args[0] -eq 'install' -and $args[1] -eq 'not-a-listed-package' }
  }

  It "skips choco install for packages already in the installed list" {
    Mock Get-Command {
      return [PSCustomObject]@{ Name = 'choco.exe' }
    } -ParameterFilter { $Name -eq 'choco.exe' }
    Mock choco {
      @(
        "1password 1.0",
        "adobereader 1.0",
        "ag 1.0",
        "atom 1.0",
        "awscli 1.0",
        "azure-cli 1.0",
        "bat 1.0",
        "bambustudio 1.0",
        "beyondcompare 1.0",
        "boxstarter 1.0",
        "claude 1.0",
        "claude-code 1.0",
        "crystaldiskmark 1.0",
        "cursoride 1.0",
        "dbeaver 1.0",
        "discord 1.0",
        "docker-desktop 1.0",
        "docker-compose 1.0",
        "dotnet 1.0",
        "evernote 1.0",
        "firefox 1.0",
        "fzf 1.0",
        "gcloudsdk 1.0",
        "geekbench 1.0",
        "gh 1.0",
        "git 1.0",
        "git-lfs 1.0",
        "golang 1.0",
        "googlechrome 1.0",
        "go-task 1.0",
        "iperf3 1.0",
        "k9s 1.0",
        "kubernetes-cli 1.0",
        "kubernetes-helm 1.0",
        "launchy 1.0",
        "lazydocker 1.0",
        "make 1.0",
        "microsoft-teams 1.0",
        "microsoft-windows-terminal 1.0",
        "mongosh 1.0",
        "mongodb-atlas 1.0",
        "neovim 1.0",
        "nodejs 1.0",
        "postman 1.0",
        "powertoys 1.0",
        "putty.install 1.0",
        "python3 1.0",
        "reflect-free 1.0",
        "ripgrep 1.0",
        "rust 1.0",
        "simplenote 1.0",
        "slack 1.0",
        "sourcetree 1.0",
        "spotify 1.0",
        "starship 1.0",
        "steam-client 1.0",
        "teamviewer 1.0",
        "terraform 1.0",
        "typora 1.0",
        "vlc 1.0",
        "vscode 1.0",
        "winscp 1.0",
        "zed 1.0",
        "zoom 1.0",
        "zoxide 1.0",
        "7zip 1.0"
      )
    } -ParameterFilter { $args.Count -eq 2 -and $args[0] -eq 'list' -and $args[1] -eq '--local-only' }
    Mock choco { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[2] -eq '-y' }
    Install-ChocolateyPackage
    Should -Invoke choco -ParameterFilter { $args[0] -eq 'install' } -Times 0 -Exactly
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
    Should -Invoke 'shutdown.exe' -Exactly -Times 0
  }

  It "calls shutdown when rebootRequired is true" {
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

    Install-WindowsUpdate

    Should -Invoke 'shutdown.exe' -Exactly -Times 1 -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq '/t' -and $args[1] -eq '0' -and $args[2] -eq '/r' }
  }
}

Describe "Set-WindowsOption" {
  BeforeEach {
    Mock Set-ItemProperty { } -ParameterFilter {
      $Path -eq 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -and $Name -eq 'fDenyTSConnections'
    }
    Mock Set-NetFirewallProfile { } -ParameterFilter {
      ($Profile -join ',') -eq 'Domain,Public,Private' -and $Enabled -eq 'False'
    }
    Mock Set-WindowsExplorerOptions { } -ParameterFilter {
      $EnableShowHiddenFilesFoldersDrives -and $EnableShowProtectedOSFiles -and
      $EnableShowFileExtensions -and $EnableShowFullPathInTitleBar
    }
  }

  It "calls Set-ItemProperty to enable RDP" {
    Set-WindowsOption
    Should -Invoke Set-ItemProperty -Exactly -Times 1 -ParameterFilter {
      $Path -eq 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -and $Name -eq 'fDenyTSConnections' -and $Value -eq 0
    }
  }

  It "calls Set-NetFirewallProfile to disable all profiles" {
    Set-WindowsOption
    Should -Invoke Set-NetFirewallProfile -Exactly -Times 1 -ParameterFilter {
      ($Profile -join ',') -eq 'Domain,Public,Private' -and $Enabled -eq 'False'
    }
  }

  It "calls Set-WindowsExplorerOptions with correct flags" {
    Set-WindowsOption
    Should -Invoke Set-WindowsExplorerOptions -Exactly -Times 1 -ParameterFilter {
      $EnableShowHiddenFilesFoldersDrives -and $EnableShowProtectedOSFiles -and
      $EnableShowFileExtensions -and $EnableShowFullPathInTitleBar
    }
  }
}

Describe "Install-WSL" {
  It "calls wsl --install when WSL2 is not configured" {
    Mock wsl { @() } -ParameterFilter { $args -contains '--status' }
    Mock wsl { } -ParameterFilter { $args -contains '--install' }
    Install-WSL
    Should -Invoke wsl -ParameterFilter { $args.Count -eq 1 -and $args[0] -eq '--install' } -Times 1 -Exactly
  }

  It "skips wsl --install when WSL2 is already the default" {
    Mock wsl { "WSL version: 2.3.26`nDefault Version: 2`nKernel version: 5.15.0" } -ParameterFilter { $args -contains '--status' }
    Mock wsl { } -ParameterFilter { $args -contains '--install' }
    Install-WSL
    Should -Invoke wsl -ParameterFilter { $args -contains '--install' } -Times 0 -Exactly
  }
}

Describe "Enable-RequiredWindowsOptionalFeature" {
  BeforeEach {
    Mock Write-Output { }
  }

  It "enables features that are disabled" {
    Mock Get-WindowsOptionalFeature {
      [PSCustomObject]@{ FeatureName = $FeatureName; State = 'Disabled' }
    }
    Mock Enable-WindowsOptionalFeature { } -ParameterFilter { $Online -and $FeatureName -in @('Microsoft-Hyper-V', 'Containers-DisposableClientVM') }

    Enable-RequiredWindowsOptionalFeature

    Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly -ParameterFilter { $Online -and $FeatureName -eq 'Microsoft-Hyper-V' }
    Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly -ParameterFilter { $Online -and $FeatureName -eq 'Containers-DisposableClientVM' }
  }

  It "skips enabling features that are already enabled" {
    Mock Get-WindowsOptionalFeature {
      [PSCustomObject]@{ FeatureName = $FeatureName; State = 'Enabled' }
    }
    Mock Enable-WindowsOptionalFeature { } -ParameterFilter { $Online -and $FeatureName -in @('Microsoft-Hyper-V', 'Containers-DisposableClientVM') }

    Enable-RequiredWindowsOptionalFeature

    Should -Invoke Enable-WindowsOptionalFeature -Times 0 -Exactly
  }

  It "enables only the disabled feature when one is disabled and one is already enabled" {
    Mock Get-WindowsOptionalFeature {
      param([switch]$Online, $FeatureName)
      if ($FeatureName -eq 'Microsoft-Hyper-V') {
        [PSCustomObject]@{ FeatureName = 'Microsoft-Hyper-V'; State = 'Disabled' }
      } else {
        [PSCustomObject]@{ FeatureName = $FeatureName; State = 'Enabled' }
      }
    }
    Mock Enable-WindowsOptionalFeature { } -ParameterFilter { $Online -and $FeatureName -in @('Microsoft-Hyper-V', 'Containers-DisposableClientVM') }

    Enable-RequiredWindowsOptionalFeature

    Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly
    Should -Invoke Enable-WindowsOptionalFeature -Times 1 -Exactly -ParameterFilter { $Online -and $FeatureName -eq 'Microsoft-Hyper-V' }
  }
}

Describe "New-DirectoryStructure" {
  BeforeEach {
    Mock New-Item { }
    Mock Write-Output { }
    Mock Test-Path { $true }
  }

  It "creates ~/.config when it does not exist" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*/.config' }
    New-DirectoryStructure
    Should -Invoke New-Item -ParameterFilter { $Path -like '*/.config' } -Times 1
  }

  It "skips ~/.config when it already exists" {
    New-DirectoryStructure
    Should -Invoke New-Item -ParameterFilter { $Path -like '*/.config' } -Times 0
  }

  It "creates ~/git-repos/personal when it does not exist" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*/git-repos/personal' }
    New-DirectoryStructure
    Should -Invoke New-Item -ParameterFilter { $Path -like '*/git-repos/personal' } -Times 1
  }

  It "skips both directories when they already exist" {
    New-DirectoryStructure
    Should -Invoke New-Item -Times 0
  }

  It "rethrows when New-Item fails" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*/.config' }
    Mock New-Item { throw "permission denied" }
    { New-DirectoryStructure } | Should -Throw "permission denied"
  }
}

Describe "Copy-GitConfig" {
  BeforeEach {
    Mock Remove-Item { }
    Mock Copy-Item { }
    Mock Write-Output { }
  }

  It "copies gitconfig when source exists" {
    Mock Test-Path { $true }
    Copy-GitConfig
    Should -Invoke Copy-Item -Times 1
  }

  It "removes existing ~/.gitconfig before copying" {
    Mock Test-Path { $true }
    Copy-GitConfig
    Should -Invoke Remove-Item -Times 1
  }

  It "skips copy when source does not exist" {
    Mock Test-Path { $false }
    Copy-GitConfig
    Should -Invoke Copy-Item -Times 0
  }

  It "rethrows when Copy-Item fails" {
    Mock Test-Path { $true }
    Mock Copy-Item { throw "disk full" }
    { Copy-GitConfig } | Should -Throw "disk full"
  }
}

Describe "Invoke-DotfilesSetup" {
  BeforeEach {
    Mock Set-WindowsOption                     { }
    Mock Install-ChocolateyPackage             { }
    Mock Enable-RequiredWindowsOptionalFeature { }
    Mock Install-WSL                           { }
    Mock Set-ExecutionPolicy                   { } -ParameterFilter { $ExecutionPolicy -eq 'Unrestricted' -and $Scope -eq 'CurrentUser' }
    Mock New-DirectoryStructure                { }
    Mock Copy-GitConfig                        { }
    Mock Install-AiConfig                      { }
    Mock Set-ClaudeConfig                      { }
    Mock Set-CursorConfig                      { }
    Mock Set-NpmGlobalPackages                 { }
  }

  It "calls Set-WindowsOption" {
    Invoke-DotfilesSetup
    Should -Invoke Set-WindowsOption -Times 1 -Exactly
  }
  It "calls Install-ChocolateyPackage" {
    Invoke-DotfilesSetup
    Should -Invoke Install-ChocolateyPackage -Times 1 -Exactly
  }
  It "calls Enable-RequiredWindowsOptionalFeature" {
    Invoke-DotfilesSetup
    Should -Invoke Enable-RequiredWindowsOptionalFeature -Times 1 -Exactly
  }
  It "calls Install-WSL" {
    Invoke-DotfilesSetup
    Should -Invoke Install-WSL -Times 1 -Exactly
  }
  It "calls Set-ExecutionPolicy with Unrestricted CurrentUser" {
    Invoke-DotfilesSetup
    Should -Invoke Set-ExecutionPolicy -ParameterFilter {
      $ExecutionPolicy -eq 'Unrestricted' -and $Scope -eq 'CurrentUser'
    } -Times 1 -Exactly
  }
  It "calls New-DirectoryStructure" {
    Invoke-DotfilesSetup
    Should -Invoke New-DirectoryStructure -Times 1 -Exactly
  }
  It "calls Copy-GitConfig" {
    Invoke-DotfilesSetup
    Should -Invoke Copy-GitConfig -Times 1 -Exactly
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
  It "calls Set-NpmGlobalPackages" {
    Invoke-DotfilesSetup
    Should -Invoke Set-NpmGlobalPackages -Times 1 -Exactly
  }
}

Describe "Invoke-DotfilesUpdate" {
  BeforeEach {
    Mock choco                 { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' }
    Mock Install-WindowsUpdate { }
    Mock Install-AiConfig      { }
    Mock Set-NpmGlobalPackages { }
    Mock Test-Path             { $false }
    Mock Write-Output          { }
  }

  It "runs choco upgrade all -y" {
    Invoke-DotfilesUpdate
    Should -Invoke choco -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'upgrade' -and $args[1] -eq 'all' -and $args[2] -eq '-y' } -Times 1 -Exactly
  }
  It "calls Install-WindowsUpdate" {
    Invoke-DotfilesUpdate
    Should -Invoke Install-WindowsUpdate -Times 1 -Exactly
  }
  It "skips update_powershell_modules.ps1 when not present" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*update_powershell_modules.ps1' }
    { Invoke-DotfilesUpdate } | Should -Not -Throw
  }
  It "calls Install-AiConfig to pull latest config" {
    Invoke-DotfilesUpdate
    Should -Invoke Install-AiConfig -Times 1 -Exactly
  }
  It "calls Set-NpmGlobalPackages to update npm globals" {
    Invoke-DotfilesUpdate
    Should -Invoke Set-NpmGlobalPackages -Times 1 -Exactly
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
  BeforeAll {
    # Fake existing item; Delete() records the call instead of touching disk.
    function global:New-FakeItem {
      param([string]$LinkType, [string]$Target)
      $item = [PSCustomObject]@{ LinkType = $LinkType; Target = $Target; Attributes = $null }
      $item | Add-Member -MemberType ScriptMethod -Name 'Delete' -Value { $global:SafeLinkDeleted++ }
      return $item
    }
  }
  AfterAll {
    Remove-Item -LiteralPath "function:New-FakeItem" -ErrorAction SilentlyContinue
    Remove-Variable -Name SafeLinkDeleted -Scope Global -ErrorAction SilentlyContinue
  }
  BeforeEach {
    $global:SafeLinkDeleted = 0
    Mock Get-Item     { $null }
    Mock Remove-Item  { }
    Mock Move-Item    { }
    Mock New-Item     { }
    Mock Write-Output { }
  }

  It "creates a symlink when link does not exist" {
    New-SafeLink -Target "C:/target/file.json" -Link "C:/link/file.json"
    Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'SymbolicLink' -and $ErrorAction -eq 'Stop' } -Times 1
    Should -Invoke Remove-Item -Times 0
  }

  It "creates a junction when -Junction flag is set" {
    New-SafeLink -Target "C:/target/dir" -Link "C:/link/dir" -Junction
    Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' -and $ErrorAction -eq 'Stop' } -Times 1
    Should -Invoke Remove-Item -Times 0
  }

  It "skips when symlink already points to correct target" {
    Mock Get-Item { New-FakeItem -LinkType 'SymbolicLink' -Target "C:/target/file.json" }
    New-SafeLink -Target "C:/target/file.json" -Link "C:/link/file.json"
    Should -Invoke New-Item    -Times 0
    Should -Invoke Move-Item   -Times 0
    Should -Invoke Remove-Item -Times 0
    $global:SafeLinkDeleted | Should -Be 0
  }

  It "skips when junction already points to correct target" {
    Mock Get-Item { New-FakeItem -LinkType 'Junction' -Target "C:/target/dir" }
    New-SafeLink -Target "C:/target/dir" -Link "C:/link/dir" -Junction
    Should -Invoke New-Item    -Times 0
    Should -Invoke Remove-Item -Times 0
    $global:SafeLinkDeleted | Should -Be 0
  }

  It "removes only the link via Delete when symlink target changed" {
    Mock Get-Item { New-FakeItem -LinkType 'SymbolicLink' -Target "C:/old/file.json" }
    New-SafeLink -Target "C:/new/file.json" -Link "C:/link/file.json"
    $global:SafeLinkDeleted | Should -Be 1
    Should -Invoke Move-Item   -Times 0
    Should -Invoke Remove-Item -Times 0
    Should -Invoke New-Item    -ParameterFilter { $ItemType -eq 'SymbolicLink' } -Times 1
  }

  It "removes only the junction via Delete when junction target changed" {
    Mock Get-Item { New-FakeItem -LinkType 'Junction' -Target "C:/old/dir" }
    New-SafeLink -Target "C:/new/dir" -Link "C:/link/dir" -Junction
    $global:SafeLinkDeleted | Should -Be 1
    Should -Invoke Remove-Item -Times 0
    Should -Invoke New-Item    -ParameterFilter { $ItemType -eq 'Junction' } -Times 1
  }

  It "treats a ReparsePoint attribute without LinkType as a link" {
    Mock Get-Item {
      $i = New-FakeItem -LinkType $null -Target "C:/old/dir"
      $i.Attributes = [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint
      $i
    }
    New-SafeLink -Target "C:/new/dir" -Link "C:/link/dir" -Junction
    $global:SafeLinkDeleted | Should -Be 1
    Should -Invoke Move-Item   -Times 0
    Should -Invoke Remove-Item -Times 0
  }

  It "moves a real file to .bak before linking" {
    Mock Get-Item { New-FakeItem -LinkType $null -Target $null } -ParameterFilter { $LiteralPath -eq 'C:/link/file.json' }
    New-SafeLink -Target "C:/target/file.json" -Link "C:/link/file.json"
    Should -Invoke Move-Item -ParameterFilter {
      $LiteralPath -eq 'C:/link/file.json' -and $Destination -eq 'C:/link/file.json.bak'
    } -Times 1 -Exactly
    Should -Invoke New-Item    -Times 1
    Should -Invoke Remove-Item -Times 0
    $global:SafeLinkDeleted | Should -Be 0
  }

  It "moves a real directory to .bak before linking a junction" {
    Mock Get-Item {
      $i = New-FakeItem -LinkType $null -Target $null
      $i.Attributes = [IO.FileAttributes]::Directory
      $i
    } -ParameterFilter { $LiteralPath -eq 'C:/link/dir' }
    New-SafeLink -Target "C:/target/dir" -Link "C:/link/dir" -Junction
    Should -Invoke Move-Item -ParameterFilter {
      $LiteralPath -eq 'C:/link/dir' -and $Destination -eq 'C:/link/dir.bak'
    } -Times 1 -Exactly
    Should -Invoke New-Item    -ParameterFilter { $ItemType -eq 'Junction' } -Times 1
    Should -Invoke Remove-Item -Times 0
  }

  It "throws and changes nothing when .bak already exists" {
    Mock Get-Item { New-FakeItem -LinkType $null -Target $null } -ParameterFilter { $LiteralPath -eq 'C:/link/file.json' }
    Mock Get-Item { New-FakeItem -LinkType $null -Target $null } -ParameterFilter { $LiteralPath -eq 'C:/link/file.json.bak' }
    { New-SafeLink -Target "C:/target/file.json" -Link "C:/link/file.json" } | Should -Throw "*already exists*"
    Should -Invoke Move-Item   -Times 0
    Should -Invoke New-Item    -Times 0
    Should -Invoke Remove-Item -Times 0
    $global:SafeLinkDeleted | Should -Be 0
  }

  It "restores the .bak and rethrows when link creation fails" {
    Mock Get-Item { New-FakeItem -LinkType $null -Target $null } -ParameterFilter { $LiteralPath -eq 'C:/link/file.json' }
    Mock New-Item { throw "privilege not held" }
    { New-SafeLink -Target "C:/target/file.json" -Link "C:/link/file.json" } | Should -Throw "privilege not held"
    Should -Invoke Move-Item -ParameterFilter {
      $LiteralPath -eq 'C:/link/file.json' -and $Destination -eq 'C:/link/file.json.bak'
    } -Times 1 -Exactly
    Should -Invoke Move-Item -ParameterFilter {
      $LiteralPath -eq 'C:/link/file.json.bak' -and $Destination -eq 'C:/link/file.json'
    } -Times 1 -Exactly
    Should -Invoke Remove-Item -Times 0
  }

  It "does not restore anything when link creation fails after only a link was removed" {
    Mock Get-Item { New-FakeItem -LinkType 'SymbolicLink' -Target "C:/old/file.json" }
    Mock New-Item { throw "privilege not held" }
    { New-SafeLink -Target "C:/new/file.json" -Link "C:/link/file.json" } | Should -Throw "privilege not held"
    Should -Invoke Move-Item   -Times 0
    Should -Invoke Remove-Item -Times 0
  }
}

Describe "Install-AiConfig" {
  BeforeEach {
    $global:LASTEXITCODE = 0
    Mock git          { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq '~/git-repos/personal/ai-config' }
    Mock git          { } -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq '~/git-repos/personal/ai-config' -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' }
    Mock Write-Output { }
    Mock Test-Path    { $false }
  }

  It "calls git clone when ai-config directory is absent" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*/ai-config' }
    Install-AiConfig
    Should -Invoke git -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq '~/git-repos/personal/ai-config' } -Times 1 -Exactly
    Should -Invoke git -ParameterFilter { $args -contains 'pull' } -Times 0 -Exactly
  }

  It "calls git pull when ai-config directory is present" {
    Mock Test-Path { $true } -ParameterFilter { $Path -like '*/ai-config' }
    Install-AiConfig
    Should -Invoke git -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq '~/git-repos/personal/ai-config' -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' } -Times 1 -Exactly
    Should -Invoke git -ParameterFilter { $args -contains 'clone' } -Times 0 -Exactly
  }

  It "throws when git clone fails" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*/ai-config' }
    Mock git { $global:LASTEXITCODE = 1 } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'clone' -and $args[1] -eq 'git@github.com:brujack/ai-config' -and $args[2] -eq '~/git-repos/personal/ai-config' }
    { Install-AiConfig } | Should -Throw
  }

  It "throws when git pull fails" {
    Mock Test-Path { $true } -ParameterFilter { $Path -like '*/ai-config' }
    Mock git { $global:LASTEXITCODE = 1 } -ParameterFilter { $args.Count -eq 5 -and $args[0] -eq '-C' -and $args[1] -eq '~/git-repos/personal/ai-config' -and $args[2] -eq 'pull' -and $args[3] -eq '--rebase' -and $args[4] -eq '--autostash' }
    { Install-AiConfig } | Should -Throw
  }
}

Describe "Set-ClaudeConfig" {
  BeforeEach {
    Mock New-SafeLink  { }
    Mock New-Item      { }
    Mock Test-Path     { $true }
    Mock Write-Output  { }
  }

  It "creates ~/.claude when it does not exist" {
    Mock Test-Path { $false } -ParameterFilter { $Path -like '*/.claude' }
    Set-ClaudeConfig
    Should -Invoke New-Item -ParameterFilter { $Path -like '*/.claude' } -Times 1
  }

  It "links settings.json as a symlink" {
    Set-ClaudeConfig
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/settings.json' -and $Junction -eq $false
    } -Times 1
  }

  It "links skills directory as a junction" {
    Set-ClaudeConfig
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/skills' -and $Junction -eq $true
    } -Times 1
  }

  It "links commands and standards directories as junctions" {
    Set-ClaudeConfig
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/commands' -and $Junction -eq $true
    } -Times 1
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/standards' -and $Junction -eq $true
    } -Times 1
  }
}

Describe "Set-CursorConfig" {
  BeforeAll {
    # Restored by the file-level AfterAll.
    $env:APPDATA = "C:/Users/Test/AppData/Roaming"
  }
  BeforeEach {
    Mock New-SafeLink  { }
    Mock New-Item      { }
    Mock Test-Path     { $true }
    Mock Write-Output  { }
  }

  It "creates ~/.cursor and AppData Cursor User dirs when absent" {
    Mock Test-Path { $false }
    Set-CursorConfig
    Should -Invoke New-Item -ParameterFilter { $Path -like '*/.cursor' }     -Times 1
    Should -Invoke New-Item -ParameterFilter { $Path -like '*/Cursor/User' } -Times 1
  }

  It "links plugins, rules, and skills-cursor as junctions into ~/.cursor" {
    Set-CursorConfig
    foreach ($dir in @('plugins', 'rules', 'skills-cursor')) {
      Should -Invoke New-SafeLink -ParameterFilter {
        $Link -like "*/$dir" -and $Junction -eq $true
      } -Times 1
    }
  }

  It "links settings.json as a symlink into Cursor User dir" {
    Set-CursorConfig
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/Cursor/User/settings.json' -and $Junction -eq $false
    } -Times 1
  }

  It "links keybindings.json as a symlink into Cursor User dir" {
    Set-CursorConfig
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/Cursor/User/keybindings.json' -and $Junction -eq $false
    } -Times 1
  }

  It "links snippets as a junction into Cursor User dir" {
    Set-CursorConfig
    Should -Invoke New-SafeLink -ParameterFilter {
      $Link -like '*/Cursor/User/snippets' -and $Junction -eq $true
    } -Times 1
  }
}

Describe "Set-NpmGlobalPackages" {
  BeforeEach {
    Mock npm           { } -ParameterFilter { $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq '-g' -and $args[2] -eq "firecrawl-cli@$FirecrawlCliVersion" }
    Mock Write-Output  { }
    Mock Write-Warning { }
  }

  It "installs firecrawl-cli pinned to `$FirecrawlCliVersion when node is available" {
    Mock Get-Command {
      [PSCustomObject]@{ Name = 'node' }
    } -ParameterFilter { $Name -eq 'node' }
    $FirecrawlCliVersion | Should -Match '^\d+\.\d+\.\d+$'
    Set-NpmGlobalPackages
    Should -Invoke npm -ParameterFilter {
      $args.Count -eq 3 -and $args[0] -eq 'install' -and $args[1] -eq '-g' -and $args[2] -eq "firecrawl-cli@$FirecrawlCliVersion"
    } -Times 1 -Exactly
    Should -Invoke npm -ParameterFilter { $args -contains 'firecrawl-cli' } -Times 0 -Exactly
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
