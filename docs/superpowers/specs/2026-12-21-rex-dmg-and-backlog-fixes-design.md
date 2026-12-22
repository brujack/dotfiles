# Rex dmg verification, diskutil mount, and four backlog one-liners

- **Date:** 2026-12-21
- **Status:** Draft
- **Backlog rows closed:** P2 bugs and security — "Rex's macOS installer mounts the dmg before
  checking its signature", "Rex's macOS installer mounts its dmg with deprecated `hdiutil attach`",
  "`resolve_uv`'s error names a workflow type that does not exist", "Rex doctor warning prints its
  prefix twice", "Git `com` alias passes `$1` to `git checkout` unquoted"; P2 features — "doctor
  does not check the `known_hosts_fleet` link".

## Problem

Six independent defects, bundled because each is small and none depends on another.

1. `_rex_macos_stage` (`lib/macos.sh:218`) runs `hdiutil attach` on the downloaded `Rex.dmg`
   before any signature check. Only the `Rex.app` inside the mounted image is verified, so a
   tampered image reaches the disk-image parser unverified.
2. The same function and the cleanup in `_install_macos_rex` use `hdiutil attach`/`detach`, which
   macOS 27 deprecates; every run prints
   `hdiutil: WARNING: 'hdiutil attach -readonly -nobrowse -mountpoint ...' is deprecated.` and the
   matching `detach` warning on stderr.
3. `_install_macos_rex` runs on every `HAS_DEVTOOLS` Mac, including ratna (macOS 13.7.8), while
   Rex.app declares `LSMinimumSystemVersion` 15.0.
4. `resolve_uv` (`lib/helpers.sh:268`) tells the operator to run `setup_env.sh -t brew_install`;
   `-t` accepts no such type.
5. `_doctor_check_rex_server` (`lib/helpers.sh:1545`) passes `_rex_server_stale_warning`, whose
   text already starts `rex: `, to `doctor_warn "rex"`, so doctor prints `rex: rex: the running
Rex server ...`.
6. `alias.com` in `.gitconfig_linux`, `.gitconfig_linux_gitlab`, `.gitconfig_mac`,
   `.gitconfig_mac_gitlab` and `.gitconfig_windows` is
   `!git checkout $1 && git fetch && git pull origin main :`. `$1` is unquoted (word-split and
   glob-expanded: `git com "-b x"` creates branch `x`), and git appends `"$@"` to a `!` alias that
   receives arguments, so the trailing ` :` makes the last command
   `git pull origin main : <branch>`, passing `:` and the branch name to `pull` as refspecs.
7. `_doctor_check_symlinks` (`lib/helpers.sh:904`) does not list `~/.ssh/known_hosts_fleet`,
   which `setup_user` links (`lib/helpers.sh:2659`) and every `Host` block's
   `UserKnownHostsFile` reads; a missing link shows nothing in doctor and first surfaces as
   `Host key verification failed`.

## Measurements (2026-12-21)

All on the real hosts named, over `ssh`.

| Measurement                                                                  | ratna (13.7.8)                         | studio (27.2.1)                    | laptop-1 (27.3) |
| ---------------------------------------------------------------------------- | -------------------------------------- | ---------------------------------- | --------------- |
| `diskutil image` exits 0 (subcommand present)                                | yes                                    | yes                                | —               |
| `diskutil image attach -readOnly -nobrowse -mountPoint <existing dir> <dmg>` | rc 0, mounted, read-only, empty stderr | same                               | same            |
| same, mountpoint directory absent                                            | rc 64, `Mount point ... doesn't exist` | rc 0 (creates it)                  | —               |
| `--readOnly --nobrowse --mountPoint` (double dash)                           | rc 64                                  | rc 0                               | —               |
| attach stdout line 1, field 1                                                | `/dev/disk3`                           | `/dev/disk4`                       | —               |
| `diskutil eject <mnt>` (idle)                                                | rc 0, unmounted                        | rc 0                               | rc 0            |
| `diskutil eject <dev>` with a process cwd inside the volume                  | rc 1                                   | rc 1                               | —               |
| then `diskutil unmountDisk force <dev>`, `diskutil eject <dev>`              | rc 0, rc 0                             | rc 0, rc 0                         | —               |
| then `diskutil info <dev>`                                                   | rc 1 (gone)                            | rc 1 (gone)                        | —               |
| `diskutil unmount force <mnt>` alone                                         | unmounts, `/dev/disk3` stays attached  | `/dev/disk4` stays attached        | —               |
| `/Applications/Rex.app` present                                              | no                                     | yes, `LSMinimumSystemVersion` 15.0 | yes             |

Population: one throwaway 2 MB HFS+ image per host, built with `hdiutil create`, for every
`diskutil` row; the real Rex image for the rows below. macOS 14, 15 and 26 were not measured;
the single-dash form is inferred to work there from its acceptance on both 13 and 27.

Real `latest.dmg` from `https://blob.superlogical.com/download/rex-app/preview/latest.dmg`, on
the studio only:

- `codesign --verify --strict '-R=anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"' Rex.dmg` → rc 0.
- `codesign -dv`: `Format=disk image`, `TeamIdentifier=AG92C3PT77`,
  `Identifier=Rex-preview-universal-82a42d0bd577` (build-specific, so the requirement omits
  `identifier`).
- `spctl -a -t open --context context:primary-signature -vv Rex.dmg` → `accepted`,
  `source=Notarized Developer ID`, rc 0.
- One byte appended: codesign rc 1, `code object is not signed at all`.
- Four bytes overwritten at offset 100000: codesign rc 1,
  `invalid signature (code or signature have been modified)`.

## Design

### 1. Rex installer (`lib/macos.sh`)

**Version gate.** In `_install_macos_rex`, after the existing "`Rex.app` already present → return
0" check and before the writability check, read `"${_sw_vers}" -productVersion` (seam
`_REX_SW_VERS_BIN`, default `/usr/bin/sw_vers`). Take the major as the text before the first
`.`. If it is not all digits, warn
`rex: could not read the macOS version ('<raw>'); nothing installed` and return 1. If it is
below 15, warn `rex: Rex needs macOS 15.0 or later and this Mac runs <raw>; nothing installed`
and return 0 (a skip is not an install failure, so the caller's second warning does not fire).

**Verify the image before mounting.** In `_rex_macos_stage`, after the download and before any
mount, run on `${_dir}/Rex.dmg`:

1. `"${_codesign}" --verify --strict "-R=${_dmg_req}"` with
   `_dmg_req='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"'`; on failure
   warn `rex: code signature check failed for the disk image; nothing installed`, return 1.
2. `"${_spctl}" -a -t open --context context:primary-signature`; on failure warn
   `rex: notarization check (spctl) failed for the disk image; nothing installed`, return 1.

**Mount with `diskutil`.** `mkdir "${_mnt}"` (failure: warn
`rex: could not create the mount point ${_mnt}; nothing installed`, return 1), then
`"${_diskutil}" image attach -readOnly -nobrowse -mountPoint "${_mnt}" "${_dir}/Rex.dmg"`
with stdin from `/dev/null` and stdout captured to `${_dir}/attach.out`. Seam
`_REX_DISKUTIL_BIN`, default `/usr/sbin/diskutil`, replaces `_REX_HDIUTIL_BIN`, which is removed.
Whatever attach's exit code, set `_dev` to field 1 of the first line of `attach.out` when it
matches `^/dev/disk[0-9]+$`, else empty. `_dev` is a local of `_install_macos_rex` (bash dynamic
scoping, as the other shared locals already are). A non-zero attach then warns
`rex: could not mount the disk image; nothing installed`, return 1.

**Cleanup** (in `_install_macos_rex`, replacing the `hdiutil detach` block):

- `_dev` empty: nothing is attached; `rm -rf "${_dir}"`.
- `_dev` set: `"${_diskutil}" eject "${_dev}"`; if that fails,
  `"${_diskutil}" unmountDisk force "${_dev}"` then `"${_diskutil}" eject "${_dev}"`. Then, if
  `"${_diskutil}" info "${_dev}"` exits 0, the device is still present: warn
  `rex: could not detach the disk image ${_dev}; left it and ${_dir} in place (run: diskutil unmountDisk force ${_dev} && diskutil eject ${_dev})`
  and leave `${_dir}`; otherwise `rm -rf "${_dir}"`. All `diskutil` output in cleanup goes to
  `/dev/null`.

The staging-copy removal, the two `Rex.app` verifications, `ditto`, and the rename are unchanged.

### 2. `resolve_uv` message (`lib/helpers.sh`)

`log_error "uv not found — run 'make install-pinned-uv' in the dotfiles checkout, or set UV_BIN"`.

### 3. Rex doctor prefix (`lib/helpers.sh`)

`_doctor_check_rex_server` captures the warning and passes `"${_w#rex: }"` to `doctor_warn "rex"`.
`_rex_server_stale_warning` is unchanged (its text is also used outside doctor).

### 4. `com` alias (five gitconfig files)

Each `com = ...` line becomes:

```
	com = "!f() { git checkout \"$1\" && git fetch && git pull origin main; }; f"
```

### 5. Doctor symlink list (`lib/helpers.sh`)

Add `"~/.ssh/known_hosts_fleet  ${HOME}/.ssh/known_hosts_fleet"` to `_checks` in
`_doctor_check_symlinks`, after `~/.ssh/config`.

## Testing

Bats, red first, one behaviour per test, all Rex tests through the `_REX_*` seams with stubs
in `tests/stubs/` and no real `diskutil`, `codesign`, `spctl` or `sw_vers`:

- dmg codesign failure: attach is never called, warning names the disk image, rc 1.
- dmg spctl failure: attach is never called, rc 1.
- `sw_vers` `13.7.8`: below-15 warning, rc 0, no download (curl stub not called).
- `sw_vers` `garbage`: unreadable-version warning, rc 1, no download.
- `Rex.app` already present on `13.7.8`: rc 0, no warning, `sw_vers` not consulted.
- attach called with `-readOnly -nobrowse -mountPoint <mnt>` and `<mnt>` exists at call time.
- attach stdout `/dev/disk9 ...`: cleanup ejects `/dev/disk9`.
- eject fails once: `unmountDisk force /dev/disk9` then `eject /dev/disk9`, in that order.
- `info` still succeeds after cleanup: detach warning naming `/dev/disk9`, temp dir kept.
- attach rc non-zero but stdout names a device: device still ejected.
- attach prints no device: no `eject` call, temp dir removed.
- doctor: stale Rex server output contains `rex: the running` and not `rex: rex:`.
- `resolve_uv` not-found message contains `make install-pinned-uv` and not `brew_install`.
- doctor symlinks: `~/.ssh/known_hosts_fleet` PASS when linked, FAIL `symlink missing` when absent.
- `com`, behavioural, in a fixture repo with a bare `origin` holding `main` and branch `topic`,
  run with the alias value read by `git config --file <each of the five files> --get alias.com`:
  `com topic` exits 0 with `HEAD` on `topic`; `com "-b newbr"` leaves no branch `newbr`.
- `com` value identical across the five files.

## Requirements

- **R1.** `[rex]` `_rex_macos_stage` runs `codesign --verify --strict '-R=anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"'` and then `spctl -a -t open --context context:primary-signature` on `Rex.dmg` before any attach; either failing returns 1 with no attach call, warning `rex: code signature check failed for the disk image; nothing installed` or `rex: notarization check (spctl) failed for the disk image; nothing installed` respectively.
- **R2.** `[rex]` The image is mounted with `diskutil image attach -readOnly -nobrowse -mountPoint <mnt> <dmg>` after `mkdir <mnt>`; no `hdiutil` call remains in `lib/macos.sh` and the seam `_REX_HDIUTIL_BIN` is replaced by `_REX_DISKUTIL_BIN` (default `/usr/sbin/diskutil`).
- **R3.** `[rex]` The device is field 1 of the first line of attach's stdout when it matches `^/dev/disk[0-9]+$`, taken whatever attach's exit code; cleanup runs `diskutil eject <dev>`, and on failure `diskutil unmountDisk force <dev>` then `diskutil eject <dev>`; with no device, no eject runs.
- **R4.** `[rex]` If `diskutil info <dev>` exits 0 after cleanup, the temp dir is kept and the warning is `rex: could not detach the disk image <dev>; left it and <dir> in place (run: diskutil unmountDisk force <dev> && diskutil eject <dev>)`; otherwise the temp dir is removed.
- **R5.** `[rex]` With no `Rex.app` present, a macOS major below 15 (from `sw_vers -productVersion`, seam `_REX_SW_VERS_BIN`) warns `rex: Rex needs macOS 15.0 or later and this Mac runs <version>; nothing installed` and returns 0 without downloading; a non-numeric major warns `rex: could not read the macOS version ('<raw>'); nothing installed` and returns 1 without downloading; a present `Rex.app` returns 0 before the version is read.
- **R6.** `[uv]` `resolve_uv`'s not-found error is `uv not found — run 'make install-pinned-uv' in the dotfiles checkout, or set UV_BIN`.
- **R7.** `[doctor]` `_doctor_check_rex_server` passes the stale warning to `doctor_warn "rex"` with its leading `rex: ` removed, so doctor prints `rex: ` once.
- **R8.** `[doctor]` `_doctor_check_symlinks` checks `~/.ssh/known_hosts_fleet` the same way it checks `~/.ssh/config`.
- **R9.** `[git]` `alias.com` in `.gitconfig_linux`, `.gitconfig_linux_gitlab`, `.gitconfig_mac`, `.gitconfig_mac_gitlab` and `.gitconfig_windows` is `!f() { git checkout "$1" && git fetch && git pull origin main; }; f`, as read by `git config --get alias.com`.
- **R10.** `[tests]` Each of R1-R9 has a bats test that fails against master's code, including a behavioural `com` test showing `com "-b newbr"` creates no branch `newbr`.
- **V1.** On the studio, with operator consent: move `/Applications/Rex.app` aside, run `_install_macos_rex` for real, confirm rc 0, a verified `Rex.app`, no `hdiutil` deprecation line on stderr, no leftover `/dev/disk*` from the image (`hdiutil info` lists none) and no temp dir; then restore the original if the operator prefers it.
- **V2.** On ratna: run `_install_macos_rex` for real; confirm the below-15 warning, rc 0, and nothing written under `/Applications` or the temp root.
- **V3.** `make install-pinned-uv` exists in `Makefile` and installs a uv that `resolve_uv`'s fallback list finds.
- **N1.** No change to `_rex_server_stale_warning`'s text or to the Linux Rex install.
- **N2.** No sudo anywhere in the Rex install path.
- **N3.** No macOS-version branching for the mount: one `diskutil image attach` form for every version at or above 15.
- **N4.** No change to the `com` alias's behaviour beyond quoting `$1` and dropping the stray `:` refspec (it still pulls `origin main`).
