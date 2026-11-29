# PowerShell tests that run on Windows and check real effects

- **Date:** 2026-11-28
- **Status:** Draft

## Problem

The PowerShell side of dotfiles (`setup_windows.ps1`, `install_powershell_modules.ps1`,
`update_powershell_modules.ps1`, `profile.ps1`) has been tested far less carefully than the shell
side, and the operator wants real testing before more Windows code lands. Measured on `claude`
(pwsh 7.7.0, Pester 6.2.0, PSScriptAnalyzer 1.25.0) at `2ad1960f` unless stated:

- **No test has ever run on Windows.** CI's only PowerShell job, `powershell`, runs on
  `ubuntu-24.04` (`grep runs-on .github/workflows/*.yml` finds no Windows runner, and `git log -S
windows-latest -- .github` finds none ever). Tests needing Windows carry `-Skip:$IsWindows` and
  run nowhere: `runners.Tests.ps1:65` and `profile.Tests.ps1:89,101`.
- **Most `setup_windows.ps1` tests assert only that a mocked cmdlet was called.**
- **The link functions are broken on every platform.** `Set-ClaudeConfig`, `Set-CursorConfig` and
  `Copy-GitConfig` build paths from `~`, and `New-SafeLink` receives targets that still contain a
  literal `~`. Measured by replaying `Set-ClaudeConfig` against a fake home on Linux: symlinks were
  written with the literal target `~/git-repos/personal/ai-config/.claude/...` (dangling), the
  "already linked" comparison can never match so every run deletes and recreates each link, and
  junction creation was refused ("requires an absolute path for the target") after the existing
  link had been deleted, with no backup to restore. On Windows this is a prediction (V2).
- **`HOME` does not move `~`.** In pwsh, setting `$env:HOME` (or `$env:USERPROFILE`) leaves `$HOME`
  and `~` on the real home; only `(Get-PSProvider FileSystem).Home` moves `~`. So a test that
  "points HOME at TestDrive" and runs these functions for real would act on the operator's live
  home. On `claude` that means `~/.claude/settings.json`, `CLAUDE.md` and `~/.claude/skills`, and
  `Copy-GitConfig` replacing the `~/.gitconfig` link with the Windows config.
- **A missed mock is safe on Linux but not on Windows.** `setup_windows.Tests.ps1` stubs `wsl`,
  `choco`, the DISM and firewall cmdlets only when they are absent. On Windows they all exist, and
  a call that matches none of a command's filtered mocks reaches the real command.
- **`Install-WSL` probably misparses `wsl --status`.** `wsl.exe` writes UTF-16LE, which pwsh reads
  with NUL characters between letters, so `-match "Default Version: 2"` would never match and
  `wsl --install` would run on every setup. This is a prediction (V3).
- **Coverage measures one script.** `run-tests.ps1` sets `CodeCoverage.Path` to
  `./setup_windows.ps1`. Widened to all four scripts, the same suite (98 passed, 0 failed) covers
  69.4%: `setup_windows.ps1` 174/182, `install_powershell_modules.ps1` 36/37,
  `update_powershell_modules.ps1` 3/3, `profile.ps1` 0/85. The profile reports 0% because its
  tests extract two functions from the AST and run them with `Invoke-Expression`; dot-sourcing the
  whole file does attribute coverage (46/85 from one load, measured).
- **The Linux job installs Pester and PSScriptAnalyzer unpinned.**
- **The profile is slow to start.** The operator reports `pwsh` taking minutes to start on the
  Windows machine (not reproduced here: `claude` has none of the pinned modules installed and starts
  in 0.6 s, and the Studio has no profile installed). On the Studio, which has the modules (749
  installed, 12 versions of `AWSPowerShell.NetCore`, 5 of `PSFzf`), the profile's own steps cost:
  a full `Get-Module -ListAvailable` 7.3 s, then per module `AWSPowerShell.NetCore` 2.2 s scan plus
  2.8 s import, `PSFzf` 2.4 s import and `Terminal-Icons` 1.4 s import. `Import-PinnedModule` calls
  `Get-Module -ListAvailable -Name` once per module, each a fresh scan of every module path, and
  imports `AWSPowerShell.NetCore`, the AWS monolith, at every start. The Windows breakdown comes
  from the operator (V4).

