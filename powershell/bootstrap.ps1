# Fresh-box bootstrap for Windows PowerShell 5.1: checks the checkout and GitHub SSH access, installs Chocolatey and pwsh, hands off to setup.
# Written for 5.1 syntax (no ??, ternary, && chains, -AsUTC or multi-segment Join-Path).

# Pinned GitHub ed25519 host key (from https://api.github.com/meta, 2026-11-30).
$script:GitHubHostKeyLine = 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'

# Chocolatey is installed only from this pinned nupkg (never install.ps1 or the Boxstarter bootstrapper).
$script:ChocolateyVersion = '2.7.5'
$script:ChocolateyNupkgUrl = 'https://community.chocolatey.org/api/v2/package/chocolatey/2.7.5'
$script:ChocolateyNupkgSha256 = 'f86f99a18d236c2f99e6f67a20be7adc65c6c7756bf6cf3b43759e7ec0aa5839'

# Seams: tests point these at TestDrive and stubs so no real home, git or ssh is touched.
$script:BootstrapUserProfile = $env:USERPROFILE
$script:BootstrapProgramFiles = $env:ProgramFiles
$script:BootstrapRoot = $PSScriptRoot
# $IsWindows does not exist in 5.1, so the platform comes from OSVersion; off Windows there is
# no Administrator role to check.
$script:BootstrapIsElevated = {
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { return $true }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
# Runs git and returns its stderr text and exit code; it sets its own Continue preference so git's stderr is captured, not thrown.
$script:BootstrapRunGit = {
    param($GitExe, $GitArgs)
    $ErrorActionPreference = 'Continue'
    $output = & $GitExe @GitArgs 2>&1
    $code = $LASTEXITCODE
    $stderr = (@($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })) -join "`n"
    [pscustomobject]@{ Stderr = $stderr; ExitCode = $code }
}

# Fixed root, never $env:ChocolateyInstall: a user-set variable could point the elevated run at a user-writable choco.exe.
# The fixed root alone does not make choco.exe trustworthy, because ProgramData lets any user create folders; the root is
# trusted only after Install-BootstrapChocolatey pre-creates it locked (when absent) and checks every item under it for
# links, owners and write access, then checks the Authenticode signature of both choco.exe files.
$script:BootstrapChocolateyInstall = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'chocolatey'
$script:BootstrapChocolateySha256 = $script:ChocolateyNupkgSha256
# Simple names (CN) of the certificate that signs choco.exe: the pinned 2.7.5 release carries the first, and genuine
# releases have also carried the second (Chocolatey's own Remove-ShimWithAuthenticodeSignature accepts both).
$script:ChocolateySignerNames = @('Chocolatey Software, Inc', 'Chocolatey Software, Inc.')
# Owner SIDs allowed to own the Chocolatey root: Administrators and SYSTEM.
$script:ChocolateyTrustedOwnerSids = @('S-1-5-32-544', 'S-1-5-18')
# Raw FileSystemRights bits that allow changing a path: WriteData 0x2, AppendData 0x4, WriteExtendedAttributes 0x10,
# DeleteSubdirectoriesAndFiles 0x40, WriteAttributes 0x100, Delete 0x10000, ChangePermissions 0x40000,
# TakeOwnership 0x80000, GenericWrite 0x40000000 and GenericAll 0x10000000. Tested as a bitmask, not by enum name.
$script:ChocolateyWriteRightsMask = [int64]0x500D0156
$script:BootstrapTempRoot = [IO.Path]::GetTempPath()
$script:BootstrapDownload = {
    param($Uri, $OutFile)
    Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $OutFile
}
$script:BootstrapExpand = {
    param($Path, $Destination)
    Expand-Archive -LiteralPath $Path -DestinationPath $Destination -Force
}
$script:BootstrapRunInstallScript = {
    param($ScriptPath)
    & $ScriptPath
}
# Attributes of the root as an int, or -1 when nothing exists there. A DirectoryInfo reads the entry itself without following
# it, so a dangling junction or symlink counts as present (Test-Path would say false and let the install create over it).
$script:BootstrapGetRootAttributes = {
    param($Path)
    [int]([IO.DirectoryInfo]$Path).Attributes
}
# The direct children of a directory as {Path, Attributes} (attributes as an int), hidden ones included. It never lists
# below a child, so the caller decides whether to descend: Get-ChildItem -Recurse on 5.1 follows junctions.
# -ErrorAction Stop here and in the ACL seam: the tree check refuses only on a thrown error, whatever the caller's preference.
$script:BootstrapListChildren = {
    param($Dir)
    Get-ChildItem -LiteralPath $Dir -Force -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ Path = $_.FullName; Attributes = [int]$_.Attributes } }
}
# Creates the Chocolatey root with the locked access list already on it. If another account made the folder first,
# CreateDirectory succeeds on the existing one and the owner check afterwards refuses it.
$script:BootstrapCreateLockedRoot = {
    param($Path)
    $security = New-BootstrapLockedDirectorySecurity
    [IO.Directory]::CreateDirectory($Path, $security) | Out-Null
}
# Owner SID and access rules (inherited ones included) of a path, as plain objects.
$script:BootstrapGetAcl = {
    param($Path)
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    [pscustomobject]@{
        Owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
        Rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object {
                [pscustomobject]@{
                    Sid         = $_.IdentityReference.Value
                    Type        = "$($_.AccessControlType)"
                    Rights      = [int64]$_.FileSystemRights
                    InheritOnly = [bool]($_.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)
                }
            })
    }
}
# Authenticode status and the signer certificate's simple name (CN), or $null.
$script:BootstrapGetSigner = {
    param($Path)
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    $name = $null
    if ($sig.SignerCertificate) { $name = $sig.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) }
    [pscustomobject]@{ Status = "$($sig.Status)"; Name = $name }
}
# Runs choco and returns its exit code; stderr is not redirected, the caller sets Continue.
$script:BootstrapRunChoco = {
    param($ChocoExe, $ChocoArgs)
    & $ChocoExe @ChocoArgs | Out-Host
    [pscustomobject]@{ ExitCode = $LASTEXITCODE }
}
# Runs pwsh and returns its exit code as the only output.
$script:BootstrapRunPwsh = {
    param($PwshExe, $PwshArgs)
    & $PwshExe @PwshArgs | Out-Host
    $LASTEXITCODE
}
$script:BootstrapGetEnvPath = {
    param($Scope)
    [Environment]::GetEnvironmentVariable('Path', $Scope)
}

