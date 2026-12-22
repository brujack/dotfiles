Tools: Read, Bash, SubagentHandback

The spec is now the right size: one pin stanza, one test, two post-merge checks. Its premise holds and the four-stanza pin does what §1 says. I checked the claims the design rests on against the real packages; they were not just reread from the prior lenses. Keep the specific-form `Package: rex-archive-keyring` record at 500 ahead of the general `Package: *` -1. Keep §2's decision not to touch the keyring. Rounds 1 and 2 cut the doctor checks and the keyring migration, and nothing I measured argues for bringing either back.

What I measured on `claude` (Ubuntu 26.04, apt 3.2.2, 2026-12-22):

- **Pin simulation.** I used a scratch `PreferencesParts` holding the R1 text plus the host's two ubuntu-pro files, with `Dir::Etc::Preferences=/dev/null`, run under bash.
  - `apt-cache policy rex-archive-keyring` gives `Candidate: 2026.09.18` at `500`.
  - `rex` gives `Candidate: 1.1.0~alpha.3579`; Ubuntu's `1.16.1-1` stays at `-1`.
  - `apt-get -s full-upgrade` and `apt-get -s install rex` both give `Inst rex-archive-keyring (2026.09.18 Rex:snapshot [all])`, `Inst rex [1.0.2~alpha.3117] (1.1.0~alpha.3579 …)`, `0 not upgraded`.
  - With the live three-stanza pin, both refuse with the Problem's `Depends` line.
  - The `.deb`s are fetched from `dl.superlogical.com` (seen in the `apt-get download` output). The keyring still matched `Pin: origin pkgs.superlogical.com`, because origin is the source URI host.
- **Maintainer scripts.** I ran `apt-get download` into scratch, then `dpkg-deb -e`.
  - rex 1.1.0's `repair_apt_pin` rewrites the pin only when `"$(cat "$pin")"` equals the one-record text `Package: rex / Pin: origin $origin / Pin-Priority: 1001`. That is narrower than the spec's "old three-line text", but the conclusion holds: it leaves both today's pin and R1's alone.
  - The keyring `postinst` links only when `[ -f "$old" ] && [ ! -L "$old" ]`. Its `postrm` acts on `purge` only.
- **Keyring bytes.** `sha256sum` gives the same digest, `07a92e75…deb83e`, for the packaged `/usr/share/keyrings/rex-archive-keyring.gpg` and the live `/etc/apt/keyrings/rex-archive-keyring.gpg`. So "both hold the same key" is exact for 2026.09.18.

No findings.

Smaller items:

- **F1.1.** The phrase "nothing about what apt trusts changes" in §2 holds for the 2026.09.18 keyring only. After V1, `/etc/apt/keyrings/rex-archive-keyring.gpg` is a link to the vendor file. Any later keyring upgrade through `nala full-upgrade` changes what apt trusts for `rex.sources`, with no `REX_GPG_FPR` check, until the next `-t developer` puts the pinned regular file back. The design accepts this on purpose (Goal-Fit, round 1). The stated effect should match it: `REX_GPG_FPR` becomes a check made at each `-t developer` run, not a continuous restriction.
  - Fix: one sentence in §2.
  - The comment at `lib/constants.sh:233-236` also needs a matching edit. It says a re-signed key "is picked up by re-running -t developer"; after this change the keyring package picks it up first.
  - No requirement changes.
- **F1.2.** Three comments describe the three-stanza pin and should change with R1: the `_install_ubuntu_rex` header (`lib/linux_ubuntu.sh:2191-2193`), the inline comment at `:2254-2256`, and the test title at `tests/setup_env/linux_ubuntu.bats:7517` ("priority stanza, the release block and the origin-wide -1 stanza"). R1/R2 could name them, so the plan does not leave stale text.
- **F1.3.** In V2, "exits 0" adds nothing, because `apt-get update` exits 0 with `W:` lines. Either drop "exits 0" or run with `--error-on=any`, as `_install_ubuntu_rex` already does.

The Multi-Lens Review has no `Author response` table, so there are no prior-round lines to accept or reject.

None of these blocks the plan. F1.1 and F1.2 are wording to fold into the plan, and the design did not move in this round, so another round is not worth running.

Recommend: stop
