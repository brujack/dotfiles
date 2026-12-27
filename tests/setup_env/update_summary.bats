#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  load_mocks
  export MOCK_CALLS_FILE="${BATS_TEST_TMPDIR}/mock_calls"
  touch "${MOCK_CALLS_FILE}"
  load_setup_env
  export _DOTFILES_RUN_TMPDIR="${BATS_TEST_TMPDIR}"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/update.log"
  # The gems snapshot resolves gem through ~/.rbenv/shims or ~/.rubies (as
  # update_gems does); a real HOME would run the box's real gem, not the mock.
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}"
}

teardown() {
  assert_no_real_root_paths || return 1
}

# ── _update_diff_lines ────────────────────────────────────────────────────────

@test "_update_diff_lines returns changed lines between pre and post" {
  printf "git 2.44.0\nwget 1.21.3\ncurl 8.6.0\n" > "${BATS_TEST_TMPDIR}/pre"
  printf "git 2.45.0\nwget 1.21.3\ncurl 8.7.1\n" > "${BATS_TEST_TMPDIR}/post"
  run _update_diff_lines "${BATS_TEST_TMPDIR}/pre" "${BATS_TEST_TMPDIR}/post"
  [ "$status" -eq 0 ]
  [[ "$output" == *"git 2.45.0"* ]]
  [[ "$output" == *"curl 8.7.1"* ]]
  [[ "$output" != *"wget"* ]]
}

@test "_update_diff_lines returns empty when no changes" {
  printf "git 2.44.0\nwget 1.21.3\n" > "${BATS_TEST_TMPDIR}/pre"
  printf "git 2.44.0\nwget 1.21.3\n" > "${BATS_TEST_TMPDIR}/post"
  run _update_diff_lines "${BATS_TEST_TMPDIR}/pre" "${BATS_TEST_TMPDIR}/post"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_update_diff_lines returns new lines added in post" {
  printf "git 2.44.0\n" > "${BATS_TEST_TMPDIR}/pre"
  printf "git 2.44.0\nnode 20.12.0\n" > "${BATS_TEST_TMPDIR}/post"
  run _update_diff_lines "${BATS_TEST_TMPDIR}/pre" "${BATS_TEST_TMPDIR}/post"
  [ "$status" -eq 0 ]
  [[ "$output" == *"node 20.12.0"* ]]
}

# ── _update_join ──────────────────────────────────────────────────────────────

@test "_update_join separates three lines with a comma and a space each" {
  run _update_join <<< $'a\nb\nc'
  [ "$status" -eq 0 ]
  [ "$output" = "a, b, c" ]
}

@test "_update_join leaves a single line unchanged" {
  run _update_join <<< "only"
  [ "$output" = "only" ]
}

@test "_update_join prints nothing for empty input" {
  run _update_join < /dev/null
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ── _update_git_diff ──────────────────────────────────────────────────────────

@test "_update_git_diff returns commit log between old SHA and HEAD" {
  local _repo="${BATS_TEST_TMPDIR}/gitrepo"
  mkdir -p "${_repo}"
  local clean_path
  clean_path="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  bash -c "
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    export PATH='${clean_path}'
    git -C '${_repo}' init --quiet
    git -C '${_repo}' config user.email 'test@test.com'
    git -C '${_repo}' config user.name 'Test'
    printf 'a\n' > '${_repo}/file.txt'
    git -C '${_repo}' add .
    git -C '${_repo}' commit --quiet -m 'first commit'
    printf 'b\n' > '${_repo}/file.txt'
    git -C '${_repo}' add .
    git -C '${_repo}' commit --quiet -m 'second commit'
  "
  local _old_sha
  _old_sha=$(bash -c "unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; export PATH='${clean_path}'; git -C '${_repo}' log --format='%H' | tail -1")
  run bash -c "unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; export PATH='${clean_path}'; source '${REPO_ROOT}/lib/update_summary.sh'; _update_git_diff '${_repo}' '${_old_sha}'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"second commit"* ]]
  [[ "$output" != *"first commit"* ]]
}

@test "_update_git_diff returns empty when no new commits" {
  local _repo="${BATS_TEST_TMPDIR}/gitrepo2"
  mkdir -p "${_repo}"
  local clean_path
  clean_path="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  bash -c "
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    export PATH='${clean_path}'
    git -C '${_repo}' init --quiet
    git -C '${_repo}' config user.email 'test@test.com'
    git -C '${_repo}' config user.name 'Test'
    printf 'a\n' > '${_repo}/file.txt'
    git -C '${_repo}' add .
    git -C '${_repo}' commit --quiet -m 'first commit'
  "
  local _sha
  _sha=$(bash -c "unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; export PATH='${clean_path}'; git -C '${_repo}' rev-parse HEAD")
  run bash -c "unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; export PATH='${clean_path}'; source '${REPO_ROOT}/lib/update_summary.sh'; _update_git_diff '${_repo}' '${_sha}'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# ── _update_skip ──────────────────────────────────────────────────────────────

@test "_update_skip writes SKIP status and reason" {
  _update_skip "mas" "--brew-only flag set"
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_mas" ]
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_mas"
  [ -f "${_DOTFILES_RUN_TMPDIR}/result_mas" ]
  grep -q "\-\-brew-only flag set" "${_DOTFILES_RUN_TMPDIR}/result_mas"
}

# ── _update_record_start ──────────────────────────────────────────────────────

@test "_update_record_start creates pre-snapshot for brew section" {
  export MOCK_BREW_LIST_FORMULA="git wget"
  export MOCK_BREW_LIST_CASK="docker"
  _update_record_start "brew"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula" ]
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask" ]
}

@test "_update_record_start creates pre-snapshot for gems section" {
  _update_record_start "gems"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_gems" ]
}

@test "_update_record_start records git SHA for oh-my-zsh section" {
  local _repo="${BATS_TEST_TMPDIR}/.oh-my-zsh"
  mkdir -p "${_repo}"
  local clean_path
  clean_path="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  bash -c "
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    export PATH='${clean_path}'
    git -C '${_repo}' init --quiet
    git -C '${_repo}' config user.email 'test@test.com'
    git -C '${_repo}' config user.name 'Test'
    printf 'a\n' > '${_repo}/file.txt'
    git -C '${_repo}' add .
    git -C '${_repo}' commit --quiet -m 'init'
  "
  HOME="${BATS_TEST_TMPDIR}" PATH="${clean_path}" _update_record_start "oh-my-zsh"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_oh-my-zsh" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/pre_oh-my-zsh")" = "$(PATH="${clean_path}" git -C "${_repo}" rev-parse HEAD)" ]
}

@test "_update_record_start creates pre-snapshot for claude section" {
  export MOCK_CLAUDE_PLUGINS_LIST_OUTPUT="    Version: 5.0.7"
  _update_record_start "claude"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_claude" ]
  grep -q "Version:" "${_DOTFILES_RUN_TMPDIR}/pre_claude"
}

@test "_update_record_start creates pre-snapshot for softwareupdate section" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT="* Label: Xcode-14.3"
  _update_record_start "softwareupdate"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate" ]
  grep -q "Xcode-14.3" "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate"
}

@test "_update_record_start records no softwareupdate updates when none pending" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT=""
  _update_record_start "softwareupdate"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate" ]
  [ ! -s "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate" ]
}

@test "_update_record_start apt creates pre_apt on Ubuntu" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3
git 2.43.0-1ubuntu7"
  _update_record_start "apt"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_apt" ]
  grep -q "curl" "${_DOTFILES_RUN_TMPDIR}/pre_apt"
}

@test "_update_record_start apt writes SKIP when not Ubuntu" {
  unset UBUNTU LINUX
  export MACOS=1
  _update_record_start "apt"
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "not applicable" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_start snap creates pre_snap on Ubuntu" {
  unset MACOS
  export LINUX=1
  export UBUNTU=1
  export MOCK_SNAP_LIST_OUTPUT="Name    Version
firefox 124.0"
  _update_record_start "snap"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_snap" ]
}

@test "_update_record_start snap writes SKIP when not Ubuntu" {
  unset UBUNTU LINUX
  export MACOS=1
  _update_record_start "snap"
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_snap"
  grep -q "not applicable" "${_DOTFILES_RUN_TMPDIR}/result_snap"
}

# ── _update_record_end ────────────────────────────────────────────────────────

@test "_update_record_end with exit 0 writes OK status" {
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git"
  export MOCK_BREW_LIST_CASK=""
  _update_record_end "brew" 0
  [ -f "${_DOTFILES_RUN_TMPDIR}/status_brew" ]
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_brew"
}

@test "_update_record_end with exit 1 writes FAIL status and exit code" {
  _update_record_end "claude" 1
  grep -q "FAIL" "${_DOTFILES_RUN_TMPDIR}/status_claude"
  grep -q "exit 1" "${_DOTFILES_RUN_TMPDIR}/result_claude"
}

@test "_update_record_end with exit 1 and err file writes detail file" {
  printf "Error: network timeout\nFailed to fetch plugin\n" > "${_DOTFILES_RUN_TMPDIR}/err_claude"
  _update_record_end "claude" 1
  grep -q "FAIL" "${_DOTFILES_RUN_TMPDIR}/status_claude"
  [ -f "${_DOTFILES_RUN_TMPDIR}/detail_claude" ]
  grep -q "Failed to fetch plugin" "${_DOTFILES_RUN_TMPDIR}/detail_claude"
}

@test "_update_record_end with exit 1 and fail_result file uses that for result line" {
  printf "2 plugin(s) failed (superpowers warp)\n" > "${_DOTFILES_RUN_TMPDIR}/fail_result_claude"
  _update_record_end "claude" 1
  grep -q "FAIL" "${_DOTFILES_RUN_TMPDIR}/status_claude"
  grep -q "2 plugin(s) failed" "${_DOTFILES_RUN_TMPDIR}/result_claude"
}

@test "_update_record_end with exit 1 and empty err file does not write detail file" {
  printf "" > "${_DOTFILES_RUN_TMPDIR}/err_claude"
  _update_record_end "claude" 1
  [ ! -f "${_DOTFILES_RUN_TMPDIR}/detail_claude" ]
}

@test "_update_record_end diffs brew formulae and reports changes" {
  printf "git\nwget\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git wget node"
  export MOCK_BREW_LIST_CASK=""
  _update_record_end "brew" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_brew"
  grep -q "node" "${_DOTFILES_RUN_TMPDIR}/result_brew"
}

@test "_update_record_end reports no changes when nothing changed" {
  printf "git\ndocker\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git docker"
  export MOCK_BREW_LIST_CASK=""
  _update_record_end "brew" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_brew"
}

@test "_update_record_end names a formula brew upgrade left outdated on its own line" {
  # brew upgrade skips a pinned formula with exit 0, so the before/after
  # diff alone reads that run as "no changes".
  printf "git\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git" MOCK_BREW_LIST_CASK=""
  export MOCK_BREW_OUTDATED="llama.cpp git"
  _update_record_end "brew" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_brew"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "no changes"$'\n'"still outdated: 2 (llama.cpp, git)" ]
}

@test "_update_record_end adds no outdated line for brew when nothing is left outdated" {
  printf "git\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git" MOCK_BREW_LIST_CASK=""
  _update_record_end "brew" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "no changes" ]
}

@test "_update_record_end says the brew outdated check failed rather than omitting it" {
  printf "git\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git" MOCK_BREW_LIST_CASK=""
  export MOCK_BREW_OUTDATED="llama.cpp" MOCK_BREW_OUTDATED_EXIT=1
  _update_record_end "brew" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "no changes"$'\n'"still-outdated check failed" ]
}

