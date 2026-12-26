#!/usr/bin/env bats

load '../helpers/common.bash'

setup() {
  load_setup_env
  # lib/git_sync.sh isn't wired into setup_env.sh's source chain until a
  # later task — source it explicitly so this file is self-contained.
  # shellcheck disable=SC1091
  source "${REPO_ROOT}/lib/git_sync.sh"
  # CI runners have no global git identity configured (unlike a dev machine
  # with ~/.gitconfig) — every `git commit` in this file and in individual
  # @test bodies (e.g. "second-clone" fixtures) would otherwise fail with
  # "fatal: empty ident name ... not allowed". Env vars apply to every git
  # invocation in this process, so this covers all of them in one place.
  export GIT_AUTHOR_NAME="bats" GIT_AUTHOR_EMAIL="bats@example.com"
  export GIT_COMMITTER_NAME="bats" GIT_COMMITTER_EMAIL="bats@example.com"
  export TESTDIR="${BATS_TEST_TMPDIR}"
  export ORIGIN="${TESTDIR}/origin.git"
  export CLONE="${TESTDIR}/clone"
  git init -q --bare "${ORIGIN}"
  git clone -q "${ORIGIN}" "${CLONE}"
  git -C "${CLONE}" commit -q --allow-empty -m init
  git -C "${CLONE}" push -q -u origin HEAD:master
}

@test "_git_repo_status reports missing for a nonexistent path" {
  run _git_repo_status "${TESTDIR}/does-not-exist"
  [ "$status" -eq 0 ]
  [ "$output" = "missing" ]
}

@test "_git_repo_status reports clean dirty=0 ahead=0 behind=0 on a fresh clone" {
  run _git_repo_status "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$output" = "dirty=0 ahead=0 behind=0" ]
}

@test "_git_repo_status reports dirty=1 when there are uncommitted changes" {
  echo "scratch" > "${CLONE}/scratch.txt"
  run _git_repo_status "${CLONE}"
  [ "$output" = "dirty=1 ahead=0 behind=0" ]
}

@test "_git_repo_status reports ahead after a local commit" {
  git -C "${CLONE}" commit -q --allow-empty -m "local work"
  run _git_repo_status "${CLONE}"
  [ "$output" = "dirty=0 ahead=1 behind=0" ]
}

@test "_git_repo_status reports behind after a push from a second clone WITHOUT fetching first" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  # ${CLONE} has NOT fetched — this is the exact regression the fetch-first
  # ordering fixes. Must report behind, not clean.
  run _git_repo_status "${CLONE}"
  [ "$output" = "dirty=0 ahead=0 behind=1" ]
}

@test "_git_repo_status reports diverged as ahead>0 and behind>0" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  git -C "${CLONE}" commit -q --allow-empty -m "local unpushed work"
  run _git_repo_status "${CLONE}"
  [ "$output" = "dirty=0 ahead=1 behind=1" ]
}

@test "_git_repo_status reports unreachable when the remote is gone" {
  rm -rf "${ORIGIN}"
  run _git_repo_status "${CLONE}"
  [ "$output" = "unreachable" ]
}

@test "_git_repo_status reports no-upstream when there is no tracking branch" {
  local noup="${TESTDIR}/no-upstream-repo"
  mkdir -p "${noup}"
  git -C "${noup}" init -q
  git -C "${noup}" commit -q --allow-empty -m init
  run _git_repo_status "${noup}"
  [ "$output" = "no-upstream" ]
}

@test "_git_sync_one_repo no-ops on a clean repo" {
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${CLONE}" rev-parse '@{u}')" ]
}

@test "_git_sync_one_repo no-ops (returns 0, no push/pull) when dirty but nothing to sync" {
  echo "scratch" > "${CLONE}/scratch.txt"
  local _before
  _before="$(git -C "${CLONE}" rev-parse HEAD)"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${CLONE}" rev-parse HEAD)" = "${_before}" ]
  [ -f "${CLONE}/scratch.txt" ]
}

