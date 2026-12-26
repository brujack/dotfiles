# Daily phone alert for security updates that are waiting

- **Date:** 2026-12-25
- **Status:** Draft, revised after review round 1; not yet approved
- **Repos:** ai-config (detector) and dotfiles (schedule, status check, README)

## Problem

A security update can wait for hours, days or weeks, because the notice about it is sent once and
then lost. The operator confirmed on 2026-12-25 that the usual cause is having missed or forgotten
GitHub's notification, not having chosen to wait.

Some waiting updates have no notice and no pull request at all. Renovate opens security PRs for
some alerts only, and the operator watches two of the ten fleet repos, so GitHub sends no PR notice for the
other eight.

The Studio's Monday job `renovate-held` does not cover this. It runs weekly, and it skips a PR that
carries `automerge-ok`, which dotfiles#462 and dotfiles#522 did.

## Measurements (2026-12-25)

| Fact | Population | Result |
| --- | --- | --- |
| Security PRs since 2026-11-01 | last 200 PRs of each of the ten repos, title holding `[security]` | five: dotfiles#462, dotfiles#522, terraform_ansible#256, terraform_ansible#260, etch-cli#194 |
| Their markers | those five | branch ends `-vulnerability`, title ends `[security]`, author `app/renovate`, `is_bot` true |
| Waiting | the two dotfiles PRs | 10.8 and 11.7 hours from opening to the first human commit |
| GitHub notices | the five | a notification thread for the four in watched repos, none for etch-cli#194 |
| Open alerts with a fix | Dependabot alerts of the nine repos with alerts on | nine: eight in brucejacksonconsulting-site (`domutils` high and medium, `axios` medium, `minimatch` low), one in etch-cli (`cookie`, medium, 23 days old) |
| Pull requests for those nine | open PRs of the two repos | none for the site; one for `cookie`, opened by hand that evening |
| Alerts without a fix | same nine repos | two, both Pillow in dotfiles |
| Alert switched off | all ten repos | math-proofs only; switched on by the operator's decision on 2026-12-25 |
| Alert later than the PR | dotfiles#522 | Renovate's PR at 08:49 UTC, GitHub's alert at 21:22 UTC |

The last row is why the check reads both sources. Alerts alone would have been 12 hours later for
`filelock`; PRs alone would never have shown the site's eight.

## Alternatives rejected

- **Watching the other eight repos on GitHub.** It adds notices of the kind that already gets lost,
  and none for an alert without a PR.
- **Running `renovate-held` daily.** It reports every held bot PR, so security would drown in
  routine updates, and it skips labelled PRs.
- **A command that finishes Renovate's Python PRs.** Review round 1 found it safe but worth little:
  two uses in two months, minutes saved, and it could not have finished dotfiles#522, which also
  needed a test fix. The manual steps go into the README instead.
- **A workflow that regenerates the files on Renovate's branch.** It needs write permission in a
  public repo, and a push made with `GITHUB_TOKEN` starts no CI.

## Design

### 1. Detector (ai-config): `.claude/scripts/security_alert_check.py`

It takes no arguments and prints one finding per line. It reports, for every repo in the fleet list:

- **Every day:** each open security PR, and each package with an open high or critical alert that
  has a fixed release.
- **On Mondays, local time, also:** each package whose open alerts with a fixed release are all low
  or medium, unless a security PR that the same run lists names that package in its title.

A security PR is one by a bot whose title ends in `[security]` or whose branch ends in
`-vulnerability`. If Renovate renames both, its PRs stop being recognised, but their alerts are
still reported, because an alert is dropped only in favour of a PR the run lists.

Alerts are grouped by repo and package, so eight alerts for three packages make three lines. A
finding ends with its link. The operator silences one by merging the PR or dismissing the alert on
GitHub; the check keeps no memory of its own.

An alert with no fixed release is not reported, since there is nothing to do yet.

The exit code keeps the contract `cadence-notify.sh` reads: 0 for nothing, 1 for findings, 2 for
"could not tell", and 2 wins. A repo whose alerts are switched off is a "could not tell" that names
the repo. So is a fleet where no repo holds any alert in any state, which is what a broken query
would look like. The module reuses the fleet list, `gh` runner, repo control, bot parser and age
from `renovate_held_check.py`.

The Studio may run a missed job just after waking. The detector first waits for GitHub to answer,
trying ten times, 30 seconds apart, before it looks at any repo.

### 2. Daily job (dotfiles): LaunchAgent `security-alert`

`_la_install_agent` gains a schedule argument, `weekly` or `daily`. The template gains two
placeholders: the weekday entry, empty for `daily`, and the age limit the status file carries, 8
days for `weekly` and 2 for `daily`. The job runs at 09:12 local time on the Studio.

`cadence-notify.sh` sends the message as it does today. Its own error lines and one doctor message
name `renovate-held` or "held majors" whatever job is running; both will name the job.

On a Monday a security PR without `automerge-ok` is also in the `renovate-held` message. That is
accepted.

**What silence means.** Nothing is waiting, or the message could not be sent at all: if the network
or the ntfy server stays down, no failure notice can arrive either. The next morning's run then
reports. If the job itself stops, only doctor on the Studio shows it.