@test "_update_record_end runs the brew outdated check without auto-updating Homebrew" {
  printf "git\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git" MOCK_BREW_LIST_CASK=""
  _update_record_end "brew" 0
  command grep -qxF "brew outdated --formula --quiet" "${MOCK_CALLS_FILE}"
  command grep -qxF "HOMEBREW_NO_AUTO_UPDATE=1" "${MOCK_CALLS_FILE}"
}

@test "_update_record_end keeps the ledger count of a brew run with leftovers to what upgraded" {
  printf "git 2.44.0\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git_2.45.0" MOCK_BREW_LIST_CASK=""
  export MOCK_BREW_OUTDATED="llama.cpp wget node"
  _update_record_end "brew" 0
  run awk '/^[0-9]+/ { n += $1 } END { print n + 0 }' "${_DOTFILES_RUN_TMPDIR}/result_brew"
  [ "$output" = "1" ]
}

@test "_update_record_end pip reports single package without trailing newline" {
  # Python's "\n".join([pkg]) produces no trailing newline — wc -l would return 0
  # grep -c . correctly counts 1 non-empty line regardless of trailing newline
  printf "requests" > "${_DOTFILES_RUN_TMPDIR}/pip_outdated"
  _update_record_end "pip" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_pip"
  grep -q "requests" "${_DOTFILES_RUN_TMPDIR}/result_pip"
}

@test "_update_record_end pip reports multiple packages" {
  printf "requests\nboto3\nansible" > "${_DOTFILES_RUN_TMPDIR}/pip_outdated"
  _update_record_end "pip" 0
  grep -q "3 package" "${_DOTFILES_RUN_TMPDIR}/result_pip"
}

@test "_update_record_end diffs gems and reports gem names" {
  export MOCK_GEM_LIST_OUTPUT="rake (13.0.1)"
  _update_record_start "gems"
  export MOCK_GEM_LIST_OUTPUT="rake (13.0.6, 13.0.1)"
  _update_record_end "gems" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_gems"
  grep -q "rake" "${_DOTFILES_RUN_TMPDIR}/result_gems"
}

@test "_update_record_end reports no changes for gems when versions unchanged" {
  export MOCK_GEM_LIST_OUTPUT="rake (13.0.1)"
  _update_record_start "gems"
  _update_record_end "gems" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_gems"
}

@test "_update_record_end names a gem that gem update left outdated" {
  # gem update exits 0 and says "Gems updated: x" for a gem that failed to build.
  export MOCK_GEM_LIST_OUTPUT="rexml (3.5.2)"
  _update_record_start "gems"
  export MOCK_GEM_OUTDATED_OUTPUT="did_you_mean (2.0.0 < 2.0.1)
The io-wait gem is deprecated; all functionality ships with Ruby 3.2 and higher.
rexml (3.5.2 < 3.5.3)"
  _update_record_end "gems" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_gems")" = "OK" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "no changes; still outdated: 2 (did_you_mean, rexml)" ]
}

@test "_update_record_end adds nothing to the gems row when no gem is outdated" {
  export MOCK_GEM_LIST_OUTPUT="rexml (3.5.2)"
  _update_record_start "gems"
  _update_record_end "gems" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "no changes" ]
}

@test "_update_gem_outdated asks the ruby update_gems updates, not PATH's gem" {
  unset MACOS
  export LINUX=1 UBUNTU=1
  export HOME="${BATS_TEST_TMPDIR}/home" MOCK_GEM_OUTDATED_OUTPUT="from-path (1.0 < 2.0)"
  mkdir -p "${HOME}/.rbenv/shims"
  printf '#!/usr/bin/env bash\n[[ "$1" == outdated ]] && echo "from-rbenv (1.0 < 2.0)"\n' > "${HOME}/.rbenv/shims/gem"
  chmod +x "${HOME}/.rbenv/shims/gem"
  run _update_gem_outdated
  [ "$status" -eq 0 ]
  [ "$output" = "from-rbenv" ]
}

@test "_update_record_end says the gem outdated check failed rather than omitting it" {
  export MOCK_GEM_LIST_OUTPUT="rexml (3.5.2)" MOCK_GEM_OUTDATED_EXIT=1
  _update_record_start "gems"
  _update_record_end "gems" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "no changes; still-outdated check failed" ]
}

@test "_update_record_end shows mas app names and versions in result" {
  printf "==> Updated Slack (4.40)\n" > "${_DOTFILES_RUN_TMPDIR}/err_mas"
  _update_record_end "mas" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_mas"
  grep -q "Slack (4.40)" "${_DOTFILES_RUN_TMPDIR}/result_mas"
}

@test "_update_record_end drops the install path mas 7 prints after an updated app" {
  printf "==> Updated Slack (4.40) in /Applications/Slack.app\n" > "${_DOTFILES_RUN_TMPDIR}/err_mas"
  _update_record_end "mas" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_mas")" = "1 app(s) (Slack (4.40))" ]
}

@test "_update_record_end names an App Store app mas upgrade left outdated" {
  # mas upgrade needs a signed-in Apple Account, and mas 7 cannot report
  # sign-in state, so an update it could not apply must be named.
  printf "==> Updating mas packages\n" > "${_DOTFILES_RUN_TMPDIR}/err_mas"
  export MOCK_MAS_OUTDATED_OUTPUT=" 497799835  Xcode            (15.0 -> 15.1)
1037126344  Apple Configurator  (2.20 -> 2.21)"
  _update_record_end "mas" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_mas"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_mas")" = "no changes; still outdated: 2 (Xcode, Apple Configurator)" ]
}

@test "_update_record_end keeps parentheses that belong to an outdated mas app's name" {
  printf "==> Updating mas packages\n" > "${_DOTFILES_RUN_TMPDIR}/err_mas"
  export MOCK_MAS_OUTDATED_OUTPUT="1234567890  Logic (Pro)  (11.0 -> 11.1)"
  _update_record_end "mas" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_mas")" = "no changes; still outdated: 1 (Logic (Pro))" ]
}

@test "_update_record_end says the mas outdated check failed rather than omitting it" {
  printf "==> Updated Slack (4.40)\n" > "${_DOTFILES_RUN_TMPDIR}/err_mas"
  export MOCK_MAS_OUTDATED_OUTPUT=" 497799835  Xcode  (15.0 -> 15.1)" MOCK_MAS_OUTDATED_EXIT=1
  _update_record_end "mas" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_mas")" = "1 app(s) (Slack (4.40)); still-outdated check failed" ]
}

@test "_update_record_end shows no changes for mas when upgrade output has no updated lines" {
  printf "==> Updating mas packages\n" > "${_DOTFILES_RUN_TMPDIR}/err_mas"
  _update_record_end "mas" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_mas"
}

@test "_update_record_end names a softwareupdate label still listed after the install as pending" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT="* Label: Xcode-14.3"
  _update_record_start "softwareupdate"
  _update_record_end "softwareupdate" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_softwareupdate"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "no changes; 1 still pending (Xcode-14.3)" ]
}

@test "_update_record_end reports no changes for softwareupdate when nothing pending" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT=""
  _update_record_start "softwareupdate"
  _update_record_end "softwareupdate" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate"
}

@test "_update_record_end diffs claude plugins and reports count when updated" {
  export MOCK_CLAUDE_PLUGINS_LIST_OUTPUT="    Version: 5.0.7"
  _update_record_start "claude"
  export MOCK_CLAUDE_PLUGINS_LIST_OUTPUT="    Version: 5.0.8"
  _update_record_end "claude" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_claude"
  grep -q "1 plugin" "${_DOTFILES_RUN_TMPDIR}/result_claude"
}

@test "_update_record_end reports no changes for claude when versions unchanged" {
  export MOCK_CLAUDE_PLUGINS_LIST_OUTPUT="    Version: 5.0.7"
  _update_record_start "claude"
  _update_record_end "claude" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_claude"
}

# ── _update_summary ───────────────────────────────────────────────────────────

@test "_update_summary prints OK section with result" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf "2 formulae (git 2.45.0, wget 1.22.0)\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  local _s
  for _s in softwareupdate mas claude pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "SKIP\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "not run\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"[OK]"* ]]
  [[ "$output" == *"brew"* ]]
  [[ "$output" == *"2 formulae"* ]]
}

@test "_update_summary prints FAIL section with exit code" {
  printf "FAIL\n" > "${_DOTFILES_RUN_TMPDIR}/status_claude"
  printf "exit 1 — see output above\n" > "${_DOTFILES_RUN_TMPDIR}/result_claude"
  local _s
  for _s in brew softwareupdate mas pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  run _update_summary
  [ "$status" -eq 1 ]
  [[ "$output" == *"[FAIL]"* ]]
  [[ "$output" == *"claude"* ]]
  [[ "$output" == *"exit 1"* ]]
}

@test "_update_summary prints SKIP section with reason" {
  printf "SKIP\n" > "${_DOTFILES_RUN_TMPDIR}/status_mas"
  printf "%s\n" "--brew-only flag set" > "${_DOTFILES_RUN_TMPDIR}/result_mas"
  local _s
  for _s in brew softwareupdate claude pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"[SKIP]"* ]]
  [[ "$output" == *"mas"* ]]
  [[ "$output" == *"--brew-only flag set"* ]]
}

@test "_update_summary prints totals line" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  printf "FAIL\n" > "${_DOTFILES_RUN_TMPDIR}/status_claude"
  printf "exit 1\n" > "${_DOTFILES_RUN_TMPDIR}/result_claude"
  printf "SKIP\n" > "${_DOTFILES_RUN_TMPDIR}/status_mas"
  printf "not needed\n" > "${_DOTFILES_RUN_TMPDIR}/result_mas"
  local _s
  for _s in softwareupdate pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  run _update_summary
  [ "$status" -eq 1 ]
  [[ "$output" == *"8 OK"* ]]
  [[ "$output" == *"1 failed"* ]]
  [[ "$output" == *"1 skipped"* ]]
}

@test "_update_summary creates log file when missing" {
  rm -f "${UPDATE_LOG_PATH}"
  local _s
  for _s in brew softwareupdate mas claude pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  # Bare call is safe here: only OK sections are staged, so _update_summary
  # returns 0. A test staging FAIL must use `run` — a bare call returning 1
  # aborts under bats' `set -e` before its assertions run.
  _update_summary
  [ -f "${UPDATE_LOG_PATH}" ]
}

# _seed_ledger [stderr text] -- a ledger that prints that text on stderr and exits 0, plus what
# _ledger_write_run_entry needs before it writes. Sets SPOOL, where ledger queues unsent records.
_seed_ledger() {
  SPOOL="${HOME}/.local/state/state-ledger/spool"
  mkdir -p "${SPOOL}/quarantine" "${HOME}/.config/dotfiles"
  printf 'machine-1\n' > "${HOME}/.config/dotfiles/machine-id"
  printf '2026-12-25T00:00:00Z\n' > "${_DOTFILES_RUN_TMPDIR}/started_at"
  printf '%s' "${1:-}" > "${BATS_TEST_TMPDIR}/ledger_stderr"
  export LEDGER_BIN="${BATS_TEST_TMPDIR}/ledger-stub"
  printf '#!/usr/bin/env bash\ncat > /dev/null\ncat "%s" >&2\n' "${BATS_TEST_TMPDIR}/ledger_stderr" > "${LEDGER_BIN}"
  chmod +x "${LEDGER_BIN}"
  printf 'OK\n' > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf 'no changes\n' > "${_DOTFILES_RUN_TMPDIR}/result_brew"
}

