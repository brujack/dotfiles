#!/usr/bin/env bats
# Tests for _elan_pinned_asset and install_elan_pinned (lib/helpers.sh).
# curl is a per-test shim that logs its argv and copies a fixture .tar.gz whose
# only member is a stub elan-init; sha256sum and tar stay real. HOME and
# _RELEASE_TMP_ROOT live under BATS_TEST_TMPDIR so nothing touches the real home.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  export HOME="${BATS_TEST_TMPDIR}"
  _ARGV_FILE="${BATS_TEST_TMPDIR}/elan-init.argv"
  _STDIN_FILE="${BATS_TEST_TMPDIR}/elan-init.stdin"
  _MODE_FILE="${BATS_TEST_TMPDIR}/elan-init.mode"
  _ELAN_BIN="${HOME}/.elan/bin/elan"
}

teardown() {
  assert_no_real_root_paths || return 1
}

# _install_fixture_setup: builds the archive (one elan-init stub reporting and
# installing ELAN_VER, so export a different ELAN_VER first to test the follow), sets
# _ELAN_PINNED_SHA256 and puts the logging curl shim on PATH. Sets _CURL_LOG.
_install_fixture_setup() {
  local _v="${ELAN_VER}" _payload="${BATS_TEST_TMPDIR}/payload" _tar="${BATS_TEST_TMPDIR}/elan-fixture.tar.gz"
  mkdir -p "${_payload}"
  cat > "${_payload}/elan-init" << STUB
#!/usr/bin/env bash
if [[ "\${1:-}" == "--version" ]]; then
  printf 'elan-init ${_v} (stub)\n'
  exit 0
fi
printf '%s' "\$*" > "${_ARGV_FILE}"
printf '%s' "\$PWD" > "${BATS_TEST_TMPDIR}/elan-init.pwd"
cat > "${_STDIN_FILE}"
_mode="\$(cat "${_MODE_FILE}" 2>/dev/null)"
case "\${_mode}" in
  fail) exit 3 ;;
  nobin) exit 0 ;;
esac
_home="\${ELAN_HOME:-\${HOME}/.elan}"
mkdir -p "\${_home}/bin"
printf '#!/usr/bin/env bash\nprintf "elan ${_v} (stub)\\\\n"\n' > "\${_home}/bin/elan"
chmod +x "\${_home}/bin/elan"
STUB
  chmod +x "${_payload}/elan-init"
  (cd "${_payload}" && tar -czf "${_tar}" elan-init)
  export _ELAN_PINNED_SHA256
  _ELAN_PINNED_SHA256="$(sha256sum "${_tar}" | awk '{print $1}')"
  _CURL_LOG="${BATS_TEST_TMPDIR}/curl.log"
  : > "${_CURL_LOG}"
  local _shim="${BATS_TEST_TMPDIR}/curl-shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/curl" << SHIM
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${_CURL_LOG}"
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then out="\$2"; shift 2; continue; fi
  shift
done
cp "${_tar}" "\${out}"
SHIM
  chmod +x "${_shim}/curl"
  export PATH="${_shim}:${PATH}"
  export _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/tmp-root"
  mkdir -p "${_RELEASE_TMP_ROOT}"
}

# _make_installed_elan <version-line>: an executable ~/.elan/bin/elan printing it.
_make_installed_elan() {
  mkdir -p "$(dirname "${_ELAN_BIN}")"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "${1}" > "${_ELAN_BIN}"
  chmod +x "${_ELAN_BIN}"
}

# ── pins and _elan_pinned_asset ──────────────────────────────────────────────

@test "constants: the elan pins are the verified 4.4.0 digests" {
  [[ "${ELAN_VER}" == "4.4.0" ]]
  [[ "${ELAN_SHA256_LINUX_AMD64}" == "0e8250aa2be86c7af929ade68db617af9edc8b9ccf6eaf5ece228250d0d032e2" ]]
  [[ "${ELAN_SHA256_DARWIN_ARM64}" == "27af24edeace839730e8c9119783f12d5f694327d4771605021ca09db1ab0a87" ]]
  [[ "${ELAN_SHA256_FOR_VER}" == "4.4.0" ]]
}

