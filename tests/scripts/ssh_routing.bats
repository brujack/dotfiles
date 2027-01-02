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
github.com RSA SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s
nut RSA SHA256:kBmwBs9untTLIZt9jp1+3+EnZqg2eAyGg1qQN8nAOuQ
bastion RSA SHA256:6b5Y7rdyD/eYBIBjB9RhLtIOJ5VL8Tl3PyT2us41im8
bind-master RSA SHA256:FMXRjeKCeXmRnzJ1QS9AUa8PQ9TkjagcBkAyBuyYGKc
bind-slave RSA SHA256:8kWnt/HKkIuZ9/w3L/Z5ruJu90rdpQkaAPUt9cFJ+I8
docker-server RSA SHA256:iwOhZncxkwEUfR1hov0vuwi02GDaSFE6aQ5+aMiGzUQ
downloads RSA SHA256:RHtLMTp+WDJ+wyqqklSLLFy+U7Qal9nGCKGv2WLvOME
plex-2 RSA SHA256:NtwWjTwANiiAfCVy5WawhoOo7K5P9C2CeuX61c5ut1k
common-1 RSA SHA256:dzUV5HdL4GlpmhoQciV0cJB2AXU2Xokel/JgaPrZrk0
backup-server RSA SHA256:msiC/pjQ69Sh3cLayV+nYC7N/9xc7g+Nd9gmCACPInU
prox-1 RSA SHA256:BmW6aeay80ltE4WvW4/bwwXCXNx83fpcZBcQWwJ/zmg
prox-2 RSA SHA256:vuNiDWPlT/UBh3CYJfRDEIXD7KXipB7visvplwfLddA
truenas RSA SHA256:n3iMIOKArwlNdne2YyBhQY2i6p8mXi7ktOMuw1JtFRI
work-bind-master RSA SHA256:SoOHYUVoWFzzhi0ko7KmP8R+Ui2bX3zGfXTzse0mm4A
work-bind-slave RSA SHA256:389dEVxC7Dh/ZndOH2B+n8kF665dmgtVEUtFit/qyqA"
# Hand-typed: every name clients use for each infrastructure server.
INFRA_NAMES="nut nut.home.conecrazy.ca 192.168.51.25
bastion bastion.home.conecrazy.ca 192.168.41.4 home-secure.conecrazy.ca
bind-master bind-master.home.conecrazy.ca 192.168.51.40
bind-slave bind-slave.home.conecrazy.ca 192.168.51.41
docker-server docker-server.home.conecrazy.ca 192.168.51.22
downloads downloads.home.conecrazy.ca 192.168.51.20
plex-2 plex-2.home.conecrazy.ca 192.168.51.42
common-1 common-1.home.conecrazy.ca 192.168.51.43
backup-server backup-server.home.conecrazy.ca 192.168.51.44
prox-1 prox-1.home.conecrazy.ca 192.168.51.21
prox-2 prox-2.home.conecrazy.ca 192.168.51.24
truenas truenas.home.conecrazy.ca 192.168.51.5"
# Hand-typed: the retired RSA-3072, ED25519 and ECDSA host keys, by first name.
# Four VMs cloned from one image shared one set.
SHARED_RETIRED="3QQrIatFCiwrwy3txiFTL6bhL+a9Dg7IVUdzuSbnSRs zwXIK9in9+lVZyCPjmyV78kwFYnOPk0QMQ3nWwuEz+A m+CsesXxMbX6nOMSaLDXDmdqc4iU+/GlXiHX0F+FE3I"
RETIRED_KEYS="nut ordh9jcj5FrlP70jDC2Eo3Mn3i9aYZEyfNDdv36v1Lg K+scwcnOMJMqT3ioPSAzC9ez+iTSI+2X1u/hd35MfTQ O0ir0LbA9KpgPUCsSTVKFbNPwkdEVVk9H0vwpYrWHOY
bastion pLhf9hAwGWEQYgHIdYT7aXEI9nL9yR8J4z5gZgBDB3E a3JV9pxDnH5IDaGFlmThTrBoXqxG0HtT1pJAkqObfkI MW5/Ohb0Q8sk5b1fM8qfSQlU3uXsaZQSW2mcF15obHw
bind-master F2lOEE8PghMeu3G7VG4J00FCODEr1yG/3EWfCdrYScY Jxd9HBm71hgv6gmmKRZY/RRtbG743OB3hXZIFYhgc0U FbSgIZr8F8D3WJSKuQMRMk0YA6GN1qvx6Sw5VlSJvTE
common-1 bGojt7IjZPtZ8zpcbGHA0yLYt4SO1PRXu23DkNMbisY C9sH1igqP9/qIMFw/ERa7J9vewIqLqMujBucVZdahdU WZE80nkvehSN6WN9PYaqpMv7NbqtkaquxOXZMFbOqio
prox-1 vj/a+QJn2jGXd1G11DL8D1/SxbMxkdT3vB7APxamOLU Ak5KsuR6RTPyEGMCGVZH6xrXf9y0GDmL4g4cCIvfOQ4 oWyX7AH5tKVh6WBRE5gk1nnE7Ra/0rinkhvV1qfyTLE
prox-2 hBnBNIyPx6JZsHxc0OHNmxwqAl2lFr4vywjELZfHgNQ R0EoLTESaIFStb+d8Czx7xiZcT8k0+6nD//qocC9F6o L35tTz8kt7PEGadEgetbj2cXcdx2Tuvr+mE6u8nbQF0
truenas z+JzZd3sGMlscJKD+vfsVdQSD0Y+XXbfkU8mwdd2SD8 BVXXPBiNxtUqEY2fUgU+rXLH9v00hZY4xeWf/LR1ji0 Xsfr5WhF5H+lDPwL24K4zt2NYbWztqRXrqQ1JZgTVtc
bind-slave ${SHARED_RETIRED}
docker-server ${SHARED_RETIRED}
downloads ${SHARED_RETIRED}
plex-2 ${SHARED_RETIRED}"
# Hand-typed: the work site's DNS servers. work-bind-master has two sets: its reinstalled
# system's first keys, then its old installation's.
WORK_NAMES="work-bind-master 192.168.10.5
work-bind-slave 192.168.10.6"
WORK_RETIRED_KEYS="work-bind-master 66x9W4jZUPDVbuoci/ZADGpmLYdmabvs32aC9fo2h+k Dwap0iFUtMQe1WHkphKAUwM+RoiQRA+VfkNSnc20PQU 8IHxaeaRLD2QjZvFMZXKVI2GvQnOaZfMmM67BCAGmvY uw4mMIbjJ2OQ/ydhG0G7VfFnkJkYxHGImDSfDu9vNAc EsTI8XnTdlOAx0OV2zRQMchRJIQw5KfpQPtGu/OjBBo 6xnPYzcHzcQFgJjRCgyyNp4T/L0kDMLCt5wOeWGF7bI
work-bind-slave 9jSfEQEfjbLSjKbf5V1WX8TZi9iJMko8jo/eVPOpPW8 fXoyZa9nI7ap2YfD9TMl3+QdZLcwUOZwW/lgwjodKhM Ymp2iXI+VNq1+3YaVHNEpf3OyeObFGu2/Rl0UbNswvE"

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

  # hostname stub: names the machine FAKE_HOSTNAME, a home machine by default, so the
  # work-Mac block below never depends on where the suite runs. Only -s gives the short
  # name, as on a Mac whose hostname is a dotted name.
  cat > "${BATS_TEST_TMPDIR}/bin/hostname" << 'STUBEOF'
