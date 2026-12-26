#!/usr/bin/env bats
#
# `run !` (negated run) needs bats >= 1.5.0. Declared rather than assumed:
# without it bats only warns, and on an older bats the negation would be
# mis-parsed silently -- tdd.md pitfall G, where the local toolchain cannot
# express the failure. CI installs 1.10.0 via apt; this box has 1.14.0.
bats_require_minimum_version 1.5.0

setup() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  source "${REPO_ROOT}/lib/launch_agents.sh"
  export HOME="${BATS_TEST_TMPDIR}/home"
  export _RHN_AGENT_DIR="${HOME}/Library/LaunchAgents"
  export _RHN_LAUNCHCTL="${BATS_TEST_TMPDIR}/fake-launchctl"
  export _RHN_LAUNCHCTL_LOG="${BATS_TEST_TMPDIR}/lctl.log"
  mkdir -p "${_RHN_AGENT_DIR}"
  cat > "${_RHN_LAUNCHCTL}" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${_RHN_LAUNCHCTL_LOG}"
EOF
  chmod +x "${_RHN_LAUNCHCTL}"
  export _OVERRIDE_DOTFILES_ROOT="${REPO_ROOT}"
  export _OVERRIDE_AI_CONFIG_ROOT="${BATS_TEST_TMPDIR}/ai-config"
  mkdir -p "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts"
  : > "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/renovate_held_check.py"
  : > "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/ledger_drift_check.sh"
  : > "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/security_alert_check.py"
}

# _plist_values <agent name> <key>: every value under <key>, one per line. Each
# test names the minute, day and arguments it expects, so a swapped or default
# argument cannot pass as "a plist exists".
_plist_values() {
  sed -n "/<key>$2<\/key>/,/<\/dict>\|<\/array>/p" \
    "${_RHN_AGENT_DIR}/com.brucejackson.$1.plist" \
    | sed -n -e 's|.*<string>\(.*\)</string>.*|\1|p' -e 's|.*<key>\(.*\)</key><integer>\(.*\)</integer>.*|\1=\2|p'
}

@test "installs the agent on the studio profile" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_renovate_held_agent
  [ "$status" -eq 0 ]
  [ -f "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist" ]
}

@test "the installed plist carries no unsubstituted placeholder" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_renovate_held_agent
  [ "$status" -eq 0 ]
  run ! command grep -q '__DOTFILES__\|__HOME__' "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist"
}

@test "the installed plist points at a script that exists" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_renovate_held_agent
  local _p
  _p=$(sed -n 's|.*<string>\(/.*cadence-notify.sh\)</string>.*|\1|p' \
       "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist")
  [ -n "${_p}" ]
  [ -x "${_p}" ]
}

@test "does NOT install on a non-studio machine" {
  export PROFILE="personal_laptop" HOSTNAME_SHORT="laptop"
  run install_renovate_held_agent
  [ "$status" -eq 0 ]
  [ ! -f "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist" ]
}

@test "installing twice leaves exactly one agent and reloads it" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_renovate_held_agent; [ "$status" -eq 0 ]
  run install_renovate_held_agent; [ "$status" -eq 0 ]
  [ "$(find "${_RHN_AGENT_DIR}" -name '*renovate-held*' | wc -l | tr -d ' ')" -eq 1 ]
  command grep -q 'unload' "${_RHN_LAUNCHCTL_LOG}"
  command grep -q 'load' "${_RHN_LAUNCHCTL_LOG}"
}

@test "unload precedes load on reinstall — never load onto a live agent" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_renovate_held_agent
  [ "$(command grep -n 'unload' "${_RHN_LAUNCHCTL_LOG}" | head -1 | cut -d: -f1)" -lt \
    "$(command grep -n ' load\|^load' "${_RHN_LAUNCHCTL_LOG}" | head -1 | cut -d: -f1)" ]
}

@test "installs the ledger-drift agent, making the workflow's deferral true" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_ledger_drift_agent
  [ "$status" -eq 0 ]
  [ -f "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist" ]
  run ! command grep -q '__NAME__\|__DETECTOR__\|__MINUTE__\|__DOTFILES__\|__HOME__' \
      "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist"
}

@test "the two agents are separate jobs on separate minutes" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  install_renovate_held_agent
  install_ledger_drift_agent
  [ "$(find "${_RHN_AGENT_DIR}" -name 'com.brucejackson.*.plist' | wc -l | tr -d ' ')" -eq 2 ]
  local _a _b
  _a=$(sed -n 's|.*<key>Minute</key><integer>\([0-9]*\)</integer>.*|\1|p' \
       "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist")
  _b=$(sed -n 's|.*<key>Minute</key><integer>\([0-9]*\)</integer>.*|\1|p' \
       "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist")
  [ -n "${_a}" ]
  [ -n "${_b}" ]
  [ "${_a}" != "${_b}" ]
}

