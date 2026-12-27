#!/usr/bin/env bash
# lib/helpers.sh — install guards, brew helpers, symlink utilities, argument parsing

# ── logging helpers ───────────────────────────────────────────────────────────
readonly _RED='\033[0;31m'
readonly _YELLOW='\033[0;33m'
readonly _GREEN='\033[0;32m'
readonly _NC='\033[0m'

log_info()  { printf "${_GREEN}[INFO]${_NC}  %s\n" "$*"; }
log_warn()  { printf "${_YELLOW}[WARN]${_NC}  %s\n" "$*" >&2; }
log_error() { printf "${_RED}[ERROR]${_NC} %s\n" "$*" >&2; }

# _sha256_pin_ok <sha> -- rc 0 only for exactly 64 hex characters. Callers that
# must refuse a bad pin before downloading call this first.
_sha256_pin_ok() {
  [[ "${1}" =~ ^[[:xdigit:]]{64}$ ]]
}

# _verify_sha256 <file> <sha> -- rc 0 match, 1 mismatch, 2 malformed pin,
# 3 not a readable regular file; any other rc is sha256sum's own (126/127).
# Logs nothing.
# The pin is checked first: macOS sha256sum exits 0 on a malformed checksum
# line. The -f/-r check exists because sha256sum -c returns 1 for a file it
# cannot read (or a directory), the same code as a mismatch (measured
# 2026-10-13: missing file on GNU and on the Studio's /sbin/sha256sum,
# mode-000 as non-root on GNU, directory on GNU).
# Uppercase hex is accepted by both (measured 2026-10-13); do not lower-case
# pins.
_verify_sha256() {
  local _file="$1" _sha="$2"
  _sha256_pin_ok "${_sha}" || return 2
  [[ -f "${_file}" && -r "${_file}" ]] || return 3
  printf '%s  %s\n' "${_sha}" "${_file}" | sha256sum -c - > /dev/null 2>&1
}

# _sha256_check <name> <file> <var> <pin> <url> <tail> -- _verify_sha256 plus the
# warning that names the real cause; only rc 1 says "mismatch". Returns
# _verify_sha256's rc. <tail> is the remedy text appended to the mismatch line.
# _go_verify (lib/linux_ubuntu.sh) predates this and keeps its own wording.
_sha256_check() {
  local _name="$1" _file="$2" _var="$3" _pin="$4" _url="$5" _tail="$6"
  local _rc=0 _actual=""
  _verify_sha256 "${_file}" "${_pin}" || _rc=$?
  case "${_rc}" in
    0) return 0 ;;
    1)
      if _actual="$(sha256sum "${_file}" 2> /dev/null)"; then
        _actual="${_actual%% *}"
      fi
      _sha256_pin_ok "${_actual}" || _actual="unreadable"
      log_warn "${_name}: sha256 mismatch: ${_var} expects ${_pin}, download is ${_actual} from ${_url}; ${_tail}"
      ;;
    3) log_warn "${_name}: could not read the download to verify it" ;;
    *) log_warn "${_name}: sha256 check could not run (rc ${_rc})" ;;
  esac
  return "${_rc}"
}

# ── command wrapper ───────────────────────────────────────────────────────────
# The only writer of the *global* DRY_RUN in this tree is process_args, and it
# only ever writes the literal "1". scripts/sync_git_repos.sh:77 also assigns
# DRY_RUN=1, but to the function-local declared at :50, so it never reaches
# this predicate -- this accepted-false set exists to neutralise a
# falsy value inherited from the caller's environment (DRY_RUN=0 exported by
# a parent shell), not to be a general-purpose boolean parser. Anything
# unrecognised deliberately falls through to "active": a spurious preview is
# visible and recoverable, a spurious real run against remote hosts is not.
# Do not widen this list -- that moves values from safe-dry into
# real-execution.
_dry_run_active() {
  case "${DRY_RUN:-}" in
    ""|0|false|no) return 1 ;;
    *)             return 0 ;;
  esac
}

# _agent_run_allowed <what>
# Refuses <what> in a shell that Claude Code started, unless this is a dry run or
# the caller gives a reason. An agent testing a change twice ran the real thing by
# hand (2026-07-18 the sync script, 2026-08-23 a whole update): real pushes and
# `rsync --delete` to other machines. Claude Code sets CLAUDECODE and a script it
# starts inherits it; the bats suite clears it (tests/helpers/suite_isolation.bash)
# because it brings its own isolation. ssh and `env -i` drop it, so an update started
# through either is not covered. This stops accidents, not a false reason.
_agent_run_allowed() {
  local _what="$1" _reason="${DOTFILES_AGENT_RUN:-}"
  [[ -n "${CLAUDECODE:-}" ]] || return 0
  _dry_run_active && return 0
  _reason="${_reason//[[:space:]]/ }"
  # Ten characters that are not blanks: a flag such as "1" or "yes" is no reason.
  if [[ "${_reason// /}" =~ ^.{10} ]]; then
    printf '%s runs for real from a Claude shell: %s\n' "${_what}" "${_reason}"
    return 0
  fi
  {
    printf '%s refused: Claude Code started this shell, and this is the real thing: it changes this machine and can push to others.\n' "${_what}"
    printf 'To test a change, use the bats suite. --dry-run pushes nothing, but still installs packages.\n'
    printf "If the operator asked for the real run: DOTFILES_AGENT_RUN='<reason, 10 characters or more, not counting spaces>' <command>\n"
  } >&2
  return 1
}

run_cmd() {
  if _dry_run_active; then
    printf "[DRY RUN] %s\n" "$*"
  else
    "$@"
  fi
}

# ── doctor check primitives ───────────────────────────────────────────────────
_DOCTOR_PASS=0
_DOCTOR_FAIL=0
_DOCTOR_FAILED=0
_DOCTOR_WARN=0

doctor_pass() {
  _DOCTOR_PASS=$(( _DOCTOR_PASS + 1 ))
  printf "  ${_GREEN}[PASS]${_NC} %s\n" "$1"
}

doctor_fail() {
  _DOCTOR_FAIL=$(( _DOCTOR_FAIL + 1 ))
  _DOCTOR_FAILED=1
  printf "  ${_RED}[FAIL]${_NC} %s: %s\n" "$1" "${2:-}"
}

doctor_warn() {
  _DOCTOR_WARN=$(( _DOCTOR_WARN + 1 ))
  printf "  ${_YELLOW}[WARN]${_NC} %s: %s\n" "$1" "${2:-}"
}

# ── symlink helpers ───────────────────────────────────────────────────────────
safe_link() {
  local src="$1" dest="$2"
  if [[ -L "${dest}" ]]; then
    [[ "$(readlink "${dest}")" == "${src}" ]] && return 0
    run_cmd rm "${dest}"
  fi
  if [[ -e "${dest}" ]]; then
    log_warn "Backing up existing file: ${dest} → ${dest}.bak"
    run_cmd mv "${dest}" "${dest}.bak"
  fi
  if ! run_cmd ln -s "${src}" "${dest}"; then
    log_error "Failed to create symlink: ${dest} → ${src}"
    if [[ -e "${dest}.bak" ]]; then
      run_cmd mv "${dest}.bak" "${dest}"
    fi
    return 1
  fi
  log_info "Linked ${dest} → ${src}"
}

# _ai_config_tracked_items <repo_dir> <subdir>
# Prints, one per line and LC_ALL=C sorted, the distinct first path component
# below <subdir>/ of every file git tracks there, skipping dot-names. Linking
# only tracked items keeps runtime state (sessions, caches) out of $HOME links.
# Returns 1 with nothing printed when git fails, tracks nothing, or tracks a
# name containing a newline (one name per line cannot carry it), so callers
# fail closed instead of falling back to a directory glob. Output is read
# NUL-delimited and git's own exit status is checked with wait. git's stderr is
# left attached so a dubious-ownership or corrupt-index message reaches the
# operator. git is ${_AI_CONFIG_GIT:-git} with the four repo-location variables
# stripped: git -C does not override an inherited GIT_DIR (see shell.md).
_ai_config_tracked_items() {
  local _repo_dir="$1" _subdir="$2" _git="${_AI_CONFIG_GIT:-git}"
  local _path _rest _pid _names=""
  while IFS= read -r -d '' _path; do
    [[ ${_path} == "${_subdir}/"* ]] || continue
    _rest="${_path#"${_subdir}"/}"
    _rest="${_rest%%/*}"
    [[ ${_rest} == *$'\n'* ]] && return 1
    [[ -n ${_rest} && ${_rest} != .* ]] || continue
    _names+="${_rest}"$'\n'
  done < <(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    "${_git}" -C "${_repo_dir}" ls-files -z -- "${_subdir}")
  _pid=$!
  wait "${_pid}" || return 1
  [[ -n ${_names} ]] || return 1
  printf '%s' "${_names}" | LC_ALL=C sort -u
}

# _in_list <needle> <item...> -- rc 0 when <needle> equals one item exactly.
_in_list() {
  local _needle="$1" _item; shift
  for _item in "$@"; do
    [[ ${_item} == "${_needle}" ]] && return 0
  done
  return 1
}

# _is_claude_home_store <name> -- rc 0 when <name> is machine-local state.
_is_claude_home_store() {
  _in_list "$1" "${CLAUDE_HOME_STORES[@]}"
}

# _link_ai_config_subdir <ai_config_dir> <subdir> <tracked-list> <skip...>
# Links each name in <tracked-list> (newline-separated, from
# _ai_config_tracked_items) into $HOME/<subdir>, except <skip...>.
_link_ai_config_subdir() {
  local _dir="$1" _sub="$2" _tracked="$3" _name; shift 3
  local -a _names
  mapfile -t _names <<< "${_tracked}"
  for _name in "${_names[@]}"; do
    _in_list "${_name}" "$@" && continue
    # Home stores are tracked-but-machine-local; linking one would shadow the real data.
    [[ ${_sub} == .claude ]] && _is_claude_home_store "${_name}" && continue
    [[ -e "${_dir}/${_sub}/${_name}" ]] || continue
    safe_link "${_dir}/${_sub}/${_name}" "${HOME}/${_sub}/${_name}"
  done
  # A failed safe_link already logged itself.
  return 0
}

# _stale_link_remedy <name> <link> <target> -- prints the operator's fix. Never run by us.
_stale_link_remedy() {
  local _name="$1" _link="$2" _target="$3"
  if _is_claude_home_store "${_name}" && [[ -d ${_target} && -n "$(ls -A "${_target}")" ]]; then
    printf 'rm %s && mkdir %s && cp -a %s/. %s/' "${_link}" "${_link}" "${_target}" "${_link}"
  elif _is_claude_home_store "${_name}" && [[ -f ${_target} ]]; then
    printf 'rm %s && cp -a %s %s' "${_link}" "${_target}" "${_link}"
  else
    printf 'rm %s' "${_link}"
  fi
}

# _warn_stale_ai_config_links <ai_config_dir> <subdir> <tracked-list> <explicit> <skip...>
# Warns (never removes) about $HOME/<subdir> links, made by an earlier safe_link,
# to ai-config items this run no longer links: untracked, skipped, or a home
# store. <explicit> is the one name the caller links itself. Matching the exact
# readlink text leaves a link the operator pointed elsewhere alone.
_warn_stale_ai_config_links() {
  local _dir="$1" _sub="$2" _tracked="$3" _explicit="$4" _link _name _target; shift 4
  local -a _names
  mapfile -t _names <<< "${_tracked}"
  for _link in "${HOME}/${_sub}"/*; do
    [[ -L ${_link} ]] || continue
    _name="${_link##*/}"
    _target="${_dir}/${_sub}/${_name}"
    [[ "$(readlink "${_link}")" == "${_target}" ]] || continue
    [[ ${_name} == "${_explicit}" ]] && continue
    if _in_list "${_name}" "${_names[@]}" && ! _in_list "${_name}" "$@"; then
      # Still linked, unless it is a home store (never linked).
      [[ ${_sub} == .claude ]] || continue
      _is_claude_home_store "${_name}" || continue
    fi
    log_warn "Stale link ${_link} → ${_target}: ai-config no longer links this. Fix by hand: $(_stale_link_remedy "${_name}" "${_link}" "${_target}")"
  done
}

quiet_which() {
  which "$1" &>/dev/null
}

