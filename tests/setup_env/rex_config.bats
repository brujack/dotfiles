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
[[ ${MOCK_REX_CHECK_EXIT:-0} -eq 0 ]] || printf 'e1\ne2\ne3\ne4\n' >&2
exit "${MOCK_REX_CHECK_EXIT:-0}"
STUB
  chmod +x "${_REX_BIN}"
  unset MOCK_REX_CHECK_EXIT
  export _REX_APP_CLI="${BATS_TEST_TMPDIR}/absent-app-cli"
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
  [ ! -s "${REX_CALLS}" ]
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

@test "install_rex_config: studio-10 and reception-2 are not client hosts" {
  local _h
  for _h in studio-10 reception-2 xstudio; do
    _REX_CONFIG_HOST="${_h}" run install_rex_config
    [ "$status" -eq 0 ]
    [[ ! -e "${HOME}/.config/rex/clients.lua" && ! -L "${HOME}/.config/rex/clients.lua" ]]
  done
}

@test "install_rex_config returns 1 when a link cannot be made" {
  MOCK_LN_EXIT=1 run install_rex_config
  [ "$status" -eq 1 ]
}

@test "a failing config check WARN carries the last three stderr lines" {
  MOCK_REX_CHECK_EXIT=1 run install_rex_config
  [[ "${output}" == *"e2 e3 e4"* ]]
  [[ "${output}" != *"e1 "* ]]
}

@test "rex missing from PATH on macOS falls back to the Rex.app CLI, path with spaces" {
  local _app="${BATS_TEST_TMPDIR}/Rex Server.rex/MacOS/rex"
  mkdir -p "$(dirname "${_app}")"
  cp "${_REX_BIN}" "${_app}"
  export _REX_BIN="${BATS_TEST_TMPDIR}/absent-rex" _REX_APP_CLI="${_app}" MACOS=1
  run install_rex_config
  [ "$status" -eq 0 ]
  [ "$(cat "${REX_CALLS}")" = "--autostart=false config check" ]
}

@test "the Rex.app CLI is not used off macOS" {
  local _app="${BATS_TEST_TMPDIR}/rexapp"
  cp "${_REX_BIN}" "${_app}"
  export _REX_BIN="${BATS_TEST_TMPDIR}/absent-rex" _REX_APP_CLI="${_app}"
  run install_rex_config
  [ ! -s "${REX_CALLS}" ]
  [[ "${output}" == *"rex: CLI not found; config not checked"* ]]
}

@test "PATH rex wins over the Rex.app CLI" {
  local _app="${BATS_TEST_TMPDIR}/rexapp"
  printf '#!/usr/bin/env bash\nprintf app >> "%s/app-called"\n' "${BATS_TEST_TMPDIR}" > "${_app}"
  chmod +x "${_app}"
  export _REX_APP_CLI="${_app}" MACOS=1
  run install_rex_config
  [ ! -e "${BATS_TEST_TMPDIR}/app-called" ]
  [ -s "${REX_CALLS}" ]
}

@test "neither CLI found: info line, no WARN, links still made" {
  export _REX_BIN="${BATS_TEST_TMPDIR}/absent-rex"
  MACOS=1 run install_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" == *"rex: CLI not found; config not checked"* ]]
  [[ "${output}" != *"config check failed"* ]]
}

# Line-anchored Lua checks: a comment must not be able to satisfy them.
_lua_has_line() { command grep -qxE -e "$2" "${REPO_ROOT}/config/rex/$1"; }

@test "init.lua holds the three rex.set lines" {
  _lua_has_line init.lua 'rex\.set\("resume\.trust\.claude\.dir", "~/git-repos/personal"\)'
  _lua_has_line init.lua 'rex\.set\("resume\.trust\.claude\.flags\.--remote-control", "keep"\)'
  _lua_has_line init.lua 'rex\.set\("resume\.trust\.claude\.flags\.--name", \{ "keep", values = 1 \}\)'
}

@test "init.lua requires clients.lua under pcall and re-raises other errors" {
  _lua_has_line init.lua 'local ok, err = pcall\(require, "clients"\)'
  _lua_has_line init.lua 'if not ok and .*error\(err, 0\) end'
  _lua_has_line init.lua 'if not ok and not \(tostring\(err\):find\("clients", 1, true\) and tostring\(err\):find\("not found", 1, true\)\) then error\(err, 0\) end'
}

@test "init.lua loads clients.lua after the key bindings" {
  local _b _c
  _b="$(command grep -n '^rex\.bind(' "${REPO_ROOT}/config/rex/init.lua" | tail -n 1 | cut -d: -f1)"
  _c="$(command grep -n '^local ok, err = pcall(require, "clients")$' "${REPO_ROOT}/config/rex/init.lua" | cut -d: -f1)"
  [ -n "${_b}" ] && [ -n "${_c}" ]
  [ "${_c}" -gt "${_b}" ]
}

