#!/usr/bin/env bats
# .ssh/config routing for claude and workstation, resolved by the real `ssh -G`
# (no connection is made). HOME points at a fixture holding a stub
# home-lan-probe, `uname` is a stub on a PATH prefix, and SHELL is pinned because
# Match exec runs under "$SHELL -c".

bats_require_minimum_version 1.5.0

CLAUDE_IP=192.168.51.17
CLAUDE_FPR='SHA256:HyybzFqGxxpc6ULjhoY+0ngIV62S4eDVFNQUfuRfwz4'
WS_IP=192.168.51.12
WS_FPR='SHA256:MEreHUxobkfX8sFBOI4M6PYQKIeiZN5xQkC54kEyZFY'
# Hand-typed oracle, never read from the file: "<first name> <type> <fingerprint>".
FLEET_KEYS="claude RSA SHA256:HyybzFqGxxpc6ULjhoY+0ngIV62S4eDVFNQUfuRfwz4
workstation RSA SHA256:MEreHUxobkfX8sFBOI4M6PYQKIeiZN5xQkC54kEyZFY
studio RSA SHA256:Gl18+CJvTvF0+cWwZwy7uHYyQff4pJZvaNnELveMoBQ
laptop RSA SHA256:CsTEHnwcjn+xHj/iNbl/Ss2i5MeXjH7Xrzlslq0fxB0
ratna RSA SHA256:+8yGFVrYr/47ypoL+B8YzHutzTw9MbhccGUQUfjkRps
cruncher RSA SHA256:uhc7WFXck++R357MUzGhEbRe8fLEVumnTf81K5pLVaY
[cruncher]:2222 RSA SHA256:I7r8QCDZ38E4cFwI8LViTmDOzzG2JNDopUs0+tv0GZA
github.com RSA SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s"

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  CONFIG="${REPO_ROOT}/.ssh/config"

  export HOME="${BATS_TEST_TMPDIR}/home"
  mkdir -p "${HOME}/.local/bin" "${BATS_TEST_TMPDIR}/bin"
  PROBE_LOG="${BATS_TEST_TMPDIR}/probe.log"
  export SHELL=/bin/sh

  # Probe stub: records argv, exits with the PROBE_EXIT knob (default 0).
  cat > "${HOME}/.local/bin/home-lan-probe" << STUBEOF
#!/bin/sh
printf '%s\n' "\$*" >> "${PROBE_LOG}"
exit "\${PROBE_EXIT:-0}"
STUBEOF
  chmod +x "${HOME}/.local/bin/home-lan-probe"

  # uname stub: prints the platform named by FAKE_UNAME.
  cat > "${BATS_TEST_TMPDIR}/bin/uname" << 'STUBEOF'
#!/bin/sh
printf '%s\n' "${FAKE_UNAME:-Linux}"
STUBEOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/uname"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}

# resolve <platform> <host>: run ssh -G for host with the given fake platform.
# `run` strips the trailing newline, so it is restored (and a leading one added)
# to let every assertion match a whole line as *$'\nline\n'*.
resolve() {
  FAKE_UNAME="$1" run ssh -G -F "${CONFIG}" "$2"
  output="${output:+$'\n'${output}$'\n'}"
}

# Every non-wildcard Host and Match-host literal in .ssh/config.
config_literals() {
  awk '$1 == "Host" { for (i = 2; i <= NF; i++) print $i }
       $1 == "Match" && $2 == "host" { n = split($3, a, ","); for (i = 1; i <= n; i++) print a[i] }' "${CONFIG}" \
    | command grep -v '[*?]' | LC_ALL=C sort -u
}

@test "Darwin, probe exit 1: claude goes direct IP plus Cloudflare chain" {
  export PROBE_EXIT=1
  resolve Darwin claude
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'\nhostname 192.168.51.17\n'* ]]
  [[ "${output}" == *$'\nhostkeyalias claude\n'* ]]
  [[ "${output}" == *$'\nproxyjump home-secure.conecrazy.ca,workstation.home.conecrazy.ca\n'* ]]
}

@test "Darwin, probe exit 1: workstation goes direct IP plus Cloudflare hop" {
  export PROBE_EXIT=1
  resolve Darwin workstation
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'\nhostname 192.168.51.12\n'* ]]
  [[ "${output}" == *$'\nhostkeyalias workstation\n'* ]]
  [[ "${output}" == *$'\nproxyjump home-secure.conecrazy.ca\n'* ]]
}

