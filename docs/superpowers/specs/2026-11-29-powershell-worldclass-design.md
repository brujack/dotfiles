# World-class pass over the PowerShell scripts

- **Date:** 2026-11-29
- **Status:** Draft

## Problem

The PowerShell side of dotfiles was written while the operator was learning PowerShell. dotfiles#509
gave it a real test harness (a required `windows-2025` job, TestDrive seams, fail-closed mocks;
coverage 96.26% over four scripts), and a read-only audit on 2026-11-29 (master f3237cac, pwsh
7.7.0 and Pester 6.2.0 on `claude`, 179 passed) then found defects the tests never reached and
structure worth cleaning before the cruncher WSL ssh work adds more code. Scope:
`powershell/setup_windows.ps1`, `install_powershell_modules.ps1`, `update_powershell_modules.ps1`,
`profile.ps1`, `powershell/run-tests.ps1`, `powershell/run-lint.ps1`,
`powershell/install-test-modules.ps1` and their tests.

Defects (each read from the code; Windows behaviour is a prediction for the Windows job or the
operator to confirm):

- **`-setup` does nothing under Windows PowerShell 5.1, silently.** The dispatcher is
  `if ($IsWindows)`, and `$IsWindows` does not exist before PowerShell 6. A fresh Windows box has
  only 5.1, and the package list has no `powershell-core`. There is no administrator check.
- **The installed-package check fails on Chocolatey v2.** `Install-ChocolateyPackage` runs
  `choco list --local-only` once per package. Chocolatey's v2 upgrade guide
  (docs.chocolatey.org, "Upgrading To Chocolatey Products v2.0.0") says `--local-only` was removed
  and its use "will display an error" unless `-r`/`--limit-output` is also given, and recommends
  `choco list --limit-output`. So no package is seen as installed: every run makes 66 list calls and 66
  `choco install` calls (on an installed package that call reports it is already installed
  rather than reinstalling, but a package the operator removed comes back), and
  `Installed <package>` prints even when an install fails because no exit code is checked. cruncher's choco version is unmeasured.
- **Re-running `-setup` undoes manual changes.** `Set-WindowsOption` disables every firewall
  profile and re-enables RDP, `Enable-RequiredWindowsOptionalFeature` re-enables
  `Microsoft-Hyper-V` and `Containers-DisposableClientVM`, and every listed package is reinstalled.
  Enabling a feature without `-NoRestart` can stop at a reboot prompt partway through.
- **`Copy-GitConfig` can leave no `~/.gitconfig`.** It deletes the file, then copies; a failed copy
  leaves nothing, and every run overwrites local edits. Linux and macOS link it instead.
- **`-update` reboots without warning.** `Install-WindowsUpdate` runs `shutdown.exe /t 0 /r`.
- **Module installs fail open.** `Install-PinnedModule` runs `Install-Module` without
  `-ErrorAction Stop`, so a failed install continues and the script exits 0.
- **The profile prints red errors at start and touches PSFzf blindly.** `Get-Command "starship"`
  (and `zoxide`, and the `.exe` forms) has no `-ErrorAction`; on pwsh 7.7.0 a missing tool prints
  `Get-Command: The term ... is not recognized` before the "not installed" line. A failed lookup
  also makes PowerShell search every module on the path. `Set-PsFzfOption` and
  `Invoke-FzfTabCompletion` run even when PSFzf was not imported.
- **npm runs every update** and its exit code is not checked.

Structure (audit, using the refactor catalog and the Python maintainability ceilings as a lens;
PowerShell has no mechanical gate):

- `run-lint.ps1` and `run-tests.ps1` share lines 1-57 almost exactly, and `run-tests.ps1` lints a
  shorter target list (it omits `install-test-modules.ps1`).
- `Install-ChocolateyPackage` is 102 lines, holding a 66-entry package list; two tests hard-code 66.
- "Is this a rooted link to X" is written twice (`New-SafeLink`, `Set-PowerShellProfile`);
  the ai-config and dotfiles repo paths are rebuilt from segments in five places.
