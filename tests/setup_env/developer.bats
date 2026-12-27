#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export MOCK_ID_U=1000
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}/software_downloads"
  # setup_ansible's always-run block resolves the pyenv root as
  # _OVERRIDE_PYENV_ROOT, then PYENV_ROOT, then HOME. A developer shell exports
  # the real PYENV_ROOT, so without this every skip-path test would write the
  # operator's real ~/.pyenv/version and pyenv.d/. Tests that need the root
  # under the fixture HOME unset the override themselves (_epp_setup does).
  unset PYENV_ROOT
  export _OVERRIDE_PYENV_ROOT="${BATS_TEST_TMPDIR}/pyenv-root"
  # load_setup_env above sources lib/constants.sh BEFORE this HOME override, so
  # GITREPOS="${HOME}/git-repos" is already bound to the REAL home. update_aws_cli
  # ends with `cd "${PERSONAL_GITREPOS}/${DOTFILES}"`, so without these exports the
  # positive tests pass only on a machine where ~/git-repos/personal/dotfiles
  # happens to exist -- green here, red on ubuntu-latest, which has no such path.
  # Same shape as extracted_functions.bats:12-19, and at setup() scope so the trap
  # is not left armed for the next test added to this file.
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  # The VARIABLES are setup()-scope; the DIRECTORY is not. `clone_personal_repos:
  # calls git clone for dotfiles when dir missing` (below) requires
  # ${PERSONAL_GITREPOS}/${DOTFILES} to be ABSENT, so creating it here would make
  # that test assert nothing while still passing its status check. Each test that
  # needs the directory creates it itself.
}

teardown() {
  local _root_paths=0
  assert_no_real_root_paths || _root_paths=1
  rm -f "${MOCK_CALLS_FILE:-}"
  # _dev_make_signing_key spawns a real gpg-agent/scdaemon bound to each
  # homedir it creates; kill them here rather than leaking orphans across
  # the suite (same class of leak the design's own EXIT trap exists to
  # bound for _aws_verify_zip's OWN throwaway ring).
  if [[ -f "${BATS_TEST_TMPDIR}/_gpg_homedirs" ]]; then
    while IFS= read -r _gpg_homedir; do
      gpgconf --homedir "${_gpg_homedir}" --kill all >/dev/null 2>&1
    done < "${BATS_TEST_TMPDIR}/_gpg_homedirs"
  fi
  return "${_root_paths}"
}

# ── setup_vim_plugins ────────────────────────────────────────────────────────

@test "setup_vim_plugins: creates .vim/plugged and .vim/autoload directories" {
  run setup_vim_plugins
  [ "$status" -eq 0 ]
  [ -d "${HOME}/.vim/plugged" ]
  [ -d "${HOME}/.vim/autoload" ]
}

@test "setup_vim_plugins: downloads plug.vim when it does not exist" {
  run setup_vim_plugins
  [ "$status" -eq 0 ]
  grep -q "curl.*plug.vim" "${MOCK_CALLS_FILE}"
}

@test "setup_vim_plugins: skips curl when plug.vim already exists" {
  mkdir -p "${HOME}/.vim/autoload"
  touch "${HOME}/.vim/autoload/plug.vim"
  run setup_vim_plugins
  [ "$status" -eq 0 ]
  ! grep -q "curl.*plug.vim" "${MOCK_CALLS_FILE}"
}

@test "setup_vim_plugins: returns non-zero when the plug.vim download fails" {
  # run_setup_or_developer warns on this status, so it must not be swallowed.
  export MOCK_CURL_EXIT=22
  run setup_vim_plugins
  [ "$status" -ne 0 ]
  [ ! -s "${HOME}/.vim/autoload/plug.vim" ]
}

@test "setup_vim_plugins: a cut-off download leaves no plug.vim, so the next run fetches again" {
  # curl writes what it got and fails; a plug.vim left behind would never be replaced.
  curl() {
    local _out="" _prev="" _a
    for _a in "$@"; do
      [[ "${_prev}" == -*o ]] && _out="${_a}"
      _prev="${_a}"
    done
    printf 'half a file' > "${_out}"
    return 18
  }
  run setup_vim_plugins
  [ "$status" -ne 0 ]
  [ ! -e "${HOME}/.vim/autoload/plug.vim" ]
  [ -z "$(ls -A "${HOME}/.vim/autoload")" ]
}

# ── update_aws_cli ───────────────────────────────────────────────────────────

@test "update_aws_cli: returns 1 when curl fails on macOS" {
  export MACOS=1 HAS_AWS=1
  unset LINUX
  mkdir -p "${HOME}/software_downloads/awscli"
  export MOCK_CURL_EXIT=1
  run update_aws_cli
  [ "$status" -eq 1 ]
}

@test "update_aws_cli: returns 0 when every command succeeds on macOS" {
  # update_aws_cli ends with `cd "${PERSONAL_GITREPOS}/${DOTFILES}"`; this test
  # runs through to it, so the directory must exist. Created here rather than in
  # setup() -- see the note there.
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  export MACOS=1 HAS_AWS=1
  unset LINUX
  mkdir -p "${HOME}/software_downloads/awscli"
  # _aws_verify_pkg now gates the installer -- give it a passing pkgutil
  # read so this test still reaches the installer step it was written for.
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run update_aws_cli
  [ "$status" -eq 0 ]
  grep -q "installer -pkg" "${MOCK_CALLS_FILE}"
}

@test "update_aws_cli: removes the pkg when the installer fails on macOS" {
  export MACOS=1 HAS_AWS=1
  unset LINUX
  mkdir -p "${HOME}/software_downloads/awscli"
  export MOCK_INSTALLER_EXIT=1
  # Verification must pass here too, or the pkg is removed by the verify-
  # failure arm instead of the installer-failure arm this test is about.
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run update_aws_cli
  [ "$status" -eq 1 ]
  [ ! -f "${HOME}/software_downloads/awscli/AWSCLIV2.pkg" ]
  grep -q "installer -pkg" "${MOCK_CALLS_FILE}"
}

@test "update_aws_cli: creates the awscli directory before cd on macOS" {
  # update_aws_cli ends with `cd "${PERSONAL_GITREPOS}/${DOTFILES}"`; this test
  # runs through to it, so the directory must exist. Created here rather than in
  # setup() -- see the note there.
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  # software_downloads/awscli deliberately absent -- setup() only creates
  # software_downloads itself. This drives the macOS/Linux mkdir asymmetry:
  # the Linux branch has always created its own directory; the macOS branch
  # did not, and would fail here via the `cd ... || return 1` guard alone.
  run update_aws_cli
  [ "$status" -eq 0 ]
  [ -d "${HOME}/software_downloads/awscli" ]
}

@test "update_aws_cli: does not install an unverified pkg on macOS (verification fails twice)" {
  export MACOS=1 HAS_AWS=1
  unset LINUX
  mkdir -p "${HOME}/software_downloads/awscli"
  # MOCK_PKGUTIL_EXIT defaults to 1 (unmocked failure) -- _aws_verify_pkg
  # never sees the AWS team-ID string, so both the first attempt and the
  # single retry fail.
  run update_aws_cli
  [ "$status" -ne 0 ]
  refute_grep "installer -pkg" "${MOCK_CALLS_FILE:-/dev/null}"
  [ ! -f "${HOME}/software_downloads/awscli/AWSCLIV2.pkg" ]
  # Pins the retry itself: without it, a single fetch+verify+fail produces
  # the SAME status/no-installer/no-file observable, so this line is what
  # keeps the mechanism from silently reverting to no retry at all.
  [ "$(grep -c "AWSCLIV2.pkg -o AWSCLIV2.pkg" "${MOCK_CALLS_FILE}")" -eq 2 ]
}

@test "update_aws_cli: fetches the .sig on Linux and retries verification once before giving up" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  mkdir -p "${HOME}/software_downloads/awscli"
  local _counter="${BATS_TEST_TMPDIR}/verify_calls"
  # Stub the already-tested verifier so this test is about update_aws_cli's
  # own retry orchestration, not about gpg. _aws_verify_zip has its own
  # real-gpg tests above; re-deriving a signature failure/success pair here
  # would test gpg a second time and update_aws_cli's retry logic not at all.
  _aws_verify_zip() {
    local _n
    _n=$(( $(cat "${_counter}" 2>/dev/null || printf '0') + 1 ))
    printf '%s' "${_n}" > "${_counter}"
    [[ "${_n}" -ge 2 ]]
  }
  run update_aws_cli
  [ "$status" -eq 0 ]
  [ "$(cat "${_counter}")" -eq 2 ]
  grep -q "https://awscli.amazonaws.com/awscli-exe-linux-.*\.zip\.sig" "${MOCK_CALLS_FILE}"
  # Positive control: a run that ultimately succeeds must still reach and
  # invoke the installer -- a suite of only-rejects below cannot otherwise
  # tell "correctly rejecting" from "never ran".
  grep -q "aws/install" "${MOCK_CALLS_FILE}"
}

@test "update_aws_cli: fails and never installs when Linux zip verification fails twice" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 1; }
  run update_aws_cli
  [ "$status" -ne 0 ]
  refute_grep "aws/install" "${MOCK_CALLS_FILE:-/dev/null}"
}

@test "update_aws_cli: removes the zip and .sig on Linux when verification fails twice" {
  # Mirrors the macOS pkg-cleanup test above: an artifact that failed
  # signature verification twice must not be left on disk where a human
  # could unzip and install it by hand.
  export LINUX=1 HAS_AWS=1
  unset MACOS
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 1; }
  run update_aws_cli
  [ "$status" -ne 0 ]
  [ ! -f "${HOME}/software_downloads/awscli/awscliv2.zip" ]
  [ ! -f "${HOME}/software_downloads/awscli/awscliv2.zip.sig" ]
}

@test "update_aws_cli: a .sig 404 on Linux is reported as could-not-fetch, not did-not-verify" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  mkdir -p "${HOME}/software_downloads/awscli"
  # Local override of the zip's own fetch call: the zip succeeds via the
  # shared mock, the .sig 404s (curl -f style, rc=22) before _aws_verify_zip
  # is ever reached -- so a message conflating the two would be a defect in
  # update_aws_cli, not in the verifier.
  curl() {
    [[ "$*" == *".zip.sig"* ]] && return 22
    command curl "$@"
  }
  export -f curl
  run update_aws_cli
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not fetch"* ]]
  [[ "$output" != *"did not verify"* ]]
  refute_grep "aws/install" "${MOCK_CALLS_FILE:-/dev/null}"
}

# ── install_aws_tools ────────────────────────────────────────────────────────
#
# _AWS_BIN gates the "already installed" check (`command -v "${_AWS_BIN:-aws}"`).
# Read unconditionally, defaults to `aws`. Without this seam these tests are
# not hermetic: `command -v aws` resolves to a REAL absolute-path binary on
# any machine that already has awscli installed (this dev machine among
# them -- /usr/local/bin/aws -> /usr/local/aws-cli/aws), so the guard would
# silently short-circuit every "fresh install" test and there would be no way
# to drive the "already installed" branch independent of actual machine
# state. Same class as _AWS_GPG_BIN/_AWS_PKGUTIL_BIN above (shell.md:
# an absolute-path default silently defeats a PATH-based stub).
#
# Every fresh-install test below points _AWS_BIN at a path guaranteed absent.

@test "install_aws_tools: returns 1 when wget fails fetching the pkg on macOS" {
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  export MOCK_WGET_EXIT=1
  run install_aws_tools
  [ "$status" -eq 1 ]
}

@test "install_aws_tools: installs on macOS even when a stale pkg is already present" {
  # The pre-fix guard was `[[ ! -f <download> ]]` -- a leftover pkg from an
  # interrupted run suppressed the install entirely and the function
  # returned success having done nothing. This is the regression test for
  # that fix: a stale file must NOT suppress the install.
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  printf 'stale partial download\n' > "${HOME}/software_downloads/awscli/AWSCLIV2.pkg"
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "AWSCLIV2.pkg" "${MOCK_CALLS_FILE}"
  grep -q "installer -pkg" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools: does not reinstall on macOS when aws is already on PATH" {
  local _fixture_bin="${BATS_TEST_TMPDIR}/fixture-bin"
  mkdir -p "${_fixture_bin}"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_fixture_bin}/fake-aws"
  chmod +x "${_fixture_bin}/fake-aws"
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export _AWS_BIN="${_fixture_bin}/fake-aws"
  run install_aws_tools
  [ "$status" -eq 0 ]
  refute_grep "AWSCLIV2.pkg" "${MOCK_CALLS_FILE:-/dev/null}"
}