# Information stream, not the output stream: Invoke-Bootstrap's output is its exit code.
function Write-BootstrapMessage {
    param([string]$Message)
    Write-Information -MessageData $Message -InformationAction Continue
}

# Same rule as setup_windows.ps1's Update-SessionPath: empty entries could make Windows search the
# current directory, so they are dropped along with duplicates.
function Sync-BootstrapPath {
    $entries = @((& $script:BootstrapGetEnvPath 'Machine') -split ';') + @((& $script:BootstrapGetEnvPath 'User') -split ';')
    $env:Path = @($entries | Where-Object { $_ -and $_.Trim() } | Select-Object -Unique) -join ';'
}

# True when the file's Authenticode status is Valid and its signer is Chocolatey Software, Inc (either spelling).
function Test-BootstrapChocoSigned {
    param([string]$ChocoExe)
    $signer = & $script:BootstrapGetSigner $ChocoExe
    ($signer.Status -eq 'Valid') -and ($script:ChocolateySignerNames -ccontains $signer.Name)
}

# The access list Chocolatey's own Ensure-Permissions gives its root: owner Administrators, no inheritance from ProgramData,
# Administrators and SYSTEM full control, Users read and execute.
function New-BootstrapLockedDirectorySecurity {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory DirectorySecurity object and changes no system state; the New- verb is the .NET constructor convention.')]
    param()
    $admins = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $system = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
    $users = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $none = [Security.AccessControl.PropagationFlags]::None
    $allow = [Security.AccessControl.AccessControlType]::Allow
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetOwner($admins)
    $security.SetAccessRuleProtection($true, $false)
    foreach ($entry in @(
            @($admins, [Security.AccessControl.FileSystemRights]::FullControl),
            @($system, [Security.AccessControl.FileSystemRights]::FullControl),
            @($users, [Security.AccessControl.FileSystemRights]::ReadAndExecute))) {
        $security.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($entry[0], $entry[1], $inherit, $none, $allow)))
    }
    return $security
}