- `catch { throw $_.Exception.Message }` appears three times and discards the error record.
- The profile repeats the starship and zoxide blocks for Unix and `.exe`, and keeps PowerShell-5
  zoxide branches that cannot run (the profile is linked only for pwsh).
- `PSScriptAnalyzerSettings.psd1` excludes `PSUseShouldProcessForStateChangingFunctions` and
  `PSAvoidUsingInvokeExpression` for every file, though each comment names one site.
- The test files carry analyzer findings the lint never sees (they are not lint targets): 5
  plural-noun names, one assignment to the automatic `$Profile`, 2 unused assignments and 9
  positional-parameter findings, besides the mock pattern's expected global variables and unused
  stub parameters. The runners carry 10 findings and are not lint targets either.
- The dispatcher and `Update-PowerShellModule`'s body are uncovered (the tests run an AST copy).

Coverage today (Linux, `coverage.xml`): setup_windows.ps1 247/256 (96.5%), profile.ps1 74/78
(94.9%), install_powershell_modules.ps1 36/37 (97.3%), update_powershell_modules.ps1 3/3. The three
runner scripts are outside the coverage path.

Operator decisions, 2026-11-29: the first setup must work from Windows PowerShell 5.1; re-runs of
`-setup` report drift instead of re-applying, with `-Enforce` to apply; the firewall stays fully
off (applied on first setup and with `-Enforce`); `-update` warns when a reboot is needed and
`-Reboot` allows it; Windows links `~/.gitconfig`; no module split, an `Invoke-Main` entry instead;
module-install speed (PSResourceGet, pruning old versions) waits for measurements on cruncher; a
marker file records that first setup happened.
After the Step 8 review the operator also chose (2026-11-29): a Windows PowerShell 5.1
`bootstrap.ps1` that installs pwsh and hands off, with `setup_windows.ps1` staying pwsh-only;
missing listed packages always installed (only firewall, RDP and features are drift); the marker
written machine-wide once those settings are applied; two PRs instead of three.

## Design

Two PRs, one plan each, in order. Requirements carry their PR label.

### PR 1: tests, lint and restructure (no behaviour change on a real machine)

- **Tests for paths nothing covers that PR 2 does not change:** the runners' "lint input missing"
  and analyzer-error exits; `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` call order and
  `Invoke-DotfilesUpdate`'s catch; `Enable-RequiredWindowsOptionalFeature` with a feature missing on
  the edition; `Install-WindowsUpdate` when the search throws; `Set-PowerShellProfile`'s real
  MyDocuments branch. Behaviour PR 2 changes gets its failing test in PR 2, not a pin here.
- **Lint everything.** A `PSScriptAnalyzerSettings.Tests.psd1` for test files excludes only
  `PSAvoidGlobalVars` and `PSReviewUnusedParameter` (the mock pattern); every other finding is fixed.
  Production targets are linted with `PSScriptAnalyzerSettings.psd1`, now also covering the runners
  and `install-test-modules.ps1`; the 5.1 compatibility rules (`PSUseCompatibleSyntax`,
  `PSUseCompatibleCommands`, `PSUseCompatibleTypes`, target 5.1) apply to the bootstrap PR 2 adds.
  The finding counts are re-derived with the pinned analyzer 1.25.0 when the work starts.
- **`powershell/runner-common.ps1`**, dot-sourced by both runners, holds the Documents/PSModulePath
  setup, the pin read, the pinned PSScriptAnalyzer import, both target lists (production, tests)
  and the analyzer loop; `run-lint.ps1` and `run-tests.ps1` lint the same targets.
- **Data and helpers:** `powershell/choco_packages.psd1` read by `Get-ChocoPackageList` (tests count
  from it); `Test-IsLinkTo` (rooted, normalised target equality), `Get-AiConfigPath`,
  `Get-DotfilesRepoPath`; the three `throw $_.Exception.Message` become bare `throw`.
- **Profile:** `Initialize-ShellTool` for starship and zoxide; the PowerShell-5 branches go (the
  profile is linked only for pwsh).
