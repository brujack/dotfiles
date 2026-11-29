# PowerShell Real Testing Implementation Plan

> **Status: DONE** (dotfiles#509, merged 2026-11-29)

spec: docs/superpowers/specs/2026-11-28-powershell-real-testing-design.md

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run every PowerShell test on Windows as well as Linux, make the tests check real effects safely, fix the defects that exposes, and deliver the profile to Windows.

**Architecture:** A pinned `powershell-windows` CI job beside the Linux one; a `Get-DotfilesHome` / `$script:DocumentsOverride` seam pair with a fail-closed TestDrive guard; throwing default mocks for every machine-changing command; `New-SafeLink`, `Install-WSL`, `Set-PowerShellProfile` and `profile.ps1` fixes driven by those tests; coverage widened to all four scripts at the end.

**Tech Stack:** pwsh 7.7, Pester 6.2.0, PSScriptAnalyzer 1.25.0, GitHub Actions (`ubuntu-24.04`, `windows-2025`), bats for the workflow tests.

## Global Constraints

- Worktree: `/home/bruce/git-repos/personal/dotfiles-wt-psreal`, branch `feat/powershell-real-testing`, from `origin/master`.
- **No test may touch the real home.** Never run a real-effect test against a function that still builds a path from `~`. Before running Pester in Task 3, `grep -n "~/" powershell/setup_windows.ps1` must print nothing for the function under test.
- Never `pkill`/`killall`; never install modules into the real `HOME`; never run `Install-Module`, `choco`, `wsl`, `git` or `npm` for real from a test (N3). A mutant must keep the throwing default mocks in place.
- Pins: Pester `6.2.0`, PSScriptAnalyzer `1.25.0` (spec R4). Floor 90% coverage, never lowered (N5).
- Do not edit `CLAUDE.md` (at its 85000-byte ceiling, 84973 measured): stale lines go to the Backlog (Task 10).
- Order deviation, stated: spec Design §8 lands every test before its fix. For the path fix (R5) that is unsafe: real-effect tests against code still using `~` write to the real home on `claude`. R5 lands with its tests in Task 3; V2's "before the fixes" run covers the `New-SafeLink` normalisation and `Install-WSL` tests (Tasks 4 and 6), which are safe red.
- PowerShell task gates: `make -C powershell lint` and `make -C powershell test` (20 s). The root `make test` (bats) does not run pwsh; only Task 1 touches files it reads, and the orchestrator runs it after Task 1.

## Verification

- Session-level: `make -C powershell test` green on `claude` with `Coverage: N%`, N ≥ 90, after Task 9; the PR's `powershell` and `powershell-windows` jobs both green with coverage ≥ 90 in each log (V1).
- Edge cases: Linux runs assert symlinks only (junctions are no-ops there); the second-run test counts links first; `WSL_UTF8` unset vs set; `Microsoft.PowerShell_profile.ps1` absent, a repo link, a foreign file; `Documents\PowerShell` absent.

## Orchestrator steps

- [ ] O1. Create the worktree; `make install-hooks` is already shared.
- [ ] O2. After Task 1: root `make test </dev/null` green; push; `gh pr create --draft`; `gh pr checks <n> --watch`; record the `powershell-windows` baseline (pass or the failing test names) for the PR body.
- [ ] O3. After Tasks 4 and 6 (tests only): push; record the `powershell-windows` failing test names (V2).
- [ ] O4. After Task 10: push; `gh pr checks --watch`; both PowerShell jobs green with coverage in the log (V1); Phase 3; `gh pr ready`.

---

### Task 1: Pinned test modules, Windows CI job

```yaml-task
id: 1
description: Pin Pester and PSScriptAnalyzer in the pin file, load them by exact version in the runners and CI, and add the windows-2025 job to auto-merge
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R4, R23]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: bats tests/scripts/ci_runner_pins.bats tests/scripts/ci_test_shard.bats
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [powershell_module_pins.psd1, powershell/install-test-modules.ps1, powershell/run-tests.ps1, powershell/run-lint.ps1, powershell/tests/runners.Tests.ps1, .github/workflows/ci.yml, tests/scripts/ci_runner_pins.bats, tests/scripts/ci_test_shard.bats]
depends_on: []
```

- Add `Test = @{ 'Pester' = '6.2.0'; 'PSScriptAnalyzer' = '1.25.0' }` to `powershell_module_pins.psd1` with a comment that `Get-ModulePin` and `Import-PinnedModule` read only `Common`/`Unix`.
- New `powershell/install-test-modules.ps1`: reads `Test`, runs `Install-Module <name> -RequiredVersion <v> -Scope CurrentUser -Force -Repository PSGallery`, adding `-SkipPublisherCheck` when `$IsWindows`. Add it to `run-lint.ps1`'s `$targets`.
- `run-tests.ps1` / `run-lint.ps1`: `Import-Module <name> -RequiredVersion <pin from Test>`; on failure `Write-Error "<name> <v> cannot be loaded. Install it: pwsh -NoProfile -File ./install-test-modules.ps1"; exit 1`.
- `run-tests.ps1` / `run-lint.ps1` take Documents from `$env:DOTFILES_PS_DOCUMENTS` when set, else `[Environment]::GetFolderPath('MyDocuments')` (on Windows the known folder ignores `USERPROFILE`, so only an override can move it).
- `runners.Tests.ps1`: expect the new messages; remove `-Skip:$IsWindows` (line 65); the child gets `DOTFILES_PS_DOCUMENTS`, `HOME` and `USERPROFILE` under TestDrive and runs with its working directory under TestDrive; assert the child's `PSModulePath` names no path outside TestDrive except `$PSHOME` and the AllUsers path (else the runner's CurrentUser Pester, installed under the real Documents, loads and the child re-runs the whole suite).
- `ci.yml`: `powershell` installs via `pwsh -NoProfile -File ./powershell/install-test-modules.ps1`; new `powershell-windows` job: `runs-on: windows-2025` with the comment "pinned rather than windows-latest (same image today) so an image migration cannot turn this required job red with no code change", `timeout-minutes: 10`, `permissions: contents: read`, checkout at the same SHA as `powershell`, `shell: pwsh` steps: install script, then `pwsh -NoProfile -File ./run-lint.ps1` and `./run-tests.ps1` with `working-directory: powershell`; no `paths` filter, no `continue-on-error`. Add it to `auto-merge`'s `needs:`.
- bats: `powershell-windows` runs on `windows-2025`, has `timeout-minutes: 10`, `contents: read`, no `continue-on-error`, no `paths`; `auto-merge` needs include it; neither job's install step contains a literal `6.2.0`.

