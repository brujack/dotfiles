#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export MOCK_ID_U=1000
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}/software_downloads"
}

teardown() {
  [[ -z "${SHORT_TMP:-}" ]] || rm -rf "${SHORT_TMP}"
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# Writes a differentiated `apt` stub that answers per-subcommand (`update`
# vs `install`) so update-fails/install-succeeds and the reverse can be
# tested in isolation. tests/mocks/apt applies one exit code to every
# invocation regardless of args, which cannot express that split — and it
# is out of scope for this task to edit that shared mock. Prints the stub's
# directory so the caller can prepend it to PATH.
_apt_stub_path() {
  local _update_exit="$1" _install_exit="$2"
  local _dir _bash_bin
  _dir="$(mktemp -d -p "${BATS_TEST_TMPDIR}")"
  _bash_bin="$(command -v bash)"
  cat > "${_dir}/apt" << EOF
#!${_bash_bin}
printf 'apt %s\n' "\$*" >> "\${MOCK_CALLS_FILE}"
case "\$1" in
  update) exit ${_update_exit} ;;
  install) exit ${_install_exit} ;;
esac
exit 0
EOF
  chmod +x "${_dir}/apt"
  printf '%s' "${_dir}"
}

# ── update_system_packages — Noble path ─────────────────────────────────────

@test "update_system_packages: calls nala full-upgrade" {
  export UBUNTU=1
  run update_system_packages
  [ "$status" -eq 0 ]
  grep -q "nala full-upgrade" "${MOCK_CALLS_FILE}"
}

@test "update_system_packages: skips snap when snap is unavailable" {
  export UBUNTU=1

  # Override the seam rather than editing PATH. On Ubuntu 24.04 — what
  # ubuntu-latest runs — snap is /usr/bin/snap, so stripping "the directory
  # containing snap" strips bash, grep, sed, awk and mktemp with it. That
  # passed on macOS and failed in CI.
  _snap_available() { return 1; }

  run update_system_packages
  [ "$status" -eq 0 ]
  # Pin the apt half as having run, so the snap absence is the gate firing
  # rather than the whole function short-circuiting.
  grep -q "nala full-upgrade" "${MOCK_CALLS_FILE}"
  refute_grep "snap refresh" "${MOCK_CALLS_FILE}"
}

@test "update_system_packages: runs snap even when apt fails" {
  export UBUNTU=1
  export MOCK_APT_EXIT=1
  run update_system_packages
  [ "$status" -eq 1 ]
  grep -q "snap refresh" "${MOCK_CALLS_FILE}"
}

# ── update_apt_packages ──────────────────────────────────────────────────────

@test "update_apt_packages: propagates a failing apt update" {
  export UBUNTU=1
  export MOCK_APT_EXIT=1
  run update_apt_packages
  [ "$status" -eq 1 ]
  [[ "$output" != *"Updated apt packages"* ]]
}

@test "update_apt_packages: propagates a failing nala full-upgrade" {
  export UBUNTU=1
  export MOCK_NALA_EXIT=1
  run update_apt_packages
  [ "$status" -eq 1 ]
  [[ "$output" != *"Updated apt packages"* ]]
}

@test "update_apt_packages: succeeds and does not call snap" {
  export UBUNTU=1
  run update_apt_packages
  [ "$status" -eq 0 ]
  [[ "$output" == *"Updated apt packages"* ]]
  refute_grep "snap" "${MOCK_CALLS_FILE}"
}