@test "install_aws_tools: does not install an unverified pkg on macOS (verification fails twice)" {
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  # MOCK_PKGUTIL_EXIT defaults to 1 (unmocked failure) -- both the first
  # attempt and the single retry fail.
  run install_aws_tools
  [ "$status" -ne 0 ]
  refute_grep "installer -pkg" "${MOCK_CALLS_FILE:-/dev/null}"
  [ ! -f "${HOME}/software_downloads/awscli/AWSCLIV2.pkg" ]
  [ "$(grep -c "^wget " "${MOCK_CALLS_FILE}")" -eq 2 ]
}

@test "install_aws_tools: returns 1 and removes the pkg when the installer fails on macOS" {
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  export MOCK_INSTALLER_EXIT=1
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run install_aws_tools
  [ "$status" -eq 1 ]
  [ ! -f "${HOME}/software_downloads/awscli/AWSCLIV2.pkg" ]
  grep -q "installer -pkg" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools: full success path on macOS installs and reports success" {
  # Positive control: a suite of only-rejects cannot tell "correctly
  # rejecting" from "never ran".
  export MACOS=1 HAS_AWS=1
  unset LINUX
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "installer -pkg" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools: returns 1 when wget fails fetching the zip on Linux" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  export MOCK_WGET_EXIT=1
  run install_aws_tools
  [ "$status" -eq 1 ]
}

@test "install_aws_tools: a .sig fetch failure on Linux is reported as could-not-fetch, not did-not-verify" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  wget() {
    [[ "$*" == *".zip.sig"* ]] && return 1
    command wget "$@"
  }
  export -f wget
  run install_aws_tools
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not fetch"* ]]
  [[ "$output" != *"did not verify"* ]]
  refute_grep "aws/install" "${MOCK_CALLS_FILE:-/dev/null}"
}

@test "install_aws_tools: installs on Linux even when a stale zip is already present" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  printf 'stale partial download\n' > "${HOME}/software_downloads/awscli/awscliv2.zip"
  _aws_verify_zip() { return 0; }
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "awscliv2.zip" "${MOCK_CALLS_FILE}"
  grep -q "aws/install" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools: does not reinstall on Linux when aws is already on PATH" {
  local _fixture_bin="${BATS_TEST_TMPDIR}/fixture-bin"
  mkdir -p "${_fixture_bin}"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_fixture_bin}/fake-aws"
  chmod +x "${_fixture_bin}/fake-aws"
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${_fixture_bin}/fake-aws"
  run install_aws_tools
  [ "$status" -eq 0 ]
  refute_grep "awscliv2.zip" "${MOCK_CALLS_FILE:-/dev/null}"
}

@test "install_aws_tools: fails and never installs when Linux zip verification fails twice" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 1; }
  run install_aws_tools
  [ "$status" -ne 0 ]
  refute_grep "aws/install" "${MOCK_CALLS_FILE:-/dev/null}"
}

@test "install_aws_tools: removes the zip and .sig on Linux when verification fails twice" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 1; }
  run install_aws_tools
  [ "$status" -ne 0 ]
  [ ! -f "${HOME}/software_downloads/awscli/awscliv2.zip" ]
  [ ! -f "${HOME}/software_downloads/awscli/awscliv2.zip.sig" ]
}

@test "install_aws_tools: returns 1 when unzip fails on Linux" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 0; }
  export MOCK_UNZIP_EXIT=1
  run install_aws_tools
  [ "$status" -eq 1 ]
  refute_grep "aws/install" "${MOCK_CALLS_FILE:-/dev/null}"
}

@test "install_aws_tools: returns 1 and removes the zip and .sig when aws/install fails on Linux" {
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 0; }
  export MOCK_SUDO_EXIT=1
  run install_aws_tools
  [ "$status" -eq 1 ]
  [ ! -f "${HOME}/software_downloads/awscli/awscliv2.zip" ]
  [ ! -f "${HOME}/software_downloads/awscli/awscliv2.zip.sig" ]
}

@test "install_aws_tools: full success path on Linux installs and reports success" {
  # Positive control: a suite of only-rejects cannot tell "correctly
  # rejecting" from "never ran".
  export LINUX=1 HAS_AWS=1
  unset MACOS
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 0; }
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "aws/install" "${MOCK_CALLS_FILE}"
}

# ── update_rust ──────────────────────────────────────────────────────────────

@test "update_rust: skips when neither UBUNTU nor MACOS is set" {
  unset UBUNTU MACOS
  export HAS_RUST=1
  run update_rust
  [ "$status" -eq 0 ]
  # Counted, not `! grep`: a leading `!` does not fail a bats test (SC2314).
  touch "${MOCK_CALLS_FILE}"
  [ "$(grep -c "rustup" "${MOCK_CALLS_FILE}")" -eq 0 ]
}

@test "update_rust: calls ~/.cargo/bin/rustup when it exists" {
  export UBUNTU=1
  export HAS_RUST=1
  mkdir -p "${HOME}/.cargo/bin"
  cp "${BATS_TEST_DIRNAME}/../../tests/mocks/rustup" "${HOME}/.cargo/bin/rustup"
  chmod +x "${HOME}/.cargo/bin/rustup"
  run update_rust
  [ "$status" -eq 0 ]
  grep -q "rustup self update" "${MOCK_CALLS_FILE}"
  grep -q "rustup component add" "${MOCK_CALLS_FILE}"
}

@test "update_rust: uses PATH rustup when ~/.cargo/bin/rustup is missing" {
  export UBUNTU=1
  export HAS_RUST=1
  # No ~/.cargo/bin/rustup in fake HOME; tests/mocks/rustup is in PATH via load_mocks
  run update_rust
  [ "$status" -eq 0 ]
  grep -q "rustup self update" "${MOCK_CALLS_FILE}"
}

@test "update_rust: logs warning when rustup not found" {
  export UBUNTU=1
  export HAS_RUST=1
  # Restrict PATH so command -v rustup fails (no mocks, no ~/.cargo/bin/rustup)
  PATH="$(refusing_sudo_path /usr/bin:/bin:/usr/sbin:/sbin)"
  run update_rust
  [ "$status" -eq 0 ]
  [[ "$output" == *"rustup not found"* ]]
}

@test "update_rust: does not call nextest curl when rustup found (brew manages updates)" {
  export UBUNTU=1
  export HAS_RUST=1
  mkdir -p "${HOME}/.cargo/bin"
  cp "${BATS_TEST_DIRNAME}/../../tests/mocks/rustup" "${HOME}/.cargo/bin/rustup"
  chmod +x "${HOME}/.cargo/bin/rustup"
  printf '#!/usr/bin/env bash\n' > "${HOME}/.cargo/bin/cargo-nextest"
  chmod +x "${HOME}/.cargo/bin/cargo-nextest"
  export PATH="${HOME}/.cargo/bin:${PATH}"
  run update_rust
  [ "$status" -eq 0 ]
  run grep "nexte.st" "${MOCK_CALLS_FILE:-/dev/null}"
  [ "$status" -ne 0 ]
}

@test "update_rust: skips nextest update when rustup not found" {
  export UBUNTU=1
  export HAS_RUST=1
  PATH="$(refusing_sudo_path /usr/bin:/bin:/usr/sbin:/sbin)"
  run update_rust
  [ "$status" -eq 0 ]
  ! grep -q "get.nexte.st" "${MOCK_CALLS_FILE:-/dev/null}"
}

# ── update_rust: fail-fast across all three rustup calls ─────────────────────
#
# One helper, driven four ways. Three tests asserting rc=1 and BOTH halves of
# fail-fast -- the failing subcommand ran, the NEXT one did not -- plus one
# all-succeed case pinning the whole sequence in order.
#
# Why not a single "returns 1 when rustup update fails" test: mutation showed it
# verified one of the three `|| return 1` guards. Deleting the guard from
# `self update` or from `component add` survived all 14 update_rust tests across
# both files, and asserting only `status -eq 1` also passes when rustup never
# resolves at all -- so it could not tell "the guard propagated" from "nothing
# ran". Each test below now names a guard no other test kills.
#
# PATH carries no inherited entries and no repo mock: the fixture bin, then the
# minimal system set. A filtered PATH is not inert -- it leaves ~/.cargo/bin
# reachable, which is how an earlier version of this test ran a real
# `rustup self update` against the operator's toolchain (tdd.md E2).
# _rustup_mock_in <dir> <failing-args> [calls-file] -- writes a rustup mock into
# <dir> that logs its argv and exits 1 only for the exact <failing-args>, or
# when its cwd holds a rust-toolchain.toml.
_rustup_mock_in() {
  local _dir="$1" _fail="$2" _calls="${3:-${BATS_TEST_TMPDIR}/rustup_calls}"
  mkdir -p "${_dir}"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" "$*" >> "%s"\n' "${_calls}"
    # Mimics real rustup refusing a rust-toolchain.toml in the cwd that names
    # an uninstalled toolchain (measured, rustup 1.29.2).
    printf '[ -e "${PWD}/rust-toolchain.toml" ] && exit 1\n'
    printf '[ "$*" = "%s" ] && exit 1\n' "${_fail}"
    printf 'exit 0\n'
  } > "${_dir}/rustup"
  chmod +x "${_dir}/rustup"
}

_rust_mock() {
  _rustup_mock_in "${BATS_TEST_TMPDIR}/bin" "$1"
  PATH="${BATS_TEST_TMPDIR}/bin:$(refusing_sudo_path /usr/bin:/bin:/usr/sbin:/sbin)"
  export HOME="${BATS_TEST_TMPDIR}"
  export UBUNTU=1 HAS_RUST=1
}

@test "update_rust returns 1 and stops when 'self update' fails" {
  _rust_mock "self update"
  run update_rust
  [ "$status" -eq 1 ]
  grep -qx "self update" "${BATS_TEST_TMPDIR}/rustup_calls"
  # fail-fast: neither later subcommand may have run. Counted, not `! grep` --
  # SC2314: a leading `!` does NOT fail a bats test, so the negative form is
  # inert and would pass whether or not the subcommand ran.
  [ "$(grep -cx "update" "${BATS_TEST_TMPDIR}/rustup_calls")" -eq 0 ]
  [ "$(grep -cx "component add rust-analyzer" "${BATS_TEST_TMPDIR}/rustup_calls")" -eq 0 ]
}

@test "update_rust returns 1 and stops when 'update' fails" {
  _rust_mock "update"
  run update_rust
  [ "$status" -eq 1 ]
  grep -qx "self update" "${BATS_TEST_TMPDIR}/rustup_calls"
  grep -qx "update" "${BATS_TEST_TMPDIR}/rustup_calls"
  ! grep -qx "component add rust-analyzer" "${BATS_TEST_TMPDIR}/rustup_calls"
}

# The guard on `component add` is an EQUIVALENT MUTANT: it is the terminal
# statement, so dropping `|| return 1` leaves its non-zero exit as the function's
# return value regardless. Measured -- with the guard removed, this test still
# passes. Kept because the three calls should read alike, not because a test can
# tell the difference. Do not add an assertion to "cover" it; none can.
@test "update_rust returns 1 when 'component add' fails" {
  _rust_mock "component add rust-analyzer"
  run update_rust
  [ "$status" -eq 1 ]
  grep -qx "component add rust-analyzer" "${BATS_TEST_TMPDIR}/rustup_calls"
}

@test "update_rust runs all three subcommands in order when each succeeds" {
  _rust_mock "__none__"
  run update_rust
  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/rustup_calls")" = "show active-toolchain
self update
update
component add rust-analyzer" ]
}

# rustup honours a rust-toolchain.toml in the working directory and its parents,
# so `-t update` run from inside a Rust repo pinned to an uninstalled toolchain
# failed `show active-toolchain` (a spurious "no default toolchain" WARN), and
# would otherwise have run `component add` against the pinned toolchain.
@test "update_rust ignores a rust-toolchain.toml in the caller's working directory" {
  _rust_mock "__none__"
  mkdir -p "${BATS_TEST_TMPDIR}/pinned-repo"
  printf '[toolchain]\nchannel = "1.42.0"\n' > "${BATS_TEST_TMPDIR}/pinned-repo/rust-toolchain.toml"
  cd "${BATS_TEST_TMPDIR}/pinned-repo"
  run update_rust
  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/rustup_calls")" = "show active-toolchain
self update
update
component add rust-analyzer" ]
  # Called directly, not via `run` (itself a subshell): the function must not
  # move its caller's working directory.
  update_rust > /dev/null 2>&1
  [ "${PWD}" = "${BATS_TEST_TMPDIR}/pinned-repo" ]
}

# The cd guard's failure branch. `cd` is shadowed rather than HOME pointed at a
# missing directory, so the rustup the mock seeded under the fixture HOME stays
# resolvable and the test proves the guard, not a resolution failure.
@test "update_rust returns 1 and runs no rustup when it cannot cd to HOME" {
  _rust_mock "__none__"
  cd() { [[ $1 == "${HOME}" ]] && return 1; builtin cd "$@"; }
  run update_rust
  [ "$status" -eq 1 ]
  [ ! -e "${BATS_TEST_TMPDIR}/rustup_calls" ]
}