**What a Windows runner cannot test.** GitHub-hosted Windows runners have WSL installed but no
Hyper-V, so no WSL2 VM runs (actions/runner-images `Windows2025-Readme.md` lists WSL 3.0.5.0;
runner-images issues #12646 and #11265 describe WSL enabled with no distribution, and
`wsl --install` failing with `HCS_E_HYPERV_NOT_INSTALLED`). The follow-on cruncher ssh work
(`.wslconfig`, the Hyper-V firewall, sshd inside WSL) is therefore not testable on these runners,
and a green Windows job says nothing about it. This harness covers provisioning, linking and
profile code.

Population note: every measured figure is from `claude` (Linux). Every Windows claim is a
prediction for the Windows job to settle (V1 to V3).

## Design

### 1. CI

- A new job `powershell-windows` in `.github/workflows/ci.yml`, `runs-on: windows-2025` with a
  comment to move to `windows-latest` once its image is stable for this job (the same pattern as
  `powershell` on `ubuntu-24.04`), `permissions: contents: read`, `timeout-minutes: 10`. In
  `powershell/` it installs the pinned test modules, then runs `pwsh -NoProfile -File
./run-lint.ps1` and `pwsh -NoProfile -File ./run-tests.ps1` (no `make` on Windows runners). It
  does not publish the coverage badge.
- `auto-merge`'s `needs:` gains `powershell-windows`, with no `continue-on-error`.
- The Linux `powershell` job stays, so every test runs on both.
- Pester `6.2.0` and PSScriptAnalyzer `1.25.0` are pinned in a `Test` section of the existing
  `powershell_module_pins.psd1`, its one source of PowerShell module versions. Both CI jobs install
  exactly those versions, and `run-tests.ps1` and `run-lint.ps1` import them with
  `-RequiredVersion`, failing closed with the install command when the pinned version is missing.
- A Windows-only failure cannot be reproduced on any development machine here; each fix costs a CI
  round trip of roughly ten minutes.

### 2. A home seam, and the `~` fix

- `setup_windows.ps1` gains `function Get-DotfilesHome { if ($script:DotfilesHomeOverride) {
$script:DotfilesHomeOverride } else { [Environment]::GetFolderPath('UserProfile') } }`.
  `New-DirectoryStructure`, `Copy-GitConfig`, `Set-ClaudeConfig` and `Set-CursorConfig` build every
  path with `Join-Path (Get-DotfilesHome) ...`, never `~`. `Set-CursorConfig` keeps `$env:APPDATA`
  for the Cursor user directory.
- So `New-SafeLink` receives absolute targets. This fixes the dangling-link, relink-every-run and
  junction-refused defects above, on every platform.
- Tests set `$script:DotfilesHomeOverride` to a TestDrive directory. Every real-effect test file has
  a guard in `BeforeAll` that throws unless `(Get-DotfilesHome)` starts with `$TestDrive`, so a
  missed override fails before anything runs.

### 3. Test kinds

- **Real effect**, against TestDrive through the seam: `New-DirectoryStructure`, `Copy-GitConfig`,
  `New-SafeLink`, `Set-ClaudeConfig`, `Set-CursorConfig`. Tests assert the files, directories and
  link targets on disk. Junctions exist only on Windows: `New-Item -ItemType Junction` on Linux
  returns nothing, raises no error and creates nothing (measured), so every junction assertion runs
  only on Windows, and the Linux runs assert the symlink halves.
