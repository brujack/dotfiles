#!/usr/bin/env bash
# lib/developer.sh — cross-platform developer tooling (Ruby, Python, Ansible, AWS CLI, Rust, etc.)

clone_or_update_dotfiles() {
  log_info "Copying ${DOTFILES} from Github"
  if [[ ! -d ${PERSONAL_GITREPOS}/${DOTFILES} ]]; then
    cd "${HOME}" || return 1
    git clone --recursive git@github.com:brujack/"${DOTFILES}".git "${PERSONAL_GITREPOS}"/"${DOTFILES}"
    # for regular https github used on machines that will not push changes
    # git clone --recursive https://github.com/brujack/${DOTFILES}.git ${PERSONAL_GITREPOS}/${DOTFILES}
  else
    cd "${PERSONAL_GITREPOS}/${DOTFILES}" || return 1
    git pull
  fi
}

# _aws_gpg_fail <errfile> <message>
#
# Prints the caller's message plus the tail of gpg's captured stderr. That
# stderr is the only stream separating "no valid OpenPGP data found" (a
# truncated or HTML .sig) from a genuine bad signature -- discarding it would
# reproduce, on the verify side, the misattribution ci.md records costing 200
# consecutive daily runs on the fetch side.
_aws_gpg_fail() {
  local _errfile="$1" _msg="$2"
  log_error "${_msg}"
  if [[ -s "${_errfile}" ]]; then
    tail -n 10 "${_errfile}" >&2
  fi
}

# _aws_verify_zip <zip> <sig>
#
# Verifies the Linux awscli zip against the vendored AWS signing key, using a
# throwaway keyring holding only that key. Returns 0 when the signature is
# genuinely from the vendored key and neither expired nor revoked; 1 otherwise.
#
# The whole body runs in a `( )` subshell with an EXIT trap -- NOT
# `trap ... RETURN` at function scope. `trap ... RETURN` is not function-scoped
# in bash: it stays armed in the calling shell and fires again on every later
# return up the call chain, with `_ring` out of scope (empty) by then, which
# resolves `gpgconf --homedir ""` to the operator's REAL ~/.gnupg -- silently
# killing their live gpg-agent/dirmngr/scdaemon. Reproduced on bash 5.3.15 and
# 3.2.57. A subshell's EXIT trap fires exactly once, with `_ring` guaranteed
# in scope.
_aws_verify_zip() {
  local _zip="$1" _sig="$2"

  # _AWS_GPG_BIN: honoured only under bats (_bats_seam), defaults to `gpg`: an
  # exported value must never swap in a verifier that always passes. Without
  # this seam the verifier-absent branch is unreachable -- a PATH strip that
  # removes /opt/homebrew/bin takes git and make with it.
  local _gpg
  _gpg="$(_bats_seam "${_AWS_GPG_BIN:-}" gpg)"
  command -v "${_gpg}" >/dev/null 2>&1 || {
    log_error "gpg not found; cannot verify the awscli signature"
    log_error "install: brew install gnupg  /  apt-get install gnupg"
    return 1
  }

  # _AWS_KEY_PATH: honoured only under bats (_bats_seam), defaults to the repo's
  # vendored key: an exported value must never substitute a key the caller
  # controls. Without this seam only the vendored key could ever be exercised and
  # the fingerprint-mismatch branch would be unreachable.
  #
  # The default is DOTFILES_REPO_ROOT (lib/constants.sh), resolved at source time.
  # Do not inline the derivation here: update_aws_cli cd's away before calling
  # this function, and a relative BASH_SOURCE[0] then resolves to nothing.
  local _key
  _key="$(_bats_seam "${_AWS_KEY_PATH:-}" "${DOTFILES_REPO_ROOT}/keys/aws-cli-team.asc")"

  (
    _ring="$(mktemp -d)" || exit 1
    # gpg 2.x spawns gpg-agent AND scdaemon bound to the homedir; both survive
    # its deletion. Measured: 3 verifications leave 3 of each orphaned. EXIT
    # in a subshell fires exactly once, with _ring guaranteed in scope.
    trap 'gpgconf --homedir "${_ring}" --kill all >/dev/null 2>&1; rm -rf "${_ring}"' EXIT

    # _status and _err live INSIDE _ring so the same trap removes them.
    _status="${_ring}/status"
    _err="${_ring}/err"

    "${_gpg}" --homedir "${_ring}" --batch --import "${_key}" \
      >/dev/null 2>"${_err}" || { _aws_gpg_fail "${_err}" "could not import the vendored key"; exit 1; }

    "${_gpg}" --homedir "${_ring}" --batch --status-fd 1 \
      --verify "${_sig}" "${_zip}" >"${_status}" 2>"${_err}"

    # Reject BEFORE accepting, and split the two causes: they demand opposite
    # operator responses. VALIDSIG is emitted for both, and gpg exits 0 for
    # both -- an accept-only guard would let a revoked or expired key through.
    if grep -qE '^\[GNUPG:\] (REVKEYSIG|KEYREVOKED)' "${_status}"; then
      log_error "AWS signing key REVOKED — do not install; investigate"
      exit 1
    fi
    if grep -qE '^\[GNUPG:\] (EXPSIG|EXPKEYSIG|KEYEXPIRED)' "${_status}"; then
      log_error "vendored key or signature expired — refresh keys/aws-cli-team.asc"
      exit 1
    fi
    if ! grep -q "^\[GNUPG:\] VALIDSIG ${AWSCLI_GPG_FPR} " "${_status}"; then
      _aws_gpg_fail "${_err}" "signature did not verify against the vendored key"
      exit 1
    fi
    exit 0
  )
}

# _aws_verify_pkg <pkg>
#
# Verifies the macOS awscli pkg was signed and notarized under AWS's Apple
# Developer ID team, NOT merely that pkgutil exited 0 -- rc=0 is returned for
# ANY Apple-notarized package from ANY developer. Measured against a real
# Microsoft-signed pkg: "Developer ID Installer: Microsoft Corporation
# (UBF8T346G9)", rc=0. `sudo installer` performs no signature enforcement of
# its own -- an unsigned pkg installs cleanly with rc=0 -- so this helper is
# the only check on the path, not a second opinion.
_aws_verify_pkg() {
  local _pkg="$1"

  # _AWS_PKGUTIL_BIN: honoured only under bats (_bats_seam), defaults to
  # `pkgutil`: an exported value must never swap in a verifier that always
  # passes. Without this seam the verifier-absent branch is unreachable -- a
  # PATH strip that removes /usr/sbin (where pkgutil lives) takes the rest of
  # the toolchain with it.
  local _pkgutil
  _pkgutil="$(_bats_seam "${_AWS_PKGUTIL_BIN:-}" pkgutil)"
  command -v "${_pkgutil}" >/dev/null 2>&1 || {
    log_error "pkgutil not found; cannot verify the awscli package signature"
    log_error "pkgutil ships with macOS at /usr/sbin/pkgutil -- if it is missing something is very wrong"
    return 1
  }

  local _sig_output
  _sig_output="$("${_pkgutil}" --check-signature "${_pkg}" 2>&1)"

  if ! grep -q "Developer ID Installer: AMZN Mobile LLC (${AWSCLI_APPLE_TEAM_ID})" <<< "${_sig_output}"; then
    log_error "awscli package signature did not verify against AWS's team ID (${AWSCLI_APPLE_TEAM_ID})"
    return 1
  fi
  return 0
}