# ── update_rust on macOS ─────────────────────────────────────────────────────
#
# Until 2026-09-29 update_rust was gated on UBUNTU, so no mac ever updated its
# toolchain: the laptop was still on rustc 1.68.1 (2023-03-20) when the
# CARGO_TOOLS pins started needing edition 2024 (cargo >= 1.85). Homebrew's
# rustup formula is keg-only, so its rustup is found by keg path, not PATH.
# _OVERRIDE_RUSTUP_BREW_KEGS points that lookup at a fixture; load_mocks
# defaults it to a nonexistent directory so no test reaches a real keg.

_macos_rust_env() {
  export HOME="${BATS_TEST_TMPDIR}"
  PATH="$(refusing_sudo_path /usr/bin:/bin:/usr/sbin:/sbin)"
  export MACOS=1 HAS_RUST=1
  unset UBUNTU
}

@test "update_rust runs on macOS with a rustup-init managed ~/.cargo/bin/rustup" {
  _macos_rust_env
  _rustup_mock_in "${HOME}/.cargo/bin" "__none__"
  # A keg rustup is present too: ~/.cargo/bin/rustup must win over it.
  _rustup_mock_in "${BATS_TEST_TMPDIR}/keg/bin" "__none__" "${BATS_TEST_TMPDIR}/keg_calls"
  export _OVERRIDE_RUSTUP_BREW_KEGS="${BATS_TEST_TMPDIR}/keg/bin"
  run update_rust
  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/rustup_calls")" = "show active-toolchain
self update
update
component add rust-analyzer" ]
  [ ! -e "${BATS_TEST_TMPDIR}/keg_calls" ]
}

@test "update_rust finds Homebrew's keg-only rustup and skips 'self update'" {
  _macos_rust_env
  # The keg is a symlink, as a real one is (opt/rustup -> Cellar/rustup/<ver>)
  # and as macOS's /var is. Its target is deliberately not a Cellar path, so
  # only the unresolved keg-prefix match can classify it: resolving the
  # rustup path before comparing against an unresolved prefix never matches.
  _rustup_mock_in "${BATS_TEST_TMPDIR}/keg-target/bin" "__none__"
  ln -s "${BATS_TEST_TMPDIR}/keg-target" "${BATS_TEST_TMPDIR}/keg"
  export _OVERRIDE_RUSTUP_BREW_KEGS="${BATS_TEST_TMPDIR}/keg/bin"
  run update_rust
  [ "$status" -eq 0 ]
  # Homebrew builds rustup with self-update compiled out; calling it exits 1.
  [ "$(cat "${BATS_TEST_TMPDIR}/rustup_calls")" = "show active-toolchain
update
component add rust-analyzer" ]
  [[ "$output" == *"Homebrew"* ]]
}

@test "update_rust falls through a dangling ~/.cargo/bin/rustup to the keg" {
  # The laptop's shape: ~/.cargo/bin/rustup -> a removed rustup-init.
  _macos_rust_env
  mkdir -p "${HOME}/.cargo/bin"
  ln -s "${BATS_TEST_TMPDIR}/gone/rustup-init" "${HOME}/.cargo/bin/rustup"
  _rustup_mock_in "${BATS_TEST_TMPDIR}/keg/bin" "__none__"
  export _OVERRIDE_RUSTUP_BREW_KEGS="${BATS_TEST_TMPDIR}/keg/bin"
  run update_rust
  [ "$status" -eq 0 ]
  grep -qx "update" "${BATS_TEST_TMPDIR}/rustup_calls"
}

@test "update_rust skips 'self update' for a PATH rustup that resolves into a Homebrew Cellar" {
  # /opt/homebrew/bin/rustup -> ../Cellar/rustup/<ver>/bin/rustup on the laptop.
  _macos_rust_env
  _rustup_mock_in "${BATS_TEST_TMPDIR}/Cellar/rustup/1.29.1/bin" "__none__"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  ln -s "${BATS_TEST_TMPDIR}/Cellar/rustup/1.29.1/bin/rustup" "${BATS_TEST_TMPDIR}/bin/rustup"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
  run update_rust
  [ "$status" -eq 0 ]
  [ "$(grep -cx "self update" "${BATS_TEST_TMPDIR}/rustup_calls")" -eq 0 ]
  grep -qx "update" "${BATS_TEST_TMPDIR}/rustup_calls"
}

@test "update_rust returns 2 and names the remedy when rustup has no default toolchain" {
  _macos_rust_env
  _rustup_mock_in "${BATS_TEST_TMPDIR}/keg/bin" "show active-toolchain"
  export _OVERRIDE_RUSTUP_BREW_KEGS="${BATS_TEST_TMPDIR}/keg/bin"
  run update_rust
  [ "$status" -eq 2 ]
  [[ "$output" == *"default stable"* ]]
  [ "$(grep -cx "update" "${BATS_TEST_TMPDIR}/rustup_calls")" -eq 0 ]
  [ "$(grep -cx "component add rust-analyzer" "${BATS_TEST_TMPDIR}/rustup_calls")" -eq 0 ]
}

# ── clone_personal_repos ─────────────────────────────────────────────────────

@test "clone_personal_repos: skips git clone when dotfiles dir exists" {
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  mkdir -p "${PERSONAL_GITREPOS}/dotfiles"
  run clone_personal_repos
  [ "$status" -eq 0 ]
  # Compare the clone destination (last field) exactly: a regex on "dotfiles" also
  # matches every other repo's line when TMPDIR's path contains that word.
  run awk -v dest="${PERSONAL_GITREPOS}/dotfiles" '$1 == "git" && $2 == "clone" && $NF == dest { found = 1 } END { exit !found }' "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
  # Positive control: another repo's clone is logged, so the log and matcher work.
  run awk -v dest="${PERSONAL_GITREPOS}/terraform_ansible" '$1 == "git" && $2 == "clone" && $NF == dest { found = 1 } END { exit !found }' "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

@test "clone_personal_repos: calls git clone for dotfiles when dir missing" {
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  mkdir -p "${PERSONAL_GITREPOS}"
  run clone_personal_repos
  [ "$status" -eq 0 ]
  grep -q "git clone.*dotfiles" "${MOCK_CALLS_FILE}"
}

# A shell function outranks tests/mocks/git on PATH, so one test can fail a
# single named clone and let the others succeed.
_clone_fails_for() {
  _CLONE_FAIL_REPO="$1"
  git() {
    printf 'git %s\n' "$*" >> "${MOCK_CALLS_FILE}"
    [[ "$1" == "clone" && "$2" == *"/${_CLONE_FAIL_REPO}.git" ]] && return 128
    return 0
  }
}

@test "clone_personal_repos: a failed first clone returns 1 and still attempts every other repo" {
  mkdir -p "${PERSONAL_GITREPOS}"
  _clone_fails_for dotfiles
  run clone_personal_repos
  [ "$status" -eq 1 ]
  [ "$(grep -c '^git clone ' "${MOCK_CALLS_FILE}")" -eq 6 ]
  grep -q "git clone.*/terraform_ansible.git" "${MOCK_CALLS_FILE}"
  [[ "$output" == *"dotfiles"*"clone failed"* ]]
}

@test "clone_personal_repos: a failed middle clone returns 1 and names only that repo" {
  mkdir -p "${PERSONAL_GITREPOS}"
  _clone_fails_for kubernetes
  run clone_personal_repos
  [ "$status" -eq 1 ]
  [[ "$output" == *"kubernetes"*"clone failed"* ]]
  [[ "$output" != *"dotfiles"*"clone failed"* ]]
}

@test "clone_personal_repos: returns 0 when every clone succeeds" {
  mkdir -p "${PERSONAL_GITREPOS}"
  _clone_fails_for no-such-repo
  run clone_personal_repos
  [ "$status" -eq 0 ]
  [ "$(grep -c '^git clone ' "${MOCK_CALLS_FILE}")" -eq 6 ]
  [[ "$output" != *"clone failed"* ]]
}

# Security audit F12: a cloned repo absent from both hook lists got no hooks and
# no gap report. Every repo clone_personal_repos clones must be either expected
# to carry hooks or exempted on purpose in config/hook_repos.sh.
@test "clone_personal_repos: every cloned repo is on exactly one hook list" {
  mkdir -p "${PERSONAL_GITREPOS}"
  _clone_fails_for no-such-repo
  run clone_personal_repos
  [ "$status" -eq 0 ]
  source "${REPO_ROOT}/config/hook_repos.sh"
  local _url _name _n=0 _hits
  while read -r _url; do
    _name="${_url##*/}"; _name="${_name%.git}"
    _n=$((_n + 1))
    _hits=0
    [[ " ${HOOK_EXPECTED_REPOS[*]} " == *" ${_name} "* ]] && _hits=$((_hits + 1))
    [[ " ${HOOK_EXEMPT_REPOS[*]} " == *" ${_name} "* ]] && _hits=$((_hits + 1))
    [ "${_hits}" -eq 1 ] || { printf '%s is on %s hook lists\n' "${_name}" "${_hits}"; return 1; }
  done < <(awk '$1 == "git" && $2 == "clone" { print $3 }' "${MOCK_CALLS_FILE}")
  # Positive control: the clone log was read, so the loop above checked something.
  [ "${_n}" -eq 6 ]
}

@test "clone_personal_repos: no longer clones python-learning" {
  mkdir -p "${PERSONAL_GITREPOS}"
  _clone_fails_for no-such-repo
  run clone_personal_repos
  [ "$status" -eq 0 ]
  # run + status, not a bare `! grep`: errexit ignores a negated command, so a
  # bare negation that is not the last line can never fail the test.
  run command grep -q '/python-learning\.git ' "${MOCK_CALLS_FILE}"
  [ "$status" -eq 1 ]
  # Positive control: another repo's clone line matches the same pattern shape.
  run command grep -q '/kubernetes\.git ' "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

# ── setup_ansible — Linux branch ─────────────────────────────────────────────

@test "setup_ansible: calls pyenv update on Linux when Python version absent" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  # `pyenv update` is a plugin command; _ensure_pyenv_python runs it only when
  # `pyenv commands` lists it.
  export MOCK_PYENV_COMMANDS=update
  run setup_ansible
  grep -q "pyenv update" "${MOCK_CALLS_FILE}"
}

@test "the manifest still declares passlib" {
  # passlib backs ansible's password_hash filter; it has no other consumer and
  # is the package most likely to look droppable to someone pruning the list
  grep -q '"passlib"' "${BATS_TEST_DIRNAME}/../../pyproject.toml"
}

# ── declared package set ──────────────────────────────────────────────────────
#
# The package set now lives in one place. wheel's deletion is asserted against
# that declaration rather than against a pip invocation, because there is no
# longer a pip invocation to inspect. The positive control is a package that
# must still be declared, so a renamed or moved manifest fails loudly instead
# of making the absence assertion vacuous.

@test "pyproject.toml declares the package set and no longer carries wheel" {
  local _manifest="${BATS_TEST_DIRNAME}/../../pyproject.toml"
  [ -f "${_manifest}" ]
  grep -q '"ansible-lint"' "${_manifest}"
  if grep -qE '^\s*"wheel"' "${_manifest}"; then
    printf "wheel is still declared in pyproject.toml\n" >&2
    return 1
  fi
}

@test "pyproject.toml no longer declares boto3" {
  # AWS CLI v1 was a Python package and needed botocore on the same interpreter,
  # which is why boto3 was declared here in the first place. v2 ships a
  # self-contained binary with its own vendored Python, so that reason lapsed.
  # checkov and cloudsplaining were its last dependents and left the lock with
  # checkov (ADR-0063), so boto3 is no longer installed at all; this pins the
  # declaration. Without the assertion the lapsed reason is invisible in the
  # file and a future prune or re-add is silent.
  local _manifest="${BATS_TEST_DIRNAME}/../../pyproject.toml"
  [ -f "${_manifest}" ]
  # positive control: a declaration that must still be there, so a renamed or
  # moved manifest fails loudly instead of making the absence vacuous
  grep -q '"ansible"' "${_manifest}"
  if grep -qE '^\s*"boto3' "${_manifest}"; then
    printf "boto3 is declared again in pyproject.toml\n" >&2
    return 1
  fi
}

@test "pyproject.toml declares no checkov" {
  # checkov pins packaging<24 and asteval==1.0.6 and requires ecdsa; declared in the shared lock it
  # held virtualenv below its fixed release (12 advisories). It installs from Homebrew
  # instead (Brewfile.devtools, ADR-0063); a re-declaration would re-block virtualenv.
  local _manifest="${BATS_TEST_DIRNAME}/../../pyproject.toml"
  [ -f "${_manifest}" ]
  grep -q '"ansible"' "${_manifest}"   # positive control: wrong path cannot pass
  # any quoting and any position on the line; comments stripped first
  if sed 's/#.*//' "${_manifest}" | grep -qE "[\"']checkov([<>=!~ ;@[]|[\"'])"; then
    printf "checkov is declared in pyproject.toml again\n" >&2
    return 1
  fi
}

@test "the package set is declared once — not in lib/developer.sh" {
  if grep -q '_pip_pkgs' "${BATS_TEST_DIRNAME}/../../lib/developer.sh"; then
    printf "lib/developer.sh still carries a hardcoded package array\n" >&2
    return 1
  fi
}

# ── uv-managed dependency install (step 4) ───────────────────────────────────
#
# Both venv-creating sites install from the committed lock rather than from a
# hardcoded array. Each absence assertion carries a positive control, and the
# missing-uv cases assert the function FAILS rather than silently installing
# nothing — a new hard dependency with no guard is worse than the duplication
# it replaces.

@test "setup_ansible: installs from the lock, not a package array" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  run setup_ansible
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  if grep -q "pip install" "${MOCK_CALLS_FILE}"; then
    printf "still installing from a hardcoded package list\n" >&2
    return 1
  fi
}

@test "setup_ansible: uv sync targets the ansible venv" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  run setup_ansible
  grep -q "uv sync.*--group runtime" "${MOCK_CALLS_FILE}"
  grep -q "uv sync.*--group test-lint" "${MOCK_CALLS_FILE}"
  grep -q "uv sync.*--frozen" "${MOCK_CALLS_FILE}"
}

