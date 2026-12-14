#!/usr/bin/env bats

# Covers lib/ssh_harden.sh: run_ssh_harden (-t ssh-harden --stage keys|pin|users).
#
# Every path and binary goes through a seam under BATS_TEST_TMPDIR: _SSH_HARDEN_ETC,
# _SSHD_BIN, _SYSTEMCTL_BIN, _SSH_KEYGEN_BIN (stub: fakes -lf bits
# and key generation, delegates -F to the real ssh-keygen), _SSH_HARDEN_REPO,
# _SSH_HARDEN_FLEET_REF, _SSH_HARDEN_CONFIG, _SSH_KEYS_HOST, _SSH_KEYS_REGISTRY.
# tests/mocks/sudo execs the real command, so nothing may reach the real /etc/ssh.

load '../helpers/common.bash'

setup() {
  local _real_git _real_awk
  _real_git="$(command -v git)"
  _real_awk="$(command -v awk)"
  load_setup_env
  load_mocks
  # load_mocks shadows git and awk; the fleet-ref read and the fixture repos need the
  # real ones, so a shim dir ahead of tests/mocks on PATH links only those two.
  mkdir -p "${BATS_TEST_TMPDIR}/realbin"
  ln -s "${_real_git}" "${BATS_TEST_TMPDIR}/realbin/git"
  ln -s "${_real_awk}" "${BATS_TEST_TMPDIR}/realbin/awk"
  PATH="${BATS_TEST_TMPDIR}/realbin:${PATH}"
  export HOME="${BATS_TEST_TMPDIR}/home"
  export STUB_DIR="${BATS_TEST_TMPDIR}/stub"
  export _SSH_HARDEN_ETC="${BATS_TEST_TMPDIR}/etc/ssh"
  export _SSHD_BIN="${STUB_DIR}/sshd"
  export _SYSTEMCTL_BIN="${STUB_DIR}/systemctl"
  export _SSH_KEYGEN_BIN="${STUB_DIR}/ssh-keygen"
  export _SSH_HARDEN_REPO="${BATS_TEST_TMPDIR}/fleet"
  export _SSH_HARDEN_FLEET_REF="origin/master"
  export _SSH_HARDEN_CONFIG="${BATS_TEST_TMPDIR}/ssh_config"
  export _SSH_KEYS_HOST="testhost-1"
  export _SSH_KEYS_REGISTRY="${BATS_TEST_TMPDIR}/registry"
  export CALLS="${BATS_TEST_TMPDIR}/calls"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export LINUX=1
  unset MACOS
  export PROFILE="linux_workstation"
  export SSH_HARDEN_STAGE=pin
  KEY="${_SSH_HARDEN_ETC}/ssh_host_rsa_key"
  DROPIN="${_SSH_HARDEN_ETC}/sshd_config.d/10-dotfiles-pq.conf"
  mkdir -p "${HOME}" "${STUB_DIR}" "${_SSH_HARDEN_ETC}/sshd_config.d" "${_SSH_KEYS_REGISTRY}"
  : > "${CALLS}"
  : > "${MOCK_CALLS_FILE}"

  # Host key fixture: a real RSA public key (test data), private half a placeholder.
  cp "${BATS_TEST_DIRNAME}/../../keys/ssh/claude.fleet.pub" "${KEY}.pub"
  printf 'placeholder private key\n' > "${KEY}"
  printf '4096\n' > "${STUB_DIR}/bits"
  printf '0\n' > "${STUB_DIR}/sshd_check_rc"
  printf '0\n' > "${STUB_DIR}/sshd_dump_rc"
  _sshd_out "${KEY}" "sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com" \
    "rsa-sha2-512,rsa-sha2-256" "rsa-sha2-512,rsa-sha2-256"

  local _real_keygen
  _real_keygen="$(command -v ssh-keygen)"
  cat > "${_SSH_KEYGEN_BIN}" << EOF
#!/bin/sh
printf 'ssh-keygen %s\n' "\$*" >> "${CALLS}"
case "\$1" in
  -lf) [ -f "\$2" ] || exit 1; printf '%s SHA256:fixture host (RSA)\n' "\$(cat "${STUB_DIR}/bits")" ;;
  -F) exec "${_real_keygen}" "\$@" ;;
  -q)
    [ -f "${STUB_DIR}/keygen_fail" ] && exit 1
    while [ "\$#" -gt 1 ]; do [ "\$1" = "-f" ] && f="\$2"; shift; done
    if [ -f "${STUB_DIR}/keygen_partial" ]; then printf partial > "\$f"; printf partial > "\$f.pub"; exit 1; fi
    printf 'new private\n' > "\$f"
    cp "${BATS_TEST_DIRNAME}/../../keys/ssh/claude.fleet.pub" "\$f.pub"
    printf '4096\n' > "${STUB_DIR}/bits" ;;
