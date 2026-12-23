Tools: Read, Bash, SubagentHandback

What is right and should stay: the design is measurement-grounded rather than doc-grounded (`program_status`, cgroup layout, reparenting all probed), fails closed where it matters (no record = busy, `blocked` refused even with `--force`, unreadable `cgroup.procs` = busy), and names its residual race instead of claiming it closed. The front-end/worker split and the binary re-check at the restart point are sound. The remaining cost is concentrated in one round-2/3 addition — the `ssh-agent` "will be killed" rule — and in how "foreground" is defined.

## F1.1 Killing the keychain `ssh-agent` breaks ssh in every surviving and resumed Claude, including the tmux ones listed as `unaffected`

**Defect.** R25/§3 kill the agent stray on the reasoning "the next interactive shell starts a new one". Keychain runs **one shared agent per host**; every shell and Claude on the host inherits its `SSH_AUTH_SOCK` (`5_general.zsh:277`, `eval "$(keychain --eval …)"`). A new agent has a new socket path; already-running processes keep the dead one.

**Failure.** After a restart, every tmux Claude (printed `unaffected`) and every Rex-resumed Claude whose environment came from the old pane loses ssh auth — `git push`, `ssh workstation` fail. V8's resume shape (`claude --resume <uuid> …` started directly, no `zsh -ic`) suggests resumed panes run no keychain, so no new agent appears at all until the operator opens a shell. With a passphrase-protected key, the first new interactive shell blocks on a prompt. The operator's yes never covered this: the inventory says `will be killed: ssh-agent`, not "ssh breaks everywhere".

**Measurement.** Unmeasured (reasoning from mechanism). To check: dry restart on workstation, then `ssh-add -l` from a tmux pane whose agent lived in a Rex pane. Related fact, measured on `claude` (Ubuntu 26.04, systemd 259): `/usr/lib/systemd/user/` ships `ssh-agent.service` and `ssh-agent.socket`; gpg-agent is socket-activated (`gpg-agent.socket`), so a gpg-agent stray is the exception, not the norm.

**Smallest fix.** Move the agent out of `rex.service` rather than kill it: run keychain against the systemd `ssh-agent.socket`, or start it with `systemd-run --user --scope`; then an agent stray becomes a refusal like tmux ("agent runs inside rex.service; every shell using it would lose it"). Changes R25 and §3's "Not busy" paragraph, and needs a V item that the agent lives outside `rex.service`. This also removes the comm-name allowlist, the weakest classifier in the stray taxonomy.

## F1.2 "Foreground process" is undefined, so R6 (Other is "not waited on") and R12 (every pane's cgroup) contradict each other

**Defect.** R12 exempts "the pane's shell" and "its foreground process" — one pid each. The real foreground is a process group plus descendants.

**Failure.** An Other pane running `make test` (§1's own example) has bats and bash children; each is a **job** stray, so the pane is waited on, contradicting R6's "not waited on". `vim` with an LSP child, or `ssh` with a ControlMaster mux, never goes idle, giving a 12 h timeout and exit 3. Shell panes share the exposure: any zsh async worker is "not the pane's shell". V2(b) measures only the Claude-pane shape, never a plain shell pane.

**Smallest fix.** Define foreground as the terminal's foreground process group (`tpgid`, field 8 of `/proc/<shell>/stat`) and its descendants; decide explicitly whether an Other pane's descendants are waited on (§3's last paragraph half-says they are); make R6 and R12 say the same thing. Add a V2(d): a plain shell pane's `cgroup.procs` holds only the shell (and agent).

## F1.3 R11 does not tie `working`/`blocked` to the current owner

**Defect.** R11 counts "a `working` or `blocked` record" from any owner, and separately requires "a record whose owner.pid is the foreground claude". "`done` persists until replaced" means old records persist.

**Failure.** A Claude that dies mid-turn leaves a `working` record; a new Claude started in the same pane either keeps the pane busy until timeout or never replaces it (unmeasured which). The reverse — a current-owner `done` beside an old `working` — is judged by whichever rule the implementer picks.

**Fix.** Judge only the latest record whose `owner.pid` is the foreground `claude`; busy unless it is `done`. Rewrite R11 as one predicate.

## Smaller items

- **F1.4** The worker runs under the user manager's environment, not the caller's (`man systemd-run`: "clean and detached execution environment"; only `-E/--setenv` forwards). `REX_RESTART_POLL`, `REX_RESTART_VERIFY` and an env-set `REX_RESTART_TIMEOUT` (R9 passes `--timeout` only when the flag is given) are silently dropped; `XDG_STATE_HOME` can differ, so the printed log path can be wrong. Measured on `claude`: the manager's `PATH` is `/usr/local/sbin:…:/usr/bin:…:/snap/bin` — no `~/.local/bin`, no linuxbrew; `rex` and `jq` are in `/usr/bin` there; check workstation. Fix: the front end resolves every value and passes it as a flag (or `-E`).
- **F1.5** Steps 1 and 4.2 re-specify the stale check while `_rex_server_stale` (`lib/linux_ubuntu.sh:2168`) already exists and is tested; it separates "inactive / MainPID 0 / unreadable link" from "current", which as written all print "already runs the installed build". Reuse it and give "not running" its own message.
- **F1.6** Under `--force`, a Claude pane with no resume record has no uuid, so R16's "every recorded Claude pane" fails verify and every forced run exits 5. Exclude forced panes from verify and list them as `manual resume`.
- **F1.7** Verify keys on `terminal-<block id>` matching across the restart; block-id stability is first checked in V5 (after merge), and V8 never compared ids before and after. Move that check into V2.
- **F1.8** Machinery growth: rounds 2–3 each added stray kinds (agent/tmux/stopped/job) on comm names. F1.1's fix removes one kind and its allowlist; keep the taxonomy at refuse-or-wait.

No prior external round has an `Author response` table, so there are no accepted/not-accepted lines.

Fix F1.1–F1.3 before the plan. F1.1 changes the design, and no red test will find it, since it shows only on live hosts; the rest is wording or apparatus. Another full round is not worth it: an author check that F1.1's fix lands the agent outside `rex.service` (one `cat /proc/<agent>/cgroup`) is enough.

Recommend: stop
