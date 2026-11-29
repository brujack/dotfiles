BeforeAll {
  # Every command that could install or change repository state is stubbed if absent and
  # mocked BEFORE anything else runs (these tests spawn child processes, but keep the rule).
  foreach ($name in @('Install-Module', 'Update-Module', 'Save-Module', 'Set-PSRepository', 'Install-PSResource')) {
    if (-Not (Get-Command $name -ErrorAction SilentlyContinue)) {
      Set-Item -Path "function:global:$name" -Value { param($Name, $RequiredVersion, $Repository, $Scope, [switch]$Force, [switch]$AcceptLicense, [switch]$SkipPublisherCheck) }
    }
    Mock $name { }
  }

  $script:powershellDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
  $script:pwshExe = Join-Path $PSHOME 'pwsh'
  $script:pins = (Import-PowerShellDataFile -LiteralPath (Join-Path $script:powershellDir '..' 'powershell_module_pins.psd1')).Test

  # Run a runner script in a child pwsh whose HOME and PSModulePath point at empty fixtures,
  # so PSScriptAnalyzer and Pester cannot load. Bounded by a timeout; a child that overruns
  # it is killed by PID (only the one started here).
  function global:Invoke-RunnerWithoutModules {
    param([string]$Runner, [string]$FixtureRoot, [int]$TimeoutSeconds = 90, [switch]$StubAnalyzer)
    $emptyHome = Join-Path $FixtureRoot 'home'
    $emptyModules = Join-Path $FixtureRoot 'modules'
    $null = New-Item -ItemType Directory -Path $emptyHome, $emptyModules -Force
    if ($StubAnalyzer) {
      # A PSScriptAnalyzer that loads and finds nothing, so the runner reaches the Pester check.
      $stubDir = Join-Path $emptyModules 'PSScriptAnalyzer'
      $null = New-Item -ItemType Directory -Path $stubDir -Force
      Set-Content -LiteralPath (Join-Path $stubDir 'PSScriptAnalyzer.psm1') -Value 'function Invoke-ScriptAnalyzer { [CmdletBinding()] param([string]$Path, [string]$Settings) }'
      Set-Content -LiteralPath (Join-Path $stubDir 'PSScriptAnalyzer.psd1') -Value "@{ RootModule = 'PSScriptAnalyzer.psm1'; ModuleVersion = '$($script:pins['PSScriptAnalyzer'])'; GUID = '11111111-2222-3333-4444-555555555555'; FunctionsToExport = @('Invoke-ScriptAnalyzer') }"
    }
    $psi = [System.Diagnostics.ProcessStartInfo]::new($script:pwshExe)
    # pwsh always appends the shared AllUsers module path (/usr/local/share/powershell/Modules),
    # where CI runner images install Pester and PSScriptAnalyzer, so the PSModulePath variable
    # alone cannot hide them. Reset $env:PSModulePath inside the child before running the
    # runner: in-session module discovery reads only that value.
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $command = '$env:PSModulePath = {0}; & {1}; $code = $LASTEXITCODE; Write-Output ("PSMP=" + $env:PSModulePath); exit $code' -f (& $q $emptyModules), (& $q (Join-Path $script:powershellDir $Runner))
    foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', $command)) { $psi.ArgumentList.Add($a) }
    # The working directory is a fixture too: nothing the runner resolves relatively may
    # find the repo's files by accident.
    $workDir = Join-Path $FixtureRoot 'work'
    $docsDir = Join-Path $FixtureRoot 'documents'
    $null = New-Item -ItemType Directory -Path $workDir, $docsDir -Force
    $psi.WorkingDirectory = $workDir
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.Environment['HOME'] = $emptyHome
    # On Windows the user module path comes from the Documents known folder, which ignores
    # HOME and USERPROFILE; only DOTFILES_PS_DOCUMENTS can move it.
    $psi.Environment['USERPROFILE'] = $emptyHome
    $psi.Environment['DOTFILES_PS_DOCUMENTS'] = $docsDir
    $psi.Environment['PSModulePath'] = $emptyModules
    # pwsh on Linux and macOS adds $XDG_DATA_HOME/powershell/Modules to the module path
    # whenever XDG_DATA_HOME is set, so an inherited value would let the child find the
    # real modules; point every XDG root at the empty home too.
    foreach ($xdg in @('XDG_DATA_HOME', 'XDG_CONFIG_HOME', 'XDG_CACHE_HOME')) {
      $psi.Environment[$xdg] = Join-Path $emptyHome $xdg
    }
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.StandardInput.Close()
    $stdout = $proc.StandardOutput.ReadToEndAsync()
    $stderr = $proc.StandardError.ReadToEndAsync()
    $timedOut = -not $proc.WaitForExit($TimeoutSeconds * 1000)
    if ($timedOut) { $proc.Kill($true); $proc.WaitForExit() }
    [PSCustomObject]@{ ExitCode = $proc.ExitCode; TimedOut = $timedOut; Output = ($stdout.Result + $stderr.Result) }
  }
}

