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
# has since replaced (its /proc/<pid>/exe link reads "... (deleted)"); 1 when it runs the
# installed one; 2 when that cannot be told: no server, no user manager or an unreadable
# link. Never restarts anything. Seams (honoured only under bats): _REX_SYSTEMCTL_BIN, _REX_PROC_ROOT.
# Read by _install_ubuntu_rex, the -t doctor Rex check and bin/rex-restart.
_rex_server_stale() {
  local _sc _proc _show _line _state="" _pid="" _exe
  _sc="$(_rr_seam "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  _proc="$(_rr_seam "${_REX_PROC_ROOT:-}" /proc)"
  _show="$("${_sc}" --user show rex.service -p ActiveState -p MainPID 2> /dev/null)" || return 2
  while IFS= read -r _line; do
    case ${_line} in
      ActiveState=*) _state="${_line#ActiveState=}" ;;
      MainPID=*) _pid="${_line#MainPID=}" ;;
    esac
  done <<< "${_show}"
  [[ ${_state} == active ]] || return 2
  [[ ${_pid} =~ ^[0-9]+$ ]] && ((_pid > 0)) || return 2
  _exe="$(readlink "${_proc}/${_pid}/exe" 2> /dev/null)" || return 2
  [[ ${_exe} == *" (deleted)" ]]
}

# _rr_unit_changed: rc 0 when a running rex.service runs under an older unit file than the one on disk:
# systemd has not read the file again yet, or the file changed after the service started.
# NeedDaemonReload alone is not enough: any daemon-reload clears it and restarts nothing.
# ctime, not mtime: a package puts its file in place with the time it was built.
_rr_unit_changed() {
  local _sc _show _line _start="" _paths="" _f _ctime
  _rr_service_active || return 1
  _sc="$(_rr_seam "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  [[ "$("${_sc}" --user show rex.service -p NeedDaemonReload 2> /dev/null)" == "NeedDaemonReload=yes" ]] && return 0
  _show="$("${_sc}" --user show rex.service --timestamp=unix -p FragmentPath -p DropInPaths -p ActiveEnterTimestamp 2> /dev/null)" || return 1
  while IFS= read -r _line; do
    case ${_line} in
      FragmentPath=* | DropInPaths=*) _paths+=" ${_line#*=}" ;;
      ActiveEnterTimestamp=@*) _start="${_line#*=@}" ;;
    esac
  done <<< "${_show}"
  [[ ${_start} =~ ^[0-9]+$ ]] || return 1
  # shellcheck disable=SC2086 # deliberate word split: systemd lists the drop-ins separated by spaces
  for _f in ${_paths}; do
    _ctime="$(stat -L -c %Z "${_f}" 2> /dev/null)" || continue
    [[ ${_ctime} =~ ^[0-9]+$ ]] && ((_ctime > _start)) && return 0
  done
  return 1
}

# _rr_restart_due: rc 0 when a restart would change something: a newer binary or unit file.
_rr_restart_due() {
  _rex_server_stale && return 0
  _rr_unit_changed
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
RR_FORCE=0

_rr_usage() {
  printf 'usage: rex-restart [--poll <s>] [--timeout <s>] [--verify <s>] [--log <path>] [--force] [--dry-run]\n' >&2
}

# Settings filled by _rr_parse_args (flags) and _rr_settings (environment and defaults).
RR_POLL="" RR_TIMEOUT="" RR_VERIFY="" RR_LOG="" RR_DRYRUN=0 RR_WORKER=0 RR_RUN=""

# _rr_posint <value>: rc 0 when <value> is a positive decimal integer.
_rr_posint() {
  [[ ${1:-} =~ ^[1-9][0-9]*$ ]]
}

# _rr_parse_args "$@": rc 2 on any unknown argument, a flag missing its value or a
# non-positive-integer --poll/--timeout/--verify. --worker and --run are the detached
# run's own flags (see rex_restart_main).
_rr_parse_args() {
  RR_FORCE=0 RR_DRYRUN=0 RR_WORKER=0 RR_POLL="" RR_TIMEOUT="" RR_VERIFY="" RR_LOG="" RR_RUN=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --poll | --timeout | --verify)
        [[ $# -ge 2 ]] && _rr_posint "$2" || return 2
        case "$1" in
          --poll) RR_POLL="$2" ;;
          --timeout) RR_TIMEOUT="$2" ;;
          --verify) RR_VERIFY="$2" ;;
        esac
        shift 2
        ;;
      --log | --run)
        [[ $# -ge 2 ]] || return 2
        if [[ $1 == --log ]]; then RR_LOG="$2"; else RR_RUN="$2"; fi
        shift 2
        ;;
      --force)
        RR_FORCE=1
        shift
        ;;
      --dry-run)
        RR_DRYRUN=1
        shift
        ;;
      --worker)
        RR_WORKER=1
        shift
        ;;
      *) return 2 ;;
    esac
  done
}

