#!/usr/bin/env bats
# Tests for install_gitleaks (lib/helpers.sh): platform mapping, the
# GITLEAKS_SHA256_FOR_VER guard, and the per-version install under
# ~/.local/share/dotfiles/pinned/gitleaks-<VER>. HOME is redirected so nothing
# touches the real home; the installer is stubbed except in the end-to-end tests.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  export HOME="${BATS_TEST_TMPDIR}"
  _STUB_LOG="${BATS_TEST_TMPDIR}/installer.argv"
  : > "${_STUB_LOG}"
  # Independent of the live lib/constants.sh: a fixture holding the real pin line.
  _CONSTS="${BATS_TEST_TMPDIR}/constants.sh"
  command grep -E '^GITLEAKS_VER="[^"]+"$' "${REPO_ROOT}/lib/constants.sh" > "${_CONSTS}"
  [[ -s "${_CONSTS}" ]] || { printf 'live lib/constants.sh has no strict GITLEAKS_VER line\n' >&2; return 1; }
  export _GITLEAKS_CONSTANTS_FILE="${_CONSTS}"
}

# _stub_installer <rc>: replaces _install_pinned_release_binary with a recorder
# that writes one argument per line, then a "--" separator, to _STUB_LOG.
_stub_installer() {
  _STUB_RC="${1:-0}"
  _install_pinned_release_binary() {
    printf '%s\n' "$@" >> "${_STUB_LOG}"
    printf -- '--\n' >> "${_STUB_LOG}"
    return "${_STUB_RC}"
  }
}

# _assert_call <url-suffix> <sha-var-name>: the recorded argv matches R7.
_assert_call() {
  local _want_sha
  _want_sha="${!2}"
  mapfile -t _argv < "${_STUB_LOG}"
  [[ "${_argv[0]}" == "gitleaks" ]]
  [[ "${_argv[1]}" == "8.30.1" ]]
  [[ "${_argv[2]}" == "https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_${1}.tar.gz" ]]
  [[ "${_argv[3]}" == "${_want_sha}" ]]
  [[ "${_argv[3]}" =~ ^[0-9a-f]{64}$ ]]
  [[ "${_argv[4]}" == "targz" ]]
  [[ "${_argv[5]}" == '^gitleaks version 8\.30\.1$' ]]
  [[ "${_argv[6]}" == "${HOME}/.local/share/dotfiles/pinned/gitleaks-8.30.1" ]]
  [[ "${_argv[7]}" == "--" ]]
}

@test "install_gitleaks: Linux x86_64 maps to the linux_x64 asset and amd64 pin" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  _assert_call linux_x64 GITLEAKS_SHA256_AMD64
}

@test "install_gitleaks: Linux aarch64 maps to the linux_arm64 asset and arm64 pin" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Linux _UNAME_M=aarch64 run -0 install_gitleaks
  _assert_call linux_arm64 GITLEAKS_SHA256_ARM64
}

@test "install_gitleaks: Linux arm64 maps to the linux_arm64 asset and arm64 pin" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Linux _UNAME_M=arm64 run -0 install_gitleaks
  _assert_call linux_arm64 GITLEAKS_SHA256_ARM64
}

@test "install_gitleaks: Darwin x86_64 maps to the darwin_x64 asset and darwin-amd64 pin" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Darwin _UNAME_M=x86_64 run -0 install_gitleaks
  _assert_call darwin_x64 GITLEAKS_SHA256_DARWIN_AMD64
}

@test "install_gitleaks: Darwin arm64 maps to the darwin_arm64 asset and darwin-arm64 pin" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Darwin _UNAME_M=arm64 run -0 install_gitleaks
  _assert_call darwin_arm64 GITLEAKS_SHA256_DARWIN_ARM64
}

@test "install_gitleaks: unknown OS warns, returns 1 and does not call the installer" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=FreeBSD _UNAME_M=x86_64 run -1 install_gitleaks
  [[ "${output}" == *"gitleaks: no pinned release for FreeBSD/x86_64; not installed"* ]]
  [[ ! -s "${_STUB_LOG}" ]]
}

@test "install_gitleaks: unknown machine warns, returns 1 and does not call the installer" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Linux _UNAME_M=riscv64 run -1 install_gitleaks
  [[ "${output}" == *"gitleaks: no pinned release for Linux/riscv64; not installed"* ]]
  [[ ! -s "${_STUB_LOG}" ]]
}

