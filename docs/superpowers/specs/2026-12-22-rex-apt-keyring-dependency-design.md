# Rex apt keyring dependency: allow it through the pin

- **Status:** Approved
- **Date:** 2026-12-22
- **Approved:** 2026-12-22

## Problem

Superlogical's `rex` 1.1.0 (`1.1.0~alpha.3579`, channel `snapshot`) adds
`Depends: rex-archive-keyring (>= 2026.09.18)`. The apt pin that `_install_ubuntu_rex`
(`lib/linux_ubuntu.sh:2203`) writes to `/etc/apt/preferences.d/rex` gives every package from
`pkgs.superlogical.com` other than `rex` priority -1, so the dependency is not installable:

- `apt-get install --only-upgrade rex` on claude and workstation (2026-12-22) failed with
  `rex : Depends: rex-archive-keyring (>= 2026.09.18) but it is not installable`; both stay on
  `1.0.2~alpha.3117`.
- `-t update`'s `nala full-upgrade` keeps `rex` back for the same reason, indefinitely.
  `-t update` already reports it: `_update_apt_kept_back_check` (`lib/workflows.sh:857`,
  dotfiles#388) runs `apt-get -s full-upgrade` after nala and WARNs
  `1 package(s) kept back: rex`; a WARN exits 0 by design. The gap is the pin, not detection.
- `-t developer` on a host without Rex runs `apt install rex -y` against the same candidate,
  so it now installs nothing.

The keyring package (`rex-archive-keyring_2026.09.18_all.deb`, inspected with `dpkg-deb`
without installing) ships one file, `/usr/share/keyrings/rex-archive-keyring.gpg`, whose
primary key is `E28636AC71905C6DDE40C1EDFAA6B80F641307A7` (equal to `REX_GPG_FPR`), and no apt
source. Its `postinst` touches one path: when `/etc/apt/keyrings/rex-archive-keyring.gpg` is a
regular file, it replaces it with a symlink to the packaged key. That path is the keyring
dotfiles builds from the live key, pinned to `REX_GPG_FPR`, and names in `rex.sources`'
`Signed-By:`. Design §2 explains why that churn is harmless.

## Measurements

| What                     | Command                                                   | Result                                  | Population                                   |
| ------------------------ | --------------------------------------------------------- | --------------------------------------- | -------------------------------------------- |
| Installed and candidate  | `apt-cache policy rex`                                    | `1.0.2~alpha.3117` / `1.1.0~alpha.3579` | claude and workstation, 2026-12-22           |
| Upgrade refused          | `apt-get install --only-upgrade -y rex`                   | rc 100, the `Depends` line above        | claude and workstation                       |
| Keyring package contents | `dpkg-deb -c`, `-e`                                       | one keyring file, `postinst`, `postrm`  | the 2026.09.18 .deb, the only version listed |
| Packaged key             | `gpg --with-colons --fingerprint` on the packaged keyring | primary `E28636AC…307A7`                | that .deb                                    |
| Current keyring          | `ls -l /etc/apt/keyrings/rex-archive-keyring.gpg`         | regular file, 2854 bytes                | claude                                       |

## Design

Revised after Step 8 round 1: the separate keyring, its migration and the packaged-key doctor
check are dropped. Revised after round 2: the held-back doctor check is dropped too, because
`-t update` already reports a kept-back `rex` (see Multi-Lens Review). Trust in the Rex repo key already means trusting
root code from it: `rex`'s own 1.1.0 maintainer scripts run as root (`repair_apt_pin`, PAM
policy links, `systemctl try-restart`), so keeping apt off the vendor keyring would block
nothing a malicious signed package could not already do.

### 1. Pin

The pin file becomes four stanzas, in this order:

```
Package: rex
Pin: origin pkgs.superlogical.com
Pin-Priority: 1001

Package: rex
Pin: release *
Pin-Priority: -1

Package: rex-archive-keyring
Pin: origin pkgs.superlogical.com
Pin-Priority: 500

Package: *
Pin: origin pkgs.superlogical.com
Pin-Priority: -1
```