# With stdout piped (run_update tees it) nala switches to raw dpkg mode and
# forks apt into its own process group. If that child still holds the terminal
# as stdin, job control stops it and the upgrade hangs forever. Reproduced on
# Ubuntu 26.04 from an interactive shell, 2026-09-16.
@test "update_apt_packages: nala full-upgrade and autoremove do not inherit the caller's stdin" {
  export UBUNTU=1
  local _stub_dir _stdin="${BATS_TEST_TMPDIR}/caller_stdin"
  _stub_dir="$(stdin_probe_stub_path nala)"
  printf 'CALLER-STDIN\n%.0s' 1 2 3 > "${_stdin}"
  PATH="${_stub_dir}:${PATH}" run update_apt_packages < "${_stdin}"
  [ "$status" -eq 0 ]
  grep -qE '^nala full-upgrade( .*)? -y( .*)? stdin=\[\]$' "${MOCK_CALLS_FILE}"
  grep -qF "nala autoremove -y stdin=[]" "${MOCK_CALLS_FILE}"
}

# With stdin closed, dpkg cannot answer a conffile prompt: it fails with "end of
# file on stdin at conffile prompt" and leaves the package unpacked but
# unconfigured. confdef+confold keeps the local edit and installs the package's
# copy beside it. Measured on claude 2026-09-16 through apt's install path.
@test "update_apt_packages: nala full-upgrade answers conffile prompts non-interactively" {
  export UBUNTU=1
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path nala)"
  PATH="${_stub_dir}:${PATH}" run update_apt_packages
  [ "$status" -eq 0 ]
  grep -qxF 'argv: nala [full-upgrade][--no-update][-o][Dpkg::Options::=--force-confdef][-o][Dpkg::Options::=--force-confold][-y]' "${MOCK_CALLS_FILE}"
}

# nala's root callback accepts only --version/--license, so the flag must follow
# the verb. Without it nala refreshes the lists itself and prints a second copy of
# every signer error (tests/fixtures/apt/README.md, V2).
@test "update_apt_packages: nala full-upgrade passes --no-update right after the verb" {
  export UBUNTU=1
  run update_apt_packages
  [ "$status" -eq 0 ]
  command grep -qE '^nala full-upgrade --no-update( |$)' "${MOCK_CALLS_FILE}"
}

# needrestart's apt Post-Invoke hook raises a debconf dialog when stdout is not a
# tty, and run_update tees stdout. sudo drops the caller's DEBIAN_FRONTEND, so the
# value has to be on the sudo command line for the hook's process to see it.
@test "update_apt_packages: nala full-upgrade sees DEBIAN_FRONTEND=noninteractive when the caller has none" {
  export UBUNTU=1
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path nala)"
  PATH="${_stub_dir}:${PATH}" run update_apt_packages
  [ "$status" -eq 0 ]
  grep -qE '^frontend: nala full-upgrade .* DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "update_apt_packages: nala autoremove sees DEBIAN_FRONTEND=noninteractive when the caller has none" {
  export UBUNTU=1
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path nala)"
  PATH="${_stub_dir}:${PATH}" run update_apt_packages
  [ "$status" -eq 0 ]
  grep -qE '^frontend: nala autoremove .* DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "update_apt_packages: the command-line value wins over a caller's DEBIAN_FRONTEND" {
  export UBUNTU=1
  export DEBIAN_FRONTEND=dialog
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path nala)"
  PATH="${_stub_dir}:${PATH}" run update_apt_packages
  [ "$status" -eq 0 ]
  grep -qE '^frontend: nala full-upgrade .* DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
  grep -qE '^frontend: nala autoremove .* DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

# ── update_snap_packages ─────────────────────────────────────────────────────

@test "update_snap_packages: says first that a long silence is normal" {
  run update_snap_packages
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == *"nothing more is printed until"* ]]
}

@test "update_snap_packages: propagates a failing snap refresh" {
  export UBUNTU=1
  export MOCK_SNAP_EXIT=1
  run update_snap_packages
  [ "$status" -eq 1 ]
  [[ "$output" != *"Updated snap packages"* ]]
}

@test "update_snap_packages: succeeds and does not call apt" {
  export UBUNTU=1
  run update_snap_packages
  [ "$status" -eq 0 ]
  [[ "$output" == *"Updated snap packages"* ]]
  refute_grep "apt " "${MOCK_CALLS_FILE}"
}

