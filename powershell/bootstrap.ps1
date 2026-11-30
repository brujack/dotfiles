# Fresh-box bootstrap for Windows PowerShell 5.1: checks the checkout and GitHub SSH access.
# Written for 5.1 syntax (no ??, ternary, && chains, -AsUTC or multi-segment Join-Path).

# Pinned GitHub ed25519 host key (from https://api.github.com/meta, 2026-11-30).
$script:GitHubHostKeyLine = 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'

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
# Runs git and returns its stderr text and exit code; the caller sets the error preference.
$script:BootstrapRunGit = {
    param($GitExe, $GitArgs)
    $ErrorActionPreference = 'Continue'
    $output = & $GitExe @GitArgs 2>&1
    $code = $LASTEXITCODE
    $stderr = (@($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })) -join "`n"
    [pscustomobject]@{ Stderr = $stderr; ExitCode = $code }
}

# Information stream, not the output stream: Invoke-Bootstrap's output is its exit code.
function Write-BootstrapMessage {
    param([string]$Message)
    Write-Information -MessageData $Message -InformationAction Continue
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

    $savedSsh = $env:GIT_SSH_COMMAND
    $env:GIT_SSH_COMMAND = 'ssh -o BatchMode=yes'
    try {
        $ErrorActionPreference = 'Continue'
        $result = & $script:BootstrapRunGit $gitExe @('ls-remote', 'git@github.com:brujack/ai-config', 'HEAD')
        $ErrorActionPreference = 'Stop'
    }
    finally {
        $env:GIT_SSH_COMMAND = $savedSsh
    }
    if ($result.ExitCode -ne 0) {
        if ($result.Stderr) { Write-BootstrapMessage $result.Stderr }
        Write-BootstrapMessage 'GitHub SSH check failed: put the GitHub key, without a passphrase, at %USERPROFILE%\.ssh\github, then re-run'
        return 1
    }

    # Task 9 continues here: Chocolatey, powershell-core and the setup_windows.ps1 hand-off.
    return 0
}

if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-Bootstrap) }