@test "install_gitleaks: a Darwin ppc machine has no pin" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Darwin _UNAME_M=ppc run -1 install_gitleaks
  [[ "${output}" == *"gitleaks: no pinned release for Darwin/ppc; not installed"* ]]
  [[ ! -s "${_STUB_LOG}" ]]
}

@test "install_gitleaks: FOR_VER mismatch warns, returns 1 and does not call the installer" {
  _stub_installer 0
  # shellcheck disable=SC2034 # read by install_gitleaks in lib/helpers.sh
  GITLEAKS_SHA256_FOR_VER="8.0.0"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_gitleaks
  [[ "${output}" == *"gitleaks: sha256 pins are for 8.0.0, not GITLEAKS_VER 8.30.1; run scripts/refresh-sha256-pins.sh gitleaks"* ]]
  [[ ! -s "${_STUB_LOG}" ]]
}

@test "install_gitleaks: installer failure returns 1" {
  _stub_installer 1
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_gitleaks
  [[ -s "${_STUB_LOG}" ]]
}

@test "install_gitleaks: outside bats _GITLEAKS_URL and _GITLEAKS_SHA256 are ignored" {
  local _out="${BATS_TEST_TMPDIR}/child.argv"
  run -0 env -u BATS_TEST_TMPDIR \
    _GITLEAKS_URL="https://example.invalid/x.tar.gz" _GITLEAKS_SHA256="deadbeef" \
    OUT="${_out}" HOME="${HOME}" \
    bash -c '
      source "'"${REPO_ROOT}"'/tests/helpers/common.bash"
      load_setup_env
      # Set after load_setup_env: constants.sh reassigns _UNAME_M from uname -m.
      _OVERRIDE_PLATFORM=Linux
      _UNAME_M=x86_64
      _install_pinned_release_binary() { printf "%s\n" "$@" > "${OUT}"; }
      install_gitleaks
    '
  mapfile -t _argv < "${_out}"
  [[ "${_argv[2]}" == "https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz" ]]
  [[ "${_argv[3]}" =~ ^[0-9a-f]{64}$ ]]
  [[ "${_argv[3]}" != "deadbeef" ]]
}

@test "install_gitleaks: under bats _GITLEAKS_URL and _GITLEAKS_SHA256 replace the release values" {
  _stub_installer 0
  _GITLEAKS_URL="https://example.invalid/x.tar.gz" _GITLEAKS_SHA256="abc123" \
    _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  mapfile -t _argv < "${_STUB_LOG}"
  [[ "${_argv[2]}" == "https://example.invalid/x.tar.gz" ]]
  [[ "${_argv[3]}" == "abc123" ]]
}

@test "install_gitleaks: the function body reads no HAS_ variable" {
  local _body
  _body="$(declare -f install_gitleaks)"
  [[ -n "${_body}" ]]
  run command grep -c 'HAS_' <<< "${_body}"
  [[ "${output}" == "0" ]]
}

# ── stale-checkout check (R16, R17) ─────────────────────────────────────────

@test "install_gitleaks: stale constants warn, return 2 and install the loaded version" {
  _stub_installer 0
  printf 'GITLEAKS_VER="9.9.9"\n' > "${_CONSTS}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -2 install_gitleaks
  [[ "${output}" == *"gitleaks: lib/constants.sh now pins 9.9.9, but this run loaded 8.30.1; re-run setup to install 9.9.9"* ]]
  _assert_call linux_x64 GITLEAKS_SHA256_AMD64
}

@test "install_gitleaks: stale constants with an installer failure return 1" {
  _stub_installer 1
  printf 'GITLEAKS_VER="9.9.9"\n' > "${_CONSTS}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -1 install_gitleaks
  [[ "${output}" == *"now pins 9.9.9, but this run loaded 8.30.1"* ]]
}

@test "install_gitleaks: matching constants give no warning and rc 0" {
  _stub_installer 0
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  [[ "${output}" != *"now pins"* ]]
}

@test "install_gitleaks: constants without the pin line give no warning and rc 0" {
  _stub_installer 0
  printf 'OTHER_VER="1.0.0"\n' > "${_CONSTS}"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  [[ "${output}" != *"now pins"* ]]
}

@test "install_gitleaks: a missing constants file gives no warning and rc 0" {
  _stub_installer 0
  _GITLEAKS_CONSTANTS_FILE="${BATS_TEST_TMPDIR}/absent.sh"
  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  [[ "${output}" != *"now pins"* ]]
}

