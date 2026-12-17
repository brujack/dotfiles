# Install pinned gitleaks 8.30.1 on every machine the hook sweep covers

- **Approved:** 2026-12-16

## Problem

ai-config's spec `docs/superpowers/specs/2026-12-16-gitleaks-pre-push-scan-design.md`
(operator-approved, Design section 7) adds a local gitleaks scan to the pre-push hook. That hook
blocks any push carrying commits unless the gitleaks it finds reads `8.30.1`:

```
pre-push: secret scan: gitleaks 8.30.1 required (found: <version or none>); install it via dotfiles setup_env.sh; push blocked
```

Its remedy names dotfiles, and today dotfiles installs gitleaks nowhere:

- `lib/workflows.sh` `run_check_versions` says so in a comment: "CI downloads and verifies
  GITLEAKS_VER, and nothing installs gitleaks on a machine."
- `command -v gitleaks` finds nothing on `claude`, the 7950X (`workstation`) or the Mac Studio, and
  no copy exists at `/usr/local/bin`, `/opt/homebrew/bin` or `/home/linuxbrew/.linuxbrew/bin` on
  any of them (measured 2026-12-16, interactive zsh `which -a gitleaks` on each).
- `lib/constants.sh` pins gitleaks for linux amd64 and arm64 only (`GITLEAKS_SHA256_AMD64`,
  `GITLEAKS_SHA256_ARM64`, used by CI's `secret-scan` job through
  `scripts/verify-release-asset.sh`). There is no darwin pin.
- `_release_asset_url` and `_release_asset_sha` (`lib/linux_ubuntu.sh`) know linux assets only.

Machines that push commits and therefore need the binary (operator, 2026-12-16): `claude`, the
7950X, the Mac Studio, the reception work Mac and the home laptop. ai-config needs it on `claude`,
the 7950X and the Studio before its template PR's `make install-hooks` step.

## Path contract with ai-config

dotfiles installs gitleaks at `${HOME}/.local/share/dotfiles/pinned/gitleaks-<GITLEAKS_VER>/gitleaks`,
mode 0755, and never removes an installed version. ai-config's hook (its amended R4, agreed with
the ai-config session 2026-12-16) uses
`${HOME}/.local/share/dotfiles/pinned/gitleaks-${_PG_GITLEAKS_VERSION}/gitleaks` when it is
executable, else `command -v gitleaks`, applies its exact-version check to whichever it found, and
uses that path for every gitleaks call. The PATH fallback serves CI (`/usr/local/bin`) and test
fakes.

Why per version and not one copy on `PATH` (operator, 2026-12-16): each ai-config hook stub
hardcodes `_PG_GITLEAKS_VERSION`, and nine repos re-pin it separately. One overwritten copy would
make every bump block pushes in every repo whose stub still names the old version, including the
pushes of the re-pin PRs; re-pinning hooks first blocks the same way until the binary moves. With
versions side by side, a bump installs the new version beside the old one, so machines that
already hold the old version keep pushing while the nine stubs re-pin. That window is kept short by
rule (Decision 6): a machine set up for the first time inside it holds only the new version. The path also needs no sudo, and it does not depend on `PATH`: on the Mac Studio
`launchctl getenv PATH` prints nothing, so a push started from a GUI or launchd client sees only
launchd's default `PATH`, which lacks `/usr/local/bin` (measured 2026-12-16).

## Measurements (2026-12-16)

- GitHub's release digests for v8.30.1 (`gh api repos/gitleaks/gitleaks/releases/tags/v8.30.1`):

  | asset                                 | sha256                                                             |
  | ------------------------------------- | ------------------------------------------------------------------ |
  | `gitleaks_8.30.1_linux_x64.tar.gz`    | `551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb` |
  | `gitleaks_8.30.1_linux_arm64.tar.gz`  | `e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080` |
  | `gitleaks_8.30.1_darwin_arm64.tar.gz` | `b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5` |
  | `gitleaks_8.30.1_darwin_x64.tar.gz`   | `dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709` |

  The two linux digests equal the existing pins.

- The linux x64 tarball (sha256 verified against the pin) holds `LICENSE`, `README.md` and
  `gitleaks` at its root. `./gitleaks --version` prints `gitleaks version 8.30.1` and
  `./gitleaks version` prints `8.30.1`, both rc 0. Population: the linux x64 binary only; the
  darwin and arm64 binaries are assumed to print the same, which V2 checks.
