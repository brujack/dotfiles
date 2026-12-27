#!/usr/bin/env bats
# Shape of .gitleaks.toml, which CI's secret-scan job and the pre-push hook read.
#
# Default-deny: every line that is not blank or a full-line comment must be one of
# the known lines below, in their order. gitleaks has many ways to scan less (no
# default rules, disabledRules, stopwords, path, rule-level or second allowlists,
# three TOML string forms), and a list of forbidden ones misses the next. A string
# that spans lines, or an array on one line, is refused too: write one entry per
# line. A real false positive needs a commit entry with a dated note, or a change
# here that names the exact value.
#
# Line patterns, not a TOML parser: macOS's non-interactive python3 is 3.9, which
# has no tomllib.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  CFG="${REPO_ROOT}/.gitleaks.toml"
  FPR="$(bash -c 'source "$1"; printf "%s" "${REX_GPG_FPR}"' _ "${REPO_ROOT}/lib/constants.sh")"
  # A pattern here would widen the one allowlisted regex.
  [[ ${FPR} =~ ^[0-9A-F]{40}$ ]]
  # Cloudflare's apt signing key, spelled out so that a changed pin cannot widen this.
  CF_FPR="C068A2B5771775193CBE1F2F6E2DD2174FA1C3BA"
  EXPECTED='<title>
[extend]
useDefault = true
[allowlist]
<description>
commits = [
<commits>
]
regexes = [
<REX_GPG_FPR>
<CLOUDFLARE_GPG_FPR>
]'
}

