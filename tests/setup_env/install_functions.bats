#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export MOCK_ID_U=1000
  # The Go install writes under these; unset it would reach the real /usr/local.
  export _GO_INSTALL_ROOT="${BATS_TEST_TMPDIR}/go-root"
  export _DL_STAMP_DIR="${BATS_TEST_TMPDIR}/stamps"
  export _DL_TMP_ROOT="${BATS_TEST_TMPDIR}/dl-tmp"
  mkdir -p "${_GO_INSTALL_ROOT}" "${_DL_TMP_ROOT}"
}

teardown() {
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# ── install_git ──────────────────────────────────────────────────────────────

# macOS tests require both MOCK_UNAME_S=Darwin (for the uname -s branch) and
# MACOS=1 (for the inner [[ -n ${MACOS} ]] guard that calls brew_install_formula).
@test "install_git on macOS skips when git is already in brew list" {
  export MOCK_UNAME_S=Darwin
  export MACOS=1
  export MOCK_BREW_LIST_FORMULA="git"
  run install_git
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  ! grep -q "brew install" "${MOCK_CALLS_FILE}"
}

@test "install_git on macOS calls brew install when git is absent" {
  export MOCK_UNAME_S=Darwin
  export MACOS=1
  export MOCK_BREW_LIST_FORMULA=""
  run install_git
  [ "$status" -eq 0 ]
  grep -q "brew install git" "${MOCK_CALLS_FILE}"
}

@test "install_git on Ubuntu calls apt install" {
  export MOCK_UNAME_S=Linux
  export LINUX=1
  unset MACOS
  export MOCK_AWK_OS_NAME="Ubuntu"
  run install_git
  [ "$status" -eq 0 ]
  grep -q "apt install git" "${MOCK_CALLS_FILE}"
}

# ── install_zsh ──────────────────────────────────────────────────────────────

# macOS tests require both MOCK_UNAME_S=Darwin (for the uname -s branch) and
# MACOS=1 (for the inner [[ -n ${MACOS} ]] guard that calls brew_install_formula).
@test "install_zsh on macOS skips when zsh is already in brew list" {
  export MOCK_UNAME_S=Darwin
  export MACOS=1
  export MOCK_BREW_LIST_FORMULA="zsh"
  run install_zsh
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  ! grep -q "brew install" "${MOCK_CALLS_FILE}"
}

@test "install_zsh on macOS calls brew install when zsh is absent" {
  export MOCK_UNAME_S=Darwin
  export MACOS=1
  export MOCK_BREW_LIST_FORMULA=""
  run install_zsh
  [ "$status" -eq 0 ]
  grep -q "brew install zsh" "${MOCK_CALLS_FILE}"
}

@test "install_zsh on Ubuntu calls apt install" {
  export MOCK_UNAME_S=Linux
  export LINUX=1
  unset MACOS
  export MOCK_AWK_OS_NAME="Ubuntu"
  run install_zsh
  [ "$status" -eq 0 ]
  grep -q "apt install zsh zsh-doc" "${MOCK_CALLS_FILE}"
}

# ── install_rosetta ──────────────────────────────────────────────────────────

@test "install_rosetta does nothing on macOS older than 11" {
  export MOCK_SW_VERS_PRODUCTVERSION="10.15.7"
  run install_rosetta
  [ "$status" -eq 0 ]
  [[ "$output" == *"No need to install Rosetta"* ]]
  ! grep -q "softwareupdate" "${MOCK_CALLS_FILE}"
}

@test "install_rosetta skips when processor is Intel" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Intel(R) Core(TM) i9-9880H CPU @ 2.30GHz"
  run install_rosetta
  [ "$status" -eq 0 ]
  [[ "$output" == *"No need to install Rosetta"* ]]
  ! grep -q "softwareupdate" "${MOCK_CALLS_FILE}"
}

@test "install_rosetta skips when oahd process is already running" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=0
  run install_rosetta
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  ! grep -q "softwareupdate --install-rosetta" "${MOCK_CALLS_FILE}"
}

@test "install_rosetta installs Rosetta on Apple Silicon when oahd is absent" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=1
  export MOCK_SOFTWAREUPDATE_EXIT=0
  run install_rosetta
  [ "$status" -eq 0 ]
  grep -q "softwareupdate --install-rosetta" "${MOCK_CALLS_FILE}"
  [[ "$output" == *"successfully installed"* ]]
}

@test "install_rosetta returns 1 when softwareupdate fails" {
  export MOCK_SW_VERS_PRODUCTVERSION="12.0.0"
  export MOCK_SYSCTL_CPU="Apple M1"
  export MOCK_PGREP_EXIT=1
  export MOCK_SOFTWAREUPDATE_EXIT=1
  run install_rosetta
  [ "$status" -eq 1 ]
  [[ "$output" == *"installation failed"* ]]
}

# ── check_and_install_nala ───────────────────────────────────────────────────

@test "check_and_install_nala does nothing on non-Linux" {
  export MOCK_UNAME_S=Darwin
  unset RESOLUTE
  run check_and_install_nala
  [ "$status" -eq 0 ]
  ! grep -q "dpkg" "${MOCK_CALLS_FILE}"
}

@test "check_and_install_nala does nothing on non-Ubuntu Linux" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Fedora"
  unset RESOLUTE
  run check_and_install_nala
  [ "$status" -eq 0 ]
  ! grep -q "dpkg" "${MOCK_CALLS_FILE}"
}