- `_install_pinned_release_binary` (`lib/linux_ubuntu.sh`) already runs on macOS:
  `setup_env.sh` sources `lib/linux_ubuntu.sh` on every platform, and `_install_macos_tflint`
  uses it. It skips when `<dir>/<name> --version` matches the given regex, verifies the sha256
  before extraction, finds the named file at any depth for `targz`, runs `mkdir -p <dir>` as the
  user, and stages then renames into `<dir>` (sudo only when `<dir>` is not writable, which a
  directory the user creates under `${HOME}` normally is; a root-owned one would prompt).
- Precedent: `_install_uv_pinned_for` (`lib/helpers.sh`) installs uv into
  `${HOME}/.local/share/dotfiles/pinned/uv-${UV_VER}` through the same function's 7th argument,
  and applies its URL and sha256 overrides (`_UV_PINNED_URL`, `_UV_PINNED_SHA256`) only when
  `BATS_TEST_TMPDIR` is set. uv and elan pin their darwin assets through hand-written
  `_pin_slots` lines in `scripts/refresh-sha256-pins.sh`; gitleaks goes through
  `_release_asset_url`/`_release_asset_sha` instead, because ai-config's section 7 names those
  helpers and CI's `verify-release-asset.sh` already reads gitleaks through them.
- `scripts/refresh-sha256-pins.sh` `_resolve_pins` collects one slot per `_pin_slots` line but
  digest-checks and records updates only for indexes 0 and 1 (`for _i in 0 1` at both loops),
  while still moving `<TOOL>_SHA256_FOR_VER`. Four gitleaks slots would leave the darwin pins
  stale on a bump (step 8 round 1, Risk lens).
- The hook sweep `install_git_hooks_all_repos` runs at two call sites: `run_setup_user`, and
  `run_update`'s `git-hooks` section, which runs only on full runs (`_run_all`) right after the
  `git-repos` and `legacy-rsync` sections.
- `_OVERRIDE_PLATFORM` already replaces `uname -s` in `lib/helpers.sh` installers.

## Decisions

1. **Sweep anyway on a failed install** (operator, 2026-12-16). A failed gitleaks install is
   reported (WARN in setup_user, FAIL in the update summary) and the hook sweep still runs. A repo
   whose new hook needs gitleaks then blocks pushes loudly, with a remedy, until setup is re-run.
2. **check-versions scope: the pin refresh only** (ai-config session, 2026-12-16).
   `check-versions --update` refreshes the version and all four sha256 pins together. No
   per-machine "installed binary is 8.30.1" check: the ai-config hook already blocks on a missing
   or wrong binary and names the remedy.
3. **Per-version install path** (operator, 2026-12-16), as in the path contract above.
4. **No `HAS_*` gate.** Every profile's setup runs the hook sweep, so every profile gets gitleaks.
5. **Old versions stay.** A bump leaves the previous version's directory in place, because a repo
   whose hook still pins it needs it. Each is about 20 MB; pruning is not in scope.
6. **Bounded rollout** (operator, 2026-12-16). A gitleaks bump re-pins all nine ai-config hook
   stubs in the same rollout as the dotfiles bump, so the window in which repos pin different
   versions lasts hours. Within it, a machine set up for the first time gets only the new version
   and repos still on the old pin block its pushes until they re-pin; a previous-version slot was
   rejected as doubling the pin and refresh logic for a window that has opened twice ever
   (`git log -G'^GITLEAKS_VER='`: two bumps).
7. **Stale checkout warning.** `setup_env.sh` sources `lib/constants.sh` once, before
   `run_setup_user` (`clone_or_update_dotfiles`) or `run_update` (`git-repos`) pulls dotfiles. On
   a machine behind master, a run therefore installs the version it loaded, not the one it just
   pulled. The installer compares the two and warns, and the bump message says to pull first.

## Design

### 1. Pins

`lib/constants.sh` gains, beside the existing gitleaks pins:

```bash
GITLEAKS_SHA256_DARWIN_AMD64="dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709"
GITLEAKS_SHA256_DARWIN_ARM64="b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5"
```

The comment above the block says the four pins cover every machine dotfiles installs gitleaks on,
and that CI uses the linux amd64 pin.

### 2. Asset helpers

`_release_asset_url` and `_release_asset_sha` accept two more arch tokens, `darwin-amd64` and
`darwin-arm64`, for gitleaks only:

- `_release_asset_url gitleaks darwin-amd64` prints
  `https://github.com/gitleaks/gitleaks/releases/download/v<VER>/gitleaks_<VER>_darwin_x64.tar.gz`;
  `darwin-arm64` prints the same with `darwin_arm64`.
- `_release_asset_sha gitleaks darwin-amd64` prints `GITLEAKS_SHA256_DARWIN_AMD64 <value>`;
  `darwin-arm64` prints `GITLEAKS_SHA256_DARWIN_ARM64 <value>`.
- kind, yq and shellcheck given a darwin token return 3 and print nothing, as for any unknown arch.

`_install_fetched_binary` passes only `_LINUX_ARCH`, which is never a darwin token, so its
behaviour does not change.

### 3. Pin refresh

- `_pin_slots gitleaks` emits four lines, one per arch token `amd64`, `arm64`, `darwin-amd64`,
  `darwin-arm64`, each taken from the two helpers. kind, yq and shellcheck keep their two.
- `_resolve_pins`'s two `for _i in 0 1` loops iterate every collected slot
  (`for _i in "${!_arches[@]}"`), so each slot's asset digest is compared and each changed pin is
  recorded. uv and elan keep their two slots and behave as today.

`_update_release_pin`'s gitleaks message becomes:

```
  gitleaks: commit lib/constants.sh and merge the PR, re-pin _PG_GITLEAKS_VERSION in all nine hook stubs in the same rollout, then on each machine run git -C <dotfiles checkout> pull --ff-only followed by ./setup_env.sh -t setup_user (or a full ./setup_env.sh -t update); <latest> installs beside the old version
```

### 4. Installer

A new function `install_gitleaks` in `lib/helpers.sh`, shared by macOS and Linux:

1. Platform token from `${_OVERRIDE_PLATFORM:-$(uname -s)}` and `_UNAME_M`: `Linux` with
   `x86_64` gives `amd64`, `Linux` with `aarch64` or `arm64` gives `arm64`, `Darwin` with `x86_64`
   gives `darwin-amd64`, `Darwin` with `arm64` gives `darwin-arm64`. Anything else:
   `log_warn "gitleaks: no pinned release for <os>/<machine>; not installed"`, return 1.
2. If `GITLEAKS_SHA256_FOR_VER` is not equal to `GITLEAKS_VER`:
   `log_warn "gitleaks: sha256 pins are for <FOR_VER>, not GITLEAKS_VER <VER>; run scripts/refresh-sha256-pins.sh gitleaks"`, return 1, before any download.
3. URL from `_release_asset_url gitleaks <token>`; pin is the second field of
   `_release_asset_sha gitleaks <token>` (which prints `<VARIABLE> <value>`).
   When `BATS_TEST_TMPDIR` is set, `_GITLEAKS_URL` and `_GITLEAKS_SHA256` replace them if set,
   exactly as `_UV_PINNED_URL`/`_UV_PINNED_SHA256` do; outside bats both are ignored.
4. Stale checkout: the on-disk value is the text between the double quotes of the first line
   matching `^GITLEAKS_VER="[^"]*"$` in `${DOTFILES_REPO_ROOT}/lib/constants.sh` (when
   `BATS_TEST_TMPDIR` is set, `_GITLEAKS_CONSTANTS_FILE` replaces that path, because
   `DOTFILES_REPO_ROOT` is readonly). When it differs from the loaded `GITLEAKS_VER`, `log_warn "gitleaks: lib/constants.sh now pins <disk>, but this run loaded <loaded>; re-run setup to install <disk>"`
   and continue with the loaded version, remembering that the check fired. An unreadable file or
   no such line gives no warning.
5. `_install_pinned_release_binary gitleaks "${GITLEAKS_VER}" <url> <sha> targz "^gitleaks version ${GITLEAKS_VER//./\\.}$" "${HOME}/.local/share/dotfiles/pinned/gitleaks-${GITLEAKS_VER}"`.
   When it returns non-zero, `install_gitleaks` returns 1 (the installer logs which stage failed).
   When it returns 0, `install_gitleaks` returns 2 if the stale-checkout check fired, else 0.

The function has no `HAS_*` gate and never deletes any `gitleaks-*` directory.

### 5. Wiring

- `run_setup_user`: `install_gitleaks` runs on the line before `install_git_hooks_all_repos`. rc 1
  logs
  `log_warn "gitleaks install failed — pushes in repos whose pre-push hook scans for secrets will block until it succeeds; re-run ./setup_env.sh -t setup_user or a full ./setup_env.sh -t update (not --brew-only or --claude-only)"`
  and rc 2 logs nothing more (the stale warning is already printed); the sweep runs regardless.
