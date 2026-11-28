# Install Superlogical Rex on the development machines

- **Date:** 2026-11-28
- **Status:** Approved
- **Approved:** 2026-11-28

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
  `E032B88AE0C279B9EA9BDF27C00363666EE29BCE` (expires 2028-09-17). The key is public: with
  redirects followed, `https://pkgs.superlogical.com/rex/keys/rex.asc` and
  `.../rex/keys/rex-archive-keyring.gpg` return 200 (302 to Superlogical's blob store); the armored
  key has that primary fingerprint and subkey, and the binary keyring is byte-identical to
  `claude`'s (`cmp`). Superlogical's own installer `https://pkgs.superlogical.com/rex/install.sh`
  (public) fetches `$REPO/keys/rex-archive-keyring.gpg` and writes the same two pin records, plus
  `Architectures: $deb_arch` in the source; the repo publishes `amd64 arm64`. (An earlier draft
  said the key URL was login-gated; that came from probing paths under `/rex/apt/`, which 404.)
Linux ships the Rex server only.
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
- **The live key verifies the repo.** `gpgv` with `claude`'s keyring (byte-identical to the
  public `rex-archive-keyring.gpg`) on `https://pkgs.superlogical.com/rex/apt/dists/snapshot/InRelease`
  gives a good signature from subkey `E032B88AE0C279B9EA9BDF27C00363666EE29BCE`, and the repo's
  `_keyring_has_pinned_fpr` accepts the dearmored `rex.asc` for `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`.
- **The user server does not restart on upgrade.** On `claude` dpkg upgraded rex 0.1.0~alpha.2697
  to alpha.2714 at 2026-11-28 11:28, while `systemctl --user show rex.service` reports
  `ExecMainStartTimestamp` 2026-11-27 13:46 and `/proc/<MainPID>/exe` reads `/usr/bin/rex (deleted)`:
  with linger on, the server keeps running the old build until restarted, and restarting it ends
  open sessions.
- **A plain `apt update` hides a bad source.** Measured on `claude` (apt 3.2.1) with a local
  deb822 repo: a wrong `Signed-By` key exits 0 with a `W:` line when lists already exist, and 100
  with `--error-on=any`; an unreachable URI behaves the same. A `.sources` file is accepted as
  `Dir::Etc::sourcelist`.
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

1. **Constants.** `REX_GPG_FPR="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"` and
   `REX_KEY_URL="https://pkgs.superlogical.com/rex/keys/rex.asc"` in `lib/constants.sh`. No key
   file is committed: the key is fetched at install time and accepted only if its primary
   fingerprint matches, so a re-signed or extended signing subkey is picked up by re-running
   `-t developer`.
2. **`_install_ubuntu_rex`** in `lib/linux_ubuntu.sh`, in this order; each failure warns naming
   the step and returns 1:
   1. fetch `REX_KEY_URL` into a private temporary directory and build
      `/etc/apt/keyrings/rex-archive-keyring.gpg` with
      `_build_pinned_keyring <fetched key> <keyring> "${REX_GPG_FPR}"`; nothing else is written
      unless it returns 0;
   2. write `/etc/apt/preferences.d/rex` with exactly two stanzas, Superlogical's first:
      `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`, a blank line,
      `Package: rex` / `Pin: release *` / `Pin-Priority: -1` (first match wins, so the order is
      load-bearing);
   3. write `/etc/apt/sources.list.d/rex.sources`: `Types: deb`,
      `URIs: https://pkgs.superlogical.com/rex/apt`, `Suites: snapshot`, `Components: main`,
      `Architectures: <dpkg --print-architecture>`, `Signed-By: <the keyring>`;
   4. refresh only that source, the hashicorp way:
      `sudo -H apt-get update --error-on=any -o Dir::Etc::sourcelist=<rex.sources>
      -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0`, so a bad key or an outage fails
      this step instead of passing silently, and no other source can fail it;
   5. `sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" rex -y`;
   6. the user socket, as the invoking user without sudo: skipped with an informational line when
      `${SYSTEMD_RUN_DIR}` (`/run/systemd/system`) is absent (a systemd-less WSL, matching
      `_install_ubuntu_inotify`); otherwise `systemctl --user enable --now rex.socket`, and a
      failure (for example no user bus under `su`) warns with that command as the remedy without
      failing the function;
   7. the stale-server check: when the user `rex.service` is active and `/proc/<MainPID>/exe`
      ends in `(deleted)`, warn that the running server is an old build and that
      `systemctl --user restart rex.service` moves it to the installed one but ends open
      sessions. It never restarts the service itself.
   Every path (keyring dir, preferences dir, sources dir, temporary root), the key URL, and the
   `curl`, `systemctl` and `/proc` reads resolve through seams honoured only under bats
   (`_bats_seam`); the keyring and sources dirs reuse `_APT_KEYRINGS_DIR` and `_APT_SOURCES_DIR`,
   with a new `_APT_PREFERENCES_DIR`. It does not change linger.
