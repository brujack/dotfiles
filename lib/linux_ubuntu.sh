#!/usr/bin/env bash
# lib/linux_ubuntu.sh — Ubuntu-specific install functions

# install_ubuntu_packages -- 0 when every step succeeded, 1 when the base
# step hit an unsupported release (nothing else runs), 2 when any step failed,
# base included (_install_ubuntu_base_packages returns 2 for a failed install).
# Every step after the base packages runs regardless of the others, and the
# failed ones are named on stderr: most steps return whatever their LAST
# command returned, so chaining them with `|| return 1` let one flaky
# third-party repo abort every later step and, through run_setup_or_developer,
# the whole pyenv/ansible half. _install_ubuntu_brew_packages is itself
# tri-state; its rc 2 counts as a failed step here too.
install_ubuntu_packages() {
  local -a _failed=()
  local _base_rc=0 _docker_core=0
  _install_ubuntu_base_packages || _base_rc=$?
  ((_base_rc == 1)) && return 1
  ((_base_rc == 0)) || _failed+=(base)
  local _step
  # Order matters: the nvidia container toolkit configures docker's runtime,
  # so nvidia runs after docker and is skipped when docker's core failed (rc 3),
  # driver install included. It would otherwise rewrite a daemon.json docker's own
  # step rejected, then restart docker on a box running live CI runners.
  for _step in inotify kernel_keys perf tmp_inodes workstation powershell go docker nvidia k8s_tools hashicorp rex \
    cloud_tools brew_packages rust gui_tools misc; do
    if [[ ${_step} == nvidia ]] && ((_docker_core == 1)); then
      printf 'ubuntu packages: skipping nvidia because docker failed\n' >&2
      _failed+=("${_step}")
      continue
    fi
    # Rex is a development tool: only HAS_DEVTOOLS hosts get it.
    if [[ ${_step} == rex && -z ${HAS_DEVTOOLS} ]]; then
      continue
    fi
    local _step_rc=0
    "_install_ubuntu_${_step}" || _step_rc=$?
    if ((_step_rc != 0)); then
      _failed+=("${_step}")
      # Only docker's rc 3 (a core install or daemon.json failure) skips nvidia;
      # a failed plugin or usermod leaves docker usable for the toolkit.
      if [[ ${_step} == docker ]] && ((_step_rc == 3)); then
        _docker_core=1
      fi
    fi
  done

  if ((${#_failed[@]} > 0)); then
    printf 'ubuntu packages: failed: %s\n' "${_failed[*]}" >&2
    return 2
  fi
  return 0
}

# Write "<key> = <value>" to <conf>. A non-empty <seam_name> means the conf path
# came from a test seam, which must never be written as root (mirrors
# _SYSCTL_BIN), so it goes through plain tee.
# Args: <label> <key> <value> <conf> <seam_name>
_sysctl_conf_write() {
  local _label="${1}" _key="${2}" _value="${3}" _conf="${4}" _seam_name="${5}"
  if [[ -n ${_seam_name} ]]; then
    printf '%s = %s\n' "${_key}" "${_value}" |
      tee "${_conf}" > /dev/null || {
      printf '%s: write failed (%s; %s set, ran without sudo)\n' "${_label}" "${_conf}" "${_seam_name}" >&2
      return 1
    }
  else
    printf '%s = %s\n' "${_key}" "${_value}" |
      sudo tee "${_conf}" > /dev/null || {
      printf '%s: write failed (%s)\n' "${_label}" "${_conf}" >&2
      return 1
    }
  fi
}

# Docker hosts running parallel molecule/CI jobs exhaust the default
# fs.inotify.max_user_instances (128), so the floor is 1024. Specs:
# docs/superpowers/specs/2026-10-08-molecule-host-tuning-design.md
# docs/superpowers/specs/2026-10-08-inotify-followups-design.md
_install_ubuntu_inotify() {
  local _conf="${_SYSCTL_CONF:-${INOTIFY_SYSCTL_CONF}}"
  local _proc="${_INOTIFY_PROC:-${INOTIFY_PROC}}"
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}"
  if [[ -z ${HAS_DOCKER} ]]; then
    printf 'inotify: skipped (HAS_DOCKER unset)\n'
    return 0
  fi
  if [[ ! -d ${_rundir} ]]; then
    printf 'inotify: skipped (no systemd at %s)\n' "${_rundir}"
    return 0
  fi
  _sysctl_floor_step inotify fs.inotify.max_user_instances "${INOTIFY_MAX_USER_INSTANCES}" "${_conf}" "${_proc}" "${_SYSCTL_CONF:+_SYSCTL_CONF}"
}

# Docker hosts running many concurrent containers under one uid exhaust the default
# kernel.keys.maxkeys (200) and maxbytes (20000). One key per conf file, each through
# the shared floor step. Both keys are always attempted. Spec:
# docs/superpowers/specs/2026-10-10-kernel-keyring-limits-design.md
_install_ubuntu_kernel_keys() {
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}"
  if [[ -z ${HAS_DOCKER} ]]; then
    printf 'kernel-keys: skipped (HAS_DOCKER unset)\n'
    return 0
  fi
  if [[ ! -d ${_rundir} ]]; then
    printf 'kernel-keys: skipped (no systemd at %s)\n' "${_rundir}"
    return 0
  fi
  local _rc=0
  _sysctl_floor_step "kernel-keys maxkeys" kernel.keys.maxkeys "${KEYS_MAXKEYS}" \
    "${_KEYS_MAXKEYS_CONF:-${KEYS_MAXKEYS_CONF}}" "${_KEYS_MAXKEYS_PROC:-${KEYS_MAXKEYS_PROC}}" \
    "${_KEYS_MAXKEYS_CONF:+_KEYS_MAXKEYS_CONF}" || _rc=1
  _sysctl_floor_step "kernel-keys maxbytes" kernel.keys.maxbytes "${KEYS_MAXBYTES}" \
    "${_KEYS_MAXBYTES_CONF:-${KEYS_MAXBYTES_CONF}}" "${_KEYS_MAXBYTES_PROC:-${KEYS_MAXBYTES_PROC}}" \
    "${_KEYS_MAXBYTES_CONF:+_KEYS_MAXBYTES_CONF}" || _rc=1
  return "${_rc}"
}

# Ubuntu's kernel default perf_event_paranoid (4) blocks unprivileged perf stat.
# Persist and apply exactly PERF_EVENT_PARANOID_MAX, never loosening a lower value.
# Spec: docs/superpowers/specs/2026-11-25-perf-event-paranoid-ceiling-design.md
_install_ubuntu_perf() {
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}"
  local _conf="${_PERF_CONF:-${PERF_SYSCTL_CONF}}" _proc="${_PERF_PROC:-${PERF_EVENT_PARANOID_PROC}}"
  if [[ -z ${HAS_DEVTOOLS} ]]; then
    printf 'perf: skipped (HAS_DEVTOOLS unset)\n'
    return 0
  fi
  if [[ ! -d ${_rundir} ]]; then
    printf 'perf: skipped (no systemd at %s)\n' "${_rundir}"
    return 0
  fi
  if [[ ! -e ${_proc} ]]; then
    printf 'perf: skipped (no %s)\n' "${_proc}"
    return 0
  fi
  _sysctl_ceiling_step perf kernel.perf_event_paranoid "${PERF_EVENT_PARANOID_MAX}" "${_conf}" "${_proc}" "${_PERF_CONF:+_PERF_CONF}"
}

# The stand-in for tmpfs's nr_inodes=0 (unlimited): above any real ceiling (2^62).
_tmp_inodes_unlimited() { printf '4611686018427387904\n'; }

# Convert a tmpfs count with an optional k/m/g suffix (1m = 1048576) to a plain integer.
# tmpfs treats 0 as unlimited, so 0 maps to a value above any real ceiling. Prints nothing
# and returns 1 for anything else.
_tmp_inodes_to_int() {
  local _v="${1}"
  [[ ${_v} =~ ^([0-9]+)([kKmMgG]?)$ ]] || return 1
  local _n=$((10#${BASH_REMATCH[1]}))
  case "${BASH_REMATCH[2]}" in
    k | K) _n=$((_n * 1024)) ;;
    m | M) _n=$((_n * 1048576)) ;;
    g | G) _n=$((_n * 1073741824)) ;;
  esac
  ((_n > 0)) || _n="$(_tmp_inodes_unlimited)"
  printf '%s\n' "${_n}"
}

# Print the nr_inodes value (raw, suffix kept) from the last Options= line of a unit file.
_tmp_inodes_option() {
  local _line
  _line="$(sed -n 's/^Options=//p' "${1}" | tail -n 1)"
  [[ ${_line} =~ (^|,)nr_inodes=([0-9]+[kKmMgG]?)(,|$) ]] || return 1
  printf '%s\n' "${BASH_REMATCH[2]}"
}

# Print the Options= line of a unit file with the nr_inodes option removed.
_tmp_inodes_options_sans_inodes() {
  local _opts="${1}"
  _opts="$(printf '%s\n' "${_opts}" | sed -n 's/^Options=//p' | tail -n 1)"
  printf '%s\n' "${_opts}" | tr ',' '\n' | { command grep -v '^nr_inodes=' || true; } | paste -sd, -
}

# systemd's stock tmp.mount caps /tmp (a tmpfs) at nr_inodes=1m; an unreaped scratch pile
# exhausted it on 2026-10-20. Write a tmp.mount drop-in raising it to TMP_NR_INODES and
# reload systemd. Never remounts /tmp live (a remount under every running session is the
# one step here that could break them all at once): the ceiling takes effect at next boot,
# and a notice repeats on every run while the live value lags. Warns when the stock unit's
# options change in anything but nr_inodes, since the drop-in repeats them. A higher
# existing value is never lowered. A set seam is written or run WITHOUT sudo.
# Spec: ai-config docs/superpowers/specs/2026-10-20-tmp-inode-reaper-design.md
_install_ubuntu_tmp_inodes() {
  local _dropin="${_TMP_DROPIN:-${TMP_MOUNT_DROPIN}}"
  local _systemctl="${_SYSTEMCTL_BIN:-systemctl}"
  local _findmnt="${_FINDMNT_BIN:-findmnt}"
  local _fragment
  _fragment="$("${_systemctl}" show -P FragmentPath tmp.mount 2> /dev/null)" || _fragment=""
  if [[ -z ${_fragment} ]]; then
    printf 'tmp-inodes: skipped (no tmp.mount)\n'
    return 0
  fi

  local _cfg=0 _existing="" _wrote=0
  if [[ -e ${_dropin} ]]; then
    if [[ ! -r ${_dropin} ]]; then
      printf 'tmp-inodes: %s exists but is unreadable; fix by hand\n' "${_dropin}" >&2
      return 1
    fi
    if ! _existing="$(_tmp_inodes_option "${_dropin}")" || ! _cfg="$(_tmp_inodes_to_int "${_existing}")"; then
      printf 'tmp-inodes: %s has no readable nr_inodes; fix by hand\n' "${_dropin}" >&2
      return 1
    fi
  fi

  if [[ ! -e ${_dropin} ]] || ((_cfg < TMP_NR_INODES)); then
    local _content
    _content="$(printf '[Mount]\n%s\n' "${TMP_MOUNT_OPTIONS}")"
    if [[ -n ${_TMP_DROPIN} ]]; then
      { mkdir -p "$(dirname "${_dropin}")" && printf '%s\n' "${_content}" > "${_dropin}"; } 2> /dev/null
    else
      sudo mkdir -p "$(dirname "${_dropin}")" && printf '%s\n' "${_content}" | sudo tee "${_dropin}" > /dev/null
    fi || {
      printf 'tmp-inodes: cannot write %s\n' "${_dropin}" >&2
      return 1
    }
    if [[ ! -r ${_dropin} || "$(cat "${_dropin}")" != "${_content}" ]]; then
      printf 'tmp-inodes: read-back mismatch (%s)\n' "${_dropin}" >&2
      return 1
    fi
    _cfg="${TMP_NR_INODES}"
    _existing=16m
    _wrote=1
  fi

  # Reload after a write, and also when systemd itself reports that the unit's files changed
  # since it read them: an earlier run may have written the drop-in and then failed to reload.
  if ((_wrote == 1)) || [[ "$("${_systemctl}" show -P NeedDaemonReload tmp.mount 2> /dev/null)" == yes ]]; then
    if [[ -n ${_SYSTEMCTL_BIN} ]]; then
      "${_systemctl}" daemon-reload
    else
      sudo systemctl daemon-reload
    fi || {
      printf 'tmp-inodes: daemon-reload failed\n' >&2
      return 1
    }
    if ((_wrote == 1)); then
      printf 'tmp-inodes: drop-in written (%s)\n' "${_dropin}"
    else
      printf 'tmp-inodes: reloaded systemd for %s\n' "${_dropin}"
    fi
  fi

  # An absent nr_inodes in the live options means tmpfs's default (half of RAM in pages),
  # which is far above any ceiling set here, so only an explicit lower value is a lag.
  local _live_opts _live_raw _live
  _live_opts="$("${_findmnt}" -no OPTIONS /tmp 2> /dev/null)" || _live_opts=""
  if [[ ,${_live_opts}, =~ ,nr_inodes=([0-9]+[kKmMgG]?), ]]; then
    _live_raw="${BASH_REMATCH[1]}"
    if _live="$(_tmp_inodes_to_int "${_live_raw}")" && ((_live < _cfg)); then
      local _cfg_shown="${_cfg}"
      ((_cfg < $(_tmp_inodes_unlimited))) || _cfg_shown=unlimited
      printf 'tmp-inodes: live nr_inodes=%s, configured %s; takes effect at next boot or run: sudo mount -o remount,nr_inodes=%s /tmp\n' "${_live}" "${_cfg_shown}" "${_existing}"
    fi
  fi

  if [[ -r ${_fragment} ]]; then
    local _stock _ours
    _stock="$(_tmp_inodes_options_sans_inodes "$(sed -n '/^Options=/p' "${_fragment}")")"
    _ours="$(_tmp_inodes_options_sans_inodes "${TMP_MOUNT_OPTIONS}")"
    if [[ ${_stock} != "${_ours}" ]]; then
      printf 'tmp-inodes: stock tmp.mount options changed; review %s\n' "${_dropin}"
    fi
  fi
}

# Persist max(live, floor) for one sysctl key in its own conf and apply it when
# live is below the floor, never lowering a higher conf or live value. Only this
# one key is applied (never `sysctl -p`, which would apply every key in a kept
# conf). The caller owns the HAS_DOCKER and systemd gates and the seam
# resolution; <seam_name> names the caller's conf seam variable when it is set,
# else is empty. _SYSCTL_BIN is read here, not passed in: it is one seam shared
# by every key. A set seam is run or written WITHOUT sudo (a test seam must not
# act as root on an env-chosen binary or path).
# Args: <label> <key> <floor> <conf> <proc> <seam_name>
_sysctl_floor_step() {
  local _label="${1}" _key="${2}" _floor="${3}" _conf="${4}" _proc="${5}" _seam_name="${6}"
  local _val="" _wrote=0 _existed=0
  if [[ -e ${_conf} ]]; then
    _existed=1
    if [[ ! -r ${_conf} ]]; then
      printf '%s: %s exists but is unreadable; fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    if _sysctl_conf_has_nontext "${_conf}"; then
      printf '%s: %s holds non-text bytes (control or non-ASCII, e.g. CR, NUL); fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    # Before the parse check: a conf of only other keys is that case, not unparseable.
    if _sysctl_conf_has_other_keys "${_conf}" "${_key}"; then
      printf '%s: %s holds other keys; fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    _val="$(_sysctl_conf_value "${_conf}" "${_key}")"
    if [[ ! ${_val} =~ ^[0-9]+$ ]]; then
      printf '%s: %s exists but is unparseable; fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
  fi

  local _live
  _live="$(_sysctl_read_live "${_proc}")" || {
    printf '%s: cannot read live value %s\n' "${_label}" "${_proc}" >&2
    return 1
  }

  local _target=$((_live > _floor ? _live : _floor))
  if [[ -z ${_val} ]] || ((_val < _target)); then
    _sysctl_conf_write "${_label}" "${_key}" "${_target}" "${_conf}" "${_seam_name}" || return 1
    if [[ ! -r ${_conf} ]]; then
      printf '%s: cannot read back %s\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    local _old="${_val}"
    _val="$(_sysctl_conf_value "${_conf}" "${_key}")"
    if [[ ${_val} != "${_target}" ]]; then
      printf '%s: read-back mismatch (%s)\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    _wrote=1
    if ((_existed == 1)); then
      printf '%s: persisted %s to %s (was %s)\n' "${_label}" "${_target}" "${_conf}" "${_old}"
    else
      printf '%s: conf written (%s)\n' "${_label}" "${_target}"
    fi
  fi

  if ((_live >= _floor)); then
    ((_wrote == 1)) || printf '%s: already %s or higher\n' "${_label}" "${_floor}"
    return 0
  fi
  if [[ -n ${_SYSCTL_BIN} ]]; then
    "${_SYSCTL_BIN}" -w "${_key}=${_val}" > /dev/null || {
      printf '%s: apply failed (_SYSCTL_BIN set, ran without sudo)\n' "${_label}" >&2
      return 1
    }
  else
    sudo sysctl -w "${_key}=${_val}" > /dev/null || {
      printf '%s: apply failed\n' "${_label}" >&2
      return 1
    }
  fi
  printf '%s: applied\n' "${_label}"
}