- `run_update`: a new section `gitleaks`, inside the `_run_all` block, between `legacy-rsync` and
  `git-hooks`. It records `_update_record_start "gitleaks"`, runs `install_gitleaks` with output
  teed to `${_DOTFILES_RUN_TMPDIR}/err_gitleaks`, and records
  `_update_record_end "gitleaks" "$(( rc == 2 ? 0 : rc ))"`, as the `git-hooks` section does. rc 1
  shows as FAIL with its detail; rc 2 calls
  `_update_warn "gitleaks" "dotfiles checkout was behind master; re-run update to install the newly pinned version"`
  and `_update_write_detail_from_err "gitleaks" "warning output"`, so the row shows WARN and the run
  still exits 0. The `git-hooks` section runs after it regardless.
- `_UPDATE_SECTION_ORDER` gains `gitleaks` between `legacy-rsync` and `git-hooks`.

### 6. Comment

The `run_check_versions` comment above the gitleaks line becomes: "By the pin: setup_user and
update install GITLEAKS_VER per version under ~/.local/share/dotfiles/pinned, and CI downloads and
verifies it."

### 7. Tests

Bats, in the files that already test each unit:

- Helpers: all four gitleaks tokens give the URLs and pin lines in Design 2; kind, yq and
  shellcheck with `darwin-arm64` return 3 with empty output.
- `_pin_slots gitleaks` prints exactly four lines, labels `amd64`, `arm64`, `darwin-amd64`,
  `darwin-arm64`, with the matching variable names.
- `_resolve_pins` against a fixture release JSON in which only the `darwin_arm64` asset's digest
  differs from the constants, with `GITLEAKS_SHA256_FOR_VER` equal to `GITLEAKS_VER` and
  `--accept-changed` passed (without it the script refuses a changed digest at an unchanged
  version, `asset changed at unchanged version`): the refresh writes the new
  `GITLEAKS_SHA256_DARWIN_ARM64` and leaves the other three pins unchanged. A second case where
  only `darwin_x64` differs writes `GITLEAKS_SHA256_DARWIN_AMD64`. A third case without
  `--accept-changed` refuses and writes nothing. The plan uses the script's existing release-JSON
  seam.
- `install_gitleaks`: each of the four platforms passes the right URL, pin, version regex and
  directory to a stubbed `_install_pinned_release_binary` (recorded arguments); an unknown OS and
  an unknown machine each return 1 with the warning and no installer call; a `_FOR_VER` mismatch
  returns 1 with the warning and no installer call; the installer's rc 1 is returned; with
  `BATS_TEST_TMPDIR` unset, `_GITLEAKS_URL`, `_GITLEAKS_SHA256` and `_GITLEAKS_CONSTANTS_FILE`
  are ignored; a fixture constants file (through `_GITLEAKS_CONSTANTS_FILE`) pinning another
  `GITLEAKS_VER` gives the stale-checkout warning and the installer still receives the loaded
  version, and `install_gitleaks` returns 2 when the stubbed installer returns 0 and 1 when it
  returns 1; a fixture holding the real file's `GITLEAKS_VER=` line copied verbatim (quotes
  included) gives no warning; a fixture with no such line gives no warning.
- One end-to-end case through the real `_install_pinned_release_binary`: a fixture tarball
  holding a stub `gitleaks` that prints `gitleaks version <GITLEAKS_VER>`, served by a curl shim
  local to the test that copies the fixture tarball to the `-o` target, as
  `tests/setup_env/release_binary.bats` does (the shared `tests/mocks/curl` writes
  `MOCK_CURL_STDOUT`, which cannot hold a tarball's NUL bytes; the installer's real curl passes
  `--proto '=https'`, so a `file://` URL is refused), with `_GITLEAKS_SHA256` set to the fixture's real digest (`sha256sum` is never
  mocked). It installs `${HOME}/.local/share/dotfiles/pinned/gitleaks-<VER>/gitleaks` mode 0755
  under the suite's fixture `HOME`; a second run prints `gitleaks <VER> already installed` and
  makes no curl call; a pre-existing `gitleaks-0.0.1/gitleaks` is still present afterwards.