@test "each agent passes its own name and detector to the shared wrapper" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  install_ledger_drift_agent
  command grep -q '<string>ledger-drift</string>' \
    "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist"
  command grep -q 'ledger_drift_check.sh' \
    "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist"
}

@test "an absent detector still installs — the run reports incomplete, not nothing" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  rm -f "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/renovate_held_check.py"
  run install_renovate_held_agent
  [ "$status" -eq 0 ]
  [ -f "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist" ]
  [[ "$output" == *"detector absent"* ]]
}

@test "every lib sourced by setup_env.sh exists — a rename must update both" {
  # A renamed lib left a stale source line in setup_env.sh and took 1012 tests
  # down at once. The failure was loud, but nothing pointed at the cause, and a
  # compound command's exit code reported the whole run as green.
  local _missing=0 _f
  while IFS= read -r _f; do
    [[ -f "${REPO_ROOT}/${_f}" ]] || { printf 'missing: %s\n' "${_f}"; _missing=1; }
  done < <(command grep -oE 'lib/[a-z_]+\.sh' "${REPO_ROOT}/setup_env.sh" | sort -u)
  [ "${_missing}" -eq 0 ]
}

@test "the installer refuses a name or minute that would break the sed expression" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run _la_install_agent 'has|pipe' "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/x.sh" 7
  [ "$status" -ne 0 ]
  run _la_install_agent 'ok-name' "${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/x.sh" '9|evil'
  [ "$status" -ne 0 ]
  [ "$(find "${_RHN_AGENT_DIR}" -name '*.plist' | wc -l | tr -d ' ')" -eq 0 ]
}

@test "a path containing sed-meta characters still substitutes correctly" {
  # `&` in a sed REPLACEMENT means "the whole match", so s|__X__|a&b| yields
  # a__X__b -- a valid-XML plist pointing at a nonexistent path, installed and
  # silently failing weekly. Verified against a real `&` in the root path.
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  local _weird="${BATS_TEST_TMPDIR}/a&b|c"
  mkdir -p "${_weird}/scripts" "${_weird}/LaunchAgents"
  cp "${REPO_ROOT}/LaunchAgents/cadence.plist.template" "${_weird}/LaunchAgents/"
  cp "${REPO_ROOT}/scripts/cadence-notify.sh" "${_weird}/scripts/"
  chmod +x "${_weird}/scripts/cadence-notify.sh"
  export _OVERRIDE_DOTFILES_ROOT="${_weird}"
  run install_renovate_held_agent
  [ "$status" -eq 0 ]
  local _p="${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist"
  run ! command grep -q '__' "${_p}"
  command grep -qF "${_weird}/scripts/cadence-notify.sh" "${_p}"
}

@test "a missing plist template is an install failure, not a silent skip" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  local _root="${BATS_TEST_TMPDIR}/noTemplate"
  mkdir -p "${_root}/scripts"
  cp "${REPO_ROOT}/scripts/cadence-notify.sh" "${_root}/scripts/"
  chmod +x "${_root}/scripts/cadence-notify.sh"
  export _OVERRIDE_DOTFILES_ROOT="${_root}"
  run install_renovate_held_agent
  [ "$status" -ne 0 ]
  [[ "$output" == *"template missing"* ]]
  [ ! -f "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist" ]
}

@test "a notify script that exists but is not executable is an install failure" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  local _root="${BATS_TEST_TMPDIR}/noExec"
  mkdir -p "${_root}/scripts" "${_root}/LaunchAgents"
  cp "${REPO_ROOT}/LaunchAgents/cadence.plist.template" "${_root}/LaunchAgents/"
  cp "${REPO_ROOT}/scripts/cadence-notify.sh" "${_root}/scripts/"
  chmod 000 "${_root}/scripts/cadence-notify.sh"
  export _OVERRIDE_DOTFILES_ROOT="${_root}"
  run install_renovate_held_agent
  [ "$status" -ne 0 ]
  [[ "$output" == *"not executable"* ]]
  chmod 644 "${_root}/scripts/cadence-notify.sh"
}

@test "a surviving placeholder aborts the install and removes the partial plist" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  local _root="${BATS_TEST_TMPDIR}/badTemplate"
  mkdir -p "${_root}/scripts" "${_root}/LaunchAgents"
  cp "${REPO_ROOT}/scripts/cadence-notify.sh" "${_root}/scripts/"
  chmod +x "${_root}/scripts/cadence-notify.sh"
  # a placeholder nothing substitutes -- an agent pointing somewhere unresolved
  # must never be installed
  sed 's|<key>RunAtLoad</key>|<key>__NEVER_SUBSTITUTED__</key>|' \
    "${REPO_ROOT}/LaunchAgents/cadence.plist.template" > "${_root}/LaunchAgents/cadence.plist.template"
  export _OVERRIDE_DOTFILES_ROOT="${_root}"
  run install_renovate_held_agent
  [ "$status" -ne 0 ]
  [[ "$output" == *"placeholder survived"* ]]
  [ ! -f "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist" ]
}

