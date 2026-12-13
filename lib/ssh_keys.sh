#!/usr/bin/env bash
# Per-machine SSH keys for `-t ssh-keys`: inventory, .pub repair, RSA-4096 key
# generation for the github and fleet purposes, registry copy, gh registration.
#
# Never copies, prints, commits or sends a private key. Never touches the agent
# beyond `ssh-add -l`. Never revokes or removes a legacy key. Never commits: it
# prints the `git add` line for the operator.

# Host name used in comments and registry names: fleet_registry_name
# (lib/fleet_host_name.sh), shared with bin/ssh-crypto-audit so the two agree.
_ssh_keys_host() {
    local _host="${_SSH_KEYS_HOST:-$(hostname -s)}"
    printf '%s' "$(fleet_registry_name "${_host}" "${DOTFILES_REPO_ROOT}/config/profiles.sh")"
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

# _ssh_keys_classify <private-key>: prints "passphrase" when the key is encrypted
# (ssh-keygen reports a passphrase problem, or a PEM header says ENCRYPTED),
# otherwise "unreadable" (corrupt, bad permissions, unsupported).
_ssh_keys_classify() {
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}" _err _head
    _err="$("${_keygen}" -y -P '' -f "$1" 2>&1 < /dev/null)"
    _head="$(head -n 3 "$1" 2> /dev/null)"
    if [[ "${_err}" == *passphrase* || "${_head}" == *ENCRYPTED* ]]; then
        printf 'passphrase'
    else
        printf 'unreadable'
    fi
    return 0
}

