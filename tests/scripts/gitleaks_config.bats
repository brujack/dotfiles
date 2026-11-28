#!/usr/bin/env bats
# Shape of .gitleaks.toml, which CI's secret-scan job reads.
#
# A config without `[extend] useDefault = true` loads zero rules, so the scan
# passes on any secret. A path allowlist suppresses every finding under it;
# measured 2026-11-22 over the full history with gitleaks 8.30.1, the four that
# existed suppressed nothing, so the config carries none and a real false
# positive must be allowlisted narrowly, with a reason, when it appears.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  CFG="${REPO_ROOT}/.gitleaks.toml"
}

@test "gitleaks config extends the default rule set" {
  command grep -qE '^\[extend\]' "${CFG}"
  command grep -qE '^useDefault[[:space:]]*=[[:space:]]*true' "${CFG}"
}

@test "gitleaks config allowlists no paths" {
  [ -f "${CFG}" ]
  ! command grep -qE '^[[:space:]]*paths[[:space:]]*=' "${CFG}"
}

@test "every allowlisted commit carries a dated note" {
  local _sha _n=0
  while IFS= read -r _sha; do
    _n=$((_n + 1))
    command grep -qE "\"${_sha}\",[[:space:]]*#.*[0-9]{4}-[0-9]{2}-[0-9]{2}" "${CFG}"
  done < <(command grep -oE '"[0-9a-f]{40}"' "${CFG}" | tr -d '"')
  [ "${_n}" -gt 0 ]
}

# A public key fingerprint matches gitleaks' generic-api-key rule (40 hex
# characters beside a key-like word). The only value allowlisted that way is
# Superlogical's signing key, and the entry must stay that exact value, anchored,
# so it can never widen into a pattern that suppresses a real secret. TOML has
# three string forms and gitleaks honours rule-level allowlists and stopwords
# too, so this reads the comment-stripped config: one `regexes` key, no other
# allowlist shape anywhere, and exactly one string of any form in that array.
# Plain grep, not tomllib: macOS's non-interactive python3 is 3.9.
@test "the only allowlisted regex is the anchored REX_GPG_FPR, with a dated note" {
  local _fpr _code _block _lits
  _fpr="$(bash -c 'source "$1"; printf "%s" "${REX_GPG_FPR}"' _ "${REPO_ROOT}/lib/constants.sh")"
  [[ ${_fpr} =~ ^[0-9A-F]{40}$ ]]
  _code="$(sed -E 's/[[:space:]]+#.*$//; /^[[:space:]]*#/d' "${CFG}")"
  [ "$(printf '%s\n' "${_code}" | command grep -oE '(^|[^A-Za-z_])regexes([^A-Za-z_]|$)' | wc -l)" -eq 1 ]
  # Not `! grep`: bats does not fail a test on a negated command that is not last.
  [ -z "$(printf '%s\n' "${_code}" | command grep -E 'stopwords|allowlists|\[\[[[:space:]]*rules' || true)" ]
  _block="$(printf '%s\n' "${_code}" | awk '/regexes[[:space:]]*=/{f=1} f{print} f&&/\][[:space:]]*$/{exit}')"
  _lits="$(printf '%s\n' "${_block}" | command grep -oE "'''[^']*'''|'[^']*'|\"[^\"]*\"")"
  [ "$(printf '%s\n' "${_lits}" | command grep -c .)" -eq 1 ]
  [ "${_lits}" = "'''^${_fpr}\$'''" ]
  command grep -qE "^[[:space:]]*'''\^${_fpr}\\\$''',[[:space:]]*#.*[0-9]{4}-[0-9]{2}-[0-9]{2}" "${CFG}"
}
