#!/usr/bin/env bash
# shellcheck disable=SC2034 # file-wide: these constants are consumed after `source`, and by three different classes of consumer — lib/*.sh, .config/.zshrc.d/*.zsh, and tests/. Each one's actual consumer is named on its own line below; where that line says a constant is read only by a test, that is the whole truth about it and not an oversight. An earlier version of this line claimed every constant was read by another lib/*.sh file, which the TERRAFORM_VER annotation 54 lines down directly contradicts.
# This is a version-pin/URL/directory-location file, so the linter cannot
# see the cross-file `source` usage above (a directive placed before the
# first real command in a file applies file-wide, per the linter's own
# scoping rules — verified empirically rather than assumed, since a
# per-line directive here would otherwise silently do nothing). Genuinely
# dead pins (no consumer found via `git grep -w <VAR>` across the whole
# repo) were deleted rather than suppressed — see git history for
# CHRUBY_VER, GIT_VER, GIT_URL, WSL_HOME. Each remaining constant's real
# consumer is noted below for readability.
# lib/constants.sh — version pins, download URLs, directory locations

# software versions to install
# read by lib/workflows.sh:run_check_versions (_run_cv_pinned_release) and, with
# GITLEAKS_SHA256_AMD64 and GITLEAKS_SHA256_FOR_VER below, by scripts/verify-release-asset.sh in CI's secret-scan job, which
# refuses to run gitleaks unless GITLEAKS_SHA256_FOR_VER equals this value and
# the download matches GITLEAKS_SHA256_AMD64 (CI uses the linux amd64 pin). The four
# per-platform pins (linux and darwin, amd64 and arm64) cover every machine dotfiles
# installs gitleaks on. check-versions --update moves all of them together through
# scripts/refresh-sha256-pins.sh.
GITLEAKS_VER="8.30.1"
# read by lib/linux_ubuntu.sh:_release_asset_sha
GITLEAKS_SHA256_AMD64="551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb"
# read by lib/linux_ubuntu.sh:_release_asset_sha
GITLEAKS_SHA256_ARM64="e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080"
# read by lib/linux_ubuntu.sh:_release_asset_sha
GITLEAKS_SHA256_DARWIN_AMD64="dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709"
# read by lib/linux_ubuntu.sh:_release_asset_sha
GITLEAKS_SHA256_DARWIN_ARM64="b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5"
# read by scripts/refresh-sha256-pins.sh and scripts/verify-release-asset.sh
GITLEAKS_SHA256_FOR_VER="8.30.1"
# npm global packages — pinned by exact version at both lib/workflows.sh call sites.
# `./setup_env.sh -t check-versions` compares them with the npm registry's latest tag.
# See docs/superpowers/plans/2026-07-29-npm-global-pinning.md.
# read by lib/workflows.sh:_require_npm_pins and run_developer_or_ansible
CONTEXT7_MCP_VER="4.9.9"
# read by lib/workflows.sh:_require_npm_pins and run_developer_or_ansible
EXA_MCP_SERVER_VER="3.5.2"
# read by lib/workflows.sh:_require_npm_pins and run_developer_or_ansible
# also copied into powershell/setup_windows.ps1 ($FirecrawlCliVersion); tests/scripts/windows_npm_pins.bats fails on drift
FIRECRAWL_CLI_VER="1.30.0"
# read by lib/workflows.sh:_require_npm_pins and run_developer_or_ansible
FIRECRAWL_MCP_VER="3.43.1"
# read by lib/workflows.sh:_require_npm_pins and run_developer_or_ansible
# ai-config pins the same version (_JSCPD_VERSION_EXPECTED in .claude/scripts/duplication_checker.py)
# for its duplication gate: message the ai-config session before a bump so both pins land together.
JSCPD_VER="5.4.1"
# read by lib/workflows.sh:_require_npm_pins and run_developer_or_ansible
JSON2YAML_VER="1.1.0"
# read by lib/workflows.sh:run_check_versions (installed zizmor compared with this pin)
readonly ZIZMOR_VER="1.33.1"
# read by lib/linux_ubuntu.sh:_install_ubuntu_go, lib/helpers.sh:_doctor_check_versions, lib/workflows.sh:run_check_versions
GO_VER="1.27"
# One uname call, so no sed process is spawned: _LINUX_ARCH is derived from it by
# first-occurrence substring replacement (as the old sed did) and _RUSTUP_TRIPLE
# by concatenation.
# read by _LINUX_ARCH and _RUSTUP_TRIPLE
_UNAME_M="$(uname -m)"
# Linux architecture: kernel names (x86_64/aarch64) → Debian/GitHub names (amd64/arm64)
_LINUX_ARCH="${_UNAME_M/x86_64/amd64}"
_LINUX_ARCH="${_LINUX_ARCH/aarch64/arm64}"
# Carries the full patch while GO_VER carries only major.minor, so the two move
# together or the Linux installer fetches one version while doctor demands
# another. Both the .linux-amd64 and .linux-arm64 tarballs must be published
# for the pinned release; _fetch_go_latest checks that before --update writes
# the pin. --update writes the two GO_SHA256_* pins in the same edit.
GO_DOWNLOAD_FILENAME="go1.27.5.linux-${_LINUX_ARCH}.tar.gz"
# read by lib/linux_ubuntu.sh:_install_ubuntu_go
GO_DOWNLOAD_URL="https://go.dev/dl/${GO_DOWNLOAD_FILENAME}"
# read by lib/linux_ubuntu.sh:_install_go_from_tarball; written by
# lib/workflows.sh:_update_go_pin in the same edit as GO_DOWNLOAD_FILENAME
GO_SHA256_AMD64="174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91"
GO_SHA256_ARM64="6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb"
# read by lib/linux_ubuntu.sh:_install_rustup_rs
RUSTUP_VER="1.29.1"
# rustup publishes under KERNEL arch names (x86_64/aarch64), not the Debian/GitHub
# names _LINUX_ARCH produces (amd64/arm64). Reusing _LINUX_ARCH here builds a URL
# that 404s on both architectures, so this derivation is deliberately separate.
_RUSTUP_TRIPLE="${_UNAME_M}-unknown-linux-gnu"
# read by lib/linux_ubuntu.sh:_install_rustup_rs
RUSTUP_INIT_URL="https://static.rust-lang.org/rustup/archive/${RUSTUP_VER}/${_RUSTUP_TRIPLE}/rustup-init"
# sha256 of rustup-init per Linux triple. Both verified published before pinning
# (HTTP 200, fetched 2026-09-12). An unrecognised machine type is a hard error in
# _install_rustup_rs rather than an unverified download.
# read by lib/linux_ubuntu.sh:_install_rustup_rs
RUSTUP_INIT_SHA256_X86_64="dda7234360b7f578ca8b0ddcb80145646fa61a67c1720a5abc7051b35c9fcb71"
# read by lib/linux_ubuntu.sh:_install_rustup_rs
RUSTUP_INIT_SHA256_AARCH64="15f6e4ce9f583b929c996c91562bad6d4454f3281de858b02cdfdef615fac433"
# Homebrew's rustup keg bin dirs: Apple silicon, Intel mac, linuxbrew. The formula
# is keg-only, so none of these is on PATH unless an rc file puts it there.
# read by lib/developer.sh:_resolve_rustup, _rustup_is_brew_build
RUSTUP_BREW_KEGS="/opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin /home/linuxbrew/.linuxbrew/opt/rustup/bin"
# Oldest cargo that can build every CARGO_TOOLS pin: cargo-deny 0.22.3
# declares rust-version 1.95, the highest of the eight (crates.io, 2026-12-27).
# Raise it when a pin bump needs a newer cargo.
# read by lib/developer.sh:install_cargo_tools
CARGO_MIN_VER="1.95.0"
# read by lib/developer.sh:install_cargo_tools, lib/workflows.sh:run_check_versions
CARGO_TOOLS=(
  "cargo-audit@0.23.0"          # consumer: etch-cli Makefile; math scripts/sbom-sign.sh
  "cargo-deny@0.22.3"           # consumer: etch-cli Makefile
  "cargo-insta@1.49.0"          # consumer: etch-cli Makefile
  "cargo-machete@0.10.1"        # consumer: etch-cli Makefile
  "cargo-mutants@27.1.0"        # consumer: math *-rs/Makefile; etch-cli Makefile; mutation-pr skill
  "cargo-semver-checks@0.52.0"  # consumer: etch-cli Makefile
  "cargo-tarpaulin@0.38.1"      # consumer: per-crate coverage gate; DoD coverage evidence
  "cargo-zigbuild@0.25.0"       # consumer: etch-cli Makefile
)
# read by lib/linux_ubuntu.sh:_install_ubuntu_nvidia
# Ubuntu's own repo ships nvidia-driver-<ver>-open (615.71.09-0ubuntu0.26.04.2 on resolute),
# so the driver needs no third-party source — only the container toolkit does.
NVIDIA_DRIVER_VER="615"
# read by lib/linux_ubuntu.sh:_install_ubuntu_nvidia
# NVIDIA serves no per-release list: ubuntu26.04 and ubuntu24.04 both 404, while
# stable/deb is distro-agnostic and returns 200. Measured 2026-09-12.
NVIDIA_CONTAINER_GPGKEY_URL="https://nvidia.github.io/libnvidia-container/gpgkey"
# read by lib/linux_ubuntu.sh:_install_ubuntu_nvidia
NVIDIA_CONTAINER_LIST_URL="https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list"
# read by lib/linux_ubuntu.sh:_install_ubuntu_nvidia
NVIDIA_CONTAINER_KEYRING="/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg"
KIND_VER="0.33.0"
# read by lib/linux_ubuntu.sh:_release_asset_sha
KIND_SHA256_AMD64="aee6151561422756b764a4ae28e7f44cda5af5a9eead3cc9985112b1de8d8e0d"
# read by lib/linux_ubuntu.sh:_release_asset_sha
KIND_SHA256_ARM64="20022bee6cfcd5086cb7234d218e3454e6090022f2a8f55d1fa7fcf42c3867a2"
# read by scripts/refresh-sha256-pins.sh and lib/linux_ubuntu.sh:_install_fetched_binary
KIND_SHA256_FOR_VER="0.33.0"
# read by lib/linux_ubuntu.sh:_install_ubuntu_hashicorp, lib/workflows.sh:run_check_versions
PACKER_VER="1.16.3"
# read by lib/developer.sh:_ensure_pyenv_python, lib/developer.sh:setup_ansible, lib/developer.sh:recreate_python_venv, lib/helpers.sh:_doctor_check_versions, lib/workflows.sh:run_check_versions
PYTHON_VER="3.14.11"
# read by lib/developer.sh:install_ruby, lib/helpers.sh:_doctor_check_versions, lib/workflows.sh:run_check_versions, .config/.zshrc.d/5_general.zsh
RUBY_VER="4.0.7"
# read by lib/workflows.sh:run_check_versions and
# lib/linux_ubuntu.sh:_install_ubuntu_shellcheck, which also builds the anchored
# skip-check version regex from this same value (^version: <ver>$). Asserted
# equal to .github/workflows/ci.yml's SC_VER by tests/setup_env/shellcheck_pin.bats:
# the gate and the machines must run the same shellcheck, because shellcheck is
# pre-1.0 and moves its severity assignments between releases. Ubuntu's apt
# package is whatever the distro ships -- 0.9.0 on 24.04, 0.11.0 on 26.04 -- so
# this is pinned rather than listed in ubuntu_common_packages.txt.
SHELLCHECK_VER="0.11.0"
# read by lib/linux_ubuntu.sh:_release_asset_sha and _install_ubuntu_shellcheck
SHELLCHECK_SHA256_AMD64="8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198"
SHELLCHECK_SHA256_ARM64="12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588"
# read by scripts/refresh-sha256-pins.sh
SHELLCHECK_SHA256_FOR_VER="0.11.0"
# uv is pinned by release asset, not by an amd64/arm64 pair: Linux x86_64 and macOS arm64 are
# the only platforms with a pin (no Linux arm64 pin).
# read by scripts/refresh-sha256-pins.sh and tests/scripts/refresh_sha256_pins.bats
UV_VER="0.13.15"
# read by scripts/refresh-sha256-pins.sh and tests/scripts/refresh_sha256_pins.bats
UV_SHA256_LINUX_AMD64="0bfe1e1319fcf977189b2cae1e39de6525f9412714a580b5c6d209d03e7dceab"
# read by scripts/refresh-sha256-pins.sh and tests/scripts/refresh_sha256_pins.bats
UV_SHA256_DARWIN_ARM64="fd5de59c5e2bb987ee79ecfc4176973a0ad0befa8a8833e2dbf09a17678a6c21"
# read by scripts/refresh-sha256-pins.sh and tests/scripts/refresh_sha256_pins.bats
UV_SHA256_FOR_VER="0.13.15"
# elan (Lean toolchain manager) is pinned like uv: Linux x86_64 and macOS arm64 only.
# read by lib/helpers.sh:install_elan_pinned and scripts/refresh-sha256-pins.sh
ELAN_VER="4.5.0"
# read by lib/helpers.sh:_elan_pinned_asset and scripts/refresh-sha256-pins.sh
ELAN_SHA256_LINUX_AMD64="797beeb1244d07a6887942f85b32b5c03339c5a69adbb24ffa6ca747eb6bd5e4"
# read by lib/helpers.sh:_elan_pinned_asset and scripts/refresh-sha256-pins.sh
ELAN_SHA256_DARWIN_ARM64="168e74a381e01c4d6d322f04dc72ab08fec416cbfb3aaa7805f209231f61acf6"
# read by scripts/refresh-sha256-pins.sh
ELAN_SHA256_FOR_VER="4.5.0"
# read by lib/linux_ubuntu.sh:_install_ubuntu_tflint and lib/macos.sh:_install_macos_tflint,
# which also build the anchored skip-check version regex from this same value (^TFLint version <ver>$)
TFLINT_VER="0.66.0"
TFLINT_SHA256_AMD64="22be11cadc25cd02401e94c0ccc91aa63467debb8485c2a755d98f4c0a9d1e2e"
TFLINT_SHA256_ARM64="1105a0a5ddee7cdac7957a3475571a946b839192ea1bc0c722c6c4686001067e"
TFLINT_SHA256_DARWIN_AMD64="e2d98b60adb2602a252ee9efb036e237edf13c8fda91f4d513d3357e1a01a889"
TFLINT_SHA256_DARWIN_ARM64="859b26af07ead7e65cee7eec9d050b2e2571dc28395b7a39191cae088cd67803"
# read by lib/linux_ubuntu.sh:_install_ubuntu_tfsec, which also builds the
# anchored skip-check version regex from this same value (^v<ver>$)
TFSEC_VER="1.28.14"
TFSEC_SHA256_AMD64="a32d0799bbefababaa4fcd814da9f4d251cd932789590b99d1d5fcb89ace6f68"
TFSEC_SHA256_ARM64="7b872b0e8f398abebc21ab78f6c0535029ff649f0d18f0f3454a01bece3006a2"
# read by lib/linux_ubuntu.sh:_install_ubuntu_session_manager_plugin, which also builds the
# anchored skip-check version regex from this same value (^<ver>$). Bumped by hand: AWS publishes
# no checksum, so before pinning a new one check each .deb against the .deb.sig beside it with the
# key 7959637124CE093AD501D47A2C4D4AFF6F6757EE from the plugin's "verify the signature" page.
# The build ships with post-quantum TLS off: whatever runs `aws ssm start-session` must export
# GODEBUG=tlsmlkem=1, or its tunnel to AWS is classical (handshakes recorded 2026-12-24). Record
# one again at a bump.
SESSION_MANAGER_PLUGIN_VER="1.2.936.0"
SESSION_MANAGER_PLUGIN_SHA256_AMD64="f042771a760edf8397c05bcd163179b60016ef2c374cab8df3d9da91e5da6200"
SESSION_MANAGER_PLUGIN_SHA256_ARM64="487b4480f4f15855f2fe92c83688e727adabd8eba13b89b7e919318cb3c6ca35"
# read by lib/linux_ubuntu.sh:_install_ubuntu_tfenv, tests/setup_env/unit.bats semver check --
# but only seeds the FIRST install: _install_ubuntu_tfenv gates `tfenv install`/`tfenv use`
# on `[[ ! -f "${_root}/version" ]]`, so on an already-provisioned box a bump here is a
# silent no-op -- deliberately, per the design ("if it exists, the operator chose a version,
# so leave it").
TERRAFORM_VER="1.16.5"
# read by lib/linux_ubuntu.sh:_install_ubuntu_hashicorp, lib/workflows.sh:run_check_versions
VAGRANT_VER="2.4.9"
# read by lib/linux_ubuntu.sh:_install_ubuntu_gui_tools
VIRTUALBOX_VER="virtualbox-7.2"
YQ_VER="4.55.1"
# read by lib/linux_ubuntu.sh:_release_asset_sha
YQ_SHA256_AMD64="6e92be74575f4a03255b0aff9f7fcba37071a26c955387d4f62ca21ed4e190e9"
# read by lib/linux_ubuntu.sh:_release_asset_sha
YQ_SHA256_ARM64="69d0349df0e6b6bcedc7261d4672c09169505fbbbce277e4a20dcec8ee7580e9"
# read by scripts/refresh-sha256-pins.sh and lib/linux_ubuntu.sh:_install_fetched_binary
YQ_SHA256_FOR_VER="4.55.1"
# read by lib/helpers.sh:_doctor_check_versions, lib/workflows.sh:run_check_versions
# Prefix-matched by lib/helpers.sh:_doctor_check_one_version, so this must be a
# prefix of every zsh the fleet ships: apt gives 5.9 on 24.04 and 26.04, brew
# gives 5.9.2. Was "5.10" until 2026-09-12 -- a version that has never existed
# upstream (zsh-users/zsh tops out at zsh-5.9.2), so doctor exited 1 on every
# machine for a value no install could satisfy, hiding a real go drift beneath
# it. Do not "update" this to match upstream latest: 5.9.2 fails both Linux
# boxes. Deliberately absent from run_check_versions -- apt and brew choose this
# version, not us. tests/setup_env/unit.bats pins both directions.
ZSH_VER="5.9"
# read by lib/linux_ubuntu.sh:_install_ubuntu_k8s_tools
KUBERNETES_VER="v1.37"
# read by lib/developer.sh:_aws_verify_zip and tests/setup_env/developer.bats
AWSCLI_GPG_FPR="FB5DB77FD5C118B80511ADA8A6310ACC4672475C"
# Microsoft (Release signing) <gpgsecurity@microsoft.com>, vendored as
# keys/microsoft.asc. It signs packages-microsoft-prod.deb (its debsig
# _gpgorigin member) and the packages.microsoft.com apt indexes. Checked
# 2026-09-29 against two keyrings apt installed on claude by separate routes.
# read by lib/linux_ubuntu.sh:_ms_verify_deb
MS_GPG_FPR="BC528686B50D79E339D3721CEB3E94ADBE1229CF"
# Microsoft Corporation - General GPG Signer <gpgsign@microsoft.com>, vendored as
# keys/microsoft-2025.asc. It signs the .deb and apt index of 26.04 and other releases
# from 2025 on; the key above keeps signing the older ones. Checked 2026-12-27: named by
# Microsoft's own GitHub code (microsoft/Oryx) and equal to a web archive copy of 2025-07.
# read by lib/linux_ubuntu.sh:_ms_verify_deb
MS_2025_GPG_FPR="AA86F75E427A19DD33346403EE4D7792F748182B"
# home:manuelschneid3r OBS Project <home:manuelschneid3r@build.opensuse.org>, primary
# key; the key is fetched, so this pin is what gates it.
# read by lib/linux_ubuntu.sh:_install_ubuntu_albert
ALBERT_GPG_FPR="A4B83CD05FDF5C5178482D4A1488EB46E192A257"
# read by lib/developer.sh:_aws_verify_pkg and tests/setup_env/developer.bats
AWSCLI_APPLE_TEAM_ID="94KV3E626L"

