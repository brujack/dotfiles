#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# lib/claude_live.sh: claude_live_pids reads a fixture proc root through
# _PROC_ROOT; no test reads the real /proc.

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  export _PROC_ROOT="${BATS_TEST_TMPDIR}/proc"
  mkdir -p "${_PROC_ROOT}"
  ABS="${BATS_TEST_TMPDIR}/home/git-repos/personal/dotfiles"
  # shellcheck source=lib/claude_live.sh
  source "${REPO_ROOT}/lib/claude_live.sh"
}

# add_proc <pid> <cwd> <cgroup-line|-> <argv...>: build a fixture process.
add_proc() {
  local _pid="$1" _cwd="$2" _cg="$3" _arg
  shift 3
  mkdir -p "${_PROC_ROOT}/${_pid}"
  : > "${_PROC_ROOT}/${_pid}/cmdline"
  for _arg in "$@"; do
    printf '%s\0' "${_arg}" >> "${_PROC_ROOT}/${_pid}/cmdline"
  done
  ln -s "${_cwd}" "${_PROC_ROOT}/${_pid}/cwd"
  if [[ "${_cg}" != "-" ]]; then
    printf '%s\n' "${_cg}" > "${_PROC_ROOT}/${_pid}/cgroup"
  fi
}

@test "live by --name" {
  add_proc 100 /elsewhere "0::/user.slice/a.scope" claude --name dotfiles
  run claude_live_pids dotfiles "${ABS}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "$(printf '100\t/user.slice/a.scope')" ]
}

@test "live by cwd equal" {
  add_proc 101 "${ABS}" "0::/s/b" claude
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '101\t/s/b')" ]
}

@test "live by cwd below" {
  add_proc 102 "${ABS}/sub" "0::/s/c" claude
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '102\t/s/c')" ]
}

@test "sibling worktree cwd is not live" {
  add_proc 103 "${ABS}-wt-x" "0::/s/d" claude
  run claude_live_pids dotfiles "${ABS}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "argv0 node with --name is not live" {
  add_proc 104 /elsewhere "0::/s/e" node --name dotfiles
  run claude_live_pids dotfiles "${ABS}"
  [ -z "${output}" ]
}

@test "absolute path argv0 claude is live" {
  add_proc 105 /elsewhere "0::/s/f" /usr/local/bin/claude --name dotfiles
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '105\t/s/f')" ]
}

@test "--name as last argv element is not live" {
  add_proc 106 /elsewhere "0::/s/g" claude --name
  run claude_live_pids dotfiles "${ABS}"
  [ -z "${output}" ]
}

@test "--name=value form is not live" {
  add_proc 107 /elsewhere "0::/s/h" claude --name=dotfiles
  run claude_live_pids dotfiles "${ABS}"
  [ -z "${output}" ]
}

@test "two live pids print two lines" {
  add_proc 108 "${ABS}" "0::/s/i" claude
  add_proc 109 /elsewhere "0::/s/j" claude --name dotfiles
  run claude_live_pids dotfiles "${ABS}"
  [ "${#lines[@]}" -eq 2 ]
  [[ "${output}" == *"$(printf '108\t/s/i')"* ]]
  [[ "${output}" == *"$(printf '109\t/s/j')"* ]]
}

@test "unreadable cgroup prints a dash" {
  add_proc 110 "${ABS}" - claude
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '110\t-')" ]
}

@test "non-numeric proc entries are ignored" {
  add_proc self "${ABS}" "0::/s/k" claude
  run claude_live_pids dotfiles "${ABS}"
  [ -z "${output}" ]
}

@test "--name value must equal the name exactly" {
  add_proc 120 /elsewhere "0::/s/l" claude --name dotfiles-wt-x
  run claude_live_pids dotfiles "${ABS}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "--name must precede the value: name before flag is not live" {
  add_proc 121 /elsewhere "0::/s/m" claude dotfiles --name other
  run claude_live_pids dotfiles "${ABS}"
  [ -z "${output}" ]
}