@test "init.lua keeps studio's ctrl+a prefix bindings" {
  _lua_has_line init.lua 'rex\.bind\("ctrl\+a>ctrl\+a", "pane\.send_key", \{ key = "ctrl\+a" \}\)'
  _lua_has_line init.lua 'rex\.bind\("alt\+left", "pane\.focus", \{ direction = "left" \}\)'
  _lua_has_line init.lua 'rex\.bind\("shift\+right", "client\.tab\.next"\)'
  _lua_has_line init.lua 'rex\.bind\("ctrl\+a>r", "client\.config\.reload"\)'
}

@test "clients.lua declares both hosts and the action contract" {
  _lua_has_line clients.lua '[[:space:]]*rex\.host\{ label = "claude", endpoint = "ssh://claude" \}'
  _lua_has_line clients.lua '[[:space:]]*rex\.host\{ label = "workstation", endpoint = "ssh://workstation" \}'
  _lua_has_line clients.lua '[[:space:]]*label = "repo-sessions-run",'
  _lua_has_line clients.lua "[[:space:]]*command = \\{ \"sh\", \"-c\", 'exec \"\\\$\\{HOME\\}/\\.local/bin/repo-session\" --detached --all' \\},"
  _lua_has_line clients.lua '[[:space:]]*exit = \{ on_completion = false \},'
  command grep -qF 'rex.servers()' "${REPO_ROOT}/config/rex/clients.lua"
  command grep -qF 'rex.server(label).call("session.create"' "${REPO_ROOT}/config/rex/clients.lua"
}

@test "clients.lua never names ssh outside the two endpoint lines" {
  local _hits
  # Strip -- comments, then drop the endpoint declarations: nothing may mention ssh.
  _hits="$(sed 's/--.*$//' "${REPO_ROOT}/config/rex/clients.lua" | command grep -v 'endpoint = "ssh://' | command grep -E "ssh|\"ssh\"|'ssh'" || true)"
  [ -z "${_hits}" ]
}

@test "install_rex_config returns 1 when only the theme link fails" {
  unset HAS_DEVTOOLS
  MOCK_LN_EXIT=1 run install_rex_config
  [ "$status" -eq 1 ]
}

# --- Rex.app preferences (R16, R17) -----------------------------------------
# pgrep and defaults are stubs reached through _REX_APP_PGREP / _DEFAULTS_BIN; the
# plist is a fixture reached through _REX_APP_PLIST. Nothing touches ~/Library.

_rex_app_setup() {
  export MACOS=1
  export _REX_CONFIG_HOST=studio
  export DEFAULTS_CALLS="${BATS_TEST_TMPDIR}/defaults-calls"
  : > "${DEFAULTS_CALLS}"
  export _DEFAULTS_BIN="${BATS_TEST_TMPDIR}/defaults-stub"
  cat > "${_DEFAULTS_BIN}" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DEFAULTS_CALLS}"
[[ -z ${MOCK_DEFAULTS_FAIL_KEY:-} || " $* " != *" ${MOCK_DEFAULTS_FAIL_KEY} "* ]]
STUB
  chmod +x "${_DEFAULTS_BIN}"
  export _REX_APP_PGREP="${BATS_TEST_TMPDIR}/pgrep-stub"
  cat > "${_REX_APP_PGREP}" <<'STUB'
#!/usr/bin/env bash
exit "${MOCK_PGREP_EXIT:-1}"
STUB
  chmod +x "${_REX_APP_PGREP}"
  export _REX_APP_PLIST="${BATS_TEST_TMPDIR}/rex.plist"
  unset MOCK_DEFAULTS_FAIL_KEY MOCK_PGREP_EXIT
}

# Writes the plist from the tracked files, so it matches config/rex exactly.
_rex_app_matching_plist() {
  python3 - "${REPO_ROOT}" "${_REX_APP_PLIST}" <<'PY'
import json, plistlib, sys
root, out = sys.argv[1:3]
d = {}
for line in open(root + "/config/rex/app-settings"):
    k, t, v = line.rstrip("\n").split("\t")
    d[k] = float(v) if t == "float" else v
theme = json.load(open(root + "/config/rex/green-on-black.theme.json"))
d["Workspace.customThemes"] = json.dumps([theme], separators=(",", ":")).encode()
plistlib.dump(d, open(out, "wb"))
PY
}

@test "Rex.app running: WARN, no defaults call" {
  _rex_app_setup
  MOCK_PGREP_EXIT=0 run install_rex_app_settings
  [ "$status" -eq 0 ]
  [[ "${output}" == *"rex: quit Rex.app and re-run setup_user"* ]]
  [ ! -s "${DEFAULTS_CALLS}" ]
}

