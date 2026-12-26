# Limit the Memory of tmux Sessions Implementation Plan

> **Status: DONE** — merged 2026-12-25 as dotfiles#594 (`da8d9e48`) and live on `claude` since 22:13 that day. Open: V3 on 2027-01-01, and `workstation` at its next `setup_user` (Backlog).

spec: docs/superpowers/specs/2026-12-25-session-memory-limit-design.md

> **For agentic workers:** REQUIRED SUB-SKILL: use the local `subagent-driven-development` skill.

**Goal:** a runaway command ends alone, and neither the kernel's aftermath nor `systemd-oomd` ends a whole session.

**Architecture:** `install_repo_sessions` links one user drop-in for tmux's scopes and writes one file in `/etc` that undoes Ubuntu's setting for `systemd-oomd`. Doctor reads systemd's effective values. Nothing restarts.

**Tech Stack:** bash, systemd 259, bats.

## Global Constraints

- **Seven live sessions and a proof audit run on `claude`.** No task runs `systemctl` or `sudo` against the real machine, and no test does. Only the orchestrator's live steps do, after the operator's yes.
- Every bats run: `nice -n 15 systemd-run --user --scope -q --collect -p MemoryMax=8G -p MemorySwapMax=0 bats --jobs 8 <files> </dev/null`.
- Values, exactly: `OOMPolicy=continue`, `MemoryMax=25%`, `MemorySwapMax=8G` (8589934592 bytes), `ManagedOOMMemoryPressure=auto`.
- Paths, exactly: `~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf`, `/etc/systemd/system/user@.service.d/50-no-pressure-kill.conf`, `/usr/lib/systemd/system/user@.service.d/10-oomd-user-service-defaults.conf`.
- `CLAUDE.md` is near its size limit and is not changed.
- A seam variable must never choose what runs as root: it is honoured only while `BATS_TEST_TMPDIR` is set, as `_loginctl` in `_repo_sessions_install_linux`.

## Session verification

`make lint` and `make test` rc 0 on the final commit; then V1, V2, V5 on `claude` by the live steps below; V3 after a week.

---

### Task 1: Install and check the limit

```yaml-task
id: 1
description: Link the scope limit, write the systemd-oomd file, and check both in doctor
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R4, R5]
acceptance:
  - cmd: nice -n 15 bats --jobs 8 tests/setup_env/repo_sessions.bats
    exit_code: 0
  - cmd: nice -n 15 make lint
    exit_code: 0
max_retries: 3
files_touched:
  - config/systemd/tmux-spawn-memory.conf
  - config/systemd/user-no-pressure-kill.conf
  - lib/repo_sessions.sh
  - tests/setup_env/repo_sessions.bats
depends_on: []
```

**Interfaces (Produces), all in `lib/repo_sessions.sh`:**

- `_repo_sessions_limit_scopes <repo root>`: links `config/systemd/tmux-spawn-memory.conf` with `_repo_sessions_link`. The unit directory is the seam `_SYSTEMD_USER_DIR`, as for the unit.
- `_repo_sessions_stop_oomd <repo root>`: R3. The content is `config/systemd/user-no-pressure-kill.conf`. Seams `_OOMD_DROPIN` and `_OOMD_STOCK` (the packaged file) count only under bats.
- `_doctor_repo_sessions_memory_arm`: R4. Reads and updates `_systemctl` and `_issues` through dynamic scope, as `_doctor_repo_sessions_rex_arm` does. `MemTotal` comes from `${_PROC_ROOT:-/proc}/meminfo`.

**Order in `_repo_sessions_install_linux`:** link the unit, link the limit, one user `daemon-reload` for both, then `_repo_sessions_stop_oomd`, then the existing `is-enabled` return. A failed step warns and returns 1, as the others do.

**R3 in steps:** no packaged file: print `systemd-oomd: skipped (no packaged setting for user@.service)`, return 0. Content differs: `sudo mkdir -p`, `sudo tee`, read back and compare. Reload with `sudo systemctl daemon-reload` when it wrote, or when `systemctl show user@<uid>.service -P ManagedOOMMemoryPressure` is not `auto`. After the reload the value must be `auto`, or it warns and returns 1.

**R4 in steps:** list with `systemctl --user list-units --type=scope --state=running --plain --no-legend 'tmux-spawn-*.scope'`; for each, `show -p MemoryMax -p MemorySwapMax -p OOMPolicy`, parsed by name, because systemd prints them in its own order. A scope that is gone by the time of `show` is skipped: its `ActiveState` is not `active`. `systemd-oomd` counts as active by `systemctl is-active systemd-oomd`.