@test "check_and_install_nala skips install when nala is already installed" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Ubuntu"
  export HOME="${BATS_TEST_TMPDIR}"
  # Simulate nala already installed: make dpkg -l output an 'ii' line.
  export MOCK_DPKG_L_NALA="ii  nala  0.15.0  amd64  Commandline Package Manager"
  unset RESOLUTE
  run check_and_install_nala
  [ "$status" -eq 0 ]
  refute_grep "dpkg --install" "${MOCK_CALLS_FILE}"
  refute_grep "apt install nala" "${MOCK_CALLS_FILE}"
}

@test "check_and_install_nala skips install when nala is held" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Ubuntu"
  export HOME="${BATS_TEST_TMPDIR}"
  # `apt-mark hold nala` lists as 'hi'; it is installed, and apt refuses to
  # reinstall a held package that has a newer candidate.
  export MOCK_DPKG_L_NALA="hi  nala  0.15.0  amd64  Commandline Package Manager"
  unset RESOLUTE
  run check_and_install_nala
  [ "$status" -eq 0 ]
  refute_grep "apt install nala" "${MOCK_CALLS_FILE}"
}

@test "check_and_install_nala installs nala when only its config remains (rc)" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Ubuntu"
  export HOME="${BATS_TEST_TMPDIR}"
  export MOCK_DPKG_L_NALA="rc  nala  0.15.0  amd64  Commandline Package Manager"
  unset RESOLUTE
  run check_and_install_nala
  [ "$status" -eq 0 ]
  grep -q "apt install .*nala" "${MOCK_CALLS_FILE}"
}

# Every dpkg-running sudo call needs DEBIAN_FRONTEND on its own command line:
# needrestart's apt hook raises a debconf dialog when stdout is not a tty, and
# sudo does not pass the caller's value through.
@test "check_and_install_nala: apt install nala sees DEBIAN_FRONTEND=noninteractive" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Ubuntu"
  export RESOLUTE=1
  export HOME="${BATS_TEST_TMPDIR}"
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run check_and_install_nala
  [ "$status" -eq 0 ]
  grep -qE '^frontend: apt install nala .*DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "check_and_install_nala on RESOLUTE installs nala from the Ubuntu archive" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Ubuntu"
  export RESOLUTE=1
  export HOME="${BATS_TEST_TMPDIR}"
  run check_and_install_nala
  [ "$status" -eq 0 ]
  grep -q "apt install nala" "${MOCK_CALLS_FILE}"
  [ "$(grep -c "wget" "${MOCK_CALLS_FILE}" || true)" -eq 0 ]
  [ "$(grep -c "dpkg --install" "${MOCK_CALLS_FILE}" || true)" -eq 0 ]
}

@test "check_and_install_nala on NOBLE installs nala from the Ubuntu archive" {
  export MOCK_UNAME_S=Linux
  export MOCK_AWK_OS_NAME="Ubuntu"
  export NOBLE=1
  unset RESOLUTE
  export HOME="${BATS_TEST_TMPDIR}"
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run check_and_install_nala
  [ "$status" -eq 0 ]
  [ "$(grep -cxF 'argv: apt [install][-o][Dpkg::Options::=--force-confdef][-o][Dpkg::Options::=--force-confold][nala][-y]' "${MOCK_CALLS_FILE}" || true)" -eq 1 ]
  [ "$(grep -c "wget" "${MOCK_CALLS_FILE}" || true)" -eq 0 ]
  [ "$(grep -c "dpkg --install" "${MOCK_CALLS_FILE}" || true)" -eq 0 ]
}

# ── install_homebrew ─────────────────────────────────────────────────────────

@test "install_homebrew skips xcode setup when xcode-select is already installed" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=0
  run install_homebrew
  [ "$status" -eq 0 ]
  [[ "$output" == *"Homebrew has been successfully installed"* ]]
  run grep -q "xcode-select --install" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "install_homebrew installs xcode tools when not present" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=1
  export MOCK_XCODE_SELECT_EXIT=0
  export MOCK_XCODEBUILD_EXIT=0
  run install_homebrew
  [ "$status" -eq 0 ]
  grep -q "xcode-select --install" "${MOCK_CALLS_FILE}"
  grep -q "xcodebuild -license accept" "${MOCK_CALLS_FILE}"
}

@test "install_homebrew returns 1 when xcode-select --install fails" {
  export MOCK_UNAME_S=Darwin
  export MOCK_XCODE_SELECT_PRINT_PATH_EXIT=1
  export MOCK_XCODE_SELECT_EXIT=1
  run install_homebrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed to install Xcode Command Line Tools"* ]]
}

@test "install_homebrew returns 1 when brew install script fails" {
  # Use Linux to skip xcode block; test only the brew install failure path
  export MOCK_UNAME_S=Linux
  export MOCK_CURL_STDOUT="exit 1"
  run install_homebrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed to install Homebrew"* ]]
}

# ── install_ruby — rbenv version guard ──────────────────────────────────────

@test "install_ruby on Linux clones ruby-build from git when plugin absent" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv"
  export RUBY_VER="4.0.5"
  run install_ruby
  [ "$status" -eq 0 ]
  # Fresh definitions come from git so a new Ruby installs even when the brew
  # ruby-build bottle lags upstream (Ubuntu 26.04 / Ruby 4.0.5 regression).
  run grep -q "git clone --quiet https://github.com/rbenv/ruby-build.git" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

@test "install_ruby on Linux pulls ruby-build when plugin already present" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv/plugins/ruby-build/.git"
  export RUBY_VER="4.0.5"
  run install_ruby
  [ "$status" -eq 0 ]
  run grep -q "git -C .*ruby-build pull" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
  run grep -q "git clone" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "install_ruby on Linux updates ruby-build via brew before installing" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv"
  export RUBY_VER="4.0.5"
  run install_ruby
  [ "$status" -eq 0 ]
  run grep -q "brew upgrade ruby-build" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

