#!/usr/bin/env bats
#
# Verifies the Makefile's own ZSH_FILES/SHELL_FILES variables, not a
# re-derivation of the pathspec in the test — see the two `_make_print`
# helper vs. `_git_ls_clean` helper split below and the CLAUDE.md task
# writeup for why the completeness check must use an independently-derived
# regex rather than the same pathspec the Makefile uses.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  # tests/mocks/git and tests/mocks/make would otherwise shadow the real
  # binaries this suite needs to invoke for real (shell.md PATH-mock
  # shadowing pitfall) -- strip the mocks dir from PATH for every call below.
  CLEAN_PATH="$(printf "%s" "${PATH}" | tr ':' '\n' | grep -v "tests/mocks" | tr '\n' ':' | sed 's/:$//')"
  # Test isolation (tdd.md pitfall A): _make_print deliberately does NOT
  # strip these (see below) so the leaked-GIT_DIR test can prove the
  # Makefile's own env -u matters. Start every test from a known-clean
  # ambient state so an unrelated leak from whatever invoked bats can't
  # change what a "no GIT_DIR set" test observes.
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  # CI's test-shard and test-macos-shard export REQUIRE_TOOLS=1 for their own
  # make test; inherited here it turns every SHELLCHECK= skip case into a
  # refusal. Tests that need it set it on their own make call.
  unset REQUIRE_TOOLS
  # MAKEFLAGS is deliberately left untouched here, unlike the GIT_* vars
  # above. make exports it into every recipe subshell automatically,
  # including this file's own `bats --recursive tests/` recipe under
  # `make test` -- so once the Makefile declares
  # `MAKEFLAGS += --no-print-directory`, that flag is genuinely live in this
  # process's environment under that invocation route. A blanket unset here
  # was tried first and rejected: it would have scrubbed MAKEFLAGS before any
  # test body ran, making every per-call `env -u MAKEFLAGS` below redundant
  # (nothing left to strip) rather than wrong -- Case 1 and Case 2 would
  # still have correctly reflected the Makefile's own state either way, but
  # their `env -u MAKEFLAGS` would never once have been exercised against a
  # real leak, so its necessity would go permanently unverified under the one
  # invocation route (`make test`) where the leak is real (ci.md: "a check
  # derived from the same decision as the thing it checks cannot falsify
  # it"). Leaving MAKEFLAGS alone here is what keeps each measuring case's
  # own `env -u MAKEFLAGS` load-bearing rather than decorative.
  #
  # Known, unreached tradeoff: this also removes defence-in-depth against
  # MAKEFLAGS content OTHER than --no-print-directory, for any case that
  # forgets its own guard. Reproduced this session against the real
  # print-ZSH_FILES target, no env -u:
  #   $ MAKEFLAGS='--no-print-directory -j4 --jobserver-auth=fifo:/nonexistent' \
  #       gmake -C <repo> print-ZSH_FILES
  #   gmake: cannot open jobserver /nonexistent: No such file or directory
  #   gmake: warning: jobserver unavailable: using -j1.  Add '+' to parent make rule.
  #   <the real file list>
  # Both warnings land on stderr, and bats' `run` merges stderr into
  # `$output`/`$lines` by default (confirmed this session) -- so under bats
  # this hostile value produces lines=3 instead of lines=1, which would break
  # a set-equality assertion built on `_sorted_lines_from_space_list`.
  # Nothing in this file's suite runs `make -j`, so this is not reachable
  # today; it is recorded here as a known decision, not fixed with code.
}

# GNU Make's `--version` first line is "GNU Make X.Y[.Z]"; every make this
# repo cares about (3.81 shipped by macOS, 4.x from Homebrew or apt) matches
# this. A candidate that fails to match (a look-alike binary with "make" in
# its name, e.g. cmake) is treated as absent, not as version 0.
_make_major_version() {
  local _mk="$1" _ver
  _ver="$("${_mk}" --version 2>/dev/null | head -1)"
  if [[ "${_ver}" =~ GNU\ Make\ ([0-9]+)\. ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# Resolves the <4 arm from /usr/bin/make specifically, per the plan: that is
# the one path every mac in the fleet ships as 3.81 (shell.md pitfall G).
# Absent, or already >=4 (e.g. a Linux box where /usr/bin/make is current),
# the caller skips -- there is no other <4 candidate to fall back to.
_find_make_lt4() {
  local _mk="/usr/bin/make" _major
  [[ -x "${_mk}" ]] || return 1
  _major="$(_make_major_version "${_mk}")" || return 1
  [[ "${_major}" -lt 4 ]] || return 1
  printf '%s\n' "${_mk}"
}

# Resolves the >=4 arm by scanning PATH in order for a "make" or "gmake"
# binary whose *measured* version is >=4 -- never by assuming a name implies
# a version. Checking "make" as well as "gmake" is load-bearing: ubuntu-latest
# (the CI merge gate) ships no gmake at all, but its plain /usr/bin/make is
# already >=4. A helper that only looked for "gmake" would silently skip this
# case on the one runner where it must actually run (ci.md).
_find_make_ge4() {
  local _dir _name _candidate _major
  local -a _path_dirs
  IFS=':' read -ra _path_dirs <<< "${CLEAN_PATH}"
  for _dir in "${_path_dirs[@]}"; do
    [[ -d "${_dir}" ]] || continue
    for _name in make gmake; do
      _candidate="${_dir}/${_name}"
      [[ -x "${_candidate}" ]] || continue
      _major="$(_make_major_version "${_candidate}")" || continue
      if [[ "${_major}" -ge 4 ]]; then
        printf '%s\n' "${_candidate}"
        return 0
      fi
    done
  done
  return 1
}

# Reads a Makefile-derived variable through the Makefile's own `print-%`
# target. Deliberately does NOT strip GIT_DIR/GIT_WORK_TREE/GIT_COMMON_DIR/
# GIT_INDEX_FILE -- doing so would test the harness's own stripping instead
# of the Makefile's. The Makefile's `ZSH_FILES :=`/`SHELL_FILES :=`
# assignments carry their own `env -u ...` prefix (ci.md: GIT_DIR leaks into
# the pre-push hook from a worktree push) and that prefix is what must be
# proven to work -- see the "survives a leaked GIT_DIR" test below.
# --no-print-directory is load-bearing, not tidiness. GNU Make >= 4.0 emits
# "Entering directory"/"Leaving directory" on stdout whenever -C changes the
# working directory; 3.81 (which Apple still ships) does not. Without the flag
# those two lines are parsed as filenames, so the resolved set gains the same
# junk tokens for EVERY variable -- which makes the disjointness assertion below
# fail while the superset assertion still passes. Measured: 1 line of output
# under make 3.81, 3 lines under gmake 4.4.1, for the identical command.
_make_print() {
  PATH="${CLEAN_PATH}" make --no-print-directory -C "${REPO_ROOT}" "print-${1}"
}

_git_ls_clean() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    PATH="${CLEAN_PATH}" git -C "${REPO_ROOT}" ls-files "$@"
}

_sorted_lines_from_space_list() {
  printf '%s\n' "${1}" | tr ' ' '\n' | LC_ALL=C sort -u
}

# config/profiles.sh is a deliberate, single exception to the SHELL_FILES/
# ZSH_FILES disjointness invariant below: it is a bash file (stays in
# SHELL_FILES for bash -n + shellcheck) that config/profiles.zsh also
# sources at every login and interactive shell (so it joins ZSH_FILES for
# zsh -n too) -- one file, both parsers, by design. Any OTHER overlap would
# still be a real bug, so the disjoint tests below subtract exactly this one
# known name rather than disabling the check.
readonly _KNOWN_SHELL_ZSH_OVERLAP="config/profiles.sh"

@test "ZSH_FILES equals git ls-files over the zsh pathspecs, as a set" {
  run _make_print ZSH_FILES
  [ "${status}" -eq 0 ]
  resolved="$(_sorted_lines_from_space_list "${output}")"
  expected="$(_git_ls_clean '*.zsh' '*.zsh-theme' '.zshrc' '.zprofile' '.zshenv' 'config/profiles.sh' | LC_ALL=C sort -u)"
  if [ "${resolved}" != "${expected}" ]; then
    printf 'ZSH_FILES resolved:\n%s\n--- expected:\n%s\n' "${resolved}" "${expected}" >&2
  fi
  [ "${resolved}" = "${expected}" ]
}

@test "every tracked zsh file, independently derived by name OR shebang, is present in ZSH_FILES" {
  run _make_print ZSH_FILES
  [ "${status}" -eq 0 ]
  resolved="$(_sorted_lines_from_space_list "${output}")"

  # Filename arm: broad regex, deliberately NOT the Makefile's own pathspec
  # -- so a wrong/narrow Makefile pathspec (as happened twice already:
  # bruce.zsh-theme, then .zprofile) is caught rather than rubber-stamped by
  # a second copy of the same glob.
  by_name="$(_git_ls_clean | grep -E '\.zsh(-theme)?$|(^|/)\.z[a-z]+$' || true)"

  # Shebang arm: content-derived, orthogonal to any filename rule -- catches
  # a zsh script whose name is not zsh-shaped at all (this repo already
  # carries extensionless hook scripts for bash: scripts/pre-push,
  # scripts/commit-msg). Piped straight from `ls-files -z` into `xargs -0`,
  # never through `$(...)`, because command substitution silently drops the
  # NUL delimiters (shell.md).
  by_shebang="$(_git_ls_clean -z | xargs -0 grep -l '^#!.*[/ ]zsh' 2>/dev/null || true)"

  # Union, not either arm alone: .zshrc has no shebang, so the shebang arm
  # by itself would miss it -- the same lesson in the other direction from
  # the filename arm missing an extensionless script.
  broad="$(printf '%s\n%s\n' "${by_name}" "${by_shebang}" | grep -v '^$' | LC_ALL=C sort -u)"
  [ -n "${broad}" ]

  missing=""
  while IFS= read -r f; do
    [ -z "${f}" ] && continue
    printf '%s\n' "${resolved}" | grep -qxF "${f}" || missing="${missing}${f}\n"
  done <<< "${broad}"

  if [ -n "${missing}" ]; then
    printf 'missing from ZSH_FILES:\n%b' "${missing}" >&2
  fi
  [ -z "${missing}" ]
}

@test "SHELL_FILES and ZSH_FILES are disjoint except the one known overlap" {
  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  shell_files="$(_sorted_lines_from_space_list "${output}")"

  run _make_print ZSH_FILES
  [ "${status}" -eq 0 ]
  zsh_files="$(_sorted_lines_from_space_list "${output}")"

  overlap="$(LC_ALL=C comm -12 <(printf '%s\n' "${shell_files}") <(printf '%s\n' "${zsh_files}"))"
  unexpected_overlap="$(LC_ALL=C comm -23 <(printf '%s\n' "${overlap}") <(printf '%s\n' "${_KNOWN_SHELL_ZSH_OVERLAP}"))"
  if [ -n "${unexpected_overlap}" ]; then
    printf 'unexpected SHELL_FILES/ZSH_FILES overlap:\n%s\n' "${unexpected_overlap}" >&2
  fi
  [ -z "${unexpected_overlap}" ]

  # The known overlap must actually be present, or a future regression that
  # drops config/profiles.sh from one side would slip through unnoticed --
  # the check above alone would still pass with zero overlap at all.
  printf '%s\n' "${overlap}" | grep -qxF "${_KNOWN_SHELL_ZSH_OVERLAP}"
}

@test "SHELL_FILES and ZSH_FILES are both non-empty" {
  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]

  run _make_print ZSH_FILES
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]
}