# Returns the first problem with one item (the root or anything under it), or $null: a link, a non-admin write right, a non-admin owner.
function Get-BootstrapChocoItemProblem {
    param([string]$ChocoRoot, [string]$Path, [int]$Attributes)
    if (($Attributes -band [int][IO.FileAttributes]::ReparsePoint) -ne 0) {
        return "Chocolatey folder $ChocoRoot holds a link at ${Path}: remove $ChocoRoot, then re-run"
    }
    $acl = & $script:BootstrapGetAcl $Path
    foreach ($rule in @($acl.Rules)) {
        if (($rule.Type -ne 'Allow') -or $rule.InheritOnly) { continue }
        if (($script:ChocolateyTrustedOwnerSids -contains $rule.Sid) -or (($rule.Rights -band $script:ChocolateyWriteRightsMask) -eq 0)) { continue }
        return "Chocolatey folder $ChocoRoot is writable by $($rule.Sid) at ${Path}: remove $ChocoRoot, then re-run"
    }
    if ($script:ChocolateyTrustedOwnerSids -notcontains $acl.Owner) {
        return "Chocolatey folder $ChocoRoot holds $Path owned by $($acl.Owner), not Administrators or SYSTEM: remove $ChocoRoot, then re-run"
    }
    return $null
}

# Returns the first problem found in the Chocolatey root or any item under it, or $null (also $null when nothing is there).
# The elevated installer and elevated choco runs load files from all over the tree (helpers, extensions, lib, the real
# choco.exe), so a non-admin who owns or can write any one of them could run code as Administrator. The walk lists one
# directory at a time and refuses a reparse point before descending, because a junction would lead it outside the tree.
# The contents of logs are log data, never executed, so they are skipped; the logs folder itself is checked.
# A read that throws (a path over 260 characters on 5.1, a denied folder) is itself a problem: it returns a
# could-not-be-checked refusal, never $null.
function Get-BootstrapChocoTreeProblem {
    param([string]$ChocoRoot)
    $path = $ChocoRoot
    # A read that throws (a path over 260 characters on 5.1, a denied folder) is a refusal, never an unhandled error.
    try {
        $rootAttributes = & $script:BootstrapGetRootAttributes $ChocoRoot
        if ($rootAttributes -eq -1) { return $null }
        $logs = Join-Path $ChocoRoot 'logs'
        $pending = New-Object 'System.Collections.Generic.Queue[object]'
        $pending.Enqueue([pscustomobject]@{ Path = $ChocoRoot; Attributes = $rootAttributes })
        while ($pending.Count -gt 0) {
            $item = $pending.Dequeue()
            $path = $item.Path
            $problem = Get-BootstrapChocoItemProblem -ChocoRoot $ChocoRoot -Path $item.Path -Attributes $item.Attributes
            if ($problem) { return $problem }
            $isDirectory = ($item.Attributes -band [int][IO.FileAttributes]::Directory) -ne 0
            if ((-not $isDirectory) -or ($item.Path -ieq $logs)) { continue }
            foreach ($child in @(& $script:BootstrapListChildren $item.Path)) { $pending.Enqueue($child) }
        }
    }
    catch {
        return "Chocolatey folder $ChocoRoot could not be checked at ${path}: $($_.Exception.Message); remove $ChocoRoot, then re-run"
    }
    return $null
}

# Returns the first of bin\choco.exe and the real <root>\choco.exe (bin\choco.exe is a shim that launches it) that is missing
# or not signed by Chocolatey Software, or $null when both are.
function Get-BootstrapChocoUnsignedPath {
    param([string]$ChocoRoot)
    foreach ($path in @((Join-Path (Join-Path $ChocoRoot 'bin') 'choco.exe'), (Join-Path $ChocoRoot 'choco.exe'))) {
        if (-not ((Test-Path -LiteralPath $path -PathType Leaf) -and (Test-BootstrapChocoSigned $path))) { return $path }
    }
    return $null
}

