#!/usr/bin/env bats
# bin/rex-restart: operator-run Rex server restart. Every external program is a stub or
# mock reached through a seam (_REX_BIN, _REX_SYSTEMCTL_BIN, _REX_PROC_ROOT, ...); no test
# touches a real rex, systemctl, /proc, systemd-run or ntfy.

bats_require_minimum_version 1.5.0

# rex-restart drives rex.service through systemd --user and flock: Linux only.
setup_file() {
  if [[ "$(uname -s)" == Darwin ]]; then
    skip "rex-restart is Linux-only (systemd user services)"
  fi
  # A worker timeout that stops working fails by name instead of hanging the suite.
  # Three times what one wait_until below allows, so a condition that never comes fails first.
  export BATS_TEST_TIMEOUT=60
}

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
  export _CGROUP_ROOT="${BATS_TEST_TMPDIR}/cgroup"
  export _REX_RESTART_TTY=1
  export MOCK_REX_DIR="${BATS_TEST_TMPDIR}/rexfix"
  export MOCK_REX_LOG="${BATS_TEST_TMPDIR}/rex.log"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/systemctl.log"
  export MOCK_RR_SHOW="${BATS_TEST_TMPDIR}/show"
  export MOCK_SDRUN_ARGV="${BATS_TEST_TMPDIR}/sdrun.argv"
  export _REX_RESTART_SYSTEMD_RUN="${BATS_TEST_TMPDIR}/systemd-run"
  export _REX_RESTART_NOW="20261223T120000"
  make_systemd_run_stub
  mkdir -p "${MOCK_REX_DIR}/blocks" "${_REX_PROC_ROOT}" "${_CGROUP_ROOT}"
  printf '{"clients": []}\n' > "${MOCK_REX_DIR}/clients.json"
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

  # The detached worker: a cgroup outside rex.service, the lock under XDG_RUNTIME_DIR, the
  # real flock, and a short sleep between polls (the flag is whole seconds).
  mkdir -p "${_REX_PROC_ROOT}/self"
  printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/rex-restart-t.service\n' > "${_REX_PROC_ROOT}/self/cgroup"
  export _REX_RESTART_LOCK="${BATS_TEST_TMPDIR}/run/rex-restart.lock"
  export _FLOCK_BIN
  _FLOCK_BIN="$(command -v flock)"
  export _REX_RESTART_SLEEP=0.1

  # After a restart: the unit is active again on a fresh binary (pid 5252), and ntfy is
  # unconfigured (no local.sh) with curl a recording stub.
  set_show_after active
  unset NTFY_URL NTFY_TOPIC NTFY_USER NTFY_PASSWORD
  export _REX_RESTART_LOCAL_CFG="${BATS_TEST_TMPDIR}/no-local.sh"
  export MOCK_CURL_ARGV="${BATS_TEST_TMPDIR}/curl.argv" MOCK_CURL_STDIN="${BATS_TEST_TMPDIR}/curl.stdin"
  export _REX_RESTART_CURL="${BATS_TEST_TMPDIR}/curl"
  make_curl_stub
}

# wait_until <command...>: run the command every 0.1 s until it succeeds; rc 1 after about 20 s.
# A signal test waits for evidence that the worker reached the state it signals. A fixed delay
# instead fails when a loaded machine has not started the worker yet.
wait_until() {
  local _i
  for _i in $(seq 1 200); do
    "$@" && return 0
    sleep 0.1
  done
  printf 'timed out waiting for: %s\n' "$*" >&2
  return 1
}

# line_count_ge <file> <n>: the file has at least n lines.
line_count_ge() { [[ -e $1 && "$(wc -l < "$1")" -ge $2 ]]; }

# number_ge <file> <n>: the number the file holds is at least n.
number_ge() { [[ "$(cat "$1" 2> /dev/null || printf 0)" -ge $2 ]]; }

# gated_stub <path> <real command>: write a stub that touches <path>.ready, waits for <path>.go
# (about 20 s at most), then runs the real command. The test signals the worker in between.
gated_stub() {
  cat > "$1" << STUB
#!/usr/bin/env bash
touch "$1.ready"
for _i in \$(seq 1 200); do [[ -e "$1.go" ]] && break; sleep 0.1; done
exec "$2" "\$@"
STUB
  chmod +x "$1"
}

# A recording curl stub: one argv word per line in MOCK_CURL_ARGV, stdin in MOCK_CURL_STDIN;
# exits MOCK_CURL_EXIT (default 0). Never reaches a real curl or network.
make_curl_stub() {
  cat > "${_REX_RESTART_CURL}" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${MOCK_CURL_ARGV}"
printf 'x\n' >> "${MOCK_CURL_ARGV}.count"
cat > "${MOCK_CURL_STDIN}"
exit "${MOCK_CURL_EXIT:-0}"
STUB
  chmod +x "${_REX_RESTART_CURL}"
}

# set_show_after <ActiveState>: what `systemctl --user show` reports once restart was called.
set_show_after() {
  printf 'ActiveState=%s\nResult=success\nNRestarts=0\nMainPID=5252\nControlGroup=%s\n' "$1" "${RR_CG}" > "${BATS_TEST_TMPDIR}/show.after"
  export MOCK_RR_SHOW_AFTER="${BATS_TEST_TMPDIR}/show.after"
  mkdir -p "${_REX_PROC_ROOT}/5252"
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/5252/exe"
}

# A recording systemd-run stub: one argv word per line in MOCK_SDRUN_ARGV; exits
# MOCK_SDRUN_EXIT (default 0). Never reaches a real systemd-run.
make_systemd_run_stub() {
  cat > "${_REX_RESTART_SYSTEMD_RUN}" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${MOCK_SDRUN_ARGV}"
exit "${MOCK_SDRUN_EXIT:-0}"
STUB
  chmod +x "${_REX_RESTART_SYSTEMD_RUN}"
}

RR_CG=/user.slice/app.slice/rex.service

# set_show <ActiveState> <MainPID>: what `systemctl --user show rex.service` reports.
set_show() {
  printf 'ActiveState=%s\nMainPID=%s\nControlGroup=%s\n' "$1" "$2" "${RR_CG}" > "${MOCK_RR_SHOW}"
}

# Run the script from a non-terminal stdin, as bats does; the terminal seam is separate.
# The confirmation prompt (R8) reads stdin; the default answer is yes, so a test of the
# classification or a refusal reaches the same end it did before the prompt existed.
run_rr() {
  run "${SCRIPT}" "$@" <<< "y"
}

# run_rr_ans <answer> [args]: run with stdin holding exactly <answer> and a newline.
run_rr_ans() {
  local _ans="$1"
  shift
  run "${SCRIPT}" "$@" <<< "${_ans}"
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

@test "rex-restart goes on to list sessions when only the unit file changed" {
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  export MOCK_RR_NEED_RELOAD=yes MOCK_REX_LS_EXIT=1
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" != *"nothing to do"* ]]
  [[ "${output}" == *"cannot list Rex sessions"* ]]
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

@test "rex-restart refuses when a block ls prints non-JSON" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf 'not json\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
  run ! command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
}

@test "rex-restart refuses when a block ls prints a blocks value that is not an array" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": {}}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a block ls prints nothing" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  : > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart accepts a block ls with an empty blocks array" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": []}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 0 ]
}

@test "rex-restart refuses when a block ls prints a blocks array holding a non-object" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": [1]}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a block ls holds a non-string flavor ahead of a block" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": [{"block_id": "block:1", "flavor": 7}, {"block_id": "block:2", "flavor": "com.superlogical.terminal.shell"}]}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a block ls holds a non-string block_id" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": [{"block_id": 7, "flavor": "com.superlogical.terminal.shell"}]}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a terminal block has a missing block_id" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": [{"flavor": "com.superlogical.terminal.shell"}]}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a terminal block has a null block_id" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": [{"block_id": null, "flavor": "com.superlogical.terminal.shell"}]}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a terminal block has an empty block_id" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": [{"block_id": "", "flavor": "com.superlogical.terminal.shell"}]}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart refuses when a block ls is an object without a blocks key" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart accepts a block ls whose blocks value is null as zero blocks" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf '{"blocks": null}\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_rr
  [ "${status}" -eq 0 ]
}

