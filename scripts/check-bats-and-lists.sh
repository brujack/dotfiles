#!/usr/bin/env bash
# Refuses `[ A ] && [ B ]` written as a statement in a bats file.
#
#   check-bats-and-lists.sh <file.bats>...
#
# bats fails a test through errexit, and errexit ignores every command of an AND-OR list but
# the last. So a false A fails the test only when the list happens to be the test's last
# command; anywhere else the check does nothing, and nothing says so. shellcheck has no code
# for it. The rule does not ask where the line sits, because one added line below turns a
# working check into a dead one: write two lines, or one `[[ A && B ]]`.
#
# Accepted: conditions (if, while, until), lists that end in `|| ...`, and lists that end in a
# command that is not a check (`[ A ] && touch x`). Quoted text and comments are ignored. The
# scan reads one statement per line, joined across a trailing `&&`; a string that spans lines
# is read as code, so a script inside one follows the rule too.
#
# Exit 0 clean, 1 findings, 2 no files or an unreadable file (never a pass).

set -o pipefail

if [[ $# -eq 0 ]]; then
  printf 'check-bats-and-lists: no files given -- refusing to report a pass over nothing\n' >&2
  exit 2
fi
for _file in "$@"; do
  [[ -f ${_file} && -r ${_file} ]] || {
    printf 'check-bats-and-lists: cannot read %s\n' "${_file}" >&2
    exit 2
  }
done

awk '
  # reduce(s): escapes, quoted text and the comment gone, every [ ] and [[ ]] turned into T.
  function reduce(s) {
    gsub(/\\./, "x", s)
    gsub(/"[^"]*"/, "q", s)
    gsub(/\047[^\047]*\047/, "q", s)
    sub(/(^|[ \t])#.*$/, "", s)
    while (match(s, /\[\[ ([^]]|\][^]])* \]\]/)) s = substr(s, 1, RSTART - 1) "T" substr(s, RSTART + RLENGTH)
    while (match(s, /\[ [^]]* \]/)) s = substr(s, 1, RSTART - 1) "T" substr(s, RSTART + RLENGTH)
    gsub(/[ \t]+/, " ", s)
    sub(/^ ?(\{ )?/, "", s)
    sub(/ ?;?( ?\})? ?$/, "", s)
    return s
  }
  FNR == 1 { held = "" }
  {
    line = held $0
    if (held == "") start = FNR
    held = ""
    if (line ~ /&&[ \t]*\\?$/) { sub(/\\$/, "", line); held = line " "; next }
    if (reduce(line) ~ /^(! )*T( && (! )*T)+$/) {
      text = line
      gsub(/^[ \t]+/, "", text)
      printf "%s:%d: %s\n", FILENAME, start, text
      bad++
    }
  }
  END {
    if (bad) {
      printf "check-bats-and-lists: %d joined check(s): bats ignores a false left side unless the line is the last of its test. Write two lines, or one [[ A && B ]].\n", bad
      exit 1
    }
  }
' "$@" || exit 1
printf 'check-bats-and-lists: OK (%s files)\n' "$#"