# Persist and apply exactly <ceiling> for one sysctl key, never loosening a lower
# value. The floor step's max(live, floor) cannot be mirrored as min(live, ceiling):
# that would persist whatever looser value was live when setup ran (e.g. a one-off
# `sysctl -w ...=-1`), so this key gets a fixed value. The conf-refusal block below
# is a deliberate copy of _sysctl_floor_step's: that body is frozen (spec R13) and a
# shared classifier is a Backlog row (spec external review F1.2). Only this one key
# is applied (never `sysctl -p`); a set _SYSCTL_BIN runs without sudo, as in the
# floor step. <seam_name> names the caller's conf seam variable when set, else empty.
# Spec: docs/superpowers/specs/2026-11-25-perf-event-paranoid-ceiling-design.md
# Args: <label> <key> <ceiling> <conf> <proc> <seam_name>
_sysctl_ceiling_step() {
  local _label="${1}" _key="${2}" _ceiling="${3}" _conf="${4}" _proc="${5}" _seam_name="${6}"
  local _val="" _wrote=0 _existed=0
  if [[ -e ${_conf} ]]; then
    _existed=1
    if [[ ! -r ${_conf} ]]; then
      printf '%s: %s exists but is unreadable; fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    if _sysctl_conf_has_nontext "${_conf}"; then
      printf '%s: %s holds non-text bytes (control or non-ASCII, e.g. CR, NUL); fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    # Before the parse check: a conf of only other keys is that case, not unparseable.
    if _sysctl_conf_has_other_keys "${_conf}" "${_key}"; then
      printf '%s: %s holds other keys; fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    _val="$(_sysctl_conf_value "${_conf}" "${_key}")"
    if [[ ! ${_val} =~ ^[0-9]+$ ]]; then
      printf '%s: %s exists but is unparseable; fix by hand\n' "${_label}" "${_conf}" >&2
      return 1
    fi
  fi

  local _live
  _live="$(_sysctl_read_live "${_proc}")" || {
    printf '%s: live value in %s unreadable or below 0; fix by hand\n' "${_label}" "${_proc}" >&2
    return 1
  }

  if [[ -z ${_val} ]] || ((_val > _ceiling)); then
    _sysctl_conf_write "${_label}" "${_key}" "${_ceiling}" "${_conf}" "${_seam_name}" || return 1
    if [[ ! -r ${_conf} ]]; then
      printf '%s: cannot read back %s\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    local _old="${_val}"
    _val="$(_sysctl_conf_value "${_conf}" "${_key}")"
    if [[ ${_val} != "${_ceiling}" ]]; then
      printf '%s: read-back mismatch (%s)\n' "${_label}" "${_conf}" >&2
      return 1
    fi
    _wrote=1
    if ((_existed == 1)); then
      printf '%s: persisted %s to %s (was %s)\n' "${_label}" "${_ceiling}" "${_conf}" "${_old}"
    else
      printf '%s: conf written (%s)\n' "${_label}" "${_ceiling}"
    fi
  fi

  if ((_live <= _ceiling)); then
    ((_wrote == 1)) || printf '%s: already %s or lower\n' "${_label}" "${_ceiling}"
    return 0
  fi
  if [[ -n ${_SYSCTL_BIN} ]]; then
    "${_SYSCTL_BIN}" -w "${_key}=${_ceiling}" > /dev/null || {
      printf '%s: apply failed (_SYSCTL_BIN set, ran without sudo)\n' "${_label}" >&2
      return 1
    }
  else
    sudo sysctl -w "${_key}=${_ceiling}" > /dev/null || {
      printf '%s: apply failed\n' "${_label}" >&2
      return 1
    }
  fi
  printf '%s: applied\n' "${_label}"
}

# Install the packages named in a list file, skipping comments and blank lines.
# A missing list is a failure; a list with no packages is not (xargs -r then
# runs nothing). The grep|xargs status is read from PIPESTATUS, which the very
# next line must copy: any command in between, `local` included, resets it.
_install_ubuntu_package_list() {
  local _list="$1"
  [[ -r ${_list} ]] || return 1
  grep -vE '^[[:space:]]*(#|$)' "${_list}" | xargs -r sudo DEBIAN_FRONTEND=noninteractive nala install "${APT_CONFFILE_OPTS[@]}" -y
  local -a _ps=("${PIPESTATUS[@]}")
  # grep exits 1 for "no lines selected", which is a legitimate empty list.
  ((_ps[0] <= 1 && _ps[1] == 0))
}

_install_ubuntu_base_packages() {
  local _release _hwe
  if [[ -n ${NOBLE} ]]; then
    _release=2404
    _hwe=linux-generic-hwe-24.04
    printf "Installing hwe, common, and 24.04 packages\\n"
  elif [[ -n ${RESOLUTE} ]]; then
    _release=2604
    _hwe=linux-generic-hwe-26.04
    printf "Installing hwe, common, and 26.04 packages\\n"
  else
    log_error "Unsupported Ubuntu version: ${UBUNTU_VERSION:-unknown}"
    return 1
  fi

  # A failed update is one warning, not a failure: the installs below still
  # work from the cached indexes, and apt names the offending source itself.
  # --error-on=any: without it an unreachable host exits 0 with only W: lines.
  sudo -H apt update --error-on=any || log_warn "base: apt update reported errors (see apt's E:/W: lines above); continuing"

  local -a _failed=()
  sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" --install-recommends "${_hwe}" -y || {
    log_warn "base: hwe kernel failed"
    _failed+=("hwe kernel")
  }
  check_and_install_nala || {
    log_warn "base: nala failed"
    _failed+=("nala")
  }
  # Strip comments/blank lines: xargs -a feeds every line to nala, and a
  # comment token like '--user' aborts the whole install ("No such option").
  _install_ubuntu_package_list ./ubuntu_common_packages.txt || {
    log_warn "base: common list failed"
    _failed+=("common list")
  }
  _install_ubuntu_package_list "./ubuntu_${_release}_packages.txt" || {
    log_warn "base: release list failed"
    _failed+=("release list")
  }
  ((${#_failed[@]} == 0)) || return 2
  return 0
}

# The HAS_SNAP workstation packages, split out of the base step so a flaky
# snap is one failed step rather than a failed base.
_install_ubuntu_workstation() {
  [[ -n ${HAS_SNAP} ]] || return 0
  # rc 1 when either list failed; both are attempted regardless.
  local _ws_rc=0
  printf "Installing workstation packages\\n"
  _install_ubuntu_package_list ./ubuntu_workstation_packages.txt || {
    log_warn "workstation: package list failed"
    _ws_rc=1
  }

  printf "Installing workstation snap packages\\n"
  # Same PIPESTATUS shape as _install_ubuntu_package_list: copy it on the very
  # next line, and read grep's 1 ("no lines selected") as an empty list.
  grep -vE '^[[:space:]]*(#|$)' ./ubuntu_workstation_snap_packages.txt | xargs -r sudo snap install
  local -a _ps=("${PIPESTATUS[@]}")
  ((_ps[0] <= 1 && _ps[1] == 0)) || {
    log_warn "workstation: snap list failed"
    _ws_rc=1
  }
  ((_ws_rc == 0)) || return 1
  return 0
}

# Whether pwsh actually runs, bounded by `timeout` so a hung binary cannot
# block install_ubuntu_packages -- and therefore the whole -t setup/
# -t developer run -- indefinitely. Mirrors _doctor_check_dev_tools's
# identical probe/fallback shape in lib/helpers.sh: an absent `timeout`
# degrades to running the probe unbounded rather than failing outright,
# since every Ubuntu target this runs on ships coreutils by construction --
# the fallback exists for a shim-scoped test PATH, not an expected
# production gap.
_pwsh_probe_runs() {
  local _timeout_bin
  _timeout_bin="$(command -v timeout 2>/dev/null)"
  if [[ -n "${_timeout_bin}" ]]; then
    "${_timeout_bin}" "${_PWSH_PROBE_TIMEOUT:-10}" "${_PWSH_BIN:-pwsh}" -NoProfile -Command exit &>/dev/null
  else
    "${_PWSH_BIN:-pwsh}" -NoProfile -Command exit &>/dev/null
  fi
}

# _ms_verify_deb <deb> -- 0 when the .deb's debsig origin signature
# (_gpgorigin, over debian-binary + control.tar.gz + data.tar.gz) verifies
# against the vendored Microsoft key with the pinned fingerprint, else 1.
# packages-microsoft-prod.deb is installed as root, and Microsoft rewrites it
# in place per release, so a sha256 pin cannot work; the signature can.
# Seams (honoured only under bats): _MS_GPG_BIN, _MS_AR_BIN, _MS_KEY_PATH
# (defaults gpg, ar, the vendored key). Mirrors lib/developer.sh:_aws_verify_zip.
_ms_verify_deb() {
  local _deb="$1" _gpg _ar _key
  # Verifier seams: honoured only under bats, so an exported variable cannot
  # swap in a verifier that always says "good" ahead of a root dpkg -i.
  _gpg="$(_bats_seam "${_MS_GPG_BIN:-}" gpg)"
  _ar="$(_bats_seam "${_MS_AR_BIN:-}" ar)"
  _key="$(_bats_seam "${_MS_KEY_PATH:-}" "${DOTFILES_REPO_ROOT}/keys/microsoft.asc")"
  command -v "${_gpg}" > /dev/null 2>&1 || {
    log_error "gpg not found; cannot verify packages-microsoft-prod.deb"
    return 1
  }
  command -v "${_ar}" > /dev/null 2>&1 || {
    log_error "ar not found (binutils); cannot verify packages-microsoft-prod.deb"
    return 1
  }
  local _abs_deb
  _abs_deb="$(cd "$(dirname "${_deb}")" && pwd)/$(basename "${_deb}")"

  (
    _ring="$(mktemp -d)" || exit 1
    # gpg 2.x leaves gpg-agent and scdaemon bound to the homedir; see
    # _aws_verify_zip. EXIT in a subshell fires once with _ring in scope.
    trap 'gpgconf --homedir "${_ring}" --kill all >/dev/null 2>&1; rm -rf "${_ring}"' EXIT
    # The member list must be exactly the four signed-for members, in order.
    # dpkg reads the FIRST control.tar.* and data.tar.* it meets while `ar x`
    # keeps the LAST of a repeated name, so a genuine signed .deb with an evil
    # data.tar.xz, or evil members ahead of repeated genuine ones, would
    # otherwise verify here and install something else.
    local _members
    _members="$("${_ar}" t "${_abs_deb}" 2> /dev/null | sed 's|/$||' | tr '\n' ' ')"
    case "${_members}" in
      "debian-binary control.tar.gz data.tar.gz _gpgorigin ") ;;
      "debian-binary control.tar.gz data.tar.gz ")
        log_error "packages-microsoft-prod.deb carries no signature (_gpgorigin); not installing"
        exit 1
        ;;
      *)
        log_error "packages-microsoft-prod.deb has unexpected members (${_members% }); not installing"
        exit 1
        ;;
    esac
    mkdir "${_ring}/deb" || exit 1
    # The member list is already known good, so this fails only when extraction
    # itself breaks: an I/O error, or an ar that exits 0 having extracted
    # nothing (Apple's, on GNU member names). cat catches the second.
    { (cd "${_ring}/deb" && "${_ar}" x "${_abs_deb}") &&
      cat "${_ring}/deb/debian-binary" "${_ring}/deb/control.tar.gz" \
        "${_ring}/deb/data.tar.gz" > "${_ring}/signed"; } 2> /dev/null || {
      log_error "could not extract packages-microsoft-prod.deb; not installing"
      exit 1
    }
    "${_gpg}" --homedir "${_ring}" --batch --import "${_key}" \
      > /dev/null 2>&1 || { log_error "could not import ${_key}"; exit 1; }
    "${_gpg}" --homedir "${_ring}" --batch --status-fd 1 \
      --verify "${_ring}/deb/_gpgorigin" "${_ring}/signed" > "${_ring}/status" 2> /dev/null
    # Reject before accepting: VALIDSIG is emitted for a revoked or expired key
    # too, and gpg exits 0 for both.
    if grep -qE '^\[GNUPG:\] (REVKEYSIG|KEYREVOKED|EXPSIG|EXPKEYSIG|KEYEXPIRED)' "${_ring}/status"; then
      log_error "packages-microsoft-prod.deb: Microsoft key revoked or expired; not installing"
      exit 1
    fi
    if ! grep -q "^\[GNUPG:\] VALIDSIG ${MS_GPG_FPR} " "${_ring}/status"; then
      log_error "packages-microsoft-prod.deb signature did not verify against the Microsoft key; not installing"
      exit 1
    fi
    exit 0
  )
}

_install_ubuntu_powershell() {
  # Judge by whether pwsh RUNS, not merely resolves -- a box whose first
  # attempt hit the resolute gap below downloaded and dpkg -i'd the WRONG
  # config, leaving a `pwsh` that resolves via `command -v` but is absent or
  # broken. A presence-only guard would loop forever on that box.
  # A running pwsh is not enough on its own: if the Microsoft keyring or source
  # was deleted after install, apt update fails on that source and only the
  # confmiss reinstall below restores it, so the guard must let it through
  # (spec 2026-10-03 R19; _doctor_check_dpkg_state reports the same state).
  if _pwsh_probe_runs && [[ -z "$(_dpkg_missing_conffiles packages-microsoft-prod)" ]]; then
    printf "pwsh is installed\\n"
    return 0
  fi

  printf "Installing powershell Ubuntu\\n"
  # Microsoft publishes a 26.04 config (HTTP 200) whose `resolute` dist carries
  # ZERO powershell packages -- measured 2026-09-12, against 54 in 24.04/noble.
  # So `apt install powershell` fails with "Unable to locate package" even
  # though every step before it succeeded. Unlike the WARP case
  # the fallback belongs on the CONFIG url, not on a dist codename.
  local _ms_rel="${_MS_CONFIG_REL:-$(lsb_release -rs)}"
  [[ -n "${RESOLUTE:-}" ]] && _ms_rel="24.04"

  # Independent of any pre-existing .deb: a box whose first attempt failed
  # (see above) left a stale/wrong .deb behind, and only a fresh download and
  # a fresh dpkg -i repair it -- measured on `claude`, 2026-09-17. Every step
  # below checks its own exit status, so one broken upstream repository warns
  # and returns 1 rather than aborting the whole bootstrap.
  if ! wget -O "${HOME}"/software_downloads/packages-microsoft-prod.deb \
    "https://packages.microsoft.com/config/ubuntu/${_ms_rel}/packages-microsoft-prod.deb"; then
    log_warn "powershell: wget for packages-microsoft-prod.deb failed; skipping"
    return 1
  fi

  if ! _ms_verify_deb "${HOME}"/software_downloads/packages-microsoft-prod.deb; then
    log_warn "powershell: packages-microsoft-prod.deb failed verification; skipping"
    return 1
  fi

  # --force-confmiss: this package carries only a vendor apt keyring/source, so
  # restoring a conffile the operator deleted is always right here. Without it a
  # deleted keyring stays missing and every later `apt update` fails (measured,
  # spec 2026-10-03-apt-conffile-noninteractive-design.md Decision table).
  # confmiss is used on these archive-setup debs only, nowhere else.
  if ! sudo -H DEBIAN_FRONTEND=noninteractive dpkg -i --force-confdef --force-confold --force-confmiss "${HOME}"/software_downloads/packages-microsoft-prod.deb; then
    log_warn "powershell: dpkg -i packages-microsoft-prod.deb failed; skipping"
    return 1
  fi

  if ! sudo apt update; then
    log_warn "powershell: apt update failed; skipping"
    return 1
  fi

  if ! sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" powershell -y; then
    log_warn "powershell: apt install powershell failed; skipping"
    return 1
  fi

  # apt exits 0 for "powershell is already the newest version" even when the
  # installed binary is broken -- the `claude` failure mode one level out.
  # Re-run the same execution check the guard opened with rather than
  # trusting apt's own exit status for this claim.
  if ! _pwsh_probe_runs; then
    log_warn "powershell: apt install succeeded but pwsh still does not run"
    return 1
  fi

  printf "pwsh is installed\\n"
}

# A Go tree is intact when bin/go is a regular, non-symlink, executable,
# non-empty file in a real directory.
_go_tree_intact() {
  [[ -d $1 && ! -L $1 && -f $1/bin/go && ! -L $1/bin/go && -x $1/bin/go && -s $1/bin/go ]]
}

# Delete <path> when it exists (or is a symlink) and is not an intact tree.
_go_remove_damaged() {
  [[ -e $1 || -L $1 ]] || return 0
  _go_tree_intact "$1" && return 0
  sudo rm -rf "$1"
}

# _go_verify <file> <sha> <source> -- names the real cause; only rc 1 is a mismatch.
_go_verify() {
  local _file="$1" _sha="$2" _src="$3" _rc=0 _actual=""
  _verify_sha256 "${_file}" "${_sha}" || _rc=$?
  case "${_rc}" in
    0) return 0 ;;
    1)
      if _actual="$(sha256sum "${_file}" 2> /dev/null)"; then
        _actual="${_actual%% *}"
      fi
      _sha256_pin_ok "${_actual}" || _actual="unreadable"
      log_warn "go: sha256 mismatch: ${_src} expects ${_sha}, download is ${_actual}"
      ;;
    3) log_warn "go: could not read the download to verify it" ;;
    *) log_warn "go: sha256 check could not run (rc ${_rc})" ;;
  esac
  return 1
}