esac
EOF
  cat > "${_SSHD_BIN}" << EOF
#!/bin/sh
if [ -e "${DROPIN}" ]; then d=yes; else d=no; fi
printf 'sshd %s dropin=%s\n' "\$*" "\$d" >> "${CALLS}"
case "\$1" in
  -t) exit "\$(cat "${STUB_DIR}/sshd_check_rc")" ;;
  -T) cat "${STUB_DIR}/sshd_dump_out"; exit "\$(cat "${STUB_DIR}/sshd_dump_rc")" ;;
esac
EOF
  printf '#!/bin/sh\nprintf "systemctl %%s\\n" "$*" >> "%s"\n[ -f "%s" ] && exit "$(cat "%s")"\nexit 0\n' "${CALLS}" "${STUB_DIR}/systemctl_rc" "${STUB_DIR}/systemctl_rc" > "${_SYSTEMCTL_BIN}"
  # launchctl is never a seam: the lib must not call it at all, so a recording stub on
  # PATH (ahead of everything) is the only way to see a call.
  printf '#!/bin/sh\nprintf "launchctl %%s\\n" "$*" >> "%s"\n' "${CALLS}" > "${BATS_TEST_TMPDIR}/realbin/launchctl"
  chmod +x "${_SSH_KEYGEN_BIN}" "${_SSHD_BIN}" "${_SYSTEMCTL_BIN}" "${BATS_TEST_TMPDIR}/realbin/launchctl"

  : > "${_SSH_HARDEN_CONFIG}"
  _fleet_repo testhost testhost.home.conecrazy.ca
  # fixture building above went through logging mocks (cp, rm); start the ledger clean
  : > "${MOCK_CALLS_FILE}"
}

# _sshd_out <hostkey> <kex> <hostkeyalgorithms> <pubkeyacceptedalgorithms>: the `sshd -T`
# fixture; an empty argument omits that line.
_sshd_out() {
  : > "${STUB_DIR}/sshd_dump_out"
  [[ -z "$1" ]] || printf 'hostkey %s\n' "$1" >> "${STUB_DIR}/sshd_dump_out"
  [[ -z "$2" ]] || printf 'kexalgorithms %s\n' "$2" >> "${STUB_DIR}/sshd_dump_out"
  [[ -z "$3" ]] || printf 'hostkeyalgorithms %s\n' "$3" >> "${STUB_DIR}/sshd_dump_out"
  [[ -z "$4" ]] || printf 'pubkeyacceptedalgorithms %s\n' "$4" >> "${STUB_DIR}/sshd_dump_out"
}

# _expected_pin: the literal drop-in, written to ${BATS_TEST_TMPDIR}/expected.
_expected_pin() {
  printf '%s\n' \
    'KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*' \
    'HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256' \
    "HostKey ${KEY}" > "${BATS_TEST_TMPDIR}/expected"
}

# _no_writes: a refused run made no sudo tee and never reached sshd.
_no_writes() {
  [[ "$(cat "${MOCK_CALLS_FILE}")" != *tee* ]]
  [[ "$(cat "${CALLS}")" != *sshd* ]]
}

# _fleet_repo <name>...: fixture repo whose origin/master holds known_hosts_fleet with
# the fixture host key under each name.
_fleet_repo() {
  local _type _body _rest _n
  read -r _type _body _rest < "${KEY}.pub"
  rm -rf "${_SSH_HARDEN_REPO}"
  mkdir -p "${_SSH_HARDEN_REPO}/.ssh"
  : > "${_SSH_HARDEN_REPO}/.ssh/known_hosts_fleet"
  for _n in "$@"; do
    printf '%s %s %s\n' "${_n}" "${_type}" "${_body}" >> "${_SSH_HARDEN_REPO}/.ssh/known_hosts_fleet"
  done
  git -C "${_SSH_HARDEN_REPO}" init -q
  git -C "${_SSH_HARDEN_REPO}" add .ssh/known_hosts_fleet
  git -C "${_SSH_HARDEN_REPO}" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m fleet
  git -C "${_SSH_HARDEN_REPO}" update-ref refs/remotes/origin/master HEAD
}

