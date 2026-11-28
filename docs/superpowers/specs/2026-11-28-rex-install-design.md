# Install Superlogical Rex on the development machines

- **Date:** 2026-11-28
- **Status:** Draft

## Problem

The operator uses Rex, Superlogical's terminal multiplexer (beta), and wants it on the macOS
development machines and on the Linux workstations `claude` and `workstation`; after review
the operator widened that to every `HAS_DEVTOOLS` machine. Today it is on
two machines only, both installed by hand:

- `claude`: package `rex` 0.1.0~alpha.2714 from Superlogical's apt repo, set up on 2026-11-27
  with `/etc/apt/sources.list.d/rex.sources`, `/etc/apt/keyrings/rex-archive-keyring.gpg` and a
  pin in `/etc/apt/preferences.d/rex`.
- the Studio: `/Applications/Rex.app` 0.1.0 (build 2181), installed 2026-11-27.

`workstation` and the laptop have no Rex (measured 2026-11-28).

## Measurements (2026-11-28)

- **Two unrelated tools share the name.** On `claude`, `apt-cache policy rex` lists Ubuntu
  resolute/universe `rex` 1.16.1-1 (the Perl remote-execution tool "Rex") beside Superlogical's
  0.1.0~alpha.2714. Homebrew's `rex` formula (`brew info rex`: stable 1.16.1, "Command-line tool
  which executes commands on remote servers", rexify.org) is the same Perl tool. So
  `brew install rex` installs the wrong program, and on Ubuntu only an apt pin keeps
  Superlogical's package selected.
- **The Linux repo.** `claude`'s hand setup: deb822 source `Types: deb`,
  `URIs: https://pkgs.superlogical.com/rex/apt`, `Suites: snapshot`, `Components: main`,
  `Signed-By: /etc/apt/keyrings/rex-archive-keyring.gpg`. Pin file:
  `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`, then
  `Package: rex` / `Pin: release *` / `Pin-Priority: -1`. The keyring holds one primary key,
  `E28636AC71905C6DDE40C1EDFAA6B80F641307A7` ("Superlogical Package Signing
  <hello@superlogical.com>", rsa4096, created 2026-09-18, expires 2036-09-15) with signing subkey
  `E032B88AE0C279B9EA9BDF27C00363666EE29BCE` (expires 2028-09-17). The install commands and key
  URL sit behind Superlogical's Discord login; `https://pkgs.superlogical.com/rex/apt/` and every
  key path tried answer 30x. Linux ships the Rex server only.
- **The macOS app.** Superlogical's tester welcome message gives
  `https://blob.superlogical.com/download/rex-app/preview/latest.dmg` (preview channel). A plain
  `curl -I` returns 200 with no login: `Rex.dmg`, `application/x-apple-diskimage`, 76,986,903
  bytes, `last-modified` 2026-11-27. It is a moving "latest" with no version in the name and no
  published checksum. Downloaded on the Studio (macOS 27.2.1): `spctl -a -t open` accepts the dmg
  and `spctl -a -t exec` the app, both "Notarized Developer ID",
  `Developer ID Application: Superlogical, Inc. (AG92C3PT77)`; `codesign -dv` gives
  `Identifier=com.superlogical.rex`, `TeamIdentifier=AG92C3PT77`; the app is universal
  (x86_64, arm64), `LSMinimumSystemVersion` 15.0, version 0.1.0 build 2181; no stapled ticket.
  The dmg holds `Rex.app` and an `Applications` link.
- **The app updates itself.** `/Applications/Rex.app` on the Studio carries
  `Sparkle.framework` and `SUFeedURL` `https://blob.superlogical.com/public/rex-app/preview/appcast.xml`.
- **Rex's Claude integration writes into ai-config.** On the Studio, `rex skill setup` (run by
  the operator) left ai-config's checkout dirty: `.claude/settings.json` gained a SessionStart
  hook `/bin/sh -c 'rex __internal session-start --agent claude --feature-session-naming=false
  2>/dev/null || true'` (timeout 5), and an untracked `.claude/skills/rex/SKILL.md` stub
  ("Installed by \"rex skill setup\"", it tells Claude to run `rex __internal skill`). It wrote
  there because `~/.claude/settings.json` and `~/.claude/skills` are symlinks into
  `~/git-repos/personal/ai-config/.claude/`. `claude`'s ai-config checkout is clean, so the setup
  never ran there.
