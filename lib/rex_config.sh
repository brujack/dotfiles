#!/usr/bin/env bash
# Rex configuration: links config/rex/init.lua (every HAS_DEVTOOLS host) and
# config/rex/clients.lua (REX_CLIENT_HOSTS only) into ~/.config/rex, links the
# managed theme, and warns when `rex config check` rejects the result.
#
# Seams: _REX_CONFIG_HOST (host name, default `hostname -s`) and _REX_BIN (via
# _bats_seam: honoured only under bats).

# install_rex_config: returns 1 when a link cannot be made, 0 otherwise. A failing
# config check only WARNs: the files are already linked and the operator needs the
# remedy line, not a failed setup_user.
install_rex_config() {
  local _root="${PERSONAL_GITREPOS}/${DOTFILES}"
  local _dir="${HOME}/.config/rex"
  local _host="${_REX_CONFIG_HOST:-$(hostname -s)}"
  local _rex _h _client=0 _rc=0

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

  _rex="$(_bats_seam "${_REX_BIN:-}" rex)"
  if [[ -n ${HAS_DEVTOOLS:-} ]] && command -v "${_rex}" > /dev/null 2>&1; then
    "${_rex}" --autostart=false config check < /dev/null > /dev/null 2>&1 \
      || log_warn "rex: config check failed — run: rex config check"
  fi
  return "${_rc}"
}

# Dispatcher: the rex client-link and host checks are added here.
_doctor_check_rex_config() {
  return 0
}
