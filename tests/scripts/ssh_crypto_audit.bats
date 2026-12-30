#!/usr/bin/env bats

# bin/ssh-crypto-audit parses a saved `ssh -vvv` transcript and classifies each
# column. Fixtures under tests/fixtures/ssh-audit/ are client `-E` logs captured
# from real runs, except the forge-* files: adversarial logs from a fake server
# (forge-debug, forge-kexinit) or hand-derived from a named capture
# (forge-offered, forge-version-hides-mismatch). Each fixture's first line says
# which, with the command or source, client and date.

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

@test "parse ignores a spoofed kex line before any client protocol-version line" {
  {
    printf 'debug1: kex: algorithm: mlkem768x25519-sha256\n'
    printf 'debug1: kex: host key algorithm: rsa-sha2-512\n'
  } > "${BATS_TEST_TMPDIR}/early.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/early.txt"
  [[ "${output}" == *$'kex=\n'* ]]
}

@test "parse ignores kex lines that precede the client protocol-version line" {
  { printf 'debug1: kex: algorithm: mlkem768x25519-sha256\r\n'; cat "${FIX}/classical.txt"; } > "${BATS_TEST_TMPDIR}/pre.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/pre.txt"
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
}

@test "parse ignores a raw non-debug line that imitates a kex line" {
  awk '{ print } /^debug[0-9]+: Remote protocol version/ { printf "kex: algorithm: mlkem768x25519-sha256\r\nkex: host key algorithm: rsa-sha2-512\r\n" }' "${FIX}/classical.txt" > "${BATS_TEST_TMPDIR}/raw.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/raw.txt"
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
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
  [[ "${output}" == *$'offered_hostkeys=ssh-ed25519' ]]
}

# A line that appears twice in one log was forged (SSH2_MSG_DEBUG or a KEXINIT
# name-list with embedded newlines): the audit reads it as unmeasured.
_assert_unmeasured() {
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_alg=\n'* ]]
  [[ "${output}" == *$'accepted_fp=\n'* ]]
  [[ "${output}" == *$'hostkey_state=unverified\n'* ]]
}

@test "parse a repeated kex line is unmeasured" {
  { cat "${FIX}/classical.txt"; printf 'debug1: kex: algorithm: mlkem768x25519-sha256\r\n'; } > "${BATS_TEST_TMPDIR}/rep.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/rep.txt"
  _assert_unmeasured
}

@test "parse a repeated host key algorithm line is unmeasured" {
  { cat "${FIX}/classical.txt"; printf 'debug1: kex: host key algorithm: rsa-sha2-512\r\n'; } > "${BATS_TEST_TMPDIR}/rep.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/rep.txt"
  _assert_unmeasured
}

@test "parse a repeated verified line is unmeasured" {
  { cat "${FIX}/classical.txt"; printf "debug1: Host 'x' is known and matches the RSA host key.\r\n"; } > "${BATS_TEST_TMPDIR}/rep.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/rep.txt"
  _assert_unmeasured
}

@test "parse a repeated Authenticated line is unmeasured" {
  { cat "${FIX}/classical.txt"; printf 'Authenticated to x ([1.2.3.4]:22) using "publickey".\r\n'; } > "${BATS_TEST_TMPDIR}/rep.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/rep.txt"
  _assert_unmeasured
}

@test "parse a repeated line keeps a fail marker" {
  { cat "${FIX}/classical.txt"; printf 'debug1: kex: algorithm: mlkem768x25519-sha256\r\nHost key verification failed.\r\n'; } > "${BATS_TEST_TMPDIR}/rep.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/rep.txt"
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_state=failed\n'* ]]
}

@test "parse forge-kexinit fixture (newlines injected through a KEXINIT name-list) is unmeasured" {
  run audit_parse "${FIX}/forge-kexinit.txt"
  _assert_unmeasured
}

@test "parse forge-debug fixture (newlines injected through SSH2_MSG_DEBUG) is unmeasured" {
  run audit_parse "${FIX}/forge-debug.txt"
  _assert_unmeasured
}

@test "parse a forged version line cannot hide a host key mismatch" {
  run audit_parse "${FIX}/forge-version-hides-mismatch.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_state=mismatch\n'* ]]
}

@test "parse a forged host key algorithms line in the peer block empties offered_hostkeys" {
  run audit_parse "${FIX}/forge-offered.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'offered_hostkeys=' ]]
}

@test "parse reads the single peer-block offered list from a real rsa log" {
  run audit_parse "${FIX}/rsa-hostkey.txt"
  [[ "${output}" == *$'offered_hostkeys=rsa-sha2-512,rsa-sha2-256' ]]
}

@test "parse a second peer proposal block empties offered_hostkeys" {
  { cat "${FIX}/classical.txt"; printf 'debug2: peer server KEXINIT proposal\r\ndebug2: host key algorithms: rsa-sha2-512\r\n'; } > "${BATS_TEST_TMPDIR}/off.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/off.txt"
  [[ "${output}" == *$'offered_hostkeys=' ]]
}

@test "parse a forged second peer header empties offered_hostkeys" {
  # ADVERSARIAL: rsa-hostkey.txt (real client -E log) with a forged second peer proposal header injected before the genuine host key algorithms line
  awk '/^debug2: peer server KEXINIT proposal/ { print; print "debug2: peer server KEXINIT proposal"; next } { print }' "${FIX}/rsa-hostkey.txt" > "${BATS_TEST_TMPDIR}/forged-peer.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/forged-peer.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'offered_hostkeys=' ]]
}

@test "parse a forged second local header empties offered_hostkeys" {
  awk '/^debug2: local client KEXINIT proposal/ { print; print; next } { print }' "${FIX}/rsa-hostkey.txt" > "${BATS_TEST_TMPDIR}/forged-local.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/forged-local.txt"
  [[ "${output}" == *$'offered_hostkeys=' ]]
}

@test "parse a verified line without a negotiated host key algorithm is unverified" {
  tr -d '\r' < "${FIX}/classical.txt" | command grep -v 'kex: host key algorithm:' > "${BATS_TEST_TMPDIR}/nohk.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/nohk.txt"
  [[ "${output}" == *$'hostkey_state=unverified\n'* ]]
}

@test "parse a missing host key algorithm line does not hide a fail marker" {
  tr -d '\r' < "${FIX}/classical.txt" | command grep -v 'kex: host key algorithm:' > "${BATS_TEST_TMPDIR}/nohk2.txt"
  printf 'Host key verification failed.\n' >> "${BATS_TEST_TMPDIR}/nohk2.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/nohk2.txt"
  [[ "${output}" == *$'hostkey_state=failed\n'* ]]
}

@test "parse a spoofed verified line cannot rescue a hop that never verified" {
  {
    tr -d '\r' < "${FIX}/sntrup-unknown-host.txt"
    printf "debug1: Host 'x' is known and matches the ED25519 host key.\n"
  } > "${BATS_TEST_TMPDIR}/unk.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/unk.txt"
  [[ "${output}" == *$'hostkey_state=unknown\n'* ]]
}

# The audit reads the ssh client's own `-E <logfile>` debug log. A server's
# userauth banner is printed to stderr only, never to that log (measured on
# OpenSSH 10.2p1), so banner text cannot reach the parser; these tests pin the
# parser's own defences as well.

@test "parse banner-spoof fixture reads the real classical values" {
  run audit_parse "${FIX}/banner-spoof.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [[ "${output}" == *$'hostkey_state=verified\n'* ]]
  [[ "${output}" != *AAAAAAAAAAAAAAAA* ]]
}

@test "banner-spoof fixture log holds none of the banner text" {
  [ "$(command grep -c 'AAAAAAAAAAAAAAAAAAAA' "${FIX}/banner-spoof.txt")" -eq 0 ]
  [ "$(command grep -c '^debug[0-9]*: Remote protocol version' "${FIX}/banner-spoof.txt")" -eq 1 ]
}

@test "parse two protocol-version lines is unmeasured" {
  cat "${FIX}/classical.txt" "${FIX}/classical.txt" > "${BATS_TEST_TMPDIR}/twice.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/twice.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=\n'* ]]
  [[ "${output}" == *$'hostkey_alg=\n'* ]]
  [[ "${output}" == *$'accepted_fp=\n'* ]]
  [[ "${output}" == *$'hostkey_state=unverified\n'* ]]
}

@test "parse proxyjump log holds only the target hop" {
  [ "$(command grep -c '^debug[0-9]*: Remote protocol version' "${FIX}/proxyjump.txt")" -eq 1 ]
  run audit_parse "${FIX}/proxyjump.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'kex=curve25519-sha256\n'* ]]
  [[ "${output}" == *$'hostkey_alg=ssh-ed25519\n'* ]]
  [[ "${output}" == *$'hostkey_state=verified\n'* ]]
}

