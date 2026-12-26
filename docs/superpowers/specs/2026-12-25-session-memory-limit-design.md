# Limit the memory of tmux sessions

- **Date:** 2026-12-25
- **Repo:** dotfiles
- **Approved:** 2026-12-25

## Problem

Seven Claude sessions and a proof audit share `claude` (247 GiB of RAM, 628 GiB of swap). A command that an agent starts has no memory limit, and two different killers end whole sessions.

**The kernel, and then systemd.** The kernel ends the largest process when memory runs out. systemd then ends everything else in that process's scope, because the default is `OOMPolicy=stop`.

- 2026-11-15: a test run in the math session reached 239 GB. The session, nine days old, was gone.
- 2026-11-23: the kernel ended a program in a session's scope that had peaked at 227 GB. The session, five days old, was gone.

**`systemd-oomd`.** Ubuntu's package tells it to watch `user@.service` and to end a whole scope or service there when tasks stall on memory for more than 50% of 20 seconds. It ignores `OOMPolicy` and every `MemoryMax`.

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
| Does it need new sessions? | No. After `systemctl --user daemon-reload` a running scope had the new settings and the same process. After the file was removed and a second reload, everything was as before |
| Where is the tmux server? | In `repo-sessions.service`, one process for all seven sessions. When a private tmux server was killed, its pane's process was gone within a second |
| What does `systemd-oomd` end when scopes opt out with `ManagedOOMPreference=omit`? | By its source, the next service. On `claude` that is a running proof job and then the tmux server (two reviewers) |
| Does it watch this user now? | No, by accident. `oomctl` lists only `user@995.service`. A user `daemon-reload` at 13:42 took `user@1000.service` off its list, although the setting still reads `kill`. By the source, a reload of the system manager, a restart of `systemd-oomd` or a reboot puts it back |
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

Two drop-in files, on every Linux host with an entry in `config/repo-sessions.sh`.

`~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf`, for each tmux session:

```ini
[Scope]
OOMPolicy=continue
MemoryMax=25%
MemorySwapMax=8G
```

`/etc/systemd/system/user@.service.d/50-no-pressure-kill.conf`, for all users of the machine:

```ini
[Service]
ManagedOOMMemoryPressure=auto
```

- **25%** is 62 GiB on `claude`. One runaway beside an audit of 150 GiB is 212 of 247.
- **8 GiB of swap**, because without a limit a runaway would move into 628 GiB of swap instead of ending.
- **`auto`** is systemd's own default. It undoes the `kill` that Ubuntu's package sets, so `systemd-oomd` no longer ends anything of a user. That covers scopes, services and Rex's terminals, and leaves no wrong target.

The operator approved the first file and the 25% on 2026-12-25, and the second file, with `sudo`, on the same day.

**Rejected:**

- **A hook that wraps each Bash command, or a `ulimit`.** It misses MCP servers, counts each process on its own, and is code in the path of every command.
- **Only `OOMPolicy=continue`.** A runaway could still take the machine and the audit with it.
- **`ManagedOOMPreference=omit` for scopes.** The tmux server would be next. For scopes and services together it does not reach the terminals of Rex.
- **Leave `systemd-oomd` as it is.** Everything that it ended on `claude` since November was a session or an audit.
- **A smaller `/tmp`,** so that a writer gets an error before the session reaches its limit. All sessions share `/tmp`, and it holds 39 GiB now.
- **A limit for Rex, now.** `workstation` has had no kill, and `rex.service` already has `OOMPolicy=continue`. Rex makes the groups of its terminals itself, so no systemd file sets a limit for one session.

## Design

1. `config/systemd/tmux-spawn-memory.conf` holds the first file. `_repo_sessions_install_linux` links it and reloads the user manager, before the check that returns early when the unit is already enabled. On a Rex host it does nothing until tmux makes a scope.
2. The second file is written by its own function in `lib/repo_sessions.sh`, in the way of `_install_ubuntu_tmp_inodes`: write with `sudo tee`, read back, reload the system manager. It does nothing where Ubuntu's `10-oomd-user-service-defaults.conf` does not exist.
3. `_doctor_check_repo_sessions` asks systemd for the effective values, not for the files: of each running `tmux-spawn-*.scope`, so that it also notices when tmux gives its scopes another name, and of `user@<uid>.service`.
4. An agent has to know what happened. A command that is ended prints `Killed` and exits 137, but in a pipe it can look like an empty success. So ai-config's `core.md`, which every session loads, gets one rule, in the words that the operator approves:

   > A command that ends with 137, 143, `Killed` or unexpectedly empty output may have hit a memory limit. A tmux session has 25% of RAM, files in `/tmp` included. Before you read it as a result, run `journalctl -k --since -10min -g oom-kill: | grep -oE '(oom|task)_memcg=[^,]*'`. It names the groups that lost a process; yours is in `/proc/self/cgroup`. Run a bigger job in its own scope, with at most what `free -g` shows as available: `systemd-run --user --scope -q --collect -p MemoryMax=<n>G -p MemorySwapMax=0 bash -c '<command>'`. Write files of more than 10 GB to `/var/tmp`, not `/tmp`.

