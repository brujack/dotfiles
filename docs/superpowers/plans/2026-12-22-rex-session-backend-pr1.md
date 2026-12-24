# Rex Session Backend (PR1) Implementation Plan

> **Status: DONE** — merged as dotfiles#566 (93f7e563), 2026-12-23.

spec: docs/superpowers/specs/2026-12-22-rex-session-backend-design.md
scope: PR1

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give `bin/repo-session` a per-host Rex backend, guard every repo with a live-Claude check on both backends, ship the Rex config and Rex.app preferences dotfiles manages, and extend doctor, with both hosts still on `tmux`.

**Architecture:** A shared `lib/claude_live.sh` answers "is this repo live" from `/proc` (seam `_PROC_ROOT`) for `bin/repo-session` and doctor. `bin/repo-session` reads `REPO_SESSION_BACKEND` from `config/repo-sessions.sh`, takes one `flock` for the live check and create, and on a `rex` host creates sessions with `rex --autostart=false new`. `lib/rex_config.sh` links `config/rex/init.lua` and `clients.lua` and applies `config/rex/app-settings` to Rex.app's preferences through `lib/rex_app_settings.py`.

**Tech Stack:** bash, bats, jq, flock(1), Rex 1.1.0 Lua config, macOS `defaults`, Python 3.9+ stdlib (`plistlib`, `json`).

## Global Constraints

- Every `rex` invocation in `repo-session` and doctor passes `--autostart=false` (R5).
- The claude command is exactly `zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'` (R3).
- Lock: `flock -w ${REPO_SESSION_LOCK_WAIT:-120} -E 7` on `${XDG_RUNTIME_DIR}/repo-session.lock`; seams `_REPO_SESSION_LOCK`, `_FLOCK_BIN` (R5).
- Exit codes: 1 repo failed, 2 usage/bad dir, 3 list unreadable, 4 interactive on rex host, 5 unknown backend, 6 `rex ls` unusable, 7 lock, 8 interactive tmux with a live Claude outside tmux.
- Every message string is copied byte for byte from the spec's R text; tests assert the full string.
- `rex` reached only through `_REX_BIN` and `tests/mocks/rex`; `/proc` only through `_PROC_ROOT`; `flock` only through `_FLOCK_BIN` (R14).
- Both hosts ship `tmux` (R1); nothing in PR1 flips a host or edits `.warp/launch_configurations/*.yaml`.
- N1–N6 hold: ssh only, never two live Claudes per repo, no Warp change, no `rex skill setup`, no ADR-0059 routing change, the client action never runs `ssh`.
- `CLAUDE.md` is 84990/85000 bytes: no task edits it.
- `make test` runs about 104 s under `bats --jobs 24`; run it as `make test < /dev/null` with a Bash timeout of 600000.
- New `.bats` files go in `tests/bats-files.txt` (`git ls-files '*.bats' | LC_ALL=C sort > tests/bats-files.txt`) (no `tests/bats-weights.tsv` row: `repo_session.bats` has none either). Every new tracked `lib/*.sh` is sourced from `setup_env.sh` and gets a `file:marker` entry in `tests/setup_env/unit.bats` (two tests there count them).

---

### Task 1: Shared live-Claude check

```yaml-task
id: 1
description: Add lib/claude_live.sh, which prints pid and cgroup for each live Claude of a repo read from _PROC_ROOT
role: executor
model: sonnet
tdd: required
requirements: [R2, R14]
acceptance:
  - cmd: bats --jobs 8 tests/scripts/claude_live.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [lib/claude_live.sh, tests/scripts/claude_live.bats, tests/bats-files.txt, setup_env.sh, tests/setup_env/unit.bats]
depends_on: []
```

**Interfaces:**

- Produces: `claude_live_pids <name> <abs_dir>` prints one `<pid>\t<cgroup>` line per live process, returns 0 always. `<cgroup>` is the path after the last `::` of `${_PROC_ROOT:-/proc}/<pid>/cgroup` line `0::<path>`, or `-` when unreadable. Live: `basename` of argv[0] (first NUL field of `cmdline`) is `claude`, and either two adjacent argv elements are `--name` and `<name>`, or `readlink <proc>/<pid>/cwd` equals `<abs_dir>` or starts with `<abs_dir>/`. Only all-digit entries of the proc root are read. The file has a sourcing guard on its last line and no top-level side effects, so `bin/repo-session` (Task 2) and `lib/repo_sessions.sh` (Task 7) can source it.

