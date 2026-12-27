#!/usr/bin/env bats

# Covers config/systemd/repo-sessions.service and lib/repo_sessions.sh:
# install_repo_sessions and _doctor_check_repo_sessions.
#
# No test reaches real systemctl, loginctl, tmux or sudo: every binary goes through
# a seam (_SYSTEMCTL_BIN, _LOGINCTL_BIN, _TMUX_BIN) to a recording stub, and
# tests/mocks/sudo execs the stub path it is given. All stubs append to one calls
# file (MOCK_CALLS_FILE) so the relative order of calls can be asserted.
# Two exceptions blank BATS_TEST_TMPDIR, so that the seams are ignored: "sudo never
# runs the _LOGINCTL_BIN seam outside bats" and "oomd: the seams are ignored outside
# bats". The programs then resolve by name to recorders that the test puts first on
# PATH. The second also reads, never writes, the real systemd-oomd files.

load '../helpers/common.bash'

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/calls"
  : > "${MOCK_CALLS_FILE}"
  export HOME="${BATS_TEST_TMPDIR}/home"
  export USER="tester"
  mkdir -p "${HOME}"
  # The lib reads these at call time; point link sources at this checkout.
  PERSONAL_GITREPOS="$(dirname "${REPO_ROOT}")"
  DOTFILES="$(basename "${REPO_ROOT}")"
  export PERSONAL_GITREPOS DOTFILES

  export STUB_DIR="${BATS_TEST_TMPDIR}/stub"
  mkdir -p "${STUB_DIR}"
  printf 'no\n' > "${STUB_DIR}/linger"
  : > "${STUB_DIR}/sessions"
  _write_stubs

  export _SYSTEMCTL_BIN="${STUB_DIR}/systemctl"
  export _LOGINCTL_BIN="${STUB_DIR}/loginctl"
  export _TMUX_BIN="${STUB_DIR}/tmux"
  export _SYSTEMD_USER_DIR="${HOME}/.config/systemd/user"
  # R3 writes under /etc and reads /usr/lib; both point into the fixture. The
  # packaged file is absent unless a test makes it (_ubuntu_oomd).
  export _OOMD_STOCK="${BATS_TEST_TMPDIR}/usr/10-oomd-user-service-defaults.conf"
  export _OOMD_DROPIN="${BATS_TEST_TMPDIR}/etc/user@.service.d/50-no-pressure-kill.conf"
  # Doctor reads live Claudes from a fixture /proc and reaches rex only through the mock.
  export _PROC_ROOT="${BATS_TEST_TMPDIR}/proc"
  mkdir -p "${_PROC_ROOT}"
  export _REX_BIN="${REPO_ROOT}/tests/mocks/rex"
  export MOCK_REX_LOG="${BATS_TEST_TMPDIR}/rex-log"
  : > "${MOCK_REX_LOG}"

  export REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/repo-sessions.sh"
  cat > "${REPO_SESSIONS_FILE}" <<'EOF'
declare -A REPO_SESSIONS=(
  [claude]="etch-cli dotfiles"
  [workstation]="terraform_ansible/ansible"
)
EOF
  export _REPO_SESSION_HOST="claude"

  # OS vars are not set by load_setup_env; a developer shell may export either.
  unset MACOS LINUX UBUNTU
  UNIT_SRC="${REPO_ROOT}/config/systemd/repo-sessions.service"
  LIMIT_SRC="${REPO_ROOT}/config/systemd/tmux-spawn-memory.conf"
  LIMIT_DEST="${_SYSTEMD_USER_DIR}/tmux-spawn-.scope.d/memory.conf"
  OOMD_SRC="${REPO_ROOT}/config/systemd/user-no-pressure-kill.conf"
  # The chmod mock logged the stub setup above; start every test from an empty record.
  : > "${MOCK_CALLS_FILE}"
}

teardown() {
  assert_no_real_root_paths || return 1
}

# Recording stubs. systemctl state lives in files under STUB_DIR: `enabled` exists
# once `enable` ran, `failed` makes is-failed report failed. STUB_FAIL_ARGS is a
# substring of the joined argv; a matching call records itself then exits 1.
_write_stubs() {
  cat > "${STUB_DIR}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "${MOCK_CALLS_FILE}"
[[ -n "${STUB_FAIL_ARGS:-}" && "$*" == *"${STUB_FAIL_ARGS}"* ]] && exit 1
# systemd-oomd: the value of user@<uid>.service is in oomd_value (`kill` until a
# system daemon-reload, which oomd_stuck makes useless).
# Like the real one, `show` answers only for the properties it is asked for: -P prints
# the bare value, -p prints NAME=value, and an unknown name prints nothing.
_value="$(cat "${STUB_DIR}/oomd_value" 2>/dev/null || printf 'kill')"
case "$*" in
  "show user@${UID}.service -P ManagedOOMMemoryPressure") printf '%s\n' "${_value}"; exit 0 ;;
  "show user@${UID}.service -p ManagedOOMMemoryPressure")
    printf 'ManagedOOMMemoryPressure=%s\n' "${_value}"; exit 0 ;;
  "show user@"*) exit 0 ;;
  daemon-reload) [[ -e "${STUB_DIR}/oomd_stuck" ]] || printf 'auto\n' > "${STUB_DIR}/oomd_value"; exit 0 ;;
  "is-active systemd-oomd")
    if [[ -e "${STUB_DIR}/oomd_active" ]]; then printf 'active\n'; exit 0; fi
    printf 'inactive\n'; exit 3 ;;
  # Scopes: `scopes` is the listing; show_<unit> holds one unit's properties, and
  # a unit without that file is gone, which systemd reports as below with rc 0.
  "--user list-units "*) cat "${STUB_DIR}/scopes" 2>/dev/null; exit 0 ;;
  "--user show "*)
    _all="$(cat "${STUB_DIR}/show_$3" 2>/dev/null \
      || printf 'ActiveState=inactive\nOOMPolicy=\nMemoryMax=infinity\nMemorySwapMax=infinity\n')"
    while IFS= read -r _line; do
      [[ " $* " == *" -p ${_line%%=*} "* ]] && printf '%s\n' "${_line}"
    done <<< "${_all}"
    exit 0 ;;
esac
case "$2" in
  is-enabled)
    if [[ -e "${STUB_DIR}/enabled_word" ]]; then cat "${STUB_DIR}/enabled_word"; exit 0; fi
    if [[ -e "${STUB_DIR}/enabled" ]]; then printf 'enabled\n'; exit 0; fi
    printf 'linked\n'; exit 1 ;;
  is-failed)
    if [[ -e "${STUB_DIR}/failed" ]]; then printf 'failed\n'; exit 0; fi
    printf 'active\n'; exit 1 ;;
  is-active)
    if [[ -e "${STUB_DIR}/active_$3" ]]; then printf 'active\n'; exit 0; fi
    printf 'inactive\n'; exit 3 ;;
  enable) : > "${STUB_DIR}/enabled" ;;
esac
exit 0
EOF
  cat > "${STUB_DIR}/loginctl" <<'EOF'