@test "_git_sync_one_repo pushes when ahead and not dirty" {
  git -C "${CLONE}" commit -q --allow-empty -m "local work"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "$(git -C "${CLONE}" rev-parse HEAD)" ]
}

@test "_git_sync_one_repo pushes when ahead EVEN IF dirty (push never touches working tree)" {
  git -C "${CLONE}" commit -q --allow-empty -m "local work"
  echo "scratch" > "${CLONE}/scratch.txt"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "$(git -C "${CLONE}" rev-parse HEAD)" ]
  [ -f "${CLONE}/scratch.txt" ]
}

@test "_git_sync_one_repo pulls --ff-only when behind and clean" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${ORIGIN}" rev-parse master)" ]
}

@test "_git_sync_one_repo skips (does not pull) when behind and dirty" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  echo "scratch" > "${CLONE}/scratch.txt"
  local _before
  _before="$(git -C "${CLONE}" rev-parse HEAD)"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"skipping pull"* ]]
  [ "$(git -C "${CLONE}" rev-parse HEAD)" = "${_before}" ]
}

@test "_git_sync_one_repo skips diverged repos without merging" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  git -C "${CLONE}" commit -q --allow-empty -m "local unpushed work"
  local _before
  _before="$(git -C "${CLONE}" rev-parse HEAD)"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"diverged"* ]]
  [ "$(git -C "${CLONE}" rev-parse HEAD)" = "${_before}" ]
}

@test "_git_sync_one_repo returns 0 and no-ops on missing path" {
  run _git_sync_one_repo "${TESTDIR}/does-not-exist"
  [ "$status" -eq 0 ]
}

@test "_git_sync_one_repo returns 1 and warns on unreachable remote" {
  rm -rf "${ORIGIN}"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unreachable"* ]]
}

@test "_git_sync_one_repo returns 1 and warns when push fails" {
  git -C "${CLONE}" commit -q --allow-empty -m "local work"
  # Fetch (read) still works against a read-only bare origin; push (write)
  # does not — this exercises the push-failure branch without the fetch
  # step itself reporting unreachable first.
  chmod -R -w "${ORIGIN}"
  run _git_sync_one_repo "${CLONE}"
  chmod -R +w "${ORIGIN}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"push failed"* ]]
}

@test "_git_sync_one_repo returns 1 and warns when pull fails" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  # A stale index.lock forces git pull's merge/checkout step to fail after
  # fetch has already succeeded (fetch doesn't touch the index).
  touch "${CLONE}/.git/index.lock"
  run _git_sync_one_repo "${CLONE}"
  rm -f "${CLONE}/.git/index.lock"
  [ "$status" -eq 1 ]
  [[ "$output" == *"pull failed"* ]]
}

@test "sync_git_repos discovers repos via find -maxdepth 2 -name .git -type d" {
  local base="${TESTDIR}/fake-personal"
  mkdir -p "${base}/repo-a"
  git init -q --bare "${TESTDIR}/repo-a-origin.git"
  git clone -q "${TESTDIR}/repo-a-origin.git" "${base}/repo-a"
  git -C "${base}/repo-a" commit -q --allow-empty -m init
  git -C "${base}/repo-a" push -q -u origin HEAD:master
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"repo-a"* ]]
}

@test "sync_git_repos ignores a .git directory in the repos base itself" {
  # The base is a folder of repos, never a repo. A tool (GitKraken) left a
  # bare `.git/gk/` in the real base on claude; find at depth 1 matched it and
  # every -t update WARNed "not a readable git repository" for the base.
  local base="${TESTDIR}/fake-personal-stray"
  mkdir -p "${base}/.git/gk"
  git init -q --bare "${TESTDIR}/stray-origin.git"
  git clone -q "${TESTDIR}/stray-origin.git" "${base}/repo-a"
  git -C "${base}/repo-a" commit -q --allow-empty -m init
  git -C "${base}/repo-a" push -q -u origin HEAD:master
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"git-repos: syncing ${base}/repo-a"* ]]
  [[ "$output" != *"not a readable git repository"* ]]
}