# config/profiles.sh joins ZSH_FILES in two independently-derived call sites
# at once -- the Makefile assignment above and ci.yml's lint-macos job.
# Fixing only one leaves the other checking a stale set, the same
# fix-one-call-site shape ci.md warns about (a make-version defect survived
# a full CI round in this repo for exactly this reason). This test pins the
# pathspec ARGUMENTS each site passes to `git ls-files`, not the resolved
# file set: a resolved-set comparison would still pass with a narrower
# pathspec on one side, so long as no *currently tracked* file happens to
# fall in the gap -- which was true right up until config/profiles.sh became
# the first file to exercise the difference. Comparing arguments catches a
# future divergence by construction, independent of which files exist.
_extract_makefile_zsh_pathspec() {
  PATH="${CLEAN_PATH}" awk '
    /^ZSH_FILES[[:space:]]*:=/ { flag = 1 }
    flag { print; if ($0 !~ /\\[[:space:]]*$/) exit }
  ' "${REPO_ROOT}/Makefile" | grep -oE "'[^']*'" | tr -d "'"
}

_extract_ci_zsh_pathspec() {
  PATH="${CLEAN_PATH}" grep 'git ls-files' "${REPO_ROOT}/.github/workflows/ci.yml" \
    | grep -oE "'[^']*'" | tr -d "'"
}

@test "config/profiles.sh is in the zsh pathspec, and the pathspec agrees between the Makefile and ci.yml" {
  makefile_pathspec="$(_extract_makefile_zsh_pathspec | LC_ALL=C sort -u)"
  ci_pathspec="$(_extract_ci_zsh_pathspec | LC_ALL=C sort -u)"
  [ -n "${makefile_pathspec}" ]
  [ -n "${ci_pathspec}" ]

  if [ "${makefile_pathspec}" != "${ci_pathspec}" ]; then
    printf 'Makefile ZSH_FILES pathspec:\n%s\n--- ci.yml pathspec:\n%s\n' \
      "${makefile_pathspec}" "${ci_pathspec}" >&2
  fi
  [ "${makefile_pathspec}" = "${ci_pathspec}" ]

  printf '%s\n' "${makefile_pathspec}" | grep -qxF "config/profiles.sh"
}

@test "make print-ZSH_FILES survives a leaked GIT_DIR pointed at a decoy repo" {
  decoy="${BATS_TEST_TMPDIR}/decoy"
  mkdir -p "${decoy}"
  PATH="${CLEAN_PATH}" git -C "${decoy}" init --quiet
  PATH="${CLEAN_PATH}" git -C "${decoy}" config user.email "test@test.com"
  PATH="${CLEAN_PATH}" git -C "${decoy}" config user.name "Test"
  printf 'echo hi\n' > "${decoy}/a.zsh"
  PATH="${CLEAN_PATH}" git -C "${decoy}" add a.zsh
  PATH="${CLEAN_PATH}" git -C "${decoy}" commit --quiet -m "decoy"

  # A leaked GIT_DIR is exactly what the Makefile's `env -u GIT_DIR ...`
  # prefix exists to survive (ci.md: git exports GIT_DIR into the pre-push
  # hook when the push originates from a worktree). If that prefix is
  # deleted from the ZSH_FILES assignment, `git ls-files` here resolves
  # against the decoy repo's single a.zsh instead of the real repo's ten --
  # shell.md: `-C` does not override an exported GIT_DIR.
  # --no-print-directory for the same reason _make_print carries it: this
  # call cannot use that helper (it needs the GIT_DIR prefix), so the flag
  # has to be repeated here rather than inherited.
  run env GIT_DIR="${decoy}/.git" PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" print-ZSH_FILES
  [ "${status}" -eq 0 ]
  resolved="$(_sorted_lines_from_space_list "${output}")"
  expected="$(_git_ls_clean '*.zsh' '*.zsh-theme' '.zshrc' '.zprofile' '.zshenv' 'config/profiles.sh' | LC_ALL=C sort -u)"
  if [[ "${resolved}" != "${expected}" ]]; then
    printf 'resolved:\n%s\nexpected:\n%s\n' "${resolved}" "${expected}" >&2
  fi
  [ "${resolved}" = "${expected}" ]
}

@test "make -n lint dry-run wires zsh -n to ZSH_FILES, not SHELL_FILES" {
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    bash -c "PATH='${CLEAN_PATH}' make --no-print-directory -C '${REPO_ROOT}' -n lint"
  [ "${status}" -eq 0 ]

  count="$(printf '%s\n' "${output}" | grep -c 'zsh  -n')"
  [ "${count}" -eq 1 ]

  # The line immediately before `zsh  -n ...` is the `for` loop it lives
  # inside. It must be fed by ZSH_FILES -- bruce.zsh-theme is a name
  # SHELL_FILES's *.sh/*.bash/hook pathspec can never match -- and must NOT
  # be fed by SHELL_FILES -- lib/constants.sh is a bash file that must not
  # appear in a zsh -n loop.
  for_line="$(printf '%s\n' "${output}" | grep -B1 'zsh  -n' | head -1)"
  [[ "${for_line}" == *"bruce.zsh-theme"* ]]
  [[ "${for_line}" != *"lib/constants.sh"* ]]
}

# Case 1: MAKEFLAGS += --no-print-directory (Makefile:1) is what makes
# print-ZSH_FILES's line count identical whether the invoking make is < 4.0
# or >= 4.0. `env -u MAKEFLAGS` is mandatory here, not decoration -- but it
# guards this case alone, and only in one direction. This is a *symmetric*
# two-arm comparison: if `env -u MAKEFLAGS` is ever dropped and MAKEFLAGS
# leaks in with --no-print-directory (e.g. from `make test`'s own recipe
# subshell, which inherits it from the top-of-file directive), BOTH arms are
# masked identically -- the <4 arm was already unaffected (3.81 never prints
# these lines) and the >=4 arm now gets suppressed by the leak instead of by
# the Makefile. Line counts stay equal either way, so this case does not
# fail on the missing guard: it goes *blind*, quietly passing regardless of
# whether the Makefile's own directive is present. It cannot detect an
# environment leak; what it detects, given its own `env -u` intact, is the
# Makefile directive's absence (1 vs 3 -- measured directly, mutation-
# checked). Measuring the environment instead of the Makefile is exactly the
# failure mode ci.md warns about ("a check derived from the same decision as
# the thing it checks cannot falsify it") -- this case's own guard is what
# keeps it out of that trap, and nothing else in this file substitutes for
# it. The <4 arm cannot exist on ubuntu-latest -- its /usr/bin/make is
# already >=4 -- so this case skips there by design; a green CI run is not
# evidence for this specific case, only local runs on a mac (or any host
# still carrying a genuine <4 make) are.
@test "print-ZSH_FILES line count is equal and nonzero across a <4 make and a >=4 make" {
  local _make_lt4 _make_ge4 _lt4_count _ge4_count
  _make_lt4="$(_find_make_lt4)" \
    || skip "no <4 arm: /usr/bin/make is missing or already >=4 on this host"
  _make_ge4="$(_find_make_ge4)" \
    || skip "no >=4 arm: no make/gmake >=4 found on PATH"

  run env -u MAKEFLAGS PATH="${CLEAN_PATH}" "${_make_lt4}" -C "${REPO_ROOT}" print-ZSH_FILES
  [ "${status}" -eq 0 ]
  # bats strips $output's trailing newline, so `printf '%s\n' "$output" | wc -l`
  # floors at 1 even for genuinely empty output -- `wc -l` cannot see the
  # difference between "one line" and "no output at all". The `lines` array
  # bats also populates has no such floor -- confirmed this session with
  # `run printf ''`: output=[], -n output=no, lines=0. `lines` and `wc -l`
  # are also not interchangeable on non-empty output: confirmed this session
  # with `run printf 'a\n\nc\n'`, lines=2 but wc -l=3 -- bats' `lines` is a
  # non-blank-line count. This payload has no blank lines, so that gap does
  # not matter here, but the two counters are not substitutable in general.
  [ -n "${output}" ]
  _lt4_count="${#lines[@]}"

  run env -u MAKEFLAGS PATH="${CLEAN_PATH}" "${_make_ge4}" -C "${REPO_ROOT}" print-ZSH_FILES
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]
  _ge4_count="${#lines[@]}"

  # No separate nonzero assertion here: `[ -n "${output}" ]` above already
  # guarantees `${#lines[@]} >= 1` -- confirmed this session across three
  # cases (`run printf ''`, `run printf '\n\n\n'`, `run printf ' '`): every
  # case where `-n "${output}"` was true also had lines >= 1, and every case
  # where it was false had lines=0. A bare `-gt 0` on _lt4_count here would
  # be dead code duplicating that guarantee.
  if [ "${_lt4_count}" -ne "${_ge4_count}" ]; then
    printf '<4 (%s) line count %s != >=4 (%s) line count %s\n' \
      "${_make_lt4}" "${_lt4_count}" "${_make_ge4}" "${_ge4_count}" >&2
  fi
  [ "${_lt4_count}" -eq "${_ge4_count}" ]
}

