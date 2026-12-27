#!/usr/bin/env bats

# `run !` (negated run) is a 1.5.0 flag; without this declaration bats emits BW02
# on every invocation. ubuntu-latest ships 1.10.0 via apt and the dev machines
# 1.14.0, so the floor is satisfied everywhere this runs.
bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  SCRIPT="${REPO_ROOT}/scripts/sync-requirements-ci.sh"
  # The stubs answer --version with this: another version is refused before the export.
  UV_PIN="$(sed -nE 's/^UV_VER="(.*)"$/\1/p' "${REPO_ROOT}/lib/constants.sh")"
  [[ -n "${UV_PIN}" ]]
  # Never point at the tracked file: the drift and missing cases mutate it, and
  # a crash between mutating and restoring would leave the repo dirty.
  TARGET="${BATS_TEST_TMPDIR}/requirements-ci.txt"
  export REQUIREMENTS_CI_TARGET="${TARGET}"
  cp "${REPO_ROOT}/requirements-ci.txt" "${TARGET}"
  # Same reasoning for the second rendering. Both seams must be redirected, or a
  # drift case leaves a tracked file modified.
  RUNTIME_TARGET="${BATS_TEST_TMPDIR}/requirements-runtime-ci.txt"
  export REQUIREMENTS_RUNTIME_CI_TARGET="${RUNTIME_TARGET}"
  cp "${REPO_ROOT}/requirements-runtime-ci.txt" "${RUNTIME_TARGET}"
  CI_TEST_TARGET="${BATS_TEST_TMPDIR}/requirements-ci-test.txt"
  export REQUIREMENTS_CI_TEST_TARGET="${CI_TEST_TARGET}"
  cp "${REPO_ROOT}/requirements-ci-test.txt" "${CI_TEST_TARGET}"
  CI_MUTATION_TARGET="${BATS_TEST_TMPDIR}/requirements-ci-mutation.txt"
  export REQUIREMENTS_CI_MUTATION_TARGET="${CI_MUTATION_TARGET}"
  cp "${REPO_ROOT}/requirements-ci-mutation.txt" "${CI_MUTATION_TARGET}"
  CI_AUDIT_TARGET="${BATS_TEST_TMPDIR}/requirements-ci-audit.txt"
  export REQUIREMENTS_CI_AUDIT_TARGET="${CI_AUDIT_TARGET}"
  cp "${REPO_ROOT}/requirements-ci-audit.txt" "${CI_AUDIT_TARGET}"
}

@test "check passes against the committed rendering" {
  run "${SCRIPT}" check
  [ "${status}" -eq 0 ]
}

@test "check fails when the rendering has drifted" {
  printf 'ruff==0.0.1\n' >> "${TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"DRIFT"* ]]
}

@test "check fails when the rendering is missing entirely" {
  rm -f "${TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"MISSING"* ]]
}

@test "the rendering carries no machine-specific path" {
  # uv's own header echoes the argv it was given, including an absolute
  # --project path. A leaked path would match on a dev machine and never in CI.
  if grep -qE '^[^#]*(/Users/|/home/|/private/)' "${TARGET}"; then
    printf "rendering contains an absolute path\n" >&2
    return 1
  fi
  # positive control: the file must actually have content to scan
  [ "$(grep -c . "${TARGET}")" -gt 100 ]
}

@test "the rendering is hash-pinned" {
  grep -q -- '--hash=sha256:' "${TARGET}"
  grep -q '^ruff==' "${TARGET}"
}

@test "check fails when the RUNTIME rendering has drifted" {
  # The load-bearing case for the two-group loop. Without it the runtime arm
  # could be dead -- never rendered, never compared -- and every other test in
  # this file would still pass, because they all exercise only the test-lint
  # rendering. A loop whose second iteration does nothing is indistinguishable
  # from a correct one unless something drifts exactly there.
  printf 'ansible==0.0.1\n' >> "${RUNTIME_TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"DRIFT"* ]]
  [[ "${output}" == *"requirements-runtime-ci.txt"* ]]
}

