# RUBY_VER is a hand-maintained duplicate of lib/constants.sh's value, read by
# the `chruby ${RUBY_VER}` call below. A zsh startup file cannot source the bash
# constants, so the duplication is structural rather than sloppy -- but it does
# drift silently, so bump both together. A GO_VER duplicate sat here too until
# 2026-09-12 and was dead: nothing in any zsh file expanded it, and every real
# ${GO_VER} consumer is bash reading constants.sh.
RUBY_VER="4.0.7"
GITREPOS="${HOME}/git-repos"

# Homebrew prefix, not hostname, answers "is this an ARM mac": the blocks
# below used to enumerate five hostnames (RATNA carried a separate arm for
# Intel), so a new Intel mac meant editing every site that asked the
# question. _OVERRIDE_HOMEBREW_PREFIX_ARM / _OVERRIDE_HOMEBREW_PREFIX_INTEL
# are test seams, same convention as _OVERRIDE_GNUBIN_ARM/_OVERRIDE_GNUBIN_INTEL
# in 6_path.zsh -- production leaves them unset and reads the real prefixes.
#
# One pair for the whole file, one meaning: the seam IS the Homebrew prefix
# (/opt/homebrew, /usr/local), and every consumer below -- CHRUBY_LOC,
# FZF_BASE, and the keychain binary path further down -- derives its path
# from it rather than treating it as a bare existence probe with its own
# hardcoded literal. Two different meanings for the same override variable
# used to coexist here (an "/usr/local/opt" existence probe with a literal
# output vs. a "/usr/local" path prefix an output was built from); a test
# that set the seam once would have exercised two different contracts and
# looked consistent doing it. Unset once, at the very end of the file after
# the interactive keychain block -- not here -- since that block also reads
# these two vars and runs later.
_homebrew_prefix_arm="${_OVERRIDE_HOMEBREW_PREFIX_ARM:-/opt/homebrew}"
_homebrew_prefix_intel="${_OVERRIDE_HOMEBREW_PREFIX_INTEL:-/usr/local}"

if [[ ${MACOS} ]]; then
  if [[ -d ${_homebrew_prefix_arm} ]]; then
    CHRUBY_LOC="${_homebrew_prefix_arm}/opt/chruby/share/"
  elif [[ -d ${_homebrew_prefix_intel} ]]; then
    CHRUBY_LOC="${_homebrew_prefix_intel}/opt/chruby/share"
  fi
fi
if [[ ${LINUX} ]]; then
  CHRUBY_LOC="/usr/local/share"
fi

# for fzf
if [[ -d ${_homebrew_prefix_arm} ]]; then
  export FZF_BASE="${_homebrew_prefix_arm}/bin/fzf"
fi
[ -f ~/.fzf.zsh ] && source ~/.fzf.zsh

# zsh-autosuggestions — self-healing fallback if plugin dir missing
if [[ ! -d ${HOME}/.oh-my-zsh/custom/plugins/zsh-autosuggestions ]]; then
  git clone https://github.com/zsh-users/zsh-autosuggestions ${ZSH_CUSTOM:-~/.oh-my-zsh/custom}/plugins/zsh-autosuggestions
fi

# Preferred editor for local and remote sessions
if [[ -n $SSH_CONNECTION || ${LINUX} ]]; then
  export EDITOR='vim'
  export GIT_EDITOR='vim'
else
  export EDITOR='code'
  export GIT_EDITOR='code'
fi

# export ANSIBLEUSER so that we run as the correct user
export ANSIBLEUSER="ubuntu"

# math-proofs' worker client defaults to http://127.0.0.1:8082, but the Lean
# worker runs only on workstation; the name resolves on every host on the home
# LAN, workstation included, so no host branch is needed. Fully qualified, never
# the bare name: off-LAN a bare name goes through the visited network's search
# domain, while this one has no public record and fails closed. An
# operator-set value wins.
export MATH_PROOFS_WORKER_URL="${MATH_PROOFS_WORKER_URL:-http://workstation.home.conecrazy.ca:8082}"

# setting PSHOME for powershell use
if [[ ${MACOS} ]]; then
  export PSHOME="/usr/local/microsoft/powershell/7/"
fi
if [[ ${LINUX} ]]; then
  export PSHOME="/opt/microsoft/powershell/7/"
fi

