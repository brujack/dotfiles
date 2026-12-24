#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  ZSHRC_D="${REPO_ROOT}/.config/.zshrc.d"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  _SYS_PATH="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  # These sites reset PATH to the four system dirs, sbin included.
  _SYS_PATH_SBIN="$(refusing_sudo_path /usr/bin:/bin:/usr/sbin:/sbin)" || return 1
  # F16 (security audit 2026-11-16; spec docs/superpowers/specs/2026-11-21-bats-sentinel-home-design.md): the sourced zsh config self-heals ~/.oh-my-zsh and runs rbenv init;
  # keep both inside this test's own HOME, never the suite's shared one.
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions"
  export ZDOTDIR="${HOME}"
  # Keychain tests must never reach the operator's real agent.
  unset SSH_AUTH_SOCK SSH_AGENT_PID
  # R27: the Linux keychain call goes through systemd-run; never reach the real
  # one. Tests that exercise the scope path override this per test.
  export _OVERRIDE_SYSTEMD_RUN_BIN=/nonexistent/systemd-run
  export _OVERRIDE_RBENV_BINARY=/nonexistent/rbenv
  # Note: load_mocks() is NOT called here — prepending tests/mocks/ to the outer
  # PATH corrupts PATH for zsh subprocesses. Mocks are injected per-test inside
  # the zsh -c invocations that need them.
}

# ── syntax checks ────────────────────────────────────────────────────────────

@test "1_init.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/1_init.zsh"
  [ "$status" -eq 0 ]
}

@test "2_functions.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/2_functions.zsh"
  [ "$status" -eq 0 ]
}

@test "3_oh_my_zsh.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/3_oh_my_zsh.zsh"
  [ "$status" -eq 0 ]
}

@test "4_aliases.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/4_aliases.zsh"
  [ "$status" -eq 0 ]
}

@test "5_general.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/5_general.zsh"
  [ "$status" -eq 0 ]
}

@test "6_path.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/6_path.zsh"
  [ "$status" -eq 0 ]
}

@test "7_final.zsh has valid zsh syntax" {
  run zsh -n "${ZSHRC_D}/7_final.zsh"
  [ "$status" -eq 0 ]
}

@test ".zshrc has valid zsh syntax" {
  run zsh -n "${REPO_ROOT}/.zshrc"
  [ "$status" -eq 0 ]
}

@test ".zprofile has valid zsh syntax" {
  run zsh -n "${REPO_ROOT}/.zprofile"
  [ "$status" -eq 0 ]
}

@test "bruce.zsh-theme has valid zsh syntax" {
  run zsh -n "${REPO_ROOT}/bruce.zsh-theme"
  [ "$status" -eq 0 ]
}

# ── Teleport retirement (4_aliases.zsh, 2_functions.zsh) ─────────────────────

@test "prox-1 and prox-2 ssh directly as root; prox-0 and the tsh aliases are gone" {
  run zsh -fc "
    source '${ZSHRC_D}/2_functions.zsh' 2>/dev/null
    source '${ZSHRC_D}/4_aliases.zsh' 2>/dev/null
    alias prox-1 prox-2
    for _a in prox-0 tlogin talogin tlogout tstatus tlist ts; do
      alias \"\${_a}\" > /dev/null && print -r -- \"present: \${_a}\"
    done
    whence -w tssh > /dev/null && print -r -- 'present: tssh'
    # Positive control: 2_functions.zsh loaded, so a missing tssh is not a failed source.
    whence -w sshu > /dev/null || print -r -- 'not loaded: sshu'
    true
  "
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "prox-1='ssh root@prox-1.home.conecrazy.ca'" ]
  [ "${lines[1]}" = "prox-2='ssh root@prox-2.home.conecrazy.ca'" ]
  [[ "$output" != *"present:"* ]]
  [[ "$output" != *"not loaded:"* ]]
  [ "${#lines[@]}" -eq 2 ]
}

# ── 1_init.zsh functional tests ──────────────────────────────────────────────
# PATH uses double quotes so ${PATH} is expanded by zsh (not single quotes).
# MACOS/LINUX are unset before sourcing to prevent inherited env from leaking in.

@test "1_init.zsh sets MACOS=1 on Darwin" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Darwin
    unset MACOS LINUX
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${MACOS}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "1_init.zsh sets LINUX=1 on Linux" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Linux
    unset MACOS LINUX
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${LINUX}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "1_init.zsh does not set MACOS on Linux" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Linux
    unset MACOS LINUX
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${MACOS:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

@test "1_init.zsh sets RESOLUTE=1 for Ubuntu 26.04" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Linux
    export MOCK_AWK_OS_NAME=Ubuntu
    export MOCK_LSB_RELEASE_RS=26.04
    unset MACOS LINUX UBUNTU NOBLE RESOLUTE
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${RESOLUTE}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "1_init.zsh does not set BIONIC for Ubuntu 18.04" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Linux
    export MOCK_AWK_OS_NAME=Ubuntu
    export MOCK_LSB_RELEASE_RS=18.04
    unset MACOS LINUX UBUNTU NOBLE RESOLUTE BIONIC
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${BIONIC:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

@test "1_init.zsh does not set JAMMY for Ubuntu 22.04" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Linux
    export MOCK_AWK_OS_NAME=Ubuntu
    export MOCK_LSB_RELEASE_RS=22.04
    unset MACOS LINUX UBUNTU NOBLE RESOLUTE JAMMY
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${JAMMY:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

# ── 5_general.zsh rbenv tests ─────────────────────────────────────────────────

_rbenv_mock() { # <dir> — writes a recording mock answering `init`/`local`
  cat > "${1}/mock_rbenv" << 'EOF'
#!/usr/bin/env bash
if [[ "$1" == "init" ]]; then
  printf '_RBENV_INIT_CALLED=1\n'
elif [[ "$1" == "local" ]]; then
  printf '_RBENV_LOCAL_CALLED=1\n'
  printf '%s\n' "$2" > .ruby-version
fi
exit 0
EOF
  chmod +x "${1}/mock_rbenv"
}

@test "5_general.zsh initializes rbenv on a Linux Noble dev profile" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _rbenv_mock "${_tmp_dir}"

  run zsh -c "
    unset MACOS
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export HAS_DEVTOOLS=1
    export _OVERRIDE_RBENV_BINARY='${_tmp_dir}/mock_rbenv'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_RBENV_INIT_CALLED:-unset}\"
    printf '%s\n' \"\${_RBENV_LOCAL_CALLED:-unset}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "1" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "unset" ]
}

@test "5_general.zsh initializes rbenv on a Linux Resolute dev profile" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _rbenv_mock "${_tmp_dir}"

  run zsh -c "
    unset MACOS
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export LINUX=1; export UBUNTU=1; export RESOLUTE=1; export HAS_DEVTOOLS=1
    export _OVERRIDE_RBENV_BINARY='${_tmp_dir}/mock_rbenv'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_RBENV_INIT_CALLED:-unset}\"
    printf '%s\n' \"\${_RBENV_LOCAL_CALLED:-unset}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "1" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "unset" ]
}

@test "5_general.zsh skips rbenv when rbenv binary absent" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _rbenv_mock "${_tmp_dir}"

  # Paired control, same shape as the devtools test below: a single-run
  # assertion of "unset" can't tell "binary genuinely absent, guard worked"
  # apart from "shell never reached the Linux branch at all" -- deleting
  # `unset MACOS` left the suite green precisely because the macOS chruby
  # branch also leaves _RBENV_INIT_CALLED unset. Pairing a run against a
  # REAL mock binary (asserting "1") with a run against a nonexistent path
  # (asserting "unset") forces the Linux branch to actually execute for
  # either assertion to mean anything.
  local _snippet="
    unset MACOS
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export HAS_DEVTOOLS=1
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_RBENV_INIT_CALLED:-unset}\"
  "
  run zsh -c "export _OVERRIDE_RBENV_BINARY='${_tmp_dir}/mock_rbenv'; ${_snippet}"
  local _with="${output}" _with_status="${status}"
  run zsh -c "export _OVERRIDE_RBENV_BINARY='/nonexistent/rbenv'; ${_snippet}"
  rm -rf "${_tmp_dir}"
  [ "${_with_status}" -eq 0 ] && [ "$status" -eq 0 ]
  [ "${_with}" = "1" ]      # the binary IS reachable when present — proves the branch runs
  [ "$output" = "unset" ]   # the guard assertion: absent binary -> no init call
}

@test "5_general.zsh skips rbenv on a Linux host without devtools" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _rbenv_mock "${_tmp_dir}"

  # Paired control: the same mock, PATH, and profile vars are used for both
  # runs, differing only in HAS_DEVTOOLS. This makes the mock's reachability
  # itself an assertion (_with = "1") -- without it, repointing
  # _OVERRIDE_RBENV_BINARY at a nonexistent path would make this test
  # indistinguishable from "skips rbenv when rbenv binary absent" above, and
  # a future dedupe pass could delete the guard this test exists to catch
  # while the suite stayed green.
  local _snippet="
    unset MACOS
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export LINUX=1; export UBUNTU=1; export NOBLE=1
    export _OVERRIDE_RBENV_BINARY='${_tmp_dir}/mock_rbenv'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_RBENV_INIT_CALLED:-unset}\"
  "
  run zsh -c "export HAS_DEVTOOLS=1; ${_snippet}"
  local _with="${output}" _with_status="${status}"
  run zsh -c "unset HAS_DEVTOOLS; ${_snippet}"
  rm -rf "${_tmp_dir}"
  [ "${_with_status}" -eq 0 ] && [ "$status" -eq 0 ]
  [ "${_with}" = "1" ]      # the mock IS reachable — this is what blocks the dedupe
  [ "$output" = "unset" ]   # the guard assertion
}