# _aws_fetch_pkg
#
# Fetches AWSCLIV2.pkg into the current directory. `-f` is required: without
# it a 404 or CDN error page lands on disk with rc=0, and _aws_verify_pkg
# then reports a signature failure for what was actually a network failure
# (ci.md's misattribution, costing 200 consecutive daily runs elsewhere).
_aws_fetch_pkg() {
  curl -fsS "https://awscli.amazonaws.com/AWSCLIV2.pkg" -o "AWSCLIV2.pkg" || return 1
}

# _aws_fetch_zip
#
# Fetches the Linux zip AND its detached .sig into the current directory.
# The two fetches are separate curl calls against a rolling CDN URL, so a
# release landing between them is a possibility this function's caller --
# update_aws_cli -- handles by re-fetching and re-verifying once, not here.
# Nothing above that retries: run_update invokes update_aws_cli exactly once.
#
# A .sig fetch failure gets its own message, deliberately distinct from
# _aws_verify_zip's "did not verify": one means the network failed, the
# other means the artifact is suspect, and they call for opposite responses.
_aws_fetch_zip() {
  curl -fsS "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip" -o "awscliv2.zip" || return 1
  curl -fsS "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip.sig" -o "awscliv2.zip.sig" || {
    log_error "could not fetch the awscli signature (.sig) — network issue, not a signature failure"
    return 1
  }
}

update_aws_cli() {
  if [[ -n ${HAS_AWS} ]] && [[ -n ${MACOS} ]]; then
    log_info "Updating MACOS awscli"
    mkdir -p "${HOME}"/software_downloads/awscli || return 1
    cd "${HOME}/software_downloads/awscli" || return 1
    _aws_fetch_pkg || return 1
    # The zip/pkg and its check are two fetches from a rolling CDN URL (Linux)
    # or a single fetch that can still be truncated/corrupted in transit
    # (both platforms) -- a single retry recovers both without masking a
    # genuine tamper, which fails identically on the second pass.
    if ! _aws_verify_pkg "AWSCLIV2.pkg"; then
      _aws_fetch_pkg || return 1
      if ! _aws_verify_pkg "AWSCLIV2.pkg"; then
        rm -f AWSCLIV2.pkg
        return 1
      fi
    fi
    # Cleanup runs regardless of the installer's result: a stale or partial pkg
    # means the next run installs it. tdd.md's cleanup exception.
    if ! sudo -H installer -pkg AWSCLIV2.pkg -target /; then
      rm -f AWSCLIV2.pkg
      return 1
    fi
    # Not `|| return 1`: this is the same cleanup as the failure arm above, and
    # cleanup must not gate propagation (tdd.md). `rm -f` on an absent file exits
    # 0; a genuine filesystem fault here would otherwise report the aws section
    # FAIL after the install had already succeeded.
    rm -f AWSCLIV2.pkg
    cd "${PERSONAL_GITREPOS}/${DOTFILES}" || return 1
  fi
  if [[ -n ${HAS_AWS} ]] && [[ -n ${LINUX} ]]; then
    log_info "Updating Linux awscli"
    mkdir -p "${HOME}"/software_downloads/awscli || return 1
    cd "${HOME}/software_downloads/awscli" || return 1
    _aws_fetch_zip || return 1
    if ! _aws_verify_zip "awscliv2.zip" "awscliv2.zip.sig"; then
      _aws_fetch_zip || return 1
      if ! _aws_verify_zip "awscliv2.zip" "awscliv2.zip.sig"; then
        # Consistent with the macOS branch above: an artifact that failed
        # signature verification twice should not be left where a human
        # might unzip it by hand.
        rm -f awscliv2.zip awscliv2.zip.sig
        return 1
      fi
    fi
    unzip -u -o awscliv2.zip || return 1
    sudo -H "${HOME}"/software_downloads/awscli/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin --update || return 1
    cd "${PERSONAL_GITREPOS}/${DOTFILES}" || return 1
  fi
}

# _resolve_rustup -- prints the rustup to use: ~/.cargo/bin/rustup, then
# Homebrew's keg-only rustup, then PATH. Returns 1 when none exists. -x is
# false for a dangling symlink, so a ~/.cargo/bin left behind by a removed
# rustup-init falls through rather than being chosen.
# _OVERRIDE_RUSTUP_BREW_KEGS replaces RUSTUP_BREW_KEGS; tests point it at a
# fixture because the real kegs exist on provisioned machines.
_resolve_rustup() {
  if [[ -x ${HOME}/.cargo/bin/rustup ]]; then
    printf '%s\n' "${HOME}/.cargo/bin/rustup"
    return 0
  fi
  local -a _kegs
  read -r -a _kegs <<< "${_OVERRIDE_RUSTUP_BREW_KEGS:-${RUSTUP_BREW_KEGS}}"
  local _keg
  for _keg in "${_kegs[@]}"; do
    if [[ -x ${_keg}/rustup ]]; then
      printf '%s\n' "${_keg}/rustup"
      return 0
    fi
  done
  command -v rustup 2> /dev/null
}

