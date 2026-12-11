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
  [[ "${output}" == *$'accepted_type=ED25519\n'* ]]
  [[ "${output}" == *$'accepted_fp=SHA256:avf/DzMOh3k33nLXf48Y/3IEdDjGlUePd6mwdOTGQqg\n'* ]]
}

@test "parse github auth transcript is verified against the held key" {
  run audit_parse "${FIX}/mlkem-github-auth.txt"
  [[ "${output}" == *$'hostkey_state=verified\n'* ]]
}

@test "parse sntrup unknown host transcript" {
  run audit_parse "${FIX}/sntrup-unknown-host.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=sntrup761x25519-sha512@openssh.com\n'* ]]
  [[ "${output}" == *$'server_version=OpenSSH_9.6p1 Ubuntu-3ubuntu13.20\n'* ]]
  [[ "${output}" == *$'hostkey_state=unknown\n'* ]]
  [[ "${output}" == *$'accepted_type=\n'* ]]
  [[ "${output}" == *$'accepted_fp=\n'* ]]
}

@test "parse mismatch transcript" {
  run audit_parse "${FIX}/mismatch.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'hostkey_alg=rsa-sha2-512\n'* ]]
  [[ "${output}" == *$'hostkey_state=mismatch\n'* ]]
}

@test "parse rsa transcript is verified" {
  run audit_parse "${FIX}/rsa-hostkey.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'hostkey_alg=rsa-sha2-512\n'* ]]
  [[ "${output}" == *$'hostkey_state=verified\n'* ]]
}

@test "parse classical transcript is verified with an ed25519 key" {
  run audit_parse "${FIX}/classical.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_state=verified\n'* ]]
}

@test "parse refused kex transcript reports no negotiated kex" {
  run audit_parse "${FIX}/refused-kex.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_alg=\n'* ]]
}

@test "parse revoked transcript is failed, not unknown" {
  run audit_parse "${FIX}/revoked.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'hostkey_state=failed\n'* ]]
}

@test "parse empty transcript is unverified, never verified" {
  : > "${BATS_TEST_TMPDIR}/empty.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/empty.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_state=unverified\n'* ]]
}

@test "parse a host key with no verdict line is unverified" {
  tr -d '\r' < "${FIX}/classical.txt" | command grep -v 'is known and matches' > "${BATS_TEST_TMPDIR}/noverdict.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/noverdict.txt"
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [[ "${output}" == *$'hostkey_state=unverified\n'* ]]
}

@test "parse other host key verification failure is failed" {
  tr -d '\r' < "${FIX}/classical.txt" | command grep -v 'is known and matches' > "${BATS_TEST_TMPDIR}/failed.txt"
  printf 'Host key verification failed.\n' >> "${BATS_TEST_TMPDIR}/failed.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/failed.txt"
  [[ "${output}" == *$'hostkey_state=failed\n'* ]]
}

@test "parse missing file returns 1" {
  run audit_parse "${BATS_TEST_TMPDIR}/nonexistent.txt"
  [ "${status}" -eq 1 ]
}

@test "fixture mlkem-github-auth.txt keeps its CR bytes so the CR strip is exercised" {
  [ "$(tr -dc '\r' < "${FIX}/mlkem-github-auth.txt" | wc -c)" -gt 0 ]
}

@test "parse ignores a server banner that spoofs a kex line" {
  {
    sed -n 1,40p "${FIX}/classical.txt" | tr -d '\r'
    printf 'kex: algorithm: mlkem768x25519-sha256\n'
    printf 'host key algorithm: rsa-sha2-512\n'
    sed -n '41,$p' "${FIX}/classical.txt" | tr -d '\r'
  } > "${BATS_TEST_TMPDIR}/spoof.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/spoof.txt"
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [ "$(audit_kex curve25519-sha256)" = "FAIL" ]
}

@test "parse ignores a spoofed kex line before any client protocol-version line" {
  {
    printf 'debug1: kex: algorithm: mlkem768x25519-sha256\n'
    printf 'debug1: kex: host key algorithm: rsa-sha2-512\n'
  } > "${BATS_TEST_TMPDIR}/early.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/early.txt"
  [[ "${output}" == *$'kex=\n'* ]]
}

@test "parse drops an algorithm with unexpected characters" {
  tr -d '\r' < "${FIX}/classical.txt" | sed 's/kex: algorithm: curve25519-sha256/kex: algorithm: mlkem768x25519-sha256 evil/' > "${BATS_TEST_TMPDIR}/odd.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/odd.txt"
  [[ "${output}" == *$'kex=\n'* ]]
}

@test "parse drops a fingerprint of the right length with illegal characters" {
  tr -d '\r' < "${FIX}/mlkem-github-auth.txt" | sed 's|SHA256:avf[^ ]*|SHA256:!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!|' > "${BATS_TEST_TMPDIR}/badfp2.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/badfp2.txt"
  [[ "${output}" == *$'accepted_fp=\n'* ]]
}