@test "recreate_python_venv: installs from the lock, not a package array" {
  export LINUX=1; unset MACOS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  run recreate_python_venv ansible
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  if grep -q "pip install" "${MOCK_CALLS_FILE}"; then
    printf "still installing from a hardcoded package list\n" >&2
    return 1
  fi
}

# resolve_uv has TWO distinct failure branches and they must not be conflated:
# a misconfigured UV_BIN, and uv genuinely absent. Both mention "uv", so an
# assertion on that substring cannot tell them apart -- and most of the run's
# output mentions uv anyway. Each test below pins its branch's own message.

@test "recreate_python_venv: fails loudly when UV_BIN points at a non-executable" {
  export LINUX=1; unset MACOS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export UV_BIN="${BATS_TEST_TMPDIR}/no-such-uv"
  run recreate_python_venv ansible
  [ "${status}" -ne 0 ]
  if [[ "${output}" != *"UV_BIN is set to"* ]]; then
    printf "took a different failure branch than the UV_BIN one\n" >&2
    return 1
  fi
}

# ── install_pyenv_rehash_hook wiring: setup_ansible / recreate_python_venv ──
#
# A fresh host runs -t setup_user before pyenv creates versions/, so
# install_pyenv_rehash_hook's own [[ -d "${_root}/versions" ]] guard skips
# there. The FIRST rehash that can see the venv's console scripts is the one
# right after uv_sync_venv -- so the install must land strictly before that
# rehash, not merely somewhere in the function. A presence-only assertion
# (both lines appear in MOCK_CALLS_FILE) passes on the broken order too, so
# these assert relative line position via grep -n.

@test "setup_ansible: installs the pyenv rehash hook before pyenv rehash" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  install_pyenv_rehash_hook() { printf 'hook-install\n' >> "${MOCK_CALLS_FILE}"; }
  run setup_ansible
  [ "${status}" -eq 0 ]
  local _hook_line _rehash_line
  _hook_line="$(grep -n '^hook-install$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _rehash_line="$(grep -n '^pyenv rehash$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_hook_line}" ]
  [ -n "${_rehash_line}" ]
  [ "${_hook_line}" -lt "${_rehash_line}" ]
}

@test "setup_ansible: installs the hook when the ansible venv is already correct" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  # Drive BOTH skip paths at once -- the interpreter version already exists and
  # versions/ansible already points where setup_ansible would point it. That is
  # the ordinary state of a provisioned box, and it is the state every other
  # setup_ansible test in this file avoids: they all exercise the create path.
  #
  # Measured 2026-09-18 on claude and workstation: `-t developer` returned 0 and
  # left ~/.pyenv/pyenv.d/rehash/ absent, because the hook install sat INSIDE the
  # venv-creation block. So the headline fix of #282 could not reach an
  # already-provisioned machine at all.
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible"
  # setup_ansible now requires an executable interpreter, not just the directory.
  _epp_fixture_python
  ln -sfn "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" \
    "${HOME}/.pyenv/versions/ansible"
  install_pyenv_rehash_hook() { printf 'hook-install\n' >> "${MOCK_CALLS_FILE}"; }
  run setup_ansible
  [ "${status}" -eq 0 ]
  grep -q '^hook-install$' "${MOCK_CALLS_FILE}"
  # Positive control for the premise: if the create path had run, this test
  # would pass for the old reason and prove nothing about the skip path.
  refute_grep '^pyenv virtualenv ' "${MOCK_CALLS_FILE}"
}

# ensure_pyenv_global_ansible wiring. It runs on every pass, not only when the
# venv is created, because the hosts that need the version file are the
# already-provisioned ones. A failure warns and must not mask pyenv rehash's rc.

@test "setup_ansible: sets the pyenv global when the ansible venv is already correct" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible"
  _epp_fixture_python
  ln -sfn "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" \
    "${HOME}/.pyenv/versions/ansible"
  ensure_pyenv_global_ansible() { printf 'pyenv-global\n' >> "${MOCK_CALLS_FILE}"; }
  run setup_ansible
  [ "${status}" -eq 0 ]
  grep -q '^pyenv-global$' "${MOCK_CALLS_FILE}"
}

@test "setup_ansible: writes the pyenv global under the fixture HOME, end to end" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  # The real function, not a stub: root resolves to the fixture HOME because
  # both the override and PYENV_ROOT are unset here.
  unset _OVERRIDE_PYENV_ROOT PYENV_ROOT
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible"
  _epp_fixture_python
  ln -sfn "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" \
    "${HOME}/.pyenv/versions/ansible"
  run setup_ansible
  [ "${status}" -eq 0 ]
  [ "$(cat "${HOME}/.pyenv/version")" = "ansible" ]
}

@test "setup_ansible: a failed pyenv global warns and setup continues" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible"
  _epp_fixture_python
  ln -sfn "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" \
    "${HOME}/.pyenv/versions/ansible"
  ensure_pyenv_global_ansible() { return 1; }
  run setup_ansible
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"pyenv global not set"* ]]
  grep -q '^pyenv rehash$' "${MOCK_CALLS_FILE}"
}

@test "setup_ansible: skips the hook and rehash when pyenv is unresolvable" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  # Same already-provisioned fixture as the test above, so the two form a pair:
  # that one proves the hook DOES install on the skip path, this one proves the
  # guard is what decides it. Without the pair, a guard that never fires and a
  # guard that always fires look identical from the passing side.
  #
  # quiet_which is overridden rather than scrubbing PATH: removing the directory
  # that resolves pyenv also removes the rest of the toolchain the function
  # needs, which is how a scrub turns into a 127 on the CI runner.
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible"
  # setup_ansible now requires an executable interpreter, not just the directory.
  _epp_fixture_python
  ln -sfn "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" \
    "${HOME}/.pyenv/versions/ansible"
  # refute_grep returns true on a MISSING file, so both refutes below would be
  # vacuous if nothing had written to MOCK_CALLS_FILE yet. Today the fixture's
  # `ln -sfn` happens to hit the ln pass-through mock and create it, which is
  # luck, not construction -- touch it so the assertions stay real if the
  # fixture ever stops logging.
  : > "${MOCK_CALLS_FILE}"
  quiet_which() { return 1; }
  install_pyenv_rehash_hook() { printf 'hook-install\n' >> "${MOCK_CALLS_FILE}"; }
  run setup_ansible
  [ "${status}" -eq 0 ]
  refute_grep '^hook-install$' "${MOCK_CALLS_FILE}"
  refute_grep '^pyenv rehash$' "${MOCK_CALLS_FILE}"
  # Positive control for the premise, matching the sibling test: with
  # quiet_which stubbed false the guard is skipped either way, so without this
  # the test cannot tell the skip path from the create path.
  refute_grep '^pyenv virtualenv ' "${MOCK_CALLS_FILE}"
}

@test "setup_ansible: a failing rehash on the already-provisioned path propagates" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  # The skip path used to end on an untaken `if` and always return 0. It now
  # ends on the guarded rehash, so its rc reaches run_developer_or_ansible's
  # `setup_ansible || return 1`. Pin that deliberately: the create path has
  # always propagated, and the rc test at the create path cannot speak for this
  # one. 7 is distinct from the hook spy's rc so a pass cannot be explained by
  # the wrong failure leaking through.
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible"
  # setup_ansible now requires an executable interpreter, not just the directory.
  _epp_fixture_python
  ln -sfn "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" \
    "${HOME}/.pyenv/versions/ansible"
  export MOCK_PYENV_EXIT=7
  run setup_ansible
  [ "${status}" -eq 7 ]
}

@test "setup_ansible: pyenv rehash still runs and its rc propagates when the hook install fails" {
  export LINUX=1; unset MACOS
  export HAS_DEVTOOLS=1
  # setup_ansible's `pyenv virtualenv` call is now checked, so a blanket
  # MOCK_PYENV_EXIT would abort the function before it reaches pyenv rehash.
  # Shadow `pyenv` so only rehash fails, with a value distinct from the spy's
  # rc (1) so a pass can't be explained by the hook's rc leaking through the
  # warn-and-continue wrapper instead. The interpreter fixture keeps
  # _ensure_pyenv_python from installing anything.
  _epp_fixture_python
  export MOCK_PYENV_EXIT=3
  pyenv() {
    printf "pyenv %s\n" "$*" >> "${MOCK_CALLS_FILE}"
    case "$1" in
      rehash) return "${MOCK_PYENV_EXIT}" ;;
      *) return 0 ;;
    esac
  }
  install_pyenv_rehash_hook() { return 1; }
  run setup_ansible
  [ "${status}" -eq 3 ]
  grep -q "^pyenv rehash$" "${MOCK_CALLS_FILE}"
  # Pins the actual call site's warn text, not just "warn-and-continue
  # happened" -- `|| true` at the call site would satisfy every assertion
  # above (rehash still called, rc still propagates) while silently
  # discarding the diagnostic the operator needs.
  [[ "$output" == *"pyenv rehash hook not installed"* ]]
}

@test "recreate_python_venv: installs the pyenv rehash hook before pyenv rehash" {
  export LINUX=1; unset MACOS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  install_pyenv_rehash_hook() { printf 'hook-install\n' >> "${MOCK_CALLS_FILE}"; }
  run recreate_python_venv ansible
  [ "${status}" -eq 0 ]
  local _hook_line _rehash_line
  _hook_line="$(grep -n '^hook-install$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _rehash_line="$(grep -n '^pyenv rehash$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_hook_line}" ]
  [ -n "${_rehash_line}" ]
  [ "${_hook_line}" -lt "${_rehash_line}" ]
}

@test "recreate_python_venv: pyenv rehash still runs and its rc propagates when the hook install fails" {
  export LINUX=1; unset MACOS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  # Unlike setup_ansible, recreate_python_venv's `pyenv virtualenv ... ||
  # return 1` and `pyenv activate ... || return 1` ARE checked, so the
  # tests/mocks/pyenv blanket MOCK_PYENV_EXIT would abort the function before
  # it ever reaches pyenv rehash -- the assertion under test could never be
  # reached. Shadow `pyenv` with a local function instead: every subcommand
  # but rehash succeeds (matching the real mock's logging format), and only
  # rehash carries MOCK_PYENV_EXIT, distinct from the spy's rc (1) so a pass
  # can't be explained by the hook's rc leaking through instead.
  _epp_fixture_python
  export MOCK_PYENV_EXIT=3
  pyenv() {
    printf "pyenv %s\n" "$*" >> "${MOCK_CALLS_FILE}"
    case "$1" in
      init | virtualenv-init) return 0 ;;
      which) printf '%s\n' "${MOCK_PYENV_WHICH_STDOUT}"; return 0 ;;
      rehash) return "${MOCK_PYENV_EXIT}" ;;
      *) return 0 ;;
    esac
  }
  install_pyenv_rehash_hook() { return 1; }
  run recreate_python_venv ansible
  [ "${status}" -eq 3 ]
  grep -q "^pyenv rehash$" "${MOCK_CALLS_FILE}"
  # Pins the actual call site's warn text, not just "warn-and-continue
  # happened" -- `|| true` at the call site would satisfy every assertion
  # above (rehash still called, rc still propagates) while silently
  # discarding the diagnostic the operator needs.
  [[ "$output" == *"pyenv rehash hook not installed"* ]]
}

