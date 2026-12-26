#!/usr/bin/env bash
# lib/git_sync.sh — git-native repo sync (fetch/pull/push, never clobbers local work)

# _git_ssh_opts is normally provided by lib/workflows.sh (same sourcing
# chain in setup_env.sh). Define a fallback only when not already present so
# this file remains self-contained when sourced standalone (e.g. by
# tests/setup_env/git_sync.bats, which does not source lib/workflows.sh).
if ! declare -f _git_ssh_opts >/dev/null 2>&1; then
  _git_ssh_opts() {
    printf '%s' "ssh -o BatchMode=yes -o ConnectTimeout=10"
  }
fi

# _dry_run_active is normally provided by lib/helpers.sh (same sourcing chain
# as _git_ssh_opts above). Without the real predicate an undefined function
# call exits 127, which `if` reads as false -- the fail-OPEN direction -- and
# _git_sync_one_repo's else-branch is a real `git push`. Fail CLOSED instead:
if ! declare -f _dry_run_active >/dev/null 2>&1; then
  _dry_run_active() { return 0; }
fi

# _agent_run_allowed is normally provided by lib/helpers.sh too. The fallback cannot
# count on the dry-run one above: a caller's own _dry_run_active keeps that from being
# defined, so a Claude shell is refused here unless that function says dry run.
if ! declare -f _agent_run_allowed >/dev/null 2>&1; then
  _agent_run_allowed() { [[ -z "${CLAUDECODE:-}" ]] || _dry_run_active; }
fi

# git with the four repo-location variables stripped. git -C does not override
# an inherited GIT_DIR (see shell.md), and a hook or worktree parent exports
# one, which would point every fetch, status and push below at that repo.
_git_sync_git() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"
}

_git_repo_status() {
  local _path="$1"

  if [[ ! -d "${_path}" ]]; then
    printf "missing\n"
    return 0
  fi
  # A directory that exists but git cannot read (corrupt or empty .git, another
  # owner's checkout) is a failure to report, not an absent repo to skip quietly.
  # It is reported and left in place: unlike ai-config and the state ledger, which
  # are moved aside and re-cloned, a personal repo may hold the only copy of work.
  if ! _git_sync_git -C "${_path}" rev-parse --git-dir >/dev/null 2>&1; then
    printf "not-a-repo\n"
    return 0
  fi

  if ! GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_sync_git -C "${_path}" fetch --quiet 2>/dev/null; then
    printf "unreachable\n"
    return 0
  fi

  if ! _git_sync_git -C "${_path}" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
    printf "no-upstream\n"
    return 0
  fi

  local _dirty=0
  [[ -n "$(_git_sync_git -C "${_path}" status --porcelain 2>/dev/null)" ]] && _dirty=1

  local _counts _ahead _behind
  _counts="$(_git_sync_git -C "${_path}" rev-list --left-right --count 'HEAD...@{u}' 2>/dev/null)"
  _ahead="$(printf '%s' "${_counts}" | awk '{print $1}')"
  _behind="$(printf '%s' "${_counts}" | awk '{print $2}')"

  printf "dirty=%d ahead=%d behind=%d\n" "${_dirty}" "${_ahead:-0}" "${_behind:-0}"
}

_git_sync_one_repo() {
  local _path="$1"
  local _status
  _status="$(_git_repo_status "${_path}")"

  case "${_status}" in
    missing)
      return 0
      ;;
    not-a-repo)
      log_warn "${_path}: not a readable git repository, skipping"
      return 1
      ;;
    unreachable)
      log_warn "${_path}: remote unreachable, skipping"
      return 1
      ;;
    no-upstream)
      log_warn "${_path}: no upstream configured, skipping"
      return 1
      ;;
    dirty=*)
      local _dirty _ahead _behind
      _dirty="$(printf '%s' "${_status}" | grep -oE 'dirty=[0-9]+' | cut -d= -f2)"
      _ahead="$(printf '%s' "${_status}" | grep -oE 'ahead=[0-9]+' | cut -d= -f2)"
      _behind="$(printf '%s' "${_status}" | grep -oE 'behind=[0-9]+' | cut -d= -f2)"

      if [[ ${_ahead} -gt 0 && ${_behind} -gt 0 ]]; then
        log_warn "${_path}: diverged (ahead ${_ahead}, behind ${_behind}), skipping — manual rebase/merge required"
        return 1
      fi
      if [[ ${_ahead} -gt 0 ]]; then
        if _dry_run_active; then
          printf "[DRY RUN] git -C %s push --quiet\n" "${_path}"
          return 0
        fi
        # Checked here too, because this function is the natural one to call on its own.
        # Quiet when allowed: sync_git_repos already printed the reason once.
        _agent_run_allowed "git push" > /dev/null || return 1
        if GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_sync_git -C "${_path}" push --quiet; then
          return 0
        fi
        log_warn "${_path}: push failed"
        return 1
      fi
      if [[ ${_behind} -gt 0 ]]; then
        if [[ ${_dirty} -eq 1 ]]; then
          log_warn "${_path}: dirty tree, behind — skipping pull (unsafe)"
          return 1
        fi
        if GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_sync_git -C "${_path}" pull --ff-only --quiet; then
          return 0
        fi
        log_warn "${_path}: pull failed"
        return 1
      fi
      return 0
      ;;
    *)
      log_warn "${_path}: unexpected status '${_status}'"
      return 1
      ;;
  esac
}

sync_git_repos() {
  _agent_run_allowed "git-repos sync" || return 1

  local _had_warning=0
  local _repo
  local _base="${_OVERRIDE_PERSONAL_GITREPOS:-${PERSONAL_GITREPOS:-}}"
  local _found=0

  # An unset or absent base used to sync zero repos with rc 0: the row read OK
  # while nothing ran. The ledger below is still synced either way.
  if [[ -z "${_base}" ]]; then
    log_warn "git-repos: repos base is not set (PERSONAL_GITREPOS), nothing synced"
    _had_warning=1
  elif [[ ! -d "${_base}" ]]; then
    log_warn "git-repos: repos base '${_base}' is not a directory, nothing synced"
    _had_warning=1
  else
    # -mindepth 2: repos are children of the base, never the base itself. A
    # stray `${_base}/.git` (GitKraken leaves one) otherwise reads as a repo
    # git cannot open, and every run WARNs on it.
    while IFS= read -r _repo; do
      [[ -z "${_repo}" ]] && continue
      _found=1
      log_info "git-repos: syncing ${_repo}"
      _git_sync_one_repo "${_repo}" || _had_warning=1
    done < <(find "${_base}" -mindepth 2 -maxdepth 2 -name .git -type d 2>/dev/null | sed 's#/\.git$##' | sort)
    if [[ ${_found} -eq 0 ]]; then
      log_warn "git-repos: no repos found under '${_base}'"
      _had_warning=1
    fi
  fi

  local _ledger_dir="${_OVERRIDE_STATE_LEDGER_DIR:-${HOME}/.local/share/state-ledger}"
  if [[ -d "${_ledger_dir}" ]]; then
    log_info "git-repos: syncing ${_ledger_dir}"
    _git_sync_one_repo "${_ledger_dir}" || _had_warning=1
  fi

  [[ ${_had_warning} -eq 1 ]] && return 2
  return 0
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
