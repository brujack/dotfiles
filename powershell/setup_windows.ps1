<#
.SYNOPSIS

This will setup a new windows 10/11 instance and keep it up to date

.PARAMETER -setup
Whether to do an initial setup

.PARAMETER -update
Whether to update installed chocolatey, windows packages and powershell modules

#>

param(
  [Switch]$setup,
  [Switch]$update
)

# Copy of FIRECRAWL_CLI_VER in lib/constants.sh (this script cannot source it);
# tests/scripts/windows_npm_pins.bats fails if the two differ.
$FirecrawlCliVersion = '1.26.3'

# SHA256 of https://boxstarter.org/bootstrapper.ps1, verified by the operator
# 2026-11-26 (20190 bytes, Last-Modified 2026-11-20). The URL is unversioned, so
# any upstream change fails closed until this pin is refreshed by hand after
# reading the new file. The bootstrapper itself still pipes chocolatey.org/install.ps1
# to Invoke-Expression unverified; that is out of scope here.
$BoxstarterBootstrapperSha256 = '24bb07429d03f98657b33fa2bc53b146283b759ffb92f81d9ce65c3c90d6ac76'

# Single source of the home directory; tests set $script:DotfilesHomeOverride so no
# test resolves to the real profile.
function Get-DotfilesHome {
  if ($script:DotfilesHomeOverride) { $script:DotfilesHomeOverride } else { [Environment]::GetFolderPath('UserProfile') }
}

# Joins path segments one Join-Path at a time (Windows PowerShell 5.1 has no multi-segment
# form), so every separator is the platform's own and never a literal "/".
function Join-DotfilesPath {
  param(
    [string]$Base,
    [string[]]$Segment
  )
  $path = $Base
  foreach ($part in $Segment) { $path = Join-Path $path $part }
  $path
}

# Full path without a trailing separator, so "a/./b" and "a/b/" compare equal to "a/b".
# A root ("/" or "C:\") keeps its separator, and an empty path is returned unchanged so
# the caller's own failure (New-Item -Target '') still happens where it always did.
function ConvertTo-NormalisedPath {
  param([string]$Path)
  if ([string]::IsNullOrEmpty($Path)) { return $Path }
  $full = [IO.Path]::GetFullPath($Path)
  if ($full -eq [IO.Path]::GetPathRoot($full)) { return $full }
  $full.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
}

function New-SafeLink {
  param(
    [string]$Target,
    [string]$Link,
    [switch]$Junction
  )
  $backup = "$Link.bak"
  $madeBackup = $false
  $existing = Get-Item -LiteralPath $Link -Force -ErrorAction SilentlyContinue
  if ($null -ne $existing) {
    # Only a real symlink or junction is deleted. Any other reparse point (a OneDrive Files
    # On-Demand placeholder has LinkType $null) holds the user's data and takes the backup path.
    if ($existing.LinkType -in @('SymbolicLink', 'Junction')) {
      # A relative stored target resolves against the link's directory for the OS but against the
      # process cwd for GetFullPath, so it never counts as already linked; callers pass absolute targets.
      $storedTarget = @($existing.Target)[0]
      if ([IO.Path]::IsPathRooted($storedTarget) -and
          (ConvertTo-NormalisedPath $storedTarget) -eq (ConvertTo-NormalisedPath $Target)) {
        Write-Output "Already linked: $Link"
        return
      }
      # Delete() without recursion removes only the reparse point; Remove-Item -Recurse
      # can walk into a junction's target under Windows PowerShell 5.1 and delete its contents.
      $existing.Delete()
    } else {
      # Real file or directory: keep the user's data, never overwrite an earlier backup.
      if ($null -ne (Get-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue)) {
        throw "Cannot back up '$Link': '$backup' already exists; move it aside and re-run"
      }
      Move-Item -LiteralPath $Link -Destination $backup
      $madeBackup = $true
      Write-Output "Backed up: $Link -> $backup"
    }
  }
  try {
    if ($Junction) {
      $null = New-Item -ItemType Junction -Path $Link -Target $Target -ErrorAction Stop
    } else {
      $null = New-Item -ItemType SymbolicLink -Path $Link -Target $Target -ErrorAction Stop
    }
  } catch {
    if ($madeBackup) {
      Move-Item -LiteralPath $backup -Destination $Link
    }
    throw
  }
  Write-Output "Linked: $Link -> $Target"
}