@test "developer.sh: install_pyenv_rehash_hook is the line immediately before pyenv rehash, at both call sites" {
  # The two call-order tests above only assert hook-before-rehash somewhere
  # in the function -- moving both installs to the TOP of setup_ansible /
  # recreate_python_venv, outside the HAS_DEVTOOLS / venv-name branches
  # entirely, still satisfies "before" while violating the spec's "directly
  # before". Pin adjacency statically against the source instead of via a
  # mocked run, so the check can't be defeated by relocating the call to any
  # earlier point in the function. Line numbers are derived with grep -n at
  # test time, never hardcoded, since this file is edited by sibling tasks.
  local _src="${BATS_TEST_DIRNAME}/../../lib/developer.sh"
  local _hook_lines=()
  while IFS=: read -r _line _rest; do
    _hook_lines+=("${_line}")
  # Anchored to statement start: an unanchored match counts any COMMENT that
  # names the function as a third call site, which makes the file impossible to
  # document. The assertion below is unchanged in strength -- still exactly two
  # real call sites, still adjacency-checked -- so relocating a call still fails.
  done < <(grep -nE '^[[:space:]]*install_pyenv_rehash_hook' "${_src}")
  if [ "${#_hook_lines[@]}" -ne 2 ]; then
    printf "expected exactly 2 install_pyenv_rehash_hook call sites in %s, found %d\n" \
      "${_src}" "${#_hook_lines[@]}" >&2
    return 1
  fi
  local _hook_line _next_line _next_content
  for _hook_line in "${_hook_lines[@]}"; do
    _next_line=$(( _hook_line + 1 ))
    _next_content="$(sed -n "${_next_line}p" "${_src}")"
    if [[ "${_next_content}" != *"pyenv rehash"* ]]; then
      printf "call site at line %s: line %s is %q, not pyenv rehash\n" \
        "${_hook_line}" "${_next_line}" "${_next_content}" >&2
      return 1
    fi
  done
}

@test "resolve_uv fails with an install remedy when uv is genuinely absent" {
  unset UV_BIN
  # Empty PATH plus an empty candidate list is the only way to reach this
  # branch: on a machine that has uv the real prefixes always resolve.
  # shellcheck disable=SC2034 # read by resolve_uv, which is sourced, not defined here
  UV_FALLBACK_PATHS=("${BATS_TEST_TMPDIR}/nope")
  local _out _rc=0
  _out="$(PATH="${BATS_TEST_TMPDIR}" resolve_uv 2>&1)" || _rc=$?
  [ "${_rc}" -ne 0 ]
  if [[ "${_out}" != *"uv not found — run 'brew install uv' (Homebrew or linuxbrew), or set UV_BIN"* ]]; then
    printf "wrong branch or remedy: %s\n" "${_out}" >&2
    return 1
  fi
  if [[ "${_out}" == *"brew_install"* ]]; then
    printf "remedy names the nonexistent brew_install workflow: %s\n" "${_out}" >&2
    return 1
  fi
  if [[ "${_out}" == *"UV_BIN is set to"* ]]; then
    printf "took the UV_BIN branch instead of the not-found branch\n" >&2
    return 1
  fi
}