# resolve_uv
# Prints uv's absolute path, or fails with a remedy. Absolute rather than a bare
# `uv` because uv resolves to different builds per actor: an interactive shell
# gets the brew prefix, a git hook or cron does not. A bare name would install
# the venv from whichever uv happened to be on PATH, or silently from none.
resolve_uv() {
  local _uv
  # UV_BIN is an explicit override, checked first: it is the operator escape
  # hatch and the only seam a test can use to drive the not-found path, since
  # PATH mocking cannot remove the absolute-path candidates below.
  if [[ -n "${UV_BIN:-}" ]]; then
    if [[ -x "${UV_BIN}" ]]; then
      printf "%s\n" "${UV_BIN}"
      return 0
    fi
    log_error "UV_BIN is set to '${UV_BIN}' but that is not executable"
    return 1
  fi
  _uv="$(command -v uv 2>/dev/null)"
  if [[ -z "${_uv}" ]]; then
    # Array rather than a literal list so a test can reach the not-found
    # branch below. On any machine that HAS uv the hardcoded prefixes always
    # resolve, which makes that branch structurally untestable otherwise.
    #
    # This IS environment-settable, deliberately and with no new capability:
    # a scalar UV_FALLBACK_PATHS=/x from the environment yields ${#...[@]}==1
    # and iterates as one path. UV_BIN above already grants exactly that and
    # is checked first, so the surface is unchanged — and anyone able to set
    # either variable already executes as this user.
    if [[ ${#UV_FALLBACK_PATHS[@]} -eq 0 ]]; then
      UV_FALLBACK_PATHS=(/opt/homebrew/bin/uv /home/linuxbrew/.linuxbrew/bin/uv /usr/local/bin/uv)
    fi
    for _uv in "${UV_FALLBACK_PATHS[@]}"; do
      [[ -x "${_uv}" ]] && break
      _uv=""
    done
  fi
  if [[ -z "${_uv}" ]]; then
    log_error "uv not found — run 'brew install uv' (Homebrew or linuxbrew), or set UV_BIN"
    return 1
  fi
  printf "%s\n" "${_uv}"
}

# _resolve_npm
# Prints the absolute path of the Homebrew npm, or fails with a remedy. Never a
# PATH lookup and never /usr/bin/npm: a run without the Linuxbrew PATH prefix
# would otherwise reach the system npm, whose global prefix is /usr/local, and
# leave a stale copy of a pinned tool (jscpd) that wins on PATH.
# _NPM_BIN is the operator/test override, checked first; npm runs as the user,
# so it is not bats-gated. Set but not executable is a hard error.
# _NPM_FALLBACK_PATHS is a space-separated candidate list; unset or empty uses
# _npm_default_candidates, which is EMPTY under bats, so a test that names no
# fixture candidates finds nothing and fails closed instead of running the
# machine's real npm (a real `npm install -g` once broke a global that way).
# /usr/local/bin/npm is Intel Homebrew on macOS but, on Linux, the very
# system-prefix copy this function exists to avoid, so only Darwin accepts it;
# _NPM_INTEL_BREW_PATH moves it under bats only, so a fixture can reach the
# Darwin branch.
# _npm_default_candidates INTEL_PATH -- the built-in npm candidates: Linuxbrew,
# Apple-silicon Homebrew and INTEL_PATH; nothing at all under bats.
_npm_default_candidates() {
  [[ -n ${BATS_TEST_TMPDIR:-} ]] && return 0
  printf '%s\n' "/home/linuxbrew/.linuxbrew/bin/npm /opt/homebrew/bin/npm ${1}"
}

_resolve_npm() {
  local _cand _os="${_OVERRIDE_PLATFORM:-$(uname -s)}"
  local _intel _defaults
  _intel="$(_bats_seam "${_NPM_INTEL_BREW_PATH:-}" /usr/local/bin/npm)"
  _defaults="$(_npm_default_candidates "${_intel}")"
  if [[ -n "${_NPM_BIN:-}" ]]; then
    if [[ -x "${_NPM_BIN}" ]]; then
      printf "%s\n" "${_NPM_BIN}"
      return 0
    fi
    log_error "_NPM_BIN is set to '${_NPM_BIN}' but that is not executable"
    return 1
  fi
  # shellcheck disable=SC2086 # deliberate word split of a space-separated path list
  for _cand in ${_NPM_FALLBACK_PATHS:-${_defaults}}; do
    [[ ${_cand} == /usr/bin/npm ]] && continue
    [[ ${_cand} == "${_intel}" && ${_os} != Darwin ]] && continue
    if [[ -x "${_cand}" ]]; then
      printf "%s\n" "${_cand}"
      return 0
    fi
  done
  log_error "Homebrew npm not found (the system npm is never used) -- install node with 'brew install node', or set _NPM_BIN"
  return 1
}

# _npm_jscpd_starts NPM -- rc 0 when the jscpd in NPM's global prefix starts. Its program
# is an optional npm package: when that fails to install, `npm install` and `npm ls` still
# exit 0 and only running jscpd shows it. By prefix, so another jscpd on PATH cannot answer.
_npm_jscpd_starts() {
  local _prefix
  _prefix="$("$1" prefix -g 2> /dev/null)"
  if [[ -z "${_prefix}" ]]; then
    printf 'npm prefix -g named no folder, so jscpd could not be checked\n'
    return 1
  fi
  "${_prefix}/bin/jscpd" --version < /dev/null > /dev/null && return 0
  printf 'jscpd does not start: %s\n' "${_prefix}/bin/jscpd"
  return 1
}

# uv_sync_venv UV_BIN PYTHON_BIN VENV_PATH
# Installs VENV_PATH from the committed lock. One definition rather than three:
# every call site needs the identical --frozen/--project/--group set and differs
# only in which interpreter and which environment it targets.
#
# Callers resolve uv themselves rather than having this do it, because they
# handle its absence differently: run_update skips its section so the run still
# summarises, while the two bootstrap paths cannot proceed without it.
uv_sync_venv() {
  local _uv="$1" _python="$2" _venv="$3"
  local _args=(sync --frozen --project "${PERSONAL_GITREPOS}/${DOTFILES}" --python "${_python}" --group runtime --group test-lint)
  UV_PROJECT_ENVIRONMENT="${_venv}" "${_uv}" "${_args[@]}"
}

# brew_update -- returns 0 on success, 1 on a hard failure, 2 when only a cask
# upgrade or the tap trust failed.
brew_update() {
  if ! ensure_not_root; then
    return 1
  fi
  if ! command -v brew &>/dev/null; then
    log_info "Homebrew not found, installing Homebrew..."
    install_homebrew || return 1
  fi

  log_info "Updating Homebrew..."
  if ! brew update; then
    log_error "Failed to update Homebrew. Aborting."
    return 1
  fi

  # Re-establish tap trust on every update; Homebrew 6.0 trust checks block installs otherwise.
  # A failure does not stop the upgrades (an already-trusted tap still works),
  # but it is reported, last, so it stays inside the summary's detail tail: the
  # next install from that tap is refused. A hard failure below returns 1 first;
  # brew trust's own error is then the only record of it.
  local _rc=0 _trust_failed=0
  brew trust cloudflare/cloudflare getagentseal/codeburn gitguardian/tap hashicorp/tap oven-sh/bun redpanda-data/tap snyk/tap teamookla/speedtest || _trust_failed=1

  log_info "Upgrading installed formulae..."
  if ! brew upgrade --yes; then
    log_error "Failed to upgrade formulae. Aborting."
    return 1
  fi

  # A failed cask upgrade does not stop the run (a cask can fail on an app
  # its own updater already replaced), but it must not read as success:
  # return 2 so callers can report it.
  log_info "Upgrading installed casks..."
  if ! brew upgrade --cask --greedy --yes; then
    log_warn "Some casks failed to upgrade; continuing."
    _rc=2
  fi

  log_info "Cleaning Homebrew up..."
  if ! brew cleanup; then
    log_error "Failed to clean up. Aborting."
    return 1
  fi

  if [[ ${_trust_failed} -eq 1 ]]; then
    log_warn "brew trust failed: Homebrew refuses formulae and casks from a tap it does not trust"
    _rc=2
  fi
  [[ ${_rc} -eq 0 ]] && log_info "Homebrew update process completed successfully."
  return "${_rc}"
}

ensure_not_root() {
  if [[ $(id -u) -eq 0 ]]; then
    log_error "Homebrew cannot run as root. Re-run without sudo."
    return 1
  fi
  return 0
}

brew_formula_installed() {
  local formula="$1"
  if ! ensure_not_root; then
    return 1
  fi
  if [[ "$formula" == */* ]]; then
    brew list --formula --full-name | grep -q "^${formula}$"
  else
    brew list --formula | grep -q "^${formula}$"
  fi
}

brew_install_formula() {
  local formula="$1"
  if ! ensure_not_root; then
    return 1
  fi
  if ! brew_formula_installed "$formula"; then
    NONINTERACTIVE=1 brew install "$formula" || return 1
  fi
}

# A cask needs its own guard: brew_formula_installed above greps `brew list
# --formula` in BOTH branches, so an installed cask never matches and the caller
# would reinstall it on every setup run. Measured 2026-09-12 against `codex`,
# which is a cask on Linux as well as macOS.
brew_cask_installed() {
  local cask="$1"
  if ! ensure_not_root; then
    return 1
  fi
  brew list --cask --full-name 2>/dev/null | grep -q "^${cask}$"
}

brew_install_cask() {
  local cask="$1"
  if ! ensure_not_root; then
    return 1
  fi
  if ! brew_cask_installed "$cask"; then
    NONINTERACTIVE=1 brew install --cask "$cask" || return 1
  fi
}

brew_tap_installed() {
  local tap="$1"
  if ! ensure_not_root; then
    return 1
  fi
  brew tap | grep -q "^${tap}$"
}

brew_tap_if_missing() {
  local tap="$1"
  if ! ensure_not_root; then
    return 1
  fi
  if ! brew_tap_installed "$tap"; then
    brew tap "$tap"
  fi
}

app_dir_exists() {
  local path="$1"
  local normalized="${path//\\ / }"
  [[ -d "$normalized" ]]
}

_any_update_flag() {
  [[ -n ${UPDATE_BREW:-}   ]] || [[ -n ${UPDATE_PIP:-}    ]] || \
  [[ -n ${UPDATE_GEMS:-}   ]] || [[ -n ${UPDATE_MAS:-}    ]] || \
  [[ -n ${UPDATE_PKGS:-}   ]] || [[ -n ${UPDATE_CLAUDE:-} ]]
}

check_and_install_nala() {
  log_info "Installing nala"
  if [[ "$(uname -s)" = "Linux" ]]; then
    if [[ $(awk -F= '/^NAME/{print $2}' /etc/os-release | tr -d '"') = "Ubuntu" ]]; then
      # `hi` is a held nala, which is installed (see _apt_pkg_installed).
      if ! dpkg -l nala 2>/dev/null | grep -q '^[ih]i '; then
        log_info "Installing nala via apt"
        sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" nala -y
      fi
    fi
  fi
}

usage() {
  cat << EOF
Usage: $0 -t <type> [--dry-run] [-w]
Types:
  setup_user : Sets up a basic user environment for the current user
  setup      : Runs a full machine and developer setup
               Flags: --brew-install, --mas-install
  developer  : Runs a developer setup with packages and python virtual environment for running ansible
  ansible    : Just runs the ansible setup using a python virtual environment. Typically used after a python update
  recreate-venv : Force-delete and recreate a pyenv virtualenv
               Flags: --venv-name (default: ansible)
  recreate-ruby  : Force-delete and reinstall the pinned Ruby version
  ssh-keys   : Generate this machine's RSA-4096 github and fleet keys
  ssh-harden : Move sshd to an RSA-4096 host key and post-quantum key exchange (--stage keys|pin|users; calls sudo)
  update     : Does a system update of packages including brew packages
               Flags: --brew-only, --pip-only, --gems-only, --mas-only, --claude-only
  doctor     : Active health checks: symlinks, tools, credential dir permissions, version drift. Exits non-zero on failure
  check-versions : Compare pinned tool versions in lib/constants.sh against latest GitHub releases
               Flags: --update
Options:
  --dry-run       : Suppress outbound writes (git push, rsync --delete, state-ledger
                    entry writes). NOT an offline mode: fetches, ff-only pulls,
                    package upgrades, uv sync, and the state-ledger clone/init
                    still run for real
  --brew-install  : (setup only) Ensure Homebrew is installed, update, and run brew bundle installs
  --mas-install   : (setup only) Install/update Mac App Store apps via mas (macOS only)
  --brew-only     : (update only) Update Homebrew formulae and casks only
  --pip-only      : (update only) Update pip packages only
  --gems-only     : (update only) Update Ruby gems only
  --mas-only      : (update only) Update Mac App Store apps only
  --pkgs-only     : (update only) Update Linux system packages only (apt/snap)
  --claude-only   : (update only) Update Claude plugins only
  --update        : (check-versions only) Interactively prompt to update outdated version pins in lib/constants.sh (homebrew-install is report-only and is not prompted)
  --prune         : (setup_user and setup) Let the authorized_keys step remove keys outside keys/ssh
  --stage         : (ssh-harden only) Stage to run: keys, pin or users
  --venv-name     : (recreate-venv only) Name of the pyenv virtualenv to recreate (default: ansible)
EOF
  exit 0
}

# ── cross-platform install dispatchers ───────────────────────────────────────

install_git() {
  if [[ -n ${MACOS} ]]; then
    install_git_macos
  elif [[ -n ${LINUX} ]]; then
    install_git_linux
  else
    log_error "Unsupported platform — cannot install git"
    return 1
  fi
}

install_zsh() {
  if [[ -n ${MACOS} ]]; then
    install_zsh_macos
  elif [[ -n ${LINUX} ]]; then
    install_zsh_linux
  else
    log_error "Unsupported platform — cannot install zsh"
    return 1
  fi
}

install_bats() {
  if [[ -n ${MACOS} ]]; then
    install_bats_macos
  elif [[ -n ${LINUX} ]]; then
    install_bats_linux
  else
    log_error "Unsupported platform — cannot install bats"
    return 1
  fi
}

# install_uv_pinned
# Installs the pinned uv for the current platform. Dispatches on `uname -s`
# (not MACOS/LINUX) because `make install-pinned-uv` runs it without detect_env.
# Callers gate on HAS_DEVTOOLS; this function does not. An unsupported OS warns
# and returns 0, matching the per-platform workers' "no pin" behaviour.
install_uv_pinned() {
  local _os="${_OVERRIDE_PLATFORM:-$(uname -s)}"
  case "${_os}" in
    Darwin) install_uv_pinned_macos ;;
    Linux) _install_ubuntu_uv_pinned ;;
    *)
      log_warn "no pinned uv installer for ${_os}; skipping"
      return 0
      ;;
  esac
}

# _bats_seam <seam value> <production default>
# Prints the seam value only under bats (BATS_TEST_TMPDIR non-empty) and only
# when the value itself is non-empty; otherwise prints the production default.
# Use it for any seam that chooses a path read or written as root, or the binary
# that extracts what lands in a root-owned directory: an exported variable must
# never steer root outside the test suite. Call it as
# "$(_bats_seam "${_SEAM_VAR:-}" /production/default)"; printf '%s' keeps the
# result free of a trailing newline.
_bats_seam() {
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${1:-} ]]; then
    printf '%s' "$1"
  else
    printf '%s' "$2"
  fi
}

# _install_uv_pinned_for <Linux|Darwin>
# Installs the pinned uv under ~/.local/share/dotfiles/pinned/uv-<UV_VER>/ (the
# path resolve_pinned_uv reads) via _install_pinned_release_binary. A platform
# with no pin warns and returns 0. The destination is passed as the seventh
# argument, because _RELEASE_BIN_DIR is honoured only under bats and this path
# must hold outside it. _UV_PINNED_URL/_UV_PINNED_SHA256 are honoured only under bats (the _HASHICORP_SOURCE_DIR precedent): an ambient
# export must never replace the in-repo digest on a real download.
_install_uv_pinned_for() {
  local _os="$1" _asset _sha
  # read fails on EOF, which is what an unpinned platform's empty stdout gives.
  if ! read -r _asset _sha < <(_uv_pinned_asset "${_os}" "${_UNAME_M}"); then
    log_warn "no pinned uv for ${_os} ${_UNAME_M}; skipping"
    return 0
  fi
  local _url="https://github.com/astral-sh/uv/releases/download/${UV_VER}/${_asset}.tar.gz"
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    _url="${_UV_PINNED_URL:-${_url}}"
    _sha="${_UV_PINNED_SHA256:-${_sha}}"
  fi
  local _dir="${HOME}/.local/share/dotfiles/pinned/uv-${UV_VER}"
  _install_pinned_release_binary uv "${UV_VER}" "${_url}" "${_sha}" targz "$(_uv_pinned_version_regex)" "${_dir}"
}

# install_elan_pinned
# Installs elan ELAN_VER, sha256-verified, into ~/.elan/bin. The tarball's
# elan-init is staged into a per-call mktemp -d directory through
# _install_pinned_release_binary, so the file executed is always the one this
# call downloaded and verified (a reused copy accepted on its --version string
# alone can never reach the run). --no-modify-path stops elan-init appending to
# ~/.zprofile, a symlink into the dotfiles tree; --default-toolchain none
# fetches no Lean toolchain. ELAN_HOME is unset for the run: elan honours it,
# and an exported one would install outside ~/.elan, which the re-read checks. Does not gate on HAS_DEVTOOLS: callers do.
# _ELAN_PINNED_URL/_ELAN_PINNED_SHA256 are honoured only under bats.
# rc 0 installed, already current, or no pin for this platform; 1 failure.
install_elan_pinned() {
  local _os="${_OVERRIDE_PLATFORM:-$(uname -s)}" _stem _sha
  # read fails on EOF, which is what an unpinned platform's empty stdout gives.
  if ! read -r _stem _sha < <(_elan_pinned_asset "${_os}" "${_UNAME_M}"); then
    log_warn "no pinned elan for ${_os} ${_UNAME_M}; skipping"
    return 0
  fi

  local _re="^elan ${ELAN_VER//./\\.}( |\$)"
  local _elan="${HOME}/.elan/bin/elan"
  if [[ -x "${_elan}" ]] && "${_elan}" --version 2>&1 | grep -qE "${_re}"; then
    printf 'elan %s already installed\n' "${ELAN_VER}"
    return 0
  fi

  local _url="https://github.com/leanprover/elan/releases/download/v${ELAN_VER}/elan-${_stem}.tar.gz"
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    _url="${_ELAN_PINNED_URL:-${_url}}"
    _sha="${_ELAN_PINNED_SHA256:-${_sha}}"
  fi

  local _stage
  _stage="$(mktemp -d "${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}/elan-init.XXXXXXXX")" || return 1
  if ! _install_pinned_release_binary elan-init "${ELAN_VER}" "${_url}" "${_sha}" targz \
    "^elan-init ${ELAN_VER//./\\.}( |\$)" "${_stage}" > /dev/null; then
    rm -rf "${_stage}"
    return 1
  fi

  if ! (cd "${_stage}" && env -u ELAN_HOME ./elan-init -y --no-modify-path --default-toolchain none < /dev/null); then
    log_error "elan-init failed"
    rm -rf "${_stage}"
    return 1
  fi
  rm -rf "${_stage}"

  if [[ ! -x "${_elan}" ]] || ! "${_elan}" --version 2>&1 | grep -qE "${_re}"; then
    log_error "elan: ~/.elan/bin/elan does not report elan ${ELAN_VER} after install"
    return 1
  fi
  printf 'elan %s installed\n' "${ELAN_VER}"
}

# install_gitleaks
# Installs the pinned gitleaks GITLEAKS_VER under
# ~/.local/share/dotfiles/pinned/gitleaks-<GITLEAKS_VER>/ via
# _install_pinned_release_binary, so each version has its own directory and no
# other gitleaks-* directory is ever removed. Does not gate on any HAS_*
# capability: callers decide. The destination is the seventh argument because
# _RELEASE_BIN_DIR is honoured only under bats. _GITLEAKS_URL/_GITLEAKS_SHA256
# are honoured only under bats (the _UV_PINNED_URL precedent): an ambient export
# must never replace the in-repo digest on a real download.
# rc 0 installed or already current; 1 no pin for this platform, pins stale
# against GITLEAKS_VER, or the installer failed; 2 installed, but lib/constants.sh
# on disk now pins a different version than this run loaded (warned).
# _GITLEAKS_CONSTANTS_FILE replaces that path, honoured only under bats.
install_gitleaks() {
  local _os="${_OVERRIDE_PLATFORM:-$(uname -s)}" _token _sha_line _sha _url _consts _disk _stale=0
  case "${_os}/${_UNAME_M}" in
    Linux/x86_64) _token="amd64" ;;
    Linux/aarch64 | Linux/arm64) _token="arm64" ;;
    Darwin/x86_64) _token="darwin-amd64" ;;
    Darwin/arm64) _token="darwin-arm64" ;;
    *)
      log_warn "gitleaks: no pinned release for ${_os}/${_UNAME_M}; not installed"
      return 1
      ;;
  esac

  if [[ "${GITLEAKS_SHA256_FOR_VER}" != "${GITLEAKS_VER}" ]]; then
    log_warn "gitleaks: sha256 pins are for ${GITLEAKS_SHA256_FOR_VER}, not GITLEAKS_VER ${GITLEAKS_VER}; run scripts/refresh-sha256-pins.sh gitleaks"
    return 1
  fi

  _url="$(_release_asset_url gitleaks "${_token}")" || return 1
  _sha_line="$(_release_asset_sha gitleaks "${_token}")" || return 1
  # _release_asset_sha prints "<VARIABLE> <value>"; the pin is the second field.
  _sha="${_sha_line#* }"
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    _url="${_GITLEAKS_URL:-${_url}}"
    _sha="${_GITLEAKS_SHA256:-${_sha}}"
  fi

  # Constants are sourced before setup/update pulls dotfiles, so this run can
  # hold an older GITLEAKS_VER than the checkout now on disk.
  _consts="${DOTFILES_REPO_ROOT}/lib/constants.sh"
  [[ -n ${BATS_TEST_TMPDIR:-} ]] && _consts="${_GITLEAKS_CONSTANTS_FILE:-${_consts}}"
  _disk="$(sed -n 's/^GITLEAKS_VER="\([^"]*\)"$/\1/p' "${_consts}" 2> /dev/null | head -n 1)"
  if [[ -n ${_disk} && ${_disk} != "${GITLEAKS_VER}" ]]; then
    log_warn "gitleaks: lib/constants.sh now pins ${_disk}, but this run loaded ${GITLEAKS_VER}; re-run setup to install ${_disk}"
    _stale=1
  fi

  _install_pinned_release_binary gitleaks "${GITLEAKS_VER}" "${_url}" "${_sha}" targz \
    "^gitleaks version ${GITLEAKS_VER//./\\.}\$" \
    "${HOME}/.local/share/dotfiles/pinned/gitleaks-${GITLEAKS_VER}" || return 1
  [[ ${_stale} -eq 1 ]] && return 2
  return 0
}

# Which shell the ACCOUNT is set to, not which shell is currently running.
# `${SHELL}` is the invoking shell's environment variable, so a provision run
# started from zsh reads "already zsh" while the passwd entry still says
# /bin/bash -- the guard cannot see the thing it guards. Read the account.
#
# _OVERRIDE_CURRENT_LOGIN_SHELL exists so tests can drive both branches without
# reading (or changing) the developer's real account, which is the only other
# way to reach them.
_current_login_shell() {
  if [[ -n ${_OVERRIDE_CURRENT_LOGIN_SHELL+x} ]]; then
    printf '%s\n' "${_OVERRIDE_CURRENT_LOGIN_SHELL}"
    return 0
  fi
  if [[ -n ${MACOS} ]]; then
    dscl . -read "/Users/${USER}" UserShell 2>/dev/null | awk '{print $2}'
  else
    getent passwd "${USER}" 2>/dev/null | awk -F: '{print $7}'
  fi
}

setup_zsh_as_default_shell() {
  log_info "Setting ZSH as shell..."

  ZSH_PATH="${_OVERRIDE_ZSH_PATH:-/bin/zsh}"

  local _current
  _current="$(_current_login_shell)"

  if [[ "${_current}" == "${ZSH_PATH}" ]]; then
    log_info "Login shell is already ${ZSH_PATH}"
    return 0
  fi

  if [[ ! -x "${ZSH_PATH}" ]]; then
    log_error "Error: ${ZSH_PATH} does not exist"
    return 1
  fi

  # chsh is setuid root but authenticates the INVOKING user through PAM, so it
  # prompts for a password and exits 1 in every non-interactive actor -- a
  # provision run, cron, ssh 'cmd'. Measured on `claude` 2026-09-12:
  # `chsh: PAM: Authentication failure`, rc=1, shell unchanged. Try the
  # passwordless-sudo form first, which is what a provision run can satisfy,
  # and fall back to bare chsh for an interactive operator who can type one.
  #
  # Both rcs are checked. The previous version checked neither and then logged
  # success unconditionally, so a failed change reported as a completed one.
  if ! sudo -n chsh -s "${ZSH_PATH}" "${USER}" 2>/dev/null && ! chsh -s "${ZSH_PATH}"; then
    log_error "Could not change login shell to ${ZSH_PATH}"
    return 1
  fi

  log_info "Changed default shell to ${ZSH_PATH}"
}

# The check that would have caught the failure above. `claude` was provisioned
# on 2026-09-12, the run reported success, and the account was still on
# /bin/bash -- found only when the operator logged in and got a bash prompt.
# A provisioning step that cannot verify its own outcome needs a checker that
# reads the outcome independently, which is what this is: it asks the account,
# not the running shell, and not the provision's own report.
_doctor_check_login_shell() {
  printf "\nLogin shell:\n"
  local _current _expected
  _expected="${_OVERRIDE_ZSH_PATH:-/bin/zsh}"
  _current="$(_current_login_shell)"

  if [[ -z ${_current} ]]; then
    # Distinct from a wrong shell: the probe failed, so we know nothing. A
    # warn rather than a pass, because an unreadable account is not evidence
    # the shell is correct.
    doctor_warn "login shell" "could not read the account's shell"
  elif [[ "${_current}" == "${_expected}" ]]; then
    doctor_pass "login shell (${_current})"
  else
    doctor_fail "login shell" "is ${_current}, expected ${_expected} — re-run setup_env.sh -t setup_user"
  fi
}

run_doctor() {
  _DOCTOR_PASS=0
  _DOCTOR_FAIL=0
  _DOCTOR_FAILED=0
  _DOCTOR_WARN=0

  printf "=== Doctor Report ===\n"
  printf "\nOS Detection:\n"
  printf "  MACOS=%s  LINUX=%s\n" "${MACOS:-<unset>}" "${LINUX:-<unset>}"
  printf "  UBUNTU=%s  NOBLE=%s\n" "${UBUNTU:-<unset>}" "${NOBLE:-<unset>}"
  printf "\nProfile:\n"
  printf "  PROFILE=%s\n" "${PROFILE:-unknown}"
  printf "\nCapabilities:\n"
  printf "  HAS_GUI=%s\n"      "${HAS_GUI:-<unset>}"
  printf "  HAS_DEVTOOLS=%s\n" "${HAS_DEVTOOLS:-<unset>}"
  printf "  HAS_AWS=%s\n"      "${HAS_AWS:-<unset>}"
  printf "  HAS_K8S=%s\n"      "${HAS_K8S:-<unset>}"
  printf "  HAS_DOCKER=%s\n"   "${HAS_DOCKER:-<unset>}"
  printf "  HAS_RUST=%s\n"     "${HAS_RUST:-<unset>}"
  printf "  HAS_SNAP=%s\n"     "${HAS_SNAP:-<unset>}"
  printf "  HAS_PRINTING=%s\n" "${HAS_PRINTING:-<unset>}"
  printf "\nKey Paths:\n"
  printf "  HOME=%s\n"              "${HOME}"
  printf "  PERSONAL_GITREPOS=%s\n" "${PERSONAL_GITREPOS:-<unset>}"
  printf "  DOTFILES=%s\n"          "${DOTFILES:-<unset>}"
  printf "  BREWFILE_LOC=%s\n"      "${BREWFILE_LOC:-<unset>}"
  printf "  CHRUBY_LOC=%s\n"        "${CHRUBY_LOC:-<unset>}"

  printf "\n=== Checks ===\n"

  _doctor_check_profile
  _doctor_check_symlinks
  _doctor_check_symlink_roots
  _doctor_check_tools
  _doctor_check_dev_tools
  _doctor_check_login_shell
  _doctor_check_cred_dirs
  _doctor_check_repo_sessions
  _doctor_check_hooks_path
  _doctor_check_git_hooks
  _doctor_check_ggshield
  _doctor_check_gitguardian_config
  _doctor_check_versions
  _doctor_check_aws_key_expiry
  _doctor_check_gnu_coreutils
  _doctor_check_brew_links
  _doctor_check_conffile_dist
  _doctor_check_flatpak_gl
  _doctor_check_nvidia_driver
  _doctor_check_dpkg_state
  _doctor_check_inotify_limits
  _doctor_check_kernel_keys
  _doctor_check_perf_paranoid
  _doctor_check_rex_server
  _doctor_check_rex_config
  _doctor_check_pyenv_shims
  _doctor_check_plugin_node_paths
  _doctor_check_renovate_cadence
  _doctor_check_ledger_drift_cadence
  _doctor_check_security_alert_cadence

  printf "\n=== Summary ===\n"
  printf "%d checks passed, %d failed, %d warnings\n" "${_DOCTOR_PASS}" "${_DOCTOR_FAIL}" "${_DOCTOR_WARN}"

  [[ ${_DOCTOR_FAILED} -eq 0 ]]
}

_doctor_check_profile() {
  printf "\nMachine profile:\n"
  # PROFILE="unknown" is a well-formed answer with no HAS_* capabilities --
  # it degrades every capability-gated check downstream (Brewfile drift,
  # snap/flatpak branches) silently, with nothing to say so. Fail loudly
  # rather than warn: a genuinely new machine's first `doctor` run should
  # name the gap and point at the one-line remedy, not blend into the rest
  # of the report.
  #
  # The sentinel is checked FIRST, and deliberately: detect_env.sh:23 now
  # returns before assigning PROFILE when config/profiles.sh cannot be
  # loaded, so a PROFILE value inherited from the parent shell (e.g. the
  # export config/profiles.zsh performs at login) can survive into this
  # process unchanged. Branching on PROFILE alone would report PASS for a
  # machine whose identity table never loaded this run -- a regression
  # introduced by that early return, not a pre-existing defect (see
  # docs/superpowers/specs/2026-08-23-profiles-bash-version-guard-design.md
  # section 3). [[ -z ${PROFILE+x} ]] does not fix it: PROFILE is set, just
  # stale.
  if [[ "${_PROFILES_LOADED:-0}" != 1 ]]; then
    doctor_fail "PROFILE" "config/profiles.sh did not load this run — any PROFILE value shown above came from the parent shell, not from this process. Check the file exists and is readable: ls -l config/profiles.sh"
  elif [[ "${PROFILE:-unknown}" == "unknown" ]]; then
    doctor_fail "PROFILE" "unmapped hostname '$(hostname -s)' — add a row to config/profiles.sh"
  else
    doctor_pass "PROFILE (${PROFILE})"
  fi
}

_doctor_check_symlinks() {
  printf "\nSymlinks:\n"
  local _label _link

  # shellcheck disable=SC2088 # tildes are display labels, not expanded paths
  local -a _checks=(
    "~/.zshrc          ${HOME}/.zshrc"
    "~/.zprofile       ${HOME}/.zprofile"
    "~/.zshenv         ${HOME}/.zshenv"
    "~/.vimrc          ${HOME}/.vimrc"
    "~/.tmux.conf      ${HOME}/.tmux.conf"
    "~/.gemrc          ${HOME}/.gemrc"
    "~/.ssh/config     ${HOME}/.ssh/config"
    "~/.ssh/known_hosts_fleet  ${HOME}/.ssh/known_hosts_fleet"
    "~/.config/starship.toml  ${HOME}/.config/starship.toml"
    "~/.config/.zshrc.d       ${HOME}/.config/.zshrc.d"
    "~/.gitconfig      ${HOME}/.gitconfig"
  )

  local _entry
  for _entry in "${_checks[@]}"; do
    _label="${_entry%%  *}"
    _link="${_entry##*  }"
    if [[ -L "${_link}" ]] && [[ -e "${_link}" ]]; then
      doctor_pass "${_label}"
    elif [[ -L "${_link}" ]]; then
      doctor_fail "${_label}" "broken symlink (target missing)"
    else
      doctor_fail "${_label}" "symlink missing"
    fi
  done
}
_doctor_check_symlink_roots() {
  printf "\nSymlink roots:\n"
  local _dotfiles_root="${PERSONAL_GITREPOS}/${DOTFILES}"
  if [[ -d "${_dotfiles_root}" ]]; then
    doctor_pass "${_dotfiles_root}"
  else
    doctor_fail "${_dotfiles_root}" "directory missing — symlinks may be broken"
  fi
}
_doctor_check_tools() {
  printf "\nTools:\n"
  local _tool
  local -a _common_tools=(git zsh curl tmux bats)

  for _tool in "${_common_tools[@]}"; do
    if command -v "${_tool}" &>/dev/null; then
      doctor_pass "${_tool}"
    else
      doctor_fail "${_tool}" "not found"
    fi
  done

  if [[ -n ${MACOS} ]]; then
    if command -v brew &>/dev/null; then
      doctor_pass "brew"
    else
      doctor_fail "brew" "not found"
    fi
  fi

  if [[ -n ${LINUX} ]]; then
    if [[ -n ${UBUNTU} ]]; then
      if command -v apt-get &>/dev/null; then
        doctor_pass "apt-get"
      else
        doctor_fail "apt-get" "not found"
      fi
    fi
  fi
}
# Macs get pwsh/zig/terraform/tfsec from the Brewfile and tflint from
# _install_macos_tflint (pinned release binary), so this arm is
# Linux-only. WARN only, never FAIL -- every install it reports on is
# advisory (setup_env.sh -t developer). Judged by whether each tool RUNS,
# not merely resolves: a probe from ${HOME} under `timeout` so a hung binary
# cannot block doctor and a project-local version file (e.g.
# .terraform-version) cannot steer the result.
_doctor_check_dev_tools() {
  if [[ -z ${LINUX} ]] || [[ -z ${HAS_DEVTOOLS} ]]; then
    return 0
  fi

  # `cd ""` returns 0 and leaves cwd untouched -- an unset HOME would
  # silently probe from wherever doctor happened to be invoked, letting a
  # project-local version file (e.g. .terraform-version) steer the result,
  # which is exactly the property this arm exists to prevent. An unreadable
  # HOME fails the OTHER direction: `cd` returns 1 for every tool, and six
  # healthy installs would report "does not run (rc 1)" and send the
  # operator to reinstall them. Neither is a per-tool problem, so this is
  # one WARN for the whole arm rather than six misleading verdicts.
  #
  # `-d` alone only stats the path -- it says nothing about whether IT is
  # traversable, only that it exists and is a directory. A HOME lacking its
  # own execute bit (e.g. chmod 0600) passes `-d` and then fails every
  # probe's `cd`, which is exactly the rc-1 misattribution this guard
  # exists to prevent. `( cd ... )` in a subshell is the actual operation
  # every probe below performs, so testing it directly is what the guard
  # needs rather than a proxy for it.
  local _probe_dir="${HOME:-}"
  if [[ -z "${_probe_dir}" ]] || [[ ! -d "${_probe_dir}" ]] || ! ( cd "${_probe_dir}" ) 2>/dev/null; then
    printf "\nDev tools:\n"
    doctor_warn "dev tools" "cannot probe: HOME is unset or unreadable"
    return 0
  fi

  printf "\nDev tools:\n"

  # Resolved once, defensively: an absent `timeout` must not turn every
  # tool's probe into a false "does not run" -- degrade to running the
  # probe unbounded rather than report the whole arm broken. The accepted
  # cost of that degrade: a genuinely hung tool can then block doctor
  # itself, since nothing bounds the probe any more. Accepted because every
  # Linux target this arm runs on ships coreutils (and therefore `timeout`)
  # by construction -- the unbounded branch exists for a shim-scoped test
  # PATH, not for an expected production gap. The gtimeout fallback is the
  # one _doctor_check_brew_links uses, so the arm stays bounded if it is
  # ever enabled outside Linux.
  local _timeout_bin
  _timeout_bin="$(_doctor_resolve_timeout)"

  local _tool _bin _args _rc
  for _tool in pwsh tflint zig terraform tfsec session-manager-plugin; do
    case "${_tool}" in
      pwsh) _args="-NoProfile -Command exit" ;;
      tflint) _args="--version" ;;
      zig) _args="version" ;;
      terraform) _args="version" ;;
      tfsec) _args="--version" ;;
      session-manager-plugin) _args="--version" ;;
    esac

    _bin="$(command -v "${_tool}" 2>/dev/null)"
    if [[ -z "${_bin}" ]]; then
      doctor_warn "${_tool}" "not found — setup_env.sh -t developer"
      continue
    fi

    if [[ -n "${_timeout_bin}" ]]; then
      # shellcheck disable=SC2086 # word-splitting is the point: ${_args} carries multiple args
      ( cd "${_probe_dir}" && "${_timeout_bin}" "${_DOCTOR_PROBE_TIMEOUT:-10}" "${_bin}" ${_args} ) &>/dev/null
    else
      # shellcheck disable=SC2086 # word-splitting is the point: ${_args} carries multiple args
      ( cd "${_probe_dir}" && "${_bin}" ${_args} ) &>/dev/null
    fi
    _rc=$?

    if [[ ${_rc} -eq 0 ]]; then
      doctor_pass "${_tool}"
    else
      doctor_warn "${_tool}" "does not run (rc ${_rc}) — setup_env.sh -t developer"
    fi
  done
}
_doctor_check_cred_dirs() {
  printf "\nCredential directories:\n"
  local -a _dirs=("${HOME}/.aws" "${HOME}/.tf_creds" "${HOME}/.ssh")
  local _label _perms

  local _dir
  for _dir in "${_dirs[@]}"; do
    # shellcheck disable=SC2088 # display label, not a path
    _label="~/${_dir##"${HOME}/"}"
    if [[ ! -d "${_dir}" ]]; then
      doctor_fail "${_label}" "missing"
      continue
    fi
    if [[ -n ${MACOS} ]]; then
      _perms=$(stat -f '%OLp' "${_dir}")
    else
      _perms=$(stat -c '%a' "${_dir}")
    fi
    if [[ "${_perms}" == "700" ]]; then
      doctor_pass "${_label} (700)"
    else
      doctor_fail "${_label}" "expected 700, got ${_perms}"
    fi
  done
}
_doctor_check_hooks_path() {
  printf "\nGit hooksPath:\n"
  local _offenders _scope _value _remedy
  _offenders="$(_git_hooks_hookspath_offenders)"

  local -a _hp_pinned=()
  while IFS=$'\t' read -r _scope _remedy _value; do
    [[ -z "${_scope}" ]] && continue
    _hp_pinned+=("${_scope}")
    # An empty OR whitespace-only value is a real pin that disables hooks,
    # not an absent one -- render it so the FAIL line does not read "pinned
    # to  --" or "pinned to   --" with an invisible run of spaces. Both are
    # grouped under the same "(empty)" label because git cannot use either
    # as a usable hooks directory, and the operator's remedy (unset the key)
    # is identical for both.
    [[ -z "${_value//[[:space:]]/}" ]] && _value="(empty)"
    doctor_fail "${_scope}" "pinned to ${_value} — remedy: ${_remedy}"
  done <<< "${_offenders}"

  # Each scope reports independently: a pin at one must not suppress the
  # other's PASS, or an operator fixing the loud one has no signal that the
  # quiet one was ever checked.
  for _scope in system global; do
    local _found=0 _p
    for _p in "${_hp_pinned[@]+"${_hp_pinned[@]}"}"; do
      [[ "${_p}" == "${_scope}" ]] && _found=1
    done
    [[ ${_found} -eq 0 ]] && doctor_pass "${_scope}: unset"
  done

  # Explicit, unconditional return: the loop above ends on a `[[ ]] && cmd`
  # whose own exit status is the last thing bash sees. When the final scope
  # (global) IS pinned, that conditional is false and the function would
  # otherwise implicitly exit 1 -- read as a real failure by any caller that
  # invokes it directly rather than via `run`. This check's contract is
  # side-effect-only (doctor_fail/doctor_pass counters); a bare bash
  # expression is not a suitable proxy for that contract.
  return 0
}
# _doctor_git_hook_remedy <repo_dir> <hook> <remedy_dir> prints the command that
# reinstalls HOOK. A repo that tracks .pre-commit-config.yaml and has no tracked
# file named <hook> or <hook>-hook.sh gets that hook from `pre-commit install`;
# every other hook comes from the repo's install-hooks target.
_doctor_git_hook_remedy() {
  local _dir="$1" _hook="$2" _remedy_dir="$3"
  local _file _base _has_source=0 _has_config=0
  if [[ -n "$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
      git -C "${_dir}" ls-files -- .pre-commit-config.yaml 2>/dev/null)" ]]; then
    _has_config=1
  fi
  while IFS= read -r -d '' _file; do
    _base="${_file##*/}"
    if [[ "${_base}" == "${_hook}" || "${_base}" == "${_hook}-hook.sh" ]]; then
      _has_source=1
    fi
  done < <(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
    git -C "${_dir}" ls-files -z 2>/dev/null)
  if [[ ${_has_config} -eq 1 && ${_has_source} -eq 0 ]]; then
    printf 'cd %s && pre-commit install' "${_dir}"
  else
    printf 'make -C %s install-hooks' "${_remedy_dir}"
  fi
}

# _doctor_check_git_hooks judges the installed hooks of every HOOK_EXPECTED_REPOS
# repo cloned under PERSONAL_GITREPOS: present, executable, and that repo's own
# (or a pre-commit shim that can run here). Read-only: it repairs nothing.
_doctor_check_git_hooks() {
  printf "\nGit hooks:\n"
  local -a _repos=()
  if [[ -n "${HOOK_EXPECTED_REPOS+x}" ]]; then
    _repos=("${HOOK_EXPECTED_REPOS[@]}")
  fi
  if [[ ${#_repos[@]} -eq 0 ]]; then
    doctor_fail "git hooks" "HOOK_EXPECTED_REPOS is empty — config/hook_repos.sh missing or empty"
    return 0
  fi
  # A pinned core.hooksPath makes `--git-path hooks` answer the pin for every
  # repo, so each would report the same wrong cause; _doctor_check_hooks_path
  # already owns that finding.
  if [[ -n "$(_git_hooks_hookspath_offenders)" ]]; then
    doctor_warn "git hooks" "skipped: core.hooksPath is pinned (see Git hooksPath above)"
    return 0
  fi

  local _name _dir _remedy_dir _hooks_dir _missing _rc _hook _hook_path
  local _out _word _reason _default _cand _msg _branch _wt _faulty _found=0 _m _remedies _r _seen
  for _name in "${_repos[@]}"; do
    _dir="${PERSONAL_GITREPOS}/${_name}"
    if [[ ! -d "${_dir}" ]]; then
      printf '  - %s: not cloned on this host\n' "${_name}"
      continue
    fi
    _found=1
    [[ -d "${_dir}/.git" ]] || continue
    if ! env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        git -C "${_dir}" rev-parse --git-dir >/dev/null 2>&1; then
      doctor_fail "${_name}" "cannot verify hooks (not a usable git repository)"
      continue
    fi

    _remedy_dir="$(_git_hooks_target_dir "${_dir}" 2>/dev/null)" || _remedy_dir=""
    [[ -n "${_remedy_dir}" ]] || _remedy_dir="${_dir}"

    _rc=0
    _missing="$(_git_hooks_check_complete "${_dir}")" || _rc=$?
    if [[ ${_rc} -eq 2 ]]; then
      doctor_fail "${_name}" "no hooks directory — remedy: make -C ${_remedy_dir} install-hooks"
      continue
    fi
    if [[ ${_rc} -ne 0 ]]; then
      _remedies=""
      for _m in ${_missing}; do
        _r="$(_doctor_git_hook_remedy "${_dir}" "${_m}" "${_remedy_dir}")"
        # Distinct remedies only, in hook order: three hooks sharing one fix
        # name it once.
        _seen=0
        [[ "; ${_remedies}; " == *"; ${_r}; "* ]] && _seen=1
        [[ ${_seen} -eq 1 ]] || _remedies="${_remedies:+${_remedies}; }${_r}"
      done
      doctor_fail "${_name}" "missing ${_missing} — remedy: ${_remedies}"
      continue
    fi

    # Reachable only if the hooks directory vanishes between the check above
    # and this call; fail closed rather than skip the repo.
    if ! _hooks_dir="$(_git_hooks_dir "${_dir}")"; then
      doctor_fail "${_name}" "cannot verify hooks (hooks directory unreadable)"
      continue
    fi
    _faulty=0
    for _hook in "${_GIT_HOOKS_MANDATED[@]}"; do
      _hook_path="${_hooks_dir}/${_hook}"
      _rc=0
      _out="$(_git_hooks_identity "${_dir}" "${_hook}" "${_hook_path}")" || _rc=$?
      IFS=$'\t' read -r _word _reason _default _cand <<< "${_out}"
      if [[ ${_rc} -eq 2 ]]; then
        doctor_fail "${_name}" "cannot verify hooks (${_reason})"
        _faulty=1
        continue
      fi
      case "${_word}" in
        match|generated) ;;
        foreign)
          doctor_fail "${_name}" "${_hook} is not this repo's ${_hook} script — remedy: $(_doctor_git_hook_remedy "${_dir}" "${_hook}" "${_remedy_dir}")"
          _faulty=1 ;;
        stale)
          _branch="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
            git -C "${_dir}" symbolic-ref --short -q HEAD 2>/dev/null)" || _branch=""
          case "${_branch}" in
            master|main)
              doctor_fail "${_name}" "${_hook} is stale — remedy: $(_doctor_git_hook_remedy "${_dir}" "${_hook}" "${_remedy_dir}")" ;;
            *)
              doctor_warn "${_name}" "${_hook} differs from ${_branch:-detached HEAD} (expected off the default branch)" ;;
          esac
          _faulty=1 ;;
        worktree)
          _wt="$(_git_hooks_phys_path "${_hook_path}")" || _wt="${_hook_path}"
          doctor_warn "${_name}" "${_hook} runs from worktree ${_wt} — remedy: $(_doctor_git_hook_remedy "${_dir}" "${_hook}" "${_remedy_dir}")"
          _faulty=1 ;;
        generated-broken)
          doctor_fail "${_name}" "${_hook} is a pre-commit shim that cannot run here (${_reason}) — remedy: cd ${_dir} && pre-commit install"
          _faulty=1 ;;
        generated-unverified)
          doctor_warn "${_name}" "${_hook} pre-commit shim not verified (${_reason})"
          _faulty=1 ;;
        drift)
          _msg="${_hook} drifts: ${_reason} — remedy: inspect with git -C ${_dir} diff ${_default} -- ${_cand}, then return ${_dir} to a clean ${_default} once no session owns the change"
          _branch="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
            git -C "${_dir}" symbolic-ref --short -q HEAD 2>/dev/null)" || _branch=""
          case "${_branch}" in
            master|main) doctor_fail "${_name}" "${_msg}" ;;
            *) doctor_warn "${_name}" "${_msg}" ;;
          esac
          _faulty=1 ;;
        *)
          # Fail closed: an identity word this arm does not know is not a pass.
          doctor_fail "${_name}" "cannot verify hooks (unexpected identity '${_word}' for ${_hook})"
          _faulty=1 ;;
      esac
    done
    [[ ${_faulty} -eq 0 ]] && doctor_pass "${_name}: pre-commit pre-push commit-msg installed"
  done

  if [[ ${_found} -eq 0 ]]; then
    doctor_fail "git hooks" "no listed repo found under ${PERSONAL_GITREPOS} — check GITREPOS"
  fi
  return 0
}
_doctor_check_versions() {
  printf "\nVersions:\n"

  _doctor_check_one_version() {
    local _tool="$1" _pinned="$2" _cmd="$3" _regex="$4"
    # Capture the resolution from the guard rather than calling command -v
    # twice: the report has to name WHICH binary answered, not just what it
    # said. A version is not an identity when several are installed. Measured
    # on the claude box 2026-09-12 -- /usr/bin/python3 3.14.4, linuxbrew's
    # 3.14.7, and the pyenv shim 3.14.4, where a login+interactive shell
    # resolves the shim and a provision's PATH resolves linuxbrew's. The bare
    # figure sent someone hunting for a python no interactive shell there uses.
    # Declared separately from the assignment so the command substitution's
    # status is not masked (SC2155).
    local _resolved
    if ! _resolved=$(command -v "${_tool}" 2>/dev/null); then
      log_warn "${_tool}: not installed (skipping version check)"
      return
    fi
    local _raw _installed
    _raw=$(${_cmd} 2>&1)
    _installed=$(printf '%s' "${_raw}" | grep -oE "${_regex}" | head -1)
    if [[ -z "${_installed}" ]]; then
      log_warn "${_tool}: could not parse version from '${_raw}' (${_resolved})"
      return
    fi
    if [[ "${_installed}" == "${_pinned}"* ]]; then
      doctor_pass "${_tool} (${_installed}) — ${_resolved}"
    else
      # The path matters most here: a mismatch is exactly when the question is
      # "which one of them is doctor even looking at?"
      doctor_fail "${_tool}" "installed ${_installed} (${_resolved}), pinned ${_pinned}"
    fi
  }

  _doctor_check_one_version "go"      "${GO_VER}"     "go version"        "[0-9]+\.[0-9]+(\.[0-9]+)?"
  _doctor_check_one_version "python3" "${PYTHON_VER}" "python3 --version" "[0-9]+\.[0-9]+\.[0-9]+"
  _doctor_check_one_version "ruby"    "${RUBY_VER}"   "ruby --version"    "[0-9]+\.[0-9]+\.[0-9]+"
  _doctor_check_one_version "zsh"     "${ZSH_VER}"    "zsh --version"     "[0-9]+\.[0-9]+(\.[0-9]+)?"
}

