#!/usr/bin/env bash
# Refuses `[ A ] && [ B ]` written as a statement in a bats file.
#
#   check-bats-and-lists.sh <file.bats>...
#
# bats fails a test through errexit, and errexit ignores every command of an AND-OR list but
# the last. So a false A fails the test only when the list happens to be the test's last
# command; anywhere else that condition does nothing, and nothing says so. shellcheck has no
# code for it. The rule does not ask where the line sits, because one added line below turns a
# working check into a dead one: write two lines, or one `[[ A && B ]]`.
#
# Refused: a statement made only of [ ] and [[ ]] joined by &&, over several lines too.
# Accepted: conditions (if, while, until), lists with a ||, a one-line function body, and any
# list that holds another command. That last one can hide a dead check as well
# (`[ A ] && grep -q x f`): this scan does not judge it, because `[ A ] && touch x` is fine.
# Quoted text and comments are not read. Inside a string that spans lines, its inner lines are
# read as code; the lines where it opens and closes are read only up to the open quote.
#
# Exit 0 clean, 1 findings, 2 no files or an unreadable file (never a pass).

_bats_and_lists_main() {
  local _file _awk
  _awk="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/bats_and_lists.awk"
  if [[ $# -eq 0 ]]; then
    printf 'check-bats-and-lists: no files given -- refusing to report a pass over nothing\n' >&2
    return 2
  fi
  for _file in "${_awk}" "$@"; do
    [[ -f ${_file} && -r ${_file} ]] || {
      printf 'check-bats-and-lists: cannot read %s\n' "${_file}" >&2
      return 2
    }
  done
  awk -f "${_awk}" "$@" || return 1
  printf 'check-bats-and-lists: OK (%s files)\n' "$#"
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
_bats_and_lists_main "$@"
