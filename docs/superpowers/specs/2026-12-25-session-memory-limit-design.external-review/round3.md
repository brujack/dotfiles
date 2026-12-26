Tools: Read, Bash, SubagentHandback

Verdicts on the round 2 responses:

F2.1: accepted
F2.2: accepted
F2.3: accepted
F2.4: not accepted — the kernel journal is the right source, but the search shows every session's kills and cannot tell the agent which one is its own (F3.2).

The mechanism in R3 is right and should not change. `auto` in `/etc/.../50-no-pressure-kill.conf` wins over the packaged `10-` file. A system `daemon-reload` is enough to make a running `systemd-oomd` drop the units, so R3 needs no restart. No user or system unit on `claude` other than the two `user@` services has either `ManagedOOM*` property set to `kill`. The defects left are a repair path that does nothing and the wording of the agent rule.

Platform: `claude`, systemd 259 (259.9-0ubuntu0.1), kernel 7.0.0-48-generic. Source read at tag v259.

**What I checked on the mechanism**

| Question | Result | Basis |
| --- | --- | --- |
| Does `50-` in `/etc` win over `10-` in `/usr/lib`? | Yes. In a private user manager with the same layout (template `u@.service`, two unit directories), running `u@1.service` went from `kill` to `auto` after a reload, with the same PID. | Measured on a stub, not on the live `user@.service` |
| Does a system reload tell oomd? | Yes. `unit_notify()` sends an update whenever a unit goes active, including during a reload. Its comment names this case: "when the unit changes from "kill" -> "auto" on daemon-reload". On `auto`, oomd removes the path. `manager_reload()` keeps the varlink connection. | Source, not measured |
| Can a system reload harm the sessions? | I found no way. PID 1 last reloaded on 2026-12-24 at 11:23:07, in 482 ms, and the user manager (PID 592616) was the same before and after today. The `/etc` file adds no cgroup limit. | Journal and source |
| Is anything left on the user side? | No. None of the loaded user units (233) has `ManagedOOMSwap` or `ManagedOOMMemoryPressure` at `kill`. `oomctl` lists no swap-monitored cgroup. | Measured |
| Does R4 read the state that matters? | Yes. The value of `user@<uid>.service` is systemd's loaded one, so a file written without a reload still reads `kill`. | Measured on the stub |
| Do the CI runners lose protection? | No. They are system services (`github-runner@N.service`), outside `user@995.service`. | Measured |

Limiting the `/etc` file to hosts in `config/repo-sessions.sh` fits the problem: `claude` and `workstation` are the hosts that keep sessions alive.

## F3.1 After a failed reload, R3 never repairs itself, and doctor's advice does nothing

**Defect.** R3 says: "When the file already has this content it neither writes nor reloads."

**Failure.** The file is written, then `sudo systemctl daemon-reload` fails or the run is interrupted. The next run finds the right content and skips the reload. The value stays `kill`. Doctor correctly warns `run: ./setup_env.sh -t setup_user`, and that command does nothing, every time. It lasts until something else reloads PID 1. The model that Design 2 names, `_install_ubuntu_tmp_inodes`, has the same gap, because its reload sits inside the "file needs writing" branch.

**Measured** on the stub, with the file written and no reload:

```
NeedDaemonReload=yes
ManagedOOMMemoryPressure=kill
```

**Smallest fix.** In R3, decide the write by content and the reload by effect: reload when the file was written, or when `ManagedOOMMemoryPressure` of `user@<uid>.service` is not `auto`. Add the case "right content, value still `kill`" to R5.

## F3.2 The rule's journal search shows other sessions' kills, and its exit code misses most jobs in their own scope

**Defect 1: whose kill?** `journalctl -k --since -10min -g 'out of memory'` covers the whole machine, and the line it prints names no scope.

**Failure.** An agent gets an empty `grep`, runs the command, and sees a `python3` kill from another session's mutation run. It concludes that its own command hit the limit and reruns it in a bigger scope.

**Measured.** The last 24 hours hold 528 such lines, 408 of them in the hour from 16:00. By the kernel's `oom-kill:` lines, almost all came from `run-*.scope` groups. Two named a `tmux-spawn` scope, both inside a private test scope. The most recent 10 minutes already held one foreign kill when I first ran the command.

The `oom-kill:` line does name the group: `oom_memcg=/user.slice/.../app.slice/run-p588244-i260488136.scope`.

**Defect 2: exit code.** The rule recommends `systemd-run --user --scope ... bash -c '<command>'`. That scope has `OOMPolicy=stop`, so after the kill systemd also ends the `bash`. A compound command then exits 143, not 137, and prints nothing.

**Measured** with the rule's command form at `MemoryMax=100M`:

| `<command>` | Exit |
| --- | --- |
| `python3 -c <hog>` | 137 |
| `python3 -c <hog>; echo ...; sleep 1; echo ...` | 143, no output |
| `python3 -c <hog> \| cat; echo done` | 143, no output |

**Smallest fix.** Two edits to the rule text in Design 4:
- Say "137, 143, `Killed` or unexpectedly empty output".
- Search with `-g 'oom-kill:'` and add: "`oom_memcg=` names the group that hit its limit: compare it with `cat /proc/self/cgroup` for your session, or `run-…scope` for a job you started that way."

This changes Design 4, the text V4 checks, and the line V2 records. The rule needs the operator's approval of its words, so make the edit before asking for it.

## Smaller items

- F3.3 V5 restarts `systemd-oomd` before it looks, so it cannot show that R3's reload was enough. Run `oomctl` once after the install and before any restart. If `user@995.service` is already gone, the restart is not needed at all.
- F3.4 V5's control is sound on `claude`, where `user@995.service` is listed now. For `workstation` the spec names no control. If that machine has no second lingering user, "lists no `user@` unit" can pass because of an earlier user reload. Record what `oomctl` lists there first; if it lists nothing, restart oomd before the install to get a control. I did not check `workstation`.
- F3.5 V3 asks the plan to record "every line" in a week that names a killed process. At 528 lines in one day, mostly from capped runs, that list will not be read. Limit it to `oom-kill:` lines whose `oom_memcg` is a `tmux-spawn` scope or an audit, plus `constraint=CONSTRAINT_NONE` (whole-machine kills), plus any kill by `systemd-oomd`.

Fix F3.1 and F3.2 before the plan. Both are edits of one or two sentences to R3, R5 and Design 4, and F3.3 to F3.5 can go in with them. None of them touches the chosen mechanism, so another round is not worth running: R5's tests and V2 will show whether the edits are right.

Recommend: stop
