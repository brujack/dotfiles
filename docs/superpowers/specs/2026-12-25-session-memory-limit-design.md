# Limit the memory of tmux sessions

- **Date:** 2026-12-25
- **Repo:** dotfiles

## Problem

Seven Claude sessions and a proof audit share `claude` (247 GiB of RAM, 628 GiB of swap). A command that an agent starts has no memory limit, and two different killers end whole sessions.

**The kernel, and then systemd.** The kernel ends the largest process when memory runs out. systemd then ends everything else in that process's scope, because the default is `OOMPolicy=stop`.

- 2026-11-15: a test run in the math session reached 239 GB. The session, nine days old, was gone.
- 2026-11-23: the kernel ended a program in a session's scope that had peaked at 227 GB. The session, five days old, was gone.

**`systemd-oomd`.** Ubuntu's default lets it end a whole scope under `user@.service` when tasks there stall on memory for more than 50% of 20 seconds. It ignores `OOMPolicy`.

- 2026-12-08: three sessions within 30 minutes. Two of them were three weeks old.
- 2026-12-25, 00:56: an audit inside its own limit of 150 GiB, because it was swapping. The audit that runs now is in the same state: 149 of 150 GiB and 104 GiB of swap.

ai-config#445 limits one program, the mutation gate. None of these came from it.

## Measurements (`claude`, 2026-12-25, systemd 259, tmux 3.6)

The tests ran in a private `systemd --user` instance inside a scope of 300 to 600 MB, not in the live one.

| Question | Result |
| --- | --- |
| Where do tmux sessions run? | Each pane is in its own `tmux-spawn-<uuid>.scope`, with `OOMPolicy=stop` and no limit. The tmux server is outside them |
| Does a drop-in folder for the name prefix apply? | Yes: `tmux-spawn-.scope.d/` applied to `tmux-spawn-aaaa-bbbb.scope` |
| What happens to a runaway? | It was ended (exit 137), and the shell that started it went on |
| Can a scope opt out of `systemd-oomd`? | Yes. `ManagedOOMPreference=omit` in `scope.d/` set the mark `user.oomd_omit` on a session-like and on an audit-like scope. The manual says that it is respected when the scope and `user@.service` have the same owner, and here they have. That `systemd-oomd` then spares them was not tested |
| Does it need new sessions? | No. After `systemctl --user daemon-reload` running scopes had the new settings and the same processes, and the audit-like scope kept its own `MemoryMax`. After the files were removed and a second reload, everything was as before |
| What do sessions hold? | 0.1 to 0.4 GiB of program memory each, up to 6.9 GiB of files on tmpfs, up to 3 GiB of swap |
| What if a command fills `/tmp`? | `/tmp` is a tmpfs of 124 GiB. Ending a process does not free its files, so the kernel ended the other programs in the scope first and the writer last (two reviewers, each with a probe) |

What the sessions reported as their largest jobs:

| Job | Peak |
| --- | --- |
| math-proofs, one test file with 76 Lean workers | 37.9 GiB less available |
| math, collatz N=10 | 37.3 GiB |
| math, goldbach N=6 with its table | 31.9 GiB |
| math, pi at 10^10 digits | over 63 GiB, unfinished |
| math, prime N=11 | 50 MiB, and a file of 45.5 GiB |
| math-proofs, the whole `make test-python`; `make audit-mathlib`; cargo builds of all crates | not measured |

## Decision

Two drop-in files under `~/.config/systemd/user/`, on hosts whose sessions run in tmux. Today that is `claude`.

`tmux-spawn-.scope.d/memory.conf`, for each session:

```ini
[Scope]
OOMPolicy=continue
MemoryMax=25%
MemorySwapMax=8G
```

`scope.d/oomd.conf`, for every scope of the user, sessions and audits alike:

```ini
[Scope]
ManagedOOMPreference=omit
```

- **25%** is 62 GiB. One runaway beside an audit of 150 GiB is 212 of 247. The operator approved this file and this number on 2026-12-25.
- **8 GiB of swap**, because without a limit a runaway would move into 628 GiB of swap instead of ending.
- **`omit` for all scopes at once.** If only sessions opted out, the audit would be the only one left to end. `systemd-oomd` guards against a machine that stalls on memory. Sessions and audits now have limits of their own, and the kernel still ends a process when memory runs out. This file is new since the operator's approval.