**Tests (fixture proc root under `BATS_TEST_TMPDIR`, `cmdline` written with `printf 'claude\0--name\0dotfiles\0'`, `cwd` as a symlink):** live by name; live by cwd equal; live by cwd below (`<abs_dir>/sub`); not live for sibling worktree `<abs_dir>-wt-x`; not live when argv[0] is `node` with `--name dotfiles`; `/usr/local/bin/claude` as argv[0] is live; `--name` as last argv element (no value) is not live; `--name=dotfiles` is not live (spec says two adjacent elements); two live pids print two lines; unreadable cgroup prints `-`; non-numeric entries (`self`) ignored. Mutation control: change `== "${abs}/"*` to `== "${abs}"*` and confirm the sibling-worktree test fails; record it in the report.

---

### Task 2: Backend switch, live check on both backends, lock, tmux paths

```yaml-task
id: 2
description: Add REPO_SESSION_BACKEND, tests/mocks/rex, the flock section and the live check to bin/repo-session's tmux paths
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R5, R14]
acceptance:
  - cmd: bats --jobs 8 tests/scripts/repo_session.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [bin/repo-session, config/repo-sessions.sh, tests/mocks/rex, tests/scripts/repo_session.bats]
depends_on: [1]
```

**Files:**

- `config/repo-sessions.sh`: add `declare -A REPO_SESSION_BACKEND=( [claude]=tmux [workstation]=tmux )` with a comment that the operator flips one host per commit (Design 1) and extend the SC2034 reason to name the new array.
- `bin/repo-session`: resolve its own real path (`readlink -f "${BASH_SOURCE[0]}"`, fall back to `BASH_SOURCE[0]`) and source `../lib/claude_live.sh`; on failure print `repo-session: cannot load lib/claude_live.sh` and exit 1. Read backend in the same subshell as `REPO_SESSIONS` (`${REPO_SESSION_BACKEND[${host}]-tmux}`); `_REPO_SESSION_HOST` seam keeps working. Any value other than `tmux`/`rex` → stderr `repo-session: unknown backend '<value>' for <host>`, exit 5, before any repo runs and before the lock, in both `--all` and single-dir modes.
- Lock: `_repo_session_lock` opens fd 9 on `${_REPO_SESSION_LOCK:-${XDG_RUNTIME_DIR}/repo-session.lock}`; open failure (including unset `XDG_RUNTIME_DIR` with no seam) prints `repo-session: cannot open the lock file <path>` and exits 7; then `"${_FLOCK_BIN:-flock}" -w "${REPO_SESSION_LOCK_WAIT:-120}" -E 7 9`, rc 7 prints `repo-session: another repo-session run holds the lock on <host>; rerun shortly` and exits 7. Every `tmux`/`rex` child runs with `9>&-`. `--all` takes the lock once around the whole loop.
- tmux detached: live check first (Task 1); live → success, no tmux call. tmux interactive: `has-session` → attach (lock released first, no live check); else live → stderr `repo-session: <name> already has a running Claude (pid <pid>, cgroup <cgroup>); not starting a second one`, exit 8 (first live line); else `new-session -d` under lock, release, then `new-session -A` attach.
- `tests/mocks/rex`: logs `$*` to `${MOCK_REX_LOG}`; `ls` prints `${MOCK_REX_LS_FILE}` content (or exits `${MOCK_REX_LS_EXIT}` when set); `new` exits `${MOCK_REX_NEW_EXIT:-0}` and, when `MOCK_REX_NEW_MAKES_LIVE` names a fixture proc dir template, copies it into `${_PROC_ROOT}` (lets Task 3 test the post-create wait); prints `{"session_id":"session:mock"}` on `new`.
- `tests/scripts/repo_session.bats` `setup()`: set `_PROC_ROOT` to an empty fixture dir, `_FLOCK_BIN` to a stub honouring `MOCK_FLOCK_EXIT` (default 0), `_REPO_SESSION_LOCK` to a tmpdir path, `_REX_BIN` to `tests/mocks/rex`. Existing 28 tests stay green unchanged otherwise.

