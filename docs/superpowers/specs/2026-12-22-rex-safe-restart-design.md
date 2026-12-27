# Safe restart of the Rex backend (`rex-restart`)

- **Date:** 2026-12-22
- **Status:** Approved; gates V1, V2 and V3 run before planning
- **Approved:** 2026-12-23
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

`bin/rex-restart` is a bash script beside `bin/repo-session`. It uses the same `rex` CLI
(`--autostart=false` on every call), `jq` and `lib/claude_live.sh`. `install_repo_sessions`
links it to `~/.local/bin/rex-restart` on hosts that have a `REPO_SESSIONS` entry. It is
Linux-only and acts only on the local host.

It runs in two parts:

- The **front end** is attended. It checks, prints the inventory and asks once.
- The **worker** runs detached in its own transient systemd user unit, outside
  `rex.service`. It waits for idle, restarts, verifies, and reports the result.

The operator's terminal on these hosts is usually a Rex pane, so the front end must be
able to run there. A Rex pane ends with the restart, so the waiting part cannot run there.
Upgrades arrive every 2–3 days (11 between 2026-11-27 and 2026-12-22 on `claude`), so a
foreground wait of up to 30 minutes on an ssh shell kept open would be paid for on every
upgrade, on both hosts.

A one-shot alternative was considered: check once, restart now if idle, else exit. It
needs no worker, timeout, cancel path or log, and the operator chose against it: they
asked for a wait until idle (2026-12-22) and for the wait to detach (2026-12-23), so a
restart can happen while they are away.

### 1. Front end (attended)

0. **Preconditions.** Without a terminal on stdin and stdout, print `rex-restart: needs
   a terminal to confirm; restarted nothing` and exit 4: the operator runs this tool, an
   agent does not. While a `rex-restart-*` unit is active (`systemctl --user list-units
   'rex-restart-*' --state=active`), print `rex-restart: run <unit> is already pending;
   cancel it with systemctl --user stop <unit>` and exit 4.
1. **Already current.** Reuse `_rex_server_stale` (`lib/linux_ubuntu.sh`, already
   tested): it succeeds only when `rex.service` is active and its main process runs a
   deleted binary. When it fails and `ActiveState` is not `active`, print `rex-restart:
   rex.service is not running; nothing to restart` and exit 4. When it fails and the
   service is active, print `rex-restart: rex.service already runs the installed build;
   nothing to do` and exit 0. A restart for any other reason is the operator's own
   `systemctl` call. Restarting resumes every Claude and costs each one its prompt cache.
2. **List.** Run `rex --autostart=false ls --json`, then `rex --autostart=false block ls -s
   <id> --json` for each session. The shape check matches `repo-session`'s: a JSON object
   whose `sessions` key is null or an array of objects. Any failure prints
   `rex-restart: cannot list Rex sessions; restarted nothing` and exits 4.
3. **Classify each terminal block** by its `process` foreground program. A pane's
   **foreground** is its terminal's foreground process group (the `tpgid` field, field
   8, of `/proc/<pane shell>/stat`) plus every descendant of a process in that group. For
   a shell pane at its prompt the foreground is the shell itself.
   - **Claude pane:** the foreground program is `claude`.
     - It needs a `program_resume_records` record with `"trusted": true` whose command
       starts `claude --resume `. Without one, print `rex-restart: <session label> /
       <block id>: no trusted resume record; it would need a manual claude --resume`
       and exit 4, unless `--force`.
     - A `program_status` record in state `blocked` is refused before asking: print
       `rex-restart: <session label> / <block id>: Claude is waiting on you (<msg>);
       answer it first` and exit 4. `--force` does not waive this, because a blocked
       pane can never turn idle while the operator is away.
   - **Shell pane:** the foreground program is `bash`, `zsh`, `sh` or `fish`.
   - **Other pane:** any other foreground program (`vim`, `less`, `tail -f`, `make`). It
     is listed as `will not come back` and is not waited on, nor is anything in its
     foreground. The operator's yes covers it.
   - **Strays.** A stray is a process in the pane's terminal cgroup (§3) that is neither the
     pane's shell nor in its foreground. Its parent is not used: a `nohup` job started by a Claude's Bash tool and a
     daemon both reparent to the user manager (measured on claude 2026-12-23). Each stray
     is one of:
     - **agent:** its comm is `ssh-agent` or `gpg-agent`. Refused before asking: print
       `rex-restart: <session label> / <block id>: <comm> (<pid>) runs inside
       rex.service; every shell using it would lose it; start it outside Rex first` and
       exit 4. keychain runs one agent per host, shared through `SSH_AUTH_SOCK`, so
       killing it would break ssh in every surviving Claude, the tmux ones included, and
       a resumed Claude runs no keychain to start a new one. §6 keeps the agent out of
       Rex panes, so this refusal fires only when that has failed.
     - **tmux:** its comm is `tmux` or starts `tmux: `. Refused before asking: print
       `rex-restart: <session label> / <block id>: a tmux server runs inside rex.service;
       its sessions would die` and exit 4.
     - **stopped:** its state is `T` (a Claude suspended with Ctrl-Z). Refused before
       asking: print `rex-restart: <session label> / <block id>: <comm> (<pid>) is
       stopped; resume or end it first` and exit 4.
     - **job:** anything else (`make test &`, a `nohup` job, `git gc --auto`). The pane
       is busy until it exits, and the inventory lists it as `waiting on: <comm> (<pid>)`.
4. **Inventory.** Print one row per pane (session, block, kind, foreground program,
   state, resume command). Print the attached clients from `rex --autostart=false client
   ls --json` as `<n> clients will disconnect: <names>`. Print each live Claude outside
   `rex.service` (tmux) as `unaffected`.
5. **Confirm.** Ask `Restart rex.service when every Claude pane is idle? [y/N]`. Any
   answer other than `y` or `yes` (case-insensitive) exits 130 and starts nothing. There
   is no flag that skips the question.