@test "install_ruby on Linux attempts rbenv install for RUBY_VER" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv"
  export RUBY_VER="4.0.5"
  run install_ruby
  [ "$status" -eq 0 ]
  run grep -q "rbenv install --skip-existing 4.0.5" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

@test "install_ruby on Linux builds against system OpenSSL not Homebrew" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv"
  export RUBY_VER="4.0.5"
  run install_ruby
  [ "$status" -eq 0 ]
  # The openssl extension must link against the system libcrypto the runtime
  # ruby loads. Deriving the dir from linuxbrew's pkg-config links against a
  # newer Homebrew OpenSSL whose symbols the system libcrypto lacks, breaking
  # every gem HTTPS operation with "OpenSSL is not available".
  run grep -q "RUBY_CONFIGURE_OPTS=--with-openssl-dir=/usr" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
  # And it must no longer consult pkg-config for the openssl dir.
  run grep -q "pkg-config" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "install_ruby on Linux sets rbenv global and rehash on success" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv"
  export RUBY_VER="4.0.5"
  export MOCK_RBENV_EXIT=0
  run install_ruby
  [ "$status" -eq 0 ]
  run grep -q "rbenv global 4.0.5" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
  run grep -q "rbenv rehash" "${MOCK_CALLS_FILE}"
  [ "$status" -eq 0 ]
}

@test "install_ruby on Linux is non-fatal when rbenv install fails" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  mkdir -p "${BATS_TEST_TMPDIR}/.rbenv"
  export RUBY_VER="4.0.5"
  # rbenv install fails (e.g. definition genuinely missing) → warn, return 0,
  # do not proceed to rbenv global on a broken install.
  export MOCK_RBENV_EXIT=1
  run install_ruby
  [ "$status" -eq 0 ]
  [[ "$output" == *"rbenv install 4.0.5 failed"* ]]
  run grep -q "rbenv global" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

# ── _install_ubuntu_go ────────────────────────────────────────────────────────
# The unsupported-version range guard was removed — always calls tarball install.

@test "_install_ubuntu_go with GO_VER 1.18 does not call add-apt-repository" {
  export UBUNTU=1
  unset MACOS LINUX
  export MOCK_UNAME_S=Linux
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/software_downloads"
  export HOME="${_home}"
  export GO_VER="1.18"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  printf '#!/usr/bin/env bash\nprintf "go version go1.18 linux/amd64\\n"\n' > "${BATS_TEST_TMPDIR}/gostub"
  chmod +x "${BATS_TEST_TMPDIR}/gostub"
  export _GO_BIN="${BATS_TEST_TMPDIR}/gostub"
  run _install_ubuntu_go
  # Positive control: the tarball path ran, so the grep below can fail for a reason.
  grep -q "^wget " "${MOCK_CALLS_FILE}"
  run grep "add-apt-repository" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_go always calls _install_go_from_tarball" {
  export UBUNTU=1
  unset MACOS LINUX
  export MOCK_UNAME_S=Linux
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/software_downloads"
  export HOME="${_home}"
  export GO_VER="1.18"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  # The mock wget writes an empty file, so the install fails at extract; this
  # test is only about the tarball path being taken. Verify runs before
  # extract, so pin the empty file's real hash to reach it.
  _GO_SHA256="$(sha256sum /dev/null | cut -d' ' -f1)"
  export _GO_SHA256
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: extract failed"* ]]
  grep -q "^wget " "${MOCK_CALLS_FILE}"
}

# ── install_terraform_skill ───────────────────────────────────────────────────

@test "install_terraform_skill clones repo when skill dir does not exist" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills"
  export HOME="${_home}"
  run install_terraform_skill
  [ "$status" -eq 0 ]
  grep -q "git clone --depth=1" "${MOCK_CALLS_FILE}"
}

@test "install_terraform_skill ignores _TERRAFORM_SKILL_REPO outside bats" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills"
  export HOME="${_home}"
  BATS_TEST_TMPDIR='' _TERRAFORM_SKILL_REPO='file:///elsewhere.git' run install_terraform_skill
  [ "$status" -eq 0 ]
  grep -q "clone --depth=1 -- https://github.com/antonbabenko/terraform-skill.git" "${MOCK_CALLS_FILE}"
  refute_grep "elsewhere" "${MOCK_CALLS_FILE}"
}

@test "install_terraform_skill passes the repo after -- so it cannot be read as an option" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills"
  export HOME="${_home}"
  _TERRAFORM_SKILL_REPO='--upload-pack=touch /tmp/pwned' run install_terraform_skill
  grep -q "clone --depth=1 -- --upload-pack=touch /tmp/pwned " "${MOCK_CALLS_FILE}"
}

@test "install_terraform_skill runs git pull when .git dir exists" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills/terraform-skill/.git"
  export HOME="${_home}"
  run install_terraform_skill
  [ "$status" -eq 0 ]
  grep -qE "git -C .* pull --ff-only" "${MOCK_CALLS_FILE}"
}

@test "install_terraform_skill warns, skips and returns 2 when path exists without .git" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills/terraform-skill"
  export HOME="${_home}"
  run install_terraform_skill
  # 2, not 0: -t update must report SKIP for a checkout it did not update.
  [ "$status" -eq 2 ]
  [[ "$output" == *"not a git checkout"* ]]
  refute_grep "git clone" "${MOCK_CALLS_FILE}"
  refute_grep "git -C .* pull" "${MOCK_CALLS_FILE}" -E
}

@test "install_terraform_skill returns non-zero when git pull fails" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills/terraform-skill/.git"
  export HOME="${_home}"
  export MOCK_GIT_EXIT=1
  run install_terraform_skill
  [ "$status" -ne 0 ]
}