# Install the pinned Go tarball into /usr/local/go (_GO_INSTALL_ROOT, honoured only under bats). The
# tarball is extracted in a throwaway directory under _DL_TMP_ROOT, chowned to
# root:root (tar ran as the user and a rename keeps ownership), then swapped in.
# The moves are renames only because ~/software_downloads and /usr/local share a
# filesystem on claude and workstation (measured); on a separate /home they
# become copies. Every move's destination is checked absent first instead of
# using `mv -T`, which macOS mv lacks and the test-macos job runs this suite.
# The previous tree is kept as go.old until the new one is in place and is
# restored if the new tree's move fails. The stamp `go` holds the URL and is
# written only after the swap succeeded, so an interrupted run installs again
# next time.
# Returns 0 installed or up to date; 1 on a failed stage (named in a warning).
# Seams, read at call time: _DL_STAMP_DIR, and _GO_INSTALL_ROOT and _DL_TAR_BIN,
# which are honoured only under bats (a root path and the extractor), and
# _GO_SHA256 (overrides the per-arch GO_SHA256_* pin under bats only; empty means unset). The
# owner is hardcoded root:root so an inherited variable cannot choose it.
# No EXIT/RETURN trap (check-lib-exit-traps.sh; shell.md): every path after
# mktemp reaches the explicit sudo rm -rf below.
_install_go_from_tarball() {
  local _root
  _root="$(_bats_seam "${_GO_INSTALL_ROOT:-}" /usr/local)"
  local _stamp="${_DL_STAMP_DIR:-${HOME}/.local/share/dotfiles/installed}/go"
  local _tmp _stage="" _moved=0 _sha="" _src=""

  if [[ -f ${_stamp} && -x ${_root}/go/bin/go && "$(< "${_stamp}")" == "${GO_DOWNLOAD_URL}" ]]; then
    printf 'go: up to date (stamp %s); rm it to force a re-install\n' "${_stamp}"
    return 0
  fi

  # A digest is the trust anchor for a root-installed tree: honour the seam only
  # under bats so an exported variable cannot choose what the download is held to.
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_GO_SHA256:-} ]]; then
    _sha="${_GO_SHA256}"; _src="_GO_SHA256"
  else
    case "${_LINUX_ARCH}" in
      amd64) _sha="${GO_SHA256_AMD64}"; _src="GO_SHA256_AMD64" ;;
      arm64) _sha="${GO_SHA256_ARM64}"; _src="GO_SHA256_ARM64" ;;
    esac
  fi
  if [[ -z ${_src} ]]; then
    log_warn "go: no GO_SHA256_* pin for ${_LINUX_ARCH}; refusing to download"
    return 1
  fi
  if ! _sha256_pin_ok "${_sha}"; then
    log_warn "go: ${_src} is not a 64-hex sha256; refusing to download"
    return 1
  fi

  mkdir -p "${_DL_TMP_ROOT:-${HOME}/software_downloads}" || {
    log_warn "go: workdir failed"
    return 1
  }
  _tmp="$(mktemp -d "${_DL_TMP_ROOT:-${HOME}/software_downloads}/.dl.XXXXXXXX")" || {
    log_warn "go: workdir failed"
    return 1
  }

  if ! wget -O "${_tmp}/go.tgz" "${GO_DOWNLOAD_URL}"; then
    _stage="download"
  elif ! _go_verify "${_tmp}/go.tgz" "${_sha}" "${_src}"; then
    _stage="verify"
  elif ! "$(_bats_seam "${_DL_TAR_BIN:-}" tar)" -xzf "${_tmp}/go.tgz" -C "${_tmp}"; then
    _stage="extract"
  elif ! [[ -f ${_tmp}/go/bin/go && ! -L ${_tmp}/go/bin/go && -s ${_tmp}/go/bin/go ]]; then
    _stage="extract"
  elif ! sudo chown -R root:root "${_tmp}/go"; then
    _stage="chown"
  elif ! _go_remove_damaged "${_root}/go" || ! _go_remove_damaged "${_root}/go.old"; then
    # A damaged tree is never a restore source and would otherwise fail every
    # run without changing anything on disk.
    _stage="swap"
  elif [[ ! -e ${_root}/go && ! -L ${_root}/go && ( -e ${_root}/go.old || -L ${_root}/go.old ) ]] \
    && ! sudo mv "${_root}/go.old" "${_root}/go"; then
    # A previous run's restore failed, so go.old may be the only good copy.
    _stage="restore"
  fi
  if [[ -z ${_stage} ]]; then
    # Reached with go absent or intact (damaged trees were removed above) and
    # go.old absent or intact; beside an intact go, go.old is stale now.
    if [[ -e ${_root}/go ]]; then
      sudo rm -rf "${_root}/go.old" || _stage="swap"
    fi
  fi
  if [[ -z ${_stage} && -e ${_root}/go ]]; then
    if [[ -e ${_root}/go.old || -L ${_root}/go.old ]] || ! sudo mv "${_root}/go" "${_root}/go.old"; then
      _stage="swap"
    else
      _moved=1
    fi
  fi
  if [[ -z ${_stage} ]]; then
    if [[ -e ${_root}/go || -L ${_root}/go ]] || ! sudo mv "${_tmp}/go" "${_root}/go"; then
      _stage="install"
      if [[ ${_moved} -eq 1 ]] \
        && { [[ -e ${_root}/go || -L ${_root}/go ]] || ! sudo mv "${_root}/go.old" "${_root}/go"; }; then
        log_warn "go: could not restore the previous tree; it is at ${_root}/go.old"
      fi
    elif [[ ${_moved} -eq 1 ]]; then
      sudo rm -rf "${_root}/go.old" || log_warn "go: could not remove ${_root}/go.old"
    fi
  fi
  sudo rm -rf "${_tmp}" || log_warn "go: could not remove ${_tmp}"
  if [[ -n ${_stage} ]]; then
    log_warn "go: ${_stage} failed"
    return 1
  fi

  if ! { mkdir -p "$(dirname "${_stamp}")" && printf '%s\n' "${GO_DOWNLOAD_URL}" > "${_stamp}"; } 2> /dev/null; then
    log_warn "go: could not write stamp ${_stamp}; it will be re-installed next run"
  fi
  return 0
}

_install_ubuntu_go() {
  printf "Installing Go Ubuntu\\n"
  # Best effort: the Go install below does not use apt, so a stale index here
  # must not block it (the base step reports apt update failures once).
  sudo -H apt update || :
  _install_go_from_tarball || return 1
  # /usr/local/go/bin reaches PATH only via 6_path.zsh, which interactive zsh
  # alone sources -- so during a provision this probe resolved nothing and
  # printed "go: command not found" twice. Prefer the absolute install path,
  # fall back to PATH so an existing `go` (and the suite's mock) still drives it.
  local _go_bin="${_GO_BIN:-}"
  if [[ -z "${_go_bin}" ]]; then
    local _go_root
    _go_root="$(_bats_seam "${_GO_INSTALL_ROOT:-}" /usr/local)"
    if [[ -x ${_go_root}/go/bin/go ]]; then _go_bin="${_go_root}/go/bin/go"; else _go_bin=go; fi
  fi
  INSTALLED_GO_VER=$("${_go_bin}" version 2>/dev/null | awk '{print $3}' | sed 's/go//g')
  # GO_VER is a series ("1.27") while the toolchain reports a patch ("1.27.1").
  if [[ ${INSTALLED_GO_VER} == "${GO_VER}" || ${INSTALLED_GO_VER} == "${GO_VER}".* ]]; then
    printf "Go %s is installed\\n" "${GO_VER}"
  else
    log_warn "go: version check failed (installed ${INSTALLED_GO_VER:-none}, want ${GO_VER})"
    return 1
  fi
}

# Installs rustup.rs into ~/.cargo when absent, from a version-pinned rustup-init
# whose sha256 is verified BEFORE it is executed (ci.md's third-party binary rule);
# `curl … | sh` satisfies neither half.
#
# --no-modify-path is mandatory, not stylistic: rustup-init edits shell rc files by
# default, and on this fleet ~/.zshrc and ~/.zprofile are symlinks into this repo,
# so an unguarded run writes into the tracked working tree.
#
# Seams exist because every test runs against a fake HOME with no ~/.cargo/bin/rustup,
# so all of them would otherwise enter this path and reach the network — tdd.md E2.
# _RUSTUP_INIT_SHA256 is exposed rather than mocking sha256sum: there is no sha256sum
# mock, and supplying the expected digest keeps the real check running so a mismatch
# is genuinely exercised instead of stubbed away. It is honoured only under bats.
_install_rustup_rs() {
  local _cargo_bin="${_OVERRIDE_CARGO_BIN_DIR:-${HOME}/.cargo/bin}"
  if [[ -x "${_cargo_bin}/rustup" ]]; then
    return 0
  fi

  # Match on the machine type, normalising Apple's `arm64` to the kernel name
  # rustup publishes under. macOS never reaches this in production (the caller is
  # HAS_RUST + Ubuntu gated), but the bats suite runs on the Studio, and a case
  # statement that fails closed on the developer's own arch makes the suite
  # unrunnable locally for a reason that has nothing to do with the code.
  local _sha _shavar _machine
  _machine="$(uname -m)"
  case "${_machine}" in
    x86_64 | amd64)
      _sha="${RUSTUP_INIT_SHA256_X86_64}"
      _shavar="RUSTUP_INIT_SHA256_X86_64"
      ;;
    aarch64 | arm64)
      _sha="${RUSTUP_INIT_SHA256_AARCH64}"
      _shavar="RUSTUP_INIT_SHA256_AARCH64"
      ;;
    *)
      log_error "no pinned rustup-init sha256 for ${_machine} — refusing an unverified download"
      return 1
      ;;
  esac
  # Trust anchor for an executed download: honour the seam only under bats.
  if [[ -n "${BATS_TEST_TMPDIR:-}" && -n "${_RUSTUP_INIT_SHA256:-}" ]]; then
    _sha="${_RUSTUP_INIT_SHA256}"
    _shavar="_RUSTUP_INIT_SHA256"
  fi

  # Refuse a bad pin before any download; _verify_sha256 would also return 2,
  # but only after a network fetch.
  if ! _sha256_pin_ok "${_sha}"; then
    log_error "rustup-init: pinned sha256 is not 64 hex chars"
    return 1
  fi

  local _tmp
  _tmp="$(mktemp -d)" || return 1

  if ! curl --proto '=https' --proto-redir '=https' -fsSL -o "${_tmp}/rustup-init" "${_RUSTUP_INIT_URL:-${RUSTUP_INIT_URL}}"; then
    log_error "rustup-init download failed"
    rm -rf "${_tmp}"
    return 1
  fi

  if ! _sha256_check "rustup-init" "${_tmp}/rustup-init" "${_shavar}" "${_sha}" \
    "${_RUSTUP_INIT_URL:-${RUSTUP_INIT_URL}}" "refusing to execute"; then
    rm -rf "${_tmp}"
    return 1
  fi

  chmod +x "${_tmp}/rustup-init" || {
    rm -rf "${_tmp}"
    return 1
  }

  # Execute exactly the file that was just verified; an exported
  # _RUSTUP_INIT_BIN would make the digest check pointless, so honour it only under bats.
  local _init_bin="${_tmp}/rustup-init"
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_RUSTUP_INIT_BIN:-} ]]; then
    _init_bin="${_RUSTUP_INIT_BIN}"
  fi
  if ! "${_init_bin}" -y --no-modify-path; then
    log_error "rustup-init failed"
    rm -rf "${_tmp}"
    return 1
  fi

  rm -rf "${_tmp}"
}

_install_ubuntu_rust() {
  if [[ -n ${HAS_RUST} ]]; then
    printf "Configuring Rust Ubuntu\\n"
    _install_rustup_rs || return 1
    if [[ -f ${HOME}/.cargo/env ]]; then
      . "${HOME}"/.cargo/env
    fi
    # Resolve explicitly rather than calling bare `rustup`: Homebrew also ships a
    # rustup on this fleet and it shadows ~/.cargo/bin on PATH, but brew builds it
    # with self-update compiled out, so `rustup self update` exits 1 there. Bare
    # calls would install the right binary and then not use it.
    local _rustup
    if [[ -x ${HOME}/.cargo/bin/rustup ]]; then
      _rustup="${HOME}/.cargo/bin/rustup"
    elif command -v rustup > /dev/null 2>&1; then
      _rustup="rustup"
    else
      log_warn "rustup not found; skipping Rust configuration"
      return 0
    fi
    # From ${HOME}, so a rust-toolchain.toml in the caller's working directory
    # cannot pick the toolchain these act on (see update_rust, lib/developer.sh).
    (
      cd "${HOME}" || exit 1
      "${_rustup}" self update || exit 1
      "${_rustup}" update || exit 1
      "${_rustup}" component add rust-analyzer || exit 1
    ) || return 1
  fi
}

# Gated on HARDWARE, not on a profile capability. `claude` and `workstation` both
# map to linux_workstation, so a HAS_* flag would fire the driver install on any
# future GPU-less box with that profile, and on WSL2 where the driver lives on the
# Windows side. 10de is NVIDIA's PCI vendor ID.
_nvidia_gpu_present() {
  if [[ -n ${_OVERRIDE_NVIDIA_GPU_PRESENT+x} ]]; then
    return "${_OVERRIDE_NVIDIA_GPU_PRESENT}"
  fi
  lspci -nn 2> /dev/null | grep -qi '\[10de:'
}

# Driver comes from Ubuntu's own repo (nvidia-driver-615-open,
# 615.71.09-0ubuntu0.26.04.2 on resolute), so it needs no third-party source.
# The container toolkit does, and that repo's GPG key is NOT checksum-pinned the
# way rustup-init is -- NVIDIA publishes no digest for it. The mitigation is
# `signed-by=`, which scopes the key to this one repo so it cannot vouch for
# anything else. Weaker than the rustup path, and recorded as a known limitation
# rather than left to look deliberate.
#
# Installing the driver does NOT bind it: nouveau holds the card until a reboot, so
# this warns rather than pretending success. Measured on claude 2026-09-12.
_install_ubuntu_nvidia() {
  if ! _nvidia_gpu_present; then
    return 0
  fi
  printf "Installing NVIDIA driver and container toolkit\\n"

  # -open, never the bare name: on noble and resolute the bare name is an oldlibs
  # transitional that only depends on -open (615 ships no proprietary module).
  # Installing the transitional leaves it as the manual package, so purging it at
  # a series bump hands the real driver to autoremove. Hit by hand 2026-10-11.
  local _driver="nvidia-driver-${NVIDIA_DRIVER_VER}-open"
  # `hi` is held and installed. Matching only `ii` reinstalls a held driver, which
  # apt refuses when a newer candidate exists.
  if ! dpkg -l "${_driver}" 2> /dev/null | grep -q '^[ih]i '; then
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" -y "${_driver}" || return 1
    log_warn "NVIDIA driver installed — reboot required before the nvidia module replaces nouveau"
  elif apt-mark showauto "${_driver}" 2> /dev/null | grep -qx "${_driver}"; then
    # Installed but auto-marked: it arrived as a dependency, of the transitional
    # this function used to install or of an upgrade that moved the series, so
    # purging whatever pulled it in would hand the driver to autoremove.
    sudo -H apt-mark manual "${_driver}" || return 1
  fi

  local _keyring
  _keyring="$(_bats_seam "${_OVERRIDE_NVIDIA_KEYRING:-}" "${NVIDIA_CONTAINER_KEYRING}")"
  local _list
  _list="$(_bats_seam "${_OVERRIDE_NVIDIA_LIST:-}" /etc/apt/sources.list.d/nvidia-container-toolkit.list)"

  if [[ ! -f ${_keyring} ]]; then
    _install_apt_keyring "${NVIDIA_CONTAINER_GPGKEY_URL}" "${_keyring}" "${NVIDIA_CONTAINER_GPG_FPR}" || {
      log_warn "nvidia: keyring: install failed"
      return 1
    }
  fi

  if [[ ! -f ${_list} ]]; then
    # NVIDIA serves no per-release list -- ubuntu26.04 and ubuntu24.04 both 404 while
    # stable/deb returns 200 and is distro-agnostic. Measured 2026-09-12.
    # Fetched, rewritten and installed as three checked stages: in a pipe the
    # last command's status masks a failed fetch and an empty list gets written.
    local _ltmp
    _ltmp="$(mktemp -d "${_APT_KEY_TMP_ROOT:-${TMPDIR:-/tmp}}/nvidia-list.XXXXXXXX")" || return 1
    # shellcheck disable=SC2024 # the redirect is read by the invoking user on purpose: the throwaway dir is user-owned and sudo only needs the content on stdin
    if ! curl --proto '=https' --proto-redir '=https' -fsSL -o "${_ltmp}/list" "${NVIDIA_CONTAINER_LIST_URL}" \
      || ! sed "s#deb https://#deb [signed-by=${_keyring}] https://#g" "${_ltmp}/list" > "${_ltmp}/list.signed" \
      || ! sudo -H tee "${_list}" < "${_ltmp}/list.signed" > /dev/null; then
      log_warn "nvidia: container toolkit source list failed"
      rm -rf "${_ltmp}"
      return 1
    fi
    rm -rf "${_ltmp}"
    sudo -H apt update || return 1
  fi

  if ! dpkg -l nvidia-container-toolkit 2> /dev/null | grep -q '^[ih]i '; then
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" -y nvidia-container-toolkit || return 1
  fi

  # Installing the toolkit does NOT register it with docker. Measured on claude
  # 2026-09-12: with nvidia-container-toolkit 1.20.0 installed, `docker run --gpus
  # all` still failed `AMD CDI spec not found` -- an AMD-named error for a missing
  # NVIDIA runtime, which misdirects whoever reads it next. workstation had been
  # configured by hand and so never surfaced the gap.
  #
  # `runtime configure` merges rather than overwrites: verified with --dry-run
  # against a daemon.json already carrying exec-opts, which survived.
  #
  # Restart only when the config actually changed -- these boxes run GitHub
  # runners, and bouncing docker on every provision would kill a live job.
  local _daemon
  _daemon="$(_docker_nvidia_daemon_json_path)"
  local _before _after
  _before="$(sudo -H cat "${_daemon}" 2> /dev/null || true)"
  sudo -H nvidia-ctk runtime configure --runtime=docker || return 1
  _after="$(sudo -H cat "${_daemon}" 2> /dev/null || true)"
  if [[ ${_before} != "${_after}" ]]; then
    sudo -H systemctl restart docker || return 1
  fi
}

# Path resolvers for the docker paths that reach sudo mkdir/rm/tee/cat as root.
# Each honours its test seam only under bats (BATS_TEST_TMPDIR non-empty), so an
# exported variable cannot choose where root reads or writes; tests that run
# with BATS_TEST_TMPDIR blank override these functions with fixture paths.
_docker_keyring_path() {
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    printf '%s\n' "${_DOCKER_KEYRING:-/etc/apt/keyrings/docker.asc}"
  else
    printf '%s\n' "/etc/apt/keyrings/docker.asc"
  fi
}

_docker_sources_list_path() {
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    printf '%s\n' "${_DOCKER_SOURCES_LIST:-/etc/apt/sources.list.d/docker.list}"
  else
    printf '%s\n' "/etc/apt/sources.list.d/docker.list"
  fi
}

_docker_daemon_json_path() {
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    printf '%s\n' "${_DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
  else
    printf '%s\n' "/etc/docker/daemon.json"
  fi
}

# The nvidia step reads daemon.json through sudo cat; its seam is a separate variable.
_docker_nvidia_daemon_json_path() {
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    printf '%s\n' "${_OVERRIDE_DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
  else
    printf '%s\n' "/etc/docker/daemon.json"
  fi
}

