# Rex dmg verification, diskutil mount, and four backlog fixes

- **Date:** 2026-12-21
- **Status:** Approved
- **Approved:** 2026-12-21
- **Backlog rows closed:** P2 bugs and security — "Rex's macOS installer mounts the dmg before
  checking its signature", "Rex's macOS installer mounts its dmg with deprecated `hdiutil attach`",
  "`resolve_uv`'s error names a workflow type that does not exist", "Rex doctor warning prints its
  prefix twice", "Git `com` alias passes `$1` to `git checkout` unquoted"; P2 features — "doctor
  does not check the `known_hosts_fleet` link".

## Problem

Seven independent defects, bundled because each is small and none depends on another.

1. `_rex_macos_stage` (`lib/macos.sh:218`) runs `hdiutil attach` on the downloaded `Rex.dmg`
   before any signature check. Only the `Rex.app` inside the mounted image is verified, so a
   tampered image reaches the disk-image parser unverified.
2. The same function and the cleanup in `_install_macos_rex` use `hdiutil attach`/`detach`, which
   macOS 27 deprecates; a run that installs Rex prints
   `hdiutil: WARNING: 'hdiutil attach -readonly -nobrowse -mountpoint ...' is deprecated.` and the
   matching `detach` warning on stderr. That is at most once per Mac: `_install_macos_rex` returns
   0 before any `hdiutil` call when `Rex.app` exists (`lib/macos.sh:270-272`), and Sparkle owns
   updates. Today the path is reached only by reception (macOS version unmeasured) and by a
   rebuilt Mac; the switch is made now so the first such run does not depend on a deprecated
   tool.
3. `_install_macos_rex` runs on every `HAS_DEVTOOLS` Mac, including ratna (macOS 13.7.8), while
   Rex.app declares `LSMinimumSystemVersion` 15.0.
4. `resolve_uv` (`lib/helpers.sh:268`) tells the operator to run `setup_env.sh -t brew_install`,
   and `-t update`'s pip section repeats it in its skip line (`lib/workflows.sh:1268`,
   `uv not installed — run 'setup_env.sh -t brew_install'`); `git grep -n "brew_install'"` outside
   `docs/` finds exactly these two. `-t` accepts no such type. `make install-pinned-uv` is not a usable remedy either: it installs
   to `~/.local/share/dotfiles/pinned/uv-<ver>/` (`lib/helpers.sh:612`), which is neither on
   `PATH` nor in `UV_FALLBACK_PATHS` (`/opt/homebrew/bin/uv /home/linuxbrew/.linuxbrew/bin/uv
/usr/local/bin/uv`).
5. `_doctor_check_rex_server` (`lib/helpers.sh:1545`) passes `_rex_server_stale_warning`, whose
   text already starts `rex: `, to `doctor_warn "rex"` (which prints `"$1: "` itself), so doctor
   prints `rex: rex: the running Rex server ...`.
6. `alias.com` in `.gitconfig_linux`, `.gitconfig_linux_gitlab`, `.gitconfig_mac`,
   `.gitconfig_mac_gitlab` and `.gitconfig_windows` is
   `!git checkout $1 && git fetch && git pull origin main :`. `$1` is unquoted (word-split and
   glob-expanded: `git com "-b x"` creates branch `x`), git's appended `"$@"` makes the pull
   `git pull origin main : <branch>` (rc 0, but it fetches `<branch>` too and can octopus-merge
   once it diverges from `main`), and it always pulls `main`, which five of the ten fleet repos do
   not have. Quoting `$1` breaks bare `git com` (`fatal: empty string is not a valid pathspec`),
   which works today. Shell histories show one use ever: `git com main` on the studio, 2022-07-20,
   in 10383 lines; 0 on `claude`, laptop-1 (4875 lines), ratna and workstation.
7. `_doctor_check_symlinks` (`lib/helpers.sh:904`) does not list `~/.ssh/known_hosts_fleet`,
   which `setup_user` links (`lib/helpers.sh:2659`) and every `Host` block's
   `UserKnownHostsFile` reads; a missing link shows nothing in doctor and first surfaces as
   `Host key verification failed`.

## Measurements (2026-12-21)

All on the real hosts named, over `ssh`.