@test "parse drops a malformed fingerprint" {
  tr -d '\r' < "${FIX}/mlkem-github-auth.txt" | sed 's/SHA256:avf[^ ]*/SHA256:short/' > "${BATS_TEST_TMPDIR}/badfp.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/badfp.txt"
  [[ "${output}" == *$'accepted_fp=\n'* ]]
}

@test "parse reads the offered host key algorithms from the peer proposal" {
  run audit_parse "${FIX}/classical.txt"
  [[ "${output}" == *$'offered_hostkeys=ssh-ed25519,ssh-ed25519'* ]]
}

# _spoof_lines prints banner text a malicious server could send after its real
# negotiation, with the CRLF endings of the rest of a transcript.
_spoof_lines() {
  printf 'debug1: Remote protocol version 2.0, remote software version OpenSSH_10.2\r\n'
  printf 'debug1: kex: algorithm: mlkem768x25519-sha256\r\n'
  printf 'debug1: kex: host key algorithm: rsa-sha2-512\r\n'
  printf "debug1: Host 'x' is known and matches the RSA host key.\r\n"
}

@test "parse ignores a banner that fakes a later hop" {
  { cat "${FIX}/classical.txt"; _spoof_lines; } > "${BATS_TEST_TMPDIR}/fakehop.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/fakehop.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [ "$(audit_kex curve25519-sha256)" = "FAIL" ]
  [ "$(audit_hostkey ssh-ed25519 verified)" = "FAIL" ]
}

@test "parse ignores a banner that repeats kex in the same hop" {
  {
    cat "${FIX}/classical.txt"
    printf 'debug1: kex: algorithm: mlkem768x25519-sha256\r\n'
    printf 'debug1: kex: host key algorithm: rsa-sha2-512\r\n'
    printf "debug1: Host 'x' is known and matches the RSA host key.\r\n"
    printf 'debug2: peer server KEXINIT proposal\r\ndebug2: host key algorithms: rsa-sha2-512\r\n'
  } > "${BATS_TEST_TMPDIR}/repeat.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/repeat.txt"
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [[ "${output}" == *$'offered_hostkeys=ssh-ed25519,ssh-ed25519'* ]]
}

@test "parse a spoofed verified line cannot rescue a hop that never verified" {
  {
    tr -d '\r' < "${FIX}/sntrup-unknown-host.txt"
    printf "debug1: Host 'x' is known and matches the ED25519 host key.\n"
  } > "${BATS_TEST_TMPDIR}/unk.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/unk.txt"
  [[ "${output}" == *$'hostkey_state=unknown\n'* ]]
}

@test "parse a spoofed proxy-command line after the first hop does not change the hop count" {
  { cat "${FIX}/classical.txt"; printf 'debug1: Executing proxy command: exec ssh -W x:22 y\r\n'; _spoof_lines; } > "${BATS_TEST_TMPDIR}/fakeproxy.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/fakeproxy.txt"
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
}

@test "parse proxyjump reads only the target hop" {
  run audit_parse "${FIX}/proxyjump.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [[ "${output}" == *$'hostkey_state=verified\n'* ]]
  [ "$(audit_kex curve25519-sha256)" = "FAIL" ]
}

@test "parse proxyjump where the target hop never started is unmeasured" {
  # keep everything before the second protocol-version line: only the jump host was reached
  awk '/^debug[0-9]+: Remote protocol version/ { n++ } n < 2' "${FIX}/proxyjump.txt" > "${BATS_TEST_TMPDIR}/jumponly.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/jumponly.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_alg=\n'* ]]
  [[ "${output}" == *$'accepted_fp=\n'* ]]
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
  run audit_hostkey rsa-sha2-512 verified
  [ "${output}" = "PASS" ]
  run audit_hostkey rsa-sha2-256 verified
  [ "${output}" = "PASS" ]
}

@test "hostkey FAIL ed25519" {
  run audit_hostkey ssh-ed25519 verified
  [ "${output}" = "FAIL" ]
}