@test "install_terraform_skill returns non-zero when git clone fails" {
  local _home="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${_home}/.cursor/skills"
  export HOME="${_home}"
  export MOCK_GIT_CLONE_EXIT=1
  run install_terraform_skill
  [ "$status" -ne 0 ]
}

# ── recreate_python_venv ──────────────────────────────────────────────────────

@test "recreate_python_venv ansible: calls pyenv virtualenv-delete, create, activate, then syncs" {
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  # Isolate HOME: recreate_python_venv prepends "$HOME/.pyenv/bin" to PATH. On
  # Linux ~/.pyenv/bin/pyenv exists and would shadow the mock (and mutate the
  # real ansible venv); a temp HOME keeps that dir empty so the mock is used.
  # (Passes on macOS regardless because pyenv there lives in the brew prefix.)
  export HOME="${BATS_TEST_TMPDIR}"
  # Point MOCK_PYENV_WHICH_STDOUT to mock python so `pyenv which python` returns
  # the mock binary — this intercepts the `"${_python}" -m pip install` call.
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  recreate_python_venv "ansible"
  grep -q "virtualenv-delete -f ansible" "${MOCK_CALLS_FILE}"
  grep -q "virtualenv.*ansible" "${MOCK_CALLS_FILE}"
  grep -q "activate ansible" "${MOCK_CALLS_FILE}"
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  grep -q "pyenv rehash" "${MOCK_CALLS_FILE}"
}

@test "recreate_python_venv myenv: calls delete, create, activate — no pip install" {
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  export HOME="${BATS_TEST_TMPDIR}"
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  recreate_python_venv "myenv"
  grep -q "virtualenv-delete -f myenv" "${MOCK_CALLS_FILE}"
  grep -q "virtualenv.*myenv" "${MOCK_CALLS_FILE}"
  grep -q "activate myenv" "${MOCK_CALLS_FILE}"
  run grep "pip install" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "recreate_python_venv returns 1 when pyenv not found" {
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  local _saved_path="$PATH"
  PATH="$(refusing_sudo_path /usr/bin:/bin)"
  local _rc=0
  recreate_python_venv "ansible" || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -ne 0 ]
}

@test "recreate_python_venv succeeds when virtualenv does not exist (delete returns non-zero)" {
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  export HOME="${BATS_TEST_TMPDIR}"
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export MOCK_PYENV_VIRTUALENV_DELETE_EXIT=1
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  local _rc=0
  recreate_python_venv "ansible" || _rc=$?
  [ "${_rc}" -eq 0 ]
  grep -q "virtualenv-delete -f ansible" "${MOCK_CALLS_FILE}"
  grep -q "virtualenv.*ansible" "${MOCK_CALLS_FILE}"
}

@test "recreate_python_venv issues no platform-conditional package on macOS" {
  # mlx's darwin gate moved into uv.lock's marker; neither shell site names it
  # any more. Asserting the invocation on BOTH platforms is what makes this a
  # pair rather than a single-platform check that a marker regression survives.
  export MACOS=1
  unset LINUX
  export HAS_DEVTOOLS=1
  export HOME="${BATS_TEST_TMPDIR}"
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  recreate_python_venv "ansible"
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  if grep -q "mlx" "${MOCK_CALLS_FILE}"; then
    printf "shell still names mlx; the lock marker should be doing this\n" >&2
    return 1
  fi
}
@test "setup_ansible on Linux installs Python build deps before pyenv install" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  export PYTHON_VER="3.14.6"
  export HAS_DEVTOOLS=""
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  # Provide pyenv at $PYENV_ROOT/bin so the env -i subprocess finds it
  mkdir -p "${HOME}/.pyenv/bin"
  cp "${BATS_TEST_DIRNAME}/../mocks/pyenv" "${HOME}/.pyenv/bin/pyenv"
  run setup_ansible
  [ "$status" -eq 0 ]
  grep -q "apt-get install.*zlib1g-dev" "${MOCK_CALLS_FILE}"
}

@test "setup_ansible on Linux: Python build deps apt-get install sees DEBIAN_FRONTEND=noninteractive" {
  export LINUX=1
  unset MACOS UBUNTU DEBIAN_FRONTEND
  export HOME="${BATS_TEST_TMPDIR}"
  export PYTHON_VER="3.14.6"
  export HAS_DEVTOOLS=""
  mkdir -p "${HOME}/.pyenv/bin"
  cp "${BATS_TEST_DIRNAME}/../mocks/pyenv" "${HOME}/.pyenv/bin/pyenv"
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path apt-get)"
  PATH="${_stub_dir}:${BATS_TEST_DIRNAME}/../mocks:${PATH}" run setup_ansible
  [ "$status" -eq 0 ]
  grep -qE '^frontend: apt-get install -y zlib1g-dev .* DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "setup_ansible on Linux creates ~/.pyenv/bin/pyenv symlink when pyenv installed via brew" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  export PYTHON_VER="3.14.6"
  export HAS_DEVTOOLS=""
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  # Do NOT create ~/.pyenv/bin/pyenv — simulates brew install (binary not at expected path)
  run setup_ansible
  [ "$status" -eq 0 ]
  [[ -L "${HOME}/.pyenv/bin/pyenv" ]]
}

@test "recreate_python_venv issues no platform-conditional package on Linux" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export HAS_DEVTOOLS=1
  export HOME="${BATS_TEST_TMPDIR}"
  export MOCK_PYENV_WHICH_STDOUT="${BATS_TEST_DIRNAME}/../mocks/python"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  local _rc=0
  recreate_python_venv "ansible" || _rc=$?
  [ "${_rc}" -eq 0 ]
  grep -q "uv sync" "${MOCK_CALLS_FILE}"
  if grep -q "mlx" "${MOCK_CALLS_FILE}"; then
    printf "shell still names mlx; the lock marker should be doing this\n" >&2
    return 1
  fi
}