@test "sync_git_repos excludes git worktrees (gitdir-file .git, not a directory)" {
  local base="${TESTDIR}/fake-personal-wt"
  mkdir -p "${base}"
  git init -q --bare "${TESTDIR}/wt-origin.git"
  git clone -q "${TESTDIR}/wt-origin.git" "${base}/main-repo"
  git -C "${base}/main-repo" commit -q --allow-empty -m init
  git -C "${base}/main-repo" push -q -u origin HEAD:master
  git -C "${base}/main-repo" worktree add -q "${base}/main-repo-wt" -b wt-branch
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"main-repo"* ]]
  [[ "$output" != *"main-repo-wt"* ]]
}

@test "sync_git_repos returns 2 when a repo is skipped" {
  local base="${TESTDIR}/fake-personal-dirty"
  mkdir -p "${base}"
  git init -q --bare "${TESTDIR}/dirty-origin.git"
  git clone -q "${TESTDIR}/dirty-origin.git" "${base}/dirty-repo"
  git -C "${base}/dirty-repo" commit -q --allow-empty -m init
  git -C "${base}/dirty-repo" push -q -u origin HEAD:master
  local second="${TESTDIR}/dirty-second"
  git clone -q "${TESTDIR}/dirty-origin.git" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  echo scratch > "${base}/dirty-repo/scratch.txt"
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 2 ]
}

@test "sync_git_repos returns 0 when everything is already clean" {
  local base="${TESTDIR}/fake-personal-clean"
  mkdir -p "${base}"
  git init -q --bare "${TESTDIR}/clean-origin.git"
  git clone -q "${TESTDIR}/clean-origin.git" "${base}/clean-repo"
  git -C "${base}/clean-repo" commit -q --allow-empty -m init
  git -C "${base}/clean-repo" push -q -u origin HEAD:master
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 0 ]
}

@test "_git_sync_one_repo dry-run: ahead push is skipped, origin ref unmoved, and output names it" {
  git -C "${CLONE}" commit -q --allow-empty -m "local work"
  local _origin_before
  _origin_before="$(git -C "${ORIGIN}" rev-parse master)"
  DRY_RUN=1 run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "${_origin_before}" ]
  [[ "$output" == *"[DRY RUN]"* ]]
  [[ "$output" == *"push"* ]]
}

@test "_git_sync_one_repo dry-run: control with DRY_RUN unset still pushes and advances origin" {
  git -C "${CLONE}" commit -q --allow-empty -m "local work"
  local _origin_before
  _origin_before="$(git -C "${ORIGIN}" rev-parse master)"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" != "${_origin_before}" ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "$(git -C "${CLONE}" rev-parse HEAD)" ]
}

@test "_git_sync_one_repo dry-run: behind pull --ff-only still runs under DRY_RUN=1" {
  local second="${TESTDIR}/second-clone"
  git clone -q "${ORIGIN}" "${second}"
  git -C "${second}" commit -q --allow-empty -m "from second machine"
  git -C "${second}" push -q
  DRY_RUN=1 run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${ORIGIN}" rev-parse master)" ]
}

@test "sync_git_repos is idempotent: running twice on a clean tree gives identical exit 0 both times" {
  local base="${TESTDIR}/fake-personal-idempotent"
  mkdir -p "${base}"
  git init -q --bare "${TESTDIR}/idem-origin.git"
  git clone -q "${TESTDIR}/idem-origin.git" "${base}/idem-repo"
  git -C "${base}/idem-repo" commit -q --allow-empty -m init
  git -C "${base}/idem-repo" push -q -u origin HEAD:master
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 0 ]
  run sync_git_repos
  [ "$status" -eq 0 ]
}

