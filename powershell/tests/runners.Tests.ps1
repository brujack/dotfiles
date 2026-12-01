BeforeAll {
  # Save the home-related environment first, so AfterAll can restore it even if the rest of
  # BeforeAll fails (R12).
  $script:savedEnv = @{
    HOME        = $env:HOME
    USERPROFILE = $env:USERPROFILE
    APPDATA     = $env:APPDATA
  }
  $script:savedProviderHome = (Get-PSProvider FileSystem).Home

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
  $script:pins = (Import-PowerShellDataFile -LiteralPath (Join-Path -Path $script:powershellDir -ChildPath '..' -AdditionalChildPath 'powershell_module_pins.psd1')).Test

  # Run a runner script in a child pwsh whose HOME and PSModulePath point at empty fixtures,
  # so PSScriptAnalyzer and Pester cannot load. Bounded by a timeout; a child that overruns
  # it is killed by PID (only the one started here).
  function global:Invoke-RunnerWithoutModule {
    param([string]$Runner, [string]$FixtureRoot, [int]$TimeoutSeconds = 90, [switch]$StubAnalyzer, [string]$AnalyzerVersion, [string]$PesterVersion, [string]$PinFileContent, [switch]$MissingPinFile, [string]$RunnerDir, [string]$AnalyzerBody)
    if (-not $RunnerDir) { $RunnerDir = $script:powershellDir }
    $emptyHome = Join-Path $FixtureRoot 'home'
    $emptyModules = Join-Path $FixtureRoot 'modules'
    $null = New-Item -ItemType Directory -Path $emptyHome, $emptyModules -Force
    if (-not $AnalyzerVersion) { $AnalyzerVersion = $script:pins['PSScriptAnalyzer'] }
    if ($StubAnalyzer) {
      # The default stub reports the one finding the compatibility canary must yield.
      if (-not $PSBoundParameters.ContainsKey('AnalyzerBody')) { $AnalyzerBody = 'if ($Path -like ''*compat-canary.ps1'') { [PSCustomObject]@{ RuleName = ''PSUseCompatibleSyntax'' } }' }
      # A PSScriptAnalyzer that loads and finds nothing, so the runner reaches the Pester check.
      $stubDir = Join-Path $emptyModules 'PSScriptAnalyzer'
      $null = New-Item -ItemType Directory -Path $stubDir -Force
      Set-Content -LiteralPath (Join-Path $stubDir 'PSScriptAnalyzer.psm1') -Value ('function Invoke-ScriptAnalyzer { [CmdletBinding()] param([string]$Path, [string]$Settings) ' + $AnalyzerBody + ' }')
      Set-Content -LiteralPath (Join-Path $stubDir 'PSScriptAnalyzer.psd1') -Value "@{ RootModule = 'PSScriptAnalyzer.psm1'; ModuleVersion = '$AnalyzerVersion'; GUID = '11111111-2222-3333-4444-555555555555'; FunctionsToExport = @('Invoke-ScriptAnalyzer') }"
    }
    if ($PesterVersion) {
      # A Pester that loads but is not the pinned version.
      $pDir = Join-Path $emptyModules 'Pester'
      $null = New-Item -ItemType Directory -Path $pDir -Force
      Set-Content -LiteralPath (Join-Path $pDir 'Pester.psm1') -Value ''
      Set-Content -LiteralPath (Join-Path $pDir 'Pester.psd1') -Value "@{ RootModule = 'Pester.psm1'; ModuleVersion = '$PesterVersion'; GUID = '66666666-7777-8888-9999-000000000000' }"
    }
    $pinPath = Join-Path $FixtureRoot 'pins.psd1'
    if ($PSBoundParameters.ContainsKey('PinFileContent')) { Set-Content -LiteralPath $pinPath -Value $PinFileContent }
    $psi = [System.Diagnostics.ProcessStartInfo]::new($script:pwshExe)
    # pwsh always appends the shared AllUsers module path (/usr/local/share/powershell/Modules),
    # where CI runner images install Pester and PSScriptAnalyzer, so the PSModulePath variable
    # alone cannot hide them. Reset $env:PSModulePath inside the child before running the
    # runner: in-session module discovery reads only that value.
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $command = '$env:PSModulePath = {0}; & {1}; $code = $LASTEXITCODE; Write-Output ("PSMP=" + $env:PSModulePath); exit $code' -f (& $q $emptyModules), (& $q (Join-Path $RunnerDir $Runner))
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
    if ($PSBoundParameters.ContainsKey('PinFileContent')) { $psi.Environment['DOTFILES_PS_PIN_FILE'] = $pinPath }
    if ($MissingPinFile) { $psi.Environment['DOTFILES_PS_PIN_FILE'] = Join-Path $FixtureRoot 'absent-pins.psd1' }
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
  Remove-Item -LiteralPath "function:Invoke-RunnerWithoutModule" -ErrorAction SilentlyContinue
}

Describe "runner scripts fail closed when a tool module cannot load" {
  It "<runner> exits non-zero, names the remedy and does nothing further" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive $runner)
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Not -Be 0
    $r.Output | Should -Match 'cannot be loaded\. Install it: pwsh -NoProfile -File \./install-test-modules\.ps1'
    # Nothing past the module check may run: no analyzer call, no Pester start.
    $r.Output | Should -Not -Match 'not recognized|Pester returned no CodeCoverage|Describing'
  }

  It "run-tests.ps1 reaches and fails closed on the Pester check when only the analyzer loads" {
    $r = Invoke-RunnerWithoutModule -Runner 'run-tests.ps1' -FixtureRoot (Join-Path $TestDrive 'pester-branch') -StubAnalyzer
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Not -Be 0
    $r.Output | Should -Match 'Pester 6\.2\.0 cannot be loaded\. Install it: pwsh -NoProfile -File \./install-test-modules\.ps1'
    $r.Output | Should -Not -Match 'PSScriptAnalyzer cannot be loaded|not recognized|Pester returned no CodeCoverage|Describing'
  }
}

