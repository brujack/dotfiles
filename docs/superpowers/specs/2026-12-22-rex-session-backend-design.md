# Rex as the Claude Code session backend, replacing tmux

- **Date:** 2026-12-22
- **Status:** Draft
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

### 1. Per-host backend switch (`config/repo-sessions.sh`)

Add `REPO_SESSION_BACKEND`, keyed by `hostname -s` like `REPO_SESSIONS`, values `tmux` or `rex`,
default `tmux` for a host with no entry. PR1 ships `[claude]=tmux [workstation]=tmux`; the
operator flips a host to `rex` in a later one-line commit. Both backends never run for the same
host, because two Claude Code sessions in one checkout would race on its index.

### 2. `bin/repo-session` Rex backend

- `repo-session --detached <dir>` and `--detached --all` read the host's backend.
- **rex, detached:** if `rex ls --json` lists a session whose `label` equals the session name
  (the last path component, as today), do nothing. Otherwise
  `rex new <name> -c <dir> --json -- zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'`.
  The `zsh -ic` wrapper is a shell, which Rex accepts as a parent for resume.
- **rex, interactive** (`repo-session <dir>` without `--detached`, as the Warp tabs call it):
  refuse with exit 4 and
  `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`.
- **tmux:** unchanged.
- Seam `_REX_BIN` (default `rex`), mirroring `_TMUX_BIN`; `tests/mocks/rex` records calls and
  answers `ls --json` from a fixture.

### 3. `repo-sessions.service`

Unchanged command (`repo-session --detached --all`); the backend switch is read inside. Add
`After=rex.service rex.socket` so the Rex server is up when the bootstrap runs on a rex host.

### 4. Rex config managed by dotfiles

- `config/rex/init.lua`, symlinked to `~/.config/rex/init.lua` by `setup_user` on every
  `HAS_DEVTOOLS` host and Mac. It holds the Claude resume rule, pinned explicitly so resume does
  not depend on the built-in flag list:
  - `rex.set("resume.trust.claude.dir", "~/git-repos/personal")`
  - `rex.set("resume.trust.claude.flags.--remote-control", "keep")`
  - `rex.set("resume.trust.claude.flags.--name", { "keep", values = 1 })`
  - and `require("clients")` guarded so a missing `clients.lua` is not an error.
- `config/rex/clients.lua`, linked to `~/.config/rex/clients.lua` only on the hostnames in a new
  `REX_CLIENT_HOSTS` list (`studio studio-1 laptop laptop-1 reception reception-1`). It declares
  `rex.host{ label = "claude", endpoints = { "ssh://claude" } }` and the same for
  `workstation`, and the action `repo-sessions`: for each declared host it runs
  `rex.exec{ "ssh", host, ".local/bin/repo-session", "--detached", "--all" }` and reports per host
  whether it succeeded. The ssh alias carries the route (direct on the home LAN, Cloudflare via
  the bastion and workstation otherwise), exactly as the Warp tabs do today.
- After linking, `setup_user` runs `rex config check` and WARNs on a non-zero exit; it never runs
  `rex config reload` remotely (Rex refuses that).

### 5. Claude resume hook (ai-config)

`~/.claude/hooks/rex-session-start.sh` (ai-config) forwards Claude's SessionStart payload on stdin
to `rex __internal session-start` so Rex receives the session id, while still printing only its own
fixed note into the session context. That repo's owning session is notified before the change.

### 6. Doctor

On a host whose backend is `rex`: FAIL when `rex.service` and `rex.socket` are both inactive or
linger is off; WARN per listed repo with no Rex session labelled for it. On a `REX_CLIENT_HOSTS`
Mac: FAIL when `~/.config/rex/clients.lua` is not this repo's link.

### 7. Retirement (PR2, after the soak)

Remove the tmux backend from `bin/repo-session`, `REPO_SESSION_BACKEND`, `tests/mocks/tmux` and the
tmux tests, and the Claude tabs from the three Warp launch configs; mark ADR-0059's tmux half
superseded. Whether `.tmux.conf` and the tmux package stay is decided then.