6. **Detach.** Run `systemd-run --user --unit=rex-restart-<UTC yyyymmddThhmmss> --collect
   --quiet -E PATH=<front end's PATH> -- <path to rex-restart> --worker --run <run id>
   --poll <s> --timeout <s> --verify <s> --log <path> [--force] [--dry-run]`. The
   user manager gives a transient unit its own environment, not the caller's (`man
   systemd-run`; measured on claude: its PATH has no `~/.local/bin`). So the front end
   resolves every setting (flags, then `REX_RESTART_POLL`, `REX_RESTART_TIMEOUT`,
   `REX_RESTART_VERIFY`, and the log path from `XDG_STATE_HOME`) and passes it as a flag.
   The worker reads no `REX_RESTART_*` variable when given `--worker`. Print
   `rex-restart: started rex-restart-<run id>; result goes to ntfy and
   ~/.local/state/rex-restart/<run id>.log; cancel with systemctl --user stop
   rex-restart-<run id>` and exit 0. If `systemd-run` exits non-zero, print
   `rex-restart: could not start the detached run; restarted nothing` and exit 6.

The front end may run inside `rex.service`: it ends before any restart.

### 2. Worker (detached)

The worker refuses to run inside `rex.service`. If the `0::` line of
`${_PROC_ROOT:-/proc}/self/cgroup` contains `/rex.service/`, it reports `rex-restart:
worker is inside rex.service; restarted nothing` and exits 4. This guard catches a direct
`--worker` call from a Rex pane. The worker re-reads the inventory itself, because
time has passed since the front end ran, and it applies the front end's refusals again.

Every message the worker prints goes to its log file
`${XDG_STATE_HOME:-~/.local/state}/rex-restart/<run id>.log`, and through it to the
unit's journal. The **result** (one final line, with the exit code) is also posted to
ntfy. Delivery uses `scripts/cadence-notify.sh`'s rules: the target is
`${NTFY_URL}/${NTFY_TOPIC}` from `config/local.sh`, credentials go on stdin via
`curl -K -`, a credential containing a newline is refused, and the message is redacted
before the POST. With no ntfy configured, the log and the journal are the only channels,
and the front end says so in its start line.

### 3. Busy and idle (each poll)

A **Claude pane** is judged by one record: the latest `program_status` record whose
`owner.pid` is the pane's foreground `claude`. Records from any other owner (a Claude that
died earlier in the pane) are ignored. The pane is idle only when that record's state is
`done`, `idle` or `error`. It is busy when the state is anything else (`working`,
background shells included, or `blocked`), and when no such record exists. Unknown is
busy: a Claude that has not reported, or never reports, times out (exit 3) rather than
being killed mid-turn.

**Any pane** is busy while its terminal cgroup holds a **job** stray (§1 step 3). The cgroup is
`${_CGROUP_ROOT:-/sys/fs/cgroup}<ControlGroup>/terminal-<block id>/cgroup.procs`, where
`<ControlGroup>` comes from `systemctl --user show rex.service -p ControlGroup`. A
`cgroup.procs` that cannot be read makes the pane busy.

Not busy: anything in a pane's foreground, which includes a Claude's own MCP servers and
tool children (its background shells are covered by `working`). **agent**, **tmux** and
**stopped** strays are refused rather than waited on, so they never count as busy.

Each poll re-lists sessions and blocks, not only their status. A Claude pane opened after
the front end ran that has no trusted resume record, a `blocked` record at its first
sight, a **tmux** stray or a **stopped** stray makes the worker exit 4 with the front
end's message: nothing the operator did not see at the prompt is killed except an
**agent** stray.

A pane classified as **Other** at inventory is not waited on. Its cgroup rule still
applies, apart from its foreground process.

### 4. Wait, re-check, restart

1. Poll every `${REX_RESTART_POLL:-5}` seconds. Log one line, with elapsed seconds, each
   time the busy set changes.
2. After two consecutive polls find nothing busy, re-read every pane's `program_status`
   and cgroup, and the main process's binary, in one pass. If the binary is no longer
   deleted (another restart happened), report `rex-restart: rex.service already runs the
   installed build; nothing to do` and exit 0. Restart only if that pass finds nothing
   busy; otherwise resume polling. The window from that last read to `systemctl`'s SIGTERM still exists:
   a prompt submitted inside it, from Rex.app or claude.ai Remote Control, is lost. The
   re-check narrows that window. It does not close it.
3. After `--timeout <seconds>` (default `${REX_RESTART_TIMEOUT:-43200}`, 12 hours) without
   a restart, report
   `rex-restart: still busy after <n>s: <panes>; restarted nothing` and exit 3.
4. SIGINT or SIGTERM before the restart (the front end's printed `systemctl --user stop`)
   reports `rex-restart: cancelled; restarted nothing` and exits 130.
   The default is long because the worker is detached: background CI watchers and
   `/steward` keep a Claude `working` for hours, and the natural use is "restart when the
   host goes quiet tonight".
5. With `--dry-run`, report `rex-restart: dry run: would restart rex.service now` at the
   restart point and exit 0.
6. Run `systemctl --user restart rex.service` exactly once. The worker holds
   `flock` on `${XDG_RUNTIME_DIR}/rex-restart.lock` (fd 8; the coverage tracer owns fd 9)
   from start to exit, so a second worker started by hand exits 4 with `rex-restart:
   another run holds the lock; restarted nothing`.

`--force` waives only the missing-resume-record refusal. It does not waive the blocked
refusal, the idle wait or any other check.

### 5. Verify (after the restart)

For up to `${REX_RESTART_VERIFY:-60}` seconds, once a second, read
`systemctl --user show rex.service -p ActiveState,Result,NRestarts`. Poll `rex` only
while `ActiveState` is `active`, so verify never adds socket activations on top of
systemd's own retries when a new build fails to start. Verify passes when all of these
hold:

- every session id listed before the restart is listed again;
- for every Claude pane recorded before with a trusted resume record, a `claude` process
  exists in that block's cgroup
  (`…/rex.service/terminal-<block id>`) with `--resume <that pane's uuid>` in its argv;
- `rex.service`'s main process does not run a deleted binary.

A Claude pane let through by `--force` (no resume record) is not checked. It is logged
as `manual resume: cd <cwd> && claude --name <name> --remote-control`.

Log one `ok` or `missing: <what>` line per session and pane. Exit 0 when all hold. When
time runs out, or when `systemctl --user restart` itself exits non-zero, exit 5 and
print:

- for each missing Claude pane, `cd <its cwd> && claude --resume <uuid>`;
- when `ActiveState` is `failed`, `systemctl --user reset-failed rex.service rex.socket
  && systemctl --user start rex.socket`.

Nothing is rolled back or retried automatically.

### 6. Wiring

- **keychain's agent outside Rex.** keychain's `ssh-agent` daemonizes and stays in the
  cgroup of the shell that started it (measured on claude 2026-12-23: pid 9145, parent
  `systemd --user`, cgroup the `tmux-spawn` scope of that shell). After the migration
  that is the first Rex pane opened after boot. So on Linux, `.config/.zshrc.d/5_general.zsh`
  runs the keychain call under `systemd-run --user --scope --quiet --collect -- <keychain>
  --eval …`. The scope runs keychain in the foreground with the shell's stdio, so the
  `eval` is unchanged. An agent it starts lives in that transient scope under `app.slice`,
  outside `rex.service`, and survives every restart. When keychain finds a live agent it
  starts none, and the scope ends with it. Without `systemd-run`, or when it exits
  non-zero, the shell falls back to the plain keychain call. A seam,
  `_OVERRIDE_SYSTEMD_RUN_BIN`, lets `tests/zshrc.d/unit.bats` drive both branches. macOS is
  unchanged.
- `_rex_server_stale_warning` (`lib/linux_ubuntu.sh`) names `rex-restart` as the remedy,
  in place of `systemctl --user restart rex.service when every Claude is idle`.
- ADR-0064 gains an amendment: the only restart dotfiles performs is `rex-restart`, run
  by the operator. Setup, update and doctor still never restart.

### 7. Exit codes