# ── _apt_pkg_installed ───────────────────────────────────────────────────────
# A package held with `apt-mark hold` reads `hi`, and it is installed: treating
# it as absent makes setup reinstall it, which apt refuses for a held package
# with a newer candidate.

@test "_apt_pkg_installed: an installed package (ii) is installed" {
  export MOCK_DPKG_STATUS_git="ii "
  run _apt_pkg_installed git
  [ "$status" -eq 0 ]
}

@test "_apt_pkg_installed: a held package (hi) is installed" {
  export MOCK_DPKG_STATUS_git="hi "
  run _apt_pkg_installed git
  [ "$status" -eq 0 ]
}

@test "_apt_pkg_installed: removed-config (rc), half-installed (iU) and absent are not installed" {
  export MOCK_DPKG_STATUS_git="rc "
  run _apt_pkg_installed git
  [ "$status" -eq 1 ]
  export MOCK_DPKG_STATUS_git="iU "
  run _apt_pkg_installed git
  [ "$status" -eq 1 ]
  export MOCK_DPKG_STATUS_git="hU "
  run _apt_pkg_installed git
  [ "$status" -eq 1 ]
  unset MOCK_DPKG_STATUS_git
  run _apt_pkg_installed git
  [ "$status" -eq 1 ]
}

@test "_apt_pkg_installed: a reinstall-required package (iiR, hiR) is not installed" {
  # dpkg sets the third Status-Abbrev column to R after a failed unpack. The
  # package is broken, so the guard must send it to apt install, not skip it.
  export MOCK_DPKG_STATUS_git=iiR
  run _apt_pkg_installed git
  [ "$status" -eq 1 ]
  export MOCK_DPKG_STATUS_git=hiR
  run _apt_pkg_installed git
  [ "$status" -eq 1 ]
}

# ── install_zsh_linux ────────────────────────────────────────────────────────

@test "install_zsh_linux: skips when zsh and zsh-doc are both installed" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_zsh="ii "
  export MOCK_DPKG_STATUS_zsh_doc="ii "
  run install_zsh_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  refute_grep "apt install" "${MOCK_CALLS_FILE}"
}

@test "install_zsh_linux: skips when zsh and zsh-doc are held" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_zsh="hi "
  export MOCK_DPKG_STATUS_zsh_doc="hi "
  run install_zsh_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  refute_grep "apt install" "${MOCK_CALLS_FILE}"
}

@test "install_zsh_linux: installs when zsh-doc is absent" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_zsh="ii "
  unset MOCK_DPKG_STATUS_zsh_doc
  run install_zsh_linux
  [ "$status" -eq 0 ]
  grep -q "apt install zsh zsh-doc" "${MOCK_CALLS_FILE}"
  # A clean update stays quiet; pairs with "install_zsh_linux warns when a source host is unreachable".
  [[ "$output" != *"apt update failed"* ]]
}

@test "install_zsh_linux: installs when zsh is in rc state" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_zsh="rc "
  # zsh-doc must read as installed here — otherwise its absence alone would
  # explain the guard failing, and the test would say nothing about `rc`.
  export MOCK_DPKG_STATUS_zsh_doc="ii "
  run install_zsh_linux
  [ "$status" -eq 0 ]
  grep -q "apt install zsh zsh-doc" "${MOCK_CALLS_FILE}"
}

@test "install_zsh_linux: propagates a failing apt install" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_zsh MOCK_DPKG_STATUS_zsh_doc
  export MOCK_APT_EXIT=1
  run install_zsh_linux
  [ "$status" -eq 1 ]
  [[ "$output" != *"Installed zsh"* ]]
}

@test "install_zsh_linux: warns but continues when apt update fails" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_zsh MOCK_DPKG_STATUS_zsh_doc
  local _stub_dir _old_path
  _stub_dir="$(_apt_stub_path 1 0)"
  _old_path="${PATH}"
  export PATH="${_stub_dir}:${PATH}"
  run install_zsh_linux
  export PATH="${_old_path}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"apt update failed"* ]]
  [[ "$output" == *"Installed zsh"* ]]
}

