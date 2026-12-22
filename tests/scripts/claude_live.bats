#!/usr/bin/env bats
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
