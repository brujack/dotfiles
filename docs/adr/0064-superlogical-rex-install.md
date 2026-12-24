# ADR-0064: Install Superlogical Rex from its signed apt repo and notarized dmg

**Date:** 2026-11-28
**Status:** Accepted

## Context

Superlogical Rex is a developer tool that publishes an apt repository for Linux and a notarized
disk image for macOS. Two unrelated tools share the name `rex`. Ubuntu's universe archive and
Homebrew's `rex` formula are both the Perl remote-execution tool. A plain `apt install rex` or
`brew install rex` installs the wrong program without any error, so neither command is ever used
for Superlogical Rex.

Neither channel offers the usual anchor for trust. The apt repository publishes its signing key
at a URL that can change underneath us. The macOS `latest.dmg` is a preview-channel file at a
moving URL with no published checksum, so a pinned sha256 (ADR-0046) cannot work. Each platform
needs an install whose trust comes from a property we can verify at the moment of install.

The operator decided that every `HAS_DEVTOOLS` host gets Rex: `claude`, `workstation` and
`cruncher` on Linux, and the Studio, laptop, reception and ratna on macOS.

## Decision

Add `_install_ubuntu_rex` (`lib/linux_ubuntu.sh`) and `_install_macos_rex` (`lib/macos.sh`), each
called on every `HAS_DEVTOOLS` host, with a stale-server check in `-t doctor`.

### Linux

- **Key pin.** Fetch the key live from `https://pkgs.superlogical.com/rex/keys/rex.asc` and accept
  it only if its primary fingerprint is `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`
  (`REX_GPG_FPR`). On a mismatch the keyring and the source file are removed, but the apt pin is
  kept: without it apt would make Ubuntu's Perl `rex` the install candidate.
- **Three-stanza pin.** `Package: rex` at `Pin-Priority: 1001` for origin `pkgs.superlogical.com`;
  then `Package: rex` with `Pin: release *` at `-1`; then `Package: *` for origin
  `pkgs.superlogical.com` at `-1`, so the repository can supply only `rex`. Only the two
  `Package: rex` stanzas are order-sensitive, because apt uses the first matching specific-form
  record.
- **Source.** A deb822 source file with `Architectures` set. Pin and source are written
  atomically.
- **Update.** `apt-get update --error-on=any` limited to this one source, so a bad key or
  unreachable repository fails visibly instead of leaving a stale index.
- **Channel.** The snapshot channel. `-t update` upgrades it. Priority 1001 also downgrades the
  package if a build is withdrawn, which is intended.
- **Service.** `systemctl --user enable --now rex.socket`, skipped on hosts without systemd.
  Linger is left untouched.
- **Stale server.** After an upgrade the lingering user server keeps running the old binary.
  `_rex_server_stale` detects it; setup and `_doctor_check_rex_server` warn and print
  `systemctl --user restart rex.service`. The restart ends open sessions, so nothing restarts it
  automatically.
- **Signer remedy.** `_apt_signer_remedy` has an arm for `pkgs.superlogical.com`.

### macOS

- **Trust basis.** With no checksum to pin, trust is the Developer ID team `AG92C3PT77` plus
  notarization. The install runs `/usr/bin/codesign --verify --deep --strict` with the designated
  requirement `anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" and identifier
"com.superlogical.rex"`, and `/usr/sbin/spctl -a -t exec`, on the mounted image and again on the
  staged copy. A `curl` download carries no quarantine flag, so Gatekeeper would never check it
  otherwise.
- **Staging.** Copy to a staged path, remove any leftover first, re-check that the destination is
  absent, then rename into place.
- **Install once.** Install only when `/Applications/Rex.app` is absent, because Sparkle updates
  the app itself.
- **No sudo.** A root-owned app would make Sparkle prompt for credentials on every update.
- **Detach.** Retried with `-force`. A still-mounted image is left in place and named in the
  message; it is never removed through.

Alternatives rejected:

- **`apt install rex` or `brew install rex`.** Installs the Perl tool.
- **Trust the key without a fingerprint.** The key URL is fetched live, so the fingerprint is the
  only check.
- **Remove the pin on a key mismatch.** Leaves Ubuntu's Perl `rex` as the candidate.
- **Pin a dmg sha256 on macOS.** The URL moves and no checksum is published.

## Consequences

- **Deprecated `hdiutil`.** The macOS path mounts the image with `hdiutil`, which Apple has
  deprecated. The superpowers Backlog carries a row for replacing it.
- **Rex's Claude integration is out of scope.** The SessionStart hook and the skill stub belong
  to ai-config, not dotfiles. This install only provides the binary and its service.
- **Sparkle owns macOS updates.** `-t update` never touches an installed `Rex.app`.
- **A running Linux server can lag the package.** The warning is the only mechanism; an operator
  must run the restart command knowingly.
- **Preview-channel trust is a property of the signer.** A compromise of the `AG92C3PT77`
  Developer ID would pass the check.
- **Rex is proprietary beta software.** Neither the apt Packages file, the dmg nor the vendor's
  documentation states a licence; installing it accepts Superlogical's beta terms, which the
  operator chose to do.

## Amendment (2026-12-22)

The pin is now four stanzas. rex 1.1.0 added `Depends: rex-archive-keyring (>= 2026.09.18)`,
which the origin-wide `-1` stanza blocked, so `Package: rex-archive-keyring` at
`Pin-Priority: 500` for origin `pkgs.superlogical.com` sits before `Package: *`. It is
specific-form, so it admits that one package only; every other package from the repository stays
at `-1`. The keyring package's `postinst` turns the dotfiles keyring at
`/etc/apt/keyrings/rex-archive-keyring.gpg` into a link to the packaged key (the same key), so
the `REX_GPG_FPR` check now runs at each `-t developer` run rather than holding continuously.
See `docs/superpowers/specs/2026-12-22-rex-apt-keyring-dependency-design.md`.

## Amendment (2026-12-23)

The only restart dotfiles performs is `rex-restart`, run by the operator: it confirms at a
terminal and waits for idle before restarting `rex.service`. `setup_user` links it into
`~/.local/bin` on a listed Linux host beside `repo-session`. Setup, update and doctor still
never restart `rex.service`. See `docs/superpowers/specs/2026-12-22-rex-safe-restart-design.md`.

## Related

- Spec: `docs/superpowers/specs/2026-11-28-rex-install-design.md`
- Plan: `docs/superpowers/plans/2026-11-28-rex-install.md`
