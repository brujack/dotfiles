typeset -U path
# for /usr/local includes
if [[ -d /usr/local/bin ]]; then
  path+=('/usr/local/bin')
fi
if [[ -d /usr/local/sbin ]]; then
  path+=('/usr/local/sbin')
fi

# adding in home bin/scripts path
if [[ -d ${HOME}/bin ]]; then
  path+=("${HOME}/bin")
fi
if [[ -d ${HOME}/scripts ]]; then
  path+=("${HOME}/scripts")
fi

if [[ ${MACOS} ]]; then
  if [[ -d /opt/homebrew/bin ]]; then
    path+=('/opt/homebrew/bin')
  fi
  if [[ -d /opt/homebrew/sbin ]]; then
    path+=('/opt/homebrew/sbin')
  fi

  # Homebrew's `make` formula is keg-only; its gnubin dir symlinks `make` to
  # `gmake`, so putting gnubin ahead of everything else resolves plain
  # `make` to GNU 4.x instead of the bundled /usr/bin/make (3.81).
  #
  # Prepend, not path+=: this file's existing idiom is append, which leaves
  # /usr/bin ahead of anything added -- verified this session:
  # `path+=` yields first=/usr/bin; `path=(dir $path)` yields first=.../gnubin.
  # An append here would be inert and would still look correct.
  #
  # Both Homebrew prefixes are tested for existence, never brew --prefix:
  # this file is what puts /opt/homebrew/bin on PATH in the first place, so
  # brew is not guaranteed resolvable here -- and a hardcoded /opt/homebrew
  # would silently no-op on the fleet's one x86_64 mac (ratna, Homebrew at
  # /usr/local, gnubin already present there per
  # docs/superpowers/specs/2026-08-12-gnu-make-4-on-macos-design.md).
  for _gnubin in "${_OVERRIDE_GNUBIN_ARM:-/opt/homebrew/opt/make/libexec/gnubin}" \
                 "${_OVERRIDE_GNUBIN_INTEL:-/usr/local/opt/make/libexec/gnubin}"; do
    [[ -d ${_gnubin} ]] && { path=("${_gnubin}" "${path[@]}"); break }
  done
  unset _gnubin
fi

if [[ ${LINUX} ]]; then
  if [[ -d /opt/local/bin ]]; then
    path+=('/opt/local/bin')
  fi
  if [[ -d /opt/local/sbin ]]; then
    path+=('/opt/local/sbin')
  fi
  if [[ -d /home/linuxbrew/.linuxbrew/bin ]]; then
    path+=('/home/linuxbrew/.linuxbrew/bin')
  fi
  if [[ -d /home/linuxbrew/.linuxbrew/sbin ]]; then
    path+=('/home/linuxbrew/.linuxbrew/sbin')
  fi

  # GNU coreutils ahead of uutils on 26.04. uutils' `sort -u` before 0.10.0 collated `py.test`
  # and `pytest` as equal and dropped one, so pyenv-versions left no `pytest`
  # shim. PREPEND, never `path+=` -- every other entry in this block appends,
  # which lands behind /usr/bin (index 10 on claude) and would be inert while
  # still reading as correct. `typeset -U path` at the top of this file handles
  # the dedup. Measured 2026-09-15.
  #
  # Both expansions are quoted. zsh does not word-split unquoted expansions by
  # default, but `emulate sh`/`emulate ksh` both set SH_WORD_SPLIT and restore
  # it -- and 3_oh_my_zsh.zsh sources 16 third-party plugins upstream of this
  # file, any one of which could emulate. Quoting only the seam is a half-fix:
  # an existing spaced element of $path would still split. The empty-element
  # hazard quoting normally invites is unreachable here -- `:-` guarantees a
  # non-empty value and `[[ -d "" ]]` is false.
  _gnubin_linux="${_OVERRIDE_GNUBIN_LINUX:-/home/linuxbrew/.linuxbrew/opt/coreutils/libexec/gnubin}"
  [[ -d ${_gnubin_linux} ]] && path=("${_gnubin_linux}" "${path[@]}")
  unset _gnubin_linux

  if [[ ${UBUNTU} ]]; then
    if [[ -d /usr/local/go/bin ]]; then
      path+=("/usr/local/go/bin")
    fi
    if [[ -d /snap/bin ]]; then
      path+=('/snap/bin')
    fi
  fi
fi

