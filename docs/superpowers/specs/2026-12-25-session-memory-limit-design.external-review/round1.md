Tools: Read, Bash, SubagentHandback

The mechanism is sound. Limiting the scope systemd already creates covers MCP servers, subagents and tmpfs with no code in the command path. `daemon-reload` reaching running scopes avoids restarts. The spec also separates `anon`/`shmem` from page cache, which most such specs get wrong. The first incident is real: the kernel log for 2026-11-15T21:52:05 shows `Killed process 3755795 (python3) ... anon-rss:239102520kB`. Keep the two-file shape and the rejected list.

Platform for all measurements: `claude`, systemd 259 (259.9-0ubuntu0.1), kernel 7.0.0-48-generic.

## F1.1 systemd-oomd is not in the spec; it kills whole scopes and ignores `OOMPolicy=continue`

**Defect.** The spec models one killer, the kernel. `systemd-oomd` is active on `claude` and watches `user@1000.service`, the parent of every session and audit. When memory pressure there exceeds 50% for 20 s, it kills every process in one chosen cgroup. A `MemoryMax` makes a job near its limit reclaim and stall, which is the pressure oomd acts on.

**Measured.**
- `systemctl show user@1000.service` gives `ManagedOOMMemoryPressure=kill`. The packaged drop-in sets `ManagedOOMMemoryPressureLimit=50%`, and the default duration is 20 s.
- `journalctl -u systemd-oomd` has 5 kill lines. Four, on 2026-12-08, name three different `tmux-spawn-*.scope` units. For two of them the user manager logged `systemd-oomd killed 13 process(es)` and `19 process(es) in this unit`.
- The fifth is from today, 00:56, and hit an audit that had its own limit: `Killed .../math-proofs-audit-c10m0-1124953-1.scope due to memory pressure for .../user@1000.service being 50.21% > 50.00% for > 20s`. Its `MemoryMax` was 150 GiB, its usage 149.9G and its swap peak 99.9G.
- The audit running now is also at its limit: 161051807744 of 161061273600 bytes, with 112 GB in swap.

**Failure.** A session job works at its 62 GiB limit and stalls for 20 s. oomd then kills either that whole session, Claude included, or the audit, which is already reclaiming heavily. Those are the two losses the spec exists to prevent. "Near its limit a session gets slower before anything is ended" describes the trigger as harmless.

**Not shown.** I did not reproduce an oomd kill from a session-sized limit. A 7 s probe (150 MB of work under a 100 MB limit) reached only `full avg10=2.84`. The evidence is today's audit kill, not my probe.

**Smallest fix.**
- Add oomd to Problem, Measurements and "What stays possible".
- Decide on `ManagedOOMPreference=` for the session scopes. `man systemd.resource-control` says it is respected here, because the scope and the monitored ancestor have the same owner (both UID 1000).
- `omit` on sessions alone leaves the audit as the likely victim, so the audit scopes need a decision too. That code is in math-proofs.
- Changes R1, R3 and V1. V3 must also read `journalctl -u systemd-oomd`: `oom_kill` in `memory.events` counts kernel kills, and a scope that oomd killed is gone before anyone reads its files.
- Check the same settings on `workstation`; I did not.

## F1.2 A runaway that writes to tmpfs kills Claude and the shell first

**Defect.** The spec says the runaway is ended and the session goes on. That holds for program memory only. Tmpfs pages count towards the limit, but killing a process does not free them, so the kernel kills one process after another, largest first. On `claude`, `/tmp` is a 124G tmpfs, larger than the 62 GiB limit plus 8 GiB of swap.

**Measured.** I used a scope with `OOMPolicy=continue`, `MemoryMax=100M` and `MemorySwapMax=8M`. It held a shell, an idle 30 MB process, and `dd` writing 200 MB to `/dev/shm`. Kernel kill order: `python3` (the idle bystander), then `shm.sh` (the session's shell), then `dd` (the culprit). The scope returned 137.

**Failure.** An idle session's largest process is Claude (0.1 to 0.4 GiB). A command that fills `/tmp` past the limit kills Claude first and the writer last. The file stays and stays charged, so later commands in that scope can be killed too. For Rex the charge sits in the one service that all sessions share. The spec's own table has a 45.5 GiB file from math prime N=11, so two such files are enough on `claude`. On `workstation` one nearly fills the 49 GiB, if `/tmp` is a tmpfs there.

**Smallest fix.** Add this case to "What stays possible", with the recovery step (delete the file from outside the session). Add a tmpfs variant to V4, or state in V4 that it proves the program-memory case only. If the case is not acceptable, large scratch files need a disk path; no setting in these two files fixes it.

## F1.3 Known jobs exceed the limits, and nothing tells the agents that start them

**Defect.** Design item 3 depends on agents using `systemd-run --scope` for large jobs. R6 puts that only in the dotfiles `README.md` and an ADR, which a math or math-proofs session does not load.

**Failure.** By the spec's own table, pi at 10^10 digits (over 63 GiB, unfinished) exceeds 62 GiB on `claude`. On `workstation`, two of the 32 to 38 GiB jobs exceed the 49 GiB that all Rex sessions share. The agent sees exit 137 with no reason and probably retries. V3 finds this a week later, after the lost work.

**Smallest fix.** Add a requirement that the repos with large jobs (math, math-proofs) carry the command in their `CLAUDE.md` or in the make targets that start those jobs. N3 does not forbid this. Three jobs are listed as "not measured"; measure them or run them in their own scope from the first day.

## F1.4 Doctor accepts any finite limit, and for Rex names a fix that cannot work

**Defect.** R3 and R4 test only for `MemoryMax=infinity` and `OOMPolicy`. A wrong number passes, and `MemorySwapMax` is never checked.

**Failure.**
- V4 lowers a live session's limit with `set-property --runtime`. If the restore is missed, that session keeps a limit of a few GiB and doctor reports it healthy.
- A scope with `MemorySwapMax=infinity` also passes, although the spec says a runaway would then move into 628 GiB of swap.
- R4 warns when `rex.service` has another `OOMPolicy` and says to run `setup_user`. R1's Rex file does not set `OOMPolicy`, so that command cannot repair it.

**Smallest fix.** Compare `MemoryMax` and `MemorySwapMax` with the expected values in R3 and R4. Add `OOMPolicy=continue` to the Rex file in R1. R5 then needs a wrong-but-finite case for each arm.

## Smaller items

- F1.5 V1 records process ids but does not check usage before the reload. As I recall, lowering `memory.max` below what can be reclaimed triggers kills at once (unmeasured; check in a private scope). Require that no session's `anon` + `shmem` is above the new limit before the reload. The seven session scopes I read now are far below it.
- F1.6 The 40% Rex figure is 2 GiB over the machine beside a 150 GiB audit, by the spec's own sum, and the operator has not approved that file. Get that approval, or a lower number, before the plan.
- F1.7 V2 checks Rex properties only. No live check shows that a Rex session survives a kill; say that this rests on the private-instance test.

Fix F1.1 before the plan: it can change the settings in R1 and the approved design. F1.2, F1.3 and F1.4 are text and requirement edits that should go into the same revision. Another round is worth running, limited to the oomd decision and what it changes.

Recommend: another round