# Case 2: print-% (Makefile:144) must return the exact configured value, not
# merely a nonzero/matching-length verdict -- otherwise Case 1's line-count
# equality could pass even if a >=4 make's "Entering directory" text had
# silently become part of the payload on some future GNU Make release that
# changes where it emits that text. Run through the >=4 arm specifically: on
# this repo's own default `make` (3.81 on every mac), the directory lines
# never appeared at all, so that arm alone would not exercise the case the
# MAKEFLAGS directive exists to fix. `env -u MAKEFLAGS` on this test's `run`
# line matters here too: with it present and the Makefile directive absent,
# confirmed this session that print-BATS_MISSING's raw output no longer
# equals the expected string (the directory lines land in `$output`) -- this
# case correctly goes red in that state. With this guard dropped AND an
# ambient leaked MAKEFLAGS containing --no-print-directory present, also
# confirmed this session: the leak itself suppresses the directory lines,
# output is clean, and the case goes blind (a false match) exactly like
# Case 1 does under the same condition -- there is no asymmetry between the
# two cases here.
@test "print-BATS_MISSING returns the exact configured message under a >=4 make" {
  local _make_ge4 _expected
  _make_ge4="$(_find_make_ge4)" \
    || skip "no >=4 arm: no make/gmake >=4 found on PATH"

  # GUARDED, not measuring -- and the reason is measured, not assumed.
  #
  # This case pins an exact derived value; it has no interest in directory
  # lines, so it takes the per-call flag like any other guarded invocation.
  # It previously used `env -u MAKEFLAGS` and passed on macOS while failing on
  # ubuntu-latest (dotfiles#214 CI). Measured on GNU Make 4.3 (Ubuntu 24.04,
  # the ubuntu-latest image) by a session on the Linux workstation:
  #
  #   in-Makefile `MAKEFLAGS += --no-print-directory`, invoked with -C
  #     4.3   -> 3 lines WITH the directive, 3 lines WITHOUT -- byte-identical,
  #              the directive is INERT because -C prints "Entering directory"
  #              before the Makefile is parsed
  #     4.4.1 -> 1 line with, 3 without -- suppressed
  #   per-call --no-print-directory  -> suppressed on BOTH
  #   inherited MAKEFLAGS in env     -> suppressed on BOTH
  #
  # So `env -u MAKEFLAGS` strips the one mechanism that works on 4.3 and
  # leaves the one that does not. The call-site flag works everywhere, which
  # is what tdd.md pitfall G prescribes in the first place.
  run env PATH="${CLEAN_PATH}" "${_make_ge4}" --no-print-directory \
    -C "${REPO_ROOT}" print-BATS_MISSING
  [ "${status}" -eq 0 ]
  # Derived from the Makefile rather than hand-typed: a literal here asserts
  # the transcription, not the file. Content-derived vs execution-derived are
  # different mechanisms, so this is not circular.
  _expected="$(sed -n 's/^BATS_MISSING := //p' "${REPO_ROOT}/Makefile")"
  [ -n "${_expected}" ]
  if [ "${output}" != "${_expected}" ]; then
    printf 'make: %s\n' "$("${_make_ge4}" --version | head -1)" >&2
    printf 'expected: [%s]\n' "${_expected}" >&2
    printf 'actual:   [%s]\n' "${output}" >&2
  fi
  [ "${output}" = "${_expected}" ]
}

# Case 5 (numbered per the plan -- 3/4/6 belong to a later task): a control,
# not a canary for the other cases. It establishes the baseline Case 1 and
# Case 2 depend on -- that a directive-free Makefile run under a >=4 make,
# with nothing suppressing the output, genuinely shows "Entering directory" /
# "Leaving directory". This uses `env MAKEFLAGS=` (an explicit empty value)
# rather than `env -u MAKEFLAGS`. Confirmed this session that the two forms
# are equivalent on both /usr/bin/make 3.81 and gmake 4.4.1, including
# against a hostile ambient MAKEFLAGS
# (`--no-print-directory -j4 --jobserver-auth=fifo:/nonexistent`) and with
# MAKELEVEL=1 inherited -- both forms gave identical line counts in every
# case tested. `MAKEFLAGS=` was chosen only to match the plan's own wording
# ("MAKEFLAGS inherited"), not because `env -u` would behave differently
# here. That normalization guards this case's own baseline only; it says nothing about,
# and cannot substitute for, Case 1's or Case 2's own `env -u MAKEFLAGS` --
# each measuring case's guard is load-bearing for that case alone (see their
# comments), and this one is no exception in the other direction: dropping
# it would only make Case 5 itself vulnerable to a leaked ambient MAKEFLAGS,
# not any other case. A blanket `unset MAKEFLAGS` in setup() was tried first
# and rejected: it would have made Case 1's and Case 2's own
# `env -u MAKEFLAGS` redundant (nothing left to strip), silently proving
# nothing regardless of whether their per-call guards were present. Left
# alone, setup() leaves MAKEFLAGS live under `make test` (which exports it
# once the Makefile carries the directive), which is what keeps Case 1's and
# Case 2's own guards meaningful; this case's `MAKEFLAGS=` is what keeps ITS
# baseline deterministic across both `bats tests/...` (no parent MAKEFLAGS to
# begin with) and `make test` (parent MAKEFLAGS carries --no-print-directory)
# invocation routes.
@test "a directive-free fixture Makefile emits directory lines under a >=4 make, MAKEFLAGS inherited" {
  local _make_ge4 _fixture_dir _lines_count
  _make_ge4="$(_find_make_ge4)" \
    || skip "no >=4 arm: no make/gmake >=4 found on PATH"

  _fixture_dir="${BATS_TEST_TMPDIR}/fixture"
  mkdir -p "${_fixture_dir}"
  cat > "${_fixture_dir}/Makefile" <<'FIXTURE_EOF'
FOO := bar
print-%:
	@printf '%s\n' "$($*)"
FIXTURE_EOF

  run env MAKEFLAGS= PATH="${CLEAN_PATH}" "${_make_ge4}" -C "${_fixture_dir}" print-FOO
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]
  [[ "${output}" == *"Entering directory"* ]]
  [[ "${output}" == *"Leaving directory"* ]]
  _lines_count="${#lines[@]}"
  [ "${_lines_count}" -eq 3 ]
}

# Case 3: the Makefile directive itself. Cases 1/2/5 above all reason about
# what happens once this line exists; nothing until now asserted the line is
# actually there. A `+=` (not `=`) is required verbatim -- `=` would still
# read as a plausible diff to someone editing the file, but Makefile's own
# comment at line 2 documents this as an append ("MAKEFLAGS is an exported
# environment variable... it removes print-directory variance at the source
# rather than repeating --no-print-directory at every -C call site"), and an
# unconditional `=` would discard whatever MAKEFLAGS the invoking shell
# already carried instead of adding to it.
@test "Makefile carries the MAKEFLAGS no-print-directory directive" {
  grep -qE '^MAKEFLAGS[[:space:]]*\+=[[:space:]]*--no-print-directory[[:space:]]*$' \
    "${REPO_ROOT}/Makefile"
}