# A git hook (or any parent that ran inside a worktree) exports GIT_DIR, and
# git -C does not override it, so every call below would act on that repo.
# _make_decoy builds a second clone, one commit ahead of its own origin, for
# the leaked variables to point at.
_make_decoy() {
  git init -q --bare "${TESTDIR}/decoy-origin.git"
  git clone -q "${TESTDIR}/decoy-origin.git" "${TESTDIR}/decoy"
  git -C "${TESTDIR}/decoy" commit -q --allow-empty -m init
  git -C "${TESTDIR}/decoy" push -q -u origin HEAD:master
  printf 'decoy\n' > "${TESTDIR}/decoy/tracked.txt"
  git -C "${TESTDIR}/decoy" add tracked.txt
  git -C "${TESTDIR}/decoy" commit -q -m "decoy unpushed"
}

@test "test_bug_git_sync_leaked_git_dir: sync of a clean repo never pushes the repo GIT_DIR names" {
  _make_decoy
  local _decoy_before
  _decoy_before="$(git -C "${TESTDIR}/decoy-origin.git" rev-parse master)"
  GIT_DIR="${TESTDIR}/decoy/.git" run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${TESTDIR}/decoy-origin.git" rev-parse master)" = "${_decoy_before}" ]
}

# GIT_DIR redirects the refs (ahead), and GIT_WORK_TREE and GIT_INDEX_FILE
# each flip the dirty bit alone (the decoy index and tree hold tracked.txt;
# CLONE has no files). GIT_COMMON_DIR's own effect is pinned by the test after
# this one.
@test "test_bug_git_sync_leaked_git_dir: status under all four leaked variables describes the repo it was given" {
  _make_decoy
  GIT_DIR="${TESTDIR}/decoy/.git" GIT_WORK_TREE="${TESTDIR}/decoy" \
    GIT_COMMON_DIR="${TESTDIR}/decoy/.git" GIT_INDEX_FILE="${TESTDIR}/decoy/.git/index" \
    run _git_repo_status "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$output" = "dirty=0 ahead=0 behind=0" ]
}

# GIT_COMMON_DIR alone points config (remote.origin.url) and the object store
# at the decoy while HEAD stays CLONE's, so an unstripped sync of CLONE talks to
# the decoy's remote and cannot read CLONE's own commits (git 2.53.0).
@test "test_bug_git_sync_leaked_git_dir: ahead repo under a leaked GIT_COMMON_DIR pushes to its own origin" {
  _make_decoy
  git -C "${CLONE}" commit -q --allow-empty -m "clone unpushed"
  local _decoy_before
  _decoy_before="$(git -C "${TESTDIR}/decoy-origin.git" rev-parse master)"
  GIT_COMMON_DIR="${TESTDIR}/decoy/.git" run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "$(git -C "${CLONE}" rev-parse HEAD)" ]
  [ "$(git -C "${TESTDIR}/decoy-origin.git" rev-parse master)" = "${_decoy_before}" ]
}

# ── Cluster F: silent git-repos outcomes (2026-10-27 audit #5, #6) ────────────

@test "_git_repo_status reports not-a-repo for a directory git cannot read" {
  mkdir -p "${TESTDIR}/broken/.git"
  run _git_repo_status "${TESTDIR}/broken"
  [ "$status" -eq 0 ]
  [ "$output" = "not-a-repo" ]
}

@test "_git_sync_one_repo returns 1 and names a directory git cannot read" {
  mkdir -p "${TESTDIR}/broken/.git"
  run _git_sync_one_repo "${TESTDIR}/broken"
  [ "$status" -eq 1 ]
  [[ "$output" == *"${TESTDIR}/broken: not a readable git repository, skipping"* ]]
}

@test "sync_git_repos returns 2 and names a state-ledger directory that is not a repo" {
  local base="${TESTDIR}/fake-personal-ledger"
  mkdir -p "${base}"
  git clone -q "${ORIGIN}" "${base}/ok-repo"
  mkdir -p "${TESTDIR}/ledger-not-a-repo"
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/ledger-not-a-repo"
  run sync_git_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"${TESTDIR}/ledger-not-a-repo: not a readable git repository, skipping"* ]]
}