# _rustup_is_brew_build <path> -- true when <path> is a Homebrew rustup.
# Homebrew builds rustup with self-update compiled out, so `rustup self
# update` exits 1 there; brew upgrades rustup itself. Two checks, because
# the two resolution routes reach it in different forms: the keg branch of
# _resolve_rustup returns the keg path verbatim, matched unresolved (a keg is
# a symlink into Cellar, and on macOS so is /var, so resolving only one side
# of a prefix comparison never matches); a PATH or ~/.cargo/bin symlink is
# resolved and matched on Cellar.
_rustup_is_brew_build() {
  local -a _kegs
  read -r -a _kegs <<< "${_OVERRIDE_RUSTUP_BREW_KEGS:-${RUSTUP_BREW_KEGS}}"
  local _keg
  for _keg in "${_kegs[@]}"; do
    [[ $1 == "${_keg}"/* ]] && return 0
  done
  local _real
  _real="$(readlink -f "$1" 2> /dev/null)"
  [[ ${_real} == */Cellar/rustup/* ]]
}

# update_rust -- returns 0 on success or when rustup is absent, 1 when a
# rustup call fails, 2 when rustup exists but has no default toolchain (a
# keg-only brew rustup nobody ran `rustup default stable` on). run_update maps
# 2 to WARN: FAIL would fail every run on such a mac, OK would hide it.
#
# The body is a subshell that runs from ${HOME}: rustup selects the toolchain
# named by a rust-toolchain.toml (or a `rustup override`) in the working
# directory and its parents, so run from inside a pinned Rust repo every call
# here would act on that repo's toolchain, or fail when it is not installed,
# instead of the default.
update_rust() (
  [[ -n ${HAS_RUST} ]] || return 0
  [[ -n ${UBUNTU} ]] || [[ -n ${MACOS} ]] || return 0
  cd "${HOME}" || return 1
  log_info "Updating Rust"
  local _rustup
  if ! _rustup="$(_resolve_rustup)"; then
    log_warn "rustup not found; skipping Rust update"
    return 0
  fi
  if ! "${_rustup}" show active-toolchain > /dev/null 2>&1; then
    log_warn "'${_rustup} show active-toolchain' failed -- usually no default toolchain; run: ${_rustup} default stable"
    return 2
  fi
  if _rustup_is_brew_build "${_rustup}"; then
    log_info "rustup is Homebrew-built (no self-update); brew upgrades it"
  else
    "${_rustup}" self update || return 1
  fi
  "${_rustup}" update || return 1
  "${_rustup}" component add rust-analyzer || return 1
)

# install_aws_tools -- the fresh-machine path, run once per box.
#
# _AWS_BIN: read unconditionally, defaults to `aws`. Without this seam the
# "already installed" guard is unverifiable on any machine that already has
# awscli on PATH via an absolute-path location (this dev machine among
# them) -- `command -v aws` would silently resolve to the real binary
# regardless of what a test wants to exercise (shell.md: an absolute-path
# default silently defeats a PATH-based stub).
#
# The guard used to be `[[ ! -f <download> ]]` -- a leftover download from an
# interrupted run suppressed the install entirely and the function reported
# success having done nothing. It now asks the question it actually means:
# is the tool installed, not does a file exist.
install_aws_tools() {
  if [[ -n ${HAS_AWS} ]] && [[ -n ${MACOS} ]]; then
    if command -v "${_AWS_BIN:-aws}" >/dev/null 2>&1; then
      printf "aws-cli is already installed MacOS\\n"
    else
      printf "Installing aws-cli on MacOS\\n"
      mkdir -p "${HOME}"/software_downloads/awscli || return 1
      wget -O "${HOME}"/software_downloads/awscli/AWSCLIV2.pkg "https://awscli.amazonaws.com/AWSCLIV2.pkg" || return 1
      # Mirrors update_aws_cli's retry: a single fetch+verify failure can be
      # a truncated or corrupted transfer as much as a genuine tamper -- a
      # retry recovers the former and fails identically on the latter.
      if ! _aws_verify_pkg "${HOME}/software_downloads/awscli/AWSCLIV2.pkg"; then
        wget -O "${HOME}"/software_downloads/awscli/AWSCLIV2.pkg "https://awscli.amazonaws.com/AWSCLIV2.pkg" || return 1
        if ! _aws_verify_pkg "${HOME}/software_downloads/awscli/AWSCLIV2.pkg"; then
          rm -f "${HOME}"/software_downloads/awscli/AWSCLIV2.pkg
          return 1
        fi
      fi
      if ! sudo installer -pkg "${HOME}"/software_downloads/awscli/AWSCLIV2.pkg -target /; then
        rm -f "${HOME}"/software_downloads/awscli/AWSCLIV2.pkg
        return 1
      fi
      rm -f "${HOME}"/software_downloads/awscli/AWSCLIV2.pkg
      if [[ -x $(command -v aws) ]]; then
        printf "aws-cli is installed MacOS\\n"
      fi
    fi
  fi
  if [[ -n ${HAS_AWS} ]] && [[ -n ${LINUX} ]]; then
    if command -v "${_AWS_BIN:-aws}" >/dev/null 2>&1; then
      printf "aws-cli is already installed Linux\\n"
    else
      printf "Installing aws-cli on Linux\\n"
      mkdir -p "${HOME}"/software_downloads/awscli || return 1
      wget -O "${HOME}"/software_downloads/awscli/awscliv2.zip "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip" || return 1
      # A .sig fetch failure gets its own message, deliberately distinct from
      # _aws_verify_zip's "did not verify": one means the network failed, the
      # other means the artifact is suspect, and they call for opposite
      # responses (ci.md's misattribution, costing 200 consecutive daily
      # runs elsewhere).
      wget -O "${HOME}"/software_downloads/awscli/awscliv2.zip.sig "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip.sig" || {
        log_error "could not fetch the awscli signature (.sig) — network issue, not a signature failure"
        return 1
      }
      if ! _aws_verify_zip "${HOME}/software_downloads/awscli/awscliv2.zip" "${HOME}/software_downloads/awscli/awscliv2.zip.sig"; then
        wget -O "${HOME}"/software_downloads/awscli/awscliv2.zip "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip" || return 1
        wget -O "${HOME}"/software_downloads/awscli/awscliv2.zip.sig "https://awscli.amazonaws.com/awscli-exe-linux-$(uname -m).zip.sig" || {
          log_error "could not fetch the awscli signature (.sig) — network issue, not a signature failure"
          return 1
        }
        if ! _aws_verify_zip "${HOME}/software_downloads/awscli/awscliv2.zip" "${HOME}/software_downloads/awscli/awscliv2.zip.sig"; then
          # Consistent with the macOS branch above: an artifact that failed
          # signature verification twice should not be left where a human
          # might unzip it by hand.
          rm -f "${HOME}"/software_downloads/awscli/awscliv2.zip "${HOME}"/software_downloads/awscli/awscliv2.zip.sig
          return 1
        fi
      fi
      unzip "${HOME}"/software_downloads/awscli/awscliv2.zip -d "${HOME}"/software_downloads/awscli || return 1
      if ! sudo -H "${HOME}"/software_downloads/awscli/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin; then
        rm -f "${HOME}"/software_downloads/awscli/awscliv2.zip "${HOME}"/software_downloads/awscli/awscliv2.zip.sig
        return 1
      fi
      rm -f "${HOME}"/software_downloads/awscli/awscliv2.zip "${HOME}"/software_downloads/awscli/awscliv2.zip.sig
      rm -rf "${HOME}"/software_downloads/awscli
      if [[ -x $(command -v aws) ]]; then
        printf "aws-cli is installed Linux\\n"
      fi
    fi
  fi
}

setup_vim_plugins() {
  printf "vim plugins setup\\n"
  mkdir -p "${HOME}"/.vim/plugged
  if [[ -d ${HOME}/.vim/plugged ]]; then
    chmod 770 "${HOME}"/.vim/plugged
  fi
  mkdir -p "${HOME}"/.vim/autoload
  if [[ -d ${HOME}/.vim/autoload ]]; then
    chmod 770 "${HOME}"/.vim/autoload
  fi
  if [[ ! -f ${HOME}/.vim/autoload/plug.vim ]]; then
    # Moved into place only when complete: this file is never fetched again once it exists.
    local _plug="${HOME}/.vim/autoload/plug.vim"
    if ! curl --proto '=https' --proto-redir '=https' -fLo "${_plug}.part" --create-dirs https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim; then
      rm -f "${_plug}.part"
      return 1
    fi
    mv -f "${_plug}.part" "${_plug}"
  fi
}

install_ruby() {
  if [[ ! -d ${HOME}/.rubies/ruby-${RUBY_VER}/bin ]]; then
    printf "Install ruby %s\\n" "${RUBY_VER}"
    if [[ -n ${MACOS} ]]; then
      # shellcheck disable=SC2046 # brew --prefix emits exactly one path with no whitespace/globs; word-splitting is inert here, so quoting the substitution would not change behavior
      ruby-install "${RUBY_VER}" -- --with-openssl-dir=$(brew --prefix openssl@3)
    fi
    if [[ -n ${LINUX} ]]; then
      if ! [[ -d ${HOME}/.rbenv/versions/${RUBY_VER} ]]; then
        # Refresh ruby-build definitions from git so a newly released Ruby
        # (e.g. 4.0.5 on Ubuntu 26.04) installs even when the Homebrew
        # ruby-build bottle lags upstream. An rbenv plugin copy of ruby-build
        # takes precedence over the brew-managed definitions.
        local _ruby_build="${HOME}/.rbenv/plugins/ruby-build"
        if [[ -d ${_ruby_build}/.git ]]; then
          git -C "${_ruby_build}" pull --quiet 2>/dev/null || true
        else
          git clone --quiet https://github.com/rbenv/ruby-build.git "${_ruby_build}" 2>/dev/null || true
        fi
        if command -v brew &>/dev/null; then
          brew upgrade ruby-build 2>/dev/null || true
        fi
        # Build Ruby's openssl extension against the SYSTEM OpenSSL — the
        # libcrypto the rbenv-managed ruby loads at runtime. Do NOT derive the
        # dir from `pkg-config`: on machines with Homebrew (linuxbrew) on PATH,
        # `brew shellenv` puts the keg-only openssl@3 on PKG_CONFIG_PATH, so the
        # build would link the extension against Homebrew OpenSSL (e.g. 3.6.3)
        # whose versioned symbols (OPENSSL_3.4.0) are absent from the older
        # system libcrypto (Ubuntu 24.04 ships 3.0.13) — producing a runtime
        # LoadError, "OpenSSL is not available", on every gem HTTPS operation.
        # Passing --with-openssl-dir makes the openssl gem's extconf skip
        # pkg-config entirely (it consults pkg-config only when no dir is
        # given), mirroring the "keep Homebrew out of the build" approach used
        # for pyenv in _ensure_pyenv_python().
        # Attempt the install directly: ruby-build fails fast if the definition
        # is genuinely missing, so a fragile pre-flight --list grep (which is
        # curated and false-negatives on point releases) is not needed.
        # --skip-existing keeps it idempotent.
        if ! RUBY_CONFIGURE_OPTS="--with-openssl-dir=/usr" rbenv install --skip-existing "${RUBY_VER}"; then
          log_warn "rbenv install ${RUBY_VER} failed — ruby-build may lack the definition"
          log_warn "Run 'rbenv install ${RUBY_VER}' manually once ruby-build is updated"
          return 0
        fi
        rbenv global "${RUBY_VER}"
        rbenv rehash
      fi
    fi
    # rbenv shims reach PATH only via the zsh rc files, so during a provision
    # this probe resolved nothing and printed `ruby: command not found`.
    # Prefer the rbenv shim, fall back to PATH so an existing ruby (and the
    # suite's mocks) still drive it. Measured on claude 2026-09-12.
    local _ruby_bin="${_RUBY_BIN:-}"
    if [[ -z "${_ruby_bin}" ]]; then
      if [[ -x ${HOME}/.rbenv/shims/ruby ]]; then _ruby_bin="${HOME}/.rbenv/shims/ruby"; else _ruby_bin=ruby; fi
    fi
    INSTALLED_RUBY_VERSION=$("${_ruby_bin}" --version 2>/dev/null | awk '{print $2}')
    if [[ ${INSTALLED_RUBY_VERSION} == "${RUBY_VER}" ]]; then
      printf "ruby %s is installed\\n" "${RUBY_VER}"
    fi
  fi
}

recreate_ruby() {
  if [[ -n ${MACOS} ]]; then
    if ! quiet_which ruby-install; then
      log_error "ruby-install not found — cannot recreate ruby"
      return 1
    fi
    printf "Deleting ruby %s\\n" "${RUBY_VER}"
    rm -rf "${HOME}/.rubies/ruby-${RUBY_VER}"
  fi
  if [[ -n ${LINUX} ]]; then
    if ! quiet_which rbenv; then
      log_error "rbenv not found — cannot recreate ruby"
      return 1
    fi
    export PATH="${HOME}/.rbenv/bin:${PATH}"
    eval "$(rbenv init -)"
    printf "Deleting ruby %s\\n" "${RUBY_VER}"
    rbenv uninstall -f "${RUBY_VER}" 2>/dev/null || true
  fi
  install_ruby || return 1
  # install_ruby soft-fails on rbenv/ruby-install errors (returns 0 with a warning) so
  # that initial setup continues. recreate_ruby has already deleted the old installation,
  # so a silent failure here leaves the machine with no Ruby at all — verify explicitly.
  if [[ -n ${LINUX} ]] && [[ ! -d ${HOME}/.rbenv/versions/${RUBY_VER} ]]; then
    log_error "Ruby ${RUBY_VER} not found after install — rbenv install may have failed (see warnings above)"
    return 1
  fi
  if [[ -n ${MACOS} ]] && [[ ! -d ${HOME}/.rubies/ruby-${RUBY_VER}/bin ]]; then
    log_error "Ruby ${RUBY_VER} not found after install — ruby-install may have failed (see output above)"
    return 1
  fi
  update_gems || { log_error "gem update failed after ruby recreate"; return 1; }
}

# _ruby_gem_path_prefix -- prints the PATH prefix ("<dir>:") that makes `gem` the
# managed ruby's (chruby on macOS, rbenv shims on Linux), or nothing when that dir
# is absent or the platform is neither. update_gems and the gems update snapshot
# both use it, so the snapshot lists the gems the update changed rather than the
# system ruby's.
_ruby_gem_path_prefix() {
  local _ruby_gem_dir=""
  if [[ -n ${MACOS:-} ]]; then
    _ruby_gem_dir="${HOME}/.rubies/ruby-${RUBY_VER:-}/bin"
  elif [[ -n ${LINUX:-} ]]; then
    _ruby_gem_dir="${HOME}/.rbenv/shims"
  fi
  if [[ -d "${_ruby_gem_dir}" ]]; then
    printf '%s:' "${_ruby_gem_dir}"
  fi
}

# _managed_ruby_in_use -- rc 0 when RUBY_VER is installed here and is the ruby in use, so that
# older ones can go. After a bump the previous version is still the working one, until setup
# installs the new one. A link counts as not installed: what it points to could be an old version.
_managed_ruby_in_use() {
  [[ ${RUBY_VER:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  local _ruby
  if [[ -n ${MACOS:-} ]]; then
    _ruby="${HOME:?}/.rubies/ruby-${RUBY_VER}"
    [[ -d ${HOME}/.gem/ruby/${RUBY_VER} && ! -L ${HOME}/.gem/ruby/${RUBY_VER} ]] || return 1
  elif [[ -n ${LINUX:-} ]]; then
    _ruby="${HOME:?}/.rbenv/versions/${RUBY_VER}"
    [[ "$(cat "${HOME}/.rbenv/version" 2>/dev/null)" == "${RUBY_VER}" ]] || return 1
  else
    return 1
  fi
  [[ -x ${_ruby}/bin/ruby && ! -L ${_ruby} ]]
}

# _prune_versions_below_ruby_ver LABEL ROOT PREFIX [KEEP...] -- remove each folder
# ROOT/PREFIX<x.y.z> whose version is older than RUBY_VER and is not a KEEP version. Links, files
# and other names stay. A folder that cannot be removed is recorded in prune_failed_rubies, which
# _update_record_end reads, as "LABEL <version>".
_prune_versions_below_ruby_ver() {
  local _label="$1" _root="$2" _prefix="$3" _dir _ver
  shift 3
  for _dir in "${_root:?}/${_prefix}"*; do
    _ver="${_dir#"${_root}/${_prefix}"}"
    [[ -d ${_dir} && ! -L ${_dir} && ${_ver} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    [[ " $* " == *" ${_ver} "* ]] && continue
    [[ "$(_semver_cmp "${_ver}" "${RUBY_VER}")" == "-1" ]] || continue
    if _dry_run_active; then
      printf "Would remove %s %s\\n" "${_label}" "${_ver}"
      continue
    fi
    printf "Removing %s %s\\n" "${_label}" "${_ver}"
    rm -rf "${_root:?}/${_prefix}${_ver:?}" && continue
    log_warn "could not remove ${_label} ${_ver} (${_dir})"
    [[ -d ${_DOTFILES_RUN_TMPDIR:-} ]] && printf '%s %s\n' "${_label}" "${_ver}" >> "${_DOTFILES_RUN_TMPDIR}/prune_failed_rubies"
  done
  return 0
}

# prune_old_rubies -- remove the rubies older than RUBY_VER, and their gems, once RUBY_VER is the
# ruby in use. Nothing else removes them: 15 old gem folders held about 17 GB on the Studio, and
# five old rbenv rubies 18 GB on workstation (2026-12-24).
# On macOS chruby gives each ruby its own folder in ~/.gem/ruby. Two older-looking ones belong to
# rubies in use and stay: `gem install --user-install` names its folder after the ruby series, so
# RUBY_VER 4.0.7 uses 4.0.0; and 2.6.0 is macOS's own ruby. On Linux a ruby's gems are inside its
# rbenv folder.
# Always returns 0: a folder that cannot be removed is a WARN in the update summary, never a
# failed update.
prune_old_rubies() {
  _managed_ruby_in_use || return 0
  if [[ -n ${MACOS:-} ]]; then
    _prune_versions_below_ruby_ver "gems of old ruby" "${HOME:?}/.gem/ruby" "" 2.6.0 "${RUBY_VER%.*}.0"
    _prune_versions_below_ruby_ver "old ruby" "${HOME:?}/.rubies" "ruby-"
  else
    _prune_versions_below_ruby_ver "old ruby" "${HOME:?}/.rbenv/versions" ""
    # Drops the shims of commands only a removed ruby had. New shells do not: they start rbenv
    # with --no-rehash.
    if ! _dry_run_active && command -v rbenv > /dev/null; then
      rbenv rehash || log_warn "rbenv rehash failed: commands of a removed ruby may still be on PATH"
    fi
  fi
}

update_gems() {
  PATH="$(_ruby_gem_path_prefix)${PATH}" gem update || return
  prune_old_rubies
}

# update_pwsh_modules -- install the PowerShell modules pinned in powershell_module_pins.psd1 and
# remove the old versions nothing needs. Without a profile, which imports those modules, and
# without a prompt or stdin, so it can never wait for an answer.
update_pwsh_modules() {
  "${_PWSH_BIN:-pwsh}" -NoProfile -NonInteractive -File "${DOTFILES_REPO_ROOT}/update_powershell_modules.ps1" < /dev/null
}

# _pwsh_modules_installed -- rc 0 when this user has a PowerShell module other than the two test
# tools that install-test-modules.ps1 adds. The updater installs every pinned module, about 2 GB
# with Az and AWS, so a machine with no other module is left alone (install_powershell_modules.ps1
# is how it gets them), and one with any other module gets the full pinned set.
_pwsh_modules_installed() {
  local _dir
  for _dir in "${XDG_DATA_HOME:-${HOME}/.local/share}"/powershell/Modules/*/; do
    case "${_dir}" in
      */Pester/ | */PSScriptAnalyzer/ | */\*/) ;;
      *) return 0 ;;
    esac
  done
  return 1
}