@test "_update_summary warns with the number of stuck run records and the reason, on screen and in the log" {
  _seed_ledger $'Error: A GitGuardian API key is needed to use ggshield.\nWARNING: ledger write failed, spooling\n'
  touch "${SPOOL}/a.json" "${SPOOL}/b.json" "${SPOOL}/c.json"
  run --separate-stderr _update_summary
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] 3 run record(s) not sent to state-ledger"* ]]
  [[ "${output}" == *"${SPOOL}"* ]]
  # The reason stays on stderr as the ledger printed it, and is in the log too.
  [[ "${stderr}" == *"A GitGuardian API key is needed"* ]]
  [[ "${output}" != *"A GitGuardian API key is needed"* ]]
  grep -qF '[WARN] 3 run record(s) not sent to state-ledger' "${UPDATE_LOG_PATH}"
  grep -qF 'Error: A GitGuardian API key is needed to use ggshield.' "${UPDATE_LOG_PATH}"
}

@test "_update_summary says nothing about run records when none is stuck" {
  _seed_ledger
  # A quarantined record is not retried, and other files are not records.
  touch "${SPOOL}/quarantine/q.json" "${SPOOL}/notes.txt"
  run _update_summary
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"run record"* ]]
  ! grep -q 'run record' "${UPDATE_LOG_PATH}" || return 1
}

@test "_update_summary says nothing about run records without a spool directory" {
  run _update_summary
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"run record"* ]]
}

@test "_update_summary counts stuck run records after this run's write, which retries them" {
  _seed_ledger
  touch "${SPOOL}/a.json"
  printf 'rm -f "%s/a.json"\n' "${SPOOL}" >> "${LEDGER_BIN}"
  run _update_summary
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"run record"* ]]
}

@test "_update_summary says nothing about run records on a dry run, which sends none" {
  _seed_ledger
  touch "${SPOOL}/a.json"
  DRY_RUN=1 run _update_summary
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"ledger write (entry suppressed)"* ]]
  [[ "${output}" != *"run record"* ]]
}

@test "_update_summary keeps the ledger's own stdout on stdout" {
  _seed_ledger
  printf 'printf "run-id-1\\n"\n' >> "${LEDGER_BIN}"
  run --separate-stderr _update_summary
  [[ "${output}" == *"run-id-1"* ]]
  [[ "${stderr}" != *"run-id-1"* ]]
}

@test "_update_summary shows the ledger's messages before the write ends" {
  _seed_ledger $'slow push\n'
  # The stub ends only once its message has reached the terminal side, or after 10 s.
  printf 'for _ in {1..100}; do grep -q "slow push" "%s" && exit 0; sleep 0.1; done\nprintf "held back\\n" >&2\n' \
    "${BATS_TEST_TMPDIR}/terminal" >> "${LEDGER_BIN}"
  _update_summary > /dev/null 2> "${BATS_TEST_TMPDIR}/terminal"
  grep -q 'slow push' "${BATS_TEST_TMPDIR}/terminal"
  run grep 'held back' "${BATS_TEST_TMPDIR}/terminal"
  [ "${status}" -eq 1 ]
}

@test "_update_summary adds the run record warning to the log without losing what was there" {
  _seed_ledger
  touch "${SPOOL}/a.json"
  printf 'previous run\n' > "${UPDATE_LOG_PATH}"
  run _update_summary
  grep -qx 'previous run' "${UPDATE_LOG_PATH}"
  grep -q 'Update Summary' "${UPDATE_LOG_PATH}"
  grep -qF '[WARN] 1 run record(s) not sent' "${UPDATE_LOG_PATH}"
}

@test "_update_summary logs the last 10 non-blank lines of the ledger's reason for unsent run records" {
  _seed_ledger "$(for _i in {1..12}; do printf 'line %s\n\n' "${_i}"; done)"
  touch "${SPOOL}/a.json"
  run _update_summary
  [ "$(sed -n '/run record/,$p' "${UPDATE_LOG_PATH}" | tail -n +2)" = "$(printf '  line %s\n' {3..12})" ]
}

@test "_update_summary still shows the run record warning when the log cannot be written" {
  _seed_ledger
  touch "${SPOOL}/a.json"
  export UPDATE_LOG_PATH="${BATS_TEST_TMPDIR}/no-such-dir/update.log"
  run _update_summary
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"[WARN] 1 run record(s) not sent"* ]]
  # Once for the summary's own log entry, once for the warning's.
  [ "$(grep -cF "Could not write to ${UPDATE_LOG_PATH}" <<< "${output}")" -eq 2 ]
}

@test "_update_summary keeps a failed update's exit code when run records are stuck" {
  _seed_ledger
  touch "${SPOOL}/a.json"
  printf 'FAIL\n' > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  run _update_summary
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"[WARN] 1 run record(s) not sent"* ]]
}

@test "_update_summary strips escape sequences from the ledger's reason in the log" {
  _seed_ledger $'\e[31mscan refused\e[0m\n'
  touch "${SPOOL}/a.json"
  run _update_summary
  grep -qx '  scan refused' "${UPDATE_LOG_PATH}"
}

@test "_update_summary appends to existing log file" {
  printf "previous run\n" > "${UPDATE_LOG_PATH}"
  local _s
  for _s in brew softwareupdate mas claude pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  # Bare call is safe here: only OK sections are staged, so _update_summary
  # returns 0. A test staging FAIL must use `run` — a bare call returning 1
  # aborts under bats' `set -e` before its assertions run.
  _update_summary
  grep -q "previous run" "${UPDATE_LOG_PATH}"
  grep -q "Update Summary" "${UPDATE_LOG_PATH}"
}

@test "_update_summary writes separator before entry in log" {
  local _s
  for _s in brew softwareupdate mas claude pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  # Bare call is safe here: only OK sections are staged, so _update_summary
  # returns 0. A test staging FAIL must use `run` — a bare call returning 1
  # aborts under bats' `set -e` before its assertions run.
  _update_summary
  head -1 "${UPDATE_LOG_PATH}" | grep -q "─"
}

@test "_update_summary does not warn 'Could not write' when no WARN detail output exists" {
  # Regression: group exit code was last-command exit (1 when _detail_output empty),
  # causing false "Could not write" warning even though the log write succeeded.
  local _s
  for _s in brew softwareupdate mas claude pip gems oh-my-zsh tpm tfenv cheat.sh; do
    printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_${_s}"
    printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_${_s}"
  done
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" != *"Could not write"* ]]
}

@test "_update_summary skips sections with no status file" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew"* ]]
  [[ "$output" == *"1 OK"* ]]
}

@test "_update_summary returns 1 when a section FAILed" {
  printf "FAIL\n" > "${_DOTFILES_RUN_TMPDIR}/status_claude"
  printf "exit 1\n" > "${_DOTFILES_RUN_TMPDIR}/result_claude"
  run _update_summary
  [ "$status" -eq 1 ]
}

@test "_update_summary returns 0 when every section is OK" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_claude"
  printf "updated\n" > "${_DOTFILES_RUN_TMPDIR}/result_claude"
  run _update_summary
  [ "$status" -eq 0 ]
}

@test "_update_summary returns 0 when the only non-OK section is WARN" {
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_git-repos"
  printf "one or more repos unreachable\n" > "${_DOTFILES_RUN_TMPDIR}/result_git-repos"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN]"* ]]   # a fixture with no WARN row would pass on nothing
}

# ── _update_record_end — SKIP guard ───────────────────────────────────────

@test "_update_record_end does not overwrite SKIP written by _update_record_start for apt" {
  _update_skip "apt" "not applicable"
  _update_record_end "apt" 0
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "not applicable" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end does not overwrite SKIP written by _update_record_start for snap" {
  _update_skip "snap" "not applicable"
  _update_record_end "snap" 0
  grep -q "SKIP" "${_DOTFILES_RUN_TMPDIR}/status_snap"
}

# ── _update_record_end — apt diff ─────────────────────────────────────────

@test "_update_record_end apt reports changed packages with name and version" {
  printf "curl 7.88.1-1ubuntu3\ngit 2.43.0-1ubuntu7\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3
git 2.44.0-1ubuntu7"
  _update_record_end "apt" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "git 2.44.0" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt reports no changes when packages unchanged" {
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  _update_record_end "apt" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt: reports the change list unavailable when no pre-snapshot" {
  export _REBOOT_REQUIRED_PATH="${BATS_TEST_TMPDIR}/no-reboot-required"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "updated; change list unavailable (snapshot failed)" ]
}

@test "_update_record_end apt writes FAIL on non-zero exit" {
  _update_record_end "apt" 1
  grep -q "FAIL" "${_DOTFILES_RUN_TMPDIR}/status_apt"
  grep -q "exit 1" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

# ── _update_record_end — snap diff ────────────────────────────────────────

@test "_update_record_end snap reports changed packages with name and version" {
  printf "firefox 123.0\n" > "${_DOTFILES_RUN_TMPDIR}/pre_snap"
  export MOCK_SNAP_LIST_OUTPUT="Name     Version
firefox  124.0"
  _update_record_end "snap" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_snap"
  grep -q "firefox 124.0" "${_DOTFILES_RUN_TMPDIR}/result_snap"
}

@test "_update_record_end snap reports no changes when packages unchanged" {
  printf "firefox 124.0\n" > "${_DOTFILES_RUN_TMPDIR}/pre_snap"
  export MOCK_SNAP_LIST_OUTPUT="Name     Version
firefox  124.0"
  _update_record_end "snap" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_snap"
}

# ── _update_record_end — apt reboot-required ──────────────────────────────

@test "_update_record_end apt appends reboot required when flag file exists" {
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  local _reboot_file="${BATS_TEST_TMPDIR}/reboot-required"
  touch "${_reboot_file}"
  export _REBOOT_REQUIRED_PATH="${_reboot_file}"
  _update_record_end "apt" 0
  grep -q "reboot required" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt includes package name from reboot-required.pkgs" {
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  local _reboot_file="${BATS_TEST_TMPDIR}/reboot-required"
  local _reboot_pkgs_file="${BATS_TEST_TMPDIR}/reboot-required.pkgs"
  touch "${_reboot_file}"
  printf "linux-image-6.8.0-58-generic\n" > "${_reboot_pkgs_file}"
  export _REBOOT_REQUIRED_PATH="${_reboot_file}"
  export _REBOOT_REQUIRED_PKGS_PATH="${_reboot_pkgs_file}"
  _update_record_end "apt" 0
  grep -q "linux-image-6.8.0-58-generic" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt reboot required without pkgs file shows generic message" {
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  local _reboot_file="${BATS_TEST_TMPDIR}/reboot-required"
  touch "${_reboot_file}"
  export _REBOOT_REQUIRED_PATH="${_reboot_file}"
  unset _REBOOT_REQUIRED_PKGS_PATH
  _update_record_end "apt" 0
  grep -q "reboot required" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt no reboot warning when flag file absent" {
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  export _REBOOT_REQUIRED_PATH="${BATS_TEST_TMPDIR}/no-such-file"
  _update_record_end "apt" 0
  ! grep -q "reboot required" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

# ── _update_record_end — apt NVIDIA driver state ─────────────────────────

# Common setup: unchanged apt list, flag file path under test tmpdir.
_nv_apt_setup() {
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3"
  export _REBOOT_REQUIRED_PATH="${BATS_TEST_TMPDIR}/reboot-required"
  export _REBOOT_REQUIRED_PKGS_PATH="${BATS_TEST_TMPDIR}/reboot-required.pkgs"
}

_nv_reboot_count() {
  grep -o 'reboot required' "${_DOTFILES_RUN_TMPDIR}/result_apt" | wc -l
}

@test "_update_record_end apt mismatch with flag and pkgs joins both in one reboot note" {
  _nv_apt_setup
  touch "${_REBOOT_REQUIRED_PATH}"
  printf "linux-image-6.8.0-58-generic\n" > "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'mismatch 610.57.04 615.71.09\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — reboot required (linux-image-6.8.0-58-generic; nvidia 610.57.04 loaded, 615.71.09 installed)" ]
  [ "$(_nv_reboot_count | tr -d ' ')" -eq 1 ]
}

@test "_update_record_end apt mismatch with flag and no pkgs gives nvidia reason only" {
  _nv_apt_setup
  touch "${_REBOOT_REQUIRED_PATH}"
  rm -f "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'mismatch 610.57.04 615.71.09\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — reboot required (nvidia 610.57.04 loaded, 615.71.09 installed)" ]
  [ "$(_nv_reboot_count | tr -d ' ')" -eq 1 ]
}