- **Analyzer exclusions:** `PSUseShouldProcessForStateChangingFunctions` and
  `PSAvoidUsingInvokeExpression` leave the settings file; each remaining site carries a
  `SuppressMessageAttribute` with a justification.
- **`Invoke-Main`** holds the dispatcher, called only when `$MyInvocation.InvocationName -ne '.'`;
  tests cover it and run `Update-PowerShellModule` itself, not an AST copy.
- **Text:** the runner's "Pester >= 5.0" message names the pinned version; `New-SafeLink`'s backup
  comment covers non-link items.

### PR 2: behaviour changes (operator decisions)

Each defect gets a failing test first, then the fix.

- **Bootstrap.** `powershell/bootstrap.ps1`, written to run under Windows PowerShell 5.1 and
  started with `powershell -ExecutionPolicy Bypass -File bootstrap.ps1`: refuses without elevation,
  installs Chocolatey if absent, installs `powershell-core` and `git`, refreshes the session PATH
  from the machine and user environment, then runs `pwsh -NoProfile -ExecutionPolicy Bypass -File
  setup_windows.ps1 -setup` and exits with its code. `setup_windows.ps1` stays pwsh-only: under
  Windows PowerShell (`$PSVersionTable.PSEdition -eq 'Desktop'`) it prints
  `setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1` and exits 1, and
  under pwsh without elevation it prints
  `setup_windows.ps1 must run as Administrator` and exits 1. CI parses and runs `bootstrap.ps1`
  with mocks under real Windows PowerShell 5.1 (`shell: powershell`) on `windows-2025`.
- **Errors stop the run.** `Invoke-Main` sets `$ErrorActionPreference = 'Stop'`, so a missing
  command or a failed cmdlet ends the run instead of continuing.
- **Order.** `Set-WindowsOption`'s `Set-WindowsExplorerOptions` (a Boxstarter command) runs after
  `Install-ChocolateyPackage` installs Boxstarter.
- **Packages.** `Install-ChocolateyPackage` requires Chocolatey 2 or later (`choco --version`;
  otherwise it stops with `Chocolatey 2 or later is required (found <version>)`, because on 1.x
  `choco list` queries the remote feed). It calls `choco list --limit-output` once and parses
  `name|version` lines with a case-insensitive name match, installs every listed package that is
  missing on every `-setup` run, treats exit 0 as installed, exits 1641 and 3010 as installed with
  a reboot needed, and anything else as failed (`Failed to install <package>: exit <code>`); the
  run ends non-zero after the loop when any install failed. `Invoke-DotfilesUpdate` checks
  `choco upgrade all -y` the same way. `powershell-core` is not in the package list (the bootstrap
  installs it, and an in-place upgrade of the running pwsh is avoided).
- **Machine settings and drift.** The machine settings are: all three firewall profiles disabled,
  RDP enabled (`fDenyTSConnections` 0), and the required features (`Microsoft-Hyper-V`,
  `Containers-DisposableClientVM`) enabled, where `Enabled` and `EnablePending` both count as
  enabled and `Disabled` and `DisabledWithPayloadRemoved` as not. A machine-wide marker
  `%ProgramData%\dotfiles\setup-applied` holding the UTC date is written as soon as these settings
  are applied, independent of later steps. With no marker, or with `-Enforce`, `-setup` applies
  them; with the marker and no `-Enforce` it prints one `drift: <item>` line per setting that
  differs and changes none of them. Explorer options, the execution policy, WSL, links,
  directories, ai-config and npm are applied on every run as today.
- **Restarts.** `Enable-WindowsOptionalFeature` gets `-NoRestart`; a reboot needed by a feature,
  a Chocolatey install (1641/3010) or `wsl --install` is collected and printed once as
  `reboot required` in a `finally` block, so a later failure does not lose it. `-update` prints
  `reboot required` instead of calling `shutdown.exe`; `-Reboot` restores the Windows Update
  restart and affects nothing else.
