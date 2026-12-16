# World-class pass over the PowerShell scripts

- **Date:** 2026-11-29
- **Status:** Approved
- **Approved:** 2026-11-29 (operator, after four Step 8 rounds and one external review round; Boxstarter dropped for direct Explorer registry writes)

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

- **Fresh-box order (documented in `powershell/README.md` and printed by the bootstrap's
  refusals).** In an elevated Windows PowerShell 5.1 prompt: (1) `winget install --id Git.Git -e --scope machine
--accept-source-agreements --accept-package-agreements` (with no winget, the Git for Windows
  installer from git-scm.com, machine-wide); (2) `& "$env:ProgramFiles\Git\cmd\git.exe" clone
https://github.com/brujack/dotfiles.git "$env:USERPROFILE\git-repos\personal\dotfiles"`;
  (3) copy the GitHub key, without a passphrase, to `%USERPROFILE%\.ssh\github`; (4) `powershell -ExecutionPolicy Bypass -File
"$env:USERPROFILE\git-repos\personal\dotfiles\powershell\bootstrap.ps1"`. No ZIP route: a
  downloaded ZIP carries Mark-of-the-Web, which pwsh's shipped RemoteSigned policy refuses, and
  it can never be pulled.
- **Bootstrap.** `powershell/bootstrap.ps1`, written for Windows PowerShell 5.1, sets
  `$ErrorActionPreference = 'Stop'` and TLS 1.2, then in order:
  1. refuses without elevation;
  2. refuses, printing steps (1) and (2) above, unless `$PSScriptRoot` is
     `%USERPROFILE%\git-repos\personal\dotfiles\powershell`, the parent holds `.git`, and
     `$env:ProgramFiles\Git\cmd\git.exe` exists;
  3. copies the tracked `.ssh/config` (which selects `IdentityFile ~/.ssh/github` for
     github.com) to `%USERPROFILE%\.ssh\config` when that file is absent, never overwriting one;
  4. appends GitHub's published ed25519 host key line, pinned in the script, to
     `%USERPROFILE%\.ssh\known_hosts` when that exact line is absent, written as ASCII with a
     leading newline;
  5. runs `git ls-remote git@github.com:brujack/ai-config HEAD` through git's full path with
     `GIT_SSH_COMMAND` set to `ssh -o BatchMode=yes` (git's bundled ssh, the same client the later
     ai-config clone uses), inside a local `$ErrorActionPreference = 'Continue'` so stderr is not
     fatal under 5.1, and on a non-zero exit prints ssh's stderr and refuses with
     `GitHub SSH check failed: put the GitHub key, without a passphrase, at %USERPROFILE%\.ssh\github, then re-run`
     (passphrase-protected keys are not supported: git's ssh cannot reach the Windows agent and
     BatchMode forbids the prompt);
  6. installs Chocolatey when `choco.exe` is absent, as Chocolatey's `install.ps1` does but from a
     pinned version: downloads `chocolatey.<version>.nupkg` from `community.chocolatey.org`, checks
     its SHA256 against a constant in `bootstrap.ps1` (a mismatch stops with both hashes and runs
     nothing), saves it as `chocolatey.zip` (5.1's `Expand-Archive` accepts only `.zip`), extracts
     it, runs its `tools\chocolateyInstall.ps1` under a local `$ErrorActionPreference = 'Continue'`,
     copies the nupkg to `$env:ChocolateyInstall\lib\chocolatey\chocolatey.nupkg` (so
     `choco upgrade all` can upgrade Chocolatey), reloads the process PATH from the machine and
     user environment, and stops with `Chocolatey install failed` when
     `$env:ChocolateyInstall\bin\choco.exe` does not exist; `choco` is then called by that full
     path, with no stderr redirection, under a local `Continue`, checked by exit code;
  7. installs `powershell-core` with Chocolatey, where 0 and 3010 succeed (3010 is reported as
     `reboot required`) and 1641 stops the bootstrap with `reboot required: restart in progress;
re-run bootstrap.ps1 after it`;
  8. runs `choco pin add -n powershell-core`, refusing on a non-zero exit;
  9. reloads the process PATH again, then resolves `$env:ProgramFiles\PowerShell\7\pwsh.exe`, refusing if absent, and runs it with
     `-NoProfile -File (Join-Path $PSScriptRoot 'setup_windows.ps1') -setup`, then exits with its
     exit code.
     The whole body is `Invoke-Bootstrap`, called only when `$MyInvocation.InvocationName -ne '.'`,
     with seams for elevation, the checkout and `.ssh` paths, git, the download and `choco`, so its
     tests dot-source it without side effects. The pin is refreshed by downloading the new
     `chocolatey.<version>.nupkg` and taking `Get-FileHash -Algorithm SHA256`, written in
     `powershell/README.md`. The child pwsh inherits the Bypass policy through `$env:PSExecutionPolicyPreference`; that is
     expected and is why the execution-policy step reports an override as a note.
- **pwsh updates.** With `powershell-core` pinned in Chocolatey, pwsh is updated through Microsoft
  Update, which its MSI enables by default; V6, before the plan is written, reads the
  `powershell-core` package's install script to confirm it does not turn Microsoft Update off, and
  V5 confirms it on cruncher.
- **`setup_windows.ps1` stays pwsh-only and parses under 5.1.** The first statements of `Invoke-Main` check
  `$PSVersionTable.PSEdition -eq 'Desktop'` and, if so, print
  `setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1` and exit 1; under pwsh
  without elevation they print `setup_windows.ps1 must run as Administrator` and exit 1 (the
  elevation check has a test seam). The in-script Boxstarter bootstrapper branch and
  `$BoxstarterBootstrapperSha256` are removed: with `choco.exe` absent the package step fails
  with `Chocolatey not found; run bootstrap.ps1`.
- **Steps run independently and failures are collected.** `Invoke-Main` runs each step through
  `Invoke-Step <name> { ... }`, which sets `$ErrorActionPreference = 'Stop'` in its own scope (so
  cmdlet errors in the step become terminating; native commands still are not and are checked by
  exit code where they are called), catches a terminating error, prints `failed: <name>: <message>`,
  records it and moves on. There is no script-wide `Stop`. Because a preference variable does
  not reach functions defined in script or CDXML modules, every call into one (NetSecurity's
  `Get-NetFirewallProfile`/`Set-NetFirewallProfile`, PowerShellGet) passes `-ErrorAction Stop`. At the end `Invoke-Main` prints, from a `finally` block,
  `reboot required` when a reboot was collected and `<n> step(s) failed: <names>` when any step
  failed, and exits 1 when any step failed, else 0.
- **Order and dependencies.** `-setup` runs: machine settings, then the marker only when the
  machine-settings step recorded no failure; Chocolatey packages; a reload of PATH (only) from
  the machine and user environment; Explorer options; execution policy; WSL;
  directories; `.gitconfig`; ai-config; Claude and Cursor links; profile link; npm. The Claude and
  Cursor link steps fail with `ai-config missing at <path>` and change nothing when the ai-config
  checkout does not exist. A Chocolatey exit 1641 stops the package loop and ends the run: no later
  package or step runs, and the summary prints `reboot required: restart in progress`; a 1641 from
  `choco upgrade all` ends `-update` the same way.
- **Explorer options without Boxstarter.** `Set-WindowsExplorerOptions` was the only Boxstarter
  call, and with today's four switches it writes four HKCU values. `Set-ExplorerOption` writes them
  directly with `Set-ItemProperty -ErrorAction Stop` under a registry-root seam:
  `HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced` `Hidden` 1, `HideFileExt` 0
  and `ShowSuperHidden` 1, and `...\Explorer\CabinetState` `FullPath` 1, then prints
  `note: Explorer settings apply after Explorer restarts or you sign in again` (Explorer is not
  restarted). `boxstarter` leaves `choco_packages.psd1` (an installed copy is not removed).
- **Execution policy.** `Set-ExecutionPolicy Unrestricted -Scope CurrentUser -Force` runs only when
  `Get-ExecutionPolicy -Scope CurrentUser` is not already `Unrestricted`; an error whose
  `FullyQualifiedErrorId` starts with `ExecutionPolicyOverride` is printed as
  `note: execution policy overridden by a higher scope` and does not fail the step.
- **Packages.** `Install-ChocolateyPackage` requires Chocolatey 2 or later (`choco --version`;
  otherwise its step fails with `Chocolatey 2 or later is required (found <version>)`, because on
  1.x `choco list` queries the remote feed). It calls `choco list --limit-output` once, parses
  `name|version` lines case-insensitively, and installs every listed package that is missing, on
  every `-setup`. Exit 0 or 3010 prints `Installed <package>` (3010 records a reboot); 1641 prints
  `Installed <package>; restart in progress` and ends the run as above; anything else prints
  `Failed to install <package>: exit <code>`; the step fails after the loop when any install
  failed. `Invoke-DotfilesUpdate` checks `choco upgrade all -y` with the same codes (its step fails
  on anything else; the other update steps still run). `powershell-core` is not in the list.
- **Machine settings and drift.** The settings: all three firewall profiles disabled, RDP enabled
  (`fDenyTSConnections` 0), and `Microsoft-Hyper-V` and `Containers-DisposableClientVM` enabled.
  `Enabled` and `EnablePending` count as enabled; `Disabled`, `DisablePending` and
  `DisabledWithPayloadRemoved` as not; a feature the edition does not have prints
  `note: <feature> not available on this edition` and is skipped. The marker
  `%ProgramData%\dotfiles\setup-applied` (path overridable through a test seam) holds the UTC date.
  With no marker, or with `-Enforce`, `-setup` applies the settings; with the marker and no
  `-Enforce` it prints one line per differing setting from `drift: firewall <profile> enabled`,
  `drift: rdp disabled` and `drift: feature <name> not enabled`, then
  `run setup_windows.ps1 -setup -Enforce to apply`, changes none of them, and drift alone does not
  fail the run; a setting that cannot be read fails the step instead of reading as compliant.
- **Switches.** Exactly one of `-setup` or `-update` is required; `-Enforce` only with `-setup`,
  `-Reboot` only with `-update`. Anything else prints
  `usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]` and exits 1.
- **Restarts.** `Enable-WindowsOptionalFeature` gets `-NoRestart`. A reboot needed by a feature,
  a Chocolatey exit 3010 or `wsl --install` is collected for the final `reboot required`. `-update`
  collects the Windows Update restart instead of calling `shutdown.exe`; `-Reboot` restores the
  restart and affects nothing else.
- **`.gitconfig`.** `Copy-GitConfig` becomes `Set-GitConfigLink`: when the repo's
  `.gitconfig_windows` exists, `New-SafeLink` links `~/.gitconfig` to it (a regular file is backed
  up once); when it does not, the step fails with `.gitconfig_windows not found at <path>`.
  `git config --global` then writes into the tracked file, as on Linux and macOS.
- **Module failures reach `-update`.** `Install-PinnedModule` installs each module with
  `-ErrorAction Stop`, continues after a failure, and throws at the end naming every failed module;
  the install and update scripts end with `exit 1` on that throw and `exit 0` otherwise, and
  `Update-PowerShellModule` sets `$global:LASTEXITCODE = 0` before calling the update script and
  fails its step when the script's exit code is non-zero.
- **npm.** `Set-NpmGlobalPackages` skips the install when the pinned version is installed and its
  step fails when `npm` exits non-zero.
- **Profile.** `Get-Command` uses `-ErrorAction SilentlyContinue`; the PSFzf options and the Tab
  handler run only when PSFzf was imported.
- **Exit codes and tests.** `Invoke-Main` and `Invoke-Bootstrap` return the exit code instead of
  calling `exit`, and each script's guard line is `exit (Invoke-Main @PSBoundParameters)` (or
  `Invoke-Bootstrap`), because an `exit` inside a function a Pester test calls aborts the whole
  test file with no error record (measured on pwsh 7.7, Pester 6.1.0).
