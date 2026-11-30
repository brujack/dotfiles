# PowerShell World-Class Pass, PR 1 Implementation Plan

spec: docs/superpowers/specs/2026-11-29-powershell-worldclass-design.md
scope: P1

> **Status: DONE** — merged as dotfiles#510 (6d626be1), 2026-11-30. Baselines note: the setup_windows.ps1 lint baseline was wrong (9 findings, not 0; the probe auto-loaded ./PSScriptAnalyzerSettings.psd1), so Task 7 was widened to add per-site suppressions there.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tests for uncovered paths that survive PR 2, lint over every PowerShell file (tests included), and a restructure of the scripts, with no behaviour change on a real machine.

**Architecture:** The two runners share `powershell/runner-common.ps1`. `setup_windows.ps1` gains a data file for its package list, small path/link helpers and an `Invoke-Main` entry point behind a dot-source guard. `profile.ps1` gains `Initialize-ShellTool`. Analyzer exclusions become per-site suppressions.

**Tech Stack:** pwsh 7.7, Pester 6.2.0, PSScriptAnalyzer 1.25.0 (pinned in `powershell_module_pins.psd1`, `Test` section).

## Global Constraints

- N1: no module split (`.psm1`) of `setup_windows.ps1`.
- N2: no PSResourceGet migration, no pruning of installed module versions, no change to how `Install-PinnedModule` scans installed modules.
- N3: no firewall policy change.
- N4: PR 1 changes no behaviour on a real machine; `Invoke-Main` keeps today's `$IsWindows` guard.
- N5: no test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry, execution-policy, `wsl`, `git`, `ssh`, `npm`, `Install-Module`, `Update-Module`, `Set-PSRepository` or `shutdown.exe` command, and none writes outside TestDrive.
- N6 / R27: the 90% coverage floor is not lowered and no script leaves the coverage path (`setup_windows.ps1`, `../install_powershell_modules.ps1`, `../update_powershell_modules.ps1`, `../profile.ps1`).
- Every task's aggregate gate is `make -C powershell test` (lint, Pester, coverage floor). Measured on master 4c2dd7ae/38bee0dc: rc 0 in 100 s on `claude`, 179 passed, 5 skipped, coverage 96.26%. It is under the 600 s Bash cap, so tasks run it in the foreground.
- Work happens only in the implementation worktree named in the dispatch; never in `/home/bruce/git-repos/personal/dotfiles`.

## Baselines (measured 2026-11-29, PSScriptAnalyzer 1.25.0, pwsh 7.7.0, Linux)

- Test files under default rules minus `PSAvoidGlobalVars`/`PSReviewUnusedParameter`: 18 findings (`PSAvoidUsingPositionalParameters` 9, `PSUseSingularNouns` 4, `PSUseDeclaredVarsMoreThanAssignments` 2, `PSUseShouldProcessForStateChangingFunctions` 2, `PSAvoidAssignmentToAutomaticVariable` 1). The two excluded rules account for 58 and 52 more.
- New production targets under today's settings: `run-lint.ps1` 4 and `run-tests.ps1` 4 positional `Join-Path`, `run-tests.ps1` 2 `PSAvoidUsingWriteHost`; `install-test-modules.ps1` 0.
- With the two exclusions removed (R7): `PSAvoidUsingInvokeExpression` fires 4 times, all in `profile.ps1` (lines 72, 80, 90, 101); `setup_windows.ps1` has 0 findings under default rules (its `Invoke-Expression` at line 223 is not flagged); `PSUseShouldProcessForStateChangingFunctions` fires nowhere in production files.

## Verification (session level)

- `make -C powershell test` exits 0 with `Coverage:` at or above 90 on Linux, and the `powershell` and `powershell-windows` CI jobs are green (V1).
- `cd powershell && pwsh -NoProfile -File ./run-lint.ps1` exits 0 and lints 8 production files plus every `tests/*.Tests.ps1`.
- `git diff origin/master -- powershell/setup_windows.ps1` changes no command a real run executes: the same cmdlets and natives in the same order, with the same arguments (read in Phase 3 bug-scan against N4).

---

### Task 1: Lint the test files

```yaml-task
id: 1
description: Add PSScriptAnalyzerSettings.Tests.psd1 and fix every finding it reports in tests/*.Tests.ps1 (lint cleanup, no behaviour change, so no red test)
role: executor
model: sonnet
tdd: not-applicable
requirements: [R2, R27]
acceptance:
  - cmd: test -f powershell/PSScriptAnalyzerSettings.Tests.psd1
    exit_code: 0
  - cmd: 'cd powershell && pwsh -NoProfile -Command ''Import-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -ErrorAction Stop; $n = @(Get-ChildItem tests/*.Tests.ps1 | ForEach-Object { Invoke-ScriptAnalyzer -Path $_.FullName -Settings ./PSScriptAnalyzerSettings.Tests.psd1 -ErrorAction Stop }).Count; Write-Output "findings=$n"; exit [int]($n -ne 0)'''
    exit_code: 0
    stdout_match: '^findings=0$'
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/PSScriptAnalyzerSettings.Tests.psd1, powershell/tests/setup_windows.Tests.ps1, powershell/tests/profile.Tests.ps1, powershell/tests/runners.Tests.ps1, powershell/tests/install_powershell_modules.Tests.ps1, powershell/tests/update_powershell_modules.Tests.ps1]
depends_on: []
```