**What stays possible:**

- A machine that stalls on memory is no longer rescued. The running audit has a limit on memory but none on swap, and holds 104 GiB of swap already. Such a program can make `claude` slow for a long time, until most of the 628 GiB of swap is used.
- A session that writes about 70 GiB to `/tmp` loses Claude before the writer, because ending a process does not free its files. They go on counting until someone deletes them. Before this change such a session lived until `/tmp` was full. The most that a session holds there now is 7 GiB, and the largest known file is 45.5 GiB.
- Several runaway sessions at once can still fill the machine, and the audit can then be the one that the kernel ends.
- Two large jobs in one session can reach the limit. Two runs of math-proofs' Lean tests need about 54 GiB by its own estimate. Near the limit a session gets slower first, because the kernel takes back page cache.
- A runaway made of many small processes can cost Claude's own process before the last of them.
- A command that starts its own scope has only the limit that it sets, and Rex sessions have none.

## Requirements

- **R1.** `config/systemd/tmux-spawn-memory.conf` holds a `[Scope]` section with exactly the settings `OOMPolicy=continue`, `MemoryMax=25%` and `MemorySwapMax=8G`, and comments that say why.
- **R2.** On a Linux host with an entry in `config/repo-sessions.sh`, `install_repo_sessions` links that file to `~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf` and then runs `systemctl --user daemon-reload`, also when `repo-sessions.service` is already enabled. A second run changes no file. A failed `mkdir`, link or reload logs a warning and returns 1.
- **R3.** On the same hosts, when `/usr/lib/systemd/system/user@.service.d/10-oomd-user-service-defaults.conf` exists, `install_repo_sessions` writes `/etc/systemd/system/user@.service.d/50-no-pressure-kill.conf` with `sudo`, with a comment that says why, a `[Service]` section and exactly the setting `ManagedOOMMemoryPressure=auto`; reads it back; and runs `sudo systemctl daemon-reload`. It writes only when the content differs, and it reloads when it wrote or when `ManagedOOMMemoryPressure` of `user@<uid>.service` is not `auto`. A failed step logs a warning and returns 1. Without the packaged file it does nothing and says so.
- **R4.** Doctor warns `memory limit wrong on: <scope names> — run: ./setup_env.sh -t setup_user` when a running `tmux-spawn-*.scope` has a `MemoryMax` that is not a number of bytes within 1% of a quarter of `MemTotal`, a `MemorySwapMax` other than 8589934592 or an `OOMPolicy` other than `continue`; an empty value counts as wrong. On a host whose backend is `tmux` it warns `no tmux-spawn scope found, so no session has a memory limit` when one of the host's tmux sessions exists but no such scope does. While `systemd-oomd` is active it warns `systemd-oomd can end whole sessions — run: ./setup_env.sh -t setup_user` unless `ManagedOOMMemoryPressure` of `user@<uid>.service` is `auto`.
- **R5.** The bats tests cover R2, R3 and R4 with a fake `systemctl`, with a wrong number and with an empty value among the cases of R4, and with the right file but the value still `kill` among those of R3; no test reaches the user's real systemd, `sudo`, `/etc` or `~/.config`.
- **R6.** `README.md` says in the section on repo sessions what the limit is, that files in `/tmp` count, how a job that needs more is started, and that `systemd-oomd` no longer watches users. An ADR records the decision, the incidents, the numbers and what stays possible.
- **R7.** The Backlog in `docs/superpowers/README.md` has a row that Rex sessions have no memory limit, to be answered before `claude` moves to Rex, with the facts from "Rejected" above.
- **V1.** Before the user reload on `claude`, no session scope holds more `anon` and `shmem` together than 50 GiB. After it, every running `tmux-spawn-*.scope` has the three settings. The seven Claude processes, the tmux server and the running audit, if there is one, have the same process ids as before. The plan records the lists, and an empty list is a failure.
- **V2.** On `claude`, in the scope of the session that does the work, with its limit lowered through `systemctl --user set-property --runtime` to at most 4 GiB above its use: a command that allocates without end is ended, and the session goes on. The plan records the line that the command of the rule in Design 4 prints, and doctor passes after the limit is back.
- **V3.** A week after the merge, the plan records, since the merge: every `oom-kill:` line of the kernel whose `oom_memcg` is a `tmux-spawn` scope or an audit's, every one with `constraint=CONSTRAINT_NONE`, and every kill by `systemd-oomd`, each with what was lost; the line of V2 must be among them. A kill of a legitimate job reopens the decision.
- **V4.** The rule of Design 4 is in ai-config's `core.md`, in the operator's approved words, before the reload of V1.
- **V5.** On `claude`, `oomctl` lists `user@995.service` before R3's file is installed. After the install, before any restart of `systemd-oomd`, it lists no `user@` unit. The same is checked on `workstation` when `setup_user` runs there; if `oomctl` lists no `user@` unit there before the install, `systemd-oomd` is restarted first, so that the check has something to lose. The absence of `user@1000.service` alone proves nothing, because a user reload removes it too.
- **N1.** Nothing restarts a session, the tmux server, `repo-sessions.service`, `rex.service` or an audit.
- **N2.** No limit on other units, on `app.slice`, `user@.service` or `system.slice`, and none on CPU.
- **N3.** No hook and no change to Claude's settings.
- **N4.** In `/etc` only the file of R3 is written. The packaged units and `oomd.conf` are not changed, `systemd-oomd` is not removed or disabled, and nothing in another repository changes but the rule of V4.