| Measurement                                                                                                                                                                          | ratna (13.7.8)                                                | studio (27.2.1)                    | laptop-1 (27.3) |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------- | ---------------------------------- | --------------- |
| `diskutil image attach -readOnly -nobrowse -mountPoint <existing dir> <dmg>`                                                                                                         | rc 0, mounted, read-only, empty stderr                        | same                               | same            |
| same, mountpoint directory absent                                                                                                                                                    | rc 64, `Mount point ... doesn't exist`                        | rc 0 (creates it)                  | —               |
| `--readOnly --nobrowse --mountPoint` (double dash)                                                                                                                                   | rc 64                                                         | rc 0                               | —               |
| `diskutil info <plain, unmounted dir>`                                                                                                                                               | rc 1                                                          | rc 1                               | —               |
| `diskutil info -plist <mnt>` after attach → `ParentWholeDisk`                                                                                                                        | `disk3`                                                       | `disk4`                            | —               |
| `diskutil info -plist /dev/<that disk>` → `BusProtocol`                                                                                                                              | `Disk Image`                                                  | `Disk Image`                       | —               |
| `plutil -extract <key> raw -`                                                                                                                                                        | works                                                         | works                              | —               |
| `diskutil eject /dev/<disk>` (idle), then `diskutil info <mnt>`                                                                                                                      | rc 0, then rc 1                                               | rc 0, then rc 1                    | —               |
| `diskutil eject /dev/<disk>` with a process cwd inside the volume                                                                                                                    | rc 1                                                          | rc 1                               | —               |
| then `diskutil unmountDisk force <dev>`, `diskutil eject <dev>`, `diskutil info <dev>`                                                                                               | rc 0, rc 0, rc 1                                              | rc 0, rc 0, rc 1                   | —               |
| `diskutil unmount force <mnt>` alone                                                                                                                                                 | `/dev/disk3` stays attached                                   | `/dev/disk4` stays attached        | —               |
| `diskutil info` on a subdirectory of a mounted image, on the temp root, on `$HOME`, on a missing path                                                                                | rc 1, rc 1, rc 1, rc 1 (only the exact mountpoint gives rc 0) | same                               | —               |
| `mktemp -d "${TMPDIR}/rex-probe.XXXXXXXX"` (`TMPDIR` ends in `/`, `/var` → `/private/var`), attach at `<that>/mnt`, then `diskutil info <that>/mnt` with the un-normalised `//` path | rc 0; mount table shows `/private/var/.../T/rex-probe.*/mnt`  | same                               | —               |
| `/Applications/Rex.app` present                                                                                                                                                      | no                                                            | yes, `LSMinimumSystemVersion` 15.0 | yes             |

Population: one throwaway 2 MB HFS+ image per host (`hdiutil create`) for every `diskutil` row
above. macOS 14, 15 and 26 were not measured; the single-dash form and the plist keys are
inferred to hold there from their presence on both 13 and 27, and V1 measures the real path on
27 only.

Real `latest.dmg` from `https://blob.superlogical.com/download/rex-app/preview/latest.dmg`:

- studio and laptop-1: `hdiutil imageinfo` `Format: ULMO`, GUID scheme; attach stdout is
  `/dev/disk4 GUID_partition_scheme` then `/dev/disk4s1 Apple_HFS <mnt>`; `ParentWholeDisk` of
  `<mnt>` is `disk4`; `diskutil eject /dev/disk4` leaves no device and `diskutil info <mnt>` rc 1.
- studio only: `codesign --verify --strict '-R=anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"' Rex.dmg`
  → rc 0; `codesign -dv` shows `Format=disk image`, `TeamIdentifier=AG92C3PT77`,
  `Identifier=Rex-preview-universal-82a42d0bd577` (build-specific, so the requirement omits
  `identifier`); `spctl -a -t open --context context:primary-signature -vv Rex.dmg` →
  `accepted`, `source=Notarized Developer ID`, rc 0; one byte appended → codesign rc 1
  `code object is not signed at all`; four bytes overwritten at offset 100000 → codesign rc 1
  `invalid signature (code or signature have been modified)`; `xcrun stapler validate Rex.dmg`
  → `The validate action worked!` (ticket stapled, so the spctl check does not need the network).
- laptop-1: `spctl --status` `assessments enabled`; the same `spctl` call → `accepted`,
  `Notarized Developer ID`, rc 0; the same `codesign` call → rc 0.

## Design

### 1. Rex installer (`lib/macos.sh`)

