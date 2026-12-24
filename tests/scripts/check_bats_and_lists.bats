#!/usr/bin/env bats
# scripts/check-bats-and-lists.sh: refuses `[ A ] && [ B ]` as a statement in a bats file.

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  # The make tests below set their own; CI exports REQUIRE_TOOLS=1 for the whole job.
  unset MAKEFLAGS MFLAGS MAKELEVEL JOBS REQUIRE_TOOLS
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCANNER="${REPO_ROOT}/scripts/check-bats-and-lists.sh"
  FIX="${BATS_TEST_TMPDIR}/fix.bats"
}

# fixture <line...>: a bats file with the lines as one test's body, after two leading lines.
fixture() {
  printf '%s\n' '#!/usr/bin/env bats' '@test "t" {' "$@" '}' > "${FIX}"
}

@test "premise: bats ignores a false A in a non-final A && B, and sees it on its own line" {
  fixture '  [ 1 -eq 2 ] && [ 1 -eq 1 ]' '  true'
  run bats "${FIX}"
  [ "${status}" -eq 0 ]
  fixture '  [ 1 -eq 2 ]' '  [ 1 -eq 1 ]' '  true'
  run bats "${FIX}"
  [ "${status}" -eq 1 ]
}

@test "a line that is only joined checks is refused, with its line and a remedy" {
  local line
  for line in \
    '  [ 1 -eq 1 ] && [ 1 -eq 1 ]' \
    '  [[ a == a ]] && [[ b == b ]]' \
    '  [ -n "${a}" ] && [[ b == b ]]' \
    '  ! [ -e x ] && [ -n y ]' \
    '  [ -n x ] && ! [ -e y ]' \
    '  [ -n a ]  &&  [ -n b ] && [ -n c ]' \
    '  [ -n a ] && [ -n b ]   # both are set' \
    '  [ -n a ] && [ -n b ];' \
    '  { [ -n a ] && [ -n b ]; }' \
    $'\t[ -n a ] && [ -n b ]' \
    '  [ -n a ]&&[ -n b ]' \
    '  [ "a\"]" = b ] && [ -n c ]' \
    '  [ "$a" = \" ] && [ -n "$b" ]' \
    '  [ "${a[0]}" = b ] && [ -n c ]' \
    '  [ ${a[0]} = b ] && [ -n c ]' \
    '  [ ${#lines[@]} -eq 2 ] && [ -n c ]' \
    "  [ \"\$a\" = 'x]' ] && [ -n c ]" \
    "  [ \"\$a\" = '\"' ] && [ -n \"\$b\" ]" \
    "  [ \"\$a\" = '\\' ] && [ -n c ]" \
    '  [[ $# -gt 0 ]] && [ ${#a} -gt 0 ]' \
    '  [[ $a == [xy]z ]] && [[ -n c ]]' \
    '  [[ $a == *[0-9] ]] && [[ -n c ]]' \
    '  [ -n c ] && [[ $a != *[!0-9] ]]' \
    '  [[ "$a" =~ ^[[:digit:]]+$ ]] && [[ -n $b ]]' \
    '  [[ a == a && b == b ]] && [ -n c ]'; do
    fixture "${line}"
    run bash "${SCANNER}" "${FIX}"
    [ "${status}" -eq 1 ] || { printf 'accepted: %s\n' "${line}"; return 1; }
    [[ "${output}" == *"${FIX}:3: "* ]] || { printf 'no location: %s\n' "${line}"; return 1; }
    [[ "${output}" == *'two lines'* ]]
  done
}

@test "a joined check continued on the next line is refused at its first line" {
  fixture '  [ -n a ] &&' '    [ -n b ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:3: "* ]]
  fixture '  [ -n a ] && \' '    [ -n b ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:3: "* ]]
  fixture '  [ -n a ] \' '    && [ -n b ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:3: "* ]]
  fixture '  [ -n a ] &&' '    # why' '' '    [ -n b ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:3: "* ]]
  fixture '  [ -n a ] && # why' '    [ -n b ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:3: "* ]]
}

@test "a finished list or a comment never hides or moves the next finding" {
  fixture '  [ -n a ] &&' '    touch x' '  [ -n b ] && [ -n c ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [ "$(printf '%s\n' "${output}" | command grep -c '\.bats:')" -eq 1 ]
  [[ "${output}" == *"${FIX}:5: [ -n b ] && [ -n c ]"* ]]
  fixture '  # chain with &&' '  [ -n b ] && [ -n c ]'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:4: "* ]]
}

@test "a blank line ends a statement that a backslash continued" {
  fixture '  [ -n a ] && [ -n b ] \' '' '  touch x'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"${FIX}:3: "* ]]
}

@test "a list left open at the end of a file does not join the next file" {
  printf '  [ -n a ] &&\n' > "${BATS_TEST_TMPDIR}/open.bats"
  printf '  [ -n b ]\n' > "${BATS_TEST_TMPDIR}/next.bats"
  run bash "${SCANNER}" "${BATS_TEST_TMPDIR}/open.bats" "${BATS_TEST_TMPDIR}/next.bats"
  [ "${status}" -eq 0 ]
  printf '  [ -n a ] && [ -n b ] &&\n' > "${BATS_TEST_TMPDIR}/open.bats"
  printf '  [ -n c ] && [ -n d ]\n' > "${BATS_TEST_TMPDIR}/next.bats"
  run bash "${SCANNER}" "${BATS_TEST_TMPDIR}/open.bats" "${BATS_TEST_TMPDIR}/next.bats"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"next.bats:1: "* ]]
  printf '  [ -n a ] && [ -n b ] \\\n' > "${BATS_TEST_TMPDIR}/open.bats"
  run bash "${SCANNER}" "${BATS_TEST_TMPDIR}/open.bats"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"open.bats:1: "* ]]
}

