# Pinned elan install Implementation Plan

> **Status: DONE** — merged as dotfiles#517 (2026-12-04).

spec: docs/superpowers/specs/2026-12-03-elan-pinned-install-design.md

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Install elan 4.4.0, pinned and sha256-verified, on every `HAS_DEVTOOLS` host (Linux x86_64, macOS arm64), with `~/.elan/bin` on `PATH`.

**Architecture:** `install_elan_pinned` (`lib/helpers.sh`) stages `elan-init` into a per-call `mktemp -d` through the existing `_install_pinned_release_binary` (`lib/linux_ubuntu.sh:2403`, digest checked before extraction), runs it with `-y --no-modify-path --default-toolchain none`, and re-reads `~/.elan/bin/elan --version`. Callers are `run_setup_or_developer` and a new `elan` section in `run_update`, both mirroring the pinned uv.

**Tech Stack:** bash, bats, GNU make.

## Global Constraints

- `ELAN_VER="4.4.0"`; pins only `Linux/x86_64` (`0e8250aa2be86c7af929ade68db617af9edc8b9ccf6eaf5ece228250d0d032e2`) and `Darwin/arm64` (`27af24edeace839730e8c9119783f12d5f694327d4771605021ca09db1ab0a87`).
- Every `elan-init` call carries `--no-modify-path` (N1). Nothing runs `elan self update`, `elan toolchain install`, `elan default`, `lake` or `lean` (N2).
- Seams (`_ELAN_PINNED_URL`, `_ELAN_PINNED_SHA256`, `_ELAN_PINNED_INSTALLER`) are honoured only when `BATS_TEST_TMPDIR` is non-empty.
- No `trap ... EXIT` in `lib/` (`scripts/check-lib-exit-traps.sh`); clean up with explicit `rm -rf` before each return.
- Shell standards: `[[ ]]`, `${VAR}`, `printf`, `|| return 1` in functions, `local` everything.
- Tests run under the suite's fake `HOME`; never touch the real `~/.elan`, `~/.local/share` or network.
- `make test` takes about 5 minutes on `claude`, under the 600 s Bash cap; run it in the foreground with `timeout: 600000` and `</dev/null`.

## Verification (session level)

- `make test </dev/null` exits 0 after Task 5, with the new `pinned_elan.bats` cases among the `ok` lines.
- Edge cases exercised by tests: no pin (Linux aarch64, Darwin x86_64), installed-current skip, near-miss versions `4.4.01`/`4.3.0`, digest mismatch, `elan-init` non-zero, `elan-init` 0 with no `elan`, a planted staged copy never executed, staging dir removed, seams ignored outside bats.
- After merge (spec V1/V3): `./setup_env.sh -t update` on `claude` leaves `~/.elan/bin/elan --version` = `elan 4.4.0 …` and `git -C ~/git-repos/personal/dotfiles status --porcelain` empty.

---

### Task 1: elan pins and installer

```yaml-task
id: 1
description: Add ELAN_* pins, _elan_pinned_asset and install_elan_pinned with their bats tests
role: executor
model: sonnet
tdd: required
requirements: [R1, R2, R3, R4, R5, R6, R7, R8, R9, R15]
acceptance:
  - cmd: bats tests/setup_env/pinned_elan.bats
    exit_code: 0
  - cmd: make test </dev/null
    exit_code: 0
max_retries: 3
files_touched: [lib/constants.sh, lib/helpers.sh, tests/setup_env/pinned_elan.bats, tests/bats-files.txt]
depends_on: []
```

**Files:** `lib/constants.sh` (block after the `UV_SHA256_FOR_VER` line, 155, same `# read by` comment style), `lib/helpers.sh` (`_elan_pinned_asset` beside `_uv_pinned_asset` at 2674; `install_elan_pinned` after `_install_uv_pinned_for` at 596), new `tests/setup_env/pinned_elan.bats` (add to `tests/bats-files.txt`: `git ls-files '*.bats' | LC_ALL=C sort`, after `git add`).

