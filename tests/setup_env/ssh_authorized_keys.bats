#!/usr/bin/env bats

# Covers lib/ssh_authorized_keys.sh: run_authorized_keys (setup_user step).
#
# Every path goes through a seam under BATS_TEST_TMPDIR: _AUTHKEYS_SSH_DIR,
# _SSH_KEYS_REGISTRY, _SSH_KEYS_HOST, and recording stubs for _SYSTEMCTL_BIN and
# _SSHD_LAUNCHCTL_BIN. ssh-keygen is the real binary, used on fixture paths only.

load '../helpers/common.bash'

# Throwaway ed25519 fixture keys, generated once per file; the private halves are
# discarded. setup() copies the public halves into each test's registry.
setup_file() {
  local _n
  mkdir -p "${BATS_FILE_TMPDIR}/keys"
  for _n in alpha.fleet beta.fleet alpha.github stray; do
    ssh-keygen -q -t ed25519 -N "" -C "${_n}@fixture" -f "${BATS_FILE_TMPDIR}/keys/${_n}" < /dev/null
    rm -f "${BATS_FILE_TMPDIR}/keys/${_n}"
  done
}

setup() {
  load_setup_env
  export HOME="${BATS_TEST_TMPDIR}/home"
  export _AUTHKEYS_SSH_DIR="${HOME}/.ssh"
  export _SSH_KEYS_REGISTRY="${BATS_TEST_TMPDIR}/reg"
  export _SSH_KEYS_HOST="testhost-1"
  _SSH_KEYGEN_BIN="$(command -v ssh-keygen)"
  export _SSH_KEYGEN_BIN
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
[ "\$1" = "is-enabled" ] || exit 1
[ -f "${STUB_DIR}/enabled.\$2" ]
EOF
  # launchctl: print succeeds when ${STUB_DIR}/launchd exists.
  cat > "${_SSHD_LAUNCHCTL_BIN}" << EOF
#!/bin/sh
printf 'launchctl %s\n' "\$*" >> "${CALLS}"
[ "\$1" = "print" ] || exit 1
[ -f "${STUB_DIR}/launchd" ]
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

# _gen <name>: copy the fixture public key into the registry as <name>.pub.
_gen() {
  cp "${BATS_FILE_TMPDIR}/keys/$1.pub" "${_SSH_KEYS_REGISTRY}/$1.pub"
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
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  local _a
  _a="$(head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub")"
  { printf 'no-pty,from="10.0.0.1" %s\n' "${_a}"; grep -vxF "${_a}" "$(_ak)"; } > "${BATS_TEST_TMPDIR}/opts"
  cp "${BATS_TEST_TMPDIR}/opts" "$(_ak)"
  # Without prune: reported as dropping options, nothing written.
  run run_authorized_keys
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"(options dropped: no-pty,from=\"10.0.0.1\")"* ]]
  cmp "$(_ak)" "${BATS_TEST_TMPDIR}/opts"
  # With prune: the bare key is written.
  AUTHKEYS_PRUNE=1 run run_authorized_keys
  [ "${status}" -eq 0 ]
  grep -qxF "${_a}" "$(_ak)"
  if grep -q 'no-pty' "$(_ak)"; then false; fi
}

@test "authorized-keys reports a last line without a newline" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  _gen stray
  printf '%s' "$(head -n 1 "${_SSH_KEYS_REGISTRY}/stray.pub")" > "$(_ak)"
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  run run_authorized_keys
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"- $(_fp "${_SSH_KEYS_REGISTRY}/stray.pub") stray@fixture"* ]]
  cmp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
}

@test "authorized-keys blocks on a webauthn line it cannot parse" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  printf 'webauthn-sk-ecdsa-sha2-nistp256@openssh.com AAAAfake blink\n' > "$(_ak)"
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  run run_authorized_keys
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"- unparseable: webauthn-sk-ecdsa-sha2-nistp256@openssh.com AAAAfake blink"* ]]
  cmp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
}

@test "authorized-keys blocks on a garbage line and truncates the report" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  printf 'this is not a key %070d\n' 0 > "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"- unparseable: this is not a key 0000"* ]]
  [[ "${output}" != *"00000000000000000000000000000000000000000000000000"* ]]
}

@test "authorized-keys ignores comment and blank lines" {
  run run_authorized_keys
  { printf '# managed by hand\n\n   \n'; cat "$(_ak)"; } > "${BATS_TEST_TMPDIR}/c"
  cp "${BATS_TEST_TMPDIR}/c" "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"unparseable"* ]]
}

