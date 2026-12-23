# Safe restart of the Rex backend (`rex-restart`)

- **Date:** 2026-12-22
- **Status:** Draft
- **Related:** spec `2026-12-22-rex-session-backend-design.md` (V8 restore measurement, R15 warning text), ADR-0064 (Rex install: nothing restarts `rex.service` automatically), spec `2026-12-22-rex-apt-keyring-dependency-design.md` (N2).

## Problem

`claude` and `workstation` host long-running Claude Code sessions; the Rex backend
(`rex.service`, a systemd user unit) is about to host them in place of tmux. A Rex package
upgrade replaces the server binary on disk but does not restart the user service (measured
2026-12-22: after the 1.1.0 upgrade, claude's `rex.service` kept running the old build with
its session intact). The new build takes over only at the next `systemctl --user restart
rex.service` or a reboot.

A restart is not free. Measured on workstation (V8 of the session-backend spec): Rex
restores every session, tab and pane, and resumes each trusted Claude with
`claude --resume <uuid>`, but the Claude process itself is ended and started again, so a
turn in flight, a pending permission prompt or a background shell is lost. Rex has no
process-preserving handoff: `rex server` 1.1.0 offers `run start status logs stop install
uninstall tailscale device-policy`, its docs say `stop` "ends every session", the binary has
no `SCM_RIGHTS` fd-passing, and the login-server mode only keeps "the old version until its
sessions end". Restore-and-resume is the design; the operator's job is to restart only when
nothing is in flight.

Today the remedy text says "run `systemctl --user restart rex.service` when every Claude is
idle", and the operator has no way to know that every Claude is idle short of looking at
each one.

## Measurements (2026-12-22, workstation, rex 1.1.0~alpha.3642, Claude Code current)

Rex exposes per-pane program status (`rex block call -b <block> program_status`), which
Claude Code reports through the Program Status Protocol. Three throwaway Rex sessions:

| Probe                                                                            | `program_status` records seen                                                                         |
| -------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Claude started in an untrusted folder                                            | `{"app":"claude-code","state":"blocked","msg":"trust this folder"}`                                   |
| A turn using no tools                                                            | `working` from 1 s, `done` at 14 s                                                                    |
| A turn that starts `sleep 25` with `run_in_background: true` and replies at once | `working` with msg `1 shell still running` while the sleep ran, `done` about 33 s in, after it exited |

Each record carries `owner.pid` and `owner.name` (`claude`). `idle` was never observed;
`done` persists until replaced. Not measured: a background **subagent** (gate V1).

Also measured on workstation: `rex.service` has `KillMode=mixed`, `Delegate=yes`,
`DelegateSubgroup=server`; the server process is in `…/rex.service/server`, terminals in
`…/rex.service/terminal-<block>` (V8).

## Design

### 1. Where it runs

`bin/rex-restart`, a bash script beside `bin/repo-session`, using the same `rex` CLI
(`--autostart=false` on every call), `jq`, and `lib/claude_live.sh`. `install_repo_sessions`
links it to `~/.local/bin/rex-restart` on the hosts with a `REPO_SESSIONS` entry. It is
Linux-only and acts on the local host only.

It refuses to run inside `rex.service` (the `0::` line of `/proc/self/cgroup` contains
`/rex.service/`), because the restart would kill it mid-way: it prints
`rex-restart: running inside rex.service would end this command with the restart; run it from an ssh shell`
and exits 4.

### 2. Inventory and resume readiness (once, before asking)

From `rex --autostart=false ls --json` (the same shape check as `repo-session`: a JSON
object with a `sessions` key that is null or an array of objects; otherwise exit 4 with
`rex-restart: cannot list Rex sessions; restarted nothing`) and each session's blocks:

- A **Claude pane** is a terminal block whose `process` foreground program is `claude`.
- Each Claude pane must have a `program_resume_records` record with `"trusted": true` whose
  command starts `claude --resume `. A pane without one is named
  (`rex-restart: <session label> / <block id>: no trusted resume record; its conversation would not come back`)
  and the run exits 4, unless `--force`.
