#!/usr/bin/env bash
# lib/workflows.sh — top-level workflow functions dispatched by setup_env.sh

# Single source of truth for where the plugin manifest lives — every reader
# below and the write guard (a later task) resolve the path through this one
# helper rather than repeating the fallback chain.
_claude_settings_path() {
  printf '%s' "${_OVERRIDE_CLAUDE_SETTINGS:-${HOME}/.claude/settings.json}"
}

# Prints tab-separated manifest lines derived from settings.json:
#   marketplace\t<name>\t<repo-or-url>   -- a declared extraKnownMarketplaces entry
#   unsupported\t<name>\t<type>          -- an entry whose source type/ref this
#                                            reads as neither github nor git
#   plugin\t<id>\t<true|false>           -- an enabledPlugins entry (non-boolean
#                                            values read as false)
# Returns 1 with no stdout when the file is missing, unreadable, not valid
# JSON, not a JSON object, or python3 cannot be resolved.
_claude_plugin_manifest() {
  local _file
  _file="$(_claude_settings_path)"
  [[ -r "${_file}" ]] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "${_file}" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError):
    sys.exit(1)
if not isinstance(data, dict):
    sys.exit(1)
out = []
markets = data.get("extraKnownMarketplaces")
if markets is not None and not isinstance(markets, dict):
    sys.exit(1)
for name, entry in (markets or {}).items():
    src = entry.get("source") if isinstance(entry, dict) else None
    kind = src.get("source") if isinstance(src, dict) else None
    key = {"github": "repo", "git": "url"}.get(kind)
    ref = src.get(key) if key else None
    if isinstance(ref, str) and ref:
        out.append(f"marketplace\t{name}\t{ref}")
    else:
        out.append(f"unsupported\t{name}\t{kind or 'missing'}")
plugins = data.get("enabledPlugins")
if plugins is not None and not isinstance(plugins, dict):
    sys.exit(1)
for pid, val in (plugins or {}).items():
    out.append(f"plugin\t{pid}\t{'true' if val is True else 'false'}")
if out:
    print("\n".join(out))
PY
}

# Prints one registered marketplace name per line, from
# `claude plugins marketplace list --json`, suppressing a genuinely empty
# result rather than printing a lone blank line (mirrors the manifest's own
# `if out:` guard — an empty line would read as a real, empty-string name to
# a caller comparing with `grep -qxF`). Returns 1 with nothing of our own on
# stdout in three cases: python3 cannot be resolved; the CLI call fails, in
# which case its own stderr is left to flow through uncaptured rather than
# being captured and re-echoed; or the JSON does not parse, in which case a
# one-line diagnostic is printed to stderr.
_claude_registered_marketplaces() {
  local _json
  command -v python3 >/dev/null 2>&1 || return 1
  _json="$(claude plugins marketplace list --json < /dev/null)" || return 1
  printf '%s' "${_json}" | python3 -c 'import json,sys
names = [m["name"] for m in json.load(sys.stdin)]
if names:
    print("\n".join(names))' 2>/dev/null \
    || { printf 'claude plugins marketplace list: unparsable JSON\n' >&2; return 1; }
}

# Prints one installed plugin id per line, restricted to user-scope
# installs, from `claude plugins list --json`. Same empty-result guard and
# failure contract as _claude_registered_marketplaces.
_claude_installed_user_ids() {
  local _json
  command -v python3 >/dev/null 2>&1 || return 1
  _json="$(claude plugins list --json < /dev/null)" || return 1
  printf '%s' "${_json}" | python3 -c 'import json,sys
ids = [p["id"] for p in json.load(sys.stdin) if p.get("scope") == "user"]
if ids:
    print("\n".join(ids))' 2>/dev/null \
    || { printf 'claude plugins list: unparsable JSON\n' >&2; return 1; }
}

# Prunes project/local records in Claude's installed_plugins.json that a
# user-scope record already covers or whose project directory is gone
# (lib/claude_plugin_prune.py decides). Prints the program's one line. Returns 0
# when it finished or had nothing to do, 2 when it refused or could not run
# (the caller WARNs). Seams:
# _OVERRIDE_CLAUDE_PLUGINS_FILE, _OVERRIDE_CLAUDE_PLUGIN_BACKUP_DIR,
# _CLAUDE_PRUNE_PYTHON (interpreter, default python3; lets a test reach the
# missing-interpreter and silent-failure branches without editing PATH).
_claude_prune_plugin_records() {
  local _file="${_OVERRIDE_CLAUDE_PLUGINS_FILE:-${HOME}/.claude/plugins/installed_plugins.json}"
  local _backup="${_OVERRIDE_CLAUDE_PLUGIN_BACKUP_DIR:-${HOME}/.local/share/dotfiles/claude-plugin-backups}"
  local _py="${_CLAUDE_PRUNE_PYTHON:-python3}"
  local -a _args=(--file "${_file}" --backup-dir "${_backup}")
  if ! command -v "${_py}" &>/dev/null; then
    printf 'skipped: python3 not found\n'
    return 2
  fi
  _dry_run_active && _args+=(--dry-run)
  local _out _rc=0
  _out="$("${_py}" "${DOTFILES_REPO_ROOT}/lib/claude_plugin_prune.py" "${_args[@]}" < /dev/null)" || _rc=$?
  [[ -n ${_out} ]] && printf '%s\n' "${_out}"
  [[ ${_rc} -eq 0 ]] && return 0
  [[ -z ${_out} ]] && printf 'skipped: plugin prune failed (exit %d)\n' "${_rc}"
  return 2
}

# Prints one tab-separated line describing the settings file's git status:
#   <state>\t<repo-or-dash>\t<path>
# state is clean|dirty|untracked|unknown. path is relative to repo for
# clean/dirty, and the resolved absolute path (repo is "-") otherwise. Always
# returns 0 -- this is an observation for the write guard below, never a
# gate on its own. git is ${_CLAUDE_GUARD_GIT:-git}, always run with the four
# repo-location variables stripped: git -C does not override an inherited
# GIT_DIR (see shell.md), and git exports GIT_DIR into a pre-push hook
# whenever the push originates from a worktree.
_claude_settings_git_state() {
  local _path _real _top _rel _out _git="${_CLAUDE_GUARD_GIT:-git}"
  local -a _env=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE)
  _path="$(_claude_settings_path)"
  if ! _real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "${_path}" 2>/dev/null)"; then
    printf 'unknown\t-\t%s\n' "${_path}"; return 0
  fi
  _top="$("${_env[@]}" "${_git}" -C "$(dirname "${_real}")" rev-parse --show-toplevel 2>/dev/null)"
  if [[ -z ${_top} ]]; then printf 'untracked\t-\t%s\n' "${_real}"; return 0; fi
  _rel="${_real#"${_top}"/}"
  if ! "${_env[@]}" "${_git}" -C "${_top}" ls-files --error-unmatch -- "${_rel}" >/dev/null 2>&1; then
    printf 'untracked\t%s\t%s\n' "${_top}" "${_real}"; return 0
  fi
  if ! _out="$("${_env[@]}" "${_git}" -C "${_top}" status --porcelain -- "${_rel}" 2>/dev/null)"; then
    printf 'unknown\t%s\t%s\n' "${_top}" "${_rel}"; return 0
  fi
  if [[ -z ${_out} ]]; then printf 'clean\t%s\t%s\n' "${_top}" "${_rel}"
  else printf 'dirty\t%s\t%s\n' "${_top}" "${_rel}"; fi
}

# Compares a before/after pair of _claude_settings_git_state lines (taken
# around a plugin-provisioning run) and prints at most one advisory line.
# Never changes what the caller returns on its own account -- rc 2 here
# means "a warning was printed", not "provisioning failed"; the caller
# decides whether that warrants aborting.
_claude_settings_guard_check() {
  local _bs _br _bp _as _ar _ap
  IFS=$'\t' read -r _bs _br _bp <<<"$1"
  IFS=$'\t' read -r _as _ar _ap <<<"$2"
  case "${_bs}" in
    clean) ;;
    dirty) printf '%s/%s was already modified; not checked\n' "${_br}" "${_bp}"; return 0 ;;
    *) printf '%s is %s; not checked\n' "${_bp}" "${_bs}"; return 0 ;;
  esac
  case "${_as}" in
    clean) return 0 ;;
    dirty) printf '%s/%s changed during plugin provisioning — review: git -C %s diff -- %s\n' \
             "${_ar}" "${_ap}" "${_ar}" "${_ap}"; return 2 ;;
    untracked) printf '%s/%s no longer resolves into a tracked file\n' "${_br}" "${_bp}"
       return 2 ;;
    # unknown means the git-status READ failed (a git call errored), not
    # that the file stopped being tracked -- a distinct condition from the
    # untracked branch above, so it gets its own message rather than
    # reusing "no longer resolves into a tracked file" for both.
    *) printf 'could not read git status for %s/%s (was clean)\n' "${_br}" "${_bp}"
       return 2 ;;
  esac
}

# Splits one tab-separated manifest line ($1) into _type/_name/_ref/_extra.
# Deliberately NOT `IFS=$'\t' read -r _type _name _ref`: bash always treats
# tab as "IFS whitespace" regardless of what else IFS holds, so a run of
# adjacent tabs collapses to a single delimiter -- an empty middle field
# (an empty marketplace name or plugin id) silently shifts _ref into _name
# and leaves _ref empty, rather than producing the empty _name the manifest
# actually encodes. Parameter-expansion splitting below takes each tab as
# its own boundary, so an empty field stays empty.
#
# _extra catches the opposite corruption: a settings.json key that itself
# contains a literal tab or newline re-splits into extra fields the manifest
# never intended, silently shrinking _name and shifting real content into
# _ref (e.g. an id "a<TAB>b" makes _name="a" and _ref start with "b"). A
# non-empty _extra after taking the first three fields means the line has
# more than three fields, which only happens this way -- callers must
# record and skip such a line rather than trust _name/_ref from it.
_claude_manifest_split_line() {
  local _s="$1"
  if [[ "${_s}" == *$'\t'* ]]; then
    _type="${_s%%$'\t'*}"; _s="${_s#*$'\t'}"
  else
    _type="${_s}"; _s=""
  fi
  if [[ "${_s}" == *$'\t'* ]]; then
    _name="${_s%%$'\t'*}"; _s="${_s#*$'\t'}"
  else
    _name="${_s}"; _s=""
  fi
  if [[ "${_s}" == *$'\t'* ]]; then
    _ref="${_s%%$'\t'*}"; _extra="${_s#*$'\t'}"
  else
    _ref="${_s}"; _extra=""
  fi
}

setup_claude_plugins() {
  if ! command -v claude &>/dev/null; then
    log_warn "claude not installed — skipping plugin setup"
    return 0
  fi

  local _settings_path
  _settings_path="$(_claude_settings_path)"

  local _manifest
  if ! _manifest="$(_claude_plugin_manifest)"; then
    log_error "could not read Claude plugin manifest: ${_settings_path}"
    return 1
  fi

  # Read both CLI lists before touching anything. Either can fail for
  # reasons outside settings.json (e.g. not logged in yet), so a failure
  # here is rc 2, not rc 1 -- the state steps 4-7 would act on is unknown,
  # not the settings file itself.
  local _registered _installed
  if ! _registered="$(_claude_registered_marketplaces)"; then
    log_warn "claude plugin state unreadable (list call failed; logged in?)"
    return 2
  fi
  if ! _installed="$(_claude_installed_user_ids)"; then
    log_warn "claude plugin state unreadable (list call failed; logged in?)"
    return 2
  fi

  local -a _failures=()
  local _line _type _name _ref _extra

  # Register every declared marketplace not already registered, and record
  # every unsupported source. `< /dev/null` on the claude call is required:
  # without it, claude would read from the loop's own here-string stdin and
  # consume the manifest lines still waiting to be read.
  while IFS= read -r _line; do
    _claude_manifest_split_line "${_line}"
    if [[ -n "${_extra}" ]]; then
      _failures+=("malformed Claude manifest entry, skipped (embedded tab or newline): ${_type} ${_name}")
      continue
    fi
    case "${_type}" in
      marketplace)
        if [[ -z "${_name}" ]]; then
          _failures+=("Claude marketplace entry has an empty name (source: ${_ref})")
        elif ! grep -qxF -- "${_name}" <<<"${_registered}"; then
          if ! claude plugins marketplace add "${_ref}" < /dev/null; then
            _failures+=("failed to add Claude marketplace: ${_name} (${_ref})")
          fi
        fi
        ;;
      unsupported)
        _failures+=("unsupported Claude marketplace source: ${_name} (${_ref})")
        ;;
    esac
  done <<<"${_manifest}"

  # Install every enabled (true) plugin not already installed at user
  # scope. Membership is exact id equality (grep -qxF), never a substring
  # match -- a superstring id or a project-scope install must not count as
  # "already installed". A plugin whose marketplace failed to add above is
  # still attempted here; its own failure is recorded independently.
  local _enabled_count=0
  while IFS= read -r _line; do
    _claude_manifest_split_line "${_line}"
    [[ "${_type}" == "plugin" ]] || continue
    if [[ -n "${_extra}" ]]; then
      _failures+=("malformed Claude manifest entry, skipped (embedded tab or newline): plugin ${_name}")
      continue
    fi
    [[ "${_ref}" == "true" ]] || continue
    _enabled_count=$((_enabled_count + 1))
    if [[ -z "${_name}" ]]; then
      _failures+=("Claude plugin entry has an empty id")
    elif grep -qxF -- "${_name}" <<<"${_installed}"; then
      log_info "Claude plugin already installed: ${_name}"
    elif ! claude plugins install -s user "${_name}" < /dev/null; then
      _failures+=("failed to install Claude plugin: ${_name}")
    fi
  done <<<"${_manifest}"

  # A valid file that declares zero enabled plugins is not an empty-but-fine
  # state -- it is the silent success this reconcile exists to remove.
  if [[ "${_enabled_count}" -eq 0 ]]; then
    _failures+=("no enabled plugins declared in ${_settings_path}")
  fi

  if [[ "${#_failures[@]}" -eq 0 ]]; then
    return 0
  fi
  local _f
  for _f in "${_failures[@]}"; do
    log_warn "${_f}"
  done
  return 2
}

# Wraps setup_claude_plugins with the write guard: records the settings
# file's git state before and after, and reports any drift via
# _claude_settings_guard_check. Deliberately never changes what it
# returns on the guard's account -- the guard is an advisory (a warning
# to review, or an info line saying why it could not check), never a
# reason to fail a call that otherwise succeeded. Callers get
# setup_claude_plugins's own rc, unchanged.
provision_claude_plugins() {
  local _before _rc=0 _msg
  _before="$(_claude_settings_git_state)"
  setup_claude_plugins || _rc=$?
  if _msg="$(_claude_settings_guard_check "${_before}" "$(_claude_settings_git_state)")"; then
    [[ -n ${_msg} ]] && log_info "${_msg}"
  else
    log_warn "${_msg}"
  fi
  return "${_rc}"
}

# git with the four repo-location variables stripped: git -C does not override an
# inherited GIT_DIR, which a hook or worktree parent exports.
_git_noenv() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git "$@"
}

# _update_git_pull SECTION DIR -- one -t update git-pull section: SKIP when DIR is
# absent or has no .git of its own (git would resolve the nearest ancestor checkout
# and pull that), else pull it. -e, not -d: a submodule or worktree .git is a file.
_update_git_pull() {
  local _section="$1" _dir="$2"
  if [[ ! -d ${_dir} ]]; then
    _update_skip "${_section}" "not installed"
    return 0
  fi
  if [[ ! -e ${_dir}/.git ]]; then
    _update_skip "${_section}" "not a git checkout — reinstall to enable updates"
    return 0
  fi
  _update_record_start "${_section}"
  printf "Updating %s\\n" "${_section}"
  ( cd "${_dir}" && _git_noenv pull ) 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_${_section}"
  _update_record_end "${_section}" "${PIPESTATUS[0]}"
}

