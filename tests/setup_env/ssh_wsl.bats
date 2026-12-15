#!/usr/bin/env bats

# Covers lib/ssh_wsl.sh: run_wsl_sshd_dropin writes the cruncher WSL sshd drop-in.
#
# Every path and binary goes through a seam under BATS_TEST_TMPDIR (_SSH_HARDEN_ETC,
# _SSHD_BIN, _SYSTEMCTL_BIN). tests/mocks/sudo execs the real command, so nothing may
# reach the real /etc/ssh; it also logs each invocation to MOCK_CALLS_FILE.

load '../helpers/common.bash'

setup() {
  load_setup_env
  load_mocks
  export HOME="${BATS_TEST_TMPDIR}/home"
  export STUB_DIR="${BATS_TEST_TMPDIR}/stub"
  export _SSH_HARDEN_ETC="${BATS_TEST_TMPDIR}/etc/ssh"
  export _SSHD_BIN="${STUB_DIR}/sshd"
  export _SYSTEMCTL_BIN="${STUB_DIR}/systemctl"
  export CALLS="${BATS_TEST_TMPDIR}/calls"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export LINUX=1
  unset MACOS
  export PROFILE="wsl2_workstation"
  DROPIN="${_SSH_HARDEN_ETC}/sshd_config.d/20-dotfiles-cruncher.conf"
  WANT=$'PasswordAuthentication no\nKbdInteractiveAuthentication no\n'
  mkdir -p "${HOME}" "${STUB_DIR}" "${_SSH_HARDEN_ETC}/sshd_config.d"
  : > "${CALLS}"
  : > "${MOCK_CALLS_FILE}"
  printf '0\n' > "${STUB_DIR}/sshd_check_rc"
  cat > "${_SSHD_BIN}" << STUB
#!/bin/sh
printf 'sshd %s\n' "\$*" >> "${CALLS}"
exit "\$(cat "${STUB_DIR}/sshd_check_rc")"
STUB
  # is-enabled answers from enabled_rc; every other verb is recorded and succeeds.
  cat > "${_SYSTEMCTL_BIN}" << STUB
#!/bin/sh
case "\$1" in
  is-enabled) exit "\$(cat "${STUB_DIR}/enabled_rc")" ;;
esac
printf 'systemctl %s\n' "\$*" >> "${CALLS}"
[ -f "${STUB_DIR}/reload_rc" ] && exit "\$(cat "${STUB_DIR}/reload_rc")"
exit 0
STUB
  printf '0\n' > "${STUB_DIR}/enabled_rc"
  chmod +x "${_SSHD_BIN}" "${_SYSTEMCTL_BIN}"
}

@test "writes exactly the two lines, mode 644, then reloads once" {
  run run_wsl_sshd_dropin
  [ "$status" -eq 0 ]
  [ "$(cat "${DROPIN}"; printf x)" = "${WANT}x" ]
  [ "$(stat -c %a "${DROPIN}" 2> /dev/null || stat -f %Lp "${DROPIN}")" = "644" ]
  [ "$(grep -c 'try-reload-or-restart ssh.service' "${CALLS}")" -eq 1 ]
  [ "$(grep -c '^sshd -t' "${CALLS}")" -eq 1 ]
  [[ "$output" == *"ssh: wrote ${DROPIN}"* ]]
}

@test "second run with identical bytes writes nothing and does not reload" {
  run_wsl_sshd_dropin
  : > "${CALLS}"
  : > "${MOCK_CALLS_FILE}"
  run run_wsl_sshd_dropin
  [ "$status" -eq 0 ]
  [[ "$output" == *"unchanged"* ]]
  [ "$(command grep -c 'tee' "${MOCK_CALLS_FILE}")" -eq 0 ]
  [ ! -s "${CALLS}" ]
}

@test "different existing bytes are rewritten" {
  printf 'PasswordAuthentication yes\n' > "${DROPIN}"
  run run_wsl_sshd_dropin
  [ "$status" -eq 0 ]
  [ "$(cat "${DROPIN}"; printf x)" = "${WANT}x" ]
}

@test "another profile writes nothing and is silent" {
  export PROFILE="linux_workstation"
  run run_wsl_sshd_dropin
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "${DROPIN}" ]
}

@test "LINUX unset writes nothing and is silent" {
  unset LINUX
  run run_wsl_sshd_dropin
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -e "${DROPIN}" ]
}

@test "sshd disabled writes nothing and logs the skip" {
  printf '1\n' > "${STUB_DIR}/enabled_rc"
  run run_wsl_sshd_dropin
  [ "$status" -eq 0 ]
  [[ "$output" == *"ssh: sshd is not enabled; not writing the WSL drop-in"* ]]
  [ ! -e "${DROPIN}" ]
  [ ! -s "${CALLS}" ]
}

@test "failing sshd -t with no previous file leaves none and fails" {
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  run run_wsl_sshd_dropin
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [ "$(command grep -c 'try-reload-or-restart' "${CALLS}")" -eq 0 ]
}

@test "failing sshd -t with a previous file restores its bytes" {
  printf 'previous bytes\n' > "${DROPIN}"
  printf '1\n' > "${STUB_DIR}/sshd_check_rc"
  run run_wsl_sshd_dropin
  [ "$status" -eq 1 ]
  [ "$(cat "${DROPIN}")" = "previous bytes" ]
  [ "$(command grep -c 'try-reload-or-restart' "${CALLS}")" -eq 0 ]
}

@test "a failing write fails, leaves no file and runs neither sshd -t nor a reload" {
  export MOCK_TEE_EXIT=1
  run run_wsl_sshd_dropin
  [ "$status" -eq 1 ]
  [ ! -e "${DROPIN}" ]
  [ "$(command grep -c -e '^sshd' -e 'try-reload' "${CALLS}")" -eq 0 ]
}

@test "a failing reload returns 1 and keeps the written file" {
  printf '1\n' > "${STUB_DIR}/reload_rc"
  run run_wsl_sshd_dropin
  [ "$status" -eq 1 ]
  [ "$(cat "${DROPIN}"; printf x)" = "${WANT}x" ]
}

@test "a failed restore returns 1 and says not to restart sshd" {
  printf 'previous bytes\n' > "${DROPIN}"
  export MOCK_TEE_EXIT=1
  run run_wsl_sshd_dropin
  [ "$status" -eq 1 ]
  [[ "$output" == *"do not restart sshd until ${DROPIN} is fixed or removed"* ]]
}

@test "an unreadable existing drop-in returns 1 and writes nothing" {
  [ "$(id -u)" -ne 0 ] || skip "root reads a mode-000 file"
  printf 'previous bytes\n' > "${DROPIN}"
  chmod 000 "${DROPIN}"
  run run_wsl_sshd_dropin
  chmod 644 "${DROPIN}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not read ${DROPIN}"* ]]
  [ "$(cat "${DROPIN}")" = "previous bytes" ]
  [ "$(command grep -c 'tee' "${MOCK_CALLS_FILE}")" -eq 0 ]
}

teardown() {
  assert_no_real_root_paths || return 1
}