@test "rex-restart worker: an initial block ls of the wrong shape refuses with exit 4" {
  printf '{"sessions": [{"session_id": "session:a", "label": "dotfiles"}]}\n' > "${MOCK_REX_LS_FILE}"
  printf 'not json\n' > "${MOCK_REX_DIR}/blocks/session:a.json"
  run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
  [ "$(restart_calls)" -eq 0 ]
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
  # ls, two block ls calls and the client list
  [ "$(wc -l < "${MOCK_REX_LOG}")" -eq 4 ]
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

@test "rex-restart refuses without a terminal when only stdin is one" {
  export _REX_RESTART_TTY=in
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: needs a terminal to confirm; restarted nothing" ]
}

@test "rex-restart refuses without a terminal when only stdout is one" {
  export _REX_RESTART_TTY=out
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: needs a terminal to confirm; restarted nothing" ]
}

@test "rex-restart refuses without a terminal when the seam names neither" {
  export _REX_RESTART_TTY=none
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: needs a terminal to confirm; restarted nothing" ]
}

@test "rex-restart refuses when rex ls prints a valid listing but exits non-zero" {
  export MOCK_REX_LS_PRINT_THEN_EXIT=1 MOCK_REX_LS_EXIT=1
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex mock serves the highest numbered block call fixture, not the lexically last" {
  d="${MOCK_REX_DIR}/call/blk:3"
  mkdir -p "${d}" "${MOCK_REX_DIR}/.count"
  printf 'two\n' > "${d}/program_status.2.json"
  printf 'ten\n' > "${d}/program_status.10.json"
  printf '5\n' > "${MOCK_REX_DIR}/.count/blk:3.program_status"
  run "${_REX_BIN}" block call -b blk:3 program_status
  [ "${output}" = "ten" ]
}

@test "rex mock fails client ls and block independently" {
  MOCK_REX_CLIENT_EXIT=4 run "${_REX_BIN}" client ls --json
  [ "${status}" -eq 4 ]
  MOCK_REX_CLIENT_EXIT=4 run "${_REX_BIN}" block ls -s x --json
  [ "${status}" -eq 0 ]
  MOCK_REX_BLOCK_EXIT=3 run "${_REX_BIN}" client ls --json
  [ "${status}" -eq 0 ]
}

@test "rex-restart systemctl stub accepts comma separated properties" {
  printf 'ActiveState=active\nMainPID=7\nOther=x\n' > "${MOCK_RR_SHOW}"
  run "${_REX_SYSTEMCTL_BIN}" --user show rex.service -p ActiveState,MainPID
  [ "${output}" = $'ActiveState=active\nMainPID=7' ]
}

@test "rex-restart _rr_bin ignores its override outside bats" {
  # Without BATS_TEST_TMPDIR an exported seam must not steer the real front end (spec N5).
  run env -u BATS_TEST_TMPDIR bash -c 'source "$1/lib/rex_restart.sh"; printf %s "$(_rr_bin /evil real)"' _ "${REPO_ROOT}"
  [ "${output}" = "real" ]
}

@test "rex-restart never reaches a real rex when only _REX_BIN is unset" {
  # systemctl and /proc seams stay set, so the front end gets past R2 and reaches the
  # listing; with _REX_BIN unset it must fail closed, not run the rex on PATH.
  fake="${BATS_TEST_TMPDIR}/fakebin"
  mkdir -p "${fake}"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 0\n' "${BATS_TEST_TMPDIR}/fake-rex.log" > "${fake}/rex"
  chmod +x "${fake}/rex"
  printf '{"sessions": []}\n' > "${MOCK_REX_LS_FILE}"
  unset _REX_BIN
  PATH="${fake}:${PATH}" run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: cannot list Rex sessions; restarted nothing" ]]
  [ ! -e "${BATS_TEST_TMPDIR}/fake-rex.log" ]
}

@test "rex-restart never reaches a real systemctl or rex when its seams are unset" {
  # Fakes on PATH record any call. _rex_server_stale keeps its own default (the doctor
  # and install paths), so only its own `show` may reach the fake systemctl; the front
  # end's own systemctl and rex calls must fail closed on the nonexistent seam path.
  fake="${BATS_TEST_TMPDIR}/fakebin"
  mkdir -p "${fake}"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 1\n' "${BATS_TEST_TMPDIR}/fake-sc.log" > "${fake}/systemctl"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexit 1\n' "${BATS_TEST_TMPDIR}/fake-rex.log" > "${fake}/rex"
  chmod +x "${fake}/systemctl" "${fake}/rex"
  unset _REX_SYSTEMCTL_BIN _REX_BIN _REX_PROC_ROOT
  PATH="${fake}:${PATH}" run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: rex.service is not running; nothing to restart" ]
  [ ! -e "${BATS_TEST_TMPDIR}/fake-rex.log" ]
  [ "$(sort -u "${BATS_TEST_TMPDIR}/fake-sc.log")" = "--user show rex.service -p ActiveState -p MainPID" ]
}

# --- classification, refusals and inventory (R4 R5 R6 R7 R24 R25) ---------------------

# add_proc <pid> <ppid> <pgrp> <state> <comm> <cgroup> <argv...>: one fixture process. The
# stat tpgid (field 8) defaults to its own group; set_tpgid overrides it for a shell.
add_proc() {
  local pid="$1" ppid="$2" pgrp="$3" state="$4" comm="$5" cg="$6"
  mkdir -p "${_REX_PROC_ROOT}/${pid}" "${_CGROUP_ROOT}${cg}"
  printf '%s (%s) %s %s %s %s 0 %s 0\n' "${pid}" "${comm}" "${state}" "${ppid}" "${pgrp}" "${pgrp}" "${pgrp}" > "${_REX_PROC_ROOT}/${pid}/stat"
  printf '%s\n' "${comm}" > "${_REX_PROC_ROOT}/${pid}/comm"
  printf '0::%s\n' "${cg}" > "${_REX_PROC_ROOT}/${pid}/cgroup"
  printf '%s\n' "${pid}" >> "${_CGROUP_ROOT}${cg}/cgroup.procs"
}

# set_tpgid <shell pid> <tpgid>: the terminal's foreground group as the shell's stat shows it.
set_tpgid() {
  sed -i -E "s/^(([^ ]+) \(.*\) [A-Z] [0-9]+ [0-9]+ [0-9]+ 0) [0-9-]+ /\1 $2 /" "${_REX_PROC_ROOT}/$1/stat"
}

TERM_CG() { printf '%s/terminal-%s' "${RR_CG}" "$1"; }

# add_pane <uuid> <shell pid> <fg pid> <fg name> [status json] [resume json]: a terminal
# block of session "dotfiles" whose shell and foreground the process call reports. The
# shell and foreground processes are created in the block's cgroup (shell group = its pid,
# foreground group = its pid, tpgid = foreground group unless it is the shell).
add_pane() {
  local uuid="$1" shell="$2" fg="$3" name="$4" status="${5:-{\"records\":[]\}}" resume="${6:-{\"records\":[]\}}"
  local blk="block:${uuid}" d="${MOCK_REX_DIR}/call/block:${uuid}"
  mkdir -p "${d}"
  printf '{"child":{"pid":%s,"name":"zsh"},"foreground":{"pid":%s,"name":"%s","cwd":"%s"}}\n' "${shell}" "${fg}" "${name}" "${PANE_CWD-/work/dotfiles}" > "${d}/process.json"
  printf '%s\n' "${status}" > "${d}/program_status.json"
  printf '%s\n' "${resume}" > "${d}/program_resume_records.json"
  add_proc "${shell}" 1 "${shell}" S zsh "$(TERM_CG "${uuid}")"
  if [[ ${fg} != "${shell}" ]]; then
    add_proc "${fg}" "${shell}" "${fg}" S "${name}" "$(TERM_CG "${uuid}")"
    set_tpgid "${shell}" "${fg}"
  fi
  # The restarted claude of a pane with a trusted resume record runs `claude --resume <uuid>`.
  local _ruuid
  _ruuid="$(jq -r '.records[0].command[2] // empty' <<< "${resume}")"
  if [[ -n ${_ruuid} && ${fg} != "${shell}" ]]; then
    printf 'claude\0--resume\0%s\0' "${_ruuid}" > "${_REX_PROC_ROOT}/${fg}/cmdline"
  fi
  printf '%s\n' "${blk}" >> "${BATS_TEST_TMPDIR}/blocklist"
  jq -n --arg l "${PANE_LABEL:-dotfiles}" '{sessions: [{session_id: "session:s1", label: $l}]}' > "${MOCK_REX_LS_FILE}"
  jq -Rn '{blocks: [inputs | {block_id: ., flavor: "com.superlogical.terminal.shell"}]}' < "${BATS_TEST_TMPDIR}/blocklist" > "${MOCK_REX_DIR}/blocks/session:s1.json"
}

TRUSTED='{"records":[{"trusted":true,"command":["claude","--resume","0a1b2c3d-0000-4000-8000-000000000001"]}]}'

@test "rex-restart classify refuses a Claude pane without a trusted resume record" {
  add_pane u1 100 101 claude '{"records":[{"state":"idle","owner":{"pid":101,"name":"claude"}}]}'
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: no trusted resume record; it would need a manual claude --resume"* ]]
}

@test "rex-restart classify refuses an untrusted or non-claude resume record" {
  add_pane u1 100 101 claude '{"records":[{"state":"idle","owner":{"pid":101}}]}' '{"records":[{"trusted":false,"command":["claude","--resume","a"]},{"trusted":true,"command":["claude","--continue"]}]}'
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"no trusted resume record"* ]]
}

@test "rex-restart classify --force still prints the missing resume record but does not refuse" {
  add_pane u1 100 101 claude '{"records":[{"state":"idle","owner":{"pid":101}}]}'
  run_rr --force
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dotfiles / block:u1: claude, claude, state idle, resume none"* ]]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: no trusted resume record; it would need a manual claude --resume"* ]]
}

@test "rex-restart classify prints both the R4 and R5 messages for a blocked pane without a resume record" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"ok?","owner":101}]}'
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"no trusted resume record"* ]]
  [[ "${output}" == *"Claude is waiting on you (ok?); answer it first"* ]]
  run_rr --force
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"no trusted resume record"* ]]
}

@test "rex-restart classify accepts a trusted resume record and prints the row" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dotfiles / block:u1: claude, claude, state done, resume claude --resume 0a1b2c3d-0000-4000-8000-000000000001"* ]]
}

@test "rex-restart classify refuses a blocked Claude, with and without --force" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"approve Bash?","owner":{"pid":101}}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: Claude is waiting on you (approve Bash?); answer it first"* ]]
  run_rr --force
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"Claude is waiting on you (approve Bash?); answer it first"* ]]
}

@test "rex-restart classify ignores a blocked record owned by another claude" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"old","owner":{"pid":55}},{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"waiting on you"* ]]
}

@test "rex-restart classify refuses on any blocked record of the foreground claude, not only the latest" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"x","owner":{"pid":101}},{"state":"working","owner":{"pid":101}}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"Claude is waiting on you (x); answer it first"* ]]
}

@test "rex-restart classify refuses on a blocked record that carries no owner" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"anon"}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"Claude is waiting on you (anon); answer it first"* ]]
}

@test "rex-restart classify reads a bare-number owner" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"bare","owner":101}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"(bare); answer it first"* ]]
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"state done"* ]]
}

@test "rex-restart classify lists a vim pane as will not come back and ignores its children" {
  add_pane u2 200 201 vim
  add_proc 202 201 201 S git "$(TERM_CG u2)"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dotfiles / block:u2: other, vim, will not come back"* ]]
  [[ "${output}" != *"waiting on:"* ]]
}

@test "rex-restart classify lists a shell pane at its prompt without waiting on it" {
  add_pane u3 300 300 zsh
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"dotfiles / block:u3: shell, zsh"* ]]
  [[ "${output}" != *"will not come back"* ]]
}

@test "rex-restart classify skips a block that is not a terminal" {
  add_pane u3 300 300 zsh
  jq '.blocks += [{"block_id":"block:web","flavor":"com.superlogical.browser"}]' "${MOCK_REX_DIR}/blocks/session:s1.json" > "${BATS_TEST_TMPDIR}/b.json"
  mv "${BATS_TEST_TMPDIR}/b.json" "${MOCK_REX_DIR}/blocks/session:s1.json"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"block:web"* ]]
}

@test "rex-restart classify refuses when the process call is unusable" {
  add_pane u3 300 300 zsh
  printf 'not json\n' > "${MOCK_REX_DIR}/call/block:u3/process.json"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart classify refuses when the pane shell's stat is unreadable" {
  add_pane u3 300 300 zsh
  rm "${_REX_PROC_ROOT}/300/stat"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart classify refuses when ControlGroup cannot be read" {
  add_pane u3 300 300 zsh
  printf 'ActiveState=active\nMainPID=4242\n' > "${MOCK_RR_SHOW}"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
}

@test "rex-restart classify prints the connected clients that will disconnect" {
  printf '{"clients":[{"connection_state":"connected","info":{"kind":"app","name":"n1","label":"studio"}},{"connection_state":"disconnected","info":{"name":"gone"}},{"connection_state":"connected","info":{"name":"reception"}},{"connection_state":"connected","info":{"kind":"cli","name":"rex"}}]}\n' > "${MOCK_REX_DIR}/clients.json"
  run_rr
  [ "${status}" -eq 0 ]
  command grep -qx -- '2 clients will disconnect: studio, reception' <<< "${output}"
}

@test "rex-restart classify refuses when the client list fails or has the wrong shape" {
  export MOCK_REX_CLIENT_EXIT=1
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
  unset MOCK_REX_CLIENT_EXIT
  printf '{"clients": 3}\n' > "${MOCK_REX_DIR}/clients.json"
  run_rr
  [ "${status}" -eq 4 ]
}

@test "rex-restart stray agent is refused with and without --force" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  add_proc 150 1 150 S ssh-agent "$(TERM_CG u1)"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: ssh-agent (150) runs inside rex.service; every shell using it would lose it; start it outside Rex first"* ]]
  run_rr --force
  [ "${status}" -eq 4 ]
}

@test "rex-restart stray gpg-agent is refused as an agent" {
  add_pane u3 300 300 zsh
  add_proc 350 1 350 S gpg-agent "$(TERM_CG u3)"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"gpg-agent (350) runs inside rex.service"* ]]
}

@test "rex-restart stray tmux server is refused, bare or with a title" {
  add_pane u3 300 300 zsh
  add_proc 350 1 350 S tmux "$(TERM_CG u3)"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u3: a tmux server runs inside rex.service; its sessions would die"* ]]
  printf 'tmux: server\n' > "${_REX_PROC_ROOT}/350/comm"
  run_rr --force
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"a tmux server runs inside rex.service"* ]]
}

@test "rex-restart stray stopped process is refused" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  add_proc 160 1 160 T claude "$(TERM_CG u1)"
  run_rr --force
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: claude (160) is stopped; resume or end it first"* ]]
}

@test "rex-restart stray make job is listed as waiting on and not refused" {
  add_pane u3 300 300 zsh
  add_proc 360 300 360 S make "$(TERM_CG u3)"
  add_proc 361 1 361 S nohup-job "$(TERM_CG u3)"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"waiting on: make (360)"* ]]
  [[ "${output}" == *"waiting on: nohup-job (361)"* ]]
}

@test "rex-restart stray reparented job is a stray without its parent being used" {
  # The job's ppid (999) is in no cgroup and matches no foreground process; it is outside
  # the foreground group, so it is a stray whatever its parent is.
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  add_proc 170 999 170 S setsid-job "$(TERM_CG u1)"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"waiting on: setsid-job (170)"* ]]
}

@test "rex-restart stray not counted for a Claude's node child and its grandchild" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  add_proc 102 101 102 S node-MainThread "$(TERM_CG u1)"
  add_proc 103 102 103 S firecrawl-mcp "$(TERM_CG u1)"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"waiting on:"* ]]
}

@test "rex-restart stray in a vim pane is still a job but its foreground is not" {
  add_pane u2 200 201 vim
  add_proc 202 201 201 S git "$(TERM_CG u2)"
  add_proc 260 1 260 S make "$(TERM_CG u2)"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"waiting on: make (260)"* ]]
  [[ "${output}" != *"waiting on: git"* ]]
}

@test "rex-restart stray cgroup.procs that cannot be read is noted, not refused" {
  add_pane u3 300 300 zsh
  rm "${_CGROUP_ROOT}$(TERM_CG u3)/cgroup.procs"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"cgroup.procs unreadable; waited on as busy"* ]]
}

@test "rex-restart stray reads a comm with spaces and parentheses in stat" {
  add_pane u3 300 300 zsh
  add_proc 370 1 370 S 'a) S 1 (b' "$(TERM_CG u3)"
  printf 'weird\n' > "${_REX_PROC_ROOT}/370/comm"
  printf '370 (a) S 1 (b) S 1 370 370 0 370 0\n' > "${_REX_PROC_ROOT}/370/stat"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"waiting on: weird (370)"* ]]
}

