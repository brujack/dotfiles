Tools: Read, Bash, SubagentHandback

The design is sound and small. Reading alerts and PRs separately, without suppressing one for the other, is right: a marker rename then cannot hide an update that has an alert. Reusing the installer, template and `cadence-notify.sh` holds up against the code. The installer already takes a name, detector and minute. The 8-day age limit is right for a weekly job. The SessionStart hook finds jobs by plist glob, so it needs no change. Two requirements need correcting before the plan.

### F1.1 V4 can tell the operator to remove a job that works

**Defect.** V4 removes the job if the share of packages with an alert open for more than 7 days has not fallen. A weekly message cannot reliably move a 7-day threshold. An alert that opens just after Monday 09:14 is first reported almost 7 days later.

**Failure.** The operator acts two days after every message, all the 16 to 28 day waits disappear, and V4 still reads "not fallen". The job is then removed.

**Measurement.** I simulated 200,000 alerts that wait for the message, with uniform arrival over the week (Python 3.14.8, Linux). Alerts fixed before their first message would lower these shares.

| Operator acts after the Monday message | Open >7 days | Open >14 days |
| --- | --- | --- |
| same day | 0% | 0% |
| 1 day | 14% | 0% |
| 2 days | 29% | 0% |
| 3 days | 43% | 0% |
| Spec's baseline | 8 of 27 (30%) | 6 of 27 (22%) |

**The populations also differ:**
- The baseline groups alerts by repo, package and state. V4 counts "packages".
- The baseline row does not say it is limited to alerts with a fixed release, which are the only ones the job reports.
- Packages that are held back, such as `domutils`, count against the job although no message can fix them.

**Smallest fix.** Change V4 to "open more than 14 days", against 6 of 27. State the same grouping for both periods, limit both to alerts with a fixed release (recount the baseline if needed), and exclude or list held-back packages. Also name what will prompt the check on 2027-03-29, for example a dated Backlog row. Nothing in the spec does.

### F1.2 R8 reports a bad login as "GitHub not reachable"

**Defect.** R8 retries on any failed call and then prints one fixed cause. The `gh` runner it reuses, `_gh` in `renovate_held_check.py`, returns only the exit code and stdout, and drops stderr.

**Failure.** The Studio's token expires or is revoked. The job waits at least 4.5 minutes, then sends `GitHub not reachable after 10 tries`. The operator checks the network, not the login. The next try is a week later.

**Measurement.** gh 2.108.0, Linux:

- `GH_TOKEN=invalid gh api repos/cli/cli/dependabot/alerts` gives rc 1, stdout JSON with `"status": "401"`, stderr `gh: Bad credentials (HTTP 401)`.
- With no login, `gh api rate_limit` gives rc 4 and stderr `To get started with GitHub CLI, please run:  gh auth login`.

GitHub had answered in the first case. The second needs no network at all. Neither is "not reachable", and waiting fixes neither.

**Smallest fix.** In R8, retry only when no HTTP answer came back. On a 401 or rc 4, exit 2 at once with a line that says the login failed. Add a test for each cause. The 401 is visible in the stdout that `_gh` already returns, and rc 4 is distinct, so the shared runner need not change.

### Smaller items

- F1.3 R5 gives exit 2 for a failed query, a full PR listing and an unknown severity, but requires no stderr line for them. Only R6, R7 and R8 name a cause. `cadence-notify.sh` adds `Cause:` only when stderr is non-empty, so the push could say just "INCOMPLETE - cannot determine." Require one stderr line naming the repo and the cause.
- F1.4 "What silence means" is incomplete. Silence also occurs when:
  - the job did not run (doctor shows this, but only if someone runs it on the Studio);
  - an alert has no fixed release;
  - a security PR has neither marker and no matching alert. Three of the five measured PRs had no matching recent alert, so this last gap is real. Add it to the paragraph; no new check is needed.
- F1.5 R11 corrects "Renovate manages no Python" in CLAUDE.md only. That line points to ai-config `docs/knowledge/dotfiles-conventions.md`, § `CLAUDE.md budget: Dependency Python no update path`, which makes the same claim. The dotfiles Backlog row "Renovate Python security PRs edit `uv.lock` without re-rendering" also asks for a decision this spec now makes. Include both in R11.

Checked and not raised: the replay's longest message (15 packages, roughly 2 KB by my estimate) looks unproblematic. I did not measure ntfy's size limit. I did not re-run the alert counts or test the Studio's login; V2 covers the login.

Process note: my first `git grep` over the clone had no path exclusion, so it searched the clone's `lib` directory, against your instruction. Later searches excluded it, and I read the one `lib` file I needed with Read. Some later read-only Bash calls also omitted the `export HOME` prefix. Nothing was written outside the scratch and redirected home directories, and no notification or GitHub write was made.

There is no previous external round, so there are no `Author response` rows to accept.

Fix F1.1 and F1.2 before the plan; F1.3 to F1.5 can go in the same edit. All five are changes to requirement or verification text and leave the design unchanged, so another review round is not worth running.

Recommend: stop