#!/bin/sh
[ "$1" = -s ] || { printf '%s.example.lan\n' "${FAKE_HOSTNAME:-claude}"; exit 0; }
printf '%s\n' "${FAKE_HOSTNAME:-claude}"
STUBEOF
  chmod +x "${BATS_TEST_TMPDIR}/bin/hostname"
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
    [[ "${output}" == *$'\nidentityfile '*'/.ssh/fleet_rsa'$'\n'* ]]
    [[ "${output}" != *proxyjump* ]]
  done
}

# fleet_ids <platform> <host>: identity file basenames in resolved order.
fleet_ids() {
  resolve "$1" "$2"
  [ "${status}" -eq 0 ]
  printf '%s\n' "${output}" | awk '$1 == "identityfile" {sub(".*/", "", $2); printf "%s ", $2}'
}

@test "fleet blocks offer only fleet_rsa" {
  local plat host
  for plat in Darwin Linux; do
    for host in 192.168.51.10 box.home.conecrazy.ca box-home; do
      [ "$(fleet_ids "${plat}" "${host}")" = "fleet_rsa " ]
    done
  done
  for plat in Darwin Linux; do
    for host in claude workstation; do
      [ "$(fleet_ids "${plat}" "${host}")" = "fleet_rsa " ]
    done
  done
}

