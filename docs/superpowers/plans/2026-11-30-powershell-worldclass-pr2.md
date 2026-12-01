# PowerShell World-Class Pass, PR 2 Implementation Plan

spec: docs/superpowers/specs/2026-11-29-powershell-worldclass-design.md
scope: P2

> **Status: DONE** — merged as dotfiles#514 (b2943255), 2026-12-01. Phase 3 widened the Chocolatey trust work over four security cycles (R11 amended four times: locked pre-created root, whole-tree owner/write/link check, both choco.exe signatures, refusal on unreadable items) and moved the setup marker to HKLM (R19). First real Windows run: 444 passed, coverage 97.06%; Windows PowerShell 5.1 bootstrap tests 89 passed; the trust check accepted the runner's real Chocolatey tree (about 38,334 items in 61 s under 5.1).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The behaviour changes the operator chose: a Windows PowerShell 5.1 `bootstrap.ps1`, a step runner that collects failures, machine settings with drift reporting, checked Chocolatey exit codes, reboot collection, a linked `.gitconfig`, module and npm failures that surface, and a quiet profile.

**Architecture:** `setup_windows.ps1` stays pwsh-only. `Invoke-Main` validates the edition, elevation and switches, then runs each step through `Invoke-Step` and returns an exit code to the guard line. `bootstrap.ps1` is a separate 5.1 script that installs Chocolatey from a SHA256-pinned nupkg, installs pinned `powershell-core`, and hands off. A third lint pass checks 5.1 compatibility; CI runs the bootstrap tests under real Windows PowerShell 5.1.

**Tech Stack:** pwsh 7.7, Windows PowerShell 5.1 (CI only), Pester 6.2.0, PSScriptAnalyzer 1.25.0.

## Global Constraints

