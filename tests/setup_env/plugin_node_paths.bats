#!/usr/bin/env bats

# Covers lib/helpers.sh's _plugin_stale_node_paths, repair_plugin_node_paths
# and _doctor_check_plugin_node_paths, and run_update's plugin-node section.
#
# Some Claude Code plugins write process.execPath into their cached
# hooks/hooks.json and .claude-plugin/plugin.json. Under Homebrew that is the
# versioned Cellar path, so `brew upgrade node` deletes it and every hook then
# fails with "/bin/sh: 1: <path>: not found". context-mode does this on Linux
# (upstream mksglu/context-mode#1090) and cannot heal itself, because its MCP
# server starts from the same dead path. Measured 2026-09-19 on claude
# (26.8.2) and workstation (26.4.0, all six cached versions).

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  # Set at setup scope so no test can reach the operator's real plugin cache
  # (tdd.md E2): a repair test that forgot the seam would rewrite it.
  export _OVERRIDE_CLAUDE_PLUGIN_CACHE="${BATS_TEST_TMPDIR}/cache"
  BREW_PREFIX="${BATS_TEST_TMPDIR}/brew"
  STALE_NODE="${BREW_PREFIX}/Cellar/node/1.0.0/bin/node"
  STABLE_NODE="${BREW_PREFIX}/opt/node/bin/node"
}

teardown() {
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# Installs node 2.0.0 under a fake brew prefix, with opt/node pointing at it
# the way brew links a keg. The 1.0.0 keg the fixtures pin is never created.
_make_brew_node() {
  mkdir -p "${BREW_PREFIX}/Cellar/node/2.0.0/bin" "${BREW_PREFIX}/opt"
  printf '#!/bin/sh\n' > "${BREW_PREFIX}/Cellar/node/2.0.0/bin/node"
  chmod +x "${BREW_PREFIX}/Cellar/node/2.0.0/bin/node"
  ln -s ../Cellar/node/2.0.0 "${BREW_PREFIX}/opt/node"
}

# Writes a plugin's hooks.json and plugin.json with NODE as the interpreter,
# in the shapes context-mode writes: a quoted path inside a hook command
# string, and a bare path in mcpServers.command.
_make_plugin() {
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/$1" _node="$2"
  mkdir -p "${_dir}/hooks" "${_dir}/.claude-plugin"
  printf '{"hooks":{"PostToolUse":[{"hooks":[{"type":"command","command":"\\"%s\\" \\"%s/hooks/posttooluse.mjs\\""}]}]}}\n' \
    "${_node}" "${_dir}" > "${_dir}/hooks/hooks.json"
  printf '{"mcpServers":{"ctx":{"command":"%s","args":["%s/start.mjs"]}}}\n' \
    "${_node}" "${_dir}" > "${_dir}/.claude-plugin/plugin.json"
}

# ── _plugin_stale_node_paths ─────────────────────────────────────────────────

@test "_plugin_stale_node_paths names each config file that pins a missing Cellar node" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"$'\t'"${STALE_NODE}"* ]]
  [[ "$output" == *"${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/.claude-plugin/plugin.json"$'\t'"${STALE_NODE}"* ]]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 2 ]
}

@test "_plugin_stale_node_paths ignores a pin whose Cellar node still exists" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${BREW_PREFIX}/Cellar/node/2.0.0/bin/node"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_plugin_stale_node_paths ignores a bare node interpreter" {
  _make_plugin "ctx/ctx/1.0.169" "node"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_plugin_stale_node_paths returns rc 2 when there is no plugin cache" {
  run _plugin_stale_node_paths
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "_plugin_stale_node_paths returns rc 0 and nothing for an empty plugin cache" {
  mkdir -p "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_plugin_stale_node_paths covers every cached version, not only the newest" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.162" "${STALE_NODE}"
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 4 ]
  [[ "$output" == *"/1.0.162/hooks/hooks.json"* ]]
}