#!/usr/bin/env bash
printf 'loginctl %s\n' "$*" >> "${MOCK_CALLS_FILE}"
[[ -n "${STUB_FAIL_ARGS:-}" && "$*" == *"${STUB_FAIL_ARGS}"* ]] && exit 1
case "$1" in
  show-user) printf 'Linger=%s\n' "$(cat "${STUB_DIR}/linger")" ;;
  enable-linger) printf 'yes\n' > "${STUB_DIR}/linger" ;;
esac
exit 0
EOF
  cat > "${STUB_DIR}/tmux" <<'EOF'
#!/usr/bin/env bash
printf 'tmux %s\n' "$*" >> "${MOCK_CALLS_FILE}"
if [[ "$1" == has-session ]]; then
  grep -qxF -- "${3#=}" "${STUB_DIR}/sessions"
  exit $?
fi
exit 0
EOF
  chmod +x "${STUB_DIR}/systemctl" "${STUB_DIR}/loginctl" "${STUB_DIR}/tmux"
}

# _line_of <fixed-string>: first line number in the calls file containing it.
_line_of() {
  grep -nF -- "$1" "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1
}

_set_sessions() { printf '%s\n' "$@" > "${STUB_DIR}/sessions"; }

# Make this an Ubuntu host: the packaged systemd-oomd setting exists.
_ubuntu_oomd() {
  mkdir -p "$(dirname "${_OOMD_STOCK}")"
  printf '[Service]\nManagedOOMMemoryPressure=kill\n' > "${_OOMD_STOCK}"
}

# ── unit file ────────────────────────────────────────────────────────────────

@test "unit: carries KillMode=process, TimeoutStartSec=180 and an ExecStart with no dash prefix" {
  grep -qx 'KillMode=process' "${UNIT_SRC}"
  grep -qx 'TimeoutStartSec=180' "${UNIT_SRC}"
  grep -qx 'ExecStart=%h/.local/bin/repo-session --detached --all --boot' "${UNIT_SRC}"
  run ! grep -q '^ExecStart=-' "${UNIT_SRC}"
}

@test "unit: matches R11 line for line" {
  grep -qx 'Type=oneshot' "${UNIT_SRC}"
  grep -qx 'RemainAfterExit=yes' "${UNIT_SRC}"
  grep -qxF "ExecStartPre=-/usr/bin/timeout 60 /bin/sh -c 'until nc -z -w 1 api.anthropic.com 443; do sleep 1; done'" "${UNIT_SRC}"
  grep -qx 'WantedBy=default.target' "${UNIT_SRC}"
}

@test "unit: systemd-analyze --user verify passes" {
  command -v systemd-analyze > /dev/null 2>&1 \
    || skip "systemd-analyze not available on this platform"
  # verify wants the ExecStart target to exist; give it a stand-in under a fixture HOME.
  mkdir -p "${HOME}/.local/bin"
  printf '#!/bin/sh\n' > "${HOME}/.local/bin/repo-session"
  chmod +x "${HOME}/.local/bin/repo-session"
  # --user needs a runtime folder; a login session exports one, the pre-push hook does not.
  mkdir -p "${BATS_TEST_TMPDIR}/run"
  run env XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}/run" systemd-analyze --user verify "${UNIT_SRC}"
  [ "$status" -eq 0 ]
}

# ── memory limit files ───────────────────────────────────────────────────────

# _settings <file>: its lines without comments and blanks.
_settings() { grep -vE '^[[:space:]]*(#|$)' "$1"; }

@test "limit file: exactly the scope settings of R1" {
  [ "$(_settings "${REPO_ROOT}/config/systemd/tmux-spawn-memory.conf")" = \
    $'[Scope]\nOOMPolicy=continue\nMemoryMax=25%\nMemorySwapMax=8G' ]
}

@test "oomd file: exactly the service setting of R3" {
  [ "$(_settings "${REPO_ROOT}/config/systemd/user-no-pressure-kill.conf")" = \
    $'[Service]\nManagedOOMMemoryPressure=auto' ]
}

# ── installer ────────────────────────────────────────────────────────────────

@test "install: macOS links only home-lan-probe" {
  export MACOS=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${HOME}/.local/bin/home-lan-probe")" = "${REPO_ROOT}/bin/home-lan-probe" ]
  [ ! -e "${HOME}/.ssh/known_hosts_home" ]
  [ ! -L "${HOME}/.ssh/known_hosts_home" ]
  [ ! -e "${HOME}/.local/bin/repo-session" ]
  [ ! -e "${_SYSTEMD_USER_DIR}" ]
  run ! grep -qE '^(systemctl|loginctl|sudo) ' "${MOCK_CALLS_FILE}"
}

@test "install: macOS does no Linux install on a listed host name" {
  export MACOS=1 _REPO_SESSION_HOST=claude
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ ! -e "${HOME}/.local/bin/repo-session" ]
  run ! grep -qE '^(systemctl|loginctl|sudo) ' "${MOCK_CALLS_FILE}"
}

@test "install: Linux host without a list entry gets nothing" {
  export LINUX=1 _REPO_SESSION_HOST=unlisted
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ ! -e "${HOME}/.local/bin" ]
  [ ! -e "${_SYSTEMD_USER_DIR}" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "install: Linux host with an unreadable list gets nothing and says so" {
  export LINUX=1 REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/absent.sh"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"cannot read the session list"*"absent.sh"* ]]
  [ ! -e "${HOME}/.local/bin" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "install: a session list with a syntax error is not a host without an entry" {
  export LINUX=1 REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/broken.sh"
  printf 'declare -A REPO_SESSIONS=(\n' > "${REPO_SESSIONS_FILE}"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"cannot read the session list"*"broken.sh"* ]]
  [ ! -e "${HOME}/.local/bin" ]
}

@test "install: a list that names no host at all is broken too" {
  export LINUX=1 REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/typo.sh"
  local _body
  for _body in '' 'declare -A REPO_SESSION=([claude]="dotfiles")'; do
    printf '%s\n' "${_body}" > "${REPO_SESSIONS_FILE}"
    run install_repo_sessions
    [ "$status" -eq 1 ]
    [[ "${output}" == *"cannot read the session list"* ]]
  done
}

@test "install: neither macOS nor Linux gets nothing" {
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ ! -e "${HOME}/.local/bin" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "install: Linux listed host links repo-session and the unit" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${HOME}/.local/bin/repo-session")" = "${REPO_ROOT}/bin/repo-session" ]
  [ "$(readlink "${_SYSTEMD_USER_DIR}/repo-sessions.service")" = "${UNIT_SRC}" ]
  [ ! -e "${HOME}/.local/bin/home-lan-probe" ]
}

@test "install: host name defaults to hostname -s when the seam is unset" {
  export LINUX=1 MOCK_HOSTNAME_OUTPUT=workstation
  unset _REPO_SESSION_HOST
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ -L "${HOME}/.local/bin/repo-session" ]
}

@test "install: list path defaults under PERSONAL_GITREPOS/DOTFILES when the seam is unset" {
  export LINUX=1
  unset REPO_SESSIONS_FILE
  # REPO_ROOT's own config/repo-sessions.sh lists claude.
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ -L "${HOME}/.local/bin/repo-session" ]
}