@test "install_ledger_drift_agent is a no-op on a non-cadence host" {
  export PROFILE="personal_laptop" HOSTNAME_SHORT="laptop"
  run install_ledger_drift_agent
  [ "$status" -eq 0 ]
  [ ! -f "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist" ]
}

@test "the studio wireless twin is also a cadence host" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio-1"
  run install_renovate_held_agent
  [ "$status" -eq 0 ]
  [ -f "${_RHN_AGENT_DIR}/com.brucejackson.renovate-held.plist" ]
}

@test "the security-alert agent runs its detector on Mondays at 09:14, on both studio names" {
  export PROFILE="mac_workstation"
  local _h
  for _h in studio studio-1; do
    rm -f "${_RHN_AGENT_DIR}"/*.plist
    HOSTNAME_SHORT="${_h}" run install_security_alert_agent
    [ "$status" -eq 0 ]
    [ "$(_plist_values security-alert StartCalendarInterval)" = $'Weekday=1\nHour=9\nMinute=14' ]
    [ "$(_plist_values security-alert ProgramArguments | tail -n 3)" = \
      "${REPO_ROOT}/scripts/cadence-notify.sh"$'\nsecurity-alert\n'"${_OVERRIDE_AI_CONFIG_ROOT}/.claude/scripts/security_alert_check.py" ]
  done
}

@test "the three cadence agents run at three different minutes" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  install_renovate_held_agent
  install_ledger_drift_agent
  install_security_alert_agent
  [[ "$(_plist_values renovate-held StartCalendarInterval)" == *"Minute=7" ]]
  [[ "$(_plist_values ledger-drift StartCalendarInterval)" == *"Minute=21" ]]
  [[ "$(_plist_values security-alert StartCalendarInterval)" == *"Minute=14" ]]
}

@test "install_security_alert_agent is a no-op on a non-cadence host" {
  export PROFILE="personal_laptop" HOSTNAME_SHORT="laptop"
  run install_security_alert_agent
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -f "${_RHN_AGENT_DIR}/com.brucejackson.security-alert.plist" ]
}

@test "run_setup_user wires every cadence agent (call-site regression guard)" {
  # install_ledger_drift_agent was defined in f6bfe54 but its call site in
  # run_setup_user was never added. The doctor check
  # _doctor_check_ledger_drift_cadence is already wired into run_doctor, so on
  # the Studio the check would permanently fail and the remedy
  # (setup_env.sh -t setup_user) would not fix it.
  command grep -q 'install_ledger_drift_agent' "${REPO_ROOT}/lib/workflows.sh"
  command grep -q '^ *install_security_alert_agent' "${REPO_ROOT}/lib/workflows.sh"
}

@test "install seeds a pending heartbeat when none exists, carrying the bound" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  export _RHN_STATE_DIR="${BATS_TEST_TMPDIR}/state"
  run install_ledger_drift_agent
  [ "$status" -eq 0 ]
  command grep -q '"result": "pending"' "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
  # the seed must carry max_age_days too, or a pending heartbeat always reports
  # its bound as defaulted while the installer knew it
  command grep -q '"max_age_days": [0-9]' "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
}

@test "re-install migrates an installed agent that has no heartbeat" {
  # Agents provisioned before the seed existed have none. A re-run of
  # setup_user is the migration path, so the seed must fire on RE-install too --
  # not only on a first install.
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  export _RHN_STATE_DIR="${BATS_TEST_TMPDIR}/state"
  install_ledger_drift_agent
  rm -f "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
  run install_ledger_drift_agent
  [ "$status" -eq 0 ]
  command grep -q '"result": "pending"' "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
}

@test "re-install never clobbers a real heartbeat with a pending seed" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  export _RHN_STATE_DIR="${BATS_TEST_TMPDIR}/state"
  mkdir -p "${_RHN_STATE_DIR}/ledger-drift"
  printf '{"ts": "2026-01-01T00:00:00Z", "result": "held", "exit_code": 1, "findings": 3, "max_age_days": 8}\n' \
    > "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
  run install_ledger_drift_agent
  command grep -q '"result": "held"' "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
  run ! command grep -q 'pending' "${_RHN_STATE_DIR}/ledger-drift/last-run.json"
}

# Asserts the PROPERTY -- does a binary in ~/.local/bin resolve -- rather than
# the template's text, and reads the PATH out of the RENDERED plist rather than
# hardcoding it, so a change to the placeholder, the substitution, or the entry
# order is still measured. `ledger` is the real dependency: ledger_drift_check.sh
# resolves it with a bare `command -v ledger`, and on every machine here it lives
# in ~/.local/bin -- lib/workflows.sh:898,917 and lib/package_capture.sh:11 all
# carry that same fallback, which is why the plist omitting it was a defect
# rather than a preference. A fixture stands in for the binary so the test does
# not depend on the real one being installed, which it is not on any CI runner.
@test "a binary in ~/.local/bin resolves under the plist's PATH" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_ledger_drift_agent
  [ "$status" -eq 0 ]

  local _path
  _path=$(command grep -A1 '<key>PATH</key>' \
            "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist" \
          | sed -n 's|.*<string>\(.*\)</string>.*|\1|p')
  [ -n "${_path}" ]

  mkdir -p "${HOME}/.local/bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${HOME}/.local/bin/ledger"
  chmod +x "${HOME}/.local/bin/ledger"

  # `/bin/sh -c`, never a bare `env -i PATH=... command -v`. `command` is a shell
  # BUILTIN, so `env` has to find it as a real executable: macOS ships
  # /usr/bin/command and Linux does not, so the bare form exits 127 with
  # `env: 'command': No such file or directory` on every CI runner while passing
  # on every mac in the fleet. tdd.md pitfall G -- verified on the workstation
  # (Ubuntu 24.04, the runner's lineage), not reasoned about. /bin/sh is absolute
  # so the lookup of the shell itself does not depend on the PATH under test.
  run env -i PATH="${_path}" /bin/sh -c 'command -v ledger'
  [ "$status" -eq 0 ]
  [ "$output" = "${HOME}/.local/bin/ledger" ]
}

# python@3's libexec/bin is the only Homebrew directory that names `python3`
# unversioned, and /usr/bin/python3 (Apple's 3.9) is ahead of /opt/homebrew/bin
# for any process that sources no profile. Order is the property, so the test
# measures both the rendered entry order and real resolution. The rendered PATH
# holds absolute prefixes that are absent (or hold a real python3) on the test
# machine, so each is swapped entry-for-entry with a fixture directory; entries
# are compared whole because "/usr/bin" is a substring of other entries.
@test "python@3 libexec resolves ahead of /usr/bin under the plist's PATH" {
  export PROFILE="mac_workstation" HOSTNAME_SHORT="studio"
  run install_ledger_drift_agent
  [ "$status" -eq 0 ]

  local _path
  _path=$(command grep -A1 '<key>PATH</key>' \
            "${_RHN_AGENT_DIR}/com.brucejackson.ledger-drift.plist" \
          | sed -n 's|.*<string>\(.*\)</string>.*|\1|p')
  [ -n "${_path}" ]

  local _libexec="/opt/homebrew/opt/python@3/libexec/bin"
  local -a _entries
  IFS=':' read -r -a _entries <<< "${_path}"
  local _i _usr_pos=-1 _libexec_pos _lx
  for _i in "${!_entries[@]}"; do
    [[ "${_entries[_i]}" == "/usr/bin" ]] && _usr_pos=${_i}
  done
  [ "${_usr_pos}" -ge 0 ]
  # Both prefixes: the Intel one is otherwise unpinned by anything.
  for _lx in "${_libexec}" "/usr/local/opt/python@3/libexec/bin"; do
    _libexec_pos=-1
    for _i in "${!_entries[@]}"; do
      [[ "${_entries[_i]}" == "${_lx}" ]] && _libexec_pos=${_i}
    done
    [ "${_libexec_pos}" -ge 0 ]
    [ "${_libexec_pos}" -lt "${_usr_pos}" ]
  done

  local _fix="${BATS_TEST_TMPDIR}/pathfix"
  mkdir -p "${_fix}/libexec" "${_fix}/usrbin"
  printf '#!/bin/sh\nexit 0\n' > "${_fix}/libexec/python3"
  printf '#!/bin/sh\nexit 0\n' > "${_fix}/usrbin/python3"
  chmod +x "${_fix}/libexec/python3" "${_fix}/usrbin/python3"

  local _probe="" _e
  for _e in "${_entries[@]}"; do
    case "${_e}" in
      "${_libexec}") _e="${_fix}/libexec" ;;
      /usr/bin) _e="${_fix}/usrbin" ;;
    esac
    _probe="${_probe:+${_probe}:}${_e}"
  done

  # /bin/sh -c, not bare `env -i ... command -v`: see the ~/.local/bin test.
  run env -i PATH="${_probe}" /bin/sh -c 'command -v python3'
  [ "$status" -eq 0 ]
  [ "$output" = "${_fix}/libexec/python3" ]
}