@test "check fails when the RUNTIME rendering is missing entirely" {
  rm -f "${RUNTIME_TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"MISSING"* ]]
  [[ "${output}" == *"requirements-runtime-ci.txt"* ]]
}

@test "check reports BOTH renderings, not just the first to fail" {
  # cmd_check continues past a failure rather than returning early, so a run
  # with two broken renderings names both. Returning on the first would hide
  # the second until someone fixed the first and re-ran.
  printf 'ruff==0.0.1\n'    >> "${TARGET}"
  printf 'ansible==0.0.1\n' >> "${RUNTIME_TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"requirements-ci.txt"* ]]
  [[ "${output}" == *"requirements-runtime-ci.txt"* ]]
}

@test "the runtime rendering is hash-pinned and carries no machine-specific path" {
  grep -q -- '--hash=sha256:' "${REPO_ROOT}/requirements-runtime-ci.txt"
  run grep -c -E '/Users/|/home/' "${REPO_ROOT}/requirements-runtime-ci.txt"
  [ "${output}" -eq 0 ]
}

@test "the two renderings are different files with different content" {
  # They are deliberately separate: runtime is the ansible/molecule set with no
  # test tooling, and test-lint is the reverse. This guards against a later
  # "harmonisation" into one file, which would leave runtime useless to the
  # terraform_ansible adoption it was rendered for (dotfiles#232).
  run ! diff -q "${REPO_ROOT}/requirements-ci.txt" \
                "${REPO_ROOT}/requirements-runtime-ci.txt"
  grep -q '^ansible==' "${REPO_ROOT}/requirements-runtime-ci.txt"
  run ! grep -q '^ansible==' "${REPO_ROOT}/requirements-ci.txt"
}

@test "the molecule-plugins[docker] extra is flattened into the runtime rendering" {
  # An extra cannot appear as `pkg[extra]` in a hash-pinned requirements file.
  # uv export resolves it away instead, emitting the extra's dependencies as
  # top-level pins -- so a consumer needs no second, unhashed install line.
  # Measured: [docker] requires docker, requests, selinux.
  local _f="${REPO_ROOT}/requirements-runtime-ci.txt"
  run ! grep -qE '^[A-Za-z0-9._-]+\[' "${_f}"
  for _dep in docker requests selinux; do
    grep -qE "^${_dep}==" "${_f}" || { printf 'missing %s\n' "${_dep}" >&2; return 1; }
  done
}

@test "check fails when the ci-test rendering has drifted" {
  # Third loop iteration. Without this the ci-test arm could be dead and every
  # other case in this file would still pass.
  printf 'ruff==0.0.1\n' >> "${CI_TEST_TARGET}"
  run "${SCRIPT}" check
  [ "$status" -ne 0 ]
  [[ "${output}" == *"requirements-ci-test.txt"* ]]
}

@test "check fails when the ci-mutation rendering has drifted" {
  printf 'cosmic-ray==0.0.1\n' >> "${CI_MUTATION_TARGET}"
  run "${SCRIPT}" check
  [ "$status" -ne 0 ]
  [[ "${output}" == *"requirements-ci-mutation.txt"* ]]
}

@test "ci-test carries none of the mutation whales" {
  # The BOUNDARY guard, and the reason these groups exist at all. ci-test is
  # "what a per-PR test/lint job runs" -- not "where tools go". The predicted
  # failure is that a tool lands in ci-test because that is the convenient
  # group, and in a year ci-test is the union again.
  #
  # These six arrive only through cosmic-ray's closure. A per-PR job that runs
  # a linter has no business installing an ORM, an HTTP client and a git
  # library, so their appearance in ci-test means the boundary has eroded.
  local _f="${REPO_ROOT}/requirements-ci-test.txt"
  for _whale in sqlalchemy aiohttp gitpython yarl frozenlist multidict; do
    if grep -qiE "^${_whale}==" "${_f}"; then
      printf 'ci-test has absorbed %s — the boundary has eroded\n' "${_whale}" >&2
      return 1
    fi
  done
  # positive control: the packages ci-test is FOR must be present, so this
  # cannot pass by the file having moved or emptied
  grep -qE '^ruff==' "${_f}"
  grep -qE '^pytest==' "${_f}"
}

