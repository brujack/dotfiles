<#
.SYNOPSIS

This will setup a new windows 10/11 instance and keep it up to date

.PARAMETER -setup
Whether to do an initial setup

.PARAMETER -update
Whether to update installed chocolatey, windows packages and powershell modules

.PARAMETER -Enforce
With -setup only: apply the machine settings even when the marker shows they were applied before.

.PARAMETER -Reboot
With -update only: restart immediately when Windows Update needs it; otherwise the restart is reported at the end.

#>

param(
  [Switch]$setup,
  [Switch]$update,
  [Switch]$Enforce,
  [Switch]$Reboot
)

# Copy of FIRECRAWL_CLI_VER in lib/constants.sh (this script cannot source it);
# tests/scripts/windows_npm_pins.bats fails if the two differ.
$FirecrawlCliVersion = '1.26.3'

# Win32-OpenSSH MSI for cruncher's sshd. The version, URL and sha256 describe one release asset
# and are bumped together; the sha256 is verified before msiexec runs.
$OpenSshMsiVersion = '10.4.0.0'
$OpenSshMsiUrl = 'https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi'
$OpenSshMsiSha256 = '788d8643464a01eb63640a2fd746f9ed23d106b5a901a35f88dc8cd40e446ac9'
# major.minor of the pinned MSI: a host at or above it is current, so a pin bump upgrades older hosts.
$OpenSshTargetVersion = [version]($OpenSshMsiVersion -replace '^(\d+\.\d+).*$', '$1')
# Floor for the post-install check: below this the PQ key exchange the config relies on is absent.
$OpenSshMinVersion = [version]'9.0'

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

# The ai-config and dotfiles checkouts, the one place their location under the home is spelled.
function Get-AiConfigPath {
  Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'ai-config'
}

function Get-DotfilesRepoPath {
  Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', 'dotfiles'
}

# True only for a real symlink or junction whose first stored target is rooted and equals $Target.
# A relative stored target resolves against the link's directory for the OS but against the
# process cwd for GetFullPath, so it never counts as linked; callers pass absolute targets.
# Any other reparse point (a OneDrive Files On-Demand placeholder has LinkType $null) is not a link.
function Test-IsLinkTo {
  param(
    [IO.FileSystemInfo]$Item,
    [string]$Target
  )
  if ($Item.LinkType -notin @('SymbolicLink', 'Junction')) { return $false }
  $storedTarget = @($Item.Target)[0]
  [bool]($storedTarget -and
    [IO.Path]::IsPathRooted($storedTarget) -and
    (ConvertTo-NormalisedPath $storedTarget) -eq (ConvertTo-NormalisedPath $Target))
}

