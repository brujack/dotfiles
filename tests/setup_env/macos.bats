#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  _SYS_PATH="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export MOCK_ID_U=1000
  # tdd.md E2: redirect HOME so any test whose failure mode reaches a real
  # install_homebrew (curl | bash, sudo xcodebuild) cannot touch the operator's
  # real $HOME. Covers install_bats_macos's brew-absent test and the two
  # pre-existing install_homebrew tests that exercised curl/xcode-select mocks
  # against the real HOME until now.
  export HOME="${BATS_TEST_TMPDIR}"
  # lib/constants.sh froze these from the real HOME when load_setup_env sourced
  # it above; re-derive them from the redirected HOME, or a test that does not
  # override them writes the operator's real ~/brew and checkout (audit F15).
  export BREWFILE_LOC="${HOME}/brew"
  export GITREPOS="${HOME}/git-repos"
  export PERSONAL_GITREPOS="${GITREPOS}/personal"
}

teardown() {
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# ── setup isolation ──────────────────────────────────────────────────────────

# lib/constants.sh derives these from HOME when load_setup_env sources it, before
# setup() redirects HOME, so they kept pointing at the operator's real ~/brew and
# real checkout: install_macos_casks tests that did not override them repointed
# the real ~/brew/Brewfile to Brewfile.gui (security audit 2026-11-16, F15).
@test "setup: HOME-derived path constants point into BATS_TEST_TMPDIR" {
  local _var
  for _var in BREWFILE_LOC GITREPOS PERSONAL_GITREPOS; do
    [[ ${!_var} == "${BATS_TEST_TMPDIR}"/* ]] || {
      printf '%s=%s is outside BATS_TEST_TMPDIR\n' "${_var}" "${!_var}"
      return 1
    }
  done
}

# ── install_rosetta ──────────────────────────────────────────────────────────

@test "install_rosetta: Intel processor - no Rosetta needed" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Intel(R) Core(TM) i9-9900K CPU"
  run install_rosetta
  [ "$status" -eq 0 ]
  [[ "$output" == *"No need to install Rosetta"* ]]
}

@test "install_rosetta: Apple Silicon, oahd already running" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=0
  run install_rosetta
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed and running"* ]]
}

@test "install_rosetta: Apple Silicon, installs when oahd absent" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=1
  export MOCK_PKGUTIL_EXIT=1
  export MOCK_SOFTWAREUPDATE_EXIT=0
  run install_rosetta
  [ "$status" -eq 0 ]
  grep -q "softwareupdate --install-rosetta" "${MOCK_CALLS_FILE}"
}

@test "install_rosetta: Apple Silicon, skips install when Rosetta package already present" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=1
  export MOCK_PKGUTIL_EXIT=0
  run install_rosetta
  [ "$status" -eq 0 ]
  ! grep -q "softwareupdate --install-rosetta" "${MOCK_CALLS_FILE}"
}

@test "install_rosetta: softwareupdate fails returns exit 1" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=1
  export MOCK_PKGUTIL_EXIT=1
  export MOCK_SOFTWAREUPDATE_EXIT=1
  run install_rosetta
  [ "$status" -eq 1 ]
}

@test "install_rosetta: macOS 10 - no Rosetta needed" {
  export MOCK_SW_VERS_PRODUCTVERSION="10.15.7"
  run install_rosetta
  [ "$status" -eq 0 ]
  [[ "$output" == *"No need to install Rosetta on this version"* ]]
}

# ── install_homebrew ─────────────────────────────────────────────────────────

@test "install_homebrew: xcode already installed, brew install succeeds" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=0
  export MOCK_CURL_STDOUT="true"
  run install_homebrew
  [ "$status" -eq 0 ]
  ! grep -q "xcode-select --install" "${MOCK_CALLS_FILE}"
}

@test "install_homebrew: xcode not installed, installs xcode then brew" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=1
  export MOCK_XCODE_SELECT_EXIT=0
  export MOCK_XCODEBUILD_EXIT=0
  export MOCK_CURL_STDOUT="true"
  run install_homebrew
  [ "$status" -eq 0 ]
  grep -q "xcode-select --install" "${MOCK_CALLS_FILE}"
}

@test "install_homebrew: curl failure returns exit 1" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=0
  export MOCK_CURL_EXIT=1
  run install_homebrew
  [ "$status" -eq 1 ]
}

@test "install_homebrew: fetches Homebrew installer at pinned commit SHA, not HEAD" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=0
  export MOCK_CURL_STDOUT="true"
  run install_homebrew
  run grep "Homebrew/install/HEAD" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
  run grep "Homebrew/install/${HOMEBREW_INSTALL_SHA}" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

# ── install_git_macos ────────────────────────────────────────────────────────

@test "install_git_macos: git already in brew list" {
  export MOCK_BREW_LIST_FORMULA="git wget"
  run install_git_macos
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
}

@test "install_git_macos: brew present, git not installed - installs via brew" {
  export MOCK_BREW_LIST_FORMULA=""
  run install_git_macos
  [ "$status" -eq 0 ]
  grep -q "brew install git" "${MOCK_CALLS_FILE}"
}

@test "install_git_macos: propagates a failing brew install" {
  export MOCK_BREW_LIST_FORMULA=""
  export MOCK_BREW_INSTALL_EXIT=1
  run install_git_macos
  [ "$status" -eq 1 ]
  [[ "$output" != *"Installed git"* ]]
}

# ── install_zsh_macos ────────────────────────────────────────────────────────

@test "install_zsh_macos: zsh already in brew list" {
  export MOCK_BREW_LIST_FORMULA="zsh wget"
  run install_zsh_macos
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
}

@test "install_zsh_macos: brew present, zsh not installed - installs via brew" {
  export MOCK_BREW_LIST_FORMULA=""
  run install_zsh_macos
  [ "$status" -eq 0 ]
  grep -q "brew install zsh" "${MOCK_CALLS_FILE}"
}

@test "install_zsh_macos: propagates a failing brew install" {
  export MOCK_BREW_LIST_FORMULA=""
  export MOCK_BREW_INSTALL_EXIT=1
  run install_zsh_macos
  [ "$status" -eq 1 ]
  [[ "$output" != *"Installed zsh"* ]]
}

# ── install_bats_macos ───────────────────────────────────────────────────────

# Creates a directory containing a stub `bats` executable that exits 0, and
# prints the directory's path. quiet_which's "already installed" precondition
# must be asserted, not delegated to whatever real bats the host running the
# suite happens to have on PATH (tdd.md pitfall A) — this makes it explicit.
_stub_bats_present() {
  local _dir
  _dir="$(mktemp -d -p "${BATS_TEST_TMPDIR}")"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_dir}/bats"
  chmod +x "${_dir}/bats"
  printf '%s' "${_dir}"
}

@test "install_bats_macos: bats already installed - skips brew" {
  local _stub_dir _saved_path
  _stub_dir="$(_stub_bats_present)"
  _saved_path="${PATH}"
  export PATH="${_stub_dir}:${PATH}"
  run install_bats_macos
  export PATH="${_saved_path}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  refute_grep "brew install bats-core" "${MOCK_CALLS_FILE}"
}

@test "install_bats_macos: brew present, bats absent - installs via brew" {
  export MOCK_WHICH_MISSING=bats
  run install_bats_macos
  [ "$status" -eq 0 ]
  grep -q "brew install bats-core" "${MOCK_CALLS_FILE}"
}

@test "install_bats_macos: brew install failure returns 1 (does not swallow the error)" {
  export MOCK_WHICH_MISSING=bats
  export MOCK_BREW_INSTALL_EXIT=1
  run install_bats_macos
  [ "$status" -eq 1 ]
}

@test "install_bats_macos: brew absent after install_homebrew stub - returns error" {
  local _mocks="${BATS_TEST_DIRNAME}/../mocks"
  local _no_brew="${BATS_TEST_TMPDIR}/no-brew-bin"
  mkdir -p "${_no_brew}"
  for _f in "${_mocks}/"*; do
    [[ "$(basename "${_f}")" == "brew" ]] && continue
    cp "${_f}" "${_no_brew}/$(basename "${_f}")"
  done
  local _saved_path="${PATH}"
  export PATH="${_no_brew}:${_SYS_PATH}"
  export MOCK_WHICH_MISSING=bats
  install_homebrew() { return 0; }
  export -f install_homebrew
  local _rc=0
  local _out
  _out="$(install_bats_macos 2>&1)" || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -eq 1 ]
  [[ "${_out}" == *"Failed to install Homebrew. Cannot install bats."* ]]
}

@test "install_bats_macos: idempotent - installs once, second call finds it already present" {
  export MOCK_WHICH_MISSING=bats # first call: bats missing, installs
  run install_bats_macos
  [ "$status" -eq 0 ]
  unset MOCK_WHICH_MISSING
  local _stub_dir _saved_path
  _stub_dir="$(_stub_bats_present)" # second call: bats now present, skips
  _saved_path="${PATH}"
  export PATH="${_stub_dir}:${PATH}"
  run install_bats_macos
  export PATH="${_saved_path}"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'brew install bats-core' "${MOCK_CALLS_FILE}")" -eq 1 ]
}

# ── install_macos_casks ──────────────────────────────────────────────────────

@test "install_macos_casks: no GUI, no devtools - runs base Brewfile only" {
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  run install_macos_casks
  [ "$status" -eq 0 ]
}

@test "install_macos_casks: with HAS_GUI set - runs gui Brewfile" {
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  export HAS_GUI=1
  run install_macos_casks
  [ "$status" -eq 0 ]
}

@test "install_macos_casks: calls brew trust for all macOS third-party taps" {
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  run install_macos_casks
  [ "$status" -eq 0 ]
  grep -q "brew trust.*getagentseal/codeburn" "${MOCK_CALLS_FILE}"
}

@test "install_macos_casks: trusts every tap the Brewfile needs, and not go-task/tap" {
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  run install_macos_casks
  [ "$status" -eq 0 ]
  _assert_trust_covers_brewfile
}

@test "install_macos_casks: warns when brew trust fails, without failing the install" {
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  export MOCK_BREW_TRUST_EXIT=1
  run install_macos_casks
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"brew trust failed"* ]]
  [[ "$output" == *"Error: mock brew trust failure"* ]]
}

@test "install_macos_casks: refuses on homebrew-core packer, no bundle run" {
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  export MOCK_BREW_LIST_FORMULA="git packer vault"
  run install_macos_casks
  [ "$status" -eq 1 ]
  [[ "$output" == *"homebrew-core packer conflicts with hashicorp/tap/packer: run 'brew uninstall packer consul vault nomad', then re-run"* ]]
  run ! grep -q "^brew bundle" "${MOCK_CALLS_FILE}"
  grep -q "^brew list --formula --full-name" "${MOCK_CALLS_FILE}"
}

@test "install_macos_casks: hashicorp/tap/packer alone does not trip the guard" {
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  export MOCK_BREW_LIST_FORMULA="git hashicorp/tap/packer"
  run install_macos_casks
  [ "$status" -eq 0 ]
  grep -q "^brew bundle" "${MOCK_CALLS_FILE}"
}

@test "install_macos_casks: brew trust names hashicorp/tap" {
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI HAS_DEVTOOLS
  run install_macos_casks
  [ "$status" -eq 0 ]
  grep '^brew trust ' "${MOCK_CALLS_FILE}" | grep -q "hashicorp/tap"
}

@test "update brew trust list in lib/helpers.sh names hashicorp/tap" {
  grep -E '^[[:space:]]*brew trust ' "${REPO_ROOT}/lib/helpers.sh" | grep -q "hashicorp/tap"
}

# ── install_homebrew (xcodebuild license failure) ────────────────────────────

@test "install_homebrew: xcodebuild fails after xcode install - returns 1 with license error" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=1
  export MOCK_XCODE_SELECT_EXIT=0
  export MOCK_XCODEBUILD_EXIT=1
  run install_homebrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed to accept Xcode license"* ]]
}

# The test above cannot distinguish a correct implementation from the one this
# replaced: it fails BOTH xcodebuild calls, so the second command's status is 1
# whether or not the first is ever examined. install_homebrew used to run
# `-license accept` and `-runFirstLaunch` back to back and then test $?, which
# by then held only the second command's status — a license failure followed by
# a successful -runFirstLaunch was reported as success. These two tests fail the
# commands independently, which is the only way to observe that.

@test "install_homebrew: license accept fails but runFirstLaunch succeeds - returns 1" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=1
  export MOCK_XCODE_SELECT_EXIT=0
  export MOCK_XCODEBUILD_LICENSE_EXIT=1
  export MOCK_XCODEBUILD_RUNFIRSTLAUNCH_EXIT=0
  run install_homebrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed to accept Xcode license"* ]]
}

@test "install_homebrew: license accept succeeds but runFirstLaunch fails - returns 1" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=1
  export MOCK_XCODE_SELECT_EXIT=0
  export MOCK_XCODEBUILD_LICENSE_EXIT=0
  export MOCK_XCODEBUILD_RUNFIRSTLAUNCH_EXIT=1
  run install_homebrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed to accept Xcode license"* ]]
}

# ── install_git_macos / install_zsh_macos (no-brew error paths) ──────────────

@test "install_git_macos: brew absent after install_homebrew stub - returns error" {
  local _mocks="${BATS_TEST_DIRNAME}/../mocks"
  local _no_brew="${BATS_TEST_TMPDIR}/no-brew-bin"
  mkdir -p "${_no_brew}"
  for _f in "${_mocks}/"*; do
    [[ "$(basename "${_f}")" == "brew" ]] && continue
    cp "${_f}" "${_no_brew}/$(basename "${_f}")"
  done
  local _saved_path="${PATH}"
  export PATH="${_no_brew}:${_SYS_PATH}"
  install_homebrew() { return 0; }
  export -f install_homebrew
  local _rc=0
  local _out
  _out="$(install_git_macos 2>&1)" || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -eq 1 ]
  [[ "${_out}" == *"Failed to install Homebrew. Cannot install Git."* ]]
}

@test "install_zsh_macos: brew absent after install_homebrew stub - returns error" {
  local _mocks="${BATS_TEST_DIRNAME}/../mocks"
  local _no_brew="${BATS_TEST_TMPDIR}/no-brew-bin"
  mkdir -p "${_no_brew}"
  for _f in "${_mocks}/"*; do
    [[ "$(basename "${_f}")" == "brew" ]] && continue
    cp "${_f}" "${_no_brew}/$(basename "${_f}")"
  done
  local _saved_path="${PATH}"
  export PATH="${_no_brew}:${_SYS_PATH}"
  install_homebrew() { return 0; }
  export -f install_homebrew
  local _rc=0
  local _out
  _out="$(install_zsh_macos 2>&1)" || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -eq 1 ]
  [[ "${_out}" == *"Failed to install Homebrew. Cannot install zsh."* ]]
}

# ── install_macos_packages (no-brew path) ────────────────────────────────────

@test "install_macos_packages: brew absent, install_homebrew fails - returns 1" {
  export BREWFILE_LOC="${BATS_TEST_TMPDIR}/brew"
  export PERSONAL_GITREPOS="${BATS_TEST_TMPDIR}/git-repos/personal"
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile"
  local _mocks="${BATS_TEST_DIRNAME}/../mocks"
  local _no_brew="${BATS_TEST_TMPDIR}/no-brew-bin"
  mkdir -p "${_no_brew}"
  for _f in "${_mocks}/"*; do
    [[ "$(basename "${_f}")" == "brew" ]] && continue
    cp "${_f}" "${_no_brew}/$(basename "${_f}")"
  done
  local _saved_path="${PATH}"
  export PATH="${_no_brew}:${_SYS_PATH}"
  install_homebrew() { return 1; }
  local _rc=0
  install_macos_packages 2>/dev/null || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -eq 1 ]
}

# ── _install_macos_rex ───────────────────────────────────────────────────────
# One harness: every stub appends its argv to REX_CALLS. The codesign stub accepts
# ONLY an argv holding the exact designated requirement; diskutil creates
# <mountpoint>/Rex.app on attach; ditto copies a directory. No real codesign, spctl,
# diskutil, plutil, ditto, download or sudo is reached (every seam points at a stub).

_REX_REQ='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" and identifier "com.superlogical.rex"'

# _rex_stub <name> <body>: writes an executable stub that logs "<name> <argv>".
_rex_stub() {
  {
    printf '#!/bin/bash\nprintf "%s %%s\\n" "$*" >> "${REX_CALLS}"\n' "$1"
    printf '%s\n' "$2"
  } > "${REX_STUBS}/$1"
  chmod +x "${REX_STUBS}/$1"
}

_rex_mac_env() {
  export REX_CALLS="${BATS_TEST_TMPDIR}/rex-calls" REX_STUBS="${BATS_TEST_TMPDIR}/rex-stubs"
  export REX_STUB_REQ="-R=${_REX_REQ}"
  export REX_STUB_DMG_REQ='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"'
  export _REX_APPS_DIR="${BATS_TEST_TMPDIR}/Applications"
  export _REX_TMP_ROOT="${BATS_TEST_TMPDIR}/rex-tmp"
  mkdir -p "${_REX_APPS_DIR}" "${_REX_TMP_ROOT}" "${REX_STUBS}"
  : > "${REX_CALLS}"
  : >> "${MOCK_CALLS_FILE}"
  _rex_stub curl 'out=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "${REX_STUB_CURL_FAIL:-}" ] && exit 22
printf dmg > "$out"
[ -n "${REX_STUB_MKDIR_BLOCK:-}" ] && printf x > "$(dirname "$out")/mnt"
exit 0'
  # diskutil: attach needs an existing mountpoint (rc 64 like macOS 13) and leaves a .mounted marker;
  # info <path> is rc 0 only while <path>/.mounted exists; info -plist <path> echoes PATH=<path> for plutil.
  # REX_STUB_EJECT_FAIL: first = only the first eject fails, all = every eject fails.
  _rex_stub diskutil 'case "$1 $2" in
"image attach")
  prev=""; for a in "$@"; do [ "$prev" = "-mountPoint" ] && mnt="$a"; prev="$a"; done
  [ -d "$mnt" ] || exit 64
  [ -n "${REX_STUB_ATTACH_FAIL:-}" ] && exit 1
  printf "%s" "$mnt" > "${REX_CALLS}.mnt"
  : > "$mnt/.mounted"
  [ -n "${REX_STUB_EMPTY_IMAGE:-}" ] && exit 0
  mkdir -p "$mnt/Rex.app/Contents"; printf x > "$mnt/Rex.app/Contents/Info"; exit 0 ;;
esac
case "$1" in
info)
  if [ "$2" = "-plist" ]; then printf "PATH=%s\n" "$3"; exit 0; fi
  [ -n "${REX_STUB_INFO_UNMOUNTED:-}" ] && exit 1
  [ -e "$2/.mounted" ] || exit 1; exit 0 ;;
eject)
  c="${REX_CALLS}.eject"; n=$(( $(cat "$c" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$c"
  [ "${REX_STUB_EJECT_FAIL:-}" = all ] && exit 1
  [ "${REX_STUB_EJECT_FAIL:-}" = first ] && [ "$n" -eq 1 ] && exit 1
  mnt="$(cat "${REX_CALLS}.mnt")"; rm -rf "$mnt/.mounted" "$mnt/Rex.app"; exit 0 ;;
esac
exit 0'
  # plutil -extract <key> raw -: answers from the PATH=<x> line diskutil -plist printed
  _rex_stub plutil 'in="$(cat)"
case "$in" in
PATH=/dev/*) [ "$2" = BusProtocol ] || exit 1; printf "%s\n" "${REX_STUB_BUS-Disk Image}" ;;
PATH=*) [ "$2" = ParentWholeDisk ] || exit 1; printf "%s\n" "${REX_STUB_DISK-disk9}" ;;
*) exit 1 ;;
esac'
  # reject-call knobs: REX_STUB_CODESIGN_REJECT_CALL / REX_STUB_SPCTL_REJECT_CALL = 1-based call number
  # dmg calls (last argv ends .dmg) are checked against REX_STUB_DMG_REQ and never counted, so the
  # REJECT_CALL counters number the app calls only; REX_STUB_DMG_* knobs fail the dmg calls.
  _rex_stub codesign 'last=""; for a in "$@"; do last="$a"; done
if [ "${last%.dmg}" != "$last" ]; then
  [ -n "${REX_STUB_DMG_CODESIGN_FAIL:-}" ] && exit 1
  found=1; for a in "$@"; do [ "$a" = "-R=${REX_STUB_DMG_REQ}" ] && found=0; done
  [ "$found" -eq 0 ] || exit 1
  exit 0
fi
c="${REX_CALLS}.codesign"; n=$(( $(cat "$c" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$c"
found=1; for a in "$@"; do [ "$a" = "$REX_STUB_REQ" ] && found=0; done
[ "$found" -eq 0 ] || exit 1
[ "${REX_STUB_CODESIGN_REJECT_CALL:-0}" = "$n" ] && exit 1
exit 0'
  _rex_stub spctl 'last=""; for a in "$@"; do last="$a"; done
if [ "${last%.dmg}" != "$last" ]; then
  [ -n "${REX_STUB_DMG_SPCTL_FAIL:-}" ] && exit 1
  [ "$1 $2 $3 $4 $5" = "-a -t open --context context:primary-signature" ] || exit 1
  exit 0
fi
c="${REX_CALLS}.spctl"; n=$(( $(cat "$c" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$c"
[ "$1 $2 $3" = "-a -t exec" ] || exit 1
[ "${REX_STUB_SPCTL_REJECT_CALL:-0}" = "$n" ] && exit 1
exit 0'
  _rex_stub sw_vers 'printf "%s\n" "${REX_STUB_OS-27.2.1}"'
  _rex_stub ditto 'src="$1"; dst="$2"
[ -e "$dst/stale" ] && echo STALE_PRESENT >> "${REX_CALLS}"
mkdir -p "$dst"; cp -R "$src/." "$dst/"
[ -n "${REX_STUB_DITTO_FAIL:-}" ] && exit 1
[ -n "${REX_STUB_DITTO_CONCURRENT:-}" ] && mkdir -p "$(dirname "$dst")/Rex.app"
exit 0'
  export _REX_CURL_BIN="${REX_STUBS}/curl" _REX_DISKUTIL_BIN="${REX_STUBS}/diskutil" _REX_PLUTIL_BIN="${REX_STUBS}/plutil"
  export _REX_CODESIGN_BIN="${REX_STUBS}/codesign" _REX_SPCTL_BIN="${REX_STUBS}/spctl"
  export _REX_DITTO_BIN="${REX_STUBS}/ditto" _REX_SW_VERS_BIN="${REX_STUBS}/sw_vers"
  export _REX_DMG_URL="https://rex-dmg.invalid/latest.dmg"
}

# A failed install leaves no Rex.app, no staging copy and no temp dir, and unmounted.
_assert_rex_failed_clean() {
  [ "$status" -eq 1 ]
  [ ! -e "${_REX_APPS_DIR}/Rex.app" ]
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
  grep -q '^diskutil info ' "${REX_CALLS}"
}

@test "_install_macos_rex: Rex.app present - rc 0, nothing called, bundle untouched" {
  _rex_mac_env
  mkdir -p "${_REX_APPS_DIR}/Rex.app"
  touch -t 202001010000 "${_REX_APPS_DIR}/Rex.app"
  touch "${BATS_TEST_TMPDIR}/ref"
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [ ! -s "${REX_CALLS}" ]
  [ ! "${_REX_APPS_DIR}/Rex.app" -nt "${BATS_TEST_TMPDIR}/ref" ]
}

@test "_install_macos_rex: accepting stubs - installs Rex.app, verifies image and staged copy, cleans up" {
  _rex_mac_env
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [ -f "${_REX_APPS_DIR}/Rex.app/Contents/Info" ]
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
  grep -q '^curl .*--connect-timeout 30 --max-time 900 .*https://rex-dmg.invalid/latest.dmg$' "${REX_CALLS}"
  grep -q '^curl --proto =https --proto-redir =https ' "${REX_CALLS}"
  local _mnt
  _mnt="$(cat "${REX_CALLS}.mnt")"
  grep -qx "diskutil image attach -readOnly -nobrowse -mountPoint ${_mnt} .*/Rex.dmg" "${REX_CALLS}"
  grep -qx 'diskutil eject /dev/disk9' "${REX_CALLS}"
  run ! grep -q 'unmountDisk' "${REX_CALLS}"
  [ "$(grep -c '^codesign ' "${REX_CALLS}")" -eq 3 ]
  [ "$(grep -c '^spctl ' "${REX_CALLS}")" -eq 3 ]
  grep '^codesign ' "${REX_CALLS}" | sed -n 2p | grep -q '/mnt/Rex.app$'
  grep '^codesign ' "${REX_CALLS}" | sed -n 3p | grep -q '/Applications/.Rex.app.dotfiles-staging$'
  grep '^spctl ' "${REX_CALLS}" | sed -n 3p | grep -q '^spctl -a -t exec .*/Applications/.Rex.app.dotfiles-staging$'
}

@test "_install_macos_rex: success path verifies the dmg with codesign then spctl before diskutil image attach" {
  _rex_mac_env
  run _install_macos_rex
  [ "$status" -eq 0 ]
  local _cs _sp _at
  _cs="$(grep -n '^codesign --verify --strict -R=anchor apple generic and certificate leaf\[subject.OU\] = "AG92C3PT77" .*/Rex.dmg$' "${REX_CALLS}" | head -1 | cut -d: -f1)"
  _sp="$(grep -n '^spctl -a -t open --context context:primary-signature .*/Rex.dmg$' "${REX_CALLS}" | head -1 | cut -d: -f1)"
  _at="$(grep -n '^diskutil image attach ' "${REX_CALLS}" | head -1 | cut -d: -f1)"
  [ -n "${_cs}" ] && [ -n "${_sp}" ] && [ -n "${_at}" ]
  [ "${_cs}" -lt "${_sp}" ]
  [ "${_sp}" -lt "${_at}" ]
}

@test "_install_macos_rex: dmg codesign fails - exact warning, no spctl, no attach, rc 1" {
  _rex_mac_env
  export REX_STUB_DMG_CODESIGN_FAIL=1
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"rex: code signature check failed for the disk image; nothing installed"* ]]
  grep -q '^codesign --verify --strict -R=anchor apple generic and certificate leaf\[subject.OU\] = "AG92C3PT77" .*/Rex.dmg$' "${REX_CALLS}"
  run ! grep -q '^spctl ' "${REX_CALLS}"
  run ! grep -q '^diskutil image attach ' "${REX_CALLS}"
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "_install_macos_rex: dmg spctl fails - exact warning, dmg codesign ran, no attach, rc 1" {
  _rex_mac_env
  export REX_STUB_DMG_SPCTL_FAIL=1
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"rex: notarization check (spctl) failed for the disk image; nothing installed"* ]]
  grep -q '^codesign .*/Rex.dmg$' "${REX_CALLS}"
  grep -q '^spctl .*/Rex.dmg$' "${REX_CALLS}"
  run ! grep -q '^diskutil image attach ' "${REX_CALLS}"
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "_install_macos_rex: macOS below 15 - info line, rc 0, no download" {
  _rex_mac_env
  export REX_STUB_OS=13.7.8
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [[ "$output" == *"[INFO]"*"rex: Rex needs macOS 15.0 or later and this Mac runs 13.7.8; not installed"* ]]
  run ! grep -q '^curl ' "${REX_CALLS}"
  run ! grep -qv '^sw_vers ' "${REX_CALLS}"
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "_install_macos_rex: macOS 14.7.1 - info line, rc 0, no download" {
  _rex_mac_env
  export REX_STUB_OS=14.7.1
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [[ "$output" == *"[INFO]"*"rex: Rex needs macOS 15.0 or later and this Mac runs 14.7.1; not installed"* ]]
  run ! grep -q '^curl ' "${REX_CALLS}"
}

@test "_install_macos_rex: macOS 15.0, 15 and 015.1 meet the floor - rc 0, downloads" {
  local _v
  for _v in 15.0 15 015.1; do
    _rex_mac_env
    : > "${REX_CALLS}"
    rm -rf "${_REX_APPS_DIR}/Rex.app"
    export REX_STUB_OS="${_v}"
    run _install_macos_rex
    [ "$status" -eq 0 ] || { echo "version ${_v}: rc ${status}"; return 1; }
    grep -q '^curl ' "${REX_CALLS}" || { echo "version ${_v}: no download"; return 1; }
  done
}

@test "_install_macos_rex: empty macOS version - unreadable warning with empty quotes, rc 1, no download" {
  _rex_mac_env
  export REX_STUB_OS=
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"*"rex: could not read the macOS version (''); nothing installed"* ]]
  run ! grep -q '^curl ' "${REX_CALLS}"
}

@test "_install_macos_rex: unreadable macOS version - warning, rc 1, no download" {
  _rex_mac_env
  export REX_STUB_OS=garbage
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"*"rex: could not read the macOS version ('garbage'); nothing installed"* ]]
  run ! grep -q '^curl ' "${REX_CALLS}"
}

@test "_install_macos_rex: guard - Rex.app present on macOS 13.7.8, rc 0, sw_vers never read" {
  _rex_mac_env
  export REX_STUB_OS=13.7.8
  mkdir -p "${_REX_APPS_DIR}/Rex.app"
  run _install_macos_rex
  [ "$status" -eq 0 ]
  run ! grep -q '^sw_vers ' "${REX_CALLS}"
}

@test "_install_macos_rex: a failed move of the staged copy fails clean and named" {
  _rex_mac_env
  export MOCK_MV_FAIL_ARGS=".Rex.app.dotfiles-staging"
  run _install_macos_rex
  _assert_rex_failed_clean
  [[ "$output" == *"could not move the staged copy"* ]]
}

@test "_install_macos_rex: a temp dir failure returns 1, names it and calls nothing but sw_vers" {
  _rex_mac_env
  export _REX_TMP_ROOT="${BATS_TEST_TMPDIR}/no-such-rex-tmp"
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"rex: could not create a temp dir under ${_REX_TMP_ROOT}"* ]]
  # the macOS version read precedes these checks; nothing else may be called
  run ! grep -qv '^sw_vers ' "${REX_CALLS}"
}