# An unreachable source host is only a W: line with exit 0 unless --error-on=any is
# passed, so a warning keyed on apt's exit status never fired for it.
@test "test_bug_apt_unreachable_host: install_zsh_linux warns when a source host is unreachable" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_zsh MOCK_DPKG_STATUS_zsh_doc
  export MOCK_APT_UPDATE_UNREACHABLE=1
  run install_zsh_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"apt update failed — package index may be stale"* ]]
  [[ "$output" == *"Installed zsh"* ]]
}

@test "test_bug_apt_unreachable_host: install_git_linux warns when a source host is unreachable" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_git
  export MOCK_APT_UPDATE_UNREACHABLE=1
  run install_git_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"apt update failed — package index may be stale"* ]]
  [[ "$output" == *"Installed git"* ]]
}

@test "install_zsh_linux: apt install zsh sees DEBIAN_FRONTEND=noninteractive" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_zsh MOCK_DPKG_STATUS_zsh_doc DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run install_zsh_linux
  [ "$status" -eq 0 ]
  grep -qE '^frontend: apt install zsh zsh-doc .*DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "install_zsh_linux: does not run dist-upgrade" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_zsh MOCK_DPKG_STATUS_zsh_doc
  run install_zsh_linux
  [ "$status" -eq 0 ]
  # Pin the install path as the reason dist-upgrade is absent. Without this,
  # the guard short-circuiting produces the same absence and the assertion
  # passes while proving nothing -- confirmed by mutation.
  grep -q "apt install zsh zsh-doc" "${MOCK_CALLS_FILE}"
  refute_grep "dist-upgrade" "${MOCK_CALLS_FILE}"
}

# ── install_git_linux ────────────────────────────────────────────────────────

@test "install_git_linux: skips when git is already installed" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_git="ii "
  run install_git_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  refute_grep "apt install" "${MOCK_CALLS_FILE}"
}

@test "install_git_linux: skips when git is held" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_git="hi "
  run install_git_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
  refute_grep "apt install" "${MOCK_CALLS_FILE}"
}

@test "install_git_linux: apt install git sees DEBIAN_FRONTEND=noninteractive" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_git DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run install_git_linux
  [ "$status" -eq 0 ]
  grep -qE '^frontend: apt install git .*DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "install_git_linux: installs when git is absent" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_git
  run install_git_linux
  [ "$status" -eq 0 ]
  grep -q "apt install git" "${MOCK_CALLS_FILE}"
  # A clean update stays quiet; pairs with "install_git_linux warns when a source host is unreachable".
  [[ "$output" != *"apt update failed"* ]]
}

@test "install_git_linux: installs when git is in rc state" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export MOCK_DPKG_STATUS_git="rc "
  run install_git_linux
  [ "$status" -eq 0 ]
  grep -q "apt install git" "${MOCK_CALLS_FILE}"
}

@test "install_git_linux: propagates a failing apt install" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_git
  export MOCK_APT_EXIT=1
  run install_git_linux
  [ "$status" -eq 1 ]
  [[ "$output" != *"Installed git"* ]]
}

@test "install_git_linux: warns but continues when PPA add fails" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_git
  export MOCK_ADD_APT_REPO_EXIT=1
  run install_git_linux
  [ "$status" -eq 0 ]
  [[ "$output" == *"PPA add failed"* ]]
  [[ "$output" == *"Installed git"* ]]
}

@test "install_git_linux: does not run dist-upgrade" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  unset MOCK_DPKG_STATUS_git
  run install_git_linux
  [ "$status" -eq 0 ]
  # See the zsh sibling: the install path must be pinned, or a short-circuiting
  # guard satisfies the absence assertion on its own.
  grep -q "apt install git" "${MOCK_CALLS_FILE}"
  refute_grep "dist-upgrade" "${MOCK_CALLS_FILE}"
}

