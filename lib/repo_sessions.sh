#!/usr/bin/env bash
# Boot-time repo tmux sessions: installer and doctor check for
# config/systemd/repo-sessions.service (spec 2026-11-19-repo-session-management).
#
# N1: nothing here creates, kills or restarts a tmux session or starts the unit.
# The unit is only enabled, so it acts from the next boot. Linger is enabled
# FIRST: enabling linger with no user manager running starts one, and a manager
# started after `enable` would start the unit and create sessions.

_repo_sessions_repo_root() {
    printf '%s/%s' "${PERSONAL_GITREPOS}" "${DOTFILES}"
}

# _repo_sessions_list: path of the session list.
_repo_sessions_list() {
    printf '%s' "${REPO_SESSIONS_FILE:-$(_repo_sessions_repo_root)/config/repo-sessions.sh}"
}

# Prints this host's REPO_SESSIONS entry (space-separated dirs), or nothing when the
# host has none. rc 1 when the list cannot be read or sourced, or names no host at all: a
# broken list is not a host without an entry. The list is sourced in a subshell, as bin/repo-session does,
# so its variables stay out of this shell.
_repo_sessions_entry() {
    local _list _host="${_REPO_SESSION_HOST:-$(hostname -s)}"
    _list="$(_repo_sessions_list)"
    [[ -r "${_list}" ]] || return 1
    (
        # shellcheck source=/dev/null # path is a runtime seam, not statically known
        source "${_list}" && ((${#REPO_SESSIONS[@]} > 0)) && printf '%s' "${REPO_SESSIONS[${_host}]-}"
    ) 2> /dev/null || return 1
}

# _repo_sessions_link <src> <dest> <label>: mkdir the parent, then safe_link.
_repo_sessions_link() {
    local _src="$1" _dest="$2" _label="$3"
    run_cmd mkdir -p "$(dirname "${_dest}")" || {
        log_warn "repo-sessions: mkdir failed for $(dirname "${_dest}") (${_label})"
        return 1
    }
    safe_link "${_src}" "${_dest}" || {
        log_warn "repo-sessions: cannot link ${_label}"
        return 1
    }
}

# _repo_sessions_limit_scopes <repo root>: link the memory limit that systemd
# applies to every tmux-spawn-*.scope. The caller reloads the user manager.
_repo_sessions_limit_scopes() {
    local _unit_dir="${_SYSTEMD_USER_DIR:-${HOME}/.config/systemd/user}"
    _repo_sessions_link "$1/config/systemd/tmux-spawn-memory.conf" \
        "${_unit_dir}/tmux-spawn-.scope.d/memory.conf" "tmux-spawn-memory.conf" || return 1
}

# _repo_sessions_oomd_value <systemctl>: what systemd-oomd may do to this user's
# manager, as systemd sees it now (`kill` or `auto`).
_repo_sessions_oomd_value() {
    "$1" show "user@${UID}.service" -P ManagedOOMMemoryPressure 2> /dev/null
}

# _repo_sessions_write_oomd <src> <dest>: write as root, then read back.
_repo_sessions_write_oomd() {
    local _src="$1" _dest="$2"
    { sudo mkdir -p "$(dirname "${_dest}")" && cat "${_src}" | sudo tee "${_dest}" > /dev/null; } || {
        log_warn "repo-sessions: cannot write ${_dest}"
        return 1
    }
    cmp -s "${_src}" "${_dest}" || {
        log_warn "repo-sessions: read-back mismatch for ${_dest}"
        return 1
    }
}

# _repo_sessions_reload_oomd <systemctl>: reload the system manager and confirm
# that the new value took effect.
_repo_sessions_reload_oomd() {
    sudo "$1" daemon-reload || {
        log_warn "repo-sessions: sudo systemctl daemon-reload failed"
        return 1
    }
    [[ "$(_repo_sessions_oomd_value "$1")" == "auto" ]] || {
        log_warn "repo-sessions: ManagedOOMMemoryPressure of user@${UID}.service is still not auto"
        return 1
    }
}

# _repo_sessions_stop_oomd <repo root>: Ubuntu's package lets systemd-oomd end
# whole sessions. Undo that setting, only where the packaged file exists.
_repo_sessions_stop_oomd() {
    local _src="$1/config/systemd/user-no-pressure-kill.conf" _dropin _stock _systemctl
    # All three reach `sudo` or decide whether it runs: _bats_seam ignores them
    # outside bats, so an exported seam never chooses what runs as root.
    _systemctl="$(_bats_seam "${_SYSTEMCTL_BIN:-}" systemctl)"
    _dropin="$(_bats_seam "${_OOMD_DROPIN:-}" /etc/systemd/system/user@.service.d/50-no-pressure-kill.conf)"
    _stock="$(_bats_seam "${_OOMD_STOCK:-}" /usr/lib/systemd/system/user@.service.d/10-oomd-user-service-defaults.conf)"
    if [[ ! -e "${_stock}" ]]; then
        printf 'systemd-oomd: skipped (no packaged setting for user@.service)\n'
        return 0
    fi
    if _dry_run_active; then
        printf '[DRY RUN] would write %s with sudo and reload the system manager, if needed\n' "${_dropin}"
        return 0
    fi
    if ! cmp -s "${_src}" "${_dropin}"; then
        _repo_sessions_write_oomd "${_src}" "${_dropin}" || return 1
    elif [[ "$(_repo_sessions_oomd_value "${_systemctl}")" == "auto" ]]; then
        return 0
    fi
    # Reached after a write, or when an earlier reload never happened.
    _repo_sessions_reload_oomd "${_systemctl}" || return 1
}

_repo_sessions_install_macos() {
    local _root="$1"
    _repo_sessions_link "${_root}/bin/home-lan-probe" \
        "${HOME}/.local/bin/home-lan-probe" "home-lan-probe" || return 1
}

_repo_sessions_install_linux() {
    local _root="$1"
    local _systemctl="${_SYSTEMCTL_BIN:-systemctl}" _loginctl="loginctl"
    # _loginctl reaches `sudo` below, so an exported seam must never choose what
    # runs as root: honour _LOGINCTL_BIN only under bats (BATS_TEST_TMPDIR set).
    if [[ -n "${BATS_TEST_TMPDIR:-}" ]]; then
        _loginctl="${_LOGINCTL_BIN:-loginctl}"
    fi
    local _unit_dir="${_SYSTEMD_USER_DIR:-${HOME}/.config/systemd/user}"
    local _linger _rc=0

    _repo_sessions_link "${_root}/bin/repo-session" \
        "${HOME}/.local/bin/repo-session" "repo-session" || return 1
    _repo_sessions_link "${_root}/bin/rex-restart" \
        "${HOME}/.local/bin/rex-restart" "rex-restart" || return 1

    # Linger first (N1 above).
    _linger="$("${_loginctl}" show-user "${USER}" -p Linger 2> /dev/null)" || {
        log_warn "repo-sessions: cannot read linger state for ${USER}"
        return 1
    }
    # Same predicate as doctor: anything but a positive Linger=yes needs enabling.
    if [[ "${_linger}" != "Linger=yes" ]]; then
        run_cmd sudo "${_loginctl}" enable-linger "${USER}" || {
            log_warn "repo-sessions: sudo loginctl enable-linger ${USER} failed"
            return 1
        }
    fi

    run_cmd mkdir -p "${_unit_dir}" || {
        log_warn "repo-sessions: mkdir failed for systemd user dir ${_unit_dir}"
        return 1
    }
    safe_link "${_root}/config/systemd/repo-sessions.service" \
        "${_unit_dir}/repo-sessions.service" || {
        log_warn "repo-sessions: cannot link repo-sessions.service"
        return 1
    }

    _repo_sessions_limit_scopes "${_root}" || return 1

    run_cmd "${_systemctl}" --user daemon-reload || {
        log_warn "repo-sessions: systemctl --user daemon-reload failed"
        return 1
    }
    # Before the early return below: an enabled unit does not mean this is done. A
    # failure is reported at the end, so that sessions still start at boot.
    _repo_sessions_stop_oomd "${_root}" || _rc=1

    # Already enabled is a no-op, so a second run changes nothing.
    # Keyed on the word: `enabled-runtime` also exits 0 but does not survive a reboot.
    [[ "$("${_systemctl}" --user is-enabled repo-sessions.service 2> /dev/null)" == "enabled" ]] && return "${_rc}"
    run_cmd "${_systemctl}" --user enable repo-sessions.service || {
        log_warn "repo-sessions: systemctl --user enable repo-sessions.service failed"
        return 1
    }
    return "${_rc}"
}

install_repo_sessions() {
    local _root _entry
    _root="$(_repo_sessions_repo_root)"
    if [[ -n "${MACOS:-}" ]]; then
        _repo_sessions_install_macos "${_root}" || return 1
    elif [[ -n "${LINUX:-}" ]]; then
        _entry="$(_repo_sessions_entry)" || {
            log_warn "repo-sessions: cannot read the session list $(_repo_sessions_list)"
            return 1
        }
        [[ -n "${_entry}" ]] || return 0
        _repo_sessions_install_linux "${_root}" || return 1
    fi
    return 0
}

# Prints this host's backend, `tmux` unless REPO_SESSION_BACKEND names one. Read in a
# subshell like _repo_sessions_entry; an unreadable list prints `tmux` (the caller has
# already returned for a host with no entry). The value is NOT validated here.
_repo_sessions_backend() {
    local _list _host="${_REPO_SESSION_HOST:-$(hostname -s)}"
    _list="$(_repo_sessions_list)"
    [[ -r "${_list}" ]] || { printf 'tmux'; return 0; }
    (
        declare -A REPO_SESSIONS REPO_SESSION_BACKEND
        # shellcheck source=/dev/null # path is a runtime seam, not statically known
        source "${_list}" && printf '%s' "${REPO_SESSION_BACKEND[${_host}]-tmux}"
    ) 2> /dev/null || printf 'tmux'
    return 0
}

# jq filter a `rex ls --json` listing must satisfy. Twin of the filter in bin/repo-session's
# run_rex_detached; tests/setup_env/repo_sessions.bats asserts the two strings are identical.
_REPO_SESSIONS_REX_LS_SHAPE='type=="object" and has("sessions") and ((.sessions|type)=="array" or .sessions==null) and all(.sessions[]?; type=="object")'

# Rex-host arm of the doctor check: rex.service/rex.socket state, the init.lua link, the listing, repos
# with no live Claude, Claudes outside rex.service and open repo-sessions-run sessions.
# Not standalone: it reads and updates _systemctl, _notlive, _outside and _issues
# of _doctor_check_repo_sessions through dynamic scope.
_doctor_repo_sessions_rex_arm() {
    local _rex _jq _listing _runs _name _pid _ok=1 _rc=0 _timeout_bin _limit="${_DOCTOR_PROBE_TIMEOUT:-10}"
    _rex="$(_bats_seam "${_REX_BIN:-}" rex)"
    _jq="$(_bats_seam "${_JQ_BIN:-}" jq)"
    _timeout_bin="$(_doctor_resolve_timeout)"
    if [[ "$("${_systemctl}" --user is-active rex.service 2> /dev/null)" != "active" &&
        "$("${_systemctl}" --user is-active rex.socket 2> /dev/null)" != "active" ]]; then
        doctor_fail "repo-sessions" \
            "rex.service and rex.socket are both inactive — run: systemctl --user start rex.socket"
        _issues=$((_issues + 1))
    fi
    # Without this file's resume rules a rex.service restart resumes no Claude.
    if [[ "$(readlink "${HOME}/.config/rex/init.lua" 2> /dev/null)" != "${PERSONAL_GITREPOS}/${DOTFILES}/config/rex/init.lua" ]]; then
        # shellcheck disable=SC2088 # the literal ~ is the operator-facing path, not a path to expand
        doctor_fail "repo-sessions" "~/.config/rex/init.lua is not this repo's link — run: ./setup_env.sh -t setup_user"
        _issues=$((_issues + 1))
    fi
    if ! command -v "${_jq}" > /dev/null 2>&1; then
        _ok=0
        doctor_fail "repo-sessions" "jq not found — install jq"
        _issues=$((_issues + 1))
    else
        # A hung rex.service must not hang doctor: bound the listing like the other probes.
        if [[ -n "${_timeout_bin}" ]]; then
            _listing="$("${_timeout_bin}" "${_limit}" "${_rex}" --autostart=false ls --json 2> /dev/null < /dev/null)" || _rc=$?
        else
            _listing="$("${_rex}" --autostart=false ls --json 2> /dev/null < /dev/null)" || _rc=$?
        fi
        if [[ "${_rc}" -eq 124 ]]; then
            _ok=0
            doctor_fail "repo-sessions" \
                "rex ls timed out after ${_limit}s — run: systemctl --user status rex.service"
            _issues=$((_issues + 1))
        elif [[ "${_rc}" -ne 0 ]] ||
            ! "${_jq}" -e "${_REPO_SESSIONS_REX_LS_SHAPE}" <<< "${_listing}" > /dev/null 2>&1; then
            _ok=0
            doctor_fail "repo-sessions" \
                "cannot list Rex sessions — run: rex --autostart=false ls"
            _issues=$((_issues + 1))
        fi
    fi
    if [[ -n "${_notlive}" ]]; then
        doctor_warn "repo-sessions" \
            "no live Claude for: ${_notlive} — run the repo-sessions action"
        _issues=$((_issues + 1))
    fi
    while IFS=$'\t' read -r _name _pid; do
        [[ -n "${_name}" ]] || continue
        doctor_warn "repo-sessions" "Claude outside rex.service: ${_name} (pid ${_pid})"
        _issues=$((_issues + 1))
    done <<< "${_outside}"
    if [[ "${_ok}" -eq 1 ]]; then
        _runs="$("${_jq}" -r '[(.sessions // [])[] | select(.label == "repo-sessions-run") | .session_id] | join(" ")' <<< "${_listing}" 2> /dev/null)"
        if [[ -n "${_runs}" ]]; then
            doctor_warn "repo-sessions" \
                "open repo-sessions-run session(s): ${_runs} — close them in Rex.app"
            _issues=$((_issues + 1))
        fi
    fi
    return 0
}

# A quarter of this machine's RAM in bytes: what MemoryMax=25% should come to.
_repo_sessions_quarter_ram() {
    local _key _kb _unit
    while read -r _key _kb _unit; do
        [[ "${_key}" == "MemTotal:" ]] || continue
        printf '%s' "$((_kb * 1024 / 4))"
        return 0
    done 2> /dev/null < "${_PROC_ROOT:-/proc}/meminfo"
    return 1
}

# _repo_sessions_limit_ok <`systemctl show` output> <quarter of RAM in bytes>.
# Read by name: systemd prints the properties in its own order.
_repo_sessions_limit_ok() {
    local _key _value _max="" _swap="" _policy="" _off
    while IFS='=' read -r _key _value; do
        case "${_key}" in
            MemoryMax) _max="${_value}" ;;
            MemorySwapMax) _swap="${_value}" ;;
            OOMPolicy) _policy="${_value}" ;;
        esac
    done <<< "$1"
    [[ "${_policy}" == "continue" && "${_swap}" == "8589934592" && "${_max}" =~ ^[0-9]+$ ]] || return 1
    # Within 1%: systemd rounds the percentage to whole pages.
    _off=$((_max - $2))
    ((${_off#-} * 100 <= $2))
}

# Warns about running tmux scopes without the limit, and about sessions while there
# is no scope at all. Not standalone: like the Rex arm it reads _systemctl, _tmux, _backend and
# _dirs of _doctor_check_repo_sessions and updates _issues through dynamic scope.
_doctor_repo_sessions_scopes() {
    local _list _unit _rest _props _quarter _dir _wrong="" _found=0
    _quarter="$(_repo_sessions_quarter_ram)" || _quarter=0
    _list="$("${_systemctl}" --user list-units --type=scope --state=running --plain --no-legend 'tmux-spawn-*.scope' 2> /dev/null)" || {
        doctor_warn "repo-sessions" "cannot list tmux scopes — run: systemctl --user list-units --type=scope"
        _issues=$((_issues + 1))
        return 0
    }
    while read -r _unit _rest; do
        [[ -n "${_unit}" ]] || continue
        if _props="$("${_systemctl}" --user show "${_unit}" -p ActiveState -p MemoryMax -p MemorySwapMax -p OOMPolicy 2> /dev/null)"; then
            # A scope that ended after the listing has no limit to judge.
            [[ $'\n'"${_props}"$'\n' == *$'\nActiveState=active\n'* ]] || continue
        fi
        _found=1
        _repo_sessions_limit_ok "${_props}" "${_quarter}" || _wrong="${_wrong:+${_wrong}, }${_unit}"
    done <<< "${_list}"
    if [[ -n "${_wrong}" ]]; then
        doctor_warn "repo-sessions" "memory limit wrong on: ${_wrong} — run: ./setup_env.sh -t setup_user"
        _issues=$((_issues + 1))
    fi
    # Only tmux makes these scopes, so a Rex host has none to miss.
    [[ "${_found}" -eq 0 && "${_backend}" == "tmux" ]] || return 0
    for _dir in "${_dirs[@]}"; do
        "${_tmux}" has-session -t "=${_dir##*/}" 2> /dev/null || continue
        doctor_warn "repo-sessions" "no tmux-spawn scope found, so no session has a memory limit"
        _issues=$((_issues + 1))
        return 0
    done
}

# Memory arm of the doctor check, on either backend. Dynamic scope as above.
_doctor_repo_sessions_memory_arm() {
    _doctor_repo_sessions_scopes
    [[ "$("${_systemctl}" is-active systemd-oomd 2> /dev/null)" == "active" ]] || return 0
    [[ "$(_repo_sessions_oomd_value "${_systemctl}")" == "auto" ]] && return 0
    doctor_warn "repo-sessions" "systemd-oomd can end whole sessions — run: ./setup_env.sh -t setup_user"
    _issues=$((_issues + 1))
}

_doctor_check_repo_sessions() {
    local _entry _dir _name _missing="" _issues=0 _backend _pids _n _pid _cg
    local _notlive="" _dups="" _outside="" _seen=" " _dupnames=" " _host
    local _systemctl="${_SYSTEMCTL_BIN:-systemctl}" _loginctl="${_LOGINCTL_BIN:-loginctl}"
    local _tmux="${_TMUX_BIN:-tmux}"
    local -a _dirs
    # Hosts without an entry have no sessions by design: silent, not PASS.
    _entry="$(_repo_sessions_entry)" || {
        printf '\nRepo sessions:\n'
        doctor_fail "repo-sessions" "cannot read the session list $(_repo_sessions_list)"
        return 0
    }
    [[ -n "${_entry}" ]] || return 0
    # setup_env.sh sources lib/claude_live.sh from the running tree; never load a second copy.
    if ! declare -F claude_live_pids > /dev/null; then
        printf '\nRepo sessions:\n'
        doctor_fail "repo-sessions" "claude_live_pids is not loaded — reload lib/claude_live.sh via setup_env.sh"
        return 0
    fi
    _backend="$(_repo_sessions_backend)"

    printf '\nRepo sessions:\n'

    # Anything but a positive Linger=yes (including an unreadable state) is a FAIL.
    if [[ "$("${_loginctl}" show-user "${USER}" -p Linger 2> /dev/null)" != "Linger=yes" ]]; then
        doctor_fail "repo-sessions" "linger is off — run: sudo loginctl enable-linger \"\$USER\""
        _issues=$((_issues + 1))
    fi
    # Keyed on the word, not the exit code: `enabled-runtime` exits 0 but is not
    # persistent, and a linked, not-yet-enabled unit prints `linked` with rc 1.
    if [[ "$("${_systemctl}" --user is-enabled repo-sessions.service 2> /dev/null)" != "enabled" ]]; then
        doctor_fail "repo-sessions" "unit not enabled — run: ./setup_env.sh -t setup_user"
        _issues=$((_issues + 1))
    fi
    if [[ "$("${_systemctl}" --user is-failed repo-sessions.service 2> /dev/null)" == "failed" ]]; then
        doctor_fail "repo-sessions" \
            "unit failed — run: systemctl --user restart repo-sessions.service"
        _issues=$((_issues + 1))
    fi

    read -ra _dirs <<< "${_entry}"
    _host="${_REPO_SESSION_HOST:-$(hostname -s)}"
    # Two dirs with one basename share a session name; report it once and do not count
    # their Claudes as duplicates of each other.
    for _dir in "${_dirs[@]}"; do
        _name="${_dir##*/}"
        if [[ "${_seen}" == *" ${_name} "* ]]; then
            if [[ "${_dupnames}" != *" ${_name} "* ]]; then
                _dupnames="${_dupnames}${_name} "
                doctor_warn "repo-sessions" "duplicate session name ${_name} in REPO_SESSIONS for ${_host}"
                _issues=$((_issues + 1))
            fi
        else
            _seen="${_seen}${_name} "
        fi
    done
    _seen=" "
    for _dir in "${_dirs[@]}"; do
        _name="${_dir##*/}"
        [[ "${_seen}" == *" ${_name} "* ]] && continue
        _seen="${_seen}${_name} "
        _pids="$(claude_live_pids "${_name}" "${PERSONAL_GITREPOS}/${_dir}")"
        if [[ -z "${_pids}" ]]; then
            _notlive="${_notlive:+${_notlive}, }${_name}"
            continue
        fi
        _n="$(printf '%s\n' "${_pids}" | grep -c .)"
        [[ "${_n}" -ge 2 && "${_dupnames}" != *" ${_name} "* ]] && _dups="${_dups:+${_dups}, }${_name}"
        while IFS=$'\t' read -r _pid _cg; do
            [[ "${_cg}" == */rex.service/* ]] \
                || _outside="${_outside}${_name}"$'\t'"${_pid}"$'\n'
        done <<< "${_pids}"
    done
    if [[ -n "${_dups}" ]]; then
        doctor_warn "repo-sessions" "more than one live Claude for: ${_dups}"
        _issues=$((_issues + 1))
    fi

    case "${_backend}" in
        rex)
            _doctor_repo_sessions_rex_arm
            ;;
        tmux)
            for _dir in "${_dirs[@]}"; do
                _name="${_dir##*/}"
                "${_tmux}" has-session -t "=${_name}" 2> /dev/null \
                    || _missing="${_missing:+${_missing}, }${_name}"
            done
            if [[ -n "${_missing}" ]]; then
                doctor_warn "repo-sessions" \
                    "no tmux session for: ${_missing} — run: repo-session --detached --all"
                _issues=$((_issues + 1))
            fi
            ;;
        *)
            doctor_fail "repo-sessions" "unknown backend '${_backend}' — expected tmux or rex"
            _issues=$((_issues + 1))
            ;;
    esac
    _doctor_repo_sessions_memory_arm

    [[ "${_issues}" -eq 0 ]] && doctor_pass "repo-sessions: unit enabled, sessions present"
    return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