**Version gate.** In `_install_macos_rex`, after the existing "`Rex.app` already present → return
0" check and before the writability check, read `"${_sw_vers}" -productVersion` (seam
`_REX_SW_VERS_BIN`, default `/usr/bin/sw_vers`). Take the major as the text before the first
`.`. If it is not all digits, `log_warn`
`rex: could not read the macOS version ('<raw>'); nothing installed` and return 1. If it is
below 15, `log_info` `rex: Rex needs macOS 15.0 or later and this Mac runs <raw>; not installed`
and return 0 (a skip is not a failure, so the caller's `install failed` warning does not fire,
and the line is informational because the operator cannot act on it).

**Verify the image before mounting.** In `_rex_macos_stage`, after the download and before any
mount, run on `${_dir}/Rex.dmg`:

1. `"${_codesign}" --verify --strict "-R=${_dmg_req}" "${_dir}/Rex.dmg"` with
   `_dmg_req='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"'`; on failure
   warn `rex: code signature check failed for the disk image; nothing installed`, return 1.
2. `"${_spctl}" -a -t open --context context:primary-signature "${_dir}/Rex.dmg"`; on failure warn
   `rex: notarization check (spctl) failed for the disk image; nothing installed`, return 1.

**Mount with `diskutil`.** `mkdir "${_mnt}"` (failure: warn
`rex: could not create the mount point ${_mnt}; nothing installed`, return 1), then
`"${_diskutil}" image attach -readOnly -nobrowse -mountPoint "${_mnt}" "${_dir}/Rex.dmg"` with
stdin from `/dev/null` and stdout to `/dev/null`. Seam `_REX_DISKUTIL_BIN`, default
`/usr/sbin/diskutil`, replaces `_REX_HDIUTIL_BIN`, which is removed; seam `_REX_PLUTIL_BIN`,
default `/usr/bin/plutil`. A non-zero attach warns
`rex: could not mount the disk image; nothing installed`, return 1. Attach's stdout is not parsed.

**Cleanup** (in `_install_macos_rex`, replacing the `hdiutil detach` block). The device is bound
to this run's mountpoint, never read from text:

1. If `"${_diskutil}" info "${_mnt}"` exits non-zero, nothing is mounted there: `rm -rf "${_dir}"`.
2. Otherwise read `_disk` = `ParentWholeDisk` from `"${_diskutil}" info -plist "${_mnt}"` via
   `"${_plutil}" -extract ParentWholeDisk raw -`, and `BusProtocol` from
   `"${_diskutil}" info -plist "/dev/${_disk}"` the same way. If `_disk` does not match
   `^disk[0-9]+$` or `BusProtocol` is not exactly `Disk Image`, run no eject: warn
   `rex: ${_mnt} is still mounted and is not a disk image this run can identify; left it and ${_dir} in place`
   and stop.
3. Otherwise `"${_diskutil}" eject "/dev/${_disk}"`; if that fails,
   `"${_diskutil}" unmountDisk force "/dev/${_disk}"` then `"${_diskutil}" eject "/dev/${_disk}"`.
4. Re-run step 1's check: non-zero → `rm -rf "${_dir}"`; zero → warn
   `rex: could not detach the disk image /dev/${_disk}; left it and ${_dir} in place (run: diskutil unmountDisk force /dev/${_disk} && diskutil eject /dev/${_disk})`.

All `diskutil` and `plutil` output in cleanup goes to `/dev/null` except the two plist reads.
The staging-copy removal, the two `Rex.app` verifications, `ditto`, and the rename are unchanged.

### 2. uv remedy text (`lib/helpers.sh`, `lib/workflows.sh`)

`resolve_uv`: `log_error "uv not found — run 'brew install uv' (Homebrew or linuxbrew), or set UV_BIN"`.
`-t update` pip skip (`lib/workflows.sh:1268`): `_update_skip "pip" "uv not installed — run 'brew install uv'"`.
`brew install uv` lands in `/opt/homebrew/bin/uv` or `/home/linuxbrew/.linuxbrew/bin/uv`, both in
`UV_FALLBACK_PATHS`.

### 3. Rex doctor prefix (`lib/helpers.sh`)

`_doctor_check_rex_server` captures the warning and passes `"${_w#rex: }"` to `doctor_warn "rex"`.
`_rex_server_stale_warning` is unchanged.