# --- _apt_stale_signer_hosts ---

@test "_apt_stale_signer_hosts: resolute stale fixture yields docker host and NO_PUBKEY" {
  run _apt_stale_signer_hosts < "${REPO_ROOT}/tests/fixtures/apt/update-stale-rotated-resolute.txt"
  [ "$status" -eq 0 ]
  [ "$output" == "$(printf 'download.docker.com\tNO_PUBKEY')" ]
}

@test "_apt_stale_signer_hosts: fails closed when its awk program is missing" {
  # The copied root has the libs but not lib/apt_stale_signer_hosts.awk, and
  # DOTFILES_REPO_ROOT resolves from constants.sh's own location, so the real
  # repo's awk file is unreachable and nothing outside BATS_TEST_TMPDIR is read.
  local _root="${BATS_TEST_TMPDIR}/noawk"
  mkdir -p "${_root}/lib"
  cp "${REPO_ROOT}/lib/constants.sh" "${REPO_ROOT}/lib/linux_shared.sh" "${_root}/lib/"
  run bash -c '
    source "$1/lib/constants.sh"
    source "$1/lib/linux_shared.sh"
    log_error() { printf "ERR: %s\n" "$*" >&2; }
    _apt_stale_signer_hosts < "$2"
  ' _ "${_root}" "${REPO_ROOT}/tests/fixtures/apt/update-stale-rotated-resolute.txt"
  [ "$status" -ne 0 ]
  [[ "$output" == *"${_root}/lib/apt_stale_signer_hosts.awk"* ]]
}

@test "_apt_stale_signer_hosts: clean fixture yields no output" {
  run _apt_stale_signer_hosts < "${REPO_ROOT}/tests/fixtures/apt/update-clean-resolute.txt"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_apt_stale_signer_hosts: two stale hosts print in first-appearance order" {
  local _in="${BATS_TEST_TMPDIR}/two.txt"
  cat "${REPO_ROOT}/tests/fixtures/apt/update-stale-rotated-noble.txt" \
    "${REPO_ROOT}/tests/fixtures/apt/update-hashicorp-stale-rotated.txt" > "${_in}"
  run _apt_stale_signer_hosts < "${_in}"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" == "download.docker.com"$'\t'* ]]
  [[ "${lines[1]}" == "apt.releases.hashicorp.com"$'\t'* ]]
}

@test "_apt_stale_signer_hosts: every URL on a considered line contributes a host" {
  local _line _in="${BATS_TEST_TMPDIR}/line.txt"
  _line="$(command grep -m1 -E '^(W|E|Warning|Error):.*NO_PUBKEY' "${REPO_ROOT}/tests/fixtures/apt/update-stale-rotated-resolute.txt")"
  [ -n "${_line}" ]
  printf '%s\n' "${_line}" | sed -E 's#(https?://[^ ]+)#\1 https://second.example/x#' > "${_in}"
  run _apt_stale_signer_hosts < "${_in}"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "$output" == *"download.docker.com"* ]]
  [[ "$output" == *"second.example"* ]]
}

@test "_apt_signer_awk_list: joined value has no newline (BWK awk rejects one in -v)" {
  run _apt_signer_awk_list "${APT_SIGNER_PREFIXES[@]}"
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\n'* ]]
  [ "$output" == "W:|E:|Warning:|Error:" ]
  run _apt_signer_awk_list "${APT_SIGNER_TOKENS[@]}"
  [[ "$output" != *$'\n'* ]]
  [[ "$output" == "NO_PUBKEY|"*"|is no longer signed" ]]
}

# Real considered line from the stale fixture; the cases below derive from it with sed.
_stale_fixture_line() {
  command grep -m1 -E '^(W|E|Warning|Error):.*NO_PUBKEY' "${REPO_ROOT}/tests/fixtures/apt/update-stale-rotated-resolute.txt"
}