@test "parse a verified line followed by a verification failure is failed" {
  { cat "${FIX}/classical.txt"; printf 'Host key verification failed.\r\n'; } > "${BATS_TEST_TMPDIR}/vf.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/vf.txt"
  [[ "${output}" == *$'hostkey_state=failed\n'* ]]
}

@test "parse credits the key that authenticated, not the first one accepted" {
  run audit_parse "${FIX}/two-accepted-keys.txt"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'accepted_fp=SHA256:AeaWnYNBk/YbhZvg6SnkK5ZG0tvmg31Mv7T53e21ueM\n'* ]]
}

@test "parse an accepted key with no Authenticated line gives no key" {
  tr -d '\r' < "${FIX}/classical.txt" | command grep -v '^Authenticated to' > "${BATS_TEST_TMPDIR}/noauth.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/noauth.txt"
  [[ "${output}" == *$'accepted_fp=\n'* ]]
  run audit_userkey "" curve25519-sha256 github verified
  [ "${output}" = "NONE" ]
}

@test "parse drops a server version with control characters" {
  tr -d '\r' < "${FIX}/classical.txt" | sed 's/remote software version .*/remote software version A\tB/' > "${BATS_TEST_TMPDIR}/ver.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/ver.txt"
  [[ "${output}" == *$'server_version=\n'* ]]
}

@test "parse a host certificate verdict reads as unverified (fail closed)" {
  tr -d '\r' < "${FIX}/classical.txt" | sed 's/ED25519 host key\./ED25519 host certificate./' > "${BATS_TEST_TMPDIR}/cert.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/cert.txt"
  [[ "${output}" == *$'hostkey_state=unverified\n'* ]]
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

@test "default host keeps a -1 name that the identity table lists alone" {
  mkdir -p "${BATS_TEST_TMPDIR}/stub" "${BATS_TEST_TMPDIR}/repo/bin" "${BATS_TEST_TMPDIR}/repo/config"
  printf '#!/usr/bin/env bash\nprintf "solo-1\\n"\n' > "${BATS_TEST_TMPDIR}/stub/hostname"
  chmod +x "${BATS_TEST_TMPDIR}/stub/hostname"
  printf 'declare -A PROFILE_MAP=(\n  [solo-1]="mac_mini"\n)\n' > "${BATS_TEST_TMPDIR}/repo/config/profiles.sh"
  unset _AUDIT_HOST
  PATH="${BATS_TEST_TMPDIR}/stub:${PATH}" _AUDIT_SELF_DIR="${BATS_TEST_TMPDIR}/repo/bin" run audit_host
  [ "${status}" -eq 0 ]
  [ "${output}" = "solo-1" ]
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

@test "self-check fails on corrupted transcript: a post-quantum kex and an rsa key" {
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
  run "${AUDIT}" --help
  [ "${status}" -eq 0 ]
  [[ "${output}" == *usage* ]]
}

# ---- runner -----------------------------------------------------------------
# A stub at _SSH_BIN records argv, writes a chosen fixture to the path after -E,
# optionally prints to stderr, and exits with a chosen code. Probe connections
# (those with -o KexAlgorithms=) read MOCK_FIX_CURVE / MOCK_FIX_ECDH /
# MOCK_FIX_DH, falling back to MOCK_PROBE_FIXTURE, and exit MOCK_PROBE_RC.

_runner_setup() {
  export MOCK_ARGV_FILE="${BATS_TEST_TMPDIR}/argv"
  export PING_ARGV_FILE="${BATS_TEST_TMPDIR}/ping-argv"
  : > "${MOCK_ARGV_FILE}"
  cat > "${BATS_TEST_TMPDIR}/ssh-stub" << 'STUB'
#!/usr/bin/env bash
# -G (route resolution, never connects): argv goes to ${MOCK_ARGV_FILE}.g, so
# the connection log stays one line per connection. The answer comes from
# ${MOCK_G_DIR}/<host after --> or ${MOCK_G_DIR}/default (@HOST@ @PORT@ @USER@
# filled in, "#" lines dropped). A -o ProxyCommand= on the command line wins
# over any config ProxyJump, as on real ssh: the proxyjump line goes and a
# proxycommand line with that value appears. MOCK_G_SELFCHECK=keepjump leaves
# the proxyjump line in; =wrongcmd prints a different proxycommand; MOCK_G_RC
# makes -G fail. MOCK_G_SELFJUMP=1 adds a proxyjump line to any -G call that
# carries -o options (the self-check). -o HostName= replaces the hostname line
# (production never passes it; modelled so a regression shows in -G output);
# -l replaces the user line; a command-line ProxyJump or ProxyCommand (also
# "none") replaces the config's, as on real ssh.
isg=0; ghost=""; gport=22; guser=bruce; gpc=""; gpj=""; ghn=""; gprev=""; glu=0
for a in "$@"; do
  [ "${a}" = "-G" ] && isg=1
  [ "${gprev}" = "--" ] && ghost="${a}"
  [ "${gprev}" = "-p" ] && gport="${a}"
  [ "${gprev}" = "-l" ] && { guser="${a}"; glu=1; }
  case "${a}" in
    ProxyCommand=*) gpc="${a#ProxyCommand=}" ;;
    ProxyJump=*) gpj="${a#ProxyJump=}" ;;
    HostName=*) ghn="${a#HostName=}" ;;
  esac
  gprev="${a}"
done
if [ "${isg}" -eq 1 ]; then
  printf '%s\n' "$*" >> "${MOCK_ARGV_FILE}.g"
  [ -n "${MOCK_G_RC:-}" ] && exit "${MOCK_G_RC}"
  gf="${MOCK_G_DIR}/${ghost}"
  [ -f "${gf}" ] || gf="${MOCK_G_DIR}/default"
  gout="$(sed -e '/^#/d' -e "s/@HOST@/${ghost}/g" -e "s/@PORT@/${gport}/g" -e "s/@USER@/${guser}/g" "${gf}")"
  [ "${glu}" -eq 1 ] && gout="$(printf '%s\n' "${gout}" | sed "s/^user .*/user ${guser}/")"
  [ -n "${ghn}" ] && gout="$(printf '%s\n' "${gout}" | sed "s/^hostname .*/hostname ${ghn}/")"
  [ -n "${MOCK_G_BADHOST:-}" ] && [[ " $* " == *" -o "* ]] && gout="$(printf '%s\n' "${gout}" | sed "s/^hostname .*/hostname drifted.example/")"
  bare="$(printf '%s\n' "${gout}" | command grep -v '^proxy' || true)"
  if [ -n "${MOCK_G_SELFJUMP:-}" ] && [[ " $* " == *" -o "* ]]; then
    printf '%s\nproxyjump sneaky.example\n' "${bare}"
  elif [ -n "${gpc}" ] || [ -n "${gpj}" ]; then
    # a command-line ProxyCommand or ProxyJump is obtained first and wins
    case "${MOCK_G_SELFCHECK:-}" in
      keepjump) printf '%s\n' "${gout}" ;;
      wrongcmd) printf '%s\nproxycommand exec something-else\n' "${bare}" ;;
      *)
        printf '%s\n' "${bare}"
        if [ -n "${gpc}" ] && [ "${gpc}" != none ]; then printf 'proxycommand %s\n' "${gpc}"; fi
        ;;
    esac
  else
    printf '%s\n' "${gout}"
  fi
  exit 0
fi
printf '%s\n' "$*" >> "${MOCK_ARGV_FILE}"
if [ "$1" = "-V" ]; then
  echo "OpenSSH_mock" >&2
  exit 0
fi
if IFS= read -r -t 0.2 _leak; then
  : > "${MOCK_ARGV_FILE}.stdin-leak"
fi
[ -n "${MOCK_SLEEP:-}" ] && sleep "${MOCK_SLEEP}"
# MOCK_HOLD=<path>: the connection stays open until that file exists (about 20 s at most).
[ -n "${MOCK_HOLD:-}" ] && for _ in $(seq 1 200); do [ -e "${MOCK_HOLD}" ] && break; sleep 0.1; done
log=""
kexarg=""
prev=""
for a in "$@"; do
  [ "${prev}" = "-E" ] && log="${a}"
  case "${a}" in KexAlgorithms=*) kexarg="${a#KexAlgorithms=}" ;; esac
  prev="${a}"
done
if [ -n "${kexarg}" ]; then
  case "${kexarg}" in
    curve25519-sha256) fx="${MOCK_FIX_CURVE:-${MOCK_PROBE_FIXTURE}}" ;;
    ecdh-sha2-nistp256) fx="${MOCK_FIX_ECDH:-${MOCK_PROBE_FIXTURE}}" ;;
    *) fx="${MOCK_FIX_DH:-${MOCK_PROBE_FIXTURE}}" ;;
  esac
  rc="${MOCK_PROBE_RC:-255}"
else
  fx="${MOCK_MAIN_FIXTURE}"
  rc="${MOCK_MAIN_RC:-0}"
