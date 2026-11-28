# Install Superlogical Rex on the development machines

- **Date:** 2026-11-28
- **Status:** Draft

## Problem

The operator uses Rex, Superlogical's terminal multiplexer (beta), and wants it on the macOS
development machines and on the Linux workstations `claude` and `workstation`. Today it is on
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
- **No precedent.** No code in `lib/`, `scripts/` or `setup_env.sh` installs from a dmg or checks
  `codesign`/`spctl` today.

## Design

### Linux (`claude`, `workstation`)

1. **Vendored key.** `keys/superlogical-rex.asc`, the armored export of `claude`'s
   `/etc/apt/keyrings/rex-archive-keyring.gpg` (primary key and signing subkey), and
   `REX_GPG_FPR="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"` in `lib/constants.sh`.
2. **`_install_ubuntu_rex`** in `lib/linux_ubuntu.sh`:
   - builds `/etc/apt/keyrings/rex-archive-keyring.gpg` with `_build_pinned_keyring <key>
<keyring> "${REX_GPG_FPR}"`, and returns non-zero without writing the source when it does
     not return 0;
   - writes `/etc/apt/sources.list.d/rex.sources` with exactly the five fields measured above
     (suite `snapshot`, the operator's choice, matching `claude`);
   - writes `/etc/apt/preferences.d/rex` with exactly the two stanzas measured above;
   - runs `sudo -H apt update` and then
     `sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" rex -y`;
   - every path (keyring, sources dir, preferences dir, key) resolves through `_bats_seam`, so a
     test can never reach the real `/etc/apt`.
     Writing the same bytes again is a no-op in effect, so re-runs are idempotent, and `claude`'s
     hand files are replaced by the same source and pin content.
3. **Caller.** `install_ubuntu_packages` calls it when `HAS_DEVTOOLS` is set; a failure warns
   and makes the function return 2 (partial), like the other optional installs.

### macOS (devtools Macs)

4. **`_install_macos_rex`** in `lib/macos.sh`, called at the end of `install_macos_casks` when
   `HAS_DEVTOOLS` is set:
   - returns 0 without doing anything when `/Applications/Rex.app` exists (Sparkle owns updates;
     dotfiles never overwrites the app);
   - otherwise downloads the dmg URL above into a private temporary directory, attaches it
     read-only and without browsing, and checks the `.app` inside;
   - installs only if `codesign --verify --deep --strict` passes, `codesign -dv` reports
     `TeamIdentifier=AG92C3PT77` and `Identifier=com.superlogical.rex`, and
     `spctl -a -t exec` accepts it; then copies it to `/Applications/Rex.app` with `ditto`;
   - always detaches and removes the temporary directory, and on any failure (download, attach,
     verification, copy) warns naming the step and installs nothing;
   - its failure warns and does not stop `install_macos_casks`.
     The trust anchor is the Developer ID team plus notarization, not a checksum: the URL is a
     moving "latest" with no published digest.
5. **Never a Homebrew `rex`.** No Brewfile names `rex`; a test pins that.

### Claude integration

7. **Owned by ai-config, not this change.** The operator chose to commit Rex's SessionStart hook
   and skill stub to ai-config (`.claude/settings.json` `hooks` change, so an ai-config PR), where
   every machine gets them and the hook is a no-op without `rex`. This dotfiles change installs
   only the server and the app, and never runs `rex skill setup` or writes under `~/.claude`.
   Once the ai-config PR merges, the Studio's uncommitted copy is discarded for the merged one.

### Records

6. **ADR-0064** `docs/adr/0064-superlogical-rex-install.md`: the first dmg install and its
   signature-anchored trust; the apt pin against Ubuntu's same-named package; the vendored key
   and its provenance (exported from `claude`'s operator-installed keyring because the key URL
   is login-gated); install-only-when-absent on macOS because Sparkle updates the app; the
   snapshot (Linux) / preview (macOS) channel split.

### Rollout

`claude` and the Studio already have Rex. `workstation` gets it at its next
`./setup_env.sh -t developer`, the laptop at its next `./setup_env.sh -t setup --brew-install`.
`-t update` installs neither (it installs no new package or app).

### Not handled

- Key rotation: the subkey expires 2028-09-17; a refreshed key needs a new vendored export.
- A login-free Linux key URL, if Superlogical publishes one later.
- Other Linux or WSL hosts: `HAS_DEVTOOLS` gates it, so a devtools WSL host would also install
  it; the server is harmless there.

## Requirements

- **R1.** `keys/superlogical-rex.asc` exists and its primary key fingerprint is
  `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`, the value of `REX_GPG_FPR` in `lib/constants.sh`.
- **R2.** `_install_ubuntu_rex` builds the keyring with `_build_pinned_keyring` and
  `REX_GPG_FPR`, and writes no source, pin or package when that call returns non-zero.
- **R3.** `_install_ubuntu_rex` writes a `rex.sources` with `Types: deb`,
  `URIs: https://pkgs.superlogical.com/rex/apt`, `Suites: snapshot`, `Components: main` and
  `Signed-By:` naming the keyring it built.
- **R4.** `_install_ubuntu_rex` writes a `preferences.d/rex` holding `Package: rex` /
  `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001` and `Package: rex` /
  `Pin: release *` / `Pin-Priority: -1`, before it installs the package.
- **R5.** `_install_ubuntu_rex` installs with `sudo -H DEBIAN_FRONTEND=noninteractive apt install
"${APT_CONFFILE_OPTS[@]}" rex -y`, and every path it writes resolves through `_bats_seam`.
- **R6.** `install_ubuntu_packages` calls `_install_ubuntu_rex` only when `HAS_DEVTOOLS` is set,
  and a failure makes it return 2 with a warning.
- **R7.** `_install_macos_rex` does nothing when `/Applications/Rex.app` exists.
- **R8.** `_install_macos_rex` copies `Rex.app` into `/Applications` only after
  `codesign --verify --deep --strict` passes, `codesign -dv` reports `TeamIdentifier=AG92C3PT77`
  and `Identifier=com.superlogical.rex`, and `spctl -a -t exec` accepts the app; any failed step
  warns, installs nothing, detaches the image and removes the temporary directory.
- **R9.** `install_macos_casks` calls `_install_macos_rex` only when `HAS_DEVTOOLS` is set, and
  its failure does not change `install_macos_casks`'s return status.
- **R10.** No file among `Brewfile`, `Brewfile.gui` and `Brewfile.devtools` names `rex`, and a
  test asserts it.
- **R11.** `docs/adr/0064-superlogical-rex-install.md` exists, is listed in `docs/adr/README.md`,
  and names the team identifier `AG92C3PT77`, the key fingerprint, the apt pin's reason and the
  Sparkle install-only-when-absent rule.
- **R12.** A test runs `_install_macos_rex` with a stubbed `codesign` reporting a team other than
  `AG92C3PT77` and asserts nothing is copied into the Applications seam.
- **V1.** After merge, `./setup_env.sh -t developer` on `workstation` leaves
  `apt-cache policy rex` showing Superlogical's version installed and `rex version` running.
- **V2.** After merge, `./setup_env.sh -t developer` on `claude` leaves `rex.sources` and
  `preferences.d/rex` byte-identical to the hand-installed ones, the keyring holding primary key
  `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`, and `rex` still at Superlogical's version.
- **V3.** After merge, `./setup_env.sh -t setup --brew-install` on the laptop installs
  `/Applications/Rex.app` with `TeamIdentifier=AG92C3PT77`, and a second run leaves it untouched.
- **N1.** Nothing runs `brew install rex` or adds a Homebrew tap for Rex.
- **N2.** `_install_macos_rex` never replaces or modifies an existing `/Applications/Rex.app`.
- **N3.** No change to `-t update` (`run_update`).
- **N4.** No test writes to the real `/etc/apt`, `/Applications` or downloads from the network.
- **N5.** Nothing in this change runs `rex skill setup` or writes under `~/.claude` or
  ai-config's `.claude/`.