# _doctor_check_aws_key_expiry
#
# Warns when the vendored AWS CLI signing key (keys/aws-cli-team.asc) is
# within 90 days of its own expiry (2027-07-01, per its embedded expiration
# field -- `gpg --show-keys --with-colons` field 7). Under the fail-closed
# EXPKEYSIG/EXPSIG reject arms in lib/developer.sh's _aws_verify_zip and
# _aws_verify_pkg, install_aws_tools/update_aws_cli start refusing every
# download on that date until someone refreshes the key -- this arm exists
# to give advance notice before that happens, not to detect it after.
#
# 90 days: refreshing this key means AWS publishing a new one, verifying its
# fingerprint out of band, updating AWSCLI_GPG_FPR in lib/constants.sh, and
# shipping that through review -- a slow process needs a long lead time.
#
# Gated on HAS_AWS -- MUST run first, before anything that could exit early
# for another reason. install_aws_tools/update_aws_cli are themselves
# HAS_AWS-gated no-ops on every machine that doesn't have the capability
# (config/profiles.sh: HAS_AWS is unset for e.g. mac_mini). Without this
# gate, a machine that correctly lacks the AWS CLI would warn on a key it
# will never use to verify anything -- an alert firing on correct state.
#
# Warn only, never fail: an approaching (or even lapsed) expiry is not
# itself a fault -- the actual failure, if the key is never refreshed, is
# _aws_verify_zip/_aws_verify_pkg rejecting the next real download, and
# that failure already propagates on its own (Task 5/6: install_aws_tools's
# real error propagation, degraded to a log_warn at its run_setup_or_developer
# call site).
_doctor_check_aws_key_expiry() {
  [[ -z "${HAS_AWS}" ]] && return 0

  printf "\nAWS CLI signing key:\n"

  # _AWS_KEY_PATH / _AWS_GPG_BIN: the same seams lib/developer.sh's
  # _aws_verify_zip reads, honoured only under bats (_bats_seam) for the same
  # reason -- an exported value must not steer the key or the binary in
  # production, while a test can still point this at a fixture key with a
  # controlled expiry, and at a gpg binary that isn't tests/mocks/gpg (which
  # prints nothing and would make every expiry unparseable).
  #
  # The default is DOTFILES_REPO_ROOT (lib/constants.sh), for the same reason
  # _aws_verify_zip reads it -- latent here, since run_doctor does not cd, but a
  # defect fixed in one of its two copies is not fixed.
  local _key _gpg
  _key="$(_bats_seam "${_AWS_KEY_PATH:-}" "${DOTFILES_REPO_ROOT}/keys/aws-cli-team.asc")"
  _gpg="$(_bats_seam "${_AWS_GPG_BIN:-}" gpg)"

  if [[ ! -f "${_key}" ]]; then
    doctor_warn "AWS CLI signing key" "vendored key not found at ${_key}"
    return 0
  fi

  if ! command -v "${_gpg}" >/dev/null 2>&1; then
    doctor_warn "AWS CLI signing key" "gpg not found; cannot check expiry"
    return 0
  fi

  local _expiry_epoch
  _expiry_epoch="$("${_gpg}" --show-keys --with-colons "${_key}" 2>/dev/null \
    | awk -F: '/^pub/{print $7; exit}')"

  if [[ -z "${_expiry_epoch}" ]] || ! [[ "${_expiry_epoch}" =~ ^[0-9]+$ ]]; then
    doctor_warn "AWS CLI signing key" "could not determine expiry from ${_key}"
    return 0
  fi

  local _today_epoch _diff_days
  _today_epoch=$(date +%s)
  _diff_days=$(( (_expiry_epoch - _today_epoch) / 86400 ))

  if [[ ${_diff_days} -le 90 ]]; then
    doctor_warn "AWS CLI signing key" "expires in ${_diff_days} days — refresh keys/aws-cli-team.asc before it lapses"
  else
    doctor_pass "AWS CLI signing key (expires in ${_diff_days} days)"
  fi
}