- Live Claudes outside `rex.service` (tmux) are listed as unaffected and not counted.

### 3. Busy and idle (each poll)

A pane is **busy** when:

- its Claude's `program_status` state is `working` (background shells included) or `blocked`; or
- its foreground program is neither a shell (`bash`, `zsh`, `sh`, `fish`) nor `claude`
  (Rex would not resume it).

`done`, `idle`, `error` or no record leaves a Claude pane idle. A session with no busy pane
is idle.

### 4. Confirm, wait, restart

1. Print the inventory table (session, pane, program, state, resume command) and the busy
   list.
2. Ask `Restart rex.service when every pane is idle? [y/N]`; anything but `y`/`yes` exits
   130 restarting nothing. `--yes` skips the question.
3. Poll every `${REX_RESTART_POLL:-5}` seconds, printing one line naming what it waits on
   whenever that set changes. Restart only after two consecutive polls find nothing busy.
   After `${REX_RESTART_TIMEOUT:-1800}` seconds without that, print
   `rex-restart: still busy after <n>s: <panes>; restarted nothing` and exit 3. SIGINT or
   SIGTERM before the restart exits 130, restarting nothing.
4. `--dry-run` stops here, printing `rex-restart: dry run: would restart rex.service now`
   and exiting 0.
5. Run `systemctl --user restart rex.service`.

`--force` skips the resume-readiness refusal only; it does not skip the idle wait. A
deliberate restart while busy is the operator's own `systemctl` call.

### 5. Verify (after the restart)

Poll `rex --autostart=false ls --json` every second for up to
`${REX_RESTART_VERIFY:-60}` seconds until all of these hold:

- every session id listed before is listed again;
- for every Claude pane recorded before, a live Claude (`claude_live_pids` for the pane's
  working directory, or the same `--resume <uuid>` in a process command line) exists again;
- each such Claude is in the `rex.service` cgroup;
- `rex.service`'s main process is not running a deleted binary (`/proc/<pid>/exe` does not
  end in ` (deleted)`).

Print one `ok` or `missing: <what>` line per session and pane. Exit 0 when all hold; when
the time runs out, exit 5 naming each missing piece. Nothing is rolled back or retried.

### 6. Wiring

- `_rex_server_stale_warning` (lib/linux_ubuntu.sh) names `rex-restart` as the remedy in
  place of `systemctl --user restart rex.service when every Claude is idle`.
- ADR-0064 gains an amendment: the only restart dotfiles performs is `rex-restart`, run by
  the operator; setup, update and doctor still never restart.

### 7. Exit codes

| Exit | Meaning                                                                                                         |
| ---- | --------------------------------------------------------------------------------------------------------------- |
| 0    | restarted and verified (or `--dry-run` reached the restart point)                                               |
| 2    | usage error                                                                                                     |
| 3    | timed out waiting for idle; restarted nothing                                                                   |
| 4    | refused: inside rex.service, `rex ls` unusable, or a Claude pane without a trusted resume record (no `--force`) |
| 5    | restarted, verification failed                                                                                  |
| 130  | not confirmed, or interrupted before the restart; restarted nothing                                             |

### 8. Testing

bats with `tests/mocks/rex` extended for `program_status`, `program_resume_records` and
`process` fixtures per block, a `systemctl` stub recording calls, `_PROC_ROOT` fixtures, and
seams for poll interval, timeout and verify window. The lock fd discipline of
`repo-session` does not apply (no lock). Every exit code, the double-idle rule, a pane that
turns busy between polls, background-shell `working`, `blocked`, a non-shell foreground
program, `--force`, `--yes`, `--dry-run` and the inside-rex.service refusal have a test.

## Requirements

