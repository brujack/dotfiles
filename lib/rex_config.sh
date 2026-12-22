#!/usr/bin/env bash
# Rex configuration: links config/rex/init.lua (every HAS_DEVTOOLS host) and
# config/rex/clients.lua (REX_CLIENT_HOSTS only) into ~/.config/rex, links the
# managed theme, and warns when `rex config check` rejects the result.
#
# Seams: _REX_CONFIG_HOST (host name, default `hostname -s`) and _REX_BIN (via
# _bats_seam: honoured only under bats). On a REX_CLIENT_HOSTS Mac it also applies the
# tracked Rex.app preferences (config/rex/app-settings); seams _REX_APP_PGREP,
# _DEFAULTS_BIN and _REX_APP_PLIST name binaries/paths and are honoured only under bats.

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

# install_rex_config: returns 1 when a link cannot be made, 0 otherwise. A failing
# config check only WARNs: the files are already linked and the operator needs the
# remedy line, not a failed setup_user.
install_rex_config() {
  local _root="${PERSONAL_GITREPOS}/${DOTFILES}"
  local _dir="${HOME}/.config/rex"
  local _host="${_REX_CONFIG_HOST:-$(hostname -s)}"
  local _rex _err _h _client=0 _rc=0

  # Theme: every host, as it was when setup_dotfile_symlinks owned the link.
  run_cmd mkdir -p "${_dir}/themes" || return 1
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

# Prints the preferences plist path. Seam: _REX_APP_PLIST (honoured only under bats).
_rex_app_plist() {
  _bats_seam "${_REX_APP_PLIST:-}" "${HOME}/Library/Preferences/com.superlogical.rex.plist"
}

# Runs lib/rex_app_settings.py <verb> against the tracked settings and theme.
# Prints its stdout; returns its exit status (2 = unreadable input).
_rex_app_settings_py() {
  local _root="${PERSONAL_GITREPOS}/${DOTFILES}"
  python3 -I "${_root}/lib/rex_app_settings.py" "$1" "${_root}/config/rex/app-settings" \
    "${_root}/config/rex/green-on-black.theme.json" "$(_rex_app_plist)" < /dev/null
}

# install_rex_app_settings: makes Rex.app's preferences match config/rex/app-settings
# on a client Mac. Writes nothing while Rex.app runs (it would overwrite the plist
# on quit). Records from `plan` are key<TAB>type<TAB>value, split without eval.
# Seams (via _bats_seam): _REX_APP_PGREP, _DEFAULTS_BIN, _REX_APP_PLIST.
install_rex_app_settings() {
  local _pgrep _defaults _plan _key _type _value _rc=0
  _rex_app_client_host || return 0
  _pgrep="$(_bats_seam "${_REX_APP_PGREP:-}" pgrep)"
  _defaults="$(_bats_seam "${_DEFAULTS_BIN:-}" defaults)"
  if "${_pgrep}" -x Rex > /dev/null 2>&1; then
    log_warn "rex: quit Rex.app and re-run setup_user"
    return 0
  fi
  _plan="$(_rex_app_settings_py plan)" || {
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

# Doctor: WARN once per config/rex/app-settings key that differs in Rex.app's preferences.
_doctor_check_rex_app_settings() {
  local _diff _key _n=0
  _rex_app_client_host || return 0
  if ! _diff="$(_rex_app_settings_py diff 2>&1)"; then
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

# Dispatcher: the rex client-link and host checks are added here.
_doctor_check_rex_config() {
  _doctor_check_rex_app_settings
  return 0
}
