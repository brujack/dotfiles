# gitleaks Fleet Install Implementation Plan

spec: docs/superpowers/specs/2026-12-16-gitleaks-fleet-install-design.md

> **Status: DONE** — merged as dotfiles#554 (79ad14e9), 2026-12-17.

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install pinned, sha256-verified gitleaks 8.30.1 per version under `~/.local/share/dotfiles/pinned/gitleaks-<VER>/` on every platform the hook sweep covers, before the sweep, with darwin pins and a four-slot pin refresh.

**Architecture:** Two darwin pins and darwin arch tokens in the existing `_release_asset_url`/`_release_asset_sha` helpers; `_resolve_pins` loops over every slot; a shared `install_gitleaks` in `lib/helpers.sh` calls `_install_pinned_release_binary` with a per-version directory; `run_setup_user` and a new `gitleaks` update section call it before `install_git_hooks_all_repos`.

**Tech Stack:** bash, bats, shellcheck.

## Global Constraints

- gitleaks version `8.30.1`; darwin pins `GITLEAKS_SHA256_DARWIN_AMD64="dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709"`, `GITLEAKS_SHA256_DARWIN_ARM64="b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5"`.
- Install directory `${HOME}/.local/share/dotfiles/pinned/gitleaks-${GITLEAKS_VER}`; never delete any `gitleaks-*` directory; never write gitleaks to `/usr/local/bin` or any default-`PATH` directory.
- No `HAS_*` gate on `install_gitleaks`.
- Bats-only seams (`_GITLEAKS_URL`, `_GITLEAKS_SHA256`, `_GITLEAKS_CONSTANTS_FILE`) are honoured only when `BATS_TEST_TMPDIR` is non-empty.
- No change to `.github/workflows/ci.yml`, `install_git_hooks_all_repos`, any Brewfile, or the kind/yq/shellcheck/uv/elan pins.
- `CLAUDE.md` is at 84992/85000 bytes: no task edits it.
- Never mock `sha256sum`. Never run `scripts/refresh-sha256-pins.sh` against the network in a test.
- `make test` exceeds the 600 s Bash cap, so task gates are the touched bats files plus `make lint`; the orchestrator runs `make test` once after Task 4 (see Orchestrator steps).

## Verification Planning

- Session-level command: `make test` (expect exit 0, `not ok` count 0) and `make lint` (exit 0) on the branch after Task 4; then CI green on the PR.
- Observable change: on `claude` after merge, `./setup_env.sh -t setup_user` prints `gitleaks 8.30.1 installed` and `~/.local/share/dotfiles/pinned/gitleaks-8.30.1/gitleaks version` prints `8.30.1` (spec V1); a second run prints `gitleaks 8.30.1 already installed`.
- Edge cases exercised by tests: all four platform tokens; unknown OS and machine; `_FOR_VER` mismatch; stale on-disk `GITLEAKS_VER` (rc 2, WARN row); install failure (rc 1, FAIL row, sweep still runs); a darwin-only digest change in the refresh, with and without `--accept-changed`; seams ignored outside bats.

---

### Task 1: darwin gitleaks pins and arch tokens

```yaml-task
id: 1
description: Add the two darwin gitleaks pins and darwin-amd64/darwin-arm64 tokens (gitleaks only) to _release_asset_url and _release_asset_sha
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R4]
acceptance:
  - cmd: bats --jobs 4 tests/setup_env/release_asset_pins.bats < /dev/null
    exit_code: 0
  - cmd: bats --jobs 4 tests/setup_env/fetched_binary.bats < /dev/null
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/constants.sh, lib/linux_ubuntu.sh, tests/setup_env/release_asset_pins.bats]
depends_on: []
```

**Files:** `lib/constants.sh` (add the two `GITLEAKS_SHA256_DARWIN_*` lines from Global Constraints beside the existing gitleaks pins; extend the comment above to say the four pins cover every machine dotfiles installs gitleaks on and CI uses the linux amd64 pin). `lib/linux_ubuntu.sh` `_release_asset_url`/`_release_asset_sha`: accept `darwin-amd64`/`darwin-arm64` only for `gitleaks`; URL `https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VER}/gitleaks_${GITLEAKS_VER}_darwin_x64.tar.gz` (`darwin_arm64` for arm64); sha lines `GITLEAKS_SHA256_DARWIN_AMD64 <value>` / `GITLEAKS_SHA256_DARWIN_ARM64 <value>`; kind/yq/shellcheck with a darwin token return 3, print nothing. Update the usage comments.

**Tests (RED first)** in `tests/setup_env/release_asset_pins.bats`:

- `_release_asset_url gitleaks darwin-amd64` and `darwin-arm64` print the exact URLs, rc 0.
- `_release_asset_sha gitleaks darwin-amd64`/`darwin-arm64` print the variable name and value, rc 0.
- `kind`, `yq`, `shellcheck` with `darwin-arm64` and `darwin-amd64`: rc 3, empty output (both helpers).
- Existing count test (line ~120, "six ... pins"): change to count eight `(KIND|YQ|GITLEAKS)_SHA256_(AMD64|ARM64|DARWIN_AMD64|DARWIN_ARM64)` lines (six linux + two darwin) and rename; existing "each of the eight" loop (line ~135) adds the two darwin names and becomes "ten".

**Interfaces:**

- Produces: tokens `amd64`, `arm64`, `darwin-amd64`, `darwin-arm64` for `_release_asset_url gitleaks <token>` and `_release_asset_sha gitleaks <token>` (prints `<VAR> <value>`).

### Task 2: refresh every pin slot

```yaml-task
id: 2
description: _pin_slots gitleaks emits four slots and _resolve_pins compares and records every slot, not only indexes 0 and 1
role: executor
model: sonnet
tdd: required
requirements: [R5, R6]
acceptance:
  - cmd: bats --jobs 4 tests/scripts/refresh_sha256_pins.bats < /dev/null
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [scripts/refresh-sha256-pins.sh, tests/scripts/refresh_sha256_pins.bats]
depends_on: [1]
```

**Files:** `scripts/refresh-sha256-pins.sh`: `_pin_slots` loops `amd64 arm64 darwin-amd64 darwin-arm64` for gitleaks, `amd64 arm64` for kind/yq/shellcheck (uv/elan unchanged); both `for _i in 0 1` loops in `_resolve_pins` become `for _i in "${!_arches[@]}"`. Update the comment above `_pin_slots`.

**Tests (RED first)** in `tests/scripts/refresh_sha256_pins.bats`, using its existing `_release_json` helper and http listener:

- Every gitleaks fixture constants file gains the two `GITLEAKS_SHA256_DARWIN_*` lines, and every gitleaks `_release_json` call gains `gitleaks_<V>_darwin_x64.tar.gz`/`_darwin_arm64.tar.gz` assets (else `_validate_tool` fails "line missing").
- `_pin_slots gitleaks` prints exactly four lines with labels and variables in R5 order; `_pin_slots kind` prints two.
- Only `darwin_arm64` digest differs, `GITLEAKS_SHA256_FOR_VER` equal to `GITLEAKS_VER`, `--accept-changed`: rc 0, `GITLEAKS_SHA256_DARWIN_ARM64` rewritten, other three pins byte-identical.
- Same with only `darwin_x64` differing: `GITLEAKS_SHA256_DARWIN_AMD64` rewritten.
- Only `darwin_arm64` differs, no `--accept-changed`: non-zero rc, output contains `asset changed at unchanged version`, constants file byte-identical (`cmp`).
- `_pin_slots uv` and `_pin_slots elan` each still print exactly two lines (they bypass the arch loop), and the file's existing uv and elan refresh tests pass unmodified.
- Mutation control in the report: revert one loop to `for _i in 0 1` and name the test that goes red.

**Interfaces:** Consumes Task 1's darwin tokens via `_release_asset_url`/`_release_asset_sha`.

### Task 3: install_gitleaks

```yaml-task
id: 3
description: Add install_gitleaks to lib/helpers.sh (platform mapping, _FOR_VER guard, per-version install) with a new pinned_gitleaks.bats
role: executor
model: sonnet
tdd: required
requirements: [R7, R8, R9, R10, R16]
acceptance:
  - cmd: bats --jobs 4 tests/setup_env/pinned_gitleaks.bats < /dev/null
    exit_code: 0
  - cmd: make check-bats-manifest
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/helpers.sh, tests/setup_env/pinned_gitleaks.bats, tests/bats-files.txt]
depends_on: [1]
```

**Files:** `lib/helpers.sh`, after `install_elan_pinned`: `install_gitleaks` per spec Design 4 steps 1, 2, 3 and 5 and R7-R10, R16 (step 4 is Task 4). Platform from `${_OVERRIDE_PLATFORM:-$(uname -s)}` and `_UNAME_M`. Warnings, exact text:

- `gitleaks: no pinned release for <os>/<machine>; not installed` (return 1, no download)
- `gitleaks: sha256 pins are for <FOR_VER>, not GITLEAKS_VER <VER>; run scripts/refresh-sha256-pins.sh gitleaks` (return 1, no download)

Pin = second field of `_release_asset_sha`. Return: installer non-zero gives 1, else 0. Add the new file to `tests/bats-files.txt` (`git ls-files '*.bats' | LC_ALL=C sort` after `git add`).

