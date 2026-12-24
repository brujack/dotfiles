#!/usr/bin/env bash
# lib/macos.sh — macOS-specific install functions

install_rosetta() {
  # Determine OS version
  # Save current IFS state
  OLDIFS=$IFS
  IFS='.' read -r osvers_major osvers_minor osvers_dot_version <<< "$(sw_vers -productVersion)"

  # Restore IFS to previous state
  IFS=$OLDIFS
  exitcode=0

  # Check to see if the Mac is reporting itself as running macOS 11 or higher
  if [[ ${osvers_major} -ge 11 ]]; then

    # Check to see if the Mac needs Rosetta installed by testing the processor
    processor=$(sysctl -n machdep.cpu.brand_string)

    if [[ "$processor" == *"Intel"* ]]; then
      log_info "${processor} processor installed. No need to install Rosetta."
    else

      # Prefer package check over process check; oahd may not be running even when Rosetta is installed.
      if pkgutil --pkg-info com.apple.pkg.RosettaUpdateAuto >/dev/null 2>&1; then
        log_info "Rosetta package is already installed. Nothing to do."
      # Keep the process check as a fallback signal used by existing environments/tests.
      elif pgrep oahd >/dev/null 2>&1; then
        log_info "Rosetta is already installed and running. Nothing to do."
      else
        if softwareupdate --install-rosetta --agree-to-license; then
          log_info "Rosetta has been successfully installed."
        else
          log_error "Rosetta installation failed!"
          exitcode=1
        fi
      fi
    fi
  else
    log_info "Mac is running macOS $osvers_major.$osvers_minor.$osvers_dot_version."
    log_info "No need to install Rosetta on this version of macOS."
  fi

  return $exitcode
}


install_homebrew() {
  if [[ "$(uname -s)" == "Darwin" ]]; then

    log_info "Installing Xcode Command Line Tools..."
    if ! xcode-select --print-path &>/dev/null; then
      log_info "Installing Xcode Command Line Tools..."
      # Check if the installation was successful
      if ! xcode-select --install; then
        log_error "Failed to install Xcode Command Line Tools. Aborting."
        return 1
      fi

      # Accept Xcode license
      log_info "Accepting Xcode license..."
      # Two commands, checked together: previously only -runFirstLaunch's exit
      # status reached the check below (it overwrites $? from -license accept),
      # so a license-accept failure followed by a successful -runFirstLaunch was
      # silently treated as success. Capture each immediately so both are seen.
      local _license_rc _run_first_launch_rc
      sudo xcodebuild -license accept
      _license_rc=$?
      sudo xcodebuild -runFirstLaunch
      _run_first_launch_rc=$?

      # Check if the license acceptance was successful
      if [[ ${_license_rc} -ne 0 || ${_run_first_launch_rc} -ne 0 ]]; then
        log_error "Failed to accept Xcode license. Aborting."
        return 1
      fi
    fi
  fi

  log_info "Installing Homebrew..."
  local _brew_script
  _brew_script="$(curl --proto '=https' --proto-redir '=https' -fsSL "https://raw.githubusercontent.com/Homebrew/install/${HOMEBREW_INSTALL_SHA}/install.sh")" || {
    log_error "Failed to download Homebrew installer. Aborting."
    return 1
  }
  # Check if the installation was successful
  if ! /bin/bash -c "${_brew_script}"; then
    log_error "Failed to install Homebrew. Aborting."
    return 1
  fi

  log_info "Homebrew has been successfully installed."
  return 0
}

install_git_macos() {
  log_info "Installing git"
  if command -v brew &> /dev/null && brew list | grep '^git$' &> /dev/null; then
    log_info "Git (from Homebrew) is already installed."
    return 0
  fi
  log_info "Installing git via Homebrew."
  if ! command -v brew &> /dev/null; then
    install_homebrew
  fi
  if command -v brew &> /dev/null; then
    brew_install_formula git || return 1
  else
    log_error "Failed to install Homebrew. Cannot install Git."
    return 1
  fi
  log_info "Installed git"
}

install_zsh_macos() {
  log_info "Installing zsh"
  if command -v brew &> /dev/null && brew list | grep '^zsh$' &> /dev/null; then
    log_info "zsh (from Homebrew) is already installed."
    return 0
  fi
  log_info "Installing zsh via Homebrew."
  if ! command -v brew &> /dev/null; then
    install_homebrew
  fi
  if command -v brew &> /dev/null; then
    brew_install_formula zsh || return 1
  else
    log_error "Failed to install Homebrew. Cannot install zsh."
    return 1
  fi
  log_info "Installed zsh"
}

