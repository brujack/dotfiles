#!/usr/bin/env bash

# Prerequisite check — runs only when executed directly (not sourced by tests)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  # Root check first: under sudo everything below would write root-owned files
  # into the operator's home. Steps that need root call sudo themselves.
  if [[ "$(id -u)" == "0" ]]; then
    printf "[ERROR] setup_env.sh must not run as root.\n" >&2
    printf "        Re-run it as your own user, without sudo; it calls sudo where needed.\n" >&2
    exit 1
  fi

  _OS="$(uname -s)"
  _BASH_MAJOR="${_OVERRIDE_BASH_MAJOR:-${BASH_VERSINFO[0]:-0}}"
  _REQUIRES_BREW_PREREQ=1

  # Allow workflows that can run before Homebrew exists.
  local_prev=""
  for _arg in "$@"; do
    if [[ "${local_prev}" == "-t" ]] && [[ "${_arg}" == "doctor" || "${_arg}" == "check-versions" ]]; then
      _REQUIRES_BREW_PREREQ=0
      break
    fi
    [[ "${_arg}" == "--brew-install" ]] && { _REQUIRES_BREW_PREREQ=0; break; }
    local_prev="${_arg}"
  done

  if [[ "${_BASH_MAJOR}" -lt 5 ]]; then
    printf "[ERROR] bash 5+ required (running bash %s).\n" "${BASH_VERSION}" >&2
    if [[ "${_OS}" == "Darwin" ]]; then
      printf "        On macOS, run first: ./scripts/bootstrap_mac.sh\n" >&2
    elif [[ "${_OS}" == "Linux" ]]; then
      printf "        On Linux, run first: ./scripts/bootstrap_linux.sh\n" >&2
    fi
    exit 1
  fi
  # Use env which (not command -v) so BATS mocks/tests can shadow PATH which.
  if [[ ${_REQUIRES_BREW_PREREQ} -eq 1 ]] && ! env which brew &>/dev/null; then
    printf "[ERROR] Homebrew not found.\n" >&2
    if [[ "${_OS}" == "Darwin" ]]; then
      printf "        On macOS, run first: ./scripts/bootstrap_mac.sh\n" >&2
    elif [[ "${_OS}" == "Linux" ]]; then
      printf "        On Linux, run first: ./scripts/bootstrap_linux.sh\n" >&2
    fi
    exit 1
  fi
  unset _OS _REQUIRES_BREW_PREREQ local_prev
fi

_SETUP_ENV_DIR="$(dirname "${BASH_SOURCE[0]}")"
source "${_SETUP_ENV_DIR}/lib/constants.sh"
source "${_SETUP_ENV_DIR}/lib/helpers.sh"
source "${_SETUP_ENV_DIR}/lib/detect_env.sh"
source "${_SETUP_ENV_DIR}/lib/macos.sh"
source "${_SETUP_ENV_DIR}/lib/linux_shared.sh"
source "${_SETUP_ENV_DIR}/lib/linux_ubuntu.sh"
source "${_SETUP_ENV_DIR}/lib/developer.sh"
source "${_SETUP_ENV_DIR}/lib/update_summary.sh"
source "${_SETUP_ENV_DIR}/lib/workflows.sh"
source "${_SETUP_ENV_DIR}/lib/git_sync.sh"
source "${_SETUP_ENV_DIR}/lib/legacy_rsync.sh"
source "${_SETUP_ENV_DIR}/lib/git_hooks.sh"
source "${_SETUP_ENV_DIR}/lib/launch_agents.sh"
source "${_SETUP_ENV_DIR}/lib/claude_live.sh"
source "${_SETUP_ENV_DIR}/lib/repo_sessions.sh"
source "${_SETUP_ENV_DIR}/lib/rex_config.sh"
source "${_SETUP_ENV_DIR}/lib/rex_restart.sh"
source "${_SETUP_ENV_DIR}/lib/fleet_host_name.sh"
source "${_SETUP_ENV_DIR}/lib/ssh_keys.sh"
source "${_SETUP_ENV_DIR}/lib/ssh_authorized_keys.sh"
source "${_SETUP_ENV_DIR}/lib/ssh_harden.sh"
source "${_SETUP_ENV_DIR}/lib/ssh_wsl.sh"
# Unset so no lib reuses it: its value depends on how the caller named this
# file ("." for ./setup_env.sh, absolute when tests source it by full path).
unset _SETUP_ENV_DIR

# Allow sourcing for unit testing without executing the main script body
[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0

[[ $# -eq 0 ]] && usage
process_args "$@"

if ! detect_env && [[ -z ${DOCTOR:-} && -z ${CHECK_VERSIONS:-} ]]; then
  exit 1
fi

# Machine-local overrides (git-ignored, sourced if present)
_LOCAL_CFG="$(dirname "${BASH_SOURCE[0]}")/config/local.sh"
# shellcheck disable=SC1090 # path is variable by design — machine-local file
[[ -f "${_LOCAL_CFG}" ]] && source "${_LOCAL_CFG}"
unset _LOCAL_CFG

[[ -n ${DOCTOR:-} ]] && { run_doctor; exit $?; }
[[ -n ${CHECK_VERSIONS:-} ]] && { run_check_versions; exit $?; }

# Fail-fast strict runner: exit immediately on the first failed selected step.
# NOTE: run_update returns non-zero for THREE different situations, and only the
# first leaves any evidence behind:
#   1. It ran every section and some recorded FAIL — summary, log line and ledger
#      entry are all written.
#   2. Its `_dotfiles_run_tmpdir_setup || return 1` failed and it aborted before
#      any section ran — nothing recorded anywhere.
#   3. _agent_run_allowed refused it: Claude Code started the shell and gave no
#      reason — said on stderr only.
# A wrapper or cron job that sees a non-zero exit and finds no log line is in case
# 2 or 3, not case 1.
# _run_or_exit (lib/workflows.sh) records a failed ledger entry for the other
# run functions; run_update is left to its own summary.
[[ -n ${SETUP_BREW:-} ]] && _run_or_exit run_brew_install
[[ -n ${SETUP_MAS:-} ]]  && _run_or_exit run_mas_install
[[ -n ${SETUP_BREW:-} || -n ${SETUP_MAS:-} ]] && exit 0

[[ -n ${SETUP_USER:-} || -n ${SETUP:-} ]] && _run_or_exit run_setup_user
[[ -n ${SETUP:-} || -n ${DEVELOPER:-} ]] && _run_or_exit run_setup_or_developer
[[ -n ${DEVELOPER:-} || -n ${ANSIBLE:-} ]] && _run_or_exit run_developer_or_ansible
[[ -n ${UPDATE:-} ]] && _run_or_exit run_update
[[ -n ${RECREATE_VENV:-} ]] && _run_or_exit run_recreate_venv
[[ -n ${RECREATE_RUBY:-} ]] && _run_or_exit run_recreate_ruby
[[ -n ${SSH_KEYS:-} ]] && _run_or_exit run_ssh_keys
[[ -n ${SSH_HARDEN:-} ]] && _run_or_exit run_ssh_harden

exit 0