@test "_plugin_stale_node_paths recognises a versioned node@NN formula" {
  local _pinned="${BREW_PREFIX}/Cellar/node@22/22.1.0/bin/node"
  _make_plugin "ctx/ctx/1.0.169" "${_pinned}"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\t'"${_pinned}"* ]]
}

# ── repair_plugin_node_paths ─────────────────────────────────────────────────

@test "repair_plugin_node_paths repoints a stale pin at the keg's stable opt path" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"

  run repair_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"repaired ${_dir}/hooks/hooks.json"* ]]
  refute_grep "${STALE_NODE}" "${_dir}/hooks/hooks.json" -F
  refute_grep "${STALE_NODE}" "${_dir}/.claude-plugin/plugin.json" -F
  grep -qF "\\\"${STABLE_NODE}\\\" " "${_dir}/hooks/hooks.json"
  grep -qF "\"command\":\"${STABLE_NODE}\"" "${_dir}/.claude-plugin/plugin.json"
  run _plugin_stale_node_paths
  [ -z "$output" ]
}

@test "repair_plugin_node_paths leaves the file untouched and returns 1 when no opt link exists" {
  # No _make_brew_node: neither the pinned keg nor opt/node exists.
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _file="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"
  local _before
  _before="$(cat "${_file}")"

  run repair_plugin_node_paths
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot repair ${_file}"* ]]
  [[ "$output" == *"${STABLE_NODE} does not exist"* ]]
  [ "$(cat "${_file}")" == "${_before}" ]
}

@test "repair_plugin_node_paths returns 1 for a file it cannot write, and still repairs the others" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  chmod 444 "${_dir}/hooks/hooks.json"

  run repair_plugin_node_paths
  chmod 644 "${_dir}/hooks/hooks.json"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot repair ${_dir}/hooks/hooks.json: rewrite failed"* ]]
  # The -w refusal must stop the attempt before any copy of this file.
  run grep -qF "cp -p ${_dir}/hooks/hooks.json" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
  grep -qF "${STALE_NODE}" "${_dir}/hooks/hooks.json"
  grep -qF "\"command\":\"${STABLE_NODE}\"" "${_dir}/.claude-plugin/plugin.json"
}

# The original config must survive every failed rewrite byte-for-byte, and no
# temp file may be left beside it (a stray hooks.json.XXXXXX is cache litter).
@test "repair_plugin_node_paths keeps the config intact and leaves no temp when the final mv fails" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  cp -p "${_dir}/hooks/hooks.json" "${BATS_TEST_TMPDIR}/saved"
  export MOCK_MV_FAIL_ARGS="${_dir}/hooks/hooks.json"

  run repair_plugin_node_paths
  [ "$status" -eq 1 ]
  [[ "$output" == *"rewrite failed"* ]]
  cmp "${_dir}/hooks/hooks.json" "${BATS_TEST_TMPDIR}/saved"
  run ls "${_dir}/hooks"
  [ "$status" -eq 0 ]
  [[ "$output" != *"hooks.json."* ]]
}

@test "repair_plugin_node_paths keeps the config intact when the temp file cannot be created" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only directory mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  cp -p "${_dir}/hooks/hooks.json" "${BATS_TEST_TMPDIR}/saved"
  chmod 555 "${_dir}/hooks"

  run repair_plugin_node_paths
  chmod 755 "${_dir}/hooks"
  [ "$status" -eq 1 ]
  [[ "$output" == *"rewrite failed"* ]]
  cmp "${_dir}/hooks/hooks.json" "${BATS_TEST_TMPDIR}/saved"
}