@test "Darwin, probe exit 1 under zsh as SHELL: Cloudflare chain still applies" {
  command -v zsh > /dev/null || skip "zsh not installed"
  export PROBE_EXIT=1
  SHELL="$(command -v zsh)"
  export SHELL
  resolve Darwin claude
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'\nhostname 192.168.51.17\n'* ]]
  [[ "${output}" == *$'\nhostkeyalias claude\n'* ]]
  [[ "${output}" == *$'\nproxyjump home-secure.conecrazy.ca,workstation.home.conecrazy.ca\n'* ]]
}

@test "Darwin, probe exit 0: direct, no proxyjump" {
  export PROBE_EXIT=0
  local host ip alias
  for host in claude workstation; do
    ip="${CLAUDE_IP}"
    [[ "${host}" == workstation ]] && ip="${WS_IP}"
    alias="${host}"
    resolve Darwin "${host}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname '"${ip}"$'\n'* ]]
    [[ "${output}" == *$'\nhostkeyalias '"${alias}"$'\n'* ]]
    [[ "${output}" == *$'\nuser bruce\n'* ]]
    [[ "${output}" == *$'\nidentityfile '*'/.ssh/home'$'\n'* ]]
    [[ "${output}" != *proxyjump* ]]
  done
}

# fleet_ids <platform> <host>: identity file basenames in resolved order.
fleet_ids() {
  resolve "$1" "$2"
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | awk '$1 == "identityfile" {sub(".*/", "", $2); printf "%s ", $2}'
}

@test "fleet blocks identities order" {
  # claude trusts only id_rsa, and with any IdentityFile set ssh no longer tries
  # id_rsa by itself when no agent holds it; fleet_rsa is offered first.
  local plat host
  for plat in Darwin Linux; do
    for host in 192.168.51.10 box.home.conecrazy.ca box-home; do
      [ "$(fleet_ids "${plat}" "${host}")" = "fleet_rsa id_rsa home " ]
    done
  done
  for plat in Darwin Linux; do
    for host in claude workstation; do
      [ "$(fleet_ids "${plat}" "${host}")" = "fleet_rsa id_rsa home " ]
    done
  done
}

@test "identitiesonly yes on listed blocks" {
  local plat host
  for plat in Darwin Linux; do
    for host in github.com 192.168.51.10 box.home.conecrazy.ca box-home; do
      resolve "${plat}" "${host}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
    done
  done
  for plat in Darwin Linux; do
    for host in claude workstation; do
      resolve "${plat}" "${host}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
    done
  done
}

@test "Darwin, probe absent: direct, no proxyjump" {
  rm -f "${HOME}/.local/bin/home-lan-probe"
  local host ip
  for host in claude workstation; do
    ip="${CLAUDE_IP}"
    [[ "${host}" == workstation ]] && ip="${WS_IP}"
    resolve Darwin "${host}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname '"${ip}"$'\n'* ]]
    [[ "${output}" == *$'\nhostkeyalias '"${host}"$'\n'* ]]
    [[ "${output}" != *proxyjump* ]]
  done
}

@test "Linux, probe exit 1: names unchanged and the probe is never called" {
  export PROBE_EXIT=1
  local host
  for host in claude workstation; do
    resolve Linux "${host}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname '"${host}"$'\n'* ]]
    [[ "${output}" != *hostkeyalias* ]]
    [[ "${output}" != *proxyjump* ]]
  done
  [ ! -e "${PROBE_LOG}" ]
}

@test "Darwin: probe argv is exactly the pinned IP and fingerprint" {
  export PROBE_EXIT=1
  resolve Darwin claude
  [ "${status}" -eq 0 ]
  [ "$(cat "${PROBE_LOG}")" = "${CLAUDE_IP} ${CLAUDE_FPR}" ]
  rm -f "${PROBE_LOG}"
  resolve Darwin workstation
  [ "${status}" -eq 0 ]
  [ "$(cat "${PROBE_LOG}")" = "${WS_IP} ${WS_FPR}" ]
}

@test "no -home-tmux Host pattern and no RemoteCommand remain" {
  run ! command grep -qE '^[[:space:]]*Host[[:space:]].*-home-tmux' "${CONFIG}"
  run ! command grep -qi 'RemoteCommand' "${CONFIG}"
}

@test "controlmaster resolves false for claude and workstation" {
  local plat host
  for plat in Darwin Linux; do
    for host in claude workstation workstation.home.conecrazy.ca; do
      resolve "${plat}" "${host}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\ncontrolmaster false\n'* ]]
    done
  done
}