# ── 5_general.zsh Homebrew prefix tests (CHRUBY_LOC / FZF_BASE) ─────────────
# _OVERRIDE_HOMEBREW_PREFIX_ARM / _OVERRIDE_HOMEBREW_PREFIX_INTEL are test
# seams, same convention as _OVERRIDE_GNUBIN_ARM/_OVERRIDE_GNUBIN_INTEL below
# -- the real /opt/homebrew exists on every provisioned mac including this
# one, so a test against the real path would pass whether or not the code
# under test reads the seam at all. Every case below unsets MACOS, LINUX,
# every legacy hostname var, and CHRUBY_LOC/FZF_BASE themselves before
# sourcing: the operator's own login shell exports STUDIO=1 and a full HAS_*
# set, which would otherwise leak into the zsh -c subprocess and mask the
# very branch under test.

@test "5_general.zsh sets CHRUBY_LOC and FZF_BASE for the ARM homebrew prefix" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"

  run zsh -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset CHRUBY_LOC FZF_BASE
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${_tmp_dir}'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${CHRUBY_LOC:-unset}\"
    printf '%s\n' \"\${FZF_BASE:-unset}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  # Both expected values are built from ${_tmp_dir}, not a hardcoded literal
  # that merely happens to start with "/opt/homebrew" -- this is what pins
  # derivation rather than a bare existence check (a hardcoded-literal
  # assertion would still pass if the code ignored the seam's actual value).
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "${_tmp_dir}/opt/chruby/share/" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "${_tmp_dir}/bin/fzf" ]
}

@test "5_general.zsh sets CHRUBY_LOC for the Intel-only homebrew prefix, leaves FZF_BASE unset" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"

  run zsh -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset CHRUBY_LOC FZF_BASE
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='/nonexistent/homebrew-arm'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='${_tmp_dir}'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${CHRUBY_LOC:-unset}\"
    printf '%s\n' \"\${FZF_BASE:-unset}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "${_tmp_dir}/opt/chruby/share" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "unset" ]
}

@test "5_general.zsh leaves CHRUBY_LOC and FZF_BASE unset when neither homebrew prefix is present" {
  run zsh -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset CHRUBY_LOC FZF_BASE
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='/nonexistent/homebrew-arm'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${CHRUBY_LOC:-unset}\"
    printf '%s\n' \"\${FZF_BASE:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "unset" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "unset" ]
}

# Regression pin for the `[[ -n {OFFICE} ]]` typo (missing $): zsh evaluated
# the braces as a literal non-empty string, so the branch was always taken
# regardless of platform or hostname, and FZF_BASE was exported to a path
# that does not exist on ratna or on either Linux box. Isolated from the
# case above so the regression has its own named, independently-runnable
# assertion.
@test "5_general.zsh no longer forces FZF_BASE on via the {OFFICE} typo when neither homebrew prefix is present" {
  run zsh -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset CHRUBY_LOC FZF_BASE
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='/nonexistent/homebrew-arm'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${FZF_BASE:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

# ── 6_path.zsh GNU make gnubin tests ─────────────────────────────────────────
# _OVERRIDE_GNUBIN_ARM / _OVERRIDE_GNUBIN_INTEL are test seams, same convention
# as _OVERRIDE_RBENV_BINARY above -- default to the real Homebrew paths in
# production, redirected to a fixture dir here.

@test "6_path.zsh prepends ARM gnubin dir to PATH when present" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    unset MACOS LINUX
    export MACOS=1
    export _OVERRIDE_GNUBIN_ARM='${_tmp_dir}/gnubin'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[1]}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_tmp_dir}/gnubin" ]
}

@test "6_path.zsh macOS gnubin path survives word splitting and a spaced path" {
  local _base _dir
  _base="$(mktemp -d)"
  _dir="${_base}/dir with space"
  mkdir -p "${_dir}"

  # The macOS twin of "6_path.zsh Linux coreutils gnubin path survives word
  # splitting and a spaced path": `setopt shwordsplit` is what lets this fail
  # (zsh does not split unquoted expansions by default, so without it the
  # quoted and unquoted forms agree). Under it an unquoted ${_gnubin} lands as
  # three path entries. setopt, not emulate sh -- see that test for why.
  run zsh -c "
    setopt shwordsplit
    unset MACOS LINUX
    export MACOS=1
    export _OVERRIDE_GNUBIN_ARM='${_dir}'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    # A spaced entry already first on PATH: the rest of path must survive
    # the prepend too, not only the gnubin dir.
    export PATH='${_base}/pre existing':\"\${PATH}\"
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[1]}\" \"\${path[2]}\"
  "
  rm -rf "${_base}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_dir}"$'\n'"${_base}/pre existing" ]
}

@test "6_path.zsh prepends Intel gnubin dir to PATH when only /usr/local prefix present" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    unset MACOS LINUX
    export MACOS=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='${_tmp_dir}/gnubin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[1]}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_tmp_dir}/gnubin" ]
}

@test "6_path.zsh gnubin entry is deduped across repeated sourcing" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    unset MACOS LINUX
    export MACOS=1
    export _OVERRIDE_GNUBIN_ARM='${_tmp_dir}/gnubin'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \$path | grep -c '^${_tmp_dir}/gnubin\$'
  "
  rm -rf "${_tmp_dir}"
  [ "$output" = "1" ]
}

@test "6_path.zsh adds no gnubin entry when neither Homebrew prefix has it" {
  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset MACOS LINUX
    export MACOS=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    if [[ \${path[(r)*gnubin*]} ]]; then
      printf 'HAS_GNUBIN\n'
    else
      printf 'NO_GNUBIN\n'
    fi
    printf '%s\n' \"\${#path}\"
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "NO_GNUBIN" ]
  [ "$(printf '%s\n' "$output" | tail -1)" -gt 0 ]
}

@test "6_path.zsh adds ~/.docker/bin when HAS_DOCKER is set and the dir exists" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/dockerbin"

  run zsh -c "
    export HAS_DOCKER=1
    export _OVERRIDE_DOCKER_BIN='${_tmp_dir}/dockerbin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)${_tmp_dir}/dockerbin]}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_tmp_dir}/dockerbin" ]
}

@test "6_path.zsh adds no docker entry when HAS_DOCKER is unset" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/dockerbin"

  # The directory EXISTS -- this pins the capability guard, not the -d test.
  run zsh -c "
    unset HAS_DOCKER
    export _OVERRIDE_DOCKER_BIN='${_tmp_dir}/dockerbin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)${_tmp_dir}/dockerbin]}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "6_path.zsh adds no docker entry when the dir is absent" {
  # Seam points at a nonexistent path: pins the -d test, not the capability
  # guard. Without the seam this would resolve the real ~/.docker/bin, which
  # exists on any mac running Docker Desktop, and assert nothing.
  run zsh -c "
    export HAS_DOCKER=1
    export _OVERRIDE_DOCKER_BIN='/nonexistent/docker-bin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)/nonexistent/docker-bin]}\"
  "
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "6_path.zsh docker entry is deduped across repeated sourcing" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/dockerbin"

  run zsh -c "
    export HAS_DOCKER=1
    export _OVERRIDE_DOCKER_BIN='${_tmp_dir}/dockerbin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    print -l \$path | grep -c \"^${_tmp_dir}/dockerbin\$\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  # Exactly one, not "contains a 1" -- two entries would print 2 and a
  # substring match would accept it.
  [ "$output" -eq 1 ]
}

# This test predates the Linux coreutils gnubin block. Its claim used to be
# "there is no Linux gnubin" -- true only because nothing under LINUX ever
# prepended one. Now that the block exists, the true claim is "the seam is
# honoured": _OVERRIDE_GNUBIN_LINUX is pointed at a nonexistent path, so
# NO_GNUBIN pins the -d guard rather than an absent feature. Without this
# seam the test would resolve the real linuxbrew coreutils gnubin dir on any
# machine that has it (RESOLUTE, once Task 2 installs the formula) and
# assert nothing.
#
# The HAS_LOCAL_BIN assertion below is a positive control, and it is taken
# from ${HOME}/.local/bin deliberately: that entry is appended AFTER the
# gnubin block, so it proves execution reached and passed the gate. A control
# taken from above the block (any /opt/local or linuxbrew entry) would prove
# only that the block started, leaving NO_GNUBIN vacuously satisfied if
# anything returned early in between. Do not move it upstream.
@test "6_path.zsh honours _OVERRIDE_GNUBIN_LINUX and adds no gnubin entry when the dir is absent" {
  local _fake_home
  _fake_home="$(mktemp -d)"
  mkdir -p "${_fake_home}/.local/bin"

  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset MACOS
    export HOME='${_fake_home}'
    export LINUX=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    export _OVERRIDE_GNUBIN_LINUX='/nonexistent/coreutils-gnubin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    if [[ \${path[(r)*gnubin*]} ]]; then
      printf 'HAS_GNUBIN\n'
    else
      printf 'NO_GNUBIN\n'
    fi
    if [[ \${path[(r)${_fake_home}/.local/bin]} ]]; then
      printf 'HAS_LOCAL_BIN\n'
    else
      printf 'NO_LOCAL_BIN\n'
    fi
  "
  rm -rf "${_fake_home}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "NO_GNUBIN" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "HAS_LOCAL_BIN" ]
}