fi
[ -n "${log}" ] && cat "${fx}" > "${log}"
[ -n "${MOCK_STDERR:-}" ] && printf '%s\n' "${MOCK_STDERR}" >&2
exit "${rc}"
STUB
  cat > "${BATS_TEST_TMPDIR}/ping-stub" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${PING_ARGV_FILE}"
exit "${MOCK_PING_RC:-0}"
STUB
  chmod +x "${BATS_TEST_TMPDIR}/ssh-stub" "${BATS_TEST_TMPDIR}/ping-stub"
  _SSH_BIN="${BATS_TEST_TMPDIR}/ssh-stub"
  _PING_BIN="${BATS_TEST_TMPDIR}/ping-stub"
  _AUDIT_UNAME=Linux
  export MOCK_PROBE_FIXTURE="${FIX}/refused-kex.txt"
  export MOCK_MAIN_FIXTURE="${FIX}/classical.txt"
  export MOCK_G_DIR="${FIX}/g-direct"
  export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
  mkdir -p "${TMPDIR}"
  TARGETS="${BATS_TEST_TMPDIR}/targets"
}

# _pass_fixture builds an all-PASS main transcript from the real rsa log: its
# accepted key is rewritten to a throwaway registry key's fingerprint.
_pass_fixture() {
  local fp
  _make_key reg
  cp "${BATS_TEST_TMPDIR}/reg.pub" "${_AUDIT_REGISTRY_DIR}/testhost.fleet.pub"
  fp="$(_fp_of "${BATS_TEST_TMPDIR}/reg.pub")"
  sed "s|SHA256:UB8wxE/geH/R1DjtJvrEAbqAPEwvX8C45icxs2BB2v0|${fp}|g" "${FIX}/rsa-hostkey.txt" > "${BATS_TEST_TMPDIR}/pass.txt"
  export MOCK_MAIN_FIXTURE="${BATS_TEST_TMPDIR}/pass.txt"
}

_one_target() {
  printf '%s\n' "$1" > "${TARGETS}"
}

@test "runner prints client version first" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${lines[0]}" = "client: OpenSSH_mock" ]
}

@test "runner passes BatchMode StrictHostKeyChecking UpdateHostKeys" {
  _runner_setup
  _one_target 'h1 192.0.2.1 2222 bruce fleet kex'
  run main --targets "${TARGETS}"
  argv="$(command grep -v '^-V$' "${MOCK_ARGV_FILE}")"
  [[ "${argv}" == *"-vvv -E "* ]]
  [[ "${argv}" == *"-o BatchMode=yes"* ]]
  [[ "${argv}" == *"-o StrictHostKeyChecking=yes"* ]]
  [[ "${argv}" == *"-o UpdateHostKeys=no"* ]]
  [[ "${argv}" == *"-o ControlMaster=no"* ]]
  [[ "${argv}" == *"-o ControlPath=none"* ]]
  [[ "${argv}" == *"-o ConnectTimeout=5"* ]]
  [[ "${argv}" == *"-p 2222 -- bruce@192.0.2.1 exit"* ]]
}

@test "runner never writes known_hosts" {
  _runner_setup
  _pass_fixture
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey,refusal'
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  run main --targets "${TARGETS}"
  [ -z "$(find "${HOME}" -type f)" ]
  ! command grep -q 'UserKnownHostsFile' "${MOCK_ARGV_FILE}"
}

@test "runner passes -E and never parses stderr" {
  _runner_setup
  _pass_fixture
  MOCK_STDERR="$(cat "${MOCK_MAIN_FIXTURE}")"
  export MOCK_STDERR
  export MOCK_MAIN_FIXTURE="${FIX}/classical.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"KEX=FAIL"* ]]
}

@test "runner exit 0 all PASS" {
  _runner_setup
  _pass_fixture
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey,refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"h1 192.0.2.1 KEX=PASS HOSTKEY=PASS USERKEY=PASS REFUSES=PASS OpenSSH_10.2p1 Ubuntu-2ubuntu3.8"* ]]
}

@test "runner exit 1 on FAIL" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"KEX=FAIL HOSTKEY=FAIL"* ]]
}

@test "runner FAIL stands when ssh exits 255" {
  _runner_setup
  export MOCK_MAIN_RC=255
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
}

@test "runner unmeasured when ssh exits 255 with a PASS-shaped log" {
  _runner_setup
  _pass_fixture
  export MOCK_MAIN_RC=255
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"KEX=UNMEASURED HOSTKEY=UNMEASURED USERKEY=UNMEASURED"* ]]
}

@test "runner github-style exit 1 still completes" {
  _runner_setup
  _pass_fixture
  export MOCK_MAIN_RC=1
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey,refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"KEX=PASS HOSTKEY=PASS USERKEY=PASS REFUSES=PASS"* ]]
}

@test "runner unmeasured when ssh exits 124 with a PASS-shaped log" {
  _runner_setup
  _pass_fixture
  export MOCK_MAIN_RC=124
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"KEX=UNMEASURED HOSTKEY=UNMEASURED USERKEY=UNMEASURED"* ]]
}

@test "runner status 123 with an Authenticated line still completes" {
  _runner_setup
  _pass_fixture
  export MOCK_MAIN_RC=123
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
}

@test "runner status 1 without an Authenticated line is not completed" {
  _runner_setup
  _pass_fixture
  command grep -v '^Authenticated to ' "${MOCK_MAIN_FIXTURE}" > "${BATS_TEST_TMPDIR}/noauth.txt"
  export MOCK_MAIN_FIXTURE="${BATS_TEST_TMPDIR}/noauth.txt"
  export MOCK_MAIN_RC=1
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"KEX=UNMEASURED HOSTKEY=UNMEASURED"* ]]
}

@test "runner status 0 with a repeated Authenticated line is not completed" {
  _runner_setup
  _pass_fixture
  { cat "${MOCK_MAIN_FIXTURE}"; command grep '^Authenticated to ' "${MOCK_MAIN_FIXTURE}"; } > "${BATS_TEST_TMPDIR}/twoauth.txt"
  export MOCK_MAIN_FIXTURE="${BATS_TEST_TMPDIR}/twoauth.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "runner refusal FAIL with an uncompleted main connection still exits 2" {
  _runner_setup
  _pass_fixture
  export MOCK_MAIN_RC=255
  export MOCK_PROBE_FIXTURE="${FIX}/classical.txt"
  export MOCK_PROBE_RC=0
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"REFUSES=FAIL"* ]]
}

@test "runner refusal FAIL with an unknown main host key exits 2" {
  _runner_setup
  export MOCK_MAIN_FIXTURE="${FIX}/sntrup-unknown-host.txt"
  export MOCK_PROBE_FIXTURE="${FIX}/classical.txt"
  export MOCK_PROBE_RC=0
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"REFUSES=FAIL"* ]]
}

@test "runner refusal FAIL with no kex line in the main log exits 2" {
  _runner_setup
  export MOCK_MAIN_FIXTURE="${FIX}/refused-kex.txt"
  export MOCK_PROBE_FIXTURE="${FIX}/classical.txt"
  export MOCK_PROBE_RC=0
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "runner check rejects unknown, empty and malformed tokens" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  for bad in 'kex,hostkeys' '' 'kex,' ',kex' 'kex,,hostkey'; do
    run main --targets "${TARGETS}" --check "${bad}"
    [ "${status}" -eq 2 ]
  done
}

@test "runner check rejects a space or newline inside the list" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey'
  run main --targets "${TARGETS}" --check "kex hostkey,userkey"
  [ "${status}" -eq 2 ]
  run main --targets "${TARGETS}" --check $'userkey,kex\nhostkey'
  [ "${status}" -eq 2 ]
}

@test "runner only rejects a space or newline in a label list" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}" --only "h1 h1"
  [ "${status}" -eq 2 ]
  run main --targets "${TARGETS}" --only $'h1\nh1'
  [ "${status}" -eq 2 ]
}

@test "runner only rejects an empty value" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}" --only ""
  [ "${status}" -eq 2 ]
}

@test "runner refusal probe that exits 1 with the refusal line is not a PASS" {
  _runner_setup
  _pass_fixture
  export MOCK_PROBE_RC=1
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "row flags treat an unexpected column value as unmeasured" {
  _AUDIT_UNMEASURED=0
  _AUDIT_FAILED=0
  audit_row_flags $'h\tn\tPASS\tn/a\tWEIRD\tPASS\t-'
  [ "${_AUDIT_UNMEASURED}" -eq 1 ]
  [ "${_AUDIT_FAILED}" -eq 0 ]
}

@test "runner passes keepalive options to every connection" {
  _runner_setup
  _pass_fixture
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,refusal'
  run main --targets "${TARGETS}"
  [ "$(command grep -c -- '-o ServerAliveInterval=5 -o ServerAliveCountMax=2' "${MOCK_ARGV_FILE}")" -eq 4 ]
}

@test "runner gives ssh no stdin" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}" <<< "leaked"
  [ ! -e "${MOCK_ARGV_FILE}.stdin-leak" ]
}

