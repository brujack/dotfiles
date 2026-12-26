# Monday phone alert for security updates that are waiting

- **Date:** 2026-12-25
- **Status:** Approved
- **Approved:** 2026-12-25
- **Repos:** ai-config (detector) and dotfiles (schedule, status check, README)

## Problem

A security update can wait for weeks, because the notice about it is sent once and then lost. The
operator confirmed on 2026-12-25 that the usual cause is having missed or forgotten GitHub's
notification, not having chosen to wait.

Some waiting updates have no pull request at all: Renovate opens security PRs for some alerts only.

The Studio's Monday job `renovate-held` does not cover this. It lists held bot PRs, so it says
nothing about an alert without a PR, and it skips a PR that carries `automerge-ok`, which
dotfiles#462 and dotfiles#522 did.

## Measurements (2026-12-25)

| Fact | Population | Result |
| --- | --- | --- |
| Long waits | Dependabot alerts with a fixed release opened from 2026-10-25 to 2026-12-25 in the ten fleet repos, grouped by repo and package, names compared ignoring case | 24 groups; 7 had an alert open for more than 7 days and 5 for more than 14: 16.5, 18.8, 21.7, 24.0 and 27.8 days |
| Where | those five | npm packages in ai-devops and brucejacksonconsulting-site, and `cookie` in etch-cli |
| Messages under each rule | the same repos' alerts with a fixed release, replayed over 61 mornings from 2026-10-26, assuming each fix existed when its alert opened | every morning: 47 mornings with a message; first three mornings, then Mondays: 26; Mondays only: 9 |
| Longest Monday message | the same replay | 15 packages |
| Security PRs since 2026-11-01 | last 200 PRs of each of the ten repos, title holding `[security]` | five; branch ends `-vulnerability`, title ends `[security]`, `is_bot` true on all |
| PRs without a matching recent alert | those five | terraform_ansible#256, terraform_ansible#260 and etch-cli#194 |
| Alerts readable | all ten repos, from `claude` | yes, and switched on; math-proofs since 2026-12-25 by the operator's decision |

The sixth row is why the check reads PRs as well as alerts.

## Alternatives rejected

- **A message every morning, or on the first three mornings.** The operator chose Mondays only on
  2026-12-25, after seeing the replay. A weekly message shortens the waits of more than a week,
  which are the ones that were forgotten; it does nothing for an update handled within days.
- **Adding the alerts to `renovate-held`.** That job answers a different question, and its message
  would mix routine updates with security.
- **Watching the other eight repos on GitHub.** It adds notices of the kind that already gets lost,
  and none for an alert without a PR.
- **A command that finishes Renovate's Python PRs.** Review round 1 found it safe but worth little:
  two uses in two months, and it could not have finished dotfiles#522, which also needed a test
  fix. The manual steps go into the README instead.

## Design

### 1. Detector (ai-config): `.claude/scripts/security_alert_check.py`

It takes no arguments and prints one finding per line, for every repo in the fleet list:

- each open security PR: one by a bot whose title ends in `[security]` or whose branch ends in
  `-vulnerability`;
- each package with an open Dependabot alert that has a fixed release, whatever its severity.
  Alerts are grouped by repo and package, so eight alerts for three packages make three lines.

A package with an open security PR appears twice, once as each. Nothing is left out in favour of
something else, so Renovate renaming its markers cannot hide an update that has an alert. The most
severe packages come first. Every line ends with a link.

An alert with no fixed release is not reported, since there is nothing to do yet. An update that
cannot be installed yet, because another package holds it back, is reported every Monday. The
operator silences a line by merging the update or dismissing the alert on GitHub; the check keeps
no memory of its own.

The exit code keeps the contract `cadence-notify.sh` reads: 0 for nothing, 1 for findings, 2 for
"could not tell", and 2 wins. A repo whose alerts are switched off is a "could not tell" that names
the repo. So is a fleet where no repo holds any alert in any state, which is what a broken query
would look like. The module reuses the fleet list, `gh` runner, bot parser and age from
`renovate_held_check.py`.