# Base URL for GitHub calls that carry a bearer token. _GITHUB_API lets a test
# aim real curl at a local listener; any other value could send the token
# off-host, so only the default or a 127.0.0.1 port is honoured.
_github_api_base() {
  local _default="https://api.github.com" _want="${_GITHUB_API:-}"
  if [[ -z "${_want}" || "${_want}" == "${_default}" ]]; then
    printf '%s\n' "${_default}"
  elif [[ "${_want}" =~ ^http://127\.0\.0\.1:[0123456789]{1,5}$ ]]; then
    printf '%s\n' "${_want}"
  else
    printf "_GITHUB_API=%s is not api.github.com or 127.0.0.1 -- ignoring it\n" "${_want}" >&2
    printf '%s\n' "${_default}"
  fi
}

# Prints the GitHub auth header for `curl -H @-`, so the token reaches curl on
# stdin instead of argv (argv is readable by every uid via /proc/<pid>/cmdline).
# A line break would inject a second header, and -H @- has no escape, so refuse.
# Callers must guard an empty token: it would send "Authorization: Bearer " (a 401, not anonymous).
_github_auth_header() {
  local _token="$1"
  case "${_token}" in
    *$'\n'* | *$'\r'*)
      printf "GitHub token contains a line break -- refusing to send it\n" >&2
      return 1
      ;;
  esac
  printf 'Authorization: Bearer %s\n' "${_token}"
}

# Print the live value of a sysctl proc file, or nothing and return 1. The
# shape is checked before any arithmetic: bash wraps a 20-digit value and reads
# 08 as invalid octal. Whitespace anywhere is dropped (procfs adds a newline).
# Shared by the step and the doctor so they cannot disagree on what is readable.
# Args: <path>
_sysctl_read_live() {
  local _path="${1}" _v
  [[ -r ${_path} ]] || return 1
  _v="$(<"${_path}")"
  _v="${_v//[[:space:]]/}"
  [[ ${_v} =~ ^(0|[1-9][0-9]{0,9})$ ]] || return 1
  ((_v > SYSCTL_INT_MAX)) && return 1
  printf '%s\n' "${_v}"
}

# Print the last value assigned to <key> in a sysctl conf file, or nothing.
# EVERY line assigning the key resets the value, so a
# valid value followed by `08`, `abc` or an empty right-hand side reads as
# unparseable (systemd-sysctl applies the last assignment and fails on it). A
# valid value is `0` or a non-zero-led integer no greater than SYSCTL_INT_MAX,
# the kernel's INT_MAX. Accepts the dotted and slash spellings, a leading `-`
# (ignore-errors prefix) and any whitespace around `=`. awk, not `read`: a tab
# is IFS whitespace and would collapse fields. The key is compared as an exact
# string against its dotted and slash spellings, never as a regex.
# Args: <conf> <key>
_sysctl_conf_value() {
  # Length/leading-zero checks are in code, not the regex: older awks lack
  # interval braces. After sub() the field is a string, so the cap is compared
  # as `line + 0`; a bare `line <= max` compares strings and rejects 4096.
  awk -v max="${SYSCTL_INT_MAX}" -v dot="${2}" -v slash="${2//./\/}" '
    {
      line = $0
      sub(/^[ \t]*-?/, "", line)
      k = line
      if (line ~ /=/) sub(/[ \t]*=.*$/, "", k)
      if (line ~ /=/ && (k == dot || k == slash)) {
        sub(/^[^=]*=[ \t]*/, "", line)
        sub(/[ \t]*$/, "", line)
        if (line ~ /^(0|[1-9][0-9]*)$/ && length(line) <= 10 && line + 0 <= max) val = line
        else val = ""
      }
    }
    END { if (val != "") print val }
  ' "$1"
}

# Exit 0 when the conf holds any byte outside 0x20-0x7E, tab or newline, or
# when it cannot be read (fail closed: unknown is refused).
# Why: systemd-sysctl ends a line at CR and NUL where awk does not, so such a
# byte can hide a key that the whole-file tee would delete. tr|wc rather than
# awk or $(...) of raw bytes: awks differ on NUL, and command substitution
# drops NUL. tr's own status is carried out because the pipe returns wc's.
# Args: <conf>
_sysctl_conf_has_nontext() {
  local _out _n _rc
  _out="$(LC_ALL=C tr -d '[:print:]\t\n' < "${1}" | wc -c; printf ' %s' "${PIPESTATUS[0]}")"
  # BSD wc left-pads its count, so split on wc's newline and strip blanks.
  _n="${_out%%$'\n'*}"
  _n="${_n//[[:space:]]/}"
  _rc="${_out##* }"
  [[ ${_rc} == 0 && ${_n} =~ ^[0-9]+$ ]] || return 0
  ((_n > 0))
}

# Exit 0 when the conf holds anything besides blank lines, comments (# or ;)
# and assignments of <key> (optional leading -). Why: both the
# step and the doctor remedy rewrite the whole file with tee, which would
# silently delete such a line. Default-deny: a line without "=" (a sysctl.d
# "-key" exclusion, a bare key, garbage) is not ours either, so it counts.
# Args: <conf> <key>
_sysctl_conf_has_other_keys() {
  awk -v dot="${2}" -v slash="${2//./\/}" '
    {
      line = $0
      sub(/^[ \t]+/, "", line)
      if (line == "" || line ~ /^[#;]/) next
      sub(/^-/, "", line)
      key = line
      if (line ~ /=/) {
        sub(/[ \t]*=.*$/, "", key)
        if (key == dot || key == slash) next
      }
      found = 1
    }
    END { exit found ? 0 : 1 }
  ' "$1"
}

# Seams mirror _install_ubuntu_inotify.
_doctor_check_inotify_limits() {
  local _conf="${_SYSCTL_CONF:-${INOTIFY_SYSCTL_CONF}}"
  local _proc="${_INOTIFY_PROC:-${INOTIFY_PROC}}"
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}"
  [[ -n ${LINUX} && -n ${HAS_DOCKER} && -d ${_rundir} ]] || return 0

  printf "\ninotify instances:\n"
  _doctor_sysctl_floor inotify fs.inotify.max_user_instances "${INOTIFY_MAX_USER_INSTANCES}" "${_conf}" "${_proc}"
}

# Gated like _doctor_check_inotify_limits; one conf per key, each with its own
# seam pair (conf, proc).
_doctor_check_kernel_keys() {
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}"
  [[ -n ${LINUX} && -n ${HAS_DOCKER} && -d ${_rundir} ]] || return 0

  printf "\nkernel keys:\n"
  _doctor_sysctl_floor kernel-keys kernel.keys.maxkeys "${KEYS_MAXKEYS}" "${_KEYS_MAXKEYS_CONF:-${KEYS_MAXKEYS_CONF}}" "${_KEYS_MAXKEYS_PROC:-${KEYS_MAXKEYS_PROC}}"
  _doctor_sysctl_floor kernel-keys kernel.keys.maxbytes "${KEYS_MAXBYTES}" "${_KEYS_MAXBYTES_CONF:-${KEYS_MAXBYTES_CONF}}" "${_KEYS_MAXBYTES_PROC:-${KEYS_MAXBYTES_PROC}}"
}

# Gated like _install_ubuntu_perf: seams and skips mirror the step.
_doctor_check_perf_paranoid() {
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}"
  local _conf="${_PERF_CONF:-${PERF_SYSCTL_CONF}}" _proc="${_PERF_PROC:-${PERF_EVENT_PARANOID_PROC}}"
  [[ -n ${LINUX} && -n ${HAS_DEVTOOLS} && -d ${_rundir} && -e ${_proc} ]] || return 0

  printf "\nperf events:\n"
  _doctor_sysctl_ceiling perf kernel.perf_event_paranoid "${PERF_EVENT_PARANOID_MAX}" "${_conf}" "${_proc}"
}