# _rr_settings: resolve poll, timeout and verify (flag, else environment, else default)
# and the run id; rc 2 when an environment value is not a positive integer.
_rr_settings() {
  [[ -n ${RR_POLL} ]] || RR_POLL="${REX_RESTART_POLL:-5}"
  [[ -n ${RR_TIMEOUT} ]] || RR_TIMEOUT="${REX_RESTART_TIMEOUT:-43200}"
  [[ -n ${RR_VERIFY} ]] || RR_VERIFY="${REX_RESTART_VERIFY:-60}"
  _rr_posint "${RR_POLL}" && _rr_posint "${RR_TIMEOUT}" && _rr_posint "${RR_VERIFY}" || return 2
  RR_RUN="$(_rr_seam "${_REX_RESTART_NOW:-}" "$(date -u +%Y%m%dT%H%M%S)")"
  [[ -n ${RR_LOG} ]] || RR_LOG="${XDG_STATE_HOME:-${HOME}/.local/state}/rex-restart/${RR_RUN}.log"
  # The unit runs in its own working directory, so a relative path must be fixed here.
  [[ ${RR_LOG} == /* ]] || RR_LOG="${PWD}/${RR_LOG}"
}

# _rr_confirm: the R8 prompt; rc 0 only on y or yes (case-insensitive), else 130
# (including end of input).
_rr_confirm() {
  local _ans=""
  printf 'Restart rex.service when every Claude pane is idle? [y/N] '
  IFS= read -r _ans || _ans=""
  printf '\n'
  case ${_ans,,} in
    y | yes) return 0 ;;
  esac
  return 130
}

# _rr_detach: R9; start the worker as a transient user unit with every setting a flag.
# rc 0 started, 6 systemd-run failed. The worker path is bin/rex-restart's own, exported
# as REX_RESTART_SELF.
_rr_detach() {
  local _sd _unit="rex-restart-${RR_RUN}" _extra=()
  _sd="$(_rr_bin "${_REX_RESTART_SYSTEMD_RUN:-}" systemd-run)"
  [[ ${RR_FORCE} -eq 1 ]] && _extra+=(--force)
  [[ ${RR_DRYRUN} -eq 1 ]] && _extra+=(--dry-run)
  # shellcheck disable=SC2174 # mode 700 is wanted on the leaf log dir only; parents keep the umask
  if ! mkdir -p -m 700 "$(dirname "${RR_LOG}")" 2> /dev/null || ! "${_sd}" --user "--unit=${_unit}" --collect --quiet -E "PATH=${PATH}" -- \
    "${REX_RESTART_SELF:-rex-restart}" --worker --run "${RR_RUN}" --poll "${RR_POLL}" \
    --timeout "${RR_TIMEOUT}" --verify "${RR_VERIFY}" --log "${RR_LOG}" "${_extra[@]}"; then
    printf 'rex-restart: could not start the detached run; restarted nothing\n' >&2
    return 6
  fi
  printf 'rex-restart: started %s; result goes to ntfy and %s; cancel with systemctl --user stop %s\n' "${_unit}" "${RR_LOG}" "${_unit}"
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

# _rr_refuse_pending: rc 1 after printing the R23 message when a rex-restart unit is active.
_rr_refuse_pending() {
  local _unit
  if _unit="$(_rr_pending_unit)"; then
    printf 'rex-restart: run %s is already pending; cancel it with systemctl --user stop %s\n' "${_unit}" "${_unit}" >&2
    return 1
  fi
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
    jq -e 'type == "object" and has("blocks") and ((.blocks // []) | type == "array" and all(type == "object" and ((.flavor // "") | type == "string") and (.block_id | type == "string" and length > 0)))' <<< "${_blocks}" > /dev/null 2>&1 || return 1
    RR_SESSION_BLOCKS+=("${_blocks}")
  done
}

# Classification (spec Design 1 step 3, Design 3) -------------------------------------
# Filled by _rr_classify: parallel arrays, one entry per terminal block. RR_BLK_KIND is
# claude, shell or other; RR_BLK_STRAYS holds one "<kind> <pid> <comm>" line per stray
# (kind agent, tmux, stopped or job). RR_REFUSALS_HARD are refused with or without --force,
# RR_REFUSALS_FORCE only without it. RR_UNAFFECTED lists Claudes outside rex.service.
RR_BLK_LABEL=() RR_BLK_ID=() RR_BLK_KIND=() RR_BLK_FGNAME=() RR_BLK_FGPID=()
RR_BLK_STATE=() RR_BLK_RESUME=() RR_BLK_STRAYS=() RR_BLK_NOTE=() RR_BLK_STATUS=() RR_BLK_CWD=()
RR_REFUSALS_HARD=() RR_REFUSALS_FORCE=() RR_UNAFFECTED=()
# The worker's first poll records the blocks it saw (space-delimited, with a leading and
# trailing space); once RR_KNOWN_ACTIVE=1 a later poll lifts only R5 (blocked: busy, not
# refused) for a block in that set. R4 and R24 apply to every pane and stray on every poll.
RR_KNOWN_ACTIVE=0 RR_KNOWN_BLOCKS=" "

# The jq definitions shared by the classifier and the worker's idle test; $p is the
# foreground claude's pid (--argjson p). `mine`: the record's owner is that claude or it
# carries no usable owner (absent, null, no numeric pid). `owned`: its owner is that claude.
# shellcheck disable=SC2016 # a jq program: $o and $p are jq variables, not shell
RR_JQ_MINE='def mine: (.owner // null) as $o | if ($o | type) == "object" then (if ($o.pid | type) == "number" then $o.pid == $p else true end) elif ($o | type) == "number" then $o == $p else true end; def owned: (.owner // null) as $o | if ($o | type) == "object" then ($o.pid | type) == "number" and $o.pid == $p elif ($o | type) == "number" then $o == $p else false end;'

# _rr_clean <text>: prints <text> with every C0 control (0x00-0x1F), DEL, and C1 control
# (raw bytes 0x80-0x9F, and U+0080-U+009F as UTF-8) replaced by "?", so a label, comm or
# message from Rex or /proc cannot drive the operator's terminal. Bytewise (C locale): a
# raw 0x80-0x9F byte inside a multibyte character is replaced too, which garbles such text
# but never lets a control byte through.
_rr_clean() {
  local LC_ALL=C _t="$1"
  _t="${_t//$'\302'[$'\200'-$'\237']/?}"
  _t="${_t//[$'\001'-$'\037'$'\177'-$'\237']/?}"
  printf '%s' "${_t}"
}

# _rr_stat_fields <pid>: prints "<state> <ppid> <pgrp> <tpgid>" from <proc>/<pid>/stat
# (fields 3, 4, 5, 8); rc 1 when the file is unreadable or malformed. The comm field may
# hold spaces and parentheses, so everything up to the last ") " is dropped first.
_rr_stat_fields() {
  local _proc _stat _rest _state _ppid _pgrp _sess _tty _tpgid
  _proc="$(_rr_bin "${_REX_PROC_ROOT:-}" /proc)"
  read -r _stat 2> /dev/null < "${_proc}/$1/stat" || return 1
  _rest="${_stat##*) }"
  read -r _state _ppid _pgrp _sess _tty _tpgid _ <<< "${_rest}"
  [[ ${_ppid} =~ ^[0-9]+$ && ${_pgrp} =~ ^[0-9]+$ && ${_tpgid} =~ ^-?[0-9]+$ ]] || return 1
  printf '%s %s %s %s\n' "${_state}" "${_ppid}" "${_pgrp}" "${_tpgid}"
}

# _rr_comm <pid>: prints <proc>/<pid>/comm; rc 1 when unreadable.
_rr_comm() {
  local _proc _comm
  _proc="$(_rr_bin "${_REX_PROC_ROOT:-}" /proc)"
  read -r _comm 2> /dev/null < "${_proc}/$1/comm" || return 1
  printf '%s\n' "${_comm}"
}

# _rr_block_strays <cgroup.procs> <shell pid> <tpgid>: prints one "<kind> <pid> <comm>"
# line per stray (the comm last, since it may hold spaces; it is cleaned of control bytes). The foreground is every process whose group is <tpgid> plus every
# descendant of one (by ppid, within the cgroup); the shell is neither. A process's own
# parent is otherwise never used, because a nohup job and a daemon reparent to the user
# manager. rc 1 when cgroup.procs cannot be read.
_rr_block_strays() {
  local _procs="$1" _shell="$2" _tpgid="$3" _pid _f _changed _fg=" " _kind _comm
  local -A _st _pp _pg
  local _all=()
  [[ -r ${_procs} ]] || return 1
  while IFS= read -r _pid; do
    [[ ${_pid} =~ ^[0-9]+$ ]] || continue
    _f="$(_rr_stat_fields "${_pid}")" || continue
    read -r _st["${_pid}"] _pp["${_pid}"] _pg["${_pid}"] _ <<< "${_f}"
    _all+=("${_pid}")
  done < "${_procs}"
  for _pid in "${_all[@]}"; do
    [[ ${_pid} != "${_shell}" && ${_pg[${_pid}]} == "${_tpgid}" ]] && _fg+="${_pid} "
  done
  _changed=1
  while [[ ${_changed} -eq 1 ]]; do
    _changed=0
    for _pid in "${_all[@]}"; do
      [[ ${_fg} == *" ${_pid} "* || ${_pid} == "${_shell}" ]] && continue
      if [[ ${_fg} == *" ${_pp[${_pid}]} "* ]]; then
        _fg+="${_pid} "
        _changed=1
      fi
    done
  done
  for _pid in "${_all[@]}"; do
    [[ ${_pid} == "${_shell}" || ${_fg} == *" ${_pid} "* ]] && continue
    _comm="$(_rr_comm "${_pid}")" || continue
    case ${_comm} in
      ssh-agent | gpg-agent) _kind=agent ;;
      tmux | "tmux: "*) _kind=tmux ;;
      *) if [[ ${_st[${_pid}]} == T ]]; then _kind=stopped; else _kind=job; fi ;;
    esac
    printf '%s %s %s\n' "${_kind}" "${_pid}" "$(_rr_clean "${_comm}")"
  done
}

# _rr_classify_block <label> <block id> <rex> <cgroup root> <control group>: appends one
# entry to the RR_BLK_* arrays and any refusals. rc 1 when rex or /proc cannot answer.
_rr_classify_block() {
  local _label _blk="$2" _rex="$3" _cg="$4" _grp="$5" _where
  local _jqmine _blocked _pjson _shell _fgpid _fgname _kind _pstate="-" _pmsg="" _status _resume=""
  local _sline _tpgid _strays="" _note="" _tok _procs _line _skind _scomm _spid _cwd
  _label="$1"
  local _known=0
  if [[ ${RR_KNOWN_ACTIVE} -eq 1 ]]; then
    [[ ${RR_KNOWN_BLOCKS} == *" ${_blk} "* ]] && _known=1
  else
    RR_KNOWN_BLOCKS+="${_blk} "
  fi
  _where="$(_rr_clean "${_label}") / $(_rr_clean "${_blk}")"
  _pjson="$("${_rex}" --autostart=false block call -b "${_blk}" process)" || return 1
  jq -e '(.child.pid|type=="number") and (.foreground.pid|type=="number") and ((.foreground.name|type=="string") and (.foreground.name|length>0))' <<< "${_pjson}" > /dev/null 2>&1 || return 1
  IFS=$'\t' read -r _shell _fgpid _fgname < <(jq -r '[.child.pid, .foreground.pid, .foreground.name] | @tsv' <<< "${_pjson}")
  # The foreground's working directory (the manual-resume and resume lines need it); empty
  # when Rex does not report one. Its own jq call, so an empty value shifts nothing.
  _cwd="$(jq -r '.foreground.cwd | if type == "string" then . else "" end' <<< "${_pjson}")" || return 1
  case ${_fgname} in
    claude) _kind=claude ;;
    bash | zsh | sh | fish) _kind=shell ;;
    *) _kind=other ;;
  esac
  if [[ ${_kind} == claude ]]; then
    _status="$("${_rex}" --autostart=false block call -b "${_blk}" program_status)" || return 1
    # Every record owned by the foreground claude (owner {pid} or a bare pid) or carrying no
    # usable owner (absent, null, no numeric pid) counts: any blocked one refuses (R5); the
    # shown state is the last such record's. Each value is its own jq call, so an empty
    # field can never shift the others.
    _jqmine="${RR_JQ_MINE}"
    jq -e --argjson p "${_fgpid}" "${_jqmine}"' any(.records[]?; mine and .state == "blocked")' <<< "${_status}" > /dev/null 2>&1
    case $? in
      0) _blocked=1 ;;
      1) _blocked=0 ;;
      *) return 1 ;;
    esac
    _pstate="$(jq -r --argjson p "${_fgpid}" "${_jqmine}"' [.records[]? | select(mine)] | last | (.state // "-" | tostring) | if . == "" then "-" else . end' <<< "${_status}")" || return 1
    _pmsg="$(jq -r --argjson p "${_fgpid}" "${_jqmine}"' [.records[]? | select(mine and .state == "blocked")] | first | (.msg // "" | tostring)' <<< "${_status}")" || return 1
    [[ -n ${_pstate} ]] || return 1
    _resume="$("${_rex}" --autostart=false block call -b "${_blk}" program_resume_records)" || return 1
    _resume="$(jq -er '[.records[]? | select(.trusted == true and (.command | type=="array") and ((.command | map(tostring) | join(" ")) | startswith("claude --resume ")))] | first | if . == null then "" else (.command | map(tostring) | join(" ")) end' <<< "${_resume}")" || return 1
    if [[ -z ${_resume} ]]; then
      RR_REFUSALS_FORCE+=("rex-restart: ${_where}: no trusted resume record; it would need a manual claude --resume")
    fi
    if [[ ${_blocked} == 1 && ${_known} -eq 0 ]]; then
      RR_REFUSALS_HARD+=("rex-restart: ${_where}: Claude is waiting on you ($(_rr_clean "${_pmsg}")); answer it first")
    fi
  fi
  _sline="$(_rr_stat_fields "${_shell}")" || return 1
  read -r _ _ _ _tpgid <<< "${_sline}"
  _tok="${_blk#block:}"
  _procs="${_cg}${_grp}/terminal-${_tok}/cgroup.procs"
  if _line="$(_rr_block_strays "${_procs}" "${_shell}" "${_tpgid}")"; then
    _strays="${_line}"
  else
    _note="cgroup.procs unreadable; waited on as busy"
  fi
  while read -r _skind _spid _scomm; do
    [[ -n ${_skind} ]] || continue
    case ${_skind} in
      agent) RR_REFUSALS_HARD+=("rex-restart: ${_where}: ${_scomm} (${_spid}) runs inside rex.service; every shell using it would lose it; start it outside Rex first") ;;
      tmux) RR_REFUSALS_HARD+=("rex-restart: ${_where}: a tmux server runs inside rex.service; its sessions would die") ;;
      stopped) RR_REFUSALS_HARD+=("rex-restart: ${_where}: ${_scomm} (${_spid}) is stopped; resume or end it first") ;;
    esac
  done <<< "${_strays}"
  RR_BLK_LABEL+=("${_label}")
  RR_BLK_ID+=("${_blk}")
  RR_BLK_KIND+=("${_kind}")
  RR_BLK_FGNAME+=("${_fgname}")
  RR_BLK_FGPID+=("${_fgpid}")
  RR_BLK_STATE+=("${_pstate}")
  RR_BLK_RESUME+=("${_resume}")
  RR_BLK_STRAYS+=("${_strays}")
  RR_BLK_NOTE+=("${_note}")
  RR_BLK_STATUS+=("${_status}")
  RR_BLK_CWD+=("${_cwd}")
}

# _rr_classify: classify every terminal block of the inventory read by _rr_inventory_read
# and list the Claudes outside rex.service. rc 1 when rex, systemctl or /proc cannot answer.
_rr_classify() {
  local _rex _sc _cg _grp _show _i _blk _label _proc _p _cgline _ids
  _rex="$(_rr_bin "${_REX_BIN:-}" rex)"
  _sc="$(_rr_bin "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  _cg="$(_rr_bin "${_CGROUP_ROOT:-}" /sys/fs/cgroup)"
  _proc="$(_rr_bin "${_REX_PROC_ROOT:-}" /proc)"
  RR_BLK_LABEL=() RR_BLK_ID=() RR_BLK_KIND=() RR_BLK_FGNAME=() RR_BLK_FGPID=()
  RR_BLK_STATE=() RR_BLK_RESUME=() RR_BLK_STRAYS=() RR_BLK_NOTE=() RR_BLK_STATUS=() RR_BLK_CWD=()
  RR_REFUSALS_HARD=() RR_REFUSALS_FORCE=() RR_UNAFFECTED=()
  _show="$("${_sc}" --user show rex.service -p ControlGroup 2> /dev/null)" || return 1
  [[ ${RR_KNOWN_ACTIVE} -eq 1 ]] || RR_KNOWN_BLOCKS=" "
  _grp="${_show#ControlGroup=}"
  [[ ${_show} == ControlGroup=/* && ${_grp} != *$'\n'* ]] || return 1
  for _i in "${!RR_SESSION_IDS[@]}"; do
    _label="${RR_SESSION_LABELS[_i]}"
    # Capture first: a jq failure in a process substitution is lost and would drop this
    # session's later blocks silently, so any failure here fails the whole classify.
    _ids="$(jq -r '(.blocks // [])[] | select(((.flavor // "") | startswith("com.superlogical.terminal")) and ((.block_id // "") | type=="string" and length>0)) | .block_id' <<< "${RR_SESSION_BLOCKS[_i]}" 2> /dev/null)" || return 1
    while IFS= read -r _blk; do
      [[ -n ${_blk} ]] || continue
      _rr_classify_block "${_label}" "${_blk}" "${_rex}" "${_cg}" "${_grp}" || return 1
    done <<< "${_ids}"
  done
  for _p in "${_proc}"/[0-9]*; do
    [[ "$(_rr_comm "${_p##*/}" 2> /dev/null)" == claude ]] || continue
    _cgline=""
    read -r _cgline 2> /dev/null < "${_p}/cgroup"
    [[ ${_cgline} == *"/rex.service/"* ]] && continue
    RR_UNAFFECTED+=("${_p##*/}")
  done
}

