# Finds `[ A ] && [ B ]` written as a statement, for scripts/check-bats-and-lists.sh.
#
# Prints "<file>:<line>: <text>" per finding, then a remedy line, and exits 1; prints nothing
# and exits 0 when there is none. Only POSIX awk: macOS ships the one-true-awk.

# strip(s): s without comment, with every quoted string, escape and ${...} as one letter.
# A backslash that ends the line stays, as the continuation mark. An unclosed quote runs to the
# end of the line.
function strip(s,    i, n, c, out, quote) {
  n = length(s); out = ""; quote = ""
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (quote == "\047") { if (c == quote) quote = ""; continue }
    if (c == "\\") {
      if (i == n) { if (quote == "") out = out c; continue }
      i++
      if (quote == "") out = out "x"
      continue
    }
    if (quote != "") { if (c == quote) quote = ""; continue }
    if (c == "\"" || c == "\047") { quote = c; out = out "q"; continue }
    if (c == "#" && (out == "" || out ~ /[ \t;]$/)) break
    out = out c
  }
  while (match(out, /\$\{[^{}]*\}/)) out = substr(out, 1, RSTART - 1) "v" substr(out, RSTART + RLENGTH)
  return out
}

# joined(s): 1 when the stripped statement s is nothing but [ ] and [[ ]] joined by &&, with or
# without { } around it.
function joined(s) {
  gsub(/\[:[a-z]+:\]/, "c", s)
  while (match(s, /\[\[[ \t]([^]]|\][^]])*\]?[ \t]\]\]/)) s = substr(s, 1, RSTART - 1) "T" substr(s, RSTART + RLENGTH)
  while (match(s, /\[[ \t][^]]*[ \t]\]/)) s = substr(s, 1, RSTART - 1) "T" substr(s, RSTART + RLENGTH)
  gsub(/[ \t]+/, "", s)
  sub(/^\{/, "", s)
  sub(/;?\}?$/, "", s)
  return s ~ /^!*T(&&!*T)+$/
}

function finish() {
  if (code != "" && joined(code)) {
    printf "%s:%d: %s\n", file, start, text
    bad++
  }
  code = ""; text = ""; open_and = 0
}

FNR == 1 { finish(); file = FILENAME }

{
  # Most lines hold no && and continue nothing.
  if (code == "" && $0 !~ /&&/ && $0 !~ /\\$/) next
  line = strip($0)
  # After a trailing && the shell skips blank lines and comments, so the list goes on.
  if (open_and && line ~ /^[ \t]*$/) next
  if (code == "") start = FNR
  shown = $0
  sub(/^[ \t]+/, "", shown)
  text = text (text == "" ? "" : " ") shown
  open_and = (line ~ /&&[ \t]*$/)
  more = (open_and || line ~ /\\$/)
  sub(/\\$/, "", line)
  code = code " " line
  if (!more) finish()
}

END {
  finish()
  if (bad) {
    printf "check-bats-and-lists: %d joined check(s): bats ignores a false left side unless the line is the last of its test. Write two lines, or one [[ A && B ]].\n", bad
    exit 1
  }
}