# Warns when Rex's user server runs a binary dpkg has since replaced. Gated like
# _install_ubuntu_rex (Linux, HAS_DEVTOOLS) and silent unless rex is installed.
# _rex_server_stale lives in lib/rex_restart.sh; skip if it is not loaded.
# Never restarts anything. Seam (bats only): _REX_BIN.
_doctor_check_rex_server() {
  local _rex _stale=0
  [[ -n ${LINUX} && -n ${HAS_DEVTOOLS} ]] || return 0
  declare -F _rex_server_stale > /dev/null || return 0
  _rex="$(_bats_seam "${_REX_BIN:-}" rex)"
  command -v "${_rex}" > /dev/null 2>&1 || return 0

  printf "\nrex server:\n"
  _rex_server_stale || _stale=$?
  if [[ ${_stale} -eq 0 ]]; then
    local _w
    _w="$(_rex_server_stale_warning)"
    doctor_warn "rex" "${_w#rex: }"
  elif _rr_unit_changed; then
    doctor_warn "rex" "the unit file of rex.service changed after it started; run rex-restart from a terminal to apply it"
  elif [[ ${_stale} -eq 1 ]]; then
    doctor_pass "rex server runs the installed binary"
  elif _rr_service_active; then
    doctor_warn "rex" "cannot read which binary rex.service runs"
  else
    doctor_pass "no rex server is running"
  fi
}

# Doctor check for one sysctl floor persisted in its own conf. The remedies
# touch only this one key (sysctl -w, never -p, which would apply every key in
# a kept conf).
# Args: <label> <key> <floor> <conf> <proc>
_doctor_sysctl_floor() {
  local _label="${1}" _key="${2}" _floor="${3}" _conf="${4}" _proc="${5}"
  local _live _val=""
  _live="$(_sysctl_read_live "${_proc}")" || {
    doctor_fail "${_label}" "cannot read ${_proc}"
    return 0
  }
  # Classify the conf as the install step does: an existing conf it
  # will not touch is never answered with a tee that would overwrite it.
  if [[ -e ${_conf} ]]; then
    if [[ ! -r ${_conf} ]]; then
      doctor_fail "${_label}" "${_conf} exists but is unreadable; fix by hand"
      return 0
    fi
    if _sysctl_conf_has_nontext "${_conf}"; then
      doctor_fail "${_label}" "${_conf} holds non-text bytes (control or non-ASCII, e.g. CR, NUL); fix by hand"
      return 0
    fi
    if _sysctl_conf_has_other_keys "${_conf}" "${_key}"; then
      doctor_fail "${_label}" "${_conf} holds other keys; fix by hand"
      return 0
    fi
    _val="$(_sysctl_conf_value "${_conf}" "${_key}")"
    if [[ ! ${_val} =~ ^[0-9]+$ ]]; then
      doctor_fail "${_label}" "${_conf} exists but is unparseable; fix by hand"
      return 0
    fi
  fi
  # The step persists the higher of the live value and the floor, so the
  # remedy does the same rather than lowering a live value that is above it.
  local _target="${_live}" _tee _sysctl=""
  ((_target < _floor)) && _target="${_floor}"
  # The live-apply half only matters while the live value is under the floor.
  ((_live < _floor)) && _sysctl=" && sudo sysctl -w ${_key}=${_floor}"
  _tee="printf '${_key} = ${_target}\\n' | sudo tee '${_conf}'"
  # First match wins; below-floor is checked before below-live so a conf under
  # the floor is reported as the failure it is, not as the softer warning.
  if [[ -z ${_val} ]]; then
    doctor_fail "${_label}" "${_conf} missing; next boot: kernel default; fix:"
    printf '    %s\n' "${_tee}${_sysctl}"
    return 0
  fi
  if ((_val < _floor)); then
    doctor_fail "${_label}" "${_conf} value ${_val} below ${_floor}; next boot: ${_val}; fix:"
    printf '    %s\n' "${_tee}${_sysctl}"
    return 0
  fi
  if ((_val < _live)); then
    doctor_warn "${_label}" "${_conf} value ${_val} below live ${_live}; a reboot may drop it; fix:"
    printf '    %s\n' "${_tee}"
    return 0
  fi
  if ((_live < _floor)); then
    doctor_fail "${_label}" "live value ${_live} below ${_floor}; fix:"
    printf '    sudo sysctl -w %s=%s\n' "${_key}" "${_val}"
    return 0
  fi
  doctor_pass "${_label} ${_key##*.} ${_live}"
}

# Doctor check for one sysctl ceiling persisted in its own conf. Mirrors
# _doctor_sysctl_floor's conf classification; a conf the step keeps (a value
# at or below the ceiling) is never answered with a tee that would overwrite
# it. Remedies touch only this one key (sysctl -w, never -p).
# Args: <label> <key> <ceiling> <conf> <proc>
_doctor_sysctl_ceiling() {
  local _label="${1}" _key="${2}" _ceiling="${3}" _conf="${4}" _proc="${5}"
  local _live _val=""
  _live="$(_sysctl_read_live "${_proc}")" || {
    doctor_fail "${_label}" "live value in ${_proc} unreadable or below 0"
    return 0
  }
  if [[ -e ${_conf} ]]; then
    if [[ ! -r ${_conf} ]]; then
      doctor_fail "${_label}" "${_conf} exists but is unreadable; fix by hand"
      return 0
    fi
    if _sysctl_conf_has_nontext "${_conf}"; then
      doctor_fail "${_label}" "${_conf} holds non-text bytes (control or non-ASCII, e.g. CR, NUL); fix by hand"
      return 0
    fi
    if _sysctl_conf_has_other_keys "${_conf}" "${_key}"; then
      doctor_fail "${_label}" "${_conf} holds other keys; fix by hand"
      return 0
    fi
    _val="$(_sysctl_conf_value "${_conf}" "${_key}")"
    if [[ ! ${_val} =~ ^[0-9]+$ ]]; then
      doctor_fail "${_label}" "${_conf} exists but is unparseable; fix by hand"
      return 0
    fi
  fi
  local _tee _sysctl=""
  # The live-apply half only matters while the live value is above the ceiling.
  ((_live > _ceiling)) && _sysctl=" && sudo sysctl -w ${_key}=${_ceiling}"
  _tee="printf '${_key} = ${_ceiling}\\n' | sudo tee '${_conf}'"
  # First match wins: a conf above the ceiling is the failure, so it comes
  # before the live checks.
  if [[ -z ${_val} ]]; then
    doctor_fail "${_label}" "${_conf} missing; next boot: kernel default; fix:"
    printf '    %s\n' "${_tee}${_sysctl}"
    return 0
  fi
  if ((_val > _ceiling)); then
    doctor_fail "${_label}" "${_conf} value ${_val} above ${_ceiling}; next boot: ${_val}; fix:"
    printf '    %s\n' "${_tee}${_sysctl}"
    return 0
  fi
  if ((_live > _ceiling)); then
    doctor_fail "${_label}" "live value ${_live} above ${_ceiling}; fix:"
    printf '    sudo sysctl -w %s=%s\n' "${_key}" "${_ceiling}"
    return 0
  fi
  if ((_val < _ceiling)); then
    doctor_warn "${_label}" "${_conf} value ${_val} below ${_ceiling}; set outside dotfiles"
    return 0
  fi
  if ((_live < _ceiling)); then
    doctor_warn "${_label}" "live value ${_live} below ${_ceiling}; next boot: ${_val}; fix:"
    printf '    sudo sysctl -w %s=%s\n' "${_key}" "${_ceiling}"
    return 0
  fi
  doctor_pass "${_label} ${_key##*.} ${_live}"
}

_doctor_check_conffile_dist() {
  # Why this exists: apt/dpkg installs here answer conffile prompts unattended
  # (confold keeps the operator's file), which removed the prompt that used to
  # surface the packaged version. The package's copy lands beside the live file
  # as *.dpkg-dist (or *.ucf-dist for ucf-managed files), and this check keeps
  # reporting it on every doctor run until someone merges and deletes it.
  # No timestamp test: dpkg preserves the archive mtime on .dpkg-dist, so age
  # says nothing about when it was written. Run unprivileged, find skips
  # root-only directories under /etc (7 on claude, none holding conffiles).
  # *.dpkg-new / *.ucf-new are deliberately not matched: they mean an
  # interrupted install, which needs a different remedy. Reports only; never
  # moves or deletes, and never fails (the file is the operator's to decide).
  # Spec: docs/superpowers/specs/2026-10-03-apt-conffile-noninteractive-design.md
  [[ -n ${LINUX} ]] || return 0
  printf "\nKept conffile copies:\n"
  local _root="${_OVERRIDE_CONFFILE_DIST_ROOT:-/etc}" _f _live _n=0
  if [[ ! -d "${_root}" || ! -r "${_root}" ]]; then
    doctor_warn "${_root}" "not a readable directory; cannot scan for .dpkg-dist/.ucf-dist"
    return 0
  fi
  while IFS= read -r -d '' _f; do
    _n=$(( _n + 1 ))
    # Strip exactly one known suffix, so foo.conf.dpkg-dist -> foo.conf.
    case "${_f}" in
      *.dpkg-dist) _live="${_f%.dpkg-dist}" ;;
      *) _live="${_f%.ucf-dist}" ;;
    esac
    doctor_warn "${_f}" "package copy kept beside your file; diff it against ${_live}, merge, then delete it (empty diff: just delete)"
  done < <(find "${_root}" \( -name '*.dpkg-dist' -o -name '*.ucf-dist' \) -print0 2>/dev/null)
  [[ ${_n} -gt 0 ]] || doctor_pass "no .dpkg-dist or .ucf-dist under ${_root}"
}

# _dpkg_missing_conffiles <pkg> -- prints each conffile dpkg lists for <pkg>
# that is absent on disk, one per line; prints nothing when the package is not
# installed or every conffile is there. An "obsolete" conffile is skipped (the
# package no longer ships it), and a dangling symlink counts as present.
# Shared by _doctor_check_dpkg_state and _install_ubuntu_powershell's guard so
# the two cannot disagree about what "intact" means.
# Seams: _DPKG_QUERY_BIN (default dpkg-query); _DPKG_CONFFILE_ROOT, a prefix for
# the existence test (default empty, the real filesystem).
_dpkg_missing_conffiles() {
  local _pkg="$1" _list _path _sum _flag
  _list="$("${_DPKG_QUERY_BIN:-dpkg-query}" -W -f="\${Conffiles}\n" "${_pkg}" 2>/dev/null)" || return 0
  while read -r _path _sum _flag; do
    [[ -n "${_path}" && "${_flag}" != obsolete ]] || continue
    [[ -e "${_DPKG_CONFFILE_ROOT:-}${_path}" || -L "${_DPKG_CONFFILE_ROOT:-}${_path}" ]] \
      || printf '%s\n' "${_path}"
  done <<< "${_list}"
}

# Why this exists: a package left unpacked but not configured (an earlier
# conffile prompt hit EOF) makes every later apt transaction fail, and
# packages-microsoft-prod with its keyring or source deleted makes every apt
# update fail. Neither repairs itself: `apt-get install --reinstall` of the
# Microsoft package exits 0 and restores nothing (its only source is the one
# whose key is gone; measured in an ubuntu:26.04 container, 2026-11-08), and
# the setup install path used to skip once pwsh ran. Reports only; the
# remedies are printed for the operator, never run.
# Spec: docs/superpowers/specs/2026-10-03-apt-conffile-noninteractive-design.md (R19)
_doctor_check_dpkg_state() {
  [[ -n ${LINUX} ]] || return 0
  printf "\ndpkg package state:\n"
  local _status _abbrev _pkg _stuck=() _missing _failed=0
  if ! _status="$("${_DPKG_QUERY_BIN:-dpkg-query}" -W -f="\${db:Status-Abbrev}\t\${Package}\n" 2>/dev/null)"; then
    doctor_warn "dpkg-query" "cannot list package states"
    return 0
  fi
  # Status-Abbrev is want, state, error flag. Half-installed, unpacked,
  # half-configured and trigger-waiting states, and the reinstall-required
  # flag, are the ones `dpkg --audit` reports.
  while IFS=$'\t' read -r _abbrev _pkg; do
    case "${_abbrev:1:2}" in
      [UFHWt]? | ?R) _stuck+=("${_pkg}") ;;
    esac
  done <<< "${_status}"
  if ((${#_stuck[@]} > 0)); then
    doctor_fail "dpkg" "not fully configured: ${_stuck[*]}; finish them with:"
    # The command is a %s argument, not printf's format: tests/scripts/dpkg_sudo_frontend.bats
    # scans text for sudo dpkg calls, and a trailing \n' would glue onto --force-confold.
    printf '    %s\n' 'sudo DEBIAN_FRONTEND=noninteractive dpkg --configure -a --force-confdef --force-confold'
    _failed=1
  fi
  _missing="$(_dpkg_missing_conffiles packages-microsoft-prod)"
  if [[ -n "${_missing}" ]]; then
    doctor_fail "packages-microsoft-prod" "installed but missing ${_missing//$'\n'/, }; apt update fails on its source. Re-run the verified install (reinstalls with --force-confmiss):"
    printf '    ./setup_env.sh -t developer\n'
    _failed=1
  fi
  ((_failed)) || doctor_pass "every package configured; packages-microsoft-prod conffiles present or not installed"
}

# Spec: docs/superpowers/specs/2026-11-09-nvidia-reboot-check-design.md. Reports
# only; the CDI remedy is printed for the operator, never run. The PASS is
# deferred until every state line is read, so it never claims a CDI state that
# a later line contradicts.
_doctor_check_nvidia_driver() {
  local _state _kind _a _b _ver="" _cdi_seen=0 _cdi_failed=0
  _state="$(_nvidia_driver_state)"
  [[ -n "${_state}" ]] || return 0
  printf "\nNVIDIA driver:\n"
  while IFS=' ' read -r _kind _a _b; do
    case "${_kind}" in
      mismatch)
        doctor_fail "nvidia module" "loaded ${_a} but userspace ${_b} installed; nvidia-smi, GPU containers and the CDI refresh fail until a reboot; reboot to fix"
        ;;
      not-loaded)
        doctor_warn "nvidia module not loaded (userspace ${_a} installed)" "reboot if the driver was just installed, otherwise check dkms status"
        ;;
      ok)
        _ver="${_a}"
        ;;
      cdi-failed)
        doctor_fail "${_a}" "unit failed"
        _cdi_seen=1
        _cdi_failed=1
        ;;
      cdi-unknown)
        doctor_warn "${_a}" "cannot read state"
        _cdi_seen=1
        ;;
      *) ;;
    esac
  done <<<"${_state}"
  if [[ ${_cdi_failed} -eq 1 ]]; then
    printf '    sudo systemctl reset-failed nvidia-cdi-refresh.path nvidia-cdi-refresh.service && sudo systemctl start nvidia-cdi-refresh.path\n'
  fi
  [[ -n "${_ver}" ]] || return 0
  if [[ ${_cdi_seen} -eq 0 ]]; then
    doctor_pass "nvidia module ${_ver} matches userspace; CDI refresh not failed"
  else
    doctor_pass "nvidia module ${_ver} matches userspace"
  fi
}

# Spec: docs/superpowers/specs/2026-10-12-flatpak-update-design.md. Reports
# only; the remedies are printed for the operator, never run.
_doctor_check_flatpak_gl() {
  [[ -n ${LINUX} ]] || return 0
  _flatpak_available || return 0
  local _loaded _refs _apps_rc _ref _ver _warned=0
  _loaded="$(_nvidia_loaded_version)" || return 0
  _apps_rc=0
  _flatpak_has_apps || _apps_rc=$?
  [[ ${_apps_rc} -ne 1 ]] || return 0
  printf "\nFlatpak NVIDIA GL:\n"
  if [[ ${_apps_rc} -eq 2 ]] || ! _refs="$(_flatpak_nvidia_gl_refs)"; then
    doctor_warn "flatpak" "cannot list flatpak runtimes or apps"
    return 0
  fi
  # GL32 is deliberately not required (spec section 3: a host can run only 64-bit flatpaks).
  if ! grep -q "^org\.freedesktop\.Platform\.GL\.nvidia-${_loaded}/" <<<"${_refs}"; then
    doctor_warn "GL.nvidia-${_loaded}" "no GL.nvidia-${_loaded} for loaded driver ${_loaded//-/.}; if the command below already ran since the reboot, Flathub does not publish it yet and nothing local fixes it. Fetch it with:"
    printf '    sudo flatpak update -y --noninteractive --system\n'
    _warned=1
  fi
  while IFS= read -r _ref; do
    [[ -n "${_ref}" ]] || continue
    _ver="${_ref%%/*}"
    _ver="${_ver##*.nvidia-}"
    [[ "${_ver}" != "${_loaded}" ]] || continue
    doctor_warn "${_ref}" "stale (driver ${_ver//-/.} not loaded); remove with:"
    printf '    sudo flatpak uninstall -y --noninteractive --system %s\n' "${_ref}"
    _warned=1
  done <<<"${_refs}"
  [[ ${_warned} -eq 1 ]] || doctor_pass "GL.nvidia-${_loaded} installed; no stale NVIDIA GL refs"
}

