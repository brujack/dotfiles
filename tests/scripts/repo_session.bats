#!/usr/bin/env bats
# bin/repo-session: per-repo tmux session launcher. tmux is a recording stub
# reached through _TMUX_BIN; no test touches a real tmux server.

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCRIPT="${REPO_ROOT}/bin/repo-session"

  export HOME="${BATS_TEST_TMPDIR}/home"
  PERSONAL="${HOME}/git-repos/personal"
  mkdir -p "${PERSONAL}/dotfiles/config" "${PERSONAL}/etch-cli" \
    "${PERSONAL}/terraform_ansible/ansible" "${HOME}/.local/bin"

  TMUX_LOG="${BATS_TEST_TMPDIR}/tmux.log"
  HAS_SESSION_RC_FILE="${BATS_TEST_TMPDIR}/has_session_rc"
  NEW_SESSION_FAIL_FILE="${BATS_TEST_TMPDIR}/new_session_fail"
  : > "${TMUX_LOG}"
  printf '1\n' > "${HAS_SESSION_RC_FILE}"
  : > "${NEW_SESSION_FAIL_FILE}"

  # Logs one line per call (args joined by single spaces). has-session exit comes
  # from a knob file; new-session fails when its -s name is listed in a knob file.
  cat > "${BATS_TEST_TMPDIR}/tmux-stub" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${TMUX_LOG}"
case "\$1" in
  has-session) exit "\$(cat "${HAS_SESSION_RC_FILE}")" ;;
  new-session)
    while [[ \$# -gt 0 ]]; do
      if [[ \$1 == -s ]]; then
        grep -qx -- "\$2" "${NEW_SESSION_FAIL_FILE}" && exit 1
      fi
      shift
    done
    exit 0 ;;
esac
exit 0
STUB
  chmod +x "${BATS_TEST_TMPDIR}/tmux-stub"
  export _TMUX_BIN="${BATS_TEST_TMPDIR}/tmux-stub"

  # No test reads the real /proc, flock or rex.
  export _PROC_ROOT="${BATS_TEST_TMPDIR}/proc"
  mkdir -p "${_PROC_ROOT}"
  FLOCK_LOG="${BATS_TEST_TMPDIR}/flock.log"
  : > "${FLOCK_LOG}"
  cat > "${BATS_TEST_TMPDIR}/flock-stub" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${FLOCK_LOG}"
exit "\${MOCK_FLOCK_EXIT:-0}"
STUB
  chmod +x "${BATS_TEST_TMPDIR}/flock-stub"
  export _FLOCK_BIN="${BATS_TEST_TMPDIR}/flock-stub"
  export _REPO_SESSION_LOCK="${BATS_TEST_TMPDIR}/repo-session.lock"
  export _REX_BIN="${REPO_ROOT}/tests/mocks/rex"
  export MOCK_REX_LOG="${BATS_TEST_TMPDIR}/rex.log"
  : > "${MOCK_REX_LOG}"

  export REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/repo-sessions.sh"
  export _REPO_SESSION_HOST="testhost"
  cat > "${REPO_SESSIONS_FILE}" <<'LIST'
declare -A REPO_SESSIONS=(
  [testhost]="dotfiles etch-cli terraform_ansible/ansible"
  [otherhost]="etch-cli"
)
LIST
}

# live_claude <name> <pid>: a fixture process `claude --name <name>` in _PROC_ROOT.
live_claude() {
  mkdir -p "${_PROC_ROOT}/$2"
  printf 'claude\0--name\0%s\0--remote-control\0' "$1" > "${_PROC_ROOT}/$2/cmdline"
  printf '0::/user.slice/rex-%s.scope\n' "$2" > "${_PROC_ROOT}/$2/cgroup"
}

tmux_calls() { wc -l < "${TMUX_LOG}" | tr -d ' '; }

@test "attach mode: new-session -A with name and path from dir" {
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- "^new-session -A -s dotfiles -c ${PERSONAL}/dotfiles " "${TMUX_LOG}"
  # Creation is detached under the lock (R2); only the attach call is without -d.
  ! tail -n 1 "${TMUX_LOG}" | grep -q -- ' -d '
}

@test "attach mode passes the claude pane command" {
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  grep -qF -- "zsh -ic 'claude --name \"\$(basename \"\$PWD\")\" --remote-control; exec zsh'" "${TMUX_LOG}"
}

@test "nested dir names the session after the last component" {
  run "${SCRIPT}" terraform_ansible/ansible < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- "^new-session -A -s ansible -c ${PERSONAL}/terraform_ansible/ansible " "${TMUX_LOG}"
}

@test "--detached creates with -d when has-session fails" {
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- '^has-session -t =dotfiles$' "${TMUX_LOG}"
  grep -q -- "^new-session -d -A -s dotfiles -c ${PERSONAL}/dotfiles " "${TMUX_LOG}"
}

@test "--detached does nothing when has-session succeeds" {
  printf '0\n' > "${HAS_SESSION_RC_FILE}"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  ! grep -q -- '^new-session' "${TMUX_LOG}"
}

@test "--detached propagates a new-session failure" {
  printf 'dotfiles\n' > "${NEW_SESSION_FAIL_FILE}"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 1 ]
}

