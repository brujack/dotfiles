# Rex as the Claude Code session backend, replacing tmux

- **Date:** 2026-12-22
- **Status:** Approved; gates V1, V2, V7 and V8 run before PR1 is planned
- **Supersedes (on PR2):** the tmux half of ADR-0059. Its LAN routing decision stays.
- **Approved:** 2026-12-22

## Problem

Every Claude Code session runs in a tmux session on `claude` (7 repos) or `workstation`
(`terraform_ansible/ansible`), created by `bin/repo-session` and kept alive by
`repo-sessions.service` (ADR-0059). The Macs reach them through per-machine Warp launch configs
(`.warp/launch_configurations/{studio,laptop,reception}.yaml`), each tab running
`ssh -t <host> .local/bin/repo-session <dir>`, which attaches or recreates the session.

The operator lives in the terminal and wants Rex (Rex.app as the front end, the Rex server on
`claude` and `workstation` as the back end) in place of Warp+tmux for Claude Code sessions, with
the same "reconnect, or recreate if missing" behaviour. Non-Claude terminal work stays in Warp.
Transport is ssh only (operator, 2026-12-22): no Tailscale or plain-HTTP listener.

What tmux does not give today, and Rex does: a server restart restores sessions, tabs and panes,
and resumes Claude Code in the same conversation when the program reports itself (Rex docs,
Session Restore). tmux loses every session on reboot; `repo-sessions.service` recreates them with
fresh conversations.

## Measurements (2026-12-22)

| Fact                                                         | How measured                                                                      | Result                                                                                                                                                                                                |
| ------------------------------------------------------------ | --------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Rex server on both hosts                                     | `rex version`, `systemctl --user cat rex.service`, `loginctl show-user -p Linger` | rex 1.0.2-snapshot.3117; user `rex.service` (`rex server run --log-format text`, `WantedBy=default.target`); claude: service active; workstation: socket active, service inactive; Linger=yes on both |
| tmux sessions today                                          | `tmux ls`                                                                         | claude: ai-config, ai-devops, dotfiles, etch-cli, etch-config, math, math-proofs; workstation: ansible                                                                                                |
| Mac app reaches a host over ssh                              | `pgrep -fl` on the studio                                                         | Rex.app runs `rex __internal ssh-tunnel ssh://bruce@claude` today                                                                                                                                     |
| Mac has no separate `rex` CLI                                | `find /Applications/Rex.app/Contents` on the studio                               | only `MacOS/Rex` (GUI); no CLI on PATH                                                                                                                                                                |
| Host declaration in config                                   | Rex Lua reference                                                                 | `rex.host{ label = ..., endpoints = { ... } }`, configuration file only                                                                                                                               |
| Client action can run a local command and reach a host's API | Rex Lua reference                                                                 | `rex.exec` runs on the machine whose file defines it (the Mac for Rex.app); `rex.server(label)` returns that host's `session`/`block` API                                                             |
| Claude resume rule                                           | `rex config check -vv` on claude                                                  | built-in `claude` rule, `claude --resume <uuid>`, 44 flags kept, 12 dropped; the list is not printed, so `--name`/`--remote-control` membership is unknown                                            |
| Claude resume needs a SessionStart hook report               | Rex docs, Session Restore                                                         | "Resuming Claude Code needs the hook that `rex skill setup` installs"                                                                                                                                 |
| ai-config's hook withholds Claude's payload                  | `~/.claude/hooks/rex-session-start.sh`                                            | drains stdin and runs `rex __internal session-start` with `/dev/null`                                                                                                                                 |
| `rex skill setup` conflicts with ai-config's pinned skill    | `rex skill setup --agent claude --dry-run`                                        | `skill conflict ~/.claude/skills/rex`, `Error: could not finish for Claude Code`                                                                                                                      |
| ssh transport crypto                                         | Rex docs, Post-quantum                                                            | `ssh://` runs the system `ssh` with the user's config, so dotfiles' `Host *` `KexAlgorithms` (ADR-0067) applies; Apple's `crypto.conf` would otherwise put `ecdh-sha2-nistp256` first                 |

Population: the two Linux hosts and the studio, measured directly. laptop and reception were not
measured; reception reaches `claude` only through the Cloudflare route, which Rex has never used.

## Design


Round 1 of review (below) changed four things: a repo is identified by a running Claude process,
not a session label (labels are not unique: two `rex new probe-dup-7f3` calls on claude made two
sessions with one label, 2026-12-22); the boot unit creates nothing on a Rex host; the client
action reuses Rex.app's own authenticated connection instead of a second ssh; and gates (V1, V2, V7, V8) must
pass before PR1 is planned.

### 0. Gates before PR1 is planned

- **Resume probe (V1).** In a Rex pane on claude running a real `claude --name <dir> --remote-control`,
  with the ai-config wrapper changed to forward Claude's SessionStart payload, read
  `rex block call -b <pane> program_resume_records`. A record with `"trusted": true` and
  `command` `claude --resume <uuid> --name <dir> --remote-control` proves the hook path. The
  probe also records which payload fields Rex needs. An empty list stops the design at Design 5.
- **Reception route probe (V2).** On reception, add host `ssh://claude` in Rex.app and confirm
  it connects through cloudflared → bastion → workstation → claude, answering the workstation
  password in Rex.app's prompt if one appears, and that it lists the host's sessions.
  `REPO_SESSION_BACKEND` is keyed by the server host, so a failure blocks flipping `claude` (and
  `workstation`) for every Mac until the route works: no client keeps tmux on a `rex` host.
- **Restore probe (V8).** On workstation (no Rex sessions today), create one Rex session running
  `claude --name restore-probe` in a scratch directory, then restart `rex.service` with no Rex.app
  client connected. Poll `rex --autostart=false ls --json` from the moment the socket accepts and
  record whether the first answer already lists the session, and whether the resumed `claude`
  appears in `/proc` with no client attached. An incomplete first listing or a Claude that starts
  only when a client wakes its terminal stops the design before PR1 is planned.
- **Remote action probe (V7).** A throwaway Lua action in Rex.app on the studio creates a session
  on claude through `rex.server("claude").call("session.create", ...)` with a shell block running a
  command. Failure means the `repo-sessions` action is redesigned before PR1 is planned.

### 1. Per-host backend switch and cutover (`config/repo-sessions.sh`)

`REPO_SESSION_BACKEND`, keyed by `hostname -s`, values `tmux` or `rex`, default `tmux`. PR1 ships
both hosts on `tmux`. The operator flips one host per commit; that same commit removes that host's
Claude tabs (`ssh -t <host> .local/bin/repo-session ...`) from the three Warp launch configs
(operator, 2026-12-22). A bats test fails when a Warp launch config still attaches to a host whose
backend is `rex`. Rollback is the same commit reverted, preceded by a reverse cutover: when the host's Claudes
are idle, `rex --autostart=false kill <session_id>` each repo's session on that host (by the
`session_id` from `ls --json`, since labels are not unique) and close any `repo-sessions-run`
session in the same step, so the tmux path finds no
live Claude and creates one (external review F2.1).

**Cutover, per host, after the flip commit is pulled on that host** (round 2: without it the tmux
Claudes stay live, so nothing moves to Rex):

1. When each repo's Claude is idle (no gate, push or background task in flight), run
   `tmux kill-session -t =<name>` for each listed repo and wait until no live Claude remains
   outside Rex (doctor's WARN clears). This ends those conversations; Rex starts fresh ones (a
   conversation can still be reopened by hand with `claude --resume`).

2. Run the `repo-sessions` action from a Mac, or `repo-session --detached --all` on the host.
3. V3.

The same idle precondition applies to every later `systemctl --user restart rex.service`
(including the stale-binary remedy after a Rex package upgrade): Rex restores the sessions and
resumes Claude, but in-flight work in each Claude is lost.

Doctor WARNs, on a `rex` host, for each live Claude that does not run under the Rex server, so a
skipped step 1 is reported rather than silent.

