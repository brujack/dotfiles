#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# _install_apt_keyring <url> <keyring> <fingerprint>: fetch to a file, import it into a
# throwaway homedir, export only the pinned key, check that export, then install it as
# <keyring>.new and rename. A failure at any stage must leave the existing keyring
# untouched and no .new or throwaway directory behind.

FPR="0123456789ABCDEF0123456789ABCDEF01234567"
OTHER_FPR="89ABCDEF0123456789ABCDEF0123456789ABCDEF"

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  : > "${MOCK_CALLS_FILE}"
  # Setup scope: the throwaway dir and keyring live under the test tmpdir, so a
  # regression cannot reach the system temp dir or a real /usr/share/keyrings.
  export _APT_KEY_TMP_ROOT="${BATS_TEST_TMPDIR}/apt-key-tmp"
  mkdir -p "${_APT_KEY_TMP_ROOT}"
  KEYRING="${BATS_TEST_TMPDIR}/keyrings/test.gpg"
  mkdir -p "$(dirname "${KEYRING}")"
  printf 'old' > "${KEYRING}"
  URL="https://example.invalid/key"
  export MOCK_CURL_STDOUT="key-bytes"
  export _APT_KEY_GPG_BIN="${REPO_ROOT}/tests/mocks/gpg-keyring"
}

teardown() {
  [[ -z "${SHORT_TMP:-}" ]] || rm -rf "${SHORT_TMP}"
  assert_no_real_root_paths || return 1
}

# The real gpg, resolved with the mocks directory stripped from PATH. It works in a short
# directory, as in production: gpg 2.5 fails an import when the homedir is too long for
# its agent's socket name (about 104 bytes on macOS), and a bats directory there is.
_use_real_gpg() {
  SHORT_TMP="$(mktemp -d /tmp/apt-gpg.XXXXXX)" || return 1
  export _APT_KEY_TMP_ROOT="${SHORT_TMP}"
  _APT_KEY_GPG_BIN="$(PATH="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')" command -v gpg)"
  export _APT_KEY_GPG_BIN="${_APT_KEY_GPG_BIN:-/nonexistent/gpg}"
}

# Primary fingerprints the real gpg lists in <file>, one per line.
_primaries() {
  local _home="${BATS_TEST_TMPDIR}/list-home"
  [[ -d "${_home}" ]] || mkdir -m 700 "${_home}"
  "${_APT_KEY_GPG_BIN}" --homedir "${_home}" --batch --with-colons --show-keys "$1" \
    | awk -F: '/^pub:/{p=1;next} p&&/^fpr:/{print $10;p=0}'
}

# A curl that writes the file named by CURL_BODY byte for byte: the curl mock passes
# its body through a variable, which cannot hold a binary key.
_serve_file() {
  local _d="${BATS_TEST_TMPDIR}/serve"
  mkdir -p "${_d}"
  export CURL_BODY="$1"
  cat > "${_d}/curl" << 'SHIM'
#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do
  [[ "$1" == "-o" ]] && cat "${CURL_BODY}" > "$2"
  shift
done
SHIM
  chmod +x "${_d}/curl"
  export PATH="${_d}:${PATH}"
}

# Positive control for the "root is empty" assertions: the fetch really wrote
# under the throwaway root, so empty afterwards means cleaned, not never used.
_assert_tmp_was_used() {
  local _o
  _o="$(grep '^curl ' "${MOCK_CALLS_FILE}" | head -1 | sed -E 's/.* -o ([^ ]+) .*/\1/')"
  [[ "${_o}" == "${_APT_KEY_TMP_ROOT}/apt-key."* ]]
}

_assert_untouched() {
  [ "$(cat "${KEYRING}")" = "old" ]
  [ ! -e "${KEYRING}.new" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_apt_keyring: fetch failure leaves the keyring untouched" {
  export MOCK_CURL_FAIL_URL="example.invalid"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"key download failed"* ]]
  _assert_tmp_was_used
  _assert_untouched
}