**Tests:** unknown backend exit 5 + message (single and `--all`); host with no backend entry uses tmux; live repo detached → no tmux `new-session` logged; `--all` mixes live and non-live; interactive live → exit 8 with pid and cgroup in message; interactive with existing tmux session attaches even when live; lock contention (`MOCK_FLOCK_EXIT=7`) → exit 7 message; unopenable lock path → exit 7 `cannot open the lock file`; the attach call happens after the lock is released (stub flock records fd state, or assert `9>&-` by having the tmux stub check `/proc/self/fd/9` absence on Linux only via `[[ -e /dev/fd/9 ]]`).

---

### Task 3: Rex backend in bin/repo-session and the --boot unit

```yaml-task
id: 3
description: Implement the rex branches of repo-session (create, existing-label, ls failure, post-create wait, --boot, interactive exit 4) and switch the unit to --boot
role: executor
model: sonnet
tdd: required
requirements: [R3, R4, R5, R6, R7, R14]
acceptance:
  - cmd: bats --jobs 8 tests/scripts/repo_session.bats tests/setup_env/repo_sessions.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [bin/repo-session, config/systemd/repo-sessions.service, tests/scripts/repo_session.bats, tests/setup_env/repo_sessions.bats, tests/mocks/rex]
depends_on: [2]
```

**Behaviour (rex host, all under the Task 2 lock):**

1. Live → success, no `rex` call.
2. `"${_REX_BIN:-rex}" --autostart=false ls --json`; non-zero, or `jq -e '(type=="object") and ((.sessions|type)=="array" or .sessions==null)'` fails → `repo-session: cannot list Rex sessions on <host>; created nothing`, exit 6 (single) or mark the repo `6`.
3. A session with `.label == <name>` (`jq -e --arg n "$name" '(.sessions // [])|any(.label==$n)'`) → `repo-session: <name>: Rex session exists without a running Claude; start claude in it or close it, then rerun`, repo fails 1.
4. Else `rex --autostart=false new <name> -c ${HOME}/git-repos/personal/<dir> --json -- zsh -ic 'claude --name "$(basename "$PWD")" --remote-control; exec zsh'`; non-zero → repo fails 1; then print `repo-session: waiting for <name> to start` and poll the live check every 0.2 s up to `${REPO_SESSION_LIVE_WAIT:-30}` s; never live → repo fails 1.

`--all` on rex: existing exit 3, then exit 5, then exit 7, before any repo; after the loop exit 6 if any repo hit step 2, else 1 if any failed, else 0. `--boot` (only valid with `--detached --all`): rex host → print `repo-session: <host> runs Rex; Rex restores sessions, run the repo-sessions action to recreate`, exit 0, no lock, no `rex` call; tmux host → same as `--detached --all`. Interactive `repo-session <dir>` on rex → `repo-session: <host> runs Claude sessions in Rex; open Rex.app (host <host>) instead of attaching here`, exit 4, no `rex` call. Update `usage()` to show `--boot`. Unit: `ExecStart=%h/.local/bin/repo-session --detached --all --boot`; no `After=rex.*`.

**Tests (rex backend via fixture map):** create logs the exact `new` argv; `{"sessions": null}` fixture → repo created (R14); `{"sessions": []}` → created; label present → exit 1 message, no `new`; `ls` exit 1 → exit 6 message, no `new`; `ls` prints `[]` or `{"sessions":"x"}` → exit 6; `--all` with one ls failure and one other failure → 6; `new` fails → 1; post-create wait succeeds when `MOCK_REX_NEW_MAKES_LIVE` populates proc (with `REPO_SESSION_LIVE_WAIT=2`); never live → 1 after the wait (`REPO_SESSION_LIVE_WAIT=1`); every logged `rex` call contains `--autostart=false`; `--boot` on rex exits 0 with message and no rex/flock call; `--boot` on tmux runs the tmux create; interactive on rex exit 4. `tests/setup_env/repo_sessions.bats`: a test that the unit's `ExecStart` line ends with `--detached --all --boot`.