# config_shape FILE: prints one word per line of FILE that can change a scan. A known
# line with a value becomes a <placeholder>, consecutive commits one <commits>; any
# other line is printed as it is. A line that is itself a placeholder is not TOML,
# and gitleaks refuses to load such a file.
config_shape() {
  local _line _last="" _word
  local _note='# .*[0-9]{4}-[0-9]{2}-[0-9]{2}'
  local _commit="^  \"[0-9a-f]{40}\", ${_note}" _regex="^  '''\\^${FPR}\\\$''', ${_note}"
  local _cf_regex="^  '''\\^${CF_FPR}\\\$''', ${_note}"
  while IFS= read -r _line || [[ -n ${_line} ]]; do
    # A comment holding a carriage return is kept: a parser may end the comment there.
    [[ ${_line} != *$'\r'* && ${_line} =~ ^[[:blank:]]*(#|$) ]] && continue
    _word="${_line}"
    if [[ ${_line} =~ ^title\ =\ \"[^\"\\]*\"$ ]]; then
      _word='<title>'
    elif [[ ${_line} =~ ^description\ =\ \"[^\"\\]*\"$ ]]; then
      _word='<description>'
    elif [[ ${_line} =~ ${_commit} ]]; then
      _word='<commits>'
    elif [[ ${_line} =~ ${_regex} ]]; then
      _word='<REX_GPG_FPR>'
    elif [[ ${_line} =~ ${_cf_regex} ]]; then
      _word='<CLOUDFLARE_GPG_FPR>'
    fi
    [[ ${_word} == '<commits>' && ${_last} == "${_word}" ]] || printf '%s\n' "${_word}"
    _last="${_word}"
  done < "$1"
}

# refused NAME OLD NEW: the shape check must reject the shipped config with its first
# OLD replaced by NEW. Bash, not sed: BSD sed writes "\n" in a replacement as "n".
refused() {
  local _cfg _out="${BATS_TEST_TMPDIR}/cfg"
  _cfg="$(< "${CFG}")"
  if [[ ${_cfg} != *"$2"* ]]; then
    printf '%s: the config does not hold the text to replace\n' "$1"
    return 1
  fi
  printf '%s\n' "${_cfg/"$2"/"$3"}" > "${_out}"
  if [ "$(config_shape "${_out}")" = "${EXPECTED}" ]; then
    printf '%s: accepted\n' "$1"
    return 1
  fi
}

@test ".gitleaks.toml holds only the default rules, dated commits and two anchored key fingerprints" {
  run config_shape "${CFG}"
  [ "${output}" = "${EXPECTED}" ]
}

@test "another allowlisted string is refused, in every form and with a ' #' in it" {
  local _nl=$'\n' _key="'''^${FPR}\$'''," _open='regexes = ['
  refused "literal with ' #'" "${_open}" "${_open}${_nl}  'gh|\\ x #'," || return 1
  refused "literal" "${_open}" "${_open}${_nl}  'ghp_.*'," || return 1
  refused "basic" "${_open}" "${_open}${_nl}  \"ghp_.*\"," || return 1
  refused "multi-line" "${_open}" "${_open}${_nl}  '''ghp_.*'''," || return 1
  refused "beside the fingerprint" "${_key}" "${_key} 'ghp_.*'," || return 1
  refused "inside the fingerprint" "${_key}" "'''^${FPR}\$|ghp_'''," || return 1
  refused "beside a commit" '27c6fd",' '27c6fd", "HEAD",' || return 1
}

@test "every other way to scan less is refused" {
  local _nl=$'\n' _use='useDefault = true' _first='commits = ['
  refused "no default rules" "${_use}" 'useDefault = false' || return 1
  refused "default rules missing" "${_use}" '' || return 1
  refused "disabledRules" "${_use}" "${_use}${_nl}disabledRules = [\"generic-api-key\"]" || return 1
  refused "paths" "${_first}" "paths = [\"tests/\"]${_nl}${_first}" || return 1
  refused "indented paths" "${_first}" "  paths = [\"tests/\"]${_nl}${_first}" || return 1
  refused "stopwords" "${_first}" "stopwords = [\"token\"]${_nl}${_first}" || return 1
  refused "regexTarget" "${_first}" "regexTarget = \"line\"${_nl}${_first}" || return 1
  refused "second allowlist" '[allowlist]' "[[allowlists]]${_nl}paths = [\".\"]${_nl}[allowlist]" || return 1
  refused "rule-level allowlist" '[allowlist]' "[[rules]]${_nl}id = \"generic-api-key\"${_nl}[allowlist]" || return 1
  refused "after a carriage return in a comment" '# No path' $'# No\rpaths = ["."] # path' || return 1
}

@test "an undated or unanchored entry is refused" {
  local _key="'''^${FPR}\$''',"
  refused "commit without a date" 'by the operator 2026-11-22' 'by the operator' || return 1
  refused "commit without a note" '27c6fd", #' $'27c6fd",\n#' || return 1
  refused "fingerprint without a date" 'added 2026-11-28' 'added' || return 1
  refused "no start anchor" "${_key}" "'''${FPR}\$'''," || return 1
  refused "no end anchor" "${_key}" "'''^${FPR}'''," || return 1
  _key="'''^${CF_FPR}\$''',"
  refused "second fingerprint without a date" 'added 2026-12-27' 'added' || return 1
  refused "second fingerprint, no start anchor" "${_key}" "'''${CF_FPR}\$'''," || return 1
  refused "second fingerprint, no end anchor" "${_key}" "'''^${CF_FPR}'''," || return 1
}

@test "a string opened on a known line, or an unterminated last line, is refused" {
  local _key="  '''^${FPR}\$'''," _desc
  _desc="$(command grep '^description = ' "${CFG}")"
  refused "title opens a string" 'title = "dotfiles gitleaks config"' 'title = """' || return 1
  refused "title in a literal" 'title = "dotfiles gitleaks config"' "title = '''title = \"a\"" || return 1
  refused "description opens a string" "${_desc}" 'description = """' || return 1
  refused "description in a literal" "${_desc}" "description = '''description = \"a\"" || return 1
  refused "before the fingerprint" "${_key}" "  'ghp_.*',${_key}" || return 1
  refused "a bare placeholder word" "${_desc}" 'description' || return 1
  printf 'paths = ["."]' | cat "${CFG}" - > "${BATS_TEST_TMPDIR}/last"
  [ "$(config_shape "${BATS_TEST_TMPDIR}/last")" != "${EXPECTED}" ]
}
