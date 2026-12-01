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
      RcCount = @($all | Where-Object { $_ -is [int] }).Count
      Text = (@($all | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) -join "`n")
    }
  }
  function script:New-Rule {
    param([string]$Sid, [int64]$Rights, [string]$Type = 'Allow', [bool]$InheritOnly = $false)
    [pscustomobject]@{ Sid = $Sid; Type = $Type; Rights = $Rights; InheritOnly = $InheritOnly }
  }
  function script:New-Acl {
    param([string]$Owner = 'S-1-5-32-544', $Rules)
    [pscustomobject]@{ Owner = $Owner; Rules = @($Rules) }
  }
  # The defaults, kept before BeforeEach replaces them with stubs.
  $script:realRunGit = $script:BootstrapRunGit
  $script:realIsElevated = $script:BootstrapIsElevated
  $script:realDownload = $script:BootstrapDownload
  $script:realExpand = $script:BootstrapExpand
  $script:realRunInstallScript = $script:BootstrapRunInstallScript
  $script:realRunChoco = $script:BootstrapRunChoco
  $script:realRunPwsh = $script:BootstrapRunPwsh
  $script:realGetEnvPath = $script:BootstrapGetEnvPath
  $script:realGetRootAttributes = $script:BootstrapGetRootAttributes
  $script:realListChildren = $script:BootstrapListChildren
  $script:realCreateLockedRoot = $script:BootstrapCreateLockedRoot
  $script:realGetAcl = $script:BootstrapGetAcl
  $script:realGetSigner = $script:BootstrapGetSigner
  $script:realChocoSha = $script:BootstrapChocolateySha256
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
    $sshBin = Join-Path (Join-Path (Join-Path $script:pf 'Git') 'usr') 'bin'
    New-Item -ItemType Directory -Force -Path $sshBin | Out-Null
    $script:sshExe = Join-Path $sshBin 'ssh.exe'
    Set-Content -LiteralPath $script:sshExe -Value 'x'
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

    # Chocolatey and pwsh are present by default; each test removes what it wants absent. Every
    # effect is a stub that records its call, so nothing downloads, installs or runs.
    # A genuine Chocolatey 2.7.5 tree: root, bin, bin\choco.exe, <root>\choco.exe (the real binary the bin shim launches),
    # helpers, lib and logs with one log file.
    $script:chocoRoot = Join-Path $script:fakeHome 'choco'
    foreach ($d in @('bin', 'helpers', 'lib', 'logs')) { New-Item -ItemType Directory -Force -Path (Join-Path $script:chocoRoot $d) | Out-Null }
    $script:chocoExe = Join-Path (Join-Path $script:chocoRoot 'bin') 'choco.exe'
    $script:chocoRealExe = Join-Path $script:chocoRoot 'choco.exe'
    $script:helperFile = Join-Path (Join-Path $script:chocoRoot 'helpers') 'chocolateyInstaller.psm1'
    $script:logsDir = Join-Path $script:chocoRoot 'logs'
    $script:logFile = Join-Path $script:logsDir 'chocolatey.log'
    foreach ($f in @($script:chocoExe, $script:chocoRealExe, $script:helperFile, $script:logFile)) { Set-Content -LiteralPath $f -Value 'x' }
    $script:pwshDir = Join-Path (Join-Path $script:pf 'PowerShell') '7'
    New-Item -ItemType Directory -Force -Path $script:pwshDir | Out-Null
    $script:pwshExe = Join-Path $script:pwshDir 'pwsh.exe'
    Set-Content -LiteralPath $script:pwshExe -Value 'x'
    $script:BootstrapChocolateyInstall = $script:chocoRoot
    $script:BootstrapTempRoot = Join-Path $script:fakeHome 'tmp'
    New-Item -ItemType Directory -Force -Path $script:BootstrapTempRoot | Out-Null
    $script:nupkgBytes = [Text.Encoding]::ASCII.GetBytes('fake nupkg')
    $script:BootstrapChocolateySha256 = (Get-FileHash -InputStream ([IO.MemoryStream]::new($script:nupkgBytes)) -Algorithm SHA256).Hash
    $script:downloads = @()
    $script:events = @()
    $script:BootstrapDownload = {
      param($Uri, $OutFile)
      $script:events += 'download'
      $script:downloads += , @{ Uri = $Uri; OutFile = $OutFile; Progress = $ProgressPreference }
      [IO.File]::WriteAllBytes($OutFile, $script:nupkgBytes)
    }
    $script:expands = @()
    $script:BootstrapExpand = {
      param($Path, $Destination)
      $script:expands += , @{ Path = $Path; Destination = $Destination }
      New-Item -ItemType Directory -Force -Path (Join-Path $Destination 'tools') | Out-Null
    }
    $script:installScripts = @()
    $script:BootstrapRunInstallScript = {
      param($ScriptPath)
      $script:installScripts += $ScriptPath
      $script:events += 'install'
      New-Item -ItemType Directory -Force -Path (Join-Path $script:chocoRoot 'bin') | Out-Null
      Set-Content -LiteralPath (Join-Path (Join-Path $script:chocoRoot 'bin') 'choco.exe') -Value 'x'
      Set-Content -LiteralPath (Join-Path $script:chocoRoot 'choco.exe') -Value 'x'
    }
    $script:chocoCalls = @()
    $script:chocoCodes = @{ install = 0; pin = 0 }
    $script:BootstrapRunChoco = {
      param($ChocoExe, $ChocoArgs)
      $script:chocoCalls += , @{ Exe = $ChocoExe; Args = @($ChocoArgs) }
      [pscustomobject]@{ ExitCode = $script:chocoCodes[$ChocoArgs[0]] }
    }
    $script:pwshCalls = @()
    $script:pwshCode = 0
    $script:BootstrapRunPwsh = {
      param($PwshExe, $PwshArgs)
      $script:pwshCalls += , @{ Exe = $PwshExe; Args = @($PwshArgs) }
      $script:pwshCode
    }
    # Trust seams default to a good admin-owned, Chocolatey-signed root; no test reads a real ACL or signature.
    # The genuine Chocolatey 2.7.5 Ensure-Permissions result: owner Administrators; Allow FullControl (2032127) for
    # Administrators and SYSTEM; Allow ReadAndExecute (1179817) for Users; no inheritance.
    $script:genuineRules = @(
      (New-Rule 'S-1-5-32-544' 2032127), (New-Rule 'S-1-5-18' 2032127), (New-Rule 'S-1-5-32-545' 1179817))
    $script:acl = New-Acl -Rules $script:genuineRules
    # logs is log data: its own Users entry is inherit-only, and the log file inherits a Users write right that must be skipped.
    $script:aclByPath = @{
      $script:logsDir = (New-Acl -Rules ($script:genuineRules + (New-Rule 'S-1-5-32-545' 1245631 'Allow' $true)))
      $script:logFile = (New-Acl -Rules ($script:genuineRules + (New-Rule 'S-1-5-32-545' 1245631)))
    }
    $script:attributesByPath = @{}
    $script:createdRoots = @()
    $script:listedDirs = @()
    $script:signer = [pscustomobject]@{ Status = 'Valid'; Name = 'Chocolatey Software, Inc' }
    $script:signerCalls = @()
    # The real probe and listing run on the TestDrive tree; the override map injects reparse attributes at chosen paths.
    $script:BootstrapGetRootAttributes = {
      param($Path)
      if ($script:attributesByPath.ContainsKey($Path)) { return [int]$script:attributesByPath[$Path] }
      & $script:realGetRootAttributes $Path
    }
    $script:BootstrapListChildren = {
      param($Dir)
      $script:events += 'list'
      $script:listedDirs += $Dir
      foreach ($child in @(& $script:realListChildren $Dir)) {
        if ($script:attributesByPath.ContainsKey($child.Path)) { $child.Attributes = [int]$script:attributesByPath[$child.Path] }
        $child
      }
    }
    $script:BootstrapCreateLockedRoot = {
      param($Path)
      $script:events += "create:$Path"
      $script:createdRoots += $Path
      New-Item -ItemType Directory -Force -Path $Path | Out-Null
    }
    $script:BootstrapGetAcl = {
      param($Path)
      if ($script:aclByPath.ContainsKey($Path)) { $script:aclByPath[$Path] } else { $script:acl }
    }
    $script:BootstrapGetSigner = {
      param($Path)
      $script:signerCalls += $Path
      $script:signer
    }
    $script:BootstrapGetEnvPath = {
      param($Scope)
      if ($Scope -eq 'Machine') { 'C:\m;;C:\shared' } else { 'C:\u;C:\shared;' }
    }
    $script:savedPath = $env:Path
    $script:savedChoco = $env:ChocolateyInstall
  }
  AfterEach {
    $env:GIT_SSH_COMMAND = $script:savedSsh
    $env:Path = $script:savedPath
    $env:ChocolateyInstall = $script:savedChoco
  }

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
    $script:gitCalls[0].Env | Should -Be ('"' + ($script:sshExe -replace '\\', '/') + '" -o BatchMode=yes')
    $script:gitCalls[0].Env | Should -Not -BeLike 'ssh *'
    $env:GIT_SSH_COMMAND | Should -Be 'preexisting'
  }

  It "refuses when git's bundled ssh.exe is missing and runs no git" {
    Remove-Item -LiteralPath $script:sshExe
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike "*Git's ssh not found at $($script:sshExe)*"
    $script:gitCalls | Should -HaveCount 0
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

  It "skips the Chocolatey download when choco.exe exists" {
    (Invoke-Bootstrap 6>$null) | Should -Be 0
    $script:downloads | Should -HaveCount 0
    $script:installScripts | Should -HaveCount 0
  }

  Context "choco.exe absent" {
    BeforeEach { Remove-Item -LiteralPath $script:chocoExe }

    It "downloads the pinned nupkg as chocolatey.zip quietly, extracts it and runs its install script" {
      (Invoke-Bootstrap 6>$null) | Should -Be 0
      $script:downloads | Should -HaveCount 1
      $script:downloads[0].Uri | Should -Be 'https://community.chocolatey.org/api/v2/package/chocolatey/2.7.5'
      (Split-Path -Leaf $script:downloads[0].OutFile) | Should -Be 'chocolatey.zip'
      $script:downloads[0].Progress | Should -Be 'SilentlyContinue'
      $script:expands | Should -HaveCount 1
      $script:expands[0].Path | Should -Be $script:downloads[0].OutFile
      $script:installScripts | Should -HaveCount 1
      $script:installScripts[0] | Should -Be (Join-Path (Join-Path $script:expands[0].Destination 'tools') 'chocolateyInstall.ps1')
      $env:ChocolateyInstall | Should -Be $script:chocoRoot
    }

    It "copies the nupkg to lib\chocolatey\chocolatey.nupkg" {
      Invoke-Bootstrap 6>$null | Out-Null
      $lib = Join-Path (Join-Path (Join-Path $script:chocoRoot 'lib') 'chocolatey') 'chocolatey.nupkg'
      [IO.File]::ReadAllBytes($lib) | Should -Be $script:nupkgBytes
    }

    It "stops on a hash mismatch, printing both hashes and running nothing" {
      $script:BootstrapChocolateySha256 = 'ABCD'
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike '*ABCD*'
      $r.Text | Should -BeLike ('*' + (Get-FileHash -InputStream ([IO.MemoryStream]::new($script:nupkgBytes)) -Algorithm SHA256).Hash + '*')
      $script:expands | Should -HaveCount 0
      $script:installScripts | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
    }

    It "stops with 'Chocolatey install failed' when choco.exe is still absent" {
      $script:BootstrapRunInstallScript = { param($ScriptPath) }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike '*Chocolatey install failed*'
      $script:chocoCalls | Should -HaveCount 0
    }

    It "ignores strings the install script writes to the output stream and goes on to install powershell-core" {
      $script:pwshCode = 9
      $script:BootstrapRunInstallScript = {
        param($ScriptPath)
        Write-Output 'We are setting up the Chocolatey package repository.'
        New-Item -ItemType Directory -Force -Path (Join-Path $script:chocoRoot 'bin') | Out-Null
        Set-Content -LiteralPath (Join-Path (Join-Path $script:chocoRoot 'bin') 'choco.exe') -Value 'x'
      }
      $all = @(Invoke-Bootstrap 6>&1)
      @($all | Where-Object { $_ -is [int] }) | Should -HaveCount 1
      @($all | Where-Object { $_ -isnot [int] -and $_ -isnot [System.Management.Automation.InformationRecord] }) | Should -HaveCount 0
      @($all | Where-Object { $_ -is [int] })[0] | Should -Be 9
      $script:chocoCalls | Should -HaveCount 2
      $script:chocoCalls[0].Args[1] | Should -Be 'powershell-core'
      $script:pwshCalls | Should -HaveCount 1
    }

    It "survives the real install-script seam running a script that writes to the output stream" {
      $script:pwshCode = 9
      $script:BootstrapRunInstallScript = $script:realRunInstallScript
      $script:BootstrapExpand = {
        param($Path, $Destination)
        $tools = Join-Path $Destination 'tools'
        New-Item -ItemType Directory -Force -Path $tools | Out-Null
        $bin = Join-Path $script:chocoRoot 'bin'
        Set-Content -LiteralPath (Join-Path $tools 'chocolateyInstall.ps1') -Value @(
          "Write-Output 'We are setting up the Chocolatey package repository.'",
          "New-Item -ItemType Directory -Force -Path '$bin' | Out-Null",
          "Set-Content -LiteralPath '$(Join-Path $bin 'choco.exe')' -Value x")
      }
      $r = Invoke-Captured
      $r.RcCount | Should -Be 1
      $r.Rc | Should -Be 9
      $script:chocoCalls | Should -HaveCount 2
      $script:pwshCalls | Should -HaveCount 1
    }

    It "reloads PATH after the install, dropping empty entries and duplicates" {
      $env:Path = 'C:\old'
      Invoke-Bootstrap 6>$null | Out-Null
      $env:Path | Should -Be 'C:\m;C:\shared;C:\u'
    }
  }

  Context "Chocolatey trust checks" {
    It "passes the genuine Chocolatey tree and skips the install" {
      $r = Invoke-Captured
      $r.RcCount | Should -Be 1
      $r.Rc | Should -Be 0
      $script:downloads | Should -HaveCount 0
      $script:createdRoots | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 2
    }

    It "checks every item of the tree once and skips the contents of logs" {
      $script:aclReads = @()
      $script:BootstrapGetAcl = { param($Path) $script:aclReads += $Path; $script:acl }
      (Invoke-Bootstrap 6>$null) | Should -Be 0
      $expected = @($script:chocoRoot, (Split-Path $script:chocoExe -Parent), $script:chocoExe, $script:chocoRealExe,
        (Split-Path $script:helperFile -Parent), $script:helperFile, (Join-Path $script:chocoRoot 'lib'), $script:logsDir)
      @($script:aclReads | Sort-Object) | Should -Be @($expected | Sort-Object)
      $script:listedDirs | Should -Not -Contain $script:logsDir
    }

    It "refuses with the path and error when reading a child's rules or listing throws" -ForEach @(
      @{ seam = 'BootstrapGetAcl' }
      @{ seam = 'BootstrapListChildren' }
    ) {
      $bad = $script:helperFile
      if ($seam -eq 'BootstrapListChildren') { $bad = Split-Path $script:helperFile -Parent }
      $script:failPath = $bad
      $script:BootstrapGetAcl = { param($Path) if ($Path -eq $script:failPath) { throw 'path too long' }; $script:acl }
      if ($seam -eq 'BootstrapListChildren') {
        $script:BootstrapListChildren = {
          param($Dir)
          if ($Dir -eq $script:failPath) { throw 'path too long' }
          @(& $script:realListChildren $Dir)
        }
        $script:BootstrapGetAcl = { param($Path) $script:acl }
      }
      $r = Invoke-Captured
      $r.RcCount | Should -Be 1
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) could not be checked at $($script:failPath): path too long; remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
    }

    It "refuses when the root itself cannot be read" {
      $script:BootstrapGetRootAttributes = { param($Path) throw 'access denied' }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) could not be checked at $($script:chocoRoot): access denied; remove $($script:chocoRoot), then re-run*"
      $script:createdRoots | Should -HaveCount 0
      $script:downloads | Should -HaveCount 0
    }

    It "refuses a link as the Chocolatey root, running nothing and downloading nothing" {
      $script:attributesByPath[$script:chocoRoot] = [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) holds a link at $($script:chocoRoot): remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
      $script:listedDirs | Should -HaveCount 0
    }

    It "refuses a dangling link as the root, creating nothing and downloading nothing" {
      Remove-Item -LiteralPath $script:chocoRoot -Recurse -Force
      Test-Path -LiteralPath $script:chocoRoot | Should -BeFalse
      $script:attributesByPath[$script:chocoRoot] = [IO.FileAttributes]::ReparsePoint
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) holds a link at $($script:chocoRoot): remove $($script:chocoRoot), then re-run*"
      $script:createdRoots | Should -HaveCount 0
      $script:downloads | Should -HaveCount 0
      $script:installScripts | Should -HaveCount 0
    }

    It "refuses a root owned by a user SID, running nothing and downloading nothing" {
      $script:acl = New-Acl -Owner 'S-1-5-21-1-2-3-1001' -Rules $script:genuineRules
      Remove-Item -LiteralPath $script:chocoExe
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) holds $($script:chocoRoot) owned by S-1-5-21-1-2-3-1001, not Administrators or SYSTEM: remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:installScripts | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
      $script:signerCalls | Should -HaveCount 0
    }

    It "refuses a helpers folder owned by a user SID" {
      $helpers = Split-Path $script:helperFile -Parent
      $script:aclByPath[$helpers] = New-Acl -Owner 'S-1-5-21-1-2-3-1001' -Rules $script:genuineRules
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) holds $helpers owned by S-1-5-21-1-2-3-1001, not Administrators or SYSTEM: remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
    }

    It "trusts a tree owned by <sid> holding validly signed choco.exe files and skips the install" -ForEach @(@{ sid = 'S-1-5-32-544' }, @{ sid = 'S-1-5-18' }) {
      $script:acl = New-Acl -Owner $sid -Rules $script:genuineRules
      $script:aclByPath = @{}
      $r = Invoke-Captured
      $r.RcCount | Should -Be 1
      $r.Rc | Should -Be 0
      $script:signerCalls | Should -Be @($script:chocoExe, $script:chocoRealExe)
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 2
    }

    It "accepts the signer spelling <name>" -ForEach @(
      @{ name = 'Chocolatey Software, Inc' }
      @{ name = 'Chocolatey Software, Inc.' }
    ) {
      $script:signer = [pscustomobject]@{ Status = 'Valid'; Name = $name }
      (Invoke-Bootstrap 6>$null) | Should -Be 0
      $script:chocoCalls | Should -HaveCount 2
    }

    It "refuses choco.exe whose status is <status> and signer is <name>" -ForEach @(
      @{ status = 'Valid'; name = 'Chocolatey Software Inc' }
      @{ status = 'Valid'; name = 'chocolatey software, inc.' }
      @{ status = 'Valid'; name = 'RealDimensions Software, LLC' }
      @{ status = 'Valid'; name = 'Someone Else, Inc' }
      @{ status = 'Valid'; name = $null }
      @{ status = 'NotSigned'; name = $null }
      @{ status = 'HashMismatch'; name = 'Chocolatey Software, Inc' }
    ) {
      $script:signer = [pscustomobject]@{ Status = $status; Name = $name }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*choco.exe at $($script:chocoExe) is not signed by Chocolatey Software: remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
    }

    It "refuses an unsigned choco.exe at the root while bin\choco.exe is signed" {
      $script:BootstrapGetSigner = {
        param($Path)
        $script:signerCalls += $Path
        if ($Path -eq $script:chocoRealExe) { [pscustomobject]@{ Status = 'NotSigned'; Name = $null } } else { $script:signer }
      }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*choco.exe at $($script:chocoRealExe) is not signed by Chocolatey Software: remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
    }

    It "refuses <who> holding <what> on <where>" -ForEach @(
      @{ who = 'Users'; what = 'Modify'; where = 'root'; sid = 'S-1-5-32-545'; rights = 1245631 }
      @{ who = 'Authenticated Users'; what = 'Write'; where = 'bin'; sid = 'S-1-5-11'; rights = 278 }
      @{ who = 'a user SID'; what = 'FullControl'; where = 'exe'; sid = 'S-1-5-21-1-2-3-1001'; rights = 2032127 }
      @{ who = 'Everyone'; what = 'raw GenericWrite'; where = 'root'; sid = 'S-1-1-0'; rights = 1073741824 }
      @{ who = 'Everyone'; what = 'raw GenericAll'; where = 'exe'; sid = 'S-1-1-0'; rights = 268435456 }
      @{ who = 'Users'; what = 'Modify'; where = 'helper'; sid = 'S-1-5-32-545'; rights = 1245631 }
      @{ who = 'Users'; what = 'Modify'; where = 'realexe'; sid = 'S-1-5-32-545'; rights = 1245631 }
    ) {
      $path = switch ($where) {
        'root' { $script:chocoRoot }
        'bin' { Split-Path $script:chocoExe -Parent }
        'exe' { $script:chocoExe }
        'helper' { $script:helperFile }
        'realexe' { $script:chocoRealExe }
      }
      $script:aclByPath[$path] = New-Acl -Rules ($script:genuineRules + (New-Rule $sid $rights))
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) is writable by $sid at ${path}: remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:chocoCalls | Should -HaveCount 0
    }

    It "ignores a Deny entry and an inherit-only Users write entry" {
      $script:acl = New-Acl -Rules ($script:genuineRules + (New-Rule 'S-1-5-32-545' 2032127 'Deny') + (New-Rule 'S-1-5-32-545' 1245631 'Allow' $true))
      $script:aclByPath = @{}
      (Invoke-Bootstrap 6>$null) | Should -Be 0
    }

    It "refuses a link at <where>, without descending into it" -ForEach @(@{ where = 'bin' }, @{ where = 'exe' }, @{ where = 'deep' }) {
      $path = switch ($where) {
        'bin' { Split-Path $script:chocoExe -Parent }
        'exe' { $script:chocoExe }
        'deep' {
          $x = Join-Path (Join-Path $script:chocoRoot 'lib') 'x'
          New-Item -ItemType Directory -Force -Path $x | Out-Null
          Set-Content -LiteralPath (Join-Path $x 'payload.ps1') -Value 'x'
          $x
        }
      }
      $script:attributesByPath[$path] = [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) holds a link at ${path}: remove $($script:chocoRoot), then re-run*"
      $script:listedDirs | Should -Not -Contain $path
      $script:chocoCalls | Should -HaveCount 0
    }

    It "passes a logs file carrying an inherited Users write right" {
      $script:aclByPath[$script:logFile].Rules | Where-Object { $_.Sid -eq 'S-1-5-32-545' -and $_.Rights -eq 1245631 } | Should -Not -BeNullOrEmpty
      (Invoke-Bootstrap 6>$null) | Should -Be 0
    }

    It "still checks the logs folder itself" {
      $script:aclByPath[$script:logsDir] = New-Acl -Owner 'S-1-5-21-1-2-3-1001' -Rules $script:genuineRules
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*holds $($script:logsDir) owned by S-1-5-21-1-2-3-1001*"
    }

    It "stops with 'Chocolatey install failed' when the freshly installed choco.exe is writable by Users" {
      Remove-Item -LiteralPath $script:chocoExe
      $script:aclByPath[$script:chocoExe] = New-Acl -Rules ($script:genuineRules + (New-Rule 'S-1-5-32-545' 1245631))
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike '*writable by S-1-5-32-545*'
      $r.Text | Should -BeLike '*Chocolatey install failed*'
      $script:chocoCalls | Should -HaveCount 0
    }

    It "stops with 'Chocolatey install failed' when the install leaves an item owned by a user SID" {
      Remove-Item -LiteralPath $script:chocoExe
      $script:aclByPath[$script:helperFile] = New-Acl -Owner 'S-1-5-21-1-2-3-1001' -Rules $script:genuineRules
      # The install leaves a helper file owned by another account (a racer's file); the pre-install tree has none.
      Remove-Item -LiteralPath $script:helperFile
      $script:BootstrapRunInstallScript = {
        param($ScriptPath)
        $script:events += 'install'
        $script:installScripts += $ScriptPath
        Set-Content -LiteralPath (Join-Path (Join-Path $script:chocoRoot 'bin') 'choco.exe') -Value 'x'
        Set-Content -LiteralPath $script:helperFile -Value 'x'
      }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*holds $($script:helperFile) owned by S-1-5-21-1-2-3-1001*"
      $r.Text | Should -BeLike '*Chocolatey install failed*'
      $script:installScripts | Should -HaveCount 1
      $script:chocoCalls | Should -HaveCount 0
    }

    It "stops with 'Chocolatey install failed' when the freshly installed choco.exe is not Chocolatey-signed" {
      Remove-Item -LiteralPath $script:chocoExe
      $script:signer = [pscustomobject]@{ Status = 'NotSigned'; Name = $null }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike '*Chocolatey install failed*'
      $script:chocoCalls | Should -HaveCount 0
    }

    It "creates an absent root locked, before the download, and checks the tree before the install script" {
      Remove-Item -LiteralPath $script:chocoRoot -Recurse -Force
      (Invoke-Bootstrap 6>$null) | Should -Be 0
      $script:createdRoots | Should -Be @($script:chocoRoot)
      $script:events[0] | Should -Be "create:$($script:chocoRoot)"
      $script:events | Should -Contain 'list'
      [array]::IndexOf($script:events, 'list') | Should -BeLessThan ([array]::IndexOf($script:events, 'download'))
      [array]::IndexOf($script:events, 'download') | Should -BeLessThan ([array]::IndexOf($script:events, 'install'))
      $script:downloads | Should -HaveCount 1
      $script:installScripts | Should -HaveCount 1
    }

    It "refuses and installs nothing when another account created the root first and owns it" {
      Remove-Item -LiteralPath $script:chocoRoot -Recurse -Force
      $script:BootstrapCreateLockedRoot = {
        param($Path)
        $script:createdRoots += $Path
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
        $script:aclByPath[$Path] = New-Acl -Owner 'S-1-5-21-1-2-3-1001' -Rules $script:genuineRules
      }
      $r = Invoke-Captured
      $r.Rc | Should -Be 1
      $r.Text | Should -BeLike "*Chocolatey folder $($script:chocoRoot) holds $($script:chocoRoot) owned by S-1-5-21-1-2-3-1001, not Administrators or SYSTEM: remove $($script:chocoRoot), then re-run*"
      $script:downloads | Should -HaveCount 0
      $script:installScripts | Should -HaveCount 0
    }

    It "does not create a root that exists" {
      (Invoke-Bootstrap 6>$null) | Should -Be 0
      $script:createdRoots | Should -HaveCount 0
    }

    # Evidence-gathering: the trust check must accept what Chocolatey's own installer leaves behind, or every fresh box refuses.
    # Read-only: the real seams run against the runner's existing install; nothing is installed or written.
    It "a real Chocolatey install on this machine passes the trust check" -Skip:([Environment]::OSVersion.Platform -ne 'Win32NT') {
      $root = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'chocolatey'
      if (-not (Test-Path -LiteralPath $root)) {
        Set-ItResult -Skipped -Because 'no Chocolatey on this machine'
        return
      }
      $script:BootstrapGetRootAttributes = $script:realGetRootAttributes
      $script:BootstrapListChildren = $script:realListChildren
      $script:BootstrapGetAcl = $script:realGetAcl
      $script:BootstrapGetSigner = $script:realGetSigner
      $timer = [Diagnostics.Stopwatch]::StartNew()
      $problem = Get-BootstrapChocoTreeProblem $root
      $timer.Stop()
      $itemCount = @(Get-ChildItem -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue).Count + 1
      Write-Information "Tree check of ${root}: about $itemCount items in $([int]$timer.Elapsed.TotalMilliseconds) ms" -InformationAction Continue
      if (-not $problem) {
        $bad = Get-BootstrapChocoUnsignedPath $root
        if ($bad) { $problem = "choco.exe at $bad is not signed by Chocolatey Software: remove $root, then re-run" }
      }
      if ($problem) { Write-Information "Real Chocolatey install refused: $problem" -InformationAction Continue }
      $problem | Should -BeNullOrEmpty
    }
  }

  It "installs powershell-core by full path with the Microsoft Update params, then pins it" {
    (Invoke-Bootstrap 6>$null) | Should -Be 0
    $script:chocoCalls | Should -HaveCount 2
    $script:chocoCalls[0].Exe | Should -Be $script:chocoExe
    $script:chocoCalls[0].Args | Should -Be @('install', 'powershell-core', '-y', '--params', '/USE_MU /ENABLE_MU')
    $script:chocoCalls[1].Exe | Should -Be $script:chocoExe
    $script:chocoCalls[1].Args | Should -Be @('pin', 'add', '-n', 'powershell-core')
  }

  It "treats powershell-core exit <code> as success" -ForEach @(@{ code = 0 }, @{ code = 3010 }) {
    $script:chocoCodes.install = $code
    (Invoke-Bootstrap 6>$null) | Should -Be 0
    $script:pwshCalls | Should -HaveCount 1
  }

  It "prints reboot required for powershell-core exit 3010 and still continues" {
    $script:chocoCodes.install = 3010
    $r = Invoke-Captured
    $r.Text | Should -BeLike '*reboot required*'
    $r.Rc | Should -Be 0
  }

  It "stops on powershell-core exit 1641 with the restart message" {
    $script:chocoCodes.install = 1641
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*reboot required: restart in progress; re-run bootstrap.ps1 after it*'
    $script:chocoCalls | Should -HaveCount 1
    $script:pwshCalls | Should -HaveCount 0
  }

  It "stops on any other powershell-core exit code" {
    $script:chocoCodes.install = 1603
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*powershell-core*1603*'
    $script:chocoCalls | Should -HaveCount 1
    $script:pwshCalls | Should -HaveCount 0
  }

  It "stops when the pin fails" {
    $script:chocoCodes.pin = 5
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*pin*5*'
    $script:pwshCalls | Should -HaveCount 0
  }

  It "reloads PATH after the powershell-core install" {
    $env:Path = 'C:\old'
    Invoke-Bootstrap 6>$null | Out-Null
    $env:Path | Should -Be 'C:\m;C:\shared;C:\u'
  }

  It "refuses when pwsh.exe is absent after the install" {
    Remove-Item -LiteralPath $script:pwshExe
    $r = Invoke-Captured
    $r.Rc | Should -Be 1
    $r.Text | Should -BeLike '*pwsh.exe*'
    $script:pwshCalls | Should -HaveCount 0
  }

  It "hands off to setup_windows.ps1 by full path and returns pwsh's exit code" {
    $script:pwshCode = 7
    (Invoke-Bootstrap 6>$null) | Should -Be 7
    $script:pwshCalls | Should -HaveCount 1
    $script:pwshCalls[0].Exe | Should -Be $script:pwshExe
    $script:pwshCalls[0].Args | Should -Be @('-NoProfile', '-File', (Join-Path $script:psRoot 'setup_windows.ps1'), '-setup')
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

  It "the choco and pwsh runners return the exit code" {
    $pwshExe = (Get-Process -Id $PID).Path
    (& $script:realRunChoco $pwshExe @('-NoProfile', '-Command', 'exit 4')).ExitCode | Should -Be 4
    (& $script:realRunPwsh $pwshExe @('-NoProfile', '-Command', 'exit 6')) | Should -Be 6
  }

  It "the install-script seam runs the script it is given" {
    $marker = Join-Path $TestDrive 'ran.txt'
    $fake = Join-Path $TestDrive 'chocolateyInstall.ps1'
    Set-Content -LiteralPath $fake -Value "Set-Content -LiteralPath '$marker' -Value ran"
    & $script:realRunInstallScript $fake
    Test-Path -LiteralPath $marker | Should -BeTrue
  }

  It "the expand seam extracts a zip" {
    $src = Join-Path $TestDrive 'src'
    New-Item -ItemType Directory -Path $src | Out-Null
    Set-Content -LiteralPath (Join-Path $src 'a.txt') -Value 'a'
    $zip = Join-Path $TestDrive 'a.zip'
    Compress-Archive -Path (Join-Path $src 'a.txt') -DestinationPath $zip
    $dest = Join-Path $TestDrive 'out'
    & $script:realExpand $zip $dest
    Test-Path -LiteralPath (Join-Path $dest 'a.txt') | Should -BeTrue
  }

  It "the PATH seam reads an environment scope and the pinned hash is the Global Constraints value" {
    { & $script:realGetEnvPath 'Process' } | Should -Not -Throw
    $script:realChocoSha | Should -Be 'f86f99a18d236c2f99e6f67a20be7adc65c6c7756bf6cf3b43759e7ec0aa5839'
  }

  It "the default Chocolatey root ignores a ChocolateyInstall environment variable" {
    $expected = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'chocolatey'
    $cmd = ". '$script:bootstrapPath'; `$script:BootstrapChocolateyInstall"
    $saved = $env:ChocolateyInstall
    try {
      $env:ChocolateyInstall = Join-Path $TestDrive 'user-writable'
      $r = & (Get-Process -Id $PID).Path -NoProfile -Command $cmd
    }
    finally { $env:ChocolateyInstall = $saved }
    $r | Should -Be $expected
  }

  It "the root attributes seam reads a real directory's attributes, a link without following it, and -1 for nothing" {
    [bool]((& $script:realGetRootAttributes $TestDrive) -band [int][IO.FileAttributes]::Directory) | Should -BeTrue
    (& $script:realGetRootAttributes (Join-Path $TestDrive 'no-such-root')) | Should -Be -1
    if ($IsLinux -or $IsMacOS) {
      $dangling = Join-Path $TestDrive 'dangling'
      New-Item -ItemType SymbolicLink -Path $dangling -Target (Join-Path $TestDrive 'gone') | Out-Null
      [bool]((& $script:realGetRootAttributes $dangling) -band [int][IO.FileAttributes]::ReparsePoint) | Should -BeTrue
    }
  }

  It "the list seam returns each child's full path and attributes, including hidden ones" {
    $dir = Join-Path $TestDrive 'listed'
    New-Item -ItemType Directory -Force -Path (Join-Path $dir 'sub') | Out-Null
    Set-Content -LiteralPath (Join-Path $dir 'f.txt') -Value 'x'
    Set-Content -LiteralPath (Join-Path $dir '.hidden') -Value 'x'
    $items = @(& $script:realListChildren $dir)
    @($items | ForEach-Object { Split-Path $_.Path -Leaf } | Sort-Object) | Should -Be @('.hidden', 'f.txt', 'sub')
    $sub = $items | Where-Object { (Split-Path $_.Path -Leaf) -eq 'sub' }
    $sub.Path | Should -Be (Join-Path $dir 'sub')
    [bool]($sub.Attributes -band [int][IO.FileAttributes]::Directory) | Should -BeTrue
  }

  It "the list seam throws on an unreadable directory even when the caller's error preference is Continue" {
    # The tree check refuses only on a thrown error; a non-terminating one would silently skip a subtree.
    $ErrorActionPreference = 'Continue'
    # The message names the path: a thrown error from Get-ChildItem itself, not a later failure on an empty result.
    { & $script:realListChildren (Join-Path $TestDrive 'no-such-dir') } | Should -Throw -ExpectedMessage '*no-such-dir*'
  }

  It "the ACL seam throws on an unreadable path even when the caller's error preference is Continue" -Skip:([Environment]::OSVersion.Platform -ne 'Win32NT') {
    $ErrorActionPreference = 'Continue'
    # The message names the path. Without -ErrorAction Stop, Get-Acl would only write an error and the seam would
    # then throw 'You cannot call a method on a null-valued expression', which does not name it.
    { & $script:realGetAcl (Join-Path $TestDrive 'no-such-item') } | Should -Throw -ExpectedMessage '*no-such-item*'
  }

  It "the root-attributes seam reads a dangling junction as a link, not as absent" -Skip:([Environment]::OSVersion.Platform -ne 'Win32NT') {
    # Windows counterpart of the Linux dangling-symlink case: a junction whose target was removed still exists as a link.
    $target = Join-Path $TestDrive 'junction-target'
    $link = Join-Path $TestDrive 'junction-link'
    New-Item -ItemType Directory -Path $target | Out-Null
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
    [IO.Directory]::Delete($target)
    try {
      $attributes = & $script:realGetRootAttributes $link
      $attributes | Should -Not -Be -1
      [bool]($attributes -band [int][IO.FileAttributes]::ReparsePoint) | Should -BeTrue
    }
    finally {
      [IO.Directory]::Delete($link)
    }
  }

  It "the locked-root security object has the owner, protection and rules Chocolatey's own list has" -Skip:([Environment]::OSVersion.Platform -ne 'Win32NT') {
    # DirectorySecurity cannot be constructed off Windows, so this runs only on the Windows runner.
    $sec = New-BootstrapLockedDirectorySecurity
    $sec.GetOwner([Security.Principal.SecurityIdentifier]).Value | Should -Be 'S-1-5-32-544'
    $sec.AreAccessRulesProtected | Should -BeTrue
    $rules = @($sec.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
    $rules | Should -HaveCount 3
    $want = @{ 'S-1-5-32-544' = 2032127; 'S-1-5-18' = 2032127; 'S-1-5-32-545' = 1179817 }
    foreach ($rule in $rules) {
      $rule.AccessControlType | Should -Be 'Allow'
      [int]$rule.FileSystemRights | Should -Be $want[$rule.IdentityReference.Value]
      [string]$rule.InheritanceFlags | Should -Be 'ContainerInherit, ObjectInherit'
      [string]$rule.PropagationFlags | Should -Be 'None'
    }
  }

  # pwsh 7 has no CreateDirectory(string, DirectorySecurity) overload, so the real call only works in Windows PowerShell 5.1.
  It "the real create-root seam makes a locked directory that the tree check accepts" -Skip:($PSVersionTable.PSEdition -ne 'Desktop') {
    $root = Join-Path $TestDrive 'lockedroot'
    & $script:realCreateLockedRoot $root
    Test-Path -LiteralPath $root -PathType Container | Should -BeTrue
    $acl = Get-Acl -LiteralPath $root
    $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value | Should -Be 'S-1-5-32-544'
    $acl.AreAccessRulesProtected | Should -BeTrue
    $rules = @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]))
    $rules | Should -HaveCount 3
    $want = @{ 'S-1-5-32-544' = 2032127; 'S-1-5-18' = 2032127; 'S-1-5-32-545' = 1179817 }
    foreach ($rule in $rules) {
      $rule.AccessControlType | Should -Be 'Allow'
      [int]$rule.FileSystemRights | Should -Be $want[$rule.IdentityReference.Value]
      [string]$rule.InheritanceFlags | Should -Be 'ContainerInherit, ObjectInherit'
    }
    @($rules | ForEach-Object { $_.IdentityReference.Value } | Sort-Object) | Should -Be @($want.Keys | Sort-Object)
    $script:BootstrapGetRootAttributes = $script:realGetRootAttributes
    $script:BootstrapListChildren = $script:realListChildren
    $script:BootstrapGetAcl = $script:realGetAcl
    Get-BootstrapChocoTreeProblem $root | Should -BeNullOrEmpty
  }

  It "the create-root seam builds the locked security object and creates the directory with it" {
    $text = "$($script:realCreateLockedRoot)"
    $text | Should -BeLike '*New-BootstrapLockedDirectorySecurity*'
    $text | Should -BeLike '*[[]IO.Directory[]]::CreateDirectory($Path, $security)*'
  }

  It "the ACL seam returns the owner SID and plain access rules" {
    function Get-Acl {
      [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Shadows the Windows-only cmdlet inside this test so the seam never reads a real ACL or signature; absent on Linux, unwanted on Windows.')]
      param($LiteralPath)
      $sid = { param($v) [pscustomobject]@{ Value = $v } }
      $rule = [pscustomobject]@{
        IdentityReference = (& $sid 'S-1-5-32-545')
        AccessControlType = 'Allow'
        FileSystemRights  = [Security.AccessControl.FileSystemRights]::ReadAndExecute
        PropagationFlags  = [Security.AccessControl.PropagationFlags]::InheritOnly
      }
      $acl = [pscustomobject]@{ Rule = $rule }
      $acl | Add-Member -MemberType ScriptMethod -Name GetOwner -Value { param($type) [pscustomobject]@{ Value = 'S-1-5-18' } }
      $acl | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value { param($inherited, $explicit, $type) $this.Rule }
      $acl
    }
    $a = & $script:realGetAcl $TestDrive
    $a.Owner | Should -Be 'S-1-5-18'
    @($a.Rules) | Should -HaveCount 1
    $a.Rules[0].Sid | Should -Be 'S-1-5-32-545'
    $a.Rules[0].Type | Should -Be 'Allow'
    $a.Rules[0].Rights | Should -Be ([int64][Security.AccessControl.FileSystemRights]::ReadAndExecute)
    $a.Rules[0].InheritOnly | Should -BeTrue
  }

  It "the signer seam returns the status and the certificate simple name" {
    function Get-AuthenticodeSignature {
      [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Shadows the Windows-only cmdlet inside this test so the seam never reads a real ACL or signature; absent on Linux, unwanted on Windows.')]
      param($LiteralPath)
      $cert = [pscustomobject]@{}
      $cert | Add-Member -MemberType ScriptMethod -Name GetNameInfo -Value { param($type, $forIssuer) 'Chocolatey Software, Inc' }
      [pscustomobject]@{ Status = 'Valid'; SignerCertificate = $cert }
    }
    $s = & $script:realGetSigner $TestDrive
    $s.Status | Should -Be 'Valid'
    $s.Name | Should -Be 'Chocolatey Software, Inc'
  }

  It "the signer seam returns a null name for an unsigned file" {
    function Get-AuthenticodeSignature {
      [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Shadows the Windows-only cmdlet inside this test so the seam never reads a real ACL or signature; absent on Linux, unwanted on Windows.')]
      param($LiteralPath)
      [pscustomobject]@{ Status = 'NotSigned'; SignerCertificate = $null }
    }
    $s = & $script:realGetSigner $TestDrive
    $s.Status | Should -Be 'NotSigned'
    $s.Name | Should -BeNullOrEmpty
  }

  It "dot-sourcing runs nothing" {
    $r = & (Get-Process -Id $PID).Path -NoProfile -Command ". '$script:bootstrapPath'; 'ok'"
    $r | Should -Be 'ok'
  }
}