# for chruby (macOS) / rbenv (Linux Noble+) setup
if [[ -n ${MACOS} ]]; then
  if [[ -d ${CHRUBY_LOC}/chruby ]]; then
    source ${CHRUBY_LOC}/chruby/chruby.sh
    source ${CHRUBY_LOC}/chruby/auto.sh
    chruby ${RUBY_VER}
  fi
elif [[ -n ${LINUX} ]]; then
  if [[ -n ${NOBLE} ]] || [[ -n ${RESOLUTE} ]]; then
    if [[ ${HAS_DEVTOOLS} ]]; then
      _rbenv_bin="${_OVERRIDE_RBENV_BINARY:-/home/linuxbrew/.linuxbrew/bin/rbenv}"
      if [[ -f ${_rbenv_bin} ]]; then
        eval "$(${_rbenv_bin} init - --no-rehash zsh)"
      fi
    fi
  fi
fi

# zsh options
# Share history between instances
setopt share_history

# Remove unnecessary blanks from history
setopt hist_reduce_blanks

# add in aws creds for terraform and ansible
export AWS_HOME=${HOME}/.aws

# Google Cloud creds are not loaded here: every child of the shell would inherit
# them. Run the command that needs them as `with-gcloud-creds <cmd>` instead
# (2_functions.zsh).

# ansible vault password file
if [[ -f ${HOME}/.ansible_vault_pass.txt ]]; then
  export ANSIBLE_VAULT_PASSWORD_FILE=${HOME}/.ansible_vault_pass.txt
fi

# setup kubectl autocompletion to save typing
if [[ -f /usr/local/bin/kubectl ]]; then
  source <(kubectl completion zsh)
fi

# setup gpg
export GPG_TTY=$(tty)

# for brew zsh-completions
if [[ ${MACOS} ]]; then
  fpath=(/usr/local/share/zsh-completions $fpath)
fi

# for kubeconfig setup
if [[ -f ${HOME}/.kube/config ]]; then
  export KUBECONFIG=${HOME}/.kube/config
fi

# for helm charts
if [[ -d ${HOME}/.helm ]]; then
  export HELM_HOME=${HOME}/.helm
fi

# for gcloud command completion
if [[ ${MACOS} ]]; then
  if [[ ${RATNA} ]]; then
    if [[ -f /usr/local/Caskroom/google-cloud-sdk/latest/google-cloud-sdk/completion.zsh.inc ]]; then
      source '/usr/local/Caskroom/google-cloud-sdk/latest/google-cloud-sdk/completion.zsh.inc'
    fi
  elif [[ ${LAPTOP} ]] || [[ ${STUDIO} ]]; then
    if [[ -f /opt/homebrew/Caskroom/google-cloud-sdk/latest/google-cloud-sdk/path.zsh.inc ]]; then
      source '/opt/homebrew/Caskroom/google-cloud-sdk/latest/google-cloud-sdk/path.zsh.inc'
    fi
    if [[ -f /opt/homebrew/Caskroom/google-cloud-sdk/latest/google-cloud-sdk/completion.zsh.inc ]]; then
      source '/opt/homebrew/Caskroom/google-cloud-sdk/latest/google-cloud-sdk/completion.zsh.inc'
    fi
  fi
fi
if [[ ${UBUNTU} ]]; then
  if [[ -f /usr/share/google-cloud-sdk/completion.zsh.inc ]]; then
    source '/usr/share/google-cloud-sdk/completion.zsh.inc'
  fi
fi
# for ibmcloud command completion
if [[ ${MACOS} ]]; then
  if [[ -d /usr/local/ibmcloud/autocomplete/zsh_autocomplete ]]; then
    source '/usr/local/ibmcloud/autocomplete/zsh_autocomplete'
  fi
fi

# for z fuzzy cd
if [[ -f ${GITREPOS}/z/z.sh ]]; then
  source ${GITREPOS}/z/z.sh
fi

# az command completion
if [[ ${MACOS} ]]; then
  if [[ -f /usr/local/etc/bash_completion.d/az ]]; then
    autoload -U +X bashcompinit && bashcompinit
    source /usr/local/etc/bash_completion.d/az
  fi
fi
if [[ ${LINUX} ]]; then
  if [[ -f /usr/lib64/az/lib/python3.6/site-packages/argcomplete/bash_completion.d/python-argcomplete ]]; then
    autoload -U +X bashcompinit && bashcompinit
    source /usr/lib64/az/lib/python3.6/site-packages/argcomplete/bash_completion.d/python-argcomplete
  fi