# _rr_print_inventory: one row per pane, each stray, the clients and the unaffected
# Claudes. rc 1 when the client list cannot be read.
_rr_print_inventory() {
  local _rex _clients _n _names _i _skind _scomm _spid _row
  _rex="$(_rr_bin "${_REX_BIN:-}" rex)"
  _clients="$("${_rex}" --autostart=false client ls --json)" || return 1
  jq -e '(.clients | type=="array") and all(.clients[]; type=="object")' <<< "${_clients}" > /dev/null 2>&1 || return 1
  for _i in "${!RR_BLK_ID[@]}"; do
    _row="$(_rr_clean "${RR_BLK_LABEL[_i]}") / $(_rr_clean "${RR_BLK_ID[_i]}"): ${RR_BLK_KIND[_i]}, $(_rr_clean "${RR_BLK_FGNAME[_i]}")"
    case ${RR_BLK_KIND[_i]} in
      claude) _row+=", state $(_rr_clean "${RR_BLK_STATE[_i]}"), resume $(_rr_clean "${RR_BLK_RESUME[_i]:-none}")" ;;
      other) _row+=", will not come back" ;;
    esac
    [[ -z ${RR_BLK_NOTE[_i]} ]] || _row+=", ${RR_BLK_NOTE[_i]}"
    printf '%s\n' "${_row}"
    while read -r _skind _spid _scomm; do
      [[ ${_skind} == job ]] && printf '  waiting on: %s (%s)\n' "${_scomm}" "${_spid}"
    done <<< "${RR_BLK_STRAYS[_i]}"
  done
  for _i in "${RR_UNAFFECTED[@]}"; do
    printf 'claude (%s) outside rex.service: unaffected\n' "${_i}"
  done
  _n="$(jq -r '[.clients[] | select(.connection_state == "connected" and (.info.kind // "") != "cli")] | length' <<< "${_clients}")" || return 1
  _names="$(jq -r '[.clients[] | select(.connection_state == "connected" and (.info.kind // "") != "cli") | (.info.label // .info.name // "?")] | join(", ")' <<< "${_clients}")" || return 1
  _names="$(_rr_clean "${_names}")"
  printf '%s clients will disconnect: %s\n' "${_n}" "${_names}"
}