@test "runner rejects duplicate labels naming both lines" {
  _runner_setup
  printf 'h1 192.0.2.1 22 bruce fleet kex\n\nh1 192.0.2.2 22 bruce fleet kex\n' > "${TARGETS}"
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"lines 1 and 3"* ]]
}

@test "runner HUP leaves no temp directory" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  # The connection is held open until the signal is sent: with a fixed 1 s connection a loaded
  # runner signalled an audit that had already finished.
  export MOCK_HOLD="${BATS_TEST_TMPDIR}/release"
  _SSH_BIN="${_SSH_BIN}" _PING_BIN="${_PING_BIN}" _AUDIT_UNAME=Linux \
    "${AUDIT}" --targets "${TARGETS}" > /dev/null 2>&1 < /dev/null &
  local pid=$! n=0
  while [ "${n}" -lt 150 ] && ! command grep -q -- '-vvv' "${MOCK_ARGV_FILE}"; do
    sleep 0.1
    n=$((n + 1))
  done
  pkill -HUP -P "${pid}"
  touch "${MOCK_HOLD}"
  local rc=0
  wait "${pid}" || rc=$?
  [ "${rc}" -eq 129 ]
  [ -z "$(ls -A "${TMPDIR}")" ]
}

@test "parse authenticated is 1 only for one Authenticated line" {
  run audit_parse "${FIX}/rsa-hostkey.txt"
  [[ "${output}" == *$'authenticated=1\n'* ]]
  run audit_parse "${FIX}/sntrup-unknown-host.txt"
  [[ "${output}" == *$'authenticated=0\n'* ]]
  { cat "${FIX}/rsa-hostkey.txt"; command grep '^Authenticated to ' "${FIX}/rsa-hostkey.txt"; } > "${BATS_TEST_TMPDIR}/two.txt"
  run audit_parse "${BATS_TEST_TMPDIR}/two.txt"
  [[ "${output}" == *$'authenticated=0\n'* ]]
}

@test "refused-port fixture holds Connection refused for audit_refused" {
  _runner_setup
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  audit_load_targets "${TARGETS}"
  _refused_log
  mkdir -p "${BATS_TEST_TMPDIR}/rt"
  run audit_refused 0 "${BATS_TEST_TMPDIR}/rt"
  [ "${output}" = "PASS" ]
}

@test "runner unmeasured when no kex line" {
  _runner_setup
  export MOCK_MAIN_FIXTURE="${FIX}/refused-kex.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "runner no kex line is unmeasured even when only hostkey is requested" {
  # The hostkey column alone can read PASS on a completed log missing its kex
  # line; only the force-<i> marker makes the target unmeasured.
  _runner_setup
  _pass_fixture
  grep -v 'kex: algorithm: ' "${MOCK_MAIN_FIXTURE}" > "${BATS_TEST_TMPDIR}/nokex.txt"
  export MOCK_MAIN_FIXTURE="${BATS_TEST_TMPDIR}/nokex.txt"
  export MOCK_MAIN_RC=0
  _one_target 'h1 192.0.2.1 22 bruce fleet hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"HOSTKEY=PASS"* ]]
}

@test "runner unknown host exits 2 with UNKNOWN shown" {
  _runner_setup
  export MOCK_MAIN_FIXTURE="${FIX}/sntrup-unknown-host.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"KEX=UNMEASURED HOSTKEY=UNKNOWN USERKEY=-"* ]]
}

@test "runner mismatch exits 1" {
  _runner_setup
  export MOCK_MAIN_FIXTURE="${FIX}/mismatch.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"HOSTKEY=MISMATCH"* ]]
}

@test "runner userkey FAIL on missing registry file exits 1" {
  _runner_setup
  _pass_fixture
  rm -f "${_AUDIT_REGISTRY_DIR}/testhost.fleet.pub"
  _one_target 'h1 192.0.2.1 22 bruce fleet userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"USERKEY=FAIL"* ]]
}

@test "runner userkey uses the purpose from the target line" {
  _runner_setup
  _pass_fixture
  mv "${_AUDIT_REGISTRY_DIR}/testhost.fleet.pub" "${_AUDIT_REGISTRY_DIR}/testhost.github.pub"
  _one_target 'gh 192.0.2.1 22 git github userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"USERKEY=PASS"* ]]
}

@test "runner refusal PASS when all three refused" {
  _runner_setup
  _pass_fixture
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"REFUSES=PASS"* ]]
  for alg in curve25519-sha256 ecdh-sha2-nistp256 diffie-hellman-group14-sha256; do
    command grep -q -- "-o KexAlgorithms=${alg} " "${MOCK_ARGV_FILE}"
  done
}

@test "runner refusal FAIL when one negotiates" {
  _runner_setup
  _pass_fixture
  export MOCK_FIX_ECDH="${FIX}/classical.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"REFUSES=FAIL"* ]]
}

@test "runner refusal unmeasured exits 2" {
  _runner_setup
  _pass_fixture
  printf 'debug1: Connecting to 192.0.2.1\n' > "${BATS_TEST_TMPDIR}/noise.txt"
  export MOCK_FIX_DH="${BATS_TEST_TMPDIR}/noise.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"REFUSES=UNMEASURED"* ]]
}

@test "runner refusal PASS needs a completed main connection and verified" {
  _runner_setup
  _pass_fixture
  export MOCK_MAIN_RC=255
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"REFUSES=UNMEASURED"* ]]
  export MOCK_MAIN_RC=0
  export MOCK_MAIN_FIXTURE="${FIX}/sntrup-unknown-host.txt"
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"REFUSES=UNMEASURED"* ]]
}

@test "runner refusal probe that completes is not a PASS" {
  _runner_setup
  _pass_fixture
  export MOCK_PROBE_RC=0
  _one_target 'h1 192.0.2.1 22 bruce fleet refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

_refused_log() {
  export MOCK_MAIN_FIXTURE="${FIX}/refused-port.txt"
  export MOCK_MAIN_RC=255
}

@test "runner refused PASS on Connection refused and ping" {
  _runner_setup
  _refused_log
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"syn 192.0.2.9 KEX=n/a HOSTKEY=n/a USERKEY=n/a REFUSES=PASS"* ]]
  [ "$(cat "${PING_ARGV_FILE}")" = "-c 1 -W 2 192.0.2.9" ]
}

@test "runner refused timeout exits 2" {
  _runner_setup
  printf 'debug1: Connecting to 192.0.2.9 [192.0.2.9] port 22.\nssh: connect to host 192.0.2.9 port 22: Connection timed out\n' > "${BATS_TEST_TMPDIR}/timeout.txt"
  export MOCK_MAIN_FIXTURE="${BATS_TEST_TMPDIR}/timeout.txt"
  export MOCK_MAIN_RC=255
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "runner refused with an unanswered ping exits 2" {
  _runner_setup
  _refused_log
  export MOCK_PING_RC=1
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "runner refused target that accepts a connection FAIL exits 1" {
  _runner_setup
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
}

@test "runner ping flags Darwin" {
  _runner_setup
  _refused_log
  _AUDIT_UNAME=Darwin
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${PING_ARGV_FILE}")" = "-c 1 -t 2 192.0.2.9" ]
}

@test "runner unknown only label exits 2" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}" --only h1,nosuch
  [ "${status}" -eq 2 ]
}

@test "runner only limits the selected targets" {
  _runner_setup
  printf 'h1 192.0.2.1 22 bruce fleet kex\nh2 192.0.2.2 22 bruce fleet kex\n' > "${TARGETS}"
  run main --targets "${TARGETS}" --only h2
  [[ "${output}" == *"h2 192.0.2.2"* ]]
  [[ "${output}" != *"h1 192.0.2.1"* ]]
}

@test "runner check limits the columns" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}" --check kex
  [[ "${output}" == *"KEX=FAIL HOSTKEY=n/a"* ]]
}

@test "runner zero checks exits 2" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}" --check refusal
  [ "${status}" -eq 2 ]
}

@test "runner malformed line exits 2 naming the line" {
  _runner_setup
  printf '# comment\n\nh1 192.0.2.1 22 bruce fleet kex\nbroken line\n' > "${TARGETS}"
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *":4:"* ]]
}

@test "runner rejects an unknown column, a bad purpose and an option-like host" {
  _runner_setup
  for line in 'h1 192.0.2.1 0 bruce fleet kex' 'h1 192.0.2.1 65536 bruce fleet kex' 'h1 192.0.2.1 99999 bruce fleet kex' 'h1 192.0.2.1 22 bruce fleet kex,bogus' 'h1 192.0.2.1 22 bruce other kex' 'h1 192.0.2.1 22 bruce fleet kex extra'; do
    _one_target "${line}"
    run main --targets "${TARGETS}"
    [ "${status}" -eq 2 ]
  done
}

