# Install a pinned elan on the development machines


- **Approved:** 2026-12-04, operator: "Yes" (spec, suggested dispositions, and the Studio run for F1.3)
## Problem

The operator created `brujack/math-proofs` (Lean 4 + Mathlib proofs, sibling of `math`). Its
pre-push hook runs `make test`, which runs `lake build --wfail` and fails closed when `lake` is
missing. `claude` has no elan, so the repo's first push is blocked. The `math` session asked
dotfiles to install elan, pinned and checksum-verified at the version math-proofs CI uses
(elan 4.4.0), on the development machines: `claude`, the 7950X (`workstation`) and the Mac
Studio. The operator chose Linux and macOS in one change (2026-12-03).

The gate is `HAS_DEVTOOLS`, as for the pinned uv, so the install reaches every host whose profile
carries `devtools`: `laptop`, `studio`, `reception`, `ratna` (macOS arm64), `workstation`,
`claude` (Linux x86_64) and `cruncher` (WSL2, Linux x86_64) — seven hosts, not three. That is
deliberate: elan with `--default-toolchain none` is one ~5 MB download and a set of proxies, no
Lean toolchain is fetched until a project asks for one, and a narrower capability would still
include the two work Macs (`mac_workstation`), so it buys almost nothing.

elan is the Lean toolchain manager (a rustup fork). It installs `~/.elan/bin/{elan,lake,lean,...}`
proxies; each project's `lean-toolchain` file picks the Lean version, which elan downloads on
first use (math-proofs pins `leanprover/lean4:v4.36.0`).

## Measurements (2026-12-03, on `claude`)

1. **Premise.** `command -v elan lake lean` printed nothing and `~/.elan` does not exist on
   `claude`. No spec, ADR or standard in dotfiles or ai-config mentions elan, lean4 or lake
   (`grep -rliE '\belan\b|lean4|\blake\b'` over `docs/`, ai-config `docs/adr` and
   `.claude/standards`: no hits). Memory query `elan`: no relevant entry.