_doctor_check_gnu_coreutils() {
  # 26.04 ships uutils, whose `sort -u` collates py.test and pytest as equal and
  # drops one, leaving pyenv with no pytest shim. Earlier Ubuntu and macOS ship
  # GNU already, so there is nothing here to check on them. Measured 2026-09-15
  # against uutils coreutils on Ubuntu 26.04.
  [[ -n ${RESOLUTE} ]] || return 0
  printf "\nGNU coreutils:\n"
  # The PROVIDER, not the directory. A gnubin directory can exist while PATH
  # still resolves uutils -- the directory is read below, but only to choose
  # which non-GNU message applies. It never decides pass/fail on its own.
  local _ver
  _ver="$(sort --version 2>/dev/null | head -1)"
  # Same seam 6_path.zsh uses to locate the formula.
  local _gnubin_linux="${_OVERRIDE_GNUBIN_LINUX:-/home/linuxbrew/.linuxbrew/opt/coreutils/libexec/gnubin}"
  if [[ -z "${_ver}" ]]; then
    # Empty is reachable from three states -- sort absent from PATH, sort
    # rejecting --version, sort not executable -- and none of them means
    # "not GNU". Asserting a provider verdict here would claim a probe that
    # never ran.
    doctor_fail "sort" "--version produced no output — could not determine the provider (is sort on PATH and executable?); run: setup_env.sh -t setup"
  elif [[ "${_ver}" == *"(GNU coreutils)"* ]]; then
    # The literal parenthesized form, not a bare *GNU* match: version_etc
    # emits the package name untranslated, so this is locale-safe, and it
    # closes off a future non-GNU banner that merely mentions GNU.
    doctor_pass "sort is GNU (${_ver})"
  elif [[ -d "${_gnubin_linux}" && ":${PATH}:" != *":${_gnubin_linux}:"* ]]; then
    # The directory existing is NOT enough -- that is also true for an
    # interactive shell whose prepend has regressed (block deleted, opt
    # path renamed, a shadowing PATH entry). Only when this shell's own
    # PATH lacks the directory is the cause "wrong actor" rather than "the
    # fix stopped working" -- `-t doctor` is one of two `-t` workflows that
    # bypass the brew prereq (`check-versions` is the other; `--brew-install`
    # is a third bypass, but a flag rather than a workflow), so it is
    # reachable over ssh/cron/launchd,
    # where the prepend never ran. Not an unhealthy machine, so warn rather
    # than fail: a FAIL here would carry the `setup_env.sh -t setup` remedy,
    # which does nothing for an actor that was never going to source
    # 6_path.zsh. State what was observed, not what it's inferred to mean.
    doctor_warn "sort" "not GNU on this shell's PATH (${_ver}); ${_gnubin_linux} exists but is not on this shell's PATH"
  else
    doctor_fail "sort" "not GNU (${_ver}) — pyenv will drop the pytest shim; run: setup_env.sh -t setup"
  fi
}

# Formats "<name>, <name>, … <M> more" for a doctor WARN: at most 10 names,
# then the remainder as a count (spec 2026-10-20-doctor-brew-links-design.md,
# Verdicts). Args are the names; prints the text that goes inside the
# parentheses.
_doctor_brew_links_names() {
  local _max=10 _shown="" _i
  for (( _i = 1; _i <= $# && _i <= _max; _i++ )); do
    _shown+="${_shown:+, }${!_i}"
  done
  if [[ $# -gt ${_max} ]]; then
    _shown+=", … $(( $# - _max )) more"
  fi
  printf '%s' "${_shown}"
}

# _doctor_check_ggshield judges whether ggshield resolves and holds a working
# key. It resolves ggshield itself (GGSHIELD_BIN, PATH, then the same fallback
# list as scripts/pre-commit-hook.sh; a test pins the two lists equal) and runs
# `ggshield quota`, which exits 0 only for an accepted key (`api-status` exits 0
# for a rejected one). Both streams are discarded so no key can reach the report.
_doctor_check_ggshield() {
  printf "\nggshield:\n"
  local _gg="" _timeout_bin _rc=0 _limit="${_DOCTOR_PROBE_TIMEOUT:-10}"
  if [[ -n "${GGSHIELD_BIN:-}" ]]; then
    if [[ ! -f "${GGSHIELD_BIN}" || ! -x "${GGSHIELD_BIN}" ]]; then
      doctor_fail "ggshield" "GGSHIELD_BIN=${GGSHIELD_BIN} is not executable"
      return 0
    fi
    _gg="${GGSHIELD_BIN}"
  else
    _gg="$(_doctor_resolve_executable ggshield "${GGSHIELD_FALLBACK_PATHS:-/opt/homebrew/bin/ggshield /usr/local/bin/ggshield /home/linuxbrew/.linuxbrew/bin/ggshield}")"
  fi

  if [[ -z "${_gg}" ]]; then
    doctor_fail "ggshield" "not installed — the pre-commit secret scan cannot run — remedy: brew install ggshield"
    return 0
  fi

  _timeout_bin="$(_doctor_resolve_timeout)"
  if [[ -z "${_timeout_bin}" ]]; then
    doctor_warn "${_gg}" "found; API key not verified (no timeout binary)"
    return 0
  fi
  # cd / so the probe never reads a repo-local .gitguardian.yaml.
  ( cd / && "${_timeout_bin}" "${_limit}" "${_gg}" quota </dev/null >/dev/null 2>&1 ) || _rc=$?
  case "${_rc}" in
    0)
      if [[ -n "${GITGUARDIAN_API_KEY:-}" ]]; then
        doctor_pass "${_gg}: authenticated (key from GITGUARDIAN_API_KEY in this shell)"
      else
        doctor_pass "${_gg}: authenticated"
      fi
      ;;
    3) doctor_fail "${_gg}" "no API key — remedy: ggshield auth login" ;;
    1 | 4) doctor_warn "${_gg}" "could not reach GitGuardian (rc ${_rc})" ;;
    124) doctor_warn "${_gg}" "could not verify the API key: no answer in ${_limit}s" ;;
    *) doctor_fail "${_gg}" "API key rejected or check failed (rc ${_rc}) — remedy: ggshield auth login" ;;
  esac
  return 0
}

# _doctor_check_gitguardian_config warns when a .gitguardian config sits where
# ggshield reads it: ggshield loads ignore rules from `.gitguardian`,
# `.gitguardian.yml` or `.gitguardian.yaml` in the repo root's working tree
# (tracked or not) and in $HOME, so one such file can silence the pre-commit
# secret scan unreported. Checks HOME and each HOOK_EXPECTED_REPOS repo cloned
# under PERSONAL_GITREPOS. Read-only: it never opens a file, only tests existence.
_doctor_check_gitguardian_config() {
  printf "\nGitGuardian config:\n"
  local -a _dirs=("${HOME}")
  local _name _dir _file _found=0
  if [[ -n "${HOOK_EXPECTED_REPOS+x}" ]]; then
    for _name in "${HOOK_EXPECTED_REPOS[@]}"; do
      [[ -d "${PERSONAL_GITREPOS}/${_name}" ]] && _dirs+=("${PERSONAL_GITREPOS}/${_name}")
    done
  fi
  for _dir in "${_dirs[@]}"; do
    for _file in .gitguardian .gitguardian.yml .gitguardian.yaml; do
      # -L as well as -e: ggshield's own exists() check skips a dangling
      # link, but a name that is present (even dangling) is worth a look.
      if [[ -e "${_dir}/${_file}" || -L "${_dir}/${_file}" ]]; then
        doctor_warn "gitguardian config" "${_dir}/${_file} sets ggshield ignore rules for every scan there — remedy: review it, and remove it unless it is deliberate"
        _found=1
      fi
    done
  done
  if [[ ${_found} -eq 0 ]]; then
    # doctor_pass prints only its first argument, so one string.
    doctor_pass "gitguardian config: no .gitguardian config in ${HOME} or the listed repos"
  fi
  return 0
}

# Prints the `timeout` to bound a doctor probe with: the one on PATH, else
# Homebrew's gtimeout (macOS ships no `timeout`). Prints nothing when none
# resolves; each caller decides what to do then (some run unbounded, some warn).
_doctor_resolve_timeout() {
  _doctor_resolve_executable timeout "${_TIMEOUT_FALLBACK_PATHS:-/opt/homebrew/bin/gtimeout /usr/local/bin/gtimeout}"
}