- **The Linux package enables nothing.** `claude`'s `/var/lib/dpkg/info/rex.postinst` says a
  first install enables nothing, and `/usr/lib/systemd/user/rex.socket` says to run
  `systemctl --user enable --now rex.socket` and that the server stops at logout unless lingering
  is on. `claude` carries both by hand: `systemctl --user is-enabled rex.socket` is `enabled`
  (active) and `loginctl show-user $USER -p Linger` is `Linger=yes`; `workstation` also has
  `Linger=yes`. The postinst restarts system units only, so an upgrade does not kill running user
  sessions.
- **The vendored key verifies the live repo.** `gpgv --keyring <claude's keyring>` on
  `https://pkgs.superlogical.com/rex/apt/dists/snapshot/InRelease` (302 to Superlogical's blob
  store) gives a good signature from subkey `E032B88AE0C279B9EA9BDF27C00363666EE29BCE`. The armored
  export, dearmored, is byte-identical to `claude`'s keyring (`cmp`), and the repo's
  `_keyring_has_pinned_fpr` accepts it for `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`.
- **A curl download carries no quarantine flag.** `xattr -l` on the curl-downloaded dmg on the
  Studio is empty, so Gatekeeper never assesses an app copied from it; an explicit `spctl` check
  is the only notarization gate. `codesign --verify --deep --strict` on the mounted app reports
  "valid on disk" and "satisfies its Designated Requirement"; the image holds only
  `.background.png`, `.DS_Store`, an `Applications` link and `Rex.app`, and has no licence
  agreement (`hdiutil imageinfo`). `hdiutil attach`/`detach` print a deprecation warning on macOS
  27.2.1 pointing at `diskutil image attach`.
- **App ownership matters for Sparkle.** On the Studio `/Applications` is `root admin drwxrwxr-x`,
  `/Applications/Rex.app` is owned by the operator (`bruce admin`), the operator is in `admin`,
  and `defaults read com.superlogical.rex` has `SUAutomaticallyUpdate = 1`. A root-owned copy
  would make Sparkle ask for a password on every update.
- **Where HAS_DEVTOOLS reaches.** `config/profiles.sh` gives `devtools` to `linux_workstation`
  (`claude`, `workstation`), `wsl2_workstation` (`cruncher`), `personal_laptop` (laptop) and
  `mac_workstation` (`studio`, `reception`, `ratna`). The operator chose to install Rex on all of
  them (2026-11-28).
- **No precedent.** No code in `lib/`, `scripts/` or `setup_env.sh` installs from a dmg or checks
  `codesign`/`spctl` today.


## Design