teardown() {
  assert_no_real_root_paths || return 1
}

@test "ssh-harden keys replaces a 2048-bit host key" {
  printf '2048\n' > "${STUB_DIR}/bits"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${CALLS}")" == *"ssh-keygen -q -t rsa -b 4096 -N  -f ${KEY}"* ]]
  [[ "$(cat "${KEY}")" == "new private" ]]
}

@test "ssh-harden keys keeps a 4096-bit key and does not reload" {
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${CALLS}")" != *"ssh-keygen -q"* ]]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
  [[ "$(cat "${KEY}")" == "placeholder private key" ]]
}

@test "ssh-harden keys treats exactly 4095 bits as too small" {
  printf '4095\n' > "${STUB_DIR}/bits"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${CALLS}")" == *"ssh-keygen -q -t rsa -b 4096"* ]]
}

@test "ssh-harden keys backs up the old pair" {
  printf '2048\n' > "${STUB_DIR}/bits"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 0 ]
  local _priv _pub
  _priv=("${KEY}".bak-*[0-9]Z)
  _pub=("${KEY}.pub".bak-*[0-9]Z)
  [ "${#_priv[@]}" -eq 1 ]
  [ "${#_pub[@]}" -eq 1 ]
  [[ "$(cat "${_priv[0]}")" == "placeholder private key" ]]
}

@test "ssh-harden keys reloads with try-reload-or-restart on linux" {
  printf '2048\n' > "${STUB_DIR}/bits"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${CALLS}")" == *"systemctl try-reload-or-restart ssh.service"* ]]
}

@test "ssh-harden keys restores the old pair when ssh-keygen fails" {
  printf '2048\n' > "${STUB_DIR}/bits"
  : > "${STUB_DIR}/keygen_fail"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$(cat "${KEY}")" == "placeholder private key" ]]
  [ -f "${KEY}.pub" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin refuses a 3072-bit key" {
  printf '3072\n' > "${STUB_DIR}/bits"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"--stage keys"* ]]
  [ ! -e "${DROPIN}" ]
  _no_writes
}

@test "ssh-harden pin refuses when known_hosts_fleet lacks a name" {
  _fleet_repo testhost
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"testhost.home.conecrazy.ca"* ]]
  [ ! -e "${DROPIN}" ]
  _no_writes
}

@test "ssh-harden pin refuses when the host key differs from the fleet entry" {
  local _t _b _r
  read -r _t _b _r < "${BATS_TEST_DIRNAME}/../../keys/ssh/laptop.fleet.pub"
  rm -rf "${_SSH_HARDEN_REPO}"
  mkdir -p "${_SSH_HARDEN_REPO}/.ssh"
  printf 'testhost %s %s\ntesthost.home.conecrazy.ca %s %s\n' "${_t}" "${_b}" "${_t}" "${_b}" \
    > "${_SSH_HARDEN_REPO}/.ssh/known_hosts_fleet"
  git -C "${_SSH_HARDEN_REPO}" init -q
  git -C "${_SSH_HARDEN_REPO}" add .ssh/known_hosts_fleet
  git -C "${_SSH_HARDEN_REPO}" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m fleet
  git -C "${_SSH_HARDEN_REPO}" update-ref refs/remotes/origin/master HEAD
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  _no_writes
}

@test "ssh-harden pin refuses when the fleet ref is missing" {
  export _SSH_HARDEN_FLEET_REF="origin/nonexistent"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"run git fetch, then re-run; known_hosts_fleet is not on origin/nonexistent"* ]]
  [ ! -e "${DROPIN}" ]
  _no_writes
}

@test "ssh-harden pin fleet names include HostName and HostKeyAlias" {
  cat > "${_SSH_HARDEN_CONFIG}" << 'EOF'
Host testhost-home
  HostName 10.0.0.5
  HostKeyAlias testhost-alias
Match host testhost
  HostName testhost.lan
Host other
  HostName 10.9.9.9
EOF
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"10.0.0.5"* ]]
  [[ "$output" == *"testhost-alias"* ]]
  [[ "$output" == *"testhost.lan"* ]]
  [[ "$output" != *"10.9.9.9"* ]]
  _fleet_repo testhost testhost.home.conecrazy.ca 10.0.0.5 testhost-alias testhost.lan
  run run_ssh_harden
  [ "$status" -eq 0 ]
}