### 2. Identity: a running Claude process, not a label

A repo `<dir>`, with name `<name>` = the last path component of `<dir>` (`ansible` for
`terraform_ansible/ansible`), is **live** when a process whose `argv[0]` basename is `claude` either
has `--name` followed by exactly `<name>` as two adjacent elements of its command line, or has a
working directory equal to `<abs dir>` = `${HOME}/git-repos/personal/<dir>` or starting with
`<abs dir>/` (a sibling worktree such as `dotfiles-wt-x` is not below `dotfiles`) (read from `/proc/<pid>/cmdline` and
`/proc/<pid>/cwd`, seam `_PROC_ROOT`). Both arms are kept because nothing measured shows whether
Claude Code's `EnterWorktree` moves the process's working directory (round 2): `--name` catches a
session that moved, the directory arm catches one started by hand without `--name`. This holds
whichever backend started it, and it is checked on **both** backends before anything is created,
so a rollback or a flip back to `tmux` while Rex still holds the Claudes creates no second one
(external review F1.1). This is what stops a second Claude in one checkout (N2).

Measured on claude (round 2, 2026-12-22): exactly 7 processes with `argv[0]` basename `claude`,
each with working directory `~/git-repos/personal/<repo>`; a Bash child in a worktree did not move
its Claude process's directory; context-mode children run as `node`.

### 3. `bin/repo-session` Rex backend

- Every `rex` call passes `--autostart=false`, so `repo-session` never starts an unmanaged server.
- One lock covers the whole run (every repo of `--all`), so a run with several slow creates can
  hold it longer than another caller's wait and that caller exits 7; this is intended. The lock fd
  is opened only for the locked section and closed before any `tmux` or `rex` call, so no long-lived
  child inherits it; a lock file that cannot be opened (for example an unset `XDG_RUNTIME_DIR`)
  prints `repo-session: cannot open the lock file <path>` and exits 7 too.
- The live check, the create and branch 3's post-create wait run under
  `flock -w ${REPO_SESSION_LOCK_WAIT:-120} -E 7` on `${XDG_RUNTIME_DIR}/repo-session.lock` (seams
  `_REPO_SESSION_LOCK`, `_FLOCK_BIN`; macOS ships no `flock(1)`, measured on the studio, so macOS CI
  reaches it only through the seam). A caller that cannot take the lock in time prints
  `repo-session: another repo-session run holds the lock on <host>; rerun shortly` and exits 7.
  The interactive tmux path never holds the lock while attached: it takes the lock only for its
  live check and a `new-session -d`, releases it, then attaches.
  A created Claude appears in `/proc` 650 to 1200 ms after `rex new` returns (measured on claude,
  3 runs, 2026-12-22).
- **detached, one `<dir>`** (external review round 2 removed the "add a tab to an existing
  labelled session" branch: whether a labelled session's pane is resuming or dead cannot be told
  from the clock, and every bounded wait either broke N2 or stalled):
  1. Live → do nothing, exit 0 for this repo.
  2. Not live, and `rex ls --json` lists a session labelled `<name>` → create nothing; print
     `repo-session: <name>: Rex session exists without a running Claude; start claude in it or close it, then rerun`;
     this repo fails (exit 1).
  3. Not live, no such session → `rex new <name> -c <abs dir> --json -- zsh -ic '<claude command>'`,
     then poll the live check every 0.2 s for up to `REPO_SESSION_LIVE_WAIT` seconds (default 30),
     printing `repo-session: waiting for <name> to start`; still not live → this repo fails
     (exit 1) and the new session is left for the operator to inspect.
  4. `rex ls` fails or prints something that is not a JSON object whose `sessions` is an array or
     null (the schema allows null; an empty server printed `{"sessions": []}`, measured on
     workstation, rex 1.0.2-snapshot.3117) → create nothing, print `repo-session: cannot list Rex sessions on <host>; created nothing`, exit 6.
  `<abs dir>` is `${HOME}/git-repos/personal/<dir>`, as the tmux path passes today. The claude
  command is today's: `claude --name "$(basename "$PWD")" --remote-control; exec zsh`. A
  just-created session is already listed, so branch 2 is what stops a second caller creating a
  duplicate; branch 3's post-create wait keeps that second caller from a false branch-2 failure and
  gives the first caller an honest exit status.