@test "Rex.app not running: defaults write is called per setting" {
  _rex_app_setup
  run install_rex_app_settings
  [ "$status" -eq 0 ]
  command grep -qxF 'write com.superlogical.rex Workspace.sidebarPosition -string left' "${DEFAULTS_CALLS}"
  command grep -qxF 'write com.superlogical.rex Workspace.terminalFontName -string MesloLGSDZ Nerd Font Mono' "${DEFAULTS_CALLS}"
  command grep -qxF 'write com.superlogical.rex Workspace.terminalFontPointSize -float 14' "${DEFAULTS_CALLS}"
  command grep -q '^write com.superlogical.rex Workspace.customThemes -data [0-9a-f]\{64,\}$' "${DEFAULTS_CALLS}"
  [ "$(wc -l < "${DEFAULTS_CALLS}")" -eq 10 ]
}

@test "defaults receives the font name as a single argument" {
  _rex_app_setup
  printf '#!/usr/bin/env bash\nprintf "<%%s>\\n" "$@" >> "${DEFAULTS_CALLS}"\n' > "${_DEFAULTS_BIN}"
  run install_rex_app_settings
  [ "$status" -eq 0 ]
  command grep -qxF '<MesloLGSDZ Nerd Font Mono>' "${DEFAULTS_CALLS}"
}

@test "matching preferences: nothing written (idempotent)" {
  _rex_app_setup
  _rex_app_matching_plist
  run install_rex_app_settings
  [ "$status" -eq 0 ]
  [ ! -s "${DEFAULTS_CALLS}" ]
}

@test "non-client macOS host: nothing written" {
  _rex_app_setup
  _REX_CONFIG_HOST=claude run install_rex_app_settings
  [ "$status" -eq 0 ]
  [ ! -s "${DEFAULTS_CALLS}" ]
}

@test "client host that is not macOS: nothing written" {
  _rex_app_setup
  unset MACOS
  run install_rex_app_settings
  [ "$status" -eq 0 ]
  [ ! -s "${DEFAULTS_CALLS}" ]
}

@test "host match is exact: a name that merely contains a client name is not a client" {
  _rex_app_setup
  _REX_CONFIG_HOST=studio-2 run install_rex_app_settings
  [ ! -s "${DEFAULTS_CALLS}" ]
}

@test "a failing defaults write WARNs and install_rex_app_settings returns 1" {
  _rex_app_setup
  MOCK_DEFAULTS_FAIL_KEY=Workspace.tabStyle run install_rex_app_settings
  [ "$status" -eq 1 ]
  [[ "${output}" == *"rex: defaults write failed for Workspace.tabStyle"* ]]
  [ "$(wc -l < "${DEFAULTS_CALLS}")" -eq 10 ]
}

@test "install_rex_config applies the preferences and returns 1 when defaults fails" {
  _rex_app_setup
  MOCK_DEFAULTS_FAIL_KEY=Workspace.tabStyle run install_rex_config
  [ "$status" -eq 1 ]
  command grep -q 'Workspace.sidebarPosition -string left' "${DEFAULTS_CALLS}"
}

@test "an unreadable plist makes install WARN and write nothing" {
  _rex_app_setup
  printf 'not a plist' > "${_REX_APP_PLIST}"
  run install_rex_app_settings
  [ "$status" -eq 1 ]
  [[ "${output}" == *"cannot plan Rex.app preferences"* ]]
  [ ! -s "${DEFAULTS_CALLS}" ]
}

@test "doctor: one WARN per differing key with the exact text" {
  _rex_app_setup
  _rex_app_matching_plist
  python3 - "${_REX_APP_PLIST}" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.load(open(p, "rb"))
d["Workspace.tabStyle"] = "horizontal"
del d["Workspace.appearance"]
plistlib.dump(d, open(p, "wb"))
PY
  run _doctor_check_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" == *"rex-app: Workspace.tabStyle differs from config/rex/app-settings — run: quit Rex.app; ./setup_env.sh -t setup_user"* ]]
  [[ "${output}" == *"rex-app: Workspace.appearance differs from config/rex/app-settings — run: quit Rex.app; ./setup_env.sh -t setup_user"* ]]
  [ "$(printf '%s\n' "${output}" | command grep -c 'WARN')" -eq 2 ]
}

@test "doctor: PASS when preferences match" {
  _rex_app_setup
  _rex_app_matching_plist
  run _doctor_check_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" == *"rex-app: preferences match config/rex/app-settings"* ]]
}

@test "doctor: an unreadable plist is a WARN naming the problem" {
  _rex_app_setup
  printf 'not a plist' > "${_REX_APP_PLIST}"
  run _doctor_check_rex_config
  [ "$status" -eq 0 ]
  [[ "${output}" == *"rex-app: cannot compare preferences with config/rex/app-settings"* ]]
}

@test "doctor: silent on a non-client host" {
  _rex_app_setup
  _REX_CONFIG_HOST=claude run _doctor_check_rex_config
  [ "$status" -eq 0 ]
  [ -z "${output}" ]
}