### Task 2: Fail-closed default mocks and environment restore

```yaml-task
id: 2
description: Throwing default mocks for every machine-changing command, filtered mocks with exact-argument assertions, and environment restore in every test file
role: executor
model: sonnet
tdd: required
requirements: [R11, R12]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/tests/setup_windows.Tests.ps1, powershell/tests/install_powershell_modules.Tests.ps1, powershell/tests/update_powershell_modules.Tests.ps1, powershell/tests/profile.Tests.ps1, powershell/tests/runners.Tests.ps1]
depends_on: [1]
```

- `setup_windows.Tests.ps1` top-level `BeforeAll`: for `choco`, `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, `Set-WindowsExplorerOptions`, `Get-UpdateSession`, `Get-UpdateSearcher`, `Get-UpdateInstaller`, `shutdown.exe`, `Set-ItemProperty`, `Set-ExecutionPolicy`, `wsl`, `git`, `npm`: keep the stub-when-absent, then `Mock <c> { throw "unmocked call: <c> $args" }` unconditionally (the `Get-Update*` wrappers are script functions: mock after dot-sourcing).
- Every other mock of those commands gets a `-ParameterFilter`; replace bare `Mock choco { @() }` (lines ~61, 70, 79, 90, 533) with filtered ones; each test asserts `Should -Invoke <c> -Exactly -Times N -ParameterFilter {...}`.
- Install and update test files, and `setup_windows.Tests.ps1`: the same throwing defaults for `Install-Module`, `Update-Module`, `Set-PSRepository`; their existing mocks become filtered.
- All five files: save `$env:HOME`, `$env:USERPROFILE`, `$env:APPDATA`, `(Get-PSProvider FileSystem).Home` in the top `BeforeAll`, restore in `AfterAll` (restore an unset variable by removing it). Remove the unrestored `$env:APPDATA = ...` in `Set-CursorConfig`'s `BeforeEach`.
- Mutation proof (report it): drop one filter so a call is unmatched; the test must fail with `unmocked call:`.

### Task 3: Home seam, path fix, real-effect link tests

```yaml-task
id: 3
description: Add Get-DotfilesHome, build every path from it, and test the five linking functions against TestDrive behind a fail-closed guard
role: executor
model: sonnet
tdd: required
requirements: [R5, R8, R9, R10]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -n "~/" powershell/setup_windows.ps1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [2]
```

- Order inside the task (safety): first add `function Get-DotfilesHome { if ($script:DotfilesHomeOverride) { $script:DotfilesHomeOverride } else { [Environment]::GetFolderPath('UserProfile') } }` and rewrite `Install-AiConfig`, `New-DirectoryStructure`, `Copy-GitConfig`, `Set-ClaudeConfig`, `Set-CursorConfig` to `Join-Path (Get-DotfilesHome) ...` with the existing mock tests green; only then write real-effect tests.
- Real-effect file guard in `BeforeAll`: set `$script:DotfilesHomeOverride = Join-Path $TestDrive 'home'` and `$env:APPDATA = Join-Path $TestDrive 'appdata'`, then `if (-not ((Get-DotfilesHome).StartsWith($TestDrive) -and $env:APPDATA.StartsWith($TestDrive))) { throw 'real-effect tests refuse a home outside TestDrive' }`.
- Fixture: `<home>/git-repos/personal/ai-config/.claude/{settings.json,CLAUDE.md,skills/,commands/,standards/}`, `.cursor/{plugins,rules,skills-cursor,User/settings.json,User/keybindings.json,User/snippets}`, `<home>/git-repos/personal/dotfiles/.gitconfig_windows`.
- Replace the mock-only tests of `New-DirectoryStructure`, `Copy-GitConfig`, `New-SafeLink`, `Set-ClaudeConfig`, `Set-CursorConfig` with ones asserting directories, file contents and `(Get-Item <link>).Target` on disk; no mock of `New-Item`/`Copy-Item`/`Remove-Item`/`Move-Item` except call-through. `New-SafeLink`'s backup-restore branch: a relative junction target throws for real on Linux (measured), keep that case.
- Junction assertions `-Skip:(-not $IsWindows)`; symlink assertions run everywhere.
- `Install-AiConfig` stays argument-checked (`git` filtered mocks) with the clone path under TestDrive.

### Task 4: New-SafeLink normalisation tests (red)

```yaml-task
id: 4
description: Failing tests for normalised target comparison and the counted second-run check, committed before the fix
role: executor
model: sonnet
tdd: required
requirements: [R6, R7]
acceptance:
  - cmd: 'cd powershell && ! pwsh -NoProfile -File ./run-tests.ps1'
    exit_code: 0
    stdout_match: '\[-\] .*normalis'
