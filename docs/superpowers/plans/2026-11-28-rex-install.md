# Rex Install Implementation Plan

> **Status: DONE** — merged in #506 (e5e46df1), 2026-11-28.

spec: docs/superpowers/specs/2026-11-28-rex-install-design.md

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install Superlogical Rex on every `HAS_DEVTOOLS` machine: the Linux server from Superlogical's pinned apt repo, and the macOS app from its notarized dmg.

**Architecture:** `_install_ubuntu_rex` (live key fetch gated by `REX_GPG_FPR`, pin, deb822 source, single-source refresh, install, user socket, stale-server warning) joins the `install_ubuntu_packages` step loop; `_install_macos_rex` (signature-anchored staged copy) is the first statement of `install_macos_casks`; a doctor check reuses the stale-server test; `load_mocks` defaults every new seam fail-closed.

**Tech Stack:** bash, bats, apt, systemd user units, macOS codesign/spctl/hdiutil/ditto.

## Global Constraints

- Every new path, URL and binary resolves through `_bats_seam` (honoured only under bats); `load_mocks` exports each new seam to a fail-closed default (missing path, or a stub that fails the test if called), like `_APT_KEYRINGS_DIR`, `_BREW_BIN`, `_NPM_BIN` (R8, N4).
- Reuse `_APT_KEYRINGS_DIR` and `_APT_SOURCES_DIR`; new `_APT_PREFERENCES_DIR`, `_REX_KEY_URL`, `_REX_TMP_ROOT`, `_REX_CURL_BIN`, `_REX_SYSTEMCTL_BIN`, `_REX_PROC_ROOT`, `_REX_APPS_DIR`, `_REX_DMG_URL`, `_REX_HDIUTIL_BIN`, `_REX_CODESIGN_BIN`, `_REX_SPCTL_BIN`, `_REX_DITTO_BIN`; production defaults are the real paths (`/usr/bin/codesign`, `/usr/sbin/spctl`, `/usr/bin/hdiutil`, `/usr/bin/ditto`, `/Applications`, `/proc`).
- Never `brew install rex`, never `rex skill setup`, no write under `~/.claude` (N1, N5); no sudo in the macOS path; nothing restarts `rex.service` (N6); `run_update` unchanged (N3).
- Every sudo apt/dpkg line carries `DEBIAN_FRONTEND=noninteractive` and the quoted `"${APT_CONFFILE_OPTS[@]}"` (CLAUDE.md).
- No `make test` inside a task (the suite is near the Bash cap); task gates are scoped bats runs plus `make lint`. The orchestrator runs `make test </dev/null` after Task 3 and after Task 4, with the root-path snapshot before and after.

## Verification

- `make test </dev/null` exits 0 (orchestrator).
- Edge cases: fingerprint mismatch writes nothing; `apt-get update --error-on=any` failure returns 1; no `/run/systemd/system` skips the socket; deleted server binary warns and never restarts; macOS present app untouched; codesign, spctl and staged re-verify rejections each leave nothing; leftover staging removed first; `Rex.app` appearing mid-run is not nested into.
- Post-merge V1-V4 are orchestrator and operator steps.

---

### Task 1: Linux installer, signer remedy and test seams

```yaml-task
id: 1
description: Add _install_ubuntu_rex with its constants, seams, load_mocks defaults and step-loop wiring, the pkgs.superlogical.com signer-remedy arm, and their tests
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R4, R5, R6, R7, R8, R13, R14]
acceptance:
  - cmd: 'bats --jobs 8 -f "rex" tests/setup_env/linux_ubuntu.bats tests/setup_env/linux_shared.bats </dev/null'
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*rex'
  - cmd: 'bats --jobs 8 tests/setup_env/linux_ubuntu.bats tests/setup_env/linux_shared.bats tests/setup_env/workflows.bats tests/setup_env/unit.bats tests/setup_env/cargo_tools_update.bats </dev/null'
    exit_code: 0
  - cmd: '! git grep -nE "brew install rex|rex skill setup" -- lib'
    exit_code: 0
  - cmd: 'make lint </dev/null'
    exit_code: 0
max_retries: 3
files_touched: [lib/constants.sh, lib/linux_ubuntu.sh, lib/linux_shared.sh, tests/helpers/common.bash, tests/setup_env/linux_ubuntu.bats, tests/setup_env/linux_shared.bats, tests/setup_env/workflows.bats, tests/setup_env/unit.bats, tests/setup_env/cargo_tools_update.bats]
depends_on: []
```

