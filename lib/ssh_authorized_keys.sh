#!/usr/bin/env bash
# Renders ~/.ssh/authorized_keys from the key registry (keys/ssh/) on machines
# whose sshd is already enabled. Trusts exactly the `fleet` keys plus the two
# legacy shared keys while their registry files exist. Never enables sshd, never
# touches a private key. A removal needs AUTHKEYS_PRUNE; without it nothing is
# written and the return code is 2.

# _authkeys_mode <path>: octal permission bits of the file (a symlink is followed, so the
# caller must test -L itself); GNU stat first, BSD fallback.
_authkeys_mode() {
    stat -L -c '%a' "$1" 2> /dev/null || stat -L -f '%OLp' "$1"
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

# _authkeys_parse <line>: prints "<options><TAB><type> <body> <comment>" for a
# line holding a key token (options are whatever precedes the key type); prints
# nothing when the line has no recognisable key.
_authkeys_parse() {
    awk '
        {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^(ssh-|ecdsa-|sk-)/ && (i + 1) <= NF) {
                    opts = ""
                    for (j = 1; j < i; j++) opts = opts (j > 1 ? " " : "") $j
                    out = $i " " $(i + 1)
                    for (j = i + 2; j <= NF; j++) out = out " " $j
                    printf "%s\t%s\n", opts, out
                    exit
                }
            }
        }' <<< "$1"
}

# _authkeys_registry_lines: prints one "<type> <body> <comment>" line per render
# source, sorted by file name, first of any duplicate key winning. rc 1 (with a
# log_error naming the file) when a source's first line is not a key.
_authkeys_registry_lines() {
    local _registry="${_SSH_KEYS_REGISTRY:-${DOTFILES_REPO_ROOT}/keys/ssh}"
    local _file _line _key _parsed _seen=$'\n'
    while IFS= read -r _file; do
        [[ -f "${_file}" ]] || continue
        _line=""
        IFS= read -r _line < "${_file}" || [[ -n "${_line}" ]]
        _line="${_line%$'\r'}"
        if ! _authkeys_fingerprint "${_line}" > /dev/null; then
            log_error "registry file ${_file} does not start with a public key; nothing written"
            return 1
        fi
        _parsed="$(_authkeys_parse "${_line}")"
        if [[ -z "${_parsed}" || -n "${_parsed%%$'\t'*}" ]]; then
            log_error "registry file ${_file} holds options or no key on its first line; nothing written"
            return 1
        fi
        _key="$(awk '{print $1, $2}' <<< "${_line}")"
        case "${_seen}" in
            *$'\n'"${_key}"$'\n'*) continue ;;
        esac
        _seen+="${_key}"$'\n'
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