@test "_apt_stale_signer_hosts: line without a considered prefix yields nothing" {
  local _line
  _line="$(_stale_fixture_line | sed 's/^[A-Za-z]*: *//')"
  [[ "${_line}" == *"https://"* && "${_line}" == *NO_PUBKEY* ]]
  run _apt_stale_signer_hosts <<< "${_line}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_apt_stale_signer_hosts: prefix match is case-sensitive" {
  local _line
  _line="$(_stale_fixture_line | sed 's/^Warning:/WARNING:/')"
  [[ "${_line}" == "WARNING:"* && "${_line}" == *"https://"* ]]
  run _apt_stale_signer_hosts <<< "${_line}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_apt_stale_signer_hosts: considered line without a token yields nothing" {
  local _line
  _line="$(_stale_fixture_line | sed 's/NO_PUBKEY [0-9A-F]*//')"
  [[ "${_line}" == "Warning:"* && "${_line}" == *"https://"* && "${_line}" != *NO_PUBKEY* ]]
  run _apt_stale_signer_hosts <<< "${_line}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_apt_stale_signer_hosts: host is lowercased with userinfo and port removed" {
  local _line
  _line="$(_stale_fixture_line | sed 's#https://download.docker.com#https://user@DOWNLOAD.Docker.com:443#')"
  [[ "${_line}" == *"user@DOWNLOAD.Docker.com:443"* ]]
  run _apt_stale_signer_hosts <<< "${_line}"
  [ "$status" -eq 0 ]
  [ "$output" == "$(printf 'download.docker.com\tNO_PUBKEY')" ]
}

@test "_apt_stale_signer_hosts: CRLF line leaves no CR in a line-final host" {
  local _in="${BATS_TEST_TMPDIR}/crlf.txt"
  # The appended URL ends the line, so an unstripped CR would land in its host.
  printf '%s https://second.example\r\n' "$(_stale_fixture_line)" > "${_in}"
  run _apt_stale_signer_hosts < "${_in}"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[1]}" == "$(printf 'second.example\tNO_PUBKEY')" ]
}

@test "_apt_stale_signer_hosts: fails closed when the signer lists are undefined" {
  # Sources only linux_shared.sh, so lib/constants.sh's arrays are absent.
  run bash -c 'log_error() { printf "%s\n" "$*" >&2; }; source "$1/lib/linux_shared.sh"; _apt_stale_signer_hosts < "$1/tests/fixtures/apt/update-stale-rotated-resolute.txt"' _ "${REPO_ROOT}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"constants.sh"* ]]
}

# --- _apt_signer_remedy ---

# Asserts the remedy for $1 is exactly one line, rc 0, and leaves it in ${output}.
_remedy_one_line() {
  run _apt_signer_remedy "$1"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  # bats' lines drops empty lines, so also reject any embedded newline.
  [[ "$output" != *$'\n'* ]]
}

@test "_apt_signer_remedy: download.docker.com says re-run -t developer and names the pin to change" {
  _remedy_one_line download.docker.com
  [[ "$output" == *"-t developer"* ]]
  [[ "$output" == *"_GPG_FPR pin in lib/constants.sh"* ]]
}

@test "_apt_signer_remedy: every re-fetch host shares the docker remedy" {
  local _h _docker
  _remedy_one_line download.docker.com
  _docker="${output}"
  for _h in pkgs.k8s.io prod-cdn.packages.k8s.io pkg.cloudflareclient.com download.virtualbox.org cli.github.com; do
    _remedy_one_line "${_h}"
    [[ "$output" == *"-t developer"* ]]
    [ "$output" == "${_docker}" ]
  done
}

@test "_apt_signer_remedy: the retired teleport host gets no re-fetch remedy" {
  # -t developer no longer fetches the teleport key, so re-running it cannot fix one.
  _remedy_one_line deb.releases.teleport.dev
  [[ "$output" != *"-t developer"* ]]
  [[ "$output" == *"no remedy for this host"* ]]
}

@test "_apt_signer_remedy: nvidia.github.io names the keyring file to remove" {
  _remedy_one_line nvidia.github.io
  [[ "$output" == *"NVIDIA_CONTAINER_GPG_FPR"*"first"*"sudo rm /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg"* ]]
  [[ "$output" == *"-t developer"* ]]
}

@test "_apt_signer_remedy: packages.cloud.google.com names the source list to remove" {
  _remedy_one_line packages.cloud.google.com
  [[ "$output" == *"GOOGLE_CLOUD_GPG_FPR"*"first"*"sudo rm /etc/apt/sources.list.d/google-cloud-sdk.list"* ]]
  [[ "$output" == *"-t developer"* ]]
}

@test "_apt_signer_remedy: packages.opentofu.org stages, shows the fingerprint, then moves into place" {
  _remedy_one_line packages.opentofu.org
  [[ "$output" == *"mktemp -d"* ]]
  [[ "$output" == *'--show-keys "$d/ring"'* ]]
  [[ "$output" == *".gpg.new"* ]]
  [[ "$output" == *"/etc/apt/keyrings/opentofu-archive-keyring.gpg"* ]]
  # Quoted "$d/ring" proves $d stayed literal in the printed text.
  [[ "$output" == *'"$d/ring"'* ]]
  [[ "$output" == *"OPENTOFU_GPG_FPR"* ]]
  [[ "$output" == *"--export ${OPENTOFU_GPG_FPR}"* ]]
  [[ "$output" == *"packages.opentofu.org/opentofu/tofu/gpgkey"* ]]
}

# A short directory, as an operator's own mktemp gives: gpg 2.5 fails an import when the
# homedir is too long for its agent's socket name (about 104 bytes on macOS).
_short_tmp() {
  SHORT_TMP="$(mktemp -d /tmp/apt-gpg.XXXXXX)"
}

# Runs the printed staging command as an operator would, against a file that holds the
# pinned key and then another one: only the pinned key may reach the staged ring.
@test "_apt_signer_remedy: the opentofu staging command keeps only the pinned key" {
  local _sys="/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin" _gpg _cmd _d
  _gpg="$(PATH="${_sys}" command -v gpg)" || skip "gpg not installed"
  _short_tmp
  _d="${SHORT_TMP}"
  mkdir -p "${_d}/bin" "${_d}/tmp"
  /bin/ln -s "${_gpg}" "${_d}/bin/gpg"
  cat "${REPO_ROOT}/keys/microsoft.asc" "${REPO_ROOT}/keys/hashicorp.asc" > "${_d}/two.asc"
  printf '#!/usr/bin/env bash\nwhile (($#)); do [[ $1 == -o ]] && cat "%s" > "$2"; shift; done\n' "${_d}/two.asc" > "${_d}/bin/curl"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "${_d}/tmp" > "${_d}/bin/mktemp"
  /bin/chmod 755 "${_d}/bin/curl" "${_d}/bin/mktemp"
  /bin/chmod 700 "${_d}/tmp"
  OPENTOFU_GPG_FPR="${MS_GPG_FPR}" _remedy_one_line packages.opentofu.org
  _cmd="${output#*\`}"
  _cmd="${_cmd%%\`*}"
  [[ "${_cmd}" == d=* && "${_cmd}" != *sudo* ]]
  PATH="${_d}/bin:${_sys}" run bash -c "${_cmd}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"${MS_GPG_FPR}"* ]]
  [[ "$output" != *"${HASHICORP_GPG_FPR}"* ]]
  [ "$("${_gpg}" --homedir "${_d}/tmp" --batch --with-colons --show-keys "${_d}/tmp/ring" | grep -c '^pub:')" -eq 1 ]
}

# A vendor's new key is not the pinned one, so the staged ring is empty: following the
# text to its end must leave the installed keyring as it was.
@test "_apt_signer_remedy: the opentofu install command never installs an empty ring" {
  local _sys="/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin" _gpg _stage _install _d _key _want
  _gpg="$(PATH="${_sys}" command -v gpg)" || skip "gpg not installed"
  _short_tmp
  _d="${SHORT_TMP}"
  mkdir -p "${_d}/bin" "${_d}/etc"
  /bin/ln -s "${_gpg}" "${_d}/bin/gpg"
  printf '#!/usr/bin/env bash\nwhile (($#)); do [[ $1 == -o ]] && cat "${SERVED_KEY}" > "$2"; shift; done\n' > "${_d}/bin/curl"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "${_d}/tmp" > "${_d}/bin/mktemp"
  printf '#!/usr/bin/env bash\nexec "$@"\n' > "${_d}/bin/sudo"
  /bin/chmod 755 "${_d}/bin/curl" "${_d}/bin/mktemp" "${_d}/bin/sudo"
  OPENTOFU_GPG_FPR="${MS_GPG_FPR}" _remedy_one_line packages.opentofu.org
  _stage="${output#*\`}"
  _stage="${_stage%%\`*}"
  _install="${output%\`*}"
  _install="${_install##*\`}"
  # Every path the install command writes is moved into the fixture before it runs.
  _install="${_install//\/etc\/apt\/keyrings/${_d}/etc}"
  [[ "${_install}" == *"sudo install"* && "${_install}" != *" /etc/"* ]]
  # The matching key is the positive control: the same commands do replace the ring.
  for _key in hashicorp microsoft; do
    rm -rf "${_d:?}/tmp"
    mkdir -m 700 "${_d}/tmp"
    printf 'working-ring' > "${_d}/etc/opentofu-archive-keyring.gpg"
    SERVED_KEY="${REPO_ROOT}/keys/${_key}.asc" PATH="${_d}/bin:${_sys}" run bash -c "${_stage}
${_install}"
    _want=unchanged
    [[ "$(head -c 12 "${_d}/etc/opentofu-archive-keyring.gpg" | tr -d '\0')" == "working-ring" ]] || _want=replaced
    [ -s "${_d}/etc/opentofu-archive-keyring.gpg" ]
    case "${_key}" in
      hashicorp) [ "${_want}" = "unchanged" ] ;;
      microsoft) [ "${_want}" = "replaced" ] ;;
    esac
  done
}