# _update_pwsh_modules_section -- the pwsh-modules section of run_update. Skipped under --dry-run
# because the updater has no preview of its own and removes folders.
_update_pwsh_modules_section() {
  if [[ -z ${HAS_DEVTOOLS:-} ]]; then
    _update_skip "pwsh-modules" "HAS_DEVTOOLS not set"
    return 0
  fi
  if ! command -v "${_PWSH_BIN:-pwsh}" > /dev/null; then
    _update_skip "pwsh-modules" "pwsh not installed"
    return 0
  fi
  if ! _pwsh_modules_installed; then
    _update_skip "pwsh-modules" "no PowerShell modules installed"
    return 0
  fi
  if _dry_run_active; then
    _update_skip "pwsh-modules" "dry run"
    return 0
  fi
  _update_record_start "pwsh-modules"
  printf "updating PowerShell modules\\n"
  local _updater
  _updater="$(_bats_seam "${_PWSH_MODULES_UPDATER:-}" update_pwsh_modules)"
  local _err="${_DOTFILES_RUN_TMPDIR}/err_pwsh-modules"
  "${_updater}" 2>&1 | tee "${_err}"
  _update_record_end "pwsh-modules" "${PIPESTATUS[0]}"
  # Both warnings of Remove-OldModuleVersion (install_powershell_modules.ps1).
  if grep -qE 'Could not remove old module version|No old module version is removed' "${_err}"; then
    _update_warn "pwsh-modules" "$(_update_pwsh_modules_result "${_err}"); some old module versions stay, see the output above"
  fi
}

