#!/usr/bin/env bats

# `run --separate-stderr` needs bats 1.5.0; without this each use emits BW02.
bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  # run_setup_user tests below reach setup_dotfile_symlinks and need the fixture.
  export LOAD_MOCKS_AI_CONFIG=1
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  load_setup_env
  # install_github_cli_linux writes a keyring and a source list; tests/mocks/sudo
  # execs real tee/install/mv, so unset seams would write the real /etc/apt.
  # _APT_KEY_TMP_ROOT is needed because BSD mktemp -d ignores TMPDIR.
  export _GH_CLI_KEYRING="${BATS_TEST_TMPDIR}/apt/keyrings/githubcli-archive-keyring.gpg"
  export _GH_CLI_SOURCES_LIST="${BATS_TEST_TMPDIR}/apt/sources.list.d/github-cli.list"
  mkdir -p "${BATS_TEST_TMPDIR}/apt/sources.list.d" "${BATS_TEST_TMPDIR}/apt-key-tmp"
  export _APT_KEY_TMP_ROOT="${BATS_TEST_TMPDIR}/apt-key-tmp"
  export MOCK_CURL_STDOUT='fake-gh-keyring-bytes'
  export _APT_KEY_GPG_BIN="${REPO_ROOT}/tests/mocks/gpg-keyring"
  # load_setup_env sources real detect_env(), which sets HAS_AWS=1 for real
  # on this box's actual profile (mac_workstation) -- nothing about that is
  # test fixture. run_update's aws section now performs real signature
  # verification (_aws_verify_pkg/_aws_verify_zip), which the mock gpg and
  # tests/mocks/pkgutil's default MOCK_PKGUTIL_EXIT=1 both fail. So a test
  # that never mentions AWS at all was silently exercising it anyway and
  # failing on an unmocked verifier. Unset it here, at setup() scope rather
  # than per-test (tdd.md pitfall E2): a per-test guard leaves the trap
  # armed for the next test someone adds to this file, which is exactly how
  # 15 tests inherited this one. The install_aws_tools tests below and the
  # run_brew_install tests each `export HAS_AWS=1` or unset it themselves
  # explicitly and are unaffected.
  unset HAS_AWS
  # Same trap for HAS_RUST: the rust section now SKIPs without it, so a test that
  # inherits it from a developer profile passes there and fails on CI.
  unset HAS_RUST
  # PYENV_ROOT is exported for real by this developer session's own pyenv
  # shell integration (/Users/bruce/.pyenv), and run_update's new
  # pyenv-shims section resolves _OVERRIDE_PYENV_ROOT, then PYENV_ROOT,
  # then HOME as its fallback chain -- same shape as the HAS_AWS fix above.
  # Left set, any test that reaches _run_all or UPDATE_BREW/UPDATE_PIP would
  # find the operator's REAL ansible venv (versions/ansible/bin).
  # Unset here so the fallback lands on the redirected HOME below instead,
  # where no venv exists and the section is a no-op SKIP by default.
  unset PYENV_ROOT
  # Absence of PYENV_ROOT is not isolation by itself -- a test that exports
  # it later (or a future call site that reads it before this file's own
  # HOME redirect takes effect) would still resolve against the operator's
  # real ~/.pyenv. Pin the root positively, at setup() scope rather than
  # per-test (tdd.md pitfall E2): a per-test guard leaves the trap armed for
  # the next test someone adds to this file.
  export _OVERRIDE_PYENV_ROOT="${BATS_TEST_TMPDIR}/pyenv"
  # Minimal env so workflow functions don't crash on missing vars
  export HOME="${BATS_TEST_TMPDIR}"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  # This file's 267 run_* invocations each call _dotfiles_run_tmpdir_setup once.
  # bats sets BATS_TEST_TMPDIR but leaves TMPDIR at the system temp dir, so
  # without this every invocation leaks a real dotfiles-run.* dir there.
  export TMPDIR="${BATS_TEST_TMPDIR}"
  # run_setup_user and run_update call install_gitleaks, which downloads a
  # release binary; stub it at setup() scope so no test reaches the network.
  # Tests that exercise the wiring redefine it per test.
  install_gitleaks() { return 0; }
}

teardown() {
  # Defined only once a test has sourced tests/helpers/http_listener.bash.
  if declare -F stop_http_listener >/dev/null; then stop_http_listener; fi
  assert_no_real_root_paths
}

# ── _cheat_fetch ──────────────────────────────────────────────────────────────

# Prints the -o path curl was given for URL $1, read from the recorded call.
_cheat_tmp_from_calls() {
  sed -n "s|^curl .* -o \([^ ]*\) --max-time .*${1}\$|\1|p" "${MOCK_CALLS_FILE}" | tail -1
}

_cheat_seed() {
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
}

@test "_cheat_fetch: good body replaces dest with mode and leaves no temp file" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'#!/bin/bash\necho hi'
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 0 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "${MOCK_CURL_STDOUT}" ]
  [ "$(stat -c '%a' "${HOME}/bin/cht.sh" 2>/dev/null || stat -f '%OLp' "${HOME}/bin/cht.sh")" = "750" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: curl failure returns 1, dest untouched, temp removed" {
  _cheat_seed
  export MOCK_CURL_FAIL_URL=example.test
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 1 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: empty body returns 1, dest untouched, temp removed" {
  _cheat_seed
  unset MOCK_CURL_STDOUT
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 1 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: wrong first line returns 1, dest untouched, temp removed" {
  _cheat_seed
  export MOCK_CURL_STDOUT='Unknown topic.'
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 1 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: a #-prefixed body that is not the head returns 1, dest untouched, temp removed" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'# Unknown topic\nx'
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 1 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: head appearing mid-line (not as a prefix) returns 1" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'x #!/bin/bash\n'
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 1 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: empty head returns 2 without fetching" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 ""
  [ "$status" -eq 2 ]
  refute_grep 'example.test' "${MOCK_CALLS_FILE}"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
}

@test "_cheat_fetch: a missing curl (127/126) returns 2, not 1, dest untouched, temp removed" {
  _cheat_seed
  local _code tmp
  for _code in 127 126; do
    # 127/126 means curl itself could not run: a local fault, never an
    # upstream one, so it must not be reported as "fetch failed".
    eval "curl() { printf 'curl %s\\n' \"\$*\" >> \"\${MOCK_CALLS_FILE}\"; return ${_code}; }"
    run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
    [ "$status" -eq 2 ]
    [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
    tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
    [ -n "${tmp}" ]
    [ ! -e "${tmp}" ]
  done
}

@test "_cheat_fetch: mv failure returns 2, dest untouched, temp removed" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  export MOCK_MV_FAIL_ARGS=".cht.sh."
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 2 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: bounds the transfer with --max-time 10" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 0 ]
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}" | grep -qF 'https://example.test/x'
}

@test "_cheat_fetch returns 1 and keeps dest when curl writes a valid head then fails" {
  _cheat_seed
  curl() {
    printf "curl %s\n" "$*" >> "${MOCK_CALLS_FILE}"
    printf '#!/bin/bash\npartial' > "$3"
    return 28
  }
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 1 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: chmod failure returns 2, dest untouched, temp removed" {
  _cheat_seed
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  export MOCK_CHMOD_EXIT=1
  run _cheat_fetch https://example.test/x "${HOME}/bin/cht.sh" 750 '#!'
  [ "$status" -eq 2 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://example.test/x')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "_cheat_fetch: mktemp failure returns 2 without fetching or creating dest" {
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  run _cheat_fetch https://example.test/x "${HOME}/nonexistent/cht.sh" 750 '#!'
  [ "$status" -eq 2 ]
  refute_grep 'example.test' "${MOCK_CALLS_FILE}"
  [ ! -e "${HOME}/nonexistent/cht.sh" ]
}

# ── run_setup_user — coarse-grained (macOS) ───────────────────────────────────

@test "run_setup_user clones dotfiles repo on macOS when missing" {
  export MACOS=1
  unset LINUX UBUNTU
  rm -rf "${PERSONAL_GITREPOS:?}/${DOTFILES:?}"
  run_setup_user
  grep -q "git clone" "${MOCK_CALLS_FILE}"
}

@test "run_setup_user fails loudly naming LOAD_MOCKS_AI_CONFIG=1 when the ai-config fixture is not opted in" {
  export MACOS=1
  unset LINUX UBUNTU
  unset LOAD_MOCKS_AI_CONFIG
  load_mocks
  run run_setup_user
  [ "${status}" -eq 1 ]
  [[ ${output} == *"Cannot list tracked items"* ]]
  [[ ${output} == *"LOAD_MOCKS_AI_CONFIG=1"* ]]
}

@test "run_setup_user continues past install_bats returning 2 with a warning" {
  export MACOS=1
  unset LINUX UBUNTU
  install_bats() { return 2; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"install_bats"* ]]
  [[ "$output" == *"Creating ${HOME}/bin"* ]]
  [ -d "${HOME}/bin" ]
}

@test "setup_user warns and continues when authorized-keys returns 2" {
  export MACOS=1
  unset LINUX UBUNTU
  run_authorized_keys() { return 2; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"authorized_keys has keys outside the registry"* ]]
  [[ "$output" == *"Setting up cheat.sh"* ]]
}

@test "setup_user fails when authorized-keys returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  run_authorized_keys() { return 1; }
  run run_setup_user
  [ "$status" -eq 1 ]
  [[ "$output" != *"Setting up cheat.sh"* ]]
}

@test "setup_user calls authorized-keys after symlinks" {
  export MACOS=1
  unset LINUX UBUNTU
  setup_dotfile_symlinks() { printf 'symlinks\n' >> "${BATS_TEST_TMPDIR}/order"; return 0; }
  run_authorized_keys() { printf 'authkeys\n' >> "${BATS_TEST_TMPDIR}/order"; return 0; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [ "$(grep -n -e symlinks -e authkeys "${BATS_TEST_TMPDIR}/order" | tr '\n' ' ')" = "1:symlinks 2:authkeys " ]
}

@test "setup_user runs the WSL sshd drop-in after authorized-keys" {
  export MACOS=1
  unset LINUX UBUNTU
  run_authorized_keys() { printf 'authkeys\n' >> "${BATS_TEST_TMPDIR}/order"; return 0; }
  run_wsl_sshd_dropin() { printf 'dropin\n' >> "${BATS_TEST_TMPDIR}/order"; return 0; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [ "$(grep -n -e authkeys -e dropin "${BATS_TEST_TMPDIR}/order" | tr '\n' ' ')" = "1:authkeys 2:dropin " ]
}

@test "setup_user fails when the WSL sshd drop-in returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  run_wsl_sshd_dropin() { return 1; }
  run run_setup_user
  [ "$status" -eq 1 ]
  [[ "$output" != *"Setting up cheat.sh"* ]]
}

@test "run_setup_user stops when install_bats returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  install_bats() { return 1; }
  run run_setup_user
  [ "$status" -eq 1 ]
  [[ "$output" != *"Creating ${HOME}/bin"* ]]
  [ ! -d "${HOME}/bin" ]
}

@test "run_setup_user creates HOME/bin on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  run_setup_user
  [ -d "${HOME}/bin" ]
}

@test "run_setup_user creates HOME/go-work on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  run_setup_user
  [ -d "${HOME}/go-work" ]
}

@test "run_setup_user leaves a pre-seeded cht.sh binary unchanged when its fetch fails" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING\n" > "${HOME}/bin/cht.sh"
  # A local curl() override scoped to exactly this URL, falling through to
  # the real mock for everything else. run_setup_user makes several other
  # curl calls (rosetta, terraform skill, ai-config, ...) before reaching
  # this section, and a bare failure knob would take those down too.
  curl() {
    [[ "${*: -1}" == *"cht.sh/:cht.sh" ]] && return 22
    command curl "$@"
  }
  export -f curl
  run run_setup_user
  [ "$status" -eq 0 ]
  # The fetch goes into a mktemp temp file and replaces the destination with
  # mv only on success, so a failed fetch must leave the file that was there
  # before the call byte-for-byte, not an empty one.
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
}

@test "run_setup_user does not create ~/.zsh.d/_cht when the completion fetch fails" {
  export MACOS=1
  unset LINUX UBUNTU
  curl() {
    [[ "${*: -1}" == *"cheat.sh/:zsh" ]] && return 22
    command curl "$@"
  }
  export -f curl
  run run_setup_user
  [ "$status" -eq 0 ]
  # Never-retry hazard: the install path guards this fetch with `[[ ! -f ]]`,
  # so a failed fetch that left a 0-byte destination would satisfy that guard
  # forever. The fetch lands in a mktemp temp file and is mv'd into place only
  # on success, so the target must be ABSENT, not merely empty -- that absence
  # is what lets a subsequent run retry.
  [ ! -f "${HOME}/.zsh.d/_cht" ]
}

@test "run_setup_user does not attempt chmod when the cht.sh binary fetch fails" {
  export MACOS=1
  unset LINUX UBUNTU
  # chmod must only run after a successful fetch; a failed one must never
  # reach it, for the temp file or the destination.
  curl() {
    [[ "${*: -1}" == *"cht.sh/:cht.sh" ]] && return 22
    command curl "$@"
  }
  export -f curl
  run run_setup_user
  [ "$status" -eq 0 ]
  # The mock chmod is a pass-through that silences its own errors and exit
  # code (`/bin/chmod "$@" 2>/dev/null || true`), so asserting on stderr
  # text or a non-zero status cannot discriminate here -- only the call log
  # can. -F with the directory prefix covers both the temp and the destination.
  refute_grep "chmod 750 ${HOME}/bin/" "${MOCK_CALLS_FILE}" -F
}

@test "run_setup_user warns that the cht.sh binary fetch failed and continues" {
  export MACOS=1
  unset LINUX UBUNTU
  # The sibling completion fetch must succeed, or the default mock's empty
  # body would fail it too and this test could not tell the two warnings apart.
  curl() {
    local _o="" _i; local -a _a=("$@")
    for ((_i = 0; _i < ${#_a[@]}; _i++)); do [[ ${_a[_i]} == -o ]] && _o=${_a[_i + 1]}; done
    case "${*: -1}" in
      *"cht.sh/:cht.sh") return 22 ;;
      *"cheat.sh/:zsh") printf '#compdef cht.sh\n' > "${_o:?}" ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" != *"cheat.sh completion fetch failed"* ]]
  # Exact phrase: a looser `cht.sh` match also passes on a box where the real
  # binary is on PATH, because run_setup_user then prints "cht.sh is installed".
  [[ "$output" == *"cheat.sh binary fetch failed"* ]]
  [ -d "${HOME}/go-work" ]
}

@test "run_setup_user warns that the cheat.sh completion fetch failed" {
  export MACOS=1
  unset LINUX UBUNTU
  # The binary fetch must succeed, or the default mock's empty body would fail
  # it too and this test could not tell the two warnings apart.
  curl() {
    local _o="" _i; local -a _a=("$@")
    for ((_i = 0; _i < ${#_a[@]}; _i++)); do [[ ${_a[_i]} == -o ]] && _o=${_a[_i + 1]}; done
    case "${*: -1}" in
      *"cheat.sh/:zsh") return 22 ;;
      *"cht.sh/:cht.sh") printf '#!/bin/bash\n' > "${_o:?}" ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"cheat.sh completion fetch failed"* ]]
  [[ "$output" != *"cheat.sh binary fetch failed"* ]]
}

@test "run_setup_user keeps a pre-seeded binary and removes the temp when curl fails" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export MOCK_CURL_FAIL_URL="cht.sh/:cht.sh"
  run run_setup_user
  [ "$status" -eq 0 ]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_setup_user bounds both cheat.sh fetches with --max-time 10" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  run run_setup_user
  [ "$status" -eq 0 ]
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}" | grep -qF 'https://cht.sh/:cht.sh'
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}" | grep -qF 'https://cheat.sh/:zsh'
}

# Installs a curl() override for run_setup_user that gives each cheat.sh URL its
# own body (CHEAT_BIN_BODY / CHEAT_COMP_BODY) and records the call so
# _cheat_tmp_from_calls can find the temp file.
_cheat_su_curl() {
  curl() {
    local _o="" _i; local -a _a=("$@")
    for ((_i = 0; _i < ${#_a[@]}; _i++)); do [[ ${_a[_i]} == -o ]] && _o=${_a[_i + 1]}; done
    case "${*: -1}" in
      *"cht.sh/:cht.sh") printf "curl %s\n" "$*" >> "${MOCK_CALLS_FILE}"; printf '%s' "${CHEAT_BIN_BODY}" > "${_o:?}" ;;
      *"cheat.sh/:zsh") printf "curl %s\n" "$*" >> "${MOCK_CALLS_FILE}"; printf '%s' "${CHEAT_COMP_BODY}" > "${_o:?}" ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
}

@test "run_setup_user refuses a binary body whose first line is not #! and keeps the old file" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export CHEAT_BIN_BODY=$'# Unknown topic\nx' CHEAT_COMP_BODY=$'#compdef cht.sh\n'
  _cheat_su_curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"cheat.sh binary fetch failed"* ]]
  [[ "$output" != *"cheat.sh completion fetch failed"* ]]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_setup_user refuses a completion body whose first line is not #compdef and creates nothing" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  rm -f "${HOME}/.zsh.d/_cht"
  export CHEAT_BIN_BODY=$'#!/bin/bash\n' CHEAT_COMP_BODY=$'# x\n'
  _cheat_su_curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"cheat.sh completion fetch failed"* ]]
  [[ "$output" != *"cheat.sh binary fetch failed"* ]]
  [ ! -e "${HOME}/.zsh.d/_cht" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://cheat.sh/:zsh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_setup_user reports a binary rename failure as install failed, not fetch failed" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export CHEAT_BIN_BODY=$'#!/bin/bash\nx' CHEAT_COMP_BODY=$'#compdef cht.sh\n'
  export MOCK_MV_FAIL_ARGS=".cht.sh."
  _cheat_su_curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"cheat.sh binary install failed"* ]]
  [[ "$output" != *"cheat.sh binary fetch failed"* ]]
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_setup_user reports a completion rename failure as install failed, not fetch failed" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  rm -f "${HOME}/.zsh.d/_cht"
  export CHEAT_BIN_BODY=$'#!/bin/bash\nx' CHEAT_COMP_BODY=$'#compdef cht.sh\n'
  export MOCK_MV_FAIL_ARGS="._cht."
  _cheat_su_curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"cheat.sh completion install failed"* ]]
  [[ "$output" != *"cheat.sh completion fetch failed"* ]]
  [[ "$output" != *"cheat.sh binary"* ]]
  [ ! -e "${HOME}/.zsh.d/_cht" ]
  local tmp
  tmp="$(_cheat_tmp_from_calls 'https://cheat.sh/:zsh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_setup_user installs the cheat.sh binary 750 and completion 644" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  chmod 600 "${HOME}/bin/cht.sh"
  rm -f "${HOME}/.zsh.d/_cht"
  curl() {
    local _o="" _i; local -a _a=("$@")
    for ((_i = 0; _i < ${#_a[@]}; _i++)); do [[ ${_a[_i]} == -o ]] && _o=${_a[_i + 1]}; done
    case "${*: -1}" in
      *"cht.sh/:cht.sh") printf "curl %s\n" "$*" >> "${MOCK_CALLS_FILE}"; printf '#!/bin/bash\n' > "${_o:?}" ;;
      *"cheat.sh/:zsh") printf "curl %s\n" "$*" >> "${MOCK_CALLS_FILE}"; printf '#compdef cht.sh\n' > "${_o:?}" ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  run run_setup_user
  [ "$status" -eq 0 ]
  [ "$(_cheat_mode "${HOME}/bin/cht.sh")" = "750" ]
  [ "$(_cheat_mode "${HOME}/.zsh.d/_cht")" = "644" ]
}

# ── run_setup_user — platform branching ───────────────────────────────────────

@test "run_setup_user calls install_rosetta on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  run_setup_user
  grep -q "rosetta" "${MOCK_CALLS_FILE}"
}

@test "run_setup_user does not call install_rosetta on Linux" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  run_setup_user
  ! grep -q "rosetta" "${MOCK_CALLS_FILE}"
}

@test "run_setup_user on Linux: apt install curl sees DEBIAN_FRONTEND=noninteractive" {
  unset MACOS DEBIAN_FRONTEND
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  mkdir -p "${HOME}/bin"
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run_setup_user
  grep -qE '^frontend: apt install curl -y DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "run_setup_user calls install_bats on Linux when bats is missing" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export MOCK_WHICH_MISSING=bats
  run_setup_user
  grep -q "apt-get install -y bats" "${MOCK_CALLS_FILE}"
}

@test "run_setup_user calls install_bats on macOS, and aborts when it returns non-zero" {
  export MACOS=1
  unset LINUX UBUNTU
  install_bats() { printf 'BATS_STUB\n'; return 1; }
  clone_or_update_dotfiles() { printf 'LATER_STEP_CALLED\n'; return 0; }
  run run_setup_user
  [ "$status" -ne 0 ]
  [[ "$output" == *BATS_STUB* ]]
  [[ "$output" != *LATER_STEP_CALLED* ]]
}

# ── setup_claude_plugins ──────────────────────────────────────────────────────

@test "setup_claude_plugins installs plugin when not listed" {
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[]'
  setup_claude_plugins
  # Pins `-s user` explicitly rather than inheriting `--scope`'s default
  # (currently "user"). What this guards is REMOVAL of the flag: tests/mocks/claude
  # records argv, so the assertion observes our own invocation and could NOT go red
  # on an upstream default change. See lib/workflows.sh.
  grep -q "claude plugins install -s user superpowers@claude-plugins-official" "${MOCK_CALLS_FILE}"
}

@test "setup_claude_plugins skips install when plugin already listed" {
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  setup_claude_plugins
  # Flag-agnostic on purpose. Pinning the exact flags here would make this
  # assertion vacuous the moment they change -- "install was skipped" and
  # "install ran in a form this pattern no longer matches" would both satisfy
  # it, and only the first is the behaviour under test.
  ! grep -q "plugins install .*superpowers@claude-plugins-official" "${MOCK_CALLS_FILE}"
}

@test "run_setup_user calls setup_claude_plugins" {
  export MACOS=1
  unset LINUX UBUNTU
  local _called=0
  setup_claude_plugins() { _called=1; return 0; }
  run_setup_user
  [ "${_called}" -eq 1 ]
}

@test "run_setup_user returns non-zero when setup_claude_plugins fails" {
  export MACOS=1
  unset LINUX UBUNTU
  setup_claude_plugins() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

@test "run_setup_user completes and warns partial when provision_claude_plugins returns 2" {
  export MACOS=1
  unset LINUX UBUNTU
  provision_claude_plugins() { return 2; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"partial"* ]]
}

@test "run_setup_user returns non-zero when provision_claude_plugins returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  provision_claude_plugins() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

# ── run_setup_user: install_git_hooks_all_repos wiring ────────────────────────

@test "run_setup_user calls install_git_hooks_all_repos" {
  export MACOS=1
  unset LINUX UBUNTU
  local _marker="${BATS_TEST_TMPDIR}/git_hooks_sweep.ran"
  install_git_hooks_all_repos() { touch "${_marker}"; return 0; }
  run run_setup_user
  # Assert status as well as the marker: the marker alone is satisfied both by
  # run_setup_user succeeding and by it touching the marker then failing at a
  # later `|| return 1` step, and those need different responses.
  [ "$status" -eq 0 ]
  [ -f "${_marker}" ]
}

@test "run_setup_user returns 0 when install_git_hooks_all_repos returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  install_git_hooks_all_repos() { return 1; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"git hooks sweep reported failures"* ]]
  [[ "$output" != *"gaps or a pinned core.hooksPath"* ]]
}

@test "run_setup_user warns partial success (not failure) when install_git_hooks_all_repos returns 2" {
  export MACOS=1
  unset LINUX UBUNTU
  install_git_hooks_all_repos() { return 2; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"git hooks sweep reported gaps or a pinned core.hooksPath"* ]]
  [[ "$output" != *"git hooks sweep reported failures"* ]]
}

@test "run_setup_user still calls _ledger_write_run_entry when install_git_hooks_all_repos returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  local _marker="${BATS_TEST_TMPDIR}/ledger_write.ran"
  install_git_hooks_all_repos() { return 1; }
  _ledger_write_run_entry() { touch "${_marker}"; }
  run run_setup_user
  [ -f "${_marker}" ]
}

