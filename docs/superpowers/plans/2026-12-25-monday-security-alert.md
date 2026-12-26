# Monday Security Alert Implementation Plan

> **Status: DONE** — merged as ai-config#446 (16728105) and dotfiles#593 (adb4e6c4), 2026-12-26 UTC.
> Installed on the Studio the same evening: the job, started by launchd, reported `clean` with exit
> code 0. A marked test finding was sent through the same script. First scheduled run: Monday 2026-12-28 at 09:14.

spec: docs/superpowers/specs/2026-12-25-monday-security-alert-design.md

> **For agentic workers:** implement task by task, tests first. Steps use checkbox (`- [ ]`) syntax.

**Goal:** a Monday phone message that lists security updates still waiting in the fleet repos.

**Architecture:** a Python detector in ai-config prints findings and an exit code; the existing
`cadence-notify.sh` in dotfiles delivers them; a third LaunchAgent on the Studio runs it weekly.

**Tech Stack:** Python 3 standard library, `gh`, bash, launchd, unittest, bats.

## Global Constraints

- The detector takes no arguments, writes findings to stdout only and causes to stderr only.
- Exit codes: 0 nothing, 1 findings, 2 could not tell; 2 wins over 1.
- No GitHub write, no new token, no change to `renovate_held_check.py`, `fleet_repos.py`, the plist template or `uv.lock`.
- One PR per repo. The ai-config PR opens as a draft and is marked ready when every gate has passed.
- The dotfiles PR merges after the ai-config PR, so the job never points at a missing file.

## Verification

- `python3 .claude/scripts/security_alert_check.py; echo $?` in ai-config on the live fleet, compared with alerts and PRs read by hand (V1). Predicted: exit 1 while brucejacksonconsulting-site or another repo has an open alert with a fix.
- After both merges, on the Studio: `./setup_env.sh -t setup_user`, then `launchctl start com.brucejackson.security-alert`; the status file must not say `incomplete` (V2), and the message must arrive (V3).

## Facts measured on 2026-12-25 (gh 2.108.0, Linux)

- `gh api --paginate 'repos/<r>/dependabot/alerts?per_page=100'` prints one JSON array for all pages (dotfiles: 340 alerts, rc 0).
- Without permission: rc 1, stdout `{"message":"You are not authorized to perform this operation.",…,"status":"403"}`.
- Alerts switched off: stdout message `Dependabot alerts are disabled for this repository.`.
- Bad token: rc 1, stdout with `"status":"401"`. No network: rc 1, empty stdout. No login: rc 4.
- An alert without a fix has `security_vulnerability.first_patched_version` null.

---

### Task 1: Detector in ai-config

```yaml-task
id: 1
description: Add security_alert_check.py with tests, and correct the knowledge entry on Python updates
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R4, R5, R6, R7, R8, R12]
acceptance:
  - cmd: python3 -m pytest tests/test_security_alert_check.py -q
    exit_code: 0
  - cmd: make lint
    exit_code: 0
  - cmd: make typecheck
    exit_code: 0
  - cmd: make test
    exit_code: 0
max_retries: 3
files_touched:
  - .claude/scripts/security_alert_check.py
  - tests/test_security_alert_check.py
  - docs/knowledge/dotfiles-conventions.md
depends_on: []
```

**Files:** all three in an ai-config worktree, branch `feat/security-alert-check`.

**Interfaces:**

- Consumes from `renovate_held_check`: `OPEN_PR_LIMIT`, `age_days(created_at, now)`, `_gh(args)`, `_parse_bot_prs(out)`; from `fleet_repos`: `FLEET`, `OWNER`.
- Produces: `wait_for_github(gh, sleep) -> str | None` (the cause, or None when GitHub answered), `security_prs(gh, repo) -> list[dict]` and `open_alerts(gh, repo) -> tuple[list[dict], int]` (open alerts with a fix, count in any state), both raising `CheckFailed(cause)`; `alert_lines(repo, alerts, now) -> list[tuple]`; `run(gh, repos, now, sleep) -> tuple[list[str], int]`; `main() -> int`.