# HashiCorp Security (HashiCorp Package Signing), primary key of keys/hashicorp.asc (the file
# as served at https://apt.releases.hashicorp.com/gpg). Never fetched at install time.
# read by lib/linux_ubuntu.sh:_install_ubuntu_hashicorp
HASHICORP_GPG_FPR="D55C0D1AC78A8D8126CB631CFC9CA96ACA026560"

# Primary keys of the vendors' apt repositories, each fetched at install time and
# accepted only for its fingerprint here (lib/linux_ubuntu.sh:_install_apt_keyring). A
# renewed expiry keeps the fingerprint; a new key needs a new pin. Compared 2026-12-27:
# every one equalled the key installed on claude and workstation and the one its site
# served, and the second source is named per key.
# Docker's docs site (2018) and archived copies of the key (2022, 2025).
# read by lib/linux_ubuntu.sh:_install_ubuntu_docker
DOCKER_GPG_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
# Quoted by users in kubernetes/release#3840 (2024).
# read by lib/linux_ubuntu.sh:_install_ubuntu_k8s_tools
KUBERNETES_GPG_FPR="DE15B14486CD377B9E876E1A234654DA9A296436"
# No independent source found, only a public key server: this pin stops a later swap,
# it does not prove the key was genuine on that day.
# read by lib/linux_ubuntu.sh:_install_ubuntu_nvidia
NVIDIA_CONTAINER_GPG_FPR="C95B321B61E88C1809C4F759DDCAE044F796ECB0"
# Archived copies of the key (2024, 2025).
# read by lib/linux_ubuntu.sh:_install_ubuntu_cloud_tools
CLOUDFLARE_GPG_FPR="C068A2B5771775193CBE1F2F6E2DD2174FA1C3BA"
# Archived copies of the key (2024, 2025).
# read by lib/linux_ubuntu.sh:_install_ubuntu_cloud_tools
GOOGLE_CLOUD_GPG_FPR="35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
# Published on virtualbox.org, the site that also serves the key, so as weak as NVIDIA's.
# read by lib/linux_ubuntu.sh:_install_ubuntu_gui_tools
VIRTUALBOX_GPG_FPR="B9F8D658297AF3EFC18D5CDFA2F683C52980AECF"
# The packagecloud key that signs the repository, not OpenTofu's release key; its
# signing subkey 70DF59811A8B9109 is named in opentofu/opentofu#1744 (2024).
# read by lib/linux_ubuntu.sh:_install_ubuntu_misc
OPENTOFU_GPG_FPR="F4AF70F66EAC4337EEECC97407D3DFCD4C61499F"
# GitHub's install guide (cli/cli docs/install_linux.md). The served file also holds the
# key that expired 2026-09-05, which is not installed any more.
# read by lib/developer.sh:install_github_cli_linux
GH_CLI_GPG_FPR="7F38BBB59D064DBCB3D84D725612B36462313325"

