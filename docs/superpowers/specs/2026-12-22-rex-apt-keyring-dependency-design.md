# Rex apt keyring dependency: allow it, keep the fingerprint pin

- **Status:** Draft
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
that one package; every other package Superlogical's repo offers stays at -1.

### 2. A keyring the package never touches

dotfiles builds its fingerprint-pinned keyring at `${_keyrings}/rex-dotfiles.gpg`
(`/etc/apt/keyrings/rex-dotfiles.gpg` in production) with `_build_pinned_keyring`, exactly as
today, and `rex.sources` names that path in `Signed-By:`. The packaged keyring under
`/usr/share/keyrings/` is installed but no source names it, so apt trusts the Rex source only
through the key dotfiles verified. A vendor key rotation then fails `apt-get update` closed
until `REX_GPG_FPR` is bumped, as it does today.

The untrusted-key branch (`_build_pinned_keyring` rc 1) removes `rex-dotfiles.gpg` and
`rex.sources`, as it removes the keyring and source today.

### 3. Migration

After `rex.sources` is written with the new `Signed-By:`, and before `apt-get update`, the
step looks at the old path `${_keyrings}/rex-archive-keyring.gpg`:

- a regular file (the keyring older runs built): removed with `sudo rm -f`;
- a symlink whose target is exactly `/usr/share/keyrings/rex-archive-keyring.gpg` (the
  `postinst` link): removed with `sudo rm -f`;
- absent: nothing;
- anything else (another symlink, a directory): left alone, with
  `rex: left <path> alone (not the keyring dotfiles wrote nor the rex-archive-keyring link); remove it by hand once nothing names it`.

Writing the source first means apt never reads a `Signed-By:` that names a removed file.

### 4. Doctor

`-t doctor` on Linux with `HAS_DEVTOOLS`, when `/usr/share/keyrings/rex-archive-keyring.gpg`
exists (seam `_REX_PACKAGED_KEYRING`, honoured only under bats), checks it with
`_keyring_has_pinned_fpr` against `REX_GPG_FPR` in a throwaway gpg homedir:

- rc 0: PASS `rex packaged keyring matches REX_GPG_FPR`;
- rc 1: WARN `rex: Superlogical's packaged key (<path>) is not REX_GPG_FPR <fpr>; the vendor may have rotated its key: verify the new key out of band, then bump REX_GPG_FPR in lib/constants.sh and re-run ./setup_env.sh -t developer`;
- rc 2: WARN `rex: cannot read a primary key fingerprint from <path>`.

The file absent prints nothing. The check exists for the early signal: the packaged key
changes when the vendor rotates, before the signed repo does.

### 5. Upgrade on claude and workstation

After merge, `./setup_env.sh -t developer` on each host rewrites pin, keyring and source,
migrates the old keyring and installs `rex` 1.1.0 with `rex-archive-keyring`. The running
personal server keeps the old build until the operator restarts `rex.service`; dotfiles never
restarts it.

## Requirements

- **R1.** `_install_ubuntu_rex` writes `${_prefs}/rex` with exactly four stanzas in this order: `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`; `Package: rex` / `Pin: release *` / `Pin-Priority: -1`; `Package: rex-archive-keyring` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 500`; `Package: *` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: -1`.
- **R2.** `_install_ubuntu_rex` builds the pinned keyring at `${_keyrings}/rex-dotfiles.gpg` with `_build_pinned_keyring` against `REX_GPG_FPR`, and `rex.sources`' `Signed-By:` line is `Signed-By: ${_keyrings}/rex-dotfiles.gpg`.
- **R3.** On `_build_pinned_keyring` rc 1, `_install_ubuntu_rex` removes `${_keyrings}/rex-dotfiles.gpg` and `rex.sources` and returns 1.
- **R4.** After writing `rex.sources` and before `apt-get update`, `_install_ubuntu_rex` removes `${_keyrings}/rex-archive-keyring.gpg` when it is a regular file or a symlink whose target is exactly `/usr/share/keyrings/rex-archive-keyring.gpg`, does nothing when it is absent, and otherwise leaves it and logs `rex: left <path> alone (not the keyring dotfiles wrote nor the rex-archive-keyring link); remove it by hand once nothing names it`.
- **R5.** `-t doctor` on Linux with `HAS_DEVTOOLS`, when the packaged keyring (`/usr/share/keyrings/rex-archive-keyring.gpg`, seam `_REX_PACKAGED_KEYRING` under bats) exists, prints PASS `rex packaged keyring matches REX_GPG_FPR` when `_keyring_has_pinned_fpr` returns 0, WARN `rex: Superlogical's packaged key (<path>) is not REX_GPG_FPR <fpr>; the vendor may have rotated its key: verify the new key out of band, then bump REX_GPG_FPR in lib/constants.sh and re-run ./setup_env.sh -t developer` when it returns 1, and WARN `rex: cannot read a primary key fingerprint from <path>` when it returns 2; it prints nothing for this check when the file is absent, and removes its gpg homedir in every case.
- **R6.** Bats tests cover R1 to R5, each failing against master, including each R4 branch and each R5 return code, with every apt directory, the packaged keyring path and gpg reached only through seams.
- **V1.** After merge, `./setup_env.sh -t developer` on claude and on workstation ends with `apt-cache policy rex` showing `Installed: 1.1.0~alpha.3579` (or later), `dpkg -s rex-archive-keyring` installed, `/etc/apt/keyrings/rex-archive-keyring.gpg` absent, `rex.sources` naming `rex-dotfiles.gpg`, and `-t doctor` printing the R5 PASS.
- **V2.** `apt-get update` on both hosts after V1 exits 0 with no Superlogical warning.
- **N1.** No apt source, written or rewritten by dotfiles, names `/usr/share/keyrings/rex-archive-keyring.gpg`.
- **N2.** No Superlogical package other than `rex` and `rex-archive-keyring` becomes installable.
- **N3.** dotfiles never restarts `rex.service`.