@test "install: enables linger only when Linger=no" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  grep -qx 'loginctl show-user tester -p Linger' "${MOCK_CALLS_FILE}"
  grep -qx 'sudo '"${STUB_DIR}"'/loginctl enable-linger tester' "${MOCK_CALLS_FILE}"
  grep -qx 'loginctl enable-linger tester' "${MOCK_CALLS_FILE}"
}

@test "install: sudo never runs the _LOGINCTL_BIN seam outside bats" {
  export LINUX=1
  # The seam points at a recorder that would log SEAM-RAN. Guard failure
  # (seam honoured under sudo) records that line; the production name must
  # instead resolve to the test-local recorder in ${_mockbin}, never a real loginctl.
  local _seam="${BATS_TEST_TMPDIR}/seam-loginctl"
  printf '#!/usr/bin/env bash\nprintf "SEAM-RAN %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${_seam}"
  chmod +x "${_seam}"
  local _mockbin="${BATS_TEST_TMPDIR}/mockbin"
  mkdir -p "${_mockbin}"
  printf '#!/usr/bin/env bash\nprintf "loginctl %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\n[[ "$1" == show-user ]] && printf "Linger=no\\n"\nexit 0\n' > "${_mockbin}/loginctl"
  chmod +x "${_mockbin}/loginctl"
  # Outside bats the oomd seams are ignored too, and that step would name /etc.
  # It has its own test of this ("oomd: the seams are ignored outside bats").
  _repo_sessions_stop_oomd() { return 0; }
  PATH="${_mockbin}:${PATH}" BATS_TEST_TMPDIR='' _LOGINCTL_BIN="${_seam}" run install_repo_sessions
  [ "$status" -eq 0 ]
  grep -qx 'sudo loginctl enable-linger tester' "${MOCK_CALLS_FILE}"
  run ! grep -q 'SEAM-RAN' "${MOCK_CALLS_FILE}"
  run ! grep -F "sudo ${_seam}" "${MOCK_CALLS_FILE}"
}

@test "install: leaves linger alone when Linger=yes" {
  export LINUX=1
  printf 'yes\n' > "${STUB_DIR}/linger"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  run ! grep -q 'enable-linger' "${MOCK_CALLS_FILE}"
  run ! grep -q '^sudo ' "${MOCK_CALLS_FILE}"
}

@test "install: the unit is enabled after daemon-reload and never started" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  grep -qx 'systemctl --user daemon-reload' "${MOCK_CALLS_FILE}"
  grep -qx 'systemctl --user enable repo-sessions.service' "${MOCK_CALLS_FILE}"
  [ "$(_line_of 'systemctl --user daemon-reload')" -lt "$(_line_of 'systemctl --user enable')" ]
  run ! grep -qE 'systemctl .*(start|restart)' "${MOCK_CALLS_FILE}"
  [ -e "${STUB_DIR}/enabled" ]
}

@test "install: loginctl enable-linger is recorded before systemctl --user enable (N1 order)" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  local _linger _enable
  _linger="$(_line_of 'loginctl enable-linger')"
  _enable="$(_line_of 'systemctl --user enable')"
  [ -n "${_linger}" ]
  [ -n "${_enable}" ]
  [ "${_linger}" -lt "${_enable}" ]
}

@test "install: creates the systemd user dir when absent" {
  export LINUX=1
  [ ! -d "${_SYSTEMD_USER_DIR}" ]
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ -d "${_SYSTEMD_USER_DIR}" ]
}

@test "install: rex-restart is linked on a listed Linux host" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${HOME}/.local/bin/rex-restart")" = "${REPO_ROOT}/bin/rex-restart" ]
}

@test "install: rex-restart is not linked on a Linux host without an entry" {
  export LINUX=1 _REPO_SESSION_HOST=unlisted
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ ! -e "${HOME}/.local/bin/rex-restart" ]
  [ ! -L "${HOME}/.local/bin/rex-restart" ]
}

@test "install: rex-restart link is idempotent on a second run" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${HOME}/.local/bin/rex-restart")" = "${REPO_ROOT}/bin/rex-restart" ]
}

@test "install: a second run makes no sudo call and no new enable" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  : > "${MOCK_CALLS_FILE}"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  run ! grep -q '^sudo ' "${MOCK_CALLS_FILE}"
  run ! grep -q 'enable-linger' "${MOCK_CALLS_FILE}"
  run ! grep -qx 'systemctl --user enable repo-sessions.service' "${MOCK_CALLS_FILE}"
  [ "$(readlink "${_SYSTEMD_USER_DIR}/repo-sessions.service")" = "${UNIT_SRC}" ]
}

@test "install: never creates, kills or restarts a tmux session" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  run ! grep -q '^tmux ' "${MOCK_CALLS_FILE}"
}

@test "install: failed repo-session link returns 1 naming the step" {
  export LINUX=1 MOCK_LN_EXIT=1
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"repo-session"*"link"* ]]
  run ! grep -q 'systemctl' "${MOCK_CALLS_FILE}"
}

@test "install: failed macOS link returns 1 naming the step" {
  export MACOS=1 MOCK_LN_EXIT=1
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"home-lan-probe"* ]]
}

@test "install: macOS cannot create ~/.local/bin returns 1" {
  export MACOS=1
  : > "${HOME}/.local"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"mkdir"* ]]
}

@test "install: Linux cannot create ~/.local/bin returns 1" {
  export LINUX=1
  : > "${HOME}/.local"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"mkdir"* ]]
}

@test "install: unreadable linger state returns 1 and does not enable the unit" {
  export LINUX=1 STUB_FAIL_ARGS="show-user"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"linger"* ]]
  run ! grep -q 'systemctl --user enable' "${MOCK_CALLS_FILE}"
}

@test "install: failed enable-linger returns 1 and does not enable the unit" {
  export LINUX=1 STUB_FAIL_ARGS="enable-linger"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"enable-linger"* ]]
  run ! grep -q 'systemctl --user enable' "${MOCK_CALLS_FILE}"
}

@test "install: cannot create the systemd user dir returns 1" {
  export LINUX=1
  mkdir -p "${HOME}/.config"
  : > "${HOME}/.config/systemd"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"systemd"* ]]
  run ! grep -q 'systemctl' "${MOCK_CALLS_FILE}"
}

@test "install: failed unit link returns 1 naming the step" {
  export LINUX=1
  safe_link() { [[ "$2" == *repo-sessions.service ]] && return 1; command ln -sf "$1" "$2"; }
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"repo-sessions.service"* ]]
  run ! grep -q 'systemctl --user enable' "${MOCK_CALLS_FILE}"
}

@test "install: failed daemon-reload returns 1 and does not enable" {
  export LINUX=1 STUB_FAIL_ARGS="daemon-reload"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"daemon-reload"* ]]
  run ! grep -q 'systemctl --user enable' "${MOCK_CALLS_FILE}"
}

@test "install: failed enable returns 1 naming the step" {
  export LINUX=1 STUB_FAIL_ARGS="enable repo-sessions.service"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"enable"* ]]
}

# ── memory limit install ─────────────────────────────────────────────────────

