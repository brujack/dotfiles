#!/usr/bin/env bash
# Rex safe-restart support: the stale-server check shared by setup_env.sh (install step,
# -t doctor) and the rex-restart tool, which sources this file without lib/helpers.sh.
#
# _rr_seam is _bats_seam's body: a seam variable is honoured only under bats, so an
# exported variable never steers the check outside the test suite.

# _rr_seam <override> <default>: prints <override> under bats when non-empty, else <default>.
_rr_seam() {
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${1:-} ]]; then
    printf '%s' "$1"
  else
    printf '%s' "$2"
  fi
}

# _rr_bin <override> <default>: the path of a program or root rex-restart itself resolves.
# Outside bats it is <default>. Under bats it is <override> when set, else a path that
# cannot exist, so a test that forgot a seam fails closed instead of reaching the real tool.
_rr_bin() {
  if [[ -z ${BATS_TEST_TMPDIR:-} ]]; then
    printf '%s' "$2"
  elif [[ -n ${1:-} ]]; then
    printf '%s' "$1"
  else
    printf '/nonexistent/rr-unset-seam/%s' "$2"
  fi
}

# Rc 0 when the user rex.service is active and its main process runs a binary dpkg
# has since replaced (its /proc/<pid>/exe link reads "... (deleted)"); 1 otherwise,
# including when there is no server, no user manager or an unreadable link. Never
# restarts anything. Seams (honoured only under bats): _REX_SYSTEMCTL_BIN, _REX_PROC_ROOT.
# Read by _install_ubuntu_rex, the -t doctor Rex check and bin/rex-restart.
_rex_server_stale() {
  local _sc _proc _show _line _state="" _pid="" _exe
  _sc="$(_rr_seam "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  _proc="$(_rr_seam "${_REX_PROC_ROOT:-}" /proc)"
  _show="$("${_sc}" --user show rex.service -p ActiveState -p MainPID 2> /dev/null)" || return 1
  while IFS= read -r _line; do
    case ${_line} in
      ActiveState=*) _state="${_line#ActiveState=}" ;;
      MainPID=*) _pid="${_line#MainPID=}" ;;
    esac
  done <<< "${_show}"
  [[ ${_state} == active ]] || return 1
  [[ ${_pid} =~ ^[0-9]+$ ]] && ((_pid > 0)) || return 1
  _exe="$(readlink "${_proc}/${_pid}/exe" 2> /dev/null)" || return 1
  [[ ${_exe} == *" (deleted)" ]]
}

# The warning text for a stale Rex server, shared by the install step and -t doctor.
_rex_server_stale_warning() {
  printf '%s\n' "rex: the running Rex server is an old build (dpkg replaced its binary and a user service keeps running the old one until restarted); run rex-restart from a terminal: it waits until every Claude pane is idle, then restarts rex.service, which keeps Rex's sessions and resumes Claude. dotfiles never restarts it for you"
}

# rex-restart front end ---------------------------------------------------------------
# Order (spec Design 1): usage (2), terminal (R22), pending unit (R23), stale check (R2),
# listing (R3). Seams (honoured only under bats): _REX_BIN, _REX_SYSTEMCTL_BIN,
# _REX_PROC_ROOT, _REX_RESTART_TTY (1 = treat stdin and stdout as a terminal).

# Filled by _rr_inventory_read: parallel arrays, one entry per Rex session.
RR_SESSION_IDS=() RR_SESSION_LABELS=() RR_SESSION_BLOCKS=()

_rr_usage() {
  printf 'usage: rex-restart [--poll <s>] [--timeout <s>] [--verify <s>] [--log <path>] [--force] [--dry-run]\n' >&2
}

# _rr_parse_args "$@": rc 2 on any unknown argument or a flag missing its value. Only
# validates; the classification and worker tasks add the settings they consume.
_rr_parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --poll | --timeout | --verify | --log)
        [[ $# -ge 2 ]] || return 2
        shift 2
        ;;
      --force | --dry-run) shift ;;
      *) return 2 ;;
    esac
  done
}