@test "attach-mode new-session failure exits 1" {
  printf 'dotfiles\n' > "${NEW_SESSION_FAIL_FILE}"
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 1 ]
}

@test "--all walks the host list and exits 0 when all succeed" {
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- '^has-session -t =dotfiles$' "${TMUX_LOG}"
  grep -q -- '^new-session -d -A -s dotfiles ' "${TMUX_LOG}"
  grep -q -- ' -s etch-cli ' "${TMUX_LOG}"
  grep -q -- ' -s ansible ' "${TMUX_LOG}"
}

@test "--all continues past a failing dir and exits 1" {
  printf 'etch-cli\n' > "${NEW_SESSION_FAIL_FILE}"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 1 ]
  [[ "${output}" == *etch-cli* ]]
  grep -q -- ' -s dotfiles ' "${TMUX_LOG}"
  grep -q -- ' -s ansible ' "${TMUX_LOG}"
}

@test "--all counts a missing directory in the list as a failure and continues" {
  printf 'declare -A REPO_SESSIONS=( [testhost]="nosuchdir dotfiles" )\n' > "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 1 ]
  [[ "${output}" == *nosuchdir* ]]
  grep -q -- ' -s dotfiles ' "${TMUX_LOG}"
}

@test "--all without --detached exits 2 without calling tmux" {
  run "${SCRIPT}" --all < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "empty dir exits 2 without calling tmux" {
  run "${SCRIPT}" "" < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "no argument exits 2 without calling tmux" {
  run "${SCRIPT}" < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "absolute dir exits 2 naming the argument, without calling tmux" {
  run "${SCRIPT}" /etc < /dev/null
  [ "${status}" -eq 2 ]
  [[ "${output}" == */etc* ]]
  # /dotfiles also exists as ${PERSONAL}//dotfiles, so only the absolute-path rule
  # can reject it.
  [ -d "${PERSONAL}/dotfiles" ]
  run "${SCRIPT}" /dotfiles < /dev/null
  [ "${status}" -eq 2 ]
  [[ "${output}" == */dotfiles* ]]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "dir with .. component exits 2 without calling tmux" {
  run "${SCRIPT}" ../personal/dotfiles < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
  run "${SCRIPT}" .. < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
  run "${SCRIPT}" dotfiles/.. < /dev/null
  [ "${status}" -eq 2 ]
  run "${SCRIPT}" etch-cli/../dotfiles < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "missing dir exits 2 naming the argument, without calling tmux" {
  run "${SCRIPT}" nosuchdir < /dev/null
  [ "${status}" -eq 2 ]
  [[ "${output}" == *nosuchdir* ]]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "a regular file is not a directory: exits 2" {
  : > "${PERSONAL}/afile"
  run "${SCRIPT}" afile < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "trailing slash is stripped: dotfiles/ names session dotfiles" {
  run "${SCRIPT}" dotfiles/ < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- "^new-session -A -s dotfiles -c ${PERSONAL}/dotfiles " "${TMUX_LOG}"
}

@test "slash alone exits 2 without calling tmux" {
  run "${SCRIPT}" / < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "--all through a symlink in ~/.local/bin reads the fixed-path list" {
  unset REPO_SESSIONS_FILE
  cp "${BATS_TEST_TMPDIR}/repo-sessions.sh" "${PERSONAL}/dotfiles/config/repo-sessions.sh"
  ln -s "${SCRIPT}" "${HOME}/.local/bin/repo-session"
  run "${HOME}/.local/bin/repo-session" --detached --all < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- ' -s dotfiles ' "${TMUX_LOG}"
  grep -q -- ' -s ansible ' "${TMUX_LOG}"
}

@test "missing list exits 3 naming the path" {
  export REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/absent.sh"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 3 ]
  [[ "${output}" == *"${REPO_SESSIONS_FILE}"* ]]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "unreadable list exits 3" {
  [[ "$(id -u)" -ne 0 ]] || skip "root reads any file"
  chmod 000 "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 3 ]
  [[ "${output}" == *"${REPO_SESSIONS_FILE}"* ]]
}

@test "a readable list that fails to source exits 3 without calling tmux" {
  printf 'declare -A REPO_SESSIONS=( [%s]="dotfiles" )\nfalse\n' "${_REPO_SESSION_HOST}" > "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 3 ]
  [[ "${output}" == *"${REPO_SESSIONS_FILE}"* ]]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "host absent from a readable list exits 0 with a message" {
  export _REPO_SESSION_HOST="unlisted"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"repo-session: no sessions listed for unlisted"* ]]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "tracked list maps claude and workstation per R10" {
  run bash -c 'source "$1"; printf "%s|%s" "${REPO_SESSIONS[claude]}" "${REPO_SESSIONS[workstation]}"' _ "${REPO_ROOT}/config/repo-sessions.sh"
  [ "${status}" -eq 0 ]
  [ "${output}" = "etch-cli etch-config dotfiles ai-config ai-devops math math-proofs|terraform_ansible/ansible" ]
}

@test "dot components and dotted or colon names exit 2 without calling tmux" {
  mkdir -p "${PERSONAL}/my.repo" "${PERSONAL}/a:b" "${PERSONAL}/terraform_ansible/ansible"
  local arg
  for arg in . ./ dotfiles/. ./dotfiles terraform_ansible/./ansible my.repo a:b; do
    run "${SCRIPT}" "${arg}" < /dev/null
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"${arg}"* ]]
  done
  [ "$(tmux_calls)" -eq 0 ]
}

@test "two positional arguments exit 2 without calling tmux" {
  run "${SCRIPT}" dotfiles etch-cli < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "--detached --all with a dir exits 2 without calling tmux" {
  run "${SCRIPT}" --detached --all dotfiles < /dev/null
  [ "${status}" -eq 2 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "unknown backend exits 5 with the spec message, single dir" {
  printf 'declare -A REPO_SESSION_BACKEND=( [testhost]=zellij )\n' >> "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 5 ]
  [ "${output}" = "repo-session: unknown backend 'zellij' for testhost" ]
  [ "$(tmux_calls)" -eq 0 ]
  [ ! -s "${FLOCK_LOG}" ]
}

@test "unknown backend exits 5 before any repo runs, --all" {
  printf 'declare -A REPO_SESSION_BACKEND=( [testhost]=zellij )\n' >> "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 5 ]
  [ "${output}" = "repo-session: unknown backend 'zellij' for testhost" ]
  [ "$(tmux_calls)" -eq 0 ]
  [ ! -s "${FLOCK_LOG}" ]
}

@test "host with no backend entry uses tmux" {
  printf 'declare -A REPO_SESSION_BACKEND=( [otherhost]=rex )\n' >> "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- '^new-session -d -A -s dotfiles ' "${TMUX_LOG}"
}

@test "a rex host never falls through to tmux" {
  printf 'declare -A REPO_SESSION_BACKEND=( [testhost]=rex )\n' >> "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 1 ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "tracked list ships tmux for claude and workstation per R1" {
  run bash -c 'source "$1"; printf "%s|%s" "${REPO_SESSION_BACKEND[claude]}" "${REPO_SESSION_BACKEND[workstation]}"' _ "${REPO_ROOT}/config/repo-sessions.sh"
  [ "${status}" -eq 0 ]
  [ "${output}" = "tmux|tmux" ]
}

@test "--detached creates nothing for a live repo and succeeds" {
  live_claude dotfiles 4242
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  ! grep -q -- '^new-session' "${TMUX_LOG}"
}

@test "--detached --all skips live repos and creates the rest" {
  live_claude etch-cli 4242
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- ' -s dotfiles ' "${TMUX_LOG}"
  grep -q -- ' -s ansible ' "${TMUX_LOG}"
  ! grep -q -- ' -s etch-cli ' "${TMUX_LOG}"
}

@test "interactive with a live repo and no tmux session exits 8 naming pid and cgroup" {
  live_claude dotfiles 4242
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 8 ]
  [ "${output}" = "repo-session: dotfiles already has a running Claude (pid 4242, cgroup /user.slice/rex-4242.scope); not starting a second one" ]
  ! grep -q -- '^new-session' "${TMUX_LOG}"
}

@test "interactive attaches to an existing tmux session even when live" {
  live_claude dotfiles 4242
  printf '0\n' > "${HAS_SESSION_RC_FILE}"
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  grep -q -- "^new-session -A -s dotfiles -c ${PERSONAL}/dotfiles " "${TMUX_LOG}"
}

@test "interactive create is detached under the lock, then attaches" {
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  # has-session, has-session again under the lock, create, attach.
  [ "$(sed -n 2p "${TMUX_LOG}" | cut -d' ' -f1)" = "has-session" ]
  [ "$(sed -n 3p "${TMUX_LOG}" | cut -d' ' -f1-3)" = "new-session -d -A" ]
  [ "$(sed -n 4p "${TMUX_LOG}" | cut -d' ' -f1-2)" = "new-session -A" ]
  [ "$(wc -l < "${FLOCK_LOG}" | tr -d ' ')" -eq 1 ]
}

@test "lock is taken with the spec flock arguments" {
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  [ "$(cat "${FLOCK_LOG}")" = "-w 120 -E 7 9" ]
  REPO_SESSION_LOCK_WAIT=5 run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "$(tail -n 1 "${FLOCK_LOG}")" = "-w 5 -E 7 9" ]
}

@test "--all takes the lock once around the whole loop" {
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 0 ]
  [ "$(wc -l < "${FLOCK_LOG}" | tr -d ' ')" -eq 1 ]
}

@test "lock contention exits 7 with the spec message and creates nothing" {
  MOCK_FLOCK_EXIT=7 run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 7 ]
  [ "${output}" = "repo-session: another repo-session run holds the lock on testhost; rerun shortly" ]
  [ "$(tmux_calls)" -eq 0 ]
  MOCK_FLOCK_EXIT=7 run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 7 ]
  [ "$(tmux_calls)" -eq 0 ]
  MOCK_FLOCK_EXIT=7 run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 7 ]
  ! grep -q -- '^new-session' "${TMUX_LOG}"
}

@test "an unopenable lock path exits 7 naming the file" {
  export _REPO_SESSION_LOCK="${BATS_TEST_TMPDIR}/no/such/dir/repo-session.lock"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 7 ]
  [ "${output}" = "repo-session: cannot open the lock file ${_REPO_SESSION_LOCK}" ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "no lock seam and no XDG_RUNTIME_DIR exits 7" {
  unset _REPO_SESSION_LOCK XDG_RUNTIME_DIR
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 7 ]
  [[ "${output}" == "repo-session: cannot open the lock file "* ]]
  [ "$(tmux_calls)" -eq 0 ]
}

# A tmux stub that records, per call, whether the child inherited fd 9 and, on the
# attach call (new-session without -d), whether the PARENT shell still holds fd 9.
make_fd_stub() {
  cat > "${BATS_TEST_TMPDIR}/tmux-fd-stub" <<STUB
#!/usr/bin/env bash
if [[ -e /dev/fd/9 ]]; then printf 'child-fd9 %s\n' "\$1" >> "${BATS_TEST_TMPDIR}/fd9.log"; fi
if [[ "\$1" == new-session && " \$* " != *" -d "* ]]; then
  if [[ -d /proc/\$PPID/fd ]]; then
    [[ -e /proc/\$PPID/fd/9 ]] && printf 'parent-fd9 attach\n' >> "${BATS_TEST_TMPDIR}/fd9.log"
  elif command -v lsof > /dev/null 2>&1; then
    # macOS lsof exits 0 with no output for a closed fd, so probe by output.
    [[ -n "\$(lsof -a -p "\$PPID" -d 9 2> /dev/null)" ]] && printf 'parent-fd9 attach\n' >> "${BATS_TEST_TMPDIR}/fd9.log"
  else
    printf 'parent-fd9 no-probe\n' >> "${BATS_TEST_TMPDIR}/fd9.log"
  fi
fi
printf '%s\n' "\$*" >> "${TMUX_LOG}"
case "\$1" in has-session) exit 1 ;; esac
exit 0
STUB
  chmod +x "${BATS_TEST_TMPDIR}/tmux-fd-stub"
  : > "${BATS_TEST_TMPDIR}/fd9.log"
  export _TMUX_BIN="${BATS_TEST_TMPDIR}/tmux-fd-stub"
}

@test "interactive: tmux children do not inherit fd 9 and the parent closes it before attach" {
  make_fd_stub
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  [ "$(tmux_calls)" -eq 4 ]
  [ ! -s "${BATS_TEST_TMPDIR}/fd9.log" ]
}

@test "--detached: tmux children do not inherit fd 9" {
  make_fd_stub
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  [ "$(tmux_calls)" -eq 2 ]
  [ ! -s "${BATS_TEST_TMPDIR}/fd9.log" ]
}

@test "--detached --all: tmux children do not inherit fd 9" {
  make_fd_stub
  run "${SCRIPT}" --detached --all < /dev/null
  [ "${status}" -eq 0 ]
  [ "$(tmux_calls)" -eq 6 ]
  [ ! -s "${BATS_TEST_TMPDIR}/fd9.log" ]
}

@test "single dir with an absent list exits 3 before the lock and tmux" {
  export REPO_SESSIONS_FILE="${BATS_TEST_TMPDIR}/absent.sh"
  run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 3 ]
  [ "${output}" = "repo-session: cannot read session list: ${REPO_SESSIONS_FILE}" ]
  [ "$(tmux_calls)" -eq 0 ]
  [ ! -s "${FLOCK_LOG}" ]
}

@test "single dir with a list that fails to source exits 3 before the lock and tmux" {
  printf 'declare -A REPO_SESSIONS=( [testhost]="dotfiles" )\nfalse\n' > "${REPO_SESSIONS_FILE}"
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 3 ]
  [[ "${output}" == *"${REPO_SESSIONS_FILE}"* ]]
  [ "$(tmux_calls)" -eq 0 ]
  [ ! -s "${FLOCK_LOG}" ]
}

@test "interactive: a session that appears while waiting for the lock is attached, not refused" {
  live_claude dotfiles 4242
  local count="${BATS_TEST_TMPDIR}/hs_count"
  : > "${count}"
  cat > "${BATS_TEST_TMPDIR}/tmux-race-stub" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${TMUX_LOG}"
if [[ "\$1" == has-session ]]; then
  printf x >> "${count}"
  [[ "\$(wc -c < "${count}" | tr -d ' ')" -ge 2 ]] && exit 0
  exit 1
fi
exit 0
STUB
  chmod +x "${BATS_TEST_TMPDIR}/tmux-race-stub"
  _TMUX_BIN="${BATS_TEST_TMPDIR}/tmux-race-stub" run "${SCRIPT}" dotfiles < /dev/null
  [ "${status}" -eq 0 ]
  [ "$(grep -c -- '^new-session -d' "${TMUX_LOG}" || true)" -eq 0 ]
  grep -q -- '^new-session -A -s dotfiles ' "${TMUX_LOG}"
}

@test "an empty host name exits 3 before anything else" {
  export _REPO_SESSION_HOST=""
  run "${SCRIPT}" --detached dotfiles < /dev/null
  [ "${status}" -eq 3 ]
  [ "${output}" = "repo-session: cannot determine host name" ]
  [ "$(tmux_calls)" -eq 0 ]
}

@test "tests/mocks/rex is inert for an unknown subcommand" {
  run "${REPO_ROOT}/tests/mocks/rex" whatever --autostart=false
  [ "${status}" -eq 0 ]
  [ "$(cat "${MOCK_REX_LOG}")" = "whatever --autostart=false" ]
}

@test "a missing lib/claude_live.sh exits 1 naming the resolved path" {
  mkdir -p "${BATS_TEST_TMPDIR}/iso/bin"
  cp "${SCRIPT}" "${BATS_TEST_TMPDIR}/iso/bin/repo-session"
  run "${BATS_TEST_TMPDIR}/iso/bin/repo-session" --detached dotfiles < /dev/null
  [ "${status}" -eq 1 ]
  # The script reports the symlink-resolved path (macOS temp dirs sit under /private).
  local resolved
  resolved="$(cd "${BATS_TEST_TMPDIR}/iso/bin" && pwd -P)"
  [[ "${output}" == *"repo-session: cannot load lib/claude_live.sh (${resolved}/../lib/claude_live.sh)"* ]]
  [ "$(tmux_calls)" -eq 0 ]
}