**Gate note:** the findings-count gate alone passes on the base tree (measured: a missing settings path is not an error to `Invoke-ScriptAnalyzer`), so the `test -f` gate before it is what makes the pair fail on the base; with the file present and nothing fixed the count is 18.

**Files:** create `powershell/PSScriptAnalyzerSettings.Tests.psd1` as exactly `@{ ExcludeRules = @('PSAvoidGlobalVars', 'PSReviewUnusedParameter') }` with a comment that global stub functions and mock parameter lists are the Pester pattern. Fix the 18 baseline findings in the five test files: named parameters for positional calls, singular nouns for test-local helper names (rename every caller), remove or use unused assignments, rename the variable assigned to an automatic variable. A test-local function flagged by `PSUseShouldProcessForStateChangingFunctions` gets a `[Diagnostics.CodeAnalysis.SuppressMessageAttribute(...)]` with a justification rather than a `-WhatIf` it never honours. No test changes what it asserts.

**Interfaces:** Produces `powershell/PSScriptAnalyzerSettings.Tests.psd1`, used by Task 2's runner.

### Task 2: Shared runner code and lint of both target lists

```yaml-task
id: 2
description: Move the shared runner opening into runner-common.ps1, lint the production and test lists from both runners, name the pinned Pester in the coverage message, and test the lint-input-missing and analyzer-error exits
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R9, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'cd powershell && pwsh -NoProfile -File ./run-lint.ps1'
    exit_code: 0
  - cmd: '! command grep -n "PSModulePath\|Import-PowerShellDataFile\|Import-Module PSScriptAnalyzer" powershell/run-lint.ps1 powershell/run-tests.ps1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/runner-common.ps1, powershell/run-lint.ps1, powershell/run-tests.ps1, powershell/Makefile, powershell/tests/runners.Tests.ps1]
depends_on: [1]
```

**Files:** `powershell/runner-common.ps1` holds, moved verbatim in behaviour from the runners: `Set-Location -LiteralPath $PSScriptRoot` (of the runner; pass or recompute it), the Documents/PSModulePath setup, the pin read with `$pinError` and the override warning, the pinned PSScriptAnalyzer import, `$ProductionTargets` = `./run-lint.ps1`, `./run-tests.ps1`, `./runner-common.ps1`, `./install-test-modules.ps1`, `./setup_windows.ps1`, `../install_powershell_modules.ps1`, `../update_powershell_modules.ps1`, `../profile.ps1`, `$TestTargets` = `Get-ChildItem ./tests/*.Tests.ps1` paths, and a function `Invoke-Lint` that checks every input exists (`lint input missing: <path>`, exit 1), lints the production list with `./PSScriptAnalyzerSettings.psd1` and the test list with `./PSScriptAnalyzerSettings.Tests.psd1`, and exits 1 on any analyzer error (`PSScriptAnalyzer failed on <file>: ...`) or finding. `run-lint.ps1` and `run-tests.ps1` dot-source it and call `Invoke-Lint`; neither repeats any of it. Fix the 10 baseline findings in the moved code (named `Join-Path` parameters; `Write-Output` for the coverage line). `run-tests.ps1`'s message becomes `Pester $pesterVersion returned no CodeCoverage result` (R9). Makefile `help` text for `lint` says it lints every PowerShell script and test file.

**Tests first (runners.Tests.ps1):** (a) copy the runner files, both settings files, the scripts and `tests/` into a TestDrive tree mirroring the repo, delete one production target, run `run-lint.ps1` there through `Invoke-RunnerWithoutModules`-style child process with the stub analyzer: exit 1 and output contains `lint input missing:`; (b) a stub analyzer whose `Invoke-ScriptAnalyzer` calls `Write-Error 'boom'`: exit 1 and output contains `PSScriptAnalyzer failed on`; (c) update the AST test `lints install-test-modules.ps1 along with the other scripts` to read `$ProductionTargets` from `runner-common.ps1` and assert all eight entries. Watch (a) and (b) fail before the move only if they exercise new behaviour; if they pass on the old runners, record that they pin existing behaviour and prove each with a mutant (delete the existence check, then the `$analyzerErrors` check: each test must go red).