install_bats_macos() {
  if quiet_which bats; then
    log_info "bats already installed"
    return 0
  fi

  log_info "Installing bats via Homebrew"
  if ! command -v brew &> /dev/null; then
    install_homebrew
  fi
  if command -v brew &> /dev/null; then
    brew_install_formula bats-core || return 1
  else
    log_error "Failed to install Homebrew. Cannot install bats."
    return 1
  fi
  log_info "Installed bats"
}

install_make_macos() {
  # Probe the gnubin directory, not `gmake` on PATH, and never `make`.
  #
  # `make` is wrong because macOS always ships /usr/bin/make at 3.81, so it
  # reports success on exactly the machines needing the install.
  #
  # `gmake` on PATH is wrong for a subtler reason, found by bug-scan: it is a
  # proxy for the outcome rather than the outcome. What the feature needs is
  # the Homebrew keg's gnubin dir, because that is the only thing
  # .config/.zshrc.d/6_path.zsh can prepend. A gmake from MacPorts, a custom
  # HOMEBREW_PREFIX, or a hand-built install satisfies a PATH probe, skips the
  # install, and leaves plain `make` at 3.81 -- the exact drift this exists to
  # remove. Reproduced: with a non-Homebrew gmake on PATH the old guard
  # returned 0 without calling brew, 6_path.zsh matched neither prefix, and
  # `make --version` still reported 3.81.
  #
  # These two prefixes are the same pair 6_path.zsh scans; keep them in step.
  local _gnubin
  for _gnubin in "${_OVERRIDE_GNUBIN_ARM:-/opt/homebrew/opt/make/libexec/gnubin}" \
                 "${_OVERRIDE_GNUBIN_INTEL:-/usr/local/opt/make/libexec/gnubin}"; do
    if [[ -d ${_gnubin} ]]; then
      log_info "GNU make already installed"
      return 0
    fi
  done

  log_info "Installing GNU make via Homebrew"
  if ! command -v brew &> /dev/null; then
    install_homebrew
  fi
  if command -v brew &> /dev/null; then
    brew_install_formula make || return 1
  else
    log_error "Failed to install Homebrew. Cannot install GNU make."
    return 1
  fi
  log_info "Installed GNU make"
}

# _rex_macos_verify <app> <what>
# Accepts <app> only when it satisfies Superlogical's designated requirement (Apple
# anchor, team AG92C3PT77, identifier com.superlogical.rex) and passes the
# notarization assessment. Reads _codesign, _spctl and _req from _install_macos_rex's
# locals (bash scoping); <what> names the artifact in the warning.
_rex_macos_verify() {
  if ! "${_codesign}" --verify --deep --strict "-R=${_req}" "$1" > /dev/null; then
    log_warn "rex: code signature check failed for the ${2}; nothing installed"
    return 1
  fi
  if ! "${_spctl}" -a -t exec "$1" > /dev/null; then
    log_warn "rex: notarization check (spctl) failed for the ${2}; nothing installed"
    return 1
  fi
}