# elan installs to ~/.elan/bin (lake, lean, elan). Appended like ~/.cargo/bin so
# it never shadows an existing resolution.
@test "6_path.zsh appends ~/.elan/bin after existing entries when the dir exists" {
  local _fake_home
  _fake_home="$(mktemp -d)"
  mkdir -p "${_fake_home}/.elan/bin"

  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset LINUX
    export MACOS=1
    export HOME='${_fake_home}'
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    _elan_idx=\${path[(i)${_fake_home}/.elan/bin]}
    _sys_idx=\${path[(i)/usr/bin]}
    printf '%s\n' \"\${path[(r)${_fake_home}/.elan/bin]}\"
    if (( _elan_idx > _sys_idx )); then printf 'AFTER\n'; else printf 'BEFORE\n'; fi
  "
  rm -rf "${_fake_home}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | head -1)" = "${_fake_home}/.elan/bin" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "AFTER" ]
}

@test "6_path.zsh adds no .elan entry when ~/.elan/bin is absent" {
  local _fake_home
  _fake_home="$(mktemp -d)"

  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset LINUX
    export MACOS=1
    export HOME='${_fake_home}'
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)*.elan*]}\"
  "
  rm -rf "${_fake_home}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ~/.local/bin is where `ledger init` links the state-ledger CLI on every
# machine, macOS included. The entry used to sit inside the LINUX arm, so a
# mac shell could not resolve `ledger`. LINUX is unset here on purpose: this
# pins that the entry no longer depends on the platform arm.
@test "6_path.zsh adds ~/.local/bin on macOS when the dir exists" {
  local _fake_home
  _fake_home="$(mktemp -d)"
  mkdir -p "${_fake_home}/.local/bin"

  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset LINUX
    export MACOS=1
    export HOME='${_fake_home}'
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)${_fake_home}/.local/bin]}\"
  "
  rm -rf "${_fake_home}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_fake_home}/.local/bin" ]
}

@test "6_path.zsh adds no ~/.local/bin entry when the dir is absent" {
  local _fake_home
  _fake_home="$(mktemp -d)"

  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset LINUX
    export MACOS=1
    export HOME='${_fake_home}'
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)${_fake_home}/.local/bin]}\"
  "
  rm -rf "${_fake_home}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "6_path.zsh unsets _gnubin after sourcing, does not leak" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    export MACOS=1
    export _OVERRIDE_GNUBIN_ARM='${_tmp_dir}/gnubin'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${_gnubin:-unset}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

# ── 6_path.zsh Linux coreutils gnubin tests ──────────────────────────────────
# _OVERRIDE_GNUBIN_LINUX is a test seam, same convention as the macOS
# _OVERRIDE_GNUBIN_ARM/_OVERRIDE_GNUBIN_INTEL pair above -- default is the real
# linuxbrew coreutils gnubin path, redirected to a fixture dir here. Both
# macOS seams are pointed at /nonexistent paths in every case below so the
# macOS arm cannot contribute a *gnubin* match and confuse an assertion.

@test "6_path.zsh prepends Linux coreutils gnubin dir to PATH when present" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    unset MACOS LINUX
    export LINUX=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    export _OVERRIDE_GNUBIN_LINUX='${_tmp_dir}/gnubin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[1]}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_tmp_dir}/gnubin" ]
}

@test "6_path.zsh Linux coreutils gnubin path survives word splitting and a spaced path" {
  local _base _dir
  _base="$(mktemp -d)"
  _dir="${_base}/dir with space"
  mkdir -p "${_dir}"

  # `setopt shwordsplit` is what makes this test able to fail. zsh does not
  # word-split unquoted parameter expansions by default, so with the option
  # off the quoted and unquoted forms are indistinguishable and this
  # assertion would pass either way -- vacuous. Under shwordsplit an
  # unquoted ${_gnubin_linux} splits on the space, landing as three path
  # entries instead of one; the quoted form keeps it a single element.
  #
  # Not hypothetical: it is what `emulate sh`/`emulate ksh` set, and
  # 3_oh_my_zsh.zsh sources oh-my-zsh with 16 third-party plugins upstream
  # of this file, any one of which could emulate. Same precedent as
  # "5_general.zsh keychain path survives word splitting and a spaced path".
  #
  # Do NOT swap `setopt shwordsplit` for `emulate sh` here. emulate sh also
  # turns on ksh-style 0-indexing, so ${path[1]} becomes the SECOND element
  # and this assertion goes red for an indexing reason that looks exactly
  # like a splitting regression. Measured 2026-09-15.
  run zsh -c "
    setopt shwordsplit
    unset MACOS LINUX
    export LINUX=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    export _OVERRIDE_GNUBIN_LINUX='${_dir}'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[1]}\"
  "
  rm -rf "${_base}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_dir}" ]
}

@test "6_path.zsh Linux coreutils gnubin entry is deduped across repeated sourcing" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    unset MACOS LINUX
    export LINUX=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    export _OVERRIDE_GNUBIN_LINUX='${_tmp_dir}/gnubin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \$path | grep -c '^${_tmp_dir}/gnubin\$'
  "
  rm -rf "${_tmp_dir}"
  [ "$output" = "1" ]
}

@test "6_path.zsh unsets _gnubin_linux after sourcing, does not leak" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/gnubin"

  run zsh -c "
    unset MACOS LINUX
    export LINUX=1
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    export _OVERRIDE_GNUBIN_LINUX='${_tmp_dir}/gnubin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${_gnubin_linux:-unset}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

@test "6_path.zsh's Linux gnubin supplies a sort that distinguishes py.test from pytest" {
  # The defect, directly: uutils `sort -u` collates py.test and pytest as equal
  # and drops one, so pyenv's `versions` shim -- which pipes its name list
  # through sort -- emits no pytest shim. GNU keeps both (named by construct,
  # not by line -- a cross-file address drifts).
  #
  # Resolve sort THROUGH the prepend, never from the ambient PATH. This
  # machine's /usr/bin/sort is BSD and already answers 2 (measured 2026-09-15
  # on studio: 2.3-Apple (199)), so an ambient assertion would pass for a
  # reason that says nothing about the fix. The provider assertion is what
  # makes the 2 mean something.
  #
  # PATH is pinned to a minimal set inside the subshell -- same idiom as the
  # two absence-case gnubin tests above. Without it the test cannot
  # discriminate on the one machine it currently runs on: an interactive
  # shell there has already sourced 6_path.zsh, so once the formula is
  # installed the real gnubin is on the caller's PATH before this subshell
  # starts, and both assertions would pass whether or not the prepend below
  # ran. `whence -p sort` makes resolution itself assertable -- it must
  # equal the seam's own directory, not merely find *some* GNU sort on PATH.
  #
  # Candidates cover every machine that can run this assertion. Brewfile
  # installs coreutils untagged on every mac, so a real GNU sort exists there
  # too (measured 9.12 on studio) even though this block only ever runs under
  # LINUX=1 in production -- the seam drives that branch against a directory
  # that happens to exist on whichever machine runs the test. /usr/bin is
  # deliberately never a candidate: that is the ambient-sort shape this test
  # exists to rule out.

  # Drift guard: the linuxbrew candidate below is a literal copy of
  # 6_path.zsh's own default. On a mac the loop falls through to the
  # /opt/homebrew candidate and this test still runs, so nothing else here
  # ever reads the linuxbrew literal -- this grep is the only check that it
  # still matches production. On a Linux-only box the same drift degrades to
  # a silent SKIP instead, lowering no count. No bats-support here (no
  # `fail`, measured), so a bare failing command is the mechanism.
  #
  # The trailing `}` and -F are load-bearing rather than noise. Without the
  # brace the pattern also matches a default that merely STARTS with this
  # path -- a suffix, or a trailing slash -- so the guard stays silent on
  # exactly the edit it exists to catch. Measured both directions against a
  # drifted fixture, 2026-09-15. -F stops the unescaped dots being read as
  # regex any-char.
  grep -qF '_OVERRIDE_GNUBIN_LINUX:-/home/linuxbrew/.linuxbrew/opt/coreutils/libexec/gnubin}' "${ZSHRC_D}/6_path.zsh"

  local -a _candidates=(
    /home/linuxbrew/.linuxbrew/opt/coreutils/libexec/gnubin
    /opt/homebrew/opt/coreutils/libexec/gnubin
    /usr/local/opt/coreutils/libexec/gnubin
  )
  local _gnubin _candidate
  for _candidate in "${_candidates[@]}"; do
    if [[ -x "${_candidate}/sort" ]]; then
      _gnubin="${_candidate}"
      break
    fi
  done
  [[ -n "${_gnubin:-}" ]] || skip "no GNU sort in: ${_candidates[*]} -- this assertion did not run, so a green suite here is not evidence for it"

  run zsh -c "
    export PATH='${_SYS_PATH_SBIN}'
    unset MACOS LINUX
    export LINUX=1
    export _OVERRIDE_GNUBIN_LINUX='${_gnubin}'
    export _OVERRIDE_GNUBIN_ARM='/nonexistent/gnubin-arm'
    export _OVERRIDE_GNUBIN_INTEL='/nonexistent/gnubin-intel'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    whence -p sort
    sort --version | head -1
    printf 'py.test\npytest\n' | sort -u | wc -l | tr -d ' '
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "${_gnubin}/sort" ]
  [[ "$(printf '%s\n' "$output" | sed -n '2p')" == *GNU* ]]
  [ "$(printf '%s\n' "$output" | sed -n '3p')" -eq 2 ]
}