@test "install: Linux listed host links the scope limit, then reloads the user manager once" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${LIMIT_DEST}")" = "${LIMIT_SRC}" ]
  [ "$(grep -cx 'systemctl --user daemon-reload' "${MOCK_CALLS_FILE}")" -eq 1 ]
  [ "$(_line_of "${LIMIT_DEST}")" -lt "$(_line_of 'systemctl --user daemon-reload')" ]
}

@test "install: links the scope limit also when the unit is already enabled" {
  export LINUX=1
  : > "${STUB_DIR}/enabled"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${LIMIT_DEST}")" = "${LIMIT_SRC}" ]
  grep -qx 'systemctl --user daemon-reload' "${MOCK_CALLS_FILE}"
}

@test "install: a second run does not link the scope limit again" {
  export LINUX=1
  run install_repo_sessions
  [ "$status" -eq 0 ]
  : > "${MOCK_CALLS_FILE}"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ "$(readlink "${LIMIT_DEST}")" = "${LIMIT_SRC}" ]
  run ! grep -qE '^(ln|mv|rm) ' "${MOCK_CALLS_FILE}"
}

@test "install: cannot create the scope limit dir returns 1 before any reload" {
  export LINUX=1
  mkdir -p "${_SYSTEMD_USER_DIR}"
  : > "${_SYSTEMD_USER_DIR}/tmux-spawn-.scope.d"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"mkdir failed"*"tmux-spawn-memory.conf"* ]] || return 1
  run ! grep -q 'daemon-reload' "${MOCK_CALLS_FILE}"
}

@test "install: failed scope limit link returns 1 before any reload" {
  export LINUX=1
  safe_link() { [[ "$2" == *memory.conf ]] && return 1; command ln -sf "$1" "$2"; }
  run install_repo_sessions
  [ "$status" -eq 1 ]
  [[ "${output}" == *"cannot link tmux-spawn-memory.conf"* ]] || return 1
  run ! grep -q 'daemon-reload' "${MOCK_CALLS_FILE}"
}

# ── systemd-oomd ─────────────────────────────────────────────────────────────

# _written: the fixture /etc file holds exactly this repo's content.
_written() { cmp -s "${OOMD_SRC}" "${_OOMD_DROPIN}"; }

@test "oomd: writes the file with sudo, then reloads the system manager" {
  _ubuntu_oomd
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  _written
  grep -qx "sudo tee ${_OOMD_DROPIN}" "${MOCK_CALLS_FILE}"
  grep -qx "sudo ${_SYSTEMCTL_BIN} daemon-reload" "${MOCK_CALLS_FILE}"
  [ "$(_line_of 'sudo tee')" -lt "$(_line_of 'daemon-reload')" ]
}

@test "oomd: no packaged setting says so and does nothing" {
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  [ "${output}" = "systemd-oomd: skipped (no packaged setting for user@.service)" ]
  [ ! -e "${_OOMD_DROPIN}" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "oomd: a second run writes nothing and does not reload" {
  _ubuntu_oomd
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  : > "${MOCK_CALLS_FILE}"
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  run ! grep -qE '^sudo |daemon-reload' "${MOCK_CALLS_FILE}"
}

@test "oomd: a file with other content is written again" {
  _ubuntu_oomd
  mkdir -p "$(dirname "${_OOMD_DROPIN}")"
  printf '[Service]\nManagedOOMMemoryPressure=kill\n' > "${_OOMD_DROPIN}"
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  _written
}

@test "oomd: right file but the value still kill reloads without writing" {
  _ubuntu_oomd
  mkdir -p "$(dirname "${_OOMD_DROPIN}")"
  command cp "${OOMD_SRC}" "${_OOMD_DROPIN}"
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  grep -qx "sudo ${_SYSTEMCTL_BIN} daemon-reload" "${MOCK_CALLS_FILE}"
  run ! grep -q '^sudo tee' "${MOCK_CALLS_FILE}"
}

@test "oomd: value still kill after the reload warns and returns 1" {
  _ubuntu_oomd
  : > "${STUB_DIR}/oomd_stuck"
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 1 ]
  [[ "${output}" == *"still not auto"* ]] || return 1
}

@test "oomd: failed mkdir warns and returns 1" {
  _ubuntu_oomd
  : > "${BATS_TEST_TMPDIR}/etc"
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 1 ]
  [[ "${output}" == *"cannot write ${_OOMD_DROPIN}"* ]] || return 1
  run ! grep -q 'daemon-reload' "${MOCK_CALLS_FILE}"
}

@test "oomd: failed tee warns and returns 1" {
  _ubuntu_oomd
  export MOCK_TEE_EXIT=1
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 1 ]
  [[ "${output}" == *"cannot write ${_OOMD_DROPIN}"* ]] || return 1
  run ! grep -q 'daemon-reload' "${MOCK_CALLS_FILE}"
}

@test "oomd: a write that did not arrive warns and returns 1" {
  _ubuntu_oomd
  sudo() {
    [[ "$1" == tee ]] && { cat > /dev/null; return 0; }
    command sudo "$@"
  }
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 1 ]
  [[ "${output}" == *"read-back mismatch"* ]] || return 1
  run ! grep -q 'daemon-reload' "${MOCK_CALLS_FILE}"
}

@test "oomd: failed system daemon-reload warns and returns 1" {
  _ubuntu_oomd
  export STUB_FAIL_ARGS=daemon-reload
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 1 ]
  [[ "${output}" == *"sudo systemctl daemon-reload failed"* ]] || return 1
}

