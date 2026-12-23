#!/usr/bin/env bats
# bin/rex-restart: operator-run Rex server restart. Every external program is a stub or
# mock reached through a seam (_REX_BIN, _REX_SYSTEMCTL_BIN, _REX_PROC_ROOT, ...); no test
# touches a real rex, systemctl, /proc, systemd-run or ntfy.

bats_require_minimum_version 1.5.0

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCRIPT="${REPO_ROOT}/bin/rex-restart"

  export HOME="${BATS_TEST_TMPDIR}/home"
  export XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}/run"
  export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state"
  mkdir -p "${HOME}" "${XDG_RUNTIME_DIR}" "${XDG_STATE_HOME}"

  export _REX_BIN="${REPO_ROOT}/tests/mocks/rex"
  export _REX_SYSTEMCTL_BIN="${REPO_ROOT}/tests/stubs/rex-restart-systemctl"
  export _REX_PROC_ROOT="${BATS_TEST_TMPDIR}/proc"
  export _REX_RESTART_TTY=1
  export MOCK_REX_DIR="${BATS_TEST_TMPDIR}/rexfix"
  export MOCK_REX_LOG="${BATS_TEST_TMPDIR}/rex.log"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/systemctl.log"
  export MOCK_RR_SHOW="${BATS_TEST_TMPDIR}/show"
  mkdir -p "${MOCK_REX_DIR}/blocks" "${_REX_PROC_ROOT}"
  : > "${MOCK_REX_LOG}"
  : > "${MOCK_CALLS_FILE}"
  unset MOCK_RR_UNITS MOCK_REX_BLOCK_EXIT MOCK_REX_LS_EXIT

  # Default world: rex.service active, its main process runs a deleted binary (stale),
  # and Rex lists no sessions.
  set_show active 4242
  mkdir -p "${_REX_PROC_ROOT}/4242"
  ln -s '/usr/bin/rex (deleted)' "${_REX_PROC_ROOT}/4242/exe"
  export MOCK_REX_LS_FILE="${BATS_TEST_TMPDIR}/ls.json"
  printf '{"sessions": []}\n' > "${MOCK_REX_LS_FILE}"
}

# set_show <ActiveState> <MainPID>: what `systemctl --user show rex.service` reports.
set_show() {
  printf 'ActiveState=%s\nMainPID=%s\n' "$1" "$2" > "${MOCK_RR_SHOW}"
}

# Run the script from a non-terminal stdin, as bats does; the terminal seam is separate.
run_rr() {
  run "${SCRIPT}" "$@" < /dev/null
}

@test "rex-restart without a terminal refuses and makes no rex call" {
  unset _REX_RESTART_TTY
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: needs a terminal to confirm; restarted nothing" ]
  [ ! -s "${MOCK_REX_LOG}" ]
  run ! command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
}

@test "rex-restart terminal check passes stdin and stdout when the seam says terminal" {
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"needs a terminal"* ]]
}

@test "rex-restart rejects an unknown option with exit 2 before the terminal check" {
  unset _REX_RESTART_TTY
  run_rr --bogus
  [ "${status}" -eq 2 ]
  [[ "${output}" == "usage: rex-restart "* ]]
}

@test "rex-restart rejects a positional argument with exit 2" {
  run_rr stray
  [ "${status}" -eq 2 ]
  [[ "${output}" == "usage: rex-restart "* ]]
}

@test "rex-restart rejects an option missing its value with exit 2" {
  run_rr --poll
  [ "${status}" -eq 2 ]
  [[ "${output}" == "usage: rex-restart "* ]]
}

@test "rex-restart refuses while a rex-restart unit is pending" {
  export MOCK_RR_UNITS="rex-restart-1234.service loaded active running rex-restart"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: run rex-restart-1234.service is already pending; cancel it with systemctl --user stop rex-restart-1234.service" ]
  [ ! -s "${MOCK_REX_LOG}" ]
}

@test "rex-restart checks the terminal before the pending unit" {
  unset _REX_RESTART_TTY
  export MOCK_RR_UNITS="rex-restart-1234.service loaded active running rex-restart"
  run_rr
  [ "${output}" = "rex-restart: needs a terminal to confirm; restarted nothing" ]
}

@test "rex-restart refuses when rex.service is not running" {
  set_show inactive 0
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: rex.service is not running; nothing to restart" ]
  run ! command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
}

@test "rex-restart treats an unreadable service state as not running" {
  rm -f "${MOCK_RR_SHOW}"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: rex.service is not running; nothing to restart" ]
}

@test "rex-restart does nothing when rex.service already runs the installed build" {
  rm -f "${_REX_PROC_ROOT}/4242/exe"
  ln -s /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  run_rr
  [ "${status}" -eq 0 ]
  [ "${output}" = "rex-restart: rex.service already runs the installed build; nothing to do" ]
  run ! command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
  [ ! -s "${MOCK_REX_LOG}" ]
}