# ── recreate_ruby ──────────────────────────────────────────────────────────

@test "recreate_ruby macOS: deletes .rubies dir then calls install_ruby" {
  export MACOS=1
  unset LINUX
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  mkdir -p "${HOME}/.rubies/ruby-${RUBY_VER}/bin"
  touch "${HOME}/.rubies/ruby-${RUBY_VER}/bin/old-ruby-marker"
  local _rc=0
  recreate_ruby || _rc=$?
  [ "${_rc}" -eq 0 ]
  grep -q "ruby-install" "${MOCK_CALLS_FILE}"
  # old install was removed before reinstall, not left in place
  [ ! -f "${HOME}/.rubies/ruby-${RUBY_VER}/bin/old-ruby-marker" ]
  [ -d "${HOME}/.rubies/ruby-${RUBY_VER}/bin" ]
  grep -q "gem update" "${MOCK_CALLS_FILE}"
}

@test "recreate_ruby macOS: returns 1 and skips delete when ruby-install absent" {
  export MACOS=1
  unset LINUX
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  local _saved_path="$PATH"
  PATH="$(refusing_sudo_path /usr/bin:/bin)"
  mkdir -p "${HOME}/.rubies/ruby-${RUBY_VER}/bin"
  local _rc=0
  recreate_ruby || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -ne 0 ]
  [ -d "${HOME}/.rubies/ruby-${RUBY_VER}" ]
}

@test "recreate_ruby Linux: uninstalls via rbenv then reinstalls with RUBY_CONFIGURE_OPTS" {
  export LINUX=1
  unset MACOS UBUNTU
  export UBUNTU=1
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  mkdir -p "${HOME}/.rbenv/plugins/ruby-build/.git"
  recreate_ruby
  grep -q "rbenv init -" "${MOCK_CALLS_FILE}"
  grep -q "uninstall -f ${RUBY_VER}" "${MOCK_CALLS_FILE}"
  grep -q "RUBY_CONFIGURE_OPTS=--with-openssl-dir=/usr" "${MOCK_CALLS_FILE}"
  [[ "${PATH}" == "${HOME}/.rbenv/bin:"* ]]
  grep -q "gem update" "${MOCK_CALLS_FILE}"
}

@test "recreate_ruby Linux: returns 1 and skips uninstall when rbenv absent" {
  export LINUX=1
  unset MACOS UBUNTU
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  local _saved_path="$PATH"
  PATH="$(refusing_sudo_path /usr/bin:/bin)"
  local _rc=0
  recreate_ruby || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -ne 0 ]
  run grep "uninstall" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "recreate_ruby macOS: returns 1 when gem update fails after successful install" {
  export MACOS=1
  unset LINUX
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  export MOCK_GEM_EXIT=1
  mkdir -p "${HOME}/.rubies/ruby-${RUBY_VER}/bin"
  run recreate_ruby
  [ "$status" -ne 0 ]
  [[ "$output" == *"gem update failed after ruby recreate"* ]]
  grep -q "ruby-install" "${MOCK_CALLS_FILE}"
}

# ── update_gems ──────────────────────────────────────────────────────────────

@test "update_gems on macOS prepends chruby gem dir so it takes precedence over PATH gem" {
  export MACOS=1
  unset LINUX
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  local _chruby_bin="${HOME}/.rubies/ruby-${RUBY_VER}/bin"
  mkdir -p "${_chruby_bin}"
  cat > "${_chruby_bin}/gem" << 'EOF'
#!/usr/bin/env bash
printf "chruby-gem %s\n" "$*" >> "${MOCK_CALLS_FILE}"
EOF
  chmod +x "${_chruby_bin}/gem"
  update_gems
  grep -q "chruby-gem update" "${MOCK_CALLS_FILE}"
}

@test "update_gems on Linux prepends rbenv shims so it takes precedence over PATH gem" {
  export LINUX=1
  unset MACOS
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  local _shims="${HOME}/.rbenv/shims"
  mkdir -p "${_shims}"
  cat > "${_shims}/gem" << 'EOF'
#!/usr/bin/env bash
printf "shims-gem %s\n" "$*" >> "${MOCK_CALLS_FILE}"
EOF
  chmod +x "${_shims}/gem"
  update_gems
  grep -q "shims-gem update" "${MOCK_CALLS_FILE}"
}

@test "update_gems calls gem update via PATH when platform gem dir absent" {
  export LINUX=1
  unset MACOS
  export HOME="${BATS_TEST_TMPDIR}"
  export RUBY_VER="4.0.5"
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  update_gems
  grep -q "gem update" "${MOCK_CALLS_FILE}"
}

# ── prune_old_rubies ─────────────────────────────────────────────────────────

# A chruby-style home: ruby ${RUBY_VER} installed, and one gem folder per argument.
_gem_home() {
  export MACOS=1
  unset LINUX DRY_RUN _DOTFILES_RUN_TMPDIR
  export HOME="${BATS_TEST_TMPDIR}/gemhome"
  export RUBY_VER="4.0.10"
  mkdir -p "${HOME}/.rubies/ruby-${RUBY_VER}/bin" "${HOME}/.gem/ruby"
  printf '#!/bin/sh\n' > "${HOME}/.rubies/ruby-${RUBY_VER}/bin/ruby"
  chmod +x "${HOME}/.rubies/ruby-${RUBY_VER}/bin/ruby"
  local _v
  for _v in "$@"; do
    mkdir -p "${HOME}/.gem/ruby/${_v}/gems/x"
  done
}