# Prints the first usable <cmd>: `command -v` (absolute and executable only, so
# a function or alias name is rejected), then each executable entry of the
# space-separated <fallbacks>. Prints nothing when none resolves.
_doctor_resolve_executable() {
  local _found _cand
  local -a _cands
  _found="$(command -v "$1" 2>/dev/null)"
  if [[ "${_found}" == /* && -x "${_found}" ]]; then
    printf '%s' "${_found}"
    return 0
  fi
  read -ra _cands <<< "$2"
  for _cand in "${_cands[@]}"; do
    if [[ -x "${_cand}" ]]; then
      printf '%s' "${_cand}"
      return 0
    fi
  done
  return 0
}

# Parses `brew doctor` output ($1) into the caller's _broken and _kegs arrays
# and _first, _first_warn and _last scalars (bash dynamic scoping; the caller
# declares them). `==>` and `✔` lines are progress, skipped everywhere. The keg
# list is anchored on the "Run `brew link` on these:" line, not the header,
# because two explanation lines sit between them.
_doctor_brew_links_parse() {
  local _line _entry _state=""   # "", broken, kegwait or kegs
  while IFS= read -r _line; do
    case "${_line}" in
      "==>"* | "✔"*) continue ;;
    esac
    if [[ -n "${_line}" ]]; then
      _last="${_line}"
      [[ -n "${_first}" ]] || _first="${_line}"
      if [[ -z "${_first_warn}" && ( "${_line}" == "Warning:"* || "${_line}" == "Error:"* ) ]]; then
        _first_warn="${_line}"
      fi
    fi
    case "${_state}" in
      broken | kegs)
        _entry="${_line#"${_line%%[![:space:]]*}"}"
        if [[ "${_line}" == " "* && -n "${_entry}" ]]; then
          if [[ "${_state}" == broken ]]; then
            _broken+=("${_entry}")
          else
            _kegs+=("${_entry}")
          fi
          continue
        fi
        _state=""
        ;;
      kegwait)
        if [[ "${_line}" == *"Run \`brew link\` on these:"* ]]; then
          _state=kegs
        fi
        continue
        ;;
    esac
    case "${_line}" in
      *"Broken symlinks were found"*) _state=broken ;;
      *"You have unlinked kegs in your Cellar"*) _state=kegwait ;;
    esac
  done <<< "$1"
}

# Reports dangling Homebrew links and unlinked kegs by running Homebrew's own
# two named `brew doctor` checks. WARN only, never FAIL: both findings clear
# with one command and are prefix housekeeping, not a broken machine.
# Spec: docs/superpowers/specs/2026-10-20-doctor-brew-links-design.md
_doctor_check_brew_links() {
  printf "\nHomebrew links:\n"

  # Brew: the operator's override, then PATH, then fixed prefixes. `-t doctor`
  # bypasses the brew prereq and can run over ssh, cron or launchd, where
  # linuxbrew's PATH entry (interactive zsh only) is absent.
  local _brew=""
  if [[ -n "${_BREW_BIN:-}" ]]; then
    # An override the operator named is never silently replaced by another brew.
    if [[ ! -x "${_BREW_BIN}" ]]; then
      doctor_warn "brew links" "_BREW_BIN is set but not executable: ${_BREW_BIN}"
      return 0
    fi
    _brew="${_BREW_BIN}"
  else
    _brew="$(_doctor_resolve_executable brew "${_BREW_FALLBACK_PATHS:-/opt/homebrew/bin/brew /usr/local/bin/brew /home/linuxbrew/.linuxbrew/bin/brew}")"
  fi
  if [[ -z "${_brew}" ]]; then
    printf "  brew not found — skipped\n"
    return 0
  fi

  # macOS has no `timeout`, only Homebrew's gtimeout, so without the fallback
  # the bound would be missing in exactly the contexts the brew fallbacks
  # exist for. None found: the probe runs unbounded, the same accepted degrade
  # as _doctor_check_dev_tools.
  local _timeout_bin _bound="${_DOCTOR_BREW_TIMEOUT:-60}"
  _timeout_bin="$(_doctor_resolve_timeout)"

  # `local` is declared apart from the assignment: `local _out="$(…)"` would
  # replace the command's status with local's own and _rc would read 0.
  # --quiet drops the maintainers' preamble; the verdict comes from the rc.
  local _out _rc
  if [[ -n "${_timeout_bin}" ]]; then
    _out="$(HOMEBREW_NO_AUTO_UPDATE=1 "${_timeout_bin}" "${_bound}" "${_brew}" doctor --quiet \
      check_for_broken_symlinks check_for_unlinked_but_not_keg_only </dev/null 2>&1)"
  else
    _out="$(HOMEBREW_NO_AUTO_UPDATE=1 "${_brew}" doctor --quiet \
      check_for_broken_symlinks check_for_unlinked_but_not_keg_only </dev/null 2>&1)"
  fi
  _rc=$?

  if [[ ${_rc} -eq 0 ]]; then
    doctor_pass "brew links"
    return 0
  fi

  local _first="" _first_warn="" _last=""
  local -a _broken=() _kegs=()
  _doctor_brew_links_parse "${_out}"

  if [[ ${_rc} -eq 1 && ( ${#_broken[@]} -gt 0 || ${#_kegs[@]} -gt 0 ) ]]; then
    if [[ ${#_broken[@]} -gt 0 ]]; then
      doctor_warn "brew links" "broken symlinks: ${#_broken[@]} ($(_doctor_brew_links_names "${_broken[@]}")) — run: brew cleanup --prune-prefix"
    fi
    if [[ ${#_kegs[@]} -gt 0 ]]; then
      # One paste: brew link takes every keg, not just the ones shown.
      doctor_warn "brew links" "unlinked kegs: ${#_kegs[@]} ($(_doctor_brew_links_names "${_kegs[@]}")) — run: brew link ${_kegs[*]}"
    fi
  elif [[ ${_rc} -eq 1 ]]; then
    # Unrecognised output fails closed: warn, never pass.
    _first="${_first_warn:-${_first}}"
    doctor_warn "brew links" "brew doctor rc 1${_first:+: ${_first}}"
  elif [[ ${_rc} -eq 124 && -n "${_timeout_bin}" ]]; then
    doctor_warn "brew links" "brew doctor did not finish in ${_bound}s"
  else
    doctor_warn "brew links" "brew doctor rc ${_rc}${_last:+: ${_last}}"
  fi
  return 0
}

# Single source of truth for the ansible venv's bin directory. Both
# _pyenv_missing_shims (enumerates it) and _doctor_check_pyenv_shims
# (counts it) must describe the exact same directory -- resolving
# _OVERRIDE_PYENV_ROOT/PYENV_ROOT/HOME in two places let an edit to one
# silently make them disagree about what "the venv" even is.
_pyenv_ansible_venv_bin() {
  local _root="${_OVERRIDE_PYENV_ROOT:-${PYENV_ROOT:-${HOME}/.pyenv}}"
  printf '%s' "${_root}/versions/ansible/bin"
}

# Every basename in the ansible venv's bin/, one per line, exactly as
# pyenv's own rehash hook would see them: it turns nullglob AND dotglob ON
# before its glob (pyenv.d/rehash/dotfiles-register-all-executables.bash)
# -- a dot-prefixed venv entry it shims would otherwise be invisible here
# -- and restores both via shopt -p/eval, never leaving them set, since
# this runs inside run_doctor, in the same shell as every later doctor
# check. `-e || -L` treats a DANGLING symlink as present: `-e` alone
# follows the link and reports false for a broken one, which would drop it
# from both the missing list and the total. This machine's ansible venv
# holds six absolute symlinks into a versioned pyenv install; a pyenv
# uninstall/partial reinstall breaks them.
_pyenv_ansible_venv_entries() {
  local _bin
  _bin="$(_pyenv_ansible_venv_bin)"
  [[ -d "${_bin}" ]] || return 0

  local _opts
  _opts="$(shopt -p nullglob dotglob || true)"
  shopt -s nullglob dotglob

  local _entry
  for _entry in "${_bin}"/*; do
    [[ -e "${_entry}" || -L "${_entry}" ]] || continue
    printf '%s\n' "$(basename "${_entry}")"
  done

  eval "${_opts}"
}

_pyenv_missing_shims() {
  local _bin
  _bin="$(_pyenv_ansible_venv_bin)"
  # No ansible venv at all -- nothing to check, and the caller must not
  # print a header over a check that found nothing to look at.
  [[ -d "${_bin}" ]] || return 2

  local _shims="${_bin%/versions/ansible/bin}/shims"
  local _name
  while IFS= read -r _name; do
    [[ -e "${_shims}/${_name}" ]] || printf '%s\n' "${_name}"
  done < <(_pyenv_ansible_venv_entries)
  return 0
}

_doctor_check_pyenv_shims() {
  local _bin
  _bin="$(_pyenv_ansible_venv_bin)"

  local _missing _rc
  _missing="$(_pyenv_missing_shims)"
  _rc=$?
  # rc 2 means there is no ansible venv -- silent, no section header, so a
  # machine with no ansible venv gets no line about it at all.
  [[ ${_rc} -eq 2 ]] && return 0

  printf "\nPyenv shims:\n"

  # _pyenv_missing_shims alone cannot tell "bin/ is empty" apart from
  # "bin/ is complete" -- both print nothing. Count entries separately so an
  # empty venv WARNs instead of silently PASSing "0 of 0". Sourced from the
  # same _pyenv_ansible_venv_entries the missing-list uses, so a dangling
  # symlink or a dot-prefixed entry can never be counted differently here
  # than it was enumerated there.
  local _total=0
  local _name
  while IFS= read -r _name; do
    _total=$(( _total + 1 ))
  done < <(_pyenv_ansible_venv_entries)

  if [[ ${_total} -eq 0 ]]; then
    doctor_warn "pyenv shims" "ansible venv bin is empty (${_bin})"
    return 0
  fi

  if [[ -n "${_missing}" ]]; then
    # Unbounded, a wiped shims/ prints every venv entry on one line. State
    # the true count up front and cap what is actually shown.
    local _missing_count
    _missing_count="$(printf '%s\n' "${_missing}" | wc -l | tr -d '[:space:]')"
    local _missing_shown
    _missing_shown="$(printf '%s\n' "${_missing}" | head -n 5 | tr '\n' ' ')"
    _missing_shown="${_missing_shown% }"
    local _suffix=""
    [[ ${_missing_count} -gt 5 ]] && _suffix=" ..."
    doctor_fail "pyenv shims" "missing: ${_missing_count} entries (${_missing_shown}${_suffix}) — run: pyenv rehash"
    return 0
  fi

  doctor_pass "pyenv shims: ${_total} of ${_total} ansible venv entries shimmed"
}

# Some Claude Code plugins write process.execPath into their cached
# hooks/hooks.json and .claude-plugin/plugin.json. Under Homebrew that is the
# versioned Cellar path, which `brew upgrade node` deletes -- every hook then
# fails with "/bin/sh: 1: <path>: not found". context-mode does this on Linux
# and cannot heal itself, because its MCP server starts from the same dead
# path: https://github.com/mksglu/context-mode/issues/1090 (added 2026-09-19).
# Remove the repair once upstream stops persisting versioned paths.
_claude_plugin_cache_dir() {
  printf '%s' "${_OVERRIDE_CLAUDE_PLUGIN_CACHE:-${HOME}/.claude/plugins/cache}"
}

# Prints "<plugin>@<marketplace>" for a config under the plugin cache, from the
# first two components of its cache-relative path (<marketplace>/<plugin>/...).
_plugin_cache_id() {
  local _rel _plugin
  _rel="${1#"$(_claude_plugin_cache_dir)/"}"
  _plugin="${_rel#*/}"
  printf '%s@%s' "${_plugin%%/*}" "${_rel%%/*}"
}

# Prints one "<config file>\t<tag>" line per finding. <tag> is the absolute
# path of a versioned Homebrew node the config names that is no longer
# executable, or "unreadable" (grep could not read the file) or "nontext"
# (grep printed something that is not a match, e.g. "Binary file ... matches"
# or a diagnostic). A directory find cannot list or enter is printed in place
# of a config, tagged "unreadable", since every config below it went unread;
# if find fails with no such directory found, the cache root is. A path tagged
# unreadable or nontext was not read as clean text, so callers must never
# treat it as clean. Each file is grepped on its
# own under LC_ALL=C, so a byte that is invalid in the caller's locale cannot
# hide a pin. rc 2 when there is no plugin cache at all, so callers can tell
# "nothing to check" from "clean".
_plugin_stale_node_paths() {
  local _cache
  _cache="$(_claude_plugin_cache_dir)"
  [[ -d "${_cache}" ]] || return 2

  local _file _node _out _rc _find_fd _find_pid _find_rc _tagged=0
  # "${_cache}/": find does not descend a symlinked starting point without it.
  # Directories are listed too: find reports one it cannot open only on stderr
  # and in its exit status, so each is tested here instead. find runs on its
  # own fd so its pid can be kept: the loop body's own process substitution
  # replaces $!, so a wait "$!" after the loop would wait on that instead.
  exec {_find_fd}< <(find "${_cache}/" \( -type d -o -type f \( -path '*/hooks/hooks.json' -o -path '*/.claude-plugin/plugin.json' \) \) -print0 2>/dev/null)
  _find_pid=$!
  while IFS= read -r -d '' _file; do
    if [[ -d "${_file}" ]]; then
      if [[ ! -r "${_file}" || ! -x "${_file}" ]]; then
        printf '%s\tunreadable\n' "${_file%/}"
        _tagged=1
      fi
      continue
    fi
    _out="$(LC_ALL=C grep -oE '/[^"[:space:]\\]*/Cellar/node(@[0-9]+)?/[^/"[:space:]\\]+/bin/node' "${_file}" 2>&1)"
    _rc=$?
    if [[ ${_rc} -ge 2 ]]; then
      printf '%s\tunreadable\n' "${_file}"
      continue
    fi
    if [[ -n "${_out}" && "$(printf '%s\n' "${_out}" | LC_ALL=C grep -vc '^/')" -ne 0 ]]; then
      printf '%s\tnontext\n' "${_file}"
      continue
    fi
    [[ -n "${_out}" ]] || continue
    while IFS= read -r _node; do
      [[ -x "${_node}" ]] || printf '%s\t%s\n' "${_file}" "${_node}"
    done < <(printf '%s\n' "${_out}" | LC_ALL=C sort -u)
  done <&"${_find_fd}"
  exec {_find_fd}<&-
  wait "${_find_pid}"
  _find_rc=$?
  [[ ${_find_rc} -eq 0 || ${_tagged} -eq 1 ]] || printf '%s\tunreadable\n' "${_cache}"
  return 0
}

# Prints the chmod that lets the scan read <path>: a directory also needs x.
_plugin_read_remedy() {
  if [[ -d "$1" ]]; then
    printf "chmod u+rx '%s'" "$1"
  else
    printf "chmod u+r '%s'" "$1"
  fi
}

# Prints "<formula>\t<stable path>" for a versioned Cellar node: the formula
# name and the keg's opt/ symlink that brew keeps pointed at the current version.
_plugin_stable_node() {
  local _node="$1" _formula
  _formula="${_node#*/Cellar/}"
  _formula="${_formula%%/*}"
  printf '%s\t%s\n' "${_formula}" "${_node%%/Cellar/*}/opt/${_formula}/bin/node"
}

# Rewrites each stale pin to the keg's opt/ symlink, which brew keeps pointed
# at the current version: .../Cellar/node/26.8.2/bin/node becomes
# .../opt/node/bin/node. The write is atomic (temp file beside the config,
# then rename), so a failed write never leaves a truncated config. rc 0 when
# nothing was stale or everything was repaired, 1 when any pin could not be
# repaired, 2 when there is no cache. A config the finder tagged "unreadable"
# or "nontext" is never written: the line names the remedy and rc is 1.
repair_plugin_node_paths() {
  local _stale _rc
  _stale="$(_plugin_stale_node_paths)"
  _rc=$?
  [[ ${_rc} -ne 0 ]] && return "${_rc}"
  [[ -z "${_stale}" ]] && return 0

  local _file _node _formula _stable _content _tmp _failed=0
  while IFS=$'\t' read -r _file _node; do
    if [[ "${_node}" == "unreadable" ]]; then
      printf "cannot repair %s: cannot be read — run: %s\n" "${_file}" "$(_plugin_read_remedy "${_file}")" >&2
      _failed=1
      continue
    fi
    if [[ "${_node}" == "nontext" ]]; then
      printf "cannot repair %s: contains non-text data — reinstall plugin %s\n" \
        "${_file}" "$(_plugin_cache_id "${_file}")" >&2
      _failed=1
      continue
    fi
    IFS=$'\t' read -r _formula _stable < <(_plugin_stable_node "${_node}")
    if [[ ! -x "${_stable}" ]]; then
      printf "cannot repair %s: %s is gone and %s does not exist — run: brew install %s\n" \
        "${_file}" "${_node}" "${_stable}" "${_formula}" >&2
      _failed=1
      continue
    fi
    _tmp=""
    # -w first: this keeps a deliberately read-only config in place. A rename
    # would replace it whenever its directory is writable.
    # Quoted replacement: bash >= 5.2 expands & in an unquoted one (shell.md).
    # mktemp beside the config keeps the rename on one filesystem; cp -p
    # carries the mode, since mktemp creates 0600.
    if [[ ! -w "${_file}" ]] \
      || ! _content="$(<"${_file}")" \
      || ! _tmp="$(mktemp "${_file}.XXXXXX")" \
      || ! cp -p "${_file}" "${_tmp}" \
      || ! printf '%s\n' "${_content//"${_node}"/"${_stable}"}" > "${_tmp}" \
      || ! mv -f "${_tmp}" "${_file}"; then
      [[ -n "${_tmp}" ]] && rm -f "${_tmp}"
      printf "cannot repair %s: rewrite failed — check write permission and free space in %s\n" \
        "${_file}" "${_file%/*}" >&2
      _failed=1
      continue
    fi
    printf "repaired %s: %s -> %s\n" "${_file}" "${_node}" "${_stable}"
  done <<< "${_stale}"
  return "${_failed}"
}

# FAILs each stale pin, and each config the scan could not read ("unreadable")
# or read as text ("nontext"); any such tag means no PASS line.
_doctor_check_plugin_node_paths() {
  local _stale _rc _cache
  _stale="$(_plugin_stale_node_paths)"
  _rc=$?
  # No plugin cache means no Claude Code plugins -- nothing to report.
  [[ ${_rc} -eq 2 ]] && return 0

  printf "\nClaude plugin node paths:\n"
  if [[ -z "${_stale}" ]]; then
    doctor_pass "no plugin pins a missing node binary"
    return 0
  fi

  _cache="$(_claude_plugin_cache_dir)"
  local _file _node _label _formula _stable _ro
  while IFS=$'\t' read -r _file _node; do
    _label="${_file#"${_cache}/"}"
    case "${_node}" in
      unreadable)
        doctor_fail "${_label}" "cannot be read — run: $(_plugin_read_remedy "${_file}")"
        ;;
      nontext)
        doctor_fail "${_label}" "contains non-text data — reinstall plugin $(_plugin_cache_id "${_file}")"
        ;;
      *)
        IFS=$'\t' read -r _formula _stable < <(_plugin_stable_node "${_node}")
        # Name the cause the repair would hit: no opt link, a read-only config
        # or directory (the repair writes a temp file beside the config and
        # renames it over), or neither (then the update itself is the remedy).
        _ro=""
        [[ -w "${_file}" ]] || _ro="'${_file}'"
        [[ -w "${_file%/*}" ]] || _ro="${_ro:+${_ro} }'${_file%/*}'"
        if [[ ! -x "${_stable}" ]]; then
          doctor_fail "${_label}" "pins missing ${_node} — run: brew install ${_formula}"
        elif [[ -n "${_ro}" ]]; then
          doctor_fail "${_label}" "pins missing ${_node} — run: chmod u+w ${_ro} && setup_env.sh -t update --brew-only"
        else
          doctor_fail "${_label}" "pins missing ${_node} — run: setup_env.sh -t update --brew-only"
        fi
        ;;
    esac
  done <<< "${_stale}"
}

process_args() {
  local _short_args=()
  local _i=0
  local _args=("$@")
  while [[ ${_i} -lt ${#_args[@]} ]]; do
    local _arg="${_args[${_i}]}"
    case "${_arg}" in
      --dry-run)       _dry_run_active                 || readonly DRY_RUN=1 ;;
      --brew-only)     [[ -n "${UPDATE_BREW+x}" ]]     || readonly UPDATE_BREW=1 ;;
      --pip-only)      [[ -n "${UPDATE_PIP+x}" ]]      || readonly UPDATE_PIP=1 ;;
      --gems-only)     [[ -n "${UPDATE_GEMS+x}" ]]     || readonly UPDATE_GEMS=1 ;;
      --mas-only)      [[ -n "${UPDATE_MAS+x}" ]]      || readonly UPDATE_MAS=1 ;;
      --claude-only)   [[ -n "${UPDATE_CLAUDE+x}" ]]   || readonly UPDATE_CLAUDE=1 ;;
      --pkgs-only)     [[ -n "${UPDATE_PKGS+x}" ]]     || readonly UPDATE_PKGS=1 ;;
      --brew-install)  [[ -n "${SETUP_BREW+x}" ]]      || readonly SETUP_BREW=1 ;;
      --mas-install)   [[ -n "${SETUP_MAS+x}" ]]       || readonly SETUP_MAS=1 ;;
      --update)        [[ -n "${UPDATE_VERSIONS+x}" ]] || readonly UPDATE_VERSIONS=1 ;;
      --prune)         [[ -n "${AUTHKEYS_PRUNE+x}" ]]  || readonly AUTHKEYS_PRUNE=1 ;;
      --stage)
        _i=$(( _i + 1 ))
        if [[ ${_i} -ge ${#_args[@]} || -z "${_args[${_i}]}" ]]; then
          printf "Error: --stage requires a value\n" >&2
          exit 1
        fi
        [[ -n "${SSH_HARDEN_STAGE+x}" ]] || readonly SSH_HARDEN_STAGE="${_args[${_i}]}"
        ;;
      --venv-name)
        _i=$(( _i + 1 ))
        if [[ ${_i} -ge ${#_args[@]} || -z "${_args[${_i}]}" ]]; then
          printf "Error: --venv-name requires a non-empty value\n" >&2
          exit 1
        fi
        [[ -n "${VENV_NAME+x}" ]] || readonly VENV_NAME="${_args[${_i}]}"
        ;;
      *) _short_args+=("${_arg}") ;;
    esac
    _i=$(( _i + 1 ))
  done
  set -- "${_short_args[@]}"

  local arg OPTARG
  while getopts ":ht:w" arg; do
    # shellcheck disable=SC2317 # exit after usage() is intentional redundancy
    # shellcheck disable=SC2034 # readonly globals set here and read by setup_env.sh's top-level dispatch after process_args returns: SETUP_USER, SETUP, DEVELOPER, ANSIBLE, UPDATE, DOCTOR, CHECK_VERSIONS, RECREATE_VENV, RECREATE_RUBY, SSH_KEYS and SSH_HARDEN (all setup_env.sh dispatch), AUTHKEYS_PRUNE (lib/ssh_authorized_keys.sh) and SSH_HARDEN_STAGE (lib/ssh_harden.sh). WORK has no production consumer at all — only tests/setup_env/unit.bats asserts it. SC1124 forbids a directive on a case-arm line, so this one necessarily covers all 15 arms of the enclosing case, including the nested case ${OPTARG}; a future SC2034 anywhere inside is hidden by it.
    case ${arg} in
      t)
        case ${OPTARG} in
          setup_user)     readonly SETUP_USER=1 ;;
          setup)          readonly SETUP=1 ;;
          developer)      readonly DEVELOPER=1 ;;
          ansible)        readonly ANSIBLE=1 ;;
          update)         readonly UPDATE=1 ;;
          doctor)         readonly DOCTOR=1 ;;
          check-versions) readonly CHECK_VERSIONS=1 ;;
          recreate-venv)  readonly RECREATE_VENV=1 ;;
          recreate-ruby)  readonly RECREATE_RUBY=1 ;;
          ssh-keys)       readonly SSH_KEYS=1 ;;
          ssh-harden)     readonly SSH_HARDEN=1 ;;
          *) printf "Invalid option for -t\n"; usage; exit 1 ;;
        esac
        ;;
      w) readonly WORK=1 ;;
      h | *) usage; exit 0 ;;
    esac
  done
}

