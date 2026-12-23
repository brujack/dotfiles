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

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
