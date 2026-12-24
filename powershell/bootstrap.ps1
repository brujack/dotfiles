# Fresh-box bootstrap for Windows PowerShell 5.1: checks the checkout, creates and verifies per-machine github and fleet ssh keys, checks GitHub SSH access, installs Chocolatey and pwsh, hands off to setup.
# Written for 5.1 syntax (no ??, ternary, && chains, -AsUTC or multi-segment Join-Path).

# Pinned GitHub RSA host key (from https://api.github.com/meta, 2026-12-23). The .ssh/config copied below accepts only RSA
# from github.com; keep this line equal to the github.com line in .ssh/known_hosts_fleet, which setup copies later.
$script:GitHubHostKeyLine = 'github.com ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk='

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

# Runs ssh-keygen and returns its output and exit code. Windows PowerShell 5.1 drops an empty-string argument to a native
# command, so callers pass the two-character string '""' for -N and -P: under 5.1 and under Legacy passing it reaches
# ssh-keygen as an empty argv entry, whereas pwsh's default mode would deliver two literal quotes and encrypt the key.
# Legacy is therefore set here, in the scriptblock's own scope, so a caller running under pwsh gets the same argv.
$script:BootstrapRunKeygen = {
    param($KeygenExe, $KeygenArgs)
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandArgumentPassing = 'Legacy'
    $PSNativeCommandUseErrorActionPreference = $false
    $output = & $KeygenExe @KeygenArgs 2>&1
    $code = $LASTEXITCODE
    [pscustomobject]@{ Output = (@($output | ForEach-Object { [string]$_ }) -join "`n"); ExitCode = $code }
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

# The machine name used in key comments and registry files: the computer name in lower case plus -win, so the
# Windows side of a dual-boot or WSL box never collides with WSL's own registry entries.
function Get-BootstrapSshKeyName {
    "$($env:COMPUTERNAME.ToLowerInvariant())-win"
}

# The cipher name of an openssh-key-v1 private key file, read in PowerShell with no native call, so an encrypted
# key (aes256-ctr) is caught independently of how an argument reached ssh-keygen. Same parse as setup_windows.ps1's
# Get-SshKeyFileCipher (bootstrap.ps1 must stay standalone, so it cannot share the code): change both together.
function Get-BootstrapSshKeyCipher {
    param([Parameter(Mandatory)][string]$Path)
    $notOpenSsh = "$Path is not an openssh-key-v1 key"
    $lines = @(Get-Content -LiteralPath $Path)
    $begin = [array]::IndexOf($lines, ('-----BEGIN OPENSSH ' + 'PRIVATE KEY-----'))
    $end = [array]::IndexOf($lines, ('-----END OPENSSH ' + 'PRIVATE KEY-----'))
    if ($begin -lt 0 -or $end -le $begin) { throw $notOpenSsh }
    try {
        $bytes = [Convert]::FromBase64String((@($lines[($begin + 1)..($end - 1)]) -join '').Trim())
    }
    catch [System.FormatException] {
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

# The first two fields (type and base64 body) of a .pub line, comment ignored; $null when absent.
function Get-BootstrapSshPublicKeyIdentity {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $fields = @(($Text.Trim() -split '\s+') | Where-Object { $_ })
    if ($fields.Count -lt 2) { return $null }
    "$($fields[0]) $($fields[1])"
}

# The command, run from the root of the WSL dotfiles checkout, that registers a purpose's public key. WSL resolves
# the drive and any space in the profile name; install -m 644 because drvfs files read as 0777 and cp would give
# git mode 100755 where every registry file is 100644.
function Get-BootstrapSshInstallLine {
    param(
        [Parameter(Mandatory)][string]$Purpose,
        [Parameter(Mandatory)][string]$Name
    )
    # Single quotes in the profile path are closed, escaped and reopened so the printed line stays one shell word.
    $profilePath = $script:BootstrapUserProfile -replace "'", "'\''"
    "install -m 644 `"`$(wslpath -u '$profilePath')/.ssh/${Purpose}_rsa.pub`" keys/ssh/$Name.$Purpose.pub"
}

# The rotation text, used both when the key is absent but registered and when the registry file holds another key.
function Get-BootstrapSshRotationMessage {
    param(
        [Parameter(Mandatory)][string]$Purpose,
        [Parameter(Mandatory)][string]$Name
    )
    $registered = "keys/ssh/$Name.$Purpose.pub"
    $githubStep = ''
    if ($Purpose -eq 'github') { $githubStep = ' delete the old key at https://github.com/settings/keys,' }
    "$registered already exists; not generating; to rotate: git rm and commit $registered from a Linux or WSL checkout, git pull this checkout,$githubStep then re-run"
}

# Runs the per-purpose rules for one of github or fleet and never throws: the result's Error carries the failure so
# the other purpose still runs. Never overwrites, rewrites or deletes a key or .pub, and never writes under
# $Registry. Same rules as setup_windows.ps1's Invoke-SshUserKeyPurpose; '""' is bootstrap's empty-passphrase form.
function Invoke-BootstrapSshKeyPurpose {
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
    $keygen = Join-Path (Join-Path (Join-Path (Join-Path $script:BootstrapProgramFiles 'Git') 'usr') 'bin') 'ssh-keygen.exe'
    try {
        $generated = $false
        if (-not (Test-Path -LiteralPath $key)) {
            if (Test-Path -LiteralPath $registered) { throw (Get-BootstrapSshRotationMessage -Purpose $Purpose -Name $Name) }
            if (Test-Path -LiteralPath $pub) { throw "$pub exists without its private key; move it aside, then re-run" }
            $comment = "bruce@$Name $Purpose $(Get-Date -Format 'yyyy-MM-dd')"
            $made = & $script:BootstrapRunKeygen $keygen @('-q', '-t', 'rsa', '-b', '4096', '-N', '""', '-f', $key, '-C', $comment)
            if ($made.ExitCode -ne 0) { throw "ssh-keygen could not generate ${key}: $($made.Output)" }
            $generated = $true
        }
        $cipher = Get-BootstrapSshKeyCipher -Path $key
        if ($cipher -ne 'none') {
            throw "$key is encrypted (cipher $cipher); delete it and its .pub by hand, rotate keys/ssh/$Name.$Purpose.pub, then re-run"
        }
        $mismatch = "$pub is missing or does not match its private key; rewrite it with ssh-keygen -y -f $key, then re-run"
        $derived = & $script:BootstrapRunKeygen $keygen @('-y', '-P', '""', '-f', $key)
        if ($derived.ExitCode -ne 0) { throw $mismatch }
        # ssh-keygen may print a warning on stderr before the key; take the first line that is a public key.
        $keyLine = @(([string]$derived.Output -split "`n") | Where-Object { $_ -match '^(ssh-|ecdsa-|sk-)' })
        $derivedId = $null
        if ($keyLine.Count -gt 0) { $derivedId = Get-BootstrapSshPublicKeyIdentity -Text $keyLine[0] }
        $pubLine = ''
        if (Test-Path -LiteralPath $pub) { $pubLine = [string](@(Get-Content -LiteralPath $pub -TotalCount 1)[0]) }
        if ($null -eq $derivedId -or $derivedId -ne (Get-BootstrapSshPublicKeyIdentity -Text $pubLine)) { throw $mismatch }
        $registeredExists = Test-Path -LiteralPath $registered
        if ($registeredExists) {
            $registeredLine = [string](@(Get-Content -LiteralPath $registered -TotalCount 1)[0])
            if ($derivedId -ne (Get-BootstrapSshPublicKeyIdentity -Text $registeredLine)) {
                throw (Get-BootstrapSshRotationMessage -Purpose $Purpose -Name $Name)
            }
        }
        $result.Generated = $generated
        $result.PubLine = $pubLine.Trim()
        $result.Ok = $true
        if (-not $registeredExists) {
            Write-BootstrapMessage $result.PubLine
            Write-BootstrapMessage (Get-BootstrapSshInstallLine -Purpose $Purpose -Name $Name)
        }
    }
    catch {
        $result.Error = $_.Exception.Message
    }
    $result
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

    # Per-machine keys for both purposes; a failed purpose does not stop the other, and any failure ends the run
    # before the ls-remote check that would otherwise report a missing key as a GitHub refusal.
    $keyName = Get-BootstrapSshKeyName
    $registry = Join-Path (Join-Path (Split-Path -Path $script:BootstrapRoot -Parent) 'keys') 'ssh'
    $keyFailures = @()
    $githubGenerated = $false
    foreach ($purpose in @('github', 'fleet')) {
        $keyResult = Invoke-BootstrapSshKeyPurpose -Purpose $purpose -Name $keyName -SshDir $sshDir -Registry $registry
        if ($keyResult.Error) { $keyFailures += $keyResult.Error }
        elseif ($purpose -eq 'github' -and $keyResult.Generated) { $githubGenerated = $true }
    }
    if ($githubGenerated) {
        Write-BootstrapMessage 'Register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run bootstrap.ps1'
    }
    if ($keyFailures.Count -gt 0) {
        foreach ($failure in $keyFailures) { Write-BootstrapMessage $failure }
        return 1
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
        Write-BootstrapMessage 'GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run'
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