- N1 no `.psm1` split; N2 no PSResourceGet, no module pruning, no change to how `Install-PinnedModule` scans installed modules; N3 firewall policy unchanged (all three profiles off on first setup and with `-Enforce`).
- N5: no test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry, execution-policy, `wsl`, `git`, `ssh`, `npm`, `Install-Module`, `Update-Module`, `Set-PSRepository` or `shutdown.exe` command, and none writes outside TestDrive, except R25's `powershell -File setup_windows.ps1 -setup`, which exits at the edition check.
- N6 / R27: 90% floor kept on each OS; `bootstrap.ps1` joins the coverage path (R24).
- N7: Chocolatey comes only from the pinned nupkg: version `2.7.5`, URL `https://community.chocolatey.org/api/v2/package/chocolatey/2.7.5`, SHA256 `f86f99a18d236c2f99e6f67a20be7adc65c6c7756bf6cf3b43759e7ec0aa5839` (downloaded 2026-11-30, 5719618 bytes, its SHA512 matches the feed's `PackageHash`; published 2026-10-28, older than the 14-day cooldown).
- GitHub ed25519 host-key line pinned in `bootstrap.ps1`: `github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl` (from `https://api.github.com/meta`, 2026-11-30).
- Every message string in the spec's R items is copied byte for byte.
- Aggregate gate: `make -C powershell test` (about 100 s on `claude`, under the 600 s Bash cap). Task 11 also runs root `make test` (about 180 s) because `tests/scripts/ci_runner_pins.bats` reads `ci.yml`.
- Work only in the implementation worktree named in the dispatch.
- Lessons from PR 1 that bind here: measure analyzer findings with an explicit `-Settings` (a `PSScriptAnalyzerSettings.psd1` beside the file is applied silently otherwise); a function a Pester test calls must not run `exit`; a preference variable does not reach script or CDXML module functions; a hard link reports a null `Target` on both OSes.

## Verification (session level)

- `make -C powershell test` exit 0 at or above 90% on Linux; CI `powershell` and `powershell-windows` green, including the 5.1 steps (V1).
- Operator, after merge: V2 (cruncher `-setup` twice with a firewall change between), V3 (`-update` timing), V4 (Windows Sandbox fresh box), V5 (pwsh install source and `UseMU`/`EnableMU`). V6 is done (spec Amendments, R12).

---

### Task 1: Invoke-Main, Invoke-Step and the switch rules

```yaml-task
id: 1
description: Make Invoke-Main check edition, elevation and switches, run steps through Invoke-Step, print the failure summary from finally, and return an exit code to the guard line
role: executor
model: sonnet
tdd: required
requirements: [R13, R14, R30, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'command grep -c "exit (Invoke-Main @PSBoundParameters)" powershell/setup_windows.ps1'
    exit_code: 0
    stdout_match: '^1$'
  - cmd: '! command grep -nE "^\s*\$ErrorActionPreference\s*=\s*.Stop." powershell/setup_windows.ps1'
    exit_code: 1
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: []
```

The third gate expects exactly one hit (inside `Invoke-Step`), so `!` yields exit 1; on the base it finds none and yields 0, failing the gate. **Files:** script `param` gains `[switch]$Enforce, [switch]$Reboot`. `Invoke-Main` takes `Setup, Update, Enforce, Reboot` plus seams `[string]$Edition = $PSVersionTable.PSEdition`, `[bool]$IsElevated = (Test-IsElevated)` and keeps `[bool]$OnWindows = [bool]$IsWindows`. Order: Desktop edition → print R13's 5.1 message, return 1; not elevated (Windows only) → `setup_windows.ps1 must run as Administrator`, return 1; switch rules (exactly one of setup/update, Enforce only with setup, Reboot only with update) → `usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]`, return 1; off Windows return 0; else run setup or update. `Invoke-Step -Name <string> -Action <scriptblock>` sets `$ErrorActionPreference = 'Stop'` locally, runs the block, on a terminating error prints `failed: <name>: <message>` and adds the name to `$script:FailedSteps`. `Invoke-DotfilesSetup`/`Invoke-DotfilesUpdate` wrap each existing call in `Invoke-Step` with today's order (later tasks reorder). `finally` prints `reboot required` when `$script:RebootRequired`, and `<n> step(s) failed: <names>` when any failed. Guard line: `if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-Main @PSBoundParameters) }`. **Tests first:** each refusal (message + return 1) via the seams; each switch combination; a step whose module function (define a tiny `New-Module` function writing `Write-Error`, called with `-ErrorAction Stop`) fails is recorded and later steps still run; the summary line and return 1; return 0 when clean. Every test that reaches the setup or update branch mocks `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` (or each step function inside them) before calling `Invoke-Main`, because the default `-OnWindows` is `$true` on the Windows CI leg and an unmocked call would run real choco, firewall, registry and wsl steps (N5). **R30 tests** (child pwsh, HOME/USERPROFILE/APPDATA on TestDrive): `pwsh -NoProfile -File setup_windows.ps1 -Enforce` prints the usage line, exit 1 (the guard runs Invoke-Main and maps switches by name); `pwsh -NoProfile -Command ". '<path>' -Enforce; exit 0"` prints nothing, exit 0 (dot-sourcing runs nothing). Both stop before any step on every OS.

### Task 2: Machine settings, drift and restarts

```yaml-task
id: 2
description: Apply or drift-report firewall, RDP and features behind a ProgramData marker, collect reboots, enable features with -NoRestart, and keep Windows Update from restarting unless -Reboot
role: executor
model: sonnet
tdd: required
requirements: [R15, R19, R20, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'command grep -c "drift: rdp disabled" powershell/setup_windows.ps1'
    exit_code: 0
    stdout_match: '^[1-9]'
  - cmd: '! command grep -n "shutdown.exe /t 0 /r" powershell/setup_windows.ps1 | command grep -v "Reboot"'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [1]
```

**Files:** `Set-MachineSetting` (replaces `Set-WindowsOption`'s firewall/RDP lines and `Enable-RequiredWindowsOptionalFeature`): reads each setting with `-ErrorAction Stop` (`Get-NetFirewallProfile`, the RDP registry value, `Get-WindowsOptionalFeature`); a read failure fails the step; a feature that returns nothing prints `note: <feature> not available on this edition`. `Enabled`/`EnablePending` count as enabled; `Disabled`/`DisablePending`/`DisabledWithPayloadRemoved` as not. Marker path `Get-MarkerPath` (seam `$script:MarkerPathOverride`, default `Join-Path $env:ProgramData 'dotfiles\setup-applied'`). No marker or `-Enforce`: apply (`Set-NetFirewallProfile ... -ErrorAction Stop`, `Set-ItemProperty ... -ErrorAction Stop`, `Enable-WindowsOptionalFeature -Online -FeatureName <f> -NoRestart -ErrorAction Stop`, `RestartNeeded` sets `$script:RebootRequired`); else print the R19 drift lines then `run setup_windows.ps1 -setup -Enforce to apply`, change nothing, do not fail. The setup step list puts machine settings first and writes the marker (UTC date) only when that step recorded no failure. `Set-WindowsExplorerOptions` stays in its own step for now (Task 4 replaces it). `Install-WSL`: when it runs `wsl --install`, set `$script:RebootRequired`. `Install-WindowsUpdate -Reboot:<bool>`: a needed restart calls `shutdown.exe /t 0 /r` only with `-Reboot`, else sets `$script:RebootRequired`. **Tests first:** apply vs drift (all four drift lines, nothing changed), Enforce applies with marker present, marker written only on a clean settings step, each feature state, missing feature note, read failure fails the step, `-NoRestart` passed, reboot collected from each source, `-Reboot` the only path to `shutdown.exe`. Marker always under TestDrive via the seam.

### Task 3: Chocolatey packages

```yaml-task
id: 3
description: Require Chocolatey 2, list once, install missing packages with checked exit codes and 1641 handling, pin powershell-core, check choco upgrade all, fail closed on missing package data, and drop the Boxstarter bootstrapper
role: executor
model: sonnet
tdd: required
requirements: [R13, R15, R17, R18, R28, R29, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -nE "BoxstarterBootstrapperSha256|Get-Boxstarter|--local-only" powershell/setup_windows.ps1'
    exit_code: 0
  - cmd: '! command grep -nwE "boxstarter|powershell-core" powershell/choco_packages.psd1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/choco_packages.psd1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [2]
```

**Files:** remove the Boxstarter bootstrapper branch and its pin; with `choco.exe` absent the step fails with `Chocolatey not found; run bootstrap.ps1`. Remove `boxstarter` from `choco_packages.psd1` (keep `git`, R28; `powershell-core` is not listed). `Get-ChocoPackageList` reads with `-ErrorAction Stop` so a missing or unreadable file fails the step with `choco_packages.psd1 not found at <path>` (R29). `Install-ChocolateyPackage`: `choco --version` major < 2 → R17 message; one `choco list --limit-output`, parse `name|version`, case-insensitive; if `powershell-core` is installed run `choco pin add -n powershell-core` first (non-zero fails the step); for each missing package `choco install <p> -y`: 0/3010 `Installed <p>` (3010 sets reboot), 1641 `Installed <p>; restart in progress`, set `$script:RestartInProgress`, stop the loop; else `Failed to install <p>: exit <code>`; fail the step after the loop if any failed. `Invoke-Main` ends the run after a step when `$script:RestartInProgress` (no later step), printing `reboot required: restart in progress`. `Invoke-DotfilesUpdate`'s choco step: same pin, `choco upgrade all -y` with the same codes; 1641 ends `-update`. **Tests first:** every exit code, version gate, single list call (`-Exactly -Times 1`), installed packages skipped, pin before installs, 1641 stops loop and run, upgrade codes, missing data file. Rewrite the old per-package `--local-only` tests.

### Task 4: Explorer options, execution policy, PATH reload

```yaml-task
id: 4
description: Replace Set-WindowsExplorerOptions with four direct HKCU writes, guard Set-ExecutionPolicy, and reload PATH from machine and user after the package step
role: executor
model: sonnet
tdd: required
requirements: [R15, R16, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -n "Set-WindowsExplorerOptions" powershell/setup_windows.ps1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [3]
```

**Files:** `Set-ExplorerOption` with seam `$script:RegistryRootOverride` (default `HKCU:\Software\Microsoft\Windows\CurrentVersion`): `Explorer\Advanced` `Hidden` 1, `HideFileExt` 0, `ShowSuperHidden` 1, `Explorer\CabinetState` `FullPath` 1, each `Set-ItemProperty -ErrorAction Stop` (create the key path with `New-Item -Force` if absent), then the R16 note. `Set-UserExecutionPolicy`: skip when `Get-ExecutionPolicy -Scope CurrentUser` is `Unrestricted`; catch an error whose `FullyQualifiedErrorId` starts with `ExecutionPolicyOverride` and print `note: execution policy overridden by a higher scope`. `Update-SessionPath`: `$env:Path` = machine + `;` + user Path (PSModulePath untouched). Setup order: machine settings + marker, packages, PATH reload, Explorer options, execution policy, WSL, directories, `.gitconfig`, ai-config, Claude, Cursor, profile, npm. Remove the global `Set-WindowsExplorerOptions` test stub. **Tests first:** the four registry writes, by mocking `Set-ItemProperty`/`New-Item` and asserting each exact `-Path`/`-Name`/`-Value` under the seam root; policy skip, set, override note; PATH reload result and PSModulePath unchanged; full setup order recorded by mocks.

### Task 5: .gitconfig link, ai-config dependency, npm

```yaml-task
id: 5
description: Link ~/.gitconfig through New-SafeLink, refuse Claude and Cursor links without ai-config, and make npm skip a pinned install and fail on a non-zero exit
role: executor
model: sonnet
tdd: required
requirements: [R15, R21, R23, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: '! command grep -nE "Copy-GitConfig|Remove-Item -LiteralPath \$GitConfigDest" powershell/setup_windows.ps1'
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [4]
```

**Files:** `Set-GitConfigLink` replaces `Copy-GitConfig`: source `Join-Path (Get-DotfilesRepoPath) '.gitconfig_windows'`; absent → throw `.gitconfig_windows not found at <path>`; else `New-SafeLink -Target <src> -Link (Join-Path (Get-DotfilesHome) '.gitconfig')`. `Set-ClaudeConfig`/`Set-CursorConfig` throw `ai-config missing at <path>` before touching anything when `Get-AiConfigPath` is not a directory. `Set-NpmGlobalPackages`: `npm ls -g --depth=0 --json firecrawl-cli` (or `npm ls -g firecrawl-cli@<ver>`) decides installed-at-pin and skips; `npm install -g` with `$LASTEXITCODE` non-zero throws. **Tests first:** link created (real symlink under TestDrive), regular file backed up once, missing source fails, nothing deletes `~/.gitconfig`; ai-config missing refuses both link steps with nothing created; npm skip, install, non-zero failure (npm shadowed by the existing throwing global function pattern).

### Task 6: Module install and update failures

```yaml-task
id: 6
description: Make Install-PinnedModule continue past a failed module and throw naming all failures, end both module scripts with explicit exit codes, and have Update-PowerShellModule fail its step on a non-zero exit
role: executor
model: sonnet
tdd: required
requirements: [R22, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'command grep -c "LASTEXITCODE = 0" powershell/setup_windows.ps1'
    exit_code: 0
    stdout_match: '^[1-9]'
max_retries: 3
files_touched: [install_powershell_modules.ps1, update_powershell_modules.ps1, powershell/setup_windows.ps1, powershell/tests/install_powershell_modules.Tests.ps1, powershell/tests/update_powershell_modules.Tests.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [5]
```

**Files:** `Install-Module @installArgs -ErrorAction Stop` inside try/catch, collect names, `throw "failed to install module(s): <names>"` at the end. The install script's guard and the update script wrap the call: `try { Install-PinnedModule; exit 0 } catch { Write-Error $_; exit 1 }` (the update script dot-sources the install script, whose guard is skipped). `Update-PowerShellModule`: `$global:LASTEXITCODE = 0`, run the script, non-zero → throw. N2: the per-module `Get-Module -ListAvailable` scan is unchanged. **Tests first:** one failing of three continues and names it; all ok exits 0; child-process exit codes for both scripts with mocked Install-Module (existing child pattern); stale `$LASTEXITCODE` 3010 before the call does not fail the step; non-zero from the script fails it.

### Task 7: Quiet profile

```yaml-task
id: 7
description: Add -ErrorAction SilentlyContinue to the profile's Get-Command calls and guard the PSFzf options and Tab handler on PSFzf being imported
role: executor
model: sonnet
tdd: required
requirements: [R23, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'command grep -c "Get-Command .*-ErrorAction SilentlyContinue" profile.ps1'
    exit_code: 0
    stdout_match: '^[1-9]'
max_retries: 3
files_touched: [profile.ps1, powershell/tests/profile.Tests.ps1]
depends_on: [2]
```

**Files:** `Initialize-ShellTool` uses `Get-Command $exe -ErrorAction SilentlyContinue`; `Set-PsFzfOption` (both calls) and the Tab `Set-PSReadLineKeyHandler` run only inside `if (Get-Module -Name PSFzf)`. **Tests first:** a missing tool prints only the `not installed` line and writes nothing to the error stream (`$Error.Count` unchanged); with PSFzf absent neither `Set-PsFzfOption` nor the Tab handler is called; with it present both are.

### Task 8: bootstrap.ps1 checks and SSH gate

```yaml-task
id: 8
description: Create bootstrap.ps1 with Invoke-Bootstrap behind a dot-source guard, the elevation and checkout refusals, the ssh config copy, the pinned GitHub host key and the git ls-remote SSH gate
role: executor
model: sonnet
tdd: required
requirements: [R10, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: test -f powershell/tests/bootstrap.Tests.ps1
    exit_code: 0
max_retries: 3
files_touched: [powershell/bootstrap.ps1, powershell/tests/bootstrap.Tests.ps1, powershell/run-tests.ps1, powershell/runner-common.ps1]
depends_on: [6]
```

**Files:** `bootstrap.ps1` written for 5.1 syntax (no `??`, ternary, `&&`, multi-segment `Join-Path`, `-AsUTC`). `Invoke-Bootstrap` returns an exit code; guard `if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-Bootstrap) }`. Seams as `$script:` overrides: elevation, `$env:USERPROFILE`-derived checkout and `.ssh` paths, git path, download, choco. In order (R10 strings verbatim): `$ErrorActionPreference = 'Stop'` and TLS 1.2 inside `Invoke-Bootstrap`; refuse without elevation; refuse unless `$PSScriptRoot` is `<USERPROFILE>\git-repos\personal\dotfiles\powershell`, the parent holds `.git` and `<ProgramFiles>\Git\cmd\git.exe` exists, printing the winget and clone commands; copy the tracked `.ssh/config` to `<USERPROFILE>\.ssh\config` only when absent; append the pinned host-key line (Global Constraints) to `known_hosts` as ASCII with a leading newline only when that exact line is absent; run `git ls-remote git@github.com:brujack/ai-config HEAD` with `GIT_SSH_COMMAND='ssh -o BatchMode=yes'` inside a local `Continue`, print its stderr and refuse with the R10 message on non-zero. Add `./bootstrap.ps1` to `$ProductionTargets` and the coverage path. **Tests first** (pwsh; Task 11 adds the 5.1 run): every refusal, config copied only when absent, host-key append idempotent and ASCII, the ls-remote argv and env, stderr printed on failure, dot-sourcing runs nothing.

### Task 9: bootstrap.ps1 Chocolatey, pwsh and hand-off

```yaml-task
id: 9
description: Install Chocolatey from the pinned nupkg as install.ps1 does, install and pin powershell-core with Microsoft Update enabled, reload PATH and hand off to setup_windows.ps1 by full path
role: executor
model: sonnet
tdd: required
requirements: [R11, R12, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'command grep -c "f86f99a18d236c2f99e6f67a20be7adc65c6c7756bf6cf3b43759e7ec0aa5839" powershell/bootstrap.ps1'
    exit_code: 0
    stdout_match: '^1$'
max_retries: 3
files_touched: [powershell/bootstrap.ps1, powershell/tests/bootstrap.Tests.ps1]
depends_on: [8]
```

**Files:** constants for the pinned version, URL and SHA256 (Global Constraints). When `$env:ChocolateyInstall\bin\choco.exe` (default `<ProgramData>\chocolatey`) is absent: `Invoke-WebRequest -UseBasicParsing -OutFile <tmp>\chocolatey.zip` under `$ProgressPreference = 'SilentlyContinue'`; `Get-FileHash -Algorithm SHA256` mismatch → stop printing both hashes, run nothing; `Expand-Archive` to a temp dir; run `tools\chocolateyInstall.ps1` under a local `Continue`; copy the zip to `<ChocolateyInstall>\lib\chocolatey\chocolatey.nupkg`; reload PATH; `choco.exe` absent → `Chocolatey install failed`. Then (R12 amended, verbatim): `choco install powershell-core -y --params "/USE_MU /ENABLE_MU"` by full path, no stderr redirection, local `Continue`, 0/3010 ok (3010 prints `reboot required`), 1641 stops with its message, else stop; `choco pin add -n powershell-core`, non-zero stops; reload PATH; refuse when `<ProgramFiles>\PowerShell\7\pwsh.exe` is absent; run it `-NoProfile -File (Join-Path $PSScriptRoot 'setup_windows.ps1') -setup` and return its exit code. **Tests first:** hash mismatch runs nothing; zip name; lib copy; choco-absent after install; every powershell-core exit code; exact choco argv including `--params "/USE_MU /ENABLE_MU"`; pin failure; missing pwsh; hand-off argv and returned code. Downloads and executables are seam stubs only.

### Task 10: 5.1 compatibility lint and the test glob

```yaml-task
id: 10
description: Add the Compat51 and Syntax51 lint pass with a canary that must yield one finding, and make the runner fail on an empty test glob
role: executor
model: sonnet
tdd: required
requirements: [R24, R27]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
  - cmd: 'cd powershell && pwsh -NoProfile -File ./run-lint.ps1'
    exit_code: 0
  - cmd: test -f powershell/tests/compat-canary.ps1
    exit_code: 0
max_retries: 3
files_touched: [powershell/runner-common.ps1, powershell/PSScriptAnalyzerSettings.Compat51.psd1, powershell/PSScriptAnalyzerSettings.Syntax51.psd1, powershell/tests/compat-canary.ps1, powershell/tests/runners.Tests.ps1]
depends_on: [9]
```

**Files:** `PSScriptAnalyzerSettings.Compat51.psd1` enables `PSUseCompatibleSyntax` (`TargetVersions = @('5.1')`), `PSUseCompatibleCommands` and `PSUseCompatibleTypes` (`TargetProfiles` = the 5.1 profile shipped with PSScriptAnalyzer 1.25.0, e.g. `win-48_x64_10.0.17763.0_5.1.17763.316_x64_4.0.30319.42000_framework`; confirm the exact name exists in the module's `compatibility_profiles`). `PSScriptAnalyzerSettings.Syntax51.psd1` enables only `PSUseCompatibleSyntax` for 5.1. `Invoke-Lint` third pass: Compat51 over `./bootstrap.ps1` (0 findings) and `./tests/compat-canary.ps1` (exactly 1 finding expected; any other count fails), Syntax51 over `./setup_windows.ps1` (0). The canary holds one 7-only construct (`$a = $null ?? 1`) and is not `*.Tests.ps1`. An empty `tests/*.Tests.ps1` glob fails with `lint input missing: ./tests/*.Tests.ps1`. **Tests first:** canary count wrong (0 or 2) fails; empty glob fails; the real tree passes. Measure every count with an explicit `-Settings`.

### Task 11: Windows PowerShell 5.1 CI steps

```yaml-task
id: 11
description: Add powershell-windows steps under shell powershell that run bootstrap.ps1's tests with the pinned Pester and assert setup_windows.ps1 refuses under 5.1
role: executor
model: sonnet
tdd: required
requirements: [R25, R27]
acceptance:
  - cmd: make test
    exit_code: 0
  - cmd: 'command grep -c "shell: powershell$" .github/workflows/ci.yml'
    exit_code: 0
    stdout_match: '^[2-9]'
max_retries: 3
files_touched: [.github/workflows/ci.yml, tests/scripts/ci_runner_pins.bats]
depends_on: [10]
```

**Files:** two steps in `powershell-windows` after the pwsh steps, `shell: powershell`, `working-directory: powershell`: (1) prepend `Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell\Modules'` to `$env:PSModulePath`, read the Pester pin with `Import-PowerShellDataFile ..\powershell_module_pins.psd1`, `Import-Module Pester -RequiredVersion <pin> -ErrorAction Stop`, `Invoke-Pester -Path tests/bootstrap.Tests.ps1 -PassThru`, fail when `FailedCount -gt 0` or `PassedCount -eq 0`, `exit 0` at the end; (2) `powershell -NoProfile -File .\setup_windows.ps1 -setup`, assert `$LASTEXITCODE -eq 1` and the output contains R25's message, `exit 0`. Bats: one test asserts both steps exist in the `powershell-windows` job with `shell: powershell`, parsing per job (existing `_job_count` helper). **Tests first:** the bats test red before the ci.yml edit. Root `make test` runs the bats.

### Task 12: powershell/README.md

```yaml-task
id: 12
description: Write powershell/README.md with the fresh-box order and the Chocolatey pin refresh recipe (docs-only, no behaviour)
role: executor
model: sonnet
tdd: not-applicable
requirements: [R26, R27]
acceptance:
  - cmd: 'command grep -c "winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements" powershell/README.md'
    exit_code: 0
    stdout_match: '^[1-9]'
  - cmd: 'command grep -c "Get-FileHash -Algorithm SHA256" powershell/README.md'
    exit_code: 0
    stdout_match: '^[1-9]'
max_retries: 2
files_touched: [powershell/README.md]
depends_on: [9]
```

**Content:** fresh-box order (winget command or the machine-wide Git installer; `& "$env:ProgramFiles\Git\cmd\git.exe" clone https://github.com/brujack/dotfiles.git "$env:USERPROFILE\git-repos\personal\dotfiles"`; passphrase-free key at `%USERPROFILE%\.ssh\github`; `powershell -ExecutionPolicy Bypass -File <path>\bootstrap.ps1`); re-runs (`-setup`, `-setup -Enforce`, `-update`, `-update -Reboot`, drift and reboot messages); refreshing the Chocolatey pin (download the new `chocolatey.<version>.nupkg`, `Get-FileHash -Algorithm SHA256`, update the three constants in `bootstrap.ps1`, check the release is at least 14 days old). Orchestrator runs `make -C powershell test` once after this task; it cannot change the suite.

## Non-goal check

Reviewer verdicts (fresh reviewer, 2026-11-30): N1, N2, N3, N4 (PR 1 only), N6, N7 CLEAR; N5 UNCLEAR; no CONFLICT.

- **N5 UNCLEAR.** Quote: "The plan says 'else run setup or update' ... never says Invoke-DotfilesSetup and Invoke-DotfilesUpdate are mocked. On the Windows CI leg the default OnWindows=$true would then run the real choco, firewall, registry and wsl steps." Resolution, plan revised. Task 1 before: "the summary line and return 1; return 0 when clean." After: "the summary line and return 1; return 0 when clean. Every test that reaches the setup or update branch mocks `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` (or each step function inside them) before calling `Invoke-Main`, because the default `-OnWindows` is `$true` on the Windows CI leg and an unmocked call would run real choco, firewall, registry and wsl steps (N5)."
