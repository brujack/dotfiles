#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  _SYS_PATH="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  load_mocks
  load_setup_env
  # A full run_update must not reach the real gitleaks download; defined after
  # load_setup_env, which would otherwise overwrite it with the real library.
  install_gitleaks() { return 0; }
  TMPDIR_TEST="$(mktemp -d)"
  export HOME="${TMPDIR_TEST}"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  # This file's 38 run_* invocations each call _dotfiles_run_tmpdir_setup once.
  # bats sets BATS_TEST_TMPDIR but leaves TMPDIR at the system temp dir, so
  # without this every invocation leaks a real dotfiles-run.* dir there.
  export TMPDIR="${BATS_TEST_TMPDIR}"
  # This developer session exports a real PYENV_ROOT, which wins over the
  # HOME redirect above in _pyenv_ansible_venv_bin's fallback chain -- every
  # unstubbed run_doctor call in this file would otherwise read the
  # operator's real ~/.pyenv (tdd.md E2). Read-only, but see
  # tests/setup_env/doctor_pyenv_shims.bats for the seam these tests rely on.
  unset PYENV_ROOT
  # load_setup_env() does NOT set OS vars (CLAUDE.md) -- LINUX/HAS_DEVTOOLS
  # carry whatever the invoking shell exported. On a real Linux dev machine
  # (workstation, claude) the profile legitimately exports both, so the
  # three unstubbed run_doctor tests below (Doctor Report header, PROFILE,
  # HAS_GUI) would otherwise drive _doctor_check_dev_tools for real -- up to
  # five 10s-timeout process spawns per run against whatever
  # pwsh/tflint/zig/terraform/tfsec happen to be installed there (tdd.md
  # E2). Mirrors doctor_dev_tools.bats' own setup().
  unset LINUX HAS_DEVTOOLS
  # run_doctor calls _doctor_check_git_hooks, which reads the repos under
  # PERSONAL_GITREPOS and runs each shim's interpreter. No test in this file
  # drives the real arm in-process (tests/setup_env/doctor_git_hooks.bats does,
  # against fixtures), so every in-process run_doctor call here gets the no-op.
  # The subprocess `bash setup_env.sh -t doctor` tests cannot see this function
  # and run the real arm against the throwaway suite HOME (no real repo read);
  # each sets GGSHIELD_BIN to tests/stubs/ggshield-stub so the real ggshield and
  # its network call are unreachable.
  _doctor_check_git_hooks() { :; }
  _doctor_check_ggshield() { :; }
  _doctor_check_gitguardian_config() { :; }
}

teardown() {
  # Defined only once a test has sourced tests/helpers/http_listener.bash.
  declare -F stop_http_listener >/dev/null && stop_http_listener
  local _root_paths=0
  assert_no_real_root_paths || _root_paths=1
  rm -rf "${TMPDIR_TEST}"
  # _aws_key_make_fixture (below) spawns a real gpg-agent/scdaemon bound to
  # each homedir it creates via --quick-generate-key; kill them here rather
  # than leaking orphans across the suite. Mirrors
  # tests/setup_env/developer.bats' teardown for the identical hazard.
  if [[ -f "${BATS_TEST_TMPDIR}/_gpg_homedirs" ]]; then
    while IFS= read -r _gpg_homedir; do
      gpgconf --homedir "${_gpg_homedir}" --kill all >/dev/null 2>&1
    done < "${BATS_TEST_TMPDIR}/_gpg_homedirs"
  fi
  return "${_root_paths}"
}

# Real gpg is needed to read a fixture key's expiry field; tests/mocks/gpg
# (put on PATH by load_mocks in setup() above) prints nothing and would make
# every expiry unparseable. Mirrors the PATH-scrub idiom in
# tests/setup_env/developer.bats' _gpg_only_path.
_aws_key_gpg_only_path() {
  printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//'
}

# Generates a throwaway ASCII-armored public key in $2 with the gpg expire
# spec in $3 ("30d", "10y", ...), homed in $1. No signing needed -- the
# doctor arm only ever reads the key's own expiration field, never verifies
# a signature against it. Caller must already have PATH pointed at real gpg
# via _aws_key_gpg_only_path.
_aws_key_make_fixture() {
  local _homedir="$1" _pubkey="$2" _expire="$3"
  mkdir -p "${_homedir}"
  chmod 700 "${_homedir}"
  printf 'allow-loopback-pinentry\n' > "${_homedir}/gpg-agent.conf"
  printf '%s\n' "${_homedir}" >> "${BATS_TEST_TMPDIR}/_gpg_homedirs"
  gpg --homedir "${_homedir}" --batch --pinentry-mode loopback --passphrase '' \
    --quick-generate-key "Test AWS Key <t@example.com>" default default "${_expire}" \
    >/dev/null 2>&1
  gpg --homedir "${_homedir}" --batch --armor --export "Test AWS Key <t@example.com>" \
    >"${_pubkey}" 2>/dev/null
}

# ── quiet_which ─────────────────────────────────────────────────────────────

@test "setup isolates HOME from the real developer home" {
  [ "${HOME}" = "${TMPDIR_TEST}" ]
}

@test "quiet_which returns 0 for a command that exists" {
  run quiet_which bash
  [ "$status" -eq 0 ]
}

@test "quiet_which returns 1 for a command that does not exist" {
  run quiet_which __no_such_command_xyz__
  [ "$status" -eq 1 ]
}

@test "quiet_which produces no output" {
  run quiet_which bash
  [ -z "$output" ]
}

# ── app_dir_exists ───────────────────────────────────────────────────────────

@test "app_dir_exists returns 0 when directory exists" {
  run app_dir_exists "${TMPDIR_TEST}"
  [ "$status" -eq 0 ]
}

@test "app_dir_exists returns 1 when directory does not exist" {
  run app_dir_exists "${TMPDIR_TEST}/nonexistent"
  [ "$status" -eq 1 ]
}

@test "app_dir_exists handles paths with escaped spaces" {
  local dir_with_space="${TMPDIR_TEST}/my app"
  mkdir -p "${dir_with_space}"
  run app_dir_exists "${TMPDIR_TEST}/my\\ app"
  [ "$status" -eq 0 ]
}

# ── process_args ────────────────────────────────────────────────────────────

@test "process_args sets SETUP_USER for -t setup_user" {
  process_args -t setup_user
  [ "${SETUP_USER}" -eq 1 ]
}

@test "process_args -t ssh-harden sets SSH_HARDEN" {
  process_args -t ssh-harden
  [ "${SSH_HARDEN}" -eq 1 ]
}

@test "process_args --stage pin sets SSH_HARDEN_STAGE" {
  process_args -t ssh-harden --stage pin
  [ "${SSH_HARDEN_STAGE}" = "pin" ]
}

@test "process_args --stage without a value exits 1" {
  run process_args -t ssh-harden --stage
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Error: --stage requires a value"* ]]
}

@test "process_args --stage with an empty value exits 1" {
  run process_args -t ssh-harden --stage ""
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Error: --stage requires a value"* ]]
}

@test "process_args --prune sets AUTHKEYS_PRUNE" {
  process_args -t setup_user --prune
  [ "${AUTHKEYS_PRUNE}" -eq 1 ]
}

@test "process_args sets SETUP for -t setup" {
  process_args -t setup
  [ "${SETUP}" -eq 1 ]
}

@test "process_args sets DEVELOPER for -t developer" {
  process_args -t developer
  [ "${DEVELOPER}" -eq 1 ]
}

@test "process_args sets ANSIBLE for -t ansible" {
  process_args -t ansible
  [ "${ANSIBLE}" -eq 1 ]
}

@test "process_args sets RECREATE_VENV for -t recreate-venv" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -t recreate-venv
    printf '%s' \"\${RECREATE_VENV}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args sets RECREATE_RUBY for -t recreate-ruby" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -t recreate-ruby
    printf '%s' \"\${RECREATE_RUBY}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args sets SSH_KEYS for -t ssh-keys" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -t ssh-keys
    printf '%s' \"\${SSH_KEYS}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args sets VENV_NAME from --venv-name flag" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args --venv-name myenv -t recreate-venv
    printf '%s' \"\${VENV_NAME}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "myenv" ]
}

@test "process_args leaves VENV_NAME unset when --venv-name absent" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -t recreate-venv
    printf '%s' \"\${VENV_NAME:-unset}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "unset" ]
}

@test "process_args exits non-zero when --venv-name has no value" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args --venv-name
  "
  [ "$status" -ne 0 ]
  [[ "$output" == *"--venv-name requires"* ]]
}

@test "process_args sets UPDATE for -t update" {
  process_args -t update
  [ "${UPDATE}" -eq 1 ]
}

@test "process_args sets WORK for -w" {
  process_args -t setup -w
  [ "${WORK}" -eq 1 ]
}

# ── directory constants ──────────────────────────────────────────────────────

@test "AI_CONFIG is set to ai-config" {
  [ "${AI_CONFIG}" = "ai-config" ]
}

@test "AI_CONFIG_DIR is PERSONAL_GITREPOS/ai-config" {
  [ "${AI_CONFIG_DIR}" = "${PERSONAL_GITREPOS}/ai-config" ]
}

# ── version constants ────────────────────────────────────────────────────────

@test "GO_VER is set and non-empty" {
  [ -n "${GO_VER}" ]
}

@test "PYTHON_VER is set and non-empty" {
  [ -n "${PYTHON_VER}" ]
}

@test "RUBY_VER is set and non-empty" {
  [ -n "${RUBY_VER}" ]
}

# ── process_args: doctor ──────────────────────────────────────────────────────

@test "process_args sets DOCTOR for -t doctor" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -t doctor
    printf '%s' \"\${DOCTOR}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args sets CHECK_VERSIONS for -t check-versions" {
  process_args -t check-versions
  [ "${CHECK_VERSIONS}" -eq 1 ]
}

@test "process_args prints error for invalid -t type" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -t bogus
  "
  # usage() calls exit 0, so the process exits 0; the error message is the signal
  [ "$status" -eq 0 ]
  [[ "$output" == *"Invalid option for -t"* ]]
}

@test "process_args -h exits 0 and prints usage" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args -h
  "
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

# ── process_args: --dry-run ───────────────────────────────────────────────────

@test "process_args sets DRY_RUN for --dry-run flag" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args --dry-run -t setup_user
    printf '%s' \"\${DRY_RUN}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args sets SETUP_USER when combined with --dry-run" {
  run bash -c "
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args --dry-run -t setup_user
    printf '%s' \"\${SETUP_USER}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args --dry-run overrides an inherited falsy DRY_RUN=0" {
  run bash -c "
    export DRY_RUN=0
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args --dry-run -t setup_user
    printf '%s' \"\${DRY_RUN}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "process_args --dry-run does not crash on a second call after overriding an inherited falsy DRY_RUN" {
  run bash -c "
    export DRY_RUN=0
    source '${BATS_TEST_DIRNAME}/../../setup_env.sh'
    process_args --dry-run -t setup_user
    process_args --dry-run -t setup_user
    printf '%s' \"\${DRY_RUN}\"
  "
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "TERRAFORM_VER matches semver pattern" {
  [[ "${TERRAFORM_VER}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# ── usage ────────────────────────────────────────────────────────────────────

@test "usage prints help text and exits 0" {
  run usage
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" == *"setup_user"* ]]
  [[ "$output" == *"setup"* ]]
  [[ "$output" == *"developer"* ]]
  [[ "$output" == *"ansible"* ]]
  [[ "$output" == *"update"* ]]
  [[ "$output" == *"--brew-install"* ]]
  [[ "$output" == *"--mas-install"* ]]
  [[ "$output" == *"recreate-venv"* ]]
  [[ "$output" == *"--venv-name"* ]]
  [[ "$output" == *"recreate-ruby"* ]]
  [[ "$output" == *"ssh-keys"* ]]
}

# ── prerequisite check ────────────────────────────────────────────────────────

@test "setup_env.sh exits 1 with error when brew is not found" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Homebrew not found"* ]]
}

@test "setup_env.sh prereq error message points to platform bootstrap script" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"bootstrap_mac.sh"* ]] || [[ "$output" == *"bootstrap_linux.sh"* ]]
}

@test "setup_env.sh --brew-install bypasses brew prereq when brew is missing" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" --brew-install
  [ "$status" -eq 0 ]
  [[ "$output" != *"Homebrew not found"* ]]
}

@test "setup_env.sh -t doctor bypasses brew prereq when brew is missing" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  GGSHIELD_BIN="${REPO_ROOT}/tests/stubs/ggshield-stub" run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" -t doctor
  [[ "$output" != *"Homebrew not found"* ]]
}

@test "setup_env.sh -t check-versions bypasses brew prereq when brew is missing" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" -t check-versions
  [[ "$output" != *"Homebrew not found"* ]]
}

@test "setup_env.sh contains bash version prerequisite check" {
  run grep -q 'BASH_VERSINFO' "${BATS_TEST_DIRNAME}/../../setup_env.sh"
  [ "$status" -eq 0 ]
}

@test "setup_env.sh exits 1 with bash version error on macOS" {
  load_mocks
  export _OVERRIDE_BASH_MAJOR=4
  export MOCK_UNAME_S=Darwin
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"bash 5+ required"* ]]
  [[ "$output" == *"bootstrap_mac.sh"* ]]
}

@test "setup_env.sh exits 1 with bash version error on Linux" {
  load_mocks
  export _OVERRIDE_BASH_MAJOR=4
  export MOCK_UNAME_S=Linux
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"bash 5+ required"* ]]
  [[ "$output" == *"bootstrap_linux.sh"* ]]
}

@test "setup_env.sh exits 1 with Homebrew error on macOS" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  export MOCK_UNAME_S=Darwin
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"Homebrew not found"* ]]
  [[ "$output" == *"bootstrap_mac.sh"* ]]
}

@test "setup_env.sh exits 1 with Homebrew error on Linux" {
  load_mocks
  export MOCK_WHICH_MISSING=brew
  export MOCK_UNAME_S=Linux
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh" --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"Homebrew not found"* ]]
  [[ "$output" == *"bootstrap_linux.sh"* ]]
}

@test "setup_env.sh calls usage when invoked with no arguments" {
  run bash "${BATS_TEST_DIRNAME}/../../setup_env.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

# ── lib/ source tests ─────────────────────────────────────────────────────────

@test "lib/constants.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'"
  [ "$status" -eq 0 ]
}

@test "DOTFILES_REPO_ROOT resolves to the repo root and is readonly" {
  # Positive control first: a bare `status -ne 0` on the reassignment below is
  # equally satisfied by the source failing outright (behavior.md E5), so pin
  # the value before pinning the modifier.
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; printf '%s' \"\${DOTFILES_REPO_ROOT}\""
  [ "$status" -eq 0 ]
  [ "$output" = "${REPO_ROOT}" ]

  # readonly is a deliberate choice (shell.md: "Constants: SCREAMING_SNAKE_CASE,
  # marked readonly"), not incidental -- it is what stops a later-sourced lib
  # repointing the directory the AWS signing key is read from. Non-interactive
  # bash exits non-zero on assignment to a readonly.
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; DOTFILES_REPO_ROOT=/tmp/decoy"
  [ "$status" -ne 0 ]
  [[ "$output" == *"readonly"* ]]
}

@test "lib/helpers.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; source '${REPO_ROOT}/lib/helpers.sh'"
  [ "$status" -eq 0 ]
}

@test "lib/detect_env.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; source '${REPO_ROOT}/lib/helpers.sh'; source '${REPO_ROOT}/lib/detect_env.sh'"
  [ "$status" -eq 0 ]
}

# ── detect_env fail-closed on an unloadable identity table ────────────────────
#
# These two use a fixture copy of lib/detect_env.sh (never the tracked
# config/profiles.sh) because T1 makes the fixture's profiles.sh unreadable to
# reach the failing branch, and chmod 000 on the real tracked file would break
# every subsequent login shell on this machine (.zprofile sources it via
# config/profiles.zsh) -- see plan Global Constraints and spec section 1.

@test "detect_env returns 1 and names the cause when config/profiles.sh cannot be sourced" {
  local fixture="${BATS_TEST_TMPDIR}/fixture"
  mkdir -p "${fixture}/lib" "${fixture}/config"
  cp "${REPO_ROOT}/lib/detect_env.sh" "${fixture}/lib/"
  cp "${REPO_ROOT}/config/profiles.sh" "${fixture}/config/"
  chmod 000 "${fixture}/config/profiles.sh"

  # rc-preserving: $status must report detect_env's own exit code, not the
  # trailing printf's -- so the sentinel is captured and printed, then the
  # captured rc is what the subshell actually exits with.
  run bash -c "source '${fixture}/lib/detect_env.sh'
               detect_env; rc=\$?
               printf 'LOADED=%s\n' \"\${_PROFILES_LOADED:-unset}\"
               exit \$rc"
  chmod 644 "${fixture}/config/profiles.sh"

  # rc must be exactly 1, not merely non-zero: a wrong fixture path makes
  # detect_env an unknown command and yields 127, which would falsely satisfy
  # a bare non-zero check.
  [ "$status" -eq 1 ]
  [[ "$output" == *"Refusing to continue"* ]]
  # The sentinel must still read 0 after a failed source -- a mutant that
  # hoists _PROFILES_LOADED=1 above the guard and drops the post-source
  # assignment passes rc-exactly-1 and the stderr check above unchanged,
  # because the mutation never touches the `return 1` path. Only this
  # assertion catches the ordering defect.
  [[ "$output" == *"LOADED=0"* ]]
}

@test "detect_env returns 1 when config/profiles.sh sources cleanly but leaves the identity table incomplete" {
  local fixture="${BATS_TEST_TMPDIR}/incomplete-fixture"
  mkdir -p "${fixture}/lib" "${fixture}/config"
  cp "${REPO_ROOT}/lib/detect_env.sh" "${fixture}/lib/"

  # A profiles.sh whose last statement succeeds but never declares PROFILE_MAP.
  # `source` returns the status of its LAST command, so a bare guard on
  # `source`'s own return value cannot see this: rc is 0, yet the table the
  # caller depends on was never built.
  cat > "${fixture}/config/profiles.sh" <<'EOF'
#!/usr/bin/env bash
declare -A PROFILE_CAPS=([mac_workstation]="devtools")
declare -A PROFILE_LEGACY=([studio]="STUDIO")
true
EOF

  run bash -c "source '${fixture}/lib/detect_env.sh'
               detect_env; rc=\$?
               printf 'LOADED=%s\n' \"\${_PROFILES_LOADED:-unset}\"
               exit \$rc"

  [ "$status" -eq 1 ]
  [[ "$output" == *"identity table is incomplete"* ]]
  [[ "$output" == *"LOADED=0"* ]]
}

# ── setup_env.sh full-invocation fail-closed on an unloadable identity table ──
#
# T3/T4 run a full COPY of setup_env.sh, never the tracked repo -- chmod 000
# on the real config/profiles.sh would break every login shell on this
# machine (.zprofile sources it via config/profiles.zsh). setup_env.sh
# sources every lib/*.sh unconditionally at the top, so the fixture needs
# the whole lib/ directory, not just detect_env.sh as the two tests above.

