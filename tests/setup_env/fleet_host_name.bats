#!/usr/bin/env bats

# Covers lib/fleet_host_name.sh: fleet_profile_names and fleet_registry_name, the
# name the ssh key registry (-t ssh-keys) and bin/ssh-crypto-audit use for a host.
# Table fixtures are written under BATS_TEST_TMPDIR; one test reads the real
# config/profiles.sh.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/lib/fleet_host_name.sh"
  TABLE="${BATS_TEST_TMPDIR}/profiles.sh"
  cat > "${TABLE}" << 'EOF'
declare -A PROFILE_MAP=(
  [box]="personal_laptop"      [box-1]="personal_laptop"
  [solo-1]="mac_mini"
  [plain]="linux_workstation"
)

declare -A PROFILE_CAPS=(
  [decoy-1]="not a hostname"
)
EOF
}

@test "fleet name keeps a host with no -1 suffix" {
  run fleet_registry_name plain "${TABLE}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "plain" ]
}

@test "fleet name strips -1 when the table lists the bare name" {
  run fleet_registry_name box-1 "${TABLE}"
  [ "${output}" = "box" ]
}

@test "fleet name keeps -1 when the table lists only the -1 name" {
  run fleet_registry_name solo-1 "${TABLE}"
  [ "${output}" = "solo-1" ]
}

@test "fleet name strips -1 for a host the table does not list" {
  run fleet_registry_name stranger-1 "${TABLE}"
  [ "${output}" = "stranger" ]
}

@test "fleet name ignores names outside the PROFILE_MAP block" {
  run fleet_registry_name decoy-1 "${TABLE}"
  [ "${output}" = "decoy" ]
}

@test "fleet name strips -1 when the table cannot be read" {
  run fleet_registry_name solo-1 "${BATS_TEST_TMPDIR}/missing.sh"
  [ "${status}" -eq 0 ]
  [ "${output}" = "solo" ]
}

@test "fleet name keeps box-11, which has no -1 suffix" {
  run fleet_registry_name box-11 "${TABLE}"
  [ "${output}" = "box-11" ]
}

@test "fleet profile names parse exactly the keys bash declares for the real table" {
  local parsed declared
  parsed="$(fleet_profile_names "${REPO_ROOT}/config/profiles.sh" | LC_ALL=C sort)"
  declared="$(bash -c 'source "$1" && printf "%s\n" "${!PROFILE_MAP[@]}"' _ "${REPO_ROOT}/config/profiles.sh" | LC_ALL=C sort)"
  [ -n "${parsed}" ]
  [ "${parsed}" = "${declared}" ]
}

@test "fleet name follows the real table: home-1 stays, wifi twins strip, wired names stay" {
  local pair want
  for pair in home-1:home-1 laptop-1:laptop studio-1:studio ratna-1:ratna office-1:office \
    reception-1:reception claude:claude workstation:workstation cruncher:cruncher; do
    want="${pair#*:}"
    run fleet_registry_name "${pair%%:*}" "${REPO_ROOT}/config/profiles.sh"
    [ "${output}" = "${want}" ] || { printf '%s -> %s, want %s\n' "${pair%%:*}" "${output}" "${want}"; return 1; }
  done
}