- **Lint, coverage and 5.1 CI.** `bootstrap.ps1` joins the production lint list and the coverage
  path. The 5.1 compatibility rules run with `Enable = $true` and `TargetVersions`/profiles for 5.1,
  and a canary file `powershell/tests/compat-canary.ps1` (not matched by `*.Tests.ps1`) with
  one 7-only construct must yield exactly one
  finding, so the rules are proven live. The test lint list is the `tests/*.Tests.ps1` glob and
  fails when it matches nothing. The `powershell-windows` job adds steps under `shell: powershell`
  that put the pwsh CurrentUser module folder on the module path, import Pester with
  `-RequiredVersion` from the pin file, run `bootstrap.ps1`'s tests with a failure exit and at
  least one executed test, and run `powershell -File setup_windows.ps1 -setup`, asserting exit 1
  and the "needs PowerShell 7" message.
- **Not changed here:** module-install speed (PSResourceGet, pruning, a single module scan in
  `Install-PinnedModule`) waits for the cruncher measurements and a later spec.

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
- **R10.** `[P2]` `powershell/bootstrap.ps1` sets `$ErrorActionPreference = 'Stop'` and TLS 1.2; refuses without elevation; refuses, printing `winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements` and the `git.exe clone https://github.com/brujack/dotfiles.git` command, unless it runs from `%USERPROFILE%\git-repos\personal\dotfiles\powershell`, the parent holds `.git` and `$env:ProgramFiles\Git\cmd\git.exe` exists; copies the tracked `.ssh/config` to `%USERPROFILE%\.ssh\config` only when that file is absent; appends a pinned GitHub ed25519 host-key line to `%USERPROFILE%\.ssh\known_hosts` as ASCII with a leading newline only when that exact line is absent; prints ssh's stderr and refuses with `GitHub SSH check failed: put the GitHub key, without a passphrase, at %USERPROFILE%\.ssh\github, then re-run` when `git ls-remote git@github.com:brujack/ai-config HEAD`, run through git's full path with `GIT_SSH_COMMAND='ssh -o BatchMode=yes'` under a local `$ErrorActionPreference = 'Continue'`, exits non-zero; its body is `Invoke-Bootstrap`, called only when `$MyInvocation.InvocationName -ne '.'`, with seams for elevation, paths, git, the download and `choco`.
- **R11.** `[P2]` When `choco.exe` is absent, `bootstrap.ps1` downloads a pinned `chocolatey.<version>.nupkg`, compares its SHA256 with a constant in the script, stops printing both hashes and running nothing on a mismatch, and otherwise saves it as `chocolatey.zip`, extracts it, runs its `tools\chocolateyInstall.ps1` under a local `$ErrorActionPreference = 'Continue'`, copies the nupkg to `$env:ChocolateyInstall\lib\chocolatey\chocolatey.nupkg`, reloads the process PATH from the machine and user environment, and stops with `Chocolatey install failed` when `$env:ChocolateyInstall\bin\choco.exe` is absent; later `choco` calls use that full path under a local `Continue` with no stderr redirection, checked by exit code; no code downloads and executes `install.ps1` or the Boxstarter bootstrapper.
- **R12.** `[P2]` `bootstrap.ps1` downloads with `Invoke-WebRequest -UseBasicParsing` under `$ProgressPreference = 'SilentlyContinue'`; it installs `powershell-core` with Chocolatey (0 and 3010 succeed, 3010 printing `reboot required`; 1641 stops with `reboot required: restart in progress; re-run bootstrap.ps1 after it`; anything else stops), runs `choco pin add -n powershell-core` and stops on a non-zero exit, reloads the process PATH, refuses when `$env:ProgramFiles\PowerShell\7\pwsh.exe` is absent, runs it with `-NoProfile -File (Join-Path $PSScriptRoot 'setup_windows.ps1') -setup`, and `Invoke-Bootstrap` returns that exit code to the guard line `exit (Invoke-Bootstrap)`.
- **R13.** `[P2]` Under Windows PowerShell (`$PSVersionTable.PSEdition -eq 'Desktop'`) `setup_windows.ps1` prints `setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1` and exits 1; under pwsh without elevation it prints `setup_windows.ps1 must run as Administrator` and exits 1, through a testable elevation seam; unless exactly one of `-setup` or `-update` is given, with `-Enforce` only alongside `-setup` and `-Reboot` only alongside `-update`, it prints `usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]` and exits 1; `setup_windows.ps1` contains no `$BoxstarterBootstrapperSha256` and no `Get-Boxstarter`, and the package step fails with `Chocolatey not found; run bootstrap.ps1` when `choco.exe` is absent.
- **R14.** `[P2]` `Invoke-Main` runs every step through `Invoke-Step`, which sets `$ErrorActionPreference = 'Stop'` in its own scope, catches a terminating error, prints `failed: <name>: <message>` and continues; no script-wide `$ErrorActionPreference = 'Stop'` exists; `Invoke-Main` prints `<n> step(s) failed: <names>` and returns 1 when any step failed, 0 otherwise, never calls `exit`, and the script's guard line is `exit (Invoke-Main @PSBoundParameters)`; and prints the summary and `reboot required` from a `finally` block; every call into a script or CDXML module function (`Get-NetFirewallProfile`, `Set-NetFirewallProfile`, PowerShellGet) passes `-ErrorAction Stop`; a test shows a step whose script-module function writes a non-terminating error is reported as failed.
- **R15.** `[P2]` `-setup` runs the machine settings first, writes the marker only when that step recorded no failure, then the package step, then a reload of PATH (not PSModulePath) from the machine and user environment, then Explorer options; a Chocolatey exit 1641 stops the package loop and ends the run with no later package or step run and `reboot required: restart in progress` printed; the Claude and Cursor link steps fail with `ai-config missing at <path>` and change nothing when the ai-config checkout does not exist.
- **R16.** `[P2]` `Set-ExplorerOption` sets, with `Set-ItemProperty -ErrorAction Stop` under a registry-root seam, `Explorer\Advanced` `Hidden` 1, `HideFileExt` 0, `ShowSuperHidden` 1 and `Explorer\CabinetState` `FullPath` 1 under `HKCU:\Software\Microsoft\Windows\CurrentVersion`, prints `note: Explorer settings apply after Explorer restarts or you sign in again`, and no code calls `Set-WindowsExplorerOptions`; `Set-ExecutionPolicy Unrestricted -Scope CurrentUser -Force` runs only when `Get-ExecutionPolicy -Scope CurrentUser` is not `Unrestricted`, and an error whose `FullyQualifiedErrorId` starts with `ExecutionPolicyOverride` prints `note: execution policy overridden by a higher scope` without failing the step.
- **R17.** `[P2]` `Install-ChocolateyPackage` fails its step with `Chocolatey 2 or later is required (found <version>)` when `choco --version` is below 2; otherwise it calls `choco list --limit-output` once, matches names case-insensitively, installs every listed package that is missing on every run, prints `Installed <package>` for exit 0 or 3010, prints `Installed <package>; restart in progress` for 1641, prints `Failed to install <package>: exit <code>` otherwise, records a reboot for 3010 and 1641, and fails its step after the loop when any install failed.
- **R18.** `[P2]` `Invoke-DotfilesUpdate` checks `choco upgrade all -y` with the same exit codes, ends `-update` with no later step on 1641, and fails only that step on any other code; `choco_packages.psd1` lists neither `powershell-core` nor `boxstarter`; whenever `choco list --limit-output` shows `powershell-core` installed, both `-setup`'s package step and `-update` run `choco pin add -n powershell-core` before any install or upgrade and fail that step on a non-zero exit.
- **R19.** `[P2]` The machine settings are all three firewall profiles disabled, `fDenyTSConnections` 0, and `Microsoft-Hyper-V` and `Containers-DisposableClientVM` in `Enabled` or `EnablePending`; `Disabled`, `DisablePending` and `DisabledWithPayloadRemoved` count as not enabled; a feature missing on the edition prints `note: <feature> not available on this edition` and is skipped; the marker is `%ProgramData%\dotfiles\setup-applied` (overridable through a test seam) holding the UTC date; with the marker present and no `-Enforce`, `-setup` prints `drift: firewall <profile> enabled`, `drift: rdp disabled` or `drift: feature <name> not enabled` per differing setting, then `run setup_windows.ps1 -setup -Enforce to apply`, changes none of them, and does not fail the run for drift; a setting that cannot be read fails the step; with no marker or with `-Enforce` it applies them.
- **R20.** `[P2]` `Enable-WindowsOptionalFeature` is called with `-NoRestart`; a reboot needed by a feature, a Chocolatey exit 3010, or `wsl --install` is collected for the final `reboot required`; `Install-WindowsUpdate` collects its restart instead of calling `shutdown.exe` unless `-Reboot` was passed, and `-Reboot` affects nothing else.
- **R21.** `[P2]` `Set-GitConfigLink` links `~/.gitconfig` to the repo's `.gitconfig_windows` through `New-SafeLink` when that file exists, fails its step with `.gitconfig_windows not found at <path>` when it does not, and no code deletes `~/.gitconfig`.
- **R22.** `[P2]` `Install-PinnedModule` installs each module with `-ErrorAction Stop`, continues after a failure and throws at the end naming every failed module; `install_powershell_modules.ps1` and `update_powershell_modules.ps1` end with `exit 1` on that throw and `exit 0` otherwise; `Update-PowerShellModule` sets `$global:LASTEXITCODE = 0` before calling the update script and fails its step when the script's exit code is non-zero.
- **R23.** `[P2]` `Set-NpmGlobalPackages` skips the install when the pinned version is installed and fails its step when `npm` exits non-zero; `profile.ps1` calls `Get-Command` with `-ErrorAction SilentlyContinue` and calls `Set-PsFzfOption` and registers the Tab handler only when PSFzf was imported.
- **R24.** `[P2]` `bootstrap.ps1` is in the production lint list and the coverage path; `bootstrap.ps1` has 0 findings and `setup_windows.ps1` 0 `PSUseCompatibleSyntax` findings under the compatibility rules enabled for Windows PowerShell 5.1, through a third lint pass in `runner-common.ps1`: `powershell/PSScriptAnalyzerSettings.Compat51.psd1` (`PSUseCompatibleSyntax`, `PSUseCompatibleCommands`, `PSUseCompatibleTypes`) over `bootstrap.ps1` and `tests/compat-canary.ps1`, and `powershell/PSScriptAnalyzerSettings.Syntax51.psd1` (`PSUseCompatibleSyntax` only) over `setup_windows.ps1`; `powershell/tests/compat-canary.ps1` with one 7-only construct yields exactly one finding, and that pass expects it; the test lint list is the `tests/*.Tests.ps1` glob and the runner fails when it matches nothing.
- **R25.** `[P2]` The `powershell-windows` job runs, under `shell: powershell`, `bootstrap.ps1`'s tests with Pester imported with `-RequiredVersion` from the pin file, failing when any test fails or none runs, and `powershell -File setup_windows.ps1 -setup`, asserting exit 1 and `setup_windows.ps1 needs PowerShell 7; on a new machine run bootstrap.ps1`, and the step ends with an explicit `exit 0` after its assertions; the 5.1 compatibility rules do not flag `$IsWindows` (measured), so this real 5.1 run is the only guard for that class.
- **R26.** `[P2]` `powershell/README.md` documents the fresh-box order: `winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements` (or the machine-wide Git installer without winget), the HTTPS clone with git's full path, the passphrase-free GitHub key at `%USERPROFILE%\.ssh\github`, then `powershell -ExecutionPolicy Bypass -File <path>\bootstrap.ps1`, and how to refresh the Chocolatey nupkg pin (`Get-FileHash -Algorithm SHA256`).
- **R27.** Coverage over the scripts on the coverage path stays at or above 90% on each OS after each PR.
- **R28.** `[P2]` `choco_packages.psd1` keeps `git`, so Chocolatey owns Git updates after the first `-setup` reinstalls it over the winget copy; this is intended.

