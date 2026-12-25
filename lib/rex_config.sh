#!/usr/bin/env bash
# Rex configuration: links config/rex/init.lua (every HAS_DEVTOOLS host) and
# config/rex/clients.lua (REX_CLIENT_HOSTS only) into ~/.config/rex, links the
# managed theme, and warns when `rex config check` rejects the result.
#
# Seams: _REX_CONFIG_HOST (host name, default `hostname -s`) and _REX_BIN (via
# _bats_seam: honoured only under bats). On a REX_CLIENT_HOSTS Mac it also applies the
# tracked Rex.app preferences (config/rex/app-settings), which returns 1 on a failed
# `defaults write` or when it cannot tell whether Rex.app runs; seams _REX_APP_PGREP
# and _DEFAULTS_BIN name binaries and are honoured only under bats.

# Prints the rex CLI to run: `rex` on PATH, else the CLI bundled in Rex.app on macOS
# (the path contains spaces, so callers quote it). Prints nothing when neither exists.
# Seams: _REX_BIN replaces the PATH lookup (via _bats_seam), _REX_APP_CLI the bundle path
# (honoured only under bats, empty there when unset).
_rex_config_cli() {
  local _path _app
  _path="$(_bats_seam "${_REX_BIN:-}" rex)"
  # Under bats an unset seam fails closed: a test must never reach a real Rex.app.
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    _app="${_REX_APP_CLI:-}"
  else
    _app="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
  fi
  if command -v "${_path}" > /dev/null 2>&1; then
    printf '%s' "${_path}"
  elif [[ -n ${MACOS:-} && -n ${_app} && -x ${_app} ]]; then
    printf '%s' "${_app}"
  fi
  return 0
}

# install_rex_config: returns 1 when a link or the config directory cannot be made or
# the Rex.app preference step fails (defaults write failed, pgrep unusable), else 0. A failing
# config check only WARNs: the files are already linked and the operator needs the
# remedy line, not a failed setup_user.
install_rex_config() {
  local _root="${PERSONAL_GITREPOS}/${DOTFILES}"
  local _dir="${HOME}/.config/rex"
  local _host="${_REX_CONFIG_HOST:-$(hostname -s)}"
  local _rex _err _h _client=0 _rc=0

  # Theme: every host, as it was when setup_dotfile_symlinks owned the link. A
  # failed mkdir skips the links but not the preference step below.
  if run_cmd mkdir -p "${_dir}/themes"; then
    safe_link "${_root}/.config/rex/themes/green-on-black" "${_dir}/themes/green-on-black" || _rc=1

    if [[ -n ${HAS_DEVTOOLS:-} ]]; then
      safe_link "${_root}/config/rex/init.lua" "${_dir}/init.lua" || _rc=1
      for _h in ${REX_CLIENT_HOSTS}; do
        [[ ${_h} == "${_host}" ]] && _client=1
      done
      if [[ ${_client} -eq 1 ]]; then
        safe_link "${_root}/config/rex/clients.lua" "${_dir}/clients.lua" || _rc=1
      fi
    fi
  else
    _rc=1
  fi

  if [[ -n ${HAS_DEVTOOLS:-} ]]; then
    _rex="$(_rex_config_cli)"
    if [[ -z ${_rex} ]]; then
      log_info "rex: CLI not found; config not checked"
    elif ! _err="$("${_rex}" --autostart=false config check 2>&1 > /dev/null < /dev/null)"; then
      log_warn "rex: config check failed — run: rex config check${_err:+ (last output: $(printf '%s' "${_err}" | tail -n 3 | tr '\n' ' '))}"
    fi
  fi
  install_rex_app_settings || _rc=1
  return "${_rc}"
}

# True (0) when this is a macOS host named in REX_CLIENT_HOSTS (exact match).
_rex_app_client_host() {
  local _host="${_REX_CONFIG_HOST:-$(hostname -s)}" _h
  [[ -n ${MACOS:-} ]] || return 1
  for _h in ${REX_CLIENT_HOSTS}; do
    [[ ${_h} == "${_host}" ]] && return 0
  done
  return 1
}

readonly _REX_FIRST_LAUNCH_MSG="launch Rex.app once, finish onboarding, quit, then re-run setup_user"

# Runs lib/rex_app_settings.py <verb> on the live preferences (cfprefsd's view,
# via `defaults export`, not the on-disk file). Prints the program's stdout.
# Returns 0 done, 3 first launch not finished (domain absent or no
# Onboarding.firstRun), 2 anything unreadable (message on stderr).
_rex_app_settings_py() {
  local _root="${PERSONAL_GITREPOS}/${DOTFILES}"
  local _defaults _xml _rc=0
  _defaults="$(_bats_seam "${_DEFAULTS_BIN:-}" defaults)"
  _xml="$("${_defaults}" export com.superlogical.rex - 2>&1 < /dev/null)" || _rc=$?
  if [[ ${_rc} -ne 0 ]]; then
    if [[ ${_xml} == *"does not exist"* ]]; then
      printf 'domain com.superlogical.rex does not exist\n' >&2
      return 3
    fi
    printf 'defaults export failed (exit %d): %s\n' "${_rc}" "${_xml}" >&2
    return 2
  fi
  printf '%s\n' "${_xml}" | python3 -I "${_root}/lib/rex_app_settings.py" "$1" \
    "${_root}/config/rex/app-settings" "${_root}/config/rex/green-on-black.theme.json" -
}