@test "_update_record_end apt mismatch with no flag still reports reboot required" {
  _nv_apt_setup
  rm -f "${_REBOOT_REQUIRED_PATH}" "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'mismatch 610.57.04 615.71.09\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — reboot required (nvidia 610.57.04 loaded, 615.71.09 installed)" ]
  [ "$(_nv_reboot_count | tr -d ' ')" -eq 1 ]
}

@test "_update_record_end apt not-loaded appends segment outside any reboot note" {
  _nv_apt_setup
  rm -f "${_REBOOT_REQUIRED_PATH}" "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'not-loaded 615.71.09\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — nvidia module not loaded (615.71.09 installed)" ]
  ! grep -q "reboot required" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt cdi-failed appends unit segment" {
  _nv_apt_setup
  rm -f "${_REBOOT_REQUIRED_PATH}" "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'ok 615.71.09\ncdi-failed nvidia-cdi-refresh.path\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — nvidia-cdi-refresh.path failed (see -t doctor)" ]
  ! grep -q "reboot required" "${_DOTFILES_RUN_TMPDIR}/result_apt"
}

@test "_update_record_end apt not-loaded with flag and pkgs stays outside the reboot note" {
  _nv_apt_setup
  touch "${_REBOOT_REQUIRED_PATH}"
  printf "linux-image-6.8.0-58-generic\n" > "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'not-loaded 615.71.09\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — reboot required (linux-image-6.8.0-58-generic) — nvidia module not loaded (615.71.09 installed)" ]
}

@test "_update_record_end apt cdi-failed with flag and pkgs follows the reboot note" {
  _nv_apt_setup
  touch "${_REBOOT_REQUIRED_PATH}"
  printf "linux-image-6.8.0-58-generic\n" > "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'ok 615.71.09\ncdi-failed nvidia-cdi-refresh.path\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes — reboot required (linux-image-6.8.0-58-generic) — nvidia-cdi-refresh.path failed (see -t doctor)" ]
}

@test "_update_record_end apt empty driver state adds nothing" {
  _nv_apt_setup
  rm -f "${_REBOOT_REQUIRED_PATH}" "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { :; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes" ]
}

@test "_update_record_end apt ok and cdi-unknown leave the line unchanged" {
  _nv_apt_setup
  rm -f "${_REBOOT_REQUIRED_PATH}" "${_REBOOT_REQUIRED_PKGS_PATH}"
  _nvidia_driver_state() { printf 'ok 615.71.09\ncdi-unknown nvidia-cdi-refresh.path\n'; }
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "no changes" ]
}

# ── _update_ok ───────────────────────────────────────────────────────────────

@test "_update_ok writes OK status and result files" {
  _update_ok "brew-drift" "formulae clean, taps clean"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew-drift")" = "OK" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew-drift")" = "formulae clean, taps clean" ]
}

# ── _update_warn ─────────────────────────────────────────────────────────────

@test "_update_warn writes WARN status and result files" {
  _update_warn "brew-drift" "3 untracked formulae"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew-drift")" = "WARN" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew-drift")" = "3 untracked formulae" ]
}

@test "_update_fail writes FAIL status and result files" {
  _update_fail "brew-drift" "3 untracked formulae"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew-drift")" = "FAIL" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew-drift")" = "3 untracked formulae" ]
}

# ── _update_summary WARN support ─────────────────────────────────────────────

@test "_update_summary: WARN section printed with [WARN] prefix" {
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew-drift"
  printf "2 untracked formulae\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew-drift"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"[WARN] brew-drift"* ]]
  [[ "$output" == *"2 untracked formulae"* ]]
}

@test "_update_summary: WARN counted in warnings, not failures" {
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew-drift"
  printf "1 untracked formula\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew-drift"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 warnings"* ]]
  [[ "$output" != *"1 failed"* ]]
}

@test "_update_summary aligns the reason column at the 20-char field width" {
  # zsh-autosuggestions is 19 chars, the longest section name. A field
  # narrower than a name never truncates it, so a row for THAT name alone
  # renders identically whatever the field width is set to -- it cannot
  # discriminate on its own. What the width actually controls is every
  # SHORTER name's reason column: at %-16s "brew" pads to 16, 4 columns
  # short of where the 19-char row's reason lands at %-20s. Seed both a
  # short and the longest name and assert their reason columns share one
  # offset -- the wrong implementation (%-16s, or %-19s before the 2-space
  # gutter fix) fails this because "brew" pads to a narrower field than
  # "zsh-autosuggestions" already occupies on its own.
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions"
  printf "also fine\n" > "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions"
  run _update_summary
  [ "$status" -eq 0 ]
  local _expected_brew _expected_zsh
  _expected_brew=$(printf "[OK]   %-20s %s" "brew" "no changes")
  _expected_zsh=$(printf "[OK]   %-20s %s" "zsh-autosuggestions" "also fine")
  [[ "$output" == *"${_expected_brew}"* ]]
  [[ "$output" == *"${_expected_zsh}"* ]]
}

@test "_UPDATE_SECTION_ORDER's longest name always leaves the reason column's 2-space gutter" {
  # The pad width the summary table renders at is not restated here as a
  # literal number -- it is read back out of the same printf format the
  # production code uses, so a deliberate future width change needs no
  # edit here. What IS computed is the invariant that must hold regardless
  # of that width: the render is "%-<pad>s" followed by one literal space,
  # so the total gutter is (pad - name_length) + 1. A 2-space gutter
  # therefore requires the longest name to be at least 1 character shorter
  # than the pad -- (pad - max) >= 1. Mutation-confirmed: inserting a
  # 22-char member into _UPDATE_SECTION_ORDER, with nothing else changed,
  # makes this go red; restoring the array makes it green again. The
  # fixed-width test above cannot catch that mutation at all -- its oracle
  # is a hand-typed printf format that matches production byte-for-byte
  # and says nothing about names the array doesn't have yet.
  local _max=0 _n
  for _n in "${_UPDATE_SECTION_ORDER[@]}"; do
    (( ${#_n} > _max )) && _max=${#_n}
  done

  local _pad_width
  _pad_width=$(grep -m1 -oE '%-[0-9]+s' "${REPO_ROOT}/lib/update_summary.sh" | grep -oE '[0-9]+')
  [ -n "${_pad_width}" ]

  (( _pad_width - _max >= 1 ))
}

@test "_update_summary: detail block printed after table" {
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew-drift"
  printf "1 untracked formulae\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew-drift"
  printf "brew-drift details:\n  Untracked:\n    bat\n" \
    > "${_DOTFILES_RUN_TMPDIR}/detail_brew-drift"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *"brew-drift details:"* ]]
  [[ "$output" == *"bat"* ]]
}

@test "_update_summary: a backslash in a result is printed literally and later rows survive" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf '%s\n' 'a\cb \033[31mred' > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_pip"
  printf "later row\n" > "${_DOTFILES_RUN_TMPDIR}/result_pip"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *'a\cb \033[31mred'* ]]
  [[ "$output" != *$'\x1b'* ]]
  [[ "$output" == *"later row"* ]]
  [[ "$output" == *"2 sections: 2 OK, 0 failed, 0 warnings, 0 skipped"* ]]
}

@test "_update_summary: a backslash in a detail is printed literally and later details survive" {
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_apt"
  printf "warned\n" > "${_DOTFILES_RUN_TMPDIR}/result_apt"
  printf '%s\n' 'x\cy\nz' > "${_DOTFILES_RUN_TMPDIR}/detail_apt"
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew-drift"
  printf "drifted\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew-drift"
  printf "later detail\n" > "${_DOTFILES_RUN_TMPDIR}/detail_brew-drift"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" == *'x\cy\nz'* ]]
  [[ "$output" == *"later detail"* ]]
  grep -qF 'x\cy\nz' "${UPDATE_LOG_PATH}"
  grep -qF "later detail" "${UPDATE_LOG_PATH}"
}

@test "_update_summary: rows, totals and details each end on their own line" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  printf "WARN\n" > "${_DOTFILES_RUN_TMPDIR}/status_apt"
  printf "warned\n" > "${_DOTFILES_RUN_TMPDIR}/result_apt"
  printf "apt detail\n" > "${_DOTFILES_RUN_TMPDIR}/detail_apt"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" != *'\n'* ]]
  [[ "$output" == *$'no changes\n'* ]]
  [[ "$output" == *$'skipped\n\napt detail\n'* ]]
}

@test "_update_summary: no detail block when no detail file exists" {
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  printf "no changes\n" > "${_DOTFILES_RUN_TMPDIR}/result_brew"
  run _update_summary
  [ "$status" -eq 0 ]
  [[ "$output" != *"details:"* ]]
}

# ── _update_record_start tpm/tfenv/zsh-autosuggestions ───────────────────────

@test "_update_record_start tpm: records the HEAD SHA as its pre-snapshot" {
  export HOME="${BATS_TEST_TMPDIR}"
  _update_git() { printf 'abc1234\n'; }
  _update_record_start "tpm"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/pre_tpm")" = "abc1234" ]
}

@test "_update_record_start tfenv: records the HEAD SHA as its pre-snapshot" {
  export HOME="${BATS_TEST_TMPDIR}"
  _update_git() { printf 'abc1234\n'; }
  _update_record_start "tfenv"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/pre_tfenv")" = "abc1234" ]
}

@test "_update_record_start zsh-autosuggestions: records the HEAD SHA as its pre-snapshot" {
  export HOME="${BATS_TEST_TMPDIR}"
  _update_git() { printf 'abc1234\n'; }
  _update_record_start "zsh-autosuggestions"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/pre_zsh-autosuggestions")" = "abc1234" ]
}

# ── _update_record_start npm ──────────────────────────────────────────────────

@test "_update_record_start npm: creates pre-snapshot file" {
  export MOCK_NPM_LIST_OUTPUT="── firecrawl-mcp@0.1.0"
  _update_record_start "npm"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_npm" ]
}

# ── _update_record_end npm ────────────────────────────────────────────────────

@test "_update_record_end npm: reports package updates when changed" {
  export MOCK_NPM_LIST_OUTPUT="── firecrawl-mcp@0.1.0"
  _update_record_start "npm"
  export MOCK_NPM_LIST_OUTPUT="── firecrawl-mcp@0.2.0"
  _update_record_end "npm" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_npm"
  grep -q "package(s)" "${_DOTFILES_RUN_TMPDIR}/result_npm"
  grep -q "firecrawl-mcp" "${_DOTFILES_RUN_TMPDIR}/result_npm"
}

@test "_update_record_end npm: reports no changes when packages unchanged" {
  export MOCK_NPM_LIST_OUTPUT="── firecrawl-mcp@0.1.0"
  _update_record_start "npm"
  _update_record_end "npm" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_npm"
}

