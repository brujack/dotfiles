# Daily alert for open security PRs, and one command to finish Renovate's Python ones

- **Date:** 2026-12-25
- **Status:** Draft, not yet reviewed or approved
- **Repos:** dotfiles (schedule, command) and ai-config (detector)

## Problem

Renovate opens a security PR when a dependency has a published fix. Two things then keep it open.

1. **Nobody is told.** The Studio's `renovate-held` job lists held bot PRs on Mondays only, so a
   security PR opened on a Tuesday can wait six days before it is mentioned.
2. **In dotfiles, a Python one cannot pass CI.** Renovate changes `uv.lock` but cannot run
   `make sync-requirements-ci`, so the five generated `requirements-*.txt` files go stale and
   `check-requirements-ci` fails. Someone has to regenerate and push them by hand.

## Measurements (2026-12-25)

Population: every PR of the ten fleet repos whose title holds `[security]` (last 200 PRs per repo).

| Fact | Result |
| --- | --- |
| Security PRs since 2026-11-01 | five: dotfiles#462, dotfiles#522, terraform_ansible#256, terraform_ansible#260, etch-cli#194 |
| Branch and title | all five have a branch ending `-vulnerability` and a title ending `[security]`; author `app/renovate`, `is_bot` true, same repo |
| dotfiles#462 (tornado) | opened 09:14 UTC, first human commit 20:03, merged 20:13: 10.8 hours waiting, 11 minutes of work |
| dotfiles#522 (filelock) | opened 08:49 UTC, first human commit 20:30, merged 21:58: 11.7 hours waiting, 88 minutes of work, mostly a bug in one of our tests |
| Regenerating from Renovate's own commit | 1 s, exit 0; for #522 all five files equal the hand fix; for #462 four do and `requirements-runtime-ci.txt` differs in one `pywinpty` marker, because the fix predates the pinned uv (dotfiles#463) |
| Regenerating with the network blocked | #462's tree, `UV_OFFLINE=1` and a dead proxy: exit 0 |
| Monday job | `renovate-held` last ran 2026-12-21 on schedule and reported 7 findings |
| Open today | Pillow 13.0.0 has two medium Dependabot alerts with no fixed release, so no PR exists yet |

The waiting is the larger part by far, so the alert matters more than the command.

## Alternatives rejected

- **A workflow that regenerates the files on Renovate's branch.** A push made with `GITHUB_TOKEN`
  starts no CI, so the operator would still close and reopen the PR and then merge it. It adds a
  workflow with `contents: write` to a public repo and tells nobody that the PR exists.
- **The same workflow with a personal token.** CI would start, at the price of a long-lived
  credential with write access.
- **Turning Renovate's Python security PRs off** and relying on the weekly `uv.lock` refresh. That
  path holds a release until it is 14 days old (ADR-0057), so a security fix would wait two to
  three weeks.

## Design

### 1. Detector (ai-config): `.claude/scripts/security_pr_check.py`

It lists every open security PR in the fleet, whatever its labels, checks or draft state. A PR
counts when its author is a bot and its title ends in `[security]` or its branch ends in
`-vulnerability`; both are Renovate's own markers, and either is enough, so one changing does not
hide a PR.

It keeps the contract `cadence-notify.sh` already reads from `renovate_held_check.py`: no
arguments, one finding per line on stdout and nothing else, exit 0 for none, 1 for at least one, 2
for "could not tell", with 2 winning over 1. It imports that module's repo list, `gh` runner,
transport control, bot parser, age and line format instead of copying them.

Its positive control: across the fleet, at least one PR in any state must match the same rule.
Five do today. If Renovate renames both markers, the control finds none and the result is 2, never
a quiet 0.

The Studio may run a missed job just after waking, before the network is up. The detector therefore
retries a repo's failed transport control up to three times, 20 seconds apart, before it reports 2.

### 2. Daily job (dotfiles): LaunchAgent `security-prs`

`_la_install_agent` gains a schedule argument, `weekly` or `daily`, and the template two more
placeholders: the weekday entry (empty for `daily`) and the heartbeat's age limit. Weekly jobs
render exactly as they do today, with a limit of 8 days. `security-prs` runs every day at 09:12
local time on the Studio only, with a limit of 2 days, which also goes into the heartbeat seeded at
install. Doctor checks its heartbeat like the other two.

`cadence-notify.sh` is unchanged apart from its log prefix, which says `renovate-held` for every
job today. No open security PR sends nothing. An open one is sent again every morning until it is
merged or closed. A failed check is sent as INCOMPLETE.

### 3. Command (dotfiles): `make fix-renovate-pr PR=<number>`

It runs `scripts/fix-renovate-pr.sh <number>`. In order, stopping at the first refusal with nothing
pushed:

1. Read the PR. Refuse unless it is open, targets `master`, comes from this repo, is authored by
   `app/renovate` with `is_bot` true, and its branch matches `renovate/pypi-<name>`.