# _rex_macos_stage
# Download, verify the dmg, mount, verify, stage-copy, re-verify and rename Rex.app. Reads
# _apps, _app, _stage, _dir, _mnt, _url, _curl, _diskutil, _ditto, _codesign and _spctl
# from _install_macos_rex's locals and never cleans up: the caller's single cleanup does.
# Returns 0 installed or already installed by a concurrent run, 1 on any failure (each named).
_rex_macos_stage() {
  if ! "${_curl}" --proto '=https' --proto-redir '=https' --connect-timeout 30 --max-time 900 -fsSL -o "${_dir}/Rex.dmg" "${_url}"; then
    log_warn "rex: download failed (${_url}); nothing installed"
    return 1
  fi
  # The image itself must be Superlogical-signed and notarized before anything mounts it.
  local _dmg_req='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77"'
  if ! "${_codesign}" --verify --strict "-R=${_dmg_req}" "${_dir}/Rex.dmg" > /dev/null; then
    log_warn "rex: code signature check failed for the disk image; nothing installed"
    return 1
  fi
  if ! "${_spctl}" -a -t open --context context:primary-signature "${_dir}/Rex.dmg" > /dev/null; then
    log_warn "rex: notarization check (spctl) failed for the disk image; nothing installed"
    return 1
  fi
  # diskutil attaches only onto an existing directory (macOS 13 refuses otherwise).
  if ! mkdir "${_mnt}"; then
    log_warn "rex: could not create the mount point ${_mnt}; nothing installed"
    return 1
  fi
  if ! "${_diskutil}" image attach -readOnly -nobrowse -mountPoint "${_mnt}" "${_dir}/Rex.dmg" < /dev/null > /dev/null; then
    log_warn "rex: could not mount the disk image; nothing installed"
    return 1
  fi
  if [[ ! -d ${_mnt}/Rex.app ]]; then
    log_warn "rex: the disk image holds no Rex.app; nothing installed"
    return 1
  fi
  _rex_macos_verify "${_mnt}/Rex.app" "disk image's Rex.app" || return 1
  # BSD ditto merges into an existing destination, so a leftover from a killed run goes first.
  rm -rf "${_stage}"
  if ! "${_ditto}" "${_mnt}/Rex.app" "${_stage}"; then
    log_warn "rex: copy into ${_apps} failed; nothing installed"
    return 1
  fi
  _rex_macos_verify "${_stage}" "staged copy" || return 1
  # BSD mv nests a directory inside an existing destination directory, so re-check first.
  if [[ -e ${_app} || -L ${_app} ]]; then
    log_info "rex: ${_app} appeared during the install; keeping it"
    return 0
  fi
  if ! mv "${_stage}" "${_app}"; then
    log_warn "rex: could not move the staged copy to ${_app}; nothing installed"
    return 1
  fi
}

# _rex_macos_remove_dir
# Removes exactly what this run created in _dir (the dmg, the mountpoint, then _dir). rmdir,
# never rm -rf: a mountpoint that is still live (or holds anything) makes rmdir fail instead of
# a recursive delete walking into the image. Reads _dir and _mnt from _install_macos_rex's locals.
_rex_macos_remove_dir() {
  rm -f "${_dir}/Rex.dmg"
  if [[ -e ${_mnt} || -L ${_mnt} ]]; then
    rmdir "${_mnt}" 2> /dev/null
  fi
  if ! rmdir "${_dir}" 2> /dev/null; then
    log_warn "rex: could not remove ${_dir}; left it in place"
  fi
}

# _rex_macos_unmount
# Cleanup tail of _install_macos_rex: ejects the disk image mounted at _mnt (if any) and
# removes _dir. The device comes only from ParentWholeDisk of _mnt, and is ejected only
# when it is diskN and diskutil reports BusProtocol "Disk Image"; anything else is left
# in place with a warning. _dir is removed only through _rex_macos_remove_dir (rmdir, never
# rm -rf), so a mount left in place cannot be walked into. Reads _diskutil, _plutil, _mnt
# and _dir from _install_macos_rex's locals.
_rex_macos_unmount() {
  local _disk _bus
  if ! "${_diskutil}" info "${_mnt}" > /dev/null 2>&1; then
    _rex_macos_remove_dir
    return 0
  fi
  # Measured (spec Measurements): on macOS 13.7.8 and 27.2.1 the image's ParentWholeDisk reports
  # BusProtocol "Disk Image"; the real Rex dmg is HFS on GUID, with no APFS container.
  _disk="$("${_diskutil}" info -plist "${_mnt}" 2> /dev/null | "${_plutil}" -extract ParentWholeDisk raw - 2> /dev/null)"
  _bus=""
  if [[ ${_disk} =~ ^disk[0-9]+$ ]]; then
    _bus="$("${_diskutil}" info -plist "/dev/${_disk}" 2> /dev/null | "${_plutil}" -extract BusProtocol raw - 2> /dev/null)"
  fi
  if [[ ! ${_disk} =~ ^disk[0-9]+$ || ${_bus} != "Disk Image" ]]; then
    log_warn "rex: ${_mnt} is still mounted and is not a disk image this run can identify; left it and ${_dir} in place"
    return 0
  fi
  if ! "${_diskutil}" eject "/dev/${_disk}" > /dev/null 2>&1; then
    "${_diskutil}" unmountDisk force "/dev/${_disk}" > /dev/null 2>&1
    "${_diskutil}" eject "/dev/${_disk}" > /dev/null 2>&1
  fi
  if "${_diskutil}" info "${_mnt}" > /dev/null 2>&1; then
    log_warn "rex: could not detach the disk image /dev/${_disk}; left it and ${_dir} in place (run: diskutil unmountDisk force /dev/${_disk} && diskutil eject /dev/${_disk})"
  else
    _rex_macos_remove_dir
  fi
}