@test "_install_apt_keyring: an empty download is refused" {
  _use_real_gpg
  : > "${BATS_TEST_TMPDIR}/empty"
  _serve_file "${BATS_TEST_TMPDIR}/empty"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${MS_GPG_FPR}"
  [ "$status" -eq 1 ]
  _assert_untouched
}

@test "_install_apt_keyring: a failed import leaves the keyring untouched" {
  export MOCK_GPG_IMPORT_EXIT=2
  run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no usable key"* ]]
  _assert_untouched
}

@test "_install_apt_keyring: an export that writes then fails leaves the keyring untouched" {
  export MOCK_GPG_EXPORT_EXIT=2
  run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  grep -q '^gpg-keyring .*--export' "${MOCK_CALLS_FILE}"
  _assert_untouched
}

@test "_install_apt_keyring: another key is refused and the warning names both fingerprints" {
  export MOCK_GPG_HAS_FPR="${OTHER_FPR}"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"${URL}"*"${FPR}"*"${OTHER_FPR}"* ]]
  [[ "$output" == *"lib/constants.sh"* ]]
  _assert_untouched
}

@test "_install_apt_keyring: a stale .new is removed when the key is refused or the fetch fails" {
  printf 'STALE' > "${KEYRING}.new"
  MOCK_GPG_HAS_FPR="${OTHER_FPR}" run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  _assert_untouched
  printf 'STALE' > "${KEYRING}.new"
  MOCK_CURL_FAIL_URL="example.invalid" run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  _assert_untouched
}

@test "_install_apt_keyring: success replaces the keyring and leaves nothing behind" {
  printf 'STALE' > "${KEYRING}.new"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 0 ]
  [ "$(cat "${KEYRING}")" = "mock-keyring ${FPR}" ]
  _assert_tmp_was_used
  [ ! -e "${KEYRING}.new" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_apt_keyring: rename failure leaves the keyring untouched and no .new" {
  export MOCK_MV_FAIL_ARGS=".new"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  grep -q '^mv ' "${MOCK_CALLS_FILE}"
  _assert_untouched
}

# gpg --export with an empty name exports every key, and a word matches a user ID.
@test "_install_apt_keyring: anything but a full fingerprint is rejected before any fetch" {
  local _bad
  for _bad in "" armored binary Docker "${FPR:0:16}" "${FPR}0" "0123456789abcdef0123456789abcdef01234567"; do
    run _install_apt_keyring "${URL}" "${KEYRING}" "${_bad}"
    [ "$status" -eq 1 ] || { echo "accepted '${_bad}'"; return 1; }
  done
  run _install_apt_keyring "${URL}" "" "${FPR}"
  [ "$status" -eq 1 ]
  run _install_apt_keyring "" "${KEYRING}" "${FPR}"
  [ "$status" -eq 1 ]
  run ! grep -q '^curl ' "${MOCK_CALLS_FILE}"
  _assert_untouched
}

@test "_install_apt_keyring: real gpg installs an armored key as a readable binary keyring" {
  _use_real_gpg
  _serve_file "${REPO_ROOT}/keys/microsoft.asc"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${MS_GPG_FPR}"
  [ "$status" -eq 0 ]
  run ! grep -q 'BEGIN PGP' "${KEYRING}"
  [ "$(_primaries "${KEYRING}")" = "${MS_GPG_FPR}" ]
  if [[ "$(uname -s)" == "Darwin" ]]; then
    [ "$(stat -f %Lp "${KEYRING}")" = "644" ]
  else
    [ "$(stat -c %a "${KEYRING}")" = "644" ]
  fi
  [ ! -e "${KEYRING}.new" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

# apt reads the format from the extension: a binary key in a .asc file is ignored.
@test "_install_apt_keyring: real gpg writes an armored keyring for an .asc path" {
  _use_real_gpg
  _serve_file "${REPO_ROOT}/keys/microsoft.asc"
  run _install_apt_keyring "${URL}" "${KEYRING%.gpg}.asc" "${MS_GPG_FPR}"
  [ "$status" -eq 0 ]
  [ "$(head -1 "${KEYRING%.gpg}.asc")" = "-----BEGIN PGP PUBLIC KEY BLOCK-----" ]
  [ "$(_primaries "${KEYRING%.gpg}.asc")" = "${MS_GPG_FPR}" ]
}

@test "_install_apt_keyring: real gpg refuses a genuine key that is not the pinned one" {
  _use_real_gpg
  _serve_file "${REPO_ROOT}/keys/hashicorp.asc"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${MS_GPG_FPR}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"${HASHICORP_GPG_FPR}"* ]]
  _assert_untouched
}