**Behaviour:** exactly spec Design 2 steps 1–5 and R1–R9, R15. Version pattern `^elan ${ELAN_VER//./\\.}( |$)`; staged-binary pattern `^elan-init ${ELAN_VER//./\\.}( |$)`. URL `https://github.com/leanprover/elan/releases/download/v${ELAN_VER}/elan-<stem>.tar.gz`. Stage dir: `mktemp -d "${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}/elan-init.XXXXXXXX"`, passed as `_install_pinned_release_binary`'s 7th argument; `rm -rf` it before every later return. Run `"${_stage}/elan-init" -y --no-modify-path --default-toolchain none </dev/null`. Messages verbatim from R3, R4, R8.

**Test harness:** copy `_install_fixture_setup` from `tests/setup_env/pinned_uv.bats:181-210` (logging curl shim on `PATH`, real `sha256sum`/`tar`, `_RELEASE_TMP_ROOT` under `BATS_TEST_TMPDIR`), payload = one `elan-init` stub: `--version` prints `elan-init 4.4.0 (stub)`; otherwise writes `$*` to `${BATS_TEST_TMPDIR}/elan-init.argv`, copies stdin to `${BATS_TEST_TMPDIR}/elan-init.stdin`, then (unless `${BATS_TEST_TMPDIR}/elan-init.mode` says `fail` → exit 3, or `nobin` → exit 0 writing nothing) writes `${HOME}/.elan/bin/elan` printing `elan 4.4.0 (stub)`. Digest into `_ELAN_PINNED_SHA256`.

**Tests (one `@test` each):** asset Linux x86_64 / Darwin arm64 / every other pair rc 1 empty (R2); Linux aarch64 and Darwin x86_64 warn, no curl (R3); installed `elan 4.4.0` skips with no curl and no argv file, while `elan 4.4.01` and `elan 4.3.0` each install (R4); fresh install: `elan --version` = `elan 4.4.0 (stub)`, argv file = `-y --no-modify-path --default-toolchain none`, curl log names `elan-x86_64-unknown-linux-gnu.tar.gz` (R5, R7); called with `<<< "not-empty"`, stdin file is empty (R7); wrong `_ELAN_PINNED_SHA256` → rc 1, no argv file, no `elan-init.*` under `_RELEASE_TMP_ROOT` (R6); mode `fail` → rc 1 + `elan-init failed`; mode `nobin` → rc 1 + R8 message (R8); with `BATS_TEST_TMPDIR=` inside `run bash -c`, a bad `_ELAN_PINNED_SHA256` is ignored and the curl URL is the release URL (R9; mirror `pinned_uv.bats:376`); planted executable `${HOME}/.local/share/dotfiles/pinned/elan-4.4.0/elan-init` reporting `elan-init 4.4.0` that touches a marker → curl called, marker absent; no `elan-init.*` dir left after success and after mode `fail` (R15).

**Mutation control (report it):** replace the per-call `mktemp -d` with the fixed `${HOME}/.local/share/dotfiles/pinned/elan-${ELAN_VER}` dir and confirm the R15 planted-copy test goes `not ok`; restore.

**Interfaces — Produces:** `install_elan_pinned` (no args; rc 0 ok/skip, 1 failure), `_elan_pinned_asset <os> <machine>` (stdout `<stem> <sha>`, rc 1 unpinned).

### Task 2: setup and update callers

```yaml-task
id: 2
description: Call install_elan_pinned from run_setup_or_developer and a new run_update elan section with a default installer stub
role: executor
model: sonnet
tdd: required
requirements: [R10, R11, R12]
acceptance:
  - cmd: bats tests/setup_env/pinned_elan.bats tests/setup_env/update_summary.bats tests/setup_env/cargo_tools_update.bats
    exit_code: 0
  - cmd: make test </dev/null
    exit_code: 0
max_retries: 3
files_touched: [lib/workflows.sh, lib/update_summary.sh, tests/helpers/common.bash, tests/stubs/elan-pinned-install-stub, tests/setup_env/pinned_elan.bats, tests/setup_env/update_summary.bats]
depends_on: [1]
```