**Tests (RED first)** in new `tests/setup_env/pinned_gitleaks.bats` (copy `pinned_uv.bats`'s setup and its test-local `curl` shim that copies the fixture tarball to `-o`; never `tests/mocks/curl`, whose `MOCK_CURL_STDOUT` cannot hold NUL bytes):

- Four platforms: stubbed `_install_pinned_release_binary` records argv; assert URL, pin (64 hex, no variable name), regex `^gitleaks version 8\.30\.1$`, directory.
- Unknown OS, unknown machine, `_FOR_VER` mismatch: rc 1, warning, stub not called.
- Stub returns 1: rc 1.
- `BATS_TEST_TMPDIR` unset in a child `bash -c`: `_GITLEAKS_URL` and `_GITLEAKS_SHA256` ignored (URL is the release URL).
- End-to-end with the real installer and shim: binary at `${HOME}/.local/share/dotfiles/pinned/gitleaks-<VER>/gitleaks`, mode 0755; second run prints `gitleaks <VER> already installed`, no new curl log line; pre-existing `gitleaks-0.0.1/gitleaks` still present.
- No `HAS_*` read: `grep` the function body for `HAS_` returns nothing.

**Interfaces:** Produces `install_gitleaks` (no args; rc 0/1).

### Task 4: stale-checkout check

```yaml-task
id: 4
description: install_gitleaks warns and returns 2 when lib/constants.sh on disk pins a different GITLEAKS_VER than the run loaded
role: executor
model: sonnet
tdd: required
requirements: [R16, R17]
acceptance:
  - cmd: bats --jobs 4 tests/setup_env/pinned_gitleaks.bats < /dev/null
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/helpers.sh, tests/setup_env/pinned_gitleaks.bats]
depends_on: [3]
```

**Files:** `lib/helpers.sh` `install_gitleaks`, before the installer call: on-disk version = text between the quotes of the first `^GITLEAKS_VER="[^"]*"$` line of `${DOTFILES_REPO_ROOT}/lib/constants.sh` (`_GITLEAKS_CONSTANTS_FILE` replaces the path only under bats; `DOTFILES_REPO_ROOT` is readonly). When it differs from the loaded `GITLEAKS_VER`, warn `gitleaks: lib/constants.sh now pins <disk>, but this run loaded <loaded>; re-run setup to install <disk>` and continue with the loaded version. Return: installer non-zero gives 1; installer 0 gives 2 if the check fired, else 0. Unreadable file or no matching line: no warning. One-line comment: constants are sourced before setup/update pulls dotfiles.

**Tests (RED first)** in `tests/setup_env/pinned_gitleaks.bats`:

- Stale fixture constants + stub 0: warning, rc 2, stub got the loaded version. Stale + stub 1: rc 1.
- Fixture holding the real line copied verbatim (`grep '^GITLEAKS_VER=' "${REPO_ROOT}/lib/constants.sh"`): no warning, rc 0. Fixture without the line, and a missing file: no warning, rc 0.
- `BATS_TEST_TMPDIR` unset in a child `bash -c`: `_GITLEAKS_CONSTANTS_FILE` ignored.

**Interfaces:** Changes `install_gitleaks` to rc 0/1/2.

### Task 5: wiring, section order, messages

```yaml-task
id: 5
description: Call install_gitleaks before the hook sweep in run_setup_user and in a new gitleaks update section, add it to _UPDATE_SECTION_ORDER, and update the check-versions comment and gitleaks bump message
role: executor
model: sonnet
tdd: required
requirements: [R11, R12, R13, R14, R15]
acceptance:
  - cmd: bats --jobs 4 tests/setup_env/workflows.bats < /dev/null
    exit_code: 0
  - cmd: bats --jobs 4 tests/setup_env/update_summary.bats < /dev/null
    exit_code: 0
  - cmd: '! git grep -n "nothing installs gitleaks" -- lib/'
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/workflows.sh, lib/update_summary.sh, tests/setup_env/workflows.bats, tests/setup_env/update_summary.bats]
depends_on: [4]
```

**Files:** `lib/workflows.sh`:

- `run_setup_user`: `install_gitleaks || _gitleaks_rc=$?` on the line before `install_git_hooks_all_repos`; rc 1 logs `gitleaks install failed — pushes in repos whose pre-push hook scans for secrets will block until it succeeds; re-run ./setup_env.sh -t setup_user or a full ./setup_env.sh -t update (not --brew-only or --claude-only)`; rc 2 logs nothing more.
- `run_update`, `_run_all` block, between `legacy-rsync` and `git-hooks`: the `gitleaks` section shaped like `git-hooks` (`install_gitleaks 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_gitleaks"`, `PIPESTATUS[0]`, `_update_record_end "gitleaks" "$(( rc == 2 ? 0 : rc ))"`; rc 2 calls `_update_warn "gitleaks" "dotfiles checkout was behind master; re-run update to install the newly pinned version"` and `_update_write_detail_from_err "gitleaks" "warning output"`).
- `run_check_versions` gitleaks comment: `By the pin: setup_user and update install GITLEAKS_VER per version under ~/.local/share/dotfiles/pinned, and CI downloads and verifies it.`
- `_update_release_pin` gitleaks message: spec R15's text exactly.

`lib/update_summary.sh`: `gitleaks` between `legacy-rsync` and `git-hooks` in `_UPDATE_SECTION_ORDER`.

**Tests (RED first):**

- `workflows.bats` (near line 696): call order gitleaks before sweep (shared order log); rc 1 warns and sweep runs; rc 2 no install-failed warning and sweep runs; existing message test at line ~1925 updated to R15's text.
- `update_summary.bats` (near line 1119): order test `legacy-rsync gitleaks git-hooks`; full `run_update` with `install_gitleaks` stubbed: rc 1 gives FAIL row for gitleaks and git-hooks still runs; rc 2 gives WARN row and run rc 0; rc 0 gives OK row. Reuse the file's existing run_update stubbing.

**Interfaces:** Consumes `install_gitleaks` (rc 0/1/2) from Tasks 3-4.

### Task 6: stub install_gitleaks in full-update tests (re-plan)

```yaml-task
id: 6
description: Stub install_gitleaks in the four test files whose full run_update tests now reach the real installer and fail on the mocked empty download
role: executor
model: sonnet
tdd: required
requirements: [R12]
acceptance:
  - cmd: bats --jobs 8 tests/setup_env/unit.bats tests/setup_env/update_claude.bats tests/setup_env/update_noop_skip.bats tests/setup_env/update_plugin_node.bats < /dev/null
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [tests/setup_env/unit.bats, tests/setup_env/update_claude.bats, tests/setup_env/update_noop_skip.bats, tests/setup_env/update_plugin_node.bats]
depends_on: [5]
```

Added by re-plan after Task 5 (writing-plans self-review item 11: Task 5 changed what a full `run_update` does and did not own the tests that pin it). The full suite at `c1bc948f` failed 10 of 5293, all here: `unit.bats` "run_update with no flags calls brew and gem subsystems"; `update_claude.bats` "run_update pulls ai-config before reading claude plugin state"; `update_noop_skip.bats` 7 aws/rust cases; `update_plugin_node.bats` "plugin-node: a full update with no flags repairs a stale pin". Each fails with `[FAIL] gitleaks exit 1`.

**Files:** in each file's `setup()`, after `load_setup_env`, define `install_gitleaks() { return 0; }` (a stub defined before `load_setup_env` is overwritten by the real library). RED evidence is the 10 current failures; GREEN is all four files passing. No production change.

**Interfaces:** none.

---

## Orchestrator steps

- [ ] Create worktree `../dotfiles-glinstall` on branch `feat/gitleaks-fleet-install` from `origin/master`; dispatch Tasks 1-5 in order, sequentially.
- [ ] After Task 5: `make test < /dev/null` in the worktree as a background run; read the log for `not ok` count 0 and exit 0.
- [ ] README: in the `check-versions` row, note that gitleaks' four pins (linux and darwin) refresh together; one short paragraph in the pinned-tools section naming `~/.local/share/dotfiles/pinned/gitleaks-<VER>/gitleaks` and the bounded-rollout bump rule. Commit with the code.
- [ ] Message the ai-config session to add the three gitleaks seams to `ai-config/docs/knowledge/dotfiles-test-seams.md` (CLAUDE.md: seam descriptions live there); do not edit ai-config from this session.
- [ ] Phase 3 via `finishing-a-development-branch`.
- [ ] After merge: run `./setup_env.sh -t setup_user` on `claude` (V1), ask the operator to run it on the 7950X and the Studio (V1, V2), run V3 in a scratch copy, tell the ai-config session the PR number.

## Non-goal check

Reviewer verdicts (fresh reviewer, 2026-12-16): N1 CLEAR, N2 CLEAR, N3 CLEAR, N4 CLEAR, N5 UNCLEAR.

- **N5 UNCLEAR.** Quote: "both `for _i in 0 1` loops in `_resolve_pins` become `for _i in "${!_arches[@]}"`". Concern: the loop serves every tool, so uv or elan with more than two slots would be refreshed differently.
  Resolution (plan revision): `_pin_slots` prints exactly two hand-written lines for uv and for elan (`scripts/refresh-sha256-pins.sh:51-60`), so the new loop runs the same two iterations for them. Task 2's tests gained, before: (none); after: "`_pin_slots uv` and `_pin_slots elan` each still print exactly two lines (they bypass the arch loop), and the file's existing uv and elan refresh tests pass unmodified."
