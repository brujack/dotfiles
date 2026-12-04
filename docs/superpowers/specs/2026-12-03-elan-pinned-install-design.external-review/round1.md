Tools: Read, Bash, SubagentHandback

The spec is sound and you can write the plan from it. It reuses the uv precedent wherever that fits: `_install_pinned_release_binary` with the digest checked before extraction, bats-only seams, a full-runs-only update section, a degrade-not-abort caller and an appended `path+=`. It also measures the one hazard that would have hurt: elan-init appends to `~/.zprofile`, which is tracked in dotfiles (`git ls-files` lists `.zprofile` and `.zshenv`). The seven-host reach is stated plainly and the reasoning holds against `config/profiles.sh`: `devtools` sits on `personal_laptop`, `mac_workstation`, `linux_workstation` and `wsl2_workstation`, and the Studio shares `mac_workstation` with `reception` and `ratna`. Keep the post-install `--version` re-read (step 5), the `HAS_DEVTOOLS` gate living in the callers, and the "no pin means a warned skip" rule.

## F1.1 The round-1 fix (step 3 plus R15) defends a reuse path the design never wants; a per-call staging directory removes it

**Defect.** Step 3 deletes `~/.local/share/dotfiles/pinned/elan-4.4.0/elan-init` before every staging call. That exists only because the staging directory persists, and `_install_pinned_release_binary` (`lib/linux_ubuntu.sh:2408-2414`) reuses any `<dir>/<name>` whose `--version` matches the regex. Once the file is always deleted, the persistent directory has no remaining purpose. Its cost is a new failure branch (`elan: cannot remove the staged elan-init`), a new requirement (R15), and a directory left behind per pin version forever.

**Concrete cost.** Every real install still downloads, so the persistent directory saves nothing. Each pin bump leaves another `elan-<ver>/elan-init` on disk. The removal-failure half of R15 has no test: R12 lists R15's planted-copy case only. So R15 is a requirement that is only half covered.

**Smallest fix.** Pass a fresh `mktemp -d` directory under `${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}` as the 7th argument. Run `elan-init` from it, then `rm -rf` it before every return. This is the explicit-cleanup style the helper already uses, because `check-lib-exit-traps.sh` bars a trap. Then:

- R15 shrinks to "the executed file is in a directory created by this call". Keep the planted-copy test; it still fails if someone reverts to a fixed directory.
- The "cannot remove" error and its untested branch disappear.
- R5 and R6 change their directory clause.

If you keep step 3 instead, add the removal-failure test to R12. One way: make the staged path a directory, so `rm -f` fails.

## Smaller items

- **F1.2: R7's stdin half has no test.** R12 asserts argv only. Under bats the test's stdin is likely already non-interactive, so dropping `</dev/null` would pass unnoticed. Fix: call the installer with a here-string on stdin, have the stub copy its stdin to a file, and assert the file is empty.
- **F1.3: macOS elan-init is never executed before merge.** Measurements 3-5 are x86_64 Linux only. The Darwin claims (that `--no-modify-path` is honoured, and that no `.zshenv`/`.bash_profile` write or signature refusal occurs) are inference. V3 would catch a dirty tree on the Studio after merge. The Studio is reachable (Measurement 10 already used `ssh studio`), so one throwaway-`HOME` run there before the plan would close it. That run is `env -i HOME=<tmp> PATH=/usr/bin:/bin elan-init -y --no-modify-path --default-toolchain none`, then `cmp` every rc file. Unmeasured by me.
- **F1.4: The pin silently reverts an operator's `elan self update`.** Step 2 treats any version other than 4.4.0 as "install", so the next full `-t update` reruns elan-init 4.4.0 over a newer elan. That is consistent with pinning, but not stated. It is also unmeasured whether elan-init downgrades an existing newer `~/.elan/bin/elan`; Measurement 5 was a same-version reinstall. Fix: state it as intended in Design 6 or in N2, one line.
- **F1.5: Two docs still name the old tool set.** CLAUDE.md's release-asset pin line still lists "kind, yq, shellcheck, gitleaks", and it already omits uv. The header comment of `scripts/refresh-sha256-pins.sh` (line 2) lists its tools too. R14 names the usage line only. Fix: add both to R14 or V4.

What I checked and am deliberately not raising:

- The R11 skip reasons and the `PIPESTATUS` capture match the `pinned-uv` section (`lib/workflows.sh:1527-1550`).
- `_install_pinned_release_binary` is reachable on macOS, because `setup_env.sh:48` sources `linux_ubuntu.sh` unconditionally.
- The refresh script's FOR_VER machinery takes a two-asset arm as-is.
- R4's near-miss regex is falsifiable.
- The R9 test is non-vacuous, provided the real-digest mismatch is asserted.
- I did not re-verify Measurement 8 (elan source) or the 4.4.0 digests (no network fetch made); neither moves the design.

No prior Author response table exists: the Multi-Lens Review dispositions are blank. There are no accepted or not-accepted lines to give.

Nothing blocks the plan. F1.1 is a simplification to decide before the plan is written, because it changes R5, R6 and R15. If you keep step 3, add the missing removal-failure test. F1.2 through F1.5 can be folded into the plan's tests and docs. The design has stopped moving: what remains is test apparatus and wording, so another round is not worth its cost.

Decision for you: should staging be a per-call temp directory (drop the persistent `pinned/elan-<ver>` directory and R15's failure branch), or do you keep the uv-shaped persistent path for symmetry?

Recommend: stop