# Case 4: the structural partition scanner. Every stdout-capturing `make -C`
# invocation in a test file must be either guarded (a per-call
# --no-print-directory) or measuring (env -u MAKEFLAGS, or the explicit
# empty MAKEFLAGS= assignment that Case 5 above establishes as
# behaviourally identical) -- never neither.
#
# What makes a line able to print Entering/Leaving at all is NOT simply
# "-C". Measured this session against a scratch fixture (FOO := bar;
# print-%: @printf '%s\n' "$($*)"), gmake 4.4.1:
#   $ gmake sub                # sub: recipe is "$(MAKE) print-FOO", no -C anywhere
#   gmake print-FOO
#   gmake[1]: Entering directory '/path/to/fixture2'
#   bar
#   gmake[1]: Leaving directory '/path/to/fixture2'
#   $ gmake -w print-FOO       # -w/--print-directory, no -C
#   gmake: Entering directory '/path/to/fixture2'
#   bar
#   gmake: Leaving directory '/path/to/fixture2'
# A recursive sub-make (via $(MAKE)) and an explicit -w/--print-directory
# both print the directory lines with no "-C" anywhere on the invoking
# line. This scanner's real boundary is therefore -C / -w / --print-directory
# at the call site -- a recursive sub-make cannot be seen by a line scanner
# at all, because whether a target recurses is a property of its recipe, not
# of the line that invokes make. Not reachable today: the root Makefile has
# zero $(MAKE) recipes and `make -n test` emits no sub-make (verified this
# session), but powershell/Makefile exists and is untouched by this
# scanner. Recorded as an accepted gap, not fixed here -- a line scanner
# cannot see recursion.
#
# Domain used to be a hardcoded two-file array, then every tracked *.bats
# file -- exactly tdd.md's Coverage Denominators failure shape each time: a
# hand-maintained/narrowly-typed list whose omissions are invisible because
# an excluded file is absent from numerator and denominator alike. It is now
# every tracked *.bats file AND *.bash file, derived through `_git_ls_clean
# 'tests/*.bats' 'tests/*.bash'` (the same env -u GIT_DIR/GIT_WORK_TREE/
# GIT_COMMON_DIR/GIT_INDEX_FILE strip the ZSH_FILES tests above use, and for
# the identical reason -- shell.md: `git -C` does not override an exported
# GIT_DIR). tests/helpers/common.bash is tracked and sourced by the suite,
# and was invisible to this scanner purely because of its extension.
# Measured this session it contributes zero candidates (`grep -n
# 'make\|-C ' tests/helpers/common.bash` -> no matches), so widening the
# domain moves domain_files but not candidates/guarded/measuring/neither.
#
# An independent review constructed five bypasses against the previous
# version of this scanner. Each was reproduced this session before being
# closed, and closing bypass 1 opened a sixth problem that needed its own
# fix (see below):
#
#   1. Case sensitivity. The final filter was a case-sensitive `grep 'make'`,
#      so a line whose invoked binary is held in a variable like
#      `${MAKE_BIN}` was invisible to it -- confirmed this session: piping a
#      synthetic `"${MAKE_BIN}" -C "$d" print-FOO` line through the old
#      three-grep chain produced zero output, purely because the suite's own
#      helper vars happen to be spelled lowercase ("${_make_lt4}"/
#      "${_make_ge4}"). Fixed by matching "make" case-insensitively.
#      Case-insensitivity alone creates a new false positive: `git -C
#      "${_wt_source}" add Makefile` (a real line in
#      tests/setup_env/git_hooks.bats) case-insensitively contains
#      "makefile", whose first four characters are "make" -- confirmed this
#      session this exact line was the sole "neither" hit produced by a
#      naive case-insensitive substring match, raising the real domain's
#      candidate count from 12 to 13. Closed by stripping literal
#      "makefile" occurrences before testing for "make": `git -C ... add
#      Makefile` has none left afterward; `"${_make_lt4}"`/`"${_make_ge4}"`/
#      `"${MAKE_BIN}"` still do.
#
#   2. Line continuations. A make/-C pair split across a shell continuation
#      (`run "${_make_ge4}" \` on one physical line, `-C "${d}" print-FOO`
#      on the next) was invisible: confirmed this session that run through
#      the old ' -C ' grep one raw line at a time, the continuation line has
#      no -C and the -C line has no make, so neither line matched and the
#      pair produced zero candidates. Fixed by joining any line ending in a
#      lone trailing backslash with the line(s) that follow before candidate
#      detection, tagged with its starting line number so reported
#      locations stay resolvable.
#
#   3. -C forms the pattern missed. Measured this session against the same
#      scratch fixture as above, gmake 4.4.1: `gmake -C"$d" print-FOO`
#      (packed, no space) and `gmake --directory="$d" print-FOO` (long form)
#      both print Entering/Leaving exactly like the space-separated form the
#      old ' -C ' pattern required. Fixed by widening the pattern to accept
#      -C followed by whitespace, a quote, or $-interpolation, or the
#      literal --directory.
#
#   4. First-match-wins. `run bash -c "make --no-print-directory -C a
#      print-X; make -C b print-Y"` classified as guarded outright under the
#      old check ("does --no-print-directory appear anywhere in the line") --
#      true for the FIRST invocation only; the second has no guard and was
#      never separately considered. Fixed by splitting each candidate line
#      on `;`, `&&`, and `|` and reclassifying each resulting segment that is
#      itself a make/-C candidate -- confirmed this session the sample line
#      above now yields one guarded segment and one neither segment, not one
#      guarded line. Known limitation: the split is a plain delimiter split,
#      not a shell parse, so a `;`/`&&`/`|` inside a quoted argument would be
#      mis-split -- not reachable in this domain today, no real candidate
#      line contains one.
#
#   5. The grep exclusion was over-broad. The old rule dropped any line
#      whose invoked command was `grep`, to exclude
#      tests/scripts/pre_push.bats's 27 lines of the shape `grep -qE "^make
#      -C .* test$" "${MOCK_CALLS_FILE}"` (string-matching a log of calls
#      already made to a *mocked* make, not invoking a real one). That same
#      blanket rule also dropped a grep line that performs a real invocation
#      through command or process substitution, e.g. `grep -q "^bar$"
#      <(make -C "${d}" print-FOO)`. Fixed by keeping the exclusion only
#      when the grep-led line contains none of `$(`, `<(`, or a backtick --
#      confirmed this session the mock-log-check shape (no substitution)
#      still excludes, and the process-substitution shape (a real
#      invocation) no longer does.
#
#   6. `env MAKEFLAGS=-w make -C "$d" ...` still prints the directory lines
#      (MAKEFLAGS=-w carries no --no-print-directory) but the old check --
#      "does the literal substring MAKEFLAGS= appear anywhere" -- classified
#      it as measuring regardless of the value. Fixed by requiring the value
#      after MAKEFLAGS= to be empty (immediately followed by whitespace, a
#      quote, or end of string) -- confirmed this session MAKEFLAGS=-w no
#      longer matches while MAKEFLAGS= and MAKEFLAGS="" still do.
#
# A seventh item, not itself a bypass but folded in for the same reason
# _git_ls_clean strips PATH: the candidate-extraction pipeline had no PATH
# scrubbing. Inert today -- tests/mocks/ has neither a `grep` nor an `awk`
# nor a `sed` -- but a live bug the day one is added (shell.md's PATH-mock-
# shadowing pitfall). Every external call this Case makes now runs under
# `PATH="${CLEAN_PATH}"`.
#
# Fixing bypass 2 (continuation joining) surfaced a self-inflicted eighth
# problem: joining the OLD five-line, backslash-continued grep pipeline that
# implemented this very scanner reunited its own literal ' -C ' pattern
# argument and its own literal 'make' pattern argument onto one logical
# line -- the scanner's former source became a candidate for itself.
# Confirmed this session by running the join step against the pre-fix
# source and observing the pipeline's own `done < <(grep -nE ' -C ' ...)`
# line appear in the candidate list. Rewriting the pipeline in bash, with
# the patterns held in `_MAKE_C_FORM_RE`/`_EMPTY_MAKEFLAGS_RE` and referenced
# by variable name rather than re-typed as a literal quoted pattern beside
# the word "make", removes the literal substrings that caused the
# collision -- confirmed this session the current source, scanned by
# itself, adds no extra candidate over the count reported below.
#
# Full-domain sweep of the finished implementation below, measured this
# session with `bats --show-output-of-passing-tests`: 33 tracked files (32
# *.bats + tests/helpers/common.bash, which contributes zero candidates),
# 12 candidates -- unchanged from the pre-fix baseline, because the
# makefile-collision false positive the case-insensitive match introduces
# (bypass 1, above) is closed by the same commit's stripping fix, and
# because this rewrite's own source contains no literal "-C"/"make" text
# for the continuation-join step to reunite into a spurious self-match
# (also bypass 1's collision fix, above -- the domain widening to *.bash
# separately adds zero). guarded=8 (tests/makefile_scope.bats:36,45,68,79,
# tests/scripts/makefile_lint_scope.bats:123,228,240, and
# tests/scripts/unit.bats:819), measuring=4
# (tests/scripts/makefile_lint_scope.bats:286,300,340,386), neither=0.
_join_continuations() {
  PATH="${CLEAN_PATH}" awk '
    {
      startline = NR
      line = $0
      while (line ~ /\\[[:space:]]*$/) {
        sub(/\\[[:space:]]*$/, " ", line)
        if ((getline nextline) <= 0) { break }
        line = line nextline
      }
      print startline ":" line
    }
  ' "$1"
}

# Bypass 3: -C followed by whitespace/quote/$-interpolation, or the literal
# --directory. Verified live above against gmake 4.4.1.
readonly _MAKE_C_FORM_RE='(^|[[:space:]])(-C[[:space:]"'"'"'$]|--directory)'
# Bypass 6: MAKEFLAGS= only counts as measuring when the value is empty --
# immediately followed by whitespace, a quote, or end of string.
readonly _EMPTY_MAKEFLAGS_RE='MAKEFLAGS=([[:space:]"'"'"'$]|$)'

# A make/-C candidate: the widened -C form above AND "make" case-
# insensitively, with literal "makefile" occurrences stripped first so a
# line whose only "make"-shaped text is the filename Makefile is not
# mistaken for an invocation (bypass 1's own collision, see above).
_is_make_c_candidate() {
  local _text="$1" _lc _lc_stripped
  [[ "${_text}" =~ ${_MAKE_C_FORM_RE} ]] || return 1
  _lc="${_text,,}"
  _lc_stripped="${_lc//makefile/}"
  [[ "${_lc_stripped}" == *make* ]] || return 1
  return 0
}

# The grep prefilter for the make -C partition test: _MAKE_C_FORM_RE with its
# content-start anchor moved past the "<lineno>:" prefix _join_continuations
# adds. $1 overrides the source regex (test seam only).
_make_c_prefilter_re() {
  local _form_re="${1:-${_MAKE_C_FORM_RE}}" _re
  _re="${_form_re/#'(^|'/'(^[0-9]+:|'}"
  if [[ "${_re}" == "${_form_re}" ]]; then
    printf '_make_c_prefilter_re: _MAKE_C_FORM_RE no longer starts with (^|\n' >&2
    return 1
  fi
  printf '%s\n' "${_re}"
}

# The "<lineno>:<content>" lines of $1 that can hold a make -C candidate.
# grep's status is read directly: 1 is "no match", any other failure fails.
# $2 overrides the pattern (test seam only).
_make_c_prefiltered_lines() {
  local _file="$1" _re _joined _out _rc=0
  if [[ -n "${2:-}" ]]; then
    _re="$2"
  else
    _re="$(_make_c_prefilter_re)" || {
      printf '_make_c_prefiltered_lines: pattern derivation failed for %s\n' "${_file}" >&2
      return 1
    }
  fi
  _joined="$(_join_continuations "${_file}")" || {
    printf '_make_c_prefiltered_lines: _join_continuations failed on %s\n' "${_file}" >&2
    return 1
  }
  # Caller's locale on purpose: grep's [[:space:]] must match bash =~'s.
  _out="$(PATH="${CLEAN_PATH}" grep -a -E "${_re}" <<< "${_joined}")" || _rc=$?
  case "${_rc}" in
    0) printf '%s\n' "${_out}" ;;
    1) ;;
    *)
      printf '_make_c_prefiltered_lines: grep exited %s on %s\n' "${_rc}" "${_file}" >&2
      return 1
      ;;
  esac
}

# Words of $2 that are absent from $1 (both space-separated lists).
_words_missing_from() {
  local _w _out=""
  for _w in $2; do
    [[ " $1 " == *" ${_w} "* ]] || _out+="${_w} "
  done
  printf '%s' "${_out% }"
}

@test "make -C prefilter: edge fixture candidates agree unfiltered, prefiltered and expected" {
  local _fixture="${REPO_ROOT}/tests/fixtures/make_c_prefilter_edges.txt"
  local _expected="1 2 3 4 5 6 7 9" _unfiltered="" _prefiltered=""
  local _ln _content

  while IFS=: read -r _ln _content; do
    [[ -z "${_ln}" ]] && continue
    _is_make_c_candidate "${_content}" && _unfiltered+="${_ln} "
  done < <(_join_continuations "${_fixture}")
  _unfiltered="${_unfiltered% }"

  local _lines
  _lines="$(_make_c_prefiltered_lines "${_fixture}")"
  while IFS=: read -r _ln _content; do
    [[ -z "${_ln}" ]] && continue
    _is_make_c_candidate "${_content}" && _prefiltered+="${_ln} "
  done <<< "${_lines}"
  _prefiltered="${_prefiltered% }"

  # A prefilter that drops nothing would pass the agreement check above, so
  # also require that the non-candidate lines (8 and 11) are filtered out.
  [[ $'\n'"${_lines}" != *$'\n8:'* ]]
  [[ $'\n'"${_lines}" != *$'\n11:'* ]]

  if [[ "${_unfiltered}" != "${_expected}" || "${_prefiltered}" != "${_expected}" ]]; then
    {
      printf 'expected:    %s\n' "${_expected}"
      printf 'unfiltered:  %s\n' "${_unfiltered}"
      printf 'prefiltered: %s\n' "${_prefiltered}"
      printf 'unfiltered missing: %s\n' "$(_words_missing_from "${_unfiltered}" "${_expected}")"
      printf 'unfiltered extra: %s\n' "$(_words_missing_from "${_expected}" "${_unfiltered}")"
      printf 'prefiltered missing: %s\n' "$(_words_missing_from "${_prefiltered}" "${_expected}")"
      printf 'prefiltered extra: %s\n' "$(_words_missing_from "${_expected}" "${_prefiltered}")"
    } >&2
    return 1
  fi
}

