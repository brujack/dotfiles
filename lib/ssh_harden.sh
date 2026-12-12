#!/usr/bin/env bash
# `-t ssh-harden --stage keys|pin|users`: move sshd to an RSA-4096 host key and a
# post-quantum-only key exchange, in three separately reversible stages.
#
#   keys   replace a host key below 4096 bits (old pair kept as .bak-<UTC>)
#   pin    write the sshd drop-in; refused until every name this machine answers
#          to is in known_hosts_fleet on the fleet ref, so no client is locked out
#   users  also restrict accepted user-key algorithms; refused while legacy
#          shared keys exist (phase 5)
#
# Every write under /etc/ssh goes through sudo. Linux reloads with
# `try-reload-or-restart ssh.service`; macOS never reloads (sshd is socket
# activated and each connection re-reads its config). Nothing here writes
# PasswordAuthentication or KbdInteractiveAuthentication.

readonly _SSH_HARDEN_DOMAIN="home.conecrazy.ca"
readonly _SSH_HARDEN_MIN_BITS=4096

# _harden_rsa_bits <pubkey>: prints the bit length, nothing when missing/unreadable.
_harden_rsa_bits() {
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}"
    local _out
    [[ -f "$1" ]] || return 0
    _out="$("${_keygen}" -lf "$1" < /dev/null 2> /dev/null)" || return 0
    printf '%s' "${_out%% *}"
    return 0
}

# _harden_reload: Linux reloads ssh.service in place; macOS has nothing to reload.
_harden_reload() {
    if [[ -n "${LINUX:-}" ]]; then
        sudo "${_SYSTEMCTL_BIN:-systemctl}" try-reload-or-restart ssh.service || return 1
    fi
    return 0
}

# _harden_config_names <host>: HostName/HostKeyAlias values of the ssh config
# blocks whose first host pattern is <host>, <host>.<domain> or <host>-home.
_harden_config_names() {
    local _config="$1" _host="$2"
    [[ -f "${_config}" ]] || return 0
    awk -v h="${_host}" -v d="${_SSH_HARDEN_DOMAIN}" '
        {
            key = tolower($1)
            if (key == "host") { first = $2; inblock = 1 }
            else if (key == "match" && tolower($2) == "host") { first = $3; inblock = 1 }
            else if (key == "match") { inblock = 0; next }
            else if (inblock && (key == "hostname" || key == "hostkeyalias")) {
                if (first == h || first == h "." d || first == h "-home") print $2
            }
        }
    ' "${_config}"
    return 0
}

# _harden_fleet_check <pubkey>: every name this machine answers to must have its
# RSA host key in known_hosts_fleet on the fleet ref. rc 0 when all do.
_harden_fleet_check() {
    local _pub="$1"
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}"
    local _repo _ref _config _host
    _repo="$(_bats_seam "${_SSH_HARDEN_REPO:-}" "${DOTFILES_REPO_ROOT}")"
    _ref="$(_bats_seam "${_SSH_HARDEN_FLEET_REF:-}" origin/master)"
    _config="$(_bats_seam "${_SSH_HARDEN_CONFIG:-}" "${DOTFILES_REPO_ROOT}/.ssh/config")"
    _host="$(_ssh_keys_host)"

    local _ptype _pbody _prest
    read -r _ptype _pbody _prest < "${_pub}" || {
        log_error "ssh-harden: cannot read ${_pub}"
        return 1
    }

    (
        _tmp="$(mktemp -d)" || exit 1
        trap 'rm -rf "${_tmp}"' EXIT
        if ! env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
            git -C "${_repo}" show "${_ref}:.ssh/known_hosts_fleet" > "${_tmp}/kh" 2> /dev/null; then
            log_error "ssh-harden: run git fetch, then re-run; known_hosts_fleet is not on ${_ref}"
            exit 1
        fi
        _names="$(
            printf '%s\n%s\n' "${_host}" "${_host}.${_SSH_HARDEN_DOMAIN}"
            _harden_config_names "${_config}" "${_host}"
        )"
        _missing=""
        while IFS= read -r _name; do
            [[ -n "${_name}" ]] || continue
            _found=0
            while read -r _c1 _c2 _c3 _crest; do
                [[ "${_c1}" == \#* || -z "${_c1}" ]] && continue
                # ssh-keygen -F prints "<host> <type> <body>"
                if [[ "${_c2}" == "${_ptype}" && "${_c3}" == "${_pbody}" ]]; then
                    _found=1
                    break
                fi
            done < <("${_keygen}" -F "${_name}" -f "${_tmp}/kh" 2> /dev/null)
            [[ "${_found}" -eq 1 ]] || _missing="${_missing} ${_name}"
        done <<< "${_names}"
        if [[ -n "${_missing}" ]]; then
            log_error "ssh-harden: known_hosts_fleet on ${_ref} lacks this host key for:${_missing}"
            exit 1
        fi
        exit 0
    ) || return 1
    return 0
}

# _harden_sshd_check <hostkey>: sshd -t must pass and sshd -T must show exactly
# one hostkey line, equal to `hostkey <hostkey>`. Prints the reason on failure.
_harden_sshd_check() {
    local _key="$1"
    local _sshd="${_SSHD_BIN:-/usr/sbin/sshd}"
    local _out _line _count=0 _ok=0
    if ! sudo "${_sshd}" -t; then
        log_error "ssh-harden: sshd -t rejected the configuration"
        return 1
    fi
    if ! _out="$(sudo "${_sshd}" -T)"; then
        log_error "ssh-harden: sshd -T failed"
        return 1
    fi
    while IFS= read -r _line; do
        [[ "${_line}" == hostkey\ * ]] || continue
        _count=$((_count + 1))
        [[ "${_line}" == "hostkey ${_key}" ]] && _ok=1
    done <<< "${_out}"
    if [[ "${_count}" -ne 1 || "${_ok}" -ne 1 ]]; then
        log_error "ssh-harden: sshd -T lists ${_count} hostkey line(s), expected only ${_key}"
        return 1
    fi
    return 0
}