_gem_dirs() { ls "${HOME}/.gem/ruby" | LC_ALL=C sort | tr '\n' ' '; }

# A fake chruby gem for ruby ${RUBY_VER} that records its settings and, like the real one,
# creates GEM_HOME when it updates.
_recording_gem() {
  cat > "${HOME}/.rubies/ruby-${RUBY_VER}/bin/gem" << 'EOF'
#!/usr/bin/env bash
printf "chruby-gem %s home=%s path=%s\n" "$1" "${GEM_HOME-unset}" "${GEM_PATH-unset}" >> "${MOCK_CALLS_FILE}"
[[ $1 != update ]] || mkdir -p "${GEM_HOME}/gems/new"
EOF
  chmod +x "${HOME}/.rubies/ruby-${RUBY_VER}/bin/gem"
}

@test "update_gems from a terminal that still has the previous ruby's gem folder updates RUBY_VER's and drops the old one" {
  _gem_home 4.0.7
  _recording_gem
  export GEM_HOME="${HOME}/.gem/ruby/4.0.7" GEM_PATH="${HOME}/.gem/ruby/4.0.7:/old/default"
  update_gems
  grep -qxF "chruby-gem update home=${HOME}/.gem/ruby/4.0.10 path=${HOME}/.gem/ruby/4.0.10:${HOME}/.rubies/ruby-4.0.10/lib/ruby/gems/4.0.0" "${MOCK_CALLS_FILE}"
  [ "$(_gem_dirs)" = "4.0.10 " ]
  # The caller keeps its own settings.
  [ "${GEM_HOME}" = "${HOME}/.gem/ruby/4.0.7" ]
  [ "${GEM_PATH}" = "${HOME}/.gem/ruby/4.0.7:/old/default" ]
}

@test "_managed_gem returns gem's exit code" {
  _gem_home
  printf '#!/bin/sh\nexit 3\n' > "${HOME}/.rubies/ruby-${RUBY_VER}/bin/gem"
  chmod +x "${HOME}/.rubies/ruby-${RUBY_VER}/bin/gem"
  run _managed_gem update
  [ "$status" -eq 3 ]
}

@test "_managed_gem leaves the gem settings alone on Linux and on a Mac without RUBY_VER" {
  _gem_home
  mkdir -p "${BATS_TEST_TMPDIR}/pathgem"
  printf '#!/bin/sh\nprintf "%%s %%s\\n" "${GEM_HOME}" "${GEM_PATH}"\n' > "${BATS_TEST_TMPDIR}/pathgem/gem"
  chmod +x "${BATS_TEST_TMPDIR}/pathgem/gem"
  export PATH="${BATS_TEST_TMPDIR}/pathgem:${PATH}" GEM_HOME=/mine GEM_PATH=/mine:/more
  RUBY_VER="9.9.9" run _managed_gem list
  [ "$status" -eq 0 ]
  [ "$output" = "/mine /mine:/more" ]
  unset MACOS
  export LINUX=1
  run _managed_gem list
  [ "$output" = "/mine /mine:/more" ]
}

@test "prune_old_rubies removes only versions older than RUBY_VER, compared as numbers" {
  _gem_home 2.6.0 3.4.8 4.0.9 4.0.10 4.0.11 4.1.0 5.0.0 3.5.0-preview1 old-3.4.8 notes
  touch "${HOME}/.gem/ruby/1.0.0"
  mkdir -p "${BATS_TEST_TMPDIR}/elsewhere/gems"
  ln -s "${BATS_TEST_TMPDIR}/elsewhere" "${HOME}/.gem/ruby/3.0.0"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "1.0.0 2.6.0 3.0.0 3.5.0-preview1 4.0.10 4.0.11 4.1.0 5.0.0 notes old-3.4.8 " ]
  [ -d "${BATS_TEST_TMPDIR}/elsewhere/gems" ]
  [[ "$output" == *"Removing gems of old ruby 3.4.8"* ]]
  [[ "$output" == *"Removing gems of old ruby 4.0.9"* ]]
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "prune_old_rubies keeps the current series' X.Y.0 folder, where gem install --user-install puts gems" {
  _gem_home 3.4.0 4.0.0 4.0.1 4.0.10
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "4.0.0 4.0.10 " ]
  # The series follows RUBY_VER: under 4.1.3 it is 4.1.0 that is in use, and 4.0.0 is old.
  export RUBY_VER="4.1.3"
  mkdir -p "${HOME}/.rubies/ruby-4.1.3/bin" "${HOME}/.gem/ruby/4.1.0" "${HOME}/.gem/ruby/4.1.3"
  cp "${HOME}/.rubies/ruby-4.0.10/bin/ruby" "${HOME}/.rubies/ruby-4.1.3/bin/ruby"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "4.1.0 4.1.3 " ]
}

@test "prune_old_rubies keeps every gem while the RUBY_VER folder is a link to an older one" {
  _gem_home 4.0.9
  ln -s 4.0.9 "${HOME}/.gem/ruby/${RUBY_VER}"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -d "${HOME}/.gem/ruby/${RUBY_VER}/gems" ]
}

@test "prune_old_rubies keeps every gem until RUBY_VER and its gems are installed" {
  _gem_home 3.4.8 4.0.9
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "3.4.8 4.0.9 " ]
  mkdir -p "${HOME}/.gem/ruby/${RUBY_VER}"
  chmod -x "${HOME}/.rubies/ruby-${RUBY_VER}/bin/ruby"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "3.4.8 4.0.10 4.0.9 " ]
}