@test "oomd: a dry run writes and reloads nothing" {
  _ubuntu_oomd
  export DRY_RUN=1
  run _repo_sessions_stop_oomd "${REPO_ROOT}"
  [ "$status" -eq 0 ]
  [[ "${output}" == "[DRY RUN]"* ]] || return 1
  [ ! -e "${_OOMD_DROPIN}" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "oomd: the seams are ignored outside bats" {
  _ubuntu_oomd
  # Recorders that run nothing stand first on PATH: with the seams ignored, the
  # function names the real paths, and only these may receive them. They record
  # in a ledger of their own, because teardown rejects a real path in the usual one.
  local _ledger="${BATS_TEST_TMPDIR}/seam-calls"
  : > "${_ledger}"
  local _mockbin="${BATS_TEST_TMPDIR}/mockbin"
  mkdir -p "${_mockbin}"
  printf '#!/usr/bin/env bash\nprintf "sudo %%s\\n" "$*" >> "${SEAM_LEDGER}"\n[[ "$1" == tee ]] && cat > /dev/null\nexit 0\n' > "${_mockbin}/sudo"
  printf '#!/usr/bin/env bash\nprintf "systemctl %%s\\n" "$*" >> "${SEAM_LEDGER}"\nprintf "kill\\n"\n' > "${_mockbin}/systemctl"
  chmod +x "${_mockbin}/sudo" "${_mockbin}/systemctl"
  local _real_stock=/usr/lib/systemd/system/user@.service.d/10-oomd-user-service-defaults.conf

  SEAM_LEDGER="${_ledger}" PATH="${_mockbin}:${PATH}" BATS_TEST_TMPDIR='' run _repo_sessions_stop_oomd "${REPO_ROOT}"

  run ! grep -qF "${_OOMD_DROPIN}" "${_ledger}"
  run ! grep -qF "${_SYSTEMCTL_BIN}" "${_ledger}"
  if [[ -e "${_real_stock}" ]]; then
    # Either the file is missing there (sudo mkdir) or it is right (sudo reload).
    grep -qE '^sudo (mkdir -p /etc/systemd/system/user@\.service\.d|systemctl daemon-reload)$' "${_ledger}"
  else
    [ ! -s "${_ledger}" ]
  fi
}

@test "install: writes the oomd file after the user reload, also with the unit enabled" {
  export LINUX=1
  _ubuntu_oomd
  : > "${STUB_DIR}/enabled"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  _written
  [ "$(_line_of 'systemctl --user daemon-reload')" -lt "$(_line_of 'sudo tee')" ]
}

@test "install: a failed oomd step returns 1, but the unit is still enabled" {
  export LINUX=1
  _ubuntu_oomd
  : > "${STUB_DIR}/oomd_stuck"
  run install_repo_sessions
  [ "$status" -eq 1 ]
  grep -q 'systemctl --user enable repo-sessions.service' "${MOCK_CALLS_FILE}"
}

@test "install: a failed oomd step returns 1 also when the unit is enabled already" {
  export LINUX=1
  _ubuntu_oomd
  : > "${STUB_DIR}/oomd_stuck"
  : > "${STUB_DIR}/enabled"
  run install_repo_sessions
  [ "$status" -eq 1 ]
}

# ── doctor: memory limit ─────────────────────────────────────────────────────

# The fixture host has 1000000 kB of RAM, so a quarter is 256000000 bytes.
_meminfo() { printf 'MemTotal:        1000000 kB\nMemFree:  1 kB\n' > "${_PROC_ROOT}/meminfo"; }

# _list_scope <name>: the unit appears in the listing, with no properties yet.
_list_scope() {
  printf '%s loaded active running tmux child pane 1 launched by process 2\n' "$1" >> "${STUB_DIR}/scopes"
}

# _scope <name> [MemoryMax] [MemorySwapMax] [OOMPolicy], in systemd's own order.
_scope() {
  _list_scope "$1"
  printf 'OOMPolicy=%s\nMemoryMax=%s\nMemorySwapMax=%s\nActiveState=active\n' \
    "${4-continue}" "${2-256000000}" "${3-8589934592}" > "${STUB_DIR}/show_$1"
}

LIMIT_WARN="memory limit wrong on:"
NO_SCOPE_WARN="no tmux-spawn scope found, so no session has a memory limit"
OOMD_WARN="systemd-oomd can end whole sessions — run: ./setup_env.sh -t setup_user"

# _doctor_with_scope [_scope arguments]: a healthy host with that one extra scope.
_doctor_with_scope() {
  _healthy
  _scope "$@"
  run _doctor_check_repo_sessions
  [ "$status" -eq 0 ]
}

# _warns_for <name>: the limit warning names exactly this scope.
_warns_for() {
  [[ "${output}" == *"${LIMIT_WARN} $1 — run: ./setup_env.sh -t setup_user"* ]] || return 1
  [[ "${output}" != *"[PASS]"* ]] || return 1
}

@test "doctor memory: a right scope passes" {
  _doctor_with_scope tmux-spawn-b.scope
  [[ "${output}" == *"[PASS]"* ]] || return 1
  [[ "${output}" != *"${LIMIT_WARN}"* ]] || return 1
  grep -qxF "systemctl --user list-units --type=scope --state=running --plain --no-legend tmux-spawn-*.scope" "${MOCK_CALLS_FILE}"
}

@test "doctor memory: MemoryMax infinity warns" {
  _doctor_with_scope tmux-spawn-b.scope infinity
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: a wrong MemoryMax number warns" {
  _doctor_with_scope tmux-spawn-b.scope 512000000
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: an empty MemoryMax warns" {
  _doctor_with_scope tmux-spawn-b.scope ""
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: a wrong MemorySwapMax warns" {
  _doctor_with_scope tmux-spawn-b.scope 256000000 infinity
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: a wrong OOMPolicy warns" {
  _doctor_with_scope tmux-spawn-b.scope 256000000 8589934592 stop
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: 0.5% off a quarter passes, above and below" {
  _healthy
  _scope tmux-spawn-b.scope 257280000
  _scope tmux-spawn-c.scope 254720000
  run _doctor_check_repo_sessions
  [[ "${output}" != *"${LIMIT_WARN}"* ]] || return 1
  [[ "${output}" == *"[PASS]"* ]] || return 1
}

@test "doctor memory: 2% above a quarter warns" {
  _doctor_with_scope tmux-spawn-b.scope 261120000
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: 2% below a quarter warns" {
  _doctor_with_scope tmux-spawn-b.scope 250880000
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: an unreadable MemTotal fails closed" {
  _healthy
  rm "${_PROC_ROOT}/meminfo"
  run _doctor_check_repo_sessions
  _warns_for tmux-spawn-a.scope
}

@test "doctor memory: of two scopes only the wrong one is named" {
  _doctor_with_scope tmux-spawn-b.scope infinity
  _warns_for tmux-spawn-b.scope
}

@test "doctor memory: every wrong scope is named" {
  _healthy
  _scope tmux-spawn-b.scope infinity
  _scope tmux-spawn-c.scope infinity
  run _doctor_check_repo_sessions
  _warns_for "tmux-spawn-b.scope, tmux-spawn-c.scope"
}

@test "doctor memory: a scope gone before show is skipped" {
  _healthy
  _list_scope tmux-spawn-gone.scope
  run _doctor_check_repo_sessions
  [[ "${output}" == *"[PASS]"* ]] || return 1
  [[ "${output}" != *"${LIMIT_WARN}"* ]] || return 1
}

@test "doctor memory: a show that fails counts the scope as wrong" {
  _healthy
  export STUB_FAIL_ARGS="show tmux-spawn-a.scope"
  run _doctor_check_repo_sessions
  _warns_for tmux-spawn-a.scope
}

@test "doctor memory: a listing that fails warns" {
  _healthy
  export STUB_FAIL_ARGS=list-units
  run _doctor_check_repo_sessions
  [[ "${output}" == *"cannot list tmux scopes"* ]] || return 1
  [[ "${output}" != *"[PASS]"* ]] || return 1
}

@test "doctor memory: a session and no scope warns" {
  _healthy
  : > "${STUB_DIR}/scopes"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"${NO_SCOPE_WARN}"* ]] || return 1
  [[ "${output}" != *"[PASS]"* ]] || return 1
}

@test "doctor memory: no session and no scope is silent about scopes" {
  _healthy
  : > "${STUB_DIR}/scopes"
  : > "${STUB_DIR}/sessions"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"no tmux session for"* ]] || return 1
  [[ "${output}" != *"${NO_SCOPE_WARN}"* ]] || return 1
}

@test "doctor memory: a Rex host with no scope is silent about scopes" {
  export _REPO_SESSION_HOST=workstation
  printf 'declare -A REPO_SESSION_BACKEND=([workstation]=rex)\n' >> "${REPO_SESSIONS_FILE}"
  _set_sessions ansible
  run _doctor_check_repo_sessions
  [[ "${output}" != *"${NO_SCOPE_WARN}"* ]] || return 1
  [[ "${output}" != *"${LIMIT_WARN}"* ]] || return 1
}