@test "make -C prefilter: a direct call on a no-match file survives errexit" {
  printf 'echo no flag here\n' > "${BATS_TEST_TMPDIR}/none.txt"
  # No run, no $(): bats errexit applies to the helper's own body here.
  _make_c_prefiltered_lines "${BATS_TEST_TMPDIR}/none.txt" > "${BATS_TEST_TMPDIR}/out.txt"
  printf 'reached\n' > "${BATS_TEST_TMPDIR}/after.txt"
  [ -f "${BATS_TEST_TMPDIR}/after.txt" ]
  [ ! -s "${BATS_TEST_TMPDIR}/out.txt" ]
}

@test "make -C prefilter: a non-ASCII space line is classified the same unfiltered and prefiltered" {
  # U+2003 is a space only under a UTF-8 locale, so pin one: under C or a bare
  # env -i neither bash =~ nor grep sees a space and the comparison is vacuous.
  local _utf8_locale _installed
  _installed="$(locale -a 2>/dev/null)"
  _utf8_locale="$(PATH="${CLEAN_PATH}" grep -i -m1 -x 'c\.utf-\?8' <<< "${_installed}")" \
    || _utf8_locale="$(PATH="${CLEAN_PATH}" grep -i -m1 -x 'en_US\.utf-\?8' <<< "${_installed}")" \
    || skip "no C.UTF-8 or en_US.UTF-8 locale installed; U+2003 cannot be classified as a space"
  export LC_ALL="${_utf8_locale}"

  printf 'make\xe2\x80\x83-C x print-X\n' > "${BATS_TEST_TMPDIR}/emspace.txt"
  local _unfiltered="" _prefiltered="" _ln _content _lines
  while IFS=: read -r _ln _content; do
    [[ -z "${_ln}" ]] && continue
    _is_make_c_candidate "${_content}" && _unfiltered+="${_ln} "
  done < <(_join_continuations "${BATS_TEST_TMPDIR}/emspace.txt")
  _lines="$(_make_c_prefiltered_lines "${BATS_TEST_TMPDIR}/emspace.txt")"
  while IFS=: read -r _ln _content; do
    [[ -z "${_ln}" ]] && continue
    _is_make_c_candidate "${_content}" && _prefiltered+="${_ln} "
  done <<< "${_lines}"
  printf 'unfiltered: [%s] prefiltered: [%s] LC_ALL=%s\n' "${_unfiltered}" "${_prefiltered}" "${LC_ALL:-}" >&2
  if [[ -z "${_unfiltered}" ]]; then
    printf 'locale %s does not treat U+2003 as a space; the test would be vacuous\n' "${_utf8_locale}" >&2
    return 1
  fi
  [ "${_unfiltered}" = "${_prefiltered}" ]
}

@test "make -C prefilter: a file with no candidate yields no lines and status 0" {
  printf 'echo no flag here\n' > "${BATS_TEST_TMPDIR}/none.txt"
  run _make_c_prefiltered_lines "${BATS_TEST_TMPDIR}/none.txt"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "make -C prefilter: an invalid pattern fails and names the file" {
  local _fixture="${REPO_ROOT}/tests/fixtures/make_c_prefilter_edges.txt"
  run _make_c_prefiltered_lines "${_fixture}" '('
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"grep exited 2"* ]]
  [[ "${output}" == *"${_fixture}"* ]]
}

@test "make -C prefilter: a failed pattern derivation fails and names the file" {
  _make_c_prefilter_re() { return 1; }
  local _fixture="${REPO_ROOT}/tests/fixtures/make_c_prefilter_edges.txt"
  run _make_c_prefiltered_lines "${_fixture}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"pattern derivation failed for"* ]]
  [[ "${output}" == *"${_fixture}"* ]]
}

@test "make -C prefilter: a missing file fails and names it" {
  local _missing="${BATS_TEST_TMPDIR}/does-not-exist.txt"
  run _make_c_prefiltered_lines "${_missing}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"_join_continuations failed"* ]]
  [[ "${output}" == *"${_missing}"* ]]
}

@test "make -C prefilter: derivation refuses a regex without the (^| anchor" {
  run _make_c_prefilter_re '([[:space:]])-C'
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"_MAKE_C_FORM_RE no longer starts with (^|"* ]]
}

@test "every stdout-capturing make -C invocation in-domain is guarded or measuring, both sets nonempty" {
  local -a _domain_files=()
  local _rel
  while IFS= read -r _rel; do
    [ -z "${_rel}" ] && continue
    _domain_files+=("${REPO_ROOT}/${_rel}")
  done < <(_git_ls_clean 'tests/*.bats' 'tests/*.bash')
  [ "${#_domain_files[@]}" -gt 0 ]

  local -a _candidates=()
  local _f _lineno _content _lines
  for _f in "${_domain_files[@]}"; do
    _lines="$(_make_c_prefiltered_lines "${_f}")" || return 1
    while IFS=: read -r _lineno _content; do
      [ -z "${_lineno}" ] && continue
      _is_make_c_candidate "${_content}" || continue
      # comment line: only whitespace then '#' after the line number
      [[ "${_content}" =~ ^[[:space:]]*# ]] && continue
      # @test description line -- this Case's own @test line literally
      # contains the phrase "make -C invocation"
      [[ "${_content}" =~ ^@test ]] && continue
      # bypass 5: a grep-led line checking a mock call log, not performing
      # a real invocation -- UNLESS it does so via command or process
      # substitution
      if [[ "${_content}" =~ ^[[:space:]]*grep[[:space:]] ]] \
        && [[ "${_content}" != *'$('* ]] \
        && [[ "${_content}" != *'<('* ]] \
        && [[ "${_content}" != *'`'* ]]; then
        continue
      fi
      _candidates+=("${_f}:${_lineno}:${_content}")
    done <<< "${_lines}"
  done
  [ "${#_candidates[@]}" -gt 0 ]

  local _guarded=0 _measuring=0 _neither=0 _c _rest _content _seg
  for _c in "${_candidates[@]}"; do
    # "file:lineno:content" -- content itself may contain colons, so only
    # the first two fields (file, lineno) are stripped off, not split on
    # every colon.
    _rest="${_c#*:}"
    _content="${_rest#*:}"
    # bypass 4: reclassify per `;`/`&&`/`|`-delimited segment, not per whole
    # line, so a second invocation sharing a line with a guarded first one
    # cannot hide behind the first one's guard.
    while IFS= read -r _seg; do
      _is_make_c_candidate "${_seg}" || continue
      if [[ "${_seg}" == *"--no-print-directory"* ]]; then
        _guarded=$((_guarded + 1))
      elif [[ "${_seg}" == *"env -u MAKEFLAGS"* || "${_seg}" =~ ${_EMPTY_MAKEFLAGS_RE} ]]; then
        _measuring=$((_measuring + 1))
      else
        _neither=$((_neither + 1))
        printf 'neither guarded nor measuring: %s -- segment: %s\n' "${_c}" "${_seg}" >&2
      fi
    done < <(PATH="${CLEAN_PATH}" sed -E 's/(&&|\|\||;|\|)/\n/g' <<< "${_content}")
  done
  printf 'domain_files=%s candidates=%s guarded=%s measuring=%s neither=%s\n' \
    "${#_domain_files[@]}" "${#_candidates[@]}" "${_guarded}" "${_measuring}" "${_neither}" >&2

  [ "${_neither}" -eq 0 ]
  [ "${_guarded}" -gt 0 ]
  [ "${_measuring}" -gt 0 ]
}

# Case 6: Makefile:81 in the plan's own numbering (Makefile:91 in the current
# file -- the plan was written against an earlier line count) is
# `test: lint test-python`. A plan or a later edit that trims the
# prerequisite list to just `lint` would silently drop the Python suite from
# `make test` while `make test` itself kept exiting 0 -- this guards that the
# dependency survives, independent of which line number it lives on.
@test "test still depends on both lint and test-python" {
  grep -qE '^test:[[:space:]]+.*\blint\b' "${REPO_ROOT}/Makefile"
  grep -qE '^test:[[:space:]]+.*\btest-python\b' "${REPO_ROOT}/Makefile"
}

# ---------------------------------------------------------------------------
# Oracle cases: pin the derived SHELL_FILES set from BOTH directions.
#
# SHELL_FILES is content-derived (scripts/list-shell-files.sh: every tracked
# file whose first line is a bash/sh shebang), replacing a pathspec
# ('*.sh' '*.bash' plus two named hooks) that could not express "every
# tracked shell script" -- shell.md. Oracle cases 1-10 below assert the new
# set is not too SMALL (still a superset of everything the old pathspec
# found, plus the specific extensionless files the old approach missed).
# Oracle case 11 asserts the set is not too LARGE -- the property a pathspec
# cannot deliver at all, because a directory glob wide enough to catch
# extensionless mocks also catches every non-shell file living beside them.
# Measured this session: cases 1-10 all stay green even if SHELL_FILES were
# re-implemented as a pathspec that happens to produce the identical 101
# files this repo has today. Case 11 is the one case that distinguishes the
# two mechanisms.
# ---------------------------------------------------------------------------

# Oracle case 1: the name oracle -- the exact pathspec SHELL_FILES replaced
# -- must itself be non-empty, or case 2's subset assertion below would be
# vacuously true (behavior.md: an empty-set oracle can only agree).
@test "oracle case 1: the old SHELL_FILES pathspec is itself non-empty" {
  run _git_ls_clean '*.sh' '*.bash' 'scripts/pre-push' 'scripts/commit-msg'
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]
}

# Oracle case 2: every file the old pathspec matched must still be a member
# of the new, content-derived SHELL_FILES. This is a different-mechanism
# oracle -- name-derived, checking a content-derived production value -- per
# behavior.md's "a check derived from the same decision as the thing it
# checks cannot falsify it".
@test "oracle case 2: every file matched by the old SHELL_FILES pathspec is present in SHELL_FILES" {
  name_oracle="$(_git_ls_clean '*.sh' '*.bash' 'scripts/pre-push' 'scripts/commit-msg' | LC_ALL=C sort -u)"
  [ -n "${name_oracle}" ]

  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  resolved="$(_sorted_lines_from_space_list "${output}")"

  missing=""
  while IFS= read -r f; do
    [ -z "${f}" ] && continue
    printf '%s\n' "${resolved}" | grep -qxF "${f}" || missing="${missing}${f}\n"
  done <<< "${name_oracle}"

  if [ -n "${missing}" ]; then
    printf 'missing from SHELL_FILES:\n%b' "${missing}" >&2
  fi
  [ -z "${missing}" ]
}

# Oracle case 3: SHELL_FILES is non-empty on the real repo, and `make lint`
# fails closed -- rather than silently passing having linted nothing -- when
# it is forced empty. `SHELL_FILES=` on the command line overrides the `:=`
# assignment in the Makefile (GNU make command-line variables win over any
# in-file assignment unless the Makefile uses `override`); confirmed this
# session the recipe's own empty-list guard (Makefile:69) fires and make
# exits non-zero.
@test "oracle case 3: SHELL_FILES is non-empty, and make lint refuses to pass when it is forced empty" {
  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]

  run env PATH="${CLEAN_PATH}" make --no-print-directory -C "${REPO_ROOT}" lint SHELL_FILES=
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"EMPTY"* ]]
}