@test "ssh-harden pin writes exactly the three lines" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  _expected_pin
  diff "${BATS_TEST_TMPDIR}/expected" "${DROPIN}"
  [[ "$(cat "${CALLS}")" == *"sshd -t dropin=yes"* ]]
  [[ "$(cat "${CALLS}")" == *"sshd -T dropin=yes"* ]]
  [ "$(stat -c %a "${DROPIN}" 2> /dev/null || stat -f %Lp "${DROPIN}")" = "644" ]
}

@test "ssh-harden pin removes the drop-in when sshd -t fails" {
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin removes the drop-in when sshd -T lists another hostkey" {
  printf 'hostkey /etc/ssh/ssh_host_ed25519_key\n' >> "${STUB_DIR}/sshd_dump_out"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin removes the drop-in when sshd -T lists no hostkey" {
  : > "${STUB_DIR}/sshd_dump_out"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
}

# _sshd_out_camel: rewrite the sshd -T fixture's keywords the way Apple's OpenSSH
# prints them (HostKey, KexAlgorithms, ...); Linux OpenSSH prints them lowercase.
_sshd_out_camel() {
  sed -e 's/^hostkey /HostKey /' -e 's/^kexalgorithms /KexAlgorithms /' \
    -e 's/^hostkeyalgorithms /HostKeyAlgorithms /' \
    -e 's/^pubkeyacceptedalgorithms /PubkeyAcceptedAlgorithms /' \
    "${STUB_DIR}/sshd_dump_out" > "${STUB_DIR}/sshd_dump_camel"
  mv "${STUB_DIR}/sshd_dump_camel" "${STUB_DIR}/sshd_dump_out"
}

@test "ssh-harden pin accepts sshd -T keywords printed in CamelCase (macOS)" {
  _sshd_out_camel
  run ! command grep -q '^hostkey ' "${STUB_DIR}/sshd_dump_out"
  run run_ssh_harden
  [ "$status" -eq 0 ]
  _expected_pin
  diff "${BATS_TEST_TMPDIR}/expected" "${DROPIN}"
}

@test "ssh-harden users accepts sshd -T keywords printed in CamelCase (macOS)" {
  _sshd_out_camel
  run run_ssh_harden
  [ "$status" -eq 0 ]
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "${DROPIN}")" = "PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256" ]
}

@test "ssh-harden pin removes the drop-in when CamelCase sshd -T lists another HostKey" {
  printf 'hostkey /etc/ssh/ssh_host_ed25519_key\n' >> "${STUB_DIR}/sshd_dump_out"
  _sshd_out_camel
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"2 hostkey line(s)"* ]]
  [ ! -e "${DROPIN}" ]
}

@test "ssh-harden pin reloads with try-reload-or-restart on linux" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${CALLS}")" == *"systemctl try-reload-or-restart ssh.service"* ]]
}

@test "ssh-harden macos never calls launchctl or systemctl in any stage" {
  unset LINUX
  export MACOS=1
  export PROFILE="mac_workstation"
  printf '2048\n' > "${STUB_DIR}/bits"
  local _stage
  for _stage in keys pin users; do
    export SSH_HARDEN_STAGE="${_stage}"
    run run_ssh_harden
    [ "$status" -eq 0 ]
  done
  [ -f "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" == *"sshd -T"* ]]
  [[ "$(cat "${CALLS}")" != *launchctl* ]]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
  [[ "$(cat "${MOCK_CALLS_FILE}")" != *systemctl* ]]
  [[ "$(cat "${MOCK_CALLS_FILE}")" != *launchctl* ]]
}

@test "ssh-harden never writes password settings" {
  printf '2048\n' > "${STUB_DIR}/bits"
  local _stage
  for _stage in keys pin users; do
    export SSH_HARDEN_STAGE="${_stage}"
    run run_ssh_harden
    [ "$status" -eq 0 ]
  done
  run command grep -rEil 'PasswordAuthentication|KbdInteractiveAuthentication' "${BATS_TEST_TMPDIR}/etc"
  [ "$status" -eq 1 ]
}

@test "ssh-harden pin does not write PubkeyAcceptedAlgorithms" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${DROPIN}")" != *PubkeyAcceptedAlgorithms* ]]
}