@test "ci-test is materially smaller than the full test-lint rendering" {
  # The whole justification. If these ever converge the split has stopped
  # paying for itself and should be retired rather than maintained.
  local _t _f
  _t=$(grep -cE '^[a-zA-Z0-9._-]+==' "${REPO_ROOT}/requirements-ci-test.txt")
  _f=$(grep -cE '^[a-zA-Z0-9._-]+==' "${REPO_ROOT}/requirements-ci.txt")
  [ "${_t}" -lt "$(( _f / 2 ))" ]
}

# Print each pair of identical files among the arguments, one `<a> <b>` line per
# pair, and return 1 if there is any. Every pair is compared, so a duplicate
# anywhere in the set is caught, not only between neighbours.
_identical_pairs() {
  local -a _files=("$@")
  local _i _j _found=0
  for ((_i = 0; _i < ${#_files[@]}; _i++)); do
    for ((_j = _i + 1; _j < ${#_files[@]}; _j++)); do
      if cmp -s "${_files[_i]}" "${_files[_j]}"; then
        printf '%s %s\n' "${_files[_i]##*/}" "${_files[_j]##*/}"
        _found=1
      fi
    done
  done
  return "${_found}"
}

# Fail, naming the cause, unless every argument is a non-empty file and no two
# are identical. Two empty files compare equal, and a missing file makes cmp
# exit 2, which _identical_pairs reads as "not identical": without the first
# check a missing rendering would pass. Report either as itself, not as a match.
_assert_distinct_files() {
  local _f _pairs
  for _f in "$@"; do
    [ -s "${_f}" ] || { printf 'missing or empty: %s\n' "${_f}" >&2; return 1; }
  done
  _pairs="$(_identical_pairs "$@")" && return 0
  printf 'identical renderings:\n%s\n' "${_pairs}" >&2
  return 1
}

@test "all five renderings are pairwise distinct files" {
  # Never harmonise them (see the header of scripts/sync-requirements-ci.sh):
  # each consumer job installs only the renderings it runs, so collapsing two
  # would hand a job tools it does not run, or drop tools it does.
  _assert_distinct_files \
    "${REPO_ROOT}/requirements-ci.txt" \
    "${REPO_ROOT}/requirements-runtime-ci.txt" \
    "${REPO_ROOT}/requirements-ci-test.txt" \
    "${REPO_ROOT}/requirements-ci-mutation.txt" \
    "${REPO_ROOT}/requirements-ci-audit.txt"
}

@test "_assert_distinct_files fails on a missing or an empty file, not as a match" {
  printf 'a==1\n' > "${BATS_TEST_TMPDIR}/a.txt"
  printf 'b==1\n' > "${BATS_TEST_TMPDIR}/b.txt"
  run _assert_distinct_files "${BATS_TEST_TMPDIR}/a.txt" "${BATS_TEST_TMPDIR}/b.txt" "${BATS_TEST_TMPDIR}/gone.txt"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"missing or empty: ${BATS_TEST_TMPDIR}/gone.txt"* ]]
  [[ "${output}" != *"identical renderings"* ]]
  : > "${BATS_TEST_TMPDIR}/e1.txt"
  : > "${BATS_TEST_TMPDIR}/e2.txt"
  run _assert_distinct_files "${BATS_TEST_TMPDIR}/a.txt" "${BATS_TEST_TMPDIR}/e1.txt" "${BATS_TEST_TMPDIR}/e2.txt"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"missing or empty: ${BATS_TEST_TMPDIR}/e1.txt"* ]]
  [[ "${output}" != *"identical renderings"* ]]
}

@test "_assert_distinct_files names the identical pair and passes distinct files" {
  printf 'a==1\n' > "${BATS_TEST_TMPDIR}/a.txt"
  printf 'b==1\n' > "${BATS_TEST_TMPDIR}/b.txt"
  cp "${BATS_TEST_TMPDIR}/a.txt" "${BATS_TEST_TMPDIR}/c.txt"
  run _assert_distinct_files "${BATS_TEST_TMPDIR}/a.txt" "${BATS_TEST_TMPDIR}/b.txt" "${BATS_TEST_TMPDIR}/c.txt"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"identical renderings:"*"a.txt c.txt"* ]]
  run _assert_distinct_files "${BATS_TEST_TMPDIR}/a.txt" "${BATS_TEST_TMPDIR}/b.txt"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "_identical_pairs catches a duplicate at every one of the 10 pairs of five files" {
  local -a _fx
  local _k _i _j
  for ((_i = 0; _i < 5; _i++)); do
    for ((_j = _i + 1; _j < 5; _j++)); do
      _fx=()
      for ((_k = 0; _k < 5; _k++)); do
        printf 'pkg%s==1.0\n' "${_k}" > "${BATS_TEST_TMPDIR}/r${_k}.txt"
        _fx+=("${BATS_TEST_TMPDIR}/r${_k}.txt")
      done
      cp "${_fx[_i]}" "${_fx[_j]}"
      run _identical_pairs "${_fx[@]}"
      if [ "${status}" -ne 1 ] || [ "${output}" != "r${_i}.txt r${_j}.txt" ]; then
        printf 'pair %s,%s: status %s output %s\n' "${_i}" "${_j}" "${status}" "${output}" >&2
        return 1
      fi
    done
  done
}

@test "_identical_pairs passes five distinct files and reports nothing" {
  local -a _fx=()
  local _k
  for ((_k = 0; _k < 5; _k++)); do
    printf 'pkg%s==1.0\n' "${_k}" > "${BATS_TEST_TMPDIR}/r${_k}.txt"
    _fx+=("${BATS_TEST_TMPDIR}/r${_k}.txt")
  done
  run _identical_pairs "${_fx[@]}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
}

@test "check fails when the ci-audit rendering has drifted" {
  printf 'pip-audit==0.0.1\n' >> "${CI_AUDIT_TARGET}"
  run "${SCRIPT}" check
  [ "$status" -ne 0 ]
  [[ "${output}" == *"requirements-ci-audit.txt"* ]]
}

@test "ci-test carries the tools the per-PR test job runs" {
  # ci-test is defined as what a per-PR test/lint job runs. Measured across the
  # fleet: ai-config's ci.yml `test` job and every math *-py.yml `test` job run
  # ruff, pytest, pytest-cov, hypothesis, pyright and mypy together, and run
  # pytest with -n once pytest-xdist is present (ai-config parallel-jobs spec,
  # 2026-10-18). All seven must be present or the group has drifted from its
  # own definition.
  local _f="${REPO_ROOT}/requirements-ci-test.txt"
  for _t in ruff pytest pytest-cov pytest-xdist hypothesis pyright mypy; do
    grep -qE "^${_t}==" "${_f}" || { printf 'ci-test lost %s\n' "${_t}" >&2; return 1; }
  done
}

@test "pip-audit is NOT in ci-test — auditing is a separate purpose" {
  # Separated on purpose rather than cost, matching rust.md's treatment of
  # cargo audit. The cost is what makes it pay: pip-audit's closure is +24
  # pins, more than doubling ci-test, and a repo running a linter and a test
  # suite should not install an SBOM library to do it.
  run ! grep -qE '^pip-audit==' "${REPO_ROOT}/requirements-ci-test.txt"
  grep -qE '^pip-audit==' "${REPO_ROOT}/requirements-ci-audit.txt"
  run ! grep -qE '^cyclonedx' "${REPO_ROOT}/requirements-ci-test.txt"
}

@test "renovate.json does not enable pip_requirements" {
  # It would manage GENERATED files. pep621 is the manager that belongs; this
  # is the one that looks like it does.
  run ! grep -q '"pip_requirements"' "${REPO_ROOT}/renovate.json"
  grep -q '"pep621"' "${REPO_ROOT}/renovate.json"
}

@test "renovate.json holds Python interpreter updates out of automerge" {
  # Renovate classes requires-python ==3.14.* -> ==3.15.* as "minor", so the
  # minor/patch rule labelled it automerge-ok (dotfiles#350). An interpreter
  # bump also needs PYTHON_VER, the five renderings and a venv rebuild on every
  # machine, so no rule that automerges or adds automerge-ok may reach it.
  # The matcher is depName/packageName negation (not matchDatasources), so it
  # covers setup-python, pyenv, mise/asdf, poetry and Docker python as well as
  # pep621; the packageRules are the fleet's canonical five.
  python3 - "${REPO_ROOT}/renovate.json" <<'EOF'
import json, sys
cfg = json.load(open(sys.argv[1]))
rules = cfg["packageRules"]
# Renovate also applies labels set at the config root and in manager-level
# blocks (e.g. "pep621": {"addLabels": [...]}) to every update they reach.
if cfg.get("automerge") is True:
    sys.exit("config root sets automerge true")
scopes = [("root", cfg)] + [(k, v) for k, v in cfg.items() if isinstance(v, dict)]
for where, scope in scopes:
    for field in ("labels", "addLabels"):
        if "automerge-ok" in scope.get(field, []):
            sys.exit(f"automerge-ok in {field} of {where}")
dep_names = ["python", "library/python", "docker.io/library/python"]
for r in rules:
    if "matchDatasources" in r:
        sys.exit(f"rule uses matchDatasources: {r}")
    arms = (r.get("automerge") is True
            or "automerge-ok" in r.get("addLabels", [])
            or "automerge-ok" in r.get("labels", []))
    if not arms:
        continue
    negated = r.get("matchDepNames", [])
    if not all("!" + n in negated for n in dep_names):
        sys.exit(f"rule reaches python depNames: {r}")
    if "!actions/python-versions" not in r.get("matchPackageNames", []):
        sys.exit(f"rule reaches actions/python-versions: {r}")
    if r.get("matchManagers") != ["!terraform", "!gomod"]:
        sys.exit(f"rule has wrong matchManagers: {r}")
# A hold rule must match ONLY its own field with the exact expected list: an
# extra match* key narrows it (e.g. matchManagers ["npm"]) and an extra entry
# widens what it names, either of which lets python updates through unheld.
for field, expected in (("matchDepNames", dep_names),
                        ("matchPackageNames", ["actions/python-versions"])):
    holds = [r for r in rules if r.get(field) == expected and r.get("automerge") is False]
    if not holds:
        sys.exit(f"no {field} hold rule with automerge false")
    for r in holds:
        extra = [k for k in r if k.startswith("match") and k != field]
        if extra:
            sys.exit(f"hold rule carries extra matchers {extra}: {r}")
if len(rules) != 5:
    sys.exit(f"expected exactly 5 packageRules, found {len(rules)}")
EOF
}

@test "every automerge-ok rule excludes ruff and zizmor" {
  # A ruff bump changes the lint rule set for every repo that installs these
  # renderings by URL (ai-config, state-ledger), so it must never automerge:
  # dotfiles#446 moved ruff 0.16.4 -> 0.17.4 with no PR in either consumer.
  # Spec: ai-config docs/superpowers/specs/2026-11-08-fleet-ruff-defaults-design.md (R2).
  # zizmor is the fleet's workflow-security gate; a bump changes its verdicts,
  # so it is held to the same rule (ai-config 2026-11-28 workflow-security spec, R8).
  python3 - "${REPO_ROOT}/renovate.json" <<'PY'
import json, sys
rules = json.load(open(sys.argv[1]))["packageRules"]
armed = [r for r in rules if "automerge-ok" in r.get("labels", [])]
if len(armed) != 2:
    sys.exit(f"expected 2 rules labelling automerge-ok, found {len(armed)}")
for r in armed:
    for pkg in ("ruff", "zizmor"):
        if f"!{pkg}" not in r.get("matchPackageNames", []):
            sys.exit(f"automerge-ok rule does not exclude {pkg}: {r}")
PY
}

@test "renovate.json holds vulnerability PRs out of automerge" {
  # Vulnerability PRs (dotfiles#462 tornado, #522 filelock) inherited
  # automerge-ok from the minor/patch rule's mergeable addLabels; only the
  # gate's uv.lock-only hold stopped them, so one touching pyproject.toml would
  # have merged unreviewed. Automerging rules now REPLACE labels, so a
  # vulnerabilityAlerts block that sets its own labels drops automerge-ok.
  # Spec: ai-config docs/superpowers/specs/2026-12-07-renovate-vulnerability-hold-design.md (R8).
  python3 - "${REPO_ROOT}/renovate.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
top = cfg.get("labels")
if not isinstance(top, list) or not top:
    sys.exit(f"top-level labels missing or empty: {top!r}")
for r in cfg["packageRules"]:
    if "automerge-ok" in r.get("addLabels", []):
        sys.exit(f"rule adds automerge-ok via mergeable addLabels: {r}")
    if r.get("automerge") is True and r.get("labels") != top + ["automerge-ok"]:
        sys.exit(f"automerging rule labels {r.get('labels')!r} != {top + ['automerge-ok']!r}")
va = cfg.get("vulnerabilityAlerts")
if not isinstance(va, dict):
    sys.exit("vulnerabilityAlerts block missing")
if "addLabels" in va:
    sys.exit("vulnerabilityAlerts has addLabels")
if "labels" not in va:
    sys.exit("vulnerabilityAlerts lacks labels")
if va["labels"] != top:
    sys.exit(f"vulnerabilityAlerts labels {va['labels']!r} != top-level {top!r}")
if va.get("automerge") is not False:
    sys.exit(f"vulnerabilityAlerts automerge is {va.get('automerge')!r}, not false")
if cfg.get("osvVulnerabilityAlerts") is not True:
    sys.exit("osvVulnerabilityAlerts is not true")
PY
}

@test "no rendering has a single-segment name pip_requirements would match" {
  # The four narrow slices escape Renovate's pip_requirements pattern only
  # because they are two-segment names -- the pattern allows at most one
  # [-._]\w+ group after "requirements", and \w excludes "-". That is luck,
  # not design: renaming requirements-ci-test.txt to requirements-test.txt
  # would silently bring it into scope. This test makes the luck load-bearing.
  #
  # requirements-ci.txt is the known, accepted exception -- it matches, which
  # is why pip_requirements must stay disabled rather than merely unused.
  local _f _base
  for _f in "${REPO_ROOT}"/requirements-*.txt; do
    _base="$(basename "${_f}")"
    [ "${_base}" = "requirements-ci.txt" ] && continue
    if printf '%s' "${_base}" | grep -qE '^[a-z-]*requirements([-._][a-z0-9]+)?\.txt$'; then
      printf '%s is now matchable by pip_requirements\n' "${_base}" >&2
      return 1
    fi
  done
}

@test "an unknown subcommand exits 2 with usage" {
  run "${SCRIPT}" bogus
  [ "${status}" -eq 2 ]
  [[ "${output}" == *"usage:"* ]]
}

@test "make test depends on the drift check" {
  # Without this the gate exists but nothing runs it, which is the failure mode
  # it was added to prevent one level up.
  local _deps
  _deps="$(grep -E '^test:' "${REPO_ROOT}/Makefile")"
  if [[ "${_deps}" != *"check-requirements-ci"* ]]; then
    printf "make test no longer runs the drift check: %s\n" "${_deps}" >&2
    return 1
  fi
}

@test "every CI job that runs the suite installs a checksum-verified uv" {
  # Asserts PER JOB, not per file. The original grepped the whole workflow for
  # UV_SHA256 and passed on presence anywhere — which it had, in the `test` job
  # only, while `bash-coverage` ran the same suite without uv and 4 tests failed
  # there. An assertion satisfied by a different job than the one under test is
  # the same cause-isolation defect as an assertion satisfied by a different
  # code path.
  local _wf="${REPO_ROOT}/.github/workflows/ci.yml"
  local _bad
  # `working-directory:` is load-bearing, not defensive: the powershell job runs
  # `make test` under working-directory: powershell, which is Pester against
  # powershell/Makefile, not the root suite. Counting it would make this fire on
  # correct state, and a check that fires on correct state gets ignored.
  _bad="$(awk '
    /^  [a-z-]+:$/       { job=$1; sub(/:$/,"",job); has_uv[job]=0; runs[job]=0 }
    /^      - name:/     { wd=0 }
    /working-directory:/ { wd=1 }
    /Install uv \(pinned\)/            { has_uv[job]=1 }
    /make test|make bash-coverage/     { if (!wd) runs[job]=1 }
    END { for (j in runs) if (runs[j] && !has_uv[j]) print j }
  ' "${_wf}")"
  if [[ -n "${_bad}" ]]; then
    printf "job(s) run the suite without installing uv: %s\n" "${_bad}" >&2
    return 1
  fi
  # positive control: the scan must actually have found jobs that run the suite
  local _n
  _n="$(awk '
    /^  [a-z-]+:$/       { job=$1 }
    /^      - name:/     { wd=0 }
    /working-directory:/ { wd=1 }
    /make test|make bash-coverage/ { if (!wd) print job }
  ' "${_wf}" | sort -u | wc -l | tr -d " ")"
  [ "${_n}" -ge 2 ]
}

# Asserts the failure is a resolution failure, not drift or a missing file:
# those also exit non-zero and would satisfy a bare status check.
_assert_resolution_failure() {
  local _msg="$1"
  [ "${status}" -ne 0 ]
  if [[ "${output}" != *"${_msg}"* ]]; then
    printf "did not fail on uv resolution (wanted %s): %s\n" "${_msg}" "${output}" >&2
    return 1
  fi
  if [[ "${output}" == *"DRIFT"* || "${output}" == *"MISSING"* ]]; then
    printf "reported drift/missing when the real cause was uv resolution\n" >&2
    return 1
  fi
}

@test "check fails when the pinned uv is absent, distinctly from drift" {
  export PINNED_UV_BIN="${BATS_TEST_TMPDIR}/no-such-uv"
  run "${SCRIPT}" check
  _assert_resolution_failure "pinned uv not found"
}

@test "check fails when the pinned uv is not executable, distinctly from drift" {
  export PINNED_UV_BIN="${BATS_TEST_TMPDIR}/not-exec-uv"
  printf '#!/usr/bin/env bash\n' > "${PINNED_UV_BIN}"
  chmod -x "${PINNED_UV_BIN}"
  run "${SCRIPT}" check
  _assert_resolution_failure "is not executable"
}

@test "check treats an empty rendering as drift, not as a match" {
  # Boundary: a zero-length target. An implementation comparing only when
  # both sides are non-empty would call this a match.
  : > "${TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"DRIFT"* ]]
}

# A uv that resolves (executable) but whose export fails, the way a corrupt
# uv.lock or a uv crash does. Prints a partial line first: a failed export can
# still write some stdout before it dies.
_failing_uv() {
  local _stub="${BATS_TEST_TMPDIR}/failing-uv"
  # Answers --version as the pinned uv so resolution passes and only the export fails.
  printf '#!/usr/bin/env bash\n[[ "$1" == --version ]] && { printf "uv %s (stub)\\n"; exit 0; }\nprintf "partial==1.0\\n"\nprintf "uv: export failed\\n" >&2\nexit 2\n' "${UV_PIN}" > "${_stub}"
  chmod +x "${_stub}"
  export PINNED_UV_BIN="${_stub}"
}

@test "sync fails and leaves the rendering untouched when uv export fails" {
  _failing_uv
  local _before
  _before="$(cksum < "${TARGET}")"
  run "${SCRIPT}" sync
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"FAILED to render group test-lint"* ]]
  [ "$(cksum < "${TARGET}")" = "${_before}" ]
}

