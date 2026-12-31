#!/usr/bin/env bats
# setup_env.sh must refuse to run as root. A `sudo ./setup_env.sh -t setup_user`
# leaves root-owned files in the operator's home; later unprivileged runs then
# fail with "Permission denied" far from the cause.

setup() {
  load "${BATS_TEST_DIRNAME}/../helpers/common.bash"
  load_mocks
  # Inert failure mode: with brew missing, a setup or update run that gets past
  # the guard stops at the Homebrew check instead of starting real work. doctor
  # skips that check, so its test also stubs ggshield, which calls the network.
  export MOCK_WHICH_MISSING=brew
  SETUP_ENV="${BATS_TEST_DIRNAME}/../../setup_env.sh"
}

teardown() {
  assert_no_real_root_paths
}

@test "setup_env.sh run as root exits 1 and says to re-run without sudo" {
  export MOCK_ID_U=0
  run bash "${SETUP_ENV}" -t setup_user
  [ "$status" -eq 1 ]
  [[ "$output" == *"must not run as root"* ]]
  [[ "$output" == *"without sudo"* ]]
  [[ "$output" != *"Homebrew not found"* ]]
}

@test "setup_env.sh run as root names root before an old bash" {
  # sudo can replace PATH (secure_path) and so select an old bash; the bash
  # message would then send the operator to the wrong remedy.
  export MOCK_ID_U=0 _OVERRIDE_BASH_MAJOR=3
  run bash "${SETUP_ENV}" -t update
  [ "$status" -eq 1 ]
  [[ "$output" == *"must not run as root"* ]]
  [[ "$output" != *"bash 5+ required"* ]]
}

@test "setup_env.sh -t doctor is refused as root too" {
  # doctor skips the Homebrew check, so without the guard it would run.
  export MOCK_ID_U=0
  GGSHIELD_BIN="${REPO_ROOT}/tests/stubs/ggshield-stub" run bash "${SETUP_ENV}" -t doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"must not run as root"* ]]
  [ "${#lines[@]}" -eq 2 ]
}

@test "setup_env.sh run as a normal user passes the root guard" {
  export MOCK_ID_U=501
  run bash "${SETUP_ENV}" -t setup_user
  [ "$status" -eq 1 ]
  [[ "$output" != *"must not run as root"* ]]
  [[ "$output" == *"Homebrew not found"* ]]
}

@test "sourcing setup_env.sh as root does not exit the caller" {
  export MOCK_ID_U=0
  run bash -c 'source "$1" && printf "still here\n"' _ "${SETUP_ENV}"
  [ "$status" -eq 0 ]
  [[ "$output" == *"still here"* ]]
  [[ "$output" != *"must not run as root"* ]]
}