function Install-AiConfig {
  $aiConfigDir = Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'ai-config'
  if (-Not (Test-Path -Path $aiConfigDir -PathType Container)) {
    Write-Output "Cloning ai-config..."
    git clone git@github.com:brujack/ai-config $aiConfigDir
    if ($LASTEXITCODE -ne 0) { throw "git clone failed with exit code $LASTEXITCODE" }
  } else {
    Write-Output "Updating ai-config..."
    git -C $aiConfigDir pull --rebase --autostash
    if ($LASTEXITCODE -ne 0) { throw "git pull failed with exit code $LASTEXITCODE" }
  }
}

function Set-ClaudeConfig {
  $aiClaude  = Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'ai-config', '.claude'
  $claudeDir = Join-Path (Get-DotfilesHome) '.claude'

  if (-Not (Test-Path -Path $claudeDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $claudeDir -Force
  }

  foreach ($file in @("settings.json", "CLAUDE.md")) {
    New-SafeLink -Target (Join-Path $aiClaude $file) -Link (Join-Path $claudeDir $file) -Junction:$false
  }

  foreach ($dir in @("skills", "commands", "standards")) {
    New-SafeLink -Target (Join-Path $aiClaude $dir) -Link (Join-Path $claudeDir $dir) -Junction
  }
}

function Set-CursorConfig {
  $aiCursor      = Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'ai-config', '.cursor'
  $cursorDir     = Join-Path (Get-DotfilesHome) '.cursor'
  $cursorUserDir = Join-DotfilesPath $env:APPDATA 'Cursor', 'User'

  if (-Not (Test-Path -Path $cursorDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $cursorDir -Force
  }
  if (-Not (Test-Path -Path $cursorUserDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $cursorUserDir -Force
  }

  foreach ($dir in @("plugins", "rules", "skills-cursor")) {
    New-SafeLink -Target (Join-Path $aiCursor $dir) -Link (Join-Path $cursorDir $dir) -Junction
  }

  foreach ($file in @("settings.json", "keybindings.json")) {
    New-SafeLink -Target (Join-DotfilesPath $aiCursor 'User', $file) -Link (Join-Path $cursorUserDir $file) -Junction:$false
  }

  New-SafeLink -Target (Join-DotfilesPath $aiCursor 'User', 'snippets') -Link (Join-Path $cursorUserDir 'snippets') -Junction
}

# Links the repo's profile.ps1 as CurrentUserAllHosts. pwsh also loads
# Microsoft.PowerShell_profile.ps1 (CurrentUserCurrentHost) after it: a link to the repo
# profile would load it twice, so that link goes (a reparse point, no data); any other item
# is renamed aside with a timestamp, never deleted.
function Set-PowerShellProfile {
  $docs = if ($script:DocumentsOverride) { $script:DocumentsOverride } else { [Environment]::GetFolderPath('MyDocuments') }
  $psDir = Join-Path $docs 'PowerShell'
  $repoProfile = Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'dotfiles', 'profile.ps1'

  if (-Not (Test-Path -Path $psDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $psDir -Force
  }

  New-SafeLink -Target $repoProfile -Link (Join-Path $psDir 'profile.ps1') -Junction:$false

  $currentHost = Join-Path $psDir 'Microsoft.PowerShell_profile.ps1'
  $existing = Get-Item -LiteralPath $currentHost -Force -ErrorAction SilentlyContinue
  if ($null -eq $existing) { return }
  $storedTarget = @($existing.Target)[0]
  if ($existing.LinkType -in @('SymbolicLink', 'Junction') -and $storedTarget -and
      [IO.Path]::IsPathRooted($storedTarget) -and
      (ConvertTo-NormalisedPath $storedTarget) -eq (ConvertTo-NormalisedPath $repoProfile)) {
    # Delete() removes only the link, never the repo profile it points at.
    $existing.Delete()
    Write-Output "Removed redundant profile link: $currentHost"
    return
  }
  $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
  $backup = "$currentHost.bak-$stamp"
  Move-Item -LiteralPath $currentHost -Destination $backup
  Write-Warning "Moved $currentHost to $backup so it no longer runs after profile.ps1"
}

function Set-NpmGlobalPackages {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Installs multiple npm global packages by design')]
  [CmdletBinding()]
  param()
  if (-Not (Get-Command node -ErrorAction SilentlyContinue)) {
    Write-Warning "node not found in PATH - skipping npm global package install"
    return
  }
  Write-Output "Installing npm global packages"
  npm install -g "firecrawl-cli@$FirecrawlCliVersion"
}

function Install-ChocolateyPackage {
  if (-Not (Get-Command "choco.exe" -ErrorAction SilentlyContinue)) {
    Set-ExecutionPolicy Bypass -Scope Process -Force
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
    $bootstrapperUrl = 'https://boxstarter.org/bootstrapper.ps1'
    # Hash and execute the same in-memory bytes: no file between check and use.
    $bootstrapperBytes = (New-Object System.Net.WebClient).DownloadData($bootstrapperUrl)
    $hasher = [Security.Cryptography.SHA256]::Create()
    try {
      $actualHash = [BitConverter]::ToString($hasher.ComputeHash($bootstrapperBytes)).Replace('-', '')
    } finally {
      $hasher.Dispose()
    }
    if ($actualHash -ne $BoxstarterBootstrapperSha256) {
      throw "Boxstarter bootstrapper SHA256 mismatch: expected $BoxstarterBootstrapperSha256, got $actualHash. Read the new bootstrapper, then refresh `$BoxstarterBootstrapperSha256 in setup_windows.ps1. Not executed."
    }
    $bootstrapperText = [Text.Encoding]::UTF8.GetString($bootstrapperBytes).TrimStart([char]0xFEFF)
    Invoke-Expression $bootstrapperText
    Get-Boxstarter -Force
  }

  $ChocoPackagesToBeInstalled = @(
    "1password",
    "adobereader",
    "ag",
    "atom",
    "awscli",
    "azure-cli",
    "bat",
    "bambustudio",
    "beyondcompare",
    "boxstarter",
    "claude",
    "claude-code",
    "crystaldiskmark",
    "cursoride",
    "dbeaver",
    "discord",
    "docker-desktop",
    "docker-compose",
    "dotnet",
    "evernote",
    "firefox",
    "fzf",
    "gcloudsdk",
    "geekbench",
    "gh",
    "git",
    "git-lfs",
    "golang",
    "googlechrome",
    "go-task",
    "iperf3",
    "k9s",
    "kubernetes-cli",
    "kubernetes-helm",
    "launchy",
    "lazydocker",
    "make",
    "microsoft-teams",
    "microsoft-windows-terminal",
    "mongosh",
    "mongodb-atlas",
    "neovim",
    "nodejs",
    "postman",
    "powertoys",
    "putty.install",
    "python3",
    "reflect-free",
    "ripgrep",
    "rust",
    "simplenote",
    "slack",
    "sourcetree",
    "spotify",
    "starship",
    "steam-client",
    "teamviewer",
    "terraform",
    "typora",
    "vlc",
    "vscode",
    "winscp",
    "zed",
    "zoom",
    "zoxide",
    "7zip"
  )

  foreach ($package in $ChocoPackagesToBeInstalled) {
    $result = choco list --local-only | Where-Object { ($_ -split ' ')[0].ToLower() -eq $package.ToLower() }
    if ($null -eq $result) {
      choco install $package -y
      Write-Output "Installed $package"
    }
    else {
      Write-Output "$package already installed"
    }
  }

}

function Get-UpdateSearcher  { New-Object -ComObject Microsoft.Update.Searcher  }
function Get-UpdateSession   { New-Object -ComObject Microsoft.Update.Session    }
function Get-UpdateInstaller { New-Object -ComObject Microsoft.Update.Installer  }

function Install-WindowsUpdate {
  $Criteria = "IsInstalled=0"

  $Searcher = Get-UpdateSearcher
  $SearchResult = $Searcher.Search($Criteria).Updates

  $Session = Get-UpdateSession
  $Downloader = $Session.CreateUpdateDownloader()
  $Downloader.Updates = $SearchResult
  if ($SearchResult) {
    $Downloader.Download()
  }

  $Installer = Get-UpdateInstaller
  $Installer.Updates = $SearchResult
  $Result = $null
  if ($SearchResult) {
    $Result = $Installer.Install()
  }

  If ($Result.rebootRequired) { shutdown.exe /t 0 /r }
}

function Enable-RequiredWindowsOptionalFeature {
  # enable hyper-v and sandbox containers
  $RequiredWindowsOptionalFeatures = @(
    "Microsoft-Hyper-V"
    "Containers-DisposableClientVM"
  )
  $RequiredWindowsOptionalFeaturesResults = foreach ($feature in $RequiredWindowsOptionalFeatures) {Get-WindowsOptionalFeature -Online -FeatureName $feature | Where-Object {$_.State -eq "Disabled"}}

  if ($RequiredWindowsOptionalFeaturesResults) {
    foreach ($feature in $RequiredWindowsOptionalFeaturesResults) {
      Enable-WindowsOptionalFeature -Online -FeatureName $feature.FeatureName
      Write-Output "Enabled feature $($feature.FeatureName)"
    }
  }
}

function Set-WindowsOption {
  Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name "fDenyTSConnections" -value 0
  Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False
  Set-WindowsExplorerOptions -EnableShowHiddenFilesFoldersDrives -EnableShowProtectedOSFiles -EnableShowFileExtensions -EnableShowFullPathInTitleBar
}

function Install-WSL {
  # wsl.exe writes UTF-16LE unless WSL_UTF8=1, which PowerShell reads as text
  # with a NUL after every character, so the match below would never succeed.
  # Stripping NULs covers an older wsl.exe that ignores WSL_UTF8.
  $hadWslUtf8 = Test-Path -LiteralPath 'Env:WSL_UTF8'
  $oldWslUtf8 = $env:WSL_UTF8
  $env:WSL_UTF8 = '1'
  try {
    $WSLStatus = (wsl --status | Out-String) -replace "`0", ''
  }
  finally {
    if ($hadWslUtf8) {
      $env:WSL_UTF8 = $oldWslUtf8
    }
    else {
      Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    }
  }
  if ($WSLStatus -notmatch 'Default Version: 2') {
    wsl --install
  }
}

function New-DirectoryStructure {
  $Dirs = @((Join-Path (Get-DotfilesHome) '.config'), (Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal'))
  foreach ($dir in $Dirs) {
    if (-Not (Test-Path -Path $dir -PathType Container)) {
      try {
        $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
        Write-Output "The directory [$dir] has been created."
      }
      catch {
        throw $_.Exception.Message
      }
    }
  }
}

function Copy-GitConfig {
  $GitConfigSource = Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'dotfiles', '.gitconfig_windows'
  $GitConfigDest = Join-Path (Get-DotfilesHome) '.gitconfig'
  if (Test-Path -Path $GitConfigSource -PathType Leaf) {
    try {
      $null = Remove-Item -LiteralPath $GitConfigDest -Force -ErrorAction SilentlyContinue
      $null = Copy-Item -Path $GitConfigSource -Destination $GitConfigDest -ErrorAction Stop
      Write-Output "copied $GitConfigDest"
    }
    catch {
      throw $_.Exception.Message
    }
  }
}

function Invoke-DotfilesSetup {
  Set-WindowsOption
  Install-ChocolateyPackage
  Enable-RequiredWindowsOptionalFeature
  Install-WSL
  Set-ExecutionPolicy Unrestricted -Scope CurrentUser
  New-DirectoryStructure
  Copy-GitConfig
  Install-AiConfig
  Set-ClaudeConfig
  Set-CursorConfig
  Set-PowerShellProfile
  Set-NpmGlobalPackages
}

# The updater sits at the repo root, one above this directory; a function so a test checks
# the path without running the script.
function Get-UpdateModulesScriptPath {
  Join-DotfilesPath $PSScriptRoot '..', 'update_powershell_modules.ps1'
}

# Wrapper so tests mock the call.
function Update-PowerShellModule {
  & (Get-UpdateModulesScriptPath)
}

function Invoke-DotfilesUpdate {
  Write-Output "Updating chocolatey packages"
  choco upgrade all -y

  try {
    Write-Output "Updating powershell modules"
    Update-PowerShellModule
  }
  catch {
    throw $_.Exception.Message
  }

  Install-AiConfig
  # The profile is a convenience: a failure (no symlink right, locked file) must not stop npm
  # and Windows Update, unlike -setup where it fails hard.
  try { Set-PowerShellProfile }
  catch { Write-Warning "PowerShell profile not linked: $($_.Exception.Message)" }
  Set-NpmGlobalPackages

  Write-Output "Installing Windows Updates"
  Install-WindowsUpdate
}

if ($IsWindows) {
  if ($setup.IsPresent)  { Invoke-DotfilesSetup }
  if ($update.IsPresent) { Invoke-DotfilesUpdate }
}
