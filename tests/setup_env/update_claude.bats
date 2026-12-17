#!/usr/bin/env bats

# Covers run_update's claude section (lib/workflows.sh) after Task 6 of
# docs/superpowers/specs/2026-09-19-claude-plugin-provisioning-design.md:
# ai-config is now pulled immediately before the claude section runs (so the
# reconcile below reads the settings.json this run just fetched), and the
# section itself is rewritten around setup_claude_plugins's reconcile,
# re-reading the manifest/installed-id lists, updating every declared id
# actually installed at user scope, and the settings.json write guard.
# _UPDATE_SECTION_ORDER's reordering (lib/update_summary.sh) is covered by a
# dedicated test in update_summary.bats.

setup() {
  # A leaked GIT_DIR/GIT_INDEX_FILE would make the guard-repo tests' `git
  # init`/`add`/`commit` calls operate on the wrong repo -- git -C does not
  # override an inherited GIT_DIR (shell.md). Required at setup scope for
  # any bats setup that creates a fixture repo (git-workflow.md).
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  load_setup_env
  # A full run_update must not reach the real gitleaks download; defined after
  # load_setup_env, which would otherwise overwrite it with the real library.
  install_gitleaks() { return 0; }
  unset PYENV_ROOT
  export _OVERRIDE_PYENV_ROOT="${BATS_TEST_TMPDIR}/pyenv"
  # run_update's aws section performs real signature verification when
  # HAS_AWS is set for real by this developer session's own profile
  # (tdd.md E2) -- unset it here so a full run doesn't exercise it.
  unset HAS_AWS
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew-files"
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  # run_update's _dotfiles_run_tmpdir_setup uses TMPDIR, which bats leaves
  # at the system temp dir.
  export TMPDIR="${BATS_TEST_TMPDIR}"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # Set at setup scope so no test here can rewrite the operator's real
  # plugin cache (tdd.md E2).
  export _OVERRIDE_CLAUDE_PLUGIN_CACHE="${BATS_TEST_TMPDIR}/cache"
  unset MOCK_CLAUDE_MARKETPLACE_LIST_JSON MOCK_CLAUDE_PLUGINS_LIST_JSON
  unset MOCK_CLAUDE_FAIL_ARGS MOCK_CLAUDE_FAIL_ON_CALL MOCK_CLAUDE_EDIT_SETTINGS
}

teardown() {
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# Builds a real git repo tracking settings.json and points
# _OVERRIDE_CLAUDE_SETTINGS at the tracked file directly, then resolves a
# REAL git (never tests/mocks/git, which cannot report clean/dirty) with the
# mocks directory stripped from PATH. Mirrors
# tests/setup_env/claude_plugins.bats' _guard_repo_setup; duplicated here
# because this file's files_touched scope does not include that one.
_claude_guard_repo_setup() {
  local _clean_path _real_git
  _clean_path="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')"
  _real_git="$(PATH="${_clean_path}" command -v git)"
  local _git_shim="${BATS_TEST_TMPDIR}/git-shim"
  mkdir -p "${_git_shim}"
  link_real_tool "${_real_git}" "${_git_shim}/git"
  export _CLAUDE_GUARD_GIT="${_git_shim}/git"

  GUARD_REPO="${BATS_TEST_TMPDIR}/guard-repo"
  mkdir -p "${GUARD_REPO}"
  cp "${REPO_ROOT}/tests/fixtures/claude-settings.json" "${GUARD_REPO}/settings.json"
  "${_CLAUDE_GUARD_GIT}" -C "${GUARD_REPO}" init -q
  "${_CLAUDE_GUARD_GIT}" -C "${GUARD_REPO}" -c user.email=t@t -c user.name=T add settings.json
  "${_CLAUDE_GUARD_GIT}" -C "${GUARD_REPO}" -c user.email=t@t -c user.name=T commit -qm init
  export _OVERRIDE_CLAUDE_SETTINGS="${GUARD_REPO}/settings.json"
}

@test "run_update pulls ai-config before reading claude plugin state" {
  setup_ai_config() { printf 'AI_PULL\n' >> "${MOCK_CALLS_FILE}"; return 0; }
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  install_git_hooks_all_repos() { return 0; }
  export -f setup_ai_config sync_git_repos sync_legacy_dirs install_git_hooks_all_repos
  # Full run: every UPDATE_* flag is unset in setup(), so _run_all=1 -- the
  # only way to exercise the ai-config section at all, since it is gated
  # on _run_all, never on UPDATE_CLAUDE.
  run run_update
  [ "$status" -eq 0 ]
  local _ai_line _claude_line
  _ai_line="$(grep -n '^AI_PULL$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _claude_line="$(grep -n '^claude plugins marketplace list --json$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_ai_line}" ]
  [ -n "${_claude_line}" ]
  [ "${_ai_line}" -lt "${_claude_line}" ]
}

@test "run_update: ai-config rc 2 records WARN, not FAIL or OK" {
  setup_ai_config() { printf 'ai-config not pulled: local edits overlap\n'; return 2; }
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  install_git_hooks_all_repos() { return 0; }
  export -f setup_ai_config sync_git_repos sync_legacy_dirs install_git_hooks_all_repos
  run run_update
  printf '%s\n' "$output" | grep -E '\[WARN\][^a-z]*ai-config +not fully updated'
}

@test "run_update: claude section updates every declared id installed at user scope, disabled ones included" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"},{"id":"frontend-design@claude-plugins-official","scope":"user"}]'
  run run_update
  [ "$status" -eq 0 ]
  [ "$(grep -c '^claude plugins update ' "${MOCK_CALLS_FILE}")" -eq 2 ]
  grep -q '^claude plugins update -s user frontend-design@claude-plugins-official$' "${MOCK_CALLS_FILE}"
}

@test "run_update: a partial reconcile WARNs the claude section and names it partial" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  # Leaves both marketplaces unregistered (default []); the git-source
  # marketplace's URL is https, so this fails only that add call.
  export MOCK_CLAUDE_FAIL_ARGS="marketplace add https"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "WARN" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"partial"* ]]
}