Describe "runner scripts fail closed on a missing or wrong pin" {
  It "<runner> exits 1 naming the pin when the pin file <case>" -ForEach @(
    @{ runner = 'run-lint.ps1'; case = 'has no Test section'; content = "@{ Common = @{} }" }
    @{ runner = 'run-lint.ps1'; case = 'lacks the module key'; content = "@{ Test = @{ 'Pester' = '6.2.0' } }" }
    @{ runner = 'run-tests.ps1'; case = 'has no Test section'; content = "@{ Common = @{} }" }
    @{ runner = 'run-tests.ps1'; case = 'lacks the module key'; content = "@{ Test = @{ 'PSScriptAnalyzer' = '1.25.0' } }" }
  ) {
    # Stubs that would load (any version) prove a missing pin does not fall through to "any version".
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "pin-$runner-$case") -StubAnalyzer -PesterVersion '9.9.9' -PinFileContent $content
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'has no pin in powershell_module_pins\.psd1 \(Test section\)'
  }

  It "<runner> exits 1 naming the pin when the pin file is missing" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $root = Join-Path $TestDrive "nopin-$runner"
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot $root -StubAnalyzer -PesterVersion '9.9.9' -MissingPinFile
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'cannot read pin file .*absent-pins\.psd1: '
    $r.Output | Should -Not -Match 'has no pin'
  }

  It "<runner> reports the parse error, not a missing pin, when the pin file is malformed" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "badpin-$runner") -StubAnalyzer -PesterVersion '9.9.9' -PinFileContent "@{ Test = @{ 'Pester' = "
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'cannot read pin file .*pins\.psd1: .+'
    $r.Output | Should -Not -Match 'has no pin'
  }

  It "<runner> announces a pin file override with a warning" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "announce-$runner") -StubAnalyzer -PesterVersion '9.9.9' -PinFileContent "@{ Common = @{} }"
    $r.Output | Should -Match 'using pin file override: .*pins\.psd1'
  }

  It "<runner> says nothing about an override when none is set" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "noannounce-$runner")
    $r.Output | Should -Not -Match 'pin file override'
  }

  It "<runner> rejects a PSScriptAnalyzer whose version is not the pin" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "wrongpsa-$runner") -StubAnalyzer -AnalyzerVersion '1.24.0'
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'PSScriptAnalyzer 1\.25\.0 cannot be loaded'
  }

  It "run-tests.ps1 rejects a Pester whose version is not the pin" {
    $r = Invoke-RunnerWithoutModule -Runner 'run-tests.ps1' -FixtureRoot (Join-Path $TestDrive 'wrongpester') -StubAnalyzer -PesterVersion '6.1.0'
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'Pester 6\.2\.0 cannot be loaded'
  }
}