**Rejected:**

- **A hook that wraps each Bash command, or a `ulimit`.** It misses MCP servers, counts each process on its own, and is code in the path of every command.
- **Only `OOMPolicy=continue`.** A runaway could still take the machine and the audit with it.
- **`avoid` in place of `omit`.** When every scope is marked `avoid`, one of them is still chosen.
- **A limit for Rex, now.** `workstation` has had no kill, `rex.service` already has `OOMPolicy=continue`, and Rex makes the groups of its terminals itself, so neither a limit for one session nor `omit` reaches them. On a Rex host `scope.d/oomd.conf` would even do harm: audits would opt out, and only the Rex sessions would be left to end. So these files belong to tmux hosts only, and the move of `claude` to Rex needs its own answer first.

## Design

1. `config/systemd/` holds both files. On a host whose backend is `tmux`, `_repo_sessions_install_linux` links them and reloads the user manager, before the check that returns early when the unit is already enabled. On a host whose backend is `rex` it removes the two links if they are this repo's, and reloads if it removed one.
2. The tmux arm of `_doctor_check_repo_sessions` asks systemd for the effective values of each running `tmux-spawn-*.scope`, not for the files. So it also notices when tmux gives its scopes another name.
3. An agent has to know what happened. A command that is ended prints `Killed` and exits 137, but in a pipe it can look like an empty success. So ai-config's `core.md`, which every session loads, gets one rule, in the words that the operator approves:

   > A command that ends with 137, `Killed` or unexpectedly empty output may have hit its session's memory limit (25% of RAM, files in `/tmp` included). Before you read it as a result, look for `oom_kill` above 0 in `/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)/memory.events`. Run a bigger job in its own scope: `systemd-run --user --scope -q --collect -p MemoryMax=<n>G -p MemorySwapMax=0 bash -c '<command>'`. Write files of more than 10 GB to `/var/tmp`, not `/tmp`.

**What stays possible:**

- A session that writes about 70 GiB to `/tmp` loses Claude before the writer, and the files go on counting until someone deletes them. Before this change such a session lived until `/tmp` was full. The most that a session holds there now is 7 GiB.
- Several runaway sessions at once can still fill the machine, and the audit can then be the one that the kernel ends.
- Two large jobs in one session can reach the limit. Two runs of math-proofs' Lean tests need about 54 GiB by its own estimate. Near the limit a session gets slower first, because the kernel takes back page cache.
- A runaway made of many small processes can cost Claude's own process before the last of them.
- A command that starts its own scope has only the limit that it sets, and `systemd-oomd` no longer ends it.

## Requirements