@test "_elan_pinned_asset: Linux x86_64 prints the gnu stem and digest" {
  run -0 _elan_pinned_asset Linux x86_64
  [[ "${output}" == "x86_64-unknown-linux-gnu ${ELAN_SHA256_LINUX_AMD64}" ]]
}

@test "_elan_pinned_asset: Darwin arm64 prints the apple stem and digest" {
  run -0 _elan_pinned_asset Darwin arm64
  [[ "${output}" == "aarch64-apple-darwin ${ELAN_SHA256_DARWIN_ARM64}" ]]
}

@test "_elan_pinned_asset: every other pair returns 1 with empty stdout" {
  local _pair
  for _pair in "Linux aarch64" "Darwin x86_64" "Linux arm64" "Darwin aarch64" "FreeBSD x86_64" " "; do
    # shellcheck disable=SC2086 # intentional split of the pair into two arguments
    run -1 _elan_pinned_asset ${_pair}
    [[ -z "${output}" ]]
  done
}

# ── install_elan_pinned ──────────────────────────────────────────────────────

@test "install_elan_pinned: Linux aarch64 and Darwin x86_64 warn and make no curl call" {
  local _row _os _m
  _install_fixture_setup
  for _row in Linux:aarch64 Darwin:x86_64; do
    IFS=: read -r _os _m <<< "${_row}"
    _OVERRIDE_PLATFORM="${_os}" _UNAME_M="${_m}" run -0 install_elan_pinned
    [[ "${output}" == *"no pinned elan for ${_os} ${_m}; skipping"* ]]
    [[ ! -s "${_CURL_LOG}" ]]
  done
}

@test "install_elan_pinned: an installed elan 4.4.0 skips with no curl and no elan-init run" {
  _install_fixture_setup
  _make_installed_elan "elan 4.4.0 (abc 2026-11-18)"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  [[ "${output}" == *"elan 4.4.0 already installed"* ]]
  [[ ! -s "${_CURL_LOG}" ]]
  [[ ! -e "${_ARGV_FILE}" ]]
}

@test "install_elan_pinned: near-miss versions 4.4.01 and 4.3.0 each install" {
  local _v
  _install_fixture_setup
  for _v in "elan 4.4.01 (x)" "elan 4.3.0 (x)"; do
    rm -f "${_ARGV_FILE}"
    : > "${_CURL_LOG}"
    _make_installed_elan "${_v}"
    _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
    [[ -s "${_CURL_LOG}" ]]
    [[ -e "${_ARGV_FILE}" ]]
    run "${_ELAN_BIN}" --version
    [[ "${output}" == "elan 4.4.0 (stub)" ]]
  done
}

@test "install_elan_pinned: fresh install runs elan-init with the fixed arguments" {
  _install_fixture_setup
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  run "${_ELAN_BIN}" --version
  [[ "${output}" == "elan 4.4.0 (stub)" ]]
  [[ "$(cat "${_ARGV_FILE}")" == "-y --no-modify-path --default-toolchain none" ]]
  grep -qF "https://github.com/leanprover/elan/releases/download/v4.4.0/elan-x86_64-unknown-linux-gnu.tar.gz" "${_CURL_LOG}"
}

@test "install_elan_pinned: Darwin arm64 uses the aarch64-apple-darwin asset" {
  _install_fixture_setup
  _OVERRIDE_PLATFORM=Darwin _UNAME_M=arm64 run -0 install_elan_pinned
  grep -qF "elan-aarch64-apple-darwin.tar.gz" "${_CURL_LOG}"
}