Rex installs on every `HAS_DEVTOOLS` machine (operator's choice): the Linux server on `claude`,
`workstation` and `cruncher`, and the macOS app on the Studio, the laptop, `reception` and
`ratna`.

### Linux

1. **Vendored key.** `keys/superlogical-rex.asc`, the armored export of `claude`'s
   `/etc/apt/keyrings/rex-archive-keyring.gpg` (primary key and signing subkey), and
   `REX_GPG_FPR="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"` in `lib/constants.sh`. Its provenance
   is trust on first use: the key URL is behind Superlogical's login, so the operator's
   installed keyring is the source, checked against the live `InRelease` signature.
2. **`_install_ubuntu_rex`** in `lib/linux_ubuntu.sh`, in this order:
   1. build `/etc/apt/keyrings/rex-archive-keyring.gpg` with
      `_build_pinned_keyring <key> <keyring> "${REX_GPG_FPR}"`; on a non-zero return, warn and
      return 1 without writing anything else;
   2. write `/etc/apt/preferences.d/rex` with exactly two stanzas, the Superlogical one first:
      `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`, a blank line,
      `Package: rex` / `Pin: release *` / `Pin-Priority: -1` (first match wins, so the order is
      load-bearing);
   3. write `/etc/apt/sources.list.d/rex.sources`: `Types: deb`,
      `URIs: https://pkgs.superlogical.com/rex/apt`, `Suites: snapshot`, `Components: main`,
      `Signed-By: <the keyring>`;
   4. `sudo -H apt update`, then
      `sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" rex -y`;
   5. as the invoking user, without sudo, `systemctl --user enable --now rex.socket`; a failure
      (for example no user systemd on WSL) warns naming the command and does not fail the install.
   The pin goes in before the source, so no `apt update` ever sees the source unpinned. Every
   path (key, keyring, preferences dir, sources dir) resolves through `_bats_seam`, and the
   `systemctl` binary through a `_REX_SYSTEMCTL` seam, so a test reaches neither `/etc/apt` nor
   the user manager. It does not change linger.
3. **Caller.** `install_ubuntu_packages` calls it when `HAS_DEVTOOLS` is set; a failure warns
   and makes the function return 2 (partial), like the other optional installs.

Behaviour that follows from the pin and is intended: `-t update`'s `nala full-upgrade` moves
Rex to each new snapshot build, and at priority 1001 apt also downgrades to Superlogical's
version if Superlogical withdraws a build, the Linux counterpart of Sparkle on macOS.

### macOS

4. **`_install_macos_rex`** in `lib/macos.sh`, run without sudo:
   - returns 0 without doing anything when `/Applications/Rex.app` exists. Sparkle owns updates;
     dotfiles never replaces or modifies an installed app;
   - warns and returns 1 when `/Applications` is not writable by the user (a non-admin account),
     never falling back to sudo;
   - downloads `https://blob.superlogical.com/download/rex-app/preview/latest.dmg` into a private
     temporary directory, attaches it with `hdiutil attach -readonly -nobrowse -noautoopen
     -mountpoint <tmp>/mnt < /dev/null` (deprecated on macOS 27 but present; `diskutil image
     attach` is not on every supported release);
   - verifies the image's `Rex.app` with `/usr/bin/codesign --verify --deep --strict
     -R='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" and identifier
     "com.superlogical.rex"'` and `/usr/sbin/spctl -a -t exec`; the trust anchor is the
     Developer ID team plus notarization, because the URL is a moving "latest" with no published
     digest and a curl download skips Gatekeeper;
   - copies it with `ditto` to a staging name inside `/Applications`
     (`/Applications/.Rex.app.dotfiles-staging`), verifies the staged copy with the same
     `codesign` requirement, then renames it to `/Applications/Rex.app`;
   - always detaches the image and removes the temporary directory and any staging copy; any
     failed step warns naming the step and leaves `/Applications/Rex.app` absent;
   - every input resolves through a seam honoured only under bats: the Applications dir
     (`_REX_APPS_DIR`), the URL (`_REX_DMG_URL`), the temporary root (`_REX_TMP_ROOT`, since BSD
     `mktemp -d` with a template ignores `TMPDIR`), and the `curl`, `hdiutil`, `codesign`,
     `spctl` and `ditto` binaries (`_REX_*_BIN`).
5. **Caller.** `install_macos_casks` calls `_install_macos_rex` as its first statement when
   `HAS_DEVTOOLS` is set, so a later `brew bundle` failure cannot skip it; its failure warns and
   does not change `install_macos_casks`'s return status.
6. **Never a Homebrew `rex`.** No Brewfile names `rex` as a whole word; a test pins that.

### Claude integration

7. **Owned by ai-config, not this change.** The operator chose to commit Rex's SessionStart hook
   and skill stub to ai-config (an ai-config PR, since it changes `hooks`), where every machine
   gets them and the hook is a no-op without `rex`. This change never runs `rex skill setup` or
   writes under `~/.claude`. Once the ai-config PR merges, the Studio's uncommitted copy is
   discarded for the merged one.

### Records

8. **ADR-0064** `docs/adr/0064-superlogical-rex-install.md`: the first dmg install and its
   signature-anchored trust (designated requirement, notarization, staged verified copy, no
   sudo); the apt pin and its stanza order against Ubuntu's same-named package; the vendored key,
   its trust-on-first-use provenance and its subkey expiry; install-only-when-absent on macOS
   because Sparkle updates the app; the snapshot (Linux) and preview (macOS) channel split; the
   user socket enable; the HAS_DEVTOOLS scope, work Macs and `cruncher` included.

### Rollout

`claude` and the Studio already have Rex; on `claude` the run rewrites identical files and finds
the socket already enabled. The others get it at their next `./setup_env.sh -t developer` (Linux)
or `./setup_env.sh -t setup --brew-install` (macOS). `-t update` installs neither, though it
upgrades the Linux package once present.

### Not handled

- Key rotation: the signing subkey expires 2028-09-17. Every `-t developer` reinstalls the
  vendored key, so a re-signed repo fails `apt update` for this source until the vendored export
  is refreshed. A Backlog row tracks it.
- A login-free key URL, if Superlogical publishes one.
- Linger: `claude` and `workstation` have it; dotfiles does not set it, so on a host without it
  Rex sessions end at logout.

## Requirements

- **R1.** `keys/superlogical-rex.asc` exists, its primary key fingerprint equals `REX_GPG_FPR` in
  `lib/constants.sh` (`E28636AC71905C6DDE40C1EDFAA6B80F641307A7`), and it carries a signing
  subkey.
- **R2.** `_install_ubuntu_rex` builds the keyring with `_build_pinned_keyring` and
  `REX_GPG_FPR`, and writes no pin, source or package when that call returns non-zero.
- **R3.** `_install_ubuntu_rex` writes `preferences.d/rex` with the stanza `Package: rex` /
  `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001` first and `Package: rex` /
  `Pin: release *` / `Pin-Priority: -1` second, before it writes the source.
- **R4.** `_install_ubuntu_rex` writes `rex.sources` with `Types: deb`,
  `URIs: https://pkgs.superlogical.com/rex/apt`, `Suites: snapshot`, `Components: main` and a
  `Signed-By:` naming the keyring it built.
- **R5.** `_install_ubuntu_rex` installs with `sudo -H DEBIAN_FRONTEND=noninteractive apt install
  "${APT_CONFFILE_OPTS[@]}" rex -y`, then runs `systemctl --user enable --now rex.socket` without
  sudo, and a failure of that last command warns without failing the function.
- **R6.** Every path `_install_ubuntu_rex` writes and the `systemctl` it runs resolve through
  seams honoured only under bats.
- **R7.** `install_ubuntu_packages` calls `_install_ubuntu_rex` only when `HAS_DEVTOOLS` is set,
  and its failure makes `install_ubuntu_packages` return 2 with a warning.
- **R8.** `_install_macos_rex` makes no change when `<Applications>/Rex.app` exists, and a test
  shows it with every network and tool seam set to a stub that fails the test if called.
- **R9.** `_install_macos_rex` installs only when `/usr/bin/codesign --verify --deep --strict -R=`
  with the requirement `anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" and
  identifier "com.superlogical.rex"` and `/usr/sbin/spctl -a -t exec` both accept the image's
  app, copies it to a staging name inside the Applications dir, re-verifies the staged copy with
  the same requirement, and renames it to `Rex.app`.
- **R10.** On any failed step `_install_macos_rex` warns naming the step, leaves no `Rex.app` and
  no staging copy, detaches the image, removes its temporary directory, and never uses sudo.
- **R11.** Tests cover `_install_macos_rex` both ways in one harness: stubs accepting the app
  result in `Rex.app` in the Applications seam; a `codesign` stub rejecting the requirement
  leaves it absent, with the stub's call recorded so the rejection, not an earlier step, is
  proven to be the cause.
- **R12.** `install_macos_casks` calls `_install_macos_rex` as its first statement only when
  `HAS_DEVTOOLS` is set, and its failure does not change `install_macos_casks`'s return status.
- **R13.** No line in `Brewfile`, `Brewfile.gui` or `Brewfile.devtools` names `rex` as a whole
  word, and a test asserts it.
- **R14.** `docs/adr/0064-superlogical-rex-install.md` exists, is listed in `docs/adr/README.md`,
  and names the team identifier `AG92C3PT77`, the key fingerprint, the pin and its stanza order,
  the trust-on-first-use key provenance, and the Sparkle install-only-when-absent rule.
- **R15.** A Backlog row in `docs/superpowers/README.md` records the vendored key's subkey expiry
  (2028-09-17) and the refresh it needs.
- **V1.** After merge, `./setup_env.sh -t developer` on `workstation` leaves `apt-cache policy
  rex` showing Superlogical's version installed, `rex version` running and `systemctl --user
  is-active rex.socket` reporting `active`.
- **V2.** After merge, `./setup_env.sh -t developer` on `claude` leaves `rex.sources` and
  `preferences.d/rex` byte-identical to the hand-installed ones and the keyring holding primary
  key `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`.
- **V3.** After merge, `./setup_env.sh -t setup --brew-install` on the laptop installs
  `/Applications/Rex.app`, owned by the user, accepted by the R9 requirement; a second run leaves
  its modification time unchanged.
- **V4.** `gpgv` with a keyring built from `keys/superlogical-rex.asc` verifies the live
  `dists/snapshot/InRelease`.
- **N1.** Nothing runs `brew install rex` or adds a Homebrew tap for Rex.
- **N2.** `_install_macos_rex` never replaces or modifies an existing `/Applications/Rex.app`.
- **N3.** No change to `run_update`.
- **N4.** No test writes to the real `/etc/apt`, `/Applications` or the user's systemd manager,
  or downloads from the network.
- **N5.** Nothing in this change runs `rex skill setup` or writes under `~/.claude` or
  ai-config's `.claude/`.
- **N6.** No `sudo` in `_install_macos_rex`, and no change to linger.

## Multi-Lens Review

Reviewed at commit: `6e5fcd2e`

### Goal-Fit

Finding: The macOS installer had no in-scope consumer (the Studio already has Rex) and the
`HAS_DEVTOOLS` gate reached `reception`, `ratna` and `cruncher`, which the spec never named.
Every macOS test passed with an empty function; no positive case. ADR content repeated the spec.
Linux half worth building.
Assumption: "macOS development machines" means `HAS_DEVTOOLS` Macs, and a scripted install is
wanted there; settled by asking the operator.
Disposition: Addressed (operator, 2026-11-28: scope = every HAS_DEVTOOLS machine, scripted on
both OSes). Targets named in Design and Measurements; R11 adds the positive and negative
macOS cases in one harness; R8 proves the early return with fail-if-called stubs.

### Ergonomics

Finding: The package enables nothing; `claude` works because the user socket and linger were
enabled by hand, so `workstation` would get an unusable server and V1 would pass on it. Calling
Rex at the end of `install_macos_casks` lets any bundle failure skip it silently. Gate wider than
targets. Tests vacuous. sudo vs user-owned app decides whether Sparkle can update silently.
Assumption: `apt install rex` alone gives a usable host; refuted by the unit text and `claude`'s
hand steps.
Disposition: Addressed (operator, 2026-11-28: enable the socket). Design 2 step 5 and R5 enable
`rex.socket` as the user; V1 checks it active; linger measured on `claude` and `workstation`;
caller moved to the first statement (R12); no sudo, non-admin warning (Design 4, N6).

### Risk

Finding: Same gate finding. A failed copy leaves a partial app the absence check never repairs;
copy to a staging name, verify, rename. R12-style tests pass without the check running unless
seams are named and a positive control exists. Parse-free trust: a designated requirement and
absolute `codesign`/`spctl` paths. `hdiutil` deprecated on macOS 27. `nala full-upgrade` moves
and can downgrade Rex; the vendored key is re-installed every run and goes stale when the subkey
rotates. Key provenance is trust on first use. Trust checks measured valid on the Studio; the
curl download has no quarantine flag, so `spctl` is the only notarization gate.
Assumption: `HAS_DEVTOOLS` is the wanted set; settled by the operator (yes, all of it).
Disposition: Addressed (operator, 2026-11-28). Staged verified copy and cleanup (R9, R10);
seams named (Design 4); designated requirement and absolute paths (R9); `hdiutil` kept with
`< /dev/null`, deprecation recorded; upgrade/downgrade stated as intended; key expiry in Not
handled and R15; TOFU provenance in Design 1 and R14; V4 checks the live signature.

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.