@test "ssh-harden users appends PubkeyAcceptedAlgorithms and reloads" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  : > "${CALLS}"
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "${DROPIN}")" = "PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256" ]
  [ "$(wc -l < "${DROPIN}")" -eq 4 ]
  [[ "$(cat "${CALLS}")" == *"systemctl try-reload-or-restart ssh.service"* ]]
}

@test "ssh-harden users refuses without the pin drop-in" {
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"--stage pin"* ]]
}

@test "ssh-harden users refuses while legacy keys exist" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  : > "${_SSH_KEYS_REGISTRY}/legacy-shared.home.pub"
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"legacy"* ]]
  [[ "$(cat "${DROPIN}")" != *PubkeyAcceptedAlgorithms* ]]
}

@test "ssh-harden users restores the drop-in on sshd -t failure" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  local _before
  _before="$(cat "${DROPIN}")"
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  : > "${CALLS}"
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ "$(cat "${DROPIN}")" = "${_before}" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden rejects an unknown stage" {
  export SSH_HARDEN_STAGE=bogus
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"--stage must be keys, pin or users"* ]]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "ssh-harden rejects an unset stage" {
  unset SSH_HARDEN_STAGE
  run run_ssh_harden
  [ "$status" -eq 1 ]
}

@test "ssh-harden refuses on a platform that is neither linux nor macos" {
  unset LINUX MACOS
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "ssh-harden refuses an unknown profile" {
  export PROFILE="unknown"
  printf '2048\n' > "${STUB_DIR}/bits"
  for _stage in keys pin users; do
    export SSH_HARDEN_STAGE="${_stage}"
    run run_ssh_harden
    [ "$status" -eq 1 ]
    [[ "$output" == *"testhost"* ]]
  done
  [ ! -s "${MOCK_CALLS_FILE}" ]
  [ ! -s "${CALLS}" ]
  [ ! -e "${DROPIN}" ]
}

@test "ssh-harden refuses an unset profile" {
  unset PROFILE
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "ssh-harden ignores an exported fleet ref outside bats" {
  # Outside bats the seam is ignored and the default ref is read from the real
  # repo; either way the refusal names origin/master, never the exported value.
  _outside_bats() {
    unset BATS_TEST_TMPDIR
    export _SSH_HARDEN_FLEET_REF=bogus-ref
    _harden_fleet_check "${KEY}.pub"
  }
  run _outside_bats
  [ "$status" -eq 1 ]
  [[ "$output" == *"origin/master"* ]]
  [[ "$output" != *"bogus-ref"* ]]
  [ ! -e "${DROPIN}" ]
}

@test "ssh-harden ignores exported etc, sshd, keygen and systemctl outside bats" {
  # These seams choose a root-written path or a binary run under sudo, so outside bats the
  # lib must use /etc/ssh, /usr/sbin/sshd, ssh-keygen and systemctl, never the fixtures.
  _outside_bats() {
    unset BATS_TEST_TMPDIR
    [[ "$(_harden_etc)" == /etc/ssh ]] || return 11
    [[ "$(_harden_sshd_bin)" == /usr/sbin/sshd ]] || return 12
    [[ "$(_harden_keygen)" == ssh-keygen ]] || return 13
    [[ "$(_harden_systemctl)" == systemctl ]] || return 14
  }
  run _outside_bats
  [ "$status" -eq 0 ]
}

@test "ssh-harden honours the etc, sshd, keygen and systemctl seams under bats" {
  [[ "$(_harden_etc)" == "${_SSH_HARDEN_ETC}" ]]
  [[ "$(_harden_sshd_bin)" == "${_SSHD_BIN}" ]]
  [[ "$(_harden_keygen)" == "${_SSH_KEYGEN_BIN}" ]]
  [[ "$(_harden_systemctl)" == "${_SYSTEMCTL_BIN}" ]]
}

@test "ssh-harden keys restores the first file when moving the second fails" {
  printf '2048\n' > "${STUB_DIR}/bits"
  export SSH_HARDEN_STAGE=keys
  export MOCK_MV_FAIL_ARGS=".pub.bak-"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$(cat "${KEY}")" == "placeholder private key" ]]
  [ -f "${KEY}.pub" ]
  local _left=("${KEY}".bak-*)
  [ ! -e "${_left[0]}" ]
  [[ "$(cat "${CALLS}")" != *"ssh-keygen -q"* ]]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden keys creates a key when none exists" {
  rm -f "${KEY}" "${KEY}.pub"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [[ "$(cat "${KEY}")" == "new private" ]]
  [[ "$(cat "${CALLS}")" == *"ssh-keygen -q -t rsa -b 4096"* ]]
}

# One case per effective-setting check: sshd -T must show the pin actually took effect.
@test "ssh-harden pin removes the drop-in when kex still lists curve25519" {
  _sshd_out "${KEY}" "sntrup761x25519-sha512,curve25519-sha256" "rsa-sha2-512,rsa-sha2-256" ""
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin removes the drop-in when kex still lists ecdh" {
  _sshd_out "${KEY}" "sntrup761x25519-sha512,ecdh-sha2-nistp256" "rsa-sha2-512,rsa-sha2-256" ""
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
}

@test "ssh-harden pin removes the drop-in when kex still lists diffie-hellman" {
  _sshd_out "${KEY}" "sntrup761x25519-sha512,diffie-hellman-group14-sha256" "rsa-sha2-512,rsa-sha2-256" ""
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
}

@test "ssh-harden pin removes the drop-in when sshd -T has no kexalgorithms line" {
  _sshd_out "${KEY}" "" "rsa-sha2-512,rsa-sha2-256" ""
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
}

@test "ssh-harden pin removes the drop-in when hostkeyalgorithms differ" {
  _sshd_out "${KEY}" "sntrup761x25519-sha512" "rsa-sha2-512,rsa-sha2-256,ssh-ed25519" ""
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin removes the drop-in when sshd -T itself fails" {
  printf '1\n' > "${STUB_DIR}/sshd_dump_rc"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" == *"sshd -T"* ]]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin leaves no drop-in when the write fails" {
  export MOCK_TEE_EXIT=1
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden users restores when pubkeyacceptedalgorithms is not in sshd -T" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  cp "${DROPIN}" "${BATS_TEST_TMPDIR}/before"
  _sshd_out "${KEY}" "sntrup761x25519-sha512" "rsa-sha2-512,rsa-sha2-256" ""
  : > "${CALLS}"
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  diff "${BATS_TEST_TMPDIR}/before" "${DROPIN}"
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden users restores when pubkeyacceptedalgorithms is wrong" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  cp "${DROPIN}" "${BATS_TEST_TMPDIR}/before"
  _sshd_out "${KEY}" "sntrup761x25519-sha512" "rsa-sha2-512,rsa-sha2-256" "ssh-ed25519,rsa-sha2-512"
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  diff "${BATS_TEST_TMPDIR}/before" "${DROPIN}"
}

@test "ssh-harden users is idempotent" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  cp "${DROPIN}" "${BATS_TEST_TMPDIR}/once"
  run run_ssh_harden
  [ "$status" -eq 0 ]
  cmp "${BATS_TEST_TMPDIR}/once" "${DROPIN}"
  [ "$(awk '/^PubkeyAcceptedAlgorithms /' "${DROPIN}" | wc -l | tr -d ' ')" = "1" ]
}

@test "ssh-harden users makes the drop-in mode 644" {
  run run_ssh_harden
  chmod 600 "${DROPIN}"
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "${DROPIN}" 2> /dev/null || stat -f %Lp "${DROPIN}")" = "644" ]
}

@test "ssh-harden pin re-run keeps the users line" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  export SSH_HARDEN_STAGE=pin
  run run_ssh_harden
  [ "$status" -eq 0 ]
  _expected_pin
  printf 'PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256\n' >> "${BATS_TEST_TMPDIR}/expected"
  diff "${BATS_TEST_TMPDIR}/expected" "${DROPIN}"
}