Describe "run-lint.ps1 resolves its inputs against its own directory" {
  It "lints from a cwd elsewhere with a valid pin and finds every input" {
    # The helper's cwd is an empty fixture dir: without run-lint.ps1's own Set-Location the
    # relative settings and target paths would not exist there.
    $content = "@{ Test = @{ 'PSScriptAnalyzer' = '$($script:pins['PSScriptAnalyzer'])' } }"
    $r = Invoke-RunnerWithoutModule -Runner 'run-lint.ps1' -FixtureRoot (Join-Path $TestDrive 'lint-cwd') -StubAnalyzer -PinFileContent $content
    $r.TimedOut | Should -BeFalse
    $r.Output | Should -Not -BeLike '*lint input missing*'
    $r.ExitCode | Should -Be 0
  }

  It "lints install-test-modules.ps1 along with the other scripts" {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:powershellDir 'runner-common.ps1'), [ref]$null, [ref]$null)
    $assign = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$ProductionTargets' }, $true)
    $assign | Should -Not -BeNullOrEmpty
    $strings = @($assign.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value })
    $strings | Should -HaveCount 9
    $strings | Should -Contain './install-test-modules.ps1'
    $strings | Should -Contain './setup_windows.ps1'
    $strings | Should -Contain './runner-common.ps1'
    $strings | Should -Contain './bootstrap.ps1'
  }

  It "<runner> exits 1 naming the path when a lint input is missing" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    # Mirror the repo layout in TestDrive (powershell/ and its parent), then delete one
    # production target there; nothing in the real tree is touched.
    $mirror = Join-Path $TestDrive "mirror-$runner"
    $mirrorPs = Join-Path $mirror 'powershell'
    $null = New-Item -ItemType Directory -Path (Join-Path $mirrorPs 'tests') -Force
    Copy-Item -Path (Join-Path $script:powershellDir '*.ps1'), (Join-Path $script:powershellDir '*.psd1') -Destination $mirrorPs
    Copy-Item -Path (Join-Path -Path $script:powershellDir -ChildPath 'tests' -AdditionalChildPath '*.Tests.ps1') -Destination (Join-Path $mirrorPs 'tests')
    foreach ($f in 'install_powershell_modules.ps1', 'update_powershell_modules.ps1', 'profile.ps1') {
      Copy-Item -LiteralPath (Join-Path -Path $script:powershellDir -ChildPath '..' -AdditionalChildPath $f) -Destination $mirror
    }
    Remove-Item -LiteralPath (Join-Path $mirror 'profile.ps1')
    $content = "@{ Test = @{ 'PSScriptAnalyzer' = '$($script:pins['PSScriptAnalyzer'])' } }"
    $r = Invoke-RunnerWithoutModule -Runner $runner -RunnerDir $mirrorPs -FixtureRoot (Join-Path $TestDrive "missing-$runner") -StubAnalyzer -PinFileContent $content
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'lint input missing: .*profile\.ps1'
  }

  It "<runner> exits 1 unless the canary yields one PSUseCompatibleSyntax finding (<count> findings: <got>)" -ForEach @(
    @{ runner = 'run-lint.ps1'; count = 0; got = 'none'; body = '' }
    @{ runner = 'run-lint.ps1'; count = 2; got = 'PSUseCompatibleSyntax, PSUseCompatibleSyntax'; body = 'if ($Path -like ''*compat-canary.ps1'') { 1..2 | ForEach-Object { [PSCustomObject]@{ RuleName = ''PSUseCompatibleSyntax'' } } }' }
    @{ runner = 'run-lint.ps1'; count = 1; got = 'PSAvoidUsingWriteHost'; body = 'if ($Path -like ''*compat-canary.ps1'') { [PSCustomObject]@{ RuleName = ''PSAvoidUsingWriteHost'' } }' }
    @{ runner = 'run-tests.ps1'; count = 0; got = 'none'; body = '' }
  ) {
    $content = "@{ Test = @{ 'PSScriptAnalyzer' = '$($script:pins['PSScriptAnalyzer'])' } }"
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "canary-$runner-$count-$($got.Length)") -StubAnalyzer -AnalyzerBody $body -PinFileContent $content
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match ([regex]::Escape("compatibility canary expected one PSUseCompatibleSyntax finding, got: $got"))
  }

  It "<runner> exits 1 naming the glob when no test file matches tests/*.Tests.ps1" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    # Mirror the repo layout in TestDrive with no *.Tests.ps1 file; the real tests stay.
    $mirror = Join-Path $TestDrive "noglob-$runner"
    $mirrorPs = Join-Path $mirror 'powershell'
    $null = New-Item -ItemType Directory -Path (Join-Path $mirrorPs 'tests') -Force
    Copy-Item -Path (Join-Path $script:powershellDir '*.ps1'), (Join-Path $script:powershellDir '*.psd1') -Destination $mirrorPs
    Copy-Item -LiteralPath (Join-Path -Path $script:powershellDir -ChildPath 'tests' -AdditionalChildPath 'compat-canary.ps1') -Destination (Join-Path $mirrorPs 'tests')
    foreach ($f in 'install_powershell_modules.ps1', 'update_powershell_modules.ps1', 'profile.ps1') {
      Copy-Item -LiteralPath (Join-Path -Path $script:powershellDir -ChildPath '..' -AdditionalChildPath $f) -Destination $mirror
    }
    $content = "@{ Test = @{ 'PSScriptAnalyzer' = '$($script:pins['PSScriptAnalyzer'])' } }"
    $r = Invoke-RunnerWithoutModule -Runner $runner -RunnerDir $mirrorPs -FixtureRoot (Join-Path $TestDrive "noglob-fx-$runner") -StubAnalyzer -PinFileContent $content
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match ([regex]::Escape('lint input missing: ./tests/*.Tests.ps1'))
  }

  It "<runner> exits 1 when the analyzer records an error" -ForEach @(
    @{ runner = 'run-lint.ps1' }
    @{ runner = 'run-tests.ps1' }
  ) {
    $content = "@{ Test = @{ 'PSScriptAnalyzer' = '$($script:pins['PSScriptAnalyzer'])' } }"
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot (Join-Path $TestDrive "boom-$runner") -StubAnalyzer -AnalyzerBody "Write-Error 'boom'" -PinFileContent $content
    $r.TimedOut | Should -BeFalse
    $r.ExitCode | Should -Be 1
    $r.Output | Should -Match 'PSScriptAnalyzer failed on .*boom'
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
    $r = Invoke-RunnerWithoutModule -Runner $runner -FixtureRoot $root
    $r.TimedOut | Should -BeFalse
    $line = @($r.Output -split "`r?`n" | Where-Object { $_ -like 'PSMP=*' })
    $line.Count | Should -Be 1
    $allUsers = if ($IsWindows) { Join-Path -Path $env:ProgramFiles -ChildPath 'PowerShell' -AdditionalChildPath 'Modules' } else { '/usr/local/share/powershell/Modules' }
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

  It "adds -SkipPublisherCheck to Pester only, and only on Windows" {
    Mock Install-Module { } -ParameterFilter { $Name -eq 'Pester' -and $SkipPublisherCheck }
    Mock Install-Module { } -ParameterFilter { $Name -eq 'PSScriptAnalyzer' -and -not $SkipPublisherCheck }
    Install-TestModule -Windows $true
    Should -Invoke Install-Module -Times 1 -Exactly -ParameterFilter { $Name -eq 'Pester' -and $SkipPublisherCheck }
    Should -Invoke Install-Module -Times 1 -Exactly -ParameterFilter { $Name -eq 'PSScriptAnalyzer' -and -not $SkipPublisherCheck }
  }

  It "stops at the first failed install and never reaches the next module" {
    # A non-terminating error: only the call's own -ErrorAction Stop turns it into a throw.
    Mock Install-Module { Write-Error 'gallery unreachable' } -ParameterFilter { $Name -eq 'Pester' }
    Mock Install-Module { } -ParameterFilter { $Name -eq 'PSScriptAnalyzer' }
    { Install-TestModule -Windows $false } | Should -Throw '*gallery unreachable*'
    Should -Invoke Install-Module -Times 0 -Exactly -ParameterFilter { $Name -eq 'PSScriptAnalyzer' }
  }

  It "installs nothing when dot-sourced" {
    . (Join-Path $script:powershellDir 'install-test-modules.ps1')
    Should -Invoke Install-Module -Times 0 -Exactly
  }

  It "decides -SkipPublisherCheck from the host OS when -Windows is not passed" {
    Mock Install-Module { } -ParameterFilter { $Name -eq 'Pester' }
    Mock Install-Module { } -ParameterFilter { $Name -eq 'PSScriptAnalyzer' }
    Install-TestModule
    if ($IsWindows) {
      Should -Invoke Install-Module -Times 1 -Exactly -ParameterFilter { $Name -eq 'Pester' -and $SkipPublisherCheck }
    } else {
      Should -Invoke Install-Module -Times 0 -Exactly -ParameterFilter { $SkipPublisherCheck }
    }
  }

  It "does not pass -SkipPublisherCheck off Windows" {
    Mock Install-Module { } -ParameterFilter { -not $SkipPublisherCheck }
    Install-TestModule -Windows $false
    Should -Invoke Install-Module -Times 2 -Exactly -ParameterFilter { -not $SkipPublisherCheck }
  }
}
