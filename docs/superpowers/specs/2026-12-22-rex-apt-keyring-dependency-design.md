# Rex apt keyring dependency: allow it, report a held-back rex

- **Status:** Draft (revised after Step 8 round 1)
- **Date:** 2026-12-22

## Problem

Superlogical's `rex` 1.1.0 (`1.1.0~alpha.3579`, channel `snapshot`) adds
`Depends: rex-archive-keyring (>= 2026.09.18)`. The apt pin that `_install_ubuntu_rex`
(`lib/linux_ubuntu.sh:2203`) writes to `/etc/apt/preferences.d/rex` gives every package from
`pkgs.superlogical.com` other than `rex` priority -1, so the dependency is not installable:

- `apt-get install --only-upgrade rex` on claude and workstation (2026-12-22) failed with
  `rex : Depends: rex-archive-keyring (>= 2026.09.18) but it is not installable`; both stay on
  `1.0.2~alpha.3117`.
- `-t update`'s `nala full-upgrade` keeps `rex` back for the same reason, indefinitely.
- `-t developer` on a host without Rex runs `apt install rex -y` against the same candidate,
  so it now installs nothing.

The keyring package (`rex-archive-keyring_2026.09.18_all.deb`, inspected with `dpkg-deb`
without installing) ships one file, `/usr/share/keyrings/rex-archive-keyring.gpg`, whose
primary key is `E28636AC71905C6DDE40C1EDFAA6B80F641307A7` (equal to `REX_GPG_FPR`), and no apt
source. Its `postinst` touches one path: when `/etc/apt/keyrings/rex-archive-keyring.gpg` is a
regular file, it replaces it with a symlink to the packaged key. That path is the keyring
dotfiles builds from the live key, pinned to `REX_GPG_FPR`, and names in `rex.sources`'
`Signed-By:`. Allowing the package as things stand would hand apt's trust for the Rex source to
the vendor package, and dotfiles' install step and the `postinst` would rewrite each other's
file on every run.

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
check are dropped (see Multi-Lens Review). Trust in the Rex repo key already means trusting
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
when it is exactly the old three-line text, so it leaves this file alone.

### 2. Keyring, unchanged

dotfiles keeps building its fingerprint-pinned keyring at
`/etc/apt/keyrings/rex-archive-keyring.gpg`, and `rex.sources` keeps naming it. When the
keyring package is installed or upgraded, its `postinst` turns that regular file into a link to
`/usr/share/keyrings/rex-archive-keyring.gpg`; the next `-t developer` renames a fresh regular
file over the link (`sudo mv -f`, which replaces the link, not its target). Both hold the same
key, so nothing about what apt trusts changes. A vendor rotation still fails closed: the next
`-t developer` fetches the new key, `_build_pinned_keyring` returns rc 1, and the existing
branch removes keyring and source with its "edit REX_GPG_FPR" message.

### 3. Doctor: a held-back rex is reported

The incident was silent: `-t update`'s `nala full-upgrade` kept `rex` back and exited 0. Any
future vendor dependency the pin does not allow repeats it. `-t doctor` on Linux with
`HAS_DEVTOOLS`, when `rex` is installed, reads `LC_ALL=C apt-cache policy rex` (seam
`_REX_APT_CACHE_BIN`, honoured only under bats):

- `Installed:` equals `Candidate:`: PASS `rex is at its apt candidate <version>`;
- they differ: WARN `rex: installed <installed>, apt candidate <candidate>; apt is holding it back (a dependency the dotfiles pin does not allow?): run ./setup_env.sh -t developer, then check apt-get -s install rex`;
- `Candidate: (none)`: WARN `rex: apt has no candidate for rex (the Superlogical source is missing or its key was refused): run ./setup_env.sh -t developer`;
- `apt-cache` fails or prints no `Installed:` line: WARN `rex: cannot read apt-cache policy rex`.

`Installed: (none)` prints nothing for this check. The check reads apt's cached lists, which
`-t update` refreshes before it upgrades.

### 4. Upgrade on claude and workstation

After merge, `./setup_env.sh -t developer` on each host rewrites the pin and installs `rex`
1.1.0 with `rex-archive-keyring`. The running personal server keeps the old build until the
operator restarts the user `rex.service`; dotfiles never restarts it, and rex's `postinst`
`try-restart` targets only the system units, inactive on both hosts.

## Requirements

- **R1.** `_install_ubuntu_rex` writes `${_prefs}/rex` with exactly four stanzas in this order: `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`; `Package: rex` / `Pin: release *` / `Pin-Priority: -1`; `Package: rex-archive-keyring` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 500`; `Package: *` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: -1`.
- **R2.** `-t doctor` on Linux with `HAS_DEVTOOLS`, when `rex` is installed, reads `LC_ALL=C apt-cache policy rex` (seam `_REX_APT_CACHE_BIN` under bats) and prints PASS `rex is at its apt candidate <version>` when `Installed:` equals `Candidate:`; WARN `rex: installed <installed>, apt candidate <candidate>; apt is holding it back (a dependency the dotfiles pin does not allow?): run ./setup_env.sh -t developer, then check apt-get -s install rex` when they differ; WARN `rex: apt has no candidate for rex (the Superlogical source is missing or its key was refused): run ./setup_env.sh -t developer` when `Candidate:` is `(none)`; WARN `rex: cannot read apt-cache policy rex` when the command fails or prints no `Installed:` line; and nothing for this check when `Installed:` is `(none)`.
- **R3.** Bats tests cover R1 and each R2 outcome; each R1 test and each R2 PASS or WARN test fails against master, and the `Installed: (none)` case is paired with a test in the same file that the same stub with a version installed prints output, so the silent case cannot pass with the check unwired.
- **V1.** After merge, `./setup_env.sh -t developer` on claude and on workstation ends with `apt-cache policy rex` showing `Installed: 1.1.0~alpha.3579` (or later), `dpkg -s rex-archive-keyring` installed, and `-t doctor` printing the R2 PASS.
- **V2.** `apt-get update` on both hosts after V1 exits 0 with no Superlogical warning.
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