2. **Release and digests.** `gh api repos/leanprover/elan/releases/tags/v4.4.0`: published
   2026-11-18T13:13:51Z (15 days before this spec, past the 14-day cooldown). All four
   unix tarballs were downloaded and hashed with `sha256sum`; each equals GitHub's asset
   `digest` field:
   - `elan-x86_64-unknown-linux-gnu.tar.gz`
     `0e8250aa2be86c7af929ade68db617af9edc8b9ccf6eaf5ece228250d0d032e2` (also the `math`
     session's figure)
   - `elan-aarch64-apple-darwin.tar.gz`
     `27af24edeace839730e8c9119783f12d5f694327d4771605021ca09db1ab0a87`
   - `elan-aarch64-unknown-linux-gnu.tar.gz` `45cde300…e21f` and
     `elan-x86_64-apple-darwin.tar.gz` `a5123096…f97e` (not pinned; see Design 1)
     Each tarball holds exactly one member, `elan-init` (`tar -tzf`).
3. **`elan-init --help`** (4.4.0, x86_64 Linux): flags `-y`, `--no-modify-path`, `-v`;
   option `--default-toolchain <name>`. `elan-init --version` prints
   `elan-init 4.4.0 (3cc76985a 2026-11-18)`.
4. **The rc-file hazard.** In a throwaway `HOME` (`env -i HOME=<tmp> PATH=/usr/bin:/bin`),
   `elan-init -y --default-toolchain none` exited 0 and **appended
   `export PATH="$HOME/.elan/bin:$PATH"` to `~/.zprofile` and `~/.profile`**. On this fleet
   `~/.zprofile` is a symlink into the dotfiles working tree, so the command as requested would
   write into a tracked file. Population: one fake `HOME` on one Linux box; the `--help` text
   and rustup's identical default (the reason `_install_rustup_rs` passes `--no-modify-path`)
   carry it to macOS.
5. **`--no-modify-path` and reinstall.** In the same fake `HOME`, with a linked toolchain
   `fake` set as default, a second `elan-init -y --no-modify-path --default-toolchain none`
   exited 0, left `~/.zprofile` byte-identical (`cmp`), and left `elan show` and
   `~/.elan/settings.toml` (`default_toolchain = "fake"`) unchanged. So a pin-bump reinstall
   keeps the operator's default toolchain and linked toolchains. After install,
   `~/.elan/bin/elan --version` printed `elan 4.4.0 (3cc76985a 2026-11-18)`.
6. **PATH reach.** This Claude session's `PATH` contains `/home/bruce/.cargo/bin`, which only
   `.config/.zshrc.d/6_path.zsh:133` adds. A guarded `path+=` beside it therefore reaches
   Claude Code Bash sessions (and the git hooks they run) as well as interactive shells.
   Population: one session on `claude`; sessions started before the change keep their old
   snapshot until restarted.
7. **Precedent.** The pinned uv (`lib/helpers.sh:_install_uv_pinned_for`,
   `_uv_pinned_asset`, the `pinned-uv` update section, `UV_SHA256_LINUX_AMD64` /
   `UV_SHA256_DARWIN_ARM64` / `UV_SHA256_FOR_VER`, the `uv` arm of
   `scripts/refresh-sha256-pins.sh`) already pins exactly Linux x86_64 and Darwin arm64 and
   stages a verified tarball member with `_install_pinned_release_binary`. `devtools` and
   `rust` are carried by the same profiles in `config/profiles.sh`.
8. **No automatic self-update.** elan v4.4.0 source (`git clone --depth 1 --branch v4.4.0`):
   `src/elan/install.rs:68` calls `check_self_update()` during a toolchain download only to
   emit a `NewVersionAvailable` notice; the download-and-replace path
   (`src/elan-cli/self_update.rs:1255`) is reached only from `elan self update`. So `lake` or
   `lean` use, including the first toolchain fetch, leaves elan at the pin.
9. **Snapshot reach.** The newest `~/.claude/shell-snapshots/snapshot-zsh-*.sh` on `claude`
   defines `prox-1`, an alias that exists only in `.config/.zshrc.d/4_aliases.zsh`, so Claude
   Code builds a new session's snapshot by sourcing the interactive config; a `path+=` in
   `6_path.zsh` is therefore re-run for every new session, whatever `PATH` the tmux pane
   inherited. Population: one snapshot on `claude`.
10. **No competing elan elsewhere.** `ssh studio` and `ssh workstation`, each
   `zsh -i -c 'whence -a elan lake lean elan-init; brew list --formula | grep -x elan-init;
   ls -d ~/.elan'`: no output on either. Appending `~/.elan/bin` therefore cannot lose to an
   earlier copy on the three development machines.
11. **macOS elan-init (2026-12-04, Studio, arm64).** The verified
   `elan-aarch64-apple-darwin.tar.gz` (`shasum -a 256 -c`: OK) extracted to `elan-init` only;
   `env -i HOME=<tmp> PATH=/usr/bin:/bin SHELL=/bin/zsh elan-init -y --no-modify-path
   --default-toolchain none` exited 0, left `.zshrc`, `.zprofile`, `.zshenv`, `.bashrc`,
   `.bash_profile` and `.profile` byte-unchanged, printed no error or signature line, and
   `~/.elan/bin/elan --version` reported `elan 4.4.0 (3cc76985a 2026-11-18)`. The temp
   directory was removed afterwards. Population: one throwaway `HOME` on the Studio.

## Design

### 1. Pins (`lib/constants.sh`)

`ELAN_VER="4.4.0"`, `ELAN_SHA256_LINUX_AMD64`, `ELAN_SHA256_DARWIN_ARM64`,
`ELAN_SHA256_FOR_VER="4.4.0"`, each with a `# read by` comment like the uv block. Only the two
platforms the fleet has are pinned, as for uv; any other platform is a warned skip, never an
unverified download.

### 2. Installer (`lib/helpers.sh`)

- `_elan_pinned_asset <uname -s> <uname -m>` prints `<asset stem> <sha256>` for `Linux/x86_64`
  and `Darwin/arm64`, else returns 1 with no output (shape of `_uv_pinned_asset`).
- `install_elan_pinned`:
  1. Resolve the platform from `${_OVERRIDE_PLATFORM:-$(uname -s)}` and `${_UNAME_M}`. No pin:
     `log_warn "no pinned elan for <os> <machine>; skipping"`, return 0.
  2. If `${HOME}/.elan/bin/elan --version` matches `^elan 4\.4\.0( |$)` (built from
     `ELAN_VER`, dots escaped), print `elan 4.4.0 already installed`, return 0. No download.
  3. Create a per-call staging directory,
     `mktemp -d "${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}/elan-init.XXXXXXXX"` (failure: return 1),
     and stage `elan-init` into it with `_install_pinned_release_binary elan-init "${ELAN_VER}"
     <url> <sha256> targz '^elan-init 4\.4\.0( |$)' "<staging dir>"`. That helper refuses a bad
     pin, downloads over https only and verifies the sha256 before extraction. Because the
     directory is new, the helper's reuse path (a copy accepted on its `--version` string alone)
     can never supply the file step 4 executes, and every real install is one fresh download;
     step 2 already skips when elan is current. Failure: remove the staging directory, return 1.
  4. Run the staged file from the staging directory: `elan-init -y --no-modify-path --default-toolchain none </dev/null`.
     Non-zero: `log_error "elan-init failed"`, return 1. The staging directory is removed
     with `rm -rf` before every return from step 3 on, explicit cleanup rather than a trap
     (`scripts/check-lib-exit-traps.sh` ratchets `trap ... EXIT` in `lib/`).
  5. Re-read `${HOME}/.elan/bin/elan --version`; if it does not match the step-2 pattern,
     `log_error "elan: ~/.elan/bin/elan does not report elan 4.4.0 after install"`, return 1.
- URL: `https://github.com/leanprover/elan/releases/download/v${ELAN_VER}/elan-<stem>.tar.gz`
  (stems `x86_64-unknown-linux-gnu`, `aarch64-apple-darwin`).
- Seams, all honoured only when `BATS_TEST_TMPDIR` is non-empty (the `_UV_PINNED_*`
  precedent): `_ELAN_PINNED_URL`, `_ELAN_PINNED_SHA256`. No seam replaces the executed
  binary, and the per-call staging directory means the file run in step 4 is always the one
  this call downloaded and verified. `_RELEASE_TMP_ROOT` (the helper's existing seam) places
  the staging directory in tests, since BSD `mktemp -d` ignores `TMPDIR`. Tests run under the suite's
  fake `HOME`, so `~/.elan` and the staging directory are already isolated.

`install_elan_pinned` does not gate on `HAS_DEVTOOLS`; its callers do (the `install_uv_pinned`
contract).

### 3. Callers

- `run_setup_or_developer` (`lib/workflows.sh`), directly after `install_cargo_tools`:
  when `HAS_DEVTOOLS` is set, `install_elan_pinned || log_warn "elan install failed; skipping"`.
  Same degrade-not-abort shape as cargo tools: a failed elan must not cost pyenv, ansible,
  ruby or rust.
- `run_update`: a new `elan` section, placed after `pinned-uv`, full runs only. Skips with
  `HAS_DEVTOOLS not set`, `no pinned elan for <os> <machine>`, or `flag not set`; otherwise
  `_update_record_start "elan"`, runs the installer (seam `_ELAN_PINNED_INSTALLER`, bats-only,
  the `_UV_PINNED_INSTALLER` precedent) through `tee "${_DOTFILES_RUN_TMPDIR}/err_elan"`, and
  `_update_record_end "elan" "${PIPESTATUS[0]}"`. `elan` is added to `_UPDATE_SECTION_ORDER`
  directly after `pinned-uv`.
- Nothing runs `elan self update`: it would move off the pin.

### 4. PATH (`.config/.zshrc.d/6_path.zsh`)

Directly after the `~/.cargo/bin` block: `if [[ -d ${HOME}/.elan/bin ]]; then
path+=("${HOME}/.elan/bin"); fi`. Appended, not prepended, like cargo. No `.zprofile` or
`.zshenv` edit.

### 5. Pin refresh (`scripts/refresh-sha256-pins.sh`)

An `elan` arm beside `uv`: two assets (`linux-amd64|ELAN_SHA256_LINUX_AMD64|<url>`,
`darwin-arm64|ELAN_SHA256_DARWIN_ARM64|<url>`) built from `ELAN_VER`, `ELAN_SHA256_FOR_VER`
moved with them, and `elan` added to the usage line, the tool `case` and the all-tools loop.

### 6. Not handled

- The Lean toolchain itself (v4.36.0 for math-proofs) is downloaded by elan on first use from
  `lean-toolchain`. dotfiles does not pin or verify it; that is elan's job and math-proofs' pin.
- `-t doctor` and `-t check-versions` gain no elan check.
- Pinning is enforced in both directions: if the operator runs `elan self update`, the next full
  `-t update` sees a version other than 4.4.0 and reinstalls 4.4.0 over it. That is intended.
  Whether `elan-init` downgrades cleanly over a newer elan is unmeasured; step 5's re-read turns
  a failed downgrade into a logged rc 1 rather than a silent pass.
- Native Windows (`setup_windows.ps1`) is out of scope. The Windows box's WSL2 (`cruncher`)
  does get elan through the `devtools` gate; see Problem.

### Tests

bats, under the suite's fake `HOME`, `tests/mocks/curl` fed with a fixture tarball whose only
member is a stub `elan-init`, and the real `sha256sum` against a digest computed over the
fixture in the test. The stub answers `--version` with `elan-init 4.4.0 (stub)`, records its
argv to a file, and on install writes `~/.elan/bin/elan` printing `elan 4.4.0 (stub)`. Cases
are listed in R12.

## Requirements

- **R1.** `lib/constants.sh` defines `ELAN_VER="4.4.0"`,
  `ELAN_SHA256_LINUX_AMD64="0e8250aa2be86c7af929ade68db617af9edc8b9ccf6eaf5ece228250d0d032e2"`,
  `ELAN_SHA256_DARWIN_ARM64="27af24edeace839730e8c9119783f12d5f694327d4771605021ca09db1ab0a87"`
  and `ELAN_SHA256_FOR_VER="4.4.0"`.
- **R2.** `_elan_pinned_asset Linux x86_64` prints
  `x86_64-unknown-linux-gnu ${ELAN_SHA256_LINUX_AMD64}`, `_elan_pinned_asset Darwin arm64`
  prints `aarch64-apple-darwin ${ELAN_SHA256_DARWIN_ARM64}`, and every other pair returns 1 with
  empty stdout.
- **R3.** On a platform with no pin, `install_elan_pinned` prints
  `no pinned elan for <os> <machine>; skipping` as a warning, makes no curl call and returns 0.
- **R4.** When `${HOME}/.elan/bin/elan --version` matches `^elan 4\.4\.0( |$)`,
  `install_elan_pinned` prints `elan 4.4.0 already installed`, makes no curl call, does not run
  `elan-init` and returns 0; a `--version` of `elan 4.4.01` or `elan 4.3.0` does not satisfy it.
- **R5.** `install_elan_pinned` downloads
  `https://github.com/leanprover/elan/releases/download/v4.4.0/elan-<stem>.tar.gz` and stages
  `elan-init` only through `_install_pinned_release_binary` with kind `targz`, version regex
  `^elan-init 4\.4\.0( |$)` and, as the directory, a new `mktemp -d` directory created by
  this call under `${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}` with the prefix `elan-init.`.
- **R6.** On a sha256 mismatch `install_elan_pinned` returns 1, runs no `elan-init`, and leaves no
  `elan-init.*` directory under `_RELEASE_TMP_ROOT`.
- **R7.** `install_elan_pinned` runs the staged `elan-init` with exactly the arguments
  `-y --no-modify-path --default-toolchain none` and stdin from `/dev/null`.
- **R8.** When `elan-init` exits non-zero, `install_elan_pinned` logs `elan-init failed` and
  returns 1; when it exits 0 but `${HOME}/.elan/bin/elan --version` then does not match
  `^elan 4\.4\.0( |$)` (including empty output or a missing file), it logs
  `elan: ~/.elan/bin/elan does not report elan 4.4.0 after install` and returns 1.
- **R9.** `_ELAN_PINNED_URL` and `_ELAN_PINNED_SHA256` change the URL and digest only when
  `BATS_TEST_TMPDIR` is non-empty; with it empty, an exported `_ELAN_PINNED_SHA256` is ignored
  and the `lib/constants.sh` digest is the one checked.
- **R10.** `run_setup_or_developer` calls
  `install_elan_pinned || log_warn "elan install failed; skipping"` directly after
  `install_cargo_tools`, only when `HAS_DEVTOOLS` is non-empty; an `install_elan_pinned`
  failure does not change `run_setup_or_developer`'s return code.
- **R11.** `run_update` has an `elan` section after `pinned-uv`, run only on full runs, skipped
  with reason `HAS_DEVTOOLS not set` when `HAS_DEVTOOLS` is empty, with
  `no pinned elan for <os> <machine>` when `_elan_pinned_asset` has no pin, and with
  `flag not set` on a narrowed run; otherwise it records start, runs the installer (the
  bats-only seam `_ELAN_PINNED_INSTALLER` replaces it) and records end with the installer's
  exit code. `_UPDATE_SECTION_ORDER` lists `elan` directly after `pinned-uv`.
- **R12.** bats tests cover: R2's three outcomes; R3; R4 with an installed `elan 4.4.0` and both
  near-miss versions; a fresh install that ends with `${HOME}/.elan/bin/elan --version` printing
  `elan 4.4.0 (stub)` and the stub's recorded argv equal to
  `-y --no-modify-path --default-toolchain none`; R7's stdin half, by calling the installer
  with a non-empty here-string on stdin and asserting the stub's captured stdin is empty; R6 with a wrong digest; both R8 failure
  branches (non-zero `elan-init`; `elan-init` exiting 0 but writing no `elan`); R9 with
  `BATS_TEST_TMPDIR` emptied; R10's two `HAS_DEVTOOLS` states; and each R11 branch.
- **R13.** `.config/.zshrc.d/6_path.zsh` appends `${HOME}/.elan/bin` to `path` only when that
  directory exists, in the block after `~/.cargo/bin`; `tests/zshrc.d/unit.bats` asserts both
  the present and absent cases.
- **R14.** `scripts/refresh-sha256-pins.sh` accepts `elan`, refreshes `ELAN_SHA256_LINUX_AMD64`
  and `ELAN_SHA256_DARWIN_ARM64` from the two release assets built from `ELAN_VER`, moves
  `ELAN_SHA256_FOR_VER` with them, and includes `elan` in its no-argument all-tools run;
  `tests/scripts/refresh_sha256_pins.bats` covers the `elan` arm. The script's header comment
  (line 2) and `CLAUDE.md`'s "Release asset pins" line both list `uv` and `elan` among the
  refreshed tools.
- **R15.** The `elan-init` that `install_elan_pinned` executes is always inside a staging
  directory created by that call, which is removed (`rm -rf`) before every return after its
  creation, on success and on every failure branch; `install_elan_pinned` writes nothing under
  `${HOME}/.local/share/dotfiles/pinned/`. A test plants an executable
  `${HOME}/.local/share/dotfiles/pinned/elan-4.4.0/elan-init` that reports `elan-init 4.4.0`
  and writes a marker file when run, and asserts a curl call was made and the marker was not
  written; a test asserts no `elan-init.*` directory remains under `_RELEASE_TMP_ROOT` after a
  successful install and after an `elan-init` failure.
- **V1.** After merge, `./setup_env.sh -t developer` (or `-t update`) on `claude` leaves
  `~/.elan/bin/elan --version` reporting `elan 4.4.0`, `git -C ~/git-repos/personal/dotfiles
status --porcelain` empty, and a new interactive shell resolving `lake` to
  `~/.elan/bin/lake`.
- **V2.** On `claude`, the `math` session's math-proofs pre-push (`make test`, i.e.
  `lake build --wfail`) runs past the missing-`lake` check from a restarted session.
- **V3.** After merge, the same run on `workstation` and the Studio leaves
  `~/.elan/bin/elan --version` reporting `elan 4.4.0` and the dotfiles tree clean. This covers
  three of the seven hosts the `devtools` gate reaches; the other four (`laptop`, `reception`,
  `ratna`, `cruncher`) are verified only by their next `-t update` summary showing `elan` OK.
- **V4.** `ai-config/docs/knowledge/dotfiles-test-seams.md` gains an entry for
  `_ELAN_PINNED_URL`, `_ELAN_PINNED_SHA256` and `_ELAN_PINNED_INSTALLER`, with a one-line
  pointer in dotfiles `CLAUDE.md`'s Test Seams list.
- **N1.** No code path runs `elan-init` without `--no-modify-path`, and nothing edits
  `.zprofile`, `.zshenv`, `.profile` or `.bashrc` for elan.
- **N2.** Nothing runs `elan self update`, `elan toolchain install`, `elan default` or any
  `lake`/`lean` command.
- **N3.** No Homebrew formula or cask for elan (`elan-init`) is added to any Brewfile.
- **N4.** No elan pin for Linux arm64 or Intel macOS, and no unverified download on those
  platforms.
- **N5.** No change to `-t doctor`, `-t check-versions` or `setup_windows.ps1`.

## Amendments

- V4 -> `ai-config/docs/knowledge/dotfiles-test-seams.md` § `pinned uv seam` gains a paragraph on elan's bats-only `_ELAN_PINNED_URL`, `_ELAN_PINNED_SHA256` and `_ELAN_PINNED_INSTALLER` and its per-call staging directory, reached through `CLAUDE.md`'s existing pointer to that section; no new `CLAUDE.md` line. — `CLAUDE.md` is at 84973 of its 85000-byte ceiling and R14's pin-line fix uses 26 of the 27 bytes left.

## Multi-Lens Review

Reviewed at commit: `2c79c206e520db35da9ac3ea0ce0a13dd0e22ee5` (Step 7 self-review commit, before
Step 8 dispatch). The round-1 revision (Measurements 8–10, the seven-host reach paragraph,
installer step 3's removal, R15, the V3 population) was made in response to the findings below.

### Goal-Fit

Finding: Worth building as specified; no load-bearing flaw. Minor: the `HAS_DEVTOOLS` gate
reaches seven hosts (`laptop`, `studio`, `reception`, `ratna`, `workstation`, `claude`,
`cruncher`), not the three development machines the Problem names, and `cruncher` (WSL2, Linux
x86_64) contradicts the "Windows out of scope" wording. Fix: say so in the design.
Assumption: elan does not self-update during toolchain installs, or the pin would be fought on
every `-t update`. Checked: elan v4.4.0 `src/elan/install.rs:68` only emits a notice;
replacement is reached only from `elan self update` (Measurement 8). Refuted as a risk.
Disposition: Addressed — operator "Yes" (2026-12-04): seven-host reach stated in Problem.

### Ergonomics

Finding: No blocking ergonomic issue. Same reach finding as Goal-Fit: the next full `-t update`
installs elan on four more hosts than the Problem says; V3 verifies three of seven. Wording and V3
population fix, not a design change.
Assumption: a restarted Claude session picks up `~/.elan/bin`, which needs the snapshot to be
built by sourcing the interactive config rather than from the inherited pane `PATH`. Checked: the
newest snapshot defines `prox-1`, which exists only in `4_aliases.zsh` (Measurement 9). Confirmed.
Disposition: Addressed — operator "Yes" (2026-12-04): reach stated; V3 population names three of seven.

### Risk

Finding: No blocking risk; one untested trust path. `_install_pinned_release_binary` reuses a
staged `elan-init` whose `--version` matches the regex, with no digest check, and step 4 then
executes it, so the claim "the file run in step 4 is always the one step 3 verified" held only on
a fresh download, and no R12 case exercised the reuse path. Fix: remove the staged `elan-init`
before staging (one download per real install) and test that a planted staged copy is never run.
Assumption: no other `elan`/`lake`/`lean` precedes `~/.elan/bin` on `workstation` or the Studio,
or the appended entry would lose. Checked over `ssh`: none on either (Measurement 10). Confirmed.
Disposition: Addressed — operator "Yes" (2026-12-04): per-call staging directory (R15, revised after external F1.1).

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

## External Review

### Round 1 (reviewed at `c6a3268c1f198931cda3e3e34888ec51c11e9403`)

Report: [round1.md](2026-12-03-elan-pinned-install-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | Design 2 step 3 now stages into a per-call `mktemp -d` directory under `${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}`, removed before every return; the persistent `pinned/elan-<ver>` directory and the "cannot remove" branch are gone. R5, R6 and R15 rewritten; R15 keeps the planted-copy test and adds the no-leftover-directory test. | unjudged | accepted — "Yes" |
| F1.2 | Fixed | R12 now covers R7's stdin half: installer called with a non-empty here-string, stub's captured stdin asserted empty. | unjudged | accepted — "Yes" |
| F1.3 | Measured | Operator authorised the run (2026-12-04). Studio, macOS arm64: verified darwin tarball, `elan-init -y --no-modify-path --default-toolchain none` in a throwaway `HOME`, rc 0, all six rc files unchanged, `elan 4.4.0 (3cc76985a 2026-11-18)`; Measurement 11. | unjudged | run authorised — "Yes" |
| F1.4 | Fixed | Design 6 (Not handled) states the downgrade of a self-updated elan as intended, and that an unmeasured failed downgrade surfaces through step 5's re-read as rc 1. | unjudged | accepted — "Yes" |
| F1.5 | Fixed | R14 now requires the refresh script's header comment (line 2) and `CLAUDE.md`'s "Release asset pins" line to list `uv` and `elan`. | unjudged | accepted — "Yes" |

Stopped: reviewer recommended stopping in round 1

## Spec alignment (2026-12-04)

- spec: docs/superpowers/specs/2026-12-03-elan-pinned-install-design.md
- anchor: d2e21e032cf03a84f2f64dc71553590f41947a1a
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: ai-config d500ad3c on master: docs/knowledge/dotfiles-test-seams.md, under ## pinned uv seam, documents _ELAN_PINNED_URL, _ELAN_PINNED_SHA256, _ELAN_PINNED_INSTALLER and the per-call staging directory (amended V4).