# _install_macos_rex
# Installs Superlogical's notarized Rex.app into /Applications from its latest disk
# image, with no sudo. Sparkle owns updates, so an existing Rex.app is left alone and
# nothing is called. The image is accepted only when codesign's designated requirement
# and spctl's notarization assessment both pass, on the mounted image and again on the
# staged copy; the copy is staged beside the final path (same filesystem) and renamed in.
# The downloaded dmg itself is codesign- and spctl-checked before it is mounted. With no
# Rex.app present, a macOS below 15 is skipped (info, rc 0); an unreadable version fails.
# Seams (honoured only under bats): _REX_APPS_DIR, _REX_DMG_URL, _REX_TMP_ROOT,
# _REX_CURL_BIN, _REX_DISKUTIL_BIN, _REX_PLUTIL_BIN, _REX_CODESIGN_BIN, _REX_SPCTL_BIN, _REX_DITTO_BIN,
# _REX_SW_VERS_BIN.
# Returns 0 installed or present, 1 otherwise, every failure named and leaving no
# Rex.app and no staging copy. No EXIT/RETURN trap (check-lib-exit-traps.sh): every
# path after the mktemp reaches the one cleanup below.
_install_macos_rex() {
  local _apps _tmp _url _curl _diskutil _plutil _codesign _spctl _ditto _sw_vers
  _apps="$(_bats_seam "${_REX_APPS_DIR:-}" /Applications)"
  _tmp="$(_bats_seam "${_REX_TMP_ROOT:-}" "${TMPDIR:-/tmp}")"
  _url="$(_bats_seam "${_REX_DMG_URL:-}" https://blob.superlogical.com/download/rex-app/preview/latest.dmg)"
  _curl="$(_bats_seam "${_REX_CURL_BIN:-}" curl)"
  _diskutil="$(_bats_seam "${_REX_DISKUTIL_BIN:-}" /usr/sbin/diskutil)"
  _plutil="$(_bats_seam "${_REX_PLUTIL_BIN:-}" /usr/bin/plutil)"
  _codesign="$(_bats_seam "${_REX_CODESIGN_BIN:-}" /usr/bin/codesign)"
  _spctl="$(_bats_seam "${_REX_SPCTL_BIN:-}" /usr/sbin/spctl)"
  _ditto="$(_bats_seam "${_REX_DITTO_BIN:-}" /usr/bin/ditto)"
  _sw_vers="$(_bats_seam "${_REX_SW_VERS_BIN:-}" /usr/bin/sw_vers)"
  local _app="${_apps}/Rex.app" _stage="${_apps}/.Rex.app.dotfiles-staging"
  local _req='anchor apple generic and certificate leaf[subject.OU] = "AG92C3PT77" and identifier "com.superlogical.rex"'
  local _dir _mnt _rc

  if [[ -e ${_app} || -L ${_app} ]]; then
    return 0
  fi
  local _osver _osmajor
  _osver="$("${_sw_vers}" -productVersion 2> /dev/null)"
  _osmajor="${_osver%%.*}"
  if [[ ! ${_osmajor} =~ ^[0-9]+$ ]]; then
    log_warn "rex: could not read the macOS version ('${_osver}'); nothing installed"
    return 1
  fi
  if (( 10#${_osmajor} < 15 )); then
    log_info "rex: Rex needs macOS 15.0 or later and this Mac runs ${_osver}; not installed"
    return 0
  fi
  if [[ ! -d ${_apps} || ! -w ${_apps} ]]; then
    log_warn "rex: ${_apps} is missing or not writable by this user; nothing installed (no sudo is used)"
    return 1
  fi
  _dir="$(mktemp -d "${_tmp}/rex-app.XXXXXXXX")" || {
    log_warn "rex: could not create a temp dir under ${_tmp}"
    return 1
  }
  _mnt="${_dir}/mnt"
  _rex_macos_stage
  _rc=$?
  # The one cleanup: always drop the staging copy, then unmount only what this run mounted.
  rm -rf "${_stage}"
  _rex_macos_unmount
  return "${_rc}"
}

# _install_macos_tflint
# homebrew-core removed the tflint formula (BUSL), so Macs install the pinned,
# sha256-verified release binary the way Linux does. _install_pinned_release_binary
# lives in lib/linux_ubuntu.sh, which setup_env.sh sources on every platform.
# Returns the installer's rc; warns about an orphaned brew keg that would shadow it.
_install_macos_tflint() {
  [[ -n ${HAS_DEVTOOLS} ]] || return 0
  local _arch _sha _rc
  case "${_UNAME_M}" in
    arm64)
      _arch="arm64"
      _sha="${TFLINT_SHA256_DARWIN_ARM64}"
      ;;
    x86_64)
      _arch="amd64"
      _sha="${TFLINT_SHA256_DARWIN_AMD64}"
      ;;
    *)
      log_warn "no pinned tflint sha256 for ${_UNAME_M}; skipping"
      return 0
      ;;
  esac
  # Trust anchor for the installed binary: honour the seam only under bats.
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_TFLINT_SHA256:-} ]]; then
    _sha="${_TFLINT_SHA256}"
  fi
  _install_pinned_release_binary tflint "${TFLINT_VER}" \
    "${_TFLINT_URL:-https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VER}/tflint_darwin_${_arch}.zip}" \
    "${_sha}" zip "^TFLint version ${TFLINT_VER//./\\.}$"
  _rc=$?
  if brew_formula_installed tflint; then
    log_warn "tflint: an orphaned homebrew-core tflint keg is still installed (Homebrew removed the formula); on Apple Silicon /opt/homebrew/bin/tflint shadows the pinned /usr/local/bin/tflint; run: brew uninstall tflint"
  fi
  return "${_rc}"
}