_git_is_valid_repo() {
  local _dir="$1"
  [[ -d "${_dir}" ]] && _git_noenv -C "${_dir}" rev-parse --git-dir >/dev/null 2>&1
}

# Renames a directory git cannot read to <dir>.broken-<UTC time> so a clone can take
# its place. It may still hold uncommitted work, so it is never deleted.
_git_move_aside() {
  local _dir="$1" _aside
  _aside="${_dir}.broken-$(date -u +%Y%m%dT%H%M%SZ)"
  mv "${_dir}" "${_aside}" || { log_error "cannot move ${_dir} aside"; return 1; }
  log_warn "${_dir} is not a readable git checkout; moved to ${_aside}"
}

_git_ssh_opts() {
  printf '%s' "ssh -o BatchMode=yes -o ConnectTimeout=10"
}

# rc 0 pulled or cloned, 1 failed, 2 done with a warning: the checkout was moved aside
# and re-cloned, or local edits overlap upstream changes and were left unpulled.
setup_ai_config() {
  local _dir="${_OVERRIDE_AI_CONFIG_DIR:-${AI_CONFIG_DIR}}" _rc=0
  if _git_is_valid_repo "${_dir}"; then
    log_info "Updating ai-config..."
    GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_noenv -C "${_dir}" fetch --quiet || return 1
    # Claude Code writes settings.json through its symlink, so local edits are
    # routine. --autostash keeps them, but when upstream changed the same file the
    # stash pop conflicts and pull still exits 0, leaving conflict markers in it.
    # --no-renames lists both paths of a rename: with detection on, a renamed and
    # edited file shows only its new path and hides an upstream edit to the old one.
    local _overlap
    _overlap="$(LC_ALL=C comm -12 \
      <(_git_noenv -C "${_dir}" diff --no-renames --name-only HEAD | LC_ALL=C sort) \
      <(_git_noenv -C "${_dir}" diff --no-renames --name-only "HEAD...@{u}" 2>/dev/null | LC_ALL=C sort))"
    if [[ -n "${_overlap}" ]]; then
      log_warn "ai-config not pulled: local edits to $(printf '%s' "${_overlap}" | tr '\n' ' ')overlap upstream changes; commit or discard them, then re-run"
      return 2
    fi
    GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_noenv -C "${_dir}" pull --rebase --autostash || return 1
  else
    if [[ -e "${_dir}" ]]; then
      _git_move_aside "${_dir}" || return 1
      _rc=2
    fi
    log_info "ai-config not found — cloning..."
    GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_noenv clone git@github.com:brujack/ai-config "${_dir}" || return 1
  fi
  return "${_rc}"
}

_dotfiles_run_tmpdir_setup() {
  _DOTFILES_RUN_TMPDIR=$(mktemp -d "${_OVERRIDE_RUN_TMPDIR_ROOT:-${TMPDIR:-/tmp}}/dotfiles-run.XXXXXXXX") \
    || return 1
  export _DOTFILES_RUN_TMPDIR
  date -u +%Y-%m-%dT%H:%M:%SZ > "${_DOTFILES_RUN_TMPDIR}/started_at"
  date +%s > "${_DOTFILES_RUN_TMPDIR}/start_epoch"
  python3 -c "import uuid; print(str(uuid.uuid4()))" \
    > "${_DOTFILES_RUN_TMPDIR}/run_id" 2>/dev/null || true
  git -C "${PERSONAL_GITREPOS}/${DOTFILES}" rev-parse HEAD \
    > "${_DOTFILES_RUN_TMPDIR}/git_sha" 2>/dev/null || true
  ensure_state_ledger || true
}

# _run_or_exit FUNC [ARGS...] -- the single dispatcher for setup_env.sh's run
# functions. Runs FUNC; on a non-zero return from a mapped run function it
# records a failed ledger entry, then exits with FUNC's own code. The writer's
# one-write-per-run marker (_ledger_write_run_entry) means a function that
# already wrote its entry, or a failure that left a previous run's directory
# exported, gets no second write. run_update is unmapped: it writes its own
# entry from _update_summary. Spec:
# docs/superpowers/specs/2026-11-04-ledger-run-outcome-design.md (R4).
_run_or_exit() {
  "$@"
  local _ec=$? _type=""
  [[ ${_ec} -eq 0 ]] && return 0
  case "$1" in
    run_setup_user)           _type=setup_user ;;
    run_setup_or_developer)   _type=setup ;;
    run_developer_or_ansible) _type=developer ;;
    run_recreate_venv)        _type=recreate_venv ;;
    run_recreate_ruby)        _type=recreate_ruby ;;
  esac
  if [[ -n "${_type}" ]]; then
    _ledger_write_run_entry "${_type}" "${_ec}" || true
  fi
  exit "${_ec}"
}

# Fetch <url> into <dest> through a dot-prefixed temp file in the same
# directory, so a failed, timed-out or wrong-content transfer never replaces a
# working copy: curl -o truncates its target as soon as the body starts, and
# cheat.sh answers HTTP 200 with an error page, which -f cannot refuse.
# Returns 0 replaced, 1 fetch failed, 2 local failure (or empty <head>).
# curl 126/127 means curl itself could not run, which is local, not a fetch
# failure; run_update WARNs on 1 and FAILs on 2.
_cheat_fetch() {
  local _url="$1" _dest="$2" _mode="$3" _head="$4" _tmp _line="" _curl_rc
  [[ -n "${_head}" ]] || return 2
  _tmp="$(mktemp "${_dest%/*}/.${_dest##*/}.XXXXXX")" || return 2
  curl -fsS -o "${_tmp}" --max-time 10 "${_url}"
  _curl_rc=$?
  if [[ ${_curl_rc} -eq 126 || ${_curl_rc} -eq 127 ]]; then
    rm -f "${_tmp}"
    return 2
  fi
  if [[ ${_curl_rc} -ne 0 ]] || [[ ! -s "${_tmp}" ]]; then
    rm -f "${_tmp}"
    return 1
  fi
  IFS= read -r _line < "${_tmp}" || true
  if [[ "${_line}" != "${_head}"* ]]; then
    rm -f "${_tmp}"
    return 1
  fi
  if ! chmod "${_mode}" "${_tmp}" || ! mv -f "${_tmp}" "${_dest}"; then
    rm -f "${_tmp}"
    return 2
  fi
}

run_setup_user() {
  _dotfiles_run_tmpdir_setup || return 1
  if [[ -n ${MACOS} ]]; then
    printf "Installing Rosetta if necessary\\n"
    install_rosetta || return 1
  fi

  if [[ -n ${MACOS} ]]; then
    install_git || return 1
    install_make_macos || return 1
  fi

  mkdir -p "${HOME}"/software_downloads

  if [[ ${MACOS} || ${UBUNTU} ]]; then
    install_zsh || return 1
  fi

  if [[ ${MACOS} || ${LINUX} ]]; then
    install_bats
    case "$?" in
      0) ;;
      2) log_warn "install_bats: GNU parallel unavailable, continuing (test runs fall back to serial)" ;;
      *) return 1 ;;
    esac
  fi

  printf "Creating %s/bin\\n" "${HOME}"
  mkdir -p "${HOME}"/bin

  printf "Creating %s\\n" "${PERSONAL_GITREPOS}"
  mkdir -p "${PERSONAL_GITREPOS}"

  clone_or_update_dotfiles || return 1
  local _ai_rc=0
  setup_ai_config || _ai_rc=$?
  # rc 2 is a warning setup_ai_config already printed; the checkout is usable.
  [[ ${_ai_rc} -eq 1 ]] && return 1

  setup_dotfile_symlinks || return 1

  # rc 2: keys outside the registry were listed, not removed; keep going. The rc
  # is captured with `||` so errexit (bats) does not abort before the branch.
  local _ak_rc=0
  run_authorized_keys || _ak_rc=$?
  [[ ${_ak_rc} -eq 1 ]] && return 1
  if [[ ${_ak_rc} -eq 2 ]]; then
    log_warn "authorized_keys has keys outside the registry; review the list above and re-run with --prune"
  fi

  run_wsl_sshd_dropin || return 1

  # rc 2: an existing non-checkout was left alone and warned about; keep going.
  local _tf_skill_rc=0
  install_terraform_skill || _tf_skill_rc=$?
  [[ ${_tf_skill_rc} -eq 1 ]] && return 1

  setup_zsh_as_default_shell || return 1

  printf "Setting up cheat.sh\\n"
  if [[ -d ${HOME}/bin ]]; then
    if [[ -n ${UBUNTU} ]]; then
      sudo -H apt update
      sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" curl -y
    fi
    _cheat_fetch https://cht.sh/:cht.sh "${HOME}/bin/cht.sh" 750 '#!' || case $? in
      1) printf "cheat.sh binary fetch failed\\n" >&2 ;;
      *) printf "cheat.sh binary install failed\\n" >&2 ;;
    esac
  fi
  if [[ -x $(command -v cht.sh) ]]; then
    printf "cht.sh is installed\\n"
  fi

  printf "Creating %s/.zsh.d\\n" "${HOME}"
  mkdir -p "${HOME}"/.zsh.d
  if [[ ! -f ${HOME}/.zsh.d/_cht ]]; then
    _cheat_fetch https://cheat.sh/:zsh "${HOME}/.zsh.d/_cht" 644 '#compdef' || case $? in
      1) printf "cheat.sh completion fetch failed\\n" >&2 ;;
      *) printf "cheat.sh completion install failed\\n" >&2 ;;
    esac
  fi

  printf "Creating %s/go-work\\n" "${HOME}"
  mkdir -p "${HOME}"/go-work
  if [[ -d ${HOME}/go-work ]]; then
    printf "Created %s/go-work\\n" "${HOME}"
  fi

  # rc 1 (unreadable/unparsable settings.json, or no python3) means
  # provisioning cannot proceed from a settings file it cannot read, so
  # that still aborts setup_user. rc 2 (a partial reconcile -- e.g. one
  # failed install, or an unsupported marketplace) is not a reason to skip
  # run_setup_or_developer, the git-hooks sweep and the ledger entry below
  # -- warn and continue instead.
  local _plugins_rc=0
  provision_claude_plugins || _plugins_rc=$?
  if [[ ${_plugins_rc} -eq 1 ]]; then
    return 1
  elif [[ ${_plugins_rc} -ne 0 ]]; then
    log_warn "Claude plugin provisioning was partial — see the warnings above"
  fi
  # install_gitleaks runs before the hook sweep because the hooks it serves
  # scan for secrets at push time. rc 0 is installed and rc 2 is installed but
  # the run loaded constants older than the checkout it then pulled (dotfiles
  # was behind master when the run started), which install_gitleaks already
  # warned about; any other rc (1, or an unknown such as 127) is a failed
  # install, so it fails closed with a warning. The sweep runs in every case.
  local _gitleaks_rc=0
  install_gitleaks || _gitleaks_rc=$?
  if [[ ${_gitleaks_rc} -ne 0 && ${_gitleaks_rc} -ne 2 ]]; then
    log_warn "gitleaks install failed — pushes in repos whose pre-push hook scans for secrets will block until it succeeds; re-run ./setup_env.sh -t setup_user or a full ./setup_env.sh -t update (not --brew-only or --claude-only)"
  fi
  # Not `|| return 1`: _run_or_exit (above) would abort the entire script
  # (run_setup_or_developer, run_developer_or_ansible never run) on a single
  # broken repo's Makefile, recording the whole run as failed.
  #
  # rc is captured and branched on rather than treated as a bare pass/fail:
  # install_git_hooks_all_repos returns 2 for gaps/unknowns/a pinned
  # hooksPath, none of which is a "failure" in the rc-1 sense. Collapsing
  # both non-zero codes into the same "reported failures" message would
  # tell an operator with a clean sweep and only a gap (e.g. a machine that
  # doesn't clone every repo on HOOK_EXPECTED_REPOS) that something failed
  # when nothing did.
  #
  # `|| _hooks_rc=$?`, not a bare call followed by `local _hooks_rc=$?`:
  # bats runs every test body under errexit, and a bare non-zero statement
  # that isn't the left side of an AND/OR list aborts the test immediately,
  # before the `if` below gets a chance to distinguish rc 1 ("failure")
  # from rc 2 ("gap") -- a bats test stubbing install_git_hooks_all_repos
  # to return 2 would abort as a raw, unexplained failure instead of
  # exercising the intended log_warn branch below. The `||` form never
  # triggers errexit regardless of the command's exit status, matching the
  # pre-existing `setup_ai_config || return 1` style used everywhere else
  # in this function.
  local _hooks_rc=0
  install_git_hooks_all_repos || _hooks_rc=$?
  if [[ ${_hooks_rc} -eq 1 ]]; then
    log_warn "git hooks sweep reported failures — see above"
  elif [[ ${_hooks_rc} -eq 2 ]]; then
    log_warn "git hooks sweep reported gaps or a pinned core.hooksPath — see above"
  fi
  # Studio-only, and a no-op returning 0 everywhere else (ADR-0024). Advisory
  # like the ledger write below: a machine that cannot install the weekly
  # cadence must still complete setup_user, and doctor's stale-heartbeat arm is
  # what reports the gap rather than this line failing the whole workflow.
  install_renovate_held_agent || log_warn "renovate cadence agent not installed — see above"
  install_ledger_drift_agent || log_warn "ledger drift cadence agent not installed — see above"
  install_security_alert_agent || log_warn "security alert cadence agent not installed — see above"
  install_repo_sessions || log_warn "repo sessions not installed — see above"
  install_rex_config || log_warn "rex config not installed — see above"

  _ledger_write_run_entry "setup_user" 0 || true
}

run_setup_or_developer() {
  _dotfiles_run_tmpdir_setup || return 1
  setup_credential_directories || return 1

  if [[ -n ${MACOS} ]]; then
    install_macos_packages || return 1
  fi

  if [[ -n ${UBUNTU} ]]; then
    # rc 2 (some steps failed, each named above) warns and continues, like the
    # cargo and aws steps below: one broken package source must not cost
    # pyenv and ansible. rc 1 means the base packages failed, and stops here.
    local _pkgs_rc=0
    install_ubuntu_packages || _pkgs_rc=$?
    if [[ ${_pkgs_rc} -eq 1 ]]; then
      return 1
    elif [[ ${_pkgs_rc} -ne 0 ]]; then
      log_warn "ubuntu packages incomplete — see above"
    fi
  fi

  # The package step can upgrade brew node, which strands any plugin config
  # pinned to the old Cellar path (see _claude_plugin_cache_dir).
  local _plugin_node_rc=0
  repair_plugin_node_paths || _plugin_node_rc=$?
  if [[ ${_plugin_node_rc} -eq 1 ]]; then
    log_warn "plugin node paths: some configs could not be checked or repaired — see the 'cannot repair' lines above"
  fi

  # Same degrade-not-abort shape as install_aws_tools below: an absent
  # toolchain or one broken crate must not cost pyenv/ansible/ruby/rust.
  install_cargo_tools || log_warn "cargo tools incomplete — see above"

  # Same degrade-not-abort shape: a failed elan download must not cost the
  # steps below. Gated like run_update's elan section, on the devtools profile.
  if [[ -n ${HAS_DEVTOOLS:-} ]]; then
    install_elan_pinned || log_warn "elan install failed; skipping"
  fi

  # Advisory, like install_renovate_held_agent/install_ledger_drift_agent above
  # in run_setup_user: a wget hiccup or a missing gpg on a fresh machine must
  # not abort setup_or_developer before setup_vim_plugins and
  # run_developer_or_ansible run -- that would cost pyenv, the ansible venv,
  # ruby and rust over one optional CLI. install_aws_tools gained real error
  # propagation once it started verifying signatures, which armed this guard
  # for the first time; before that it always returned 0 and `|| return 1`
  # was dormant. doctor's key-expiry arm and the printed install failure
  # above are what surface the gap now -- not this line aborting the run.
  install_aws_tools || log_warn "aws-cli not installed — see above; setup_env.sh -t doctor reports the gap"
  # Optional like aws-cli: a failed plug.vim download warns and the run goes on.
  setup_vim_plugins || log_warn "vim plugins incomplete — see above"
  _ledger_write_run_entry "setup" 0 || true
}