@test "rex-restart stray process that vanished from /proc is skipped" {
  add_pane u3 300 300 zsh
  printf '999\n' >> "${_CGROUP_ROOT}$(TERM_CG u3)/cgroup.procs"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"(999)"* ]]
  [[ "${output}" != *"unreadable"* ]]
}

@test "rex-restart tmux claude outside rex.service prints unaffected" {
  add_proc 500 1 500 S claude /user.slice/user-1000.slice/tmux-spawn-1.scope
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"claude (500) outside rex.service: unaffected"* ]]
  [[ "${output}" != *"claude (101) outside"* ]]
}

@test "rex-restart stray comms with spaces survive in the waiting-on and stopped messages" {
  add_pane u3 300 300 zsh
  add_proc 380 1 380 S 'Web Content' "$(TERM_CG u3)"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"waiting on: Web Content (380)"* ]]
  add_proc 381 1 381 T 'my vim' "$(TERM_CG u3)"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u3: my vim (381) is stopped; resume or end it first"* ]]
}

@test "rex-restart classify replaces terminal control bytes in every printed field" {
  printf '{"sessions": [{"session_id": "session:s1", "label": "bad\\u001b[2Jlabel"}]}\n' > "${BATS_TEST_TMPDIR}/ls0.json"
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"a\u0007b\u0085c","owner":101}]}'
  cp "${BATS_TEST_TMPDIR}/ls0.json" "${MOCK_REX_LS_FILE}"
  printf '{"clients":[{"connection_state":"connected","info":{"name":"n\\u001b[31mx"}}]}\n' > "${MOCK_REX_DIR}/clients.json"
  add_proc 390 1 390 S $'esc\e[2Jcomm' "$(TERM_CG u1)"
  printf 'esc\033[2Jcomm\n' > "${_REX_PROC_ROOT}/390/comm"
  run_rr --force
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"bad?[2Jlabel / block:u1"* ]]
  [[ "${output}" == *"(a?b?c)"* ]]
  [[ "${output}" == *"n?[31mx"* ]]
  [[ "${output}" == *"esc?[2Jcomm"* ]]
  [[ "${output}" != *$'\e'* ]]
  [[ "${output}" != *$'\a'* ]]
  [[ "${output}" != *$'\xc2\x85'* ]]
}

@test "rex-restart classify replaces raw C1 bytes and DEL" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  printf 'a\x7fb\x9bc\n' > "${_REX_PROC_ROOT}/100/comm"
  add_proc 391 1 391 S x "$(TERM_CG u1)"
  printf 'p\x7fq\x9br\n' > "${_REX_PROC_ROOT}/391/comm"
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"waiting on: p?q?r (391)"* ]]
  [[ "${output}" != *$'\x7f'* ]]
}

@test "rex-restart classify refuses a blocked record even when a later record has an empty state" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"x","owner":101},{"state":"","owner":101}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"Claude is waiting on you (x); answer it first"* ]]
}

@test "rex-restart classify refuses a blocked record with an empty msg and an empty-state sibling" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"","owner":101},{"owner":101}]}' "${TRUSTED}"
  run_rr
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"Claude is waiting on you (); answer it first"* ]]
}

@test "rex-restart classify treats an owner without a numeric pid as no owner" {
  local o
  for o in '{}' '{"pid":null}' '{"pid":"101"}' '{"pid":"999"}' '"abc"'; do
    add_pane u1 100 101 claude "{\"records\":[{\"state\":\"blocked\",\"msg\":\"o\",\"owner\":${o}}]}" "${TRUSTED}"
    run_rr
    [ "${status}" -eq 4 ]
    [[ "${output}" == *"Claude is waiting on you (o); answer it first"* ]]
  done
}

@test "rex-restart classify keeps raw ids for rex calls and cleans ids, names, states and resume at print" {
  # The id is a raw ESC byte (add_pane escapes it into the block list); the JSON fixtures
  # carry the ESC as a \u001b escape, which jq decodes.
  local esc=$'\e'
  add_pane u2 200 201 'vi\u001bm'
  add_pane "u${esc}1" 100 101 claude '{"records":[{"state":"st\u001bate","owner":101}]}' '{"records":[{"trusted":true,"command":["claude","--resume","r\u001b1"]}]}'
  run_rr
  [ "${status}" -eq 0 ]
  [[ "${output}" != *$'\e'* ]]
  [[ "${output}" == *"block:u?1"* ]]
  [[ "${output}" == *"other, vi?m"* ]]
  [[ "${output}" == *"state st?ate"* ]]
  [[ "${output}" == *"resume claude --resume r?1"* ]]
  command grep -q -- "block call -b block:u${esc}1 process" "${MOCK_REX_LOG}"
}

# --- confirm and detach (R8, R9) ---

@test "rex-restart detach: answers other than y or yes exit 130 with no systemd-run call" {
  local _a
  for _a in n N no "" maybe "yes please" " " yy ye yess " yes " "y " 'y\' '\yes'; do
    rm -f "${MOCK_SDRUN_ARGV}"
    run_rr_ans "${_a}"
    [ "${status}" -eq 130 ]
    [ ! -e "${MOCK_SDRUN_ARGV}" ]
  done
}

@test "rex-restart detach: end of input on the prompt exits 130 with no systemd-run call" {
  run "${SCRIPT}" < /dev/null
  [ "${status}" -eq 130 ]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
}

@test "rex-restart detach: prompt text is the R8 question" {
  run_rr_ans n
  [[ "${output}" == *"Restart rex.service when every Claude pane is idle? [y/N]"* ]]
}

@test "rex-restart detach: y, yes, Y and YES start the worker" {
  local _a
  for _a in y yes Y YES Yes; do
    rm -f "${MOCK_SDRUN_ARGV}"
    run_rr_ans "${_a}"
    [ "${status}" -eq 0 ]
    [ -s "${MOCK_SDRUN_ARGV}" ]
  done
}

@test "rex-restart detach: systemd-run gets the exact argv with the defaults" {
  run_rr_ans y
  [ "${status}" -eq 0 ]
  local _self _want
  _self="$(readlink -f "${SCRIPT}")"
  _want="$(printf '%s\n' --user --unit=rex-restart-20261223T120000 --collect --quiet -E "PATH=${PATH}" -- "${_self}" --worker --run 20261223T120000 --poll 5 --timeout 43200 --verify 60 --log "${XDG_STATE_HOME}/rex-restart/20261223T120000.log")"
  [ "$(cat "${MOCK_SDRUN_ARGV}")" = "${_want}" ]
}

@test "rex-restart detach: log path falls back to HOME/.local/state without XDG_STATE_HOME" {
  unset XDG_STATE_HOME
  run_rr_ans y
  [ "${status}" -eq 0 ]
  command grep -qxF -- "${HOME}/.local/state/rex-restart/20261223T120000.log" "${MOCK_SDRUN_ARGV}"
}

@test "rex-restart detach: the environment sets poll, timeout and verify" {
  REX_RESTART_POLL=7 REX_RESTART_TIMEOUT=100 REX_RESTART_VERIFY=9 run_rr_ans y
  [ "${status}" -eq 0 ]
  local _args
  _args="$(tr '\n' ' ' < "${MOCK_SDRUN_ARGV}")"
  [[ "${_args}" == *" --poll 7 --timeout 100 --verify 9 "* ]]
}

@test "rex-restart detach: a flag beats the environment" {
  REX_RESTART_POLL=7 run_rr_ans y --poll 3 --timeout 50 --verify 8 --log "${BATS_TEST_TMPDIR}/my.log"
  [ "${status}" -eq 0 ]
  local _args
  _args="$(tr '\n' ' ' < "${MOCK_SDRUN_ARGV}")"
  [[ "${_args}" == *" --poll 3 --timeout 50 --verify 8 --log ${BATS_TEST_TMPDIR}/my.log "* ]]
}

@test "rex-restart detach: a bad value is a usage error, exit 2, no prompt and no systemd-run" {
  local _v
  for _v in 0 -3 abc 1.5; do
    REX_RESTART_POLL="${_v}" run_rr_ans y
    [ "${status}" -eq 2 ]
  done
  REX_RESTART_TIMEOUT=x run_rr_ans y
  [ "${status}" -eq 2 ]
  REX_RESTART_VERIFY=0 run_rr_ans y
  [ "${status}" -eq 2 ]
  run_rr_ans y --poll 0
  [ "${status}" -eq 2 ]
  run_rr_ans y --timeout abc
  [ "${status}" -eq 2 ]
  [[ "${output}" != *"[y/N]"* ]]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
}

@test "rex-restart detach: an empty environment value uses the default" {
  REX_RESTART_POLL="" REX_RESTART_TIMEOUT="" REX_RESTART_VERIFY="" run_rr_ans y
  [ "${status}" -eq 0 ]
  local _args
  _args="$(tr '\n' ' ' < "${MOCK_SDRUN_ARGV}")"
  [[ "${_args}" == *" --poll 5 --timeout 43200 --verify 60 "* ]]
}

@test "rex-restart detach: each empty environment value alone uses its own default" {
  REX_RESTART_POLL="" REX_RESTART_TIMEOUT=100 REX_RESTART_VERIFY=9 run_rr_ans y
  [ "${status}" -eq 0 ]
  [[ "$(tr '\n' ' ' < "${MOCK_SDRUN_ARGV}")" == *" --poll 5 --timeout 100 --verify 9 "* ]]
  REX_RESTART_POLL=7 REX_RESTART_TIMEOUT="" REX_RESTART_VERIFY=9 run_rr_ans y
  [ "${status}" -eq 0 ]
  [[ "$(tr '\n' ' ' < "${MOCK_SDRUN_ARGV}")" == *" --poll 7 --timeout 43200 --verify 9 "* ]]
  REX_RESTART_POLL=7 REX_RESTART_TIMEOUT=100 REX_RESTART_VERIFY="" run_rr_ans y
  [ "${status}" -eq 0 ]
  [[ "$(tr '\n' ' ' < "${MOCK_SDRUN_ARGV}")" == *" --poll 7 --timeout 100 --verify 60 "* ]]
}

@test "rex-restart detach: --force and --dry-run are passed through" {
  run_rr_ans y --force --dry-run
  [ "${status}" -eq 0 ]
  command grep -qxF -- --force "${MOCK_SDRUN_ARGV}"
  command grep -qxF -- --dry-run "${MOCK_SDRUN_ARGV}"
}

@test "rex-restart detach: without --force and --dry-run neither is passed" {
  run_rr_ans y
  run ! command grep -qxF -- --force "${MOCK_SDRUN_ARGV}"
  run ! command grep -qxF -- --dry-run "${MOCK_SDRUN_ARGV}"
}

@test "rex-restart detach: prints the R9 start line and exits 0" {
  run_rr_ans y
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rex-restart: started rex-restart-20261223T120000; result goes to ntfy and ${XDG_STATE_HOME}/rex-restart/20261223T120000.log; cancel with systemctl --user stop rex-restart-20261223T120000" ]]
}

@test "rex-restart detach: a failing systemd-run prints the R9 failure line and exits 6" {
  MOCK_SDRUN_EXIT=1 run_rr_ans y
  [ "${status}" -eq 6 ]
  [[ "${output}" == *"rex-restart: could not start the detached run; restarted nothing" ]]
  [[ "${output}" != *"started rex-restart-"* ]]
}

@test "rex-restart detach: a refusal makes no systemd-run call" {
  set_show inactive 0
  run_rr_ans y
  [ "${status}" -eq 4 ]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
  set_show active 4242
  export MOCK_RR_UNITS="rex-restart-1234.service loaded active running rex-restart"
  run_rr_ans y
  [ "${status}" -eq 4 ]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
}

@test "rex-restart worker: a missing required flag is a usage error and prompts for nothing" {
  run "${SCRIPT}" --worker --run 20261223T120000 --poll 5 --timeout 60 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null
  [ "${status}" -eq 2 ]
  [[ "${output}" == "usage: rex-restart "* ]]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
  [ ! -s "${MOCK_REX_LOG}" ]
}

@test "rex-restart detach: a relative --log is made absolute against the working directory" {
  mkdir -p "${BATS_TEST_TMPDIR}/cwd"
  cd "${BATS_TEST_TMPDIR}/cwd"
  run_rr_ans y --log my.log
  [ "${status}" -eq 0 ]
  command grep -qxF -- "${PWD}/my.log" "${MOCK_SDRUN_ARGV}"
  [[ "${output}" == *"result goes to ntfy and ${PWD}/my.log;"* ]]
  [ ! -e "${PWD}/my.log" ]
}