@test "doctor memory: a Rex host is told about systemd-oomd too" {
  export _REPO_SESSION_HOST=workstation
  printf 'declare -A REPO_SESSION_BACKEND=([workstation]=rex)\n' >> "${REPO_SESSIONS_FILE}"
  _set_sessions ansible
  : > "${STUB_DIR}/oomd_active"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"${OOMD_WARN}"* ]] || return 1
}

@test "doctor memory: systemd-oomd active with kill warns" {
  _healthy
  : > "${STUB_DIR}/oomd_active"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"${OOMD_WARN}"* ]] || return 1
  [[ "${output}" != *"[PASS]"* ]] || return 1
}

@test "doctor memory: systemd-oomd active with auto passes" {
  _healthy
  : > "${STUB_DIR}/oomd_active"
  printf 'auto\n' > "${STUB_DIR}/oomd_value"
  run _doctor_check_repo_sessions
  [[ "${output}" != *"${OOMD_WARN}"* ]] || return 1
  [[ "${output}" == *"[PASS]"* ]] || return 1
}

@test "doctor memory: systemd-oomd inactive is silent" {
  _healthy
  run _doctor_check_repo_sessions
  [[ "${output}" != *"${OOMD_WARN}"* ]] || return 1
  [[ "${output}" == *"[PASS]"* ]] || return 1
}

# ── doctor ───────────────────────────────────────────────────────────────────

_healthy() {
  printf 'yes\n' > "${STUB_DIR}/linger"
  : > "${STUB_DIR}/enabled"
  _set_sessions etch-cli dotfiles
  # With a session running, doctor expects a limited scope.
  _meminfo
  _scope tmux-spawn-a.scope
}

@test "doctor: all healthy passes" {
  _healthy
  run _doctor_check_repo_sessions
  [ "$status" -eq 0 ]
  [[ "${output}" == *"PASS"*"repo-sessions"* ]]
  [[ "${output}" != *"FAIL"* ]]
  [[ "${output}" != *"WARN"* ]]
}

@test "doctor: fails when the session list cannot be read, never silent" {
  _healthy
  export REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/broken.sh"
  printf 'declare -A REPO_SESSIONS=(\n' > "${REPO_SESSIONS_FILE}"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"*"repo-sessions"*"cannot read the session list"* ]]
}

@test "doctor: silent on a host with no entry" {
  _healthy
  export _REPO_SESSION_HOST=unlisted
  run _doctor_check_repo_sessions
  [ "$status" -eq 0 ]
  [ -z "${output}" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "doctor: fails when the session list is missing" {
  _healthy
  export REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/absent.sh"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"*"repo-sessions"*"cannot read the session list"*"absent.sh"* ]]
}

@test "doctor: Linger off fails with the enable-linger remedy" {
  _healthy
  printf 'no\n' > "${STUB_DIR}/linger"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"* ]]
  [[ "${output}" == *'sudo loginctl enable-linger "$USER"'* ]]
}

@test "doctor: unit not enabled fails with the setup_user remedy" {
  _healthy
  rm "${STUB_DIR}/enabled"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"* ]]
  [[ "${output}" == *'./setup_env.sh -t setup_user'* ]]
}

