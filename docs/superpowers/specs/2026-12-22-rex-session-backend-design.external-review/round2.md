Tools: Read, Bash, SubagentHandback

The round-1 rewrites are sound where they apply. The live check now runs before any create on both backends. The post-create poll closes the concurrent-run race, because a second caller under the lock now sees the first caller's Claude. Measuring create latency (650 to 1200 ms) and setting the bound from it was the right move. Keep the process-identity rule, the cgroup "under Rex" test, and `--boot` creating nothing on a Rex host. The new defects are in two paths the rewrite did not reach: the interactive tmux path, and what branch 2 does when its wait runs out.

### F2.1 (re-raises F1.1) The flip-back fallback still creates a second Claude, through the interactive tmux path

**Defect.** R2 applies the live check only to `repo-session --detached` and `--detached --all`. R7 keeps interactive `repo-session <dir>` on a `tmux` host "as on master", which runs `tmux new-session -A` (bin/repo-session:42). Design 3's tmux bullet ("a live repo gets no tmux session") says nothing about interactive mode.

**Failure.** Design 8's fallback flips a host back to `tmux` when Rex.app cannot reach it, but that host's Rex server is still running its 7 Claudes. Reverting the flip commit puts the Warp tabs back. Each tab runs `ssh -t claude .local/bin/repo-session <dir>`, finds no tmux session, and starts a fresh Claude beside the Rex one. The result is 7 N2 violations, with two Remote Control sessions under each name. This is exactly the path the fallback exists for. The other reading of the Design 3 bullet, "live means exit 0" for interactive mode, is no better: workstation stays on `tmux` and its own live Claude would then make every Warp tab exit at once.

**Fix.**

- Interactive tmux: if tmux session `=<name>` exists, attach. Otherwise, if the repo is live, create nothing, print the pid and the cgroup, and exit non-zero.
- Add a reverse cutover to Design 1 and Design 8: when the Claudes are idle, run `rex --autostart=false kill` on the host for the repo sessions before or with the flip back.
- Extend R2 to the interactive path. Say in R5 that interactive mode never holds the lock while attached. As R5 reads now, wrapping "live check and create" around `new-session -A` would hold the lock for the whole attach.

### F2.2 Branch 2 still adds a tab when its wait expires, so N2 depends on an unmeasured restore time

**Defect.** I was wrong in round 1: the pre-tab wait I proposed is incomplete. R5 waits up to 30 s and then adds the tab whatever happened. Nothing measures how long a resumed Claude takes to appear after `systemctl --user restart rex.service`; the author declined that probe.

**Failure.**

- _Slow resume._ If a resume takes longer than 30 s (7 Claudes resuming at once, or a slow `zsh` login wrapper), branch 2 starts a fresh Claude. The resumed one then arrives beside it, and N2 is broken.
- _Dead pane, the common case._ A Claude has exited and left `exec zsh` in its labelled session. Every recovery now waits the full 30 s while holding the lock, and the action window shows no output, so it looks hung. With k dead repos under `--all` the waits run one after another: k×30 s, plus up to k×30 s more for post-create waits.
- _Failed create._ Each timeout leaves a labelled session or tab holding a bare zsh. The next run takes branch 2 again and adds one more tab. Rex restore keeps them all.

**Measurement.** None possible here: a restart is state-changing. The author should time `systemctl --user restart rex.service` to the last resumed `claude` appearing in `/proc`, on the host with the fewest repos (workstation, 1 repo).

**Fix (two options).**

- When the pre-tab wait expires, fail that repo (exit 1, "still resuming or dead; rerun") instead of adding the tab.
- Or decide "resuming vs dead" without the clock: call `com.superlogical.terminal.process` on the labelled session's blocks (`rex api list` on claude, rex 1.0.2-snapshot.3117, Linux). Wait only while a block's process tree is not a bare shell.

Either way, print a "waiting for <name>" line, and add the restart timing to V4.

### F2.3 Lock contention has no bound and no exit code of its own

**Defect.** The spec says "under `flock`" but gives no wait mode. Measured with util-linux 2.41.3 on Linux:

| Mode         | Behaviour against a held lock | Exit                               |
| ------------ | ----------------------------- | ---------------------------------- |
| bare `flock` | blocks                        | 0 after 2.8 s against a 3 s holder |
| `flock -w 1` | gives up after 1 s            | 1                                  |
| `flock -n`   | gives up at once              | 1                                  |

**Failure.**

- With blocking, a second action click or a second Mac waits silently behind up to 7×60 s of waits, or forever behind a hung `rex` call.
- With `-w` or `-n`, a lock timeout exits 1, the same code R4 uses for "a repo failed". So "another run holds the lock" cannot be told apart from a real failure.

**Fix.** Use `flock -w <bound> -E <distinct code>` with a message that names the waiting state. Add the code to R4's precedence and give it a test.

### Smaller items

- **F2.4** No file in the repo uses `flock` today. macOS CI's `brew install bash bats-core parallel coreutils` (ci.yml:268) does not include it, and `tests/scripts/repo_session.bats` runs on `test-macos-shard`. As I recall macOS ships no `flock(1)`; check with `command -v flock` on the runner or the studio. Fix with a `_FLOCK_BIN` seam, a brew install, or a Darwin skip with the reason stated.
- **F2.5** The existing tmux tests use fixture repos `dotfiles` and `etch-cli` (repo_session.bats:12). On claude, the real `/proc` holds `claude --name dotfiles --remote-control` and `claude --name etch-cli --remote-control` (measured: `pgrep -x claude`, read argv). Once the tmux path runs the live check, a test that leaves `_PROC_ROOT` unset is green in CI but sees "live" on claude, so creation tests fail there. Set `_PROC_ROOT` to an empty fixture in `setup()`; R14 currently covers only new tests.
- **F2.6** It is unclear whether the R5 wait applies to the tmux path. If it does, the boot unit's budget (`TimeoutStartSec=180`, which includes the 60 s `ExecStartPre`) is smaller than 7×30 s when `claude` fails to start. State which, and say what the unit does on a timeout.
- **F2.7** Stale text: the Design intro says "two probes must pass", but Design 0 lists three gates (V1, V2, V7). In Design 1, the "same idle precondition" paragraph sits between cutover steps 1 and 2 and breaks the numbered list.

F1.1: not accepted — the fix covers only the detached paths; the interactive tmux path still creates a second Claude in the flip-back case (F2.1).
F1.2: accepted — the post-create wait closes the concurrent-run case; the gap left at restart was in my own round-1 fix, now F2.2.
F1.3: accepted
F1.4: accepted
F1.5: accepted
F1.6: accepted
F1.7: accepted

F2.1 and F2.2 must be fixed before the plan, because both break N2 again on the fallback and restart paths. F2.3 needs a one-line decision. F2.4 to F2.7 are test apparatus and wording. The design is still moving in the lock and backend rules, so one more round scoped to those fixes is worth running; if it finds nothing in the design, stop.

Recommend: another round