`rex-archive-keyring` is a specific-form record, so it wins over the general `Package: *` for
that one package; every other package Superlogical's repo offers stays at -1. Simulated with a
scratch `PreferencesParts` (Risk lens, claude): keyring candidate `2026.09.18` at 500, `rex`
`1.1.0~alpha.3579`, Ubuntu's `rex` at -1. rex 1.1.0's `repair_apt_pin` rewrites the pin only
when it is exactly the one-record text `Package: rex` / `Pin: origin pkgs.superlogical.com` /
`Pin-Priority: 1001`, so it leaves both today's pin and this one alone.

### 2. Keyring, unchanged

dotfiles keeps building its fingerprint-pinned keyring at
`/etc/apt/keyrings/rex-archive-keyring.gpg`, and `rex.sources` keeps naming it. When the
keyring package is installed or upgraded, its `postinst` turns that regular file into a link to
`/usr/share/keyrings/rex-archive-keyring.gpg`; the next `-t developer` renames a fresh regular
file over the link (`sudo mv -f`, which replaces the link, not its target). Both hold the same
key today (identical sha256 for 2026.09.18), so this change alters nothing apt trusts now.
Between `-t developer` runs, though, a later keyring package upgraded by `nala full-upgrade`
replaces the key apt uses for `rex.sources`, unchecked: `REX_GPG_FPR` becomes a check made at
each `-t developer` run, not a continuous restriction. That is accepted: the repo key already
authorizes root code in rex's maintainer scripts (round 1 Goal-Fit). A vendor rotation still fails closed: the next
`-t developer` fetches the new key, `_build_pinned_keyring` returns rc 1, and the existing
branch removes keyring and source with its "edit REX_GPG_FPR" message.

### 3. Upgrade on claude and workstation

After merge, `./setup_env.sh -t developer` on each host rewrites the pin and installs `rex`
1.1.0 with `rex-archive-keyring`. The running personal server keeps the old build until the
operator restarts the user `rex.service`; dotfiles never restarts it, and rex's `postinst`
`try-restart` targets only the system units, inactive on both hosts.

## Requirements

- **R1.** `_install_ubuntu_rex` writes `${_prefs}/rex` with exactly four stanzas in this order: `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`; `Package: rex` / `Pin: release *` / `Pin-Priority: -1`; `Package: rex-archive-keyring` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 500`; `Package: *` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: -1`.
- **R2.** A bats test asserts the exact four-stanza pin file R1 describes and fails against master.
- **R3.** The comments that describe the pin or the key path match the new behaviour: the `_install_ubuntu_rex` header comment and the inline comment above the pin `printf` in `lib/linux_ubuntu.sh` describe four stanzas including `rex-archive-keyring` at 500; the bats test title for the pin file names the keyring stanza; the `REX_GPG_FPR` comment in `lib/constants.sh` says the `rex-archive-keyring` package may replace the key between `-t developer` runs and the fingerprint is checked at each run.
- **V1.** After merge, `./setup_env.sh -t developer` on claude and on workstation ends with `apt-cache policy rex` showing `Installed: 1.1.0~alpha.3579` (or later), and `dpkg -s rex-archive-keyring` reports it installed.
- **V2.** `sudo apt-get update --error-on=any` on both hosts after V1 exits 0.
- **N1.** No Superlogical package other than `rex` and `rex-archive-keyring` becomes installable.
- **N2.** dotfiles never restarts `rex.service`.
- **N3.** The keyring path, `rex.sources` and `_build_pinned_keyring`'s behaviour are unchanged.

## Multi-Lens Review

Reviewed at commit: `67d12abeed730662c39c9d46f481c76ac8c27252` (Step 7 self-review commit, before Step 8 dispatch)

### Goal-Fit