@test "run_update: a failed plugin update FAILs the claude section" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  export MOCK_CLAUDE_FAIL_ARGS="plugins update -s user superpowers"
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
}

@test "run_update: unreadable settings FAILs claude with zero update calls" {
  export UPDATE_CLAUDE=1
  export _OVERRIDE_CLAUDE_SETTINGS="${BATS_TEST_TMPDIR}/does-not-exist.json"
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  # Assert the phrase unique to the reconcile-rc-1 branch, not the shared word
  # "unreadable": the second manifest read emits "plugin manifest unreadable --
  # updates skipped", which also sets _fatal and also leaves zero update calls,
  # so a bare *"unreadable"* match is satisfied by either branch. Mutation-
  # confirmed: with the rc-1 branch dead, result_claude carried the manifest
  # wording and all 12 tests stayed green.
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"plugin settings unreadable: "* ]]
  # And pin the two wordings apart, so a future edit that re-converges them
  # goes red here rather than silently disarming both tests.
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" != *"manifest unreadable"* ]]
  refute_grep "claude plugins update" "${MOCK_CALLS_FILE}"
}

@test "run_update: a failed re-list of installed plugins FAILs claude with zero update calls" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  # setup_claude_plugins's own reconcile makes the first "plugins list
  # --json" call (marketplace list --json does not advance this counter);
  # run_update's own re-read is the second, which this fails.
  export MOCK_CLAUDE_FAIL_ON_CALL=2
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"installed-plugin list failed"* ]]
  refute_grep "claude plugins update" "${MOCK_CALLS_FILE}"
}

@test "run_update: a partial reconcile followed by a re-list failure keeps both messages in the FAILed result" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  # Both unregistered by default; the git-source marketplace's URL is
  # https, so this fails only that one add call inside setup_claude_plugins
  # (rc 2), and MOCK_CLAUDE_FAIL_ON_CALL=2 separately fails run_update's
  # OWN re-read of the installed-id list (the second "plugins list --json"
  # call; setup_claude_plugins's own read is the first). A fatal early-exit
  # must not drop the message the earlier rc-2 already queued.
  export MOCK_CLAUDE_FAIL_ARGS="marketplace add https"
  export MOCK_CLAUDE_FAIL_ON_CALL=2
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  local _result
  _result="$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")"
  [[ "${_result}" == *"partial"* ]]
  [[ "${_result}" == *"installed-plugin list failed"* ]]
}