@test "run_setup_user calls install_git_hooks_all_repos after setup_claude_plugins" {
  export MACOS=1
  unset LINUX UBUNTU
  local _log="${BATS_TEST_TMPDIR}/order.log"
  : > "${_log}"
  setup_claude_plugins() { printf 'plugins\n' >> "${_log}"; return 0; }
  install_git_hooks_all_repos() { printf 'sweep\n' >> "${_log}"; return 0; }
  run run_setup_user
  [ "$(sed -n '1p' "${_log}")" = "plugins" ]
  [ "$(sed -n '2p' "${_log}")" = "sweep" ]
}

# ── run_setup_user: install_gitleaks wiring ───────────────────────────────────

@test "run_setup_user calls install_gitleaks before install_git_hooks_all_repos" {
  export MACOS=1
  unset LINUX UBUNTU
  local _log="${BATS_TEST_TMPDIR}/order.log"
  : > "${_log}"
  install_gitleaks() { printf 'gitleaks\n' >> "${_log}"; return 0; }
  install_git_hooks_all_repos() { printf 'sweep\n' >> "${_log}"; return 0; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [ "$(sed -n '1p' "${_log}")" = "gitleaks" ]
  [ "$(sed -n '2p' "${_log}")" = "sweep" ]
  [[ "$output" != *"gitleaks install failed"* ]]
}

@test "run_setup_user warns and still runs the sweep when install_gitleaks returns 1" {
  export MACOS=1
  unset LINUX UBUNTU
  local _marker="${BATS_TEST_TMPDIR}/git_hooks_sweep.ran"
  install_gitleaks() { return 1; }
  install_git_hooks_all_repos() { touch "${_marker}"; return 0; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitleaks install failed — pushes in repos whose pre-push hook scans for secrets will block until it succeeds; re-run ./setup_env.sh -t setup_user or a full ./setup_env.sh -t update (not --brew-only or --claude-only)"* ]]
  [ -f "${_marker}" ]
}

@test "run_setup_user warns and still runs the sweep when install_gitleaks returns an unknown rc (127)" {
  export MACOS=1
  unset LINUX UBUNTU
  local _marker="${BATS_TEST_TMPDIR}/git_hooks_sweep.ran"
  install_gitleaks() { return 127; }
  install_git_hooks_all_repos() { touch "${_marker}"; return 0; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitleaks install failed"* ]]
  [ -f "${_marker}" ]
}

@test "run_setup_user logs no install-failed warning and still runs the sweep when install_gitleaks returns 2" {
  export MACOS=1
  unset LINUX UBUNTU
  local _marker="${BATS_TEST_TMPDIR}/git_hooks_sweep.ran"
  install_gitleaks() { return 2; }
  install_git_hooks_all_repos() { touch "${_marker}"; return 0; }
  run run_setup_user
  [ "$status" -eq 0 ]
  [[ "$output" != *"gitleaks install failed"* ]]
  [ -f "${_marker}" ]
}

@test "setup_env.sh passes bash -n with the git_hooks.sh source line" {
  run bash -n "${REPO_ROOT}/setup_env.sh"
  [ "$status" -eq 0 ]
}

# ── run_setup_or_developer ────────────────────────────────────────────────────

@test "run_setup_or_developer continues past incomplete Ubuntu packages (rc 2)" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  install_ubuntu_packages() { return 2; }
  local _marker="${BATS_TEST_TMPDIR}/cargo.ran"
  install_cargo_tools() { touch "${_marker}"; }
  install_aws_tools() { :; }
  setup_vim_plugins() { :; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  [ -f "${_marker}" ]
  [[ "$output" == *"ubuntu packages incomplete"* ]]
}

@test "run_setup_or_developer stops when the Ubuntu base packages fail (rc 1)" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  install_ubuntu_packages() { return 1; }
  local _marker="${BATS_TEST_TMPDIR}/cargo.ran"
  install_cargo_tools() { touch "${_marker}"; }
  run run_setup_or_developer
  [ "$status" -eq 1 ]
  [ ! -e "${_marker}" ]
}

@test "run_setup_or_developer creates credential directories" {
  export MACOS=1
  unset LINUX UBUNTU
  export SETUP=1
  run run_setup_or_developer
  [ -d "${HOME}/.aws" ]
}

@test "run_setup_or_developer calls brew update on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  export SETUP=1
  run run_setup_or_developer
  grep -q "brew update" "${MOCK_CALLS_FILE}"
}

@test "run_setup_or_developer calls apt-get on Ubuntu" {
  unset MACOS HAS_DOCKER
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export SETUP=1
  run run_setup_or_developer
  grep -q "apt" "${MOCK_CALLS_FILE}"
}

@test "run_setup_or_developer does not call apt-get on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  export SETUP=1
  run run_setup_or_developer
  ! grep -q "apt-get install" "${MOCK_CALLS_FILE}"
}

# ── install_macos_packages ────────────────────────────────────────────────────

@test "install_macos_packages symlinks Brewfile at BREWFILE_LOC" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  run install_macos_packages
  [[ -L "${BREWFILE_LOC}/Brewfile" ]]
}

@test "install_macos_packages calls brew update when brew is present" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  run install_macos_packages
  grep -q "brew update" "${MOCK_CALLS_FILE}"
}

@test "install_macos_packages calls softwareupdate" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  run install_macos_packages
  grep -q "softwareupdate" "${MOCK_CALLS_FILE}"
}

@test "install_macos_packages returns non-zero when brew_update fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  brew_update() { return 1; }
  run install_macos_packages
  [ "$status" -ne 0 ]
}

@test "install_macos_packages continues when only a cask upgrade failed (brew_update rc 2)" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  brew_update() { return 2; }
  install_macos_casks() { echo "CASKS_RAN"; return 0; }
  run install_macos_packages
  [[ "$output" == *"CASKS_RAN"* ]]
  grep -q "softwareupdate" "${MOCK_CALLS_FILE}"
}

@test "install_macos_packages does not call softwareupdate when brew_update fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  brew_update() { return 1; }
  run install_macos_packages
  ! grep -q "softwareupdate" "${MOCK_CALLS_FILE}"
}

@test "install_macos_packages returns non-zero when install_macos_casks fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  install_macos_casks() { return 1; }
  run install_macos_packages
  [ "$status" -ne 0 ]
}

@test "install_macos_packages does not call softwareupdate when install_macos_casks fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  mkdir -p "${HOME}/scripts"
  touch "${HOME}/scripts/.osx.sh"
  chmod +x "${HOME}/scripts/.osx.sh"
  install_macos_casks() { return 1; }
  run install_macos_packages
  ! grep -q "softwareupdate" "${MOCK_CALLS_FILE}"
}

# ── install_ubuntu_packages: one failing step must not cost the rest ────────
#
# Backlog row "a hard package failure aborts -t developer": every step was
# chained with `|| return 1`, and most steps return whatever their LAST
# command returned, so one flaky third-party repo
# aborted every later step and -- through run_setup_or_developer and
# setup_env.sh's _run_or_exit -- the whole pyenv/ansible half. Every step after
# the base packages now runs regardless; failures are collected and named, and
# the function returns 2. Every sub-function is stubbed so the ONLY variable is
# the return code of the step under test.
_stub_ubuntu_steps() {
  _install_ubuntu_base_packages() { :; }
  _install_ubuntu_inotify() { :; }
  _install_ubuntu_kernel_keys() { :; }
  _install_ubuntu_perf() { :; }
  _install_ubuntu_tmp_inodes() { :; }
  _install_ubuntu_workstation() { :; }
  _install_ubuntu_powershell() { :; }
  _install_ubuntu_go() { :; }
  _install_ubuntu_docker() { :; }
  _install_ubuntu_nvidia() { :; }
  _install_ubuntu_k8s_tools() { :; }
  _install_ubuntu_hashicorp() { :; }
  _install_ubuntu_rex() { :; }
  _install_ubuntu_cloud_tools() { :; }
  _install_ubuntu_brew_packages() { :; }
  _install_ubuntu_gui_tools() { :; }
  _install_ubuntu_misc() { printf 'MISC_STEP_RAN\n'; }
  _install_ubuntu_rust() { printf 'RUST_STEP_RAN\n'; }
}

@test "install_ubuntu_packages returns 0 when every step succeeds" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_ubuntu_steps
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "$output" == *"MISC_STEP_RAN"* ]]
}

@test "install_ubuntu_packages runs every later step when any one step fails, and names it" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  local _step
  for _step in kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools; do
    _stub_ubuntu_steps
    eval "_install_ubuntu_${_step}() { return 1; }"
    run --separate-stderr install_ubuntu_packages
    [ "$status" -eq 2 ] || { printf 'step %s: status %s\n' "${_step}" "$status" >&3; return 1; }
    [[ "$output" == *"MISC_STEP_RAN"* ]] || { printf 'step %s: misc did not run\n' "${_step}" >&3; return 1; }
    [[ "$stderr" == *"${_step}"* ]] || { printf 'step %s: not named in stderr\n' "${_step}" >&3; return 1; }
  done
}

@test "install_ubuntu_packages names every failed step, not just the first" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_ubuntu_steps
  _install_ubuntu_docker() { return 1; }
  _install_ubuntu_hashicorp() { return 1; }
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"docker"* ]]
  [[ "$stderr" == *"hashicorp"* ]]
}

@test "install_ubuntu_packages treats a partial brew result (rc 2) as a failed step" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_ubuntu_steps
  _install_ubuntu_brew_packages() { return 2; }
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"RUST_STEP_RAN"* ]]
  [[ "$stderr" == *"brew_packages"* ]]
}

@test "install_ubuntu_packages skips nvidia when docker failed, and names both" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_ubuntu_steps
  _install_ubuntu_docker() { return 3; }
  _install_ubuntu_nvidia() { printf 'NVIDIA_STEP_RAN\n'; }
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$output" != *"NVIDIA_STEP_RAN"* ]]
  [[ "$stderr" == *"docker nvidia"* ]]
  [[ "$output" == *"MISC_STEP_RAN"* ]]
}

@test "install_ubuntu_packages runs docker before nvidia" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_ubuntu_steps
  _install_ubuntu_docker() { printf 'docker\n' >> "${BATS_TEST_TMPDIR}/order"; }
  _install_ubuntu_nvidia() { printf 'nvidia\n' >> "${BATS_TEST_TMPDIR}/order"; }
  run install_ubuntu_packages
  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/order")" = "docker
nvidia" ]
}

@test "_install_ubuntu_base_packages returns 2 when a package install fails on a supported release" {
  unset MACOS RESOLUTE
  export LINUX=1 UBUNTU=1 NOBLE=1
  export MOCK_XARGS_EXIT=1
  check_and_install_nala() { :; }
  # The package lists are read relative to cwd; from anywhere else xargs -r
  # gets no input, nala never runs, and the 0 below would prove nothing.
  cd "${REPO_ROOT}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 2 ]
  # The failing install really ran: the 2 above is a reported failure, not a skip.
  grep -q "^xargs -r sudo DEBIAN_FRONTEND=noninteractive nala install" "${MOCK_CALLS_FILE}"
}

# An unreachable source host is only a W: line with exit 0 unless --error-on=any is
# passed, so the base warning, keyed on apt's exit status, never fired for it.
@test "test_bug_apt_unreachable_host: _install_ubuntu_base_packages warns when a source host is unreachable" {
  unset MACOS RESOLUTE
  export LINUX=1 UBUNTU=1 NOBLE=1
  export MOCK_APT_UPDATE_UNREACHABLE=1
  check_and_install_nala() { :; }
  cd "${REPO_ROOT}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  [[ "$output" == *"base: apt update reported errors"* ]]
}

@test "test_bug_apt_unreachable_host: _install_ubuntu_base_packages stays quiet when apt update is clean" {
  unset MACOS RESOLUTE
  export LINUX=1 UBUNTU=1 NOBLE=1
  check_and_install_nala() { :; }
  cd "${REPO_ROOT}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "^apt update --error-on=any$" "${MOCK_CALLS_FILE}"
  [[ "$output" != *"base: apt update reported errors"* ]]
}

@test "_install_ubuntu_base_packages returns 1 on an unsupported release" {
  unset MACOS NOBLE RESOLUTE
  export LINUX=1 UBUNTU=1
  run _install_ubuntu_base_packages
  [ "$status" -eq 1 ]
}

@test "_install_ubuntu_workstation installs snap packages only when HAS_SNAP" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  unset HAS_SNAP
  run _install_ubuntu_workstation
  [ "$status" -eq 0 ]
  [ "$(grep -c "snap" "${MOCK_CALLS_FILE}")" -eq 0 ]
  export HAS_SNAP=1
  run _install_ubuntu_workstation
  grep -q "snap install" "${MOCK_CALLS_FILE}"
}

@test "install_ubuntu_packages aborts with 1 when the base packages fail" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_ubuntu_steps
  _install_ubuntu_base_packages() { return 1; }
  run install_ubuntu_packages
  [ "$status" -eq 1 ]
  # Counted rather than `! grep`: a leading `!` does not fail a bats test.
  [[ "$output" != *"MISC_STEP_RAN"* ]]
}

# ── no real root-owned paths ──────────────────────────────────────────────────
# teardown() runs assert_no_real_root_paths after every test in this file; these
# tests name the representative end-to-end paths explicitly and prove the
# assertion can fail. Fixtures redirect via load_mocks (tests/helpers/common.bash).

@test "root-path guard: run_setup_or_developer on Ubuntu records no real /etc, /usr or /opt path" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 SETUP=1 HAS_DOCKER=1
  run run_setup_or_developer
  [ -s "${MOCK_CALLS_FILE}" ]
  assert_no_real_root_paths
}

@test "root-path guard: install_ubuntu_packages with docker records no real /etc, /usr or /opt path" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DOCKER=1
  run install_ubuntu_packages
  grep -q "apt update" "${MOCK_CALLS_FILE}"
  # The docker step wrote its daemon.json fixture, so the seam is live; without
  # this a host with a real /etc/docker/daemon.json could mask a dropped export.
  [ -f "${_DOCKER_DAEMON_JSON}" ]
  assert_no_real_root_paths
}

# Seed one line into the calls ledger, run the guard, and leave the ledger clean
# so teardown's own pass does not re-fail on the seeded line.
_guard_verdict() {
  printf '%s\n' "$1" > "${MOCK_CALLS_FILE}"
  run assert_no_real_root_paths
  local _status="${status}"
  : > "${MOCK_CALLS_FILE}"
  status="${_status}"
}

@test "root-path guard: every prefix is caught and named" {
  local _line
  for _line in \
    'sudo rm -f /etc/x' \
    'sudo rm -f /usr/local/bin/x' \
    'sudo rm -f /usr/share/keyrings/x' \
    'sudo rm -f /opt/x'; do
    _guard_verdict "${_line}"
    [ "${status}" -eq 1 ] || { printf 'not caught: %s\n' "${_line}" >&2; return 1; }
    [[ ${output} == *"${_line}"* ]] || { printf 'not named: %s\n' "${_line}" >&2; return 1; }
  done
}

@test "root-path guard: every delimiter form is caught" {
  local _line
  for _line in \
    'tee --x=/etc/y' \
    'cat [/etc/y' \
    'tee >/etc/y' \
    'ls /etc' \
    '/etc/y' \
    'cat -a/etc/y' \
    'cat b:/etc/y' \
    'ls /usr/local' \
    'ls /opt'; do
    _guard_verdict "${_line}"
    [ "${status}" -eq 1 ] || { printf 'not caught: %s\n' "${_line}" >&2; return 1; }
  done
}

@test "root-path guard: a path merely containing a prefix, or a longer name, passes" {
  local _line
  for _line in \
    "rm -f ${BATS_TEST_TMPDIR}/etc/x" \
    'rm -f /etcetera/x' \
    'rm -f /optical/x' \
    'rm -f /usr/localfoo/x'; do
    _guard_verdict "${_line}"
    [ "${status}" -eq 0 ] || { printf 'wrongly caught: %s\n' "${_line}" >&2; return 1; }
  done
}

@test "root-path guard: near-miss allow-list lines still fail" {
  local _line
  for _line in \
    'awk -F= /^NAME/{print $2} /etc/shadow' \
    'awk -F= /^NAME/{print $2} /etc/os-release /etc/shadow' \
    'awk -F= /^NAME/{print $2} /etc/os-release extra' \
    "sudo -H ${HOME}/software_downloads/awscli/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin /etc/x" \
    "sudo -H ${HOME}/software_downloads/awscli/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin --update /etc/x" \
    'sudo -H /usr/local/bin/other --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin' \
    'sudo tee /etc/sysctl.d/90-dotfiles-inotify.conf'; do
    _guard_verdict "${_line}"
    [ "${status}" -eq 1 ] || { printf 'allow-list too wide: %s\n' "${_line}" >&2; return 1; }
  done
}

@test "root-path guard: the allow-listed read-only probe and both aws installer forms pass" {
  local _line _aws="sudo -H ${HOME}/software_downloads/awscli/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin"
  for _line in \
    'awk -F= /^NAME/{print $2} /etc/os-release' \
    "${_aws}" \
    "${_aws} --update"; do
    _guard_verdict "${_line}"
    [ "${status}" -eq 0 ] || { printf 'wrongly caught: %s\n' "${_line}" >&2; return 1; }
  done
}

# The guard reads every ledger a test could have written to, not only the one
# MOCK_CALLS_FILE names now. Both seeded ledgers live under the test tmpdir, so
# the suite's real shared ledger is never touched.
@test "root-path guard: a root path in the suite ledger fails the guard" {
  local _suite="${BATS_TEST_TMPDIR}/suite-ledger"
  printf 'sudo rm -f /etc/x\n' > "${_suite}"
  _SUITE_MOCK_CALLS_FILE="${_suite}" run assert_no_real_root_paths
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${_suite}"* && "${output}" == *"sudo rm -f /etc/x"* ]]
}

@test "root-path guard: a root path in the per-test ledger fails it after MOCK_CALLS_FILE is repointed" {
  printf 'sudo rm -f /etc/x\n' > "${BATS_TEST_TMPDIR}/mock_calls"
  MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/elsewhere" run assert_no_real_root_paths
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"sudo rm -f /etc/x"* ]]
  : > "${BATS_TEST_TMPDIR}/mock_calls"
}

@test "root-path guard: the inotify constant line is no longer allow-listed" {
  _guard_verdict 'sudo tee /etc/sysctl.d/90-dotfiles-inotify.conf'
  [ "${status}" -eq 1 ]
}

@test "root-path guard: a scan failure fails the guard instead of passing" {
  # An unreadable ledger makes grep exit 2, which must not read as clean.
  local _saved="${MOCK_CALLS_FILE}" _unreadable="${BATS_TEST_TMPDIR}/calls-unreadable"
  printf 'sudo rm -f /etc/x\n' > "${_unreadable}"
  chmod 000 "${_unreadable}"
  [ ! -r "${_unreadable}" ] || skip "running with privileges that ignore file modes"
  export MOCK_CALLS_FILE="${_unreadable}"
  run assert_no_real_root_paths
  export MOCK_CALLS_FILE="${_saved}"
  chmod 600 "${_unreadable}"
  [ "$status" -eq 1 ]
  [[ $output == *"failed"* ]]
}

# ── install_ubuntu_packages ───────────────────────────────────────────────────

@test "install_ubuntu_packages calls apt update on Ubuntu Noble" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  # Create mock xargs files to prevent xargs errors
  touch ubuntu_common_packages.txt ubuntu_2404_packages.txt
  run install_ubuntu_packages
  grep -q "apt update" "${MOCK_CALLS_FILE}"
}

@test "install_ubuntu_packages calls nala on Noble" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  # Create mock xargs files to prevent xargs errors
  touch ubuntu_common_packages.txt ubuntu_2404_packages.txt
  run install_ubuntu_packages
  grep -q "nala" "${MOCK_CALLS_FILE}"
}

@test "install_ubuntu_packages installs snap packages when HAS_SNAP" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export HAS_SNAP=1
  # Create mock xargs files to prevent xargs errors
  touch ubuntu_common_packages.txt ubuntu_2404_packages.txt ubuntu_workstation_packages.txt ubuntu_workstation_snap_packages.txt
  run install_ubuntu_packages
  grep -q "snap" "${MOCK_CALLS_FILE}"
}

# ── install_aws_tools ─────────────────────────────────────────────────────────

@test "install_aws_tools calls wget for AWSCLIV2.pkg on macOS with HAS_AWS" {
  export MACOS=1
  export HAS_AWS=1
  unset LINUX
  # _AWS_BIN: install_aws_tools now guards on tool presence rather than a
  # leftover file, via `command -v "${_AWS_BIN:-aws}"`. Point it at a path
  # guaranteed absent so the guard cannot resolve to a REAL aws-cli on a
  # machine that already has one on PATH (developer.bats documents this
  # seam and hazard in full).
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  # _aws_verify_pkg now gates the installer -- give it a passing read so
  # this test reaches the wget call it asserts on with status 0.
  export MOCK_PKGUTIL_EXIT=0
  export MOCK_PKGUTIL_STDOUT="   Status: signed by a developer certificate issued by Apple for distribution
   Notarization: trusted by the Apple notary service
    1. Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})"
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "AWSCLIV2.pkg" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools calls wget for awscliv2.zip on Linux with HAS_AWS" {
  unset MACOS
  export LINUX=1
  export HAS_AWS=1
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  # Stub the already-tested verifier -- this test is about wget/install
  # orchestration, not gpg. _aws_verify_zip has its own real-gpg coverage in
  # tests/setup_env/developer.bats.
  _aws_verify_zip() { return 0; }
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "awscliv2.zip" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools uses uname -m arch in URL on Linux (aarch64)" {
  unset MACOS
  export LINUX=1
  export HAS_AWS=1
  export MOCK_UNAME_M="aarch64"
  export _AWS_BIN="${BATS_TEST_TMPDIR}/nonexistent-aws"
  mkdir -p "${HOME}/software_downloads/awscli"
  _aws_verify_zip() { return 0; }
  run install_aws_tools
  [ "$status" -eq 0 ]
  grep -q "awscli-exe-linux-aarch64" "${MOCK_CALLS_FILE}"
}

@test "install_aws_tools is a no-op when HAS_AWS is unset" {
  export MACOS=1
  unset HAS_AWS LINUX
  run install_aws_tools
  [ "$status" -eq 0 ]
  ! grep -q "awscli" "${MOCK_CALLS_FILE}"
}

# ── install_ruby ──────────────────────────────────────────────────────────────

@test "install_ruby calls ruby-install on macOS when ruby absent" {
  export MACOS=1
  unset LINUX UBUNTU
  install_ruby
  grep -q "ruby-install" "${MOCK_CALLS_FILE}"
}

@test "install_ruby calls rbenv on Linux when ruby absent" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  install_ruby
  grep -q "rbenv" "${MOCK_CALLS_FILE}"
}

@test "install_ruby skips when ruby dir already exists" {
  export MACOS=1
  unset LINUX UBUNTU
  mkdir -p "${HOME}/.rubies/ruby-${RUBY_VER}/bin"
  install_ruby
  ! grep -q "ruby-install" "${MOCK_CALLS_FILE}"
}

# ── install_github_cli_linux ──────────────────────────────────────────────────

@test "install_github_cli_linux: apt install gh sees DEBIAN_FRONTEND=noninteractive" {
  unset MACOS DEBIAN_FRONTEND
  export LINUX=1
  export UBUNTU=1
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" install_github_cli_linux
  grep -qE '^frontend: apt install gh DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "install_github_cli_linux calls apt install gh on Ubuntu" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  install_github_cli_linux
  grep -q "apt install gh" "${MOCK_CALLS_FILE}"
}

@test "install_github_cli_linux: failed fetch keeps existing keyring, returns 1, still installs gh" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  mkdir -p "$(dirname "${_GH_CLI_KEYRING}")"
  printf 'old-key' > "${_GH_CLI_KEYRING}"
  export MOCK_CURL_EXIT=22
  run install_github_cli_linux
  [ "${status}" -eq 1 ]
  [ "$(cat "${_GH_CLI_KEYRING}")" = "old-key" ]
  [[ "${output}" == *"github cli: keyring: install failed"* ]]
  grep -q "apt install.* gh" "${MOCK_CALLS_FILE}"
}