- **Argument-checking mock**, only where a real run would change the machine: Chocolatey,
  `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, the Windows Update COM objects,
  `shutdown.exe`, `Set-ItemProperty` on `HKLM:`, `Set-ExecutionPolicy`, and `wsl`. Each test asserts
  exact arguments with `Should -Invoke -Exactly` and a `-ParameterFilter`.
- **Fail-closed defaults.** `setup_windows.Tests.ps1` defines, for each of those commands, a stub
  function when it is absent and then an unfiltered `Mock <command> { throw "unmocked call: <command> $args" }`
  whether or not it exists. A call no specific mock matches therefore fails the test on both
  platforms instead of reaching the real command.
- **Environment isolation.** Every test file saves `$env:HOME`, `$env:USERPROFILE`, `$env:APPDATA`
  and `(Get-PSProvider FileSystem).Home` in `BeforeAll` and restores them in `AfterAll`; nothing
  sets one without restoring it (today `setup_windows.Tests.ps1` sets `$env:APPDATA` and never
  restores it).

### 4. `Install-WSL`

- `Install-WSL` reads `wsl --status` with `$env:WSL_UTF8 = '1'` set for the call (restored after)
  and also strips NUL characters before matching, so it works whether the output arrives as UTF-8
  or as NUL-interleaved UTF-16. It runs `wsl --install` only when the status does not show
  `Default Version: 2`.
- Tests mock `wsl --status` returning three shapes: plain text with `Default Version: 2`, the same
  text NUL-interleaved as pwsh reads UTF-16, and text without it. They assert `--install` is called
  exactly once for the third and never for the first two, and that `--status` is called exactly
  once in each.
- The real bytes come from the operator: `wsl --status | Format-Hex` on cruncher, recorded in the
  PR (V3). No fixture is captured on a CI runner, whose WSL has no distribution and so cannot
  produce cruncher's shape.

### 5. `profile.ps1`

- The profile gains `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))` as its first statement, uses
  `$OnUnix` for every platform check, and turns each `elseif ($IsWindows)` into `else`, so either
  value selects a branch on any OS. It calls `starship.exe` and `zoxide.exe` by name (they are
  already found with `Get-Command` first) rather than by full path. Its last statement is
  `Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue`, so nothing named `OnUnix` is left in
  an interactive session.
- `Import-PinnedModule` scans once: a single `Get-Module -ListAvailable -Name <every wanted module>`
  call, then picks the pinned version of each from that result.
- `AWSPowerShell.NetCore` is no longer imported at startup; PowerShell autoloads it the first time
  one of its cmdlets runs.
- Whether `PSFzf` and `Terminal-Icons` loading is also deferred, and the startup target, follow the
  operator's Windows timings (V4); if the module scan dominates because of accumulated versions, the
  fix is version cleanup rather than more profile change, recorded as a Backlog row.
- `AWSProfilePrd`, `AWSProfileTest` and `ShowIdleDisconnect` are deleted (operator decision: an old
  employer's AWS profiles and AppStream fleets, called from nowhere).
- `profile.Tests.ps1` dot-sources the whole profile inside each `It`, with `-OnUnix $true` and
  `-OnUnix $false`, after stubbing (when absent) and mocking `starship`, `starship.exe`, `zoxide`,
  `zoxide.exe`, `Get-Command`, `Invoke-Expression`, `Set-PSReadLineOption`,
  `Set-PSReadLineKeyHandler`, `Set-PsFzfOption`, `Invoke-FzfTabCompletion` and `Import-Module`. Each
  test asserts which of those were called and with what (for example the starship init for the
  branch chosen), not only that loading did not throw. `BackOne`, `BackTwo`, `ShowIcons` and the
  aliases get direct tests.

### 6. Coverage

- `run-tests.ps1`'s `CodeCoverage.Path` lists all four scripts and fails below 90%, measured per
  job, so each OS must reach it alone. The floor is never lowered. If a job is below 90% after the
  rework, this change adds tests until it is not.

### 7. Fixes the runs expose

- A test that fails on one OS only is a finding: either the code is wrong there (fix it, the test
  is the regression) or the test assumes the other OS (fix the test).
- The `-Skip:$IsWindows` tests are unskipped and adapted where Windows differs: module paths come
  from Documents, not `HOME`, and links need Developer Mode or elevation (the runner is elevated).

### Not handled

- The firewall policy in `Set-WindowsOption` (it disables every profile); tested as an
  argument-checking mock, not changed.
- `.wslconfig`, the Hyper-V firewall and sshd inside WSL: the follow-on cruncher ssh spec, which
  these runners cannot test.
- Splitting `setup_windows.ps1` into a module.

## Requirements

- **R1.** `.github/workflows/ci.yml` has a job `powershell-windows` with `runs-on: windows-2025`, `permissions: contents: read` and `timeout-minutes: 10`, which runs `pwsh -NoProfile -File ./run-lint.ps1` and then `pwsh -NoProfile -File ./run-tests.ps1` with `working-directory: powershell`.
- **R2.** `auto-merge`'s `needs:` includes `powershell-windows`, and `powershell-windows` has no `continue-on-error`.
- **R3.** The Linux `powershell` job remains and still runs the Pester suite.
- **R4.** `powershell_module_pins.psd1` has a `Test` section pinning `Pester` to `6.2.0` and `PSScriptAnalyzer` to `1.25.0`; both CI jobs install those versions with `-RequiredVersion`; `run-tests.ps1` and `run-lint.ps1` import them with `-RequiredVersion` and exit 1 with the install command when the pinned version cannot be loaded.
- **R5.** `setup_windows.ps1` defines `Get-DotfilesHome`, returning `$script:DotfilesHomeOverride` when it is set and `[Environment]::GetFolderPath('UserProfile')` otherwise, and `New-DirectoryStructure`, `Copy-GitConfig`, `Set-ClaudeConfig` and `Set-CursorConfig` contain no `~` in any path.
- **R6.** `New-SafeLink` is called only with absolute `-Target` and `-Link` paths, and a test asserts that a second `Set-ClaudeConfig` run against the same TestDrive home leaves every link in place without deleting and recreating it.
- **R7.** `New-DirectoryStructure`, `Copy-GitConfig`, `New-SafeLink`, `Set-ClaudeConfig` and `Set-CursorConfig` are tested by running them against TestDrive through `$script:DotfilesHomeOverride` and asserting files, directories and link targets on disk; no test of these five mocks `New-Item`, `Copy-Item`, `Remove-Item` or `Move-Item`.
- **R8.** Every test file that runs those five for real throws in `BeforeAll` unless `(Get-DotfilesHome)` starts with `$TestDrive`.
- **R9.** Every junction assertion runs only on Windows (`-Skip:(-not $IsWindows)`); on Linux the symlink assertions run.
- **R10.** `setup_windows.Tests.ps1` defines an unfiltered throwing default mock, plus a stub when the command is absent, for `choco`, `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, `shutdown.exe`, `Set-ItemProperty`, `Set-ExecutionPolicy` and `wsl`, and every test of those commands asserts exact arguments with `Should -Invoke -Exactly` and a `-ParameterFilter`.
- **R11.** Every test file restores `$env:HOME`, `$env:USERPROFILE`, `$env:APPDATA` and `(Get-PSProvider FileSystem).Home` to their values before the file ran.
- **R12.** `Install-WSL` sets `$env:WSL_UTF8 = '1'` for the `wsl --status` call and restores the previous value, strips NUL characters from the output before matching `Default Version: 2`, and runs `wsl --install` only when that text is absent.
- **R13.** Tests of `Install-WSL` cover plain `Default Version: 2` output, the same output NUL-interleaved, and output without it, asserting `wsl --install` exactly once only for the last, and `wsl --status` exactly once in each.
- **R14.** `profile.ps1` starts with `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))`, uses `$OnUnix` for every platform check, has no `elseif ($IsWindows)`, calls `starship.exe` and `zoxide.exe` by name, and ends with `Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue`.
- **R15.** `profile.ps1` no longer defines `AWSProfilePrd`, `AWSProfileTest` or `ShowIdleDisconnect`.
- **R16.** `profile.Tests.ps1` dot-sources the whole `profile.ps1` with `-OnUnix $true` and with `-OnUnix $false`, with `starship`, `starship.exe`, `zoxide`, `zoxide.exe`, `Get-Command`, `Invoke-Expression`, `Set-PSReadLineOption`, `Set-PSReadLineKeyHandler`, `Set-PsFzfOption`, `Invoke-FzfTabCompletion` and `Import-Module` stubbed when absent and mocked, asserts which of them each branch called, and no longer extracts functions from the AST.
- **R17.** `run-tests.ps1` measures coverage over `setup_windows.ps1`, `install_powershell_modules.ps1`, `update_powershell_modules.ps1` and `profile.ps1`, and fails below 90%.
- **R18.** No test in `powershell/tests/` carries `-Skip:$IsWindows`.
- **R19.** `Import-PinnedModule` calls `Get-Module -ListAvailable` exactly once per invocation, and a test asserts it with `Should -Invoke Get-Module -Exactly -Times 1`.
- **R20.** `profile.ps1` does not import `AWSPowerShell.NetCore`, and no module list in it names `AWSPowerShell.NetCore`.