@test "_install_macos_rex: a dangling Rex.app symlink counts as present - rc 0, nothing called" {
  _rex_mac_env
  ln -s /nonexistent "${_REX_APPS_DIR}/Rex.app"
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [ ! -s "${REX_CALLS}" ]
}

@test "_install_macos_rex: codesign rejects the image - nothing installed, spctl and ditto never called" {
  _rex_mac_env
  export REX_STUB_CODESIGN_REJECT_CALL=1
  run _install_macos_rex
  _assert_rex_failed_clean
  grep -q '^codesign ' "${REX_CALLS}"
  [[ "$output" == *"rex: code signature check failed for the disk image's Rex.app; nothing installed"* ]]
  run ! grep -q '^ditto ' "${REX_CALLS}"
}

@test "_install_macos_rex: a wrong team ID in the requirement is rejected by the stub" {
  _rex_mac_env
  export REX_STUB_REQ="-R=${_REX_REQ/AG92C3PT77/AG92C3PT78}"
  run _install_macos_rex
  _assert_rex_failed_clean
}

@test "_install_macos_rex: spctl rejects the image - nothing installed, ditto never called" {
  _rex_mac_env
  export REX_STUB_SPCTL_REJECT_CALL=1
  run _install_macos_rex
  _assert_rex_failed_clean
  [[ "$output" == *"rex: notarization check (spctl) failed for the disk image's Rex.app; nothing installed"* ]]
  grep -q '^spctl ' "${REX_CALLS}"
  run ! grep -q '^ditto ' "${REX_CALLS}"
}

