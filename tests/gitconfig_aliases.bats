#!/usr/bin/env bats
#
# The `com` alias hard-coded `git pull origin main`, which is wrong in every
# repo whose default branch is master. These tests pin its absence from each
# tracked gitconfig and that each file still parses afterwards.

bats_require_minimum_version 1.5.0

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="${BATS_TEST_DIRNAME}/.."
}

assert_no_com_alias() {
  local f="$1"
  run git config --file "${REPO_ROOT}/${f}" --get alias.com
  if [ "${status}" -ne 1 ]; then
    printf '%s still defines alias.com (status %s): %s\n' "${f}" "${status}" "${output}" >&2
    return 1
  fi
  git config --file "${REPO_ROOT}/${f}" --list > /dev/null || {
    printf '%s no longer parses\n' "${f}" >&2
    return 1
  }
}

@test ".gitconfig_linux has no alias.com and parses" {
  assert_no_com_alias .gitconfig_linux
}

@test ".gitconfig_linux_gitlab has no alias.com and parses" {
  assert_no_com_alias .gitconfig_linux_gitlab
}

@test ".gitconfig_mac has no alias.com and parses" {
  assert_no_com_alias .gitconfig_mac
}

@test ".gitconfig_mac_gitlab has no alias.com and parses" {
  assert_no_com_alias .gitconfig_mac_gitlab
}

@test ".gitconfig_windows has no alias.com and parses" {
  assert_no_com_alias .gitconfig_windows
}