install_macos_casks() {
  if [[ -n ${HAS_DEVTOOLS} ]]; then
    _install_macos_rex || log_warn "rex: install failed; continuing (see the rex warning above)"
    _install_macos_tflint || log_warn "tflint: install failed; continuing (see the tflint error above)"
  fi
  # homebrew-core packer shares a name with hashicorp/tap/packer; bundling over it fails mid-run.
  if brew list --formula --full-name | grep -qx 'packer'; then
    log_error "homebrew-core packer conflicts with hashicorp/tap/packer: run 'brew uninstall packer consul vault nomad', then re-run"
    return 1
  fi
  brew bundle --file "${BREWFILE_LOC}/Brewfile" || return 1
  if [[ -n ${HAS_GUI} ]]; then
    brew bundle --file "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.gui" || return 1
  fi
  if [[ -n ${HAS_DEVTOOLS} ]]; then
    brew bundle --file "${PERSONAL_GITREPOS}/${DOTFILES}/Brewfile.devtools" || return 1
  fi
  # Trust third-party taps for Homebrew 6.0 (idempotent; a tap is recorded even when it is not tapped)
  brew trust cloudflare/cloudflare getagentseal/codeburn gitguardian/tap hashicorp/tap oven-sh/bun redpanda-data/tap snyk/tap teamookla/speedtest || log_warn "brew trust failed: Homebrew refuses formulae and casks from a tap it does not trust"
}

install_macos_packages() {
  printf "Creating %s\n" "${BREWFILE_LOC}"
  mkdir -p "${BREWFILE_LOC}"

  rm -f "${BREWFILE_LOC}"/Brewfile
  ln -s "${PERSONAL_GITREPOS}"/"${DOTFILES}"/Brewfile "${BREWFILE_LOC}"/Brewfile
  if [[ -L ${BREWFILE_LOC}/Brewfile ]]; then
    printf "Brewfile is linked\n"
  fi

  if ! [[ -x "$(command -v brew)" ]]; then
    install_homebrew || return 1
  else
    local _brew_rc
    brew_update
    _brew_rc=$?
    # rc 2 (a cask upgrade or the tap trust failed) is reported by brew_update and does not stop setup.
    [[ ${_brew_rc} -ne 0 && ${_brew_rc} -ne 2 ]] && return 1
    printf "Installing other brew stuff...\n"
    brew_tap_if_missing homebrew/bundle || return 1
    install_macos_casks || return 1
    if [[ -n ${HAS_DEVTOOLS} ]]; then
      install_uv_pinned || log_warn "pinned uv install failed; skipping"
    fi

    printf "Cleaning Homebrew up...\n"
    brew cleanup
  fi

  printf "Updating app store apps via softwareupdate\n"
  sudo -H softwareupdate --install --all --verbose

  printf "Setting up macOS defaults\n"
  "${HOME}"/scripts/.osx.sh
}

# macOS entry for the shared pinned uv installer (_install_uv_pinned_for, lib/helpers.sh).
install_uv_pinned_macos() {
  _install_uv_pinned_for Darwin
}