# Oracle case 4: SHELL_FILES and ZSH_FILES stay disjoint, with non-emptiness
# of BOTH asserted before the disjointness check in the same test -- an
# empty set is trivially disjoint from anything, so a self-contained case
# must rule that out first rather than relying on a separate test elsewhere
# in this file to have already done so.
@test "oracle case 4: SHELL_FILES and ZSH_FILES are both non-empty, and only then checked disjoint except the known overlap" {
  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  shell_files="$(_sorted_lines_from_space_list "${output}")"
  [ -n "${shell_files}" ]

  run _make_print ZSH_FILES
  [ "${status}" -eq 0 ]
  zsh_files="$(_sorted_lines_from_space_list "${output}")"
  [ -n "${zsh_files}" ]

  overlap="$(LC_ALL=C comm -12 <(printf '%s\n' "${shell_files}") <(printf '%s\n' "${zsh_files}"))"
  unexpected_overlap="$(LC_ALL=C comm -23 <(printf '%s\n' "${overlap}") <(printf '%s\n' "${_KNOWN_SHELL_ZSH_OVERLAP}"))"
  if [ -n "${unexpected_overlap}" ]; then
    printf 'unexpected SHELL_FILES/ZSH_FILES overlap:\n%s\n' "${unexpected_overlap}" >&2
  fi
  [ -z "${unexpected_overlap}" ]
}

# uutils regression guard. Ubuntu 26.04's /usr/bin/sort and /usr/bin/comm are
# uutils, and uutils comm rejects uutils sort output collated under
# en_US.UTF-8 (C and C.UTF-8 collate bytewise and hide it). The tests above
# resolve sort and comm through the session PATH, which puts GNU gnubin first
# on claude and workstation, so they cannot see a dropped LC_ALL=C. This one
# forces /usr/bin first and pins en_US.UTF-8; the helper's LC_ALL=C prefix on
# sort overrides that pin and is what this test guards. uutils comm compares
# bytes in any locale, so the comm prefix is for GNU comm, which honours
# locale, and this test cannot see it dropped. A failing uutils comm still
# prints the right overlap, so its exit status and stderr are asserted
# directly.
@test "disjointness pipeline holds under uutils sort and comm in en_US.UTF-8" {
  /usr/bin/sort --version 2>/dev/null | grep -q uutils || skip "/usr/bin/sort is not uutils"
  /usr/bin/comm --version 2>/dev/null | grep -q uutils || skip "/usr/bin/comm is not uutils"
  locale -a 2>/dev/null | grep -qiE '^en_US\.utf-?8$' || skip "en_US.UTF-8 locale not generated"

  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  local shell_list="${output}"
  run _make_print ZSH_FILES
  [ "${status}" -eq 0 ]
  local zsh_list="${output}"

  local dir="${BATS_TEST_TMPDIR}/uutils"
  mkdir -p "${dir}"
  local rc=0
  (
    export PATH="/usr/bin:${PATH}" LC_ALL=en_US.UTF-8
    _sorted_lines_from_space_list "${shell_list}" > "${dir}/shell"
    _sorted_lines_from_space_list "${zsh_list}" > "${dir}/zsh"
    LC_ALL=C comm -12 "${dir}/shell" "${dir}/zsh" > "${dir}/overlap" 2> "${dir}/comm.err"
  ) || rc=$?
  cat "${dir}/comm.err" >&2
  [ "${rc}" -eq 0 ]
  run -1 grep -q 'not in sorted order' "${dir}/comm.err"
  [ "$(cat "${dir}/overlap")" = "${_KNOWN_SHELL_ZSH_OVERLAP}" ]
  unexpected="$(LC_ALL=C comm -23 "${dir}/overlap" <(printf '%s\n' "${_KNOWN_SHELL_ZSH_OVERLAP}"))"
  [ -z "${unexpected}" ]
}

# Oracle case 5: the shebang-form matrix, built in a fixture repo rather than
# asserted against this repo's own tracked files -- the matrix needs
# rejected forms (zsh, fish) this repo does not carry. Includes a shebang-
# and-nothing-else fixture with NO trailing newline: `read` returns 1 at
# EOF-without-delimiter while still populating the variable
# (scripts/list-shell-files.sh's own comment), and no tracked file in this
# repo has that shape, so nothing else would catch a regression in that
# guard.
@test "oracle case 5: the shebang-form matrix is classified correctly, in a fixture repo" {
  fixture="${BATS_TEST_TMPDIR}/shebang-fixture"
  mkdir -p "${fixture}"
  PATH="${CLEAN_PATH}" git -C "${fixture}" init --quiet
  PATH="${CLEAN_PATH}" git -C "${fixture}" config user.email "test@test.com"
  PATH="${CLEAN_PATH}" git -C "${fixture}" config user.name "Test"

  printf '#!/usr/bin/env bash\necho a\n' > "${fixture}/accept-env-bash"
  printf '#!/bin/bash\necho a\n' > "${fixture}/accept-bin-bash"
  printf '#!/bin/bash -e\necho a\n' > "${fixture}/accept-bin-bash-flag"
  printf '#!/bin/sh\necho a\n' > "${fixture}/accept-bin-sh"
  printf '#!/usr/bin/env sh\necho a\n' > "${fixture}/accept-env-sh"
  printf '#!/usr/bin/env bash' > "${fixture}/accept-no-trailing-newline"
  printf '#!/usr/bin/env zsh\necho a\n' > "${fixture}/reject-env-zsh"
  printf '#!/bin/zsh\necho a\n' > "${fixture}/reject-bin-zsh"
  printf '#!/usr/bin/zsh -f\necho a\n' > "${fixture}/reject-bin-zsh-flag"
  printf '#!/usr/bin/env fish\necho a\n' > "${fixture}/reject-env-fish"

  for f in accept-env-bash accept-bin-bash accept-bin-bash-flag accept-bin-sh \
           accept-env-sh accept-no-trailing-newline reject-env-zsh reject-bin-zsh \
           reject-bin-zsh-flag reject-env-fish; do
    PATH="${CLEAN_PATH}" git -C "${fixture}" add "${f}"
  done
  PATH="${CLEAN_PATH}" git -C "${fixture}" commit --quiet -m "shebang matrix fixture"

  run bash -c "cd '${fixture}' && PATH='${CLEAN_PATH}' '${REPO_ROOT}/scripts/list-shell-files.sh'"
  [ "${status}" -eq 0 ]
  resolved="$(printf '%s\n' "${output}" | LC_ALL=C sort -u)"

  missing_accepted=""
  for f in accept-env-bash accept-bin-bash accept-bin-bash-flag accept-bin-sh \
           accept-env-sh accept-no-trailing-newline; do
    printf '%s\n' "${resolved}" | grep -qxF "${f}" || missing_accepted="${missing_accepted}${f} "
  done
  if [ -n "${missing_accepted}" ]; then
    printf 'expected accepted, missing: %s\n' "${missing_accepted}" >&2
  fi
  [ -z "${missing_accepted}" ]

  present_rejected=""
  for f in reject-env-zsh reject-bin-zsh reject-bin-zsh-flag reject-env-fish; do
    printf '%s\n' "${resolved}" | grep -qxF "${f}" && present_rejected="${present_rejected}${f} "
  done
  if [ -n "${present_rejected}" ]; then
    printf 'expected rejected, present: %s\n' "${present_rejected}" >&2
  fi
  [ -z "${present_rejected}" ]
}

# Oracle case 6: SHELL_FILES survives a leaked GIT_DIR pointed at a decoy
# repo -- the same hazard the existing "print-ZSH_FILES survives a leaked
# GIT_DIR" test above guards (ci.md: git exports GIT_DIR into the pre-push
# hook when the push originates from a worktree). scripts/list-shell-files.sh
# does its own env -u strip internally rather than relying on a Makefile-
# level prefix (see the script's own header), so this proves that strip
# holds under `make print-SHELL_FILES` specifically.
@test "oracle case 6: make print-SHELL_FILES survives a leaked GIT_DIR pointed at a decoy repo" {
  decoy="${BATS_TEST_TMPDIR}/decoy-shell"
  mkdir -p "${decoy}"
  PATH="${CLEAN_PATH}" git -C "${decoy}" init --quiet
  PATH="${CLEAN_PATH}" git -C "${decoy}" config user.email "test@test.com"
  PATH="${CLEAN_PATH}" git -C "${decoy}" config user.name "Test"
  printf '#!/usr/bin/env bash\necho hi\n' > "${decoy}/a.sh"
  PATH="${CLEAN_PATH}" git -C "${decoy}" add a.sh
  PATH="${CLEAN_PATH}" git -C "${decoy}" commit --quiet -m "decoy"

  run env GIT_DIR="${decoy}/.git" PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" print-SHELL_FILES
  [ "${status}" -eq 0 ]
  resolved="$(_sorted_lines_from_space_list "${output}")"

  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  expected="$(_sorted_lines_from_space_list "${output}")"

  if [ "${resolved}" != "${expected}" ]; then
    printf 'resolved (leaked GIT_DIR):\n%s\nexpected (clean):\n%s\n' "${resolved}" "${expected}" >&2
  fi
  [ "${resolved}" = "${expected}" ]
}

# Oracle case 7: two named, real, previously-out-of-scope files must both be
# members of SHELL_FILES today -- tests/mocks/brew (one of the 64
# extensionless mocks a pathspec left invisible) and config/local.sh.example
# (a *.sh.example file no '*.sh'/'*.bash' pathspec matches, since the
# extension is ".example", not ".sh"). Neither is producible by re-deriving
# a name from a filename pattern -- both require reading the file's actual
# first line.
@test "oracle case 7: tests/mocks/brew and config/local.sh.example are both members of SHELL_FILES" {
  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  resolved="$(_sorted_lines_from_space_list "${output}")"

  printf '%s\n' "${resolved}" | grep -qxF "tests/mocks/brew"
  printf '%s\n' "${resolved}" | grep -qxF "config/local.sh.example"
}