_install_ubuntu_docker() {
  [[ -n ${HAS_DOCKER} ]] || return 0
  printf "Installing docker\\n"
  # rc 3 when a core piece failed (docker-ce, docker-ce-cli, containerd.io or
  # daemon.json) -- install_ubuntu_packages skips nvidia on exactly that; rc 1
  # for any other failure (keyring, source, plugins, usermod); 0 otherwise.
  local _core=0 _other=0
  local _keyring _list
  _keyring="$(_docker_keyring_path)"
  _list="$(_docker_sources_list_path)"
  local _pkg
  sudo mkdir -p "$(dirname "${_keyring}")"
  if [[ -f "$(dirname "${_keyring}")/docker.gpg" ]]; then
    sudo rm -f "$(dirname "${_keyring}")/docker.gpg"
  fi
  # A keyring or source failure does not stop the installs below: apt is the
  # authoritative check on whether the repo is usable.
  _install_apt_keyring https://download.docker.com/linux/ubuntu/gpg "${_keyring}" "${DOCKER_GPG_FPR}" || {
    log_warn "docker: keyring: install failed"
    _other=1
  }
  # Same rule as every other apt repo: no source without a non-empty keyring, so
  # a failed fetch cannot leave a signed-by line that breaks every later apt update.
  _write_apt_source_list docker "source list" "${_keyring}" "${_list}" \
    "deb [arch=$(dpkg --print-architecture) signed-by=${_keyring}] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "${VERSION_CODENAME}") stable" \
    || _other=1
  # base owns the update warning; a failed refresh must not mask the install result.
  sudo -H apt update || :
  for _pkg in docker-ce docker-ce-cli containerd.io; do
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" "${_pkg}" -y || {
      log_warn "docker: ${_pkg}: install failed"
      _core=1
    }
  done
  for _pkg in docker-buildx-plugin docker-compose-plugin; do
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" "${_pkg}" -y || {
      log_warn "docker: ${_pkg}: install failed"
      _other=1
    }
  done
  local _daemon_json
  _daemon_json="$(_docker_daemon_json_path)"
  if [[ ! -f ${_daemon_json} ]]; then
    printf "Configuring Docker for cgroup v2\\n"
    # SINGLE-quoted, so the escape is \n and not \\n. Every other printf in
    # this file is double-quoted -- `printf "Docker is installed\\n"` -- where
    # the shell collapses \\ to \ and printf then sees \n and emits a newline.
    # Inside single quotes nothing collapses: printf receives \\n, turns \\
    # into a literal backslash, and the n stays an n. The correct idiom
    # inverts when copied across the quoting boundary, and the result is
    # 46 bytes of valid JSON followed by two bytes of garbage.
    #
    # Measured on claude 2026-09-12: 48 bytes, `dockerd --validate` refusing
    # it with "invalid character '\\' after top-level value". It was latent
    # rather than visible -- dockerd had started before the file was written
    # and never re-read it -- so docker info, systemctl is-active and every
    # functional check passed, and only a cold start would have exposed it.
    # It surfaced when a second daemon (docker-ci) parsed the file on its own
    # cold start and restart-looped.
    if ! printf '{"exec-opts": ["native.cgroupdriver=systemd"]}\n' | \
      sudo tee "${_daemon_json}" > /dev/null; then
      log_warn "docker: daemon.json: write failed"
      _other=1
    fi
    # Write, then prove the artifact is loadable. The escaping bug above was
    # only half the defect: the write had no post-condition, so a file dockerd
    # could not parse looked identical to a good one. dockerd holds whatever
    # config it read at start, so `docker info`, `systemctl is-active` and
    # every functional check keep passing over a broken file -- the only
    # observable is a cold start, which may be days away and will land on
    # whoever reboots rather than on whoever provisioned.
    #
    # dockerd --validate is the authoritative reader and exits non-zero with
    # the parse error. _DOCKER_VALIDATE_BIN seams it for the suite, which runs
    # on macs where dockerd does not exist -- same absolute-binary problem
    # _OVERRIDE_KEYCHAIN_BIN and _AWS_GPG_BIN carry.
    local _docker_validate="dockerd"
    # It is run under `sudo` below, so an exported seam must never choose what
    # runs as root: honour _DOCKER_VALIDATE_BIN only under bats.
    if [[ -n "${BATS_TEST_TMPDIR:-}" ]]; then
      _docker_validate="${_DOCKER_VALIDATE_BIN:-dockerd}"
    fi
    if command -v "${_docker_validate}" > /dev/null 2>&1; then
      if ! sudo "${_docker_validate}" --validate --config-file "${_daemon_json}" > /dev/null 2>&1; then
        log_error "${_daemon_json} did not validate — refusing to leave a config dockerd cannot parse"
        log_warn "docker: daemon.json: validation failed"
        _core=1
      fi
    else
      # Absent validator is not evidence the file is good. Say so rather than
      # passing silently, which is the shape that let the original bug ship.
      log_warn "dockerd not resolvable — ${_daemon_json} written but NOT validated"
    fi
  fi
  sudo usermod -a -G docker bruce || {
    log_warn "docker: usermod: group add failed"
    _other=1
  }
  if [[ -x $(command -v docker) ]]; then
    printf "Docker is installed\\n"
  fi
  ((_core == 0)) || return 3
  ((_other == 0)) || return 1
  return 0
}

_install_ubuntu_k8s_tools() {
  # rc 1 when any tool failed; each is named in a warning. Every tool is
  # attempted regardless of an earlier failure.
  local _k8s_rc=0
  local _sources
  _sources="$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  local _keyring
  _keyring="$(_bats_seam "${_APT_KEYRINGS_DIR:-}" /etc/apt/keyrings)/kubernetes-apt-keyring.gpg"
  if [[ -n ${HAS_K8S} ]]; then
    printf "Installing kind\\n"
    _install_fetched_binary kind bin kind || {
      log_warn "k8s_tools: kind: install failed"
      _k8s_rc=1
    }
  fi

  # Purge stale baltocdn helm APT source left by pre-PR#155 runs — the repo
  # serves unsigned/NOSPLIT data and has no resolute suite, causing apt update
  # to fail on every subsequent setup run even after the code was fixed.
  # Advisory cleanup: a failure here is not a failed install.
  sudo rm -f "${_sources}/helm-stable-debian.list" 2> /dev/null || true

  # Advisory: the keyring helper's own install reports a real failure.
  sudo mkdir -p "$(dirname "${_keyring}")" || log_warn "k8s_tools: kubectl: keyring directory could not be created"
  _install_apt_keyring "https://pkgs.k8s.io/core:/stable:/${KUBERNETES_VER}/deb/Release.key" "${_keyring}" "${KUBERNETES_GPG_FPR}" || {
    log_warn "k8s_tools: kubectl: keyring install failed"
    _k8s_rc=1
  }
  # A source signed-by a missing keyring would break every later apt update; the
  # helper writes it only when a non-empty keyring exists (a previous one is kept on failure).
  _write_apt_source_list k8s_tools kubectl "${_keyring}" "${_sources}/kubernetes.list" \
    "deb [signed-by=${_keyring}] https://pkgs.k8s.io/core:/stable:/${KUBERNETES_VER}/deb/ /" || _k8s_rc=1
  # base owns the update warning; a failed refresh must not mask the install result.
  sudo -H apt update || :
  sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" kubectl -y || {
    log_warn "k8s_tools: kubectl: install failed"
    _k8s_rc=1
  }

  if [[ -n ${HAS_SNAP} ]]; then
    sudo snap install helm --classic || {
      log_warn "k8s_tools: helm: snap install failed"
      _k8s_rc=1
    }
  fi
  # helm and kustomize on non-snap systems are installed via brew in
  # _install_ubuntu_brew_packages(); no curl installer needed here.
  ((_k8s_rc == 0)) || return 1
  return 0
}

# Remove a binary dotfiles used to install into /usr/local/bin, once the apt copy
# (or the decision not to have one) makes it redundant. The stamp is the proof
# dotfiles wrote that path: binary first, then stamp, because a stamp removed
# after a failed binary removal would leave the binary unstamped and so never
# removable again. An unstamped binary is not ours: left alone and named.
# Usage: _hashicorp_retire_stamped <tool> [shadows]   ("shadows" for tools apt now ships)
# Returns 0 nothing to do, removed, or kept; 1 when a removal failed (named).
_hashicorp_retire_stamped() {
  local _tool="$1" _shadows="${2:-}"
  local _stamp="${_DL_STAMP_DIR:-${HOME}/.local/share/dotfiles/installed}/${_tool}"
  local _bin
  _bin="$(_bats_seam "${_DL_BIN_DIR:-}" /usr/local/bin)/${_tool}"
  if [[ -e ${_stamp} ]]; then
    local _had_bin=0
    [[ -e ${_bin} || -L ${_bin} ]] && _had_bin=1
    if ! sudo rm -f "${_bin}"; then
      log_warn "hashicorp: ${_tool}: remove failed (${_bin}; stamp kept so the next run retries)"
      return 1
    fi
    if ! rm -f "${_stamp}"; then
      log_warn "hashicorp: ${_tool}: remove failed (stamp ${_stamp})"
      return 1
    fi
    ((_had_bin == 0)) || printf 'hashicorp: removed %s (installed by dotfiles)\n' "${_bin}"
  elif [[ -e ${_bin} ]]; then
    if [[ -n ${_shadows} ]]; then
      log_warn "hashicorp: ${_bin} was not installed by dotfiles and shadows /usr/bin/${_tool} on PATH; left in place (remove it with: sudo rm ${_bin})"
    else
      log_warn "hashicorp: ${_bin} was not installed by dotfiles; left in place (remove it with: sudo rm ${_bin})"
    fi
  fi
  return 0
}

# apt's own reason for a failed refresh: the first E: line, else the last line.
# Usage: _hashicorp_refresh_why <apt output>
_hashicorp_refresh_why() {
  local _out="$1"
  printf '%s\n' "${_out}" | grep -m1 '^E:' || printf '%s\n' "${_out}" | tail -n 1
}

# The refresh-failed line, without its trailing next action.
# Usage: _hashicorp_refresh_failed_line <rc> <apt output> <install set, joined>
_hashicorp_refresh_failed_line() {
  local _rc="$1" _out="$2" _set="$3"
  printf 'hashicorp: apt-get update failed for apt.releases.hashicorp.com (rc %s): %s; %s not installed (installed copies, if any, untouched)' \
    "${_rc}" "$(_hashicorp_refresh_why "${_out}")" "${_set}"
}

# rc 0 when a W: or E: line of the refresh output names the host together with a
# signature-verification token: the signer is not the one keys/hashicorp.asc holds.
# rc 1 when no line does; rc 2 when the signer parser could not run, so a broken
# parser is never read as "no rotation".
# Usage: _hashicorp_rotation_hint_fires <apt output>
_hashicorp_rotation_hint_fires() {
  local _hosts
  _hosts="$(printf '%s\n' "$1" | _apt_stale_signer_hosts)" || return 2
  cut -f1 <<< "${_hosts}" | command grep -qxF apt.releases.hashicorp.com
}

# The one next action that ends the refresh-failed line.
# Usage: _hashicorp_refresh_next_action <apt output> <codename> <hint fires: 0|1>
_hashicorp_refresh_next_action() {
  local _out="$1" _codename="$2" _hint="$3"
  if ((_hint == 1)); then
    printf '; see the next line'
  elif [[ $(_hashicorp_refresh_why "${_out}") == *"does not have a Release file"* ]]; then
    printf '; the repo returned 404 for %s: if %s is a new release, wait for HashiCorp to publish it; otherwise re-run ./setup_env.sh -t developer' \
      "${_codename}" "${_codename}"
  else
    printf '; re-run ./setup_env.sh -t developer'
  fi
}

# What follows "hashicorp: <tool>: install failed", chosen from apt's stderr.
# Usage: _hashicorp_install_hint <tool> <version> <apt stderr>
_hashicorp_install_hint() {
  local _tool="$1" _ver="$2" _err="$3"
  if [[ ${_err} == *"Version '${_ver}-*' for '${_tool}' was not found"* ]]; then
    printf ' (%s not found in apt.releases.hashicorp.com: HashiCorp has probably not published %s to apt yet (check-versions can pin a release first), so wait and re-run ./setup_env.sh -t developer; if apt.releases.hashicorp.com already lists %s, re-run now, since apt-daily may have deleted this source'"'"'s lists mid-run)' \
      "${_ver}" "${_ver}" "${_ver}"
  elif [[ ${_err} == *"Conflicting values set for option Signed-By"* ]]; then
    printf ' (another source for apt.releases.hashicorp.com names a different signed-by keyring; remove it, this step supplies the source)'
  elif [[ ${_err} == *"Held packages were changed"* ]]; then
    printf ' (%s is held: run sudo apt-mark unhold %s, then re-run)' "${_tool}" "${_tool}"
  else
    printf '; re-run ./setup_env.sh -t developer'
  fi
}