| Exit | Front end                                                    | Worker                                          |
| ---- | ------------------------------------------------------------ | ----------------------------------------------- |
| 0    | worker started, or nothing to do (binary current)            | restarted and verified, dry run reached the restart point, or nothing to do |
| 2    | usage error                                                  | usage error                                     |
| 3    | —                                                            | timed out waiting for idle; restarted nothing   |
| 4    | refused: no terminal, a run pending, `rex` unusable, no trusted resume record (no `--force`), blocked pane, stopped or tmux stray | refused: inside rex.service, lock held, or a front-end refusal on a later poll |
| 5    | —                                                            | restarted, verification failed                  |
| 6    | `systemd-run` failed; restarted nothing                      | —                                               |
| 130  | not confirmed                                                | cancelled before the restart                    |

### 8. Testing

bats, with `tests/mocks/rex` extended for `block ls`, `program_status`,
`program_resume_records`, `process` and `client ls` fixtures per block. Seams:

- a `systemctl` seam and a `systemd-run` seam, both stubs that record their calls;
- `_PROC_ROOT` fixtures for `self/cgroup`, `stat` and `exe`, and `_CGROUP_ROOT` fixtures
  for the terminal cgroups;
- a terminal seam (`_REX_RESTART_TTY`), honoured only when `BATS_TEST_TMPDIR` is non-empty;
- a curl seam for ntfy;
- seams for the poll interval, the timeout and the verify window.

The worker is tested by calling `--worker` directly. Each R item has a test. Among them:
an `ssh-agent` stray (refused), a tmux stray (refused), a stopped stray (refused), the keychain
scope and its fallback (`tests/zshrc.d/unit.bats`), an
unreadable `cgroup.procs` (busy), the empty inventory, which must still check the binary and restart exactly once; the
no-record and wrong-owner busy cases; a cgroup stray process; a pane that turns busy
on the final re-check; and the verify per-block match, where a second Claude in the same
repo must not satisfy a missing one.

## Requirements