@test "resolve_uv falls back to a brew prefix when uv is not on PATH" {
  # This is the branch resolve_uv exists for: a git hook or cron job whose PATH
  # never sourced a profile and so cannot see the brew prefix. Stripping the
  # mocks dir is what makes the fallback reachable — with the mock present the
  # `command -v` branch answers first and this path never runs.
  unset UV_BIN
  local _found _sys
  # Assigned on its own so a missing refusing stub fails the test, not runs it with an empty PATH.
  _sys="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  _found="$(PATH="${_sys}" resolve_uv)" || _found=""
  if [[ -z "${_found}" ]]; then
    printf "resolve_uv found nothing with a bare PATH; the prefix fallback is dead\n" >&2
    return 1
  fi
  [[ "${_found}" == /* ]]
  [[ -x "${_found}" ]]
}

@test "resolve_uv prefers an explicit UV_BIN over PATH" {
  local _fake="${BATS_TEST_TMPDIR}/my-uv"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_fake}"; chmod +x "${_fake}"
  export UV_BIN="${_fake}"
  local _got
  _got="$(resolve_uv)"
  [ "${_got}" = "${_fake}" ]
}

# ── AWSCLI_GPG_FPR pin ───────────────────────────────────────────────────────

@test "AWSCLI_GPG_FPR matches the fingerprint derived from the vendored key" {
  # tests/mocks/gpg emits nothing on stdout; this needs real gpg to derive the
  # fingerprint independently of the constant it is checked against — two
  # separate artifacts that can drift apart (a key swap without a constant
  # bump must go red), not the same derivation asserted against itself.
  local _clean_path
  _clean_path="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')"
  if ! PATH="${_clean_path}" command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _fpr
  _fpr="$(PATH="${_clean_path}" gpg --show-keys --with-colons "${REPO_ROOT}/keys/aws-cli-team.asc" | awk -F: '/^fpr/{print $10; exit}')"
  [[ -n "${_fpr}" ]]
  [[ "${_fpr}" == "${AWSCLI_GPG_FPR}" ]]
}

# ── _aws_verify_zip / _aws_gpg_fail ──────────────────────────────────────────
#
# Every test below runs against REAL gpg, never the tests/mocks stub (which
# emits nothing on stdout and exits 0 unconditionally, so it cannot express
# any accept or reject arm). Each test exports PATH with tests/mocks stripped
# before touching gpg, via _gpg_only_path.

# Echoes PATH with every tests/mocks entry removed.
_gpg_only_path() {
  printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//'
}

# Generates a throwaway signing key in $1 (a fresh gpg homedir; loopback
# pinentry is enabled so --batch can generate/sign without a real prompt),
# signs a fixed payload written to $2, and writes the detached signature to
# $3 plus the exported ASCII-armored public key to $4. $5 is gpg's own
# expire syntax ("1d", "never", ...). $6, if set, is a gpg --faked-system-time
# value at which the key is generated and the payload signed; an expired key is
# made with "1d" at "${_DEV_PAST}". A short real expiry ("seconds=2" plus a
# sleep) raced key generation under parallel load: gpg refuses to sign with a
# key that expired before the sign step, so no signature was written.
# Echoes the new key's fingerprint.
# Caller must already have PATH pointed at real gpg via _gpg_only_path.
_DEV_PAST='20200101T000000!'
_dev_make_signing_key() {
  local _homedir="$1" _payload="$2" _sig="$3" _pubkey="$4" _expire="$5"
  local -a _when=()
  [[ -n "${6:-}" ]] && _when=(--faked-system-time "$6")
  mkdir -p "${_homedir}"
  chmod 700 "${_homedir}"
  printf 'allow-loopback-pinentry\n' > "${_homedir}/gpg-agent.conf"
  printf '%s\n' "${_homedir}" >> "${BATS_TEST_TMPDIR}/_gpg_homedirs"
  gpg --homedir "${_homedir}" --batch --pinentry-mode loopback --passphrase '' \
    "${_when[@]}" --quick-generate-key "Test Signer <t@example.com>" default default "${_expire}" \
    >/dev/null 2>&1
  printf 'awscli test payload\n' > "${_payload}"
  gpg --homedir "${_homedir}" --batch --pinentry-mode loopback --passphrase '' \
    "${_when[@]}" --yes --detach-sign --output "${_sig}" "${_payload}" >/dev/null 2>&1
  gpg --homedir "${_homedir}" --batch --armor --export "Test Signer <t@example.com>" \
    >"${_pubkey}" 2>/dev/null
  gpg --homedir "${_homedir}" --batch --with-colons --list-keys 2>/dev/null \
    | awk -F: '/^fpr/{print $10; exit}'
}

# Revokes the key _dev_make_signing_key generated in $1 (its homedir),
# stripping the colon GnuPG inserts before the armor header on the
# auto-generated revocation certificate "to avoid accidental use".
_dev_revoke_signing_key() {
  local _homedir="$1"
  local _revfile
  _revfile="$(find "${_homedir}/openpgp-revocs.d" -name '*.rev' 2>/dev/null | head -1)"
  [[ -z "${_revfile}" ]] && return 1
  sed 's/^:-----BEGIN/-----BEGIN/' "${_revfile}" > "${_homedir}/revoke.asc"
  gpg --homedir "${_homedir}" --batch --import "${_homedir}/revoke.asc" >/dev/null 2>&1
  gpg --homedir "${_homedir}" --batch --armor --export "Test Signer <t@example.com>" \
    2>/dev/null
}

# Independently reproduces gpg's status-fd output for a (pubkey, sig,
# payload) triple, using a throwaway probe ring separate from the one
# _aws_verify_zip itself creates and destroys. This is how a test asserts on
# status CONTENTS despite the real one being deleted by the function's own
# EXIT trap before it returns -- a fail-closed guard cannot distinguish its
# own non-execution from a correct rejection, so the return code alone does
# not prove the reject arm was reached for its stated reason (tdd.md).
# Echoes gpg's own exit code; writes status lines to $4.
_dev_probe_gpg_status() {
  local _pubkey="$1" _sig="$2" _payload="$3" _outfile="$4"
  local _probe_ring _rc
  _probe_ring="$(mktemp -d)"
  chmod 700 "${_probe_ring}"
  gpg --homedir "${_probe_ring}" --batch --import "${_pubkey}" >/dev/null 2>&1
  gpg --homedir "${_probe_ring}" --batch --status-fd 1 --verify "${_sig}" "${_payload}" \
    >"${_outfile}" 2>/dev/null
  _rc=$?
  gpgconf --homedir "${_probe_ring}" --kill all >/dev/null 2>&1
  rm -rf "${_probe_ring}"
  return "${_rc}"
}

@test "_aws_verify_zip: returns 0 for a valid signature from a live key" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr
  _fpr="$(_dev_make_signing_key "${_homedir}" "${_payload}" "${_sig}" "${_pub}" "1d")"
  [[ -n "${_fpr}" ]]
  local _AWS_KEY_PATH="${_pub}"
  AWSCLI_GPG_FPR="${_fpr}"

  run _aws_verify_zip "${_payload}" "${_sig}"
  [ "$status" -eq 0 ]
}

@test "_aws_verify_zip: rejects an expired key, VALIDSIG and EXPKEYSIG both present" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr
  _fpr="$(_dev_make_signing_key "${_homedir}" "${_payload}" "${_sig}" "${_pub}" "1d" "${_DEV_PAST}")"
  [[ -n "${_fpr}" ]]

  local _probe_status="${BATS_TEST_TMPDIR}/probe_status" _probe_rc
  _dev_probe_gpg_status "${_pub}" "${_sig}" "${_payload}" "${_probe_status}"
  _probe_rc=$?
  [ "${_probe_rc}" -eq 0 ]
  grep -q "VALIDSIG ${_fpr} " "${_probe_status}"
  grep -q "EXPKEYSIG" "${_probe_status}"

  local _AWS_KEY_PATH="${_pub}"
  AWSCLI_GPG_FPR="${_fpr}"
  run _aws_verify_zip "${_payload}" "${_sig}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"expired"* ]]
}

@test "_aws_verify_zip: rejects an expired SIGNATURE from a live key (EXPSIG, distinct from EXPKEYSIG)" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr

  # The KEY stays live (never expires) -- EXPSIG is signature expiry,
  # DETAILS:484: "the signature with the keyid is good, but the SIGNATURE is
  # expired". Reusing _dev_make_signing_key's key-expire argument would produce
  # EXPKEYSIG (the sibling test above), not EXPSIG. The signature's OWN
  # expiry is set separately, via --default-sig-expire on detach-sign, and
  # it is signed at "${_DEV_PAST}" so it is already expired.
  mkdir -p "${_homedir}"
  chmod 700 "${_homedir}"
  printf 'allow-loopback-pinentry\n' > "${_homedir}/gpg-agent.conf"
  printf '%s\n' "${_homedir}" >> "${BATS_TEST_TMPDIR}/_gpg_homedirs"
  gpg --homedir "${_homedir}" --batch --pinentry-mode loopback --passphrase '' \
    --faked-system-time "${_DEV_PAST}" \
    --quick-generate-key "Test Signer <t@example.com>" default default never \
    >/dev/null 2>&1
  printf 'awscli test payload\n' > "${_payload}"
  gpg --homedir "${_homedir}" --batch --pinentry-mode loopback --passphrase '' \
    --faked-system-time "${_DEV_PAST}" --default-sig-expire 1d --yes --detach-sign --output "${_sig}" "${_payload}" \
    >/dev/null 2>&1
  gpg --homedir "${_homedir}" --batch --armor --export "Test Signer <t@example.com>" \
    >"${_pub}" 2>/dev/null
  _fpr="$(gpg --homedir "${_homedir}" --batch --with-colons --list-keys 2>/dev/null \
    | awk -F: '/^fpr/{print $10; exit}')"
  [[ -n "${_fpr}" ]]

  local _probe_status="${BATS_TEST_TMPDIR}/probe_status" _probe_rc
  # Unlike the EXPKEYSIG/REVKEYSIG siblings, this probe genuinely returns
  # non-zero (see below) -- a bare `cmd; rc=$?` aborts the whole test right
  # here under bats' own errexit-sensitive test-body execution, since a
  # failing bare command outside a conditional is treated as the test
  # failing at that line. Capture it through an `if` instead, which is
  # exempt from that trap.
  if _dev_probe_gpg_status "${_pub}" "${_sig}" "${_payload}" "${_probe_status}"; then
    _probe_rc=0
  else
    _probe_rc=$?
  fi
  # Measured on GnuPG 2.5.22, reproduced twice on independent keys: unlike
  # EXPKEYSIG/REVKEYSIG (still a "good signature", gpg exits 0), an expired
  # SIGNATURE is a harder failure -- gpg exits 1 and status-fd carries an
  # explicit `FAILURE gpg-exit ...` line alongside EXPSIG. Assert what gpg
  # actually does for this member of the set, not what the other two do.
  [ "${_probe_rc}" -eq 1 ]
  grep -q "VALIDSIG ${_fpr} " "${_probe_status}"
  grep -q "EXPSIG" "${_probe_status}"
  # Guard against this test silently degrading into a duplicate of the
  # EXPKEYSIG test above.
  refute_grep "EXPKEYSIG" "${_probe_status}"

  local _AWS_KEY_PATH="${_pub}"
  AWSCLI_GPG_FPR="${_fpr}"
  run _aws_verify_zip "${_payload}" "${_sig}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"expired"* ]]
}

@test "_aws_verify_zip: rejects a revoked key, VALIDSIG and REVKEYSIG both present" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr
  _fpr="$(_dev_make_signing_key "${_homedir}" "${_payload}" "${_sig}" "${_pub}" "1d")"
  [[ -n "${_fpr}" ]]
  _dev_revoke_signing_key "${_homedir}" > "${_pub}"

  local _probe_status="${BATS_TEST_TMPDIR}/probe_status" _probe_rc
  _dev_probe_gpg_status "${_pub}" "${_sig}" "${_payload}" "${_probe_status}"
  _probe_rc=$?
  [ "${_probe_rc}" -eq 0 ]
  grep -q "VALIDSIG ${_fpr} " "${_probe_status}"
  grep -q "REVKEYSIG" "${_probe_status}"

  local _AWS_KEY_PATH="${_pub}"
  AWSCLI_GPG_FPR="${_fpr}"
  run _aws_verify_zip "${_payload}" "${_sig}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"REVOKED"* ]]
}

@test "_aws_verify_zip: revoked and expired keys produce different messages" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi

  local _fpr_exp
  _fpr_exp="$(_dev_make_signing_key "${BATS_TEST_TMPDIR}/exp" "${BATS_TEST_TMPDIR}/exp.txt" \
    "${BATS_TEST_TMPDIR}/exp.sig" "${BATS_TEST_TMPDIR}/exp.pub" "1d" "${_DEV_PAST}")"
  local _AWS_KEY_PATH="${BATS_TEST_TMPDIR}/exp.pub"
  AWSCLI_GPG_FPR="${_fpr_exp}"
  run _aws_verify_zip "${BATS_TEST_TMPDIR}/exp.txt" "${BATS_TEST_TMPDIR}/exp.sig"
  local _exp_status="$status" _exp_output="$output"
  [ "${_exp_status}" -ne 0 ]

  local _fpr_rev
  _fpr_rev="$(_dev_make_signing_key "${BATS_TEST_TMPDIR}/rev" "${BATS_TEST_TMPDIR}/rev.txt" \
    "${BATS_TEST_TMPDIR}/rev.sig" "${BATS_TEST_TMPDIR}/rev.pub" "1d")"
  _dev_revoke_signing_key "${BATS_TEST_TMPDIR}/rev" > "${BATS_TEST_TMPDIR}/rev.pub"
  _AWS_KEY_PATH="${BATS_TEST_TMPDIR}/rev.pub"
  AWSCLI_GPG_FPR="${_fpr_rev}"
  run _aws_verify_zip "${BATS_TEST_TMPDIR}/rev.txt" "${BATS_TEST_TMPDIR}/rev.sig"
  local _rev_status="$status" _rev_output="$output"
  [ "${_rev_status}" -ne 0 ]

  [ "${_exp_output}" != "${_rev_output}" ]
  [[ "${_exp_output}" == *"expired"* ]]
  [[ "${_rev_output}" == *"REVOKED"* ]]
}

@test "_aws_verify_zip: rejects a valid signature from a different key (fingerprint mismatch)" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr
  _fpr="$(_dev_make_signing_key "${_homedir}" "${_payload}" "${_sig}" "${_pub}" "1d")"
  [[ -n "${_fpr}" ]]
  local _AWS_KEY_PATH="${_pub}"
  # AWSCLI_GPG_FPR is deliberately left at the real production constant --
  # it is a fixed value unrelated to any throwaway key, so a freshly
  # generated key's fingerprint is guaranteed to differ from it, giving a
  # genuine VALIDSIG-present-but-wrong-fingerprint case with no second key.
  [[ "${_fpr}" != "${AWSCLI_GPG_FPR}" ]]

  run _aws_verify_zip "${_payload}" "${_sig}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not verify"* ]]
}

@test "_aws_verify_zip: rejects a corrupt signature, and gpg's stderr reaches the caller" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr
  _fpr="$(_dev_make_signing_key "${_homedir}" "${_payload}" "${_sig}" "${_pub}" "1d")"
  [[ -n "${_fpr}" ]]
  local _AWS_KEY_PATH="${_pub}"
  AWSCLI_GPG_FPR="${_fpr}"
  printf 'not a signature\n' > "${_sig}"

  run _aws_verify_zip "${_payload}" "${_sig}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no valid OpenPGP data"* ]]
}

@test "_aws_verify_zip: fails when the verifier is not found, naming gpg" {
  local _AWS_GPG_BIN="/nonexistent/gpg"
  run _aws_verify_zip "${BATS_TEST_TMPDIR}/whatever.zip" "${BATS_TEST_TMPDIR}/whatever.zip.sig"
  [ "$status" -ne 0 ]
  [[ "$output" == *"gpg"* ]]
}

@test "_aws_verify_zip: verifies a real AWS awscli zip against the vendored key" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _sig="${BATS_TEST_TMPDIR}/real.zip.sig"
  if ! curl -fsS --max-time 5 -o "${_sig}" \
      "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip.sig"; then
    skip "network unreachable: awscli.amazonaws.com"
  fi
  local _zip="${BATS_TEST_TMPDIR}/real.zip"
  if ! curl -fsS --max-time 60 -o "${_zip}" \
      "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip"; then
    skip "could not fetch the real awscli zip within the time budget"
  fi

  run _aws_verify_zip "${_zip}" "${_sig}"
  [ "$status" -eq 0 ]
}

@test "_aws_verify_zip: the operator's real keyring survives a verification (regression for trap RETURN)" {
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  local _real_gpgconf
  _real_gpgconf="$(command -v gpgconf)"
  local _spy="${BATS_TEST_TMPDIR}/spy"
  mkdir -p "${_spy}"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" "$*" >> "%s/gpgconf_calls"\n' "${BATS_TEST_TMPDIR}"
    printf 'exec "%s" "$@"\n' "${_real_gpgconf}"
  } > "${_spy}/gpgconf"
  chmod +x "${_spy}/gpgconf"
  PATH="${_spy}:${PATH}"

  local _homedir="${BATS_TEST_TMPDIR}/signer" _payload="${BATS_TEST_TMPDIR}/p.txt"
  local _sig="${BATS_TEST_TMPDIR}/p.sig" _pub="${BATS_TEST_TMPDIR}/pub.asc" _fpr
  _fpr="$(_dev_make_signing_key "${_homedir}" "${_payload}" "${_sig}" "${_pub}" "1d")"
  [[ -n "${_fpr}" ]]
  local _AWS_KEY_PATH="${_pub}"
  AWSCLI_GPG_FPR="${_fpr}"

  # Called directly, NOT via `run` (which forks the whole call into a
  # command-substitution subshell, so a leaked trap would die with that
  # subshell and never get to misfire). A caller and an outer caller each
  # return afterward in THIS shell -- the exact shape that made the retired
  # `trap ... RETURN` implementation fire again with `_ring` empty, resolving
  # `gpgconf --homedir ""` to the operator's real ~/.gnupg.
  _dev_regr_caller() { _aws_verify_zip "${_payload}" "${_sig}"; }
  _dev_regr_outer() { _dev_regr_caller; return 0; }

  _dev_regr_outer
  local _outer_status=$?

  [ "${_outer_status}" -eq 0 ]
  [ -f "${BATS_TEST_TMPDIR}/gpgconf_calls" ]
  [ "$(wc -l < "${BATS_TEST_TMPDIR}/gpgconf_calls")" -eq 1 ]
  grep -qE -- '--homedir /' "${BATS_TEST_TMPDIR}/gpgconf_calls"
}

# ── _aws_verify_pkg ───────────────────────────────────────────────────────────
#
# The team-ID-mismatch and good-signature cases drive tests/mocks/pkgutil via
# its stdout knob (MOCK_PKGUTIL_STDOUT) -- pkgutil's own exit code is
# insufficient (measured: rc=0 for ANY Apple-notarized package, not just
# AWS's), so the helper asserts the team ID string and these two cases are
# what prove it does. The unsigned-pkg case runs against REAL pkgutil via a
# real pkgbuild fixture, since a stub cannot express "Status: no signature"
# without encoding this test's own premise -- macOS-only, since pkgbuild and
# pkgutil do not exist on the ubuntu-latest runners both bats CI jobs use.

@test "_aws_verify_pkg: rejects a notarized package signed under a different team ID" {
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: Microsoft Corporation (UBF8T346G9)"
  run _aws_verify_pkg "${BATS_TEST_TMPDIR}/whatever.pkg"
  [ "$status" -ne 0 ]
}

@test "_aws_verify_pkg: returns 0 for a package signed under the AWS team ID" {
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run _aws_verify_pkg "${BATS_TEST_TMPDIR}/whatever.pkg"
  [ "$status" -eq 0 ]
}

@test "_aws_verify_pkg: fails when the verifier is not found, naming pkgutil" {
  local _AWS_PKGUTIL_BIN="/nonexistent/pkgutil"
  run _aws_verify_pkg "${BATS_TEST_TMPDIR}/whatever.pkg"
  [ "$status" -ne 0 ]
  [[ "$output" == *"pkgutil"* ]]
}

@test "_aws_verify_pkg: rejects a real unsigned package (pkgbuild fixture, real pkgutil)" {
  if [[ "$(uname)" != "Darwin" ]]; then
    skip "macOS-only: pkgbuild/pkgutil do not exist on ubuntu-latest, where both bats CI jobs run"
  fi
  export PATH
  PATH="$(_gpg_only_path)"
  if ! command -v pkgbuild >/dev/null 2>&1 || ! command -v pkgutil >/dev/null 2>&1; then
    skip "pkgbuild/pkgutil not on PATH outside tests/mocks"
  fi

  local _root="${BATS_TEST_TMPDIR}/pkgroot"
  mkdir -p "${_root}"
  printf 'marker\n' > "${_root}/marker.txt"
  local _pkg="${BATS_TEST_TMPDIR}/unsigned.pkg"
  pkgbuild --root "${_root}" --identifier com.example.unsigned --version 1.0 "${_pkg}" >/dev/null 2>&1

  run _aws_verify_pkg "${_pkg}"
  [ "$status" -ne 0 ]
}

# ── vendored-key path resolution under a changed cwd ─────────────────────────
#
# Every test above reaches lib/developer.sh through load_setup_env, which
# sources setup_env.sh by an ABSOLUTE path ("${REPO_ROOT}/setup_env.sh"), so
# BASH_SOURCE[0] inside developer.sh is absolute and the key path resolves
# from any cwd. Production is the opposite actor: setup_env.sh:48 sources
# "$(dirname "${BASH_SOURCE[0]}")/lib/developer.sh", which is RELATIVE when
# the entry point is invoked as ./setup_env.sh -- and update_aws_cli cd's to
# ${HOME}/software_downloads/awscli before calling the verifier. No test using
# load_setup_env can fail for this class (behavior.md's actor boundary;
# tdd.md E3). The two tests below therefore reproduce the production actor:
# source relatively from the repo root, then cd away.

@test "_aws_verify_zip: resolves the vendored key after a cd, when sourced relatively" {
  local _clean_path
  _clean_path="$(_gpg_only_path)"
  if ! PATH="${_clean_path}" command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  printf 'not a zip\n'       > "${BATS_TEST_TMPDIR}/awscliv2.zip"
  printf 'not a signature\n' > "${BATS_TEST_TMPDIR}/awscliv2.zip.sig"

  # Asserts on the POST-import failure, not on the absence of the import
  # failure: an absence is equally satisfied by the function never running
  # (behavior.md E5). Reaching "signature did not verify" proves the import
  # succeeded, which is only possible if the key path resolved.
  run env -u _AWS_KEY_PATH PATH="${_clean_path}" \
    HOME="${BATS_TEST_TMPDIR}" bash -c '
      cd "$1" || exit 1
      source ./lib/constants.sh
      source ./lib/helpers.sh
      source ./lib/developer.sh
      cd "$2" || exit 1
      _aws_verify_zip awscliv2.zip awscliv2.zip.sig
    ' _ "${REPO_ROOT}" "${BATS_TEST_TMPDIR}"

  [ "${status}" -eq 1 ]
  [[ "${output}" == *"signature did not verify against the vendored key"* ]]
  refute_grep "could not import the vendored key" <(printf '%s\n' "${output}")
}

@test "_doctor_check_aws_key_expiry: resolves the vendored key after a cd, when sourced relatively" {
  local _clean_path
  _clean_path="$(_gpg_only_path)"
  if ! PATH="${_clean_path}" command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi

  # HOME is redirected for the same reason as the test above: `gpg --show-keys`
  # creates ${HOME}/.gnupg with pubring.kbx and trustdb.gpg -- measured, not
  # assumed -- so an unsandboxed run writes into the operator's home on every
  # invocation (tdd.md E2).
  run env -u _AWS_KEY_PATH PATH="${_clean_path}" HOME="${BATS_TEST_TMPDIR}" bash -c '
      cd "$1" || exit 1
      source ./lib/constants.sh
      source ./lib/helpers.sh
      HAS_AWS=1
      cd "$2" || exit 1
      _doctor_check_aws_key_expiry
    ' _ "${REPO_ROOT}" "${BATS_TEST_TMPDIR}"

  # "AWS CLI signing key" alone does NOT discriminate: helpers.sh prints it as an
  # unconditional header at function entry, so it is satisfied by the function
  # merely running. "expires in" is emitted only after the key has been read AND
  # its expiry parsed -- by either the near-expiry warn or the doctor_pass arm,
  # so the assertion does not depend on which one this key takes.
  [[ "${output}" == *"AWS CLI signing key"* ]]
  [[ "${output}" == *"expires in"* ]]
  refute_grep "vendored key not found" <(printf '%s\n' "${output}")
}

@test "install_ruby: version probe does not depend on interactive PATH" {
  # rbenv shims reach PATH only through the zsh rc files, so a provision run
  # hits `ruby: command not found` at developer.sh:397 and the success check is
  # dead. Measured on claude 2026-09-12.
  export LINUX=1
  unset MACOS
  export RUBY_VER="4.0.5"
  # Pre-create the version dir so the rbenv install branch is skipped entirely
  # and the test exercises only the probe.
  mkdir -p "${HOME}/.rbenv/versions/${RUBY_VER}"
  local _bin="${BATS_TEST_TMPDIR}/rbenvbin"
  mkdir -p "${_bin}"
  printf '#!/usr/bin/env bash\nprintf "ruby 4.0.5 (2026-01-01) [x86_64-linux]\\n"\n' > "${_bin}/ruby"
  chmod +x "${_bin}/ruby"
  # PATH deliberately carries NO ruby -- that is the provision condition.
  local _sys
  _sys="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  run env PATH="${_sys}" HOME="${HOME}" _RUBY_BIN="${_bin}/ruby" bash -c "
    source '${REPO_ROOT}/lib/constants.sh' 2>/dev/null
    source '${REPO_ROOT}/lib/developer.sh'
    LINUX=1 RUBY_VER='4.0.5' install_ruby"
  [[ "$output" == *"ruby 4.0.5 is installed"* ]]
}

@test "clone_personal_repos does not clone the deleted terraspace_env repo" {
  # brujack/terraspace_env returns a hard 404 -- gh authenticated as brujack
  # with repo scope can list private repos, so it is gone rather than merely
  # invisible. Every provision on every machine attempted the clone and printed
  # "ERROR: Repository not found. / fatal: Could not read from remote
  # repository." with nothing propagating. Measured on claude 2026-09-12, where
  # it was the sole `fatal:` in a 61k-line log. The other 7 clone targets in
  # this function were checked the same way and all exist, so this is the whole
  # fix rather than the first of several.
  #
  # Asserted against the source rather than by running the function: "the repo
  # exists on GitHub" is not an offline property, and a network-dependent test
  # would be worse than none. What this guards is re-adding the dead target.
  ! command grep -q 'terraspace_env' "${REPO_ROOT}/lib/developer.sh"
}

# --- _ensure_pyenv_python -------------------------------------------------
# The pyenv mock creates ${HOME}/.pyenv/versions/<ver>/bin/python only when
# HOME matches */bats-run-*; failure is injected through a file under HOME
# because an env var does not survive the Linux branch's `env -i`.

_epp_setup() {
  export PYTHON_VER="3.99.1"
  unset PYENV_ROOT _OVERRIDE_PYENV_ROOT MOCK_PYENV_EXIT MOCK_PYENV_COMMANDS
  mkdir -p "${HOME}/.pyenv/versions"
}

_epp_fixture_python() {
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/bin"
  printf '#!/bin/sh\nexit 0\n' > "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
  chmod +x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
}

@test "_ensure_pyenv_python: executable interpreter already present, nothing installed" {
  _epp_setup
  unset LINUX
  export MACOS=1
  _epp_fixture_python
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  ! command grep -q "pyenv install" "${MOCK_CALLS_FILE}"
}

@test "_ensure_pyenv_python: macOS, missing interpreter, install succeeds" {
  _epp_setup
  unset LINUX
  export MACOS=1
  [ ! -e "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  command grep -q "pyenv install -s ${PYTHON_VER}" "${MOCK_CALLS_FILE}"
}

@test "_ensure_pyenv_python: macOS, install fails, names the interpreter path and offers no remove hint" {
  _epp_setup
  unset LINUX
  export MACOS=1
  printf '1' > "${HOME}/.mock-pyenv-install-exit"
  run _ensure_pyenv_python
  [ "$status" -eq 1 ]
  [[ "$output" == *"${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python is not executable"* ]]
  [[ "$output" != *"remove "* ]]
}

@test "_ensure_pyenv_python: macOS, bin/ exists with no python, install skipped, names path and remove hint" {
  _epp_setup
  unset LINUX
  export MACOS=1
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/bin"
  run _ensure_pyenv_python
  [ "$status" -eq 1 ]
  [[ "$output" == *"${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python is not executable"* ]]
  [[ "$output" == *"remove ${HOME}/.pyenv/versions/${PYTHON_VER}; pyenv install -s skips a version whose bin/ directory exists"* ]]
}

@test "_ensure_pyenv_python: macOS, bare version directory without bin/ is installed into" {
  _epp_setup
  unset LINUX
  export MACOS=1
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}"
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  [[ "$output" != *"remove "* ]]
}

@test "_ensure_pyenv_python: Linux symlinks the absolute pyenv path when command -v prints a bare word" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1
  pyenv() { command pyenv "$@"; }
  [ "$(command -v pyenv)" = "pyenv" ]
  [ ! -e "${HOME}/.pyenv/bin/pyenv" ]
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  [ -L "${HOME}/.pyenv/bin/pyenv" ]
  [ "$(readlink "${HOME}/.pyenv/bin/pyenv")" = "${REPO_ROOT}/tests/mocks/pyenv" ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  unset -f pyenv
}

@test "_ensure_pyenv_python: Linux with the update plugin runs pyenv update and installs" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1
  export MOCK_PYENV_COMMANDS=update
  mkdir -p "${HOME}/.pyenv/bin"
  cp "${REPO_ROOT}/tests/mocks/pyenv" "${HOME}/.pyenv/bin/pyenv"
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  command grep -qx "pyenv update" "${MOCK_CALLS_FILE}"
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  # A pre-existing regular-file pyenv must be left alone, not replaced by a link.
  [ ! -L "${HOME}/.pyenv/bin/pyenv" ]
}

@test "_ensure_pyenv_python: Linux without the update plugin skips pyenv update and still installs" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1
  mkdir -p "${HOME}/.pyenv/bin"
  cp "${REPO_ROOT}/tests/mocks/pyenv" "${HOME}/.pyenv/bin/pyenv"
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  command grep -qx "pyenv commands" "${MOCK_CALLS_FILE}"
  [ "$(command grep -cx "pyenv update" "${MOCK_CALLS_FILE}")" -eq 0 ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
}

@test "_ensure_pyenv_python: Linux install failure returns 1 with the not-executable error" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1
  mkdir -p "${HOME}/.pyenv/bin"
  cp "${REPO_ROOT}/tests/mocks/pyenv" "${HOME}/.pyenv/bin/pyenv"
  printf '1' > "${HOME}/.mock-pyenv-install-exit"
  run _ensure_pyenv_python
  [ "$status" -eq 1 ]
  [[ "$output" == *"${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python is not executable"* ]]
  [ ! -e "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
}

@test "_ensure_pyenv_python: neither LINUX nor MACOS set returns 1 naming the cause" {
  _epp_setup
  unset LINUX MACOS
  run _ensure_pyenv_python
  [ "$status" -eq 1 ]
  [[ "$output" == *"neither LINUX nor MACOS"* ]]
  ! command grep -q "pyenv install" "${MOCK_CALLS_FILE}"
}

# --- interpreter guard ahead of every virtualenv-delete --------------------
# A failed or skipped install must stop the run BEFORE `pyenv virtualenv-delete`
# removes a working venv. The failure file is read by the pyenv mock even under
# the Linux branch's `env -i`.

_guard_old_venv() {
  # versions/ansible -> an old version's env, i.e. not where the code points it.
  mkdir -p "${HOME}/.pyenv/versions/3.0.0/envs/ansible"
  ln -sfn "${HOME}/.pyenv/versions/3.0.0/envs/ansible" "${HOME}/.pyenv/versions/ansible"
}

@test "setup_ansible: Linux, interpreter install fails, rc 1 and the existing venv is not deleted" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1 HAS_DEVTOOLS=1
  _guard_old_venv
  printf '1' > "${HOME}/.mock-pyenv-install-exit"
  run setup_ansible
  [ "$status" -eq 1 ]
  # Guards the fixture only: the mock never removes the symlink. The
  # no-virtualenv-delete check below is what discriminates.
  [ "$(readlink "${HOME}/.pyenv/versions/ansible")" = "${HOME}/.pyenv/versions/3.0.0/envs/ansible" ]
  [[ "$output" == *"bin/python is not executable"* ]]
  # Positive control: the install ran. Under env -i the pyenv mock logs to
  # ${HOME}/.mock_calls, not MOCK_CALLS_FILE.
  command grep -q "pyenv install" "${HOME}/.mock_calls"
  ! command grep -q "virtualenv-delete" "${MOCK_CALLS_FILE}"
}

@test "setup_ansible: macOS, interpreter install fails, rc 1 and the existing venv is not deleted" {
  _epp_setup
  unset LINUX UBUNTU
  export MACOS=1 HAS_DEVTOOLS=1
  _guard_old_venv
  printf '1' > "${HOME}/.mock-pyenv-install-exit"
  run setup_ansible
  [ "$status" -eq 1 ]
  [[ "$output" == *"bin/python is not executable"* ]]
  # Guards the fixture only: the mock never removes the symlink. The
  # no-virtualenv-delete check below is what discriminates.
  [ "$(readlink "${HOME}/.pyenv/versions/ansible")" = "${HOME}/.pyenv/versions/3.0.0/envs/ansible" ]
  command grep -q "pyenv install" "${MOCK_CALLS_FILE}"
  ! command grep -q "virtualenv-delete" "${MOCK_CALLS_FILE}"
}

@test "recreate_python_venv: macOS, interpreter install fails, rc 1 and the existing venv is not deleted" {
  _epp_setup
  unset LINUX UBUNTU
  export MACOS=1
  _guard_old_venv
  printf '1' > "${HOME}/.mock-pyenv-install-exit"
  run recreate_python_venv ansible
  [ "$status" -eq 1 ]
  [[ "$output" == *"bin/python is not executable"* ]]
  # Guards the fixture only: the mock never removes the symlink. The
  # no-virtualenv-delete check below is what discriminates.
  [ "$(readlink "${HOME}/.pyenv/versions/ansible")" = "${HOME}/.pyenv/versions/3.0.0/envs/ansible" ]
  command grep -q "pyenv install" "${MOCK_CALLS_FILE}"
  ! command grep -q "virtualenv-delete" "${MOCK_CALLS_FILE}"
}

@test "recreate_python_venv: macOS, missing interpreter is installed before the venv is deleted" {
  _epp_setup
  unset LINUX UBUNTU
  export MACOS=1
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  run recreate_python_venv ansible
  [ "$status" -eq 0 ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  local _install_line _delete_line
  _install_line="$(command grep -n '^pyenv install' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _delete_line="$(command grep -n '^pyenv virtualenv-delete' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_install_line}" ]
  [ -n "${_delete_line}" ]
  [ "${_install_line}" -lt "${_delete_line}" ]
}

@test "setup_ansible: Linux, missing interpreter is installed and the venv is built on it" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1 HAS_DEVTOOLS=1
  run setup_ansible
  [ "$status" -eq 0 ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
  command grep -qx "pyenv virtualenv ${PYTHON_VER} ansible" "${MOCK_CALLS_FILE}"
}

@test "setup_ansible: a failing pyenv virtualenv returns 1" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1 HAS_DEVTOOLS=1
  _epp_fixture_python
  # Fail only `virtualenv`; every other subcommand succeeds, so the rc can only
  # come from the checked virtualenv call.
  pyenv() {
    printf "pyenv %s\n" "$*" >> "${MOCK_CALLS_FILE}"
    case "$1" in
      virtualenv) return 4 ;;
      *) return 0 ;;
    esac
  }
  run setup_ansible
  [ "$status" -eq 1 ]
  command grep -qx "pyenv virtualenv ${PYTHON_VER} ansible" "${MOCK_CALLS_FILE}"
  ! command grep -q "pyenv activate" "${MOCK_CALLS_FILE}"
}