Finding: Premise verified (`apt-cache policy`, `apt-cache show rex=1.1.0~alpha.3579`, both .debs read with `dpkg-deb`). Only R1 is needed. The keyring package comes from the same repo, signed by the same pinned key, as `rex`, whose 1.1.0 maintainer scripts already run as root (`repair_apt_pin` rewrites the pin, PAM policies are relinked, `systemctl try-restart`). Whoever can ship a malicious keyring package signed by that key can already ship root code in `rex`, so keeping apt off the vendor keyring (R2) blocks nothing new. The postinst/`_build_pinned_keyring` "rewrite each other's file" is churn, not a trust hand-over: postinst runs only on a keyring install or upgrade. With R1 alone a rotation still fails closed: the next `-t developer` fetches the new key, `_build_pinned_keyring` returns rc 1, and the existing branch removes keyring and source with its "edit REX_GPG_FPR" message. Reads-it test: R1 keep; R2 near zero; R4's leave-alone branch is decoration; R5 is borderline (stdout only, duplicates the `apt-get update` failure). R6's "each failing against master" is impossible for the two "absent" cases.
Assumption: the vendor ships a rotated key as a new `rex-archive-keyring` before it re-signs the repo (the R5 early-signal ordering); settled by asking Superlogical or by watching for a second keyring version while the InRelease signer is still `E28636AC…307A7`.
Disposition: Addressed — operator 2026-12-22 chose the reduced design: R2–R5 dropped, R1 kept (revision at the commit that adds this line).

### Ergonomics

Finding: Premise verified; rex 1.1.0's `repair_apt_pin` rewrites the pin only when it is exactly the old three-line text, and its `try-restart` targets the inactive system units, not the user `rex.service`. (1) The failure class stays silent: `-t update` exits 0 while `rex` is held back, and the next new vendor dependency freezes it again; a doctor WARN when `rex`'s installed version is not its candidate would make it self-reporting. (2) R5's rc 1 WARN cannot be cleared by its own remedy if the vendor ships old and new keys together (`_keyring_has_pinned_fpr` returns 1 for two primaries). (3) R6 vs the absent cases, as above. (4) Later upgrades arrive through `nala full-upgrade`, which prints no stale-server warning; only doctor does.
Assumption: a rotated `rex-archive-keyring` holds exactly one primary key and ships before the repo switches signers; settled by asking Superlogical or by counting `pub:` lines in the next keyring version.
Disposition: Addressed — operator 2026-12-22: held-back rex now reported by doctor (new R2); the packaged-key check it critiqued is dropped.

### Risk