@test "install_gitleaks: outside bats _GITLEAKS_CONSTANTS_FILE is ignored" {
  run -0 env -u BATS_TEST_TMPDIR \
    _GITLEAKS_CONSTANTS_FILE="${_CONSTS}" \
    HOME="${HOME}" \
    bash -c '
      source "'"${REPO_ROOT}"'/tests/helpers/common.bash"
      load_setup_env
      # Set after load_setup_env: constants.sh reassigns _UNAME_M from uname -m.
      _OVERRIDE_PLATFORM=Linux
      _UNAME_M=x86_64
      printf "GITLEAKS_VER=\"9.9.9\"\n" > "'"${_CONSTS}"'"
      _install_pinned_release_binary() { return 0; }
      install_gitleaks
    '
  [[ "${output}" != *"now pins 9.9.9"* ]]
}

@test "install_gitleaks: outside bats the default constants file is the repo's lib/constants.sh" {
  local _live
  _live="$(sed -n 's/^GITLEAKS_VER="\([^"]*\)"$/\1/p' "${REPO_ROOT}/lib/constants.sh" | head -n 1)"
  [[ -n "${_live}" ]]
  run -2 env -u BATS_TEST_TMPDIR -u _GITLEAKS_CONSTANTS_FILE HOME="${HOME}" \
    bash -c '
      source "'"${REPO_ROOT}"'/tests/helpers/common.bash"
      load_setup_env
      GITLEAKS_VER=0.0.1
      GITLEAKS_SHA256_FOR_VER=0.0.1
      _OVERRIDE_PLATFORM=Linux
      _UNAME_M=x86_64
      _install_pinned_release_binary() { return 0; }
      install_gitleaks
    '
  [[ "${output}" == *"now pins ${_live}"* ]]
}

# ── end to end with the real installer ───────────────────────────────────────
#
# curl is a test-local shim that logs its argv and copies a real gitleaks-shaped
# .tar.gz to the -o target (tests/mocks/curl cannot carry a binary tarball).

_e2e_setup() {
  local _payload="${BATS_TEST_TMPDIR}/payload" _tar="${BATS_TEST_TMPDIR}/gitleaks-fixture.tar.gz"
  mkdir -p "${_payload}"
  cat > "${_payload}/gitleaks" << 'FIXTURE'
#!/usr/bin/env bash
# Mirrors the real binary: --version prints "gitleaks version X", version prints bare X.
case "$1" in
  --version) printf 'gitleaks version 8.30.1\n' ;;
  version) printf '8.30.1\n' ;;
  *) exit 1 ;;
esac
FIXTURE
  chmod +x "${_payload}/gitleaks"
  (cd "${_payload}" && tar -czf "${_tar}" gitleaks)
  export _GITLEAKS_SHA256
  _GITLEAKS_SHA256="$(sha256sum "${_tar}" | awk '{print $1}')"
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
  _PINNED_DIR="${HOME}/.local/share/dotfiles/pinned/gitleaks-8.30.1"
}

@test "install_gitleaks: end to end installs a 0755 binary and a second run downloads nothing" {
  _e2e_setup
  mkdir -p "${HOME}/.local/share/dotfiles/pinned/gitleaks-0.0.1"
  printf 'old\n' > "${HOME}/.local/share/dotfiles/pinned/gitleaks-0.0.1/gitleaks"

  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  [[ -x "${_PINNED_DIR}/gitleaks" ]]
  [[ "$(stat -c '%a' "${_PINNED_DIR}/gitleaks" 2> /dev/null || stat -f '%Lp' "${_PINNED_DIR}/gitleaks")" == "755" ]]
  run -0 "${_PINNED_DIR}/gitleaks" --version
  [[ "${output}" == "gitleaks version 8.30.1" ]]
  run -0 "${_PINNED_DIR}/gitleaks" version
  [[ "${output}" == "8.30.1" ]]
  [[ "$(wc -l < "${_CURL_LOG}")" -eq 1 ]]

  _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64 run -0 install_gitleaks
  [[ "${output}" == *"gitleaks 8.30.1 already installed"* ]]
  [[ "$(wc -l < "${_CURL_LOG}")" -eq 1 ]]
  [[ -f "${HOME}/.local/share/dotfiles/pinned/gitleaks-0.0.1/gitleaks" ]]
}
