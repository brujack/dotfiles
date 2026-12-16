# Native-Windows per-machine ssh keys Implementation Plan

spec: docs/superpowers/specs/2026-12-16-windows-per-machine-ssh-keys-design.md

> **Status: DONE** — merged as dotfiles#553 (272b0213), 2026-12-16.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `setup_windows.ps1 -setup` and `bootstrap.ps1` create, verify and register cruncher-win's own `github_rsa` and `fleet_rsa`, so native Windows clones ai-config over SSH with a per-machine key.

**Architecture:** `setup_windows.ps1` gains small pure helpers (machine name, native-free key-file parse, WSL install line), an `Invoke-SshKeygen` wrapper (Standard passing) and a per-purpose function, orchestrated by a new `Initialize-SshUserKey` step before `Install-AiConfig`. `bootstrap.ps1` (Windows PowerShell 5.1) carries its own copy of the per-purpose rules with a `$script:BootstrapRunKeygen` seam that forces `Legacy` passing. Real-binary tests tagged `RealKeygen` prove both argument forms on the `windows-2025` CI runner.

**Tech Stack:** PowerShell 7 and Windows PowerShell 5.1, Pester (pinned in `powershell_module_pins.psd1`), PSScriptAnalyzer, GitHub Actions.

## Global Constraints

- Machine name: `$env:COMPUTERNAME` lower-cased + `-win` (`cruncher-win`).
- Keys: `%USERPROFILE%\.ssh\github_rsa`, `fleet_rsa`; RSA 4096; no passphrase; comment `bruce@<name> <purpose> <YYYY-MM-DD>`.
- Keygen: `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe` by absolute path. Empty argument: `'""'` inside a `Legacy` scriptblock in bootstrap; `''` under `Standard` in setup_windows.
- Never write under `keys\ssh`, never overwrite/rewrite/delete a key or `.pub`, never run a git command that changes the checkout or a remote (R4, R7, N1).
- Messages are exact strings from the spec's R items; copy them verbatim.
- No test touches the real profile, Program Files, `gh` or registry dir: seams only (R16). Real-binary tests only under `-Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')` and `-Tag RealKeygen`.
- PowerShell suite runs ~5 min on `claude`; per-task gates are scoped (Pester `-FullNameFilter` + `make -C powershell lint`); the orchestrator runs `make -C powershell test` and `make test` after Task 4.

## Verification Planning