@test "repair_plugin_node_paths removes the temp and keeps the config when cp fails" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  cp -p "${_dir}/hooks/hooks.json" "${BATS_TEST_TMPDIR}/saved"
  export MOCK_CP_EXIT=1

  run repair_plugin_node_paths
  [ "$status" -eq 1 ]
  [[ "$output" == *"rewrite failed"* ]]
  cmp "${_dir}/hooks/hooks.json" "${BATS_TEST_TMPDIR}/saved"
  run ls "${_dir}/hooks"
  [ "$status" -eq 0 ]
  [[ "$output" != *"hooks.json."* ]]
}

@test "repair_plugin_node_paths preserves the config's file mode and leaves no temp" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  local _file="${_dir}/hooks/hooks.json"
  chmod 640 "${_file}"

  run repair_plugin_node_paths
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "${_file}" 2>/dev/null || stat -f %Lp "${_file}")" == "640" ]
  grep -qF "${STABLE_NODE}" "${_file}"
  refute_grep "${STALE_NODE}" "${_file}" -F
  run ls "${_dir}/hooks"
  [ "$status" -eq 0 ]
  [[ "$output" != *"hooks.json."* ]]
}

@test "repair_plugin_node_paths names brew install as the remedy when the opt link is missing" {
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"

  run repair_plugin_node_paths
  [ "$status" -eq 1 ]
  [[ "$output" == *"— run: brew install node"* ]]
}

@test "repair_plugin_node_paths names write permission and free space as the remedy when the rewrite fails" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  chmod 444 "${_dir}/hooks/hooks.json"

  run repair_plugin_node_paths
  chmod 644 "${_dir}/hooks/hooks.json"
  [ "$status" -eq 1 ]
  [[ "$output" == *"— check write permission and free space in ${_dir}/hooks"* ]]
  # The -w refusal must stop the attempt before any copy of this file.
  run grep -qF "cp -p ${_dir}/hooks/hooks.json" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
}

@test "repair_plugin_node_paths is a no-op on a second run" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _file="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"
  repair_plugin_node_paths >/dev/null
  local _after_first
  _after_first="$(cat "${_file}")"

  run repair_plugin_node_paths
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "${_file}")" == "${_after_first}" ]
}

@test "repair_plugin_node_paths returns 2 when there is no plugin cache" {
  run repair_plugin_node_paths
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "repair_plugin_node_paths changes only the stale path, keeping a live pin and the rest of the file" {
  _make_brew_node
  local _live="${BREW_PREFIX}/Cellar/node/2.0.0/bin/node"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  mkdir -p "${_dir}/hooks"
  printf '{"a":"%s x","b":"%s y","c":"keep"}\n' "${STALE_NODE}" "${_live}" > "${_dir}/hooks/hooks.json"

  run repair_plugin_node_paths
  [ "$status" -eq 0 ]
  [ "$(cat "${_dir}/hooks/hooks.json")" == "{\"a\":\"${STABLE_NODE} x\",\"b\":\"${_live} y\",\"c\":\"keep\"}" ]
}

@test "repair_plugin_node_paths maps a node@NN pin to that formula's opt link" {
  mkdir -p "${BREW_PREFIX}/Cellar/node@22/22.2.0/bin" "${BREW_PREFIX}/opt"
  printf '#!/bin/sh\n' > "${BREW_PREFIX}/Cellar/node@22/22.2.0/bin/node"
  chmod +x "${BREW_PREFIX}/Cellar/node@22/22.2.0/bin/node"
  ln -s ../Cellar/node@22/22.2.0 "${BREW_PREFIX}/opt/node@22"
  _make_plugin "ctx/ctx/1.0.169" "${BREW_PREFIX}/Cellar/node@22/22.1.0/bin/node"

  run repair_plugin_node_paths
  [ "$status" -eq 0 ]
  grep -qF "\"command\":\"${BREW_PREFIX}/opt/node@22/bin/node\"" \
    "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/.claude-plugin/plugin.json"
}

# ── _doctor_check_plugin_node_paths ──────────────────────────────────────────

@test "_doctor_check_plugin_node_paths FAILs each stale pin and names the remedy" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '\[FAIL\]')" -eq 2 ]
  [[ "$output" == *"ctx/ctx/1.0.169/hooks/hooks.json: pins missing ${STALE_NODE}"* ]]
  [[ "$output" == *"setup_env.sh -t update --brew-only"* ]]
}