max_retries: 3
files_touched: [powershell/tests/setup_windows.Tests.ps1]
depends_on: [3]
```

- `New-SafeLink`: an existing symlink whose target is the wanted path with a `/./` segment or a trailing separator counts as already linked (spy shows no `New-Item`). Red on current code (string compare).
- R7: run `Set-ClaudeConfig`; count links created (Linux: symlinks only, 2; Windows: all 5; assert > 0); run again with `Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }`; assert every counted link still resolves and `Should -Invoke New-Item -Exactly -Times 0` (Linux: `-ParameterFilter { $ItemType -eq 'SymbolicLink' }`). Same for `Set-CursorConfig` (Linux 2 file links). Never use `Microsoft.PowerShell.Management\New-Item` in the spy (call-depth overflow, measured).
- Commit only tests; the red set is the normalisation test. Report the exact failing names.

### Task 5: New-SafeLink normalised comparison (fix)

```yaml-task
id: 5
description: Compare existing and wanted link targets as normalised full paths
role: executor
model: sonnet
tdd: required
requirements: [R6]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1]
depends_on: [4]
```

- Helper `function ConvertTo-NormalisedPath([string]$Path) { [IO.Path]::GetFullPath($Path).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) }`; `New-SafeLink` compares `ConvertTo-NormalisedPath $existing.Target` to `ConvertTo-NormalisedPath $Target`.
- Mutation proof: revert to `-eq` string compare; Task 4's test fails.

### Task 6: Install-WSL tests (red)

```yaml-task
id: 6
description: Failing tests for the three wsl --status shapes and WSL_UTF8 handling, committed before the fix
role: executor
model: sonnet
tdd: required
requirements: [R14]
acceptance:
  - cmd: 'cd powershell && ! pwsh -NoProfile -File ./run-tests.ps1'
    exit_code: 0
    stdout_match: '\[-\] .*(NUL|WSL_UTF8)'