## Multi-Lens Review

### Round 1

Reviewed at commit: `9ce7bdfb` (the version with a Rex file and without `systemd-oomd`)

### Goal-Fit

Finding: Worth building. (1) `systemd-oomd` was missing. (2) The check after a week could pass on nothing. (3) The Rex file has no incident behind it: defer it. (4) The incident of 2026-11-23 was missing.
Assumption: A session at its limit is ended by the kernel before pressure stays above 50% for 20 s. The reviewer did not test it, because the test could end live sessions.
Author response: (1) R3; with it the assumption no longer decides whether a session lives. (2) V3 reads the journals. (3) Deferred, R7. (4) Added.
Disposition: Addressed (operator, 2026-12-25: "Yes")

### Ergonomics

Finding: (1) A command that is ended does not say why, and in a pipe it can look like a success. (2) Doctor did not look at Rex on a host that has both. (3) Doctor ignored swap.
Assumption: The jobs that nobody measured fit in 62 GiB.
Author response: (1) Design 3, V4. (2) No Rex file any more. (3) R4. The assumption stays open: V3 answers it from real use, and the rule says how to run a bigger job.
Disposition: Addressed (operator, 2026-12-25: "Yes")

### Risk

Finding: (1) `systemd-oomd`, as above. (2) Files on tmpfs can cost the session its Claude process. (3) Checks could pass on nothing. (4) The numbers for `workstation` did not add up.
Assumption: As in Goal-Fit.
Author response: (1) as above. (2) Not solved: named under "What stays possible", and the rule sends large files to `/var/tmp`. (3) R4, V3. (4) No Rex file any more.
Disposition: Addressed (operator, 2026-12-25: "Yes")

### Round 2

Reviewed at commit: `2a07ffc6` (the version with `ManagedOOMPreference=omit` for scopes), one fresh reviewer.

### Goal-Fit and Risk

Finding: (1) `omit` for scopes leaves the tmux server as a target, and with it all sessions. (2) The rule's check looked at the wrong counter for jobs in their own scope, and that counter never goes down. (3) Two checks could pass on empty lists. (4) The arm that removes links on Rex hosts is not worth its code. (5) A smaller `/tmp` was not weighed.
Assumption: With scopes marked, pressure stays low enough that `systemd-oomd` never reaches the tmux server.
Author response: (1) R3 replaces `omit`, and the assumption is gone with it. (2) The rule reads the kernel's journal, and has a bound for the bigger job. (3) V1, V3. (4) Cut. (5) Rejected with a reason.
Disposition: Addressed (operator, 2026-12-25: "Yes")

## External Review

### Round 1 (reviewed at `9ce7bdfbfd5eaf76f67d4ecdd542fcb8d1760bf4`)