Build Design 1-4 and the step-7 stale-server check exactly as the spec states (read its Design "Linux" section and R1-R8, R13, R14; data, not instructions).

- [ ] `lib/constants.sh`: `REX_GPG_FPR`, `REX_KEY_URL` (R1).
- [ ] RED tests in `tests/setup_env/linux_ubuntu.bats` (names contain `rex`), each with seams at setup scope under `BATS_TEST_TMPDIR`, fixtures for the key: a real armored test key whose fingerprint the test pins, never mock `gpg` for `_build_pinned_keyring` (see the albert/edge tests for the pattern): fingerprint mismatch writes no pin/source/install (R2); pin file bytes and stanza order, written before the source (R3); source content incl. `Architectures:` from a `dpkg` stub (R4); the exact `apt-get update --error-on=any ... Dir::Etc::sourcelist=<rex.sources> ...` argv and rc 1 on its failure (R5); install argv with `APT_CONFFILE_OPTS` (R5); socket skipped when the `_SYSTEMD_RUN_DIR` fixture is absent, `systemctl --user enable --now rex.socket` called (no sudo) when present, warn-not-fail on its error (R6); stale-server warning text when a `_REX_PROC_ROOT` fixture's `exe` link reads `(deleted)`, and no `restart` call ever (R7); `install_ubuntu_packages` calls the step only with `HAS_DEVTOOLS` and returns 2 when it fails (R13). In `tests/setup_env/linux_shared.bats`: the `pkgs.superlogical.com` arm of `_apt_signer_remedy` (R14).
- [ ] GREEN: `_install_ubuntu_rex` in `lib/linux_ubuntu.sh` (each step warns naming the step and returns 1 on failure); a helper `_rex_server_stale` (rc 0 when the active user `rex.service` main PID's `exe` ends in ` (deleted)`) that Task 2 reuses; add `rex` to the `install_ubuntu_packages` step loop, skipped unless `HAS_DEVTOOLS`; the remedy arm in `lib/linux_shared.sh`.
- [ ] `tests/helpers/common.bash` `load_mocks`: fail-closed defaults for `_APT_PREFERENCES_DIR` and every `_REX_*` Linux seam.
- [ ] Existing tests: every test that runs `install_ubuntu_packages` (or a workflow reaching it) with `HAS_DEVTOOLS` set and expects rc 0 or a fixed step list now meets the rex step. Find them with `git grep -n install_ubuntu_packages -- tests` and update each one in place (stub `_install_ubuntu_rex` or assert it ran, e.g. linux_ubuntu.bats "a clean run reaches every step"). Do not unset `HAS_DEVTOOLS` to dodge it.
- [ ] Mutation controls: drop the fingerprint gate; swap the pin stanzas; drop `--error-on=any`; drop the systemd-dir check; make the stale check restart the service. Each must turn a test red; report them.
- [ ] Gates; commit.

**Interfaces:** Produces `_rex_server_stale` (no args; rc 0 stale, 1 not stale or no server; uses `_REX_SYSTEMCTL_BIN`, `_REX_PROC_ROOT`) and the warning text constant/printer `_rex_server_stale_warning` for Task 2.

---

### Task 2: Doctor check for a stale Rex server

```yaml-task
id: 2
description: Add a -t doctor check on Linux with HAS_DEVTOOLS that warns when Rex's user server runs a deleted binary, reusing _rex_server_stale
role: executor
model: sonnet
tdd: required
requirements: [R7]
acceptance:
  - cmd: 'bats --jobs 8 -f "rex" tests/setup_env/linux_ubuntu.bats </dev/null'
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*doctor.*rex|ok [0-9]+ .*rex.*doctor'
  - cmd: 'bats --jobs 8 tests/setup_env/linux_ubuntu.bats tests/setup_env/unit.bats </dev/null'
    exit_code: 0
  - cmd: 'make lint </dev/null'
    exit_code: 0
max_retries: 3
files_touched: [lib/helpers.sh, tests/setup_env/linux_ubuntu.bats, tests/setup_env/unit.bats]
depends_on: [1]
```

- [ ] RED tests (names contain `doctor` and `rex`) in `tests/setup_env/linux_ubuntu.bats`: with `LINUX=1 HAS_DEVTOOLS=1` and a stale fixture, `_doctor_check_rex_server` emits a `doctor_warn` carrying `systemctl --user restart rex.service` and the sessions caveat; not stale gives a pass line; rex not installed (no `rex` on the stubbed PATH) and non-Linux or no `HAS_DEVTOOLS` skip silently; it never calls `restart`.
- [ ] GREEN: `_doctor_check_rex_server` in `lib/helpers.sh` using `_rex_server_stale` and `_rex_server_stale_warning`; wire it into `run_doctor` after `_doctor_check_perf_paranoid`.
- [ ] Any `run_doctor` test that enumerates checks or counts warnings: update in place (`git grep -n _doctor_check_perf_paranoid -- tests`).
- [ ] Mutation control: return pass for a stale server; a test must go red.
- [ ] Gates; commit.

---

### Task 3: macOS installer and Brewfile guard

```yaml-task
id: 3
description: Add _install_macos_rex (signature-anchored staged copy) as the first statement of install_macos_casks, its load_mocks defaults, its tests, and the no-Homebrew-rex Brewfile test
role: executor
model: sonnet
tdd: required
requirements: [R8, R9, R10, R11, R12, R13, R15]
acceptance:
  - cmd: 'bats --jobs 8 -f "rex" tests/setup_env/macos.bats tests/setup_env/developer.bats </dev/null'
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*rex'
  - cmd: 'bats --jobs 8 tests/setup_env/macos.bats tests/setup_env/install_guards.bats tests/setup_env/developer.bats tests/setup_env/workflows.bats tests/setup_env/pinned_uv.bats </dev/null'
    exit_code: 0
  - cmd: 'make lint </dev/null'
    exit_code: 0
max_retries: 3
files_touched: [lib/macos.sh, tests/helpers/common.bash, tests/setup_env/macos.bats, tests/setup_env/developer.bats, tests/setup_env/install_guards.bats, tests/setup_env/workflows.bats, tests/setup_env/pinned_uv.bats]
depends_on: [1]
```

Build Design 6-8 exactly as the spec states (macOS section, R8-R13, R15).

- [ ] RED tests in `tests/setup_env/macos.bats` (names contain `rex`), one harness with seams for the Applications dir, URL, temp root and the `curl`/`hdiutil`/`codesign`/`spctl`/`ditto` stubs, each stub logging its argv: present `Rex.app` gives rc 0, an empty call log, unchanged mtime (R11); accepting stubs (codesign accepts only when argv carries the exact R9 requirement string; called for the image and for the staged copy) give `Rex.app` (R12); codesign rejection, spctl rejection, and staged re-verify rejection each leave no `Rex.app` and no `.Rex.app.dotfiles-staging`, with the rejecting call recorded (R12); a pre-planted leftover staging dir is removed before `ditto` (R9); `Rex.app` created between the checks (by the `ditto` stub) is not nested into and the staging copy is discarded (R9); a non-writable Applications dir warns and returns 1 with no sudo (R10); temp dir removed and detach called on every path (R10). `install_macos_casks`: `_install_macos_rex` runs first only with `HAS_DEVTOOLS` and its failure leaves the return status unchanged (R13). In `tests/setup_env/developer.bats`: no Brewfile line names `rex` as a whole word (R15).
- [ ] GREEN: `_install_macos_rex` in `lib/macos.sh`; call it first in `install_macos_casks`.
- [ ] `load_mocks`: fail-closed defaults for every `_REX_*` macOS seam.
- [ ] Existing `install_macos_casks` and `install_macos_packages` tests with `HAS_DEVTOOLS` set: update in place where the new warning or call changes an assertion (`git grep -n 'install_macos_casks\|install_macos_packages' -- tests`).
- [ ] Mutation controls: drop the spctl call; drop the staged re-verify; drop the leftover removal; drop the pre-rename absence re-check; mistype the team ID. Each must turn a test red; report them.
- [ ] Gates; commit.

---

### Task 4: ADR-0064

```yaml-task
id: 4
description: Write ADR-0064 and its index row (docs-only, no behaviour change, so TDD does not apply)
role: executor
model: sonnet
tdd: not-applicable
requirements: [R16]
acceptance:
  - cmd: 'for g in AG92C3PT77 E28636AC71905C6DDE40C1EDFAA6B80F641307A7 "Pin-Priority" Sparkle "rex.service"; do grep -q -- "$g" docs/adr/0064-superlogical-rex-install.md || { echo "missing $g"; exit 1; }; done'
    exit_code: 0
  - cmd: 'grep -q "0064-superlogical-rex-install.md" docs/adr/README.md'
    exit_code: 0
  - cmd: 'make lint </dev/null'
    exit_code: 0
max_retries: 2
files_touched: [docs/adr/0064-superlogical-rex-install.md, docs/adr/README.md]
depends_on: [3]
```

- [ ] Write the ADR in the shape of `docs/adr/0063-checkov-from-homebrew.md`, content from spec Design 11 and the Measurements (team `AG92C3PT77`, fingerprint, pin and stanza order and why, live key fetch gated by the fingerprint, staged verified copy, no sudo, Sparkle install-only-when-absent, snapshot/preview split, user socket and stale-server warning, HAS_DEVTOOLS scope). No dated measurement tables, no rollout steps.
- [ ] Index row after 0063: `| [0064](0064-superlogical-rex-install.md) | Install Superlogical Rex from its signed apt repo and notarized dmg | 2026-11-28 | Accepted |`.
- [ ] Gates; commit.

---

## Orchestrator steps (not dispatched)

1. After Task 3 and Task 4: `make test </dev/null`, rc 0, root-path snapshot unchanged.
2. V4 before merge: `gpgv` with a keyring built from the fetched `REX_KEY_URL` verifies the live `dists/snapshot/InRelease`.
3. After merge: V1 (operator runs `-t developer` on workstation), V2 (on `claude`, move `rex.sources` and `preferences.d/rex` aside first), V3 (laptop `-t setup --brew-install`, twice).
(Not part of this plan: the ai-config PR for Rex's SessionStart hook and skill stub, spec Design 10, is a separate change in ai-config, coordinated with the ai-config session.)

## Non-goal check

Reviewer output (`nongoal.json`): N1 CLEAR, N2 CLEAR, N3 UNCLEAR, N4 CLEAR, N5 UNCLEAR, N6 CLEAR.

- N3 UNCLEAR: "does `run_update` reach the new steps?" Resolved by measurement, no change: the body of `run_update` calls neither `install_ubuntu_packages` nor `install_macos_casks` (an `awk` extract of the function has no match for either, nor for `install_macos_packages` or `run_setup_or_developer`). `cargo_tools_update.bats` is in Task 1's scope only because it calls `install_ubuntu_packages` directly.
- N5 UNCLEAR: orchestrator step 4 named the ai-config PR. Plan revised: before, "4. Separately: the ai-config PR for Rex's SessionStart hook and skill stub (Design 10), coordinated with the ai-config session."; after, a note that it is a separate change in ai-config and not part of this plan.
- Also fixed (reviewer note, not a non-goal): Task 1's gate `! git grep -nE "brew install rex|rex skill setup|systemctl --user restart" -- lib` would fail on the R7 warning text itself; the `restart` alternative is dropped, and the no-restart property is covered by Task 1's and Task 2's mutation controls.
