# Rex dmg verification, diskutil mount, and backlog fixes Implementation Plan

> **Status: DONE** — merged as dotfiles#564 (34bb4d3a, 2026-12-22).

spec: docs/superpowers/specs/2026-12-21-rex-dmg-and-backlog-fixes-design.md

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Verify the Rex dmg before mounting it, mount and detach it with `diskutil` bound to this run's mountpoint, skip Rex below macOS 15, and fix the uv remedy text, the doubled rex doctor prefix, the unused `com` alias and the missing `known_hosts_fleet` doctor check.

**Architecture:** All Rex changes live in `_install_macos_rex`/`_rex_macos_stage` (`lib/macos.sh`) and are tested through `_REX_*` seams with argv-logging stubs in `tests/setup_env/macos.bats` (`_rex_mac_env`). The one-liners touch `lib/helpers.sh`, `lib/workflows.sh` and five gitconfig files.

**Tech Stack:** bash 5, bats-core, shellcheck.

## Global Constraints

- dmg requirement, exact: `anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"` (no `identifier`).
- dmg notarization call, exact argv: `-a -t open --context context:primary-signature <dir>/Rex.dmg`.
- Attach argv, exact: `image attach -readOnly -nobrowse -mountPoint <mnt> <dir>/Rex.dmg` (single dash).
- Seams honoured only under bats via `_bats_seam`: `_REX_DISKUTIL_BIN` (default `/usr/sbin/diskutil`), `_REX_PLUTIL_BIN` (`/usr/bin/plutil`), `_REX_SW_VERS_BIN` (`/usr/bin/sw_vers`). `_REX_HDIUTIL_BIN` is removed.
- No sudo in the Rex path (N2). No macOS-version branch for the mount (N3). No eject/unmount/force against a disk not bound to `<mnt>` and reported `Disk Image` (N4). Floor stays hard-coded 15 (N5).
- Warning strings are copied verbatim from the spec's R1-R6.
- Gates: each task runs `make lint` plus the bats files it touches. `make test` exceeds the 600 s Bash cap here, so the orchestrator runs `make test` once after Task 4, before Task 5.

## Verification

- Session gate: `make test` exits 0 after Task 4 (orchestrator, run detached and polled).
- `git grep -n "brew_install'" -- ':!docs'` prints nothing; `git grep -n hdiutil lib/macos.sh` prints nothing; `git grep -n 'com = ' .gitconfig_*` prints nothing.
- Spec V1/V2 on the studio and ratna in Phase 3 (V1 needs operator consent: it moves `/Applications/Rex.app` aside). V3 measured at spec time.

---

### Task 1: Rex version gate and dmg verification before mount

```yaml-task
id: 1
description: Gate Rex on macOS 15 via sw_vers and verify the dmg with codesign and spctl before hdiutil attach
role: executor
model: sonnet
tdd: required
requirements: [R1, R5, R10]
acceptance:
  - cmd: bats --jobs 12 tests/setup_env/macos.bats
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/macos.sh, tests/setup_env/macos.bats]
depends_on: []
```

**Harness first (`_rex_mac_env`, `tests/setup_env/macos.bats:502`).** The `codesign` stub accepts only `$REX_STUB_REQ` today; make it accept `-R=<app req>` when its last argument does not end in `.dmg`, and `-R=<dmg req>` (`REX_STUB_DMG_REQ`, default the Global Constraints string) when it does. The `spctl` stub accepts `-a -t exec <path>` for non-dmg paths and exactly `-a -t open --context context:primary-signature <path>.dmg` for dmg paths. Add knobs `REX_STUB_DMG_CODESIGN_FAIL`, `REX_STUB_DMG_SPCTL_FAIL`. Add `_rex_stub sw_vers 'printf "%s\n" "${REX_STUB_OS:-27.2.1}"'` and export `_REX_SW_VERS_BIN`. Keep the existing `REX_STUB_CODESIGN_REJECT_CALL`/`SPCTL_REJECT_CALL` counters counting app calls only, so existing tests keep their meaning; update count assertions (`-eq 2` → dmg call plus two app calls) where they now see three.

**Red tests (one at a time):**

- Success path: `grep -n` order in `$REX_CALLS`: dmg `codesign --verify --strict -R=<dmg req> .../Rex.dmg`, then `spctl -a -t open --context context:primary-signature .../Rex.dmg`, then `hdiutil attach`.
- dmg codesign fails: output contains `rex: code signature check failed for the disk image; nothing installed`, no `spctl` and no `hdiutil attach` line, rc 1.
- dmg spctl fails: exact spctl warning, dmg codesign and spctl lines present, no `hdiutil attach`, rc 1.
- `REX_STUB_OS=13.7.8`: `[INFO]` line `rex: Rex needs macOS 15.0 or later and this Mac runs 13.7.8; not installed`, rc 0, no `curl` line.
- `REX_STUB_OS=garbage`: `rex: could not read the macOS version ('garbage'); nothing installed`, rc 1, no `curl` line.
- Guard (passes on master too, label it so in the test name): `Rex.app` present with `REX_STUB_OS=13.7.8` → rc 0, no `sw_vers` line.