@test "rex-restart checks a pending unit before the stale check" {
  set_show inactive 0
  export MOCK_RR_UNITS="rex-restart-9.service loaded active running x"
  run_rr
  [[ "${output}" == "rex-restart: run rex-restart-9.service is already pending;"* ]]
}

@test "rex-restart refuses when rex ls exits non-zero" {
  export MOCK_REX_LS_EXIT=1
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
  run ! command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
}

@test "rex-restart refuses when rex ls prints malformed JSON" {
  printf 'not json\n' > "${MOCK_REX_LS_FILE}"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when rex ls prints an object without sessions" {
  printf '{}\n' > "${MOCK_REX_LS_FILE}"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when sessions holds a non-object" {
  printf '{"sessions": [1]}\n' > "${MOCK_REX_LS_FILE}"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a listed session has no id" {
  printf '{"sessions": [{"label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a block ls call fails" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  export MOCK_REX_BLOCK_EXIT=1
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
  run ! command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
}

@test "rex-restart accepts a null sessions value" {
  printf '{"sessions": null}\n' > "${MOCK_REX_LS_FILE}"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"cannot list"* ]]
}

@test "rex-restart lists each session's blocks and passes --autostart=false on every rex call" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}, {"session_id": "session:b", "label": "etch-cli"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": []}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  printf '{"blocks": []}\n' > "${MOCK_REX_DIR}/blocks/session:b.json"
  run_rr
  [ "${status}" -eq 0 ]
  [ "$(wc -l < "${MOCK_REX_LOG}")" -eq 3 ]
  command grep -qx -- '--autostart=false block ls -s session:a --json' "${MOCK_REX_LOG}"
  command grep -qx -- '--autostart=false block ls -s session:b --json' "${MOCK_REX_LOG}"
  ! command grep -qv '^--autostart=false ' "${MOCK_REX_LOG}"
}

@test "rex mock serves block call fixtures by per-file call counter" {
  d="${MOCK_REX_DIR}/call/blk:1"
  mkdir -p "${d}"
  printf 'one\n' > "${d}/program_status.1.json"
  printf 'two\n' > "${d}/program_status.2.json"
  run "${_REX_BIN}" block call -b blk:1 program_status
  [ "${output}" = "one" ]
  run "${_REX_BIN}" block call -b blk:1 program_status
  [ "${output}" = "two" ]
  run "${_REX_BIN}" block call -b blk:1 program_status
  [ "${output}" = "two" ]
}

@test "rex mock falls back to the unnumbered method fixture and serves clients" {
  d="${MOCK_REX_DIR}/call/blk:2"
  mkdir -p "${d}"
  printf 'plain\n' > "${d}/program_status.json"
  printf '{"clients": []}\n' > "${MOCK_REX_DIR}/clients.json"
  run "${_REX_BIN}" block call -b blk:2 program_status
  [ "${output}" = "plain" ]
  run "${_REX_BIN}" client ls --json
  [ "${output}" = '{"clients": []}' ]
  MOCK_REX_BLOCK_EXIT=3 run "${_REX_BIN}" block ls -s x --json
  [ "${status}" -eq 3 ]
}

@test "rex-restart systemctl stub serves show, units and restart knobs" {
  printf 'ActiveState=active\nMainPID=1\n' > "${MOCK_RR_SHOW}"
  printf 'ActiveState=failed\nMainPID=0\n' > "${BATS_TEST_TMPDIR}/after"
  export MOCK_RR_SHOW_AFTER="${BATS_TEST_TMPDIR}/after"
  run "${_REX_SYSTEMCTL_BIN}" --user show rex.service -p ActiveState
  [ "${output}" = "ActiveState=active" ]
  MOCK_RR_RESTART_EXIT=5 run "${_REX_SYSTEMCTL_BIN}" --user restart rex.service
  [ "${status}" -eq 5 ]
  run "${_REX_SYSTEMCTL_BIN}" --user show rex.service -p ActiveState
  [ "${output}" = "ActiveState=failed" ]
  MOCK_RR_UNITS="u.service x" run "${_REX_SYSTEMCTL_BIN}" --user list-units 'rex-restart-*' --state=active
  [ "${output}" = "u.service x" ]
}

@test "rex-restart seams are ignored outside bats" {
  # Without BATS_TEST_TMPDIR a seam variable must not steer the tool (spec N5).
  run env -u BATS_TEST_TMPDIR bash -c 'source "$1/lib/rex_restart.sh"; printf %s "$(_rr_seam /evil real)"' _ "${REPO_ROOT}"
  [ "${output}" = "real" ]
}

@test "rex-restart accepts every documented option" {
  run_rr --poll 5 --timeout 60 --verify 30 --log "${BATS_TEST_TMPDIR}/rr.log" --force --dry-run
  [ "${status}" -eq 0 ]
}