# Both platforms: `ledger init` links the state-ledger CLI here on every
# machine. It sat in the LINUX arm until 2026-11-02, so macs could not resolve
# `ledger`. Moving it after /usr/local/go/bin and /snap/bin changed no Linux
# resolution: no name exists in both on claude or the 7950X (checked
# 2026-11-02). Must stay after the Linux gnubin block -- the gnubin seam test
# uses this entry as its positive control.
if [[ -d ${HOME}/.local/bin ]]; then
  path+=("${HOME}/.local/bin")
fi
# Docker Desktop's CLI shims. `docker`, `kubectl` and the three credential
# helpers are also symlinked into /usr/local/bin by the installer. Four entries
# are not -- docker-compose, docker-compose-v1, docker-index and com.docker.cli
# (listed 2026-09-10) -- so dropping this entry loses exactly those four.
#
# This lives here rather than in .zprofile, where Docker Desktop's installer
# wrote it. Two reasons. The installer hardcodes an absolute
# /Users/<name>, and .zprofile is symlinked onto six other machines including
# Linux, where that path is meaningless. And a tracked dotfile an installer
# rewrites is drift nobody notices.
#
# The move is a deliberate NARROWING of actor scope: .zshrc.d is sourced by
# .zshrc, so this reaches interactive shells only, while .zprofile reaches
# every login shell and its descendants. The actor that loses it is a
# non-interactive login shell (`zsh -l -c`); cron, launchd and
# `ssh host '<cmd>'` read neither file, so they never had it. Nothing in this
# repo invokes any of the four that way -- lib/linux_ubuntu.sh's install paths
# are Linux and never see ~/.docker/bin -- so the
# narrowing costs nothing here. It is the same mechanism that makes brew
# unreachable to a non-interactive setup_env.sh on the workstation.
#
# Seam, not a bare path: ~/.docker/bin exists on any mac running Docker
# Desktop, so a test for the absent branch would short-circuit on the real
# directory and assert nothing -- the same reason the gnubin overrides above
# exist.
#
# Appended, not prepended, matching what the installer did: /usr/local/bin's
# docker keeps winning, so this changes no existing resolution.
if [[ ${HAS_DOCKER} ]]; then
  _docker_bin="${_OVERRIDE_DOCKER_BIN:-${HOME}/.docker/bin}"
  [[ -d ${_docker_bin} ]] && path+=("${_docker_bin}")
  unset _docker_bin
fi

if [[ -d ${HOME}/.cargo/bin ]]; then
  path+=("${HOME}/.cargo/bin")
fi

# elan (Lean toolchain manager) installs lake, lean and elan here. Appended, as
# for ~/.cargo/bin, so it shadows nothing already resolved.
if [[ -d ${HOME}/.elan/bin ]]; then
  path+=("${HOME}/.elan/bin")
fi

# brew's rustup formula ships ONLY `rustup` in its main bin dir; cargo, rustc,
# rustfmt and rust-analyzer live in $(brew --prefix rustup)/bin, which its own
# caveat tells you to add to PATH. It never creates ~/.cargo/bin, so the guard
# above cannot find them. Measured on claude 2026-09-12: rustup default set,
# `rustup which cargo` resolving, and cargo unreachable by every actor.
#
# brew --prefix is deliberately NOT called here -- this file is what puts brew
# on PATH, so it is not reliably resolvable at this point, and this runs in
# every interactive shell. The prefixes are hardcoded like the gnubin pair.
#
# _OVERRIDE_RUSTUP_BIN REPLACES the candidate list rather than joining it: a
# test pointing the seam at a nonexistent dir must not fall through to a real
# prefix that exists on the machine running the suite.
if [[ -n ${_OVERRIDE_RUSTUP_BIN} ]]; then
  _rustup_candidates=("${_OVERRIDE_RUSTUP_BIN}")
else
  _rustup_candidates=(
    /home/linuxbrew/.linuxbrew/opt/rustup/bin
    /opt/homebrew/opt/rustup/bin
    /usr/local/opt/rustup/bin
  )
fi
for _rustup_bin in "${_rustup_candidates[@]}"; do
  [[ -d ${_rustup_bin} ]] && { path+=("${_rustup_bin}"); break }
done
unset _rustup_bin _rustup_candidates
# for fzf not installed via a package
if [[ -d ${HOME}/.fzf ]]; then
  path+=("${HOME}/.fzf/bin")
fi
export PATH
