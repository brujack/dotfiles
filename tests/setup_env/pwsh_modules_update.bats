#!/usr/bin/env bats
# The pwsh-modules section of `-t update` and update_pwsh_modules (lib/developer.sh).
# The PowerShell side (pins, installs, removal of old versions) is tested with Pester.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  export HOME="${BATS_TEST_TMPDIR}"
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  : > "${MOCK_CALLS_FILE}"
  unset HAS_AWS HAS_RUST PYENV_ROOT DRY_RUN
  export _OVERRIDE_PYENV_ROOT="${BATS_TEST_TMPDIR}/pyenv"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  export TMPDIR="${BATS_TEST_TMPDIR}"
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}/run"
  mkdir -p "${_DOTFILES_RUN_TMPDIR}"
  _PWSH="${BATS_TEST_TMPDIR}/pwsh"
  cat > "${_PWSH}" << 'STUB'
#!/usr/bin/env bash
printf 'pwsh %s\n' "$*" >> "${MOCK_CALLS_FILE}"
[ -z "$(cat)" ] || printf 'pwsh got stdin\n' >> "${MOCK_CALLS_FILE}"
exit "${MOCK_PWSH_EXIT:-0}"
STUB
  chmod +x "${_PWSH}"
  export _PWSH_BIN="${_PWSH}"
  unset XDG_DATA_HOME
  _MODULES="${HOME}/.local/share/powershell/Modules"
  mkdir -p "${_MODULES}/Az"
}

teardown() {
  assert_no_real_root_paths
}

# One full run (no flag) as a dry run, so every other section stays quiet; the section
# itself is driven through _update_pwsh_modules_section below.
_full_run() {
  export DRY_RUN=1 MACOS=1 HAS_DEVTOOLS=1
  unset LINUX UBUNTU UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # shellcheck disable=SC2329 # invoked by run_update's gitleaks section
  install_gitleaks() { return 0; }
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
}

_status() { cat "${_DOTFILES_RUN_TMPDIR}/status_pwsh-modules"; }
_result() { cat "${_DOTFILES_RUN_TMPDIR}/result_pwsh-modules"; }
_updater_calls() { grep -c '^pwsh-modules-update$' "${MOCK_CALLS_FILE}" || true; }

@test "update_pwsh_modules runs this checkout's updater without a profile, prompt or stdin" {
  update_pwsh_modules <<< "typed by the operator"
  [ "$(grep '^pwsh' "${MOCK_CALLS_FILE}")" = "pwsh -NoProfile -NonInteractive -File ${REPO_ROOT}/update_powershell_modules.ps1" ]
  [ -f "${REPO_ROOT}/update_powershell_modules.ps1" ]
  export MOCK_PWSH_EXIT=3
  run update_pwsh_modules
  [ "$status" -eq 3 ]
}

@test "pwsh-modules: a good update is OK and counts what it installed and removed" {
  export HAS_DEVTOOLS=1
  export MOCK_PWSH_MODULES_OUTPUT="Module 'posh-git' 1.1.0 is already installed
Installing 'Az' 16.5.0
Installing 'PSFzf' 2.7.12
Removed old module version Az 11.2.0
Removed old module version Az.Accounts 2.15.0
Removed old module version PSFzf 2.6.0"
  _update_pwsh_modules_section
  [ "$(_updater_calls)" -eq 1 ]
  [ "$(_status)" = "OK" ]
  [ "$(_result)" = "2 module(s) installed, 3 old version(s) removed" ]
}

@test "pwsh-modules: a run that only removes old versions reports them" {
  export HAS_DEVTOOLS=1
  export MOCK_PWSH_MODULES_OUTPUT="Removed old module version Az 11.2.0
Removed old module version PSFzf 2.6.0"
  _update_pwsh_modules_section
  [ "$(_status)" = "OK" ]
  [ "$(_result)" = "0 module(s) installed, 2 old version(s) removed" ]
}

@test "pwsh-modules: nothing installed or removed reads as no changes" {
  export HAS_DEVTOOLS=1
  export MOCK_PWSH_MODULES_OUTPUT="Module 'posh-git' 1.1.0 is already installed"
  _update_pwsh_modules_section
  [ "$(_status)" = "OK" ]
  [ "$(_result)" = "no changes" ]
}

