BeforeAll {
  # Dot-sourcing must run nothing (the guard line); every effect then goes through a $script:
  # seam that each test points at TestDrive, so no test touches the real home, git or ssh (N5).
  $script:bootstrapPath = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'bootstrap.ps1'
  . $script:bootstrapPath
  # Runs Invoke-Bootstrap once; the messages are on the information stream, the exit code on output.
  function script:Invoke-Captured {
    $all = @(Invoke-Bootstrap 6>&1)
    [pscustomobject]@{
      Rc   = @($all | Where-Object { $_ -is [int] })[0]
      Text = (@($all | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) -join "`n")
    }
  }
  # The defaults, kept before BeforeEach replaces them with stubs.
  $script:realRunGit = $script:BootstrapRunGit
  $script:realIsElevated = $script:BootstrapIsElevated
  $script:hostLine = 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl'
}

Describe "Invoke-Bootstrap" {
  BeforeEach {
    $script:fakeHome = Join-Path $TestDrive ('home' + [guid]::NewGuid().ToString('N'))
    $script:pf = Join-Path $script:fakeHome 'pf'
    $checkout = Join-Path (Join-Path (Join-Path $script:fakeHome 'git-repos') 'personal') 'dotfiles'
    $script:psRoot = Join-Path $checkout 'powershell'
    New-Item -ItemType Directory -Force -Path $script:psRoot, (Join-Path $checkout '.git'), (Join-Path $checkout '.ssh') | Out-Null
    Set-Content -LiteralPath (Join-Path (Join-Path $checkout '.ssh') 'config') -Value 'tracked config'
    $gitDir = Join-Path (Join-Path $script:pf 'Git') 'cmd'
    New-Item -ItemType Directory -Force -Path $gitDir | Out-Null
    $script:gitExe = Join-Path $gitDir 'git.exe'
    Set-Content -LiteralPath $script:gitExe -Value 'x'
    $script:sshDir = Join-Path $script:fakeHome '.ssh'

    $script:BootstrapUserProfile = $script:fakeHome
    $script:BootstrapProgramFiles = $script:pf
    $script:BootstrapRoot = $script:psRoot
    $script:BootstrapIsElevated = { $true }
    $script:gitCalls = @()
    $script:gitResult = [pscustomobject]@{ Stderr = ''; ExitCode = 0 }
    $script:BootstrapRunGit = {
      param($GitExe, $GitArgs)
      $script:gitCalls += , @{ Exe = $GitExe; Args = @($GitArgs); Env = $env:GIT_SSH_COMMAND }
      $script:gitResult
    }
    $script:savedSsh = $env:GIT_SSH_COMMAND
    $env:GIT_SSH_COMMAND = 'preexisting'
  }
  AfterEach { $env:GIT_SSH_COMMAND = $script:savedSsh }

  It "refuses without elevation and touches nothing" {
    $script:BootstrapIsElevated = { $false }
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*Administrator*'
    Test-Path -LiteralPath $script:sshDir | Should -BeFalse
    $script:gitCalls | Should -HaveCount 0
  }

  It "refuses outside the expected checkout path and prints the winget and clone commands" {
    $script:BootstrapRoot = Join-Path $script:fakeHome 'elsewhere'
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements*'
    $r.Text | Should -BeLike '*git.exe" clone https://github.com/brujack/dotfiles.git*'
    Test-Path -LiteralPath $script:sshDir | Should -BeFalse
  }

  It "refuses when the checkout has no .git" {
    Remove-Item -Recurse -Force -LiteralPath (Join-Path (Split-Path $script:psRoot -Parent) '.git')
    (Invoke-Bootstrap 6>$null) | Should -Be 1
    Test-Path -LiteralPath $script:sshDir | Should -BeFalse
  }

  It "refuses when git.exe is missing" {
    Remove-Item -LiteralPath $script:gitExe
    (Invoke-Bootstrap 6>$null) | Should -Be 1
    Test-Path -LiteralPath $script:sshDir | Should -BeFalse
  }

  It "copies the tracked ssh config when absent" {
    Invoke-Bootstrap 6>$null | Out-Null
    (Get-Content -LiteralPath (Join-Path $script:sshDir 'config') -Raw).Trim() | Should -Be 'tracked config'
  }

  It "never overwrites an existing ssh config" {
    New-Item -ItemType Directory -Force -Path $script:sshDir | Out-Null
    Set-Content -LiteralPath (Join-Path $script:sshDir 'config') -Value 'mine'
    Invoke-Bootstrap 6>$null | Out-Null
    (Get-Content -LiteralPath (Join-Path $script:sshDir 'config') -Raw).Trim() | Should -Be 'mine'
  }

  It "appends the pinned host key as ASCII with a leading newline, once" {
    Invoke-Bootstrap 6>$null | Out-Null
    Invoke-Bootstrap 6>$null | Out-Null
    $path = Join-Path $script:sshDir 'known_hosts'
    $bytes = [IO.File]::ReadAllBytes($path)
    $bytes[0] | Should -Be 10
    ($bytes | Where-Object { $_ -gt 127 }) | Should -BeNullOrEmpty
    $bytes -contains 0 | Should -BeFalse
    @([IO.File]::ReadAllLines($path) | Where-Object { $_ -eq $script:hostLine }) | Should -HaveCount 1
  }

  It "keeps other known_hosts lines and appends after them" {
    New-Item -ItemType Directory -Force -Path $script:sshDir | Out-Null
    Set-Content -LiteralPath (Join-Path $script:sshDir 'known_hosts') -Value 'other ssh-ed25519 AAAA'
    Invoke-Bootstrap 6>$null | Out-Null
    $lines = [IO.File]::ReadAllLines((Join-Path $script:sshDir 'known_hosts'))
    $lines | Should -Contain 'other ssh-ed25519 AAAA'
    $lines | Should -Contain $script:hostLine
  }

  It "runs git ls-remote by full path with BatchMode ssh and restores the environment" {
    (Invoke-Bootstrap 6>$null) | Should -Be 0
    $script:gitCalls | Should -HaveCount 1
    $script:gitCalls[0].Exe | Should -Be $script:gitExe
    $script:gitCalls[0].Args | Should -Be @('ls-remote', 'git@github.com:brujack/ai-config', 'HEAD')
    $script:gitCalls[0].Env | Should -Be 'ssh -o BatchMode=yes'
    $env:GIT_SSH_COMMAND | Should -Be 'preexisting'
  }

  It "prints ssh stderr and refuses with the R10 message on a non-zero ls-remote" {
    $script:gitResult = [pscustomobject]@{ Stderr = 'Permission denied (publickey).'; ExitCode = 128 }
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*Permission denied (publickey).*'
    $r.Text | Should -BeLike '*GitHub SSH check failed: put the GitHub key, without a passphrase, at*\.ssh\github, then re-run*'
    $env:GIT_SSH_COMMAND | Should -Be 'preexisting'
  }
}

Describe "default seams" {
  It "the git runner returns stderr text and the exit code" {
    $pwshExe = (Get-Process -Id $PID).Path
    $r = & $script:realRunGit $pwshExe @('-NoProfile', '-Command', '[Console]::Error.WriteLine(''boom''); exit 3')
    $r.ExitCode | Should -Be 3
    $r.Stderr | Should -BeLike '*boom*'
  }

  It "the default elevation seam is true off Windows and a boolean on it" {
    $elevated = & $script:realIsElevated
    $elevated | Should -BeOfType [bool]
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { $elevated | Should -BeTrue }
  }

  It "dot-sourcing runs nothing" {
    $r = & (Get-Process -Id $PID).Path -NoProfile -Command ". '$script:bootstrapPath'; 'ok'"
    $r | Should -Be 'ok'
  }
}