@test "_update_record_end npm: reports the change list unavailable when no pre-snapshot" {
  _update_record_end "npm" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_npm")" = "updated; change list unavailable (snapshot failed)" ]
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_npm"
}

# ── _update_record_end git-SHA group ─────────────────────────────────────────

@test "_update_record_end tpm: reports commit count when updates found" {
  printf "abc1234\n" > "${_DOTFILES_RUN_TMPDIR}/pre_tpm"
  _update_git_diff() { printf "abc1234 update tpm to latest\n"; }
  _update_record_end "tpm" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_tpm"
  grep -q "1 commit(s)" "${_DOTFILES_RUN_TMPDIR}/result_tpm"
}

@test "_update_record_end tfenv: reports no changes when no new commits" {
  printf "abc1234\n" > "${_DOTFILES_RUN_TMPDIR}/pre_tfenv"
  _update_record_end "tfenv" 0
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_tfenv"
}

@test "_update_record_end zsh-autosuggestions: reports the change list unavailable when no pre-snapshot" {
  _update_record_end "zsh-autosuggestions" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions")" = "updated; change list unavailable (snapshot failed)" ]
}

# ── _update_record_end default case ──────────────────────────────────────────

@test "_update_record_end: default case claims no change it did not measure" {
  _update_record_end "cheat.sh" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_cheat.sh")" = "ran" ]
}

@test "_update_record_end brew: reports cask-only update when formulae unchanged" {
  printf "git\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "old-app\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git"
  export MOCK_BREW_LIST_CASK="new-app"
  _update_record_end "brew" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_brew"
  grep -q "1 cask(s)" "${_DOTFILES_RUN_TMPDIR}/result_brew"
  grep -q "new-app" "${_DOTFILES_RUN_TMPDIR}/result_brew"
  [[ "$(<"${_DOTFILES_RUN_TMPDIR}/result_brew")" != *"formulae"* ]]
}

@test "_update_record_end brew: reports both formulae and cask updates" {
  printf "git 2.44.0\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_formula"
  printf "old-app\n" > "${_DOTFILES_RUN_TMPDIR}/pre_brew_cask"
  export MOCK_BREW_LIST_FORMULA="git 2.45.0"
  export MOCK_BREW_LIST_CASK="new-app"
  _update_record_end "brew" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_brew"
  grep -q "formulae" "${_DOTFILES_RUN_TMPDIR}/result_brew"
  grep -q "cask(s)" "${_DOTFILES_RUN_TMPDIR}/result_brew"
  # Two real lines, not one line holding a literal \n for printf '%b' to expand.
  run ! grep -qF '\n' "${_DOTFILES_RUN_TMPDIR}/result_brew"
  [ "$(wc -l < "${_DOTFILES_RUN_TMPDIR}/result_brew")" -eq 2 ]
}

@test "_update_record_end gems: reports the change list unavailable when no pre-snapshot" {
  rm -f "${_DOTFILES_RUN_TMPDIR}/pre_gems"
  _update_record_end "gems" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_gems"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "updated; change list unavailable (snapshot failed)" ]
}

@test "_update_record_end pip: reports no changes when pip_outdated is empty" {
  touch "${_DOTFILES_RUN_TMPDIR}/pip_outdated"
  _update_record_end "pip" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_pip"
  grep -q "no changes" "${_DOTFILES_RUN_TMPDIR}/result_pip"
}

@test "_update_record_end pip: reports updated when no pip_outdated file" {
  rm -f "${_DOTFILES_RUN_TMPDIR}/pip_outdated"
  _update_record_end "pip" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_pip"
  grep -q "updated" "${_DOTFILES_RUN_TMPDIR}/result_pip"
}

@test "_update_record_end zsh-autosuggestions: reports commit count when pre-snapshot and updates found" {
  printf "abc1234\n" > "${_DOTFILES_RUN_TMPDIR}/pre_zsh-autosuggestions"
  _update_git_diff() { printf "abc1234 update zsh-autosuggestions\n"; }
  _update_record_end "zsh-autosuggestions" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_zsh-autosuggestions"
  grep -q "1 commit(s)" "${_DOTFILES_RUN_TMPDIR}/result_zsh-autosuggestions"
}

@test "_update_record_end softwareupdate: reports the change list unavailable when no pre-snapshot" {
  rm -f "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate"
  _update_record_end "softwareupdate" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_softwareupdate"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "updated; change list unavailable (snapshot failed)" ]
}

@test "_update_record_end claude: reports the change list unavailable when no pre-snapshot" {
  rm -f "${_DOTFILES_RUN_TMPDIR}/pre_claude"
  _update_record_end "claude" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_claude"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" = "updated; change list unavailable (snapshot failed)" ]
}

@test "_update_record_end snap: reports the change list unavailable when no pre-snapshot" {
  rm -f "${_DOTFILES_RUN_TMPDIR}/pre_snap"
  _update_record_end "snap" 0
  grep -q "OK" "${_DOTFILES_RUN_TMPDIR}/status_snap"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_snap")" = "updated; change list unavailable (snapshot failed)" ]
}

# ── _UPDATE_SECTION_ORDER ─────────────────────────────────────────────────────

@test "_UPDATE_SECTION_ORDER puts ai-config immediately before claude" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"ai-config claude"* ]]
}

@test "_UPDATE_SECTION_ORDER includes git-repos immediately followed by legacy-rsync" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"git-repos legacy-rsync"* ]]
}

@test "_UPDATE_SECTION_ORDER places gitleaks between legacy-rsync and git-hooks" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"git-repos legacy-rsync gitleaks git-hooks"* ]]
}

# Full run_update (every UPDATE_* flag unset, so _run_all=1) with the neighbouring
# sections stubbed; install_gitleaks is the only stub that varies. Each helper
# records into MOCK_CALLS_FILE so the tests can prove git-hooks still ran.
# HAS_AWS and HAS_RUST come from the host's real profile; left set, the aws
# section's signature check fails here and turns the run's rc non-zero.
_stub_run_update_neighbours() {
  unset HAS_AWS HAS_RUST
  setup_ai_config() { return 0; }
  sync_git_repos() { return 0; }
  sync_legacy_dirs() { return 0; }
  install_git_hooks_all_repos() { printf 'HOOKS_SWEEP\n' >> "${MOCK_CALLS_FILE}"; return 0; }
}

@test "run_update: install_gitleaks rc 0 records an OK gitleaks row" {
  _stub_run_update_neighbours
  install_gitleaks() { return 0; }
  run run_update
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -E '\[OK\][^a-z]*gitleaks'
}

@test "run_update: install_gitleaks executes before the git-hooks sweep" {
  _stub_run_update_neighbours
  install_gitleaks() { printf 'GITLEAKS\n' >> "${MOCK_CALLS_FILE}"; return 0; }
  run run_update
  [ "$status" -eq 0 ]
  local _g _h
  _g="$(grep -n '^GITLEAKS$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  _h="$(grep -n '^HOOKS_SWEEP$' "${MOCK_CALLS_FILE}" | head -1 | cut -d: -f1)"
  [ -n "${_g}" ]
  [ -n "${_h}" ]
  [ "${_g}" -lt "${_h}" ]
}

@test "run_update: install_gitleaks rc 1 records a FAIL gitleaks row and git-hooks still runs" {
  _stub_run_update_neighbours
  install_gitleaks() { printf 'GITLEAKS\n' >> "${MOCK_CALLS_FILE}"; printf 'gitleaks: boom\n'; return 1; }
  run run_update
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -E '\[FAIL\][^a-z]*gitleaks'
  grep -q '^HOOKS_SWEEP$' "${MOCK_CALLS_FILE}"
}

@test "run_update: install_gitleaks rc 2 records a WARN gitleaks row and the run exits 0" {
  _stub_run_update_neighbours
  install_gitleaks() { printf 'gitleaks: constants newer\n'; return 2; }
  run run_update
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | grep -E '\[WARN\][^a-z]*gitleaks'
  # run_update makes its own run tmpdir, so the detail file is read back through
  # the summary's detail block, which prints detail_<section> verbatim.
  [[ "$output" == *"[gitleaks warning output]"* ]]
  [[ "$output" == *"gitleaks: constants newer"* ]]
  grep -q '^HOOKS_SWEEP$' "${MOCK_CALLS_FILE}"
}

@test "_UPDATE_SECTION_ORDER includes aws and rust after git-hooks" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"git-hooks aws rust"* ]]
}

@test "_UPDATE_SECTION_ORDER includes cargo-tools immediately after rust, then pinned-uv, then elan" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"rust cargo-tools pinned-uv elan oh-my-zsh"* ]]
}

@test "_UPDATE_SECTION_ORDER includes zsh-autosuggestions immediately after oh-my-zsh" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"oh-my-zsh zsh-autosuggestions"* ]]
}

@test "_UPDATE_SECTION_ORDER includes pyenv-shims immediately after pip-check" {
  local _joined
  _joined="${_UPDATE_SECTION_ORDER[*]}"
  [[ "${_joined}" == *"pip-check pyenv-shims"* ]]
}

@test "_update_summary prints a git-hooks row with the literal result production writes, not a fabricated counts string" {
  # _update_record_end's git-hooks) arm writes "updated" outside --dry-run
  # (the dry-run text is pinned by the two _update_record_end git-hooks
  # tests below). The sweep's own "N checked, M
  # updated, G gaps" line goes to log_info (~/.dotfiles-update.log), never
  # into this table -- do NOT restore a counts-string fixture here; that
  # only round-trips a fabricated literal through pre-existing generic
  # rendering code and proves nothing about the git-hooks wiring. Seed
  # "updated" (what production actually writes) and assert on the
  # git-hooks row specifically: a bare `[[ "$output" == *"updated"* ]]`
  # would pass against nearly any other OK section's row too.
  printf "OK\n" > "${_DOTFILES_RUN_TMPDIR}/status_git-hooks"
  printf "updated\n" > "${_DOTFILES_RUN_TMPDIR}/result_git-hooks"
  run _update_summary
  [ "$status" -eq 0 ]
  local _row
  _row=$(grep 'git-hooks' <<< "$output")
  [[ "${_row}" == "[OK]"*"git-hooks"*"updated" ]]
}

@test "_update_record_end git-hooks under DRY_RUN records OK and dry run: install skipped" {
  export DRY_RUN=1
  _update_record_end "git-hooks" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-hooks")" = "OK" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_git-hooks")" = "dry run: install skipped" ]
}

@test "_update_record_end git-hooks without DRY_RUN records checked" {
  # bats inherits the caller's environment; a DRY_RUN exported by the
  # invoking shell would otherwise turn this into a second dry-run case.
  unset DRY_RUN
  _update_record_end "git-hooks" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-hooks")" = "OK" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_git-hooks")" = "checked" ]
}

# ── _update_record_start legacy-rsync ─────────────────────────────────────────

@test "_update_record_start legacy-rsync case skips via _update_skip when not studio" {
  _is_legacy_sync_host() { return 1; }
  _update_record_start "legacy-rsync"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "SKIP" ]
}

@test "_update_record_start legacy-rsync case does not skip on studio" {
  _is_legacy_sync_host() { return 0; }
  _update_record_start "legacy-rsync"
  # Not skipped: only the STARTED marker _update_record_start writes for every section.
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "STARTED" ]
}