@test "check does not pass a header-only rendering while uv export fails" {
  # The refresh workflow runs sync then check. When both see the same failed
  # export, check must not compare the failure against itself and call it OK.
  _failing_uv
  printf '# Generated from uv.lock — do not edit.\n# Regenerate with: make sync-requirements-ci\n' > "${TARGET}"
  run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"FAILED to render group test-lint"* ]]
  [[ "${output}" != *"OK: "*"requirements-ci.txt matches"* ]]
}

# A stub uv that answers --version as the pinned release and, for `export`,
# cats the committed rendering of the requested group. With a second argument
# it rewrites the runtime group's pywinpty marker to the pre-fix form, so its
# output differs from the committed file in exactly one line.
_stub_uv() {
  local _path="$1" _drift="${2:-}" _body
  _body='[[ "$1" == --version ]] && { printf "uv '"${UV_PIN}"' (stub)\n"; exit 0; }
_g=""
while [[ $# -gt 0 ]]; do
  [[ "$1" == --only-group ]] && _g="$2"
  shift
done
case "${_g}" in
  test-lint)   _f=requirements-ci.txt ;;
  runtime)     _f=requirements-runtime-ci.txt ;;
  ci-test)     _f=requirements-ci-test.txt ;;
  ci-mutation) _f=requirements-ci-mutation.txt ;;
  ci-audit)    _f=requirements-ci-audit.txt ;;
  *) exit 3 ;;