**Changes:**

- `lib/workflows.sh` `run_setup_or_developer`: directly after `install_cargo_tools || log_warn …` (line 640): `if [[ -n ${HAS_DEVTOOLS:-} ]]; then install_elan_pinned || log_warn "elan install failed; skipping"; fi`.
- `lib/workflows.sh` `run_update`: an `elan` section directly after the `pinned-uv` block (ends ~1552), copying its shape: full runs only; skip reasons `HAS_DEVTOOLS not set`, `no pinned elan for ${_os} ${_UNAME_M}` (via `_elan_pinned_asset`), `flag not set`; seam `_ELAN_PINNED_INSTALLER` (bats-only); `tee "${_DOTFILES_RUN_TMPDIR}/err_elan"`; `_update_record_end "elan" "${PIPESTATUS[0]}"`.
- `lib/update_summary.sh:7`: `elan` directly after `pinned-uv`.
- `tests/stubs/elan-pinned-install-stub`: copy of `tests/stubs/uv-pinned-install-stub` with `elan-pinned-install`, `MOCK_ELAN_PINNED_INSTALL_STDERR`, `MOCK_ELAN_PINNED_INSTALL_EXIT`.
- `tests/helpers/common.bash` `load_mocks` (beside line 71): `export _ELAN_PINNED_INSTALLER="${REPO_ROOT}/tests/stubs/elan-pinned-install-stub"` with a comment like uv's (a full `run_update` on a dev box would otherwise download elan).
- `tests/setup_env/update_summary.bats:1134`: the pinned order string becomes `rust cargo-tools pinned-uv elan oh-my-zsh`.

**Tests (in `pinned_elan.bats`, using `load_mocks` and the `_pinned_uv_full_run` pattern from `tests/setup_env/workflows.bats:4750-4800`):** `run_update` elan SKIP `HAS_DEVTOOLS not set` with 0 stub calls; SKIP `no pinned elan for Linux aarch64`; OK with 1 stub call; FAIL with `MOCK_ELAN_PINNED_INSTALL_EXIT=1`, `run_update` rc 1 and the stderr marker in `err_elan`; a narrowed run (`UPDATE_BREW=1` only) records SKIP `flag not set`. `run_setup_or_developer` (stub `install_macos_packages`, `install_cargo_tools`; redefine `install_elan_pinned` to touch a marker): called with `HAS_DEVTOOLS=1`, not called with it unset, and a returning-1 `install_elan_pinned` leaves rc 0 with `elan install failed; skipping` in output.

### Task 3: PATH entry

```yaml-task
id: 3
description: Append ~/.elan/bin to path in 6_path.zsh when it exists, with present and absent tests
role: executor
model: sonnet
tdd: required
requirements: [R13]
acceptance:
  - cmd: bats tests/zshrc.d/unit.bats
    exit_code: 0
  - cmd: make test </dev/null
    exit_code: 0
max_retries: 3
files_touched: [.config/.zshrc.d/6_path.zsh, tests/zshrc.d/unit.bats]
depends_on: []
```

Add after the `~/.cargo/bin` block (`6_path.zsh:133-135`): `if [[ -d ${HOME}/.elan/bin ]]; then` / `  path+=("${HOME}/.elan/bin")` / `fi`. Tests: copy the shape of the existing `~/.cargo/bin` tests in `tests/zshrc.d/unit.bats` (grep `cargo/bin`): with `${HOME}/.elan/bin` created, `$PATH` ends with an entry equal to it; without it, no `PATH` entry contains `.elan`. Prove the present test can fail: comment out the new block, confirm `not ok`, restore. After the change run `zsh -n .config/.zshrc.d/6_path.zsh`.

### Task 4: pin refresh arm

```yaml-task
id: 4
description: Teach scripts/refresh-sha256-pins.sh the elan tool with its two release assets
role: executor
model: sonnet
tdd: required
requirements: [R14]
acceptance:
  - cmd: bats tests/scripts/refresh_sha256_pins.bats
    exit_code: 0
  - cmd: make test </dev/null
    exit_code: 0
max_retries: 3
files_touched: [scripts/refresh-sha256-pins.sh, tests/scripts/refresh_sha256_pins.bats]
depends_on: [1]
```

