#!/usr/bin/env bats
# scripts/check-bats-and-lists.sh: refuses `[ A ] && [ B ]` as a statement in a bats file.

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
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

@test "every spelling of a joined check is refused, with its line and a remedy" {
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
    $'\t[ -n a ] && [ -n b ]'; do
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
}

@test "conditions, actions, handled failures and one [[ A && B ]] are accepted" {
  local line
  for line in \
    '  [[ a == a && b == b ]]' \
    '  if [ -n a ] && [ -n b ]; then true; fi' \
    '  while [ -n a ] && [ -n b ]; do break; done' \
    '  until [ -n a ] && [ -n b ]; do :; done' \
    '  [ -n a ] && [ -n b ] || return 1' \
    '  [ -n a ] && [ -n b ] && touch x' \
    '  [ -n a ] && touch x' \
    '  # [ -n a ] && [ -n b ]' \
    "  run bash -c '[ -n a ] && [ -n b ]'" \
    '  [[ "${output}" == *"[ -n a ] && [ -n b ]"* ]]' \
    '  [ -n a ]'; do
    fixture "${line}"
    run bash "${SCANNER}" "${FIX}"
    [ "${status}" -eq 0 ] || { printf 'refused: %s\n%s\n' "${line}" "${output}"; return 1; }
  done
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
