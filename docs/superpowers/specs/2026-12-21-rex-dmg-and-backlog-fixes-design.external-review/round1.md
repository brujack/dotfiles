Tools: Read, Bash, SubagentHandback

The spec's strongest choice is to bind the device to this run's mountpoint (`ParentWholeDisk`, then `BusProtocol` = `Disk Image`, then eject) instead of parsing attach's stdout, and to back that with a measurement table that covers the negative cases: a subdirectory, the temp root, `$HOME` and a missing path all give rc 1. Keep N4 and the fail-closed "not identifiable, leave it" branch as they are. Checking the dmg before mounting it, with a requirement that has no identifier, is right because the identifier changes with each build. The five small fixes match the code at the reviewed SHA. I checked `lib/helpers.sh:268` and `:1545`, `lib/workflows.sh:1268`, the five `com =` lines, and the unconditional `safe_link` at `:2659`, so R8's unconditional doctor check is consistent with it.

### F1.1 Cleanup step 1 asks `diskutil info` about a path string that is probably not the string the kernel recorded

**Defect.** The whole cleanup depends on `diskutil info "${_mnt}"` returning 0 while the image is mounted. `_mnt` is built as `"${_tmp}/rex-app.XXXXXXXX/mnt"` with `_tmp="${TMPDIR:-/tmp}"`. On macOS, `TMPDIR` is `/var/folders/…/T/`: it ends in a slash, and `/var` is a symlink to `/private/var`. So `_mnt` looks like `/var/folders/…/T//rex-app.abc/mnt`, while the mount table records `/private/var/folders/…/T/rex-app.abc/mnt`. The spec's own measurement shows that `diskutil info` matches only the exact mountpoint, not a path inside the volume. That suggests it compares paths rather than calling `statfs`. Whether it normalises `//` and `/var` before comparing was not measured. The spec's images were mounted at an unstated path.

**Failure.** Suppose `diskutil info` returns 1 for the un-normalised path. Then step 1 decides nothing is mounted and runs `rm -rf "${_dir}"`. That walks into the read-only volume, prints errors that nothing checks, and leaves `/dev/diskN` attached and the temp dir in place, with no warning. On the success path `_install_macos_rex` still returns 0. Master's `[[ -d ${_mnt} ]]` guard has no equivalent in the new design. V1 would catch this, but only after the plan has been implemented.

**Measurement.** `mktemp` keeps the double slash. On Linux 7.0.0, GNU coreutils 9.12, a template `"${T}/rex-app.XXXXXXXX"` with `T` ending in `/` printed `…/scratch/t//rex-app.PQ38w3J7`. As I recall BSD `mktemp` behaves the same, but I could not check that here. The `diskutil` behaviour is unmeasured. The author can run this on the studio:
`d=$(mktemp -d "${TMPDIR}/rex-probe.XXXXXXXX"); mkdir "$d/mnt"; diskutil image attach -readOnly -nobrowse -mountPoint "$d/mnt" <img>; diskutil info "$d/mnt" >/dev/null; echo rc=$?; mount | grep rex-probe`

**Smallest fix.** Canonicalise once, straight after `mktemp`: `_dir="$(cd -P "${_dir}" && pwd)"`, with failure handled like the `mktemp` failure. The question then no longer matters on any macOS version. Add it to Design §1 and R2: "`<mnt>` is a physical path with no symlinks and no `//`". Add a test that gives `_REX_TMP_ROOT` a trailing slash and a symlinked component, and asserts that the `info` and `attach` argv carry the resolved path.

### Smaller items

- F1.2 The `mkdir "${_mnt}"` failure warning in Design §1 has no requirement and no test. R10 ("each R has a failing test") therefore never reaches it. Either add it to R2 with a test, or drop the dedicated message.
- F1.3 The version gate hard-codes 15, but the dmg is Sparkle's moving `latest`. If Rex raises `LSMinimumSystemVersion`, a 15.x Mac will install an app that will not launch. The new `plutil` seam could read the value from `<mnt>/Rex.app/Contents/Info.plist` after verification. That costs a second gate, so at least record "hard-coded floor, re-check on a Rex minimum bump" as a non-goal.
- F1.4 The `plutil` stub is keyed on `-extract <key>` and ignores stdin. Code that reads `BusProtocol` from the `<mnt>` plist instead of the `/dev/<disk>` plist would pass every test. To close that, have the stub echo a marker from stdin: the `diskutil info -plist` stub could emit the path it was given, and the `plutil` stub could answer per path.
- F1.5 This is a note for the plan, not a defect. The existing harness's `codesign` stub (`tests/setup_env/macos.bats:528-532`) accepts only the app requirement, and its `spctl` stub accepts only `-a -t exec`. Every existing Rex test therefore goes red at the new dmg check, so the plan needs a harness-rewrite task before the per-behaviour tests.

There was no previous external round, so this report has no accepted or not-accepted lines.

F1.1 must be fixed, or measured and shown harmless, before the plan. F1.2 to F1.4 can be handled in the plan. The design has otherwise stopped moving, so another round is not worth its cost.

Recommend: stop
