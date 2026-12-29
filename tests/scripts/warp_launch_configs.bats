#!/usr/bin/env bats

# Warp launch configs for repo sessions (spec R14, N2). The session tabs must
# route each repo directory to the host that actually runs its tmux session.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/tests/helpers/common.bash"
  _SYS_PATH="$(refusing_sudo_path /usr/bin:/bin)" || return 1
  WARP_DIR="${REPO_ROOT}/.warp/launch_configurations"
  CONFIGS=(studio laptop reception)
}

# Print "<host> <dir>" for every session tab exec line in a config.
tab_pairs() {
  awk '
    /exec: ssh -t [^ ]+ \.local\/bin\/repo-session / {
      for (i = 1; i <= NF; i++) if ($i == "-t") { host = $(i + 1) }
      print host, $NF
    }' "$1"
}

# Print every host whose REPO_SESSION_BACKEND is rex in map file $1 (read in a subshell).
rex_hosts() {
  (
    # shellcheck source=/dev/null # map path is a caller argument (fixture or shipped map)
    source "$1" || exit 1
    local host
    for host in "${!REPO_SESSION_BACKEND[@]}"; do
      [[ "${REPO_SESSION_BACKEND[${host}]}" == rex ]] && printf '%s\n' "${host}"
    done
    exit 0
  )
}

# Print the host of every "ssh -t <host> .local/bin/repo-session" exec line in yaml $1.
attaching_hosts() {
  awk '
    /exec: ssh -t [^ ]+ \.local\/bin\/repo-session / {
      for (i = 1; i <= NF; i++) if ($i == "-t") { print $(i + 1) }
    }' "$1"
}