# Refuse to install npm globals when a version pin is unset or empty. Unlike this
# repo's URL-based pins — where an empty version yields a malformed download URL and
# a loud 404 — an empty npm pin expands to "pkg@", which npm resolves to LATEST and
# installs silently. That makes the pin a fail-open control: it stops working without
# telling anyone. Measured: `npm view "jscpd@" version` → 5.0.14.
_require_npm_pins() {
  local _missing=""
  [[ -z "${JSCPD_VER}" ]] && _missing="${_missing} JSCPD_VER"
  [[ -z "${JSON2YAML_VER}" ]] && _missing="${_missing} JSON2YAML_VER"
  [[ -z "${FIRECRAWL_CLI_VER}" ]] && _missing="${_missing} FIRECRAWL_CLI_VER"
  [[ -z "${EXA_MCP_SERVER_VER}" ]] && _missing="${_missing} EXA_MCP_SERVER_VER"
  [[ -z "${FIRECRAWL_MCP_VER}" ]] && _missing="${_missing} FIRECRAWL_MCP_VER"
  [[ -z "${CONTEXT7_MCP_VER}" ]] && _missing="${_missing} CONTEXT7_MCP_VER"
  if [[ -n "${_missing}" ]]; then
    printf "ERROR: unset npm version pin(s):%s — refusing to install unpinned globals\n" \
      "${_missing}" >&2
    return 1
  fi
  return 0
}

run_developer_or_ansible() {
  local _gh_rc=0
  _dotfiles_run_tmpdir_setup || return 1
  # gh runs first and non-fatally: an apt-source failure must not cost the npm,
  # ruby and ansible steps after it. The partial is warned below.
  if [[ -n ${LINUX} ]]; then
    install_github_cli_linux || _gh_rc=2
  fi
  _require_npm_pins || return 1
  # The resolved Homebrew npm, never a bare one: a run without the Linuxbrew PATH
  # prefix would reach /usr/bin/npm and install the pins into /usr/local.
  local _npm
  _npm="$(_resolve_npm)" || return 1
  printf "Installing json2yaml via npm\n"
  "${_npm}" install -g "json2yaml@${JSON2YAML_VER}" || return 1

  printf "Installing jscpd via npm\n"
  "${_npm}" install -g "jscpd@${JSCPD_VER}" || return 1

  printf "Installing firecrawl-cli via npm\n"
  "${_npm}" install -g "firecrawl-cli@${FIRECRAWL_CLI_VER}" || return 1

  printf "Installing exa-mcp-server via npm\n"
  "${_npm}" install -g "exa-mcp-server@${EXA_MCP_SERVER_VER}" || return 1

  printf "Installing firecrawl-mcp via npm\n"
  "${_npm}" install -g "firecrawl-mcp@${FIRECRAWL_MCP_VER}" || return 1

  printf "Installing context7-mcp via npm\n"
  "${_npm}" install -g "@upstash/context7-mcp@${CONTEXT7_MCP_VER}" || return 1

  install_ruby || return 1
  setup_ansible || return 1
  clone_personal_repos || return 1
  if [[ ${_gh_rc} -ne 0 ]]; then
    log_warn "github cli: install incomplete (keyring, source list or gh) -- see the 'github cli:' warnings earlier in this run"
  fi
  # The entry records this function's own exit status, 0: a gh partial is
  # warned above, not recorded as a failure (a non-zero exit would stop a
  # combined -t run). Partial outcomes are a backlog item; see
  # docs/superpowers/specs/2026-11-04-ledger-run-outcome-design.md.
  _ledger_write_run_entry "developer" 0 || true
}

run_recreate_venv() {
  _dotfiles_run_tmpdir_setup || return 1
  local _venv_name="${VENV_NAME:-ansible}"
  recreate_python_venv "${_venv_name}" || return 1
  _ledger_write_run_entry "recreate_venv" 0 || true
}

run_recreate_ruby() {
  _dotfiles_run_tmpdir_setup || return 1
  recreate_ruby || return 1
  _ledger_write_run_entry "recreate_ruby" 0 || true
}

run_brew_install() {
  mkdir -p "${BREWFILE_LOC}"
  rm -f "${BREWFILE_LOC}/Brewfile"
  ln -s "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile" "${BREWFILE_LOC}/Brewfile"

  if ! quiet_which brew; then
    install_homebrew || return 1
  fi
  local _brew_rc
  brew_update
  _brew_rc=$?
  # rc 2 (a cask upgrade or the tap trust failed) is reported by brew_update and does not stop the install.
  [[ ${_brew_rc} -ne 0 && ${_brew_rc} -ne 2 ]] && return 1
  brew_tap_if_missing homebrew/bundle || return 1
  if [[ -n ${MACOS} ]]; then
    install_macos_casks || return 1
    if [[ -n ${HAS_DEVTOOLS} ]]; then
      install_uv_pinned || log_warn "pinned uv install failed; skipping"
    fi
  fi
  brew cleanup
}

run_mas_install() {
  if [[ -z ${MACOS} ]]; then
    log_info "Skipping mas install — macOS only"
    return 0
  fi
  if ! quiet_which mas; then
    log_error "mas not found — run --brew-install first"
    return 1
  fi
  log_info "Installing/updating Mac App Store apps"
  mas upgrade
}

# _update_trap_sigint -- makes SIGINT (Ctrl-C) abort the run once the current
# command finishes (ADR-0027 case 3). A non-interactive bash aborts on SIGINT
# only when its foreground child died of it, and sudo, snap, brew and pip catch
# it and exit normally, so without this the run continued into the next section
# and recorded the interrupted one as FAIL. The handler resets the default
# action and re-raises, so the process dies of SIGINT and its caller sees 130.
# Re-raising is the point: the handler ADR-0027 deleted caught the signal
# without exiting. For a piped section "the current command" is the whole
# pipeline. A shell that starts with SIGINT ignored (launched with `&` from a
# non-interactive shell) cannot trap it. SIGTERM needs nothing: with no trap, bash dies of it at once.
# BASHPID covers run_update being called inside a subshell (bats' `run`,
# `( ... )`), where $$ names the parent; bash 3.2 lacks BASHPID, and there
# $$ is correct for the top-level call setup_env.sh makes.
_update_trap_sigint() {
  trap 'trap - INT; kill -INT "${BASHPID:-$$}"' INT
}

# _update_apt_fetch_check APT_RC
# Reads err_apt for sources apt could not fetch (unreachable host, 404) and, after a
# clean apt run, says so on the apt row (after a failed one it adds to the detail
# only): apt update exits 0 and keeps that source's old index, so the row read OK
# while the source went stale. Same shape as _update_apt_signer_check, which runs first
# and owns the signature failures.
_update_apt_fetch_check() {
  local _apt_rc="$1" _detail="${_DOTFILES_RUN_TMPDIR}/detail_apt" _hosts _result _parse_rc=0
  local _parse_err="${_DOTFILES_RUN_TMPDIR}/err_apt_fetch" _host _reason _lines="" _names=""

  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_apt" 2> /dev/null)" == "SKIP" ]] && return 0

  _hosts="$(_apt_fetch_failed_hosts < "${_DOTFILES_RUN_TMPDIR}/err_apt" 2> "${_parse_err}")" || _parse_rc=$?
  _result="$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt" 2> /dev/null)"

  if [[ ${_parse_rc} -ne 0 ]]; then
    [[ ${_apt_rc} -eq 0 ]] && _update_warn "apt" "${_result}; fetch check did not run — see detail"
    _update_printable_lines < "${_parse_err}" >> "${_detail}"
    return 0
  fi
  [[ -n ${_hosts} ]] || return 0

  while IFS=$'\t' read -r _host _reason; do
    [[ -n ${_host} ]] || continue
    _host="$(_update_printable "${_host}")"
    _reason="$(_update_printable "${_reason}")"
    _names="${_names:+${_names}, }${_host}"
    _lines+="${_host} is not updating: fetch failed (${_reason}); apt kept its previous package list for this source"$'\n'
  done <<< "${_hosts}"

  [[ ${_apt_rc} -eq 0 ]] && _update_warn "apt" "${_result}; could not fetch ${_names} — see detail"
  printf '%s' "${_lines}" >> "${_detail}"
}