@test "install_github_cli_linux: failed fetch with no keyring writes no source list" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_CURL_EXIT=22
  run install_github_cli_linux
  [ "${status}" -eq 1 ]
  [ ! -e "${_GH_CLI_SOURCES_LIST}" ]
  [[ "${output}" == *"source write skipped (no keyring)"* ]]
}

@test "install_github_cli_linux: success writes keyring and source list, returns 0" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  run install_github_cli_linux
  [ "${status}" -eq 0 ]
  [ "$(cat "${_GH_CLI_KEYRING}")" = "mock-keyring ${GH_CLI_GPG_FPR}" ]
  grep -qF "signed-by=${_GH_CLI_KEYRING}] https://cli.github.com/packages stable main" "${_GH_CLI_SOURCES_LIST}"
}

@test "install_github_cli_linux: apt install failure returns 1 with a warning" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_APT_FAIL_SUBCMD=install
  run install_github_cli_linux
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"github cli: gh: install failed"* ]]
}

@test "install_github_cli_linux: non-Ubuntu does nothing and returns 0" {
  unset MACOS UBUNTU
  export LINUX=1
  run install_github_cli_linux
  [ "${status}" -eq 0 ]
  run grep -qE "curl|apt|sudo" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
}

@test "install_github_cli_linux: source list write failure returns 1, keyring kept, still installs gh" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  # tests/mocks/tee swallows real tee failures (|| true), so drive it by exit knob.
  export MOCK_TEE_EXIT=1
  run install_github_cli_linux
  [ "${status}" -eq 1 ]
  [ "$(cat "${_GH_CLI_KEYRING}")" = "mock-keyring ${GH_CLI_GPG_FPR}" ]
  [[ "${output}" == *"github cli: source list: source list write failed"* ]]
  grep -q "apt install.* gh" "${MOCK_CALLS_FILE}"
}

# ── setup_ansible ─────────────────────────────────────────────────────────────

@test "setup_ansible calls pyenv install when Python version absent" {
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  setup_ansible
  grep -q "pyenv" "${MOCK_CALLS_FILE}"
}

@test "setup_ansible syncs the venv from the committed lock" {
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  setup_ansible
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  grep -q "pyenv rehash" "${MOCK_CALLS_FILE}"
}

@test "setup_ansible skips the sync when HAS_DEVTOOLS is unset" {
  export MACOS=1
  unset LINUX HAS_DEVTOOLS
  setup_ansible
  if grep -q "uv sync" "${MOCK_CALLS_FILE}"; then
    printf "synced despite HAS_DEVTOOLS being unset\n" >&2
    return 1
  fi
}

# mlx's platform gate moved out of the shell and into the manifest, so these two
# assert the lock rather than the invocation: setup_ansible now issues the SAME
# command on both platforms and uv applies the marker. Testing the shell for a
# platform branch that no longer exists there would pass while pinning nothing.

@test "the lock gates mlx to darwin" {
  local _lock="${BATS_TEST_DIRNAME}/../../uv.lock"
  [ -f "${_lock}" ]
  grep -q 'name = "mlx", marker = "sys_platform == .darwin."' "${_lock}"
}

@test "setup_ansible issues no platform-conditional package on Linux" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export HAS_DEVTOOLS=1
  mkdir -p "${HOME}/.pyenv/versions/${PYTHON_VER}/bin"
  printf '#!/bin/sh\nexit 0\n' > "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
  chmod +x "${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
  setup_ansible
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  if grep -q "mlx" "${MOCK_CALLS_FILE}"; then
    printf "shell still names mlx; the marker should be doing this\n" >&2
    return 1
  fi
}

@test "clone_personal_repos calls git clone for each absent repo" {
  export MACOS=1
  clone_personal_repos
  grep -q "git clone" "${MOCK_CALLS_FILE}"
}

@test "clone_personal_repos skips git clone when repo already exists" {
  export MACOS=1
  # Pre-create the dotfiles repo dir so its clone is skipped
  mkdir -p "${PERSONAL_GITREPOS}/dotfiles"
  clone_personal_repos
  # dotfiles dir already exists — its clone must not appear in the call log
  # Compare the clone destination (last field) exactly: a regex on "dotfiles" also
  # matches every other repo's line when TMPDIR's path contains that word.
  run awk -v dest="${PERSONAL_GITREPOS}/dotfiles" '$1 == "git" && $2 == "clone" && $NF == dest { found = 1 } END { exit !found }' "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
  # Positive control: another repo's clone is logged, so the log and matcher work.
  run awk -v dest="${PERSONAL_GITREPOS}/terraform_ansible" '$1 == "git" && $2 == "clone" && $NF == dest { found = 1 } END { exit !found }' "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

# ── run_update — platform branching ───────────────────────────────────────────

@test "run_update calls brew update on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export UPDATE_BREW=1
  run run_update
  [ "$status" -eq 0 ]
  grep -q "brew update" "${MOCK_CALLS_FILE}"
}

@test "run_update reports brew as WARN with the trust failure in its detail" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export UPDATE_BREW=1
  export MOCK_BREW_TRUST_EXIT=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew")" = "WARN" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" == *"not fully updated — see detail" ]]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_brew")" == *"brew trust failed"* ]]
}

@test "run_update calls gem update with no flags" {
  export MACOS=1
  unset LINUX
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  run run_update
  [ "$status" -eq 0 ]
  grep -q "gem update" "${MOCK_CALLS_FILE}"
}

@test "run_update gem section prepends ruby-install bin so it takes precedence over PATH gem" {
  export MACOS=1
  unset LINUX
  export UPDATE_GEMS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_MAS UPDATE_CLAUDE
  local _rubies_bin="${HOME}/.rubies/ruby-${RUBY_VER}/bin"
  mkdir -p "${_rubies_bin}"
  cat > "${_rubies_bin}/gem" << 'EOF'
#!/usr/bin/env bash
printf "rubies-gem %s\n" "$*" >> "${MOCK_CALLS_FILE}"
EOF
  chmod +x "${_rubies_bin}/gem"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "rubies-gem update" "${MOCK_CALLS_FILE}"
}

@test "run_update gem section on Linux prepends rbenv shims so it takes precedence over PATH gem" {
  export LINUX=1
  unset MACOS UBUNTU
  export UBUNTU=1
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export UPDATE_GEMS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_MAS UPDATE_CLAUDE
  local _shims="${HOME}/.rbenv/shims"
  mkdir -p "${_shims}"
  cat > "${_shims}/gem" << 'EOF'
#!/usr/bin/env bash
printf "shims-gem %s\n" "$*" >> "${MOCK_CALLS_FILE}"
EOF
  chmod +x "${_shims}/gem"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "shims-gem update" "${MOCK_CALLS_FILE}"
}

@test "run_update calls apt on Ubuntu" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export UPDATE_PKGS=1
  run run_update
  [ "$status" -eq 0 ]
  grep -q "apt" "${MOCK_CALLS_FILE}"
}

@test "run_update calls mas upgrade on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_MAS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_CLAUDE
  run run_update
  [ "$status" -eq 0 ]
  grep -q "mas upgrade" "${MOCK_CALLS_FILE}"
}

@test "run_update mas section summary shows updated app name and version" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_MAS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_CLAUDE
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export MOCK_MAS_UPGRADE_OUTPUT="==> Updated Windows App (11.3.5)"
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 app(s) (Windows App (11.3.5))"* ]]
}

@test "run_update mas section summary shows count for multiple updated apps" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_MAS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_CLAUDE
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  MOCK_MAS_UPGRADE_OUTPUT="$(printf '==> Updated App One (1.0)\n==> Updated App Two (2.0)')"
  export MOCK_MAS_UPGRADE_OUTPUT
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 app(s)"* ]]
}

@test "run_update mas section summary shows no changes when mas upgrade reports no updates" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_MAS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_CLAUDE
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export MOCK_MAS_UPGRADE_OUTPUT=""
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"no changes"* ]]
}

@test "run_update stops without running any section when the run dir cannot be created" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export _OVERRIDE_RUN_TMPDIR_ROOT="${BATS_TEST_TMPDIR}/nonexistent-root"
  # setup() already recorded its own probes (e.g. detect_env's `hostname -s`)
  # into MOCK_CALLS_FILE before this test body runs, so an empty-file
  # assertion would false-red on that baseline. Compare the count instead —
  # no section may add to it.
  local _calls_before
  _calls_before="$(wc -l < "${MOCK_CALLS_FILE}")"
  run run_update
  unset _OVERRIDE_RUN_TMPDIR_ROOT
  [ "$status" -eq 1 ]
  # No section ran: the mock-calls ledger gained nothing beyond setup()'s baseline.
  [ "$(wc -l < "${MOCK_CALLS_FILE}")" -eq "${_calls_before}" ]
  # No summary was printed and no log line was appended.
  [[ "$output" != *"sections:"* ]]
  [ ! -f "${UPDATE_LOG_PATH}" ]
}

@test "run_update returns 0 when the run dir is created successfully" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  # _update_summary now returns non-zero when any section FAILed, so this
  # control's meaning shifted from "the guard did not misfire" to "no section
  # failed under mocks" -- pin that deliberately rather than inherit whatever
  # the mock environment happens to produce. setup()'s awscli mkdir is what
  # makes that pin hold; see the comment there for why.
  local _calls_before
  _calls_before="$(wc -l < "${MOCK_CALLS_FILE}")"
  run run_update
  [ "$status" -eq 0 ]
  # The negative test above proves no section ran by asserting this count did
  # NOT move. That oracle is only meaningful if it CAN move, which is what this
  # asserts -- otherwise the pair demonstrates nothing about the measurement,
  # only about the comparison.
  [ "$(wc -l < "${MOCK_CALLS_FILE}")" -gt "${_calls_before}" ]
}

# ── run_brew_install ──────────────────────────────────────────────────────────

@test "run_brew_install creates Brewfile symlink at BREWFILE_LOC" {
  export MACOS=1
  unset LINUX UBUNTU HAS_GUI HAS_DEVTOOLS HAS_AWS HAS_K8S HAS_DOCKER HAS_RUST HAS_SNAP HAS_PRINTING
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  run run_brew_install
  [[ -L "${BREWFILE_LOC}/Brewfile" ]]
}

@test "run_brew_install returns 1 when install_homebrew fails" {
  export MACOS=1
  unset LINUX UBUNTU HAS_GUI HAS_DEVTOOLS HAS_AWS HAS_K8S HAS_DOCKER HAS_RUST HAS_SNAP HAS_PRINTING
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  export MOCK_WHICH_MISSING=brew
  export MOCK_CURL_EXIT=1
  export MOCK_UNAME_S="Darwin"
  run run_brew_install
  [ "$status" -eq 1 ]
}

@test "run_brew_install calls brew but skips install_macos_casks on Linux" {
  export LINUX=1
  unset MACOS
  export UBUNTU=1
  export NOBLE=1
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  run run_brew_install
  ! grep -q "brew bundle" "${MOCK_CALLS_FILE}"
}

@test "run_brew_install returns non-zero when brew_update fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  brew_update() { return 1; }
  run run_brew_install
  [ "$status" -ne 0 ]
}

@test "run_brew_install continues when only a cask upgrade failed (brew_update rc 2)" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  brew_update() { return 2; }
  install_macos_casks() { return 0; }
  run run_brew_install
  [ "$status" -eq 0 ]
  grep -q "brew cleanup" "${MOCK_CALLS_FILE}"
}

@test "run_brew_install does not call brew cleanup when brew_update fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  brew_update() { return 1; }
  run run_brew_install
  ! grep -q "brew cleanup" "${MOCK_CALLS_FILE}"
}

@test "run_brew_install returns non-zero when install_macos_casks fails" {
  export MACOS=1
  unset LINUX UBUNTU
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  install_macos_casks() { return 1; }
  run run_brew_install
  [ "$status" -ne 0 ]
}

# ── run_mas_install ───────────────────────────────────────────────────────────

@test "run_mas_install calls mas upgrade on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  run run_mas_install
  grep -q "mas upgrade" "${MOCK_CALLS_FILE}"
}

@test "run_mas_install is a no-op on Linux" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  run run_mas_install
  [ "$status" -eq 0 ]
  ! grep -q "mas" "${MOCK_CALLS_FILE}"
}

@test "run_mas_install fails when mas is not installed" {
  export MACOS=1
  unset LINUX UBUNTU
  export MOCK_WHICH_MISSING=mas
  run run_mas_install
  [ "$status" -eq 1 ]
  [[ "$output" == *"mas not found"* ]]
}

# ── _update_version_pin ───────────────────────────────────────────────────────

setup_constants_copy() {
  # Creates a writable temp copy of lib/constants.sh for update tests
  _CONSTANTS_COPY="${BATS_TEST_TMPDIR}/constants.sh"
  cp "${REPO_ROOT}/lib/constants.sh" "${_CONSTANTS_COPY}"
  export _TEST_CONSTANTS_PATH="${_CONSTANTS_COPY}"
}

@test "_update_version_pin updates GO_VER in constants.sh" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _update_version_pin "go" "GO_VER" "1.26" "1.27"
  grep -q 'GO_VER="1.27"' "${_TEST_CONSTANTS_PATH}"
}

@test "_update_version_pin does not modify other vars" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _update_version_pin "go" "GO_VER" "1.26" "1.27"
  grep -q 'PYTHON_VER=' "${_TEST_CONSTANTS_PATH}"
  grep -q "PYTHON_VER=\"${PYTHON_VER}\"" "${_TEST_CONSTANTS_PATH}"
}

@test "_update_version_pin removes .bak file after update" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _update_version_pin "go" "GO_VER" "1.26" "1.27"
  [[ ! -f "${_TEST_CONSTANTS_PATH}.bak" ]]
}

# ── _update_url_pins ──────────────────────────────────────────────────────────

@test "_update_url_pins updates GO_DOWNLOAD_FILENAME for go" {
  setup_constants_copy
  sed -i.bak 's|^GO_DOWNLOAD_FILENAME=.*|GO_DOWNLOAD_FILENAME="go1.26.1.linux-amd64.tar.gz"|' "${_TEST_CONSTANTS_PATH}"
  rm -f "${_TEST_CONSTANTS_PATH}.bak"
  _update_url_pins "go" "1.26" "1.27" "${_TEST_CONSTANTS_PATH}"
  grep -q 'go1.27' "${_TEST_CONSTANTS_PATH}"
}

@test "_update_url_pins updates GO_DOWNLOAD_URL for go" {
  setup_constants_copy
  sed -i.bak 's|^GO_DOWNLOAD_FILENAME=.*|GO_DOWNLOAD_FILENAME="go1.26.1.linux-amd64.tar.gz"|' "${_TEST_CONSTANTS_PATH}"
  rm -f "${_TEST_CONSTANTS_PATH}.bak"
  _update_url_pins "go" "1.26" "1.27" "${_TEST_CONSTANTS_PATH}"
  refute_grep 'go1.26.1' "${_TEST_CONSTANTS_PATH}"
  grep -q 'go1.27' "${_TEST_CONSTANTS_PATH}"
}

@test "_update_url_pins leaves constants unchanged for vagrant" {
  setup_constants_copy
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  _update_url_pins "vagrant" "2.4.9" "2.5.0" "${_TEST_CONSTANTS_PATH}"
  diff "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

@test "_update_url_pins leaves constants unchanged for shellcheck" {
  setup_constants_copy
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  _update_url_pins "shellcheck" "${SHELLCHECK_VER}" "0.12.0" "${_TEST_CONSTANTS_PATH}"
  diff "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

# ── _prompt_version_update ────────────────────────────────────────────────────

# All three seed GO_VER in the fixture explicitly instead of inheriting whatever
# the repo currently pins. setup_constants_copy copies the REAL lib/constants.sh,
# so before this they asserted against the shipped value -- and when the pin moved
# 1.26 -> 1.27 on 2026-09-12 the two "skips" tests went red while the "y reply"
# test went green FOR THE WRONG REASON: the fixture already contained 1.27 before
# _prompt_version_update ran, so its post-condition held whether or not the
# function did anything at all. The two reds announced themselves; the vacuous
# green did not, which is the more expensive half. Seeding makes all three
# discriminate no matter what the repo pins.
# Stub refresher: acts like refresh-sha256-pins.sh by writing known pins into the
# --constants file it is handed, so a test can see all three fields move.
_stub_refresher_ok() {
  _REFRESHER="${BATS_TEST_TMPDIR}/refresher-ok"
  cat > "${_REFRESHER}" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == "--constants" ]] || exit 2
f="$2"; tool="$3"
T="$(printf '%s' "${tool}" | tr '[:lower:]' '[:upper:]')"
sed -i.bak -e "s|^${T}_SHA256_AMD64=.*|${T}_SHA256_AMD64=\"$(printf 'c%.0s' {1..64})\"|" \
  -e "s|^${T}_SHA256_ARM64=.*|${T}_SHA256_ARM64=\"$(printf 'd%.0s' {1..64})\"|" \
  -e "s|^${T}_SHA256_FOR_VER=.*|${T}_SHA256_FOR_VER=\"$(sed -n "s/^${T}_VER=\"\(.*\)\"/\1/p" "${f}")\"|" "${f}"
rm -f "${f}.bak"
STUB
  chmod +x "${_REFRESHER}"
  export _OVERRIDE_REFRESH_PINS="${_REFRESHER}"
}

_stub_refresher_fail() {
  _REFRESHER="${BATS_TEST_TMPDIR}/refresher-fail"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${_REFRESHER}"
  chmod +x "${_REFRESHER}"
  export _OVERRIDE_REFRESH_PINS="${_REFRESHER}"
}

@test "_prompt_version_update on y moves yq, kind and gitleaks versions, both pins and _FOR_VER together" {
  local _t _T
  for _t in yq kind gitleaks; do
    _T="$(printf '%s' "${_t}" | tr '[:lower:]' '[:upper:]')"
    setup_constants_copy
    export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
    _stub_refresher_ok
    local _before; _before="$(grep -E "^${_T}_(VER|SHA256_AMD64|SHA256_ARM64|SHA256_FOR_VER)=" "${_TEST_CONSTANTS_PATH}")"
    run _prompt_version_update "${_t}" "${_T}_VER" "9.9.9" "9.10.0" <<< "y"
    [ "$status" -eq 0 ]
    grep -Fqx "${_T}_VER=\"9.10.0\"" "${_TEST_CONSTANTS_PATH}"
    grep -Fqx "${_T}_SHA256_FOR_VER=\"9.10.0\"" "${_TEST_CONSTANTS_PATH}"
    grep -Fqx "${_T}_SHA256_AMD64=\"$(printf 'c%.0s' {1..64})\"" "${_TEST_CONSTANTS_PATH}"
    grep -Fqx "${_T}_SHA256_ARM64=\"$(printf 'd%.0s' {1..64})\"" "${_TEST_CONSTANTS_PATH}"
    [ "$(grep -E "^${_T}_(VER|SHA256_AMD64|SHA256_ARM64|SHA256_FOR_VER)=" "${_TEST_CONSTANTS_PATH}")" != "${_before}" ]
    [[ "$output" == *"Updated ${_T}_VER → 9.10.0"* ]]
    if [[ "${_t}" == gitleaks ]]; then
      # gitleaks installs per version, so the message is a rollout order (merge,
      # re-pin the hook stubs, pull and re-run setup), not a -t developer step.
      [[ "$output" == *"gitleaks: commit lib/constants.sh and merge the PR, re-pin _PG_GITLEAKS_VERSION in all nine hook stubs in the same rollout, then on each machine run git -C <dotfiles checkout> pull --ff-only followed by ./setup_env.sh -t setup_user (or a full ./setup_env.sh -t update); 9.10.0 installs beside the old version"* ]]
      [[ "$output" != *"setup_env.sh -t developer"* ]]
    else
      [[ "$output" == *"${_t}: commit lib/constants.sh and merge the PR, then run ./setup_env.sh -t developer on each Linux box to install 9.10.0"* ]]
    fi
    # no temp file left beside the constants file
    [ -z "$(find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name '.constants.*')" ]
  done
}

@test "_prompt_version_update leaves constants byte-identical and refuses when the refresher fails" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_fail
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  run _prompt_version_update "kind" "KIND_VER" "0.33.0" "0.34.0" <<< "y"
  [ "$status" -eq 1 ]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  [[ "$output" == *"kind: refusing pin update: could not refresh sha256 pins"* ]]
  [[ "$output" != *"Updated"* ]]
  [ -z "$(find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name '.constants.*')" ]
}

@test "_prompt_version_update refuses a latest that is not X.Y.Z before writing anything" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  local _bad
  for _bad in "1.2" "1.2.3-rc1" "1.2.3|x" ""; do
    run _prompt_version_update "yq" "YQ_VER" "4.54.1" "${_bad}" <<< "y"
    [ "$status" -eq 1 ]
    cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
    [[ "$output" == *"refusing pin update"* ]]
    [[ "$output" != *"Updated"* ]]
  done
}

@test "_prompt_version_update success keeps the constants file mode" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  chmod 640 "${_TEST_CONSTANTS_PATH}"
  run _prompt_version_update "yq" "YQ_VER" "4.54.1" "9.9.9" <<< "y"
  [ "$status" -eq 0 ]
  local _mode
  _mode=$(stat -c %a "${_TEST_CONSTANTS_PATH}" 2>/dev/null || stat -f %Lp "${_TEST_CONSTANTS_PATH}")
  [ "${_mode}" = "640" ]
}

@test "_prompt_version_update refuses precisely when the version line cannot be written" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  sed -i.bak '/^YQ_VER=/d' "${_TEST_CONSTANTS_PATH}"; rm -f "${_TEST_CONSTANTS_PATH}.bak"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  run _prompt_version_update "yq" "YQ_VER" "4.54.1" "9.9.9" <<< "y"
  [ "$status" -eq 1 ]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  [[ "$output" == *"yq: refusing pin update: could not write YQ_VER in "* ]]
  [[ "$output" != *"could not refresh sha256 pins"* ]]
  [[ "$output" != *"Updated"* ]]
  [ -z "$(find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name '.constants.*')" ]
}

@test "_prompt_version_update refuses precisely when the constants directory is not writable" {
  if [ "$(id -u)" -eq 0 ]; then skip "running as root: a read-only directory does not stop mktemp"; fi
  setup_constants_copy
  _stub_refresher_ok
  local _ro="${BATS_TEST_TMPDIR}/ro"
  mkdir "${_ro}"
  cp "${_TEST_CONSTANTS_PATH}" "${_ro}/constants.sh"
  chmod 555 "${_ro}"
  export _OVERRIDE_CONSTANTS_PATH="${_ro}/constants.sh"
  run _prompt_version_update "yq" "YQ_VER" "4.54.1" "9.9.9" <<< "y"
  chmod 755 "${_ro}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"yq: refusing pin update: cannot create a temp file beside ${_ro}/constants.sh"* ]]
  [[ "$output" != *"Updated"* ]]
}