@test "install_elan_pinned: elan-init stdin is /dev/null even when the caller supplies input" {
  _install_fixture_setup
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned <<< "not-empty"
  [[ -e "${_STDIN_FILE}" ]]
  [[ ! -s "${_STDIN_FILE}" ]]
}

@test "install_elan_pinned: a wrong digest returns 1, runs no elan-init, leaves no staging dir" {
  _install_fixture_setup
  export _ELAN_PINNED_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_elan_pinned
  [[ ! -e "${_ARGV_FILE}" ]]
  [[ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]]
}

@test "install_elan_pinned: a non-zero elan-init returns 1 with 'elan-init failed'" {
  _install_fixture_setup
  printf 'fail' > "${_MODE_FILE}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_elan_pinned
  [[ "${output}" == *"elan-init failed"* ]]
  [[ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]]
}

@test "install_elan_pinned: elan-init exiting 0 without writing elan returns 1" {
  _install_fixture_setup
  printf 'nobin' > "${_MODE_FILE}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_elan_pinned
  [[ "${output}" == *"elan: ~/.elan/bin/elan does not report elan 4.4.0 after install"* ]]
}

@test "install_elan_pinned: no elan-init staging directory is left after a successful install" {
  _install_fixture_setup
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  [[ -z "$(ls -A "${_RELEASE_TMP_ROOT}")" ]]
}

@test "install_elan_pinned: a planted copy under pinned/ is never executed" {
  _install_fixture_setup
  local _planted="${HOME}/.local/share/dotfiles/pinned/elan-4.4.0"
  mkdir -p "${_planted}"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "--version" ]]; then printf "elan-init 4.4.0 (planted)\\n"; exit 0; fi\ntouch "%s/planted.marker"\n' \
    "${BATS_TEST_TMPDIR}" > "${_planted}/elan-init"
  chmod +x "${_planted}/elan-init"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  [[ -s "${_CURL_LOG}" ]]
  [[ ! -e "${BATS_TEST_TMPDIR}/planted.marker" ]]
}

@test "install_elan_pinned: the URL and digest overrides are ignored outside bats" {
  _install_fixture_setup
  export _ELAN_PINNED_URL="https://example.invalid/evil.tar.gz"
  # Empty BATS_TEST_TMPDIR for the call only; the override digest matches the
  # fixture, so only the in-repo constants digest can refuse it.
  BATS_TEST_TMPDIR='' _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_elan_pinned
  grep -qF "https://github.com/leanprover/elan/releases/download/v4.4.0/elan-x86_64-unknown-linux-gnu.tar.gz" "${_CURL_LOG}"
  run ! grep -qF "evil.tar.gz" "${_CURL_LOG}"
}

@test "install_elan_pinned: under bats _ELAN_PINNED_URL replaces the release URL" {
  _install_fixture_setup
  _ELAN_PINNED_URL="https://example.invalid/override.tar.gz" \
    _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  grep -qF "https://example.invalid/override.tar.gz" "${_CURL_LOG}"
}

@test "install_elan_pinned: an exported ELAN_HOME does not move the install" {
  _install_fixture_setup
  export ELAN_HOME="${BATS_TEST_TMPDIR}/elsewhere"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  run "${_ELAN_BIN}" --version
  [[ "${output}" == "elan 4.4.0 (stub)" ]]
  [[ ! -e "${ELAN_HOME}" ]]
}

@test "install_elan_pinned: an uncreatable staging directory returns 1 with no download" {
  _install_fixture_setup
  export _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/missing"
  # Stub the helper so only install_elan_pinned's own mktemp can fail here.
  _install_pinned_release_binary() { touch "${BATS_TEST_TMPDIR}/helper.called"; return 0; }
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_elan_pinned
  [[ ! -s "${_CURL_LOG}" ]]
  [[ ! -e "${BATS_TEST_TMPDIR}/helper.called" ]]
}