@test "5_general.zsh does not call rbenv local (would overwrite project .ruby-version)" {
  local _tmp_dir _project_dir
  _tmp_dir="$(mktemp -d)"
  _project_dir="$(mktemp -d)"
  printf '3.2.0\n' > "${_project_dir}/.ruby-version"
  _rbenv_mock "${_tmp_dir}"

  # The probe (eval-ing the mock's own `local` output directly) is the
  # control for the guard assertion above it: it proves the mock CAN report
  # _RBENV_LOCAL_CALLED and CAN overwrite .ruby-version, so "unset" /
  # "3.2.0" from production mean production genuinely never called `local`
  # rather than the mock being unable to signal it either way. The
  # .ruby-version check runs BEFORE the probe, not after -- the probe's own
  # mock invocation writes .ruby-version too (that's what makes it a control
  # for the mock's file-write fidelity), so checking it after would assert
  # on the probe's write instead of production's.
  run zsh -c "
    unset MACOS
    cd '${_project_dir}'
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export HAS_DEVTOOLS=1
    export _OVERRIDE_RBENV_BINARY='${_tmp_dir}/mock_rbenv'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_RBENV_LOCAL_CALLED:-unset}\"
    cat '${_project_dir}/.ruby-version'
    eval \"\$('${_tmp_dir}/mock_rbenv' local 3.9.9)\"
    printf '%s\n' \"\${_RBENV_LOCAL_CALLED:-unset}\"
  "
  rm -rf "${_tmp_dir}" "${_project_dir}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "unset" ]  # guard: production never called local
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "3.2.0" ]  # guard: fixture untouched by production
  [ "$(printf '%s\n' "$output" | sed -n '3p')" = "1" ]      # control: the mock IS capable of reporting local
}

# ── 5_general.zsh keychain tests ──────────────────────────────────────────────
#
# keychain starts an ssh-agent that daemonizes, reparents to init, and keeps
# every fd it inherited. Sourcing this file non-interactively — which these
# very tests do, to reach the rbenv branch — leaked an agent still holding the
# bats-exec-suite output pipe, so bats never saw EOF and `make test` ran to
# completion and then hung forever on any machine with keychain installed.
# Measured 2026-08-16 on the Linux workstation: 16 agents pinning the pipe.

_keychain_mock() { # <dir>  — writes a recording mock, one line per invocation
  cat > "${1}/mock_keychain" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${1}/calls"
EOF
  chmod +x "${1}/mock_keychain"
  : > "${1}/calls" # pre-create so a count is always readable, never a missing file
}

@test "5_general.zsh does not invoke keychain when sourced non-interactively" {
  local _tmp_dir _after_source _after_probe
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  # A count of zero has several producers, so this test cannot stand alone.
  # The probe below rules out two of them within this harness: it invokes the
  # mock directly and asserts the count moves 0 -> 1, so a zero after sourcing
  # cannot be explained by a non-executable mock or a mistyped calls path.
  #
  # It does NOT rule out the third: production ignoring _OVERRIDE_KEYCHAIN_BIN
  # entirely. Mutation-confirmed 2026-08-16 — reading the seam under a typo'd
  # name leaves THIS test green and fails only its interactive sibling. That is
  # inherent, not a gap to close here: production makes no call at all in the
  # non-interactive case, so this test has no signal that could observe the
  # seam being consumed. The sibling test below is that control, and the two
  # are a pair by design — deleting either one makes the other vacuous.
  run zsh -c "
    unset MACOS
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export WORKSTATION=1
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    wc -l < '${_tmp_dir}/calls'
    \"\${_OVERRIDE_KEYCHAIN_BIN}\" --eval probe
    wc -l < '${_tmp_dir}/calls'
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  _after_source="$(printf '%s\n' "$output" | head -1 | tr -d ' ')"
  _after_probe="$(printf '%s\n' "$output" | tail -1 | tr -d ' ')"
  [ "${_after_source}" = "0" ]
  [ "${_after_probe}" = "1" ]
}

@test "5_general.zsh does invoke keychain from an interactive shell" {
  local _tmp_dir _calls
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  # -f skips rc files so only the file under test runs; -i is the only way to
  # set the interactive option (zsh refuses `setopt interactive` at runtime).
  run zsh -f -i -c "
    unset MACOS
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export WORKSTATION=1
    export HAS_DEVTOOLS=1
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  _calls="$(wc -l < "${_tmp_dir}/calls" 2>/dev/null || printf '0')"
  rm -rf "${_tmp_dir}"
  [ "$(printf '%s' "${_calls}" | tr -d ' ')" = "1" ]
}

@test "5_general.zsh keychain path survives word splitting and a spaced path" {
  local _base _dir _calls
  _base="$(mktemp -d)"
  _dir="${_base}/dir with space"
  mkdir -p "${_dir}"
  _keychain_mock "${_dir}"

  # `setopt shwordsplit` is what makes this test able to fail. zsh does not
  # word-split unquoted parameter expansions by default, so with the option off
  # the quoted and unquoted forms are indistinguishable and this assertion would
  # pass either way — vacuous. Under shwordsplit an unquoted ${_keychain} splits
  # on the space and zsh reports `no such file or directory: .../dir`, while the
  # quoted form runs. Verified in both directions before this test was written.
  #
  # The option is not hypothetical: it is what `emulate sh`/`emulate ksh` set,
  # so any future code path that emulates another shell before sourcing this
  # file gets the split behaviour. Quoting makes the line correct under both.
  run zsh -f -i -c "
    setopt shwordsplit
    unset MACOS
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export WORKSTATION=1
    export HAS_DEVTOOLS=1
    export _OVERRIDE_KEYCHAIN_BIN='${_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  _calls="$(wc -l < "${_dir}/calls" 2>/dev/null || printf '0')"
  rm -rf "${_base}"
  [ "$(printf '%s' "${_calls}" | tr -d ' ')" = "1" ]
}

@test "5_general.zsh unsets _keychain after sourcing, does not leak" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  run zsh -f -i -c "
    unset MACOS
    export LINUX=1; export UBUNTU=1; export NOBLE=1; export WORKSTATION=1
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_keychain:-unset}\"
  " < /dev/null
  rm -rf "${_tmp_dir}"
  [ "$(printf '%s\n' "$output" | tail -1)" = "unset" ]
}

# ── 5_general.zsh collapsed keychain key list ────────────────────────────────
#
# Seven per-host arms (RATNA/LAPTOP/STUDIO/RECEPTION/OFFICE/HOMES on macOS,
# WORKSTATION||CRUNCHER vs. everything else on Linux) collapsed to a
# capability test plus one shared key list. All six mac arms loaded the same
# four keys (id_rsa, home, github, gitlab); the Linux split was just "a known
# dev profile or not", which HAS_DEVTOOLS now expresses directly against
# config/profiles.sh's table (today: only linux_workstation/wsl2_workstation
# -- i.e. WORKSTATION/CRUNCHER -- carry it). These tests assert on the calls
# file's actual content (the recorded `--eval --ignore-missing <keys>` line), not just a
# count, because "keychain wasn't invoked" and "keychain was invoked with the
# right keys" are different claims.

@test "5_general.zsh keychain loads the github and fleet keys in one call on a mac profile" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  # _OVERRIDE_HOMEBREW_PREFIX_ARM is pointed at this same fixture dir (which
  # trivially exists) rather than left at its real /opt/homebrew default --
  # this test is about the KEY LIST, not the binary path, but the -d branch
  # still has to succeed for `_keychain` to be assigned at all. Relying on
  # the real prefix would make this test pass here and on any ubuntu-latest
  # runner (which has real /usr/local) for the wrong reason -- see the
  # header comment above the binary-path tests further down.
  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${_tmp_dir}'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(cat "${_tmp_dir}/calls" 2>/dev/null)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "--eval --ignore-missing github id_rsa" ]
}

@test "5_general.zsh keychain loads the github and fleet keys in one call on a Linux dev profile" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  # HAS_DEVTOOLS is what a real workstation/cruncher host has already had set
  # by config/profiles.zsh before this file sources -- set directly here,
  # matching how the rbenv tests above set HAS_DEVTOOLS=1 directly rather
  # than driving the full profile-resolution boot sequence.
  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    export LINUX=1; export UBUNTU=1; export NOBLE=1
    export HAS_DEVTOOLS=1
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    export _OVERRIDE_RBENV_BINARY='/nonexistent/rbenv'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(cat "${_tmp_dir}/calls" 2>/dev/null)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "--eval --ignore-missing github id_rsa" ]
}

@test "5_general.zsh keychain loads only the fleet key on a Linux non-dev host" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    export LINUX=1; export UBUNTU=1; export NOBLE=1
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    export _OVERRIDE_RBENV_BINARY='/nonexistent/rbenv'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(cat "${_tmp_dir}/calls" 2>/dev/null)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "--eval --ignore-missing id_rsa" ]
}

# ── 5_general.zsh keychain scope (rex-restart R27) ───────────────────────────
#
# On Linux keychain's ssh-agent must not live in the first Rex pane's cgroup,
# or a rex.service restart kills it. These tests drive systemd-run only through
# _OVERRIDE_SYSTEMD_RUN_BIN and keychain through _OVERRIDE_KEYCHAIN_BIN.

_scope_stubs() { # <dir> <systemd-run mode: run|fail>
  cat > "${1}/mock_keychain" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${1}/kc_calls"
printf 'export SSH_AUTH_SOCK=/x;\n'
EOF
  if [[ "${2}" == "run" ]]; then
    cat > "${1}/mock_sysrun" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${1}/sr_calls"
while [[ "\${1}" != "--" ]]; do shift; done
shift
exec "\$@"
EOF
  else
    cat > "${1}/mock_sysrun" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${1}/sr_calls"
exit 1
EOF
  fi
  if [[ "${3:-}" == "kcfail" ]]; then
    cat > "${1}/mock_keychain" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${1}/kc_calls"
printf 'export SSH_AUTH_SOCK=/x; false;\n'
printf 'keychain-stub-error\n' >&2
exit 1
EOF
  fi
  chmod +x "${1}/mock_keychain" "${1}/mock_sysrun"
  : > "${1}/kc_calls"
  : > "${1}/sr_calls"
}