Finding: Premise verified, including a simulated four-stanza pin (`apt-cache policy` and `apt-get -s full-upgrade` with a scratch `PreferencesParts`: keyring candidate 2026.09.18 at 500, rex 1.1.0, Ubuntu's rex at -1) and workstation's matching state. (1) R5 watches a file apt does not trust, while the file apt does trust (`rex.sources`' `Signed-By:`) is unwatched; the keyring postinst's comments treat `rex.sources` as the vendor's migration target, so a future keyring version could repoint it, unattended through `nala full-upgrade`, breaking N1 silently. (2) Ordering: the pin is written before the source, so a run that fails between them makes the keyring installable while the old `rex.sources` still names the regular file; R4 is silent on a failed `rm`. R5's "absent" case is vacuous against R6. R5 is the excess; the migration is about the right size.
Assumption: future `rex-archive-keyring` and `rex` maintainer scripts keep their current scope and never edit `rex.sources`; settled per release by diffing `postinst`, or by asking Superlogical.
Disposition: Addressed — operator 2026-12-22: the packaged-key check and keyring rename are dropped, so the unwatched-source and pin-ordering findings no longer apply (no trust hand-off remains; both keyrings hold the same pinned key).

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

### Round 2

Reviewed at commit: `ff44fb37af3c4cb1a2bd40c5018d4f37d4e37862` (all three lenses re-run after the round-1 reduction)

#### Goal-Fit

Finding: §3 and the old R2 (the doctor check) duplicate `_update_apt_kept_back_check` (`lib/workflows.sh:857`, dotfiles#388), which already WARNs `N package(s) kept back: <names>` after nala, for any package. The Problem's "silent" premise is false. Simpler path: R1 and its test alone, plus V1/V2. Optional: make the kept-back detail line name the pin when the package is `rex`.
Assumption: the design assumes the existing kept-back signal never reached the operator; the 2026-12-21 `-t update` (about 16:35Z) and the rex 1.1.0 .deb's server mtime (about 16:12Z) point both ways.
Disposition: Addressed — operator 2026-12-22 "Yes" to cutting the spec to the pin stanza alone: §3, the old R2 and its tests removed; the Problem now records the existing WARN. The detail-line tweak was not taken.

#### Ergonomics

Finding: The old R2 would WARN falsely most days: `apt-daily.timer` refreshes the lists and the `snapshot` channel publishes several builds a day, so `Installed:` differs from `Candidate:` whenever `-t doctor` runs before the next `-t update`. Its remedy points at the heavy `-t developer` and cannot clear a truly held package. A held-back `rex` is already reported by `-t update`.
Assumption: the design assumes `Installed:` ≠ `Candidate:` means held back, not merely not yet upgraded; refuted by sampling `apt-cache policy rex` daily without upgrading.
Disposition: Addressed — operator 2026-12-22 "Yes" to cutting the spec to the pin stanza alone: §3 and the old R2 removed.

#### Risk

Finding: §3 is redundant with `_update_apt_kept_back_check` and false-firing. §1 and §2 are sound: `sudo mv -f` replaces the postinst link, never its target; the rc 1 `rm -f` removes only the link; the keyring package's purge `postrm` removes only its own link; rex 1.1.0's `repair_apt_pin` leaves the four-stanza pin alone; a simulated pin resolves `Inst rex-archive-keyring (2026.09.18)` and `rex 1.1.0~alpha.3579`, 0 not upgraded.
Assumption: "the incident was silent", the whole justification for §3; settled by whether that day's `-t update` apt row showed `1 package(s) kept back: rex` (verified 2026-12-22: `apt-get -s full-upgrade` on claude prints `The following packages have been kept back: rex`).
Disposition: Addressed — operator 2026-12-22 "Yes" to cutting the spec to the pin stanza alone: §3 and the old R2 removed; §1 and §2 unchanged.

#### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

Round 2's revision only removes text (§3, the old R2 and its tests); the old R3 is now R2; §1, §2 and R1 were clean in both rounds. No round 3 runs; the external review is the re-review.

## External Review

### Round 1 (reviewed at `964af31264289ce9733c9c24f315ecabf9d1f232`)

Report: [round1.md](2026-12-22-rex-apt-keyring-dependency-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | §2 now says the key match is exact for 2026.09.18 only and that `REX_GPG_FPR` is checked at each `-t developer` run, not continuously; new R3 requires the `lib/constants.sh` `REX_GPG_FPR` comment to say so | unjudged | |
| F1.2 | Fixed | new R3 requires the `_install_ubuntu_rex` header and inline pin comments and the bats pin test title to describe the four-stanza pin | unjudged | |
| F1.3 | Fixed | V2 now runs `sudo apt-get update --error-on=any` and requires exit 0 | unjudged | |

Also corrected from the report's measurements: §1 now states `repair_apt_pin`'s exact one-record match text in place of "the old three-line text".

Stopped: reviewer recommended stopping in round 1

## Amendments

- finding R3 (2026-12-22, reviewer both): DIFFERS — The header comment (2192), test title (7516) and REX_GPG_FPR comment (constants.sh:234-237) match, but the inline comment above the pin printf names the rex-archive-keyring stanza without its priority 500 and without describing four stanzas, which R3 requires of both comments.
- R3 reviewed: fixed by "fix(spec-alignment): name four pin stanzas in comment"

## Spec alignment (2026-12-22)

- spec: docs/superpowers/specs/2026-12-22-rex-apt-keyring-dependency-design.md
- anchor: 5d05543582f085ec9e39eaa375969a16fb1735aa
- in scope: R1, R2, R3
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |

### Reviewed

- R3 reviewed: fixed by "fix(spec-alignment): name four pin stanzas in comment"

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded

## Post-merge verification (2026-12-22)

- V1: `PATH="/home/linuxbrew/.linuxbrew/bin:${PATH}" ./setup_env.sh -t developer` exited 0 on claude and on workstation (dotfiles b6e96a1b). Both report `apt-cache policy rex` `Installed: 1.1.0~alpha.3642`, `rex-archive-keyring` `Installed: 2026.09.18` (`dpkg -s`: `install ok installed`), and the four-stanza `/etc/apt/preferences.d/rex`. The keyring package's postinst linked `/etc/apt/keyrings/rex-archive-keyring.gpg` to `/usr/share/keyrings/rex-archive-keyring.gpg`, as §2 expects. `rex.service` was not restarted; dotfiles printed its stale-server WARN on both hosts.
- V2: `sudo apt-get update --error-on=any` exited 0 on both hosts with no `W:` or `E:` line. `rex.sources` (`pkgs.superlogical.com`) redirects to `dl.superlogical.com`.