- Wiring: `run_setup_user` calls `install_gitleaks` before `install_git_hooks_all_repos` (recorded
  call order), and with `install_gitleaks` stubbed to return 1 the warning prints and the sweep
  still runs. `run_update` on a full run records the `gitleaks` section before `git-hooks`, and a
  failing install yields a FAIL row while `git-hooks` still runs; `install_gitleaks` stubbed to
  return 2 yields a WARN row, rc 0 for the run, and `run_setup_user` prints no install-failed
  warning for it.
- Existing tests that change in the same PR: `tests/setup_env/release_asset_pins.bats` counts its
  pins ("six" at line 120, "each of the eight" at line 135) and gains the two darwin gitleaks pins;
  every gitleaks fixture constants file in `tests/scripts/refresh_sha256_pins.bats` gains the two
  `GITLEAKS_SHA256_DARWIN_*` lines, or `_validate_tool` fails it with "line missing".

### Residuals

- The darwin-amd64 tarball's layout and binary are unmeasured on any machine until an Intel or
  work Mac runs setup; V2 covers darwin-arm64 only.
- The darwin and arm64 binaries' `--version` output is unmeasured until V2. If it differs, the
  installer reinstalls on every run (the skip regex never matches) but the binary is still correct.
- A gitleaks earlier on `PATH` no longer matters to the hook when the pinned path exists; it is
  used only when the pinned path is absent, and the hook's version check still applies.
- Symlinked hooks (dotfiles, etch-config, math) update on `git pull` without setup; the ai-config
  spec handles that ordering (its V7).
- Old version directories accumulate, one per bump (Decision 5).

## Requirements