# _update_apt_kept_back_check APT_RC
# Asks apt which upgrades are still pending after nala full-upgrade, which exits 0
# when it keeps a package back (held, or its dependencies cannot be met), so the row
# read OK while the package stayed old. nala lists phased updates as kept back too;
# those are Ubuntu's staged rollout and install on their own, so they are named in
# the detail of a warning but never cause one. Runs only after a clean upgrade: a
# failed one is already FAIL. apt-get -s needs no root and takes no lock.
_update_apt_kept_back_check() {
  local _apt_rc="$1" _detail="${_DOTFILES_RUN_TMPDIR}/detail_apt" _sim="${_DOTFILES_RUN_TMPDIR}/apt_simulate"
  local _parsed _result _kind _pkg _n=0 _unnamed _names="" _count
  local -a _kept=() _phased=()

  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_apt" 2> /dev/null)" == "SKIP" ]] && return 0
  [[ ${_apt_rc} -eq 0 ]] || return 0
  _result="$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt" 2> /dev/null)"

  if ! LC_ALL=C apt-get -s full-upgrade < /dev/null > "${_sim}" 2>&1 \
    || ! _parsed="$(_apt_not_upgraded < "${_sim}")"; then
    _update_warn "apt" "${_result}; kept-back check did not run — see detail"
    {
      printf 'apt-get -s full-upgrade failed or gave no usable summary; its last lines:\n'
      tail -5 "${_sim}" | _update_printable_lines
    } >> "${_detail}"
    return 0
  fi

  while IFS=$'\t' read -r _kind _pkg; do
    _pkg="$(_update_printable "${_pkg}")"
    case "${_kind}" in
      kept) _kept+=("${_pkg}") ;;
      phased) _phased+=("${_pkg}") ;;
      not-upgraded) _n="${_pkg}" ;;
    esac
  done <<< "${_parsed}"

  _unnamed=$((_n - ${#_kept[@]} - ${#_phased[@]}))
  ((_unnamed > 0)) || _unnamed=0
  _count=$((${#_kept[@]} + _unnamed))
  ((_count > 0)) || return 0

  for _pkg in "${_kept[@]}"; do
    _names="${_names:+${_names}, }${_pkg}"
    printf '%s was kept back: it is held (apt-mark showhold) or its dependencies cannot be met; apt full-upgrade, run as root, says why\n' "${_pkg}" >> "${_detail}"
  done
  ((_unnamed > 0)) \
    && printf '%d package(s) not upgraded that apt-get -s full-upgrade did not name; apt list --upgradable lists them\n' "${_unnamed}" >> "${_detail}"
  ((${#_phased[@]} > 0)) \
    && printf 'phased (Ubuntu staged rollout, installs on its own): %s\n' "${_phased[*]}" >> "${_detail}"
  _update_warn "apt" "${_result}; ${_count} package(s) kept back${_names:+: ${_names}} — see detail"
}

# _update_apt_signer_check APT_RC
# Reads err_apt for sources whose signature check failed and says so on the apt row.
# The package result is kept because the upgrade itself may have worked; the stale
# source is a separate fact. A parser that cannot run is reported, never read as clean.
_update_apt_signer_check() {
  local _apt_rc="$1" _err="${_DOTFILES_RUN_TMPDIR}/err_apt"
  local _detail="${_DOTFILES_RUN_TMPDIR}/detail_apt" _result _hosts _parse_err _parse_rc=0
  local _host _token _remedy _lines="" _names=""

  # _update_record_start wrote SKIP (non-Ubuntu): nothing ran, so nothing to report.
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_apt" 2> /dev/null)" == "SKIP" ]] && return 0

  _parse_err="${_DOTFILES_RUN_TMPDIR}/err_apt_signer"
  _hosts="$(_apt_stale_signer_hosts < "${_err}" 2> "${_parse_err}")" || _parse_rc=$?
  _result="$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt" 2> /dev/null)"

  if [[ ${_parse_rc} -ne 0 ]]; then
    if [[ ${_apt_rc} -eq 0 ]]; then
      _update_warn "apt" "${_result}; signer check did not run — see detail"
      _update_printable_lines < "${_parse_err}" > "${_detail}"
    else
      _update_printable_lines < "${_parse_err}" >> "${_detail}"
    fi
    return 0
  fi
  [[ -n ${_hosts} ]] || return 0

  while IFS=$'\t' read -r _host _token; do
    [[ -n ${_host} ]] || continue
    _host="$(_update_printable "${_host}")"
    _token="$(_update_printable "${_token}")"
    _remedy="$(_apt_signer_remedy "${_host}")"
    _names="${_names:+${_names}, }${_host}"
    _lines+="${_host} is not updating: signature check failed (${_token}): signer rotated or expired, or a proxy served unsigned data; ${_remedy}"$'\n'
  done <<< "${_hosts}"

  if [[ ${_apt_rc} -eq 0 ]]; then
    _update_warn "apt" "${_result}; signer check failed for ${_names} — see detail"
    printf '%s' "${_lines}" > "${_detail}"
  else
    printf '%s' "${_lines}" >> "${_detail}"
  fi
}

run_update() {
  # First, before the run directory and the state-ledger checkout are touched.
  _agent_run_allowed "setup_env.sh -t update" || return 1

  local _run_all=0
  _any_update_flag || _run_all=1

  _dotfiles_run_tmpdir_setup || return 1

  # The handler is shell-wide, so the caller's (bats' interrupt trap, for
  # one) is saved here and put back before returning.
  local _saved_traps
  _saved_traps="$(trap -p INT)"
  _update_trap_sigint

  # ── brew + softwareupdate ─────────────────────────────────────────────────
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_BREW:-} ]]; then
    if [[ -n ${MACOS} ]] || [[ -n ${LINUX} ]]; then
      _update_record_start "brew"
      brew_update 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_brew"
      local _brew_rc="${PIPESTATUS[0]}"
      _update_record_end "brew" "$(( _brew_rc == 2 ? 0 : _brew_rc ))"
      if [[ ${_brew_rc} -eq 2 ]]; then
        # Keep what _update_record_end summarized (the formulae and casks that did
        # upgrade); _update_warn replaces the result line. rc 2 is a failed cask
        # upgrade or a failed brew trust; the detail names which.
        _update_warn "brew" "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew"); not fully updated — see detail"
        _update_write_detail_from_err "brew" "warning output"
      fi

      if [[ -n ${MACOS} ]]; then
        _update_record_start "softwareupdate"
        printf "Updating app store apps softwareupdate\\n"
        sudo -H softwareupdate --install --all --verbose 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_softwareupdate"
        _update_record_end "softwareupdate" "${PIPESTATUS[0]}"
      else
        _update_skip "softwareupdate" "not macOS"
      fi
    else
      _update_skip "brew" "not macOS or Linux"
      _update_skip "softwareupdate" "not macOS or Linux"
    fi
  else
    _update_skip "brew" "flag not set"
    _update_skip "softwareupdate" "flag not set"
  fi

  # ai-config is pulled before the claude section so the plugin reconcile
  # below reads the settings.json this run just fetched, not a stale copy.
  if [[ ${_run_all} -eq 1 ]]; then
    _update_record_start "ai-config"
    setup_ai_config 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_ai-config"
    local _ai_config_rc="${PIPESTATUS[0]}"
    _update_record_end "ai-config" "$(( _ai_config_rc == 2 ? 0 : _ai_config_rc ))"
    if [[ ${_ai_config_rc} -eq 2 ]]; then
      _update_warn "ai-config" "not fully updated — see detail"
      _update_write_detail_from_err "ai-config" "warning output"
    fi
  fi

  # ── claude plugins ────────────────────────────────────────────────────────
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_CLAUDE:-} ]]; then
    if command -v claude &>/dev/null; then
      _update_record_start "claude"
      printf "Updating Claude plugins\\n"
      # Reconcile declared marketplaces/plugins from settings.json (adds
      # missing marketplaces, installs missing enabled plugins), then update
      # every declared plugin id that is actually installed at user scope --
      # the CLI matches by plugin@marketplace (see `claude plugins list`),
      # never a short name, and update is deliberately unfiltered by the
      # enabled/disabled flag: a disabled-but-installed plugin still gets
      # updated so its cache does not go stale.
      # Single exit: every branch below only ever appends to _messages and
      # sets _fatal=1 -- the guard check and the FAIL/OK decision happen
      # once, after all of them, so a fatal early-exit never drops a
      # message (the rc-2 partial note, a plugin-update failure) or skips
      # the write guard just because something else also failed.
      local _g_before _setup_rc=0 _fatal=0
      local -a _messages=() _claude_failed=()
      _g_before="$(_claude_settings_git_state)"
      setup_claude_plugins 2>&1 | tee -a "${_DOTFILES_RUN_TMPDIR}/err_claude"
      _setup_rc="${PIPESTATUS[0]}"
      if [[ ${_setup_rc} -eq 1 ]]; then
        _fatal=1
        _messages+=("plugin settings unreadable: $(_claude_settings_path)")
      else
        if [[ ${_setup_rc} -eq 2 ]]; then
          _messages+=("plugin provisioning partial — see detail")
        fi
        local _manifest _installed
        if ! _manifest="$(_claude_plugin_manifest)"; then
          # Unreachable today -- setup_claude_plugins already read this
          # same file and would have returned 1 above if it could not.
          # Kept as a guard against exactly the failure this rewrite closed
          # for the installed-list read below: an unchecked read here would
          # feed an empty manifest to the loop, update nothing, and record
          # OK -- "updated nothing and reported success".
          _fatal=1
          _messages+=("plugin manifest unreadable — updates skipped")
        elif ! _installed="$(_claude_installed_user_ids)"; then
          _fatal=1
          _messages+=("installed-plugin list failed — updates skipped")
        else
          local _line _type _name _ref _extra
          while IFS= read -r _line; do
            _claude_manifest_split_line "${_line}"
            [[ "${_type}" == "plugin" ]] || continue
            # A non-empty _extra means the line has more than the three
            # fields it should (an id containing an embedded tab/newline);
            # _claude_manifest_split_line's own docblock requires callers
            # to skip it. setup_claude_plugins already recorded the failure
            # for this same line (folded into the rc-2 message above), so
            # nothing further is added here -- just don't act on garbage.
            [[ -z "${_extra}" ]] || continue
            grep -qxF -- "${_name}" <<<"${_installed}" || continue
            claude plugins update -s user "${_name}" < /dev/null 2>&1 \
              | tee -a "${_DOTFILES_RUN_TMPDIR}/err_claude"
            [[ "${PIPESTATUS[0]}" -ne 0 ]] && _claude_failed+=("${_name%%@*}")
          done <<<"${_manifest}"
          if [[ ${#_claude_failed[@]} -gt 0 ]]; then
            _fatal=1
            _messages+=("$(printf '%d plugin(s) failed (%s)' "${#_claude_failed[@]}" "${_claude_failed[*]}")")
          fi
          local _prune_line="" _prune_rc=0
          # stderr goes to err_claude so a WARN has its cause in the detail.
          _prune_line="$(_claude_prune_plugin_records 2>>"${_DOTFILES_RUN_TMPDIR}/err_claude")" || _prune_rc=$?
          if [[ -n ${_prune_line} ]]; then
            printf '%s\n' "${_prune_line}" | tee -a "${_DOTFILES_RUN_TMPDIR}/err_claude"
          fi
          [[ ${_prune_rc} -eq 2 ]] && _messages+=("plugin record prune: ${_prune_line}")
        fi
      fi
      # The guard runs unconditionally, even after a fatal early-exit --
      # settings.json was still open to writes for whatever ran before the
      # failure (an install during the reconcile, say), so a fatal result
      # must not silently drop the guard's warning.
      local _g_msg
      if _g_msg="$(_claude_settings_guard_check "${_g_before}" "$(_claude_settings_git_state)")"; then
        [[ -n ${_g_msg} ]] && log_info "${_g_msg}"
      else
        _messages+=("${_g_msg}")
      fi
      local _joined="" _m
      for _m in "${_messages[@]}"; do
        _joined+="${_m}; "
      done
      _joined="${_joined%; }"
      if [[ ${_fatal} -eq 1 ]]; then
        printf '%s\n' "${_joined}" > "${_DOTFILES_RUN_TMPDIR}/fail_result_claude"
        _update_record_end "claude" 1
      else
        _update_record_end "claude" 0
        [[ -n ${_joined} ]] && _update_warn "claude" "${_joined}"
      fi
      # Post-update skill security scan — supply chain guard.
      # Advisory: never aborts the update. REVIEW/HOLD findings require human
      # review before using the flagged skill. Re-running does not clear REVIEW.
      if command -v python3 &>/dev/null && [[ -f "${HOME}/.claude/scripts/scan_skills.py" ]]; then
        printf "\n[skill-scan] Scanning updated plugins for malicious content...\n"
        local _scan_rc=0
        python3 "${HOME}/.claude/scripts/scan_skills.py" \
          --plugin-dir "${HOME}/.claude/plugins/cache/" \
          --write-ledger || _scan_rc=$?
        if [[ ${_scan_rc} -eq 2 ]]; then
          printf "\n[skill-scan] HOLD: one or more plugins contain red-flag patterns.\n"
          printf "             Do not use flagged skills until findings are resolved.\n"
        elif [[ ${_scan_rc} -eq 1 ]]; then
          printf "\n[skill-scan] REVIEW: one or more plugins could not be fully analyzed.\n"
          printf "             Human review required — re-running the scanner does not clear this.\n"
        fi
      fi
      # Post-update staleness audit — advisory only; never aborts update.
      # Detects attestations that pre-date the most recent plugin content hash.
      if command -v python3 &>/dev/null && [[ -f "${HOME}/.claude/scripts/plugin_verdicts.py" ]]; then
        python3 "${HOME}/.claude/scripts/plugin_verdicts.py" audit || {
          printf "\n[skill-scan] Stale attestations detected. Re-scan flagged plugins.\n"
        }
      fi
    else
      _update_skip "claude" "claude not installed"
    fi
  else
    _update_skip "claude" "flag not set"
  fi

  # ── plugin-node ───────────────────────────────────────────────────────────
  # `brew upgrade node` deletes the versioned Cellar node that some plugins
  # write into their cached configs (see _claude_plugin_cache_dir), so the
  # repair runs wherever brew or a plugin update just ran.
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_BREW:-} ]] || [[ -n ${UPDATE_CLAUDE:-} ]]; then
    if [[ ! -d "$(_claude_plugin_cache_dir)" ]]; then
      _update_skip "plugin-node" "no Claude plugin cache"
    else
      _update_record_start "plugin-node"
      local _plugin_node_rc=0
      repair_plugin_node_paths > "${_DOTFILES_RUN_TMPDIR}/err_plugin-node" 2>&1 || _plugin_node_rc=$?
      cat "${_DOTFILES_RUN_TMPDIR}/err_plugin-node"
      _update_record_end "plugin-node" 0
      if [[ ${_plugin_node_rc} -ne 0 ]]; then
        _update_warn "plugin-node" "plugin config(s) could not be checked or repaired — see detail"
        _update_write_detail_from_err "plugin-node" "repair output"
      fi
    fi
  else
    _update_skip "plugin-node" "flag not set"
  fi

  # ── terraform-skill (Cursor git checkout; Claude Code uses plugin) ───────────
  # Same trigger as Claude plugins: full update or --claude-only (no claude CLI required).
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_CLAUDE:-} ]]; then
    _update_record_start "terraform-skill"
    install_terraform_skill 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_terraform-skill"
    local _tf_skill_rc="${PIPESTATUS[0]}"
    if [[ ${_tf_skill_rc} -eq 2 ]]; then
      _update_skip "terraform-skill" "not a git checkout — reinstall to enable updates"
    else
      _update_record_end "terraform-skill" "${_tf_skill_rc}"
    fi
  else
    _update_skip "terraform-skill" "flag not set"
  fi

  # ── npm global packages ───────────────────────────────────────────────────
  # Same trigger as Claude plugins: these packages support Claude tooling.
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_CLAUDE:-} ]]; then
    _update_record_start "npm"
    printf "Updating npm global packages\\n"
    # Record FAIL rather than returning: run_update reports per-section status and
    # continues. Silently installing latest would defeat the pins entirely.
    local _npm_bin=""
    if _require_npm_pins && _npm_bin="$(_resolve_npm 2> "${_DOTFILES_RUN_TMPDIR}/err_npm")"; then
      "${_npm_bin}" install -g "jscpd@${JSCPD_VER}" "json2yaml@${JSON2YAML_VER}" \
        "firecrawl-cli@${FIRECRAWL_CLI_VER}" \
        "exa-mcp-server@${EXA_MCP_SERVER_VER}" \
        "firecrawl-mcp@${FIRECRAWL_MCP_VER}" \
        "@upstash/context7-mcp@${CONTEXT7_MCP_VER}" 2>&1 \
        | tee "${_DOTFILES_RUN_TMPDIR}/err_npm"
      local _npm_rc="${PIPESTATUS[0]}"
      if [[ ${_npm_rc} -eq 0 ]]; then
        _npm_jscpd_starts "${_npm_bin}" >> "${_DOTFILES_RUN_TMPDIR}/err_npm" 2>&1 || _npm_rc=1
      fi
      _update_record_end "npm" "${_npm_rc}"
    else
      # The resolver's remedy is in err_npm, which the summary prints for a FAIL.
      _update_record_end "npm" 1
    fi
  else
    _update_skip "npm" "flag not set"
  fi

  # ── Linux system packages ─────────────────────────────────────────────────
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_PKGS:-} ]]; then
    if [[ -n ${LINUX} ]]; then
      _update_record_start "apt"
      update_apt_packages 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_apt"
      local _apt_rc="${PIPESTATUS[0]}"
      _update_record_end "apt" "${_apt_rc}"
      _update_apt_signer_check "${_apt_rc}"
      _update_apt_fetch_check "${_apt_rc}"
      _update_apt_kept_back_check "${_apt_rc}"

      if _snap_available; then
        _update_record_start "snap"
        update_snap_packages 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_snap"
        _update_record_end "snap" "${PIPESTATUS[0]}"
      else
        _update_skip "snap" "snap not installed on this host"
      fi

      if _flatpak_available; then
        _update_record_start "flatpak"
        update_flatpak_packages 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_flatpak"
        local _flatpak_rc="${PIPESTATUS[0]}"
        # rc 2 is a WARN (missing NVIDIA GL extension), not a failure.
        _update_record_end "flatpak" "$(( _flatpak_rc == 2 ? 0 : _flatpak_rc ))"
        if [[ ${_flatpak_rc} -eq 2 ]]; then
          _update_warn "flatpak" "no NVIDIA GL extension for the loaded driver — see detail"
          _update_write_detail_from_err "flatpak" "update output"
        fi
      else
        _update_skip "flatpak" "flatpak not installed on this host"
      fi
    else
      _update_skip "apt"  "not applicable"
      _update_skip "snap" "not applicable"
      _update_skip "flatpak" "not applicable"
    fi
  else
    _update_skip "apt"  "flag not set"
    _update_skip "snap" "flag not set"
    _update_skip "flatpak" "flag not set"
  fi

  # ── mas ───────────────────────────────────────────────────────────────────
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_MAS:-} ]]; then
    if [[ -n ${MACOS} ]]; then
      _update_record_start "mas"
      log_info "Updating mas packages"
      mas upgrade 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_mas"
      _update_record_end "mas" "${PIPESTATUS[0]}"
    else
      _update_skip "mas" "not macOS"
    fi
  else
    _update_skip "mas" "flag not set"
  fi

  # ── pip ───────────────────────────────────────────────────────────────────
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_PIP:-} ]]; then
    if [[ -n ${HAS_DEVTOOLS} ]]; then
      _update_record_start "pip"
      printf "Updating pip3 packages\n"
      export PYENV_ROOT="$HOME/.pyenv"
      export PATH="$PYENV_ROOT/bin:$PYENV_ROOT/shims:$PATH"

      if command -v pyenv >/dev/null 2>&1; then
        eval "$(pyenv init -)"
        eval "$(pyenv virtualenv-init -)" 2>/dev/null || true
      fi

      pyenv shell ansible 2>/dev/null || true
      PYTHON="$(pyenv which python 2>/dev/null || command -v python3)"
      # The venv's own python when there is one: if pyenv cannot resolve it, the fallback
      # above is another interpreter, whose freeze is no rollback for this venv.
      [[ -x "${PYENV_ROOT}/versions/ansible/bin/python" ]] && PYTHON="${PYENV_ROOT}/versions/ansible/bin/python"

      # Skip the section rather than returning: a `return 1` here aborts the
      # whole of run_update, which means no brewfile drift check, no summary,
      # and no state-ledger entry — _update_summary is what writes it. A tool
      # this section needs being absent is a skip, exactly as it is for claude
      # and npm; it is not a reason to lose the run record.
      local _uv
      if ! _uv="$(resolve_uv)"; then
        _update_skip "pip" "uv not installed — run 'brew install uv'"
      else
      # Snapshot the venv BEFORE syncing. uv sync prunes and downgrades, and
      # the pre-sync state is not reproducible from the lock — uv pip install
      # -r of the venv's own freeze fails as unsatisfiable — so reverting this
      # repo does NOT restore it. This file is the only rollback path:
      #   "$PYTHON" -m pip install --no-deps -r <snapshot>
      local _snap_dir _snap _snap_stamp
      _snap_dir="${HOME}/.local/share/dotfiles/venv-snapshots"
      _snap_stamp="$(date -u +%Y%m%dT%H%M%SZ)"
      _snap="${_snap_dir}/ansible-${_snap_stamp}.txt"
      mkdir -p "${_snap_dir}"
      if "$PYTHON" -m pip freeze > "${_snap}" 2>/dev/null && [[ -s "${_snap}" ]]; then
        printf "venv snapshot: %s\n" "${_snap}"
      else
        rm -f "${_snap}"
        printf "WARNING: could not snapshot the venv before syncing\n" >&2
      fi
      # Keep the newest 10; a daily run would otherwise grow without bound.
      find "${_snap_dir}" -maxdepth 1 -name 'ansible-*.txt' -type f 2>/dev/null \
        | sort -r | tail -n +11 | while IFS= read -r _old; do rm -f "${_old}"; done

      {
        uv_sync_venv "${_uv}" "${PYTHON}" "${PYENV_ROOT}/versions/ansible"
      } 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_pip"
      local _pip_rc="${PIPESTATUS[0]}"

      # The summary's pip line reads pip_outdated. Under the lock there is no
      # "outdated" set — the honest equivalent is what the sync actually moved,
      # which uv reports as leading +/- lines. An unchanged run writes an empty
      # file, which the summary already renders as "no changes".
      sed -nE 's/^[[:space:]]*[+-][[:space:]]+([^=[:space:]]+).*/\1/p' \
        "${_DOTFILES_RUN_TMPDIR}/err_pip" 2>/dev/null | sort -u \
        > "${_DOTFILES_RUN_TMPDIR}/pip_outdated" || true

      # Step 5: the verdict ratchets from warning to failure, in the same change
      # that makes the sync above apply the lock. The two are coupled — the venv
      # carried five known conflicts, so failing before the lock landed would
      # have blocked every update run; after it, a conflict is a real defect.
      #
      # Its own advisory section rather than "pip": _update_warn and the timed
      # _update_record_end below both write status_${section}, so warning on
      # "pip" would be overwritten two lines later. Same split as brew-drift
      # beside brew.
      if "$PYTHON" -m pip check > "${_DOTFILES_RUN_TMPDIR}/err_pip-check" 2>&1; then
        _update_ok "pip-check" "no dependency conflicts"
      else
        _update_fail "pip-check" "dependency conflicts reported — see detail"
        _update_write_detail_from_err "pip-check" "FAIL"
      fi
      printf "Updated pip packages\n"
      _update_record_end "pip" "${_pip_rc}"
      fi
    else
      _update_skip "pip" "HAS_DEVTOOLS not set"
    fi
  else
    _update_skip "pip" "flag not set"
  fi

  # ── pyenv-shims ────────────────────────────────────────────────────────────
  # Reports a venv command with no shim. It once caught uutils sort dropping
  # pytest from pyenv's own list (ADR-0032), and a brew upgrade of pyenv or an apt
  # upgrade of coreutils can bring such a defect back, so this section runs
  # whenever brew or pip might have run.
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_BREW:-} ]] || [[ -n ${UPDATE_PIP:-} ]]; then
    local _pyenv_shims_bin
    _pyenv_shims_bin="$(_pyenv_ansible_venv_bin)"
    if [[ ! -d "${_pyenv_shims_bin}" ]]; then
      _update_skip "pyenv-shims" "no ansible venv"
    else
      _update_record_start "pyenv-shims"

      # Resolved ONCE and reused for both the export and the PATH prepend, so
      # they cannot name different roots. Also resolved
      # independently of the pip block above: under --brew-only the pip
      # block never runs, so its own PATH prepend / PYENV_ROOT export
      # cannot be relied on here.
      local _pyenv_root
      _pyenv_root="${_OVERRIDE_PYENV_ROOT:-${PYENV_ROOT:-${HOME}/.pyenv}}"
      export PYENV_ROOT="${_pyenv_root}"
      export PATH="${_pyenv_root}/bin:${_pyenv_root}/shims:${PATH}"

      local _rehash_rc=0 _pyenv_found=1
      if command -v pyenv >/dev/null 2>&1; then
        # A rehash can wait up to 60s for pyenv's own lock
        # (PYENV_REHASH_TIMEOUT); a lock left by a rehash killed under 2
        # minutes earlier is not yet stale (find -mmin +2), so this can
        # legitimately end in rc 1 on an otherwise healthy machine. Never
        # fatal — the rc is recorded below and the section still runs the
        # missing-shim check, which reports the actual consequence.
        pyenv rehash 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_pyenv-shims"
        _rehash_rc="${PIPESTATUS[0]}"
      else
        _pyenv_found=0
        log_warn "pyenv not found on PATH — skipping pyenv rehash"
        printf "pyenv not found on PATH — rehash skipped\n" > "${_DOTFILES_RUN_TMPDIR}/err_pyenv-shims"
      fi
      if [[ ${_rehash_rc} -ne 0 ]]; then
        printf "pyenv rehash exited %d\n" "${_rehash_rc}" >> "${_DOTFILES_RUN_TMPDIR}/err_pyenv-shims"
        # A failed rehash is non-fatal (see above) but must not be
        # invisible: without this, a rehash failure on an otherwise fully
        # shimmed machine rendered [OK] with the failure surfaced nowhere.
        _update_write_detail_from_err "pyenv-shims" "rehash output"
      fi

      local _pyenv_shims_missing _pyenv_shims_missing_rc
      _pyenv_shims_missing="$(_pyenv_missing_shims)"
      _pyenv_shims_missing_rc=$?
      _update_record_end "pyenv-shims" 0
      if [[ ${_pyenv_found} -eq 0 ]]; then
        # The check never ran at all -- distinct from, and worse than, a
        # rehash that ran and failed.
        _update_warn "pyenv-shims" "pyenv not found on PATH — rehash skipped"
        _update_write_detail_from_err "pyenv-shims" "rehash output"
      elif [[ ${_pyenv_shims_missing_rc} -eq 2 ]]; then
        # rc 2 ("no ansible venv") is empty stdout, exactly like "nothing
        # missing" -- discarding the rc is what let those two render
        # identically as a silent [OK].
        _update_warn "pyenv-shims" "ansible venv disappeared during the run (${_pyenv_shims_bin})"
      elif [[ -n "${_pyenv_shims_missing}" ]]; then
        _update_warn "pyenv-shims" "missing shim(s): $(printf '%s' "${_pyenv_shims_missing}" | _update_join)"
        _update_write_detail_from_err "pyenv-shims" "warning output"
      fi
    fi
  else
    _update_skip "pyenv-shims" "flag not set"
  fi

  # ── git-based tools + misc (run_all only) ─────────────────────────────────
  if [[ ${_run_all} -eq 1 ]]; then
    _update_record_start "git-repos"
    sync_git_repos 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_git-repos"
    local _git_repos_rc="${PIPESTATUS[0]}"
    _update_record_end "git-repos" "$(( _git_repos_rc == 2 ? 0 : _git_repos_rc ))"
    if [[ ${_git_repos_rc} -eq 2 ]]; then
      _update_warn "git-repos" "one or more repos skipped, or none synced — see detail"
      _update_write_detail_from_warn "git-repos" "warning output"
    fi

    _update_record_start "legacy-rsync"
    sync_legacy_dirs 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_legacy-rsync"
    local _legacy_rsync_rc="${PIPESTATUS[0]}"
    _update_record_end "legacy-rsync" "$(( _legacy_rsync_rc == 2 ? 0 : _legacy_rsync_rc ))"
    if [[ ${_legacy_rsync_rc} -eq 2 ]]; then
      _update_warn "legacy-rsync" "one or more rsync targets unreachable"
      _update_write_detail_from_err "legacy-rsync" "warning output"
    fi

    # Before git-hooks: the hooks it installs scan for secrets with this binary.
    # rc 2 (this run loaded constants older than the checkout it then pulled)
    # is a WARN, not a FAIL.
    _update_record_start "gitleaks"
    install_gitleaks 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_gitleaks"
    local _gitleaks_rc="${PIPESTATUS[0]}"
    _update_record_end "gitleaks" "$(( _gitleaks_rc == 2 ? 0 : _gitleaks_rc ))"
    if [[ ${_gitleaks_rc} -eq 2 ]]; then
      _update_warn "gitleaks" "dotfiles checkout was behind master; re-run update to install the newly pinned version"
      _update_write_detail_from_err "gitleaks" "warning output"
    fi

    # Must run after git-repos/legacy-rsync: sync_git_repos is what pulls
    # each repo's hook sources, so a sweep placed before it installs the
    # previous cycle's hooks and reports success.
    _update_record_start "git-hooks"
    install_git_hooks_all_repos 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_git-hooks"
    local _git_hooks_rc="${PIPESTATUS[0]}"
    _update_record_end "git-hooks" "$(( _git_hooks_rc == 2 ? 0 : _git_hooks_rc ))"
    if [[ ${_git_hooks_rc} -eq 2 ]]; then
      _update_warn "git-hooks" "gaps or a pinned core.hooksPath — see detail"
      _update_write_detail_from_err "git-hooks" "warning output"
    fi

    # update_aws_cli and update_rust return 0 when they have nothing to do, so the
    # cases where they would do nothing are SKIPs decided here, not OK rows.
    if [[ -z ${HAS_AWS:-} ]]; then
      _update_skip "aws" "HAS_AWS not set"
    elif [[ -z ${MACOS:-} && -z ${LINUX:-} ]]; then
      _update_skip "aws" "not applicable"
    else
      _update_record_start "aws"
      update_aws_cli 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_aws"
      _update_record_end "aws" "${PIPESTATUS[0]}"
    fi

    if [[ -z ${HAS_RUST:-} ]]; then
      _update_skip "rust" "HAS_RUST not set"
    elif [[ -z ${MACOS:-} && -z ${UBUNTU:-} ]]; then
      _update_skip "rust" "not applicable"
    elif ! _resolve_rustup > /dev/null; then
      _update_skip "rust" "rustup not found"
    else
      _update_record_start "rust"
      update_rust 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_rust"
      local _rust_rc="${PIPESTATUS[0]}"
      _update_record_end "rust" "$(( _rust_rc == 2 ? 0 : _rust_rc ))"
      if [[ ${_rust_rc} -eq 2 ]]; then
        _update_warn "rust" "rustup has no usable active toolchain — see detail"
        _update_write_detail_from_err "rust" "warning output"
      fi
    fi

    _update_git_pull "tfenv" "${HOME}/.tfenv"
    _update_git_pull "oh-my-zsh" "${HOME}/.oh-my-zsh"
    _update_git_pull "tpm" "${HOME}/.tmux/plugins/tpm"
    if [[ -f ${HOME}/bin/cht.sh ]] || [[ -f ${HOME}/.zsh.d/_cht ]]; then
      _update_record_start "cheat.sh"
      [[ -f ${HOME}/bin/cht.sh ]]  && printf "Updating cheat.sh\\n"
      [[ -f ${HOME}/.zsh.d/_cht ]] && printf "Updating cheat.sh tab completion\\n"
      # A fetch failure (_cheat_fetch rc 1) is cheat.sh being down or serving
      # an error page; the installed copy is kept, so it WARNs. An install
      # failure (rc 2) is local and FAILs. Subshell exits 1 on any local
      # failure, else 2 on any fetch failure, else 0.
      (
        _rc=0
        if [[ -f ${HOME}/bin/cht.sh ]]; then
          _cheat_fetch https://cht.sh/:cht.sh "${HOME}/bin/cht.sh" 754 '#!' || case $? in
            1) printf "cheat.sh binary fetch failed\\n" >&2; [[ ${_rc} -eq 1 ]] || _rc=2 ;;
            *) printf "cheat.sh binary install failed\\n" >&2; _rc=1 ;;
          esac
        fi
        if [[ -f ${HOME}/.zsh.d/_cht ]]; then
          _cheat_fetch https://cheat.sh/:zsh "${HOME}/.zsh.d/_cht" 644 '#compdef' || case $? in
            1) printf "cheat.sh completion fetch failed\\n" >&2; [[ ${_rc} -eq 1 ]] || _rc=2 ;;
            *) printf "cheat.sh completion install failed\\n" >&2; _rc=1 ;;
          esac
        fi
        exit "${_rc}"
      ) 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_cheat.sh"
      local _cheat_rc="${PIPESTATUS[0]}"
      _update_record_end "cheat.sh" "$(( _cheat_rc == 2 ? 0 : _cheat_rc ))"
      if [[ ${_cheat_rc} -eq 2 ]]; then
        _update_warn "cheat.sh" "fetch failed, installed copy kept — see detail"
        _update_write_detail_from_err "cheat.sh" "warning output"
      fi
    else
      _update_skip "cheat.sh" "not installed"
    fi
    _update_git_pull "zsh-autosuggestions" "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  else
    _update_skip "tfenv" "flag not set"
    _update_skip "oh-my-zsh" "flag not set"
    _update_skip "tpm" "flag not set"
    _update_skip "cheat.sh" "flag not set"
    _update_skip "zsh-autosuggestions" "flag not set"
  fi

  # ── cargo-tools ────────────────────────────────────────────────────────────
  # Deliberately its OWN block, outside the _run_all-only region above, and
  # gated on the same condition as brew itself: --brew-only repairs exactly
  # the failure mode this section exists for -- brew upgrading a linked
  # libgit2/openssl out from under a cargo-installed binary (spec Part 3) --
  # so --brew-only must reach it, unlike update_rust, which sits inside the
  # _run_all-only block and is unreachable from --brew-only. Only its
  # display position in _UPDATE_SECTION_ORDER comes directly after rust.
  # A first run, or a pin bump in lib/constants.sh's CARGO_TOOLS, compiles
  # every absent/older crate from source and can take tens of minutes.
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_BREW:-} ]]; then
    if [[ -z ${HAS_RUST:-} ]]; then
      _update_skip "cargo-tools" "HAS_RUST not set"
    else
      _update_record_start "cargo-tools"
      install_cargo_tools 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_cargo-tools"
      local _cargo_tools_rc="${PIPESTATUS[0]}"
      if [[ ${_cargo_tools_rc} -eq 1 ]]; then
        # rc 1 means install_cargo_tools could not resolve a cargo binary
        # at all -- an ABSENCE, not a failure. Reachable on a fresh mac:
        # `brew "rustup"` is keg-only and nothing in the macOS install path
        # runs `rustup default`/`rustup-init`, so a HAS_RUST box can have
        # no ~/.cargo/bin/cargo yet. Same treatment update_rust already
        # gives the identical condition ("rustup not found; skipping Rust
        # update"; return 0) -- FAIL here would make every future
        # `-t update` on that box exit 1 forever.
        _update_skip "cargo-tools" "cargo not found"
      else
        # rc 2 (some pins failed to install) stays a distinct WARN, so the
        # two cases -- no toolchain at all vs. a toolchain that installed
        # some tools and not others -- remain distinguishable.
        _update_record_end "cargo-tools" "$(( _cargo_tools_rc == 2 ? 0 : _cargo_tools_rc ))"
        if [[ ${_cargo_tools_rc} -eq 2 ]]; then
          _update_warn "cargo-tools" "not every pin installed (a failed install, or cargo below CARGO_MIN_VER) — see detail"
          _update_write_detail_from_err "cargo-tools" "install output"
        fi
      fi
    fi
  else
    _update_skip "cargo-tools" "flag not set"
  fi

  # ── pinned-uv ──────────────────────────────────────────────────────────────
  # Full runs only: the pinned uv is the toolchain the requirements renderings
  # are built with, so it is refreshed with everything else, never by a
  # narrow flag such as --brew-only.
  if [[ ${_run_all} -eq 1 ]]; then
    local _uv_os="${_OVERRIDE_PLATFORM:-$(uname -s)}"
    if [[ -z ${HAS_DEVTOOLS:-} ]]; then
      _update_skip "pinned-uv" "HAS_DEVTOOLS not set"
    elif ! _uv_pinned_asset "${_uv_os}" "${_UNAME_M}" > /dev/null; then
      _update_skip "pinned-uv" "no pinned uv for ${_uv_os} ${_UNAME_M}"
    else
      _update_record_start "pinned-uv"
      # Test seam (precedent: _CARGO_BIN, same BATS gate as the uv URL and
      # digest seams): honoured only under bats, so a production environment
      # variable can never swap the installer.
      local _uv_installer="install_uv_pinned"
      if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_UV_PINNED_INSTALLER:-} ]]; then
        _uv_installer="${_UV_PINNED_INSTALLER}"
      fi
      "${_uv_installer}" 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_pinned-uv"
      local _pinned_uv_rc="${PIPESTATUS[0]}"
      _update_record_end "pinned-uv" "${_pinned_uv_rc}"
    fi
  else
    _update_skip "pinned-uv" "flag not set"
  fi

  # ── elan ───────────────────────────────────────────────────────────────────
  # Full runs only, like pinned-uv: the Lean toolchain manager is refreshed
  # with everything else, never by a narrow flag such as --brew-only.
  if [[ ${_run_all} -eq 1 ]]; then
    local _elan_os="${_OVERRIDE_PLATFORM:-$(uname -s)}"
    if [[ -z ${HAS_DEVTOOLS:-} ]]; then
      _update_skip "elan" "HAS_DEVTOOLS not set"
    elif ! _elan_pinned_asset "${_elan_os}" "${_UNAME_M}" > /dev/null; then
      _update_skip "elan" "no pinned elan for ${_elan_os} ${_UNAME_M}"
    else
      _update_record_start "elan"
      # Test seam, same BATS gate as the pinned-uv installer seam: honoured
      # only under bats, so a production environment variable can never swap
      # the installer.
      local _elan_installer="install_elan_pinned"
      if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_ELAN_PINNED_INSTALLER:-} ]]; then
        _elan_installer="${_ELAN_PINNED_INSTALLER}"
      fi
      "${_elan_installer}" 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_elan"
      local _elan_rc="${PIPESTATUS[0]}"
      _update_record_end "elan" "${_elan_rc}"
    fi
  else
    _update_skip "elan" "flag not set"
  fi

  # ── gems ──────────────────────────────────────────────────────────────────
  if [[ ${_run_all} -eq 1 ]] || [[ -n ${UPDATE_GEMS:-} ]]; then
    _update_record_start "gems"
    printf "updating ruby gems\\n"
    update_gems 2>&1 | tee "${_DOTFILES_RUN_TMPDIR}/err_gems"
    _update_record_end "gems" "${PIPESTATUS[0]}"
  else
    _update_skip "gems" "flag not set"
  fi

  # ── pwsh-modules ──────────────────────────────────────────────────────────
  # Full runs only: the Az and AWS modules are large downloads.
  if [[ ${_run_all} -eq 1 ]]; then
    _update_pwsh_modules_section
  else
    _update_skip "pwsh-modules" "flag not set"
  fi

  # ── drift check ───────────────────────────────────────────────────────────
  _update_check_brewfile_drift

  # ── summary ───────────────────────────────────────────────────────────────
  _update_summary
  local _summary_rc=$?
  trap - INT
  eval "${_saved_traps}"
  return "${_summary_rc}"
}