- [ ] Write one failing test per behaviour, then the code for it, in this order:
  1. `wait_for_github`: first try succeeds without sleeping; succeeds on the third try after two 30-second sleeps; ten failures give nine sleeps and `GitHub not reachable after 10 tries`; exit 4, and exit 1 with `"status":"401"`, end at once with `GitHub login rejected or missing: run gh auth login`.
  2. R1: listed by title marker alone, by branch marker alone, as a draft, with `automerge-ok`; not listed for a human author, an unmarked bot PR, or `[security]` in the middle of a title.
  3. R2 and R4: eight alerts for three packages give three lines; names differing in case are one package; highest severity, count, oldest age, and the lowest-numbered alert among the most severe; the request uses `--paginate` and `per_page=100`.
  4. R3: PR lines first, then critical to low, oldest first; no line for a null `first_patched_version`, or a state of `fixed`, `dismissed` or `auto_dismissed`.
  5. R5 to R7: each cause prints one stderr line and gives 2 (query failed, unparsable answer, PR listing at `OPEN_PR_LIMIT`, unknown severity, future timestamp, crash); a failing repo does not stop the others and their findings still print; alerts switched off prints `<repo>: Dependabot alerts are switched off`; no alert in any state in the fleet gives 2.
- [ ] `chmod +x` the script; `cadence-notify.sh` refuses a detector that is not executable.
- [ ] R12: in the section `CLAUDE.md budget: Dependency Python no update path`, say that Renovate opens Python security PRs in dotfiles that need `make sync-requirements-ci` by hand, and that routine updates come from the weekly `uv.lock` refresh.
- [ ] Mutate each branch of `run` and `wait_for_github` once and confirm that a test fails.
- [ ] Commit.

### Task 2: Monday job, messages and README in dotfiles

```yaml-task
id: 2
description: Install and check the security-alert job, name the running job in messages, document the steps
role: executor
model: sonnet
tdd: required
requirements: [R9, R10, R11, R13]
acceptance:
  - cmd: bats tests/setup_env/launch_agents.bats tests/setup_env/cadence_doctor.bats tests/scripts/cadence_notify.bats
    exit_code: 0
  - cmd: make lint
    exit_code: 0
  - cmd: '! command grep -q "Renovate manages no Python" CLAUDE.md'
    exit_code: 0
  - cmd: 'test "$(wc -c < CLAUDE.md)" -le 85000'
    exit_code: 0
max_retries: 3
files_touched:
  - lib/launch_agents.sh
  - lib/workflows.sh
  - lib/helpers.sh
  - scripts/cadence-notify.sh
  - tests/setup_env/launch_agents.bats
  - tests/setup_env/cadence_doctor.bats
  - tests/scripts/cadence_notify.bats
  - tests/setup_env/unit.bats
  - tests/setup_env/plugin_node_paths.bats
  - README.md
  - CLAUDE.md
  - docs/superpowers/README.md
depends_on: [1]
```

**Files:** as listed, in a dotfiles worktree, branch `feat/monday-security-alert`. `lib/workflows.sh`
is read and edited with the Read and Edit tools only, never named in a shell command.

**Interfaces:**

- Consumes: `.claude/scripts/security_alert_check.py` from Task 1.
- Produces: `install_security_alert_agent()` and `_doctor_check_security_alert_cadence()`.

- [ ] R9, tests first: on `studio` and `studio-1` the installer writes `com.brucejackson.security-alert.plist` whose arguments are `cadence-notify.sh`, `security-alert` and `<ai-config>/.claude/scripts/security_alert_check.py`, with Weekday 1, Hour 9, Minute 14; on `laptop` it writes nothing; the two existing plists keep minutes 7 and 21; `run_setup_user` calls the installer; doctor fails when its status file is missing, older than 8 days or incomplete, and is silent on another host; `run_doctor` calls the check.
- [ ] Code: `_la_install_agent "security-alert" "$(_rhn_ai_config_root)/.claude/scripts/security_alert_check.py" 14` behind `_rhn_is_cadence_host`; the wrapper `_doctor_check_cadence "security-alert"`; both call sites beside the `ledger-drift` ones; the new check stubbed wherever tests stub `_doctor_check_ledger_drift_cadence`.
- [ ] R10, tests first: run `cadence-notify.sh` as `security-alert` through each stderr branch (no channel, no credential, newline in a credential, failed delivery, missing detector, no temp file) and assert that the line starts with `security-alert: ` and holds no `renovate-held`; doctor's incomplete message is `could not determine an answer`.
- [ ] R11: a README section "Security updates that are waiting" with what each kind of line asks for and the five steps for a Python security PR; the CLAUDE.md sentence corrected within its byte budget (84876 of 85000 used); the Backlog row removed, because this design ships the decision it asks for.
- [ ] R13: a Backlog row "Check the Monday security alert on 2027-03-29" that points at V4.
- [ ] Mutate the minute, the job name and each message prefix once and confirm that a test fails.
- [ ] Commit. The full `make test` runs on `workstation` through the pre-push hook.

## Non-goal check

Checked on 2026-12-25 by one fresh reviewer against the four non-goals: N1 CLEAR, N2 CLEAR,
N3 CLEAR, N4 CLEAR. No plan change was needed.