- **R1.** `bin/rex-restart` exists and is linked to `~/.local/bin/rex-restart` by `install_repo_sessions` on hosts with a `REPO_SESSIONS` entry; every `rex` call it makes passes `--autostart=false`.
- **R2.** The front end calls `_rex_server_stale`; when it fails and `systemctl --user show rex.service -p ActiveState` is not `active` it prints `rex-restart: rex.service is not running; nothing to restart` and exits 4; when it fails and the service is active it prints `rex-restart: rex.service already runs the installed build; nothing to do` and exits 0; neither starts a worker or calls `systemctl restart`.
- **R3.** When `rex --autostart=false ls --json` or a `block ls` call exits non-zero, or the `ls` output is not a JSON object with a `sessions` key whose value is null or an array of objects, `rex-restart` prints `rex-restart: cannot list Rex sessions; restarted nothing`, never calls `systemctl restart`, and exits 4.
- **R4.** For each block whose foreground program is `claude` and whose `program_resume_records` holds no record with `"trusted": true` and a command starting `claude --resume `, `rex-restart` prints `rex-restart: <session label> / <block id>: no trusted resume record; it would need a manual claude --resume`; without `--force` it exits 4 before asking.
- **R5.** For each block whose foreground program is `claude` and whose `program_status` holds a `blocked` record at inventory, `rex-restart` prints `rex-restart: <session label> / <block id>: Claude is waiting on you (<msg>); answer it first` and exits 4 before asking, with or without `--force`.
- **R6.** A block whose foreground program is not `claude`, `bash`, `zsh`, `sh` or `fish` is printed in the inventory as `will not come back`; neither it nor anything in its foreground is waited on.
- **R7.** The inventory prints `<n> clients will disconnect: <names>` from `rex --autostart=false client ls --json`.
- **R8.** The front end asks `Restart rex.service when every Claude pane is idle? [y/N]`; any answer other than `y` or `yes` (case-insensitive) exits 130 without starting a worker; no flag skips the question.
- **R9.** On confirmation the front end runs `systemd-run --user --unit=rex-restart-<run id> --collect --quiet -E PATH=<its PATH>` with the worker command `--worker --run <run id> --poll <s> --timeout <s> --verify <s> --log <path>`, each value resolved by the front end from its flags and environment, passing `--force` and `--dry-run` through; it prints `rex-restart: started rex-restart-<run id>; result goes to ntfy and <log path>; cancel with systemctl --user stop rex-restart-<run id>` and exits 0; when `systemd-run` exits non-zero it prints `rex-restart: could not start the detached run; restarted nothing` and exits 6.
- **R10.** The worker exits 4 with `rex-restart: worker is inside rex.service; restarted nothing`, calling neither `rex` nor `systemctl`, when the `0::` line of `${_PROC_ROOT:-/proc}/self/cgroup` contains `/rex.service/`; it re-runs the R2–R5 and R24 checks itself before waiting.
- **R11.** A Claude pane is idle only when the latest `program_status` record whose `owner.pid` is the pane's foreground `claude` has state `done`, `idle` or `error`; any other state, or no such record, makes it busy; records from other owners are not consulted.
- **R12.** Any pane counts as busy while its terminal cgroup (`${_CGROUP_ROOT:-/sys/fs/cgroup}<ControlGroup of rex.service>/terminal-<block id>/cgroup.procs`) lists a process that is neither the pane's shell nor in its foreground (the terminal's foreground process group, from field 8 of `/proc/<shell>/stat`, and every descendant of that group), and whose comm is not `ssh-agent`, `gpg-agent`, `tmux` or `tmux: …`, or while that `cgroup.procs` cannot be read; the process's parent is not consulted.
- **R13.** The worker polls every `${REX_RESTART_POLL:-5}` seconds; after two consecutive polls with no busy pane it re-reads every pane and the main process's binary once more, exits 0 with `rex-restart: rex.service already runs the installed build; nothing to do` if the binary is no longer deleted, and otherwise calls `systemctl --user restart rex.service` exactly once only if that pass finds no busy pane, else it resumes polling.
- **R14.** When `--timeout <seconds>` (default `${REX_RESTART_TIMEOUT:-43200}`) passes without a restart the worker reports `rex-restart: still busy after <n>s: <panes>; restarted nothing` and exits 3; SIGINT or SIGTERM before the restart reports `rex-restart: cancelled; restarted nothing` and exits 130; neither calls `systemctl restart`.
- **R15.** With `--dry-run` the worker runs every check and the idle wait, reports `rex-restart: dry run: would restart rex.service now` at the restart point, never calls `systemctl restart`, and exits 0.
- **R16.** After the restart the worker polls `rex` only while `systemctl --user show rex.service -p ActiveState` reads `active`, and exits 0 within the verify window only when every session id is listed again, every recorded Claude pane that had a trusted resume record has a `claude` process in that block's terminal cgroup whose argv holds `--resume <that pane's uuid>`, and the main process does not run a deleted binary; a pane let through by `--force` is not checked and is logged as `manual resume: cd <cwd> && claude --name <name> --remote-control`.
- **R17.** On verify failure, or when `systemctl --user restart` exits non-zero, the worker exits 5, printing `missing: <what>` per missing piece, `cd <cwd> && claude --resume <uuid>` per missing Claude pane, and, when `ActiveState` is `failed`, `systemctl --user reset-failed rex.service rex.socket && systemctl --user start rex.socket`.
- **R18.** The worker writes every line it prints to `${XDG_STATE_HOME:-~/.local/state}/rex-restart/<run id>.log` and posts its final result line, with the exit code, to `${NTFY_URL}/${NTFY_TOPIC}` with credentials on stdin via `curl -K -`, refusing a credential that contains a newline; with no ntfy configured it posts nothing.
- **R19.** `_rex_server_stale_warning` names `rex-restart` as the remedy and no longer tells the operator to run `systemctl --user restart rex.service` by hand.
- **R20.** `docs/adr/0064-superlogical-rex-install.md` gains an amendment stating that the only restart dotfiles performs is `rex-restart`, run by the operator.
- **R21.** Each R item has a bats test that fails against master, with `rex` reached only through `_REX_BIN` and `tests/mocks/rex`, `systemctl`, `systemd-run` and `curl` only through seams, `/proc` only through `_PROC_ROOT`, `/sys/fs/cgroup` only through `_CGROUP_ROOT`, and the terminal check through a seam.
- **R22.** When stdin or stdout is not a terminal, the front end prints `rex-restart: needs a terminal to confirm; restarted nothing` and exits 4 before any `rex` call.
- **R23.** When `systemctl --user list-units 'rex-restart-*' --state=active` lists a unit, the front end prints `rex-restart: run <unit> is already pending; cancel it with systemctl --user stop <unit>` and exits 4; the worker holds `flock` on `${XDG_RUNTIME_DIR}/rex-restart.lock` on fd 8 for its whole run and, when the lock is held, exits 4 with `rex-restart: another run holds the lock; restarted nothing`.
- **R24.** A terminal-cgroup stray in state `T`, or whose comm is `tmux` or starts `tmux: `, or whose comm is `ssh-agent` or `gpg-agent`, makes the front end print `rex-restart: <session label> / <block id>: <comm> (<pid>) is stopped; resume or end it first`, `rex-restart: <session label> / <block id>: a tmux server runs inside rex.service; its sessions would die` or `rex-restart: <session label> / <block id>: <comm> (<pid>) runs inside rex.service; every shell using it would lose it; start it outside Rex first` respectively, and exit 4 before asking, with or without `--force`.
- **R25.** Every terminal-cgroup stray that R24 does not refuse is printed in the inventory as `waiting on: <comm> (<pid>)`.
- **R26.** Each worker poll re-lists sessions and blocks; a Claude pane or stray first seen after the front end ran that R4, R5 or R24 would refuse makes the worker report that message and exit 4 without calling `systemctl restart`.
- **R27.** On Linux, `.config/.zshrc.d/5_general.zsh` runs its keychain call as `<systemd-run> --user --scope --quiet --collect -- <keychain> --eval …`, with `<systemd-run>` from `${_OVERRIDE_SYSTEMD_RUN_BIN:-systemd-run}`, and falls back to the plain keychain call when that binary is absent or exits non-zero; the macOS branch is unchanged.
- **V1.** Before planning: on workstation, a Claude in a Rex pane that starts a background subagent reports `working` in `program_status` until the subagent finishes, as it does for a background shell.
- **V2.** Before planning: in a throwaway Rex session started with `repo-session`'s exact create argv (`zsh -ic 'claude --name … --remote-control; exec zsh'`), (a) a freshly started Claude, before its first turn, has a `program_status` record whose `owner.pid` is the pane's foreground `claude`, and a tool turn shows `working` then `done`; (b) that pane's `cgroup.procs` lists at least the shell's pid and otherwise only the foreground process, the `claude` descendant tree and `ssh-agent`/`gpg-agent`; (c) a `setsid -f sleep 300` started in a shell pane stays in that pane's cgroup, and its parent is recorded (the user manager or the rex server; the design does not depend on which); (d) a plain shell pane at its prompt has a `cgroup.procs` listing the shell's pid and nothing else but `ssh-agent`/`gpg-agent`; (e) with the operator's OK to restart workstation's `rex.service` (holding only the throwaway session), the session id and block id are the same before and after a restart.
- **V3.** Before planning: from a Rex pane, both `systemd-run --user --wait --pipe cat /proc/self/cgroup` and `systemd-run --user --scope --quiet --collect -- cat /proc/self/cgroup` print a non-empty `0::` path that does not contain `/rex.service/`; the second also prints its output to the pane, as the keychain `eval` needs.
- **V4.** Before merging: on workstation, `rex-restart --dry-run`, confirmed at the prompt, with one throwaway Claude pane running a background `sleep 60` logs that pane busy, reaches the dry-run line only after it turns `done`, exits 0, and delivers the result to ntfy.
- **V5.** After merging: `rex-restart`, confirmed at the prompt, on workstation with one throwaway Claude session restarts `rex.service` and verifies with exit 0; the same session, block and `--resume` uuid are back; a Rex.app client attached from the Studio reconnects to it with no operator action; and the resumed Claude's `--remote-control` is reachable from claude.ai.
- **V6.** After merging and the next reboot of each host: `cat /proc/$(pgrep -u "$USER" -x ssh-agent)/cgroup` names a path outside `rex.service`, and `ssh-add -l` lists the keys from both a Rex pane and a tmux pane.
- **N1.** Nothing in `setup_env.sh` (any `-t` workflow), `install_*` or doctor restarts or stops `rex.service`; only `rex-restart`'s worker does, after the operator confirms.
- **N2.** `rex-restart` never sends input, keys or signals to a pane and never kills a session.
- **N3.** `rex-restart` acts on the local host only; it never runs `ssh`.
- **N4.** No rollback or automatic retry after a restart.
- **N5.** The front end never starts a worker without a `y` typed on a terminal; its terminal seam is honoured only when `BATS_TEST_TMPDIR` is non-empty. A direct `--worker` call is a test and recovery entry point, not an access control, and is refused only inside rex.service.

## Amendments

- R27 -> On Linux, `.config/.zshrc.d/5_general.zsh` probes `<systemd-run> --user --scope --quiet --collect -- true` (stderr discarded), with `<systemd-run>` from `${_OVERRIDE_SYSTEMD_RUN_BIN:-systemd-run}`; when that binary is executable and the probe exits 0 it runs its keychain call as `<systemd-run> --user --scope --quiet --collect -- <keychain> --eval …` with keychain's stderr and exit status passed through as before, otherwise it makes the plain keychain call; the macOS branch is unchanged. — systemd-run --scope returns the child's exit status, so falling back on a non-zero exit re-ran keychain after its own failure (a second passphrase round) and hid its errors.
- R3 -> When `rex --autostart=false ls --json`, any `block ls` or `block call ... process` call or `client ls --json` exits non-zero or prints output of the wrong shape, or `rex.service`'s `ControlGroup` or a pane shell's `/proc/<pid>/stat` cannot be read, `rex-restart` prints `rex-restart: cannot list Rex sessions; restarted nothing`, never calls `systemctl restart`, and exits 4; the `ls` output's shape is a JSON object with a `sessions` key whose value is null or an array of objects. — the front end reads every one of these before asking; any of them failing leaves the inventory unknown, and an unknown inventory is refused rather than shown.
- R7 -> The inventory prints `<n> clients will disconnect: <names>` from `rex --autostart=false client ls --json`, counting only clients whose `connection_state` is `connected` and whose `info.kind` is not `cli`, each named by `info.label`, else `info.name`. — measured on claude 2026-12-23: the list includes the `client ls` call's own `cli` connection, which a restart does not disconnect from anything the operator uses.
- R11 -> A Claude pane is idle only when it has at least one `program_status` record whose owner is the pane's foreground `claude` (owner given as `{pid}` or a bare pid), and every record whose owner is that `claude`, or that carries no owner, has state `done`, `idle` or `error`; anything else, or no such record, makes it busy; records owned by another pid are not consulted. — the gate-V2 measurement saw two records from one owner in one call, so "the latest record" has no measured order; judging every record fails closed.
- R9 -> On confirmation the front end runs `systemd-run --user --unit=rex-restart-<run id> --collect --quiet -E PATH=<its PATH>` with the worker command `--worker --run <run id> --poll <s> --timeout <s> --verify <s> --log <path>`, each value resolved by the front end from its flags and environment and the log path made absolute against its working directory, passing `--force` and `--dry-run` through; it prints `rex-restart: started rex-restart-<run id>; result goes to ntfy and <log path>; cancel with systemctl --user stop rex-restart-<run id>` and exits 0; when the log directory cannot be created or `systemd-run` exits non-zero it prints `rex-restart: could not start the detached run; restarted nothing` and exits 6. — a relative log path resolved in the unit's own working directory, not the operator's; and a front end that cannot create the log directory would start a worker with nowhere to write.
- R10 -> The worker exits 4 with `rex-restart: worker is inside rex.service; restarted nothing`, calling neither `rex` nor `systemctl`, when the `0::` line of `${_PROC_ROOT:-/proc}/self/cgroup` contains `/rex.service/` or that file cannot be read; before waiting it re-runs the R2, R3 (without the client listing, which only the front end's inventory prints), R4, R5 and R24 checks itself, and on a later poll a session or block listing that fails makes the poll busy rather than refusing. — a later listing failure is unknown state, and unknown is busy (Design §3); the client list changes no decision in the worker.
- R13 -> The worker polls every `${REX_RESTART_POLL:-5}` seconds; after two consecutive polls with no busy pane it re-reads every pane and the main process's binary once more; when `rex.service` is not active it reports `rex-restart: rex.service is not running; nothing to restart` and exits 4, when the binary is no longer deleted it exits 0 with `rex-restart: rex.service already runs the installed build; nothing to do`, and otherwise it calls `systemctl --user restart rex.service` exactly once only if that pass finds no busy pane, else it resumes polling. — R2's split between not running and already current holds at the restart point too.
- R26 -> Each worker poll re-lists sessions and blocks; a Claude pane first seen after the worker's first poll that R4 or R5 would refuse, or a stray process first seen after it that R24 would refuse, on any pane, makes the worker report that message and exit 4 without calling `systemctl restart`; a pane present at the first poll that later has a `blocked` record is busy, not refused. — a known Claude asking for permission mid-turn is the normal case and must keep the run waiting, while a new tmux server or stopped process would still die unseen.
- R26 -> Each worker poll re-lists sessions and blocks; on every poll the R4 refusal applies to every Claude pane and the R24 refusal to every stray process, and a Claude pane first seen after the worker's first poll that R5 would refuse makes the worker report the R5 message and exit 4; a pane present at the first poll that later has a `blocked` record is busy, not refused; none of these refusals calls `systemctl restart`. — only the blocked refusal must be lifted for a known pane (a Claude asking for permission mid-turn is normal); a stray that turns stopped or a pane that loses its resume record mid-wait must still be refused, or the restart kills it unseen.
- R17 -> On verify failure, or when `systemctl --user restart` exits non-zero, or when the worker is stopped after the restart, the worker exits 5, printing `missing: <what>` per missing piece, for each missing Claude pane the shell-quoted command `cd -- <cwd> && claude --resume <uuid>` (without the `cd` part when its cwd is unknown, and `missing: <label> / <block>: resume uuid not valid` instead when the uuid is not a uuid), and, when `ActiveState` is `failed`, `systemctl --user reset-failed rex.service rex.socket && systemctl --user start rex.socket`. — the printed commands are pasted into a shell and their parts come from Rex, so each is quoted; a stop during verify must still report the restart that already happened.
- R18 -> The worker writes every line it prints to `${XDG_STATE_HOME:-~/.local/state}/rex-restart/<run id>.log` and posts its final result line, with the exit code, to `${NTFY_URL}/${NTFY_TOPIC}` with credentials on stdin via `curl -K -`, refusing a credential that contains a newline; when `NTFY_URL` is unset but any of `NTFY_TOPIC`, `NTFY_USER` or `NTFY_PASSWORD` is set it posts nothing and logs `rex-restart: ntfy not delivered: NTFY_URL not set`; with none of the four set it posts nothing and logs nothing. — V4 found workstation's config with a topic and credentials but no URL, and the result was dropped without a trace while the front end said it would go to ntfy.
- adds R28: Immediately before its one `systemctl --user restart rex.service`, the worker reads `systemctl --user show rex.service -p NeedDaemonReload`; unless that prints exactly `NeedDaemonReload=no` it runs `systemctl --user daemon-reload` and logs `rex-restart: unit file changed on disk; ran daemon-reload`; when the reload exits non-zero it logs `rex-restart: systemctl --user daemon-reload exited <n>; restarted nothing` and exits 4 without restarting. With `--dry-run` it neither reads nor reloads. — A live run on workstation after the 3642 to 3726 upgrade restarted under the old unit definition: `NeedDaemonReload=yes` stayed set after the restart.
- R5 -> For each block whose foreground program is `claude` and whose `program_status` holds, at inventory, a `blocked` record owned by that foreground `claude` (owner given as `{pid}` or a bare pid equal to its pid) or carrying no usable owner, `rex-restart` prints `rex-restart: <session label> / <block id>: Claude is waiting on you (<msg>); answer it first` and exits 4 before asking, with or without `--force`; a `blocked` record owned by another pid does not refuse. — operator decision 2026-12-23 ("Keep owner filter"): the same owner rule as R11, so a record left by a Claude that has exited cannot hold the restart off forever.
- R10 -> The worker exits 4 with `rex-restart: worker is inside rex.service; restarted nothing`, calling neither `rex` nor `systemctl`, when the `0::` line of `/proc/self/cgroup` (the `/proc` root replaced by `_REX_PROC_ROOT` only when `BATS_TEST_TMPDIR` is non-empty) contains `/rex.service/` or ends in `/rex.service`, or that file cannot be read; before waiting it re-runs the R2, R3 (without the client listing, which only the front end's inventory prints), R4, R5 and R24 checks itself, and on a later poll a session or block listing that fails makes the poll busy rather than refusing. — a process in rex.service's own cgroup (no sub-cgroup, so no trailing slash) is also killed by the restart, so it is refused too; the seam is named per tool and honoured only under bats, so production always reads the real /proc.
- R16 -> After the restart the worker polls `rex` only while `systemctl --user show rex.service -p ActiveState` reads `active`, and exits 0 within the verify window only when every session id is listed again, every recorded Claude pane that had a trusted resume record has a `claude` process in that block's terminal cgroup whose argv holds `--resume <that pane's uuid>`, and the main process does not run a deleted binary; a pane let through by `--force` is not checked and is logged as `manual resume: cd -- <cwd> && claude --name <session label> --remote-control`, with cwd and label shell-quoted and without the `cd` part when the cwd is unknown. — the line is pasted into a shell and its parts come from Rex, so it is quoted and uses `cd --` exactly as the R17 amendment does for the resume command.
- R21 -> Each R item that changes behaviour has a bats test that fails against master, with `rex` reached only through `_REX_BIN` and `tests/mocks/rex`, `systemctl`, `systemd-run` and `curl` only through seams, `/proc` only through `_REX_PROC_ROOT`, `/sys/fs/cgroup` only through `_CGROUP_ROOT`, and the terminal check through a seam; R20, a sentence in an ADR, is checked by the plan's acceptance `grep`, not by bats. — `tests/scripts/docs_inert_premise.bats` pins that no test reads a tracked `.md` outside `tests/`, the premise that lets pre-push skip the suite on a docs-only push, so a bats test of the ADR text would break it; the `/proc` seam is named per tool.
- R12 -> Any pane counts as busy while its terminal cgroup (`${_CGROUP_ROOT:-/sys/fs/cgroup}<ControlGroup of rex.service>/terminal-<block uuid>/cgroup.procs`, where `<block uuid>` is the block id without its `block:` prefix) lists a process that is neither the pane's shell nor in its foreground (the terminal's foreground process group, from field 8 of `/proc/<shell>/stat`, and every descendant of that group), and whose comm is not `ssh-agent`, `gpg-agent`, `tmux` or `tmux: …`, or while that `cgroup.procs` cannot be read; the process's parent is not consulted. — Rex names a block `block:<uuid>` and its terminal cgroup `terminal-<uuid>` (gate V3 evidence and the V4 live run); messages keep printing the full block id.
- R14 -> When `--timeout <seconds>` (default `${REX_RESTART_TIMEOUT:-43200}`) passes without a restart the worker reports `rex-restart: still busy after <n>s: <panes>; restarted nothing` and exits 3; SIGTERM before the restart, and SIGINT when bash delivers it, reports `rex-restart: cancelled; restarted nothing` and exits 130; neither calls `systemctl restart`. — measured 2026-12-24: in a loop of nothing but short `$(...)` calls bash 5.3.9 dropped 424 of 2,400 SIGINTs, sent to the shell alone or to its process group, and none of 2,400 SIGTERMs; the printed cancel, `systemctl --user stop`, sends SIGTERM
- R2 -> The front end goes on when `_rex_server_stale` succeeds or `_rr_unit_changed` does (the service is active and systemd reports `NeedDaemonReload=yes`, or a unit file or drop-in changed on disk after the service started), and prints `rex-restart: the unit file of rex.service changed after it started; a restart applies it` in the second case; otherwise it exits 4 with `rex-restart: rex.service is not running; nothing to restart` when the service is not active, exits 4 with `rex-restart: cannot read which binary rex.service runs; restarted nothing` when the binary link cannot be read, and exits 0 with `rex-restart: rex.service already runs the installed build; nothing to do` when it is current. The worker uses the same test before its wait and before its restart. — a changed unit file was reported as nothing to do on workstation on 2026-12-23, and an unreadable link as the installed build.