@test "_apt_signer_remedy: packages.microsoft.com names both keys and pins" {
  _remedy_one_line packages.microsoft.com
  [[ "$output" == *"keys/microsoft.asc and MS_GPG_FPR "*"keys/microsoft-2025.asc and MS_2025_GPG_FPR "* ]]
  [[ "$output" == *"keys/microsoft.asc"* ]]
}

@test "_apt_signer_remedy: download.opensuse.org points at ALBERT_GPG_FPR" {
  _remedy_one_line download.opensuse.org
  [[ "$output" == *"ALBERT_GPG_FPR"* ]]
}

@test "_apt_signer_remedy: an unknown host gets the no-remedy text" {
  _remedy_one_line example.invalid
  [[ "$output" == *"no remedy for this host"* ]]
}

@test "_apt_signer_remedy: apt.releases.hashicorp.com has no arm and falls to the unknown text" {
  local _unknown
  _remedy_one_line example.invalid
  _unknown="${output}"
  _remedy_one_line apt.releases.hashicorp.com
  [ "$output" == "${_unknown}" ]
}

@test "_apt_signer_remedy: pkgs.superlogical.com says re-run -t developer, which re-fetches the rex key" {
  _remedy_one_line pkgs.superlogical.com
  [[ "$output" == *"./setup_env.sh -t developer"* ]]
  [[ "$output" == *"re-fetches"* ]]
  [[ "$output" != *"no remedy for this host"* ]]
}