@test "rex-restart detach: the log's parent tree is created, mode 700 on the leaf" {
  run_rr_ans y --log "${BATS_TEST_TMPDIR}/a/b/c.log"
  [ "${status}" -eq 0 ]
  [ -d "${BATS_TEST_TMPDIR}/a/b" ]
  [ ! -e "${BATS_TEST_TMPDIR}/a/b/c.log" ]
  [ "$(stat -c %a "${BATS_TEST_TMPDIR}/a/b")" = 700 ]
}

@test "rex-restart detach: the default state directory exists after the detach" {
  run_rr_ans y
  [ "${status}" -eq 0 ]
  [ -d "${XDG_STATE_HOME}/rex-restart" ]
}

@test "rex-restart detach: a log directory that cannot be created exits 6 with the failure line" {
  : > "${BATS_TEST_TMPDIR}/afile"
  run_rr_ans y --log "${BATS_TEST_TMPDIR}/afile/sub/x.log"
  [ "${status}" -eq 6 ]
  [[ "${output}" == *"rex-restart: could not start the detached run; restarted nothing" ]]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
}

@test "rex-restart detach: a unit that appears while the prompt waits is refused with exit 4" {
  local _w="${BATS_TEST_TMPDIR}/sc-wrap" _n="${BATS_TEST_TMPDIR}/lu-count"
  cat > "${_w}" << STUB
#!/usr/bin/env bash
if [[ "\$2" == list-units ]]; then
  c=\$(cat "${_n}" 2> /dev/null || printf 0)
  printf '%s' \$((c + 1)) > "${_n}"
  if [[ \${c} -ge 1 ]]; then
    printf '%s\\n' "rex-restart-777.service loaded active running rex-restart"
    exit 0
  fi
fi
exec "${_REX_SYSTEMCTL_BIN}" "\$@"
STUB
  chmod +x "${_w}"
  export _REX_SYSTEMCTL_BIN="${_w}"
  run_rr_ans y
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: run rex-restart-777.service is already pending; cancel it with systemctl --user stop rex-restart-777.service" ]]
  [ ! -e "${MOCK_SDRUN_ARGV}" ]
}

@test "rex-restart detach: the worker path is the real file through a symlink and a relative path" {
  local _real
  _real="$(readlink -f "${SCRIPT}")"
  ln -s "${SCRIPT}" "${BATS_TEST_TMPDIR}/link-rr"
  run "${BATS_TEST_TMPDIR}/link-rr" <<< "y"
  [ "${status}" -eq 0 ]
  command grep -qxF -- "${_real}" "${MOCK_SDRUN_ARGV}"
  rm -f "${MOCK_SDRUN_ARGV}"
  cd "${REPO_ROOT}"
  run bin/rex-restart <<< "y"
  [ "${status}" -eq 0 ]
  command grep -qxF -- "${_real}" "${MOCK_SDRUN_ARGV}"
}

@test "rex-restart detach: a PATH entry with a space is one PATH= argument" {
  PATH="${PATH}:/opt/with space/bin" run_rr_ans y
  [ "${status}" -eq 0 ]
  command grep -qxF -- "PATH=${PATH}:/opt/with space/bin" "${MOCK_SDRUN_ARGV}"
}

# --- the detached worker (R10 R11 R12 R13 R14 R15 R23 R26) -----------------------------

# run_worker [extra args]: the worker as the detached unit starts it; stdin is /dev/null.
run_worker_raw() {
  run "${SCRIPT}" --worker --run t --poll 1 --timeout "${WTIMEOUT:-4}" --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" "$@" < /dev/null
}

# run_worker [extra args]: run_worker_raw with the result line (R18, always last) taken off
# output and lines into RESULT_LINE, since most tests are about the lines before it.
run_worker() {
  run_worker_raw "$@"
  RESULT_LINE=""
  if [[ ${#lines[@]} -gt 0 && "${lines[-1]}" == "rex-restart: result: "* ]]; then
    RESULT_LINE="${lines[-1]}"
    unset 'lines[-1]'
    if [[ ${output} == *$'\n'* ]]; then output="${output%$'\n'*}"; else output=""; fi
  fi
}

restart_calls() {
  command grep -- ' restart rex.service' "${MOCK_CALLS_FILE}" | wc -l
}

# status_seq <uuid> <n> <json>: the program_status the n-th call returns (the highest n
# repeats once the calls run past it).
status_seq() {
  printf '%s\n' "$3" > "${MOCK_REX_DIR}/call/block:$1/program_status.$2.json"
}

@test "rex-restart worker: inside rex.service it refuses and calls neither rex nor systemctl" {
  printf '0::/user.slice/app.slice/rex.service/terminal-abc\n' > "${_REX_PROC_ROOT}/self/cgroup"
  run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: worker is inside rex.service; restarted nothing" ]
  [ ! -s "${MOCK_REX_LOG}" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "rex-restart worker: an unreadable own cgroup refuses the same way" {
  rm -f "${_REX_PROC_ROOT}/self/cgroup"
  run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: worker is inside rex.service; restarted nothing" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "rex-restart worker: a held lock exits 4 with the lock message and restarts nothing" {
  ( exec 8> "${_REX_RESTART_LOCK}"; "${_FLOCK_BIN}" -n 8 && touch "${BATS_TEST_TMPDIR}/held" && exec sleep 50 ) 3>&- &
  local _holder=$!
  wait_until test -e "${BATS_TEST_TMPDIR}/held"
  run_worker
  kill "${_holder}" 2> /dev/null
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: another run holds the lock; restarted nothing" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: an unset flock seam fails closed under bats" {
  unset _FLOCK_BIN
  run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: another run holds the lock; restarted nothing" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a server already on the installed build exits 0 with nothing to do" {
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  run_worker
  [ "${status}" -eq 0 ]
  [ "${output}" = "rex-restart: rex.service already runs the installed build; nothing to do" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a changed unit file is a reason to restart a current server" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  MOCK_RR_NEED_RELOAD=yes run_worker
  [ "${status}" -eq 0 ]
  [ "$(reload_calls)" -eq 1 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart: a unit file newer than the running service counts after a daemon-reload too" {
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  : > "${BATS_TEST_TMPDIR}/rex.service"
  : > "${BATS_TEST_TMPDIR}/drop.conf"
  source "${REPO_ROOT}/lib/rex_restart.sh"
  _show_unit() { # <start> <fragment> <drop-ins>
    printf 'ActiveState=active\nMainPID=4242\nActiveEnterTimestamp=@%s\nFragmentPath=%s\nDropInPaths=%s\n' "$@" > "${MOCK_RR_SHOW}"
  }
  local _now
  _now="$(date +%s)"
  _show_unit $((_now - 1000)) "${BATS_TEST_TMPDIR}/rex.service" ""
  run _rr_restart_due
  [ "${status}" -eq 0 ]
  _show_unit $((_now + 1000)) "${BATS_TEST_TMPDIR}/rex.service" ""
  run _rr_restart_due
  [ "${status}" -eq 1 ]
  # The second drop-in counts as well, and a listed file that is gone does not.
  _show_unit $((_now - 1000)) /nonexistent/rex.service "/nonexistent/a.conf ${BATS_TEST_TMPDIR}/drop.conf"
  run _rr_restart_due
  [ "${status}" -eq 0 ]
  _show_unit $((_now - 1000)) /nonexistent/rex.service ""
  run _rr_restart_due
  [ "${status}" -eq 1 ]
}

@test "rex-restart says why it asks when only the unit file changed" {
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  export MOCK_RR_NEED_RELOAD=yes MOCK_REX_LS_EXIT=1
  run_rr
  [[ "${output}" == *"the unit file of rex.service changed after it started"* ]]
}

@test "rex-restart refuses, never reports current, when it cannot read the binary" {
  rm -f "${_REX_PROC_ROOT}/4242/exe"
  run_rr
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot read which binary rex.service runs; restarted nothing" ]
}

@test "_rex_server_stale tells a current binary from one it cannot read" {
  source "${REPO_ROOT}/lib/rex_restart.sh"
  run _rex_server_stale
  [ "${status}" -eq 0 ]
  ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  run _rex_server_stale
  [ "${status}" -eq 1 ]
  rm -f "${_REX_PROC_ROOT}/4242/exe"
  run _rex_server_stale
  [ "${status}" -eq 2 ]
}

@test "rex-restart worker: an inactive rex.service is refused with exit 4" {
  set_show inactive 0
  run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: rex.service is not running; nothing to restart" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: an empty inventory restarts exactly once" {
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  command grep -qxF -- '--user restart rex.service' "${MOCK_CALLS_FILE}"
}

@test "rex-restart worker: it reads no REX_RESTART_ variable" {
  REX_RESTART_POLL=abc REX_RESTART_TIMEOUT=abc REX_RESTART_VERIFY=abc run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: an unlistable inventory refuses with exit 4" {
  export MOCK_REX_LS_EXIT=1
  run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: cannot list Rex sessions; restarted nothing" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a pane with no program_status record is busy until the timeout" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [[ "${lines[0]}" =~ ^rex-restart:\ [0-9]+s:\ waiting\ on\ dotfiles\ /\ block:u1$ ]]
  [ "${lines[1]}" = "rex-restart: still busy after 1s: dotfiles / block:u1; restarted nothing" ]
  [ "${#lines[@]}" -eq 2 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a record owned by another pid is busy" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":55}}]}' "${TRUSTED}"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: an ownerless working record beside an idle owned one is busy" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101},{"state":"working"}]}' "${TRUSTED}"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: only ownerless records are busy, never idle" {
  add_pane u1 100 101 claude '{"records":[{"state":"done"}]}' "${TRUSTED}"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: working then done from the owner is busy, whatever order" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":{"pid":101}},{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: done and done from the owner is idle and restarts once" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":{"pid":101}},{"state":"done","owner":101}]}' "${TRUSTED}"
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: idle, done and error all count as idle" {
  add_pane u1 100 101 claude '{"records":[{"state":"idle","owner":101},{"state":"done","owner":101},{"state":"error","owner":101}]}' "${TRUSTED}"
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: a record of another pid does not make an idle pane busy" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":{"pid":55}},{"state":"done","owner":{"pid":101}}]}' "${TRUSTED}"
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: working then done restarts once after two idle polls" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"working","owner":{"pid":101}}]}'
  status_seq u1 2 '{"records":[{"state":"done","owner":{"pid":101}}]}'
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  # poll 1 busy, polls 2 and 3 idle, then the final re-read
  [ "$(cat "${MOCK_REX_DIR}/.count/block:u1.program_status")" -eq 4 ]
}

@test "rex-restart worker: busy on the final re-check resumes polling and restarts once idle again" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"done","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"done","owner":101}]}'
  status_seq u1 3 '{"records":[{"state":"working","owner":101}]}'
  status_seq u1 4 '{"records":[{"state":"done","owner":101}]}'
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  [ "$(cat "${MOCK_REX_DIR}/.count/block:u1.program_status")" -eq 6 ]
}

@test "rex-restart worker: a later block ls of the wrong shape is busy, then polling resumes and restarts" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  local _b="${MOCK_REX_DIR}/blocks/session:s1"
  cp "${_b}.json" "${_b}.1.json"
  printf 'not json\n' > "${_b}.2.json"
  cp "${_b}.json" "${_b}.3.json"
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  [ "$(cat "${MOCK_REX_DIR}/.count/ls.session:s1")" -ge 3 ]
  [[ "${output}" == *"waiting on cannot list Rex sessions"* ]]
}

@test "rex-restart worker: a binary that is current at the final re-check exits 0 without restarting" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  local _w="${BATS_TEST_TMPDIR}/rex-wrap"
  cat > "${_w}" << STUB