## Multi-Lens Review

Reviewed at commit: `5bb9e930` (round 1)

### Goal-Fit

Finding: R5 failed open: a Claude pane with no `program_status` record counted as idle, which is the case that kills an in-flight turn (a resumed Claude before its first report, or a build that stops reporting). V2 passed vacuously on workstation's empty inventory (`{"sessions": []}`). No "already current" precondition: a run with nothing to pick up still restarted and resumed every Claude. The R4 message overstated the loss ("would not come back"); a manual `claude --resume` recovers it. The tool is not on the critical path of today's restart: claude's only Rex session is a bare zsh pane, and all 7 Claudes are in tmux.
Assumption: with the fleet in Rex, every Claude pane is non-`working` for two consecutive polls within 1800 s often enough; if not, the tool mostly exits 3. Confirm by sampling `program_status` across a working day after migration.
Disposition: Addressed (confirmed by the operator, 2026-12-23: "Dispositions good") — no-record and wrong-owner records are busy (R11); V4 requires a busy throwaway pane; R2 adds the already-current exit; R4 reworded. Operator chose option 1 (detach) on 2026-12-23 and did not object to the listed revisions. The idle-window assumption stays open, measured after migration.

### Ergonomics

Finding: the operator's normal terminal on claude is a Rex pane, which R2 refused, so every run (2–3 a week per host) needed a non-Rex ssh shell held open for up to 30 min; SIGHUP was unhandled and the result printed to an unwatched shell. A `blocked` pane or a non-shell foreground program turned into a silent 30-min wait and exit 3. Exit 5 gave no next step. The restart's disconnection of Rex.app clients was unstated.
Assumption: Rex.app clients reconnect by themselves after `systemctl --user restart rex.service`. Confirm in V5 with a Studio client attached.
Disposition: Addressed (confirmed by the operator, 2026-12-23: "Dispositions good") — confirm-then-detach via `systemd-run --user` with the result to ntfy and a log (operator chose option 1); `blocked` refused before asking (R5); other foreground programs listed as `will not come back` (R6); exit 5 prints per-pane resume commands (R17); clients listed (R7); client reconnection added to V5.