fi

# cheat.sh tab completion
fpath=(${HOME}/.zsh.d/ $fpath)

# for keychain ssh key management
#
# Guarded on an interactive shell. keychain starts an ssh-agent that daemonizes,
# reparents to init, and keeps every fd it inherited — including the caller's
# stdout. Sourcing this file non-interactively therefore leaks an agent holding
# whatever pipe the caller was writing to. tests/zshrc.d/unit.bats sources it
# exactly that way to reach the rbenv branch, so on any machine with keychain
# installed the leaked agents pinned the bats output pipe open and `make test`
# ran every test and then hung forever waiting on an EOF that could not arrive.
# Measured 2026-08-16 on the Linux workstation: 16 agents on the suite's pipe,
# 161 accumulated since 2026-07-28. The guard costs nothing in production —
# .zshrc.d is only sourced by interactive shells to begin with.
#
# _OVERRIDE_KEYCHAIN_BIN is a test seam. The keychain paths are absolute, so a
# PATH mock cannot shadow them (shell.md, "an absolute-path default silently
# defeats the stub") — without the seam a regression test here could only fail
# on a machine that has keychain installed, which is neither CI nor macOS.
#
# Seven per-host arms collapsed to a capability test plus one shared key
# list. All six mac arms loaded the same four keys (id_rsa, home, github,
# gitlab) -- home-1's arm read `--eval any home` instead of `--eval home`,
# but keychain has no `any` flag, so that was reading "any" as a (nonexistent)
# key name rather than a deliberate fifth key; dropped as a typo. The Linux
# split (WORKSTATION||CRUNCHER vs. everything else) was just "a known dev
# profile or not", which HAS_DEVTOOLS now expresses directly against
# config/profiles.sh's table -- today only linux_workstation/wsl2_workstation
# (i.e. WORKSTATION/CRUNCHER) carry it, so this is behaviour-preserving for
# every currently-mapped host.
#
# Third, recorded rather than gated: the old MACOS chain had no final
# `else`, so a mac whose hostname misses every legacy var (a guest, or one
# not yet added to config/profiles.sh's PROFILE_MAP) invoked keychain zero
# times. The collapsed arm has no per-host branch left to be absent from, so
# such a mac now loads the github and fleet keys too. Gating this back off
# would mean re-adding an "is this a known profile" branch -- exactly the
# per-host testing this collapse removed -- for a direction (a new mac gets
# its keys instead of silently none) that is arguably the more correct
# behaviour anyway. See tests/zshrc.d/unit.bats, "keychain now loads keys on
# an unmapped mac too".
#
# The binary-path selection used to test RATNA (Intel) vs. everything else
# (ARM) by hostname. It now derives from the same _homebrew_prefix_arm /
# _homebrew_prefix_intel pair the CHRUBY_LOC/FZF_BASE section above already
# computed -- one prefix pair for the whole file, reused here rather than
# recomputed with a second default, so there is exactly one meaning for the
# override seam, not two.
#
# Post-quantum ssh key rollout: keys are chosen per purpose, not per name, and
# loaded in ONE keychain call. `github` purpose: github_rsa if present, else the
# legacy github. `fleet` purpose: fleet_rsa if present, else the legacy id_rsa.
# A Linux host without HAS_DEVTOOLS only needs the fleet purpose. `gitlab` and
# `home` are never loaded any more. --ignore-missing keeps a key absent on this
# host from failing the whole call.
#
# keychain only ADDS keys, so once a new key is in place a still-loaded legacy
# key would keep authenticating as the old identity. Each legacy key whose
# replacement exists (gitlab: always) is therefore removed from the agent, but
# only when its public blob is actually loaded, so a clean agent stays silent.
# _OVERRIDE_SSH_DIR is a test seam for ${HOME}/.ssh.
if [[ -o interactive ]]; then
  _keychain_github=1
  if [[ ${MACOS} ]]; then
    if [[ -d ${_homebrew_prefix_arm} ]]; then
      _keychain="${_OVERRIDE_KEYCHAIN_BIN:-${_homebrew_prefix_arm}/bin/keychain}"
    elif [[ -d ${_homebrew_prefix_intel} ]]; then
      _keychain="${_OVERRIDE_KEYCHAIN_BIN:-${_homebrew_prefix_intel}/bin/keychain}"
    fi
  elif [[ ${LINUX} ]]; then
    _keychain="${_OVERRIDE_KEYCHAIN_BIN:-/usr/bin/keychain}"
    [[ ${HAS_DEVTOOLS} ]] || _keychain_github=
  fi

  if [[ -n ${_keychain} ]]; then
    _keychain_ssh_dir="${_OVERRIDE_SSH_DIR:-${HOME}/.ssh}"
    _keychain_keys=()
    if [[ -n ${_keychain_github} ]]; then
      if [[ -f ${_keychain_ssh_dir}/github_rsa ]]; then
        _keychain_keys+=(github_rsa)
      else
        _keychain_keys+=(github)
      fi
    fi
    if [[ -f ${_keychain_ssh_dir}/fleet_rsa ]]; then
      _keychain_keys+=(fleet_rsa)
    else
      _keychain_keys+=(id_rsa)
    fi
    # Linux: start the agent in its own systemd scope. Otherwise ssh-agent lives
    # in the first Rex pane's cgroup and dies with a rex.service restart (spec
    # 2026-12-22-rex-safe-restart-design, Design section 6, R27). Probe the scope
    # once with `true`: systemd-run --scope returns the child's exit status, so a
    # failing keychain must never be mistaken for a failing scope and re-run.
    # _OVERRIDE_SYSTEMD_RUN_BIN is a test seam.
    _keychain_sysrun="${_OVERRIDE_SYSTEMD_RUN_BIN:-systemd-run}"
    if [[ ${LINUX} ]] && command -v "${_keychain_sysrun}" > /dev/null 2>&1 \
      && "${_keychain_sysrun}" --user --scope --quiet --collect -- true 2> /dev/null; then
      _keychain_out="$("${_keychain_sysrun}" --user --scope --quiet --collect -- "${_keychain}" --eval --ignore-missing "${_keychain_keys[@]}")"
    else
      _keychain_out="$("${_keychain}" --eval --ignore-missing "${_keychain_keys[@]}")"
    fi
    eval "${_keychain_out}"

    # legacy:replacement pairs; an empty replacement means "always remove".
    for _keychain_pair in github:github_rsa id_rsa:fleet_rsa home:fleet_rsa gitlab:; do
      _keychain_legacy="${_keychain_pair%%:*}"
      _keychain_new="${_keychain_pair#*:}"
      [[ -z ${_keychain_new} || -f ${_keychain_ssh_dir}/${_keychain_new} ]] || continue
      [[ -f ${_keychain_ssh_dir}/${_keychain_legacy}.pub ]] || continue
      _keychain_blob="$(awk '{print $2; exit}' "${_keychain_ssh_dir}/${_keychain_legacy}.pub")"
      [[ -n ${_keychain_blob} ]] || continue
      # A stale legacy .pub may be a copy of a key just loaded (home.pub is a
      # copy of id_rsa.pub on some hosts); `ssh-add -d` goes by blob, so
      # removing it would unload the new key. Skip any blob that is loaded.
      _keychain_keep=
      for _keychain_k in "${_keychain_keys[@]}"; do
        [[ -f ${_keychain_ssh_dir}/${_keychain_k}.pub ]] || continue
        [[ "$(awk '{print $2; exit}' "${_keychain_ssh_dir}/${_keychain_k}.pub")" == "${_keychain_blob}" ]] && _keychain_keep=1
      done
      [[ -z ${_keychain_keep} ]] || continue
      if ssh-add -L 2>/dev/null | awk '{print $2}' | command grep -qxF -- "${_keychain_blob}"; then
        ssh-add -d "${_keychain_ssh_dir}/${_keychain_legacy}.pub" >/dev/null 2>&1
      fi
    done
  fi
  unset _keychain _keychain_keys _keychain_github _keychain_ssh_dir _keychain_pair \
    _keychain_legacy _keychain_new _keychain_blob _keychain_keep _keychain_k \
    _keychain_out _keychain_sysrun
fi

# _homebrew_prefix_arm/_homebrew_prefix_intel are read by both the
# CHRUBY_LOC/FZF_BASE block near the top of this file and the keychain block
# just above -- unset once, here, after both have run, rather than
# immediately after the first use. The interactive guard around the keychain
# block does not gate this: on a non-interactive source the keychain `if`
# body never runs, but this line is not inside it, so the vars are still
# reclaimed on every source, interactive or not.
unset _homebrew_prefix_arm _homebrew_prefix_intel