@test "authorized-keys treats CRLF lines as the registry keys" {
  run run_authorized_keys
  # Comment-less lines, so a stray CR lands on the key body itself.
  awk '{printf "%s %s\r\n", $1, $2}' "$(_ak)" > "${BATS_TEST_TMPDIR}/crlf"
  cp "${BATS_TEST_TMPDIR}/crlf" "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"unparseable"* ]]
  [[ "${output}" != *"- SHA256"* ]]
  if grep -q $'\r' "$(_ak)"; then false; fi
}

@test "authorized-keys strips CR from a CRLF registry file" {
  printf '%s\r\n' "$(head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub")" > "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  if grep -q $'\r' "$(_ak)"; then false; fi
}

@test "authorized-keys refuses a registry file with a comment first line" {
  printf '# oops\n%s\n' "$(head -n 1 "${_SSH_KEYS_REGISTRY}/beta.fleet.pub")" > "${_SSH_KEYS_REGISTRY}/beta.fleet.pub"
  run run_authorized_keys
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"beta.fleet.pub"* ]]
  [[ "${output}" == *"does not start with a public key"* ]]
  [ ! -e "$(_ak)" ]
}

@test "authorized-keys refuses a registry line that parses but does not fingerprint" {
  printf 'ssh-ed25519 AAAAnotakey x@y\n' > "${_SSH_KEYS_REGISTRY}/beta.fleet.pub"
  run run_authorized_keys
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"beta.fleet.pub"* ]]
  [[ "${output}" == *"does not start with a public key"* ]]
  [ ! -e "$(_ak)" ]
}

@test "authorized-keys writes a duplicate registry key once" {
  cp "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub" "${_SSH_KEYS_REGISTRY}/dup.fleet.pub"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ "$(wc -l < "$(_ak)")" -eq 4 ]
}

@test "authorized-keys treats AUTHKEYS_PRUNE=0 as unset" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  _gen stray
  head -n 1 "${_SSH_KEYS_REGISTRY}/stray.pub" > "$(_ak)"
  AUTHKEYS_PRUNE=0 run run_authorized_keys
  [ "${status}" -eq 2 ]
  AUTHKEYS_PRUNE=yes run run_authorized_keys
  [ "${status}" -eq 2 ]
}

@test "authorized-keys replaces a symlink whose target already has the text" {
  run run_authorized_keys
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/target"
  chmod 600 "${BATS_TEST_TMPDIR}/target"
  cp "${BATS_TEST_TMPDIR}/target" "${BATS_TEST_TMPDIR}/target.orig"
  rm -f "$(_ak)"
  ln -s "${BATS_TEST_TMPDIR}/target" "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ ! -L "$(_ak)" ]
  [ -f "$(_ak)" ]
  cmp "${BATS_TEST_TMPDIR}/target" "${BATS_TEST_TMPDIR}/target.orig"
}

@test "authorized-keys leaves an existing ssh dir mode alone" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  chmod 755 "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ "$(_mode "${_AUTHKEYS_SSH_DIR}")" = "755" ]
  [[ "${output}" != *"writable"* ]]
}

@test "authorized-keys does not chmod through a symlinked ssh dir" {
  mkdir -p "${BATS_TEST_TMPDIR}/realssh"
  chmod 755 "${BATS_TEST_TMPDIR}/realssh"
  ln -s "${BATS_TEST_TMPDIR}/realssh" "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ "$(_mode "${BATS_TEST_TMPDIR}/realssh")" = "755" ]
  [ -f "${BATS_TEST_TMPDIR}/realssh/authorized_keys" ]
}

@test "authorized-keys keeps both backups when two writes share a second" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  printf 'first\n' > "$(_ak)"
  # Freeze the clock: a date shim on PATH returns a fixed stamp.
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\nprintf 20260101T000000Z\n' > "${BATS_TEST_TMPDIR}/bin/date"
  chmod +x "${BATS_TEST_TMPDIR}/bin/date"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
  AUTHKEYS_PRUNE=1 run run_authorized_keys
  [ "${status}" -eq 0 ]
  printf 'second\n' > "$(_ak)"
  AUTHKEYS_PRUNE=1 run run_authorized_keys
  [ "${status}" -eq 0 ]
  [ "$(printf '%s\n' "${_AUTHKEYS_SSH_DIR}"/authorized_keys.bak-* | wc -l)" -eq 2 ]
  cat "${_AUTHKEYS_SSH_DIR}"/authorized_keys.bak-* | grep -qx first
}