- **`--detached --all --boot`** (the unit's command): on a `rex` host, create nothing, print
  `repo-session: <host> runs Rex; Rex restores sessions, run the repo-sessions action to recreate`,
  exit 0 (operator, 2026-12-22). On a `tmux` host `--boot` changes nothing.
- **interactive** (`repo-session <dir>`) on a `rex` host: exit 4, create nothing, print
  `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`.
- **`--all` exit status:** the existing exit 3 (session list unreadable) and R1's exit 5 come
  first, as before any repo runs, and exit 7 when the lock cannot be taken; then exit 6 when any
  repo hit the `rex ls` failure, else 1 when any repo failed otherwise, else 0, so the caller can tell "created nothing, Rex unreachable" from an
  ordinary failure.
- **tmux, detached:** unchanged, except that the live check runs first: a live repo gets no tmux
  session. No post-create wait (tmux starts the program before `new-session -d` returns).
- **tmux, interactive** (`repo-session <dir>`): when tmux session `=<name>` exists, attach. Else,
  when the repo is live (a Claude outside tmux, such as one Rex still runs), create nothing, print
  `repo-session: <name> already has a running Claude (pid <pid>, cgroup <cgroup>); not starting a second one`,
  and exit 8. Else create it detached under the lock, then attach.
- Seams: `_REX_BIN` (default `rex`), `tests/mocks/rex` recording calls and answering `ls` from a
  fixture or failing on request.

### 4. `repo-sessions.service`

`ExecStart` becomes `repo-session --detached --all --boot`; `After=rex.service rex.socket` is not
added, because the unit creates nothing on a Rex host.

### 5. Claude resume hook (ai-config)

`rex-session-start.sh` forwards to `rex __internal session-start` only the payload fields V1
shows Rex needs (a subset of `session_id`, `cwd`, `transcript_path`), and still prints only its own
fixed note or caveat into the session context. The ai-config owning session is messaged first.

### 6. Rex config managed by dotfiles

- `config/rex/init.lua` → `~/.config/rex/init.lua` on every `HAS_DEVTOOLS` machine:
  `resume.trust.claude.dir` = `~/git-repos/personal`, `--remote-control` kept, `--name` kept with one
  value, and `clients.lua` loaded only when it exists. `setup_user` WARNs when `rex config check`
  exits non-zero.
- `config/rex/clients.lua` → `~/.config/rex/clients.lua` only on `REX_CLIENT_HOSTS`
  (`studio studio-1 laptop laptop-1 reception reception-1`). It declares hosts `claude`
  (`ssh://claude`) and `workstation` (`ssh://workstation`), and the action `repo-sessions`. Rex has
  no call that runs a command on a host out of band (round 2: `rex api list` on claude), so for
  each declared host the action calls `session.create` through `rex.server(<label>).call`, the
  connection Rex.app has already authenticated, creating a session labelled `repo-sessions-run`
  whose one window runs `${HOME}/.local/bin/repo-session --detached --all` (absolute: the block's
  starting directory is not fixed by `session.create`) and stays open after it exits.
  Its output and exit status show in that window in Rex.app; the operator closes it. It never
  starts its own `ssh`. `repo-sessions-run` sessions hold no Claude, so the live check never counts
  them; doctor WARNs when any is still open, since Rex restore would keep it.
- A host the operator added in Rex.app by hand with the same target (the studio has
  `ssh://bruce@claude`) is removed once, by hand, when `clients.lua` first lands; doctor names it.

### 7. Doctor

- **Every host with a `REPO_SESSIONS` entry:** WARN naming each repo with more than one live Claude.
- **Rex host:** FAIL when both `rex.service` and `rex.socket` are inactive, or linger is off; FAIL
  when `rex --autostart=false ls --json` fails; WARN naming each listed repo that is not live
  (Design 2), each repo with more than one live Claude process, each live Claude that does not run
  in the `rex.service` user cgroup (a skipped cutover), and each open `repo-sessions-run` session.
- **`REX_CLIENT_HOSTS` Mac:** FAIL when `~/.config/rex/clients.lua` is not this repo's link.

### 8. Retirement (PR2, after the soak)

Remove the tmux backend, `REPO_SESSION_BACKEND`, `--boot`'s tmux arm, `tests/mocks/tmux` and the
tmux tests; mark ADR-0059's session half superseded by a new ADR. Whether `.tmux.conf` and the
tmux package stay is decided then. Fallback until then, and accepted (operator, 2026-12-22): a host
Rex.app cannot reach is flipped back to `tmux` after the reverse cutover in Design 1; Rex has no `attach` and the Macs have no Rex CLI.

## Requirements

- **R1.** `[PR1]` `config/repo-sessions.sh` defines `REPO_SESSION_BACKEND` keyed by `hostname -s`, values `tmux` or `rex`, shipping `[claude]=tmux [workstation]=tmux`; a host with no entry uses `tmux`; any other value makes `repo-session` exit 5 with `repo-session: unknown backend '<value>' for <host>`.
- **R2.** `[PR1]` A repo `<dir>` (name `<name>` = its last path component, `<abs dir>` = `${HOME}/git-repos/personal/<dir>`) is live when a process with `argv[0]` basename `claude` has `--name` and `<name>` as two adjacent elements of `/proc/<pid>/cmdline`, or a `/proc/<pid>/cwd` equal to `<abs dir>` or starting with `<abs dir>/`, read under the seam `_PROC_ROOT`; on either backend, `repo-session --detached <dir>` and `--detached --all` create nothing for a live repo and count it as success; interactive `repo-session <dir>` on a `tmux` host attaches when tmux session `=<name>` exists, and otherwise, for a live repo, creates nothing, prints `repo-session: <name> already has a running Claude (pid <pid>, cgroup <cgroup>); not starting a second one` and exits 8; whichever backend started the process.
- **R3.** `[PR1]` On a `rex` host, for a repo that is not live: when `rex --autostart=false ls --json` lists a session labelled `<name>`, `repo-session --detached <dir>` creates nothing, prints `repo-session: <name>: Rex session exists without a running Claude; start claude in it or close it, then rerun`, and fails that repo with exit 1; otherwise it runs `rex --autostart=false new <name> -c ${HOME}/git-repos/personal/<dir> --json -- zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'`. No path adds a tab to an existing session.
- **R4.** `[PR1]` On a `rex` host, when `rex ls` exits non-zero or its output is not a JSON object whose `sessions` is an array or null (null meaning no sessions), `repo-session --detached` creates nothing, prints `repo-session: cannot list Rex sessions on <host>; created nothing`, and exits 6; `--detached --all` keeps the existing exit 3 and R1's exit 5 before any repo runs, and exit 7 when the lock cannot be taken or its file cannot be opened, then exits 6 when any repo hit this, else 1 when any repo failed otherwise, else 0.
- **R5.** `[PR1]` Every `rex` invocation in `repo-session` and doctor passes `--autostart=false`; the live check, the create and the post-create wait run under `flock -w ${REPO_SESSION_LOCK_WAIT:-120} -E 7` on `${XDG_RUNTIME_DIR}/repo-session.lock` (seams `_REPO_SESSION_LOCK`, `_FLOCK_BIN`), and a caller that cannot take it prints `repo-session: another repo-session run holds the lock on <host>; rerun shortly` and exits 7; after a `rex new` it prints `repo-session: waiting for <name> to start` and polls the live check every 0.2 s for up to `REPO_SESSION_LIVE_WAIT` seconds (default 30), failing that repo with exit 1 if it never becomes live; the interactive tmux path releases the lock before attaching.
- **R6.** `[PR1]` `repo-session --detached --all --boot` on a `rex` host creates nothing, prints `repo-session: <host> runs Rex; Rex restores sessions, run the repo-sessions action to recreate`, and exits 0; on a `tmux` host it behaves as `--detached --all`; `repo-sessions.service`'s `ExecStart` is `repo-session --detached --all --boot`.
- **R7.** `[PR1]` On a `rex` host, `repo-session <dir>` without `--detached` exits 4, creates nothing, and prints `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`; on a `tmux` host interactive `repo-session <dir>` follows R2 and R5.
- **R8.** `[PR1]` A bats test, run against a fixture backend map with a host set to `rex` (seam `REPO_SESSIONS_FILE`), fails when a `.warp/launch_configurations/*.yaml` contains `ssh -t <host> .local/bin/repo-session` for that host; the same check runs against the shipped `config/repo-sessions.sh`.
- **R9.** `[PR1]` `config/rex/init.lua` sets `resume.trust.claude.dir` to `~/git-repos/personal`, keeps `--remote-control`, keeps `--name` with one value, and loads `clients.lua` only when it exists; `setup_user` links it to `~/.config/rex/init.lua` on every `HAS_DEVTOOLS` machine and WARNs when `rex config check` exits non-zero.
- **R10.** `[PR1]` `config/rex/clients.lua` declares hosts `claude` (`ssh://claude`) and `workstation` (`ssh://workstation`) and an action `repo-sessions` that, for each host, calls `session.create` through `rex.server(<label>).call` to create a session labelled `repo-sessions-run` whose one window runs `${HOME}/.local/bin/repo-session --detached --all` and stays open after it exits; the action never runs its own `ssh`; `setup_user` links `clients.lua` only on `studio studio-1 laptop laptop-1 reception reception-1`.
- **R11.** `[PR1]` Doctor on every host with a `REPO_SESSIONS` entry: WARN naming each repo with more than one live Claude. On a `rex` host: FAIL when both `rex.service` and `rex.socket` are inactive, when linger is off, or when `rex --autostart=false ls --json` fails; WARN naming each listed repo that is not live, each live Claude that is not in the `rex.service` user cgroup, and each open `repo-sessions-run` session. On a `REX_CLIENT_HOSTS` Mac: FAIL when `~/.config/rex/clients.lua` is not this repo's link.
- **R12.** `[ai-config]` `rex-session-start.sh` forwards to `rex __internal session-start` on stdin only the SessionStart payload fields V1 shows Rex needs, and still prints only its fixed note or caveat into the session context.
- **R13.** `[PR2]` The tmux backend, `REPO_SESSION_BACKEND`, `tests/mocks/tmux` and the tmux-path tests are removed, and a new ADR supersedes ADR-0059's session half.
- **R14.** `[PR1]` Each PR1 R item has a bats test that fails against master, with `rex` reached only through `_REX_BIN` and `tests/mocks/rex`, `/proc` only through `_PROC_ROOT`, and a test where `rex ls` fails; every test that runs `bin/repo-session`, new or existing, sets `_PROC_ROOT` to a fixture in `setup()`, and `flock` is reached only through `_FLOCK_BIN`; `tests/mocks/rex` has a fixture where `ls` prints `{"sessions": null}` and a test that the repo is then created.
- **R15.** `[PR1]` `_rex_server_stale_warning`'s text says a restart keeps Rex's sessions and resumes Claude but loses in-flight work in each Claude, and still names `systemctl --user restart rex.service`.
- **V1.** Before PR1 is planned: in a Rex pane on claude running `claude --name <dir> --remote-control` with the payload-forwarding wrapper, `program_resume_records` holds a record with `"trusted": true` and `command` `claude --resume <uuid> --name <dir> --remote-control`; the forwarded fields Rex needed are recorded.
- **V2.** Before PR1 is planned: on reception, Rex.app connects to `ssh://claude` through cloudflared, the bastion and workstation, and lists claude's sessions; a failure blocks flipping `claude` and `workstation` for every Mac.
- **V3.** After the cutover on claude (Design 1): exactly 7 repos are live, one `claude` process each, and every one of those processes is in the `rex.service` user cgroup (none under tmux); a second `repo-session --detached --all` leaves the same 7 processes and creates no session.
- **V4.** After `systemctl --user restart rex.service` on claude: the same 7 conversations are back (same `--resume` uuids in `program_resume_records`), with no extra sessions; record the time from the restart to the last resumed `claude` appearing in `/proc`.
- **V5.** From reception, studio and laptop: after killing one repo's Rex session, the `repo-sessions` action brings that repo back to live under the Rex server, leaves the other 6 processes unchanged, and shows the bootstrap's output and exit status in its `repo-sessions-run` window.
- **V6.** For a Rex.app connection to claude from a Mac, claude's `sshd` debug log for that connection records a hybrid post-quantum `kex: algorithm` (such as `mlkem768x25519-sha256`).
- **V7.** Before PR1 is planned: a throwaway Lua action in Rex.app on the studio calls `session.create` through `rex.server("claude").call` with a `com.superlogical.terminal.shell` block running `${HOME}/.local/bin/repo-session --help` from an unspecified starting directory and `exit.on_completion` false, and claude then lists that session with its window open; the probe session is then closed.
- **V8.** Before PR1 is planned: on workstation, a Rex session running `claude --name restore-probe` in a scratch directory survives `systemctl --user restart rex.service` with no Rex.app client connected; the first `rex --autostart=false ls --json` answer after the socket accepts lists it, and the resumed `claude` appears in `/proc` with no client attached; the probe session is then closed.
- **N1.** No Rex network listener (Tailscale, tailnet, plain HTTP, VPN): ssh is the only transport.
- **N2.** Never two live Claude processes for one repo directory.
- **N3.** No change to non-Claude Warp tabs or to Warp itself.
- **N4.** `rex skill setup` is never run; ai-config's pinned rex skill stays.
- **N5.** No change to ADR-0059's LAN routing (`.ssh/config` host-key pinning and the Cloudflare route).
- **N6.** The client action never runs its own `ssh`.

## Multi-Lens Review

Reviewed at commit: `0819034d`

### Goal-Fit

Finding: worth building; the "alive" check asked whether a labelled session exists, not whether
Claude runs, so a failed resume would leave labelled bare shells and nothing would report it; an
erroring `rex ls` read as "no label" and created; `--autostart` defaults to true; V3 could pass on a
failing `rex new`.
Assumption: forwarding Claude's payload to `rex __internal session-start` is enough for Rex to record
a trusted resume record; settle with a probe in a real Rex pane before PR1.
Disposition: Addressed (operator, 2026-12-22) — identity is now a live `claude` process (Design 2,
R2); `rex ls` failure creates nothing (R4); `--autostart=false` everywhere (R5); V3 counts
processes; the probe is gate V1.

### Ergonomics

Finding: the client action's second `ssh` runs with no TTY, so reception's workstation password
hop and a cloudflared login fail; nothing enforced N2 at the flip; Warp tabs would print refusals
through the soak; no terminal fallback; duplicate host entries on the studio; V5 measured the CLI
`ssh`, not Rex's handshake.
Assumption: Rex.app's own `ssh://claude` connection completes the off-LAN chain from reception.
Disposition: Addressed (operator, 2026-12-22) — the action runs on the host through `rex.server`
(R10, N6); the live check enforces N2 (R2); a host's Warp Claude tabs leave in its flip commit
(R8); the tmux flip-back fallback is accepted; the app-added host is removed once; V6 reads sshd's
log of the real connection; the reception route is gate V2.

### Risk

Finding: label idempotency is check-then-act on a mutable, non-unique key (confirmed: duplicate
labels allowed); boot restore may not finish before `rex ls` answers; N2 had no mechanism; the
hook change forwards payload fields the current wrapper withholds on purpose.
Assumption: Rex finishes Session Restore before it answers `rex ls`.
Disposition: Addressed (operator, 2026-12-22) — `flock` plus the live-process check (R2, R5); the
boot unit creates nothing on a Rex host, so restore timing no longer matters (R6); the hook forwards
only the fields V1 proves necessary (R12).

### Round 2

Reviewed at commit: `0be5e1c2`

**Goal-Fit.** Finding: worth building; no cutover step, so after a flip the 7 tmux Claudes stay
live, nothing reaches Rex, `repo-session <dir>` refuses and the Warp tabs are gone; V3 passes with
nothing in Rex; `<name>` undefined against `<dir>`; duplicate-label tab target unstated.
Assumption: a Claude process's cwd stays the repo root for its life (`EnterWorktree` may move it).
Disposition: Addressed — cutover procedure plus a doctor WARN for a live Claude outside Rex (Design
1, R11); V3 asserts ancestry from the Rex server; `<name>` defined; first session in `ls` order;
liveness also matches `--name <name>` and any directory below the repo (Design 2, R2).

**Ergonomics.** Finding: `rex.server(label)` exposes `session`, `block` and `call` but no command
runner; the first flip leaves the tmux Claudes live with V3 vacuous; Macs pick up the Warp edits
only after a pull (fails safe).
Assumption: a client action can run a command on a remote host with no sessions and get its status.
Disposition: Addressed — the action creates a `repo-sessions-run` session on the host through
`rex.server(<label>).call("session.create", ...)` (measured: `session.create` exists, takes a
label and initial windows), whose window shows the bootstrap's output and status (Design 6, R10);
cutover as above; the pull lag is accepted.

**Risk.** Finding: no out-of-band host-exec method exists, and every action run creates sessions
that restore keeps; `run_all` collapses exit 6 into 1; `-c <dir>` is relative. Checked:
`XDG_RUNTIME_DIR` is set for rex.service and ssh logins; no subagent runs as `claude`.
Assumption: same as Goal-Fit.
Disposition: Addressed — `repo-sessions-run` sessions are labelled, never counted live, and
reported open by doctor; `--all` exits 6 when any repo hit the list failure (R4); `-c` takes
`${HOME}/git-repos/personal/<dir>` (R3).

### Round 3 (scoped to the round-2 rewrite)

Reviewed at commit: `da81173d`

**Risk.** Finding: the live check's two arms were unspecified enough that a naive prefix or
substring match counts sibling worktrees (`dotfiles-wt-*`) and `--name dotfiles-wt-x` as live;
nested listed dirs would double-count (latent); the cutover could race a Claude still exiting
after SIGHUP and kills in-flight work; R4's precedence omitted exits 3 and 5. Answered: Rex
restore brings a non-resumable program back as a shell, so the bootstrap is not re-run; Rex
terminal programs are direct children of `rex server run`, and the `rex.service` cgroup survives
a restart better than pid ancestry.
Assumption: a Mac Lua action can call `session.create` through `rex.server(<label>).call` with a
shell block running a command.
Disposition: Addressed — adjacent-argv and `<abs dir>/` prefix rules (Design 2, R2); cutover waits
for idle Claudes and for doctor's WARN to clear (Design 1); exits 3 and 5 kept first (R4); the
"under Rex" test is the `rex.service` user cgroup (R11, V3); the assumption is gate V7.

Stopping Step 8 here: round 3's findings sit in matching precision and exit-code wording, not in
the design, and the round-2 corrections removed nothing they depended on.

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

## External Review

### Round 1 (reviewed at `f757aa79f501a5f36a45ebf386e3c2c7d1242c24`)

Report: [round1.md](2026-12-22-rex-session-backend-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | The live check now runs on both backends before anything is created (Design 2, Design 3 tmux bullet, R2); the duplicate-Claude WARN runs on every host with a `REPO_SESSIONS` entry (Design 7, R11). | not accepted (R2) | Accepted — operator 2026-12-22: "Yes to all" |
| F1.2 | Measured | On claude (Linux, rex 1.0.2-snapshot.3117), 2026-12-22: `rex --autostart=false new probe-lat-<i> -c "$HOME" --json -- zsh -ic "exec sleep <n>"` returned in 64, 60 and 62 ms, and the `sleep` became visible to `pgrep` a further 1198, 706 and 650 ms later; probe sessions killed, 0 left. The restart half was declined to run: `systemctl --user restart rex.service` on claude ends that server's live sessions. Spec changed: the lock now also covers a post-create wait for liveness and a pre-tab wait on an existing labelled session, bounded by `REPO_SESSION_LIVE_WAIT` (default 30 s) (Design 3, R5). | accepted (R2) | Accepted — operator 2026-12-22: "Yes to all" |
| F1.3 | Fixed | A V2 failure blocks flipping `claude` and `workstation` for every Mac, since the backend is keyed by the server host (Design 0, V2). | accepted (R2) | |
| F1.4 | Fixed | The action window runs `${HOME}/.local/bin/repo-session` (Design 6, R10); V7 runs it from an unspecified starting directory. | accepted (R2) | |
| F1.5 | Fixed | R8's test runs against a fixture backend map with a host set to `rex`, through `REPO_SESSIONS_FILE`, and also against the shipped file. | accepted (R2) | |
| F1.6 | Fixed | Design 1 states the idle precondition for every later `rex.service` restart; new R15 rewords `_rex_server_stale_warning`. | accepted (R2) | |
| F1.7 | Rebutted | A retried click is a new operator action, not a transport retry, so a per-click `idempotency_key` would not deduplicate it; the extra `repo-sessions-run` window holds no Claude, never counts as live, and doctor WARNs while one stays open (Design 6, R11). | accepted (R2) | |

### Round 2 (reviewed at `a333f6d8ff064dc70cc398eb57ba246a9c88b54c`)

Report: [round2.md](2026-12-22-rex-session-backend-design.external-review/round2.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F2.1 | Fixed | Interactive tmux now attaches to an existing tmux session, refuses with exit 8 when the repo already has a Claude elsewhere, and otherwise creates detached under the lock and attaches after releasing it (Design 3, R2, R5); Design 1 adds a reverse cutover (kill the Rex repo sessions when idle) before a flip back. | accepted (R3) | |
| F2.2 | Fixed | The "add a tab to an existing labelled session" branch is removed: a labelled session with no live Claude creates nothing and fails that repo with a message telling the operator to start Claude in it or close it (Design 3, R3), so no wait depends on restore time. The restart timing is added to V4 instead of being guessed. | accepted (R3) | |
| F2.3 | Fixed | The lock is `flock -w ${REPO_SESSION_LOCK_WAIT:-120} -E 7` with its own message and exit 7, placed in `--all`'s precedence (Design 3, R4, R5). | accepted (R3) | |
| F2.4 | Measured | studio (macOS 27.2.1), 2026-12-22: `command -v flock` printed nothing and `/opt/homebrew/bin/flock` does not exist. Spec changed: `flock` is reached only through a `_FLOCK_BIN` seam (Design 3, R5, R14). | accepted (R3) | Accepted — operator 2026-12-22: "Yes to all" |
| F2.5 | Fixed | R14: every test that runs `bin/repo-session`, new or existing, sets `_PROC_ROOT` to a fixture in `setup()`. | accepted (R3) | |
| F2.6 | Fixed | The post-create wait applies only to the Rex path; tmux starts the program before `new-session -d` returns (Design 3), and the boot unit creates nothing on a Rex host, so the unit's `TimeoutStartSec=180` is unaffected. | accepted (R3) | |
| F2.7 | Fixed | The intro names the three gates (V1, V2, V7); the idle-precondition paragraph now follows cutover step 3. | accepted (R3) | |

### Round 3 (reviewed at `80ef74a1d272e3dc1ba23d7a7f666924d70fada5`)

Report: [round3.md](2026-12-22-rex-session-backend-design.external-review/round3.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F3.1 | Measured | workstation (Ubuntu 26.04, rex 1.0.2-snapshot.3117), 2026-12-22, server with no sessions: `rex --autostart=false ls --json` printed `{"sessions": []}`, rc 0. Spec changed anyway, since the schema allows null: `sessions` null reads as no sessions (Design 3 branch 4, R4) with a mock fixture and test (R14). | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.2 | Declined to run | Restarting `rex.service` changes state and, with a real Claude, starts a session; it is added as gate V8 on workstation (no Rex sessions there today) before PR1 is planned, with no Rex.app client connected, recording the first listing and whether Claude resumes without a client (Design 0). | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.3 | Fixed | R7's tmux half now reads "on a `tmux` host interactive `repo-session <dir>` follows R2 and R5". | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.4 | Fixed | The post-create wait's rationale now says branch 2 stops the duplicate and the wait prevents a false branch-2 failure and gives an honest status (Design 3). | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.5 | Fixed | Design 3 states one lock for the whole run, and that a second caller exiting 7 behind several slow creates is intended. | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.6 | Fixed | The lock fd is opened only for the locked section and closed before any `tmux` or `rex` call; an unopenable lock file prints its own message and exits 7 (Design 3, R4). | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.7 | Fixed | The reverse cutover kills by `session_id` from `ls --json` and closes `repo-sessions-run` sessions in the same step; Design 8's fallback points to it. | unjudged | Accepted — operator 2026-12-22: "Yes to all" |
| F3.8 | Fixed | Noted: tmux starts the pane's `zsh` before `new-session -d` returns, `claude` later; no requirement reuses the claim, and tmux's unique name with `has-session` stops the duplicate. | unjudged | Accepted — operator 2026-12-22: "Yes to all" |

Stopped: reviewer recommended stopping in round 3

## Gate results

### V1 (2026-12-22, claude, rex 1.1.0~alpha.3642, Claude Code with `--remote-control`)

Each probe ran `rex --autostart=false new v1-resume-probe<n> -c ~/git-repos/personal/dotfiles -- claude --settings <scratch settings> --name rex-resume-probe --remote-control`, waited 25 s, read `rex block call -b <pane> program_resume_records`, then killed the probe session. Only the pre-existing `humming-isle` session remained afterwards.

| Probe | SessionStart hook | Result |
| --- | --- | --- |
| 3 | Rex's own line: `/bin/sh -c 'rex __internal session-start --agent claude --feature-session-naming=false 2>/dev/null \|\| true'` | record, `"trusted": true`, `rule` `claude` |
| 4 | bash wrapper piping stdin straight to `rex __internal session-start` | record, `"trusted": true` |
| 7 | bash wrapper piping `jq -c '{session_id}'` to rex | record, `"trusted": true`, `command` `claude --resume 00b89839-… --settings … --name rex-resume-probe --remote-control` |
| 8 | as 7 with `{session_id,cwd,transcript_path}` | record |
| 1 | bash wrapper piping the payload through `timeout -k 1 5 rex …` | `{"records":[]}` |
| 5 | probe 4 plus `timeout -k 1 5` | `{"records":[]}` |
| 6 | probe 4 plus `timeout --foreground -k 1 5` | `{"records":[]}` |

Findings: Rex needs only `session_id` from the payload (the payload carries `cwd`, `hook_event_name`, `model`, `scratchpad_dir`, `session_id`, `session_title`, `source`, `transcript_path`). The `UserPromptSubmit` hook (`rex __internal prompt-submit`) that `rex skill setup` also installs is not needed for the record (probe 3 had none). Any `timeout` between the wrapper and `rex`, `--foreground` included, leaves no record, so the wrapper cannot bound `rex` with `timeout`; Claude's own hook `timeout` field bounds it instead. The record keeps every flag Claude was started with, including `--settings`.

V1: PASS.

### V8 (2026-12-22, workstation, rex 1.1.0~alpha.3642, no Rex sessions and no clients before)

A probe session ran `rex --autostart=false new restore-probe -c ~/git-repos/personal/dotfiles -- env PATH=/home/linuxbrew/.linuxbrew/bin:$PATH claude --settings <scratch settings> --name restore-probe`, with the V1 `session_id`-only hook; its record was `"trusted": true`, `--resume 69b0b4ed-…`. With `rex client ls` empty, `systemctl --user restart rex.service` (operator-approved), then polling every 0.1 s:

- the first `rex --autostart=false ls --json` answer came 0.40 s after the restart and already listed `restore-probe`;
- `claude --resume 69b0b4ed-85d9-49b0-be0c-628d46680e29 --settings … --name restore-probe` appeared in `/proc` 1.69 s after the restart, in cgroup `…/rex.service/terminal-01a29e72-…`, with no client attached.

The probe session was then closed and its files removed; workstation again lists no sessions.

Finding: the first attempt, started with an absolute `claude` path from a non-interactive ssh shell, recorded `"untrusted_reason": "program_not_found"`. Claude reports itself as the bare name `claude`, and Rex looks it up in the PATH the pane started with, which there lacked `/home/linuxbrew/.linuxbrew/bin` (the `rex.service` PATH is the same system default on both hosts). R3's create line starts Claude through `zsh -ic`, whose interactive startup files put linuxbrew on PATH, so R3 is unaffected; the plan must keep the `-i`, or resume trust is lost.

V8: PASS.

### V7 (2026-12-22, studio Rex.app to claude, rex 1.1.0~alpha.3642 on claude)

A throwaway `v7_probe` action was appended to the studio's `~/.config/rex/init.lua` and run from Rex.app's command palette by the operator. It called `rex.server(<label>).call("session.create", ...)` with label `v7-probe`, one window `v7`, and a `com.superlogical.terminal.shell` block with `command = { "sh", "-c", 'exec "${HOME}/.local/bin/repo-session" --help' }` (no `cwd`) and `exit = { on_completion = false }`. claude's journal logged `session created ... label=v7-probe` and `netapi_method=session.create rpc_status=200` at 11:45:01 over the ssh socket; claude listed `v7-probe` with window `v7` open after the program exited (`last_exit` code 2: today's tmux `repo-session` reads `--help` as a directory). The probe session was closed and `init.lua` restored (sha1 equal to the backup).

Findings:

- `rex.server(label)` resolves only servers the request lists, and only a request from Rex.app lists them: the same action run through `rex do` on the studio failed with `rex.server: no server named "claude": the request being handled did not list one`, and so did a first app run that named `claude`. Declaring `rex.host{ label = "claude", ... }` in `init.lua` did not change that. The action must take its server label from `rex.servers()` (the probe picked the entry containing `claude`), not hard-code `claude`, and `rex do` cannot run it.
- `exit.on_completion = false` keeps the window after the command exits, as R9's `repo-sessions-run` window needs.

V7: PASS.

### V2 (2026-12-22, reception Rex.app to claude over ssh, rex 1.1.0~alpha.3642 on claude)

The operator added host `ssh://claude` in Rex.app on reception at work, which reaches claude through cloudflared, the bastion and workstation, and reported that it connected and opened claude's session with the `etch-cli` tab. On claude, `rex --autostart=false client ls --json` listed a client labelled `reception` (platform `macos`), connected at 13:25:04, attached to `humming-isle` (claude's only session, whose one window is `claude etch-cli`). Its transport process (pid 2568918, `sshd-session: bruce@notty`) is a child of claude's `sshd` listener, so the connection came in over ssh and not through a local socket.

V2: PASS.

## Amendments

- R12 -> `rex-session-start.sh` forwards to `rex __internal session-start` on stdin only the `session_id` field of the SessionStart payload, runs `rex` with no `timeout` or other process between the wrapper and `rex` (the hook entry's own `timeout` bounds it), and still prints only its fixed note or caveat into the session context. — V1 measured: `session_id` alone yields a trusted record, and any `timeout` wrapper, `--foreground` included, yields none.
- adds R16 [PR1]: On a host in `REX_CLIENT_HOSTS`, `setup_user` makes Rex.app's preferences (`com.superlogical.rex`) match the tracked `config/rex/app-settings`, which holds studio's values captured 2026-12-22: `Workspace.sidebarPosition` `left`, `Workspace.tabStyle` `vertical`, `Workspace.appearance` `dark`, `Workspace.terminalFontName` `MesloLGSDZ Nerd Font Mono`, `Workspace.terminalFontPointSize` 14, `Workspace.terminalCursorStyle` `bar`, `Workspace.inactivePaneFadeMode` `both`, `Workspace.tabIconTintMode` `off`, `Workspace.darkThemeID` `custom-8220ABF8-05DF-4DCA-AFA6-332962E7DA35`, and the `green-on-black` entry with that id in `Workspace.customThemes`. It writes with `defaults write`, replaces only the `customThemes` entry with that id and keeps every other entry and key, and is idempotent. While Rex.app is running it writes nothing and WARNs `quit Rex.app and re-run setup_user`. — operator 2026-12-22: reception and laptop should get studio's colour and left tab layout; Rex.app keeps these in its preferences, not in `~/.config/rex`, so the theme link alone never applied them.
- adds R17 [PR1]: Doctor on a host in `REX_CLIENT_HOSTS` WARNs once per `config/rex/app-settings` key whose `com.superlogical.rex` value differs or is missing, naming the key and the remedy `quit Rex.app; ./setup_env.sh -t setup_user`. — the preference keys are Rex.app's private format, so a Rex update that renames one must surface rather than pass silently.
- adds V9: After `setup_user` on reception and on laptop with Rex.app quit, Rex.app opens with the sidebar on the left, vertical tabs and the `green-on-black` theme, and a second `setup_user` changes no preference value. — verifies R16 on the two Macs that lacked studio's look.
- R5 reviewed: a repo whose post-create wait ends without a live Claude also prints `repo-session: <name> did not start a Claude within <n>s` before failing with exit 1, and a `REPO_SESSION_LIVE_WAIT` that is not a whole number of seconds is refused with exit 2 before anything is locked or created — Phase 2 review of Task 3 (2026-12-22).
- R4 reviewed: a `rex ls` listing without a `sessions` key, or whose `sessions` holds a non-object, is treated as "cannot list" (exit 6), not as no sessions — Phase 2 review of Task 3 (2026-12-22): fail closed rather than create a possible duplicate.
- R10 -> `config/rex/clients.lua` declares hosts `claude` (`ssh://claude`) and `workstation` (`ssh://workstation`) and an action `repo_sessions` (Rex requires action names to match `[a-z0-9_]+`) that, for each host, calls `session.create` through `rex.server(<label>).call` to create a session labelled `repo-sessions-run` whose one window runs `${HOME}/.local/bin/repo-session --detached --all` and stays open after it exits; the action never runs its own `ssh`; `setup_user` links `clients.lua` only on `studio studio-1 laptop laptop-1 reception reception-1`. — Phase 2 Task 5 (2026-12-22): real `rex config check` rejects `name = "repo-sessions"` with `action name "repo-sessions" must match [a-z0-9_]+`.
- R16 reviewed: `setup_user` also writes nothing, and WARNs `rex: launch Rex.app once, finish onboarding, quit, then re-run setup_user`, while the `com.superlogical.rex` domain is absent or has no `Onboarding.firstRun` (laptop had never launched Rex.app; first-launch onboarding could overwrite the written values); it reads preferences through `defaults export`, and a `pgrep` exit other than 0 or 1 writes nothing and returns 1 — Phase 2 review of Task 6 (2026-12-22). V9's precondition is therefore one completed first launch on each Mac.
- R11 reviewed: doctor also FAILs `repo-sessions: jq not found — install jq` on a rex host before calling rex, FAILs `repo-sessions: rex ls timed out after <n>s — run: systemctl --user status rex.service` when the listing exceeds `_DOCTOR_PROBE_TIMEOUT` (default 10 s), FAILs `repo-sessions: unknown backend '<x>' — expected tmux or rex`, WARNs `repo-sessions: duplicate session name <x> in REPO_SESSIONS for <host>` when two listed dirs share a basename, and WARNs `~/.config/rex/clients.lua is linked on a non-client host — remove it` on a host outside `REX_CLIENT_HOSTS` that still holds this repo's link — Phase 2 review of Task 7 (2026-12-22).
- adds R18 [PR1]: On a `tmux` host, when `repo-session` itself runs inside the `rex.service` user cgroup (the `0::` line of `/proc/self/cgroup` has a path containing `/rex.service/`, seam `_PROC_ROOT`), it creates no tmux session: for each repo that is not live and has no tmux session it prints `repo-session: <host> uses the tmux backend; not starting tmux inside rex.service, where the next rex.service restart would end it; run repo-session from an ssh shell` and fails that repo with exit 1; attaching to an existing tmux session is unchanged — Phase 3 bug-scan F1 (2026-12-22): the Rex.app `repo_sessions` action runs `repo-session --detached --all` on every host, so on a host still on `tmux` it would start the tmux server inside rex.service's cgroup, and rex.service's `KillMode=mixed` ends it and its Claudes at the next restart.
- finding R4 (2026-12-22, PR1, reviewer A): DIFFERS — The shape check is stricter than R4's condition: jq requires has("sessions") and all(.sessions[]?; type=="object"), so an object lacking the key, or {"sessions":["x"]}/[1] (an array, valid per R4), exits 6 'cannot list'; the rest (message, exit 6, --all exit 3/5/7 then 6>1>0) matches. The diff's spec amendment line 'R4 reviewed: ... without a sessions key, or whose sessions holds a non-object, is treated as cannot list' records this, but it is not in requirements.md's R4.
- R4 -> On a `rex` host, when `rex ls` exits non-zero or its output is not a JSON object that has a `sessions` key whose value is null (no sessions) or an array of objects, `repo-session --detached` creates nothing, prints `repo-session: cannot list Rex sessions on <host>; created nothing`, and exits 6; `--detached --all` keeps the existing exit 3 and R1's exit 5 before any repo runs, and exit 7 when the lock cannot be taken or its file cannot be opened, then exits 6 when any repo hit this, else 1 when any repo failed otherwise, else 0. — Phase 2 review of Task 3 chose fail-closed for a missing key or a non-object entry (recorded in the R4 reviewed line); this folds it into the requirement text.
- finding R8 (2026-12-22, PR1, reviewer A): DIFFERS — The fixture backend map reaches the check as a function argument to check_no_rex_attach, not through the REPO_SESSIONS_FILE seam R8 names, and the failing case scans a temp fixture yaml dir rather than .warp/launch_configurations/*.yaml; the shipped-map run against the shipped launch configs is present.
- R8 -> A bats check `check_no_rex_attach <map> <launch-config dir>` fails, naming the host, when a launch config in that directory contains `ssh -t <host> .local/bin/repo-session` for a host the map sets to `rex`; a test drives it with a fixture map (`[claude]=rex`) and a fixture launch config and expects failure, and the same check runs against the shipped `config/repo-sessions.sh` and `.warp/launch_configurations/` and passes. — As built: the map path is the function's argument (the same file `REPO_SESSIONS_FILE` names for `bin/repo-session`), and the failing case uses a fixture directory so no tracked Warp config is edited (N3).
- finding R11 (2026-12-22, PR1, reviewer B): NOT-BUILT — Duplicate-Claude WARN, rex.service+rex.socket-inactive FAIL, rex ls FAIL, not-live/outside-cgroup/repo-sessions-run WARNs and the REX_CLIENT_HOSTS clients.lua-link FAIL (lib/rex_config.sh:185) are all present, but no diff hunk adds or shows a linger-off FAIL on a rex host; old lines ~117-134 of _doctor_check_repo_sessions are outside the diff context, so a pre-existing linger check there is unconfirmed.
- R11 reviewed: the rex-host linger-off FAIL is the pre-existing check at `lib/repo_sessions.sh` (`linger is off — run: sudo loginctl enable-linger "$USER"`), which runs before the backend branch on every host with an entry, so it is outside reviewer B's diff; `tests/setup_env/repo_sessions.bats` test `doctor rex: linger off still fails on a rex host` asserts it on a rex host (reviewer A counted it MET).
- finding R16 (2026-12-22, PR1, reviewer both): DIFFERS — Behaviour matches (defaults write per planned key, customThemes data replaced only for the same id with other entries kept, empty plan when equal, pgrep -x Rex running gives WARN 'rex: quit Rex.app and re-run setup_user' and no write), but the green-on-black customThemes entry is tracked in config/rex/green-on-black.theme.json, not in config/rex/app-settings, which holds only the nine scalar keys R16 lists.
- R16 -> On a host in `REX_CLIENT_HOSTS`, `setup_user` makes Rex.app's preferences (`com.superlogical.rex`) match the tracked `config/rex/app-settings` (nine scalar keys with studio's values captured 2026-12-22: `Workspace.sidebarPosition` `left`, `Workspace.tabStyle` `vertical`, `Workspace.appearance` `dark`, `Workspace.terminalFontName` `MesloLGSDZ Nerd Font Mono`, `Workspace.terminalFontPointSize` 14, `Workspace.terminalCursorStyle` `bar`, `Workspace.inactivePaneFadeMode` `both`, `Workspace.tabIconTintMode` `off`, `Workspace.darkThemeID` `custom-8220ABF8-05DF-4DCA-AFA6-332962E7DA35`) and `config/rex/green-on-black.theme.json` (studio's `green-on-black` `Workspace.customThemes` entry with that id). It writes with `defaults write`, replaces only the `customThemes` entry with that id and keeps every other entry and key, and is idempotent. While Rex.app is running it writes nothing and WARNs `quit Rex.app and re-run setup_user`. — The theme entry is 43 KB of JSON, so it is tracked in its own file rather than as a line in the key/type/value list; behaviour is unchanged (both reviewers: behaviour matches).

## Spec alignment (2026-12-22, PR1)

- spec: docs/superpowers/specs/2026-12-22-rex-session-backend-design.md
- anchor: 4afc43aaefc360b696720f50c922d0e0f69f3152
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R14, R15, R16, R17, R18
- out of scope: R12, R13

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R4 | A | DIFFERS | The shape check is stricter than R4's condition: jq requires has("sessions") and all(.sessions[]?; type=="object"), so an object lacking the key, or {"sessions":["x"]}/[1] (an array, valid per R4), exits 6 'cannot list'; the rest (message, exit 6, --all exit 3/5/7 then 6>1>0) matches. The diff's spec amendment line 'R4 reviewed: ... without a sessions key, or whose sessions holds a non-object, is treated as cannot list' records this, but it is not in requirements.md's R4. | - R4 -> On a `rex` host, when `rex ls` exits non-zero or its output is not a JSON object that has a `sessions` key whose value is null (no sessions) or an array of objects, `repo-session --detached` creates nothing, prints `repo-session: cannot list Rex sessions on <host>; created nothing`, and exits 6; `--detached --all` keeps the existing exit 3 and R1's exit 5 before any repo runs, and exit 7 when the lock cannot be taken or its file cannot be opened, then exits 6 when any repo hit this, else 1 when any repo failed otherwise, else 0. — Phase 2 review of Task 3 chose fail-closed for a missing key or a non-object entry (recorded in the R4 reviewed line); this folds it into the requirement text. |
| R8 | A | DIFFERS | The fixture backend map reaches the check as a function argument to check_no_rex_attach, not through the REPO_SESSIONS_FILE seam R8 names, and the failing case scans a temp fixture yaml dir rather than .warp/launch_configurations/*.yaml; the shipped-map run against the shipped launch configs is present. | - R8 -> A bats check `check_no_rex_attach <map> <launch-config dir>` fails, naming the host, when a launch config in that directory contains `ssh -t <host> .local/bin/repo-session` for a host the map sets to `rex`; a test drives it with a fixture map (`[claude]=rex`) and a fixture launch config and expects failure, and the same check runs against the shipped `config/repo-sessions.sh` and `.warp/launch_configurations/` and passes. — As built: the map path is the function's argument (the same file `REPO_SESSIONS_FILE` names for `bin/repo-session`), and the failing case uses a fixture directory so no tracked Warp config is edited (N3). |
| R11 | B | NOT-BUILT | Duplicate-Claude WARN, rex.service+rex.socket-inactive FAIL, rex ls FAIL, not-live/outside-cgroup/repo-sessions-run WARNs and the REX_CLIENT_HOSTS clients.lua-link FAIL (lib/rex_config.sh:185) are all present, but no diff hunk adds or shows a linger-off FAIL on a rex host; old lines ~117-134 of _doctor_check_repo_sessions are outside the diff context, so a pre-existing linger check there is unconfirmed. | - R11 reviewed: the rex-host linger-off FAIL is the pre-existing check at `lib/repo_sessions.sh` (`linger is off — run: sudo loginctl enable-linger "$USER"`), which runs before the backend branch on every host with an entry, so it is outside reviewer B's diff; `tests/setup_env/repo_sessions.bats` test `doctor rex: linger off still fails on a rex host` asserts it on a rex host (reviewer A counted it MET). |
| R16 | both | DIFFERS | Behaviour matches (defaults write per planned key, customThemes data replaced only for the same id with other entries kept, empty plan when equal, pgrep -x Rex running gives WARN 'rex: quit Rex.app and re-run setup_user' and no write), but the green-on-black customThemes entry is tracked in config/rex/green-on-black.theme.json, not in config/rex/app-settings, which holds only the nine scalar keys R16 lists. | - R16 -> On a host in `REX_CLIENT_HOSTS`, `setup_user` makes Rex.app's preferences (`com.superlogical.rex`) match the tracked `config/rex/app-settings` (nine scalar keys with studio's values captured 2026-12-22: `Workspace.sidebarPosition` `left`, `Workspace.tabStyle` `vertical`, `Workspace.appearance` `dark`, `Workspace.terminalFontName` `MesloLGSDZ Nerd Font Mono`, `Workspace.terminalFontPointSize` 14, `Workspace.terminalCursorStyle` `bar`, `Workspace.inactivePaneFadeMode` `both`, `Workspace.tabIconTintMode` `off`, `Workspace.darkThemeID` `custom-8220ABF8-05DF-4DCA-AFA6-332962E7DA35`) and `config/rex/green-on-black.theme.json` (studio's `green-on-black` `Workspace.customThemes` entry with that id). It writes with `defaults write`, replaces only the `customThemes` entry with that id and keeps every other entry and key, and is idempotent. While Rex.app is running it writes nothing and WARNs `quit Rex.app and re-run setup_user`. — The theme entry is 43 KB of JSON, so it is tracked in its own file rather than as a line in the key/type/value list; behaviour is unchanged (both reviewers: behaviour matches). |

### Reviewed

- R5 reviewed: a repo whose post-create wait ends without a live Claude also prints `repo-session: <name> did not start a Claude within <n>s` before failing with exit 1, and a `REPO_SESSION_LIVE_WAIT` that is not a whole number of seconds is refused with exit 2 before anything is locked or created — Phase 2 review of Task 3 (2026-12-22).
- R4 reviewed: a `rex ls` listing without a `sessions` key, or whose `sessions` holds a non-object, is treated as "cannot list" (exit 6), not as no sessions — Phase 2 review of Task 3 (2026-12-22): fail closed rather than create a possible duplicate.
- R16 reviewed: `setup_user` also writes nothing, and WARNs `rex: launch Rex.app once, finish onboarding, quit, then re-run setup_user`, while the `com.superlogical.rex` domain is absent or has no `Onboarding.firstRun` (laptop had never launched Rex.app; first-launch onboarding could overwrite the written values); it reads preferences through `defaults export`, and a `pgrep` exit other than 0 or 1 writes nothing and returns 1 — Phase 2 review of Task 6 (2026-12-22). V9's precondition is therefore one completed first launch on each Mac.
- R11 reviewed: doctor also FAILs `repo-sessions: jq not found — install jq` on a rex host before calling rex, FAILs `repo-sessions: rex ls timed out after <n>s — run: systemctl --user status rex.service` when the listing exceeds `_DOCTOR_PROBE_TIMEOUT` (default 10 s), FAILs `repo-sessions: unknown backend '<x>' — expected tmux or rex`, WARNs `repo-sessions: duplicate session name <x> in REPO_SESSIONS for <host>` when two listed dirs share a basename, and WARNs `~/.config/rex/clients.lua is linked on a non-client host — remove it` on a host outside `REX_CLIENT_HOSTS` that still holds this repo's link — Phase 2 review of Task 7 (2026-12-22).
- R11 reviewed: the rex-host linger-off FAIL is the pre-existing check at `lib/repo_sessions.sh` (`linger is off — run: sudo loginctl enable-linger "$USER"`), which runs before the backend branch on every host with an entry, so it is outside reviewer B's diff; `tests/setup_env/repo_sessions.bats` test `doctor rex: linger off still fails on a rex host` asserts it on a rex host (reviewer A counted it MET).
- R10 reviewed: Rex.app 1.0.2 does not offer the hosts `clients.lua` declares, so the operator adds `ssh://claude` and `ssh://workstation` once by hand on each client Mac (README), and Design 6's one-time removal applies only to entries under another name, such as `bruce@claude` — measured on the studio (2026-12-25).
- V2 reviewed: `workstation` moves to `rex` with V2 only partly passed — operator, 2026-12-25: "we can move workstation over and continue testing there". V2 still gates `claude`.
- R16 reviewed: `Workspace.terminalFontPointSize` is 15, `Workspace.terminalFontName` is `Hack Nerd Font Mono` and `Workspace.terminalCursorStyle` is `block`, not the captured 14, `MesloLGSDZ Nerd Font Mono` and `bar`, and the theme's cursor is Warp's accent `#ff9f0a`, so Rex looks like Warp — operator, 2026-12-25: "increase the font size in desktop rex by 1", "font better", "yes, orange block is way easier to find".
- R16 reviewed: while Rex.app is running, `setup_user` still writes nothing and returns 0, but WARNs `quit Rex.app and re-run setup_user` only when the preferences differ from the tracked ones or cannot be read — Rex.app is now open all day, so a WARN with nothing to change meant nothing; operator approved the change, 2026-12-25.

### Verifications

- V1: passed 2026-12-25 on workstation, not claude (Claude Code 2.1.358, rex server started 2026-12-23): `program_resume_records` for a pane running `claude --name restore-probe --remote-control` in the dotfiles checkout held `"trusted": true` and `claude --resume <uuid> --name restore-probe --remote-control`. The forwarded payload fields were not re-read.
- V2: partly, 2026-12-25: after `rex.service` on claude was restarted, reception's Rex.app 1.0.2 reconnected to claude by itself (`rex client ls`), while sshd on workstation held two connections from the bastion. Not looked at: whether reception lists the sessions, and whether it connects to workstation as a Rex host of its own.
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: passed 2026-12-25 with the shipped `repo_sessions` action instead of a throwaway one: run from Rex.app 1.0.2 on the studio, it created one `repo-sessions-run` session on claude and one on workstation; both blocks exited 0, stayed open, and started no second Claude. Rex.app did not offer the hosts `clients.lua` declares, so both were first added by hand with Add Remote Host.
- V8: passed 2026-12-25 on workstation (rex 1.1.0-snapshot.3823) with no client connected: after `systemctl --user restart rex.service` the first `rex --autostart=false ls --json` that answered (0.8 s) listed the session, and `claude --resume <uuid>` was in `/proc` at 1.5 s with the same conversation on screen; a second restart after `daemon-reload` resumed it again. The probe ran in the dotfiles checkout, not a scratch directory: Claude Code asks to trust a new folder first. The probe session was closed.
- V9: no evidence recorded
