#!/usr/bin/env bats
# Runner-image pins in .github/workflows/ci.yml.
#
# ubuntu-latest moved from 24.04 to 26.04 on 2026-10-23, and Microsoft's
# packages.microsoft.com/ubuntu/26.04 repository ships no `powershell` package,
# so the powershell job failed `apt-get install -y powershell` with exit 100
# and held auto-merge on every PR. The job is pinned to ubuntu-24.04 until
# that repository carries the package.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  WF="${REPO_ROOT}/.github/workflows/ci.yml"
}

# _runs_on <job>: print the runs-on value of a top-level job in ci.yml.
_runs_on() {
  awk -v want="$1" '
    /^  [a-z-]+:$/ { job=$1; sub(/:$/,"",job); next }
    job == want && /^    runs-on:/ { sub(/^    runs-on:[[:space:]]*/,""); sub(/[[:space:]]*#.*$/,""); print; exit }
  ' "${WF}"
}

@test "powershell job is pinned to ubuntu-24.04" {
  run _runs_on powershell
  [ "$status" -eq 0 ]
  [ "$output" = "ubuntu-24.04" ]
}

@test "_runs_on reads a job's runs-on, not a neighbour's" {
  # positive control: the first job in the file runs on ubuntu-latest and
  # test-macos-shard on macos-latest, so a parser that returned the first runs-on in
  # the file would fail here.
  run _runs_on test-macos-shard
  [ "$output" = "macos-latest" ]
  run _runs_on no-such-job
  [ -z "$output" ]
}

# _job_count <job> <regex>: count of non-comment lines of a job matching <regex>.
_job_count() {
  awk -v want="$1" '
    /^[^ #]/ { job=""; next }
    /^  [A-Za-z_][A-Za-z0-9_-]*:[[:space:]]*$/ { job=$1; sub(/:$/, "", job); next }
    job == want && !/^[[:space:]]*#/ { print }
  ' "${WF}" | sed -e 's/[[:space:]]#.*$//' | command grep -c -E -- "$2" || true
}

@test "powershell-windows job is pinned to windows-2025" {
  run _runs_on powershell-windows
  [ "$status" -eq 0 ]
  [ "$output" = "windows-2025" ]
}

@test "powershell-windows is a plain required gate with a timeout and read-only token" {
  [ "$(_job_count powershell-windows '^    timeout-minutes: 10$')" -eq 1 ]
  [ "$(_job_count powershell-windows '^      contents: read$')" -eq 1 ]
  [ "$(_job_count powershell-windows 'continue-on-error')" -eq 0 ]
  [ "$(_job_count powershell-windows 'paths(-ignore)?:')" -eq 0 ]
}

@test "powershell-windows runs lint then tests from the powershell directory" {
  [ "$(_job_count powershell-windows '^        working-directory: powershell$')" -ge 2 ]
  [ "$(_job_count powershell-windows '^        run: pwsh -NoProfile -File \./run-lint\.ps1$')" -eq 1 ]
  [ "$(_job_count powershell-windows '^        run: pwsh -NoProfile -File \./run-tests\.ps1$')" -eq 1 ]
}

@test "powershell-windows lints before it tests" {
  # A lint failure must be what stops the job, not a slower test run that starts first.
  _lint="$(awk -v want=powershell-windows '/^[^ #]/ { job=""; next } /^  [A-Za-z_][A-Za-z0-9_-]*:[[:space:]]*$/ { job=$1; sub(/:$/, "", job); next } job == want && /run-lint\.ps1/ { print NR; exit }' "${WF}")"
  _tests="$(awk -v want=powershell-windows '/^[^ #]/ { job=""; next } /^  [A-Za-z_][A-Za-z0-9_-]*:[[:space:]]*$/ { job=$1; sub(/:$/, "", job); next } job == want && /run-tests\.ps1/ { print NR; exit }' "${WF}")"
  [ -n "${_lint}" ]
  [ -n "${_tests}" ]
  [ "${_lint}" -lt "${_tests}" ]
}

@test "powershell-windows installs modules only through install-test-modules.ps1" {
  [ "$(_job_count powershell-windows 'Install-Module')" -eq 0 ]
}

@test "auto-merge needs both PowerShell jobs" {
  _needs="$(awk '/^  auto-merge:/{f=1} f && /^    needs:/{print; exit}' "${WF}")"
  [[ "${_needs}" == *"powershell,"* ]]
  [[ "${_needs}" == *"powershell-windows"* ]]
}

@test "both PowerShell jobs install test modules from the pin file, not a literal version" {
  [ "$(_job_count powershell 'install-test-modules\.ps1')" -eq 1 ]
  [ "$(_job_count powershell-windows 'install-test-modules\.ps1')" -eq 1 ]
  [ "$(_job_count powershell '6\.2\.0')" -eq 0 ]
  [ "$(_job_count powershell-windows '6\.2\.0')" -eq 0 ]
  [ "$(_job_count powershell 'Install-Module')" -eq 0 ]
}

@test "the Linux powershell job still runs the suite and publishes its badge" {
  [ "$(_job_count powershell 'make test')" -eq 1 ]
  [ "$(_job_count powershell 'Publish PowerShell coverage badge')" -eq 1 ]
}

@test "_job_count reads one job: a literal only in a neighbour is not counted" {
  # positive control: auto-merge holds 'secret-scan' in its needs, test-macos-shard does not.
  [ "$(_job_count auto-merge 'secret-scan')" -ge 1 ]
  [ "$(_job_count test-macos-shard 'secret-scan')" -eq 0 ]
  [ "$(_job_count no-such-job 'runs-on')" -eq 0 ]
}

@test "powershell-windows runs bootstrap tests and the setup refusal under Windows PowerShell 5.1" {
  # R25: only a real 5.1 run guards 5.1-only parse and runtime breaks that the analyzer misses.
  [ "$(_job_count powershell-windows '^        shell: powershell$')" -eq 2 ]
  [ "$(_job_count powershell-windows 'Import-Module Pester -RequiredVersion')" -eq 1 ]
  [ "$(_job_count powershell-windows 'Import-PowerShellDataFile \.\.\\powershell_module_pins\.psd1')" -eq 1 ]
  [ "$(_job_count powershell-windows 'tests/bootstrap\.Tests\.ps1')" -eq 1 ]
  [ "$(_job_count powershell-windows 'FailedCount -gt 0')" -eq 1 ]
  [ "$(_job_count powershell-windows 'PassedCount -eq 0')" -eq 1 ]
  [ "$(_job_count powershell-windows 'powershell -NoProfile -File \.\\setup_windows\.ps1 -setup')" -eq 1 ]
  [ "$(_job_count powershell-windows 'setup_windows\.ps1 needs PowerShell 7; on a new machine run bootstrap\.ps1')" -eq 1 ]
  [ "$(_job_count powershell-windows '^          exit 0$')" -eq 2 ]
}