@test "_plugin_stable_node prints the formula and its opt path for a Cellar node" {
  run _plugin_stable_node /x/Cellar/node@22/22.1.0/bin/node
  [ "$status" -eq 0 ]
  [ "$output" = "node@22"$'\t'"/x/opt/node@22/bin/node" ]
}

@test "_doctor_check_plugin_node_paths names brew install when the opt link is missing" {
  # No _make_brew_node: the stable path does not exist.
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json: pins missing ${STALE_NODE} — run: brew install node"* ]]
  [[ "$output" != *"setup_env.sh"* ]]
}

@test "_doctor_check_plugin_node_paths names the pinned versioned formula and a cache-relative label" {
  # No opt link for node@22, so the remedy must name that formula, not node.
  local _pin="${BREW_PREFIX}/Cellar/node@22/22.1.0/bin/node"
  _make_plugin "ctx/ctx/1.0.169" "${_pin}"

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"ctx/ctx/1.0.169/hooks/hooks.json: pins missing ${_pin} — run: brew install node@22"* ]]
  [[ "$output" != *"${_OVERRIDE_CLAUDE_PLUGIN_CACHE}"* ]]
}

@test "_doctor_check_plugin_node_paths names chmod u+w then update for a read-only config" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _file="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"
  chmod 444 "${_file}"

  run _doctor_check_plugin_node_paths
  chmod 644 "${_file}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json: pins missing ${STALE_NODE} — run: chmod u+w '${_file}' && setup_env.sh -t update --brew-only"* ]]
  # The writable sibling gets the plain update remedy.
  [[ "$output" == *"plugin.json: pins missing ${STALE_NODE} — run: setup_env.sh -t update --brew-only"* ]]
}

@test "_doctor_check_plugin_node_paths prefers brew install over chmod when both causes hold" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only mode this test relies on"
  # No _make_brew_node: the opt link is missing AND hooks.json is read-only.
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _file="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"
  chmod 444 "${_file}"

  run _doctor_check_plugin_node_paths
  chmod 644 "${_file}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json: pins missing ${STALE_NODE} — run: brew install node"* ]]
  [[ "$output" != *"chmod u+w"* ]]
}

@test "_doctor_check_plugin_node_paths names only update when link is present and config writable" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json: pins missing ${STALE_NODE} — run: setup_env.sh -t update --brew-only"* ]]
  [[ "$output" != *"brew install"* ]]
  [[ "$output" != *"chmod"* ]]
}

@test "_doctor_check_plugin_node_paths sets the doctor failure flag" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  _DOCTOR_FAILED=0

  _doctor_check_plugin_node_paths >/dev/null
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

@test "_doctor_check_plugin_node_paths PASSes when no plugin pins a missing node" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "node"

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" != *"[FAIL]"* ]]
}

@test "_doctor_check_plugin_node_paths prints nothing when there is no plugin cache" {
  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "run_doctor runs the plugin node path check, and its FAIL fails doctor" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  _doctor_check_profile()        { :; }
  _doctor_check_symlinks()       { :; }
  _doctor_check_symlink_roots()  { :; }
  _doctor_check_tools()          { :; }
  _doctor_check_dev_tools()      { :; }
  _doctor_check_login_shell()    { :; }
  _doctor_check_cred_dirs()      { :; }
  _doctor_check_hooks_path()     { :; }
  _doctor_check_git_hooks()      { :; }
  _doctor_check_ggshield()       { :; }
  _doctor_check_gitguardian_config() { :; }
  _doctor_check_versions()       { :; }
  _doctor_check_aws_key_expiry() { :; }
  _doctor_check_gnu_coreutils()  { :; }
  _doctor_check_pyenv_shims()    { :; }
  _doctor_check_conffile_dist() { :; }
  _doctor_check_flatpak_gl() { :; }
  _doctor_check_inotify_limits() { :; }
  _doctor_check_kernel_keys() { :; }
  _doctor_check_perf_paranoid() { :; }
  _doctor_check_rex_server() { :; }
  _doctor_check_renovate_cadence()     { :; }
  _doctor_check_ledger_drift_cadence() { :; }
  _doctor_check_security_alert_cadence() { :; }

  run run_doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"pins missing ${STALE_NODE}"* ]]
}