@test "prune_old_rubies removes no gem folder on Linux, without a usable RUBY_VER, or without gems" {
  _gem_home 3.4.8 4.0.10
  export LINUX=1
  unset MACOS
  prune_old_rubies
  [ "$(_gem_dirs)" = "3.4.8 4.0.10 " ]
  export MACOS=1
  unset LINUX
  local _bad
  for _bad in "" "4.0" "latest" "4.0.10/.."; do
    RUBY_VER="${_bad}" run prune_old_rubies
    [ "$status" -eq 0 ]
    [ "$(_gem_dirs)" = "3.4.8 4.0.10 " ]
  done
  # A pre-release RUBY_VER that is installed and has gems: only the format check stops it.
  mkdir -p "${HOME}/.rubies/ruby-4.1.0-preview1/bin" "${HOME}/.gem/ruby/4.1.0-preview1"
  cp "${HOME}/.rubies/ruby-4.0.10/bin/ruby" "${HOME}/.rubies/ruby-4.1.0-preview1/bin/ruby"
  RUBY_VER="4.1.0-preview1" run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "3.4.8 4.0.10 4.1.0-preview1 " ]
  rm -r "${HOME}/.gem"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "prune_old_rubies --dry-run names the folders and removes none" {
  _gem_home 3.4.8 4.0.10
  DRY_RUN=1 run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "3.4.8 4.0.10 " ]
  [[ "$output" == *"Would remove gems of old ruby 3.4.8"* ]]
}

@test "prune_old_rubies warns, tries the rest and returns 0 when a folder cannot be removed" {
  # 4.0.9 sorts last, so its failure is the last thing the loop does.
  _gem_home 3.4.7 3.4.8 4.0.9 4.0.10
  rm() { [[ "$*" == *3.4.7* || "$*" == *4.0.9* ]] && return 1; command rm "$@"; }
  run prune_old_rubies
  unset -f rm
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not remove gems of old ruby 3.4.7"* ]]
  [ "$(_gem_dirs)" = "3.4.7 4.0.10 4.0.9 " ]
}

@test "prune_old_rubies records what it could not remove for the update summary, and nothing otherwise" {
  _gem_home 3.4.7 3.4.8 4.0.10
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}/run"
  mkdir -p "${_DOTFILES_RUN_TMPDIR}"
  rm() { return 1; }
  run prune_old_rubies
  unset -f rm
  [ "$status" -eq 0 ]
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/prune_failed_rubies")" = $'gems of old ruby 3.4.7\ngems of old ruby 3.4.8' ]
  rm "${_DOTFILES_RUN_TMPDIR}/prune_failed_rubies"
  run prune_old_rubies
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/prune_failed_rubies" ]
}

_mac_rubies() { ls "${HOME}/.rubies" | LC_ALL=C sort | tr '\n' ' '; }

@test "prune_old_rubies removes chruby rubies older than RUBY_VER, compared as numbers" {
  _gem_home 4.0.10
  mkdir -p "${HOME}/.rubies"/{ruby-2.6.0,ruby-3.4.8,ruby-4.0.0,ruby-4.0.9,ruby-4.0.11,ruby-3.5.0-preview1,jruby-3.4.8,3.4.8,notes}/lib
  touch "${HOME}/.rubies/ruby-1.0.0"
  mkdir -p "${BATS_TEST_TMPDIR}/elsewhere/lib"
  ln -s "${BATS_TEST_TMPDIR}/elsewhere" "${HOME}/.rubies/ruby-3.0.0"
  DRY_RUN=1 run prune_old_rubies
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would remove old ruby 3.4.8"* ]]
  [ -d "${HOME}/.rubies/ruby-3.4.8/lib" ]
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_mac_rubies)" = "3.4.8 jruby-3.4.8 notes ruby-1.0.0 ruby-3.0.0 ruby-3.5.0-preview1 ruby-4.0.10 ruby-4.0.11 " ]
  [ -d "${BATS_TEST_TMPDIR}/elsewhere/lib" ]
  [[ "$output" == *"Removing old ruby 4.0.9"* ]]
}

@test "prune_old_rubies keeps the chruby rubies until RUBY_VER is a real install with gems" {
  _gem_home
  mkdir -p "${HOME}/.rubies/ruby-3.4.8/bin"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_mac_rubies)" = "ruby-3.4.8 ruby-4.0.10 " ]
  mkdir -p "${HOME}/.gem/ruby/${RUBY_VER}"
  mv "${HOME}/.rubies/ruby-${RUBY_VER}/bin/ruby" "${HOME}/.rubies/ruby-3.4.8/bin/ruby"
  run prune_old_rubies
  [ "$(_mac_rubies)" = "ruby-3.4.8 ruby-4.0.10 " ]
  # A link named after RUBY_VER runs, but what it points to is the old install.
  command rm -r "${HOME}/.rubies/ruby-${RUBY_VER}"
  ln -s ruby-3.4.8 "${HOME}/.rubies/ruby-${RUBY_VER}"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -x "${HOME}/.rubies/ruby-3.4.8/bin/ruby" ]
}

# An rbenv-style home: ruby ${RUBY_VER} installed and global, plus one version per argument.
_rbenv_home() {
  export LINUX=1
  unset MACOS DRY_RUN _DOTFILES_RUN_TMPDIR
  export HOME="${BATS_TEST_TMPDIR}/rbenvhome"
  export RUBY_VER="4.0.10"
  local _v
  for _v in "${RUBY_VER}" "$@"; do
    mkdir -p "${HOME}/.rbenv/versions/${_v}/bin"
    printf '#!/bin/sh\n' > "${HOME}/.rbenv/versions/${_v}/bin/ruby"
    chmod +x "${HOME}/.rbenv/versions/${_v}/bin/ruby"
  done
  printf '%s\n' "${RUBY_VER}" > "${HOME}/.rbenv/version"
  # Records what is installed at the time of the call, so a rehash before the removal shows.
  # shellcheck disable=SC2329 # invoked by prune_old_rubies
  rbenv() { printf '%s with %s\n' "$*" "$(_rbenv_rubies)" >> "${HOME}/rbenv_calls"; return "${MOCK_RBENV_EXIT:-0}"; }
}