---

### Task 4: Warp launch configs must not attach to a rex host

```yaml-task
id: 4
description: Extend tests/scripts/warp_launch_configs.bats so a Warp exec line attaching to a rex-backend host fails, against a fixture map and the shipped map
role: executor
model: sonnet
tdd: required
requirements: [R8]
acceptance:
  - cmd: bats --jobs 8 tests/scripts/warp_launch_configs.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [tests/scripts/warp_launch_configs.bats]
depends_on: [2]
```

Add `rex_hosts <map>` (prints hosts whose `REPO_SESSION_BACKEND` is `rex`, read in a subshell from `${REPO_SESSIONS_FILE}`) and `attaching_hosts <yaml>` (hosts of `ssh -t <host> .local/bin/repo-session` lines). Test A: fixture map with `[claude]=rex` against a fixture yaml containing `exec: ssh -t claude .local/bin/repo-session dotfiles` fails the check (run the check function, assert non-zero and the message names `claude`). Test B: the same check over the shipped `config/repo-sessions.sh` and the three shipped configs passes. Change the existing "session tabs equal the pairs" test to compare only pairs whose host backend is not `rex` (no change in outcome today). RED: Test A must fail before the check function exists.

---

### Task 5: Rex config files and their links

```yaml-task
id: 5
description: Add config/rex/init.lua and clients.lua plus lib/rex_config.sh linking them, with a rex config check WARN
role: executor
model: sonnet
tdd: required
requirements: [R9, R10, R14]
acceptance:
  - cmd: bats --jobs 8 tests/setup_env/rex_config.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [config/rex/init.lua, config/rex/clients.lua, lib/rex_config.sh, lib/constants.sh, lib/helpers.sh, lib/workflows.sh, setup_env.sh, tests/setup_env/unit.bats, tests/setup_env/rex_config.bats, tests/bats-files.txt]
depends_on: []
```

**`config/rex/init.lua`** (verified with `rex config check` on claude 2026-12-22: a missing `clients.lua` passes, a broken one fails, a valid one loads):

```lua
rex.set("resume.trust.claude.dir", "~/git-repos/personal")
rex.set("resume.trust.claude.flags.--remote-control", "keep")
rex.set("resume.trust.claude.flags.--name", { "keep", values = 1 })
-- clients.lua is linked only on REX_CLIENT_HOSTS; an error inside it still fails the config.
local ok, err = pcall(require, "clients")
if not ok and not tostring(err):find("module clients not found", 1, true) then error(err, 0) end
```

followed by studio's current key bindings, copied verbatim from `ssh studio cat ~/.config/rex/init.lua` (the `ctrl+a` prefix block: `rex.bind("ctrl+a>ctrl+a", ...)`, four `alt+<arrow>` `pane.focus`, `shift+left/right` tab switching, `ctrl+a>v`, `ctrl+a>h`, `ctrl+a>r`), since linking replaces studio's local file.

**`config/rex/clients.lua`:** `rex.host{ label = "claude", endpoint = "ssh://claude" }`, same for `workstation`, and `rex.action{ name = "repo-sessions", title = "Recreate repo Claude sessions", run = function(ctx, args) ... end }` which, for each label in `rex.servers()` equal to `claude` or `workstation`, calls `rex.server(label).call("session.create", { label = "repo-sessions-run", initial_windows = { { window_label = "repo-sessions", layout = rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = { command = { "sh", "-c", 'exec "${HOME}/.local/bin/repo-session" --detached --all' }, exit = { on_completion = false } } } } } })`, collects per-label errors, and raises one error naming every label that failed or was missing from `rex.servers()`. No `ssh` in any command (N6; V7 showed `rex.server` only resolves labels from `rex.servers()` and only from Rex.app).

**`lib/constants.sh`:** `readonly REX_CLIENT_HOSTS="studio studio-1 laptop laptop-1 reception reception-1"`.