- **V1.** Each PR shows the `powershell` and `powershell-windows` jobs green with coverage of 90% or more, and PR 2 shows the Windows PowerShell 5.1 steps green.
- **V2.** After PR 2 merges, on cruncher: `choco --version` is recorded; a first `setup_windows.ps1 -setup` records the number of `Installed` and `Failed to install` lines, any `failed:` step lines, whether `reboot required` appears, and its elapsed time against a run before PR 2, an input to the deferred module-speed spec; the operator then enables one firewall profile and runs `-setup` again, which must print `drift: firewall <profile> enabled` and leave the profile enabled.
- **V3.** The operator runs `setup_windows.ps1 -update` on cruncher and records the elapsed time and whether any `Installing '...'` lines appear.
- **V4.** In Windows Sandbox (a fresh Windows PowerShell 5.1 box, no git or winget), the operator installs Git from its installer, clones dotfiles over HTTPS to `%USERPROFILE%\git-repos\personal\dotfiles`, copies the GitHub key to `%USERPROFILE%\.ssh\github`, and runs `bootstrap.ps1`; it reaches `setup_windows.ps1`, every step prints a result, and the Explorer-options step succeeds on the first run.
- **V5.** On cruncher, the operator records how pwsh was installed (`choco list --limit-output` showing `powershell-core` or not); when Chocolatey owns it, `choco pin list` shows `powershell-core` after `-setup`; and `HKLM:\SOFTWARE\Microsoft\PowerShellCore` shows `UseMU` and `EnableMU` equal to 1.
- **V6.** Before the PR 2 plan is written, the `powershell-core` Chocolatey package's `tools\chocolateyInstall.ps1` (`choco download powershell-core` or the package page) is read and the MSI properties it passes are recorded; if it disables Microsoft Update, the pwsh update design is reopened with the operator.