The Studio may run a missed job just after waking. The detector first waits for GitHub to answer,
trying ten times, 30 seconds apart, before it looks at any repo. A rejected or missing login is told
apart from that and reported at once, because waiting does not fix it.

### 2. Monday job (dotfiles): LaunchAgent `security-alert`

A third caller of `_la_install_agent`, at minute 14, so it runs on Mondays at 09:14 local time on
the Studio. The installer, the plist template and the 8-day age limit stay as they are.

`cadence-notify.sh` sends the message as it does today. Its own error lines and one doctor message
name `renovate-held` or "held majors" whatever job is running; both will name the job.

A held security PR is also in the `renovate-held` message of the same morning. That is accepted.

**What silence means.** Usually that nothing is waiting. It can also mean:

- the message could not be sent: if the network or the ntfy server stays down, no failure notice
  can arrive either, and the next try is a week later;
- the job did not run, which doctor shows, but only when it is run on the Studio;
- an alert has no fixed release yet;
- a security PR carries neither marker and has no matching alert.

### 3. README (dotfiles)

A short section says what to do with a line: merge the PR when there is one, update the lock file
when there is none, dismiss the alert to accept the risk. It gives the steps for a Python security
PR: check out its branch in a worktree, `make sync-requirements-ci`, commit, push, and merge by
hand once CI is green. The CLAUDE.md line that says Renovate manages no Python is corrected: it
opens Python security PRs. So is the knowledge entry it points to, and the Backlog row about these
PRs is closed with a pointer to this design.

## Requirements

- **R1.** `[ai-config]` `.claude/scripts/security_alert_check.py` prints one line `<repo>#<pr>  <age>d  security PR  <title>  <url>` for every open PR in the fleet whose author has `is_bot` true and whose title ends in `[security]` or whose branch ends in `-vulnerability`, drafts and labelled PRs included.
- **R2.** `[ai-config]` It prints one line `<repo>  <age>d  <severity>  <package>  <n> alert(s)  <url>` for every repo and package, names compared ignoring case, holding at least one open Dependabot alert with a fixed release, where severity is the highest among those alerts, `<n>` counts them, age is that of the oldest, and the link is that of the lowest-numbered alert with the highest severity.
- **R3.** `[ai-config]` R1 lines come first, then R2 lines from critical to low, oldest first within a severity; it prints nothing else on stdout, and does not report alerts without a fixed release or alerts that are not open.
- **R4.** `[ai-config]` It reads every page of a repo's alerts.
- **R5.** `[ai-config]` It exits 0 when every query succeeded and nothing was printed, 1 when every query succeeded and something was printed, and 2 when a query failed, a PR listing reached its limit, a severity was not one of low, medium, high and critical, or it crashed; each of these prints one stderr line naming the cause, and the repo when there is one; findings made before a failure still print, and 2 wins over 1.
- **R6.** `[ai-config]` A repo whose Dependabot alerts are switched off gives exit 2 and the stderr line `<repo>: Dependabot alerts are switched off`, and the other repos are still checked.
- **R7.** `[ai-config]` It exits 2 and says so on stderr when no repo in the fleet has a Dependabot alert in any state.
- **R8.** `[ai-config]` Before the first repo it calls `gh api rate_limit` until one call succeeds, at most ten times, 30 seconds apart; after the tenth failure it exits 2 with the stderr line `GitHub not reachable after 10 tries`; a call that exits 4 or whose answer has `status` `401` ends the wait at once with exit 2 and the stderr line `GitHub login rejected or missing: run gh auth login`.
- **R9.** `[dotfiles]` `setup_user` installs `com.brucejackson.security-alert` on `studio` and `studio-1` only, running `cadence-notify.sh security-alert <ai-config>/.claude/scripts/security_alert_check.py` on Mondays at 09:14 local time, and doctor checks its status file as it checks the other two jobs.
- **R10.** `[dotfiles]` Every line `cadence-notify.sh` prints on stderr after it knows the job's name starts with that name instead of `renovate-held`, and doctor's message for an incomplete run says `could not determine an answer` instead of `could not determine held majors`.
- **R11.** `[dotfiles]` The README says what to do with each kind of line and lists the manual steps for a Python security PR, and CLAUDE.md no longer says that Renovate manages no Python, and the Backlog row `Renovate Python security PRs edit uv.lock without re-rendering` is closed.
- **R12.** `[ai-config]` The section `CLAUDE.md budget: Dependency Python no update path` of `docs/knowledge/dotfiles-conventions.md` no longer says that Renovate manages no Python.
- **R13.** `[dotfiles]` The Backlog in `docs/superpowers/README.md` holds a row for the V4 check, dated 2027-03-29.
- **V1.** Run the detector on the live fleet on a day with at least one open alert that has a fixed release, and compare its output with the open alerts and PRs read by hand.
- **V2.** Start the installed job once on the Studio through launchd; the status file says `held` or `clean`, not `incomplete`, which shows that the Studio's own login can read the alerts of all ten repos.
- **V3.** The message of the first run with a finding arrives on the operator's phone with a link that opens, and the operator confirms it.
- **V4.** On 2027-03-29, count the packages with an alert open for more than 14 days, over alerts opened since the first run, with the population and grouping of the "Long waits" row, and list packages held back by another package separately. The baseline is 5 of 24. If the share has not fallen, or the operator finds that the message changed nothing, remove the job.
- **N1.** The job never merges, labels, closes or dismisses anything.
- **N2.** No new GitHub token, secret or workflow permission.
- **N3.** No change to when `renovate-held` or `ledger-drift` run, or to what they report as findings.
- **N4.** No change to the plist template, to the weekly `uv.lock` refresh or to its 14-day hold.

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