@test "install_elan_pinned: a stale elan left in place after a clean elan-init exit returns 1" {
  _install_fixture_setup
  _make_installed_elan "elan 4.3.0 (x)"
  printf 'nobin' > "${_MODE_FILE}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_elan_pinned
  [[ "${output}" == *"elan: ~/.elan/bin/elan does not report elan 4.4.0 after install"* ]]
}

@test "install_elan_pinned: the default staging root is TMPDIR and is left empty of elan-init dirs" {
  _install_fixture_setup
  unset _RELEASE_TMP_ROOT
  export TMPDIR="${BATS_TEST_TMPDIR}/tmpd"
  mkdir -p "${TMPDIR}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  [[ -s "${_CURL_LOG}" ]]
  run "${_ELAN_BIN}" --version
  [[ "${output}" == "elan 4.4.0 (stub)" ]]
  # elan-init ran from a staging dir under TMPDIR, not the real /tmp
  [[ "$(cat "${BATS_TEST_TMPDIR}/elan-init.pwd")" == "${TMPDIR}/elan-init."* ]]
  [[ -z "$(find "${TMPDIR}" -maxdepth 1 -name 'elan-init.*')" ]]
}

# ── callers: run_update elan section and run_setup_or_developer ──────────────

# A full run (no flag). The installer is load_mocks' elan-pinned-install-stub,
# driven by MOCK_ELAN_PINNED_INSTALL_EXIT and recorded in MOCK_CALLS_FILE.
# load_mocks runs here, after setup()'s HOME redirect, so it cannot see the
# operator's real HOME; the remaining redirects mirror tests/setup_env/workflows.bats.
_elan_caller_env() {
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  : > "${MOCK_CALLS_FILE}"
  unset HAS_AWS HAS_RUST PYENV_ROOT
  export _OVERRIDE_PYENV_ROOT="${BATS_TEST_TMPDIR}/pyenv"
  export HOME="${BATS_TEST_TMPDIR}"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  export TMPDIR="${BATS_TEST_TMPDIR}"
  export DRY_RUN=1
  export MACOS=1
  unset LINUX UBUNTU
}

_elan_full_run() {
  _elan_caller_env
  # Keep the real gitleaks download out of a full run: its FAIL would otherwise
  # make run_update exit 1 by itself and mask whether elan's FAIL propagates.
  # shellcheck disable=SC2329 # invoked by run_update's gitleaks section
  install_gitleaks() { return 0; }
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
}

_elan_installer_calls() {
  grep -c '^elan-pinned-install$' "${MOCK_CALLS_FILE}" || true
}

@test "run_update: elan skips without HAS_DEVTOOLS" {
  _elan_full_run
  unset HAS_DEVTOOLS
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_elan")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_elan")" = "HAS_DEVTOOLS not set" ]
  [ "$(_elan_installer_calls)" -eq 0 ]
}

@test "run_update: elan skips on a platform with no pin" {
  _elan_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=aarch64
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_elan")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_elan")" = "no pinned elan for Linux aarch64" ]
  [ "$(_elan_installer_calls)" -eq 0 ]
}

@test "run_update: elan records OK when the installer returns 0" {
  _elan_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  export MOCK_ELAN_PINNED_INSTALL_EXIT=0
  run_update || true
  [ "$(_elan_installer_calls)" -eq 1 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_elan")" = "OK" ]
}

@test "run_update: elan records FAIL and run_update exits 1 when the installer returns 1" {
  _elan_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  export MOCK_ELAN_PINNED_INSTALL_EXIT=1
  export MOCK_ELAN_PINNED_INSTALL_STDERR="elan-fail-marker"
  local _rc=0
  run_update || _rc=$?
  [ "$(_elan_installer_calls)" -eq 1 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_elan")" = "FAIL" ]
  [ "${_rc}" -eq 1 ]
  grep -qF "elan-fail-marker" "${_DOTFILES_RUN_TMPDIR}/err_elan"
}

@test "run_update: a narrowed run records elan SKIP flag not set" {
  _elan_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  export UPDATE_BREW=1
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_elan")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_elan")" = "flag not set" ]
  [ "$(_elan_installer_calls)" -eq 0 ]
}