Mirror every `uv` site in `scripts/refresh-sha256-pins.sh`: header comment line 2 (`… gitleaks, uv and elan …`), the usage line (27), the asset list (51-53: `linux-amd64|ELAN_SHA256_LINUX_AMD64|https://github.com/leanprover/elan/releases/download/v%s/elan-x86_64-unknown-linux-gnu.tar.gz` and `darwin-arm64|ELAN_SHA256_DARWIN_ARM64|…/elan-aarch64-apple-darwin.tar.gz`, note the `v` tag prefix elan uses and uv does not), the tool `case` (258) and the all-tools loop (298). Tests: copy each `uv:` test in `tests/scripts/refresh_sha256_pins.bats` (552, 566, 593, 605, 617) for `elan`, asserting `ELAN_SHA256_LINUX_AMD64`, `ELAN_SHA256_DARWIN_ARM64`, `ELAN_SHA256_FOR_VER` and the `v4.4.0` tag in the requested release path.

### Task 5: docs

```yaml-task
id: 5
description: Docs-only CLAUDE.md pin line and plan index row (tdd not-applicable, no behaviour change)
role: executor
model: sonnet
tdd: not-applicable
requirements: [R14]
acceptance:
  - cmd: '[ "$(wc -c < CLAUDE.md)" -le 85000 ]'
    exit_code: 0
  - cmd: grep -qF '(kind, yq, shellcheck, gitleaks, uv, elan; ADR-0046) are `<TOOL>_SHA256_[LINUX_]AMD64`/`_[DARWIN_]ARM64`' CLAUDE.md
    exit_code: 0
  - cmd: grep -qF 'plans/2026-12-04-elan-pinned-install.md' docs/superpowers/README.md
    exit_code: 0
  - cmd: make lint </dev/null
    exit_code: 0
max_retries: 2
files_touched: [CLAUDE.md, docs/superpowers/README.md]
depends_on: [4]
```

`CLAUDE.md:422`: replace `(kind, yq, shellcheck, gitleaks; ADR-0046) are \`<TOOL>_SHA256_AMD64\`/\`*ARM64\``with`(kind, yq, shellcheck, gitleaks, uv, elan; ADR-0046) are \`<TOOL>*SHA256*[LINUX*]AMD64\`/\`_[DARWIN_]ARM64\``. Byte budget: 84973 now, +26, 84999 after; nothing else in `CLAUDE.md`changes (no seam line: amendment V4). Add a row at the top of`docs/superpowers/README.md`'s All Plans table: `| 2026-12-04 | [Pinned elan install](plans/2026-12-04-elan-pinned-install.md) | [Install a pinned elan on the development machines](specs/2026-12-03-elan-pinned-install-design.md) | In progress. |`. The orchestrator runs `make test` once after this task (the suite reads neither file).

## Orchestrator steps (not dispatched)

- Before Phase 3: message the ai-config session with the V4 paragraph for `docs/knowledge/dotfiles-test-seams.md` § `pinned uv seam` (elan's three bats-only seams and its per-call staging directory), and confirm it is on ai-config's default branch before `branch-code-review`.
- After merge: mark the README row Done, run V1 on `claude`, then message the `math` session (`uds:/run/user/1000/cc-socks/1647867.sock`) that elan has landed and a restarted session will see `lake`.

## Non-goal check

Reviewer (fresh subagent, `nongoal-check.md`) on 2026-12-04: N1 CLEAR, N2 CLEAR, N3 CLEAR, N4 CLEAR, N5 CLEAR. Borderlines it judged clear: Task 3 edits `6_path.zsh`, not a startup file N1 names; V1's `elan --version` is not a command N2 lists; the refresh arm fetches only the two pinned assets (N4); the `elan` update section is in `run_update`, not doctor or check-versions (N5). No resolution needed.