@test "_install_macos_rex: staged copy fails codesign re-verify - staging removed, no Rex.app" {
  _rex_mac_env
  export REX_STUB_CODESIGN_REJECT_CALL=2
  run _install_macos_rex
  _assert_rex_failed_clean
  [[ "$output" == *"rex: code signature check failed for the staged copy"* ]]
  grep -q '^ditto ' "${REX_CALLS}"
  [ "$(grep -c '^codesign ' "${REX_CALLS}")" -eq 3 ]
}

@test "_install_macos_rex: staged copy fails spctl re-verify - staging removed, no Rex.app" {
  _rex_mac_env
  export REX_STUB_SPCTL_REJECT_CALL=2
  run _install_macos_rex
  _assert_rex_failed_clean
  [[ "$output" == *"rex: notarization check (spctl) failed for the staged copy"* ]]
  [ "$(grep -c '^spctl ' "${REX_CALLS}")" -eq 3 ]
}

@test "_install_macos_rex: download failure fails clean and named" {
  _rex_mac_env
  export REX_STUB_CURL_FAIL=1
  run _install_macos_rex
  [[ "$output" == *"rex: download failed"* ]]
  _assert_rex_failed_clean
}

@test "_install_macos_rex: mount failure fails clean and named" {
  _rex_mac_env
  export REX_STUB_ATTACH_FAIL=1
  run _install_macos_rex
  [[ "$output" == *"rex: could not mount the disk image"* ]]
  _assert_rex_failed_clean
}