### 4. `com` alias (five gitconfig files)

Delete the `com = ...` line from all five files. No replacement.

### 5. Doctor symlink list (`lib/helpers.sh`)

Add `"~/.ssh/known_hosts_fleet  ${HOME}/.ssh/known_hosts_fleet"` to `_checks` in
`_doctor_check_symlinks`, after `~/.ssh/config`.

## Testing

The existing Rex harness (`tests/setup_env/macos.bats`, around lines 528-532) stubs `codesign` to
accept only the app requirement and `spctl` to accept only `-a -t exec`, so every existing Rex test
goes red at the new dmg check: the harness is rewritten first, before the per-behaviour tests. The
`diskutil info -plist` stub echoes the path it was given into its output and the `plutil` stub
answers per path read from stdin, so reading `BusProtocol` from the `<mnt>` plist instead of the
`/dev/<disk>` plist fails a test.

Bats, red first, one behaviour per test. Rex tests run through the `_REX_*` seams with
argv-recording stubs in `tests/stubs/` (one shared calls log, one line per call, the stub name
then its arguments), never a real `diskutil`, `plutil`, `codesign`, `spctl` or `sw_vers`.

- Success path, positive control: the calls log holds, in this order, `codesign --verify --strict
-R=anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" <dir>/Rex.dmg`, `spctl -a
-t open --context context:primary-signature <dir>/Rex.dmg`, `diskutil image attach -readOnly
-nobrowse -mountPoint <mnt> <dir>/Rex.dmg`; `<mnt>` existed when attach ran; rc 0; `Rex.app`
  installed.
- dmg codesign fails: output has the exact R1 codesign warning, the log holds the dmg codesign
  call and no `spctl` or `image attach` call, rc 1.
- dmg spctl fails: exact R1 spctl warning, the log holds the dmg codesign and spctl calls and no
  `image attach`, rc 1.