@test "_update_record_start legacy-rsync case under dry-run skips with reason dry run, not not studio" {
  # MOCK_HOSTNAME_OUTPUT=studio is mandatory here: it makes _is_legacy_sync_host
  # (unstubbed, real hostname mock) true, so absent the DRY_RUN branch this case
  # would fall through to the else arm and NOT skip at all -- collapsing this
  # test with the "does not skip on studio" test above. Asserting the reason
  # TEXT (not just that a skip happened) is what proves the dry-run branch fired
  # ahead of the studio check rather than merely agreeing with it (tdd.md E5).
  export MOCK_HOSTNAME_OUTPUT=studio
  export DRY_RUN=1
  _update_record_start "legacy-rsync"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_legacy-rsync")" = "dry run" ]
}

@test "_update_record_start legacy-rsync case on a non-studio host under dry-run records not studio, not dry run" {
  # bug-scan W2: the true, permanent cause on a non-studio host is "not
  # studio" -- it would never run whether or not --dry-run was passed. Under
  # the pre-fix ordering (dry-run checked first) this recorded "dry run",
  # which reads as "the section would have run without the flag" when it
  # never would. A non-default hostname makes _is_legacy_sync_host false
  # without stubbing it, so this exercises the real (unstubbed) host check.
  export MOCK_HOSTNAME_OUTPUT=not-studio-at-all
  export DRY_RUN=1
  _update_record_start "legacy-rsync"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_legacy-rsync")" = "not studio" ]
}

@test "_update_record_start git-repos case under dry-run writes no SKIP file" {
  # Pins the granularity decision: git-repos has no case arm in
  # _update_record_start (it falls through to the generic `*) ;;` branch) and
  # must stay that way under dry-run. git_repo_status/pull --ff-only are
  # line-gated (Task 3), not section-gated, so a [SKIP] git-repos row would
  # falsely claim working trees never moved.
  export DRY_RUN=1
  _update_record_start "git-repos"
  # Not skipped: only the STARTED marker _update_record_start writes for every section.
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_git-repos")" = "STARTED" ]

  # test-quality-review W4: git-repos has no case arm at all, dry-run or not,
  # so the STARTED marker above is all it gets. This positive companion, in
  # the same test and the same DRY_RUN=1 environment, proves the case logic
  # ran: the sibling legacy-rsync arm DOES overwrite the marker with SKIP here
  # (default mock hostname is not "studio").
  _update_record_start "legacy-rsync"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_legacy-rsync")" = "SKIP" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_legacy-rsync")" = "not studio" ]
}

# ── _ledger_write_run_entry: make_version field (macOS-only) ─────────────────
#
# _ledger_write_run_entry no-ops until both started_at (in _DOTFILES_RUN_TMPDIR,
# already aliased to BATS_TEST_TMPDIR by this file's setup()) and a machine-id
# (under HOME/.config/dotfiles) exist -- see the two guards at the top of
# _ledger_write_run_entry in lib/update_summary.sh.
# Each test seeds both explicitly under HOME, which setup() points at a
# per-test fixture directory.

_seed_ledger_run_files() {
  printf '2026-08-12T00:00:00Z\n'  > "${_DOTFILES_RUN_TMPDIR}/started_at"
  printf '1755000000\n'            > "${_DOTFILES_RUN_TMPDIR}/start_epoch"
  printf 'make-version-run-uuid\n' > "${_DOTFILES_RUN_TMPDIR}/run_id"
  printf 'deadbeef1234\n'          > "${_DOTFILES_RUN_TMPDIR}/git_sha"
  rm -f "${_DOTFILES_RUN_TMPDIR}/ledger_written"
}

_seed_machine_id() {
  mkdir -p "${HOME}/.config/dotfiles"
  printf 'test-machine-uuid\n' > "${HOME}/.config/dotfiles/machine-id"
}

# A directory holding only a `make` that prints ${1} as `make --version`'s
# first line and exits 0. Prepended ahead of tests/mocks/ (already on PATH via
# load_mocks in setup()) so it shadows the shared make mock, which only logs
# the call and emits no version text -- see tests/mocks/make.
_mk_versioned_make() {
  local _version_line="${1:?_mk_versioned_make: version line required}"
  local _dir
  _dir="$(mktemp -d)"
  cat > "${_dir}/make" << EOF
#!/usr/bin/env bash
printf '%s\n' "${_version_line}"
exit 0
EOF
  chmod +x "${_dir}/make"
  printf '%s' "${_dir}"
}

# A `make` that fails outright (no stdout, exit 1) -- simulates make missing
# or erroring on --version.
_mk_broken_make() {
  local _dir
  _dir="$(mktemp -d)"
  cat > "${_dir}/make" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "${_dir}/make"
  printf '%s' "${_dir}"
}

# Ledger mock that captures the JSON payload it received on stdin.
_mk_ledger_capture() {
  local _capture_file="${1:?_mk_ledger_capture: capture path required}"
  local _dir
  _dir="$(mktemp -d)"
  cat > "${_dir}/ledger" << EOF
#!/usr/bin/env bash
cat > "${_capture_file}"
exit 0
EOF
  chmod +x "${_dir}/ledger"
  printf '%s' "${_dir}"
}

@test "_ledger_write_run_entry (case 17): macOS with GNU make 4.x records make_version 4" {
  export HOME="${BATS_TEST_TMPDIR}"
  unset LINUX UBUNTU
  export MACOS=1
  _seed_ledger_run_files
  _seed_machine_id

  local _captured="${BATS_TEST_TMPDIR}/captured_17.json"
  local _make_dir _ledger_dir
  _make_dir="$(_mk_versioned_make "GNU Make 4.4.1")"
  _ledger_dir="$(_mk_ledger_capture "${_captured}")"

  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "update" 0
  [ "$status" -eq 0 ]
  grep -q '"make_version": "4"' "${_captured}"
}

@test "_ledger_write_run_entry (case 18): unparseable make --version records unknown, not 3 and not empty" {
  export HOME="${BATS_TEST_TMPDIR}"
  unset LINUX UBUNTU
  export MACOS=1
  _seed_ledger_run_files
  _seed_machine_id

  local _captured="${BATS_TEST_TMPDIR}/captured_18.json"
  local _make_dir _ledger_dir
  _make_dir="$(_mk_broken_make)"
  _ledger_dir="$(_mk_ledger_capture "${_captured}")"

  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "update" 0
  [ "$status" -eq 0 ]
  grep -q '"make_version": "unknown"' "${_captured}"
  run grep '"make_version": "3"' "${_captured}"
  [ "$status" -ne 0 ]
  run grep '"make_version": ""' "${_captured}"
  [ "$status" -ne 0 ]
}

# Proves case 18 can actually fail: run the identical harness against a make
# that DOES report a real version, and confirm the "unknown" assertion no
# longer holds. If make_version detection ever regresses to writing "unknown"
# unconditionally (or writing a real value unconditionally), one of case 18
# or this test goes red -- neither alone would catch a regression toward the
# other constant.
@test "_ledger_write_run_entry (case 18 mutation guard): a version-bearing probe does not also read as unknown" {
  export HOME="${BATS_TEST_TMPDIR}"
  unset LINUX UBUNTU
  export MACOS=1
  _seed_ledger_run_files
  _seed_machine_id

  local _captured="${BATS_TEST_TMPDIR}/captured_18b.json"
  local _make_dir _ledger_dir
  _make_dir="$(_mk_versioned_make "GNU Make 4.4.1")"
  _ledger_dir="$(_mk_ledger_capture "${_captured}")"

  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "update" 0
  [ "$status" -eq 0 ]
  grep -q '"make_version": "4"' "${_captured}"
  run grep '"make_version": "unknown"' "${_captured}"
  [ "$status" -ne 0 ]
}

@test "_ledger_write_run_entry (case 19): Linux writes no make_version field, and the entry is still written" {
  export HOME="${BATS_TEST_TMPDIR}"
  unset MACOS
  export LINUX=1 UBUNTU=1
  _seed_ledger_run_files
  _seed_machine_id

  local _captured="${BATS_TEST_TMPDIR}/captured_19.json"
  local _ledger_dir
  _ledger_dir="$(_mk_ledger_capture "${_captured}")"

  PATH="${_ledger_dir}:${PATH}" run _ledger_write_run_entry "update" 0
  [ "$status" -eq 0 ]
  grep -q '"run_type": "update"' "${_captured}"
  run grep 'make_version' "${_captured}"
  [ "$status" -ne 0 ]
}

@test "_ledger_write_run_entry (case 20): major extraction is numeric, not a lexicographic comparison of full version strings" {
  export HOME="${BATS_TEST_TMPDIR}"
  unset LINUX UBUNTU
  export MACOS=1

  _seed_ledger_run_files
  _seed_machine_id
  local _captured_a="${BATS_TEST_TMPDIR}/captured_20a.json"
  local _make_dir _ledger_dir
  _make_dir="$(_mk_versioned_make "GNU Make 4.4.1")"
  _ledger_dir="$(_mk_ledger_capture "${_captured_a}")"
  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "update" 0
  [ "$status" -eq 0 ]
  grep -q '"make_version": "4"' "${_captured_a}"

  _seed_ledger_run_files
  local _captured_b="${BATS_TEST_TMPDIR}/captured_20b.json"
  _make_dir="$(_mk_versioned_make "GNU Make 3.81")"
  _ledger_dir="$(_mk_ledger_capture "${_captured_b}")"
  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "update" 0
  [ "$status" -eq 0 ]
  grep -q '"make_version": "3"' "${_captured_b}"

  # Both extracted values must be clean integers usable in an arithmetic
  # comparison. If the field ever held a full version string ("4.4.1")
  # instead of just the major, this `-ge`/`-lt` pair would throw a bash
  # arithmetic syntax error rather than silently ordering strings -- which is
  # exactly the failure a lexicographic comparison on full version strings
  # would paper over instead of surfacing.
  local _major_a _major_b
  _major_a=$(grep -oE '"make_version": "[0-9]+"' "${_captured_a}" | grep -oE '[0-9]+')
  _major_b=$(grep -oE '"make_version": "[0-9]+"' "${_captured_b}" | grep -oE '[0-9]+')
  [[ "${_major_a}" -ge "${_major_b}" ]]
  [[ "${_major_b}" -lt "${_major_a}" ]]
}

@test "_ledger_write_run_entry (case 21): make_version detection never changes the run's own exit code or success field" {
  export HOME="${BATS_TEST_TMPDIR}"
  unset LINUX UBUNTU
  export MACOS=1
  _seed_ledger_run_files
  _seed_machine_id

  local _captured_ok="${BATS_TEST_TMPDIR}/captured_21_ok.json"
  local _make_dir _ledger_dir
  _make_dir="$(_mk_versioned_make "GNU Make 4.4.1")"
  _ledger_dir="$(_mk_ledger_capture "${_captured_ok}")"
  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "setup_user" 0
  [ "$status" -eq 0 ]
  grep -q '"success": true' "${_captured_ok}"

  _seed_ledger_run_files
  local _captured_broken="${BATS_TEST_TMPDIR}/captured_21_broken.json"
  _make_dir="$(_mk_broken_make)"
  _ledger_dir="$(_mk_ledger_capture "${_captured_broken}")"
  PATH="${_ledger_dir}:${_make_dir}:${PATH}" run _ledger_write_run_entry "setup_user" 1
  [ "$status" -eq 0 ]
  grep -q '"success": false' "${_captured_broken}"
}

# ── _update_write_detail_from_warn ────────────────────────────────────────────

@test "_update_write_detail_from_warn keeps only [WARN] lines, ANSI stripped" {
  printf '\033[0;32m[INFO]\033[0m  syncing a\n\033[1;33m[WARN]\033[0m  a: skipped\n\033[0;32m[INFO]\033[0m  syncing b\n' \
    > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_warn "sec" "warning output"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "$(printf '[sec warning output]\n[WARN]  a: skipped')" ]
}

