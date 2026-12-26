# Limit the memory of Claude sessions

- **Date:** 2026-12-25
- **Repo:** dotfiles

## Problem

Seven Claude sessions and a proof audit share `claude` (247 GiB of RAM, 628 GiB of swap). A command that an agent starts has no memory limit.

- On 2026-11-15 a test run in the math session grew to 239 GB. The kernel ended it. systemd then ended everything else in the session's scope, because the default is `OOMPolicy=stop`, and a session that had run for nine days was gone.
- On 2026-10-30 a reviewer's probe took 138 GB. Enough was free, so nothing broke.

Audits now take up to 150 GiB for hours, so less is free. When the whole machine runs out, the kernel usually ends the largest process, and that is the audit.

ai-config#445 limits one program, the mutation gate. Both incidents came from other commands.

## Measurements (2026-12-25, systemd 259, tmux 3.6)

The tests ran on `claude` in a private `systemd --user` instance inside a scope of 400 to 600 MB, not in the live one.

| Question | Result |
| --- | --- |
| Where do tmux sessions run (`claude`)? | Each pane is in its own `tmux-spawn-<uuid>.scope`, with `OOMPolicy=stop` and no limit. The tmux server is outside them, in `repo-sessions.service` |
| Where do Rex sessions run (`workstation`)? | Each terminal is in `rex.service/terminal-<uuid>`. Rex's unit already has `OOMPolicy=continue`, and no limit. Rex creates the terminal groups itself, so no systemd file reaches one of them |
| Does a drop-in folder for the name prefix apply to tmux's scopes? | Yes: `tmux-spawn-.scope.d/` applied to `tmux-spawn-aaaa-bbbb.scope` |
| What happens to a runaway in a tmux-like scope? | It was ended (exit 137), and the shell that started it went on |
| And with one limit on a Rex-like service with two terminals? | Only the runaway was ended (137). The other program and the shell in its own terminal, the other terminal and the service went on |
| Does it need new sessions? | No. After `systemctl --user daemon-reload` a scope and a service that were already running had the new limits. Without a reload a new scope did not get them |
| Where do audits run? | In their own scopes, beside the sessions. The limit is 128 GiB in math-proofs' code and 150 GiB for the trial that runs now |
| What do sessions hold? | Now 0.1 to 0.4 GiB of program memory each, up to 6.9 GiB of files on tmpfs, up to 3 GiB of swap. Peaks since the sessions began are 1 to 95 GiB, page cache included, which the kernel takes back before it ends anything |

What the sessions reported as their largest jobs, from their own records:

| Job | Peak |
| --- | --- |
| math-proofs, one test file with 76 Lean workers | 37.9 GiB less available, 0.5 GiB for each worker |
| math, collatz N=10 | 37.3 GiB |
| math, goldbach N=6 with its table | 31.9 GiB |
| math, pi at 10^10 digits | over 63 GiB, unfinished |
| math, prime N=11 | 50 MiB, and a file of 45.5 GiB, which counts when it is on tmpfs |
| math-proofs, the whole `make test-python`; `make audit-mathlib`; cargo builds of all crates | not measured |

math-proofs also has a reading of 94 GiB for 48 Lean workers, 2 GiB each. That is most likely the sum of the processes' resident memory, which counts the shared library files once for each process: four workers that import `Lean` add up to 6.2 GiB, and hold 0.37 GiB of their own (four that import `Mathlib`: 25.1 and 1.07 GiB).

## Decision

Two drop-in files, one for each way in which sessions run. `claude` runs tmux today and is planned to move to Rex, `workstation` runs Rex.

`~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf`, for each session:

```ini
[Scope]
OOMPolicy=continue
MemoryMax=25%
MemorySwapMax=8G
```

`~/.config/systemd/user/rex.service.d/memory.conf`, for all sessions of the machine together:

```ini
[Service]
MemoryMax=40%
MemorySwapMax=16G
```

- **25% for one tmux session** is 62 GiB on `claude`. One runaway beside an audit of 150 GiB is 212 GiB of 247. The operator approved this file and this number on 2026-12-25.
- **40% for all Rex sessions** is 99 GiB on `claude` and 49 GiB on `workstation`. Beside an audit of 128 GiB that is 227 GiB, also with several runaways at once. Beside one of 150 GiB it is 249 GiB, 2 more than there is. This file is new since the operator's approval.
- **A limit on swap**, because without one a runaway would move into 628 GiB of swap and slow the machine instead of ending.
- Both count all that a session starts: agents' commands, subagents, MCP servers and files on tmpfs.

**Rejected:**

- **A hook that wraps each Bash command, or a `ulimit` in the shell's start file.** It misses MCP servers, counts each process on its own, and is code in the path of every command.
- **Only `OOMPolicy=continue`.** The session would survive, but a runaway could still take the machine and the audit with it.
- **A limit for each Rex terminal,** written into Rex's own groups by a hook at session start. It would be per session, but it reaches into what Rex manages, and it does not bound several runaways.
- **Only the Rex file,** because tmux goes away. The move has no date, and until then `claude` would have nothing.