# Superlogical Package Signing <hello@superlogical.com>, primary key (rsa4096, expires 2036-09-15).
# The key is fetched from REX_KEY_URL at install time and accepted only when its primary
# fingerprint is this one; no key file is committed. The `rex-archive-keyring` package may
# replace the key apt uses between `-t developer` runs, and the fingerprint is checked at each
# `-t developer` run, when dotfiles rebuilds the keyring. Ubuntu ships an unrelated `rex`
# (the Perl tool), so the apt pin in _install_ubuntu_rex is what keeps this package selected.
# read by lib/linux_ubuntu.sh:_install_ubuntu_rex
REX_GPG_FPR="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"
REX_KEY_URL="https://pkgs.superlogical.com/rex/keys/rex.asc"
# Hosts that get config/rex/clients.lua (read by lib/rex_config.sh:install_rex_config).
readonly REX_CLIENT_HOSTS="studio studio-1 laptop laptop-1 reception reception-1"

# locations of directories
# read by lib/macos.sh:install_macos_casks/install_macos_packages, lib/workflows.sh:run_brew_install, lib/helpers.sh:run_doctor
BREWFILE_LOC="${HOME}/brew"
# read throughout lib/helpers.sh (setup_dotfile_symlinks), lib/macos.sh, lib/workflows.sh, lib/developer.sh, lib/update_summary.sh — always paired with PERSONAL_GITREPOS
DOTFILES="dotfiles"
GITREPOS="${HOME}/git-repos"
PERSONAL_GITREPOS="${GITREPOS}/personal"
# Answers dpkg's conffile prompt without a terminal: keeps the local file and writes the
# package copy as .dpkg-dist, so an unattended install never stops at the prompt. Add
# it after the verb of every configuring apt/apt-get/nala call (ai-config
# docs/knowledge/dotfiles-apt-upgrade-hazards.md section 2).
readonly -a APT_CONFFILE_OPTS=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
# Consumed by _apt_stale_signer_hosts (lib/linux_shared.sh): what marks an apt line as a signature failure.
readonly -a APT_SIGNER_PREFIXES=("W:" "E:" "Warning:" "Error:")
readonly -a APT_SIGNER_TOKENS=("NO_PUBKEY" "EXPKEYSIG" "EXPSIG" "KEYEXPIRED" "REVKEYSIG" "is not signed" "is no longer signed")
# read by _is_claude_home_store (lib/helpers.sh): ai-config code writes
# these through ~/.claude/<name>, so they must stay machine-local and are never linked even when tracked.
# dispatch-log and the telemetry_path.STREAMS (cost-log, loop-log, review-cycle, triage-log) are tracked and
# linked by design, so they are deliberately absent. A new home-anchored writer must be added by hand.
readonly -a CLAUDE_HOME_STORES=(dod-log logs plugin-verdicts.json skill-log skip-ledger.jsonl)
# docker-host floor for fs.inotify.max_user_instances; see
# docs/superpowers/specs/2026-10-08-molecule-host-tuning-design.md
readonly INOTIFY_MAX_USER_INSTANCES=1024
# kernel INT_MAX: the largest value an int sysctl accepts
readonly SYSCTL_INT_MAX=2147483647
# read by lib/linux_ubuntu.sh:_install_ubuntu_inotify and lib/helpers.sh:_doctor_check_inotify_limits
readonly INOTIFY_SYSCTL_CONF=/etc/sysctl.d/90-dotfiles-inotify.conf
readonly INOTIFY_PROC=/proc/sys/fs/inotify/max_user_instances
# docker-host floors for the kernel keys limits; the rootless CI daemon charges every
# container's keys to one uid, so the default 200 keys is exhausted by concurrent runners.
# See docs/superpowers/specs/2026-10-10-kernel-keyring-limits-design.md
# Read by lib/linux_ubuntu.sh:_install_ubuntu_kernel_keys and lib/helpers.sh:_doctor_check_kernel_keys.
readonly KEYS_MAXKEYS=2000
readonly KEYS_MAXBYTES=500000
readonly KEYS_MAXKEYS_CONF=/etc/sysctl.d/90-dotfiles-keys-maxkeys.conf
readonly KEYS_MAXBYTES_CONF=/etc/sysctl.d/90-dotfiles-keys-maxbytes.conf
readonly KEYS_MAXKEYS_PROC=/proc/sys/kernel/keys/maxkeys
readonly KEYS_MAXBYTES_PROC=/proc/sys/kernel/keys/maxbytes
# perf_event_paranoid ceiling: Ubuntu's kernel default (4) blocks unprivileged perf stat; dotfiles
# persists and applies exactly this value on devtools hosts and never loosens a lower one.
# See docs/superpowers/specs/2026-11-25-perf-event-paranoid-ceiling-design.md
# Read by lib/linux_ubuntu.sh:_install_ubuntu_perf and lib/helpers.sh:_doctor_check_perf_paranoid.
readonly PERF_EVENT_PARANOID_MAX=2
readonly PERF_SYSCTL_CONF=/etc/sysctl.d/90-dotfiles-perf.conf
readonly PERF_EVENT_PARANOID_PROC=/proc/sys/kernel/perf_event_paranoid
# /tmp inode ceiling: systemd's stock tmp.mount caps tmpfs at nr_inodes=1m, which an
# unreaped scratch pile exhausted on 2026-10-20. The drop-in repeats the stock options
# with only nr_inodes changed, because a drop-in's Options= replaces the unit's line.
# Read by lib/linux_ubuntu.sh:_install_ubuntu_tmp_inodes. Spec:
# docs/superpowers/specs/2026-10-20-tmp-inode-reaper-design.md (ai-config)
readonly TMP_MOUNT_DROPIN=/etc/systemd/system/tmp.mount.d/override.conf
readonly TMP_NR_INODES=16777216 # written as 16m in TMP_MOUNT_OPTIONS
readonly TMP_MOUNT_OPTIONS='Options=mode=1777,strictatime,nosuid,nodev,size=50%%,nr_inodes=16m,x-systemd.graceful-option=usrquota'
readonly SYSTEMD_RUN_DIR=/run/systemd/system
readonly AI_CONFIG="ai-config"
# read by lib/helpers.sh:setup_dotfile_symlinks and lib/workflows.sh:setup_ai_config
readonly AI_CONFIG_DIR="${PERSONAL_GITREPOS}/${AI_CONFIG}"

