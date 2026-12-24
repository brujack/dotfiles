# Rex apt keyring dependency Implementation Plan

spec: docs/superpowers/specs/2026-12-22-rex-apt-keyring-dependency-design.md

> **Status: DONE** — merged in dotfiles#565 (b0c69e46), 2026-12-22.

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let apt install `rex-archive-keyring` from Superlogical's repo so `rex` 1.1.0 can upgrade, and nothing else from that repo.

**Architecture:** `_install_ubuntu_rex` writes a fourth stanza into `/etc/apt/preferences.d/rex`, `Package: rex-archive-keyring` at 500, before the general `Package: *` -1. The keyring path, `rex.sources` and `_build_pinned_keyring` are unchanged. Comments that describe the pin and the key are brought in line.

**Tech Stack:** bash, bats, apt preferences.

## Global Constraints

- N1. No Superlogical package other than `rex` and `rex-archive-keyring` becomes installable.
- N2. dotfiles never restarts `rex.service`.
- N3. The keyring path, `rex.sources` and `_build_pinned_keyring`'s behaviour are unchanged.
- Worktree: `/home/bruce/git-repos/personal/dotfiles-wt-rexkr`, branch `fix/rex-apt-keyring-pin`, from `origin/master`.

## Verification

- Session level: `make test` exits 0 in the worktree (run once by the orchestrator after Task 1; the suite exceeds the 600 s Bash cap, so Task 1's own gates are scoped).
- Falsifiability, measured while writing this plan: the pin test at `tests/setup_env/linux_ubuntu.bats:7516` is the only test that pins the pin's bytes, and the pin `printf` at `lib/linux_ubuntu.sh:2259` is the only production writer (`git grep 'Pin-Priority: 1001'`). Against master, the updated test fails on `cmp` (rc 1).
- After merge (V1, V2): `PATH="/home/linuxbrew/.linuxbrew/bin:${PATH}" ./setup_env.sh -t developer` on claude and on workstation; then `apt-cache policy rex` shows `Installed: 1.1.0~alpha.3579` or later, `dpkg -s rex-archive-keyring` reports `install ok installed`, and `sudo apt-get update --error-on=any` exits 0. The operator restarts `rex.service` if and when they choose.

---

### Task 1: Four-stanza pin, its test and the comments

```yaml-task
id: 1
description: Add the rex-archive-keyring 500 stanza to the Rex pin, update its byte-for-byte test and the comments describing the pin and key
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3]
acceptance:
  - cmd: 'bats tests/setup_env/linux_ubuntu.bats -f "rex: the pin file"'
    exit_code: 0
    stdout_match: 'ok 1 rex: the pin file holds'
  - cmd: 'bats tests/setup_env/linux_ubuntu.bats -f "^rex: "'
    exit_code: 0
  - cmd: make lint
    exit_code: 0
  - cmd: 'grep -c "Package: rex-archive-keyring" lib/linux_ubuntu.sh'
    exit_code: 0
    stdout_match: '^[1-9]'
  - cmd: 'grep -q "rex-archive-keyring" lib/constants.sh'
    exit_code: 0
max_retries: 3
files_touched:
  - lib/linux_ubuntu.sh
  - lib/constants.sh
  - tests/setup_env/linux_ubuntu.bats
depends_on: []
```

**IMPORTANT: All work must happen in `/home/bruce/git-repos/personal/dotfiles-wt-rexkr/`. Do not cd anywhere else.**

**Files:** `tests/setup_env/linux_ubuntu.bats` (test at line 7516), `lib/linux_ubuntu.sh` (`_install_ubuntu_rex`: header comment 2190-2193, inline comment 2254-2258, `printf` at 2259), `lib/constants.sh` (`REX_GPG_FPR` comment 232-237).

- [ ] **RED.** In `tests/setup_env/linux_ubuntu.bats`, rename the test at 7516 to `rex: the pin file holds the priority stanza, the release block, the rex-archive-keyring stanza and the origin-wide -1 stanza in order, byte for byte` and change its expected `printf` to exactly:

  ```bash
  printf 'Package: rex\nPin: origin pkgs.superlogical.com\nPin-Priority: 1001\n\nPackage: rex\nPin: release *\nPin-Priority: -1\n\nPackage: rex-archive-keyring\nPin: origin pkgs.superlogical.com\nPin-Priority: 500\n\nPackage: *\nPin: origin pkgs.superlogical.com\nPin-Priority: -1\n' > "${BATS_TEST_TMPDIR}/pin.expect"
  ```

  Run `bats tests/setup_env/linux_ubuntu.bats -f "rex: the pin file"`; expect `not ok` from `cmp`.

- [ ] **GREEN.** In `lib/linux_ubuntu.sh:2259`, insert `Package: rex-archive-keyring\nPin: origin pkgs.superlogical.com\nPin-Priority: 500\n\n` between the `Pin-Priority: -1\n\n` of the release stanza and `Package: *`. Re-run; expect `ok`.
- [ ] **Comments (R3).**
  - Header (2190-2193): say the pin holds Superlogical's origin at 1001 for rex, every other `rex` at -1, `rex-archive-keyring` from Superlogical's origin at 500 (rex 1.1.0 depends on it), then every other Superlogical package at -1; keep the note that the two `Package: rex` stanzas' order is load-bearing.
  - Inline (2254-2258): add that `Package: rex-archive-keyring` is specific-form, so it beats the general `Package: *` for that one package only.
  - `lib/constants.sh` `REX_GPG_FPR` comment: replace "so a re-signed or extended signing subkey is picked up by re-running -t developer" with wording that the `rex-archive-keyring` package may replace the key apt uses between `-t developer` runs, and the fingerprint is checked at each `-t developer` run, when dotfiles rebuilds the keyring.
- [ ] Run every acceptance command; `make lint` must exit 0.
- [ ] Commit (`caveman:caveman-commit`), e.g. `fix(rex): allow rex-archive-keyring through the apt pin`.

**Interfaces:** Consumes nothing. Produces the pin file text above; no new function or variable.

## Non-goal check

Fresh reviewer, 2026-12-22, against N1-N3 from `spec_contract.py`:

- N1 CLEAR: the plan adds only `Package: rex-archive-keyring` at 500; `Package: *` stays at -1.
- N2 CLEAR: no step restarts `rex.service`; Verification leaves it to the operator.
- N3 CLEAR: only the pin `printf`, comments and the test change; `rex.sources`, the keyring path and `_build_pinned_keyring` are untouched.

No plan revision or amendment needed.