# _ssh_keys_inventory <dir>: prints one block per private key and resets the
# global array _SSH_KEYS_MISMATCHED to the names of keys whose .pub disagrees
# with the private key. Writes nothing to disk.
_ssh_keys_inventory() {
    local _dir="$1" _file _name _first _derived _type _have _want
    local _add="${_SSH_ADD_BIN:-ssh-add}" _agent
    _SSH_KEYS_MISMATCHED=()
    for _file in "${_dir}"/*; do
        [[ -f "${_file}" ]] || continue
        if [[ ! -r "${_file}" ]]; then
            # No header to read; a .pub beside it marks it a key.
            [[ -f "${_file}.pub" ]] \
                && printf '%s  unreadable  pub: unchecked\n' "$(basename "${_file}")"
            continue
        fi
        _first=""
        IFS= read -r _first < "${_file}"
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
            _type="$(_ssh_keys_classify "${_file}")"
            [[ "${_type}" == passphrase ]] && _type="passphrase: skipped"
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

# _ssh_keys_rotate_hint <host> <purpose>: the steps that clear a registry refusal.
_ssh_keys_rotate_hint() {
    # Only the github key is ever uploaded, so only its hint names GitHub.
    local _github=""
    [[ "$2" == "github" ]] && _github=", remove the old key from GitHub (gh ssh-key delete <id>)"
    printf 'to rotate: git -C %s rm keys/ssh/%s.%s.pub%s, then re-run' \
        "${DOTFILES_REPO_ROOT}" "$1" "$2" "${_github}"
    return 0
}

# _ssh_keys_registry_copy <key> <purpose> <host> <date>: write the public half
# derived from the private key (never the .pub file, which may be stale or
# forged) into the registry. A registry file whose type and key differ from the
# derived one is refused and never overwritten (rc 1); a comment-only difference
# is accepted; a missing file is written, repairing an earlier failed copy. A key
# that cannot be derived is skipped with a warning (rc 0).
_ssh_keys_registry_copy() {
    local _key="$1" _purpose="$2" _host="$3" _date="$4"
    local _registry="${_SSH_KEYS_REGISTRY:-${DOTFILES_REPO_ROOT}/keys/ssh}"
    local _dest="${_registry}/${_host}.${_purpose}.pub" _derived _have
    if ! _derived="$(_ssh_keys_derive_pub "${_key}")"; then
        log_warn "cannot derive a public key from ${_key}; registry copy skipped"
        return 0
    fi
    _derived="$(awk '{print $1, $2}' <<< "${_derived}")"
    if [[ -e "${_dest}" ]]; then
        _have="$(awk 'NR==1{print $1, $2}' "${_dest}")"
        if [[ "${_have}" == "${_derived}" ]]; then
            return 0
        fi
        log_error "${_dest} differs from ${_key}; not overwriting; $(_ssh_keys_rotate_hint "${_host}" "${_purpose}")"
        return 1
    fi
    mkdir -p "${_registry}" || return 1
    printf '%s bruce@%s %s %s\n' "${_derived}" "${_host}" "${_purpose}" "${_date}" > "${_dest}" || return 1
    printf 'git -C %s add keys/ssh/%s.%s.pub\n' \
        "${DOTFILES_REPO_ROOT}" "${_host}" "${_purpose}"
    return 0
}

# _ssh_keys_generate <dir> <purpose> <host> <date>: rc 0 generated, 3 existing
# key kept, 1 failure. Either way the registry copy is made or verified.
_ssh_keys_generate() {
    local _dir="$1" _purpose="$2" _host="$3" _date="$4"
    local _key="${_dir}/${_purpose}_rsa"
    local _keygen="${_SSH_KEYGEN_BIN:-ssh-keygen}"
    local _registry="${_SSH_KEYS_REGISTRY:-${DOTFILES_REPO_ROOT}/keys/ssh}"
    if [[ -e "${_key}" ]]; then
        log_info "${_purpose}_rsa exists, left unchanged"
        _ssh_keys_registry_copy "${_key}" "${_purpose}" "${_host}" "${_date}" || return 1
        return 3
    fi
    if [[ -e "${_registry}/${_host}.${_purpose}.pub" ]]; then
        log_error "${_registry}/${_host}.${_purpose}.pub already exists; not generating; $(_ssh_keys_rotate_hint "${_host}" "${_purpose}")"
        return 1
    fi
    "${_keygen}" -q -t rsa -b 4096 -N '' -f "${_key}" \
        -C "bruce@${_host} ${_purpose} ${_date}" < /dev/null || {
        log_error "ssh-keygen failed for ${_purpose}_rsa"
        return 1
    }
    chmod 600 "${_key}" || return 1
    log_info "Generated ${_purpose}_rsa (RSA 4096)"
    _ssh_keys_registry_copy "${_key}" "${_purpose}" "${_host}" "${_date}" || return 1
    return 0
}

# _ssh_keys_gh_lists <pub>: rc 0 when `gh ssh-key list` shows this key as an
# authentication key, 1 when it does not, 2 when the list itself failed. Non-TTY
# rows are TITLE<TAB>KEY<TAB>ADDED<TAB>ID<TAB>TYPE; the key is compared by its
# base64 body. An empty account (no rows) is "not listed".
_ssh_keys_gh_lists() {
    local _pub="$1" _gh="${_GH_BIN:-gh}" _list _body
    _list="$("${_gh}" ssh-key list 2> /dev/null < /dev/null)" || return 2
    _body="$(awk 'NR==1{print $2}' "${_pub}")"
    [[ -n "${_body}" ]] || return 1
    awk -F'\t' -v body="${_body}" '$5 == "authentication" { split($2, k, " "); if (k[2] == body) found = 1 } END { exit !found }' <<< "${_list}"
}

# _ssh_keys_verify_pub <pub>: rc 0 when the private key beside <pub> derives to
# the same type and body; otherwise warns and returns 1.
_ssh_keys_verify_pub() {
    local _pub="$1" _derived
    if ! _derived="$(_ssh_keys_derive_pub "${_pub%.pub}")" \
        || [[ "$(awk '{print $1, $2}' <<< "${_derived}")" != "$(awk 'NR==1{print $1, $2}' "${_pub}")" ]]; then
        log_warn "${_pub} cannot be verified against its private key; not uploading or suggesting it"
        return 1
    fi
    return 0
}

# _ssh_keys_github_hint <pub> [retry]: the one-time registration hint. With
# retry set (the key exists but a later step failed) it offers no manual add,
# since a key added by hand would be on GitHub but not in keys/ssh.
_ssh_keys_github_hint() {
    if [[ -n "${2:-}" ]]; then
        printf 'github_rsa was created but not registered; fix the error above, then re-run\n'
        printf 'the re-run registers it once gh has the scope: gh auth login -s admin:public_key\n'
        return 0
    fi
    printf 'gh auth login -s admin:public_key\n'
    printf 'then re-run, or add %s at https://github.com/settings/ssh/new\n' "$1"
    return 0
}

# _ssh_keys_register_github <pub> <host> <date> <new>: rc 0 registered, already
# listed, skipped or fallback printed; 2 when `gh ssh-key add` or `gh ssh-key
# list` failed, or when the key does not derive to its own .pub (checked before
# every upload and before the manual hint for a new key). An existing key
# (<new> empty) is added only when gh lists no authentication key with that body.
_ssh_keys_register_github() {
    local _pub="$1" _host="$2" _date="$3" _new="$4"
    local _gh="${_GH_BIN:-gh}" _status="" _rc
    if command -v "${_gh}" > /dev/null 2>&1; then
        _status="$("${_gh}" auth status 2>&1 < /dev/null)"
    fi
    # Verify before anything names the .pub: an upload, or the manual hint
    # for a new key. An existing key without scope prints nothing.
    if [[ -n "${_new}" || "${_status}" == *admin:public_key* ]]; then
        _ssh_keys_verify_pub "${_pub}" || return 2
    fi
    if [[ "${_status}" == *admin:public_key* ]]; then
        if [[ -z "${_new}" ]]; then
            _ssh_keys_gh_lists "${_pub}"
            _rc=$?
            case "${_rc}" in
                0) log_info "github key already registered with gh"; return 0 ;;
                1) ;;
                *) log_warn "gh ssh-key list failed; not adding ${_pub}"; return 2 ;;
            esac
        fi
        if ! "${_gh}" ssh-key add "${_pub}" --title "${_host} ${_date}" < /dev/null; then
            log_warn "gh ssh-key add failed; add ${_pub} at https://github.com/settings/ssh/new"
            return 2
        fi
        log_info "Registered github key with gh"
        return 0
    fi
    [[ -n "${_new}" ]] && _ssh_keys_github_hint "${_pub}"
    return 0
}

run_ssh_keys() {
    local _dir="${_SSH_KEYS_HOME:-${HOME}/.ssh}"
    local _host _date _name _purpose _rc _final=0 _github_new="" _existed
    _host="$(_ssh_keys_host)"
    _date="$(date -u +%Y-%m-%d)"
    mkdir -p "${_dir}" || return 1
    chmod 700 "${_dir}" || return 1

    _ssh_keys_inventory "${_dir}" || return 1
    for _name in "${_SSH_KEYS_MISMATCHED[@]}"; do
        _ssh_keys_repair_pub "${_dir}" "${_name}" || return 1
    done

    for _purpose in github fleet; do
        _existed=""
        [[ -e "${_dir}/${_purpose}_rsa" ]] && _existed=1
        _ssh_keys_generate "${_dir}" "${_purpose}" "${_host}" "${_date}"
        _rc=$?
        case "${_rc}" in
            0) [[ "${_purpose}" == github ]] && _github_new=1 ;;
            3) ;;
            *)
                # A github failure stops the run and never uploads: the
                # registry must hold every key GitHub holds. A key this run
                # created still gets its one-time hint, since the next run
                # sees an existing key and stays silent. A refused fleet key
                # lets a fully created github key register below.
                if [[ "${_purpose}" == github ]]; then
                    if [[ -z "${_existed}" && -f "${_dir}/github_rsa.pub" ]] \
                        && _ssh_keys_verify_pub "${_dir}/github_rsa.pub"; then
                        _ssh_keys_github_hint "${_dir}/github_rsa.pub" retry
                    fi
                    return 1
                fi
                _final=1
                ;;
        esac
    done

    if [[ -f "${_dir}/github_rsa.pub" ]]; then
        _ssh_keys_register_github "${_dir}/github_rsa.pub" "${_host}" "${_date}" "${_github_new}"
        _rc=$?
        [[ "${_final}" -eq 0 ]] && _final="${_rc}"
    fi
    return "${_final}"
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