# _rr_refusals: prints every refusal and R4 notice to stderr; rc 4 when any applies, the R4
# ones (no trusted resume record) only without --force, else 0.
_rr_refusals() {
  local _m _rc=0
  for _m in "${RR_REFUSALS_FORCE[@]}"; do
    printf '%s\n' "${_m}" >&2
    [[ ${RR_FORCE} -eq 0 ]] && _rc=4
  done
  for _m in "${RR_REFUSALS_HARD[@]}"; do
    printf '%s\n' "${_m}" >&2
    _rc=4
  done
  return "${_rc}"
}

# The detached worker (R10-R15, R23, R26) ---------------------------------------------
# It uses only its own flags (--run --poll --timeout --verify --log [--force] [--dry-run]);
# it never reads REX_RESTART_* and never calls _rr_settings. Seams (honoured only under
# bats): _REX_RESTART_LOCK, _FLOCK_BIN, _REX_RESTART_SLEEP (seconds, may be fractional,
# replaces --poll as the sleep between polls), plus the front end's.

# Names the panes the last poll found busy ("<label> / <block id>", comma separated).
RR_BUSY_PANES=""
# The R4 notices a forced run has printed already, one per line, so a poll prints a new one once.
RR_NOTICED=""
# The pid of the sleep between polls, so a cancel can end it.
RR_SLEEP_PID=""

# _rr_now: prints the epoch seconds.
_rr_now() {
  printf '%(%s)T' -1
}

# _rr_pane_busy <index>: rc 0 when pane <index> of the last classification is busy (R11,
# R12), else 1. Anything that cannot be read counts as busy.
_rr_pane_busy() {
  local _i="$1" _skind _spid _scomm
  [[ ${RR_BLK_NOTE[_i]} == *unreadable* ]] && return 0
  # Any stray at all (job, stopped, agent, tmux) is busy, so a refusal that was skipped or
  # lifted can never lead to a restart.
  while read -r _skind _spid _scomm; do
    case ${_skind} in job | stopped | agent | tmux) return 0 ;; esac
  done <<< "${RR_BLK_STRAYS[_i]}"
  [[ ${RR_BLK_KIND[_i]} == claude ]] || return 1
  # Idle: at least one record owned by the foreground claude, and every record that is its
  # own or ownerless is done, idle or error. Exit 0 idle, 1 busy, anything else an error,
  # which is busy too.
  if jq -e --argjson p "${RR_BLK_FGPID[_i]}" "${RR_JQ_MINE}"' any(.records[]?; owned) and all(.records[]?; (mine | not) or (.state | IN("done", "idle", "error")))' <<< "${RR_BLK_STATUS[_i]}" > /dev/null 2>&1; then
    return 1
  fi
  return 0
}

