#!/usr/bin/env bash
# Shared live-Claude check (rex session backend spec R2). Reads process state
# from ${_PROC_ROOT:-/proc} so tests use a fixture and never the real /proc.

# _claude_live_cgroup <proc-dir>: the cgroup path of line `0::<path>`, or `-`.
_claude_live_cgroup() {
  local _line _path=""
  [[ -r "${1}/cgroup" ]] || { printf '%s\n' "-"; return 0; }
  {
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
      if [[ "${_line}" == 0::* ]]; then
        _path="${_line#0::}"
        break
      fi
    done < "${1}/cgroup"
  } 2>/dev/null
  printf '%s\n' "${_path:--}"
}

# claude_live_pids <name> <abs_dir>: print "<pid>\t<cgroup>" for each live
# Claude of the repo. A process is live when argv[0] has basename `claude` and
# either `--name <name>` appears as two adjacent argv elements or its cwd is
# <abs_dir> or below it. <abs_dir> is compared against the canonical cwd the
# kernel reports (a trailing slash is stripped). A cwd shown as
# "<abs_dir> (deleted)" is not live (the directory was removed), while
# "<abs_dir>/sub (deleted)" still is. Always returns 0; a process that vanishes
# mid-scan is skipped without stderr noise. An empty <name> or <abs_dir> (after
# the trailing-slash strip) prints nothing, so a bad call never makes every
# Claude look live.
claude_live_pids() {
  local _name="${1}" _abs="${2}"
  local _root="${_PROC_ROOT:-/proc}"
  [[ "${_abs}" == "/" ]] || _abs="${_abs%/}"
  [[ -n "${_name}" && -n "${_abs}" ]] || return 0
  local _dir _pid _arg _cwd _prev _first _live _argv
  for _dir in "${_root}"/*; do
    [[ -d "${_dir}" ]] || continue
    _pid="${_dir##*/}"
    [[ "${_pid}" =~ ^[0-9]+$ ]] || continue
    _argv=()
    [[ -r "${_dir}/cmdline" ]] || continue
    {
      while IFS= read -r -d '' _arg || [[ -n "${_arg}" ]]; do
        _argv+=("${_arg}")
      done < "${_dir}/cmdline"
    } 2>/dev/null
    [[ "${#_argv[@]}" -gt 0 ]] || continue
    _first="${_argv[0]##*/}"
    [[ "${_first}" == "claude" ]] || continue
    _live=0
    _prev=""
    for _arg in "${_argv[@]}"; do
      if [[ "${_prev}" == "--name" && "${_arg}" == "${_name}" ]]; then
        _live=1
        break
      fi
      _prev="${_arg}"
    done
    if [[ "${_live}" -eq 0 ]]; then
      _cwd="$(readlink "${_dir}/cwd" 2>/dev/null)"
      if [[ -n "${_cwd}" && ( "${_cwd}" == "${_abs}" || "${_cwd}" == "${_abs}/"* ) ]]; then
        _live=1
      fi
    fi
    [[ "${_live}" -eq 1 ]] || continue
    printf '%s\t%s\n' "${_pid}" "$(_claude_live_cgroup "${_dir}")"
  done
  return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
