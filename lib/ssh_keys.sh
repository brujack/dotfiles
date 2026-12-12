#!/usr/bin/env bash
# Per-machine SSH keys for `-t ssh-keys`: inventory, .pub repair, RSA-4096 key
# generation for the github and fleet purposes, registry copy, gh registration.
#
# Never copies, prints, commits or sends a private key. Never touches the agent
# beyond `ssh-add -l`. Never revokes or removes a legacy key. Never commits: it
# prints the `git add` line for the operator.

# Host name used in comments and registry names: `hostname -s` less a trailing -1
# (the wireless-interface name of the same machine).
_ssh_keys_host() {
    local _host="${_SSH_KEYS_HOST:-$(hostname -s)}"
    printf '%s' "${_host%-1}"
    return 0
}

# _ssh_keys_derive_pub <private-key>: prints "<type> <base64>" derived from the
# private key; rc 1 when it cannot be derived (passphrase-protected or unreadable).
_ssh_keys_derive_pub() {
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}"
    local _out
    _out="$("${_keygen}" -y -P '' -f "$1" < /dev/null 2> /dev/null)" || return 1
    [[ -n "${_out}" ]] || return 1
    printf '%s' "${_out}"
    return 0
}

# _ssh_keys_inventory <dir>: prints one block per private key and appends the
# names of keys whose .pub disagrees with the private key to the global array
# _SSH_KEYS_MISMATCHED. Writes nothing to disk.
_ssh_keys_inventory() {
    local _dir="$1" _file _name _first _derived _type _have _want
    local _add="${_SSH_ADD_BIN:-ssh-add}" _agent
    _SSH_KEYS_MISMATCHED=()
    for _file in "${_dir}"/*; do
        [[ -f "${_file}" ]] || continue
        _first=""
        IFS= read -r _first < "${_file}" 2> /dev/null
        [[ "${_first}" =~ ^-----BEGIN\ .*PRIVATE\ KEY-----$ ]] || continue
        _name="$(basename "${_file}")"
        if _derived="$(_ssh_keys_derive_pub "${_file}")"; then
            _type="${_derived%% *}"
            if [[ ! -f "${_file}.pub" ]]; then
                _have="missing"
            else
                _want="$(awk '{print $1, $2; exit}' "${_file}.pub")"
                if [[ "${_want}" == "$(awk '{print $1, $2}' <<< "${_derived}")" ]]; then
                    _have="match"
                else
                    _have="mismatch"
                    _SSH_KEYS_MISMATCHED+=("${_name}")
                fi
            fi
        else
            _type="passphrase: skipped"
            if [[ -f "${_file}.pub" ]]; then _have="unchecked"; else _have="missing"; fi
        fi
        printf '%s  %s  pub: %s\n' "${_name}" "${_type}" "${_have}"
    done
    if command -v "${_add}" > /dev/null 2>&1 \
        && _agent="$("${_add}" -l 2> /dev/null)" && [[ -n "${_agent}" ]]; then
        printf '%s\n' "${_agent}"
    else
        printf 'agent: none\n'
    fi
    return 0
}

# _ssh_keys_repair_pub <dir> <name>: back up a mismatched .pub, write the one
# derived from the private key.
_ssh_keys_repair_pub() {
    local _dir="$1" _name="$2" _derived _stamp
    _derived="$(_ssh_keys_derive_pub "${_dir}/${_name}")" || return 1
    _stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    mv "${_dir}/${_name}.pub" "${_dir}/${_name}.pub.bak-${_stamp}" || return 1
    printf '%s\n' "${_derived}" > "${_dir}/${_name}.pub" || return 1
    log_info "Repaired ${_name}.pub (old copy: ${_name}.pub.bak-${_stamp})"
    return 0
}

# _ssh_keys_generate <dir> <purpose> <host> <date>: rc 0 generated, 3 skipped
# because the key exists, 1 failure.
_ssh_keys_generate() {
    local _dir="$1" _purpose="$2" _host="$3" _date="$4"
    local _key="${_dir}/${_purpose}_rsa"
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}"
    local _registry="${_SSH_KEYS_REGISTRY:-${DOTFILES_REPO_ROOT}/keys/ssh}"
    if [[ -e "${_key}" ]]; then
        log_info "${_purpose}_rsa exists, left unchanged"
        return 3
    fi
    "${_keygen}" -q -t rsa -b 4096 -N '' -f "${_key}" \
        -C "bruce@${_host} ${_purpose} ${_date}" < /dev/null || {
        log_error "ssh-keygen failed for ${_purpose}_rsa"
        return 1
    }
    chmod 600 "${_key}" || return 1
    mkdir -p "${_registry}" || return 1
    cp "${_key}.pub" "${_registry}/${_host}.${_purpose}.pub" || return 1
    log_info "Generated ${_purpose}_rsa (RSA 4096)"
    printf 'git -C %s add keys/ssh/%s.%s.pub\n' \
        "${DOTFILES_REPO_ROOT}" "${_host}" "${_purpose}"
    return 0
}

# _ssh_keys_register_github <pub> <host> <date>: rc 0 registered or fallback
# printed, 2 when `gh ssh-key add` failed.
_ssh_keys_register_github() {
    local _pub="$1" _host="$2" _date="$3"
    local _gh="${_GH_BIN:-gh}" _status=""
    if command -v "${_gh}" > /dev/null 2>&1; then
        _status="$("${_gh}" auth status 2>&1 < /dev/null)"
    fi
    if [[ "${_status}" == *admin:public_key* ]]; then
        if ! "${_gh}" ssh-key add "${_pub}" --title "${_host} ${_date}" < /dev/null; then
            log_warn "gh ssh-key add failed; add ${_pub} at https://github.com/settings/ssh/new"
            return 2
        fi
        log_info "Registered github key with gh"
        return 0
    fi
    printf 'gh auth login -s admin:public_key\n'
    printf 'then re-run, or add %s at https://github.com/settings/ssh/new\n' "${_pub}"
    return 0
}

run_ssh_keys() {
    local _dir="${_SSH_KEYS_HOME:-${HOME}/.ssh}"
    local _host _date _name _purpose _rc _final=0 _github_new=""
    _host="$(_ssh_keys_host)"
    _date="$(date -u +%Y-%m-%d)"
    if [[ ! -d "${_dir}" ]]; then
        mkdir -p "${_dir}" || return 1
        chmod 700 "${_dir}" || return 1
    fi

    _ssh_keys_inventory "${_dir}" || return 1
    for _name in "${_SSH_KEYS_MISMATCHED[@]}"; do
        _ssh_keys_repair_pub "${_dir}" "${_name}" || return 1
    done

    for _purpose in github fleet; do
        _ssh_keys_generate "${_dir}" "${_purpose}" "${_host}" "${_date}"
        _rc=$?
        case "${_rc}" in
            0) [[ "${_purpose}" == github ]] && _github_new=1 ;;
            3) ;;
            *) return 1 ;;
        esac
    done

    if [[ -n "${_github_new}" ]]; then
        _ssh_keys_register_github "${_dir}/github_rsa.pub" "${_host}" "${_date}" || _final=$?
    fi
    return "${_final}"
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
