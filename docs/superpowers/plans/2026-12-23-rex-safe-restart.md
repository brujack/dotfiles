# Rex Safe Restart (`rex-restart`) Implementation Plan

> **Status: DONE** — merged as dotfiles#567 (fc3cb26b) 2026-12-23.

spec: docs/superpowers/specs/2026-12-22-rex-safe-restart-design.md

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** an operator-run `rex-restart` that confirms once at a terminal, then a detached worker waits until every Claude pane is idle, restarts `rex.service` exactly once, verifies each pane resumed, and reports to ntfy.

**Architecture:** logic lives in a new `lib/rex_restart.sh` (functions only, sourced by `setup_env.sh` like every lib and by `bin/rex-restart`); `bin/rex-restart` is a thin dispatcher calling `rex_restart_main "$@"`. The front end and the worker are the same script (`--worker`). `_rex_server_stale` and `_rex_server_stale_warning` move from `lib/linux_ubuntu.sh` into `lib/rex_restart.sh` so the tool reuses the tested check without sourcing `lib/helpers.sh`. keychain's agent moves into its own systemd scope (R27).

**Tech Stack:** bash, `jq`, `systemctl --user`, `systemd-run --user`, `flock`, `curl`, bats with PATH mocks and stubs.

## Global Constraints

- Every user-visible message is the exact string in the spec's R item that defines it; copy it verbatim from `python3 ~/.claude/scripts/spec_contract.py docs/superpowers/specs/2026-12-22-rex-safe-restart-design.md` (third column).
- Every `rex` call passes `--autostart=false` (R1).
- Seams: `_REX_BIN` (rex), `_REX_SYSTEMCTL_BIN` (systemctl), `_REX_PROC_ROOT` (`/proc`), `_CGROUP_ROOT` (`/sys/fs/cgroup`), `_REX_RESTART_SYSTEMD_RUN` (systemd-run), `_REX_RESTART_CURL` (curl), `_FLOCK_BIN` (flock), `_REX_RESTART_LOCK` (lock path), `_REX_RESTART_TTY` (`1` = treat stdin and stdout as a terminal). Every seam is honoured only when `BATS_TEST_TMPDIR` is non-empty (`_rr_seam`, same semantics as `_bats_seam`), so N5 holds.
- The lock is held on fd 8, never fd 9: `scripts/bash-tracer.sh` owns fd 9 as `BASH_XTRACEFD`. Every long-lived child runs with `8>&-`.
- No `set -e` at top level; functions `|| return 1`; `[[ ]]`, `${VAR}`, `printf`; sourcing guard `[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0` on the last line of `lib/rex_restart.sh`.
- Adding `tests/scripts/rex_restart.bats` needs the same change in `tests/bats-files.txt` (`git ls-files '*.bats' | LC_ALL=C sort > tests/bats-files.txt`).
- `make test` is about 104 s on `claude`, inside the 600 s tool cap: it is each task's aggregate gate. Each filtered `bats -f` gate pairs with a `stdout_match` on an `ok` line, because `bats -f` with no match prints `1..0` and exits 0.
- A task's new test names contain its gate's keyword (`keychain` and `scope`, `rex-restart`, `terminal`, `stray`, `detach`, `worker`, `verify`), so the `stdout_match` gate finds them; on the base tree the filter matches nothing and the `stdout_match` fails, which is what makes each gate falsifiable.
- Coverage floor 91% (CI); `lib/rex_restart.sh` is instrumented, `bin/rex-restart` is not, so logic belongs in the lib.
- `CLAUDE.md` is at 84990 of 85000 bytes: no task edits it. Seam descriptions go to ai-config `docs/knowledge/dotfiles-test-seams.md`, written by the orchestrator before Phase 3.

## Verification

- `make test` exits 0 with `tests/scripts/rex_restart.bats` green, coverage stays at or above 91% in CI.
- V4 (before merge, workstation): `rex-restart --dry-run` confirmed at the prompt, with one throwaway Claude pane running a background `sleep 60`, logs that pane busy, reaches `rex-restart: dry run: would restart rex.service now` only after it turns `done`, exits 0, and the result arrives on ntfy.
- V5, V6 after merge (spec).
- Edge cases each with a test: empty inventory (still checks the binary, restarts once), no-record and wrong-owner busy, a stray job, an agent/tmux/stopped stray, unreadable `cgroup.procs`, a pane busy on the final re-check, a Claude pane first seen mid-wait, verify where a second Claude in the same repo must not satisfy a missing one, timeout, SIGTERM cancel, a held lock, `systemd-run` failing, `systemctl restart` failing.