@test "_prompt_version_update refuses a symlinked constants file" {
  setup_constants_copy
  _stub_refresher_ok
  ln -s "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/link.sh"
  export _OVERRIDE_CONSTANTS_PATH="${BATS_TEST_TMPDIR}/link.sh"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  run _prompt_version_update "kind" "KIND_VER" "0.33.0" "0.34.0" <<< "y"
  [ "$status" -eq 1 ]
  [[ "$output" == *"kind: refusing pin update: ${BATS_TEST_TMPDIR}/link.sh is a symlink"* ]]
  [[ "$output" != *"Updated"* ]]
  [ -L "${BATS_TEST_TMPDIR}/link.sh" ]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

@test "_prompt_version_update refuses a symlinked constants file for packer" {
  setup_constants_copy
  ln -s "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/link.sh"
  export _OVERRIDE_CONSTANTS_PATH="${BATS_TEST_TMPDIR}/link.sh"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  run _prompt_version_update "packer" "PACKER_VER" "1.16.1" "1.17.0" <<< "y"
  [ "$status" -eq 1 ]
  [[ "$output" == *"packer: refusing pin update: ${BATS_TEST_TMPDIR}/link.sh is a symlink"* ]]
  [[ "$output" != *"Updated"* ]]
  [[ "$output" != *"commit lib/constants.sh"* ]]
  [ -L "${BATS_TEST_TMPDIR}/link.sh" ]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

@test "_prompt_version_update refuses precisely when the final rename fails, and leaves no temp file" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  local _shim="${BATS_TEST_TMPDIR}/mvshim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${_shim}/mv"
  chmod +x "${_shim}/mv"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  PATH="${_shim}:${PATH}" run _prompt_version_update "yq" "YQ_VER" "4.54.1" "9.9.9" <<< "y"
  [ "$status" -eq 1 ]
  [[ "$output" == *"yq: refusing pin update: could not replace ${_TEST_CONSTANTS_PATH}"* ]]
  [[ "$output" != *"could not refresh sha256 pins"* ]]
  [[ "$output" != *"Updated"* ]]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  [ -z "$(find "${BATS_TEST_TMPDIR}" -maxdepth 1 -name '.constants.*')" ]
}

@test "_prompt_version_update on y for a tool with no special arm edits only that version line" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_fail
  local _pin
  _pin="$(sed -n 's/^RUBY_VER="\(.*\)"$/\1/p' "${_TEST_CONSTANTS_PATH}")"
  [ -n "${_pin}" ]
  run _prompt_version_update "ruby" "RUBY_VER" "${_pin}" "99.0.0" <<< "y"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Updated RUBY_VER → 99.0.0"* ]]
  grep -Fqx 'RUBY_VER="99.0.0"' "${_TEST_CONSTANTS_PATH}"
  # the refresher belongs to kind/yq/gitleaks only: this arm must never call it
  [[ "$output" != *"refresh sha256 pins"* ]]
  [ "$(diff "${REPO_ROOT}/lib/constants.sh" "${_TEST_CONSTANTS_PATH}" | grep -c '^>')" -eq 1 ]
}

@test "_prompt_version_update on y for packer and vagrant writes, reads back and names both next steps" {
  local _tool _var _old
  for _tool in packer vagrant; do
    setup_constants_copy
    export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
    _stub_refresher_fail
    _var="${_tool^^}_VER"
    _old="$(sed -n "s/^${_var}=\"\(.*\)\"/\1/p" "${_TEST_CONSTANTS_PATH}")"
    run _prompt_version_update "${_tool}" "${_var}" "${_old}" "9.8.7" <<< "y"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Updated ${_var} → 9.8.7"* ]]
    [[ "$output" == *"${_tool}: commit lib/constants.sh and merge the PR, then run ./setup_env.sh -t developer on each Linux box to install 9.8.7"* ]]
    [[ "$output" == *"  if it reports 9.8.7 not found in apt.releases.hashicorp.com, HashiCorp has not published it to apt yet: wait and re-run"* ]]
    [[ "$output" != *"refresh sha256 pins"* ]]
    grep -Fqx "${_var}=\"9.8.7\"" "${_TEST_CONSTANTS_PATH}"
    [ "$(diff "${REPO_ROOT}/lib/constants.sh" "${_TEST_CONSTANTS_PATH}" | grep -c '^>')" -eq 1 ]
  done
}

@test "_prompt_version_update packer with no PACKER_VER line fails the read-back and prints no next step" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  sed -i.bak '/^PACKER_VER=/d' "${_TEST_CONSTANTS_PATH}"
  rm -f "${_TEST_CONSTANTS_PATH}.bak"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/before.sh"
  run _prompt_version_update "packer" "PACKER_VER" "1.16.1" "1.17.0" <<< "y"
  [ "$status" -eq 1 ]
  [[ "$output" == *"packer: "*"PACKER_VER"* ]]
  [[ "$output" != *"Updated"* ]]
  [[ "$output" != *"commit lib/constants.sh"* ]]
  [[ "$output" != *"HashiCorp has not published"* ]]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/before.sh"
}

@test "_prompt_version_update packer refuses a latest that is not X.Y.Z, no write, no next step" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/before.sh"
  run _prompt_version_update "packer" "PACKER_VER" "1.16.1" "1.17" <<< "y"
  [ "$status" -eq 1 ]
  [[ "$output" == *"packer: refusing pin update: latest version \"1.17\" is not X.Y.Z"* ]]
  [[ "$output" != *"Updated"* ]]
  [[ "$output" != *"commit lib/constants.sh"* ]]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/before.sh"
}

@test "_refresh_pins_bin default resolves to an executable file regardless of cwd" {
  unset _OVERRIDE_REFRESH_PINS
  local _bin
  _bin=$(cd / && _refresh_pins_bin)
  [ -f "${_bin}" ]
  [ -x "${_bin}" ]
  [[ "${_bin}" == */scripts/refresh-sha256-pins.sh ]]
}

@test "_release_pin_constants_path default is the repo's lib/constants.sh regardless of cwd" {
  unset _OVERRIDE_CONSTANTS_PATH
  local _path
  _path=$(cd / && _release_pin_constants_path)
  [ "${_path}" = "${DOTFILES_REPO_ROOT}/lib/constants.sh" ]
  [ -f "${_path}" ]
}

@test "_release_pin_constants_path honours _OVERRIDE_CONSTANTS_PATH" {
  _OVERRIDE_CONSTANTS_PATH="${BATS_TEST_TMPDIR}/c.sh"
  [ "$(_release_pin_constants_path)" = "${BATS_TEST_TMPDIR}/c.sh" ]
}

@test "_refresh_pins_bin honours the override only while BATS_TEST_TMPDIR is set" {
  _stub_refresher_ok
  [ "$(_refresh_pins_bin)" = "${_REFRESHER}" ]
  local _saved="${BATS_TEST_TMPDIR}" _got
  BATS_TEST_TMPDIR=""
  _got=$(_refresh_pins_bin)
  BATS_TEST_TMPDIR="${_saved}"
  [ "${_got}" != "${_REFRESHER}" ]
  [[ "${_got}" == "${DOTFILES_REPO_ROOT}/scripts/refresh-sha256-pins.sh" ]]
}

@test "_prompt_version_update skips update on n reply" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  _prompt_version_update "yq" "YQ_VER" "1.26" "1.27" <<< "n"
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

@test "_prompt_version_update skips update on empty reply" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  _prompt_version_update "yq" "YQ_VER" "1.26" "1.27" <<< ""
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

@test "_prompt_version_update prints the shellcheck hand-bump line, never prompts, changes nothing" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  _stub_refresher_ok
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  # A "y" on stdin would be accepted if a prompt were issued.
  run _prompt_version_update "shellcheck" "SHELLCHECK_VER" "0.11.0" "0.12.0" <<< "y"
  [ "$status" -eq 0 ]
  [[ "$output" == *"shellcheck: bump by hand: SHELLCHECK_VER, scripts/refresh-sha256-pins.sh shellcheck, and the three SC_VER/SC_SHA256 sites in .github/workflows/ci.yml (darwin hash: gh api repos/koalaman/shellcheck/releases/tags/v<ver> --jq '.assets[]|select(.name|test(\"darwin.aarch64.tar.xz\"))|.digest|ltrimstr(\"sha256:\")'; the two linux SC_SHA256 values are SHELLCHECK_SHA256_AMD64 after the refresh)"* ]]
  [[ "$output" != *"[y/N]"* ]]
  [[ "$output" != *"Updated"* ]]
  cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
}

@test "_prompt_version_update on y for terraform says that provisioned machines keep their version" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  run _prompt_version_update "terraform" "TERRAFORM_VER" "${TERRAFORM_VER}" "99.0.0" <<< "y"
  [ "$status" -eq 0 ]
  grep -Fqx 'TERRAFORM_VER="99.0.0"' "${_TEST_CONSTANTS_PATH}"
  [[ "$output" == *"tfenv install 99.0.0 && tfenv use 99.0.0"* ]]
  run _prompt_version_update "json2yaml" "JSON2YAML_VER" "${JSON2YAML_VER}" "99.0.0" <<< "y"
  [ "$status" -eq 0 ]
  [[ "$output" != *"tfenv"* ]]
  [[ "$output" == *"git grep -lF ${JSON2YAML_VER} tests"* ]]
}

# Their pins live in more places than one version line, so writing only that line would
# leave a wrong checksum or a second copy behind.
@test "_prompt_version_update names the hand steps for uv, elan, tflint, tfsec and others, never prompts, changes nothing" {
  setup_constants_copy
  export _OVERRIDE_CONSTANTS_PATH="${_TEST_CONSTANTS_PATH}"
  cp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  local _tool _var _needle
  while IFS='|' read -r _tool _var _needle; do
    run _prompt_version_update "${_tool}" "${_var}" "${!_var}" "99.0.0" <<< "y"
    [ "$status" -eq 0 ]
    [[ "$output" == *"${_tool}: bump by hand: ${_var}"*"${_needle}"*"git grep -lF ${!_var} tests"* ]] || { echo "${_tool}: ${output}"; return 1; }
    [[ "$output" != *"[y/N]"* ]]
    cmp "${_TEST_CONSTANTS_PATH}" "${BATS_TEST_TMPDIR}/constants_before.sh"
  done << 'ROWS'
uv|UV_VER|uv-lock-refresh.yml
elan|ELAN_VER|refresh-sha256-pins.sh elan
tflint|TFLINT_VER|TFLINT_SHA256_
tfsec|TFSEC_VER|tfsec_checksums.txt
session-manager-plugin|SESSION_MANAGER_PLUGIN_VER|.deb.sig
firecrawl-cli|FIRECRAWL_CLI_VER|powershell/setup_windows.ps1
jscpd|JSCPD_VER|ai-config
ROWS
}

# ── _fetch_github_latest ─────────────────────────────────────────────────────

@test "_fetch_github_latest extracts version and strips v prefix" {
  export MOCK_CURL_STDOUT='  "tag_name": "v1.23.4",'
  run _fetch_github_latest "some/repo"
  [ "$status" -eq 0 ]
  [ "$output" = "1.23.4" ]
}

@test "_fetch_github_latest returns version unchanged when no v prefix" {
  export MOCK_CURL_STDOUT='  "tag_name": "1.23.4",'
  run _fetch_github_latest "some/repo"
  [ "$status" -eq 0 ]
  [ "$output" = "1.23.4" ]
}

@test "_fetch_github_latest returns empty when curl fails" {
  export MOCK_CURL_EXIT=1
  run _fetch_github_latest "some/repo"
  [ -z "$output" ]
}

@test "_fetch_github_latest keeps the token off argv" {
  export GITHUB_TOKEN="gt-argv-1"
  export MOCK_CURL_STDOUT='  "tag_name": "v2.0.0",'
  export MOCK_CURL_STDIN_FILE="${BATS_TEST_TMPDIR}/stdin"
  run _fetch_github_latest "some/repo"
  [ "$status" -eq 0 ]
  [ "$output" = "2.0.0" ]
  grep -q 'releases/latest' "${MOCK_CALLS_FILE}"
  grep -q -- '-H @-' "${MOCK_CALLS_FILE}"
  ! grep -q 'gt-argv-1' "${MOCK_CALLS_FILE}"
}

@test "_fetch_github_latest sends the header on stdin" {
  export GITHUB_TOKEN="gt-argv-1"
  export MOCK_CURL_STDOUT='  "tag_name": "v2.0.0",'
  export MOCK_CURL_STDIN_FILE="${BATS_TEST_TMPDIR}/stdin"
  _fetch_github_latest "some/repo" >/dev/null
  [ "$(cat "${MOCK_CURL_STDIN_FILE}")" = "Authorization: Bearer gt-argv-1" ]
}

@test "_fetch_github_latest omits the stdin header argv without GITHUB_TOKEN" {
  unset GITHUB_TOKEN
  export MOCK_CURL_STDOUT='  "tag_name": "v1.0.0",'
  _fetch_github_latest "some/repo" >/dev/null
  grep -q 'releases/latest' "${MOCK_CALLS_FILE}"
  ! grep -q -- '-H @-' "${MOCK_CALLS_FILE}"
}

@test "_fetch_github_latest passes max-time 10" {
  unset GITHUB_TOKEN
  export MOCK_CURL_STDOUT='  "tag_name": "v1.0.0",'
  _fetch_github_latest "some/repo" >/dev/null
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}"
}

@test "_fetch_github_latest refuses a token with a line break" {
  export GITHUB_TOKEN=$'a\nb'
  export MOCK_CURL_STDOUT='  "tag_name": "v1.0.0",'
  run --separate-stderr _fetch_github_latest "some/repo"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"line break"* ]]
  [ -z "$output" ]
  ! grep -q 'curl' "${MOCK_CALLS_FILE}"
}

@test "_fetch_github_latest real curl delivers the header on stdin" {
  source "${REPO_ROOT}/tests/helpers/http_listener.bash"
  export GITHUB_TOKEN="gt-real-9"
  local _clean_path
  _clean_path="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')"
  start_http_listener "${BATS_TEST_TMPDIR}"
  export _GITHUB_API="${HTTP_LISTENER_URL}"
  # A dead-port proxy: without --noproxy the token would go to it, not the listener.
  export http_proxy="http://127.0.0.1:9" HTTP_PROXY="http://127.0.0.1:9"
  # An inherited no_proxy naming 127.0.0.1 would bypass the dead proxy by itself.
  unset no_proxy NO_PROXY all_proxy ALL_PROXY
  local _out
  _out="$(PATH="${_clean_path}" _fetch_github_latest "some/repo")"
  [ "${_out}" = "9.9.9" ]
  grep -q 'Authorization: Bearer gt-real-9' "${HTTP_LISTENER_HEADERS}"
}

@test "_fetch_github_latest ignores an off-host _GITHUB_API" {
  unset GITHUB_TOKEN
  export _GITHUB_API="https://evil.example"
  export MOCK_CURL_STDOUT='  "tag_name": "v2.0.0",'
  _fetch_github_latest "some/repo" >/dev/null 2>&1
  grep -q 'api.github.com/repos/' "${MOCK_CALLS_FILE}"
  ! grep -q 'evil.example' "${MOCK_CALLS_FILE}"
}

# ── run_check_versions — tool inclusion ───────────────────────────────────────

@test "run_check_versions checks gitleaks by its pin, not by an installed binary" {
  # setup_user and update install GITLEAKS_VER and CI verifies it, so the
  # check compares the pin to upstream, as for kind and yq.
  # The stubs write to fixed paths, not a test local: run_check_versions'
  # helpers declare their own locals (_pinned among them), and bash's dynamic
  # scoping would hand the stub theirs.
  : >"${BATS_TEST_TMPDIR}/rec-pinned"; : >"${BATS_TEST_TMPDIR}/rec-installed"
  _check_one_pinned_release() { printf '%s %s %s\n' "$1" "$2" "$3" >> "${BATS_TEST_TMPDIR}/rec-pinned"; }
  _check_one_version() { printf '%s\n' "$1" >> "${BATS_TEST_TMPDIR}/rec-installed"; }
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run_check_versions
  grep -Fqx "gitleaks ${GITLEAKS_VER} gitleaks/gitleaks" "${BATS_TEST_TMPDIR}/rec-pinned"
  ! command grep -q "gitleaks" "${BATS_TEST_TMPDIR}/rec-installed"
}

@test "run_check_versions checks homebrew-install SHA" {
  local _checked="${BATS_TEST_TMPDIR}/checked"
  _check_cv_homebrew_install() { printf "homebrew-install\n" >> "${_checked}"; }
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run_check_versions
  grep -q "homebrew-install" "${_checked}"
}

@test "_check_cv_homebrew_install emits OK when SHA matches" {
  local _ok=0 _outdated=0 _warned=0
  HOMEBREW_INSTALL_SHA="abc123abc123abc123abc123abc123abc123abc1"
  curl() { printf '{"sha":"abc123abc123abc123abc123abc123abc123abc1","commit":{}}'; }
  export -f curl
  # To a file, not $(...): the counter must survive in this shell.
  _check_cv_homebrew_install > "${BATS_TEST_TMPDIR}/out"
  [[ "${_ok}" -eq 1 ]]
  grep -qF '[OK]' "${BATS_TEST_TMPDIR}/out"
  # A count, not `! grep`: bats ignores a negated command unless it is last.
  [ "$(grep -c 'compare/' "${BATS_TEST_TMPDIR}/out")" -eq 0 ]
}

@test "_check_cv_homebrew_install emits OUTDATED when SHA differs" {
  local _ok=0 _outdated=0 _warned=0
  # shellcheck disable=SC2034 # read by _check_cv_homebrew_install after source; shellcheck cannot see the consumer
  HOMEBREW_INSTALL_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  curl() { printf '{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","commit":{}}'; }
  export -f curl
  local _out
  _out=$(_check_cv_homebrew_install 2>&1)
  [[ "${_out}" == *"[OUTDATED]"* ]]
  [[ "${_out}" == *"diff: https://github.com/Homebrew/install/compare/"* ]]
}

@test "_check_cv_homebrew_install queries install.sh history with max-time 10" {
  local _ok=0 _outdated=0 _warned=0
  _check_cv_homebrew_install >/dev/null
  # Whole tokens: a substring match would accept --max-time 100 or per_page=10.
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}" \
    | grep -qE 'https://api\.github\.com/repos/Homebrew/install/commits\?path=install\.sh&per_page=1( |$)'
}

@test "_check_cv_homebrew_install is report-only under --update and prints a compare URL" {
  local _ok=0 _outdated=0 _warned=0
  # shellcheck disable=SC2034 # read by _check_cv_homebrew_install after source; shellcheck cannot see the consumer
  HOMEBREW_INSTALL_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  export UPDATE_VERSIONS=1
  # Records to a file: a variable would be lost in the $(...) subshell below.
  _prompt_version_update() { printf 'called\n' >> "${BATS_TEST_TMPDIR}/prompt_rec"; }
  curl() { printf '[{"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","commit":{}}]'; }
  export -f curl
  local _out
  _out=$(_check_cv_homebrew_install 2>&1)
  [[ "${_out}" == *"[OUTDATED]"* ]]
  [[ "${_out}" == *"https://github.com/Homebrew/install/compare/aaaaaaaaaaaa...bbbbbbbbbbbb"* ]]
  [ ! -s "${BATS_TEST_TMPDIR}/prompt_rec" ]
}

# ── run_update summary integration ────────────────────────────────────────────

@test "run_update calls _update_summary at end" {
  export MACOS=1
  unset LINUX UBUNTU REDHAT FEDORA CENTOS
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"Update Summary"* ]]
}

@test "run_update records brew section status" {
  export MACOS=1
  unset LINUX UBUNTU REDHAT FEDORA CENTOS
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew"* ]]
}

@test "run_update skips sections when specific flag is set" {
  export MACOS=1
  unset LINUX UBUNTU REDHAT FEDORA CENTOS
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"[SKIP]"* ]]
}

@test "run_update appends to log file" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run run_update
  [ "$status" -eq 0 ]
  [ -f "${BATS_TEST_TMPDIR}/update.log" ]
  grep -q "Update Summary" "${BATS_TEST_TMPDIR}/update.log"
}

@test "run_update skips softwareupdate on Linux" {
  export LINUX=1
  export UBUNTU=1
  unset MACOS
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_BREW=1
  run run_update
  [ "$status" -eq 0 ]
  # softwareupdate must not have been called
  if [[ -f "${MOCK_CALLS_FILE}" ]]; then
    ! grep -q "^softwareupdate" "${MOCK_CALLS_FILE}"
  fi
}

@test "run_update records brew as WARN (not OK) when brew_update returns 2" {
  brew_update() { echo "Error: firefox: It seems there is already an App"; return 2; }
  export MACOS=1
  unset LINUX UBUNTU REDHAT FEDORA CENTOS
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew")" = "WARN" ]
  # The WARN keeps the normal brew result (what upgraded) and appends that the
  # run was partial, so a WARN never hides formulae that did upgrade.
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" == *"no changes"* ]]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" == *"not fully updated — see detail" ]]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_brew")" == *"Error: firefox"* ]]
}

@test "run_update records brew as FAIL when brew_update returns 1" {
  brew_update() { echo "Failed to upgrade formulae"; return 1; }
  export MACOS=1
  unset LINUX UBUNTU REDHAT FEDORA CENTOS
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 1 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew")" = "FAIL" ]
}

@test "run_update skips brew when neither macOS nor Linux" {
  unset MACOS LINUX UBUNTU
  export UPDATE_BREW=1
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_brew"
  grep -q "not macOS or Linux" "${_DOTFILES_RUN_TMPDIR}/result_brew"
}

# ── return-code propagation: run_setup_user ───────────────────────────────────

# ── run_update — Linux system packages block ──────────────────────────────

@test "run_update calls dpkg-query on Ubuntu with no flags" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run run_update
  [ "$status" -eq 0 ]
  grep -q "dpkg-query" "${MOCK_CALLS_FILE}"
}

@test "run_update Linux packages block skips apt with not applicable on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export UPDATE_PKGS=1
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "not applicable" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "run_update Linux packages block skips apt and snap when UPDATE_PKGS not set and not run_all" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  unset UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "flag not set" "${_DOTFILES_RUN_TMPDIR}/result_apt"
  grep -q "flag not set" "${_DOTFILES_RUN_TMPDIR}/result_snap"
}

@test "run_update Linux packages block runs when UPDATE_PKGS is set on Ubuntu" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export UPDATE_PKGS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "dpkg-query" "${MOCK_CALLS_FILE}"
}

@test "update_apt_packages: apt row fails independently of snap" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export UPDATE_PKGS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export MOCK_APT_EXIT=1
  # Capture rather than discard: this fixture stages a genuine section FAIL, so
  # run_update must return non-zero. `|| true` would swallow that non-zero and
  # throw away the only coverage anywhere in the tree for the _update_summary
  # -> run_update rc propagation -- verified by mutation: `return 0` after
  # _update_summary left both suites fully green.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  grep -q "FAIL" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_snap"
}

@test "update_snap_packages: snap row fails independently of apt" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export UPDATE_PKGS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  export MOCK_SNAP_EXIT=1
  # Capture rather than discard: this fixture stages a genuine section FAIL, so
  # run_update must return non-zero. `|| true` would swallow that non-zero and
  # throw away the only coverage anywhere in the tree for the _update_summary
  # -> run_update rc propagation -- verified by mutation: `return 0` after
  # _update_summary left both suites fully green.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "FAIL" "${_DOTFILES_RUN_TMPDIR}/status_snap"
}

@test "update_snap_packages: skipped when snap is unavailable" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export UPDATE_PKGS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"

  # Override the seam, never PATH. An earlier version stripped every PATH
  # entry holding a snap executable; on Ubuntu that is /usr/bin, which also
  # holds bash, grep, sed, awk and mktemp — so the test destroyed its own
  # environment. Green on macOS, red in CI.
  _snap_available() { return 1; }

  run_update

  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_snap"
  grep -q "snap not installed on this host" "${_DOTFILES_RUN_TMPDIR}/result_snap"
  refute_grep "snap refresh" "${MOCK_CALLS_FILE}"
  [ ! -d "${HOME}/.local/share/state-ledger/.git" ]
}

@test "update path: err_snap captures only snap output" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export UPDATE_PKGS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run_update
  grep -q "Updated apt packages" "${_DOTFILES_RUN_TMPDIR}/err_apt"
  grep -q "Updated snap packages" "${_DOTFILES_RUN_TMPDIR}/err_snap"
  refute_grep "Updated apt packages" "${_DOTFILES_RUN_TMPDIR}/err_snap"
  refute_grep "Updated snap packages" "${_DOTFILES_RUN_TMPDIR}/err_apt"
}

@test "run_update does not call update_system_packages from mas block on Linux" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export NOBLE=1
  export UPDATE_MAS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_CLAUDE UPDATE_PKGS
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  run run_update
  [ "$status" -eq 0 ]
  # dpkg-query is called by update_system_packages on Ubuntu — must NOT appear
  ! grep -q "dpkg-query" "${MOCK_CALLS_FILE}"
}

# ── return-code propagation: run_setup_user ───────────────────────────────────