- **R1.** `lib/constants.sh` defines `GITLEAKS_SHA256_DARWIN_AMD64="dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709"` and `GITLEAKS_SHA256_DARWIN_ARM64="b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5"`, and keeps `GITLEAKS_SHA256_AMD64` and `GITLEAKS_SHA256_ARM64` unchanged.
- **R2.** `_release_asset_url gitleaks darwin-amd64` prints `https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VER}/gitleaks_${GITLEAKS_VER}_darwin_x64.tar.gz` and `_release_asset_url gitleaks darwin-arm64` prints the same URL with `darwin_arm64` in place of `darwin_x64`; both return 0.
- **R3.** `_release_asset_sha gitleaks darwin-amd64` prints `GITLEAKS_SHA256_DARWIN_AMD64 <value>` and `_release_asset_sha gitleaks darwin-arm64` prints `GITLEAKS_SHA256_DARWIN_ARM64 <value>`; both return 0.
- **R4.** `_release_asset_url` and `_release_asset_sha` called with `kind`, `yq` or `shellcheck` and `darwin-amd64` or `darwin-arm64` return 3 and print nothing.
- **R5.** `_pin_slots gitleaks` in `scripts/refresh-sha256-pins.sh` prints exactly four lines, with labels `amd64`, `arm64`, `darwin-amd64`, `darwin-arm64` and variables `GITLEAKS_SHA256_AMD64`, `GITLEAKS_SHA256_ARM64`, `GITLEAKS_SHA256_DARWIN_AMD64`, `GITLEAKS_SHA256_DARWIN_ARM64`; `_pin_slots` for `kind`, `yq` and `shellcheck` still prints two lines.
- **R6.** `_resolve_pins` compares and, when it differs, records an update for every slot `_pin_slots` prints, not only the first two; with `GITLEAKS_SHA256_FOR_VER` equal to `GITLEAKS_VER` and `--accept-changed`, refreshing gitleaks against a release whose only changed digest is `gitleaks_<VER>_darwin_arm64.tar.gz` rewrites `GITLEAKS_SHA256_DARWIN_ARM64` and no other pin, and without `--accept-changed` it refuses and writes nothing.
- **R7.** `install_gitleaks` (in `lib/helpers.sh`) maps `${_OVERRIDE_PLATFORM:-$(uname -s)}`/`_UNAME_M` of `Linux`/`x86_64` to `amd64`, `Linux`/`aarch64` and `Linux`/`arm64` to `arm64`, `Darwin`/`x86_64` to `darwin-amd64` and `Darwin`/`arm64` to `darwin-arm64`, and calls `_install_pinned_release_binary gitleaks "${GITLEAKS_VER}" <url> <sha> targz "^gitleaks version ${GITLEAKS_VER//./\\.}$" "${HOME}/.local/share/dotfiles/pinned/gitleaks-${GITLEAKS_VER}"`, where `<url>` is the output of `_release_asset_url gitleaks <token>` and `<sha>` the second field of `_release_asset_sha gitleaks <token>`; it returns 1 when that call returns non-zero, 2 when it returns 0 and R17's stale check fired, else 0.
- **R8.** For any other OS/machine pair, `install_gitleaks` prints `gitleaks: no pinned release for <os>/<machine>; not installed` as a warning, returns 1 and makes no download.
- **R9.** When `GITLEAKS_SHA256_FOR_VER` differs from `GITLEAKS_VER`, `install_gitleaks` prints `gitleaks: sha256 pins are for <FOR_VER>, not GITLEAKS_VER <VER>; run scripts/refresh-sha256-pins.sh gitleaks` as a warning, returns 1 and makes no download.
- **R10.** `install_gitleaks` checks no `HAS_*` variable and removes no `gitleaks-*` directory under `${HOME}/.local/share/dotfiles/pinned`.
- **R11.** `run_setup_user` calls `install_gitleaks` before `install_git_hooks_all_repos`; when it returns 1, `run_setup_user` prints the warning `gitleaks install failed — pushes in repos whose pre-push hook scans for secrets will block until it succeeds; re-run ./setup_env.sh -t setup_user or a full ./setup_env.sh -t update (not --brew-only or --claude-only)`; when it returns 2 it prints no such warning; in every case it still calls `install_git_hooks_all_repos`.
- **R12.** `run_update`, on a full run, runs a section named `gitleaks` (recorded with `_update_record_start`/`_update_record_end`, output in `err_gitleaks`) after `legacy-rsync` and before `git-hooks`; `install_gitleaks` rc 1 is recorded as that section's failure, rc 2 is recorded as rc 0 plus `_update_warn "gitleaks" "dotfiles checkout was behind master; re-run update to install the newly pinned version"` so the row shows WARN, and `git-hooks` still runs in every case.
- **R13.** `_UPDATE_SECTION_ORDER` lists `gitleaks` immediately after `legacy-rsync` and immediately before `git-hooks`.
- **R14.** No line in `lib/workflows.sh` says nothing installs gitleaks; the comment above the `run_check_versions` gitleaks line reads `By the pin: setup_user and update install GITLEAKS_VER per version under ~/.local/share/dotfiles/pinned, and CI downloads and verifies it.`
- **R15.** `_update_release_pin` for gitleaks prints `  gitleaks: commit lib/constants.sh and merge the PR, re-pin _PG_GITLEAKS_VERSION in all nine hook stubs in the same rollout, then on each machine run git -C <dotfiles checkout> pull --ff-only followed by ./setup_env.sh -t setup_user (or a full ./setup_env.sh -t update); <latest> installs beside the old version`.
- **R16.** `install_gitleaks` honours `_GITLEAKS_URL`, `_GITLEAKS_SHA256` and `_GITLEAKS_CONSTANTS_FILE` only when `BATS_TEST_TMPDIR` is non-empty; otherwise the URL and pin always come from `_release_asset_url` and `_release_asset_sha`, and the stale-checkout comparison reads `${DOTFILES_REPO_ROOT}/lib/constants.sh`.
- **R17.** `install_gitleaks` takes the on-disk version as the text between the double quotes of the first line matching `^GITLEAKS_VER="[^"]*"$` in `${DOTFILES_REPO_ROOT}/lib/constants.sh`; when it differs from the loaded `GITLEAKS_VER`, it prints the warning `gitleaks: lib/constants.sh now pins <disk>, but this run loaded <loaded>; re-run setup to install <disk>`, still installs the loaded version, and returns 2 if that install succeeds; when they match, or the file or line is absent, it prints no such warning.
- **V1.** After merge, `./setup_env.sh -t setup_user` (or `-t update`) on `claude`, the 7950X and the Mac Studio, then `~/.local/share/dotfiles/pinned/gitleaks-8.30.1/gitleaks version` prints `8.30.1` on each.
- **V2.** On the Mac Studio (darwin-arm64), `~/.local/share/dotfiles/pinned/gitleaks-8.30.1/gitleaks --version` prints `gitleaks version 8.30.1`, and a second `-t setup_user` run prints `gitleaks 8.30.1 already installed`.
- **V3.** In a scratch copy of `lib/constants.sh` with `GITLEAKS_SHA256_DARWIN_ARM64` set to 64 zeros, `bash scripts/refresh-sha256-pins.sh --constants <copy> --accept-changed gitleaks` against the live v8.30.1 release restores `b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5` and changes no other line; the same command without `--accept-changed` exits non-zero and changes nothing.
- **V4.** After ai-config's hook change merges and `make install-hooks` runs on `claude`: `command -v gitleaks` prints nothing, `ls -l ~/.local/share/dotfiles/pinned/gitleaks-8.30.1/gitleaks` shows mode `-rwxr-xr-x`, and an ai-config push prints the scan's clean line, so the binary it ran can only be the pinned one.
- **N1.** No change to `.github/workflows/ci.yml`'s `secret-scan` job.
- **N2.** No Homebrew formula or cask for gitleaks in any Brewfile, no `brew install gitleaks`, and no gitleaks written to `/usr/local/bin` or any other directory on the default `PATH` by setup.
- **N3.** No per-machine installed-version check in `check-versions` or `doctor`.
- **N4.** No change to `install_git_hooks_all_repos` or to any repo's hooks.
- **N5.** No change to the kind, yq or shellcheck pins or their install paths, nor to uv's or elan's pin slots.

