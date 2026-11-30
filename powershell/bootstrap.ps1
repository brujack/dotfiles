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
# trusted only after the link, owner, write-access and Authenticode checks in Install-BootstrapChocolatey.
$script:BootstrapChocolateyInstall = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'chocolatey'
$script:BootstrapChocolateySha256 = $script:ChocolateyNupkgSha256
# Simple name (CN) of the certificate that signs choco.exe, measured on the pinned 2.7.5 release.
$script:ChocolateySignerName = 'Chocolatey Software, Inc'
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
# File attributes of a path; a reparse point (junction or symlink) would make the owner check read its target.
$script:BootstrapGetAttributes = {
    param($Path)
    (Get-Item -LiteralPath $Path -Force).Attributes
}
# Owner SID and access rules (inherited ones included) of a path, as plain objects.
$script:BootstrapGetAcl = {
    param($Path)
    $acl = Get-Acl -LiteralPath $Path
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

# True when the file's Authenticode status is Valid and its signer is Chocolatey Software, Inc.
function Test-BootstrapChocoSigned {
    param([string]$ChocoExe)
    $signer = & $script:BootstrapGetSigner $ChocoExe
    ($signer.Status -eq 'Valid') -and ($signer.Name -ceq $script:ChocolateySignerName)
}

# Returns the first problem found with the Chocolatey root, its bin folder or choco.exe (each only when present), or $null.
# Owner alone proves nothing: an admin-owned root can still inherit ProgramData's rule letting Users create files.
function Get-BootstrapChocoTreeProblem {
    param([string]$ChocoRoot)
    $chocoBin = Join-Path $ChocoRoot 'bin'
    foreach ($path in @($ChocoRoot, $chocoBin, (Join-Path $chocoBin 'choco.exe'))) {
        if (-not (Test-Path -LiteralPath $path)) { continue }
        if ((& $script:BootstrapGetAttributes $path) -band [IO.FileAttributes]::ReparsePoint) {
            return "Chocolatey folder $ChocoRoot holds a link at ${path}: remove $ChocoRoot, then re-run"
        }
        $acl = & $script:BootstrapGetAcl $path
        foreach ($rule in @($acl.Rules)) {
            if (($rule.Type -ne 'Allow') -or $rule.InheritOnly) { continue }
            if (($script:ChocolateyTrustedOwnerSids -contains $rule.Sid) -or (($rule.Rights -band $script:ChocolateyWriteRightsMask) -eq 0)) { continue }
            return "Chocolatey folder $ChocoRoot is writable by $($rule.Sid) at ${path}: remove $ChocoRoot, then re-run"
        }
        if (($path -eq $ChocoRoot) -and ($script:ChocolateyTrustedOwnerSids -notcontains $acl.Owner)) {
            return "Chocolatey folder $ChocoRoot is owned by $($acl.Owner), not Administrators or SYSTEM: remove it, then re-run"
        }
    }
    return $null
}

# Returns $null on success, or the exit code Invoke-Bootstrap must return.
function Install-BootstrapChocolatey {
    $chocoRoot = $script:BootstrapChocolateyInstall
    $chocoExe = Join-Path (Join-Path $chocoRoot 'bin') 'choco.exe'
    $problem = Get-BootstrapChocoTreeProblem $chocoRoot
    if ($problem) {
        Write-BootstrapMessage $problem
        return 1
    }
    if (Test-Path -LiteralPath $chocoExe -PathType Leaf) {
        if (Test-BootstrapChocoSigned $chocoExe) { return $null }
        Write-BootstrapMessage "choco.exe at $chocoExe is not signed by Chocolatey Software: remove $chocoRoot, then re-run"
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
    if ($problem -or -not ((Test-Path -LiteralPath $chocoExe -PathType Leaf) -and (Test-BootstrapChocoSigned $chocoExe))) {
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