---

### Task 1: keychain runs in its own systemd scope (R27)

```yaml-task
id: 1
description: On Linux, 5_general.zsh runs keychain under systemd-run --user --scope with a plain-call fallback
role: executor
model: sonnet
tdd: required
requirements: [R27, R21]
acceptance:
  - cmd: bats tests/zshrc.d/unit.bats -f keychain
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*keychain.*scope'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [.config/.zshrc.d/5_general.zsh, tests/zshrc.d/unit.bats]
depends_on: []
```

**Files:** `.config/.zshrc.d/5_general.zsh` (the `[[ -o interactive ]]` keychain block, the `eval "$("${_keychain}" --eval …)"` line), `tests/zshrc.d/unit.bats` (existing keychain tests use `_OVERRIDE_KEYCHAIN_BIN`).

- [ ] RED tests (each sets `LINUX=1`, `_OVERRIDE_KEYCHAIN_BIN` to a recording stub that prints `export SSH_AUTH_SOCK=/x;`, and `_OVERRIDE_SYSTEMD_RUN_BIN`): (a) a recording systemd-run stub receives `--user --scope --quiet --collect -- <keychain> --eval --ignore-missing …` and the eval sets `SSH_AUTH_SOCK=/x`; (b) `_OVERRIDE_SYSTEMD_RUN_BIN` pointing at a missing path runs keychain directly and still sets it; (c) a systemd-run stub exiting 1 without running keychain falls back to the direct call; (d) with `MACOS=1` the systemd-run stub is never called. Keep `setopt shwordsplit` and the non-interactive/interactive pair already in the file.
- [ ] GREEN: in the Linux branch only, compute `_keychain_out="$("${_systemd_run}" --user --scope --quiet --collect -- "${_keychain}" --eval --ignore-missing "${_keychain_keys[@]}" 2> /dev/null)"` when `${_OVERRIDE_SYSTEMD_RUN_BIN:-systemd-run}` is executable, falling back to the plain call when it is absent or the call exits non-zero; then `eval "${_keychain_out}"`. Comment why (spec Design §6: the agent otherwise lives in the first Rex pane's cgroup and dies with a `rex.service` restart). macOS unchanged.
- [ ] `zsh -n .config/.zshrc.d/5_general.zsh`, then prove the branch's file: `zsh -i -c 'source ./.config/.zshrc.d/5_general.zsh; exit'` from the worktree.
- [ ] Commit.

**Interfaces:** Produces seam `_OVERRIDE_SYSTEMD_RUN_BIN` (zsh startup only).

### Task 2: stale-check helpers move into lib/rex_restart.sh; remedy names rex-restart (R19)

```yaml-task
id: 2
description: Create lib/rex_restart.sh holding _rr_seam, _rex_server_stale and _rex_server_stale_warning (moved from linux_ubuntu.sh), source it from setup_env.sh, and make the warning name rex-restart
role: executor
model: sonnet
tdd: required
requirements: [R19, R21]
acceptance:
  - cmd: bats tests/setup_env/linux_ubuntu.bats -f stale
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*rex-restart'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [lib/rex_restart.sh, lib/linux_ubuntu.sh, setup_env.sh, tests/setup_env/unit.bats, tests/setup_env/linux_ubuntu.bats]
depends_on: [1]
```

**Files:** `lib/linux_ubuntu.sh` (`_rex_server_stale`, `_rex_server_stale_warning`, lines ~2163–2188), `setup_env.sh` (the `source "${_SETUP_ENV_DIR}/lib/…"` block near line 56), `tests/setup_env/unit.bats` (`setup_env.sh sourced by a relative path defines a marker from every lib`: add `rex_restart.sh:_rex_server_stale`), `tests/setup_env/linux_ubuntu.bats` (the `_rex_server_stale_warning` test near line 7667).

- [ ] RED: change the warning test to require `rex-restart` and refuse `systemctl --user restart rex.service when every Claude is idle` (`! command grep -q`); add the marker entry. Run: both fail.
- [ ] GREEN: create `lib/rex_restart.sh` (shebang-less lib header comment, `_rr_seam <override> <default>` with `_bats_seam`'s body), move both functions there unchanged except `_bats_seam` → `_rr_seam`; new warning text: `rex: the running Rex server is an old build (dpkg replaced its binary and a user service keeps running the old one until restarted); run rex-restart from a terminal: it waits until every Claude pane is idle, then restarts rex.service, which keeps Rex's sessions and resumes Claude. dotfiles never restarts it for you`. Delete the originals from `lib/linux_ubuntu.sh`; add `source "${_SETUP_ENV_DIR}/lib/rex_restart.sh"` beside the claude_live line; sourcing guard last.
- [ ] Every existing `_rex_server_stale` test still passes unchanged (`grep -n '_rex_server_stale' tests/` lists them).
- [ ] Commit.

**Interfaces:** Produces `_rr_seam`, `_rex_server_stale` (rc 0 = stale), `_rex_server_stale_warning`, in `lib/rex_restart.sh`.

### Task 3: test apparatus and front-end preconditions (R2, R3, R22, R23 front half)

```yaml-task
id: 3
description: bin/rex-restart dispatcher, rex_restart_main front-end preconditions, the rex mock's block/client fixtures, a systemctl stub, and the new bats file
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R22, R23, R21]
acceptance:
  - cmd: bats tests/scripts/rex_restart.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*terminal'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [bin/rex-restart, lib/rex_restart.sh, tests/scripts/rex_restart.bats, tests/mocks/rex, tests/stubs/rex-restart-systemctl, tests/bats-files.txt]
depends_on: [2]
```

**Mock (`tests/mocks/rex`, extend without changing current branches):** `MOCK_REX_DIR` fixtures: `block ls -s <sid> --json` prints `<dir>/blocks/<sid>.json`; `block call -b <blk> <method>` prints `<dir>/call/<blk>/<method>.<n>.json` where `<n>` is a per-file call counter kept in `<dir>/.count/`, falling back to the highest `<n>` present, then to `<method>.json`; `client ls --json` prints `<dir>/clients.json`; `MOCK_REX_BLOCK_EXIT` fails `block`.
**Stub (`tests/stubs/rex-restart-systemctl`):** appends argv to `MOCK_CALLS_FILE`; `--user show rex.service -p <props>` prints `KEY=VALUE` lines read from `MOCK_RR_SHOW` (a file, one `KEY=VALUE` per line; supports a `MOCK_RR_SHOW_AFTER` file used once a `restart` was recorded); `list-units 'rex-restart-*' --state=active …` prints `MOCK_RR_UNITS`; `restart rex.service` exits `MOCK_RR_RESTART_EXIT` (default 0).
**Front end order (spec Design §1):** usage (exit 2) → R22 terminal (`[[ -t 0 && -t 1 ]]`, or `_REX_RESTART_TTY=1` via `_rr_seam`) → R23 pending unit → R2 (`_rex_server_stale`; not running → exit 4, current → exit 0) → R3 listing and shape check (the `repo-session` jq filter). Later tasks fill classification, prompt and detach after R3.

- [ ] RED tests, one per behaviour: no terminal → R22 message, exit 4, no `rex` call; pending unit → R23 message, exit 4; not running → exit 4; current → exit 0, no `restart`; `rex ls` exit 1, malformed JSON, `{}` and a `block ls` failure → R3 message, exit 4; `--bogus` → exit 2; every `rex` call in `MOCK_REX_LOG` starts `--autostart=false`.
- [ ] GREEN, add the file to `tests/bats-files.txt`, commit.

**Interfaces:** Produces `rex_restart_main`, `_rr_inventory_read` (fills arrays from listing), stub and mock knobs above.

### Task 4: classification, refusals and inventory (R4, R5, R6, R7, R24, R25)

```yaml-task
id: 4
description: Classify every block (Claude, shell, other, strays by kind), apply the before-asking refusals, and print the inventory and attached clients
role: executor
model: sonnet
tdd: required
requirements: [R4, R5, R6, R7, R24, R25, R21]
acceptance:
  - cmd: bats tests/scripts/rex_restart.bats -f stray
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*stray'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [lib/rex_restart.sh, tests/scripts/rex_restart.bats, tests/mocks/rex]
depends_on: [3]
```

**Rules (spec §1 step 3, §3):** foreground = the terminal's foreground process group (field 8 of `<proc>/<shell pid>/stat`) plus every descendant; the shell pid is the `process` call's shell. Terminal cgroup = `${_CGROUP_ROOT}<ControlGroup>/terminal-<block id without "block:">/cgroup.procs`, `ControlGroup` from the systemctl stub. Stray = in that cgroup, neither the shell nor in the foreground. Kinds by `<proc>/<pid>/comm` and `stat` state: agent (`ssh-agent`, `gpg-agent`) → R24 refusal; tmux (`tmux` or `tmux: …`) → R24; state `T` → R24; else job → R25 `waiting on:`. Parent is never read. Tmux Claudes (comm `claude`, cgroup without `/rex.service/`) print as `unaffected`.

- [ ] RED tests, each with a `_REX_PROC_ROOT` + `_CGROUP_ROOT` fixture (helper `add_proc <pid> <ppid> <pgrp> <state> <comm> <cgroup> <argv…>` in the bats file): R4 refusal and `--force` waiving it; R5 `blocked` refusal with and without `--force`; R6 `vim` pane `will not come back`, its children not strays; R7 `2 clients will disconnect: studio, reception`; each stray kind (agent, tmux, stopped refused; a `make` job listed `waiting on:`); a Claude's `node` MCP child is not a stray; a tmux Claude printed `unaffected`.
- [ ] GREEN, commit.

**Interfaces:** Produces `_rr_classify` (sets per-block kind, stray list, foreground claude pid), `_rr_refusals` (prints and returns 4), `_rr_print_inventory`.

### Task 5: confirm and detach (R8, R9)

```yaml-task
id: 5
description: The y/N prompt and the systemd-run detach with every setting passed as a flag
role: executor
model: sonnet
tdd: required
requirements: [R8, R9, R21]
acceptance:
  - cmd: bats tests/scripts/rex_restart.bats -f detach
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*detach'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [lib/rex_restart.sh, tests/scripts/rex_restart.bats]
depends_on: [4]
```

- [ ] RED: answers `n`, empty, `yes`, `Y` (only `y`/`yes`, case-insensitive, proceed; others exit 130 with no `systemd-run` call); a recording `_REX_RESTART_SYSTEMD_RUN` stub receives `--user --unit=rex-restart-<run id> --collect --quiet -E PATH=<PATH> -- <abs bin/rex-restart> --worker --run <run id> --poll 5 --timeout 43200 --verify 60 --log <state>/rex-restart/<run id>.log`, with `REX_RESTART_POLL=7` becoming `--poll 7` and `--force`/`--dry-run` passed through; the R9 start line printed, exit 0; a stub exiting 1 → R9 failure message, exit 6. Run id is `date -u +%Y%m%dT%H%M%S`.
- [ ] GREEN, commit.

**Interfaces:** Produces `_rr_confirm`, `_rr_detach`; worker argv contract consumed by Task 6.

### Task 6: worker wait, lock, re-check and restart (R10–R15, R23 worker half, R26)

```yaml-task
id: 6
description: rex_restart_worker - inside-rex refusal, lock on fd 8, re-run refusals, busy predicate, double-idle poll, final re-check, timeout, cancel, dry run, one restart
role: executor
model: sonnet
tdd: required
requirements: [R10, R11, R12, R13, R14, R15, R23, R26, R21]
acceptance:
  - cmd: bats tests/scripts/rex_restart.bats -f worker
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*worker'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [lib/rex_restart.sh, tests/scripts/rex_restart.bats, tests/mocks/rex]
depends_on: [5]
```

**Busy (R11, R12):** Claude pane idle only when the last record in `program_status`'s `records` array whose `owner.pid` equals the foreground `claude` pid has state `done`, `idle` or `error` (V2(a) saw two records from one owner in one call: "latest" is the last such element). A pane is also busy while its cgroup holds a job stray, or its `cgroup.procs` cannot be read.
**Loop (R13):** each poll re-lists sessions and blocks (R26) and re-applies R4, R5, R24 to anything first seen; two consecutive idle polls → one re-read of every pane plus `_rex_server_stale` → not stale: exit 0 nothing to do; still idle: `systemctl --user restart rex.service` once; else resume. Lock: `flock -n` on `${_REX_RESTART_LOCK:-${XDG_RUNTIME_DIR}/rex-restart.lock}` fd 8 for the whole run. Traps INT/TERM before the restart → R14 cancel, exit 130.

- [ ] RED tests driving `--worker --run t --poll 0 --timeout <s> --verify 1 --log <tmp>`: inside-rex refusal (R10); lock held → R23 message, exit 4; no record → busy until timeout (exit 3, R14 text, no restart); wrong-owner record → busy; `working` then `done` (sequenced fixture) → exactly one restart after two idle polls; idle, idle, then busy on the final re-check → no restart yet, then restart once idle again; binary current at the re-check → exit 0, no restart; a job stray → busy; unreadable `cgroup.procs` → busy; a new Claude pane without a resume record mid-wait → R4 text, exit 4; `--dry-run` → R15 line, exit 0, no restart; SIGTERM during the wait → R14 cancel, exit 130, no restart; empty inventory → restarts once.
- [ ] GREEN, commit.

**Interfaces:** Produces `rex_restart_worker`, `_rr_pane_busy`, `_rr_poll_once`.

### Task 7: verify, report and ntfy (R16, R17, R18)

```yaml-task
id: 7
description: Post-restart verify per block, failure output with resume and recovery lines, log file and ntfy delivery
role: executor
model: sonnet
tdd: required
requirements: [R16, R17, R18, R21]
acceptance:
  - cmd: bats tests/scripts/rex_restart.bats -f verify
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*verify'
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [lib/rex_restart.sh, tests/scripts/rex_restart.bats, tests/stubs/rex-restart-systemctl]
depends_on: [6]
```

- [ ] RED: after a restart (stub `MOCK_RR_SHOW_AFTER` gives a new MainPID with a non-deleted exe, `ActiveState=active`), a fixture `claude --resume <uuid>` in `terminal-<blk>` → exit 0, `ok` lines; a second Claude in the same repo but another block → still `missing:` for the first, exit 5 with its `cd <cwd> && claude --resume <uuid>` line; `ActiveState=failed` → no `rex` call while not active, exit 5, recovery line; `systemctl restart` exiting 1 → verify still runs, exit 5; a `--force` pane → `manual resume:` line, not checked; every printed line also lands in `--log`; `_REX_RESTART_CURL` stub receives the final line plus exit code on `--data-raw`, credentials on stdin via `-K -`; a credential with a newline → no curl call; no `NTFY_URL` → no curl call. ntfy settings come from `config/local.sh` the way `scripts/cadence-notify.sh` reads them.
- [ ] GREEN, commit.

**Interfaces:** Produces `_rr_verify`, `_rr_report`.

### Task 8: install link and ADR amendment (R1, R20)

```yaml-task
id: 8
description: install_repo_sessions links bin/rex-restart on listed Linux hosts; ADR-0064 amendment; README line
role: executor
model: sonnet
tdd: required
requirements: [R1, R20, R21]
acceptance:
  - cmd: bats tests/setup_env/repo_sessions.bats -f rex-restart
    exit_code: 0
    stdout_match: 'ok [0-9]+ .*rex-restart'
  - cmd: 'grep -qE "only restart dotfiles performs is .?rex-restart" docs/adr/0064-superlogical-rex-install.md'
    exit_code: 0
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched: [lib/repo_sessions.sh, tests/setup_env/repo_sessions.bats, docs/adr/0064-superlogical-rex-install.md, docs/adr/README.md, README.md]
depends_on: [7]
```

- [ ] RED: `_repo_sessions_install_linux` links `${root}/bin/rex-restart` to `~/.local/bin/rex-restart` (beside the `repo-session` link via `_repo_sessions_link`); a host with no entry gets no link; idempotent second run.
- [ ] GREEN; add `## Amendment (2026-12-23)` to ADR-0064 stating that the only restart dotfiles performs is `rex-restart`, run by the operator, which confirms at a terminal and waits for idle; setup, update and doctor still never restart; update the ADR index row if it summarises the decision; add one README bullet under "Repo sessions" naming `rex-restart`.
- [ ] Commit.

## Orchestrator steps

1. Create the worktree and branch `feat/rex-safe-restart` from `origin/master`.
2. Dispatch Tasks 1–8 in order.
3. Before Phase 3: from an ai-config worktree, add a `rex-restart seams` section to `docs/knowledge/dotfiles-test-seams.md` (the seam list in Global Constraints, `_OVERRIDE_SYSTEMD_RUN_BIN`), `make validate-knowledge`, direct to master, after messaging the ai-config session.
4. V4 on workstation (standing permission) before the push; record it in the spec's Gate results.
5. Phase 3 via `finishing-a-development-branch`; PR opened normally (auto-merge is fine: every task lands before the first push).

## Non-goal check

Reviewer verdicts (fresh reviewer-role subagent, 2026-12-23): N1 CLEAR, N2 CLEAR, N3 CLEAR, N4 CLEAR, N5 UNCLEAR.

- **N5 UNCLEAR.** Reviewer: "Task 5 starts the worker on `y` and `yes` in any case (`Y`, `YES` too). N5's literal text says 'a `y` typed'. The spec's R8 accepted-answer set decides it." Resolution: no change. R8 reads "any answer other than `y` or `yes` (case-insensitive) exits 130", so the case-insensitive set is the specified one, and N5's "a `y` typed on a terminal" is satisfied by any answer R8 accepts; the seam half of N5 holds through `_rr_seam`.