@test "a glob in the queried name does not match another name" {
  add_proc 122 /elsewhere "0::/s/n" claude --name dotfiles
  run claude_live_pids 'dot*' "${ABS}"
  [ -z "${output}" ]
}

@test "glob characters in abs_dir match literally" {
  local _odd="${BATS_TEST_TMPDIR}/r[x]/dotfiles"
  add_proc 123 "${BATS_TEST_TMPDIR}/rx/dotfiles/sub" "0::/s/o" claude
  run claude_live_pids dotfiles "${_odd}"
  [ -z "${output}" ]
  add_proc 124 "${_odd}/sub" "0::/s/p" claude
  run claude_live_pids dotfiles "${_odd}"
  [ "${output}" = "$(printf '124\t/s/p')" ]
}

@test "cgroup v1 lines before the 0:: line are skipped" {
  add_proc 125 "${ABS}" - claude
  printf '12:pids:/a\n1:name=systemd:/b\n0::/s/x\n' > "${_PROC_ROOT}/125/cgroup"
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '125\t/s/x')" ]
}

@test "cgroup path containing :: is kept whole" {
  add_proc 126 "${ABS}" "0::/s/a::b" claude
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '126\t/s/a::b')" ]
}

@test "cmdline without a trailing NUL is read" {
  mkdir -p "${_PROC_ROOT}/127"
  printf 'claude\0--name\0dotfiles' > "${_PROC_ROOT}/127/cmdline"
  ln -s /elsewhere "${_PROC_ROOT}/127/cwd"
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '127\t-')" ]
}

@test "trailing slash on abs_dir still matches" {
  add_proc 128 "${ABS}" "0::/s/q" claude
  add_proc 129 "${ABS}/sub" "0::/s/r" claude
  run claude_live_pids dotfiles "${ABS}/"
  [ "${#lines[@]}" -eq 2 ]
}

@test "cwd reported as deleted: abs_dir itself is not live, a subdir is" {
  add_proc 130 "${ABS} (deleted)" "0::/s/s" claude
  add_proc 131 "${ABS}/sub (deleted)" "0::/s/t" claude
  run claude_live_pids dotfiles "${ABS}"
  [ "${output}" = "$(printf '131\t/s/t')" ]
}

@test "pid with no cwd link and no --name is not live" {
  mkdir -p "${_PROC_ROOT}/132"
  printf 'claude\0' > "${_PROC_ROOT}/132/cmdline"
  run claude_live_pids dotfiles "${ABS}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "empty cmdline is not live" {
  mkdir -p "${_PROC_ROOT}/133"
  : > "${_PROC_ROOT}/133/cmdline"
  ln -s "${ABS}" "${_PROC_ROOT}/133/cwd"
  run claude_live_pids dotfiles "${ABS}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "unreadable cmdline is quiet and status 0" {
  add_proc 134 "${ABS}" "0::/s/u" claude
  chmod 000 "${_PROC_ROOT}/134/cmdline"
  run --separate-stderr claude_live_pids dotfiles "${ABS}"
  [ "${status}" -eq 0 ]
  [ -z "${stderr}" ]
  if [[ $(id -u) -eq 0 ]]; then
    # root reads it regardless, so the process is live
    [ "${output}" = "$(printf '134\t/s/u')" ]
  else
    [ -z "${output}" ]
  fi
}

@test "--name followed by another value, then the name, is not live" {
  add_proc 135 /elsewhere "0::/s/v" claude --name other dotfiles
  run claude_live_pids dotfiles "${ABS}"
  [ -z "${output}" ]
}

@test "empty abs_dir or name prints nothing" {
  add_proc 136 /x "0::/s/w" claude
  run claude_live_pids dotfiles ""
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
  add_proc 137 "${ABS}" "0::/s/y" claude --name ""
  run claude_live_pids "" "${ABS}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}