# ── default cache location ───────────────────────────────────────────────────

@test "_plugin_stale_node_paths reads ~/.claude/plugins/cache when no override is set" {
  # Every other test sets the override, so a typo in the production default
  # would make the whole feature inert while they stayed green. HOME is the
  # fixture from setup(), so this still never reaches the real cache.
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  mkdir -p "${HOME}/.claude/plugins"
  mv "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}" "${HOME}/.claude/plugins/cache"
  unset _OVERRIDE_CLAUDE_PLUGIN_CACHE

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"${HOME}/.claude/plugins/cache/ctx/ctx/1.0.169/hooks/hooks.json"$'\t'"${STALE_NODE}"* ]]
}

# ── configs the scan cannot read, and a symlinked cache root ─────────────────

@test "an unreadable config is tagged, refused by repair, and FAILed by doctor" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the mode 000 this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _file="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"
  cp -p "${_file}" "${BATS_TEST_TMPDIR}/saved"
  chmod 000 "${_file}"

  run _plugin_stale_node_paths
  local _find_status="${status}" _find_out="${output}"
  run repair_plugin_node_paths
  local _repair_status="${status}" _repair_out="${output}"
  run _doctor_check_plugin_node_paths
  local _doctor_status="${status}" _doctor_out="${output}"
  _DOCTOR_FAILED=0
  _doctor_check_plugin_node_paths >/dev/null
  local _flag="${_DOCTOR_FAILED}"
  chmod 644 "${_file}"

  [ "$(printf '%s\n' "${_find_out}" | command grep -c -F "${_file}")" -eq 1 ]
  [[ "${_repair_out}" != *"brew install"* ]]
  [ "${_flag}" -eq 1 ]

  [ "${_find_status}" -eq 0 ]
  [[ "${_find_out}" == *"${_file}"$'\t'"unreadable"* ]]
  [ "${_repair_status}" -eq 1 ]
  [[ "${_repair_out}" == *"cannot repair ${_file}: cannot be read — run: chmod u+r '${_file}'"* ]]
  cmp "${_file}" "${BATS_TEST_TMPDIR}/saved"
  [ "${_doctor_status}" -eq 0 ]
  [[ "${_doctor_out}" == *"[FAIL]"* ]]
  [[ "${_doctor_out}" == *"ctx/ctx/1.0.169/hooks/hooks.json: cannot be read — run: chmod u+r '${_file}'"* ]]
  [[ "${_doctor_out}" != *"no plugin pins a missing node binary"* ]]
}

@test "a config with a NUL byte is tagged nontext, refused by repair, and FAILed by doctor" {
  _make_brew_node
  _make_plugin "mkt/plg/1.0.0" "${STALE_NODE}"
  local _file="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/mkt/plg/1.0.0/hooks/hooks.json"
  printf '\0' >> "${_file}"
  cp -p "${_file}" "${BATS_TEST_TMPDIR}/saved"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"${_file}"$'\t'"nontext"* ]]
  [[ "$output" != *"${_file}"$'\t'"${STALE_NODE}"* ]]
  [ "$(printf '%s\n' "$output" | command grep -c -F "${_file}")" -eq 1 ]

  run repair_plugin_node_paths
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot repair ${_file}: contains non-text data — reinstall plugin plg@mkt"* ]]
  printf '%s\n' "$output" | command grep -q 'reinstall plugin plg@mkt$'
  [[ "$output" != *"brew install"* ]]
  cmp "${_file}" "${BATS_TEST_TMPDIR}/saved"

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"mkt/plg/1.0.0/hooks/hooks.json: contains non-text data — reinstall plugin plg@mkt"* ]]
  printf '%s\n' "$output" | command grep -q 'reinstall plugin plg@mkt$'
  [[ "$output" != *"no plugin pins a missing node binary"* ]]
}