**`lib/rex_config.sh`** (sourced in `setup_env.sh` beside `lib/repo_sessions.sh`; called from `run_setup_user` after `install_repo_sessions` as `install_rex_config || log_warn "rex config not installed — see above"`): `install_rex_config` on `HAS_DEVTOOLS` links `init.lua` to `~/.config/rex/init.lua` via `safe_link`; on a `REX_CLIENT_HOSTS` host (`${_REX_CONFIG_HOST:-$(hostname -s)}`) also links `clients.lua`; then, when `"$(_bats_seam "${_REX_BIN:-}" rex)"` resolves, runs `<rex> --autostart=false config check` and `log_warn "rex: config check failed — run: rex config check"` on non-zero. Also add `_doctor_check_rex_config` (a dispatcher returning 0 that Tasks 6 and 7 fill in inside `lib/rex_config.sh`) and register it in `run_doctor` after `_doctor_check_rex_server`. Move the existing theme link from `setup_dotfile_symlinks` (`lib/helpers.sh` around line 2569) into this function unchanged in effect (still every host).

**Tests** (`HOME` fixture, seams `_REX_CONFIG_HOST`, `_REX_BIN` stub recording argv and exiting `MOCK_REX_CHECK_EXIT`): init.lua linked on HAS_DEVTOOLS, not without; clients.lua linked only for `studio`, `reception-1`, not for `claude`; config check WARN on stub rc 1 and silence on rc 0; stub sees `--autostart=false config check`; theme link still created; static checks: init.lua holds the three `rex.set` lines and the `pcall(require, "clients")` line; clients.lua has no `ssh ` outside `endpoint =` lines, names `repo-sessions-run`, `--detached --all`, `on_completion = false`, `rex.servers()`. Idempotent: second run changes no link.

---

### Task 6: Rex.app preferences on client Macs

```yaml-task
id: 6
description: Track studio's Rex.app look in config/rex and apply/check it on REX_CLIENT_HOSTS through lib/rex_app_settings.py
role: executor
model: sonnet
tdd: required
requirements: [R16, R17, R14]
acceptance:
  - cmd: python3 -m unittest tests.test_rex_app_settings -v
    exit_code: 0
  - cmd: bats --jobs 8 tests/setup_env/rex_config.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [config/rex/app-settings, config/rex/green-on-black.theme.json, lib/rex_app_settings.py, tests/test_rex_app_settings.py, lib/rex_config.sh, tests/setup_env/rex_config.bats]
depends_on: [5]
```

**Data:** `config/rex/app-settings`, one `key<TAB>type<TAB>value` per line, types `string`/`float`: `Workspace.sidebarPosition string left`, `Workspace.tabStyle string vertical`, `Workspace.appearance string dark`, `Workspace.terminalFontName string MesloLGSDZ Nerd Font Mono`, `Workspace.terminalFontPointSize float 14`, `Workspace.terminalCursorStyle string bar`, `Workspace.inactivePaneFadeMode string both`, `Workspace.tabIconTintMode string off`, `Workspace.darkThemeID string custom-8220ABF8-05DF-4DCA-AFA6-332962E7DA35` (types measured with `defaults read-type` on studio). `config/rex/green-on-black.theme.json`: studio's entry, captured with `ssh studio 'python3 -c "import plistlib,json,os;p=plistlib.load(open(os.path.expanduser(\"~/Library/Preferences/com.superlogical.rex.plist\"),\"rb\"));print(json.dumps([x for x in json.loads(p[\"Workspace.customThemes\"]) if x[\"id\"]==\"custom-8220ABF8-05DF-4DCA-AFA6-332962E7DA35\"][0],indent=2,sort_keys=True))"' > config/rex/green-on-black.theme.json` (about 29 KB).

**`lib/rex_app_settings.py`** (python3 -I, stdlib only, 3.9-compatible): `diff <settings> <theme> <plist>` prints one differing/missing key per line (`Workspace.customThemes` when no entry equals the theme by id and content), exit 0; `plan <settings> <theme> <plist>` prints `defaults write` argument lines (`-string`/`-float`, and for the theme `-data <hex>` of the current `customThemes` JSON array with the same-id entry replaced or appended, every other entry kept); a missing plist means "all keys missing" and an empty theme array. Unreadable/invalid inputs exit 2 with a message.