_harden_stage_keys() {
    local _key="$1" _bits _stamp _moved=()
    _bits="$(_harden_rsa_bits "${_key}.pub")"
    if [[ "${_bits:-0}" =~ ^[0-9]+$ && "${_bits:-0}" -ge "${_SSH_HARDEN_MIN_BITS}" ]]; then
        log_info "ssh-harden: host key is already ${_bits} bits"
        return 0
    fi
    _stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    local _f
    for _f in "${_key}" "${_key}.pub"; do
        [[ -e "${_f}" ]] || continue
        sudo mv "${_f}" "${_f}.bak-${_stamp}" || return 1
        _moved+=("${_f}")
    done
    if ! sudo "${_SSH_KEYGEN_BIN:-ssh-keygen}" -q -t rsa -b 4096 -N "" -f "${_key}"; then
        log_error "ssh-harden: ssh-keygen failed; restoring the old host key"
        for _f in "${_moved[@]}"; do
            sudo mv -f "${_f}.bak-${_stamp}" "${_f}" || log_error "ssh-harden: could not restore ${_f}"
        done
        return 1
    fi
    log_info "ssh-harden: generated a 4096-bit RSA host key (old pair kept as .bak-${_stamp})"
    _harden_reload || return 1
    return 0
}

_harden_stage_pin() {
    local _key="$1" _dropin="$2" _bits
    _bits="$(_harden_rsa_bits "${_key}.pub")"
    if ! [[ "${_bits:-0}" =~ ^[0-9]+$ ]] || [[ "${_bits:-0}" -lt "${_SSH_HARDEN_MIN_BITS}" ]]; then
        log_error "ssh-harden: host key is ${_bits:-missing} bits; run --stage keys first"
        return 1
    fi
    _harden_fleet_check "${_key}.pub" || return 1
    if ! printf '%s\n%s\n%s\n' \
        'KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*' \
        'HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256' \
        "HostKey ${_key}" | sudo tee "${_dropin}" > /dev/null; then
        log_error "ssh-harden: could not write ${_dropin}"
        sudo rm -f "${_dropin}"
        return 1
    fi
    if ! _harden_sshd_check "${_key}"; then
        sudo rm -f "${_dropin}"
        log_error "ssh-harden: removed ${_dropin}"
        return 1
    fi
    _harden_reload || return 1
    log_info "ssh-harden: pin written to ${_dropin}"
    return 0
}

_harden_stage_users() {
    local _key="$1" _dropin="$2" _line='PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256'
    local _registry="${_SSH_KEYS_REGISTRY:-${DOTFILES_REPO_ROOT}/keys/ssh}"
    local _legacy _saved
    if [[ ! -f "${_dropin}" ]]; then
        log_error "ssh-harden: ${_dropin} is missing; run --stage pin first"
        return 1
    fi
    for _legacy in "${_registry}"/legacy-shared.*; do
        if [[ -e "${_legacy}" ]]; then
            log_error "ssh-harden: legacy shared keys still in the registry (${_legacy##*/}); retire them in phase 5 first"
            return 1
        fi
    done
    _saved="$(mktemp)" || return 1
    if ! cp "${_dropin}" "${_saved}"; then
        rm -f "${_saved}"
        return 1
    fi
    if ! printf '%s\n' "${_line}" | sudo tee -a "${_dropin}" > /dev/null \
        || ! _harden_sshd_check "${_key}"; then
        log_error "ssh-harden: restoring ${_dropin}; the pin stays in force"
        cat "${_saved}" | sudo tee "${_dropin}" > /dev/null || log_error "ssh-harden: could not restore ${_dropin}"
        rm -f "${_saved}"
        return 1
    fi
    rm -f "${_saved}"
    _harden_reload || return 1
    log_info "ssh-harden: user key algorithms restricted"
    return 0
}

run_ssh_harden() {
    local _stage="${SSH_HARDEN_STAGE:-}"
    case "${_stage}" in
        keys | pin | users) ;;
        *)
            log_error "ssh-harden: --stage must be keys, pin or users (got '${_stage}')"
            return 1
            ;;
    esac
    if [[ -z "${LINUX:-}" && -z "${MACOS:-}" ]]; then
        log_error "ssh-harden: supported on Linux and macOS only"
        return 1
    fi
    if [[ -z "${PROFILE:-}" || "${PROFILE}" == "unknown" ]]; then
        log_error "ssh-harden: refusing on host '$(_ssh_keys_host)' (unknown profile; not a dotfiles-owned machine)"
        return 1
    fi
    local _etc="${_SSH_HARDEN_ETC:-/etc/ssh}"
    local _key="${_etc}/ssh_host_rsa_key"
    local _dropin="${_etc}/sshd_config.d/10-dotfiles-pq.conf"
    case "${_stage}" in
        keys) _harden_stage_keys "${_key}" ;;
        pin) _harden_stage_pin "${_key}" "${_dropin}" ;;
        users) _harden_stage_users "${_key}" "${_dropin}" ;;
    esac
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