install_github_cli_linux() {
  if [[ -n ${UBUNTU} ]]; then
    printf "installing github cli on Ubuntu\\n"
    local _keyring
    _keyring="$(_bats_seam "${_GH_CLI_KEYRING:-}" /etc/apt/keyrings/githubcli-archive-keyring.gpg)"
    local _list
    _list="$(_bats_seam "${_GH_CLI_SOURCES_LIST:-}" /etc/apt/sources.list.d/github-cli.list)"
    local _rc=0
    sudo mkdir -p "$(dirname "${_keyring}")"
    # _install_apt_keyring never truncates an existing keyring on a failed fetch.
    _install_apt_keyring https://cli.github.com/packages/githubcli-archive-keyring.gpg "${_keyring}" binary || {
      log_warn "github cli: keyring: install failed"
      _rc=1
    }
    _write_apt_source_list "github cli" "source list" "${_keyring}" "${_list}" \
      "deb [arch=$(dpkg --print-architecture) signed-by=${_keyring}] https://cli.github.com/packages stable main" \
      || _rc=1
    # A failed refresh must not mask the install result; apt install decides.
    sudo -H apt update || :
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" gh || {
      log_warn "github cli: gh: install failed"
      _rc=1
    }
    return "${_rc}"
  fi
  return 0
}