### 3. README (dotfiles)

A short section gives the manual steps for a Python security PR: check out its branch in a
worktree, `make sync-requirements-ci`, commit, push, and merge by hand once CI is green. The
CLAUDE.md line that says Renovate manages no Python is corrected: it opens Python security PRs.

## Requirements

- **R1.** `[ai-config]` `.claude/scripts/security_alert_check.py` prints one line `<repo>#<pr>  <age>d  security PR  <title>  <url>` for every open PR in the fleet whose author has `is_bot` true and whose title ends in `[security]` or whose branch ends in `-vulnerability`, drafts and labelled PRs included.
- **R2.** `[ai-config]` It prints one line `<repo>  <age>d  <severity>  <package>  <n> alert(s)  <url>` for every repo and package holding at least one open high or critical Dependabot alert with a fixed release, where severity is the highest among the package's open alerts with a fixed release, `<n>` counts them, age is that of the oldest, and the link is that of one with the highest severity.
- **R3.** `[ai-config]` On a Monday in local time it also prints the R2 line for every repo and package whose open alerts with a fixed release are all low or medium, unless the title of an R1 PR of that repo in the same run holds the package name as a whole name, ignoring case.
- **R4.** `[ai-config]` It prints nothing else on stdout, and does not report alerts without a fixed release or alerts that are not open.
- **R5.** `[ai-config]` It exits 0 when every query succeeded and nothing was printed, 1 when every query succeeded and something was printed, and 2 when a query failed, a PR listing reached its limit, a severity was not one of low, medium, high and critical, or it crashed; findings made before a failure still print, and 2 wins over 1.
- **R6.** `[ai-config]` A repo whose Dependabot alerts are switched off gives exit 2 and the stderr line `<repo>: Dependabot alerts are switched off`, and the other repos are still checked.
- **R7.** `[ai-config]` It exits 2 and says so on stderr when no repo in the fleet has a Dependabot alert in any state.
- **R8.** `[ai-config]` Before the first repo it calls GitHub until one call succeeds, at most ten times, 30 seconds apart; after the tenth failure it exits 2 with the stderr line `GitHub not reachable after 10 tries`.
- **R9.** `[dotfiles]` `_la_install_agent` accepts a schedule of `weekly` or `daily` and refuses any other value; the plists of `renovate-held` and `ledger-drift` differ from today's only by an added `_RHN_MAX_AGE_DAYS` of 8 in their environment.
- **R10.** `[dotfiles]` `setup_user` installs `com.brucejackson.security-alert` on `studio` and `studio-1` only, running `cadence-notify.sh security-alert <ai-config>/.claude/scripts/security_alert_check.py` every day at 09:12 local time.
- **R11.** `[dotfiles]` The status file of `security-alert`, seeded at install or written by a run, carries `max_age_days` 2, and doctor fails when it is older than that.
- **R12.** `[dotfiles]` Every line `cadence-notify.sh` prints on stderr after it knows the job's name starts with that name instead of `renovate-held`, and doctor's message for an incomplete run says `could not determine an answer` instead of `could not determine held majors`.
- **R13.** `[dotfiles]` The README lists the manual steps for a Python security PR, and CLAUDE.md no longer says that Renovate manages no Python.
- **V1.** Run the detector on the live fleet on a day that is not Monday and with the clock set to a Monday; compare both outputs with the open alerts and PRs read by hand on the same day.
- **V2.** Start the installed job once on the Studio; the message arrives on the operator's phone with a link that opens, and the operator confirms it.
- **V3.** The status file on the Studio shows a run on each of the two mornings after that.
- **V4.** On 2027-03-25, compare the waiting time of security updates since the start with the 10.8 and 11.7 hours above, and remove the job if the operator finds that it changed nothing.
- **N1.** The job never merges, labels, closes or dismisses anything.
- **N2.** No new GitHub token, secret or workflow permission.
- **N3.** No change to when `renovate-held` or `ledger-drift` run, or to what they report as findings.
- **N4.** No change to the weekly `uv.lock` refresh or its 14-day hold.

## Multi-Lens Review

### Round 1

Reviewed at commit: `82404342` (the first draft: daily PR alert plus a re-render command)

**Goal-Fit.** Finding: "nobody is told" is false for the watched repos; the control for renamed
markers cannot work, because old PRs match forever; the command is worth little.
Assumption: a daily message makes the operator act sooner than GitHub's notice; settled by asking.
Disposition: Addressed. The operator answered "A" (missed or forgotten) on 2026-12-25 and approved
this revision: the command is dropped, alerts are read as well, the control is replaced.

**Ergonomics.** Finding: the command would have finished one of its two precedents; the message
lacks a link; doctor's message names the wrong job; a failed network also stops the failure notice.
Assumption: the waits came from not knowing; settled by the same answer.
Disposition: Addressed in the same revision (links, R12, "What silence means").

**Risk.** Finding: a quiet 0 is possible when Renovate renames its markers; no code-execution or
stray-push path in the command; the Monday job would never have listed the two dotfiles PRs.
Assumption: Renovate keeps one of its two markers.
Disposition: Addressed in the same revision: alerts are reported without regard to those markers.