# Returns $null on success, or the exit code Invoke-Bootstrap must return.
function Install-BootstrapChocolatey {
    $chocoRoot = $script:BootstrapChocolateyInstall
    $chocoExe = Join-Path (Join-Path $chocoRoot 'bin') 'choco.exe'
    # Chocolatey's installer creates the root with ProgramData's inherited rights (Users may create folders) and locks it
    # afterwards, so create it locked first; this leaves a non-admin no window to plant files in it.
    try { $rootAbsent = (& $script:BootstrapGetRootAttributes $chocoRoot) -eq -1 }
    catch {
        Write-BootstrapMessage "Chocolatey folder $chocoRoot could not be checked at ${chocoRoot}: $($_.Exception.Message); remove $chocoRoot, then re-run"
        return 1
    }
    if ($rootAbsent) { & $script:BootstrapCreateLockedRoot $chocoRoot }
    $problem = Get-BootstrapChocoTreeProblem $chocoRoot
    if ($problem) {
        Write-BootstrapMessage $problem
        return 1
    }
    if (Test-Path -LiteralPath $chocoExe -PathType Leaf) {
        $unsigned = Get-BootstrapChocoUnsignedPath $chocoRoot
        if (-not $unsigned) { return $null }
        Write-BootstrapMessage "choco.exe at $unsigned is not signed by Chocolatey Software: remove $chocoRoot, then re-run"
        return 1
    }

    $work = Join-Path $script:BootstrapTempRoot ('chocolatey-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    try {
        $zip = Join-Path $work 'chocolatey.zip'
        $savedProgress = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try { & $script:BootstrapDownload $script:ChocolateyNupkgUrl $zip }
        finally { $ProgressPreference = $savedProgress }
        $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        if ($actual -ine $script:BootstrapChocolateySha256) {
            Write-BootstrapMessage "Chocolatey nupkg SHA256 mismatch: expected $($script:BootstrapChocolateySha256), got $actual"
            return 1
        }
        $expanded = Join-Path $work 'expanded'
        & $script:BootstrapExpand $zip $expanded
        $env:ChocolateyInstall = $chocoRoot
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        # Out-Host: the real script writes to the output stream, which would otherwise become this function's return value.
        try { & $script:BootstrapRunInstallScript (Join-Path (Join-Path $expanded 'tools') 'chocolateyInstall.ps1') | Out-Host }
        finally { $ErrorActionPreference = $previous }
        $lib = Join-Path (Join-Path $chocoRoot 'lib') 'chocolatey'
        New-Item -ItemType Directory -Force -Path $lib | Out-Null
        Copy-Item -LiteralPath $zip -Destination (Join-Path $lib 'chocolatey.nupkg') -Force
    }
    finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
    Sync-BootstrapPath
    $problem = Get-BootstrapChocoTreeProblem $chocoRoot
    if ($problem) { Write-BootstrapMessage $problem }
    if ($problem -or (Get-BootstrapChocoUnsignedPath $chocoRoot)) {
        Write-BootstrapMessage 'Chocolatey install failed'
        return 1
    }
    return $null
}

# Runs choco under a local Continue and returns its exit code.
function Invoke-BootstrapChoco {
    param([string]$ChocoExe, [string[]]$ChocoArgs)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { return (& $script:BootstrapRunChoco $ChocoExe $ChocoArgs).ExitCode }
    finally { $ErrorActionPreference = $previous }
}

# Returns $null on success, or the exit code Invoke-Bootstrap must return.
function Install-BootstrapPowerShell {
    $chocoExe = Join-Path (Join-Path $script:BootstrapChocolateyInstall 'bin') 'choco.exe'
    # The 0/3010/1641 triage below is the same as setup_windows.ps1's choco handling: change both together
    # (bootstrap.ps1 must stay standalone and 5.1-compatible, so it cannot share the code).
    $code = Invoke-BootstrapChoco $chocoExe @('install', 'powershell-core', '-y', '--params', '/USE_MU /ENABLE_MU')
    if ($code -eq 3010) {
        Write-BootstrapMessage 'reboot required'
    }
    elseif ($code -eq 1641) {
        Write-BootstrapMessage 'reboot required: restart in progress; re-run bootstrap.ps1 after it'
        return 1
    }
    elseif ($code -ne 0) {
        Write-BootstrapMessage "Failed to install powershell-core: exit $code"
        return 1
    }
    $code = Invoke-BootstrapChoco $chocoExe @('pin', 'add', '-n', 'powershell-core')
    if ($code -ne 0) {
        Write-BootstrapMessage "choco pin add -n powershell-core failed: exit $code"
        return 1
    }
    return $null
}

