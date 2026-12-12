#!/usr/bin/env bash
# Renders ~/.ssh/authorized_keys from the key registry (keys/ssh/) on machines
# whose sshd is already enabled. Trusts exactly the `fleet` keys plus the two
# legacy shared keys while their registry files exist. Never enables sshd, never
# touches a private key. A removal needs AUTHKEYS_PRUNE; without it nothing is
# written and the return code is 2.

# _authkeys_mode <path>: octal permission bits (GNU stat first, BSD fallback).
_authkeys_mode() {
    stat -c '%a' "$1" 2> /dev/null || stat -f '%OLp' "$1"
}

# _authkeys_sshd_enabled: rc 0 when sshd is enabled by this platform's init.
_authkeys_sshd_enabled() {
    local _systemctl="${_SYSTEMCTL_BIN:-systemctl}"
    local _launchctl="${_SSHD_LAUNCHCTL_BIN:-launchctl}"
    if [[ -n "${LINUX:-}" ]]; then
        "${_systemctl}" is-enabled ssh.service > /dev/null 2>&1 && return 0
        "${_systemctl}" is-enabled ssh.socket > /dev/null 2>&1 && return 0
        return 1
    fi
    if [[ -n "${MACOS:-}" ]]; then
        "${_launchctl}" print system/com.openssh.sshd > /dev/null 2>&1
        return $?
    fi
    return 1
}

# _authkeys_fingerprint <key-line>: prints the SHA256 fingerprint of a one-line key.
_authkeys_fingerprint() {
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}" _tmp _out
    _tmp="$(mktemp "${TMPDIR:-/tmp}/authkeys-fp.XXXXXX")" || return 1
    printf '%s\n' "$1" > "${_tmp}" || {
        rm -f "${_tmp}"
        return 1
    }
    _out="$("${_keygen}" -lf "${_tmp}" < /dev/null 2> /dev/null)"
    rm -f "${_tmp}"
    [[ -n "${_out}" ]] || return 1
    awk '{print $2}' <<< "${_out}"
    return 0
}

# _authkeys_normalise <authorized_keys-line>: prints "<type> <body> <comment>"
# with any leading options dropped; prints nothing for blanks and comments.
_authkeys_normalise() {
    awk '
        /^[[:space:]]*(#|$)/ { exit }
        {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^(ssh-|ecdsa-|sk-)/ && (i + 1) <= NF) {
                    out = $i " " $(i + 1)
                    for (j = i + 2; j <= NF; j++) out = out " " $j
                    print out
                    exit
                }
            }
        }' <<< "$1"
}