@test "run_setup_user returns non-zero when install_rosetta fails" {
  export MACOS=1
  unset LINUX UBUNTU
  install_rosetta() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

@test "run_setup_user does not call install_git when install_rosetta fails" {
  export MACOS=1
  unset LINUX UBUNTU
  install_rosetta() { return 1; }
  install_git() { printf "install_git\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  run run_setup_user
  ! grep -q "install_git" "${MOCK_CALLS_FILE}"
}

@test "run_setup_user returns non-zero when clone_or_update_dotfiles fails" {
  export MACOS=1
  unset LINUX UBUNTU
  clone_or_update_dotfiles() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

@test "run_setup_user returns non-zero when setup_dotfile_symlinks fails" {
  export MACOS=1
  unset LINUX UBUNTU
  setup_dotfile_symlinks() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

@test "run_setup_user returns non-zero when setup_zsh_as_default_shell fails" {
  export MACOS=1
  unset LINUX UBUNTU
  setup_zsh_as_default_shell() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

# ── return-code propagation: run_setup_or_developer ───────────────────────────

@test "run_setup_or_developer returns non-zero when install_ubuntu_packages fails" {
  export UBUNTU=1
  export NOBLE=1
  unset MACOS LINUX
  install_ubuntu_packages() { return 1; }
  run run_setup_or_developer
  [ "$status" -ne 0 ]
}

@test "run_setup_or_developer does not call install_aws_tools when install_ubuntu_packages fails" {
  export UBUNTU=1
  export NOBLE=1
  unset MACOS LINUX
  install_ubuntu_packages() { return 1; }
  install_aws_tools() { printf "install_aws_tools\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  run run_setup_or_developer
  ! grep -q "install_aws_tools" "${MOCK_CALLS_FILE}"
}

@test "run_setup_or_developer continues and warns when install_aws_tools fails" {
  # install_aws_tools gained real error propagation once it started verifying
  # signatures, which ARMS this call site's `|| return 1`/`|| log_warn` guard
  # for the first time -- previously the function always returned 0 and the
  # guard was dormant. Armed as `|| return 1`, a transient aws-cli failure
  # would abort setup_or_developer before setup_vim_plugins runs, costing
  # pyenv/ansible/ruby/rust over one optional CLI -- so the call site must
  # degrade like install_renovate_held_agent/install_ledger_drift_agent do in
  # run_setup_user, not abort. This is the continuation test; the wording
  # test below asserts a warning was actually printed.
  export MACOS=1
  unset LINUX UBUNTU
  install_macos_packages() { return 0; }
  install_aws_tools() { return 1; }
  setup_vim_plugins() { printf "setup_vim_plugins\n" >> "${MOCK_CALLS_FILE}"; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  grep -q "setup_vim_plugins" "${MOCK_CALLS_FILE}"
}

@test "run_setup_or_developer warns when install_aws_tools fails" {
  export MACOS=1
  unset LINUX UBUNTU
  install_macos_packages() { return 0; }
  install_aws_tools() { return 1; }
  run run_setup_or_developer
  [[ "$output" == *"aws-cli not installed"* ]]
}

@test "run_setup_or_developer warns and continues when setup_vim_plugins fails" {
  # A failed plug.vim download is optional, like aws-cli: warn, keep going,
  # and still write the setup ledger entry.
  export MACOS=1
  unset LINUX UBUNTU
  install_macos_packages() { return 0; }
  install_aws_tools() { return 0; }
  setup_vim_plugins() { return 22; }
  _ledger_write_run_entry() { printf 'ledger %s %s\n' "$1" "$2" >> "${MOCK_CALLS_FILE}"; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"vim plugins incomplete"* ]]
  grep -q "^ledger setup 0$" "${MOCK_CALLS_FILE}"
}

@test "run_setup_or_developer prints no vim warning when setup_vim_plugins succeeds" {
  export MACOS=1
  unset LINUX UBUNTU
  install_macos_packages() { return 0; }
  install_aws_tools() { return 0; }
  setup_vim_plugins() { return 0; }
  run run_setup_or_developer
  [ "$status" -eq 0 ]
  [[ "$output" != *"vim plugins incomplete"* ]]
}

# ── return-code propagation: run_developer_or_ansible ────────────────────────

# An npm at the _NPM_BIN seam that fails only the jscpd install and records every
# other call as "npm <args>" in MOCK_CALLS_FILE, like tests/mocks/npm.
_make_jscpd_failing_npm() {
  local _bin="${BATS_TEST_TMPDIR}/jscpdfail/npm"
  mkdir -p "${_bin%/*}"
  cat > "${_bin}" <<'NPM'
#!/bin/sh
case "$*" in *jscpd@*) exit 1 ;; esac
printf 'npm %s\n' "$*" >> "${MOCK_CALLS_FILE}"
exit 0
NPM
  chmod +x "${_bin}"
  export _NPM_BIN="${_bin}"
}

@test "run_developer_or_ansible returns non-zero when jscpd npm install fails" {
  export MACOS=1
  unset LINUX UBUNTU
  _make_jscpd_failing_npm
  run run_developer_or_ansible
  [ "$status" -ne 0 ]
}

@test "run_developer_or_ansible does not install firecrawl-cli when jscpd npm install fails" {
  export MACOS=1
  unset LINUX UBUNTU
  _make_jscpd_failing_npm
  run run_developer_or_ansible
  ! grep -q "firecrawl-cli" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible on Linux neither fetches nor builds ruby-install" {
  # Linux Ruby comes from rbenv (install_ruby); ruby-install is a macOS tool, so
  # the developer run must not download or build it as root.
  export LINUX=1
  unset MACOS UBUNTU
  install_ruby()             { return 0; }
  install_github_cli_linux() { return 0; }
  setup_ansible()            { return 0; }
  clone_personal_repos()     { return 0; }
  _ledger_write_run_entry()  { :; }
  run run_developer_or_ansible
  [ "$status" -eq 0 ]
  refute_grep "postmodern/ruby-install" "${MOCK_CALLS_FILE}"
  refute_grep "make .*install" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible succeeds on Linux calling setup_ansible and clone_personal_repos" {
  export LINUX=1
  unset MACOS UBUNTU
  install_ruby()             { return 0; }
  install_github_cli_linux() { printf "github_cli_linux\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  setup_ansible()            { printf "setup_ansible\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  clone_personal_repos()     { printf "clone_repos\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  _ledger_write_run_entry()  { printf 'ledger %s %s\n' "$1" "$2" >> "${MOCK_CALLS_FILE}"; }
  run run_developer_or_ansible
  [ "$status" -eq 0 ]
  [[ "$output" != *"github cli: install incomplete"* ]]
  [ "$(grep -c '^github_cli_linux$' "${MOCK_CALLS_FILE}")" -eq 1 ]
  grep -q "setup_ansible" "${MOCK_CALLS_FILE}"
  grep -q "clone_repos" "${MOCK_CALLS_FILE}"
  grep -q "^ledger developer 0$" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible returns 1 with no ledger entry when clone_personal_repos fails" {
  export LINUX=1
  unset MACOS UBUNTU
  install_ruby()             { return 0; }
  install_github_cli_linux() { return 0; }
  setup_ansible()            { return 0; }
  clone_personal_repos()     { printf "clone_repos\n" >> "${MOCK_CALLS_FILE}"; return 1; }
  _ledger_write_run_entry()  { printf 'ledger %s %s\n' "$1" "$2" >> "${MOCK_CALLS_FILE}"; }
  run run_developer_or_ansible
  [ "$status" -eq 1 ]
  grep -q "^clone_repos$" "${MOCK_CALLS_FILE}"
  refute_grep "^ledger " "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible skips the gh step when LINUX is unset" {
  unset LINUX UBUNTU
  export MACOS=1
  install_ruby()             { return 0; }
  install_github_cli_linux() { printf "github_cli_linux\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  setup_ansible()            { printf "setup_ansible\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  clone_personal_repos()     { printf "clone_repos\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  _ledger_write_run_entry()  { printf 'ledger %s %s\n' "$1" "$2" >> "${MOCK_CALLS_FILE}"; }
  run run_developer_or_ansible
  local _rc="${status}"
  [ "${_rc}" -eq 0 ]
  [[ "${output}" != *"github cli: install incomplete"* ]]
  run grep -q "github_cli_linux" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
  grep -q "^ledger developer 0$" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible continues, warns and ledgers 0 when install_github_cli_linux fails" {
  export LINUX=1
  unset MACOS UBUNTU
  install_ruby()             { return 0; }
  install_github_cli_linux() { return 1; }
  setup_ansible()            { printf "setup_ansible\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  clone_personal_repos()     { printf "clone_repos\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  _ledger_write_run_entry()  { printf 'ledger %s %s\n' "$1" "$2" >> "${MOCK_CALLS_FILE}"; }
  run run_developer_or_ansible
  [ "$status" -eq 0 ]
  grep -q "setup_ansible" "${MOCK_CALLS_FILE}"
  grep -q "clone_repos" "${MOCK_CALLS_FILE}"
  [[ "$output" == *"github cli: install incomplete"* ]]
  grep -q "^ledger developer 0$" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible runs the gh step before install_ruby, and a ruby failure still returns 1 with no ledger entry" {
  export LINUX=1
  unset MACOS UBUNTU
  install_github_cli_linux() { printf "github_cli_linux\n" >> "${MOCK_CALLS_FILE}"; return 0; }
  install_ruby()             { printf "install_ruby\n" >> "${MOCK_CALLS_FILE}"; return 1; }
  _ledger_write_run_entry()  { printf 'ledger %s %s\n' "$1" "$2" >> "${MOCK_CALLS_FILE}"; }
  run run_developer_or_ansible
  [ "$status" -eq 1 ]
  local _gh_line _ruby_line
  _gh_line="$(grep -n "github_cli_linux" "${MOCK_CALLS_FILE}" | head -n 1 | cut -d: -f1)"
  _ruby_line="$(grep -n "install_ruby" "${MOCK_CALLS_FILE}" | head -n 1 | cut -d: -f1)"
  [ -n "${_gh_line}" ]
  [ -n "${_ruby_line}" ]
  [ "${_gh_line}" -lt "${_ruby_line}" ]
  run grep -q "^ledger" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
}

# Every whitespace-separated token after '-g' on an npm global install line must be
# pkg@<version>. Catches three regressions one regex cannot: an unpinned package, an
# empty constant expanding to 'pkg@' (npm resolves that to latest), and a package
# added later that no enumerated pattern knows about. A pinned token is name@ver or
# @scope/name@ver with a non-empty version; a scope's leading '@' is not a version.
assert_all_npm_globals_pinned() {
  local _line
  local -a _toks
  while IFS= read -r _line; do
    case "${_line}" in
      "npm install -g "*)
        read -ra _toks <<< "${_line#npm install -g }"
        local _tok
        for _tok in "${_toks[@]}"; do
          if ! [[ "${_tok}" =~ ^(@[^/@]+/)?[^@/]+@[^@]+$ ]]; then
            printf "unpinned npm global: %s (in: %s)\n" "${_tok}" "${_line}" >&2
            return 1
          fi
        done
        ;;
    esac
  done < "${1}"
  return 0
}

@test "assert_all_npm_globals_pinned judges scoped and unscoped tokens" {
  local _spec _expected _file _n=0
  # Each row: expected status, then the install line. A scope's leading '@' must not
  # count as a version separator, and 'pkg@' (empty version) must be refused.
  while IFS='|' read -r _expected _spec; do
    _n=$((_n + 1))
    _file="${BATS_TEST_TMPDIR}/calls-${_n}"
    printf '%s\n' "${_spec}" > "${_file}"
    run assert_all_npm_globals_pinned "${_file}"
    [ "${status}" -eq "${_expected}" ] || {
      printf 'case %s (%s): expected %s got %s\n' "${_n}" "${_spec}" "${_expected}" "${status}" >&2
      return 1
    }
  done <<'CASES'
1|npm install -g @upstash/context7-mcp
0|npm install -g @upstash/context7-mcp@4.9.9
1|npm install -g jscpd
1|npm install -g jscpd@
0|npm install -g jscpd@5.4.1
CASES
  # Every row ran: an emptied table would otherwise pass having tested nothing.
  [ "${_n}" -eq 5 ]
}

@test "run_developer_or_ansible pins every npm global package" {
  export MACOS=1
  unset LINUX UBUNTU
  run run_developer_or_ansible
  # Explicit status assertion rather than a bare call: a bare call trips errexit and
  # bats then emits no `not ok` line at all, so the failing assertion is invisible.
  [ "$status" -eq 0 ]
  grep -q "npm install -g jscpd@5.4.1" "${MOCK_CALLS_FILE}"
  grep -q "npm install -g firecrawl-cli@1.30.0" "${MOCK_CALLS_FILE}"
  grep -q "npm install -g exa-mcp-server@3.5.2" "${MOCK_CALLS_FILE}"
  grep -q "npm install -g firecrawl-mcp@3.43.1" "${MOCK_CALLS_FILE}"
  grep -q "npm install -g @upstash/context7-mcp@4.9.9" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible leaves no unpinned npm global install" {
  export MACOS=1
  unset LINUX UBUNTU
  run run_developer_or_ansible
  # Explicit status assertion rather than a bare call: a bare call trips errexit and
  # bats then emits no `not ok` line at all, so the failing assertion is invisible.
  [ "$status" -eq 0 ]
  # Positive control: without this, an empty MOCK_CALLS_FILE would let the
  # guard below pass vacuously (nothing to find is unpinned).
  grep -q "npm install -g jscpd@" "${MOCK_CALLS_FILE}"
  assert_all_npm_globals_pinned "${MOCK_CALLS_FILE}"
}

@test "_require_npm_pins rejects an empty JSON2YAML_VER" {
  JSON2YAML_VER=""
  run _require_npm_pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"JSON2YAML_VER"* ]]
}

@test "run_developer_or_ansible installs nothing when JSON2YAML_VER is empty" {
  export MACOS=1
  unset LINUX UBUNTU
  # shellcheck disable=SC2034 # read by run_developer_or_ansible after source; shellcheck cannot see the consumer
  JSON2YAML_VER=""
  run run_developer_or_ansible
  [ "$status" -ne 0 ]
  # Fail closed: an empty pin expands to "json2yaml@", which npm resolves to latest.
  ! grep -q "npm install" "${MOCK_CALLS_FILE}"
}

@test "run_developer_or_ansible installs json2yaml globally, not into the cwd" {
  export MACOS=1
  unset LINUX UBUNTU
  run run_developer_or_ansible
  [ "$status" -eq 0 ]
  # Without -g, npm installs into whatever directory setup happened to run from,
  # leaving the tool off PATH. Anchor on the flag, not just the package name.
  grep -q "npm install -g json2yaml@1.1.0" "${MOCK_CALLS_FILE}"
  # The bare form must not survive alongside the fixed one.
  ! grep -qE '^npm install json2yaml' "${MOCK_CALLS_FILE}"
}

# ── process_args --pkgs-only ──────────────────────────────────────────────

@test "process_args --pkgs-only sets UPDATE_PKGS" {
  unset UPDATE_PKGS
  process_args --pkgs-only
  [ -n "${UPDATE_PKGS:-}" ]
}

@test "process_args --pkgs-only twice does not crash" {
  unset UPDATE_PKGS
  process_args --pkgs-only
  local _rc=0
  process_args --pkgs-only || _rc=$?
  [ "${_rc}" -eq 0 ]
}

@test "_any_update_flag returns true when UPDATE_PKGS is set" {
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  export UPDATE_PKGS=1
  _any_update_flag
}

@test "_any_update_flag returns false when only UPDATE_PKGS is unset among all flags" {
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  local _rc=0
  _any_update_flag || _rc=$?
  [ "${_rc}" -ne 0 ]
}

# ── run_update — aws and rust sections ────────────────────────────────────────
# Regression: update_aws_cli/update_rust were called bare, appeared in no
# section order, and with no `set -e` in setup_env.sh their return values
# were discarded — a real failure on a real machine was reported nowhere.

@test "run_update records aws FAIL when update_aws_cli fails" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # The section SKIPs without HAS_AWS (setup() unsets it), so set it to reach the call.
  export HAS_AWS=1
  update_aws_cli() { return 1; }
  # Capture rather than discard: this fixture stages a genuine section FAIL, so
  # run_update must return non-zero. `|| true` would swallow that non-zero and
  # throw away the only coverage anywhere in the tree for the _update_summary
  # -> run_update rc propagation -- verified by mutation: `return 0` after
  # _update_summary left both suites fully green.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_aws" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_aws")" = "FAIL" ]
}

@test "run_update records aws OK when update_aws_cli succeeds" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # The section SKIPs without HAS_AWS (setup() unsets it), so set it to reach the call.
  export HAS_AWS=1
  update_aws_cli() { return 0; }
  run_update
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_aws" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_aws")" = "OK" ]
}

@test "run_update records rust FAIL when update_rust fails" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # The section SKIPs without HAS_RUST and a resolvable rustup (setup() unsets
  # HAS_RUST), so supply both to reach update_rust on any host.
  export HAS_RUST=1
  _resolve_rustup() { printf '/fake/rustup\n'; }
  update_rust() { return 1; }
  # Capture rather than discard: this fixture stages a genuine section FAIL, so
  # run_update must return non-zero. `|| true` would swallow that non-zero and
  # throw away the only coverage anywhere in the tree for the _update_summary
  # -> run_update rc propagation -- verified by mutation: `return 0` after
  # _update_summary left both suites fully green.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_rust" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_rust")" = "FAIL" ]
}

@test "run_update records rust OK when update_rust succeeds" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # The section SKIPs without HAS_RUST and a resolvable rustup (setup() unsets
  # HAS_RUST), so supply both to reach update_rust on any host.
  export HAS_RUST=1
  _resolve_rustup() { printf '/fake/rustup\n'; }
  update_rust() { return 0; }
  run_update
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_rust" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_rust")" = "OK" ]
}

# ── run_update — optional git-based tools (installed paths) ──────────────────

@test "run_update updates tfenv when ~/.tfenv exists" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # .git marker: the section SKIPs a directory that is not its own checkout.
  mkdir -p "${HOME}/.tfenv/.git"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "^git pull$" "${MOCK_CALLS_FILE}"
}

@test "run_update skips tfenv when ~/.tfenv does not exist" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_tfenv"
}

@test "run_update updates oh-my-zsh when ~/.oh-my-zsh exists" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # .git marker: the section SKIPs a directory that is not its own checkout.
  mkdir -p "${HOME}/.oh-my-zsh/.git"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "^git pull$" "${MOCK_CALLS_FILE}"
}

@test "run_update skips oh-my-zsh when ~/.oh-my-zsh does not exist" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_oh-my-zsh"
}

@test "run_update updates tpm when ~/.tmux/plugins/tpm exists" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # .git marker: the section SKIPs a directory that is not its own checkout.
  mkdir -p "${HOME}/.tmux/plugins/tpm/.git"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "^git pull$" "${MOCK_CALLS_FILE}"
}

@test "run_update skips tpm when ~/.tmux/plugins/tpm does not exist" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_tpm"
}

@test "run_update leaves cwd unmoved when invoked from outside the dotfiles repo" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/.tfenv"
  # A real .git marker is required: with the plugin directory present but no
  # .git, the section would SKIP as "not a git checkout" and this test would
  # once again prove nothing about the cd-back it exists to catch. Before
  # docs/superpowers/plans/2026-08-31-update-run-cd-guards.md task 4, this
  # fixture omitted .oh-my-zsh entirely, so the test's name was true only
  # because the one remaining relocating cd-back was never exercised.
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git"
  # A caller cwd distinct from ${PERSONAL_GITREPOS}/${DOTFILES} is the whole
  # point: invoking from that fixture path would make the cd-back a no-op
  # (start there, cd back there) and the test could not discriminate.
  local _caller_cwd="${BATS_TEST_TMPDIR}/caller-cwd"
  mkdir -p "${_caller_cwd}"
  cd "${_caller_cwd}" || return 1
  local _pwd_before
  _pwd_before="$(pwd)"
  # Bare call, not `run` -- `run`'s output capture is a command substitution,
  # which forks a subshell, so a `cd` inside run_update would never be
  # observable back here.
  local _rc=0
  run_update || _rc=$?
  # Non-zero would mean the cd-back's "|| return 1" guard actually fired --
  # see docs/superpowers/plans/2026-08-31-update-run-cd-guards.md task 4 for
  # the pre-change failure path this guards against.
  [ "${_rc}" -eq 0 ]
  # Proves the zsh-autosuggestions block actually ran `git pull` (OK, not
  # SKIP) rather than the pwd assertion below passing vacuously because the
  # block that used to relocate cwd was never exercised.
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "OK" ]
  [ "$(pwd)" = "${_pwd_before}" ]
}

@test "run_update updates cheat.sh binary and reports OK with non-empty content" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/bin"
  touch "${HOME}/bin/cht.sh"
  # MOCK_CURL_STDOUT must be set: the fetch gates chmod behind [[ -s ]], so
  # an unset stdout leaves the mock's default empty touch, which is refused
  # as a failed fetch rather than reported OK over a zeroed file.
  export MOCK_CURL_STDOUT=$'#!/bin/bash\ncheat.sh binary body'
  # Bare call so _DOTFILES_RUN_TMPDIR survives. Capture run_update's own
  # return rather than calling it bare: bats runs test bodies under errexit,
  # so a bare non-zero at the run_update line would abort the test right
  # here rather than reaching the assertions below -- capturing it means a
  # future regression that makes this section fail surfaces as an ordinary
  # assertion failure instead.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  grep -q "https://cht.sh/:cht.sh" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "OK" ]
  [ -s "${HOME}/bin/cht.sh" ]
}

@test "run_update skips cheat.sh when neither ~/bin/cht.sh nor ~/.zsh.d/_cht exist" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh"
}

@test "run_update fetches cheat.sh completion when only ~/.zsh.d/_cht exists" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/.zsh.d"
  touch "${HOME}/.zsh.d/_cht"
  export MOCK_CURL_STDOUT=$'#compdef cht.sh\ncheat.sh completion body'
  # Bare call -- this test reads _DOTFILES_RUN_TMPDIR-derived files, which
  # `run`'s subshell would discard. Capture run_update's return rather than
  # calling it bare: a bare non-zero at that line would abort the test right
  # here under bats' errexit; capturing it means a future regression that
  # makes this section fail surfaces as an ordinary assertion failure below.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  # This is the disjunction case: ~/bin/cht.sh is absent, yet the section is
  # entered (not SKIP) and the completion fetch runs. The negative assertion
  # proves the binary branch was never attempted, not merely that it failed.
  grep -q "https://cheat.sh/:zsh" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "OK" ]
  [ -s "${HOME}/.zsh.d/_cht" ]
  refute_grep "https://cht.sh/:cht.sh" "${MOCK_CALLS_FILE}"
}

@test "run_update cheat.sh WARNs and leaves a pre-seeded binary unchanged on HTTP error" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING\n" > "${HOME}/bin/cht.sh"
  # MOCK_CURL_HTTP_STATUS is a global knob -- setting it would fail every
  # curl call run_update makes (aws, rust, ai-config, ...), and bats runs
  # test bodies under errexit, so an unguarded failure anywhere else in that
  # chain would fail the test right there rather than reaching the assertions
  # below. A local curl() override scoped to exactly this URL, falling
  # through to the real mock for everything else, is the surgical way to
  # simulate one failing fetch without perturbing the rest of the run.
  curl() {
    [[ "${*: -1}" == *"cht.sh/:cht.sh" ]] && return 22
    command curl "$@"
  }
  export -f curl
  # Capture rather than discard: a fetch failure WARNs, so run_update must
  # return 0; a regression back to FAIL would return non-zero, and a bare
  # call would then abort under errexit instead of failing an assertion.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  # Proves the fetch failure path never touches the target -- the shell code
  # no longer uses `>` at all (only -o), so there is nothing left to truncate
  # before curl runs; this confirms the file the error handler left behind is
  # exactly the one that was there before the run.
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
}

@test "run_update cheat.sh detail names only the fetch that actually failed" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/bin" "${HOME}/.zsh.d"
  touch "${HOME}/bin/cht.sh" "${HOME}/.zsh.d/_cht"
  # This test needs the binary fetch to succeed with a chosen body while the
  # completion fetch fails, which MOCK_CURL_FAIL_URL alone cannot express (it
  # only fails, it cannot supply a per-URL body). A local function override,
  # positioned ahead of the mock in command lookup, discriminates by URL and
  # falls through to the real mock for every other call (a global failure
  # knob is unsafe: an unguarded failure elsewhere in run_update's chain
  # kills the test silently under bats' errexit).
  curl() {
    case "${*: -1}" in
      # $3 is the -o target -- the mktemp temp file, since _cheat_fetch calls
      # `curl -fsS -o <tmp> --max-time 10 <url>`. Content must actually be
      # written: _cheat_fetch requires the temp file non-empty and starting
      # with the expected head, so a bare `return 0` would leave it empty and
      # misreport the binary half as failed too.
      *"cht.sh/:cht.sh") printf '#!binary-body' > "$3"; return 0 ;;
      *"cheat.sh/:zsh") return 22 ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  # Capture rather than discard -- same reason as the sibling WARN test above.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh completion fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  # And the binary half genuinely succeeded rather than being skipped.
  [ -s "${HOME}/bin/cht.sh" ]
  refute_grep "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  # The progress banners are printed OUTSIDE the subshell specifically so
  # they never reach err_cheat.sh/detail_cheat.sh -- that file feeds
  # _update_write_detail_from_err's `tail -10`, and a banner line would
  # silently displace real diagnostic content from that budget.
  refute_grep "Updating cheat.sh" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
}