@test "userknownhostsfile is known_hosts then known_hosts_fleet for every host on both platforms" {
  local lit plat n=0 nl=$'\n'
  # ssh expands ~ from the passwd entry, not $HOME, so match the home as a pattern.
  local re="${nl}userknownhostsfile [^${nl} ]*/.ssh/known_hosts [^${nl} ]*/.ssh/known_hosts_fleet${nl}"
  # Both parser arms must yield names, or the loop silently skips a block:
  # claude and workstation come only from Match lines, studio only from Host.
  [ "$(config_literals | command grep -cxE 'claude|workstation|studio')" -eq 3 ]
  for lit in $(config_literals) github.com example.org; do
    for plat in Darwin Linux; do
      resolve "${plat}" "${lit}"
      [ "${status}" -eq 0 ]
      [[ "${output}" =~ ${re} ]] \
        || { printf 'wrong userknownhostsfile: %s (%s)\n' "${lit}" "${plat}"; return 1; }
      n=$((n + 1))
    done
  done
  [ "${n}" -gt 0 ]
}

@test "updatehostkeys is off for every host, so no client learns a host key outside known_hosts_fleet" {
  local lit plat n=0
  for lit in $(config_literals) github.com example.org; do
    for plat in Darwin Linux; do
      resolve "${plat}" "${lit}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\nupdatehostkeys false\n'* ]] \
        || { printf 'updatehostkeys not off: %s (%s)\n' "${lit}" "${plat}"; return 1; }
      n=$((n + 1))
    done
  done
  [ "${n}" -gt 4 ]
}

@test "hostkeyalgorithms is pinned to RSA exactly for names in known_hosts_fleet" {
  local fleet="${REPO_ROOT}/.ssh/known_hosts_fleet" lit plat name pin=0 free=0
  local want=$'\nhostkeyalgorithms rsa-sha2-512,rsa-sha2-256\n'
  local full
  for full in claude workstation studio studio-1 laptop laptop-1 ratna ratna-1 cruncher; do
    full="${full}.home.conecrazy.ca"
    ssh-keygen -F "${full}" -f "${fleet}" > /dev/null || { printf 'not in known_hosts_fleet: %s\n' "${full}"; return 1; }
  done
  ssh-keygen -F github.com -f "${fleet}" > /dev/null || { echo 'not in known_hosts_fleet: github.com'; return 1; }
  for lit in $(config_literals) github.com example.org gitlab.com 192.168.51.17 192.168.51.12 192.168.51.20 \
    {claude,workstation,studio,studio-1,laptop,laptop-1,ratna,ratna-1,cruncher}.home.conecrazy.ca; do
    for plat in Darwin Linux; do
      resolve "${plat}" "${lit}"
      [ "${status}" -eq 0 ]
      # The name ssh looks the key up by: hostkeyalias if set, else hostname.
      name="$(printf '%s' "${output}" | awk '$1 == "hostkeyalias" {a = $2} $1 == "hostname" {h = $2} END {print (a != "" ? a : h)}')"
      if ssh-keygen -F "${name}" -f "${fleet}" > /dev/null; then
        [[ "${output}" == *"${want}"* ]] || { printf 'not pinned: %s (%s, %s)\n' "${lit}" "${name}" "${plat}"; return 1; }
        pin=$((pin + 1))
      else
        [[ "${output}" != *"${want}"* ]] || { printf 'pinned without a fleet key: %s (%s)\n' "${lit}" "${plat}"; return 1; }
        free=$((free + 1))
      fi
    done
  done
  [ "${pin}" -ge 10 ]
  [ "${free}" -ge 4 ]
}

@test "Darwin direct blocks refuse an unknown host key; Linux and the jump hop are unchanged" {
  local host
  for host in claude workstation; do
    resolve Darwin "${host}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nstricthostkeychecking true\n'* ]]
    resolve Linux "${host}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *$'\nstricthostkeychecking true\n'* ]]
  done
  resolve Darwin workstation.home.conecrazy.ca
  [ "${status}" -eq 0 ]
  [[ "${output}" != *$'\nstricthostkeychecking true\n'* ]]
}