# read by lib/developer.sh:_aws_verify_zip and lib/helpers.sh:_doctor_check_aws_key_expiry
# to locate keys/aws-cli-team.asc.
#
# Two constraints, both load-bearing; CLAUDE.md's Test Seams section carries the
# measurements. Resolve at SOURCE time, never at the point of use: every entry
# point sources this file relatively, and update_aws_cli cd's to the download
# directory before calling _aws_verify_zip, where the derivation returns empty.
# (_doctor_check_aws_key_expiry is latent -- run_doctor does not cd -- and reads
# the constant so the two copies cannot drift.) Keep it a PLAIN assignment: a
# ${VAR:-} guard protects no reachable case and makes the directory holding a
# signing key env-settable.
# Declared and assigned on separate lines: `readonly VAR="$(cmd)"` masks the
# command substitution's exit status (SC2155), and an empty value here is
# precisely the failure this constant exists to prevent.
# The directory is cut with parameter expansion, not dirname (no process); a bare
# `constants.sh` has no slash to cut at, so it falls back to the current directory.
_CONSTANTS_DIR="${BASH_SOURCE[0]%/*}"
[[ ${_CONSTANTS_DIR} == "${BASH_SOURCE[0]}" ]] && _CONSTANTS_DIR=.
DOTFILES_REPO_ROOT="$(cd "${_CONSTANTS_DIR}/.." && pwd)"
unset _CONSTANTS_DIR
readonly DOTFILES_REPO_ROOT

# Vendored HashiCorp apt signing key. A plain assignment resolved at source time, for
# the reason given above DOTFILES_REPO_ROOT: the key decides which signer root apt trusts,
# so no ${VAR:-} guard makes its location env-settable.
# read by lib/linux_ubuntu.sh:_install_ubuntu_hashicorp
HASHICORP_KEY_PATH="${DOTFILES_REPO_ROOT}/keys/hashicorp.asc"

HOSTNAME=$(hostname -s)

# oh-my-zsh bootstrap branch — no tagged releases; master is the distribution branch
# read by lib/helpers.sh:setup_dotfile_symlinks
OH_MY_ZSH_VER="master"

# Homebrew install script commit SHA — content-addressable; avoids HEAD which can change
# check: ./setup_env.sh -t check-versions (report-only — update manually after reviewing the diff URL)
# read by lib/macos.sh:install_homebrew, lib/workflows.sh:_check_cv_homebrew_install, scripts/bootstrap_linux.sh, scripts/bootstrap_mac.sh
HOMEBREW_INSTALL_SHA="d17e74230425aaad45f4c5da9c7d563744cb9b80"