- **`.gitconfig`.** `Copy-GitConfig` becomes `Set-GitConfigLink`: when the repo's
  `.gitconfig_windows` exists, `New-SafeLink` links `~/.gitconfig` to it (a regular file is backed
  up once); when it does not, nothing changes. `git config --global` then writes into the tracked
  file, as on Linux and macOS.
- **Failures.** `Install-PinnedModule` installs each module with `-ErrorAction Stop`, continues to
  the next after a failure, and the install and update scripts exit 1 naming every failed module.
  `Set-NpmGlobalPackages` skips the install when the pinned version is installed and throws when
  `npm` exits non-zero.
- **Profile.** `Get-Command` uses `-ErrorAction SilentlyContinue`; the PSFzf options and the Tab
  handler run only when PSFzf was imported.
- **Not changed here:** module-install speed (PSResourceGet, pruning old versions, a single module
  scan in `Install-PinnedModule`) waits for the cruncher measurements and a later spec.

## Requirements

- **R1.** `[P1]` Tests cover: the runners' `lint input missing` and analyzer-error exits (exit 1, message asserted); `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` call order and `Invoke-DotfilesUpdate`'s catch; `Enable-RequiredWindowsOptionalFeature` with a feature missing on the edition; `Install-WindowsUpdate` with a throwing search; `Set-PowerShellProfile` with no `$script:DocumentsOverride` (the real MyDocuments branch, read-only).
- **R2.** `[P1]` `powershell/PSScriptAnalyzerSettings.Tests.psd1` excludes exactly `PSAvoidGlobalVars` and `PSReviewUnusedParameter`; every `powershell/tests/*.Tests.ps1` file is linted with it and has 0 findings.
- **R3.** `[P1]` `powershell/runner-common.ps1` holds the Documents/PSModulePath setup, pin read, pinned PSScriptAnalyzer import, the production target list and the test target list; `run-lint.ps1` and `run-tests.ps1` dot-source it, repeat none of it, and lint both lists, where the production list is `run-lint.ps1`, `run-tests.ps1`, `runner-common.ps1`, `install-test-modules.ps1`, `setup_windows.ps1`, `../install_powershell_modules.ps1`, `../update_powershell_modules.ps1` and `../profile.ps1`, with 0 findings.
- **R4.** `[P1]` The package list lives in `powershell/choco_packages.psd1`, read by `Get-ChocoPackageList`; no test contains the literal package count.
- **R5.** `[P1]` `setup_windows.ps1` defines `Test-IsLinkTo`, `Get-AiConfigPath` and `Get-DotfilesRepoPath`, used by every site that tested a link target or rebuilt those paths, and contains no `throw $_.Exception.Message`.
- **R6.** `[P1]` `profile.ps1` defines `Initialize-ShellTool`, used for starship and zoxide, and contains no `PSVersionTable.PSVersion.Major -lt 6` branch.
- **R7.** `[P1]` `PSScriptAnalyzerSettings.psd1` excludes neither `PSUseShouldProcessForStateChangingFunctions` nor `PSAvoidUsingInvokeExpression`; each remaining site carries a `[Diagnostics.CodeAnalysis.SuppressMessageAttribute]` with a justification.
- **R8.** `[P1]` `setup_windows.ps1` runs its dispatcher from `Invoke-Main`, called only when `$MyInvocation.InvocationName -ne '.'`; tests cover `Invoke-Main` and call `Update-PowerShellModule` itself.
- **R9.** `[P1]` `run-tests.ps1`'s CodeCoverage-missing message names the pinned Pester version, and `New-SafeLink`'s comment on its backup branch says it takes any item that is not a symbolic link or junction.
- **R10.** `[P2]` `powershell/bootstrap.ps1` refuses without elevation, installs Chocolatey when absent, installs `powershell-core` and `git`, refreshes the session PATH from the machine and user environment, runs `pwsh -NoProfile -ExecutionPolicy Bypass -File setup_windows.ps1 -setup` and exits with its code; it has 0 findings under `PSUseCompatibleSyntax`, `PSUseCompatibleCommands` and `PSUseCompatibleTypes` targeting Windows PowerShell 5.1.
- **R11.** `[P2]` The `powershell-windows` job runs `bootstrap.ps1`'s tests under Windows PowerShell 5.1 (`shell: powershell`).
- **R12.** `[P2]` Under Windows PowerShell (`$PSVersionTable.PSEdition -eq 'Desktop'`) `setup_windows.ps1` prints `setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1` and exits 1; under pwsh without elevation it prints `setup_windows.ps1 must run as Administrator` and exits 1; the elevation check has a test seam.
- **R13.** `[P2]` `Invoke-Main` sets `$ErrorActionPreference = 'Stop'`, and `Set-WindowsExplorerOptions` runs only after `Install-ChocolateyPackage`.
- **R14.** `[P2]` `Install-ChocolateyPackage` stops with `Chocolatey 2 or later is required (found <version>)` when `choco --version` is below 2; otherwise it calls `choco list --limit-output` once, matches names case-insensitively, installs every listed package that is missing on every run, prints `Installed <package>` for exit 0, 1641 or 3010, prints `Failed to install <package>: exit <code>` otherwise, and ends non-zero after the loop when any install failed.
- **R15.** `[P2]` `Invoke-DotfilesUpdate` checks `choco upgrade all -y`'s exit code with the same rule (0, 1641, 3010 succeed; anything else throws).
- **R16.** `[P2]` The machine settings are all three firewall profiles disabled, `fDenyTSConnections` 0 and `Microsoft-Hyper-V` and `Containers-DisposableClientVM` enabled (`Enabled` or `EnablePending`); `-setup` writes `%ProgramData%\dotfiles\setup-applied` holding the UTC date right after applying them; with the marker present and no `-Enforce` it prints one `drift: <item>` line per setting that differs and changes none of them; with no marker or with `-Enforce` it applies them.
- **R17.** `[P2]` `Enable-WindowsOptionalFeature` is called with `-NoRestart`; a reboot needed by a feature, a Chocolatey exit 1641 or 3010, or `wsl --install` is printed once as `reboot required` from a `finally` block.
- **R18.** `[P2]` `Install-WindowsUpdate` prints `reboot required` instead of calling `shutdown.exe` unless `-Reboot` is passed to `setup_windows.ps1`; `-Reboot` affects nothing else.
- **R19.** `[P2]` `Set-GitConfigLink` links `~/.gitconfig` to the repo's `.gitconfig_windows` through `New-SafeLink` only when that file exists, changes nothing when it does not, and no code deletes `~/.gitconfig`.
- **R20.** `[P2]` `Install-PinnedModule` installs each module with `-ErrorAction Stop`, continues after a failure, and `install_powershell_modules.ps1` and `update_powershell_modules.ps1` exit 1 naming every failed module.
- **R21.** `[P2]` `Set-NpmGlobalPackages` skips the install when the pinned version is installed and throws when `npm` exits non-zero.
- **R22.** `[P2]` `profile.ps1` calls `Get-Command` with `-ErrorAction SilentlyContinue`, and calls `Set-PsFzfOption` and registers the Tab handler only when PSFzf was imported.
- **R23.** `[P2]` `choco_packages.psd1` does not list `powershell-core`.
- **R24.** Coverage over the four scripts stays at or above 90% on each OS after each PR.

