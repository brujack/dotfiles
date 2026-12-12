#!/usr/bin/env bats

# Covers lib/ssh_authorized_keys.sh: run_authorized_keys (setup_user step).
#
# Every path goes through a seam under BATS_TEST_TMPDIR: _AUTHKEYS_SSH_DIR,
# _SSH_KEYS_REGISTRY, _SSH_KEYS_HOST, and recording stubs for _SYSTEMCTL_BIN and
# _SSHD_LAUNCHCTL_BIN. ssh-keygen is the real binary, used on fixture paths only.

load '../helpers/common.bash'

setup() {
  load_setup_env
  # shellcheck source=/dev/null  # Task 2 wires this lib into setup_env.sh; sourced directly until then
  source "${BATS_TEST_DIRNAME}/../../lib/ssh_authorized_keys.sh"
  export HOME="${BATS_TEST_TMPDIR}/home"
  export _AUTHKEYS_SSH_DIR="${HOME}/.ssh"
  export _SSH_KEYS_REGISTRY="${BATS_TEST_TMPDIR}/reg"
  export _SSH_KEYS_HOST="testhost-1"
  export STUB_DIR="${BATS_TEST_TMPDIR}/stub"
  export _SYSTEMCTL_BIN="${STUB_DIR}/systemctl"
  export _SSHD_LAUNCHCTL_BIN="${STUB_DIR}/launchctl"
  export CALLS="${BATS_TEST_TMPDIR}/calls"
  unset AUTHKEYS_PRUNE
  mkdir -p "${HOME}" "${STUB_DIR}" "${_SSH_KEYS_REGISTRY}"
  : > "${CALLS}"
  # systemctl: is-enabled <unit> succeeds when ${STUB_DIR}/enabled.<unit> exists.
  cat > "${_SYSTEMCTL_BIN}" << EOF
#!/bin/sh
printf 'systemctl %s\n' "\$*" >> "${CALLS}"
[ "\$1" = "is-enabled" ] && [ -f "${STUB_DIR}/enabled.\$2" ]
EOF
  # launchctl: print succeeds when ${STUB_DIR}/launchd exists.
  cat > "${_SSHD_LAUNCHCTL_BIN}" << EOF
#!/bin/sh
printf 'launchctl %s\n' "\$*" >> "${CALLS}"
[ "\$1" = "print" ] && [ -f "${STUB_DIR}/launchd" ]
EOF
  chmod +x "${_SYSTEMCTL_BIN}" "${_SSHD_LAUNCHCTL_BIN}"
  unset MACOS LINUX
  export LINUX=1 PROFILE=laptop
  touch "${STUB_DIR}/enabled.ssh.service"
  _gen alpha.fleet
  _gen beta.fleet
  _gen alpha.github
  cp "${BATS_TEST_DIRNAME}/../../keys/ssh/legacy-shared.home.pub" "${_SSH_KEYS_REGISTRY}/"
  cp "${BATS_TEST_DIRNAME}/../../keys/ssh/legacy-shared.fleet-ed25519.pub" "${_SSH_KEYS_REGISTRY}/"
  cp "${BATS_TEST_DIRNAME}/../../keys/ssh/legacy-shared.github.pub" "${_SSH_KEYS_REGISTRY}/"
}

_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%OLp' "$1"
}
_mtime() {
  stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1"
}

# _gen <name>: RSA-4096 fixture key; its public half lands in the registry as
# <name>.pub, the private half is discarded.
_gen() {
  local _k="${BATS_TEST_TMPDIR}/gen-$1"
  ssh-keygen -q -t rsa -b 4096 -N "" -C "$1@fixture" -f "${_k}" < /dev/null
  cp "${_k}.pub" "${_SSH_KEYS_REGISTRY}/$1.pub"
}

_ak() { printf '%s' "${_AUTHKEYS_SSH_DIR}/authorized_keys"; }

# _fp <pub-file>: SHA256 fingerprint of the file's key.
_fp() {
  ssh-keygen -lf "$1" | awk '{print $2}'
}

@test "authorized-keys renders registry fleet and legacy keys" {
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ "$(wc -l < "$(_ak)")" -eq 4 ]
  for f in alpha.fleet beta.fleet legacy-shared.home legacy-shared.fleet-ed25519; do
    grep -qxF "$(head -n 1 "${_SSH_KEYS_REGISTRY}/${f}.pub")" "$(_ak)"
  done
}

@test "authorized-keys ignores github and legacy github pubs" {
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  if grep -qF "$(awk '{print $2}' "${_SSH_KEYS_REGISTRY}/alpha.github.pub")" "$(_ak)"; then false; fi
  if grep -qF "$(awk '{print $2}' "${_SSH_KEYS_REGISTRY}/legacy-shared.github.pub")" "$(_ak)"; then false; fi
}

@test "authorized-keys mode 600 regular file" {
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ -f "$(_ak)" ]
  [ ! -L "$(_ak)" ]
  [ "$(_mode "$(_ak)")" = "600" ]
  [ "$(_mode "${_AUTHKEYS_SSH_DIR}")" = "700" ]
}