@test "run_update: the write guard warning survives a re-list failure" {
  _claude_guard_repo_setup
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_MARKETPLACE_LIST_JSON='[{"name":"claude-plugins-official"},{"name":"caveman"}]'
  # Both plugins start uninstalled, so setup_claude_plugins's own install
  # loop is what dirties settings.json (MOCK_CLAUDE_EDIT_SETTINGS=install)
  # -- before run_update's own re-read fails on the second "plugins list
  # --json" call and never reaches the update loop at all.
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[]'
  export MOCK_CLAUDE_EDIT_SETTINGS=install
  export MOCK_CLAUDE_FAIL_ON_CALL=2
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  local _result
  _result="$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")"
  [[ "${_result}" == *"installed-plugin list failed"* ]]
  [[ "${_result}" == *"changed during plugin provisioning"* ]]
}

@test "run_update: a manifest line with an embedded tab is skipped rather than updated" {
  export UPDATE_CLAUDE=1
  local _settings="${BATS_TEST_TMPDIR}/embedded-tab-settings.json"
  # A JSON string containing a literal \t (two characters: backslash, t)
  # parses to a Python string holding an actual TAB -- exactly the
  # "id containing an embedded tab" case _claude_manifest_split_line's own
  # docblock says a caller must record and skip, never act on. The manifest
  # line becomes "plugin\ta\tb@m\ttrue": split gives _name="a", _extra="true"
  # (non-empty). "a" is deliberately ALSO a real installed id below, so the
  # only thing standing between this test and a real (wrong) update call is
  # the _extra check -- without it, grep -qxF -- "a" <<<"${_installed}"
  # would match and fire "claude plugins update a".
  python3 - "${_settings}" <<'PY'
import json, sys
data = {
    "extraKnownMarketplaces": {"m": {"source": {"source": "github", "repo": "org/m"}}},
    "enabledPlugins": {"good@m": True, "a\tb@m": True},
}
with open(sys.argv[1], "w") as fh:
    json.dump(data, fh)
PY
  export _OVERRIDE_CLAUDE_SETTINGS="${_settings}"
  export MOCK_CLAUDE_MARKETPLACE_LIST_JSON='[{"name":"m"}]'
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"good@m","scope":"user"},{"id":"a","scope":"user"}]'
  run run_update
  [ "$status" -eq 0 ]
  grep -q '^claude plugins update -s user good@m$' "${MOCK_CALLS_FILE}"
  refute_grep '^claude plugins update .*\ba$' "${MOCK_CALLS_FILE}"
}

@test "run_update: an unreadable manifest on the second read FAILs claude instead of silently updating nothing" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_MARKETPLACE_LIST_JSON='[{"name":"claude-plugins-official"},{"name":"caveman"}]'
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  # setup_claude_plugins's own reconcile is the first call to
  # _claude_plugin_manifest and must succeed (else _setup_rc would be 1,
  # never reaching run_update's own second read at all); the wrapper fails
  # only that second call, using a FILE counter -- setup_claude_plugins
  # runs on the left of a pipe, its own subshell, so a shell-variable
  # counter would not be visible here (shell.md: pipeline subshells).
  local _count_file="${BATS_TEST_TMPDIR}/manifest_calls"
  printf '0' > "${_count_file}"
  eval "$(declare -f _claude_plugin_manifest | sed '1s/_claude_plugin_manifest/_real_claude_plugin_manifest_for_test/')"
  _claude_plugin_manifest() {
    local _n
    _n=$(( $(cat "${_count_file}") + 1 ))
    printf '%s' "${_n}" > "${_count_file}"
    [[ "${_n}" -eq 2 ]] && return 1
    _real_claude_plugin_manifest_for_test
  }
  export -f _claude_plugin_manifest _real_claude_plugin_manifest_for_test
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"plugin manifest unreadable"* ]]
  refute_grep "claude plugins update" "${MOCK_CALLS_FILE}"
}

@test "run_update: the write guard WARNs when the update run edits settings.json" {
  _claude_guard_repo_setup
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_MARKETPLACE_LIST_JSON='[{"name":"claude-plugins-official"},{"name":"caveman"}]'
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  export MOCK_CLAUDE_EDIT_SETTINGS=update
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "WARN" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"changed during plugin provisioning"* ]]
}