@test "a line that holds anything more, or one [[ A && B ]], is accepted" {
  local line
  for line in \
    '  [[ a == a && b == b ]]' \
    '  if [ -n a ] && [ -n b ]; then true; fi' \
    '  while [ -n a ] && [ -n b ]; do break; done' \
    '  until [ -n a ] && [ -n b ]; do :; done' \
    '  [ -n a ] && [ -n b ] || return 1' \
    '  [ -n a ] && [ -n b ] && touch x' \
    '  [ -n a ] && touch x' \
    '  [ -n a ] && grep -q x f' \
    '  _both() { [ -n a ] && [ -n b ]; }' \
    '  _both() { local x="$1"; [ -n "$x" ] && [ -f "$x" ]; }' \
    '  { [ -n a ] && [ -n b ]; } || return 1' \
    '  { [ -n a ] && [ -n b ]; } && touch x' \
    '  while read -r l; [ -n a ] && [ -n b ]; do :; done' \
    '  [ -n a ] && [ -n b ]; true' \
    '  for i in 1 2; do [ "$i" -eq 2 ] && [ 1 -eq 1 ]; done' \
    '  if [ -n a ] && [ -n b ]' \
    '  echo "[ -n a ] && [ -n b ]"' \
    '  true # [ -n a ] && [ -n b ]' \
    '  [ -n a ] || [ -n b ]' \
    '  # [ -n a ] && [ -n b ]' \
    "  run bash -c '[ -n a ] && [ -n b ]'" \
    '  [[ "${output}" == *"[ -n a ] && [ -n b ]"* ]]' \
    '  [ -n a ]'; do
    fixture "${line}"
    run bash "${SCANNER}" "${FIX}"
    [ "${status}" -eq 0 ] || { printf 'refused: %s\n%s\n' "${line}" "${output}"; return 1; }
  done
}

@test "a || on a continuation line handles the failure" {
  fixture '  [ -n a ] && [ -n b ] \' '    || return 1'
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 0 ]
}

@test "a line with a byte that is not UTF-8 is still read" {
  printf '  [ "$a" = "\377" ] && [ -n b ]\n' > "${FIX}"
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *'fix.bats:1: '* ]]
}

@test "every offending line of every file is reported" {
  fixture '  [ -n a ] && [ -n b ]' '  true' '  [ -n c ] && [ -n d ]'
  cp "${FIX}" "${BATS_TEST_TMPDIR}/second.bats"
  run bash "${SCANNER}" "${FIX}" "${BATS_TEST_TMPDIR}/second.bats"
  [ "${status}" -eq 1 ]
  [ "$(printf '%s\n' "${output}" | command grep -cE '\.bats:(3|5): ')" -eq 4 ]
}

@test "no files, or a file that cannot be read, is an error and never a pass" {
  run bash "${SCANNER}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *'no files'* ]]
  fixture '  true'
  run bash "${SCANNER}" "${FIX}" "${BATS_TEST_TMPDIR}/absent.bats"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *'absent.bats'* ]]
  run bash "${SCANNER}" "${BATS_TEST_TMPDIR}"
  [ "${status}" -eq 2 ]
  [ "$(id -u)" -eq 0 ] && skip "root reads every file"
  chmod 000 "${FIX}"
  run bash "${SCANNER}" "${FIX}"
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"cannot read ${FIX}"* ]]
}

@test "the repo's own bats files are clean, and the count is not zero" {
  cd "${REPO_ROOT}" || return 1
  local files
  read -ra files <<< "$(make -s --no-print-directory print-BATS_FILES)"
  run bash "${SCANNER}" "${files[@]}"
  [ "${status}" -eq 0 ]
  [[ "${output}" =~ OK\ \(([0-9]+)\ files\) ]]
  [ "${BASH_REMATCH[1]}" -gt 100 ]
}

@test "make lint runs the scanner and fails on what it finds" {
  local stub="${BATS_TEST_TMPDIR}/scanner.sh"
  printf '#!/usr/bin/env bash\nprintf "scanner ran with %%s files\\n" "$#"\nexit 1\n' > "${stub}"
  cd "${REPO_ROOT}" || return 1
  run make --no-print-directory lint "BATS_AND_SCANNER=${stub}" SHELLCHECK= ZSH_FILES=.zshenv SHELL_FILES=scripts/pre-push
  [ "${status}" -ne 0 ]
  [[ "${output}" =~ scanner\ ran\ with\ [1-9][0-9]+\ files ]]
}

@test "with every other tool present, REQUIRE_TOOLS=1 fails lint for each absent scanner alone" {
  command -v shellcheck > /dev/null || skip "shellcheck is not installed"
  cd "${REPO_ROOT}" || return 1
  local var
  for var in BATS_AND_SCANNER LIB_TRAP_SCANNER; do
    run env REQUIRE_TOOLS=1 make --no-print-directory lint "${var}=${BATS_TEST_TMPDIR}/absent.sh" SHELLCHECK=1 SHELL_FILES=scripts/pre-push BATS_FILES=tests/makefile_scope.bats ZSH_FILES=.zshenv
    [ "${status}" -ne 0 ] || { printf 'passed without %s\n%s\n' "${var}" "${output}"; return 1; }
    [[ "${output}" == *'absent.sh missing and REQUIRE_TOOLS=1'* ]]
  done
  run env REQUIRE_TOOLS=1 make --no-print-directory lint SHELLCHECK=1 SHELL_FILES=scripts/pre-push BATS_FILES=tests/makefile_scope.bats ZSH_FILES=.zshenv
  [ "${status}" -eq 0 ]
}