## Design

1. `config/systemd/` holds both files. `_repo_sessions_install_linux` links them and reloads the user manager, as it does today for `repo-sessions.service`, on every host that has an entry in `config/repo-sessions.sh`, before the check that returns early when the unit is already enabled. Both are linked on both kinds of host: a file whose unit does not exist does nothing, and a host that changes its backend is covered at once.
2. `_doctor_check_repo_sessions` asks systemd for the effective values, not for the files: in the tmux arm for each running `tmux-spawn-*.scope`, in the Rex arm for `rex.service`. So it also notices when tmux gives its scopes another name.
3. A job that needs more runs in its own scope: `systemd-run --user --scope -p MemoryMax=<n>G -p MemorySwapMax=0 <command>`. That scope is beside the session, so the session's limit does not bind it.

**What stays possible:**

- A session that runs two large jobs at once can reach its limit. Two runs of math-proofs' Lean tests need about 54 GiB by a line through two measured points (8.4 GiB, and 0.39 GiB for each of 48 workers, for each run).
- Near its limit a session gets slower before anything is ended, because the kernel takes back page cache first.
- Several runaway tmux sessions at once can still fill the machine.
- Under one limit for all Rex sessions, a runaway can cost another session its larger job: the kernel ends the largest process under the limit.
- A runaway made of many small processes can cost Claude's own process, of about 0.4 GiB, before the last of them.
- A command that starts its own scope has only the limit that it sets.

## Requirements

- **R1.** `config/systemd/tmux-spawn-memory.conf` holds a `[Scope]` section with exactly the settings `OOMPolicy=continue`, `MemoryMax=25%` and `MemorySwapMax=8G`; `config/systemd/rex-memory.conf` holds a `[Service]` section with exactly the settings `MemoryMax=40%` and `MemorySwapMax=16G`; comments in both say why.
- **R2.** On a Linux host with an entry in `config/repo-sessions.sh`, `install_repo_sessions` links the first file to `~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf` and the second to `~/.config/systemd/user/rex.service.d/memory.conf`, and then runs `systemctl --user daemon-reload`, also when `repo-sessions.service` is already enabled. A second run changes no file. A failed `mkdir`, link or reload logs a warning and returns 1.
- **R3.** On a host whose backend is `tmux`, doctor warns `no memory limit on: <scope names> — run: ./setup_env.sh -t setup_user` when a running `tmux-spawn-*.scope` has `MemoryMax=infinity` or an `OOMPolicy` other than `continue`, and warns `no tmux-spawn scope found, so no session has a memory limit` when one of the host's tmux sessions exists but no such scope does.
- **R4.** On a host whose backend is `rex`, doctor warns `no memory limit on rex.service — run: ./setup_env.sh -t setup_user` when `rex.service` is active with `MemoryMax=infinity` or an `OOMPolicy` other than `continue`.
- **R5.** The bats tests cover R2, R3 and R4 with a fake `systemctl`; no test reaches the user's real systemd or `~/.config`.
- **R6.** `README.md` says in the section on repo sessions what both limits are, that files in `/tmp` count where it is a tmpfs, and how a job that needs more is started. An ADR records the decision, the numbers and what stays possible.
- **V1.** After the merge, on `claude`: every running `tmux-spawn-*.scope` shows a `MemoryMax` of 25% of RAM, a `MemorySwapMax` of 8 GiB and `OOMPolicy=continue`; the Claude processes and the audits' scopes that ran before the reload run after it, with the same process ids. The plan records both.
- **V2.** After the merge, on `workstation`: `rex.service` shows a `MemoryMax` of 40% of RAM and a `MemorySwapMax` of 16 GiB, with the same `MainPID` and the same Claude process id as before.
- **V3.** A week after the merge, the plan records `max` and `oom_kill` from `memory.events` and `anon` and `shmem` from `memory.stat` of every session scope on `claude` and of `rex.service` on `workstation`, and for each kill what was ended. `memory.peak` does not count as evidence, because it holds page cache. A kill of a legitimate job, or one that the limit slows into its own timeout, reopens the numbers.
- **V4.** On `claude`, in the scope of the session that does the work, with its limit lowered for the test through `systemctl --user set-property --runtime` to at most 4 GiB above its use: a command that allocates without end is ended, and the session goes on. The plan records the kernel's log line, and that the limit is back at 25%.
- **N1.** Nothing restarts a session, the tmux server, `repo-sessions.service`, `rex.service` or an audit.
- **N2.** No limit on other units, on `app.slice`, `user@.service` or `system.slice`, and none on CPU.
- **N3.** No hook, no change to Claude's settings, and nothing that writes into Rex's own groups.
- **N4.** `/etc` and Rex's packaged unit are not changed.