@test "hostkey FAIL ssh-rsa and ecdsa" {
  run audit_hostkey ssh-rsa verified
  [ "${output}" = "FAIL" ]
  run audit_hostkey ecdsa-sha2-nistp256 verified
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

@test "hostkey FAIL when verification failed, even for an rsa algorithm" {
  run audit_hostkey rsa-sha2-512 failed
  [ "${output}" = "FAIL" ]
}

@test "hostkey UNMEASURED when no verdict line was read" {
  run audit_hostkey rsa-sha2-512 unverified
  [ "${output}" = "UNMEASURED" ]
}

@test "hostkey UNMEASURED for an unrecognised state" {
  run audit_hostkey rsa-sha2-512 bogus
  [ "${output}" = "UNMEASURED" ]
}

@test "hostkey - when no algorithm was negotiated" {
  run audit_hostkey "" unverified
  [ "${output}" = "-" ]
  run audit_hostkey "(no match)" unverified
  [ "${output}" = "-" ]
}

@test "userkey PASS registry match" {
  _make_key reg
  cp "${BATS_TEST_TMPDIR}/reg.pub" "${_AUDIT_REGISTRY_DIR}/testhost.github.pub"
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/reg.pub")" mlkem768x25519-sha256 github verified
  [ "${output}" = "PASS" ]
}

@test "userkey FAIL legacy key" {
  _make_key reg
  _make_key legacy
  cp "${BATS_TEST_TMPDIR}/reg.pub" "${_AUDIT_REGISTRY_DIR}/testhost.fleet.pub"
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/legacy.pub")" mlkem768x25519-sha256 fleet verified
  [ "${output}" = "FAIL" ]
}

@test "userkey FAIL missing registry file" {
  _make_key legacy
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/legacy.pub")" mlkem768x25519-sha256 github verified
  [ "${output}" = "FAIL" ]
}

@test "userkey FAIL unreadable registry file" {
  _make_key reg
  printf 'not a key\n' > "${_AUDIT_REGISTRY_DIR}/testhost.github.pub"
  run audit_userkey "$(_fp_of "${BATS_TEST_TMPDIR}/reg.pub")" mlkem768x25519-sha256 github verified
  [ "${output}" = "FAIL" ]
}

@test "userkey NONE kex without key" {
  run audit_userkey "" mlkem768x25519-sha256 github verified
  [ "${output}" = "NONE" ]
}

@test "userkey - when nothing negotiated" {
  run audit_userkey "" "" github unverified
  [ "${output}" = "-" ]
}

@test "userkey - when the host key was not verified, auth was never attempted" {
  run audit_userkey "" mlkem768x25519-sha256 github unknown
  [ "${output}" = "-" ]
  run audit_userkey "" mlkem768x25519-sha256 github mismatch
  [ "${output}" = "-" ]
  run audit_userkey "" mlkem768x25519-sha256 github failed
  [ "${output}" = "-" ]
}

@test "userkey - when no state is given" {
  run audit_userkey "" mlkem768x25519-sha256 github
  [ "${output}" = "-" ]
}

@test "registry default follows a symlinked script to the repo" {
  ln -s "${AUDIT}" "${BATS_TEST_TMPDIR}/linked-audit"
  run bash -c 'unset _AUDIT_REGISTRY_DIR; source "$1" && audit_registry_dir' _ "${BATS_TEST_TMPDIR}/linked-audit"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${REPO_ROOT}/bin/../keys/ssh" ]
}

@test "registry default survives a CDPATH holding a decoy bin directory" {
  mkdir -p "${BATS_TEST_TMPDIR}/decoy/bin"
  cd "${REPO_ROOT}"
  run env CDPATH="${BATS_TEST_TMPDIR}/decoy" bash -c 'unset _AUDIT_REGISTRY_DIR; source bin/ssh-crypto-audit && audit_registry_dir'
  [ "${status}" -eq 0 ]
  [[ "${output}" != *decoy* ]]
  [ "${output}" = "${REPO_ROOT}/bin/../keys/ssh" ]
}

@test "default host is hostname -s with a trailing -1 removed" {
  mkdir -p "${BATS_TEST_TMPDIR}/stub"
  printf '#!/usr/bin/env bash\nprintf "claude-1\\n"\n' > "${BATS_TEST_TMPDIR}/stub/hostname"
  chmod +x "${BATS_TEST_TMPDIR}/stub/hostname"
  unset _AUDIT_HOST
  PATH="${BATS_TEST_TMPDIR}/stub:${PATH}" run audit_host
  [ "${status}" -eq 0 ]
  [ "${output}" = "claude" ]
}

@test "default host keeps a name with no -1 suffix" {
  mkdir -p "${BATS_TEST_TMPDIR}/stub"
  printf '#!/usr/bin/env bash\nprintf "workstation\\n"\n' > "${BATS_TEST_TMPDIR}/stub/hostname"
  chmod +x "${BATS_TEST_TMPDIR}/stub/hostname"
  unset _AUDIT_HOST
  PATH="${BATS_TEST_TMPDIR}/stub:${PATH}" run audit_host
  [ "${output}" = "workstation" ]
}

@test "self-check passes" {
  run audit_self_check
  [ "${status}" -eq 0 ]
}

@test "self-check fails when the transcript negotiates a post-quantum kex and an rsa key" {
  printf 'debug1: Remote protocol version 2.0, remote software version X\ndebug1: kex: algorithm: mlkem768x25519-sha256\ndebug1: kex: host key algorithm: rsa-sha2-512\ndebug1: Host %s is known and matches the RSA host key.\n' "'h'" > "${BATS_TEST_TMPDIR}/good.txt"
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