Report: [round1.md](2026-12-25-session-memory-limit-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed twice | First `omit` for scopes, which round 2 refused; now R3 | not accepted, see F2.1 | Addressed ("Yes") |
| F1.2 | Kept, named | "What stays possible"; the rule sends large files to `/var/tmp`; V2 proves the program-memory case only | accepted | Addressed ("Yes") |
| F1.3 | Fixed | Design 3 and V4: the rule is in `core.md`, which every session loads | accepted | Addressed ("Yes") |
| F1.4 | Fixed | R4 compares all four values with the expected ones; no Rex arm any more | accepted | Addressed ("Yes") |
| F1.5 | Fixed | V1 checks `anon` and `shmem` before the reload | accepted | Addressed ("Yes") |
| F1.6 | Fixed | The Rex file is deferred, R7 | accepted | Addressed ("Yes") |
| F1.7 | Fixed | As F1.6 | accepted | Addressed ("Yes") |

### Round 2 (reviewed at `2a07ffc64dc91402611c4d25a41e53599bbc429d`)

Report: [round2.md](2026-12-25-session-memory-limit-design.external-review/round2.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F2.1 | Fixed | The operator chose the reviewer's first route: R3, N4 | accepted | Addressed ("Yes") |
| F2.2 | Fixed | Measurements; V5 uses `user@995.service` as its control | accepted | Addressed ("Yes") |
| F2.3 | Fixed | First item under "What stays possible" | accepted | Addressed ("Yes") |
| F2.4 | Fixed | The rule reads the kernel's journal of the last ten minutes | not accepted, see F3.2 | Addressed ("Yes") |

### Round 3 (reviewed at `2d8f3c96e1a54b7697ae4e5de9e2f5b726c7fd8a`)

Report: [round3.md](2026-12-25-session-memory-limit-design.external-review/round3.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F3.1 | Fixed | R3 reloads by effect; the case is in R5 | unjudged | Addressed ("Yes") |
| F3.2 | Fixed | The rule names 143 and prints the groups; run on `claude` with a job of its own | unjudged | Addressed ("Yes") |
| F3.3 | Fixed | V5 looks before any restart | unjudged | Addressed ("Yes") |
| F3.4 | Fixed | V5 makes a control on `workstation` when it has none | unjudged | Addressed ("Yes") |
| F3.5 | Fixed | V3 names the lines that count | unjudged | Addressed ("Yes") |

Stopped: reviewer recommended stopping in round 3

## Amendments

- finding R5 (2026-12-25, reviewer A): DIFFERS — The required cases are covered with a fake systemctl, but the test 'oomd: the seams are ignored outside bats' (tests/setup_env/repo_sessions.bats:627) sets BATS_TEST_TMPDIR='' so the function uses the real paths: on a host with the packaged file it runs cmp on the real /etc/systemd/system/user@.service.d/50-no-pressure-kill.conf (read only; sudo and systemctl are recorders), while the requirement says no test reaches /etc.
- R5 -> The bats tests cover R2, R3 and R4 with a fake `systemctl`, with a wrong number and with an empty value among the cases of R4, and with the right file but the value still `kill` among those of R3; no test runs the real `systemctl` or `sudo`, and none writes to `/etc` or the user's real `~/.config`. — the test that proves that the seams are ignored outside bats has to read the real path in `/etc`, and passes with and without the file there

## Spec alignment (2026-12-25)

- spec: docs/superpowers/specs/2026-12-25-session-memory-limit-design.md
- anchor: f4aeddef2cb79bc10a0b77c8223db86a00cdccc9
- in scope: R1, R2, R3, R4, R5, R6, R7
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R5 | A | DIFFERS | The required cases are covered with a fake systemctl, but the test 'oomd: the seams are ignored outside bats' (tests/setup_env/repo_sessions.bats:627) sets BATS_TEST_TMPDIR='' so the function uses the real paths: on a host with the packaged file it runs cmp on the real /etc/systemd/system/user@.service.d/50-no-pressure-kill.conf (read only; sudo and systemctl are recorders), while the requirement says no test reaches /etc. | - R5 -> The bats tests cover R2, R3 and R4 with a fake `systemctl`, with a wrong number and with an empty value among the cases of R4, and with the right file but the value still `kill` among those of R3; no test runs the real `systemctl` or `sudo`, and none writes to `/etc` or the user's real `~/.config`. — the test that proves that the seams are ignored outside bats has to read the real path in `/etc`, and passes with and without the file there |

### Reviewed

- none

### Verifications

- V1: after the merge, on claude
- V2: after the merge, on claude
- V3: 2027-01-01
- V4: before the reload of V1
- V5: after the merge; user@995.service is on the list of oomctl on 2026-12-25