@test "sync_git_repos returns 2 and names a discovered repo whose .git is unreadable" {
  local base="${TESTDIR}/fake-personal-broken"
  mkdir -p "${base}/broken-repo/.git"
  git clone -q "${ORIGIN}" "${base}/ok-repo"
  export _OVERRIDE_PERSONAL_GITREPOS="${base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"${base}/broken-repo: not a readable git repository, skipping"* ]]
}

@test "sync_git_repos returns 2 and names a repos base that does not exist" {
  export _OVERRIDE_PERSONAL_GITREPOS="${TESTDIR}/no-such-base"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"git-repos: repos base '${TESTDIR}/no-such-base' is not a directory, nothing synced"* ]]
}

@test "sync_git_repos returns 2 when the repos base is unset" {
  unset _OVERRIDE_PERSONAL_GITREPOS PERSONAL_GITREPOS
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"git-repos: repos base is not set (PERSONAL_GITREPOS), nothing synced"* ]]
}

@test "sync_git_repos returns 2 when the repos base holds no repos" {
  mkdir -p "${TESTDIR}/empty-base/not-a-repo"
  export _OVERRIDE_PERSONAL_GITREPOS="${TESTDIR}/empty-base"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"git-repos: no repos found under '${TESTDIR}/empty-base'"* ]]
}

@test "sync_git_repos still syncs the state ledger when the repos base is missing" {
  export _OVERRIDE_PERSONAL_GITREPOS="${TESTDIR}/no-such-base"
  export _OVERRIDE_STATE_LEDGER_DIR="${CLONE}"
  run sync_git_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"git-repos: syncing ${CLONE}"* ]]
}

@test "sync_git_repos refuses in a Claude shell and pushes nothing" {
  local _base="${TESTDIR}/agent-base" _before
  mkdir -p "${_base}"
  git clone -q "${ORIGIN}" "${_base}/repo"
  git -C "${_base}/repo" commit -q --allow-empty -m unpushed
  _before="$(git -C "${ORIGIN}" rev-parse master)"
  unset DOTFILES_AGENT_RUN
  export CLAUDECODE=1 _OVERRIDE_PERSONAL_GITREPOS="${_base}"
  export _OVERRIDE_STATE_LEDGER_DIR="${TESTDIR}/no-ledger"
  run sync_git_repos
  [ "$status" -eq 1 ]
  [[ "$output" == *"git-repos sync refused"* ]]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "${_before}" ]
  # The same fixture does push once a reason is given.
  export DOTFILES_AGENT_RUN="fixture repositories only"
  run sync_git_repos
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" != "${_before}" ]
}

@test "_git_sync_one_repo called on its own pushes nothing in a Claude shell" {
  local _before
  git -C "${CLONE}" commit -q --allow-empty -m unpushed
  _before="$(git -C "${ORIGIN}" rev-parse master)"
  unset DOTFILES_AGENT_RUN
  export CLAUDECODE=1
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 1 ]
  [[ "$output" == *"git push refused"* ]]
  [ "$(git -C "${ORIGIN}" rev-parse master)" = "${_before}" ]
  export DOTFILES_AGENT_RUN="fixture repositories only"
  run _git_sync_one_repo "${CLONE}"
  [ "$status" -eq 0 ]
  [ "$(git -C "${ORIGIN}" rev-parse master)" != "${_before}" ]
}

@test "git_sync.sh without helpers.sh still refuses when the caller stubs the dry-run check" {
  run env -u DOTFILES_AGENT_RUN CLAUDECODE=1 bash -c '
    _dry_run_active() { return 1; }
    source "$1"
    _agent_run_allowed "git push"' _ "${REPO_ROOT}/lib/git_sync.sh"
  [ "$status" -eq 1 ]
  run env -u CLAUDECODE bash -c '
    _dry_run_active() { return 1; }
    source "$1"
    _agent_run_allowed "git push"' _ "${REPO_ROOT}/lib/git_sync.sh"
  [ "$status" -eq 0 ]
}