2. Fetch the branch. Refuse when its commit is not the one the PR reports.
3. Compare the branch with its merge base on `master`, from git and not from GitHub's file list.
   Refuse unless every changed path is `uv.lock` or one of the five generated files, `uv.lock` is
   among them, and each is a regular, non-executable file. After this, every script and Makefile
   in the tree is `master`'s own.
4. Check the commit out in a temporary worktree and run `make sync-requirements-ci` there.
   Refuse when anything but the five files changed.
5. When nothing changed, say the files are already current and stop with exit 0.
6. Commit the changed files and push to the same branch without force, through the normal hooks:
   the secret scan and the full test suite. A branch that moved meanwhile makes git refuse.
7. Print the PR's address and say that merging is by hand.

The temporary worktree is removed on every exit, including Ctrl-C. `DRY_RUN=1` stops after step 5
and prints which files would change. The command never merges, labels or approves.

After a commit by someone else, Renovate stops updating its branch. That is accepted: the PR is
about to be merged.

## Requirements

- **R1.** `[ai-config]` `.claude/scripts/security_pr_check.py` prints one line `<repo>#<pr>  <age>d  <author login>  <branch>  <title>` for every open PR in the fleet whose author has `is_bot` true and whose title ends in `[security]` or whose branch ends in `-vulnerability`, drafts and labelled PRs included, and prints nothing else on stdout.
- **R2.** `[ai-config]` The detector exits 0 when every query succeeded and no PR matched, 1 when every query succeeded and at least one matched, and 2 when a query or control failed, a listing reached its limit, or it crashed; findings made before a failure still print, and 2 wins over 1.
- **R3.** `[ai-config]` The detector exits 2 when no PR in any state across the fleet matches the R1 title-or-branch rule, and names that control on stderr.
- **R4.** `[ai-config]` A repo's failed transport control is tried three times in total, 20 seconds apart, before it counts as a failure.
- **R5.** `[dotfiles]` `_la_install_agent` accepts a schedule of `weekly` or `daily` and refuses any other value; the plists of `renovate-held` and `ledger-drift` stay byte-identical to today's apart from an added `_RHN_MAX_AGE_DAYS` of 8 in their environment.
- **R6.** `[dotfiles]` `setup_user` installs `com.brucejackson.security-prs` on `studio` and `studio-1` only, running `cadence-notify.sh security-prs <ai-config>/.claude/scripts/security_pr_check.py` every day at 09:12 local time.
- **R7.** `[dotfiles]` The heartbeat of `security-prs`, seeded or written by a run, carries `max_age_days` 2, and doctor fails when it is older than that.
- **R8.** `[dotfiles]` Messages `cadence-notify.sh` prints on stderr name the job that is running, not `renovate-held`.
- **R9.** `[dotfiles]` `scripts/fix-renovate-pr.sh <number>` pushes nothing and exits 1, naming the reason, when the PR is not open, does not target `master`, comes from a fork, is not authored by `app/renovate` with `is_bot` true, has a branch not matching `^renovate/pypi-[A-Za-z0-9._-]+$`, or has a head commit that differs from the fetched branch.
- **R10.** `[dotfiles]` It pushes nothing and exits 1 when the branch, compared by git with its merge base on `origin/master`, changes any path other than `uv.lock`, `requirements-ci.txt`, `requirements-runtime-ci.txt`, `requirements-ci-test.txt`, `requirements-ci-mutation.txt` and `requirements-ci-audit.txt`, does not change `uv.lock`, or holds any of those six as anything but a mode `100644` file; it runs nothing from the branch before this check.
- **R11.** `[dotfiles]` It regenerates the files with `make sync-requirements-ci` in a temporary worktree of the PR's head commit, pushes nothing and exits 1 when that fails or changes any other path, and exits 0 without a commit when nothing changed.
- **R12.** `[dotfiles]` Otherwise it makes one commit holding only the changed generated files and pushes it to the PR's branch without `--force` and without bypassing any git hook.
- **R13.** `[dotfiles]` `DRY_RUN=1` stops before the commit and lists the files that would change; the temporary worktree is removed on success, failure and SIGINT or SIGTERM.
- **R14.** `[dotfiles]` `make fix-renovate-pr PR=<number>` runs the script, and refuses a missing or non-numeric `PR`.
- **V1.** Replaying R11 on the first commit of dotfiles#522 gives five files equal to those in its second commit.
- **V2.** After merge, the first scheduled run of `security-prs` on the Studio writes a heartbeat with `result` `clean` or `held`, within two days.
- **V3.** The next real Python security PR in dotfiles is finished with the command, and its CI starts without a close and reopen; the time from opening to merge is recorded here.
- **N1.** The command never merges, labels, approves or closes a PR.
- **N2.** No new GitHub token, secret or workflow permission.
- **N3.** No change to the weekly `uv.lock` refresh or its 14-day hold.
- **N4.** Dependabot alerts without a PR, such as Pillow's today, are not reported by this job.