- **R1.** `bin/rex-restart` exists, is linked to `~/.local/bin/rex-restart` by `install_repo_sessions` on hosts with a `REPO_SESSIONS` entry, and every `rex` call it makes passes `--autostart=false`.
- **R2.** When the `0::` line of `${_PROC_ROOT:-/proc}/self/cgroup` has a path containing `/rex.service/`, `rex-restart` prints `rex-restart: running inside rex.service would end this command with the restart; run it from an ssh shell`, calls neither `rex` nor `systemctl`, and exits 4.
- **R3.** When `rex --autostart=false ls --json` exits non-zero or its output is not a JSON object with a `sessions` key whose value is null or an array of objects, `rex-restart` prints `rex-restart: cannot list Rex sessions; restarted nothing`, never calls `systemctl`, and exits 4.
- **R4.** For each terminal block whose `process` foreground program is `claude` and whose `program_resume_records` holds no record with `"trusted": true` and a command starting `claude --resume `, `rex-restart` prints `rex-restart: <session label> / <block id>: no trusted resume record; its conversation would not come back`; without `--force` it then exits 4 before asking, never calling `systemctl`.
- **R5.** A pane counts as busy when its `program_status` holds a record with state `working` or `blocked`, or when its foreground program is not `bash`, `zsh`, `sh`, `fish` or `claude`; a `done`, `idle` or `error` record, or none, leaves it idle.
- **R6.** Before waiting, `rex-restart` prints the inventory and asks `Restart rex.service when every pane is idle? [y/N]`; any answer other than `y` or `yes` (case-insensitive) exits 130 without calling `systemctl`; `--yes` skips the question.
- **R7.** `rex-restart` polls every `${REX_RESTART_POLL:-5}` seconds and calls `systemctl --user restart rex.service` exactly once, only after two consecutive polls find no busy pane; a pane busy on the second poll resets the count.
- **R8.** When `${REX_RESTART_TIMEOUT:-1800}` seconds pass without two consecutive idle polls, `rex-restart` prints `rex-restart: still busy after <n>s: <panes>; restarted nothing`, never calls `systemctl`, and exits 3; SIGINT or SIGTERM before the restart exits 130 without calling `systemctl`.
- **R9.** With `--dry-run`, `rex-restart` runs every check and the idle wait, prints `rex-restart: dry run: would restart rex.service now` at the restart point, never calls `systemctl`, and exits 0.
- **R10.** After the restart, `rex-restart` polls for up to `${REX_RESTART_VERIFY:-60}` seconds and exits 0 only when every session id listed before is listed again, every Claude pane recorded before has a live Claude again in the `rex.service` cgroup, and `rex.service`'s main process does not run a deleted binary; otherwise it prints `missing: <what>` per missing piece and exits 5.
- **R11.** `--force` waives only R4's refusal; the idle wait and every other check still apply.
- **R12.** `_rex_server_stale_warning` names `rex-restart` as the remedy and no longer tells the operator to run `systemctl --user restart rex.service` by hand.
- **R13.** `docs/adr/0064-superlogical-rex-install.md` gains an amendment stating that the only restart dotfiles performs is `rex-restart`, run by the operator.
- **R14.** Each R item has a bats test that fails against master, with `rex` reached only through `_REX_BIN` and `tests/mocks/rex`, `systemctl` only through a seam, and `/proc` only through `_PROC_ROOT`.
- **V1.** Before planning: on workstation, a Claude in a Rex pane that starts a background subagent reports `working` in `program_status` until the subagent finishes, as it does for a background shell.
- **V2.** Before merging: `rex-restart --dry-run --yes` on workstation against live Rex lists its sessions, waits for idle and stops at the restart point with exit 0.
- **V3.** After merging: `rex-restart` on workstation with one throwaway Claude session restarts `rex.service`, and the same session, block and `--resume` uuid are back, verified (exit 0).
- **N1.** Nothing in `setup_env.sh` (any `-t` workflow), `install_*` or doctor restarts or stops `rex.service`; only `rex-restart` does, when the operator runs it.
- **N2.** `rex-restart` never sends input, keys or signals to a pane and never kills a session.
- **N3.** `rex-restart` acts on the local host only; it never runs `ssh`.
- **N4.** No rollback or automatic retry after a restart.