@test "authorized-keys replaces a symlink with a regular file" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  printf '%s\n' "$(head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub")" > "${BATS_TEST_TMPDIR}/target"
  cp "${BATS_TEST_TMPDIR}/target" "${BATS_TEST_TMPDIR}/target.orig"
  ln -s "${BATS_TEST_TMPDIR}/target" "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ ! -L "$(_ak)" ]
  [ -f "$(_ak)" ]
  cmp "${BATS_TEST_TMPDIR}/target" "${BATS_TEST_TMPDIR}/target.orig"
}

@test "authorized-keys backs up before writing" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub" > "$(_ak)"
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  local _bak
  _bak="$(printf '%s\n' "${_AUTHKEYS_SSH_DIR}"/authorized_keys.bak-*)"
  [ -f "${_bak}" ]
  [[ "${_bak}" =~ authorized_keys\.bak-[0-9]{8}T[0-9]{6}Z$ ]]
  cmp "${_bak}" "${BATS_TEST_TMPDIR}/before"
}

@test "authorized-keys unchanged writes nothing" {
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  local _m1
  _m1="$(_mtime "$(_ak)")"
  sleep 1.1
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"unchanged"* ]]
  [ "$(_mtime "$(_ak)")" = "${_m1}" ]
  if compgen -G "${_AUTHKEYS_SSH_DIR}/authorized_keys.bak-*"; then false; fi
}

@test "authorized-keys rewrites a mode 400 file" {
  run run_authorized_keys
  chmod 400 "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ "$(_mode "$(_ak)")" = "600" ]
  compgen -G "${_AUTHKEYS_SSH_DIR}/authorized_keys.bak-*"
}

@test "authorized-keys reports added and removed fingerprints" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  _gen stray
  head -n 1 "${_SSH_KEYS_REGISTRY}/stray.pub" > "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"+ $(_fp "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub") alpha.fleet@fixture"* ]]
  [[ "${output}" == *"- $(_fp "${_SSH_KEYS_REGISTRY}/stray.pub") stray@fixture"* ]]
}

@test "authorized-keys without prune writes nothing and returns 2" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  _gen stray
  head -n 1 "${_SSH_KEYS_REGISTRY}/stray.pub" > "$(_ak)"
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  run run_authorized_keys
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"re-run with --prune"* ]]
  cmp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  if compgen -G "${_AUTHKEYS_SSH_DIR}/authorized_keys.bak-*"; then false; fi
}

@test "authorized-keys with prune removes the extra key" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  _gen stray
  head -n 1 "${_SSH_KEYS_REGISTRY}/stray.pub" > "$(_ak)"
  export AUTHKEYS_PRUNE=1
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  if grep -qF "$(awk '{print $2}' "${_SSH_KEYS_REGISTRY}/stray.pub")" "$(_ak)"; then false; fi
  [ "$(wc -l < "$(_ak)")" -eq 4 ]
  compgen -G "${_AUTHKEYS_SSH_DIR}/authorized_keys.bak-*"
}

@test "authorized-keys matches a key line with options" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  # Re-wrap alpha's line in options: same key, so no add and no removal.
  local _a
  _a="$(head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub")"
  { printf 'no-pty,from="10.0.0.1" %s\n' "${_a}"; grep -vxF "${_a}" "$(_ak)"; } > "${BATS_TEST_TMPDIR}/opts"
  cp "${BATS_TEST_TMPDIR}/opts" "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"- SHA256"* ]]
  [[ "${output}" != *"+ SHA256"* ]]
}

@test "authorized-keys refuses an empty registry" {
  rm -f "${_SSH_KEYS_REGISTRY}"/*
  run run_authorized_keys
  [ "${status}" -eq 1 ]
  [ ! -e "$(_ak)" ]
}

@test "authorized-keys skips when sshd disabled on linux" {
  rm -f "${STUB_DIR}/enabled.ssh.service"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"sshd not enabled"* ]]
  [ ! -e "$(_ak)" ]
}

@test "authorized-keys runs when only ssh.socket enabled" {
  rm -f "${STUB_DIR}/enabled.ssh.service"
  touch "${STUB_DIR}/enabled.ssh.socket"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ -f "$(_ak)" ]
}

@test "authorized-keys skips when launchd has no sshd on macos" {
  unset LINUX
  export MACOS=1
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"sshd not enabled"* ]]
  [ ! -e "$(_ak)" ]
  touch "${STUB_DIR}/launchd"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ -f "$(_ak)" ]
  grep -qxF 'launchctl print system/com.openssh.sshd' "${CALLS}"
}

@test "authorized-keys never enables sshd" {
  run run_authorized_keys
  run run_authorized_keys
  [ -s "${CALLS}" ]
  if grep -vE '^systemctl is-enabled ssh\.(service|socket)$|^launchctl print ' "${CALLS}"; then false; fi
}

@test "authorized-keys skips an unknown profile" {
  export PROFILE=unknown
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"testhost is not a dotfiles-owned machine"* ]]
  [ ! -s "${CALLS}" ]
  [ ! -e "$(_ak)" ]
  unset PROFILE
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ ! -s "${CALLS}" ]
  [ ! -e "$(_ak)" ]
}

@test "registry holds legacy-shared.fleet-ed25519.pub" {
  [ -f "${BATS_TEST_DIRNAME}/../../keys/ssh/legacy-shared.fleet-ed25519.pub" ]
  run ssh-keygen -lf "${BATS_TEST_DIRNAME}/../../keys/ssh/legacy-shared.fleet-ed25519.pub"
  [ "${status}" -eq 0 ]
}