**Implement** per spec Design §1 "Version gate" and "Verify the image before mounting"; the gate sits after the present-check and before the writability check; below-15 uses `log_info`.

**Interfaces:** Produces `_rex_mac_env` stubs `sw_vers`, dmg-aware `codesign`/`spctl` for Task 2.

### Task 2: Mount with diskutil, mountpoint-bound cleanup

```yaml-task
id: 2
description: Replace hdiutil attach/detach with diskutil image attach and a cleanup bound to the mountpoint via ParentWholeDisk and BusProtocol
role: executor
model: sonnet
tdd: required
requirements: [R2, R3, R4, R10]
acceptance:
  - cmd: bats --jobs 12 tests/setup_env/macos.bats
    exit_code: 0
  - cmd: make lint
    exit_code: 0
  - cmd: '! git grep -n hdiutil lib/macos.sh'
    exit_code: 0
max_retries: 3
files_touched: [lib/macos.sh, tests/setup_env/macos.bats]
depends_on: [1]
```

**Harness.** Replace the `hdiutil` stub with `diskutil` and `plutil` stubs; export `_REX_DISKUTIL_BIN`, `_REX_PLUTIL_BIN`; drop `_REX_HDIUTIL_BIN`. `diskutil`:

- `image attach ... -mountPoint <m> <dmg>`: fail with rc 64 if `<m>` does not exist (macOS 13 behaviour); `REX_STUB_ATTACH_FAIL` → rc 1; else create `<m>/Rex.app/Contents/Info` and a marker `<m>/.mounted`.
- `info <path>`: rc 0 iff `<path>/.mounted` exists. `info -plist <path>`: print `PATH=<path>` (one line) so `plutil` can answer per input path.
- `eject /dev/<d>`: `REX_STUB_EJECT_FAIL=first` fails the first call, `all` fails every call; on success remove the `.mounted` marker and the mount's contents.
- `unmountDisk force /dev/<d>`: log only.
  `plutil -extract <key> raw -`: read stdin; for a `PATH=<mnt>` input answer `ParentWholeDisk` with `${REX_STUB_DISK:-disk9}`; for `PATH=/dev/<d>` answer `BusProtocol` with `${REX_STUB_BUS:-Disk Image}`; anything else rc 1. Update `_assert_rex_failed_clean` to assert no leftover mount instead of `^hdiutil detach`.

**Red tests (replace the hdiutil-specific ones):**

- Success: `diskutil image attach -readOnly -nobrowse -mountPoint <mnt> <dir>/Rex.dmg` logged with `<mnt>` existing at call time; `eject /dev/disk9` logged; temp dir empty.
- `mkdir <mnt>` fails (make `<dir>/mnt` a pre-existing file via a `REX_STUB_MKDIR_BLOCK` knob in the curl stub that writes `$(dirname out)/mnt` as a file): `rex: could not create the mount point <mnt>; nothing installed`, no `image attach`, rc 1.
- Busy (`REX_STUB_EJECT_FAIL=first`): `unmountDisk force /dev/disk9` then `eject /dev/disk9`, in that order.
- Still mounted (`REX_STUB_EJECT_FAIL=all`): R4 detach warning naming `/dev/disk9`, temp dir kept.
- `REX_STUB_BUS=PCI-Express`, `REX_STUB_DISK=` (empty), `REX_STUB_DISK=disk9s1`: no `eject`/`unmountDisk` line, R4 not-identifiable warning, temp dir kept.
- Attach fails: log holds `diskutil info <mnt>`, no `eject`, temp dir removed.

**Implement** per spec Design §1 "Mount with diskutil" and "Cleanup". Update the function header comments' seam lists.

### Task 3: uv remedy text, rex doctor prefix, known_hosts_fleet doctor check

```yaml-task
id: 3
description: Fix both brew_install remedy strings, strip the doubled rex prefix in doctor, and add known_hosts_fleet to the doctor symlink list
role: executor
model: sonnet
tdd: required
requirements: [R6, R7, R8, R10]
acceptance:
  - cmd: bats --jobs 12 tests/setup_env/developer.bats tests/setup_env/linux_ubuntu.bats tests/setup_env/unit.bats
    exit_code: 0
  - cmd: bats --jobs 12 tests/setup_env/workflows.bats
    exit_code: 0
  - cmd: make lint
    exit_code: 0
  - cmd: '! git grep -n "brew_install''" -- lib setup_env.sh scripts'
    exit_code: 0
max_retries: 3
files_touched: [lib/helpers.sh, lib/workflows.sh, tests/setup_env/developer.bats, tests/setup_env/workflows.bats, tests/setup_env/linux_ubuntu.bats, tests/setup_env/unit.bats]
depends_on: []
parallel_group: oneliners
```