@test "claude and workstation offer fleet_rsa as bruce where uname does not exist" {
  # Win32-OpenSSH runs a Match exec through cmd.exe, which has no uname.
  printf '#!/bin/sh\nexit 127\n' > "${BATS_TEST_TMPDIR}/bin/uname"
  local host
  for host in claude workstation; do
    [ "$(fleet_ids Windows "${host}")" = "fleet_rsa " ]
    resolve Windows "${host}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nuser bruce\n'* ]]
    [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
    [[ "${output}" == *$'\nhostname '"${host}"$'\n'* ]]
  done
}

@test "claude and workstation set User bruce in their own block" {
  # ssh -G falls back to the local account, so on a machine whose user is bruce the
  # test above passes without the line. The Windows account is bruja.
  local block
  block="$(awk '/^Host claude workstation$/ { on = 1; next } /^(Host|Match) / { on = 0 } on' "${CONFIG}")"
  printf '%s\n' "${block}" | command grep -qxF '  User bruce'
}

@test "no block names a retired shared key, and github.com offers only github_rsa" {
  local plat
  for plat in Darwin Linux; do
    [ "$(fleet_ids "${plat}" github.com)" = "github_rsa " ]
  done
  run awk 'tolower($1) == "identityfile" { print $2 }' "${CONFIG}"
  [ "${status}" -eq 0 ]
  [ "$(printf '%s\n' "${output}" | LC_ALL=C sort -u)" = $'~/.ssh/fleet_rsa\n~/.ssh/github_rsa' ]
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
    # lab's host key is read through AWS into its own file; its own test covers it.
    [[ "${lit}" == lab ]] && continue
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

@test "lab goes through the AWS proxy script, trusts only its own host-key file and offers only fleet_rsa" {
  local plat nl=$'\n' line
  for plat in Darwin Linux; do
    resolve "${plat}" lab
    [ "${status}" -eq 0 ]
    for line in 'user bruce' 'hostkeyalias lab' 'stricthostkeychecking true' 'updatehostkeys false' \
      'identitiesonly yes' 'serveraliveinterval 60' 'controlmaster auto' 'controlpersist 3600' \
      'proxycommand python3 ~/git-repos/personal/terraform_ansible/aws-terraform/lab/bin/ssh_proxy.py %p'; do
      [[ "${output}" == *"${nl}${line}${nl}"* ]] || { printf 'missing: %s\n%s\n' "${line}" "${output}"; return 1; }
    done
    [[ "${output}" =~ ${nl}userknownhostsfile\ [^${nl}\ ]*/\.ssh/known_hosts_lab${nl} ]]
    [ "$(command grep -c '^identityfile ' <<< "${output}")" -eq 1 ]
    [[ "${output}" =~ ${nl}identityfile\ [^${nl}\ ]*/\.ssh/fleet_rsa${nl} ]]
    # ~/.ssh is 0700, so no other user can reach the shared connection's socket.
    [[ "${output}" =~ ${nl}controlpath\ [^${nl}\ ]*/\.ssh/control-[0-9a-f]+${nl} ]]
  done
}

@test "lab negotiates only post-quantum key exchanges" {
  resolve Linux lab
  [ "${status}" -eq 0 ]
  local kex
  kex="$(sed -n 's/^kexalgorithms //p' <<< "${output}")"
  [ -n "${kex}" ]
  [ -z "$(tr ',' '\n' <<< "${kex}" | command grep -vE '^(mlkem768|sntrup761)')" ]
}

@test "no KexAlgorithms line names an algorithm, because an older ssh then refuses the whole file" {
  # OpenSSH 9.6 (Ubuntu 24.04) exits 255 for every host on an unknown name, even inside a Host
  # block that does not match. A removal list is not checked.
  local lines
  lines="$(command grep -iE '^[[:space:]]*KexAlgorithms' "${CONFIG}")"
  [ -n "${lines}" ]
  [ -z "$(command grep -ivE '^[[:space:]]*KexAlgorithms -' <<< "${lines}")" ]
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
  for lit in $(config_literals) github.com example.org gitlab.com 192.168.51.17 192.168.51.12 192.168.51.99 \
    ${INFRA_NAMES} \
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
  # The trusted lines only: @revoked lines have their own test below.
  command grep -v '^@' "${file}" > "${BATS_TEST_TMPDIR}/trusted"
  run ssh-keygen -lf "${BATS_TEST_TMPDIR}/trusted"
  [ "${status}" -eq 0 ]
  [ "${#lines[@]}" -eq 22 ]
  [ "$(printf '%s\n' "${output}" | awk '$4 == "(RSA)" && $1 == 4096' | wc -l)" -eq 21 ]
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
  # work-* names are HostKeyAlias values, not DNS names, so they have no full name.
  while read -r names; do
    for short in $(printf '%s\n' "${names}" | tr ',' '\n' | command grep -vE '[.]|-home$|^work-'); do
      # A non-default port is written [name]:port; its full name keeps the port.
      if [[ "${short}" =~ ^\[([^]]+)\]:([0-9]+)$ ]]; then
        full="[${BASH_REMATCH[1]}.home.conecrazy.ca]:${BASH_REMATCH[2]}"
      else
        full="${short}.home.conecrazy.ca"
      fi
      [[ ",${names}," == *",${full},"* ]] || { printf 'no full name: %s\n' "${short}"; return 1; }
      n=$((n + 1))
    done
  done < <(awk '!/^[#@]/ && NF { print $1 }' "${fleet}")
  # claude, workstation, studio, studio-1, laptop, laptop-1, ratna, ratna-1, cruncher,
  # [cruncher]:2222, and the eleven infrastructure servers
  [ "${n}" -eq 22 ]
}

@test "work Macs: bind-master and bind-slave reach the work servers as bruce, under their own host-key names" {
  local mac pair name ip
  # ssh -G prints the local account when no User is set, so read the config's own line.
  for name in bind-master bind-slave; do
    [ "$(awk -v h="${name}" '/^(Host|Match) / { on = ($1 == "Match" && $3 == h) } on && $1 == "User" { print $2 }' "${CONFIG}")" = bruce ] || { printf 'no User bruce: %s\n' "${name}"; return 1; }
  done
  for mac in reception reception-1 office office-1 home home-1; do
    for pair in "bind-master 192.168.10.5" "bind-slave 192.168.10.6"; do
      read -r name ip <<< "${pair}"
      export FAKE_HOSTNAME="${mac}"
      [ "$(fleet_ids Darwin "${name}")" = "fleet_rsa " ] || { printf 'identities: %s on %s\n' "${name}" "${mac}"; return 1; }
      resolve Darwin "${name}"
      [[ "${output}" == *$'\nhostname '"${ip}"$'\n'* ]] || { printf 'address: %s on %s\n' "${name}" "${mac}"; return 1; }
      [[ "${output}" == *$'\nhostkeyalias work-'"${name}"$'\n'* ]]
      [[ "${output}" == *$'\nuser bruce\n'* ]]
      [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
      [[ "${output}" == *$'\nhostkeyalgorithms rsa-sha2-512,rsa-sha2-256\n'* ]]
    done
  done
}

@test "the work DNS servers' bare addresses are pinned to RSA and offer fleet_rsa first" {
  # ansible connects to them by address, which no HostKeyAlias or Match host rule covers.
  local ip plat n=0
  for ip in 192.168.10.5 192.168.10.6; do
    for plat in Darwin Linux; do
      [ "$(fleet_ids "${plat}" "${ip}")" = "fleet_rsa " ] || { printf 'identities: %s (%s)\n' "${ip}" "${plat}"; return 1; }
      resolve "${plat}" "${ip}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
      [[ "${output}" == *$'\nhostkeyalgorithms rsa-sha2-512,rsa-sha2-256\n'* ]] || { printf 'not pinned: %s (%s)\n' "${ip}" "${plat}"; return 1; }
      [[ "${output}" != *$'\nhostkeyalias '* ]]
      n=$((n + 1))
    done
  done
  [ "${n}" -eq 4 ]
}

@test "only the work Macs route bind-master and bind-slave, and never the home servers' full names" {
  local machine name
  for machine in claude workstation studio studio-1 laptop laptop-1 ratna ratna-1 cruncher home-2 home-10 myoffice office-2 reception-2; do
    export FAKE_HOSTNAME="${machine}"
    for name in bind-master bind-slave; do
      resolve Darwin "${name}"
      [ "${status}" -eq 0 ]
      [[ "${output}" == *$'\nhostname '"${name}"$'\n'* ]] || { printf 'rerouted: %s on %s\n' "${name}" "${machine}"; return 1; }
      [[ "${output}" != *$'\nhostkeyalias '* ]]
    done
  done
  export FAKE_HOSTNAME=reception
  for name in bind-master.home.conecrazy.ca bind-slave.home.conecrazy.ca 192.168.51.40 192.168.51.41 nut; do
    resolve Darwin "${name}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *$'\nhostname '"${name}"$'\n'* ]] || { printf 'rerouted: %s\n' "${name}"; return 1; }
    [[ "${output}" != *$'\nhostkeyalias '* ]]
  done
}

# known_bodies <plain|revoked> <name>: the key bodies ssh-keygen -F finds for a name.
known_bodies() {
  ssh-keygen -F "$2" -f "${REPO_ROOT}/.ssh/known_hosts_fleet" \
    | awk -v want="$1" '/^#/ { next } $1 == "@revoked" { if (want == "revoked") print $3, $4; next } want == "plain" { print $2, $3 }'
}

# fingerprints: reads "<type> <body>" lines, prints sorted fingerprints without the SHA256: prefix.
fingerprints() {
  local line
  while IFS= read -r line; do
    printf '%s\n' "${line}" | ssh-keygen -lf - | awk '{ sub(/^SHA256:/, "", $2); print $2 }'
  done | LC_ALL=C sort
}

@test "infrastructure servers: every client name is pinned to RSA, finds its own key and offers fleet_rsa first" {
  local names name plat want n=0
  while read -r names; do
    want="$(printf '%s\n' "${FLEET_KEYS}" | awk -v h="${names%% *}" '$1 == h { sub(/^SHA256:/, "", $3); print $3 }')"
    [ -n "${want}" ]
    for name in ${names}; do
      [ "$(known_bodies plain "${name}" | fingerprints)" = "${want}" ] || { printf 'wrong or missing key: %s\n' "${name}"; return 1; }
      for plat in Darwin Linux; do
        [ "$(fleet_ids "${plat}" "${name}")" = "fleet_rsa " ] || { printf 'identities: %s (%s)\n' "${name}" "${plat}"; return 1; }
        resolve "${plat}" "${name}"
        [[ "${output}" == *$'\nidentitiesonly yes\n'* ]]
        [[ "${output}" == *$'\nhostkeyalgorithms rsa-sha2-512,rsa-sha2-256\n'* ]] || { printf 'not pinned: %s (%s)\n' "${name}" "${plat}"; return 1; }
        n=$((n + 1))
      done
    done
  done <<< "${INFRA_NAMES}"
  # 37 names on two platforms
  [ "${n}" -eq 74 ]
}

@test "known_hosts_fleet: every client name revokes exactly its server's retired keys, three each and none for backup-server" {
  local names name want count n=0
  while read -r names; do
    want="$(printf '%s\n' "${RETIRED_KEYS}" | awk -v h="${names%% *}" '$1 == h { for (i = 2; i <= NF; i++) print $i }' | LC_ALL=C sort)"
    # backup-server was built with its RSA-4096 key, so it has no replaced set.
    count=3
    [ "${names%% *}" != backup-server ] || count=0
    [ "$(printf '%s' "${want}" | awk 'END { print NR }')" -eq "${count}" ]
    for name in ${names}; do
      [ "$(known_bodies revoked "${name}" | fingerprints)" = "${want}" ] || { printf 'revoked set differs: %s\n' "${name}"; return 1; }
      n=$((n + 1))
    done
  done <<< "${INFRA_NAMES}"
  [ "${n}" -eq 37 ]
}

@test "known_hosts_fleet: the work DNS servers trust their own key and revoke their own retired ones, by alias and by address" {
  local names host name want gone n=0
  while read -r names; do
    host="${names%% *}"
    want="$(printf '%s\n' "${FLEET_KEYS}" | awk -v h="${host}" '$1 == h { sub(/^SHA256:/, "", $3); print $3 }')"
    gone="$(printf '%s\n' "${WORK_RETIRED_KEYS}" | awk -v h="${host}" '$1 == h { for (i = 2; i <= NF; i++) print $i }' | LC_ALL=C sort)"
    [ -n "${want}" ]
    [ -n "${gone}" ]
    for name in ${names}; do
      [ "$(known_bodies plain "${name}" | fingerprints)" = "${want}" ] || { printf 'wrong or missing key: %s\n' "${name}"; return 1; }
      [ "$(known_bodies revoked "${name}" | fingerprints)" = "${gone}" ] || { printf 'revoked set differs: %s\n' "${name}"; return 1; }
      n=$((n + 1))
    done
  done <<< "${WORK_NAMES}"
  [ "${n}" -eq 4 ]
}

@test "known_hosts_fleet: no revoked key is also trusted for any name" {
  local file="${REPO_ROOT}/.ssh/known_hosts_fleet"
  # 3 shared by the four cloned VMs, 3 each for nut, bastion, bind-master, common-1, prox-1,
  # prox-2 and truenas, 6 for work-bind-master and 3 for work-bind-slave
  [ "$(command grep -c '^@revoked ' "${file}")" -eq 33 ]
  run awk '/^#/ || !NF { next } $1 == "@revoked" { revoked[$4] = 1; next } { trusted[$3] = $1 }
    END { for (k in revoked) if (k in trusted) print trusted[k] }' "${file}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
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
      [ "$(fleet_ids "${plat}" "${host}")" = "fleet_rsa " ]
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