@test "N4: the jump hop resolves identically on Darwin and Linux" {
  resolve Darwin workstation.home.conecrazy.ca
  [ "${status}" -eq 0 ]
  local darwin="${output}"
  resolve Linux workstation.home.conecrazy.ca
  [ "${status}" -eq 0 ]
  [[ "${output}" == *$'\nhostname workstation.home.conecrazy.ca\n'* ]]
  [ "${darwin}" = "${output}" ]
}

@test "N4: -home aliases keep their ProxyJump on Darwin and Linux" {
  export PROBE_EXIT=0
  local plat
  for plat in Darwin Linux; do
    resolve "${plat}" claude-home
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname claude.home.conecrazy.ca\n'* ]]
    [[ "${output}" == *$'\nproxyjump home-secure.conecrazy.ca,workstation.home.conecrazy.ca\n'* ]]
    resolve "${plat}" workstation-home
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname workstation.home.conecrazy.ca\n'* ]]
    [[ "${output}" == *$'\nproxyjump home-secure.conecrazy.ca\n'* ]]
  done
}

@test "known_hosts_fleet: plain text, each host pinned to its own RSA fingerprint, ours 4096-bit" {
  local file="${REPO_ROOT}/.ssh/known_hosts_fleet"
  run ! command grep -q '^|' "${file}"
  run ssh-keygen -lf "${file}"
  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 8 ]
  [ "$(printf '%s\n' "${output}" | awk '$4 == "(RSA)" && $1 == 4096' | wc -l)" -eq 7 ]
  # GitHub's key is GitHub's to size: 3072 bits.
  [ "$(printf '%s\n' "${output}" | awk '$4 == "(RSA)" && $1 == 3072 { print $3 }')" = "github.com" ]
  [ "$(printf '%s\n' "${output}" | awk '{ split($3, n, ","); gsub(/[()]/, "", $4); print n[1], $4, $2 }' | LC_ALL=C sort)" = "$(printf '%s\n' "${FLEET_KEYS}" | LC_ALL=C sort)" ]
}

@test "tracked keys: fingerprints equal the ones pinned in the Match lines" {
  local fleet="${REPO_ROOT}/.ssh/known_hosts_fleet" want
  run ssh-keygen -lf "${fleet}"
  [ "${status}" -eq 0 ]
  want="$(printf '%s\n' "${output}" | awk '$4 == "(RSA)" { split($3, n, ","); if (n[1] == "claude" || n[1] == "workstation") print $2 }' | LC_ALL=C sort -u)"
  [ "$(printf '%s\n' "${want}" | wc -l)" -eq 2 ]
  run command grep -o 'SHA256:[A-Za-z0-9+/]*' "${CONFIG}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s\n' "${output}" | LC_ALL=C sort -u)" = "${want}" ]
}

@test "known_hosts_fleet: every name a client uses for a pinned host finds that host's RSA key" {
  local fleet="${REPO_ROOT}/.ssh/known_hosts_fleet" host lit plat name want got n=0
  for host in $(awk '!/^#/ && $2 == "ssh-rsa" { split($1, a, ","); print a[1] }' "${fleet}"); do
    want="$(awk -v h="${host}" '!/^#/ && $2 == "ssh-rsa" { split($1, a, ","); if (a[1] == h) print $3 }' "${fleet}")"
    for lit in $(config_literals | command grep -xE "${host}(-1|-home)?"); do
      for plat in Darwin Linux; do
        resolve "${plat}" "${lit}"
        [ "${status}" -eq 0 ]
        for name in "${lit}" $(printf '%s' "${output}" | awk '$1 == "hostname" || $1 == "hostkeyalias" { print $2 }'); do
          got="$(ssh-keygen -F "${name}" -f "${fleet}" | awk '$2 == "ssh-rsa" { print $3 }')"
          [ "${got}" = "${want}" ] || { printf 'not found: %s (%s, %s)\n' "${name}" "${host}" "${plat}"; return 1; }
          n=$((n + 1))
        done
      done
    done
  done
  [ "${n}" -ge 20 ]
}

@test "known_hosts_fleet: every short host name has its full name on the same line" {
  local fleet="${REPO_ROOT}/.ssh/known_hosts_fleet" names short full n=0
  while read -r names; do
    for short in $(printf '%s\n' "${names}" | tr ',' '\n' | command grep -vE '[.]|-home$'); do
      # A non-default port is written [name]:port; its full name keeps the port.
      if [[ "${short}" =~ ^\[([^]]+)\]:([0-9]+)$ ]]; then
        full="[${BASH_REMATCH[1]}.home.conecrazy.ca]:${BASH_REMATCH[2]}"
      else
        full="${short}.home.conecrazy.ca"
      fi
      [[ ",${names}," == *",${full},"* ]] || { printf 'no full name: %s\n' "${short}"; return 1; }
      n=$((n + 1))
    done
  done < <(awk '!/^#/ && NF { print $1 }' "${fleet}")
  # claude, workstation, studio, studio-1, laptop, laptop-1, ratna, ratna-1, cruncher,
  # [cruncher]:2222
  [ "${n}" -eq 10 ]
}