max_retries: 3
files_touched: [powershell/tests/setup_windows.Tests.ps1]
depends_on: [5]
```

- Shapes: `"Default Version: 2"` plain; the same with `` `0 `` after every character; text without it. Assert `--install` `-Exactly -Times 1` only for the third, `--status` `-Exactly -Times 1` in each.
- In the `--status` mock record `$env:WSL_UTF8` into a script variable; assert `'1'`. After the call assert the prior value is back: one case with `$env:WSL_UTF8 = 'x'` before, one with it removed (`Test-Path env:WSL_UTF8` false after).
- Red on current code: the NUL case and both `WSL_UTF8` cases.

### Task 7: Install-WSL fix

```yaml-task
id: 7
description: Read wsl --status under WSL_UTF8=1, restore the variable, strip NULs before matching
role: executor
model: sonnet
tdd: required
requirements: [R13]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1]
depends_on: [6]
```

- Save `$prev = $env:WSL_UTF8` and whether it existed; set `'1'`; `try { $status = (wsl --status | Out-String) -replace "`0", '' } finally { restore or Remove-Item env:WSL_UTF8 }`; `if ($status -notmatch 'Default Version: 2') { wsl --install }`.
- Mutation proof: drop the `-replace`; the NUL test fails.

### Task 8: Set-PowerShellProfile

```yaml-task
id: 8
description: Link the Windows profile from setup and update, remove a redundant CurrentHost link, back up any other file
role: executor
model: sonnet
tdd: required
requirements: [R15]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [7]
```

- `Set-PowerShellProfile`: `$docs = if ($script:DocumentsOverride) { $script:DocumentsOverride } else { [Environment]::GetFolderPath('MyDocuments') }`; create `<docs>/PowerShell` if absent; `New-SafeLink -Target (Join-Path (Get-DotfilesHome) 'git-repos/personal/dotfiles/profile.ps1') -Link <docs>/PowerShell/profile.ps1`; for `Microsoft.PowerShell_profile.ps1`: a link whose normalised target equals the repo profile → `.Delete()`; any other existing item → `Move-Item` to `Microsoft.PowerShell_profile.ps1.bak-$(Get-Date -AsUTC -Format yyyyMMddTHHmmssZ)` and `Write-Warning` naming it.
- Call it from `Invoke-DotfilesSetup` (after `Set-CursorConfig`) and `Invoke-DotfilesUpdate` (after `Install-AiConfig`). Also fix `Invoke-DotfilesUpdate`'s cwd-relative `./update_powershell_modules.ps1` (skipped silently from any other directory): move the call into `function Update-PowerShellModule { & (Join-Path $PSScriptRoot '..' 'update_powershell_modules.ps1') }`; dispatcher tests mock `Update-PowerShellModule` (throwing default plus a filtered mock), so no test reaches the real script.
- Real-effect tests under the guard (extend it to `$script:DocumentsOverride`): no `PowerShell` dir; repo-link CurrentHost (removed, nothing else touched); foreign CurrentHost file (renamed, content intact, warning); foreign regular `profile.ps1` (moved to `profile.ps1.bak` by `New-SafeLink`, content intact); second run idempotent. Dispatcher tests assert both callers.

### Task 9: profile.ps1 rework and whole-profile tests

```yaml-task
id: 9
description: OnUnix parameter, else branches, starship and zoxide by name, forced aliases, single module scan, no AWS module, and tests that dot-source the whole profile
role: executor
model: sonnet
tdd: required
requirements: [R16, R17, R18, R19, R20, R21, R23]
acceptance:
  - cmd: make -C powershell lint
    exit_code: 0
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -nE "AWSPowerShell.NetCore|AWSProfile|ShowIdleDisconnect|elseif \(\$IsWindows\)" profile.ps1'
    exit_code: 0
max_retries: 3
files_touched: [profile.ps1, powershell/tests/profile.Tests.ps1]
depends_on: [8]
```