@test "runner rejects an equals sign in the host and user fields by charset" {
  _runner_setup
  for line in 'h1 192.0.2.1 22 x=y fleet kex' 'h1 a=b 22 bruce fleet kex'; do
    _one_target "${line}"
    run main --targets "${TARGETS}"
    [ "${status}" -eq 2 ]
  done
}

@test "runner rejects a leading dash in the host and user fields" {
  _runner_setup
  for line in 'h1 -evil 22 bruce fleet kex' 'h1 192.0.2.1 22 -evil fleet kex'; do
    _one_target "${line}"
    run main --targets "${TARGETS}"
    [ "${status}" -eq 2 ]
  done
}

@test "runner reads a last target line with no trailing newline" {
  _runner_setup
  printf 'h1 192.0.2.1 22 bruce fleet kex\nh2 192.0.2.2 22 bruce fleet kex' > "${TARGETS}"
  run main --targets "${TARGETS}"
  [[ "${output}" == *"h2 192.0.2.2 KEX=FAIL"* ]]
}

@test "runner reads a CRLF target file" {
  _runner_setup
  printf '# comment\r\nh1 192.0.2.1 22 bruce fleet kex\r\n' > "${TARGETS}"
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"h1 192.0.2.1 KEX=FAIL"* ]]
}

@test "runner refused on an unsupported OS is unmeasured and never pings" {
  _runner_setup
  _refused_log
  _AUDIT_UNAME=FreeBSD
  _one_target 'syn 192.0.2.9 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"REFUSES=UNMEASURED"* ]]
  [ ! -e "${PING_ARGV_FILE}" ]
}

@test "runner hostkey-only check on an unknown host key exits 1" {
  _runner_setup
  export MOCK_MAIN_FIXTURE="${FIX}/sntrup-unknown-host.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey,userkey'
  run main --targets "${TARGETS}" --check hostkey
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"HOSTKEY=UNKNOWN"* ]]
}

@test "runner userkey NONE when a completed log has no accepted key" {
  # derived from rsa-hostkey.txt with its Server accepts key lines removed
  _runner_setup
  command grep -v 'Server accepts key' "${FIX}/rsa-hostkey.txt" > "${BATS_TEST_TMPDIR}/nokey.txt"
  export MOCK_MAIN_FIXTURE="${BATS_TEST_TMPDIR}/nokey.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet userkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"USERKEY=NONE"* ]]
}

@test "runner option without a value exits 2 and does not hang" {
  for opt in --targets --only --check; do
    run timeout 5 "${AUDIT}" "${opt}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *usage* ]]
  done
}

@test "self-check heredoc lines each occur once in classical.txt" {
  local n=0 line
  while IFS= read -r line; do
    n=$((n + 1))
    [ "$(tr -d '\r' < "${FIX}/classical.txt" | command grep -cxF -- "${line}")" -eq 1 ]
  done < <(_audit_selfcheck_text)
  [ "${n}" -eq 4 ]
}

@test "self-check fails on a classical kex with a verified rsa host key" {
  # derived from classical.txt: host key swapped to rsa-sha2-512 (kex FAIL, hostkey PASS)
  tr -d '\r' < "${FIX}/classical.txt" \
    | sed -e 's/^debug1: kex: host key algorithm: ssh-ed25519/debug1: kex: host key algorithm: rsa-sha2-512/' \
      -e 's/matches the ED25519 host key/matches the RSA host key/' > "${BATS_TEST_TMPDIR}/half-a.txt"
  _AUDIT_SELFCHECK_FILE="${BATS_TEST_TMPDIR}/half-a.txt"
  run audit_self_check
  [ "${status}" -eq 2 ]
}

@test "self-check fails on a post-quantum kex with a verified ed25519 host key" {
  # derived from classical.txt: kex swapped to mlkem768x25519-sha256 (kex PASS, hostkey FAIL)
  tr -d '\r' < "${FIX}/classical.txt" \
    | sed -e 's/^debug1: kex: algorithm: curve25519-sha256/debug1: kex: algorithm: mlkem768x25519-sha256/' > "${BATS_TEST_TMPDIR}/half-b.txt"
  _AUDIT_SELFCHECK_FILE="${BATS_TEST_TMPDIR}/half-b.txt"
  run audit_self_check
  [ "${status}" -eq 2 ]
}

@test "runner missing target file exits 2" {
  _runner_setup
  run main --targets "${BATS_TEST_TMPDIR}/absent"
  [ "${status}" -eq 2 ]
}

@test "runner self-check failure exits 2" {
  _runner_setup
  : > "${BATS_TEST_TMPDIR}/empty.txt"
  _AUDIT_SELFCHECK_FILE="${BATS_TEST_TMPDIR}/empty.txt"
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
}

@test "runner unknown option exits 2" {
  _runner_setup
  run main --nonsense
  [ "${status}" -eq 2 ]
}

@test "runner tsv has tabs" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}" --tsv
  [[ "${lines[1]}" == "h1"$'\t'"192.0.2.1"$'\t'"FAIL"$'\t'"FAIL"$'\t'"n/a"$'\t'"n/a"$'\t'"OpenSSH_10.2p1 Ubuntu-2ubuntu3.8" ]]
}

@test "runner removes its temp directory" {
  _runner_setup
  _pass_fixture
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,refusal'
  run main --targets "${TARGETS}"
  [ -z "$(ls -A "${TMPDIR}")" ]
}

@test "example target file parses and the live file is ignored" {
  audit_load_targets "${REPO_ROOT}/config/ssh-audit-targets.example"
  [ "${#T_LABEL[@]}" -ge 3 ]
  git -C "${REPO_ROOT}" check-ignore -q config/ssh-audit-targets
}

# ---- ProxyJump hardening (bug-scan F1) --------------------------------------
# OpenSSH starts every jump hop as its own `ssh -l u -p p -W '[%h]:%p' jump` and
# forwards none of the audit's -o options, so the audit builds a ProxyCommand
# of its own and passes it on every connection. The ssh stub answers -G from
# ${MOCK_G_DIR}; a -G call is logged to ${MOCK_ARGV_FILE}.g, never to the
# connection log.

_HARD_OPTS="-o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o CheckHostIP=no -o ControlMaster=no -o ControlPath=none -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 -o ClearAllForwardings=yes -o PermitLocalCommand=no"

# _g_write <dir> <name> <proxyjump|none> [hostname] [port]: one stub -G answer.
_g_write() {
  mkdir -p "$1"
  {
    printf 'user bruce\nhostname %s\nport %s\n' "${4:-$2}" "${5:-22}"
    if [[ "$3" != "none" ]]; then printf 'proxyjump %s\n' "$3"; fi
  } > "$1/$2"
}

# _sq <value>: the value with each ' written '\'' (sed, so it reads the same on
# every bash; bash's own ${v//\'/...} quotes differently on 3.2 and 5). It is
# deliberately not the script's audit_sh_word, so the oracle stays independent.
_sq() {
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
}

# _connections prints the connection lines of the stub's argv log (not -V, not -G).
_connections() {
  command grep -- '-vvv' "${MOCK_ARGV_FILE}" || true
}

@test "proxyjump one hop: main and every refusal probe carry the hardened ProxyCommand" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${FIX}/g-onehop"
  _one_target 't1 t1.example 22 bruce fleet kex,hostkey,userkey,refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  want="${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -l bruce -p 22 -W '[t1.example]:22' -- jump1.example"
  [ "$(_connections | wc -l)" -eq 4 ]
  [ "$(_connections | command grep -cF -- "-o ProxyCommand=${want} ")" -eq 4 ]
  # the config's own ProxyJump is what the override replaces. Match -J as a
  # whole argv word: each line carries the stub path under BATS_TEST_TMPDIR,
  # whose random bats-run-XXXXXX name can itself contain "-J".
  [ "$(_connections | command grep -cE -- '(^| )-J( |$)')" -eq 0 ]
}

@test "proxyjump two hops: nested ProxyCommand reaches the second jump through the first" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${FIX}/g-twohop"
  _one_target 't2 t2.example 22 bruce fleet kex,refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  inner="${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -l bruce -p 22 -W '[192.0.2.11]:2200' -- jump1.example"
  inner_q="$(_sq "${inner}")"
  want="${_SSH_BIN} ${_HARD_OPTS} -o 'ProxyCommand=${inner_q}' -l bruce -p 2200 -W '[t2.example]:22' -- jump2.example"
  [ "$(_connections | wc -l)" -eq 4 ]
  [ "$(_connections | command grep -cF -- "-o ProxyCommand=${want} ")" -eq 4 ]
}