@test "_ensure_pyenv_python: macOS, bin/python exists but is not executable, is neither trusted nor repaired" {
  _epp_setup
  unset LINUX
  export MACOS=1
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/bin"
  : > "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
  chmod 0644 "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
  run _ensure_pyenv_python
  [ "$status" -eq 1 ]
  [[ "$output" == *"${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python is not executable"* ]]
  [[ "$output" == *"remove ${HOME}/.pyenv/versions/${PYTHON_VER}; pyenv install -s skips"* ]]
  # The install was attempted: the early -x check did not short-circuit on a mere existing file.
  command grep -q "pyenv install -s ${PYTHON_VER}" "${MOCK_CALLS_FILE}"
}

@test "_ensure_pyenv_python: Linux, no pyenv anywhere, creates no link and fails with the not-executable error" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1
  local _shim="${BATS_TEST_TMPDIR}/nopyenv-shim" _t
  mkdir -p "${_shim}"
  for _t in mkdir ln rm env bash grep; do
    # Real system binaries, not command -v: tests/mocks is on PATH and its ln/mkdir swallow errors.
    if [[ -x "/usr/bin/${_t}" ]]; then ln -s "/usr/bin/${_t}" "${_shim}/${_t}"; else ln -s "/bin/${_t}" "${_shim}/${_t}"; fi
  done
  local _saved_path="${PATH}"
  PATH="${_shim}"
  # Drop bash's command hash so ln/mkdir resolve through the shim, not the tests/mocks copies.
  hash -r
  [ -z "$(type -P pyenv)" ]
  run _ensure_pyenv_python
  PATH="${_saved_path}"
  hash -r
  [ "$status" -eq 1 ]
  [[ "$output" == *"${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python is not executable"* ]]
  [ ! -e "${HOME}/.pyenv/bin/pyenv" ]
  [ ! -L "${HOME}/.pyenv/bin/pyenv" ]
  # Without the empty-path guard, ln is attempted with an empty target and complains.
  [[ "$output" != *"failed to create symbolic link"* ]]
}