- **V1.** Each PR shows the `powershell` and `powershell-windows` jobs green with coverage of 90% or more.
- **V2.** After PR 2 merges, on cruncher: `choco --version` is recorded; a first `setup_windows.ps1 -setup` records the number of `Installed` and `Failed to install` lines, whether `reboot required` appears, and its elapsed time against a run before PR 2; the operator then enables one firewall profile and runs `-setup` again, which must print `drift: firewall <profile>` and leave the profile enabled.
- **V3.** The operator runs `setup_windows.ps1 -update` on cruncher and records the elapsed time and whether any `Installing '...'` lines appear.

- **N1.** No module split (`.psm1`) of `setup_windows.ps1`.
- **N2.** No PSResourceGet migration, no pruning of installed module versions and no change to how `Install-PinnedModule` scans installed modules.
- **N3.** No firewall policy change: on first setup and with `-Enforce` all three profiles are disabled, as today.
- **N4.** PR 1 changes no behaviour on a real machine.
- **N5.** No test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry, execution-policy, `wsl`, `git`, `npm`, `Install-Module`, `Update-Module`, `Set-PSRepository` or `shutdown.exe` command, and none writes outside TestDrive.
- **N6.** The 90% coverage floor is not lowered and no script leaves the coverage path.

## Multi-Lens Review