3. **Caller.** `install_ubuntu_packages` calls it when `HAS_DEVTOOLS` is set; a non-zero return
   warns and makes the function return 2 (partial).
4. **Remedy arm.** `_apt_signer_remedy` (`lib/linux_shared.sh`) gains a `pkgs.superlogical.com`
   arm: re-run `./setup_env.sh -t developer`, which re-fetches the key.
5. **Doctor.** On Linux with `HAS_DEVTOOLS`, `-t doctor` warns when Rex is installed and its user
   server runs a deleted binary, printing the same restart command and caveat as step 7.

Behaviour that follows from the pin and is intended: `-t update`'s `nala full-upgrade` moves Rex
to each new snapshot build, and at priority 1001 apt also downgrades to Superlogical's version if
Superlogical withdraws a build. The running user server keeps the old build until restarted
(step 7 and the doctor check say so).

### macOS

6. **`_install_macos_rex`** in `lib/macos.sh`, run without sudo:
   - returns 0 without doing anything when `/Applications/Rex.app` exists: Sparkle owns updates;
     dotfiles never replaces or modifies an installed app;
   - warns and returns 1 when `/Applications` is not writable by the user (a non-admin account),
     never falling back to sudo;
   - downloads `https://blob.superlogical.com/download/rex-app/preview/latest.dmg` into a private
     temporary directory and attaches it with `hdiutil attach -readonly -nobrowse -noautoopen
     -mountpoint <tmp>/mnt < /dev/null` (deprecated on macOS 27 but present on every release the
     app supports);
   - accepts the image's `Rex.app` only if `/usr/bin/codesign --verify --deep --strict` with the
     requirement given in R9 and `/usr/sbin/spctl -a -t exec` both accept it: the trust anchor is
     the Developer ID team plus notarization, because the URL is a moving "latest" with no
     published digest and a curl download skips Gatekeeper;
   - removes any leftover `/Applications/.Rex.app.dotfiles-staging` (an interrupted earlier run),
     copies the app there with `ditto`, re-verifies the staged copy with the same `codesign`
     requirement and `spctl`, then re-checks that `/Applications/Rex.app` is still absent and
     renames the staging copy to it; if `Rex.app` appeared meanwhile, it discards the staging copy
     and returns 0 (BSD `mv` would otherwise move the copy inside the existing bundle);
   - always detaches the image and removes the temporary directory and the staging copy; an
     interrupted run can leave the staging copy and an attached image under the temporary root,
     which the next run's cleanup step and `hdiutil` detach of a stale mount address;
   - every input resolves through a seam honoured only under bats: the Applications dir
     (`_REX_APPS_DIR`), the URL (`_REX_DMG_URL`), the temporary root (`_REX_TMP_ROOT`, since BSD
     `mktemp -d` with a template ignores `TMPDIR`), and the `curl`, `hdiutil`, `codesign`,
     `spctl` and `ditto` binaries (`_REX_*_BIN`).
7. **Caller.** `install_macos_casks` calls `_install_macos_rex` as its first statement when
   `HAS_DEVTOOLS` is set, so a failing `brew bundle` inside it cannot skip Rex (a `brew_update`
   hard failure before `install_macos_casks` still can); its failure warns and does not change
   `install_macos_casks`'s return status.
8. **Never a Homebrew `rex`.** No Brewfile names `rex` as a whole word; a test pins that.

### Tests

