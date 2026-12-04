#!/usr/bin/env bats

load '../helpers/common.bash'

setup() {
  load_setup_env
  # lib/git_hooks.sh isn't wired into setup_env.sh's source chain until a
  # later task — source it explicitly so this file is self-contained.
  # shellcheck disable=SC1091
  source "${REPO_ROOT}/lib/git_hooks.sh"

  export GIT_AUTHOR_NAME="bats" GIT_AUTHOR_EMAIL="bats@example.com"
  export GIT_COMMITTER_NAME="bats" GIT_COMMITTER_EMAIL="bats@example.com"

  export TESTDIR="${BATS_TEST_TMPDIR}"
  export PERSONAL_GITREPOS="${TESTDIR}/personal"
  mkdir -p "${PERSONAL_GITREPOS}"

  # Neutralize any real global/system core.hooksPath pin on the machine
  # running this suite. Without this, _git_hooks_hookspath_offenders (and
  # the sweep tests that call it transitively) read the box's REAL ambient
  # git config -- a developer machine with a genuine pin set (exactly the
  # condition this feature exists to detect) would see six or more
  # pre-existing rc=0 assertions in this file fail, blocking `make test`
  # and the pre-push hook on the machines this feature serves. Per-test
  # overrides below already set both vars explicitly on their own `run`
  # line, so this default is only ever seen by tests that don't.
  : > "${TESTDIR}/gitconfig-global-default"
  : > "${TESTDIR}/gitconfig-system-default"
  export GIT_CONFIG_GLOBAL="${TESTDIR}/gitconfig-global-default"
  export GIT_CONFIG_SYSTEM="${TESTDIR}/gitconfig-system-default"

  # 1. repo-with-target — real repo, Makefile carries install-hooks:
  mkdir -p "${PERSONAL_GITREPOS}/repo-with-target"
  git init -q "${PERSONAL_GITREPOS}/repo-with-target"
  printf 'install-hooks:\n\t@true\n' > "${PERSONAL_GITREPOS}/repo-with-target/Makefile"

  # 4. plain-dir — no .git at all. Carries a qualifying Makefile so only the
  # -d .git guard (not the later Makefile-target guard) can exclude it —
  # otherwise its exclusion is over-determined and mutation-invisible.
  mkdir -p "${PERSONAL_GITREPOS}/plain-dir"
  printf 'install-hooks:\n\t@true\n' > "${PERSONAL_GITREPOS}/plain-dir/Makefile"

  # 6. partial-clone — .git is a real but empty/invalid directory (interrupted
  # clone). No ancestor git repository must exist above this fixture, or
  # rev-parse would walk upward and find one — asserted explicitly below.
  mkdir -p "${PERSONAL_GITREPOS}/partial-clone/.git"
  printf 'install-hooks:\n\t@true\n' > "${PERSONAL_GITREPOS}/partial-clone/Makefile"

  # 3. worktree-dir — a REAL linked git worktree, not a synthetic gitdir-file
  # stand-in. A synthetic ".git file pointing nowhere" fails rev-parse for
  # the wrong reason (bad path) rather than the reason production cares
  # about — rev-parse --git-dir genuinely SUCCEEDS inside a real worktree
  # (this is the ai-config-hook-integrity hazard), so only -d .git can
  # exclude it. The worktree inherits its Makefile from the source repo it
  # was created from, giving it a qualifying install-hooks: target too.
  local _wt_source="${TESTDIR}/wt-source"
  mkdir -p "${_wt_source}"
  git init -q "${_wt_source}"
  printf 'install-hooks:\n\t@true\n' > "${_wt_source}/Makefile"
  git -C "${_wt_source}" add Makefile
  git -C "${_wt_source}" commit -q -m init
  git -C "${_wt_source}" worktree add -q "${PERSONAL_GITREPOS}/worktree-dir" -b wt-branch

  # 2. repo-no-target — real repo, Makefile present but no install-hooks target
  mkdir -p "${PERSONAL_GITREPOS}/repo-no-target"
  git init -q "${PERSONAL_GITREPOS}/repo-no-target"
  printf 'lint:\n\t@true\n' > "${PERSONAL_GITREPOS}/repo-no-target/Makefile"

  # 8. ai-devops — real repo, no Makefile, name IS on HOOK_EXPECTED_REPOS
  mkdir -p "${PERSONAL_GITREPOS}/ai-devops"
  git init -q "${PERSONAL_GITREPOS}/ai-devops"

  # 9. repo-unlisted-no-makefile — real repo, no Makefile, name NOT on the list
  mkdir -p "${PERSONAL_GITREPOS}/repo-unlisted-no-makefile"
  git init -q "${PERSONAL_GITREPOS}/repo-unlisted-no-makefile"

  # 5. repo-failing — real repo, install-hooks target present but exits 1.
  # Discovery only checks for the target's presence, not its exit behaviour
  # (running it is Task 4's job), so this fixture is discovered like any
  # other qualifying repo.
  mkdir -p "${PERSONAL_GITREPOS}/repo-failing"
  git init -q "${PERSONAL_GITREPOS}/repo-failing"
  printf 'install-hooks:\n\t@exit 1\n' > "${PERSONAL_GITREPOS}/repo-failing/Makefile"

  # 7. repo-partial-hooks — real repo, target present, installs pre-push only
  # (the state-ledger shape). Content of the recipe is irrelevant to
  # discovery; only the target's presence is checked here.
  mkdir -p "${PERSONAL_GITREPOS}/repo-partial-hooks"
  git init -q "${PERSONAL_GITREPOS}/repo-partial-hooks"
  printf 'install-hooks:\n\t@true\n' > "${PERSONAL_GITREPOS}/repo-partial-hooks/Makefile"
}

@test "HOOK_EXPECTED_REPOS is populated after sourcing lib/git_hooks.sh" {
  [ "${#HOOK_EXPECTED_REPOS[@]}" -gt 0 ]
}

@test "sourcing lib/git_hooks.sh twice produces empty stderr and leaves HOOK_EXPECTED_REPOS and _GIT_HOOKS_MANDATED intact" {
  local _stderr
  _stderr="$(source "${REPO_ROOT}/lib/git_hooks.sh" 2>&1 1>/dev/null)"
  [ -z "${_stderr}" ]
  [ "${#HOOK_EXPECTED_REPOS[@]}" -gt 0 ]
  [ "${#_GIT_HOOKS_MANDATED[@]}" -eq 3 ]
  [ "${_GIT_HOOKS_MANDATED[*]}" = "pre-commit pre-push commit-msg" ]
}

@test "_git_hooks_discover excludes plain-dir (no .git at all)" {
  run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" != *"plain-dir"* ]]
}

@test "_git_hooks_discover excludes partial-clone (passes -d .git, fails rev-parse)" {
  # Guard the guard: if this fails, the fixture has an ancestor git repo and
  # the exclusion assertion below would be vacuous.
  run git -C "${PERSONAL_GITREPOS}/partial-clone" rev-parse --git-dir
  [ "$status" -ne 0 ]

  run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" != *"partial-clone"* ]]
}

@test "_git_hooks_discover excludes worktree-dir (.git is a file, not a directory)" {
  run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" != *"worktree-dir"* ]]
}

@test "_git_hooks_discover excludes repo-no-target (Makefile present, no install-hooks target)" {
  run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" != *"repo-no-target"* ]]
}

@test "_git_hooks_discover excludes ai-devops (listed, no Makefile) and repo-unlisted-no-makefile" {
  run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" != *"ai-devops"* ]]
  [[ "$output" != *"repo-unlisted-no-makefile"* ]]
}

@test "_git_hooks_discover discovers repo-with-target, repo-failing, and repo-partial-hooks" {
  run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" == *"repo-with-target"* ]]
  [[ "$output" == *"repo-failing"* ]]
  [[ "$output" == *"repo-partial-hooks"* ]]
}

@test "_git_hooks_discover prints nothing and returns 0 for an empty PERSONAL_GITREPOS" {
  local _empty="${TESTDIR}/empty-personal"
  mkdir -p "${_empty}"
  PERSONAL_GITREPOS="${_empty}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_git_hooks_discover behaves the same for a single-qualifying-repo tree as a multi-repo tree" {
  local _solo="${TESTDIR}/solo-personal"
  mkdir -p "${_solo}/only-repo"
  git init -q "${_solo}/only-repo"
  printf 'install-hooks:\n\t@true\n' > "${_solo}/only-repo/Makefile"

  PERSONAL_GITREPOS="${_solo}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" == *"only-repo"* ]]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 1 ]
}

@test "_git_hooks_digest returns 0 and prints a stable marker for a repo with no hooks directory" {
  local _repo="${TESTDIR}/no-hooks-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  rm -rf "${_repo}/.git/hooks"

  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  [ "$output" = "no-hooks-dir" ]

  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  [ "$output" = "no-hooks-dir" ]
}

@test "_git_hooks_digest returns identical, non-marker digests across two calls with no change" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\necho one\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  local _first="$output"
  [ "${_first}" != "no-hooks-dir" ]
  [[ "${_first}" =~ ^[0-9a-f]{64}$ ]]

  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  [ "$output" = "${_first}" ]
}

@test "_git_hooks_digest changes when a hook's content is mutated (load-bearing)" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\necho one\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _before="$output"

  printf '#!/usr/bin/env bash\necho two\n' > "${_hooks_dir}/pre-commit"
  run _git_hooks_digest "${_repo}/"
  local _after="$output"

  [ "${_before}" != "${_after}" ]
}

@test "_git_hooks_digest changes when a hook file is added" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\necho one\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _before="$output"

  printf '#!/usr/bin/env bash\necho commit-msg\n' > "${_hooks_dir}/commit-msg"
  chmod +x "${_hooks_dir}/commit-msg"
  run _git_hooks_digest "${_repo}/"
  local _after="$output"

  [ "${_before}" != "${_after}" ]
}

@test "_git_hooks_digest changes when a hook file is removed" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\necho one\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"
  printf '#!/usr/bin/env bash\necho push\n' > "${_hooks_dir}/pre-push"
  chmod +x "${_hooks_dir}/pre-push"

  run _git_hooks_digest "${_repo}/"
  local _before="$output"

  rm -f "${_hooks_dir}/pre-push"
  run _git_hooks_digest "${_repo}/"
  local _after="$output"

  [ "${_before}" != "${_after}" ]
}

@test "_git_hooks_digest of a symlinked hook reflects its target's content, not the link path" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  local _source="${TESTDIR}/hook-source.sh"
  printf '#!/usr/bin/env bash\necho symlinked\n' > "${_source}"
  ln -sf "${_source}" "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _linked_digest="$output"

  # Mutate the symlink TARGET (never the link itself). A content-based
  # digest must change; a path/metadata-based digest would not.
  printf '#!/usr/bin/env bash\necho mutated\n' > "${_source}"
  run _git_hooks_digest "${_repo}/"
  local _after_target_mutate="$output"
  [ "${_linked_digest}" != "${_after_target_mutate}" ]

  # Restore the target, then replace the symlink with a REGULAR file
  # holding the ORIGINAL bytes. The digest must equal the original
  # symlinked digest, proving the hash is over the target's bytes, not
  # over "is this a symlink" or the link's own path string.
  printf '#!/usr/bin/env bash\necho symlinked\n' > "${_source}"
  rm -f "${_hooks_dir}/pre-commit"
  printf '#!/usr/bin/env bash\necho symlinked\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"
  run _git_hooks_digest "${_repo}/"
  local _regular_digest="$output"

  [ "${_linked_digest}" = "${_regular_digest}" ]
}

@test "_git_hooks_digest is unchanged when a real cp rewrites a hook with identical content" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  local _source="${TESTDIR}/identical-hook.sh"
  printf '#!/usr/bin/env bash\necho identical\n' > "${_source}"
  cp "${_source}" "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _before="$output"

  local _mtime_before
  _mtime_before=$(stat -c '%Y' "${_hooks_dir}/pre-commit" 2>/dev/null || stat -f '%m' "${_hooks_dir}/pre-commit")
  sleep 1
  cp "${_source}" "${_hooks_dir}/pre-commit"
  local _mtime_after
  _mtime_after=$(stat -c '%Y' "${_hooks_dir}/pre-commit" 2>/dev/null || stat -f '%m' "${_hooks_dir}/pre-commit")

  # Guard the guard: prove cp genuinely rewrote mtime, so a pass below isn't
  # vacuous because nothing actually changed on disk.
  #
  # The shape check guards a different direction to the one in
  # pyenv_rehash_hook.bats. GNU stat's -f is FILESYSTEM status, not format
  # (that is BSD), so the old `stat -f '%m' f || stat -c '%Y' f` order put
  # five lines of tmpfs Blocks/Inodes counters ahead of the epoch. Those
  # counters can move between two stat calls, and an INEQUALITY assertion is
  # satisfied by that movement alone -- so in principle this guard could pass
  # with the cp below removed.
  #
  # Measured, and the condition is the whole finding: the churn has to hit
  # the SAME filesystem the test writes to. With the cp below deleted and the
  # old stat order restored, a loop of dd+rm against /tmp (tmpfs, where
  # BATS_TEST_TMPDIR lives) gave 10 of 10 FALSE PASSES -- the guard green
  # with nothing rewriting the mtime. Idle, and with the same load aimed at a
  # different filesystem, it is caught every time. So this guard is silently
  # satisfiable exactly when the suite runs concurrently, which is the
  # condition `bats --jobs` creates by construction.
  [[ "${_mtime_before}" =~ ^[0-9]+$ ]]
  [[ "${_mtime_after}" =~ ^[0-9]+$ ]]
  [ "${_mtime_before}" != "${_mtime_after}" ]

  run _git_hooks_digest "${_repo}/"
  local _after="$output"

  [ "${_before}" = "${_after}" ]
}

@test "_git_hooks_digest fails closed with a non-hex marker when a hook file is unreadable" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  printf 'AAA' > "${_hooks_dir}/pre-commit"
  chmod 000 "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _status_a="$status"
  local _output_a="$output"
  chmod 755 "${_hooks_dir}/pre-commit"

  [ "${_status_a}" -eq 1 ]
  [[ ! "${_output_a}" =~ ^[0-9a-f]{64}$ ]]
}