@test "ssh-harden pin re-run restores the previous drop-in on failure" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  cp "${DROPIN}" "${BATS_TEST_TMPDIR}/before"
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  : > "${CALLS}"
  export SSH_HARDEN_STAGE=pin
  run run_ssh_harden
  [ "$status" -eq 1 ]
  diff "${BATS_TEST_TMPDIR}/before" "${DROPIN}"
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin fleet names accept comma lists, key=value and every pattern" {
  cat > "${_SSH_HARDEN_CONFIG}" << 'EOF'
HOST   other  testhost-home
  hostname=10.0.0.5
Match originalhost other,testhost.home.conecrazy.ca
  HostKeyAlias = testhost-alias
host unrelated, !testhost
  HostName 10.9.9.9
Match user bruce
  HostName 10.8.8.8
EOF
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"10.0.0.5"* ]]
  [[ "$output" == *"testhost-alias"* ]]
  [[ "$output" != *"10.9.9.9"* ]]
  [[ "$output" != *"10.8.8.8"* ]]
}

# _tee_fails_from <n>: a tee ahead of the logging mock that fails from its nth call on.
_tee_fails_from() {
  local _real_tee
  _real_tee="$(PATH=/usr/bin:/bin command -v tee)"
  printf '0\n' > "${STUB_DIR}/tee_count"
  cat > "${BATS_TEST_TMPDIR}/realbin/tee" << EOF
#!/bin/sh
n=\$(( \$(cat "${STUB_DIR}/tee_count") + 1 ))
printf '%s\n' "\$n" > "${STUB_DIR}/tee_count"
if [ "\$n" -ge $1 ]; then cat > /dev/null; exit 1; fi
exec "${_real_tee}" "\$@"
EOF
  chmod +x "${BATS_TEST_TMPDIR}/realbin/tee"
}

