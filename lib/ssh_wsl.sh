#!/usr/bin/env bash
# cruncher's WSL distribution answers ssh on port 22 beside Windows OpenSSH on 2222
# (docs/superpowers/plans/2026-12-15-pq-ssh-pr4-cruncher.md). This writes the one sshd
# drop-in the WSL side needs: key-only login. It runs from setup_user on the
# wsl2_workstation profile only, and only where sshd is already enabled.
#
# Reuses lib/ssh_harden.sh (path/binary seams, reload, restore) and
# lib/ssh_authorized_keys.sh (_authkeys_sshd_enabled); setup_env.sh sources both first.
# A reload lost after a successful write is not retried on the next unchanged run; run
# `sudo systemctl try-reload-or-restart ssh.service` by hand.

# run_wsl_sshd_dropin: rc 0 written, unchanged or skipped; rc 1 failed (previous
# state restored when sshd -t rejected the new drop-in).
run_wsl_sshd_dropin() {
    [[ "${PROFILE:-}" == "wsl2_workstation" && -n "${LINUX:-}" ]] || return 0
    if ! _authkeys_sshd_enabled; then
        log_info "ssh: sshd is not enabled; not writing the WSL drop-in"
        return 0
    fi

    local _dropin _want _cur _saved=""
    _dropin="$(_harden_etc)/sshd_config.d/20-dotfiles-cruncher.conf"
    _want="$(mktemp "${TMPDIR:-/tmp}/wsl-dropin.XXXXXX")" || return 1
    printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' > "${_want}" || {
        rm -f "${_want}"
        return 1
    }

    if [[ -f "${_dropin}" ]]; then
        _cur="$(mktemp "${TMPDIR:-/tmp}/wsl-dropin.XXXXXX")" || {
            rm -f "${_want}"
            return 1
        }
        # shellcheck disable=SC2024 # the redirect writes our own mktemp copy as the invoking user; only cat needs root
        if sudo cat "${_dropin}" > "${_cur}" 2> /dev/null; then
            if cmp -s "${_cur}" "${_want}"; then
                rm -f "${_cur}" "${_want}"
                log_info "ssh: ${_dropin} unchanged"
                return 0
            fi
            _saved="${_cur}"
        else
            rm -f "${_cur}" "${_want}"
            log_error "ssh: could not read ${_dropin}"
            return 1
        fi
    fi

    local _ok=1
    # shellcheck disable=SC2024 # the redirect reads our own mktemp copy as the invoking user; only tee needs root
    sudo tee "${_dropin}" < "${_want}" > /dev/null \
        && sudo chmod 644 "${_dropin}" \
        && sudo "$(_harden_sshd_bin)" -t || _ok=0
    rm -f "${_want}"

    if [[ "${_ok}" -ne 1 ]]; then
        log_error "ssh: could not install or sshd rejected ${_dropin}; restoring the previous state"
        _harden_restore_or_warn "${_dropin}" "${_saved}"
        [[ -n "${_saved}" ]] && rm -f "${_saved}"
        return 1
    fi
    [[ -n "${_saved}" ]] && rm -f "${_saved}"
    _harden_reload || return 1
    log_info "ssh: wrote ${_dropin}"
    return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