# Oracle case 8: the script itself exits 0 on the real repo. Deliberately NOT
# a count assertion -- tdd.md's Coverage Denominators and this file's own
# Case 4 commentary both record that a hardcoded or predicate-derived count
# reference breaks on a legitimate file addition/deletion (measured twice:
# once on a legitimate deletion, once on a python-shebang mock). Exit status
# plus oracle case 2's superset check above is the whole floor.
@test "oracle case 8: scripts/list-shell-files.sh exits 0 against the real repo" {
  run bash -c "cd '${REPO_ROOT}' && PATH='${CLEAN_PATH}' \
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    bash scripts/list-shell-files.sh"
  [ "${status}" -eq 0 ]
}

# Oracle case 9: print-SHELL_FILES's line count is equal and nonzero across a
# <4 make and a >=4 make -- the SHELL_FILES analogue of this file's existing
# Case 1 (which covers print-ZSH_FILES). Requires both arms; skips with a
# stated reason rather than passing vacuously when only one is available
# (shell.md pitfall G).
@test "oracle case 9: print-SHELL_FILES line count is equal and nonzero across a <4 make and a >=4 make" {
  local _make_lt4 _make_ge4 _lt4_count _ge4_count
  _make_lt4="$(_find_make_lt4)" \
    || skip "no <4 arm: /usr/bin/make is missing or already >=4 on this host"
  _make_ge4="$(_find_make_ge4)" \
    || skip "no >=4 arm: no make/gmake >=4 found on PATH"

  run env -u MAKEFLAGS PATH="${CLEAN_PATH}" "${_make_lt4}" -C "${REPO_ROOT}" print-SHELL_FILES
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]
  _lt4_count="${#lines[@]}"

  run env -u MAKEFLAGS PATH="${CLEAN_PATH}" "${_make_ge4}" -C "${REPO_ROOT}" print-SHELL_FILES
  [ "${status}" -eq 0 ]
  [ -n "${output}" ]
  _ge4_count="${#lines[@]}"

  if [ "${_lt4_count}" -ne "${_ge4_count}" ]; then
    printf '<4 (%s) line count %s != >=4 (%s) line count %s\n' \
      "${_make_lt4}" "${_lt4_count}" "${_make_ge4}" "${_ge4_count}" >&2
  fi
  [ "${_lt4_count}" -eq "${_ge4_count}" ]
}

# Oracle case 10: the CI empty-list guard's shell logic. `make
# print-SHELL_FILES` emits one space-separated line; `tr ' ' '\n' | grep -c .`
# turns that into a real per-file count. Without the `tr` step, a bare
# `xargs -I{}` reads the single line as ONE replacement unit and invokes its
# command exactly once, not once per file -- demonstrated here directly
# rather than asserted, so a change to either step is caught.
@test "oracle case 10: the CI empty-list guard needs tr -- xargs -I{} alone treats the space-list as one unit" {
  run _make_print SHELL_FILES
  [ "${status}" -eq 0 ]
  raw="${output}"
  [ -n "${raw}" ]

  file_count="$(printf '%s' "${raw}" | tr ' ' '\n' | grep -c .)"
  [ "${file_count}" -gt 0 ]
  word_count="$(printf '%s' "${raw}" | wc -w | tr -d ' ')"
  [ "${file_count}" -eq "${word_count}" ]

  arg_invocations="$(printf '%s\n' "${raw}" | PATH="${CLEAN_PATH}" xargs -I{} printf 'X\n' | wc -l | tr -d ' ')"
  if [ "${arg_invocations}" -ne 1 ] || [ "${file_count}" -le 1 ]; then
    printf 'xargs -I{} invocations=%s file_count(tr)=%s\n' "${arg_invocations}" "${file_count}" >&2
  fi
  [ "${arg_invocations}" -eq 1 ]
  [ "${file_count}" -gt 1 ]
}

# Oracle case 11: the property a pathspec cannot deliver, because it is the
# only case that asserts the set is not too LARGE rather than not too small.
# Built in a fixture repo with two extensionless files under tests/mocks/ --
# fixture-data (plain data, no shebang) and python-helper (a real shebang,
# but python3, not bash/sh) -- plus bash-helper as a positive control, so an
# empty-result bug in the derivation cannot masquerade as correct exclusion.
# Deliberately extensionless: shell.md's own rationale for this design is
# that a directory glob wide enough to reach extensionless mocks (the shape
# 'tests/mocks/*' would need, to catch tests/mocks/brew per oracle case 7)
# cannot also express "only the shell ones" -- a `.md` fixture would be
# excludable by name (':(exclude)*.md') and would prove nothing.
#
# RED verified this session: pointing the derivation at that wide pathspec
# instead of the script incorrectly includes BOTH tests/mocks/fixture-data
# and tests/mocks/python-helper, while the real script (scripts/list-shell-
# files.sh) correctly excludes both. See task report for the literal output.
@test "oracle case 11: a non-shell and a non-bash/sh-shebang file under tests/mocks/ are absent from SHELL_FILES, though a directory-glob pathspec would include them" {
  fixture="${BATS_TEST_TMPDIR}/mocks-fixture"
  mkdir -p "${fixture}/tests/mocks"
  PATH="${CLEAN_PATH}" git -C "${fixture}" init --quiet
  PATH="${CLEAN_PATH}" git -C "${fixture}" config user.email "test@test.com"
  PATH="${CLEAN_PATH}" git -C "${fixture}" config user.name "Test"

  printf 'not a script, just fixture data\n' > "${fixture}/tests/mocks/fixture-data"
  printf '#!/usr/bin/env python3\nprint("hi")\n' > "${fixture}/tests/mocks/python-helper"
  printf '#!/usr/bin/env bash\necho hi\n' > "${fixture}/tests/mocks/bash-helper"

  PATH="${CLEAN_PATH}" git -C "${fixture}" add tests/mocks/fixture-data
  PATH="${CLEAN_PATH}" git -C "${fixture}" add tests/mocks/python-helper
  PATH="${CLEAN_PATH}" git -C "${fixture}" add tests/mocks/bash-helper
  PATH="${CLEAN_PATH}" git -C "${fixture}" commit --quiet -m "mocks fixture"

  run bash -c "cd '${fixture}' && PATH='${CLEAN_PATH}' '${REPO_ROOT}/scripts/list-shell-files.sh'"
  [ "${status}" -eq 0 ]
  content_derived="$(printf '%s\n' "${output}" | LC_ALL=C sort -u)"

  # Positive control: the real bash mock must still be found, so an empty
  # or broken derivation cannot masquerade as correct exclusion below.
  printf '%s\n' "${content_derived}" | grep -qxF "tests/mocks/bash-helper"

  if printf '%s\n' "${content_derived}" | grep -qxF "tests/mocks/fixture-data"; then
    printf 'content-derived set wrongly includes tests/mocks/fixture-data\n' >&2
    false
  fi
  if printf '%s\n' "${content_derived}" | grep -qxF "tests/mocks/python-helper"; then
    printf 'content-derived set wrongly includes tests/mocks/python-helper\n' >&2
    false
  fi

  # The pathspec this design replaced, widened with a directory glob to
  # compensate for extensionless mocks (shell.md: "a directory glob added to
  # compensate cannot express 'only the shell ones'"). It incorrectly sweeps
  # BOTH non-shell fixtures in -- this is the property oracle cases 1-10
  # cannot distinguish, because all of them stay green under this same wide
  # pathspec on the real repo.
  wide_pathspec="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    PATH="${CLEAN_PATH}" git -C "${fixture}" ls-files '*.sh' '*.bash' 'tests/mocks/*' | LC_ALL=C sort -u)"
  printf '%s\n' "${wide_pathspec}" | grep -qxF "tests/mocks/fixture-data"
  printf '%s\n' "${wide_pathspec}" | grep -qxF "tests/mocks/python-helper"
}

@test "make test depends on check-lock, which catches a manifest the lock cannot satisfy" {
  # check-requirements-ci runs `uv export --frozen`, which reads the LOCK -- so
  # an unchanged lock renders unchanged output and the drift gate passes even
  # when pyproject.toml has moved. Measured 2026-08-22: bump a constraint,
  # leave uv.lock alone, and the drift gate returns 0 while `uv lock --check`
  # returns non-zero. Rendering-to-lock and lock-to-manifest are different
  # relationships; only one of them had a gate before this.
  grep -qE '^test:.*check-lock' "${REPO_ROOT}/Makefile"
  grep -qE '^check-lock:' "${REPO_ROOT}/Makefile"
  # and it must resolve the pinned uv inside its recipe (fail closed), never
  # via a parse-time PATH lookup
  grep -A2 '^check-lock:' "${REPO_ROOT}/Makefile" | grep -q 'PINNED_UV_RESOLVE'
  grep -A2 '^check-requirements-ci:' "${REPO_ROOT}/Makefile" | grep -q 'PINNED_UV_RESOLVE'
  grep -qE '^PINNED_UV_RESOLVE = .*resolve_pinned_uv' "${REPO_ROOT}/Makefile"
  ! command grep -q 'ifeq ($(UV),)' "${REPO_ROOT}/Makefile"
}

@test "lint skip hint names setup_env.sh -t developer on non-Darwin" {
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    _OVERRIDE_PLATFORM=Linux PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" lint SHELLCHECK=
  [[ "${output}" == *"shellcheck not found, skipping"* ]]
  [[ "${output}" == *"./setup_env.sh -t developer on Ubuntu"* ]]
  [[ "${output}" != *"brew install shellcheck"* ]]
}

@test "lint skip hint names brew install shellcheck on Darwin" {
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    _OVERRIDE_PLATFORM=Darwin PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" lint SHELLCHECK=
  [[ "${output}" == *"shellcheck not found, skipping"* ]]
  [[ "${output}" == *"brew install shellcheck"* ]]
  [[ "${output}" != *"setup_env.sh -t developer"* ]]
}

@test "lint skip hint follows uname -s when _OVERRIDE_PLATFORM is unset" {
  # The two cases above both set the override, so neither exercises the
  # default every real run takes. Derive the expectation independently of
  # the recipe: a hardcoded platform in the Makefile then fails on whichever
  # host it does not name.
  local _want _not
  if [ "$(uname -s)" = Darwin ]; then
    _want="brew install shellcheck"; _not="setup_env.sh -t developer"
  else
    _want="./setup_env.sh -t developer on Ubuntu"; _not="brew install shellcheck"
  fi
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    -u _OVERRIDE_PLATFORM PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" lint SHELLCHECK=
  [[ "${output}" == *"shellcheck not found, skipping"* ]]
  [[ "${output}" == *"${_want}"* ]]
  [[ "${output}" != *"${_not}"* ]]
}