_scope_run() { # <dir> <sysrun path> [OS setup]
  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    ${3:-export LINUX=1; export UBUNTU=1; export NOBLE=1}
    export _OVERRIDE_KEYCHAIN_BIN='${1}/mock_keychain'
    export _OVERRIDE_SYSTEMD_RUN_BIN='${2}'
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${1}'
    source '${ZSHRC_D}/5_general.zsh'
    printf 'SOCK=%s\n' \"\${SSH_AUTH_SOCK:-unset}\"
  " < /dev/null
}

@test "5_general.zsh keychain runs in its own systemd scope on Linux" {
  local _d="${BATS_TEST_TMPDIR}/scope_a"
  mkdir -p "${_d}"
  _scope_stubs "${_d}" run
  _scope_run "${_d}" "${_d}/mock_sysrun"
  [ "$(cat "${_d}/sr_calls")" = "--user --scope --quiet --collect -- true
--user --scope --quiet --collect -- ${_d}/mock_keychain --eval --ignore-missing id_rsa" ]
  [ "$(wc -l < "${_d}/kc_calls" | tr -d ' ')" = "1" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "SOCK=/x" ]
}

@test "5_general.zsh keychain scope falls back to a direct call when systemd-run is absent" {
  local _d="${BATS_TEST_TMPDIR}/scope_b"
  mkdir -p "${_d}"
  _scope_stubs "${_d}" run
  _scope_run "${_d}" "/nonexistent/systemd-run"
  [ "$(wc -l < "${_d}/sr_calls" | tr -d ' ')" = "0" ]
  [ "$(cat "${_d}/kc_calls")" = "--eval --ignore-missing id_rsa" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "SOCK=/x" ]
}

@test "5_general.zsh keychain scope falls back to a direct call when the systemd-run probe fails" {
  local _d="${BATS_TEST_TMPDIR}/scope_c"
  mkdir -p "${_d}"
  _scope_stubs "${_d}" fail
  _scope_run "${_d}" "${_d}/mock_sysrun"
  [ "$(cat "${_d}/sr_calls")" = "--user --scope --quiet --collect -- true" ]
  [ "$(cat "${_d}/kc_calls")" = "--eval --ignore-missing id_rsa" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "SOCK=/x" ]
}

@test "5_general.zsh keychain scope runs keychain once and passes its stderr through when keychain fails" {
  local _d="${BATS_TEST_TMPDIR}/scope_e"
  mkdir -p "${_d}"
  _scope_stubs "${_d}" run kcfail
  _scope_run "${_d}" "${_d}/mock_sysrun"
  [ "$(wc -l < "${_d}/kc_calls" | tr -d ' ')" = "1" ]
  [ "$(wc -l < "${_d}/sr_calls" | tr -d ' ')" = "2" ]
  [[ "${output}" == *"keychain-stub-error"* ]]
  [ "$(printf '%s\n' "$output" | tail -1)" = "SOCK=/x" ]
}

@test "5_general.zsh keychain scope is never used on macOS" {
  local _d="${BATS_TEST_TMPDIR}/scope_d"
  mkdir -p "${_d}"
  _scope_stubs "${_d}" run
  _scope_run "${_d}" "${_d}/mock_sysrun" "export MACOS=1"
  [ "$(wc -l < "${_d}/sr_calls" | tr -d ' ')" = "0" ]
  [ "$(cat "${_d}/kc_calls")" = "--eval --ignore-missing github id_rsa" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "SOCK=/x" ]
}

# Regression pin for the home-1 (mac_mini) arm's `--eval any home` typo:
# keychain has no `any` flag, so it was reading "any" as a key name, and no
# such key exists. Dropped so every mac profile -- home-1 included -- loads
# the identical key list. HOMES is exported even though production no
# longer branches on it, to document which host this pins.
@test "5_general.zsh keychain loads the same keys on home-1, not 'any'" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    export MACOS=1
    export HOMES=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${_tmp_dir}'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(cat "${_tmp_dir}/calls" 2>/dev/null)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "--eval --ignore-missing github id_rsa" ]
}

# Third behaviour change, beyond the collapse and the home-1 typo drop: the
# old MACOS chain had no final `else`, so a mac whose hostname misses every
# legacy var (RATNA/LAPTOP/STUDIO/RECEPTION/OFFICE/HOMES -- i.e. a guest or a
# freshly-built mac not yet in config/profiles.sh's PROFILE_MAP) invoked
# keychain zero times. The collapsed MACOS arm has no per-host branch left to
# be absent from, so `_keychain_keys` is now assigned unconditionally and
# every such mac loads the github and fleet keys instead. Recorded rather than
# gated: gating would mean re-adding a "is this a known profile" branch,
# which is exactly the per-host testing this task collapsed away, and the
# direction (a new mac gets its keys instead of silently none) is the same
# one HAS_DEVTOOLS already takes on the Linux side. The test above ("on a
# mac profile") already exercises this exact case -- MACOS=1 with no legacy
# var set -- this one exists to name it as the change it is.
@test "5_general.zsh keychain now loads keys on an unmapped mac too (was zero before the collapse)" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${_tmp_dir}'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    export _OVERRIDE_KEYCHAIN_BIN='${_tmp_dir}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(wc -l < "${_tmp_dir}/calls" 2>/dev/null | tr -d ' ')"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "1" ]
}

# ── 5_general.zsh keychain: new keys, legacy fallback, legacy removal ────────
#
# Post-quantum ssh rollout. The stub records its args and prints an
# SSH_AUTH_SOCK export pointing at a real throwaway ssh-agent, so the sourced
# file's own `ssh-add` calls talk to that agent and never the operator's.

_kc_agent_start() { # <dir> — sets _KC_SOCK and _KC_AGENT_PID, creates <dir>/ssh
  _KC_SOCK="${1}/agent.sock"
  mkdir -p "${1}/ssh"
  _KC_AGENT_PID="$(ssh-agent -a "${_KC_SOCK}" | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')"
  [ -n "${_KC_AGENT_PID}" ]
}

_kc_stub() { # <dir> — recording stub whose eval output exports the throwaway socket
  cat > "${1}/mock_keychain" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${1}/calls"
printf 'export SSH_AUTH_SOCK=%s\n' "${_KC_SOCK}"
EOF
  chmod +x "${1}/mock_keychain"
  : > "${1}/calls"
}

_kc_genkey() { # <dir> <name> — writes <dir>/ssh/<name> and <name>.pub
  ssh-keygen -q -t ed25519 -N '' -f "${1}/ssh/${2}" -C "${2}" > /dev/null
}

_kc_source() { # <dir> <env-lines> — interactive source against the fixture
  run env -u SSH_AUTH_SOCK zsh -f -i -c "
    unset MACOS LINUX HAS_DEVTOOLS
    ${2}
    export _OVERRIDE_SSH_DIR='${1}/ssh'
    export _OVERRIDE_KEYCHAIN_BIN='${1}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    ssh-add -L 2>/dev/null | wc -l
  " < /dev/null
}

teardown() {
  # Stop only the agent this test started, by its own PID.
  if [ -n "${_KC_AGENT_PID:-}" ]; then
    kill "${_KC_AGENT_PID}" 2> /dev/null
  fi
  return 0
}

@test "5_general.zsh keychain loads new keys when present" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" github_rsa
  _kc_genkey "${_d}" fleet_rsa
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  [ "$(cat "${_d}/calls")" = "--eval --ignore-missing github_rsa fleet_rsa" ]
}

@test "5_general.zsh keychain falls back to legacy" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  [ "$(cat "${_d}/calls")" = "--eval --ignore-missing github id_rsa" ]
}

@test "5_general.zsh keychain non-devtools linux fleet only" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" fleet_rsa
  _kc_genkey "${_d}" github_rsa
  _kc_source "${_d}" "export LINUX=1"
  [ "$(cat "${_d}/calls")" = "--eval --ignore-missing fleet_rsa" ]
}

@test "5_general.zsh keychain removes a loaded legacy key" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" id_rsa
  _kc_genkey "${_d}" fleet_rsa
  _kc_genkey "${_d}" gitlab
  _kc_genkey "${_d}" github
  _kc_genkey "${_d}" home
  # id_rsa and home (fleet_rsa exists) and gitlab (always) go; github stays
  # because github_rsa does not exist.
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/id_rsa" "${_d}/ssh/gitlab" "${_d}/ssh/github" "${_d}/ssh/home" 2> /dev/null
  [ "$(SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L | wc -l | tr -d ' ')" = "4" ]
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  [ "$(printf '%s\n' "$output" | tail -1 | tr -d ' ')" = "1" ]
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L > "${_d}/remaining"
  [ "$(command grep -c ' gitlab$' "${_d}/remaining")" = "0" ]
  [ "$(command grep -c ' id_rsa$' "${_d}/remaining")" = "0" ]
  [ "$(command grep -c ' home$' "${_d}/remaining")" = "0" ]
  command grep -q ' github$' "${_d}/remaining"
}

@test "5_general.zsh keychain keeps a loaded home key when there is no fleet key" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  # id_rsa is there, as on any host without a fleet key: only fleet_rsa replaces home.
  _kc_genkey "${_d}" id_rsa
  _kc_genkey "${_d}" home
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/home" 2> /dev/null
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L > "${_d}/remaining"
  command grep -q ' home$' "${_d}/remaining"
}

@test "5_general.zsh keychain removes a loaded legacy github key once github_rsa exists" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" github
  _kc_genkey "${_d}" github_rsa
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/github" "${_d}/ssh/github_rsa" 2> /dev/null
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L > "${_d}/remaining"
  [ "$(command grep -c ' github$' "${_d}/remaining")" = "0" ]
  command grep -q ' github_rsa$' "${_d}/remaining"
}