# Ensure the pinned PYTHON_VER interpreter exists and is executable under
# ~/.pyenv/versions. Returns 0 when it does, 1 otherwise. The test is on
# bin/python, not the version directory: an empty or half-built directory
# satisfies a -d check while holding no interpreter, and a virtualenv built
# on it would be created against nothing.
_ensure_pyenv_python() {
  local _py="${HOME}/.pyenv/versions/${PYTHON_VER}/bin/python"
  [[ -x "${_py}" ]] && return 0

  if [[ -n "${LINUX:-}" ]]; then
    # Belt-and-suspenders: install Python build deps before compiling.
    # ubuntu_common_packages.txt has these, but they may be absent when
    # running -t ansible without -t developer, or if nala failed on a new
    # Ubuntu release (e.g. 26.04 resolute where zlib1g-dev caused BUILD FAILED).
    sudo DEBIAN_FRONTEND=noninteractive apt-get install "${APT_CONFFILE_OPTS[@]}" -y \
      zlib1g-dev libssl-dev libbz2-dev libffi-dev \
      libreadline-dev libsqlite3-dev liblzma-dev tk-dev \
      uuid-dev libdb-dev libgdbm-dev libgdbm-compat-dev libnss3-dev \
      2>/dev/null || true

    # Keep pyenv's build definitions current. `update` is a pyenv-update
    # plugin command, absent from a brew-installed pyenv, so gate on it.
    if pyenv commands 2>/dev/null | grep -qx update; then
      pyenv update
    fi

    # brew install pyenv puts the binary in the brew prefix, not ~/.pyenv/bin/pyenv.
    # The env -i subprocess below resolves pyenv only via $PYENV_ROOT/bin, so create
    # a symlink when the expected path is absent (e.g. fresh machine, brew install).
    # type -P prints the absolute file path even when pyenv is a shell
    # function, where command -v prints the bare word and the link dangles.
    local _pyenv_bin
    _pyenv_bin="$(type -P pyenv)"
    if [[ -n "${_pyenv_bin}" ]] && [[ ! -x "${HOME}/.pyenv/bin/pyenv" ]]; then
      mkdir -p "${HOME}/.pyenv/bin"
      ln -sf "${_pyenv_bin}" "${HOME}/.pyenv/bin/pyenv"
    fi

    # Force bundled libmpdec + keep Homebrew out of the build environment
    # shellcheck disable=SC2016 # vars expand inside bash -lc at runtime, not here
    env -i \
      HOME="$HOME" USER="$USER" SHELL="${SHELL:-/bin/bash}" TERM="$TERM" \
      PYTHON_VER="${PYTHON_VER}" \
      PYENV_ROOT="$HOME/.pyenv" \
      PYENV_VIRTUALENV_DISABLE_PROMPT=1 \
      PYTHON_CONFIGURE_OPTS="--with-system-libmpdec=no" \
      PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
      bash -lc '
        set -euo pipefail
        export PATH="$PYENV_ROOT/bin:$PATH"
        eval "$(pyenv init -)"
        pyenv install -s -v "${PYTHON_VER}"
      '

  elif [[ -n "${MACOS:-}" ]]; then
    # macOS: normal pyenv install, use system/brew deps as you already have them
    pyenv install -s "${PYTHON_VER}"
  else
    log_error "neither LINUX nor MACOS set — cannot install Python ${PYTHON_VER}"
    return 1
  fi

  if [[ ! -x "${_py}" ]]; then
    log_error "Python ${PYTHON_VER} not installed: ${_py} is not executable"
    if [[ -d "${HOME}/.pyenv/versions/${PYTHON_VER}/bin" ]]; then
      log_error "remove ${HOME}/.pyenv/versions/${PYTHON_VER}; pyenv install -s skips a version whose bin/ directory exists"
    fi
    return 1
  fi
  return 0
}

setup_ansible() {
  printf "ANSIBLE setup\\n"
  _ensure_pyenv_python || return 1

  if ! [[ $(readlink "${HOME}/.pyenv/versions/ansible") == "${HOME}/.pyenv/versions/${PYTHON_VER}/envs/ansible" ]]; then
    if [[ -n ${HAS_DEVTOOLS} ]]; then
      export PYENV_ROOT="$HOME/.pyenv"
      export PYENV_VIRTUALENV_DISABLE_PROMPT=1
      if quiet_which pyenv; then
        export PATH="$PYENV_ROOT/bin:$PATH"
        eval "$(pyenv init -)"
      fi
      pyenv virtualenv-delete -f ansible
      pyenv virtualenv "${PYTHON_VER}" ansible || return 1
      pyenv activate ansible
      printf "Installing Ansible dependencies...\\n"
      local _uv
      _uv="$(resolve_uv)" || return 1
      uv_sync_venv "${_uv}" "${PYENV_ROOT}/versions/ansible/bin/python" "${PYENV_ROOT}/versions/ansible" || return 1
    fi
  fi

  # Deliberately OUTSIDE the block above. That block runs only when the venv is
  # being created, so on an already-provisioned box -- the ordinary case --
  # setup_ansible skipped the hook install entirely and `-t developer` could
  # never deliver it. Measured 2026-09-18 on claude and workstation: both runs
  # exited 0 and left ${PYENV_ROOT}/pyenv.d/rehash/ absent, so the uutils
  # sort -u collation fix #282 shipped was unreachable on exactly the machines
  # it was written for.
  #
  # Both calls are idempotent, which is what makes running them on every pass
  # safe: install_pyenv_rehash_hook no-ops when ${PYENV_ROOT}/versions is
  # absent and skips the write when cmp -s says the file already matches, and
  # `pyenv rehash` is safe to repeat.
  #
  # The quiet_which guard is not defensive noise. The create path above exports
  # PATH and runs `pyenv init -`; the skip path does neither, so pyenv may be
  # unresolvable here. Unguarded, `pyenv rehash` would then fail and, via
  # setup_ansible's caller (`setup_ansible || return 1`), abort a run that
  # previously succeeded -- a regression on any box whose pyenv binary is gone
  # while ~/.pyenv survives.
  #
  # Note what this same edit OPENS, deliberately: the skip path used to end on
  # an untaken `if` and so always returned 0, and now it returns `pyenv
  # rehash`'s rc. Via run_developer_or_ansible's `setup_ansible || return 1`, a
  # failing rehash on an already-provisioned box now aborts the run before
  # clone_personal_repos. That is the correct direction -- the create path has
  # always propagated it, and a rehash that fails is exactly the condition this
  # function exists to keep working -- but it is a behaviour change on a path
  # that was previously silent, not a side effect of the guard.
  #
  # The pyenv global runs here, before the rehash block, so its warning never
  # replaces pyenv rehash's rc as this function's return value.
  ensure_pyenv_global_ansible || log_warn "pyenv global not set to ansible — see above"
  if quiet_which pyenv; then
    install_pyenv_rehash_hook || log_warn "pyenv rehash hook not installed — see above"
    pyenv rehash
  fi
}