# _rr_have_terminal: rc 0 when stdin and stdout are both terminals. Under bats
# _REX_RESTART_TTY replaces the real test: 1 = both, in = stdin only, out = stdout only,
# anything else = neither.
_rr_have_terminal() {
  local _tty _in=1 _out=1
  _tty="$(_rr_seam "${_REX_RESTART_TTY:-}" "")"
  if [[ -n ${_tty} ]]; then
    case ${_tty} in
      1) _in=0 _out=0 ;;
      in) _in=0 ;;
      out) _out=0 ;;
    esac
  else
    [[ -t 0 ]] && _in=0
    [[ -t 1 ]] && _out=0
  fi
  [[ ${_in} -eq 0 && ${_out} -eq 0 ]]
}

# _rr_pending_unit: prints the first active rex-restart-* unit; rc 0 when one exists.
_rr_pending_unit() {
  local _sc _out _unit
  _sc="$(_rr_bin "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  _out="$("${_sc}" --user list-units 'rex-restart-*' --state=active --no-legend --plain 2> /dev/null)" || return 1
  _unit="${_out%%[[:space:]]*}"
  [[ -n ${_unit} ]] || return 1
  printf '%s\n' "${_unit}"
}

# _rr_service_active: rc 0 when rex.service reports ActiveState=active.
_rr_service_active() {
  local _sc _show
  _sc="$(_rr_bin "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  _show="$("${_sc}" --user show rex.service -p ActiveState 2> /dev/null)" || return 1
  [[ ${_show} == *$'\n'* ]] && return 1
  [[ ${_show} == "ActiveState=active" ]]
}

# _rr_inventory_read: list Rex sessions and each session's blocks into the RR_SESSION_*
# arrays. rc 1 on any rex failure or a listing of the wrong shape (the repo-session check).
_rr_inventory_read() {
  local _rex _listing _id _label _blocks _i
  _rex="$(_rr_bin "${_REX_BIN:-}" rex)"
  RR_SESSION_IDS=() RR_SESSION_LABELS=() RR_SESSION_BLOCKS=()
  _listing="$("${_rex}" --autostart=false ls --json)" || return 1
  jq -e 'type=="object" and has("sessions") and ((.sessions|type)=="array" or .sessions==null) and all(.sessions[]?; type=="object")' <<< "${_listing}" > /dev/null 2>&1 || return 1
  # A session without a string id cannot be listed; the read below would also collapse
  # an empty leading tab field, so refuse it here.
  jq -e 'all(.sessions[]?; ((.session_id // .id) | type=="string" and length>0))' <<< "${_listing}" > /dev/null 2>&1 || return 1
  while IFS=$'\t' read -r _id _label; do
    RR_SESSION_IDS+=("${_id}")
    RR_SESSION_LABELS+=("${_label}")
  done < <(jq -r '(.sessions // [])[] | [(.session_id // .id // ""), (.label // "")] | @tsv' <<< "${_listing}")
  for _i in "${!RR_SESSION_IDS[@]}"; do
    _blocks="$("${_rex}" --autostart=false block ls -s "${RR_SESSION_IDS[_i]}" --json)" || return 1
    RR_SESSION_BLOCKS+=("${_blocks}")
  done
}

# rex_restart_main "$@": the front end; the exit status is the spec's Design 7 table.
rex_restart_main() {
  local _rc _unit
  _rr_parse_args "$@"
  _rc=$?
  if [[ ${_rc} -ne 0 ]]; then
    _rr_usage
    return 2
  fi
  if ! _rr_have_terminal; then
    printf 'rex-restart: needs a terminal to confirm; restarted nothing\n' >&2
    return 4
  fi
  if _unit="$(_rr_pending_unit)"; then
    printf 'rex-restart: run %s is already pending; cancel it with systemctl --user stop %s\n' "${_unit}" "${_unit}" >&2
    return 4
  fi
  if ! _rex_server_stale; then
    if _rr_service_active; then
      printf 'rex-restart: rex.service already runs the installed build; nothing to do\n'
      return 0
    fi
    printf 'rex-restart: rex.service is not running; nothing to restart\n' >&2
    return 4
  fi
  if ! _rr_inventory_read; then
    printf 'rex-restart: cannot list Rex sessions; restarted nothing\n' >&2
    return 4
  fi
  # Classification, the prompt and the detach follow here (later tasks).
  return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