AfterAll {
  Remove-Item function:global:Invoke-RunnerWithoutModules -ErrorAction SilentlyContinue
}

Describe "runner scripts fail closed when a tool module cannot load" {
  It "<runner> exits non-zero, names the remedy and does nothing further" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $r = Invoke-RunnerWithoutModules -Runner $runner -FixtureRoot (Join-Path $TestDrive $runner)
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Not -Be 0
    $r.Output | Should -Match 'cannot be loaded\. Install it: pwsh -NoProfile -File \./install-test-modules\.ps1'
    # Nothing past the module check may run: no analyzer call, no Pester start.
    $r.Output | Should -Not -Match 'not recognized|Pester returned no CodeCoverage|Describing'
  }

  It "run-tests.ps1 reaches and fails closed on the Pester check when only the analyzer loads" {
    $r = Invoke-RunnerWithoutModules -Runner 'run-tests.ps1' -FixtureRoot (Join-Path $TestDrive 'pester-branch') -StubAnalyzer
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Not -Be 0
    $r.Output | Should -Match 'Pester 6\.2\.0 cannot be loaded\. Install it: pwsh -NoProfile -File \./install-test-modules\.ps1'
    $r.Output | Should -Not -Match 'PSScriptAnalyzer cannot be loaded|not recognized|Pester returned no CodeCoverage|Describing'
  }
}

Describe "runner module isolation" {
  It "<runner>'s child PSModulePath names nothing outside the fixture, PSHOME and the AllUsers path" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    # A CurrentUser Pester under the real Documents would load in the child and re-run
    # the whole suite, so any path outside the fixture is a leak.
    $root = Join-Path $TestDrive "iso-$runner"
    $r = Invoke-RunnerWithoutModules -Runner $runner -FixtureRoot $root
    $r.TimedOut | Should -BeFalse
    $line = @($r.Output -split "`r?`n" | Where-Object { $_ -like 'PSMP=*' })
    $line.Count | Should -Be 1
    $allUsers = if ($IsWindows) { Join-Path $env:ProgramFiles 'PowerShell' 'Modules' } else { '/usr/local/share/powershell/Modules' }
    $allowed = @($TestDrive, $PSHOME, $allUsers) | ForEach-Object { [IO.Path]::GetFullPath($_) }
    $paths = @($line[0].Substring(5) -split [IO.Path]::PathSeparator | Where-Object { $_ })
    $paths.Count | Should -BeGreaterThan 0
    foreach ($p in $paths) {
      $full = [IO.Path]::GetFullPath($p)
      $ok = @($allowed | Where-Object { $full.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) })
      $ok.Count | Should -BeGreaterThan 0 -Because "PSModulePath entry '$p' is outside the fixture"
    }
  }
}

Describe "test module pins" {
  It "pin file carries a Test section pinning Pester and PSScriptAnalyzer" {
    $script:pins['Pester'] | Should -Be '6.2.0'
    $script:pins['PSScriptAnalyzer'] | Should -Be '1.25.0'
  }
}

Describe "install-test-modules.ps1" {
  BeforeAll {
    . (Join-Path $script:powershellDir 'install-test-modules.ps1')
  }

  BeforeEach {
    # Fail closed: any Install-Module call not matched by a filtered mock throws.
    Mock Install-Module { throw "unmocked Install-Module $Name" }
  }

  It "installs each pinned module at its exact version from PSGallery for the current user" {
    Mock Install-Module { } -ParameterFilter { $Name -eq 'Pester' -and $RequiredVersion -eq '6.2.0' -and $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force }
    Mock Install-Module { } -ParameterFilter { $Name -eq 'PSScriptAnalyzer' -and $RequiredVersion -eq '1.25.0' -and $Repository -eq 'PSGallery' -and $Scope -eq 'CurrentUser' -and $Force }
    Install-TestModule -Windows $false
    Should -Invoke Install-Module -Times 2 -Exactly
  }

  It "adds -SkipPublisherCheck on Windows only" {
    Mock Install-Module { } -ParameterFilter { $SkipPublisherCheck }
    Install-TestModule -Windows $true
    Should -Invoke Install-Module -Times 2 -Exactly -ParameterFilter { $SkipPublisherCheck }
  }

  It "does not pass -SkipPublisherCheck off Windows" {
    Mock Install-Module { } -ParameterFilter { -not $SkipPublisherCheck }
    Install-TestModule -Windows $false
    Should -Invoke Install-Module -Times 2 -Exactly -ParameterFilter { -not $SkipPublisherCheck }
  }
}