function New-SafeLink {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run with no dry-run mode; deletes only a symlink or junction (a reparse point holding no data) and moves any other item to <link>.bak, never overwriting an earlier backup')]
  param(
    [string]$Target,
    [string]$Link,
    [switch]$Junction
  )
  $backup = "$Link.bak"
  $madeBackup = $false
  $existing = Get-Item -LiteralPath $Link -Force -ErrorAction SilentlyContinue
  if ($null -ne $existing) {
    # Only a real symlink or junction is deleted. Any other item (a real file or directory, or a
    # reparse point that is not a symlink or junction) holds the user's data and takes the backup path.
    if ($existing.LinkType -in @('SymbolicLink', 'Junction')) {
      if (Test-IsLinkTo -Item $existing -Target $Target) {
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
  $aiConfigDir = Get-AiConfigPath
  if (-Not (Test-Path -Path $aiConfigDir -PathType Container)) {
    Write-Output "Cloning ai-config..."
    git clone git@github.com:brujack/ai-config $aiConfigDir
    if ($LASTEXITCODE -ne 0) { throw "git clone failed with exit code ${LASTEXITCODE}: register %USERPROFILE%\.ssh\github_rsa.pub on GitHub (see Initialize-SshUserKey), then re-run" }
  } else {
    Write-Output "Updating ai-config..."
    git -C $aiConfigDir pull --rebase --autostash
    if ($LASTEXITCODE -ne 0) { throw "git pull failed with exit code $LASTEXITCODE" }
  }
}

function Assert-AiConfigPresent {
  $aiConfigDir = Get-AiConfigPath
  if (-Not (Test-Path -LiteralPath $aiConfigDir -PathType Container)) {
    throw "ai-config missing at $aiConfigDir"
  }
}

function Set-ClaudeConfig {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it creates missing directories and links into the home directory through New-SafeLink')]
  param()
  Assert-AiConfigPresent
  $aiClaude  = (Join-Path (Get-AiConfigPath) '.claude')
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
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it creates missing directories and links into the home and Cursor user directories through New-SafeLink')]
  param()
  Assert-AiConfigPresent
  $aiCursor      = (Join-Path (Get-AiConfigPath) '.cursor')
  $cursorDir     = Join-Path (Get-DotfilesHome) '.cursor'
  $cursorUserDir = Join-DotfilesPath $env:APPDATA 'Cursor', 'User'

  if (-Not (Test-Path -Path $cursorDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $cursorDir -Force
  }
  if (-Not (Test-Path -Path $cursorUserDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $cursorUserDir -Force
  }

  # Not plugins: ai-config tracks none, and Cursor creates ~/.cursor/plugins as its own cache.
  foreach ($dir in @("rules", "skills-cursor")) {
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
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; deletes only links (no data) and moves any other conflicting item to a backup')]
  param()
  $docs = if ($script:DocumentsOverride) { $script:DocumentsOverride } else { [Environment]::GetFolderPath('MyDocuments') }
  $psDir = Join-Path $docs 'PowerShell'
  $repoProfile = (Join-Path (Get-DotfilesRepoPath) 'profile.ps1')

  if (-Not (Test-Path -Path $psDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Path $psDir -Force
  }

  New-SafeLink -Target $repoProfile -Link (Join-Path $psDir 'profile.ps1') -Junction:$false

  $currentHost = Join-Path $psDir 'Microsoft.PowerShell_profile.ps1'
  $existing = Get-Item -LiteralPath $currentHost -Force -ErrorAction SilentlyContinue
  if ($null -eq $existing) { return }
  if (Test-IsLinkTo -Item $existing -Target $repoProfile) {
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
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it only installs one pinned npm global')]
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Named for the npm globals it manages, a list that can grow')]
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPositionalParameters', '', Justification = 'On Windows npm resolves to npm.ps1, so the analyzer reads npm subcommands and flags as positional PowerShell parameters; they are npm arguments')]
  [CmdletBinding()]
  param()
  if (-Not (Get-Command node -ErrorAction SilentlyContinue)) {
    Write-Warning "node not found in PATH - skipping npm global package install"
    return
  }
  # npm ls exits 1 when the package is absent, so only the parsed version decides.
  $global:LASTEXITCODE = 0
  $listing = npm ls -g --depth=0 --json firecrawl-cli
  $installed = $null
  try { $installed = ($listing | Out-String | ConvertFrom-Json -ErrorAction Stop).dependencies.'firecrawl-cli'.version } catch { $installed = $null }
  if ($installed -eq $FirecrawlCliVersion) {
    Write-Output "firecrawl-cli $FirecrawlCliVersion already installed"
    return
  }
  Write-Output "Installing npm global packages"
  $global:LASTEXITCODE = 0
  npm install -g "firecrawl-cli@$FirecrawlCliVersion"
  if ($LASTEXITCODE -ne 0) { throw "npm install failed with exit code $LASTEXITCODE" }
}

# Tests set $script:OpenSshInstallDirOverride so nothing reaches the real Program Files.
function Get-OpenSshInstallDir {
  if ($script:OpenSshInstallDirOverride) { $script:OpenSshInstallDirOverride } else { Join-Path $env:ProgramFiles 'OpenSSH' }
}

# Runs a native binary by absolute path and returns {Output, ExitCode}; shared by the OpenSSH and ssh-keygen wrappers.
function Invoke-NativeTool {
  param(
    [Parameter(Mandatory)][string]$Path,
    [string[]]$ArgumentList = @()
  )
  # sshd -V prints its version on stderr and older builds exit non-zero doing so; neither may throw.
  $PSNativeCommandUseErrorActionPreference = $false
  # `-N ''` must reach ssh-keygen as an empty argv entry; the Legacy mode a caller may have set drops it.
  $PSNativeCommandArgumentPassing = 'Standard'
  $global:LASTEXITCODE = 0
  $output = & $Path @ArgumentList 2>&1
  $code = $LASTEXITCODE
  [pscustomobject]@{ Output = (@($output | ForEach-Object { [string]$_ }) -join "`n"); ExitCode = $code }
}
# Thin wrapper so Pester can mock the OpenSSH binaries (it cannot mock an Application).
function Invoke-OpenSshTool {
  param(
    [Parameter(Mandatory)][string]$Tool,
    [string[]]$ArgumentList = @()
  )
  Invoke-NativeTool -Path (Join-Path (Get-OpenSshInstallDir) $Tool) -ArgumentList $ArgumentList
}
# major.minor of the installed Win32-OpenSSH sshd, or $null when it is absent or unreadable.
function Get-OpenSshServerVersion {
  if (-Not (Test-Path -LiteralPath (Join-Path (Get-OpenSshInstallDir) 'sshd.exe'))) { return $null }
  $result = Invoke-OpenSshTool -Tool 'sshd.exe' -ArgumentList @('-V')
  if ($result.Output -match 'OpenSSH_for_Windows_(\d+)\.(\d+)') { return [version]"$($Matches[1]).$($Matches[2])" }
  $null
}

# Thin wrapper so Pester can mock the installer. 3010 means installed, reboot pending.
function Invoke-Msiexec {
  param([Parameter(Mandatory)][string]$Path)
  $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList '/i', "`"$Path`"", '/qn', '/norestart' -Wait -PassThru
  $code = [int]$process.ExitCode
  if ($code -eq 3010) { $script:RebootRequired = $true }
  elseif ($code -ne 0) { throw "msiexec /i '$Path' failed: exit $code" }
  $code
}

function Install-OpenSshServer {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode')]
  [CmdletBinding()]
  param()
  $current = Get-OpenSshServerVersion
  if ($null -ne $current -and $current -ge $OpenSshTargetVersion) {
    Write-Output "OpenSSH server $current already installed"
    # Advisory only: an already-current host must not fail because choco is absent or errors.
    try {
      if ((Get-ChocoInstalledName) -contains 'openssh') {
        Write-Warning "Chocolatey package 'openssh' is still installed alongside sshd $current; its uninstall script has not been checked against the MSI's sshd service, so it is left installed"
      }
    }
    catch {
      Write-Warning "could not check Chocolatey for openssh: $($_.Exception.Message)"
    }
    return
  }
  $dir = if ($script:OpenSshDownloadDirOverride) { $script:OpenSshDownloadDirOverride } else { [IO.Path]::GetTempPath() }
  $msi = Join-Path $dir "OpenSSH-Win64-v$OpenSshMsiVersion.msi"
  try {
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $OpenSshMsiUrl -OutFile $msi
    $actual = (Get-FileHash -LiteralPath $msi -Algorithm SHA256).Hash
    if ($actual -ne $OpenSshMsiSha256) {
      throw "OpenSSH MSI sha256 mismatch for ${msi} from ${OpenSshMsiUrl}: expected $OpenSshMsiSha256, got $actual"
    }
    # Only now remove Chocolatey's openssh (8.0.0.1 on cruncher; it registers sshd only when installed
    # with /SSHServerFeature): a failed download or bad hash must not leave the host with no sshd.
    if ((Get-ChocoInstalledName) -contains 'openssh') {
      $global:LASTEXITCODE = 0
      choco uninstall openssh -y
      if ($LASTEXITCODE -ne 0) { throw "choco uninstall openssh failed: exit $LASTEXITCODE" }
    }
    $null = Invoke-Msiexec -Path $msi
  }
  finally {
    Remove-Item -LiteralPath $msi -Force -ErrorAction SilentlyContinue
  }
  $installed = Get-OpenSshServerVersion
  $installDir = Get-OpenSshInstallDir
  if ($null -eq $installed) {
    throw "sshd.exe not found or its version unreadable in $installDir after install"
  }
  if ($installed -lt $OpenSshMinVersion) {
    throw "sshd $installed in $installDir is below $OpenSshMinVersion"
  }
}

# Tests set $script:OpenSshDataDirOverride so nothing reaches the real ProgramData.
function Get-OpenSshDataDir {
  if ($script:OpenSshDataDirOverride) { $script:OpenSshDataDirOverride } else { Join-Path $env:ProgramData 'ssh' }
}

# Bits of an RSA public key from `ssh-keygen -lf` (first field of its output); 0 when the file is
# absent, ssh-keygen fails or the output does not start with a number.
function Get-OpenSshRsaBits {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Bits is the unit of key size, not a count of objects')]
  param([Parameter(Mandatory)][string]$Path)
  if (-Not (Test-Path -LiteralPath $Path)) { return 0 }
  $result = Invoke-OpenSshTool -Tool 'ssh-keygen.exe' -ArgumentList @('-lf', $Path)
  if ($result.ExitCode -eq 0 -and $result.Output -match '^\s*(\d+)\s') { return [int]$Matches[1] }
  0
}

# The data directory is created by the MSI; a missing one means the install did not happen, and
# creating it here would hide that.
function Confirm-OpenSshDataDir {
  $dir = Get-OpenSshDataDir
  if (-Not (Test-Path -LiteralPath $dir)) { throw "OpenSSH data dir $dir missing: install the OpenSSH MSI first" }
}

# Undoes New-OpenSshHostKey from its record: removes the new pair and moves the .bak-<UTC> pair
# back. Every step is attempted; the failures are returned as strings, none thrown.
function Undo-OpenSshHostKey {
  param([Parameter(Mandatory)]$Record)
  $failures = [System.Collections.Generic.List[string]]::new()
  foreach ($path in @($Record.Key, "$($Record.Key).pub")) {
    try {
      if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction Stop }
    }
    catch { $failures.Add("could not remove ${path}: $($_.Exception.Message)") }
  }
  foreach ($moved in $Record.Backups) {
    try { Move-Item -LiteralPath $moved.Backup -Destination $moved.Path -ErrorAction Stop }
    catch { $failures.Add("could not restore $($moved.Path) from $($moved.Backup): $($_.Exception.Message)") }
  }
  , $failures.ToArray()
}

# Ensures ssh_host_rsa_key is RSA-4096. A smaller or missing key is moved to .bak-<UTC> and
# regenerated. Returns $null when the key was already good, else a record of what was moved so a
# later failure can undo it (Undo-OpenSshHostKey). If ssh-keygen fails the backups are put back.
function New-OpenSshHostKey {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; the replaced key is kept as a .bak-<UTC> copy')]
  [CmdletBinding()]
  param()
  Confirm-OpenSshDataDir
  $key = Join-Path (Get-OpenSshDataDir) 'ssh_host_rsa_key'
  if ((Get-OpenSshRsaBits -Path "$key.pub") -ge 4096 -and (Test-Path -LiteralPath $key)) { return $null }
  $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
  $backups = [System.Collections.Generic.List[object]]::new()
  $record = [pscustomobject]@{ Key = $key; Backups = $backups }
  try {
    foreach ($path in @($key, "$key.pub")) {
      if (Test-Path -LiteralPath $path) {
        Move-Item -LiteralPath $path -Destination "$path.bak-$stamp" -ErrorAction Stop
        $backups.Add([pscustomobject]@{ Path = $path; Backup = "$path.bak-$stamp" })
      }
    }
  }
  catch {
    $original = $_
    $failures = @(Undo-OpenSshHostKey -Record $record)[0]
    if ($failures.Count -gt 0) { throw "$($original.Exception.Message); rollback also failed: $($failures -join '; ')" }
    throw $original
  }
  $result = Invoke-OpenSshTool -Tool 'ssh-keygen.exe' -ArgumentList @('-q', '-t', 'rsa', '-b', '4096', '-N', '', '-f', $key)
  if ($result.ExitCode -ne 0) {
    $failures = @(Undo-OpenSshHostKey -Record $record)[0]
    $message = "ssh-keygen failed generating ${key}: exit $($result.ExitCode): $($result.Output)"
    if ($failures.Count -gt 0) { $message = "$message; rollback also failed: $($failures -join '; ')" }
    throw $message
  }
  $record
}

# The machine name used in key comments, gh titles and registry files: the computer name in lower
# case plus -win, so cruncher's Windows side never collides with WSL's own `cruncher` registry
# entries. Tests set $script:ComputerNameOverride (the seam Test-IsCruncher uses).
function Get-SshUserKeyName {
  $name = if ($script:ComputerNameOverride) { $script:ComputerNameOverride } else { $env:COMPUTERNAME }
  "$($name.ToLowerInvariant())-win"
}
# The cipher name of an openssh-key-v1 private key file, read in PowerShell with no native call, so
# an encrypted key (aes256-ctr) is caught independently of how an argument reached ssh-keygen.
function Get-SshKeyFileCipher {
  param([Parameter(Mandatory)][string]$Path)
  $notOpenSsh = "$Path is not an openssh-key-v1 key"
  $lines = @(Get-Content -LiteralPath $Path)
  $begin = [array]::IndexOf($lines, ('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'))
  $end = [array]::IndexOf($lines, ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
  if ($begin -lt 0 -or $end -le $begin) { throw $notOpenSsh }
  try {
    $bytes = [Convert]::FromBase64String((@($lines[($begin + 1)..($end - 1)]) -join '').Trim())
  } catch [System.FormatException] {
    throw $notOpenSsh
  }
  $magic = [Text.Encoding]::ASCII.GetBytes("openssh-key-v1`0")
  for ($i = 0; $i -lt $magic.Length; $i++) {
    if ($bytes[$i] -ne $magic[$i]) { throw $notOpenSsh }
  }
  # A body shorter than the length field reads missing bytes as $null (0), so the bounds check below refuses it.
  $offset = $magic.Length
  $length = ([int]$bytes[$offset] -shl 24) -bor ([int]$bytes[$offset + 1] -shl 16) -bor ([int]$bytes[$offset + 2] -shl 8) -bor [int]$bytes[$offset + 3]
  if ($length -lt 0 -or $offset + 4 + $length -gt $bytes.Length) { throw $notOpenSsh }
  [Text.Encoding]::ASCII.GetString($bytes, $offset + 4, $length)
}
# Git's bundled ssh-keygen, called by absolute path (Git is the one prerequisite on every Windows
# box). Tests set $script:SshKeygenPathOverride so nothing reaches the real Program Files.
function Get-SshKeygenPath {
  if ($script:SshKeygenPathOverride) { $script:SshKeygenPathOverride } else { Join-Path $env:ProgramFiles 'Git\usr\bin\ssh-keygen.exe' }
}
# Thin wrapper so Pester can mock ssh-keygen (it cannot mock an Application).
function Invoke-SshKeygen {
  param([string[]]$ArgumentList = @())
  Invoke-NativeTool -Path (Get-SshKeygenPath) -ArgumentList $ArgumentList
}
# Thin wrapper so Pester can mock the GitHub CLI; $null when gh does not resolve, so a caller can
# tell "gh is not installed" from "gh failed".
function Invoke-Gh {
  param([string[]]$ArgumentList = @())
  $gh = Get-Command gh -CommandType Application -ErrorAction SilentlyContinue
  if (-Not $gh) { return $null }
  Invoke-NativeTool -Path @($gh)[0].Source -ArgumentList $ArgumentList
}
# The command, run from the root of the WSL dotfiles checkout, that registers a purpose's public key.
# WSL resolves the drive and any space in the profile name; install -m 644 because drvfs files read
# as 0777 and cp would give git mode 100755 where every registry file is 100644.
function Get-SshUserKeyInstallLine {
  param(
    [Parameter(Mandatory)][string]$Purpose,
    [Parameter(Mandatory)][string]$Name
  )
  # Single quotes in the profile path are closed, escaped and reopened so the printed line stays one shell word.
  $profilePath = (Get-DotfilesHome) -replace "'", "'\''"
  "install -m 644 `"`$(wslpath -u '$profilePath')/.ssh/${Purpose}_rsa.pub`" keys/ssh/$Name.$Purpose.pub"
}
# R5's refusal, also the R22 text for a registry file that does not hold this key.
function Get-SshUserKeyRotationMessage {
  param(
    [Parameter(Mandatory)][string]$Purpose,
    [Parameter(Mandatory)][string]$Name
  )
  $registered = "keys/ssh/$Name.$Purpose.pub"
  $githubStep = if ($Purpose -eq 'github') { ' delete the old key at https://github.com/settings/keys,' } else { '' }
  "$registered already exists; not generating; to rotate: git rm and commit $registered from a Linux or WSL checkout, git pull this checkout,$githubStep then re-run"
}
# The first two fields (type and base64 body) of the first line of a .pub, comment ignored; $null when absent.
function Get-SshPublicKeyIdentity {
  param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
  $fields = @(($Text.Trim() -split '\s+') | Where-Object { $_ })
  if ($fields.Count -lt 2) { return $null }
  "$($fields[0]) $($fields[1])"
}
# Runs the per-purpose rules (spec "Per purpose") for one of github or fleet and never throws: the
# result's Error carries the failure so the other purpose still runs. Never overwrites, rewrites or
# deletes a key or .pub, and never writes under $Registry (R4, R7).
function Invoke-SshUserKeyPurpose {
  param(
    [Parameter(Mandatory)][ValidateSet('github', 'fleet')][string]$Purpose,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$SshDir,
    [Parameter(Mandatory)][string]$Registry
  )
  $result = [pscustomobject]@{ Purpose = $Purpose; Ok = $false; Generated = $false; Error = $null; PubLine = $null }
  $key = Join-Path $SshDir "${Purpose}_rsa"
  $pub = "$key.pub"
  $registered = Join-Path $Registry "$Name.$Purpose.pub"
  try {
    $generated = $false
    if (-Not (Test-Path -LiteralPath $key)) {
      if (Test-Path -LiteralPath $registered) { throw (Get-SshUserKeyRotationMessage -Purpose $Purpose -Name $Name) }
      if (Test-Path -LiteralPath $pub) { throw "$pub exists without its private key; move it aside, then re-run" }
      $comment = "bruce@$Name $Purpose $(Get-Date -Format 'yyyy-MM-dd')"
      $made = Invoke-SshKeygen -ArgumentList @('-q', '-t', 'rsa', '-b', '4096', '-N', '', '-f', $key, '-C', $comment)
      if ($made.ExitCode -ne 0) { throw "ssh-keygen could not generate ${key}: $($made.Output)" }
      $generated = $true
    }
    $cipher = Get-SshKeyFileCipher -Path $key
    if ($cipher -ne 'none') {
      throw "$key is encrypted (cipher $cipher); delete it and its .pub by hand, rotate keys/ssh/$Name.$Purpose.pub, then re-run"
    }
    $mismatch = "$pub is missing or does not match its private key; rewrite it with ssh-keygen -y -f $key, then re-run"
    $derived = Invoke-SshKeygen -ArgumentList @('-y', '-P', '', '-f', $key)
    if ($derived.ExitCode -ne 0) { throw $mismatch }
    # ssh-keygen may print a warning on stderr before the key; take the first line that is a public key.
    $keyLine = @($derived.Output -split "`n" | Where-Object { $_ -match '^(ssh-|ecdsa-|sk-)' })
    $derivedId = if ($keyLine.Count -gt 0) { Get-SshPublicKeyIdentity -Text $keyLine[0] } else { $null }
    $pubLine = if (Test-Path -LiteralPath $pub) { [string](@(Get-Content -LiteralPath $pub -TotalCount 1)[0]) } else { '' }
    if ($null -eq $derivedId -or $derivedId -ne (Get-SshPublicKeyIdentity -Text $pubLine)) { throw $mismatch }
    $registeredExists = Test-Path -LiteralPath $registered
    if ($registeredExists) {
      $registeredLine = [string](@(Get-Content -LiteralPath $registered -TotalCount 1)[0])
      if ($derivedId -ne (Get-SshPublicKeyIdentity -Text $registeredLine)) {
        throw (Get-SshUserKeyRotationMessage -Purpose $Purpose -Name $Name)
      }
    }
    $result.Generated = $generated
    $result.PubLine = $pubLine.Trim()
    $result.Ok = $true
    if (-Not $registeredExists) {
      Write-Information $result.PubLine -InformationAction Continue
      Write-Information (Get-SshUserKeyInstallLine -Purpose $Purpose -Name $Name) -InformationAction Continue
    }
  } catch {
    $result.Error = $_.Exception.Message
  }
  $result
}
# The tracked keys/ssh registry directory; tests set $script:SshKeysRegistryOverride.
function Get-SshKeysRegistryPath {
  if ($script:SshKeysRegistryOverride) { $script:SshKeysRegistryOverride } else { Join-DotfilesPath (Get-DotfilesRepoPath) 'keys', 'ssh' }
}
# The current user's SID; tests set $script:CurrentUserSidOverride (Linux pwsh has no WindowsIdentity).
function Get-CurrentUserSid {
  if ($script:CurrentUserSidOverride) { $script:CurrentUserSidOverride } else { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
}
# Copies a tracked .ssh file into the user's .ssh; -IfDifferent also replaces a destination whose bytes differ.
function Copy-SshTrackedFile {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Operator-run provisioning step with no dry-run mode; writes only a missing or byte-different copy of a tracked file under the user .ssh')]
  param(
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$SshDir,
    [switch]$IfDifferent
  )
  $source = Join-DotfilesPath (Get-DotfilesRepoPath) '.ssh', $Name
  $destination = Join-Path $SshDir $Name
  if (-Not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "tracked .ssh/$Name not found at $source" }
  $exists = Test-Path -LiteralPath $destination
  if ($exists -and -Not $IfDifferent) { return }
  # Base64 of the bytes compares them exactly (and tolerates an empty file, which Compare-Object rejects).
  if ($exists -and [Convert]::ToBase64String([IO.File]::ReadAllBytes($source)) -eq [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination))) { return }
  Copy-Item -LiteralPath $source -Destination $destination -Force
}
# Registers a public key on GitHub through gh unless an authentication key with the same base64 body is
# already listed (R13); returns the failure text, or $null. A gh that is absent or cannot list is never a
# failure: only the run that generated the key prints the hint (R14), so it does not repeat forever.
function Register-GitHubSshKey {
  param(
    [Parameter(Mandatory)][string]$PubPath,
    [Parameter(Mandatory)][string]$Name,
    [switch]$Generated
  )
  # A gh that throws on list is treated like one that is absent or fails: the key is simply not registered here (R14).
  try {
    $listed = Invoke-Gh -ArgumentList @('ssh-key', 'list')
  } catch {
    $listed = $null
  }
  if ($null -eq $listed -or $listed.ExitCode -ne 0) {
    if ($Generated) {
      Write-Information 'gh auth login -s admin:public_key' -InformationAction Continue
      Write-Information "then re-run, or add $PubPath at https://github.com/settings/ssh/new" -InformationAction Continue
    }
    return $null
  }
  $identity = Get-SshPublicKeyIdentity -Text ([string](@(Get-Content -LiteralPath $PubPath -TotalCount 1)[0]))
  $body = if ($identity) { ($identity -split ' ')[1] } else { $null }
  # Rows are tab-separated: title, key (type and body), added, id, type; only an authentication key counts.
  $present = $false
  foreach ($row in ($listed.Output -split "`n")) {
    $fields = @($row.TrimEnd("`r") -split "`t")
    if ($fields.Count -ge 5 -and $fields[4].Trim() -eq 'authentication' -and @($fields[1].Trim() -split '\s+')[1] -eq $body) { $present = $true }
  }
  if ($present) { return $null }
  $added = Invoke-Gh -ArgumentList @('ssh-key', 'add', $PubPath, '--title', "$Name $(Get-Date -Format 'yyyy-MM-dd')")
  if ($null -eq $added -or $added.ExitCode -ne 0) {
    $detail = if ($null -eq $added) { 'gh is not available' } else { $added.Output }
    return "gh ssh-key add $PubPath failed: $detail"
  }
  $null
}
# R12: the owner and every allow-rule SID of a key must be the current user, SYSTEM or Administrators,
# or Windows' own ssh refuses it; deny rules are ignored. Returns the failure text, or $null. The repair
# changes the ACL only, never the key (R4).
function Test-SshUserKeyAcl {
  param([Parameter(Mandatory)][string]$KeyPath)
  try {
    $summary = Get-OpenSshAclSummary -Path $KeyPath
  } catch {
    return "$KeyPath ACL could not be read: $($_.Exception.Message)"
  }
  $permitted = @((Get-CurrentUserSid), 'S-1-5-18', 'S-1-5-32-544')
  $ownerOffends = $summary.Owner -and $summary.Owner -notin $permitted
  $allowOffenders = @(@($summary.AllowSid) | Where-Object { $_ -and $_ -notin $permitted } | Select-Object -Unique)
  if (-Not $ownerOffends -and $allowOffenders.Count -eq 0) { return $null }
  $user = [Environment]::UserName
  $offending = @(if ($ownerOffends) { $summary.Owner }) + $allowOffenders | Select-Object -Unique
  $repairs = @(if ($ownerOffends) { "icacls $KeyPath /setowner `"$user`"" })
  $repairs += "icacls $KeyPath /inheritance:r /grant:r `"${user}:F`""
  foreach ($sid in $allowOffenders) { $repairs += "icacls $KeyPath /remove:g *$sid" }
  "$KeyPath is accessible to SID $($offending -join ', '), so Windows ssh refuses it; repair with: $($repairs -join '; ')"
}
# The step that gives this machine its own github and fleet keys (spec "setup_windows.ps1 -setup"): copies
# the tracked ssh config files, runs both purposes, registers github_rsa on GitHub, checks the key ACLs,
# then throws once listing every failure so a failed purpose never hides the other.
function Initialize-SshUserKey {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification='Operator-run provisioning step with no dry-run mode')]
  param()
  $failures = [System.Collections.Generic.List[string]]::new()
  $name = Get-SshUserKeyName
  $sshDir = Join-Path (Get-DotfilesHome) '.ssh'
  $null = New-Item -ItemType Directory -Path $sshDir -Force
  foreach ($copy in @(@{ Name = 'config'; Different = $false }, @{ Name = 'known_hosts_fleet'; Different = $true })) {
    try {
      Copy-SshTrackedFile -Name $copy.Name -SshDir $sshDir -IfDifferent:$copy.Different
    } catch {
      $failures.Add($_.Exception.Message)
    }
  }
  $registry = Get-SshKeysRegistryPath
  $results = foreach ($purpose in @('github', 'fleet')) {
    try {
      Invoke-SshUserKeyPurpose -Purpose $purpose -Name $name -SshDir $sshDir -Registry $registry
    } catch {
      [pscustomobject]@{ Purpose = $purpose; Ok = $false; Generated = $false; Error = $_.Exception.Message; PubLine = $null }
    }
  }
  foreach ($result in @($results)) {
    if (-Not $result.Ok) { $failures.Add("$($result.Purpose): $($result.Error)") }
  }
  $github = @($results) | Where-Object { $_.Purpose -eq 'github' }
  $githubPub = Join-Path $sshDir 'github_rsa.pub'
  if ($github.Ok -and (Test-Path -LiteralPath $githubPub)) {
    try {
      $registered = Register-GitHubSshKey -PubPath $githubPub -Name $name -Generated:$github.Generated
      if ($registered) { $failures.Add($registered) }
    } catch {
      $failures.Add("github registration: $($_.Exception.Message)")
    }
  }
  foreach ($result in @($results | Where-Object { $_.Ok })) {
    $keyPath = Join-Path $sshDir "$($result.Purpose)_rsa"
    if (-Not (Test-Path -LiteralPath $keyPath)) { continue }
    $aclFailure = Test-SshUserKeyAcl -KeyPath $keyPath
    if ($aclFailure) { $failures.Add($aclFailure) }
  }
  if ($failures.Count -gt 0) { throw "Initialize-SshUserKey failed: $($failures -join '; ')" }
}
# The public keys allowed to log in as an administrator: every keys/ssh/*.fleet.pub plus the two
# legacy shared keys when present, first line of each, ordinal file-name order, a repeated key
# (type and base64, comment ignored) kept at its first file.
function Get-OpenSshAdminKeyLine {
  $dir = Get-SshKeysRegistryPath
  $names = [System.Collections.Generic.List[string]]::new()
  if (Test-Path -LiteralPath $dir) {
    foreach ($file in Get-ChildItem -LiteralPath $dir -Filter '*.fleet.pub' -File) { $names.Add($file.Name) }
    foreach ($legacy in @('legacy-shared.home.pub', 'legacy-shared.fleet-ed25519.pub')) {
      if (Test-Path -LiteralPath (Join-Path $dir $legacy)) { $names.Add($legacy) }
    }
  }
  $sorted = $names.ToArray()
  [Array]::Sort($sorted, [StringComparer]::Ordinal)
  $seen = @{}
  $lines = [System.Collections.Generic.List[string]]::new()
  foreach ($name in $sorted) {
    $head = @(Get-Content -LiteralPath (Join-Path $dir $name) -TotalCount 1)
    $first = if ($head.Count -gt 0) { [string]$head[0] } else { '' }
    if ($first.Trim() -notmatch '^(ssh-|ecdsa-|sk-)\S* \S+') {
      throw "first line of $(Join-Path $dir $name) is not an ssh public key (must start with ssh-, ecdsa- or sk-)"
    }
    $line = $first.Trim()
    $identity = ($line -split '\s+')[0, 1] -join ' '
    if ($seen.ContainsKey($identity)) { continue }
    $seen[$identity] = $true
    $lines.Add($line)
  }
  if ($lines.Count -eq 0) { throw "no ssh public keys found in $dir (expected *.fleet.pub)" }
  $lines.ToArray()
}

# __PROGRAMDATA__ is sshd's own token for the ProgramData directory, so it stays literal.
function Get-OpenSshConfigText {
  $lines = @(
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
  )
  ($lines -join "`n") + "`n"
}

# Deletes every host key that is not the RSA one (the installer or sshd's first start may create
# ecdsa/ed25519 defaults). The config's only HostKey is RSA, so they are never served.
function Remove-OpenSshStrayHostKey {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; deletes only unserved host keys')]
  [CmdletBinding()]
  param()
  $dir = Get-OpenSshDataDir
  if (-Not (Test-Path -LiteralPath $dir)) { return }
  foreach ($file in Get-ChildItem -LiteralPath $dir -File) {
    if ($file.Name -match '^ssh_host_.+_key(\.pub)?$' -and $file.Name -notmatch '^ssh_host_rsa_key(\.pub)?$') {
      Remove-Item -LiteralPath $file.FullName -Force
      Write-Output "Removed unserved host key $($file.FullName)"
    }
  }
}

# Thin wrappers so Pester can mock the ACL cmdlets, which Linux pwsh lacks.
function Get-OpenSshAclSummary {
  param([Parameter(Mandatory)][string]$Path)
  $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
  $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
  $full = [Security.AccessControl.FileSystemRights]::FullControl
  [pscustomobject]@{
    Owner            = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    Sid              = @($rules | ForEach-Object { $_.IdentityReference.Value })
    AllowSid         = @($rules | Where-Object { $_.AccessControlType -eq 'Allow' } | ForEach-Object { $_.IdentityReference.Value })
    FullControlAllow = @($rules | Where-Object { $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band $full) -eq $full } | ForEach-Object { $_.IdentityReference.Value })
    Deny             = @($rules | Where-Object { $_.AccessControlType -eq 'Deny' } | ForEach-Object { $_.IdentityReference.Value })
    Protected        = $acl.AreAccessRulesProtected
  }
}

function New-OpenSshFileSecurity {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory object only')]
  [OutputType([Security.AccessControl.FileSecurity])]
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$Sddl)
  $security = [Security.AccessControl.FileSecurity]::new()
  $security.SetSecurityDescriptorSddlForm($Sddl)
  $security
}

function Set-OpenSshAcl {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; the result is read back and verified by Set-OpenSshProtectedAcl')]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$Sddl
  )
  Set-Acl -LiteralPath $Path -AclObject (New-OpenSshFileSecurity -Sddl $Sddl) -ErrorAction Stop
}

# Owner Administrators, access rules protected from inheritance, SYSTEM and Administrators with
# full control and no one else. The result is read back and any other owner or SID throws, so a
# Set-Acl that silently left a different ACL is caught here, not trusted.
function Set-OpenSshProtectedAcl {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; the result is read back and verified')]
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$Path)
  $system = 'S-1-5-18'
  $administrators = 'S-1-5-32-544'
  Set-OpenSshAcl -Path $Path -Sddl 'O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)'
  $actual = Get-OpenSshAclSummary -Path $Path
  $stray = @($actual.Sid | Where-Object { $_ -notin @($system, $administrators) })
  $missing = @(@($system, $administrators) | Where-Object { $_ -notin @($actual.FullControlAllow) })
  if ($actual.Owner -notin @($system, $administrators) -or $stray.Count -gt 0 -or $missing.Count -gt 0 -or @($actual.Deny).Count -gt 0 -or -Not $actual.Protected) {
    throw "ACL on $Path is not SYSTEM and Administrators only with Allow FullControl: owner $($actual.Owner), SIDs $(@($actual.Sid) -join ','), allowed full control $(@($actual.FullControlAllow) -join ','), denied $(@($actual.Deny) -join ','), protected $($actual.Protected)"
  }
}

# Writes $Text to $Path as UTF-8 without BOM when the bytes differ, copying the old file to .bak-<UTC>.
# Returns a record the caller uses to undo the write, or $null when nothing changed.
function Write-OpenSshManagedFile {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; the replaced file is kept as a .bak-<UTC> copy')]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$Text
  )
  $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text)
  $existed = Test-Path -LiteralPath $Path
  if ($existed) {
    $old = [IO.File]::ReadAllBytes($Path)
    if ($old.Length -eq $bytes.Length -and -Not (Compare-Object $old $bytes -SyncWindow 0)) { return $null }
  }
  $backup = $null
  if ($existed) {
    $backup = "$Path.bak-$((Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ'))"
    Copy-Item -LiteralPath $Path -Destination $backup -ErrorAction Stop
  }
  [IO.File]::WriteAllBytes($Path, $bytes)
  [pscustomobject]@{ Path = $Path; Backup = $backup }
}

function Set-OpenSshServerConfig {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; replaced files and keys are kept as .bak-<UTC> copies and restored if validation fails')]
  [CmdletBinding()]
  param()
  # Both texts are built first: an empty key registry must throw before anything is written.
  $configText = Get-OpenSshConfigText
  $keysText = ((Get-OpenSshAdminKeyLine) -join "`n") + "`n"
  Confirm-OpenSshDataDir
  $dir = Get-OpenSshDataDir
  $configPath = Join-Path $dir 'sshd_config'
  $keysPath = Join-Path $dir 'administrators_authorized_keys'
  $keyPath = Join-Path $dir 'ssh_host_rsa_key'

  $written = [System.Collections.Generic.List[object]]::new()
  $hostKey = $null
  try {
    $hostKey = New-OpenSshHostKey
    foreach ($item in @(@($configPath, $configText), @($keysPath, $keysText))) {
      $record = Write-OpenSshManagedFile -Path $item[0] -Text $item[1]
      if ($null -ne $record) { $written.Add($record) }
    }
    Set-OpenSshProtectedAcl -Path $keysPath
    Set-OpenSshProtectedAcl -Path $keyPath
    $check = Invoke-OpenSshTool -Tool 'sshd.exe' -ArgumentList @('-t', '-f', $configPath)
    if ($check.ExitCode -ne 0) { throw "sshd -t failed on ${configPath}: exit $($check.ExitCode): $($check.Output)" }
  }
  catch {
    # Put back what was there before this run; a file with no predecessor is removed. Every
    # step is attempted and any failure is appended to the original error.
    $original = $_
    $failures = [System.Collections.Generic.List[string]]::new()
    foreach ($record in $written) {
      try {
        if ($null -ne $record.Backup) { Copy-Item -LiteralPath $record.Backup -Destination $record.Path -Force -ErrorAction Stop }
        else { Remove-Item -LiteralPath $record.Path -Force -ErrorAction Stop }
      }
      catch { $failures.Add("could not restore $($record.Path): $($_.Exception.Message)") }
    }
    if ($null -ne $hostKey) { foreach ($failure in @(Undo-OpenSshHostKey -Record $hostKey)[0]) { $failures.Add($failure) } }
    if ($failures.Count -gt 0) { throw "$($original.Exception.Message); rollback also failed: $($failures -join '; ')" }
    throw $original
  }

  Set-Service -Name sshd -StartupType Automatic
  # A regenerated host key changes what sshd serves, so it counts as a write.
  if ($written.Count -gt 0 -or $null -ne $hostKey -or (Get-Service -Name sshd).Status -ne 'Running') {
    Restart-Service -Name sshd
  }
  # sshd's first start can create default host keys; none is served, so none is kept.
  Remove-OpenSshStrayHostKey
}

# The Windows sshd and WSL networking steps are for one machine. Tests set
# $script:ComputerNameOverride so no test depends on the real computer name.
function Test-IsCruncher {
  $name = if ($script:ComputerNameOverride) { $script:ComputerNameOverride } else { $env:COMPUTERNAME }
  "$name" -eq 'cruncher'
}

# Tests set $script:WslConfigPathOverride so nothing reaches the real profile.
function Get-WslConfigPath {
  if ($script:WslConfigPathOverride) { $script:WslConfigPathOverride } else { Join-Path $env:USERPROFILE '.wslconfig' }
}

# Returns Line with Key=Value set in [Section]: every matching key line in every occurrence of the
# section is replaced (left as is when it already holds Value); when none matched, the key goes after
# the last non-blank line of the section's last occurrence, else the section is appended after a blank
# line. Section and key names compare case-insensitively, the value case-sensitively. A header may
# carry a trailing # or ; comment. Callers wrap the call in @() because PowerShell unrolls the result.
function Set-IniValue {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure function over an in-memory array; it changes no state')]
  [CmdletBinding()]
  [OutputType([string[]])]
  param(
    [string[]]$Line,
    [Parameter(Mandatory)][string]$Section,
    [Parameter(Mandatory)][string]$Key,
    [Parameter(Mandatory)][string]$Value
  )
  $out = [System.Collections.Generic.List[string]]::new()
  foreach ($item in @($Line)) { $out.Add($item) }
  $inSection = $false
  $sectionFound = $false
  $keyFound = $false
  $lastInSection = -1
  for ($i = 0; $i -lt $out.Count; $i++) {
    $text = $out[$i].Trim()
    if ($text -match '^\s*\[(.+?)\]\s*([#;].*)?$') {
      $inSection = ($Matches[1].Trim() -eq $Section)
      if ($inSection) { $sectionFound = $true; $lastInSection = $i }
      continue
    }
    if (-Not $inSection) { continue }
    if ($text -match '^([^=;#\s][^=]*?)\s*=\s*(.*)$' -and $Matches[1] -eq $Key) {
      $keyFound = $true
      if ($Matches[2] -cne $Value) { $out[$i] = "$Key=$Value" }
    }
    if ($text -ne '') { $lastInSection = $i }
  }
  if (-Not $keyFound) {
    if ($sectionFound) {
      $out.Insert($lastInSection + 1, "$Key=$Value")
    } else {
      if ($out.Count -gt 0 -and $out[$out.Count - 1].Trim() -ne '') { $out.Add('') }
      $out.Add("[$Section]")
      $out.Add("$Key=$Value")
    }
  }
  $out.ToArray()
}

# Mirrored networking lets Windows sshd and WSL sshd share the host's addresses; the idle timeouts
# keep the WSL VM running after its last session closes. Nothing here runs wsl --shutdown.
function Set-WslConfig {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it writes only when the file would change')]
  [CmdletBinding()]
  param()
  $path = Get-WslConfigPath
  $original = ''
  if (Test-Path -LiteralPath $path) { $original = [IO.File]::ReadAllText($path) }
  $old = @()
  if ($original -ne '') {
    $old = @($original -split "\r?\n")
    if ($old[$old.Count - 1] -eq '') { $old = @($old[0..($old.Count - 2)]) }
  }
  $new = $old
  foreach ($setting in @(
      @('wsl2', 'networkingMode', 'mirrored'),
      @('wsl2', 'vmIdleTimeout', '-1'),
      @('general', 'instanceIdleTimeout', '-1'))) {
    $new = @(Set-IniValue -Line $new -Section $setting[0] -Key $setting[1] -Value $setting[2])
  }
  if (($new -join "`n") -cne ($old -join "`n")) {
    $newline = if ($original -eq '' -or $original.Contains("`r`n")) { "`r`n" } else { "`n" }
    [IO.File]::WriteAllText($path, (($new -join $newline) + $newline), [Text.UTF8Encoding]::new($false))
  }
  Write-Information 'WSL networking changes apply after: wsl --shutdown' -InformationAction Continue
}

# Name of the distribution WSL starts by default, from the per-user Lxss registry key.
function Get-WslDefaultDistro {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
  try {
    $default = (Get-ItemProperty -Path $key -Name 'DefaultDistribution' -ErrorAction Stop).DefaultDistribution
  }
  catch {
    throw "could not read the default WSL distribution from ${key}: $($_.Exception.Message)"
  }
  if (-Not $default) { throw "no DefaultDistribution value under $key" }
  try {
    (Get-ItemProperty -Path "$key\$default" -Name 'DistributionName' -ErrorAction Stop).DistributionName
  }
  catch {
    throw "could not read DistributionName from $key\${default}: $($_.Exception.Message)"
  }
}

# Starts the default distribution at boot, so its sshd runs without anyone logging in.
function Register-WslBootTask {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it re-registers the task with -Force each run, which replaces any earlier definition')]
  [CmdletBinding()]
  param()
  $taskName = 'dotfiles-wsl-boot'
  $distro = Get-WslDefaultDistro
  $arguments = "-d $distro --exec /bin/true"
  $action = New-ScheduledTaskAction -Execute 'wsl.exe' -Argument $arguments
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType S4U
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
  $null = Invoke-RegisterScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings
}

# Thin wrapper so Pester can mock task registration: on Windows the real cmdlet converts -Action
# and friends to CimInstance[], which rejects test doubles even under -RemoveParameterType.
function Invoke-RegisterScheduledTask {
  param(
    [Parameter(Mandatory)][string]$TaskName,
    $Action,
    $Trigger,
    $Principal,
    $Settings
  )
  Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Principal $Principal -Settings $Settings -Force -ErrorAction Stop
}

function Get-ChocoPackageListPath {
  Join-Path -Path $PSScriptRoot -ChildPath 'choco_packages.psd1'
}

function Get-ChocoPackageList {
  $path = Get-ChocoPackageListPath
  try {
    (Import-PowerShellDataFile -LiteralPath $path -ErrorAction Stop).Packages
  }
  catch {
    throw "choco_packages.psd1 not found at $path"
  }
}

# Names (lower case) of the installed Chocolatey packages, from one `choco list --limit-output`
# whose lines are `name|version`.
function Get-ChocoInstalledName {
  $global:LASTEXITCODE = 0
  $lines = choco list --limit-output
  if ($LASTEXITCODE -ne 0) { throw "choco list failed: exit $LASTEXITCODE" }
  @($lines | ForEach-Object { ([string]$_ -split '\|')[0].Trim().ToLower() } | Where-Object { $_ })
}

# Chocolatey owns powershell-core when it is installed; pinning stops `choco upgrade all` from
# replacing the pwsh that is running this script.
function Add-PowerShellCorePin {
  param([string[]]$InstalledName)
  if ($InstalledName -notcontains 'powershell-core') { return }
  $global:LASTEXITCODE = 0
  choco pin add -n powershell-core
  if ($LASTEXITCODE -ne 0) { throw "choco pin add -n powershell-core failed: exit $LASTEXITCODE" }
}

function Install-ChocolateyPackage {
  if (-Not (Get-Command "choco.exe" -ErrorAction SilentlyContinue)) {
    throw 'Chocolatey not found; run bootstrap.ps1'
  }
  $global:LASTEXITCODE = 0
  $version = [string](choco --version | Select-Object -First 1)
  $major = 0
  if (-Not [int]::TryParse(($version.Trim() -split '\.')[0], [ref]$major) -or $major -lt 2) {
    throw "Chocolatey 2 or later is required (found $version)"
  }

  $installed = Get-ChocoInstalledName
  Add-PowerShellCorePin -InstalledName $installed
  $failed = [System.Collections.Generic.List[string]]::new()
  foreach ($package in Get-ChocoPackageList) {
    if ($installed -contains $package.ToLower()) { continue }
    $global:LASTEXITCODE = 0
    choco install $package -y
    $code = $LASTEXITCODE
    $outcome = Get-ChocoExitOutcome -Code $code
    if ($outcome -eq 'ok' -or $outcome -eq 'reboot') {
      Write-Information "Installed $package" -InformationAction Continue
    }
    elseif ($outcome -eq 'restart') {
      Write-Information "Installed $package; restart in progress" -InformationAction Continue
      break
    }
    else {
      Write-Information "Failed to install ${package}: exit $code" -InformationAction Continue
      $failed.Add($package)
    }
  }
  if ($failed.Count -gt 0) { throw "$($failed.Count) package(s) failed to install: $($failed -join ', ')" }
}

# One place for Chocolatey's exit-code triage: 0 is ok, 3010 needs a reboot, 1641 started a restart,
# anything else failed. bootstrap.ps1 keeps its own copy because it must run standalone on 5.1,
# so change both together.
function Get-ChocoExitOutcome {
  param([Parameter(Mandatory)][int]$Code)
  if ($Code -eq 0) { return 'ok' }
  if ($Code -eq 3010) { $script:RebootRequired = $true; return 'reboot' }
  if ($Code -eq 1641) {
    $script:RebootRequired = $true
    $script:RestartInProgress = $true
    return 'restart'
  }
  'failed'
}

# -update: same pin and exit codes as the install step; 1641 ends the run, any other code fails the step.
function Invoke-ChocolateyUpgrade {
  Add-PowerShellCorePin -InstalledName (Get-ChocoInstalledName)
  $global:LASTEXITCODE = 0
  choco upgrade all -y
  $code = $LASTEXITCODE
  if ((Get-ChocoExitOutcome -Code $code) -eq 'failed') {
    throw "choco upgrade all failed: exit $code"
  }
}

function Get-UpdateSearcher  { New-Object -ComObject Microsoft.Update.Searcher  }
function Get-UpdateSession   { New-Object -ComObject Microsoft.Update.Session    }
function Get-UpdateInstaller { New-Object -ComObject Microsoft.Update.Installer  }

function Install-WindowsUpdate {
  param([switch]$Reboot)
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

  # A restart is only ever forced with -Reboot; otherwise it is collected for the final report.
  if ($Result.rebootRequired) {
    if ($Reboot) { shutdown.exe /t 0 /r } else { $script:RebootRequired = $true }
  }
}

# The marker records that the machine settings were applied once. It is the SetupApplied value under
# HKLM:\SOFTWARE\dotfiles, not a file under ProgramData: ProgramData lets a standard user create
# folders, so they could pre-create a junction there and redirect the elevated write (CWE-59), while
# only administrators can write HKLM\SOFTWARE. The seam keeps tests off the real registry.
function Get-MarkerKey {
  if ($script:MarkerKeyOverride) { return $script:MarkerKeyOverride }
  'HKLM:\SOFTWARE\dotfiles'
}

function Test-SetupMarker {
  $null -ne (Get-ItemProperty -Path (Get-MarkerKey) -Name 'SetupApplied' -ErrorAction SilentlyContinue).SetupApplied
}

function Write-SetupMarker {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it writes one registry value')]
  param()
  $key = Get-MarkerKey
  if (-Not (Test-Path -LiteralPath $key)) { $null = New-Item -Path $key -Force -ErrorAction Stop }
  Set-ItemProperty -Path $key -Name 'SetupApplied' -Value ([DateTime]::UtcNow.ToString('yyyy-MM-dd')) -ErrorAction Stop
}

# PowerShell 7's own DISM module fails with "Class not registered" (PowerShell/PowerShell#18476,
# measured on cruncher under pwsh 7.7); Windows PowerShell's copy works through the compatibility
# session. Its results come back deserialized, which keeps FeatureName, State and RestartNeeded.
function Import-DismModule {
  param([string]$Edition = $PSVersionTable.PSEdition)
  if ($Edition -ne 'Core') { return }
  Import-Module -Name Dism -UseWindowsPowerShell -ErrorAction Stop -WarningAction SilentlyContinue
}

# Firewall profiles off, RDP on, Hyper-V and Sandbox features on. Reads every setting first (a read
# failure fails the step); without -Apply it only reports drift. The caller decides apply or drift.
function Set-MachineSetting {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning script with no dry-run mode; it applies a fixed set of Windows settings')]
  [CmdletBinding()]
  param([switch]$Apply)
  $rdpPath = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'
  $featureNames = @('Microsoft-Hyper-V', 'Containers-DisposableClientVM')

  $firewallOn = @(Get-NetFirewallProfile -Profile Domain, Public, Private -ErrorAction Stop |
      Where-Object { "$($_.Enabled)" -eq 'True' } | ForEach-Object { "$($_.Name)" })
  $rdpDisabled = (Get-ItemProperty -Path $rdpPath -Name 'fDenyTSConnections' -ErrorAction Stop).fDenyTSConnections -ne 0
  $notEnabled = [System.Collections.Generic.List[string]]::new()
  # One list call: asking DISM for a feature the edition lacks (Home has no Hyper-V) is an error,
  # so a missing one must be absent from the list, not a failed query.
  Import-DismModule
  $allFeatures = @(Get-WindowsOptionalFeature -Online -ErrorAction Stop)
  foreach ($name in $featureNames) {
    $feature = $allFeatures | Where-Object { $_.FeatureName -eq $name } | Select-Object -First 1
    if ($null -eq $feature) {
      Write-Information "note: $name not available on this edition" -InformationAction Continue
    } elseif ("$($feature.State)" -notin @('Enabled', 'EnablePending')) {
      $notEnabled.Add($name)
    }
  }

  if (-Not $Apply) {
    foreach ($profileName in $firewallOn) { Write-Information "drift: firewall $profileName enabled" -InformationAction Continue }
    if ($rdpDisabled) { Write-Information 'drift: rdp disabled' -InformationAction Continue }
    foreach ($name in $notEnabled) { Write-Information "drift: feature $name not enabled" -InformationAction Continue }
    if ($firewallOn.Count -gt 0 -or $rdpDisabled -or $notEnabled.Count -gt 0) {
      Write-Information 'run setup_windows.ps1 -setup -Enforce to apply' -InformationAction Continue
    }
    return
  }

  if ($firewallOn.Count -gt 0) { Set-NetFirewallProfile -Profile $firewallOn -Enabled False -ErrorAction Stop }
  if ($rdpDisabled) { Set-ItemProperty -Path $rdpPath -Name 'fDenyTSConnections' -Value 0 -ErrorAction Stop }
  foreach ($name in $notEnabled) {
    # The result is captured, not emitted, so feature output never prints after a later failed: line; only RestartNeeded is read.
    $result = Enable-WindowsOptionalFeature -Online -FeatureName $name -All -NoRestart -ErrorAction Stop
    if ($result.RestartNeeded) { $script:RebootRequired = $true }
    Write-Information "Enabled feature $name" -InformationAction Continue
  }
}

# Thin wrapper over the .NET call so tests need no Windows environment.
function Get-EnvironmentPath {
  param([Parameter(Mandatory)][string]$Scope)
  [Environment]::GetEnvironmentVariable('Path', $Scope)
}

# A package install updates the machine and user Path; this session still holds the old one.
# PSModulePath is deliberately left alone.
function Update-SessionPath {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only sets the current session Path variable')]
  param()
  # Empty entries are dropped: an empty Path element can make Windows search the current directory.
  $entries = @((Get-EnvironmentPath -Scope 'Machine') -split ';') + @((Get-EnvironmentPath -Scope 'User') -split ';')
  $env:Path = @($entries | Where-Object { $_ -and $_.Trim() } | Select-Object -Unique) -join ';'
}

# Explorer shows hidden and system files, file extensions and the full path. Writes HKCU directly
# (no Boxstarter); the registry root is a seam so tests never touch the real registry.
function Set-ExplorerOption {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning script with no dry-run mode; it writes four fixed Explorer values')]
  [CmdletBinding()]
  param()
  $root = if ($script:RegistryRootOverride) { $script:RegistryRootOverride } else { 'HKCU:\Software\Microsoft\Windows\CurrentVersion' }
  $settings = @(
    @{ Key = 'Explorer\Advanced';     Name = 'Hidden';          Value = 1 }
    @{ Key = 'Explorer\Advanced';     Name = 'HideFileExt';     Value = 0 }
    @{ Key = 'Explorer\Advanced';     Name = 'ShowSuperHidden'; Value = 1 }
    @{ Key = 'Explorer\CabinetState'; Name = 'FullPath';        Value = 1 }
  )
  foreach ($key in ($settings.Key | Select-Object -Unique)) {
    $path = "$root\$key"
    if (-Not (Test-Path -LiteralPath $path)) { $null = New-Item -Path $path -Force -ErrorAction Stop }
  }
  foreach ($setting in $settings) {
    Set-ItemProperty -Path "$root\$($setting.Key)" -Name $setting.Name -Value $setting.Value -ErrorAction Stop
  }
  Write-Information 'note: Explorer settings apply after Explorer restarts or you sign in again' -InformationAction Continue
}

# A Group Policy or machine-scope policy outranks CurrentUser; that is a note, not a failure.
function Set-UserExecutionPolicy {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning script with no dry-run mode; it sets one policy')]
  [CmdletBinding()]
  param()
  if ((Get-ExecutionPolicy -Scope CurrentUser) -eq 'Unrestricted') { return }
  try {
    Set-ExecutionPolicy Unrestricted -Scope CurrentUser -Force -ErrorAction Stop
  }
  catch {
    if ($_.FullyQualifiedErrorId -like 'ExecutionPolicyOverride*') {
      Write-Information 'note: execution policy overridden by a higher scope' -InformationAction Continue
    } else { throw }
  }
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
    if ($WSLStatus -notmatch 'Default Version: 2') {
      # Inside the WSL_UTF8 window; the NUL strip covers an older wsl.exe that ignores it.
      wsl --install | ForEach-Object { $_ -replace "`0", '' }
      $script:RebootRequired = $true
    }
  }
  finally {
    if ($hadWslUtf8) {
      $env:WSL_UTF8 = $oldWslUtf8
    }
    else {
      Remove-Item -LiteralPath 'Env:WSL_UTF8' -ErrorAction SilentlyContinue
    }
  }
}

function New-DirectoryStructure {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it only creates missing directories and is idempotent')]
  param()
  $Dirs = @((Join-Path (Get-DotfilesHome) '.config'), (Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal'))
  foreach ($dir in $Dirs) {
    if (-Not (Test-Path -Path $dir -PathType Container)) {
      try {
        $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
        Write-Output "The directory [$dir] has been created."
      }
      catch {
        throw
      }
    }
  }
}

function Set-GitConfigLink {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Operator-run provisioning step with no dry-run mode; it links through New-SafeLink, which backs up a regular file')]
  param()
  $source = Join-Path (Get-DotfilesRepoPath) '.gitconfig_windows'
  if (-Not (Test-Path -LiteralPath $source -PathType Leaf)) {
    throw ".gitconfig_windows not found at $source"
  }
  New-SafeLink -Target $source -Link (Join-Path (Get-DotfilesHome) '.gitconfig')
}

# Per-run state: failed steps, whether a reboot is needed, whether a restart is in progress and the
# steps skipped because of it; Invoke-Main resets all four at the start of each run.
$script:FailedSteps = [System.Collections.Generic.List[string]]::new()
$script:RebootRequired = $false
$script:RestartInProgress = $false
$script:SkippedSteps = [System.Collections.Generic.List[string]]::new()

# Runs one step. The Stop preference is local to this function: it reaches script functions
# the step calls but not CDXML or script module functions, which need -ErrorAction Stop.
function Invoke-Step {
  param(
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][scriptblock]$Action
  )
  # Chocolatey exit 1641 started a restart: no later step runs.
  if ($script:RestartInProgress) { $script:SkippedSteps.Add($Name); return }
  $ErrorActionPreference = 'Stop'
  try {
    & $Action
  }
  catch {
    Write-Information "failed: ${Name}: $($_.Exception.Message)" -InformationAction Continue
    $script:FailedSteps.Add($Name)
  }
}

function Invoke-DotfilesSetup {
  param([switch]$Enforce)
  # Decided once here and passed down: drift mode (marker present, no -Enforce) changes nothing, so
  # the marker is only rewritten when the settings were applied; and never when the step failed.
  $applying = $Enforce -or -Not (Test-SetupMarker)
  $failedBefore = $script:FailedSteps.Count
  Invoke-Step -Name 'Set-MachineSetting' -Action { Set-MachineSetting -Apply:$applying }
  if ($applying -and $script:FailedSteps.Count -eq $failedBefore) {
    Invoke-Step -Name 'Write-SetupMarker' -Action { Write-SetupMarker }
  }
  Invoke-Step -Name 'Install-ChocolateyPackage' -Action { Install-ChocolateyPackage }
  Invoke-Step -Name 'Update-SessionPath' -Action { Update-SessionPath }
  Invoke-Step -Name 'Set-ExplorerOption' -Action { Set-ExplorerOption }
  Invoke-Step -Name 'Set-UserExecutionPolicy' -Action { Set-UserExecutionPolicy }
  Invoke-Step -Name 'Install-WSL' -Action { Install-WSL }
  if (Test-IsCruncher) {
    $sshdFailedBefore = $script:FailedSteps.Count
    Invoke-Step -Name 'Install-OpenSshServer' -Action { Install-OpenSshServer }
    if ($script:FailedSteps.Count -eq $sshdFailedBefore) {
      Invoke-Step -Name 'Set-OpenSshServerConfig' -Action { Set-OpenSshServerConfig }
    } else {
      Write-Information 'skip: Set-OpenSshServerConfig after Install-OpenSshServer failed' -InformationAction Continue
    }
    Invoke-Step -Name 'Set-WslConfig' -Action { Set-WslConfig }
    Invoke-Step -Name 'Register-WslBootTask' -Action { Register-WslBootTask }
  } else {
    Write-Information 'skip: OpenSSH server and WSL networking run on cruncher only' -InformationAction Continue
  }
  Invoke-Step -Name 'New-DirectoryStructure' -Action { New-DirectoryStructure }
  Invoke-Step -Name 'Set-GitConfigLink' -Action { Set-GitConfigLink }
  Invoke-Step -Name 'Initialize-SshUserKey' -Action { Initialize-SshUserKey }
  Invoke-Step -Name 'Install-AiConfig' -Action { Install-AiConfig }
  Invoke-Step -Name 'Set-ClaudeConfig' -Action { Set-ClaudeConfig }
  Invoke-Step -Name 'Set-CursorConfig' -Action { Set-CursorConfig }
  Invoke-Step -Name 'Set-PowerShellProfile' -Action { Set-PowerShellProfile }
  Invoke-Step -Name 'Set-NpmGlobalPackages' -Action { Set-NpmGlobalPackages }
}

# The updater sits at the repo root, one above this directory; a function so a test checks
# the path without running the script.
function Get-UpdateModulesScriptPath {
  Join-DotfilesPath $PSScriptRoot '..', 'update_powershell_modules.ps1'
}

# Wrapper so tests mock the call.
function Update-PowerShellModule {
  [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Wrapper that only runs the updater script; that script owns the changes and the setup script has no dry-run mode')]
  param()
  # A stale code from an earlier native command must not fail this step.
  $global:LASTEXITCODE = 0
  & (Get-UpdateModulesScriptPath)
  if ($LASTEXITCODE -ne 0) {
    throw "update_powershell_modules.ps1 exited with code $LASTEXITCODE"
  }
}

function Invoke-DotfilesUpdate {
  param([switch]$Reboot)
  # Read here, not inside the step block, where the analyzer cannot see the use.
  $restartNow = [bool]$Reboot
  Invoke-Step -Name 'choco upgrade' -Action {
    Write-Output "Updating chocolatey packages"
    Invoke-ChocolateyUpgrade
  }
  Invoke-Step -Name 'Update-PowerShellModule' -Action {
    Write-Output "Updating powershell modules"
    Update-PowerShellModule
  }
  Invoke-Step -Name 'Install-AiConfig' -Action { Install-AiConfig }
  # The profile is a convenience: a failure (no symlink right, locked file) is only a warning,
  # unlike -setup where it is a failed step.
  Invoke-Step -Name 'Set-PowerShellProfile' -Action {
    try { Set-PowerShellProfile }
    catch { Write-Warning "PowerShell profile not linked: $($_.Exception.Message)" }
  }
  Invoke-Step -Name 'Set-NpmGlobalPackages' -Action { Set-NpmGlobalPackages }
  Invoke-Step -Name 'Install-WindowsUpdate' -Action {
    Write-Output "Installing Windows Updates"
    Install-WindowsUpdate -Reboot:$restartNow
  }
}

# Seam: tests pass -IsElevated; off Windows there is no Administrator role to check.
function Test-IsElevated {
  if (-Not $IsWindows) { return $true }
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# A Microsoft Store (MSIX) pwsh runs from WindowsApps. Elevated, it still cannot write HKLM:
# Write-SetupMarker failed "Requested registry access is not allowed" on cruncher (pwsh 7.7.1,
# 2026-12-17) while a powershell.exe child wrote the same key. Its HKCU writes may also be
# redirected into a private hive, so setup refuses the whole host rather than patching each write.
function Test-PackagedPowerShell {
  param([Parameter(Mandatory)][AllowEmptyString()][string]$Path)
  $Path -match '(?i)\\WindowsApps\\'
}

# Returns the exit code; never calls exit (the guard line below does).
function Invoke-Main {
  param(
    [switch]$Setup,
    [switch]$Update,
    [switch]$Enforce,
    [switch]$Reboot,
    [string]$Edition = $PSVersionTable.PSEdition,
    [bool]$IsElevated = (Test-IsElevated),
    [bool]$OnWindows = [bool]$IsWindows,
    [string]$PSHomePath = $PSHOME
  )
  if ($Edition -eq 'Desktop') {
    Write-Information 'setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1' -InformationAction Continue
    return 1
  }
  if ($OnWindows -and (Test-PackagedPowerShell -Path $PSHomePath)) {
    Write-Information 'setup_windows.ps1 cannot run under the Microsoft Store pwsh, which cannot write HKLM; run it with: & "$env:ProgramFiles\PowerShell\7\pwsh.exe" -File setup_windows.ps1 <switches> (bootstrap.ps1 installs that pwsh)' -InformationAction Continue
    return 1
  }
  if ($OnWindows -and -Not $IsElevated) {
    Write-Information 'setup_windows.ps1 must run as Administrator' -InformationAction Continue
    return 1
  }
  if (($Setup -eq $Update) -or ($Enforce -and -Not $Setup) -or ($Reboot -and -Not $Update)) {
    Write-Information 'usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]' -InformationAction Continue
    return 1
  }
  if (-Not $OnWindows) { return 0 }

  $script:FailedSteps = [System.Collections.Generic.List[string]]::new()
  $script:RebootRequired = $false
  $script:RestartInProgress = $false
  $script:SkippedSteps = [System.Collections.Generic.List[string]]::new()
  try {
    # Out-Host: step output is shown, not returned as part of the exit code.
    if ($Setup)  { Invoke-DotfilesSetup -Enforce:$Enforce | Out-Host }
    if ($Update) { Invoke-DotfilesUpdate -Reboot:$Reboot | Out-Host }
  }
  finally {
    if ($script:RestartInProgress) {
      Write-Information 'reboot required: restart in progress' -InformationAction Continue
      if ($script:SkippedSteps.Count -gt 0) {
        Write-Information "$($script:SkippedSteps.Count) step(s) not run: $($script:SkippedSteps -join ', ')" -InformationAction Continue
      }
    }
    elseif ($script:RebootRequired) { Write-Information 'reboot required' -InformationAction Continue }
    if ($script:FailedSteps.Count -gt 0) {
      Write-Information "$($script:FailedSteps.Count) step(s) failed: $($script:FailedSteps -join ', ')" -InformationAction Continue
    }
  }
  # A restart cut the run short, so it is not a complete success.
  if ($script:FailedSteps.Count -gt 0 -or $script:RestartInProgress) { return 1 }
  return 0
}

# Dot-sourcing (the tests do) defines the functions and runs nothing.
if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-Main @PSBoundParameters) }