**`lib/rex_config.sh`:** `install_rex_app_settings` (MACOS and `REX_CLIENT_HOSTS` only): if `"${_REX_APP_PGREP:-pgrep}" -x Rex` finds it, `log_warn "rex: quit Rex.app and re-run setup_user"` and write nothing; else run `plan` on `${_REX_APP_PLIST:-${HOME}/Library/Preferences/com.superlogical.rex.plist}` and execute each line as `"${_DEFAULTS_BIN:-defaults}" write com.superlogical.rex <args>`; a second run plans nothing. `_doctor_check_rex_app_settings` (same gate): one `doctor_warn "rex-app" "<key> differs from config/rex/app-settings — run: quit Rex.app; ./setup_env.sh -t setup_user"` per `diff` line, `doctor_pass` when none; call it from `_doctor_check_rex_config` (Task 5).

**Tests:** unittest — plan replaces same-id entry and keeps another custom theme; plan appends when absent; plan empty when equal (idempotent); diff names each wrong scalar; float vs string; missing plist; invalid JSON exit 2. Bats — Rex running → WARN and no defaults call; not running → defaults stub receives `write com.superlogical.rex Workspace.sidebarPosition -string left`; non-client host → nothing; doctor WARN text exact.

---

### Task 7: Doctor for rex hosts, live duplicates and the client link

```yaml-task
id: 7
description: Extend _doctor_check_repo_sessions with the R11 checks and add the clients.lua link FAIL on client Macs
role: executor
model: sonnet
tdd: required
requirements: [R11, R14]
acceptance:
  - cmd: bats --jobs 8 tests/setup_env/repo_sessions.bats tests/setup_env/rex_config.bats < /dev/null
    exit_code: 0
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [lib/repo_sessions.sh, lib/rex_config.sh, tests/setup_env/repo_sessions.bats, tests/setup_env/rex_config.bats]
depends_on: [3, 6]
```

`lib/repo_sessions.sh` sources `lib/claude_live.sh` (path from `_repo_sessions_repo_root`). Every host with an entry: `doctor_warn "repo-sessions" "more than one live Claude for: <names>"` for repos with ≥2 `claude_live_pids` lines. Backend read like `bin/repo-session` (new `_repo_sessions_backend`). Rex host, replacing the tmux-session arm: FAIL `rex.service and rex.socket are both inactive — run: systemctl --user start rex.socket` when `systemctl --user is-active` is not `active` for both; the existing linger FAIL stays; FAIL `cannot list Rex sessions — run: rex --autostart=false ls` when `rex --autostart=false ls --json` fails or is not the R4 shape; WARN `no live Claude for: <names> — run the repo-sessions action` for listed repos not live; WARN `Claude outside rex.service: <name> (pid <pid>)` for a live pid whose cgroup does not contain `/rex.service/`; WARN `open repo-sessions-run session(s): <session_id ...> — close them in Rex.app` when any session label is `repo-sessions-run`. The tmux host arm is unchanged. `lib/rex_config.sh`: `_doctor_check_rex_client_link` FAIL `~/.config/rex/clients.lua is not this repo's link — run: ./setup_env.sh -t setup_user` on a `REX_CLIENT_HOSTS` Mac when the path is not a symlink to the repo file; call it from `_doctor_check_rex_config`. Tests use `_PROC_ROOT`, `_REX_BIN` (mock), `_SYSTEMCTL_BIN`, `_LOGINCTL_BIN` and the fixture map; each message asserted in full; a tmux host gets no rex call.

---

### Task 8: Stale-server warning text

```yaml-task
id: 8
description: Reword _rex_server_stale_warning to say a restart keeps sessions and resumes Claude but loses in-flight work, and update the three tests pinning the old text
role: executor
model: sonnet
tdd: required
requirements: [R15]
acceptance:
  - cmd: make test < /dev/null
    exit_code: 0
max_retries: 3
files_touched: [lib/linux_ubuntu.sh, tests/setup_env/linux_ubuntu.bats]
depends_on: []
```

New text: `rex: the running Rex server is an old build (dpkg replaced its binary and a user service keeps running the old one until restarted); run: systemctl --user restart rex.service when every Claude is idle. The restart keeps Rex's sessions and resumes Claude, but in-flight work in each Claude is lost, so dotfiles never does it for you`. The tests at `tests/setup_env/linux_ubuntu.bats:7630`, `:7669`, `:7689` match `ends open Rex sessions`. RED: change those three assertions to `in-flight work in each Claude is lost` and add an assertion for `systemctl --user restart rex.service` at each, confirm they fail, then change the text.