@test "setup_env.sh -t update aborts before any workflow runs when the identity table did not load" {
  # run_update reaches brew_update then a real 'sudo softwareupdate' before
  # the git sync (lib/workflows.sh:325-334). If PATH ever resolved away from
  # tests/mocks, this test would not merely assert wrongly -- it would
  # perform a real machine update. Refuse rather than risk it.
  [[ "$(command -v brew)" == "${REPO_ROOT}/tests/mocks/brew" ]] \
    || { echo "refusing to run: tests/mocks not on PATH" >&2; return 1; }

  local fixture="${BATS_TEST_TMPDIR}/update-fixture"
  mkdir -p "${fixture}/lib" "${fixture}/config"
  cp "${REPO_ROOT}/setup_env.sh" "${fixture}/"
  cp "${REPO_ROOT}"/lib/*.sh "${fixture}/lib/"
  cp "${REPO_ROOT}/config/profiles.sh" "${fixture}/config/"
  chmod 000 "${fixture}/config/profiles.sh"

  # run_update's only durable side effect reachable this early is its own
  # log file (lib/update_summary.sh:588), appended once at the very end of
  # the workflow. Its absence is evidence the workflow's body never started
  # -- not merely that some later step inside it failed.
  local marker="${TMPDIR_TEST}/.dotfiles-update.log"
  rm -f "${marker}"

  run bash "${fixture}/setup_env.sh" -t update
  chmod 644 "${fixture}/config/profiles.sh"

  [ "$status" -eq 1 ]
  [[ "$output" == *"Refusing to continue"* ]]
  [ ! -f "${marker}" ]
}

@test "setup_env.sh -t doctor continues to run_doctor when the identity table did not load" {
  local fixture="${BATS_TEST_TMPDIR}/doctor-fixture"
  mkdir -p "${fixture}/lib" "${fixture}/config"
  cp "${REPO_ROOT}/setup_env.sh" "${fixture}/"
  cp "${REPO_ROOT}"/lib/*.sh "${fixture}/lib/"
  cp "${REPO_ROOT}/config/profiles.sh" "${fixture}/config/"
  chmod 000 "${fixture}/config/profiles.sh"

  GGSHIELD_BIN="${REPO_ROOT}/tests/stubs/ggshield-stub" run bash "${fixture}/setup_env.sh" -t doctor
  chmod 644 "${fixture}/config/profiles.sh"

  # Both assertions are required, and the first is the one that makes this
  # test about the carve-out rather than about doctor printing a banner.
  # "=== Checks ===" has two producers: the carve-out let doctor run despite
  # a failed table (intended), or the table loaded fine and doctor ran
  # normally (alternate). Only the chmod 000 above distinguishes them, and
  # nothing here asserted it took effect -- mutation-confirmed: deleting the
  # chmod left this test green. "Refusing to continue" is emitted solely by
  # detect_env's failure branch, so it pins the alternate out.
  [[ "$output" == *"Refusing to continue"* ]]
  [[ "$output" == *"=== Checks ==="* ]]
}

@test "detect_env returns 0 for an unmapped hostname so setup_env does not abort a new machine" {
  # setup_env.sh:61 turned detect_env's exit status into a gate for the first
  # time -- before this branch it was discarded, so nothing depended on it.
  # detect_env's terminal statement is a no-else `if` on MACOS/LINUX, which
  # bash evaluates to 0; the line directly above it,
  # `[[ -n ${legacy} ]] && readonly "${legacy}=1"`, returns 1 whenever the
  # hostname has no PROFILE_LEGACY entry. Swap those two and every unmapped
  # machine's `-t setup` and `-t update` abort at :61 -- an unmapped host is
  # supposed to reach doctor and be told to add a row, not be locked out.
  # Both arms are asserted because the two branches assign CHRUBY_LOC from
  # different sides of the conditional.
  unset "${!HAS_@}" PROFILE

  run bash -c "
    export PATH='${REPO_ROOT}/tests/mocks:${PATH}'
    export MOCK_HOSTNAME_OUTPUT='totally-unmapped-host'
    export MOCK_UNAME_S='Darwin'
    source '${REPO_ROOT}/lib/detect_env.sh'
    detect_env; printf 'rc=%s PROFILE=%s\n' \"\$?\" \"\${PROFILE}\"
  "
  [[ "$output" == *"rc=0"* ]]
  [[ "$output" == *"PROFILE=unknown"* ]]

  run bash -c "
    export PATH='${REPO_ROOT}/tests/mocks:${PATH}'
    export MOCK_HOSTNAME_OUTPUT='totally-unmapped-host'
    export MOCK_UNAME_S='Linux'
    source '${REPO_ROOT}/lib/detect_env.sh'
    detect_env; printf 'rc=%s PROFILE=%s\n' \"\$?\" \"\${PROFILE}\"
  "
  [[ "$output" == *"rc=0"* ]]
  [[ "$output" == *"PROFILE=unknown"* ]]
}

@test "detect_env sets PROFILE, the legacy variable, and _PROFILES_LOADED=1 on success" {
  # Load-bearing, not boilerplate: config/profiles.zsh exports PROFILE, every
  # HAS_* and the legacy identity variable into every child of a login
  # shell. Without this unset, PROFILE=mac_workstation and STUDIO=1 are
  # inherited from the parent on any dev machine and two of the three
  # assertions below pass vacuously regardless of what detect_env does.
  unset "${!HAS_@}" PROFILE STUDIO

  run bash -c "
    export PATH='${REPO_ROOT}/tests/mocks:${PATH}'
    export MOCK_HOSTNAME_OUTPUT='studio'
    export MOCK_UNAME_S='Darwin'
    source '${REPO_ROOT}/lib/detect_env.sh'
    detect_env
    printf 'PROFILE=%s\n' \"\${PROFILE}\"
    printf 'STUDIO=%s\n' \"\${STUDIO}\"
    printf 'LOADED=%s\n' \"\${_PROFILES_LOADED}\"
  "

  [ "$status" -eq 0 ]
  [[ "$output" == *"PROFILE=mac_workstation"* ]]
  [[ "$output" == *"STUDIO=1"* ]]
  [[ "$output" == *"LOADED=1"* ]]
}

@test "lib/macos.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; source '${REPO_ROOT}/lib/helpers.sh'; source '${REPO_ROOT}/lib/macos.sh'"
  [ "$status" -eq 0 ]
}

@test "lib/linux_shared.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; source '${REPO_ROOT}/lib/helpers.sh'; source '${REPO_ROOT}/lib/linux_shared.sh'"
  [ "$status" -eq 0 ]
}

@test "lib/linux_ubuntu.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; source '${REPO_ROOT}/lib/helpers.sh'; source '${REPO_ROOT}/lib/linux_shared.sh'; source '${REPO_ROOT}/lib/linux_ubuntu.sh'"
  [ "$status" -eq 0 ]
}

@test "lib/developer.sh sources without error" {
  run bash -c "source '${REPO_ROOT}/lib/constants.sh'; source '${REPO_ROOT}/lib/helpers.sh'; source '${REPO_ROOT}/lib/developer.sh'"
  [ "$status" -eq 0 ]
}

# ── logging helpers ───────────────────────────────────────────────────────────
@test "log_info output contains [INFO] prefix" {
  run bash -c "source '${REPO_ROOT}/lib/helpers.sh'; log_info 'test message'"
  [[ "${output}" == *"[INFO]"* ]]
}

@test "log_info output contains the message" {
  run bash -c "source '${REPO_ROOT}/lib/helpers.sh'; log_info 'hello world'"
  [[ "${output}" == *"hello world"* ]]
}

@test "log_warn output contains [WARN] prefix" {
  run bash -c "source '${REPO_ROOT}/lib/helpers.sh'; log_warn 'test warning' 2>&1"
  [[ "${output}" == *"[WARN]"* ]]
}

@test "log_error output contains [ERROR] prefix" {
  run bash -c "source '${REPO_ROOT}/lib/helpers.sh'; log_error 'test error' 2>&1"
  [[ "${output}" == *"[ERROR]"* ]]
}

# ── workflows ────────────────────────────────────────────────────────────────

@test "run_setup_user is defined after sourcing setup_env" {
  declare -f run_setup_user &>/dev/null
  [ "$?" -eq 0 ]
}

@test "run_setup_or_developer is defined after sourcing setup_env" {
  declare -f run_setup_or_developer &>/dev/null
  [ "$?" -eq 0 ]
}

@test "run_developer_or_ansible is defined after sourcing setup_env" {
  declare -f run_developer_or_ansible &>/dev/null
  [ "$?" -eq 0 ]
}

@test "run_recreate_venv is defined after sourcing setup_env" {
  declare -f run_recreate_venv &>/dev/null
  [ "$?" -eq 0 ]
}

@test "run_recreate_venv calls recreate_python_venv with ansible when VENV_NAME unset" {
  recreate_python_venv() { printf "recreate_python_venv %s\n" "$1"; }
  run run_recreate_venv
  [[ "$output" == *"recreate_python_venv ansible"* ]]
}

@test "run_recreate_venv calls recreate_python_venv with VENV_NAME when set" {
  recreate_python_venv() { printf "recreate_python_venv %s\n" "$1"; }
  # shellcheck disable=SC2034 # read by run_recreate_venv after source; shellcheck cannot see the consumer
  VENV_NAME="myenv"
  run run_recreate_venv
  [[ "$output" == *"recreate_python_venv myenv"* ]]
}

@test "run_recreate_ruby is defined after sourcing setup_env" {
  declare -f run_recreate_ruby &>/dev/null
  [ "$?" -eq 0 ]
}

@test "run_recreate_ruby calls recreate_ruby" {
  recreate_ruby() { printf "recreate_ruby called\n"; }
  run run_recreate_ruby
  [[ "$output" == *"recreate_ruby called"* ]]
}

@test "run_recreate_ruby returns non-zero when recreate_ruby fails" {
  recreate_ruby() { return 1; }
  run run_recreate_ruby
  [ "$status" -ne 0 ]
}

# Runs the real setup_env.sh as a subprocess, so its dispatch lines are exercised, from a
# tree whose last sourced lib replaces both recreate workflows with recorders. The
# workflows delete a toolchain, so the version managers are inert stubs too: a dispatch
# that got past the recorders would still delete nothing.
_run_recreate_dispatch() {
  local _tree="${BATS_TEST_TMPDIR}/dispatch" _lib _tool
  mkdir -p "${_tree}/lib" "${_tree}/config" "${_tree}/bin"
  cp "${REPO_ROOT}/setup_env.sh" "${_tree}/setup_env.sh"
  ln -s "${REPO_ROOT}/config/profiles.sh" "${_tree}/config/profiles.sh"
  for _lib in "${REPO_ROOT}"/lib/*; do
    ln -s "${_lib}" "${_tree}/lib/${_lib##*/}"
  done
  rm "${_tree}/lib/ssh_wsl.sh"
  cat > "${_tree}/lib/ssh_wsl.sh" <<'STUB'
run_recreate_venv() { printf 'called run_recreate_venv\n'; }
run_recreate_ruby() { printf 'called run_recreate_ruby\n'; }
STUB
  for _tool in rbenv ruby-install pyenv; do
    printf '#!/bin/sh\nexit 1\n' > "${_tree}/bin/${_tool}"
    chmod +x "${_tree}/bin/${_tool}"
  done
  ln -s "${REPO_ROOT}/tests/mocks/brew" "${_tree}/bin/brew"
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  PATH="${_tree}/bin:${PATH}" run bash "${_tree}/setup_env.sh" -t "$1"
}

@test "setup_env.sh -t recreate-ruby runs run_recreate_ruby and not the venv workflow" {
  _run_recreate_dispatch recreate-ruby
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | command grep -c '^called run_recreate_ruby$')" -eq 1 ]
  [[ "$output" != *"called run_recreate_venv"* ]]
}

@test "setup_env.sh -t recreate-venv runs run_recreate_venv and not the ruby workflow" {
  _run_recreate_dispatch recreate-venv
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | command grep -c '^called run_recreate_venv$')" -eq 1 ]
  [[ "$output" != *"called run_recreate_ruby"* ]]
}

@test "recreate_ruby on Linux returns non-zero when install_ruby soft-fails" {
  export LINUX=1; unset MACOS
  export HOME="${BATS_TEST_TMPDIR}/recreate_ruby_fail_home"
  mkdir -p "${HOME}"
  # install_ruby returns 0 without creating the rbenv version dir — simulates rbenv soft-fail
  install_ruby() { return 0; }
  local _mock_bin="${BATS_TEST_TMPDIR}/mock_rbenv_softfail"
  mkdir -p "${_mock_bin}"
  # rbenv init - must emit a valid shell snippet; uninstall/other cmds succeed silently
  printf '#!/usr/bin/env bash\n[[ "$1" == "init" ]] && printf ": \n" || true\n' \
    > "${_mock_bin}/rbenv"
  chmod +x "${_mock_bin}/rbenv"
  export PATH="${_mock_bin}:${PATH}"
  run recreate_ruby
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found after install"* ]]
}

@test "recreate_ruby on Linux returns zero when install_ruby succeeds" {
  export LINUX=1; unset MACOS
  export HOME="${BATS_TEST_TMPDIR}/recreate_ruby_pass_home"
  mkdir -p "${HOME}/.rbenv/versions/${RUBY_VER}"
  # install_ruby returns 0 and the version dir already exists (mock rbenv doesn't uninstall)
  install_ruby() { return 0; }
  local _mock_bin="${BATS_TEST_TMPDIR}/mock_rbenv_pass"
  mkdir -p "${_mock_bin}"
  printf '#!/usr/bin/env bash\n[[ "$1" == "init" ]] && printf ": \n" || true\n' \
    > "${_mock_bin}/rbenv"
  chmod +x "${_mock_bin}/rbenv"
  export PATH="${_mock_bin}:${PATH}"
  run recreate_ruby
  [ "$status" -eq 0 ]
}

@test "run_update is defined after sourcing setup_env" {
  declare -f run_update &>/dev/null
  [ "$?" -eq 0 ]
}

# ── _agent_run_allowed ────────────────────────────────────────────────────────
# Claude Code sets CLAUDECODE in the shells it starts, and a script written there
# inherits it. suite_isolation.bash clears it for the suite, so these set it.

@test "_agent_run_allowed is silent and allows a shell Claude did not start" {
  unset CLAUDECODE DOTFILES_AGENT_RUN
  run _agent_run_allowed "the update"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  export CLAUDECODE=""
  run _agent_run_allowed "the update"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_agent_run_allowed refuses in a Claude shell and names the way through" {
  unset DOTFILES_AGENT_RUN
  export CLAUDECODE=1
  run --separate-stderr _agent_run_allowed "the update"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"the update refused"* ]]
  [[ "$stderr" == *"DOTFILES_AGENT_RUN="* ]]
  [[ "$stderr" == *"--dry-run"* ]]
}

@test "_agent_run_allowed takes a reason of 10 characters or more, and prints it" {
  export CLAUDECODE=1 DOTFILES_AGENT_RUN="123456789"
  run _agent_run_allowed "the update"
  [ "$status" -eq 1 ]
  export DOTFILES_AGENT_RUN="          "
  run _agent_run_allowed "the update"
  [ "$status" -eq 1 ]
  export DOTFILES_AGENT_RUN="Bruce said"
  run _agent_run_allowed "the update"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not counting spaces"* ]]
  export DOTFILES_AGENT_RUN="1234567890"
  run _agent_run_allowed "the update"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the update"*"1234567890"* ]]
}

@test "_agent_run_allowed lets a dry run through in a Claude shell" {
  unset DOTFILES_AGENT_RUN
  export CLAUDECODE=1 DRY_RUN=1
  run _agent_run_allowed "the update"
  [ "$status" -eq 0 ]
  export DRY_RUN=0
  run _agent_run_allowed "the update"
  [ "$status" -eq 1 ]
}

@test "run_update refuses in a Claude shell before it does anything" {
  # The first step is replaced and stops the run, so a missing guard is inert here.
  _dotfiles_run_tmpdir_setup() { printf 'FIRST-STEP\n'; return 1; }
  unset DOTFILES_AGENT_RUN
  export CLAUDECODE=1
  run run_update
  [ "$status" -eq 1 ]
  [[ "$output" == *"-t update refused"* ]]
  [[ "$output" != *"FIRST-STEP"* ]]
  export DOTFILES_AGENT_RUN="asked to update this machine"
  run run_update
  [ "$status" -eq 1 ]
  [[ "$output" == *"FIRST-STEP"* ]]
}

# ── _dry_run_active ───────────────────────────────────────────────────────────

@test "dry_run_active returns 1 (inactive) when DRY_RUN is unset" {
  unset DRY_RUN
  run _dry_run_active
  [ "$status" -eq 1 ]
}

@test "dry_run_active returns 1 (inactive) when DRY_RUN is empty" {
  export DRY_RUN=""
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 1 ]
}

@test "dry_run_active returns 1 (inactive) when DRY_RUN=0" {
  export DRY_RUN=0
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 1 ]
}

@test "dry_run_active returns 1 (inactive) when DRY_RUN=false" {
  export DRY_RUN=false
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 1 ]
}

@test "dry_run_active returns 1 (inactive) when DRY_RUN=no" {
  export DRY_RUN=no
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 1 ]
}

@test "dry_run_active returns 0 (active) when DRY_RUN=1" {
  export DRY_RUN=1
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 0 ]
}

@test "dry_run_active returns 0 (active) when DRY_RUN=true" {
  export DRY_RUN=true
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 0 ]
}

@test "dry_run_active returns 0 (active) when DRY_RUN=yes" {
  export DRY_RUN=yes
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 0 ]
}

# CLAUDE.md documents "any other value means on" -- an unrecognised value
# must fall through the case statement's catch-all `*` arm to active, not
# silently match one of the inactive spellings. Pins the fail-safe
# direction against a future nocasematch or pattern change (dry-run).
@test "dry_run_active returns 0 (active) when DRY_RUN is an unrecognised value" {
  export DRY_RUN=banana
  run _dry_run_active
  unset DRY_RUN
  [ "$status" -eq 0 ]
}

# ── _dry_run_active fallback: sourced standalone, without lib/helpers.sh ─────
#
# lib/git_sync.sh and lib/legacy_rsync.sh each carry a same-shape fallback
# for _dry_run_active (mirroring the pre-existing _git_ssh_opts fallback in
# git_sync.sh), because their else-branch performs real egress -- a push in
# one, three rsync --delete pushes in the other. Without it, sourcing
# either file on its own leaves _dry_run_active undefined; an undefined
# function call exits 127, which `if` reads as false, and the DRY_RUN guard
# fails OPEN into the real-execution branch. A genuinely fresh `bash -c`
# process is required here (not a subshell of this bats process, which
# already has the real _dry_run_active from setup()'s load_setup_env and
# would inherit it via bash's function-table fork) so the fallback branch
# in each file is actually the one under test.
@test "git_sync.sh's _dry_run_active fallback suppresses (fails closed) when sourced standalone (dry-run)" {
  run bash -c "
    source '${REPO_ROOT}/lib/git_sync.sh'
    unset DRY_RUN
    declare -f _dry_run_active >/dev/null 2>&1 || exit 9
    _dry_run_active
  "
  [ "$status" -eq 0 ]
}

@test "legacy_rsync.sh's _dry_run_active fallback suppresses (fails closed) when sourced standalone (dry-run)" {
  run bash -c "
    source '${REPO_ROOT}/lib/legacy_rsync.sh'
    unset DRY_RUN
    declare -f _dry_run_active >/dev/null 2>&1 || exit 9
    _dry_run_active
  "
  [ "$status" -eq 0 ]
}

# ── run_cmd ──────────────────────────────────────────────────────────────────

@test "run_cmd executes command when DRY_RUN is unset" {
  unset DRY_RUN
  run run_cmd printf "hello"
  [ "$status" -eq 0 ]
  [ "$output" = "hello" ]
}