# --- REQUIRE_TOOLS: CI may not skip ----------------------------------------
# Every tool guard in make test (shellcheck and the lib-trap scanner in lint,
# python3 in test-python and check-claude-md-budget) skips rather than fails
# (uv is not among them: the pinned-uv checks fail closed regardless, see
# tests/setup_env/pinned_uv.bats), so a machine without the tool can still commit the change that installs it. CI installs each of them
# before make runs, but its make test ran through the same skips: had an
# install step been removed, moved or failed to land on PATH, CI would have
# reported green having run none of those checks. REQUIRE_TOOLS=1 turns every
# skip into a failure, and every CI job that runs one of these targets sets it.

# One row per guard: target, command-line override that makes the tool look
# absent, the noun both messages name, and the remedy the refusal must give:
# where CI actually gets the tool. The lint rows also clear SHELLCHECK so the
# run is fast; each scanner row asserts its own message.
_require_tools_cases() {
  printf '%s\n' \
    "lint|SHELLCHECK=|shellcheck not found|CI installs the pinned shellcheck before lint; check that step" \
    "lint|LIB_TRAP_SCANNER=${BATS_TEST_TMPDIR}/absent-scanner.sh|absent-scanner.sh missing|a tracked file; restore it" \
    "lint|BATS_AND_SCANNER=${BATS_TEST_TMPDIR}/absent-and-scanner.sh|absent-and-scanner.sh missing|a tracked file; restore it" \
    "test-python|PYTHON3=|python3 not found|the CI runner image provides it; check the job's runs-on image" \
    "check-claude-md-budget|PYTHON3=|python3 not found|the CI runner image provides it; check the job's runs-on image"
}

_require_tools_make() {
  # $1 = REQUIRE_TOOLS value or "unset"; $2 = target; $3 = override.
  local _req=(REQUIRE_TOOLS="$1")
  [[ "$1" == unset ]] && _req=(-u REQUIRE_TOOLS)
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    "${_req[@]}" PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" "$2" "$3" SHELLCHECK=
}

@test "REQUIRE_TOOLS=1 turns every make test tool skip into a failure" {
  local _row _target _override _noun _remedy _n=0
  while IFS='|' read -r _target _override _noun _remedy; do
    _require_tools_make 1 "${_target}" "${_override}"
    [ "$status" -ne 0 ] || { printf '%s %s: rc 0\n%s\n' "${_target}" "${_override}" "$output"; return 1; }
    [[ "${output}" == *"${_noun} and REQUIRE_TOOLS=1: refusing to skip"* ]] \
      || { printf '%s %s: no refusal\n%s\n' "${_target}" "${_override}" "$output"; return 1; }
    [[ "${output}" != *"skipping"* ]] \
      || { printf '%s %s: skipped anyway\n%s\n' "${_target}" "${_override}" "$output"; return 1; }
    _n=$((_n + 1))
  done < <(_require_tools_cases)
  [ "${_n}" -eq 5 ]
}

@test "REQUIRE_TOOLS=1 refusal names where CI actually gets each tool" {
  # No CI step installs python3 (the runner image ships it), so its refusal
  # must not send the reader to an install step, as shellcheck's refusal rightly does.
  local _target _override _noun _remedy _n=0
  while IFS='|' read -r _target _override _noun _remedy; do
    _require_tools_make 1 "${_target}" "${_override}"
    [[ "${output}" == *"${_remedy}"* ]] \
      || { printf '%s %s: remedy not "%s"\n%s\n' "${_target}" "${_override}" "${_remedy}" "$output"; return 1; }
    if [[ "${_noun}" == "python3 not found" ]]; then
      [[ "${output}" != *"CI installs"* ]] \
        || { printf '%s: python3 refusal claims an install step\n%s\n' "${_target}" "$output"; return 1; }
    fi
    _n=$((_n + 1))
  done < <(_require_tools_cases)
  [ "${_n}" -eq 5 ]
}

@test "every make test tool guard still skips, and passes, with REQUIRE_TOOLS unset, 0 or empty" {
  # The skip is the point locally: a hard fail would lock a machine out of
  # committing the change that installs the tool.
  local _target _override _noun _remedy _v _n=0
  while IFS='|' read -r _target _override _noun _remedy; do
    for _v in unset 0 ""; do
      _require_tools_make "${_v}" "${_target}" "${_override}"
      [ "$status" -eq 0 ] \
        || { printf '%s %s REQUIRE_TOOLS=%s: rc %s\n%s\n' "${_target}" "${_override}" "${_v}" "$status" "$output"; return 1; }
      [[ "${output}" == *"${_noun}, skipping"* ]] \
        || { printf '%s %s REQUIRE_TOOLS=%s: no skip\n%s\n' "${_target}" "${_override}" "${_v}" "$output"; return 1; }
      _n=$((_n + 1))
    done
  done < <(_require_tools_cases)
  [ "${_n}" -eq 15 ]
}

@test "REQUIRE_TOOLS=1 is inert when every tool is present" {
  command -v shellcheck >/dev/null || skip "no shellcheck on this host"
  bash -c 'cd "$1" && source lib/constants.sh; source lib/helpers.sh; resolve_pinned_uv' _ "${REPO_ROOT}" >/dev/null 2>&1 \
    || skip "no pinned uv on this host"
  command -v python3 >/dev/null || skip "no python3 on this host"
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    REQUIRE_TOOLS=1 \
    make --no-print-directory -C "${REPO_ROOT}" lint check-lock check-claude-md-budget
  [ "$status" -eq 0 ]
  [[ "${output}" == *"shellcheck OK"* ]]
  [[ "${output}" != *"refusing to skip"* ]]
}

@test "every CI job that runs a guarded root make target sets REQUIRE_TOOLS=1" {
  # Per job, honouring working-directory: the powershell job's `make test`
  # runs powershell/Makefile, which has none of these guards.
  local _wf="${REPO_ROOT}/.github/workflows/ci.yml" _report
  _report="$(awk '
    function flush() {
      if (job != "" && guarded) printf "%s %s\n", job, (has_env ? "SET" : "MISSING")
    }
    /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
      flush(); job = $1; sub(/:$/, "", job); guarded = 0; has_env = 0; wd = 0; next
    }
    /^      - / { wd = 0 }
    /^        working-directory:/ { wd = 1 }
    /REQUIRE_TOOLS: "1"/ { has_env = 1 }
    !wd && /make([[:space:]]+-[^[:space:]]+)*[[:space:]]+(lint|test|test-prereqs|check-lock|check-requirements-ci|test-python|check-claude-md-budget)([[:space:]]|$)/ { guarded = 1 }
    END { flush() }
  ' "${_wf}")"
  printf '%s\n' "${_report}"
  # Positive control: the two jobs known to run make test's guards are found.
  [[ "${_report}" == *"test-shard "* ]]
  [[ "${_report}" == *"test-macos-shard "* ]]
  ! command grep -q ' MISSING$' <<<"${_report}"
}

# --- parallel shellcheck passes (xargs -n 4 -P $(JOBS)) ---------------------

_lint_fixture() {
  # Writes <name> with a bash shebang and the given body into BATS_TEST_TMPDIR.
  local _name="$1" _body="$2"
  printf '#!/usr/bin/env bash\n%s\n' "${_body}" > "${BATS_TEST_TMPDIR}/${_name}"
  printf '%s' "${BATS_TEST_TMPDIR}/${_name}"
}

_lint_run() {
  # $1 = SHELL_FILES, $2 = BATS_FILES. ZSH_FILES is one clean fixture.
  local _zsh="${BATS_TEST_TMPDIR}/ok.zsh"
  printf 'print ok\n' > "${_zsh}"
  run env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    PATH="${CLEAN_PATH}" \
    make --no-print-directory -C "${REPO_ROOT}" lint \
    SHELL_FILES="$1" BATS_FILES="$2" ZSH_FILES="${_zsh}"
}

_clean_shell_files() {
  local _i _list=""
  for _i in 1 2 3 4 5; do
    _list+="$(_lint_fixture "c${_i}.sh" 'printf "%s\n" "$1"') "
  done
  printf '%s' "${_list}"
}

# The fake is a byte-pinned copy from ai-config, so an info-level finding in it cannot be
# suppressed inline; the recipe lints it at warning severity.
@test "lint accepts the byte-pinned gitleaks-fake and still fails an info finding beside it" {
  command -v shellcheck > /dev/null || skip "shellcheck absent"
  local _clean _info _bats
  _clean="$(_clean_shell_files)"
  _info="$(_lint_fixture info.sh "echo '\$HOME'")"
  _bats="$(_lint_fixture ok.bats 'printf "%s\n" ok')"
  _lint_run "${_clean} tests/helpers/gitleaks-fake" "${_bats}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"shellcheck OK"* ]]
  _lint_run "${_clean} tests/helpers/gitleaks-fake ${_info}" "${_bats}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"shellcheck FAIL"* ]]
}

@test "lint shellcheck pass fails when a sixth-position file has a finding" {
  command -v shellcheck > /dev/null || skip "shellcheck absent"
  local _clean _bad _bats
  _clean="$(_clean_shell_files)"
  _bad="$(_lint_fixture bad.sh 'echo $1')"
  _bats="$(_lint_fixture ok.bats 'printf "%s\n" ok')"
  _lint_run "${_clean}${_bad}" "${_bats}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"shellcheck FAIL"* ]]
  [[ "${output}" != *"shellcheck OK"* ]]
}

@test "lint shellcheck bats pass fails on a warning-level finding" {
  command -v shellcheck > /dev/null || skip "shellcheck absent"
  local _clean _bats
  _clean="$(_clean_shell_files)"
  _bats="$(_lint_fixture bad.bats 'cd /nonexistent')"
  _lint_run "${_clean}" "${_bats}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"shellcheck bats FAIL"* ]]
  [[ "${output}" != *"shellcheck bats OK"* ]]
}

@test "lint passes both shellcheck passes when every fixture is clean" {
  command -v shellcheck > /dev/null || skip "shellcheck absent"
  local _clean _bats
  _clean="$(_clean_shell_files)"
  _bats="$(_lint_fixture ok.bats 'printf "%s\n" ok')"
  _lint_run "${_clean}" "${_bats}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"shellcheck OK"* ]]
  [[ "${output}" == *"shellcheck bats OK"* ]]
}

@test "Makefile runs both shellcheck passes through xargs -n 4 -P \$(JOBS)" {
  local _line _pat
  # Comment lines are dropped first: a comment carrying the xargs string must
  # not satisfy the pin while the real recipe line is serial.
  for _pat in 'SHELL_FILES.*shellcheck &&' 'BATS_FILES.*shellcheck --severity=warning'; do
    _line="$(command grep -v '^[[:space:]]*#' "${REPO_ROOT}/Makefile" | command grep -E "${_pat}" | head -1)"
    [[ "${_line}" == *'xargs -n 4 -P $(JOBS)'* ]]
  done
}