- `sw_vers` `13.7.8`: the R5 info line, rc 0, no curl call. `garbage`: the R5 warning, rc 1, no
  curl call. Regression guard (passes on master too, so outside R10's red-first count):
  `Rex.app` present on `13.7.8`: rc 0, no `sw_vers` call.
- Cleanup, mounted image: `info <mnt>` rc 0 then 1, `ParentWholeDisk` `disk9`, `BusProtocol`
  `Disk Image`: log holds `eject /dev/disk9`, temp dir removed.
- Busy: first eject fails: log holds `unmountDisk force /dev/disk9` then `eject /dev/disk9`.
- Still mounted after eject: the R4 detach warning naming `/dev/disk9`, temp dir kept.
- Not a disk image (`BusProtocol` `PCI-Express`), `ParentWholeDisk` empty, or `ParentWholeDisk`
  `disk9s1` (fails `^disk[0-9]+$`): no `eject` or
  `unmountDisk` call, the R4 not-identifiable warning, temp dir kept.
- `mkdir <mnt>` fails: the R2 mount-point warning, no `image attach` call, rc 1.
- Nothing mounted (`info <mnt>` rc 1, e.g. attach failed): the log holds `diskutil info <mnt>`,
  no `eject` call, temp dir removed.
- doctor: stale Rex server output contains `rex: the running` and not `rex: rex:`.
- `resolve_uv` not-found message is exactly the R6 string; the `-t update` pip skip line with no
  uv contains `brew install uv` and not `brew_install`.
- doctor symlinks: `~/.ssh/known_hosts_fleet` PASS when linked, FAIL `symlink missing` when absent.
- No `alias.com` in any of the five files (`git config --file <f> --get alias.com` exits 1 for
  each, and each file still parses).

## Requirements

- **R1.** `[rex]` `_rex_macos_stage` runs `codesign --verify --strict '-R=anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"' <dir>/Rex.dmg` and then `spctl -a -t open --context context:primary-signature <dir>/Rex.dmg` before any attach; either failing returns 1 with no attach call, warning `rex: code signature check failed for the disk image; nothing installed` or `rex: notarization check (spctl) failed for the disk image; nothing installed` respectively.
- **R2.** `[rex]` The image is mounted with `diskutil image attach -readOnly -nobrowse -mountPoint <mnt> <dir>/Rex.dmg` after `mkdir <mnt>` (a failed `mkdir` warns `rex: could not create the mount point <mnt>; nothing installed`, returns 1, and runs no attach); attach's stdout is not parsed; no `hdiutil` call remains in `lib/macos.sh`; the seam `_REX_HDIUTIL_BIN` is replaced by `_REX_DISKUTIL_BIN` (default `/usr/sbin/diskutil`) and `_REX_PLUTIL_BIN` (default `/usr/bin/plutil`) is added.
- **R3.** `[rex]` Cleanup removes the temp dir without any eject when `diskutil info <mnt>` exits non-zero; otherwise it takes the disk from `ParentWholeDisk` of `diskutil info -plist <mnt>` and runs `diskutil eject /dev/<disk>`, and on failure `diskutil unmountDisk force /dev/<disk>` then `diskutil eject /dev/<disk>`, only when that disk matches `^disk[0-9]+$` and its `diskutil info -plist` `BusProtocol` is exactly `Disk Image`.
- **R4.** `[rex]` A mounted `<mnt>` whose disk fails the R3 identity check gets no eject and warns `rex: <mnt> is still mounted and is not a disk image this run can identify; left it and <dir> in place`; a `<mnt>` still mounted after the R3 ejects warns `rex: could not detach the disk image /dev/<disk>; left it and <dir> in place (run: diskutil unmountDisk force /dev/<disk> && diskutil eject /dev/<disk>)`; in both cases the temp dir is kept.
- **R5.** `[rex]` With no `Rex.app` present, a macOS major below 15 (from `sw_vers -productVersion`, seam `_REX_SW_VERS_BIN`) logs at info level `rex: Rex needs macOS 15.0 or later and this Mac runs <version>; not installed` and returns 0 without downloading; a non-numeric major warns `rex: could not read the macOS version ('<raw>'); nothing installed` and returns 1 without downloading; a present `Rex.app` returns 0 before the version is read.
- **R6.** `[uv]` `resolve_uv`'s not-found error is `uv not found — run 'brew install uv' (Homebrew or linuxbrew), or set UV_BIN`, and the `-t update` pip skip line (`lib/workflows.sh`) is `uv not installed — run 'brew install uv'`; no `brew_install'` remains outside `docs/`.
- **R7.** `[doctor]` `_doctor_check_rex_server` passes the stale warning to `doctor_warn "rex"` with its leading `rex: ` removed, so doctor prints `rex: ` once.
- **R8.** `[doctor]` `_doctor_check_symlinks` checks `~/.ssh/known_hosts_fleet` the same way it checks `~/.ssh/config`.
- **R9.** `[git]` `.gitconfig_linux`, `.gitconfig_linux_gitlab`, `.gitconfig_mac`, `.gitconfig_mac_gitlab` and `.gitconfig_windows` define no `alias.com`.
- **R10.** `[tests]` Each of R1-R9 has a bats test that fails against master's code (regression guards that pass on master are extra and named as such); the Rex success-path test asserts the argv and order of the dmg `codesign`, `spctl` and `image attach` calls, and the nothing-mounted cleanup test asserts the `diskutil info <mnt>` call.
- **V1.** On the studio, with operator consent: move `/Applications/Rex.app` aside, run `_install_macos_rex` for real, confirm rc 0, a `Rex.app` passing `codesign --verify --deep --strict` and `spctl -a -t exec`, no `hdiutil` deprecation line on stderr, no device left from the image (`hdiutil info` lists none) and no `rex-app.*` temp dir; then restore the original if the operator prefers it.
- **V2.** On ratna: run `_install_macos_rex` for real; confirm the below-15 info line, rc 0, and nothing written under `/Applications` or the temp root.
- **V3.** On `claude`, `brew install uv` would land at a path in `UV_FALLBACK_PATHS` (`brew --prefix` is `/home/linuxbrew/.linuxbrew`); on the studio, `/opt/homebrew`.
- **N1.** No change to `_rex_server_stale_warning`'s text or to the Linux Rex install.
- **N2.** No sudo anywhere in the Rex install path.
- **N3.** No macOS-version branching for the mount: one `diskutil image attach` form for every version at or above 15.
- **N4.** No eject, unmount or force against a disk not bound to this run's mountpoint and reported as `Disk Image`.
- **N5.** The macOS floor stays a hard-coded 15, not read from the downloaded `Rex.app`'s `LSMinimumSystemVersion`; re-check it when Rex raises its minimum.

## Multi-Lens Review

Reviewed at commit: `ffb69549` (Step 7 self-review commit, before Step 8 dispatch)

### Goal-Fit

Finding: R6/V3's `make install-pinned-uv` remedy does not work: the pinned uv lands in
`~/.local/share/dotfiles/pinned/uv-<ver>/`, outside `PATH` and `UV_FALLBACK_PATHS`. Rex tests use
argument-blind stubs, so dropping `--context context:primary-signature` (which makes every real
install fail) stays green; no positive control. The diskutil migration is the costliest part for
a stderr warning; keeping `hdiutil` with stderr silenced is cheaper.
Assumption: the single-dash `diskutil image attach` form and attach's first stdout field behave the
same on macOS 15 and 26 (unmeasured); settled by running the attach on a 15 or 26 Mac, or moot if
no fleet Mac runs one.
Disposition: Addressed (operator, 2026-12-21) — R6 now names `brew install uv`, verified against
the fallback list (V3); argv-recording stubs and a success-path order test added (R10).
Accepted, reason: operator chose the diskutil switch (option 3) before review. Stdout parsing
dropped, so only the attach form's version range remains as the assumption.

### Ergonomics

Finding: quoting `$1` in `com` breaks bare `git com`, which works today (`fatal: empty string is
not a valid pathspec`, reproduced in a fixture); the spec overstated the `:` refspec as failing
(it exits 0). Several Rex tests pass when nothing happens. The below-15 line is acceptable at
`-t setup`.
Assumption: the operator never runs `git com` bare; settled by shell history.
Disposition: Addressed (operator, 2026-12-21) — histories show one use ever (studio, 2022-07-20,
`git com main`), so the alias is deleted from all five files (R9); Problem 6 wording corrected.

### Risk

Finding: an empty stdout parse led to `rm -rf` of a dir possibly holding a live mount, and a wrong
parse could reach `unmountDisk force` on a disk this run never attached. The below-15 line as
`log_warn` nags on every ratna run. Failure tests asserted no message, so an early return passed
them.
Assumption: attach stdout line 1 is this attach's whole disk for the real Rex dmg (APFS images add
a synthesized disk).
Disposition: Addressed (operator, 2026-12-21) — device bound to the mountpoint via
`ParentWholeDisk` plus a `BusProtocol` = `Disk Image` check before any eject (R3, R4, N4),
measured on 13.7.8 and 27.2.1; the real Rex dmg is HFS on GUID with line 1 equal to
`ParentWholeDisk` on studio and laptop-1; below-15 is `log_info` (R5); failure tests assert exact
text and the preceding call.

### Round 2

Reviewed at commit: `83bf5aba`

**Goal-Fit.** Finding: Problem 2's "every run prints" was false; the hdiutil path runs at most
once per Mac (`lib/macos.sh:270-272`), reached today only by reception and rebuilds, so the
diskutil cleanup and its seams buy one absent stderr line; keep `hdiutil` with stderr silenced
instead. The present-Rex.app test passes on master (breaks R10); the nothing-mounted test passes
on an empty log. Assumption: reception runs 15+ with no `Rex.app`; settled by checking
reception's `sw_vers -productVersion` and `/Applications/Rex.app` (reception did not resolve
from `claude` on 2026-12-21). Disposition: Accepted, reason: operator kept the diskutil switch
(2026-12-21) after being shown the once-per-Mac reach. Problem 2 reworded; tests addressed.

**Ergonomics.** Finding: `lib/workflows.sh:1268` prints the same `-t brew_install` remedy on
`-t update`. Present-Rex.app test passes on master. Assumption: dmg `spctl` passes beyond the
studio. Disposition: Addressed — skip line added to Design 2 and R6; test relabelled as a guard;
laptop-1 measured `accepted`, `Notarized Developer ID`, rc 0, and the dmg carries a stapled ticket.

**Risk.** Finding: no load-bearing issue. Minor: rule 1 treats any `diskutil info` failure as
not mounted (same exposure as master's detach-rc check, bounded by `-readOnly`); no test feeds
`disk9s1`. Assumption: `diskutil info` matches exact mountpoints only. Disposition: Addressed —
measured on 13.7.8 and 27.2.1: subdirectory of a mounted image, temp root, `$HOME` and a missing
path all rc 1; `disk9s1` case added.

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

## External Review

### Round 1 (reviewed at `fa0ca84d4f85c5a14f3696241717a81c3f082a06`)

Report: [round1.md](2026-12-21-rex-dmg-and-backlog-fixes-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- | ----------------- |
| F1.1    | Measured    | studio (macOS 27.2.1) and ratna (13.7.8), 2026-12-21: `d=$(mktemp -d "${TMPDIR}/rex-probe.XXXXXXXX")` printed `/var/folders/.../T//rex-probe.H0RYM4ie` (studio) and `.../T//rex-probe.SxQei7en` (ratna); after `diskutil image attach -readOnly -nobrowse -mountPoint "$d/mnt"` on a 2 MB HFS+ image, `diskutil info "$d/mnt"` → rc 0 on both while `mount` listed `/private/var/folders/.../rex-probe.*/mnt`; `ParentWholeDisk` `disk4`/`disk3`, eject rc 0, then `diskutil info "$d/mnt"` rc 1. `diskutil` normalises `//` and the `/var` symlink, so no canonicalisation is added. Row added to the Measurements table. | unjudged         | "Yes" (2026-12-21) |
| F1.2    | Fixed       | R2 now states the `mkdir` failure warning, rc 1 and no attach; a test for it is added to Testing.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | unjudged         | "Yes" (2026-12-21) |
| F1.3    | Fixed       | N5 added: the floor stays a hard-coded 15, re-checked when Rex raises its minimum.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | unjudged         | "Yes" (2026-12-21) |
| F1.4    | Fixed       | Testing: the `diskutil info -plist` stub echoes its path and the `plutil` stub answers per path read from stdin.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | unjudged         | "Yes" (2026-12-21) |
| F1.5    | Fixed       | Testing: the existing Rex harness (`codesign`/`spctl` stubs) is rewritten first, before the per-behaviour tests.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | unjudged         | "Yes" (2026-12-21) |

Stopped: reviewer recommended stopping in round 1

## Amendments

- R3 -> Cleanup takes the disk from `ParentWholeDisk` of `diskutil info -plist <mnt>` and runs `diskutil eject /dev/<disk>`, and on failure `diskutil unmountDisk force /dev/<disk>` then `diskutil eject /dev/<disk>`, only when `diskutil info <mnt>` exits 0 and that disk matches `^disk[0-9]+$` and its `diskutil info -plist` `BusProtocol` is exactly `Disk Image`; when `diskutil info <mnt>` exits non-zero (initially or after the ejects) no eject runs and cleanup removes only what the run created, never with `rm -rf`: `rm -f <dir>/Rex.dmg`, then `rmdir <mnt>` if it exists, then `rmdir <dir>`, and if that last `rmdir` fails it warns `rex: could not remove <dir>; left it in place` and keeps the temp dir. — Task 2 code review: a `diskutil info` failure while the image is still mounted would let `rm -rf` walk into it; `rmdir` makes the filesystem refuse a live or non-empty mountpoint.

## Spec alignment (2026-12-22)

- spec: docs/superpowers/specs/2026-12-21-rex-dmg-and-backlog-fixes-design.md
- anchor: 21eb11e6546aed7d6bac2fba95b249657df165f7
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |

### Reviewed

- none

### Verifications

- V1: Measured 2026-12-22 on the studio (macOS 27.2.1) at 92b193bc, operator consent given: original moved to /Applications/Rex.app.pre-v1, real _install_macos_rex rc=0 with empty stdout and stderr (0 hdiutil deprecation lines); new Rex.app 1.0.2 passes codesign --verify --deep --strict with the full designated requirement and spctl -a -t exec (accepted, Notarized Developer ID, AG92C3PT77); hdiutil info image count 0 before and after; 0 rex-app.* temp dirs before and after; no staging copy left.
- V2: Measured 2026-12-22 on ratna (macOS 13.7.8, bash 5.3.15) at 38fd9264: real _install_macos_rex printed [INFO] rex: Rex needs macOS 15.0 or later and this Mac runs 13.7.8; not installed, rc=0; /Applications/Rex.app absent before and after; 0 rex-app.* temp dirs before and after.
- V3: Measured 2026-12-21: brew --prefix is /home/linuxbrew/.linuxbrew on claude (uv at /home/linuxbrew/.linuxbrew/bin/uv) and /opt/homebrew on the studio (/opt/homebrew/bin/uv); both are in UV_FALLBACK_PATHS.