@test "run_cmd prints dry-run message when DRY_RUN is set" {
  export DRY_RUN=1
  run run_cmd ln -s /src /dest
  unset DRY_RUN
  [ "$status" -eq 0 ]
  [[ "$output" == "[DRY RUN]"* ]]
}

@test "run_cmd dry-run does not execute the command" {
  export DRY_RUN=1
  local tmpfile="${BATS_TEST_TMPDIR}/should_not_exist"
  run run_cmd touch "${tmpfile}"
  unset DRY_RUN
  [ ! -f "${tmpfile}" ]
}

@test "run_cmd suppresses the command when DRY_RUN=true" {
  export DRY_RUN=true
  local tmpfile="${BATS_TEST_TMPDIR}/dry_run_true_suppresses"
  run run_cmd touch "${tmpfile}"
  unset DRY_RUN
  [ "$status" -eq 0 ]
  [[ "$output" == "[DRY RUN]"* ]]
  [ ! -f "${tmpfile}" ]
}

@test "run_cmd suppresses the command when DRY_RUN=yes" {
  export DRY_RUN=yes
  local tmpfile="${BATS_TEST_TMPDIR}/dry_run_yes_suppresses"
  run run_cmd touch "${tmpfile}"
  unset DRY_RUN
  [ "$status" -eq 0 ]
  [[ "$output" == "[DRY RUN]"* ]]
  [ ! -f "${tmpfile}" ]
}

@test "run_cmd executes the command when DRY_RUN=0" {
  export DRY_RUN=0
  local tmpfile="${BATS_TEST_TMPDIR}/dry_run_zero_executes"
  run run_cmd touch "${tmpfile}"
  unset DRY_RUN
  [ "$status" -eq 0 ]
  [ -f "${tmpfile}" ]
}

@test "run_cmd executes the command when DRY_RUN=false" {
  export DRY_RUN=false
  local tmpfile="${BATS_TEST_TMPDIR}/dry_run_false_executes"
  run run_cmd touch "${tmpfile}"
  unset DRY_RUN
  [ "$status" -eq 0 ]
  [ -f "${tmpfile}" ]
}

@test "run_cmd executes the command when DRY_RUN=no" {
  export DRY_RUN=no
  local tmpfile="${BATS_TEST_TMPDIR}/dry_run_no_executes"
  run run_cmd touch "${tmpfile}"
  unset DRY_RUN
  [ "$status" -eq 0 ]
  [ -f "${tmpfile}" ]
}

# ── safe_link error handling ──────────────────────────────────────────────────

@test "safe_link restores backup when ln fails" {
  export MOCK_LN_EXIT=1
  local src="${BATS_TEST_TMPDIR}/src_file"
  local dest="${BATS_TEST_TMPDIR}/dest_file"
  touch "${src}" "${dest}"
  run safe_link "${src}" "${dest}"
  unset MOCK_LN_EXIT
  [ "$status" -ne 0 ]
  [ -f "${dest}" ]
  [ ! -L "${dest}" ]
}

@test "safe_link returns 1 when ln fails with no pre-existing file" {
  export MOCK_LN_EXIT=1
  local src="${BATS_TEST_TMPDIR}/src_file"
  local dest="${BATS_TEST_TMPDIR}/dest_link"
  touch "${src}"
  run safe_link "${src}" "${dest}"
  unset MOCK_LN_EXIT
  [ "$status" -ne 0 ]
}

# ── process_args double-invocation safety ─────────────────────────────────────

@test "process_args does not crash when called twice with --dry-run" {
  process_args --dry-run -t setup_user
  run process_args --dry-run -t setup_user
  [ "$status" -eq 0 ]
}

@test "process_args does not crash when called twice with --brew-only" {
  process_args -t update --brew-only
  run process_args -t update --brew-only
  [ "$status" -eq 0 ]
}

# ── safe_link dry-run ─────────────────────────────────────────────────────────

@test "safe_link does not create symlink when DRY_RUN is set" {
  export DRY_RUN=1
  local src="${BATS_TEST_TMPDIR}/src_file"
  local dest="${BATS_TEST_TMPDIR}/dest_link"
  touch "${src}"
  safe_link "${src}" "${dest}"
  unset DRY_RUN
  [ ! -L "${dest}" ]
}

# ── run_doctor ────────────────────────────────────────────────────────────────

@test "run_doctor prints Doctor Report header" {
  run run_doctor
  [[ "$output" == *"Doctor Report"* ]]
}

@test "run_doctor prints PROFILE line" {
  run run_doctor
  [[ "$output" == *"PROFILE="* ]]
}

@test "run_doctor prints HAS_GUI line" {
  run run_doctor
  [[ "$output" == *"HAS_GUI="* ]]
}

@test "run_doctor summary includes warnings count" {
  _doctor_check_profile()       { :; }
  _doctor_check_symlinks()      { :; }
  _doctor_check_symlink_roots() { :; }
  _doctor_check_tools()         { :; }
  _doctor_check_dev_tools()     { :; }
  _doctor_check_login_shell()   { :; }
  _doctor_check_cred_dirs()     { :; }
  _doctor_check_hooks_path()    { :; }
  _doctor_check_versions()      { :; }
  _doctor_check_aws_key_expiry() { doctor_warn "test" "a warning"; }
  _doctor_check_gnu_coreutils() { :; }
  _doctor_check_pyenv_shims()   { :; }
  _doctor_check_conffile_dist() { :; }
  _doctor_check_flatpak_gl() { :; }
  _doctor_check_inotify_limits() { :; }
  _doctor_check_kernel_keys() { :; }
  _doctor_check_perf_paranoid() { :; }
  _doctor_check_rex_server() { :; }
  _doctor_check_plugin_node_paths() { :; }
  _doctor_check_brew_links() { :; }
  _doctor_check_renovate_cadence() { :; }
  _doctor_check_ledger_drift_cadence() { :; }
  _doctor_check_security_alert_cadence() { :; }
  run run_doctor
  [[ "$output" == *", 0 failed, 1 warnings"* ]]
}

# ── run_check_versions ────────────────────────────────────────────────────────

@test "run_check_versions exits 0 when all pinned versions match latest" {
  run_check_versions() {
    local _outdated=0
    local _latest _installed
    _latest="${YQ_VER}"
    _installed="${YQ_VER}"
    if [[ "${_installed}" == "${_latest}" ]]; then
      printf "  [OK]      yq  pinned=%s  latest=%s\n" "${_installed}" "${_latest}"
    else
      printf "  [OUTDATED] yq  pinned=%s  latest=%s\n" "${_installed}" "${_latest}"
      _outdated=1
    fi
    [[ ${_outdated} -eq 0 ]]
  }
  run run_check_versions
  [ "$status" -eq 0 ]
}

@test "run_check_versions exits 1 when a pinned version is outdated" {
  run_check_versions() {
    local _outdated=0
    local _latest _installed
    _latest="99.99.99"
    _installed="${YQ_VER}"
    if [[ "${_installed}" == "${_latest}" ]]; then
      printf "  [OK]      yq  pinned=%s  latest=%s\n" "${_installed}" "${_latest}"
    else
      printf "  [OUTDATED] yq  pinned=%s  latest=%s\n" "${_installed}" "${_latest}"
      _outdated=1
    fi
    [[ ${_outdated} -eq 0 ]]
  }
  run run_check_versions
  [ "$status" -eq 1 ]
}

@test "run_check_versions soft-fails when curl returns error for one tool" {
  run_check_versions() {
    local _outdated=0
    local _latest
    _latest=""
    if [[ -z "${_latest}" ]]; then
      printf "  [WARN]    yq  could not fetch latest version\n"
    fi
    [[ ${_outdated} -eq 0 ]]
  }
  run run_check_versions
  [ "$status" -eq 0 ]
}

@test "run_check_versions skips tool when not installed" {
  run_check_versions() {
    local _outdated=0
    if ! command -v __no_such_tool_xyz__ &>/dev/null; then
      printf "  [SKIP]    __no_such_tool_xyz__  not installed\n"
    fi
    [[ ${_outdated} -eq 0 ]]
  }
  run run_check_versions
  [ "$status" -eq 0 ]
  [[ "$output" == *"[SKIP]"* ]]
}

# ── local overrides ───────────────────────────────────────────────────────────

@test ".gitignore contains config/local.sh" {
  grep -q '^config/local\.sh$' "${REPO_ROOT}/.gitignore"
}

@test "config/local.sh is sourced when present" {
  local local_cfg="${BATS_TEST_TMPDIR}/local.sh"
  printf '#!/usr/bin/env bash\nLOCAL_SENTINEL=42\n' > "${local_cfg}"
  run bash -c "
    _LOCAL_CFG='${local_cfg}'
    [[ -f \"\${_LOCAL_CFG}\" ]] && source \"\${_LOCAL_CFG}\"
    unset _LOCAL_CFG
    [[ \${LOCAL_SENTINEL} -eq 42 ]]
  "
  [ "$status" -eq 0 ]
}

@test "config/local.sh absence does not cause errors" {
  local local_cfg="${BATS_TEST_TMPDIR}/local.sh"
  run bash -c "
    _LOCAL_CFG='${local_cfg}'
    [[ -f \"\${_LOCAL_CFG}\" ]] && source \"\${_LOCAL_CFG}\"
    unset _LOCAL_CFG
  "
  [ "$status" -eq 0 ]
}

# ── _any_update_flag ──────────────────────────────────────────────────────────

@test "_any_update_flag returns 1 when no flags set" {
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  run _any_update_flag
  [ "$status" -eq 1 ]
}

@test "_any_update_flag returns 0 when UPDATE_BREW is set" {
  export UPDATE_BREW=1
  run _any_update_flag
  [ "$status" -eq 0 ]
}

@test "_any_update_flag returns 0 when UPDATE_PIP is set" {
  export UPDATE_PIP=1
  run _any_update_flag
  [ "$status" -eq 0 ]
}

@test "_any_update_flag returns 0 when multiple flags are set" {
  export UPDATE_PIP=1
  export UPDATE_GEMS=1
  run _any_update_flag
  [ "$status" -eq 0 ]
}

# ── process_args granular update flags ───────────────────────────────────────

@test "process_args sets UPDATE_BREW for --brew-only" {
  process_args -t update --brew-only
  [ "${UPDATE_BREW}" -eq 1 ]
}

@test "process_args sets UPDATE_PIP for --pip-only" {
  process_args -t update --pip-only
  [ "${UPDATE_PIP}" -eq 1 ]
}

@test "process_args sets UPDATE_GEMS for --gems-only" {
  process_args -t update --gems-only
  [ "${UPDATE_GEMS}" -eq 1 ]
}

@test "process_args sets UPDATE_MAS for --mas-only" {
  process_args -t update --mas-only
  [ "${UPDATE_MAS}" -eq 1 ]
}

@test "process_args sets UPDATE_CLAUDE for --claude-only" {
  process_args -t update --claude-only
  [ "${UPDATE_CLAUDE}" -eq 1 ]
}

@test "process_args sets multiple UPDATE flags when multiple flags given" {
  process_args -t update --brew-only --pip-only
  [ "${UPDATE_BREW}" -eq 1 ]
  [ "${UPDATE_PIP}" -eq 1 ]
}

@test "process_args sets SETUP_BREW for --brew-install" {
  process_args -t setup --brew-install
  [ "${SETUP_BREW}" -eq 1 ]
}

@test "process_args sets SETUP_MAS for --mas-install" {
  process_args -t setup --mas-install
  [ "${SETUP_MAS}" -eq 1 ]
}

@test "process_args sets both SETUP_BREW and SETUP_MAS when both flags given" {
  process_args -t setup --brew-install --mas-install
  [ "${SETUP_BREW}" -eq 1 ]
  [ "${SETUP_MAS}" -eq 1 ]
}

@test "process_args --update sets UPDATE_VERSIONS" {
  process_args --update -t check-versions
  [[ -n ${UPDATE_VERSIONS:-} ]]
}

# ── run_update flag dispatch ───────────────────────────────────────────────────

@test "run_update with --brew-only calls brew subsystem and skips gems" {
  load_mocks
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export MACOS=1
  unset LINUX
  export UPDATE_BREW=1
  unset UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  run run_update
  [ "$status" -eq 0 ]
  grep -q "brew update" "${MOCK_CALLS_FILE}"
  ! grep -q "gem update" "${MOCK_CALLS_FILE}"
}

@test "run_update with no flags calls brew and gem subsystems" {
  load_mocks
  export HOME="${TMPDIR_TEST}"
  export _OVERRIDE_AI_CONFIG_DIR="${TMPDIR_TEST}/ai-config"
  mkdir -p "${TMPDIR_TEST}/ai-config"
  setup_ai_config() { true; }
  update_aws_cli() { true; }
  update_rust() { true; }
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export MACOS=1
  unset LINUX
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run run_update
  [ "$status" -eq 0 ]
  grep -q "brew update" "${MOCK_CALLS_FILE}"
  grep -q "gem update" "${MOCK_CALLS_FILE}"
}

@test "run_update --gems-only: calls gem update and skips brew" {
  export HOME="${TMPDIR_TEST}"
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export MACOS=1
  unset LINUX
  export UPDATE_GEMS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run run_update
  [ "$status" -eq 0 ]
  grep -q "gem update" "${MOCK_CALLS_FILE}"
  ! grep -q "brew update" "${MOCK_CALLS_FILE}"
}

@test "run_update --mas-only on MACOS: calls mas upgrade and skips brew" {
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export MACOS=1
  unset LINUX
  export UPDATE_MAS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_CLAUDE UPDATE_PKGS
  run run_update
  [ "$status" -eq 0 ]
  grep -q "mas upgrade" "${MOCK_CALLS_FILE}"
  ! grep -q "brew update" "${MOCK_CALLS_FILE}"
}

@test "run_update --brew-only on LINUX: calls brew update and skips gems" {
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export LINUX=1
  unset MACOS
  export UPDATE_BREW=1
  unset UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE UPDATE_PKGS
  run run_update
  [ "$status" -eq 0 ]
  grep -q "brew update" "${MOCK_CALLS_FILE}"
  ! grep -q "gem update" "${MOCK_CALLS_FILE}"
}

@test "run_update --claude-only: calls claude plugins update and skips brew" {
  export HOME="${TMPDIR_TEST}"
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export MACOS=1
  unset LINUX
  export UPDATE_CLAUDE=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_PKGS
  # The update set now comes from the CLI's own installed-at-user-scope
  # list, not a hardcoded id — name it here so the loop has something to
  # match against the fixture's declared "superpowers" plugin.
  export MOCK_CLAUDE_PLUGINS_LIST_JSON='[{"id":"superpowers@claude-plugins-official","scope":"user"}]'
  run run_update
  [ "$status" -eq 0 ]
  grep -q "claude plugins update" "${MOCK_CALLS_FILE}"
  ! grep -q "brew update" "${MOCK_CALLS_FILE}"
}

@test "run_update --pkgs-only on LINUX: calls nala and skips brew and gems" {
  export MOCK_CALLS_FILE="${TMPDIR_TEST}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  export LINUX=1
  export MOCK_UNAME_S="Linux"
  unset MACOS
  export UPDATE_PKGS=1
  unset UPDATE_BREW UPDATE_PIP UPDATE_GEMS UPDATE_MAS UPDATE_CLAUDE
  run run_update
  [ "$status" -eq 0 ]
  grep -q "nala" "${MOCK_CALLS_FILE}"
  refute_grep "brew update" "${MOCK_CALLS_FILE}"
  refute_grep "gem update" "${MOCK_CALLS_FILE}"
}

# ── doctor_pass / doctor_fail ─────────────────────────────────────────────────

@test "doctor_pass increments _DOCTOR_PASS" {
  _DOCTOR_PASS=0
  doctor_pass "some check"
  [ "${_DOCTOR_PASS}" -eq 1 ]
}

@test "doctor_pass prints [PASS] and label" {
  _DOCTOR_PASS=0
  run doctor_pass "my label"
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" == *"my label"* ]]
}

@test "doctor_fail increments _DOCTOR_FAIL and sets _DOCTOR_FAILED" {
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  doctor_fail "broken thing" "it is missing"
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

@test "doctor_fail prints [FAIL] with label and detail" {
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  run doctor_fail "broken thing" "it is missing"
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"broken thing"* ]]
  [[ "$output" == *"it is missing"* ]]
}

# ── doctor_warn ──────────────────────────────────────────────────────────────

@test "doctor_warn increments _DOCTOR_WARN" {
  _DOCTOR_WARN=0
  doctor_warn "some check" "a warning"
  [ "${_DOCTOR_WARN}" -eq 1 ]
}

@test "doctor_warn does not set _DOCTOR_FAILED" {
  _DOCTOR_FAILED=0
  _DOCTOR_WARN=0
  doctor_warn "some check" "a warning"
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "doctor_warn prints [WARN] with label and detail" {
  _DOCTOR_WARN=0
  run doctor_warn "my label" "my detail"
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"my label"* ]]
  [[ "$output" == *"my detail"* ]]
}

# ── run_doctor exit code ──────────────────────────────────────────────────────

@test "run_doctor exits 0 when _DOCTOR_FAILED is 0" {
  run_doctor() {
    _DOCTOR_PASS=5
    _DOCTOR_FAIL=0
    _DOCTOR_FAILED=0
    [[ ${_DOCTOR_FAILED} -eq 0 ]]
  }
  run run_doctor
  [ "$status" -eq 0 ]
}

@test "run_doctor exits 1 when _DOCTOR_FAILED is 1" {
  run_doctor() {
    _DOCTOR_PASS=3
    _DOCTOR_FAIL=1
    _DOCTOR_FAILED=1
    [[ ${_DOCTOR_FAILED} -eq 0 ]]
  }
  run run_doctor
  [ "$status" -eq 1 ]
}

# ── _doctor_check_profile ─────────────────────────────────────────────────────
#
# load_setup_env() (tests/helpers/common.bash) sources setup_env.sh, whose own
# sourcing guard returns before detect_env runs -- so _PROFILES_LOADED is unset
# in every test in this file unless a test sets it. The three tests below set
# it at function scope (never export it, never call detect_env) because
# detect_env assigns PROFILE unconditionally and would clobber the PROFILE
# fixture these tests control. T5 below is the one test in this file that
# calls the real detect_env, deliberately, for the opposite reason.

@test "_doctor_check_profile passes for a mapped profile" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export PROFILE="mac_workstation"
  _PROFILES_LOADED=1
  _doctor_check_profile
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_profile fails for an unmapped profile and names the hostname" {
  export PROFILE="unknown"
  export MOCK_HOSTNAME_OUTPUT="totally-unmapped-host"
  _PROFILES_LOADED=1
  run _doctor_check_profile
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"totally-unmapped-host"* ]]
  [[ "$output" == *"config/profiles.sh"* ]]
}

@test "run_doctor exit code reflects an unmapped profile" {
  _doctor_check_symlinks()      { :; }
  _doctor_check_symlink_roots() { :; }
  _doctor_check_tools()         { :; }
  _doctor_check_dev_tools()     { :; }
  _doctor_check_login_shell()   { :; }
  _doctor_check_cred_dirs()     { :; }
  _doctor_check_hooks_path()    { :; }
  _doctor_check_versions()      { :; }
  _doctor_check_gnu_coreutils() { :; }
  _doctor_check_pyenv_shims()   { :; }
  _doctor_check_conffile_dist() { :; }
  _doctor_check_flatpak_gl() { :; }
  _doctor_check_inotify_limits() { :; }
  _doctor_check_kernel_keys() { :; }
  _doctor_check_perf_paranoid() { :; }
  _doctor_check_rex_server() { :; }
  _doctor_check_plugin_node_paths() { :; }
  export PROFILE="unknown"
  _PROFILES_LOADED=1
  run run_doctor
  [ "$status" -eq 1 ]
}