esac
'
  if [[ -n "${_drift}" ]]; then
    # Drift = the first pinned version gains a trailing 0. Every rendering pins
    # at least one package, so this always changes the output. The earlier sed
    # keyed on one pywinpty marker string; a relock that rewrote that marker
    # (Renovate, 2026-12-07) made it a no-op, so the drifting stub matched and
    # the swap control failed while its sibling passed vacuously.
    # awk, not GNU sed's 0,/re/ address: the macOS shards run BSD sed.
    _body+="awk '!d && /==[0-9]/ { sub(/==[0-9][^ ]*/, \"&0\"); d = 1 } 1' \"${REPO_ROOT}/\${_f}\""
  else
    _body+="cat \"${REPO_ROOT}/\${_f}\""
  fi
  printf '#!/usr/bin/env bash\n%s\n' "${_body}" > "${_path}"
  chmod +x "${_path}"
}

@test "check reads the pinned uv, not PATH" {
  mkdir -p "${BATS_TEST_TMPDIR}/pathbin"
  _stub_uv "${BATS_TEST_TMPDIR}/pathbin/uv" drift
  _stub_uv "${BATS_TEST_TMPDIR}/pinned-uv"
  export PINNED_UV_BIN="${BATS_TEST_TMPDIR}/pinned-uv"
  PATH="${BATS_TEST_TMPDIR}/pathbin:${PATH}" run "${SCRIPT}" check
  [ "${status}" -eq 0 ]
  [ "$(grep -c '^OK: ' <<< "${output}")" -eq 5 ]
}

@test "check fails on drift when the pinned uv is the drifting one" {
  # Swap control: same stubs, roles reversed. Proves the test above passes
  # because the pinned uv was read, not because the stubs agree.
  mkdir -p "${BATS_TEST_TMPDIR}/pathbin"
  _stub_uv "${BATS_TEST_TMPDIR}/pathbin/uv"
  _stub_uv "${BATS_TEST_TMPDIR}/pinned-uv" drift
  export PINNED_UV_BIN="${BATS_TEST_TMPDIR}/pinned-uv"
  PATH="${BATS_TEST_TMPDIR}/pathbin:${PATH}" run "${SCRIPT}" check
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"DRIFT: "*"requirements-runtime-ci.txt"* ]]
}