@test "run_update cheat.sh WARNs when curl exits 0 but writes nothing" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/bin"
  touch "${HOME}/bin/cht.sh"
  # curl -f cannot see this case: an HTTP 200 with an error body is still a
  # successful transfer as far as curl is concerned, so it exits 0. Returning
  # 0 without writing $3 reproduces exactly that -- only [[ -s ]] can catch
  # it, which is the whole reason that check exists alongside -f.
  curl() {
    [[ "${*: -1}" == *"cht.sh/:cht.sh" ]] && return 0
    command curl "$@"
  }
  export -f curl
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
}

@test "run_update still fetches cheat.sh completion when the binary fetch fails" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/bin" "${HOME}/.zsh.d"
  touch "${HOME}/bin/cht.sh" "${HOME}/.zsh.d/_cht"
  # Binary fails, completion succeeds -- the mirror of the sibling test
  # above. If the binary's failure short-circuited (a bare `exit 1` instead
  # of the _rc accumulator) the completion branch, and its curl call, would
  # never run at all: this is the one case that shows the difference.
  curl() {
    case "${*: -1}" in
      *"cht.sh/:cht.sh") return 22 ;;
      *"cheat.sh/:zsh") printf '#compdef completion-body' > "$3"; return 0 ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  # The binary marker must appear ALONE here -- the completion half actually
  # succeeded, so its failure marker must be absent.
  refute_grep "cheat.sh completion fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  # Proves the completion fetch actually ran despite the binary failing
  # first -- the accumulator, not a short-circuiting exit, let execution
  # continue into the completion branch.
  [ -s "${HOME}/.zsh.d/_cht" ]
}

_cheat_update_env() {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
}

_cheat_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%OLp' "$1"
}

@test "run_update cheat.sh WARNs, not FAILs, when upstream is down and both copies are kept" {
  _cheat_update_env
  mkdir -p "${HOME}/bin" "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  # cheat.sh answering HTTP 500 for every URL (2026-10-11 outage): both
  # fetches fail, both installed copies survive, nothing local went wrong.
  export MOCK_CURL_FAIL_URL="cheat.sh"
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "installed copy kept" "${_DOTFILES_RUN_TMPDIR}/result_cheat.sh"
  grep -q '^\[cheat.sh warning output\]' "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  grep -q "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  grep -q "cheat.sh completion fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  [ "$(cat "${HOME}/.zsh.d/_cht")" = "PRE-EXISTING" ]
}

@test "run_update cheat.sh still FAILs when a fetch fails after an install already failed" {
  _cheat_update_env
  mkdir -p "${HOME}/bin" "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  # Binary install fails locally (rc 2 from _cheat_fetch), then the
  # completion fetch fails upstream: the later WARN-class failure must not
  # downgrade the earlier local one.
  curl() {
    case "${*: -1}" in
      *"cht.sh/:cht.sh") printf '#!/bin/bash\n' > "$3"; return 0 ;;
      *"cheat.sh/:zsh") return 22 ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  export MOCK_MV_FAIL_ARGS=".cht.sh."
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "FAIL" ]
  grep -q "cheat.sh binary install failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  grep -q "cheat.sh completion fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
}

@test "run_update cheat.sh FAILs, not WARNs, when curl itself is missing" {
  _cheat_update_env
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  curl() {
    [[ "${*: -1}" == *"cht.sh/:cht.sh" ]] && return 127
    command curl "$@"
  }
  export -f curl
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "FAIL" ]
  grep -q "cheat.sh binary install failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
}

@test "run_update cheat.sh binary fetch failure leaves dest intact and no temp file" {
  _cheat_update_env
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export MOCK_CURL_FAIL_URL="cht.sh/:cht.sh"
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh completion fetch failure leaves _cht intact and no temp file" {
  _cheat_update_env
  mkdir -p "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  export MOCK_CURL_FAIL_URL="cheat.sh/:zsh"
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  [ "$(cat "${HOME}/.zsh.d/_cht")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cheat.sh/:zsh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh bounds both fetches with --max-time 10" {
  _cheat_update_env
  mkdir -p "${HOME}/bin" "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  # Binary passes its head check, completion fails its own: both curls run.
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}" | grep -qF 'https://cht.sh/:cht.sh'
  grep -E -- '--max-time 10( |$)' "${MOCK_CALLS_FILE}" | grep -qF 'https://cheat.sh/:zsh'
}

@test "run_update cheat.sh FAILs with install failed when the bin dir is not writable" {
  _cheat_update_env
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  chmod 555 "${HOME}/bin"
  local _rc=0
  run_update || _rc=$?
  chmod 755 "${HOME}/bin"
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "FAIL" ]
  grep -q "cheat.sh binary install failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  refute_grep 'cht.sh/:cht.sh' "${MOCK_CALLS_FILE}"
}

@test "run_update cheat.sh FAILs with install failed when the rename fails" {
  _cheat_update_env
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  export MOCK_MV_FAIL_ARGS=".cht.sh."
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "FAIL" ]
  grep -q "cheat.sh binary install failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh FAILs with completion install failed when the rename fails" {
  _cheat_update_env
  mkdir -p "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  export MOCK_CURL_STDOUT=$'#compdef cht.sh\nx'
  export MOCK_MV_FAIL_ARGS="._cht."
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "FAIL" ]
  grep -q "cheat.sh completion install failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/.zsh.d/_cht")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cheat.sh/:zsh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh refuses a binary body that does not start with #!" {
  _cheat_update_env
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export MOCK_CURL_STDOUT='Unknown topic.'
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh refuses a completion body that does not start with #compdef" {
  _cheat_update_env
  mkdir -p "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  export MOCK_CURL_STDOUT=$'#!/bin/bash\nx'
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh completion fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/.zsh.d/_cht")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cheat.sh/:zsh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh refuses a #-prefixed binary body that is not #!" {
  _cheat_update_env
  mkdir -p "${HOME}/bin"
  printf "PRE-EXISTING" > "${HOME}/bin/cht.sh"
  export MOCK_CURL_STDOUT=$'# Unknown topic\nx'
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh binary fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/bin/cht.sh")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cht.sh/:cht.sh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh refuses a #-prefixed completion body that is not #compdef" {
  _cheat_update_env
  mkdir -p "${HOME}/.zsh.d"
  printf "PRE-EXISTING" > "${HOME}/.zsh.d/_cht"
  export MOCK_CURL_STDOUT=$'# x\n'
  local _rc=0 tmp
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "WARN" ]
  grep -q "cheat.sh completion fetch failed" "${_DOTFILES_RUN_TMPDIR}/detail_cheat.sh"
  [ "$(cat "${HOME}/.zsh.d/_cht")" = "PRE-EXISTING" ]
  tmp="$(_cheat_tmp_from_calls 'https://cheat.sh/:zsh')"
  [ -n "${tmp}" ]
  [ ! -e "${tmp}" ]
}

@test "run_update cheat.sh installs the binary at 754 and the completion at 644" {
  _cheat_update_env
  mkdir -p "${HOME}/bin" "${HOME}/.zsh.d"
  touch "${HOME}/bin/cht.sh" "${HOME}/.zsh.d/_cht"
  # Start from a mode neither assertion expects, so the final mode can only
  # come from a replacement (umask 022 would leave a touched file at 644).
  chmod 600 "${HOME}/bin/cht.sh" "${HOME}/.zsh.d/_cht"
  curl() {
    case "${*: -1}" in
      *"cht.sh/:cht.sh") printf '#!/bin/bash\n' > "$3"; return 0 ;;
      *"cheat.sh/:zsh") printf '#compdef cht.sh\n' > "$3"; return 0 ;;
      *) command curl "$@" ;;
    esac
  }
  export -f curl
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "$(_cheat_mode "${HOME}/bin/cht.sh")" = "754" ]
  [ "$(_cheat_mode "${HOME}/.zsh.d/_cht")" = "644" ]
}

@test "run_update updates zsh-autosuggestions when plugin dir exists" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # .git is required -- without it the section takes the "not a git checkout"
  # SKIP branch and git pull is never invoked.
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "^git pull$" "${MOCK_CALLS_FILE}"
}

@test "run_update skips zsh-autosuggestions when plugin dir does not exist" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions")" = "not installed" ]
}

@test "run_update skips zsh-autosuggestions when plugin dir has no .git" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions")" = "not a git checkout — reinstall to enable updates" ]
}

@test "run_update updates zsh-autosuggestions when .git is a gitdir file (submodule/worktree layout)" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # A submodule or a linked worktree has .git as a FILE containing
  # "gitdir: <path>", not a directory. The guard is -e, which admits both;
  # nothing else in this file pins that choice, so a later "tightening" to
  # -d would route this install to SKIP forever without ever being wrong
  # in an obviously loud way.
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  printf 'gitdir: %s\n' "${BATS_TEST_TMPDIR}/elsewhere/.git/modules/zsh-autosuggestions" \
    > "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "OK" ]
  grep -q "^git pull$" "${MOCK_CALLS_FILE}"
}

@test "run_update skips zsh-autosuggestions when flag not set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  unset UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions")" = "flag not set" ]
}

@test "run_update skips zsh-autosuggestions when only the parent oh-my-zsh checkout is a git repo" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # rev-parse --git-dir walks UPWARD, so a guard built on it would find
  # .oh-my-zsh/.git for a plugin dir that is not itself a clone -- exactly
  # the shape that made the rejected design wrong. Build the parent as a
  # REAL git checkout, resolved past the mock so `git init` does real work,
  # while leaving run_update's own git mocked -- the oh-my-zsh sibling
  # section legitimately fires on the same directory and its own `git pull`
  # is the baseline the count below is measured against.
  local _real_git
  _real_git="$(printf '%s' "${PATH}" | tr ':' '\n' | while read -r _dir; do
    [[ "${_dir}" == *"tests/mocks"* ]] && continue
    if [[ -x "${_dir}/git" ]]; then
      printf '%s/git' "${_dir}"
      break
    fi
  done)"
  [ -n "${_real_git}" ]
  mkdir -p "${HOME}/.oh-my-zsh"
  (
    cd "${HOME}/.oh-my-zsh" || exit 1
    "${_real_git}" init -q
    "${_real_git}" -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init
  )
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "SKIP" ]
  # Exactly one -- from the legitimate oh-my-zsh section's own pull. A
  # guard that walked upward via rev-parse --git-dir would resolve the
  # same .git for the plugin dir and record a second, indistinguishable
  # "git pull" line here.
  [ "$(grep -c "^git pull$" "${MOCK_CALLS_FILE}")" -eq 1 ]
}

@test "run_update snapshots zsh-autosuggestions HEAD via real git plumbing" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  # tests/mocks/git prints nothing for `rev-parse HEAD`, so the pre-snapshot
  # file would read empty regardless of whether _update_record_start ran
  # real git plumbing at all. Strip only the git mock -- every other mock
  # stays, and the other git-touching call sites below are stubbed to
  # no-ops so nothing else in the run attempts a real clone/pull.
  local tmp_mocks="${BATS_TEST_TMPDIR}/mocks_no_git"
  mkdir -p "${tmp_mocks}"
  for f in "${REPO_ROOT}/tests/mocks/"*; do
    [[ "$(basename "$f")" == "git" ]] && continue
    ln -sf "$f" "${tmp_mocks}/$(basename "$f")"
  done
  local clean_path
  clean_path="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  export PATH="${tmp_mocks}:${clean_path}"
  # Real git is on PATH from here on. Refuse every remote transport, so a step that
  # is not stubbed below fails the same way with and without a network.
  export GIT_ALLOW_PROTOCOL=file
  setup_ai_config() { return 0; }
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  install_git_hooks_all_repos() { return 0; }
  ensure_state_ledger() { return 0; }
  install_terraform_skill() { return 0; }
  export -f setup_ai_config sync_git_repos sync_legacy_dirs install_git_hooks_all_repos ensure_state_ledger install_terraform_skill

  # _zsh_autosug's parent, ~/.oh-my-zsh, exists the moment the plugin
  # directory does -- run_update's own oh-my-zsh section then fires too,
  # with real git now on PATH. Give it a real, pullable clone of its own
  # rather than a bare directory, or its `git pull` fails ("not a git
  # repository") and that FAIL alone makes run_update exit non-zero,
  # unrelated to anything this test is actually checking.
  local _omz_origin="${BATS_TEST_TMPDIR}/oh-my-zsh-origin"
  mkdir -p "${_omz_origin}"
  ( cd "${_omz_origin}" \
      && git init -q \
      && git -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init )
  git clone -q "${_omz_origin}" "${HOME}/.oh-my-zsh"

  # A clone (rather than a bare `git init` in place) gives the plugin dir a
  # real origin remote, so the block's own `git pull` succeeds instead of
  # failing with "no tracking information" -- V1 is about the snapshot,
  # not about exercising a pull failure.
  local _origin="${BATS_TEST_TMPDIR}/zsh-autosug-origin"
  mkdir -p "${_origin}"
  ( cd "${_origin}" \
      && git init -q \
      && git -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init )
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins"
  local _zsh_autosug="${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  git clone -q "${_origin}" "${_zsh_autosug}"

  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -eq 0 ]
  [ -s "${_DOTFILES_RUN_TMPDIR}/pre_zsh-autosuggestions" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions")" = "OK" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_oh-my-zsh")" = "OK" ]
}

@test "run_update FAILs zsh-autosuggestions when git pull errors" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions/.git"
  export MOCK_GIT_EXIT=1
  run run_update
  [ "$status" -ne 0 ]
  [[ "$output" == *"[FAIL] zsh-autosuggestions"* ]]
}

@test "run_update reports 2 commit(s) for zsh-autosuggestions across a real pull" {
  export MACOS=1
  unset LINUX UBUNTU
  local _zsh_autosug="${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  mkdir -p "${_zsh_autosug}"
  # Strip the git mock so both _update_record_start and _update_record_end
  # exercise real git plumbing -- this is the one case in the suite that
  # tests the measurement (real rev-parse/log output) rather than the
  # comparison logic against a hand-seeded pre-file.
  local tmp_mocks="${BATS_TEST_TMPDIR}/mocks_no_git"
  mkdir -p "${tmp_mocks}"
  for f in "${REPO_ROOT}/tests/mocks/"*; do
    [[ "$(basename "$f")" == "git" ]] && continue
    ln -sf "$f" "${tmp_mocks}/$(basename "$f")"
  done
  local clean_path
  clean_path="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  export PATH="${tmp_mocks}:${clean_path}"
  # Bypass _dotfiles_run_tmpdir_setup entirely -- it also runs
  # ensure_state_ledger, which with the git mock stripped would attempt a
  # real SSH clone of the real state-ledger repo. This test only needs a
  # writable directory for _update_record_start/_update_record_end to use,
  # the same minimal setup tests/setup_env/update_summary.bats uses for the
  # same functions.
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}/run-tmpdir"
  mkdir -p "${_DOTFILES_RUN_TMPDIR}"

  local _origin="${BATS_TEST_TMPDIR}/zsh-autosug-origin"
  mkdir -p "${_origin}"
  ( cd "${_origin}" \
      && git init -q \
      && git -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m init )
  rmdir "${_zsh_autosug}"
  git clone -q "${_origin}" "${_zsh_autosug}"

  _update_record_start "zsh-autosuggestions"
  [ -s "${_DOTFILES_RUN_TMPDIR}/pre_zsh-autosuggestions" ]

  # Simulate two commits landing in the upstream, as a real `git pull` would
  # fetch.
  ( cd "${_origin}" \
      && git -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m second \
      && git -c user.email=test@example.com -c user.name=test commit -q --allow-empty -m third )
  ( cd "${_zsh_autosug}" && git pull -q )

  _update_record_end "zsh-autosuggestions" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions")" = "2 commit(s)" ]
}

# ── run_update — git-repos / legacy-rsync ─────────────────────────────────────

@test "run_update calls sync_git_repos and records git-repos section" {
  sync_git_repos() { echo "fake git sync"; return 0; }
  sync_legacy_dirs() { echo "fake legacy sync"; return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  # No UPDATE_* flag set — relies on run_update's default "no flags = run
  # everything" (_run_all) path, not a bare UPDATE var (_any_update_flag
  # only checks UPDATE_BREW/PIP/GEMS/MAS/PKGS/CLAUDE, never bare UPDATE).
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"fake git sync"* ]]
}

@test "run_update records git-repos as WARN (not OK) when sync_git_repos returns 2" {
  sync_git_repos() { echo "one repo skipped"; return 2; }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  # No UPDATE_* flag set — relies on run_update's default "no flags = run
  # everything" (_run_all) path, not a bare UPDATE var (_any_update_flag
  # only checks UPDATE_BREW/PIP/GEMS/MAS/PKGS/CLAUDE, never bare UPDATE).
  run_update
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_git-repos" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-repos")" = "WARN" ]
  # The WARN message references "see detail" — the detail file must actually
  # exist and carry the real captured warning, not just the status flip.
  [ -f "${_DOTFILES_RUN_TMPDIR}/detail_git-repos" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_git-repos")" == *"one repo skipped"* ]]
}

@test "run_update git-repos detail names the skipped repo even after many syncing lines" {
  sync_git_repos() {
    local _i
    log_info "git-repos: syncing /r/early"
    log_warn "/r/early: remote unreachable, skipping"
    for _i in $(seq 1 15); do log_info "git-repos: syncing /r/clean-${_i}"; done
    return 2
  }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-repos")" = "WARN" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_git-repos")" = "one or more repos skipped, or none synced — see detail" ]
  grep -q '/r/early: remote unreachable, skipping' "${_DOTFILES_RUN_TMPDIR}/detail_git-repos"
  run ! command grep -q 'syncing /r/clean' "${_DOTFILES_RUN_TMPDIR}/detail_git-repos"
}

@test "run_update records legacy-rsync as WARN (not OK) when sync_legacy_dirs returns 2" {
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { echo "one target unreachable"; return 2; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  # No UPDATE_* flag set — relies on run_update's default "no flags = run
  # everything" (_run_all) path, not a bare UPDATE var (_any_update_flag
  # only checks UPDATE_BREW/PIP/GEMS/MAS/PKGS/CLAUDE, never bare UPDATE).
  run_update
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "WARN" ]
  [ -f "${_DOTFILES_RUN_TMPDIR}/detail_legacy-rsync" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_legacy-rsync")" == *"one target unreachable"* ]]
}

@test "run_update records rust as WARN (not OK or FAIL) when update_rust returns 2" {
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  # The section SKIPs without HAS_RUST and a resolvable rustup (setup() unsets
  # HAS_RUST), so supply both to reach update_rust on any host.
  export HAS_RUST=1
  _resolve_rustup() { printf '/fake/rustup\n'; }
  update_rust() { echo "rustup has no default toolchain"; return 2; }
  export -f sync_git_repos sync_legacy_dirs update_rust
  export MACOS=1
  unset LINUX UBUNTU
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_rust")" = "WARN" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_rust")" == *"no default toolchain"* ]]
}

@test "run_update records git-repos as OK when sync_git_repos returns 0" {
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  # No UPDATE_* flag set — relies on run_update's default "no flags = run
  # everything" (_run_all) path, not a bare UPDATE var (_any_update_flag
  # only checks UPDATE_BREW/PIP/GEMS/MAS/PKGS/CLAUDE, never bare UPDATE).
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-repos")" = "OK" ]
}

# ── run_update — install_git_hooks_all_repos wiring ───────────────────────────

@test "run_update with _run_all=1 invokes install_git_hooks_all_repos" {
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  local _marker="${BATS_TEST_TMPDIR}/git_hooks_sweep.ran"
  install_git_hooks_all_repos() { touch "${_marker}"; return 0; }
  # No UPDATE_* flag set — relies on run_update's default "no flags = run
  # everything" (_run_all) path, not a bare UPDATE var (_any_update_flag
  # only checks UPDATE_BREW/PIP/GEMS/MAS/PKGS/CLAUDE, never bare UPDATE).
  run run_update
  [ "$status" -eq 0 ]
  [ -f "${_marker}" ]
}

@test "run_update runs install_git_hooks_all_repos after sync_git_repos" {
  local _log="${BATS_TEST_TMPDIR}/order.log"
  : > "${_log}"
  sync_git_repos() { printf 'git-repos\n' >> "${_log}"; return 0; }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  install_git_hooks_all_repos() { printf 'git-hooks\n' >> "${_log}"; return 0; }
  run run_update
  [ "$status" -eq 0 ]
  [ "$(sed -n '1p' "${_log}")" = "git-repos" ]
  [ "$(sed -n '2p' "${_log}")" = "git-hooks" ]
}

@test "run_update does not invoke install_git_hooks_all_repos under --brew-only" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  unset UPDATE_CLAUDE UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  local _marker="${BATS_TEST_TMPDIR}/git_hooks_sweep.ran"
  install_git_hooks_all_repos() { touch "${_marker}"; return 0; }
  run run_update
  [ "$status" -eq 0 ]
  [ ! -f "${_marker}" ]
}

@test "run_update records FAIL for git-hooks section when install_git_hooks_all_repos fails" {
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  install_git_hooks_all_repos() { return 1; }
  # `run run_update` (not a bare call): assert on the printed summary row
  # instead of reading _DOTFILES_RUN_TMPDIR/status_git-hooks -- `run` forks
  # a subshell, so exports made inside run_update do not survive back into
  # this test body.
  run run_update
  [ "$status" -eq 1 ]
  [[ "$output" == *"[FAIL] git-hooks"* ]]
}

@test "run_update marks git-hooks WARN, not OK, when the sweep returns 2" {
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  export -f sync_git_repos sync_legacy_dirs
  export MACOS=1
  unset LINUX UBUNTU
  install_git_hooks_all_repos() { printf 'core.hooksPath pinned at global scope\n'; return 2; }
  # No UPDATE_* flag set — relies on run_update's default "no flags = run
  # everything" (_run_all) path, not a bare UPDATE var (_any_update_flag
  # only checks UPDATE_BREW/PIP/GEMS/MAS/PKGS/CLAUDE, never bare UPDATE).
  run_update
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_git-hooks" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-hooks")" = "WARN" ]
  [ -f "${_DOTFILES_RUN_TMPDIR}/detail_git-hooks" ]
  [[ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_git-hooks")" == *"core.hooksPath"* ]]
  # the regression this test exists for
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-hooks")" != "OK" ]
}

# ── run_update — claude/npm/pip section flags ─────────────────────────────────

@test "run_update calls claude plugins update when UPDATE_CLAUDE is set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  # The update set now comes from the CLI's own installed-at-user-scope
  # list, not a hardcoded id — name it here so the loop has something to
  # match against the fixture's declared "superpowers" plugin.
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  run run_update
  [ "$status" -eq 0 ]
  grep -q "claude plugins update -s user superpowers@claude-plugins-official" "${MOCK_CALLS_FILE}"
}

@test "run_update skips claude when claude not installed" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  local tmp_mocks="${BATS_TEST_TMPDIR}/mocks_no_claude"
  mkdir -p "${tmp_mocks}"
  for f in "${REPO_ROOT}/tests/mocks/"*; do
    [[ "$(basename "$f")" == "claude" ]] && continue
    ln -sf "$f" "${tmp_mocks}/$(basename "$f")"
  done
  local clean_path
  clean_path="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  clean_path="$(printf "%s" "${clean_path}" | tr ':' '\n' | while read -r dir; do
    [[ -x "${dir}/claude" ]] || printf "%s\n" "${dir}"
  done | tr '\n' ':' | sed 's/:$//')"
  export PATH="${tmp_mocks}:${clean_path}"
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_claude"
}