_fetch_github_latest() {
  local _repo="$1" _hdr=""
  # --noproxy: the 127.0.0.1 test form would otherwise send the bearer
  # token in cleartext to any http_proxy; harmless for the https default.
  local -a _curl_args=(-sf --max-time 10 --noproxy 127.0.0.1)
  # Token goes to curl on stdin (-H @-), not argv, which every uid can read.
  # Capture first: a refused token must stop here, not fall back unauthenticated.
  if [[ -n ${GITHUB_TOKEN:-} ]]; then
    _hdr=$(_github_auth_header "${GITHUB_TOKEN}") || return 1
    _curl_args+=(-H @-)
  fi
  { [[ -n "${_hdr}" ]] && printf '%s\n' "${_hdr}"; } \
    | curl "${_curl_args[@]}" \
      "$(_github_api_base)/repos/${_repo}/releases/latest" \
    | grep '"tag_name"' \
    | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/' \
    | sed 's/^v//'
}

# Vendor release feeds for the go and python3 checks. Both parsers run under
# the system python3, which may be as old as 3.9: only json, re and tuple
# comparison are used (no `match`, no 3.10+ syntax). The body goes to python
# on stdin, not argv. Neither request carries GITHUB_TOKEN or any header.
# Prints the highest stable go release that publishes both Linux tarballs,
# without the "go" prefix; empty output and rc 1 when none qualifies.
_fetch_go_latest() {
  local _body
  _body=$(curl -sf --max-time 10 'https://go.dev/dl/?mode=json') || return 1
  printf '%s' "${_body}" | python3 -c '
import json, re, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
best = None
for entry in data:
    if not isinstance(entry, dict) or entry.get("stable") is not True:
        continue
    version = entry.get("version")
    if not isinstance(version, str):
        continue
    files = entry.get("files")
    if not isinstance(files, list):
        continue
    m = re.match(r"^go([0-9]+)\.([0-9]+)(?:\.([0-9]+))?$", version)
    if not m:
        continue
    names = [f.get("filename") for f in files if isinstance(f, dict)]
    if (version + ".linux-amd64.tar.gz") not in names or (version + ".linux-arm64.tar.gz") not in names:
        continue
    key = (int(m.group(1)), int(m.group(2)), int(m.group(3) or 0))
    if best is None or key > best[0]:
        best = (key, version[2:])
if best is None:
    sys.exit(1)
print(best[1])
'
}