@test "_update_write_detail_from_warn caps at 20 lines and counts the rest" {
  local _i
  for _i in $(seq 1 25); do printf '[WARN]  r%d: skipped\n' "${_i}"; done > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_warn "sec" "warning output"
  [ "$(wc -l < "${_DOTFILES_RUN_TMPDIR}/detail_sec")" -eq 22 ]
  [ "$(sed -n 21p "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "[WARN]  r20: skipped" ]
  [ "$(tail -1 "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "... and 5 more" ]
}

@test "_update_write_detail_from_warn counts the one line past the cap" {
  local _i
  for _i in $(seq 1 21); do printf '[WARN]  r%d: skipped\n' "${_i}"; done > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_warn "sec" "warning output"
  [ "$(wc -l < "${_DOTFILES_RUN_TMPDIR}/detail_sec")" -eq 22 ]
  [ "$(tail -1 "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "... and 1 more" ]
}

@test "_update_write_detail_from_warn writes exactly 20 lines with no count at the cap" {
  local _i
  for _i in $(seq 1 20); do printf '[WARN]  r%d: skipped\n' "${_i}"; done > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_warn "sec" "warning output"
  [ "$(wc -l < "${_DOTFILES_RUN_TMPDIR}/detail_sec")" -eq 21 ]
  run ! command grep -q 'more$' "${_DOTFILES_RUN_TMPDIR}/detail_sec"
}

@test "_update_write_detail_from_warn falls back to the tail when there is no [WARN] line" {
  printf 'one repo skipped\n' > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_warn "sec" "warning output"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "$(printf '[sec warning output]\none repo skipped')" ]
}

@test "_update_write_detail_from_warn writes nothing for a missing or empty err file" {
  run _update_write_detail_from_warn "absent" "warning output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [[ ! -e "${_DOTFILES_RUN_TMPDIR}/detail_absent" ]]
  : > "${_DOTFILES_RUN_TMPDIR}/err_empty"
  _update_write_detail_from_warn "empty" "warning output"
  [[ ! -e "${_DOTFILES_RUN_TMPDIR}/detail_empty" ]]
}

# ── detail text cut to printable ASCII ────────────────────────────────────────

@test "_update_printable: keeps printable ASCII only in a UTF-8 locale" {
  local _out
  _out="$(LC_ALL=C.UTF-8 _update_printable $'a\xe2\x80\xaeb\x1b[1m\\c\xc2\x85 \xc3\xa9 z')"
  [ "${_out}" = 'ab\c  z' ]
}

@test "_update_printable: an empty argument prints nothing" {
  run _update_printable ''
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_update_write_detail_from_err drops control bytes and non-ASCII from the tail" {
  printf 'boom\033[2Kgone\a \xc3\xa9 tail\n\033[31mred\033[0m\n' > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_err "sec" "error output"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "$(printf '[sec error output]\nboomgone  tail\nred')" ]
}

@test "_update_write_detail_from_err keeps a tab as a space, so tab-separated words stay apart" {
  printf 'col1\tcol2\n\tindented\n' > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_err "sec" "error output"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "$(printf '[sec error output]\ncol1 col2\n indented')" ]
}

@test "_update_write_detail_from_err turns our own non-ASCII punctuation into ASCII" {
  printf 'pyenv not found on PATH \xe2\x80\x94 rehash skipped\na \xe2\x86\x92 b \xe2\x94\x80\xe2\x94\x80 \xe2\x94\x9c\xe2\x94\x94\n' \
    > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_err "sec" "error output"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "$(printf '[sec error output]\npyenv not found on PATH - rehash skipped\na -> b -- ++')" ]
}

@test "_update_write_detail_from_err does not let control-only lines push the cause out of the window" {
  local _i
  { printf 'the real cause\n'; for _i in $(seq 1 10); do printf '\033[1A\033[2K\r\n'; done; } \
    > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_err "sec" "error output"
  command grep -qx 'the real cause' "${_DOTFILES_RUN_TMPDIR}/detail_sec"
}

@test "_update_write_detail_from_warn drops control bytes from [WARN] lines" {
  printf '[WARN]  x\033]0;title\ay\n' > "${_DOTFILES_RUN_TMPDIR}/err_sec"
  _update_write_detail_from_warn "sec" "warning output"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/detail_sec")" = "$(printf '[sec warning output]\n[WARN]  x]0;titley')" ]
}

# ── Cluster G: snapshot honesty (2026-10-27 audit #7, #12 and failed snapshots) ─

_unknown_result='updated; change list unavailable (snapshot failed)'

@test "brew: a failed before-snapshot reads unavailable, not every formula changed" {
  export MOCK_BREW_LIST_FORMULA="git wget" MOCK_BREW_LIST_EXIT=1
  _update_record_start "brew"
  export MOCK_BREW_LIST_EXIT=0
  _update_record_end "brew" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/status_brew")" = "OK" ]
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "${_unknown_result}" ]
}

@test "brew: a failed after-snapshot reads unavailable, not no changes" {
  export MOCK_BREW_LIST_FORMULA="git wget"
  _update_record_start "brew"
  export MOCK_BREW_LIST_EXIT=1
  _update_record_end "brew" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "${_unknown_result}" ]
}

@test "brew: snapshots that both succeed still report no changes" {
  export MOCK_BREW_LIST_FORMULA="git wget"
  _update_record_start "brew"
  _update_record_end "brew" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "no changes" ]
}

@test "gems: a failed gem list reads unavailable, not no changes" {
  export MOCK_GEM_LIST_OUTPUT="rake (13.0)" MOCK_GEM_LIST_EXIT=1
  _update_record_start "gems"
  _update_record_end "gems" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "${_unknown_result}" ]
}

@test "gems: old rubies and gems that could not be removed turn a good update into a WARN that names them" {
  printf 'a (1.0)\n' > "${_DOTFILES_RUN_TMPDIR}/pre_gems"
  export MOCK_GEM_LIST_OUTPUT="a (1.0)"
  _update_record_end "gems" 0
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/status_gems")" = "OK" ]
  printf 'gems of old ruby 3.4.7\nold ruby 3.4.8\n' > "${_DOTFILES_RUN_TMPDIR}/prune_failed_rubies"
  _update_record_end "gems" 0
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/status_gems")" = "WARN" ]
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "no changes; could not remove gems of old ruby 3.4.7, old ruby 3.4.8" ]
  # A later section leaves the gems row alone.
  _update_record_end "cheat.sh" 0
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/status_cheat.sh")" = "OK" ]
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "no changes; could not remove gems of old ruby 3.4.7, old ruby 3.4.8" ]
  _update_record_end "gems" 1
  [ "$(< "${_DOTFILES_RUN_TMPDIR}/status_gems")" = "FAIL" ]
}

@test "gems: the snapshot uses the gem update_gems uses (rbenv shims on Linux)" {
  export LINUX=1 HOME="${BATS_TEST_TMPDIR}/home"
  unset MACOS
  mkdir -p "${HOME}/.rbenv/shims"
  printf '#!/usr/bin/env bash\nprintf "shim-gem (1.0)\\n"\n' > "${HOME}/.rbenv/shims/gem"
  chmod +x "${HOME}/.rbenv/shims/gem"
  export MOCK_GEM_LIST_OUTPUT="path-gem (1.0)"
  _update_record_start "gems"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/pre_gems")" = "shim-gem (1.0)" ]
}

@test "git section: an unreadable checkout reads unavailable, not no changes" {
  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}/.tmux/plugins/tpm"
  export MOCK_GIT_EXIT=128
  _update_record_start "tpm"
  [[ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_tpm" ]]
  export MOCK_GIT_EXIT=0
  _update_record_end "tpm" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_tpm")" = "${_unknown_result}" ]
}

@test "git section: an empty before-SHA is no snapshot" {
  export HOME="${BATS_TEST_TMPDIR}/home"
  _update_git() { return 0; }
  _update_record_start "tfenv"
  [[ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_tfenv" ]]
}

@test "git section: a failed git log reads unavailable, not no changes" {
  printf 'abc1234\n' > "${_DOTFILES_RUN_TMPDIR}/pre_oh-my-zsh"
  _update_git_diff() { return 128; }
  _update_record_end "oh-my-zsh" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_oh-my-zsh")" = "${_unknown_result}" ]
}

@test "softwareupdate: the result names what installed, not what was available" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT=$'* Label: A-1\n* Label: B-2'
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT_AFTER='* Label: B-2'
  _update_record_start "softwareupdate"
  softwareupdate --install --all
  _update_record_end "softwareupdate" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "1 update(s) installed (A-1); 1 still pending (B-2)" ]
}

@test "softwareupdate: nothing installed and nothing pending reads no changes" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT=''
  _update_record_start "softwareupdate"
  _update_record_end "softwareupdate" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "no changes" ]
}

@test "softwareupdate: everything installed names it with nothing pending" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT='* Label: A-1'
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT_AFTER=''
  _update_record_start "softwareupdate"
  softwareupdate --install --all
  _update_record_end "softwareupdate" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "1 update(s) installed (A-1)" ]
}

@test "softwareupdate: a failed softwareupdate -l reads unavailable, not no changes" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT='* Label: A-1' MOCK_SOFTWAREUPDATE_LIST_EXIT=1
  _update_record_start "softwareupdate"
  _update_record_end "softwareupdate" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "${_unknown_result}" ]
}

@test "_update_capture removes the file when the command fails, keeps it when it succeeds" {
  _update_capture "${BATS_TEST_TMPDIR}/ok" printf 'x\n'
  [ "$(cat "${BATS_TEST_TMPDIR}/ok")" = "x" ]
  printf 'stale\n' > "${BATS_TEST_TMPDIR}/bad"
  _update_capture "${BATS_TEST_TMPDIR}/bad" false
  [[ ! -e "${BATS_TEST_TMPDIR}/bad" ]]
}

@test "gems: a gem list that fails only after the update reads unavailable" {
  export MOCK_GEM_LIST_OUTPUT="rake (13.0)"
  _update_record_start "gems"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_gems" ]
  export MOCK_GEM_LIST_EXIT=1
  _update_record_end "gems" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_gems")" = "${_unknown_result}" ]
}

@test "softwareupdate: a listing that fails only after the install reads unavailable" {
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT='* Label: A-1'
  _update_record_start "softwareupdate"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate" ]
  export MOCK_SOFTWAREUPDATE_LIST_EXIT=1
  _update_record_end "softwareupdate" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "${_unknown_result}" ]
}