## Multi-Lens Review

Reviewed at commit: `87bae8a2` (Step 7 self-review commit, before Step 8 dispatch)

### Goal-Fit

Finding: No goal-fit blocker; every mechanism has a consumer (hook lookup, update summary, pin
refresh). Secondary: a new `_UNAME_S_BIN` seam duplicated `_OVERRIDE_PLATFORM`; the uv/elan darwin
pin pattern was unacknowledged; V3 and V4 could not fail on a bad darwin pin; the reception Mac and
laptop were unmeasured for a brew gitleaks.
Assumption: `/usr/local/bin` exists and is on the pushing actor's `PATH` on every Mac. Studio
measured: it exists, root-owned, and `launchctl getenv PATH` is empty.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
### Ergonomics

Finding: A single overwritten copy at `/usr/local/bin` blocks pushes fleet-wide on every bump,
because ai-config's nine stubs hardcode the version and re-pin separately; the old R14 message told
the operator to trigger it. Fix: per-version install, as uv does, with ai-config's lookup amended.
Assumption: the binary and the nine hook pins can move together with no setup run in between.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
### Risk

Finding: `_resolve_pins` loops `for _i in 0 1`, so the darwin slots would never be checked or
written while `_FOR_VER` moves; the next bump would fail the sha256 check on every Mac. The cited
`_TFLINT_URL` precedent is not bats-only (read unconditionally at `lib/macos.sh:325`).
Assumption: Mac pushes resolve `gitleaks` from a `PATH` containing `/usr/local/bin`; GUI and
launchd clients do not.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
### Round 2 (reviewed at `b58e04d9`)

#### Goal-Fit

Finding: Worth building; every mechanism has a consumer. The per-version layout protects only
machines that already hold the old version: one `GITLEAKS_VER` slot means a machine first set up
during a re-pin window gets only the new version and repos still on the old pin block it. V4 could
pass through the `PATH` fallback. Revised: Decision 6 (bounded rollout, operator), V4 now checks
`command -v gitleaks` is empty and the pinned path exists.
Assumption: no pushing machine is first set up between a bump and the last of the nine re-pins.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
#### Ergonomics

Finding: same first-setup gap as Goal-Fit. Secondary: the failure remedy named no update mode
(`--brew-only` silently skips the section). Revised: Decision 6; R11's warning names the modes.
Assumption: every pushing machine already holds the old version when a new one ships.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
#### Risk

Finding: V3 and the R6 test could not pass: `_resolve_pins` refuses a changed digest at an
unchanged version without `--accept-changed` (`scripts/refresh-sha256-pins.sh:159`). Secondary:
`setup_env.sh` sources `lib/constants.sh` before setup or update pulls dotfiles, so a bump needs two
runs and the first reports OK. Revised: `--accept-changed` in R6, V3 and Design 7, with a refusal
case; R15 says to pull first; Decision 7 and R17 add a stale-checkout warning.
Assumption: the dotfiles checkout is at the bumped master before setup or update runs.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
### Round 3, scoped Risk (reviewed at `b4045567`)

