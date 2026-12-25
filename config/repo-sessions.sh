#!/usr/bin/env bash
# Per-host list of repo directories (relative to ~/git-repos/personal) that
# bin/repo-session --detached --all keeps alive, in the backend set below. Keyed by `hostname -s`.
# Keep each host's entry on one line: bin/repo-session run_all and lib/repo_sessions.sh
# read it with `read -ra`, which stops at the first newline.
# shellcheck disable=SC2034 # REPO_SESSIONS and REPO_SESSION_BACKEND are read by bin/repo-session run_all and lib/repo_sessions.sh, which source this file in a subshell
declare -A REPO_SESSIONS=(
  [claude]="etch-cli etch-config dotfiles ai-config ai-devops math math-proofs"
  [workstation]="terraform_ansible/ansible"
)

# Session backend per host: tmux or rex. A host with no entry uses tmux; any other value
# makes bin/repo-session exit 5. The operator flips one host per commit.
declare -A REPO_SESSION_BACKEND=(
  [claude]=tmux
  [workstation]=rex
)
