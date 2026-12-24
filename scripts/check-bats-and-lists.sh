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
# Refused: a line, with its continuation lines, that is nothing but [ ] and [[ ]] joined by &&,
# with or without { } around it. Heredoc bodies and the inner lines of a multi-line string are
# read as code too, so a stub script written there follows the same rule.
#
# This is a line scan, not a shell parser. It judges no line that holds anything more: several
# statements, a condition, a ||, a redirection, or another command. Some of those hide a dead
# check as well (`[ A ] && grep -q x f`, `[ A ] && [ B ]; true`), and it stays silent on them.
#
# Exit 0 clean, 1 findings, 2 no files or an unreadable file (never a pass).

_BATS_AND_LISTS_AWK="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/bats_and_lists.awk"

_bats_and_lists_main() {
  local _file
  if [[ $# -eq 0 ]]; then
    printf 'check-bats-and-lists: no files given -- refusing to report a pass over nothing\n' >&2
    return 2
  fi
  for _file in "${_BATS_AND_LISTS_AWK}" "$@"; do
    [[ -f ${_file} && -r ${_file} ]] || {
      printf 'check-bats-and-lists: cannot read %s\n' "${_file}" >&2
      return 2
    }
  done
  # C locale: macOS awk stops on a byte that is not valid UTF-8.
  LC_ALL=C awk -f "${_BATS_AND_LISTS_AWK}" "$@" || return 1
  printf 'check-bats-and-lists: OK (%s files)\n' "$#"
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
_bats_and_lists_main "$@"