# Prints "<amd64-sha> <arm64-sha>" for stable release go<version>; rc 1 and
# empty output when the release, either linux tarball, or either 64-hex sha256
# is missing, or the feed cannot be fetched or parsed. Feeds _update_go_pin only.
_fetch_go_sha256() {
  local _version="$1" _body
  [[ "${_version}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || return 1
  _body=$(curl -sf --max-time 10 'https://go.dev/dl/?mode=json') || return 1
  printf '%s' "${_body}" | python3 -c '
import json, re, sys
want = "go" + sys.argv[1]
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
for entry in data:
    if not isinstance(entry, dict) or entry.get("stable") is not True or entry.get("version") != want:
        continue
    files = entry.get("files")
    if not isinstance(files, list):
        sys.exit(1)
    shas = {f["filename"]: f.get("sha256") for f in files if isinstance(f, dict) and isinstance(f.get("filename"), str)}
    out = []
    for arch in ("amd64", "arm64"):
        s = shas.get(want + ".linux-" + arch + ".tar.gz")
        if not isinstance(s, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", s):
            sys.exit(1)
        out.append(s)
    print(" ".join(out))
    sys.exit(0)
sys.exit(1)
' "${_version}"
}

# Prints "<highest in SERIES> <highest overall>", or "- <highest overall>"
# when SERIES has no release yet. Empty output and rc 1 when no
# "Python X.Y.Z" name is in the feed.
_fetch_python_latest() {
  local _series="$1" _body
  _body=$(curl -sf --max-time 10 \
    'https://www.python.org/api/v2/downloads/release/?is_published=true&pre_release=false') || return 1
  printf '%s' "${_body}" | python3 -c '
import json, re, sys
series = sys.argv[1]
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
overall = None
in_series = None
for entry in data:
    if not isinstance(entry, dict):
        continue
    m = re.match(r"^Python ([0-9]+)\.([0-9]+)\.([0-9]+)$", str(entry.get("name", "")))
    if not m:
        continue
    key = (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    if overall is None or key > overall:
        overall = key
    if "%d.%d" % key[:2] == series and (in_series is None or key > in_series):
        in_series = key
if overall is None:
    sys.exit(1)
fmt = lambda k: "%d.%d.%d" % k
print((fmt(in_series) if in_series else "-") + " " + fmt(overall))
' "${_series}"
}

# _check_one_pin_version <go|python3> <pinned> -- compares a pin with the
# vendor's release feed, not with the installed binary: both tools are
# installed by a package manager or pyenv whose version this repo does not
# choose, so "installed" says nothing about whether the pin is stale. Needs
# python3 to parse the feeds, so a missing python3 is its own WARN rather than
# a misleading "could not fetch". Pin ahead of the feed is OK (the feed can
# lag a release the pin already tracks).
_check_one_pin_version() {
  local _tool="$1" _pinned="$2"
  local _latest _series_latest="" _overall=""

  if ! command -v python3 &>/dev/null; then
    printf "  [WARN]     %-12s python3 not found; cannot read the release feed\n" "${_tool}"
    return 0
  fi

  if [[ "${_tool}" == "go" ]]; then
    _pinned="${GO_DOWNLOAD_FILENAME#go}"
    _pinned="${_pinned%%.linux-*}"
    if [[ ! "${_pinned}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
      printf "  [WARN]     %-12s could not parse pinned version\n" "${_tool}"
      return 0
    fi
    _latest=$(_fetch_go_latest) || _latest=""
  else
    if [[ ! "${_pinned}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf "  [WARN]     %-12s could not parse pinned version\n" "${_tool}"
      return 0
    fi
    read -r _series_latest _overall < <(_fetch_python_latest "${_pinned%.*}") || true
    if [[ -z "${_overall}" ]]; then
      _latest=""
    elif [[ "${_series_latest}" == "-" ]]; then
      printf "  [WARN]     %-12s no %s release in the feed yet (pinned=%s latest=%s)\n" \
        "${_tool}" "${_pinned%.*}" "${_pinned}" "${_overall}"
      return 0
    else
      _latest="${_series_latest}"
    fi
  fi

  if [[ -z "${_latest}" ]]; then
    printf "  [WARN]     %-12s could not fetch latest version\n" "${_tool}"
    return 0
  fi

  local _rc=0
  if [[ "$(_semver_cmp "${_pinned}" "${_latest}")" == "-1" ]]; then
    printf "  [OUTDATED] %-12s pinned=%-10s latest=%s\n" "${_tool}" "${_pinned}" "${_latest}"
    _rc=1
  else
    printf "  [OK]       %-12s pinned=%-10s latest=%s\n" "${_tool}" "${_pinned}" "${_latest}"
  fi

  if [[ "${_tool}" == "python3" ]]; then
    local _pin_mm="${_pinned%.*}" _overall_mm="${_overall%.*}"
    if [[ "$(_semver_cmp "${_overall_mm}" "${_pin_mm}")" == "1" ]]; then
      printf "  [INFO]     %-12s %s series available (series move: requires-python, uv lock)\n" \
        "${_tool}" "${_overall_mm}"
    fi
  fi
  return "${_rc}"
}

# _check_one_installed_pin <tool> <pinned> <version-cmd> -- compares the
# installed binary with a pin. No network: zizmor is pinned in uv.lock and
# kept out of renovate's automerge rules (a bump still opens a PR, merged by
# hand), so the pin, not upstream, is the reference. A
# mismatch is a WARN (nothing here can be updated by an upstream bump). An
# absent zizmor is a [SKIP], which _tally_cv_out counts: every dev host has
# zizmor installed, so an absence there is a regression worth surfacing.
_check_one_installed_pin() {
  local _tool="$1" _pinned="$2" _cmd="$3"
  if ! command -v "${_tool}" &>/dev/null; then
    printf "  [SKIP]     %-12s not installed\n" "${_tool}"
    return 0
  fi
  local _installed
  _installed=$(${_cmd} 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  if [[ -z "${_installed}" ]]; then
    printf "  [WARN]     %-12s could not parse installed version\n" "${_tool}"
  elif [[ "${_installed}" == "${_pinned}" ]]; then
    printf "  [OK]       %-12s pinned=%-10s installed=%s\n" "${_tool}" "${_pinned}" "${_installed}"
  else
    printf "  [WARN]     %-12s pinned=%-10s installed=%s (differs from pin)\n" "${_tool}" "${_pinned}" "${_installed}"
  fi
  return 0
}

_check_one_version() {
  local _tool="$1" _pinned="$2" _repo="$3" _cmd="$4" _regex="$5"

  if ! command -v "${_tool}" &>/dev/null; then
    printf "  [SKIP]     %-12s not installed\n" "${_tool}"
    return 0
  fi

  local _latest
  _latest=$(_fetch_github_latest "${_repo}")
  if [[ -z "${_latest}" ]]; then
    printf "  [WARN]     %-12s could not fetch latest version\n" "${_tool}"
    return 0
  fi

  local _raw _installed
  _raw=$(${_cmd} 2>&1)
  _installed=$(printf '%s' "${_raw}" | grep -oE "${_regex}" | head -1)

  if [[ -z "${_installed}" ]]; then
    printf "  [WARN]     %-12s could not parse installed version\n" "${_tool}"
    return 0
  fi

  _installed="${_installed#v}"
  # Strip any leading non-numeric prefix (handles golang's "go1.x.y" tag format)
  _latest="${_latest#"${_latest%%[0-9]*}"}"

  if [[ "${_installed}" == "${_latest}" ]]; then
    printf "  [OK]       %-12s pinned=%-10s latest=%s\n" "${_tool}" "${_pinned}" "${_latest}"
    return 0
  else
    printf "  [OUTDATED] %-12s pinned=%-10s latest=%s  installed=%s\n" \
      "${_tool}" "${_pinned}" "${_latest}" "${_installed}"
    return 1
  fi
}

# _check_one_pinned_release <tool> <pinned> <repo> -- compares the PIN with the
# latest GitHub release and never runs the installed binary, so Linux and macOS
# give the same answer for tools whose version is pinned in lib/constants.sh.
_check_one_pinned_release() {
  local _tool="$1" _pinned="$2" _repo="$3"

  local _latest
  _latest=$(_fetch_github_latest "${_repo}")
  if [[ -z "${_latest}" ]]; then
    printf "  [WARN]     %-12s could not fetch latest version\n" "${_tool}"
    return 0
  fi
  _latest="${_latest#"${_latest%%[0-9]*}"}"
  _report_pin_vs_latest "${_tool}" "${_pinned}" "${_latest}"
}

# _check_one_npm_version <package> <pinned> -- compares an npm pin with the
# registry's "latest" tag, the version a bare npm install takes. The packages are not
# asked themselves: exa-mcp-server --version starts a server instead of answering.
_check_one_npm_version() {
  local _package="$1" _pinned="$2" _tool="${1##*/}" _latest
  _latest=$(curl -sf --max-time 10 "https://registry.npmjs.org/-/package/${_package}/dist-tags" 2>/dev/null \
    | grep -oE '"latest": *"[^"]*"' | cut -d'"' -f4)
  if [[ -z "${_latest}" ]]; then
    printf "  [WARN]     %-12s could not fetch latest version\n" "${_tool}"
    return 0
  fi
  _report_pin_vs_latest "${_tool}" "${_pinned}" "${_latest}"
}

# _report_pin_vs_latest <tool> <pinned> <latest> -- prints the verdict line; rc 1
# only for OUTDATED.
_report_pin_vs_latest() {
  local _tool="$1" _pinned="$2" _latest="$3"

  if [[ ! "${_latest}" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
    printf "  [WARN]     %-12s could not parse latest version\n" "${_tool}"
    return 0
  fi

  # Only a NEWER latest is OUTDATED: a pin ahead of latest must not offer a downgrade.
  case "$(_semver_cmp "${_pinned}" "${_latest}")" in
    -1)
      printf "  [OUTDATED] %-12s pinned=%-10s latest=%s\n" "${_tool}" "${_pinned}" "${_latest}"
      return 1
      ;;
    0)
      printf "  [OK]       %-12s pinned=%-10s latest=%s\n" "${_tool}" "${_pinned}" "${_latest}"
      ;;
    *)
      printf "  [WARN]     %-12s pinned=%-10s latest=%s  (pin is newer than latest)\n" \
        "${_tool}" "${_pinned}" "${_latest}"
      ;;
  esac
  return 0
}

_update_url_pins() {
  local _tool="$1" _old="$2" _new="$3" _constants="$4"

  case "${_tool}" in
    go)
      local _old_filename _new_filename
      _old_filename=$(grep '^GO_DOWNLOAD_FILENAME=' "${_constants}" | cut -d'"' -f2)
      # Replace the full semver prefix (e.g. go1.26.1 → go1.27.x)
      _new_filename=$(printf '%s' "${_old_filename}" | \
        sed 's|^go[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.|go'"${_new}"'.|')
      if [[ "${_old_filename}" != "${_new_filename}" ]]; then
        sed -i.bak "s|^GO_DOWNLOAD_FILENAME=\"${_old_filename}\"|GO_DOWNLOAD_FILENAME=\"${_new_filename}\"|" "${_constants}"
        rm -f "${_constants}.bak"
        # GO_DOWNLOAD_URL embeds the filename — replace old filename with new throughout
        sed -i.bak "s|${_old_filename}|${_new_filename}|g" "${_constants}"
        rm -f "${_constants}.bak"
      fi
      ;;
    *)
      # every other tool: no URL vars to update
      ;;
  esac
}

_update_version_pin() {
  local _tool="$1" _var="$2" _old="$3" _new="$4"
  local _constants="${_OVERRIDE_CONSTANTS_PATH:-$(dirname "${BASH_SOURCE[0]}")/../lib/constants.sh}"
  sed -i.bak "s|^${_var}=\"${_old}\"|${_var}=\"${_new}\"|" "${_constants}"
  rm -f "${_constants}.bak"
  _update_url_pins "${_tool}" "${_old}" "${_new}" "${_constants}"
}

# _refresh_pins_bin -- the refresher to run. The override is a bats-only seam;
# the default hangs off DOTFILES_REPO_ROOT, resolved once at source time, because
# a call-time relative BASH_SOURCE answers about the caller's cwd.
_refresh_pins_bin() {
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_OVERRIDE_REFRESH_PINS:-} ]]; then
    printf '%s\n' "${_OVERRIDE_REFRESH_PINS}"
    return 0
  fi
  printf '%s\n' "${DOTFILES_REPO_ROOT}/scripts/refresh-sha256-pins.sh"
}

# _release_pin_constants_path -- the constants file the release-pin writer edits.
# Hangs off DOTFILES_REPO_ROOT (resolved once at source time) for the same reason
# as _refresh_pins_bin.
_release_pin_constants_path() {
  printf '%s\n' "${_OVERRIDE_CONSTANTS_PATH:-${DOTFILES_REPO_ROOT}/lib/constants.sh}"
}

# _update_release_pin <tool> <var> <latest> -- moves a kind/yq/gitleaks version pin and
# its sha256 pins together. Works on a same-directory temp copy and renames it
# over lib/constants.sh only when the version edit and the refresh both
# succeed, so any failure leaves the file byte-identical. Each failure names
# its own step. A crash between mktemp and mv can leave lib/.constants.*
# behind (lib/ cannot trap); .gitignore covers it.
_update_release_pin() {
  local _tool="$1" _var="$2" _latest="$3"
  local _constants
  _constants="$(_release_pin_constants_path)"
  local _refresh
  _refresh="$(_refresh_pins_bin)"

  if [[ ! "${_latest}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf "  %s: refusing pin update: latest version \"%s\" is not X.Y.Z\n" "${_tool}" "${_latest}"
    return 1
  fi
  if [[ -L "${_constants}" ]]; then
    printf "  %s: refusing pin update: %s is a symlink\n" "${_tool}" "${_constants}"
    return 1
  fi

  local _tmp
  if ! _tmp=$(mktemp "$(dirname "${_constants}")/.constants.XXXXXXXX"); then
    printf "  %s: refusing pin update: cannot create a temp file beside %s\n" "${_tool}" "${_constants}"
    return 1
  fi
  if ! { cp -p "${_constants}" "${_tmp}" \
    && sed -i.bak "s|^${_var}=\"[^\"]*\"|${_var}=\"${_latest}\"|" "${_tmp}" \
    && rm -f "${_tmp}.bak" \
    && grep -Fqx "${_var}=\"${_latest}\"" "${_tmp}"; }; then
    rm -f "${_tmp}" "${_tmp}.bak"
    printf "  %s: refusing pin update: could not write %s in %s\n" "${_tool}" "${_var}" "${_tmp}"
    return 1
  fi
  if ! "${_refresh}" --constants "${_tmp}" "${_tool}"; then
    rm -f "${_tmp}"
    printf "  %s: refusing pin update: could not refresh sha256 pins\n" "${_tool}"
    return 1
  fi
  if ! mv -f "${_tmp}" "${_constants}"; then
    rm -f "${_tmp}"
    printf "  %s: refusing pin update: could not replace %s\n" "${_tool}" "${_constants}"
    return 1
  fi
  printf "  Updated %s → %s\n" "${_var}" "${_latest}"
  if [[ "${_tool}" == "gitleaks" ]]; then
    printf "  %s: commit lib/constants.sh and merge the PR, re-pin _PG_GITLEAKS_VERSION in all nine hook stubs in the same rollout, then on each machine run git -C <dotfiles checkout> pull --ff-only followed by ./setup_env.sh -t setup_user (or a full ./setup_env.sh -t update); %s installs beside the old version\n" \
      "${_tool}" "${_latest}"
  else
    printf "  %s: commit lib/constants.sh and merge the PR, then run ./setup_env.sh -t developer on each Linux box to install %s\n" \
      "${_tool}" "${_latest}"
  fi
}

# _update_apt_version_pin <tool> <var> <latest> -- moves a packer/vagrant pin.
# The installer takes the version from apt, so only the *_VER line changes and
# there is no sha256 to refresh. Reads the file back because a sed that matches
# nothing exits 0 and would otherwise report a pin it never wrote. rc 0 written
# and verified, 1 refused or failed (nothing printed as success).
_update_apt_version_pin() {
  local _tool="$1" _var="$2" _latest="$3"
  local _constants
  _constants="$(_release_pin_constants_path)"

  if [[ ! "${_latest}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf "  %s: refusing pin update: latest version \"%s\" is not X.Y.Z\n" "${_tool}" "${_latest}"
    return 1
  fi
  if [[ -L "${_constants}" ]]; then
    printf "  %s: refusing pin update: %s is a symlink\n" "${_tool}" "${_constants}"
    return 1
  fi
  sed -i.bak "s|^${_var}=\"[^\"]*\"|${_var}=\"${_latest}\"|" "${_constants}" || {
    rm -f "${_constants}.bak"
    printf "  %s: pin update failed: could not edit %s\n" "${_tool}" "${_constants}"
    return 1
  }
  rm -f "${_constants}.bak"
  if ! grep -Fqx "${_var}=\"${_latest}\"" "${_constants}"; then
    printf "  %s: pin update failed: %s is not %s in %s\n" "${_tool}" "${_var}" "${_latest}" "${_constants}"
    return 1
  fi
  printf "  Updated %s → %s\n" "${_var}" "${_latest}"
  printf "  %s: commit lib/constants.sh and merge the PR, then run ./setup_env.sh -t developer on each Linux box to install %s\n" \
    "${_tool}" "${_latest}"
  printf "  if it reports %s not found in apt.releases.hashicorp.com, HashiCorp has not published it to apt yet: wait and re-run\n" "${_latest}"
}

# _hand_bump_steps <tool> -- prints what a bump of <tool> edits, for a pin that has a
# checksum or a second copy this tool does not write; rc 1 for any other tool.
_hand_bump_steps() {
  case "$1" in
    uv) printf 'UV_VER, scripts/refresh-sha256-pins.sh uv, and the UV_VER/UV_SHA256 sites in .github/workflows/ci.yml and uv-lock-refresh.yml' ;;
    elan) printf 'ELAN_VER, then scripts/refresh-sha256-pins.sh elan' ;;
    tflint) printf 'TFLINT_VER and its TFLINT_SHA256_* pins in lib/constants.sh (hashes: checksums.txt of the release)' ;;
    tfsec) printf 'TFSEC_VER and its TFSEC_SHA256_* pins in lib/constants.sh (hashes: tfsec_checksums.txt of the release)' ;;
    session-manager-plugin) printf 'SESSION_MANAGER_PLUGIN_VER and its hashes, after checking each .deb against its .deb.sig (steps beside the pin in lib/constants.sh)' ;;
    firecrawl-cli) printf '%s' "FIRECRAWL_CLI_VER and \$FirecrawlCliVersion in powershell/setup_windows.ps1" ;;
    jscpd) printf 'JSCPD_VER together with _JSCPD_VERSION_EXPECTED in ai-config .claude/scripts/duplication_checker.py' ;;
    *) return 1 ;;
  esac
}