@test "_install_apt_keyring: real gpg refuses a file that holds no key" {
  _use_real_gpg
  printf 'not a key\n' > "${BATS_TEST_TMPDIR}/junk"
  _serve_file "${BATS_TEST_TMPDIR}/junk"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${MS_GPG_FPR}"
  [ "$status" -eq 1 ]
  _assert_untouched
}

# A second key after the pinned one is dropped, also in the shape gpg --show-keys does
# not list (armored, then binary). GitHub's real file holds two keys.
@test "_install_apt_keyring: real gpg installs only the pinned key of a file with more" {
  _use_real_gpg
  local _home="${BATS_TEST_TMPDIR}/mix-home" _f
  mkdir -m 700 "${_home}"
  "${_APT_KEY_GPG_BIN}" --homedir "${_home}" --batch --dearmor < "${REPO_ROOT}/keys/hashicorp.asc" > "${BATS_TEST_TMPDIR}/evil.gpg"
  cat "${REPO_ROOT}/keys/microsoft.asc" "${REPO_ROOT}/keys/hashicorp.asc" > "${BATS_TEST_TMPDIR}/two.asc"
  cat "${REPO_ROOT}/keys/microsoft.asc" "${BATS_TEST_TMPDIR}/evil.gpg" > "${BATS_TEST_TMPDIR}/hidden.asc"
  for _f in two hidden; do
    _serve_file "${BATS_TEST_TMPDIR}/${_f}.asc"
    run _install_apt_keyring "${URL}" "${KEYRING%.gpg}.asc" "${MS_GPG_FPR}"
    [ "$status" -eq 0 ] || { echo "${_f}: ${output}"; return 1; }
    [ "$(_primaries "${KEYRING%.gpg}.asc")" = "${MS_GPG_FPR}" ]
    # Nothing follows the one armored block.
    [ "$(tail -1 "${KEYRING%.gpg}.asc")" = "-----END PGP PUBLIC KEY BLOCK-----" ]
    [ "$(grep -ac 'BEGIN PGP' "${KEYRING%.gpg}.asc")" -eq 1 ]
  done
}

# gpg --export also matches a SUBKEY's fingerprint and then exports its primary, so a
# foreign key that adopted the pinned one as a subkey would pass without the last check.
@test "_install_apt_keyring: real gpg refuses a key that holds the pinned fingerprint only as a subkey" {
  _use_real_gpg
  local _sub _home="${BATS_TEST_TMPDIR}/sub-home"
  mkdir -m 700 "${_home}"
  _sub="$("${_APT_KEY_GPG_BIN}" --homedir "${_home}" --batch --with-colons --show-keys "${REPO_ROOT}/tests/fixtures/subkey-pin.asc" \
    | awk -F: '/^sub:/{p=1;next} p&&/^fpr:/{print $10;exit}')"
  [ "${#_sub}" -eq 40 ]
  _serve_file "${REPO_ROOT}/tests/fixtures/subkey-pin.asc"
  run _install_apt_keyring "${URL}" "${KEYRING}" "${_sub}"
  [ "$status" -eq 1 ]
  _assert_untouched
}