@test "proxyjump hop with its own ProxyJump recurses and keeps a ProxyCommand-only hop untouched" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _g_write "${MOCK_G_DIR}" t3.example jump1.example
  _g_write "${MOCK_G_DIR}" jump1.example jump0.example 192.0.2.10 22
  _g_write "${MOCK_G_DIR}" jump0.example none 192.0.2.9 22
  _one_target 't3 t3.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  inner="${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -o ProxyCommand=none -l bruce -p 22 -W '[192.0.2.10]:22' -- jump0.example"
  inner_q="$(_sq "${inner}")"
  want="${_SSH_BIN} ${_HARD_OPTS} -o 'ProxyCommand=${inner_q}' -l bruce -p 22 -W '[t3.example]:22' -- jump1.example"
  [ "$(_connections | command grep -cF -- "-o ProxyCommand=${want} ")" -eq 1 ]
}

@test "proxyjump hop with a user and a port forwards them as -l and -p before -W" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _g_write "${MOCK_G_DIR}" t4.example 'ops@jump1.example:2222'
  _g_write "${MOCK_G_DIR}" jump1.example none 192.0.2.10 2222
  _one_target 't4 t4.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  want="${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -o ProxyCommand=none -l ops -p 2222 -W '[t4.example]:22' -- jump1.example"
  [ "$(_connections | command grep -cF -- "-o ProxyCommand=${want} ")" -eq 1 ]
  command grep -qF -- '-G -l ops -p 2222 -- jump1.example' "${MOCK_ARGV_FILE}.g"
}

@test "proxyjump route resolves the target with -G -p -l before any connection" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${FIX}/g-onehop"
  _one_target 't1 t1.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "$(sed -n 1p "${MOCK_ARGV_FILE}.g")" = "-G -p 22 -l bruce -- t1.example" ]
}

@test "proxyjump route is reported as via= in the text row and the tsv row" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${FIX}/g-twohop"
  _one_target 't2 t2.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [[ "${output}" == *"t2 t2.example KEX=PASS"*" via=jump1.example,jump2.example" ]]
  run main --targets "${TARGETS}" --tsv
  last="$(printf '%s\n' "${output}" | tail -n 1)"
  [ "$(printf '%s' "${last}" | awk -F'\t' '{print NF}')" -eq 8 ]
  [ "$(printf '%s' "${last}" | awk -F'\t' '{print $8}')" = "via=jump1.example,jump2.example" ]
}

@test "proxyjump self-check that still sees the config ProxyJump is unmeasured and never connects" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${FIX}/g-onehop" MOCK_G_SELFCHECK=keepjump
  _one_target 't1 t1.example 22 bruce fleet kex,refusal'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
  [[ "${output}" == *"t1 t1.example KEX=UNMEASURED"* ]]
}

@test "proxyjump self-check that reads a different ProxyCommand is unmeasured and never connects" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${FIX}/g-onehop" MOCK_G_SELFCHECK=wrongcmd
  _one_target 't1 t1.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
}

@test "route resolution failure from -G is unmeasured and never connects" {
  _runner_setup
  _pass_fixture
  export MOCK_G_RC=1
  _one_target 'h1 192.0.2.1 22 bruce fleet kex,hostkey'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
  [[ "${output}" == *"KEX=UNMEASURED HOSTKEY=UNMEASURED"* ]]
}

@test "refused target with a proxyjump route is also hardened" {
  _runner_setup
  export MOCK_G_DIR="${FIX}/g-onehop"
  _one_target 't1 t1.example 22 bruce fleet refused'
  run main --targets "${TARGETS}"
  want="${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -l bruce -p 22 -W '[t1.example]:22' -- jump1.example"
  [ "$(_connections | command grep -cF -- "-o ProxyCommand=${want} ")" -eq 1 ]
}

@test "proxyjump specs outside the charset are refused by the parser, not by a failed -G" {
  _runner_setup
  _pass_fixture
  cd "${BATS_TEST_TMPDIR}"
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _one_target 't5 t5.example 22 bruce fleet kex'
  for spec in 'ssh://jump1.example' 'jump1.example;id' '-oProxyCommand=x' 'u@jump1.example:99999x' 'jump%h' 'a@@b' 'jump1.example,' 'a@b@c' '[::1]:22' 'jump1.example:1:2' 'j.example;touch${IFS}PWNED' 'j.example$(touch${IFS}PWNED)'; do
    rm -rf "${MOCK_G_DIR}"
    # every host a spec could name has a valid -G answer, so only the parser can refuse
    mkdir -p "${MOCK_G_DIR}"
    printf 'user bruce\nhostname 192.0.2.99\nport 22\n' > "${MOCK_G_DIR}/default"
    _g_write "${MOCK_G_DIR}" t5.example "${spec}"
    : > "${MOCK_ARGV_FILE}"
    run main --targets "${TARGETS}"
    [ "${status}" -eq 2 ] || { echo "spec ${spec}: status ${status}"; return 1; }
    [ -z "$(_connections)" ] || { echo "spec ${spec}: connected"; return 1; }
    [[ "${output}" == *"KEX=UNMEASURED"* ]] || { echo "spec ${spec}: ${output}"; return 1; }
    [[ "${output}" == *"(proxyjump-spec)"* ]] || { echo "spec ${spec}: ${output}"; return 1; }
    [[ "${output}" != *route-resolve* ]] || { echo "spec ${spec}: ${output}"; return 1; }
  done
  [ -z "$(find "${BATS_TEST_TMPDIR}" -name PWNED)" ]
}

# With the parser neutered (a regressed validator), the hop host must still
# reach the shell as one literal word: run the built route as ssh would.
_neuter_jump_parse() {
  audit_jump_parse() {
    _J_USER=""
    _J_PORT=""
    _J_HOST="$1"
  }
}

@test "defence in depth: a jump host with shell metacharacters runs nothing even if the parser regresses" {
  _runner_setup
  _neuter_jump_parse
  cd "${BATS_TEST_TMPDIR}"
  mkdir -p g
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  # $() expands before ssh's `exec`, so this payload runs if the word is unquoted
  evil='j.example$(touch${IFS}PWNED)'
  _g_write "${MOCK_G_DIR}" t10.example "${evil}"
  printf 'user bruce\nhostname 192.0.2.77\nport 22\n' > "${MOCK_G_DIR}/${evil}"
  cat > "${BATS_TEST_TMPDIR}/hop-ssh" << 'HOP'
#!/usr/bin/env bash
for a in "$@"; do
  if [ "${a}" = "-G" ]; then exec "${RUNNER_STUB}" "$@"; fi
done
printf '%s\n' "$*" >> "${HOP_LOG}"
exit 0
HOP
  chmod +x "${BATS_TEST_TMPDIR}/hop-ssh"
  export RUNNER_STUB="${_SSH_BIN}" HOP_LOG="${BATS_TEST_TMPDIR}/hops"
  : > "${HOP_LOG}"
  _SSH_BIN="${BATS_TEST_TMPDIR}/hop-ssh"
  printf 't10 t10.example 22 bruce fleet kex\n' > "${TARGETS}"
  audit_load_targets "${TARGETS}"
  audit_route_prepare 0
  /bin/sh -c "exec ${_AUDIT_ROUTE}"
  [ -z "$(find "${BATS_TEST_TMPDIR}" -name PWNED)" ]
  [[ "$(cat "${HOP_LOG}")" == *" -- j.example\$(touch\${IFS}PWNED)" ]]
}

@test "an ssh path containing a percent sign reaches the percent guard: unmeasured, exit 2, no connection" {
  _runner_setup
  _pass_fixture
  mkdir -p "${BATS_TEST_TMPDIR}/100%"
  cp "${_SSH_BIN}" "${BATS_TEST_TMPDIR}/100%/ssh-stub"
  _SSH_BIN="${BATS_TEST_TMPDIR}/100%/ssh-stub"
  export MOCK_G_DIR="${FIX}/g-onehop"
  _one_target 't1 t1.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
  [[ "${output}" == *"route-percent"* ]]
}

@test "proxyjump chain of five hops hits the depth cap and four hops is the limit" {
  _runner_setup
  _pass_fixture
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _g_write "${MOCK_G_DIR}" t6.example j1.example
  _g_write "${MOCK_G_DIR}" j1.example j2.example
  _g_write "${MOCK_G_DIR}" j2.example j3.example
  _g_write "${MOCK_G_DIR}" j3.example j4.example
  _g_write "${MOCK_G_DIR}" j4.example j5.example
  _g_write "${MOCK_G_DIR}" j5.example none
  _one_target 't6 t6.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
  [[ "${output}" == *"proxyjump-depth"* ]]
  _g_write "${MOCK_G_DIR}" j4.example none
  run main --targets "${TARGETS}"
  [ "${status}" -eq 0 ]
  [ "$(_connections | wc -l)" -eq 1 ]
}

@test "proxyjump loop in the config ends at the depth cap" {
  _runner_setup
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _g_write "${MOCK_G_DIR}" t7.example j1.example
  _g_write "${MOCK_G_DIR}" j1.example j1.example
  _one_target 't7 t7.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"proxyjump-depth"* ]]
}