9. **`load_mocks` defaults.** `load_mocks` (`tests/helpers/common.bash`) exports every new seam
   to a fail-closed default (a missing path or a stub that fails the test if called), as it does
   for `_APT_KEYRINGS_DIR`, `_BREW_BIN` and `_NPM_BIN`, so the existing tests that export
   `HAS_DEVTOOLS=1` and reach `install_macos_casks` or `install_ubuntu_packages` cannot touch the
   real `/etc/apt`, `/Applications`, the user systemd manager or the network.

### Claude integration

10. **Owned by ai-config, not this change.** The operator chose to commit Rex's SessionStart hook
    and skill stub to ai-config (an ai-config PR, since it changes `hooks`), where every machine
    gets them and the hook is a no-op without `rex`. This change never runs `rex skill setup` or
    writes under `~/.claude`. Once the ai-config PR merges, the Studio's uncommitted copy is
    discarded for the merged one.

### Records

11. **ADR-0064** `docs/adr/0064-superlogical-rex-install.md`: the first dmg install and its
    signature-anchored trust (designated requirement, notarization, staged verified copy, no
    sudo); the apt pin and its stanza order against Ubuntu's same-named package (Superlogical's
    `install.sh` makes the same pin for the same reason); the live key fetch gated by the primary
    fingerprint; install-only-when-absent on macOS because Sparkle updates the app; the snapshot
    (Linux) and preview (macOS) channel split; the user socket and the stale-server warning; the
    HAS_DEVTOOLS scope, work Macs and `cruncher` included.

### Rollout

`claude` and the Studio already have Rex; on `claude` the run rewrites the source (now with
`Architectures:`), the pin and the keyring, finds the socket enabled, and warns that its user
server runs a deleted build. The others get it at their next `./setup_env.sh -t developer` (Linux)
or `./setup_env.sh -t setup --brew-install` (macOS); a Mac that had to install Homebrew in that run
reaches `install_macos_casks` only on the next run. `-t update` installs neither, though it upgrades
the Linux package once present.

### Not handled

- Linger: `claude` and `workstation` have it; dotfiles does not set it, so on a host without it
  Rex sessions end at logout.
- A primary-key rotation by Superlogical: the fingerprint pin then refuses the fetched key and the
  step warns until `REX_GPG_FPR` is updated.

## Requirements

- **R1.** `lib/constants.sh` defines `REX_GPG_FPR="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"` and
  `REX_KEY_URL="https://pkgs.superlogical.com/rex/keys/rex.asc"`, and no Rex key file is committed.
- **R2.** `_install_ubuntu_rex` fetches `REX_KEY_URL`, builds the keyring with
  `_build_pinned_keyring` and `REX_GPG_FPR`, and writes no pin, source or package when the fetch or
  that call fails.
- **R3.** `_install_ubuntu_rex` writes `preferences.d/rex` with the stanza `Package: rex` /
  `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001` first and `Package: rex` /
  `Pin: release *` / `Pin-Priority: -1` second, before it writes the source.
- **R4.** `_install_ubuntu_rex` writes `rex.sources` with `Types: deb`,
  `URIs: https://pkgs.superlogical.com/rex/apt`, `Suites: snapshot`, `Components: main`,
  `Architectures:` set to `dpkg --print-architecture`'s output, and a `Signed-By:` naming the
  keyring it built.
- **R5.** `_install_ubuntu_rex` refreshes only its own source with
  `sudo -H apt-get update --error-on=any -o Dir::Etc::sourcelist=<rex.sources> -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0`,
  returns 1 with a warning naming the step when it fails, and then installs with
  `sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" rex -y`.
- **R6.** `_install_ubuntu_rex` runs `systemctl --user enable --now rex.socket` without sudo only
  when `${SYSTEMD_RUN_DIR}` exists, prints a skip line otherwise, and a failure of that command
  warns, naming it as the remedy, without failing the function.
- **R7.** When the user `rex.service` is active and its main process's executable reads
  `(deleted)`, `_install_ubuntu_rex` and a `-t doctor` check on Linux with `HAS_DEVTOOLS` warn,
  print `systemctl --user restart rex.service` and say it ends open sessions; neither restarts
  the service.
- **R8.** Every path, URL and binary `_install_ubuntu_rex` and `_install_macos_rex` use resolves
  through a seam honoured only under bats, and `load_mocks` exports each to a fail-closed default.