#!/usr/bin/env bash
"${REPO_ROOT}/tests/mocks/rex" "\$@"
rc=\$?
n=\$(cat "${MOCK_REX_DIR}/.count/block:u1.program_status" 2> /dev/null || printf 0)
[[ \${n} -ge 3 ]] && ln -sfn /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
exit \${rc}
STUB
  chmod +x "${_w}"
  export _REX_BIN="${_w}"
  run_worker
  [ "${status}" -eq 0 ]
  [ "${output}" = "rex-restart: rex.service already runs the installed build; nothing to do" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a background job in the pane's cgroup is busy" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  add_proc 300 1 300 S sleep "$(TERM_CG u1)"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a shell pane with a job is busy and a bare shell is idle" {
  add_pane u1 100 100 zsh
  add_proc 300 1 300 S sleep "$(TERM_CG u1)"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
  rm -f "${_CGROUP_ROOT}$(TERM_CG u1)/cgroup.procs"
  printf '100\n' > "${_CGROUP_ROOT}$(TERM_CG u1)/cgroup.procs"
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: an unreadable cgroup.procs is busy" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  rm -f "${_CGROUP_ROOT}$(TERM_CG u1)/cgroup.procs"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a Claude pane first seen without a resume record is refused with exit 4" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":101}]}' "${TRUSTED}"
  cp "${MOCK_REX_DIR}/blocks/session:s1.json" "${MOCK_REX_DIR}/blocks/session:s1.1.json"
  add_pane u2 200 201 claude '{"records":[{"state":"working","owner":201}]}'
  cp "${MOCK_REX_DIR}/blocks/session:s1.json" "${MOCK_REX_DIR}/blocks/session:s1.2.json"
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u2: no trusted resume record; it would need a manual claude --resume"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a blocked Claude is refused at the start with exit 4" {
  add_pane u1 100 101 claude '{"records":[{"state":"blocked","msg":"ok?","owner":101}]}' "${TRUSTED}"
  run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: Claude is waiting on you (ok?); answer it first"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: --force lets a pane without a resume record through" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}'
  run_worker
  [ "${status}" -eq 4 ]
  run_worker --force
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: --dry-run reports the restart point and never restarts" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  run_worker --dry-run
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rex-restart: dry run: would restart rex.service now" ]]
  [ "$(restart_calls)" -eq 0 ]
}

# R28: daemon-reload before the restart when the unit file changed on disk.
reload_calls() {
  command grep -c -- ' daemon-reload' "${MOCK_CALLS_FILE}" || true
}

@test "rex-restart worker: NeedDaemonReload=yes runs one daemon-reload before the restart and logs it" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  MOCK_RR_NEED_RELOAD=yes run_worker
  [ "${status}" -eq 0 ]
  [ "$(reload_calls)" -eq 1 ]
  [ "$(restart_calls)" -eq 1 ]
  [[ "${output}" == *"rex-restart: unit file changed on disk; ran daemon-reload"* ]]
  local _r _s
  _r="$(command grep -n -- ' daemon-reload' "${MOCK_CALLS_FILE}" | cut -d: -f1)"
  _s="$(command grep -n -- ' restart rex.service' "${MOCK_CALLS_FILE}" | cut -d: -f1)"
  [ "${_r}" -lt "${_s}" ]
}

@test "rex-restart worker: NeedDaemonReload=no runs no daemon-reload and logs nothing about it" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  MOCK_RR_NEED_RELOAD=no run_worker
  [ "${status}" -eq 0 ]
  [ "$(reload_calls)" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  [[ "${output}" != *"daemon-reload"* ]]
}

@test "rex-restart worker: an empty, garbage or unreadable NeedDaemonReload runs the reload (fail closed)" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  local _v
  for _v in "" maybe __fail__; do
    : > "${MOCK_CALLS_FILE}"
    MOCK_RR_NEED_RELOAD="${_v}" run_worker
    [ "${status}" -eq 0 ]
    [ "$(reload_calls)" -eq 1 ]
    [ "$(restart_calls)" -eq 1 ]
  done
}

@test "rex-restart worker: a failed daemon-reload exits 4, restarts nothing and says so in the result" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  ntfy_cfg bruce
  MOCK_RR_NEED_RELOAD=yes MOCK_RR_RELOAD_EXIT=3 run_worker
  [ "${status}" -eq 4 ]
  [ "$(restart_calls)" -eq 0 ]
  [[ "${output}" == *"rex-restart: systemctl --user daemon-reload exited 3; restarted nothing" ]]
  [ "${RESULT_LINE}" = "rex-restart: result: systemctl --user daemon-reload exited 3; restarted nothing (exit 4)" ]
  command grep -qF -- "systemctl --user daemon-reload exited 3; restarted nothing (exit 4)" "${MOCK_CURL_ARGV}"
}

@test "rex-restart worker: --dry-run of a stale server neither reads NeedDaemonReload nor reloads" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  MOCK_RR_NEED_RELOAD=yes run_worker --dry-run
  [ "${status}" -eq 0 ]
  [ "$(reload_calls)" -eq 0 ]
  [[ "${output}" == *"rex-restart: dry run: would restart rex.service now" ]]
  run ! command grep -q -- 'NeedDaemonReload' "${MOCK_CALLS_FILE}"
}

@test "rex-restart worker: SIGINT and SIGTERM during the wait cancel with exit 130 and never restart" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":101}]}' "${TRUSTED}"
  # bash can drop a SIGINT that arrives while it runs a $(...), so the signal goes out once
  # the worker has started its sleep between polls: there it sits in a plain wait.
  sleep_probe
  export _REX_RESTART_SLEEP=20
  local _sig
  for _sig in TERM INT; do
    rm -f "${BATS_TEST_TMPDIR}/sleep-called"
    # a background job starts with SIGINT ignored, which a trap cannot undo
    PATH="${SLEEP_PATH}" env --default-signal=INT "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
    local _pid=$!
    wait_until test -s "${BATS_TEST_TMPDIR}/sleep-called"
    local _rc=0 _t0="${SECONDS}"
    kill "-${_sig}" "${_pid}"
    wait "${_pid}" || _rc=$?
    # The cancel ends the pending 20 s sleep instead of waiting it out.
    [ "$((SECONDS - _t0))" -lt 10 ]
    [ "${_rc}" -eq 130 ]
    [ "$(tail -n 2 "${BATS_TEST_TMPDIR}/w.out" | head -n 1)" = "rex-restart: cancelled; restarted nothing" ]
    [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "rex-restart: result: cancelled; restarted nothing (exit 130)" ]
    [ "$(restart_calls)" -eq 0 ]
  done
}

@test "rex-restart worker: a restart that systemctl rejects exits 5 after one attempt" {
  export MOCK_RR_RESTART_EXIT=1
  run_worker
  [ "${status}" -eq 5 ]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: a known pane that goes blocked mid-wait is busy, not refused, and restarts once when done" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"working","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"blocked","msg":"ok?","owner":101}]}'
  status_seq u1 3 '{"records":[{"state":"done","owner":101}]}'
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  [[ "${output}" != *"waiting on you"* ]]
}

@test "rex-restart worker: a new pane with a blocked record mid-wait is refused with exit 4" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":101}]}' "${TRUSTED}"
  cp "${MOCK_REX_DIR}/blocks/session:s1.json" "${MOCK_REX_DIR}/blocks/session:s1.1.json"
  add_pane u2 200 201 claude '{"records":[{"state":"blocked","msg":"new","owner":201}]}' "${TRUSTED}"
  cp "${MOCK_REX_DIR}/blocks/session:s1.json" "${MOCK_REX_DIR}/blocks/session:s1.2.json"
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u2: Claude is waiting on you (new); answer it first"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a stopped stray first seen in a known pane mid-wait is refused with exit 4" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"working","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"working","owner":101}]}'
  local _w="${BATS_TEST_TMPDIR}/rex-wrap"
  cat > "${_w}" << STUB
#!/usr/bin/env bash
"${REPO_ROOT}/tests/mocks/rex" "\$@"
rc=\$?
n=\$(cat "${MOCK_REX_DIR}/.count/block:u1.program_status" 2> /dev/null || printf 0)
if [[ \${n} -ge 2 && ! -e "${_REX_PROC_ROOT}/300" ]]; then
  mkdir -p "${_REX_PROC_ROOT}/300"
  printf '300 (vim) T 1 300 300 0 300 0\n' > "${_REX_PROC_ROOT}/300/stat"
  printf 'vim\n' > "${_REX_PROC_ROOT}/300/comm"
  printf '300\n' >> "${_CGROUP_ROOT}$(TERM_CG u1)/cgroup.procs"
fi
exit \${rc}
STUB
  chmod +x "${_w}"
  export _REX_BIN="${_w}"
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"vim (300) is stopped; resume or end it first"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a stopped stray already present at the first poll is refused with exit 4" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  add_proc 300 1 300 T vim "$(TERM_CG u1)"
  run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"vim (300) is stopped"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a blocked record at the first poll refuses at the start even when later ones are done" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"blocked","msg":"first","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"done","owner":101}]}'
  run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"Claude is waiting on you (first); answer it first"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: --force prints the R4 notice for a pane without a resume record and goes on" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}'
  run_worker --force
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: no trusted resume record; it would need a manual claude --resume"* ]]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: a SIGTERM during the first stale check cancels with exit 130" {
  local _w="${BATS_TEST_TMPDIR}/sc-slow"
  gated_stub "${_w}" "${REPO_ROOT}/tests/stubs/rex-restart-systemctl"
  export _REX_SYSTEMCTL_BIN="${_w}"
  "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$!
  wait_until test -e "${_w}.ready"
  kill -TERM "${_pid}"
  touch "${_w}.go"
  local _rc=0
  wait "${_pid}" || _rc=$?
  [ "${_rc}" -eq 130 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/w.out")" = "rex-restart: cancelled; restarted nothing"$'\n'"rex-restart: result: cancelled; restarted nothing (exit 130)" ]
  [ "$(restart_calls)" -eq 0 ]
}

# sleep_probe: put a `sleep` wrapper first on a PATH kept in SLEEP_PATH. It records every call in
# sleep-called and, when fd 8 (the lock) is open in the sleep process, a line in sleep-fd8, then
# runs the real sleep. Only the worker is started with SLEEP_PATH, so the test's own sleeps are
# never recorded.
sleep_probe() {
  local _real _dir="${BATS_TEST_TMPDIR}/sleep-bin"
  _real="$(command -v sleep)"
  mkdir -p "${_dir}"
  cat > "${_dir}/sleep" << STUB
#!/usr/bin/env bash
printf 'called\\n' >> "${BATS_TEST_TMPDIR}/sleep-called"
[[ -e /proc/self/fd/8 ]] && printf 'open\\n' >> "${BATS_TEST_TMPDIR}/sleep-fd8"
exec "${_real}" "\$@"
STUB
  chmod +x "${_dir}/sleep"
  SLEEP_PATH="${_dir}:${PATH}"
}

@test "rex-restart worker: the lock is on fd 8 while it waits and no child holds fd 8" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":101}]}' "${TRUSTED}"
  local _w="${BATS_TEST_TMPDIR}/rex-fd" _kids="${BATS_TEST_TMPDIR}/kid-fd8"
  cat > "${_w}" << STUB
#!/usr/bin/env bash
[[ -e /proc/self/fd/8 ]] && printf 'open\n' >> "${_kids}"
exec "${REPO_ROOT}/tests/mocks/rex" "\$@"
STUB
  chmod +x "${_w}"
  export _REX_BIN="${_w}"
  local _sc="${BATS_TEST_TMPDIR}/sc-fd" _scfd="${BATS_TEST_TMPDIR}/sc-fd8"
  cat > "${_sc}" << STUB
#!/usr/bin/env bash
[[ -e /proc/self/fd/8 ]] && printf 'open\n' >> "${_scfd}"
exec "${REPO_ROOT}/tests/stubs/rex-restart-systemctl" "\$@"
STUB
  chmod +x "${_sc}"
  export _REX_SYSTEMCTL_BIN="${_sc}"
  sleep_probe
  PATH="${SLEEP_PATH}" "${SCRIPT}" --worker --run t --poll 1 --timeout 40 --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > /dev/null 2>&1 3>&- &
  local _pid=$! _i _held=0 _link
  # Until the lock was seen 20 times and the worker has slept: about 20 s at most.
  for _i in $(seq 1 400); do
    _link="$(readlink "/proc/${_pid}/fd/8" 2> /dev/null || true)"
    [[ ${_link} == "${_REX_RESTART_LOCK}" ]] && _held=$((_held + 1))
    [[ -z ${_link} || ${_link} == "${_REX_RESTART_LOCK}" ]] || { kill "${_pid}"; false; }
    [[ ${_held} -lt 20 || ! -s "${BATS_TEST_TMPDIR}/sleep-called" ]] || break
    sleep 0.05
  done
  kill "${_pid}" 2> /dev/null || true
  wait "${_pid}" 2> /dev/null || true
  [ "${_held}" -gt 0 ]
  [ ! -e "${_kids}" ]
  [ ! -e "${_scfd}" ]
  [ -s "${BATS_TEST_TMPDIR}/sleep-called" ]
  [ ! -e "${BATS_TEST_TMPDIR}/sleep-fd8" ]
}

@test "rex-restart worker: no sleep of the verify loop holds fd 8" {
  ln -sfn '/usr/bin/rex (deleted)' "${_REX_PROC_ROOT}/5252/exe"
  sleep_probe
  PATH="${SLEEP_PATH}" run "${SCRIPT}" --worker --run t --poll 1 --timeout 4 --verify 2 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"missing: rex.service still runs the replaced binary"* ]]
  [ -s "${BATS_TEST_TMPDIR}/sleep-called" ]
  [ ! -e "${BATS_TEST_TMPDIR}/sleep-fd8" ]
}