@test "authorized-keys refuses an empty registry" {
  rm -f "${_SSH_KEYS_REGISTRY:?}"/*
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

@test "authorized-keys refuses a registry line with options" {
  printf 'no-pty %s\n' "$(head -n 1 "${_SSH_KEYS_REGISTRY}/beta.fleet.pub")" > "${_SSH_KEYS_REGISTRY}/beta.fleet.pub"
  cp "${_SSH_KEYS_REGISTRY}/beta.fleet.pub" "${BATS_TEST_TMPDIR}/reg-before"
  run run_authorized_keys
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"beta.fleet.pub"* ]]
  [[ "${output}" == *"holds options"* ]]
  [[ "${output}" != *"does not start"* ]]
  [ ! -e "$(_ak)" ]
  cmp "${_SSH_KEYS_REGISTRY}/beta.fleet.pub" "${BATS_TEST_TMPDIR}/reg-before"
}

@test "authorized-keys fails closed on an unreadable existing file" {
  [[ "$(id -u)" -eq 0 ]] && skip "root reads any file"
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub" > "$(_ak)"
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  chmod 000 "$(_ak)"
  run run_authorized_keys
  chmod 600 "$(_ak)"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"cannot read"* ]]
  [[ "${output}" != *"+ SHA256"* ]]
  cmp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  if compgen -G "${_AUTHKEYS_SSH_DIR}/authorized_keys.bak-*"; then false; fi
}

@test "authorized-keys warns about a group or world writable ssh dir" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  chmod 777 "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"writable"* ]]
  [ "$(_mode "${_AUTHKEYS_SSH_DIR}")" = "777" ]
}

@test "authorized-keys warns when only the group write bit is set" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  chmod 720 "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"writable"* ]]
}

@test "authorized-keys warns when only the world write bit is set" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  chmod 702 "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"writable"* ]]
}

@test "authorized-keys does not warn about a 700 ssh dir" {
  mkdir -p "${_AUTHKEYS_SSH_DIR}"
  chmod 700 "${_AUTHKEYS_SSH_DIR}"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"writable"* ]]
}

@test "authorized-keys leaks no globals" {
  run_authorized_keys > /dev/null
  if declare -p _AK_CURRENT > /dev/null 2>&1; then false; fi
  if declare -p _AK_LOST > /dev/null 2>&1; then false; fi
}

@test "authorized-keys rewrites when only a trailing blank line differs" {
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  printf '\n' >> "$(_ak)"
  chmod 600 "$(_ak)"
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"unchanged"* ]]
  compgen -G "${_AUTHKEYS_SSH_DIR}/authorized_keys.bak-*"
  [ "$(wc -l < "$(_ak)")" -eq 4 ]
  [ "$(grep -c '^$' "$(_ak)")" -eq 0 ]
}

@test "authorized-keys skips when neither linux nor macos is set" {
  unset LINUX MACOS
  run run_authorized_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"sshd not enabled"* ]]
  [ ! -e "$(_ak)" ]
  [ ! -s "${CALLS}" ]
}

@test "authorized-keys reports a failed mv and keeps the original" {
  local _real_mv
  _real_mv="$(command -v mv)"
  mkdir -p "${_AUTHKEYS_SSH_DIR}" "${BATS_TEST_TMPDIR}/shim"
  printf '#!/bin/sh\nfor a; do last="$a"; done\ncase "$last" in *authorized_keys) exit 1 ;; esac\nexec %s "$@"\n' "${_real_mv}" > "${BATS_TEST_TMPDIR}/shim/mv"
  chmod +x "${BATS_TEST_TMPDIR}/shim/mv"
  head -n 1 "${_SSH_KEYS_REGISTRY}/alpha.fleet.pub" > "$(_ak)"
  cp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  PATH="${BATS_TEST_TMPDIR}/shim:${PATH}" run run_authorized_keys
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"cannot move"* ]]
  cmp "$(_ak)" "${BATS_TEST_TMPDIR}/before"
  if compgen -G "${_AUTHKEYS_SSH_DIR}/.authorized_keys.*"; then false; fi
}

@test "authorized-keys reports a ssh dir it cannot create" {
  [[ "$(id -u)" -eq 0 ]] && skip "root creates directories anywhere"
  mkdir -p "${BATS_TEST_TMPDIR}/ro"
  chmod 500 "${BATS_TEST_TMPDIR}/ro"
  export _AUTHKEYS_SSH_DIR="${BATS_TEST_TMPDIR}/ro/.ssh"
  run run_authorized_keys
  chmod 700 "${BATS_TEST_TMPDIR}/ro"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"cannot create ${_AUTHKEYS_SSH_DIR}"* ]]
  [ ! -e "${_AUTHKEYS_SSH_DIR}" ]
}