@test "gems: without _ruby_gem_path_prefix loaded the snapshot fails, never lists PATH's gem" {
  export MOCK_GEM_LIST_OUTPUT="rake (13.0)"
  unset -f _ruby_gem_path_prefix
  _update_record_start "gems"
  [[ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_gems" ]]
}

@test "_ruby_gem_path_prefix: chruby dir on macOS, rbenv shims on Linux, nothing when absent" {
  export RUBY_VER="4.0.5"
  unset LINUX
  export MACOS=1
  [ -z "$(_ruby_gem_path_prefix)" ]
  mkdir -p "${HOME}/.rubies/ruby-4.0.5/bin"
  [ "$(_ruby_gem_path_prefix)" = "${HOME}/.rubies/ruby-4.0.5/bin:" ]
  unset MACOS
  export LINUX=1
  [ -z "$(_ruby_gem_path_prefix)" ]
  mkdir -p "${HOME}/.rbenv/shims"
  [ "$(_ruby_gem_path_prefix)" = "${HOME}/.rbenv/shims:" ]
}

@test "brew: any one of the four snapshots failing reads unavailable" {
  local _list _when
  for _list in FORMULA CASK; do
    for _when in before after; do
      rm -f "${_DOTFILES_RUN_TMPDIR}"/pre_brew_* "${_DOTFILES_RUN_TMPDIR}"/post_brew_* "${_DOTFILES_RUN_TMPDIR}/result_brew"
      export MOCK_BREW_LIST_FORMULA="git" MOCK_BREW_LIST_CASK="docker"
      unset MOCK_BREW_LIST_FORMULA_EXIT MOCK_BREW_LIST_CASK_EXIT
      [[ ${_when} == before ]] && export "MOCK_BREW_LIST_${_list}_EXIT=1"
      _update_record_start "brew"
      unset MOCK_BREW_LIST_FORMULA_EXIT MOCK_BREW_LIST_CASK_EXIT
      [[ ${_when} == after ]] && export "MOCK_BREW_LIST_${_list}_EXIT=1"
      _update_record_end "brew" 0
      [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_brew")" = "${_unknown_result}" ] \
        || { echo "not unavailable: ${_list} ${_when}"; return 1; }
    done
  done
}

@test "softwareupdate: real -l output yields only the label, not its header or Title line" {
  MOCK_SOFTWAREUPDATE_LIST_OUTPUT="$(cat "${REPO_ROOT}/tests/fixtures/softwareupdate/list-restart-pending.txt")"
  export MOCK_SOFTWAREUPDATE_LIST_OUTPUT
  _update_record_start "softwareupdate"
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/pre_softwareupdate")" = "macOS 27.2-26B123" ]
  softwareupdate --install --all
  _update_record_end "softwareupdate" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_softwareupdate")" = "no changes; 1 still pending (macOS 27.2-26B123)" ]
}

# ── snapshot honesty: apt, snap, claude, npm (Backlog row 321) ───────────────

_unavailable='updated; change list unavailable (snapshot failed)'

@test "apt: a failed dpkg-query before-snapshot reads unavailable, not no changes" {
  export _REBOOT_REQUIRED_PATH="${BATS_TEST_TMPDIR}/no-reboot-required"
  unset MACOS; export LINUX=1 UBUNTU=1
  export MOCK_DPKG_OUTPUT="curl 7.88.1-1ubuntu3" MOCK_DPKG_QUERY_EXIT=1
  _update_record_start "apt"
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_apt" ]
  unset MOCK_DPKG_QUERY_EXIT
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "${_unavailable}" ]
}

@test "apt: a failed dpkg-query after-snapshot reads unavailable, not every package changed" {
  export _REBOOT_REQUIRED_PATH="${BATS_TEST_TMPDIR}/no-reboot-required"
  printf "curl 7.88.1-1ubuntu3\n" > "${_DOTFILES_RUN_TMPDIR}/pre_apt"
  export MOCK_DPKG_QUERY_EXIT=1
  _update_record_end "apt" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_apt")" = "${_unavailable}" ]
}

@test "snap: a failed snap list before-snapshot reads unavailable, not no changes" {
  unset MACOS; export LINUX=1 UBUNTU=1
  export MOCK_SNAP_LIST_OUTPUT=$'Name Version\nfirefox 124.0' MOCK_SNAP_EXIT=1
  _update_record_start "snap"
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_snap" ]
  unset MOCK_SNAP_EXIT
  _update_record_end "snap" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_snap")" = "${_unavailable}" ]
}

@test "snap: a failed snap list after-snapshot reads unavailable" {
  printf "firefox 124.0\n" > "${_DOTFILES_RUN_TMPDIR}/pre_snap"
  export MOCK_SNAP_EXIT=1
  _update_record_end "snap" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_snap")" = "${_unavailable}" ]
}

@test "claude: a failed plugins list before-snapshot reads unavailable, not no changes" {
  export MOCK_CLAUDE_PLUGINS_LIST_OUTPUT="    Version: 5.0.7" MOCK_CLAUDE_FAIL_ARGS="plugins list"
  _update_record_start "claude"
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_claude" ]
  unset MOCK_CLAUDE_FAIL_ARGS
  _update_record_end "claude" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" = "${_unavailable}" ]
}

@test "claude: a failed plugins list after-snapshot reads unavailable" {
  printf "Version: 5.0.7\n" > "${_DOTFILES_RUN_TMPDIR}/pre_claude"
  export MOCK_CLAUDE_FAIL_ARGS="plugins list"
  _update_record_end "claude" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" = "${_unavailable}" ]
}

@test "claude: no plugins installed is a real empty snapshot and reads no changes" {
  export MOCK_CLAUDE_PLUGINS_LIST_OUTPUT="No plugins installed"
  _update_record_start "claude"
  [ -f "${_DOTFILES_RUN_TMPDIR}/pre_claude" ]
  _update_record_end "claude" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_claude")" = "no changes" ]
}

@test "npm: a failed npm list reads unavailable, not no changes" {
  export MOCK_NPM_LIST_OUTPUT="── firecrawl-mcp@0.1.0" MOCK_NPM_EXIT=1
  _update_record_start "npm"
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_npm" ]
  unset MOCK_NPM_EXIT
  _update_record_end "npm" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_npm")" = "${_unavailable}" ]
}

@test "npm: a listing printed with a non-zero exit (peer-dependency warnings) is kept" {
  export MOCK_NPM_LIST_OUTPUT=$'/usr/local/lib\n├── firecrawl-mcp@0.1.0' MOCK_NPM_LIST_EXIT=1
  _update_record_start "npm"
  [ -s "${_DOTFILES_RUN_TMPDIR}/pre_npm" ]
  export MOCK_NPM_LIST_OUTPUT=$'/usr/local/lib\n├── firecrawl-mcp@0.2.0'
  _update_record_end "npm" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_npm")" = "1 package(s) (firecrawl-mcp@0.2.0)" ]
}

@test "npm: a listing with no package line reads unavailable" {
  export MOCK_NPM_LIST_OUTPUT="/usr/local/lib"
  _update_record_start "npm"
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_npm" ]
  _update_record_end "npm" 0
  [ "$(cat "${_DOTFILES_RUN_TMPDIR}/result_npm")" = "${_unavailable}" ]
}

@test "mas: _update_record_start takes no snapshot (the mas row reads err_mas)" {
  _update_record_start "mas"
  [ ! -e "${_DOTFILES_RUN_TMPDIR}/pre_mas" ]
  run ! command grep -q 'mas list' "${MOCK_CALLS_FILE}"
}

# --- cat-forks characterisation ------------------------------------------
# Pin today's behaviour on missing, empty and trailing-newline state files so
# the $(cat ...) -> $(<...) rewrite is provably behaviour-preserving.

# Stub dir whose python3 always fails, forcing the run_id uuid fallback.
_mk_failing_python3_stub() {
  mkdir -p "${BATS_TEST_TMPDIR}/py3stub"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${BATS_TEST_TMPDIR}/py3stub/python3"
  chmod +x "${BATS_TEST_TMPDIR}/py3stub/python3"
}

@test "cat-forks characterisation: _update_status_is_fail with no status file returns 1 and is silent" {
  run --separate-stderr _update_status_is_fail brew
  [ "$status" -eq 1 ]
  [ -z "$stderr" ]
}

@test "cat-forks characterisation: _update_status_is_fail reads FAIL through trailing newlines" {
  printf 'FAIL\n\n' > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  run _update_status_is_fail brew
  [ "$status" -eq 0 ]
}

@test "cat-forks characterisation: _ledger_write_run_entry falls back to unknown and a recent duration" {
  unset LEDGER_BIN
  export HOME="${BATS_TEST_TMPDIR}"
  unset MACOS
  export LINUX=1 UBUNTU=1
  printf '2026-08-12T00:00:00Z\n' > "${_DOTFILES_RUN_TMPDIR}/started_at"
  _seed_machine_id
  _mk_failing_python3_stub

  local _cap="${BATS_TEST_TMPDIR}/captured_cf3.json"
  local _ledger_dir
  _ledger_dir="$(_mk_ledger_capture "${_cap}")"

  PATH="${_ledger_dir}:${BATS_TEST_TMPDIR}/py3stub:${PATH}" run --separate-stderr _ledger_write_run_entry update 0
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  grep -q '"run_id": "unknown"' "${_cap}"
  grep -q '"git_sha": "unknown"' "${_cap}"
  local _dur
  _dur="$(sed -n 's/.*"duration_seconds": \([0-9-]*\).*/\1/p' "${_cap}")"
  [ -n "${_dur}" ]
  [ "${_dur}" -ge $(( $(date +%s) - 60 )) ]
}

@test "cat-forks characterisation: _ledger_write_run_entry keeps empty run_id and git_sha as empty" {
  unset LEDGER_BIN
  export HOME="${BATS_TEST_TMPDIR}"
  unset MACOS
  export LINUX=1 UBUNTU=1
  printf '2026-08-12T00:00:00Z\n' > "${_DOTFILES_RUN_TMPDIR}/started_at"
  : > "${_DOTFILES_RUN_TMPDIR}/start_epoch"
  : > "${_DOTFILES_RUN_TMPDIR}/run_id"
  : > "${_DOTFILES_RUN_TMPDIR}/git_sha"
  _seed_machine_id
  _mk_failing_python3_stub

  local _cap="${BATS_TEST_TMPDIR}/captured_cf4.json"
  local _ledger_dir
  _ledger_dir="$(_mk_ledger_capture "${_cap}")"

  PATH="${_ledger_dir}:${BATS_TEST_TMPDIR}/py3stub:${PATH}" run --separate-stderr _ledger_write_run_entry update 0
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  grep -q '"run_id": ""' "${_cap}"
  grep -q '"git_sha": ""' "${_cap}"
}

@test "cat-forks characterisation: _update_summary renders an OK row with no result file, silently" {
  printf 'OK\n' > "${_DOTFILES_RUN_TMPDIR}/status_brew"
  run --separate-stderr _update_summary
  [[ "$output" =~ \[OK\][[:space:]]+brew([[:space:]]|$) ]]
  [ -z "$stderr" ]
}

# ── _update_npm_list uses the resolved npm ────────────────────────────────────

@test "_update_npm_list lists through the resolved npm, not a PATH npm" {
  local _fx="${BATS_TEST_TMPDIR}/fxnpm" _other="${BATS_TEST_TMPDIR}/pathnpm"
  mkdir -p "${_fx}" "${_other}"
  printf '#!/bin/sh\nprintf "/prefix\\n+-- resolved-pkg@1.0.0\\n"\n' > "${_fx}/npm"
  printf '#!/bin/sh\nprintf "/prefix\\n+-- path-pkg@9.9.9\\n"\n' > "${_other}/npm"
  chmod +x "${_fx}/npm" "${_other}/npm"
  export _NPM_BIN="${_fx}/npm"
  PATH="${_other}:${PATH}" run _update_npm_list
  [ "$status" -eq 0 ]
  [[ "$output" == *"resolved-pkg@1.0.0"* ]]
  [[ "$output" != *"path-pkg"* ]]
}

@test "_update_npm_list returns 1 when no npm resolves, even with an npm on PATH" {
  local _other="${BATS_TEST_TMPDIR}/pathnpm"
  mkdir -p "${_other}"
  printf '#!/bin/sh\nprintf "+-- path-pkg@9.9.9\\n"\n' > "${_other}/npm"
  chmod +x "${_other}/npm"
  unset _NPM_BIN
  export _NPM_FALLBACK_PATHS="${BATS_TEST_TMPDIR}/no-npm"
  PATH="${_other}:${PATH}" run _update_npm_list
  [ "$status" -eq 1 ]
  [[ "$output" != *"path-pkg"* ]]
}