# _rr_poll_once <first>: re-list sessions and blocks, apply the refusals again (R26) and
# find the busy panes. rc 0 no pane busy, 1 some busy (RR_BUSY_PANES), 4 refused (message
# printed). <first> = 1 is the check before the wait: it prints the R4 notices a forced run
# lets through, and an unreadable inventory refuses; later polls treat that as busy.
_rr_poll_once() {
  local _i _m _sep=""
  RR_BUSY_PANES=""
  if ! _rr_inventory_read || ! _rr_classify; then
    if [[ $1 -eq 1 ]]; then
      printf 'rex-restart: cannot list Rex sessions; restarted nothing\n' >&2
      return 4
    fi
    RR_BUSY_PANES="cannot list Rex sessions"
    return 1
  fi
  if [[ $1 -eq 1 ]]; then
    _rr_refusals || return 4
    for _m in "${RR_REFUSALS_FORCE[@]}"; do RR_NOTICED+="${_m}"$'\n'; done
  else
    if [[ ${RR_FORCE} -eq 1 ]]; then
      for _m in "${RR_REFUSALS_FORCE[@]}"; do
        [[ ${RR_NOTICED} == *"${_m}"$'\n'* ]] && continue
        printf '%s\n' "${_m}" >&2
        RR_NOTICED+="${_m}"$'\n'
      done
    fi
    _rr_refusals 2> /dev/null || {
      _rr_refusals
      return 4
    }
  fi
  for _i in "${!RR_BLK_ID[@]}"; do
    if _rr_pane_busy "${_i}"; then
      RR_BUSY_PANES+="${_sep}$(_rr_clean "${RR_BLK_LABEL[_i]}") / $(_rr_clean "${RR_BLK_ID[_i]}")"
      _sep=", "
    fi
  done
  [[ -z ${RR_BUSY_PANES} ]]
}

# _rr_log_busy_change <start epoch>: prints one line when the set of busy panes differs from
# the last poll's (Design 4.1), never one per poll; a set that becomes empty is logged too. RR_LAST_BUSY remembers the last set.
RR_LAST_BUSY=""
_rr_log_busy_change() {
  if [[ ${RR_BUSY_PANES} != "${RR_LAST_BUSY}" ]]; then
    if [[ -n ${RR_BUSY_PANES} ]]; then
      printf 'rex-restart: %ss: waiting on %s\n' "$(($(_rr_now) - $1))" "${RR_BUSY_PANES}"
    else
      printf 'rex-restart: %ss: nothing busy\n' "$(($(_rr_now) - $1))"
    fi
  fi
  RR_LAST_BUSY="${RR_BUSY_PANES}"
}

# _rr_cancel_verify: the INT/TERM trap from just before the restart call on (R17); exits 5.
# It reports like a failed verify: the latest completed pass's missing pieces and resume
# commands, or, when no pass completed (a stop mid-call or mid-pass), every pane with a
# trusted resume record as missing, from the inventory captured before the restart.
_rr_cancel_verify() {
  local _text="cancelled during verify; rex.service was restarted"
  [[ -z ${RR_SLEEP_PID} ]] || kill "${RR_SLEEP_PID}" 2> /dev/null
  RR_SLEEP_PID=""
  if [[ ${RR_VPASS_DONE} -ne 1 ]]; then
    RR_WMISSING=() RR_WOK=() RR_WRESUME=() RR_WSTATE=""
    _rr_verify_panes ""
    _rr_verify_publish
  fi
  if [[ -z ${RR_RESTART_RC} ]]; then
    printf 'rex-restart: stopped during the restart call\n' >&2
    RR_VMISSING=("systemctl --user restart rex.service was interrupted" "${RR_VMISSING[@]}")
    _text="cancelled during the restart call; rex.service may have restarted"
    RR_RESTART_RC=0
  else
    printf 'rex-restart: stopped during verify; rex.service was restarted\n' >&2
  fi
  _rr_verify_report "${RR_RESTART_RC}"
  RR_RESULT="${_text}"
  _rr_finish 5
  exit 5
}

# _rr_cancel: the INT/TERM trap (R14); never restarts. TERM (`systemctl --user stop`) is the
# reliable cancel: bash 5.3 can drop a SIGINT that arrives while it runs a $(...), whether the
# signal went to the shell alone or to its whole process group.
_rr_cancel() {
  [[ -z ${RR_SLEEP_PID} ]] || kill "${RR_SLEEP_PID}" 2> /dev/null
  printf 'rex-restart: cancelled; restarted nothing\n' >&2
  RR_RESULT="cancelled; restarted nothing"
  _rr_finish 130
  exit 130
}

# _rr_not_stale_exit: the exit status when rex.service no longer runs a deleted binary.
_rr_not_stale_exit() {
  local _stale=0
  _rex_server_stale || _stale=$?
  if _rr_service_active; then
    if [[ ${_stale} -eq 2 ]]; then
      printf 'rex-restart: cannot read which binary rex.service runs; restarted nothing\n' >&2
      RR_RESULT="cannot read which binary rex.service runs; restarted nothing"
      return 4
    fi
    printf 'rex-restart: rex.service already runs the installed build; nothing to do\n'
    RR_RESULT="rex.service already runs the installed build; nothing to do"
    return 0
  fi
  printf 'rex-restart: rex.service is not running; nothing to restart\n' >&2
  RR_RESULT="rex.service is not running; nothing restarted"
  return 4
}