setup_dotfile_symlinks() {
  # _OVERRIDE_AI_CONFIG_DIR allows tests to redirect AI_CONFIG_DIR (which is readonly)
  local _ai_config_dir="${_OVERRIDE_AI_CONFIG_DIR:-${AI_CONFIG_DIR}}"
  log_info "Linking ${DOTFILES} to their home"

  if [[ -n ${MACOS} ]]; then
    safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.gitconfig_mac" "${HOME}/.gitconfig"
    if [[ -d ${HOME}/git-repos/gitlab ]]; then
      safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.gitconfig_mac_gitlab" "${HOME}/git-repos/gitlab/.gitconfig"
    fi
  fi
  if [[ -n ${LINUX} ]]; then
    safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.gitconfig_linux" "${HOME}/.gitconfig"
    if [[ -n ${HAS_DEVTOOLS} ]]; then
      if [[ -d ${HOME}/git-repos/gitlab ]]; then
        safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.gitconfig_linux_gitlab" "${HOME}/git-repos/gitlab/.gitconfig"
      fi
    fi
  fi

  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.gitignore_global" "${HOME}/.gitignore_global"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.vimrc" "${HOME}/.vimrc"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.tmux.conf" "${HOME}/.tmux.conf"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.gemrc" "${HOME}/.gemrc"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/scripts" "${HOME}/scripts"

  if [[ -n ${MACOS} ]] || [[ -n ${LINUX} ]]; then
    log_info "Creating ${HOME}/.config"
    mkdir -p "${HOME}"/.config
    log_info "Created ${HOME}/.config"
  fi

  if [[ -n ${MACOS} ]] || [[ -n ${LINUX} ]]; then
    log_info "Creating ${HOME}/.tf_creds"
    if mkdir -p "${HOME}"/.tf_creds; then
      chmod 700 "${HOME}"/.tf_creds
      log_info "Created ${HOME}/.tf_creds"
    fi
  fi

  if [[ -n ${MACOS} ]] || [[ -n ${LINUX} ]]; then
    log_info "powershell profile and custom oh-my-posh theme"
    mkdir -p "${HOME}"/.config/powershell
    safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/profile.ps1" "${HOME}/.config/powershell/profile.ps1"
    safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/bruce.omp.json" "${HOME}/.config/powershell/bruce.omp.json"
  fi

  if [[ -n ${MACOS} ]] || [[ -n ${LINUX} ]]; then
    safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/starship.toml" "${HOME}/.config/starship.toml"
  fi

  log_info "Installing Oh My ZSH..."
  if [[ ! -d ${HOME}/.oh-my-zsh ]]; then
    git clone --depth 1 --branch "${OH_MY_ZSH_VER}" https://github.com/ohmyzsh/ohmyzsh.git "${HOME}/.oh-my-zsh"
    if [[ -d ${HOME}/.oh-my-zsh ]]; then
      log_info "Installed Oh My ZSH"
    fi
  fi
  # git clone does not create custom/themes/ (install.sh did); ensure it exists
  # so the bruce.zsh-theme symlink below can be created successfully.
  if [[ -d "${HOME}/.oh-my-zsh" ]]; then
    mkdir -p "${HOME}/.oh-my-zsh/custom/themes"
  fi



  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.zshrc" "${HOME}/.zshrc"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.config/.zshrc.d" "${HOME}/.config/.zshrc.d"

  mkdir -p "${HOME}"/.config
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.config/ccstatusline" "${HOME}/.config/ccstatusline"

  # ~/.config/rex (theme, init.lua, clients.lua) is linked by install_rex_config.

  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.zprofile" "${HOME}/.zprofile"

  # A regular ~/.zshenv (installer-written lines, e.g. rustup's) is adopted as
  # ~/.zshenv.local, which the tracked .zshenv sources. Absence is tested with
  # -L as well as -e so a dangling symlink counts as present and mv never
  # overwrites it or moves the file into a directory it points at.
  if [[ -f ${HOME}/.zshenv && ! -L ${HOME}/.zshenv ]]; then
    if [[ ! -e ${HOME}/.zshenv.local && ! -L ${HOME}/.zshenv.local ]]; then
      if _dry_run_active; then
        log_info "[DRY RUN] would move ${HOME}/.zshenv to ${HOME}/.zshenv.local"
        log_info "[DRY RUN] would link ${HOME}/.zshenv to ${PERSONAL_GITREPOS}/${DOTFILES}/.zshenv"
      else
        # Warn and continue, like every neighbouring safe_link: a failure here
        # must not skip the remaining links or abort run_setup_user.
        if run_cmd mv "${HOME}/.zshenv" "${HOME}/.zshenv.local"; then
          safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.zshenv" "${HOME}/.zshenv" ||
            log_warn "${HOME}/.zshenv.local holds your original ~/.zshenv but the .zshenv link failed; check ${HOME}/.zshenv (an old .zshenv.bak may have been restored there), then re-run setup."
        else
          log_warn "Could not move ${HOME}/.zshenv to ${HOME}/.zshenv.local; ${HOME}/.zshenv left in place and the .zshenv link skipped. Move it to ${HOME}/.zshenv.local by hand and re-run."
        fi
      fi
    else
      log_warn "${HOME}/.zshenv and ${HOME}/.zshenv.local both exist; not linking .zshenv. Merge ${HOME}/.zshenv into ${HOME}/.zshenv.local, remove ${HOME}/.zshenv, and re-run."
    fi
  else
    safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.zshenv" "${HOME}/.zshenv"
  fi
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/bruce.zsh-theme" "${HOME}/.oh-my-zsh/custom/themes/bruce.zsh-theme"

  log_info "Creating ${HOME}/.tmux"
  if mkdir -p "${HOME}"/.tmux; then
    log_info "Created ${HOME}/.tmux"
  fi

  if [[ ! -d ${HOME}/.tmux/plugins/tpm ]]; then
    log_info "Installing TPM"
    git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
    if [[ -d ${HOME}/.tmux/plugins/tpm ]]; then
      log_info "Installed TPM"
    fi
  fi

  log_info "Creating ${HOME}/.warp"
  if mkdir -p "${HOME}"/.warp; then
    chmod 700 "${HOME}"/.warp
    log_info "Created ${HOME}/.warp"
  fi
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.warp/themes" "${HOME}/.warp/themes"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.warp/launch_configurations" "${HOME}/.warp/launch_configurations"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.warp/settings.toml" "${HOME}/.warp/settings.toml"

  log_info "Creating ${HOME}/.ssh"
  if mkdir -p "${HOME}"/.ssh; then
    chmod 700 "${HOME}"/.ssh
    log_info "Created ${HOME}/.ssh"
  fi

  log_info "Creating ${HOME}/.claude"
  if mkdir -p "${HOME}"/.claude; then
    log_info "Created ${HOME}/.claude"
  fi
  # Only git-tracked items are linked: the glob also swept up runtime state
  # (sessions, caches) that Claude Code writes into ai-config's working tree.
  # rules/ would load as user-level Claude Code rules in every repo; projects/
  # is linked explicitly below so memory is version-controlled in ai-config.
  local _claude_tracked _links_failed=0
  if _claude_tracked="$(_ai_config_tracked_items "${_ai_config_dir}" .claude)"; then
    _link_ai_config_subdir "${_ai_config_dir}" .claude "${_claude_tracked}" projects rules
    safe_link "${_ai_config_dir}/.claude/projects" "${HOME}/.claude/projects"
    _warn_stale_ai_config_links "${_ai_config_dir}" .claude "${_claude_tracked}" projects projects rules
  else
    log_error "Cannot list tracked items in ${_ai_config_dir}/.claude (not a git repo, git failed, or nothing tracked); linked nothing from it. The remaining setup_user steps will be skipped."
    _links_failed=1
  fi

  log_info "Creating ${HOME}/.cursor"
  mkdir -p "${HOME}/.cursor"
  # User/ is handled separately via CURSOR_USER_DIR symlinks below.
  local _cursor_tracked
  if _cursor_tracked="$(_ai_config_tracked_items "${_ai_config_dir}" .cursor)"; then
    _link_ai_config_subdir "${_ai_config_dir}" .cursor "${_cursor_tracked}" User
    safe_link "${_ai_config_dir}/.cursor/rules" "${HOME}/.cursor/rules"
    _warn_stale_ai_config_links "${_ai_config_dir}" .cursor "${_cursor_tracked}" rules User
  else
    log_error "Cannot list tracked items in ${_ai_config_dir}/.cursor (not a git repo, git failed, or nothing tracked); linked nothing from it. The remaining setup_user steps will be skipped."
    _links_failed=1
  fi

  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/config" "${HOME}/.ssh/config"
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/known_hosts_fleet" "${HOME}/.ssh/known_hosts_fleet"
  # known_hosts_fleet replaced known_hosts_home: drop the old link only when it is
  # ours, so a file or link someone else made is never removed.
  local _old_kh="${HOME}/.ssh/known_hosts_home"
  if [[ -L "${_old_kh}" && "$(readlink "${_old_kh}")" == "${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/known_hosts_home" ]]; then
    if rm -f "${_old_kh}"; then
      log_info "Removed stale link ${_old_kh}"
    else
      log_warn "cannot remove ${_old_kh}: remove it by hand"
    fi
  elif [[ -e "${_old_kh}" || -L "${_old_kh}" ]]; then
    log_warn "${_old_kh} is not this repo's link; left in place (known_hosts_fleet replaces it; remove it by hand if unwanted)"
  fi

  if [[ -n ${MACOS} ]]; then
    CURSOR_USER_DIR="${HOME}/Library/Application Support/Cursor/User"
    CURSOR_APP_SETTINGS_DIR="${HOME}/Library/Application Support/Cursor/settings"
  elif [[ -n ${LINUX} ]]; then
    CURSOR_USER_DIR="${HOME}/.config/Cursor/User"
    CURSOR_APP_SETTINGS_DIR=""
  fi

  if [[ -n ${CURSOR_USER_DIR:-} ]]; then
    CURSOR_DOTFILES_USER_DIR="${_ai_config_dir}/.cursor/User"

    # Only link Cursor settings if Cursor is installed, the app's settings files exist (on macOS),
    # and the dotfiles Cursor user files exist
    if app_dir_exists "/Applications/Cursor.app" || command -v cursor &>/dev/null; then
      CURSOR_APP_SETTINGS_OK=1
      if [[ -n ${MACOS:-} ]]; then
        # v2: settings live in a separate Cursor/settings/ subdir
        # v3: settings live directly in Cursor/User/; check User dir exists
        if [[ ! -f "${CURSOR_APP_SETTINGS_DIR}/settings.json" ]] || \
           [[ ! -f "${CURSOR_APP_SETTINGS_DIR}/keybindings.json" ]]; then
          if [[ ! -d "${CURSOR_USER_DIR}" ]]; then
            CURSOR_APP_SETTINGS_OK=0
          fi
        fi
      fi

      if [[ ${CURSOR_APP_SETTINGS_OK} -eq 1 ]] && \
         [[ -f "${CURSOR_DOTFILES_USER_DIR}/settings.json" ]] && \
         [[ -f "${CURSOR_DOTFILES_USER_DIR}/keybindings.json" ]] && \
         [[ -d "${CURSOR_DOTFILES_USER_DIR}/snippets" ]]; then

        log_info "Cursor User directory is ${CURSOR_USER_DIR}"
        log_info "Creating ${CURSOR_USER_DIR}"
        mkdir -p "${CURSOR_USER_DIR}"

        log_info "Linking Cursor settings"
        safe_link "${CURSOR_DOTFILES_USER_DIR}/settings.json" "${CURSOR_USER_DIR}/settings.json"
        safe_link "${CURSOR_DOTFILES_USER_DIR}/keybindings.json" "${CURSOR_USER_DIR}/keybindings.json"
        safe_link "${CURSOR_DOTFILES_USER_DIR}/snippets" "${CURSOR_USER_DIR}/snippets"
      else
        log_warn "Skipping Cursor symlinks; Cursor app settings or dotfiles Cursor user files are missing"
      fi
    else
      log_warn "Skipping Cursor symlinks; Cursor is not installed"
    fi
  fi

  # 1 when an ai-config subdir could not be listed; run_setup_user then skips the later steps.
  return "${_links_failed}"
}

# install_terraform_skill -- clones or pulls the Cursor terraform-skill checkout.
# Returns 0 on success, 1 on a git failure, 2 when the path exists but is not a
# git checkout (left alone; -t update reports it as SKIP). git runs with GIT_*
# stripped: inherited, they redirect a pull to another repo, and make a clone
# fail (GIT_WORK_TREE), overwrite another repo's index (GIT_INDEX_FILE) or write
# its remote and objects into another repo (GIT_COMMON_DIR).
# _TERRAFORM_SKILL_REPO overrides the clone URL so tests can clone a local repo; it
# is honoured only under bats, so an exported value cannot redirect a real install.
install_terraform_skill() {
  local _skill_repo="https://github.com/antonbabenko/terraform-skill.git"
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_TERRAFORM_SKILL_REPO:-} ]]; then
    _skill_repo="${_TERRAFORM_SKILL_REPO}"
  fi
  local _cursor_skill_dir="${HOME}/.cursor/skills/terraform-skill"
  local -a _git=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git)

  log_info "Ensuring terraform-skill git checkout for Cursor (Claude Code uses the marketplace plugin)"
  mkdir -p "${HOME}/.cursor/skills"

  if [[ -d "${_cursor_skill_dir}/.git" ]]; then
    log_info "Updating terraform-skill in ${_cursor_skill_dir}"
    "${_git[@]}" -C "${_cursor_skill_dir}" pull --ff-only || return 1
  elif [[ -e "${_cursor_skill_dir}" ]]; then
    log_warn "Skipping ${_cursor_skill_dir}; path exists but is not a git checkout"
    return 2
  else
    log_info "Cloning terraform-skill into ${_cursor_skill_dir}"
    "${_git[@]}" clone --depth=1 -- "${_skill_repo}" "${_cursor_skill_dir}" || return 1
  fi
}

install_pyenv_rehash_hook() {
  local _root="${_OVERRIDE_PYENV_ROOT:-${PYENV_ROOT:-${HOME}/.pyenv}}"

  # A host with no pyenv installed gets no pyenv.d state.
  [[ -d "${_root}/versions" ]] || return 0

  local _src="${DOTFILES_REPO_ROOT}/pyenv.d/rehash/dotfiles-register-all-executables.bash"
  [[ -f "${_src}" ]] || { log_error "pyenv rehash hook source missing: ${_src}"; return 1; }
  local _dst="${_root}/pyenv.d/rehash/dotfiles-register-all-executables.bash"

  mkdir -p "${_root}/pyenv.d/rehash" || return 1

  # A pre-existing symlink is replaced, not written through: it may point at
  # the source itself (install refuses) and it is the dangling-link hazard below.
  [[ -L "${_dst}" ]] && rm -f "${_dst}"

  # A directory at the destination can't be a hook; `install` would write
  # inside it and report success for a file pyenv will never source.
  [[ -d "${_dst}" ]] && { log_error "pyenv rehash hook destination is a directory: ${_dst}"; return 1; }

  if [[ -f "${_dst}" ]] && cmp -s "${_src}" "${_dst}"; then
    return 0
  fi

  # Always a regular-file copy, never a symlink: a dangling symlink here
  # makes every `pyenv rehash` exit 1 silently (source fails under set -e).
  install -m 0644 "${_src}" "${_dst}" || return 1
}

# Makes the ansible venv pyenv's global version. Without ${PYENV_ROOT}/version,
# a shell that has no PYENV_VERSION (a git hook from a session not started by
# an interactive zsh, cron, `ssh host cmd`) resolves pyenv's "system": the first
# non-shim python3 on PATH. On claude and workstation that became linuxbrew's
# python@3.15 on 2026-10-28, which has no PyYAML, so ai-config's pre-commit
# failed there. Interactive shells already activate ansible (7_final.zsh); this
# makes every other shell agree. An existing different global is the
# operator's choice and is never overwritten.
ensure_pyenv_global_ansible() {
  local _root="${_OVERRIDE_PYENV_ROOT:-${PYENV_ROOT:-${HOME}/.pyenv}}"
  local _file="${_root}/version"

  [[ -d "${_root}/versions/ansible" ]] || return 0

  if [[ -d "${_file}" ]]; then
    log_error "pyenv global version path is a directory: ${_file}"
    return 1
  fi

  if [[ -f "${_file}" ]]; then
    local _current
    _current="$(tr -s '[:space:]' ' ' < "${_file}")"
    _current="${_current# }"; _current="${_current% }"
    [[ "${_current}" == "ansible" ]] && return 0
    log_warn "pyenv global is '${_current}', not ansible: python3 outside an interactive shell will not have the ansible venv's packages; to change it run: pyenv global ansible"
    return 0
  fi

  printf 'ansible\n' > "${_file}" || return 1
  log_info "pyenv global set to ansible (${_file})"
}

setup_credential_directories() {
  log_info "Creating ${HOME}/.aws"
  if mkdir -p "${HOME}"/.aws; then
    chmod 700 "${HOME}"/.aws
    log_info "Created ${HOME}/.aws"
  fi

  log_info "Creating ${HOME}/.gcloud_creds"
  if mkdir -p "${HOME}"/.gcloud_creds; then
    chmod 700 "${HOME}"/.gcloud_creds
    log_info "Created ${HOME}/.gcloud_creds"
  fi

  log_info "Creating ${HOME}/.azure_creds"
  if mkdir -p "${HOME}"/.azure_creds; then
    chmod 700 "${HOME}"/.azure_creds
    log_info "Created ${HOME}/.azure_creds"
  fi
}

# _uv_pinned_version_regex
# Prints the ERE a `uv --version` first line must match: anchored, dots
# escaped, and ended by a space or end of line so 0.13.0 never accepts
# 0.13.01 or 0.13.0.1. rc 1 when UV_VER is empty.
_uv_pinned_version_regex() {
  [[ -n "${UV_VER:-}" ]] || return 1
  printf '^uv %s( |$)\n' "${UV_VER//./\\.}"
}

# _uv_pinned_asset <uname -s> <uname -m>
# Prints "<release asset name> <sha256>" for the pinned uv on that platform.
# rc 1, nothing on stdout, for a platform with no pin (only Linux x86_64 and
# Darwin arm64 are pinned).
_uv_pinned_asset() {
  case "${1}/${2}" in
    Linux/x86_64) printf '%s %s\n' "uv-x86_64-unknown-linux-gnu" "${UV_SHA256_LINUX_AMD64}" ;;
    Darwin/arm64) printf '%s %s\n' "uv-aarch64-apple-darwin" "${UV_SHA256_DARWIN_ARM64}" ;;
    *) return 1 ;;
  esac
}

# _elan_pinned_asset <uname -s> <uname -m>
# Prints "<release asset stem> <sha256>" for the pinned elan on that platform.
# rc 1, nothing on stdout, for a platform with no pin (only Linux x86_64 and
# Darwin arm64 are pinned).
_elan_pinned_asset() {
  case "${1}/${2}" in
    Linux/x86_64) printf '%s %s\n' "x86_64-unknown-linux-gnu" "${ELAN_SHA256_LINUX_AMD64}" ;;
    Darwin/arm64) printf '%s %s\n' "aarch64-apple-darwin" "${ELAN_SHA256_DARWIN_ARM64}" ;;
    *) return 1 ;;
  esac
}

# resolve_pinned_uv
# Prints the path of the pinned uv (PINNED_UV_BIN override, else
# ~/.local/share/dotfiles/pinned/uv-<UV_VER>/uv) on stdout only when it is
# executable and reports exactly UV_VER. PATH is never consulted: the point is
# a known build, not whichever uv is first. Messages go to stderr.
# rc 0 ok; 1 UV_VER unset, not an executable file, non-zero exit or wrong
# version; 2 absent.
resolve_pinned_uv() {
  local _path _first _out _rc _re
  if [[ -z "${UV_VER:-}" ]]; then
    log_error "UV_VER is not set; source lib/constants.sh"
    return 1
  fi
  _path="${PINNED_UV_BIN:-${HOME}/.local/share/dotfiles/pinned/uv-${UV_VER}/uv}"
  if [[ ! -e "${_path}" ]]; then
    log_error "pinned uv not found at ${_path}; run make install-pinned-uv"
    return 2
  fi
  if [[ ! -f "${_path}" || ! -x "${_path}" ]]; then
    log_error "pinned uv at ${_path} is not executable"
    return 1
  fi
  _re="$(_uv_pinned_version_regex)" || return 1
  # A non-zero exit is a mismatch even when the first line looks right.
  _out="$("${_path}" --version 2>/dev/null </dev/null)"
  _rc=$?
  _first="${_out%%$'\n'*}"
  if [[ "${_rc}" -ne 0 || ! "${_first}" =~ ${_re} ]]; then
    local _exit_note=""
    [[ "${_rc}" -ne 0 ]] && _exit_note=" (exit ${_rc})"
    log_error "pinned uv at ${_path} reports ${_first:-(no output)}${_exit_note}, expected uv ${UV_VER}"
    return 1
  fi
  printf '%s\n' "${_path}"
}