@test "5_general.zsh keychain never removes a key it just loaded" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" fleet_rsa
  # A stale id_rsa.pub that is a copy of the new key's.
  cp "${_d}/ssh/fleet_rsa.pub" "${_d}/ssh/id_rsa.pub"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/fleet_rsa" 2> /dev/null
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L > "${_d}/remaining"
  [ "$(command grep -c ' fleet_rsa$' "${_d}/remaining")" = "1" ]
}

@test "5_general.zsh keychain keeps a legacy key whose pub copies a loaded key" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" github
  cp "${_d}/ssh/github.pub" "${_d}/ssh/gitlab.pub"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/github" 2> /dev/null
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L > "${_d}/remaining"
  [ "$(command grep -c ' github$' "${_d}/remaining")" = "1" ]
}

@test "5_general.zsh keychain silent when nothing to remove" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" id_rsa
  _kc_genkey "${_d}" fleet_rsa
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/id_rsa" 2> /dev/null
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  # Second source: the legacy key is already gone. Do not assert on the whole
  # output (a Mac with Docker Desktop prints an unrelated `compdef` error from
  # 5_general.zsh); record every ssh-add call through a PATH shim instead.
  local _real_add
  _real_add="$(command -v ssh-add)"
  mkdir -p "${_d}/shim"
  cat > "${_d}/shim/ssh-add" << EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${_d}/add_calls"
exec "${_real_add}" "\$@"
EOF
  chmod +x "${_d}/shim/ssh-add"
  : > "${_d}/add_calls"
  run env -u SSH_AUTH_SOCK zsh -f -i -c "
    unset MACOS LINUX HAS_DEVTOOLS
    export LINUX=1; export HAS_DEVTOOLS=1
    export PATH='${_d}/shim':\"\${PATH}\"
    export _OVERRIDE_SSH_DIR='${_d}/ssh'
    export _OVERRIDE_KEYCHAIN_BIN='${_d}/mock_keychain'
    source '${ZSHRC_D}/5_general.zsh'
  " < /dev/null
  [ "${status}" -eq 0 ]
  # The shim was reached (the -L probe ran), and no removal was attempted.
  command grep -qxF -- '-L' "${_d}/add_calls"
  [ "$(command grep -c -- '-d' "${_d}/add_calls")" = "0" ]
  [ "$(printf '%s\n' "${output}" | command grep -ciE 'identity removed|ssh-add|no identities|could not remove')" = "0" ]
}

@test "5_general.zsh keychain non-devtools linux keeps a loaded legacy github key" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" github
  _kc_genkey "${_d}" fleet_rsa
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add "${_d}/ssh/github" 2> /dev/null
  # No HAS_DEVTOOLS: github_rsa is neither wanted nor present, so the legacy
  # github key is the only one this host has and must stay loaded.
  _kc_source "${_d}" "export LINUX=1"
  SSH_AUTH_SOCK="${_KC_SOCK}" ssh-add -L > "${_d}/remaining"
  command grep -q ' github$' "${_d}/remaining"
}

@test "5_general.zsh keychain never loads gitlab or home" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_genkey "${_d}" gitlab
  _kc_genkey "${_d}" home
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  [ "$(command grep -c gitlab "${_d}/calls")" = "0" ]
  [ "$(command grep -cw home "${_d}/calls")" = "0" ]
}

@test "5_general.zsh keychain single call" {
  local _d="${BATS_TEST_TMPDIR}/kc"
  mkdir -p "${_d}"
  _kc_agent_start "${_d}"
  _kc_stub "${_d}"
  _kc_source "${_d}" "export LINUX=1; export HAS_DEVTOOLS=1"
  [ "$(wc -l < "${_d}/calls" | tr -d ' ')" = "1" ]
}

# ── 5_general.zsh keychain binary path resolution ────────────────────────────
# The binary-path selection used to test RATNA (Intel) vs. everything else
# (ARM) by hostname. Collapsed to the same _OVERRIDE_HOMEBREW_PREFIX_ARM /
# _OVERRIDE_HOMEBREW_PREFIX_INTEL seams 6_path.zsh's gnubin resolution and
# this file's own CHRUBY_LOC/FZF_BASE section already use -- reused rather
# than a third seam. The real /opt/homebrew exists on this dev machine (with
# a real keychain binary at /opt/homebrew/bin/keychain), so these tests never
# let production fall through to the hardcoded default -- _OVERRIDE_KEYCHAIN_BIN
# is left unset and the prefix seams are pointed at fixture directories that
# themselves contain the mock at bin/keychain, so the constructed path is
# provably inside the fixture rather than the real Homebrew prefix.

@test "5_general.zsh keychain binary resolves via the ARM prefix by default" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/arm/bin"
  _keychain_mock "${_tmp_dir}"
  cp "${_tmp_dir}/mock_keychain" "${_tmp_dir}/arm/bin/keychain"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    unset _OVERRIDE_KEYCHAIN_BIN
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${_tmp_dir}/arm'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(cat "${_tmp_dir}/calls" 2>/dev/null)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "--eval --ignore-missing github id_rsa" ]
}

@test "5_general.zsh keychain binary resolves via the Intel prefix when only that exists" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/intel/bin"
  _keychain_mock "${_tmp_dir}"
  cp "${_tmp_dir}/mock_keychain" "${_tmp_dir}/intel/bin/keychain"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    unset _OVERRIDE_KEYCHAIN_BIN
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='/nonexistent/homebrew-arm'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='${_tmp_dir}/intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
  " < /dev/null
  local _calls
  _calls="$(cat "${_tmp_dir}/calls" 2>/dev/null)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "--eval --ignore-missing github id_rsa" ]
}

@test "5_general.zsh keychain makes no call when neither homebrew prefix is present" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  _keychain_mock "${_tmp_dir}"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    unset _OVERRIDE_KEYCHAIN_BIN
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='/nonexistent/homebrew-arm'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${_keychain:-unset}\"
  " < /dev/null
  local _calls _keychain_var
  _calls="$(wc -l < "${_tmp_dir}/calls" 2>/dev/null | tr -d ' ')"
  _keychain_var="$(printf '%s\n' "$output" | tail -1)"
  rm -rf "${_tmp_dir}"
  [ "${_calls}" = "0" ]
  [ "${_keychain_var}" = "unset" ]
}

# _OVERRIDE_HOMEBREW_PREFIX_ARM/_INTEL used to have two meanings in this
# file: an existence probe with a hardcoded-literal output (CHRUBY_LOC,
# FZF_BASE) and a path prefix an output was actually built from (the
# keychain binary). A test setting the seam once could not have told those
# apart -- it would pass for the keychain path (genuinely derived) and ALSO
# pass for CHRUBY_LOC/FZF_BASE (hardcoded, but the hardcoded literal happened
# to start with the real default prefix), because none of them asserted that
# the *fixture's own path* showed up in the result. This test points one
# seam at one fixture and checks all three consumers embed it, which is the
# check that discriminates a derived path from a coincidentally-matching
# hardcoded one.
@test "5_general.zsh derives CHRUBY_LOC, FZF_BASE, and the keychain binary from the same prefix seam" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/bin"
  _keychain_mock "${_tmp_dir}"
  cp "${_tmp_dir}/mock_keychain" "${_tmp_dir}/bin/keychain"

  run zsh -f -i -c "
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA
    unset -m 'HAS_*'
    unset CHRUBY_LOC FZF_BASE _OVERRIDE_KEYCHAIN_BIN
    export MACOS=1
    export _OVERRIDE_HOMEBREW_PREFIX_ARM='${_tmp_dir}'
    export _OVERRIDE_HOMEBREW_PREFIX_INTEL='/nonexistent/homebrew-intel'
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${CHRUBY_LOC:-unset}\"
    printf '%s\n' \"\${FZF_BASE:-unset}\"
  " < /dev/null
  local _calls
  _calls="$(wc -l < "${_tmp_dir}/calls" 2>/dev/null | tr -d ' ')"
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | sed -n '1p')" = "${_tmp_dir}/opt/chruby/share/" ]
  [ "$(printf '%s\n' "$output" | sed -n '2p')" = "${_tmp_dir}/bin/fzf" ]
  [ "${_calls}" = "1" ]
}

# ── shared identity table (config/profiles.zsh) ──────────────────────────────
# .zprofile and 1_init.zsh each used to carry their own hand-maintained
# hostname list, and both had drifted from config/profiles.sh and from each
# other. These three regressions were live on master and are pinned here
# rather than left to profiles.bats, because profiles.bats only exercises
# config/profiles.zsh directly -- it can't see whether .zprofile / 1_init.zsh
# actually wire it in. Isolation mirrors tests/zshrc.d/profiles.bats'
# _profiles_snapshot: both the eight legacy vars and the HAS_* set must be
# unset before sourcing, because this session's own login shell exports
# STUDIO=1 (and, once wired, its own HAS_* set) which would otherwise mask a
# regression by supplying the expected value ambiently.

@test "1_init.zsh alone sets OFFICE for hostname office" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:\${PATH}\"
    export MOCK_UNAME_S=Darwin
    export MOCK_HOSTNAME_OUTPUT=office
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA PROFILE
    unset -m 'HAS_*'
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null
    printf '%s\n' \"\${OFFICE:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