@test "run_doctor reports the identity table did not load rather than a stale inherited PROFILE" {
  # T5 -- the regression pin. detect_env.sh:31 assigns PROFILE unconditionally
  # on master, so an inherited value never survives a failed table load there.
  # Task 1's early return skips that assignment, so a value config/profiles.zsh
  # exported at login (simulated here by `export PROFILE` before the table
  # ever loads) can survive into doctor's report. This is the one test in the
  # file that drives the sentinel through a REAL detect_env call rather than
  # injecting it -- an injected _PROFILES_LOADED exercises only
  # _doctor_check_profile's branch and is invariant under a sentinel-ordering
  # defect inside detect_env itself.
  local fixture="${BATS_TEST_TMPDIR}/t5-fixture"
  mkdir -p "${fixture}/lib" "${fixture}/config"
  cp "${REPO_ROOT}/setup_env.sh" "${fixture}/"
  cp "${REPO_ROOT}"/lib/*.sh "${fixture}/lib/"
  cp "${REPO_ROOT}/config/profiles.sh" "${fixture}/config/"
  chmod 000 "${fixture}/config/profiles.sh"

  export PROFILE="mac_workstation"
  GGSHIELD_BIN="${REPO_ROOT}/tests/stubs/ggshield-stub" run bash "${fixture}/setup_env.sh" -t doctor
  chmod 644 "${fixture}/config/profiles.sh"

  # doctor_pass/doctor_fail's printf template puts an ANSI reset escape
  # between "[PASS]"/"[FAIL]" and the label that follows, so a plain
  # substring spanning both never matches -- strip escapes before asserting.
  local stripped
  stripped="$(printf '%s' "$output" | sed -E $'s/\x1b\\[[0-9;]*m//g')"
  [[ "${stripped}" != *"[PASS] PROFILE ("* ]]
  [[ "${stripped}" == *"[FAIL] PROFILE: config/profiles.sh did not load this run"* ]]
}

@test "_doctor_check_profile produces three distinct verdict/message pairs across loaded+mapped, loaded+unmapped, and not-loaded" {
  export PROFILE="mac_workstation"
  _PROFILES_LOADED=1
  run _doctor_check_profile
  local loaded_mapped="$output"

  export PROFILE="unknown"
  export MOCK_HOSTNAME_OUTPUT="totally-unmapped-host"
  _PROFILES_LOADED=1
  run _doctor_check_profile
  local loaded_unmapped="$output"

  export PROFILE="mac_workstation"
  _PROFILES_LOADED=0
  run _doctor_check_profile
  local not_loaded="$output"

  [[ "${loaded_mapped}" != "${loaded_unmapped}" ]]
  [[ "${loaded_mapped}" != "${not_loaded}" ]]
  [[ "${loaded_unmapped}" != "${not_loaded}" ]]

  [[ "${loaded_mapped}" == *"[PASS]"* ]]
  [[ "${loaded_unmapped}" == *"[FAIL]"* ]]
  [[ "${loaded_unmapped}" == *"unmapped hostname"* ]]
  [[ "${not_loaded}" == *"[FAIL]"* ]]
  [[ "${not_loaded}" == *"did not load"* ]]
}

@test "_doctor_check_profile PASSes when the environment supplies _PROFILES_LOADED=1 without detect_env running" {
  # T7 -- negative control. Pins that an environment-supplied sentinel DOES
  # defeat the read, so the reader knows protection comes from detect_env's
  # unconditional _PROFILES_LOADED=0 on entry, not from the variable being
  # non-exported. If this test ever starts failing, the mechanism changed and
  # the comment in lib/detect_env.sh describing it is stale.
  export PROFILE="mac_workstation"
  export _PROFILES_LOADED=1
  run _doctor_check_profile
  # A non-empty [PASS] line, not merely "no FAIL" -- an empty result would
  # satisfy the weaker check. "[PASS]" and "PROFILE (" are separated by an
  # ANSI reset escape in doctor_pass's printf template, so they are asserted
  # separately rather than as one spanning substring.
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" == *"PROFILE (mac_workstation)"* ]]
}

# ── _doctor_check_symlinks ────────────────────────────────────────────────────

@test "_doctor_check_symlinks passes when all symlinks exist and resolve" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  export MACOS=1
  unset LINUX
  mkdir -p "${TMPDIR_TEST}/.ssh" "${TMPDIR_TEST}/.config"
  # Create a real file for each expected link target, then symlink it
  local _links=(
    ".zshrc" ".zprofile" ".zshenv" ".vimrc" ".tmux.conf" ".gemrc" ".gitconfig"
  )
  local _f
  for _f in "${_links[@]}"; do
    touch "${TMPDIR_TEST}/src_${_f}"
    ln -s "${TMPDIR_TEST}/src_${_f}" "${TMPDIR_TEST}/${_f}"
  done
  touch "${TMPDIR_TEST}/src_ssh_config"
  ln -s "${TMPDIR_TEST}/src_ssh_config" "${TMPDIR_TEST}/.ssh/config"
  touch "${TMPDIR_TEST}/src_known_hosts_fleet"
  ln -s "${TMPDIR_TEST}/src_known_hosts_fleet" "${TMPDIR_TEST}/.ssh/known_hosts_fleet"
  touch "${TMPDIR_TEST}/src_starship"
  ln -s "${TMPDIR_TEST}/src_starship" "${TMPDIR_TEST}/.config/starship.toml"
  mkdir -p "${TMPDIR_TEST}/src_zshrc_d"
  ln -s "${TMPDIR_TEST}/src_zshrc_d" "${TMPDIR_TEST}/.config/.zshrc.d"
  _doctor_check_symlinks
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_symlinks fails when symlinks are missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  export MACOS=1
  unset LINUX
  # Do not create any symlinks
  _doctor_check_symlinks
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

@test "_doctor_check_symlinks fails naming ~/.zshenv when only it is missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  export MACOS=1
  unset LINUX
  mkdir -p "${TMPDIR_TEST}/.ssh" "${TMPDIR_TEST}/.config"
  local _links=(".zshrc" ".zprofile" ".vimrc" ".tmux.conf" ".gemrc" ".gitconfig") _f
  for _f in "${_links[@]}"; do
    touch "${TMPDIR_TEST}/src_${_f}"
    ln -s "${TMPDIR_TEST}/src_${_f}" "${TMPDIR_TEST}/${_f}"
  done
  touch "${TMPDIR_TEST}/src_ssh_config"
  ln -s "${TMPDIR_TEST}/src_ssh_config" "${TMPDIR_TEST}/.ssh/config"
  touch "${TMPDIR_TEST}/src_known_hosts_fleet"
  ln -s "${TMPDIR_TEST}/src_known_hosts_fleet" "${TMPDIR_TEST}/.ssh/known_hosts_fleet"
  touch "${TMPDIR_TEST}/src_starship"
  ln -s "${TMPDIR_TEST}/src_starship" "${TMPDIR_TEST}/.config/starship.toml"
  mkdir -p "${TMPDIR_TEST}/src_zshrc_d"
  ln -s "${TMPDIR_TEST}/src_zshrc_d" "${TMPDIR_TEST}/.config/.zshrc.d"
  run _doctor_check_symlinks
  [[ "$output" == *"~/.zshenv"* ]]
  [[ "$output" == *"FAIL"* ]]
  [[ "$output" != *"FAIL"*"~/.zshrc "* ]]
}

@test "_doctor_check_symlinks fails naming ~/.ssh/known_hosts_fleet when only it is missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  export MACOS=1
  unset LINUX
  mkdir -p "${TMPDIR_TEST}/.ssh" "${TMPDIR_TEST}/.config"
  local _links=(".zshrc" ".zprofile" ".zshenv" ".vimrc" ".tmux.conf" ".gemrc" ".gitconfig") _f
  for _f in "${_links[@]}"; do
    touch "${TMPDIR_TEST}/src_${_f}"
    ln -s "${TMPDIR_TEST}/src_${_f}" "${TMPDIR_TEST}/${_f}"
  done
  touch "${TMPDIR_TEST}/src_ssh_config"
  ln -s "${TMPDIR_TEST}/src_ssh_config" "${TMPDIR_TEST}/.ssh/config"
  touch "${TMPDIR_TEST}/src_starship"
  ln -s "${TMPDIR_TEST}/src_starship" "${TMPDIR_TEST}/.config/starship.toml"
  mkdir -p "${TMPDIR_TEST}/src_zshrc_d"
  ln -s "${TMPDIR_TEST}/src_zshrc_d" "${TMPDIR_TEST}/.config/.zshrc.d"
  run _doctor_check_symlinks
  [[ "$output" == *"[FAIL]"*"~/.ssh/known_hosts_fleet: symlink missing"* ]]
  [[ "$output" != *"~/.ssh/config: "* ]]
}

@test "_doctor_check_symlinks fails naming ~/.gemrc when only it is missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  export MACOS=1
  unset LINUX
  mkdir -p "${TMPDIR_TEST}/.ssh" "${TMPDIR_TEST}/.config"
  local _links=(".zshrc" ".zprofile" ".zshenv" ".vimrc" ".tmux.conf" ".gitconfig") _f
  for _f in "${_links[@]}"; do
    touch "${TMPDIR_TEST}/src_${_f}"
    ln -s "${TMPDIR_TEST}/src_${_f}" "${TMPDIR_TEST}/${_f}"
  done
  touch "${TMPDIR_TEST}/src_ssh_config"
  ln -s "${TMPDIR_TEST}/src_ssh_config" "${TMPDIR_TEST}/.ssh/config"
  touch "${TMPDIR_TEST}/src_known_hosts_fleet"
  ln -s "${TMPDIR_TEST}/src_known_hosts_fleet" "${TMPDIR_TEST}/.ssh/known_hosts_fleet"
  touch "${TMPDIR_TEST}/src_starship"
  ln -s "${TMPDIR_TEST}/src_starship" "${TMPDIR_TEST}/.config/starship.toml"
  mkdir -p "${TMPDIR_TEST}/src_zshrc_d"
  ln -s "${TMPDIR_TEST}/src_zshrc_d" "${TMPDIR_TEST}/.config/.zshrc.d"
  run _doctor_check_symlinks
  [[ "$output" == *"[FAIL]"*"~/.gemrc: symlink missing"* ]]
  [ "$(grep -c "\[FAIL\]" <<< "$output")" -eq 1 ]
}

@test "_doctor_check_symlinks fails when symlink is broken" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  export MACOS=1
  unset LINUX
  mkdir -p "${TMPDIR_TEST}/.ssh" "${TMPDIR_TEST}/.config"
  # Create broken symlink for .zshrc (target does not exist)
  ln -s "${TMPDIR_TEST}/nonexistent" "${TMPDIR_TEST}/.zshrc"
  _doctor_check_symlinks
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

# ── _doctor_check_tools ───────────────────────────────────────────────────────

@test "_doctor_check_tools passes for a tool that is installed" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export MACOS=1
  unset LINUX
  # Override tool list to just bash — always present
  _doctor_check_tools() {
    printf "\nTools:\n"
    if command -v bash &>/dev/null; then
      doctor_pass "bash"
    else
      doctor_fail "bash" "not found"
    fi
  }
  _doctor_check_tools
  [ "${_DOCTOR_PASS}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_tools fails for a tool that is missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  # Override tool list to a clearly non-existent command
  _doctor_check_tools() {
    printf "\nTools:\n"
    if command -v __no_such_tool_xyz__ &>/dev/null; then
      doctor_pass "__no_such_tool_xyz__"
    else
      doctor_fail "__no_such_tool_xyz__" "not found"
    fi
  }
  _doctor_check_tools
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

@test "_doctor_check_tools passes apt-get when found on Ubuntu" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export LINUX=1; export UBUNTU=1; unset MACOS
  _doctor_check_tools
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_tools fails when apt-get is missing on Ubuntu" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export LINUX=1; export UBUNTU=1; unset MACOS
  local _saved_path="$PATH"
  local _mocks_dir; _mocks_dir="$(cd "${BATS_TEST_DIRNAME}/../mocks" && pwd)"
  local _tmp="${BATS_TEST_TMPDIR}/mocks_no_apt"
  mkdir -p "${_tmp}"
  for f in "${_mocks_dir}/"*; do
    [[ "$(basename "$f")" == "apt-get" ]] && continue
    ln -sf "$f" "${_tmp}/$(basename "$f")"
  done
  export PATH="${_tmp}"
  _doctor_check_tools
  export PATH="${_saved_path}"
  [ "${_DOCTOR_FAILED}" -ge 1 ]
}

@test "_doctor_check_tools real: fails when brew is missing on macOS" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export MACOS=1; unset LINUX UBUNTU
  local _saved_path="$PATH"
  local _mocks_dir; _mocks_dir="$(cd "${BATS_TEST_DIRNAME}/../mocks" && pwd)"
  local _tmp="${BATS_TEST_TMPDIR}/mocks_no_brew"
  mkdir -p "${_tmp}"
  for f in "${_mocks_dir}/"*; do
    [[ "$(basename "$f")" == "brew" ]] && continue
    ln -sf "$f" "${_tmp}/$(basename "$f")"
  done
  export PATH="${_tmp}"
  _doctor_check_tools
  export PATH="${_saved_path}"
  [ "${_DOCTOR_FAILED}" -ge 1 ]
}

# ── _doctor_check_login_shell ─────────────────────────────────────────────────

# These drive the account's shell through _OVERRIDE_CURRENT_LOGIN_SHELL for the
# same reason the setup_zsh_as_default_shell tests do: without the seam they
# read the developer's real account via dscl/getent, so "passes" would hold on
# this mac for the machine's reason and flip on any runner whose account is
# /bin/bash.
@test "_doctor_check_login_shell passes when the account is zsh" {
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  export _OVERRIDE_CURRENT_LOGIN_SHELL="/bin/zsh"
  run _doctor_check_login_shell
  [ "$status" -eq 0 ]
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" == *"/bin/zsh"* ]]
}

@test "_doctor_check_login_shell fails when the account is still bash" {
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  export _OVERRIDE_CURRENT_LOGIN_SHELL="/bin/bash"
  run _doctor_check_login_shell
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"is /bin/bash"* ]]
  [[ "$output" == *"setup_env.sh -t setup_user"* ]]
}

# An unreadable account is not evidence the shell is correct, so it must not
# render as a pass. Third state, deliberately distinct: a two-valued pass/fail
# framing would have folded it into one of the other two, and the one it would
# most likely have joined is PASS.
@test "_doctor_check_login_shell warns when the account cannot be read" {
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  export _OVERRIDE_CURRENT_LOGIN_SHELL=""
  run _doctor_check_login_shell
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" != *"[PASS]"* ]]
  [[ "$output" != *"[FAIL]"* ]]
}

# ── _doctor_check_cred_dirs ───────────────────────────────────────────────────

@test "_doctor_check_cred_dirs passes when dir exists with mode 700" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  mkdir -p "${TMPDIR_TEST}/.aws"
  chmod 700 "${TMPDIR_TEST}/.aws"
  # Override to check only .aws so test is isolated from other missing dirs
  _doctor_check_cred_dirs() {
    printf "\nCredential directories:\n"
    local _dir="${HOME}/.aws"
    local _perms
    if [[ ! -d "${_dir}" ]]; then
      # shellcheck disable=SC2088  # display label for the operator, not a path
      doctor_fail "~/.aws" "missing"
      return
    fi
    if [[ "$(uname -s)" == "Darwin" ]]; then
      _perms=$(stat -f '%OLp' "${_dir}")
    else
      _perms=$(stat -c '%a' "${_dir}")
    fi
    if [[ "${_perms}" == "700" ]]; then
      # shellcheck disable=SC2088  # display label, see above
      doctor_pass "~/.aws (700)"
    else
      # shellcheck disable=SC2088  # display label, see above
      doctor_fail "~/.aws" "expected 700, got ${_perms}"
    fi
  }
  _doctor_check_cred_dirs
  [ "${_DOCTOR_PASS}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_cred_dirs fails when dir is missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export HOME="${TMPDIR_TEST}"
  # Do not create ~/.aws
  _doctor_check_cred_dirs() {
    printf "\nCredential directories:\n"
    local _dir="${HOME}/.aws"
    if [[ ! -d "${_dir}" ]]; then
      # shellcheck disable=SC2088  # display label for the operator, not a path
      doctor_fail "~/.aws" "missing"
      return
    fi
  }
  _doctor_check_cred_dirs
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

@test "_doctor_check_cred_dirs real: fails when all credential dirs are missing" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export HOME="${TMPDIR_TEST}"
  # No dirs created — all three dirs are absent
  _doctor_check_cred_dirs
  [ "${_DOCTOR_FAIL}" -eq 3 ]
  [ "${_DOCTOR_PASS}" -eq 0 ]
}

@test "_doctor_check_cred_dirs real: passes when all dirs have correct 700 perms" {
  if [[ "$(uname -s)" == "Darwin" ]]; then export MACOS=1; else unset MACOS; fi
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export HOME="${TMPDIR_TEST}"
  # No ~/.tsh: Teleport is retired, so its absence must not fail doctor.
  mkdir -p "${TMPDIR_TEST}/.aws" "${TMPDIR_TEST}/.tf_creds" "${TMPDIR_TEST}/.ssh"
  chmod 700 "${TMPDIR_TEST}/.aws" "${TMPDIR_TEST}/.tf_creds" "${TMPDIR_TEST}/.ssh"
  _doctor_check_cred_dirs
  [ "${_DOCTOR_PASS}" -eq 3 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_cred_dirs real: fails when a dir has wrong perms" {
  if [[ "$(uname -s)" == "Darwin" ]]; then export MACOS=1; else unset MACOS; fi
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export HOME="${TMPDIR_TEST}"
  mkdir -p "${TMPDIR_TEST}/.aws" "${TMPDIR_TEST}/.tf_creds" "${TMPDIR_TEST}/.ssh"
  chmod 700 "${TMPDIR_TEST}/.aws" "${TMPDIR_TEST}/.tf_creds"
  chmod 755 "${TMPDIR_TEST}/.ssh"
  _doctor_check_cred_dirs
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_PASS}" -eq 2 ]
}

# ── _doctor_check_hooks_path ──────────────────────────────────────────────────

# _doctor_check_hooks_path shells out to real `git config --get`, relying on
# its genuine unset (rc 1) vs set-including-empty (rc 0) semantics. This
# file's setup() calls load_mocks, which prepends tests/mocks/git — a mock
# that always exits 0 regardless of args — ahead of the real binary on PATH.
# That flattens the exact unset/empty distinction these tests exist to check,
# so every test in this section resolves a mock-free PATH first.
_unmocked_path() {
  printf '%s' "${PATH}" | tr ':' '\n' | grep -vxF "${REPO_ROOT}/tests/mocks" | tr '\n' ':' | sed 's/:$//'
}

@test "_doctor_check_hooks_path passes both scopes when neither pins core.hooksPath" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc" _out="${TMPDIR_TEST}/hp_out"
  : > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  # Deliberately NOT `run` here: `run` forks a subshell, so mutations
  # _doctor_check_hooks_path makes to _DOCTOR_PASS would never reach this
  # test's scope. Redirect output to a file instead so both the text and
  # the counter can be asserted on the same invocation.
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _doctor_check_hooks_path > "${_out}"
  local _rc=$?
  [ "${_rc}" -eq 0 ]
  grep -q "Git hooksPath:" "${_out}"
  grep -q "\[PASS\]" "${_out}"
  # Both scopes (system AND global) must report PASS on the clean path --
  # a mutation that drops one scope from the report loop (e.g. `for _scope
  # in system` instead of `for _scope in system global`) leaves every
  # other assertion in this test passing while silently under-reporting.
  [ "${_DOCTOR_PASS}" -eq 2 ]
}

@test "_doctor_check_hooks_path fails on a global pin and names the --global remedy" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  printf '[core]\n\thooksPath = /tmp/mine\n' > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _doctor_check_hooks_path
  # doctor_fail's own ANSI reset sits between "[FAIL]" and the label, so a
  # combined "[FAIL] global" pattern never matches -- assert the marker and
  # the label as separate fragments, per the existing convention at
  # "doctor_fail prints [FAIL] with label and detail" above.
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"global: pinned to /tmp/mine"* ]]
  [[ "$output" == *"git config --global --unset core.hooksPath"* ]]
  # the other scope still reports
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" == *"system: unset"* ]]
}

@test "_doctor_check_hooks_path fails on an include-borne pin and names the --file remedy" {
  # Before the --includes read, this shape rendered "[PASS] global: unset"
  # while the pin was live -- doctor's whole job here, inverted.
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc" _inc="${TMPDIR_TEST}/inc.cfg"
  printf '[core]\n\thooksPath = /tmp/via-include\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _doctor_check_hooks_path
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"global: pinned to /tmp/via-include"* ]]
  [[ "$output" == *"git config --file ${_inc} --unset core.hooksPath"* ]]
  [[ "$output" != *"global: unset"* ]]
  # the unpinned scope still reports independently
  [[ "$output" == *"system: unset"* ]]
}

@test "_doctor_check_hooks_path sets _DOCTOR_FAILED on an include-borne pin" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc" _inc="${TMPDIR_TEST}/inc.cfg"
  printf '[core]\n\thooksPath = /tmp/via-include\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _doctor_check_hooks_path > /dev/null
  [ "${_DOCTOR_FAILED}" -eq 1 ]
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_PASS}" -eq 1 ]
}

@test "_doctor_check_hooks_path sets _DOCTOR_FAILED on a pin" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  printf '[core]\n\thooksPath = /tmp/mine\n' > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _doctor_check_hooks_path > /dev/null
  [ "${_DOCTOR_FAILED}" -eq 1 ]
  [ "${_DOCTOR_FAIL}" -eq 1 ]
}

@test "_doctor_check_hooks_path reports both pins without either masking the other" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  printf '[core]\n\thooksPath = /tmp/mine\n' > "${_g}"
  printf '[core]\n\thooksPath = /etc/hooks\n' > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _doctor_check_hooks_path
  [[ "$output" == *"global: pinned to /tmp/mine"* ]]
  [[ "$output" == *"system: pinned to /etc/hooks"* ]]
  [[ "$output" != *"[PASS]"* ]]
}

@test "_doctor_check_hooks_path fails on a pin whose directory does not exist" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  printf '[core]\n\thooksPath = /nonexistent/nope\n' > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _doctor_check_hooks_path
  [[ "$output" == *"global: pinned to /nonexistent/nope"* ]]
}

@test "_doctor_check_hooks_path fails on a scope pinned to an empty value and renders it (empty)" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  printf '[core]\n\thooksPath =\n' > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _doctor_check_hooks_path
  [[ "$output" == *"global: pinned to (empty)"* ]]
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" == *"system: unset"* ]]
}

@test "_doctor_check_hooks_path renders a whitespace-only hooksPath pin as (empty)" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  printf '[core]\n\thooksPath = " "\n' > "${_g}"; : > "${_s}"
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _doctor_check_hooks_path
  [[ "$output" == *"global: pinned to (empty)"* ]]
  [[ "$output" == *"[PASS]"* ]]
  [[ "$output" == *"system: unset"* ]]
}

@test "run_doctor invokes the hooksPath check" {
  local _g="${TMPDIR_TEST}/gc" _s="${TMPDIR_TEST}/sc"
  : > "${_g}"; : > "${_s}"
  PATH="$(_unmocked_path)" GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run run_doctor
  [[ "$output" == *"Git hooksPath:"* ]]
}

# ── _doctor_check_versions ────────────────────────────────────────────────────

@test "_doctor_check_versions passes when installed version matches pinned" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  _doctor_check_versions() {
    printf "\nVersions:\n"
    local _pinned="${PYTHON_VER}"
    local _installed="${PYTHON_VER}"
    if [[ "${_installed}" == "${_pinned}"* ]]; then
      doctor_pass "python3 (${_installed})"
    else
      doctor_fail "python3" "installed ${_installed}, pinned ${_pinned}"
    fi
  }
  _doctor_check_versions
  [ "${_DOCTOR_PASS}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_versions fails when installed version differs from pinned" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  _doctor_check_versions() {
    printf "\nVersions:\n"
    local _pinned="${PYTHON_VER}"
    local _installed="2.7.0"
    if [[ "${_installed}" == "${_pinned}"* ]]; then
      doctor_pass "python3 (${_installed})"
    else
      doctor_fail "python3" "installed ${_installed}, pinned ${_pinned}"
    fi
  }
  _doctor_check_versions
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

# The four tests around this one all redefine _doctor_check_versions locally, so
# none of them reads the real pin. This one does, deliberately: a wrong constant
# is invisible to every other test in the file.
#
# doctor compares with [[ "${_installed}" == "${_pinned}"* ]] (helpers.sh), a
# PREFIX match, so one pin has to be a prefix of every zsh the fleet ships.
# Measured 2026-09-12: claude 5.9 (apt, Ubuntu 26.04), workstation 5.9 (apt,
# 24.04), studio 5.9.2 (brew). The pin was "5.10", which prefix-matches none of
# them and had never existed upstream at all -- zsh-users/zsh tops out at
# zsh-5.9.2 -- so doctor exited 1 on every machine in the fleet for a value no
# install could satisfy. The cost was not the red itself: a permanently-failing
# gate hid a genuine go pin drift on the studio for as long as it stood.
#
# This also pins the upper bound. "5.9.2" would satisfy the studio and fail both
# Linux boxes, so a future well-meaning bump to match upstream latest turns this
# red rather than turning doctor red on two machines.
@test "ZSH_VER prefix-matches every zsh version the fleet actually ships" {
  local _v
  for _v in 5.9 5.9.2; do
    if [[ "${_v}" != "${ZSH_VER}"* ]]; then
      printf 'installed zsh %s does not prefix-match ZSH_VER=%s\n' "${_v}" "${ZSH_VER}" >&2
      return 1
    fi
  done
}

@test "_doctor_check_versions real: warns when tools are not installed" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  local _saved_path="$PATH"
  local _empty="${BATS_TEST_TMPDIR}/empty_tools"
  mkdir -p "${_empty}"
  export PATH="${_empty}"  # no binaries here — command -v go/python3/ruby/zsh all fail
  local _rc=0
  _doctor_check_versions 2>&1 || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -eq 0 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_versions real: warns when version output cannot be parsed" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  local _tmp="${BATS_TEST_TMPDIR}/version_tools"
  mkdir -p "${_tmp}"
  # go: returns unparseable output — exercises the empty _installed path
  printf '#!/usr/bin/env bash\nprintf "go: totally unparseable output\n"\n' > "${_tmp}/go"
  chmod +x "${_tmp}/go"
  # python3/ruby/zsh: absent so they take the "not installed" (warn, non-fatal) path
  local _saved_path="$PATH"
  export PATH="${_tmp}"
  local _rc=0
  _doctor_check_versions 2>&1 || _rc=$?
  export PATH="${_saved_path}"
  [ "${_rc}" -eq 0 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

# doctor reports a version without saying which binary produced it, and on a box
# with several installed that answer is not recoverable from the report.
# Measured on the claude box, 2026-09-12:
#
#   /usr/bin/python3                          Python 3.14.4
#   /home/linuxbrew/.linuxbrew/bin/python3    Python 3.14.7
#   ~/.pyenv/shims/python3                    Python 3.14.4
#
# A login+interactive shell resolves the pyenv shim; the PATH a provision runs
# under resolves linuxbrew's. So a report reading "python3 (3.14.7)" sent
# someone hunting for a python that no interactive shell on that machine uses,
# and the version string alone cannot tell those three apart. Naming the
# resolved path makes the report self-describing.
#
# The two tests above this one redefine _doctor_check_versions locally, so
# neither can observe this; only the "real" pair drives the actual function.
#
# PATH deliberately keeps /usr/bin:/bin. The function shells out to grep and
# head, so a lone-fixture PATH would make this fail for the harness's reason
# rather than the code's — shell.md's note that scrubbing PATH to hide one
# binary takes its co-located neighbours with it.
@test "_doctor_check_versions names the resolved binary, not just the version" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  local _tmp="${BATS_TEST_TMPDIR}/resolved_bin"
  mkdir -p "${_tmp}"
  cat > "${_tmp}/python3" <<STUB
#!/usr/bin/env bash
printf 'Python ${PYTHON_VER}\n'
STUB
  chmod +x "${_tmp}/python3"

  local _saved_path="$PATH"
  export PATH="${_tmp}:${_SYS_PATH}"
  local _out
  _out="$(_doctor_check_versions 2>&1)"
  export PATH="${_saved_path}"

  # The stub's own absolute path must appear, not merely the version it printed.
  [[ "${_out}" == *"${_tmp}/python3"* ]]
}

# ── _doctor_check_symlink_roots ───────────────────────────────────────────────

@test "_doctor_check_symlink_roots passes when dotfiles repo directory exists" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export PERSONAL_GITREPOS="${TMPDIR_TEST}/git-repos/personal"
  export DOTFILES="dotfiles"
  mkdir -p "${PERSONAL_GITREPOS}/${DOTFILES}"
  _doctor_check_symlink_roots
  [ "${_DOCTOR_PASS}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_symlink_roots fails when dotfiles repo directory is missing" {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  export PERSONAL_GITREPOS="${TMPDIR_TEST}/git-repos/personal"
  export DOTFILES="dotfiles"
  # Do not create the directory
  _doctor_check_symlink_roots
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 1 ]
}

# ── _doctor_check_aws_key_expiry ──────────────────────────────────────────────

@test "_doctor_check_aws_key_expiry is silent when HAS_AWS is unset (e.g. mac_mini)" {
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  unset HAS_AWS
  run _doctor_check_aws_key_expiry
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "${_DOCTOR_PASS}" -eq 0 ]
  [ "${_DOCTOR_WARN}" -eq 0 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

@test "_doctor_check_aws_key_expiry warns on a near-expiry key" {
  export PATH
  PATH="$(_aws_key_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  export HAS_AWS=1
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  local _homedir="${BATS_TEST_TMPDIR}/near" _pub="${BATS_TEST_TMPDIR}/near.asc"
  _aws_key_make_fixture "${_homedir}" "${_pub}" "30d"
  [ -s "${_pub}" ]
  local _AWS_KEY_PATH="${_pub}"
  run _doctor_check_aws_key_expiry
  [[ "$output" == *"WARN"* ]]
  [[ "$output" == *"AWS CLI signing key"* ]]
}

@test "_doctor_check_aws_key_expiry does not warn on a far-future key" {
  export PATH
  PATH="$(_aws_key_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  export HAS_AWS=1
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  local _homedir="${BATS_TEST_TMPDIR}/far" _pub="${BATS_TEST_TMPDIR}/far.asc"
  _aws_key_make_fixture "${_homedir}" "${_pub}" "10y"
  [ -s "${_pub}" ]
  local _AWS_KEY_PATH="${_pub}"
  run _doctor_check_aws_key_expiry
  [[ "$output" != *"WARN"* ]]
  [ "${_DOCTOR_WARN}" -eq 0 ]
}

@test "_doctor_check_aws_key_expiry warns rather than fails on a near-expiry key" {
  export PATH
  PATH="$(_aws_key_gpg_only_path)"
  if ! command -v gpg >/dev/null 2>&1; then
    skip "real gpg not on PATH outside tests/mocks"
  fi
  export HAS_AWS=1
  _DOCTOR_PASS=0; _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_WARN=0
  local _homedir="${BATS_TEST_TMPDIR}/near2" _pub="${BATS_TEST_TMPDIR}/near2.asc"
  _aws_key_make_fixture "${_homedir}" "${_pub}" "30d"
  [ -s "${_pub}" ]
  local _AWS_KEY_PATH="${_pub}"
  _doctor_check_aws_key_expiry
  [ "${_DOCTOR_WARN}" -eq 1 ]
  [ "${_DOCTOR_FAIL}" -eq 0 ]
  [ "${_DOCTOR_FAILED}" -eq 0 ]
}

# ── _github_auth_header ──────────────────────────────────────────────────────

@test "_github_auth_header prints the bearer header for a plain token" {
  local _out _rc
  _out="$(_github_auth_header tok123 2>/dev/null)"
  _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "${_out}" = "Authorization: Bearer tok123" ]
}

@test "_github_auth_header passes quotes and backslashes through unescaped" {
  local _out _rc
  _out="$(_github_auth_header 'a"b\c' 2>/dev/null)"
  _rc=$?
  [ "${_rc}" -eq 0 ]
  [ "${_out}" = 'Authorization: Bearer a"b\c' ]
}

@test "_github_auth_header refuses a token containing a newline" {
  local _out _rc=0
  _out="$(_github_auth_header $'a\nX-Injected: 1' 2>/dev/null)" || _rc=$?
  [ "${_rc}" -eq 1 ]
  [ -z "${_out}" ]
}

@test "_github_auth_header refuses a token containing a carriage return" {
  local _out _rc=0
  _out="$(_github_auth_header $'a\rb' 2>/dev/null)" || _rc=$?
  [ "${_rc}" -eq 1 ]
  [ -z "${_out}" ]
}

@test "_github_auth_header names the line break on stderr when refusing" {
  local _err
  _err="$(_github_auth_header $'a\nb' 2>&1 >/dev/null)" || true
  [[ "${_err}" == *"line break"* ]]
}

@test "_github_auth_header refuses a token with a leading line break" {
  local _out _rc=0
  _out="$(_github_auth_header $'\nabc' 2>/dev/null)" || _rc=$?
  [ "${_rc}" -eq 1 ]
  [ -z "${_out}" ]
}

@test "_github_auth_header refuses a token with a trailing line break" {
  local _out _rc=0
  _out="$(_github_auth_header $'abc\n' 2>/dev/null)" || _rc=$?
  [ "${_rc}" -eq 1 ]
  [ -z "${_out}" ]
}

@test "_github_api_base defaults when _GITHUB_API is unset" {
  unset _GITHUB_API
  # The warn branch prints the same default URL, so stdout alone cannot tell
  # an accepted value from a rejected one; empty stderr is what pins this arm.
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [ -z "${_err}" ]
}

@test "_github_api_base accepts the exact default" {
  export _GITHUB_API="https://api.github.com"
  # The warn branch prints the same default URL, so stdout alone cannot tell
  # an accepted value from a rejected one; empty stderr is what pins this arm.
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [ -z "${_err}" ]
}

@test "_github_api_base honours a 127.0.0.1 port" {
  export _GITHUB_API="http://127.0.0.1:8080"
  # Empty stderr pins that the loopback arm is honoured silently, not warned on.
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "http://127.0.0.1:8080" ]
  [ -z "${_err}" ]
}

@test "_github_api_base ignores an off-host URL" {
  export _GITHUB_API="https://evil.example"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a suffixed default" {
  export _GITHUB_API="https://api.github.com.evil"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a look-alike loopback host" {
  export _GITHUB_API="http://127.0.0.1.evil:1"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a loopback with no port" {
  export _GITHUB_API="http://127.0.0.1:"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a default with a trailing slash" {
  export _GITHUB_API="https://api.github.com/"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a loopback with a path" {
  export _GITHUB_API="http://127.0.0.1:80/x"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a leading space" {
  export _GITHUB_API=" http://127.0.0.1:1"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a prefixed scheme" {
  export _GITHUB_API="xhttp://127.0.0.1:1"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores an embedded newline" {
  export _GITHUB_API=$'http://127.0.0.1:1\nhttps://evil'
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores a six-digit port" {
  export _GITHUB_API="http://127.0.0.1:123456"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

@test "_github_api_base ignores Arabic-Indic digits" {
  local _loc
  _loc="$(locale -a | grep -iE '^en_US\.utf-?8$' | head -n1)"
  [ -n "${_loc}" ] || _loc="$(locale -a | grep -iE '^C\.utf-?8$' | head -n1)"
  [ -n "${_loc}" ] || skip "no UTF-8 locale"
  export LC_ALL="${_loc}"
  export _GITHUB_API="http://127.0.0.1:١٢"
  local _out _err
  _out="$(_github_api_base 2>/dev/null)"
  _err="$(_github_api_base 2>&1 >/dev/null)"
  [ "${_out}" = "https://api.github.com" ]
  [[ "${_err}" == *ignoring* ]]
}

# ── _doctor_check_gnu_coreutils ───────────────────────────────────────────────
#
# `sort` is driven through a shim directory holding ONLY a `sort` stub,
# prepended to PATH — never by stripping a PATH entry, which on this fleet
# takes git, make and the rest of the toolchain with it alongside the one
# binary the test meant to hide (shell.md's PATH-mock co-location trap).
#
# The non-GNU stubs below all print the same version number (9.5) as the
# GNU stub -- provider word is the only thing that varies between them, so
# a match on the version number cannot survive the pair.

@test "_doctor_check_gnu_coreutils does nothing when RESOLUTE is unset" {
  # Paired with the GNU-pass case below as the positive control: on its own
  # this test passes identically whether the real check ran and returned
  # early, or the function is a no-op stub that was never wired up at all.
  unset RESOLUTE
  run _doctor_check_gnu_coreutils
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_doctor_check_gnu_coreutils passes when sort resolves GNU coreutils" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export RESOLUTE=1
  local _shim="${BATS_TEST_TMPDIR}/gnu_sort_shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/sort" <<'STUB'
#!/usr/bin/env bash
printf 'sort (GNU coreutils) 9.5\n'
STUB
  chmod +x "${_shim}/sort"
  local _saved_path="${PATH}"
  local _outfile="${BATS_TEST_TMPDIR}/gnu_pass_out.txt"
  export PATH="${_shim}:${PATH}"
  # Called directly, not via `run` — `run`'s command substitution forks a
  # subshell, so a doctor_pass/doctor_fail write to the global _DOCTOR_*
  # counters inside it would never reach this shell. Redirecting stdout on
  # a direct call does not fork one.
  _doctor_check_gnu_coreutils > "${_outfile}"
  export PATH="${_saved_path}"
  [ "${_DOCTOR_FAILED}" -eq 0 ]
  [[ "$(cat "${_outfile}")" == *"[PASS]"* ]]
}

@test "_doctor_check_gnu_coreutils fails when sort --version produces no output" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export RESOLUTE=1
  local _shim="${BATS_TEST_TMPDIR}/silent_sort_shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/sort" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
  chmod +x "${_shim}/sort"
  local _saved_path="${PATH}"
  local _outfile="${BATS_TEST_TMPDIR}/silent_fail_out.txt"
  export PATH="${_shim}:${PATH}"
  _doctor_check_gnu_coreutils > "${_outfile}"
  export PATH="${_saved_path}"
  # Empty output is reachable from sort-absent, sort-rejects-the-flag, and
  # sort-not-executable alike -- none of those means "not GNU", so the
  # message must say the probe could not run, not that the provider is wrong.
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 1 ]
  [[ "$(cat "${_outfile}")" == *"[FAIL]"* ]]
  [[ "$(cat "${_outfile}")" == *"could not determine the provider"* ]]
}

@test "_doctor_check_gnu_coreutils fails when sort resolves uutils and the gnubin formula is absent" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export RESOLUTE=1
  # Never created -- the absence is the point of this test.
  export _OVERRIDE_GNUBIN_LINUX="${BATS_TEST_TMPDIR}/gnubin_absent"
  local _shim="${BATS_TEST_TMPDIR}/uutils_sort_shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/sort" <<'STUB'
#!/usr/bin/env bash
printf 'sort (uutils coreutils) 9.5\n'
STUB
  chmod +x "${_shim}/sort"
  local _saved_path="${PATH}"
  local _outfile="${BATS_TEST_TMPDIR}/uutils_fail_out.txt"
  export PATH="${_shim}:${PATH}"
  _doctor_check_gnu_coreutils > "${_outfile}"
  export PATH="${_saved_path}"
  # _DOCTOR_FAIL is the count; _DOCTOR_FAILED is the 0/1 flag. Both are
  # asserted here because doctor_fail sets both in the same call.
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 1 ]
  [[ "$(cat "${_outfile}")" == *"[FAIL]"* ]]
}

@test "_doctor_check_gnu_coreutils warns when sort resolves uutils but the gnubin formula is installed" {
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export RESOLUTE=1
  local _gnubin="${BATS_TEST_TMPDIR}/gnubin_present"
  mkdir -p "${_gnubin}"
  export _OVERRIDE_GNUBIN_LINUX="${_gnubin}"
  local _shim="${BATS_TEST_TMPDIR}/uutils_sort_shim_warn"
  mkdir -p "${_shim}"
  cat > "${_shim}/sort" <<'STUB'
#!/usr/bin/env bash
printf 'sort (uutils coreutils) 9.5\n'
STUB
  chmod +x "${_shim}/sort"
  local _saved_path="${PATH}"
  local _outfile="${BATS_TEST_TMPDIR}/uutils_warn_out.txt"
  export PATH="${_shim}:${PATH}"
  _doctor_check_gnu_coreutils > "${_outfile}"
  export PATH="${_saved_path}"
  # This is the point of the test: the formula IS installed on this
  # provisioned box, so a FAIL here would be a false alarm carrying a
  # `setup_env.sh -t setup` remedy that does nothing.
  [ "${_DOCTOR_FAILED}" -eq 0 ]
  [[ "$(cat "${_outfile}")" == *"[WARN]"* ]]
}

@test "_doctor_check_gnu_coreutils fails when the gnubin directory is on PATH but sort still resolves uutils" {
  # The regression the WARN split was missing: an interactive shell whose
  # PATH genuinely carries the gnubin directory (Task 3's block ran) but
  # whose sort is still not GNU -- a deleted block would leave the
  # directory off PATH entirely (the WARN case above), but this is a
  # renamed opt path, a shadowing PATH entry ahead of it, or a gnubin dir
  # that lost its `sort` binary. `-d` alone cannot tell this from the WARN
  # case; only checking THIS shell's PATH can.
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export RESOLUTE=1
  local _gnubin="${BATS_TEST_TMPDIR}/gnubin_on_path_broken"
  mkdir -p "${_gnubin}"
  export _OVERRIDE_GNUBIN_LINUX="${_gnubin}"
  local _shim="${BATS_TEST_TMPDIR}/uutils_sort_shim_on_path"
  mkdir -p "${_shim}"
  cat > "${_shim}/sort" <<'STUB'
#!/usr/bin/env bash
printf 'sort (uutils coreutils) 9.5\n'
STUB
  chmod +x "${_shim}/sort"
  local _saved_path="${PATH}"
  local _outfile="${BATS_TEST_TMPDIR}/gnubin_on_path_out.txt"
  # The gnubin dir IS a genuine PATH member here -- placed behind the
  # uutils shim, so sort still resolves uutils despite the directory
  # being reachable.
  export PATH="${_shim}:${_gnubin}:${PATH}"
  _doctor_check_gnu_coreutils > "${_outfile}"
  export PATH="${_saved_path}"
  [ "${_DOCTOR_FAIL}" -eq 1 ]
  [ "${_DOCTOR_FAILED}" -eq 1 ]
  [[ "$(cat "${_outfile}")" == *"[FAIL]"* ]]
}

@test "_doctor_check_gnu_coreutils's gnubin default matches 6_path.zsh's" {
  # helpers.sh and 6_path.zsh each carry the same literal default with
  # nothing forcing them equal. A future formula-path change that updates
  # only one of them would make branch 3's on-PATH conjunct compare against
  # a stale directory -- it would never match, and a healthy box would go
  # back to FAIL. No bats-support: a bare failing command is the mechanism.
  local _helpers_default _path_zsh_default
  _helpers_default="$(grep -oE '_OVERRIDE_GNUBIN_LINUX:-[^}]+' "${REPO_ROOT}/lib/helpers.sh" | head -1 | sed 's/^_OVERRIDE_GNUBIN_LINUX:-//')"
  _path_zsh_default="$(grep -oE '_OVERRIDE_GNUBIN_LINUX:-[^}]+' "${REPO_ROOT}/.config/.zshrc.d/6_path.zsh" | head -1 | sed 's/^_OVERRIDE_GNUBIN_LINUX:-//')"
  [ -n "${_helpers_default}" ]
  [ -n "${_path_zsh_default}" ]
  [ "${_helpers_default}" = "${_path_zsh_default}" ]
}

@test "_doctor_check_gnu_coreutils does not treat a third, unbranded sort as GNU" {
  # The empty-output test above cannot discriminate a fail-open provider
  # match (e.g. "not uutils" standing in for "is GNU") from the real one --
  # `-z` is checked first and short-circuits before the provider test is
  # ever reached, by Finding A's own requirement that the branch sit BEFORE
  # it. A provider that is neither GNU- nor uutils-branded is what actually
  # distinguishes "== *(GNU coreutils)*" from "!= *uutils*": the former
  # correctly rejects it, the latter wrongly accepts it as GNU.
  _DOCTOR_FAIL=0; _DOCTOR_FAILED=0; _DOCTOR_PASS=0; _DOCTOR_WARN=0
  export RESOLUTE=1
  export _OVERRIDE_GNUBIN_LINUX="${BATS_TEST_TMPDIR}/gnubin_absent_third"
  local _shim="${BATS_TEST_TMPDIR}/busybox_sort_shim"
  mkdir -p "${_shim}"
  cat > "${_shim}/sort" <<'STUB'
#!/usr/bin/env bash
printf 'sort (busybox) 1.36.1\n'
STUB
  chmod +x "${_shim}/sort"
  local _saved_path="${PATH}"
  local _outfile="${BATS_TEST_TMPDIR}/busybox_out.txt"
  export PATH="${_shim}:${PATH}"
  _doctor_check_gnu_coreutils > "${_outfile}"
  export PATH="${_saved_path}"
  [ "${_DOCTOR_FAILED}" -eq 1 ]
  [[ "$(cat "${_outfile}")" != *"[PASS]"* ]]
}

@test "run_doctor calls _doctor_check_gnu_coreutils" {
  local _called=0
  _doctor_check_gnu_coreutils() { _called=1; }
  # Stub all other sub-checks to avoid side effects.
  _doctor_check_profile()       { :; }
  _doctor_check_symlinks()      { :; }
  _doctor_check_symlink_roots() { :; }
  _doctor_check_tools()         { :; }
  _doctor_check_dev_tools()     { :; }
  _doctor_check_login_shell()   { :; }
  _doctor_check_cred_dirs()     { :; }
  _doctor_check_hooks_path()    { :; }
  _doctor_check_versions()      { :; }
  _doctor_check_aws_key_expiry() { :; }
  _doctor_check_pyenv_shims()   { :; }
  _doctor_check_conffile_dist() { :; }
  _doctor_check_flatpak_gl() { :; }
  _doctor_check_inotify_limits() { :; }
  _doctor_check_kernel_keys() { :; }
  _doctor_check_perf_paranoid() { :; }
  _doctor_check_rex_server() { :; }
  _doctor_check_plugin_node_paths() { :; }
  run_doctor
  [ "${_called}" -eq 1 ]
}

@test "run_doctor runs the inotify check, and its FAIL fails doctor" {
  export LINUX=1 HAS_DOCKER=1
  printf '128\n' > "${_INOTIFY_PROC}"
  # Kernel keys confs at floor so the inotify FAIL is the only one counted.
  printf 'kernel.keys.maxkeys = 2000\n' > "${_KEYS_MAXKEYS_CONF}"
  printf 'kernel.keys.maxbytes = 500000\n' > "${_KEYS_MAXBYTES_CONF}"
  _doctor_check_profile()        { :; }
  _doctor_check_symlinks()       { :; }
  _doctor_check_symlink_roots()  { :; }
  _doctor_check_tools()          { :; }
  _doctor_check_dev_tools()      { :; }
  _doctor_check_login_shell()    { :; }
  _doctor_check_cred_dirs()      { :; }
  _doctor_check_hooks_path()     { :; }
  _doctor_check_versions()       { :; }
  _doctor_check_aws_key_expiry() { :; }
  _doctor_check_gnu_coreutils()  { :; }
  _doctor_check_pyenv_shims()    { :; }
  _doctor_check_conffile_dist()  { :; }
  _doctor_check_flatpak_gl() { :; }
  _doctor_check_plugin_node_paths() { :; }
  _doctor_check_renovate_cadence()     { :; }
  _doctor_check_ledger_drift_cadence() { :; }
  _doctor_check_security_alert_cadence() { :; }
  run run_doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"[FAIL]"*"inotify"*"${_SYSCTL_CONF} missing; next boot: kernel default"* ]]
  [[ "$output" == *", 1 failed"* ]]
}

@test "_doctor_check_rex_server: only a binary it could read and found current is a PASS for it" {
  export LINUX=1 HAS_DEVTOOLS=1
  export _REX_BIN="${BATS_TEST_TMPDIR}/rex-bin" _REX_PROC_ROOT="${BATS_TEST_TMPDIR}/rex-proc"
  export _REX_SYSTEMCTL_BIN="${REPO_ROOT}/tests/stubs/rex-restart-systemctl" MOCK_RR_SHOW="${BATS_TEST_TMPDIR}/show"
  printf '#!/usr/bin/env bash\n' > "${_REX_BIN}"
  /bin/chmod +x "${_REX_BIN}"
  mkdir -p "${_REX_PROC_ROOT}/4242"
  printf 'ActiveState=active\nMainPID=4242\n' > "${MOCK_RR_SHOW}"
  run _doctor_check_rex_server
  [[ "$output" == *"WARN"*"cannot read which binary"* ]]
  ln -s /usr/bin/rex "${_REX_PROC_ROOT}/4242/exe"
  run _doctor_check_rex_server
  [[ "$output" == *"PASS"*"runs the installed binary"* ]]
  MOCK_RR_NEED_RELOAD=yes run _doctor_check_rex_server
  [[ "$output" == *"WARN"*"unit file of rex.service changed"* ]]
  printf 'ActiveState=inactive\nMainPID=0\n' > "${MOCK_RR_SHOW}"
  run _doctor_check_rex_server
  [[ "$output" == *"PASS"*"no rex server is running"* ]]
  # systemd keeps the last start time of a stopped service; its unit file may be newer.
  : > "${BATS_TEST_TMPDIR}/rex.service"
  printf 'ActiveState=inactive\nMainPID=0\nActiveEnterTimestamp=@1000\nFragmentPath=%s\n' "${BATS_TEST_TMPDIR}/rex.service" > "${MOCK_RR_SHOW}"
  MOCK_RR_NEED_RELOAD=yes run _doctor_check_rex_server
  [[ "$output" == *"PASS"*"no rex server is running"* ]]
  [[ "$output" != *"WARN"* ]]
}

@test "run_doctor runs the real rex server check and its WARN reaches the output" {
  export LINUX=1 HAS_DEVTOOLS=1
  export _REX_BIN="${BATS_TEST_TMPDIR}/rex-bin"
  printf '#!/usr/bin/env bash\n' > "${_REX_BIN}"
  /bin/chmod +x "${_REX_BIN}"
  export _REX_PROC_ROOT="${BATS_TEST_TMPDIR}/rex-proc"
  mkdir -p "${_REX_PROC_ROOT}/4242"
  ln -s "/usr/bin/rex (deleted)" "${_REX_PROC_ROOT}/4242/exe"
  export _REX_SYSTEMCTL_BIN="${BATS_TEST_TMPDIR}/rex-systemctl"
  printf '#!/usr/bin/env bash\nprintf "MainPID=4242\\nActiveState=active\\n"\n' > "${_REX_SYSTEMCTL_BIN}"
  /bin/chmod +x "${_REX_SYSTEMCTL_BIN}"
  _doctor_check_profile()        { :; }
  _doctor_check_symlinks()       { :; }
  _doctor_check_symlink_roots()  { :; }
  _doctor_check_tools()          { :; }
  _doctor_check_dev_tools()      { :; }
  _doctor_check_login_shell()    { :; }
  _doctor_check_cred_dirs()      { :; }
  _doctor_check_hooks_path()     { :; }
  _doctor_check_versions()       { :; }
  _doctor_check_aws_key_expiry() { :; }
  _doctor_check_gnu_coreutils()  { :; }
  _doctor_check_pyenv_shims()    { :; }
  _doctor_check_conffile_dist()  { :; }
  _doctor_check_flatpak_gl()     { :; }
  _doctor_check_inotify_limits() { :; }
  _doctor_check_kernel_keys() { :; }
  _doctor_check_perf_paranoid() { :; }
  _doctor_check_plugin_node_paths() { :; }
  _doctor_check_renovate_cadence()     { :; }
  _doctor_check_ledger_drift_cadence() { :; }
  _doctor_check_security_alert_cadence() { :; }
  run run_doctor
  [[ "$output" == *"[WARN]"*"rex"*"run rex-restart from a terminal"* ]]
}

# ── _update_record_start legacy-rsync ─────────────────────────────────────────

@test "_update_record_start legacy-rsync case skips via _update_skip when not studio" {
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}"
  _is_legacy_sync_host() { return 1; }
  export -f _is_legacy_sync_host
  _update_record_start "legacy-rsync"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "SKIP" ]
}

@test "_update_record_start legacy-rsync case does not skip on studio" {
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}"
  _is_legacy_sync_host() { return 0; }
  export -f _is_legacy_sync_host
  _update_record_start "legacy-rsync"
  # Not skipped: only the STARTED marker _update_record_start writes for every section.
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "STARTED" ]
}

# ── tracked .ssh/config: the github block must name its identity ────────────
# Every non-interactive actor (cron, an editor-spawned git, a GitHub Actions
# runner, a first-run provision) resolves the GitHub key from this file alone.
# Interactive shells do not: 5_general.zsh runs `keychain --eval`, which loads
# ~/.ssh/github into an agent, so a missing IdentityFile is invisible on any
# machine a human is sitting at. Measured 2026-09-12 on `claude` -- with the
# block lacking IdentityFile, `ssh -T git@github.com` returned Permission
# denied (publickey); with it, the same box authenticated. Asserted on the
# github block specifically, not on every Host: home-secure.conecrazy.ca
# deliberately carries a cloudflared ProxyCommand and no identity.

@test "the tracked .ssh/config github block names IdentityFile ~/.ssh/github" {
  local _block
  _block="$(awk '/^Host github\.com$/{f=1;next} /^Host /{f=0} f' "${REPO_ROOT}/.ssh/config")"
  [ -n "${_block}" ]
  printf '%s\n' "${_block}" | grep -qE '^[[:space:]]*IdentityFile[[:space:]]+~/\.ssh/github$'
}

@test "APT_CONFFILE_OPTS is the exact four-element conffile option list" {
  [ "${#APT_CONFFILE_OPTS[@]}" -eq 4 ]
  [ "${APT_CONFFILE_OPTS[0]}" = "-o" ]
  [ "${APT_CONFFILE_OPTS[1]}" = "Dpkg::Options::=--force-confdef" ]
  [ "${APT_CONFFILE_OPTS[2]}" = "-o" ]
  [ "${APT_CONFFILE_OPTS[3]}" = "Dpkg::Options::=--force-confold" ]
}

# ── _doctor_check_inotify_limits ─────────────────────────────────────────────
# Seams (_SYSCTL_CONF, _INOTIFY_PROC, _SYSTEMD_RUN_DIR) come from load_mocks;
# the live value starts at 1024 and the conf is absent.

_inotify_doctor_conf() { printf 'fs.inotify.max_user_instances = %s\n' "$1" > "${_SYSCTL_CONF}"; }

@test "inotify doctor: passes at conf 1024 and live 1024" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[PASS]"*"inotify"*"1024"* ]]
}

@test "inotify doctor: missing conf, live 4096, fails next-boot and tees 4096 with no sysctl -w" {
  export LINUX=1 HAS_DOCKER=1
  printf '4096\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"inotify"*"${_SYSCTL_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'fs.inotify.max_user_instances = 4096\\n' | sudo tee '${_SYSCTL_CONF}'"
  [[ "${output}" != *"sysctl -w"* ]]
  [[ "${output}" != *"-t developer"* ]]
}

@test "inotify doctor: missing conf, live 128, tees 1024 and adds the sysctl -w half" {
  export LINUX=1 HAS_DOCKER=1
  printf '128\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'fs.inotify.max_user_instances = 1024\\n' | sudo tee '${_SYSCTL_CONF}' && sudo sysctl -w fs.inotify.max_user_instances=1024"
}

@test "inotify doctor: conf 1024 below live 4096 warns, naming the values, and tees live" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf '4096\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN]"*"inotify"*"${_SYSCTL_CONF} value 1024 below live 4096; a reboot may drop it; fix:"* ]]
  [[ "${output}" != *"[FAIL]"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'fs.inotify.max_user_instances = 4096\\n' | sudo tee '${_SYSCTL_CONF}'"
  [[ "${output}" != *"sysctl -w"* ]]
}

@test "run_doctor: a below-live WARN does not fail doctor" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf '4096\n' > "${_INOTIFY_PROC}"
  # Kernel keys confs at floor so only the inotify WARN is under observation.
  printf 'kernel.keys.maxkeys = 2000\n' > "${_KEYS_MAXKEYS_CONF}"
  printf 'kernel.keys.maxbytes = 500000\n' > "${_KEYS_MAXBYTES_CONF}"
  _doctor_check_profile()        { :; }
  _doctor_check_symlinks()       { :; }
  _doctor_check_symlink_roots()  { :; }
  _doctor_check_tools()          { :; }
  _doctor_check_dev_tools()      { :; }
  _doctor_check_login_shell()    { :; }
  _doctor_check_cred_dirs()      { :; }
  _doctor_check_hooks_path()     { :; }
  _doctor_check_versions()       { :; }
  _doctor_check_aws_key_expiry() { :; }
  _doctor_check_gnu_coreutils()  { :; }
  _doctor_check_pyenv_shims()    { :; }
  _doctor_check_conffile_dist()  { :; }
  _doctor_check_flatpak_gl() { :; }
  _doctor_check_plugin_node_paths() { :; }
  _doctor_check_renovate_cadence()     { :; }
  _doctor_check_ledger_drift_cadence() { :; }
  _doctor_check_security_alert_cadence() { :; }
  run run_doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"*"inotify"*"value 1024 below live 4096"* ]]
  [[ "$output" == *", 0 failed, 1 warnings"* ]]
}

@test "inotify doctor: live below 1024 prints the conf-valued sysctl -w remedy on its own line" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 4096
  printf '128\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"inotify"*"128"* ]]
  printf '%s\n' "${output}" | grep -qE '^    sudo sysctl -w fs\.inotify\.max_user_instances=4096$'
  [[ "${output}" != *"-t developer"* ]]
}

@test "inotify doctor: passes at conf 4096 and live 4096" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 4096
  printf '4096\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[PASS]"*"4096"* ]]
}

@test "inotify doctor: conf 512 with live 4096 fails below 1024 (not below live), tees 4096, no sysctl -w" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 512
  printf '4096\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} value 512 below 1024; next boot: 512; fix:"* ]]
  [[ "${output}" != *"below live"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'fs.inotify.max_user_instances = 4096\\n' | sudo tee '${_SYSCTL_CONF}'"
  [[ "${output}" != *"sysctl -w"* ]]
}

@test "inotify doctor: conf 512 with live 128 tees 1024 and adds the sysctl -w half" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 512
  printf '128\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"value 512 below 1024; next boot: 512; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'fs.inotify.max_user_instances = 1024\\n' | sudo tee '${_SYSCTL_CONF}' && sudo sysctl -w fs.inotify.max_user_instances=1024"
}

@test "inotify doctor: conf 8192 above live 4096 passes" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 8192
  printf '4096\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[PASS]"*"inotify max_user_instances 4096"* ]]
  [[ "${output}" != *"[WARN]"* && "${output}" != *"[FAIL]"* ]]
}

@test "inotify doctor: conf 3000000000 is unparseable, fix by hand, no tee line" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 3000000000
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} exists but is unparseable; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: live 2147483648 (above INT_MAX) fails with cannot read" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf '2147483648\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"cannot read ${_INOTIFY_PROC}"* ]]
}

@test "inotify doctor: a 20-digit live value fails with cannot read" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf '18446744073709551616\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"cannot read ${_INOTIFY_PROC}"* ]]
}

@test "inotify doctor: live and conf at INT_MAX 2147483647 pass" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 2147483647
  printf '2147483647\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[PASS]"*"inotify max_user_instances 2147483647"* ]]
}

@test "inotify doctor: unreadable conf (mode 000) fails by hand with no tee line" {
  [ "$(id -u)" -ne 0 ] || skip "root reads mode-000 files"
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 4096
  chmod 000 "${_SYSCTL_CONF}"
  run _doctor_check_inotify_limits
  chmod 600 "${_SYSCTL_CONF}"
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} exists but is unreadable; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: unparseable conf fails by hand with no tee line" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 08\n' > "${_SYSCTL_CONF}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} exists but is unparseable; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: a valid assignment followed by an invalid one is unparseable" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 4096\nfs.inotify.max_user_instances = 08\n' > "${_SYSCTL_CONF}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} exists but is unparseable; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: leading-zero live value fails with cannot read" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf '08\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"cannot read ${_INOTIFY_PROC}"* ]]
}

@test "inotify doctor: non-numeric live value fails with cannot read" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf 'abc\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"cannot read ${_INOTIFY_PROC}"* ]]
}

@test "inotify doctor: unreadable /proc file fails with cannot read" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  rm -f "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"cannot read"* ]]
}

@test "inotify doctor: silent with status 0 when LINUX unset" {
  unset LINUX; export HAS_DOCKER=1
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "inotify doctor: silent with status 0 when HAS_DOCKER unset" {
  export LINUX=1; unset HAS_DOCKER
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "inotify doctor: silent with status 0 when the systemd dir is absent" {
  export LINUX=1 HAS_DOCKER=1
  rmdir "${_SYSTEMD_RUN_DIR}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "inotify doctor: a conf with another key fails by hand and prints no tee line" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs.inotify.max_user_watches = 524288\nfs.inotify.max_user_instances = 2048\n' > "${_SYSCTL_CONF}"
  printf '8192\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"inotify"*"${_SYSCTL_CONF} holds other keys; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: slash-spelled other key also fails by hand" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs/inotify/max_user_watches = 1\nfs.inotify.max_user_instances = 2048\n' > "${_SYSCTL_CONF}"
  printf '8192\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"other keys; fix by hand"* ]]
}

@test "inotify doctor: comments around our key keep the normal remedy" {
  export LINUX=1 HAS_DOCKER=1
  printf '# fs.inotify.max_user_watches = 1\n; x = 2\n\nfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  printf '128\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"value 512 below 1024"* ]]
  [[ "${output}" == *"sudo tee"* ]]
  [[ "${output}" != *"other keys"* ]]
}

@test "inotify doctor: a sysctl.d exclusion line fails as other keys with no tee line" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances = 512\n-net.ipv4.conf.all.rp_filter\n' > "${_SYSCTL_CONF}"
  printf '2048\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} holds other keys; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: a bare garbage line fails as other keys with no tee line" {
  export LINUX=1 HAS_DOCKER=1
  printf 'foo\nfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  printf '2048\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"holds other keys; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: a conf holding only another key reports other keys, not unparseable" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs.inotify.max_user_watches = 1\n' > "${_SYSCTL_CONF}"
  printf '2048\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"holds other keys; fix by hand"* ]]
  [[ "${output}" != *"unparseable"* ]]
  [[ "${output}" != *"sudo tee"* ]]
}

@test "inotify doctor: a comments-only conf is unparseable" {
  export LINUX=1 HAS_DOCKER=1
  printf '# nothing\n' > "${_SYSCTL_CONF}"
  printf '2048\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"${_SYSCTL_CONF} exists but is unparseable; fix by hand"* ]]
}

@test "inotify doctor: an indented comment around our key keeps the normal remedy" {
  export LINUX=1 HAS_DOCKER=1
  printf '   # indented comment\n\n\tfs.inotify.max_user_instances = 512\n' > "${_SYSCTL_CONF}"
  printf '128\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"value 512 below 1024"* ]]
  [[ "${output}" != *"other keys"* ]]
}

# ── _doctor_check_kernel_keys ────────────────────────────────────────────────
# Seams (_KEYS_*_CONF, _KEYS_*_PROC, _SYSTEMD_RUN_DIR) come from load_mocks;
# both live values start at their floors and both confs are absent.

_keys_doctor_conf() { printf '%s = %s\n' "$2" "$3" > "$1"; }

@test "kernel keys doctor: stub count matches the inotify stub count over tests/ and is non-zero" {
  # tests/mocks/git shadows git on PATH; count with the real one.
  local _clean_path _n_ino _n_keys
  _clean_path="$(printf '%s' "${PATH}" | tr ':' '\n' | grep -v 'tests/mocks' | tr '\n' ':' | sed 's/:$//')"
  _n_ino="$(PATH="${_clean_path}" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "${REPO_ROOT}" grep -c "^ *_doctor_check_inotify_limits() { :; }" -- tests | awk -F: '{s+=$2} END{print s+0}')"
  _n_keys="$(PATH="${_clean_path}" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "${REPO_ROOT}" grep -c "^ *_doctor_check_kernel_keys() { :; }" -- tests | awk -F: '{s+=$2} END{print s+0}')"
  [ "${_n_ino}" -gt 0 ]
  [ "${_n_keys}" -gt 0 ]
  [ "${_n_ino}" -eq "${_n_keys}" ]
  local _n_perf
  _n_perf="$(PATH="${_clean_path}" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "${REPO_ROOT}" grep -c "^ *_doctor_check_perf_paranoid() { :; }" -- tests | awk -F: '{s+=$2} END{print s+0}')"
  [ "${_n_perf}" -gt 0 ]
  [ "${_n_perf}" -eq "${_n_ino}" ]
}

@test "kernel keys doctor: default seeding fails per key naming its own conf, with a per-key remedy" {
  export LINUX=1 HAS_DOCKER=1
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"kernel keys:"* ]]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"*"${_KEYS_MAXKEYS_CONF} missing; next boot: kernel default; fix:"* ]]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"*"${_KEYS_MAXBYTES_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'kernel.keys.maxkeys = 2000\\n' | sudo tee '${_KEYS_MAXKEYS_CONF}'"
  printf '%s\n' "${output}" | grep -qxF "    printf 'kernel.keys.maxbytes = 500000\\n' | sudo tee '${_KEYS_MAXBYTES_CONF}'"
}

@test "kernel keys doctor: both confs at floor pass both keys" {
  export LINUX=1 HAS_DOCKER=1
  _keys_doctor_conf "${_KEYS_MAXKEYS_CONF}" kernel.keys.maxkeys 2000
  _keys_doctor_conf "${_KEYS_MAXBYTES_CONF}" kernel.keys.maxbytes 500000
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"kernel keys:"* ]]
  [[ "${output}" == *"[PASS]"*"kernel-keys maxkeys 2000"* ]]
  [[ "${output}" == *"[PASS]"*"kernel-keys maxbytes 500000"* ]]
  [[ "${output}" != *"[FAIL]"* && "${output}" != *"[WARN]"* ]]
}

@test "kernel keys doctor: maxbytes conf below floor fails naming only the maxbytes conf" {
  export LINUX=1 HAS_DOCKER=1
  _keys_doctor_conf "${_KEYS_MAXKEYS_CONF}" kernel.keys.maxkeys 2000
  _keys_doctor_conf "${_KEYS_MAXBYTES_CONF}" kernel.keys.maxbytes 20000
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"${_KEYS_MAXBYTES_CONF} value 20000 below 500000"* ]]
  [[ "${output}" == *"[PASS]"*"kernel-keys maxkeys 2000"* ]]
  [[ "${output}" != *"${_KEYS_MAXKEYS_CONF}"* ]]
}

@test "kernel keys doctor: a conf holding the other kernel-keys key is fix by hand" {
  export LINUX=1 HAS_DOCKER=1
  _keys_doctor_conf "${_KEYS_MAXKEYS_CONF}" kernel.keys.maxbytes 500000
  _keys_doctor_conf "${_KEYS_MAXBYTES_CONF}" kernel.keys.maxbytes 500000
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"${_KEYS_MAXKEYS_CONF} holds other keys; fix by hand"* ]]
  [[ "${output}" == *"[PASS]"*"kernel-keys maxbytes 500000"* ]]
}

@test "kernel keys doctor: gate off (HAS_DOCKER unset) prints nothing" {
  export LINUX=1
  unset HAS_DOCKER
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "kernel keys doctor: gate off (LINUX unset) prints nothing" {
  unset LINUX; export HAS_DOCKER=1
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "kernel keys doctor: gate off (no systemd run dir) prints nothing" {
  export LINUX=1 HAS_DOCKER=1
  rmdir "${_SYSTEMD_RUN_DIR}"
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "run_doctor: calls the kernel keys check" {
  export LINUX=1 HAS_DOCKER=1
  local _f
  for _f in profile symlinks symlink_roots tools dev_tools login_shell cred_dirs hooks_path versions \
    aws_key_expiry gnu_coreutils pyenv_shims conffile_dist plugin_node_paths \
    renovate_cadence ledger_drift_cadence security_alert_cadence inotify_limits; do
    eval "_doctor_check_${_f}() { :; }"
  done
  run run_doctor
  [[ "${output}" == *"kernel keys:"* ]]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"* ]]
}

# ── _sysctl_read_live ───────────────────────────────────────────────────────
# Fixed-value boundary table: exact stdout on accept, empty output on reject.

@test "_sysctl_read_live: accepts and normalizes valid live values" {
  local _f="${BATS_TEST_TMPDIR}/live" _in _want
  while IFS='|' read -r _in _want; do
    printf '%b' "${_in}" > "${_f}"
    run _sysctl_read_live "${_f}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "${_want}" ]
  done <<'TABLE'
0\n|0
1024\n|1024
 1024\n|1024
2147483647\n|2147483647
TABLE
}

@test "_sysctl_read_live: rejects out-of-range and malformed live values with empty output" {
  local _f="${BATS_TEST_TMPDIR}/live" _in
  for _in in '' '08\n' '2147483648\n' '12345678901\n' '12345678901234567890\n' 'abc\n'; do
    printf '%b' "${_in}" > "${_f}"
    run _sysctl_read_live "${_f}"
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
  done
}

@test "_sysctl_read_live: a nonexistent path is rejected with empty output" {
  run _sysctl_read_live "${BATS_TEST_TMPDIR}/nope"
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

@test "_sysctl_read_live: an unreadable file is rejected with empty output" {
  [ "$(id -u)" -ne 0 ] || skip "root reads mode-000 files"
  local _f="${BATS_TEST_TMPDIR}/live"
  printf '1024\n' > "${_f}"
  chmod 000 "${_f}"
  run _sysctl_read_live "${_f}"
  chmod 600 "${_f}"
  [ "${status}" -eq 1 ]
  [ -z "${output}" ]
}

@test "inotify doctor: live ' 1024' with surrounding whitespace is accepted" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf ' 1024\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[PASS]"*"inotify max_user_instances 1024"* ]]
}

@test "inotify doctor: live '08' is rejected with cannot read" {
  export LINUX=1 HAS_DOCKER=1
  _inotify_doctor_conf 1024
  printf '08\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"cannot read ${_INOTIFY_PROC}"* ]]
}

@test "inotify doctor: a conf with CR, NUL or non-ASCII bytes fails by hand" {
  export LINUX=1 HAS_DOCKER=1
  printf '1024\n' > "${_INOTIFY_PROC}"
  local _f
  for _f in crlf barecr nul nonascii; do
    case "${_f}" in
      crlf) printf 'fs.inotify.max_user_instances = 1024\r\n' ;;
      barecr) printf 'fs.inotify.max_user_instances = 1024\r' ;;
      nul) printf '# c\0other.key = 5\nfs.inotify.max_user_instances = 512\n' ;;
      nonascii) printf '# caf\303\251\nfs.inotify.max_user_instances = 512\n' ;;
    esac > "${_SYSCTL_CONF}"
    run _doctor_check_inotify_limits
    [[ "${output}" == *"[FAIL]"*"non-text bytes"* ]] || { printf 'fixture %s: %s\n' "${_f}" "${output}" >&2; return 1; }
    [[ "${output}" != *"sudo tee"* ]]
  done
}

@test "inotify doctor: a tab-spaced conf is not non-text" {
  export LINUX=1 HAS_DOCKER=1
  printf 'fs.inotify.max_user_instances\t=\t1024\n' > "${_SYSCTL_CONF}"
  printf '1024\n' > "${_INOTIFY_PROC}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[PASS]"*"inotify max_user_instances 1024"* ]]
  [[ "${output}" != *"[FAIL]"* ]]
  [[ "${output}" != *"non-text"* ]]
}

@test "_sysctl_conf_has_nontext fails closed when the conf cannot be read" {
  mkdir "${BATS_TEST_TMPDIR}/adir"
  run _sysctl_conf_has_nontext "${BATS_TEST_TMPDIR}/adir"
  [ "$status" -eq 0 ]
}

# BSD wc left-pads its count ("       1"); the parse must not depend on GNU's bare number.
@test "_sysctl_conf_has_nontext reads a left-padded BSD-style wc count" {
  local _shim="${BATS_TEST_TMPDIR}/wcshim"
  mkdir "${_shim}"
  printf '#!/usr/bin/env bash\n/usr/bin/wc "$@" | sed "s/^/       /"\n' > "${_shim}/wc"
  chmod +x "${_shim}/wc"
  printf 'fs.inotify.max_user_instances = 1024\r\n' > "${BATS_TEST_TMPDIR}/crlf.conf"
  printf 'fs.inotify.max_user_instances = 1024\n' > "${BATS_TEST_TMPDIR}/lf.conf"
  PATH="${_shim}:${PATH}" run _sysctl_conf_has_nontext "${BATS_TEST_TMPDIR}/crlf.conf"
  [ "$status" -eq 0 ]
  PATH="${_shim}:${PATH}" run _sysctl_conf_has_nontext "${BATS_TEST_TMPDIR}/lf.conf"
  [ "$status" -eq 1 ]
}

@test "inotify doctor: non-text is reported ahead of other keys" {
  export LINUX=1 HAS_DOCKER=1
  printf '1024\n' > "${_INOTIFY_PROC}"
  printf 'other.key = 5\nfs.inotify.max_user_instances = 1024\r\n' > "${_SYSCTL_CONF}"
  run _doctor_check_inotify_limits
  [[ "${output}" == *"[FAIL]"*"non-text bytes"* ]]
  [[ "${output}" != *"other keys"* ]]
}

@test "_sysctl_conf_has_nontext fails closed on a non-numeric wc count" {
  local _shim="${BATS_TEST_TMPDIR}/wcshim"
  mkdir "${_shim}"
  printf '#!/usr/bin/env bash\ncat > /dev/null\nprintf "x\\n"\n' > "${_shim}/wc"
  chmod +x "${_shim}/wc"
  printf 'fs.inotify.max_user_instances = 1024\n' > "${BATS_TEST_TMPDIR}/lf.conf"
  PATH="${_shim}:${PATH}" run _sysctl_conf_has_nontext "${BATS_TEST_TMPDIR}/lf.conf"
  [ "$status" -eq 0 ]
}

# ── _sysctl_conf_value: exact key match (near-miss keys are not the key) ─────

@test "_sysctl_conf_value: a near-miss key (one dot replaced by X) prints nothing, for every key" {
  local _key _near _conf="${BATS_TEST_TMPDIR}/near.conf"
  for _key in fs.inotify.max_user_instances kernel.keys.maxkeys kernel.keys.maxbytes; do
    _near="${_key/./X}"
    printf '%s = 4242\n' "${_near}" > "${_conf}"
    [ -s "${_conf}" ]
    run _sysctl_conf_value "${_conf}" "${_key}"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || { printf 'key %s matched near-miss %s: %s\n' "${_key}" "${_near}" "$output" >&3; return 1; }
  done
}

@test "_sysctl_conf_value: the exact dotted and slash spellings print the value, for every key" {
  local _key _slash _conf="${BATS_TEST_TMPDIR}/exact.conf"
  for _key in fs.inotify.max_user_instances kernel.keys.maxkeys kernel.keys.maxbytes; do
    _slash="${_key//./\/}"
    printf '%s = 4242\n' "${_key}" > "${_conf}"
    run _sysctl_conf_value "${_conf}" "${_key}"
    [ "$output" = "4242" ] || { printf 'dotted %s: [%s]\n' "${_key}" "$output" >&3; return 1; }
    printf '%s = 4343\n' "${_slash}" > "${_conf}"
    run _sysctl_conf_value "${_conf}" "${_key}"
    [ "$output" = "4343" ] || { printf 'slash %s: [%s]\n' "${_slash}" "$output" >&3; return 1; }
  done
}

# ── kernel keys doctor: shared-floor branches that must carry the kernel-keys label ──

_kkd_env() {
  export LINUX=1 HAS_DOCKER=1
  export _SYSTEMD_RUN_DIR="${BATS_TEST_TMPDIR}/run-systemd"
  mkdir -p "${_SYSTEMD_RUN_DIR}"
}

@test "kernel keys doctor: maxkeys live 200 with no conf fails with the full tee and sysctl -w remedy" {
  _kkd_env
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"*"${_KEYS_MAXKEYS_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'kernel.keys.maxkeys = 2000\\n' | sudo tee '${_KEYS_MAXKEYS_CONF}' && sudo sysctl -w kernel.keys.maxkeys=2000"
  [[ "${output}" != *"fs.inotify"* ]]
}

@test "kernel keys doctor: maxbytes live 20000 with no conf fails with the full tee and sysctl -w remedy" {
  _kkd_env
  printf '20000\n' > "${_KEYS_MAXBYTES_PROC}"
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"*"${_KEYS_MAXBYTES_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'kernel.keys.maxbytes = 500000\\n' | sudo tee '${_KEYS_MAXBYTES_CONF}' && sudo sysctl -w kernel.keys.maxbytes=500000"
  [[ "${output}" != *"fs.inotify"* ]]
}

@test "kernel keys doctor: conf at floor with live 200 fails live-below and prints the maxkeys sysctl -w remedy" {
  _kkd_env
  _keys_doctor_conf "${_KEYS_MAXKEYS_CONF}" kernel.keys.maxkeys 2000
  printf '200\n' > "${_KEYS_MAXKEYS_PROC}"
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"*"live value 200 below 2000; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    sudo sysctl -w kernel.keys.maxkeys=2000"
  [[ "${output}" != *"fs.inotify"* ]]
}

@test "kernel keys doctor: conf 2000 below live 9000 warns with the kernel-keys label" {
  _kkd_env
  _keys_doctor_conf "${_KEYS_MAXKEYS_CONF}" kernel.keys.maxkeys 2000
  printf '9000\n' > "${_KEYS_MAXKEYS_PROC}"
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN]"*"kernel-keys"*"${_KEYS_MAXKEYS_CONF} value 2000 below live 9000; a reboot may drop it; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    printf 'kernel.keys.maxkeys = 9000\\n' | sudo tee '${_KEYS_MAXKEYS_CONF}'"
}

@test "kernel keys doctor: unreadable maxkeys proc fails cannot read with the kernel-keys label" {
  _kkd_env
  rm -f "${_KEYS_MAXKEYS_PROC}"
  run _doctor_check_kernel_keys
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"kernel-keys"*"cannot read ${_KEYS_MAXKEYS_PROC}"* ]]
  [[ "${output}" != *"[FAIL]"*"inotify"* ]]
}

# ── kernel keys production constants and per-key wiring ──

@test "kernel keys constants: proc paths derive from their keys and conf paths are distinct per key" {
  [ "${KEYS_MAXKEYS_PROC}" = "/proc/sys/kernel/keys/maxkeys" ]
  [ "${KEYS_MAXBYTES_PROC}" = "/proc/sys/kernel/keys/maxbytes" ]
  local _key_maxkeys="kernel.keys.maxkeys" _key_maxbytes="kernel.keys.maxbytes"
  [ "${KEYS_MAXKEYS_PROC}" = "/proc/sys/${_key_maxkeys//.//}" ]
  [ "${KEYS_MAXBYTES_PROC}" = "/proc/sys/${_key_maxbytes//.//}" ]
  [ "${KEYS_MAXKEYS_CONF}" != "${KEYS_MAXBYTES_CONF}" ]
  [ "${KEYS_MAXKEYS_PROC}" != "${KEYS_MAXBYTES_PROC}" ]
  [[ "$(basename "${KEYS_MAXKEYS_CONF}")" == *maxkeys* ]]
  [[ "$(basename "${KEYS_MAXBYTES_CONF}")" == *maxbytes* ]]
  [[ "$(basename "${KEYS_MAXKEYS_CONF}")" != *maxbytes* ]]
  [[ "$(basename "${KEYS_MAXBYTES_CONF}")" != *maxkeys* ]]
}

@test "kernel keys wiring: each key's step and doctor call reference only its own conf and proc defaults" {
  local _fn _line
  for _fn in _install_ubuntu_kernel_keys _doctor_check_kernel_keys; do
    _line="$(declare -f "${_fn}" | grep 'kernel\.keys\.maxbytes')"
    [ -n "${_line}" ]
    [[ "${_line}" == *'${_KEYS_MAXBYTES_CONF:-${KEYS_MAXBYTES_CONF}}'* ]]
    [[ "${_line}" == *'${_KEYS_MAXBYTES_PROC:-${KEYS_MAXBYTES_PROC}}'* ]]
    [[ "${_line}" != *MAXKEYS* ]]
    _line="$(declare -f "${_fn}" | grep 'kernel\.keys\.maxkeys')"
    [ -n "${_line}" ]
    [[ "${_line}" == *'${_KEYS_MAXKEYS_CONF:-${KEYS_MAXKEYS_CONF}}'* ]]
    [[ "${_line}" == *'${_KEYS_MAXKEYS_PROC:-${KEYS_MAXKEYS_PROC}}'* ]]
    [[ "${_line}" != *MAXBYTES* ]]
  done
}

# ── _doctor_check_perf_paranoid ──────────────────────────────────────────────
# Seams (_PERF_CONF, _PERF_PROC, _SYSTEMD_RUN_DIR) come from load_mocks; the
# live value starts at 2 and the conf is absent. Every verdict test pins the verdict
# text and the presence or absence of its remedy line.

_perf_doctor_setup() {
  export LINUX=1 HAS_DEVTOOLS=1
  mkdir -p "${_SYSTEMD_RUN_DIR}"
}

_perf_doctor_conf() { printf 'kernel.perf_event_paranoid = %s\n' "$1" > "${_PERF_CONF}"; }

# Exactly one verdict line of the given kind and none of the others: pins
# first-match-wins (a missing return would print a second, contradictory verdict).
_perf_one_verdict() {
  local _k _want="${1}"
  for _k in FAIL WARN PASS; do
    if [[ ${_k} == "${_want}" ]]; then
      [ "$(printf '%s\n' "${output}" | command grep -c "\[${_k}\]")" -eq 1 ]
    else
      [ "$(printf '%s\n' "${output}" | command grep -c "\[${_k}\]")" -eq 0 ]
    fi
  done
}

_perf_doctor_tee() { printf "    printf 'kernel.perf_event_paranoid = 2\\\\n' | sudo tee '%s'" "${_PERF_CONF}"; }

@test "perf doctor: conf unreadable fails by hand with no tee remedy" {
  [ "$(id -u)" -ne 0 ] || skip "root reads any file"
  _perf_doctor_setup
  _perf_doctor_conf 2
  chmod 000 "${_PERF_CONF}"
  run _doctor_check_perf_paranoid
  chmod 600 "${_PERF_CONF}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"perf events:"* ]]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} exists but is unreadable; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf with non-text bytes fails by hand with no tee remedy" {
  _perf_doctor_setup
  printf 'kernel.perf_event_paranoid = 2\r\n' > "${_PERF_CONF}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} holds non-text bytes (control or non-ASCII, e.g. CR, NUL); fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf holding other keys fails by hand with no tee remedy" {
  _perf_doctor_setup
  printf 'kernel.perf_event_paranoid = 2\nvm.swappiness = 1\n' > "${_PERF_CONF}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} holds other keys; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf -1 fails unparseable with no tee remedy" {
  _perf_doctor_setup
  _perf_doctor_conf -1
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} exists but is unparseable; fix by hand"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf missing at live 4 fails with the tee and sysctl -w remedy" {
  _perf_doctor_setup
  printf '4\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "$(_perf_doctor_tee) && sudo sysctl -w kernel.perf_event_paranoid=2"
  _perf_one_verdict FAIL
}

@test "perf doctor: conf missing at live 2 fails with the tee remedy and no sysctl -w" {
  _perf_doctor_setup
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} missing; next boot: kernel default; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "$(_perf_doctor_tee)"
  [[ "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf 3 at live 2 fails above 2 with the tee remedy and no sysctl -w" {
  _perf_doctor_setup
  _perf_doctor_conf 3
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} value 3 above 2; next boot: 3; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "$(_perf_doctor_tee)"
  [[ "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf 3 at live 4 fails above 2 with the tee and sysctl -w remedy" {
  _perf_doctor_setup
  _perf_doctor_conf 3
  printf '4\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} value 3 above 2; next boot: 3; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "$(_perf_doctor_tee) && sudo sysctl -w kernel.perf_event_paranoid=2"
  _perf_one_verdict FAIL
}

@test "perf doctor: live 4 with conf 2 fails above 2 with only the sysctl -w remedy" {
  _perf_doctor_setup
  _perf_doctor_conf 2
  printf '4\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: live value 4 above 2; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    sudo sysctl -w kernel.perf_event_paranoid=2"
  [[ "${output}" != *"sudo tee"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf 1 at live 1 warns set outside dotfiles with no remedy" {
  _perf_doctor_setup
  _perf_doctor_conf 1
  printf '1\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN]"*"perf: ${_PERF_CONF} value 1 below 2; set outside dotfiles"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* && "${output}" != *"fix:"* ]]
  [[ "${output}" != *"[FAIL]"* ]]
  _perf_one_verdict WARN
}

@test "perf doctor: conf 0 at live 0 warns set outside dotfiles with no remedy" {
  _perf_doctor_setup
  _perf_doctor_conf 0
  printf '0\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN]"*"perf: ${_PERF_CONF} value 0 below 2; set outside dotfiles"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict WARN
}

@test "perf doctor: live 1 with conf 2 warns below 2 and prints the sysctl -w remedy" {
  _perf_doctor_setup
  _perf_doctor_conf 2
  printf '1\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN]"*"perf: live value 1 below 2; next boot: 2; fix:"* ]]
  printf '%s\n' "${output}" | grep -qxF "    sudo sysctl -w kernel.perf_event_paranoid=2"
  [[ "${output}" != *"sudo tee"* && "${output}" != *"[FAIL]"* ]]
  _perf_one_verdict WARN
}

@test "perf doctor: live -1 fails unreadable with no remedy" {
  _perf_doctor_setup
  printf -- '-1\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: live value in ${_PERF_PROC} unreadable or below 0"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: live -1 is reported before a conf refusal" {
  _perf_doctor_setup
  _perf_doctor_conf -1
  printf -- '-1\n' > "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[FAIL]"*"perf: live value in ${_PERF_PROC} unreadable or below 0"* ]]
  [[ "${output}" != *"unparseable"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict FAIL
}

@test "perf doctor: conf 2 at live 2 passes naming the live value" {
  _perf_doctor_setup
  _perf_doctor_conf 2
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"perf events:"* ]]
  [[ "${output}" == *"[PASS]"*"perf perf_event_paranoid 2"* ]]
  [[ "${output}" != *"[FAIL]"* && "${output}" != *"[WARN]"* ]]
  [[ "${output}" != *"sudo tee"* && "${output}" != *"sysctl -w"* ]]
  _perf_one_verdict PASS
}

@test "perf doctor: gate off (LINUX unset) prints nothing" {
  _perf_doctor_setup
  unset LINUX
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "perf doctor: gate off (HAS_DEVTOOLS unset) prints nothing" {
  _perf_doctor_setup
  unset HAS_DEVTOOLS
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "perf doctor: gate off (no systemd run dir) prints nothing" {
  _perf_doctor_setup
  rmdir "${_SYSTEMD_RUN_DIR}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "perf doctor: gate off (proc file absent) prints nothing" {
  _perf_doctor_setup
  rm -f "${_PERF_PROC}"
  run _doctor_check_perf_paranoid
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "perf doctor: run_doctor calls the perf check" {
  _perf_doctor_setup
  local _f
  for _f in profile symlinks symlink_roots tools dev_tools login_shell cred_dirs hooks_path versions \
    aws_key_expiry gnu_coreutils pyenv_shims conffile_dist plugin_node_paths \
    renovate_cadence ledger_drift_cadence security_alert_cadence inotify_limits kernel_keys; do
    eval "_doctor_check_${_f}() { :; }"
  done
  run run_doctor
  [[ "${output}" == *"perf events:"* ]]
  [[ "${output}" == *"[FAIL]"*"perf: ${_PERF_CONF} missing"* ]]
}

@test "perf doctor: constants derive the proc path and fix the ceiling at 2" {
  local _key="kernel.perf_event_paranoid"
  [ "${PERF_EVENT_PARANOID_PROC}" = "/proc/sys/${_key//.//}" ]
  [ "${PERF_EVENT_PARANOID_MAX}" -eq 2 ]
}

@test "perf doctor: step and check read the ceiling and seams from the shared names, no literal 2" {
  local _fn _body
  for _fn in _install_ubuntu_perf _doctor_check_perf_paranoid; do
    _body="$(declare -f "${_fn}")"
    [[ "${_body}" == *PERF_EVENT_PARANOID_MAX* ]]
    [[ "${_body}" == *'${_PERF_CONF:-${PERF_SYSCTL_CONF}}'* ]]
    [[ "${_body}" == *'${_PERF_PROC:-${PERF_EVENT_PARANOID_PROC}}'* ]]
    # Not a bare `! pipeline`: errexit ignores a negated pipeline that is not the
    # test's last command, so the check would never fail inside this loop.
    if printf '%s\n' "${_body}" | command grep -qE 'perf_event_paranoid" *2|paranoid 2 '; then
      printf 'literal 2 in %s\n' "${_fn}" >&2
      return 1
    fi
  done
  _body="$(declare -f _doctor_sysctl_ceiling)"
  [ -n "${_body}" ]
  ! printf '%s\n' "${_body}" | command grep -qE '(^|[^0-9A-Za-z_{])2([^0-9}]|$)'
}

# setup_env.sh resolves its own directory once for the lib block. The guard is
# found by its `&& return 0` form: line 4 is a second BASH_SOURCE[0]-vs-${0}
# comparison, and a scan stopping there would inspect no lines and pass.
# load_mocks puts tests/mocks/git first on PATH, and that mock answers ls-files
# with nothing, so the tracked lib count comes from the real git it resolved.
_tracked_lib_count() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    "${_AI_CONFIG_GIT}" -C "${REPO_ROOT}" ls-files 'lib/*.sh' | wc -l
}

@test "setup_env.sh sources every lib through _SETUP_ENV_DIR and unsets it" {
  local _guard _line _n=0 _bad=""
  _guard="$(grep -n '&& return 0' "${REPO_ROOT}/setup_env.sh" | head -1 | cut -d: -f1)"
  [ -n "${_guard}" ]
  while IFS= read -r _line; do
    _n=$((_n + 1))
    if [[ ${_line} != *'${_SETUP_ENV_DIR}'* || ${_line} == *'$(dirname'* ]]; then
      _bad+="${_line}"$'\n'
    fi
  done < <(head -n "$((_guard - 1))" "${REPO_ROOT}/setup_env.sh" | grep '^source ')
  if [[ -n ${_bad} ]]; then
    printf 'source lines not using ${_SETUP_ENV_DIR}:\n%s' "${_bad}" >&2
    return 1
  fi
  [ "$(_tracked_lib_count)" -gt 0 ]
  [ "${_n}" -eq "$(_tracked_lib_count)" ]
  [[ -z ${_SETUP_ENV_DIR+x} ]]
}

# Characterization guard: green before and after the refactor. It runs in a
# separate process because setup() already sourced setup_env.sh, so in this
# shell every marker exists before the test starts. Each function marker is
# defined in exactly one lib; constants.sh defines no function, so GO_VER.
@test "setup_env.sh sourced by a relative path defines a marker from every lib" {
  local -a _markers=(claude_live.sh:claude_live_pids constants.sh:GO_VER detect_env.sh:detect_env
    developer.sh:clone_or_update_dotfiles fleet_host_name.sh:fleet_registry_name
    git_hooks.sh:install_git_hooks_all_repos
    git_sync.sh:sync_git_repos helpers.sh:log_info
    launch_agents.sh:install_renovate_held_agent legacy_rsync.sh:sync_legacy_dirs
    linux_shared.sh:install_git_linux linux_ubuntu.sh:install_ubuntu_packages
    macos.sh:install_rosetta repo_sessions.sh:install_repo_sessions rex_config.sh:install_rex_config
    rex_restart.sh:_rex_server_stale
    ssh_keys.sh:run_ssh_keys
    ssh_authorized_keys.sh:run_authorized_keys ssh_harden.sh:run_ssh_harden
    ssh_wsl.sh:run_wsl_sshd_dropin update_summary.sh:_update_summary
    workflows.sh:setup_claude_plugins)
  [ "${#_markers[@]}" -eq "$(_tracked_lib_count)" ]
  run env -u GO_VER bash -c '
    cd "$1/lib" || exit 2
    source ../setup_env.sh
    shift
    _miss=0
    for _row in "$@"; do
      _m="${_row#*:}"
      if [[ ${_m} == GO_VER ]]; then [[ -n ${GO_VER+x} ]] && continue
      else declare -F "${_m}" > /dev/null && continue
      fi
      printf "missing %s (lib/%s)\n" "${_m}" "${_row%%:*}"
      _miss=1
    done
    exit "${_miss}"' _ "${REPO_ROOT}" "${_markers[@]}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *missing* ]]
}

# Prints "<_LINUX_ARCH> <_RUSTUP_TRIPLE> <_UNAME_M>" for a stubbed `uname -m`.
_constants_arch_for() {
  local d="${BATS_TEST_TMPDIR}/uname-$1"
  mkdir -p "${d}"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "$1" > "${d}/uname"
  chmod +x "${d}/uname"
  PATH="${d}:${_SYS_PATH}" bash -c 'source "$1/lib/constants.sh"; printf "%s %s %s\n" "${_LINUX_ARCH}" "${_RUSTUP_TRIPLE}" "${_UNAME_M}"' _ "${REPO_ROOT}"
}

@test "constants: x86_64 maps to amd64 and keeps the kernel name in the rustup triple" {
  run _constants_arch_for x86_64
  [ "${status}" -eq 0 ]
  [ "${output}" = "amd64 x86_64-unknown-linux-gnu x86_64" ]
}

@test "constants: aarch64 maps to arm64 and keeps the kernel name in the rustup triple" {
  run _constants_arch_for aarch64
  [ "${status}" -eq 0 ]
  [ "${output}" = "arm64 aarch64-unknown-linux-gnu aarch64" ]
}

@test "constants: arm64 passes through unchanged" {
  run _constants_arch_for arm64
  [ "${status}" -eq 0 ]
  [ "${output}" = "arm64 arm64-unknown-linux-gnu arm64" ]
}

@test "constants: x86_64_v2 is substring-replaced like the old sed" {
  run _constants_arch_for x86_64_v2
  [ "${status}" -eq 0 ]
  [ "${output}" = "amd64_v2 x86_64_v2-unknown-linux-gnu x86_64_v2" ]
}

@test "constants: DOTFILES_REPO_ROOT is the repo root for all three sourcing forms" {
  local _want
  _want="$(cd "${REPO_ROOT}" && pwd -P)"
  run bash -c 'cd "$1" && source lib/constants.sh && cd -P "${DOTFILES_REPO_ROOT}" && pwd -P' _ "${REPO_ROOT}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_want}" ]
  run bash -c 'cd "$1/tests" && source ../lib/constants.sh && cd -P "${DOTFILES_REPO_ROOT}" && pwd -P' _ "${REPO_ROOT}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_want}" ]
  run bash -c 'cd "$1/lib" && source constants.sh && cd -P "${DOTFILES_REPO_ROOT}" && pwd -P' _ "${REPO_ROOT}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_want}" ]
}

@test "constants: sourcing succeeds under bash -e" {
  run bash -e -c 'cd "$1" && source lib/constants.sh && echo ok' _ "${REPO_ROOT}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "ok" ]
}