@test "pwsh-modules: old versions left behind turn a good update into a WARN" {
  export HAS_DEVTOOLS=1
  local _w
  for _w in "Could not remove old module version Az 11.2.0: in use" "No old module version is removed: cannot read what Az 11.2.0 needs"; do
    export MOCK_PWSH_MODULES_OUTPUT=$'Installing \'Az\' 16.5.0\n\e[33;1mWARNING: '"${_w}"$'\e[0m'
    _update_pwsh_modules_section
    [ "$(_status)" = "WARN" ]
    [ "$(_result)" = "1 module(s) installed, 0 old version(s) removed; some old module versions stay, see the output above" ]
  done
}

@test "pwsh-modules: a failed update is FAIL with its output kept" {
  export HAS_DEVTOOLS=1
  export MOCK_PWSH_MODULES_OUTPUT="failed to install module(s): Az" MOCK_PWSH_MODULES_EXIT=1
  # The operator sees it live, and the summary repeats it.
  _update_pwsh_modules_section > "${BATS_TEST_TMPDIR}/shown" 2> /dev/null
  [ "$(_status)" = "FAIL" ]
  grep -qF "failed to install module(s): Az" "${BATS_TEST_TMPDIR}/shown"
  grep -qF "failed to install module(s): Az" "${_DOTFILES_RUN_TMPDIR}/detail_pwsh-modules"
}

@test "pwsh-modules: skips without HAS_DEVTOOLS, without pwsh and under --dry-run, and runs nothing" {
  unset HAS_DEVTOOLS
  _update_pwsh_modules_section
  [ "$(_status) $(_result)" = "SKIP HAS_DEVTOOLS not set" ]
  export HAS_DEVTOOLS=1 _PWSH_BIN="${BATS_TEST_TMPDIR}/absent"
  _update_pwsh_modules_section
  [ "$(_status) $(_result)" = "SKIP pwsh not installed" ]
  export _PWSH_BIN="${_PWSH}" DRY_RUN=1
  _update_pwsh_modules_section
  [ "$(_status) $(_result)" = "SKIP dry run" ]
  refute_grep '^pwsh' "${MOCK_CALLS_FILE}"
}

@test "pwsh-modules: skips a machine with no modules, or only the test tools, instead of installing 2 GB" {
  export HAS_DEVTOOLS=1
  rmdir "${_MODULES}/Az"
  _update_pwsh_modules_section
  [ "$(_status) $(_result)" = "SKIP no PowerShell modules installed" ]
  mkdir -p "${_MODULES}/Pester" "${_MODULES}/PSScriptAnalyzer"
  _update_pwsh_modules_section
  [ "$(_status) $(_result)" = "SKIP no PowerShell modules installed" ]
  rm -r "${_MODULES}"
  _update_pwsh_modules_section
  [ "$(_status) $(_result)" = "SKIP no PowerShell modules installed" ]
  [ "$(_updater_calls)" -eq 0 ]
  export XDG_DATA_HOME="${BATS_TEST_TMPDIR}/xdg"
  mkdir -p "${XDG_DATA_HOME}/powershell/Modules/posh-git"
  _update_pwsh_modules_section
  [ "$(_updater_calls)" -eq 1 ]
}

@test "pwsh-modules: outside bats the updater seam is ignored" {
  export HAS_DEVTOOLS=1
  BATS_TEST_TMPDIR="" _update_pwsh_modules_section
  [ "$(_updater_calls)" -eq 0 ]
  grep -q '^pwsh -NoProfile -NonInteractive -File ' "${MOCK_CALLS_FILE}"
}

@test "run_update runs the pwsh-modules section on a full run and skips it on a narrowed one" {
  _full_run
  run_update || true
  [ "$(_status) $(_result)" = "SKIP dry run" ]
  export UPDATE_BREW=1
  run_update || true
  [ "$(_status) $(_result)" = "SKIP flag not set" ]
  [ "$(_updater_calls)" -eq 0 ]
}

@test "_UPDATE_SECTION_ORDER lists pwsh-modules after gems" {
  [[ "${_UPDATE_SECTION_ORDER[*]}" == *" gems pwsh-modules git-repos "* ]]
}
