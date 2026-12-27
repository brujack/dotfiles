#!/usr/bin/env bats

# lib/helpers.sh:ensure_pyenv_global_ansible.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  HOME="${BATS_TEST_TMPDIR}/home"
  export HOME
  mkdir -p "${HOME}"
  # A developer session exports the real PYENV_ROOT, which outranks the fixture HOME.
  unset PYENV_ROOT
}

teardown() {
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# ── installer: ensure_pyenv_global_ansible, loaded via load_setup_env ──
#
# Why it exists: with no ${PYENV_ROOT}/version file, a shell that has no
# PYENV_VERSION (a git hook from a session not started by an interactive zsh,
# cron, `ssh host cmd`) resolves pyenv's "system", which is the first non-shim
# python3 on PATH. On claude and workstation that became linuxbrew's
# python@3.15 on 2026-10-28, which has no PyYAML, and ai-config's pre-commit
# failed there with "No module named 'yaml'".

_make_ansible_venv() {
  local _root="$1"
  mkdir -p "${_root}/versions/3.14.10/envs/ansible"
  ln -s "${_root}/versions/3.14.10/envs/ansible" "${_root}/versions/ansible"
}

@test "ensure_pyenv_global_ansible is a no-op when there is no ansible venv" {
  local _root="${BATS_TEST_TMPDIR}/pyenv_root"
  mkdir -p "${_root}/versions"
  export _OVERRIDE_PYENV_ROOT="${_root}"

  run ensure_pyenv_global_ansible
  [ "$status" -eq 0 ]
  [ ! -e "${_root}/version" ]
}

@test "ensure_pyenv_global_ansible writes ansible when no version file exists" {
  local _root="${BATS_TEST_TMPDIR}/pyenv_root"
  _make_ansible_venv "${_root}"
  export _OVERRIDE_PYENV_ROOT="${_root}"

  run ensure_pyenv_global_ansible
  [ "$status" -eq 0 ]
  [ -f "${_root}/version" ]
  [ "$(cat "${_root}/version")" = "ansible" ]
  [ "$(wc -l < "${_root}/version" | tr -d ' ')" = "1" ]
}

@test "ensure_pyenv_global_ansible is idempotent: a second run leaves the file untouched" {
  local _root="${BATS_TEST_TMPDIR}/pyenv_root"
  _make_ansible_venv "${_root}"
  export _OVERRIDE_PYENV_ROOT="${_root}"

  run ensure_pyenv_global_ansible
  [ "$status" -eq 0 ]
  touch -t 202001010000 "${_root}/version"
  local _before _after
  _before=$(stat -c '%Y' "${_root}/version" 2>/dev/null || stat -f '%m' "${_root}/version")

  run ensure_pyenv_global_ansible
  [ "$status" -eq 0 ]
  _after=$(stat -c '%Y' "${_root}/version" 2>/dev/null || stat -f '%m' "${_root}/version")
  [[ "${_before}" =~ ^[0-9]+$ ]]
  [ "${_before}" = "${_after}" ]
  [ "$(cat "${_root}/version")" = "ansible" ]
}

@test "ensure_pyenv_global_ansible leaves an operator-chosen global alone and warns" {
  local _root="${BATS_TEST_TMPDIR}/pyenv_root"
  _make_ansible_venv "${_root}"
  printf '3.14.10\n' > "${_root}/version"
  export _OVERRIDE_PYENV_ROOT="${_root}"

  run ensure_pyenv_global_ansible
  [ "$status" -eq 0 ]
  [ "$(cat "${_root}/version")" = "3.14.10" ]
  [[ "$output" == *"3.14.10"* ]]
  [[ "$output" == *"pyenv global ansible"* ]]
}

@test "ensure_pyenv_global_ansible fails when the version path is a directory" {
  local _root="${BATS_TEST_TMPDIR}/pyenv_root"
  _make_ansible_venv "${_root}"
  mkdir -p "${_root}/version"
  export _OVERRIDE_PYENV_ROOT="${_root}"

  run ensure_pyenv_global_ansible
  [ "$status" -eq 1 ]
  [[ "$output" == *"is a directory"* ]]
  [ -d "${_root}/version" ]
}

@test "ensure_pyenv_global_ansible fails when the version file cannot be written" {
  local _root="${BATS_TEST_TMPDIR}/pyenv_root"
  _make_ansible_venv "${_root}"
  chmod 0555 "${_root}"
  export _OVERRIDE_PYENV_ROOT="${_root}"

  run ensure_pyenv_global_ansible
  chmod 0755 "${_root}"
  [ "$status" -eq 1 ]
  [ ! -e "${_root}/version" ]
}
