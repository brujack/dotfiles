#!/usr/bin/env bats

# keys/ssh holds public keys only, and every one must be RSA >= 4096, so a weak
# key cannot slip into the registry unnoticed (R12). The shared keys that predate
# the per-machine ones are retired and must not come back (V7).

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
}

# registry_failures <dir>: print one line per violation, return 1 if any.
registry_failures() {
  local dir="${1}" f name line bits type found=0
  for f in "${dir}"/*.pub; do
    [[ -e "${f}" ]] || continue
    name="${f##*/}"
    if ! line="$(ssh-keygen -lf "${f}" 2>/dev/null)"; then
      printf 'unparseable: %s\n' "${name}"
      found=1
      continue
    fi
    # One key per file: bits and type below are read from a single line, so a
    # second key would otherwise hide behind the first.
    if [[ "$(printf '%s\n' "${line}" | wc -l)" -ne 1 ]]; then
      printf 'more than one key: %s\n' "${name}"
      found=1
      continue
    fi
    bits="${line%% *}"
    type="${line##* (}"
    type="${type%)}"
    if [[ "${type}" != "RSA" || "${bits}" -lt 4096 ]]; then
      printf 'weak key: %s (%s %s)\n' "${name}" "${bits}" "${type}"
      found=1
    fi
  done
  return "${found}"
}

@test "registry: every key in keys/ssh passes the policy" {
  run registry_failures "${REPO_ROOT}/keys/ssh"
  [[ "${status}" -eq 0 ]]
  [[ -z "${output}" ]]
}

@test "registry: no shared key file remains" {
  local f
  for f in "${REPO_ROOT}"/keys/ssh/legacy-shared.*; do
    [[ ! -e "${f}" ]] || { printf 'still there: %s\n' "${f##*/}"; return 1; }
  done
  # The glob above proves nothing if the directory moved.
  [[ -f "${REPO_ROOT}/keys/ssh/claude.fleet.pub" ]]
}

@test "registry rejects an ed25519 key" {
  mkdir -p "${BATS_TEST_TMPDIR}/ed"
  ssh-keygen -q -t ed25519 -N '' -f "${BATS_TEST_TMPDIR}/ed/k"
  mv "${BATS_TEST_TMPDIR}/ed/k.pub" "${BATS_TEST_TMPDIR}/ed/x.fleet.pub"
  rm -f "${BATS_TEST_TMPDIR}/ed/k"
  run registry_failures "${BATS_TEST_TMPDIR}/ed"
  [[ "${status}" -ne 0 ]]
  [[ "${output}" == *"x.fleet.pub"* ]]
}

@test "registry rejects a 2048-bit RSA key" {
  mkdir -p "${BATS_TEST_TMPDIR}/rsa"
  ssh-keygen -q -t rsa -b 2048 -N '' -f "${BATS_TEST_TMPDIR}/rsa/k"
  mv "${BATS_TEST_TMPDIR}/rsa/k.pub" "${BATS_TEST_TMPDIR}/rsa/x.fleet.pub"
  rm -f "${BATS_TEST_TMPDIR}/rsa/k"
  run registry_failures "${BATS_TEST_TMPDIR}/rsa"
  [[ "${status}" -ne 0 ]]
  [[ "${output}" == *"x.fleet.pub"* ]]
}

@test "registry rejects an unparseable key file" {
  mkdir -p "${BATS_TEST_TMPDIR}/bad"
  printf 'not a key\n' > "${BATS_TEST_TMPDIR}/bad/x.fleet.pub"
  run registry_failures "${BATS_TEST_TMPDIR}/bad"
  [[ "${status}" -ne 0 ]]
}

@test "registry rejects a file holding more than one key" {
  mkdir -p "${BATS_TEST_TMPDIR}/multi"
  ssh-keygen -q -t rsa -b 4096 -N '' -f "${BATS_TEST_TMPDIR}/strong"
  ssh-keygen -q -t rsa -b 2048 -N '' -f "${BATS_TEST_TMPDIR}/weak"
  cat "${BATS_TEST_TMPDIR}/strong.pub" "${BATS_TEST_TMPDIR}/weak.pub" > "${BATS_TEST_TMPDIR}/multi/x.fleet.pub"
  run registry_failures "${BATS_TEST_TMPDIR}/multi"
  [[ "${status}" -ne 0 ]]
  [[ "${output}" == *"x.fleet.pub"* ]]
}