@test "run_update: a failed update still surfaces the guard warning in the FAILed result" {
  _claude_guard_repo_setup
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_MARKETPLACE_LIST_JSON='[{"name":"claude-plugins-official"},{"name":"caveman"}]'
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"},{"id":"caveman@caveman","scope":"user"}]'
  export MOCK_CLAUDE_EDIT_SETTINGS=update
  export MOCK_CLAUDE_FAIL_ARGS="plugins update -s user caveman"
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  local _result
  _result="$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")"
  [[ "${_result}" == *"changed during plugin provisioning"* ]]
  # Two independent messages (the plugin-failure count and the guard
  # warning) are joined with "; " -- a semicolon AND a space. `IFS='; '`
  # would join on only the first character of IFS (shell.md), silently
  # dropping the space; assert on the real two-character separator so that
  # regression is caught rather than only the substrings either side of it.
  [[ "${_result}" == *"(caveman); "*"changed during plugin provisioning"* ]]
}

# Writes a version-2 installed_plugins.json with one plugin, a user record and
# a project record, at ${_OVERRIDE_CLAUDE_PLUGINS_FILE}. Args: user version,
# user lastUpdated, project version, project lastUpdated. The project record's
# projectPath is a directory that exists, so the prune's gone-path rule does
# not apply to these tests.
_write_plugins_fixture() {
  export _OVERRIDE_CLAUDE_PLUGINS_FILE="${BATS_TEST_TMPDIR}/installed_plugins.json"
  mkdir -p "${BATS_TEST_TMPDIR}/project" || return 1
  printf '{"version":2,"plugins":{"superpowers@claude-plugins-official":[{"scope":"user","version":"%s","lastUpdated":"%s"},{"scope":"project","projectPath":"%s","version":"%s","lastUpdated":"%s"}]}}\n' \
    "$1" "$2" "${BATS_TEST_TMPDIR}/project" "$3" "$4" > "${_OVERRIDE_CLAUDE_PLUGINS_FILE}"
}

@test "run_update: claude plugin update is recorded with -s user" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  run run_update
  [ "$status" -eq 0 ]
  grep -q '^claude plugins update -s user superpowers@claude-plugins-official$' "${MOCK_CALLS_FILE}"
}

@test "run_update: prune removes a redundant project record after the updates ran" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  _write_plugins_fixture 5.0.0 2026-11-05T10:00:00.000Z 5.0.0 2026-11-01T10:00:00.000Z
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed 1"* ]]
  # Records left: user only.
  [ "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print([r["scope"] for r in d["plugins"]["superpowers@claude-plugins-official"]])' "${_OVERRIDE_CLAUDE_PLUGINS_FILE}")" = "['user']" ]
}

@test "run_update: prune line is printed after the update calls" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  _write_plugins_fixture 5.0.0 2026-11-05T10:00:00.000Z 5.0.0 2026-11-01T10:00:00.000Z
  # Record the point at which the prune ran relative to the last update call.
  eval "$(declare -f _claude_prune_plugin_records | sed '1s/_claude_prune_plugin_records/_real_prune_for_test/')"
  _claude_prune_plugin_records() {
    printf 'PRUNE\n' >> "${MOCK_CALLS_FILE}"
    _real_prune_for_test
  }
  run_update > /dev/null
  local _last_update _prune
  _last_update="$(grep -n '^claude plugins update ' "${MOCK_CALLS_FILE}" | tail -1 | cut -d: -f1)"
  _prune="$(grep -n '^PRUNE$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_last_update}" ]
  [ -n "${_prune}" ]
  [ "${_last_update}" -lt "${_prune}" ]
}

@test "run_update: a failed update keeps a newer-dated project record" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  export MOCK_CLAUDE_FAIL_ARGS="plugins update"
  _write_plugins_fixture 4.0.0 2026-10-01T10:00:00.000Z 5.0.0 2026-11-05T10:00:00.000Z
  run_update || true
  grep -q '"scope": *"project"' "${_OVERRIDE_CLAUDE_PLUGINS_FILE}"
}