@test "_git_hooks_digest never fabricates a valid-looking digest collision across two different unreadable hook sets" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"

  printf 'AAA' > "${_hooks_dir}/pre-commit"
  printf 'BBB' > "${_hooks_dir}/pre-push"
  chmod 000 "${_hooks_dir}/pre-commit" "${_hooks_dir}/pre-push"
  run _git_hooks_digest "${_repo}/"
  local _status_a="$status"
  local _output_a="$output"
  chmod 755 "${_hooks_dir}/pre-commit" "${_hooks_dir}/pre-push"

  printf 'ZZZ' > "${_hooks_dir}/pre-commit"
  printf 'QQQ' > "${_hooks_dir}/pre-push"
  chmod 000 "${_hooks_dir}/pre-commit" "${_hooks_dir}/pre-push"
  run _git_hooks_digest "${_repo}/"
  local _status_b="$status"
  local _output_b="$output"
  chmod 755 "${_hooks_dir}/pre-commit" "${_hooks_dir}/pre-push"

  # The bug this guards: unreadable content used to hash to an empty
  # string for both sets, producing a genuine, identical, valid-looking
  # sha256 digest for completely different content (measured: both
  # digested to 7d67336...). Post-fix, neither call may succeed with a
  # real digest at all — fail-closed status 1 plus a non-hex marker means
  # no caller can ever mistake these two calls as "content equal", which
  # is the property that actually matters. A shared literal error marker
  # across two independent failures is fine; a shared VALID digest across
  # two different real contents is the bug.
  [ "${_status_a}" -eq 1 ]
  [ "${_status_b}" -eq 1 ]
  [[ ! "${_output_a}" =~ ^[0-9a-f]{64}$ ]]
  [[ ! "${_output_b}" =~ ^[0-9a-f]{64}$ ]]
}

@test "_git_hooks_digest ignores a leaked GIT_DIR and always reads the repo named by its own argument" {
  local _repo_a="${TESTDIR}/git-dir-leak-a"
  local _repo_b="${TESTDIR}/git-dir-leak-b"
  mkdir -p "${_repo_a}" "${_repo_b}"
  git init -q "${_repo_a}"
  git init -q "${_repo_b}"
  printf '#!/usr/bin/env bash\necho a\n' > "${_repo_a}/.git/hooks/pre-commit"
  chmod +x "${_repo_a}/.git/hooks/pre-commit"
  printf '#!/usr/bin/env bash\necho b\n' > "${_repo_b}/.git/hooks/pre-commit"
  chmod +x "${_repo_b}/.git/hooks/pre-commit"

  run _git_hooks_digest "${_repo_a}/"
  local _expected_a="$output"
  run _git_hooks_digest "${_repo_b}/"
  local _expected_b="$output"

  # Guard the guard: if A and B happen to collide, the assertions below
  # would pass even with the bug present.
  [ "${_expected_a}" != "${_expected_b}" ]

  # This simulates the documented pre-push/worktree GIT_DIR leak
  # (git-workflow.md): a caller in this process has GIT_DIR exported
  # pointing at repo B's .git while asking to digest repo A. Without the
  # fix, -C is silently overridden and this returns repo B's digest.
  GIT_DIR="${_repo_b}/.git" run _git_hooks_digest "${_repo_a}/"
  [ "$status" -eq 0 ]
  [ "$output" = "${_expected_a}" ]
}

@test "_git_hooks_discover ignores a leaked GIT_DIR and still excludes partial-clone" {
  local _leak_source="${TESTDIR}/leak-source"
  mkdir -p "${_leak_source}"
  git init -q "${_leak_source}"

  # Without the fix, an exported GIT_DIR pointing at a real repo makes
  # `git -C partial-clone rev-parse --git-dir` succeed regardless of
  # partial-clone's own (broken) .git — silently defeating the exclusion
  # this guard exists for (measured: exit 128 normally, exit 0 leaked).
  GIT_DIR="${_leak_source}/.git" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [[ "$output" != *"partial-clone"* ]]
}

@test "_git_hooks_digest changes when a single hook file is renamed with identical content (filename folding)" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  # Deliberately a single file: with two or more files a rename also
  # perturbs sort order, so the digest would change for that reason alone
  # and the test would pass without the filename actually being folded
  # into the hashed material.
  printf '#!/usr/bin/env bash\necho same\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _before="$output"

  mv "${_hooks_dir}/pre-commit" "${_hooks_dir}/pre-push"
  run _git_hooks_digest "${_repo}/"
  local _after="$output"

  [ "${_before}" != "${_after}" ]
}

@test "_git_hooks_digest ignores a broken symlink and a subdirectory in the hooks directory" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\necho normal\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_digest "${_repo}/"
  local _clean_digest="$output"

  ln -s /nonexistent "${_hooks_dir}/broken"
  mkdir -p "${_hooks_dir}/subdir"
  printf 'noise' > "${_hooks_dir}/subdir/noise.txt"

  run _git_hooks_digest "${_repo}/"
  local _with_noise_digest="$output"

  [ "${_clean_digest}" = "${_with_noise_digest}" ]
}

@test "_git_hooks_digest returns the missing-hooks marker for a plain non-git directory (via the non-repo guard)" {
  local _plain="${TESTDIR}/plain-non-git-dir"
  mkdir -p "${_plain}"

  # Guard the guard: if an ancestor git repo exists above this fixture,
  # rev-parse would succeed and this test would exercise the wrong guard
  # (the "! -d hooks dir" guard, already covered by test 11) instead of
  # the "-z hooks path" (not-a-repo-at-all) guard this test targets.
  run git -C "${_plain}" rev-parse --git-dir
  [ "$status" -ne 0 ]

  run _git_hooks_digest "${_plain}/"
  [ "$status" -eq 0 ]
  [ "$output" = "no-hooks-dir" ]
}