- **R9.** `_install_macos_rex` installs only when
  `/usr/bin/codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" and identifier "com.superlogical.rex"'`
  and `/usr/sbin/spctl -a -t exec` accept the image's app, copies it to
  `.Rex.app.dotfiles-staging` inside the Applications dir after removing any leftover of that
  name, re-runs both checks on the staged copy, re-checks that `Rex.app` is absent, and renames the
  staging copy to `Rex.app`.
- **R10.** On any failed step `_install_macos_rex` warns naming the step, leaves no `Rex.app` and
  no staging copy, detaches the image, removes its temporary directory, and never uses sudo.
- **R11.** `_install_macos_rex` makes no change when `<Applications>/Rex.app` exists: a test asserts
  rc 0, an empty call log for every stubbed binary, and an unchanged `Rex.app` modification time.
- **R12.** Tests drive `_install_macos_rex` through one harness: a `codesign` stub that accepts only
  when its argv carries the exact R9 requirement, called once for the image and once for the staged
  copy, results in `Rex.app`; a `codesign` rejection, an `spctl` rejection, and a rejection on the
  staged re-verify each leave no `Rex.app` and no staging copy, with the rejecting call recorded.
- **R13.** `install_macos_casks` calls `_install_macos_rex` as its first statement only when
  `HAS_DEVTOOLS` is set, and its failure does not change `install_macos_casks`'s return status;
  `install_ubuntu_packages` calls `_install_ubuntu_rex` only when `HAS_DEVTOOLS` is set and returns
  2 with a warning when it fails.
- **R14.** `_apt_signer_remedy` has a `pkgs.superlogical.com` arm telling the operator to re-run
  `./setup_env.sh -t developer`.
- **R15.** No line in `Brewfile`, `Brewfile.gui` or `Brewfile.devtools` names `rex` as a whole
  word, and a test asserts it.
- **R16.** `docs/adr/0064-superlogical-rex-install.md` exists, is listed in `docs/adr/README.md`,
  and names the team identifier `AG92C3PT77`, the key fingerprint, the pin and its stanza order,
  the Sparkle install-only-when-absent rule and the stale-server warning.