@test "run_update: an already-at-latest update exit 0 keeps a newer-dated project record" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  _write_plugins_fixture 4.0.0 2026-10-01T10:00:00.000Z 5.0.0 2026-11-05T10:00:00.000Z
  # Shim: update exits 0 with the CLI's no-op message, everything else is the mock.
  local _shim="${BATS_TEST_TMPDIR}/claude-shim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\nif [[ "$1 $2" == "plugins update" ]]; then\n  printf "claude %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\n  printf "already at the latest version\\n"\n  exit 0\nfi\nexec "%s/tests/mocks/claude" "$@"\n' "${REPO_ROOT}" > "${_shim}/claude"
  chmod +x "${_shim}/claude"
  PATH="${_shim}:${PATH}" run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"already at the latest version"* ]]
  grep -q '"scope": *"project"' "${_OVERRIDE_CLAUDE_PLUGINS_FILE}"
}

@test "run_update: an unsupported plugins file version WARNs with refused and leaves the file unchanged" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  export _OVERRIDE_CLAUDE_PLUGINS_FILE="${BATS_TEST_TMPDIR}/installed_plugins.json"
  printf '{"version":3,"plugins":{}}\n' > "${_OVERRIDE_CLAUDE_PLUGINS_FILE}"
  local _before
  _before="$(cat "${_OVERRIDE_CLAUDE_PLUGINS_FILE}")"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "WARN" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"refused"* ]]
  [ "$(cat "${_OVERRIDE_CLAUDE_PLUGINS_FILE}")" = "${_before}" ]
}

@test "run_update --dry-run leaves the plugins file unchanged" {
  export UPDATE_CLAUDE=1
  export DRY_RUN=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  _write_plugins_fixture 5.0.0 2026-11-05T10:00:00.000Z 5.0.0 2026-11-01T10:00:00.000Z
  local _before
  _before="$(cat "${_OVERRIDE_CLAUDE_PLUGINS_FILE}")"
  run run_update
  [ "$status" -eq 0 ]
  [ "$(cat "${_OVERRIDE_CLAUDE_PLUGINS_FILE}")" = "${_before}" ]
}

@test "run_update: prune still runs when every plugin update failed" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  export MOCK_CLAUDE_FAIL_ARGS="plugins update"
  _write_plugins_fixture 5.0.0 2026-10-01T10:00:00.000Z 5.0.0 2026-11-01T10:00:00.000Z
  local _rc=0
  run_update > "${BATS_TEST_TMPDIR}/out" 2>&1 || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "FAIL" ]
  grep -q 'removed 1' "${BATS_TEST_TMPDIR}/out"
  ! command grep -q '"scope": *"project"' "${_OVERRIDE_CLAUDE_PLUGINS_FILE}"
}

@test "run_update: a missing python3 skips the prune and WARNs" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  export _CLAUDE_PRUNE_PYTHON="no-such-python-for-prune"
  run_update > "${BATS_TEST_TMPDIR}/out" 2>&1
  grep -q 'skipped: python3 not found' "${BATS_TEST_TMPDIR}/out"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "WARN" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" == *"skipped: python3 not found"* ]]
}

@test "_claude_prune_plugin_records: silent non-zero exit prints a failure line and returns 2" {
  local _stub="${BATS_TEST_TMPDIR}/prune-stub"
  printf '#!/usr/bin/env bash\nexit 5\n' > "${_stub}"
  chmod +x "${_stub}"
  export _CLAUDE_PRUNE_PYTHON="${_stub}"
  local _rc=0 _out
  _out="$(_claude_prune_plugin_records)" || _rc=$?
  [ "${_rc}" -eq 2 ]
  [ "${_out}" = "skipped: plugin prune failed (exit 5)" ]
}

@test "run_update: prune stderr lands in err_claude" {
  export UPDATE_CLAUDE=1
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  local _stub="${BATS_TEST_TMPDIR}/prune-stub"
  printf '#!/usr/bin/env bash\nprintf "boom-from-prune\\n" >&2\nprintf "refused: stub\\n"\nexit 3\n' > "${_stub}"
  chmod +x "${_stub}"
  export _CLAUDE_PRUNE_PYTHON="${_stub}"
  run_update > /dev/null 2>&1
  grep -q 'boom-from-prune' "${_DOTFILES_RUN_TMPDIR}/err_claude"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_claude")" = "WARN" ]
}