@test "a pin next to an invalid UTF-8 byte is still found under a UTF-8 locale" {
  locale -a | command grep -qxiE 'en_US\.utf-?8' || { printf '%s\n' "en_US.UTF-8 locale not installed; this test needs it" >&2; return 1; }
  _make_brew_node
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  mkdir -p "${_dir}/hooks"
  printf '{"c":"\377%s"}\n' "${STALE_NODE}" > "${_dir}/hooks/hooks.json"

  LC_ALL=en_US.UTF-8 run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\t'"nontext"* ]]
  [[ "$output" != *$'\t'"unreadable"* ]]
  [[ "$output" == *"${_dir}/hooks/hooks.json"$'\t'"${STALE_NODE}"* ]]
}

@test "repair still repairs a writable sibling when another config is unreadable" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the mode 000 this test relies on"
  _make_brew_node
  _make_plugin "ctx/bad/1.0.0" "${STALE_NODE}"
  _make_plugin "ctx/good/1.0.0" "${STALE_NODE}"
  local _bad="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/bad/1.0.0/hooks/hooks.json"
  local _good="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/good/1.0.0"
  chmod 000 "${_bad}"

  run repair_plugin_node_paths
  chmod 644 "${_bad}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot be read"* ]]
  grep -qF "\\\"${STABLE_NODE}\\\" " "${_good}/hooks/hooks.json"
  grep -qF "\"command\":\"${STABLE_NODE}\"" "${_good}/.claude-plugin/plugin.json"
}

@test "a cache root that is a symlink is descended, and doctor's label has no doubled slash" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  mv "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}" "${BATS_TEST_TMPDIR}/real-cache"
  ln -s "${BATS_TEST_TMPDIR}/real-cache" "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}"

  run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks/hooks.json"$'\t'"${STALE_NODE}"* ]]

  run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"ctx/ctx/1.0.169/hooks/hooks.json: pins missing ${STALE_NODE}"* ]]
  [[ "$output" != *"//"* ]]
}

# A directory find cannot open hides every config below it. find reports that
# on stderr and in its exit status, never on stdout, so a scan that reads only
# stdout sees an empty, clean cache.
@test "test_bug_plugin_node_unreadable_dir: an unreadable directory is tagged, refused by repair, and FAILed by doctor" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the mode 000 this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  chmod 000 "${_dir}"

  run _plugin_stale_node_paths
  local _find_status="${status}" _find_out="${output}"
  run repair_plugin_node_paths
  local _repair_status="${status}" _repair_out="${output}"
  run _doctor_check_plugin_node_paths
  local _doctor_status="${status}" _doctor_out="${output}"
  _DOCTOR_FAILED=0
  _doctor_check_plugin_node_paths >/dev/null
  local _flag="${_DOCTOR_FAILED}"
  chmod 755 "${_dir}"

  [ "${_find_status}" -eq 0 ]
  [ "${_find_out}" = "${_dir}"$'\t'"unreadable" ]
  [ "${_repair_status}" -eq 1 ]
  [[ "${_repair_out}" == *"cannot repair ${_dir}: cannot be read — run: chmod u+rx '${_dir}'"* ]]
  [[ "${_repair_out}" != *"brew install"* ]]
  [ "${_doctor_status}" -eq 0 ]
  [ "${_flag}" -eq 1 ]
  [[ "${_doctor_out}" == *"[FAIL]"* ]]
  [[ "${_doctor_out}" == *" ctx/ctx/1.0.169: cannot be read — run: chmod u+rx '${_dir}'"* ]]
  [[ "${_doctor_out}" != *"no plugin pins a missing node binary"* ]]
}