_rbenv_rubies() { ls "${HOME}/.rbenv/versions" | LC_ALL=C sort | tr '\n' ' '; }

@test "prune_old_rubies removes rbenv rubies older than RUBY_VER, and no other folder" {
  _rbenv_home 3.4.8 4.0.0 4.0.9 4.0.11 3.5.0-preview1 jruby-9.4.0.0
  ln -s 4.0.10 "${HOME}/.rbenv/versions/3.0.0"
  mkdir -p "${HOME}/.gem/ruby/3.4.8" "${HOME}/.rubies/ruby-3.4.8"
  DRY_RUN=1 run prune_old_rubies
  [ "$status" -eq 0 ]
  [[ "$output" == *"Would remove old ruby 3.4.8"* ]]
  [ -d "${HOME}/.rbenv/versions/3.4.8" ]
  [ ! -e "${HOME}/rbenv_calls" ]
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_rbenv_rubies)" = "3.0.0 3.5.0-preview1 4.0.10 4.0.11 jruby-9.4.0.0 " ]
  [ -d "${HOME}/.gem/ruby/3.4.8" ]
  [ -d "${HOME}/.rubies/ruby-3.4.8" ]
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "prune_old_rubies refreshes rbenv's shims after the removal, and warns when that fails" {
  _rbenv_home 3.4.8
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -z "${output#*Removing old ruby 3.4.8}" ]
  [ "$(< "${HOME}/rbenv_calls")" = "rehash with 4.0.10 " ]
  export MOCK_RBENV_EXIT=1
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [[ "$output" == *"rbenv rehash failed"* ]]
  # No rbenv on PATH: nothing to refresh, and no message.
  unset -f rbenv
  local _bin="${BATS_TEST_TMPDIR}/nobin" _t
  mkdir -p "${_bin}"
  # The real ln: the mock would record /opt/homebrew/bin/bash, which teardown refuses.
  for _t in cat rm bash; do /bin/ln -s "$(command -v "${_t}")" "${_bin}/${_t}"; done
  PATH="${_bin}" run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "prune_old_rubies keeps every rbenv ruby until RUBY_VER is installed and is the global one" {
  _rbenv_home 3.4.8
  local _g
  for _g in "3.4.8" "system" ""; do
    printf '%s\n' "${_g}" > "${HOME}/.rbenv/version"
    run prune_old_rubies
    [ "$status" -eq 0 ]
    [ "$(_rbenv_rubies)" = "3.4.8 4.0.10 " ]
  done
  rm "${HOME}/.rbenv/version"
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(_rbenv_rubies)" = "3.4.8 4.0.10 " ]
  printf '4.0.10\n' > "${HOME}/.rbenv/version"
  chmod -x "${HOME}/.rbenv/versions/4.0.10/bin/ruby"
  run prune_old_rubies
  [ "$(_rbenv_rubies)" = "3.4.8 4.0.10 " ]
  # A link named after RUBY_VER runs, but what it points to is the old install.
  command rm -r "${HOME}/.rbenv/versions/4.0.10"
  ln -s 3.4.8 "${HOME}/.rbenv/versions/4.0.10"
  run prune_old_rubies
  [ -x "${HOME}/.rbenv/versions/3.4.8/bin/ruby" ]
}

@test "prune_old_rubies returns 0 when the last old ruby cannot be removed, on macOS and Linux" {
  # 4.0.9 sorts last and there is no run folder, so the failure is the last thing each loop does.
  _gem_home 4.0.10
  mkdir -p "${HOME}/.rubies/ruby-4.0.9"
  rm() { return 1; }
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not remove old ruby 4.0.9"* ]]
  _rbenv_home 3.4.8 4.0.9
  run prune_old_rubies
  unset -f rm
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not remove old ruby 4.0.9"* ]]
}

@test "prune_old_rubies removes nothing when the platform is neither macOS nor Linux" {
  _rbenv_home 3.4.8
  unset LINUX
  run prune_old_rubies
  [ "$status" -eq 0 ]
  [ "$(_rbenv_rubies)" = "3.4.8 4.0.10 " ]
}

@test "prune_old_rubies records an old ruby it could not remove, tries the rest and returns 0" {
  _rbenv_home 3.4.7 3.4.8
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}/run"
  mkdir -p "${_DOTFILES_RUN_TMPDIR}"
  rm() { [[ "$*" == *3.4.7* ]] && return 1; command rm "$@"; }
  run prune_old_rubies
  unset -f rm
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not remove old ruby 3.4.7"* ]]
  [ "$(_rbenv_rubies)" = "3.4.7 4.0.10 " ]
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/prune_failed_rubies")" = "old ruby 3.4.7" ]
}

@test "update_gems prunes old gems after a good update, and not after a failed one" {
  _gem_home 3.4.8 4.0.10
  export PATH="${BATS_TEST_DIRNAME}/../mocks:${PATH}"
  export MOCK_GEM_EXIT=3
  run update_gems
  [ "$status" -eq 3 ]
  [ "$(_gem_dirs)" = "3.4.8 4.0.10 " ]
  unset MOCK_GEM_EXIT
  run update_gems
  [ "$status" -eq 0 ]
  [ "$(_gem_dirs)" = "4.0.10 " ]
}
