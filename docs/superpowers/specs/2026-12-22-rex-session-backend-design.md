# Rex as the Claude Code session backend, replacing tmux

- **Date:** 2026-12-22
- **Status:** Draft (revised after external review round 1)
- **Supersedes (on PR2):** the tmux half of ADR-0059. Its LAN routing decision stays.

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
action reuses Rex.app's own authenticated connection instead of a second ssh; and two probes must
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
- **Remote action probe (V7).** A throwaway Lua action in Rex.app on the studio creates a session
  on claude through `rex.server("claude").call("session.create", ...)` with a shell block running a
  command. Failure means the `repo-sessions` action is redesigned before PR1 is planned.

### 1. Per-host backend switch and cutover (`config/repo-sessions.sh`)

`REPO_SESSION_BACKEND`, keyed by `hostname -s`, values `tmux` or `rex`, default `tmux`. PR1 ships
both hosts on `tmux`. The operator flips one host per commit; that same commit removes that host's
Claude tabs (`ssh -t <host> .local/bin/repo-session ...`) from the three Warp launch configs
(operator, 2026-12-22). A bats test fails when a Warp launch config still attaches to a host whose
backend is `rex`. Rollback is the same commit reverted.

**Cutover, per host, after the flip commit is pulled on that host** (round 2: without it the tmux
Claudes stay live, so nothing moves to Rex):

1. When each repo's Claude is idle (no gate, push or background task in flight), run
   `tmux kill-session -t =<name>` for each listed repo and wait until no live Claude remains
   outside Rex (doctor's WARN clears). This ends those conversations; Rex starts fresh ones (a
   conversation can still be reopened by hand with `claude --resume`).

The same idle precondition applies to every later `systemctl --user restart rex.service`
(including the stale-binary remedy after a Rex package upgrade): Rex restores the sessions and
resumes Claude, but in-flight work in each Claude is lost.
2. Run the `repo-sessions` action from a Mac, or `repo-session --detached --all` on the host.
3. V3.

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
- The check, the create **and the wait for the result** run under `flock` on
  `${XDG_RUNTIME_DIR}/repo-session.lock` (seam `_REPO_SESSION_LOCK`). A created Claude appears in
  `/proc` 650 to 1200 ms after `rex new` returns (measured on claude, 3 runs, 2026-12-22), and a
  resumed one after a server restart later still, so the lock is held until the repo is live:
  - after a create (branch 2 or 3), poll the live check every 0.2 s for up to
    `REPO_SESSION_LIVE_WAIT` seconds (default 30); still not live → that repo fails (exit 1);
  - before branch 2 adds a tab to an existing labelled session, first wait the same bound for the
    repo to become live, so a pane still resuming after a restart is not taken for a dead one.
- **detached, one `<dir>`:**
  1. Live → do nothing, exit 0.
  2. Not live, and `rex ls --json` succeeds and lists a session labelled `<name>` → open a new tab in
     it (the first such session in `ls` order when labels repeat):
     `rex run -s <session_id> -c <abs dir> --json -- zsh -ic '<claude command>'`.
  3. Not live, no such session → `rex new <name> -c <abs dir> --json -- zsh -ic '<claude command>'`.
  `<abs dir>` is `${HOME}/git-repos/personal/<dir>`, as the tmux path passes today.
  4. `rex ls` fails or prints something that is not a JSON object with a `sessions` array → create
     nothing, print `repo-session: cannot list Rex sessions on <host>; created nothing`, exit 6.
  The claude command is today's: `claude --name "$(basename "$PWD")" --remote-control; exec zsh`.