@test "direct target: no ProxyCommand, the extra hardening options, a -G self-check" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  conn="$(_connections)"
  [[ "${conn}" != *ProxyCommand=*ssh-stub* ]]
  [[ "${conn}" == *"-o ProxyJump=none -o ProxyCommand=none"* ]]
  [[ "${conn}" != *"HostName="* ]]
  [[ "${conn}" == *"-o CheckHostIP=no"* ]]
  [[ "${conn}" == *"-o ClearAllForwardings=yes"* ]]
  [[ "${conn}" == *"-o PermitLocalCommand=no"* ]]
  [[ "${conn}" == *"-p 22 -- bruce@192.0.2.1 exit"* ]]
  [ "$(wc -l < "${MOCK_ARGV_FILE}.g")" -eq 2 ]
  [[ "${output}" != *via=* ]]
}

@test "direct target whose self-check sees a ProxyJump is unmeasured and never connects" {
  _runner_setup
  export MOCK_G_SELFJUMP=1
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
  [[ "${output}" == *"KEX=UNMEASURED"* ]]
}

@test "real ssh: a command-line ProxyCommand wins over the config ProxyJump" {
  command -v ssh > /dev/null || skip "ssh not installed"
  cfg="${BATS_TEST_TMPDIR}/real.cfg"
  printf 'Host t1.example\n  ProxyJump jump1.example\n' > "${cfg}"
  ssh -G -F "${cfg}" -- t1.example 2> /dev/null | command grep -qx 'proxyjump jump1.example'
  cmd="ssh -W '[t1.example]:22' -- jump1.example"
  out="$(ssh -G -F "${cfg}" -o "ProxyCommand=${cmd}" -- t1.example 2> /dev/null)"
  # OpenSSH omits the proxyjump line when it is none; either spelling is "none"
  ! printf '%s\n' "${out}" | command grep -E '^proxyjump ' | command grep -vqx 'proxyjump none' || false
  [ "$(printf '%s\n' "${out}" | sed -n 's/^proxycommand //p')" = "${cmd}" ]
}

@test "real ssh: the production route builder and self-check pass on a two-hop config" {
  command -v ssh > /dev/null || skip "ssh not installed"
  cfg="${BATS_TEST_TMPDIR}/real.cfg"
  cat > "${cfg}" << 'CFG'
Host t2.example
  ProxyJump jump1.example,jump2.example
Host jump1.example
  HostName 192.0.2.10
  ProxyCommand cloudflared access ssh --hostname %h
Host jump2.example
  HostName 192.0.2.11
  Port 2200
Host *
  User bruce
CFG
  # -F makes -G read the fixture config, never ~/.ssh; -G never connects
  printf '#!/usr/bin/env bash\nexec %s -F %s "$@"\n' "$(command -v ssh)" "${cfg}" > "${BATS_TEST_TMPDIR}/ssh-F"
  chmod +x "${BATS_TEST_TMPDIR}/ssh-F"
  _SSH_BIN="${BATS_TEST_TMPDIR}/ssh-F"
  printf 't2 t2.example 22 bruce fleet kex\n' > "${BATS_TEST_TMPDIR}/targets"
  audit_load_targets "${BATS_TEST_TMPDIR}/targets"
  audit_route_prepare 0
  inner="${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -l bruce -p 22 -W '[192.0.2.11]:2200' -- jump1.example"
  inner_q="$(_sq "${inner}")"
  want="${_SSH_BIN} ${_HARD_OPTS} -o 'ProxyCommand=${inner_q}' -l bruce -p 2200 -W '[t2.example]:22' -- jump2.example"
  [ "${_AUDIT_ROUTE}" = "${want}" ]
  [ "${_AUDIT_VIA}" = "jump1.example,jump2.example" ]
}

@test "built ProxyCommand runs under sh -c exec the way ssh runs it, reaching both hops" {
  _runner_setup
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _g_write "${MOCK_G_DIR}" t8.example 'j1.example,j2.example'
  _g_write "${MOCK_G_DIR}" j1.example none 192.0.2.10 22
  _g_write "${MOCK_G_DIR}" j2.example none 192.0.2.11 2200
  # A hop stub: -G is answered by the runner stub; any other call is a hop
  # that logs its argv and, when it carries a ProxyCommand, runs that inner
  # command with sh -c "exec ..." as ssh does.
  cat > "${BATS_TEST_TMPDIR}/hop-ssh" << 'HOP'
#!/usr/bin/env bash
for a in "$@"; do
  if [ "${a}" = "-G" ]; then exec "${RUNNER_STUB}" "$@"; fi
done
printf '%s\n' "$*" >> "${HOP_LOG}"
for a in "$@"; do
  case "${a}" in
    ProxyCommand=none) ;;
    ProxyCommand=*) /bin/sh -c "exec ${a#ProxyCommand=}" || exit 1 ;;
  esac
done
exit 0
HOP
  chmod +x "${BATS_TEST_TMPDIR}/hop-ssh"
  export RUNNER_STUB="${_SSH_BIN}" HOP_LOG="${BATS_TEST_TMPDIR}/hops"
  : > "${HOP_LOG}"
  _SSH_BIN="${BATS_TEST_TMPDIR}/hop-ssh"
  printf 't8 t8.example 22 bruce fleet kex\n' > "${TARGETS}"
  audit_load_targets "${TARGETS}"
  audit_route_prepare 0
  [[ "${_AUDIT_ROUTE}" != exec* ]]
  /bin/sh -c "exec ${_AUDIT_ROUTE}"
  [ "$(wc -l < "${HOP_LOG}")" -eq 2 ]
  [ "$(sed -n 1p "${HOP_LOG}")" = "${_HARD_OPTS} -o ProxyCommand=${_SSH_BIN} ${_HARD_OPTS} -o ProxyJump=none -o ProxyCommand=none -l bruce -p 22 -W '[192.0.2.11]:2200' -- j1.example -l bruce -p 2200 -W [t8.example]:22 -- j2.example" ]
  [ "$(sed -n 2p "${HOP_LOG}")" = "${_HARD_OPTS} -o ProxyJump=none -o ProxyCommand=none -l bruce -p 22 -W [192.0.2.11]:2200 -- j1.example" ]
}

@test "a Match exec that flips the route after -G cannot change the pinned route (real ssh -G on each connection's argv)" {
  command -v ssh > /dev/null || skip "ssh not installed"
  _runner_setup
  flag="${BATS_TEST_TMPDIR}/flag"
  cfg="${BATS_TEST_TMPDIR}/match.cfg"
  # The only Match exec in the suite: `test -e <flag>`, flipping to ProxyJump
  # once the flag exists (absent at -G time, created at connect time).
  cat > "${cfg}" << CFG
Match originalhost direct.example,bast.example exec "test -e ${flag}"
  ProxyJump jump1.example
Host direct.example
  HostName 192.0.2.50
Host bast.example
  HostName 192.0.2.51
  ProxyCommand cloudflared access ssh --hostname %h
CFG
  cat > "${BATS_TEST_TMPDIR}/flip-ssh" << 'FLIP'
#!/usr/bin/env bash
real="$(command -v ssh)"
for a in "$@"; do
  if [ "${a}" = "-G" ]; then exec "${real}" -F "${FLIP_CFG}" "$@" 2> /dev/null; fi
done
[ "$1" = "-V" ] && { echo "OpenSSH_flip" >&2; exit 0; }
: > "${FLIP_FLAG}"
echo conn >> "${FLIP_LOG}"
out="$("${real}" -G -F "${FLIP_CFG}" "$@" 2> /dev/null)"
host="" ; for a in "$@"; do case "${a}" in *@*) host="${a#*@}" ;; esac; done
case "${host}" in
  direct.example) want_hn=192.0.2.50; want_pc="" ;;
  bast.example) want_hn=192.0.2.51; want_pc="cloudflared access ssh --hostname %h" ;;
esac
[ "$(printf '%s\n' "${out}" | sed -n 's/^hostname //p')" = "${want_hn}" ] || echo "bad hostname for ${host}" >> "${FLIP_BAD}"
printf '%s\n' "${out}" | command grep -q '^proxyjump ' && echo "proxyjump for ${host}" >> "${FLIP_BAD}"
[ "$(printf '%s\n' "${out}" | sed -n 's/^proxycommand //p')" = "${want_pc}" ] || echo "bad proxycommand for ${host}" >> "${FLIP_BAD}"
rm -f "${FLIP_FLAG}"
exit 255
FLIP
  chmod +x "${BATS_TEST_TMPDIR}/flip-ssh"
  export FLIP_CFG="${cfg}" FLIP_FLAG="${flag}" FLIP_LOG="${BATS_TEST_TMPDIR}/flip-log" FLIP_BAD="${BATS_TEST_TMPDIR}/flip-bad"
  : > "${FLIP_LOG}"
  : > "${FLIP_BAD}"
  _SSH_BIN="${BATS_TEST_TMPDIR}/flip-ssh"
  printf 'd direct.example 22 bruce fleet kex\nb bast.example 22 bruce fleet kex\n' > "${TARGETS}"
  [ ! -e "${flag}" ]
  run main --targets "${TARGETS}"
  [ "$(wc -l < "${FLIP_LOG}")" -eq 2 ]
  [ ! -s "${FLIP_BAD}" ] || { cat "${FLIP_BAD}"; return 1; }
}