### Risk

Finding: the inventory missed work inside rex.service that is not a pane's foreground (background jobs, a Ctrl-Z Claude, a tmux server forked from a pane), which `KillMode=mixed` SIGKILLs. The double-idle rule did not address the poll-to-SIGTERM race. Verify could pass with nothing behind it: `claude_live_pids` matches any Claude in the repo dir, and an empty inventory passes trivially. A start failure was unspecified, and verify's socket polling could push a crashing build past the start limit.
Assumption: Claude Code emits `working` for every in-flight turn in the production launch shapes (the `repo-session` create argv and the Rex-resumed `claude --resume`). Confirm with V2 and V5.
Disposition: Addressed (confirmed by the operator, 2026-12-23: "Dispositions good") — terminal-cgroup stray-process rule (R12); final re-check before restart, residual window named (R13, Design §4); per-block cgroup plus `--resume <uuid>` match (R16); verify reads `ActiveState` before polling, and on failure prints the recovery line (R16, R17).

### Round 2 (reviewed at `bc33f53b`)

All three lenses ran against the revised body.

**Goal-Fit.** Finding: the R12 stray rule as written makes the likeliest outcome a full wait then exit 3, because a daemon that reparents to `systemd --user` (keychain's `ssh-agent`, started by every interactive zsh) stays in the pane's cgroup and never turns idle; a Ctrl-Z Claude never clears either. Simpler path: a one-shot "restart now if idle" covers the stated problem with half the requirements. Worker exit codes have no programmatic reader (`--collect`). V3 could pass on empty output. A Claude reading the stale warning could run `rex-restart --yes` itself. Assumption: daemons start inside Rex panes after migration (evidence says yes).
Revision made: strays split by origin (R12, R25), stopped strays refused (R24); the one-shot alternative recorded as rejected by the operator's own choices (Design, top); V3 requires a non-empty path; `--yes` removed, a terminal required (R22, N5).
Disposition: Addressed (operator, 2026-12-23: "Dispositions good") — the revision listed above.
**Ergonomics.** Finding: the same R12 defect, measured on claude and workstation. The 1800 s timeout is sized for the old foreground wait; CI watchers and `/steward` keep a Claude `working` for hours. A second run races the first. The trigger is weak: 6 of 10 rex upgrades on claude came from unattended-upgrades, and nothing tells the operator a restart is due until `-t doctor` or `-t setup`. Assumption: a host reaches an all-Claude-idle moment within the timeout.
Revision made: default timeout 12 h with `--timeout` (R14); pending-run refusal and worker lock (R23). Not revised: the stale-build nudge (an ntfy when `rex.service` runs a deleted binary) is outside this spec.
Disposition: Addressed (operator, 2026-12-23: "Dispositions good") — the revision listed above.
**Risk.** Finding: the same R12 defect, recurring after every restart. The terminal cgroup lives under `/sys/fs/cgroup`, not `/proc`, and an unreadable `cgroup.procs` was unspecified. Two workers could restart twice, and the binary was not re-checked at the restart point. Over-engineering: the poll loop, timeout, cancel path, log and ntfy exist only for the wait. Assumption: a freshly started or resumed Claude publishes a `program_status` record before its first turn; if not, R11 makes every untouched Claude busy.
Revision made: `_CGROUP_ROOT` from `ControlGroup`, unreadable is busy (R12); binary re-checked in the final pass (R13); V2(a) measures the fresh-Claude record.
Disposition: Addressed (operator, 2026-12-23: "Dispositions good") — the revision listed above.
### Round 3 (reviewed at `104a729e`, Risk lens, scoped to the round-2 changes)

Finding: the round-2 rule "parent is the user manager = not busy" failed open: a `nohup` job started by a Claude's Bash tool reparents to the user manager too (measured: `nohup sleep 45 &` from a tmux pane, ppid 4729 `systemd --user`, cgroup the pane's scope), so it would be killed without consent, and over a 12 h wait new ones would be too. A tmux server forked from a Rex pane was listed as one stray while every Claude in it would die. N5 overclaimed: `--worker` needs no terminal, and an environment seam for the terminal check would let a pipe confirm. Polls did not re-list blocks, so a Claude pane opened during the wait skipped the refusals. V2(b) passed on an empty `cgroup.procs`. Assumption: the Rex server is not a child subreaper, so orphans in a pane reparent to `systemd --user`.
Revision made: strays classified by kind, parent not consulted: `ssh-agent`/`gpg-agent` will be killed, tmux and stopped refused, anything else waited on (R12, R24, R25); each poll re-lists and refuses what it would have refused at the prompt (R26); terminal seam honoured only under bats and N5 reworded; V2(b) requires the shell's pid; V2(c) records the parent, which the design no longer depends on.
Disposition: Addressed (operator, 2026-12-23: "Dispositions good") — the revision listed above.
### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

