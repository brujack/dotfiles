#!/usr/bin/env bats

# Covers config/rex/init.lua, config/rex/clients.lua and lib/rex_config.sh:
# install_rex_config (links, config-check WARN, theme link) and the
# _doctor_check_rex_config dispatcher.
#
# `rex` is reached only through the _REX_BIN seam to a recording stub; HOME is a
# fixture; the host name comes from _REX_CONFIG_HOST. No test runs a real rex or
# reads a real ~/.config/rex. The Lua files are checked with static greps because
# CI has no Lua interpreter.

load '../helpers/common.bash'

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  load_setup_env
  load_mocks
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  PERSONAL_GITREPOS="$(dirname "${REPO_ROOT}")"
  DOTFILES="$(basename "${REPO_ROOT}")"
  export PERSONAL_GITREPOS DOTFILES
  unset MACOS LINUX UBUNTU
  export HAS_DEVTOOLS=1
  export _REX_CONFIG_HOST="claude"

  export REX_CALLS="${BATS_TEST_TMPDIR}/rex-calls"
  : > "${REX_CALLS}"
  export _REX_BIN="${BATS_TEST_TMPDIR}/rex-stub"
  cat > "${_REX_BIN}" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${REX_CALLS}"
exit "${MOCK_REX_CHECK_EXIT:-0}"
STUB
  chmod +x "${_REX_BIN}"
  unset MOCK_REX_CHECK_EXIT
}

teardown() {
  assert_no_real_root_paths || return 1
}

@test "init.lua is linked to ~/.config/rex/init.lua on a HAS_DEVTOOLS host" {
  run install_rex_config
  [ "$status" -eq 0 ]
  [[ -L "${HOME}/.config/rex/init.lua" ]]
  [ "$(readlink "${HOME}/.config/rex/init.lua")" = "${REPO_ROOT}/config/rex/init.lua" ]
}

@test "init.lua is not linked without HAS_DEVTOOLS" {
  unset HAS_DEVTOOLS
  run install_rex_config
  [ "$status" -eq 0 ]
  [[ ! -e "${HOME}/.config/rex/init.lua" && ! -L "${HOME}/.config/rex/init.lua" ]]
}

@test "clients.lua is linked on studio" {
  _REX_CONFIG_HOST=studio run install_rex_config
  [ "$status" -eq 0 ]
  [ "$(readlink "${HOME}/.config/rex/clients.lua")" = "${REPO_ROOT}/config/rex/clients.lua" ]
}

@test "clients.lua is linked on reception-1" {
  _REX_CONFIG_HOST=reception-1 run install_rex_config
  [ "$status" -eq 0 ]
  [[ -L "${HOME}/.config/rex/clients.lua" ]]
}

@test "clients.lua is not linked on claude" {
  _REX_CONFIG_HOST=claude run install_rex_config
  [ "$status" -eq 0 ]
  [[ ! -e "${HOME}/.config/rex/clients.lua" && ! -L "${HOME}/.config/rex/clients.lua" ]]
}

@test "REX_CLIENT_HOSTS names exactly the six client hostnames" {
  [ "${REX_CLIENT_HOSTS}" = "studio studio-1 laptop laptop-1 reception reception-1" ]
}

@test "rex config check runs with --autostart=false config check" {
  run install_rex_config
  [ "$status" -eq 0 ]
  [ "$(cat "${REX_CALLS}")" = "--autostart=false config check" ]
}

@test "a failing rex config check WARNs with the remedy" {
  MOCK_REX_CHECK_EXIT=1 run install_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" == *"rex: config check failed — run: rex config check"* ]]
}

@test "a passing rex config check is silent" {
  run install_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" != *"config check failed"* ]]
}

@test "no rex binary: no check, no WARN, links still made" {
  export _REX_BIN="${BATS_TEST_TMPDIR}/absent-rex"
  run install_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" != *"config check failed"* ]]
  [[ -L "${HOME}/.config/rex/init.lua" ]]
}

@test "the green-on-black theme is linked on every host, without HAS_DEVTOOLS" {
  unset HAS_DEVTOOLS
  run install_rex_config
  [ "$status" -eq 0 ]
  [ "$(readlink "${HOME}/.config/rex/themes/green-on-black")" = \
    "${REPO_ROOT}/.config/rex/themes/green-on-black" ]
}

@test "install_rex_config is idempotent: a second run changes no link" {
  _REX_CONFIG_HOST=studio run install_rex_config
  [ "$status" -eq 0 ]
  local _before
  _before="$(find "${HOME}/.config/rex" -type l -exec readlink {} + | LC_ALL=C sort)"
  _REX_CONFIG_HOST=studio run install_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" != *"Backing up"* ]]
  [ "$(find "${HOME}/.config/rex" -type l -exec readlink {} + | LC_ALL=C sort)" = "${_before}" ]
}

@test "_doctor_check_rex_config is a dispatcher returning 0" {
  run _doctor_check_rex_config
  [ "$status" -eq 0 ]
}

@test "run_doctor lists _doctor_check_rex_config after _doctor_check_rex_server" {
  run awk '/^  _doctor_check_rex_server$/{s=NR} /^  _doctor_check_rex_config$/{c=NR} END{exit !(s && c==s+1)}' "${REPO_ROOT}/lib/helpers.sh"
  [ "$status" -eq 0 ]
}

@test "run_setup_user calls install_rex_config right after install_repo_sessions" {
  run command grep -A1 '^  install_repo_sessions ||' "${REPO_ROOT}/lib/workflows.sh"
  [[ "${output}" == *'install_rex_config || log_warn "rex config not installed — see above"'* ]]
}

@test "init.lua holds the three rex.set lines and the guarded clients require" {
  local _f="${REPO_ROOT}/config/rex/init.lua"
  command grep -qF 'rex.set("resume.trust.claude.dir", "~/git-repos/personal")' "${_f}"
  command grep -qF 'rex.set("resume.trust.claude.flags.--remote-control", "keep")' "${_f}"
  command grep -qF 'rex.set("resume.trust.claude.flags.--name", { "keep", values = 1 })' "${_f}"
  command grep -qF 'pcall(require, "clients")' "${_f}"
}

@test "init.lua keeps studio's ctrl+a prefix bindings" {
  local _f="${REPO_ROOT}/config/rex/init.lua"
  command grep -qF 'rex.bind("ctrl+a>ctrl+a", "pane.send_key"' "${_f}"
  command grep -qF 'rex.bind("alt+left", "pane.focus"' "${_f}"
  command grep -qF 'rex.bind("shift+right", "client.tab.next")' "${_f}"
  command grep -qF 'rex.bind("ctrl+a>r", "client.config.reload")' "${_f}"
}

@test "clients.lua declares both hosts and the repo-sessions action contract" {
  local _f="${REPO_ROOT}/config/rex/clients.lua"
  command grep -qF 'endpoint = "ssh://claude"' "${_f}"
  command grep -qF 'endpoint = "ssh://workstation"' "${_f}"
  command grep -qF 'repo-sessions-run' "${_f}"
  command grep -qF -e '--detached --all' "${_f}"
  command grep -qF 'on_completion = false' "${_f}"
  command grep -qF 'rex.servers()' "${_f}"
  command grep -qF 'rex.server(label).call("session.create"' "${_f}"
}

@test "clients.lua runs no ssh outside endpoint lines" {
  # Lines naming ssh, minus the two endpoint declarations: none may remain.
  local _hits
  _hits="$(command grep 'ssh ' "${REPO_ROOT}/config/rex/clients.lua" | command grep -v 'endpoint =' || true)"
  [ -z "${_hits}" ]
}