# The fleet hostnames other than claude and workstation (which route through the
# Match blocks): PROFILE_MAP's keys, read from the identity table itself.
other_fleet_names() {
  bash -c 'source "$1" && printf "%s\n" "${!PROFILE_MAP[@]}"' _ "${REPO_ROOT}/config/profiles.sh" \
    | command grep -vxE 'claude|workstation' | LC_ALL=C sort
}

@test "every other fleet hostname offers fleet_rsa first with identitiesonly on both platforms" {
  local plat host n=0
  for host in $(other_fleet_names); do
    n=$((n + 1))
    for plat in Darwin Linux; do
      [ "$(fleet_ids "${plat}" "${host}")" = "fleet_rsa id_rsa home " ]
      resolve "${plat}" "${host}"
      [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
      [[ "${output}" == *$'\nhostname '"${host}"$'\n'* ]]
    done
  done
  [ "${n}" -ge 1 ]
}

@test "the fleet hostname block lists exactly PROFILE_MAP minus claude and workstation" {
  local listed
  listed="$(awk '/^# fleet hostnames:/{f=1; next} f && /^Host /{for (i = 2; i <= NF; i++) print $i; exit}' "${CONFIG}" | LC_ALL=C sort)"
  [ -n "${listed}" ]
  [ "${listed}" = "$(other_fleet_names)" ]
}

# cruncher answers on 22 (WSL, account bruce) and 2222 (Windows OpenSSH, account
# bruja). Host blocks cannot match a port, so the 2222 user comes from a Match on
# the target port; cruncher-win names that endpoint (spec section 7).
resolve_port() {
  FAKE_UNAME="$1" run ssh -G -F "${CONFIG}" -p "$2" "$3"
  output="${output:+$'\n'${output}$'\n'}"
}

@test "cruncher on port 2222 logs in as bruja on both platforms" {
  local plat host
  for plat in Darwin Linux; do
    for host in cruncher cruncher.home.conecrazy.ca; do
      resolve_port "${plat}" 2222 "${host}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\nuser bruja\n'* ]] || { printf 'not bruja: %s (%s)\n' "${host}" "${plat}"; return 1; }
    done
  done
}

@test "cruncher on port 22 keeps the WSL account, not bruja" {
  local plat
  for plat in Darwin Linux; do
    resolve_port "${plat}" 22 cruncher
    [ "${status}" -eq 0 ]
    [[ "${output}" != *$'\nuser bruja\n'* ]]
    resolve "${plat}" cruncher
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nport 22\n'* ]]
    [[ "${output}" != *$'\nuser bruja\n'* ]]
  done
}

@test "cruncher-win is cruncher's Windows sshd: port 2222, bruja, RSA only, fleet_rsa first" {
  local plat
  for plat in Darwin Linux; do
    resolve "${plat}" cruncher-win
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname cruncher\n'* ]]
    [[ "${output}" == *$'\nport 2222\n'* ]]
    [[ "${output}" == *$'\nuser bruja\n'* ]]
    [[ "${output}" == *$'\nhostkeyalgorithms rsa-sha2-512,rsa-sha2-256\n'* ]]
    [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
    [[ "$(printf '%s\n' "${output}" | awk '$1 == "identityfile" { print $2; exit }')" == *"/.ssh/fleet_rsa" ]]
  done
  ssh-keygen -F '[cruncher]:2222' -f "${REPO_ROOT}/.ssh/known_hosts_fleet" | command grep -q 'ssh-rsa'
}

@test "cruncher-win sets User bruja in its own block, not only through the Match exec" {
  # Win32-OpenSSH runs Match exec through cmd.exe, where test is missing, so a
  # Windows client gets bruja for the alias only from this literal line.
  run awk '$1 == "Host" || $1 == "Match" { inblock = ($1 == "Host" && $2 == "cruncher-win") } inblock && $1 == "User" { print $2 }' "${CONFIG}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "bruja" ]
}