# _authkeys_audit <path> <rendered-lines>: reads the existing file and sets
#   _AK_CURRENT  "<type> <body>" per existing key line
#   _AK_LOST     report lines for everything the rewrite would not keep
#                byte-for-byte as a key line: keys not in the registry,
#                unparseable lines and lines whose options would be dropped.
# Blank and # comment lines are not keys and are never reported.
_authkeys_audit() {
    local _path="$1" _rendered="$2" _line _parsed _opts _rest _k _fp
    local _rkeys
    _AK_CURRENT=""
    _AK_LOST=""
    [[ -e "${_path}" ]] || return 0
    [[ -r "${_path}" ]] || {
        log_error "cannot read ${_path}; nothing written"
        return 1
    }
    _rkeys="$(awk '{print $1, $2}' <<< "${_rendered}")"
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
        _line="${_line%$'\r'}"
        [[ "${_line}" =~ ^[[:space:]]*(#|$) ]] && continue
        _parsed="$(_authkeys_parse "${_line}")"
        if [[ -z "${_parsed}" ]]; then
            _AK_LOST+="- unparseable: ${_line:0:60}"$'\n'
            continue
        fi
        _opts="${_parsed%%$'\t'*}"
        _rest="${_parsed#*$'\t'}"
        _k="$(awk '{print $1, $2}' <<< "${_rest}")"
        _AK_CURRENT+="${_k}"$'\n'
        _fp="$(_authkeys_fingerprint "${_rest}")" || _fp="(unreadable)"
        if ! grep -qxF -- "${_k}" <<< "${_rkeys}"; then
            _AK_LOST+="- ${_fp} $(cut -d' ' -f3- <<< "${_rest}")"$'\n'
        elif [[ -n "${_opts}" ]]; then
            _AK_LOST+="- ${_fp} $(cut -d' ' -f3- <<< "${_rest}") (options dropped: ${_opts})"$'\n'
        fi
    done < "${_path}"
    _AK_LOST="${_AK_LOST%$'\n'}"
    return 0
}

# _authkeys_write <dir> <path> <rendered>: backup, then atomic replace. rc 1 on failure.
_authkeys_write() {
    local _dir="$1" _path="$2" _rendered="$3" _bak _tmp
    if [[ ! -e "${_dir}" ]]; then
        mkdir -m 700 "${_dir}" || {
            log_error "cannot create ${_dir}"
            return 1
        }
    fi
    if [[ -e "${_path}" ]]; then
        _bak="${_path}.bak-$(date -u +%Y%m%dT%H%M%SZ)"
        if [[ -e "${_bak}" ]]; then
            _bak="$(mktemp "${_bak}.XXXXXX")" || {
                log_error "cannot create a backup name for ${_path}"
                return 1
            }
        fi
        cp "${_path}" "${_bak}" || {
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
    if [[ -L "${_path}" ]] && ! rm -f "${_path}"; then
        rm -f "${_tmp}"
        log_error "cannot remove the symlink ${_path}"
        return 1
    fi
    if ! mv -f "${_tmp}" "${_path}"; then
        rm -f "${_tmp}"
        log_error "cannot move the new authorized_keys into place"
        return 1
    fi
    return 0
}

# run_authorized_keys: rc 0 done or skipped, 1 refused or failed, 2 a removal needs
# AUTHKEYS_PRUNE=1. Nothing is dropped silently: any existing line that would not
# survive byte-for-byte as a key line is reported and gates on the prune flag.
run_authorized_keys() {
    local _dir="${_AUTHKEYS_SSH_DIR:-${HOME}/.ssh}"
    local _path="${_dir}/authorized_keys"
    local _rendered _line _added="" _mode
    local _AK_CURRENT _AK_LOST

    if [[ -z "${PROFILE:-}" || "${PROFILE}" == "unknown" ]]; then
        log_warn "$(_ssh_keys_host) is not a dotfiles-owned machine (PROFILE=unknown); authorized_keys left unchanged"
        return 0
    fi
    if ! _authkeys_sshd_enabled; then
        log_info "sshd not enabled; authorized_keys left unchanged"
        return 0
    fi

    _rendered="$(_authkeys_registry_lines)" || return 1
    if [[ -z "${_rendered}" ]]; then
        log_error "no keys in the registry; refusing to write an empty authorized_keys"
        return 1
    fi

    _authkeys_audit "${_path}" "${_rendered}" || return 1
    if [[ -d "${_dir}" ]] && _mode="$(_authkeys_mode "${_dir}")" && (( 8#${_mode} & 8#022 )); then
        log_warn "${_dir} is group or world writable (mode ${_mode}); sshd StrictModes will ignore authorized_keys"
    fi
    while IFS= read -r _line; do
        grep -qxF -- "$(awk '{print $1, $2}' <<< "${_line}")" <<< "${_AK_CURRENT}" \
            || _added+="${_line}"$'\n'
    done <<< "${_rendered}"
    _added="${_added%$'\n'}"
    [[ -n "${_added}" ]] && _authkeys_report "+" "${_added}"
    [[ -n "${_AK_LOST}" ]] && printf '%s\n' "${_AK_LOST}"

    if [[ -n "${_AK_LOST}" && "${AUTHKEYS_PRUNE:-}" != "1" ]]; then
        printf 're-run with --prune to remove the keys marked -\n'
        return 2
    fi

    if [[ -f "${_path}" && ! -L "${_path}" && "$(_authkeys_mode "${_path}")" == "600" ]] \
        && printf '%s\n' "${_rendered}" | cmp -s - "${_path}"; then
        log_info "authorized_keys unchanged"
        return 0
    fi

    _authkeys_write "${_dir}" "${_path}" "${_rendered}" || return 1
    log_info "authorized_keys written (${_path})"
    return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
