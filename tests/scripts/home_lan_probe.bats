#!/usr/bin/env bats
# bin/home-lan-probe: succeeds only when the host at <ip> presents the expected
# RSA host key. ssh-keyscan is a stub reached through _SSH_KEYSCAN_BIN, so no
# test touches the network; the real ssh-keygen parses the stub's output.

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCRIPT="${REPO_ROOT}/bin/home-lan-probe"

  ssh-keygen -q -t rsa -b 2048 -N '' -f "${BATS_TEST_TMPDIR}/k"
  ssh-keygen -q -t rsa -b 2048 -N '' -f "${BATS_TEST_TMPDIR}/other"
  FPR="$(ssh-keygen -lf "${BATS_TEST_TMPDIR}/k.pub" | awk '{print $2}')"
  OTHER_FPR="$(ssh-keygen -lf "${BATS_TEST_TMPDIR}/other.pub" | awk '{print $2}')"

  STUB="${BATS_TEST_TMPDIR}/keyscan-stub"
  cat > "${STUB}" << STUBEOF
#!/usr/bin/env bash
printf '%s\n' "\$*" > "${BATS_TEST_TMPDIR}/argv"
printf '%s %s\n' "\${!#}" "\$(cut -d' ' -f1,2 "${BATS_TEST_TMPDIR}/k.pub")"
STUBEOF
  chmod +x "${STUB}"
  export _SSH_KEYSCAN_BIN="${STUB}"
}

@test "matching fingerprint exits 0" {
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 0 ]
}

@test "different fingerprint exits 1" {
  run "${SCRIPT}" 192.0.2.10 "${OTHER_FPR}"
  [ "${status}" -eq 1 ]
}

@test "keyscan printing nothing exits 1" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "${STUB}"
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 1 ]
}

@test "keyscan printing garbage (ssh-keygen rc 255) exits 1" {
  printf '#!/usr/bin/env bash\nprintf "not a key\\n"\n' > "${STUB}"
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 1 ]
}

@test "nonexistent keyscan binary exits 1" {
  export _SSH_KEYSCAN_BIN="${BATS_TEST_TMPDIR}/does-not-exist"
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 1 ]
}

@test "non-executable keyscan binary exits 1" {
  chmod -x "${STUB}"
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 1 ]
}

@test "no arguments exits 2 with usage" {
  run "${SCRIPT}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *usage* ]]
}

@test "one argument exits 2" {
  run "${SCRIPT}" 192.0.2.10
  [ "${status}" -eq 2 ]
}

@test "three arguments exits 2" {
  run "${SCRIPT}" 192.0.2.10 "${FPR}" extra
  [ "${status}" -eq 2 ]
}

@test "stub output parses through real ssh-keygen and field 2 is what is compared" {
  out="$("${STUB}" -T 1 -t rsa 192.0.2.10 | ssh-keygen -lf - 2> /dev/null)"
  [ "$(printf '%s\n' "${out}" | awk '{print $2}')" = "${FPR}" ]
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 0 ]
  # Field 1 (key size) and the comment must not count as a match.
  run "${SCRIPT}" 192.0.2.10 "2048"
  [ "${status}" -eq 1 ]
}

@test "fingerprint with a trailing extra character exits 1" {
  run "${SCRIPT}" 192.0.2.10 "${FPR}x"
  [ "${status}" -eq 1 ]
}

@test "truncated fingerprint exits 1" {
  run "${SCRIPT}" 192.0.2.10 "${FPR%?}"
  [ "${status}" -eq 1 ]
}

@test "prefix-only fingerprint exits 1" {
  run "${SCRIPT}" 192.0.2.10 "SHA256:"
  [ "${status}" -eq 1 ]
}

@test "glob fingerprint exits 1 (right-hand side is compared literally)" {
  run "${SCRIPT}" 192.0.2.10 '*'
  [ "${status}" -eq 1 ]
}

@test "keyscan is called with exactly -T 1 -t rsa <ip>" {
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/argv")" = "-T 1 -t rsa 192.0.2.10" ]
}

@test "empty keyscan output with an empty fingerprint exits 1" {
  printf '#!/usr/bin/env bash\nexit 0\n' > "${STUB}"
  run "${SCRIPT}" 192.0.2.10 ""
  [ "${status}" -eq 1 ]
}

@test "only the first key line is compared (matching key second exits 1)" {
  cat > "${STUB}" << STUBEOF
#!/usr/bin/env bash
printf '%s %s\n' "\${!#}" "\$(cut -d' ' -f1,2 "${BATS_TEST_TMPDIR}/other.pub")"
printf '%s %s\n' "\${!#}" "\$(cut -d' ' -f1,2 "${BATS_TEST_TMPDIR}/k.pub")"
STUBEOF
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 1 ]
}

@test "an ed25519 key at the right IP is not accepted" {
  # Fixed public-key literal: no ed25519 key is generated anywhere in the suite.
  cat > "${STUB}" << STUBEOF
#!/usr/bin/env bash
printf '%s\n' "\$*" > "${BATS_TEST_TMPDIR}/argv"
printf '%s\n' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINO7q0osgW75UMDI/oPQHwNKfVSb6mdefwN4zEQA7LIe'
STUBEOF
  run "${SCRIPT}" 192.0.2.10 "SHA256:ng/HWNyh2AZ1gm9iMy1Vd59+VFq8Sx00SJ6Uh3a7qfY"
  [ "${status}" -eq 1 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/argv")" = "-T 1 -t rsa 192.0.2.10" ]
}

@test "a non-RSA first line with the matching RSA key second exits 1" {
  # Fixed public-key literal: no ed25519 key is generated anywhere in the suite.
  cat > "${STUB}" << STUBEOF
#!/usr/bin/env bash
printf '%s\n' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINO7q0osgW75UMDI/oPQHwNKfVSb6mdefwN4zEQA7LIe'
printf '%s %s\n' "\${!#}" "\$(cut -d' ' -f1,2 "${BATS_TEST_TMPDIR}/k.pub")"
STUBEOF
  run "${SCRIPT}" 192.0.2.10 "${FPR}"
  [ "${status}" -eq 1 ]
}