function Invoke-Bootstrap {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    if (-not (& $script:BootstrapIsElevated)) {
        Write-BootstrapMessage 'bootstrap.ps1 must run as Administrator'
        return 1
    }

    $userHome = $script:BootstrapUserProfile
    $gitExe = Join-Path (Join-Path (Join-Path $script:BootstrapProgramFiles 'Git') 'cmd') 'git.exe'
    $checkout = Join-Path (Join-Path (Join-Path $userHome 'git-repos') 'personal') 'dotfiles'
    $expectedRoot = Join-Path $checkout 'powershell'
    $actualRoot = "$($script:BootstrapRoot)".TrimEnd('\', '/')
    $hasGitDir = Test-Path -LiteralPath (Join-Path (Split-Path -Path $script:BootstrapRoot -Parent) '.git')
    if (($actualRoot -ine $expectedRoot) -or (-not $hasGitDir) -or (-not (Test-Path -LiteralPath $gitExe -PathType Leaf))) {
        Write-BootstrapMessage "bootstrap.ps1 must run from $expectedRoot, a clone of the dotfiles repo, with Git installed."
        Write-BootstrapMessage 'Install Git, then clone:'
        Write-BootstrapMessage '  winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements'
        Write-BootstrapMessage "  & `"$gitExe`" clone https://github.com/brujack/dotfiles.git `"$checkout`""
        return 1
    }

    $sshDir = Join-Path $userHome '.ssh'
    if (-not (Test-Path -LiteralPath $sshDir)) { New-Item -ItemType Directory -Force -Path $sshDir | Out-Null }
    $sshConfig = Join-Path $sshDir 'config'
    if (-not (Test-Path -LiteralPath $sshConfig)) {
        Copy-Item -LiteralPath (Join-Path (Join-Path (Split-Path -Path $script:BootstrapRoot -Parent) '.ssh') 'config') -Destination $sshConfig
    }

    # AppendAllText with ASCII: Windows PowerShell's Out-File writes UTF-16, which ssh cannot read.
    $knownHosts = Join-Path $sshDir 'known_hosts'
    $existing = @()
    if (Test-Path -LiteralPath $knownHosts) { $existing = @([IO.File]::ReadAllLines($knownHosts)) }
    if ($existing -cnotcontains $script:GitHubHostKeyLine) {
        [IO.File]::AppendAllText($knownHosts, "`n" + $script:GitHubHostKeyLine + "`n", [Text.Encoding]::ASCII)
    }

    # Git's bundled ssh by absolute path: a bare `ssh` is a PATH search in an elevated session (CWE-426).
    # git runs GIT_SSH_COMMAND through its sh, hence forward slashes and double quotes.
    $sshExe = Join-Path (Join-Path (Join-Path (Join-Path $script:BootstrapProgramFiles 'Git') 'usr') 'bin') 'ssh.exe'
    if (-not (Test-Path -LiteralPath $sshExe -PathType Leaf)) {
        Write-BootstrapMessage "Git's ssh not found at $sshExe"
        return 1
    }
    $savedSsh = $env:GIT_SSH_COMMAND
    $env:GIT_SSH_COMMAND = '"' + ($sshExe -replace '\\', '/') + '" -o BatchMode=yes'
    try { $result = & $script:BootstrapRunGit $gitExe @('ls-remote', 'git@github.com:brujack/ai-config', 'HEAD') }
    finally {
        $env:GIT_SSH_COMMAND = $savedSsh
    }
    if ($result.ExitCode -ne 0) {
        if ($result.Stderr) { Write-BootstrapMessage $result.Stderr }
        Write-BootstrapMessage 'GitHub SSH check failed: put the GitHub key, without a passphrase, at %USERPROFILE%\.ssh\github, then re-run'
        return 1
    }

    $rc = Install-BootstrapChocolatey
    if ($null -ne $rc) { return $rc }
    $rc = Install-BootstrapPowerShell
    if ($null -ne $rc) { return $rc }
    Sync-BootstrapPath

    $pwshExe = Join-Path (Join-Path (Join-Path $script:BootstrapProgramFiles 'PowerShell') '7') 'pwsh.exe'
    if (-not (Test-Path -LiteralPath $pwshExe -PathType Leaf)) {
        Write-BootstrapMessage "pwsh.exe not found at $pwshExe after installing powershell-core"
        return 1
    }
    $handoff = @('-NoProfile', '-File', (Join-Path $script:BootstrapRoot 'setup_windows.ps1'), '-setup')
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $code = & $script:BootstrapRunPwsh $pwshExe $handoff }
    finally { $ErrorActionPreference = $previous }
    return [int]$code
}

if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-Bootstrap) }
