#!/usr/bin/env bash
# Rex configuration: links config/rex/init.lua (every HAS_DEVTOOLS host) and
# config/rex/clients.lua (REX_CLIENT_HOSTS only) into ~/.config/rex, links the
# managed theme, and warns when `rex config check` rejects the result.
#
# Seams: _REX_CONFIG_HOST (host name, default `hostname -s`) and _REX_BIN (via
# _bats_seam: honoured only under bats).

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
  return "${_rc}"
}

# Dispatcher: the rex client-link and host checks are added here.
_doctor_check_rex_config() {
  return 0
}