# Name every file apt reads that has a live entry for HashiCorp's repo: such a
# file puts packer and vagrant in apt's configured set, so -t update would move
# them off their pins. Warning only. A one-line file is live on a non-comment
# deb/deb-src line naming the host; a .sources file on a URIs: line naming it
# with every Enabled: line affirmative (field names case-insensitive, as apt
# reads them; a URI on a continuation line is missed, which costs only this warning).
_hashicorp_warn_handwritten_source() {
  local _f
  for _f in "${_APT_SOURCES_LIST:-/etc/apt/sources.list}" \
    "$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"/*.list \
    "$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"/*.sources; do
    [[ -f ${_f} ]] || continue
    if [[ ${_f} == *.sources ]]; then
      # deb822 field names start in column 0; an indented line continues the
      # previous field, so it is neither a URIs: nor an Enabled: field.
      grep -iE '^URIs:' "${_f}" | grep -qF 'apt.releases.hashicorp.com' || continue
      ! grep -iE '^Enabled:' "${_f}" | grep -qviE '^Enabled:[[:space:]]*(yes|true|with|on|enable|1)[[:space:]]*$' || continue
    else
      grep -E '^[[:space:]]*deb(-src)?[[:space:]]' "${_f}" | grep -qF 'apt.releases.hashicorp.com' || continue
    fi
    log_warn "hashicorp: ${_f} also configures apt.releases.hashicorp.com; -t update will move packer and vagrant off their pins until it is removed (this step supplies the source)"
  done
}

# packer and vagrant come from HashiCorp's apt repo through a source file that
# only this step's own two apt-get commands read (-o Dir::Etc::sourcelist=), so
# no other apt run can see it, upgrade from it, or need it held. consul, vault
# and nomad are no longer installed; their stamped copies are removed.
# Seams (honoured only under bats, because root apt trusts what they name):
# _HASHICORP_SOURCE_DIR, _HASHICORP_KEY_PATH, _APT_KEYRINGS_DIR.
# rc 0 when every tool installed or was up to date, else 1 (each failure named).
_install_ubuntu_hashicorp() {
  local _hc_rc=0 _tool _var _ver _dv _status
  local -a _set=()
  local _sdir="/var/lib/dotfiles" _kdir="/usr/share/keyrings" _key="${HASHICORP_KEY_PATH}"
  if [[ -n ${BATS_TEST_TMPDIR:-} ]]; then
    _sdir="${_HASHICORP_SOURCE_DIR:-${_sdir}}"
    _kdir="${_APT_KEYRINGS_DIR:-${_kdir}}"
    _key="${_HASHICORP_KEY_PATH:-${_key}}"
  fi
  local _ring="${_kdir}/hashicorp-archive-keyring.gpg" _list="${_sdir}/hashicorp.list"

  for _tool in consul vault nomad; do
    _hashicorp_retire_stamped "${_tool}" || _hc_rc=1
  done

  for _tool in packer vagrant; do
    if [[ ${_tool} == "vagrant" && ${_LINUX_ARCH} != "amd64" ]]; then
      printf 'hashicorp: vagrant: no %s build; skipped\n' "${_LINUX_ARCH}"
      _hashicorp_retire_stamped vagrant || _hc_rc=1
      continue
    fi
    _var="${_tool^^}_VER"
    _ver="${!_var}"
    # rc 1 and no output is the normal first-install answer, not a failure.
    # shellcheck disable=SC2016 # dpkg-query's own ${...} format syntax, not a shell expansion
    _status="$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "${_tool}" 2> /dev/null)" || _status=""
    _dv="${_status##* }"
    # `hi` is held at that version, which is installed too.
    if [[ ${_status} == [ih]"i "* && ${_dv} == "${_ver}"-* ]]; then
      printf '%s: up to date (%s)\n' "${_tool}" "${_dv}"
      _hashicorp_retire_stamped "${_tool}" shadows || _hc_rc=1
    else
      _set+=("${_tool}")
    fi
  done

  # Nothing to install: no keyring, no source file, no network.
  ((${#_set[@]} > 0)) || return "${_hc_rc}"

  local _brc
  _build_pinned_keyring "${_key}" "${_ring}" "${HASHICORP_GPG_FPR}"
  _brc=$?
  case ${_brc} in
    0) ;;
    1)
      log_warn "hashicorp: ${_key} is not the pinned key (HASHICORP_GPG_FPR ${HASHICORP_GPG_FPR}: not exactly one primary key, or a different fingerprint); removing ${_ring}, nothing installed"
      sudo rm -f "${_ring}" || log_warn "hashicorp: could not remove ${_ring}"
      return 1
      ;;
    *)
      log_warn "hashicorp: could not build ${_ring} from ${_key} (rc ${_brc}); nothing installed"
      return 1
      ;;
  esac

  local _arch _codename
  _arch="$(dpkg --print-architecture 2> /dev/null)"
  if [[ -z ${_arch} ]]; then
    log_warn "hashicorp: cannot determine arch; source not written"
    return 1
  fi
  _codename="$(lsb_release -cs 2> /dev/null)"
  if [[ -z ${_codename} ]]; then
    log_warn "hashicorp: cannot determine codename; source not written"
    return 1
  fi
  sudo install -d -m 0755 "${_sdir}" || {
    log_warn "hashicorp: could not create ${_sdir}"
    return 1
  }
  printf 'deb [arch=%s signed-by=%s] https://apt.releases.hashicorp.com %s main\n' "${_arch}" "${_ring}" "${_codename}" \
    | sudo tee "${_list}" > /dev/null || {
    log_warn "hashicorp: could not write ${_list}"
    return 1
  }

  local _out _rc _joined="${_set[0]}"
  [[ ${#_set[@]} -gt 1 ]] && _joined="${_set[0]} and ${_set[1]}"
  _hashicorp_warn_handwritten_source
  printf 'hashicorp: refreshing apt.releases.hashicorp.com\n'
  # --error-on=any: without it an unreachable host exits 0 with only W: lines.
  # List-Cleanup=0: without it a single-source update deletes every other source's lists.
  _out=$(sudo -H apt-get update --error-on=any \
    -o "Dir::Etc::sourcelist=${_list}" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 2>&1)
  _rc=$?
  if ((_rc != 0)); then
    local _hint=0 _hint_rc=0
    _hashicorp_rotation_hint_fires "${_out}" || _hint_rc=$?
    ((_hint_rc == 0)) && _hint=1
    [[ -n ${_out} ]] && printf '%s\n' "${_out}" >&2
    log_warn "$(_hashicorp_refresh_failed_line "${_rc}" "${_out}" "${_joined}")$(_hashicorp_refresh_next_action "${_out}" "${_codename}" "${_hint}")"
    ((_hint_rc != 2)) || log_warn "hashicorp: could not check the refresh output for a key rotation (the signer parser failed, see above); a rotated key is not ruled out"
    ((_hint == 0)) || log_warn "hashicorp: apt.releases.hashicorp.com is not verified by keys/hashicorp.asc (key rotated or expired, or the host served unsigned data); re-vendor keys/hashicorp.asc from https://apt.releases.hashicorp.com/gpg after verifying it out of band, and if its primary fingerprint changed also edit HASHICORP_GPG_FPR in lib/constants.sh"
    return 1
  fi
  [[ -n ${_out} ]] && printf '%s\n' "${_out}"

  local _err _irc
  for _tool in "${_set[@]}"; do
    _var="${_tool^^}_VER"
    _ver="${!_var}"
    printf 'hashicorp: installing %s %s\n' "${_tool}" "${_ver}"
    { _err=$(sudo -H DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_CONFFILE_OPTS[@]}" \
      -o "Dir::Etc::sourcelist=${_list}" --allow-downgrades "${_tool}=${_ver}-*" 2>&1 1>&3 3>&-); _irc=$?; } 3>&1
    [[ -n ${_err} ]] && printf '%s\n' "${_err}" >&2
    if ((_irc != 0)); then
      log_warn "hashicorp: ${_tool}: install failed$(_hashicorp_install_hint "${_tool}" "${_ver}" "${_err}")"
      _hc_rc=1
      continue
    fi
    _hashicorp_retire_stamped "${_tool}" shadows || _hc_rc=1
  done
  ((_hc_rc == 0)) || return 1
  return 0
}

# Write an apt source list only when its keyring is a non-empty file: a source
# signed-by a missing keyring would break every later apt update. Returns 1 (with a
# warning naming <step>: <tool>) when the keyring is absent or the write fails.
# Usage: _write_apt_source_list <step> <tool> <keyring> <list> <line>
_write_apt_source_list() {
  local _step="$1" _tool="$2" _ring="$3" _list="$4" _line="$5"
  if [[ ! -s ${_ring} ]]; then
    log_warn "${_step}: ${_tool}: source write skipped (no keyring)"
    return 1
  fi
  printf '%s\n' "${_line}" | sudo tee "${_list}" > /dev/null || {
    log_warn "${_step}: ${_tool}: source list write failed"
    return 1
  }
  return 0
}

_install_ubuntu_cloud_tools() {
  # rc 1 when any tool failed; each is named in a warning. Every tool is
  # attempted regardless of an earlier failure.
  local _cloud_rc=0
  local _sources
  _sources="$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  local _keyrings
  _keyrings="$(_bats_seam "${_APT_KEYRINGS_DIR:-}" /usr/share/keyrings)"
  local _ring _list
  if [[ -n ${HAS_DEVTOOLS} ]]; then
    printf "Installing cloudflared\\n"
    local _cf_codename
    _cf_codename="$(lsb_release -cs)"
    # Cloudflare WARP has no Ubuntu 26.04 packages yet; fall back to noble
    [[ -n "${RESOLUTE:-}" ]] && _cf_codename="noble"
    local _cf_sources
    _cf_sources="$(_bats_seam "${_CF_SOURCES_LIST:-}" "${_sources}/cloudflare-client.list")"
    _ring="${_keyrings}/cloudflare-warp-archive-keyring.gpg"
    _install_apt_keyring "https://pkg.cloudflareclient.com/pubkey.gpg" "${_ring}" "${CLOUDFLARE_GPG_FPR}" || {
      log_warn "cloud_tools: cloudflared: keyring install failed"
      _cloud_rc=1
    }
    _write_apt_source_list cloud_tools cloudflared "${_ring}" "${_cf_sources}" \
      "deb [signed-by=${_ring}] https://pkg.cloudflareclient.com/ ${_cf_codename} main" || _cloud_rc=1
    # base owns the update warning; a failed refresh must not mask the install result.
    sudo apt-get update || :
    sudo DEBIAN_FRONTEND=noninteractive apt-get install "${APT_CONFFILE_OPTS[@]}" cloudflare-warp -y || {
      log_warn "cloud_tools: cloudflared: install failed"
      _cloud_rc=1
    }
    if [[ -x $(command -v cloudflared) ]]; then
      printf "cloudflared is installed\\n"
    fi
  fi

  # Teleport is retired. Remove the apt source and keyring an earlier version of this
  # function wrote, so apt stops fetching its repo; outside the HAS_DEVTOOLS guard so
  # a host that lost the capability is cleaned too. The package and ~/.tsh are
  # operator state and are left for a manual uninstall.
  sudo rm -f "${_sources}/teleport.list" \
    "${_sources}"/archive_uri-https_deb_releases_teleport_dev_-*.list \
    "${_keyrings}/teleport-pubkey.gpg" \
    || log_warn "could not remove retired teleport apt source/keyring under ${_sources} and ${_keyrings}"

  # azure-cli now comes from linuxbrew (see _install_ubuntu_brew_packages). Remove
  # the legacy Microsoft key and source files an earlier version of this function
  # left behind; the glob stays outside the quotes and an unmatched one is harmless.
  local _apt_sources
  _apt_sources="$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  local _apt_trusted
  _apt_trusted="$(_bats_seam "${_APT_TRUSTED_DIR:-}" /etc/apt/trusted.gpg.d)"
  sudo rm -f "${_apt_trusted}/microsoft.asc.gpg" \
    "${_apt_sources}"/archive_uri-http_packages_microsoft_com_repos_azure-cli_-*.list \
    "${_apt_sources}/packages.microsoft.com_repos_azure-cli.list" \
    "${_apt_sources}/azure-cli.list" \
    || log_warn "could not remove legacy azure-cli apt key/sources under ${_apt_trusted} and ${_apt_sources}"

  printf "Installing gcloud-sdk\\n"
  _ring="${_keyrings}/cloud.google.gpg"
  _list="${_sources}/google-cloud-sdk.list"
  if [[ ! -f ${_list} ]]; then
    _install_apt_keyring "https://packages.cloud.google.com/apt/doc/apt-key.gpg" "${_ring}" "${GOOGLE_CLOUD_GPG_FPR}" || {
      log_warn "cloud_tools: gcloud: keyring install failed"
      _cloud_rc=1
    }
    _write_apt_source_list cloud_tools gcloud "${_ring}" "${_list}" \
      "deb [signed-by=${_ring}] https://packages.cloud.google.com/apt cloud-sdk main" || _cloud_rc=1
  fi
  # base owns the update warning; a failed refresh must not mask the install result.
  sudo apt update || :
  sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" google-cloud-cli -y || {
    log_warn "cloud_tools: gcloud: google-cloud-cli install failed"
    _cloud_rc=1
  }
  sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" google-cloud-cli-app-engine-go -y || {
    log_warn "cloud_tools: gcloud: google-cloud-cli-app-engine-go install failed"
    _cloud_rc=1
  }

  ((_cloud_rc == 0)) || return 1
  return 0
}

# Returns 0 clean, 1 hard failure, 2 partial success with the failed packages named.
# The tri-state mirrors install_git_hooks_all_repos: a bootstrap must not abort
# because one upstream formula was briefly unavailable, but it must not report
# success over a package that never landed either. Before this, every call was
# unchecked and brew_install_formula swallowed its own status -- which is how
# `go-task/tap/go-task` failed with exit 127 on every Linux run since it was added,
# silently, leaving claude without it. Measured 2026-09-12.
_install_ubuntu_brew_packages() {
  local _failed=()
  # Was `install_homebrew` unchecked inside an if/elif, so a fresh box installed brew
  # and then skipped the entire package list for that run. Install, then fall through.
  if ! [ -x "$(command -v brew)" ]; then
    install_homebrew || return 1
  fi
  if ! [ -x "$(command -v brew)" ]; then
    log_error "brew still unavailable after install_homebrew"
    return 1
  fi

  printf "Installing brew packages in Ubuntu\\n"
  brew_update

  local _f
  for _f in \
    argocd bat cargo-nextest cargo-cyclonedx checkov cyclonedx-python git-lfs fzf gh \
    hadolint helm k9s kustomize lazydocker linkerd mongosh mongodb-atlas neovim node \
    pyenv pyenv-virtualenv rbenv ripgrep rustup \
    starship tgenv uv zig zoxide redpanda-data/tap/redpanda \
    git-cliff kcov mdbook bun getagentseal/codeburn/codeburn \
    go-task; do
    # go-task is `go-task`, NOT `go-task/tap/go-task`: the tap-qualified name resolves
    # to a macOS Cask that shells out to /usr/bin/xattr and exits 127 on Linux. Core
    # ships the formula now. Same for `bun` over `oven-sh/bun/bun`, and `codeburn` is
    # only ever the tap-qualified name -- bare `codeburn` resolves to nothing.
    brew_install_formula "${_f}" || _failed+=("${_f}")
  done

  # azure-cli is a cask since homebrew-core migrated it on 2026-10-06. Installing it
  # through brew_install_formula never sees the cask, and a box that kept the old
  # formula stays frozen at its last version with that formula owning `az`.
  brew_install_cask azure-cli || _failed+=(azure-cli)

  # Migration: once the brew az demonstrably runs, drop the apt package it replaces.
  # Gated on dpkg's exact Status line so a config-files-only residue is not re-removed.
  # An empty or failed `brew --prefix` must skip, never fall back to /bin/az: on a
  # merged-usr Ubuntu that IS the apt az, which would "prove" itself and then be removed.
  local _bp _az_probe
  _bp="$(brew --prefix 2> /dev/null)"
  if [[ -n ${_BREW_AZ_BIN:-} || -n ${_bp} ]]; then
    _az_probe="${_BREW_AZ_BIN:-${_bp}/bin/az}"
    if ! _is_system_az_path "${_az_probe}" \
      && "${_az_probe}" version > /dev/null 2>&1 \
      && dpkg -s azure-cli 2> /dev/null | grep -qx 'Status: install ok installed'; then
      sudo DEBIAN_FRONTEND=noninteractive apt-get remove -y azure-cli || _failed+=(azure-cli-apt-remove)
    fi
  fi

  # Homebrew rather than apt deliberately: apt ships shfmt 3.8.0 on noble and
  # 3.12.0 on resolute, against 3.13.1 from brew. A formatter's output is the
  # gate, so version skew across machines would flag files nobody touched.
  brew_install_formula shfmt || _failed+=(shfmt)

  brew_tap_if_missing snyk/tap
  brew_install_formula snyk || _failed+=(snyk)

  # codex is a Cask on Linux as well as macOS, so it needs the cask-aware guard:
  # brew_formula_installed greps `brew list --formula` and would never see it,
  # reinstalling on every run.
  brew_install_cask codex || _failed+=(codex)

  # Ubuntu 26.04 ships uutils coreutils. Before 0.10.0 its `sort -u` collated `py.test` and
  # `pytest` as equal under UTF-8 and dropped one, so pyenv's `versions` command
  # (`libexec/pyenv-versions`), which pipes its name list through `sort`, emits
  # no `pytest` shim and every bare-`pytest` Makefile target breaks. apt cannot
  # make GNU the provider -- build-essential pins coreutils-from-uutils by name
  # -- so the formula is the route. 24.04 and earlier already ship GNU; gate to
  # avoid installing a second copy on machines that do not need it. Measured
  # 2026-09-15.
  if [[ -n ${RESOLUTE} ]]; then
    brew_install_formula coreutils || _failed+=(coreutils)
  fi

  if [[ -n ${HAS_DEVTOOLS} ]]; then
    brew_tap_if_missing gitguardian/tap
    brew_install_formula ggshield || _failed+=(ggshield)
    brew_install_formula claude-code@latest || _failed+=(claude-code@latest)
    if command -v claude &> /dev/null; then
      provision_claude_plugins < /dev/null || _failed+=(claude-plugins)
    fi
  fi

  if [[ -n ${HAS_SNAP} ]]; then
    brew_install_formula ollama || _failed+=(ollama)
  fi

  # Trust third-party taps for Homebrew 6.0 (idempotent; a tap is recorded even when it is not tapped)
  brew trust cloudflare/cloudflare getagentseal/codeburn gitguardian/tap oven-sh/bun redpanda-data/tap snyk/tap || log_warn "brew trust failed: Homebrew refuses formulae and casks from a tap it does not trust"

  if [[ ${#_failed[@]} -gt 0 ]]; then
    log_warn "brew: ${#_failed[@]} package(s) failed: ${_failed[*]}"
    return 2
  fi
}

# True for the apt-packaged az, which on a merged-usr Ubuntu is also what a bare
# /bin/az resolves to; the brew migration must never accept it as the brew az.
_is_system_az_path() {
  [[ $1 == /bin/az || $1 == /usr/bin/az ]]
}

# gpg 2.5 exits 0 when it dearmors a truncated key and still writes bytes, so
# a keyring is judged by its content: it must hold exactly one primary key and
# the fingerprint of that primary key (the fpr: record right after its pub:
# record, never a subkey's) must equal the pin. Returns 0 match, 1 mismatch,
# 2 when the listing failed or showed no usable primary key (gpg missing, junk
# input, a pub: record with no fpr: record after it, or an empty homedir
# argument). <home> is a throwaway gpg homedir the caller owns and removes; an
# empty one would make gpg use the operator's ~/.gnupg. [gpg] is the program a caller
# with its own seam already resolved.
_keyring_has_pinned_fpr() {
  local _ring="$1" _fpr="$2" _home="$3" _gpg="${4:-}" _listing _rc _pubs _primary
  [[ -n ${_home} ]] || return 2
  [[ -n ${_gpg} ]] || _gpg="$(_bats_seam "${_MS_GPG_BIN:-}" gpg)"
  _listing="$("${_gpg}" --homedir "${_home}" --batch --show-keys --with-colons "${_ring}" 2> /dev/null)"
  _rc=$?
  [[ ${_rc} -eq 0 ]] || return 2
  _pubs="$(printf '%s\n' "${_listing}" | grep -c '^pub:')"
  [[ ${_pubs} -ge 1 ]] || return 2
  [[ ${_pubs} -eq 1 ]] || return 1
  _primary="$(printf '%s\n' "${_listing}" | awk -F: '/^pub:/{p=1;next} p&&/^fpr:/{print $10;exit}')"
  [[ -n ${_primary} ]] || return 2
  [[ -n ${_fpr} ]] || return 1
  [[ ${_primary} == "${_fpr}" ]] || return 1
}

# Dearmor <key_file> into a temp dir, verify it holds exactly the pinned key,
# and only then install it at <keyring>. The final path is never modified on
# failure, so a keyring that already works survives a bad fetch: the install
# is staged to <keyring>.new and renamed into place, because GNU install
# unlinks its target before copying.
# Returns 0 installed; 1 the key is not the pinned one (not exactly one primary
# key, or its fingerprint differs); 2 no usable key could be read (gpg failed,
# the input held no key, or a primary key had no fingerprint); 3 a local
# failure (temp dir, staging, install) that left the final path unchanged.
# No EXIT/RETURN trap: scripts/check-lib-exit-traps.sh ratchets `trap ... EXIT`
# in lib/, and a RETURN trap is not function-scoped (shell.md), so every path
# below reaches the single rm -rf instead.
_build_pinned_keyring() {
  local _key="$1" _ring="$2" _fpr="$3" _dir _gpg_rc _rc _gpg
  [[ -n ${_key} && -n ${_ring} && -n ${_fpr} ]] || return 3
  _gpg="$(_bats_seam "${_MS_GPG_BIN:-}" gpg)"
  _dir="$(mktemp -d "${_APT_KEY_TMP_ROOT:-${TMPDIR:-/tmp}}/apt-key.XXXXXXXX")" || return 3
  if ! mkdir -m 700 "${_dir}/home"; then
    rm -rf "${_dir}"
    return 3
  fi
  { "${_gpg}" --dearmor < "${_key}" > "${_dir}/k.gpg"; } 2> /dev/null
  _gpg_rc=$?
  if [[ ${_gpg_rc} -ne 0 ]]; then
    _rc=2
  else
    _keyring_has_pinned_fpr "${_dir}/k.gpg" "${_fpr}" "${_dir}/home"
    _rc=$?
  fi
  if [[ ${_rc} -eq 0 ]]; then
    if ! { sudo install -m 0644 "${_dir}/k.gpg" "${_ring}.new" && sudo mv -f "${_ring}.new" "${_ring}"; }; then
      sudo rm -f "${_ring}.new"
      _rc=3
    fi
  fi
  rm -rf "${_dir}"
  return "${_rc}"
}

# Write only the pinned key of <key_file> to <out>: armored when <out> ends in .asc
# (apt reads the format from the extension), else binary. Exporting it from an empty
# homedir drops every other key, so the result does not depend on gpg --show-keys
# listing all that apt would trust: it lists one key of an armored block followed by a
# binary one. --export also matches a subkey's fingerprint and then writes that
# subkey's primary, so the export itself is checked last.
# Returns 0; 1 the file does not hold the pinned key; 2 no usable key was read.
_export_pinned_key() {
  local _gpg="$1" _key="$2" _out="$3" _fpr="$4" _home="$5" _armor=()
  [[ ${_out} == *.asc ]] && _armor=(--armor)
  "${_gpg}" --homedir "${_home}" --batch --no-autostart --quiet --import < "${_key}" 2> /dev/null || return 2
  "${_gpg}" --homedir "${_home}" --batch --no-autostart ${_armor[@]+"${_armor[@]}"} --export "${_fpr}" > "${_out}" 2> /dev/null || return 2
  [[ -s ${_out} ]] || return 1
  _keyring_has_pinned_fpr "${_out}" "${_fpr}" "${_home}" "${_gpg}"
}

# Primary fingerprints imported into <home>, space-separated, for a refusal message.
_imported_fprs() {
  "$1" --homedir "$2" --batch --no-autostart --with-colons --list-keys 2> /dev/null \
    | awk -F: '/^pub:/{p=1;next} p&&/^fpr:/{printf "%s%s", s, $10; s=" "; p=0}'
}

# Fetch a vendor's apt key and install it only when it is the pinned one. The key is
# extracted in a throwaway dir as the invoking user, then installed 0644 to
# <keyring>.new and renamed over <keyring>. A piped fetch cannot be checked (the
# consumer's status masks curl's). Any failure leaves the existing <keyring> untouched
# and no .new behind.
# Usage: _install_apt_keyring <url> <keyring> <primary fingerprint>
# The fingerprint must be 40 upper-case hex digits: gpg --export with an empty name
# exports every key, and a word would match a user ID.
# Returns 0 installed; 1 on bad arguments or any failed stage (named in a warning).
# gpg is _APT_KEY_GPG_BIN (default gpg), honoured only under bats (_bats_seam):
# it produces the keyring `sudo install` places. No EXIT/RETURN trap, for the reason
# given above _build_pinned_keyring.
_install_apt_keyring() {
  local _url="$1" _ring="$2" _fpr="${3:-}" _dir _src _stage="" _gpg
  [[ -n ${_url} && -n ${_ring} ]] || return 1
  if [[ ! ${_fpr} =~ ^[0-9A-F]{40}$ ]]; then
    log_warn "${_ring}: no pinned fingerprint given for ${_url}; key not fetched"
    return 1
  fi
  _gpg="$(_bats_seam "${_APT_KEY_GPG_BIN:-}" gpg)"
  _dir="$(mktemp -d "${_APT_KEY_TMP_ROOT:-${TMPDIR:-/tmp}}/apt-key.XXXXXXXX")" || return 1
  if ! mkdir -m 700 "${_dir}/home" || ! sudo rm -f "${_ring}.new"; then
    log_warn "${_ring}: stale .new could not be removed, or no temporary directory"
    rm -rf "${_dir}"
    return 1
  fi
  if ! curl --proto '=https' --proto-redir '=https' -fsSL -o "${_dir}/key" "${_url}"; then
    log_warn "${_ring}: key download failed"
    rm -rf "${_dir}"
    return 1
  fi
  _src="${_dir}/ring"
  [[ ${_ring} == *.asc ]] && _src="${_dir}/ring.asc"
  _export_pinned_key "${_gpg}" "${_dir}/key" "${_src}" "${_fpr}" "${_dir}/home"
  case $? in
    0) ;;
    1) _stage="refused: ${_url} does not serve the pinned key ${_fpr} (it serves: $(_imported_fprs "${_gpg}" "${_dir}/home")). If the vendor announced a new key, verify it and change the pin in lib/constants.sh" ;;
    *) _stage="refused: no usable key could be read from ${_url}, or gpg is missing or failed" ;;
  esac
  if [[ -z ${_stage} ]] && ! sudo install -m 0644 "${_src}" "${_ring}.new"; then
    _stage="install failed"
  fi
  if [[ -z ${_stage} ]] && ! sudo mv -f "${_ring}.new" "${_ring}"; then
    _stage="rename failed"
  fi
  rm -rf "${_dir}"
  [[ -z ${_stage} ]] && return 0
  log_warn "${_ring}: key ${_stage}"
  sudo rm -f "${_ring}.new"
  return 1
}

# Print the GitHub release asset URL for a tool at its pinned *_VER.
# Usage: _release_asset_url <kind|yq|shellcheck|gitleaks> <amd64|arm64|darwin-amd64|darwin-arm64>
# The darwin tokens are accepted for gitleaks only.
# Returns 2 for an unknown tool, 3 for an unknown arch or a darwin token on any
# other tool; prints nothing on failure.
_release_asset_url() {
  local _tool="${1:-}" _arch="${2:-}" _sc_arch _gl_arch _gl_os="linux"
  case "${_tool}" in
    kind | yq | shellcheck | gitleaks) ;;
    *) return 2 ;;
  esac
  case "${_arch}" in
    amd64) _sc_arch="x86_64" _gl_arch="x64" ;;
    arm64) _sc_arch="aarch64" _gl_arch="arm64" ;;
    darwin-amd64)
      [[ "${_tool}" == "gitleaks" ]] || return 3
      _gl_os="darwin" _gl_arch="x64"
      ;;
    darwin-arm64)
      [[ "${_tool}" == "gitleaks" ]] || return 3
      _gl_os="darwin" _gl_arch="arm64"
      ;;
    *) return 3 ;;
  esac
  case "${_tool}" in
    kind)
      printf 'https://github.com/kubernetes-sigs/kind/releases/download/v%s/kind-linux-%s\n' "${KIND_VER}" "${_arch}"
      ;;
    yq)
      printf 'https://github.com/mikefarah/yq/releases/download/v%s/yq_linux_%s\n' "${YQ_VER}" "${_arch}"
      ;;
    shellcheck)
      printf 'https://github.com/koalaman/shellcheck/releases/download/v%s/shellcheck-v%s.linux.%s.tar.xz\n' \
        "${SHELLCHECK_VER}" "${SHELLCHECK_VER}" "${_sc_arch}"
      ;;
    gitleaks)
      printf 'https://github.com/gitleaks/gitleaks/releases/download/v%s/gitleaks_%s_%s_%s.tar.gz\n' \
        "${GITLEAKS_VER}" "${GITLEAKS_VER}" "${_gl_os}" "${_gl_arch}"
      ;;
  esac
}

# Print "<VARIABLE> <value>" for a tool's sha256 pin. Explicit case so a grep
# for a pin variable finds its reader.
# Usage: _release_asset_sha <kind|yq|shellcheck|gitleaks> <amd64|arm64|darwin-amd64|darwin-arm64>
# The darwin tokens are accepted for gitleaks only.
# Returns 2 for an unknown tool, 3 for an unknown arch.
_release_asset_sha() {
  local _tool="${1:-}" _arch="${2:-}"
  case "${_tool}" in
    kind | yq | shellcheck | gitleaks) ;;
    *) return 2 ;;
  esac
  case "${_arch}" in
    amd64 | arm64) ;;
    darwin-amd64 | darwin-arm64) [[ "${_tool}" == "gitleaks" ]] || return 3 ;;
    *) return 3 ;;
  esac
  case "${_tool}:${_arch}" in
    kind:amd64) printf '%s %s\n' KIND_SHA256_AMD64 "${KIND_SHA256_AMD64}" ;;
    kind:arm64) printf '%s %s\n' KIND_SHA256_ARM64 "${KIND_SHA256_ARM64}" ;;
    yq:amd64) printf '%s %s\n' YQ_SHA256_AMD64 "${YQ_SHA256_AMD64}" ;;
    yq:arm64) printf '%s %s\n' YQ_SHA256_ARM64 "${YQ_SHA256_ARM64}" ;;
    shellcheck:amd64) printf '%s %s\n' SHELLCHECK_SHA256_AMD64 "${SHELLCHECK_SHA256_AMD64}" ;;
    shellcheck:arm64) printf '%s %s\n' SHELLCHECK_SHA256_ARM64 "${SHELLCHECK_SHA256_ARM64}" ;;
    gitleaks:amd64) printf '%s %s\n' GITLEAKS_SHA256_AMD64 "${GITLEAKS_SHA256_AMD64}" ;;
    gitleaks:arm64) printf '%s %s\n' GITLEAKS_SHA256_ARM64 "${GITLEAKS_SHA256_ARM64}" ;;
    gitleaks:darwin-amd64) printf '%s %s\n' GITLEAKS_SHA256_DARWIN_AMD64 "${GITLEAKS_SHA256_DARWIN_AMD64}" ;;
    gitleaks:darwin-arm64) printf '%s %s\n' GITLEAKS_SHA256_DARWIN_ARM64 "${GITLEAKS_SHA256_DARWIN_ARM64}" ;;
  esac
}

# Fetch a binary into a throwaway dir, verify it, install it last, and stamp
# only after the install succeeds, so an interrupted run leaves the destination
# untouched and the next run fetches again. The stamp is the idempotency check:
# a stamp equal to the expected text plus an executable destination is a skip.
# Usage: _install_fetched_binary <name> <bin|zip|tar> <member> [<dest-name>]
# <member> is the path inside a zip/tar (ignored for bin); <dest-name> defaults
# to <name>.
# URL and sha256 come from _release_asset_url/_release_asset_sha for
# ${_LINUX_ARCH}. An unknown tool, an unknown arch, a pin recorded for another
# version than <NAME>_VER, or a malformed pin is refused (rc 1) before the stamp
# check and any download, so no network call is made on inconsistent constants.
# The download is checked against the pin before extraction; the stamp holds
# "<url> <sha256>", so a refreshed pin forces a reinstall.
# Returns 0 installed, up to date, or kept; 1 on bad arguments, a refusal or a
# failed stage (named in a warning). A stamp that cannot be written warns and
# still returns 0.
# Seams, read at call time: _DL_STAMP_DIR, _DL_TMP_ROOT, and _DL_BIN_DIR,
# _DL_UNZIP_BIN and _DL_TAR_BIN, which are honoured only under bats (a root
# path and the extractors). _FETCHED_URL and _FETCHED_SHA256 replace the URL
# and pin (and skip the _FOR_VER check) but are honoured only under bats, so a
# stray export in an interactive shell cannot swap these tools' pins. No
# EXIT/RETURN trap (check-lib-exit-traps.sh; shell.md): every path below
# reaches an explicit rm -rf.
_install_fetched_binary() {
  local _name _url="" _kind _member _dest_name=""
  local _stamp _bin _tmp _src _stage="" _stamp_text _sha="" _shavar="" _pin_line
  local _upper _forvar _verivar _arch="${_LINUX_ARCH:-}" _rc
  local _args="$*"
  if ! [[ $# -ge 3 && $# -le 4 ]]; then
    log_warn "_install_fetched_binary: bad arguments: ${_args}"
    return 1
  fi
  _name="$1" _kind="$2" _member="$3" _dest_name="${4:-}"
  if [[ -z ${_name} ]] || ! [[ ${_kind} == "bin" || ${_kind} == "zip" || ${_kind} == "tar" ]]; then
    log_warn "_install_fetched_binary: bad arguments: ${_args}"
    return 1
  fi
  _dest_name="${_dest_name:-${_name}}"

  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_FETCHED_URL:-} ]]; then
    _url="${_FETCHED_URL}"
  else
    _url="$(_release_asset_url "${_name}" "${_arch}")"
    _rc=$?
    case "${_rc}" in
      0) ;;
      2)
        log_warn "${_name}: unknown tool"
        return 1
        ;;
      3)
        log_warn "${_name}: no pin for arch '${_arch}'"
        return 1
        ;;
      *) return 1 ;;
    esac
  fi
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_FETCHED_SHA256:-} ]]; then
    _shavar="_FETCHED_SHA256"
    _sha="${_FETCHED_SHA256}"
  else
    _pin_line="$(_release_asset_sha "${_name}" "${_arch}")"
    _rc=$?
    case "${_rc}" in
      0) ;;
      2)
        log_warn "${_name}: unknown tool"
        return 1
        ;;
      3)
        log_warn "${_name}: no pin for arch '${_arch}'"
        return 1
        ;;
      *) return 1 ;;
    esac
    _shavar="${_pin_line%% *}"
    _sha="${_pin_line#* }"
    _upper="${_name^^}"
    _forvar="${_upper}_SHA256_FOR_VER"
    _verivar="${_upper}_VER"
    if [[ ${!_forvar:-} != "${!_verivar:-}" ]]; then
      log_warn "${_name}: repo constants are inconsistent: pins are for ${!_forvar:-}, ${_verivar} is ${!_verivar:-}; fix lib/constants.sh in the repo (scripts/refresh-sha256-pins.sh ${_name})"
      return 1
    fi
  fi
  if ! _sha256_pin_ok "${_sha}"; then
    log_warn "${_name}: ${_shavar} is not a 64-hex sha256; refusing to download"
    return 1
  fi
  _stamp_text="${_url} ${_sha}"
  _stamp="${_DL_STAMP_DIR:-${HOME}/.local/share/dotfiles/installed}/${_name}"
  _bin="$(_bats_seam "${_DL_BIN_DIR:-}" /usr/local/bin)/${_dest_name}"

  if [[ -f ${_stamp} && -x ${_bin} && "$(< "${_stamp}")" == "${_stamp_text}" ]]; then
    printf '%s: up to date (stamp %s); rm it to force a re-install\n' "${_name}" "${_stamp}"
    return 0
  fi

  mkdir -p "${_DL_TMP_ROOT:-${HOME}/software_downloads}" || {
    log_warn "${_name}: workdir failed"
    return 1
  }
  _tmp="$(mktemp -d "${_DL_TMP_ROOT:-${HOME}/software_downloads}/.dl.XXXXXXXX")" || {
    log_warn "${_name}: workdir failed"
    return 1
  }

  if ! wget -O "${_tmp}/dl" "${_url}"; then
    _stage="download"
  elif ! _sha256_check "${_name}" "${_tmp}/dl" "${_shavar}" "${_sha}" "${_url}" \
    "nothing installed, existing binary kept. Re-run; if it repeats at an unchanged version, upstream changed the asset: investigate before scripts/refresh-sha256-pins.sh --accept-changed ${_name}"; then
    _stage="verify"
  elif [[ ${_kind} == "bin" ]]; then
    _src="${_tmp}/dl"
  else
    mkdir -p "${_tmp}/x"
    if [[ ${_kind} == "zip" ]]; then
      "$(_bats_seam "${_DL_UNZIP_BIN:-}" unzip)" -o -q "${_tmp}/dl" -d "${_tmp}/x" || _stage="extract"
    else
      "$(_bats_seam "${_DL_TAR_BIN:-}" tar)" -xzf "${_tmp}/dl" -C "${_tmp}/x" || _stage="extract"
    fi
    _src="${_tmp}/x/${_member}"
  fi
  if [[ -z ${_stage} ]]; then
    printf '%s: sha256 verified\n' "${_name}"
  fi
  # -s alone passes a directory and follows a symlink to any non-empty file.
  if [[ -z ${_stage} ]] && ! [[ -f ${_src} && ! -L ${_src} && -s ${_src} ]]; then
    _stage="extract"
  fi
  # Stage beside the destination and rename over it: a copy that dies midway
  # then leaves a stray .new, never a truncated binary at the destination.
  if [[ -z ${_stage} ]] && ! { sudo install -m 0755 "${_src}" "${_bin}.new" && sudo mv -f "${_bin}.new" "${_bin}"; }; then
    _stage="install"
    sudo rm -f "${_bin}.new" || log_warn "${_name}: could not remove ${_bin}.new"
  fi
  rm -rf "${_tmp}"
  if [[ -n ${_stage} ]]; then
    log_warn "${_name}: ${_stage} failed"
    return 1
  fi

  if ! { mkdir -p "$(dirname "${_stamp}")" && printf '%s\n' "${_stamp_text}" > "${_stamp}"; } 2> /dev/null; then
    log_warn "${_name}: could not write stamp ${_stamp}; it will be re-installed next run"
  fi
  return 0
}

# Own function so tests can drive the edge source logic without also running the
# albert writes that share _install_ubuntu_gui_tools.
_install_ubuntu_edge_source() {
  # The package owns microsoft-edge.sources, but do-release-upgrade can leave it
  # disabled, so existence is not enough: a live one has a URIs: line (an empty or
  # stanza-less file is not a source) and every Enabled: line in it is affirmative.
  # apt reads many spellings of "off" (no, false, 0, off, disable, without), so the
  # rule lists the affirmative values and treats anything else as inert; the
  # harmless direction to err in is a duplicate source. Only a live one retires the
  # bootstrap .list and keyring.
  local _edge_dir
  _edge_dir="$(_bats_seam "${_EDGE_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  local _edge_src="${_edge_dir}/microsoft-edge.sources"
  local _edge_list="${_edge_dir}/microsoft-edge.list"
  local _edge_keyring
  _edge_keyring="$(_bats_seam "${_EDGE_BOOTSTRAP_KEYRING:-}" /usr/share/keyrings/microsoft-edge-bootstrap.gpg)"
  if grep -q '^URIs:' "${_edge_src}" 2> /dev/null \
    && ! grep -iE '^Enabled:' "${_edge_src}" | grep -qviE '^Enabled:[[:space:]]*(yes|true|with|on|enable|1)[[:space:]]*$'; then
    sudo rm -f "${_edge_list}" "${_edge_keyring}"
  else
    local _edge_key _brc
    _edge_key="$(_bats_seam "${_MS_KEY_PATH:-}" "${DOTFILES_REPO_ROOT}/keys/microsoft.asc")"
    _build_pinned_keyring "${_edge_key}" "${_edge_keyring}" "${MS_GPG_FPR}"
    _brc=$?
    if [[ ${_brc} -eq 0 ]]; then
      # Microsoft Edge has no ARM64 Linux build — amd64 only
      printf 'deb [arch=amd64 signed-by=%s] https://packages.microsoft.com/repos/edge stable main\n' "${_edge_keyring}" | sudo tee "${_edge_list}" > /dev/null
    elif [[ ${_brc} -eq 1 ]]; then
      # The key is not the pinned one, so nothing signed by it may stay trusted.
      log_warn "edge: could not build ${_edge_keyring}: ${_edge_key} is not the pinned key (MS_GPG_FPR ${MS_GPG_FPR}: not exactly one primary key, or a different fingerprint); removing the Edge source and keyring"
      sudo rm -f "${_edge_list}" "${_edge_keyring}"
      return 1
    elif [[ -s ${_edge_keyring} ]]; then
      # gpg or a local step failed; _build_pinned_keyring left the keyring it
      # verified on an earlier run untouched, so keep it and any .list it signs.
      local _keep_note="keeping last verified source"
      [[ -e ${_edge_list} ]] || _keep_note="no verified edge source is present"
      log_warn "edge: could not build ${_edge_keyring} (gpg missing or failed, no usable key read from ${_edge_key}, or a local failure); ${_keep_note}"
      return 1
    else
      # No verified keyring to keep: a .list signed by a missing keyring only fails apt.
      log_warn "edge: could not build ${_edge_keyring} (gpg missing or failed, no usable key read from ${_edge_key}, or a local failure); no verified keyring present, writing no Edge source"
      sudo rm -f "${_edge_list}" "${_edge_keyring}"
      return 1
    fi
  fi
}

# Albert's apt source, pinned to ALBERT_GPG_FPR. The key is fetched (OBS extends
# its expiry without changing the fingerprint, so the pin follows an extension)
# and the source is https + signed-by a dedicated keyring rather than a global
# trusted.gpg.d key. Returns 0 installed; 2 anything else. On a fetch failure,
# an unreadable key, or a local keyring failure the last verified source is kept,
# so a network blip does not drop a working source; on a fingerprint mismatch
# both are removed. No EXIT/RETURN trap (check-lib-exit-traps.sh; shell.md): every
# path below reaches the one rm -rf.
_install_ubuntu_albert() {
  local _sources
  _sources="$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  local _keyrings
  _keyrings="$(_bats_seam "${_APT_KEYRINGS_DIR:-}" /usr/share/keyrings)"
  local _trusted
  _trusted="$(_bats_seam "${_APT_TRUSTED_DIR:-}" /etc/apt/trusted.gpg.d)"
  local _list="${_sources}/albert.list"
  local _ring="${_keyrings}/albert-obs.gpg"
  local _release _url _dir _brc _keep_note _fprs _npub _f _gpg
  _gpg="$(_bats_seam "${_MS_GPG_BIN:-}" gpg)"
  _keep_note="keeping last verified source"

  _release="$(lsb_release -rs)"
  printf "Installing Albert Ubuntu %s\\n" "${_release}"
  # Legacy cleanup runs first, before any fetch, so it happens on every path.
  sudo rm -f "${_trusted}/home_manuelschneid3r.gpg" "${_sources}/home:manuelschneid3r.list"
  [[ -e ${_list} ]] || _keep_note="no verified albert source is present yet"

  _url="${_ALBERT_KEY_URL:-https://download.opensuse.org/repositories/home:manuelschneid3r/xUbuntu_${_release}/Release.key}"
  _dir="$(mktemp -d "${_APT_KEY_TMP_ROOT:-${TMPDIR:-/tmp}}/albert-key.XXXXXXXX")" || {
    log_warn "albert: could not create a temp dir for the key from ${_url}"
    return 2
  }

  if ! curl --proto '=https' --proto-redir '=https' -fsSL -o "${_dir}/albert-key.asc" "${_url}"; then
    rm -rf "${_dir}"
    log_warn "albert key fetch failed (${_url}); ${_keep_note}"
    return 2
  fi

  _build_pinned_keyring "${_dir}/albert-key.asc" "${_ring}" "${ALBERT_GPG_FPR}"
  _brc=$?
  case ${_brc} in
    0) ;;
    1)
      # Throwaway homedir: never read or write the operator's GNUPGHOME.
      _fprs=""
      _npub=0
      if mkdir -m 700 "${_dir}/gh"; then
        _fprs="$("${_gpg}" --homedir "${_dir}/gh" --batch --show-keys --with-colons "${_dir}/albert-key.asc" 2> /dev/null \
          | awk -F: '$1 == "pub" {want = 1; next} $1 == "fpr" && want {printf "%s ", $10; want = 0}')"
      fi
      for _f in ${_fprs}; do _npub=$((_npub + 1)); done
      [[ -n ${_fprs} ]] || _fprs="(unreadable)"
      if [[ ${_npub} -gt 1 ]]; then
        log_warn "albert key from ${_url} holds ${_npub} primary keys (${_fprs}), not exactly one; expected ALBERT_GPG_FPR ${ALBERT_GPG_FPR}. Removing the albert source and keyring. Verify the key out of band, then edit ALBERT_GPG_FPR in lib/constants.sh"
      else
        log_warn "albert key from ${_url} is not the pinned key: fetched primary fingerprint ${_fprs} but ALBERT_GPG_FPR is ${ALBERT_GPG_FPR}; removing the albert source and keyring. Verify the new key out of band, then edit ALBERT_GPG_FPR in lib/constants.sh"
      fi
      rm -rf "${_dir}"
      sudo rm -f "${_list}" "${_ring}"
      return 2
      ;;
    2)
      rm -rf "${_dir}"
      log_warn "albert: no key could be read from ${_url}; ${_keep_note}"
      return 2
      ;;
    *)
      rm -rf "${_dir}"
      log_warn "albert: could not install the keyring ${_ring}; ${_keep_note}"
      return 2
      ;;
  esac
  rm -rf "${_dir}"

  if ! printf 'deb [signed-by=%s] https://download.opensuse.org/repositories/home:/manuelschneid3r/xUbuntu_%s/ /\n' "${_ring}" "${_release}" | sudo tee "${_list}" > /dev/null; then
    log_warn "albert: could not write ${_list}"
    return 2
  fi
  sudo -H DEBIAN_FRONTEND=noninteractive apt update
  if ! sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" albert -y; then
    log_warn "albert: apt install albert failed"
    return 2
  fi
  if [[ -x $(command -v albert) ]]; then
    printf "Albert is installed Ubuntu %s\\n" "${_release}"
  fi
  return 0
}

# Superlogical's Rex server from its apt repo. Ubuntu's universe `rex` is an unrelated
# Perl tool, so an apt pin (Superlogical's origin at 1001 for rex, every other `rex` at -1,
# `rex-archive-keyring` from Superlogical's origin at 500 because rex 1.1.0 depends on it,
# then every other package from Superlogical's origin at -1; first specific-form match wins, so the
# order of the two `Package: rex` stanzas is load-bearing) keeps the right package selected. The key is
# fetched live and accepted only when its primary fingerprint is REX_GPG_FPR; nothing
# else is written until it is. The source is refreshed alone (the hashicorp way) with
# --error-on=any so a bad key or an outage fails the step instead of passing silently.
# Seams (honoured only under bats, because root apt trusts what they name):
# _APT_KEYRINGS_DIR, _APT_SOURCES_DIR, _APT_PREFERENCES_DIR, _REX_KEY_URL,
# _REX_TMP_ROOT, _REX_CURL_BIN, _REX_SYSTEMCTL_BIN, _REX_PROC_ROOT.
# Returns 0 installed (a socket or stale-server problem only warns), 1 otherwise, each
# failure named. No EXIT/RETURN trap (check-lib-exit-traps.sh): every path after the
# mktemp reaches the one rm -rf.
_install_ubuntu_rex() {
  local _keyrings _sources _prefs _tmp _url _curl _dir _brc
  _keyrings="$(_bats_seam "${_APT_KEYRINGS_DIR:-}" /etc/apt/keyrings)"
  _sources="$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  _prefs="$(_bats_seam "${_APT_PREFERENCES_DIR:-}" /etc/apt/preferences.d)"
  _tmp="$(_bats_seam "${_REX_TMP_ROOT:-}" "${TMPDIR:-/tmp}")"
  _url="$(_bats_seam "${_REX_KEY_URL:-}" "${REX_KEY_URL}")"
  _curl="$(_bats_seam "${_REX_CURL_BIN:-}" curl)"
  local _ring="${_keyrings}/rex-archive-keyring.gpg"
  local _pin="${_prefs}/rex" _src="${_sources}/rex.sources"

  _dir="$(mktemp -d "${_tmp}/rex-key.XXXXXXXX")" || {
    log_warn "rex: could not create a temp dir for the key from ${_url}"
    return 1
  }
  if ! "${_curl}" --proto '=https' --proto-redir '=https' -fsSL -o "${_dir}/rex-key.asc" "${_url}"; then
    rm -rf "${_dir}"
    log_warn "rex: key fetch failed (${_url}); nothing installed"
    return 1
  fi
  _build_pinned_keyring "${_dir}/rex-key.asc" "${_ring}" "${REX_GPG_FPR}"
  _brc=$?
  rm -rf "${_dir}"
  case ${_brc} in
    0) ;;
    1)
      # An untrusted key means the keyring and source built from the last good one can
      # no longer be vouched for: remove them (as the edge source does) so apt stops
      # trusting a source this run could not verify. The pin stays: without it the
      # next upgrade would make Ubuntu's unrelated Perl rex the candidate over the
      # installed Superlogical build. rc 2 and 3 keep all three.
      sudo rm -f "${_ring}" "${_src}" || log_warn "rex: could not remove ${_ring} and ${_src}"
      log_warn "rex: the key from ${_url} is not the pinned one (REX_GPG_FPR ${REX_GPG_FPR}: not exactly one primary key, or a different fingerprint); removed any existing rex keyring and source (the pin stays, so Ubuntu's rex is not selected), nothing installed. Verify Superlogical's key out of band, then edit REX_GPG_FPR in lib/constants.sh"
      return 1
      ;;
    2)
      log_warn "rex: no key could be read from ${_url}; nothing installed"
      return 1
      ;;
    *)
      log_warn "rex: could not install the keyring ${_ring}; nothing installed"
      return 1
      ;;
  esac

  local _arch
  _arch="$(dpkg --print-architecture 2> /dev/null)"
  if [[ -z ${_arch} ]]; then
    log_warn "rex: cannot determine architecture; pin and source not written"
    return 1
  fi
  # Four stanzas: rex at 1001, every other rex at -1, rex-archive-keyring at 500, then
  # everything else from Superlogical's origin at -1. apt uses the first matching
  # specific-form record (`Package: <name>`): only the two `Package: rex` stanzas are
  # order-sensitive. `Package: rex-archive-keyring` is specific-form too, so it beats the
  # general `Package: *` for that one package only.
  # `Package: *` is general-form, applied to packages no specific record matched, and
  # keeps every other package Superlogical's repo offers from being installed. Each file
  # is staged to .new and renamed, so a failed write never leaves an empty pin or source.
  if ! { printf 'Package: rex\nPin: origin pkgs.superlogical.com\nPin-Priority: 1001\n\nPackage: rex\nPin: release *\nPin-Priority: -1\n\nPackage: rex-archive-keyring\nPin: origin pkgs.superlogical.com\nPin-Priority: 500\n\nPackage: *\nPin: origin pkgs.superlogical.com\nPin-Priority: -1\n' \
    | sudo tee "${_pin}.new" > /dev/null && sudo mv -f "${_pin}.new" "${_pin}"; }; then
    sudo rm -f "${_pin}.new"
    log_warn "rex: could not write ${_pin}"
    return 1
  fi
  if ! { printf 'Types: deb\nURIs: https://pkgs.superlogical.com/rex/apt\nSuites: snapshot\nComponents: main\nArchitectures: %s\nSigned-By: %s\n' \
    "${_arch}" "${_ring}" | sudo tee "${_src}.new" > /dev/null && sudo mv -f "${_src}.new" "${_src}"; }; then
    sudo rm -f "${_src}.new"
    log_warn "rex: could not write ${_src}"
    return 1
  fi

  local _out _rc
  printf 'rex: refreshing pkgs.superlogical.com\n'
  # --error-on=any: without it an unreachable host or a bad key exits 0 with only W: lines.
  # List-Cleanup=0: without it a single-source update deletes every other source's lists.
  _out=$(sudo -H apt-get update --error-on=any \
    -o "Dir::Etc::sourcelist=${_src}" -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 2>&1)
  _rc=$?
  if ((_rc != 0)); then
    [[ -n ${_out} ]] && printf '%s\n' "${_out}" >&2
    log_warn "rex: apt-get update of ${_src} failed (rc ${_rc}); rex not installed. Re-run ./setup_env.sh -t developer once pkgs.superlogical.com is reachable"
    return 1
  fi
  sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" rex -y || {
    log_warn "rex: apt install rex failed"
    return 1
  }

  # The user socket, as the invoking user: sudo would enable it for root's manager.
  local _rundir="${_SYSTEMD_RUN_DIR:-${SYSTEMD_RUN_DIR}}" _sc
  if [[ ! -d ${_rundir} ]]; then
    printf 'rex: socket skipped (no systemd at %s)\n' "${_rundir}"
    return 0
  fi
  _sc="$(_bats_seam "${_REX_SYSTEMCTL_BIN:-}" systemctl)"
  "${_sc}" --user enable --now rex.socket || log_warn "rex: could not enable the user socket (no user bus, for example under su?); run: systemctl --user enable --now rex.socket"
  if _rex_server_stale; then
    log_warn "$(_rex_server_stale_warning)"
  fi
  return 0
}

_install_ubuntu_gui_tools() {
  # Returns albert's own rc when it is non-zero (as before); otherwise 1 when any
  # other sub-install failed, each named in a warning, else 0. Every sub-install
  # is attempted regardless of an earlier failure.
  local _gui_rc=0 _albert_rc=0 _ring _snap
  local _sources
  _sources="$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)"
  local _keyrings
  _keyrings="$(_bats_seam "${_APT_KEYRINGS_DIR:-}" /usr/share/keyrings)"
  if [[ -n ${HAS_DEVTOOLS} ]]; then
    printf "Installing Virtualbox\\n"
    _ring="${_keyrings}/oracle-virtualbox-2016.gpg"
    _install_apt_keyring "https://www.virtualbox.org/download/oracle_vbox_2016.asc" "${_ring}" "${VIRTUALBOX_GPG_FPR}" || {
      log_warn "gui_tools: virtualbox: keyring install failed"
      _gui_rc=1
    }
    # VirtualBox has no ARM64 Linux build — amd64 only
    _write_apt_source_list gui_tools virtualbox "${_ring}" "${_sources}/virtualbox.list" \
      "deb [arch=amd64 signed-by=${_ring}] http://download.virtualbox.org/virtualbox/debian $(. /etc/os-release && echo "$VERSION_CODENAME") contrib" || _gui_rc=1
    # base owns the update warning; a failed refresh must not mask the install result.
    sudo -H apt update || :
    # shellcheck disable=SC2086 # package-name slot: apt install takes a list, and VIRTUALBOX_VER may hold more than one package
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" ${VIRTUALBOX_VER} -y || {
      log_warn "gui_tools: virtualbox: install failed"
      _gui_rc=1
    }
    if [[ -x $(command -v vboxmanage) ]]; then
      printf "Virtualbox is installed\\n"
    fi
  fi

  if [[ -n ${HAS_SNAP} ]]; then
    _install_ubuntu_albert || {
      _albert_rc=$?
      log_warn "gui_tools: albert: install failed"
    }
  fi

  if [[ -n ${HAS_SNAP} ]]; then
    printf "Installing microsoft edge\\n"
    _install_ubuntu_edge_source || {
      log_warn "gui_tools: edge: source setup failed"
      _gui_rc=1
    }
    # base owns the update warning; a failed refresh must not mask the install result.
    sudo -H apt update || :
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" microsoft-edge-stable -y || {
      log_warn "gui_tools: edge: install failed"
      _gui_rc=1
    }
  fi

  if [[ -n ${HAS_SNAP} ]]; then
    printf "snap software with classic option, the other snap packages are installed in ubuntu_workstation_snap_packages.txt\\n"
    for _snap in code slack certbot; do
      sudo snap install "${_snap}" --classic || {
        log_warn "gui_tools: snap ${_snap}: install failed"
        _gui_rc=1
      }
    done
    sudo snap set certbot trust-plugin-with-root=ok || {
      log_warn "gui_tools: snap certbot: trust-plugin-with-root failed"
      _gui_rc=1
    }
    sudo snap install certbot-dns-route53 || {
      log_warn "gui_tools: snap certbot-dns-route53: install failed"
      _gui_rc=1
    }
  fi

  if [[ -n ${HAS_FLATPAK} ]]; then
    printf "Installing Steam via Flatpak\\n"
    sudo flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo || {
      log_warn "gui_tools: steam: flathub remote-add failed"
      _gui_rc=1
    }
    sudo flatpak install flathub com.valvesoftware.Steam -y || {
      log_warn "gui_tools: steam: install failed"
      _gui_rc=1
    }
    # Advisory probe: the message below is informational, not a status.
    if sudo flatpak list | grep -q com.valvesoftware.Steam; then
      printf "Steam is installed\\n"
    fi
  fi
  [[ ${_albert_rc} -ne 0 ]] && return "${_albert_rc}"
  ((_gui_rc == 0)) || return 1
  return 0
}

# Installs a checksum-verified release binary, skipping when the copy already
# in place reports the pinned version. tflint and tfsec share an identical
# pinned-version / per-arch-sha256 / download / verify / extract / install
# sequence -- exactly where a hand copy drops the verify step, so two
# consumers are enough to justify one helper.
#
# Reads <dir>/<name>'s own --version output (dir: the optional 7th argument, else
# _RELEASE_BIN_DIR under bats, else /usr/local/bin),
# never the copy on PATH (shell.md: an absolute-path default is the only
# thing a PATH mock cannot defeat, and here a PATH stub must not satisfy the
# skip check when the target directory is genuinely empty). <version-line-
# regex> is matched as given -- it carries its own ^...$ anchors, because a
# substring match would let an "out of date, latest is X" notice look like
# X is already installed.
#
# sha256sum is never mocked, mirroring _install_rustup_rs above: mocking it
# would make every mismatch case vacuous.
#
# Kinds: raw (the download is the binary), zip (member named <name> at the
# archive root), tarxz and targz (whole archive extracted, then the file named
# <name> found at any depth; siblings such as uvx are never installed), and deb
# (the same, from a package that is unpacked but never installed, so none of its
# scripts run as root and dpkg does not know about it).
# The target directory is created as the invoking user before the writability
# test, so a user-owned directory (e.g. ~/.local/bin) never needs sudo; for an
# existing /usr/local/bin the mkdir -p is a no-op.
_install_pinned_release_binary() {
  local _name="$1" _version="$2" _url="$3" _sha256="$4" _kind="$5" _version_regex="$6"
  local _dir
  _dir="${7:-$(_bats_seam "${_RELEASE_BIN_DIR:-}" /usr/local/bin)}"

  if [[ -x "${_dir}/${_name}" ]]; then
    local _current
    _current="$("${_dir}/${_name}" --version 2>&1)"
    if printf '%s\n' "${_current}" | grep -qE "${_version_regex}"; then
      printf "%s %s already installed\\n" "${_name}" "${_version}"
      return 0
    fi
  fi

  # No trap here, deliberately: scripts/check-lib-exit-traps.sh ratchets every
  # `trap ... EXIT` in lib/*.sh against a hand-maintained allowlist, so this
  # mirrors _install_rustup_rs above instead -- an explicit `rm -rf "${_tmp}"`
  # before every return, rather than a subshell-scoped trap.
  #
  # _RELEASE_TMP_ROOT is a seam, not a convenience: BSD mktemp -d with no
  # template ignores TMPDIR entirely, so a TMPDIR-based assertion is inert on
  # the Studio, where this suite runs. Precedent: _OVERRIDE_RUN_TMPDIR_ROOT in
  # lib/workflows.sh.
  local _tmp
  _tmp="$(mktemp -d "${_RELEASE_TMP_ROOT:-${TMPDIR:-/tmp}}/release-bin.XXXXXXXX")" || return 1

  # A malformed or empty pin must fail closed before the download; see
  # _verify_sha256 (lib/helpers.sh) for why sha256sum cannot be left to decide.
  if ! _sha256_pin_ok "${_sha256}"; then
    log_error "${_name}: pinned sha256 is not 64 hex chars"
    rm -rf "${_tmp}"
    return 1
  fi

  local _artifact="${_tmp}/${_name}.download"
  if ! curl --proto '=https' --proto-redir '=https' -fsSL -o "${_artifact}" "${_url}"; then
    log_error "${_name} download failed"
    rm -rf "${_tmp}"
    return 1
  fi

  if ! _sha256_check "${_name}" "${_artifact}" "pinned sha256" "${_sha256}" "${_url}" \
    "refusing to install"; then
    rm -rf "${_tmp}"
    return 1
  fi

  local _extracted
  case "${_kind}" in
    zip)
      if ! unzip -o -q "${_artifact}" "${_name}" -d "${_tmp}"; then
        log_error "${_name} unzip failed"
        rm -rf "${_tmp}"
        return 1
      fi
      _extracted="${_tmp}/${_name}"
      ;;
    tarxz | targz)
      # Extract the whole archive and then locate the binary by name, rather
      # than naming a member path: shellcheck ships its binary one level down
      # (shellcheck-v0.11.0/shellcheck) and that prefix carries the version, so
      # a hardcoded member path would need editing on every bump. The artifact
      # itself is ${_name}.download, which `-name "${_name}"` cannot match.
      local _tar_flag=-xJf
      [[ "${_kind}" == targz ]] && _tar_flag=-xzf
      if ! tar "${_tar_flag}" "${_artifact}" -C "${_tmp}"; then
        log_error "${_name} tar extraction failed"
        rm -rf "${_tmp}"
        return 1
      fi
      _extracted="$(find "${_tmp}" -type f -name "${_name}" | head -1)"
      if [[ -z "${_extracted}" ]]; then
        log_error "${_name} not found in the extracted archive"
        rm -rf "${_tmp}"
        return 1
      fi
      ;;
    deb)
      # Into its own directory: dpkg-deb -x sets the target's mode from the package.
      if ! dpkg-deb -x "${_artifact}" "${_tmp}/deb"; then
        log_error "${_name} deb extraction failed"
        rm -rf "${_tmp}"
        return 1
      fi
      _extracted="$(find "${_tmp}/deb" -type f -name "${_name}" | head -1)"
      if [[ -z "${_extracted}" ]]; then
        log_error "${_name} not found in the extracted package"
        rm -rf "${_tmp}"
        return 1
      fi
      ;;
    raw)
      _extracted="${_artifact}"
      ;;
    *)
      log_error "unknown release-binary kind for ${_name}: ${_kind}"
      rm -rf "${_tmp}"
      return 1
      ;;
  esac

  # Create the target as the invoking user before the writability test: a
  # missing directory reads as unwritable, and sudo would then write into a
  # user-owned path that does not exist yet. A no-op for an existing directory.
  if ! mkdir -p "${_dir}"; then
    log_error "${_name}: cannot create ${_dir}"
    rm -rf "${_tmp}"
    return 1
  fi

  # Stage beside the destination and rename over it, as _install_fetched_binary
  # does: install(1) unlinks its target before copying, so a copy that failed
  # straight onto it left the tool missing. A failure now leaves the old binary.
  local -a _as=()
  [[ -w "${_dir}" ]] || _as=(sudo)
  if ! { "${_as[@]}" install -m 0755 "${_extracted}" "${_dir}/${_name}.new" \
    && "${_as[@]}" mv -f "${_dir}/${_name}.new" "${_dir}/${_name}"; }; then
    "${_as[@]}" rm -f "${_dir}/${_name}.new" || log_warn "${_name}: could not remove ${_dir}/${_name}.new"
    log_error "${_name} install into ${_dir} failed"
    rm -rf "${_tmp}"
    return 1
  fi

  rm -rf "${_tmp}"
  printf "%s %s installed\\n" "${_name}" "${_version}"
}

_install_ubuntu_shellcheck() {
  [[ -n ${HAS_DEVTOOLS} ]] || return 0
  local _sha _arch
  # NOTE: shellcheck publishes x86_64/aarch64, not the amd64/arm64 spelling
  # _LINUX_ARCH carries, so the two names are mapped rather than interpolated.
  case "${_LINUX_ARCH}" in
    amd64) _sha="${SHELLCHECK_SHA256_AMD64}"; _arch="x86_64" ;;
    arm64) _sha="${SHELLCHECK_SHA256_ARM64}"; _arch="aarch64" ;;
    *)
      log_warn "no pinned shellcheck sha256 for ${_LINUX_ARCH}; skipping"
      return 0
      ;;
  esac
  _install_pinned_release_binary shellcheck "${SHELLCHECK_VER}" \
    "${_SHELLCHECK_URL:-https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VER}/shellcheck-v${SHELLCHECK_VER}.linux.${_arch}.tar.xz}" \
    "${_sha}" tarxz "^version: ${SHELLCHECK_VER//./\\.}$"
}

# Linux entry for the shared pinned uv installer (_install_uv_pinned_for, lib/helpers.sh).
_install_ubuntu_uv_pinned() {
  _install_uv_pinned_for Linux
}

_install_ubuntu_tflint() {
  [[ -n ${HAS_DEVTOOLS} ]] || return 0
  local _sha
  case "${_LINUX_ARCH}" in
    amd64) _sha="${TFLINT_SHA256_AMD64}" ;;
    arm64) _sha="${TFLINT_SHA256_ARM64}" ;;
    *)
      log_warn "no pinned tflint sha256 for ${_LINUX_ARCH}; skipping"
      return 0
      ;;
  esac
  # Trust anchor for a root-installed binary: honour the seam only under bats.
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_TFLINT_SHA256:-} ]]; then
    _sha="${_TFLINT_SHA256}"
  fi
  _install_pinned_release_binary tflint "${TFLINT_VER}" \
    "${_TFLINT_URL:-https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VER}/tflint_linux_${_LINUX_ARCH}.zip}" \
    "${_sha}" zip "^TFLint version ${TFLINT_VER//./\\.}$"
}

_install_ubuntu_tfsec() {
  [[ -n ${HAS_DEVTOOLS} ]] || return 0
  local _sha
  case "${_LINUX_ARCH}" in
    amd64) _sha="${TFSEC_SHA256_AMD64}" ;;
    arm64) _sha="${TFSEC_SHA256_ARM64}" ;;
    *)
      log_warn "no pinned tfsec sha256 for ${_LINUX_ARCH}; skipping"
      return 0
      ;;
  esac
  # Trust anchor for a root-installed binary: honour the seam only under bats.
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_TFSEC_SHA256:-} ]]; then
    _sha="${_TFSEC_SHA256}"
  fi
  _install_pinned_release_binary tfsec "${TFSEC_VER}" \
    "${_TFSEC_URL:-https://github.com/aquasecurity/tfsec/releases/download/v${TFSEC_VER}/tfsec-linux-${_LINUX_ARCH}}" \
    "${_sha}" raw "^v${TFSEC_VER//./\\.}$"
}

# The AWS CLI runs this plugin for `aws ssm start-session`, which `ssh lab` depends on.
_install_ubuntu_session_manager_plugin() {
  [[ -n ${HAS_AWS} ]] || return 0
  local _sha _dir
  case "${_LINUX_ARCH}" in
    amd64) _sha="${SESSION_MANAGER_PLUGIN_SHA256_AMD64}"; _dir="ubuntu_64bit" ;;
    arm64) _sha="${SESSION_MANAGER_PLUGIN_SHA256_ARM64}"; _dir="ubuntu_arm64" ;;
    *)
      log_warn "no pinned session-manager-plugin sha256 for ${_LINUX_ARCH}; skipping"
      return 0
      ;;
  esac
  _install_pinned_release_binary session-manager-plugin "${SESSION_MANAGER_PLUGIN_VER}" \
    "https://s3.amazonaws.com/session-manager-downloads/plugin/${SESSION_MANAGER_PLUGIN_VER}/${_dir}/session-manager-plugin.deb" \
    "${_sha}" deb "^${SESSION_MANAGER_PLUGIN_VER//./\\.}$"
}

# terraform on the Mac and on `workstation` comes from tfenv, not a static
# binary: /usr/local/bin/terraform is a symlink into ~/.tfenv/bin, and
# run_update already `git pull`s ~/.tfenv. _install_pinned_release_binary is
# NOT used here -- installing a standalone terraform binary would silently
# replace that symlink with a regular file and orphan tfenv underneath it.
#
# tfenv-install verifies its download against HashiCorp's SHA256SUMS, which is
# a same-origin check only: it skips PGP verification unless gpg or keybase is
# configured (measured on workstation, libexec/tfenv-install:318-376). That is
# weaker than the in-repo sha256 pins _install_pinned_release_binary uses for
# tflint/tfsec above, and is accepted because it matches how terraform already
# arrives on the Mac and on workstation.
_install_ubuntu_tfenv() {
  [[ -n ${HAS_DEVTOOLS} ]] || return 0

  local _root="${_TFENV_ROOT:-${HOME}/.tfenv}"
  local _links
  _links="$(_bats_seam "${_TFENV_LINK_DIR:-}" /usr/local/bin)"
  # _TFENV_REPO_URL is a test seam honoured only under bats, so an exported value
  # cannot redirect the real clone; `--` keeps a value starting with `-` from
  # being read as a git option (`--upload-pack=` runs a command).
  local _repo="https://github.com/tfutils/tfenv.git"
  if [[ -n ${BATS_TEST_TMPDIR:-} && -n ${_TFENV_REPO_URL:-} ]]; then
    _repo="${_TFENV_REPO_URL}"
  fi

  if [[ ! -d "${_root}" ]]; then
    if ! git clone -- "${_repo}" "${_root}"; then
      log_warn "tfenv clone into ${_root} failed; skipping"
      return 0
    fi
  elif [[ ! -x "${_root}/bin/tfenv" ]]; then
    # ${_root} exists but is not a usable checkout -- an interrupted clone
    # (git self-cleans on an ordinary error exit but not on
    # SIGINT/SIGTERM/timeout/OOM), a stray mkdir, or a damaged checkout. Do
    # NOT re-clone: `git clone` into a non-empty directory fails, so it
    # would not self-heal, and do not auto-delete the directory either --
    # destroying an operator's directory is their call, not ours. Warning
    # and returning before the symlink loop below is what keeps this state
    # from becoming permanent: the loop's own `-L` branch treats an
    # already-correct dangling symlink as done and repairs nothing on every
    # subsequent run, which is what running this while ${_root} is broken
    # would otherwise plant.
    log_warn "${_root} exists but has no usable tfenv entry point; run 'rm -rf ${_root}' and retry"
    return 0
  fi

  local _name _target _link
  for _name in tfenv terraform; do
    _target="${_root}/bin/${_name}"
    _link="${_links}/${_name}"
    if [[ -L "${_link}" ]]; then
      if [[ "$(readlink "${_link}")" != "${_target}" ]]; then
        log_warn "${_link} is a symlink to $(readlink "${_link}"), not ${_target}; leaving it"
      fi
      continue
    fi
    if [[ -e "${_link}" ]]; then
      log_warn "${_link} already exists and is not a tfenv symlink; leaving it"
      continue
    fi
    if [[ -w "${_links}" ]]; then
      ln -s "${_target}" "${_link}" || log_warn "linking ${_link} failed; skipping"
    else
      sudo ln -s "${_target}" "${_link}" || log_warn "linking ${_link} failed; skipping"
    fi
  done

  if [[ ! -f "${_root}/version" ]]; then
    if ! "${_root}/bin/tfenv" install "${TERRAFORM_VER}"; then
      log_warn "tfenv install ${TERRAFORM_VER} failed; skipping"
      return 0
    fi
    if ! "${_root}/bin/tfenv" use "${TERRAFORM_VER}"; then
      log_warn "tfenv use ${TERRAFORM_VER} failed; skipping"
      return 0
    fi
  fi

  return 0
}

_install_ubuntu_misc() {
  # rc 1 when yq, opentofu or the nala install failed; each is
  # named in a warning and the rest are still attempted. dotnet, tflint, tfsec,
  # session-manager-plugin, tfenv and nala autoremove are advisory.
  local _misc_rc=0
  if [[ -n ${HAS_DEVTOOLS} ]]; then
    printf "Installing yq\\n"
    _install_fetched_binary yq bin yq || {
      log_warn "misc: yq: install failed"
      _misc_rc=1
    }
  fi

  if [[ -n ${HAS_DEVTOOLS} ]]; then
    printf "Installing .net10 sdk\\n"
    # 8.0 was dropped entirely on 26.04 resolute -- `apt-cache policy dotnet-sdk-8.0`
    # returns nothing there -- so every provision of that box warned and skipped.
    # 10.0 is stock on both live releases: noble 10.0.112-0ubuntu1~24.04.1 and
    # resolute 10.0.112-0ubuntu1~26.04.1, measured 2026-09-13. The guard stays for
    # whichever release drops 10.0 next.
    sudo -H DEBIAN_FRONTEND=noninteractive apt install "${APT_CONFFILE_OPTS[@]}" dotnet-sdk-10.0 -y || log_warn "dotnet-sdk-10.0 not available on this Ubuntu release; skipping"
  fi

  if [[ -n ${HAS_DEVTOOLS} ]]; then
    # _FORCE_OPENTOFU_INSTALL is a test seam: forces the install path even when
    # tofu is already on PATH, so tests don't depend on host tofu presence.
    # Unset in normal operation — identical to `! command -v tofu`.
    if [[ -n ${_FORCE_OPENTOFU_INSTALL:-} ]] || ! command -v tofu &>/dev/null; then
      printf "Installing opentofu\\n"
      local _tofu_keyrings
      _tofu_keyrings="$(_bats_seam "${_APT_KEYRINGS_DIR:-}" /etc/apt/keyrings)"
      local _tofu_ring="${_tofu_keyrings}/opentofu-archive-keyring.gpg"
      # Advisory: if the directory cannot be made, the keyring install below
      # fails and names the cause.
      sudo mkdir -p "${_tofu_keyrings}" || :
      _install_apt_keyring https://packages.opentofu.org/opentofu/tofu/gpgkey "${_tofu_ring}" "${OPENTOFU_GPG_FPR}" || {
        log_warn "misc: opentofu: keyring install failed"
        _misc_rc=1
      }
      _write_apt_source_list misc opentofu "${_tofu_ring}" "$(_bats_seam "${_APT_SOURCES_DIR:-}" /etc/apt/sources.list.d)/opentofu.list" \
        "deb [signed-by=${_tofu_ring}] https://packages.opentofu.org/opentofu/tofu/any/ any main" || _misc_rc=1
      # base owns the update warning; a failed refresh must not mask the install result.
      sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq || :
      # The package in packages.opentofu.org/opentofu/tofu/any is named `tofu`,
      # not `opentofu` -- its amd64 index carries exactly that one package.
      # Installing `opentofu` failed with "Unable to locate package" on every
      # Ubuntu release, silently, because the `command -v tofu` check below
      # simply never fired. Measured on claude 2026-09-12.
      sudo DEBIAN_FRONTEND=noninteractive apt-get install "${APT_CONFFILE_OPTS[@]}" -y tofu || {
        log_warn "misc: opentofu: install failed"
        _misc_rc=1
      }
      if command -v tofu &>/dev/null; then
        printf "opentofu is installed\\n"
      fi
    else
      printf "opentofu already installed\\n"
    fi
  fi

  # The shellcheck, tflint, tfsec and tfenv installs self-gate on HAS_DEVTOOLS and session-manager-plugin on HAS_AWS; the uv install is gated by this caller. All are advisory.
  _install_ubuntu_shellcheck || log_warn "shellcheck install failed; skipping"
  if [[ -n ${HAS_DEVTOOLS} ]]; then
    _install_ubuntu_uv_pinned || log_warn "pinned uv install failed; skipping"
  fi
  _install_ubuntu_tflint || log_warn "tflint install failed; skipping"
  _install_ubuntu_tfsec || log_warn "tfsec install failed; skipping"
  _install_ubuntu_session_manager_plugin || log_warn "session-manager-plugin install failed; skipping"
  # _install_ubuntu_tfenv always returns 0 (every failure warns internally
  # and returns 0, unlike tflint/tfsec's helper), so this `||` cannot fire
  # today. Kept for parity with the two lines above and as a guard if that
  # contract ever changes.
  _install_ubuntu_tfenv || log_warn "tfenv install failed; skipping"

  check_and_install_nala || {
    log_warn "misc: nala: install failed"
    _misc_rc=1
  }
  # </dev/null: same job-control hang as update_apt_packages in lib/linux_shared.sh.
  sudo -H DEBIAN_FRONTEND=noninteractive nala autoremove -y < /dev/null || log_warn "misc: nala autoremove failed"
  return "${_misc_rc}"
}

[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0