# MOCK_CALLS_FILE is set explicitly (not left to the mocks' own
# ${MOCK_CALLS_FILE:-/tmp/mock_calls} fallback): HOMES triggers .zprofile's
# own `[[ -n ${HOMES} ]] ... export PATH="/opt/homebrew/bin:$PATH"` branch,
# which on a machine with a real Homebrew pyenv installed shadows the mock
# pyenv for `eval "$(pyenv init --path)"` -- the real `pyenv rehash` that
# follows then resolves tests/mocks/xargs (still on PATH, after
# /opt/homebrew/bin) for a real xargs call, and that mock hard-codes
# "${MOCK_CALLS_FILE}" with no ':-' fallback.
@test ".zprofile alone sets HOMES for hostname home-1" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:/usr/bin:/bin:/usr/sbin:/sbin\"
    export MOCK_CALLS_FILE=\"${BATS_TEST_TMPDIR}/mock_calls_homes\"
    export MOCK_HOSTNAME_OUTPUT=home-1
    unset LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA PROFILE
    unset -m 'HAS_*'
    source '${REPO_ROOT}/.zprofile' 2>/dev/null
    printf '%s\n' \"\${HOMES:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

# CRUNCHER isn't in .zprofile's LAPTOP/STUDIO/RECEPTION/OFFICE/HOMES branch,
# so this host never shadows the mock pyenv with a real one the way HOMES
# and STUDIO do below -- MOCK_CALLS_FILE isn't load-bearing here. Set
# explicitly anyway, to a fixture path rather than the mocks' shared
# ${MOCK_CALLS_FILE:-/tmp/mock_calls} fallback: leaving it to the fallback
# would write to a cross-user /tmp file for no reason and make this test
# gratuitously inconsistent with its three siblings.
@test ".zprofile alone sets CRUNCHER for hostname cruncher" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:/usr/bin:/bin:/usr/sbin:/sbin\"
    export MOCK_CALLS_FILE=\"${BATS_TEST_TMPDIR}/mock_calls_cruncher\"
    export MOCK_HOSTNAME_OUTPUT=cruncher
    unset LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA PROFILE
    unset -m 'HAS_*'
    source '${REPO_ROOT}/.zprofile' 2>/dev/null
    printf '%s\n' \"\${CRUNCHER:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

