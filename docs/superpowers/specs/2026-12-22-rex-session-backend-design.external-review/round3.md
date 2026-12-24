Tools: Read, Bash, SubagentHandback

Round 2's rewrites hold where they matter. Removing the add-a-tab branch makes branch 2 safe for N2 no matter how long a restore takes. It only refuses, and it tells the operator what to do. The interactive tmux path now checks in the right order: attach, then refuse with exit 8, then create detached under the lock, release the lock, and attach. That closes the flip-back duplicate. `flock -w … -E 7` behaves as specified (measured below). Keep the process-identity rule, the cgroup "under Rex" test, and the fact that `--boot` creates nothing on a Rex host. Two items remain, and both are premises the author can measure in minutes. The rest is wording.

### F3.1 `rex ls --json` may return `"sessions": null`, which R4 reads as "cannot list", so a host with no Rex sessions can never be bootstrapped

**Defect.** R4 and Design 3 branch 4 treat any output that is not "a JSON object with a `sessions` array" as unreadable. They then create nothing and exit 6. But Rex's own schema allows `sessions` to be null.

**Failure.** Workstation's Rex server holds no sessions today. After its flip and cutover step 1, step 2 (`repo-session --detached --all`, or the action) may get `{"sessions": null}`. If it does, it exits 6 with "cannot list Rex sessions". `ansible` is never created and the cutover stalls. The same happens on any Rex host after every session is closed. Doctor's "FAIL when `ls` fails" is at risk too, if it parses the output the same way.

**Measurement.** On claude, rex 1.0.2-snapshot.3117, Linux:

- `rex api describe session.list` gives the output schema `"sessions": {"type": ["null","array"], …}`.
- `rex --autostart=false ls --json` on claude, which has one session, printed `{"sessions":[{"session_id":…,"label":"humming-isle"}]}` with rc 0.
- I could not see what an empty server prints, because emptying one changes state. The author should run `rex --autostart=false ls --json` on workstation once its server is up with no sessions.

**Fix.** R4, Design 3 branch 4 and R11: treat a `sessions` value that is an array or null as readable, with null meaning no sessions. Add a `tests/mocks/rex` fixture where `ls` returns `{"sessions": null}`, and a test under R14 that it creates the repo.

### F3.2 Branch 3 and V4 assume restored sessions are listed, and their Claudes running, before any client attaches. Nothing measures either.

**Defect.** Two premises remain unmeasured:

- **Listing before answering.** Removing branch 2's tab protects N2 only while a restoring session already shows in `rex ls`. If the server answers `ls` before restore has put a session back in the list, branch 3 starts a fresh Claude. The resumed one then arrives beside it. Multi-Lens Risk raised this assumption ("Rex finishes Session Restore before it answers `rex ls`"). It was set aside because the boot unit creates nothing. But the action and a manual `--detached --all` after a reboot or restart still depend on it. On workstation the first `rex --autostart=false` call starts the server through `rex.socket` (service inactive, socket active per Measurements), so that call is the restore moment.
- **Lazy terminals.** Rex's API distinguishes idle terminals: `program_resume_records`, `modes` and `ports` are each documented as "It doesn't wake an idle terminal". If restored terminals stay idle until a client wakes them, a reboot leaves zero running Claudes and no Remote Control until a Mac opens each session. V4 would not notice this if a Rex.app client is attached while it runs.

**Measurement.** API text from `rex api list` on claude, quoted above. Neither behaviour can be measured here without a restart.

**Fix.** Extend V4:

1. Run it with no Rex.app client connected.
2. From the moment the socket accepts, poll `rex --autostart=false ls --json`. Record whether the first successful answer already lists all 7 labels.
3. Record whether the 7 resumed `claude` processes appear in `/proc` with no client.

If the first answer is incomplete, branch 3 needs a guard, for example `server.status`'s session count against Rex's saved state. If terminals start only on wake, the Problem statement's claim of "a server restart restores sessions … and resumes Claude Code" needs a decision on reboot behaviour before PR1.

### F3.3 R7's tmux half is stale and contradicts R2 and R5

**Defect.** R7 says "on a `tmux` host `repo-session` behaves as on master". R2 now adds exit 8 to the interactive tmux path. R5 replaces master's atomic `new-session -A` with a sequence: create detached under the lock, release, attach. The detached tmux path also gains the live check.

**Failure.** An implementer following R7 keeps `new-session -A`, which brings back F2.1. R14 also requires every R item to have a test that fails against master, and "behaves as on master" cannot fail against master.

**Fix.** R7's tmux half should read "on a `tmux` host interactive `repo-session` follows R2 and R5".

### Smaller items

- **F3.4** The rationale for the post-create wait is stale (Design 3, after branch 4). Branch 2, not the wait, now stops a second caller from creating a duplicate: a just-created session is listed, so the second caller fails rather than creating. What the wait now does is prevent a false branch-2 failure in the second caller, and give the first caller an honest exit status. It is worth keeping; reword the sentence.
- **F3.5** Lock granularity is implied but not stated. The `--all` precedence ("exit 7 … as before any repo runs") implies one lock around the whole loop. The worst case then holds the lock for about 7 × 30 s, longer than the 120 s wait, so a second action click gets exit 7. Say that this is the intended one-lock design.
- **F3.6** Lock fd inheritance and open failure. Measured with util-linux flock 2.41.3 on claude:
  - A daemonized child that inherits the lock fd keeps the lock after its parent exits. A second `flock -w 1 -E 7` returned 7, in both fd mode and command mode.
  - An unopenable lock path returned 66, not 7. An empty `XDG_RUNTIME_DIR` gives `/repo-session.lock`, which fails with Permission denied.

  The first case matters only if a long-lived process inherits the lock fd. The tmux server that `new-session -d` starts on a tmux host is one candidate. The running tmux 3.6 server's fd table shows nothing inherited beyond 0–2 and its own pipes, which suggests tmux closes inherited fds. That is not proven. Two fixes: open the lock fd only for the locked section, or close it before any `tmux`/`rex` call. Also state which exit a lock-file open failure takes.

- **F3.7** The reverse cutover uses `rex kill <name>`, but `rex kill --help` says SESSION is "a session's label, ID, or ID suffix", and labels are not unique. Kill by `session_id` taken from `ls --json`, and close any `repo-sessions-run` sessions in the same step. Design 8's fallback paragraph does not point to the reverse cutover; add a pointer.
- **F3.8** F2.6's evidence says "tmux starts the program before `new-session -d` returns". That holds for the pane's `zsh`, but `claude` itself appears later, after `zsh -ic` reads the rc files (the Rex measurement showed 650–1200 ms). This does no harm, because tmux's unique session name plus `has-session` stop the duplicate. The claim should not be reused elsewhere.

F2.1: accepted
F2.2: accepted
F2.3: accepted
F2.4: accepted
F2.5: accepted
F2.6: accepted
F2.7: accepted

F3.1 and F3.3 must be fixed before the plan; both are one-line edits. F3.2 is a measurement to add to the gates: if it shows restore is not listed before `ls` answers, or that terminals start only on wake, the design moves again. Otherwise the design has stopped moving. The other items are wording and test apparatus, which the first red tests will find. No further review round is needed once F3.1 to F3.3 are fixed.

Recommend: stop