@test "self-check that reads a different hostname back is unmeasured and never connects" {
  _runner_setup
  export MOCK_G_BADHOST=1
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  [ "${status}" -eq 2 ]
  [ -z "$(_connections)" ]
}

@test "real ssh: direct routes are pinned and read back, config ProxyCommand left to expand at its own level" {
  command -v ssh > /dev/null || skip "ssh not installed"
  cfg="${BATS_TEST_TMPDIR}/pin.cfg"
  cat > "${cfg}" << 'CFG'
Host direct.example
  HostName 192.0.2.50
Host bast.example
  HostName 192.0.2.51
  ProxyCommand cloudflared access ssh --hostname %h
CFG
  printf '#!/usr/bin/env bash\nexec %s -F %s "$@"\n' "$(command -v ssh)" "${cfg}" > "${BATS_TEST_TMPDIR}/ssh-F"
  chmod +x "${BATS_TEST_TMPDIR}/ssh-F"
  _SSH_BIN="${BATS_TEST_TMPDIR}/ssh-F"
  printf 'd direct.example 22 bruce fleet kex\nb bast.example 22 bruce fleet kex\n' > "${BATS_TEST_TMPDIR}/targets"
  audit_load_targets "${BATS_TEST_TMPDIR}/targets"
  audit_route_prepare 0
  [[ " ${_AUDIT_OPTS[*]} " == *" -o ProxyJump=none -o ProxyCommand=none "* ]]
  audit_route_prepare 1
  # the config ProxyCommand stays the config's: it is not copied onto the command line
  [[ " ${_AUDIT_OPTS[*]} " == *" -o ProxyJump=none "* ]]
  [[ "${_AUDIT_OPTS[*]}" != *ProxyCommand* ]]
}

@test "the audit's connection argv leaves Match host blocks applying (HostKeyAlias survives, no HostName pin)" {
  command -v ssh > /dev/null || skip "ssh not installed"
  _runner_setup
  cfg="${BATS_TEST_TMPDIR}/alias.cfg"
  # shaped like the tracked config's Darwin block: Match host on the alias
  cat > "${cfg}" << 'CFG'
Match host claude.example exec "true"
  HostName 192.0.2.60
  HostKeyAlias claude-alias
CFG
  cat > "${BATS_TEST_TMPDIR}/alias-ssh" << 'WRAP'
#!/usr/bin/env bash
real="$(command -v ssh)"
for a in "$@"; do
  if [ "${a}" = "-G" ]; then exec "${real}" -F "${ALIAS_CFG}" "$@" 2> /dev/null; fi
done
[ "$1" = "-V" ] && { echo "OpenSSH_alias" >&2; exit 0; }
"${real}" -G -F "${ALIAS_CFG}" "$@" > "${ALIAS_OUT}" 2> /dev/null
exit 255
WRAP
  chmod +x "${BATS_TEST_TMPDIR}/alias-ssh"
  export ALIAS_CFG="${cfg}" ALIAS_OUT="${BATS_TEST_TMPDIR}/alias-out"
  _SSH_BIN="${BATS_TEST_TMPDIR}/alias-ssh"
  _one_target 'c claude.example 22 bruce fleet kex'
  run main --targets "${TARGETS}"
  command grep -qx 'hostkeyalias claude-alias' "${ALIAS_OUT}"
  command grep -qx 'hostname 192.0.2.60' "${ALIAS_OUT}"
}

@test "a hop's config ProxyCommand is not embedded: its %h expands at the hop, never at the target" {
  _runner_setup
  export MOCK_G_DIR="${BATS_TEST_TMPDIR}/g"
  _g_write "${MOCK_G_DIR}" t9.example 'j1.example,j2.example'
  _g_write "${MOCK_G_DIR}" j1.example none 192.0.2.10 22
  printf 'proxycommand cloudflared-stub --hostname %%h\n' >> "${MOCK_G_DIR}/j1.example"
  _g_write "${MOCK_G_DIR}" j2.example none 192.0.2.11 2200
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "${CF_LOG}"\n' > "${BATS_TEST_TMPDIR}/bin/cloudflared-stub"
  chmod +x "${BATS_TEST_TMPDIR}/bin/cloudflared-stub"
  # Hop stub: -G goes to the runner stub. A hop with an explicit ProxyCommand
  # runs it with sh -c "exec ..."; a hop without one runs its own config
  # ProxyCommand (from the -G fixture) with its own %h, as ssh would.
  cat > "${BATS_TEST_TMPDIR}/hop-ssh" << 'HOP'
#!/usr/bin/env bash
for a in "$@"; do
  if [ "${a}" = "-G" ]; then exec "${RUNNER_STUB}" "$@"; fi
done
export PATH="${HOP_BIN}:${PATH}"
pc=""; host=""; prev=""
for a in "$@"; do
  case "${a}" in ProxyCommand=*) pc="${a#ProxyCommand=}" ;; esac
  [ "${prev}" = "--" ] && host="${a}"
  prev="${a}"
done
if [ -z "${pc}" ]; then
  pc="$(sed -n 's/^proxycommand //p' "${MOCK_G_DIR}/${host}")"
  own="$(sed -n 's/^hostname //p' "${MOCK_G_DIR}/${host}")"
  pc="${pc//%h/${own}}"
fi
[ -z "${pc}" ] || [ "${pc}" = none ] || /bin/sh -c "exec ${pc}"
exit 0
HOP
  chmod +x "${BATS_TEST_TMPDIR}/hop-ssh"
  export RUNNER_STUB="${_SSH_BIN}" HOP_BIN="${BATS_TEST_TMPDIR}/bin" CF_LOG="${BATS_TEST_TMPDIR}/cf-log"
  : > "${CF_LOG}"
  _SSH_BIN="${BATS_TEST_TMPDIR}/hop-ssh"
  printf 't9 t9.example 22 bruce fleet kex\n' > "${TARGETS}"
  audit_load_targets "${TARGETS}"
  audit_route_prepare 0
  [[ "${_AUDIT_ROUTE}" != *%* ]]
  # the target's ssh expands %h in the ProxyCommand with the target's hostname
  /bin/sh -c "exec ${_AUDIT_ROUTE//%h/t9.example}"
  [ "$(cat "${CF_LOG}")" = "--hostname 192.0.2.10" ]
}

@test "runner --only naming a label that --check leaves nothing to check is unmeasured, never dropped" {
  _runner_setup
  _pass_fixture
  printf 'h1 192.0.2.1 22 bruce fleet kex,userkey\nretired 192.0.2.2 22 bruce fleet kex\n' > "${TARGETS}"
  run main --targets "${TARGETS}" --only h1,retired --check userkey
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"h1 192.0.2.1 "* ]]
  [[ "${output}" == *"retired"*"nothing to check"* ]]
}

@test "runner an empty --targets value is a usage error and never falls back to the default list" {
  _runner_setup
  _one_target 'h1 192.0.2.1 22 bruce fleet kex'
  _AUDIT_TARGETS="${TARGETS}"
  run main --targets ""
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"usage: ssh-crypto-audit"* ]]
  [[ "${output}" != *"client:"* ]]
}

@test "SIGTERM to the script forwards to the audit subshell: no later connections, temp dir removed" {
  _runner_setup
  printf 'a 192.0.2.1 22 bruce fleet kex\nb 192.0.2.2 22 bruce fleet kex\nc 192.0.2.3 22 bruce fleet kex\nd 192.0.2.4 22 bruce fleet kex\n' > "${TARGETS}"
  export MOCK_SLEEP=1
  _SSH_BIN="${_SSH_BIN}" _PING_BIN="${_PING_BIN}" _AUDIT_UNAME=Linux \
    "${AUDIT}" --targets "${TARGETS}" > "${BATS_TEST_TMPDIR}/out" 2>&1 < /dev/null 3>&- &
  pid=$!
  n=0
  while [ "${n}" -lt 50 ] && [ -z "$(_connections)" ]; do
    sleep 0.1
    n=$((n + 1))
  done
  [ -n "$(_connections)" ]
  kill -TERM "${pid}"
  rc=0
  wait "${pid}" || rc=$?
  [ "${rc}" -eq 143 ]
  before="$(_connections | wc -l)"
  sleep 3
  after="$(_connections | wc -l)"
  [ "${after}" -eq "${before}" ]
  [ -z "$(ls -A "${TMPDIR}")" ]
}