---

### Task 9: Docs

```yaml-task
id: 9
description: Docs-only - ADR-0059 amendment for the Rex backend and the superpowers README rows (no behaviour change, so TDD does not apply)
role: executor
model: haiku
tdd: not-applicable
acceptance:
  - cmd: 'grep -qE "Amendment .*2026-12-22" docs/adr/0059-repo-sessions-on-linux-hosts-and-pinned-lan-routing.md'
    exit_code: 0
  - cmd: make lint < /dev/null
    exit_code: 0
max_retries: 2
files_touched: [docs/adr/0059-repo-sessions-on-linux-hosts-and-pinned-lan-routing.md]
depends_on: [7]
```

Append `## Amendment (2026-12-22)` to ADR-0059: `repo-session` gains a per-host Rex backend (`REPO_SESSION_BACKEND`, both hosts `tmux` in PR1), a live-Claude check on both backends, `--boot` for the unit; the tmux half is retired in PR2 by a new ADR (spec R13). The orchestrator adds the plan's row to `docs/superpowers/README.md` when committing the plan.

---

## Orchestrator steps

1. Before Task 1: worktree `dotfiles-wt-rexbe` on branch `feat/rex-session-backend` from `origin/master`.
2. Before Phase 3: message the ai-config session (ListAgents, SendMessage) with (a) the new seams for `docs/knowledge/dotfiles-test-seams.md`: `_PROC_ROOT`, `_FLOCK_BIN`, `_REPO_SESSION_LOCK`, `REPO_SESSION_LIVE_WAIT`, `MOCK_REX_*`, `_REX_CONFIG_HOST`, `_REX_APP_PGREP`, `_REX_APP_PLIST`, `_DEFAULTS_BIN`; (b) R12 (`rex-session-start.sh` forwards only `session_id`, no `timeout`), which is ai-config's work and not this plan's.
3. Session verification (below) before `finishing-a-development-branch`.

## Session verification

- `make test < /dev/null` green; CI coverage ≥ 91%.
- On claude, from the branch worktree, with real binaries and no change to the live service: `XDG_CONFIG_HOME=$(mktemp -d)` holding links to `config/rex/init.lua` and `clients.lua`, then `rex --autostart=false config check` exits 0 and lists `--remote-control kept` and `--name kept, takes 1 value`; with `clients.lua` removed it still exits 0.
- On claude: `REPO_SESSIONS_FILE=<copy with [claude]=rex> _REPO_SESSION_HOST=claude bin/repo-session --detached --all` creates nothing (all 7 repos live under tmux today) and exits 0; `bin/repo-session --detached --all --boot` with the shipped map behaves as today.
- `./setup_env.sh -t doctor` on claude shows no new FAIL (tmux host).
- V9 after merge: reception and laptop, Rex.app quit, `./setup_env.sh -t setup_user`, then Rex.app shows left vertical tabs and green-on-black; a second run plans nothing.
- V3–V6 run at the cutover, outside this PR.

## Non-goal check

Reviewer: one fresh Opus subagent, 2026-12-22, over this plan and the spec's effective N1–N6.

| non-goal | verdict | reviewer note | resolution |
| -------- | ------- | ------------- | ---------- |
| N1 | CLEAR | only transport is `endpoint = "ssh://..."` in `clients.lua`; no listener added | none needed |
| N2 | CLEAR | live check precedes every create on both backends; the tmux attach path starts no second Claude | none needed |
| N3 | CLEAR | Task 4 edits only `tests/scripts/warp_launch_configs.bats`; the Warp yaml files are untouched | none needed |
| N4 | CLEAR | no `rex skill setup` anywhere | none needed |
| N5 | CLEAR | Task 9's ADR-0059 amendment covers the session backend, not `.ssh/config` or the Cloudflare route | none needed |
| N6 | CLEAR | the `repo-sessions` action uses `rex.server(label).call("session.create", ...)` running `sh -c` repo-session; the `ssh studio` commands are plan-time data capture only | none needed |