- **V1.** The first `powershell-windows` run on the PR passes every test on `windows-2025`, and its log shows coverage of 90% or more; the Linux `powershell` job also shows 90% or more.
- **V2.** On the Windows run, the `Set-ClaudeConfig` and `New-SafeLink` real-effect tests pass with junctions created and resolvable, and the PR body records whether the `~` defect reproduced on Windows before the fix.
- **V3.** The operator runs `wsl --status | Format-Hex` on cruncher; the PR body records whether the output is UTF-16LE and contains `Default Version: 2`.

- **V4.** The operator runs the per-module timing script on the slow Windows machine before and after the change; the PR body records both, and the profile's own load time after the change.

- **N1.** No change to what `Set-WindowsOption`, `Enable-RequiredWindowsOptionalFeature`, `Install-ChocolateyPackage` or `Install-WindowsUpdate` do on a real machine.
- **N2.** No `.wslconfig`, Hyper-V firewall or WSL sshd code.
- **N3.** No test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry (`HKLM:`), execution-policy or `wsl` command.
- **N4.** No test writes outside TestDrive.
- **N5.** The 90% coverage floor is not lowered and no script is dropped from the coverage path.
- **N6.** `setup_windows.ps1` is not split into a module.

## Multi-Lens Review

Reviewed at commit: `90d2792f` (round 1, the first draft)