@test "_install_macos_rex: an image without Rex.app fails clean and named, detached" {
  _rex_mac_env
  export REX_STUB_EMPTY_IMAGE=1
  run _install_macos_rex
  [[ "$output" == *"the disk image holds no Rex.app"* ]]
  _assert_rex_failed_clean
}

@test "_install_macos_rex: ditto failure fails clean and named" {
  _rex_mac_env
  export REX_STUB_DITTO_FAIL=1
  run _install_macos_rex
  [[ "$output" == *"rex: copy into"* ]]
  _assert_rex_failed_clean
}

@test "_install_macos_rex: mkdir of the mountpoint fails - named warning, no attach, rc 1, foreign file at the mountpoint left alone" {
  _rex_mac_env
  export REX_STUB_MKDIR_BLOCK=1
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"*"rex: could not create the mount point ${_REX_TMP_ROOT}/rex-app."*"/mnt; nothing installed"* ]]
  # the blocking file is not ours to delete: rmdir refuses it, so the dir stays with a warning
  [[ "$output" == *"rex: could not remove ${_REX_TMP_ROOT}/rex-app."* ]]
  run ! grep -q '^diskutil image attach ' "${REX_CALLS}"
  run ! grep -qE '^(diskutil eject|diskutil unmountDisk) ' "${REX_CALLS}"
  local _f
  for _f in "${_REX_TMP_ROOT}"/rex-app.*/mnt; do [ -f "${_f}" ]; done
}