### Round 2

Reviewed at commit: `800fdf0a` (a daily alert for PRs and high alerts, low and medium on Mondays)

**Goal-Fit.** Finding: worth building; one measurement was false (`filelock` alerts came seven hours
before the PR, not twelve after), and V4 used two PRs as its baseline that did have notices.
Assumption: a repeated message makes the operator act on updates without a PR; V4 measures it.
Disposition: Addressed. The row is replaced, V1, V2 and V4 are tightened.

**Ergonomics.** Finding: a message every morning would have come on most mornings and trained the
operator to ignore it; lines do not say what to do; names must be compared ignoring case.
Assumption: an update with a fixed release can be installed within a day or so. Known to be false
for one copy of `domutils`, held back by `postcss-html`; a weekly line is accepted for such cases.
Disposition: Addressed. Operator, 2026-12-25: "Change reminder to Monday morning". README steps and
R2 cover the rest.

**Risk.** Finding: low and medium alerts had one delivery attempt a week while the text promised the
next morning; alert pagination had no requirement.
Assumption: the Studio's login can read alerts on all ten repos; V2 settles it.
Disposition: Addressed. "What silence means" states the one-week gap, which now holds for every
finding by the operator's choice of Mondays; R4 covers pagination.

The revision after round 2 only removes parts: the daily schedule, the second age limit, the
template change, the severity tiers and the suppression rule. The three lenses were not run again;
the external review reads the result.

## External Review

### Round 1 (reviewed at `a78b657285f798cc2f43b96dae93178f55be47b7`)

Report: [round1.md](2026-12-25-monday-security-alert-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | V4 uses 14 days, one stated population and grouping, and lists held-back packages separately; baseline recounted as 5 of 24; R13 adds the dated reminder | unjudged | approved as fixed, 2026-12-25 |
| F1.2 | Fixed | R8 reports a rejected or missing login at once. Confirmed with gh 2.108.0 on Linux: a bad token gives rc 1 with `"status":"401"` on stdout, no network gives rc 1 with empty stdout | unjudged | approved as fixed, 2026-12-25 |
| F1.3 | Fixed | R5 requires one stderr line naming the cause for each exit 2 | unjudged | approved as fixed, 2026-12-25 |
| F1.4 | Fixed | "What silence means" lists all four cases | unjudged | approved as fixed, 2026-12-25 |
| F1.5 | Fixed | R11 closes the Backlog row; R12 covers the ai-config knowledge entry | unjudged | approved as fixed, 2026-12-25 |

Stopped: reviewer recommended stopping in round 1