- **`--detached --all --boot`** (the unit's command): on a `rex` host, create nothing, print
  `repo-session: <host> runs Rex; Rex restores sessions, run the repo-sessions action to recreate`,
  exit 0 (operator, 2026-12-22). On a `tmux` host `--boot` changes nothing.
- **interactive** (`repo-session <dir>`) on a `rex` host: exit 4, create nothing, print
  `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`.
- **`--all` exit status:** the existing exit 3 (session list unreadable) and R1's exit 5 come
  first, as before any repo runs; then exit 6 when any repo hit the `rex ls` failure, else 1 when
  any repo failed otherwise, else 0, so the caller can tell "created nothing, Rex unreachable" from an
  ordinary failure.
- **tmux:** unchanged, except that the live check runs first: a live repo gets no tmux session.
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
Rex.app cannot reach is flipped back to `tmux`; Rex has no `attach` and the Macs have no Rex CLI.

## Requirements

- **R1.** `[PR1]` `config/repo-sessions.sh` defines `REPO_SESSION_BACKEND` keyed by `hostname -s`, values `tmux` or `rex`, shipping `[claude]=tmux [workstation]=tmux`; a host with no entry uses `tmux`; any other value makes `repo-session` exit 5 with `repo-session: unknown backend '<value>' for <host>`.
- **R2.** `[PR1]` A repo `<dir>` (name `<name>` = its last path component, `<abs dir>` = `${HOME}/git-repos/personal/<dir>`) is live when a process with `argv[0]` basename `claude` has `--name` and `<name>` as two adjacent elements of `/proc/<pid>/cmdline`, or a `/proc/<pid>/cwd` equal to `<abs dir>` or starting with `<abs dir>/`, read under the seam `_PROC_ROOT`; on either backend, `repo-session --detached <dir>` and `repo-session --detached --all` create nothing for a repo that is live and count it as success, whichever backend started the process.
- **R3.** `[PR1]` On a `rex` host, for a repo that is not live: when `rex --autostart=false ls --json` lists a session labelled `<name>`, `repo-session --detached <dir>` runs `rex --autostart=false run -s <session_id> -c ${HOME}/git-repos/personal/<dir> --json -- zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'` against the first such session in `ls` order; otherwise it runs `rex --autostart=false new <name> -c ${HOME}/git-repos/personal/<dir> --json -- zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'`.
- **R4.** `[PR1]` On a `rex` host, when `rex ls` exits non-zero or its output is not a JSON object with a `sessions` array, `repo-session --detached` creates nothing, prints `repo-session: cannot list Rex sessions on <host>; created nothing`, and exits 6; `--detached --all` keeps the existing exit 3 and R1's exit 5 before any repo runs, then exits 6 when any repo hit this, else 1 when any repo failed otherwise, else 0.
- **R5.** `[PR1]` Every `rex` invocation in `repo-session` and doctor passes `--autostart=false`; `repo-session`'s live check, create and post-create wait run under `flock` on `${XDG_RUNTIME_DIR}/repo-session.lock` (seam `_REPO_SESSION_LOCK`); after a create it polls the live check every 0.2 s for up to `REPO_SESSION_LIVE_WAIT` seconds (default 30) and fails that repo with exit 1 if it never becomes live; before adding a tab to an existing labelled session it first waits the same bound for the repo to become live.
- **R6.** `[PR1]` `repo-session --detached --all --boot` on a `rex` host creates nothing, prints `repo-session: <host> runs Rex; Rex restores sessions, run the repo-sessions action to recreate`, and exits 0; on a `tmux` host it behaves as `--detached --all`; `repo-sessions.service`'s `ExecStart` is `repo-session --detached --all --boot`.
- **R7.** `[PR1]` On a `rex` host, `repo-session <dir>` without `--detached` exits 4, creates nothing, and prints `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`; on a `tmux` host `repo-session` behaves as on master.
- **R8.** `[PR1]` A bats test, run against a fixture backend map with a host set to `rex` (seam `REPO_SESSIONS_FILE`), fails when a `.warp/launch_configurations/*.yaml` contains `ssh -t <host> .local/bin/repo-session` for that host; the same check runs against the shipped `config/repo-sessions.sh`.
- **R9.** `[PR1]` `config/rex/init.lua` sets `resume.trust.claude.dir` to `~/git-repos/personal`, keeps `--remote-control`, keeps `--name` with one value, and loads `clients.lua` only when it exists; `setup_user` links it to `~/.config/rex/init.lua` on every `HAS_DEVTOOLS` machine and WARNs when `rex config check` exits non-zero.
- **R10.** `[PR1]` `config/rex/clients.lua` declares hosts `claude` (`ssh://claude`) and `workstation` (`ssh://workstation`) and an action `repo-sessions` that, for each host, calls `session.create` through `rex.server(<label>).call` to create a session labelled `repo-sessions-run` whose one window runs `${HOME}/.local/bin/repo-session --detached --all` and stays open after it exits; the action never runs its own `ssh`; `setup_user` links `clients.lua` only on `studio studio-1 laptop laptop-1 reception reception-1`.
- **R11.** `[PR1]` Doctor on every host with a `REPO_SESSIONS` entry: WARN naming each repo with more than one live Claude. On a `rex` host: FAIL when both `rex.service` and `rex.socket` are inactive, when linger is off, or when `rex --autostart=false ls --json` fails; WARN naming each listed repo that is not live, each live Claude that is not in the `rex.service` user cgroup, and each open `repo-sessions-run` session. On a `REX_CLIENT_HOSTS` Mac: FAIL when `~/.config/rex/clients.lua` is not this repo's link.
- **R12.** `[ai-config]` `rex-session-start.sh` forwards to `rex __internal session-start` on stdin only the SessionStart payload fields V1 shows Rex needs, and still prints only its fixed note or caveat into the session context.
- **R13.** `[PR2]` The tmux backend, `REPO_SESSION_BACKEND`, `tests/mocks/tmux` and the tmux-path tests are removed, and a new ADR supersedes ADR-0059's session half.
- **R14.** `[PR1]` Each PR1 R item has a bats test that fails against master, with `rex` reached only through `_REX_BIN` and `tests/mocks/rex`, `/proc` only through `_PROC_ROOT`, and a test where `rex ls` fails.
- **R15.** `[PR1]` `_rex_server_stale_warning`'s text says a restart keeps Rex's sessions and resumes Claude but loses in-flight work in each Claude, and still names `systemctl --user restart rex.service`.
- **V1.** Before PR1 is planned: in a Rex pane on claude running `claude --name <dir> --remote-control` with the payload-forwarding wrapper, `program_resume_records` holds a record with `"trusted": true` and `command` `claude --resume <uuid> --name <dir> --remote-control`; the forwarded fields Rex needed are recorded.
- **V2.** Before PR1 is planned: on reception, Rex.app connects to `ssh://claude` through cloudflared, the bastion and workstation, and lists claude's sessions; a failure blocks flipping `claude` and `workstation` for every Mac.
- **V3.** After the cutover on claude (Design 1): exactly 7 repos are live, one `claude` process each, and every one of those processes is in the `rex.service` user cgroup (none under tmux); a second `repo-session --detached --all` leaves the same 7 processes and creates no session.
- **V4.** After `systemctl --user restart rex.service` on claude: the same 7 conversations are back (same `--resume` uuids in `program_resume_records`), with no extra sessions.
- **V5.** From reception, studio and laptop: after killing one repo's Rex session, the `repo-sessions` action brings that repo back to live under the Rex server, leaves the other 6 processes unchanged, and shows the bootstrap's output and exit status in its `repo-sessions-run` window.
- **V6.** For a Rex.app connection to claude from a Mac, claude's `sshd` debug log for that connection records a hybrid post-quantum `kex: algorithm` (such as `mlkem768x25519-sha256`).
- **V7.** Before PR1 is planned: a throwaway Lua action in Rex.app on the studio calls `session.create` through `rex.server("claude").call` with a `com.superlogical.terminal.shell` block running `${HOME}/.local/bin/repo-session --help` from an unspecified starting directory and `exit.on_completion` false, and claude then lists that session with its window open; the probe session is then closed.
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
| F1.1 | Fixed | The live check now runs on both backends before anything is created (Design 2, Design 3 tmux bullet, R2); the duplicate-Claude WARN runs on every host with a `REPO_SESSIONS` entry (Design 7, R11). | unjudged | |
| F1.2 | Measured | On claude (Linux, rex 1.0.2-snapshot.3117), 2026-12-22: `rex --autostart=false new probe-lat-<i> -c "$HOME" --json -- zsh -ic "exec sleep <n>"` returned in 64, 60 and 62 ms, and the `sleep` became visible to `pgrep` a further 1198, 706 and 650 ms later; probe sessions killed, 0 left. The restart half was declined to run: `systemctl --user restart rex.service` on claude ends that server's live sessions. Spec changed: the lock now also covers a post-create wait for liveness and a pre-tab wait on an existing labelled session, bounded by `REPO_SESSION_LIVE_WAIT` (default 30 s) (Design 3, R5). | unjudged | |
| F1.3 | Fixed | A V2 failure blocks flipping `claude` and `workstation` for every Mac, since the backend is keyed by the server host (Design 0, V2). | unjudged | |
| F1.4 | Fixed | The action window runs `${HOME}/.local/bin/repo-session` (Design 6, R10); V7 runs it from an unspecified starting directory. | unjudged | |
| F1.5 | Fixed | R8's test runs against a fixture backend map with a host set to `rex`, through `REPO_SESSIONS_FILE`, and also against the shipped file. | unjudged | |
| F1.6 | Fixed | Design 1 states the idle precondition for every later `rex.service` restart; new R15 rewords `_rex_server_stale_warning`. | unjudged | |
| F1.7 | Rebutted | A retried click is a new operator action, not a transport retry, so a per-click `idempotency_key` would not deduplicate it; the extra `repo-sessions-run` window holds no Claude, never counts as live, and doctor WARNs while one stays open (Design 6, R11). | unjudged | |