# install_rex_app_settings: makes Rex.app's preferences match config/rex/app-settings
# on a client Mac. Fails closed: writes nothing while Rex.app runs (it would overwrite
# the plist on quit), when it cannot tell whether it runs, or before its first launch
# finished (Onboarding.firstRun absent; never written here). While Rex.app runs it asks
# for a quit only when the preferences do not already match. Returns 0 when it wrote or
# deliberately waited, 1 when it could not decide or a defaults write failed. Records
# from `plan` are key<TAB>type<TAB>value, split without eval.
# Seams (via _bats_seam): _REX_APP_PGREP, _DEFAULTS_BIN.
install_rex_app_settings() {
  local _pgrep _defaults _plan _key _type _value _rc=0 _prc=0
  _rex_app_client_host || return 0
  _pgrep="$(_bats_seam "${_REX_APP_PGREP:-}" pgrep)"
  _defaults="$(_bats_seam "${_DEFAULTS_BIN:-}" defaults)"
  "${_pgrep}" -x Rex > /dev/null 2>&1 || _prc=$?
  case "${_prc}" in
    0)
      # A failed read also asks for a quit: the next run, without Rex.app, prints the cause.
      if ! _plan="$(_rex_app_settings_py plan 2> /dev/null)" || [[ -n ${_plan} ]]; then
        log_warn "rex: quit Rex.app and re-run setup_user"
      fi
      return 0
      ;;
    1) ;;
    *)
      log_warn "rex: cannot tell whether Rex.app is running (pgrep exit ${_prc}); wrote nothing"
      return 1
      ;;
  esac
  _plan="$(_rex_app_settings_py plan)" || {
    _prc=$?
    if [[ ${_prc} -eq 3 ]]; then
      log_warn "rex: ${_REX_FIRST_LAUNCH_MSG}"
      return 0
    fi
    log_warn "rex: cannot plan Rex.app preferences (rex_app_settings.py failed)"
    return 1
  }
  while IFS=$'\t' read -r _key _type _value; do
    [[ -n ${_key} ]] || continue
    if ! "${_defaults}" write com.superlogical.rex "${_key}" "-${_type}" "${_value}" < /dev/null; then
      log_warn "rex: defaults write failed for ${_key}"
      _rc=1
    fi
  done <<< "${_plan}"
  return "${_rc}"
}

# Doctor: WARN once per config/rex/app-settings key that differs in Rex.app's
# preferences, or once in total before Rex.app's first launch finished.
_doctor_check_rex_app_settings() {
  local _diff _key _n=0 _rc=0
  _rex_app_client_host || return 0
  _diff="$(_rex_app_settings_py diff 2>&1)" || _rc=$?
  if [[ ${_rc} -eq 3 ]]; then
    doctor_warn "rex-app" "${_REX_FIRST_LAUNCH_MSG}"
    return 0
  elif [[ ${_rc} -ne 0 ]]; then
    doctor_warn "rex-app" "cannot compare preferences with config/rex/app-settings: ${_diff}"
    return 0
  fi
  while IFS= read -r _key; do
    [[ -n ${_key} ]] || continue
    _n=$(( _n + 1 ))
    doctor_warn "rex-app" "${_key} differs from config/rex/app-settings — run: quit Rex.app; ./setup_env.sh -t setup_user"
  done <<< "${_diff}"
  [[ ${_n} -eq 0 ]] && doctor_pass "rex-app: preferences match config/rex/app-settings"
  return 0
}

# FAIL on a REX_CLIENT_HOSTS Mac when ~/.config/rex/clients.lua is not the symlink to this
# repo's config/rex/clients.lua. WARN on any other host where it still is (stale after the
# host left REX_CLIENT_HOSTS).
_doctor_check_rex_client_link() {
  local _link="${HOME}/.config/rex/clients.lua"
  local _src="${PERSONAL_GITREPOS}/${DOTFILES}/config/rex/clients.lua"
  local _host="${_REX_CONFIG_HOST:-$(hostname -s)}" _h _listed=0 _ours=0
  [[ -L ${_link} && "$(readlink "${_link}")" == "${_src}" ]] && _ours=1
  for _h in ${REX_CLIENT_HOSTS}; do
    [[ ${_h} == "${_host}" ]] && _listed=1
  done
  # shellcheck disable=SC2088 # the literal ~ is the operator-facing path in both messages below, not a path to expand
  if _rex_app_client_host; then
    [[ ${_ours} -eq 1 ]] \
      || doctor_fail "rex" "~/.config/rex/clients.lua is not this repo's link — run: ./setup_env.sh -t setup_user"
  elif [[ ${_listed} -eq 0 && ${_ours} -eq 1 ]]; then
    doctor_warn "rex" "~/.config/rex/clients.lua is linked on a non-client host — remove it"
  fi
  return 0
}

# Dispatcher for the rex doctor checks.
_doctor_check_rex_config() {
  _doctor_check_rex_client_link
  _doctor_check_rex_app_settings
  return 0
}