**Tests, one behaviour at a time, red first.** At least:

- the two config files: exactly the settings of R1 and R3, no others;
- install: both links or files made; the unit already enabled; a second run changes nothing and does not reload the system manager; each failing step warns and returns 1; no packaged file; content right but value `kill`: reloads; value still `kill` after the reload: fails; order: the user reload comes after the link;
- the seams are ignored when `BATS_TEST_TMPDIR` is empty, with recorders for `sudo` and `systemctl` first on `PATH`;
- doctor: all right; `infinity`; a wrong number; an empty value; wrong swap; wrong policy; two scopes of which one is wrong names only that one; no scope with a session; no scope and no session; a vanished scope; `systemd-oomd` active with `kill`, with `auto`, inactive; a Rex host with no scope is silent about scopes;
- a number 0.5% off passes and 2% off warns.

### Task 2: Documents

```yaml-task
id: 2
description: Record the decision and tell the reader about the limit
role: executor
model: sonnet
tdd: not-applicable
requirements: [R6, R7]
acceptance:
  - cmd: nice -n 15 make lint
    exit_code: 0
  - cmd: "command grep -q 'systemd-run --user --scope' README.md"
    exit_code: 0
  - cmd: "command grep -qE '0068|0069|0070' docs/adr/README.md"
    exit_code: 0
max_retries: 2
files_touched:
  - README.md
  - docs/adr/0068-session-memory-limit.md
  - docs/adr/README.md
  - docs/superpowers/README.md
depends_on: [1]
```

`tdd: not-applicable`: prose only.

1. `README.md`, section on repo sessions: the limit, that files in `/tmp` count, the command for a bigger job in the words of the spec's Design 4, that `systemd-oomd` no longer watches users, and what doctor reports. Under 20 lines.
2. The ADR: Context (the four incidents), Decision, Consequences (all of "What stays possible"), Related. The next free number; 0068 if it is still free.
3. Backlog row of R7. One row more: `_install_ubuntu_tmp_inodes` skips its reload when the file is already right, so a failed reload is never repaired (external review, round 3, F3.1).

## Orchestrator steps

1. After each task: read the diff, run its gates again, one spec reviewer and one quality reviewer, commit.
2. At the end: the whole suite, Phase 3 gates. Ask the operator before the push. The pull request opens as a draft; ask again before it is ready.
3. **Live on `claude`, only after the merge and the operator's yes,** in this order, each result read before the next step:
   1. Record: process ids of all Claude processes, the tmux server and the audit; `anon` and `shmem` of each session scope (stop above 50 GiB); `oomctl`'s list (must hold `user@995.service`).
   2. V4: the approved rule goes to ai-config's `core.md` on master.
   3. `./setup_env.sh -t setup_user` changes more than this. So call only `install_repo_sessions` through the repository's own loader, with a dry run first if the loader has one. `sudo` asks the operator for a password if it needs one: then the operator runs the command.
   4. V1: compare with step 1. V5: `oomctl` lists no `user@` unit.
   5. V2, then doctor.
   6. On any difference in the process ids: remove both files, reload both managers, tell the operator.
4. `workstation` gets the same when its session next runs `setup_user`; tell the ansible session. V3 on 2027-01-01.

## Non-goal check

2026-12-25, one fresh reviewer, `nongoal-check.md`: N1, N2, N3 and N4 CLEAR.

## Live results on `claude`, 2026-12-25

- **V1.** Before: seven Claude processes, one tmux server, one audit scope and three audit services; the largest session held 3.6 GiB of `anon` and `shmem`. After both reloads the list of process ids was identical. All seven `tmux-spawn-*.scope` units show `MemoryMax=66391019520`, `MemorySwapMax=8589934592` and `OOMPolicy=continue`, and the kernel has the same number.
- **V5.** `oomctl` listed `user@995.service` before the install. After it, with no restart of `systemd-oomd`, it listed no `user@` unit, and both users show `auto`.
- **V2.** In ai-config's session, lowered to 12169 MiB, 2 GiB above its use: a program that allocated without end was ended with 137 at 11.7 GB. `oom_kill` went from 0 to 1, Claude and all others kept their process ids, and the limit is back at 25%. The rule's command printed `oom_memcg=/user.slice/user-1000.slice/user@1000.service/app.slice/tmux-spawn-6bacd18e-82ae-43a2-97df-742a0b55a1b1.scope`. Doctor passes.
- **V4.** The rule is in ai-config's `core.md` since `6d9c6fe8`, before the reload.
