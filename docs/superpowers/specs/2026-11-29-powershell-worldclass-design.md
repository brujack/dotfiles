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
  `choco list --limit-output`. So no package is seen as installed, all 66 are reinstalled every
  run (66 list calls plus 66 installs), and `Installed <package>` prints even when an install
  fails because no exit code is checked. cruncher's choco version is unmeasured.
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

## Design

Three slices, one plan and one PR each, in order. Requirements carry their slice label.

### Slice A: pin today's behaviour, lint everything (no behaviour change)

- Tests for paths nothing covers: the runners' "lint input missing" and analyzer-error exits;
  `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` call order and what happens when a step
  throws (including `Invoke-DotfilesUpdate`'s catch); `Install-ChocolateyPackage` with some
  packages installed and with a failing install; `Enable-RequiredWindowsOptionalFeature` when a
  feature does not exist on the edition; `Install-WindowsUpdate` when the search throws and when
  updates install without a reboot; `Install-PinnedModule` when `Install-Module` fails; the
  profile with a real missing tool and with PSFzf absent; `Set-PowerShellProfile`'s real
  MyDocuments branch.
- Where today's behaviour is a defect that slice C fixes, the slice A test pins the current
  behaviour and its name says so (`... (current behaviour, fixed in slice C)`); slice C inverts it.
- Lint the test files and the runners: a `PSScriptAnalyzerSettings.Tests.psd1` for test files
  excludes only `PSAvoidGlobalVars` and `PSReviewUnusedParameter` (the mock pattern); everything
  else is fixed. `run-lint.ps1` and `run-tests.ps1` lint the same targets, now including the
  runners themselves, `install-test-modules.ps1` and the test files.
- Text fixes: `run-tests.ps1`'s "Pester >= 5.0" message names the pinned version; `New-SafeLink`'s
  "Real file or directory" comment covers non-link reparse points.

### Slice B: restructure, behaviour unchanged

- `powershell/runner-common.ps1`, dot-sourced by both runners, holds the Documents/PSModulePath
  setup, the pin read, the pinned PSScriptAnalyzer import, the lint target list and the analyzer
  loop.
- `powershell/choco_packages.psd1` holds the package list; `Get-ChocoPackageList` reads it; tests
  take counts from it.
- `Test-IsLinkTo` (rooted, normalised target equality), `Get-AiConfigPath`,
  `Get-DotfilesRepoPath`; the three `throw $_.Exception.Message` become bare `throw`.
- `Install-PinnedModule` scans installed modules once (`Get-Module -ListAvailable -Name` with every
  pinned name), as the profile does.
- The profile gets `Initialize-ShellTool` for starship and zoxide and loses the PowerShell-5
  branches.
- The two blanket analyzer exclusions become per-function `SuppressMessageAttribute`s with
  reasons.
- `Invoke-Main` holds the dispatcher, guarded by `$MyInvocation.InvocationName -ne '.'`, so tests
  cover it; tests run `Update-PowerShellModule` itself, not an AST copy.

### Slice C: behaviour changes (operator decisions)

- **Bootstrap.** `setup_windows.ps1` decides "on Windows" without `$IsWindows`
  (`$env:OS -eq 'Windows_NT'` or `[Environment]::OSVersion.Platform -eq 'Win32NT'`), runs under
  Windows PowerShell 5.1, refuses with exit 1 and a message when not elevated, and lists
  `powershell-core` among the packages.
- **Packages.** One `choco list --limit-output` call, parsed as `name|version` lines with a
  case-insensitive name match; each `choco install` exit code checked; `Installed <package>` only
  on exit 0, otherwise `Failed to install <package>: exit <code>` and the run ends non-zero after
  the loop.
- **First setup and drift.** A marker `%LOCALAPPDATA%\dotfiles\setup-applied` (date and repo
  commit) is written after a successful `-setup`. Without it, `-setup` applies everything; with
  it, `-setup` reports drift (`drift: <item>` per difference: a firewall profile enabled, RDP
  disabled, a required feature not enabled, a listed package not installed) and changes nothing
  for those items; `-Enforce` applies regardless. Links, directories, ai-config and npm are applied
  on every run as today.
- **Restarts.** Features are enabled with `-NoRestart`; a needed restart is collected and printed
  once at the end. `-update` prints `reboot required` instead of rebooting; `-Reboot` restores the
  restart.
- **`.gitconfig`.** `Copy-GitConfig` becomes `Set-GitConfigLink`: `New-SafeLink` from
  `~/.gitconfig` to the repo's `.gitconfig_windows` (a regular file is backed up once).
- **Failures.** `Install-PinnedModule` uses `-ErrorAction Stop` per module, continues to the next,
  and exits 1 listing the failures. npm is skipped when the pinned version is installed, and a
  non-zero npm exit throws.
- **Profile.** `Get-Command` uses `-ErrorAction SilentlyContinue`; the PSFzf options and the Tab
  handler run only when PSFzf imported.
- Module-install speed is not changed here; the cruncher measurements decide a later spec.

## Requirements

- **R1.** `[A]` Tests cover: the runners' `lint input missing` and analyzer-error exits (exit 1, message asserted); `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` call order and a throwing step (including `Invoke-DotfilesUpdate`'s catch); `Install-ChocolateyPackage` with some packages installed and with a failing install; `Enable-RequiredWindowsOptionalFeature` with a feature missing on the edition; `Install-WindowsUpdate` with a throwing search and with updates that need no reboot; `Install-PinnedModule` with a failing `Install-Module`; `profile.ps1` with a real missing tool and with PSFzf absent; `Set-PowerShellProfile` with no `$script:DocumentsOverride` (the real MyDocuments branch, read-only).
- **R2.** `[A]` A test that pins a defect slice C fixes has a name ending `(current behaviour, fixed in slice C)`.
- **R3.** `[A]` `powershell/PSScriptAnalyzerSettings.Tests.psd1` excludes exactly `PSAvoidGlobalVars` and `PSReviewUnusedParameter`; every `powershell/tests/*.Tests.ps1` file is linted with it and has 0 findings.
- **R4.** `[A]` `run-lint.ps1` and `run-tests.ps1` lint the same target list, which includes `run-lint.ps1`, `run-tests.ps1`, `install-test-modules.ps1`, `setup_windows.ps1`, `../install_powershell_modules.ps1`, `../update_powershell_modules.ps1` and `../profile.ps1`, with 0 findings.
- **R5.** `[A]` `run-tests.ps1` names the pinned Pester version in its CodeCoverage-missing message, and `New-SafeLink`'s comment on its backup branch says it takes any item that is not a symbolic link or junction.
- **R6.** `[B]` `powershell/runner-common.ps1` holds the code `run-lint.ps1` and `run-tests.ps1` shared, both dot-source it, and neither repeats the Documents/PSModulePath setup, pin read or target list.
- **R7.** `[B]` The package list lives in `powershell/choco_packages.psd1`, read by `Get-ChocoPackageList`; no test contains the literal package count.
- **R8.** `[B]` `setup_windows.ps1` defines `Test-IsLinkTo`, `Get-AiConfigPath` and `Get-DotfilesRepoPath`, used by every site that tested a link target or rebuilt those paths, and contains no `throw $_.Exception.Message`.
- **R9.** `[B]` `Install-PinnedModule` calls `Get-Module -ListAvailable` exactly once per invocation, asserted by a test.
- **R10.** `[B]` `profile.ps1` defines `Initialize-ShellTool`, used for starship and zoxide, and contains no `PSVersionTable.PSVersion.Major -lt 6` branch.
- **R11.** `[B]` `PSScriptAnalyzerSettings.psd1` excludes neither `PSUseShouldProcessForStateChangingFunctions` nor `PSAvoidUsingInvokeExpression`; each remaining site carries a `[Diagnostics.CodeAnalysis.SuppressMessageAttribute]` with a justification.
- **R12.** `[B]` `setup_windows.ps1` runs its dispatcher from `Invoke-Main`, called only when `$MyInvocation.InvocationName -ne '.'`; tests cover `Invoke-Main` and call `Update-PowerShellModule` itself.
- **R13.** `[C]` `setup_windows.ps1` detects Windows without `$IsWindows`, runs under Windows PowerShell 5.1, exits 1 with `setup_windows.ps1 must run as Administrator` when not elevated, and lists `powershell-core` in `choco_packages.psd1`.
- **R14.** `[C]` `Install-ChocolateyPackage` calls `choco list --limit-output` once, matches names case-insensitively, prints `Installed <package>` only for a zero exit, prints `Failed to install <package>: exit <code>` otherwise, and ends non-zero when any install failed.
- **R15.** `[C]` `-setup` writes `%LOCALAPPDATA%\dotfiles\setup-applied` (date and repo commit) after a successful run; when the marker exists and `-Enforce` is absent it prints one `drift: <item>` line per firewall profile enabled, RDP disabled, required feature not enabled or listed package not installed, and changes none of them; with no marker or with `-Enforce` it applies them.
- **R16.** `[C]` `Enable-WindowsOptionalFeature` is called with `-NoRestart`, and a needed restart is printed once at the end of `-setup` as `reboot required`.
- **R17.** `[C]` `Install-WindowsUpdate` prints `reboot required` instead of calling `shutdown.exe` unless `-Reboot` is passed to `setup_windows.ps1`.
- **R18.** `[C]` `~/.gitconfig` on Windows is a link to the repo's `.gitconfig_windows`, made through `New-SafeLink`; no code deletes `~/.gitconfig` before linking.
- **R19.** `[C]` `Install-PinnedModule` installs each module with `-ErrorAction Stop`, continues after a failure, and `install_powershell_modules.ps1` and `update_powershell_modules.ps1` exit 1 naming every failed module.
- **R20.** `[C]` `Set-NpmGlobalPackages` skips the install when the pinned version is already installed and throws when `npm` exits non-zero.
- **R21.** `[C]` `profile.ps1` calls `Get-Command` with `-ErrorAction SilentlyContinue`, and calls `Set-PsFzfOption` and registers the Tab handler only when PSFzf was imported.
- **R22.** Coverage over the four scripts stays at or above 90% on each OS after every slice.

- **V1.** Each slice's PR shows the `powershell` and `powershell-windows` jobs green with coverage of 90% or more.
- **V2.** After slice C merges, the operator runs `setup_windows.ps1 -setup` on cruncher and records `choco --version`, whether any `drift:` lines and `reboot required` appear, and that no package was reinstalled.
- **V3.** The operator runs `setup_windows.ps1 -update` on cruncher and records the elapsed time and whether any `Installing '...'` lines appear.

- **N1.** No module split (`.psm1`) of `setup_windows.ps1`.
- **N2.** No PSResourceGet migration and no pruning of installed module versions.
- **N3.** No firewall policy change: on first setup and with `-Enforce` all three profiles are disabled, as today.
- **N4.** Slices A and B change no behaviour on a real machine.
- **N5.** No test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry, execution-policy, `wsl`, `git`, `npm`, `Install-Module`, `Update-Module`, `Set-PSRepository` or `shutdown.exe` command, and none writes outside TestDrive.
- **N6.** The 90% coverage floor is not lowered and no script leaves the coverage path.