@test "ssh-harden users says not to restart sshd when the restore itself fails" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  _tee_fails_from 2
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"do not restart sshd until ${DROPIN} is fixed or removed"* ]]
}

@test "ssh-harden pin says not to restart sshd when the restore itself fails" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  _tee_fails_from 2
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"do not restart sshd until ${DROPIN} is fixed or removed"* ]]
}

@test "ssh-harden users says not to restart sshd when the append fails and the restore fails" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  _tee_fails_from 1
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"do not restart sshd until ${DROPIN} is fixed or removed"* ]]
}

@test "ssh-harden pin re-run verifies pubkeyacceptedalgorithms when it keeps the users line" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 0 ]
  cp "${DROPIN}" "${BATS_TEST_TMPDIR}/before"
  _sshd_out "${KEY}" "sntrup761x25519-sha512" "rsa-sha2-512,rsa-sha2-256" ""
  : > "${CALLS}"
  export SSH_HARDEN_STAGE=pin
  run run_ssh_harden
  [ "$status" -eq 1 ]
  diff "${BATS_TEST_TMPDIR}/before" "${DROPIN}"
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden keys removes a partial key when ssh-keygen fails and there was no old key" {
  rm -f "${KEY}" "${KEY}.pub"
  : > "${STUB_DIR}/keygen_partial"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${KEY}" ]
  [ ! -e "${KEY}.pub" ]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin removes the drop-in when sshd -T lists exactly one hostkey and it is another key" {
  _sshd_out "${_SSH_HARDEN_ETC}/ssh_host_ed25519_key" "sntrup761x25519-sha512" "rsa-sha2-512,rsa-sha2-256" ""
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [[ "$output" == *"lists 1 hostkey line(s)"* ]]
  [[ "$(cat "${CALLS}")" != *systemctl* ]]
}

@test "ssh-harden pin fails when the reload fails and leaves the pin written" {
  printf '1\n' > "${STUB_DIR}/systemctl_rc"
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$(cat "${CALLS}")" == *"systemctl try-reload-or-restart ssh.service"* ]]
  _expected_pin
  diff "${BATS_TEST_TMPDIR}/expected" "${DROPIN}"
}

@test "ssh-harden keys fails when the reload fails" {
  printf '2048\n' > "${STUB_DIR}/bits"
  printf '1\n' > "${STUB_DIR}/systemctl_rc"
  export SSH_HARDEN_STAGE=keys
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$(cat "${CALLS}")" == *"systemctl try-reload-or-restart ssh.service"* ]]
}

@test "ssh-harden users refuses on the default registry, which holds the legacy shared keys" {
  run run_ssh_harden
  [ "$status" -eq 0 ]
  [ -f "${DROPIN}" ]
  # DOTFILES_REPO_ROOT is readonly and already this checkout, so unsetting the seam
  # exercises the production default ${DOTFILES_REPO_ROOT}/keys/ssh.
  unset _SSH_KEYS_REGISTRY
  [ -e "${DOTFILES_REPO_ROOT}/keys/ssh/legacy-shared.home.pub" ]
  export SSH_HARDEN_STAGE=users
  run run_ssh_harden
  [ "$status" -eq 1 ]
  [[ "$output" == *"legacy shared keys still in the registry"* ]]
  [[ "$(cat "${DROPIN}")" != *PubkeyAcceptedAlgorithms* ]]
}