recreate_python_venv() {
  local _venv_name="${1:-ansible}"
  export PYENV_ROOT="$HOME/.pyenv"
  export PYENV_VIRTUALENV_DISABLE_PROMPT=1
  if ! quiet_which pyenv; then
    log_error "pyenv not found — cannot recreate virtualenv"
    return 1
  fi
  export PATH="$PYENV_ROOT/bin:$PATH"
  eval "$(pyenv init -)"
  _ensure_pyenv_python || return 1

  printf "Deleting virtualenv '%s'\\n" "${_venv_name}"
  pyenv virtualenv-delete -f "${_venv_name}" 2>/dev/null || true

  printf "Creating virtualenv '%s' with Python %s\\n" "${_venv_name}" "${PYTHON_VER}"
  pyenv virtualenv "${PYTHON_VER}" "${_venv_name}" || return 1
  pyenv activate "${_venv_name}" || return 1

  if [[ "${_venv_name}" == "ansible" ]]; then
    local _python
    _python="$(pyenv which python 2>/dev/null || command -v python3)"
    printf "Installing Ansible dependencies...\\n"
    local _uv
    _uv="$(resolve_uv)" || return 1
    uv_sync_venv "${_uv}" "${_python}" "${PYENV_ROOT}/versions/${_venv_name}" || return 1
    install_pyenv_rehash_hook || log_warn "pyenv rehash hook not installed — see above"
    pyenv rehash
  fi
}

# Attempts every absent repo even after a failure, then returns 1 if any clone
# failed. Each `if` used to stand alone, so the function returned only the last
# one's status and an earlier failed clone was silent.
clone_personal_repos() {
  printf "personal git repos cloning\\n"
  local _repo _rc=0
  for _repo in dotfiles docker_container_terraform \
    docker_container_terraform_packer_ansible kubernetes pfsense_config \
    terraform_ansible; do
    [[ -d "${PERSONAL_GITREPOS}/${_repo}" ]] && continue
    if ! git clone "git@github.com:brujack/${_repo}.git" "${PERSONAL_GITREPOS}/${_repo}"; then
      log_warn "${_repo}: clone failed"
      _rc=1
    fi
  done
  return "${_rc}"
}