**Interfaces:** Produces `runner-common.ps1` with `$ProductionTargets`, `$TestTargets`, `Invoke-Lint`, `$testPins`.

### Task 3: Package list as data

```yaml-task
id: 3
description: Move the Chocolatey package list to choco_packages.psd1 read by Get-ChocoPackageList, and make the tests count from it
role: executor
model: sonnet
tdd: required
requirements: [R4, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -nE "Times 66|66-entry" powershell/tests/setup_windows.Tests.ps1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/choco_packages.psd1, powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [2]
```

**Files:** `powershell/choco_packages.psd1` is `@{ Packages = @( ... ) }` with today's 66 names in today's order. `Get-ChocoPackageList` returns `(Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'choco_packages.psd1')).Packages`; `Install-ChocolateyPackage` loops over it. Everything else in `Install-ChocolateyPackage` is unchanged (PR 2 changes the `choco list` call). Tests: a new test asserts `Get-ChocoPackageList` returns the file's entries in order with no duplicates; every `-Times 66` becomes `-Times $script:packageCount` from `@(Get-ChocoPackageList).Count`. Red first: the `Get-ChocoPackageList` test fails before the function exists.

### Task 4: Link and path helpers

```yaml-task
id: 4
description: Add Test-IsLinkTo, Get-AiConfigPath and Get-DotfilesRepoPath, use them at every site, replace throw $_.Exception.Message with throw, and fix New-SafeLink's backup comment
role: executor
model: sonnet
tdd: required
requirements: [R5, R9, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -n "throw \$_.Exception.Message" powershell/setup_windows.ps1'
    exit_code: 0
  - cmd: '[ "$(command grep -c "''git-repos'', ''personal''" powershell/setup_windows.ps1)" -le 3 ]'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [3]
```