## Requirements

- **R1.** `[PR1]` `config/repo-sessions.sh` defines `REPO_SESSION_BACKEND` keyed by `hostname -s` with values `tmux` or `rex`, shipping `[claude]=tmux [workstation]=tmux`; a host with no entry uses `tmux`, and any other value makes `repo-session` exit 5 with `repo-session: unknown backend '<value>' for <host>`.
- **R2.** `[PR1]` On a `rex` host, `repo-session --detached <dir>` runs nothing but `rex ls --json` when a session labelled `<name>` exists, and otherwise runs `rex new <name> -c <dir> --json -- zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'`; `--detached --all` does this for every listed directory.
- **R3.** `[PR1]` On a `rex` host, `repo-session <dir>` without `--detached` exits 4, creates nothing, and prints `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`.
- **R4.** `[PR1]` On a `tmux` host, `repo-session` behaves exactly as on master.
- **R5.** `[PR1]` `repo-sessions.service` gains `After=rex.service rex.socket`; its `ExecStart` is unchanged.
- **R6.** `[PR1]` `config/rex/init.lua` sets `resume.trust.claude.dir` to `~/git-repos/personal`, keeps `--remote-control`, keeps `--name` with one value, and loads `clients.lua` only when it exists; `setup_user` links it to `~/.config/rex/init.lua` on every `HAS_DEVTOOLS` machine and WARNs when `rex config check` exits non-zero.
- **R7.** `[PR1]` `config/rex/clients.lua` declares hosts `claude` (`ssh://claude`) and `workstation` (`ssh://workstation`) and an action `repo-sessions` that runs `ssh <host> .local/bin/repo-session --detached --all` for each through `rex.exec` and reports each host's result; `setup_user` links it only on the hostnames in `REX_CLIENT_HOSTS` (`studio studio-1 laptop laptop-1 reception reception-1`).
- **R8.** `[PR1]` Doctor, on a `rex` host: FAIL when both `rex.service` and `rex.socket` are inactive or linger is off; WARN naming each listed repo with no Rex session of that label. On a `REX_CLIENT_HOSTS` Mac: FAIL when `~/.config/rex/clients.lua` is not this repo's link.
- **R9.** `[ai-config]` `rex-session-start.sh` passes Claude's SessionStart payload to `rex __internal session-start` on stdin and still prints only its fixed note or caveat into the session context.
- **R10.** `[PR2]` The tmux backend, `REPO_SESSION_BACKEND`, `tests/mocks/tmux`, the tmux-path tests and the Claude tabs of the three Warp launch configs are removed, and ADR-0059 is marked superseded for its session half.
- **R11.** `[PR1]` Each R item above in PR1 has a bats test that fails against master, with `rex` reached only through the `_REX_BIN` seam and `tests/mocks/rex`.
- **V1.** On claude after flipping it to `rex`: a fresh `repo-session --detached --all` creates 7 sessions labelled by repo; a second run creates none.
- **V2.** On claude: `rex block call -b <claude pane> program_resume_records` shows a trusted record for `claude --resume <uuid> --name <repo> --remote-control`; after `systemctl --user restart rex.service` the same conversation is back in each pane.
- **V3.** From reception (work network): Rex.app connects to host `claude` through the Cloudflare route and lists the repo sessions; the `repo-sessions` action recreates a session killed beforehand.
- **V4.** From the studio and laptop on the home LAN: same as V3, direct route.
- **V5.** `ssh -v claude true 2>&1 | grep 'kex: algorithm'` on each client Mac reports `mlkem768x25519-sha256` (or another hybrid PQ method), since Rex's `ssh://` transport uses that same `ssh`.
- **N1.** No Rex network listener (Tailscale, tailnet, plain HTTP, VPN): ssh is the only transport.
- **N2.** Never both backends on one host at once.
- **N3.** No change to non-Claude Warp tabs or to Warp itself.
- **N4.** `rex skill setup` is never run; ai-config's pinned rex skill stays.
- **N5.** No change to ADR-0059's LAN routing (`.ssh/config` host-key pinning and the Cloudflare route).