# The real login+interactive sequence: .zprofile runs first, then 1_init.zsh,
# in one process. This is the export-not-readonly property config/profiles.zsh
# documents at its own top -- a readonly reassignment on the second pass makes
# that second `source` return 126 (caught here by `|| exit 1`) rather than
# merely producing a wrong value, so this is checked for absence-of-error as
# well as consistency. The first-pass values are asserted explicitly, not just
# compared for consistency across the two sources: an unset first pass and a
# genuinely-consistent-but-wrong pass would otherwise look identical to this
# test, and only the explicit check fails on its own terms.
#
# PATH is a hermetic minimal set, not the mocks-prepended-to-inherited-PATH
# pattern used elsewhere in this file -- but that alone does NOT keep
# .zprofile off the real pyenv. STUDIO triggers .zprofile's own
# `[[ -n ${STUDIO} ]] ... export PATH="/opt/homebrew/bin:$PATH"` branch,
# which on a machine with a real Homebrew pyenv installed puts it ahead of
# the mock regardless of what PATH this test sets -- measured, `command -v
# pyenv` resolves /opt/homebrew/bin/pyenv here, same as the HOMES test
# above. The real `pyenv rehash` that follows then reaches
# tests/mocks/xargs (still on PATH) for a real xargs call, and that mock
# hard-codes "${MOCK_CALLS_FILE}" with no ':-' fallback -- MOCK_CALLS_FILE
# below is what actually keeps this test from crashing, not the PATH.
@test ".zprofile then 1_init.zsh in one process does not error and stays consistent" {
  run zsh -c "
    export PATH=\"${REPO_ROOT}/tests/mocks:/usr/bin:/bin:/usr/sbin:/sbin\"
    export MOCK_CALLS_FILE=\"${BATS_TEST_TMPDIR}/mock_calls_sequence\"
    export MOCK_UNAME_S=Darwin
    export MOCK_HOSTNAME_OUTPUT=studio
    unset MACOS LINUX LAPTOP STUDIO RECEPTION OFFICE HOMES WORKSTATION CRUNCHER RATNA PROFILE
    unset -m 'HAS_*'
    source '${REPO_ROOT}/.zprofile' 2>/dev/null || exit 1
    first_studio=\"\${STUDIO:-unset}\"
    first_profile=\"\${PROFILE:-unset}\"
    if [[ \"\${first_profile}\" != \"mac_workstation\" ]]; then
      printf 'first-pass PROFILE wrong: got %s want mac_workstation\n' \"\${first_profile}\" >&2
      exit 1
    fi
    if [[ \"\${first_studio}\" != \"1\" ]]; then
      printf 'first-pass STUDIO wrong: got %s want 1\n' \"\${first_studio}\" >&2
      exit 1
    fi
    source '${ZSHRC_D}/1_init.zsh' 2>/dev/null || exit 1
    if [[ \"\${STUDIO:-unset}\" != \"\${first_studio}\" ]]; then
      printf 'STUDIO changed across sequence\n' >&2
      exit 1
    fi
    if [[ \"\${PROFILE:-unset}\" != \"\${first_profile}\" ]]; then
      printf 'PROFILE changed across sequence\n' >&2
      exit 1
    fi
    printf '%s\n' \"\${STUDIO:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

# ── production actor: a real login shell, not the source builtin ────────────
# All four tests above use `source '${REPO_ROOT}/.zprofile'` -- the one actor
# where zsh sets $0 (FUNCTION_ARGZERO covers the source builtin and
# functions; zsh's own startup reader does not). This test drives .zprofile
# the way setup_env.sh actually installs it and a real terminal actually
# invokes it: symlinked into $HOME, read by zsh's internal startup reader via
# a real login shell (`-l`), with cwd deliberately NOT the repo root -- the
# one condition a `${0:A:h}`-based resolution needs in order to fail, and the
# one condition none of the tests above can ever produce.
#
# PATH is real /usr/bin:/bin, not tests/mocks -- `hostname -s` resolves the
# actual machine hostname, which is why the assertion is "PROFILE got set to
# something" rather than a specific profile name: an unmapped hostname
# (PROFILE=unknown) is a correct, non-empty result and must not read as a
# failure here. What this test can tell apart is "the resolution ran at all"
# versus "it silently produced nothing", which is exactly what the ${0:A:h}
# bug did from any cwd but the repo root.
@test "a real login shell resolves PROFILE with cwd outside the repo" {
  local _fixture
  _fixture="$(mktemp -d)"
  ln -s "${REPO_ROOT}/.zprofile" "${_fixture}/.zprofile"

  run bash -c "
    cd / &&
    env -i HOME='${_fixture}' ZDOTDIR='${_fixture}' TERM=dumb PATH='${_SYS_PATH}' \
      zsh -l -c 'printf \"%s\n\" \"\${PROFILE:-unset}\"'
  "
  rm -rf "${_fixture}"
  [ "$status" -eq 0 ]
  [ "$output" != "unset" ]
}

# ── 6_path.zsh brew rustup shim dir ──────────────────────────────────────────
# _OVERRIDE_RUSTUP_BIN is a test seam, same convention as _OVERRIDE_GNUBIN_ARM
# above: the real prefix exists on any machine with brew's rustup, so a test
# against it would pass whether or not the code reads the seam at all.
#
# Why this exists: brew's rustup formula ships ONLY `rustup` in its main bin
# dir -- cargo, rustc, rustfmt and rust-analyzer live in
# $(brew --prefix rustup)/bin, which its own caveat tells you to add to PATH.
# On claude the toolchain installed correctly (rustup default set, `rustup
# which cargo` resolving) and cargo was still unreachable by every actor,
# because ~/.cargo/bin -- the only cargo path this file knew about -- is never
# created by that formula. Measured 2026-09-12.

@test "6_path.zsh adds the brew rustup shim dir to PATH when present" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/rustup-bin"

  run zsh -c "
    export LINUX=1
    export _OVERRIDE_RUSTUP_BIN='${_tmp_dir}/rustup-bin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)${_tmp_dir}/rustup-bin]}\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_tmp_dir}/rustup-bin" ]
}

@test "6_path.zsh omits the rustup shim dir when it does not exist" {
  run zsh -c "
    export LINUX=1
    export _OVERRIDE_RUSTUP_BIN='/nonexistent/rustup-bin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${path[(r)/nonexistent/rustup-bin]}\"
  "
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "6_path.zsh rustup shim entry is deduped across repeated sourcing" {
  local _tmp_dir
  _tmp_dir="$(mktemp -d)"
  mkdir -p "${_tmp_dir}/rustup-bin"

  run zsh -c "
    export LINUX=1
    export _OVERRIDE_RUSTUP_BIN='${_tmp_dir}/rustup-bin'
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    source '${ZSHRC_D}/6_path.zsh' 2>/dev/null
    printf '%s\n' \"\${#path[(R)${_tmp_dir}/rustup-bin]}\"
    printf 'count=%s\n' \"\$(printf '%s\n' \$path | grep -c \"^${_tmp_dir}/rustup-bin\$\")\"
  "
  rm -rf "${_tmp_dir}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"count=1"* ]]
}

# ── Google Cloud credentials are per-command (security audit F3) ──────────────
# ~/.google_creds used to be sourced at shell start, so every child process
# inherited its exports. with-gcloud-creds loads it for one command only.
# /bin/sh, not sh: 2_functions.zsh defines an sh() ssh helper.

_gcreds_fixture() {
  mkdir -p "${BATS_TEST_TMPDIR}/gchome"
  printf 'export GCREDS_FIXTURE_EXPORTED=fixture-exported\nGCREDS_FIXTURE_PLAIN=fixture-plain\n' \
    > "${BATS_TEST_TMPDIR}/gchome/.google_creds"
}

@test "5_general.zsh does not load ~/.google_creds into the shell" {
  _gcreds_fixture
  run env HOME="${BATS_TEST_TMPDIR}/gchome" zsh -c "
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${GCREDS_FIXTURE_EXPORTED:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "unset" ]
}

@test "with-gcloud-creds gives one command the credentials and leaves the shell clean" {
  _gcreds_fixture
  run env HOME="${BATS_TEST_TMPDIR}/gchome" zsh -c "
    source '${ZSHRC_D}/2_functions.zsh' 2>/dev/null
    with-gcloud-creds /bin/sh -c 'printf \"%s %s\n\" \"\$GCREDS_FIXTURE_EXPORTED\" \"\$GCREDS_FIXTURE_PLAIN\"'
    printf 'after=%s\n' \"\${GCREDS_FIXTURE_EXPORTED:-unset}\"
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"fixture-exported fixture-plain"* ]]
  [[ "$output" == *"after=unset"* ]]
}

@test "with-gcloud-creds fails without running the command when the file is missing" {
  mkdir -p "${BATS_TEST_TMPDIR}/emptyhome"
  run env HOME="${BATS_TEST_TMPDIR}/emptyhome" zsh -c "
    source '${ZSHRC_D}/2_functions.zsh' 2>/dev/null
    with-gcloud-creds touch '${BATS_TEST_TMPDIR}/ran'
  "
  [ "$status" -eq 1 ]
  [[ "$output" == *".google_creds not found"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
}

@test "with-gcloud-creds with no command prints usage and fails" {
  _gcreds_fixture
  run env HOME="${BATS_TEST_TMPDIR}/gchome" zsh -c "
    source '${ZSHRC_D}/2_functions.zsh' 2>/dev/null
    with-gcloud-creds
  "
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: with-gcloud-creds"* ]]
}

# ── 7_final.zsh: pyenv shims under an inherited environment ─────────────────
# A tmux window running `zsh -ic` inherits PYENV_VERSION=ansible and
# VIRTUAL_ENV from the tmux server but starts from a bare system PATH, and it
# is not a login shell, so .zprofile's `pyenv init --path` never runs. The
# activation guard sees version-name already `ansible` and skips, so before
# the fix no shims reached PATH and python3 resolved whatever came next
# (Linuxbrew's, without the venv's packages). The stub `activate` exits 1,
# as the real one did when tried under that inherited environment.

_pyenv_shim_stubs() {
  _STUB_DIR="${BATS_TEST_TMPDIR}/stubs"
  mkdir -p "${_STUB_DIR}" "${HOME}/.pyenv/versions/ansible"
  cat > "${_STUB_DIR}/pyenv" <<'STUB'
#!/bin/sh
case "$1" in
  virtualenv-init) exit 0 ;;
  version-name) printf '%s\n' "${PYENV_VERSION:-system}" ;;
  activate) printf 'activate\n' >> "${HOME}/pyenv-calls"; exit 1 ;;
esac
STUB
  printf '#!/bin/sh\nexit 0\n' > "${_STUB_DIR}/starship"
  chmod +x "${_STUB_DIR}/pyenv" "${_STUB_DIR}/starship"
}

_run_7_final() {
  # $1: PYENV_VERSION to inherit ('' for unset); $2: times to source the file.
  run env -u LINUX -u MACOS PYENV_VERSION="$1" WORKSTATION=1 \
    PATH="${_STUB_DIR}:${_SYS_PATH}" zsh -fc "
    [[ -z \${PYENV_VERSION} ]] && unset PYENV_VERSION
    quiet_which() { command -v \"\$1\" >/dev/null 2>&1; }
    for _i in {1..$2}; do source '${ZSHRC_D}/7_final.zsh'; done
    print -l -- \$path
  "
}

@test "7_final.zsh: inherited PYENV_VERSION=ansible still puts pyenv shims on PATH" {
  _pyenv_shim_stubs
  _run_7_final ansible 1
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "${HOME}/.pyenv/shims" ]
  [ ! -e "${HOME}/pyenv-calls" ]
}

@test "7_final.zsh: shims precede /usr/bin when activation runs and fails" {
  _pyenv_shim_stubs
  _run_7_final '' 1
  [ "$status" -eq 0 ]
  [ "$(cat "${HOME}/pyenv-calls")" = "activate" ]
  local _shims=-1 _usr=-1 _i
  for _i in "${!lines[@]}"; do
    [ "${lines[_i]}" = "${HOME}/.pyenv/shims" ] && _shims=${_i}
    [ "${lines[_i]}" = "/usr/bin" ] && _usr=${_i}
  done
  [ "${_shims}" -ge 0 ]
  [ "${_shims}" -lt "${_usr}" ]
}

@test "7_final.zsh: sourcing twice leaves exactly one shims entry" {
  _pyenv_shim_stubs
  _run_7_final ansible 2
  [ "$status" -eq 0 ]
  run grep -cxF "${HOME}/.pyenv/shims" <<< "${output}"
  [ "$output" = "1" ]
}

@test "7_final.zsh: no pyenv on PATH adds no shims entry" {
  _pyenv_shim_stubs
  rm "${_STUB_DIR}/pyenv"
  _run_7_final ansible 1
  [ "$status" -eq 0 ]
  [[ "$output" != *"/.pyenv/shims"* ]]
}

# ── oh-my-zsh git plugin in agent shells ─────────────────────────────────────
# The git plugin defines about 200 aliases (gp is git push; gwip commits with
# hooks skipped). ai-config's branch guard reads command words, so an alias
# would carry a push or a hook bypass past it. Claude Code sets CLAUDECODE=1 in
# agent shells; the operator's own terminal keeps the plugin.

_omz_plugins() {
  # $1: platform var (MACOS or UBUNTU); $2: CLAUDECODE value, or "unset"
  printf 'print -r -- "PLUGINS:${plugins[*]}"\n' > "${HOME}/.oh-my-zsh/oh-my-zsh.sh"
  local _cc=(-u CLAUDECODE)
  [[ "$2" == unset ]] || _cc=("CLAUDECODE=$2")
  run env -u MACOS -u UBUNTU "${_cc[@]}" "$1=1" HOME="${HOME}" \
    zsh -f -c "source '${ZSHRC_D}/3_oh_my_zsh.zsh' 2>/dev/null; true"
  line="$(printf '%s\n' "${output}" | grep '^PLUGINS:')"
  [ -n "${line}" ]
}

_has_word() { [[ " ${1#PLUGINS:} " == *" $2 "* ]]; }
_lacks_word() { ! _has_word "$@"; }

@test "3_oh_my_zsh: agent shell on Ubuntu loads no git plugin, keeps git-prompt" {
  _omz_plugins UBUNTU 1
  _lacks_word "${line}" git
  _has_word "${line}" git-prompt
  _has_word "${line}" ubuntu
}

@test "3_oh_my_zsh: agent shell on macOS loads no git plugin, keeps git-prompt" {
  _omz_plugins MACOS 1
  _lacks_word "${line}" git
  _has_word "${line}" git-prompt
  _has_word "${line}" macos
}

@test "3_oh_my_zsh: operator shell keeps the git plugin on both platforms" {
  _omz_plugins UBUNTU unset
  _has_word "${line}" git
  _omz_plugins MACOS unset
  _has_word "${line}" git
}

@test "3_oh_my_zsh: any non-empty CLAUDECODE drops the git plugin (fails closed)" {
  _omz_plugins UBUNTU 0
  _lacks_word "${line}" git
  _has_word "${line}" git-prompt
}

@test "3_oh_my_zsh: empty CLAUDECODE keeps the git plugin" {
  _omz_plugins UBUNTU ""
  _has_word "${line}" git
}

# ── 5_general.zsh MATH_PROOFS_WORKER_URL ─────────────────────────────────────
# math-proofs' scripts/worker_client.py defaults to http://127.0.0.1:8082, which
# is wrong everywhere but workstation. The default is the fully qualified name:
# a bare "workstation" goes through whatever search domain the current network
# hands out, so off-LAN it could resolve to a stranger's host; the FQDN has no
# public record and fails closed there (measured 2026-12-10).

@test "5_general.zsh exports MATH_PROOFS_WORKER_URL as the workstation worker when unset" {
  run zsh -c "
    unset MATH_PROOFS_WORKER_URL
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${MATH_PROOFS_WORKER_URL:-unset}\"
    zsh -c 'printf \"%s\n\" \"\${MATH_PROOFS_WORKER_URL:-not-exported}\"'
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -2 | head -1)" = "http://workstation.home.conecrazy.ca:8082" ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "http://workstation.home.conecrazy.ca:8082" ]
}

@test "5_general.zsh keeps an operator-set MATH_PROOFS_WORKER_URL" {
  run zsh -c "
    export MATH_PROOFS_WORKER_URL=http://127.0.0.1:9999
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${MATH_PROOFS_WORKER_URL}\"
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "http://127.0.0.1:9999" ]
}

@test "5_general.zsh replaces an empty MATH_PROOFS_WORKER_URL with the default" {
  # ${VAR:-default}, not ${VAR-default}: an empty URL can only break the client,
  # so empty is treated as unset rather than honoured.
  run zsh -c "
    export MATH_PROOFS_WORKER_URL=
    source '${ZSHRC_D}/5_general.zsh' 2>/dev/null
    printf '%s\n' \"\${MATH_PROOFS_WORKER_URL}\"
  "
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -1)" = "http://workstation.home.conecrazy.ca:8082" ]
}

@test "MATH_PROOFS_WORKER_URL is never named under .github/" {
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    git -C "${REPO_ROOT}" grep -n -e MATH_PROOFS_WORKER_URL -- .github
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}
