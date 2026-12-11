#!/usr/bin/env bats

# bin/ssh-crypto-audit parses a saved `ssh -vvv` transcript and classifies each
# column. Fixtures under tests/fixtures/ssh-audit/ are transcripts captured from
# real client runs (their first line names the command, client and date).

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  AUDIT="${REPO_ROOT}/bin/ssh-crypto-audit"
  FIX="${REPO_ROOT}/tests/fixtures/ssh-audit"
  # shellcheck source=/dev/null  # path built at runtime; sourcing is the seam under test
  source "${AUDIT}"
  _AUDIT_REGISTRY_DIR="${BATS_TEST_TMPDIR}/registry"
  _AUDIT_HOST="testhost"
  mkdir -p "${_AUDIT_REGISTRY_DIR}"
}

# _fp_of <pub-file> prints the SHA256 fingerprint of a public key file.
_fp_of() {
  ssh-keygen -lf "$1" | awk '{print $2}'
}

# _make_key <name> writes a throwaway ed25519 key pair under the test tmpdir.
_make_key() {
  ssh-keygen -q -t ed25519 -N '' -C throwaway -f "${BATS_TEST_TMPDIR}/$1"
}

@test "parse mlkem github auth transcript" {
  run audit_parse "${FIX}/mlkem-github-auth.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=mlkem768x25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [[ "${output}" == *$'server_version=9f29bbba\n'* ]]
  [[ "${output}" == *$'hostkey_state=ok\n'* ]]
  [[ "${output}" == *$'accepted_type=ED25519\n'* ]]
  [[ "${output}" == *$'accepted_fp=SHA256:avf/DzMOh3k33nLXf48Y/3IEdDjGlUePd6mwdOTGQqg'* ]]
}

@test "parse sntrup unknown host transcript" {
  run audit_parse "${FIX}/sntrup-unknown-host.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=sntrup761x25519-sha512@openssh.com\n'* ]]
  [[ "${output}" == *$'server_version=OpenSSH_9.6p1 Ubuntu-3ubuntu13.20\n'* ]]
  [[ "${output}" == *$'hostkey_state=unknown\n'* ]]
  [[ "${output}" == *$'accepted_type=\n'* ]]
  [[ "${output}" == *"accepted_fp=" ]]
}

@test "parse mismatch transcript" {
  run audit_parse "${FIX}/mismatch.txt"
  [[ "${output}" == *$'hostkey_alg=rsa-sha2-512\n'* ]]
  [[ "${output}" == *$'hostkey_state=mismatch\n'* ]]
}

@test "parse rsa transcript is verified" {
  run audit_parse "${FIX}/rsa-hostkey.txt"
  [[ "${output}" == *$'hostkey_alg=rsa-sha2-512\n'* ]]
  [[ "${output}" == *$'hostkey_state=ok\n'* ]]
}

@test "parse refused kex transcript reports no negotiated kex" {
  run audit_parse "${FIX}/refused-kex.txt"
  [[ "${output}" == *$'kex=\n'* ]]
}

@test "parse empty transcript reads nothing" {
  : > "${BATS_TEST_TMPDIR}/empty.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/empty.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_state=ok\n'* ]]
}

@test "parse missing file returns 1" {
  run audit_parse "${BATS_TEST_TMPDIR}/nonexistent.txt"
  [ "${status}" -eq 1 ]
}

@test "kex PASS mlkem" {
  run audit_kex mlkem768x25519-sha256
  [ "${output}" = "PASS" ]
}

@test "kex PASS sntrup suffixed" {
  run audit_kex sntrup761x25519-sha512@openssh.com
  [ "${output}" = "PASS" ]
}

@test "kex PASS sntrup bare" {
  run audit_kex sntrup761x25519-sha512
  [ "${output}" = "PASS" ]
}

@test "kex FAIL classical" {
  run audit_kex curve25519-sha256
  [ "${output}" = "FAIL" ]
}

@test "kex - empty" {
  run audit_kex ""
  [ "${output}" = "-" ]
}

@test "hostkey PASS rsa" {
  run audit_hostkey rsa-sha2-512 ok
  [ "${output}" = "PASS" ]
  run audit_hostkey rsa-sha2-256 ok
  [ "${output}" = "PASS" ]
}

@test "hostkey FAIL ed25519" {
  run audit_hostkey ssh-ed25519 ok
  [ "${output}" = "FAIL" ]
}

@test "hostkey FAIL ssh-rsa and ecdsa" {
  run audit_hostkey ssh-rsa ok
  [ "${output}" = "FAIL" ]
  run audit_hostkey ecdsa-sha2-nistp256 ok
  [ "${output}" = "FAIL" ]
}

@test "hostkey UNKNOWN" {
  run audit_hostkey ssh-ed25519 unknown
  [ "${output}" = "UNKNOWN" ]
}

@test "hostkey MISMATCH" {
  run audit_hostkey rsa-sha2-512 mismatch
  [ "${output}" = "MISMATCH" ]
}

@test "userkey PASS registry match" {
  _make_key reg
  cp "${BATS_TEST_TMPDIR}/reg.pub" "${_AUDIT_REGISTRY_DIR}/testhost.github.pub"
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/reg.pub")" mlkem768x25519-sha256 github
  [ "${output}" = "PASS" ]
}

@test "userkey FAIL legacy key" {
  _make_key reg
  _make_key legacy
  cp "${BATS_TEST_TMPDIR}/reg.pub" "${_AUDIT_REGISTRY_DIR}/testhost.fleet.pub"
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/legacy.pub")" mlkem768x25519-sha256 fleet
  [ "${output}" = "FAIL" ]
}

@test "userkey FAIL missing registry file" {
  _make_key legacy
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/legacy.pub")" mlkem768x25519-sha256 github
  [ "${output}" = "FAIL" ]
}

@test "userkey FAIL unreadable registry file" {
  _make_key reg
  printf 'not a key\n' > "${_AUDIT_REGISTRY_DIR}/testhost.github.pub"
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/reg.pub")" mlkem768x25519-sha256 github
  [ "${output}" = "FAIL" ]
}

@test "userkey NONE kex without key" {
  run audit_userkey "" mlkem768x25519-sha256 github
  [ "${output}" = "NONE" ]
}

@test "userkey - when nothing negotiated" {
  run audit_userkey "" "" github
  [ "${output}" = "-" ]
}

@test "self-check passes" {
  run audit_self_check
  [ "${status}" -eq 0 ]
}

@test "self-check fails on corrupted transcript" {
  printf 'debug1: kex: algorithm: mlkem768x25519-sha256\ndebug1: kex: host key algorithm: rsa-sha2-512\n' > "${BATS_TEST_TMPDIR}/good.txt"
  _AUDIT_SELFCHECK_FILE="${BATS_TEST_TMPDIR}/good.txt"
  run audit_self_check
  [ "${status}" -eq 2 ]
}

@test "self-check fails on an empty transcript" {
  : > "${BATS_TEST_TMPDIR}/empty.txt"
  _AUDIT_SELFCHECK_FILE="${BATS_TEST_TMPDIR}/empty.txt"
  run audit_self_check
  [ "${status}" -eq 2 ]
}

@test "no bash 4 syntax" {
  ! command grep -nE 'declare -A|local -A|\$\{[A-Za-z_]+(,,|\^\^)\}' "${AUDIT}"
}

@test "executing the script runs main, sourcing does not" {
  run "${AUDIT}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *usage* ]]
}