**Files:** `Test-IsLinkTo -Item <FileSystemInfo> -Target <string>` returns `$true` only when `LinkType` is `SymbolicLink` or `Junction`, the first stored target is rooted, and `ConvertTo-NormalisedPath` of both are equal; used in `New-SafeLink` and `Set-PowerShellProfile`. `Get-AiConfigPath` and `Get-DotfilesRepoPath` return `Join-DotfilesPath (Get-DotfilesHome) 'git-repos', 'personal', '<repo>'`; used in `Install-AiConfig`, `Set-ClaudeConfig`, `Set-CursorConfig`, `Set-PowerShellProfile`, `Copy-GitConfig`. Before: 6 lines containing `'git-repos', 'personal'` (measured with the gate's `grep -c`); after: at most 3 (the two helpers and `New-DirectoryStructure`). The three `throw $_.Exception.Message` become `throw`. `New-SafeLink`'s comment at the backup branch says it takes any item that is not a symbolic link or junction. Tests first: `Test-IsLinkTo` true/false cases (symlink to target, symlink elsewhere, relative stored target, regular file, `$null` LinkType) and both helpers' paths under the TestDrive home; one test asserts a rethrown error keeps its original exception type.

### Task 5: Invoke-Main

```yaml-task
id: 5
description: Move the dispatcher into Invoke-Main behind a dot-source guard, keeping the IsWindows guard, and test Update-PowerShellModule itself instead of an AST copy
role: executor
model: sonnet
tdd: required
requirements: [R8, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -n "ParseFile" powershell/tests/setup_windows.Tests.ps1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [4]
```

**Files:** `function Invoke-Main { param([switch]$Setup, [switch]$Update, [bool]$OnWindows = [bool]$IsWindows) if ($OnWindows) { if ($Setup) { Invoke-DotfilesSetup }; if ($Update) { Invoke-DotfilesUpdate } } }` and, last in the file, `if ($MyInvocation.InvocationName -ne '.') { Invoke-Main -Setup:$setup -Update:$update }`. Tests first: `Invoke-Main` with `-OnWindows $true` calls setup then update for both switches, neither for none, and nothing with `-OnWindows $false`. Replace the `Update-PowerShellModule` AST test with one that calls the real function: the file-level default mock replaces the command name, so call the original body through `${function:Update-PowerShellModule}` (or scope the default mock to the Describe blocks that need it); keep the fixture/decoy assertions. The body's only call is `& (Get-UpdateModulesScriptPath)`, and the test mocks `Get-UpdateModulesScriptPath` to the TestDrive fixture before calling it, so no real updater, `Install-Module`, `Update-Module` or `Set-PSRepository` can run (N5); the file-level throwing stubs for those cmdlets stay in place as a backstop.

### Task 6: Coverage of paths PR 2 keeps

```yaml-task
id: 6
description: Add the R1 setup_windows tests (call order, update catch, missing feature, throwing update search, real MyDocuments branch), each proven by a named mutant
role: executor
model: sonnet
tdd: required
requirements: [R1, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/tests/setup_windows.Tests.ps1]
depends_on: [5]
```

**Tests (all pin today's behaviour, so each is proven by a mutant applied to a scratch copy, reported with the red output):** (1) `Invoke-DotfilesSetup` calls its 12 steps in source order (record names in a list from mocks); mutant: swap two calls. (2) `Invoke-DotfilesUpdate` order: choco upgrade, update modules, ai-config, profile, npm, Windows Update; mutant: swap two. (3) `Invoke-DotfilesUpdate` when `Update-PowerShellModule` throws: rethrows with the same message and runs no later step; mutant: drop the rethrow. (4) `Enable-RequiredWindowsOptionalFeature` when `Get-WindowsOptionalFeature` returns nothing for a feature (absent on the edition): no `Enable-WindowsOptionalFeature` call for it, no throw; mutant: enable unconditionally. (5) `Install-WindowsUpdate` when `Search` throws: the error propagates, nothing downloads or installs, `shutdown.exe` is never called. (6) `Set-PowerShellProfile` with `$script:DocumentsOverride` unset: mock `Test-Path` true, `New-SafeLink`, `Get-Item` (returns `$null`) and assert the link path is under `[Environment]::GetFolderPath('MyDocuments')`; nothing writes (N5). Mutants live only in scratch copies, never committed.

### Task 7: Profile shell tools and per-site suppressions

```yaml-task
id: 7
description: Add Initialize-ShellTool to profile.ps1 for starship and zoxide, drop the PowerShell 5 branch, and replace the two analyzer exclusions with per-site suppressions
role: executor
model: sonnet
tdd: required
requirements: [R6, R7, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -nE "PSUseShouldProcessForStateChangingFunctions|PSAvoidUsingInvokeExpression" powershell/PSScriptAnalyzerSettings.psd1'
    exit_code: 0
  - cmd: '! command grep -n "PSVersion.Major -lt 6" profile.ps1'
    exit_code: 0
max_retries: 3
files_touched: [profile.ps1, powershell/tests/profile.Tests.ps1, powershell/PSScriptAnalyzerSettings.psd1]
depends_on: [2]
```

**Files:** `Initialize-ShellTool -Name <string> -InitArgs <string[]> -OnUnix <bool>` resolves `<name>` on Unix and `<name>.exe` on Windows with today's bare `Get-Command` (PR 2 adds `-ErrorAction SilentlyContinue`), runs `Invoke-Expression ((& $exe @InitArgs) | Out-String)` when found and prints `<exe> not installed` otherwise; it carries `[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingInvokeExpression', '', Justification = 'starship and zoxide emit their shell integration as script text; there is no other way to load it')]`. Called as `Initialize-ShellTool -Name starship -InitArgs init, powershell` and `-Name zoxide -InitArgs init, --hook, pwd, powershell`. `PSScriptAnalyzerSettings.psd1` loses both exclusions (`@{}` with a comment that suppressions are per site). Tests first: on each OS value, found runs the tool with exactly those arguments and evaluates its output; missing prints the `not installed` line; update existing profile tests that asserted the old inline blocks.

## Non-goal check

Reviewer verdicts (fresh reviewer, 2026-11-29): N1, N2, N3, N6, N7 CLEAR; N4 and N5 UNCLEAR; no CONFLICT.

- **N4 UNCLEAR.** Quote: "Task 7 drops the PowerShell 5 branch in profile.ps1 ... changes behaviour on a real machine if Windows PowerShell 5.1 ever loads the profile. Task 4 also changes `throw $_.Exception.Message` to a bare `throw`, which changes the type of the propagated error." Resolution, no plan change: `Set-PowerShellProfile` links only `Documents\PowerShell\profile.ps1`, which pwsh loads; nothing in the repo links `Documents\WindowsPowerShell` (`grep -n WindowsPowerShell powershell/setup_windows.ps1` returns nothing), so 5.1 never loads the repo profile and the removed branch never ran. For the bare `throw`: no `catch [Type]` exists in any repo PowerShell script (`grep -n 'catch \[' powershell/*.ps1 *.ps1` returns nothing), the message text is unchanged, and R5 requires the change; Task 4 already asserts the rethrown error keeps its original exception type.
- **N5 UNCLEAR.** Quote: "Task 5 calls the real body of `Update-PowerShellModule` ... could run a real Update-Module, Install-Module or Set-PSRepository." Resolution, plan revised. Task 5 before: "keep the fixture/decoy assertions." After: "keep the fixture/decoy assertions. The body's only call is `& (Get-UpdateModulesScriptPath)`, and the test mocks `Get-UpdateModulesScriptPath` to the TestDrive fixture before calling it, so no real updater, `Install-Module`, `Update-Module` or `Set-PSRepository` can run (N5); the file-level throwing stubs for those cmdlets stay in place as a backstop."