## External Review

### Round 1 (reviewed at `d7bf2fc3`)

Report: [round1.md](2026-12-22-rex-safe-restart-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | keychain runs under `systemd-run --user --scope` on Linux, so its agent lives outside `rex.service` (Design §6, R27); an agent stray in a Rex pane is refused, not killed (R24, R25); V3 covers the scope from a Rex pane, V6 the agent's cgroup and `ssh-add -l` after a reboot. Operator chose this fix (option 1) on 2026-12-23 over a systemd `ssh-agent.socket` and refuse-only. | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.2 | Fixed | Foreground defined as the terminal's foreground process group (field 8 of `/proc/<shell>/stat`) plus descendants (Design §1 step 3, R12); an Other pane's foreground is not waited on (R6); V2(d) measures a plain shell pane. | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.3 | Fixed | R11 is one predicate: the latest record whose `owner.pid` is the foreground `claude`; idle only on `done`, `idle` or `error`; other owners ignored. `error` is idle because the turn has ended. | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.4 | Fixed | The front end resolves every setting and passes `--poll`, `--timeout`, `--verify`, `--log` and `-E PATH=` (Design §1 step 6, R9); the worker reads no `REX_RESTART_*` variable. | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.5 | Fixed | The front end reuses `_rex_server_stale`; "not running" has its own message and exit 4 (R2). | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.6 | Fixed | `--force` panes are not verified and are logged as `manual resume: cd <cwd> && claude --name <name> --remote-control` (R16). | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.7 | Fixed | V2(e) compares session and block ids across a restart of workstation's `rex.service`, before planning, with the operator's OK. | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |
| F1.8 | Fixed | The comm allowlist now only selects refusals (agent, tmux); the taxonomy is refuse or wait, with no kill kind. | unjudged | accepted (operator, 2026-12-23: "Dispositions good") |

Stopped: reviewer recommended stopping in round 1

## Gate results

### V4 (2026-12-23, workstation, rex upgraded 1.1.0~alpha.3642 to 1.1.0~alpha.3726, branch feat/rex-safe-restart at 29bb5261, run from a `git archive` in `/tmp/rr-v4`)

Pass, after one finding.

- First attempt, before the upgrade: the server ran the installed build, so the front end
  printed `rex-restart: rex.service already runs the installed build; nothing to do` and
  exited 0 (R2), never reaching the wait. With the operator's OK, `rex` was upgraded to
  3726, which left `/proc/<MainPID>/exe` as `/usr/bin/rex (deleted)` with the service active.
- Run: a throwaway session `v4-busy` with `repo-session`'s create shape, its Claude told to
  run `sleep 60` with `run_in_background` and wait for it. At 25 s its `program_status` was
  `["working","working"]`. `printf 'y\n' | script -qec "bin/rex-restart --dry-run" /dev/null`:
  the inventory listed the pane (`state working`, trusted resume command), the stray
  `claude (7090) outside rex.service: unaffected` and `0 clients will disconnect`; after `y`
  the front end started `rex-restart-20261223T151912` and exited 0.
- Worker log: `1s: waiting on v4-busy / block:…`, `48s: nothing busy`,
  `dry run: would restart rex.service now`, `result: … (exit 0)`. The unit ended
  `Result=success`, `ExecMainStatus=0`, 55 s wall clock. The pane ended `["done"]`.
- ntfy: reading the topic back (`json?poll=1&since=15m`) shows the message
  `rex-restart: result: dry run: would restart rex.service now (exit 0)`.
- **Finding.** The first run (20261223T151655) delivered nothing: workstation's
  `config/local.sh` sets `NTFY_TOPIC`, `NTFY_USER` and `NTFY_PASSWORD` but no `NTFY_URL`, and
  `_rr_notify` exits 0 without a log note when `NTFY_URL` is empty, although the front end
  had printed "result goes to ntfy". The passing run used a temporary copy of the config
  with `NTFY_URL` added, deleted afterwards. The silent skip is fixed on this branch: see
  the R18 amendment.

### V3 (2026-12-23, workstation, rex 1.1.0~alpha.3642, systemd user manager)

Pass. A throwaway Rex session ran, inside its pane, `cat /proc/self/cgroup`, then
`systemd-run --user --wait --pipe --quiet cat /proc/self/cgroup`, then
`systemd-run --user --scope --quiet --collect -- cat /proc/self/cgroup`:

- pane (positive control): `0::/user.slice/user-1000.slice/user@1000.service/app.slice/rex.service/terminal-01a2a0b6-…`
- transient unit: `0::/…/app.slice/run-p2279573-i6494001.service`, rc 0
- scope: `0::/…/app.slice/run-p2279579-i6494002.scope`, rc 0, output printed to the pane

### V2 (2026-12-23, workstation, rex 1.1.0~alpha.3642)

(a), (b), (c) and (d) pass; (e) is recorded below.

- **(a)** A throwaway session created with `repo-session`'s exact argv (`zsh -ic 'claude
  --name "$(basename "$PWD")" --remote-control; exec zsh'`, in `~/git-repos/personal/dotfiles`):
  at 3, 8 and 15 s, with no turn taken, `program_status` held one record
  `{"state":"idle","owner":2282632}` and the pane's foreground was `claude` pid 2282632.
  So a fresh Claude reports before its first turn, and `idle` does occur (the
  Measurements table never saw it). The tool turn is covered by V1's probe, which used
  the same argv plus a starting prompt after `--`: `working` from 3 s, `done` at the end,
  owner the foreground `claude`. A turn can carry two records from the same owner at
  once, so "the latest record" in R11 must be well defined when a status call returns
  several.
- **(b)** That pane's `cgroup.procs`: `zsh` (parent the rex server, 1084815), `claude`
  (parent that zsh) and four `node-MainThread` children of `claude`. Nothing else;
  keychain reused the existing agent (pid 6812, outside Rex).
- **(c)** In a shell pane started as `zsh -ic "setsid -f sleep 300; exec zsh"`, the
  `sleep` stayed in the pane's `terminal-<block>` cgroup with parent 3735, the user
  manager, not the rex server. Rex is not a child subreaper.
- **(d)** That shell pane's `cgroup.procs` held the shell (`zsh`, 2280181) and the probe's
  own `sleep`, nothing else; `program_status` was `{"records":[]}` and the foreground was
  `zsh`.

### V2(e) (2026-12-23, workstation, rex 1.1.0~alpha.3642)

Ids: pass. Resume: blocked by ai-config R12 (backend spec), not by this design.

- With one throwaway Claude session, `systemctl --user restart rex.service` (MainPID
  1084815 → 2303871, rc 0): the session id and block id were identical before and after.
  So were both in a second run with two sessions (MainPID 2305990 → 2312114).
- Neither run resumed a Claude: each pane came back as a bare `-zsh`, because
  `program_resume_records` was `[]` before the restart, both for a Claude that had never
  taken a turn (state `idle`) and for one that had (state `done`).
- Two causes, both outside this spec:
  - workstation had no `~/.config/rex/init.lua` link, because `setup_user` had not run
    there since dotfiles#566. It was linked by hand for the second run (`rex config
    check` then listed the `claude --resume <uuid>` rule), and records were still empty;
  - the production hook `~/.claude/hooks/rex-session-start.sh` reads and discards its
    stdin (`cat > /dev/null`) and runs `rex __internal session-start … < /dev/null`, so
    Rex never receives the Claude `session_id` it records a resume from. V8 passed only
    because its probe used a scratch hook that forwarded `session_id`. The fix is
    ai-config R12 of `2026-12-22-rex-session-backend-design.md`, not yet shipped.
- R12 shipped as ai-config#425 (merged 2026-12-23, d82310a1). Before merge, its hook was run on workstation as a throwaway session's SessionStart hook: a trusted record `claude --resume 6364da39-…`, and after a `rex.service` restart the same block ran `claude --resume 6364da39-…` (`program_status` `idle`, owner the resumed pid).
- Until R12 shipped, R4 refused every Claude pane (no trusted resume record), which is the
  intended fail-closed behaviour. The R12 hook change is therefore a precondition for
  `rex-restart` doing anything useful, and for the cutover keeping any resume at all.
- The second run's two Claude panes also showed each Claude's MCP servers
  (`firecrawl-mcp`, `context7-mcp`, `exa-mcp-server`, context-mode `server.mjs`) as
  children of `claude` in the pane's cgroup: in its foreground, so not strays (R12).

### V1 (2026-12-23, workstation, rex 1.1.0~alpha.3642, Claude Code current)

Pass. Same argv as V2(a), plus `--allowedTools "Bash(sleep 45)" -- "<prompt>"`, asking for
one background subagent (`run_in_background: true`) that runs `sleep 45`, and an immediate
reply. `program_status` (owner the foreground `claude`, 2289669) read `working` from 3 s
through 61 s and `done` at 67 s with msg `background subagent finished sleep 45, replied
done`. A background subagent keeps the pane `working`, as a background shell does.

## Spec alignment (2026-12-23)

- spec: docs/superpowers/specs/2026-12-22-rex-safe-restart-design.md
- anchor: 5f6b9a4b86a1987fb114361757a9e7442b5d316b
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R23, R24, R25, R26, R27, R28
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |

### Reviewed

- none

### Verifications

- V1: Pass (2026-12-23, workstation): background subagent kept program_status working 3-61 s, done at 67 s; spec Gate results V1.
- V2: (a)-(d) pass (2026-12-23, workstation); (e) ids identical across two rex.service restarts, resume blocked until ai-config R12 shipped (ai-config#425), then a throwaway restart resumed the same --resume uuid; spec Gate results V2 and V2(e).
- V3: Pass (2026-12-23, workstation): transient unit and scope both printed 0:: paths under app.slice outside rex.service, scope output shown in the pane; spec Gate results V3.
- V4: Pass after one finding (2026-12-23, workstation, branch at 29bb5261): dry run logged v4-busy busy, reached the dry-run line at 48 s, exit 0, ntfy message read back; missing-NTFY_URL silent skip fixed per the R18 amendment; spec Gate results V4.
- V5: no evidence recorded
- V6: no evidence recorded

## Measurement: dropped SIGINT (2026-12-24)

Evidence for the R14 amendment. bash 5.3.9 on `claude`; a script with `trap 'exit 130' INT TERM`
runs one command in a loop for 2 s and gets one signal at a random moment within its first
100 ms. "Lost" means that the loop ran to its end. 600 runs per cell, 20 at a time on 16 CPUs.

| Command in the loop | SIGINT to the group | SIGINT to the shell alone | SIGTERM, either way |
| ------------------- | ------------------- | ------------------------- | ------------------- |
| `x=$(:)`            | 135                 | 128                       | 0                   |
| `x=$(/bin/true)`    | 82                  | 79                        | 0                   |
| `x=$(sleep 0.05)`   | 0                   | 2                         | 0                   |
| `/bin/true`         | 0                   | 0                         | 0                   |

A terminal's Ctrl-C is the group case. A trap that only sets a flag loses the signal too: 20 of 400
with `x=$(:)`.