# _semver_cmp a b -- prints -1, 0 or 1 comparing dot-separated NUMERIC
# components; a missing component on either side is treated as 0. Never a
# lexical comparison (shell.md's semver pitfall): "1.9" > "1.10" as
# strings, because '9' > '1' at the first differing character, which is
# the wrong answer for 9 < 10.
_semver_cmp() {
  local _a="$1" _b="$2"
  local -a _a_parts _b_parts
  IFS='.' read -r -a _a_parts <<< "${_a}"
  IFS='.' read -r -a _b_parts <<< "${_b}"
  local _len=${#_a_parts[@]}
  ((${#_b_parts[@]} > _len)) && _len=${#_b_parts[@]}

  local _i _av _bv
  for ((_i = 0; _i < _len; _i++)); do
    _av="${_a_parts[_i]:-0}"
    _bv="${_b_parts[_i]:-0}"
    # A non-numeric component -- including a pre-release/build suffix like
    # the "3-rc9" in "1.2.3-rc9" -- compares as 0, so "1.2.3-rc9" and
    # "1.2.3-rc1" compare EQUAL. Deliberate, not a gap: every CARGO_TOOLS
    # consumer (_cargo_tool_state) only distinguishes "the pin" from
    # "not strictly greater than the pin", and anything not strictly
    # greater lands on ok-equal or older, both of which reinstall at (or
    # already sit at) the pin -- safe regardless of how two suffixed
    # versions would order against each other.
    [[ "${_av}" =~ ^[0-9]+$ ]] || _av=0
    [[ "${_bv}" =~ ^[0-9]+$ ]] || _bv=0
    if ((10#${_av} > 10#${_bv})); then
      printf '%s\n' '1'
      return 0
    elif ((10#${_av} < 10#${_bv})); then
      printf '%s\n' '-1'
      return 0
    fi
  done
  printf '%s\n' '0'
}

# _cargo_list_version <crate> <list> -- the installed version for <crate>
# in <list> (verbatim `cargo install --list` output, e.g.
# "cargo-audit v0.22.1:\n    cargo-audit"), or empty if <crate> is not
# listed at all.
#
# A path or git install renders as "cargo-audit v0.22.1
# (/Users/x/src/cargo-audit):" -- cargo appends the source location after
# the version, inside the same colon-terminated header line. Cutting at
# the first space (before stripping the trailing colon) keeps only the
# version in both that case and the ordinary registry case, which has no
# space to cut at.
_cargo_list_version() {
  local _crate="$1" _list="$2"
  local _line
  while IFS= read -r _line; do
    if [[ "${_line}" == "${_crate} v"*: ]]; then
      _line="${_line#"${_crate} v"}"
      _line="${_line%% *}"
      printf '%s\n' "${_line%:}"
      return 0
    fi
  done <<< "${_list}"
}

# _cargo_tool_state <cargo> <crate> <version> <list> -- prints one of ok,
# newer, older, broken or absent. Runnability, not the version string, is
# what "ok"/"newer" mean: a crate listed at the right version whose
# subcommand no longer loads (a stale build against a moved shared
# library, for example) is "broken", not "ok". <list> is the caller's
# single `cargo install --list` read, passed in so eight pins don't each
# re-run it.
_cargo_tool_state() {
  local _cargo="$1" _crate="$2" _version="$3" _list="$4"
  local _installed
  _installed="$(_cargo_list_version "${_crate}" "${_list}")"
  if [[ -z "${_installed}" ]]; then
    printf '%s\n' 'absent'
    return 0
  fi

  local _sub="${_crate#cargo-}"
  if [[ "${_installed}" == "${_version}" ]]; then
    if "${_cargo}" "${_sub}" --help > /dev/null 2>&1; then
      printf '%s\n' 'ok'
    else
      printf '%s\n' 'broken'
    fi
    return 0
  fi

  local _cmp
  _cmp="$(_semver_cmp "${_installed}" "${_version}")"
  if [[ "${_cmp}" == "1" ]]; then
    if "${_cargo}" "${_sub}" --help > /dev/null 2>&1; then
      printf '%s\n' 'newer'
    else
      printf '%s\n' 'broken'
    fi
  else
    # Deliberately unprobed: an "older" install is going to be reinstalled
    # at the pin regardless of whether its --help currently runs, so a
    # runnability check here would answer a question install_cargo_tools
    # never asks. Only "at the pin" (ok/broken) and "newer" (newer/broken)
    # need the probe, because those are the states where the answer
    # changes what install_cargo_tools does next.
    printf '%s\n' 'older'
  fi
}

# install_cargo_tools -- brings every CARGO_TOOLS pin (lib/constants.sh) to
# at least its pinned version, or repairs a broken (non-runnable) install
# in place with --force. State is judged by whether the binary runs
# (_cargo_tool_state), not by the version string cargo reports -- a listed
# version says nothing about whether the binary loads.
#
# _CARGO_BIN is read unconditionally, ahead of ${HOME}/.cargo/bin/cargo, a
# Homebrew keg cargo and a PATH cargo. tests/helpers/common.bash's
# load_mocks exports it at the recording mock by default, so any suite that
# calls load_mocks cannot reach a real cargo and compile crates for real
# (tdd.md E2) -- except a test that deliberately unsets _CARGO_BIN to
# exercise the other resolution branches, which is then responsible for its
# own isolation.
#
# The body is a subshell that runs from ${HOME}, for the reason update_rust
# gives: cargo is a rustup proxy, so a rust-toolchain.toml in the caller's
# working directory would pick the toolchain for every call below.
install_cargo_tools() (
  if [[ -z ${HAS_RUST} ]]; then
    printf '%s\n' 'cargo tools: skipped (HAS_RUST unset)'
    return 0
  fi
  cd "${HOME}" || return 1

  # linuxbrew's pkg-config comes first on PATH and names linuxbrew's openssl. A crate built
  # against it records no path to that library, so it compiles and then cannot start
  # (cargo-tarpaulin 0.37.5 on workstation, 2026-12-25: "libssl.so.4: cannot open shared
  # object file"). The export stays inside this subshell. Seam: _SYS_PKG_CONFIG.
  local _pkg_config="${_SYS_PKG_CONFIG:-/usr/bin/pkg-config}"
  if [[ -n ${LINUX:-} && -x ${_pkg_config} ]]; then
    export PKG_CONFIG="${_pkg_config}"
  fi

  local _cargo
  if [[ -n "${_CARGO_BIN:-}" ]] && [[ -x "${_CARGO_BIN}" ]]; then
    _cargo="${_CARGO_BIN}"
  elif [[ -x "${HOME}/.cargo/bin/cargo" ]]; then
    _cargo="${HOME}/.cargo/bin/cargo"
  else
    # Homebrew's rustup is keg-only, so its cargo is on PATH only in an
    # interactive shell; search the kegs in _resolve_rustup's order.
    local -a _kegs
    read -r -a _kegs <<< "${_OVERRIDE_RUSTUP_BREW_KEGS:-${RUSTUP_BREW_KEGS}}"
    local _keg
    for _keg in "${_kegs[@]}"; do
      if [[ -x ${_keg}/cargo ]]; then
        _cargo="${_keg}/cargo"
        break
      fi
    done
  fi
  if [[ -z ${_cargo} ]]; then
    if command -v cargo > /dev/null 2>&1; then
      _cargo="cargo"
    else
      printf '%s\n' 'cargo not found' >&2
      return 1
    fi
  fi

  # Below the floor every install fails on its own, each blaming its crate
  # with an edition or lockfile parse error; one line naming the toolchain
  # replaces them. An unreadable version proceeds -- the installs are the
  # real check, and refusing on a format change would block a good toolchain.
  local _cargo_ver
  _cargo_ver="$("${_cargo}" --version 2> /dev/null)"
  if [[ ${_cargo_ver} =~ ^cargo\ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    _cargo_ver="${BASH_REMATCH[1]}"
    if [[ "$(_semver_cmp "${_cargo_ver}" "${CARGO_MIN_VER}")" == "-1" ]]; then
      printf 'cargo tools: skipped: cargo %s is older than %s, which the pins need; run: rustup update stable\n' \
        "${_cargo_ver}" "${CARGO_MIN_VER}" >&2
      return 2
    fi
  else
    printf '%s\n' 'cargo tools: could not read cargo version; skipping toolchain check' >&2
  fi

  local _list
  _list="$("${_cargo}" install --list 2>/dev/null)"

  local -a _failed=()
  local _pin _crate _version _state _installed
  for _pin in "${CARGO_TOOLS[@]}"; do
    _crate="${_pin%@*}"
    _version="${_pin##*@}"
    _state="$(_cargo_tool_state "${_cargo}" "${_crate}" "${_version}" "${_list}")"

    if [[ "${_state}" == "ok" ]] || [[ "${_state}" == "newer" ]]; then
      _installed="$(_cargo_list_version "${_crate}" "${_list}")"
      printf 'cargo tools: %s %s ok\n' "${_crate}" "${_installed}"
      continue
    fi

    local -a _install_args=(install --locked)
    if [[ "${_state}" == "broken" ]]; then
      _install_args+=(--force)
    fi
    _install_args+=("${_crate}@${_version}")

    # tarpaulin's build vendors libgit2 with this flag so git2-sys builds
    # its bundled copy rather than linking a Homebrew/linuxbrew libgit2 a
    # later brew upgrade can break underneath it (spec Part 3). No other
    # pin needs it, so it is set only for this one install call.
    if [[ "${_crate}" == "cargo-tarpaulin" ]]; then
      if ! LIBGIT2_NO_PKG_CONFIG=1 "${_cargo}" "${_install_args[@]}"; then
        printf 'cargo tools: %s install failed\n' "${_crate}" >&2
        _failed+=("${_crate}")
      fi
    else
      if ! "${_cargo}" "${_install_args[@]}"; then
        printf 'cargo tools: %s install failed\n' "${_crate}" >&2
        _failed+=("${_crate}")
      fi
    fi
  done

  if ((${#_failed[@]} > 0)); then
    # The detail file run_update builds from this function's merged
    # stdout+stderr keeps only the LAST 10 lines (tail -10) -- with enough
    # "ok" lines after an early failure, that per-crate "install failed"
    # line can fall out of the window entirely before the operator ever
    # reads it. This summary is deliberately the LAST thing this function
    # prints, on stdout rather than stderr so the existing single-failure
    # unit test in tests/setup_env/cargo_tools.bats (which asserts stderr
    # is exactly one line) stays accurate -- the merged capture in
    # run_update reads both streams together regardless of which one this
    # line uses, so the guarantee is unaffected by the channel choice.
    printf 'cargo tools: failed: %s\n' "${_failed[*]}"
    return 2
  fi
  return 0
)