- **N1.** No module split (`.psm1`) of `setup_windows.ps1`.
- **N2.** No PSResourceGet migration, no pruning of installed module versions and no change to how `Install-PinnedModule` scans installed modules.
- **N3.** No firewall policy change: on first setup and with `-Enforce` all three profiles are disabled, as today.
- **N4.** PR 1 changes no behaviour on a real machine; in PR 1 `Invoke-Main` keeps today's `$IsWindows` guard.
- **N5.** No test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry, execution-policy, `wsl`, `git`, `ssh`, `npm`, `Install-Module`, `Update-Module`, `Set-PSRepository`, or `shutdown.exe` command, and none writes outside TestDrive, except R25's `powershell -File setup_windows.ps1 -setup`, which exits at the edition check before any effect.
- **N6.** The 90% coverage floor is not lowered and no script leaves the coverage path.
- **N7.** Outside Chocolatey's own package mechanism, no unpinned script is downloaded and executed: Chocolatey itself comes only from the SHA256-pinned nupkg.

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

### Round 2

Reviewed at commit: `37479856`

- **Goal-Fit.** Finding: `pwsh -ExecutionPolicy Bypass` plus `Stop` makes `Set-ExecutionPolicy` raise `ExecutionPolicyOverride` and end every bootstrapped run (traced in `ExecutionPolicyCommands.cs`, probed the Stop half); an `exit 1` from the update script never reaches `-update` (probed); tests run under Continue, so they cannot see Stop's effects; one failed package aborts the rest; the marker's independence depended on an unstated order; Boxstarter installed by the package loop does not resolve in the running session; the 5.1 CI path could load the inbox Pester; the 5.1 refusal could become unparseable; no fresh-box verification. Assumption: `Set-WindowsExplorerOptions` resolves in the pwsh session after the package loop; settled in Windows Sandbox (V4).
- **Ergonomics.** Finding: `choco upgrade all` still upgrades the bootstrap's `powershell-core`; one failed package blocks the rest of `-setup` and every `-update`, Windows Update included; the hand-off was cwd-relative; how the checkout reaches a fresh box and the private ai-config SSH clone were unstated; drift lines, remedy and exit code underspecified; switch combinations unvalidated; test-lint gaps. Assumption: a GitHub SSH key is present before the bootstrap (operator: no, add a check).
- **Risk.** Finding: the same `ExecutionPolicyOverride` abort; the bootstrap could exit 0 having run nothing (non-terminating CommandNotFound, stale `$LASTEXITCODE`); the R13 reorder does not make Boxstarter resolve; installing Chocolatey unpinned moved the trust root; a failed package or upgrade gated Windows Update; R20's exit not seen; N4 versus the `$IsWindows` guard; features missing on the edition and `DisablePending` undefined; 1641 means a restart already started; no marker test seam. Assumption: the same Boxstarter resolution question.
- **Adversarial gate.** N/A.

### Revision after round 2

Revised at the commit that adds this section, with the operator's SSH decision (check up front): no global `Stop`; `Invoke-Step` collects failures and every step runs, exit 1 at the end; bootstrap with `Stop`, TLS 1.2, SSH check, pinned Boxstarter bootstrapper for Chocolatey (N7), `choco pin` for `powershell-core`, full-path pwsh, `$PSScriptRoot` hand-off, no policy override, checkout location check; `setup_windows.ps1` parses under 5.1 and the 5.1 CI step proves the refusal; machine settings and marker first, PATH/PSModulePath refresh after packages, Explorer options after the refresh; `Set-ExecutionPolicy` only when needed, override reported as a note; 1641 stops the loop; drift lines, remedy and no failure for drift; usage line for bad switch combinations; `DisablePending` and missing features defined; marker seam; module failures reach `-update`; V4 runs the bootstrap in Windows Sandbox.

### Round 3

Reviewed at commit: `70529541`

- **Goal-Fit.** Finding: the bootstrap required a git checkout that only the bootstrap could produce; N7 was false (the pinned Boxstarter bootstrapper runs an unpinned `chocolatey.org/install.ps1`); `Invoke-Step` without a step-local `Stop` reported cmdlet failures as success (probed on pwsh 7.7: 0 failures, rc 0); the `ssh -T` check throws on success under 5.1 `Stop` (prediction). Assumption: Boxstarter's `Set-WindowsExplorerOptions` runs under pwsh 7; unverified, so it now runs under Windows PowerShell.
- **Ergonomics.** Finding: the same checkout circularity, with a ZIP's Mark-of-the-Web refused by pwsh's shipped RemoteSigned policy; the same N7 and SSH defects plus a host-key prompt and a `gh auth login` remedy naming an uninstalled tool; 1641 let later steps race a restart; `bootstrap.ps1` outside lint and coverage; compatibility rules vacuous unless enabled (probed); `-setup -update` unspecified. Assumption: the checkout is a real git clone; operator chose winget git then HTTPS clone.
- **Risk.** Finding: N7/R10 contradiction and a silently swallowed bootstrapper failure; SSH under 5.1 `Stop`; `Invoke-Step` misses non-terminating errors so the marker lands on a half-applied box (probed); stale `$LASTEXITCODE` after a 3010 fails the module step (probed); 1641 race; continue-on-failure lets link steps back up real files and link to a missing ai-config; the pin's interaction with Microsoft Update; the removed `-ExecutionPolicy` override is inherited anyway through `PSExecutionPolicyPreference`. Assumption: Windows OpenSSH authenticating implies git's bundled ssh does; the gate now tests with git itself.
- **Adversarial gate.** N/A.

### Revision after round 3

Revised at the commit that adds this section, with the operator's decisions (winget git then HTTPS clone; Chocolatey from a pinned nupkg): documented fresh-box order and a checkout refusal; host key pinned and the SSH gate run as `git ls-remote` with BatchMode under a local `Continue`; Chocolatey from a SHA256-checked nupkg, Boxstarter bootstrapper and its pin removed; 1641 ends the bootstrap and the setup run; `Invoke-Step` sets `Stop` in its own scope with a non-terminating-error test; marker only when the settings step succeeded; link steps refuse without ai-config; Explorer options run under Windows PowerShell; `$LASTEXITCODE` reset and explicit exits in the module scripts; `bootstrap.ps1` in lint and coverage, a canary for the compatibility rules, a non-empty test glob; exactly one of `-setup`/`-update`; pwsh updates through Microsoft Update (V5).

### Round 4

Reviewed at commit: `19a6b2fc`