@test "_git_hooks_digest follows an absolute --git-path (the worktree shape) via the absolute-path case arm" {
  local _wt_source="${TESTDIR}/abs-path-source"
  mkdir -p "${_wt_source}"
  git init -q "${_wt_source}"
  git -C "${_wt_source}" commit -q --allow-empty -m init
  local _wt="${TESTDIR}/abs-path-worktree"
  git -C "${_wt_source}" worktree add -q -b abs-path-branch "${_wt}"

  # Confirm the premise this test relies on: a worktree's --git-path is
  # absolute (hooks live in the shared common dir, unreachable via a
  # relative join) — this is now the only route to the `/*)` arm, since
  # Major 2's GIT_DIR fix neutralizes the leaked-GIT_DIR route to an
  # absolute path.
  run git -C "${_wt}" rev-parse --git-path hooks
  [[ "$output" == /* ]]

  printf '#!/usr/bin/env bash\necho wt\n' > "${_wt_source}/.git/hooks/pre-commit"
  chmod +x "${_wt_source}/.git/hooks/pre-commit"

  run _git_hooks_digest "${_wt}/"
  [ "$status" -eq 0 ]
  local _wt_digest="$output"
  [[ "${_wt_digest}" =~ ^[0-9a-f]{64}$ ]]

  # Same digest as reading the shared hooks dir directly through the
  # source repo — proving the absolute path was followed correctly
  # rather than mis-joined into a nonexistent relative path (which would
  # have produced "no-hooks-dir", not a matching real digest).
  run _git_hooks_digest "${_wt_source}/"
  [ "$output" = "${_wt_digest}" ]
}

@test "_git_hooks_digest returns a valid non-marker digest for an existing but empty hooks directory" {
  local _repo="${PERSONAL_GITREPOS}/repo-with-target"
  # This is exactly the state after someone clears sample hooks
  # (rm .git/hooks/*.sample) — precisely when auto-install most needs to
  # fire, so it must not be confused with "no hooks directory at all".
  rm -f "${_repo}/.git/hooks"/*

  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9a-f]{64}$ ]]
  [ "$output" != "no-hooks-dir" ]
}

@test "_git_hooks_check_complete returns 0 and prints nothing for a repo with all three mandated hooks" {
  local _repo="${TESTDIR}/complete-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  local _hooks_dir="${_repo}/.git/hooks"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/${_hook}"
    chmod +x "${_hooks_dir}/${_hook}"
  done

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_git_hooks_check_complete returns 1 and prints commit-msg when only commit-msg is missing" {
  local _repo="${TESTDIR}/missing-commit-msg-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/pre-push"
  chmod +x "${_hooks_dir}/pre-push"

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 1 ]
  [[ "$output" == *"commit-msg"* ]]
  [[ "$output" != *"pre-commit"* ]]
  [[ "$output" != *"pre-push"* ]]
}

@test "_git_hooks_check_complete returns 1 and prints both names on exactly one space-separated line when two hooks are missing" {
  local _repo="${TESTDIR}/missing-two-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 1 ]
  # Exact-shape assertions, not substring matching: printf '%s\n' "${arr[*]}"
  # (one line, space-joined) and printf '%s\n' "${arr[@]}" (one line PER
  # element) both satisfy every *"name"* substring check used elsewhere in
  # this file, so mutating [*] to [@] here survives the whole suite unless
  # something checks the exact line count and exact joined string.
  [ "${#lines[@]}" -eq 1 ]
  [ "$output" = "pre-push commit-msg" ]
}

@test "_git_hooks_check_complete counts a present-but-non-executable hook as missing (the -x guard's false-condition branch)" {
  local _repo="${TESTDIR}/non-exec-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  local _hooks_dir="${_repo}/.git/hooks"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/pre-commit"
  chmod +x "${_hooks_dir}/pre-commit"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/pre-push"
  chmod +x "${_hooks_dir}/pre-push"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/commit-msg"
  chmod 644 "${_hooks_dir}/commit-msg"

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 1 ]
  [[ "$output" == *"commit-msg"* ]]
}

@test "_git_hooks_check_complete returns 2 and prints the no-hooks-dir marker when the hooks directory itself is absent" {
  local _repo="${TESTDIR}/no-hooks-dir-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  rm -rf "${_repo}/.git/hooks"

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 2 ]
  [ "$output" = "no-hooks-dir" ]
}

@test "_git_hooks_check_complete returns 1 (not 2) and lists all three hooks when the hooks directory exists but is empty" {
  # Distinguishes "hooks directory absent entirely" (rc=2, MAJOR 1's fix)
  # from "hooks directory exists but every hook is missing" (rc=1) --
  # both list the identical hook set, so only the exit code tells them
  # apart. This is precisely the case Task 4 needs to branch on:
  # `make install-hooks` can plausibly fix rc=1 (there's a directory to
  # install into) but cannot fix rc=2 (there is nowhere to install into
  # at all).
  local _repo="${TESTDIR}/empty-hooks-dir-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  rm -f "${_repo}/.git/hooks"/*

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 1 ]
  [ "$output" = "pre-commit pre-push commit-msg" ]
}

@test "_git_hooks_check_complete passes when hooks are installed with no scripts/ counterpart at all (the ledger init shape)" {
  local _repo="${TESTDIR}/ledger-shape-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  local _hooks_dir="${_repo}/.git/hooks"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\ntrue\n' > "${_hooks_dir}/${_hook}"
    chmod +x "${_hooks_dir}/${_hook}"
  done

  # Guard the guard: prove scripts/ genuinely does not exist, so a pass
  # below isn't vacuous — this is exactly the state-ledger shape, where
  # pre-commit arrives via `ledger init` and there is no scripts/pre-commit
  # at all. A source-based check would report a false gap here forever.
  [[ ! -d "${_repo}/scripts" ]]

  run _git_hooks_check_complete "${_repo}/"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_git_hooks_check_complete honors _git_hooks_dir's return code even when it prints a real, populated path" {
  # Stub _git_hooks_dir to FAIL (return 1) while still printing a path to
  # a real directory that genuinely has all three mandated hooks,
  # executable. This is deliberate: it makes the two possible guard
  # implementations diverge instead of coincidentally agreeing.
  #   - Branch on the return code (correct): the guard fires regardless
  #     of what was printed — status 2, the no-hooks-dir marker.
  #   - Branch on `[[ -z "$_hooks_dir" ]]` (the old, wrong proxy): the
  #     printed path is non-empty, so the guard does NOT fire, the
  #     per-hook loop runs against the real populated directory, finds
  #     every hook executable, and returns 0 with empty output — the
  #     opposite result.
  # A stub that prints nothing (or a nonexistent path) cannot distinguish
  # these two implementations: both the guard and the per-hook loop's
  # fallback report "all missing" either way, which is exactly why the
  # original coincidental-equivalence problem existed in the first place.
  local _fake_hooks_dir="${TESTDIR}/fake-hooks-dir"
  mkdir -p "${_fake_hooks_dir}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\ntrue\n' > "${_fake_hooks_dir}/${_hook}"
    chmod +x "${_fake_hooks_dir}/${_hook}"
  done

  _git_hooks_dir() {
    printf '%s\n' "${_fake_hooks_dir}"
    return 1
  }

  run _git_hooks_check_complete "${TESTDIR}/irrelevant-repo/"
  [ "$status" -eq 2 ]
  [ "$output" = "no-hooks-dir" ]
}

@test "_git_hooks_gap_repos includes ai-devops (listed, real repo, no Makefile)" {
  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"ai-devops"* ]]
}

@test "_git_hooks_gap_repos excludes repo-unlisted-no-makefile" {
  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [[ "$output" != *"repo-unlisted-no-makefile"* ]]
}

@test "_git_hooks_gap_repos excludes an expected repo that has a Makefile (mutation guard for the Makefile check)" {
  mkdir -p "${PERSONAL_GITREPOS}/math"
  git init -q "${PERSONAL_GITREPOS}/math"
  printf 'install-hooks:\n\t@true\n' > "${PERSONAL_GITREPOS}/math/Makefile"

  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ -z "$(command grep -E '^math(:|$)' <<< "${output}")" ]
  [[ "$output" == *"ai-devops"* ]]
}

@test "_git_hooks_gap_repos reports a listed repo whose Makefile has no install-hooks target with a distinct :no-target label" {
  # A real repo with a Makefile but no ^install-hooks: target anywhere.
  # (This comment once named terraform_ansible as the fleet example; its
  # target lives in ansible/Makefile, which the subdirectory tests below
  # cover.) Before this fix, the old predicate here was
  # `[[ -f Makefile ]] && continue` -- Makefile-present alone suppressed
  # the gap, so this exact shape fell through both _git_hooks_discover
  # (no target => not discovered) and this function (Makefile present =>
  # not a gap) and was never installed into, never reported, permanently
  # invisible. The label must be distinct from a repo with no Makefile at
  # all ("state-ledger: no Makefile" needs hook scripts AND a target added;
  # "state-ledger:no-target" needs only the target added) -- collapsing
  # them would make an operator-facing report state a false cause.
  mkdir -p "${PERSONAL_GITREPOS}/state-ledger"
  git init -q "${PERSONAL_GITREPOS}/state-ledger"
  printf 'lint:\n\t@true\ntest:\n\t@true\n' > "${PERSONAL_GITREPOS}/state-ledger/Makefile"

  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"state-ledger:no-target"* ]]
  [[ "$output" != *"state-ledger:absent"* ]]
}

@test "_git_hooks_gap_repos excludes an expected-repo name that is a non-git directory (mutation guard for the -d .git check)" {
  mkdir -p "${PERSONAL_GITREPOS}/etch-config"

  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [[ "$output" != *"etch-config"* ]]
}

@test "_git_hooks_gap_repos excludes an expected-repo name that is a linked worktree (mutation guard for the -d vs -e polarity)" {
  # Mirrors _git_hooks_discover's own worktree fixture: a REAL linked
  # worktree, not a synthetic .git-file stand-in. Measured: against a
  # real `git worktree add` under a listed name, `-d .git` correctly
  # excludes it, while `-e .git` (also true for a worktree's .git FILE)
  # would incorrectly admit it -- a genuine behavior difference the
  # rev-parse check does NOT catch, since rev-parse --git-dir genuinely
  # succeeds inside a real worktree.
  local _wt_source="${TESTDIR}/math-source"
  mkdir -p "${_wt_source}"
  git init -q "${_wt_source}"
  git -C "${_wt_source}" commit -q --allow-empty -m init
  git -C "${_wt_source}" worktree add -q -b math-wt-branch "${PERSONAL_GITREPOS}/math"

  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ -z "$(command grep -E '^math(:|$)' <<< "${output}")" ]
}

@test "_git_hooks_gap_repos excludes an expected-repo name that is a partial clone (mutation guard for the rev-parse check)" {
  # .git is a real directory (passes -d .git) but an interrupted/invalid
  # clone — the same shape _git_hooks_discover's partial-clone fixture
  # guards against. -d .git alone is not sufficient evidence of a real
  # repo; this is the spec's own argument, applied to gap_repos too.
  mkdir -p "${PERSONAL_GITREPOS}/terraform_ansible/.git"

  # Guard the guard: if an ancestor git repo exists above this fixture,
  # rev-parse would walk up and succeed, making the exclusion below
  # vacuous.
  run git -C "${PERSONAL_GITREPOS}/terraform_ansible" rev-parse --git-dir
  [ "$status" -ne 0 ]

  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [[ "$output" != *"terraform_ansible"* ]]
}

@test "_git_hooks_gap_repos reports a listed repo entirely absent from disk with a distinct :absent label" {
  # etch-cli is on HOOK_EXPECTED_REPOS but this test's PERSONAL_GITREPOS
  # (built in setup()) never creates a directory for it at all -- the
  # "never cloned" shape. This was previously invisible: [[ -d
  # "${_dir}/.git" ]] fails silently on a directory that doesn't exist,
  # identically to how it fails on a repo that legitimately has no
  # Makefile, with nothing distinguishing "repo missing entirely" from
  # "repo present and fully compliant". It is also invisible to
  # _git_hooks_discover, which has nothing to glob -- this expected-
  # repos list is the only mechanism that can ever catch it.
  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"etch-cli:absent"* ]]
}

@test "_git_hooks_gap_repos distinguishes an absent repo from a no-Makefile repo by label, not just by presence in output" {
  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  # ai-devops: real repo, no Makefile -- bare name, unchanged shape.
  [[ "$output" == *"ai-devops"* ]]
  [[ "$output" != *"ai-devops:absent"* ]]
  # etch-cli: no directory at all -- the new distinct label.
  [[ "$output" == *"etch-cli:absent"* ]]
}

@test "_git_hooks_gap_repos prints nothing and returns 0 when HOOK_EXPECTED_REPOS is empty" {
  HOOK_EXPECTED_REPOS=()
  run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_git_hooks_discover emits nothing on stderr for a repo with no Makefile" {
  # The `[[ -f Makefile ]]` guard is not a correctness guard — grep exits 2
  # on a missing file, so the repo is excluded either way. Its actual job is
  # keeping grep's "No such file or directory" off stderr during the weekly
  # sweep. Assert that directly, or the guard is only "mutation-visible"
  # because grep's stderr leaks into bats' combined $output.
  local _stderr
  _stderr="$(_git_hooks_discover 2>&1 1>/dev/null)"
  [ -z "${_stderr}" ]
}

# ── install-hooks target in a subdirectory Makefile (backlog row 101) ───────
#
# terraform_ansible keeps its install-hooks target in ansible/Makefile, and
# its root Makefile carries none. Reading the root Makefile alone left that
# repo undiscovered, so its cp-installed hooks were never refreshed, and
# mislabelled it ":no-target". Each test below builds its own isolated tree
# so the shared setup() fixtures stay out of its output.

# _build_subdir_target_repo REPO_BASE NAME SUBDIR... creates REPO_BASE/NAME
# as a real repo with a root Makefile that has no install-hooks target, and
# one TRACKED SUBDIR/Makefile per SUBDIR that does. Tracked, because the
# resolver derives the candidate set from `git ls-files`.
_build_subdir_target_repo() {
  local _repo="$1/$2"
  shift 2
  git init -q "${_repo}"
  printf 'lint:\n\t@true\n' > "${_repo}/Makefile"
  local _sub
  for _sub in "$@"; do
    mkdir -p "${_repo}/${_sub}"
    # The real shape: terraform_ansible's ansible/Makefile carries a help
    # comment after the colon, so an end-anchored match must not pass here.
    printf 'install-hooks:   ## Install git hooks\n\t@true\n' > "${_repo}/${_sub}/Makefile"
    git -C "${_repo}" add "${_sub}/Makefile"
  done
  git -C "${_repo}" add Makefile
  git -C "${_repo}" commit -q -m init
}

@test "_git_hooks_discover finds a repo whose only install-hooks target is in a tracked subdirectory Makefile" {
  local _base="${TESTDIR}/subdir-discover"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "multi-project" "ansible"

  PERSONAL_GITREPOS="${_base}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [ "$output" = "${_base}/multi-project"$'\t'"${_base}/multi-project/ansible" ]
}

@test "_git_hooks_gap_repos does not report a listed repo whose install-hooks target is in a subdirectory Makefile" {
  local _base="${TESTDIR}/subdir-gap"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "multi-project" "ansible"
  # Positive control in the same tree: a root Makefile with no target
  # anywhere must still be reported, so an empty output cannot mean the
  # function stopped reporting altogether.
  mkdir -p "${_base}/plain-no-target"
  git init -q "${_base}/plain-no-target"
  printf 'lint:\n\t@true\n' > "${_base}/plain-no-target/Makefile"

  HOOK_EXPECTED_REPOS=(multi-project plain-no-target)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "plain-no-target:no-target" ]
}

@test "install_git_hooks_all_repos refreshes a stale hook installed from a subdirectory Makefile and reports it by repo name" {
  # The terraform_ansible shape end to end: target in ansible/Makefile,
  # hook scripts in ansible/scripts/, a recipe that cp's them to the
  # toplevel .git/hooks, and a pre-push already installed from an older
  # revision. Before the fix the sweep never ran this recipe, so the stale
  # copy survived every weekly run.
  local _base="${TESTDIR}/subdir-sweep"
  local _repo="${_base}/multi-project"
  mkdir -p "${_repo}/ansible/scripts"
  git init -q "${_repo}"
  printf 'lint:\n\t@true\n' > "${_repo}/Makefile"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\necho current-%s\n' "${_hook}" > "${_repo}/ansible/scripts/${_hook}"
    chmod +x "${_repo}/ansible/scripts/${_hook}"
  done
  printf 'install-hooks:\n\tcp scripts/pre-commit scripts/pre-push scripts/commit-msg "$$(git rev-parse --show-toplevel)/.git/hooks/"\n' \
    > "${_repo}/ansible/Makefile"
  git -C "${_repo}" add Makefile ansible
  git -C "${_repo}" commit -q -m init
  cp "${_repo}/ansible/scripts/pre-commit" "${_repo}/ansible/scripts/commit-msg" "${_repo}/.git/hooks/"
  printf '#!/usr/bin/env bash\necho stale-pre-push\n' > "${_repo}/.git/hooks/pre-push"
  chmod +x "${_repo}/.git/hooks/pre-commit" "${_repo}/.git/hooks/pre-push" "${_repo}/.git/hooks/commit-msg"

  HOOK_EXPECTED_REPOS=(multi-project)
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 checked, 1 updated (multi-project), 0 gaps"* ]]
  cmp -s "${_repo}/.git/hooks/pre-push" "${_repo}/ansible/scripts/pre-push"
}

@test "a repo with install-hooks targets in two subdirectory Makefiles is not discovered and is reported as ambiguous" {
  # Hooks are repo-wide, so two recipes would overwrite each other and
  # choosing one would be a guess. The distinct label keeps the report from
  # telling the operator to add a target that already exists twice.
  local _base="${TESTDIR}/subdir-ambiguous"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "two-targets" "ansible" "proxmox"

  PERSONAL_GITREPOS="${_base}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  HOOK_EXPECTED_REPOS=(two-targets)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "two-targets:ambiguous" ]

  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"two-targets: install-hooks target in more than one subdirectory Makefile"* ]]
}

@test "_git_hooks_target_dir prefers the root Makefile's target over any subdirectory target" {
  local _base="${TESTDIR}/subdir-root-wins"
  mkdir -p "${_base}"
  # Two subdirectory targets as well, so a resolver that consulted the
  # subdirectories first would answer ambiguous rather than root.
  _build_subdir_target_repo "${_base}" "both" "ansible" "proxmox"
  # The real root shape: dotfiles' own target carries a prerequisite.
  printf 'install-hooks: ledger-symlink\n\t@true\nledger-symlink:\n\t@true\n' > "${_base}/both/Makefile"

  run _git_hooks_target_dir "${_base}/both"
  [ "$status" -eq 0 ]
  [ "$output" = "${_base}/both" ]
}

@test "_git_hooks_target_dir ignores an untracked subdirectory Makefile" {
  local _base="${TESTDIR}/subdir-untracked"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "scratch-only"
  mkdir -p "${_base}/scratch-only/scratch"
  printf 'install-hooks:\n\t@true\n' > "${_base}/scratch-only/scratch/Makefile"

  run _git_hooks_target_dir "${_base}/scratch-only"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "_git_hooks_target_dir ignores a tracked Makefile two directories down" {
  local _base="${TESTDIR}/subdir-too-deep"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "deep" "a/b"

  run _git_hooks_target_dir "${_base}/deep"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "install_git_hooks_all_repos never runs make in an untracked sibling of a newline-named tracked subdirectory" {
  # security-review finding: discover's output is newline-framed, so a
  # tracked "x<NL>y/Makefile" split into two records and the sweep ran
  # `make -C <repo>/x` -- an UNTRACKED Makefile. The marker proves whether
  # that recipe ran; the tracked one's target is deliberately spelled so the
  # resolver's own grep would never pick x/ on its own.
  local _base="${TESTDIR}/subdir-newline"
  local _repo="${_base}/nl-repo"
  local _marker="${TESTDIR}/untracked-x-ran"
  local _nl_dir=$'x\ny'
  mkdir -p "${_repo}/${_nl_dir}" "${_repo}/x"
  git init -q "${_repo}"
  printf 'lint:\n\t@true\n' > "${_repo}/Makefile"
  printf 'install-hooks:\n\t@true\n' > "${_repo}/${_nl_dir}/Makefile"
  git -C "${_repo}" add Makefile "${_nl_dir}/Makefile"
  git -C "${_repo}" commit -q -m init
  printf 'install-hooks :\n\ttouch "%s"\n' "${_marker}" > "${_repo}/x/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ ! -e "${_marker}" ]
  [[ "$output" == *"0 checked"* ]]
}

@test "install_git_hooks_all_repos never runs make in a directory named by the tail of a newline-named repo" {
  # Same framing break one level up: a repo directory "nl<NL>repo" split
  # discover's record so the second line read `repo<TAB><base>/nl`, and the
  # sweep ran make in <base>/nl -- a plain directory that is not a repo.
  local _base="${TESTDIR}/repo-newline"
  local _marker="${TESTDIR}/plain-nl-ran"
  local _nl_repo="${_base}/"$'nl\nrepo'
  mkdir -p "${_nl_repo}" "${_base}/nl"
  git init -q "${_nl_repo}"
  printf 'install-hooks:\n\t@true\n' > "${_nl_repo}/Makefile"
  printf 'install-hooks:\n\ttouch "%s"\n' "${_marker}" > "${_base}/nl/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ ! -e "${_marker}" ]
  [[ "$output" == *"0 checked"* ]]
}

@test "install_git_hooks_all_repos never runs make in an untracked sibling of a tab-suffixed tracked subdirectory" {
  # security-review cycle 2: `IFS=$'\t' read` strips a trailing tab from the
  # last field, so a tracked "ans<TAB>/Makefile" resolved to <repo>/ans --
  # an untracked sibling.
  local _base="${TESTDIR}/subdir-tab"
  local _repo="${_base}/tab-repo"
  local _marker="${TESTDIR}/untracked-ans-ran"
  local _tab_dir=$'ans\t'
  mkdir -p "${_repo}/${_tab_dir}" "${_repo}/ans"
  git init -q "${_repo}"
  printf 'lint:\n\t@true\n' > "${_repo}/Makefile"
  printf 'install-hooks:\n\t@true\n' > "${_repo}/${_tab_dir}/Makefile"
  git -C "${_repo}" add Makefile "${_tab_dir}/Makefile"
  git -C "${_repo}" commit -q -m init
  printf 'install-hooks:\n\ttouch "%s"\n' "${_marker}" > "${_repo}/ans/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ ! -e "${_marker}" ]
  [[ "$output" == *"0 checked"* ]]
}

@test "install_git_hooks_all_repos never runs make in a directory named by the head of a tab-named repo" {
  # Discovery's tab guard, pinned: a repo "tb<TAB>repo" would split into
  # _dir=<base>/tb and a make dir starting "repo", so without the guard the
  # record names the wrong directory.
  local _base="${TESTDIR}/repo-tab"
  local _tab_repo="${_base}/"$'tb\trepo'
  local _marker="${TESTDIR}/tab-repo-ran"
  mkdir -p "${_tab_repo}"
  git init -q "${_tab_repo}"
  printf 'install-hooks:\n\ttouch "%s"\n' "${_marker}" > "${_tab_repo}/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ ! -e "${_marker}" ]
  [[ "$output" == *"0 checked"* ]]
}

@test "_git_hooks_target_dir does not block on a FIFO in place of a tracked subdirectory Makefile" {
  # security-review cycle 3: grep on a FIFO blocks forever, and the resolver
  # runs for every repo on each weekly -t update, so one such file hung the
  # whole update. `timeout` bounds the RED case; 124 means it blocked.
  local _base="${TESTDIR}/subdir-fifo"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "fifo-repo" "sub"
  rm "${_base}/fifo-repo/sub/Makefile"
  mkfifo "${_base}/fifo-repo/sub/Makefile"

  run timeout 10 bash -c 'source "$1"; _git_hooks_target_dir "$2"' _ \
    "${REPO_ROOT}/lib/git_hooks.sh" "${_base}/fifo-repo"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "a skipped candidate does not count as a Makefile: FIFO-only repo is rc 4 and reported by bare name" {
  # The contract says a skipped candidate is reported as missing. Every other
  # FIFO fixture carries a root Makefile, which answers rc 1 on its own, so
  # counting the skipped candidate as present would pass them all.
  local _base="${TESTDIR}/fifo-only"
  local _repo="${_base}/fifo-only-repo"
  mkdir -p "${_repo}/sub"
  git init -q "${_repo}"
  printf 'install-hooks:\n\t@true\n' > "${_repo}/sub/Makefile"
  git -C "${_repo}" add sub/Makefile
  git -C "${_repo}" commit -q -m init
  rm "${_repo}/sub/Makefile"
  mkfifo "${_repo}/sub/Makefile"

  run timeout 10 bash -c 'source "$1"; _git_hooks_target_dir "$2"' _ \
    "${REPO_ROOT}/lib/git_hooks.sh" "${_repo}"
  [ "$status" -eq 4 ]

  run timeout 10 bash -c 'source "$1"; HOOK_EXPECTED_REPOS=(fifo-only-repo); PERSONAL_GITREPOS="$2" _git_hooks_gap_repos' _ \
    "${REPO_ROOT}/lib/git_hooks.sh" "${_base}"
  [ "$status" -eq 0 ]
  [ "$output" = "fifo-only-repo" ]
}

@test "a skipped candidate does not count as a Makefile: tab-named-only repo is rc 4 and reported by bare name" {
  # The name guard's half of the same contract. The FIFO test above pins
  # the regular-file skip; this pins the tab/newline skip.
  local _base="${TESTDIR}/tab-only"
  local _repo="${_base}/tab-only-repo"
  local _tab_dir=$'ans\t'
  mkdir -p "${_repo}/${_tab_dir}"
  git init -q "${_repo}"
  printf 'install-hooks:\n\t@true\n' > "${_repo}/${_tab_dir}/Makefile"
  git -C "${_repo}" add "${_tab_dir}/Makefile"
  git -C "${_repo}" commit -q -m init

  run _git_hooks_target_dir "${_repo}"
  [ "$status" -eq 4 ]

  HOOK_EXPECTED_REPOS=(tab-only-repo)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "tab-only-repo" ]
}

@test "_git_hooks_target_dir does not block on a FIFO as the root Makefile" {
  # The root arm's own regular-file test. grep on a FIFO blocks forever,
  # and nothing else in the suite puts a non-regular file at the root.
  local _base="${TESTDIR}/root-fifo"
  local _repo="${_base}/root-fifo-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  mkfifo "${_repo}/Makefile"

  run timeout 10 bash -c 'source "$1"; _git_hooks_target_dir "$2"' _ \
    "${REPO_ROOT}/lib/git_hooks.sh" "${_repo}"
  [ "$status" -eq 4 ]
  [ -z "$output" ]
}

@test "a near-miss target name is not the install-hooks target, at the root or one level down" {
  # The match is `^install-hooks:` -- anchored and colon-terminated. A
  # prefix-sharing target or an indented mention must not count, or the sweep
  # would run a recipe that does not exist and report a make failure instead
  # of :no-target.
  local _base="${TESTDIR}/near-miss"
  local _near=$'install-hooks-check:\n\t@true\n  # install-hooks: mentioned, not declared\n'
  mkdir -p "${_base}/root-near" "${_base}/sub-near/sub"
  git init -q "${_base}/root-near"
  printf '%s' "${_near}" > "${_base}/root-near/Makefile"
  git init -q "${_base}/sub-near"
  printf 'lint:\n\t@true\n' > "${_base}/sub-near/Makefile"
  printf '%s' "${_near}" > "${_base}/sub-near/sub/Makefile"
  git -C "${_base}/sub-near" add Makefile sub/Makefile
  git -C "${_base}/sub-near" commit -q -m init

  run _git_hooks_target_dir "${_base}/root-near"
  [ "$status" -eq 1 ]
  run _git_hooks_target_dir "${_base}/sub-near"
  [ "$status" -eq 1 ]

  HOOK_EXPECTED_REPOS=(root-near sub-near)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "root-near:no-target"$'\n'"sub-near:no-target" ]
}

@test "_git_hooks_target_dir resolves a committed symlinked Makefile that points inside the repo" {
  # A symlink is a legitimate way to share one Makefile between components.
  # Write access to the operator's own checkout is outside this code's threat
  # model (anyone holding it can edit the tracked Makefile directly), so a
  # symlinked candidate is not rejected on principle.
  local _base="${TESTDIR}/subdir-symlink-in-repo"
  local _repo="${_base}/shared-mk"
  mkdir -p "${_repo}/mk" "${_repo}/ans"
  git init -q "${_repo}"
  printf 'install-hooks:\n\t@true\n' > "${_repo}/mk/ans.mk"
  ln -s ../mk/ans.mk "${_repo}/ans/Makefile"
  git -C "${_repo}" add mk/ans.mk ans/Makefile
  git -C "${_repo}" commit -q -m init

  run _git_hooks_target_dir "${_repo}"
  [ "$status" -eq 0 ]
  [ "$output" = "${_repo}/ans" ]
}

# _build_no_root_makefile_repo REPO_BASE NAME SUBDIR RECIPE_TARGET creates a
# repo with NO root Makefile and one tracked SUBDIR/Makefile whose only
# target is RECIPE_TARGET. Every other fixture in this section carries a
# root Makefile, so without this a discovery that silently required one
# would pass them all.
_build_no_root_makefile_repo() {
  local _repo="$1/$2"
  git init -q "${_repo}"
  mkdir -p "${_repo}/$3"
  printf '%s:\n\t@true\n' "$4" > "${_repo}/$3/Makefile"
  git -C "${_repo}" add "$3/Makefile"
  git -C "${_repo}" commit -q -m init
}

@test "_git_hooks_discover finds a subdirectory target in a repo with no root Makefile" {
  local _base="${TESTDIR}/no-root-target"
  mkdir -p "${_base}"
  _build_no_root_makefile_repo "${_base}" "sub-only" "ansible" "install-hooks"

  PERSONAL_GITREPOS="${_base}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [ "$output" = "${_base}/sub-only"$'\t'"${_base}/sub-only/ansible" ]
}

@test "_git_hooks_gap_repos labels a repo with only target-less subdirectory Makefiles :no-target, not no Makefile" {
  # The bare-name label means "no Makefile at all" and tells the operator to
  # add hook scripts AND a target. A repo that already has Makefiles, just
  # none carrying the target, needs only the target.
  local _base="${TESTDIR}/no-root-no-target"
  mkdir -p "${_base}"
  _build_no_root_makefile_repo "${_base}" "sub-lint" "ansible" "lint"
  # Control: a repo with no Makefile anywhere keeps the bare-name label.
  mkdir -p "${_base}/empty-repo"
  git init -q "${_base}/empty-repo"

  HOOK_EXPECTED_REPOS=(sub-lint empty-repo)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "sub-lint:no-target"$'\n'"empty-repo" ]
}

@test "a repo whose tracked Makefiles cannot be listed is reported :unreadable, never :no-target" {
  # test-quality-review finding: a corrupt index makes `git ls-files` exit
  # 128 while `rev-parse` still succeeds, so the repo passes discovery's
  # guard, the target in ansible/Makefile is invisible, and the report blamed
  # a missing target that exists.
  local _base="${TESTDIR}/subdir-unreadable"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "bad-index" "ansible"
  printf 'garbage' > "${_base}/bad-index/.git/index"
  run env -u GIT_DIR git -C "${_base}/bad-index" ls-files
  [ "$status" -ne 0 ]

  PERSONAL_GITREPOS="${_base}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  HOOK_EXPECTED_REPOS=(bad-index)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "bad-index:unreadable" ]

  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"bad-index: could not list tracked Makefiles"* ]]
  [[ "$output" != *"no install-hooks target"* ]]
}

# _build_locked_root_repo REPO_BASE NAME: a root Makefile that DOES declare
# install-hooks but cannot be read, plus a tracked ansible/Makefile that also
# declares it. A resolver that treats the unreadable root as "no target"
# falls through and resolves ansible/ -- the wrong directory.
_build_locked_root_repo() {
  _build_subdir_target_repo "$1" "$2" "ansible"
  printf 'install-hooks:\n\t@true\n' > "$1/$2/Makefile"
  chmod 000 "$1/$2/Makefile"
}

_skip_if_root_reads_anything() {
  # root reads a mode-000 file, so the unreadable case cannot be built.
  [[ "$(id -u)" -ne 0 ]] || skip "running as root: mode 000 does not block reads"
}

@test "_git_hooks_target_dir refuses an unreadable root Makefile with rc 5, never a subdirectory target" {
  _skip_if_root_reads_anything
  local _base="${TESTDIR}/root-locked"
  mkdir -p "${_base}"
  _build_locked_root_repo "${_base}" "locked"
  # Control: the fixture really is unreadable to grep.
  run grep -q '^install-hooks:' "${_base}/locked/Makefile"
  [ "$status" -eq 2 ]

  run _git_hooks_target_dir "${_base}/locked"
  [ "$status" -eq 5 ]
  # No resolved directory, and no grep error leaking onto the terminal.
  [ -z "$output" ]
}

@test "an unreadable root Makefile is reported :root-unreadable, never :no-target or a subdirectory install" {
  _skip_if_root_reads_anything
  local _base="${TESTDIR}/root-locked-sweep"
  mkdir -p "${_base}"
  _build_locked_root_repo "${_base}" "locked"

  PERSONAL_GITREPOS="${_base}" run _git_hooks_discover
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  HOOK_EXPECTED_REPOS=(locked)
  PERSONAL_GITREPOS="${_base}" run _git_hooks_gap_repos
  [ "$status" -eq 0 ]
  [ "$output" = "locked:root-unreadable" ]

  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"locked: root Makefile could not be read"* ]]
  [[ "$output" != *"no install-hooks target"* ]]
  [[ "$output" != *"could not list tracked Makefiles"* ]]
}

@test "_git_hooks_target_dir ignores a leaked GIT_DIR when listing subdirectory Makefiles" {
  # A pre-push hook pushed from a worktree exports GIT_DIR, and this repo's
  # pre-push runs `make test`. Unstripped, ls-files would list the DECOY's
  # index, which tracks no subdirectory Makefile, and the real target would
  # vanish.
  local _base="${TESTDIR}/subdir-git-dir-leak"
  mkdir -p "${_base}"
  _build_subdir_target_repo "${_base}" "real" "ansible"
  _build_subdir_target_repo "${_base}" "decoy"

  GIT_DIR="${_base}/decoy/.git" run _git_hooks_target_dir "${_base}/real"
  [ "$status" -eq 0 ]
  [ "$output" = "${_base}/real/ansible" ]
}

# ── Task 4: install_git_hooks_all_repos sweep fixtures ──────────────────────
#
# Deliberately isolated from the shared 9-fixture tree built in setup()
# above: the sweep genuinely invokes `make` (real, not mocked — this file's
# setup() never calls load_mocks) and asserts on real filesystem state
# before/after, so each test below builds its own small PERSONAL_GITREPOS
# tree rather than reusing the Task 1-3 tree's Makefiles, which were never
# written to be run.

# _sweep_build_cp_repo creates REPO_BASE/NAME as a real git repo whose
# install-hooks target really `cp`s three hook files from scripts/ into
# .git/hooks — the real four-of-six-repo shape (repo-structure.md) — and
# writes MARKER_DIR/NAME.ran as its last step. The marker proves the
# recipe genuinely executed; a `make` mock never touches the filesystem
# and would pass an "unchanged ⇒ not updated" assertion for the wrong
# reason (tdd.md section E, mock fidelity).
_sweep_build_cp_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}/scripts"
  git init -q "${_repo}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/scripts/${_hook}"
    chmod +x "${_repo}/scripts/${_hook}"
  done
  printf 'install-hooks:\n\tmkdir -p .git/hooks\n\tcp scripts/pre-commit scripts/pre-push scripts/commit-msg .git/hooks/\n\tchmod +x .git/hooks/pre-commit .git/hooks/pre-push .git/hooks/commit-msg\n\ttouch "%s/%s.ran"\n' \
    "${_marker_dir}" "${_name}" > "${_repo}/Makefile"
}

# _sweep_seed_installed pre-installs REPO's hooks by directly cp-ing its own
# scripts/ content into .git/hooks — the "already current" state a
# perfectly up-to-date box is in before the sweep ever runs `make`. Used to
# prove the sweep reports checked-not-updated for a repo whose content
# genuinely does not change across the make call.
_sweep_seed_installed() {
  local _repo="$1"
  mkdir -p "${_repo}/.git/hooks"
  cp "${_repo}/scripts/pre-commit" "${_repo}/scripts/pre-push" "${_repo}/scripts/commit-msg" "${_repo}/.git/hooks/"
  chmod +x "${_repo}/.git/hooks/pre-commit" "${_repo}/.git/hooks/pre-push" "${_repo}/.git/hooks/commit-msg"
}

# _sweep_build_gitpath_repo REPO_BASE NAME
# Builds REPO_BASE/NAME as a repo whose install-hooks recipe resolves its
# destination via `git rev-parse --git-path hooks` -- the shape ai-config
# and math use, and the ONLY shape that can observe a leaked GIT_DIR
# redirecting the install. A literal `.git/hooks` recipe (see
# _sweep_build_cp_repo above) lands in the swept repo either way, because
# make -C sets cwd, so it cannot fail when the strip is absent. Isolated
# via REPO_BASE like every other sweep fixture in this section, rather
# than reusing setup()'s shared PERSONAL_GITREPOS tree (which already
# carries other discoverable install-hooks targets that would otherwise
# also get swept and muddy this test's provenance).
_sweep_build_gitpath_repo() {
  local _repo_base="$1" _name="$2"
  local _repo="${_repo_base}/${_name}"
  git init -q "${_repo}"
  mkdir -p "${_repo}/scripts"
  local _h
  for _h in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "${_repo}/scripts/${_h}"
    chmod +x "${_repo}/scripts/${_h}"
  done
  printf 'install-hooks:\n\t@d="$$(git rev-parse --git-path hooks)"; mkdir -p "$$d"; cp scripts/pre-commit scripts/pre-push scripts/commit-msg "$$d/"; chmod +x "$$d/pre-commit" "$$d/pre-push" "$$d/commit-msg"\n' \
    > "${_repo}/Makefile"
}

@test "install_git_hooks_all_repos strips GIT_DIR so hooks land in the swept repo, not the leaked one" {
  local _base="${TESTDIR}/sweep-gitdir-leak"
  mkdir -p "${_base}"
  _sweep_build_gitpath_repo "${_base}" "target-repo"

  # A second real repo that a leaked GIT_DIR will point at. It is outside
  # _base, so the sweep never discovers it directly -- the only way it
  # could be touched is via a leaked GIT_DIR redirecting target-repo's own
  # install-hooks call into it.
  local _leaked="${TESTDIR}/leaked-repo"
  git init -q "${_leaked}"

  # env GIT_DIR=... must wrap the whole sweep (a real bash -c subshell,
  # sourcing the library fresh), not just one internal call -- a bats
  # `run` of an already-sourced function would not carry the var into
  # make's environment the way a real leaked push does. Both lib/helpers.sh
  # (run_cmd, log_info, log_warn) and lib/git_hooks.sh must be sourced,
  # in that order, matching setup_env.sh's own sourcing order -- git_hooks.sh
  # does not source helpers.sh itself.
  run env GIT_DIR="${_leaked}/.git" bash -c "
    source '${BATS_TEST_DIRNAME}/../../lib/helpers.sh'
    source '${BATS_TEST_DIRNAME}/../../lib/git_hooks.sh'
    HOOK_EXPECTED_REPOS=()
    PERSONAL_GITREPOS='${_base}' install_git_hooks_all_repos
  "

  # The load-bearing assertion: destination is the swept repo.
  [ -x "${_base}/target-repo/.git/hooks/pre-commit" ]
  # And NOT the leaked one.
  [ ! -e "${_leaked}/.git/hooks/pre-commit" ]
}

@test "install_git_hooks_all_repos strips GIT_COMMON_DIR so hooks land in the swept repo, not the leaked one" {
  local _base="${TESTDIR}/sweep-gitcommondir-leak"
  mkdir -p "${_base}"
  _sweep_build_gitpath_repo "${_base}" "target-repo"

  # A second real repo that a leaked GIT_COMMON_DIR will point at. It is
  # outside _base, so the sweep never discovers it directly -- the only way
  # it could be touched is via a leaked GIT_COMMON_DIR redirecting
  # target-repo's own install-hooks call into it. Measured: GIT_COMMON_DIR
  # redirects `git rev-parse --git-path hooks` exactly like GIT_DIR does --
  # it is not mere symmetry with the read-path strip, it is a second real
  # redirect vector this production line must also close.
  local _leaked="${TESTDIR}/leaked-repo"
  git init -q "${_leaked}"

  run env GIT_COMMON_DIR="${_leaked}/.git" bash -c "
    source '${BATS_TEST_DIRNAME}/../../lib/helpers.sh'
    source '${BATS_TEST_DIRNAME}/../../lib/git_hooks.sh'
    HOOK_EXPECTED_REPOS=()
    PERSONAL_GITREPOS='${_base}' install_git_hooks_all_repos
  "

  # The load-bearing assertion: destination is the swept repo.
  [ -x "${_base}/target-repo/.git/hooks/pre-commit" ]
  # And NOT the leaked one.
  [ ! -e "${_leaked}/.git/hooks/pre-commit" ]
}

@test "install_git_hooks_all_repos on a clean tree returns 0 and reports checked equal to the discovered count" {
  local _base="${TESTDIR}/sweep-clean"
  local _markers="${TESTDIR}/sweep-clean-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "repo-one" "${_markers}"
  _sweep_build_cp_repo "${_base}" "repo-two" "${_markers}"
  _sweep_seed_installed "${_base}/repo-one"
  _sweep_seed_installed "${_base}/repo-two"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 checked"* ]]
}

# _sweep_build_failing_repo creates a repo whose install-hooks target writes
# its own marker (proving it ran) and then exits 1 — the failure the
# fail-closed loop must survive without stopping the repos discovered
# after it.
_sweep_build_failing_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  printf 'install-hooks:\n\ttouch "%s/%s.ran"\n\texit 1\n' \
    "${_marker_dir}" "${_name}" > "${_repo}/Makefile"
}

@test "install_git_hooks_all_repos returns 1 when a repo's make fails, AND every repo discovered after it still ran" {
  # Names are prefixed aaa-/bbb-/ccc- to fix discovery order regardless of
  # locale/glob collation: aaa-failing must be attempted before the other
  # two for this test to prove anything about "after it".
  local _base="${TESTDIR}/sweep-fail"
  local _markers="${TESTDIR}/sweep-fail-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_failing_repo "${_base}" "aaa-failing" "${_markers}"
  _sweep_build_cp_repo "${_base}" "bbb-ok" "${_markers}"
  _sweep_build_cp_repo "${_base}" "ccc-ok" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 1 ]
  [ -f "${_markers}/aaa-failing.ran" ]
  [ -f "${_markers}/bbb-ok.ran" ]
  [ -f "${_markers}/ccc-ok.ran" ]
}

# _sweep_build_loud_repo's recipe line is NOT @-prefixed. Without `-s`, make
# prints the recipe line's own command text ("echo LOUD-RECIPE-MARKER")
# before running it; with `-s` only the command's real stdout
# ("LOUD-RECIPE-MARKER") appears. Only the command-text line distinguishes
# the two — the echoed word itself would appear in the sweep's output
# either way.
_sweep_build_loud_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  printf 'install-hooks:\n\techo LOUD-RECIPE-MARKER\n\ttouch "%s/%s.ran"\n' \
    "${_marker_dir}" "${_name}" > "${_repo}/Makefile"
}

@test "install_git_hooks_all_repos invokes make with -s, suppressing the recipe's own command transcript" {
  local _base="${TESTDIR}/sweep-loud"
  local _markers="${TESTDIR}/sweep-loud-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_loud_repo "${_base}" "loud-repo" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # loud-repo installs no hooks at all, so check_complete counts a gap --
  # rc=2 (partial success), not rc=0 -- under the widened contract.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/loud-repo.ran" ]
  [[ "$output" == *"LOUD-RECIPE-MARKER"* ]]
  [[ "$output" != *"echo LOUD-RECIPE-MARKER"* ]]
}

@test "install_git_hooks_all_repos reports checked-not-updated for a repo whose real cp recipe changes nothing" {
  local _base="${TESTDIR}/sweep-unchanged"
  local _markers="${TESTDIR}/sweep-unchanged-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "current-repo" "${_markers}"
  # Pre-seed .git/hooks with the SAME bytes the recipe's own cp will write —
  # the "already current" state a perfectly up-to-date box is in. The
  # recipe still genuinely runs (proven by the marker); the point is that
  # its cp is a content no-op.
  _sweep_seed_installed "${_base}/current-repo"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  [ -f "${_markers}/current-repo.ran" ]
  [[ "$output" == *"0 updated"* ]]
  [[ "$output" != *"current-repo"* ]]
}

# _sweep_build_symlink_repo installs hooks as symlinks into SOURCE_FILE —
# the other two of six real repos' install-hooks shape (`ln -sf`). The
# recipe rewrites SOURCE_FILE's own content as one of its steps, which is a
# deliberate test artifice (plan Task 4: "the ln -sf unchanged branch is
# unfalsifiable by re-running make"): a symlinked hook tracks its source
# continuously, so nothing about re-running `make` alone can ever change
# its digest. This proves the digest mechanism is CAPABLE of seeing a
# symlink-target change; it does not prove the sweep ever observes one in
# production, where nothing mutates the source between the two digest
# reads the sweep takes.
_sweep_build_symlink_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3" _source_file="$4"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  printf 'install-hooks:\n\techo mutated > "%s"\n\tmkdir -p .git/hooks\n\tln -sf "%s" .git/hooks/pre-commit\n\tln -sf "%s" .git/hooks/pre-push\n\tln -sf "%s" .git/hooks/commit-msg\n\ttouch "%s/%s.ran"\n' \
    "${_source_file}" "${_source_file}" "${_source_file}" "${_source_file}" "${_marker_dir}" "${_name}" \
    > "${_repo}/Makefile"
}

@test "install_git_hooks_all_repos reports updated for a symlink-install repo when its source is mutated between digests" {
  local _base="${TESTDIR}/sweep-symlink"
  local _markers="${TESTDIR}/sweep-symlink-markers"
  local _source="${TESTDIR}/symlink-hook-source.sh"
  mkdir -p "${_base}" "${_markers}"
  printf '#!/usr/bin/env bash\necho original\n' > "${_source}"
  chmod +x "${_source}"
  _sweep_build_symlink_repo "${_base}" "symlinked-repo" "${_markers}" "${_source}"
  # Pre-install: the symlinks already exist and point at the (as yet
  # unmutated) source, mirroring a box that already ran install-hooks once.
  mkdir -p "${_base}/symlinked-repo/.git/hooks"
  ln -sf "${_source}" "${_base}/symlinked-repo/.git/hooks/pre-commit"
  ln -sf "${_source}" "${_base}/symlinked-repo/.git/hooks/pre-push"
  ln -sf "${_source}" "${_base}/symlinked-repo/.git/hooks/commit-msg"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  [ -f "${_markers}/symlinked-repo.ran" ]
  [[ "$output" == *"1 updated"* ]]
  [[ "$output" == *"symlinked-repo"* ]]
}

@test "install_git_hooks_all_repos never counts a repo as updated when either digest is digest-error" {
  # commit-msg starts unreadable (mode 000), so the pre-digest is the
  # literal "digest-error" marker. The recipe's own chmod 755 repairs it,
  # so the post-digest is a real, DIFFERENT hex digest -- chmod +x alone
  # only adds the execute bit and leaves the file unreadable, which would
  # make the post-digest ALSO "digest-error" and leave this test unable to
  # distinguish "the guard works" from "the guard was never exercised"
  # (tdd.md section F: a hand-built fixture that quietly encodes a wrong
  # belief, here about what "repairs" a permission problem). Without the
  # explicit "never compare digest-error" guard, a naive
  # "${_pre} != ${_post}" comparison would see two different strings and
  # wrongly count this as updated -- exactly the false-PASS the guard
  # exists to prevent.
  local _base="${TESTDIR}/sweep-digest-error"
  local _markers="${TESTDIR}/sweep-digest-error-markers"
  mkdir -p "${_base}" "${_markers}"
  local _repo="${_base}/broken-repo"
  mkdir -p "${_repo}/.git/hooks"
  git init -q "${_repo}"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/.git/hooks/pre-commit"
  chmod +x "${_repo}/.git/hooks/pre-commit"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/.git/hooks/pre-push"
  chmod +x "${_repo}/.git/hooks/pre-push"
  printf 'AAA' > "${_repo}/.git/hooks/commit-msg"
  chmod 000 "${_repo}/.git/hooks/commit-msg"
  printf 'install-hooks:\n\tchmod 755 .git/hooks/commit-msg\n\ttouch "%s/broken-repo.ran"\n' \
    "${_markers}" > "${_repo}/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # broken-repo lands in the "unknown" clause, so rc=2 (partial success)
  # under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/broken-repo.ran" ]
  [[ "$output" == *"0 updated"* ]]
  # broken-repo legitimately appears in the "unknown" clause now (a
  # digest-error pre-read is exactly the shape that outcome exists to
  # report) -- the assertion that matters is that it's never inside
  # "updated", not that its name never appears anywhere in the output.
  [[ "$output" != *"updated (broken-repo"* ]]
  [[ "$output" == *"1 unknown"* ]]
  [[ "$output" == *"broken-repo: hooks unreadable"* ]]

  # Guard the guard: prove the recipe genuinely left the repo in a real,
  # non-error digest state, so the "0 updated" assertion above is proof
  # the digest-error guard fired, not a coincidence of both reads erroring.
  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9a-f]{64}$ ]]
}

@test "install_git_hooks_all_repos never counts a repo as updated when the recipe itself leaves a hook unreadable" {
  # The mirror image of the previous test: pre-digest is REAL (all three
  # hooks readable), and the recipe's own chmod 000 makes commit-msg
  # unreadable, so the post-digest becomes "digest-error". This isolates
  # the "${_post} != digest-error" clause specifically -- the previous
  # test's pre=error/post=real shape cannot catch a mutation that drops
  # this clause, since removing it there still leaves the correct result
  # for an unrelated reason (pre-digest already excludes the repo).
  local _base="${TESTDIR}/sweep-digest-error-post"
  local _markers="${TESTDIR}/sweep-digest-error-post-markers"
  mkdir -p "${_base}" "${_markers}"
  local _repo="${_base}/regressing-repo"
  mkdir -p "${_repo}/.git/hooks"
  git init -q "${_repo}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/.git/hooks/${_hook}"
    chmod +x "${_repo}/.git/hooks/${_hook}"
  done
  printf 'install-hooks:\n\tchmod 000 .git/hooks/commit-msg\n\ttouch "%s/regressing-repo.ran"\n' \
    "${_markers}" > "${_repo}/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # regressing-repo lands in the "gaps" clause, so rc=2 (partial success)
  # under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/regressing-repo.ran" ]
  # An unreadable commit-msg is correctly a GAP (check_complete's -x guard
  # can't see it as executable either), so the repo legitimately appears
  # in the gaps clause -- the assertion that matters is that it never
  # appears inside the "updated" reporting, which "0 updated" with no
  # trailing parenthetical (only added when the updated list is
  # non-empty) already proves.
  [[ "$output" == *"0 updated"* ]]
  [[ "$output" != *"updated (regressing-repo"* ]]

  # Guard the guard: prove the recipe genuinely left the repo unreadable,
  # so the "0 updated" assertion above is proof the guard fired.
  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 1 ]
  [ "$output" = "digest-error" ]
  chmod 755 "${_repo}/.git/hooks/commit-msg"
}

# _sweep_build_partial_repo installs only ONE of the three mandated hooks —
# the state-ledger shape: `make install-hooks` exits 0 (the target ran
# cleanly), but the repo's hooks directory is still incomplete. This is a
# post-condition gap (_git_hooks_check_complete rc=1), not a make failure.
_sweep_build_partial_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  printf 'install-hooks:\n\tmkdir -p .git/hooks\n\techo pushonly > .git/hooks/pre-push\n\tchmod +x .git/hooks/pre-push\n\ttouch "%s/%s.ran"\n' \
    "${_marker_dir}" "${_name}" > "${_repo}/Makefile"
}

@test "install_git_hooks_all_repos counts an incomplete-hook-set repo as a gap, not a failure, and warns" {
  local _base="${TESTDIR}/sweep-partial"
  local _markers="${TESTDIR}/sweep-partial-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_partial_repo "${_base}" "partial-repo" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # partial-repo is a gap, so rc=2 (partial success) under the widened
  # contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/partial-repo.ran" ]
  [[ "$output" == *"1 gaps"* ]]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"partial-repo"* ]]
  [[ "$output" == *"pre-commit"* ]]
  [[ "$output" == *"commit-msg"* ]]
}

@test "install_git_hooks_all_repos labels a no-hooks-directory gap (rc=2) distinctly from a missing-hooks gap (rc=1)" {
  # Collapsing rc=1 and rc=2 into one label is the exact failure the
  # tri-state check_complete contract exists to prevent: rc=1 is a gap
  # `make install-hooks` can plausibly fix (there's a directory to install
  # into); rc=2 means there is nowhere to install into at all, so telling
  # the operator to re-run the same command is unactionable advice printed
  # weekly forever.
  local _base="${TESTDIR}/sweep-rc-distinct"
  local _markers="${TESTDIR}/sweep-rc-distinct-markers"
  mkdir -p "${_base}" "${_markers}"

  _sweep_build_partial_repo "${_base}" "partial-hooks-repo" "${_markers}"

  local _no_dir_repo="${_base}/no-hooks-dir-repo"
  mkdir -p "${_no_dir_repo}"
  git init -q "${_no_dir_repo}"
  rm -rf "${_no_dir_repo}/.git/hooks"
  printf 'install-hooks:\n\ttouch "%s/no-hooks-dir-repo.ran"\n' "${_markers}" > "${_no_dir_repo}/Makefile"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # Two gaps, so rc=2 (partial success) under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/partial-hooks-repo.ran" ]
  [ -f "${_markers}/no-hooks-dir-repo.ran" ]
  [[ "$output" == *"2 gaps"* ]]
  [[ "$output" == *"partial-hooks-repo: missing pre-commit commit-msg"* ]]
  [[ "$output" == *"no-hooks-dir-repo: no hooks directory"* ]]
}

@test "install_git_hooks_all_repos names gap repos from _git_hooks_gap_repos in the summary line, without affecting the return code" {
  local _base="${TESTDIR}/sweep-gap-repos"
  mkdir -p "${_base}"
  # real repo, no Makefile at all — the bare-name gap shape.
  mkdir -p "${_base}/no-makefile-repo"
  git init -q "${_base}/no-makefile-repo"
  # never-cloned — no directory on disk at all for this listed name.

  HOOK_EXPECTED_REPOS=(no-makefile-repo never-cloned-repo)
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # Two gaps, so rc=2 (partial success) under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [[ "$output" == *"0 checked"* ]]
  [[ "$output" == *"2 gaps"* ]]
  [[ "$output" == *"no-makefile-repo: no Makefile"* ]]
  [[ "$output" == *"never-cloned-repo: never cloned"* ]]
}

@test "install_git_hooks_all_repos labels a Makefile-without-target gap distinctly from a no-Makefile gap" {
  local _base="${TESTDIR}/sweep-no-target-repo"
  mkdir -p "${_base}"
  # real repo, Makefile present, no install-hooks: target -- the shape
  # _git_hooks_gap_repos's old predicate collapsed into "not a gap".
  mkdir -p "${_base}/has-makefile-no-target"
  git init -q "${_base}/has-makefile-no-target"
  printf 'lint:\n\t@true\n' > "${_base}/has-makefile-no-target/Makefile"

  HOOK_EXPECTED_REPOS=(has-makefile-no-target)
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # One gap, so rc=2 (partial success) under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [[ "$output" == *"1 gaps"* ]]
  [[ "$output" == *"has-makefile-no-target: Makefile has no install-hooks target"* ]]
  [[ "$output" != *"has-makefile-no-target: no Makefile"* ]]
}

@test "install_git_hooks_all_repos under DRY_RUN never invokes make, reports n/a updated, and labels gaps as pre-run state" {
  local _base="${TESTDIR}/sweep-dry-run"
  local _markers="${TESTDIR}/sweep-dry-run-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "repo-one" "${_markers}"
  _sweep_build_cp_repo "${_base}" "repo-two" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  DRY_RUN=1 PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # Both fixture repos are pre-install (2 real gaps), so rc=2 (partial
  # success) under the widened contract, not rc=0 -- DRY_RUN does not
  # change which counters drive the return code.
  [ "$status" -eq 2 ]
  # run_cmd only prints under DRY_RUN -- neither recipe's own marker touch
  # ever executes, proving make itself was never really invoked.
  [ ! -f "${_markers}/repo-one.ran" ]
  [ ! -f "${_markers}/repo-two.ran" ]
  [[ "$output" == *"2 checked"* ]]
  [[ "$output" == *"n/a updated"* ]]
  [[ "$output" != *"0 updated"* ]]
  # check_complete still runs for real under DRY_RUN (it reads the live
  # filesystem, not run_cmd) -- both fixture repos are pre-install, so
  # this fixture silently produces 2 real gaps. Reviewer finding (round
  # 1): those gaps were previously reported with no provenance, identical
  # to a post-install gap that will persist after a real run. Reviewer
  # correction (round 2): the first fix REPLACED the per-repo gap list
  # with the provenance note instead of suffixing it, which makes a
  # dry-run preview on a new box -- exactly when an operator most wants
  # to know WHICH repos are gapped -- strictly less informative than a
  # real run. The summary must show BOTH: the same per-repo detail list a
  # real run would show, with the provenance note appended so it can
  # never be mistaken for a post-install finding.
  [[ "$output" == *"2 gaps (repo-one: missing pre-commit pre-push commit-msg; repo-two: missing pre-commit pre-push commit-msg) (pre-run state; make was not executed)"* ]]
  [[ "$output" == *"repo-one: missing pre-commit pre-push commit-msg (pre-run state; make was not executed)"* ]]
}

# The DRY_RUN=0 counterpart to the test above. Task 1 changed
# _dry_run_active's truthiness rule so "0" means dry-run is OFF, and
# git_hooks.sh:386 read the old `[[ -n "${DRY_RUN:-}" ]]` predicate, which
# disagrees with run_cmd on exactly this value -- DRY_RUN=0 read as
# "dry-run active" here while run_cmd (lib/helpers.sh) really executed.
# Reverting :386 to the old predicate must turn this red: the markers
# would then never be written (run_cmd only prints under the stale
# reading of _dry=1) and the summary would wrongly say "n/a updated" for
# a sweep that in fact ran `make` for real.
@test "install_git_hooks_all_repos with DRY_RUN=0 (dry-run mode off) really invokes make and never reports n/a updated" {
  local _base="${TESTDIR}/sweep-dry-run-off"
  local _markers="${TESTDIR}/sweep-dry-run-off-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "repo-one" "${_markers}"
  _sweep_build_cp_repo "${_base}" "repo-two" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  DRY_RUN=0 PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # Both fixtures start with no installed hooks; a real install-hooks call
  # closes the gap for both, so the sweep returns clean.
  [ "$status" -eq 0 ]
  # The direct regression check for :386 -- run_cmd actually execs under
  # DRY_RUN=0, so each recipe's own marker touch really ran.
  [ -f "${_markers}/repo-one.ran" ]
  [ -f "${_markers}/repo-two.ran" ]
  [[ "$output" == *"2 checked"* ]]
  [[ "$output" == *"2 updated"* ]]
  [[ "$output" != *"n/a updated"* ]]
}

@test "install_git_hooks_all_repos called twice on an already-current tree produces identical summary counters both times" {
  # Each real install-hooks target is already idempotent (cp/ln -sf per
  # repo-structure.md and the design's Idempotency section) -- re-running
  # against an up-to-date box is a no-op both times, so the two summary
  # lines must be identical, not just "both green".
  local _base="${TESTDIR}/sweep-idempotent"
  local _markers="${TESTDIR}/sweep-idempotent-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "steady-repo" "${_markers}"
  _sweep_seed_installed "${_base}/steady-repo"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  local _first_output="$output"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  local _second_output="$output"

  [ "${_first_output}" = "${_second_output}" ]
  [[ "${_first_output}" == *"1 checked, 0 updated, 0 gaps"* ]]
}

# ── digest-error as its own "unknown" outcome ────────────────────────────────
#
# Reviewer finding (spec review round on Task 4): a repo whose digest is
# "digest-error" on both reads currently falls out of every counter --
# not updated (correctly excluded), but also not a gap, because
# _git_hooks_check_complete only inspects the three MANDATED hook names
# via `-x`, which an unreadable-but-executable file (mode 111) or an
# unreadable STRAY file (not one of the three names) both satisfy without
# tripping. The summary is then byte-identical to a fully healthy repo --
# the false PASS the digest exists to prevent, reappearing at the
# reporting layer. Both fixtures below are built so digest-error is the
# ONLY signal: check_complete must return 0 (no gap) for both, proven by
# an explicit gaps=0 assertion, or the test would pass for the wrong
# reason (a gap masking the missing "unknown" report).

# _sweep_build_mode111_repo pre-installs all three mandated hooks, but
# pre-commit is mode 111 (execute-only, no read bit) -- present AND
# executable, so check_complete's `-x` guard passes it; unreadable, so
# _git_hooks_digest's shasum read fails on it (digest-error). The
# install-hooks target is a genuine no-op recipe (touches only the
# marker) so neither digest read nor check_complete's state changes
# between pre- and post-call.
_sweep_build_mode111_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}/.git/hooks"
  git init -q "${_repo}"
  printf 'AAA' > "${_repo}/.git/hooks/pre-commit"
  chmod 111 "${_repo}/.git/hooks/pre-commit"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/.git/hooks/pre-push"
  chmod +x "${_repo}/.git/hooks/pre-push"
  printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/.git/hooks/commit-msg"
  chmod +x "${_repo}/.git/hooks/commit-msg"
  printf 'install-hooks:\n\ttouch "%s/%s.ran"\n' "${_marker_dir}" "${_name}" > "${_repo}/Makefile"
}

# _sweep_build_stray_unreadable_repo installs all three mandated hooks
# cleanly (readable, executable), plus a non-mandated stray file --
# git's own default sample-hook shape (repo-structure.md notes git ships
# *.sample files in .git/hooks by default) -- made unreadable.
# check_complete never looks past the three mandated names, so it cannot
# see this file at all; _git_hooks_digest globs every regular file in the
# directory, so it does.
_sweep_build_stray_unreadable_repo() {
  local _repo_base="$1" _name="$2" _marker_dir="$3"
  local _repo="${_repo_base}/${_name}"
  mkdir -p "${_repo}/.git/hooks"
  git init -q "${_repo}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\ntrue\n' > "${_repo}/.git/hooks/${_hook}"
    chmod +x "${_repo}/.git/hooks/${_hook}"
  done
  printf 'BBB' > "${_repo}/.git/hooks/pre-commit.sample"
  chmod 000 "${_repo}/.git/hooks/pre-commit.sample"
  printf 'install-hooks:\n\ttouch "%s/%s.ran"\n' "${_marker_dir}" "${_name}" > "${_repo}/Makefile"
}

@test "install_git_hooks_all_repos reports an unreadable-but-executable mandated hook as unknown, not updated, not a gap" {
  local _base="${TESTDIR}/sweep-unknown-mode111"
  local _markers="${TESTDIR}/sweep-unknown-mode111-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_mode111_repo "${_base}" "mode111-repo" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # mode111-repo lands in the "unknown" clause, so rc=2 (partial success)
  # under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/mode111-repo.ran" ]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"updated (mode111-repo"* ]]
  [[ "$output" == *"1 unknown"* ]]
  [[ "$output" == *"mode111-repo: hooks unreadable"* ]]
  # Reviewer finding: "<repo>: hooks unreadable" alone is satisfied by the
  # summary's unknown clause even with the per-repo log_warn deleted
  # entirely -- pin a phrase the log_warn line alone contributes, so
  # deleting it is mutation-visible.
  [[ "$output" == *"cannot determine update state"* ]]

  # Guard the guard: prove check_complete genuinely sees this repo as
  # complete (rc 0, no output) -- if it didn't, the "0 gaps" assertion
  # above would be passing because the gap path masked the missing
  # unknown report, not because check_complete is blind to this shape.
  run _git_hooks_check_complete "${_base}/mode111-repo/"
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  chmod 755 "${_base}/mode111-repo/.git/hooks/pre-commit"
}

@test "install_git_hooks_all_repos reports an unreadable non-mandated stray hook file as unknown, not a gap" {
  local _base="${TESTDIR}/sweep-unknown-stray"
  local _markers="${TESTDIR}/sweep-unknown-stray-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_stray_unreadable_repo "${_base}" "stray-repo" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # stray-repo lands in the "unknown" clause, so rc=2 (partial success)
  # under the widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/stray-repo.ran" ]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"updated (stray-repo"* ]]
  [[ "$output" == *"1 unknown"* ]]
  [[ "$output" == *"stray-repo: hooks unreadable"* ]]

  # Guard the guard: check_complete only inspects the three mandated
  # names, so it must be blind to the stray file entirely.
  run _git_hooks_check_complete "${_base}/stray-repo/"
  [ "$status" -eq 0 ]
  [ -z "$output" ]

  chmod 644 "${_base}/stray-repo/.git/hooks/pre-commit.sample"
}

@test "install_git_hooks_all_repos joins multi-entry updated and gap lists with a real comma-space and semicolon-space separator" {
  # `"${arr[*]}"` under `IFS=', '` (or `IFS='; '`) joins on the FIRST
  # CHARACTER of IFS only -- bash does not treat a multi-char IFS as a
  # multi-char separator for array-to-scalar expansion. A single-entry
  # list can never see this (there is nothing to join), which is why it
  # survived every earlier test in this file; two entries in each list is
  # required to make the run-on visible.
  local _base="${TESTDIR}/sweep-join-separator"
  local _markers="${TESTDIR}/sweep-join-separator-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "aaa-up-one" "${_markers}"
  _sweep_build_cp_repo "${_base}" "aaa-up-two" "${_markers}"
  _sweep_build_partial_repo "${_base}" "zzz-gap-one" "${_markers}"
  _sweep_build_partial_repo "${_base}" "zzz-gap-two" "${_markers}"
  # Pre-seed the exact bytes each partial repo's own recipe writes, so its
  # digest doesn't change and it isn't ALSO counted "updated" -- a repo
  # can legitimately be both (content changed AND still incomplete), but
  # that's a different property than the one this test targets, so keep
  # it out of the way here.
  for _n in zzz-gap-one zzz-gap-two; do
    mkdir -p "${_base}/${_n}/.git/hooks"
    printf 'pushonly\n' > "${_base}/${_n}/.git/hooks/pre-push"
    chmod +x "${_base}/${_n}/.git/hooks/pre-push"
  done

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # Two gaps (zzz-gap-one/two), so rc=2 (partial success) under the widened
  # contract, not rc=0.
  [ "$status" -eq 2 ]
  [[ "$output" == *"2 updated (aaa-up-one, aaa-up-two)"* ]]
  [[ "$output" == *"2 gaps (zzz-gap-one: missing pre-commit commit-msg; zzz-gap-two: missing pre-commit commit-msg)"* ]]
}

@test "install_git_hooks_all_repos surfaces the failure count in the summary line" {
  # design.md's Reporting section states the line reports checked,
  # updated, gap, AND failure counts -- the earlier worked example
  # omitted failures, so the implementation matched the example instead
  # of the spec. A make failure otherwise only ever appears as an
  # earlier log_warn, which in a live -t update is separated from the
  # summary by every other section's own output.
  local _base="${TESTDIR}/sweep-failures-term"
  local _markers="${TESTDIR}/sweep-failures-term-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_failing_repo "${_base}" "aaa-failing" "${_markers}"
  _sweep_build_cp_repo "${_base}" "bbb-ok" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 1 ]
  [[ "$output" == *"1 failures"* ]]
}

@test "install_git_hooks_all_repos omits the failures term entirely when there are none" {
  local _base="${TESTDIR}/sweep-no-failures-term"
  local _markers="${TESTDIR}/sweep-no-failures-term-markers"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 0 ]
  [[ "$output" != *"failures"* ]]
}

@test "install_git_hooks_all_repos counts no-hooks-dir to real-digest as updated (the install direction)" {
  # Reviewer decision: "no-hooks-dir" IS comparable as a sentinel, unlike
  # "digest-error" -- it's a stable literal, and a repo whose hooks
  # directory did not exist before the sweep and does after is genuinely
  # reporting a real, true change (it just gained its hooks directory).
  # The exclusion guard therefore only ever names "digest-error"; this
  # test pins that "no-hooks-dir" -> real digest is counted updated, not
  # silently swallowed the way digest-error is. The reverse direction
  # (hooks directory removed) is already independently caught as an rc=2
  # gap via _git_hooks_check_complete, not by this digest comparison.
  local _base="${TESTDIR}/sweep-no-hooks-dir-sentinel"
  local _markers="${TESTDIR}/sweep-no-hooks-dir-sentinel-markers"
  mkdir -p "${_base}" "${_markers}"
  local _repo="${_base}/fresh-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  rm -rf "${_repo}/.git/hooks"
  printf 'install-hooks:\n\tmkdir -p .git/hooks\n\tprintf "#!/usr/bin/env bash\\ntrue\\n" > .git/hooks/pre-commit\n\tchmod +x .git/hooks/pre-commit\n\ttouch "%s/fresh-repo.ran"\n' \
    "${_markers}" > "${_repo}/Makefile"

  # Guard the guard: prove the repo genuinely starts with no hooks
  # directory at all, so the "updated" result below is proof of the
  # no-hooks-dir -> real transition, not a coincidence.
  run _git_hooks_digest "${_repo}/"
  [ "$status" -eq 0 ]
  [ "$output" = "no-hooks-dir" ]

  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # fresh-repo's recipe only installs pre-commit, leaving pre-push and
  # commit-msg missing -- a gap, so rc=2 (partial success) under the
  # widened contract, not rc=0.
  [ "$status" -eq 2 ]
  [ -f "${_markers}/fresh-repo.ran" ]
  [[ "$output" == *"1 updated (fresh-repo)"* ]]
}

@test "install_git_hooks_all_repos never reports a phantom gap for an empty HOOK_EXPECTED_REPOS entry" {
  # Reviewer finding: an empty-string element on HOOK_EXPECTED_REPOS,
  # combined with PERSONAL_GITREPOS itself being a Makefile-less git
  # repo, makes "${PERSONAL_GITREPOS}/${_name}" resolve to
  # "${PERSONAL_GITREPOS}/" -- which passes -d, passes -d .git, passes
  # rev-parse, fails -f Makefile, and reaches
  # `printf '%s\n' "${_name}"` with _name empty, i.e. a bare newline.
  # Without the sweep's `[[ -z "${_gap_name}" ]] && continue` guard on
  # that line, a malformed config/hook_repos.sh entry would produce a
  # phantom ": no Makefile" gap line naming no repo, plus an inflated
  # count, printed on every weekly -t update. This is the guard my
  # earlier mutation sweep wrongly called unreachable for want of a
  # fixture, not for want of a reachable path -- this test converts that
  # mutant to KILLED. (The discover loop's OWN "[[ -z ]] && continue"
  # guard, by contrast, genuinely is unreachable: _git_hooks_discover
  # only ever prints glob-derived, never-empty paths.)
  local _base="${TESTDIR}/sweep-empty-gap-name"
  mkdir -p "${_base}"
  git init -q "${_base}"
  mkdir -p "${_base}/real-repo"
  git init -q "${_base}/real-repo"

  # Guard the guard: prove the empty-name path genuinely reaches the
  # bare-newline branch in _git_hooks_gap_repos, not a `continue` that
  # printed nothing -- both look like an empty string once bats'
  # `run` (and even a plain `$(...)` capture) strip trailing newlines,
  # so neither can tell "one byte: 0x0a" apart from "zero bytes" here.
  # Capture into a real file and inspect its raw byte count and content
  # instead: exactly 1 byte, and that byte is 0x0a.
  local _raw="${TESTDIR}/gap-repos-empty-name.raw"
  HOOK_EXPECTED_REPOS=("")
  PERSONAL_GITREPOS="${_base}" _git_hooks_gap_repos > "${_raw}"
  [ "$(wc -c < "${_raw}")" -eq 1 ]
  [ "$(od -An -tx1 "${_raw}" | tr -d ' \n')" = "0a" ]

  HOOK_EXPECTED_REPOS=("" "real-repo")
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  # real-repo is a gap, so rc=2 (partial success) under the widened
  # contract, not rc=0.
  [ "$status" -eq 2 ]
  [[ "$output" == *"1 gaps (real-repo: no Makefile (root or one level down))"* ]]
  [[ "$output" != *"2 gaps"* ]]
  # A phantom renders as an empty name before the label, first in the list
  # or after a "; " join -- the two positions it can occupy.
  [[ "$output" != *"(: no Makefile"* ]]
  [[ "$output" != *"; : no Makefile"* ]]
}

@test "_git_hooks_hookspath_offenders prints nothing and returns 0 when neither scope is set" {
  local _g="${TESTDIR}/gitconfig-global" _s="${TESTDIR}/gitconfig-system"
  : > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "_git_hooks_hookspath_offenders reports a global pin with its scope label" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  printf '[core]\n\thooksPath = /tmp/mine\n' > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'global\tgit config --global --unset core.hooksPath\t/tmp/mine')" ]
}

@test "_git_hooks_hookspath_offenders reports a system pin with its scope label" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  : > "${_g}"; printf '[core]\n\thooksPath = /etc/hooks\n' > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'system\tgit config --system --unset core.hooksPath\t/etc/hooks')" ]
}

@test "_git_hooks_hookspath_offenders reports both scopes as separate lines, system first" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  printf '[core]\n\thooksPath = /tmp/mine\n' > "${_g}"
  printf '[core]\n\thooksPath = /etc/hooks\n' > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "$(printf 'system\tgit config --system --unset core.hooksPath\t/etc/hooks')" ]
  [ "${lines[1]}" = "$(printf 'global\tgit config --global --unset core.hooksPath\t/tmp/mine')" ]
}

@test "_git_hooks_hookspath_offenders reports a pin whose path does not exist" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  printf '[core]\n\thooksPath = /nonexistent/nope\n' > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'global\tgit config --global --unset core.hooksPath\t/nonexistent/nope')" ]
}

@test "_git_hooks_hookspath_offenders reports a scope pinned to an empty value" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  printf '[core]\n\thooksPath =\n' > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "${lines[0]}" = "$(printf 'global\tgit config --global --unset core.hooksPath\t')" ]
}

@test "_git_hooks_hookspath_offenders is idempotent across two calls in one shell" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  printf '[core]\n\thooksPath = /tmp/mine\n' > "${_g}"; : > "${_s}"
  local _first _second
  _first="$(GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _git_hooks_hookspath_offenders)"
  _second="$(GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _git_hooks_hookspath_offenders)"
  [ "${_first}" = "${_second}" ]
  [ "${_first}" = "$(printf 'global\tgit config --global --unset core.hooksPath\t/tmp/mine')" ]
}

# ── include-borne pins ──────────────────────────────────────────────────────
#
# `git config --<scope> --get` defaults to --no-includes, but effective hook
# resolution traverses includes. A pin reached through an [include] therefore
# read rc 1 with empty stderr -- byte-identical to clean-unset -- while
# `rev-parse --git-path hooks` returned it and every repo on the box was
# silently redirected. The scope-level `--unset` remedy is wrong for this
# shape too: it exits 5 and the pin survives, because the key is not in the
# scope's own file. Both are covered here.

@test "_git_hooks_hookspath_offenders detects a global pin arriving through an [include]" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  printf '[core]\n\thooksPath = /tmp/via-include\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "${lines[0]}" = "$(printf 'global\tgit config --file %s --unset core.hooksPath\t/tmp/via-include' "${_inc}")" ]
}

@test "_git_hooks_hookspath_offenders detects a system pin arriving through an [include]" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  printf '[core]\n\thooksPath = /etc/via-include\n' > "${_inc}"
  : > "${_g}"; printf '[include]\n\tpath = %s\n' "${_inc}" > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$(printf 'system\tgit config --file %s --unset core.hooksPath\t/etc/via-include' "${_inc}")" ]
}

@test "_git_hooks_hookspath_offenders emits a per-scope remedy when one scope is include-borne and the other is direct" {
  # Two scopes, two different remedy shapes, one run. This is the only state
  # in which the per-iteration remedy reset is load-bearing -- every
  # single-scope test passes whether or not it survives to the next
  # iteration, so without this case the reset is protected by inference only.
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  printf '[core]\n\thooksPath = /etc/via-include\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_s}"
  printf '[core]\n\thooksPath = /tmp/direct\n' > "${_g}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "$(printf 'system\tgit config --file %s --unset core.hooksPath\t/etc/via-include' "${_inc}")" ]
  # The direct scope must NOT inherit the include-borne scope's --file remedy.
  [ "${lines[1]}" = "$(printf 'global\tgit config --global --unset core.hooksPath\t/tmp/direct')" ]
}

@test "_git_hooks_hookspath_offenders detects an include-borne pin with an empty value" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  printf '[core]\n\thooksPath =\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [ "${lines[0]}" = "$(printf 'global\tgit config --file %s --unset core.hooksPath\t' "${_inc}")" ]
}

@test "_git_hooks_hookspath_offenders preserves a whitespace-only include-borne value" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  printf '[core]\n\thooksPath = " "\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  # The quoted single space must survive to the caller intact -- both render
  # surfaces collapse it to "(empty)" themselves, and cannot do so if the
  # producer has already trimmed it into a genuinely absent value.
  [ "${lines[0]}" = "$(printf 'global\tgit config --file %s --unset core.hooksPath\t ' "${_inc}")" ]
}

@test "_git_hooks_hookspath_offenders follows a nested include chain to the innermost file" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  local _mid="${TESTDIR}/mid.cfg" _leaf="${TESTDIR}/leaf.cfg"
  printf '[core]\n\thooksPath = /tmp/deep\n' > "${_leaf}"
  printf '[include]\n\tpath = %s\n' "${_leaf}" > "${_mid}"
  printf '[include]\n\tpath = %s\n' "${_mid}" > "${_g}"; : > "${_s}"
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" run _git_hooks_hookspath_offenders
  [ "$status" -eq 0 ]
  # The remedy must name the file that actually holds the key, not the
  # intermediate that merely points at it -- unsetting in mid.cfg is a no-op.
  [ "${lines[0]}" = "$(printf 'global\tgit config --file %s --unset core.hooksPath\t/tmp/deep' "${_leaf}")" ]
}

@test "_git_hooks_hookspath_offenders is idempotent across two calls on an include-borne pin" {
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  printf '[core]\n\thooksPath = /tmp/via-include\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  local _first _second
  _first="$(GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _git_hooks_hookspath_offenders)"
  _second="$(GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" _git_hooks_hookspath_offenders)"
  [ "${_first}" = "${_second}" ]
  [ "${_first}" = "$(printf 'global\tgit config --file %s --unset core.hooksPath\t/tmp/via-include' "${_inc}")" ]
}

@test "_git_hooks_hookspath_offenders shell-quotes an origin path containing spaces" {
  # The remedy is written to be pasted into a shell. An unquoted
  # "~/Library/Application Support/git/config" splits on its spaces and git
  # acts on the wrong argument list without complaining.
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc"
  local _dir="${TESTDIR}/Application Support"
  mkdir -p "${_dir}"
  local _inc="${_dir}/inc.cfg"
  printf '[core]\n\thooksPath = /tmp/spaced\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"

  local _remedy
  _remedy="$(GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" \
    _git_hooks_hookspath_offenders | cut -f2)"
  [[ "${_remedy}" != *"Application Support"* ]]
  [[ "${_remedy}" == *"Application\\ Support"* ]]

  # Round-trip: the quoted form must survive a shell and clear the pin.
  export GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}"
  eval "${_remedy}"
  [ -z "$(_git_hooks_hookspath_offenders)" ]
}

@test "_git_hooks_hookspath_offenders remedy actually clears an include-borne pin" {
  # The remedy string is the whole point of the third field -- assert it
  # works rather than only that it was printed. The scope-level form this
  # replaced exits 5 here and leaves the pin in place.
  local _g="${TESTDIR}/gc" _s="${TESTDIR}/sc" _inc="${TESTDIR}/inc.cfg"
  local _repo="${TESTDIR}/remedy-repo"
  printf '[core]\n\thooksPath = /tmp/via-include\n' > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"
  git init -q "${_repo}"

  export GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}"
  [ "$(git -C "${_repo}" rev-parse --git-path hooks)" = "/tmp/via-include" ]

  local _remedy
  _remedy="$(_git_hooks_hookspath_offenders | cut -f2)"
  eval "${_remedy}"

  [ "$(git -C "${_repo}" rev-parse --git-path hooks)" != "/tmp/via-include" ]
  [ -z "$(_git_hooks_hookspath_offenders)" ]
}

# ── Task 3: install_git_hooks_all_repos hooksPath reporting ─────────────────
#
# Isolated like the Task 4 sweep fixtures above (own PERSONAL_GITREPOS tree,
# HOOK_EXPECTED_REPOS=() override) rather than the shared 9-fixture tree
# setup() builds -- that tree includes repo-failing (`make` exits 1), which
# would force rc=1 and mask the rc=2 contract these tests exist to check.
# A single already-installed repo (_sweep_seed_installed) keeps the
# non-hookspath gap sources (missing hooks, no hooks directory, unreadable
# hooks) at 0 -- but a hooksPath pin overrides EVERY repo's --git-path hooks
# resolution, including this one's, so the pin itself must ALSO point at a
# real directory holding the three mandated hooks. Point it anywhere else
# (a nonexistent path, as this block used to) and _git_hooks_check_complete
# reports its OWN "no hooks directory" gap, which forces rc=2 on its own --
# masking the hookspath contribution entirely and making these tests
# mutation-blind to the very code path they exist to check. Each test below
# asserts "0 gaps" for exactly this reason: it is what proves rc=2 here is
# attributable to the pin alone.

@test "install_git_hooks_all_repos reports a global hooksPath pin and returns 2" {
  local _base="${TESTDIR}/sweep-hookspath-global"
  local _markers="${TESTDIR}/sweep-hookspath-global-markers"
  local _g="${TESTDIR}/gc-hp1" _s="${TESTDIR}/sc-hp1"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"
  _sweep_seed_installed "${_base}/clean-repo"

  # The pin redirects EVERY repo's --git-path hooks to this directory
  # instead of .git/hooks -- it must hold the three mandated hooks itself,
  # or _git_hooks_check_complete reports its own gap and rc=2 stops being
  # attributable to the pin (see the block comment above).
  local _pinned_hooks="${TESTDIR}/pinned-hooks-1"
  mkdir -p "${_pinned_hooks}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "${_pinned_hooks}/${_hook}"
    chmod +x "${_pinned_hooks}/${_hook}"
  done
  printf '[core]\n\thooksPath = %s\n' "${_pinned_hooks}" > "${_g}"; : > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"core.hooksPath pinned"* ]]
  [[ "$output" == *"global"* ]]
  [[ "$output" == *"${_pinned_hooks}"* ]]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"unknown"* ]]
}

@test "install_git_hooks_all_repos reports an include-borne pin and names the --file remedy" {
  local _base="${TESTDIR}/sweep-hookspath-include"
  local _markers="${TESTDIR}/sweep-hookspath-include-markers"
  local _g="${TESTDIR}/gc-hpi" _s="${TESTDIR}/sc-hpi" _inc="${TESTDIR}/inc-hpi.cfg"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"
  _sweep_seed_installed "${_base}/clean-repo"

  local _pinned_hooks="${TESTDIR}/pinned-hooks-inc"
  mkdir -p "${_pinned_hooks}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "${_pinned_hooks}/${_hook}"
    chmod +x "${_pinned_hooks}/${_hook}"
  done
  printf '[core]\n\thooksPath = %s\n' "${_pinned_hooks}" > "${_inc}"
  printf '[include]\n\tpath = %s\n' "${_inc}" > "${_g}"; : > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"core.hooksPath pinned"* ]]
  [[ "$output" == *"git config --file ${_inc} --unset core.hooksPath"* ]]
  # The scope-level form is what this shape used to print, and it exits 5
  # against an included file -- it must not appear.
  [[ "$output" != *"git config --global --unset core.hooksPath"* ]]
  # rc 2 has three independent producers -- gaps, unknowns, and the pin. Both
  # of the other two are asserted absent, so rc 2 above is attributable to the
  # pin alone. Without these the test passes whether or not the include-borne
  # detection works at all.
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"unknown"* ]]
}

@test "install_git_hooks_all_repos joins two hooksPath offenders with '; ' not ';'" {
  local _base="${TESTDIR}/sweep-hookspath-both"
  local _markers="${TESTDIR}/sweep-hookspath-both-markers"
  local _g="${TESTDIR}/gc-hp2" _s="${TESTDIR}/sc-hp2"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"
  _sweep_seed_installed "${_base}/clean-repo"

  # global overrides system for the EFFECTIVE hooksPath git resolves when
  # both scopes are pinned (verified against real git: rev-parse
  # --git-path hooks returns the global value) -- only the global directory
  # needs real hooks for gaps to stay 0. The system value is still read and
  # reported by _git_hooks_hookspath_offenders (it reads each scope
  # explicitly, not the merged/effective value), so it can stay a bare
  # path -- this test's own subject is the join separator, not resolution.
  local _pinned_hooks="${TESTDIR}/pinned-hooks-2"
  mkdir -p "${_pinned_hooks}"
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "${_pinned_hooks}/${_hook}"
    chmod +x "${_pinned_hooks}/${_hook}"
  done
  printf '[core]\n\thooksPath = %s\n' "${_pinned_hooks}" > "${_g}"
  printf '[core]\n\thooksPath = /tmp/two\n' > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"system: /tmp/two; global: ${_pinned_hooks}"* ]]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"unknown"* ]]
}

@test "install_git_hooks_all_repos renders a hooksPath pinned to an empty value as (empty)" {
  local _base="${TESTDIR}/sweep-hookspath-empty"
  local _markers="${TESTDIR}/sweep-hookspath-empty-markers"
  local _g="${TESTDIR}/gc-hp3" _s="${TESTDIR}/sc-hp3"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"
  _sweep_seed_installed "${_base}/clean-repo"

  # An EMPTY hooksPath value resolves --git-path hooks to the repo root
  # itself (git returns "./"), not to .git/hooks or any other directory --
  # verified against real git. Seed the mandated hooks directly at the
  # repo's root (in addition to _sweep_seed_installed's .git/hooks copy,
  # which this pin bypasses) so gaps stay 0 under the pin.
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    cp "${_base}/clean-repo/scripts/${_hook}" "${_base}/clean-repo/${_hook}"
    chmod +x "${_base}/clean-repo/${_hook}"
  done
  printf '[core]\n\thooksPath =\n' > "${_g}"; : > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"global: (empty)"* ]]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"unknown"* ]]
}

@test "install_git_hooks_all_repos renders a whitespace-only hooksPath pin as (empty)" {
  local _base="${TESTDIR}/sweep-hookspath-whitespace"
  local _markers="${TESTDIR}/sweep-hookspath-whitespace-markers"
  local _g="${TESTDIR}/gc-hp4" _s="${TESTDIR}/sc-hp4"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"
  _sweep_seed_installed "${_base}/clean-repo"

  # git strips UNQUOTED trailing whitespace from a config value -- a quoted
  # " " survives as a literal single space, which is exactly as unusable a
  # hooks directory as a fully empty value and must render identically.
  printf '[core]\n\thooksPath = " "\n' > "${_g}"; : > "${_s}"
  # Guard the guard: confirm the fixture really yields a single-space
  # value before trusting the (empty) assertion below.
  local _actual
  _actual="$(GIT_CONFIG_GLOBAL="${_g}" git config --global --get core.hooksPath)"
  [ "${_actual}" = " " ]

  # A whitespace-only value does NOT resolve like an empty one: git
  # returns the literal " " path unchanged (no "./" prefix, unlike the
  # truly-empty case above), so _git_hooks_dir joins it onto the repo dir
  # as "<repo>/ " -- a subdirectory literally named a single space, not the
  # repo root. Verified against real git and against _git_hooks_dir
  # directly. Seed the mandated hooks there so gaps stay 0 under the pin.
  mkdir -p "${_base}/clean-repo/ "
  local _hook
  for _hook in pre-commit pre-push commit-msg; do
    cp "${_base}/clean-repo/scripts/${_hook}" "${_base}/clean-repo/ /${_hook}"
    chmod +x "${_base}/clean-repo/ /${_hook}"
  done

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"global: (empty)"* ]]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" != *"unknown"* ]]
}

# ── Task 4 (follow-on): fold pin-manufactured rc=2 gaps out of _gaps ────────
#
# The tests above all deliberately point the pin at a directory holding the
# three mandated hooks, so check_complete never sees rc=2 for them at all --
# that isolation was needed to test the pin-detection/reporting mechanism in
# isolation from the per-repo gap-classification bug this follow-on fixes.
# The tests below deliberately point the pin at a directory that does NOT
# satisfy check_complete, so the rc=2 branch fires for real and the folding
# behavior is genuinely exercised.

@test "install_git_hooks_all_repos folds a pin-manufactured no-hooks-dir gap into one aggregate across multiple repos, with no per-repo gap line or warning" {
  local _base="${TESTDIR}/sweep-hookspath-fold"
  local _markers="${TESTDIR}/sweep-hookspath-fold-markers"
  local _g="${TESTDIR}/gc-fold" _s="${TESTDIR}/sc-fold"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "aaa-repo" "${_markers}"
  _sweep_build_cp_repo "${_base}" "bbb-repo" "${_markers}"

  # A pin to a directory that never exists: EVERY discovered repo's
  # --git-path hooks resolves here now, so check_complete returns rc=2 for
  # both -- the exact shape this fold exists to collapse into one line.
  printf '[core]\n\thooksPath = %s\n' "${TESTDIR}/nonexistent-fold-pin" > "${_g}"; : > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" == *"core.hooksPath pinned"* ]]
  [[ "$output" == *"2 repos report no hooks directory as a consequence of the pin"* ]]
  [[ "$output" != *"no hooks directory (install-hooks cannot fix this)"* ]]
  [[ "$output" != *"no hooks directory at all"* ]]
}

@test "install_git_hooks_all_repos still reports a genuine no-hooks-dir gap per-repo when no pin is present (regression guard)" {
  local _base="${TESTDIR}/sweep-nopin-realgap"
  local _markers="${TESTDIR}/sweep-nopin-realgap-markers"
  mkdir -p "${_base}" "${_markers}"
  local _repo="${_base}/no-hooks-dir-repo"
  mkdir -p "${_repo}"
  git init -q "${_repo}"
  rm -rf "${_repo}/.git/hooks"
  printf 'install-hooks:\n\ttouch "%s/no-hooks-dir-repo.ran"\n' "${_markers}" > "${_repo}/Makefile"

  # setup()'s default GIT_CONFIG_GLOBAL/GIT_CONFIG_SYSTEM (empty files, no
  # pin) apply here unmodified -- this proves the _hookspath -eq 0 path is
  # unchanged by the fold.
  HOOK_EXPECTED_REPOS=()
  PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"1 gaps"* ]]
  [[ "$output" == *"no-hooks-dir-repo: no hooks directory (install-hooks cannot fix this)"* ]]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" == *"no-hooks-dir-repo: no hooks directory at all"* ]]
  [[ "$output" != *"core.hooksPath pinned"* ]]
  [[ "$output" != *"consequence of the pin"* ]]
}

@test "install_git_hooks_all_repos still reports a genuine missing-hook gap under a pin, distinct from the folded no-hooks-dir class" {
  local _base="${TESTDIR}/sweep-hookspath-missing"
  local _markers="${TESTDIR}/sweep-hookspath-missing-markers"
  local _g="${TESTDIR}/gc-missing" _s="${TESTDIR}/sc-missing"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "clean-repo" "${_markers}"
  _sweep_seed_installed "${_base}/clean-repo"

  # Pinned directory is real but incomplete -- missing commit-msg -- so
  # check_complete's rc=1 branch fires (a real, unfolded gap), not rc=2.
  # This proves only the rc=2 class is folded: rc=1 stays exactly as it was.
  local _pinned_hooks="${TESTDIR}/pinned-hooks-missing"
  mkdir -p "${_pinned_hooks}"
  local _hook
  for _hook in pre-commit pre-push; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "${_pinned_hooks}/${_hook}"
    chmod +x "${_pinned_hooks}/${_hook}"
  done
  printf '[core]\n\thooksPath = %s\n' "${_pinned_hooks}" > "${_g}"; : > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"1 gaps"* ]]
  [[ "$output" == *"clean-repo: missing commit-msg"* ]]
  [[ "$output" == *"core.hooksPath pinned"* ]]
  [[ "$output" != *"consequence of the pin"* ]]
}

@test "install_git_hooks_all_repos returns 2 when every gap is folded and _gaps itself is 0 (return-code guard)" {
  # Load-bearing: proves the return block's `${_hookspath} -gt 0 ||` term is
  # still what drives rc=2 here, now that folding can legitimately drive
  # _gaps to 0 even though real gaps exist (just reclassified). Mutation-
  # checked by hand: deleting that term from the return block's condition
  # makes this test fail (status becomes 0); reverting makes it pass again.
  local _base="${TESTDIR}/sweep-hookspath-rcguard"
  local _markers="${TESTDIR}/sweep-hookspath-rcguard-markers"
  local _g="${TESTDIR}/gc-rcguard" _s="${TESTDIR}/sc-rcguard"
  mkdir -p "${_base}" "${_markers}"
  _sweep_build_cp_repo "${_base}" "solo-repo" "${_markers}"

  printf '[core]\n\thooksPath = %s\n' "${TESTDIR}/nonexistent-rcguard-pin" > "${_g}"; : > "${_s}"

  HOOK_EXPECTED_REPOS=()
  GIT_CONFIG_GLOBAL="${_g}" GIT_CONFIG_SYSTEM="${_s}" PERSONAL_GITREPOS="${_base}" run install_git_hooks_all_repos
  [ "$status" -eq 2 ]
  [[ "$output" == *"0 gaps"* ]]
  [[ "$output" == *"1 repos report no hooks directory as a consequence of the pin"* ]]
}
