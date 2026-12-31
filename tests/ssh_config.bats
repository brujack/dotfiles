#!/usr/bin/env bats
#
# .ssh/config is symlinked into ~/.ssh/config on every development machine, so
# a stanza change reaches all of them at once. These tests resolve the tracked
# file with the real ssh client (`ssh -G -F`), which reports the effective
# options for a host without connecting. -F also keeps the system-wide
# ssh_config out of the result, so only this file is under test.

bats_require_minimum_version 1.5.0

setup() {
  CONFIG="${BATS_TEST_DIRNAME}/../.ssh/config"
  export HOME="${BATS_TEST_TMPDIR}"
}

# Print the value ssh resolves for one option of one host.
resolved() {
  ssh -G -F "${CONFIG}" "$1" | awk -v k="$2" '$1 == k { $1 = ""; sub(/^ /, ""); print; exit }'
}

# Print the basenames of every identity file ssh resolves for a host, in order.
ids() {
  ssh -G -F "${CONFIG}" "$1" | awk '$1 == "identityfile" { sub(".*/", "", $2); printf "%s ", $2 }'
}

@test "the Cloudflare entry host sends keepalives so an idle session is not reaped" {
  [ "$(resolved home-secure.conecrazy.ca serveraliveinterval)" = "30" ]
  [[ "$(resolved home-secure.conecrazy.ca proxycommand)" == *"cloudflared access ssh --hostname"* ]]
}

@test "keepalives are scoped to the home hosts, not every host" {
  [ "$(resolved example.com serveraliveinterval)" = "0" ]
  [ "$(resolved github.com serveraliveinterval)" = "60" ]
}

@test "claude-home jumps through the bastion and the workstation with the fleet key" {
  [ "$(resolved claude-home hostname)" = "claude.home.conecrazy.ca" ]
  [ "$(resolved claude-home proxyjump)" = "home-secure.conecrazy.ca,workstation.home.conecrazy.ca" ]
  [ "$(ids claude-home)" = "fleet_rsa " ]
  [ "$(resolved claude-home serveraliveinterval)" = "30" ]
}

@test "home hosts log in as bruce whatever the local account is called" {
  # ssh takes its default user from the account database, not $USER, so the
  # local account cannot be faked. A trailing catch-all User stands in for it:
  # ssh keeps the first value it reads, so only an explicit User in the
  # tracked stanza beats the sentinel.
  CONFIG="${BATS_TEST_TMPDIR}/config"
  { cat "${BATS_TEST_DIRNAME}/../.ssh/config"; printf '\nHost *\n  User sentinel\n'; } > "${CONFIG}"
  [ "$(resolved example.com user)" = "sentinel" ]
  [ "$(resolved workstation.home.conecrazy.ca user)" = "bruce" ]
  [ "$(resolved claude-home user)" = "bruce" ]
  [ "$(resolved workstation-home user)" = "bruce" ]
}

@test "workstation-home jumps through the bastion only, with the fleet key" {
  [ "$(resolved workstation-home hostname)" = "workstation.home.conecrazy.ca" ]
  [ "$(resolved workstation-home proxyjump)" = "home-secure.conecrazy.ca" ]
  [ "$(ids workstation-home)" = "fleet_rsa " ]
  [ "$(resolved workstation-home serveraliveinterval)" = "30" ]
  [ -z "$(resolved workstation-home remotecommand)" ]
}

@test "claude-home carries no remote command, so scp and ad-hoc commands still work" {
  # Positive control first: the alias resolves from this config, so an empty
  # result below means it lacks a remote command, not that the probe sees nothing.
  [ "$(resolved claude-home hostname)" = "claude.home.conecrazy.ca" ]
  [ -z "$(resolved claude-home remotecommand)" ]
}

@test "github offers only github_rsa" {
  [ "$(ids github.com)" = "github_rsa " ]
  [ "$(resolved github.com identitiesonly)" = "yes" ]
}

@test "aws blocks offer fleet_rsa" {
  local host
  for host in ec2.amazonaws.com 3.1.2.3 13.1.2.3 18.1.2.3; do
    [ "$(ids "${host}")" = "fleet_rsa " ]
    [ "$(resolved "${host}" identitiesonly)" = "no" ]
  done
  [ "$(resolved ec2.amazonaws.com user)" = "root" ]
}

@test "no gitlab block" {
  run ! command grep -qi 'gitlab' "${CONFIG}"
  [ "$(ids gitlab.com)" != "gitlab " ]
  [ "$(resolved gitlab.com user)" != "brujack2" ]
}

@test "kexalgorithms removal list" {
  # uname stub so the Darwin Match blocks apply to claude; HOME holds no probe,
  # so no route probe or network call can run.
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/bin/sh\necho Darwin\n' > "${BATS_TEST_TMPDIR}/bin/uname"
  chmod +x "${BATS_TEST_TMPDIR}/bin/uname"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
  export SHELL=/bin/sh
  local host kex
  for host in random.example 192.168.51.10 box.home.conecrazy.ca box-home ec2.amazonaws.com claude; do
    kex="$(resolved "${host}" kexalgorithms)"
    [[ ",${kex}," == *",sntrup761x25519-sha512@openssh.com,"* ]] || { echo "${host}: sntrup missing" >&2; return 1; }
    [[ "${kex}" != *curve25519-sha256* ]] || { echo "${host}: curve25519-sha256 present" >&2; return 1; }
    [[ "${kex}" != *ecdh-* ]] || { echo "${host}: ecdh- present" >&2; return 1; }
    [[ "${kex}" != *diffie-hellman-* ]] || { echo "${host}: diffie-hellman- present" >&2; return 1; }
  done
}

@test "no KexAlgorithms allow list" {
  local values
  values="$(awk 'tolower($1) == "kexalgorithms" { print $2 }' "${CONFIG}")"
  # Positive control: the directive exists, so an empty result is not a pass.
  [ -n "${values}" ]
  while IFS= read -r v; do
    [[ "${v}" == -* ]]
  done <<< "${values}"
}

@test "Match exec strings hold no inner quote, so OpenSSH 9.0 parses them" {
  # OpenSSH 9.0 (macOS 13) rejects a Match exec string containing an escaped
  # quote ("Unsupported Match attribute"); CI cannot run that client, so guard
  # the text. Each exec line may carry only its own delimiting pair.
  local line count seen=0
  while IFS= read -r line; do
    seen=$((seen + 1))
    count="$(printf '%s' "${line}" | tr -cd '"' | wc -c)"
    [ "${count}" -eq 2 ] || { echo "inner quote in: ${line}" >&2; return 1; }
    [[ "${line}" != *'\'* ]] || { echo "backslash in: ${line}" >&2; return 1; }
  done < <(command grep -E '^[[:space:]]*Match[[:space:]].*exec' "${CONFIG}")
  # Positive control: the file does hold exec lines.
  [ "${seen}" -ge 5 ]
}