- **Goal-Fit.** Finding: the operator's GitHub key is `~/.ssh/github`, selected only by the tracked `.ssh/config`, which Windows never receives, so the gate refuses forever (measured on `claude`: `github` authenticates, `id_ed25519` is denied); 5.1's `Expand-Archive` refuses a `.nupkg`; a stale Boxstarter `-ErrorAction` sentence. Assumption: the `powershell-core` package leaves Microsoft Update on; now V6 before the plan.
- **Ergonomics.** Finding: the same key and extraction defects; `choco` absent from the session PATH after a direct `chocolateyInstall.ps1`; the PSModulePath refresh lost its consumer and would drop pwsh's own module paths; winget may choose user scope; no pin-refresh recipe; the canary must not match `*.Tests.ps1`. Assumption: winget installs Git machine-wide; now forced with `--scope machine`.
- **Risk.** Finding: a preference variable does not reach script or CDXML module functions (probed), so NetSecurity failures pass `Invoke-Step` and the marker is written; the nupkg path omitted `install.ps1`'s `.zip` copy, PATH refresh and lib copy; passphrase keys and known_hosts edge cases (exact-line match, ASCII); 1641 did not stop the loop or `-update`; `bootstrap.ps1` had no dot-source guard or seams (N5); stderr from native calls under 5.1 `Stop`; N7 false for the `boxstarter` package. Assumption: the key has no passphrase; confirmed on `claude` by the goal-fit lens (`ssh-keygen -y -P ''` succeeds).
- **Adversarial gate.** N/A.

### Revision after round 4

Revised at the commit that adds this section: tracked `.ssh/config` copied when absent and the key named `%USERPROFILE%\.ssh\github`, passphrase keys stated unsupported, ssh stderr printed, exact known_hosts line in ASCII; winget `--scope machine` with agreement flags and a no-winget fallback; the nupkg path follows `install.ps1` (`.zip`, local `Continue`, lib copy, PATH reload, `choco.exe` check, full-path `choco`); bootstrap body in a guarded `Invoke-Bootstrap` with seams; `-ErrorAction Stop` on module-function calls and a script-module test; unreadable settings fail the drift step; PATH-only reload; 1641 stops the loop and ends `-setup` and `-update`; `boxstarter` kept in the list; canary named; pin-refresh recipe; N7 reworded; V6 reads the `powershell-core` package before the plan.

## External Review

### Round 1 (reviewed at `9c02cf3b`)