# wrap_rex <body>: a _REX_BIN wrapper that runs the mock, then <body> with n = the number
# of program_status calls block:u1 has seen.
wrap_rex() {
  local _w="${BATS_TEST_TMPDIR}/rex-wrap"
  cat > "${_w}" << STUB
#!/usr/bin/env bash
"${REPO_ROOT}/tests/mocks/rex" "\$@"
rc=\$?
n=\$(cat "${MOCK_REX_DIR}/.count/block:u1.program_status" 2> /dev/null || printf 0)
$1
exit \${rc}
STUB
  chmod +x "${_w}"
  export _REX_BIN="${_w}"
}

@test "rex-restart worker: a first-poll job that turns stopped mid-wait is refused with exit 4" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  add_proc 300 1 300 S vim "$(TERM_CG u1)"
  wrap_rex "[[ \${n} -ge 2 ]] && sed -i 's/^300 (vim) S/300 (vim) T/' \"${_REX_PROC_ROOT}/300/stat\""
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"vim (300) is stopped; resume or end it first"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: a known pane that loses its resume record mid-wait is refused with exit 4" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"working","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"done","owner":101}]}'
  wrap_rex "[[ \${n} -ge 2 ]] && printf '{\"records\":[]}\\n' > \"${MOCK_REX_DIR}/call/block:u1/program_resume_records.json\""
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 4 ]
  [[ "${output}" == *"rex-restart: dotfiles / block:u1: no trusted resume record; it would need a manual claude --resume"* ]]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: --force prints the R4 notice of a pane that loses its resume record mid-wait and goes on" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED}"
  status_seq u1 1 '{"records":[{"state":"working","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"done","owner":101}]}'
  wrap_rex "[[ \${n} -ge 2 ]] && printf '{\"records\":[]}\\n' > \"${MOCK_REX_DIR}/call/block:u1/program_resume_records.json\""
  WTIMEOUT=10 run_worker --force
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"no trusted resume record; it would need a manual claude --resume"* ]]
  [ "$(restart_calls)" -eq 1 ]
}

@test "rex-restart worker: _rr_pane_busy is busy for a stopped, agent or tmux stray, never for none" {
  source "${REPO_ROOT}/lib/rex_restart.sh"
  # shellcheck disable=SC2034 # read by _rr_pane_busy from the sourced lib/rex_restart.sh
  RR_BLK_NOTE=("") RR_BLK_KIND=(shell) RR_BLK_FGPID=(100) RR_BLK_STATUS=("")
  local _k
  for _k in "stopped 5 vim" "agent 5 ssh-agent" "tmux 5 tmux" "job 5 sleep"; do
    # shellcheck disable=SC2034 # read by _rr_pane_busy from the sourced lib/rex_restart.sh
    RR_BLK_STRAYS=("${_k}")
    _rr_pane_busy 0
  done
  # shellcheck disable=SC2034 # read by _rr_pane_busy from the sourced lib/rex_restart.sh
  RR_BLK_STRAYS=("")
  run _rr_pane_busy 0
  [ "${status}" -eq 1 ]
}

@test "rex-restart worker: rex.service inactive at the final re-read exits 4 with the not-running message" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  wrap_rex "[[ \${n} -ge 3 ]] && printf 'ActiveState=inactive\\nMainPID=0\\nControlGroup=${RR_CG}\\n' > \"${MOCK_RR_SHOW}\""
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 4 ]
  [ "${output}" = "rex-restart: rex.service is not running; nothing to restart" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart worker: no child holds fd 8 through the final re-check and the restart" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  local _sc="${BATS_TEST_TMPDIR}/sc-fd" _scfd="${BATS_TEST_TMPDIR}/sc-fd8"
  cat > "${_sc}" << STUB
#!/usr/bin/env bash
[[ -e /proc/self/fd/8 ]] && printf '%s\\n' "\$*" >> "${_scfd}"
exec "${REPO_ROOT}/tests/stubs/rex-restart-systemctl" "\$@"
STUB
  chmod +x "${_sc}"
  export _REX_SYSTEMCTL_BIN="${_sc}"
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 0 ]
  [ "$(restart_calls)" -eq 1 ]
  [ ! -e "${_scfd}" ]
}

@test "rex-restart worker: a SIGTERM while the flock runs cancels with exit 130" {
  local _fl="${BATS_TEST_TMPDIR}/flock-slow"
  gated_stub "${_fl}" "$(command -v flock)"
  export _FLOCK_BIN="${_fl}"
  "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$!
  wait_until test -e "${_fl}.ready"
  kill -TERM "${_pid}"
  touch "${_fl}.go"
  local _rc=0
  wait "${_pid}" || _rc=$?
  [ "${_rc}" -eq 130 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/w.out")" = "rex-restart: cancelled; restarted nothing"$'\n'"rex-restart: result: cancelled; restarted nothing (exit 130)" ]
  [ "$(restart_calls)" -eq 0 ]
}

# --- verify, report and ntfy (R16 R17 R18) ---------------------------------------------

# A config file holding the ntfy channel, read through _REX_RESTART_LOCAL_CFG.
# The default password is built per run so no password-shaped literal sits in the file.
ntfy_cfg() {
  RR_PW="${2:-pw${BATS_TEST_NUMBER}x${RANDOM}}"
  printf 'NTFY_URL=https://ntfy.test\nNTFY_TOPIC=rr\nNTFY_WEEKLY_TOPIC=weekly\nNTFY_USER=%q\nNTFY_PASSWORD=%q\n' "${1:-bruce}" "${RR_PW}" > "${_REX_RESTART_LOCAL_CFG}"
  # NTFY_OMIT=<name> leaves that setting out of the file.
  [[ -z ${NTFY_OMIT:-} ]] || sed -i "/^${NTFY_OMIT}=/d" "${_REX_RESTART_LOCAL_CFG}"
}

DONE1='{"records":[{"state":"done","owner":101}]}'
TRUSTED_ABC='{"records":[{"trusted":true,"command":["claude","--resume","0a1b2c3d-0000-4000-8000-000000000001"]}]}'

@test "rex-restart verify: every session and pane back exits 0 with ok lines" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  run_worker
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rex-restart: ok: session session:s1 (dotfiles)"* ]]
  [[ "${output}" == *"rex-restart: ok: dotfiles / block:u1: claude --resume 0a1b2c3d-0000-4000-8000-000000000001 is running"* ]]
  [[ "${output}" == *"rex-restart: ok: rex.service runs the installed build"* ]]
  [[ "${output}" != *"missing:"* ]]
}

@test "rex-restart verify: a Claude in another block does not satisfy a missing pane" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  add_pane u2 200 201 claude '{"records":[{"state":"done","owner":201}]}' "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"missing: dotfiles / block:u1: claude --resume 0a1b2c3d-0000-4000-8000-000000000001"* ]]
  [[ "${output}" == *"cd -- /work/dotfiles && claude --resume 0a1b2c3d-0000-4000-8000-000000000001"* ]]
  [[ "${output}" == *"rex-restart: ok: dotfiles / block:u2: claude --resume 0a1b2c3d-0000-4000-8000-000000000001 is running"* ]]
  [[ "${output}" != *"missing: dotfiles / block:u2"* ]]
}

@test "rex-restart verify: a session that is not listed again is missing" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  printf '{"sessions": []}\n' > "${BATS_TEST_TMPDIR}/ls.after"
  # the listing is read once before the restart; afterwards the file is swapped by the stub
  cat > "${BATS_TEST_TMPDIR}/rexwrap" << 'WRAP'
#!/usr/bin/env bash
if grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}" 2> /dev/null && [[ " $* " == *" ls "* ]]; then
  cat "${BATS_TEST_TMPDIR}/ls.after"
  exit 0
fi
exec "${REAL_REX}" "$@"
WRAP
  chmod +x "${BATS_TEST_TMPDIR}/rexwrap"
  export REAL_REX="${_REX_BIN}" _REX_BIN="${BATS_TEST_TMPDIR}/rexwrap"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"missing: session session:s1 (dotfiles)"* ]]
}

@test "rex-restart verify: a failed unit makes no rex call and prints the recovery line" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  set_show_after failed
  run_worker
  [ "${status}" -eq 5 ]
  [ ! -s "${MOCK_REX_LOG}.after" ]
  [[ "${output}" == *"missing: rex.service is failed"* ]]
  [[ "${output}" == *"cd -- /work/dotfiles && claude --resume 0a1b2c3d-0000-4000-8000-000000000001"* ]]
  [[ "${output}" == *"systemctl --user reset-failed rex.service rex.socket && systemctl --user start rex.socket"* ]]
}

@test "rex-restart verify: an inactive unit gets no recovery line" {
  set_show_after inactive
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"missing: rex.service is inactive"* ]]
  [[ "${output}" != *"reset-failed"* ]]
  [ ! -s "${MOCK_REX_LOG}.after" ]
}

@test "rex-restart verify: a restart that exits 1 still verifies and exits 5" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  export MOCK_RR_RESTART_EXIT=1
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"missing: systemctl --user restart rex.service exited 1"* ]]
  [[ "${output}" == *"rex-restart: ok: dotfiles / block:u1: claude --resume 0a1b2c3d-0000-4000-8000-000000000001 is running"* ]]
  [ -s "${MOCK_REX_LOG}.after" ]
}

@test "rex-restart verify: a server still on the deleted binary is missing" {
  ln -sfn '/usr/bin/rex (deleted)' "${_REX_PROC_ROOT}/5252/exe"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"missing: rex.service still runs the replaced binary"* ]]
}

@test "rex-restart verify: a --force pane without a resume record is logged for manual resume, not checked" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}'
  run_worker --force
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rex-restart: manual resume: cd -- /work/dotfiles && claude --name dotfiles --remote-control"* ]]
  [[ "${output}" != *"missing:"* ]]
}

@test "rex-restart verify: every printed line is in the log, mode 600" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  run_worker
  [ "${status}" -eq 5 ]
  local _line
  while IFS= read -r _line; do
    command grep -qxF -- "${_line}" "${BATS_TEST_TMPDIR}/w.log"
  done <<< "${output}"
  [ "$(stat -c %a "${BATS_TEST_TMPDIR}/w.log")" = 600 ]
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log" | cut -c1-23)" = "rex-restart: result: ve" ]
}

@test "rex-restart verify: the log is appended to, not replaced" {
  printf 'earlier run\n' > "${BATS_TEST_TMPDIR}/w.log"
  chmod 644 "${BATS_TEST_TMPDIR}/w.log"
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(head -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "earlier run" ]
  [ "$(stat -c %a "${BATS_TEST_TMPDIR}/w.log")" = 600 ]
}