# Fail, naming the host, when any yaml in dir $2 attaches to a rex host of map $1.
check_no_rex_attach() {
  local map="$1" dir="$2" rex host y bad=0
  rex="$(rex_hosts "${map}")" || return 1
  for y in "${dir}"/*.yaml; do
    for host in $(attaching_hosts "${y}"); do
      if printf '%s\n' "${rex}" | grep -qx -- "${host}"; then
        printf 'FAIL: %s attaches to rex host %s\n' "${y}" "${host}"
        bad=1
      fi
    done
  done
  return "${bad}"
}

# Print "<host> <dir>" for every non-rex entry in config/repo-sessions.sh (a rex host has
# no tmux session for a Warp tab to attach to).
expected_pairs() {
  (
    source "${REPO_ROOT}/config/repo-sessions.sh" || exit 1
    local host dir
    for host in "${!REPO_SESSIONS[@]}"; do
      [[ "${REPO_SESSION_BACKEND[${host}]:-tmux}" == rex ]] && continue
      for dir in ${REPO_SESSIONS[${host}]}; do
        printf '%s %s\n' "${host}" "${dir}"
      done
    done
  )
}

@test "three configs exist and the old launch_config.yaml is gone" {
  local c
  for c in "${CONFIGS[@]}"; do
    [ -f "${WARP_DIR}/${c}.yaml" ]
  done
  [ ! -e "${WARP_DIR}/launch_config.yaml" ]
}

@test "every config parses as YAML" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not importable"
  local c
  for c in "${CONFIGS[@]}"; do
    run python3 -c 'import yaml,sys; yaml.safe_load(open(sys.argv[1]))' "${WARP_DIR}/${c}.yaml"
    [ "${status}" -eq 0 ]
  done
}

@test "each config's session tabs equal the (host, dir) pairs of repo-sessions.sh" {
  local c expected actual
  expected="$(expected_pairs | LC_ALL=C sort)"
  [ "$(printf '%s\n' "${expected}" | wc -l)" -eq 7 ]
  for c in "${CONFIGS[@]}"; do
    actual="$(tab_pairs "${WARP_DIR}/${c}.yaml" | LC_ALL=C sort)"
    [ "$(printf '%s\n' "${actual}" | wc -l)" -eq 7 ]
    [ "${actual}" = "${expected}" ]
  done
}

@test "no exec line names repo-session without the .local/bin/ prefix" {
  local c
  for c in "${CONFIGS[@]}"; do
    run awk '/exec:/ && /repo-session/ && !/\.local\/bin\/repo-session/ { print; bad = 1 } END { exit bad }' "${WARP_DIR}/${c}.yaml"
    [ "${status}" -eq 0 ]
  done
}

@test "N2: no exec line runs an update" {
  local c
  for c in "${CONFIGS[@]}"; do
    run awk '/exec:/ && (/-t update/ || /setup_env\.sh/) { print; bad = 1 } END { exit bad }' "${WARP_DIR}/${c}.yaml"
    [ "${status}" -eq 0 ]
  done
}

@test "update tabs: studio has four, laptop has update-laptop, reception has three" {
  local t
  for t in update-studio update-laptop update-workstation update-claude; do
    grep -qx "      - title: ${t}" "${WARP_DIR}/studio.yaml"
  done
  grep -qx "      - title: update-laptop" "${WARP_DIR}/laptop.yaml"
  [ "$(command grep -c 'title: update-' "${WARP_DIR}/reception.yaml")" -eq 3 ]
}

@test "remote PATH: repo-session resolves from a bare HOME via .local/bin" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  local fixture="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${fixture}/.local/bin"
  printf '#!/bin/sh\nprintf "stub-marker\\n"\n' > "${fixture}/.local/bin/repo-session"
  chmod +x "${fixture}/.local/bin/repo-session"
  run env -i HOME="${fixture}" PATH="${_SYS_PATH}" zsh -c 'cd && .local/bin/repo-session dotfiles'
  [ "${status}" -eq 0 ]
  [ "${output}" = "stub-marker" ]
}

# Print the exec line of the update-laptop tab in studio.yaml.
update_laptop_exec() {
  awk '/title: update-laptop/ { t = 1 } t && /exec:/ { sub(/^[^:]*exec: /, ""); print; exit }' \
    "${WARP_DIR}/studio.yaml"
}

# Run the update-laptop exec line under zsh with stub ssh and nc on PATH. ssh logs
# "ssh <host>" and exits STUB_SSH_RC (default 0); nc logs "nc" and exits STUB_NC_RC
# (default 0, port open).
run_update_laptop() {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  local bin="${BATS_TEST_TMPDIR}/bin"
  mkdir -p "${bin}"
  cat > "${bin}/ssh" <<'STUB'
#!/bin/sh
for a; do host="$a"; done
printf 'ssh %s\n' "${host}" >> "${SSH_LOG}"
exit "${STUB_SSH_RC:-0}"
STUB
  cat > "${bin}/nc" <<'STUB'
#!/bin/sh
printf 'nc %s\n' "$*" >> "${SSH_LOG}"
exit "${STUB_NC_RC:-0}"
STUB
  chmod +x "${bin}/ssh" "${bin}/nc"
  export SSH_LOG="${BATS_TEST_TMPDIR}/ssh.log"
  : > "${SSH_LOG}"
  local cmd
  cmd="$(update_laptop_exec)"
  [ -n "${cmd}" ]
  PATH="${bin}:${PATH}" run zsh -fc "${cmd}"
}

@test "update-laptop uses laptop-1 when the wired name's port 22 does not answer" {
  export STUB_NC_RC=1
  run_update_laptop
  [ "$(grep '^ssh ' "${SSH_LOG}" | paste -sd' ' -)" = "ssh laptop-1" ]
}

@test "update-laptop probes laptop:22 with a bounded timeout" {
  run_update_laptop
  grep -qx 'nc -z -G 3 laptop 22' "${SSH_LOG}"
}

@test "update-laptop never falls back after the wired name answered, whatever ssh returns" {
  # 255 also means a failed host-key check; that must not send the session elsewhere.
  export STUB_SSH_RC=255
  run_update_laptop
  [ "$(grep '^ssh ' "${SSH_LOG}" | paste -sd' ' -)" = "ssh laptop" ]
}

@test "update-laptop makes one connection to the wired name when it answers" {
  run_update_laptop
  [ "${status}" -eq 0 ]
  [ "$(grep '^ssh ' "${SSH_LOG}" | paste -sd' ' -)" = "ssh laptop" ]
}

# Print "<title>|<cwd>|<execs>" for every tab in a config; execs are joined with ";"
# and empty when the tab runs none.
tab_rows() {
  python3 - "$1" <<'PY'
import sys, yaml
for tab in yaml.safe_load(open(sys.argv[1]))["windows"][0]["tabs"]:
    lay = tab.get("layout", {})
    cmds = lay.get("commands") or []
    print("|".join([tab["title"], lay.get("cwd", ""), ";".join(c["exec"] for c in cmds)]))
PY
}

@test "studio keeps its local working tabs: ansible-local, ratna, codex-ai-config, two scratch" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  local rows
  rows="$(tab_rows "${WARP_DIR}/studio.yaml")"
  grep -qx 'ansible-local|/Users/bruce/git-repos/personal/terraform_ansible/ansible|export ENV=home;git status' <<< "${rows}"
  grep -qx 'ratna|/Users/bruce|ssh -t ratna' <<< "${rows}"
  grep -qx 'codex-ai-config|/Users/bruce/git-repos/personal/ai-config|tmux new-session -A -s codex-ai-config' <<< "${rows}"
  [ "$(grep -cx 'scratch|/Users/bruce|' <<< "${rows}")" -eq 2 ]
}

@test "reception opens with its six local tabs, in order, before the session tabs" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  local expected
  expected="update-reception|/Users/bruce/git-repos/personal/dotfiles|git status
ansible-local|/Users/bruce/git-repos/personal/terraform_ansible/ansible|export ENV=genexxe_centrepointe;git status
update-home|/Users/bruce|ssh -t home
update-office|/Users/bruce|ssh -t office
scratch|/Users/bruce|
reception|/Users/bruce/git-repos/personal/dotfiles|claude --name reception --remote-control"
  [ "$(tab_rows "${WARP_DIR}/reception.yaml" | head -6)" = "${expected}" ]
}

@test "laptop opens with update-laptop then scratch, before the session tabs" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  [ "$(tab_rows "${WARP_DIR}/laptop.yaml" | head -2 | cut -d'|' -f1,3 | paste -sd' ' -)" = "update-laptop|git status scratch|" ]
  tab_rows "${WARP_DIR}/laptop.yaml" | grep -qx 'scratch|/Users/bruce|'
}

@test "local update tabs run git status in the dotfiles checkout, not in HOME" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  local c row n=0
  for c in "${CONFIGS[@]}"; do
    while IFS= read -r row; do
      [ "${row}" = "${row%%|*}|/Users/bruce/git-repos/personal/dotfiles|git status" ]
      n=$((n + 1))
    done < <(tab_rows "${WARP_DIR}/${c}.yaml" | grep '^update-[^|]*|[^|]*|git status$')
  done
  [ "${n}" -eq 3 ]
}

@test "studio tab order: update-claude below update-workstation, codex beside ai-config, scratch last" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  [ "$(tab_rows "${WARP_DIR}/studio.yaml" | cut -d'|' -f1 | paste -sd' ' -)" = "update-studio update-laptop update-workstation update-claude ansible-local ratna etch-cli etch-config dotfiles ai-config codex-ai-config ai-devops math math-proofs scratch scratch" ]
}

# Print every exec line of the named tab in a config, one per line.
tab_execs() {
  python3 - "$1" "$2" <<'PY'
import sys, yaml
for tab in yaml.safe_load(open(sys.argv[1]))["windows"][0]["tabs"]:
    if tab["title"] == sys.argv[2]:
        for c in tab["layout"].get("commands") or []:
            print(c["exec"])
PY
}

@test "ansible-local exports the host's ansible ENV before git status" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  [ "$(tab_execs "${WARP_DIR}/studio.yaml" ansible-local | paste -sd';' -)" = "export ENV=home;git status" ]
  [ "$(tab_execs "${WARP_DIR}/reception.yaml" ansible-local | paste -sd';' -)" = "export ENV=genexxe_centrepointe;git status" ]
}

@test "tab titles are unique in studio and reception, scratch aside" {
  python3 -c 'import yaml' 2>/dev/null || skip "PyYAML not installed"
  local c
  for c in studio reception; do
    # scratch tabs may repeat; every other title names one tab.
    [ -z "$(tab_rows "${WARP_DIR}/${c}.yaml" | cut -d'|' -f1 | grep -vx scratch | LC_ALL=C sort | uniq -d)" ]
  done
}

@test "no tab runs a make target at launch (ansible-local only opens the directory)" {
  local c
  for c in "${CONFIGS[@]}"; do
    run awk '/exec:/ && /(^|[ ;&|])make /{ print; bad = 1 } END { exit bad }' "${WARP_DIR}/${c}.yaml"
    [ "${status}" -eq 0 ]
  done
}

@test "R8: a launch config that attaches to a rex-backend host fails the check" {
  local map="${BATS_TEST_TMPDIR}/map.sh" dir="${BATS_TEST_TMPDIR}/yaml"
  mkdir -p "${dir}"
  printf '%s\n' 'declare -A REPO_SESSIONS=([claude]="dotfiles")' \
    'declare -A REPO_SESSION_BACKEND=([claude]=rex)' > "${map}"
  printf '%s\n' '        exec: ssh -t claude .local/bin/repo-session dotfiles' > "${dir}/x.yaml"
  run check_no_rex_attach "${map}" "${dir}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *claude* ]]
}

@test "R8: a tmux-backend host attached by a launch config passes the check" {
  local map="${BATS_TEST_TMPDIR}/map.sh" dir="${BATS_TEST_TMPDIR}/yaml"
  mkdir -p "${dir}"
  printf '%s\n' 'declare -A REPO_SESSIONS=([claude]="dotfiles")' \
    'declare -A REPO_SESSION_BACKEND=([claude]=tmux)' > "${map}"
  printf '%s\n' '        exec: ssh -t claude .local/bin/repo-session dotfiles' > "${dir}/x.yaml"
  run check_no_rex_attach "${map}" "${dir}"
  [ "${status}" -eq 0 ]
}

@test "R8: an unreadable backend map fails the check rather than passing it" {
  run check_no_rex_attach "${BATS_TEST_TMPDIR}/no-such-map.sh" "${WARP_DIR}"
  [ "${status}" -ne 0 ]
}

@test "R8: the shipped map and the shipped launch configs pass the check" {
  run check_no_rex_attach "${REPO_ROOT}/config/repo-sessions.sh" "${WARP_DIR}"
  [ "${status}" -eq 0 ]
}