Report: [round1.md](2026-11-29-powershell-worldclass-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence                                                                                                                                                                                                                                                                                                                                            | reviewer verdict | operator (Step 9) |
| ------- | ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- | ----------------- |
| F1.1    | Fixed       | Boxstarter dropped: `Set-WindowsExplorerOptions` is its only call site (`setup_windows.ps1:355`); Design "Explorer options without Boxstarter", R16 now four `Set-ItemProperty -ErrorAction Stop` writes under a registry seam, R18 removes `boxstarter` from the list, N5 loses the `powershell.exe -Command` entry, V4 requires first-run success | unjudged         |                   |
| F1.2    | Fixed       | R18: `-setup`'s package step and `-update` run `choco pin add -n powershell-core` whenever `choco list` shows it installed; V5 records how cruncher's pwsh was installed                                                                                                                                                                            | unjudged         |                   |
| F1.3    | Fixed       | Design "Exit codes and tests"; R12 and R14: `Invoke-Bootstrap`/`Invoke-Main` return the code, guard lines `exit (Invoke-…)`                                                                                                                                                                                                                         | unjudged         |                   |
| F1.4    | Fixed       | R25: the step ends with an explicit `exit 0` after its assertions                                                                                                                                                                                                                                                                                   | unjudged         |                   |
| F1.5    | Fixed       | R24 names the third pass: `PSScriptAnalyzerSettings.Compat51.psd1` over `bootstrap.ps1` and the canary, `PSScriptAnalyzerSettings.Syntax51.psd1` over `setup_windows.ps1`                                                                                                                                                                           | unjudged         |                   |
| F1.6    | Fixed       | R25 states the compat rules do not flag `$IsWindows` and the real 5.1 run is the only guard for that class                                                                                                                                                                                                                                          | unjudged         |                   |
| F1.7    | Fixed       | R12: `Invoke-WebRequest -UseBasicParsing` under `$ProgressPreference = 'SilentlyContinue'`                                                                                                                                                                                                                                                          | unjudged         |                   |
| F1.8    | Fixed       | R28 records keeping `git` in the list as intended (Chocolatey owns Git updates after the first `-setup`)                                                                                                                                                                                                                                            | unjudged         |                   |
| F1.9    | Fixed       | V2: the elapsed time is an input to the deferred module-speed spec                                                                                                                                                                                                                                                                                  | unjudged         |                   |

Stopped: reviewer recommended stopping in round 1

## Amendments

- R12 -> `[P2]` `bootstrap.ps1` downloads with `Invoke-WebRequest -UseBasicParsing` under `$ProgressPreference = 'SilentlyContinue'`; it installs `powershell-core` with Chocolatey passing `--params "/USE_MU /ENABLE_MU"` (0 and 3010 succeed, 3010 printing `reboot required`; 1641 stops with `reboot required: restart in progress; re-run bootstrap.ps1 after it`; anything else stops), runs `choco pin add -n powershell-core` and stops on a non-zero exit, reloads the process PATH, refuses when `$env:ProgramFiles\PowerShell\7\pwsh.exe` is absent, runs it with `-NoProfile -File (Join-Path $PSScriptRoot 'setup_windows.ps1') -setup`, and `Invoke-Bootstrap` returns that exit code to the guard line `exit (Invoke-Bootstrap)`. — V6 (2026-11-29): the `powershell-core` 7.6.10 package's `tools/chocolateyinstall.ps1` appends `USE_MU=0` and `ENABLE_MU=0` unless package parameters name them, so a pinned install would never update; the operator chose pin plus Microsoft Update.
- adds R29 [P2]: `Get-ChocoPackageList` reads `choco_packages.psd1` with `-ErrorAction Stop`, and a missing or unreadable file fails the package step with `choco_packages.psd1 not found at <path>`. — dotfiles#510 bug-scan: a missing data file printed one error, installed nothing and setup continued.
- adds R30 [P2]: The guard line is `if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-Main @PSBoundParameters) }`; a child `pwsh -NoProfile -File setup_windows.ps1 -Enforce` prints the usage line and exits 1, and dot-sourcing the script with `-Enforce` prints nothing and exits 0. — dotfiles#510 test-quality: the dispatch line's switch mapping and the dot-source guard had no discriminating test; splatting removes the mapping and the usage refusal makes the guard observable without running any step.
- R12 -> `bootstrap.ps1` downloads with `Invoke-WebRequest -UseBasicParsing` under `$ProgressPreference = 'SilentlyContinue'`; it installs `powershell-core` with Chocolatey passing `--params "/USE_MU /ENABLE_MU"` (0 and 3010 succeed, 3010 printing `reboot required`; 1641 stops with `reboot required: restart in progress; re-run bootstrap.ps1 after it`; anything else stops), runs `choco pin add -n powershell-core` and stops on a non-zero exit, reloads the process PATH, refuses when `$env:ProgramFiles\PowerShell\7\pwsh.exe` is absent, runs it with `-NoProfile -File (Join-Path $PSScriptRoot 'setup_windows.ps1') -setup`, and `Invoke-Bootstrap` returns that exit code to the guard line `exit (Invoke-Bootstrap)`. — the earlier R12 amendment repeated the label as literal text; same requirement, label kept.
- R14 -> `Invoke-Main` runs every step through `Invoke-Step`, which sets `$ErrorActionPreference = 'Stop'` in its own scope, catches a terminating error, prints `failed: <name>: <message>` and continues; no script-wide `$ErrorActionPreference = 'Stop'` exists; `Invoke-Main` prints `<n> step(s) failed: <names>` and returns 1 when any step failed or a Chocolatey 1641 restart ended the run early (printing `<n> step(s) not run: <names>` after `reboot required: restart in progress` when any step was skipped), 0 otherwise, never calls `exit`, and the script's guard line is `exit (Invoke-Main @PSBoundParameters)`; and prints the summary and `reboot required` from a `finally` block; every call into a script or CDXML module function (`Get-NetFirewallProfile`, `Set-NetFirewallProfile`, PowerShellGet) passes `-ErrorAction Stop`; a test shows a step whose script-module function writes a non-terminating error is reported as failed. — a run cut short by a restart returned 0 and read as complete (automated security review of 252b4bf4); it now returns 1 and names the skipped steps.
- R11 -> The Chocolatey root is the fixed `%ProgramData%\chocolatey`, never `$env:ChocolateyInstall`. When that folder exists, `bootstrap.ps1` refuses with `Chocolatey folder <root> is owned by <owner>, not Administrators or SYSTEM: remove it, then re-run` unless its owner SID is `S-1-5-32-544` or `S-1-5-18`. When `bin\choco.exe` exists it is trusted only when `Get-AuthenticodeSignature` reports `Valid` and the signer certificate's simple name is `Chocolatey Software, Inc`; otherwise it refuses with `choco.exe at <path> is not signed by Chocolatey Software: remove <root>, then re-run`. When `choco.exe` is absent, `bootstrap.ps1` downloads a pinned `chocolatey.<version>.nupkg`, compares its SHA256 with a constant in the script, stops printing both hashes and running nothing on a mismatch, and otherwise saves it as `chocolatey.zip`, extracts it, and runs its `tools\chocolateyInstall.ps1` under a local `$ErrorActionPreference = 'Continue'` with that script's output sent to the host, never into a return value. It then copies the nupkg to `<root>\lib\chocolatey\chocolatey.nupkg`, reloads the process PATH from the machine and user environment, and stops with `Chocolatey install failed` when `<root>\bin\choco.exe` is absent or fails the same signature check. Later `choco` calls use that full path under a local `Continue` with no stderr redirection, checked by exit code. No code downloads and executes `install.ps1` or the Boxstarter bootstrapper. — dotfiles PR 2 security review: another local account can create `%ProgramData%\chocolatey` (ProgramData lets Users create folders) and plant a `choco.exe` the elevated run would execute; the operator chose to fix it (2026-11-30). PR 2 bug-scan F1: the real install script writes to the output stream, so its strings became the function's return value and a fresh box exited 0 before installing pwsh.
- R19 -> The machine settings are all three firewall profiles disabled, `fDenyTSConnections` 0, and `Microsoft-Hyper-V` and `Containers-DisposableClientVM` in `Enabled` or `EnablePending`. `Disabled`, `DisablePending` and `DisabledWithPayloadRemoved` count as not enabled. A feature missing on the edition prints `note: <feature> not available on this edition` and is skipped. The marker is the `SetupApplied` value, holding the UTC date, under `HKLM:\SOFTWARE\dotfiles`, a key only administrators can write. With the marker present and no `-Enforce`, `-setup` prints `drift: firewall <profile> enabled`, `drift: rdp disabled` or `drift: feature <name> not enabled` for each differing setting, then `run setup_windows.ps1 -setup -Enforce to apply`. It changes none of them and does not fail the run for drift. A setting that cannot be read fails the step. With no marker, or with `-Enforce`, it applies them. — dotfiles PR 2 security review: a standard user can pre-create `%ProgramData%\dotfiles` as a junction, redirecting the elevated marker write; the operator chose to fix it (2026-11-30).
- R20 -> `Enable-WindowsOptionalFeature` is called with `-All -NoRestart`. A reboot needed by a feature, a Chocolatey exit 3010, or `wsl --install` is collected for the final `reboot required`. `Install-WindowsUpdate` collects its restart instead of calling `shutdown.exe` unless `-Reboot` was passed, and `-Reboot` affects nothing else. — PR 2 bug-scan F2: `Microsoft-Hyper-V` sits under `Microsoft-Hyper-V-All`, and without `-All` DISM can refuse while the parent is disabled. Now that the step fails on that error, the marker would never be written and every run would fail.
- R11 -> The Chocolatey root is the fixed `%ProgramData%\chocolatey`, never `$env:ChocolateyInstall`. When that folder exists, `bootstrap.ps1` checks three paths before trusting anything in it: the root, `<root>\bin` (when present) and `<root>\bin\choco.exe` (when present). Any of them that is a reparse point refuses with `Chocolatey folder <root> holds a link at <path>: remove <root>, then re-run`. Any of them whose access rules (inherited ones included) give an allow entry carrying a write right (write or append data, write attributes or extended attributes, delete, delete child, change permissions, take ownership, generic write or generic all) to an identity other than `S-1-5-32-544` or `S-1-5-18` refuses with `Chocolatey folder <root> is writable by <sid> at <path>: remove <root>, then re-run`; entries that only apply to children (inherit-only) are not counted. The root itself must be owned by `S-1-5-32-544` or `S-1-5-18`, else it refuses with `Chocolatey folder <root> is owned by <sid>, not Administrators or SYSTEM: remove it, then re-run`. When `bin\choco.exe` exists it is trusted only when `Get-AuthenticodeSignature` reports `Valid` and the signer certificate's simple name is `Chocolatey Software, Inc`; otherwise it refuses with `choco.exe at <path> is not signed by Chocolatey Software: remove <root>, then re-run`. When `choco.exe` is absent, `bootstrap.ps1` downloads a pinned `chocolatey.<version>.nupkg`, compares its SHA256 with a constant in the script, stops printing both hashes and running nothing on a mismatch, and otherwise saves it as `chocolatey.zip`, extracts it, and runs its `tools\chocolateyInstall.ps1` under a local `$ErrorActionPreference = 'Continue'` with that script's output sent to the host, never into a return value. It then copies the nupkg to `<root>\lib\chocolatey\chocolatey.nupkg`, reloads the process PATH from the machine and user environment, and stops with `Chocolatey install failed` when `<root>\bin\choco.exe` is absent or fails the same link, access-rule and signature checks. Later `choco` calls use that full path under a local `Continue` with no stderr redirection, checked by exit code. No code downloads and executes `install.ps1` or the Boxstarter bootstrapper. — PR 2 commit security review of 49f0879a: an admin-owned root can still inherit ProgramData's rule that lets Users create folders, so a non-admin could plant a genuinely signed `choco.exe` beside its own helper scripts; ownership alone does not prove non-writability. Chocolatey 2.7.5's own `Ensure-Permissions` (`tools/chocolateysetup.psm1`) gives the root Administrators and SYSTEM full control, Users read and execute only, removes inheritance and sets the owner to Administrators, so a genuine install passes. A thumbprint pin was declined: `choco upgrade all` upgrades Chocolatey itself and its signing certificate rotates, while a `Valid` chain plus the CA-verified subject name holds across both.
- finding R10 (2026-11-30, P2, reviewer both): DIFFERS — Every other clause is present (Stop/TLS 1.2, elevation refusal, checkout/.git/git.exe refusal printing the winget and clone commands, ssh config copy only when absent, ASCII known_hosts append with a leading newline only when the exact line is absent, the exact SSH refusal text, the Invoke-Bootstrap guard and the seams). But GIT_SSH_COMMAND is set to '"<ProgramFiles>/Git/usr/bin/ssh.exe" -o BatchMode=yes', not 'ssh -o BatchMode=yes', and the test 'runs git ls-remote by full path with BatchMode ssh' asserts it is NOT like 'ssh *'. It also adds an unspecified refusal, "Git's ssh not found at <path>", which fires before any git call.
- R10 -> `powershell/bootstrap.ps1` sets `$ErrorActionPreference = 'Stop'` and TLS 1.2; refuses without elevation; refuses, printing `winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements` and the `git.exe clone https://github.com/brujack/dotfiles.git` command, unless it runs from `%USERPROFILE%\git-repos\personal\dotfiles\powershell`, the parent holds `.git` and `$env:ProgramFiles\Git\cmd\git.exe` exists; copies the tracked `.ssh/config` to `%USERPROFILE%\.ssh\config` only when that file is absent; appends a pinned GitHub ed25519 host-key line to `%USERPROFILE%\.ssh\known_hosts` as ASCII with a leading newline only when that exact line is absent; refuses with `Git's ssh not found at <path>` when Git's bundled `$env:ProgramFiles\Git\usr\bin\ssh.exe` is absent; prints ssh's stderr and refuses with `GitHub SSH check failed: put the GitHub key, without a passphrase, at %USERPROFILE%\.ssh\github, then re-run` when `git ls-remote git@github.com:brujack/ai-config HEAD`, run through git's full path with `GIT_SSH_COMMAND` set to that `ssh.exe`'s full path, double-quoted with forward slashes, followed by `-o BatchMode=yes`, under a local `$ErrorActionPreference = 'Continue'`, exits non-zero; its body is `Invoke-Bootstrap`, called only when `$MyInvocation.InvocationName -ne '.'`, with seams for elevation, paths, git, the download and `choco`. — PR 2 security review: a bare `ssh` in `GIT_SSH_COMMAND` is a PATH search from an elevated session (CWE-426), so the check runs Git's bundled ssh by absolute path, quoted for git's sh; the new refusal is the fail-closed branch when that binary is missing.
- finding R24 (2026-11-30, P2, reviewer B): DIFFERS — bootstrap.ps1 is in ProductionTargets and the coverage path, the settings files hold the named rules, the glob fails closed and the canary expects exactly one finding, but the Syntax51 pass also lints tests/bootstrap.Tests.ps1 and the canary is checked under both Compat51 and Syntax51, a wider target scope than the requirement's Compat51-over-bootstrap-and-canary / Syntax51-over-setup_windows split.
- R24 -> `bootstrap.ps1` is in the production lint list and the coverage path; `bootstrap.ps1` has 0 findings and `setup_windows.ps1` and `tests/bootstrap.Tests.ps1` 0 `PSUseCompatibleSyntax` findings under the compatibility rules enabled for Windows PowerShell 5.1, through a third lint pass in `runner-common.ps1`: `powershell/PSScriptAnalyzerSettings.Compat51.psd1` (`PSUseCompatibleSyntax`, `PSUseCompatibleCommands`, `PSUseCompatibleTypes`) over `bootstrap.ps1`, and `powershell/PSScriptAnalyzerSettings.Syntax51.psd1` (`PSUseCompatibleSyntax` only) over `setup_windows.ps1` and `tests/bootstrap.Tests.ps1`; `powershell/tests/compat-canary.ps1` with one 7-only construct yields exactly one `PSUseCompatibleSyntax` finding under each of the two 5.1 settings files, and that pass expects it; the test lint list is the `tests/*.Tests.ps1` glob and the runner fails when it matches nothing. — `tests/bootstrap.Tests.ps1` runs under Windows PowerShell 5.1 in the `powershell-windows` job (R25), so it must parse there; checking the canary under both settings files proves each file is live, which one canary run under Compat51 alone could not.
- finding R27 (2026-11-30, P2, reviewer both): NOT-BUILT — I looked for a per-OS coverage figure or a floor check covering the new path. The diff only appends ./bootstrap.ps1 to CodeCoverage.Path, with no measured coverage and no visible threshold assertion.
- R27 reviewed: R27 is a measured outcome, not a code change, so no diff can show it; the floor check is the existing 90% gate in `powershell/run-tests.ps1`, unchanged by this PR, and `make -C powershell test` at 67798964 reported coverage 97.18% (417 passed, 0 failed) on Linux; the Windows figure is V1's first CI run.
- R11 -> The Chocolatey root is the fixed `%ProgramData%\chocolatey`, never `$env:ChocolateyInstall`. When no item exists at the root path (a dangling link counts as an item: its attributes are read without following it), `bootstrap.ps1` first creates the root itself with a protected access list: owner `S-1-5-32-544`; Allow FullControl to `S-1-5-32-544` and `S-1-5-18`; Allow ReadAndExecute to `S-1-5-32-545`; all container- and object-inherit; inheritance from `%ProgramData%` removed. Chocolatey's installer then finds the folder present and its own `Ensure-Permissions` rewrites the same list, so the folder is never writable by Users. Whether the folder was just created or already existed, `bootstrap.ps1` then checks the whole tree: the root and every file and folder under it, except the contents of `<root>\logs` (log data, never executed). An item that is a reparse point refuses with `Chocolatey folder <root> holds a link at <path>: remove <root>, then re-run`. An item whose access rules (inherited ones included) give an Allow entry carrying a write right (write or append data, write attributes or extended attributes, delete, delete child, change permissions, take ownership, generic write or generic all) to an identity other than `S-1-5-32-544` or `S-1-5-18` refuses with `Chocolatey folder <root> is writable by <sid> at <path>: remove <root>, then re-run`; entries that only apply to children (inherit-only) are not counted. An item owned by an identity other than `S-1-5-32-544` or `S-1-5-18` refuses with `Chocolatey folder <root> holds <path> owned by <sid>, not Administrators or SYSTEM: remove <root>, then re-run`. When `bin\choco.exe` exists, it and `<root>\choco.exe` (the binary the `bin` shim launches) are trusted only when `Get-AuthenticodeSignature` reports `Valid` and the signer certificate's simple name is `Chocolatey Software, Inc`; otherwise it refuses with `choco.exe at <path> is not signed by Chocolatey Software: remove <root>, then re-run`. When `bin\choco.exe` is absent, `bootstrap.ps1` downloads a pinned `chocolatey.<version>.nupkg`, compares its SHA256 with a constant in the script, stops printing both hashes and running nothing on a mismatch, and otherwise saves it as `chocolatey.zip`, extracts it, and runs its `tools\chocolateyInstall.ps1` under a local `$ErrorActionPreference = 'Continue'` with that script's output sent to the host, never into a return value. It then copies the nupkg to `<root>\lib\chocolatey\chocolatey.nupkg`, reloads the process PATH from the machine and user environment, and stops with `Chocolatey install failed` when `<root>\bin\choco.exe` is absent or the tree or either signature fails the checks above. Later `choco` calls use that full path under a local `Continue` with no stderr redirection, checked by exit code. No code downloads and executes `install.ps1` or the Boxstarter bootstrapper. — PR 2 security review cycle 2 (operator chose to harden, 2026-11-30): Chocolatey 2.7.5's `Initialize-Chocolatey` creates the root with ProgramData's inherited Users create rights and locks it only afterwards, so a racing non-admin could own `helpers\` and replace the module the installer imports elevated; pre-creating the root locked closes that window, and checking every item covers `helpers\`, `extensions\`, `lib\` and `<root>\choco.exe`, which elevated `choco` runs (branch code review: `bin\choco.exe` is a shimgen redirector). Bug-scan cycle 2: `Test-Path` is false for a dangling link, so the root's attributes are now read without following it.
- R11 -> The Chocolatey root is the fixed `%ProgramData%\chocolatey`, never `$env:ChocolateyInstall`. When no item exists at the root path (a dangling link counts as an item: its attributes are read without following it), `bootstrap.ps1` first creates the root itself with a protected access list: owner `S-1-5-32-544`; Allow FullControl to `S-1-5-32-544` and `S-1-5-18`; Allow ReadAndExecute to `S-1-5-32-545`; all container- and object-inherit; inheritance from `%ProgramData%` removed. Chocolatey's installer then finds the folder present and its own `Ensure-Permissions` rewrites the same list, so the folder is never writable by Users. Whether the folder was just created or already existed, `bootstrap.ps1` then checks the whole tree: the root and every file and folder under it, except the contents of `<root>\logs` (log data, never executed). An item that is a reparse point refuses with `Chocolatey folder <root> holds a link at <path>: remove <root>, then re-run`. An item whose access rules (inherited ones included) give an Allow entry carrying a write right (write or append data, write attributes or extended attributes, delete, delete child, change permissions, take ownership, generic write or generic all) to an identity other than `S-1-5-32-544` or `S-1-5-18` refuses with `Chocolatey folder <root> is writable by <sid> at <path>: remove <root>, then re-run`; entries that only apply to children (inherit-only) are not counted. When reading an item's attributes, access rules or children fails (for example a path over 260 characters on Windows PowerShell 5.1), it refuses with `Chocolatey folder <root> could not be checked at <path>: <error>; remove <root>, then re-run` instead of ending with an unhandled error. An item owned by an identity other than `S-1-5-32-544` or `S-1-5-18` refuses with `Chocolatey folder <root> holds <path> owned by <sid>, not Administrators or SYSTEM: remove <root>, then re-run`. When `bin\choco.exe` exists, it and `<root>\choco.exe` (the binary the `bin` shim launches) are trusted only when `Get-AuthenticodeSignature` reports `Valid` and the signer certificate's simple name is `Chocolatey Software, Inc` or `Chocolatey Software, Inc.` (both spellings Chocolatey's own `Remove-ShimWithAuthenticodeSignature` accepts for its current signer); otherwise it refuses with `choco.exe at <path> is not signed by Chocolatey Software: remove <root>, then re-run`. When `bin\choco.exe` is absent, `bootstrap.ps1` downloads a pinned `chocolatey.<version>.nupkg`, compares its SHA256 with a constant in the script, stops printing both hashes and running nothing on a mismatch, and otherwise saves it as `chocolatey.zip`, extracts it, and runs its `tools\chocolateyInstall.ps1` under a local `$ErrorActionPreference = 'Continue'` with that script's output sent to the host, never into a return value. It then copies the nupkg to `<root>\lib\chocolatey\chocolatey.nupkg`, reloads the process PATH from the machine and user environment, and stops with `Chocolatey install failed` when `<root>\bin\choco.exe` is absent or the tree or either signature fails the checks above. Later `choco` calls use that full path under a local `Continue` with no stderr redirection, checked by exit code. No code downloads and executes `install.ps1` or the Boxstarter bootstrapper. — PR 2 branch code review round 3 (2026-11-30): genuine Chocolatey releases have been signed `Chocolatey Software, Inc.` as well as `Chocolatey Software, Inc`, so an older genuine install would have been refused with a remedy that deletes every installed package; and an unreadable deep path ended the run with a raw exception rather than a refusal. Otherwise unchanged from the previous R11 line (pre-created locked root, whole-tree check, both `choco.exe` signatures).
- finding R27 (2026-11-30, P2, reviewer both): NOT-BUILT — I looked for a per-OS coverage figure or a floor check covering the new path; the diff only appends ./bootstrap.ps1 to CodeCoverage.Path, and the only figure is a Linux 97.18% self-report inside the spec text, with no Windows figure and no visible threshold change.
- R27 -> Every script on `CodeCoverage.Path` in `powershell/run-tests.ps1` (from PR 2, `bootstrap.ps1` included) is held to the existing 90% coverage floor that `run-tests.ps1` enforces, unlowered, in each OS's CI job (`powershell` on Linux, `powershell-windows` on Windows); the per-OS figure for each PR is that PR's CI result, recorded under V1. — Spec alignment raised R27 as NOT-BUILT on every run (P1, P2 twice) because it states a measured outcome no diff can show; the requirement now names the mechanism that enforces it, and the measurement stays in V1. Local preview at 51163a58: `make -C powershell test` rc 0, 440 passed, 0 failed, 9 skipped, coverage 94.84% on Linux.
- R10 -> `powershell/bootstrap.ps1` sets `$ErrorActionPreference = 'Stop'` and TLS 1.2; refuses without elevation; refuses, printing `winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements` and the `git.exe clone https://github.com/brujack/dotfiles.git` command, unless it runs from `%USERPROFILE%\git-repos\personal\dotfiles\powershell`, the parent holds `.git` and `$env:ProgramFiles\Git\cmd\git.exe` exists; copies the tracked `.ssh/config` to `%USERPROFILE%\.ssh\config` only when that file is absent; appends a pinned GitHub ed25519 host-key line to `%USERPROFILE%\.ssh\known_hosts` as ASCII with a leading newline only when that exact line is absent; refuses with `Git's ssh not found at <path>` when Git's bundled `$env:ProgramFiles\Git\usr\bin\ssh.exe` is absent; creates the per-machine `github_rsa` and `fleet_rsa` keys as `2026-12-16-windows-per-machine-ssh-keys-design.md` specifies; prints ssh's stderr and refuses with `GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run` when `git ls-remote git@github.com:brujack/ai-config HEAD`, run through git's full path with `GIT_SSH_COMMAND` set to that `ssh.exe`'s full path, double-quoted with forward slashes, followed by `-o BatchMode=yes`, under a local `$ErrorActionPreference = 'Continue'`, exits non-zero; its body is `Invoke-Bootstrap`, called only when `$MyInvocation.InvocationName -ne '.'`, with seams for elevation, paths, git, the download and `choco`. — per-machine keys replace the shared GitHub key on Windows (`2026-12-16-windows-per-machine-ssh-keys-design.md`, operator 2026-12-16).
- R26 -> `powershell/README.md` documents the fresh-box order: `winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements` (or the machine-wide Git installer without winget), the HTTPS clone with git's full path, then `powershell -ExecutionPolicy Bypass -File <path>\bootstrap.ps1`, registering the printed `github_rsa.pub` at https://github.com/settings/ssh/new and re-running it, and how to refresh the Chocolatey nupkg pin (`Get-FileHash -Algorithm SHA256`). — per-machine keys replace the shared GitHub key on Windows (`2026-12-16-windows-per-machine-ssh-keys-design.md`, operator 2026-12-16).
- V4 -> In Windows Sandbox (a fresh Windows PowerShell 5.1 box, no git or winget), the operator installs Git from its installer, clones dotfiles over HTTPS to `%USERPROFILE%\git-repos\personal\dotfiles`, runs `bootstrap.ps1`, registers the printed `github_rsa.pub` on GitHub, and re-runs `bootstrap.ps1`; it reaches `setup_windows.ps1`, every step prints a result, and the Explorer-options step succeeds on the first run. — per-machine keys replace the shared GitHub key on Windows (`2026-12-16-windows-per-machine-ssh-keys-design.md`, operator 2026-12-16).