@test "rex-restart verify: ntfy gets the result line and exit code on --data-raw, credentials on stdin" {
  ntfy_cfg bruce
  run_worker
  [ "${status}" -eq 0 ]
  local _want
  [ "${RESULT_LINE}" = "rex-restart: result: rex.service restarted and verified (exit 0)" ]
  _want="$(printf '%s\n' -fsS --max-time 30 -K - --data-raw "rex-restart: result: rex.service restarted and verified (exit 0)" https://ntfy.test/rr)"
  [ "$(cat "${MOCK_CURL_ARGV}")" = "${_want}" ]
  [ "$(cat "${MOCK_CURL_STDIN}")" = "user = \"bruce:${RR_PW}\"" ]
  run ! command grep -qF -- "${RR_PW}" "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: ntfy carries a failure exit code" {
  ntfy_cfg
  export MOCK_RR_RESTART_EXIT=1
  run_worker
  [ "${status}" -eq 5 ]
  command grep -qF -- "(exit 5)" "${MOCK_CURL_ARGV}"
  command grep -qF -- "restart rex.service exited 1" "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: a credential holding a newline sends nothing" {
  printf '%s\n' "NTFY_URL=https://ntfy.test" "NTFY_TOPIC=rr" "NTFY_USER=bruce" "NTFY_PASSWORD=\$'p\\noutput = /tmp/x'" > "${_REX_RESTART_LOCAL_CFG}"
  run_worker
  [ "${status}" -eq 0 ]
  [ ! -e "${MOCK_CURL_ARGV}" ]
}

@test "rex-restart verify: a credential with a quote or backslash is escaped on stdin" {
  ntfy_cfg 'bru"ce' 'pa\ss'
  run_worker
  [ "${status}" -eq 0 ]
  [ "$(cat "${MOCK_CURL_STDIN}")" = 'user = "bru\"ce:pa\\ss"' ]
}

@test "rex-restart verify: no NTFY_URL sends nothing" {
  NTFY_OMIT=NTFY_URL ntfy_cfg
  run_worker
  [ "${status}" -eq 0 ]
  [ ! -e "${MOCK_CURL_ARGV}" ]
}

@test "rex-restart verify: no credentials sends nothing" {
  NTFY_OMIT=NTFY_PASSWORD ntfy_cfg
  run_worker
  [ ! -e "${MOCK_CURL_ARGV}" ]
}

@test "rex-restart verify: ntfy settings never reach the worker's own environment" {
  ntfy_cfg
  export NTFY_URL=https://leak.test
  run_worker
  [ "${status}" -eq 0 ]
  command grep -qxF -- https://ntfy.test/rr "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: a failing curl keeps the worker's exit code" {
  ntfy_cfg
  export MOCK_CURL_EXIT=22
  run_worker
  [ "${status}" -eq 0 ]
}

@test "rex-restart verify: a failing curl keeps a failing worker's exit code" {
  ntfy_cfg
  export MOCK_CURL_EXIT=22
  export MOCK_RR_RESTART_EXIT=1
  run_worker
  [ "${status}" -eq 5 ]
}

@test "rex-restart verify: a refusal is posted to ntfy too" {
  ntfy_cfg
  set_show inactive 0
  run_worker
  [ "${status}" -eq 4 ]
  command grep -qF -- "(exit 4)" "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: the busy set is logged once per change, not per poll" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED_ABC}"
  add_pane u2 200 201 claude '{"records":[]}' "${TRUSTED_ABC}"
  local _n
  for _n in 1 2; do status_seq u1 "${_n}" '{"records":[{"state":"working","owner":101}]}'; done
  status_seq u1 3 '{"records":[{"state":"done","owner":101}]}'
  for _n in 1 2 3; do status_seq u2 "${_n}" '{"records":[{"state":"working","owner":201}]}'; done
  status_seq u2 4 '{"records":[{"state":"done","owner":201}]}'
  WTIMEOUT=20 run_worker
  [ "${status}" -eq 0 ]
  _n="$(printf '%s\n' "${output}" | command grep -c 'waiting on')"
  [ "${_n}" -eq 2 ]
  [[ "${lines[0]}" =~ ^rex-restart:\ [0-9]+s:\ waiting\ on\ dotfiles\ /\ block:u1,\ dotfiles\ /\ block:u2$ ]]
  [[ "${output}" == *$'waiting on dotfiles / block:u2\n'* ]]
}

# --- review fixes: quoting, the result line, stops, matching, retries ---------------------

UUID_BAD='abc-123;touch x'

@test "rex-restart verify: the resume command quotes a cwd and the manual line quotes a label" {
  PANE_CWD='/tmp/a b;touch x' PANE_LABEL='$(id)' add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  run_worker
  [ "${status}" -eq 5 ]
  local _want='rex-restart: cd -- /tmp/a\ b\;touch\ x && claude --resume 0a1b2c3d-0000-4000-8000-000000000001'
  [[ "${output}" == *"${_want}"* ]]
  bash -n <<< "${_want#rex-restart: }"
  PANE_CWD='/tmp/a b;touch x' PANE_LABEL='$(id)' add_pane u2 200 201 claude '{"records":[{"state":"done","owner":201}]}'
  rm -f "${MOCK_CALLS_FILE}" "${MOCK_REX_DIR}"/.count/* "${BATS_TEST_TMPDIR}/blocklist"
  : > "${MOCK_CALLS_FILE}"
  PANE_CWD='/tmp/a b;touch x' PANE_LABEL='$(id)' add_pane u2 200 201 claude '{"records":[{"state":"done","owner":201}]}'
  run_worker --force
  [ "${status}" -eq 0 ]
  _want='rex-restart: manual resume: cd -- /tmp/a\ b\;touch\ x && claude --name \$\(id\) --remote-control'
  [[ "${output}" == *"${_want}"* ]]
  bash -n <<< "${_want#rex-restart: manual resume: }"
}

@test "rex-restart verify: control bytes in a cwd or label are replaced in the printed commands" {
  PANE_CWD='/tmp/x\ty' PANE_LABEL=$'la\033[31mbel' add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}'
  run_worker --force
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'rex-restart: manual resume: cd -- /tmp/x\?y && claude --name la\?\[31mbel --remote-control'* ]]
  [[ "${output}" != *$'\t'* && "${output}" != *$'\033'* ]]
}

@test "rex-restart verify: an invalid resume uuid prints the not-valid line and no command" {
  add_pane u1 100 101 claude "${DONE1}" "{\"records\":[{\"trusted\":true,\"command\":[\"claude\",\"--resume\",\"${UUID_BAD}\"]}]}"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"rex-restart: missing: dotfiles / block:u1: resume uuid not valid"* ]]
  [[ "${output}" != *"claude --resume"* ]]
}

@test "rex-restart verify: an unknown cwd leaves the cd out of both commands" {
  PANE_CWD="" add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *$'\nrex-restart: claude --resume 0a1b2c3d-0000-4000-8000-000000000001'* ]]
  [[ "${output}" != *"cd --"* ]]
}

@test "rex-restart verify: the result line is the last line of stdout and of the log" {
  run_worker_raw
  [ "${status}" -eq 0 ]
  [ "${lines[-1]}" = "rex-restart: result: rex.service restarted and verified (exit 0)" ]
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "${lines[-1]}" ]
}

@test "rex-restart verify: with an unopenable log the result line is still on stdout" {
  : > "${BATS_TEST_TMPDIR}/afile"
  run_worker_raw --log "${BATS_TEST_TMPDIR}/afile/w.log"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"cannot write the log"* ]]
  [ "${lines[-1]}" = "rex-restart: result: rex.service restarted and verified (exit 0)" ]
}

@test "rex-restart verify: a stop after the restart exits 5 with the restarted result and posts once" {
  ntfy_cfg
  set_show_after failed
  sleep_probe
  PATH="${SLEEP_PATH}" env --default-signal=INT "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 40 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$! _rc=0
  wait_verify_sleep
  kill -TERM "${_pid}"
  wait "${_pid}" || _rc=$?
  [ "${_rc}" -eq 5 ]
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "rex-restart: result: cancelled during verify; rex.service was restarted (exit 5)" ]
  [ "$(restart_calls)" -eq 1 ]
  [ "$(wc -l < "${MOCK_CURL_ARGV}.count")" -eq 1 ]
}

@test "rex-restart verify: a stop signalled to the whole process group still lands the cancel and result lines" {
  add_pane u1 100 101 claude '{"records":[{"state":"working","owner":101}]}' "${TRUSTED_ABC}"
  setsid "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$! _rc=0
  wait_until command grep -qs -- 'waiting on' "${BATS_TEST_TMPDIR}/w.log"
  kill -TERM -- "-$(ps -o pgid= -p "${_pid}" | tr -d ' ')"
  wait "${_pid}" || _rc=$?
  [ "${_rc}" -eq 130 ]
  [ "$(tail -n 2 "${BATS_TEST_TMPDIR}/w.log" | head -n 1)" = "rex-restart: cancelled; restarted nothing" ]
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "rex-restart: result: cancelled; restarted nothing (exit 130)" ]
  [ "$(restart_calls)" -eq 0 ]
}

@test "rex-restart verify: the ntfy body is redacted of the password and token shapes" {
  ntfy_cfg bruce
  PANE_LABEL="pane-${RR_PW}-ghp_abcdefghijklmnopqrstuvwxyz0123" add_pane u1 100 101 claude '{"records":[{"state":"working","owner":101}]}' "${TRUSTED_ABC}"
  WTIMEOUT=1 run_worker
  [ "${status}" -eq 3 ]
  command grep -qF -- 'still busy' "${MOCK_CURL_ARGV}"
  run ! command grep -qF -- "${RR_PW}" "${MOCK_CURL_ARGV}"
  run ! command grep -qF -- ghp_abcdefghij "${MOCK_CURL_ARGV}"
  command grep -qF -- '[REDACTED]' "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: --resume must follow a claude argv0, directly before the uuid" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  printf 'claude\0--name\0%s\0' "0a1b2c3d-0000-4000-8000-000000000001" > "${_REX_PROC_ROOT}/101/cmdline"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"rex-restart: missing: dotfiles / block:u1: claude --resume"* ]]
  printf 'node\0--resume\0%s\0' "0a1b2c3d-0000-4000-8000-000000000001" > "${_REX_PROC_ROOT}/101/cmdline"
  rm -f "${MOCK_CALLS_FILE}"
  : > "${MOCK_CALLS_FILE}"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"rex-restart: missing: dotfiles / block:u1: claude --resume"* ]]
  printf '/usr/bin/claude\0--resume\0%s\0' "0a1b2c3d-0000-4000-8000-000000000001" > "${_REX_PROC_ROOT}/101/cmdline"
  : > "${MOCK_CALLS_FILE}"
  run_worker
  [ "${status}" -eq 0 ]
}

@test "rex-restart verify: a claude that appears on the second pass passes" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  cat > "${BATS_TEST_TMPDIR}/rexlate" << 'WRAP'
#!/usr/bin/env bash
if [[ " $* " == *" ls "* && -s "${MOCK_REX_LOG}.after" ]]; then
  printf 'claude\0--resume\0%s\0' 0a1b2c3d-0000-4000-8000-000000000001 > "${_REX_PROC_ROOT}/101/cmdline"
fi
exec "${REAL_REX}" "$@"
WRAP
  chmod +x "${BATS_TEST_TMPDIR}/rexlate"
  export REAL_REX="${_REX_BIN}" _REX_BIN="${BATS_TEST_TMPDIR}/rexlate"
  # a generous window: the second pass must happen even on a loaded box
  WTIMEOUT=4 run_worker --verify 10
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"rex-restart: ok: dotfiles / block:u1: claude --resume"* ]]
}

@test "rex-restart verify: the busy set going empty is logged" {
  add_pane u1 100 101 claude '{"records":[]}' "${TRUSTED_ABC}"
  status_seq u1 1 '{"records":[{"state":"working","owner":101}]}'
  status_seq u1 2 '{"records":[{"state":"done","owner":101}]}'
  WTIMEOUT=10 run_worker
  [ "${status}" -eq 0 ]
  local _re=$'waiting on dotfiles / block:u1\nrex-restart: [0-9]+s: nothing busy'
  [[ "${output}" =~ ${_re} ]]
  [ "$(printf '%s\n' "${output}" | command grep -c 'nothing busy')" -eq 1 ]
}

@test "rex-restart verify: a credential with a line break is logged as not delivered" {
  printf '%s\n' "NTFY_URL=https://ntfy.test" "NTFY_TOPIC=rr" "NTFY_USER=bruce" "NTFY_PASSWORD=\$'p\\nq'" > "${_REX_RESTART_LOCAL_CFG}"
  run_worker
  [ "${status}" -eq 0 ]
  command grep -qxF -- 'rex-restart: ntfy not delivered: credential contains a line break' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: missing credentials are logged as not delivered" {
  NTFY_OMIT=NTFY_PASSWORD ntfy_cfg
  run_worker
  [ "${status}" -eq 0 ]
  command grep -qxF -- 'rex-restart: ntfy not delivered: credentials missing' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: a failed redaction is logged and a withheld notice is sent" {
  ntfy_cfg
  mkdir -p "${BATS_TEST_TMPDIR}/failbin"
  printf '#!/bin/sh\nexit 1\n' > "${BATS_TEST_TMPDIR}/failbin/sed"
  chmod +x "${BATS_TEST_TMPDIR}/failbin/sed"
  PATH="${BATS_TEST_TMPDIR}/failbin:${PATH}" run_worker
  [ "${status}" -eq 0 ]
  command grep -qxF -- 'rex-restart: ntfy not delivered: redaction failed; sent a withheld notice' "${BATS_TEST_TMPDIR}/w.log"
  command grep -qF -- 'withheld' "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: a failing curl is logged with its exit code" {
  ntfy_cfg
  export MOCK_CURL_EXIT=22
  run_worker
  [ "${status}" -eq 0 ]
  command grep -qxF -- 'rex-restart: ntfy not delivered: curl failed (exit 22)' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: topic and credentials without NTFY_URL are logged as not delivered" {
  NTFY_OMIT=NTFY_URL ntfy_cfg
  run_worker
  [ "${status}" -eq 0 ]
  [ ! -e "${MOCK_CURL_ARGV}" ]
  [ "$(command grep -c 'ntfy not delivered' "${BATS_TEST_TMPDIR}/w.log")" -eq 1 ]
  command grep -qxF -- 'rex-restart: ntfy not delivered: NTFY_URL not set' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: a failing worker keeps its exit code when NTFY_URL is not set" {
  NTFY_OMIT=NTFY_URL ntfy_cfg
  export MOCK_RR_RESTART_EXIT=1
  run_worker
  [ "${status}" -eq 5 ]
  command grep -qxF -- 'rex-restart: ntfy not delivered: NTFY_URL not set' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: no NTFY_* setting at all logs no note and sends nothing" {
  printf '# nothing configured\n' > "${_REX_RESTART_LOCAL_CFG}"
  run_worker
  [ "${status}" -eq 0 ]
  [ ! -e "${MOCK_CURL_ARGV}" ]
  run ! command grep -qF -- 'ntfy not delivered' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: any one of topic, user or password without NTFY_URL is logged" {
  local _name
  for _name in NTFY_TOPIC NTFY_USER NTFY_PASSWORD; do
    : > "${BATS_TEST_TMPDIR}/w.log"
    printf '%s=x\n' "${_name}" > "${_REX_RESTART_LOCAL_CFG}"
    run_worker
    [ "${status}" -eq 0 ]
    [ ! -e "${MOCK_CURL_ARGV}" ]
    command grep -qxF -- 'rex-restart: ntfy not delivered: NTFY_URL not set' "${BATS_TEST_TMPDIR}/w.log"
  done
}

@test "rex-restart verify: an unreadable ControlGroup while active is missing and exits 5" {
  printf 'ActiveState=active\nResult=success\nNRestarts=0\nMainPID=5252\n' > "${BATS_TEST_TMPDIR}/show.after"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"rex-restart: missing: rex.service control group cannot be read"* ]]
}

@test "rex-restart verify: a binary link it cannot read is missing, never a confirmed build" {
  add_pane u1 100 101 claude '{"records":[{"state":"done","owner":101}]}' "${TRUSTED}"
  rm -f "${_REX_PROC_ROOT}/5252/exe"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *"rex-restart: missing: rex.service: cannot read which binary it runs"* ]]
  [[ "${output}" != *"runs the installed build"* ]]
}

# --- second review round: stops report like failures, drain and anchor pins ---------------

U1=0a1b2c3d-0000-4000-8000-000000000001

# wait_verify_sleep: until the worker, started with SLEEP_PATH and idle panes, sleeps between two
# verify passes, so one pass is complete. Its first sleep is between the two idle polls before
# the restart, its second is verify's.
wait_verify_sleep() {
  wait_until line_count_ge "${BATS_TEST_TMPDIR}/sleep-called" 2
  command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"
}

# wait_restart_call: until the systemctl stub has logged the restart call.
wait_restart_call() { wait_until command grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}"; }

@test "rex-restart verify: a stop during verify reports the missing pane and its resume command" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  sleep_probe
  PATH="${SLEEP_PATH}" env --default-signal=INT "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 40 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$! _rc=0
  wait_verify_sleep
  kill -TERM "${_pid}"
  wait "${_pid}" || _rc=$?
  [ "${_rc}" -eq 5 ]
  command grep -qxF -- "rex-restart: missing: dotfiles / block:u1: claude --resume ${U1}" "${BATS_TEST_TMPDIR}/w.log"
  command grep -qxF -- "rex-restart: cd -- /work/dotfiles && claude --resume ${U1}" "${BATS_TEST_TMPDIR}/w.log"
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "rex-restart: result: cancelled during verify; rex.service was restarted (exit 5)" ]
}

@test "rex-restart verify: a stop during the restart call exits 5, reports every pane missing and posts once" {
  ntfy_cfg
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  export MOCK_RR_RESTART_SLEEP=30 # the group stop ends it
  setsid "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 20 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$! _rc=0
  wait_restart_call
  kill -TERM -- "-$(ps -o pgid= -p "${_pid}" | tr -d ' ')"
  wait "${_pid}" || _rc=$?
  [ "${_rc}" -eq 5 ]
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "rex-restart: result: cancelled during the restart call; rex.service may have restarted (exit 5)" ]
  command grep -qxF -- "rex-restart: cd -- /work/dotfiles && claude --resume ${U1}" "${BATS_TEST_TMPDIR}/w.log"
  command grep -qF -- "restart rex.service was interrupted" "${BATS_TEST_TMPDIR}/w.log"
  [ "$(restart_calls)" -eq 1 ]
  [ "$(wc -l < "${MOCK_CURL_ARGV}.count")" -eq 1 ]
}

@test "rex-restart verify: SIGINT and SIGTERM end the pending verify sleep at once" {
  sleep_probe
  export _REX_RESTART_SLEEP=4
  set_show_after failed
  local _sig
  for _sig in TERM INT; do
    : > "${MOCK_CALLS_FILE}"
    rm -f "${BATS_TEST_TMPDIR}/sleep-called"
    PATH="${SLEEP_PATH}" env --default-signal=INT "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 40 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
    local _pid=$! _rc=0 _t0 _t1
    wait_verify_sleep
    _t0="${EPOCHREALTIME}"
    kill "-${_sig}" "${_pid}"
    wait "${_pid}" || _rc=$?
    _t1="${EPOCHREALTIME}"
    [ "${_rc}" -eq 5 ]
    awk -v a="${_t0}" -v b="${_t1}" 'BEGIN { exit !(b - a < 3) }'
  done
}

@test "rex-restart verify: the worker waits for a slow tee, so the log ends with the result line" {
  mkdir -p "${BATS_TEST_TMPDIR}/slowbin"
  printf '#!/bin/sh\nsleep 1\nexec /usr/bin/tee "$@"\n' > "${BATS_TEST_TMPDIR}/slowbin/tee"
  chmod +x "${BATS_TEST_TMPDIR}/slowbin/tee"
  [ -x /usr/bin/tee ]
  PATH="${BATS_TEST_TMPDIR}/slowbin:${PATH}" "${SCRIPT}" --worker --run t --poll 1 --timeout 4 --verify 1 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&-
  [ "$(tail -n 1 "${BATS_TEST_TMPDIR}/w.log")" = "rex-restart: result: rex.service restarted and verified (exit 0)" ]
}

@test "rex-restart verify: a uuid with a suffix or a prefix is not valid and nothing runs" {
  local _bad _scratch="${BATS_TEST_TMPDIR}/scratch"
  mkdir -p "${_scratch}"
  for _bad in "${U1};touch\${IFS}pwned" "x${U1}" "${U1}"$'\n'"x"; do
    : > "${MOCK_CALLS_FILE}"
    rm -f "${BATS_TEST_TMPDIR}/blocklist"
    add_pane u1 100 101 claude "${DONE1}" "$(jq -nc --arg u "${_bad}" '{records:[{trusted:true,command:["claude","--resume",$u]}]}')"
    run_worker
    [ "${status}" -eq 5 ]
    [[ "${output}" == *"rex-restart: missing: dotfiles / block:u1: resume uuid not valid"* ]]
    [[ "${output}" != *"claude --resume"* ]]
    (cd "${_scratch}" && bash -c "${output}" > /dev/null 2>&1) || true
    [ ! -e "${_scratch}/pwned" ]
  done
}

@test "rex-restart verify: a redactor that fails after partial output sends only the withheld notice" {
  ntfy_cfg
  mkdir -p "${BATS_TEST_TMPDIR}/failbin"
  printf '#!/bin/sh\nprintf PARTIALTEXT\nexit 1\n' > "${BATS_TEST_TMPDIR}/failbin/sed"
  chmod +x "${BATS_TEST_TMPDIR}/failbin/sed"
  PATH="${BATS_TEST_TMPDIR}/failbin:${PATH}" run_worker
  [ "${status}" -eq 0 ]
  command grep -qF -- 'withheld' "${MOCK_CURL_ARGV}"
  run ! command grep -qF -- PARTIALTEXT "${MOCK_CURL_ARGV}"
}

@test "rex-restart verify: control bytes in a label are replaced on the ok and missing lines" {
  PANE_LABEL=$'la\033[31mbel' add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  run_worker
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'rex-restart: ok: la?[31mbel / block:u1: claude --resume '* ]]
  [[ "${output}" != *$'\033'* ]]
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  : > "${MOCK_CALLS_FILE}"
  run_worker
  [ "${status}" -eq 5 ]
  [[ "${output}" == *'rex-restart: missing: la?[31mbel / block:u1: claude --resume '* ]]
  [[ "${output}" != *$'\033'* ]]
}

# --- third round: a stop mid-pass reports the last completed pass --------------------------

# stop_in_pass2 <slow show call>: run the worker with the n-th post-restart `show` slow, then
# signal its whole process group while that call (the second verify pass) runs. Sets _rc.
stop_in_pass2() {
  export MOCK_RR_SHOW_SLOW="$1:30" # the group stop ends it
  setsid "${SCRIPT}" --worker --run t --poll 1 --timeout 30 --verify 40 --log "${BATS_TEST_TMPDIR}/w.log" < /dev/null > "${BATS_TEST_TMPDIR}/w.out" 2>&1 3>&- &
  local _pid=$!
  _rc=0
  wait_until number_ge "${MOCK_CALLS_FILE}.showcount" "$1"
  kill -TERM -- "-$(ps -o pgid= -p "${_pid}" | tr -d ' ')"
  wait "${_pid}" || _rc=$?
}

@test "rex-restart verify: a stop in the second pass keeps the first pass's recovery line" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  set_show_after failed
  local _rc
  stop_in_pass2 2
  [ "${_rc}" -eq 5 ]
  command grep -qxF -- 'rex-restart: systemctl --user reset-failed rex.service rex.socket && systemctl --user start rex.socket' "${BATS_TEST_TMPDIR}/w.log"
  command grep -qF -- 'rex-restart: missing: rex.service is failed' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: a stop in the second pass keeps the first pass's missing session" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  printf '{"sessions": []}\n' > "${BATS_TEST_TMPDIR}/ls.after"
  cat > "${BATS_TEST_TMPDIR}/rexwrap" << 'WRAP'
#!/usr/bin/env bash
if grep -q -- ' restart rex.service' "${MOCK_CALLS_FILE}" 2> /dev/null && [[ " $* " == *" ls "* ]]; then
  cat "${BATS_TEST_TMPDIR}/ls.after"
  exit 0
fi
exec "${REAL_REX}" "$@"
WRAP
  chmod +x "${BATS_TEST_TMPDIR}/rexwrap"
  export REAL_REX="${_REX_BIN}" _REX_BIN="${BATS_TEST_TMPDIR}/rexwrap"
  local _rc
  stop_in_pass2 3
  [ "${_rc}" -eq 5 ]
  command grep -qxF -- 'rex-restart: missing: session session:s1 (dotfiles)' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: a stop in the second pass keeps the first pass's stale-binary line" {
  ln -sfn '/usr/bin/rex (deleted)' "${_REX_PROC_ROOT}/5252/exe"
  local _rc
  stop_in_pass2 3
  [ "${_rc}" -eq 5 ]
  command grep -qxF -- 'rex-restart: missing: rex.service still runs the replaced binary' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: a stop after a completed pass does not call a running pane missing" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  ln -sfn '/usr/bin/rex (deleted)' "${_REX_PROC_ROOT}/5252/exe"
  local _rc
  stop_in_pass2 3
  [ "${_rc}" -eq 5 ]
  command grep -qxF -- "rex-restart: ok: dotfiles / block:u1: claude --resume ${U1} is running" "${BATS_TEST_TMPDIR}/w.log"
  run ! command grep -qF -- 'rex-restart: missing: dotfiles / block:u1' "${BATS_TEST_TMPDIR}/w.log"
}

@test "rex-restart verify: after a clean pass verify makes no further pass" {
  add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  run_worker --verify 3
  [ "${status}" -eq 0 ]
  [ "$(wc -l < "${MOCK_REX_LOG}.after")" -eq 1 ]
}

@test "rex-restart verify: a label with a space is printed as is on the ok line" {
  PANE_LABEL='my repo' add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  run_worker
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'rex-restart: ok: session session:s1 (my repo)'* ]]
  [[ "${output}" == *'rex-restart: ok: my repo / block:u1: claude --resume '* ]]
}

@test "rex-restart verify: a secret-shaped label with a space is redacted in the ntfy body" {
  ntfy_cfg
  PANE_LABEL='Bearer abcdef0123456789xyz' add_pane u1 100 101 claude "${DONE1}" "${TRUSTED_ABC}"
  rm -f "${_REX_PROC_ROOT}/101/cmdline"
  run_worker
  [ "${status}" -eq 5 ]
  command grep -qF -- 'verify failed' "${MOCK_CURL_ARGV}"
  command grep -qF -- '[REDACTED]' "${MOCK_CURL_ARGV}"
  run ! command grep -qF -- abcdef0123456789xyz "${MOCK_CURL_ARGV}"
}