@test "run_update skips claude when UPDATE_CLAUDE flag not set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  unset UPDATE_CLAUDE UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_claude"
}

# _fake_claude_script <name> <exit-code> -- a stand-in for ~/.claude/scripts/<name>
# (HOME is redirected per test), so the post-update scan never touches the real scanner.
_fake_claude_script() {
  mkdir -p "${HOME}/.claude/scripts"
  printf 'import sys\nprint("%s ran")\nsys.exit(%s)\n' "$1" "$2" > "${HOME}/.claude/scripts/$1"
}

_claude_only_env() {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
}

@test "run_update: a skill scan that finds red flags prints HOLD but never aborts the update" {
  _claude_only_env
  _fake_claude_script scan_skills.py 2
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"[skill-scan] Scanning updated plugins for malicious content..."* ]]
  [[ "$output" == *"[skill-scan] HOLD: one or more plugins contain red-flag patterns."* ]]
  [[ "$output" != *"[skill-scan] REVIEW"* ]]
}

@test "run_update: a skill scan that could not analyse a plugin prints REVIEW, not HOLD" {
  _claude_only_env
  _fake_claude_script scan_skills.py 1
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"[skill-scan] REVIEW: one or more plugins could not be fully analyzed."* ]]
  [[ "$output" == *"re-running the scanner does not clear this"* ]]
  [[ "$output" != *"[skill-scan] HOLD"* ]]
}

@test "run_update: a clean skill scan prints neither HOLD nor REVIEW" {
  _claude_only_env
  _fake_claude_script scan_skills.py 0
  run run_update
  [ "$status" -eq 0 ]
  # positive control: the scanner really ran, so the absence below means clean
  [[ "$output" == *"scan_skills.py ran"* ]]
  [[ "$output" != *"[skill-scan] HOLD"* ]]
  [[ "$output" != *"[skill-scan] REVIEW"* ]]
}

@test "run_update: stale plugin attestations are reported but never abort the update" {
  _claude_only_env
  _fake_claude_script plugin_verdicts.py 1
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"plugin_verdicts.py ran"* ]]
  [[ "$output" == *"[skill-scan] Stale attestations detected. Re-scan flagged plugins."* ]]
}

@test "run_update: current plugin attestations print no staleness line" {
  _claude_only_env
  _fake_claude_script plugin_verdicts.py 0
  run run_update
  [ "$status" -eq 0 ]
  [[ "$output" == *"plugin_verdicts.py ran"* ]]
  [[ "$output" != *"Stale attestations"* ]]
}

@test "run_update converges json2yaml to its pin" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run run_update
  [ "$status" -eq 0 ]
  # Machines set up before the -g fix hold a cwd-local, unpinned copy. The update
  # chain is what converges them, so json2yaml has to be in it like every other npm global.
  grep -qE '^npm install -g .*json2yaml@1\.1\.0' "${MOCK_CALLS_FILE}"
}

@test "run_update installs pinned npm globals when UPDATE_CLAUDE is set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run run_update
  # Explicit status assertion rather than a bare call: a bare call trips errexit and
  # bats then emits no `not ok` line at all, so the failing assertion is invisible.
  [ "$status" -eq 0 ]
  grep -q "npm install -g jscpd@5.4.1" "${MOCK_CALLS_FILE}"
  # The update chain installs every package in ONE invocation, so only the
  # first package literally follows "npm install -g " — the others sit
  # further along the same line. Anchor at line start instead so dropping -g
  # (which would still leave the version pins intact) is still caught.
  grep -qE '^npm install -g .*firecrawl-cli@1\.30\.0' "${MOCK_CALLS_FILE}"
  grep -qE '^npm install -g .*exa-mcp-server@3\.5\.2' "${MOCK_CALLS_FILE}"
  grep -qE '^npm install -g .*firecrawl-mcp@3\.43\.1' "${MOCK_CALLS_FILE}"
  grep -qE '^npm install -g .*@upstash/context7-mcp@4\.9\.9' "${MOCK_CALLS_FILE}"
  assert_all_npm_globals_pinned "${MOCK_CALLS_FILE}"
}

@test "run_update records npm failure when the installed jscpd does not start" {
  # jscpd's program is an optional npm package; npm install and npm ls both exit 0
  # without it, and jscpd then exits 1. A working jscpd sits on PATH as a decoy.
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_NPM_PREFIX="${BATS_TEST_TMPDIR}/npm-prefix"
  mkdir -p "${MOCK_NPM_PREFIX}/bin"
  printf '#!/usr/bin/env bash\nprintf "jscpd: Platform package not installed\\n" >&2\nexit 1\n' \
    > "${MOCK_NPM_PREFIX}/bin/jscpd"
  chmod +x "${MOCK_NPM_PREFIX}/bin/jscpd"
  export PATH="${REPO_ROOT}/tests/stubs/npm-prefix/bin:${PATH}"
  # Not `run`: _DOTFILES_RUN_TMPDIR must reach this shell (see the next test).
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  command grep -q '^npm install -g .*jscpd@' "${MOCK_CALLS_FILE}"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "FAIL" ]
  command grep -q 'Platform package not installed' "${_DOTFILES_RUN_TMPDIR}/err_npm"
  command grep -q 'jscpd does not start' "${_DOTFILES_RUN_TMPDIR}/err_npm"
}

@test "run_update records npm OK when the installed jscpd starts" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run_update
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "OK" ]
  command grep -qx 'jscpd --version' "${MOCK_CALLS_FILE}"
}

@test "run_update records npm failure — PIPESTATUS carries npm's exit, not tee's" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_NPM_EXIT=1
  # Plain call (not `run run_update`) — `run` captures output via a command
  # substitution subshell, so _DOTFILES_RUN_TMPDIR (set inside run_update)
  # would not survive back into this test body, and the assertion below would
  # read an empty path and pass vacuously regardless of pipeline correctness.
  # See the git-repos WARN tests above for the same established pattern.
  # Capture rather than discard: this fixture stages a genuine section FAIL, so
  # run_update must return non-zero. `|| true` would swallow that non-zero and
  # throw away the only coverage anywhere in the tree for the _update_summary
  # -> run_update rc propagation -- verified by mutation: `return 0` after
  # _update_summary left both suites fully green.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  # Positive assertion, not negated: `! grep -q "OK" status_npm` is also
  # satisfied by SKIP, a missing file, or an empty variable — none of which
  # mean "npm failed." FAIL is the one value _update_record_end can only
  # write on a genuine non-zero exit (lib/update_summary.sh), so asserting it
  # directly is the only way to distinguish "npm failed" from "npm never ran."
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_npm" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "FAIL" ]
}

@test "_require_npm_pins returns 0 when every pin is set" {
  run _require_npm_pins
  [ "$status" -eq 0 ]
}

@test "_require_npm_pins returns non-zero and names an EMPTY pin" {
  JSCPD_VER=""
  run _require_npm_pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"JSCPD_VER"* ]]
  [[ "$output" == *"refusing to install unpinned"* ]]
}

@test "_require_npm_pins returns non-zero for an UNSET pin, not just an empty one" {
  unset FIRECRAWL_CLI_VER
  run _require_npm_pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"FIRECRAWL_CLI_VER"* ]]
}

@test "_require_npm_pins names every missing pin, not only the first" {
  JSCPD_VER=""
  # shellcheck disable=SC2034 # read by _require_npm_pins after source; shellcheck cannot see the consumer
  EXA_MCP_SERVER_VER=""
  # shellcheck disable=SC2034 # read by _require_npm_pins after source; shellcheck cannot see the consumer
  FIRECRAWL_MCP_VER=""
  # shellcheck disable=SC2034 # read by _require_npm_pins after source; shellcheck cannot see the consumer
  CONTEXT7_MCP_VER=""
  run _require_npm_pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"JSCPD_VER"* ]]
  [[ "$output" == *"EXA_MCP_SERVER_VER"* ]]
  [[ "$output" == *"FIRECRAWL_MCP_VER"* ]]
  [[ "$output" == *"CONTEXT7_MCP_VER"* ]]
}

@test "run_developer_or_ansible refuses to install when a pin is empty" {
  export MACOS=1
  unset LINUX UBUNTU
  JSCPD_VER=""
  run run_developer_or_ansible
  [ "$status" -ne 0 ]
  # Fail closed: no global install may be attempted at all.
  ! grep -q "npm install -g" "${MOCK_CALLS_FILE}"
}

@test "run_update records FAIL rather than installing latest when a pin is empty" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  # shellcheck disable=SC2034 # read by run_update via _require_npm_pins after source; shellcheck cannot see the consumer
  JSCPD_VER=""
  # Capture rather than discard: this fixture stages a genuine section FAIL, so
  # run_update must return non-zero. `|| true` would swallow that non-zero and
  # throw away the only coverage anywhere in the tree for the _update_summary
  # -> run_update rc propagation -- verified by mutation: `return 0` after
  # _update_summary left both suites fully green.
  local _rc=0
  run_update || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_npm" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "FAIL" ]
  # An empty pin expands to "jscpd@", which npm resolves to LATEST — the whole
  # point is that this invocation never happens.
  ! grep -q "npm install -g" "${MOCK_CALLS_FILE}"
}

@test "run_update skips npm when UPDATE_CLAUDE flag not set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  unset UPDATE_CLAUDE UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_npm"
}

@test "run_update skips pip when HAS_DEVTOOLS not set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1
  unset HAS_DEVTOOLS UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_pip"
}

@test "run_update skips pip when UPDATE_PIP flag not set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_BREW=1
  unset UPDATE_PIP UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  run_update
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_pip"
}

@test "run_update runs pip update when UPDATE_PIP and HAS_DEVTOOLS are set" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  # pyenv which python must return the mock python so $PYTHON stays in mock PATH
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  run_update
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_pip"
  grep -q "pyenv which python" "${MOCK_CALLS_FILE}"
}

@test "run_update pip writes pip_outdated from what the sync moved" {
  # Asserts the FILE rather than the rendered summary, because
  # update_summary.sh reads pip_outdated directly. Calls run_update directly
  # (not via `run`) so _DOTFILES_RUN_TMPDIR survives into this test body.
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_UV_SYNC_OUTPUT=" + requests==2.34.2
 - urllib3==1.26.20
 + urllib3==2.7.0
"
  run_update
  grep -q "^requests$" "${_DOTFILES_RUN_TMPDIR}/pip_outdated"
  grep -q "^urllib3$" "${_DOTFILES_RUN_TMPDIR}/pip_outdated"
  # deduplicated: urllib3 appears on both a - and a + line
  [ "$(grep -c . "${_DOTFILES_RUN_TMPDIR}/pip_outdated")" -eq 2 ]
}

@test "_check_one_version prints SKIP when tool is not installed" {
  local _out
  _out=$(_check_one_version "nonexistent_tool_xyz_abc" "1.0.0" "some/repo" "printf '1.0.0'" "[0-9]+\.[0-9]+\.[0-9]+")
  [[ "${_out}" == *"[SKIP]"* ]]
  [[ "${_out}" == *"not installed"* ]]
}

@test "_check_one_version prints WARN when latest version cannot be fetched" {
  _fetch_github_latest() { printf ''; }
  local _out
  _out=$(_check_one_version "git" "1.0.0" "some/repo" "printf '1.0.0'" "[0-9]+\.[0-9]+\.[0-9]+")
  [[ "${_out}" == *"[WARN]"* ]]
  [[ "${_out}" == *"could not fetch latest"* ]]
}

@test "_check_one_version prints WARN when installed version cannot be parsed" {
  _fetch_github_latest() { printf '2.0.0'; }
  local _out
  _out=$(_check_one_version "git" "1.0.0" "some/repo" "printf 'no_version_here'" "[0-9]+\.[0-9]+\.[0-9]+")
  [[ "${_out}" == *"[WARN]"* ]]
  [[ "${_out}" == *"could not parse"* ]]
}

@test "_check_one_version prints OK when installed version matches latest" {
  _fetch_github_latest() { printf '1.2.3'; }
  local _out
  _out=$(_check_one_version "git" "1.2.3" "some/repo" "printf '1.2.3'" "[0-9]+\.[0-9]+\.[0-9]+")
  [[ "${_out}" == *"[OK]"* ]]
}

@test "_check_one_version prints OUTDATED and returns 1 when installed differs from latest" {
  _fetch_github_latest() { printf '2.0.0'; }
  local _out _rc=0
  _out=$(_check_one_version "git" "1.0.0" "some/repo" "printf '1.0.0'" "[0-9]+\.[0-9]+\.[0-9]+") || _rc=$?
  [[ "${_out}" == *"[OUTDATED]"* ]]
  [[ ${_rc} -eq 1 ]]
}

@test "_check_one_version includes pinned and latest version in OK output" {
  _fetch_github_latest() { printf '2.5.1'; }
  local _out
  _out=$(_check_one_version "git" "2.5.1" "some/repo" "printf '2.5.1'" "[0-9]+\.[0-9]+\.[0-9]+")
  [[ "${_out}" == *"pinned=2.5.1"* ]]
  [[ "${_out}" == *"latest=2.5.1"* ]]
}

# ── _check_one_pinned_release ────────────────────────────────────────────────

# A PATH shim named <tool> that records a marker file when run: proves the
# pin-based check never executes the installed binary.
_poison_tool() {
  local _d="${BATS_TEST_TMPDIR}/poison"
  mkdir -p "${_d}"
  printf '#!/bin/bash\n: > "%s/ran-%s"\n' "${BATS_TEST_TMPDIR}" "$1" > "${_d}/$1"
  chmod +x "${_d}/$1"
  export PATH="${_d}:${PATH}"
}

@test "_check_one_pinned_release prints OK for each tool when the pin equals latest, without running the tool" {
  local _t
  for _t in kind yq shellcheck; do
    _poison_tool "${_t}"
    _fetch_github_latest() { printf '1.2.3'; }
    run _check_one_pinned_release "${_t}" "1.2.3" "some/repo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"[OK]"*"${_t}"*"pinned=1.2.3"*"latest=1.2.3"* ]]
    [[ "$output" != *"installed="* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/ran-${_t}" ]
  done
}

@test "_check_one_pinned_release prints OUTDATED and returns 1 for each tool when latest is newer, without running the tool" {
  local _t _rc
  for _t in kind yq shellcheck; do
    _poison_tool "${_t}"
    _fetch_github_latest() { printf '1.3.0'; }
    _rc=0
    _out=$(_check_one_pinned_release "${_t}" "1.2.3" "some/repo") || _rc=$?
    [ "${_rc}" -eq 1 ]
    [[ "${_out}" == *"[OUTDATED]"*"${_t}"*"pinned=1.2.3"*"latest=1.3.0"* ]]
    [[ "${_out}" != *"installed="* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/ran-${_t}" ]
  done
}

@test "_check_one_pinned_release warns, never OUTDATED, when the pin is newer than latest" {
  _fetch_github_latest() { printf '1.2.3'; }
  local _rc=0
  _out=$(_check_one_pinned_release "kind" "1.10.0" "some/repo") || _rc=$?
  [ "${_rc}" -eq 0 ]
  [[ "${_out}" == *"[WARN]"*"kind"*"pinned=1.10.0"*"latest=1.2.3"*"(pin is newer than latest)"* ]]
  [[ "${_out}" != *"OUTDATED"* ]]
}

@test "_check_one_pinned_release compares numerically, so 1.9.0 is older than 1.10.0" {
  _fetch_github_latest() { printf '1.10.0'; }
  local _rc=0
  _out=$(_check_one_pinned_release "kind" "1.9.0" "some/repo") || _rc=$?
  [ "${_rc}" -eq 1 ]
  [[ "${_out}" == *"[OUTDATED]"* ]]
}

@test "_check_one_pinned_release warns 'could not parse latest version' for a non-numeric latest" {
  local _bad _rc
  for _bad in "abc" "1.2.x" "1..2"; do
    FAKE_LATEST="${_bad}"
    _fetch_github_latest() { printf '%s' "${FAKE_LATEST}"; }
    _rc=0
    _out=$(_check_one_pinned_release "kind" "1.2.3" "some/repo") || _rc=$?
    [ "${_rc}" -eq 0 ]
    [[ "${_out}" == *"[WARN]"*"could not parse latest version"* ]]
    [[ "${_out}" != *"OUTDATED"* ]]
  done
}

@test "_check_one_pinned_release prints WARN and returns 0 when latest cannot be fetched" {
  _fetch_github_latest() { printf ''; }
  run _check_one_pinned_release "kind" "0.33.0" "kubernetes-sigs/kind"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"kind"*"could not fetch latest version"* ]]
}

_stub_cv_callees() {
  : > "${BATS_TEST_TMPDIR}/rec"
  _check_one_version() { printf '_check_one_version\n' >> "${BATS_TEST_TMPDIR}/rec"; printf '  [OK] %s\n' "$1"; }
  _check_one_pinned_release() { printf '_check_one_pinned_release\n' >> "${BATS_TEST_TMPDIR}/rec"; printf '  [OK] %s\n' "$1"; }
  _check_one_pin_version() { printf '_check_one_pin_version\n' >> "${BATS_TEST_TMPDIR}/rec"; printf '  [OK] %s\n' "$1"; }
  _check_cv_oh_my_zsh() { printf '_check_cv_oh_my_zsh\n' >> "${BATS_TEST_TMPDIR}/rec"; printf '  [OK] omz\n'; }
  _check_cv_homebrew_install() { printf '_check_cv_homebrew_install\n' >> "${BATS_TEST_TMPDIR}/rec"; printf '  [OK] brew\n'; }
  _check_one_cargo_version() { printf '_check_one_cargo_version\n' >> "${BATS_TEST_TMPDIR}/rec"; printf '  [OK] %s\n' "$1"; }
  # shellcheck disable=SC2034 # read by run_check_versions, sourced from setup_env.sh
  CARGO_TOOLS=(foo@1.0.0)
}

@test "run_check_versions reports GitHub checks not checked on a token with a line break" {
  _stub_cv_callees
  export GITHUB_TOKEN=$'a\nb'
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [ "$status" -eq 2 ]
  [ "$(grep -c '^_check_one_version$' "${BATS_TEST_TMPDIR}/rec")" -eq 0 ]
  [ "$(grep -c '^_check_one_pinned_release$' "${BATS_TEST_TMPDIR}/rec")" -eq 0 ]
  [ "$(grep -c '^_check_one_pin_version$' "${BATS_TEST_TMPDIR}/rec")" -eq 2 ]
  [ "$(grep -c '^_check_cv_oh_my_zsh$' "${BATS_TEST_TMPDIR}/rec")" -eq 0 ]
  [ "$(grep -c '^_check_cv_homebrew_install$' "${BATS_TEST_TMPDIR}/rec")" -eq 1 ]
  [ "$(grep -c '^_check_one_cargo_version$' "${BATS_TEST_TMPDIR}/rec")" -eq 1 ]
  [[ "$output" == *"13 not checked"* ]]
  [[ "$output" == *"the 13 checks that send it were not run"* ]]
  [ "$(printf '%s\n' "$output" | grep -c 'GITHUB_TOKEN')" -eq 1 ]
  # WARN sits after the last check line and before the summary line.
  local _warn_ln _last_check_ln _summary_ln
  _warn_ln=$(printf '%s\n' "$output" | grep -n 'GITHUB_TOKEN' | cut -d: -f1)
  _last_check_ln=$(printf '%s\n' "$output" | grep -n '^  \[' | grep -v 'GITHUB_TOKEN' | tail -1 | cut -d: -f1)
  _summary_ln=$(printf '%s\n' "$output" | grep -n ' outdated, ' | cut -d: -f1)
  [ "${_warn_ln}" -gt "${_last_check_ln}" ]
  [ "${_warn_ln}" -lt "${_summary_ln}" ]
}

@test "run_check_versions runs one version check, twelve pinned-release checks and two feed checks with a valid token" {
  _stub_cv_callees
  export GITHUB_TOKEN="ok-tok"
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [ "$status" -eq 0 ]
  [ "$(grep -c '^_check_one_version$' "${BATS_TEST_TMPDIR}/rec")" -eq 1 ]
  [ "$(grep -c '^_check_one_pinned_release$' "${BATS_TEST_TMPDIR}/rec")" -eq 12 ]
  [ "$(grep -c '^_check_one_pin_version$' "${BATS_TEST_TMPDIR}/rec")" -eq 2 ]
  [[ "$output" != *"not checked"* ]]
}

@test "run_check_versions with UPDATE_VERSIONS never prompts for pinned-release tools whose pin equals latest" {
  # Real _check_one_pinned_release; only its network call is stubbed, answering
  # with each tool's own pin (FAKE_* so no caller local is read).
  _check_one_version() { printf '  [OK]       %s\n' "$1"; }
  _check_one_pin_version() { printf '  [OK]       %s\n' "$1"; }
  _check_cv_homebrew_install() { printf '  [OK]       brew\n'; }
  _check_one_cargo_version() { printf '  [OK]       %s\n' "$1"; }
  # shellcheck disable=SC2034 # read by run_check_versions, sourced from setup_env.sh
  CARGO_TOOLS=(foo@1.0.0)
  _fetch_github_latest() {
    case "$1" in
      kubernetes-sigs/kind) printf '%s' "${KIND_VER}" ;;
      mikefarah/yq) printf '%s' "${YQ_VER}" ;;
      koalaman/shellcheck) printf '%s' "${SHELLCHECK_VER}" ;;
      gitleaks/gitleaks) printf '%s' "${GITLEAKS_VER}" ;;
    esac
  }
  export UPDATE_VERSIONS=1
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [ "$status" -eq 0 ]
  # Each tool's own repo and pin: a mistyped repo name fetches nothing and a
  # swapped pin prints another tool's version, so assert all three lines.
  [[ "$output" == *"[OK]"*"kind"*"pinned=${KIND_VER}"*"latest=${KIND_VER}"* ]]
  [[ "$output" == *"[OK]"*"yq"*"pinned=${YQ_VER}"*"latest=${YQ_VER}"* ]]
  [[ "$output" == *"[OK]"*"shellcheck"*"pinned=${SHELLCHECK_VER}"*"latest=${SHELLCHECK_VER}"* ]]
  [[ "$output" == *"[OK]"*"gitleaks"*"pinned=${GITLEAKS_VER}"*"latest=${GITLEAKS_VER}"* ]]
  [[ "$output" != *"[y/N]"* ]]
}

@test "run_check_versions hands each pinned-release tool its own version variable to the update prompt" {
  # Real _check_one_pinned_release; only the network and the prompt are stubbed.
  _check_one_version() { printf '  [OK]       %s\n' "$1"; }
  _check_one_pin_version() { printf '  [OK]       %s\n' "$1"; }
  _check_cv_homebrew_install() { printf '  [OK]       brew\n'; }
  _check_one_cargo_version() { printf '  [OK]       %s\n' "$1"; }
  # shellcheck disable=SC2034 # read by run_check_versions, sourced from setup_env.sh
  CARGO_TOOLS=(foo@1.0.0)
  _fetch_github_latest() {
    case "$1" in
      kubernetes-sigs/kind | mikefarah/yq | koalaman/shellcheck | gitleaks/gitleaks) printf '99.0.0' ;;
    esac
  }
  _prompt_version_update() { printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "${BATS_TEST_TMPDIR}/prompts"; }
  : > "${BATS_TEST_TMPDIR}/prompts"
  export UPDATE_VERSIONS=1
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [ "$(wc -l < "${BATS_TEST_TMPDIR}/prompts" | tr -d ' ')" -eq 4 ]
  grep -Fqx "kind KIND_VER ${KIND_VER} 99.0.0" "${BATS_TEST_TMPDIR}/prompts"
  grep -Fqx "yq YQ_VER ${YQ_VER} 99.0.0" "${BATS_TEST_TMPDIR}/prompts"
  grep -Fqx "shellcheck SHELLCHECK_VER ${SHELLCHECK_VER} 99.0.0" "${BATS_TEST_TMPDIR}/prompts"
  # gitleaks is judged by its pin, not by a local binary: no gitleaks on PATH here.
  grep -Fqx "gitleaks GITLEAKS_VER ${GITLEAKS_VER} 99.0.0" "${BATS_TEST_TMPDIR}/prompts"
}