- **V1.** After merge, `./setup_env.sh -t developer` on `workstation` leaves `apt-cache policy rex`
  showing Superlogical's version installed, `rex version` running, and `systemctl --user is-active
  rex.socket` reporting `active`.
- **V2.** On `claude`, with `rex.sources` and `preferences.d/rex` moved aside first, `./setup_env.sh -t developer`
  writes them again with the R3 and R4 content and the keyring holding primary key
  `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`, and prints the stale-server warning if the server
  still runs a deleted build.
- **V3.** After merge, `./setup_env.sh -t setup --brew-install` on the laptop installs
  `/Applications/Rex.app`, owned by the user and accepted by the R9 requirement; a second run leaves
  its modification time unchanged.
- **V4.** `gpgv` with a keyring built from the fetched `REX_KEY_URL` verifies the live
  `dists/snapshot/InRelease`.
- **N1.** Nothing runs `brew install rex` or adds a Homebrew tap for Rex.
- **N2.** `_install_macos_rex` never replaces or modifies an existing `/Applications/Rex.app`.
- **N3.** No change to `run_update`.
- **N4.** No test writes to the real `/etc/apt`, `/Applications` or the user's systemd manager, or
  downloads from the network.
- **N5.** Nothing in this change runs `rex skill setup` or writes under `~/.claude` or
  ai-config's `.claude/`.
- **N6.** No `sudo` in `_install_macos_rex`, no change to linger, and nothing restarts the user
  `rex.service`.

## Amendments

- R2 -> `_install_ubuntu_rex` fetches `REX_KEY_URL`, builds the keyring with `_build_pinned_keyring` and `REX_GPG_FPR`, writes no pin, source or package when the fetch or that call fails, and when the fetched key is not the pinned one (rc 1) also removes any existing rex keyring, pin and source, as `_install_ubuntu_edge_source` does. — the security-guidance commit review (2026-11-28) found a fingerprint mismatch left a previously trusted source live; Phase 2.
- R3 -> `_install_ubuntu_rex` writes `preferences.d/rex` with three stanzas in this order: `Package: rex` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: 1001`, then `Package: rex` / `Pin: release *` / `Pin-Priority: -1`, then `Package: *` / `Pin: origin pkgs.superlogical.com` / `Pin-Priority: -1`, before it writes the source. — the same review found the source trusted every package Superlogical might publish; the catch-all keeps the repo to `rex` (its Packages index holds only `rex` today); Phase 2.
- R2 -> `_install_ubuntu_rex` fetches `REX_KEY_URL`, builds the keyring with `_build_pinned_keyring` and `REX_GPG_FPR`, writes no pin, source or package when the fetch or that call fails, and when the fetched key is not the pinned one (rc 1) removes any existing rex keyring and source but keeps `preferences.d/rex`. — Task 1 code review (2026-11-28) measured that without the pin the next `apt upgrade` makes Ubuntu universe's Perl `rex` 1.16.1 the candidate over the installed Superlogical build; with the pin kept and no source, both get -1; Phase 2.
- finding R8 (2026-11-28, reviewer both): DIFFERS — Not every path and binary goes through a bats-only seam: _install_ubuntu_rex calls 'dpkg --print-architecture' by name (tests drive it through the PATH mock MOCK_DPKG_PRINT_ARCH, not a seam), resolves the run dir as '${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}' which is honoured outside bats rather than via _bats_seam, and calls sudo/apt-get/mktemp/mv unseamed; and load_mocks in the diff adds no fail-closed default for _APT_SOURCES_DIR or _SYSTEMD_RUN_DIR, while the pre-existing _APT_KEYRINGS_DIR default is a writable fixture path, not a fail-closed one.
- R8 -> Every path, URL and binary that a `tests/mocks` PATH mock cannot keep off the host (the apt preferences directory, `REX_KEY_URL` and the dmg URL, the temp roots, `curl`, `systemctl`, the `/proc` root, `rex`, the Applications directory, `hdiutil`, `codesign`, `spctl`, `ditto`) resolves through a seam honoured only under bats with a fail-closed `load_mocks` default; `sudo`, `apt-get`, `apt`, `dpkg`, `tee`, `mv`, `rm` and `mktemp` are reached through the `tests/mocks` PATH mocks, and the existing shared `_APT_SOURCES_DIR`, `_APT_KEYRINGS_DIR` and `_SYSTEMD_RUN_DIR` seams keep their existing `load_mocks` defaults. — The code is what was intended: the PATH mocks already keep those commands off the host (the repo's documented mock pattern), and the shared seams predate this change with fail-closed defaults (`tests/helpers/common.bash`); the requirement over-stated the seam rule.
- finding R10 (2026-11-28, reviewer both): DIFFERS — Each failure warns naming the step, uses no sudo, and the cleanup always removes the staging copy and detaches, but when both 'hdiutil detach' and 'detach -force' fail the temporary directory is deliberately left in place (macos.sh:288-293), including on a failed install (test 'a failing step with a stuck mount keeps rc 1, removes staging, leaves the mount'), so the temp dir is not always removed as R10 states.
- R10 -> On any failed step `_install_macos_rex` warns naming the step, leaves no `Rex.app` and no staging copy, detaches the image (retrying with `detach -force`), removes its temporary directory unless the image is still mounted after both detaches, in which case it leaves the directory and warns naming the mount, and never uses sudo. — Deliberate Task 3 review fix: removing the temporary directory while the image is mounted would make `rm -rf` walk into the read-only mount; tests pin both the forced retry and the stuck-mount case.

## Multi-Lens Review

Reviewed at commit: `6e5fcd2e`

### Goal-Fit

Finding: The macOS installer had no in-scope consumer (the Studio already has Rex) and the
`HAS_DEVTOOLS` gate reached `reception`, `ratna` and `cruncher`, which the spec never named.
Every macOS test passed with an empty function; no positive case. Linux half worth building.
Assumption: "macOS development machines" means `HAS_DEVTOOLS` Macs and a scripted install is
wanted there; settled by asking the operator.
Disposition: Addressed (operator, 2026-11-28: scope = every HAS_DEVTOOLS machine, scripted on
both OSes). Targets named; positive and negative macOS tests (R12) and a fail-if-called early
return test (R11).

Round 2 (re-reviewed at `c4913370`):
Finding: Load-bearing premise false: the key URL is public (`/rex/keys/rex.asc`,
`/rex/keys/rex-archive-keyring.gpg`, byte-identical to `claude`'s keyring), so vendoring, its
TOFU framing and the 2028 subkey expiry are avoidable by fetching at install time. V2 passed if
the function never ran. Superlogical's source adds `Architectures:`.
Assumption: the work Macs run macOS 15+ with a writable `/Applications`; settled by the
non-admin warn path and `LSMinimumSystemVersion`.
Disposition: Addressed (operator, 2026-11-28: "all good"). Revised at `2949828a`: live key fetch with fingerprint pin, single-source refresh, signer-remedy arm, systemd skip, stale-server warning and doctor check, staging cleanup and re-check, `load_mocks` defaults, tightened tests (R1-R16, V2).

### Ergonomics

Finding: The package enables nothing; `claude` works because the user socket and linger were
enabled by hand. Calling Rex at the end of `install_macos_casks` let a bundle failure skip it.
sudo vs user-owned app decides whether Sparkle updates silently.
Assumption: `apt install rex` alone gives a usable host; refuted by the unit text.
Disposition: Addressed (operator, 2026-11-28: enable the socket). Socket step, V1 checks it,
caller first statement, no sudo.

Round 2 (re-reviewed at `c4913370`):
Finding: With linger, the user server keeps running the old deleted binary after an upgrade
(measured on `claude`: started 2026-11-27 13:46, exe `/usr/bin/rex (deleted)`); the spec
presented upgrades as Sparkle-like. A systemd-less WSL would warn every run; the repo skips on
`SYSTEMD_RUN_DIR`. `ditto` merges into a leftover staging copy. The rename can nest into a
`Rex.app` that appeared meanwhile. A plain `apt update` hides a failed source.
Assumption: `cruncher` runs systemd with a user manager; now handled by the skip.
Disposition: Addressed (operator, 2026-11-28: "all good"). Revised at `2949828a`: live key fetch with fingerprint pin, single-source refresh, signer-remedy arm, systemd skip, stale-server warning and doctor check, staging cleanup and re-check, `load_mocks` defaults, tightened tests (R1-R16, V2).

### Risk

Finding: Same gate finding; partial-app hole; vacuous tests without named seams; parse-free
designated requirement; `hdiutil` deprecated; `nala full-upgrade` moves and can downgrade Rex;
stale vendored key; TOFU provenance.
Assumption: `HAS_DEVTOOLS` is the wanted set; settled by the operator.
Disposition: Addressed (operator, 2026-11-28). Staged verified copy, seams, designated
requirement, absolute paths, upgrade behaviour stated.

Round 2 (re-reviewed at `c4913370`):
Finding: N4 does not hold: existing tests export `HAS_DEVTOOLS=1` and would reach the new
installers with the seams unset, which `_bats_seam` resolves to production paths; `load_mocks`
must default them fail-closed. BSD `mv` nests into an existing `Rex.app`. A killed run's
staging leftover makes the next `ditto` merge and `codesign` fail. A stale key fails every
`apt update` on the host. R10's cleanup check was vacuous. The requirement string accepts Rex
and rejects Safari and another team (measured on the Studio).
Assumption: no design-breaking uncertain assumption remains.
Disposition: Addressed (operator, 2026-11-28: "all good"). Revised at `2949828a`: live key fetch with fingerprint pin, single-source refresh, signer-remedy arm, systemd skip, stale-server warning and doctor check, staging cleanup and re-check, `load_mocks` defaults, tightened tests (R1-R16, V2).

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

## External Review

### Round 1 (reviewed at `c4913370820c892fc2d690801e8d65cea14f2dfe`)

Report: [round1.md](2026-11-28-rex-install-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | Key now fetched live from the public `REX_KEY_URL` (so the remedy is simply re-running `-t developer`, R14); single-source `apt-get update --error-on=any` (Design 2.4, R5); "Not handled" corrected. The reviewer's closing question rested on the login-gated premise, which the round-2 Goal-fit lens refuted. | unjudged | operator: "all good" (2026-11-28) |
| F1.2 | Fixed | R12: `codesign` stub accepts only the exact R9 requirement, called twice; separate `spctl` and staged-re-verify rejection cases. | unjudged | operator: "all good" (2026-11-28) |
| F1.3 | Fixed | R11: rc 0, empty call log for every stub, unchanged `Rex.app` mtime. | unjudged | operator: "all good" (2026-11-28) |
| F1.4 | Fixed | Design 6 and R9 remove any leftover staging copy before `ditto`; measured on the Studio by the Risk lens that `ditto` merges into an existing destination. | unjudged | operator: "all good" (2026-11-28) |
| F1.5 | Fixed | V2 moves the two files aside first and checks they are rewritten. | unjudged | operator: "all good" (2026-11-28) |
| F1.6 | Fixed | Design 2: each step warns naming the step and returns 1; R5 states it for the refresh. | unjudged | operator: "all good" (2026-11-28) |
| F1.7 | Fixed | Design 7 now says a `brew_update` hard failure before `install_macos_casks` still skips Rex. | unjudged | operator: "all good" (2026-11-28) |

Stopped: reviewer recommended stopping in round 1

## Spec alignment (2026-11-28)

- spec: docs/superpowers/specs/2026-11-28-rex-install-design.md
- anchor: 0433871791728cc5904be49abf2c647a462eba65
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R8 | both | DIFFERS | Not every path and binary goes through a bats-only seam: _install_ubuntu_rex calls 'dpkg --print-architecture' by name (tests drive it through the PATH mock MOCK_DPKG_PRINT_ARCH, not a seam), resolves the run dir as '${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}' which is honoured outside bats rather than via _bats_seam, and calls sudo/apt-get/mktemp/mv unseamed; and load_mocks in the diff adds no fail-closed default for _APT_SOURCES_DIR or _SYSTEMD_RUN_DIR, while the pre-existing _APT_KEYRINGS_DIR default is a writable fixture path, not a fail-closed one. | - R8 -> Every path, URL and binary that a `tests/mocks` PATH mock cannot keep off the host (the apt preferences directory, `REX_KEY_URL` and the dmg URL, the temp roots, `curl`, `systemctl`, the `/proc` root, `rex`, the Applications directory, `hdiutil`, `codesign`, `spctl`, `ditto`) resolves through a seam honoured only under bats with a fail-closed `load_mocks` default; `sudo`, `apt-get`, `apt`, `dpkg`, `tee`, `mv`, `rm` and `mktemp` are reached through the `tests/mocks` PATH mocks, and the existing shared `_APT_SOURCES_DIR`, `_APT_KEYRINGS_DIR` and `_SYSTEMD_RUN_DIR` seams keep their existing `load_mocks` defaults. — The code is what was intended: the PATH mocks already keep those commands off the host (the repo's documented mock pattern), and the shared seams predate this change with fail-closed defaults (`tests/helpers/common.bash`); the requirement over-stated the seam rule. |
| R10 | both | DIFFERS | Each failure warns naming the step, uses no sudo, and the cleanup always removes the staging copy and detaches, but when both 'hdiutil detach' and 'detach -force' fail the temporary directory is deliberately left in place (macos.sh:288-293), including on a failed install (test 'a failing step with a stuck mount keeps rc 1, removes staging, leaves the mount'), so the temp dir is not always removed as R10 states. | - R10 -> On any failed step `_install_macos_rex` warns naming the step, leaves no `Rex.app` and no staging copy, detaches the image (retrying with `detach -force`), removes its temporary directory unless the image is still mounted after both detaches, in which case it leaves the directory and warns naming the mount, and never uses sudo. — Deliberate Task 3 review fix: removing the temporary directory while the image is mounted would make `rm -rf` walk into the read-only mount; tests pin both the forced retry and the stuck-mount case. |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: 2026-11-28 on claude: key fetched from REX_KEY_URL has primary fingerprint E28636AC71905C6DDE40C1EDFAA6B80F641307A7; gpgv with a keyring built from it verified https://pkgs.superlogical.com/rex/apt/dists/snapshot/InRelease: Good signature from Superlogical Package Signing (subkey E032B88AE0C279B9EA9BDF27C00363666EE29BCE), rc 0. V1-V3 are post-merge rollout runs.