## Spec alignment (2026-11-30, P1)

- spec: docs/superpowers/specs/2026-11-29-powershell-worldclass-design.md
- anchor: 4c2dd7ae07e27c5bfd3c7f4e78c9b0bad8fa7a78
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R27
- out of scope: R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R23, R24, R25, R26, R28

### Findings

| ID  | Reviewer | Verdict | Reason | Amendment |
| --- | -------- | ------- | ------ | --------- |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded

## Spec alignment (2026-11-30, P2)

- spec: docs/superpowers/specs/2026-11-29-powershell-worldclass-design.md
- anchor: 4c2dd7ae07e27c5bfd3c7f4e78c9b0bad8fa7a78
- in scope: R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R23, R24, R25, R26, R27, R28, R29, R30
- out of scope: R1, R2, R3, R4, R5, R6, R7, R8, R9

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R27 | both | NOT-BUILT | I looked for a per-OS coverage figure or a floor check covering the new path; the diff only appends ./bootstrap.ps1 to CodeCoverage.Path, and the only figure is a Linux 97.18% self-report inside the spec text, with no Windows figure and no visible threshold change. | - R27 -> Every script on `CodeCoverage.Path` in `powershell/run-tests.ps1` (from PR 2, `bootstrap.ps1` included) is held to the existing 90% coverage floor that `run-tests.ps1` enforces, unlowered, in each OS's CI job (`powershell` on Linux, `powershell-windows` on Windows); the per-OS figure for each PR is that PR's CI result, recorded under V1. — Spec alignment raised R27 as NOT-BUILT on every run (P1, P2 twice) because it states a measured outcome no diff can show; the requirement now names the mechanism that enforces it, and the measurement stays in V1. Local preview at 51163a58: `make -C powershell test` rc 0, 440 passed, 0 failed, 9 skipped, coverage 94.84% on Linux. |

### Reviewed

- R27 reviewed: R27 is a measured outcome, not a code change, so no diff can show it; the floor check is the existing 90% gate in `powershell/run-tests.ps1`, unchanged by this PR, and `make -C powershell test` at 67798964 reported coverage 97.18% (417 passed, 0 failed) on Linux; the Windows figure is V1's first CI run.

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