@test "doctor: a linked unit (rc 1, prints linked) fails" {
  _healthy
  rm "${STUB_DIR}/enabled"
  # A linked, not-yet-enabled unit prints 'linked' and exits 1.
  run _doctor_check_repo_sessions
  [[ "${output}" == *'./setup_env.sh -t setup_user'* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor: failed unit with all sessions present fails with the restart remedy" {
  _healthy
  : > "${STUB_DIR}/failed"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"* ]]
  [[ "${output}" == *'systemctl --user restart repo-sessions.service'* ]]
  [[ "${output}" != *"WARN"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor: one missing session warns naming it with the repo-session remedy" {
  _healthy
  _set_sessions etch-cli
  run _doctor_check_repo_sessions
  [[ "${output}" == *"WARN"* ]]
  [[ "${output}" == *"dotfiles"* ]]
  [[ "${output}" != *"etch-cli,"* ]]
  [[ "${output}" == *'repo-session --detached --all'* ]]
  [[ "${output}" != *"FAIL"* ]]
  grep -qxF 'tmux has-session -t =dotfiles' "${MOCK_CALLS_FILE}"
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor: two missing sessions are each named in the WARN" {
  _healthy
  _set_sessions other
  run _doctor_check_repo_sessions
  [[ "${output}" == *"WARN"* ]]
  [[ "${output}" == *"etch-cli"* ]]
  [[ "${output}" == *"dotfiles"* ]]
  [ "$(printf '%s\n' "${output}" | grep -c 'WARN')" -eq 1 ]
}

@test "doctor: a nested dir is checked by its last component" {
  _healthy
  export _REPO_SESSION_HOST=workstation
  _set_sessions ansible
  run _doctor_check_repo_sessions
  [[ "${output}" == *"PASS"* ]]
  grep -qxF 'tmux has-session -t =ansible' "${MOCK_CALLS_FILE}"
}

@test "doctor: reports every failing check, not just the first" {
  printf 'no\n' > "${STUB_DIR}/linger"
  : > "${STUB_DIR}/failed"
  run _doctor_check_repo_sessions
  [[ "${output}" == *'sudo loginctl enable-linger "$USER"'* ]]
  [[ "${output}" == *'./setup_env.sh -t setup_user'* ]]
  [[ "${output}" == *'restart repo-sessions.service'* ]]
  [[ "${output}" == *"WARN"* ]]
}

@test "doctor: unknown Linger state fails rather than passing" {
  _healthy
  export STUB_FAIL_ARGS="show-user"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"* ]]
  [[ "${output}" == *'sudo loginctl enable-linger "$USER"'* ]]
  [[ "${output}" != *"PASS"* ]]
}

# ── review round: ~/.ssh mode, enabled word, linger predicate, load_mocks seams ──

@test "install: macOS never changes the mode of an existing ~/.ssh" {
  export MACOS=1
  umask 022
  mkdir -p "${HOME}/.ssh"
  chmod 755 "${HOME}/.ssh"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  [ -n "$(find "${HOME}/.ssh" -maxdepth 0 -perm 755)" ]
}

@test "install: an is-enabled word other than enabled (rc 0) still runs enable" {
  export LINUX=1
  printf 'enabled-runtime\n' > "${STUB_DIR}/enabled_word"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  grep -qx 'systemctl --user enable repo-sessions.service' "${MOCK_CALLS_FILE}"
}

@test "doctor: an is-enabled word other than enabled (rc 0) fails" {
  _healthy
  printf 'enabled-runtime\n' > "${STUB_DIR}/enabled_word"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"* ]]
  [[ "${output}" == *'./setup_env.sh -t setup_user'* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "install: a malformed linger read enables linger" {
  export LINUX=1
  : > "${STUB_DIR}/linger"
  run install_repo_sessions
  [ "$status" -eq 0 ]
  grep -qx 'loginctl enable-linger tester' "${MOCK_CALLS_FILE}"
}

@test "load_mocks: exports inert defaults for the repo-sessions seams" {
  mkdir -p "${BATS_TEST_TMPDIR}/lm"
  run bash -c 'REPO_ROOT="$1"; export BATS_TEST_TMPDIR="$2"
    source "$1/tests/helpers/common.bash"; load_mocks
    printf "%s\n" "${_LOGINCTL_BIN}" "${_SYSTEMCTL_BIN}" "${_TMUX_BIN}" \
      "${_SYSTEMD_USER_DIR}" "${REPO_SESSIONS_FILE}"' \
    _ "${REPO_ROOT}" "${BATS_TEST_TMPDIR}/lm"
  [ "$status" -eq 0 ]
  local -a _l
  mapfile -t _l <<< "${output}"
  [ "${_l[0]}" = "${REPO_ROOT}/tests/mocks/loginctl" ]
  [ "${_l[1]}" = "${REPO_ROOT}/tests/stubs/systemctl-stub" ]
  [ "${_l[2]}" = "/usr/bin/false" ]
  [ "${_l[3]}" = "${BATS_TEST_TMPDIR}/lm/systemd-user" ]
  [ "${_l[4]}" = "${BATS_TEST_TMPDIR}/lm/repo-sessions-other-host.sh" ]
  # A valid list, so nothing calls it broken, and without this host.
  run env REPO_SESSIONS_FILE="${_l[4]}" _REPO_SESSION_HOST=claude bash -c 'source "$1" && _repo_sessions_entry' _ "${REPO_ROOT}/lib/repo_sessions.sh"
  [ "$status" -eq 0 ]
  [ -z "${output}" ]
}

@test "call site: run_setup_user calls install_repo_sessions" {
  run declare -f run_setup_user
  [ "$status" -eq 0 ]
  [[ "${output}" == *"install_repo_sessions"* ]]
}

@test "call site: run_doctor calls _doctor_check_repo_sessions" {
  run declare -f run_doctor
  [ "$status" -eq 0 ]
  [[ "${output}" == *"_doctor_check_repo_sessions"* ]]
}

# ── doctor: rex host and live duplicates (R11) ───────────────────────────────

# _live <pid> <name> [cgroup]: a fixture /proc entry for a live Claude of repo <name>.
_live() {
  local _d="${_PROC_ROOT}/$1"
  mkdir -p "${_d}"
  printf 'claude\0--name\0%s\0' "$2" > "${_d}/cmdline"
  printf '0::%s\n' "${3:-/user.slice/user-1000.slice/user@1000.service/app.slice/rex.service/s1}" > "${_d}/cgroup"
}

_rex_host() {
  cat > "${REPO_SESSIONS_FILE}" <<'EOF'
declare -A REPO_SESSIONS=(
  [claude]="etch-cli dotfiles"
)
declare -A REPO_SESSION_BACKEND=(
  [claude]=rex
)
EOF
}

_rex_ls() {
  export MOCK_REX_LS_FILE="${BATS_TEST_TMPDIR}/rex-ls.json"
  printf '%s\n' "$1" > "${MOCK_REX_LS_FILE}"
}

# A healthy rex host: linger, unit enabled, rex.socket active, both repos live in rex.service.
_rex_healthy() {
  printf 'yes\n' > "${STUB_DIR}/linger"
  : > "${STUB_DIR}/enabled"
  : > "${STUB_DIR}/active_rex.socket"
  _rex_host
  _rex_ls '{"sessions": [{"label": "etch-cli", "session_id": "s1"}, {"label": "dotfiles", "session_id": "s2"}]}'
  _live 101 etch-cli
  _live 102 dotfiles
  mkdir -p "${HOME}/.config/rex"
  /bin/ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/config/rex/init.lua" "${HOME}/.config/rex/init.lua"
}

@test "doctor rex: init.lua missing, a plain file or another link fails with the setup_user remedy" {
  local _link="${HOME}/.config/rex/init.lua" _case
  _rex_healthy
  for _case in missing file other; do
    rm -f "${_link}"
    case "${_case}" in
      file) : > "${_link}" ;;
      other) /bin/ln -s "${BATS_TEST_TMPDIR}/other.lua" "${_link}" ;;
    esac
    run _doctor_check_repo_sessions
    [[ "${output}" == *"repo-sessions: ~/.config/rex/init.lua is not this repo's link — run: ./setup_env.sh -t setup_user"* ]] || { echo "case ${_case}"; return 1; }
    [[ "${output}" != *"PASS"* ]] || return 1
  done
}

@test "doctor tmux: init.lua is not checked" {
  run _doctor_check_repo_sessions
  [[ "${output}" != *"init.lua"* ]]
}

@test "doctor rex: healthy host passes, lists with --autostart=false and warns about nothing" {
  _rex_healthy
  run _doctor_check_repo_sessions
  [ "$status" -eq 0 ]
  [[ "${output}" == *"PASS"*"repo-sessions"* ]]
  [[ "${output}" != *"FAIL"* ]]
  [[ "${output}" != *"WARN"* ]]
  [ "$(cat "${MOCK_REX_LOG}")" = "--autostart=false ls --json" ]
}

@test "doctor rex: a rex host never asks tmux about sessions" {
  _rex_healthy
  run _doctor_check_repo_sessions
  [ "$status" -eq 0 ]
  run command grep -c '^tmux ' "${MOCK_CALLS_FILE}"
  [ "${output}" = "0" ]
}

@test "doctor rex: rex.service and rex.socket both inactive fails with the start remedy" {
  _rex_healthy
  rm "${STUB_DIR}/active_rex.socket"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: rex.service and rex.socket are both inactive — run: systemctl --user start rex.socket"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: only rex.socket active is not a failure" {
  _rex_healthy
  run _doctor_check_repo_sessions
  [[ "${output}" != *"are both inactive"* ]]
}

@test "doctor rex: only rex.service active is not a failure" {
  _rex_healthy
  rm "${STUB_DIR}/active_rex.socket"
  : > "${STUB_DIR}/active_rex.service"
  run _doctor_check_repo_sessions
  [[ "${output}" != *"are both inactive"* ]]
}

@test "doctor rex: linger off still fails on a rex host" {
  _rex_healthy
  printf 'no\n' > "${STUB_DIR}/linger"
  run _doctor_check_repo_sessions
  [[ "${output}" == *'repo-sessions: linger is off — run: sudo loginctl enable-linger "$USER"'* ]]
}

@test "doctor rex: a failing rex ls fails with the listing remedy and no PASS" {
  _rex_healthy
  export MOCK_REX_LS_EXIT=1
  run _doctor_check_repo_sessions
  [[ "${output}" == *"FAIL"*"repo-sessions: cannot list Rex sessions — run: rex --autostart=false ls"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: a listing that is not JSON fails as cannot list" {
  _rex_healthy
  _rex_ls 'not json'
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: cannot list Rex sessions — run: rex --autostart=false ls"* ]]
}

@test "doctor rex: a listing without a sessions key fails as cannot list" {
  _rex_healthy
  _rex_ls '{"other": []}'
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: cannot list Rex sessions — run: rex --autostart=false ls"* ]]
}

@test "doctor rex: a non-object session entry fails as cannot list" {
  _rex_healthy
  _rex_ls '{"sessions": ["etch-cli"]}'
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: cannot list Rex sessions — run: rex --autostart=false ls"* ]]
}

@test "doctor rex: sessions null is a valid empty listing" {
  _rex_healthy
  _rex_ls '{"sessions": null}'
  run _doctor_check_repo_sessions
  [[ "${output}" != *"cannot list"* ]]
  [[ "${output}" != *"FAIL"* ]]
}

@test "doctor rex: a repo with no live Claude is named with the action remedy" {
  _rex_healthy
  rm -r "${_PROC_ROOT}/102"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: no live Claude for: dotfiles — run the repo-sessions action"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: every repo without a live Claude is named in one WARN" {
  _rex_healthy
  rm -r "${_PROC_ROOT}/101" "${_PROC_ROOT}/102"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: no live Claude for: etch-cli, dotfiles — run the repo-sessions action"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: a live Claude outside the rex.service cgroup is named with its pid" {
  _rex_healthy
  _live 101 etch-cli /user.slice/user-1000.slice/session-3.scope
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: Claude outside rex.service: etch-cli (pid 101)"* ]]
  [[ "${output}" != *"Claude outside rex.service: dotfiles"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: a cgroup that merely contains rex is still outside rex.service" {
  _rex_healthy
  _live 102 dotfiles /user.slice/not-rex-at-all.service/s1
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: Claude outside rex.service: dotfiles (pid 102)"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: open repo-sessions-run sessions are listed by session_id" {
  _rex_healthy
  _rex_ls '{"sessions": [{"label": "repo-sessions-run", "session_id": "sess-a"}, {"label": "etch-cli", "session_id": "s1"}, {"label": "repo-sessions-run", "session_id": "sess-b"}]}'
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: open repo-sessions-run session(s): sess-a sess-b — close them in Rex.app"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: no repo-sessions-run session means no such WARN" {
  _rex_healthy
  run _doctor_check_repo_sessions
  [[ "${output}" != *"repo-sessions-run"* ]]
}

@test "doctor rex: two live Claudes for one repo warn naming it" {
  _rex_healthy
  _live 103 etch-cli
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: more than one live Claude for: etch-cli"* ]]
  [[ "${output}" != *"live Claude for: etch-cli, dotfiles"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor: exactly one live Claude per repo is not a duplicate" {
  _rex_healthy
  run _doctor_check_repo_sessions
  [[ "${output}" != *"more than one live Claude"* ]]
}

@test "doctor tmux: two live Claudes for one repo warn, and no rex call is made" {
  _healthy
  _live 201 etch-cli /user.slice/session-1.scope
  _live 202 etch-cli /user.slice/session-2.scope
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: more than one live Claude for: etch-cli"* ]]
  [ ! -s "${MOCK_REX_LOG}" ]
  # Only rex units: the memory arm asks is-active about systemd-oomd.
  run command grep -c 'is-active rex' "${MOCK_CALLS_FILE}"
  [ "${output}" = "0" ]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor tmux: a live Claude outside rex.service is not a WARN" {
  _healthy
  _live 201 etch-cli /user.slice/session-1.scope
  run _doctor_check_repo_sessions
  [[ "${output}" != *"outside rex.service"* ]]
  [ ! -s "${MOCK_REX_LOG}" ]
}

@test "doctor: an unknown backend fails naming it" {
  _healthy
  cat > "${REPO_SESSIONS_FILE}" <<'EOF'
declare -A REPO_SESSIONS=( [claude]="etch-cli dotfiles" )
declare -A REPO_SESSION_BACKEND=( [claude]=zellij )
EOF
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: unknown backend 'zellij' — expected tmux or rex"* ]]
  [ ! -s "${MOCK_REX_LOG}" ]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor: the rex ls shape check is the same expression as bin/repo-session's" {
  local _bin _lib
  _bin="$(sed -n "s/.*jq -e '\(type==\"object\" and has(\"sessions\")[^']*\)'.*/\1/p" "${REPO_ROOT}/bin/repo-session")"
  _lib="$(sed -n "s/^_REPO_SESSIONS_REX_LS_SHAPE='\(.*\)'\$/\1/p" "${REPO_ROOT}/lib/repo_sessions.sh")"
  [ -n "${_bin}" ]
  [ "${_bin}" = "${_lib}" ]
}

@test "doctor rex: a rex ls that hangs fails after the probe timeout" {
  _rex_healthy
  export _REX_BIN="${BATS_TEST_TMPDIR}/rex-sleeper"
  # A busy loop, not sleep: load_mocks puts a sleep mock first on PATH. It is
  # bounded at 15 s so a host with no timeout binary fails this test, not hangs.
  printf '#!/usr/bin/env bash\nwhile (( SECONDS < 15 )); do :; done\n' > "${_REX_BIN}"
  chmod +x "${_REX_BIN}"
  export _DOCTOR_PROBE_TIMEOUT=1
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: rex ls timed out after 1s — run: systemctl --user status rex.service"* ]]
  [[ "${output}" != *"cannot list"* ]]
  [[ "${output}" != *"PASS"* ]]
}

@test "doctor rex: without jq it fails before calling rex" {
  _rex_healthy
  export _JQ_BIN="${BATS_TEST_TMPDIR}/no-such-jq"
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: jq not found — install jq"* ]]
  [[ "${output}" != *"PASS"* ]]
  [ ! -s "${MOCK_REX_LOG}" ]
}

@test "doctor rex: rex ls reads stdin from /dev/null" {
  _rex_healthy
  export _REX_BIN="${BATS_TEST_TMPDIR}/rex-stdin"
  cat > "${_REX_BIN}" <<'STUB'
#!/usr/bin/env bash
# /dev/null is a character device and not a terminal; a pipe or file is neither.
if [[ -c /dev/stdin && ! -t 0 ]]; then printf 'chr\n' >> "${MOCK_REX_LOG}"; else printf 'other\n' >> "${MOCK_REX_LOG}"; fi
cat "${MOCK_REX_LS_FILE}"
STUB
  chmod +x "${_REX_BIN}"
  run _doctor_check_repo_sessions <<< "not for rex"
  [ "$(cat "${MOCK_REX_LOG}")" = "chr" ]
}

@test "doctor: without claude_live_pids loaded it fails instead of loading another copy" {
  _rex_healthy
  unset -f claude_live_pids
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: claude_live_pids is not loaded — reload lib/claude_live.sh via setup_env.sh"* ]]
  [ ! -s "${MOCK_REX_LOG}" ]
}

@test "doctor: two dirs with one basename warn once and are not counted as duplicate Claudes" {
  _rex_healthy
  cat > "${REPO_SESSIONS_FILE}" <<'EOF'
declare -A REPO_SESSIONS=( [claude]="a/x b/x etch-cli" )
declare -A REPO_SESSION_BACKEND=( [claude]=rex )
EOF
  _live 301 x
  _live 302 x
  run _doctor_check_repo_sessions
  [[ "${output}" == *"repo-sessions: duplicate session name x in REPO_SESSIONS for claude"* ]]
  [ "$(printf '%s\n' "${output}" | command grep -c 'duplicate session name')" -eq 1 ]
  [[ "${output}" != *"more than one live Claude"* ]]
  [[ "${output}" != *"PASS"* ]]
}