- `tests/setup_env/developer.bats:1222` test: assert `_out` contains `uv not found — run 'brew install uv' (Homebrew or linuxbrew), or set UV_BIN` and not `brew_install`. Then change `lib/helpers.sh:268`.
- `tests/setup_env/workflows.bats:4719` test: add assertions that `output` contains `uv not installed — run 'brew install uv'` and not `brew_install`. Then change `lib/workflows.sh:1268`.
- `tests/setup_env/linux_ubuntu.bats` stale-server doctor test: add `[[ "$output" == *"rex: the running"* ]]` and `[[ "$output" != *"rex: rex:"* ]]`. Then pass `"${_w#rex: }"` in `_doctor_check_rex_server`.
- `tests/setup_env/unit.bats:1585` pass test: also create `.ssh/known_hosts_fleet` link; new test "fails naming ~/.ssh/known_hosts_fleet when only it is missing", copying the `~/.zshenv` test at `:1624`. Then add the `_checks` entry after `~/.ssh/config`.

Wave gate is scoped; the orchestrator runs `make test` after Task 4.

### Task 4: Delete the com alias

```yaml-task
id: 4
description: Remove alias.com from the five gitconfig files and pin its absence with a bats test
role: executor
model: sonnet
tdd: required
requirements: [R9, R10]
acceptance:
  - cmd: bats --jobs 12 tests/gitconfig_aliases.bats
    exit_code: 0
    stdout_match: 'ok 1 '
  - cmd: make check-bats-manifest
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [.gitconfig_linux, .gitconfig_linux_gitlab, .gitconfig_mac, .gitconfig_mac_gitlab, .gitconfig_windows, tests/gitconfig_aliases.bats, tests/bats-files.txt]
depends_on: []
parallel_group: oneliners
```

New `tests/gitconfig_aliases.bats` (load `helpers/common` as `tests/ssh_config.bats` does): for each of the five files, `run git config --file "${REPO_ROOT}/<f>" --get alias.com` → `[ "$status" -eq 1 ]`, and `git config --file <f> --list > /dev/null` exits 0 (still parses). Red first, then delete the `com = ...` line in each file. Regenerate the manifest: `git ls-files '*.bats' | LC_ALL=C sort > tests/bats-files.txt` after `git add` of the new file.

### Task 5: Docs and backlog

```yaml-task
id: 5
description: Remove the six closed backlog rows and mark the plan row (docs-only, no behaviour change)
role: executor
model: haiku
tdd: not-applicable
acceptance:
  - cmd: '! grep -q "mounts the dmg before checking its signature" docs/superpowers/README.md'
    exit_code: 0
  - cmd: 'grep -q "rex-dmg-and-backlog-fixes" docs/superpowers/README.md'
    exit_code: 0
max_retries: 2
files_touched: [docs/superpowers/README.md]
depends_on: [2, 3, 4]
```

Delete the Backlog rows titled: "Rex's macOS installer mounts its dmg with deprecated `hdiutil attach`", "Rex's macOS installer mounts the dmg before checking its signature", "`resolve_uv`'s error names a workflow type that does not exist", "Rex doctor warning prints its prefix twice", "Git `com` alias passes `$1` to `git checkout` unquoted", "doctor does not check the `known_hosts_fleet` link". Change the plan index row `rex-dmg-and-backlog-fixes (plan pending)` to link `[rex-dmg-and-backlog-fixes](plans/2026-12-21-rex-dmg-and-backlog-fixes.md)` with status `In progress`.

**Orchestrator, after merge:** the `docs` skill updates ai-config `docs/knowledge/dotfiles-test-seams.md` (line ~1173, macOS Rex seams: `_REX_HDIUTIL_BIN` → `_REX_DISKUTIL_BIN`, add `_REX_PLUTIL_BIN`, `_REX_SW_VERS_BIN`, dmg-aware stubs), after messaging the ai-config session.

## Non-goal check

Reviewer output (`nongoal.json`, 2026-12-21): `{"N1": {"verdict": "CLEAR"}, "N2": {"verdict": "CLEAR"}, "N3": {"verdict": "CLEAR"}, "N4": {"verdict": "CLEAR"}, "N5": {"verdict": "CLEAR"}}`. No CONFLICT or UNCLEAR, so no plan revision or amendment. Reviewer note, kept as guidance for Task 2: the `unmountDisk force` retry targets the same disk the `ParentWholeDisk`/`BusProtocol` check already approved; no second check is required.