- **R1.** `config/systemd/tmux-spawn-memory.conf` holds a `[Scope]` section with exactly the settings `OOMPolicy=continue`, `MemoryMax=25%` and `MemorySwapMax=8G`; `config/systemd/scope-oomd.conf` holds a `[Scope]` section with exactly the setting `ManagedOOMPreference=omit`; comments in both say why, and in the second that it must not be used on a Rex host.
- **R2.** On a Linux host with an entry in `config/repo-sessions.sh` and the backend `tmux`, `install_repo_sessions` links the first file to `~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf` and the second to `~/.config/systemd/user/scope.d/oomd.conf`, and then runs `systemctl --user daemon-reload`, also when `repo-sessions.service` is already enabled. A second run changes no file. A failed `mkdir`, link or reload logs a warning and returns 1.
- **R3.** On a Linux host with an entry and the backend `rex`, `install_repo_sessions` creates neither link, removes each of the two that points into this repo, and runs `systemctl --user daemon-reload` after a removal; a file at one of these paths that is not this repo's link stays, with a warning.
- **R4.** On a host whose backend is `tmux`, doctor warns `memory limit wrong on: <scope names> — run: ./setup_env.sh -t setup_user` when a running `tmux-spawn-*.scope` has a `MemoryMax` that is not a number of bytes within 1% of a quarter of `MemTotal`, a `MemorySwapMax` other than 8589934592, an `OOMPolicy` other than `continue` or a `ManagedOOMPreference` other than `omit`; an empty value counts as wrong. It warns `no tmux-spawn scope found, so no session has a memory limit` when one of the host's tmux sessions exists but no such scope does.
- **R5.** The bats tests cover R2, R3 and R4 with a fake `systemctl`, with a wrong number and with an empty value among the cases of R4; no test reaches the user's real systemd or `~/.config`.
- **R6.** `README.md` says in the section on repo sessions what the limit is, that files in `/tmp` count, and how a job that needs more is started. An ADR records the decision, the incidents, the numbers and what stays possible.
- **R7.** The Backlog in `docs/superpowers/README.md` has a row that the move of `claude` to Rex must not happen before its sessions have an answer to a runaway and to `systemd-oomd` there, with the facts from "Rejected" above.
- **V1.** Before the reload on `claude`, no session scope holds more `anon` and `shmem` together than 50 GiB. After it, every running `tmux-spawn-*.scope` has the four settings, the running audit scope has `ManagedOOMPreference=omit` and its own `MemoryMax`, and the process ids of all Claude processes and of the audit are the same as before. The plan records both.
- **V2.** On `claude`, in the scope of the session that does the work, with its limit lowered through `systemctl --user set-property --runtime` to at most 4 GiB above its use: a command that allocates without end is ended, and the session goes on. The plan records the kernel's log line, and doctor passes after the limit is back.
- **V3.** A week after the merge, the plan records every line since the merge in the journals of the kernel, the user manager and `systemd-oomd` that names a killed process or scope, with what was lost. A kill of a legitimate job, or a session that `systemd-oomd` ended, reopens the decision.
- **V4.** The rule of Design 3 is in ai-config's `core.md`, in the operator's approved words, before the reload of V1.
- **N1.** Nothing restarts a session, the tmux server, `repo-sessions.service`, `rex.service` or an audit.
- **N2.** No limit on other units, on `app.slice`, `user@.service` or `system.slice`, and none on CPU.
- **N3.** No hook and no change to Claude's settings.
- **N4.** `/etc`, the packaged units and the configuration of `systemd-oomd` are not changed, and nothing in another repository but the rule of V4.

## Multi-Lens Review

Reviewed at commit: `9ce7bdfb` (the version with a Rex file and without `systemd-oomd`)

### Goal-Fit

Finding: Worth building. (1) `systemd-oomd` was missing. (2) The check after a week could pass on nothing. (3) The Rex file has no incident behind it: defer it. (4) The incident of 2026-11-23 was missing.
Assumption: A session at its limit is ended by the kernel before pressure stays above 50% for 20 s. The reviewer did not test it, because the test could end live sessions.
Author response: (1) `scope.d/oomd.conf`; with it the assumption no longer decides whether a session lives. (2) V3 reads the journals. (3) Deferred, R3 and R7. (4) Added.
Disposition:

### Ergonomics

Finding: (1) A command that is ended does not say why, and in a pipe it can look like a success. (2) Doctor did not look at Rex on a host that has both. (3) Doctor ignored swap.
Assumption: The jobs that nobody measured fit in 62 GiB.
Author response: (1) Design 3, V4. (2) No Rex file any more. (3) R4. The assumption stays open: V3 answers it from real use, and the rule says how to run a bigger job.
Disposition:

### Risk

Finding: (1) `systemd-oomd`, as above. (2) Files on tmpfs can cost the session its Claude process. (3) Checks could pass on nothing. (4) The numbers for `workstation` did not add up.
Assumption: As in Goal-Fit.
Author response: (1) as above. (2) Not solved: named under "What stays possible", and the rule sends large files to `/var/tmp`. (3) R4, V3. (4) No Rex file any more.
Disposition:

## External Review

### Round 1 (reviewed at `9ce7bdfbfd5eaf76f67d4ecdd542fcb8d1760bf4`)

Report: [round1.md](2026-12-25-session-memory-limit-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | `scope.d/oomd.conf` covers sessions and audits at once; R1, R2, R4, V1, V3 | unjudged | |
| F1.2 | Kept, named | "What stays possible"; the rule sends large files to `/var/tmp`; V2 proves the program-memory case only | unjudged | |
| F1.3 | Fixed | Design 3 and V4: the rule is in `core.md`, which every session loads | unjudged | |
| F1.4 | Fixed | R4 compares all four values with the expected ones; no Rex arm any more | unjudged | |
| F1.5 | Fixed | V1 checks `anon` and `shmem` before the reload | unjudged | |
| F1.6 | Fixed | The Rex file is deferred, R3 and R7 | unjudged | |
| F1.7 | Fixed | As F1.6 | unjudged | |