- Session-level: `make -C powershell test` (Pester + PSScriptAnalyzer + 90% coverage floor) and `make test` exit 0; CI `powershell-windows` green with the `RealKeygen` tests reported passed under pwsh and under 5.1 (Task 4's assertions).
- Edge cases exercised by Pester: key present/absent; `.pub` present without key; registry file present (match, foreign key); encrypted key (`aes256-ctr`); PEM/non-openssh key; derivation failure; `gh` absent, list failing, key already listed, add failing; one purpose failing while the other passes; ACL owner/allow SID offender; `known_hosts_fleet` equal vs different.
- Operator, on cruncher after merge: V1, V2, V3 of the spec; results go in the PR body.

---

### Task 1: setup_windows.ps1 key helpers and per-purpose rules

```yaml-task
id: 1
description: Add machine-name, key-file parse, WSL install-line and Invoke-SshKeygen helpers plus the per-purpose rule function, with Pester tests including a tagged real-binary test
role: executor
model: sonnet
tdd: required
requirements: [R2, R3, R4, R5, R6, R7, R16, R21, R22]
acceptance:
  - cmd: 'cd powershell && pwsh -NoProfile -Command "$r = Invoke-Pester -Path tests/setup_windows.Tests.ps1 -FullNameFilter ''*SshUserKey*'',''*SshKeygen*'',''*SshKeyFile*'' -PassThru -Output None; if ($r.FailedCount -gt 0 -or $r.PassedCount -eq 0) { exit 1 }"'
    exit_code: 0
  - cmd: make -C powershell lint
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: []
```

**Files:** `powershell/setup_windows.ps1` (new functions near the OpenSSH helpers), `powershell/tests/setup_windows.Tests.ps1` (new Describes; add `Invoke-SshKeygen` and `Invoke-Gh` throwing defaults to the fail-closed mock block at the top, filtered where the comment there requires).

**Functions (exact names):**

- `Get-SshUserKeyName` → the computer name lower-cased plus `-win`, reading `$script:ComputerNameOverride` when set, else `$env:COMPUTERNAME` (the seam `Test-IsCruncher` already uses).
- `Get-SshKeyFileCipher -Path` → returns the cipher-name string; throws `<key> is not an openssh-key-v1 key` when the `-----BEGIN OPENSSH PRIVATE KEY-----` armour or the `openssh-key-v1\0` magic is missing. Parse: join lines between armour, `[Convert]::FromBase64String`, check magic, read big-endian uint32 length, then that many bytes as ASCII. No native call.
- `Get-SshKeygenPath` → `$script:SshKeygenPathOverride` else `Join-Path $env:ProgramFiles 'Git\usr\bin\ssh-keygen.exe'`.
- `Invoke-SshKeygen -ArgumentList` → same shape as `Invoke-OpenSshTool` (sets `$PSNativeCommandArgumentPassing = 'Standard'`, `$PSNativeCommandUseErrorActionPreference = $false`, returns `{Output, ExitCode}`), calling `Get-SshKeygenPath`.
- `Get-SshUserKeyInstallLine -Purpose -Name` → `install -m 644 "$(wslpath -u '<$env:USERPROFILE>')/.ssh/<purpose>_rsa.pub" keys/ssh/<name>.<purpose>.pub` (profile via `Get-DotfilesHome`).
- `Invoke-SshUserKeyPurpose -Purpose -Name -SshDir -Registry` → returns `[pscustomobject]@{ Purpose; Ok; Generated; Error; PubLine }`; implements spec rules 1-4 in order: R4 `.pub`-without-key refusal; R5 registry-without-key refusal (exact message, GitHub sentence only for `github`); generate (R3, `-N ''`) when both absent; R21 format/cipher check on every existing or new key; R6 `-y -P ''` derivation vs `.pub` first two fields; R22 registry comparison; on success when the registry file is absent, prints the `.pub` line and `Get-SshUserKeyInstallLine` (R7). Never writes under `$Registry`.

**Tests (TDD, one behaviour at a time):** each refusal message exact; generation argv exactly `-q -t rsa -b 4096 -N '' -f <key> -C 'bruce@cruncher-win <purpose> <date>'` (assert via the `Invoke-SshKeygen` mock's bound `ArgumentList`); existing key is never regenerated; encrypted fixture (header + base64 body with cipher `aes256-ctr`) fails; PEM fixture fails as not openssh; `-y` mismatch and missing `.pub` fail with the rewrite message; foreign registry key fails with R5's text (R22's Pester case); nothing is written under the registry dir (snapshot `Get-ChildItem` before/after). Build fixtures with a helper that writes the openssh-key-v1 bytes, not real keys. One real-binary test: `Describe 'Invoke-SshKeygen real binary' -Tag RealKeygen`, `-Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')`, generates into `TestDrive` with `-N ''` and asserts `Get-SshKeyFileCipher` is `none`.

**Interfaces:** Produces `Invoke-SshUserKeyPurpose`, `Get-SshUserKeyName`, `Get-SshKeyFileCipher`, `Invoke-SshKeygen` for Task 2.

- [ ] Write each failing test, run it red, implement, run green, then the acceptance gates.
- [ ] Commit (message via `caveman:caveman-commit`).

### Task 2: Initialize-SshUserKey step, GitHub registration, ACL check, Install-AiConfig message

```yaml-task
id: 2
description: Add the Initialize-SshUserKey setup step (config and known_hosts_fleet copy, both purposes with per-purpose try/catch, gh registration, ACL check, one throw) and the new Install-AiConfig clone message
role: executor
model: sonnet
tdd: required
requirements: [R1, R10, R11, R12, R13, R14, R15, R20, R23]
acceptance:
  - cmd: 'cd powershell && pwsh -NoProfile -Command "$r = Invoke-Pester -Path tests/setup_windows.Tests.ps1 -FullNameFilter ''*Initialize-SshUserKey*'',''*Install-AiConfig*'',''*Invoke-DotfilesSetup*'',''*Get-OpenSshAclSummary*'',''*SshUserKey*'' -PassThru -Output None; if ($r.FailedCount -gt 0 -or $r.PassedCount -eq 0) { exit 1 }"'
    exit_code: 0
  - cmd: make -C powershell lint
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [1]
```

**Function:** `Initialize-SshUserKey` in this order:

1. Create `<home>\.ssh` when absent; copy tracked `.ssh/config` (from `Get-DotfilesRepoPath`) only when `<home>\.ssh\config` is absent (R10, N4).
2. Copy tracked `.ssh/known_hosts_fleet` when the destination is absent or its bytes differ (`[IO.File]::ReadAllBytes` compare); leave it untouched when equal (R11).
3. For `github` then `fleet`: `try { Invoke-SshUserKeyPurpose } catch { record failure }` (R20).
4. GitHub registration only when `github` passed and `github_rsa.pub` exists (R13, R23): `Invoke-Gh ssh-key list`; on success compare base64 bodies of rows whose 5th tab field is `authentication`; `Invoke-Gh ssh-key add <pub> --title "<name> <YYYY-MM-DD>"` only when absent; a failed add is a failure. When `gh` does not resolve or list fails: print the two R14 lines only when this run generated `github_rsa`; never a failure.
5. ACL check for each passing, existing key (R12, R23): extend `Get-OpenSshAclSummary` with `AllowSid` (SIDs of `Allow` rules); fail unless `Owner` and every `AllowSid` is the current user's SID, `S-1-5-18` or `S-1-5-32-544`, naming file, SIDs and the repair commands of amended R12 (`/setowner` when the owner offends, `/inheritance:r /grant:r "<user>:F"`, `/remove:g *<sid>` per offending allow SID).
6. Throw once listing every failure.

`Invoke-Gh` is a thin wrapper (`& gh @args`, returns `{Output, ExitCode}`, `$null` result when `gh` does not resolve). Wire `Invoke-Step -Name 'Initialize-SshUserKey'` between `Set-GitConfigLink` and `Install-AiConfig` (R1). `Install-AiConfig` clone failure: `git clone failed with exit code <n>: register %USERPROFILE%\.ssh\github_rsa.pub on GitHub (see Initialize-SshUserKey), then re-run` (R15); update the three existing tests at the `Install-AiConfig` Describe that assert the old text.

**Tests:** step order in `Invoke-DotfilesSetup` (R1); config not overwritten; known_hosts_fleet equal vs different; one purpose failing still runs the other and registration, then one throw naming both; gh branches (absent, list fails with and without generation, already listed, add fails); ACL owner offender, allow offender, deny rule ignored; ACL and gh skipped for a failed purpose.

- [ ] TDD each behaviour; gates; commit.

### Task 3: bootstrap.ps1 per-machine keys

```yaml-task
id: 3
description: Port the per-purpose key rules into bootstrap.ps1 (Windows PowerShell 5.1) with a Legacy-passing $script:BootstrapRunKeygen seam, the registration message and the new ls-remote refusal, plus Pester tests and a tagged real-binary test
role: executor
model: sonnet
tdd: required
requirements: [R2, R3, R4, R5, R6, R7, R8, R9, R19, R21, R22]
acceptance:
  - cmd: 'cd powershell && pwsh -NoProfile -Command "$r = Invoke-Pester -Path tests/bootstrap.Tests.ps1 -PassThru -Output None; if ($r.FailedCount -gt 0) { exit 1 }"'
    exit_code: 0
  - cmd: 'cd powershell && pwsh -NoProfile -Command "$r = Invoke-Pester -Path tests/bootstrap.Tests.ps1 -FullNameFilter ''*SshKey*'' -PassThru -Output None; if ($r.FailedCount -gt 0 -or $r.PassedCount -eq 0) { exit 1 }"'
    exit_code: 0
  - cmd: make -C powershell lint
    exit_code: 0
max_retries: 3
files_touched: [powershell/bootstrap.ps1, powershell/tests/bootstrap.Tests.ps1]
depends_on: []
```

bootstrap is standalone (no dot-source of setup_windows.ps1), so it carries its own copies: `Get-BootstrapSshKeyName`, `Get-BootstrapSshKeyCipher` (same parse as Task 1, 5.1-safe: no `?.`, no ternary, no `-AsByteStream`), `Invoke-BootstrapSshKeyPurpose`. Seam `$script:BootstrapRunKeygen = { param($KeygenExe, $KeygenArgs) $PSNativeCommandArgumentPassing = 'Legacy'; ... }` returning `{Output, ExitCode}` like `$script:BootstrapRunGit` (R19); callers pass `'""'` for `-N`/`-P` (R3, R6). In `Invoke-Bootstrap`, after the pinned host-key line and before the `ls-remote` check: run both purposes (each in try/catch); print `Register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run bootstrap.ps1` when `github_rsa` was generated in this run (R8); on any purpose failure, print each and return 1 before `ls-remote` (R20 bootstrap half). Change the refusal to `GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run` (R9) and update the existing test asserting the old text. Keep `$script:realRunKeygen` beside the other `$script:real*` captures in the test `BeforeAll`, and point `$script:BootstrapRunKeygen` at a recording stub in `BeforeEach`.

**Tests:** argv contains `'""'` (as passed to the seam) for `-N`, `-P`; R4/R5/R21/R22 refusals; R8 message only on generation; return 1 before `ls-remote` when a purpose fails (assert the git stub was not called); new R9 text. Real-binary: `It ... -Tag RealKeygen -Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')` calls `$script:realRunKeygen` with `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe` into `TestDrive` and asserts the file exists and its cipher is `none` (R18's test).

- [ ] TDD; gates; commit.

### Task 4: CI proves the RealKeygen tests ran on Windows

```yaml-task
id: 4
description: Make both powershell-windows steps fail unless the RealKeygen tests are reported as passed, not skipped
role: executor
model: sonnet
tdd: not-applicable
requirements: [R18]
acceptance:
  - cmd: make test
    exit_code: 0
  - cmd: 'command grep -c "RealKeygen" .github/workflows/ci.yml'
    exit_code: 0
max_retries: 2
files_touched: [.github/workflows/ci.yml]
depends_on: [1, 3]
```

`tdd: not-applicable`: a CI workflow change whose proof is the CI run itself (the orchestrator watches it). In `powershell-windows`: (a) the 5.1 step adds, after its existing checks, `$rk = Invoke-Pester -Path tests/bootstrap.Tests.ps1 -Tag RealKeygen -PassThru -Output None; if ($rk.PassedCount -lt 1 -or $rk.SkippedCount -gt 0) { throw 'RealKeygen test did not pass under Windows PowerShell 5.1' }`; (b) a new pwsh step after "Run tests with coverage gate" runs `Invoke-Pester -Path tests/bootstrap.Tests.ps1,tests/setup_windows.Tests.ps1 -Tag RealKeygen -PassThru` and throws unless `PassedCount -ge 2` and `SkippedCount -eq 0`. Keep `timeout-minutes: 10`; no new actions. Run `make test` (bats asserts on ci.yml shape, e.g. `tests/scripts/ci_runner_pins.bats`).

- [ ] Edit; gates; commit.

### Task 5: README fresh-box order

```yaml-task
id: 5
description: Update powershell/README.md's fresh-box order for per-machine keys (docs-only, no behaviour change)
role: executor
model: haiku
tdd: not-applicable
requirements: [R17]
acceptance:
  - cmd: '! command grep -q ".ssh.github\b" powershell/README.md'
    exit_code: 0
  - cmd: 'command grep -q "github_rsa.pub" powershell/README.md'
    exit_code: 0
max_retries: 2
files_touched: [powershell/README.md]
depends_on: [3]
```

Replace the "copy the GitHub key to `%USERPROFILE%\.ssh\github`" step with R17's text: run `bootstrap.ps1`; register the printed `github_rsa.pub` at https://github.com/settings/ssh/new; re-run `bootstrap.ps1`; separately run the printed `install -m 644 …` lines from the root of the WSL dotfiles checkout, commit there, then `git pull` the Windows checkout (the instruction repeats each run until it does).

- [ ] Edit; gates; commit.

## Orchestrator steps after Task 5

- [ ] `make -C powershell test` and `make test`, both exit 0, both `< /dev/null`.
- [ ] Phase 3 (`finishing-a-development-branch`); open the PR; watch CI, including the `powershell-windows` RealKeygen assertions.
- [ ] After merge: operator runs V1-V3 on cruncher; record in the PR body.

## Non-goal check

Reviewer (fresh, opus) over the plan and the spec's N list, 2026-12-16: N2, N3, N4, N5 CLEAR.

- N1: UNCLEAR. Quote: Task 1 "generates into `TestDrive` with `-N ''`"; Task 3 "calls `$script:realRunKeygen` … into `TestDrive`". Resolution: spec amendment `N1 -> … throwaway keys a test generates in Pester's TestDrive are outside this non-goal` (the per-machine keys stay confined to `%USERPROFILE%\.ssh`). Plan unchanged.
