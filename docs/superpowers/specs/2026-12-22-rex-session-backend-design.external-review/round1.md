Tools: Read, Bash, SubagentHandback

The spec has the right foundation. A repo counts as live when a real `claude` process exists, not when a labelled Rex session exists. The boot unit creates nothing on a Rex host. The client action reuses Rex.app's own authenticated connection. Doctor uses the cgroup as its "under Rex" test, and I measured that this test is sound. On claude, the Rex terminal child sits in `…/app.slice/rex.service/terminal-01a21e54-…`. All 7 tmux Claudes sit in `…/app.slice/tmux-spawn-*.scope`, and each has `argv[0]` `claude`, `--name <repo>` and cwd equal to the repo, which confirms the Design 2 measurement. Keep all of that. The three defects below are in what happens around the live check: rollback, timing, and one gate whose failure outcome contradicts R7/R8.

### F1.1 Rollback and the flip-back fallback create a second Claude in every repo (N2)

**Defect.** Design 2 says the live check "holds whichever backend started it, so it is also what stops a second Claude in one checkout (N2)". But R2 applies the check only "on a `rex` host", and Design 3 leaves tmux "unchanged". The tmux path still decides with `tmux has-session -t =<name>` (bin/repo-session line 94 at this SHA).

**Failure.** Design 1 says rollback is the flip commit reverted. Design 8 says an unreachable host is flipped back to `tmux`. Either way, the host's 7 Claudes are still running inside Rex, and no tmux sessions exist. The next `repo-session --detached --all` (the unit, or a hand run) creates 7 tmux sessions, giving 7 second Claudes. The same thing happens at every later reboot of that host. `rex.service` is `WantedBy=default.target` with linger on, so Rex restores its sessions. Meanwhile `repo-sessions.service` creates the tmux set. Doctor's "more than one live Claude" WARN in R11 runs only on a `rex` host, so it reports nothing here.

**Fix.** Apply the Design 2 live check on the tmux path as well, in PR1: before `new-session`, check whether a Claude is already live for that repo. Extend R2's last clause to both backends. Run R11's duplicate-Claude WARN on every host that has a `REPO_SESSIONS` entry. Alternatively, give the flip-back a reverse cutover (close the host's Rex sessions first) and state it in Design 1 and Design 8. The check is the cheaper fix and needs no operator discipline.

### F1.2 The lock does not cover the window between "created" and "live", so N2 still has a race

**Defect.** Liveness is now a process that appears asynchronously. `flock` serialises the check and the create, but it is released as soon as `rex new` or `rex run` returns. The Claude process exists only later, after Rex's login-shell wrapper ("COMMAND runs through your login shell's environment", `rex new --help`, rex 1.0.2-snapshot.3117, Linux) and the `zsh -ic` startup. Session Restore has the same gap: a resumed Claude appears some time after the server answers `rex ls`. Round 1's Risk lens raised this for the boot unit. The disposition fixed it only there, by making the unit create nothing. The manual action path still has it.

**Failure, case 1 (concurrent runs).** Run A creates session `<name>` and releases the lock. Run B (a second Mac's action, or a hand run) takes the lock. B sees not live, and it sees a session labelled `<name>`. B takes branch 2 and runs `rex run -s <id>`, so the session now has two Claudes. Design 3 says flock means concurrent runs "cannot both create", and that claim is false.

**Failure, case 2 (more likely).** The operator restarts `rex.service` (V4, or the stale-binary remedy in `lib/linux_ubuntu.sh:2187`) and then runs the `repo-sessions` action. Every repo whose resume has not completed is not live and still has its labelled session. Branch 2 adds a fresh Claude, and the resumed one then arrives beside it. Both cases end in two Claudes in one checkout.

**Measurement.** Unmeasured; the probe changes state, so the author should run it. Time from `rex --autostart=false new probe -c ~ -- zsh -ic 'sleep 60'` returning to the `sleep` appearing in `/proc`. Separately, time from `systemctl --user restart rex.service` to the last resumed `claude` appearing.

**Fix.** Under the lock, after a create, poll the live check until the repo is live or a bounded timeout expires; a timeout fails that repo (exit 1). In branch 2, also wait the same bound for liveness before adding a tab, so a mid-restore pane is not mistaken for a dead one. Add both behaviours to R3 and R5, and add a bats case using the `_PROC_ROOT` seam that becomes live only after a delay.

### F1.3 V2's failure outcome contradicts R7 and R8

**Defect.** `REPO_SESSION_BACKEND` is keyed by the server host, but V2's failure clause speaks of the client: "reception keeps tmux (its host stays `tmux`)".

**Failure.** If V2 fails and claude is flipped anyway, reception is left with no way in to the Claude sessions:

- R8 forces reception.yaml's Claude tabs out in the flip commit.
- R7 makes `ssh -t claude .local/bin/repo-session <dir>` exit 4.
- Rex.app cannot reach claude, which is what the failure means.

So a V2 failure in practice means claude cannot be flipped for any Mac. The spec does not say that.

**Fix.** Pick one rule and state it in Design 0 and in V2. Either a V2 failure blocks the claude flip, or R7's refusal and R8's check exempt a named client (reception keeps its Warp tabs, and `repo-session <dir>` on a `rex` host attaches by some other route). The first is simpler.

### Smaller items

- **F1.4** In R10 the action window runs `.local/bin/repo-session`, a path relative to the cwd. Neither the `session.create` schema (`rex api describe session.create`: `label`, `initial_windows`, `idempotency_key`) nor R10 fixes the block's starting directory. Use `${HOME}/.local/bin/repo-session` or an explicit cwd, and check it in V7.
- **F1.5** The R8 test is vacuous against the files as shipped. PR1 ships both hosts on `tmux`, so the test passes on the real tree and on master. That breaks R14's "fails against master". The test must run on a fixture backend map with a host set to `rex`.
- **F1.6** The existing stale-server WARN (`lib/linux_ubuntu.sh:2187`) says a restart "ends open Rex sessions". Under this design that is partly stale: Rex restores the sessions, but it still kills in-flight Claude work. Every Rex package upgrade now needs the same "all Claudes idle" precondition as the cutover. Reword the WARN and add one line to Design 1.
- **F1.7** `session.create` takes an `idempotency_key` (it is in the schema). The `repo-sessions` action could pass one per click, so a retried call does not create a second `repo-sessions-run` session. Optional; record it.

F1.1 and F1.2 must be fixed before the plan, because both break N2, the design's stated invariant. F1.3 needs a one-line decision. The rest are wording and test apparatus. Another round, scoped to the F1.1 and F1.2 rewrites, is worth it: those rewrites change the lock and backend rules, and this round shows that is where the defects are.

Recommend: another round