@test "_install_macos_rex: info reports nothing mounted but the mountpoint holds a file - file survives, warns, dir kept" {
  _rex_mac_env
  export REX_STUB_INFO_UNMOUNTED=1
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"rex: could not remove ${_REX_TMP_ROOT}/rex-app."*"; left it in place"* ]]
  [ -f "$(cat "${REX_CALLS}.mnt")/Rex.app/Contents/Info" ]
  [ -d "$(dirname "$(cat "${REX_CALLS}.mnt")")" ]
  run ! grep -qE '^diskutil (eject|unmountDisk) ' "${REX_CALLS}"
}

@test "_install_macos_rex: attach fails - info checked, no eject, temp dir removed" {
  _rex_mac_env
  export REX_STUB_ATTACH_FAIL=1
  run _install_macos_rex
  [ "$status" -eq 1 ]
  grep -qE '^diskutil info [^ ]+/mnt$' "${REX_CALLS}"
  run ! grep -qE '^diskutil (eject|unmountDisk) ' "${REX_CALLS}"
  run ! grep -q '^plutil ' "${REX_CALLS}"
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "_install_macos_rex: a busy eject is retried after unmountDisk force, in that order" {
  _rex_mac_env
  export REX_STUB_EJECT_FAIL=first
  run _install_macos_rex
  [ "$status" -eq 0 ]
  local _calls
  _calls="$(grep -E '^diskutil (eject|unmountDisk) ' "${REX_CALLS}")"
  [ "${_calls}" = "diskutil eject /dev/disk9
diskutil unmountDisk force /dev/disk9
diskutil eject /dev/disk9" ]
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
}

@test "_install_macos_rex: a mount that survives eject and force is never removed through; warns naming the device, rc unchanged" {
  _rex_mac_env
  export REX_STUB_EJECT_FAIL=all
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [ -f "${_REX_APPS_DIR}/Rex.app/Contents/Info" ]
  [[ "$output" == *"[WARN]"*"rex: could not detach the disk image /dev/disk9; left it and ${_REX_TMP_ROOT}/rex-app."*" in place (run: diskutil unmountDisk force /dev/disk9 && diskutil eject /dev/disk9)"* ]]
  [ -f "$(cat "${REX_CALLS}.mnt")/Rex.app/Contents/Info" ]
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
}

@test "_install_macos_rex: a failing step with a stuck mount keeps rc 1, removes staging, leaves the mount" {
  _rex_mac_env
  export REX_STUB_EJECT_FAIL=all REX_STUB_CODESIGN_REJECT_CALL=2
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [ ! -e "${_REX_APPS_DIR}/Rex.app" ]
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
  [ -f "$(cat "${REX_CALLS}.mnt")/Rex.app/Contents/Info" ]
}

@test "_install_macos_rex: a mount whose disk cannot be identified gets no eject, a named warning, and is kept" {
  local _case
  for _case in "REX_STUB_BUS=PCI-Express" "REX_STUB_DISK=" "REX_STUB_DISK=disk9s1"; do
    _rex_mac_env
    : > "${REX_CALLS}"
    rm -rf "${_REX_TMP_ROOT:?}"/* "${_REX_APPS_DIR}/Rex.app"
    rm -f "${REX_CALLS}".*
    export "${_case%%=*}=${_case#*=}"
    run _install_macos_rex
    unset REX_STUB_BUS REX_STUB_DISK
    [ "$status" -eq 0 ] || { echo "${_case}: rc ${status}"; return 1; }
    [[ "$output" == *"[WARN]"*"rex: ${_REX_TMP_ROOT}/rex-app."*"/mnt is still mounted and is not a disk image this run can identify; left it and ${_REX_TMP_ROOT}/rex-app."*" in place"* ]] || { echo "${_case}: no warning: ${output}"; return 1; }
    if grep -qE '^diskutil (eject|unmountDisk) ' "${REX_CALLS}"; then echo "${_case}: eject ran"; return 1; fi
    [ -n "$(ls -A "${_REX_TMP_ROOT}")" ] || { echo "${_case}: temp dir removed"; return 1; }
  done
}

@test "_install_macos_rex: a leftover staging dir is removed before ditto (BSD ditto merges)" {
  _rex_mac_env
  mkdir -p "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging"
  touch "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging/stale"
  run _install_macos_rex
  [ "$status" -eq 0 ]
  run ! grep -q 'STALE_PRESENT' "${REX_CALLS}"
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
  [ ! -e "${_REX_APPS_DIR}/Rex.app/stale" ]
}

@test "_install_macos_rex: Rex.app appearing during the copy is kept, never nested into, rc 0" {
  _rex_mac_env
  export REX_STUB_DITTO_CONCURRENT=1
  run _install_macos_rex
  [ "$status" -eq 0 ]
  [ -d "${_REX_APPS_DIR}/Rex.app" ]
  [ ! -e "${_REX_APPS_DIR}/Rex.app/.Rex.app.dotfiles-staging" ]
  [ ! -e "${_REX_APPS_DIR}/.Rex.app.dotfiles-staging" ]
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "_install_macos_rex: non-writable Applications dir - warns with the reason, rc 1, no sudo, nothing called but sw_vers" {
  _rex_mac_env
  chmod 555 "${_REX_APPS_DIR}"
  run _install_macos_rex
  chmod 755 "${_REX_APPS_DIR}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"*"not writable"* ]]
  run ! grep -q '^sudo' "${MOCK_CALLS_FILE}"
  # the macOS version read precedes these checks; nothing else may be called
  run ! grep -qv '^sw_vers ' "${REX_CALLS}"
}

@test "_install_macos_rex: missing Applications dir - warns, rc 1, nothing called but sw_vers" {
  _rex_mac_env
  rmdir "${_REX_APPS_DIR}"
  run _install_macos_rex
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"*"not writable"* ]]
  # the macOS version read precedes these checks; nothing else may be called
  run ! grep -qv '^sw_vers ' "${REX_CALLS}"
}

_rex_casks_fixture() {
  export DOTFILES="dotfiles"
  mkdir -p "${BREWFILE_LOC}" "${PERSONAL_GITREPOS}/${DOTFILES}"
  touch "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools"
  ln -sf "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" "${BREWFILE_LOC}/Brewfile"
  unset HAS_GUI
}

@test "install_macos_casks: runs _install_macos_rex first, before any brew call, when HAS_DEVTOOLS is set" {
  _rex_casks_fixture
  export HAS_DEVTOOLS=1
  : > "${MOCK_CALLS_FILE}"
  _install_macos_rex() { echo "REX_RAN" >> "${MOCK_CALLS_FILE}"; }
  run install_macos_casks
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "${MOCK_CALLS_FILE}")" = "REX_RAN" ]
  grep -q '^brew bundle' "${MOCK_CALLS_FILE}"
}

@test "install_macos_casks: does not run _install_macos_rex without HAS_DEVTOOLS" {
  _rex_casks_fixture
  unset HAS_DEVTOOLS
  : > "${MOCK_CALLS_FILE}"
  _install_macos_rex() { echo "REX_RAN" >> "${MOCK_CALLS_FILE}"; }
  run install_macos_casks
  [ "$status" -eq 0 ]
  run ! grep -q 'REX_RAN' "${MOCK_CALLS_FILE}"
}

@test "install_macos_casks: a failing _install_macos_rex warns and leaves the status unchanged" {
  _rex_casks_fixture
  export HAS_DEVTOOLS=1
  _install_macos_rex() { return 1; }
  run install_macos_casks
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"rex: install failed"* ]]
  grep -q '^brew bundle' "${MOCK_CALLS_FILE}"
}

# ── _install_macos_tflint ────────────────────────────────────────────────────

# Recording stub of the shared installer: one line per call, args joined by "|".
_tflint_stub_installer() {
  : > "${MOCK_CALLS_FILE}"
  _install_pinned_release_binary() { printf 'PINNED|%s\n' "$(IFS='|'; echo "$*")" >> "${MOCK_CALLS_FILE}"; return "${STUB_INSTALL_RC:-0}"; }
  brew_formula_installed() { return "${STUB_KEG_RC:-1}"; }
}

@test "_install_macos_tflint: arm64 installs the darwin_arm64 zip with the ARM64 pin" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=arm64
  unset _TFLINT_URL _TFLINT_SHA256
  run _install_macos_tflint
  [ "$status" -eq 0 ]
  [ "$(cat "${MOCK_CALLS_FILE}")" = "PINNED|tflint|${TFLINT_VER}|https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VER}/tflint_darwin_arm64.zip|${TFLINT_SHA256_DARWIN_ARM64}|zip|^TFLint version ${TFLINT_VER//./\\.}\$" ]
}

@test "_install_macos_tflint: x86_64 installs the darwin_amd64 zip with the AMD64 pin" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=x86_64
  unset _TFLINT_URL _TFLINT_SHA256
  run _install_macos_tflint
  [ "$status" -eq 0 ]
  [ "$(cat "${MOCK_CALLS_FILE}")" = "PINNED|tflint|${TFLINT_VER}|https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VER}/tflint_darwin_amd64.zip|${TFLINT_SHA256_DARWIN_AMD64}|zip|^TFLint version ${TFLINT_VER//./\\.}\$" ]
}

@test "_install_macos_tflint: an unknown arch warns naming it and installs nothing" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=riscv64
  run _install_macos_tflint
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"riscv64"* ]]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "_install_macos_tflint: without HAS_DEVTOOLS nothing is called" {
  _tflint_stub_installer
  unset HAS_DEVTOOLS
  export _UNAME_M=arm64
  run _install_macos_tflint
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "_install_macos_tflint: an orphaned homebrew keg warns with the uninstall command" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=arm64 STUB_KEG_RC=0
  run _install_macos_tflint
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"brew uninstall tflint"* ]]
}

@test "_install_macos_tflint: no keg means no uninstall warning" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=arm64 STUB_KEG_RC=1
  run _install_macos_tflint
  [ "$status" -eq 0 ]
  [[ "$output" != *"brew uninstall tflint"* ]]
}

@test "_install_macos_tflint: installer failure rc is returned and the keg warning still fires" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=arm64 STUB_KEG_RC=0 STUB_INSTALL_RC=1
  run _install_macos_tflint
  [ "$status" -eq 1 ]
  [[ "$output" == *"brew uninstall tflint"* ]]
}

# End to end through the REAL installer: real zip, real sha256, no mocked sha256sum.
_tflint_real_fixture() {
  local _dir="${BATS_TEST_TMPDIR}/tflint-payload"
  mkdir -p "${_dir}" "${BATS_TEST_TMPDIR}/tflint-bin" "${BATS_TEST_TMPDIR}/tflint-tmp" "${BATS_TEST_TMPDIR}/tflint-shim"
  printf '#!/usr/bin/env bash\nprintf "TFLint version %s\\n"\n' "${TFLINT_VER}" > "${_dir}/tflint"
  chmod +x "${_dir}/tflint"
  (cd "${_dir}" && zip -q "${BATS_TEST_TMPDIR}/tflint.zip" tflint)
  cat > "${BATS_TEST_TMPDIR}/tflint-shim/curl" << SHIM
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
  if [[ "\$1" == "-o" ]]; then out="\$2"; shift 2; continue; fi
  shift
done
cp "${BATS_TEST_TMPDIR}/tflint.zip" "\${out}"
SHIM
  chmod +x "${BATS_TEST_TMPDIR}/tflint-shim/curl"
  # load_mocks shadows unzip with a recorder; the shim dir leads PATH with the real one.
  ln -s "$(PATH="/usr/bin:/bin" command -v unzip)" "${BATS_TEST_TMPDIR}/tflint-shim/unzip"
  export HAS_DEVTOOLS=1 _UNAME_M=arm64
  export _TFLINT_URL="https://example.invalid/tflint.zip"
  export _RELEASE_BIN_DIR="${BATS_TEST_TMPDIR}/tflint-bin" _RELEASE_TMP_ROOT="${BATS_TEST_TMPDIR}/tflint-tmp"
  brew_formula_installed() { return 1; }
}

@test "_install_macos_tflint: real installer lands an executable tflint for a matching sha256" {
  _tflint_real_fixture
  _TFLINT_SHA256="$(sha256sum "${BATS_TEST_TMPDIR}/tflint.zip" | awk '{print $1}')"
  export _TFLINT_SHA256
  PATH="${BATS_TEST_TMPDIR}/tflint-shim:${PATH}" run _install_macos_tflint
  [ "$status" -eq 0 ]
  [ -x "${_RELEASE_BIN_DIR}/tflint" ]
}

@test "_install_macos_tflint: real installer installs nothing for a wrong sha256" {
  _tflint_real_fixture
  export _TFLINT_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
  PATH="${BATS_TEST_TMPDIR}/tflint-shim:${PATH}" run _install_macos_tflint
  [ "$status" -ne 0 ]
  [[ "$output" == *"sha256 mismatch"* ]]
  [ ! -e "${_RELEASE_BIN_DIR}/tflint" ]
}

@test "constants: darwin tflint pins are 64 lowercase hex and equal the v0.64.0 release digests" {
  [[ ${TFLINT_SHA256_DARWIN_ARM64} =~ ^[0-9a-f]{64}$ ]]
  [[ ${TFLINT_SHA256_DARWIN_AMD64} =~ ^[0-9a-f]{64}$ ]]
  [ "${TFLINT_SHA256_DARWIN_ARM64}" = "2496e9cb3d24992d553b45e7c87a0fdc9449ca975233876247a9bfeda857e6c0" ]
  [ "${TFLINT_SHA256_DARWIN_AMD64}" = "0f3a9fd17526014646a2dfc3f9122f7b4161abe3d6b0f0f03f9014483ddf4d19" ]
}

@test "install_macos_casks: runs _install_macos_tflint after rex when HAS_DEVTOOLS is set" {
  _rex_casks_fixture
  export HAS_DEVTOOLS=1
  : > "${MOCK_CALLS_FILE}"
  _install_macos_rex() { echo "REX_RAN" >> "${MOCK_CALLS_FILE}"; }
  _install_macos_tflint() { echo "TFLINT_RAN" >> "${MOCK_CALLS_FILE}"; }
  run install_macos_casks
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "${MOCK_CALLS_FILE}")" = "REX_RAN" ]
  [ "$(sed -n 2p "${MOCK_CALLS_FILE}")" = "TFLINT_RAN" ]
}

@test "install_macos_casks: does not run _install_macos_tflint without HAS_DEVTOOLS" {
  _rex_casks_fixture
  unset HAS_DEVTOOLS
  : > "${MOCK_CALLS_FILE}"
  _install_macos_tflint() { echo "TFLINT_RAN" >> "${MOCK_CALLS_FILE}"; }
  run install_macos_casks
  [ "$status" -eq 0 ]
  run ! grep -q 'TFLINT_RAN' "${MOCK_CALLS_FILE}"
}

@test "install_macos_casks: a failing _install_macos_tflint warns and leaves the status unchanged" {
  _rex_casks_fixture
  export HAS_DEVTOOLS=1
  _install_macos_rex() { return 0; }
  _install_macos_tflint() { return 1; }
  run install_macos_casks
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"tflint: install failed"* ]]
  grep -q '^brew bundle' "${MOCK_CALLS_FILE}"
}

@test "_install_macos_tflint: _TFLINT_SHA256 is ignored outside bats, the pinned digest is passed" {
  _tflint_stub_installer
  export HAS_DEVTOOLS=1 _UNAME_M=arm64 _TFLINT_SHA256="override-sha-tflint"
  BATS_TEST_TMPDIR='' run _install_macos_tflint
  [ "$status" -eq 0 ]
  grep -qF "|${TFLINT_SHA256_DARWIN_ARM64}|zip|" "${MOCK_CALLS_FILE}"
  refute_grep "override-sha-tflint" "${MOCK_CALLS_FILE}"
}