# _authkeys_render_lines: prints one line per render source, sorted by file name.
_authkeys_render_lines() {
    local _registry="${_SSH_KEYS_REGISTRY:-${DOTFILES_REPO_ROOT}/keys/ssh}"
    local _file _line
    while IFS= read -r _file; do
        [[ -f "${_file}" ]] || continue
        _line=""
        IFS= read -r _line < "${_file}"
        [[ -n "${_line}" ]] || continue
        printf '%s\n' "${_line}"
    done < <(
        printf '%s\n' "${_registry}"/*.fleet.pub \
            "${_registry}/legacy-shared.home.pub" \
            "${_registry}/legacy-shared.fleet-ed25519.pub" | LC_ALL=C sort -u
    )
    return 0
}

# _authkeys_report <sign> <key-list>: prints "<sign> <fingerprint> <comment>" per line.
_authkeys_report() {
    local _sign="$1" _line _fp
    while IFS= read -r _line; do
        [[ -n "${_line}" ]] || continue
        _fp="$(_authkeys_fingerprint "${_line}")" || _fp="(unreadable)"
        printf '%s %s %s\n' "${_sign}" "${_fp}" "$(cut -d' ' -f3- <<< "${_line}")"
    done <<< "$2"
    return 0
}

# run_authorized_keys: rc 0 done or skipped, 1 refused or failed, 2 removal needs
# AUTHKEYS_PRUNE.
run_authorized_keys() {
    local _dir="${_AUTHKEYS_SSH_DIR:-${HOME}/.ssh}"
    local _path="${_dir}/authorized_keys"
    local _rendered _current="" _line _norm _added="" _removed="" _stamp _tmp

    if [[ -z "${PROFILE:-}" || "${PROFILE}" == "unknown" ]]; then
        log_warn "$(_ssh_keys_host) is not a dotfiles-owned machine (PROFILE=unknown); authorized_keys left unchanged"
        return 0
    fi
    if ! _authkeys_sshd_enabled; then
        log_info "sshd not enabled; authorized_keys left unchanged"
        return 0
    fi

    _rendered="$(_authkeys_render_lines)"
    if [[ -z "${_rendered}" ]]; then
        log_error "no keys in the registry; refusing to write an empty authorized_keys"
        return 1
    fi

    if [[ -e "${_path}" ]]; then
        while IFS= read -r _line; do
            _norm="$(_authkeys_normalise "${_line}")"
            [[ -n "${_norm}" ]] && _current+="${_norm}"$'\n'
        done < "${_path}"
        _current="${_current%$'\n'}"
    fi

    # Compare on "<type> <body>" only; the comment is display text.
    local _rkeys _ckeys
    _rkeys="$(awk '{print $1, $2}' <<< "${_rendered}")"
    _ckeys="$(awk '{print $1, $2}' <<< "${_current}")"
    while IFS= read -r _line; do
        [[ -n "${_line}" ]] || continue
        grep -qxF -- "$(awk '{print $1, $2}' <<< "${_line}")" <<< "${_ckeys}" || _added+="${_line}"$'\n'
    done <<< "${_rendered}"
    while IFS= read -r _line; do
        [[ -n "${_line}" ]] || continue
        grep -qxF -- "$(awk '{print $1, $2}' <<< "${_line}")" <<< "${_rkeys}" || _removed+="${_line}"$'\n'
    done <<< "${_current}"
    _added="${_added%$'\n'}"
    _removed="${_removed%$'\n'}"

    [[ -n "${_added}" ]] && _authkeys_report "+" "${_added}"
    [[ -n "${_removed}" ]] && _authkeys_report "-" "${_removed}"

    if [[ -n "${_removed}" && -z "${AUTHKEYS_PRUNE:-}" ]]; then
        printf 're-run with --prune to remove the keys marked -\n'
        return 2
    fi

    if [[ -f "${_path}" && ! -L "${_path}" && "$(_authkeys_mode "${_path}")" == "600" \
        && "$(cat "${_path}")" == "${_rendered}" ]]; then
        log_info "authorized_keys unchanged"
        return 0
    fi

    mkdir -p "${_dir}" || {
        log_error "cannot create ${_dir}"
        return 1
    }
    chmod 700 "${_dir}" || {
        log_error "cannot chmod ${_dir}"
        return 1
    }
    if [[ -e "${_path}" ]]; then
        _stamp="$(date -u +%Y%m%dT%H%M%SZ)"
        cp "${_path}" "${_path}.bak-${_stamp}" || {
            log_error "cannot back up ${_path}"
            return 1
        }
    fi
    _tmp="$(mktemp "${_dir}/.authorized_keys.XXXXXX")" || {
        log_error "cannot create a temp file in ${_dir}"
        return 1
    }
    if ! { printf '%s\n' "${_rendered}" > "${_tmp}" && chmod 600 "${_tmp}"; }; then
        rm -f "${_tmp}"
        log_error "cannot write ${_tmp}"
        return 1
    fi
    if [[ -L "${_path}" ]]; then
        rm -f "${_path}" || {
            rm -f "${_tmp}"
            log_error "cannot remove the symlink ${_path}"
            return 1
        }
    fi
    if ! mv -f "${_tmp}" "${_path}"; then
        rm -f "${_tmp}"
        log_error "cannot move the new authorized_keys into place"
        return 1
    fi
    log_info "authorized_keys written (${_path})"
    return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