@test "_ensure_pyenv_python: Linux, an update-prefixed command is not the update plugin" {
  _epp_setup
  unset MACOS UBUNTU
  export LINUX=1
  export MOCK_PYENV_COMMANDS=update-foo
  mkdir -p "${HOME}/.pyenv/bin"
  cp "${REPO_ROOT}/tests/mocks/pyenv" "${HOME}/.pyenv/bin/pyenv"
  run _ensure_pyenv_python
  [ "$status" -eq 0 ]
  [ "$(command grep -cx "pyenv update" "${MOCK_CALLS_FILE}")" -eq 0 ]
  [ -x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python" ]
}

# _resolve_npm: every case sets _NPM_FALLBACK_PATHS and _NPM_INTEL_BREW_PATH to
# fixtures so the real linuxbrew or /usr/local npm on the host is never reached.
_npm_fixture() {
  mkdir -p "${BATS_TEST_TMPDIR}/npmfx/$1"
  printf '#!/bin/sh\nexit 0\n' > "${BATS_TEST_TMPDIR}/npmfx/$1/npm"
  chmod +x "${BATS_TEST_TMPDIR}/npmfx/$1/npm"
  printf '%s\n' "${BATS_TEST_TMPDIR}/npmfx/$1/npm"
}

@test "_resolve_npm: _NPM_BIN wins over every candidate" {
  local _o _c
  _o="$(_npm_fixture override)"; _c="$(_npm_fixture cand)"
  _NPM_BIN="${_o}" _NPM_FALLBACK_PATHS="${_c}" run _resolve_npm
  [ "$status" -eq 0 ]
  [ "$output" = "${_o}" ]
}

@test "_resolve_npm: a non-executable _NPM_BIN is an error, not a fall-through" {
  local _c; _c="$(_npm_fixture cand)"
  _NPM_BIN="${BATS_TEST_TMPDIR}/missing" _NPM_FALLBACK_PATHS="${_c}" run _resolve_npm
  [ "$status" -eq 1 ]
  [[ "$output" == *"not executable"* ]]
}

@test "_resolve_npm: finds the first executable candidate" {
  local _a _b
  _a="$(_npm_fixture a)"; _b="$(_npm_fixture b)"
  unset _NPM_BIN
  _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/none ${_a} ${_b}" run _resolve_npm
  [ "$status" -eq 0 ]
  [ "$output" = "${_a}" ]
}

@test "_resolve_npm: never picks /usr/bin/npm, even listed first or on PATH" {
  unset _NPM_BIN
  local _c; _c="$(_npm_fixture cand)"
  local _sys
  _sys="$(refusing_sudo_path "/usr/bin:${PATH}")" || return 1
  PATH="${_sys}" _NPM_FALLBACK_PATHS="/usr/bin/npm ${_c}" run _resolve_npm
  [ "$status" -eq 0 ]
  [ "$output" = "${_c}" ]
  _NPM_FALLBACK_PATHS="/usr/bin/npm" run _resolve_npm
  [ "$status" -eq 1 ]
}

@test "_resolve_npm: never falls back to a PATH lookup" {
  unset _NPM_BIN
  local _p; _p="$(_npm_fixture onpath)"
  PATH="${_p%/npm}:${PATH}" _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/none" run _resolve_npm
  [ "$status" -eq 1 ]
}

@test "_resolve_npm: Linux skips the /usr/local/bin candidate" {
  unset _NPM_BIN
  local _i; _i="$(_npm_fixture intel)"
  _OVERRIDE_PLATFORM=Linux _NPM_INTEL_BREW_PATH="${_i}" _NPM_FALLBACK_PATHS="${_i}" run _resolve_npm
  [ "$status" -eq 1 ]
}

@test "_resolve_npm: macOS accepts the /usr/local/bin candidate" {
  unset _NPM_BIN
  local _i; _i="$(_npm_fixture intel)"
  _OVERRIDE_PLATFORM=Darwin _NPM_INTEL_BREW_PATH="${_i}" _NPM_FALLBACK_PATHS="${_i}" run _resolve_npm
  [ "$status" -eq 0 ]
  [ "$output" = "${_i}" ]
}

@test "_resolve_npm: nothing found returns 1 naming the remedy" {
  unset _NPM_BIN
  _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/none" run _resolve_npm
  [ "$status" -eq 1 ]
  [[ "$output" == *"brew install node"* ]]
  [[ "$output" == *"_NPM_BIN"* ]]
}

@test "_npm_jscpd_starts: 1 when npm names no prefix or it holds no jscpd" {
  local _npm="${BATS_TEST_TMPDIR}/fxnpm"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_npm}"
  chmod +x "${_npm}"
  run _npm_jscpd_starts "${_npm}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"npm prefix -g"* ]]
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "${BATS_TEST_TMPDIR}/empty" > "${_npm}"
  run _npm_jscpd_starts "${_npm}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"${BATS_TEST_TMPDIR}/empty/bin/jscpd"* ]]
}

@test "_npm_default_candidates: empty under bats, the Homebrew list outside it" {
  # Pure: prints paths, never runs npm, so it needs no npm on the host.
  run _npm_default_candidates /x/intel-npm
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run env -u BATS_TEST_TMPDIR bash -c 'source "$1"; _npm_default_candidates /x/intel-npm' _ "${REPO_ROOT}/lib/helpers.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "/home/linuxbrew/.linuxbrew/bin/npm /opt/homebrew/bin/npm /x/intel-npm" ]
}

@test "_resolve_npm: under bats with no candidates named, the real Homebrew npm is unreachable" {
  unset _NPM_BIN _NPM_FALLBACK_PATHS _NPM_INTEL_BREW_PATH
  [ -n "${BATS_TEST_TMPDIR}" ]
  run _resolve_npm
  [ "$status" -eq 1 ]
  [[ "$output" == *"Homebrew npm not found"* ]]
}

@test "_resolve_npm: an existing but non-executable _NPM_BIN is a hard error" {
  local _c; _c="$(_npm_fixture cand)"
  printf '#!/bin/sh\n' > "${BATS_TEST_TMPDIR}/noexec"
  chmod -x "${BATS_TEST_TMPDIR}/noexec"
  [ -e "${BATS_TEST_TMPDIR}/noexec" ]
  _NPM_BIN="${BATS_TEST_TMPDIR}/noexec" _NPM_FALLBACK_PATHS="${_c}" run _resolve_npm
  [ "$status" -eq 1 ]
  [[ "$output" == *"not executable"* ]]
}

@test "_resolve_npm: an existing but non-executable candidate is skipped" {
  unset _NPM_BIN
  local _c; _c="$(_npm_fixture cand)"
  printf '#!/bin/sh\n' > "${BATS_TEST_TMPDIR}/noexec"
  chmod -x "${BATS_TEST_TMPDIR}/noexec"
  _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/noexec ${_c}" run _resolve_npm
  [ "$status" -eq 0 ]
  [ "$output" = "${_c}" ]
}

@test "checkov installs only from Brewfile.devtools" {
  local _root="${BATS_TEST_DIRNAME}/../.."
  grep -qx 'brew "ggshield"' "${_root}/Brewfile.devtools"   # positive control
  grep -qx 'brew "checkov"' "${_root}/Brewfile.devtools"
  # any quoting or a tap-qualified name (brew 'checkov', brew "<tap>/checkov") counts
  run grep -qE "[\"'/]checkov[\"']" "${_root}/Brewfile"
  [ "$status" -eq 1 ]
  run grep -qE "[\"'/]checkov[\"']" "${_root}/Brewfile.gui"
  [ "$status" -eq 1 ]
}

# ── Rex is not a Homebrew install ────────────────────────────────────────────

@test "Brewfiles: no line names rex as a whole word (the macOS Rex is installed by _install_macos_rex)" {
  cd "${REPO_ROOT}"
  # positive control: the same search finds a word the Brewfile does hold
  run command grep -Eiw 'brew' Brewfile
  [ "$status" -eq 0 ]
  run command grep -Eiw 'rex' Brewfile Brewfile.gui Brewfile.devtools
  [ "$status" -eq 1 ]
}

# ── tflint is not a Homebrew install ─────────────────────────────────────────

@test "Brewfiles: no entry names tflint as a whole word (homebrew-core removed the formula; _install_macos_tflint installs it)" {
  cd "${REPO_ROOT}"
  # positive control: the same comment-stripped search finds an entry that IS present
  run bash -c "sed 's/#.*//' Brewfile | command grep -Eiw 'brew'"
  [ "$status" -eq 0 ]
  run bash -c "sed 's/#.*//' Brewfile Brewfile.gui Brewfile.devtools | command grep -Eiw 'tflint'"
  [ "$status" -eq 1 ]
}