# _rr_worker_run: the wait loop and the one restart; the lock on fd 8 is held by the caller.
_rr_worker_run() {
  local _start _idle=0 _first=1 _rc _sc _sleep
  _sc="$(_rr_bin "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  _sleep="$(_rr_seam "${_REX_RESTART_SLEEP:-}" "${RR_POLL}")"
  RR_KNOWN_ACTIVE=0 RR_NOTICED=""
  # fd 8 is closed for every child of the worker: the lock outlives none of them.
  _rr_restart_due 8>&- || {
    _rr_not_stale_exit 8>&-
    return $?
  }
  _start="$(_rr_now)"
  RR_LAST_BUSY=""
  while :; do
    _rr_poll_once "${_first}" 8>&-
    _rc=$?
    _rr_log_busy_change "${_start}"
    _first=0
    RR_KNOWN_ACTIVE=1
    case ${_rc} in
      4) return 4 ;;
      0) _idle=$((_idle + 1)) ;;
      *) _idle=0 ;;
    esac
    if [[ ${_idle} -ge 2 ]]; then
      # R13: one more read of every pane and of the binary before the restart.
      _rr_poll_once 0 8>&-
      _rc=$?
      _rr_log_busy_change "${_start}"
      _rr_restart_due 8>&- || {
        _rr_not_stale_exit 8>&-
        return $?
      }
      case ${_rc} in
        4) return 4 ;;
        0) break ;;
      esac
      _idle=0
    fi
    if [[ ${_rc} -ne 0 ]] && (($(_rr_now) - _start >= RR_TIMEOUT)); then
      printf 'rex-restart: still busy after %ss: %s; restarted nothing\n' "${RR_TIMEOUT}" "${RR_BUSY_PANES}" >&2
      RR_RESULT="still busy after ${RR_TIMEOUT}s: ${RR_BUSY_PANES}; restarted nothing"
      return 3
    fi
    sleep "${_sleep}" 8>&- &
    RR_SLEEP_PID=$!
    wait "${RR_SLEEP_PID}"
    RR_SLEEP_PID=""
  done
  if [[ ${RR_DRYRUN} -eq 1 ]]; then
    trap - INT TERM
    printf 'rex-restart: dry run: would restart rex.service now\n'
    RR_RESULT="dry run: would restart rex.service now"
    return 0
  fi
  # R28: pick up a unit file changed on disk before the restart. Still under the _rr_cancel trap,
  # so a stop during the reload reports "restarted nothing"; a failed reload restarted nothing.
  if [[ "$("${_sc}" --user show rex.service -p NeedDaemonReload 8>&-)" != "NeedDaemonReload=no" ]]; then
    "${_sc}" --user daemon-reload 8>&-
    _rc=$?
    if [[ ${_rc} -ne 0 ]]; then
      printf 'rex-restart: systemctl --user daemon-reload exited %s; restarted nothing\n' "${_rc}" >&2
      RR_RESULT="systemctl --user daemon-reload exited ${_rc}; restarted nothing"
      return 4
    fi
    printf 'rex-restart: unit file changed on disk; ran daemon-reload\n'
  fi
  # A stop from here on, even mid-call, still has to report the restart that may have happened.
  RR_VPASS_DONE=0 RR_RESTART_RC=""
  trap _rr_cancel_verify INT TERM
  # The one restart. Its status does not end the run: verify still reads what came back.
  "${_sc}" --user restart rex.service 8>&-
  _rc=$?
  RR_RESTART_RC="${_rc}"
  _rr_verify "${_rc}"
}

# Verify, log and report (R16, R17, R18) ----------------------------------------------

# The result line's text, set where the outcome is known; _rr_result_text fills the rest.
RR_RESULT=""
# What one verify pass found: missing and ok lines (already cleaned), one resume command per
# missing pane, and the unit's ActiveState.
RR_VMISSING=() RR_VOK=() RR_VRESUME=()
RR_VSTATE=""
# The pass in progress (RR_W*), published into RR_V* only when the pass has completed.
RR_WMISSING=() RR_WOK=() RR_WRESUME=()
RR_WSTATE=""
# 1 once a verify pass has completed (RR_V* are then the latest completed pass; never reset); the restart
# call's exit status once it has returned, empty before.
RR_VPASS_DONE=0 RR_RESTART_RC=""
# The pid of the tee that copies the worker's output into the log; empty when there is none.
RR_TEE_PID=""

# _rr_log_open: R18; append every line the worker prints to --log (created, mode 600). The
# tee ignores INT and TERM so a stop still lands its cancel message in the log. A log that
# cannot be written is reported and the run goes on without one.
_rr_log_open() {
  RR_TEE_PID=""
  # shellcheck disable=SC2174 # mode 700 is wanted on the leaf log dir only; parents keep the umask
  if ! mkdir -p -m 700 "${RR_LOG%/*}" 2> /dev/null || ! (umask 077 && : >> "${RR_LOG}") 2> /dev/null || ! chmod 600 "${RR_LOG}" 2> /dev/null; then
    printf 'rex-restart: cannot write the log %s; going on without it\n' "${RR_LOG}" >&2
    return 0
  fi
  exec > >(trap '' INT TERM && exec tee -a "${RR_LOG}") 2>&1
  RR_TEE_PID=$!
}

# _rr_result_text <rc>: the result line's text for an exit status nothing named.
_rr_result_text() {
  case $1 in
    0) printf 'finished' ;;
    2) printf 'usage error' ;;
    3) printf 'still busy; restarted nothing' ;;
    4) printf 'refused; restarted nothing' ;;
    5) printf 'restart or verify failed' ;;
    130) printf 'cancelled; restarted nothing' ;;
    *) printf 'failed' ;;
  esac
}

# _rr_ntfy_note <reason>: record that a configured delivery did not happen, in the log (or on
# stderr when there is no log); never touches the exit status.
_rr_ntfy_note() {
  printf 'rex-restart: ntfy not delivered: %s\n' "$1" >> "${RR_LOG}" 2> /dev/null || printf 'rex-restart: ntfy not delivered: %s\n' "$1" >&2
}

# _rr_notify <message>: R18; post <message> to ${NTFY_URL}/${NTFY_TOPIC} by the rules of
# scripts/cadence-notify.sh (target, credentials on stdin via `curl -K -`, a credential with a
# line break refused, redaction, --data-raw). NTFY_* come from config/local.sh beside the repo
# root of REX_RESTART_SELF, read in a subshell so the worker's variables never change; the
# subshell starts without any inherited NTFY_*. Delivery is best effort: nothing here changes
# the worker's exit status, and no channel or no credential means no curl call.
_rr_notify() {
  local _msg="$1" _root _cfg _curl
  [[ -n ${REX_RESTART_SELF:-} ]] || return 0
  _root="${REX_RESTART_SELF%/*}/.."
  _cfg="$(_rr_seam "${_REX_RESTART_LOCAL_CFG:-}" "${_root}/config/local.sh")"
  _curl="$(_rr_bin "${_REX_RESTART_CURL:-}" curl)"
  (
    unset NTFY_URL NTFY_TOPIC NTFY_USER NTFY_PASSWORD
    # shellcheck source=../scripts/cadence-notify.sh
    source "${_root}/scripts/cadence-notify.sh" > /dev/null 2>&1 || exit 0
    _RHN_LOCAL_CFG="${_cfg}"
    _rhn_load_channel
    if [[ -z ${NTFY_URL:-} ]]; then
      # A channel with no URL is a half-configured one: say so; a wholly unconfigured one stays silent.
      [[ -z ${NTFY_TOPIC:-}${NTFY_USER:-}${NTFY_PASSWORD:-} ]] || _rr_ntfy_note "NTFY_URL not set"
      exit 0
    fi
    if [[ -z ${NTFY_USER:-} || -z ${NTFY_PASSWORD:-} ]]; then
      _rr_ntfy_note "credentials missing"
      exit 0
    fi
    case "${NTFY_USER}${NTFY_PASSWORD}" in
      *$'\n'* | *$'\r'*)
        _rr_ntfy_note "credential contains a line break"
        exit 0
        ;;
    esac
    _redacted="$(_rhn_redact "${_msg}")" || _redacted=""
    if [[ -z ${_redacted} ]]; then
      _redacted="rex-restart notification withheld: redaction failed"
      _rr_ntfy_note "redaction failed; sent a withheld notice"
    fi
    _cred="${NTFY_USER}:${NTFY_PASSWORD}"
    _cred="${_cred//\\/\\\\}"
    _cred="${_cred//\"/\\\"}"
    # Best effort by design: a failed delivery is logged and never reaches the exit status.
    printf 'user = "%s"\n' "${_cred}" | "${_curl}" -fsS --max-time 30 -K - --data-raw "${_redacted}" "$(_rhn_ntfy_target)" > /dev/null 2>&1 8>&-
    _crc=("${PIPESTATUS[@]}")
    [[ ${_crc[1]} -eq 0 ]] || _rr_ntfy_note "curl failed (exit ${_crc[1]})"
    exit 0
  ) 8>&-
  return 0
}

