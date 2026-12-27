#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_setup_env
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  export MOCK_ID_U=1000
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}/software_downloads"
  # Seed a rustup at the path _install_rustup_rs guards on, at SETUP scope. Without
  # it every _install_ubuntu_rust test enters the install path against a fake HOME
  # and attempts to download rustup-init -- tdd.md E2, a test whose FAILING branch
  # reaches outside the repo. Setup scope rather than per-test, so the trap is not
  # re-armed by the next test added to this file. These tests are about Rust
  # CONFIGURATION; _install_rustup_rs has its own tests, which drive the seams.
  mkdir -p "${HOME}/.cargo/bin"
  cp "${REPO_ROOT}/tests/mocks/rustup" "${HOME}/.cargo/bin/rustup"
  chmod +x "${HOME}/.cargo/bin/rustup"
  # Same rule, one release-binary helper over: _RELEASE_BIN_DIR at SETUP
  # scope so a future HAS_DEVTOOLS=1 test that forgets to stub
  # _install_ubuntu_tflint/_install_ubuntu_tfsec cannot reach real
  # /usr/local/bin -- _install_pinned_release_binary has its own tests in
  # release_binary.bats, which drive the seams.
  export _RELEASE_BIN_DIR="${BATS_TEST_TMPDIR}/release-bin"
  mkdir -p "${_RELEASE_BIN_DIR}"
  # Same rule for the edge block of _install_ubuntu_gui_tools: it reads and
  # writes an apt sources dir and a keyring, and tests/mocks/sudo execs real
  # commands, so without these the edge block would touch the real /etc/apt and
  # /usr/share/keyrings. (albert is seamed via the _APT_* variables below.)
  # _install_ubuntu_nvidia reads daemon.json through sudo cat (tests/mocks/sudo
  # execs the real cat): without this, every nvidia test that forgets its own
  # fixture reads the host's real /etc/docker/daemon.json. Setup scope, so a new
  # test cannot re-arm the trap.
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/nvidia-setup-daemon.json"
  printf '{}\n' > "${_OVERRIDE_DOCKER_DAEMON_JSON}"
  export _EDGE_SOURCES_DIR="${BATS_TEST_TMPDIR}/apt-sources"
  export _EDGE_BOOTSTRAP_KEYRING="${BATS_TEST_TMPDIR}/edge-bootstrap.gpg"
  mkdir -p "${_EDGE_SOURCES_DIR}"
  # _build_pinned_keyring builds in a temp dir under this root; seamed so tests
  # can assert nothing is left behind and never touch the system temp dir.
  export _APT_KEY_TMP_ROOT="${BATS_TEST_TMPDIR}/apt-key-tmp"
  mkdir -p "${_APT_KEY_TMP_ROOT}"
  # _install_ubuntu_albert writes a source, a keyring and removes legacy files;
  # tests/mocks/sudo execs real commands, so without these it would touch the
  # real /etc/apt and /usr/share/keyrings.
  export _APT_SOURCES_DIR="${BATS_TEST_TMPDIR}/albert-sources"
  export _APT_TRUSTED_DIR="${BATS_TEST_TMPDIR}/albert-trusted"
  export _APT_KEYRINGS_DIR="${BATS_TEST_TMPDIR}/albert-keyrings"
  mkdir -p "${_APT_SOURCES_DIR}" "${_APT_TRUSTED_DIR}" "${_APT_KEYRINGS_DIR}"
  # _install_ubuntu_hashicorp's hand-written-source check reads this file; point
  # it at a path nothing creates so a box whose real sources.list names HashiCorp
  # cannot change a test's output.
  export _APT_SOURCES_LIST="${BATS_TEST_TMPDIR}/no-sources.list"
  # _install_ubuntu_powershell verifies packages-microsoft-prod.deb before
  # installing it. tests/mocks/gpg cannot verify anything, so point the seam at
  # the real gpg, and have the wget mock hand back the real signed .deb. The
  # test that needs an unverifiable download unsets MOCK_WGET_FILE itself.
  _MS_GPG_BIN="$(PATH="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')" command -v gpg)"
  export _MS_GPG_BIN="${_MS_GPG_BIN:-/nonexistent/gpg}"
  export MOCK_WGET_FILE="${REPO_ROOT}/tests/fixtures/packages-microsoft-prod.deb"
  # Microsoft's .deb stores GNU-format member names, which Apple's /usr/bin/ar
  # cannot extract (it prints an error and still exits 0). The verifier only
  # runs on Ubuntu, so on a Mac without GNU ar (Homebrew binutils' gar) the
  # verifier tests skip, and the install-flow tests stub the verifier so they
  # still exercise what happens after it.
  _MS_GNU_AR=""
  if ar --version 2>/dev/null | grep -q 'GNU ar'; then
    _MS_GNU_AR="ar"
  elif command -v gar > /dev/null 2>&1; then
    _MS_GNU_AR="gar"
  fi
  if [[ -n "${_MS_GNU_AR}" ]]; then
    export _MS_AR_BIN="${_MS_GNU_AR}"
  elif [[ "$(uname -s)" == "Darwin" ]]; then
    # Only on a Mac: elsewhere a missing GNU ar must fail, not skip, or a CI
    # image without binutils would silently drop every verifier test.
    _ms_verify_deb() { return 0; }
  fi
  # Default _PWSH_BIN to a path that cannot resolve, at SETUP scope. Without
  # it, a test that forgets its own override resolves the LITERAL `pwsh` --
  # and this Mac has a real /opt/homebrew/bin/pwsh, so that test would
  # silently take the early-return "already installed" branch and assert
  # nothing about the install path it meant to exercise.
  export _PWSH_BIN="${BATS_TEST_TMPDIR}/nonexistent-pwsh"
  # Go installs into _GO_INSTALL_ROOT, stamps into _DL_STAMP_DIR and extracts
  # under _DL_TMP_ROOT. tests/mocks/sudo execs real commands, so without these a
  # go test would write the real /usr/local/go. tar is the real one: the mock
  # only records, and the swap tests need a tree to move.
  export _GO_INSTALL_ROOT="${BATS_TEST_TMPDIR}/go-root"
  export _DL_STAMP_DIR="${BATS_TEST_TMPDIR}/stamps"
  export _DL_TMP_ROOT="${BATS_TEST_TMPDIR}/dl-tmp"
  mkdir -p "${_GO_INSTALL_ROOT}" "${_DL_TMP_ROOT}"
  _GO_CLEAN_PATH="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')"
  _DL_TAR_BIN="$(PATH="${_GO_CLEAN_PATH}" command -v tar)"
  export _DL_TAR_BIN="${_DL_TAR_BIN:-/nonexistent/tar}"
  # k8s_tools installs through _install_fetched_binary, which writes under
  # _DL_BIN_DIR (default /usr/local/bin) via the exec-ing sudo mock, and
  # hashicorp's migration removes stamped copies from the same directory.
  # unzip and zip are the real ones: the mocks only record.
  export _DL_BIN_DIR="${BATS_TEST_TMPDIR}/dl-bin"
  mkdir -p "${_DL_BIN_DIR}"
  _DL_UNZIP_BIN="$(PATH="${_GO_CLEAN_PATH}" command -v unzip)"
  export _DL_UNZIP_BIN="${_DL_UNZIP_BIN:-/nonexistent/unzip}"
  _ZIP_BIN="$(PATH="${_GO_CLEAN_PATH}" command -v zip)"
  _ZIP_BIN="${_ZIP_BIN:-/nonexistent/zip}"
  # _install_ubuntu_docker and _install_ubuntu_nvidia fetch keyrings through
  # _install_apt_keyring and write a docker source list; tests/mocks/sudo execs
  # real commands, so these keep every write under the test tmpdir. The gpg stub
  # holds whatever fingerprint it is asked for unless MOCK_GPG_HAS_FPR names one.
  export _APT_KEY_GPG_BIN="${REPO_ROOT}/tests/mocks/gpg-keyring"
  export _DOCKER_KEYRING="${BATS_TEST_TMPDIR}/docker-keyrings/docker.asc"
  export _DOCKER_SOURCES_LIST="${BATS_TEST_TMPDIR}/docker.list"
  # There is no usermod mock, and the real one would run against the invoking
  # account. A shim directory on PATH holds a usermod that succeeds and an apt
  # wrapper that fails only for the packages named in SHIM_APT_FAIL_PKGS.
  # _nvidia_dpkg_shim writes a dpkg shim here lazily, per test.
  export SHIM_DIR="${BATS_TEST_TMPDIR}/shims"
  mkdir -p "${SHIM_DIR}"
  printf '#!/usr/bin/env bash\nprintf "usermod %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit "${SHIM_USERMOD_EXIT:-0}"\n' > "${SHIM_DIR}/usermod"
  cat > "${SHIM_DIR}/apt" << SHIM
#!/usr/bin/env bash
read -ra _fail_pkgs <<< "\${SHIM_APT_FAIL_PKGS:-}"
for _a in "\$@"; do
  for _p in "\${_fail_pkgs[@]}"; do
    if [[ "\${_a}" == "\${_p}" ]]; then
      printf 'apt %s\n' "\$*" >> "\${MOCK_CALLS_FILE}"
      exit 100
    fi
  done
done
exec "${REPO_ROOT}/tests/mocks/apt" "\$@"
SHIM
  # cloud_tools installs cloudflare-warp through apt-get, so it needs the same
  # per-package failure wrapper.
  sed 's#tests/mocks/apt"#tests/mocks/apt-get"#' "${SHIM_DIR}/apt" > "${SHIM_DIR}/apt-get"
  # A real flatpak is installed on this box and tests/mocks/sudo execs real
  # commands, so without a shim `sudo flatpak ...` reaches the real binary
  # (tdd.md E2). SHIM_FLATPAK_REMOTE_EXIT / SHIM_FLATPAK_EXIT drive failures.
  cat > "${SHIM_DIR}/flatpak" << 'SHIM'
#!/usr/bin/env bash
printf 'flatpak %s\n' "$*" >> "${MOCK_CALLS_FILE}"
case "$1" in
  remote-add) exit "${SHIM_FLATPAK_REMOTE_EXIT:-0}" ;;
  install) exit "${SHIM_FLATPAK_EXIT:-0}" ;;
esac
exit 0
SHIM
  # Per-argument failure wrappers, so one sub-install can fail on its own while
  # its siblings succeed: SHIM_SNAP_FAIL_ARGS / SHIM_TEE_FAIL_ARGS fail only a call
  # whose arguments contain that substring, and otherwise exec the repo mock.
  local _b
  for _b in snap tee; do
    cat > "${SHIM_DIR}/${_b}" << SHIM
#!/usr/bin/env bash
_failvar=SHIM_${_b^^}_FAIL_ARGS
if [[ -n "\${!_failvar:-}" && "\$*" == *"\${!_failvar}"* ]]; then
  cat > /dev/null 2>&1 < /dev/null
  printf '${_b} %s\\n' "\$*" >> "\${MOCK_CALLS_FILE}"
  exit 1
fi
exec "${REPO_ROOT}/tests/mocks/${_b}" "\$@"
SHIM
  done
  /bin/chmod +x "${SHIM_DIR}/usermod" "${SHIM_DIR}/apt" "${SHIM_DIR}/apt-get" "${SHIM_DIR}/flatpak" "${SHIM_DIR}/snap" "${SHIM_DIR}/tee"
  PATH="${SHIM_DIR}:${PATH}"
  # Truncate AFTER seeding: cp and chmod are pass-through mocks that log their own
  # invocation, so the seed writes a line containing "rustup" into the call log and
  # breaks any test asserting that string is absent. Every test already assumes it
  # starts from an empty log; this makes that invariant explicit rather than luck.
  : > "${MOCK_CALLS_FILE}"
}

teardown() {
  assert_no_real_root_paths || return 1
  rm -f "${MOCK_CALLS_FILE:-}"
}

# Writes a stub pwsh binary and prints its own file path (not a directory --
# the name says so). `_rc` is the exit status the stub returns when RUN -- 0
# for "pwsh already works", nonzero for "pwsh resolves but does not run",
# which is the distinction _install_ubuntu_powershell's guard exists to make
# (a `command -v`-only guard cannot see it: the file exists and is executable
# either way). "pwsh is absent entirely" needs no call to this helper at all
# -- setup()'s own _PWSH_BIN default already points at a path nothing creates.
_pwsh_stub_bin() {
  local _rc="${1:-0}" _dir
  _dir="$(mktemp -d -p "${BATS_TEST_TMPDIR}")"
  cat > "${_dir}/pwsh" << EOF
#!/usr/bin/env bash
exit ${_rc}
EOF
  # /bin/chmod, not the mocked `chmod` load_mocks put ahead of it on PATH --
  # that mock is a pass-through that ALSO logs to MOCK_CALLS_FILE, which
  # would pollute the very log a caller asserting "nothing was called" reads.
  /bin/chmod +x "${_dir}/pwsh"
  printf '%s/pwsh' "${_dir}"
}

# Writes a pwsh stub that sleeps past any sane probe timeout before exiting
# 0, and prints its own path. Simulates the half-installed hang state
# _PWSH_PROBE_TIMEOUT exists to bound -- driving a genuinely indefinite hang
# is not practical in a unit test, so the test that uses this measures
# wall-clock time to prove the probe was actually killed rather than run to
# completion. The stub calls /bin/sleep by absolute path, not a bare
# `sleep` lookup -- this file's setup() calls load_mocks, and
# tests/mocks/sleep is a pass-through fake that returns instantly without
# sleeping (shell.md: a PATH mock shadows the binary your own stub needs,
# not just the caller's), which would make the hang this helper exists to
# simulate impossible to produce.
_pwsh_hanging_stub_bin() {
  local _sleep_secs="${1:-5}" _dir
  _dir="$(mktemp -d -p "${BATS_TEST_TMPDIR}")"
  cat > "${_dir}/pwsh" << EOF
#!/usr/bin/env bash
/bin/sleep ${_sleep_secs}
exit 0
EOF
  /bin/chmod +x "${_dir}/pwsh"
  printf '%s/pwsh' "${_dir}"
}

# ── _install_ubuntu_base_packages ────────────────────────────────────────────

@test "_install_ubuntu_base_packages: installs hwe-24.04" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "apt install.*linux-generic-hwe-24.04" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_workstation: HAS_SNAP installs workstation snap packages" {
  export NOBLE=1
  unset RESOLUTE
  export HAS_SNAP=1
  run _install_ubuntu_workstation
  [ "$status" -eq 0 ]
  grep -q "snap install" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: RESOLUTE installs hwe-26.04" {
  export RESOLUTE=1
  unset NOBLE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "apt install.*linux-generic-hwe-26.04" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: unsupported Ubuntu version returns 1" {
  unset NOBLE RESOLUTE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unsupported Ubuntu version"* ]]
}

# Tri-state: 0 clean, 1 unsupported release, 2 an install failed.
@test "_install_ubuntu_base_packages: clean run returns 0 with no warning" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  cd "${REPO_ROOT}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  [[ "$output" != *"base:"*"failed"* ]]
}

@test "_install_ubuntu_base_packages: failed common list returns 2 and names it" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  cd "${REPO_ROOT}"
  export MOCK_XARGS_EXIT=1
  run _install_ubuntu_base_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"base: common list failed"* ]]
  # Both lists must be attempted and both failures recorded: the common list
  # failing must not short-circuit the release list.
  [[ "$output" == *"base: release list failed"* ]]
  [ "$(grep -c '^xargs ' "${MOCK_CALLS_FILE}")" -eq 2 ]
}

@test "_install_ubuntu_base_packages: only the release list failing is named alone" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  local _d="${BATS_TEST_TMPDIR}/commononly"
  mkdir -p "${_d}"
  printf 'build-essential\n' > "${_d}/ubuntu_common_packages.txt"
  cd "${_d}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"base: release list failed"* ]]
  [[ "$output" != *"base: common list failed"* ]]
  # Positive control: the common list's install really ran.
  [ "$(grep -c '^xargs ' "${MOCK_CALLS_FILE}")" -eq 1 ]
}

# math-proofs needs gdb on every Linux host to backtrace native crashes
# (a lean4lean segfault on claude, 2026-12-21), and terraform_ansible reads
# post-quantum handshake captures with tshark (ADR-0103). Both ride the common
# list that every Ubuntu release installs, not a release list, nor the
# workstation list, which cruncher (no HAS_SNAP) never reads.
@test "_install_ubuntu_base_packages: gdb and tshark reach the install on 24.04 and 26.04" {
  unset HAS_SNAP
  cd "${REPO_ROOT}"
  local _rel _pkg
  for _rel in NOBLE RESOLUTE; do
    unset NOBLE RESOLUTE
    export "${_rel}=1"
    : > "${MOCK_CALLS_FILE}"
    run _install_ubuntu_base_packages
    [ "$status" -eq 0 ]
    # Positive control: the list really fed the mock, so a missing package is a real absence.
    grep -qx 'xargs-stdin build-essential' "${MOCK_CALLS_FILE}"
    for _pkg in gdb tshark; do
      grep -qx "xargs-stdin ${_pkg}" "${MOCK_CALLS_FILE}" || {
        printf '%s not installed under %s\n' "${_pkg}" "${_rel}" >&2
        return 1
      }
    done
  done
}

@test "_install_ubuntu_base_packages: failed hwe kernel install returns 2" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  cd "${REPO_ROOT}"
  export MOCK_APT_FAIL_SUBCMD=install
  run _install_ubuntu_base_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"base: hwe kernel failed"* ]]
  # Positive control: the package lists were still attempted.
  grep -q "^xargs " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: apt update failure warns exactly once and is not a failure" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  cd "${REPO_ROOT}"
  export MOCK_APT_FAIL_SUBCMD=update
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "${output}" | grep -c 'apt update reported errors')" -eq 1 ]
  grep -q "^xargs " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: a missing package list is a failure" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  local _empty="${BATS_TEST_TMPDIR}/nolists"
  mkdir -p "${_empty}"
  cd "${_empty}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"base: common list failed"* ]]
}

@test "_install_ubuntu_base_packages: a package list with no packages is not a failure" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  local _d="${BATS_TEST_TMPDIR}/emptylists"
  mkdir -p "${_d}"
  printf '# only a comment\n' > "${_d}/ubuntu_common_packages.txt"
  printf '# only a comment\n' > "${_d}/ubuntu_2404_packages.txt"
  cd "${_d}"
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
}

@test "install_ubuntu_packages: base rc 2 is named and every later step still runs" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  _install_ubuntu_base_packages() { return 2; }
  local _s
  for _s in inotify kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools misc; do
    eval "_install_ubuntu_${_s}() { printf 'ran ${_s}\\n' >> \"\${MOCK_CALLS_FILE}\"; }"
  done
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"ubuntu packages: failed: base"* ]]
  [ "$(grep -c '^ran ' "${MOCK_CALLS_FILE}")" -eq 17 ]
}

@test "install_ubuntu_packages: real base with a failed install is named and later steps run" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  unset RESOLUTE HAS_SNAP
  cd "${REPO_ROOT}"
  export MOCK_XARGS_EXIT=1
  local _s
  for _s in inotify kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools misc; do
    eval "_install_ubuntu_${_s}() { printf 'ran ${_s}\\n' >> \"\${MOCK_CALLS_FILE}\"; }"
  done
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"ubuntu packages: failed: base"* ]]
  [ "$(grep -c '^ran ' "${MOCK_CALLS_FILE}")" -eq 17 ]
}

@test "install_ubuntu_packages: base rc 1 stops before any later step" {
  unset MACOS NOBLE RESOLUTE
  export LINUX=1 UBUNTU=1
  local _s
  for _s in inotify kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools misc; do
    eval "_install_ubuntu_${_s}() { printf 'ran ${_s}\\n' >> \"\${MOCK_CALLS_FILE}\"; }"
  done
  : > "${MOCK_CALLS_FILE}"
  run install_ubuntu_packages
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unsupported Ubuntu version"* ]]
  run grep -c '^ran ' "${MOCK_CALLS_FILE}"
  [ "$output" -eq 0 ]
}

@test "_install_ubuntu_base_packages: NOBLE uses nala for package installs" {
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "nala install" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: RESOLUTE uses nala for package installs" {
  export RESOLUTE=1
  unset NOBLE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "nala install" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: nala install uses DEBIAN_FRONTEND=noninteractive" {
  # Regression: without DEBIAN_FRONTEND=noninteractive, dpkg post-install scripts
  # (e.g. iperf3 daemon prompt) pop up ncurses dialogs that freeze WSL2 sessions.
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "DEBIAN_FRONTEND=noninteractive.*nala install" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: apt install uses DEBIAN_FRONTEND=noninteractive" {
  # Same regression: hwe kernel install can also trigger debconf prompts.
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  grep -q "DEBIAN_FRONTEND=noninteractive.*apt install" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_base_packages: comment lines are not passed to nala" {
  # Regression: xargs -a fed comment lines straight to nala, and a comment
  # containing '--user' produced 'No such option: --user', aborting the whole
  # common-package install. Comments and blank lines must be filtered out.
  cd "${REPO_ROOT}"
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  # Real packages reach the install command...
  grep -q "xargs-stdin build-essential" "${MOCK_CALLS_FILE}"
  # ...but comment tokens (e.g. '--user' from the PEP 668 note) do not.
  run grep "xargs-stdin .*--user" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

# One bracketed line per xargs invocation; every one must carry the options after
# `nala install` and before -y, so a dropped -o or a misplaced array fails.
_NALA_CONFFILE_ARGV='argv: xargs [-r][sudo][DEBIAN_FRONTEND=noninteractive][nala][install][-o][Dpkg::Options::=--force-confdef][-o][Dpkg::Options::=--force-confold][-y]'

@test "conffile argv: noble base install passes the conffile options on every nala call" {
  cd "${REPO_ROOT}"
  export NOBLE=1
  unset RESOLUTE HAS_SNAP
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path xargs)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  [ "$(grep -c '^argv: xargs ' "${MOCK_CALLS_FILE}")" -eq 2 ]
  [ "$(grep -cxF "${_NALA_CONFFILE_ARGV}" "${MOCK_CALLS_FILE}")" -eq 2 ]
}

@test "conffile argv: resolute base install passes the conffile options on every nala call" {
  cd "${REPO_ROOT}"
  export RESOLUTE=1
  unset NOBLE HAS_SNAP
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path xargs)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_base_packages
  [ "$status" -eq 0 ]
  [ "$(grep -c '^argv: xargs ' "${MOCK_CALLS_FILE}")" -eq 2 ]
  [ "$(grep -cxF "${_NALA_CONFFILE_ARGV}" "${MOCK_CALLS_FILE}")" -eq 2 ]
}

@test "conffile argv: workstation install passes the conffile options on its nala call" {
  cd "${REPO_ROOT}"
  export NOBLE=1 HAS_SNAP=1
  unset RESOLUTE
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path xargs)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_workstation
  [ "$status" -eq 0 ]
  # Two xargs calls: the nala package install and the snap install (no apt, no options).
  [ "$(grep -c '^argv: xargs ' "${MOCK_CALLS_FILE}")" -eq 2 ]
  [ "$(grep -cxF "${_NALA_CONFFILE_ARGV}" "${MOCK_CALLS_FILE}")" -eq 1 ]
}

@test "conffile argv: powershell apt install gets the conffile options in order" {
  _PWSH_BIN="$(_pwsh_stub_bin 1)"
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  grep -qxF 'argv: apt [install][-o][Dpkg::Options::=--force-confdef][-o][Dpkg::Options::=--force-confold][powershell][-y]' "${MOCK_CALLS_FILE}"
}

# A scratch directory holding the two workstation lists, so one can be removed
# without touching the repo's own.
_ws_dir() {
  mkdir -p "${BATS_TEST_TMPDIR}/ws"
  printf 'font-manager\n' > "${BATS_TEST_TMPDIR}/ws/ubuntu_workstation_packages.txt"
  printf 'vlc\n' > "${BATS_TEST_TMPDIR}/ws/ubuntu_workstation_snap_packages.txt"
  cd "${BATS_TEST_TMPDIR}/ws" || return 1
  export HAS_SNAP=1
}

@test "_install_ubuntu_workstation: clean run returns 0" {
  _ws_dir
  run _install_ubuntu_workstation
  [ "$status" -eq 0 ]
  grep -q "xargs-stdin font-manager" "${MOCK_CALLS_FILE}"
  grep -q "xargs-stdin vlc" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_workstation: an unreadable snap list returns 1 after the package list was installed" {
  _ws_dir
  rm "${BATS_TEST_TMPDIR}/ws/ubuntu_workstation_snap_packages.txt"
  run --separate-stderr _install_ubuntu_workstation
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"workstation: snap list failed"* ]]
  grep -q "xargs-stdin font-manager" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_workstation: an unreadable package list returns 1 and the snap list is still installed" {
  _ws_dir
  rm "${BATS_TEST_TMPDIR}/ws/ubuntu_workstation_packages.txt"
  run --separate-stderr _install_ubuntu_workstation
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"workstation: package list failed"* ]]
  grep -q "xargs-stdin vlc" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_workstation: a failing snap install returns 1" {
  _ws_dir
  export MOCK_XARGS_EXIT=1
  run --separate-stderr _install_ubuntu_workstation
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"workstation: snap list failed"* ]]
}

@test "_install_ubuntu_workstation: a snap list holding only comments is an empty list, not a failure" {
  _ws_dir
  printf '# nothing yet\n\n' > "${BATS_TEST_TMPDIR}/ws/ubuntu_workstation_snap_packages.txt"
  run --separate-stderr _install_ubuntu_workstation
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"workstation:"* ]]
  # Positive control: the package list ran.
  grep -q "xargs-stdin font-manager" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_workstation: HAS_SNAP uses nala for workstation packages" {
  cd "${REPO_ROOT}"
  export NOBLE=1
  export HAS_SNAP=1
  unset RESOLUTE
  run _install_ubuntu_workstation
  [ "$status" -eq 0 ]
  [[ "$output" == *"Installing workstation packages"* ]]
  grep -q "xargs-stdin font-manager" "${MOCK_CALLS_FILE}"
}

# ── _install_ubuntu_brew_packages (pyenv via brew) ───────────────────────────

@test "_install_ubuntu_brew_packages: installs pyenv via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -qxF "brew install pyenv" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs pyenv-virtualenv via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install pyenv-virtualenv" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs uv via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -qx "brew install uv" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs checkov via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -qx "brew install checkov" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: does not call pyenv.run curl installer" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  run grep "pyenv.run" "${MOCK_CALLS_FILE:-/dev/null}"
  [ "$status" -ne 0 ]
}

# Writes a pwsh stub with an ABSOLUTE shebang (`#!/bin/bash`, not `#!/usr/bin/env
# bash`), and prints its own path. The two tests below scope PATH to a dir
# containing no `timeout` at all, to exercise _pwsh_probe_runs' timeout-absent
# ELSE branch directly (T1's approach in doctor_dev_tools.bats, for the
# sibling probe). `#!/usr/bin/env bash` (what _pwsh_stub_bin and
# _pwsh_hanging_stub_bin above use) needs `env` to resolve `bash` via THAT
# same restricted PATH and fails with rc 127 ("env: bash: No such file or
# directory") -- measured directly before writing these tests. An absolute
# shebang is resolved by the kernel exec, never by a PATH search, so it is
# unaffected by how narrow the invoking PATH is.
_pwsh_absolute_shebang_stub_bin() {
  local _rc="${1:-0}" _dir
  _dir="$(mktemp -d -p "${BATS_TEST_TMPDIR}")"
  cat > "${_dir}/pwsh" << EOF
#!/bin/bash
exit ${_rc}
EOF
  /bin/chmod +x "${_dir}/pwsh"
  printf '%s/pwsh' "${_dir}"
}

# ── _pwsh_probe_runs: the timeout-absent fallback branch, direct ───────────

@test "_pwsh_probe_runs: the timeout-absent fallback still succeeds when pwsh runs" {
  # Called directly, not through _install_ubuntu_powershell, which would
  # drag in wget/dpkg/apt and obscure which branch of the probe ran.
  local _no_timeout_dir="${BATS_TEST_TMPDIR}/no_timeout_ok"
  mkdir -p "${_no_timeout_dir}"
  _PWSH_BIN="$(_pwsh_absolute_shebang_stub_bin 0)"

  PATH="${_no_timeout_dir}" run _pwsh_probe_runs
  [ "$status" -eq 0 ]
}

@test "_pwsh_probe_runs: the timeout-absent fallback still fails when pwsh does not run" {
  # Companion negative case -- the fallback must discriminate a genuine
  # failure, not vacuously report success for every pwsh. Without this
  # pair, the ELSE branch (lib/linux_ubuntu.sh's _pwsh_probe_runs) is
  # executed by zero tests: `command -v timeout` resolves on every machine
  # this suite runs on, so nothing before this pair ever took it.
  local _no_timeout_dir="${BATS_TEST_TMPDIR}/no_timeout_fail"
  mkdir -p "${_no_timeout_dir}"
  _PWSH_BIN="$(_pwsh_absolute_shebang_stub_bin 1)"

  PATH="${_no_timeout_dir}" run _pwsh_probe_runs
  [ "$status" -ne 0 ]
}

# ── _ms_verify_deb ───────────────────────────────────────────────────────────
#
# packages-microsoft-prod.deb carries a debsig origin signature (_gpgorigin):
# Microsoft's release key signed debian-binary + control.tar.gz + data.tar.gz,
# concatenated. The fixture is the real 1.2-ubuntu24.04 .deb, so the pass case
# is checked against Microsoft's actual signature and the vendored key.
_ms_fixture="${BATS_TEST_DIRNAME}/../fixtures/packages-microsoft-prod.deb"

# _ms_rebuild_deb <out> <members...> -- re-archives the fixture's members
# (optionally modified in ${BATS_TEST_TMPDIR}/m) into <out>.
_ms_unpack() {
  mkdir -p "${BATS_TEST_TMPDIR}/m"
  (cd "${BATS_TEST_TMPDIR}/m" && "${_MS_AR_BIN}" x "${_ms_fixture}")
}
_ms_rebuild_deb() {
  local _out="$1"; shift
  (cd "${BATS_TEST_TMPDIR}/m" && "${_MS_AR_BIN}" rc "${_out}" "$@")
}

_ms_require_gnu_ar() {
  [[ -n "${_MS_GNU_AR}" ]] && return 0
  [[ "$(uname -s)" == "Darwin" ]] && skip "no GNU ar: Apple's ar cannot read the GNU member names in Microsoft's .deb; the verifier runs on Ubuntu only"
  printf 'GNU ar (binutils) is required to test _ms_verify_deb off macOS\n' >&2
  return 1
}

@test "_ms_verify_deb accepts the real Microsoft-signed .deb" {
  _ms_require_gnu_ar
  run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 0 ]
}

# Microsoft signs the packages of releases from 2025 on with its newer key.
@test "_ms_verify_deb accepts the real 26.04 .deb, signed by the 2025 key" {
  _ms_require_gnu_ar
  _ms_fixture="${BATS_TEST_DIRNAME}/../fixtures/packages-microsoft-prod-26.04.deb"
  run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 0 ]
  # The 2025 key is what verifies it, and a change to the data still fails.
  _MS_KEY_PATH="${REPO_ROOT}/keys/microsoft.asc" run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 1 ]
  _ms_unpack
  printf 'X' >> "${BATS_TEST_TMPDIR}/m/data.tar.gz"
  _ms_rebuild_deb "${BATS_TEST_TMPDIR}/tampered.deb" debian-binary control.tar.gz data.tar.gz _gpgorigin
  run _ms_verify_deb "${BATS_TEST_TMPDIR}/tampered.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not verify"* ]]
}

@test "_ms_verify_deb rejects a .deb whose data was changed after signing" {
  _ms_require_gnu_ar
  _ms_unpack
  printf 'X' >> "${BATS_TEST_TMPDIR}/m/data.tar.gz"
  _ms_rebuild_deb "${BATS_TEST_TMPDIR}/tampered.deb" debian-binary control.tar.gz data.tar.gz _gpgorigin
  run _ms_verify_deb "${BATS_TEST_TMPDIR}/tampered.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not verify"* ]]
}

@test "_ms_verify_deb rejects an unsigned .deb" {
  _ms_require_gnu_ar
  _ms_unpack
  _ms_rebuild_deb "${BATS_TEST_TMPDIR}/unsigned.deb" debian-binary control.tar.gz data.tar.gz
  run _ms_verify_deb "${BATS_TEST_TMPDIR}/unsigned.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no signature"* ]]
}

@test "_ms_verify_deb rejects a signature from a key other than Microsoft's" {
  _ms_require_gnu_ar
  # A throwaway key signs the same members; import it as the "vendored" key,
  # so only the fingerprint pin can refuse it.
  local _gh="${BATS_TEST_TMPDIR}/gh"
  mkdir -p "${_gh}" && chmod 700 "${_gh}"
  "${_MS_GPG_BIN}" --homedir "${_gh}" --batch --passphrase '' --quick-gen-key 'Not Microsoft <x@example.invalid>' ed25519 sign never 2>/dev/null
  "${_MS_GPG_BIN}" --homedir "${_gh}" --batch --armor --export > "${BATS_TEST_TMPDIR}/other.asc"
  _ms_unpack
  cat "${BATS_TEST_TMPDIR}/m/debian-binary" "${BATS_TEST_TMPDIR}/m/control.tar.gz" "${BATS_TEST_TMPDIR}/m/data.tar.gz" \
    | "${_MS_GPG_BIN}" --homedir "${_gh}" --batch --detach-sign > "${BATS_TEST_TMPDIR}/m/_gpgorigin"
  _ms_rebuild_deb "${BATS_TEST_TMPDIR}/other.deb" debian-binary control.tar.gz data.tar.gz _gpgorigin
  gpgconf --homedir "${_gh}" --kill all >/dev/null 2>&1
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/other.asc" run _ms_verify_deb "${BATS_TEST_TMPDIR}/other.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not verify"* ]]
}

@test "_ms_verify_deb rejects evil members placed ahead of repeated genuine ones" {
  _ms_require_gnu_ar
  _ms_unpack
  local _evil="${BATS_TEST_TMPDIR}/evil"
  mkdir -p "${_evil}"
  printf 'evil\n' > "${_evil}/control.tar.gz"
  printf 'evil\n' > "${_evil}/data.tar.gz"
  cp "${BATS_TEST_TMPDIR}/m/debian-binary" "${_evil}/"
  (cd "${_evil}" && "${_MS_AR_BIN}" rc "${BATS_TEST_TMPDIR}/dup.deb" debian-binary control.tar.gz data.tar.gz)
  (cd "${BATS_TEST_TMPDIR}/m" && "${_MS_AR_BIN}" q "${BATS_TEST_TMPDIR}/dup.deb" control.tar.gz data.tar.gz _gpgorigin)
  run _ms_verify_deb "${BATS_TEST_TMPDIR}/dup.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unexpected members"* ]]
}

@test "_ms_verify_deb rejects an extra data.tar.xz alongside the genuine members" {
  _ms_require_gnu_ar
  _ms_unpack
  printf 'evil\n' > "${BATS_TEST_TMPDIR}/m/data.tar.xz"
  _ms_rebuild_deb "${BATS_TEST_TMPDIR}/xz.deb" debian-binary control.tar.gz data.tar.xz data.tar.gz _gpgorigin
  run _ms_verify_deb "${BATS_TEST_TMPDIR}/xz.deb"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unexpected members"* ]]
}

@test "_ms_verify_deb rejects a revoked or expired key even when the signature is valid" {
  _ms_require_gnu_ar
  # gpg emits VALIDSIG for a revoked or expired key too, and exits 0, so the
  # reject check must run first. A stub gpg emits exactly that combination.
  local _stub="${BATS_TEST_TMPDIR}/gpg-expired"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'case " $* " in\n'
    printf '  *" --verify "*)\n'
    printf '    printf "[GNUPG:] EXPKEYSIG %s Microsoft\\n"\n' "${MS_GPG_FPR}"
    printf '    printf "[GNUPG:] VALIDSIG %s 2026-01-01 0 4 0 1 10 00 %s\\n" ;;\n' "${MS_GPG_FPR}" "${MS_GPG_FPR}"
    printf 'esac\n'
    printf 'exit 0\n'
  } > "${_stub}"
  chmod +x "${_stub}"
  _MS_GPG_BIN="${_stub}" run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"revoked or expired"* ]]
}

@test "_ms_verify_deb refuses when extraction yields nothing, as Apple's ar does" {
  _ms_require_gnu_ar
  # Lists the expected members, then "extracts" nothing and exits 0: the
  # failure mode of Apple's ar on GNU member names.
  local _stub="${BATS_TEST_TMPDIR}/ar-empty"
  {
    printf '#!/usr/bin/env bash\n'
    printf '[ "$1" = t ] && exec %q "$@"\n' "$(command -v "${_MS_AR_BIN}")"
    printf 'exit 0\n'
  } > "${_stub}"
  chmod +x "${_stub}"
  _MS_AR_BIN="${_stub}" run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not extract"* ]]
}

@test "_ms_verify_deb refuses when the key cannot be imported" {
  _ms_require_gnu_ar
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/no-such-key.asc" run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not import"* ]]
}

@test "_ms_verify_deb fails with a named cause when ar is missing" {
  _ms_require_gnu_ar
  _MS_AR_BIN="/nonexistent/ar" run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ar not found"* ]]
}

@test "_ms_verify_deb fails with a named cause when gpg is missing" {
  _ms_require_gnu_ar
  _MS_GPG_BIN="/nonexistent/gpg" run _ms_verify_deb "${_ms_fixture}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"gpg not found"* ]]
}

@test "each vendored Microsoft key file holds exactly its pinned key" {
  # Derived from the key file by real gpg, independently of the constant it is
  # checked against: a key swap without a pin bump must go red.
  local _file _want _fprs
  while read -r _file _want; do
    _fprs="$("${_MS_GPG_BIN}" --show-keys --with-colons "${REPO_ROOT}/keys/${_file}" 2>/dev/null | awk -F: '/^fpr/{print $10}')"
    [ "${_fprs}" = "${_want}" ] || { echo "${_file}: ${_fprs}"; return 1; }
  done << ROWS
microsoft.asc ${MS_GPG_FPR}
microsoft-2025.asc ${MS_2025_GPG_FPR}
ROWS
  # Hand-typed from the 2026-12-27 check, so a slip in constants.sh shows.
  [ "${MS_2025_GPG_FPR}" = "AA86F75E427A19DD33346403EE4D7792F748182B" ]
}

@test "_install_ubuntu_powershell does not dpkg -i a .deb that fails verification" {
  _ms_require_gnu_ar
  _PWSH_BIN="$(_pwsh_stub_bin 1)"
  unset MOCK_WGET_FILE  # the wget mock then writes an empty, unverifiable file
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed verification"* ]]
  [ "$(grep -c "dpkg -i" "${MOCK_CALLS_FILE}")" -eq 0 ]
  [ "$(grep -c "apt install powershell" "${MOCK_CALLS_FILE}")" -eq 0 ]
}

# ── _install_ubuntu_powershell ───────────────────────────────────────────────

@test "_install_ubuntu_powershell: pwsh already runs — installs nothing" {
  _PWSH_BIN="$(_pwsh_stub_bin 0)"
  run _install_ubuntu_powershell
  [ "$status" -eq 0 ]
  [[ "$output" == *"pwsh is installed"* ]]
  # Guard must return before touching wget/dpkg/sudo/apt.
  refute_grep "^(wget|dpkg|sudo|apt) " "${MOCK_CALLS_FILE}" -E
}

@test "_install_ubuntu_powershell: pwsh runs but a Microsoft conffile was deleted -- reinstalls with confmiss" {
  # The guard used to trust a running pwsh alone, so a machine whose
  # microsoft-prod keyring was deleted after install was never repaired and
  # apt update kept failing on it (spec 2026-10-03 R19). Same-version
  # dpkg -i --force-confmiss is the measured repair.
  _PWSH_BIN="$(_pwsh_stub_bin 0)"
  export _DPKG_CONFFILE_ROOT="${BATS_TEST_TMPDIR}/root"
  mkdir -p "${_DPKG_CONFFILE_ROOT}"
  printf ' /usr/share/keyrings/microsoft-prod.gpg 9d87c5b1\n' > "${BATS_TEST_TMPDIR}/conffiles"
  export STUB_DPKG_CONFFILES="${BATS_TEST_TMPDIR}/conffiles"
  run _install_ubuntu_powershell
  [ "$status" -eq 0 ]
  grep -q "wget.*packages-microsoft-prod.deb" "${MOCK_CALLS_FILE}"
  grep -qE "dpkg -i .*--force-confmiss" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: pwsh resolves but does not run still installs" {
  # A `command -v pwsh`-only guard would see this stub as "installed" (it
  # exists and is executable) and stop here -- the guard must actually RUN
  # it. This is the case a command-v mutation of the guard cannot pass.
  _PWSH_BIN="$(_pwsh_stub_bin 1)"
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  grep -q "wget.*packages-microsoft-prod.deb" "${MOCK_CALLS_FILE}"
  grep -q "dpkg -i" "${MOCK_CALLS_FILE}"
  grep -q "apt update" "${MOCK_CALLS_FILE}"
  grep -qE "apt install powershell" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: dpkg -i sees DEBIAN_FRONTEND=noninteractive" {
  _PWSH_BIN="$(_pwsh_stub_bin 1)"
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path dpkg)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  grep -qE '^frontend: dpkg -i .*DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "conffile argv: powershell dpkg -i restores a deleted conffile (confmiss) and keeps the rest" {
  _PWSH_BIN="$(_pwsh_stub_bin 1)"
  unset DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path dpkg)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  [ "$(grep -c '^argv: dpkg ' "${MOCK_CALLS_FILE}")" -eq 1 ]
  grep -qE '^argv: dpkg \[-i\]\[--force-confdef\]\[--force-confold\]\[--force-confmiss\]\[.*packages-microsoft-prod\.deb\]$' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: apt install succeeding does not mean pwsh runs" {
  # The condition this task exists for, one level out: apt exits 0 for
  # "powershell is already the newest version" even when the installed
  # binary is broken (measured on `claude`). The success message must be
  # gated on pwsh actually running afterward, not on apt's exit status.
  # tdd.md E5: the absence of "pwsh is installed" alone would also be
  # satisfied by the function never running at all, so also assert the WARN
  # naming the real cause is present.
  _PWSH_BIN="$(_pwsh_stub_bin 1)"
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"apt install succeeded but pwsh still does not run"* ]]
  [[ "$output" != *"pwsh is installed"* ]]
}

@test "_install_ubuntu_powershell: a genuinely successful install prints pwsh is installed only once verified" {
  # Companion to the test above: prove the fix does not just suppress the
  # success message unconditionally -- a run where pwsh genuinely starts
  # working after apt install must still print it. Modeled by having the
  # apt-install STEP materialize the working binary, since a stub's own
  # exit code is otherwise static for the life of one test.
  local _stub_dir="${BATS_TEST_TMPDIR}/apt-installs-pwsh"
  local _working_pwsh="${BATS_TEST_TMPDIR}/working-pwsh"
  mkdir -p "${_stub_dir}"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_working_pwsh}"
  /bin/chmod +x "${_working_pwsh}"
  _PWSH_BIN="${BATS_TEST_TMPDIR}/pwsh-appears-after-install"
  cat > "${_stub_dir}/apt" << EOF
#!/usr/bin/env bash
printf "apt %s\n" "\$*" >> "${MOCK_CALLS_FILE}"
[[ "\$1" == "install" ]] && cp "${_working_pwsh}" "${_PWSH_BIN}" && chmod +x "${_PWSH_BIN}"
exit 0
EOF
  chmod +x "${_stub_dir}/apt"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_powershell
  [ "$status" -eq 0 ]
  [[ "$output" == *"pwsh is installed"* ]]
  [[ "$output" != *"[WARN]"* ]]
}

@test "_install_ubuntu_powershell: calls wget for packages-microsoft-prod.deb" {
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  grep -q "wget.*packages-microsoft-prod.deb" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: a stale .deb from a prior failed attempt does not block reinstall" {
  # The regression this task exists to fix: a box whose first attempt hit the
  # resolute gap (see comment in lib/linux_ubuntu.sh) downloaded and
  # dpkg -i'd the WRONG config and left the .deb behind. Every run since
  # skipped the whole block because the file existed -- measured on `claude`,
  # 2026-09-17. The guard must now be independent of any pre-existing .deb.
  touch "${HOME}/software_downloads/packages-microsoft-prod.deb"
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  grep -q "wget.*packages-microsoft-prod.deb" "${MOCK_CALLS_FILE}"
  grep -q "dpkg -i" "${MOCK_CALLS_FILE}"
  grep -q "apt update" "${MOCK_CALLS_FILE}"
  grep -qE "apt install powershell" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: wget failure warns naming wget and skips dpkg/apt" {
  export MOCK_WGET_EXIT=1
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"wget"* ]]
  refute_grep "dpkg -i" "${MOCK_CALLS_FILE}"
  refute_grep "^apt " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: dpkg failure warns naming dpkg and skips apt" {
  export MOCK_DPKG_EXIT=1
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"dpkg"* ]]
  grep -q "wget.*packages-microsoft-prod.deb" "${MOCK_CALLS_FILE}"
  refute_grep "^apt " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: apt update failure warns naming apt update and skips apt install" {
  export MOCK_APT_EXIT=1
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"apt update"* ]]
  grep -q "dpkg -i" "${MOCK_CALLS_FILE}"
  refute_grep "install powershell" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: apt install failure warns after a successful apt update" {
  # MOCK_APT_EXIT is one binary for both `apt update` and `apt install`, so
  # asserting install-only failure needs a stub that discriminates by
  # argument -- do not edit tests/mocks/apt, which every other test depends
  # on defaulting to success.
  local _stub_dir="${BATS_TEST_TMPDIR}/apt-install-fails"
  mkdir -p "${_stub_dir}"
  cat > "${_stub_dir}/apt" << 'EOF'
#!/usr/bin/env bash
printf "apt %s\n" "$*" >> "${MOCK_CALLS_FILE:-/tmp/mock_calls}"
[[ "$1" == "install" ]] && exit 1
exit 0
EOF
  chmod +x "${_stub_dir}/apt"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_powershell
  [ "$status" -eq 1 ]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"apt install powershell failed"* ]]
  # The post-install probe also returns 1 and also says "apt install", so
  # without this the test passes even with the install check removed.
  [[ "$output" != *"still does not run"* ]]
  grep -q "apt update" "${MOCK_CALLS_FILE}"
  grep -q "apt install powershell" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: a hanging pwsh probe is bounded by timeout rather than blocking the run" {
  # timeout is real here, not mocked (shell.md: the point is whether OUR
  # wrapping resolves/wraps/reads rc correctly, not whether timeout itself
  # works). Both probes in the function (the initial guard and the
  # post-apt-install re-check) hit this same 20s hanging stub. Both bounded at
  # 1s costs about 2s; one bounded and one unbounded about 21s; neither
  # bounded 40s. A 20s ceiling still fails both unbounded cases while leaving
  # about 18s of headroom for a loaded CI runner (a 5s stub with a 5s ceiling
  # left only ~3s and flaked at 1 of 5 under bats --jobs).
  export _PWSH_PROBE_TIMEOUT=1
  _PWSH_BIN="$(_pwsh_hanging_stub_bin 20)"

  local _start _end _elapsed
  _start="$(date +%s)"
  run _install_ubuntu_powershell
  _end="$(date +%s)"
  _elapsed=$(( _end - _start ))

  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  [ "${_elapsed}" -lt 20 ]
  [[ "$output" == *"apt install succeeded but pwsh still does not run"* ]]
}

# ── _install_ubuntu_go ───────────────────────────────────────────────────────

# A go tarball whose go/bin/go and go/bin/v both hold "new".
_make_go_tarball() {
  local _src="${BATS_TEST_TMPDIR}/gosrc"
  mkdir -p "${_src}/go/bin"
  printf 'new' > "${_src}/go/bin/go"
  printf 'new' > "${_src}/go/bin/v"
  /bin/chmod +x "${_src}/go/bin/go"
  "${_DL_TAR_BIN}" -czf "${BATS_TEST_TMPDIR}/go.tgz" -C "${_src}" go
  export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/go.tgz"
  # Real hash of the fixture the wget mock serves; sha256sum is never mocked.
  _GO_SHA256="$(sha256sum "${BATS_TEST_TMPDIR}/go.tgz" | cut -d' ' -f1)"
  export _GO_SHA256
}

# Stub go reporting <version>; every go test sets _GO_BIN (tdd.md pitfall G).
_go_stub() {
  local _v="${1:-1.27.1}"
  printf '#!/usr/bin/env bash\nprintf "go version go%s linux/amd64\\n"\n' "${_v}" > "${BATS_TEST_TMPDIR}/gostub"
  /bin/chmod +x "${BATS_TEST_TMPDIR}/gostub"
  export _GO_BIN="${BATS_TEST_TMPDIR}/gostub"
}

# An existing install in the fixture root whose go/bin/v holds "old".
_seed_go() {
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  printf 'old' > "${_GO_INSTALL_ROOT}/go/bin/v"
  printf 'old' > "${_GO_INSTALL_ROOT}/go/bin/go"
  /bin/chmod +x "${_GO_INSTALL_ROOT}/go/bin/go"
}

_go_tmpdir_from_calls() {
  grep '^wget ' "${MOCK_CALLS_FILE}" | head -1 | sed -E 's/.* -O ([^ ]+)\/go\.tgz .*/\1/'
}

_go_stamp() { printf '%s/go' "${_DL_STAMP_DIR}"; }

@test "_install_ubuntu_go: fetches the pinned URL, installs the tree and stamps it" {
  _make_go_tarball
  _go_stub 1.27.1
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  grep -q "^wget .*${GO_DOWNLOAD_URL}" "${MOCK_CALLS_FILE}"
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  [ "$(< "$(_go_stamp)")" = "${GO_DOWNLOAD_URL}" ]
}

@test "_install_ubuntu_go: an up-to-date stamp skips the fetch and prints the skip line" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  mkdir -p "${_DL_STAMP_DIR}"
  printf '%s\n' "${GO_DOWNLOAD_URL}" > "$(_go_stamp)"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  [[ "$output" == *"go: up to date (stamp $(_go_stamp)); rm it to force a re-install"* ]]
  refute_grep "^wget " "${MOCK_CALLS_FILE}"
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
}

@test "_install_ubuntu_go: a stamp with no installed go does not skip" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_DL_STAMP_DIR}"
  printf '%s\n' "${GO_DOWNLOAD_URL}" > "$(_go_stamp)"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  grep -q "^wget " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_go: a stamp for a different URL does not skip" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  mkdir -p "${_DL_STAMP_DIR}"
  printf 'https://example.invalid/older.tar.gz\n' > "$(_go_stamp)"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  grep -q "^wget " "${MOCK_CALLS_FILE}"
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  [ "$(< "$(_go_stamp)")" = "${GO_DOWNLOAD_URL}" ]
}

@test "_install_ubuntu_go: series match, go1.27.1 against GO_VER 1.27, succeeds" {
  _make_go_tarball
  _go_stub 1.27.1
  export GO_VER="1.27"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  [[ "$output" == *"Go 1.27 is installed"* ]]
}

@test "_install_ubuntu_go: an exact version equal to GO_VER succeeds" {
  _make_go_tarball
  _go_stub 1.26
  export GO_VER="1.26"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
}

@test "_install_ubuntu_go: a different series fails with the version warning" {
  _make_go_tarball
  _go_stub 1.26.3
  export GO_VER="1.27"
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: version check failed (installed 1.26.3, want 1.27)"* ]]
}

@test "_install_ubuntu_go: a longer series sharing a prefix does not match" {
  _make_go_tarball
  _go_stub 1.270.1
  export GO_VER="1.27"
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
}

@test "_install_ubuntu_go: a failed download leaves the install, no stamp and no temp dir" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  export MOCK_WGET_FAIL_URL="${GO_DOWNLOAD_URL}"
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: download failed"* ]]
  # Positive control: the fetch really targeted the throwaway root.
  [[ "$(_go_tmpdir_from_calls)" == "${_DL_TMP_ROOT}/.dl."* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  [ ! -e "$(_go_stamp)" ]
  [ -z "$(ls -A "${_DL_TMP_ROOT}")" ]
}

@test "_install_ubuntu_go: a tarball without go/bin/go fails the extract stage and cleans up" {
  _go_stub 1.27.1
  _seed_go
  printf 'not a tarball' > "${BATS_TEST_TMPDIR}/junk"
  export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/junk"
  # Verify runs before extract, so the pin must be this fixture's own hash.
  _GO_SHA256="$(sha256sum "${BATS_TEST_TMPDIR}/junk" | cut -d' ' -f1)"
  export _GO_SHA256
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: extract failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  [ ! -e "$(_go_stamp)" ]
  [ -z "$(ls -A "${_DL_TMP_ROOT}")" ]
}

# The extract stage has three independent checks; each test below satisfies the
# other two so only the named one can fail it.
_assert_go_extract_refused() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: extract failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  [ ! -e "$(_go_stamp)" ]
  [ -z "$(ls -A "${_DL_TMP_ROOT}")" ]
}

@test "_install_ubuntu_go: a real tarball with go/ but no bin/go fails the extract stage" {
  _go_stub 1.27.1
  _seed_go
  local _src="${BATS_TEST_TMPDIR}/gosrc-nobin"
  mkdir -p "${_src}/go/bin"
  printf 'new' > "${_src}/go/bin/v"
  "${_DL_TAR_BIN}" -czf "${BATS_TEST_TMPDIR}/nobin.tgz" -C "${_src}" go
  export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/nobin.tgz"
  # Verify runs before extract, so the pin must be this fixture's own hash.
  _GO_SHA256="$(sha256sum "${BATS_TEST_TMPDIR}/nobin.tgz" | cut -d' ' -f1)"
  export _GO_SHA256
  run _install_ubuntu_go
  _assert_go_extract_refused
}

@test "_install_ubuntu_go: a go/bin/go that is a symlink fails the extract stage" {
  _go_stub 1.27.1
  _seed_go
  local _src="${BATS_TEST_TMPDIR}/gosrc-link"
  mkdir -p "${_src}/go/bin"
  printf 'new' > "${_src}/go/bin/v"
  ln -s v "${_src}/go/bin/go"
  "${_DL_TAR_BIN}" -czf "${BATS_TEST_TMPDIR}/link.tgz" -C "${_src}" go
  export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/link.tgz"
  # Verify runs before extract, so the pin must be this fixture's own hash.
  _GO_SHA256="$(sha256sum "${BATS_TEST_TMPDIR}/link.tgz" | cut -d' ' -f1)"
  export _GO_SHA256
  run _install_ubuntu_go
  _assert_go_extract_refused
}

@test "_install_ubuntu_go: a tar that extracts a good tree and then exits non-zero fails the extract stage" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  local _real="${_DL_TAR_BIN}"
  local _stub="${BATS_TEST_TMPDIR}/tar-then-fail"
  printf '#!/usr/bin/env bash\n"%s" "$@"\nexit 1\n' "${_real}" > "${_stub}"
  /bin/chmod +x "${_stub}"
  export _DL_TAR_BIN="${_stub}"
  run _install_ubuntu_go
  _assert_go_extract_refused
}

@test "_install_ubuntu_go: the new tree is chowned root:root before the first swap move" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  local _tmp _chown_line _mv_line
  _tmp="$(_go_tmpdir_from_calls)"
  _chown_line="$(grep -n "^chown -R root:root ${_tmp}/go\$" "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _mv_line="$(grep -n '^mv ' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_chown_line}" ]
  [ -n "${_mv_line}" ]
  [ "${_chown_line}" -lt "${_mv_line}" ]
}

@test "_install_ubuntu_go: a failed chown fails the sub-install and leaves the install" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  export MOCK_CHOWN_EXIT=1
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: chown failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  [ -z "$(ls -A "${_DL_TMP_ROOT}")" ]
}

@test "_install_ubuntu_go: replacing an install moves the old tree aside, then the new one in" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  local _tmp
  _tmp="$(_go_tmpdir_from_calls)"
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 1p)" = "mv ${_GO_INSTALL_ROOT}/go ${_GO_INSTALL_ROOT}/go.old" ]
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 2p)" = "mv ${_tmp}/go ${_GO_INSTALL_ROOT}/go" ]
  # go.old is deleted only once the new tree is in place.
  [ ! -e "${_GO_INSTALL_ROOT}/go.old" ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
}

@test "_install_ubuntu_go: a failing new-tree move restores the old tree" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  export MOCK_MV_FAIL_ARGS=".dl."
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: install failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  [ ! -e "$(_go_stamp)" ]
  # The aside move happened, then the restore ran (not a no-op).
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 1p)" = "mv ${_GO_INSTALL_ROOT}/go ${_GO_INSTALL_ROOT}/go.old" ]
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 3p)" = "mv ${_GO_INSTALL_ROOT}/go.old ${_GO_INSTALL_ROOT}/go" ]
  [ -z "$(ls -A "${_DL_TMP_ROOT}")" ]
}

@test "_install_ubuntu_go: no old tree and a failing new-tree move attempts no restore" {
  _make_go_tarball
  _go_stub 1.27.1
  export MOCK_MV_FAIL_ARGS=".dl."
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [ "$(grep -c '^mv ' "${MOCK_CALLS_FILE}")" -eq 1 ]
  grep -q "^mv .*\.dl\..*/go ${_GO_INSTALL_ROOT}/go\$" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_go: a go.old with no go is moved back first, then swapped in order" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'old' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  # A real previous install has a go binary; the restored tree must pass the
  # intactness check before go.old is replaced.
  printf 'old' > "${_GO_INSTALL_ROOT}/go.old/bin/go"
  /bin/chmod +x "${_GO_INSTALL_ROOT}/go.old/bin/go"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  local _tmp _r="${_GO_INSTALL_ROOT}"
  _tmp="$(_go_tmpdir_from_calls)"
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 1p)" = "mv ${_r}/go.old ${_r}/go" ]
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 2p)" = "mv ${_r}/go ${_r}/go.old" ]
  [ "$(grep '^mv ' "${MOCK_CALLS_FILE}" | sed -n 3p)" = "mv ${_tmp}/go ${_r}/go" ]
  [ "$(< "${_r}/go/bin/v")" = "new" ]
}

@test "_install_ubuntu_go: a go.old with no go and a failing new-tree move leaves the old content in go" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'old' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  _seed_intact_go_old
  export MOCK_MV_FAIL_ARGS=".dl."
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
}

@test "_install_ubuntu_go: a failing move-back fails the sub-install without touching go.old" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'old' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  _seed_intact_go_old
  export MOCK_MV_FAIL_ARGS="go.old ${_GO_INSTALL_ROOT}/go"
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: restore failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go.old/bin/v")" = "old" ]
  [ ! -e "${_GO_INSTALL_ROOT}/go" ]
  [ "$(grep -c '^mv ' "${MOCK_CALLS_FILE}")" -eq 1 ]
  [ ! -e "$(_go_stamp)" ]
}

@test "_install_ubuntu_go: a leftover go.old is replaced and the tree is not nested" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'stale' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  [ ! -e "${_GO_INSTALL_ROOT}/go/go" ]
  [ ! -e "${_GO_INSTALL_ROOT}/go.old/go" ]
}

# An intact go.old (bin/go a real executable) holding "old" in bin/v.
_seed_intact_go_old() {
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'old' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  printf 'old' > "${_GO_INSTALL_ROOT}/go.old/bin/go"
  /bin/chmod +x "${_GO_INSTALL_ROOT}/go.old/bin/go"
}

# With the new-tree move failing, a damaged go (and damaged go.old) must have
# been deleted rather than kept or restored: go is absent, or a real directory
# without the damaged trees' marker. The fixture is restored afterwards.
_go_probe_damaged_dropped() {
  local _r="${_GO_INSTALL_ROOT}" _snap="${BATS_TEST_TMPDIR}/gosnap"
  rm -rf "${_snap}"; mkdir -p "${_snap}"
  cp -a "${_r}/." "${_snap}/"
  MOCK_MV_FAIL_ARGS=".dl." run _install_ubuntu_go
  [ "$status" -eq 1 ]
  # Explicit if: a failing `a || b` list does not trip bats' errexit here.
  if ! { { [ ! -e "${_r}/go" ] && [ ! -L "${_r}/go" ]; } \
    || { [ -d "${_r}/go" ] && [ ! -L "${_r}/go" ] && [ ! -e "${_r}/go/bin/marker" ]; }; }; then
    return 1
  fi
  rm -rf "${_r}/go" "${_r}/go.old"
  cp -a "${_snap}/." "${_r}/"
}

# Run _install_ubuntu_go twice; both must succeed (a damaged tree must heal).
_go_twice_ok() {
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  [ -f "$(_go_stamp)" ]
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
}

@test "_install_ubuntu_go: a damaged go (no bin/go) is replaced, and a second run succeeds" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  printf 'partial' > "${_GO_INSTALL_ROOT}/go/bin/v"
  : > "${_GO_INSTALL_ROOT}/go/bin/marker"
  _go_probe_damaged_dropped
  _go_twice_ok
  [[ "$output" == *"up to date"* ]]
}

@test "_install_ubuntu_go: a damaged go beside an intact go.old is replaced and go.old removed" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  printf 'partial' > "${_GO_INSTALL_ROOT}/go/bin/v"
  _seed_intact_go_old
  : > "${_GO_INSTALL_ROOT}/go/bin/marker"
  _go_probe_damaged_dropped
  _go_twice_ok
  [ ! -e "${_GO_INSTALL_ROOT}/go.old" ]
}

@test "_install_ubuntu_go: a damaged go beside a damaged go.old is replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin" "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'partial' > "${_GO_INSTALL_ROOT}/go/bin/v"
  printf 'partial' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  : > "${_GO_INSTALL_ROOT}/go/bin/marker"
  : > "${_GO_INSTALL_ROOT}/go.old/bin/marker"
  _go_probe_damaged_dropped
  _go_twice_ok
  [ ! -e "${_GO_INSTALL_ROOT}/go.old" ]
}

@test "_install_ubuntu_go: a damaged go.old with no go is not restored" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  : > "${_GO_INSTALL_ROOT}/go.old/bin/marker"
  _go_probe_damaged_dropped
  _go_twice_ok
}

@test "_install_ubuntu_go: an intact go.old beside an intact go is removed after the swap" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  _seed_intact_go_old
  _go_twice_ok
  [ ! -e "${_GO_INSTALL_ROOT}/go.old" ]
}

@test "_install_ubuntu_go: a plain file at go is replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  printf 'junk' > "${_GO_INSTALL_ROOT}/go"
  _go_probe_damaged_dropped
  _go_twice_ok
}

@test "_install_ubuntu_go: a 0-byte go/bin/go is damaged and replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  : > "${_GO_INSTALL_ROOT}/go/bin/go"
  /bin/chmod +x "${_GO_INSTALL_ROOT}/go/bin/go"
  _seed_intact_go_old
  export MOCK_MV_FAIL_ARGS=".dl."
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  # The intact go.old was the restore source.
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  unset MOCK_MV_FAIL_ARGS
  rm -rf "${_GO_INSTALL_ROOT}/go"
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  : > "${_GO_INSTALL_ROOT}/go/bin/go"
  /bin/chmod +x "${_GO_INSTALL_ROOT}/go/bin/go"
  _go_twice_ok
}

@test "_install_ubuntu_go: a symlinked go/bin/go is damaged and replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  ln -s "${BATS_TEST_TMPDIR}/gostub" "${_GO_INSTALL_ROOT}/go/bin/go"
  _seed_intact_go_old
  export MOCK_MV_FAIL_ARGS=".dl."
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  unset MOCK_MV_FAIL_ARGS
  rm -rf "${_GO_INSTALL_ROOT}/go"
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  ln -s "${BATS_TEST_TMPDIR}/gostub" "${_GO_INSTALL_ROOT}/go/bin/go"
  _go_twice_ok
}

@test "_install_ubuntu_go: a directory at go/bin/go is damaged and replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin/go"
  printf 'x' > "${_GO_INSTALL_ROOT}/go/bin/go/f"
  : > "${_GO_INSTALL_ROOT}/go/bin/marker"
  _go_probe_damaged_dropped
  _go_twice_ok
}

@test "_install_ubuntu_go: a symlink at go to an intact tree is damaged and replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${BATS_TEST_TMPDIR}/elsewhere/bin"
  printf 'old' > "${BATS_TEST_TMPDIR}/elsewhere/bin/go"
  /bin/chmod +x "${BATS_TEST_TMPDIR}/elsewhere/bin/go"
  ln -s "${BATS_TEST_TMPDIR}/elsewhere" "${_GO_INSTALL_ROOT}/go"
  _go_probe_damaged_dropped
  _go_twice_ok
  [ ! -L "${_GO_INSTALL_ROOT}/go" ]
}

@test "_install_ubuntu_go: a non-executable go/bin/go is damaged and replaced" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  printf 'x' > "${_GO_INSTALL_ROOT}/go/bin/go"
  /bin/chmod -x "${_GO_INSTALL_ROOT}/go/bin/go"
  _seed_intact_go_old
  export MOCK_MV_FAIL_ARGS=".dl."
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  unset MOCK_MV_FAIL_ARGS
  rm -rf "${_GO_INSTALL_ROOT}/go"
  mkdir -p "${_GO_INSTALL_ROOT}/go/bin"
  printf 'x' > "${_GO_INSTALL_ROOT}/go/bin/go"
  /bin/chmod -x "${_GO_INSTALL_ROOT}/go/bin/go"
  _go_twice_ok
}

@test "_install_ubuntu_go: an intact go beside a stale go.old still replaces go.old" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'stale' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  [ ! -e "${_GO_INSTALL_ROOT}/go.old" ]
}

@test "_install_ubuntu_go: a go.old that survives its delete is never moved onto, so nothing nests" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  mkdir -p "${_GO_INSTALL_ROOT}/go.old/bin"
  printf 'stale' > "${_GO_INSTALL_ROOT}/go.old/bin/v"
  # An rm that leaves go.old alone, as a delete that silently did nothing would.
  local _shim="${BATS_TEST_TMPDIR}/rmshim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\n[[ "$*" == *go.old* ]] && exit 0\nexec /bin/rm "$@"\n' > "${_shim}/rm"
  /bin/chmod +x "${_shim}/rm"
  PATH="${_shim}:${PATH}" run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: swap failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  [ ! -e "${_GO_INSTALL_ROOT}/go.old/go" ]
  refute_grep "^mv " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_go: a failed removal of a damaged go fails the run and keeps the intact go.old" {
  _make_go_tarball
  _go_stub 1.27.1
  mkdir -p "${_GO_INSTALL_ROOT}/go"
  printf 'damaged' > "${_GO_INSTALL_ROOT}/go/marker"
  _seed_intact_go_old
  # An rm that refuses exactly the damaged go and nothing else.
  local _shim="${BATS_TEST_TMPDIR}/rmshim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\n[[ "$*" == "-rf %s/go" ]] && exit 1\nexec /bin/rm "$@"\n' "${_GO_INSTALL_ROOT}" > "${_shim}/rm"
  /bin/chmod +x "${_shim}/rm"
  PATH="${_shim}:${PATH}" run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: swap failed"* ]]
  # The cause, not just the stage: go.old is the only good copy and must survive.
  [ "$(< "${_GO_INSTALL_ROOT}/go.old/bin/v")" = "old" ]
  [ -f "${_GO_INSTALL_ROOT}/go/marker" ]
  [ ! -e "${_DL_STAMP_DIR}/go" ]
  refute_grep "^mv " "${MOCK_CALLS_FILE}"
}

# A mv that logs like the mock, fails any call whose argv contains $1 (a
# substring), optionally leaving a go dir behind as a half-done move would.
_mv_shim() {
  local _fail="$1" _leave="${2:-}" _shim="${BATS_TEST_TMPDIR}/mvshim"
  mkdir -p "${_shim}"
  cat > "${_shim}/mv" << EOF
#!/usr/bin/env bash
printf 'mv %s\n' "\$*" >> "\${MOCK_CALLS_FILE}"
if [[ "\$*" == *"${_fail}"* ]]; then
  [[ -n "${_leave}" ]] && mkdir -p "${_leave}"
  exit 1
fi
exec /bin/mv "\$@"
EOF
  /bin/chmod +x "${_shim}/mv"
  printf '%s' "${_shim}"
}

@test "_install_ubuntu_go: an up-to-date stamp still runs the version check" {
  _make_go_tarball
  _go_stub 1.26.3
  _seed_go
  mkdir -p "${_DL_STAMP_DIR}"
  printf '%s\n' "${GO_DOWNLOAD_URL}" > "$(_go_stamp)"
  export GO_VER="1.27"
  run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: version check failed (installed 1.26.3, want 1.27)"* ]]
  refute_grep "^wget " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_go: restore is not attempted onto a go that exists" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  local _shim
  _shim="$(_mv_shim ".dl." "${_GO_INSTALL_ROOT}/go")"
  PATH="${_shim}:${PATH}" run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not restore"* ]]
  [[ "$output" == *"${_GO_INSTALL_ROOT}/go.old"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go.old/bin/v")" = "old" ]
  # No nesting: the restore must not have moved go.old into the existing go.
  [ ! -e "${_GO_INSTALL_ROOT}/go/go.old" ]
  [ ! -e "$(_go_stamp)" ]
}

@test "_install_ubuntu_go: new-tree move and restore both failing keeps the old tree in go.old" {
  _make_go_tarball
  _go_stub 1.27.1
  _seed_go
  local _shim
  _shim="$(_mv_shim "NEVER-MATCHES")"
  # Fail both the new-tree move and the go.old -> go restore.
  printf '#!/usr/bin/env bash\nprintf "mv %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\n[[ "$*" == *.dl.* || "$*" == "%s/go.old %s/go" ]] && exit 1\nexec /bin/mv "$@"\n' "${_GO_INSTALL_ROOT}" "${_GO_INSTALL_ROOT}" > "${_shim}/mv"
  PATH="${_shim}:${PATH}" run _install_ubuntu_go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: install failed"* ]]
  [[ "$output" == *"could not restore the previous tree; it is at ${_GO_INSTALL_ROOT}/go.old"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go.old/bin/v")" = "old" ]
  [ ! -e "$(_go_stamp)" ]
}

@test "_install_ubuntu_go: an unwritable stamp warns and still succeeds" {
  _make_go_tarball
  _go_stub 1.27.1
  printf 'file' > "${BATS_TEST_TMPDIR}/not-a-dir"
  export _DL_STAMP_DIR="${BATS_TEST_TMPDIR}/not-a-dir/stamps"
  run _install_ubuntu_go
  [ "$status" -eq 0 ]
  [[ "$output" == *"go: could not write stamp"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
}

# ── _install_ubuntu_rust ─────────────────────────────────────────────────────

@test "_install_ubuntu_rust: HAS_RUST unset does nothing" {
  unset HAS_RUST
  run _install_ubuntu_rust
  [ "$status" -eq 0 ]
  run ! grep -q "rustup" "${MOCK_CALLS_FILE}"
}

# Renamed rather than re-asserted: the assertion (no sh.rustup.rs call) still holds,
# but the old name said "brew provides rustup", which stopped being true when this
# repo began provisioning rustup.rs itself. Reconciling the assertion to match a new
# name would claim coverage nobody wrote; renaming records what it actually pins.
@test "_install_ubuntu_rust: never installs rustup via the curl|sh one-liner" {
  export HAS_RUST=1
  run _install_ubuntu_rust
  [ "$status" -eq 0 ]
  run grep "sh.rustup.rs" "${MOCK_CALLS_FILE:-/dev/null}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_rust: does not call nextest curl installer" {
  export HAS_RUST=1
  run _install_ubuntu_rust
  [ "$status" -eq 0 ]
  run grep "nexte.st" "${MOCK_CALLS_FILE:-/dev/null}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_brew_packages: installs cargo-nextest via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install cargo-nextest" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs cargo-cyclonedx via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install cargo-cyclonedx" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs cyclonedx-python via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install cyclonedx-python" "${MOCK_CALLS_FILE}"
}

# shfmt comes from Homebrew on Linux, not apt: apt ships 3.8.0 on noble and
# 3.12.0 on resolute against brew's 3.13.1, and a formatter's output is the
# gate, so skew would flag files nobody edited.
@test "_install_ubuntu_brew_packages: installs shfmt via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install shfmt" "${MOCK_CALLS_FILE}"
}

# ── _install_ubuntu_brew_packages: tri-state contract ────────────────────────
#
# 0 clean / 1 hard failure / 2 partial success with the failed packages named,
# mirroring install_git_hooks_all_repos. Before this the calls were unchecked and
# brew_install_formula swallowed its own status, which is how go-task/tap/go-task
# failed with exit 127 on every Linux run since it was added and still reported
# success. These tests are what make that unfixable-in-silence again.

@test "_install_ubuntu_brew_packages: returns 2 and names the package when one install fails" {
  # tests/mocks/brew has only MOCK_BREW_INSTALL_EXIT, which fails EVERY install --
  # that would prove the tri-state fires but not that it names the right package,
  # since all ~35 would appear. Overriding the helper isolates one failure so the
  # assertion stays specific.
  brew_install_formula() {
    [[ "$1" == "hadolint" ]] && return 1
    return 0
  }
  run _install_ubuntu_brew_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"hadolint"* ]]
  # Named, not just counted: a bare count would pass if the accumulator recorded
  # the wrong package.
  [[ "$output" == *"1 package(s) failed"* ]]
}

@test "_install_ubuntu_brew_packages: returns 0 when every package installs" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
}

@test "_install_ubuntu_brew_packages: installs go-task unqualified, never the tap cask" {
  # go-task/tap/go-task resolves to a macOS Cask that shells out to /usr/bin/xattr
  # and exits 127 on Linux. Core ships the formula; the tap-qualified name must not
  # come back.
  run _install_ubuntu_brew_packages
  grep -q "brew install go-task" "${MOCK_CALLS_FILE}"
  refute_grep "brew install go-task/tap/go-task" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs node, the Linuxbrew npm the pinned globals resolve to" {
  # _resolve_npm never uses the system npm, so node must be an explicit formula here
  # rather than a transitive dependency of something else.
  run _install_ubuntu_brew_packages
  grep -q "brew install node$" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs claude plugins at USER scope with a marketplace" {
  # Task 7 of docs/superpowers/plans/2026-09-19-claude-plugin-provisioning.md:
  # the hardcoded 4-plugin loop is gone -- provision_claude_plugins reconciles
  # from settings.json instead. load_mocks (setup(), above) already points
  # _OVERRIDE_CLAUDE_SETTINGS at a per-test copy of
  # tests/fixtures/claude-settings.json, which declares the
  # claude-plugins-official marketplace and enables superpowers@claude-plugins-official
  # and caveman@caveman (frontend-design@claude-plugins-official is false and
  # code-simplifier is absent entirely). The old form
  # (`claude plugin install <bare-name>`, no marketplace step at all)
  # registered at PROJECT scope against whatever cwd the run had, so `claude
  # plugins update` later reported "not installed at scope user" for 12
  # plugins and failed the update's claude section. Measured on claude
  # 2026-09-12.
  export HAS_DEVTOOLS=1
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  local _marketplace_line _install_line
  _marketplace_line="$(grep -n '^claude plugins marketplace add anthropics/claude-plugins-official$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _install_line="$(grep -n '^claude plugins install -s user superpowers@claude-plugins-official$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_marketplace_line}" ]
  [ -n "${_install_line}" ]
  [ "${_marketplace_line}" -lt "${_install_line}" ]
  refute_grep "code-simplifier" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: returns 2 and names claude-plugins when plugin provisioning fails" {
  # MOCK_CLAUDE_FAIL_ARGS matches on substring against the mock's "$*", so
  # "plugins install" fails only the `claude plugins install -s user <id>`
  # calls -- "plugins list --json" and "plugins marketplace add ..." do not
  # contain that substring and still succeed.
  export HAS_DEVTOOLS=1
  export MOCK_CLAUDE_FAIL_ARGS="plugins install"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 2 ]
  # Anchor on the summary line, not on a bare substring: setup_claude_plugins
  # prints "failed to install Claude plugin: superpowers@claude-plugins-official"
  # on this path, which contains "claude-plugins" and satisfies a loose match
  # even when the _failed entry is named something else entirely.
  [[ "$output" == *"package(s) failed:"*"claude-plugins"* ]]
}

# ── _install_ubuntu_brew_packages: RESOLUTE-gated coreutils ──────────────────
#
# 26.04 ships uutils coreutils. Its `sort -u` collates `py.test` and `pytest`
# as equal and drops one, so pyenv's `versions` command -- which pipes its
# name list through `sort` -- emits no `pytest` shim. apt cannot make GNU the
# provider -- build-essential pins coreutils-from-uutils by name -- so the
# formula is the route, gated to 26.04 since earlier releases already ship
# GNU.

@test "_install_ubuntu_brew_packages: RESOLUTE installs coreutils via brew" {
  export RESOLUTE=1
  unset NOBLE
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install coreutils" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: neither RESOLUTE nor NOBLE set skips coreutils" {
  # NOBLE is held unset here, matching the RESOLUTE test above and the
  # accumulator test below -- RESOLUTE is the only variable that differs
  # between this test and those. An implementation gating on
  # `[[ -z ${NOBLE} ]]` instead of `[[ -n ${RESOLUTE} ]]` would install here
  # too, since NOBLE is unset, which is exactly what this test exists to
  # catch. This state is also reachable for real: any Linux actor where
  # detect_env never ran, or a release detect_env.sh:19 does not recognise.
  unset NOBLE RESOLUTE
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  refute_grep "brew install coreutils" "${MOCK_CALLS_FILE}"
  # Positive control downstream of the gate: the unconditional `brew trust`
  # call at the end of this function runs after every branch, including the
  # coreutils gate. A control emitted upstream of the gate (e.g. the shfmt
  # install near the top of the package list) would prove only that the
  # function body started, not that execution reached the code under test --
  # an early return between the two would leave the absence assertion above
  # vacuously satisfied with an upstream control still green.
  # Named by construct, not by line number: a cross-file address drifts the
  # moment a line is inserted above it, which CLAUDE.md records happening to
  # tests/mocks/curl's own citation.
  grep -q "brew trust" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: NOBLE (24.04) skips coreutils" {
  # The real 24.04 state the test above gives up by holding NOBLE constant:
  # NOBLE=1, RESOLUTE unset. 24.04 already ships GNU coreutils, so the gate
  # must skip here too.
  export NOBLE=1
  unset RESOLUTE
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  refute_grep "brew install coreutils" "${MOCK_CALLS_FILE}"
  # Same downstream positive control as above.
  grep -q "brew trust" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: coreutils failure feeds the _failed accumulator" {
  # tests/mocks/brew's shared MOCK_BREW_INSTALL_EXIT fails EVERY install, which
  # would prove the tri-state fires but not that it names the right package --
  # see the identical comment on the hadolint test above.
  brew_install_formula() {
    [[ "$1" == "coreutils" ]] && return 1
    return 0
  }
  export RESOLUTE=1
  unset NOBLE
  run _install_ubuntu_brew_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"coreutils"* ]]
  [[ "$output" == *"1 package(s) failed"* ]]
}

@test "_install_ubuntu_rust: sources .cargo/env when file exists" {
  export HAS_RUST=1
  mkdir -p "${HOME}/.cargo"
  printf '# cargo env stub\n' > "${HOME}/.cargo/env"
  run _install_ubuntu_rust
  [ "$status" -eq 0 ]
}

@test "_install_ubuntu_rust: HAS_RUST set calls rustup update and component add when rustup available" {
  export HAS_RUST=1
  run _install_ubuntu_rust
  [ "$status" -eq 0 ]
  grep -q "rustup self update" "${MOCK_CALLS_FILE}"
  grep -q "rustup update" "${MOCK_CALLS_FILE}"
  grep -q "rustup component add rust-analyzer" "${MOCK_CALLS_FILE}"
}

# rustup honours a rust-toolchain.toml in the working directory, so a setup run
# from inside a pinned Rust repo would update and add rust-analyzer to that
# repo's toolchain, or fail when it is not installed (tests/mocks/rustup
# mimics the refusal).
@test "_install_ubuntu_rust: ignores a rust-toolchain.toml in the caller's working directory" {
  export HAS_RUST=1
  mkdir -p "${BATS_TEST_TMPDIR}/pinned-repo"
  printf '[toolchain]\nchannel = "1.42.0"\n' > "${BATS_TEST_TMPDIR}/pinned-repo/rust-toolchain.toml"
  cd "${BATS_TEST_TMPDIR}/pinned-repo"
  run _install_ubuntu_rust
  [ "$status" -eq 0 ]
  grep -qx "rustup component add rust-analyzer" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_rust: a failing rustup call returns 1 and stops the sequence" {
  export HAS_RUST=1
  export MOCK_RUSTUP_EXIT=1
  run _install_ubuntu_rust
  [ "$status" -eq 1 ]
  grep -qx "rustup self update" "${MOCK_CALLS_FILE}"
  [ "$(grep -cx "rustup update" "${MOCK_CALLS_FILE}")" -eq 0 ]
}

@test "_install_ubuntu_rust: returns 1 and runs no rustup call when it cannot cd to HOME" {
  export HAS_RUST=1
  cd() { [[ $1 == "${HOME}" ]] && return 1; builtin cd "$@"; }
  run _install_ubuntu_rust
  [ "$status" -eq 1 ]
  refute_grep "rustup" "${MOCK_CALLS_FILE}"
}

# ── _install_rustup_rs ────────────────────────────────────────────────────────
#
# sha256sum and mktemp are deliberately NOT mocked, so the digest check runs for
# real and the mismatch case below is genuine rather than stubbed. _RUSTUP_INIT_SHA256
# supplies the expected digest instead: mocking sha256sum would make every one of
# these vacuous, which is the absence-claim failure behavior.md names.

@test "_install_rustup_rs: skips entirely when rustup already present" {
  # setup() seeds ${HOME}/.cargo/bin/rustup, so this is the already-installed path.
  run _install_rustup_rs
  [ "$status" -eq 0 ]
  refute_grep "rustup-init" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: installs when absent, and passes --no-modify-path" {
  rm -f "${HOME}/.cargo/bin/rustup"
  # tests/mocks/curl does not fetch: it writes MOCK_CURL_STDOUT to the -o target
  # (or touches it when unset). So the digest must be taken over exactly those
  # bytes, not over a separate fixture file the mock never copies. sha256sum stays
  # real, so the verification is genuinely exercised rather than stubbed.
  export MOCK_CURL_STDOUT='#!/usr/bin/env bash
exit 0'
  local _digest
  _digest="$(printf '%s' "${MOCK_CURL_STDOUT}" | sha256sum | awk '{print $1}')"
  export _RUSTUP_INIT_SHA256="${_digest}"
  local _spy="${BATS_TEST_TMPDIR}/rustup-init-spy"
  printf '#!/usr/bin/env bash\nprintf "rustup-init %%s\\n" "$*" >> "%s"\n' \
    "${MOCK_CALLS_FILE}" > "${_spy}"
  chmod +x "${_spy}"
  export _RUSTUP_INIT_BIN="${_spy}"
  run _install_rustup_rs
  [ "$status" -eq 0 ]
  # --no-modify-path is mandatory: ~/.zshrc and ~/.zprofile are symlinks into this
  # repo, so without it rustup-init writes into the tracked working tree.
  grep -q -- "rustup-init .*--no-modify-path" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: _RUSTUP_INIT_BIN is ignored outside bats, the verified download runs" {
  # Inert: the download is a recorder script (mock curl writes MOCK_CURL_STDOUT),
  # the digest check is shadowed (outside bats the seam digest is ignored, so the
  # pinned one could not match), and no real rustup-init or ~/.cargo is involved.
  rm -f "${HOME}/.cargo/bin/rustup"
  export MOCK_CURL_STDOUT="#!/usr/bin/env bash
printf 'VERIFIED-RAN %s\\n' \"\$*\" >> \"${MOCK_CALLS_FILE}\""
  local _spy="${BATS_TEST_TMPDIR}/rustup-init-spy"
  printf '#!/usr/bin/env bash\nprintf "SEAM-RAN\\n" >> "%s"\n' "${MOCK_CALLS_FILE}" > "${_spy}"
  chmod +x "${_spy}"
  export _RUSTUP_INIT_BIN="${_spy}"
  _sha256_check() { return 0; }
  BATS_TEST_TMPDIR='' run _install_rustup_rs
  [ "$status" -eq 0 ]
  grep -qF "VERIFIED-RAN -y --no-modify-path" "${MOCK_CALLS_FILE}"
  refute_grep "SEAM-RAN" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: REFUSES to execute on a sha256 mismatch" {
  rm -f "${HOME}/.cargo/bin/rustup"
  local _fixture="${BATS_TEST_TMPDIR}/rustup-init-fixture"
  printf '#!/usr/bin/env bash\nprintf "SHOULD NOT RUN\\n" >> "%s"\n' \
    "${MOCK_CALLS_FILE}" > "${_fixture}"
  chmod +x "${_fixture}"
  export _RUSTUP_INIT_URL="file://${_fixture}"
  export _RUSTUP_INIT_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
  export _RUSTUP_INIT_BIN="${_fixture}"
  run _install_rustup_rs
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 mismatch"* ]]
  # The positive control: the binary must not have run at all.
  refute_grep "SHOULD NOT RUN" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: mismatch names the chosen variable, expected, actual and URL" {
  rm -f "${HOME}/.cargo/bin/rustup"
  local _fixture="${BATS_TEST_TMPDIR}/rustup-init-fixture"
  printf 'payload\n' > "${_fixture}"
  # tests/mocks/curl writes MOCK_CURL_STDOUT (not the URL's content) to -o
  export MOCK_CURL_STDOUT="payload"
  local _actual
  _actual="$(printf '%s' "${MOCK_CURL_STDOUT}" | sha256sum | awk '{print $1}')"
  export _RUSTUP_INIT_URL="file://${_fixture}"
  export _RUSTUP_INIT_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
  run --separate-stderr _install_rustup_rs
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rustup-init: sha256 mismatch: _RUSTUP_INIT_SHA256 expects 0000000000000000000000000000000000000000000000000000000000000000, download is ${_actual} from file://${_fixture}; refusing to execute"* ]]
}

@test "_install_rustup_rs: without the seam the label is the per-arch pin variable" {
  rm -f "${HOME}/.cargo/bin/rustup"
  local _fixture="${BATS_TEST_TMPDIR}/rustup-init-fixture"
  printf 'payload\n' > "${_fixture}"
  export _RUSTUP_INIT_URL="file://${_fixture}"
  unset _RUSTUP_INIT_SHA256
  run --separate-stderr _install_rustup_rs
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"sha256 mismatch: RUSTUP_INIT_SHA256_"* ]]
}

@test "_install_rustup_rs: _RUSTUP_INIT_SHA256 is ignored outside bats, the pinned digest is used" {
  # If the gate failed the seam digest would match the mock curl bytes and the
  # spy would run (it only appends to MOCK_CALLS_FILE); nothing else is written.
  rm -f "${HOME}/.cargo/bin/rustup"
  export MOCK_CURL_STDOUT='#!/usr/bin/env bash
exit 0'
  local _digest
  _digest="$(printf '%s' "${MOCK_CURL_STDOUT}" | sha256sum | awk '{print $1}')"
  export _RUSTUP_INIT_SHA256="${_digest}"
  local _spy="${BATS_TEST_TMPDIR}/rustup-init-spy"
  printf '#!/usr/bin/env bash\nprintf "SHOULD NOT RUN\\n" >> "%s"\n' "${MOCK_CALLS_FILE}" > "${_spy}"
  chmod +x "${_spy}"
  export _RUSTUP_INIT_BIN="${_spy}"
  # Plain run (stderr merged into $output): --separate-stderr mktemps under the
  # blanked BATS_TEST_TMPDIR.
  BATS_TEST_TMPDIR='' run _install_rustup_rs
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 mismatch: RUSTUP_INIT_SHA256_"* ]]
  [[ "$output" != *"expects ${_digest}"* ]]
  refute_grep "SHOULD NOT RUN" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: verify rc 3 and rc 126 print their own message, not mismatch" {
  rm -f "${HOME}/.cargo/bin/rustup"
  local _fixture="${BATS_TEST_TMPDIR}/rustup-init-fixture"
  printf 'payload\n' > "${_fixture}"
  export _RUSTUP_INIT_URL="file://${_fixture}"
  local _rc
  for _rc in 3 126; do
    FAKE_VERIFY_RC="${_rc}"
    _verify_sha256() { return "${FAKE_VERIFY_RC}"; }
    run --separate-stderr _install_rustup_rs
    [ "$status" -eq 1 ]
    [[ "$stderr" != *mismatch* ]]
    if [[ "${_rc}" -eq 3 ]]; then
      [[ "$stderr" == *"rustup-init: could not read the download to verify it"* ]]
    else
      [[ "$stderr" == *"rustup-init: sha256 check could not run (rc 126)"* ]]
    fi
  done
}

@test "_install_rustup_rs: malformed pinned sha256 is refused before any download" {
  rm -f "${HOME}/.cargo/bin/rustup"
  export _RUSTUP_INIT_SHA256="abc"
  run _install_rustup_rs
  [ "$status" -eq 1 ]
  [[ "$output" == *"rustup-init: pinned sha256 is not 64 hex chars"* ]]
  refute_grep "curl" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: unknown machine type is a hard error, not an unverified download" {
  rm -f "${HOME}/.cargo/bin/rustup"
  export MOCK_UNAME_M="s390x"
  run _install_rustup_rs
  [ "$status" -eq 1 ]
  [[ "$output" == *"s390x"* ]]
  refute_grep "curl" "${MOCK_CALLS_FILE}"
}

@test "_install_rustup_rs: arm64 resolves the aarch64 digest rather than failing closed" {
  # The bats suite runs on the Studio, where uname -m is arm64. A case statement
  # matching only aarch64 makes this suite unrunnable locally for a reason that has
  # nothing to do with the code under test.
  rm -f "${HOME}/.cargo/bin/rustup"
  export MOCK_UNAME_M="arm64"
  export _RUSTUP_INIT_URL="file:///nonexistent-so-download-fails"
  run _install_rustup_rs
  # Reaches the download and fails there -- NOT at the arch guard.
  [ "$status" -eq 1 ]
  refute_grep "no pinned rustup-init sha256" "${MOCK_CALLS_FILE}"
  [[ "$output" != *"no pinned rustup-init sha256"* ]]
}

# ── _install_ubuntu_nvidia ────────────────────────────────────────────────────
#
# Gated on hardware, not on a HAS_* flag: claude and workstation share the
# linux_workstation profile, so a capability flag would fire the driver install on a
# GPU-less box with that profile and on WSL2, where the driver lives Windows-side.
# lspci is unmocked and absent on macOS, so the default here is "no GPU".

@test "_install_ubuntu_nvidia: no NVIDIA card means no driver and no apt calls" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=1
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  refute_grep "nvidia-driver" "${MOCK_CALLS_FILE}"
  refute_grep "nvidia-container-toolkit" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: installs the pinned driver and the container toolkit when a card is present" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "nvidia-container-toolkit" "${MOCK_CALLS_FILE}"
}

# dpkg -l stub for the driver guard. It prints a header, then an `ii` row for
# each package in SHIM_DPKG_INSTALLED, an `rc` row (removed, config files left)
# for each in SHIM_DPKG_RC and an `hi` row (held, installed) for each in
# SHIM_DPKG_HELD, so the guard's `^[ih]i ` filter is what separates them.
# SHIM_DPKG_ROWS takes `<state>:<pkg>` pairs for any other state (`iiR`, `ri`),
# padded to dpkg's three status columns. It does not mimic real `dpkg -l <unknown>`, which prints
# only `dpkg-query: no packages found matching <name>` (no header) and exits 1.
_nvidia_dpkg_shim() {
  cat > "${SHIM_DIR}/dpkg" << 'SHIM'
#!/usr/bin/env bash
printf "dpkg %s\n" "$*" >> "${MOCK_CALLS_FILE}"
if [[ "$1" == "-l" ]]; then
  printf 'Desired=Unknown/Install/Remove/Purge/Hold\n||/ Name  Version  Architecture  Description\n'
  for _p in ${SHIM_DPKG_INSTALLED:-}; do
    [[ "$2" == "${_p}" ]] && printf 'ii  %s  1  amd64  stub\n' "${_p}"
  done
  for _p in ${SHIM_DPKG_RC:-}; do
    [[ "$2" == "${_p}" ]] && printf 'rc  %s  1  amd64  stub\n' "${_p}"
  done
  for _p in ${SHIM_DPKG_HELD:-}; do
    [[ "$2" == "${_p}" ]] && printf 'hi  %s  1  amd64  stub\n' "${_p}"
  done
  for _e in ${SHIM_DPKG_ROWS:-}; do
    [[ "$2" == "${_e#*:}" ]] && printf '%-3s %s  1  amd64  stub\n' "${_e%%:*}" "${_e#*:}"
  done
fi
exit 0
SHIM
  /bin/chmod +x "${SHIM_DIR}/dpkg"
}

@test "_install_ubuntu_nvidia: installs the -open package, never the transitional bare name" {
  # On noble and resolute the bare nvidia-driver-615 is an oldlibs transitional
  # package that only depends on -open. Installing it leaves the transitional as
  # the manual package, so purging it at the next series bump hands the real
  # driver to autoremove. Measured on Launchpad 2026-10-12.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -Eq "install .*nvidia-driver-${NVIDIA_DRIVER_VER}-open( |$)" "${MOCK_CALLS_FILE}"
  refute_grep "nvidia-driver-${NVIDIA_DRIVER_VER}( |$)" "${MOCK_CALLS_FILE}" -E
}

@test "_install_ubuntu_nvidia: the transitional package alone does not satisfy the driver guard" {
  # A box carrying only the transitional name at ii (its -open removed) has no
  # driver. Guarding on the bare name would skip the install there.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_INSTALLED="nvidia-driver-${NVIDIA_DRIVER_VER}"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -Eq "install .*nvidia-driver-${NVIDIA_DRIVER_VER}-open( |$)" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: an installed -open package skips the driver install" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_INSTALLED="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "dpkg -l nvidia-driver-${NVIDIA_DRIVER_VER}-open" "${MOCK_CALLS_FILE}"
  refute_grep "install .*nvidia-driver-" "${MOCK_CALLS_FILE}" -E
  refute_grep "apt-mark manual" "${MOCK_CALLS_FILE}"
  [[ "$output" != *"reboot required"* ]]
}

@test "_install_ubuntu_nvidia: a held -open is installed, so it is neither reinstalled nor announced" {
  # dpkg -l reports a held, installed package as `hi`. Treated as absent, a newer
  # candidate makes `apt install -y` refuse the held package and the step return 1,
  # and with none the no-op install still prints the reboot notice.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_HELD="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "dpkg -l nvidia-driver-${NVIDIA_DRIVER_VER}-open" "${MOCK_CALLS_FILE}"
  refute_grep "install .*nvidia-driver-" "${MOCK_CALLS_FILE}" -E
  [[ "$output" != *"reboot required"* ]]
  grep -Eq "install .*nvidia-container-toolkit( |$)" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: a reinstall-required -open (iiR, hiR) is reinstalled" {
  # dpkg sets the third status column to R after a failed unpack, so the driver
  # is broken. The guard's trailing space is what keeps `iiR` from reading as `ii`.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  local _state
  for _state in iiR hiR; do
    export SHIM_DPKG_ROWS="${_state}:nvidia-driver-${NVIDIA_DRIVER_VER}-open"
    # An empty listing also sends the guard to apt install, so prove the row is there.
    dpkg -l "nvidia-driver-${NVIDIA_DRIVER_VER}-open" | grep -q "^${_state} *nvidia-driver-${NVIDIA_DRIVER_VER}-open "
    : > "${MOCK_CALLS_FILE}"
    run _install_ubuntu_nvidia
    [ "$status" -eq 0 ]
    grep -Eq "install .*nvidia-driver-${NVIDIA_DRIVER_VER}-open( |$)" "${MOCK_CALLS_FILE}"
  done
}

@test "_install_ubuntu_nvidia: an -open selected for removal (ri, pi) goes to apt install" {
  # `ri`/`pi` are installed but marked for removal or purge. Only `i` and `h` in
  # the first column mean the operator wants the package kept.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  local _state
  for _state in ri pi; do
    export SHIM_DPKG_ROWS="${_state}:nvidia-driver-${NVIDIA_DRIVER_VER}-open"
    # An empty listing also sends the guard to apt install, so prove the row is there.
    dpkg -l "nvidia-driver-${NVIDIA_DRIVER_VER}-open" | grep -q "^${_state} *nvidia-driver-${NVIDIA_DRIVER_VER}-open "
    : > "${MOCK_CALLS_FILE}"
    run _install_ubuntu_nvidia
    [ "$status" -eq 0 ]
    grep -Eq "install .*nvidia-driver-${NVIDIA_DRIVER_VER}-open( |$)" "${MOCK_CALLS_FILE}"
  done
}

@test "_install_ubuntu_nvidia: a reinstall-required container toolkit (iiR) is reinstalled" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_INSTALLED="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  export SHIM_DPKG_ROWS="iiR:nvidia-container-toolkit"
  dpkg -l nvidia-container-toolkit | grep -q "^iiR nvidia-container-toolkit "
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  refute_grep "install .*nvidia-driver-" "${MOCK_CALLS_FILE}" -E
  grep -Eq "install .*nvidia-container-toolkit( |$)" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: a held auto-marked -open is still marked manual" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_HELD="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  export MOCK_APT_MARK_AUTO="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -Eq "apt-mark manual nvidia-driver-${NVIDIA_DRIVER_VER}-open$" "${MOCK_CALLS_FILE}"
  refute_grep "install .*nvidia-driver-" "${MOCK_CALLS_FILE}" -E
}

@test "_install_ubuntu_nvidia: a held container toolkit is installed, so it is not reinstalled" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_INSTALLED="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  export SHIM_DPKG_HELD="nvidia-container-toolkit"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "dpkg -l nvidia-container-toolkit" "${MOCK_CALLS_FILE}"
  refute_grep "install .*nvidia-container-toolkit" "${MOCK_CALLS_FILE}" -E
}

@test "_install_ubuntu_nvidia: an auto-marked -open is marked manual, not reinstalled" {
  # Boxes provisioned by the old code got -open as a dependency of the
  # transitional, and an upgrade that moves the series does the same to the next
  # -open. Either way it is auto-marked, so purging what pulled it in hands the
  # driver to autoremove.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_INSTALLED="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  export MOCK_APT_MARK_AUTO="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -Eq "apt-mark manual nvidia-driver-${NVIDIA_DRIVER_VER}-open$" "${MOCK_CALLS_FILE}"
  refute_grep "install .*nvidia-driver-" "${MOCK_CALLS_FILE}" -E
}

@test "_install_ubuntu_nvidia: a failed apt-mark manual returns 1 before the toolkit" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_INSTALLED="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  export MOCK_APT_MARK_AUTO="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  export MOCK_APT_MARK_EXIT=1
  run _install_ubuntu_nvidia
  [ "$status" -eq 1 ]
  grep -q "apt-mark manual" "${MOCK_CALLS_FILE}"
  refute_grep "nvidia-container-toolkit" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: an -open left at rc (config files only) is reinstalled" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  _nvidia_dpkg_shim
  export SHIM_DPKG_RC="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -Eq "install .*nvidia-driver-${NVIDIA_DRIVER_VER}-open( |$)" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: a failed driver install returns 1 with no toolkit and no reboot notice" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  export SHIM_APT_FAIL_PKGS="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  run _install_ubuntu_nvidia
  [ "$status" -eq 1 ]
  refute_grep "nvidia-container-toolkit" "${MOCK_CALLS_FILE}"
  [[ "$output" != *"reboot required"* ]]
}

@test "_install_ubuntu_nvidia: warns that a reboot is required rather than implying the driver is live" {
  # Installing does not bind: nouveau holds the card until reboot. Silence here would
  # read as "GPU ready" on a box still running nouveau.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  [[ "$output" == *"reboot required"* ]]
}

@test "_install_ubuntu_nvidia: registers the nvidia runtime with docker" {
  # Installing the toolkit does NOT register it: measured on claude 2026-09-12,
  # nvidia-container-toolkit 1.20.0 was installed and `docker run --gpus all`
  # still failed with "AMD CDI spec not found" because daemon.json carried no
  # nvidia runtime. The arm's own comment claimed otherwise.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  printf '{}\n' > "${_OVERRIDE_DOCKER_DAEMON_JSON}"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "nvidia-ctk runtime configure --runtime=docker" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: reads daemon.json through its resolver" {
  # SAFETY: sudo is shadowed by a recorder (no real nvidia-ctk, cat or systemctl)
  # and the resolver by a fixture path.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  local _fx="${BATS_TEST_TMPDIR}/resolved-daemon.json"
  eval "_docker_nvidia_daemon_json_path() { printf '%s\\n' '${_fx}'; }"
  # BATS_TEST_TMPDIR='' makes the keyring seam fall back to the real path, which
  # exists on a provisioned GPU host and is absent on a CI runner; there the
  # keyring step ran the mock gpg and returned before the daemon.json read.
  # The keyring is not under test here.
  _install_apt_keyring() { return 0; }
  # The recorder writes to a ledger of its own, not MOCK_CALLS_FILE: with the
  # list seam falling back to the real /etc/apt path, it records
  # `sudo -H tee /etc/apt/sources.list.d/nvidia-container-toolkit.list` on a
  # runner, and that line must not reach the root-path guard's ledgers.
  local _ledger="${BATS_TEST_TMPDIR}/nvidia-resolver-ledger"
  : > "${_ledger}"
  sudo() { printf 'sudo %s\n' "$*" >> "${_ledger}"; return 0; }
  BATS_TEST_TMPDIR='' run _install_ubuntu_nvidia
  grep -qF "sudo -H cat ${_fx}" "${_ledger}"
  refute_grep "/etc/docker" "${_ledger}"
}

@test "_install_ubuntu_nvidia: restarts docker when runtime configure changes daemon.json" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  printf '{}\n' > "${_OVERRIDE_DOCKER_DAEMON_JSON}"
  export MOCK_NVIDIA_CTK_TARGET="${_OVERRIDE_DOCKER_DAEMON_JSON}"
  export MOCK_NVIDIA_CTK_WRITES='{"runtimes":{"nvidia":{"path":"nvidia-container-runtime"}}}'
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "systemctl restart docker" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: does not restart docker when the runtime is already registered" {
  # The before/after compare is why this branch exists: claude and workstation both
  # run GitHub runners, and restarting docker on every provision would kill a live
  # job for no reason. Without this case the compare could be deleted and only the
  # restart-on-change test above would still pass.
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  printf '{"runtimes":{"nvidia":{"path":"nvidia-container-runtime"}}}\n' \
    > "${_OVERRIDE_DOCKER_DAEMON_JSON}"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "nvidia-ctk runtime configure" "${MOCK_CALLS_FILE}"
  refute_grep "systemctl restart docker" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_nvidia: a runtime configure failure aborts and never restarts docker" {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  printf '{}\n' > "${_OVERRIDE_DOCKER_DAEMON_JSON}"
  export MOCK_NVIDIA_CTK_EXIT=1
  run _install_ubuntu_nvidia
  [ "$status" -eq 1 ]
  refute_grep "systemctl restart docker" "${MOCK_CALLS_FILE}"
}

# ── _install_go_from_tarball ──────────────────────────────────────────────────

@test "_install_go_from_tarball: moves the extracted tree into the install root" {
  _make_go_tarball
  run _install_go_from_tarball
  [ "$status" -eq 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  grep -q "^mv .*/go ${_GO_INSTALL_ROOT}/go\$" "${MOCK_CALLS_FILE}"
}

@test "_install_go_from_tarball: wget failure returns non-zero and leaves the installed tree" {
  _seed_go
  export MOCK_WGET_EXIT=1
  run _install_go_from_tarball
  [ "$status" -ne 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  refute_grep "^mv " "${MOCK_CALLS_FILE}"
}

@test "_install_go_from_tarball: tar failure returns non-zero and leaves the installed tree" {
  _seed_go
  # The recording tar mock, not the real one the setup seam selects.
  unset _DL_TAR_BIN
  export MOCK_TAR_EXIT=1
  # Pin the hash of whatever the wget mock serves so verify passes and the tar
  # stage this test is about is reached.
  _GO_SHA256="$(sha256sum "${MOCK_WGET_FILE}" | cut -d' ' -f1)"
  export _GO_SHA256
  run _install_go_from_tarball
  [ "$status" -ne 0 ]
  grep -q "^tar " "${MOCK_CALLS_FILE}"
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  refute_grep "^mv " "${MOCK_CALLS_FILE}"
}

# ── _install_go_from_tarball: sha256 verify stage and pin selection ──────────

_wrong_sha() { printf 'a%.0s' {1..64}; }

@test "_install_go_from_tarball: _GO_SHA256 is ignored outside bats, the pinned digest is used" {
  # If the gate failed this would install the fixture tarball into the throwaway
  # _GO_INSTALL_ROOT (every write is already seamed there) and return 0.
  _make_go_tarball
  _seed_go
  local _fixture_sha="${_GO_SHA256}"
  BATS_TEST_TMPDIR='' run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: sha256 mismatch: GO_SHA256_"* ]]
  [[ "$output" != *"_GO_SHA256 expects"* ]]
  [[ "$output" != *"expects ${_fixture_sha}"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
}

@test "_install_go_from_tarball: wrong _GO_SHA256 names pin and real hash, keeps the tree" {
  _make_go_tarball
  _seed_go
  local _real="${_GO_SHA256}" _pin
  _pin="$(_wrong_sha)"
  export _GO_SHA256="${_pin}"
  run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: sha256 mismatch: _GO_SHA256 expects ${_pin}, download is ${_real}"* ]]
  [[ "$output" == *"go: verify failed"* ]]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "old" ]
  refute_grep "^mv " "${MOCK_CALLS_FILE}"
  [ ! -e "$(_go_stamp)" ]
  [ ! -e "${_GO_INSTALL_ROOT}/go.old" ]
  [ -z "$(ls -A "${_DL_TMP_ROOT}")" ]
}

@test "_install_go_from_tarball: malformed _GO_SHA256 is refused before any download" {
  _make_go_tarball
  local _bad
  for _bad in "$(printf 'a%.0s' {1..63})" "$(printf 'g%.0s' {1..64})"; do
    export _GO_SHA256="${_bad}"
    run _install_go_from_tarball
    [ "$status" -eq 1 ]
    [[ "$output" == *"go: _GO_SHA256 is not a 64-hex sha256; refusing to download"* ]]
    [ ! -f "${MOCK_CALLS_FILE}" ] || refute_grep "^wget " "${MOCK_CALLS_FILE}"
  done
}

@test "_install_go_from_tarball: empty GO_SHA256_AMD64 pin is refused before any download" {
  _make_go_tarball
  unset _GO_SHA256
  _LINUX_ARCH=amd64
  GO_SHA256_AMD64=""
  run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: GO_SHA256_AMD64 is not a 64-hex sha256; refusing to download"* ]]
  [ ! -f "${MOCK_CALLS_FILE}" ] || refute_grep "^wget " "${MOCK_CALLS_FILE}"
}

@test "_install_go_from_tarball: empty _GO_SHA256 means unset and falls to the arch pin" {
  _make_go_tarball
  local _real="${_GO_SHA256}"
  export _GO_SHA256=""
  _LINUX_ARCH=amd64
  GO_SHA256_AMD64="${_real}"
  run _install_go_from_tarball
  [ "$status" -eq 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
}

@test "_install_go_from_tarball: unsupported arch has no pin and is refused before any download" {
  _make_go_tarball
  unset _GO_SHA256
  _LINUX_ARCH=riscv64
  run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: no GO_SHA256_* pin for riscv64; refusing to download"* ]]
  [ ! -f "${MOCK_CALLS_FILE}" ] || refute_grep "^wget " "${MOCK_CALLS_FILE}"
}

@test "_install_go_from_tarball: pin is selected by arch, not by position" {
  _make_go_tarball
  local _real="${_GO_SHA256}" _wrong
  _wrong="$(_wrong_sha)"
  unset _GO_SHA256
  _LINUX_ARCH=amd64
  GO_SHA256_AMD64="${_real}"
  GO_SHA256_ARM64="${_wrong}"
  run _install_go_from_tarball
  [ "$status" -eq 0 ]
  rm -rf "${_GO_INSTALL_ROOT}/go" "$(_go_stamp)"
  GO_SHA256_AMD64="${_wrong}"
  GO_SHA256_ARM64="${_real}"
  run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: sha256 mismatch: GO_SHA256_AMD64 expects"* ]]
}

@test "_install_go_from_tarball: arm64 pin is selected by arch, not by position" {
  _make_go_tarball
  local _real="${_GO_SHA256}" _wrong
  _wrong="$(_wrong_sha)"
  unset _GO_SHA256
  _LINUX_ARCH=arm64
  GO_SHA256_ARM64="${_real}"
  GO_SHA256_AMD64="${_wrong}"
  run _install_go_from_tarball
  [ "$status" -eq 0 ]
  [ "$(< "${_GO_INSTALL_ROOT}/go/bin/v")" = "new" ]
  rm -rf "${_GO_INSTALL_ROOT}/go" "$(_go_stamp)"
  GO_SHA256_ARM64="${_wrong}"
  GO_SHA256_AMD64="${_real}"
  run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: sha256 mismatch: GO_SHA256_ARM64 expects"* ]]
}

@test "_install_go_from_tarball: empty GO_SHA256_ARM64 pin is refused before any download" {
  _make_go_tarball
  unset _GO_SHA256
  _LINUX_ARCH=arm64
  GO_SHA256_ARM64=""
  run _install_go_from_tarball
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: GO_SHA256_ARM64 is not a 64-hex sha256; refusing to download"* ]]
  [ ! -f "${MOCK_CALLS_FILE}" ] || refute_grep "^wget " "${MOCK_CALLS_FILE}"
}

@test "_go_verify: unreadable file reports the read failure, not a mismatch" {
  run _go_verify "${BATS_TEST_TMPDIR}/nonexistent" "$(_wrong_sha)" X
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: could not read the download to verify it"* ]]
  [[ "$output" != *"mismatch"* ]]
}

@test "_go_verify: a sha256sum that cannot execute reports rc 126, not a mismatch" {
  local _shim="${BATS_TEST_TMPDIR}/shimonly" _f="${BATS_TEST_TMPDIR}/f"
  mkdir -p "${_shim}"
  printf '#!/bin/sh\nexit 0\n' > "${_shim}/sha256sum"
  /bin/chmod 644 "${_shim}/sha256sum"
  printf 'x' > "${_f}"
  # PATH is the shim dir only: a prepended shim loses to the real sha256sum.
  PATH="${_shim}" run _go_verify "${_f}" "$(_wrong_sha)" X
  [ "$status" -eq 1 ]
  [[ "$output" == *"go: sha256 check could not run (rc 126)"* ]]
  [[ "$output" != *"mismatch"* ]]
}

@test "go pins: GO_SHA256_AMD64 and GO_SHA256_ARM64 are each a well-formed sha256 pin" {
  _sha256_pin_ok "${GO_SHA256_AMD64}"
  _sha256_pin_ok "${GO_SHA256_ARM64}"
}

# ── _install_ubuntu_docker ───────────────────────────────────────────────────

# The binary keyring needs a non-empty fetched body to count as a key.
_docker_fetch_ok() {
  export MOCK_CURL_STDOUT="docker-key-body"
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  printf '{"existing": "config"}\n' > "${_DOCKER_DAEMON_JSON}"
}

@test "_install_ubuntu_docker: HAS_DOCKER unset does nothing" {
  unset HAS_DOCKER
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  run ! grep -q "apt install docker-ce" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: HAS_DOCKER set installs docker-ce" {
  export HAS_DOCKER=1
  MOCK_CURL_STDOUT="docker-key-body"; export MOCK_CURL_STDOUT
  # Both seams, even though this test is about the apt call. Unseamed,
  # _daemon_json falls back to the REAL /etc/docker/daemon.json — and since
  # `tee` is a pass-through mock and tests/mocks/sudo execs a resolvable
  # target, this test reaches for a system path outside the repo (tdd.md E2).
  # On ubuntu-latest `dockerd` also resolves, so the validation step invokes a
  # real dockerd against that path and returns 1. Green on macOS, where dockerd
  # is absent and the warn branch runs; red on the runner — tdd.md pitfall G.
  # This failed exactly that way on the first CI round of the PR that added the
  # validation, while its sibling test two blocks down passed because that one
  # had the seam.
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  local _stub="${BATS_TEST_TMPDIR}/dockerd-accept-apt"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_stub}"
  chmod +x "${_stub}"
  export _DOCKER_VALIDATE_BIN="${_stub}"
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  grep -q "apt install docker-ce" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: writes daemon.json when absent" {
  export HAS_DOCKER=1
  MOCK_CURL_STDOUT="docker-key-body"; export MOCK_CURL_STDOUT
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  # Seam the validator even though this test is about the written CONTENT.
  # ubuntu-latest has docker installed, so an unseamed run would resolve the
  # real dockerd and — because tests/mocks/sudo execs a resolvable target —
  # invoke it for real on a CI runner. Hermetic here, and it keeps this test
  # green-or-red for its own reason rather than the runner's.
  local _stub="${BATS_TEST_TMPDIR}/dockerd-accept-content"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_stub}"
  chmod +x "${_stub}"
  export _DOCKER_VALIDATE_BIN="${_stub}"
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  [ -f "${_DOCKER_DAEMON_JSON}" ]

  # Assert the artifact PARSES. The substring assertion this replaces could not
  # fail for the defect it was covering: the writer emitted a literal
  # backslash-n after the closing brace, so the file both contained
  # "native.cgroupdriver=systemd" AND was invalid JSON, and this test stayed
  # green over it from the day it was written.
  #
  # Measured on the claude box 2026-09-12, the first bare-metal provision in a
  # long time and therefore the first execution of this branch: 48 bytes,
  # python JSONDecodeError "Extra data: line 1 column 47 (char 46)", and
  # `dockerd --validate` refusing it with "invalid character '\\' after
  # top-level value". Latent rather than visible, because dockerd had started
  # four seconds before the file was written and never re-read it -- so every
  # functional check passed and only a cold start would have exposed it.
  python3 -c "import json,sys; json.load(open(sys.argv[1]))" "${_DOCKER_DAEMON_JSON}"

  # Keep the content check too: parsing proves it is JSON, not that it is the
  # RIGHT JSON. Both assertions are needed and neither implies the other.
  grep -q "native.cgroupdriver=systemd" "${_DOCKER_DAEMON_JSON}"

  # And pin the byte-level shape, since that is where the defect lived. A
  # trailing literal backslash-n reads as content to grep and to a size check,
  # but not to a parser -- so assert the file ends in a real newline.
  [ "$(tail -c 1 "${_DOCKER_DAEMON_JSON}" | od -An -c | tr -d ' ')" = "\\n" ]
}

@test "_docker_keyring_path: production path outside bats even with the seam set, seam under bats" {
  export _DOCKER_KEYRING="${BATS_TEST_TMPDIR}/seam-keyring"
  BATS_TEST_TMPDIR='' run _docker_keyring_path
  [ "$output" = "/etc/apt/keyrings/docker.asc" ]
  run _docker_keyring_path
  [ "$output" = "${BATS_TEST_TMPDIR}/seam-keyring" ]
}

@test "_docker_sources_list_path: production path outside bats even with the seam set, seam under bats" {
  export _DOCKER_SOURCES_LIST="${BATS_TEST_TMPDIR}/seam.list"
  BATS_TEST_TMPDIR='' run _docker_sources_list_path
  [ "$output" = "/etc/apt/sources.list.d/docker.list" ]
  run _docker_sources_list_path
  [ "$output" = "${BATS_TEST_TMPDIR}/seam.list" ]
}

@test "_docker_daemon_json_path: production path outside bats even with the seam set, seam under bats" {
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/seam-daemon.json"
  BATS_TEST_TMPDIR='' run _docker_daemon_json_path
  [ "$output" = "/etc/docker/daemon.json" ]
  run _docker_daemon_json_path
  [ "$output" = "${BATS_TEST_TMPDIR}/seam-daemon.json" ]
}

@test "_docker_nvidia_daemon_json_path: production path outside bats even with the seam set, seam under bats" {
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/seam-daemon.json"
  BATS_TEST_TMPDIR='' run _docker_nvidia_daemon_json_path
  [ "$output" = "/etc/docker/daemon.json" ]
  run _docker_nvidia_daemon_json_path
  [ "$output" = "${BATS_TEST_TMPDIR}/seam-daemon.json" ]
}

@test "_install_ubuntu_docker: routes keyring, list and daemon.json writes through the resolvers" {
  # SAFETY: sudo is shadowed by a recorder and the resolvers by fixture paths,
  # so neither the real /etc nor the host's daemon.json is read or written.
  export HAS_DOCKER=1
  MOCK_CURL_STDOUT="docker-key-body"; export MOCK_CURL_STDOUT
  local _fx="${BATS_TEST_TMPDIR}/fx"
  mkdir -p "${_fx}"
  eval "_docker_keyring_path() { printf '%s\\n' '${_fx}/keyring/docker.asc'; }"
  eval "_docker_sources_list_path() { printf '%s\\n' '${_fx}/docker.list'; }"
  eval "_docker_daemon_json_path() { printf '%s\\n' '${_fx}/daemon.json'; }"
  # A non-empty keyring lets _write_apt_source_list reach its sudo tee (the
  # recorder installs nothing, so seed it here).
  mkdir -p "${_fx}/keyring"
  printf 'key' > "${_fx}/keyring/docker.asc"
  sudo() { printf 'sudo %s\n' "$*" >> "${MOCK_CALLS_FILE}"; return 0; }
  BATS_TEST_TMPDIR='' run _install_ubuntu_docker
  grep -qF "sudo mkdir -p ${_fx}/keyring" "${MOCK_CALLS_FILE}"
  grep -qF "${_fx}/keyring/docker.asc.new" "${MOCK_CALLS_FILE}"
  grep -qF "sudo tee ${_fx}/docker.list" "${MOCK_CALLS_FILE}"
  grep -qF "sudo tee ${_fx}/daemon.json" "${MOCK_CALLS_FILE}"
  refute_grep "/etc/" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: skips daemon.json when already exists" {
  export HAS_DOCKER=1
  MOCK_CURL_STDOUT="docker-key-body"; export MOCK_CURL_STDOUT
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  printf '{"existing": "config"}\n' > "${_DOCKER_DAEMON_JSON}"
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  run grep '"existing"' "${_DOCKER_DAEMON_JSON}"
  [ "$status" -eq 0 ]
  run grep "tee.*daemon.json" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

# Escaping was the defect; this is the class. The write had no post-condition at
# all, so a malformed file was indistinguishable from a good one until a daemon
# cold-started days later and refused it -- on claude, that surfaced as a second
# dockerd restart-looping and an unrelated warmup unit failing downstream, a
# hundred tasks from the actual cause.
#
# dockerd --validate is the authoritative check: it exits non-zero and prints the
# parse error, so a bad write fails the provision loudly instead of arming a cold
# start. _DOCKER_VALIDATE_BIN seams it because dockerd does not exist on the macs
# this suite runs on, which is the same absolute-binary problem _OVERRIDE_KEYCHAIN_BIN
# and _AWS_GPG_BIN already carry -- without the seam this branch is unreachable
# under test on every machine that runs the suite most often.
@test "_install_ubuntu_docker: fails when the written daemon.json does not validate" {
  export HAS_DOCKER=1
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  local _stub="${BATS_TEST_TMPDIR}/dockerd-reject"
  cat > "${_stub}" << 'STUB'
#!/usr/bin/env bash
printf 'unable to configure the Docker daemon with file: invalid JSON\n' >&2
exit 1
STUB
  chmod +x "${_stub}"
  export _DOCKER_VALIDATE_BIN="${_stub}"
  run _install_ubuntu_docker
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not validate"* ]]
}

# Positive control for the test above. A non-zero return is a composite outcome,
# so without this the negative case could pass for reasons unrelated to
# validation -- and this also proves production actually reads the seam rather
# than skipping the branch entirely.
@test "_install_ubuntu_docker: succeeds when the written daemon.json validates" {
  export HAS_DOCKER=1
  MOCK_CURL_STDOUT="docker-key-body"; export MOCK_CURL_STDOUT
  export _DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/daemon.json"
  local _stub="${BATS_TEST_TMPDIR}/dockerd-accept"
  cat > "${_stub}" << 'STUB'
#!/usr/bin/env bash
printf 'configuration OK\n'
exit 0
STUB
  chmod +x "${_stub}"
  export _DOCKER_VALIDATE_BIN="${_stub}"
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  [[ "$output" != *"did not validate"* ]]
  python3 -c "import json,sys; json.load(open(sys.argv[1]))" "${_DOCKER_DAEMON_JSON}"
}

# ── docker: rc 3 core / rc 1 other, and the dispatcher's nvidia skip ─────────

@test "_install_ubuntu_docker: clean run returns 0 and installs the keyring and source list" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  [ "$(cat "${_DOCKER_KEYRING}")" = "mock-keyring ${DOCKER_GPG_FPR}" ]
  grep -q "signed-by=${_DOCKER_KEYRING}" "${_DOCKER_SOURCES_LIST}"
  grep -q "apt install docker-ce" "${MOCK_CALLS_FILE}"
  grep -q "usermod -a -G docker bruce" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed docker-ce install returns 3 and later installs still run" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="docker-ce"
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"docker: docker-ce: install failed"* ]]
  grep -q "docker-compose-plugin" "${MOCK_CALLS_FILE}"
  grep -q "usermod" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed containerd.io install is core, rc 3" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="containerd.io"
  run _install_ubuntu_docker
  [ "$status" -eq 3 ]
}

@test "_install_ubuntu_docker: a daemon.json that does not validate returns 3" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  rm -f "${_DOCKER_DAEMON_JSON}"
  local _stub="${BATS_TEST_TMPDIR}/dockerd-reject-core"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${_stub}"
  chmod +x "${_stub}"
  export _DOCKER_VALIDATE_BIN="${_stub}"
  run _install_ubuntu_docker
  [ "$status" -eq 3 ]
}

@test "_install_ubuntu_docker: a failed plugin install returns 1 and the other plugin is still tried" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="docker-buildx-plugin"
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: docker-buildx-plugin: install failed"* ]]
  grep -q "apt install docker-compose-plugin" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed keyring fetch returns 1 and the core installs still run" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export MOCK_CURL_FAIL_URL="download.docker.com"
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: keyring: install failed"* ]]
  # Positive control: the fetch was attempted, so absence below is a failure, not a skip.
  grep -q "curl .*download.docker.com" "${MOCK_CALLS_FILE}"
  [ ! -e "${_DOCKER_KEYRING}" ]
  grep -q "apt install docker-ce " "${MOCK_CALLS_FILE}"
  grep -q "apt install containerd.io" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed keyring fetch with no existing keyring writes no source list" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export MOCK_CURL_FAIL_URL="download.docker.com"
  run --separate-stderr _install_ubuntu_docker
  # Core installs succeed here (the apt shim), so rc 1 is the keyring alone.
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: keyring: install failed"* ]]
  [[ "$stderr" == *"docker: source list: source write skipped (no keyring)"* ]]
  [ ! -e "${_DOCKER_KEYRING}" ]
  [ ! -e "${_DOCKER_SOURCES_LIST}" ]
  grep -q "apt install docker-ce " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed keyring fetch over an existing keyring still writes the source list" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  mkdir -p "$(dirname "${_DOCKER_KEYRING}")"
  printf 'previous-key' > "${_DOCKER_KEYRING}"
  export MOCK_CURL_FAIL_URL="download.docker.com"
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: keyring: install failed"* ]]
  [ "$(cat "${_DOCKER_KEYRING}")" = "previous-key" ]
  grep -q "signed-by=${_DOCKER_KEYRING}" "${_DOCKER_SOURCES_LIST}"
}

@test "_install_ubuntu_docker: a failed usermod returns 1" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_USERMOD_EXIT=1
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: usermod: group add failed"* ]]
  grep -q "usermod" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed source list write returns 1 and the installs still run" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  # tests/mocks/tee swallows real write errors; MOCK_TEE_EXIT is its failure knob.
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: source list: source list write failed"* ]]
  grep -q "^tee ${_DOCKER_SOURCES_LIST}" "${MOCK_CALLS_FILE}"
  grep -q "apt install docker-ce " "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed docker-ce-cli install is core, rc 3" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="docker-ce-cli"
  run _install_ubuntu_docker
  [ "$status" -eq 3 ]
}

@test "_install_ubuntu_docker: a failed apt update is not a failure" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="update"
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  # Positive control: update really failed, and the installs still ran.
  grep -q "^apt update" "${MOCK_CALLS_FILE}"
  grep -q "apt install docker-ce " "${MOCK_CALLS_FILE}"
  grep -q "apt install containerd.io" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: sudo never runs the _DOCKER_VALIDATE_BIN seam outside bats" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  rm -f "${_DOCKER_DAEMON_JSON}"
  # Guard failure would record SEAM-RAN; the production name `dockerd` must
  # resolve to this recorder on PATH, so a real dockerd can never run.
  local _seam="${BATS_TEST_TMPDIR}/seam-dockerd" _mockbin="${BATS_TEST_TMPDIR}/mockbin"
  mkdir -p "${_mockbin}"
  printf '#!/usr/bin/env bash\nprintf "SEAM-RAN %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${_seam}"
  printf '#!/usr/bin/env bash\nprintf "dockerd %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${_mockbin}/dockerd"
  chmod +x "${_seam}" "${_mockbin}/dockerd"
  # SAFETY: outside bats the path seams are ignored, so the resolvers are
  # overridden with fixtures and sudo is shadowed by a recorder (tests/mocks/sudo
  # execs the real command); nothing here reads or writes the host's /etc.
  local _fx="${BATS_TEST_TMPDIR}/fx"
  mkdir -p "${_fx}"
  eval "_docker_keyring_path() { printf '%s\\n' '${_fx}/docker.asc'; }"
  eval "_docker_sources_list_path() { printf '%s\\n' '${_fx}/docker.list'; }"
  eval "_docker_daemon_json_path() { printf '%s\\n' '${_fx}/daemon.json'; }"
  sudo() { printf 'sudo %s\n' "$*" >> "${MOCK_CALLS_FILE}"; return 0; }
  # No status assertion: the sudo recorder writes no keyring, so the install
  # legitimately reports a keyring/source failure; the calls are the evidence.
  PATH="${_mockbin}:${PATH}" BATS_TEST_TMPDIR='' _DOCKER_VALIDATE_BIN="${_seam}" run _install_ubuntu_docker
  grep -q "^sudo dockerd --validate --config-file ${_fx}/daemon.json" "${MOCK_CALLS_FILE}"
  run ! grep -q 'SEAM-RAN' "${MOCK_CALLS_FILE}"
  run ! grep -F "sudo ${_seam}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a failed daemon.json write with no validator is rc 1, not core" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  rm -f "${_DOCKER_DAEMON_JSON}"
  export MOCK_TEE_EXIT=1
  export _DOCKER_VALIDATE_BIN="/nonexistent/dockerd"
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"docker: daemon.json: write failed"* ]]
  # Positive control: both writes failed (list and daemon.json), only core would be 3.
  grep -q "^tee ${_DOCKER_DAEMON_JSON}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_docker: a keyring failure plus a core failure returns 3 and names both" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  export MOCK_CURL_FAIL_URL="download.docker.com"
  export SHIM_APT_FAIL_PKGS="docker-ce"
  run --separate-stderr _install_ubuntu_docker
  [ "$status" -eq 3 ]
  [[ "$stderr" == *"docker: keyring: install failed"* ]]
  [[ "$stderr" == *"docker: docker-ce: install failed"* ]]
}

@test "_install_ubuntu_docker: removes a legacy docker.gpg beside the keyring" {
  export HAS_DOCKER=1
  _docker_fetch_ok
  mkdir -p "$(dirname "${_DOCKER_KEYRING}")"
  printf 'legacy' > "$(dirname "${_DOCKER_KEYRING}")/docker.gpg"
  run _install_ubuntu_docker
  [ "$status" -eq 0 ]
  [ ! -e "$(dirname "${_DOCKER_KEYRING}")/docker.gpg" ]
}

_stub_all_steps_but_docker() {
  local _s
  for _s in inotify kernel_keys perf tmp_inodes workstation powershell go nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools misc; do
    eval "_install_ubuntu_${_s}() { printf 'ran ${_s}\\n' >> \"\${MOCK_CALLS_FILE}\"; }"
  done
  _install_ubuntu_base_packages() { return 0; }
}

@test "install_ubuntu_packages: docker core failure skips nvidia and names both" {
  _stub_all_steps_but_docker
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="docker-ce"
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"skipping nvidia because docker failed"* ]]
  [[ "$stderr" == *"ubuntu packages: failed: docker nvidia"* ]]
  refute_grep '^ran nvidia' "${MOCK_CALLS_FILE}"
  # Positive control: later steps ran, so nvidia's absence is the skip.
  grep -q '^ran k8s_tools' "${MOCK_CALLS_FILE}"
}

@test "install_ubuntu_packages: a docker plugin failure is named but nvidia still runs" {
  _stub_all_steps_but_docker
  export HAS_DOCKER=1
  _docker_fetch_ok
  export SHIM_APT_FAIL_PKGS="docker-buildx-plugin"
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"ubuntu packages: failed: docker"* ]]
  [[ "$stderr" != *"skipping nvidia"* ]]
  grep -q '^ran nvidia' "${MOCK_CALLS_FILE}"
}

# ── nvidia: keyring and list fetched safely ──────────────────────────────────

_nvidia_seams() {
  export _OVERRIDE_NVIDIA_GPU_PRESENT=0
  export _OVERRIDE_NVIDIA_KEYRING="${BATS_TEST_TMPDIR}/nvidia-keyring.gpg"
  export _OVERRIDE_NVIDIA_LIST="${BATS_TEST_TMPDIR}/nvidia-container-toolkit.list"
  export _OVERRIDE_DOCKER_DAEMON_JSON="${BATS_TEST_TMPDIR}/nvidia-daemon.json"
}

@test "_install_ubuntu_nvidia: a failed list fetch returns 1 and leaves the list untouched" {
  _nvidia_seams
  export MOCK_CURL_FAIL_URL="stable/deb/nvidia-container-toolkit.list"
  run --separate-stderr _install_ubuntu_nvidia
  [ "$status" -eq 1 ]
  # Positive control: the list fetch was attempted.
  grep -q "curl .*nvidia-container-toolkit.list" "${MOCK_CALLS_FILE}"
  [ ! -e "${_OVERRIDE_NVIDIA_LIST}" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_nvidia: a successful list fetch writes a signed-by list and leaves no tmp dir" {
  _nvidia_seams
  export MOCK_CURL_STDOUT="deb https://nvidia.github.io/libnvidia-container/stable/deb/\$(ARCH) /"
  run _install_ubuntu_nvidia
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_OVERRIDE_NVIDIA_KEYRING}" "${_OVERRIDE_NVIDIA_LIST}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_nvidia: a failed keyring fetch returns 1 and creates no keyring or list" {
  _nvidia_seams
  export MOCK_CURL_FAIL_URL="libnvidia-container/gpgkey"
  run _install_ubuntu_nvidia
  [ "$status" -eq 1 ]
  [[ "$output" == *"nvidia: keyring: install failed"* ]]
  grep -q "curl .*gpgkey" "${MOCK_CALLS_FILE}"
  [ ! -e "${_OVERRIDE_NVIDIA_KEYRING}" ]
  [ ! -e "${_OVERRIDE_NVIDIA_LIST}" ]
}

# ── _install_ubuntu_k8s_tools ────────────────────────────────────────────────

# Point a pinned tool's real pin variables at a fixture's own sha256 (both
# arches) and its _FOR_VER at the current *_VER, so the caller-name to
# pin-variable wiring runs for real. Never sets the installer's bats seams.
_pin_fetched() {
  local _t="$1" _s _v="${1}_VER"
  _s="$(sha256sum "$2")"
  _s="${_s%% *}"
  export "${_t}_SHA256_AMD64=${_s}" "${_t}_SHA256_ARM64=${_s}" "${_t}_SHA256_FOR_VER=${!_v}"
}

# kind goes through _install_fetched_binary (a plain file as the download). The
# curl stdout is the kubectl key body.
_k8s_env() {
  export HAS_K8S=1
  export KIND_VER="0.22.0"
  export KUBERNETES_VER="v1.29"
  unset HAS_SNAP
  printf 'binary-body' > "${BATS_TEST_TMPDIR}/blob"
  export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/blob"
  _pin_fetched KIND "${MOCK_WGET_FILE}"
  KIND_URL_EXPECTED="$(_release_asset_url kind "${_LINUX_ARCH}")"
  [ -n "${KIND_URL_EXPECTED}" ]
}

@test "_install_ubuntu_k8s_tools: clean run returns 0 and installs kind and the kubectl source" {
  _k8s_env
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  [ -x "${_DL_BIN_DIR}/kind" ]
  [ -f "${_DL_STAMP_DIR}/kind" ]
  [ -s "${_APT_KEYRINGS_DIR}/kubernetes-apt-keyring.gpg" ]
  grep -q "signed-by=${_APT_KEYRINGS_DIR}/kubernetes-apt-keyring.gpg" "${_APT_SOURCES_DIR}/kubernetes.list"
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: kind is fetched from the builder URL and verified against its pin" {
  _k8s_env
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  grep -qE "^wget -O .* ${KIND_URL_EXPECTED}$" "${MOCK_CALLS_FILE}"
  [[ "$output" == *"kind: sha256 verified"* ]]
  [ "$(cat "${_DL_STAMP_DIR}/kind")" = "${KIND_URL_EXPECTED} ${KIND_SHA256_AMD64}" ]
}

# Distinct per-arch pins: only the pin for the running arch matches the fixture.
@test "_install_ubuntu_k8s_tools: kind on arm64 installs with its own pin" {
  export _LINUX_ARCH=arm64
  _k8s_env
  local _good="${KIND_SHA256_ARM64}"
  export KIND_SHA256_AMD64
  KIND_SHA256_AMD64="$(printf 'a%.0s' {1..64})"
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  [[ "${KIND_URL_EXPECTED}" == *"kind-linux-arm64" ]]
  grep -qE "^wget -O .* ${KIND_URL_EXPECTED}$" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_DL_STAMP_DIR}/kind")" = "${KIND_URL_EXPECTED} ${_good}" ]
}

@test "_install_ubuntu_k8s_tools: kind on arm64 fails when the arm64 and amd64 pins are swapped" {
  export _LINUX_ARCH=arm64
  _k8s_env
  local _good="${KIND_SHA256_ARM64}" _bad
  _bad="$(printf 'a%.0s' {1..64})"
  export KIND_SHA256_AMD64="${_good}" KIND_SHA256_ARM64="${_bad}"
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kind: sha256 mismatch: KIND_SHA256_ARM64 expects ${_bad}"* ]]
  [ ! -e "${_DL_BIN_DIR}/kind" ]
  [ ! -e "${_DL_STAMP_DIR}/kind" ]
  # Positive control: the download was attempted and the step went on to kubectl.
  grep -qF -- " ${KIND_URL_EXPECTED}" "${MOCK_CALLS_FILE}"
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: kind on amd64 fails when the pins are swapped" {
  export _LINUX_ARCH=amd64
  _k8s_env
  local _good="${KIND_SHA256_AMD64}" _bad
  _bad="$(printf 'a%.0s' {1..64})"
  export KIND_SHA256_AMD64="${_bad}" KIND_SHA256_ARM64="${_good}"
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kind: sha256 mismatch: KIND_SHA256_AMD64 expects ${_bad}"* ]]
  [ ! -e "${_DL_BIN_DIR}/kind" ]
}

@test "_install_ubuntu_k8s_tools: a stamped, installed kind is not fetched again" {
  _k8s_env
  mkdir -p "${_DL_STAMP_DIR}"
  printf '%s %s\n' "${KIND_URL_EXPECTED}" "${KIND_SHA256_AMD64}" > "${_DL_STAMP_DIR}/kind"
  printf 'old' > "${_DL_BIN_DIR}/kind"
  chmod 0755 "${_DL_BIN_DIR}/kind"
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  [[ "$output" == *"kind: up to date"* ]]
  refute_grep "wget .*kind-linux" "${MOCK_CALLS_FILE}"
  # Positive control: the step ran and reached kubectl.
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: a failed kind download returns 1, names kind" {
  _k8s_env
  export MOCK_WGET_FAIL_URL="kind-linux"
  printf 'old' > "${_DL_BIN_DIR}/kind"
  chmod 0755 "${_DL_BIN_DIR}/kind"
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"k8s_tools: kind:"* ]]
  # Positive control: the kind fetch was really attempted.
  grep -qF -- " ${KIND_URL_EXPECTED}" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_DL_BIN_DIR}/kind")" = "old" ]
  [ ! -e "${_DL_STAMP_DIR}/kind" ]
  [ -z "$(find "${_DL_TMP_ROOT}" -mindepth 1)" ]
  # A kind failure must not stop the step: kubectl still installs.
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: no HAS_K8S skips kind" {
  _k8s_env
  unset HAS_K8S
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  refute_grep "wget" "${MOCK_CALLS_FILE}"
  [ ! -e "${_DL_BIN_DIR}/kind" ]
}

@test "_install_ubuntu_k8s_tools: removes stale helm-stable-debian.list before apt update" {
  # baltocdn sources.list.d file written by pre-PR#155 runs must be purged so
  # apt-get update does not hit the NOSPLIT/unsigned repo on subsequent runs.
  _k8s_env
  unset HAS_K8S
  printf 'stale\n' > "${_APT_SOURCES_DIR}/helm-stable-debian.list"
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  [ ! -e "${_APT_SOURCES_DIR}/helm-stable-debian.list" ]
}

@test "_install_ubuntu_k8s_tools: HAS_SNAP installs helm via snap" {
  _k8s_env
  export HAS_SNAP=1
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  grep -q "snap install helm" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: a failed helm snap install returns 1 and kubectl is still installed" {
  _k8s_env
  export HAS_SNAP=1
  export MOCK_SNAP_EXIT=1
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"k8s_tools: helm:"* ]]
  grep -q "snap install helm" "${MOCK_CALLS_FILE}"
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: a failed kubectl keyring fetch returns 1 and the kubectl install is still attempted" {
  _k8s_env
  export MOCK_CURL_FAIL_URL="pkgs.k8s.io"
  printf 'old' > "${_APT_KEYRINGS_DIR}/kubernetes-apt-keyring.gpg"
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"k8s_tools: kubectl: keyring"* ]]
  grep -q "curl .*pkgs.k8s.io" "${MOCK_CALLS_FILE}"
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_APT_KEYRINGS_DIR}/kubernetes-apt-keyring.gpg")" = "old" ]
  [ -z "$(find "${_DL_TMP_ROOT}" -mindepth 1)" ]
  # An existing non-empty keyring still backs a source list.
  [ -f "${_APT_SOURCES_DIR}/kubernetes.list" ]
}

@test "_install_ubuntu_k8s_tools: a failed keyring fetch with no keyring writes no source list" {
  _k8s_env
  export MOCK_CURL_FAIL_URL="pkgs.k8s.io"
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"k8s_tools: kubectl: source write skipped (no keyring)"* ]]
  [ ! -e "${_APT_SOURCES_DIR}/kubernetes.list" ]
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: a failed kubectl source list write returns 1" {
  _k8s_env
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"k8s_tools: kubectl: source list"* ]]
  # Positive control: the write was really attempted.
  grep -q "tee .*kubernetes.list" "${MOCK_CALLS_FILE}"
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: a failed kubectl apt install returns 1" {
  _k8s_env
  export MOCK_APT_FAIL_SUBCMD=install
  run --separate-stderr _install_ubuntu_k8s_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"k8s_tools: kubectl: install failed"* ]]
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_k8s_tools: does not call get-helm-3 curl installer" {
  # helm curl installer removed; brew handles the no-snap case via
  # _install_ubuntu_brew_packages.
  _k8s_env
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  run grep "get-helm-3" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_k8s_tools: does not call install_kustomize curl installer" {
  # kustomize curl installer removed; brew handles it via
  # _install_ubuntu_brew_packages.
  _k8s_env
  run _install_ubuntu_k8s_tools
  [ "$status" -eq 0 ]
  run grep "install_kustomize.sh" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_brew_packages: installs helm via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install helm" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: installs kustomize via brew" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install kustomize" "${MOCK_CALLS_FILE}"
}

# ── _install_ubuntu_hashicorp ────────────────────────────────────────────────

# Every case that expects vagrant to install sets _LINUX_ARCH and
# MOCK_DPKG_PRINT_ARCH itself: this file also runs on the arm64 test-macos
# runner, so no case may inherit either. MOCK_DPKG_QUERY_EXIT=1 is real
# dpkg-query's answer for a package that is not installed.
_hc_env() {
  export _LINUX_ARCH=amd64 MOCK_DPKG_PRINT_ARCH=amd64 MOCK_DPKG_QUERY_EXIT=1
  export _HASHICORP_KEY_PATH="${REPO_ROOT}/keys/hashicorp.asc"
  export MOCK_APT_GET_SOURCELIST_COPY="${BATS_TEST_TMPDIR}/source-copy"
}

_hc_ring() { printf '%s/hashicorp-archive-keyring.gpg' "${_APT_KEYRINGS_DIR}"; }
_hc_list() { printf '%s/hashicorp.list' "${_HASHICORP_SOURCE_DIR}"; }

# A binary dotfiles installed: the file plus its stamp.
_hc_stamped() {
  mkdir -p "${_DL_STAMP_DIR}"
  printf 'https://example.invalid/%s.zip sha\n' "$1" > "${_DL_STAMP_DIR}/$1"
  printf 'old' > "${_DL_BIN_DIR}/$1"
  /bin/chmod 0755 "${_DL_BIN_DIR}/$1"
}

# Offset of the first occurrence of $2 in $1, so one output can be checked for
# ordering. Prints -1 when absent.
_hc_pos() {
  local _pre
  [[ $1 == *"$2"* ]] || { printf -- '-1'; return 0; }
  _pre="${1%%"$2"*}"
  printf '%s' "${#_pre}"
}

_HC_CONFFILE='[-o][Dpkg::Options::=--force-confdef][-o][Dpkg::Options::=--force-confold]'

@test "_install_ubuntu_hashicorp: the shipped HashiCorp key is the single key HASHICORP_GPG_FPR pins" {
  local _colons
  _colons="$("${_MS_GPG_BIN}" --show-keys --with-colons "${REPO_ROOT}/keys/hashicorp.asc" 2> /dev/null)"
  [ "$(printf '%s\n' "${_colons}" | grep -c '^pub:')" -eq 1 ]
  [ "$(printf '%s\n' "${_colons}" | awk -F: '/^fpr:/{print $10; exit}')" = "${HASHICORP_GPG_FPR}" ]
}

@test "_install_ubuntu_hashicorp: a clean first run installs packer and vagrant with the exact apt-get argv" {
  _hc_env
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path apt-get)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  local _src="Dir::Etc::sourcelist=${_HASHICORP_SOURCE_DIR}/hashicorp.list"
  grep -qxF "argv: apt-get [install][-y]${_HC_CONFFILE}[-o][${_src}][--allow-downgrades][packer=${PACKER_VER}-*]" "${MOCK_CALLS_FILE}"
  grep -qxF "argv: apt-get [install][-y]${_HC_CONFFILE}[-o][${_src}][--allow-downgrades][vagrant=${VAGRANT_VER}-*]" "${MOCK_CALLS_FILE}"
  refute_grep 'apt-mark' "${MOCK_CALLS_FILE}"
  refute_grep 'allow-change-held-packages' "${MOCK_CALLS_FILE}"
  [ -s "$(_hc_ring)" ]
}

@test "_install_ubuntu_hashicorp: each phase prints before its apt-get call returns" {
  _hc_env
  printf 'REFRESH-MARK\n' > "${BATS_TEST_TMPDIR}/upd.txt"
  export MOCK_APT_GET_UPDATE_OUTPUT="${BATS_TEST_TMPDIR}/upd.txt" MOCK_APT_GET_INSTALL_MARK=MARK
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  local _a _b _c _d _e _f
  _a="$(_hc_pos "$output" 'hashicorp: refreshing')"
  _b="$(_hc_pos "$output" 'REFRESH-MARK')"
  _c="$(_hc_pos "$output" "hashicorp: installing packer ${PACKER_VER}")"
  _d="$(_hc_pos "$output" "MARK packer=${PACKER_VER}-*")"
  _e="$(_hc_pos "$output" "hashicorp: installing vagrant ${VAGRANT_VER}")"
  _f="$(_hc_pos "$output" "MARK vagrant=${VAGRANT_VER}-*")"
  [ "${_a}" -ge 0 ]
  [ "${_a}" -lt "${_b}" ]
  [ "${_b}" -lt "${_c}" ]
  [ "${_c}" -lt "${_d}" ]
  [ "${_d}" -lt "${_e}" ]
  [ "${_e}" -lt "${_f}" ]
}

@test "_install_ubuntu_hashicorp: the source line is arch, keyring and codename from dpkg and lsb_release, and lives outside /etc/apt" {
  _hc_env
  export MOCK_LSB_RELEASE_CS=resolute MOCK_LSB_RELEASE_RS=26.04 MOCK_DPKG_PRINT_ARCH=armhf
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ "$(cat "${MOCK_APT_GET_SOURCELIST_COPY}")" = "deb [arch=armhf signed-by=$(_hc_ring)] https://apt.releases.hashicorp.com resolute main" ]
  [ -z "$(ls -A "${_APT_SOURCES_DIR}")" ]
  refute_grep -E '^(sudo )?(tee|install) .*/etc/apt' "${MOCK_CALLS_FILE}"
  grep -q "^lsb_release -cs$" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a stale source file is replaced, not appended to" {
  _hc_env
  export MOCK_LSB_RELEASE_CS=resolute
  printf 'deb [arch=amd64 signed-by=/x] https://apt.releases.hashicorp.com noble main\n' > "$(_hc_list)"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ "$(cat "${MOCK_APT_GET_SOURCELIST_COPY}")" = "deb [arch=amd64 signed-by=$(_hc_ring)] https://apt.releases.hashicorp.com resolute main" ]
}

@test "_install_ubuntu_hashicorp: the refresh fetches only this source and does not clean other lists" {
  _hc_env
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path apt-get)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  grep -qxF "argv: apt-get [update][--error-on=any][-o][Dir::Etc::sourcelist=${_HASHICORP_SOURCE_DIR}/hashicorp.list][-o][Dir::Etc::sourceparts=-][-o][APT::Get::List-Cleanup=0]" "${MOCK_CALLS_FILE}"
  grep -q '^sudo -H apt-get update ' "${MOCK_CALLS_FILE}"
  refute_grep -E '(^| )apt update' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: both tools installed prints two up-to-date lines and touches no apt state" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="ii  ${PACKER_VER}-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *"packer: up to date (${PACKER_VER}-1)"* ]]
  [[ "$output" == *"vagrant: up to date (${VAGRANT_VER}-1)"* ]]
  [[ "$output" != *"hashicorp: refreshing"* ]]
  refute_grep -E 'apt-get (update|install)' "${MOCK_CALLS_FILE}"
  refute_grep 'install -d' "${MOCK_CALLS_FILE}"
  [ ! -e "$(_hc_ring)" ]
  [ ! -e "$(_hc_list)" ]
}

@test "_install_ubuntu_hashicorp: a package in rc state is not done" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="rc  ${PACKER_VER}-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
  refute_grep -F "vagrant=${VAGRANT_VER}-*" "${MOCK_CALLS_FILE}"
  [[ "$output" == *"vagrant: up to date"* ]]
}

@test "_install_ubuntu_hashicorp: a held package at the pinned version is up to date" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="hi  ${PACKER_VER}-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *"packer: up to date (${PACKER_VER}-1)"* ]]
  refute_grep -F "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a held package at an older version is still installed" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="hi  1.0.0-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
  [[ "$output" != *"packer: up to date"* ]]
}

@test "_install_ubuntu_hashicorp: an older installed version is installed again" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="ii  1.0.0-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
  [[ "$output" != *"packer: up to date"* ]]
}

@test "_install_ubuntu_hashicorp: the version match is a prefix on the dotted version, not a regex" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  # 1x16y1 would match the regex 1.16.1; it must not match the literal.
  export MOCK_DPKG_STATUS_packer="ii  1x16x1-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: on arm64 vagrant is skipped and its stamped amd64 copy removed, packer installs" {
  _hc_env
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64
  _hc_stamped vagrant
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *"hashicorp: vagrant: no arm64 build; skipped"* ]]
  [ ! -e "${_DL_BIN_DIR}/vagrant" ]
  [ ! -e "${_DL_STAMP_DIR}/vagrant" ]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
  refute_grep -F "vagrant=" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: the arm64 vagrant skip and removal run even when the refresh fails" {
  _hc_env
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64 MOCK_APT_FAIL_SUBCMD=update
  _hc_stamped vagrant
  run _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$output" == *"hashicorp: vagrant: no arm64 build; skipped"* ]]
  [ ! -e "${_DL_BIN_DIR}/vagrant" ]
  [ ! -e "${_DL_STAMP_DIR}/vagrant" ]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: on arm64 a failed vagrant removal fails the step and keeps the stamp" {
  _hc_env
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64
  _hc_stamped vagrant
  cat > "${SHIM_DIR}/rm" << SHIM
#!/usr/bin/env bash
if [[ "\$*" == *"${_DL_BIN_DIR}/vagrant"* ]]; then exit 1; fi
exec "${REPO_ROOT}/tests/mocks/rm" "\$@"
SHIM
  /bin/chmod +x "${SHIM_DIR}/rm"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: vagrant: remove failed"* ]]
  [ -e "${_DL_STAMP_DIR}/vagrant" ]
  [ -e "${_DL_BIN_DIR}/vagrant" ]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: an empty codename writes no source and refreshes nothing" {
  _hc_env
  export MOCK_LSB_RELEASE_CS=""
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: cannot determine codename; source not written"* ]]
  [ ! -e "$(_hc_list)" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: an empty architecture writes no source and refreshes nothing" {
  _hc_env
  export MOCK_DPKG_PRINT_ARCH=""
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: cannot determine arch; source not written"* ]]
  [ ! -e "$(_hc_list)" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a failed source directory creation returns 1 before any apt call" {
  _hc_env
  local _real_install
  _real_install="$(PATH="${_GO_CLEAN_PATH}" command -v install)"
  cat > "${SHIM_DIR}/install" << SHIM
#!/usr/bin/env bash
if [[ "\$1" == "-d" && "\$*" == *"${_HASHICORP_SOURCE_DIR}"* ]]; then exit 1; fi
exec "${_real_install}" "\$@"
SHIM
  /bin/chmod +x "${SHIM_DIR}/install"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a failed source write returns 1 before any apt call" {
  _hc_env
  SHIM_TEE_FAIL_ARGS="$(_hc_list)"
  export SHIM_TEE_FAIL_ARGS
  run _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a key that is not the pinned one removes the keyring and installs nothing" {
  _hc_env
  export _HASHICORP_KEY_PATH="${REPO_ROOT}/tests/fixtures/albert-obs.asc"
  printf 'previous' > "$(_hc_ring)"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [ ! -e "$(_hc_ring)" ]
  [ ! -e "$(_hc_list)" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: the key, keyring and source-directory seams are ignored outside bats" {
  _hc_env
  local _t="${BATS_TEST_TMPDIR}"
  # With BATS_TEST_TMPDIR empty the step must fall back to the production
  # paths; stub every write so the fallback is observable and harmless. The
  # stubs log to a file because the tee call redirects the stub's stdout.
  sudo() {
    printf 'SUDO %s\n' "$*" >> "${_t}/stub.log"
    [[ $1 == tee ]] && cat > /dev/null
    return 0
  }
  _build_pinned_keyring() { printf 'KEY %s\n' "$*" >> "${_t}/stub.log"; return 0; }
  _hc_without_bats() {
    local BATS_TEST_TMPDIR=""
    _install_ubuntu_hashicorp
  }
  run _hc_without_bats
  [ "$status" -eq 0 ]
  grep -qxF "KEY ${DOTFILES_REPO_ROOT}/keys/hashicorp.asc /usr/share/keyrings/hashicorp-archive-keyring.gpg ${HASHICORP_GPG_FPR}" "${_t}/stub.log"
  grep -qxF "SUDO install -d -m 0755 /var/lib/dotfiles" "${_t}/stub.log"
  grep -qxF "SUDO tee /var/lib/dotfiles/hashicorp.list" "${_t}/stub.log"
  refute_grep -F "${_t}/hashicorp-source" "${_t}/stub.log"
}

@test "_install_ubuntu_hashicorp: a failed packer install returns 1, keeps packer's stamped copy, and still handles vagrant" {
  _hc_env
  export SHIM_APT_FAIL_PKGS="packer=${PACKER_VER}-*"
  _hc_stamped packer
  _hc_stamped vagrant
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: packer: install failed"* ]]
  [ -e "${_DL_BIN_DIR}/packer" ]
  [ -e "${_DL_STAMP_DIR}/packer" ]
  grep -qF "vagrant=${VAGRANT_VER}-*" "${MOCK_CALLS_FILE}"
  [ ! -e "${_DL_BIN_DIR}/vagrant" ]
  [ ! -e "${_DL_STAMP_DIR}/vagrant" ]
}

@test "_install_ubuntu_hashicorp: a failed refresh installs nothing, leaves installed copies, and ends with the re-run line" {
  _hc_env
  export MOCK_APT_FAIL_SUBCMD=update
  _hc_stamped packer
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: apt-get update failed for apt.releases.hashicorp.com (rc 100): "* ]]
  [[ "$stderr" == *"packer and vagrant not installed (installed copies, if any, untouched); re-run ./setup_env.sh -t developer"* ]]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
  [ -e "${_DL_BIN_DIR}/packer" ]
  [ -s "$(_hc_ring)" ]
}

@test "_install_ubuntu_hashicorp: install stdout reaches stdout and its E: lines reach stderr" {
  _hc_env
  printf 'Setting up packer\nE: boom\n' > "${BATS_TEST_TMPDIR}/inst.txt"
  export MOCK_APT_GET_INSTALL_OUTPUT="${BATS_TEST_TMPDIR}/inst.txt"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *"Setting up packer"* ]]
  [[ "$output" != *"E: boom"* ]]
  [[ "$stderr" == *"E: boom"* ]]
}

@test "_install_ubuntu_hashicorp: a failed install names the tool and prints apt's stderr" {
  _hc_env
  printf 'E: Unable to fetch\n' > "${BATS_TEST_TMPDIR}/inst.txt"
  export MOCK_APT_GET_INSTALL_OUTPUT="${BATS_TEST_TMPDIR}/inst.txt" MOCK_APT_FAIL_SUBCMD=install
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"E: Unable to fetch"* ]]
  [[ "$stderr" == *"hashicorp: packer: install failed"* ]]
  [[ "$stderr" == *"hashicorp: vagrant: install failed"* ]]
}

@test "_install_ubuntu_hashicorp: stamped consul, vault and nomad are removed with a line each" {
  _hc_env
  local _t
  for _t in consul vault nomad; do _hc_stamped "${_t}"; done
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  for _t in consul vault nomad; do
    [ ! -e "${_DL_BIN_DIR}/${_t}" ]
    [ ! -e "${_DL_STAMP_DIR}/${_t}" ]
    [[ "$output" == *"hashicorp: removed ${_DL_BIN_DIR}/${_t} (installed by dotfiles)"* ]]
  done
}

@test "_install_ubuntu_hashicorp: an unstamped consul is kept and named, with the command to remove it" {
  _hc_env
  printf 'mine' > "${_DL_BIN_DIR}/consul"
  /bin/chmod 0755 "${_DL_BIN_DIR}/consul"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ "$(cat "${_DL_BIN_DIR}/consul")" = "mine" ]
  [[ "$stderr" == *"${_DL_BIN_DIR}/consul"* ]]
  [[ "$stderr" == *"sudo rm ${_DL_BIN_DIR}/consul"* ]]
  [[ "$stderr" != *"shadows /usr/bin/consul"* ]]
}

@test "_install_ubuntu_hashicorp: an unstamped packer is kept and the warning says it shadows /usr/bin/packer" {
  _hc_env
  printf 'mine' > "${_DL_BIN_DIR}/packer"
  /bin/chmod 0755 "${_DL_BIN_DIR}/packer"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ "$(cat "${_DL_BIN_DIR}/packer")" = "mine" ]
  [[ "$stderr" == *"sudo rm ${_DL_BIN_DIR}/packer"* ]]
  [[ "$stderr" == *"shadows /usr/bin/packer"* ]]
}

@test "_install_ubuntu_hashicorp: the stamped copy is removed only after the apt install succeeds" {
  _hc_env
  export MOCK_APT_FAIL_SUBCMD=install
  _hc_stamped packer
  run _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [ -e "${_DL_BIN_DIR}/packer" ]
  [ -e "${_DL_STAMP_DIR}/packer" ]
}

@test "_install_ubuntu_hashicorp: a second run after migration prints two up-to-date lines and removes nothing" {
  _hc_env
  _hc_stamped packer
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="ii  ${PACKER_VER}-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *"packer: up to date"* ]]
  [[ "$output" == *"vagrant: up to date"* ]]
  [[ "$output" != *"hashicorp: removed"* ]]
}

@test "_install_ubuntu_hashicorp: an already-installed tool still has its stamped copy removed" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="ii  ${PACKER_VER}-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  _hc_stamped packer
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *"packer: up to date (${PACKER_VER}-1)"* ]]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
  [ ! -e "${_DL_BIN_DIR}/packer" ]
  [ ! -e "${_DL_STAMP_DIR}/packer" ]
}

# ── _install_ubuntu_hashicorp: failure diagnostics ──────────────────────────

# Make `rm` fail when its arguments contain $1; everything else goes to the mock.
_hc_rm_fails_on() {
  cat > "${SHIM_DIR}/rm" << SHIM
#!/usr/bin/env bash
if [[ "\$*" == *"$1"* ]]; then exit 1; fi
exec "${REPO_ROOT}/tests/mocks/rm" "\$@"
SHIM
  /bin/chmod +x "${SHIM_DIR}/rm"
}

# Index of the first line of the array named $1 that contains $2; -1 when none.
_hc_line_index() {
  local -n _arr="$1"
  local _i
  for _i in "${!_arr[@]}"; do
    [[ ${_arr[${_i}]} == *"$2"* ]] && { printf '%s' "${_i}"; return 0; }
  done
  printf -- '-1'
}

_hc_refresh_fixture() {
  export MOCK_APT_GET_UPDATE_OUTPUT="${REPO_ROOT}/tests/fixtures/apt/update-hashicorp-$1.txt" MOCK_APT_FAIL_SUBCMD=update
}

@test "_install_ubuntu_hashicorp: a never-fetched refresh prints apt's output, the failure line, then the rotation hint, and installs nothing" {
  _hc_env
  _hc_refresh_fixture never-fetched
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  local _o _f _h
  _o="$(_hc_line_index stderr_lines "is not signed")"
  _f="$(_hc_line_index stderr_lines "hashicorp: apt-get update failed for apt.releases.hashicorp.com (rc 100)")"
  _h="$(_hc_line_index stderr_lines "is not verified by keys/hashicorp.asc")"
  [ "${_o}" -ge 0 ]
  [ "${_f}" -gt "${_o}" ]
  [ "${_h}" -eq $((_f + 1)) ]
  [[ "${stderr_lines[${_f}]}" == *"; see the next line" ]]
  [[ "${stderr_lines[${_f}]}" != *"re-run"* ]]
  [[ "${stderr_lines[${_h}]}" == *"re-vendor keys/hashicorp.asc from https://apt.releases.hashicorp.com/gpg"* ]]
  [[ "${stderr_lines[${_h}]}" == *"also edit HASHICORP_GPG_FPR in lib/constants.sh"* ]]
  [ -s "$(_hc_ring)" ]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a stale-rotated refresh whose only rotation token is NO_PUBKEY still prints the hint" {
  _hc_env
  _hc_refresh_fixture stale-rotated
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" != *"is not signed"* ]]
  [[ "$stderr" == *"is not verified by keys/hashicorp.asc"* ]]
  [[ "$stderr" == *"; see the next line"* ]]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a refresh whose signer check cannot run says so instead of reading as no rotation" {
  _hc_env
  # never-fetched prints the rotation hint when the parser runs (test above), so
  # only the parser failure can take it away here.
  _hc_refresh_fixture never-fetched
  _apt_stale_signer_hosts() { printf '_apt_scan_failed_hosts: signer lists undefined\n' >&2; return 1; }
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: could not check the refresh output for a key rotation (the signer parser failed, see above); a rotated key is not ruled out"* ]]
  [[ "$stderr" != *"is not verified by keys/hashicorp.asc"* ]]
  [[ "$stderr" != *"; see the next line"* ]]
  [[ "$stderr" == *"; re-run ./setup_env.sh -t developer"* ]]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: an unserved codename says the repo returned 404 and prints no rotation hint" {
  _hc_env
  _hc_refresh_fixture no-release
  export MOCK_LSB_RELEASE_CS=resolute
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"returned 404 for resolute: if resolute is a new release, wait for HashiCorp to publish it; otherwise re-run ./setup_env.sh -t developer"* ]]
  [[ "$stderr" != *"is not verified by keys/hashicorp.asc"* ]]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a held apt lock names the lock and ends with the re-run line, no rotation hint" {
  _hc_env
  _hc_refresh_fixture lock
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Could not get lock"* ]]
  [[ "$stderr" == *"packer and vagrant not installed (installed copies, if any, untouched); re-run ./setup_env.sh -t developer"* ]]
  [[ "$stderr" != *"is not verified by keys/hashicorp.asc"* ]]
  [[ "$stderr" != *"returned 404"* ]]
  refute_grep 'apt-get install' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a clean refresh prints neither the failure line nor the rotation hint" {
  _hc_env
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"apt-get update failed"* ]]
  [[ "$stderr" != *"is not verified by keys/hashicorp.asc"* ]]
}

@test "_install_ubuntu_hashicorp: an empty refresh output prints no blank line on success" {
  _hc_env
  : > "${BATS_TEST_TMPDIR}/empty.txt"
  export MOCK_APT_GET_UPDATE_OUTPUT="${BATS_TEST_TMPDIR}/empty.txt"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$output" == *$'hashicorp: refreshing apt.releases.hashicorp.com\nhashicorp: installing packer'* ]]
}

@test "_install_ubuntu_hashicorp: an empty refresh output prints no blank line before the failure line" {
  _hc_env
  : > "${BATS_TEST_TMPDIR}/empty.txt"
  export MOCK_APT_GET_UPDATE_OUTPUT="${BATS_TEST_TMPDIR}/empty.txt" MOCK_APT_FAIL_SUBCMD=update
  # bats trims leading blank lines from $stderr, so read the raw stream.
  local _rc=0
  _install_ubuntu_hashicorp > /dev/null 2> "${BATS_TEST_TMPDIR}/err.txt" || _rc=$?
  [ "${_rc}" -eq 1 ]
  [[ "$(head -n 1 "${BATS_TEST_TMPDIR}/err.txt")" == *"hashicorp: apt-get update failed"* ]]
}

@test "_install_ubuntu_hashicorp: a version apt does not list gets the not-published hint" {
  _hc_env
  export VAGRANT_VER=9.9.9 MOCK_APT_FAIL_SUBCMD=install
  export MOCK_APT_GET_INSTALL_OUTPUT="${REPO_ROOT}/tests/fixtures/apt/install-version-not-found.txt"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: vagrant: install failed"* ]]
  [[ "$stderr" == *"9.9.9 not found in apt.releases.hashicorp.com: HashiCorp has probably not published 9.9.9 to apt yet (check-versions can pin a release first), so wait and re-run ./setup_env.sh -t developer; if apt.releases.hashicorp.com already lists 9.9.9, re-run now, since apt-daily may have deleted this source's lists mid-run)"* ]]
}

@test "_install_ubuntu_hashicorp: a Signed-By conflict gets the other-source hint" {
  _hc_env
  printf "E: Conflicting values set for option Signed-By regarding source https://apt.releases.hashicorp.com/ noble: /a != /b\n" > "${BATS_TEST_TMPDIR}/inst.txt"
  export MOCK_APT_GET_INSTALL_OUTPUT="${BATS_TEST_TMPDIR}/inst.txt" MOCK_APT_FAIL_SUBCMD=install
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: packer: install failed (another source for apt.releases.hashicorp.com names a different signed-by keyring; remove it, this step supplies the source)"* ]]
}

@test "_install_ubuntu_hashicorp: a held package gets the unhold hint" {
  _hc_env
  printf "E: Held packages were changed and -y was used without --allow-change-held-packages.\n" > "${BATS_TEST_TMPDIR}/inst.txt"
  export MOCK_APT_GET_INSTALL_OUTPUT="${BATS_TEST_TMPDIR}/inst.txt" MOCK_APT_FAIL_SUBCMD=install
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: packer: install failed (packer is held: run sudo apt-mark unhold packer, then re-run)"* ]]
  [[ "$stderr" == *"hashicorp: vagrant: install failed (vagrant is held: run sudo apt-mark unhold vagrant, then re-run)"* ]]
}

@test "_install_ubuntu_hashicorp: an install failure matching no hint ends with the re-run default" {
  _hc_env
  printf "E: Failed to fetch https://apt.releases.hashicorp.com/pool/main/v/vagrant/vagrant_2.4.9-1_amd64.deb  Connection timed out\n" > "${BATS_TEST_TMPDIR}/inst.txt"
  export MOCK_APT_GET_INSTALL_OUTPUT="${BATS_TEST_TMPDIR}/inst.txt" MOCK_APT_FAIL_SUBCMD=install
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: vagrant: install failed; re-run ./setup_env.sh -t developer"* ]]
  [[ "$stderr" != *"not found in apt.releases.hashicorp.com"* ]]
  [[ "$stderr" != *"is held"* ]]
}

# ── _install_ubuntu_hashicorp: hand-written source warning ──────────────────

_HC_HOST_LINE='deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com noble main'

@test "_install_ubuntu_hashicorp: a live hashicorp.list in sources.list.d is named, and the step still installs with rc 0" {
  _hc_env
  printf '%s\n' "${_HC_HOST_LINE}" > "${_APT_SOURCES_DIR}/hashicorp.list"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"hashicorp: ${_APT_SOURCES_DIR}/hashicorp.list also configures apt.releases.hashicorp.com; -t update will move packer and vagrant off their pins until it is removed (this step supplies the source)"* ]]
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a live entry in the main sources.list is named" {
  _hc_env
  printf '  %s\n' "${_HC_HOST_LINE}" > "${_APT_SOURCES_LIST}"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"hashicorp: ${_APT_SOURCES_LIST} also configures apt.releases.hashicorp.com"* ]]
}

@test "_install_ubuntu_hashicorp: a hashicorp.sources stanza with URIs and no Enabled line is named" {
  _hc_env
  printf 'Types: deb\nURIs: https://apt.releases.hashicorp.com\nSuites: noble\nComponents: main\n' > "${_APT_SOURCES_DIR}/hashicorp.sources"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"hashicorp: ${_APT_SOURCES_DIR}/hashicorp.sources also configures apt.releases.hashicorp.com"* ]]
}

@test "_install_ubuntu_hashicorp: a lowercase uris: field and enabled: yes are read as apt reads them" {
  _hc_env
  printf 'Types: deb\nuris: https://apt.releases.hashicorp.com\nenabled: yes\n' > "${_APT_SOURCES_DIR}/hashicorp.sources"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"hashicorp: ${_APT_SOURCES_DIR}/hashicorp.sources also configures apt.releases.hashicorp.com"* ]]
}

@test "_install_ubuntu_hashicorp: commented-out, disabled, and non-apt-read files raise no warning" {
  _hc_env
  printf '# %s\n' "${_HC_HOST_LINE}" > "${_APT_SOURCES_DIR}/commented.list"
  printf 'Types: deb\nURIs: https://apt.releases.hashicorp.com\nEnabled: no\n' > "${_APT_SOURCES_DIR}/off.sources"
  printf '%s\n' "${_HC_HOST_LINE}" > "${_APT_SOURCES_DIR}/hashicorp.list.save"
  printf '%s\n' "${_HC_HOST_LINE}" > "${_APT_SOURCES_DIR}/hashicorp.list.distUpgrade"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"also configures"* ]]
}

@test "_install_ubuntu_hashicorp: no source file anywhere raises no warning" {
  _hc_env
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"also configures"* ]]
}

# ── _install_ubuntu_hashicorp: review fixes ─────────────────────────────────

@test "_install_ubuntu_hashicorp: a failed vagrant removal on arm64 returns 1 with no apt-get update when packer is up to date" {
  _hc_env
  unset MOCK_DPKG_QUERY_EXIT
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64 MOCK_DPKG_STATUS_packer="ii  ${PACKER_VER}-1"
  _hc_stamped vagrant
  _hc_rm_fails_on "${_DL_BIN_DIR}/vagrant"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: vagrant: remove failed"* ]]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_hashicorp: a failed keyring removal for a wrong key is named, and the step still returns 1" {
  _hc_env
  export _HASHICORP_KEY_PATH="${REPO_ROOT}/tests/fixtures/albert-obs.asc"
  printf 'previous' > "$(_hc_ring)"
  _hc_rm_fails_on "$(_hc_ring)"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"hashicorp: could not remove $(_hc_ring)"* ]]
}

@test "_install_ubuntu_hashicorp: an unstamped vagrant on arm64 is not said to shadow /usr/bin/vagrant" {
  _hc_env
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64
  printf 'mine' > "${_DL_BIN_DIR}/vagrant"
  /bin/chmod 0755 "${_DL_BIN_DIR}/vagrant"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ -e "${_DL_BIN_DIR}/vagrant" ]
  [[ "$stderr" == *"sudo rm ${_DL_BIN_DIR}/vagrant"* ]]
  [[ "$stderr" != *"shadows"* ]]
}

@test "_install_ubuntu_hashicorp: a stamp whose binary is already gone is removed without a removed-binary line" {
  _hc_env
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64
  _hc_stamped vagrant
  /bin/rm -f "${_DL_BIN_DIR}/vagrant"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ ! -e "${_DL_STAMP_DIR}/vagrant" ]
  [[ "$output" != *"hashicorp: removed"* ]]
}

# ── _install_ubuntu_hashicorp: pinning the diagnostics' filters ─────────────

@test "_hashicorp_rotation_hint_fires: each rotation token on a W: line naming the host fires" {
  local _tok
  for _tok in NO_PUBKEY EXPKEYSIG EXPSIG KEYEXPIRED REVKEYSIG "is not signed" "is no longer signed"; do
    run _hashicorp_rotation_hint_fires "W: https://apt.releases.hashicorp.com noble InRelease: ${_tok}"
    [ "$status" -eq 0 ] || { printf 'token not recognised: %s\n' "${_tok}" >&3; return 1; }
  done
}

@test "_hashicorp_rotation_hint_fires: a token off a W:/E: line, or on another host's line, does not fire" {
  run _hashicorp_rotation_hint_fires "Err:1 https://apt.releases.hashicorp.com noble InRelease NO_PUBKEY FC9CA96ACA026560"
  [ "$status" -eq 1 ]
  run _hashicorp_rotation_hint_fires "  https://apt.releases.hashicorp.com noble InRelease: NO_PUBKEY FC9CA96ACA026560"
  [ "$status" -eq 1 ]
  run _hashicorp_rotation_hint_fires "W: https://example.invalid/repo noble InRelease: NO_PUBKEY ABCDEF"
  [ "$status" -eq 1 ]
  # A host that merely contains the name is another source, so the match must be whole-host.
  run _hashicorp_rotation_hint_fires "W: https://apt.releases.hashicorp.com.mirror.example noble InRelease: NO_PUBKEY ABCDEF"
  [ "$status" -eq 1 ]
  run _hashicorp_rotation_hint_fires "W: https://apt.releases.hashicorp.com noble InRelease: connection reset"
  [ "$status" -eq 1 ]
}

# The signer lists and DOTFILES_REPO_ROOT are readonly, so the parser's own failure
# is stood in for by redefining it: rc 1 is what _apt_scan_failed_hosts returns when
# it cannot run.
@test "_hashicorp_rotation_hint_fires: returns 2, not 1, when the signer parser fails" {
  _apt_stale_signer_hosts() { printf '_apt_scan_failed_hosts: signer lists undefined\n' >&2; return 1; }
  run --separate-stderr _hashicorp_rotation_hint_fires "W: https://apt.releases.hashicorp.com noble InRelease: NO_PUBKEY ABCDEF"
  [ "$status" -eq 2 ]
}

@test "_hashicorp_rotation_hint_fires: a failed parser's partial output still returns 2, never 0" {
  _apt_stale_signer_hosts() { printf 'apt.releases.hashicorp.com\tNO_PUBKEY\n'; return 1; }
  run _hashicorp_rotation_hint_fires "W: https://apt.releases.hashicorp.com noble InRelease: NO_PUBKEY ABCDEF"
  [ "$status" -eq 2 ]
}

@test "_install_ubuntu_hashicorp: a lowercase enabled: no stanza raises no warning" {
  _hc_env
  printf 'Types: deb\nuris: https://apt.releases.hashicorp.com\nenabled: no\n' > "${_APT_SOURCES_DIR}/hashicorp.sources"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"also configures"* ]]
}

@test "_install_ubuntu_hashicorp: an indented Enabled: no is a continuation line, so the stanza still warns" {
  _hc_env
  # deb822: a line starting with whitespace continues the previous field, so
  # "  Enabled: no" belongs to URIs: and does not disable the stanza.
  printf 'Types: deb\nURIs: https://apt.releases.hashicorp.com\n  Enabled: no\n' > "${_APT_SOURCES_DIR}/hashicorp.sources"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"${_APT_SOURCES_DIR}/hashicorp.sources also configures apt.releases.hashicorp.com"* ]]
}

@test "_install_ubuntu_hashicorp: an indented URIs: line is a continuation line, so the file is not a source" {
  _hc_env
  printf 'Types: deb\n  URIs: https://apt.releases.hashicorp.com\n' > "${_APT_SOURCES_DIR}/hashicorp.sources"
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"also configures"* ]]
}

@test "_install_ubuntu_hashicorp: the failure line carries the first E: line, not the last line" {
  _hc_env
  printf 'E: first problem\nE: second problem\nReading package lists... Done\n' > "${BATS_TEST_TMPDIR}/upd.txt"
  export MOCK_APT_GET_UPDATE_OUTPUT="${BATS_TEST_TMPDIR}/upd.txt" MOCK_APT_FAIL_SUBCMD=update
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  local _f
  _f="$(_hc_line_index stderr_lines "hashicorp: apt-get update failed")"
  [ "${_f}" -ge 0 ]
  [[ "${stderr_lines[${_f}]}" == *"(rc 100): E: first problem; "* ]]
}

@test "_install_ubuntu_hashicorp: with no E: line the failure line carries the last line" {
  _hc_env
  printf 'W: something odd\nlast line here\n' > "${BATS_TEST_TMPDIR}/upd.txt"
  export MOCK_APT_GET_UPDATE_OUTPUT="${BATS_TEST_TMPDIR}/upd.txt" MOCK_APT_FAIL_SUBCMD=update
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  local _f
  _f="$(_hc_line_index stderr_lines "hashicorp: apt-get update failed")"
  [[ "${stderr_lines[${_f}]}" == *"(rc 100): last line here; "* ]]
}

@test "_install_ubuntu_hashicorp: a Release-file complaint on a non-first E: line gives no 404 text" {
  _hc_env
  printf "E: Failed to fetch https://apt.releases.hashicorp.com/x\nE: The repository 'y' does not have a Release file.\n" > "${BATS_TEST_TMPDIR}/upd.txt"
  export MOCK_APT_GET_UPDATE_OUTPUT="${BATS_TEST_TMPDIR}/upd.txt" MOCK_APT_FAIL_SUBCMD=update
  run --separate-stderr _install_ubuntu_hashicorp
  [ "$status" -eq 1 ]
  local _f
  _f="$(_hc_line_index stderr_lines "hashicorp: apt-get update failed")"
  [[ "${stderr_lines[${_f}]}" == *"; re-run ./setup_env.sh -t developer" ]]
  [[ "$stderr" != *"returned 404"* ]]
}

@test "_install_ubuntu_hashicorp: a stamped dangling symlink at the binary path is removed and reported" {
  _hc_env
  export _LINUX_ARCH=arm64 MOCK_DPKG_PRINT_ARCH=arm64
  _hc_stamped vagrant
  /bin/rm -f "${_DL_BIN_DIR}/vagrant"
  ln -s "${BATS_TEST_TMPDIR}/nowhere" "${_DL_BIN_DIR}/vagrant"
  run _install_ubuntu_hashicorp
  [ "$status" -eq 0 ]
  [ ! -L "${_DL_BIN_DIR}/vagrant" ]
  [[ "$output" == *"hashicorp: removed ${_DL_BIN_DIR}/vagrant"* ]]
}

# telepresence, cf-terraforming and docker-compose are retired (R6): docker compose
# comes from docker-compose-plugin and the other two have no caller. kind and yq
# are the positive control that the three steps really fetched something.
@test "retired tools: k8s, cloud_tools and misc steps never fetch telepresence, cf-terraforming or docker-compose" {
  _k8s_env
  _cloud_env
  _misc_env
  run _install_ubuntu_k8s_tools
  run _install_ubuntu_cloud_tools
  run _install_ubuntu_misc
  grep -q "^wget .*kind" "${MOCK_CALLS_FILE}"
  grep -q "^wget .*yq" "${MOCK_CALLS_FILE}"
  refute_grep "^wget .*(telepresence|cf-terraforming|docker-compose)" "${MOCK_CALLS_FILE}" -E
  refute_grep "telepresence|cf-terraforming" "${MOCK_CALLS_FILE}" -E
}

# ── _install_ubuntu_cloud_tools ──────────────────────────────────────────────

_cloud_env() {
  export HAS_DEVTOOLS=1
  unset RESOLUTE
}

@test "_install_ubuntu_cloud_tools: installs google-cloud-cli packages, not retired google-cloud-sdk names" {
  unset HAS_DEVTOOLS
  run _install_ubuntu_cloud_tools
  [ "$status" -eq 0 ]
  grep -q "apt install google-cloud-cli -y" "${MOCK_CALLS_FILE}"
  grep -q "apt install google-cloud-cli-app-engine-go" "${MOCK_CALLS_FILE}"
  refute_grep "apt install google-cloud-sdk" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_cloud_tools: HAS_DEVTOOLS installs no teleport package, keyring or source" {
  _cloud_env
  run _install_ubuntu_cloud_tools
  [ "$status" -eq 0 ]
  # Positive control: the HAS_DEVTOOLS arm ran.
  grep -q "apt-get install.*cloudflare-warp" "${MOCK_CALLS_FILE}"
  # The retired-file purge names teleport in an rm, so check only install, fetch and write.
  refute_grep "apt install.*teleport" "${MOCK_CALLS_FILE}"
  refute_grep "curl .*teleport" "${MOCK_CALLS_FILE}"
  refute_grep "tee .*teleport" "${MOCK_CALLS_FILE}"
  [ ! -e "${_APT_SOURCES_DIR}/teleport.list" ]
  [ ! -e "${_APT_KEYRINGS_DIR}/teleport-pubkey.gpg" ]
}

@test "_install_ubuntu_cloud_tools: on RESOLUTE uses noble for cloudflare repo" {
  export RESOLUTE=1
  export HAS_DEVTOOLS=1
  export _CF_SOURCES_LIST="${BATS_TEST_TMPDIR}/cloudflare.list"
  run _install_ubuntu_cloud_tools
  [ "$status" -eq 0 ]
  grep -q "noble" "${_CF_SOURCES_LIST}"
  run grep "resolute" "${_CF_SOURCES_LIST}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_cloud_tools: clean run returns 0, writes the source lists" {
  _cloud_env
  run _install_ubuntu_cloud_tools
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_APT_KEYRINGS_DIR}/cloudflare-warp-archive-keyring.gpg" "${_APT_SOURCES_DIR}/cloudflare-client.list"
  grep -q "signed-by=${_APT_KEYRINGS_DIR}/cloud.google.gpg" "${_APT_SOURCES_DIR}/google-cloud-sdk.list"
}

@test "_install_ubuntu_cloud_tools: a failed cloudflared keyring fetch with no keyring returns 1, writes no list, and gcloud still runs" {
  _cloud_env
  export MOCK_CURL_FAIL_URL="pkg.cloudflareclient.com"
  run --separate-stderr _install_ubuntu_cloud_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cloud_tools: cloudflared: keyring"* ]]
  [[ "$stderr" == *"cloud_tools: cloudflared: source write skipped (no keyring)"* ]]
  [ ! -e "${_APT_SOURCES_DIR}/cloudflare-client.list" ]
  # Positive controls: the fetch was attempted and the sibling completed.
  grep -q "curl .*pkg.cloudflareclient.com" "${MOCK_CALLS_FILE}"
  [ -s "${_APT_SOURCES_DIR}/google-cloud-sdk.list" ]
}

@test "_install_ubuntu_cloud_tools: a failed cloudflared apt install returns 1 and gcloud is still attempted" {
  _cloud_env
  export SHIM_APT_FAIL_PKGS="cloudflare-warp"
  run --separate-stderr _install_ubuntu_cloud_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cloud_tools: cloudflared: install failed"* ]]
  grep -q "apt-get install.*cloudflare-warp" "${MOCK_CALLS_FILE}"
  grep -q "apt install google-cloud-cli -y" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_cloud_tools: a failed gcloud package install returns 1 and the second package is still attempted" {
  _cloud_env
  export SHIM_APT_FAIL_PKGS="google-cloud-cli"
  run --separate-stderr _install_ubuntu_cloud_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cloud_tools: gcloud: google-cloud-cli install failed"* ]]
  grep -q "apt install google-cloud-cli-app-engine-go" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_cloud_tools: a failed google-cloud-cli-app-engine-go install returns 1" {
  _cloud_env
  export SHIM_APT_FAIL_PKGS="google-cloud-cli-app-engine-go"
  run --separate-stderr _install_ubuntu_cloud_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cloud_tools: gcloud: google-cloud-cli-app-engine-go install failed"* ]]
  # Positive control: the first package was not the one that failed.
  [[ "$stderr" != *"gcloud: google-cloud-cli install failed"* ]]
}

_cloud_tee_failure() {
  _cloud_env
  export SHIM_TEE_FAIL_ARGS="$1"
  run --separate-stderr _install_ubuntu_cloud_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cloud_tools: $2: source list write failed"* ]]
  # Positive control: the write was really attempted, and only that one failed.
  grep -q "tee .*$1" "${MOCK_CALLS_FILE}"
  [ "$(grep -c 'source list write failed' <<< "${stderr}")" -eq 1 ]
}

@test "_install_ubuntu_cloud_tools: a failed cloudflared source list write returns 1" {
  _cloud_tee_failure "cloudflare-client.list" cloudflared
}

@test "_install_ubuntu_cloud_tools: a failed gcloud source list write returns 1" {
  _cloud_tee_failure "google-cloud-sdk.list" gcloud
}

_cloud_keyring_failure() {
  _cloud_env
  local _ring="${_APT_KEYRINGS_DIR}/$1"
  printf 'old' > "${_ring}"
  export MOCK_CURL_FAIL_URL="$2"
  run --separate-stderr _install_ubuntu_cloud_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cloud_tools: $3: keyring install failed"* ]]
  grep -q "curl .*$2" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_ring}")" = "old" ]
  # The prior keyring still backs the source list, so only the keyring failed.
  [[ "$stderr" != *"source write skipped"* ]]
}

@test "_install_ubuntu_cloud_tools: a failed cloudflared keyring fetch with a prior keyring returns 1 and keeps it" {
  _cloud_keyring_failure cloudflare-warp-archive-keyring.gpg pkg.cloudflareclient.com cloudflared
}

@test "_install_ubuntu_cloud_tools: a failed gcloud keyring fetch with a prior keyring returns 1 and keeps it" {
  _cloud_keyring_failure cloud.google.gpg packages.cloud.google.com gcloud
}

# ── azure-cli via linuxbrew ──────────────────────────────────────────────────

_az_cloud_env() {
  unset HAS_DEVTOOLS
}

@test "_install_ubuntu_brew_packages: installs azure-cli as a cask, not a formula" {
  # homebrew-core moved azure-cli to homebrew/cask on 2026-10-06; the formula
  # guard greps `brew list --formula` and never sees the cask.
  export MOCK_BREW_LIST_CASK=""
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "^brew install --cask azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "^brew install azure-cli" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: skips azure-cli when the cask is installed" {
  export MOCK_BREW_LIST_CASK="azure-cli"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  refute_grep "install --cask azure-cli" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: a failed azure-cli cask install is named and returns 2" {
  # Fail only this cask; every other call goes to the PATH mock. A shim on PATH,
  # not a brew() function: the function under test checks `[ -x "$(command -v
  # brew)" ]`, which a function name fails.
  local _shim="${BATS_TEST_TMPDIR}/brew-shim"
  mkdir -p "${_shim}"
  printf '#!/usr/bin/env bash\nif [[ "$*" == "install --cask azure-cli" ]]; then\n  printf "brew %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\n  exit 1\nfi\nexec "%s/tests/mocks/brew" "$@"\n' "${REPO_ROOT}" > "${_shim}/brew"
  chmod +x "${_shim}/brew"
  PATH="${_shim}:${PATH}"
  export MOCK_BREW_LIST_CASK=""
  run _install_ubuntu_brew_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"package(s) failed:"*" azure-cli"* ]]
  [[ "$output" != *"azure-cli-apt-remove"* ]]
}

@test "_install_ubuntu_brew_packages: removes the apt azure-cli once brew az runs" {
  export MOCK_DPKG_S_STATUS="install ok installed"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew-az version" "${MOCK_CALLS_FILE}"
  grep -q "apt-get remove -y azure-cli" "${MOCK_CALLS_FILE}"
  grep -q "sudo DEBIAN_FRONTEND=noninteractive apt-get remove -y azure-cli" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: keeps the apt azure-cli when brew az is broken" {
  export MOCK_DPKG_S_STATUS="install ok installed"
  export MOCK_BREW_AZ_EXIT=1
  run _install_ubuntu_brew_packages
  grep -q "brew-az version" "${MOCK_CALLS_FILE}"
  refute_grep "apt-get remove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: does not remove azure-cli when dpkg says config-files only" {
  export MOCK_DPKG_S_STATUS="deinstall ok config-files"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew-az version" "${MOCK_CALLS_FILE}"
  grep -q "dpkg -s azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "apt-get remove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: does not remove azure-cli when dpkg reports nothing" {
  unset MOCK_DPKG_S_STATUS
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew-az version" "${MOCK_CALLS_FILE}"
  grep -q "dpkg -s azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "apt-get remove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: does not remove azure-cli when dpkg status is deinstall ok installed" {
  export MOCK_DPKG_S_STATUS="deinstall ok installed"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew-az version" "${MOCK_CALLS_FILE}"
  grep -q "dpkg -s azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "apt-get remove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: probes <brew prefix>/bin/az when no override is set" {
  unset _BREW_AZ_BIN
  local _prefix="${BATS_TEST_TMPDIR}/brew-prefix"
  mkdir -p "${_prefix}/bin"
  printf '#!/usr/bin/env bash\nprintf "prefix-az %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\n' > "${_prefix}/bin/az"
  chmod +x "${_prefix}/bin/az"
  export MOCK_BREW_PREFIX="${_prefix}"
  export MOCK_DPKG_S_STATUS="install ok installed"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "prefix-az version" "${MOCK_CALLS_FILE}"
  grep -q "apt-get remove -y azure-cli" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: empty brew prefix skips the migration without probing any az" {
  unset _BREW_AZ_BIN
  unset MOCK_BREW_PREFIX
  export MOCK_DPKG_S_STATUS="install ok installed"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install --cask azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "az version" "${MOCK_CALLS_FILE}"
  refute_grep "dpkg -s azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "apt-get remove" "${MOCK_CALLS_FILE}"
}

@test "_is_system_az_path: true for exactly /bin/az and /usr/bin/az, false otherwise" {
  # Pure string predicate: no az is ever executed here.
  run _is_system_az_path /bin/az
  [ "$status" -eq 0 ]
  run _is_system_az_path /usr/bin/az
  [ "$status" -eq 0 ]
  run ! _is_system_az_path /home/linuxbrew/.linuxbrew/bin/az
  run ! _is_system_az_path ""
  run ! _is_system_az_path /usr/bin/az2
}

@test "_install_ubuntu_brew_packages: never probes a path _is_system_az_path flags" {
  # A stub stands in for the system az: a literal /usr/bin/az here would run the
  # operator's real az the day this guard regresses (tdd.md E2). The literal
  # paths are covered by the _is_system_az_path unit test, which runs nothing.
  local _sys="${BATS_TEST_TMPDIR}/system-az"
  printf '#!/usr/bin/env bash\nprintf "system-az %%s\\n" "$*" >> "%s"\n' "${MOCK_CALLS_FILE}" > "${_sys}"
  chmod +x "${_sys}"
  export _BREW_AZ_BIN="${_sys}"
  _is_system_az_path() { [[ $1 == "${_BREW_AZ_BIN}" ]]; }
  export MOCK_DPKG_S_STATUS="install ok installed"
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install --cask azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "^system-az " "${MOCK_CALLS_FILE}"
  refute_grep "dpkg -s azure-cli" "${MOCK_CALLS_FILE}"
  refute_grep "apt-get remove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: names azure-cli-apt-remove and returns 2 when removal fails" {
  export MOCK_DPKG_S_STATUS="install ok installed"
  export MOCK_APT_EXIT=1
  run _install_ubuntu_brew_packages
  [ "$status" -eq 2 ]
  [[ "$output" == *"azure-cli-apt-remove"* ]]
}

@test "_install_ubuntu_cloud_tools: has no azure apt path but still installs gcloud" {
  _az_cloud_env
  run _install_ubuntu_cloud_tools
  [ "$status" -eq 0 ]
  grep -q "apt install google-cloud-cli -y" "${MOCK_CALLS_FILE}"
  refute_grep "add-apt-repository" "${MOCK_CALLS_FILE}"
  refute_grep "apt install azure-cli" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_cloud_tools: removes every legacy azure-cli key and source" {
  _az_cloud_env
  local _files=(
    "${_APT_TRUSTED_DIR}/microsoft.asc.gpg"
    "${_APT_SOURCES_DIR}/archive_uri-http_packages_microsoft_com_repos_azure-cli_-resolute.list"
    "${_APT_SOURCES_DIR}/packages.microsoft.com_repos_azure-cli.list"
    "${_APT_SOURCES_DIR}/azure-cli.list"
  )
  local _f
  for _f in "${_files[@]}"; do
    printf 'x\n' > "${_f}"
    [ -e "${_f}" ]
  done
  run _install_ubuntu_cloud_tools
  [ "$status" -eq 0 ]
  for _f in "${_files[@]}"; do
    [ ! -e "${_f}" ]
  done
}

@test "_install_ubuntu_cloud_tools: warns when the legacy azure-cli cleanup cannot remove a file" {
  # tests/mocks/rm swallows a real EACCES (/bin/rm ... || true), so a 0555 directory
  # cannot fail the cleanup under the mock; MOCK_RM_EXIT is the mock's failure seam.
  _az_cloud_env
  printf 'x\n' > "${_APT_SOURCES_DIR}/azure-cli.list"
  MOCK_RM_EXIT=1 run --separate-stderr _install_ubuntu_cloud_tools
  [[ "$stderr" == *"could not remove legacy azure-cli apt key/sources"* ]]
}

@test "_install_ubuntu_cloud_tools: removes the retired teleport apt source and keyring, with or without HAS_DEVTOOLS" {
  local _dev _f
  for _dev in 1 ""; do
    export HAS_DEVTOOLS="${_dev}"
    local _files=(
      "${_APT_SOURCES_DIR}/teleport.list"
      "${_APT_SOURCES_DIR}/archive_uri-https_deb_releases_teleport_dev_-noble.list"
      "${_APT_KEYRINGS_DIR}/teleport-pubkey.gpg"
    )
    for _f in "${_files[@]}"; do
      printf 'x\n' > "${_f}"
    done
    # Positive control: an unrelated source in the same directory survives.
    printf 'x\n' > "${_APT_SOURCES_DIR}/unrelated.list"
    run _install_ubuntu_cloud_tools
    [ "$status" -eq 0 ]
    for _f in "${_files[@]}"; do
      [ ! -e "${_f}" ]
    done
    [ -e "${_APT_SOURCES_DIR}/unrelated.list" ]
  done
}

@test "_install_ubuntu_cloud_tools: warns when the retired teleport cleanup cannot remove a file" {
  unset HAS_DEVTOOLS
  printf 'x\n' > "${_APT_SOURCES_DIR}/teleport.list"
  MOCK_RM_EXIT=1 run --separate-stderr _install_ubuntu_cloud_tools
  [[ "$stderr" == *"could not remove retired teleport apt source/keyring"* ]]
}

# ── _install_ubuntu_brew_packages ────────────────────────────────────────────

@test "_install_ubuntu_brew_packages: calls brew_install_formula for core packages" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install bat" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: HAS_DEVTOOLS installs ggshield" {
  export HAS_DEVTOOLS=1
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew install ggshield" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: no HAS_DEVTOOLS skips ggshield" {
  unset HAS_DEVTOOLS
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  run ! grep -q "brew install ggshield" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: calls install_homebrew when brew is absent" {
  install_homebrew() { printf "install_homebrew_called\n"; }
  local _saved_path="${PATH}"
  PATH="$(refusing_sudo_path /usr/bin:/bin)"
  run _install_ubuntu_brew_packages
  export PATH="${_saved_path}"
  [[ "$output" == *"install_homebrew_called"* ]]
}

@test "_install_ubuntu_brew_packages: calls brew trust for third-party taps including getagentseal and bun" {
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  grep -q "brew trust.*getagentseal/codeburn" "${MOCK_CALLS_FILE}"
  grep -q "brew trust.*oven-sh/bun" "${MOCK_CALLS_FILE}"
  refute_grep "brew trust.* go-task/tap" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_brew_packages: warns when brew trust fails, without failing the install" {
  export MOCK_BREW_TRUST_EXIT=1
  run _install_ubuntu_brew_packages
  [ "$status" -eq 0 ]
  # brew_update runs first and warns for its own trust call; the function's
  # own trust call must add a second warning, not lean on that one.
  [ "$(printf '%s\n' "$output" | command grep -c 'brew trust failed')" -eq 2 ]
  [ "$(printf '%s\n' "$output" | command grep -c 'Error: mock brew trust failure')" -eq 2 ]
}

# ── _install_ubuntu_gui_tools ────────────────────────────────────────────────

@test "_install_ubuntu_gui_tools: HAS_DEVTOOLS installs virtualbox" {
  export HAS_DEVTOOLS=1
  export VIRTUALBOX_VER="virtualbox-7.0"
  unset HAS_SNAP
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  grep -q "apt install ${VIRTUALBOX_VER}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: no HAS_DEVTOOLS skips virtualbox" {
  unset HAS_DEVTOOLS HAS_SNAP
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  run ! grep -q "apt install virtualbox" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: HAS_SNAP installs albert" {
  export HAS_SNAP=1
  unset HAS_DEVTOOLS
  _albert_good_key
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  grep -q "apt install albert" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failing albert install is named and its rc propagates" {
  export HAS_SNAP=1
  unset HAS_DEVTOOLS
  _install_ubuntu_albert() { return 2; }
  run _install_ubuntu_gui_tools
  [ "$status" -eq 2 ]
  [[ "$output" == *"gui_tools: albert: install failed"* ]]
}

@test "_install_ubuntu_gui_tools: a clean albert install logs no albert failure" {
  export HAS_SNAP=1
  unset HAS_DEVTOOLS
  _install_ubuntu_albert() { return 0; }
  run _install_ubuntu_gui_tools
  [[ "$output" != *"gui_tools: albert: install failed"* ]]
}

# Fixture for a package-owned, enabled Edge source (deb822).
_edge_live_sources() {
  printf 'Types: deb\nURIs: https://packages.microsoft.com/repos/edge-stable\nSuites: stable\n' \
    > "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
}

@test "_install_ubuntu_edge_source: live .sources removes stale .list and bootstrap keyring" {
  _edge_live_sources
  local _before
  _before="$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  printf 'stale-key' > "${_EDGE_BOOTSTRAP_KEYRING}"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
  [ "$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")" = "${_before}" ]
}

@test "_install_ubuntu_edge_source: live .sources with Enabled: yes counts as live" {
  _edge_live_sources
  printf 'Enabled: yes\n' >> "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
}

@test "_install_ubuntu_edge_source: .sources with Enabled: no still bootstraps a .list" {
  _edge_live_sources
  printf 'Enabled: no\n' >> "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  local _before
  _before="$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "packages.microsoft.com/repos/edge stable main" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ "$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")" = "${_before}" ]
}

@test "_install_ubuntu_edge_source: zero-byte .sources still bootstraps a .list" {
  : > "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "packages.microsoft.com/repos/edge stable main" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
}

@test "_install_ubuntu_edge_source: bootstrap .list is key-scoped to a keyring equal to the vendored key" {
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_EDGE_BOOTSTRAP_KEYRING}" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ -s "${_EDGE_BOOTSTRAP_KEYRING}" ]
  "${_MS_GPG_BIN}" --dearmor < "${REPO_ROOT}/keys/microsoft.asc" > "${BATS_TEST_TMPDIR}/expected.gpg"
  cmp "${BATS_TEST_TMPDIR}/expected.gpg" "${_EDGE_BOOTSTRAP_KEYRING}"
}

@test "_install_ubuntu_edge_source: fails closed when the key cannot be read" {
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/no-such-key.asc" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"edge: could not build ${_EDGE_BOOTSTRAP_KEYRING} (gpg missing or failed, no usable key read from"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

# A working keyring + list from a real first run, so each failure below has
# verified state to keep or remove; the before-checksums make "kept" mean
# byte-identical, not merely present.
_edge_working_source() {
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  [ -s "${_EDGE_BOOTSTRAP_KEYRING}" ]
  _ring_sum="$(cksum < "${_EDGE_BOOTSTRAP_KEYRING}")"
  _list_sum="$(cksum < "${_EDGE_SOURCES_DIR}/microsoft-edge.list")"
}

@test "_install_ubuntu_edge_source: keeps a working keyring and list when the key cannot be read (rc 2)" {
  _edge_working_source
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/no-such-key.asc" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"keeping last verified source"* ]]
  [ "$(cksum < "${_EDGE_BOOTSTRAP_KEYRING}")" = "${_ring_sum}" ]
  [ "$(cksum < "${_EDGE_SOURCES_DIR}/microsoft-edge.list")" = "${_list_sum}" ]
}

@test "_install_ubuntu_edge_source: keeps a working keyring and list on a local build failure (rc 3)" {
  _edge_working_source
  _APT_KEY_TMP_ROOT="${BATS_TEST_TMPDIR}/no-such-tmp-root" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"keeping last verified source"* ]]
  [ "$(cksum < "${_EDGE_BOOTSTRAP_KEYRING}")" = "${_ring_sum}" ]
  [ "$(cksum < "${_EDGE_SOURCES_DIR}/microsoft-edge.list")" = "${_list_sum}" ]
}

@test "_install_ubuntu_edge_source: removes keyring and list when the key is not the pinned one (rc 1)" {
  _edge_working_source
  MS_GPG_FPR="0000000000000000000000000000000000000000" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not the pinned key"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

@test "_install_ubuntu_edge_source: does not keep a zero-byte keyring when the key cannot be read (rc 2)" {
  : > "${_EDGE_BOOTSTRAP_KEYRING}"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/no-such-key.asc" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"no verified keyring present"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

@test "_install_ubuntu_edge_source: keep note says no source is present when the keyring has no .list (rc 2)" {
  _edge_working_source
  rm -f "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/no-such-key.asc" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"no verified edge source is present"* ]]
  [[ "$output" != *"keeping last verified source"* ]]
  [ "$(cksum < "${_EDGE_BOOTSTRAP_KEYRING}")" = "${_ring_sum}" ]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
}

@test "_install_ubuntu_edge_source: .sources absent writes bootstrap .list and no .sources" {
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "packages.microsoft.com/repos/edge stable main" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.sources" ]
}

@test "_install_ubuntu_edge_source: bootstrap .list is idempotent across two runs" {
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  cp "${_EDGE_BOOTSTRAP_KEYRING}" "${BATS_TEST_TMPDIR}/keyring-after-first"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  [ "$(wc -l < "${_EDGE_SOURCES_DIR}/microsoft-edge.list")" -eq 1 ]
  cmp "${BATS_TEST_TMPDIR}/keyring-after-first" "${_EDGE_BOOTSTRAP_KEYRING}"
}

@test "_install_ubuntu_edge_source: .sources with Enabled: false is inert and bootstraps a .list" {
  _edge_live_sources
  printf 'Enabled: false\n' >> "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  local _before
  _before="$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_EDGE_BOOTSTRAP_KEYRING}" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ "$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")" = "${_before}" ]
}

@test "_install_ubuntu_edge_source: .sources with Enabled: 0 is inert and bootstraps a .list" {
  _edge_live_sources
  printf 'Enabled: 0\n' >> "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  local _before
  _before="$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_EDGE_BOOTSTRAP_KEYRING}" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ "$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")" = "${_before}" ]
}

@test "_install_ubuntu_edge_source: .sources with Enabled:no (no space) is inert and bootstraps a .list" {
  _edge_live_sources
  printf 'Enabled:no\n' >> "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  local _before
  _before="$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_EDGE_BOOTSTRAP_KEYRING}" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ "$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")" = "${_before}" ]
}

@test "_install_ubuntu_edge_source: .sources with URIs only in a comment is inert and bootstraps a .list" {
  printf '# URIs: https://packages.microsoft.com/repos/edge-stable\nTypes: deb\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  local _before
  _before="$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_EDGE_BOOTSTRAP_KEYRING}" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  [ "$(cat "${_EDGE_SOURCES_DIR}/microsoft-edge.sources")" = "${_before}" ]
}

@test "_install_ubuntu_edge_source: .sources with Enabled: true is live" {
  _edge_live_sources
  printf 'Enabled: true\n' >> "${_EDGE_SOURCES_DIR}/microsoft-edge.sources"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  printf 'stale-key' > "${_EDGE_BOOTSTRAP_KEYRING}"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

@test "_install_ubuntu_edge_source: .sources with no Enabled line is live" {
  _edge_live_sources
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  printf 'stale-key' > "${_EDGE_BOOTSTRAP_KEYRING}"
  run _install_ubuntu_edge_source
  [ "$status" -eq 0 ]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

@test "_install_ubuntu_edge_source: fails closed when gpg fails but still emits bytes (truncated key)" {
  head -c 400 "${REPO_ROOT}/keys/microsoft.asc" > "${BATS_TEST_TMPDIR}/trunc.asc"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/trunc.asc" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"edge: could not build ${_EDGE_BOOTSTRAP_KEYRING} (gpg missing or failed, no usable key read from"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

# gpg 2.5 exits 0 on a truncated key and still writes bytes (measured on
# GnuPG 2.5.24; 2.4.8 exits 2), so gpg's status alone cannot be the guard. This
# stub reproduces the 2.5 behaviour on any platform: --dearmor "succeeds", and
# the keyring then holds no key.
@test "_install_ubuntu_edge_source: fails closed when gpg exits 0 but the keyring lacks the pinned fingerprint" {
  local _stub="${BATS_TEST_TMPDIR}/gpg-lenient"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do [[ "$a" == --dearmor ]] && { cat; exit 0; }; done\nexit 0\n' > "${_stub}"
  chmod +x "${_stub}"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_GPG_BIN="${_stub}" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"edge: could not build ${_EDGE_BOOTSTRAP_KEYRING}"* ]]
  [[ "$output" == *"no usable key read from"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

# A well-formed key that is not Microsoft's: it dearmors and lists cleanly, so
# only the exact fingerprint comparison can refuse it.
@test "_install_ubuntu_edge_source: fails closed on a valid key with a different fingerprint" {
  local _gh="${BATS_TEST_TMPDIR}/gh-edge"
  mkdir -p "${_gh}" && chmod 700 "${_gh}"
  "${_MS_GPG_BIN}" --homedir "${_gh}" --batch --passphrase '' --quick-gen-key 'Not Microsoft <x@example.invalid>' ed25519 sign never 2> /dev/null
  "${_MS_GPG_BIN}" --homedir "${_gh}" --batch --armor --export > "${BATS_TEST_TMPDIR}/other-edge.asc"
  gpgconf --homedir "${_gh}" --kill all > /dev/null 2>&1
  [ -s "${BATS_TEST_TMPDIR}/other-edge.asc" ]
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_KEY_PATH="${BATS_TEST_TMPDIR}/other-edge.asc" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"edge: could not build ${_EDGE_BOOTSTRAP_KEYRING}"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

# A listing that prints the right fingerprint but exits non-zero is not a
# trustworthy listing; the status must be honoured, not only the text.
@test "_install_ubuntu_edge_source: fails closed when the listing prints the pinned fingerprint but exits non-zero" {
  local _stub="${BATS_TEST_TMPDIR}/gpg-listing-fails"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do\n  [[ "$a" == --dearmor ]] && { cat; exit 0; }\n  [[ "$a" == --show-keys ]] && { printf "fpr:::::::::%%s:\\n" "'"${MS_GPG_FPR}"'"; exit 2; }\ndone\nexit 0\n' > "${_stub}"
  chmod +x "${_stub}"
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_GPG_BIN="${_stub}" run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"edge: could not build ${_EDGE_BOOTSTRAP_KEYRING}"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

@test "_install_ubuntu_edge_source: fails closed when gpg is missing" {
  printf 'deb stale\n' > "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  _MS_GPG_BIN=/nonexistent/gpg run _install_ubuntu_edge_source
  [ "$status" -eq 1 ]
  [[ "$output" == *"edge: could not build ${_EDGE_BOOTSTRAP_KEYRING} (gpg missing or failed, no usable key read from"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  [ ! -e "${_EDGE_BOOTSTRAP_KEYRING}" ]
}

@test "_install_ubuntu_gui_tools: HAS_SNAP wires the edge source helper and installs edge" {
  export HAS_SNAP=1
  unset HAS_DEVTOOLS
  _albert_good_key
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  grep -q "packages.microsoft.com/repos/edge stable main" "${_EDGE_SOURCES_DIR}/microsoft-edge.list"
  grep -q "apt install microsoft-edge-stable" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: no HAS_SNAP skips albert and edge" {
  unset HAS_SNAP HAS_DEVTOOLS
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  refute_grep "apt install albert" "${MOCK_CALLS_FILE}"
  refute_grep "apt install microsoft-edge-stable" "${MOCK_CALLS_FILE}"
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
}

@test "_install_ubuntu_gui_tools: HAS_FLATPAK installs steam via flatpak" {
  export HAS_FLATPAK=1
  unset HAS_DEVTOOLS HAS_SNAP
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  grep -q "sudo flatpak install flathub" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: no HAS_FLATPAK skips steam" {
  unset HAS_FLATPAK HAS_DEVTOOLS HAS_SNAP
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  run grep "sudo flatpak install" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

# gui_tools with every sub-install enabled; the albert key is good so a failure
# in a test below is that test's own doing.
_gui_env() {
  export HAS_DEVTOOLS=1 HAS_SNAP=1 HAS_FLATPAK=1
  export VIRTUALBOX_VER="virtualbox-7.0"
  _albert_good_key
}

@test "_install_ubuntu_gui_tools: clean run with every capability returns 0" {
  _gui_env
  run _install_ubuntu_gui_tools
  [ "$status" -eq 0 ]
  grep -q "signed-by=${_APT_KEYRINGS_DIR}/oracle-virtualbox-2016.gpg" "${_APT_SOURCES_DIR}/virtualbox.list"
  grep -q "apt install ${VIRTUALBOX_VER}" "${MOCK_CALLS_FILE}"
  grep -q "snap install certbot-dns-route53" "${MOCK_CALLS_FILE}"
  grep -q "flatpak install flathub" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed virtualbox keyring fetch with no keyring returns 1, writes no list, and the snaps still install" {
  _gui_env
  export MOCK_CURL_FAIL_URL="virtualbox.org"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: virtualbox: keyring"* ]]
  [[ "$stderr" == *"gui_tools: virtualbox: source write skipped (no keyring)"* ]]
  [ ! -e "${_APT_SOURCES_DIR}/virtualbox.list" ]
  grep -q "curl .*virtualbox.org" "${MOCK_CALLS_FILE}"
  grep -q "snap install code --classic" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed snap install returns 1 and steam is still attempted" {
  _gui_env
  export MOCK_SNAP_EXIT=1
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: snap code: install failed"* ]]
  grep -q "snap install code --classic" "${MOCK_CALLS_FILE}"
  grep -q "flatpak install flathub" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed edge source setup returns 1 and the edge package install is still attempted" {
  _gui_env
  _install_ubuntu_edge_source() { return 1; }
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: edge: source setup failed"* ]]
  grep -q "apt install microsoft-edge-stable" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed edge package install returns 1" {
  _gui_env
  export SHIM_APT_FAIL_PKGS="microsoft-edge-stable"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: edge: install failed"* ]]
}

@test "_install_ubuntu_gui_tools: a failed steam flatpak install returns 1" {
  _gui_env
  export SHIM_FLATPAK_EXIT=1
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: steam: install failed"* ]]
  grep -q "flatpak install flathub" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed flathub remote-add returns 1" {
  _gui_env
  export SHIM_FLATPAK_REMOTE_EXIT=1
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: steam: flathub remote-add failed"* ]]
  grep -q "flatpak remote-add" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed virtualbox apt install returns 1" {
  _gui_env
  export SHIM_APT_FAIL_PKGS="${VIRTUALBOX_VER}"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: virtualbox: install failed"* ]]
  grep -q "apt install ${VIRTUALBOX_VER}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed virtualbox source list write returns 1" {
  _gui_env
  export SHIM_TEE_FAIL_ARGS="virtualbox.list"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: virtualbox: source list write failed"* ]]
  grep -q "tee .*virtualbox.list" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed 'snap set certbot' returns 1 and the route53 plugin is still installed" {
  _gui_env
  export SHIM_SNAP_FAIL_ARGS="set certbot"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: snap certbot: trust-plugin-with-root failed"* ]]
  [[ "$stderr" != *"certbot-dns-route53: install failed"* ]]
  grep -q "snap set certbot trust-plugin-with-root=ok" "${MOCK_CALLS_FILE}"
  grep -q "snap install certbot-dns-route53" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: a failed certbot-dns-route53 install returns 1" {
  _gui_env
  export SHIM_SNAP_FAIL_ARGS="certbot-dns-route53"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: snap certbot-dns-route53: install failed"* ]]
  [[ "$stderr" != *"trust-plugin-with-root failed"* ]]
  grep -q "snap install certbot-dns-route53" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_gui_tools: the real edge helper failing to build its keyring returns 1 and names the edge source" {
  _gui_env
  unset HAS_DEVTOOLS HAS_FLATPAK
  export _MS_KEY_PATH="${BATS_TEST_TMPDIR}/no-such-key.asc"
  run --separate-stderr _install_ubuntu_gui_tools
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gui_tools: edge: source setup failed"* ]]
  [[ "$stderr" == *"edge: could not build"* ]]
  [ ! -e "${_EDGE_SOURCES_DIR}/microsoft-edge.list" ]
  # Positive control: albert was fine, and the edge package install still ran.
  [ -s "${_APT_SOURCES_DIR}/albert.list" ]
  grep -q "apt install microsoft-edge-stable" "${MOCK_CALLS_FILE}"
}

# ── _install_ubuntu_misc ─────────────────────────────────────────────────────

@test "_install_ubuntu_misc: a yq fetch failure is named misc: yq and returns 1" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export MOCK_WGET_FAIL_URL="yq_linux_"
  export HAS_DEVTOOLS=1
  local _yq_url
  _yq_url="$(_release_asset_url yq "${_LINUX_ARCH}")"
  [ -n "${_yq_url}" ]
  run _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$output" == *"yq: download failed"* ]]
  [[ "$output" == *"misc: yq: install failed"* ]]
  grep -qF -- " ${_yq_url}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: a failing nala install is named, returns 1 and autoremove is still attempted" {
  unset HAS_DEVTOOLS
  check_and_install_nala() { return 1; }
  run _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$output" == *"misc: nala: install failed"* ]]
  grep -q "nala autoremove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: a successful nala install logs no nala failure" {
  unset HAS_DEVTOOLS
  check_and_install_nala() { return 0; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  [[ "$output" != *"misc: nala: install failed"* ]]
}

@test "_install_ubuntu_misc: nala autoremove does not inherit the caller's stdin" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  unset HAS_DEVTOOLS
  local _stub_dir _stdin="${BATS_TEST_TMPDIR}/caller_stdin"
  _stub_dir="$(stdin_probe_stub_path nala)"
  printf 'CALLER-STDIN\n%.0s' 1 2 3 > "${_stdin}"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_misc < "${_stdin}"
  [ "$status" -eq 0 ]
  grep -qF "nala autoremove -y stdin=[]" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: nala autoremove sees DEBIAN_FRONTEND=noninteractive" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  unset HAS_DEVTOOLS DEBIAN_FRONTEND
  local _stub_dir
  _stub_dir="$(frontend_probe_stub_path nala)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  grep -qE '^frontend: nala autoremove .* DEBIAN_FRONTEND=noninteractive$' "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: HAS_DEVTOOLS installs yq" {
  export HAS_DEVTOOLS=1
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  # Stubbed: _install_pinned_release_binary has its own coverage in
  # release_binary.bats; without this, HAS_DEVTOOLS=1 here would also reach
  # tflint/tfsec's real curl+sha256sum path.
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  local _yq_url
  _yq_url="$(_release_asset_url yq "${_LINUX_ARCH}")"
  [ -n "${_yq_url}" ]
  grep -qE "wget -O .* ${_yq_url}$" "${MOCK_CALLS_FILE}"
  [ -x "${_DL_BIN_DIR}/yq" ]
}

@test "_install_ubuntu_misc: no HAS_DEVTOOLS skips yq" {
  unset HAS_DEVTOOLS
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  local _yq_url
  _yq_url="$(_release_asset_url yq "${_LINUX_ARCH}")"
  [ -n "${_yq_url}" ]
  ! grep -qF "${_yq_url}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: calls nala autoremove" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  unset HAS_DEVTOOLS
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  grep -q "nala autoremove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: does not pip install glances" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  unset HAS_DEVTOOLS
  run _install_ubuntu_misc
  run grep "pip.*glances" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_misc: HAS_DEVTOOLS attempts dotnet-sdk-10.0 install" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  grep -q "apt install dotnet-sdk-10.0" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: dotnet install failure is non-fatal" {
  # 10.0 is stock on both live releases -- noble 10.0.112-0ubuntu1~24.04.1 and
  # resolute 10.0.112-0ubuntu1~26.04.1, measured 2026-09-13 -- so this guard is
  # no longer covering a known-missing package. It stays for the next release
  # that drops it, which is how 8.0 failed on resolute in the first place.
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  # Fail dotnet only. A blanket MOCK_APT_EXIT also failed the opentofu install,
  # which runs only on a host without tofu, so the test passed or failed by host.
  export SHIM_APT_FAIL_PKGS="dotnet-sdk-10.0"
  export _FORCE_OPENTOFU_INSTALL=1
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  # nala install failure is now fatal for misc; keep this test about dotnet only.
  check_and_install_nala() { return 0; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotnet-sdk-10.0 not available"* ]]
}

@test "_install_ubuntu_misc: opentofu absent installs via apt (not piped sh)" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  # tofu may already be installed on the host (/usr/bin/tofu on Linux, brew on
  # macOS); force the install branch so the test is independent of host state.
  export _FORCE_OPENTOFU_INSTALL=1
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  # The package is named `tofu`, not `opentofu`: that repo's amd64 index
  # carries exactly one package and this assertion previously pinned the
  # wrong name -- encoding the bug, which is why the install failed silently
  # on every Ubuntu release while this test stayed green. Measured on claude
  # 2026-09-12: keyring and sources.list present, apt-cache policy empty.
  grep -q "DEBIAN_FRONTEND=noninteractive.*apt-get install.* tofu" "${MOCK_CALLS_FILE}"
  run grep "install-opentofu.sh" "${MOCK_CALLS_FILE:-/dev/null}"
  [ "$status" -ne 0 ]
}

@test "_install_ubuntu_misc: opentofu apt setup adds GPG key" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  # tofu may already be installed on the host (/usr/bin/tofu on Linux, brew on
  # macOS); force the install branch so the test is independent of host state.
  export _FORCE_OPENTOFU_INSTALL=1
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  grep -q "opentofu-archive-keyring.gpg" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: opentofu creates /etc/apt/keyrings before GPG import" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  # tofu may already be installed on the host (/usr/bin/tofu on Linux, brew on
  # macOS); force the install branch so the test is independent of host state.
  export _FORCE_OPENTOFU_INSTALL=1
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  grep -qF "sudo mkdir -p ${_APT_KEYRINGS_DIR}" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: opentofu already present skips install" {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  # Mock tofu present on PATH and no force flag — install branch must be skipped
  # regardless of whether the host actually has tofu.
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  local _tofudir="${BATS_TEST_TMPDIR}/tofubin"
  mkdir -p "${_tofudir}"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_tofudir}/tofu"
  chmod +x "${_tofudir}/tofu"
  PATH="${_tofudir}:${PATH}" run _install_ubuntu_misc
  [ "$status" -eq 0 ]
  run grep "apt-get install -y tofu" "${MOCK_CALLS_FILE}"
  [ "$status" -ne 0 ]
}

# HAS_DEVTOOLS misc with seamed fetch targets. The dotnet/tflint/tfsec/tfenv
# members are stubbed: they are advisory and have their own coverage.
_misc_env() {
  export YQ_VER="4.40.5"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  export HAS_DEVTOOLS=1
  export _FORCE_OPENTOFU_INSTALL=1
  _install_ubuntu_shellcheck() { :; }
  _install_ubuntu_tflint() { :; }
  _install_ubuntu_tfsec() { :; }
  _install_ubuntu_session_manager_plugin() { :; }
  _install_ubuntu_tfenv() { :; }
  export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/fetched-body"
  printf 'body' > "${MOCK_WGET_FILE}"
  _pin_fetched YQ "${MOCK_WGET_FILE}"
  YQ_URL_EXPECTED="$(_release_asset_url yq "${_LINUX_ARCH}")"
  [ -n "${YQ_URL_EXPECTED}" ]
}

@test "_install_ubuntu_misc: a clean run installs yq and opentofu, stamps yq, and returns 0" {
  _misc_env
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 0 ]
  [ -x "${_DL_BIN_DIR}/yq" ]
  [ "$(cat "${_DL_STAMP_DIR}/yq")" = "${YQ_URL_EXPECTED} ${YQ_SHA256_AMD64}" ]
  [ -s "${_APT_SOURCES_DIR}/opentofu.list" ]
  grep -q "apt-get install.* tofu" "${MOCK_CALLS_FILE}"
  [[ "$stderr" != *"misc:"* ]]
}

@test "_install_ubuntu_misc: a failed yq download returns 1 and opentofu still installs" {
  _misc_env
  printf 'old' > "${_DL_BIN_DIR}/yq"
  chmod 0755 "${_DL_BIN_DIR}/yq"
  export MOCK_WGET_FAIL_URL="yq_linux_"
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"yq: download failed"* ]]
  grep -qF -- " ${YQ_URL_EXPECTED}" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_DL_BIN_DIR}/yq")" = "old" ]
  [ ! -e "${_DL_STAMP_DIR}/yq" ]
  # A yq failure must not stop the step: opentofu still installs.
  grep -q "apt-get install.* tofu" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: a failed opentofu keyring fetch with no keyring returns 1, writes no list, and skips with a warning" {
  _misc_env
  export MOCK_CURL_FAIL_URL="packages.opentofu.org"
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"misc: opentofu: keyring install failed"* ]]
  [[ "$stderr" == *"misc: opentofu: source write skipped (no keyring)"* ]]
  [ ! -e "${_APT_SOURCES_DIR}/opentofu.list" ]
  # Positive controls: the fetch was attempted; the earlier tools completed.
  grep -q "curl .*packages.opentofu.org" "${MOCK_CALLS_FILE}"
  [ -x "${_DL_BIN_DIR}/yq" ]
}

@test "_install_ubuntu_misc: a failed opentofu keyring fetch with a prior keyring returns 1 and keeps it" {
  _misc_env
  local _ring="${_APT_KEYRINGS_DIR}/opentofu-archive-keyring.gpg"
  printf 'old' > "${_ring}"
  export MOCK_CURL_FAIL_URL="packages.opentofu.org"
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"misc: opentofu: keyring install failed"* ]]
  grep -q "curl .*packages.opentofu.org" "${MOCK_CALLS_FILE}"
  [ "$(cat "${_ring}")" = "old" ]
  # The prior keyring still backs the source list, so only the keyring failed.
  [[ "$stderr" != *"source write skipped"* ]]
  [ -s "${_APT_SOURCES_DIR}/opentofu.list" ]
}

@test "_install_ubuntu_misc: a failed opentofu source list write returns 1" {
  _misc_env
  export SHIM_TEE_FAIL_ARGS="opentofu.list"
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"misc: opentofu: source list write failed"* ]]
  # Positive control: the write was attempted, and only that failed.
  grep -q "tee .*opentofu.list" "${MOCK_CALLS_FILE}"
  [[ "$stderr" != *"keyring install failed"* ]]
}

@test "_install_ubuntu_misc: a failed opentofu package install returns 1" {
  _misc_env
  export SHIM_APT_FAIL_PKGS="tofu"
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"misc: opentofu: install failed"* ]]
  grep -q "apt-get install.* tofu" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: a failed nala autoremove warns and still returns 0" {
  _misc_env
  export MOCK_NALA_EXIT=1
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"misc: nala autoremove failed"* ]]
  # Positive control: autoremove was attempted.
  grep -q "nala autoremove" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_misc: the opentofu source line is signed-by the seamed keyring" {
  _misc_env
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 0 ]
  [ "$(cat "${_APT_SOURCES_DIR}/opentofu.list")" = "deb [signed-by=${_APT_KEYRINGS_DIR}/opentofu-archive-keyring.gpg] https://packages.opentofu.org/opentofu/tofu/any/ any main" ]
}

@test "_install_ubuntu_misc: a failed apt-get update does not mask the install result" {
  _misc_env
  export MOCK_APT_FAIL_SUBCMD="update"
  run --separate-stderr _install_ubuntu_misc
  [ "$status" -eq 0 ]
  grep -q "apt-get update" "${MOCK_CALLS_FILE}"
  grep -q "apt-get install.* tofu" "${MOCK_CALLS_FILE}"
}

# ── Ubuntu 26.04 (resolute) provisioning gaps, both measured on `claude` ─────

@test "_install_ubuntu_powershell: RESOLUTE uses Microsoft's own 26.04 config" {
  export RESOLUTE=1
  # The harness default is 24.04: the mock has to report the release under test.
  export MOCK_LSB_RELEASE_RS="26.04"
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  # The 24.04 fallback ended when the resolute dist got powershell (7.7.1, 2026-12-27).
  grep -qE "wget.*config/ubuntu/26\.04/packages-microsoft-prod\.deb" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_powershell: non-RESOLUTE keeps the lsb_release version" {
  unset RESOLUTE
  export NOBLE=1
  # Positive control: assert the version the mock actually reports is the one
  # used, rather than asserting the absence of 26.04 -- an absence that is
  # trivially true whenever the mock does not emit 26.04 in the first place.
  export MOCK_LSB_RELEASE_RS="24.10"
  run _install_ubuntu_powershell
  [ "$status" -eq 1 ] # post-install probe fails: the stub pwsh never runs
  grep -qE "wget.*config/ubuntu/24\.10/packages-microsoft-prod\.deb" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_go: version probe does not depend on interactive PATH" {
  export GO_VER="1.26"
  export GO_DOWNLOAD_FILENAME="go1.26.linux-amd64.tar.gz"
  export GO_DOWNLOAD_URL="https://dl.google.com/go/go1.26.linux-amd64.tar.gz"
  touch "${HOME}/software_downloads/${GO_DOWNLOAD_FILENAME}"
  # /usr/local/go/bin reaches PATH only via 6_path.zsh, which interactive zsh
  # alone sources -- so a provision run resolves nothing and the check is dead.
  # Point the seam at a stand-in that reports the matching version.
  local _bin_dir="${BATS_TEST_TMPDIR}/goroot/bin"
  mkdir -p "${_bin_dir}"
  printf '#!/usr/bin/env bash\nprintf "go version go1.26 linux/amd64\\n"\n' > "${_bin_dir}/go"
  chmod +x "${_bin_dir}/go"
  export _GO_BIN="${_bin_dir}/go"
  local _sys
  _sys="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  run env PATH="${_sys}" bash -c "
    source '${REPO_ROOT}/lib/constants.sh' 2>/dev/null
    source '${REPO_ROOT}/lib/linux_ubuntu.sh'
    _install_go_from_tarball() { :; }
    GO_VER='1.26' _GO_BIN='${_bin_dir}/go' _install_ubuntu_go"
  [[ "$output" == *"Go 1.26 is installed"* ]]
}

# --- _build_pinned_keyring: build in temp, verify the pin, install only on success ---

_fpr_of_ring() {
  "${_MS_GPG_BIN}" --homedir "${BATS_TEST_TMPDIR}/fprhome" --batch --show-keys --with-colons "$1" 2> /dev/null \
    | grep '^fpr:' | cut -d: -f10
}

_seed_ring() {
  _ring="${BATS_TEST_TMPDIR}/final.gpg"
  printf 'old' > "${_ring}"
  [ -f "${_ring}" ]
}

@test "_build_pinned_keyring: pinned key installs a 0644 keyring listing exactly the pinned fingerprint" {
  mkdir -p "${BATS_TEST_TMPDIR}/fprhome"
  local _ring="${BATS_TEST_TMPDIR}/final.gpg"
  run _build_pinned_keyring "${REPO_ROOT}/keys/microsoft.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 0 ]
  [ "$(_fpr_of_ring "${_ring}")" = "${MS_GPG_FPR}" ]
  [ "$(stat -c %a "${_ring}" 2> /dev/null || stat -f %Lp "${_ring}")" = "644" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_build_pinned_keyring: a different single key returns 1 and leaves the existing keyring untouched" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  run _build_pinned_keyring "${REPO_ROOT}/tests/fixtures/albert-obs.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 1 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_build_pinned_keyring: two keys in one file returns 1 and leaves the existing keyring untouched" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  cat "${REPO_ROOT}/keys/microsoft.asc" "${REPO_ROOT}/tests/fixtures/albert-obs.asc" > "${BATS_TEST_TMPDIR}/two.asc"
  run _build_pinned_keyring "${BATS_TEST_TMPDIR}/two.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 1 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_build_pinned_keyring: a truncated key returns 2 and leaves the existing keyring untouched" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  head -c 200 "${REPO_ROOT}/keys/microsoft.asc" > "${BATS_TEST_TMPDIR}/trunc.asc"
  run _build_pinned_keyring "${BATS_TEST_TMPDIR}/trunc.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 2 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_build_pinned_keyring: a non-key body returns 2 and leaves the existing keyring untouched" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  printf '<html>x</html>' > "${BATS_TEST_TMPDIR}/html.asc"
  run _build_pinned_keyring "${BATS_TEST_TMPDIR}/html.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 2 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_build_pinned_keyring: gpg exiting non-zero returns 2 even when it still wrote a good key" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  # Fails ONLY the dearmor, after writing the correct bytes, so the fingerprint
  # check alone would pass: only the dearmor exit-status check can return 2 here.
  printf '#!/usr/bin/env bash\nif [[ $1 == --dearmor ]]; then "%s" --dearmor; exit 2; fi\nexec "%s" "$@"\n' "${_MS_GPG_BIN}" "${_MS_GPG_BIN}" > "${BATS_TEST_TMPDIR}/gpg-fail"
  chmod +x "${BATS_TEST_TMPDIR}/gpg-fail"
  _MS_GPG_BIN="${BATS_TEST_TMPDIR}/gpg-fail" run _build_pinned_keyring "${REPO_ROOT}/keys/microsoft.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 2 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

# tests/fixtures/subkey-pin.asc: an rsa2048 primary (0F686855...F39878D) carrying a
# cv25519 encryption subkey, generated once offline so no test needs a gpg-agent
# (a keygen under BATS_TEST_TMPDIR overflows macOS's unix-socket path limit).
@test "_build_pinned_keyring: a pin equal to a SUBKEY fingerprint returns 1 and leaves the existing keyring untouched" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  run _build_pinned_keyring "${REPO_ROOT}/tests/fixtures/subkey-pin.asc" "${_ring}" "05E7C322791E474134B4CC27A3B2ED738EF1BBCA"
  [ "$status" -eq 1 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_build_pinned_keyring: the fixture's primary fingerprint does install" {
  _seed_ring
  run _build_pinned_keyring "${REPO_ROOT}/tests/fixtures/subkey-pin.asc" "${_ring}" "0F6868553876AAD0A8C17C72591C21DEFD39878D"
  [ "$status" -eq 0 ]
  ! cmp -s <(printf 'old') "${_ring}"
}

@test "_build_pinned_keyring: install ok but mv failing returns 3, keeps the keyring and removes the staged file" {
  _seed_ring
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  mkdir "${BATS_TEST_TMPDIR}/mvstub"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${BATS_TEST_TMPDIR}/mvstub/mv"
  chmod +x "${BATS_TEST_TMPDIR}/mvstub/mv"
  PATH="${BATS_TEST_TMPDIR}/mvstub:${PATH}" run _build_pinned_keyring "${REPO_ROOT}/keys/microsoft.asc" "${_ring}" "${MS_GPG_FPR}"
  [ "$status" -eq 3 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ ! -e "${_ring}.new" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_keyring_has_pinned_fpr: an empty pin returns 1" {
  local _h
  _h="$(mktemp -d "${_APT_KEY_TMP_ROOT}/h.XXXXXXXX")"
  "${_MS_GPG_BIN}" --dearmor < "${REPO_ROOT}/keys/microsoft.asc" > "${BATS_TEST_TMPDIR}/ms.gpg"
  run _keyring_has_pinned_fpr "${BATS_TEST_TMPDIR}/ms.gpg" "" "${_h}"
  [ "$status" -eq 1 ]
}

@test "_build_pinned_keyring: an empty keyring path, key path or pin is refused before anything runs" {
  run _build_pinned_keyring "${REPO_ROOT}/keys/microsoft.asc" "" "${MS_GPG_FPR}"
  [ "$status" -eq 3 ]
  run _build_pinned_keyring "" "${BATS_TEST_TMPDIR}/final.gpg" "${MS_GPG_FPR}"
  [ "$status" -eq 3 ]
  [ ! -e "${BATS_TEST_TMPDIR}/final.gpg" ]
  run _build_pinned_keyring "${REPO_ROOT}/keys/microsoft.asc" "${BATS_TEST_TMPDIR}/final.gpg" ""
  [ "$status" -eq 3 ]
  [ ! -e "${BATS_TEST_TMPDIR}/final.gpg" ]
}

@test "_build_pinned_keyring: an unwritable keyring directory returns 3, keeps the keyring and leaves no staging file" {
  if [[ ${EUID} -eq 0 ]]; then
    skip "root can write into a 0555 directory, so the install cannot be made to fail"
  fi
  mkdir "${BATS_TEST_TMPDIR}/ro"
  local _ring="${BATS_TEST_TMPDIR}/ro/final.gpg"
  printf 'old' > "${_ring}"
  printf 'old' > "${BATS_TEST_TMPDIR}/expect"
  chmod 555 "${BATS_TEST_TMPDIR}/ro"
  [ -f "${_ring}" ]
  run _build_pinned_keyring "${REPO_ROOT}/keys/microsoft.asc" "${_ring}" "${MS_GPG_FPR}"
  chmod 755 "${BATS_TEST_TMPDIR}/ro"
  [ "$status" -eq 3 ]
  cmp "${BATS_TEST_TMPDIR}/expect" "${_ring}"
  [ ! -e "${_ring}.new" ]
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_keyring_has_pinned_fpr: a listing with no pub: record returns 2" {
  local _h
  _h="$(mktemp -d "${_APT_KEY_TMP_ROOT}/h.XXXXXXXX")"
  printf '#!/usr/bin/env bash\nprintf "tru::1:0:0:0:0:0\\n"\nexit 0\n' > "${BATS_TEST_TMPDIR}/gpg-nopub"
  chmod +x "${BATS_TEST_TMPDIR}/gpg-nopub"
  _MS_GPG_BIN="${BATS_TEST_TMPDIR}/gpg-nopub" run _keyring_has_pinned_fpr "${BATS_TEST_TMPDIR}/any.gpg" "${MS_GPG_FPR}" "${_h}"
  [ "$status" -eq 2 ]
}

@test "_keyring_has_pinned_fpr: a pub: record with no fpr: record returns 2" {
  local _h
  _h="$(mktemp -d "${_APT_KEY_TMP_ROOT}/h.XXXXXXXX")"
  printf '#!/usr/bin/env bash\nprintf "pub:-:2048:1:591C21DEFD39878D:1:::::scESC:\\n"\nexit 0\n' > "${BATS_TEST_TMPDIR}/gpg-nofpr"
  chmod +x "${BATS_TEST_TMPDIR}/gpg-nofpr"
  _MS_GPG_BIN="${BATS_TEST_TMPDIR}/gpg-nofpr" run _keyring_has_pinned_fpr "${BATS_TEST_TMPDIR}/any.gpg" "${MS_GPG_FPR}" "${_h}"
  [ "$status" -eq 2 ]
}

@test "_keyring_has_pinned_fpr: an empty homedir argument is refused with 2" {
  run _keyring_has_pinned_fpr "${REPO_ROOT}/keys/microsoft.asc" "${MS_GPG_FPR}" ""
  [ "$status" -eq 2 ]
}

# ── _install_ubuntu_albert ───────────────────────────────────────────────────

_ALBERT_FPR="A4B83CD05FDF5C5178482D4A1488EB46E192A257"
_MS_FPR="BC528686B50D79E339D3721CEB3E94ADBE1229CF"

_albert_good_key() {
  local _k
  _k="$(cat "${REPO_ROOT}/tests/fixtures/albert-obs.asc")"
  export MOCK_CURL_STDOUT="${_k}"
}

_albert_wrong_key() {
  local _k
  _k="$(cat "${REPO_ROOT}/keys/microsoft.asc")"
  export MOCK_CURL_STDOUT="${_k}"
}

# Pre-seed a last-known-good source and keyring, asserting they exist first.
_albert_seed_last_good() {
  printf 'deb [signed-by=x] https://old.example/ /\n' > "${_APT_SOURCES_DIR}/albert.list"
  printf 'OLDKEYRING' > "${_APT_KEYRINGS_DIR}/albert-obs.gpg"
  [ -f "${_APT_SOURCES_DIR}/albert.list" ]
  [ -f "${_APT_KEYRINGS_DIR}/albert-obs.gpg" ]
  cp "${_APT_SOURCES_DIR}/albert.list" "${BATS_TEST_TMPDIR}/list.orig"
  cp "${_APT_KEYRINGS_DIR}/albert-obs.gpg" "${BATS_TEST_TMPDIR}/ring.orig"
}

_albert_assert_last_good_untouched() {
  [ -f "${_APT_SOURCES_DIR}/albert.list" ]
  [ -f "${_APT_KEYRINGS_DIR}/albert-obs.gpg" ]
  cmp "${_APT_SOURCES_DIR}/albert.list" "${BATS_TEST_TMPDIR}/list.orig"
  cmp "${_APT_KEYRINGS_DIR}/albert-obs.gpg" "${BATS_TEST_TMPDIR}/ring.orig"
}

@test "_install_ubuntu_albert: good key writes an https signed-by source and installs albert" {
  _albert_good_key
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 0 ]
  [ -s "${_APT_KEYRINGS_DIR}/albert-obs.gpg" ]
  grep -q "https://download.opensuse.org/repositories/home:/manuelschneid3r/xUbuntu_" "${_APT_SOURCES_DIR}/albert.list"
  grep -q "signed-by=${_APT_KEYRINGS_DIR}/albert-obs.gpg" "${_APT_SOURCES_DIR}/albert.list"
  refute_grep "deb http://" "${_APT_SOURCES_DIR}/albert.list"
  grep -q "apt install albert" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_albert: curl failure keeps the last good source and returns 2" {
  _albert_seed_last_good
  export MOCK_CURL_EXIT=22
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  _albert_assert_last_good_untouched
  [[ "$stderr" == *"download.opensuse.org"* ]]
  [[ "$stderr" == *"fetch failed"* ]]
  [[ "$stderr" != *"no key could be read"* ]]
  [[ "$stderr" == *"keeping last verified source"* ]]
  grep -q "^curl " "${MOCK_CALLS_FILE}"
  refute_grep "apt install albert" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_albert: a non-key body keeps the last good source and returns 2" {
  _albert_seed_last_good
  export MOCK_CURL_STDOUT='<html>captive portal</html>'
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  _albert_assert_last_good_untouched
  [[ "$stderr" == *"download.opensuse.org"* ]]
  [[ "$stderr" == *"no key could be read"* ]]
  [[ "$stderr" != *"fetch failed"* ]]
  grep -q "^curl " "${MOCK_CALLS_FILE}"
  refute_grep "apt install albert" "${MOCK_CALLS_FILE}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_albert: wrong fingerprint removes the source and keyring, warns with both fingerprints" {
  _albert_seed_last_good
  _albert_wrong_key
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  [ ! -e "${_APT_SOURCES_DIR}/albert.list" ]
  [ ! -e "${_APT_KEYRINGS_DIR}/albert-obs.gpg" ]
  [[ "$stderr" == *"${_MS_FPR}"* ]]
  [[ "$stderr" == *"${_ALBERT_FPR}"* ]]
  grep -q "^curl " "${MOCK_CALLS_FILE}"
  refute_grep "apt install albert" "${MOCK_CALLS_FILE}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_albert: keyring install failure (builder 3) keeps the last good source and returns 2" {
  _albert_seed_last_good
  _albert_good_key
  _build_pinned_keyring() { return 3; }
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  _albert_assert_last_good_untouched
  [[ "$stderr" == *"${_APT_KEYRINGS_DIR}/albert-obs.gpg"* ]]
  grep -q "^curl " "${MOCK_CALLS_FILE}"
  refute_grep "apt install albert" "${MOCK_CALLS_FILE}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_albert: fetches into a temp dir under _APT_KEY_TMP_ROOT and leaves it empty (success)" {
  _albert_good_key
  run _install_ubuntu_albert
  [ "$status" -eq 0 ]
  grep -q "curl .*-o ${_APT_KEY_TMP_ROOT}/albert-key\." "${MOCK_CALLS_FILE}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_albert: leaves the temp root empty after a curl failure" {
  export MOCK_CURL_EXIT=22
  run _install_ubuntu_albert
  [ "$status" -eq 2 ]
  grep -q "curl .*-o ${_APT_KEY_TMP_ROOT}/albert-key\." "${MOCK_CALLS_FILE}"
  [ -z "$(ls -A "${_APT_KEY_TMP_ROOT}")" ]
}

@test "_install_ubuntu_albert: removes the legacy global key and http source on success" {
  _albert_good_key
  printf 'x' > "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg"
  printf 'x' > "${_APT_SOURCES_DIR}/home:manuelschneid3r.list"
  [ -f "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg" ]
  [ -f "${_APT_SOURCES_DIR}/home:manuelschneid3r.list" ]
  run _install_ubuntu_albert
  [ "$status" -eq 0 ]
  [ ! -e "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg" ]
  [ ! -e "${_APT_SOURCES_DIR}/home:manuelschneid3r.list" ]
}

@test "_install_ubuntu_albert: removes the legacy global key and http source on the wrong-fingerprint path" {
  _albert_wrong_key
  printf 'x' > "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg"
  printf 'x' > "${_APT_SOURCES_DIR}/home:manuelschneid3r.list"
  [ -f "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg" ]
  [ -f "${_APT_SOURCES_DIR}/home:manuelschneid3r.list" ]
  run _install_ubuntu_albert
  [ "$status" -eq 2 ]
  [ ! -e "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg" ]
  [ ! -e "${_APT_SOURCES_DIR}/home:manuelschneid3r.list" ]
}

@test "_install_ubuntu_albert: a second run leaves albert.list byte-identical" {
  _albert_good_key
  run _install_ubuntu_albert
  [ "$status" -eq 0 ]
  [ -s "${_APT_SOURCES_DIR}/albert.list" ]
  cp "${_APT_SOURCES_DIR}/albert.list" "${BATS_TEST_TMPDIR}/first.list"
  run _install_ubuntu_albert
  [ "$status" -eq 0 ]
  cmp "${_APT_SOURCES_DIR}/albert.list" "${BATS_TEST_TMPDIR}/first.list"
}

@test "_install_ubuntu_gui_tools: an albert failure makes the step return non-zero after the rest runs" {
  export HAS_SNAP=1
  unset HAS_DEVTOOLS HAS_FLATPAK
  export MOCK_CURL_EXIT=22
  run _install_ubuntu_gui_tools
  [ "$status" -eq 2 ]
  grep -q "apt install microsoft-edge-stable" "${MOCK_CALLS_FILE}"
}

@test "install_ubuntu_packages: names gui_tools when albert fails" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_SNAP=1
  unset HAS_DEVTOOLS HAS_FLATPAK
  export MOCK_CURL_EXIT=22
  _install_ubuntu_base_packages() { :; }
  local _s
  for _s in inotify kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust misc; do
    eval "_install_ubuntu_${_s}() { :; }"
  done
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"failed: gui_tools"* ]]
  [[ "$stderr" == *"albert key fetch failed"* ]]
}

@test "_install_ubuntu_gui_tools: albert succeeding returns 0 (the step's own tail status)" {
  export HAS_SNAP=1
  unset HAS_DEVTOOLS HAS_FLATPAK
  _albert_good_key
  run _install_ubuntu_gui_tools
  # The step ends in `if [[ -n ${HAS_FLATPAK} ]]` with no else, so its tail status
  # is 0 by construction today; this pins that albert's success does not alter it.
  [ "$status" -eq 0 ]
  grep -q "apt install albert" "${MOCK_CALLS_FILE}"
}

@test "_install_ubuntu_albert: no existing source says no verified source is present" {
  [ ! -e "${_APT_SOURCES_DIR}/albert.list" ]
  export MOCK_CURL_EXIT=22
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"no verified albert source is present"* ]]
  [[ "$stderr" != *"keeping last verified source"* ]]
}

@test "_install_ubuntu_albert: removes legacy files even when the fetch fails" {
  export MOCK_CURL_EXIT=22
  printf 'x' > "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg"
  printf 'x' > "${_APT_SOURCES_DIR}/home:manuelschneid3r.list"
  [ -f "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg" ]
  [ -f "${_APT_SOURCES_DIR}/home:manuelschneid3r.list" ]
  run _install_ubuntu_albert
  [ "$status" -eq 2 ]
  [ ! -e "${_APT_TRUSTED_DIR}/home_manuelschneid3r.gpg" ]
  [ ! -e "${_APT_SOURCES_DIR}/home:manuelschneid3r.list" ]
}

@test "_install_ubuntu_albert: a failed apt install albert warns and returns 2" {
  _albert_good_key
  export MOCK_APT_EXIT=1
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  grep -q "apt install albert" "${MOCK_CALLS_FILE}"
  [[ "$stderr" == *"apt install albert failed"* ]]
}

@test "_install_ubuntu_albert: a failed source write warns and returns 2" {
  _albert_good_key
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  grep -q "^tee " "${MOCK_CALLS_FILE}"
  refute_grep "apt install albert" "${MOCK_CALLS_FILE}"
  [[ "$stderr" == *"could not write ${_APT_SOURCES_DIR}/albert.list"* ]]
}

@test "_install_ubuntu_albert: mismatch WARN lists only the primary fingerprint, never a subkey" {
  export MOCK_CURL_STDOUT
  MOCK_CURL_STDOUT="$(cat "${REPO_ROOT}/tests/fixtures/subkey-pin.asc")"
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"0F6868553876AAD0A8C17C72591C21DEFD39878D"* ]]
  [[ "$stderr" == *"not the pinned key"* ]]
  [[ "$stderr" != *"05E7C322791E474134B4CC27A3B2ED738EF1BBCA"* ]]
}

@test "_install_ubuntu_albert: mismatch WARN uses multi-key wording when several primary keys arrive" {
  export MOCK_CURL_STDOUT
  MOCK_CURL_STDOUT="$(cat "${REPO_ROOT}/keys/microsoft.asc" "${REPO_ROOT}/tests/fixtures/albert-obs.asc")"
  run --separate-stderr _install_ubuntu_albert
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"2 primary keys"* ]]
  [[ "$stderr" == *"${_MS_FPR}"* ]]
  [[ "$stderr" != *"not the pinned key"* ]]
}

# ── install_ubuntu_packages: clean run, every step real ──────────────────────

# wget shim that hands back the right fixture per URL: the Go tarball or a plain
# body. tests/mocks/wget
# serves one MOCK_WGET_FILE for every call, which cannot satisfy a dispatcher run.
_dispatch_wget_shim() {
  cat > "${SHIM_DIR}/wget" << SHIM
#!/usr/bin/env bash
case "\$*" in
  *"${GO_DOWNLOAD_URL}"*) export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/go.tgz" ;;
  *) export MOCK_WGET_FILE="${BATS_TEST_TMPDIR}/blob" ;;
esac
exec "${REPO_ROOT}/tests/mocks/wget" "\$@"
SHIM
  /bin/chmod +x "${SHIM_DIR}/wget"
}

@test "install_ubuntu_packages: a clean run reaches every step, and a second run re-fetches nothing" {
  unset MACOS RESOLUTE
  export LINUX=1 UBUNTU=1 NOBLE=1
  export HAS_DOCKER=1 HAS_K8S=1 HAS_DEVTOOLS=1 HAS_SNAP=1 HAS_FLATPAK=1
  export _OVERRIDE_NVIDIA_GPU_PRESENT=1
  # Stubbed: brew_packages and rust (linuxbrew and rustup have their own tests and
  # would reach the network); everything else runs for real.
  _install_ubuntu_brew_packages() { :; }
  _install_ubuntu_rust() { :; }
  _ws_dir
  cd "${REPO_ROOT}"
  # amd64 before any env helper: _k8s_env derives KIND_URL_EXPECTED from
  # _LINUX_ARCH, and this file also runs on the arm64 test-macos runner.
  _hc_env
  _cloud_env
  _misc_env
  _k8s_env
  # The dispatcher serves blob for kind and yq alike.
  _pin_fetched YQ "${BATS_TEST_TMPDIR}/blob"
  _gui_env
  _docker_fetch_ok
  _go_stub 1.27.1
  _PWSH_BIN="$(_pwsh_stub_bin 0)"
  export _PWSH_BIN
  # The albert key is the one fixture with a pinned fingerprint, so it is the curl
  # body for every fetch.
  _albert_good_key
  # The rex step runs for real (HAS_DEVTOOLS); _rex_env keeps the albert fixture as
  # its pinned key and points its seams at fixtures.
  _rex_env
  # _make_go_tarball writes go.tgz where the shim reads it; _k8s_env wrote blob.
  _make_go_tarball
  [ -s "${BATS_TEST_TMPDIR}/blob" ]
  _dispatch_wget_shim

  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"ubuntu packages: failed"* ]]
  [[ "$output" == *"inotify: conf written"* ]]
  grep -q "nala install" "${MOCK_CALLS_FILE}"
  grep -q "snap install" "${MOCK_CALLS_FILE}"
  grep -q "^wget .*${GO_DOWNLOAD_URL}" "${MOCK_CALLS_FILE}"
  grep -q "apt install docker-ce" "${MOCK_CALLS_FILE}"
  grep -q "apt install kubectl" "${MOCK_CALLS_FILE}"
  grep -qF "packer=${PACKER_VER}-*" "${MOCK_CALLS_FILE}"
  grep -qF "vagrant=${VAGRANT_VER}-*" "${MOCK_CALLS_FILE}"
  grep -qF -- " ${KIND_URL_EXPECTED}" "${MOCK_CALLS_FILE}"
  grep -qF -- " ${YQ_URL_EXPECTED}" "${MOCK_CALLS_FILE}"
  grep -q "apt-get install.* cloudflare-warp" "${MOCK_CALLS_FILE}"
  grep -q "apt install google-cloud-cli" "${MOCK_CALLS_FILE}"
  grep -q "apt install ${VIRTUALBOX_VER}" "${MOCK_CALLS_FILE}"
  grep -q "apt install .*microsoft-edge" "${MOCK_CALLS_FILE}"
  grep -q "snap install certbot-dns-route53" "${MOCK_CALLS_FILE}"
  grep -q "flatpak install flathub" "${MOCK_CALLS_FILE}"
  grep -q "apt-get install.* tofu" "${MOCK_CALLS_FILE}"
  grep -qxF 'sudo -H DEBIAN_FRONTEND=noninteractive apt install rex -y' "${MOCK_CALLS_FILE}"

  local _before _after _hc_before _hc_after _hc_pat
  _hc_pat="apt-get update.*Dir::Etc::sourcelist=${_HASHICORP_SOURCE_DIR}/hashicorp.list"
  _before="$(grep -c '^wget ' "${MOCK_CALLS_FILE}")"
  _hc_before="$(grep -c -- "${_hc_pat}" "${MOCK_CALLS_FILE}")"
  # The first run installed both tools: dpkg-query now reports them installed.
  unset MOCK_DPKG_QUERY_EXIT
  export MOCK_DPKG_STATUS_packer="ii  ${PACKER_VER}-1" MOCK_DPKG_STATUS_vagrant="ii  ${VAGRANT_VER}-1"
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"ubuntu packages: failed"* ]]
  _after="$(grep -c '^wget ' "${MOCK_CALLS_FILE}")"
  # Go is stamped too, so the only wget the second run may add is none.
  [ "${_after}" -eq "${_before}" ]
  # Other steps issue their own apt-get update every run; only this source's is counted.
  _hc_after="$(grep -c -- "${_hc_pat}" "${MOCK_CALLS_FILE}")"
  [ "${_hc_after}" -eq "${_hc_before}" ]
  local _t
  for _t in go kind yq; do
    [[ "$output$stderr" == *"${_t}: up to date (stamp"* ]]
  done
  [[ "$output" == *"packer: up to date (${PACKER_VER}-1)"* ]]
  [[ "$output" == *"vagrant: up to date (${VAGRANT_VER}-1)"* ]]
}

# ── _install_ubuntu_inotify ──────────────────────────────────────────────────
# load_mocks points _SYSCTL_CONF, _INOTIFY_PROC, _SYSTEMD_RUN_DIR and
# _SYSCTL_BIN at BATS_TEST_TMPDIR; the live value starts at 1024.

_inotify_live() { printf '%s\n' "$1" > "${_INOTIFY_PROC}"; }
_inotify_sysctl_calls() { grep -c '^sysctl ' "${MOCK_CALLS_FILE}" || true; }

@test "inotify: absent conf and live 128 writes the conf and applies 1024" {
  export HAS_DOCKER=1
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
  grep -q '^sysctl -w fs.inotify.max_user_instances=1024$' "${MOCK_CALLS_FILE}"
  [[ "$output" == *"inotify: conf written (1024)"* ]]
  [[ "$output" == *"inotify: applied"* ]]
}

@test "inotify: absent conf and live 4096 writes 4096 and never applies" {
  export HAS_DOCKER=1
  _inotify_live 4096
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 4096" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
  [[ "$output" == *"inotify: conf written (4096)"* ]]
  [[ "$output" != *"already"* ]]
}

@test "inotify: conf key=1024 with live 1024 is left alone and says already" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances=1024\n' > "${_SYSCTL_CONF}"
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances=1024" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
}

@test "inotify: a conf raised to 4096 is not lowered" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 4096\n' > "${_SYSCTL_CONF}"
  _inotify_live 4096
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 4096" ]
  [[ "$output" == *"inotify: already"* ]]
}

@test "inotify: slash spelling and leading dash count as the value" {
  export HAS_DOCKER=1
  printf 'fs/inotify/max_user_instances = 4096\n' > "${_SYSCTL_CONF}"
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs/inotify/max_user_instances = 4096" ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
  printf -- '-fs.inotify.max_user_instances = 2048\n' > "${_SYSCTL_CONF}"
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "-fs.inotify.max_user_instances = 2048" ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: the last assignment wins, in both directions" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 512\nfs.inotify.max_user_instances = 4096\n' > "${_SYSCTL_CONF}"
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "$(printf 'fs.inotify.max_user_instances = 512\nfs.inotify.max_user_instances = 4096')" ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
  printf 'fs.inotify.max_user_instances = 4096\nfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
  [[ "$output" == *"inotify: persisted 1024 to ${_SYSCTL_CONF} (was 512)"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 1 ]
  grep -q '^sysctl -w fs.inotify.max_user_instances=1024$' "${MOCK_CALLS_FILE}"
}

@test "inotify: a conf below 1024 is rewritten to 1024" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
  [[ "$output" == *"inotify: persisted 1024 to ${_SYSCTL_CONF} (was 512)"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 1 ]
  grep -q '^sysctl -w fs.inotify.max_user_instances=1024$' "${MOCK_CALLS_FILE}"
}

@test "inotify: a correct conf with live 128 is not rewritten but is applied" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  # -nt against a marker made after the conf proves no write: BSD stat lacks -c.
  touch -r "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/marker"
  sleep 1
  touch "${BATS_TEST_TMPDIR}/marker"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ ! "${_SYSCTL_CONF}" -nt "${BATS_TEST_TMPDIR}/marker" ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
  grep -q '^sysctl -w fs.inotify.max_user_instances=1024$' "${MOCK_CALLS_FILE}"
  [[ "$output" != *"conf written"* ]]
}

@test "inotify: conf 4096 with live 128 applies the conf value" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 4096\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 4096" ]
  [ "$(_inotify_sysctl_calls)" -eq 1 ]
  grep -q '^sysctl -w fs.inotify.max_user_instances=4096$' "${MOCK_CALLS_FILE}"
  [[ "$output" == *"inotify: applied"* ]]
}

@test "inotify: a non-numeric live value returns 1 and applies nothing" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  _inotify_live abc
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read live value"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a missing live file returns 1 and applies nothing" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  rm -f "${_INOTIFY_PROC}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read live value"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a valid assignment followed by an invalid one is unparseable and untouched" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 4096\nfs.inotify.max_user_instances = 08\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "$(printf 'fs.inotify.max_user_instances = 4096\nfs.inotify.max_user_instances = 08')" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a leading-zero live value returns 1 and applies nothing" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  _inotify_live 08
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read live value"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: only the instances key is applied, never sysctl -p" {
  export HAS_DOCKER=1
  printf '# tuned\n\n; old\n# fs.inotify.max_user_watches = 1\nfs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(_inotify_sysctl_calls)" -eq 1 ]
  grep -q '^sysctl -w fs.inotify.max_user_instances=1024$' "${MOCK_CALLS_FILE}"
  ! grep -q 'sysctl -p' "${MOCK_CALLS_FILE}"
}

@test "inotify: an unreadable conf returns 1 and is left untouched" {
  # root reads mode-000 files, so the premise cannot be built there.
  [ "$(id -u)" -ne 0 ] || skip "root can read a mode-000 file"
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 4096\n' > "${_SYSCTL_CONF}"
  chmod 000 "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  chmod 600 "${_SYSCTL_CONF}"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unreadable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 4096" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: an unparseable conf returns 1 and is left untouched" {
  export HAS_DOCKER=1
  printf '# nothing\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "# nothing" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify_conf_write: seam set writes via tee and never calls sudo" {
  : > "${MOCK_CALLS_FILE}"
  run _sysctl_conf_write inotify fs.inotify.max_user_instances 4096 "${_SYSCTL_CONF}" _SYSCTL_CONF
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 4096" ]
  grep -q '^tee ' "${MOCK_CALLS_FILE}"
  ! grep -q '^sudo ' "${MOCK_CALLS_FILE}"
}

@test "inotify_conf_write: seam unset pipes to sudo tee on the constant path" {
  # A recording shim that drains stdin and runs nothing: the real path is /etc.
  # It records into its own ledger, not MOCK_CALLS_FILE: the line names the real
  # /etc on purpose, so assert_no_real_root_paths must not scan it.
  local _ledger="${BATS_TEST_TMPDIR}/inotify-const-ledger"
  export INOTIFY_CONST_LEDGER="${_ledger}"
  printf '#!/usr/bin/env bash\nprintf "sudo %%s\\n" "$*" >> "${INOTIFY_CONST_LEDGER}"\ncat > /dev/null\nexit 0\n' > "${SHIM_DIR}/sudo"
  /bin/chmod +x "${SHIM_DIR}/sudo"
  [ "$(command -v sudo)" = "${SHIM_DIR}/sudo" ]
  # If the else branch ever lost sudo, plain tee would write the real /etc as
  # root in a root container (tdd.md E2); a failing tee keeps that path inert.
  export MOCK_TEE_EXIT=1
  unset _SYSCTL_CONF
  : > "${MOCK_CALLS_FILE}" "${_ledger}"
  run _sysctl_conf_write inotify fs.inotify.max_user_instances 4096 "${INOTIFY_SYSCTL_CONF}" ""
  [ "$status" -eq 0 ]
  [ "$(cat "${_ledger}")" = "sudo tee /etc/sysctl.d/90-dotfiles-inotify.conf" ]
  # Nothing reached the shared ledger the guard scans.
  [ ! -s "${MOCK_CALLS_FILE}" ]
}

@test "inotify_conf_write: seam set and tee failing returns 1 naming _SYSCTL_CONF" {
  export MOCK_TEE_EXIT=1
  run --separate-stderr _sysctl_conf_write inotify fs.inotify.max_user_instances 4096 "${_SYSCTL_CONF}" _SYSCTL_CONF
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"_SYSCTL_CONF"* ]]
}

@test "inotify: a failing tee returns 1 and applies nothing" {
  export HAS_DOCKER=1
  _inotify_live 128
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"write failed"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a tee that exits 0 but writes nothing is caught by the read-back" {
  export HAS_DOCKER=1
  _inotify_live 128
  # An existing stale conf keeps the file readable, so the failure is the value check.
  printf 'fs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  printf '#!/usr/bin/env bash\ncat > /dev/null\nexit 0\n' > "${SHIM_DIR}/tee"
  /bin/chmod +x "${SHIM_DIR}/tee"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"read-back mismatch (${_SYSCTL_CONF})"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a tee that writes then locks the conf reports cannot read back" {
  # root reads mode-000 files, so the read-back never fails there.
  [ "$(id -u)" -ne 0 ] || skip "root can read a mode-000 file"
  export HAS_DOCKER=1
  _inotify_live 128
  printf '#!/usr/bin/env bash\nfor _a in "$@"; do _f="${_a}"; done\ncat > "${_f}"\nchmod 000 "${_f}"\nexit 0\n' > "${SHIM_DIR}/tee"
  /bin/chmod +x "${SHIM_DIR}/tee"
  run --separate-stderr _install_ubuntu_inotify
  chmod 600 "${_SYSCTL_CONF}" 2> /dev/null || true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read back"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a failing sysctl returns 1 and says apply failed" {
  export HAS_DOCKER=1
  _inotify_live 128
  export MOCK_SYSCTL_STUB_EXIT=1
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"apply failed (_SYSCTL_BIN set, ran without sudo)"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
}

@test "inotify: conf 1024 with live 4096 is raised to 4096 and never applies" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  _inotify_live 4096
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 4096" ]
  [[ "$output" == *"inotify: persisted 4096 to ${_SYSCTL_CONF} (was 1024)"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: conf 8192 with live 4096 stays byte-identical and says already" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 8192\n' > "${_SYSCTL_CONF}"
  _inotify_live 4096
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 8192" ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
  [[ "$output" != *"persisted"* ]]
}

@test "inotify: conf 512 with live 2048 is raised to 2048" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  _inotify_live 2048
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 2048" ]
  [[ "$output" == *"inotify: persisted 2048 to ${_SYSCTL_CONF} (was 512)"* ]]
}

@test "inotify: an unreadable live value with no conf returns 1 and writes nothing" {
  export HAS_DOCKER=1
  rm -f "${_INOTIFY_PROC}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"inotify: cannot read live value ${_INOTIFY_PROC}"* ]]
  [ ! -e "${_SYSCTL_CONF}" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: live 2147483648 returns 1 and writes no conf" {
  export HAS_DOCKER=1
  _inotify_live 2147483648
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read live value"* ]]
  [ ! -e "${_SYSCTL_CONF}" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a 20-digit live value that wraps to 0 returns 1 and writes no conf" {
  export HAS_DOCKER=1
  _inotify_live 18446744073709551616
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot read live value"* ]]
  [ ! -e "${_SYSCTL_CONF}" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: live 2147483647 with no conf is accepted and persisted" {
  export HAS_DOCKER=1
  _inotify_live 2147483647
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 2147483647" ]
  [[ "$output" == *"inotify: conf written (2147483647)"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a conf above INT_MAX is unparseable and untouched" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 3000000000\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 3000000000" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a conf at INT_MAX is parsed" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 2147483647\n' > "${_SYSCTL_CONF}"
  _inotify_live 4096
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
}

@test "inotify: 2048 then a non-numeric last line is unparseable" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 2048\nfs.inotify.max_user_instances = abc\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "$(printf 'fs.inotify.max_user_instances = 2048\nfs.inotify.max_user_instances = abc')" ]
}

@test "inotify: a valid line then an empty right-hand side is unparseable" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 2048\nfs.inotify.max_user_instances =\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
}

@test "inotify: a non-numeric line then 2048 reads 2048" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = abc\nfs.inotify.max_user_instances = 2048\n' > "${_SYSCTL_CONF}"
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
}

@test "inotify: with _SYSCTL_BIN set apply runs the seam without sudo" {
  export HAS_DOCKER=1
  _inotify_live 128
  local seam="${BATS_TEST_TMPDIR}/seam-stub" stub="${BATS_TEST_TMPDIR}/pathstub-real"
  mkdir -p "${stub}"
  printf '#!/usr/bin/env bash\nprintf "SEAM-STUB-b41e2d %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${seam}"
  printf '#!/usr/bin/env bash\nprintf "PATH-STUB-95c0aa %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${stub}/sysctl"
  chmod +x "${seam}" "${stub}/sysctl"
  export _SYSCTL_BIN="${seam}"
  PATH="${stub}:${PATH}"
  [ "$(command -v sysctl)" = "${stub}/sysctl" ]
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  grep -q '^SEAM-STUB-b41e2d -w fs.inotify.max_user_instances=1024$' "${MOCK_CALLS_FILE}"
  [ "$(grep -c '^PATH-STUB-95c0aa' "${MOCK_CALLS_FILE}" || true)" -eq 0 ]
  [ "$(grep -cE '^sudo( [^ ]+)*( |/)(sysctl|[^ ]*seam-stub)( |$)' "${MOCK_CALLS_FILE}" || true)" -eq 0 ]
  [[ "$output" == *"inotify: applied"* ]]
}

@test "inotify: a conf below target with an out-of-range live value returns 1 and leaves the conf untouched" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  cp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/conf.before"
  _inotify_live 2147483648
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"inotify: cannot read live value ${_INOTIFY_PROC}"* ]]
  cmp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/conf.before"
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: with _SYSCTL_BIN unset apply goes through sudo sysctl -w" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 4096\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  unset _SYSCTL_BIN
  local stub="${BATS_TEST_TMPDIR}/pathstub"
  mkdir -p "${stub}"
  printf '#!/usr/bin/env bash\nprintf "STUB-MARKER-7f3a9c %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${stub}/sysctl"
  chmod +x "${stub}/sysctl"
  PATH="${stub}:${PATH}"
  [ "$(command -v sysctl)" = "${stub}/sysctl" ]
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  grep -q '^STUB-MARKER-7f3a9c -w fs.inotify.max_user_instances=4096$' "${MOCK_CALLS_FILE}"
  grep -q '^sudo sysctl -w fs.inotify.max_user_instances=4096$' "${MOCK_CALLS_FILE}"
  [[ "$output" == *"inotify: applied"* ]]
}

@test "inotify: a failing sudo sysctl with the seam unset says plain apply failed" {
  export HAS_DOCKER=1
  _inotify_live 128
  unset _SYSCTL_BIN
  local stub="${BATS_TEST_TMPDIR}/pathstub"
  mkdir -p "${stub}"
  printf '#!/usr/bin/env bash\nprintf "STUB-MARKER-7f3a9c %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 1\n' > "${stub}/sysctl"
  chmod +x "${stub}/sysctl"
  PATH="${stub}:${PATH}"
  [ "$(command -v sysctl)" = "${stub}/sysctl" ]
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  grep -q '^STUB-MARKER-7f3a9c ' "${MOCK_CALLS_FILE}"
  [[ "$stderr" == *"inotify: apply failed"* ]]
  [[ "$stderr" != *"_SYSCTL_BIN"* ]]
}

@test "inotify: a tee that writes 1024 when the target is 4096 reports a read-back mismatch" {
  export HAS_DOCKER=1
  _inotify_live 4096
  printf '#!/usr/bin/env bash\nfor _a in "$@"; do _f="${_a}"; done\nprintf "fs.inotify.max_user_instances = 1024\\n" > "${_f}"\nexit 0\n' > "${SHIM_DIR}/tee"
  /bin/chmod +x "${SHIM_DIR}/tee"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"read-back mismatch (${_SYSCTL_CONF})"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
}

@test "inotify: HAS_DOCKER unset skips with a reason and touches nothing" {
  unset HAS_DOCKER
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [[ "$output" == *"inotify: skipped"* ]]
  [ ! -e "${_SYSCTL_CONF}" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a missing systemd run dir skips with a reason and touches nothing" {
  export HAS_DOCKER=1
  rmdir "${_SYSTEMD_RUN_DIR}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [[ "$output" == *"inotify: skipped"* ]]
  [ ! -e "${_SYSCTL_CONF}" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "install_ubuntu_packages: a failing inotify step is named, rc 2, and later steps still run" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  _install_ubuntu_base_packages() { :; }
  _install_ubuntu_inotify() { printf 'ran inotify\n' >> "${MOCK_CALLS_FILE}"; return 1; }
  local _s
  for _s in kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools misc; do
    eval "_install_ubuntu_${_s}() { printf 'ran ${_s}\\n' >> \"\${MOCK_CALLS_FILE}\"; }"
  done
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"failed: inotify"* ]]
  [ "$(grep -c '^ran ' "${MOCK_CALLS_FILE}")" -eq 17 ]
  [ "$(grep '^ran ' "${MOCK_CALLS_FILE}" | head -1)" = "ran inotify" ]
}

@test "inotify: a leading-zero conf value is unparseable and untouched" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 08\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 08" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a 20-digit conf value is unparseable and untouched" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 99999999999999999999\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 99999999999999999999" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a longer key name is not the instances key" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances_extra = 5\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"holds other keys"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances_extra = 5" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: tabs around the equals sign and trailing are accepted" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances\t=\t2048\t\n' > "${_SYSCTL_CONF}"
  _inotify_live 2048
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "$(printf 'fs.inotify.max_user_instances\t=\t2048\t')" ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a conf with another key is refused, byte-identical, nothing applied" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_watches = 524288\nfs.inotify.max_user_instances = 2048\n' > "${_SYSCTL_CONF}"
  cp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  _inotify_live 8192
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"${_SYSCTL_CONF} holds other keys; fix by hand"* ]]
  cmp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: the slash spelling of another key counts as another key" {
  export HAS_DOCKER=1
  printf 'fs/inotify/max_user_watches = 1\nfs.inotify.max_user_instances = 2048\n' > "${_SYSCTL_CONF}"
  _inotify_live 8192
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"other keys; fix by hand"* ]]
}

@test "inotify: a commented-out other key is ignored and the conf is still persisted" {
  export HAS_DOCKER=1
  printf '# fs.inotify.max_user_watches = 1\n; net.core.somaxconn = 1\n\nfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
  [[ "$output" == *"inotify: persisted 1024 to ${_SYSCTL_CONF} (was 512)"* ]]
}

@test "inotify: a sysctl.d exclusion line is another key and the conf is refused untouched" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 512\n-net.ipv4.conf.all.rp_filter\n' > "${_SYSCTL_CONF}"
  cp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  _inotify_live 2048
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"${_SYSCTL_CONF} holds other keys; fix by hand"* ]]
  cmp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a bare garbage line is another key and the conf is refused untouched" {
  export HAS_DOCKER=1
  printf 'foo\nfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  cp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  _inotify_live 2048
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"holds other keys; fix by hand"* ]]
  cmp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: a conf holding only another key reports other keys, not unparseable" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_watches = 1\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"holds other keys; fix by hand"* ]]
  [[ "$stderr" != *"unparseable"* ]]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_watches = 1" ]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

@test "inotify: an indented comment and blanks around our key still persist" {
  export HAS_DOCKER=1
  printf '   # indented comment\n\n\tfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  _inotify_live 128
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
}

@test "inotify: a live value with surrounding whitespace is accepted" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  printf ' 1024\n' > "${_INOTIFY_PROC}"
  run _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [[ "$output" == *"inotify: already 1024 or higher"* ]]
}

@test "inotify: a live value of 08 is rejected as unreadable" {
  export HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 1024\n' > "${_SYSCTL_CONF}"
  printf '08\n' > "${_INOTIFY_PROC}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"inotify: cannot read live value ${_INOTIFY_PROC}"* ]]
  [ "$(_inotify_sysctl_calls)" -eq 0 ]
}

# systemd-sysctl ends a line at CR and NUL where awk does not, so a conf with
# such a byte can hide a key the whole-file rewrite would delete.
_inotify_nontext_fixture() {
  case "$1" in
    crlf) printf 'fs.inotify.max_user_instances = 1024\r\n' ;;
    barecr) printf 'fs.inotify.max_user_instances = 1024\r' ;;
    nul) printf '# c\0other.key = 5\nfs.inotify.max_user_instances = 512\n' ;;
    nonascii) printf '# caf\303\251\nfs.inotify.max_user_instances = 512\n' ;;
  esac
}

@test "inotify: a conf with CR, NUL or non-ASCII bytes is refused, byte-identical, nothing written" {
  export HAS_DOCKER=1
  _inotify_live 128
  local _f
  for _f in crlf barecr nul nonascii; do
    _inotify_nontext_fixture "${_f}" > "${_SYSCTL_CONF}"
    cp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
    : > "${MOCK_CALLS_FILE}"
    run --separate-stderr _install_ubuntu_inotify
    [ "$status" -eq 1 ] || { printf 'fixture %s: status %s\n' "${_f}" "$status" >&2; return 1; }
    [[ "$stderr" == *"non-text bytes"* && "$stderr" == *"fix by hand"* ]] || { printf 'fixture %s: stderr %s\n' "${_f}" "$stderr" >&2; return 1; }
    cmp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before" || { printf 'fixture %s: conf changed\n' "${_f}" >&2; return 1; }
    ! grep -q 'tee ' "${MOCK_CALLS_FILE}" || { printf 'fixture %s: tee called\n' "${_f}" >&2; return 1; }
  done
}

@test "inotify: plain and tab-spaced confs are not non-text and are rewritten" {
  export HAS_DOCKER=1
  _inotify_live 1024
  printf 'fs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
  printf 'fs.inotify.max_user_instances\t=\t512\n' > "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 0 ]
  [ "$(cat "${_SYSCTL_CONF}")" = "fs.inotify.max_user_instances = 1024" ]
}

@test "inotify: non-text is reported ahead of other keys" {
  export HAS_DOCKER=1
  _inotify_live 1024
  printf 'other.key = 5\nfs.inotify.max_user_instances = 1024\r\n' > "${_SYSCTL_CONF}"
  cp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"non-text bytes"* ]]
  [[ "$stderr" != *"other keys"* ]]
  cmp "${_SYSCTL_CONF}" "${BATS_TEST_TMPDIR}/before"
}

@test "inotify: a failed conf write returns 1 at the write, not at the read-back" {
  export HAS_DOCKER=1 MOCK_TEE_EXIT=1
  _inotify_live 1024
  rm -f "${_SYSCTL_CONF}"
  run --separate-stderr _install_ubuntu_inotify
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"write failed"* ]]
  [[ "$stderr" != *"cannot read back"* ]]
}

# ── _install_ubuntu_tmp_inodes ───────────────────────────────────────────────
# load_mocks points _TMP_DROPIN, _SYSTEMCTL_BIN, _FINDMNT_BIN and _TMP_STOCK_UNIT
# at BATS_TEST_TMPDIR. The stock unit carries nr_inodes=1m, the findmnt stub
# reports a live 16777216 unless MOCK_TMP_LIVE_INODES says otherwise, and the mount stub
# logs MOUNT CALLED. Spec: ai-config docs/superpowers/specs/2026-10-20-tmp-inode-reaper-design.md

_tmp_inodes_calls() { grep -c "^$1" "${MOCK_CALLS_FILE}" || true; }

@test "tmp_inodes: first run writes the exact drop-in and reloads systemd once" {
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [ "$(cat "${_TMP_DROPIN}")" = "$(printf '[Mount]\nOptions=mode=1777,strictatime,nosuid,nodev,size=50%%%%,nr_inodes=16m,x-systemd.graceful-option=usrquota')" ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 1 ]
}

@test "tmp_inodes: a second run leaves the drop-in alone and does not reload again" {
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 1 ]
  local _before
  _before="$(cat "${_TMP_DROPIN}")"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [ "$(cat "${_TMP_DROPIN}")" = "${_before}" ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 1 ]
}

@test "tmp_inodes: a lower drop-in value is raised and reloaded" {
  printf '[Mount]\nOptions=mode=1777,nr_inodes=2m\n' > "${_TMP_DROPIN}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  grep -q 'nr_inodes=16m' "${_TMP_DROPIN}"
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 1 ]
}

@test "tmp_inodes: a higher drop-in value is kept, while a lower one in the same fixture is raised" {
  printf '[Mount]\nOptions=mode=1777,nr_inodes=64m\n' > "${_TMP_DROPIN}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [ "$(cat "${_TMP_DROPIN}")" = "$(printf '[Mount]\nOptions=mode=1777,nr_inodes=64m')" ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
  printf '[Mount]\nOptions=mode=1777,nr_inodes=1m\n' > "${_TMP_DROPIN}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  grep -q 'nr_inodes=16m' "${_TMP_DROPIN}"
}

@test "tmp_inodes: a drop-in with no readable nr_inodes is refused and untouched" {
  printf '[Mount]\nOptions=mode=1777\n' > "${_TMP_DROPIN}"
  run --separate-stderr _install_ubuntu_tmp_inodes
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"fix by hand"* ]]
  [ "$(cat "${_TMP_DROPIN}")" = "$(printf '[Mount]\nOptions=mode=1777')" ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
}

@test "tmp_inodes: a host with no tmp.mount unit skips without writing, while the same fixture with the unit writes" {
  MOCK_TMP_FRAGMENT="" run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"tmp-inodes: skipped (no tmp.mount)"* ]]
  [ ! -e "${_TMP_DROPIN}" ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [ -e "${_TMP_DROPIN}" ]
}

@test "tmp_inodes: a failed write returns 1 and does not reload" {
  export _TMP_DROPIN="${BATS_TEST_TMPDIR}/no-such-dir/deeper/override.conf"
  mkdir -p "${BATS_TEST_TMPDIR}/no-such-dir"
  chmod 500 "${BATS_TEST_TMPDIR}/no-such-dir"
  run --separate-stderr _install_ubuntu_tmp_inodes
  chmod 700 "${BATS_TEST_TMPDIR}/no-such-dir"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tmp-inodes: cannot write"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
}

@test "tmp_inodes: live 1048576 prints the notice with the remount command, live 16777216 does not" {
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"tmp-inodes: live nr_inodes=1048576, configured 16777216; takes effect at next boot or run: sudo mount -o remount,nr_inodes=16m /tmp"* ]]
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" != *"live nr_inodes="* ]]
}

@test "tmp_inodes: the notice names a hand-raised drop-in's value, never 16m" {
  printf '[Mount]\nOptions=mode=1777,nr_inodes=2g\n' > "${_TMP_DROPIN}"
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"remount,nr_inodes=2g /tmp"* ]]
  [[ "$output" != *"16m"* ]]
}

@test "tmp_inodes: a read-back that differs from what was written returns 1 and does not reload" {
  # Shadow cat inside the step: the read-back then differs from the written content.
  cat() { printf 'tampered\n'; }
  run --separate-stderr _install_ubuntu_tmp_inodes
  unset -f cat
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"read-back mismatch"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
}

@test "tmp_inodes: an unreadable drop-in returns 1 naming unreadable and does not reload" {
  printf '[Mount]\nOptions=nr_inodes=1k\n' > "${_TMP_DROPIN}"
  chmod 000 "${_TMP_DROPIN}"
  run --separate-stderr _install_ubuntu_tmp_inodes
  chmod 600 "${_TMP_DROPIN}"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"exists but is unreadable"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
}

@test "tmp_inodes: a failing daemon-reload returns 1 with its message, while a passing one returns 0" {
  MOCK_SYSTEMCTL_RELOAD_EXIT=1 run --separate-stderr _install_ubuntu_tmp_inodes
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tmp-inodes: daemon-reload failed"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 1 ]
  rm -f "${_TMP_DROPIN}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
}

@test "tmp_inodes: a reload that failed is run again on the next run, although the drop-in is already right" {
  MOCK_SYSTEMCTL_RELOAD_EXIT=1 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 1 ]
  [ -e "${_TMP_DROPIN}" ]
  MOCK_TMP_NEED_RELOAD=yes MOCK_SYSTEMCTL_RELOAD_EXIT=1 run --separate-stderr _install_ubuntu_tmp_inodes
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tmp-inodes: daemon-reload failed"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 2 ]
  MOCK_TMP_NEED_RELOAD=yes run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"tmp-inodes: reloaded systemd for ${_TMP_DROPIN}"* ]]
  [[ "$output" != *"drop-in written"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 3 ]
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" != *"reloaded systemd"* ]]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 3 ]
}

@test "tmp_inodes: a drop-in at nr_inodes=0 (unlimited) is kept, while a 1k drop-in in the same fixture is raised" {
  printf '[Mount]\nOptions=mode=1777,nr_inodes=0\n' > "${_TMP_DROPIN}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [ "$(cat "${_TMP_DROPIN}")" = "$(printf '[Mount]\nOptions=mode=1777,nr_inodes=0')" ]
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 0 ]
  printf '[Mount]\nOptions=mode=1777,nr_inodes=1k\n' > "${_TMP_DROPIN}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  grep -q 'nr_inodes=16m' "${_TMP_DROPIN}"
  [ "$(_tmp_inodes_calls 'systemctl daemon-reload')" -eq 1 ]
}

@test "tmp_inodes: live nr_inodes=0 (unlimited) prints no notice, while live 1048576 does" {
  MOCK_TMP_LIVE_INODES=0 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" != *"live nr_inodes="* ]]
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"live nr_inodes=1048576"* ]]
}

@test "tmp_inodes: live 1048576 against a drop-in at 0 says configured unlimited" {
  printf '[Mount]\nOptions=mode=1777,nr_inodes=0\n' > "${_TMP_DROPIN}"
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"configured unlimited;"* ]]
  [[ "$output" == *"remount,nr_inodes=0 /tmp"* ]]
}

@test "tmp_inodes: the notice repeats on a second run while the live value lags" {
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [[ "$output" == *"live nr_inodes=1048576"* ]]
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"live nr_inodes=1048576"* ]]
}

@test "tmp_inodes: drift warns when the stock line changes an option other than nr_inodes, and is silent when only nr_inodes differs" {
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" != *"stock tmp.mount options changed"* ]]
  printf '[Mount]\nOptions=mode=1777,strictatime,nosuid,nodev,noexec,size=50%%%%,nr_inodes=1m,x-systemd.graceful-option=usrquota\n' > "${_TMP_STOCK_UNIT}"
  run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"tmp-inodes: stock tmp.mount options changed; review ${_TMP_DROPIN}"* ]]
}

@test "tmp_inodes: the step never runs mount, including when the notice fires" {
  MOCK_TMP_LIVE_INODES=1048576 run _install_ubuntu_tmp_inodes
  [ "$status" -eq 0 ]
  [[ "$output" == *"live nr_inodes=1048576"* ]]
  [ "$(_tmp_inodes_calls 'MOUNT CALLED')" -eq 0 ]
  [ "$(_tmp_inodes_calls 'findmnt -no OPTIONS /tmp')" -ge 1 ]
}

# ── _install_ubuntu_kernel_keys ──────────────────────────────────────────────
# load_mocks points _KEYS_MAXKEYS_CONF / _KEYS_MAXBYTES_CONF (absent) and
# _KEYS_MAXKEYS_PROC / _KEYS_MAXBYTES_PROC (seeded at the floors 2000 / 500000)
# at BATS_TEST_TMPDIR, beside the inotify seams. Every test sets HAS_DOCKER and
# the systemd run dir itself rather than inheriting the parent shell's exports.

_kk_env() {
  export HAS_DOCKER=1
  export _SYSTEMD_RUN_DIR="${BATS_TEST_TMPDIR}/run-systemd"
  mkdir -p "${_SYSTEMD_RUN_DIR}"
}
_kk_sysctl_calls() { grep -c '^sysctl ' "${MOCK_CALLS_FILE}" || true; }

@test "kernel-keys: absent confs at the floors write both confs and apply nothing" {
  _kk_env
  [ -x "${_SYSCTL_BIN}" ]
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxkeys = 2000" ]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxbytes = 500000" ]
  [ "$(_kk_sysctl_calls)" -eq 0 ]
  [[ "$output" == *"kernel-keys maxkeys: conf written (2000)"* ]]
  [[ "$output" == *"kernel-keys maxbytes: conf written (500000)"* ]]
}

@test "kernel-keys: maxkeys live 200 writes 2000 and applies only that key" {
  _kk_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxkeys = 2000" ]
  grep -q '^sysctl -w kernel.keys.maxkeys=2000$' "${MOCK_CALLS_FILE}"
  [ "$(_kk_sysctl_calls)" -eq 1 ]
  [[ "$output" == *"kernel-keys maxkeys: applied"* ]]
}

@test "kernel-keys: maxbytes live 20000 writes 500000 and applies only that key" {
  _kk_env
  printf '20000\n' > "${_KEYS_MAXBYTES_PROC}"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxbytes = 500000" ]
  grep -q '^sysctl -w kernel.keys.maxbytes=500000$' "${MOCK_CALLS_FILE}"
  [ "$(_kk_sysctl_calls)" -eq 1 ]
  [[ "$output" == *"kernel-keys maxbytes: applied"* ]]
}

@test "kernel-keys: confs below their floors are each rewritten to their own floor and key" {
  _kk_env
  printf 'kernel.keys.maxkeys = 500\n' > "${_KEYS_MAXKEYS_CONF}"
  printf 'kernel.keys.maxbytes = 9000\n' > "${_KEYS_MAXBYTES_CONF}"
  [ -x "${_SYSCTL_BIN}" ]
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxkeys = 2000" ]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxbytes = 500000" ]
  [[ "$output" == *"kernel-keys maxkeys: persisted 2000 to ${_KEYS_MAXKEYS_CONF} (was 500)"* ]]
  [[ "$output" == *"kernel-keys maxbytes: persisted 500000 to ${_KEYS_MAXBYTES_CONF} (was 9000)"* ]]
  [ "$(_kk_sysctl_calls)" -eq 0 ]
}

@test "kernel-keys: live above the floors writes the live values and applies nothing" {
  _kk_env
  printf '9000\n' > "${_KEYS_MAXKEYS_PROC}"
  printf '900000\n' > "${_KEYS_MAXBYTES_PROC}"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxkeys = 9000" ]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxbytes = 900000" ]
  [ -x "${_SYSCTL_BIN}" ]
  [ "$(_kk_sysctl_calls)" -eq 0 ]
}

@test "kernel-keys: higher existing confs are kept byte for byte and say already" {
  _kk_env
  printf 'kernel.keys.maxkeys = 5000\n' > "${_KEYS_MAXKEYS_CONF}"
  printf 'kernel.keys.maxbytes = 700000\n' > "${_KEYS_MAXBYTES_CONF}"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxkeys = 5000" ]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxbytes = 700000" ]
  [ -x "${_SYSCTL_BIN}" ]
  [ "$(_kk_sysctl_calls)" -eq 0 ]
  [[ "$output" == *"kernel-keys maxkeys: already 2000 or higher"* ]]
  [[ "$output" == *"kernel-keys maxbytes: already 500000 or higher"* ]]
}

@test "kernel-keys: a maxkeys conf holding maxbytes is refused while maxbytes is still written" {
  _kk_env
  printf 'kernel.keys.maxbytes = 700000\n' > "${_KEYS_MAXKEYS_CONF}"
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kernel-keys maxkeys: ${_KEYS_MAXKEYS_CONF} holds other keys; fix by hand"* ]]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxbytes = 700000" ]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxbytes = 500000" ]
}

@test "kernel-keys: a maxbytes conf holding maxkeys is refused while maxkeys is still written" {
  _kk_env
  printf 'kernel.keys.maxkeys = 5000\n' > "${_KEYS_MAXBYTES_CONF}"
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kernel-keys maxbytes: ${_KEYS_MAXBYTES_CONF} holds other keys; fix by hand"* ]]
  [ "$(cat "${_KEYS_MAXBYTES_CONF}")" = "kernel.keys.maxkeys = 5000" ]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keys.maxkeys = 2000" ]
}

@test "kernel-keys: a failing conf write names the seam variable of the key that failed" {
  _kk_env
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kernel-keys maxkeys: write failed (${_KEYS_MAXKEYS_CONF}; _KEYS_MAXKEYS_CONF set, ran without sudo)"* ]]
  [[ "$stderr" == *"kernel-keys maxbytes: write failed (${_KEYS_MAXBYTES_CONF}; _KEYS_MAXBYTES_CONF set, ran without sudo)"* ]]
}

@test "kernel-keys: a near-miss key in a conf is not the key and is refused as another key" {
  _kk_env
  printf 'kernel.keysXmaxkeys = 5000\n' > "${_KEYS_MAXKEYS_CONF}"
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"holds other keys"* ]]
  [ "$(cat "${_KEYS_MAXKEYS_CONF}")" = "kernel.keysXmaxkeys = 5000" ]
}

@test "kernel-keys: HAS_DOCKER unset skips once and writes nothing" {
  _kk_env
  unset HAS_DOCKER
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$output" = "kernel-keys: skipped (HAS_DOCKER unset)" ]
  [ ! -e "${_KEYS_MAXKEYS_CONF}" ]
  [ ! -e "${_KEYS_MAXBYTES_CONF}" ]
  [ -x "${_SYSCTL_BIN}" ]
  [ "$(_kk_sysctl_calls)" -eq 0 ]
}

@test "kernel-keys: no systemd run dir skips once and writes nothing" {
  _kk_env
  export _SYSTEMD_RUN_DIR="${BATS_TEST_TMPDIR}/no-such-systemd"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$output" = "kernel-keys: skipped (no systemd at ${BATS_TEST_TMPDIR}/no-such-systemd)" ]
  [ ! -e "${_KEYS_MAXKEYS_CONF}" ]
  [ ! -e "${_KEYS_MAXBYTES_CONF}" ]
}

@test "kernel-keys: no sysctl call ever uses -p or --system" {
  _kk_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  printf '20000\n' > "${_KEYS_MAXBYTES_PROC}"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [ "$(_kk_sysctl_calls)" -eq 2 ]
  ! grep '^sysctl ' "${MOCK_CALLS_FILE}" | grep -qE -- ' (-p|--system)( |$)'
}

@test "kernel-keys: operator messages never say keyring" {
  _kk_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  run _install_ubuntu_kernel_keys
  [ "$status" -eq 0 ]
  [[ "$output" == *"kernel-keys"* ]]
  [[ "$output" != *[Kk]eyring* ]]
}

@test "install_ubuntu_packages: a failing kernel_keys step is named, rc 2, and runs right after inotify" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  _install_ubuntu_base_packages() { :; }
  _install_ubuntu_kernel_keys() { printf 'ran kernel_keys\n' >> "${MOCK_CALLS_FILE}"; return 1; }
  local _s
  for _s in inotify perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex cloud_tools brew_packages rust gui_tools misc; do
    eval "_install_ubuntu_${_s}() { printf 'ran ${_s}\\n' >> \"\${MOCK_CALLS_FILE}\"; }"
  done
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"failed: kernel_keys"* ]]
  [ "$(grep -c '^ran ' "${MOCK_CALLS_FILE}")" -eq 17 ]
  [ "$(grep '^ran ' "${MOCK_CALLS_FILE}" | sed -n 2p)" = "ran kernel_keys" ]
  [ "$(grep '^ran ' "${MOCK_CALLS_FILE}" | sed -n 3p)" = "ran perf" ]
}

# ── _install_ubuntu_perf ─────────────────────────────────────────────────────
# load_mocks points _PERF_CONF (absent) and _PERF_PROC (seeded at 2) at
# BATS_TEST_TMPDIR. A test never unsets _PERF_CONF: the step would then read
# the real /etc/sysctl.d path.

_perf_env() {
  export HAS_DEVTOOLS=1
  export _SYSTEMD_RUN_DIR="${BATS_TEST_TMPDIR}/run-systemd"
  mkdir -p "${_SYSTEMD_RUN_DIR}"
  printf '%s\n' "${1:-4}" > "${_PERF_PROC}"
}
_perf_apply_calls() { grep -c '^sysctl -w kernel.perf_event_paranoid=2$' "${MOCK_CALLS_FILE}" || true; }
_perf_any_sysctl() { grep -c '^sysctl ' "${MOCK_CALLS_FILE}" || true; }

@test "perf: absent conf at live 4 writes 2 and applies 2" {
  _perf_env 4
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [ "$(cat "${_PERF_CONF}")" = "kernel.perf_event_paranoid = 2" ]
  [[ "$output" == *"perf: conf written (2)"* ]]
  [[ "$output" == *"perf: applied"* ]]
  [ "$(_perf_apply_calls)" -eq 1 ]
}

@test "perf: absent conf at live 2 writes 2 and applies nothing" {
  _perf_env 2
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [ "$(cat "${_PERF_CONF}")" = "kernel.perf_event_paranoid = 2" ]
  [[ "$output" == *"perf: conf written (2)"* ]]
  [[ "$output" != *"already"* ]]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: absent conf at live 1 writes 2 and applies nothing" {
  _perf_env 1
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf: conf written (2)"* ]]
  [[ "$output" != *"already"* ]]
  [ "$(cat "${_PERF_CONF}")" = "kernel.perf_event_paranoid = 2" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: absent conf at live 0 writes 2 and applies nothing" {
  _perf_env 0
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf: conf written (2)"* ]]
  [[ "$output" != *"already"* ]]
  [ "$(cat "${_PERF_CONF}")" = "kernel.perf_event_paranoid = 2" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: conf 2 at live 4 stays untouched and applies 2" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 2\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [[ "$output" == *"perf: applied"* ]]
  [ "$(_perf_apply_calls)" -eq 1 ]
}

@test "perf: hand-set conf 1 at live 4 stays untouched and applies 2" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 1\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [[ "$output" == *"perf: applied"* ]]
  [ "$(_perf_apply_calls)" -eq 1 ]
}

@test "perf: conf 3 at live 4 is rewritten to 2 and applies 2" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 3\n' > "${_PERF_CONF}"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [ "$(cat "${_PERF_CONF}")" = "kernel.perf_event_paranoid = 2" ]
  [[ "$output" == *"perf: persisted 2 to ${_PERF_CONF} (was 3)"* ]]
  [[ "$output" == *"perf: applied"* ]]
  [ "$(_perf_apply_calls)" -eq 1 ]
}

@test "perf: conf 2 at live 1 stays untouched, nothing applied, reports already" {
  _perf_env 1
  printf 'kernel.perf_event_paranoid = 2\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [[ "$output" == *"perf: already 2 or lower"* ]]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: conf 2 at live 2 stays untouched, nothing applied, reports already" {
  _perf_env 2
  printf 'kernel.perf_event_paranoid = 2\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [[ "$output" == *"perf: already 2 or lower"* ]]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: live -1 fails closed, writes nothing and applies nothing" {
  _perf_env -1
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: live value in ${_PERF_PROC} unreadable or below 0; fix by hand"* ]]
  [ ! -e "${_PERF_CONF}" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: conf -1 is unparseable, refused byte-identical" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = -1\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: ${_PERF_CONF} exists but is unparseable; fix by hand"* ]]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: conf with other keys is refused byte-identical" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 2\nvm.swappiness = 10\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: ${_PERF_CONF} holds other keys; fix by hand"* ]]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: conf with non-text bytes is refused byte-identical" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 2\r\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: ${_PERF_CONF} holds non-text bytes (control or non-ASCII, e.g. CR, NUL); fix by hand"* ]]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: unreadable conf is refused and untouched" {
  [ "$(id -u)" -ne 0 ] || skip "root reads any file"
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 2\n' > "${_PERF_CONF}"
  cp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  chmod 000 "${_PERF_CONF}"
  run --separate-stderr _install_ubuntu_perf
  chmod 600 "${_PERF_CONF}"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: ${_PERF_CONF} exists but is unreadable; fix by hand"* ]]
  cmp "${_PERF_CONF}" "${BATS_TEST_TMPDIR}/before"
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: HAS_DEVTOOLS unset skips and creates no conf" {
  _perf_env 4
  unset HAS_DEVTOOLS
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf: skipped (HAS_DEVTOOLS unset)"* ]]
  [ ! -e "${_PERF_CONF}" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: missing systemd run dir skips and creates no conf" {
  _perf_env 4
  export _SYSTEMD_RUN_DIR="${BATS_TEST_TMPDIR}/no-such-run-dir"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf: skipped (no systemd at ${_SYSTEMD_RUN_DIR})"* ]]
  [ ! -e "${_PERF_CONF}" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: absent proc file skips and creates no conf" {
  _perf_env 4
  rm -f "${_PERF_PROC}"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  [[ "$output" == *"perf: skipped (no ${_PERF_PROC})"* ]]
  [ ! -e "${_PERF_CONF}" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: failing sysctl stub names the _SYSCTL_BIN apply failure" {
  _perf_env 4
  export MOCK_SYSCTL_STUB_EXIT=1
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: apply failed (_SYSCTL_BIN set, ran without sudo)"* ]]
}

@test "perf: _SYSCTL_BIN unset applies through sudo sysctl -w with the ceiling" {
  _perf_env 4
  # Conf pre-seeded at 1: kept (no tee call is logged) and below the ceiling, so
  # applying the conf value instead of the ceiling would show as =1.
  printf 'kernel.perf_event_paranoid = 1\n' > "${_PERF_CONF}"
  printf '#!/usr/bin/env bash\nprintf "sudo %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 0\n' > "${SHIM_DIR}/sudo"
  /bin/chmod +x "${SHIM_DIR}/sudo"
  [ "$(command -v sudo)" = "${SHIM_DIR}/sudo" ]
  unset _SYSCTL_BIN
  : > "${MOCK_CALLS_FILE}"
  run _install_ubuntu_perf
  [ "$status" -eq 0 ]
  # The awk classifier mock also logs; the sudo shim's lines are the apply path.
  [ "$(grep '^sudo ' "${MOCK_CALLS_FILE}")" = "sudo sysctl -w kernel.perf_event_paranoid=2" ]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: sudo sysctl failing reports apply failed without the _SYSCTL_BIN note" {
  _perf_env 4
  printf 'kernel.perf_event_paranoid = 2\n' > "${_PERF_CONF}"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${SHIM_DIR}/sudo"
  /bin/chmod +x "${SHIM_DIR}/sudo"
  [ "$(command -v sudo)" = "${SHIM_DIR}/sudo" ]
  unset _SYSCTL_BIN
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: apply failed"* ]]
  [[ "$stderr" != *"_SYSCTL_BIN"* ]]
}

@test "perf: a failing tee returns 1 naming _PERF_CONF and applies nothing" {
  _perf_env 4
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: write failed (${_PERF_CONF}; _PERF_CONF set, ran without sudo)"* ]]
  # The write failure returns at once: no read-back is attempted after it.
  [[ "$stderr" != *"cannot read back"* ]]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: a tee that exits 0 but writes nothing is caught by the read-back" {
  _perf_env 4
  # A stale conf above the ceiling keeps the file readable, so the failure is the value check.
  printf 'kernel.perf_event_paranoid = 3\n' > "${_PERF_CONF}"
  printf '#!/usr/bin/env bash\ncat > /dev/null\nexit 0\n' > "${SHIM_DIR}/tee"
  /bin/chmod +x "${SHIM_DIR}/tee"
  run --separate-stderr _install_ubuntu_perf
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: read-back mismatch (${_PERF_CONF})"* ]]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

@test "perf: a tee that writes then locks the conf reports cannot read back" {
  [ "$(id -u)" -ne 0 ] || skip "root can read a mode-000 file"
  _perf_env 4
  printf '#!/usr/bin/env bash\nfor _a in "$@"; do _f="${_a}"; done\ncat > "${_f}"\nchmod 000 "${_f}"\nexit 0\n' > "${SHIM_DIR}/tee"
  /bin/chmod +x "${SHIM_DIR}/tee"
  run --separate-stderr _install_ubuntu_perf
  chmod 600 "${_PERF_CONF}" 2> /dev/null || true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"perf: cannot read back ${_PERF_CONF}"* ]]
  [ "$(_perf_any_sysctl)" -eq 0 ]
}

# ── kernel-keys: error branches of the shared floor step must carry the kernel-keys label ──

@test "kernel-keys: an unreadable maxkeys proc returns 1 naming kernel-keys maxkeys" {
  _kk_env
  rm -f "${_KEYS_MAXKEYS_PROC}"
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kernel-keys maxkeys: cannot read live value ${_KEYS_MAXKEYS_PROC}"* ]]
  [[ "$stderr" != *inotify* ]]
}

@test "kernel-keys: a failing sysctl returns 1 and says kernel-keys maxkeys apply failed" {
  _kk_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  export MOCK_SYSCTL_STUB_EXIT=1
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kernel-keys maxkeys: apply failed (_SYSCTL_BIN set, ran without sudo)"* ]]
  [[ "$stderr" != *inotify* ]]
}

@test "kernel-keys: a tee that writes the wrong value reports a kernel-keys maxkeys read-back mismatch" {
  _kk_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  printf '#!/usr/bin/env bash\nfor _a in "$@"; do _f="${_a}"; done\nprintf "kernel.keys.maxkeys = 1999\\n" > "${_f}"\nexit 0\n' > "${SHIM_DIR}/tee"
  /bin/chmod +x "${SHIM_DIR}/tee"
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"kernel-keys maxkeys: read-back mismatch (${_KEYS_MAXKEYS_CONF})"* ]]
  [[ "$stderr" != *inotify* ]]
}

@test "kernel-keys: a failing sudo sysctl with the seam unset says kernel-keys maxkeys apply failed" {
  _kk_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  unset _SYSCTL_BIN
  local stub="${BATS_TEST_TMPDIR}/pathstub"
  mkdir -p "${stub}"
  printf '#!/usr/bin/env bash\nprintf "STUB-MARKER-7f3a9c %%s\\n" "$*" >> "${MOCK_CALLS_FILE}"\nexit 1\n' > "${stub}/sysctl"
  chmod +x "${stub}/sysctl"
  PATH="${stub}:${PATH}"
  [ "$(command -v sysctl)" = "${stub}/sysctl" ]
  run --separate-stderr _install_ubuntu_kernel_keys
  [ "$status" -eq 1 ]
  grep -q '^STUB-MARKER-7f3a9c -w kernel.keys.maxkeys=2000$' "${MOCK_CALLS_FILE}"
  [[ "$stderr" == *"kernel-keys maxkeys: apply failed"* ]]
  [[ "$stderr" != *"_SYSCTL_BIN"* ]]
  [[ "$stderr" != *inotify* ]]
}

@test "apt-get shim: SHIM_APT_FAIL_PKGS with a glob character matches literally even with a decoy file in cwd" {
  cd "${BATS_TEST_TMPDIR}"
  : > 'packer=1.16.1-x'
  export SHIM_APT_FAIL_PKGS='packer=1.16.1-*'
  run apt-get install -y 'packer=1.16.1-*'
  [ "$status" -eq 100 ]
  run apt-get install -y 'vagrant=2.4.9-*'
  [ "$status" -eq 0 ]
  run apt-get install -y 'packer=1.16.1-x'
  [ "$status" -eq 0 ]
}

# ── _install_ubuntu_rex ──────────────────────────────────────────────────────
# Superlogical's Rex server. Every path, URL and binary is a seam (load_mocks
# defaults each to a missing path); _rex_env points them at fixtures under
# BATS_TEST_TMPDIR. The key is the albert OBS fixture with ALBERT_GPG_FPR as the
# pin, so _build_pinned_keyring is the real one (never a gpg mock); a different
# real key (keys/microsoft.asc) is the mismatch case.

_REX_SRC_FIXTURE_ARCH="amd64"

# A systemctl stand-in recording every call. STUB_REX_STATE/STUB_REX_PID answer
# `show`, STUB_REX_ENABLE_EXIT is the exit of `enable --now rex.socket`.
_rex_systemctl_stub() {
  cat > "${_REX_SYSTEMCTL_BIN}" << STUB
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "${MOCK_CALLS_FILE}"
case "\$*" in
  "--user show rex.service -p ActiveState -p MainPID")
    printf 'MainPID=%s\nActiveState=%s\n' "\${STUB_REX_PID:-0}" "\${STUB_REX_STATE:-inactive}" ;;
  "--user enable --now rex.socket") exit "\${STUB_REX_ENABLE_EXIT:-0}" ;;
esac
exit 0
STUB
  /bin/chmod +x "${_REX_SYSTEMCTL_BIN}"
}

# Server main PID <pid> whose /proc exe link reads <target>.
_rex_server_running() {
  mkdir -p "${_REX_PROC_ROOT}/$1"
  ln -s "$2" "${_REX_PROC_ROOT}/$1/exe"
  export STUB_REX_STATE=active STUB_REX_PID="$1"
}

_rex_env() {
  export HAS_DEVTOOLS=1
  export MOCK_DPKG_PRINT_ARCH="${_REX_SRC_FIXTURE_ARCH}"
  export _APT_PREFERENCES_DIR="${BATS_TEST_TMPDIR}/rex-prefs"
  export _REX_TMP_ROOT="${BATS_TEST_TMPDIR}/rex-tmp"
  export _REX_CURL_BIN="${REPO_ROOT}/tests/mocks/curl"
  export _REX_KEY_URL="https://rex-test.invalid/rex.asc"
  export _REX_SYSTEMCTL_BIN="${BATS_TEST_TMPDIR}/rex-systemctl"
  export _REX_PROC_ROOT="${BATS_TEST_TMPDIR}/rex-proc"
  mkdir -p "${_APT_PREFERENCES_DIR}" "${_REX_TMP_ROOT}" "${_REX_PROC_ROOT}" "${_APT_SOURCES_DIR}" "${_APT_KEYRINGS_DIR}"
  REX_GPG_FPR="${ALBERT_GPG_FPR}"
  _albert_good_key
  _rex_systemctl_stub
}

# Nothing the step writes may exist after a refused key.
_rex_assert_nothing_written() {
  [ ! -e "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg" ]
  [ ! -e "${_APT_PREFERENCES_DIR}/rex" ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
  refute_grep 'apt install' "${MOCK_CALLS_FILE}"
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "rex: constants pin the primary key fingerprint and the key URL, and no key file is committed" {
  [ "${REX_GPG_FPR}" = "E28636AC71905C6DDE40C1EDFAA6B80F641307A7" ]
  [ "${REX_KEY_URL}" = "https://pkgs.superlogical.com/rex/keys/rex.asc" ]
  [ -z "$(find "${REPO_ROOT}/keys" "${REPO_ROOT}/tests/fixtures" -maxdepth 1 -iname '*rex*' | head -1)" ]
}

@test "rex: a fetched key with another fingerprint writes no keyring, pin, source or package" {
  _rex_env
  _albert_wrong_key
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex"* ]]
  [[ "$stderr" == *"REX_GPG_FPR"* ]]
  _rex_assert_nothing_written
}

_rex_seed_existing() {
  printf 'OLDKEYRING' > "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg"
  printf 'old pin\n' > "${_APT_PREFERENCES_DIR}/rex"
  printf 'old source\n' > "${_APT_SOURCES_DIR}/rex.sources"
}

@test "rex: a fingerprint mismatch removes the keyring and source but keeps the pin byte for byte" {
  _rex_env
  _rex_seed_existing
  _albert_wrong_key
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"is not the pinned one"* ]]
  [ ! -e "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg" ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources" ]
  # Without the pin the next upgrade would make Ubuntu's Perl rex the candidate.
  printf 'old pin\n' > "${BATS_TEST_TMPDIR}/pin.expect"
  cmp "${BATS_TEST_TMPDIR}/pin.expect" "${_APT_PREFERENCES_DIR}/rex"
  refute_grep 'apt install' "${MOCK_CALLS_FILE}"
}

@test "rex: an unreadable key (rc 2) keeps the last verified keyring, pin and source" {
  _rex_env
  _rex_seed_existing
  export MOCK_CURL_STDOUT="not a key"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: no key could be read from"* ]]
  [ "$(cat "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg")" = "OLDKEYRING" ]
  [ "$(cat "${_APT_PREFERENCES_DIR}/rex")" = "old pin" ]
  [ "$(cat "${_APT_SOURCES_DIR}/rex.sources")" = "old source" ]
}

@test "rex: a failed key fetch keeps the last verified keyring, pin and source" {
  _rex_env
  _rex_seed_existing
  export MOCK_CURL_EXIT=22
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [ -e "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg" ]
  [ -e "${_APT_PREFERENCES_DIR}/rex" ]
  [ -e "${_APT_SOURCES_DIR}/rex.sources" ]
}

@test "rex: a temp dir failure returns 1 and names it, fetching nothing" {
  _rex_env
  export _REX_TMP_ROOT="${BATS_TEST_TMPDIR}/no-such-rex-tmp"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: could not create a temp dir"* ]]
  refute_grep '^curl' "${MOCK_CALLS_FILE}"
  [ ! -e "${_APT_PREFERENCES_DIR}/rex" ]
}

@test "rex: a keyring install failure (rc 3) keeps the last verified pin and source and returns 1" {
  _rex_env
  _rex_seed_existing
  export _APT_KEYRINGS_DIR="${BATS_TEST_TMPDIR}/no-such-keyrings"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: could not install the keyring"* ]]
  [ "$(cat "${_APT_PREFERENCES_DIR}/rex")" = "old pin" ]
  [ "$(cat "${_APT_SOURCES_DIR}/rex.sources")" = "old source" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
}

@test "rex: a failed pin write returns 1, names it, and writes no source" {
  _rex_env
  export MOCK_TEE_EXIT=1
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: could not write ${_APT_PREFERENCES_DIR}/rex"* ]]
  [ ! -e "${_APT_PREFERENCES_DIR}/rex" ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
}

@test "rex: a failed source write returns 1, names it and runs no apt-get update" {
  _rex_env
  # tee fails only for the source; the pin write goes through the recording mock.
  local _d="${BATS_TEST_TMPDIR}/tee-shim"
  mkdir -p "${_d}"
  printf '#!/usr/bin/env bash\ncase "$*" in *rex.sources*) cat > /dev/null; exit 1 ;; esac\nexec "%s/tests/mocks/tee" "$@"\n' "${REPO_ROOT}" > "${_d}/tee"
  /bin/chmod +x "${_d}/tee"
  PATH="${_d}:${PATH}" run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: could not write ${_APT_SOURCES_DIR}/rex.sources"* ]]
  [ -s "${_APT_PREFERENCES_DIR}/rex" ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources" ]
  refute_grep 'apt-get update' "${MOCK_CALLS_FILE}"
}

@test "rex: a failed pin rename returns 1 and leaves no staged pin and no source" {
  _rex_env
  export MOCK_MV_FAIL_ARGS="${_APT_PREFERENCES_DIR}/rex.new"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [ ! -e "${_APT_PREFERENCES_DIR}/rex.new" ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources" ]
}

@test "rex: a failed source rename returns 1 and leaves no staged source" {
  _rex_env
  export MOCK_MV_FAIL_ARGS="${_APT_SOURCES_DIR}/rex.sources.new"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources.new" ]
}

@test "rex: a failed key fetch writes nothing and returns 1" {
  _rex_env
  export MOCK_CURL_EXIT=22
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: key fetch failed"* ]]
  _rex_assert_nothing_written
}

@test "rex: the key is fetched from the key URL over https only" {
  _rex_env
  run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  grep -qE "^curl --proto =https --proto-redir =https -fsSL -o .* ${_REX_KEY_URL}$" "${MOCK_CALLS_FILE}"
}

@test "rex: the keyring is built at rex-archive-keyring.gpg from the pinned key" {
  _rex_env
  run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  mkdir -p "${BATS_TEST_TMPDIR}/fprhome"
  [ -s "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg" ]
  [ "$(_fpr_of_ring "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg" | head -1)" = "${ALBERT_GPG_FPR}" ]
  [ -z "$(ls -A "${_REX_TMP_ROOT}")" ]
}

@test "rex: the pin file holds the priority stanza, the release block, the rex-archive-keyring stanza and the origin-wide -1 stanza in order, byte for byte" {
  _rex_env
  run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  printf 'Package: rex\nPin: origin pkgs.superlogical.com\nPin-Priority: 1001\n\nPackage: rex\nPin: release *\nPin-Priority: -1\n\nPackage: rex-archive-keyring\nPin: origin pkgs.superlogical.com\nPin-Priority: 500\n\nPackage: *\nPin: origin pkgs.superlogical.com\nPin-Priority: -1\n' > "${BATS_TEST_TMPDIR}/pin.expect"
  cmp "${BATS_TEST_TMPDIR}/pin.expect" "${_APT_PREFERENCES_DIR}/rex"
}

@test "rex: the pin is written before the source" {
  _rex_env
  run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  local _pin _src
  _pin="$(grep -n "^sudo tee ${_APT_PREFERENCES_DIR}/rex.new\$" "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _src="$(grep -n "^sudo tee ${_APT_SOURCES_DIR}/rex.sources.new\$" "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_pin}" ]
  [ -n "${_src}" ]
  [ "${_pin}" -lt "${_src}" ]
}

@test "rex: the source names the repo, snapshot suite, dpkg's architecture and the keyring it built" {
  _rex_env
  export MOCK_DPKG_PRINT_ARCH=arm64
  run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  printf 'Types: deb\nURIs: https://pkgs.superlogical.com/rex/apt\nSuites: snapshot\nComponents: main\nArchitectures: arm64\nSigned-By: %s\n' \
    "${_APT_KEYRINGS_DIR}/rex-archive-keyring.gpg" > "${BATS_TEST_TMPDIR}/src.expect"
  cmp "${BATS_TEST_TMPDIR}/src.expect" "${_APT_SOURCES_DIR}/rex.sources"
}

@test "rex: an unknown architecture writes no pin and no source" {
  _rex_env
  export MOCK_DPKG_PRINT_ARCH=""
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: cannot determine architecture"* ]]
  [ ! -e "${_APT_PREFERENCES_DIR}/rex" ]
  [ ! -e "${_APT_SOURCES_DIR}/rex.sources" ]
}

@test "rex: the refresh fetches only the rex source, fails on any error and keeps other lists" {
  _rex_env
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path apt-get)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  grep -qxF "argv: apt-get [update][--error-on=any][-o][Dir::Etc::sourcelist=${_APT_SOURCES_DIR}/rex.sources][-o][Dir::Etc::sourceparts=-][-o][APT::Get::List-Cleanup=0]" "${MOCK_CALLS_FILE}"
  grep -q '^sudo -H apt-get update ' "${MOCK_CALLS_FILE}"
}

@test "rex: a failed refresh returns 1, names the step and installs nothing" {
  _rex_env
  export MOCK_APT_FAIL_SUBCMD=update
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: apt-get update"* ]]
  refute_grep 'apt install' "${MOCK_CALLS_FILE}"
  refute_grep 'enable --now' "${MOCK_CALLS_FILE}"
}

@test "rex: the install passes the conffile options and the non-interactive frontend on the sudo line" {
  _rex_env
  local _stub_dir
  _stub_dir="$(argv_probe_stub_path apt)"
  PATH="${_stub_dir}:${PATH}" run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  grep -qxF 'argv: apt [install][-o][Dpkg::Options::=--force-confdef][-o][Dpkg::Options::=--force-confold][rex][-y]' "${MOCK_CALLS_FILE}"
  grep -qxF 'sudo -H DEBIAN_FRONTEND=noninteractive apt install rex -y' "${MOCK_CALLS_FILE}"
}

@test "rex: a failed install returns 1, names the step and skips the socket" {
  _rex_env
  export MOCK_APT_FAIL_SUBCMD=install
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"rex: apt install rex failed"* ]]
  refute_grep 'enable --now' "${MOCK_CALLS_FILE}"
}

@test "rex: the user socket is enabled without sudo when systemd runs" {
  _rex_env
  run _install_ubuntu_rex
  [ "$status" -eq 0 ]
  grep -qxF 'systemctl --user enable --now rex.socket' "${MOCK_CALLS_FILE}"
  refute_grep 'sudo.*systemctl' "${MOCK_CALLS_FILE}"
  refute_grep 'sudo.*rex.socket' "${MOCK_CALLS_FILE}"
}

@test "rex: without a systemd run dir the socket is skipped with an informational line" {
  _rex_env
  export _SYSTEMD_RUN_DIR="${BATS_TEST_TMPDIR}/no-such-run-systemd"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 0 ]
  [[ "$output" == *"rex: socket skipped (no systemd at ${_SYSTEMD_RUN_DIR})"* ]]
  refute_grep 'systemctl' "${MOCK_CALLS_FILE}"
  # Positive control: the package still installed.
  grep -qxF 'sudo -H DEBIAN_FRONTEND=noninteractive apt install rex -y' "${MOCK_CALLS_FILE}"
}

@test "rex: a failing socket enable warns with the command as the remedy and does not fail the step" {
  _rex_env
  export STUB_REX_ENABLE_EXIT=1
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"rex: could not enable the user socket"* ]]
  [[ "$stderr" == *"systemctl --user enable --now rex.socket"* ]]
}

@test "rex: a server running a deleted binary gets the restart warning and is never restarted" {
  _rex_env
  _rex_server_running 4242 "/usr/bin/rex (deleted)"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"run rex-restart from a terminal"* ]]
  [[ "$stderr" == *"dotfiles never restarts it for you"* ]]
  refute_grep 'restart' "${MOCK_CALLS_FILE}"
  grep -qxF 'systemctl --user show rex.service -p ActiveState -p MainPID' "${MOCK_CALLS_FILE}"
}

@test "rex: a server running the installed binary gets no restart warning" {
  _rex_env
  _rex_server_running 4242 "/usr/bin/rex"
  run --separate-stderr _install_ubuntu_rex
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"restart rex.service"* ]]
}

@test "rex: _rex_server_stale is 0 only for an active service whose exe reads (deleted)" {
  _rex_env
  _rex_server_running 77 "/usr/bin/rex (deleted)"
  run _rex_server_stale
  [ "$status" -eq 0 ]
  STUB_REX_STATE=inactive run _rex_server_stale
  [ "$status" -eq 2 ]
  STUB_REX_PID=0 run _rex_server_stale
  [ "$status" -eq 2 ]
  STUB_REX_PID=78 run _rex_server_stale
  [ "$status" -eq 2 ]
}

@test "rex: _rex_server_stale is 2 when systemctl itself fails" {
  _rex_env
  _rex_server_running 77 "/usr/bin/rex (deleted)"
  # A well-formed active answer with a failing exit: only the guard on the call yields 2.
  printf '#!/usr/bin/env bash\nprintf "ActiveState=active\\nMainPID=77\\n"\nexit 1\n' > "${_REX_SYSTEMCTL_BIN}"
  run _rex_server_stale
  [ "$status" -eq 2 ]
}

@test "rex: stale warning names rex-restart as the remedy, not a bare systemctl restart" {
  run _rex_server_stale_warning
  [ "$status" -eq 0 ]
  [[ "$output" == *"run rex-restart from a terminal"* ]]
  [[ "$output" == *"dotfiles never restarts it for you"* ]]
  ! command grep -q 'systemctl --user restart rex.service when every Claude is idle' <<< "${output}"
}

# ── _doctor_check_rex_server ─────────────────────────────────────────────────

_rex_doctor_env() {
  _rex_env
  export LINUX=1 HAS_DEVTOOLS=1
  export _REX_BIN="${BATS_TEST_TMPDIR}/rex-bin"
  printf '#!/usr/bin/env bash\n' > "${_REX_BIN}"
  /bin/chmod +x "${_REX_BIN}"
}

@test "rex: doctor warns with the restart command and caveat for a stale server, and never restarts it" {
  _rex_doctor_env
  _rex_server_running 4242 "/usr/bin/rex (deleted)"
  run _doctor_check_rex_server
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"run rex-restart from a terminal"* ]]
  [[ "$output" == *"dotfiles never restarts it for you"* ]]
  [[ "$output" == *"rex: the running"* ]]
  [[ "$output" != *"rex: rex:"* ]]
  refute_grep 'restart' "${MOCK_CALLS_FILE}"
}

@test "rex: doctor passes when the server runs the installed binary" {
  _rex_doctor_env
  _rex_server_running 4242 "/usr/bin/rex"
  run _doctor_check_rex_server
  [ "$status" -eq 0 ]
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" != *"[WARN]"* ]]
}

@test "rex: doctor is silent when rex is not installed" {
  _rex_doctor_env
  _rex_server_running 4242 "/usr/bin/rex (deleted)"
  export _REX_BIN="${BATS_TEST_TMPDIR}/no-such-rex"
  run _doctor_check_rex_server
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "rex: doctor is silent without LINUX" {
  _rex_doctor_env
  _rex_server_running 4242 "/usr/bin/rex (deleted)"
  unset LINUX
  run _doctor_check_rex_server
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "rex: doctor is silent without HAS_DEVTOOLS" {
  _rex_doctor_env
  _rex_server_running 4242 "/usr/bin/rex (deleted)"
  unset HAS_DEVTOOLS
  run _doctor_check_rex_server
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "rex: the load_mocks defaults for every Linux seam point at missing paths or fail-closed binaries" {
  local _v
  for _v in _APT_PREFERENCES_DIR _REX_TMP_ROOT _REX_CURL_BIN _REX_SYSTEMCTL_BIN _REX_PROC_ROOT; do
    [[ "${!_v}" == "${BATS_TEST_TMPDIR}"/* ]]
    [ ! -e "${!_v}" ]
  done
  [[ "${_REX_KEY_URL}" == https://*.invalid/* ]]
}

@test "rex: install_ubuntu_packages runs the step on a HAS_DEVTOOLS host" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  _stub_all_steps_but_docker
  _install_ubuntu_docker() { :; }
  _install_ubuntu_rex() { printf 'ran rex\n' >> "${MOCK_CALLS_FILE}"; }
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 0 ]
  grep -qx 'ran rex' "${MOCK_CALLS_FILE}"
}

@test "rex: install_ubuntu_packages skips the step without HAS_DEVTOOLS" {
  unset MACOS HAS_DEVTOOLS
  export LINUX=1 UBUNTU=1 NOBLE=1
  _stub_all_steps_but_docker
  _install_ubuntu_docker() { :; }
  _install_ubuntu_rex() { printf 'ran rex\n' >> "${MOCK_CALLS_FILE}"; }
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 0 ]
  refute_grep '^ran rex' "${MOCK_CALLS_FILE}"
  # Positive control: a step AFTER rex ran, so the skip is a continue, not a break.
  grep -q '^ran cloud_tools' "${MOCK_CALLS_FILE}"
  grep -q '^ran misc' "${MOCK_CALLS_FILE}"
}

@test "rex: a failing step is named, install_ubuntu_packages returns 2 and later steps still run" {
  unset MACOS
  export LINUX=1 UBUNTU=1 NOBLE=1 HAS_DEVTOOLS=1
  _stub_all_steps_but_docker
  _install_ubuntu_docker() { :; }
  _install_ubuntu_rex() { return 1; }
  run --separate-stderr install_ubuntu_packages
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"ubuntu packages: failed: rex"* ]]
  grep -q '^ran misc' "${MOCK_CALLS_FILE}"
}
