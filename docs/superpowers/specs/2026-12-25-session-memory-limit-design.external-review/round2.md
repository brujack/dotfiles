Tools: Read, Bash, SubagentHandback

Verdicts on the round 1 responses:

F1.1: not accepted — `omit` does spare marked scopes, but the tmux server is in a service, not a scope. The kill moves to it, and it takes every session down (F2.1).
F1.2: accepted
F1.3: accepted
F1.4: accepted
F1.5: accepted
F1.6: accepted
F1.7: accepted

`tmux-spawn-.scope.d/memory.conf` is right and should not change. Deferring the Rex file, comparing effective values in R4, and checking `anon` and `shmem` before the reload are all sound. The claim the spec marks as untested, that `systemd-oomd` spares a marked scope, holds. In v259, `oomd_sort_cgroup_contexts()` skips every candidate with `user.oomd_omit`. The owner check passes, because the scopes and `user@1000.service` both belong to UID 1000. The problem is what is left to kill.

Platform: `claude`, systemd 259 (259.9-0ubuntu0.1), kernel 7.0.0-48-generic, tmux 3.6. Source read at tag v259.

## F2.1 With every scope omitted, `systemd-oomd` can kill the tmux server, and all sessions with it

**Defect.** The tmux server runs in `repo-sessions.service`. `scope.d/` does not reach services. The spec sees this mechanism for Rex ("only the Rex sessions would be left to end") but not for tmux hosts, where the server itself is left.

**Failure.**
- The audit stalls at its own limit, as on 2026-12-25 at 00:56, and pressure on `user@1000.service` passes 50% for 20 s.
- The audit is omitted, so oomd kills the first unmarked candidate. That does not lower the pressure.
- The start of the pressure period is not reset after a kill. oomd waits only `POST_ACTION_DELAY_USEC` (15 s) and then takes the next candidate.
- Before this change the same event cost one scope. After it, the cost is all seven sessions, then the user's D-Bus.

**Measured.**
- `/proc/592704/cgroup` (`tmux: server`) is `.../app.slice/repo-sessions.service`.
- I listed the live candidates by oomd's rules: leaf cgroups with memory use or page scans, sorted by preference, scan rate over 5 s, then memory. I treated every `*.scope` as omitted. This is a model of the source, not an oomd run. All scan rates were 0 at that moment.

| Order | Candidate | Memory |
| --- | --- | --- |
| 1 | `bsd-swap.service` | 81.9M |
| 2 | `repo-sessions.service` (tmux server) | 12.5M |
| 3 | `dbus.service` | 10.8M |
| 4 | `wireplumber.service` | 3.9M |
| 5 | a terminal of `rex.service` | 3.4M |
| last | `rex.service/server` (marked `avoid`) | 27.1M |

- I killed a private tmux server with `kill -9`. Its pane process was gone within 1 s.
- `init.scope`, which holds the user manager, is safe. In a private `systemd --user`, `scope.d/oomd.conf` plus a reload set `user.oomd_omit="1"` on `init.scope` and on a running scope, and not on a service.

**Smallest fix.** Choose one:
1. **Turn the monitor off for the user.** Add a drop-in under `/etc/systemd/system/user@.service.d/` that sorts after `10-oomd-user-service-defaults.conf` and sets `ManagedOOMMemoryPressure=auto`. It needs root once. It covers services and Rex terminals too, and makes `scope.d/oomd.conf` unnecessary. It changes N4, R1 to R4, R7 and V1. The spec never weighed this route.
2. **Stay in the user's configuration.** Add the same `omit` for services (`service.d/oomd.conf`). This protects the tmux server and D-Bus. It does not protect Rex terminals, because oomd reads the mark on the leaf cgroup, not on `rex.service`. I did not measure `service.d/`. It changes R1 to R4 and V1. V1 should then check `user.oomd_omit` on `repo-sessions.service`.

With neither, leave `scope.d/oomd.conf` out: losing one scope is better than losing all of them.

## F2.2 A user `daemon-reload` switches `systemd-oomd` off for this user, so V1 and V3 can pass without testing `omit`

**Defect.** On a reload the user manager reports its root slice to oomd as `auto`. That slice's cgroup is `user@1000.service` itself, so oomd stops monitoring it. The packaged setting still reads `kill`, but nothing acts on it.

**Measured.**
- `oomctl` now lists only `user@995.service` under "Memory Pressure Monitored CGroups". `user@1000.service` is missing, while `systemctl show user@1000.service` still gives `ManagedOOMMemoryPressure=kill`.
- oomd was monitoring it at 00:56 today, when it killed the audit. oomd has not restarted since (active since 2026-12-24 11:23). The user manager's only reload in the journal since then is at 13:42:24.
- I gave a private user manager a fake oomd socket. On reload it sent `{"mode":"auto","path":"ROOT","property":"ManagedOOMMemoryPressure"}`, where ROOT is the manager's own cgroup. It sent no such message at start.
- `process_managed_oom_message()` removes the path from the monitored list on `auto`.

From the source, not measured: a restart of oomd, a reload of the system manager or a reboot puts `user@1000.service` back on the list.

**Failure.**
- V1's reload disarms oomd. A quiet week in V3 then looks like proof that `omit` works. F2.1 appears later, after a package upgrade or a reboot.
- It also means that the audit running now is not evidence that its state is safe. oomd has not been watching it since 13:42.

**Smallest fix.** Add this to Measurements. In V1 and V3, record whether `oomctl` lists `user@1000.service`, and count only the time when it does. Do not rely on the reload as the fix: it does not last. With option 1 of F2.1, V1 instead checks that the entry is absent after a reload of the system manager.

## Smaller items

- F2.3 "Sessions and audits now have limits of their own, and the kernel still ends a process when memory runs out" is too strong. The running audit has `memory.swap.max` = `max`, so its limit does not end it; it swaps, and has 104 GiB there already. Without oomd, nothing acts on a stall until most of the 628 GiB of swap is used. Name this under "What stays possible", for audits and for any scope started without `MemorySwapMax`.
- F2.4 The `core.md` rule reads `oom_kill` above 0 as the sign of a kill. That counter never goes down while the scope lives, and sessions live for weeks. After the first kill, every later 137 or empty output looks like a memory kill. Tell the agent to compare the count before and after a re-run, or to match the kernel log by time. All seven sessions read 0 now.

F2.1 must be fixed before the plan, because it changes the settings and needs the operator's choice between the two routes. F2.2 belongs in the same revision, because it decides what V1 and V3 prove. F2.3 and F2.4 are text edits. One more round is worth running, limited to the chosen oomd mechanism and its checks; the session limit itself has stopped moving.

I deleted `/run/user/1000/extrev`. I did not reload or change the live user manager.

Recommend: another round