- `profile.ps1`: first statement `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))`; top-level checks use `$OnUnix`; `elseif ($IsWindows)` → `else`; `starship.exe init powershell`, `zoxide.exe init ...` by name; `New-Alias -Force`; delete the three AWS helpers and `AWSPowerShell.NetCore` from both lists; reword the line-44 comment to "the modules this profile imports"; `Import-PinnedModule -OnUnix $OnUnix`; last statement `Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue`.
- `Import-PinnedModule`: `param([string]$PinFile, [bool]$OnUnix = ($IsLinux -or $IsMacOS))`; one `Get-Module -ListAvailable -Name $wanted` call, then pick per name.
- Tests: drop AST extraction; stub when absent and mock the R21 list (`starship`, `starship.exe`, `zoxide`, `zoxide.exe` return `'# init'`); dot-source the profile in each `It` with each `-OnUnix`; assert per branch which mocks ran with what; after load call `Import-PinnedModule -OnUnix $true/$false` and assert the list; `Should -Invoke Get-Module -Exactly -Times 1`; direct tests of `BackOne`, `BackTwo`, `ShowIcons`, aliases; remove both `-Skip:($IsWindows)`.

### Task 10: Coverage over four scripts, docs

```yaml-task
id: 10
description: Widen coverage to all four scripts at 90% per job; ADR, index and Backlog rows
role: executor
model: sonnet
tdd: required
requirements: [R22]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
    stdout_match: 'Coverage: (9[0-9]|100)'
  - cmd: make -C powershell lint
    exit_code: 0
max_retries: 3
files_touched: [powershell/run-tests.ps1, powershell/tests/install_powershell_modules.Tests.ps1, powershell/tests/update_powershell_modules.Tests.ps1, powershell/tests/setup_windows.Tests.ps1, docs/adr/0066-powershell-windows-ci-and-real-effect-tests.md, docs/adr/README.md, docs/superpowers/README.md]
depends_on: [9]
```

- `CodeCoverage.Path = @('./setup_windows.ps1', '../install_powershell_modules.ps1', '../update_powershell_modules.ps1', '../profile.ps1')`. If below 90, add tests for real gaps (not the dispatcher). Report the figure.
- ADR-0066: Windows job as a required gate, the home/Documents seams and guard, fail-closed default mocks; index row. Plan index row; widen the Backlog `CLAUDE.md` PowerShell row to name every stale line (prerequisites, coverage scope, `auto-merge` needs, job timeouts).

## Non-goal check

Reviewer verdicts (fresh reviewer, 2026-11-28): N1, N2, N5, N6 CLEAR; N3, N4, N7 UNCLEAR; no CONFLICT.

- **N3 UNCLEAR.** Quote: "Task 8 fixes the `update_powershell_modules.ps1` path to `$PSScriptRoot/..`, so the dispatcher tests would now reach the real script... Task 2 puts throwing `Update-Module`/`Set-PSRepository` mocks only in the install and update test files". Resolution: Task 8 before: "fix ... to `Join-Path $PSScriptRoot '..' 'update_powershell_modules.ps1'`"; after: the call moves into `Update-PowerShellModule`, which dispatcher tests mock with a throwing default. Task 2 before: throwing module defaults in the install and update files; after: also in `setup_windows.Tests.ps1`.
- **N4 UNCLEAR.** Quote: "Task 1 removes the Windows skip from `runners.Tests.ps1` and points the child's module path at Documents. The plan does not say that path is redirected under TestDrive". Resolution: Task 1 before: "adapt for Windows (the child's module path: Documents, not `HOME`)"; after: the runners honour `DOTFILES_PS_DOCUMENTS`, the child gets it, `HOME`, `USERPROFILE` and its working directory under TestDrive, and a test asserts its module path names nothing outside TestDrive but `$PSHOME` and AllUsers.
- **N7 UNCLEAR.** Quote: "says nothing about a foreign `Documents\PowerShell\profile.ps1` that `New-SafeLink` replaces, and no test covers that case". Resolution: Task 8 adds a test: a foreign regular `profile.ps1` is moved to `profile.ps1.bak` with its content intact.