# _rr_finish <rc>: the worker's last act. Prints the result line with the exit code through
# the same output as every other line (stdout, the journal and, through the tee, the log),
# waits for the tee to drain so the log holds every printed line, then posts the line.
_rr_finish() {
  local _rc="$1" _line
  trap - INT TERM
  [[ -n ${RR_RESULT} ]] || RR_RESULT="$(_rr_result_text "${_rc}")"
  _line="rex-restart: result: ${RR_RESULT} (exit ${_rc})"
  printf '%s\n' "${_line}"
  if [[ -n ${RR_TEE_PID} ]]; then
    exec > /dev/null 2>&1
    wait "${RR_TEE_PID}" 2> /dev/null
    RR_TEE_PID=""
  fi
  _rr_notify "${_line}"
}

# _rr_resume_uuid <resume command>: prints the uuid of "claude --resume <uuid> ...".
_rr_resume_uuid() {
  local _t="${1#claude --resume }"
  printf '%s' "${_t%% *}"
}

# _rr_cmdline_resumes <pid> <uuid>: rc 0 when <proc>/<pid>/cmdline is a claude (argv[0]'s
# basename) whose argv holds `--resume` directly followed by <uuid>.
_rr_cmdline_resumes() {
  local _proc _arg _prev="" _n=0
  _proc="$(_rr_bin "${_REX_PROC_ROOT:-}" /proc)"
  [[ -r ${_proc}/$1/cmdline ]] || return 1
  while IFS= read -r -d '' _arg || [[ -n ${_arg} ]]; do
    if ((_n == 0)); then
      [[ ${_arg##*/} == claude ]] || return 1
    elif [[ ${_prev} == --resume && ${_arg} == "$2" ]]; then
      return 0
    fi
    _prev="${_arg}"
    _n=$((_n + 1))
  done < "${_proc}/$1/cmdline"
  return 1
}

# _rr_pane_resumed <cgroup.procs> <uuid>: rc 0 when a process in that block's cgroup runs
# `--resume <uuid>`. Only this block's cgroup is read, so another block's claude never counts.
_rr_pane_resumed() {
  local _pid
  [[ -r $1 ]] || return 1
  while IFS= read -r _pid; do
    [[ ${_pid} =~ ^[0-9]+$ ]] || continue
    _rr_cmdline_resumes "${_pid}" "$2" && return 0
  done < "$1"
  return 1
}

# _rr_verify_sessions: one ok or missing line per session of the final inventory, from a fresh
# listing. Appends to RR_WOK and RR_WMISSING.
_rr_verify_sessions() {
  local _rex _listing _i _what
  _rex="$(_rr_bin "${_REX_BIN:-}" rex)"
  _listing="$("${_rex}" --autostart=false ls --json 2> /dev/null)" || _listing=""
  for _i in "${!RR_SESSION_IDS[@]}"; do
    _what="session $(_rr_clean "${RR_SESSION_IDS[_i]}") ($(_rr_clean "${RR_SESSION_LABELS[_i]}"))"
    if jq -e --arg id "${RR_SESSION_IDS[_i]}" 'any(.sessions[]?; (.session_id // .id) == $id)' <<< "${_listing}" > /dev/null 2>&1; then
      RR_WOK+=("${_what}")
    else
      RR_WMISSING+=("${_what}")
    fi
  done
}

# _rr_q <text>: prints <text> cleaned of control bytes and shell-quoted, so a printed command
# can be pasted into a shell whatever Rex reported. Only for pasteable commands: descriptive
# text feeds the ntfy body, and quoting there could split a secret pattern past redaction.
_rr_q() {
  local _v
  printf -v _v '%q' "$(_rr_clean "$1")"
  printf '%s' "${_v}"
}

# _rr_cd_prefix <cwd>: prints `cd -- <cwd> && ` (quoted), nothing when the cwd is unknown.
_rr_cd_prefix() {
  [[ -z $1 ]] || printf 'cd -- %s && ' "$(_rr_q "$1")"
  return 0
}

# _rr_verify_panes <control group>: one ok or missing line per Claude pane that had a trusted
# resume record, from the cgroup of that block alone. A missing pane also gets its quoted
# resume command; a pane whose uuid is not a uuid gets a not-valid line and no command. A
# <control group> that is not an absolute path (the unit is not active, or its group cannot be
# read) leaves every such pane missing. Appends to RR_WOK, RR_WMISSING and RR_WRESUME.
_rr_verify_panes() {
  local _cg _i _uuid _where
  _cg="$(_rr_bin "${_CGROUP_ROOT:-}" /sys/fs/cgroup)"
  for _i in "${!RR_BLK_ID[@]}"; do
    [[ ${RR_BLK_KIND[_i]} == claude && -n ${RR_BLK_RESUME[_i]} ]] || continue
    _uuid="$(_rr_resume_uuid "${RR_BLK_RESUME[_i]}")"
    _where="$(_rr_clean "${RR_BLK_LABEL[_i]}") / $(_rr_clean "${RR_BLK_ID[_i]}")"
    if [[ ! ${_uuid} =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
      RR_WMISSING+=("${_where}: resume uuid not valid")
      continue
    fi
    if [[ $1 == /* ]] && _rr_pane_resumed "${_cg}$1/terminal-${RR_BLK_ID[_i]#block:}/cgroup.procs" "${_uuid}"; then
      RR_WOK+=("${_where}: claude --resume ${_uuid} is running")
    else
      RR_WMISSING+=("${_where}: claude --resume ${_uuid}")
      RR_WRESUME+=("$(_rr_cd_prefix "${RR_BLK_CWD[_i]}")claude --resume ${_uuid}")
    fi
  done
}

# _rr_verify_collect: one look at the restarted unit (R16) into the working arrays RR_W*. rc 0
# when nothing is missing. Rex is called only while ActiveState reads active.
_rr_verify_collect() {
  local _sc _show _line _state="" _result="" _nrestarts="" _grp="" _stale=0
  _sc="$(_rr_bin "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  RR_WMISSING=() RR_WOK=() RR_WRESUME=()
  RR_WSTATE=""
  if _show="$("${_sc}" --user show rex.service -p ActiveState,Result,NRestarts -p ControlGroup 2> /dev/null 8>&-)"; then
    while IFS= read -r _line; do
      case ${_line} in
        ActiveState=*) _state="${_line#ActiveState=}" ;;
        Result=*) _result="${_line#Result=}" ;;
        NRestarts=*) _nrestarts="${_line#NRestarts=}" ;;
        ControlGroup=*) _grp="${_line#ControlGroup=}" ;;
      esac
    done <<< "${_show}"
  fi
  RR_WSTATE="${_state}"
  if [[ ${_state} != active ]]; then
    RR_WMISSING+=("rex.service is $(_rr_clean "${_state:-unreadable}") (Result=$(_rr_clean "${_result:-?}"), NRestarts=$(_rr_clean "${_nrestarts:-?}"))")
    _rr_verify_panes "" 8>&-
    return 1
  fi
  _rr_verify_sessions 8>&-
  _rex_server_stale 8>&- || _stale=$?
  case ${_stale} in
    0) RR_WMISSING+=("rex.service still runs the replaced binary") ;;
    1) RR_WOK+=("rex.service runs the installed build") ;;
    *) RR_WMISSING+=("rex.service: cannot read which binary it runs") ;;
  esac
  [[ ${_grp} == /* ]] || RR_WMISSING+=("rex.service control group cannot be read")
  _rr_verify_panes "${_grp}" 8>&-
  [[ ${#RR_WMISSING[@]} -eq 0 ]]
}

# _rr_verify_publish: the working findings become the latest completed pass's (RR_V*), in one
# block, so a stop that lands mid-pass still reports the last completed pass.
_rr_verify_publish() {
  RR_VMISSING=("${RR_WMISSING[@]}")
  RR_VOK=("${RR_WOK[@]}")
  RR_VRESUME=("${RR_WRESUME[@]}")
  RR_VSTATE="${RR_WSTATE}"
}

# _rr_verify_pass: one pass (R16); the publish is the last thing it does. rc 0 when nothing is
# missing.
_rr_verify_pass() {
  local _prc
  _rr_verify_collect
  _prc=$?
  _rr_verify_publish
  return "${_prc}"
}

# _rr_verify_report <restart rc>: print what the last pass found, the manual-resume lines of
# forced panes and, on failure, the resume and recovery commands (R16, R17). Sets RR_RESULT.
_rr_verify_report() {
  local _rrc="$1" _i _m _joined=""
  for _m in "${RR_VOK[@]}"; do printf 'rex-restart: ok: %s\n' "${_m}"; done
  for _i in "${!RR_BLK_ID[@]}"; do
    [[ ${RR_BLK_KIND[_i]} == claude && -z ${RR_BLK_RESUME[_i]} ]] || continue
    printf 'rex-restart: manual resume: %sclaude --name %s --remote-control\n' "$(_rr_cd_prefix "${RR_BLK_CWD[_i]}")" "$(_rr_q "${RR_BLK_LABEL[_i]}")"
  done
  [[ ${_rrc} -eq 0 ]] || RR_VMISSING=("systemctl --user restart rex.service exited ${_rrc}" "${RR_VMISSING[@]}")
  for _m in "${RR_VMISSING[@]}"; do
    printf 'rex-restart: missing: %s\n' "${_m}"
    _joined+="${_joined:+; }${_m}"
  done
  for _m in "${RR_VRESUME[@]}"; do printf 'rex-restart: %s\n' "${_m}"; done
  if [[ ${RR_VSTATE} == failed ]]; then
    printf 'rex-restart: systemctl --user reset-failed rex.service rex.socket && systemctl --user start rex.socket\n'
  fi
  if [[ -n ${_joined} ]]; then
    RR_RESULT="verify failed: ${_joined}"
    return 5
  fi
  RR_RESULT="rex.service restarted and verified"
}

# _rr_verify <restart rc>: R16 and R17; for up to --verify seconds, once a second, read the
# unit until a pass finds nothing missing, then report. rc 0 verified, 5 otherwise.
_rr_verify() {
  local _start _sleep _prc
  _sleep="$(_rr_seam "${_REX_RESTART_SLEEP:-}" 1)"
  _start="$(_rr_now)"
  while :; do
    _rr_verify_pass
    _prc=$?
    RR_VPASS_DONE=1
    [[ ${_prc} -eq 0 ]] && break
    (($(_rr_now) - _start >= RR_VERIFY)) && break
    sleep "${_sleep}" 8>&- &
    RR_SLEEP_PID=$!
    wait "${RR_SLEEP_PID}"
    RR_SLEEP_PID=""
  done
  _rr_verify_report "$1"
}

# _rr_worker_guarded: the checks that come before any wait (R10, R23), then the run itself;
# the exit status is the spec's Design 7 table.
_rr_worker_guarded() {
  local _proc _line _inside=0 _lock _flock _rc
  # R10: a worker in rex.service's own cgroup would be killed by the restart it makes. An
  # unreadable cgroup file counts as inside: refusing is the safe answer.
  _proc="$(_rr_bin "${_REX_PROC_ROOT:-}" /proc)"
  if [[ -r ${_proc}/self/cgroup ]]; then
    while IFS= read -r _line; do
      [[ ${_line} == "0::"*"/rex.service/"* || ${_line} == "0::"*"/rex.service" ]] && _inside=1
    done < "${_proc}/self/cgroup"
  else
    _inside=1
  fi
  if [[ ${_inside} -eq 1 ]]; then
    printf 'rex-restart: worker is inside rex.service; restarted nothing\n' >&2
    return 4
  fi
  # R23: one run at a time, for the whole run, on fd 8.
  _lock="$(_rr_seam "${_REX_RESTART_LOCK:-}" "${XDG_RUNTIME_DIR:-}/rex-restart.lock")"
  _flock="$(_rr_bin "${_FLOCK_BIN:-}" flock)"
  if ! { exec 8> "${_lock}"; } 2> /dev/null || ! "${_flock}" -n 8 2> /dev/null; then
    printf 'rex-restart: another run holds the lock; restarted nothing\n' >&2
    return 4
  fi
  _rr_worker_run
  _rc=$?
  exec 8>&-
  return "${_rc}"
}

# rex_restart_worker: the detached run; the exit status is the spec's Design 7 table.
rex_restart_worker() {
  local _rc
  # First, so a stop at any point before the restart is a cancel (R14).
  trap _rr_cancel INT TERM
  if [[ -z ${RR_RUN} || -z ${RR_POLL} || -z ${RR_TIMEOUT} || -z ${RR_VERIFY} || -z ${RR_LOG} ]]; then
    _rr_usage
    return 2
  fi
  RR_RESULT=""
  _rr_log_open
  _rr_worker_guarded
  _rc=$?
  _rr_finish "${_rc}"
  return "${_rc}"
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
  if [[ ${RR_WORKER} -eq 1 ]]; then
    rex_restart_worker
    return $?
  fi
  _rr_settings || {
    _rr_usage
    return 2
  }
  if ! _rr_have_terminal; then
    printf 'rex-restart: needs a terminal to confirm; restarted nothing\n' >&2
    return 4
  fi
  _rr_refuse_pending || return 4
  if ! _rr_restart_due; then
    _rr_not_stale_exit
    return $?
  fi
  _rex_server_stale || printf 'rex-restart: the unit file of rex.service changed after it started; a restart applies it\n'
  if ! _rr_inventory_read || ! _rr_classify || ! _rr_print_inventory; then
    printf 'rex-restart: cannot list Rex sessions; restarted nothing\n' >&2
    return 4
  fi
  _rr_refusals || return 4
  _rr_confirm || return 130
  # Another front end may have started a unit while this one waited at the prompt.
  _rr_refuse_pending || return 4
  _rr_detach
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