# Hand-typed from the 2026-12-27 comparison (machines, live sites, second sources), so a
# slip in lib/constants.sh cannot also change the expectation.
@test "the pinned vendor fingerprints are the ones checked on 2026-12-27" {
  [ "${DOCKER_GPG_FPR}" = "9DC858229FC7DD38854AE2D88D81803C0EBFCD88" ]
  [ "${KUBERNETES_GPG_FPR}" = "DE15B14486CD377B9E876E1A234654DA9A296436" ]
  [ "${NVIDIA_CONTAINER_GPG_FPR}" = "C95B321B61E88C1809C4F759DDCAE044F796ECB0" ]
  [ "${CLOUDFLARE_GPG_FPR}" = "C068A2B5771775193CBE1F2F6E2DD2174FA1C3BA" ]
  [ "${GOOGLE_CLOUD_GPG_FPR}" = "35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3" ]
  [ "${VIRTUALBOX_GPG_FPR}" = "B9F8D658297AF3EFC18D5CDFA2F683C52980AECF" ]
  [ "${OPENTOFU_GPG_FPR}" = "F4AF70F66EAC4337EEECC97407D3DFCD4C61499F" ]
  [ "${GH_CLI_GPG_FPR}" = "7F38BBB59D064DBCB3D84D725612B36462313325" ]
}

# Each source asks for its own vendor's key: the flow tests use a gpg stub that agrees
# with any fingerprint, so a swapped pin would pass them.
@test "every apt source passes its own vendor's pin" {
  local _pairs _want
  _pairs="$(cat "${REPO_ROOT}/lib/linux_ubuntu.sh" "${REPO_ROOT}/lib/developer.sh" \
    | sed -nE 's/^ *_install_apt_keyring "?([^" ]+)"? "[^"]+" "\$\{([A-Z_]+)\}".*/\1 \2/p' | LC_ALL=C sort)"
  _want="$(LC_ALL=C sort << 'PAIRS'
${NVIDIA_CONTAINER_GPGKEY_URL} NVIDIA_CONTAINER_GPG_FPR
https://download.docker.com/linux/ubuntu/gpg DOCKER_GPG_FPR
https://pkgs.k8s.io/core:/stable:/${KUBERNETES_VER}/deb/Release.key KUBERNETES_GPG_FPR
https://pkg.cloudflareclient.com/pubkey.gpg CLOUDFLARE_GPG_FPR
https://packages.cloud.google.com/apt/doc/apt-key.gpg GOOGLE_CLOUD_GPG_FPR
https://www.virtualbox.org/download/oracle_vbox_2016.asc VIRTUALBOX_GPG_FPR
https://packages.opentofu.org/opentofu/tofu/gpgkey OPENTOFU_GPG_FPR
https://cli.github.com/packages/githubcli-archive-keyring.gpg GH_CLI_GPG_FPR
PAIRS
)"
  [ "${_pairs}" = "${_want}" ] || { diff <(echo "${_want}") <(echo "${_pairs}"); return 1; }
}

# _write_apt_source_list <step> <tool> <keyring> <list> <line>: a source signed-by
# a missing or empty keyring would break every later apt update, so it is written
# only when the keyring is a non-empty file.

@test "_write_apt_source_list: a zero-byte keyring writes no list and warns (no keyring)" {
  local _ring="${BATS_TEST_TMPDIR}/keyrings/empty.gpg" _list="${BATS_TEST_TMPDIR}/empty.list"
  : > "${_ring}"
  run _write_apt_source_list step tool "${_ring}" "${_list}" "deb http://example.invalid stable main"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step: tool: source write skipped (no keyring)"* ]]
  [ ! -e "${_list}" ]
}

@test "_write_apt_source_list: a non-empty keyring writes the list" {
  local _list="${BATS_TEST_TMPDIR}/ok.list"
  run _write_apt_source_list step tool "${KEYRING}" "${_list}" "deb http://example.invalid stable main"
  [ "$status" -eq 0 ]
  [ "$(cat "${_list}")" = "deb http://example.invalid stable main" ]
}