@test "run_update: elan ignores _ELAN_PINNED_INSTALLER outside bats" {
  _elan_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  local _fn_marker="${BATS_TEST_TMPDIR}/real-installer.ran"
  # shellcheck disable=SC2329 # invoked by run_update's elan section
  install_elan_pinned() { touch "${_fn_marker}"; }
  local _saved="${BATS_TEST_TMPDIR}"
  # Emptying BATS_TEST_TMPDIR disables EVERY bats-gated seam for this run, not
  # only the elan one. Safe only because _elan_full_run mocks the rest of
  # run_update; if a section this run reaches gains a bats-gated seam, stub it.
  # The exit status is irrelevant here: only which installer ran is asserted.
  BATS_TEST_TMPDIR="" run_update || true
  BATS_TEST_TMPDIR="${_saved}"
  [ -e "${_fn_marker}" ]
  [ "$(_elan_installer_calls)" -eq 0 ]
}

@test "run_setup_or_developer calls install_elan_pinned when HAS_DEVTOOLS is set" {
  _elan_caller_env
  export HAS_DEVTOOLS=1
  install_macos_packages() { return 0; }
  install_cargo_tools() { return 0; }
  local _marker="${BATS_TEST_TMPDIR}/elan.ran"
  install_elan_pinned() { touch "${_marker}"; return 0; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  [ -f "${_marker}" ]
}

@test "run_setup_or_developer does not call install_elan_pinned without HAS_DEVTOOLS" {
  _elan_caller_env
  unset HAS_DEVTOOLS
  install_macos_packages() { return 0; }
  install_cargo_tools() { return 0; }
  local _marker="${BATS_TEST_TMPDIR}/elan.ran"
  install_elan_pinned() { touch "${_marker}"; return 0; }
  # setup_vim_plugins runs after the elan block in run_setup_or_developer, so
  # its marker proves the gate was reached and skipped, not that setup returned early.
  local _after_marker="${BATS_TEST_TMPDIR}/after-elan.ran"
  # shellcheck disable=SC2329 # invoked by run_setup_or_developer
  setup_vim_plugins() { touch "${_after_marker}"; return 0; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  [ -e "${_after_marker}" ]
  [ ! -e "${_marker}" ]
}

@test "run_setup_or_developer survives a failing install_elan_pinned" {
  _elan_caller_env
  export HAS_DEVTOOLS=1
  install_macos_packages() { return 0; }
  install_cargo_tools() { return 0; }
  install_elan_pinned() { return 1; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  [[ "$output" == *"elan install failed; skipping"* ]]
}

@test "install_elan_pinned: the skip check follows ELAN_VER" {
  _install_fixture_setup
  export ELAN_VER=9.8.7
  _make_installed_elan "elan 9.8.7 (stub)"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  [[ "${output}" == *"elan 9.8.7 already installed"* ]]
  [[ ! -s "${_CURL_LOG}" ]]
}

@test "install_elan_pinned: an installed elan 4.4.0 is not current when ELAN_VER is 9.8.7" {
  export ELAN_VER=9.8.7
  _install_fixture_setup
  _make_installed_elan "elan 4.4.0 (stub)"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  [[ -s "${_CURL_LOG}" ]]
  run "${_ELAN_BIN}" --version
  [[ "${output}" == "elan 9.8.7 (stub)" ]]
}

@test "install_elan_pinned: the URL and the post-install re-read follow ELAN_VER" {
  export ELAN_VER=9.8.7
  _install_fixture_setup
  unset _ELAN_PINNED_URL
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_elan_pinned
  grep -qF "/download/v9.8.7/elan-x86_64-unknown-linux-gnu.tar.gz" "${_CURL_LOG}"
  run "${_ELAN_BIN}" --version
  [[ "${output}" == "elan 9.8.7 (stub)" ]]
}