Reviewed at commit: `ba3313a7` (round 1, three-slice draft)

### Goal-Fit

Finding: running all of `setup_windows.ps1` under 5.1 was neither verified (the Windows job runs only pwsh) nor sufficient (Boxstarter's `Set-WindowsExplorerOptions` runs before Boxstarter is installed; git and node installed mid-run are not on the session PATH; the default Restricted policy blocks the script; modules and policy set from 5.1 do not reach pwsh), and a small 5.1 bootstrap is simpler; the marker failed the reads-it test (packages in the drift set tie "add a package" to `-Enforce`, the recorded commit is never read, and one failed package keeps the marker from ever being written); the premise overstated "reinstalled" (`choco install` on an installed package is a no-op), which made V2 vacuous; slice A pinned behaviour slice C deletes, R9 belonged to the deferred module-speed work, and A and B could be one PR.
Assumption: every listed package installs at exit 0 on the real box, so the marker can ever be written; refuted by any `Failed to install` line on cruncher.
Disposition:

### Ergonomics

Finding: `-Enforce` all-or-nothing blocks new packages without undoing manual firewall/RDP/feature changes; `powershell-core` in the list makes `-update` upgrade the running pwsh with no exit-code check; the 5.1 first run does not finish in one pass (PATH, modules into WindowsPowerShell); V2 cannot fail because cruncher's first post-merge run has no marker; "successful" was undefined; double reboot messages and an unclear `-Reboot` scope; the admin refusal needs a remedy and a test seam; the lint target lists were inconsistent.
Assumption: tools Chocolatey installs mid-run are usable later in the same 5.1 run; settled on a fresh Windows VM.
Disposition:

### Risk

Finding: a failed or partial first run keeps the box in apply-everything mode (R14 non-zero exit plus a success-gated marker), and Chocolatey exits 1641/3010 are success-with-reboot, not failure; "successful" undefined lets a half-applied box get a marker (5.1 CommandNotFound is not terminating; stale `$LASTEXITCODE` after a missing git); `choco list --limit-output` lists the remote feed on Chocolatey 1.x; V2 and the 5.1 claim were vacuous; execution policy and modules set from 5.1 do not reach pwsh; R18 could replace a working `.gitconfig` with a dangling link; the reboot signal could be lost and `EnablePending`/`DisabledWithPayloadRemoved` were unhandled; the per-user marker guarded machine-wide state. 5.1 syntax of today's scripts verified clean with `PSUseCompatibleSyntax`/`Commands`/`Types` (rules proven to fire on a probe).
Assumption: cruncher runs Chocolatey 2.x; settled by `choco --version`.
Disposition:

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

### Revision after round 1

Revised at the commit that adds this section, with the operator's four decisions (5.1 bootstrap script, always install missing packages, machine-wide marker written after the machine settings, two PRs): Design and Requirements rewritten for PR 1 (tests that survive, lint, restructure) and PR 2 (behaviour fixes, each red then green); Chocolatey 2 required; exits 1641/3010 count as installed with a reboot; `$ErrorActionPreference = 'Stop'` in `Invoke-Main`; Boxstarter ordering fixed; `EnablePending` counts as enabled; reboot notice from `finally`; `.gitconfig` linked only when the source exists; `powershell-core` out of the package list; V2 now runs `-setup` twice with a deliberate firewall change; the module single-scan moved to the deferred module-speed work.