_prompt_version_update() {
  local _tool="$1" _var="$2" _pinned="$3" _latest="$4"
  local _reply _steps
  if _steps="$(_hand_bump_steps "${_tool}")"; then
    printf '  %s: bump by hand: %s; then this pin'\''s old values in the tests (git grep -lF %s tests)\n' \
      "${_tool}" "${_steps}" "${_pinned}"
    return 0
  fi
  # NOTE: the shellcheck pin cannot be bumped from here: its pins also live in three places in
  # ci.yml, which this tool does not edit. Say so before any prompt.
  if [[ "${_tool}" == "shellcheck" ]]; then
    printf '  shellcheck: bump by hand: SHELLCHECK_VER, scripts/refresh-sha256-pins.sh shellcheck, and the three SC_VER/SC_SHA256 sites in .github/workflows/ci.yml (darwin hash: gh api repos/koalaman/shellcheck/releases/tags/v<ver> --jq %s; the two linux SC_SHA256 values are SHELLCHECK_SHA256_AMD64 after the refresh)\n' \
      "'.assets[]|select(.name|test(\"darwin.aarch64.tar.xz\"))|.digest|ltrimstr(\"sha256:\")'"
    return 0
  fi
  printf "  Update %s from %s to %s? [y/N] " "${_tool}" "${_pinned}" "${_latest}"
  read -r _reply
  if [[ "${_reply}" =~ ^[Yy]$ ]]; then
    case "${_tool}" in
      go)
        _update_go_pin "${_latest}" || return 1
        printf "  Updated %s → %s\n" "${_var}" "${_latest}"
        ;;
      python3)
        _update_python_pin "${_pinned}" "${_latest}" || return 1
        printf "  Updated %s → %s\n" "${_var}" "${_latest}"
        ;;
      kind|yq|gitleaks)
        _update_release_pin "${_tool}" "${_var}" "${_latest}" || return 1
        ;;
      packer|vagrant)
        _update_apt_version_pin "${_tool}" "${_var}" "${_latest}" || return 1
        ;;
      *)
        _update_version_pin "${_tool}" "${_var}" "${_pinned}" "${_latest}"
        printf "  Updated %s → %s\n" "${_var}" "${_latest}"
        printf "  %s: update this pin's old values in the tests too (git grep -lF %s tests)\n" "${_tool}" "${_pinned}"
        if [[ "${_tool}" == "terraform" ]]; then
          printf "  terraform: this seeds new machines only; where ~/.tfenv/version exists, run tfenv install %s && tfenv use %s\n" "${_latest}" "${_latest}"
        fi
        ;;
    esac
  fi
}

