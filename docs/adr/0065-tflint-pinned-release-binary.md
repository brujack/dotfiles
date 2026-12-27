# ADR-0065: Install tflint as a pinned release binary on every platform, accepting its BUSL terms

**Date:** 2026-11-28
**Status:** Accepted

## Context

homebrew-core removed the `tflint` formula on 2026-05-13 (Homebrew/homebrew-core commit
`6cefefcbba`, "tflint: remove due to BUSL license"). tflint's source is MPL-2.0, but its
`terraform/` package carries HashiCorp code under BUSL 1.1, and tflint's README states that
"the executable forms (release binaries) is bound by both licenses". Homebrew does not ship
non-FOSS software, so the formula went.

The Macs still listed `brew "tflint"` in the main `Brewfile`, so `brew bundle` failed with
`No available formula with the name "tflint"` and `./setup_env.sh -t setup --brew-install` exited
1 on every Mac (measured on the laptop, macOS 27.2.1, 2026-11-28). The `tflint 0.61.0` kegs already
installed stayed, orphaned: `brew upgrade` can no longer move them.

Linux already installed tflint as a checksum-verified release binary (`_install_ubuntu_tflint`,
`TFLINT_VER` with per-arch sha256 pins), so the fleet was running BUSL-bound tflint binaries
without having decided to. terraform itself has been BUSL since 1.6 and arrives the same way, also
without a recorded decision.

## Decision

Macs install tflint the way Linux does: `_install_macos_tflint` (`lib/macos.sh`) downloads
`tflint_darwin_<arch>.zip` for `TFLINT_VER`, verifies it against an in-repo sha256 pin
(`TFLINT_SHA256_DARWIN_ARM64` / `_AMD64`, taken from the release and matched against its
`checksums.txt`), and installs it into `/usr/local/bin` through the shared
`_install_pinned_release_binary`. `install_macos_casks` calls it on `HAS_DEVTOOLS` Macs, and a
failure warns without failing the bundle. The `Brewfile` entry is removed, and a test keeps every
Brewfile free of tflint.

On 2026-11-28 the operator chose this option, described to them as explicitly accepting BUSL for
tflint on every platform, over dropping tflint on the Macs or everywhere. It is an acceptance for a
locally run developer tool, not a dependency shipped in anything built here.

Alternatives rejected:

- **Drop tflint on the Macs only.** Avoids installing a BUSL binary there, but keeps it on Linux
  and in the terraform_ansible lint targets, so the licence question stays half-answered.
- **Drop tflint everywhere.** Treats BUSL as disqualifying. It would also need terraform_ansible's
  lint targets reworked around `terraform validate`, which checks far less.

## Consequences

- **The orphaned keg must go by hand.** On Apple Silicon, Homebrew's `/opt/homebrew/bin`
  precedes `/usr/local/bin` on the Macs' PATH, so the 0.61.0 keg shadows the pinned binary. On an
  Intel Mac Homebrew's prefix is `/usr/local`, so the pinned install replaces the keg's
  `/usr/local/bin/tflint` link instead. Either way `_install_macos_tflint` warns with
  `brew uninstall tflint` while the keg is present; nothing removes it automatically.
- **Updates follow the pin, not Homebrew.** `-t update` no longer upgrades tflint on a Mac. A new
  version means bumping `TFLINT_VER` and all four sha256 pins together, then re-running setup.
  `check-versions` still does not check tflint. (Since 2026-12-27 it does, and `--update` prints
  the steps of a bump.)
- **One more root write on Apple Silicon Macs.** The binary goes into root-owned `/usr/local/bin`
  through sudo, as it already does on Linux; where the directory is user-writable, no sudo is used.

## Related

- ADR-0046: release asset pins from the GitHub API digest
- ADR-0063: checkov from Homebrew
- tflint README, License section; Homebrew/homebrew-core commit `6cefefcbba`