# Mode 644 lets find list a directory's names but not enter it, so the read
# bit alone does not make a directory scannable.
@test "test_bug_plugin_node_unreadable_dir: a readable but unsearchable directory is tagged" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169"
  chmod 644 "${_dir}"

  run _plugin_stale_node_paths
  chmod 755 "${_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_dir}"$'\t'"unreadable" ]
}

# find can fail for a reason no directory test sees (a directory removed
# mid-scan, an I/O error). Its exit status is the only witness, so a non-zero
# status with nothing tagged must still keep doctor from passing.
@test "test_bug_plugin_node_unreadable_dir: a failing find with no unreadable directory tags the cache root" {
  _make_plugin "ctx/ctx/1.0.169" "/usr/bin/node"
  local _shim="${BATS_TEST_TMPDIR}/shim" _real_find
  _real_find="$(command -v find)"
  mkdir -p "${_shim}"
  printf '#!/bin/sh\n"%s" "$@"\nexit 1\n' "${_real_find}" > "${_shim}/find"
  chmod +x "${_shim}/find"

  PATH="${_shim}:${PATH}" run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [ "$output" = "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}"$'\t'"unreadable" ]

  PATH="${_shim}:${PATH}" run _doctor_check_plugin_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" != *"no plugin pins a missing node binary"* ]]
}

# Each config with a Cellar match runs a second process substitution, which
# replaces $!, so find's status must be taken from its own pid, not from $!.
@test "test_bug_plugin_node_unreadable_dir: a failing find is still reported when a config holds a stale pin" {
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _shim="${BATS_TEST_TMPDIR}/shim" _real_find
  _real_find="$(command -v find)"
  mkdir -p "${_shim}"
  printf '#!/bin/sh\n"%s" "$@"\nexit 1\n' "${_real_find}" > "${_shim}/find"
  chmod +x "${_shim}/find"

  PATH="${_shim}:${PATH}" run _plugin_stale_node_paths
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json"$'\t'"${STALE_NODE}"* ]]
  [ "$(printf '%s\n' "$output" | command grep -cxF "${_OVERRIDE_CLAUDE_PLUGIN_CACHE}"$'\t'"unreadable")" -eq 1 ]
}

# The repair writes a temp file beside the config and renames it over, so it
# needs the directory writable as well as the file.
@test "test_bug_plugin_node_ro_dir: doctor names chmod u+w on a read-only config directory" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks"
  chmod 555 "${_dir}"

  run _doctor_check_plugin_node_paths
  chmod 755 "${_dir}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json: pins missing ${STALE_NODE} — run: chmod u+w '${_dir}' && setup_env.sh -t update --brew-only"* ]]
  [[ "$output" == *"plugin.json: pins missing ${STALE_NODE} — run: setup_env.sh -t update --brew-only"* ]]
}

@test "test_bug_plugin_node_ro_dir: doctor names both paths when config and directory are read-only" {
  [ "$(id -u)" -ne 0 ] || skip "root ignores the read-only mode this test relies on"
  _make_brew_node
  _make_plugin "ctx/ctx/1.0.169" "${STALE_NODE}"
  local _dir="${_OVERRIDE_CLAUDE_PLUGIN_CACHE}/ctx/ctx/1.0.169/hooks"
  local _file="${_dir}/hooks.json"
  chmod 444 "${_file}"
  chmod 555 "${_dir}"

  run _doctor_check_plugin_node_paths
  chmod 755 "${_dir}"
  chmod 644 "${_file}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hooks/hooks.json: pins missing ${STALE_NODE} — run: chmod u+w '${_file}' '${_dir}' && setup_env.sh -t update --brew-only"* ]]
}