# _update_go_pin <latest> -- GO_VER carries major.minor, GO_DOWNLOAD_FILENAME
# the full release, GO_SHA256_AMD64/ARM64 the tarball digests; all four move
# together or not at all. Reads the constants file back because
# a sed that matches nothing exits 0 and would otherwise report a pin it never
# wrote. rc 0 written and verified, 1 failed.
_update_go_pin() {
  local _latest="$1"
  local _constants="${_OVERRIDE_CONSTANTS_PATH:-$(dirname "${BASH_SOURCE[0]}")/../lib/constants.sh}"
  local _series _want_ver _want_file _tmp

  if [[ ! "${_latest}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    printf "  go: refusing pin update: latest %s is not X.Y.Z\n" "${_latest}"
    return 1
  fi
  _series="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"

  # Fetch before touching anything: a pin without a digest would make the
  # installer refuse the tarball on every machine.
  local _shas="" _amd="" _arm=""
  _shas=$(_fetch_go_sha256 "${_latest}") || _shas=""
  read -r _amd _arm <<< "${_shas}"
  if ! _sha256_pin_ok "${_amd}" || ! _sha256_pin_ok "${_arm}"; then
    printf "  go: refusing pin update: could not get sha256 for %s from the go.dev feed (fetch failed or not listed)\n" "${_latest}"
    return 1
  fi

  # Edit a same-directory copy and move it over the original only after all
  # four pins read back, so a partial edit can never be left in constants.sh.
  _tmp="${_constants}.new.$$"
  cp "${_constants}" "${_tmp}" || return 1
  sed -i.bak "s|^GO_VER=\".*\"|GO_VER=\"${_series}\"|" "${_tmp}"
  rm -f "${_tmp}.bak"
  _update_url_pins "go" "" "${_latest}" "${_tmp}"
  sed -i.bak -e "s|^GO_SHA256_AMD64=\".*\"|GO_SHA256_AMD64=\"${_amd}\"|" \
    -e "s|^GO_SHA256_ARM64=\".*\"|GO_SHA256_ARM64=\"${_arm}\"|" "${_tmp}"
  rm -f "${_tmp}.bak"

  _want_ver="GO_VER=\"${_series}\""
  # shellcheck disable=SC2016 # ${_LINUX_ARCH} is literal text in constants.sh
  _want_file='GO_DOWNLOAD_FILENAME="go'"${_latest}"'.linux-${_LINUX_ARCH}.tar.gz"'
  if ! grep -Fqx "${_want_ver}" "${_tmp}"; then
    rm -f "${_tmp}" "${_tmp}.bak"
    printf "  go: pin update failed: GO_VER is not %s\n" "${_series}"
    return 1
  fi
  if ! grep -Fqx "${_want_file}" "${_tmp}"; then
    rm -f "${_tmp}" "${_tmp}.bak"
    printf "  go: pin update failed: GO_DOWNLOAD_FILENAME is not %s\n" "${_want_file#GO_DOWNLOAD_FILENAME=}"
    return 1
  fi
  if ! grep -Fqx 'GO_SHA256_AMD64="'"${_amd}"'"' "${_tmp}"; then
    rm -f "${_tmp}" "${_tmp}.bak"
    printf "  go: pin update failed: GO_SHA256_AMD64 is not %s\n" "${_amd}"
    return 1
  fi
  if ! grep -Fqx 'GO_SHA256_ARM64="'"${_arm}"'"' "${_tmp}"; then
    rm -f "${_tmp}" "${_tmp}.bak"
    printf "  go: pin update failed: GO_SHA256_ARM64 is not %s\n" "${_arm}"
    return 1
  fi
  if ! mv "${_tmp}" "${_constants}"; then
    rm -f "${_tmp}"
    printf "  go: pin update failed: could not replace %s; it is unchanged\n" "${_constants}"
    return 1
  fi

  printf "  go: after this change merges and each machine pulls: on macOS run brew upgrade go; on Linux run ./setup_env.sh -t developer\n"
  local _installed="" _mm=""
  if command -v go &>/dev/null; then
    [[ "$(go version 2>/dev/null)" =~ go([0-9]+\.[0-9]+(\.[0-9]+)?) ]] && _installed="${BASH_REMATCH[1]}"
    _mm=$(printf '%s' "${_installed}" | cut -d. -f1,2)
  fi
  if [[ -n "${_installed}" && "${_mm}" != "${_series}" ]]; then
    printf "  go: this machine runs %s, outside the new %s series; doctor fails here until go is upgraded\n" \
      "${_installed}" "${_series}"
  fi
  return 0
}

# _update_python_pin <old> <new> -- refuses unless this machine's pyenv can
# build exactly <new> (a stale pyenv, or a feed release pyenv does not list
# yet, would leave the pin unbuildable). rc 0 written and verified, 1 refused
# or failed; the file is untouched on refusal.
_update_python_pin() {
  local _old="$1" _new="$2"
  local _constants="${_OVERRIDE_CONSTANTS_PATH:-$(dirname "${BASH_SOURCE[0]}")/../lib/constants.sh}"

  if ! command -v pyenv &>/dev/null \
    || ! pyenv install --list 2>/dev/null | grep -Eq "^[[:space:]]*${_new//./\\.}\$"; then
    printf "  python3: pyenv on this machine cannot build %s; run brew upgrade pyenv\n" "${_new}"
    return 1
  fi

  sed -i.bak "s|^PYTHON_VER=\"${_old}\"|PYTHON_VER=\"${_new}\"|" "${_constants}"
  rm -f "${_constants}.bak"
  if ! grep -Fqx "PYTHON_VER=\"${_new}\"" "${_constants}"; then
    printf "  python3: pin update failed: PYTHON_VER is not %s\n" "${_new}"
    return 1
  fi

  printf "  python3: after this change merges and each machine pulls: run brew upgrade pyenv, then on macOS pyenv install %s && ./setup_env.sh -t ansible; on Linux ./setup_env.sh -t ansible\n" "${_new}"
  return 0
}

_check_cv_homebrew_install() {
  local _latest _pinned="${HOMEBREW_INSTALL_SHA}"
  _latest=$(curl -sf --max-time 10 \
    "https://api.github.com/repos/Homebrew/install/commits?path=install.sh&per_page=1" \
    2>/dev/null | grep '"sha"' | head -1 | cut -d'"' -f4)
  if [[ -z "${_latest}" ]]; then
    printf "  [WARN]     %-14s could not fetch latest SHA\n" "homebrew-install"
    _warned=$(( _warned + 1 ))
    return 0
  fi
  local _pin_short="${_pinned:0:12}" _latest_short="${_latest:0:12}"
  if [[ "${_pinned}" == "${_latest}" ]]; then
    printf "  [OK]       %-14s pinned=%s latest=%s\n" "homebrew-install" "${_pin_short}" "${_latest_short}"
    _ok=$(( _ok + 1 ))
  else
    printf "  [OUTDATED] %-14s pinned=%s latest=%s\n" "homebrew-install" "${_pin_short}" "${_latest_short}"
    printf "             diff: https://github.com/Homebrew/install/compare/%s...%s\n" "${_pin_short}" "${_latest_short}"
    _outdated=$(( _outdated + 1 ))
  fi
}

# _check_one_cargo_version <crate> <pinned> -- reports a CARGO_TOOLS pin
# against crates.io's current max_stable_version. GitHub releases (what
# _check_one_version above uses) cannot answer for these crates: cargo-audit's
# releases carry monorepo tags (cargo-audit/vX.Y.Z, not a bare vX.Y.Z), and a
# `command -v` probe would SKIP every crate because ~/.cargo/bin is not on the
# non-interactive PATH. crates.io returns 403 to curl's default User-Agent --
# measured from the Studio, `claude` and `workstation` on 2026-09-17 -- and
# 200 with -A, so the header is mandatory, not defensive.
#
# Report-only: unlike _run_cv_check's tools, these pins live in one array
# (lib/constants.sh) rather than in an individual variable, so there is no
# single _var name to hand _prompt_version_update.
_check_one_cargo_version() {
  local _crate="$1" _pinned="$2"
  local _json
  _json=$(curl -sf --max-time 10 -A "dotfiles check-versions (https://github.com/brujack/dotfiles)" \
    "${_CRATES_API:-https://crates.io/api/v1/crates}/${_crate}" 2>/dev/null)
  if [[ -z "${_json}" ]]; then
    printf "  [WARN]     %-20s could not fetch latest version\n" "${_crate}"
    return 0
  fi

  # A non-empty body that doesn't yield a version is a PARSE failure, not a
  # fetch failure -- distinct causes, same as _check_one_version's fetch vs.
  # parse split above. Two real shapes land here: a 404 body (no
  # max_stable_version key at all) and the crate's actual shape for "no
  # stable release", "max_stable_version":null -- neither is quoted, so
  # this regex (which requires quotes) matches neither.
  local _latest
  _latest=$(printf '%s' "${_json}" \
    | grep -oE '"max_stable_version":"[^"]*"' | head -1 | cut -d'"' -f4)
  if [[ -z "${_latest}" ]]; then
    printf "  [WARN]     %-20s could not parse latest version\n" "${_crate}"
    return 0
  fi

  local _cmp
  _cmp="$(_semver_cmp "${_pinned}" "${_latest}")"
  if [[ "${_cmp}" == "-1" ]]; then
    printf "  [OUTDATED] %-20s pinned=%-10s latest=%s\n" "${_crate}" "${_pinned}" "${_latest}"
    return 1
  fi
  printf "  [OK]       %-20s pinned=%-10s latest=%s\n" "${_crate}" "${_pinned}" "${_latest}"
  return 0
}

run_check_versions() {
  local _outdated=0 _skipped=0 _warned=0 _ok=0 _unchecked=0 _token_refused=0

  printf "=== Version Check ===\n\n"

  if [[ -n ${GITHUB_TOKEN:-} ]] && ! _github_auth_header "${GITHUB_TOKEN}" >/dev/null 2>&1; then
    _token_refused=1
  fi

  # _tally_cv_out <tool> <pinned> <var> <out> -- prints and counts one check.
  # The verdict tag decides the count; an [INFO] line never does.
  _tally_cv_out() {
    local _tool="$1" _pinned="$2" _var="$3" _out="$4" _latest
    printf '%s\n' "${_out}"
    if [[ "${_out}" == *"[SKIP]"* ]];       then _skipped=$(( _skipped + 1 ))
    elif [[ "${_out}" == *"[WARN]"* ]];     then _warned=$(( _warned + 1 ))
    elif [[ "${_out}" == *"[OK]"* ]];       then _ok=$(( _ok + 1 ))
    elif [[ "${_out}" == *"[OUTDATED]"* ]]; then
      _outdated=$(( _outdated + 1 ))
      if [[ -n ${UPDATE_VERSIONS:-} ]]; then
        _latest=$(printf '%s' "${_out}" | grep -oE 'latest=[^ ]+' | cut -d= -f2)
        _prompt_version_update "${_tool}" "${_var}" "${_pinned}" "${_latest}"
      fi
    fi
  }

  _run_cv_check() {
    local _tool="$1" _pinned="$2" _repo="$3" _cmd="$4" _regex="$5" _var="$6"
    if [[ ${_token_refused} -eq 1 ]]; then _unchecked=$(( _unchecked + 1 )); return 0; fi
    _tally_cv_out "${_tool}" "${_pinned}" "${_var}" \
      "$(_check_one_version "${_tool}" "${_pinned}" "${_repo}" "${_cmd}" "${_regex}" 2>&1)"
  }

  _run_cv_pinned_release() {
    local _tool="$1" _pinned="$2" _repo="$3" _var="$4"
    if [[ ${_token_refused} -eq 1 ]]; then _unchecked=$(( _unchecked + 1 )); return 0; fi
    _tally_cv_out "${_tool}" "${_pinned}" "${_var}" \
      "$(_check_one_pinned_release "${_tool}" "${_pinned}" "${_repo}" 2>&1)"
  }

  # No GITHUB_TOKEN is sent to npm, so a refused token does not stop these.
  _run_cv_npm() {
    _tally_cv_out "${1##*/}" "$2" "$3" "$(_check_one_npm_version "$1" "$2" 2>&1)"
  }

  _run_cv_pin_check() {
    _tally_cv_out "$1" "$2" "$3" "$(_check_one_pin_version "$1" "$2" 2>&1)"
  }

  _run_cv_pin_check "go"      "${GO_VER}"     "GO_VER"
  _run_cv_pin_check "python3" "${PYTHON_VER}" "PYTHON_VER"
  _run_cv_check "ruby"       "${RUBY_VER}"        "ruby/ruby"           "ruby --version"       "[0-9]+\.[0-9]+\.[0-9]+"    "RUBY_VER"
  # zsh is deliberately absent. Every other tool here is one this repo installs
  # at a version it chooses, so comparing the pin against upstream is actionable.
  # zsh comes from apt or brew, which pick the version -- apt ships 5.9 on both
  # 24.04 and 26.04 while brew ships 5.9.2 -- so an upstream comparison can only
  # ever report OUTDATED at something nobody can act on. Keeping it here would
  # relocate the permanently-red gate rather than remove it: doctor needs the pin
  # to prefix-match every installed zsh (5.9), while this check wants upstream
  # latest (5.9.2), and one constant cannot be both. doctor still floors the
  # version, and _doctor_check_tools still checks zsh is present at all.
  _run_cv_pinned_release "yq"         "${YQ_VER}"         "mikefarah/yq"        "YQ_VER"
  _run_cv_pinned_release "shellcheck" "${SHELLCHECK_VER}" "koalaman/shellcheck" "SHELLCHECK_VER"
  _run_cv_pinned_release "vagrant"    "${VAGRANT_VER}"    "hashicorp/vagrant"   "VAGRANT_VER"
  _run_cv_pinned_release "packer"     "${PACKER_VER}"     "hashicorp/packer"    "PACKER_VER"
  # By the pin: setup_user and update install GITLEAKS_VER per version under
  # ~/.local/share/dotfiles/pinned, and CI downloads and verifies it.
  _run_cv_pinned_release "gitleaks"   "${GITLEAKS_VER}"   "gitleaks/gitleaks"   "GITLEAKS_VER"
  _run_cv_pinned_release "kind"       "${KIND_VER}"       "kubernetes-sigs/kind" "KIND_VER"
  _run_cv_pinned_release "uv"         "${UV_VER}"         "astral-sh/uv"        "UV_VER"
  _run_cv_pinned_release "elan"       "${ELAN_VER}"       "leanprover/elan"     "ELAN_VER"
  _run_cv_pinned_release "tflint"     "${TFLINT_VER}"     "terraform-linters/tflint" "TFLINT_VER"
  _run_cv_pinned_release "tfsec"      "${TFSEC_VER}"      "aquasecurity/tfsec"  "TFSEC_VER"
  _run_cv_pinned_release "terraform"  "${TERRAFORM_VER}"  "hashicorp/terraform" "TERRAFORM_VER"
  _run_cv_pinned_release "session-manager-plugin" "${SESSION_MANAGER_PLUGIN_VER}" "aws/session-manager-plugin" "SESSION_MANAGER_PLUGIN_VER"
  _run_cv_npm "@upstash/context7-mcp" "${CONTEXT7_MCP_VER}"   "CONTEXT7_MCP_VER"
  _run_cv_npm "exa-mcp-server"        "${EXA_MCP_SERVER_VER}" "EXA_MCP_SERVER_VER"
  _run_cv_npm "firecrawl-cli"         "${FIRECRAWL_CLI_VER}"  "FIRECRAWL_CLI_VER"
  _run_cv_npm "firecrawl-mcp"         "${FIRECRAWL_MCP_VER}"  "FIRECRAWL_MCP_VER"
  _run_cv_npm "jscpd"                 "${JSCPD_VER}"          "JSCPD_VER"
  _run_cv_npm "json2yaml"             "${JSON2YAML_VER}"      "JSON2YAML_VER"
  _check_cv_homebrew_install
  _tally_cv_out "zizmor" "${ZIZMOR_VER}" "ZIZMOR_VER" \
    "$(_check_one_installed_pin "zizmor" "${ZIZMOR_VER}" "zizmor --version" 2>&1)"

  local _cargo_pin _cargo_crate _cargo_version _cargo_out
  for _cargo_pin in "${CARGO_TOOLS[@]}"; do
    _cargo_crate="${_cargo_pin%@*}"
    _cargo_version="${_cargo_pin##*@}"
    _cargo_out=$(_check_one_cargo_version "${_cargo_crate}" "${_cargo_version}" 2>&1)
    printf '%s\n' "${_cargo_out}"
    if [[ "${_cargo_out}" == *"[WARN]"* ]];       then _warned=$(( _warned + 1 ))
    elif [[ "${_cargo_out}" == *"[OUTDATED]"* ]]; then _outdated=$(( _outdated + 1 ))
    elif [[ "${_cargo_out}" == *"[OK]"* ]];       then _ok=$(( _ok + 1 ))
    fi
  done

  if [[ ${_token_refused} -eq 1 ]]; then
    printf "  [WARN]     GITHUB_TOKEN contains a line break -- the %d checks that send it were not run; fix the variable\n" "${_unchecked}"
  fi

  printf "\n%d outdated, %d skipped, %d warnings, %d OK" \
    "${_outdated}" "${_skipped}" "${_warned}" "${_ok}"
  [[ ${_unchecked} -gt 0 ]] && printf ", %d not checked" "${_unchecked}"
  printf "\n"

  # A refused token outranks "outdated" (rc 1): the caller cannot act on a
  # version verdict that skipped some of its inputs.
  [[ ${_token_refused} -eq 1 ]] && return 2
  [[ ${_outdated} -eq 0 ]]
}

# ── Ledger integration ─────────────────────────────────────────────────────────

# Warn, then show the stderr lines that say why. The cause sits near the top
# (git prints it before "fatal:"; ledger.py's traceback follows git's own
# "fatal:" line) and ledger.py's own "ERROR:" line comes last, so keep the
# first 3 non-empty lines and the last one.
_ledger_warn_with_cause() {
  local _msg="$1" _err="$2" _line
  local -a _lines=() _pick=()
  log_warn "${_msg}"
  while IFS= read -r _line; do
    [[ "${_line}" =~ ^[[:space:]]*$ ]] && continue
    _lines+=("${_line}")
  done <<< "${_err}"
  if [[ ${#_lines[@]} -eq 0 ]]; then
    log_warn "  (no stderr output)"
    return 0
  fi
  if [[ ${#_lines[@]} -le 4 ]]; then
    _pick=("${_lines[@]}")
  else
    _pick=("${_lines[@]:0:3}" "${_lines[${#_lines[@]}-1]}")
  fi
  for _line in "${_pick[@]}"; do
    log_warn "  ${_line}"
  done
  return 0
}

ensure_state_ledger() {
  local _dir="${_OVERRIDE_STATE_LEDGER_DIR:-${HOME}/.local/share/state-ledger}"
  local _url="git@github.com:brujack/state-ledger.git"
  local _err

  if _git_is_valid_repo "${_dir}"; then
    _err=$(GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_noenv -C "${_dir}" pull --ff-only 2>&1 >/dev/null) \
      || _ledger_warn_with_cause "state-ledger pull failed — continuing without ledger sync" "${_err}"
  else
    if [[ -e "${_dir}" ]]; then
      _git_move_aside "${_dir}" || { log_warn "continuing without ledger"; return 0; }
    fi
    _err=$(GIT_SSH_COMMAND="$(_git_ssh_opts)" _git_noenv clone "${_url}" "${_dir}" 2>&1 >/dev/null) \
      || { _ledger_warn_with_cause "state-ledger clone failed — continuing without ledger" "${_err}"; return 0; }
  fi

  if [[ -x "${_dir}/scripts/ledger.py" ]]; then
    _err=$("${_dir}/scripts/ledger.py" init 2>&1 >/dev/null) \
      || _ledger_warn_with_cause "ledger init failed — continuing" "${_err}"
  fi

  return 0
}

ledger_write_entry() {
  local _json="${1:?ledger_write_entry: json payload required}"
  # _dry_run_active: see lib/helpers.sh
  if _dry_run_active; then
    printf "[DRY RUN] ledger write (entry suppressed)\n"
    return 0
  fi
  # LEDGER_BIN is an operator/test override, checked first: command -v is
  # otherwise checked before the ${HOME} fallback below, so redirecting HOME
  # alone cannot force resolution to a fixture on a machine that already has
  # a real ledger on PATH (both Linux dev boxes do).
  local _ledger_bin="${LEDGER_BIN:-}"
  [[ -n "${_ledger_bin}" && ! -x "${_ledger_bin}" ]] && _ledger_bin=""
  [[ -z "${_ledger_bin}" ]] && _ledger_bin="$(command -v ledger 2>/dev/null)"
  [[ -z "${_ledger_bin}" && -x "${HOME}/.local/bin/ledger" ]] && \
    _ledger_bin="${HOME}/.local/bin/ledger"
  if [[ -z "${_ledger_bin}" ]]; then
    printf "WARNING: ledger binary not found — skipping ledger write\n" >&2
    return 0
  fi
  local _rc
  # ledger's own git pull/push has no BatchMode or timeout, and _run_or_exit
  # writes exactly when ssh may already be broken: bound it like the other
  # dotfiles ssh git calls (_git_ssh_opts), so it cannot prompt and a dead
  # host fails within ConnectTimeout; ledger spools what it cannot push.
  printf '%s' "${_json}" | GIT_SSH_COMMAND="$(_git_ssh_opts)" "${_ledger_bin}" write
  _rc=$?
  if [[ ${_rc} -eq 2 ]]; then
    printf "WARNING: ledger write spooled (unreachable)\n" >&2
    return 2
  fi
  return ${_rc}
}