### Goal-Fit

Finding: Windows runners have WSL but no Hyper-V, so the follow-on WSL ssh work cannot be tested by this harness; the `wsl --status` fixtures could not come from a runner (no distribution there) and the not-installed fixture test passed on empty output; the profile rework did not cover the Windows branches (`elseif ($IsWindows)`), the literal-path `starship.exe` call could not be mocked, and with everything mocked the profile test checked only calls; a second pin file contradicted `powershell_module_pins.psd1`; the commit-message rule (old R14) changed no decision.
Assumption: a `windows-latest` runner can produce the `wsl --status` shapes that matter; settled by a runner `wsl --status | Format-Hex` against the same on cruncher.
Disposition:

### Ergonomics

Finding: `Set-PsFzfOption` (profile lines 134-136) was missing from the mock list, so the profile tests fail in CI and on the operator's box rebind real keys; the Linux job would start below 90% (profile 57%, total about 85.7%), partly from never-called AWS helpers; `windows-latest` should be pinned like `ubuntu-24.04`; the new pins had no owner and `run-tests.ps1` did not honour them locally; Windows-only fixes cost a CI round trip each; `$OnUnix` leaks into the global scope.
Assumption: same as Goal-Fit; settled by a `workflow_dispatch` job on `windows-2025` uploading `wsl --status` and `wsl --list --verbose` bytes.
Disposition:

### Risk

Finding: pointing `HOME` at TestDrive does not move pwsh's `~` (only `(Get-PSProvider FileSystem).Home` does), so the planned real-effect tests would have rewritten `~/.claude/settings.json` and `CLAUDE.md`, deleted `~/.claude/skills` and replaced `~/.gitconfig` on `claude` (replayed in a fake home); the same probe showed the `~`-target defect in `New-SafeLink` callers on Linux too; junction calls on Linux create nothing and raise nothing; on Windows a missed filtered mock reaches the real command (`wsl --install` as admin); `$env:APPDATA` leaks between test files; the R12 mock list missed `Set-PsFzfOption`, and `starship`/`zoxide` ran for real as arguments.
Assumption: same as Goal-Fit.
Disposition:

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

### Revision after round 1

Revised at the commit that adds this section: Windows-runner limits stated in the Problem; a `Get-DotfilesHome` seam with a fail-closed TestDrive guard, and the `~` defect fixed through it; junction assertions Windows-only; fail-closed default mocks and environment restore; `Install-WSL` fixed unconditionally (`WSL_UTF8=1` plus NUL stripping) with mocked shapes and the real bytes from the operator (V3); profile `elseif` arms made `else`, `starship.exe`/`zoxide.exe` called by name, `$OnUnix` removed at the end, full mock list, the three old AWS helpers deleted (operator decision); `windows-2025` pinned; Pester and PSScriptAnalyzer pinned in the existing `powershell_module_pins.psd1` and honoured by the local runners; old R14 dropped. Added after the operator reported minutes-long `pwsh` starts on Windows: a single module scan and no `AWSPowerShell.NetCore` import at startup (R19, R20), with the Windows timings to come from the operator (V4).