# A pin that nothing compares with upstream goes stale unseen, so a new *_VER is either
# checked or named here with its reason.
@test "run_check_versions covers every version pin except the named ones" {
  local _exempt="CARGO_MIN_VER KUBERNETES_VER NVIDIA_DRIVER_VER OH_MY_ZSH_VER RUSTUP_VER VIRTUALBOX_VER ZSH_VER"
  _outdated_stub() { printf '  [OUTDATED] %s pinned=1 latest=99.0.0\n' "$1"; }
  _check_one_version() { _outdated_stub "$1"; }
  _check_one_pinned_release() { _outdated_stub "$1"; }
  _check_one_pin_version() { _outdated_stub "$1"; }
  _check_one_installed_pin() { _outdated_stub "$1"; }
  _check_one_npm_version() { _outdated_stub "$1"; }
  _check_one_cargo_version() { printf '  [OK] %s\n' "$1"; }
  _check_cv_homebrew_install() { :; }
  _prompt_version_update() {
    # The variable handed over must hold the pin that was compared.
    [[ "${!2}" == "$3" ]] || printf 'MISMATCH-%s\n' "$2" >> "${BATS_TEST_TMPDIR}/vars"
    printf '%s\n' "$2" >> "${BATS_TEST_TMPDIR}/vars"
  }
  export UPDATE_VERSIONS=1
  run run_check_versions
  { cat "${BATS_TEST_TMPDIR}/vars"; tr ' ' '\n' <<< "${_exempt}"; } | LC_ALL=C sort > "${BATS_TEST_TMPDIR}/have"
  sed -nE 's/^(readonly )?([A-Z0-9_]+_VER)=.*/\2/p' "${REPO_ROOT}/lib/constants.sh" | grep -v '_FOR_VER$' | LC_ALL=C sort > "${BATS_TEST_TMPDIR}/want"
  [ "$(wc -l < "${BATS_TEST_TMPDIR}/want")" -gt 20 ]
  diff "${BATS_TEST_TMPDIR}/want" "${BATS_TEST_TMPDIR}/have"
}

# Each project is asked once, about its own pin: a mistyped name would only ever warn, and
# a swapped pin would let --update write one version over another.
@test "run_check_versions asks the right project about each pin added on 2026-12-27" {
  _stub_cv_callees
  _check_one_pinned_release() { printf '%s %s %s\n' "$1" "$3" "$2" >> "${BATS_TEST_TMPDIR}/asked"; }
  _check_one_npm_version() { printf '%s %s\n' "$1" "$2" >> "${BATS_TEST_TMPDIR}/asked"; }
  _check_one_installed_pin() { :; }
  run run_check_versions
  local _want
  for _want in "uv astral-sh/uv ${UV_VER}" "elan leanprover/elan ${ELAN_VER}" \
    "tflint terraform-linters/tflint ${TFLINT_VER}" "tfsec aquasecurity/tfsec ${TFSEC_VER}" \
    "terraform hashicorp/terraform ${TERRAFORM_VER}" \
    "session-manager-plugin aws/session-manager-plugin ${SESSION_MANAGER_PLUGIN_VER}" \
    "@upstash/context7-mcp ${CONTEXT7_MCP_VER}" "exa-mcp-server ${EXA_MCP_SERVER_VER}" \
    "firecrawl-cli ${FIRECRAWL_CLI_VER}" "firecrawl-mcp ${FIRECRAWL_MCP_VER}" \
    "jscpd ${JSCPD_VER}" "json2yaml ${JSON2YAML_VER}"; do
    [ "$(grep -Fxc "${_want}" "${BATS_TEST_TMPDIR}/asked")" -eq 1 ] || { echo "missing: ${_want}"; return 1; }
  done
}

@test "_check_one_pinned_release compares a four-part version" {
  _fetch_github_latest() { printf '1.2.1000.0'; }
  run _check_one_pinned_release "session-manager-plugin" "1.2.936.0" "some/repo"
  [ "$status" -eq 1 ]
  [[ "$output" == *"[OUTDATED]"* ]]
}

# ── _check_one_npm_version ───────────────────────────────────────────────────

@test "_check_one_npm_version compares the pin with npm's latest tag, not another tag" {
  export MOCK_CURL_STDOUT='{"beta":"9.0.0-beta.3","canary":"8.0.0","latest":"1.10.0"}'
  run _check_one_npm_version "@upstash/context7-mcp" "1.9.0"
  [ "$status" -eq 1 ]
  [[ "$output" == *"[OUTDATED]"*"context7-mcp"*"pinned=1.9.0"*"latest=1.10.0"* ]]
  grep -q '^curl .*https://registry.npmjs.org/-/package/@upstash/context7-mcp/dist-tags' "${MOCK_CALLS_FILE}"
  run _check_one_npm_version "jscpd" "1.10.0"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[OK]"*"jscpd"* ]]
}

@test "_check_one_npm_version warns, never OUTDATED, on no answer, no latest tag or a pre-release" {
  local _body
  for _body in '' '{"beta":"9.0.0"}' '{"latest":"2.0.0-rc.1"}'; do
    export MOCK_CURL_STDOUT="${_body}"
    run _check_one_npm_version "jscpd" "1.0.0"
    [ "$status" -eq 0 ]
    [[ "$output" == *"[WARN]"*"jscpd"* ]]
    [[ "$output" != *"OUTDATED"* ]]
  done
}

# ── run_check_versions summary counting ──────────────────────────────────────

@test "run_check_versions counts skipped tools in summary" {
  _check_one_version() { printf "  [SKIP]     %-12s not installed\n" "$1"; }
  _check_one_pinned_release() { printf "  [SKIP]     %-12s not installed\n" "$1"; }
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [[ "$output" == *"13 skipped"* ]]
}

@test "run_check_versions counts warned tools in summary" {
  # 2 GitHub tools via _check_one_version and 5 via _check_one_pinned_release
  # (both stubbed here) plus go and python3 via the real _check_one_pin_version,
  # which also WARNs (the curl mock returns no feed body) = 9, + 1 more function
  # (_check_cv_homebrew_install) also emits [WARN] when curl fails in test env,
  # plus the 8 CARGO_TOOLS pins via the real (unstubbed) _check_one_cargo_version,
  # whose curl call also fails in test env = 18 total. Was 17 until packer joined the
  # pinned-release checks and vagrant moved to them. Was 16 until kind joined
  # the pinned-release checks. Was 17 until _check_cv_oh_my_zsh was deleted on
  # 2026-10-08 (oh-my-zsh has no releases; the endpoint returned 404 every run).
  # Was 9 until the cargo loop was added to run_check_versions on 2026-09-17.
  # Was 18 until six pinned-release checks (uv, elan, tflint, tfsec, terraform,
  # session-manager-plugin) and six npm checks were added on 2026-12-27 = 30 total.
  # Was 8 + 2 = 10 until zsh was dropped from the _run_cv_check list on 2026-09-12.
  _check_one_version() { printf "  [WARN]     %-12s could not fetch latest version\n" "$1"; }
  _check_one_pinned_release() { printf "  [WARN]     %-12s could not fetch latest version\n" "$1"; }
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [[ "$output" == *"30 warnings"* ]]
}

@test "run_check_versions counts OK tools in summary" {
  _check_one_version() { printf "  [OK]       %-12s\n" "$1"; }
  _check_one_pinned_release() { printf "  [OK]       %-12s\n" "$1"; }
  _check_one_pin_version() { printf "  [OK]       %-12s\n" "$1"; }
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [[ "$output" == *"15 OK"* ]]
}

@test "run_check_versions counts outdated tools and returns non-zero" {
  _check_one_version() { printf "  [OUTDATED] %-12s\n" "$1"; return 1; }
  _check_one_pinned_release() { printf "  [OUTDATED] %-12s\n" "$1"; return 1; }
  _check_one_pin_version() { printf "  [OUTDATED] %-12s\n" "$1"; return 1; }
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run run_check_versions
  [[ "$output" == *"15 outdated"* ]]
  [ "$status" -ne 0 ]
}

@test "run_check_versions calls _prompt_version_update when UPDATE_VERSIONS set and tool is outdated" {
  _check_one_version() {
    printf "  [OUTDATED] %-12s pinned=1.0.0      latest=2.0.0  installed=1.0.0\n" "$1"
    return 1
  }
  local _prompted=0
  _prompt_version_update() { _prompted=$(( _prompted + 1 )); }
  export UPDATE_VERSIONS=1
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run_check_versions || true
  [[ ${_prompted} -gt 0 ]]
}

@test "_run_cv_check passes extracted latest version to _prompt_version_update" {
  _check_one_version() {
    printf "  [OUTDATED] %-12s pinned=1.0.0      latest=9.8.7  installed=1.0.0\n" "$1"
    return 1
  }
  local _latest_received=""
  _prompt_version_update() { _latest_received="$4"; }
  export UPDATE_VERSIONS=1
  _check_one_installed_pin() { printf "  [INFO]     %-12s not installed\n" "$1"; }  # host-independent: real zizmor row would shift counts
  run_check_versions || true
  [[ "${_latest_received}" == "9.8.7" ]]
}

# ── run_setup_user: install_zsh failure ───────────────────────────────────────

@test "run_setup_user returns non-zero when install_zsh fails" {
  export MACOS=1
  unset LINUX UBUNTU
  install_zsh() { return 1; }
  run run_setup_user
  [ "$status" -ne 0 ]
}

# ── pip check verdict ─────────────────────────────────────────────────────────
#
# A pip check conflict is a verdict rather than something swallowed by `|| true`.
# The conflict case FAILS (see "run_update FAILS the pip-check section" below);
# this pair pins the clean case, which must stay OK and must not warn.

@test "run_update does not warn when pip check is clean" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_PYTHON_PIP_CHECK_EXIT=0
  run run_update
  [ "$status" -eq 0 ]
  if [[ "${output}" != *"Updated pip packages"* ]]; then
    printf "pip section never ran; the assertion below would be vacuous\n" >&2
    return 1
  fi
  if [[ "${output}" == *"[WARN]"*"pip-check"* ]]; then
    printf "warned on a clean pip check\n" >&2
    return 1
  fi
  if [[ "${output}" != *"[OK]"*"pip-check"* ]]; then
    printf "clean pip check did not record an OK verdict\n" >&2
    return 1
  fi
  [ "${status}" -eq 0 ]
}

# ── run_update applies the lock (step 5) ─────────────────────────────────────

@test "run_update installs from the lock instead of upgrading whatever is outdated" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  run run_update
  [ "$status" -eq 0 ]
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  if grep -qE 'pip install -U' "${MOCK_CALLS_FILE}"; then
    printf "still resolving with pip install -U\n" >&2
    return 1
  fi
}

@test "run_update records what the sync changed, not what was outdated" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_UV_SYNC_OUTPUT=" + requests==2.34.2
 - urllib3==1.26.20
 + urllib3==2.7.0
"
  run run_update
  [ "$status" -eq 0 ]
  [[ "${output}" == *"requests"* ]]
  [[ "${output}" == *"urllib3"* ]]
}

@test "run_update FAILS the pip-check section when conflicts remain" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_PYTHON_PIP_CHECK_EXIT=1
  run run_update
  [ "$status" -eq 1 ]
  if [[ "${output}" != *"[FAIL]"*"pip-check"* ]]; then
    printf "conflicts no longer warn but do not fail either\n" >&2
    return 1
  fi
  if [[ "${output}" == *"[WARN]"*"pip-check"* ]]; then
    printf "still only warning after the ratchet\n" >&2
    return 1
  fi
}

@test "run_update skips pip and still summarises when uv is unresolvable" {
  # A missing uv must not abort the run: _update_summary is what writes the
  # state-ledger entry, so returning early loses the whole run record along
  # with every later section.
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export UV_BIN="${BATS_TEST_TMPDIR}/no-such-uv"
  run run_update
  [ "$status" -eq 0 ]
  if [[ "${output}" != *"Update Summary"* ]]; then
    printf "run aborted before the summary; the run record is lost\n" >&2
    return 1
  fi
  if [[ "${output}" != *"[SKIP]"*"pip"* ]]; then
    printf "pip section not recorded as skipped\n" >&2
    return 1
  fi
  if [[ "${output}" != *"uv not installed — run 'brew install uv'"* ]]; then
    printf "skip line lacks the real remedy\n" >&2
    return 1
  fi
  if [[ "${output}" == *"brew_install"* ]]; then
    printf "skip line names the nonexistent brew_install workflow\n" >&2
    return 1
  fi
  if grep -q "uv sync" "${MOCK_CALLS_FILE}"; then
    printf "attempted a sync despite uv being unresolvable\n" >&2
    return 1
  fi
}

@test "run_update snapshots the venv before syncing" {
  # The sync prunes and downgrades, and the pre-sync state is not reproducible
  # from the lock. Without this file the change is irreversible.
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_PYTHON_FREEZE_OUTPUT="requests==2.34.2"
  run run_update
  [ "$status" -eq 0 ]
  local _dir="${HOME}/.local/share/dotfiles/venv-snapshots"
  local _n
  _n="$(find "${_dir}" -maxdepth 1 -name 'ansible-*.txt' -type f 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${_n}" -eq 0 ]; then
    printf "no snapshot written; the sync would be irreversible\n" >&2
    return 1
  fi
  grep -q "requests" "${_dir}"/ansible-*.txt
  [[ "${output}" == *"venv snapshot:"* ]]
}

@test "run_update pip uses the ansible venv's python even when pyenv answers with another" {
  # A snapshot of another interpreter is no rollback for the venv, and its pip check
  # says nothing about it.
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_PYTHON_FREEZE_OUTPUT="from-the-fallback==1.0"
  local _bin="${HOME}/.pyenv/versions/ansible/bin"
  mkdir -p "${_bin}"
  printf '#!/usr/bin/env bash\n[[ "$*" != *freeze* ]] || echo "from-the-venv==1.0"\n' > "${_bin}/python"
  chmod +x "${_bin}/python"
  run run_update
  command grep -qx 'from-the-venv==1.0' "${HOME}"/.local/share/dotfiles/venv-snapshots/ansible-*.txt
  command grep -q -- "--python ${_bin}/python" "${MOCK_CALLS_FILE}"
}

@test "run_update keeps only the newest 10 venv snapshots" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_PIP=1 HAS_DEVTOOLS=1
  unset UPDATE_BREW UPDATE_CLAUDE UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_PYTHON_FREEZE_OUTPUT="requests==2.34.2"
  local _dir="${HOME}/.local/share/dotfiles/venv-snapshots"
  mkdir -p "${_dir}"
  local i
  for i in 01 02 03 04 05 06 07 08 09 10 11 12; do
    printf 'old\n' > "${_dir}/ansible-2020010${i:0:1}T0000${i}Z.txt"
  done
  run run_update
  [ "$status" -eq 0 ]
  local _n
  _n="$(find "${_dir}" -maxdepth 1 -name 'ansible-*.txt' -type f | wc -l | tr -d ' ')"
  [ "${_n}" -eq 10 ]
}

# ── ledger_write_entry — dry-run guard ────────────────────────────────────────

@test "ledger_write_entry under dry-run does not invoke the ledger binary" {
  export DRY_RUN=1
  run ledger_write_entry '{"test":"payload"}'
  [ "$status" -eq 0 ]
  [[ "$output" == *"[DRY RUN]"* ]]
  refute_grep "ledger write" "${MOCK_CALLS_FILE}"
}

@test "ledger_write_entry without dry-run invokes the ledger binary with the JSON on stdin" {
  unset DRY_RUN
  run ledger_write_entry '{"test":"payload"}'
  [ "$status" -eq 0 ]
  grep -q "ledger write" "${MOCK_CALLS_FILE}"
  grep -qF '{"test":"payload"}' "${MOCK_CALLS_FILE}"
}

# ── flagless run_update coverage pin ─────────────────────────────────────────
# A run with no UPDATE_* flag must reach every section in _UPDATE_SECTION_ORDER.
# Every flag-gated block in run_update has an `else _update_skip ... "flag not set"`
# branch, so a gate that loses its `${_run_all} -eq 1 ||` arm still writes a row;
# only the "flag not set" check below catches that. The count check stops an
# empty or unsourced array from passing with nothing checked.
_assert_flagless_run_reaches_every_section() {
  local _name _rx _row _checked=0
  [ "${#_UPDATE_SECTION_ORDER[@]}" -gt 0 ]
  for _name in "${_UPDATE_SECTION_ORDER[@]}"; do
    _rx="\\[(OK|FAIL|SKIP|WARN)\\][[:space:]]+${_name//./\\.}([[:space:]]|\$)"
    _row="$(printf '%s\n' "${output}" | grep -E "${_rx}")" || {
      printf 'no summary row for %s\n' "${_name}" >&2
      return 1
    }
    [[ "${_row}" != *"flag not set"* ]] || {
      printf 'flagless run skipped %s: %s\n' "${_name}" "${_row}" >&2
      return 1
    }
    _checked=$((_checked + 1))
  done
  [ "${_checked}" -eq "${#_UPDATE_SECTION_ORDER[@]}" ]
}

# pip-check is recorded only inside the pip block, which runs only with HAS_DEVTOOLS,
# so the pins set the capability set themselves rather than inherit the developer
# shell's (CI exports none of them; a developer box exports most).
_flagless_pin_capabilities() {
  unset HAS_DOCKER HAS_FLATPAK HAS_GUI HAS_K8S HAS_SNAP HAS_PRINTING
  export HAS_DEVTOOLS=1
}

@test "run_update with no flags reaches every section on macOS" {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  _flagless_pin_capabilities
  run run_update
  _assert_flagless_run_reaches_every_section
}

@test "run_update with no flags reaches every section on Ubuntu" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  _flagless_pin_capabilities
  run run_update
  _assert_flagless_run_reaches_every_section
}

# ── run_update: pinned-uv section ─────────────────────────────────────────────

# A full run (no flag). The installer is load_mocks' uv-pinned-install-stub,
# driven by MOCK_UV_PINNED_INSTALL_EXIT and recorded in MOCK_CALLS_FILE.
_pinned_uv_full_run() {
  export MACOS=1
  unset LINUX UBUNTU
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  : > "${MOCK_CALLS_FILE}"
}

_pinned_uv_installer_calls() {
  grep -c '^uv-pinned-install$' "${MOCK_CALLS_FILE}" || true
}

@test "run_update: pinned-uv skips without HAS_DEVTOOLS" {
  _pinned_uv_full_run
  unset HAS_DEVTOOLS
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_pinned-uv")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_pinned-uv")" = "HAS_DEVTOOLS not set" ]
  [ "$(_pinned_uv_installer_calls)" -eq 0 ]
}

@test "run_update: pinned-uv skips on a platform with no pin" {
  _pinned_uv_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=aarch64
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_pinned-uv")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_pinned-uv")" = "no pinned uv for Linux aarch64" ]
  [ "$(_pinned_uv_installer_calls)" -eq 0 ]
}

@test "run_update: pinned-uv records OK when the installer returns 0" {
  _pinned_uv_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  export MOCK_UV_PINNED_INSTALL_EXIT=0
  run_update || true
  [ "$(_pinned_uv_installer_calls)" -eq 1 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_pinned-uv")" = "OK" ]
}

@test "run_update: pinned-uv records FAIL and run_update exits 1 when the installer returns 1" {
  _pinned_uv_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  export MOCK_UV_PINNED_INSTALL_EXIT=1
  export MOCK_UV_PINNED_INSTALL_STDERR="pinned-uv-fail-marker"
  local _rc=0
  run_update || _rc=$?
  [ "$(_pinned_uv_installer_calls)" -eq 1 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_pinned-uv")" = "FAIL" ]
  [ "${_rc}" -eq 1 ]
  # The installer's stderr reaches err_pinned-uv, the FAIL detail's source.
  grep -qF "pinned-uv-fail-marker" "${_DOTFILES_RUN_TMPDIR}/err_pinned-uv"
}

@test "run_update: pinned-uv skips under --brew-only" {
  _pinned_uv_full_run
  export UPDATE_BREW=1
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_pinned-uv")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_pinned-uv")" = "flag not set" ]
  [ "$(_pinned_uv_installer_calls)" -eq 0 ]
}

@test "run_update: pinned-uv ignores _UV_PINNED_INSTALLER outside bats" {
  _pinned_uv_full_run
  export HAS_DEVTOOLS=1
  export _OVERRIDE_PLATFORM=Linux _UNAME_M=x86_64
  local _fn_marker="${BATS_TEST_TMPDIR}/real-installer.ran"
  # shellcheck disable=SC2329 # invoked by run_update's pinned-uv section
  install_uv_pinned() { touch "${_fn_marker}"; }
  local _saved="${BATS_TEST_TMPDIR}"
  # Emptying BATS_TEST_TMPDIR disables EVERY bats-gated seam for this run
  # (_TERRAFORM_SKILL_REPO, _TFENV_REPO_URL, _FETCHED_*, the hashicorp seams),
  # not only the uv one. Safe only because _pinned_uv_full_run mocks the rest of
  # run_update; if a section this run reaches gains a bats-gated seam, stub it.
  # The exit status is irrelevant here: only which installer ran is asserted.
  BATS_TEST_TMPDIR="" run_update || true
  BATS_TEST_TMPDIR="${_saved}"
  [ -e "${_fn_marker}" ]
  [ "$(_pinned_uv_installer_calls)" -eq 0 ]
}

@test "_UPDATE_SECTION_ORDER lists pinned-uv immediately after cargo-tools" {
  local _joined=" ${_UPDATE_SECTION_ORDER[*]} "
  [[ "${_joined}" == *" cargo-tools pinned-uv "* ]]
}

# A fixture npm at a path no PATH lookup finds, so a call site that went back to a
# bare `npm` reaches tests/mocks/npm (first on PATH) and logs to MOCK_CALLS_FILE
# instead of here.
_make_fixture_npm() {
  FX_NPM="${BATS_TEST_TMPDIR}/fxnpm/npm"
  FX_NPM_LOG="${BATS_TEST_TMPDIR}/fxnpm.log"
  mkdir -p "${FX_NPM%/*}"
  # prefix always succeeds, so FX_NPM_EXIT shows up as the install's own failure only.
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n[ "$1" = prefix ] && { echo "%s"; exit 0; }\nexit "${FX_NPM_EXIT:-0}"\n' \
    "${FX_NPM_LOG}" "${REPO_ROOT}/tests/stubs/npm-prefix" > "${FX_NPM}"
  chmod +x "${FX_NPM}"
  export _NPM_BIN="${FX_NPM}"
}

@test "run_developer_or_ansible installs every npm global through the resolved npm" {
  export MACOS=1
  unset LINUX UBUNTU
  _make_fixture_npm
  run run_developer_or_ansible
  [ "$status" -eq 0 ]
  [ "$(grep -c '^install -g ' "${FX_NPM_LOG}")" -eq 6 ]
  run grep -q "^npm install -g" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
}

@test "run_developer_or_ansible returns 1 without installing when no npm resolves" {
  export MACOS=1
  unset LINUX UBUNTU _NPM_BIN
  export _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/no-npm"
  run run_developer_or_ansible
  [ "$status" -eq 1 ]
  [[ "$output" == *"Homebrew npm not found"* ]]
  run grep -q "^npm install -g" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
}

@test "run_update installs npm globals through the resolved npm" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  _make_fixture_npm
  run_update || true
  grep -q "^install -g jscpd@5.4.1 " "${FX_NPM_LOG}"
  run grep -q "^npm install -g" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "OK" ]
}

@test "run_update records the npm failure from the resolved npm's own exit" {
  export MACOS=1
  unset LINUX UBUNTU
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  _make_fixture_npm
  export FX_NPM_EXIT=3
  run_update || true
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "FAIL" ]
}

@test "run_update records npm FAIL with the remedy when no npm resolves, and keeps going" {
  export MACOS=1
  unset LINUX UBUNTU _NPM_BIN
  export UPDATE_CLAUDE=1 UPDATE_PIP=1
  unset UPDATE_BREW UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  export _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/no-npm"
  local _rc=0
  run_update > "${BATS_TEST_TMPDIR}/out" 2>&1 || _rc=$?
  [ "${_rc}" -ne 0 ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_npm")" = "FAIL" ]
  grep -q "brew install node" "${BATS_TEST_TMPDIR}/out"
  run grep -q "^npm install -g" "${MOCK_CALLS_FILE}"
  [ "${status}" -ne 0 ]
  # pip runs after npm in run_update: its status file proves the failure did not abort.
  [ -s "${_DOTFILES_RUN_TMPDIR}/status_pip" ]
}