Finding: The stale-checkout test could not reach its mismatch branch: `DOTFILES_REPO_ROOT` is
readonly (`lib/constants.sh:311-313`) and tests source the real file. A comparison that kept the
quotes of `GITLEAKS_VER="8.30.1"` would warn on every run. Revised: bats-only
`_GITLEAKS_CONSTANTS_FILE` seam (R16), the value is the text between the quotes (R17), and the
no-warning fixture copies the real line verbatim. Not raised: a run from a checkout other than
`${PERSONAL_GITREPOS}/dotfiles` never warns (a false negative, not a false warning).
Assumption: every pushing machine runs `setup_env.sh` from `${PERSONAL_GITREPOS}/dotfiles`.
Disposition: Addressed — the spec was revised in response (operator: "All Addressed", 2026-12-16)
Stopping Step 8 here: round 3's findings sit in the test apparatus, and the design shrank from
round 2 to round 3 (one seam added, no mechanism).

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

## External Review

### Round 1 (reviewed at `6cbcc5a8`)

Report: [round1.md](2026-12-16-gitleaks-fleet-install-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | Design 7 end-to-end case uses a test-local curl shim copying the fixture tarball, as `release_binary.bats` does | unjudged | accepted as fixed (operator: "All Addressed", 2026-12-16) |
| F1.2 | Fixed | Operator chose the WARN row (2026-12-16): R7 and R17 return 2 when the stale check fired and the install succeeded; R12 maps it to WARN; R11 warns on rc 1 only; two tests added | unjudged | accepted as fixed (operator: "All Addressed", 2026-12-16) |
| F1.3 | Fixed | Design 4 step 3 and R7 take the second field of `_release_asset_sha` | unjudged | accepted as fixed (operator: "All Addressed", 2026-12-16) |
| F1.4 | Fixed | Design 7 lists `release_asset_pins.bats` counts and the `refresh_sha256_pins.bats` gitleaks fixtures as changing in the same PR | unjudged | accepted as fixed (operator: "All Addressed", 2026-12-16) |
| F1.5 | Fixed | Residual added: darwin-amd64 unmeasured until an Intel or work Mac runs setup | unjudged | accepted as fixed (operator: "All Addressed", 2026-12-16) |

Stopped: reviewer recommended stopping in round 1

## Amendments

- finding R17 (2026-12-17, reviewer both): DIFFERS — Edge only: for a present line GITLEAKS_VER="" the spec's on-disk version is the empty string, which differs from the loaded version and so must warn and return 2, but the code's `-n ${_disk}` guard treats it as absent and stays silent; every other case (first matching line via sed|head -n1, exact warning text, loaded version still installed, rc 2 on success, silent on match/missing file/missing line) matches.
- R17 -> `install_gitleaks` takes the on-disk version as the text between the double quotes of the first line matching `^GITLEAKS_VER="[^"]*"$` in `${DOTFILES_REPO_ROOT}/lib/constants.sh`; when that text is non-empty and differs from the loaded `GITLEAKS_VER`, it prints the warning `gitleaks: lib/constants.sh now pins <disk>, but this run loaded <loaded>; re-run setup to install <disk>`, still installs the loaded version, and returns 2 if that install succeeds; when they match, the value is empty, or the file or line is absent, it prints no such warning. — an empty pin is not a version to install, so a warning naming "" would only mislead; both reviewers judged every other R17 behaviour met, and no real constants file carries an empty pin.

## Spec alignment (2026-12-17)

- spec: docs/superpowers/specs/2026-12-16-gitleaks-fleet-install-design.md
- anchor: 6fe628764939f6ec7423f8dbacb8496d2d80b363
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R17 | both | DIFFERS | Edge only: for a present line GITLEAKS_VER="" the spec's on-disk version is the empty string, which differs from the loaded version and so must warn and return 2, but the code's `-n ${_disk}` guard treats it as absent and stays silent; every other case (first matching line via sed\|head -n1, exact warning text, loaded version still installed, rc 2 on success, silent on match/missing file/missing line) matches. | - R17 -> `install_gitleaks` takes the on-disk version as the text between the double quotes of the first line matching `^GITLEAKS_VER="[^"]*"$` in `${DOTFILES_REPO_ROOT}/lib/constants.sh`; when that text is non-empty and differs from the loaded `GITLEAKS_VER`, it prints the warning `gitleaks: lib/constants.sh now pins <disk>, but this run loaded <loaded>; re-run setup to install <disk>`, still installs the loaded version, and returns 2 if that install succeeds; when they match, the value is empty, or the file or line is absent, it prints no such warning. — an empty pin is not a version to install, so a warning naming "" would only mislead; both reviewers judged every other R17 behaviour met, and no real constants file carries an empty pin. |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
