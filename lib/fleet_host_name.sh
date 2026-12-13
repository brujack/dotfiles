#!/usr/bin/env bash
# The name the ssh key registry (keys/ssh/<name>.<purpose>.pub, written by
# `-t ssh-keys`) and bin/ssh-crypto-audit use for a host. Shared so the two can
# never disagree. bash 3.2 compatible: bin/ssh-crypto-audit sources it and runs on
# stock macOS, so the identity table is read as text, not sourced (it declares
# associative arrays, which bash 3.2 lacks).

# fleet_profile_names <profiles-file>: the keys of PROFILE_MAP, one per line.
fleet_profile_names() {
  awk '
    /^declare -A PROFILE_MAP=\(/ { f = 1; next }
    f && /^\)/ { exit }
    f {
      s = $0
      while (match(s, /\[[^]]+\]/)) {
        print substr(s, RSTART + 1, RLENGTH - 2)
        s = substr(s, RSTART + RLENGTH)
      }
    }
  ' "$1"
}

# fleet_registry_name <host> <profiles-file>: <host> less a trailing -1 (the
# wireless-interface name of the same machine), except when the table lists the
# -1 name and not the bare one: home-1 is a literal hostname. An unreadable table
# falls back to stripping, the rule before the table was consulted.
fleet_registry_name() {
  local host="$1" table="$2" names
  case "${host}" in
    *-1) ;;
    *) printf '%s\n' "${host}"; return 0 ;;
  esac
  if [[ -r "${table}" ]] && names="$(fleet_profile_names "${table}")"; then
    if printf '%s\n' "${names}" | grep -qxF -- "${host}" \
      && ! printf '%s\n' "${names}" | grep -qxF -- "${host%-1}"; then
      printf '%s\n' "${host}"
      return 0
    fi
  fi
  printf '%s\n' "${host%-1}"
}
