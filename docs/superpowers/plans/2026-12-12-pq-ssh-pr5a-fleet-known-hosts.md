# Post-quantum ssh PR5a: tracked known_hosts_fleet Implementation Plan

> **Status: DONE** — merged as dotfiles#540 (7e9173dc) 2026-12-13.

spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
scope: PR5a

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** every client, Linux and macOS, verifies the five home machines against one tracked file, `.ssh/known_hosts_fleet`, holding their new RSA-4096 host keys, so `-t ssh-harden --stage pin` (which refuses until a host's key is in that file on `origin/master`) can run in PR5b.

**Architecture:** `.ssh/known_hosts_fleet` replaces `.ssh/known_hosts_home`. `.ssh/config` drops its three per-block `UserKnownHostsFile` lines (two of them Darwin-only, the third a Darwin-only block of its own) for one in the final `Host *` block. `setup_dotfile_symlinks` links the file next to `.ssh/config` on every platform and removes a stale `~/.ssh/known_hosts_home` link that points into this repo; `lib/repo_sessions.sh` stops linking `known_hosts_home`.

**Tech Stack:** bash, OpenSSH (`ssh -G`, `ssh-keygen -F`/`-l`), bats.

## Global Constraints

- `known_hosts_fleet` is plain text (no `|1|` hashed names), one line per host and key type: an RSA line for each of claude, workstation, studio, laptop and ratna, and an ed25519 line for claude and workstation only (their `home-lan-probe` `Match` lines still pin ed25519 fingerprints until PR5b, R23). Plan-time amendment to R26 below.
- Infrastructure hosts (bind-master, bind-slave, bastion, TrueNAS) are not in this file yet: their RSA keys are rotated by terraform_ansible phase 3 and added by a later change. R26's test covers pinned hosts, that is the hosts with a line.
- Every `UserKnownHostsFile` in `.ssh/config` is exactly `~/.ssh/known_hosts ~/.ssh/known_hosts_fleet`, personal file first, set once in the final `Host *` block, outside any `Match ... Darwin` block (R25, R36).
- After Task 3, the only tracked files outside dated specs, plans and `docs/adr/` that name `known_hosts_home` are `lib/helpers.sh` (the stale-link removal in `setup_dotfile_symlinks`), `tests/setup_env/extracted_functions.bats` and `tests/setup_env/repo_sessions.bats` (R22, amended twice below).
- `setup_dotfile_symlinks` removes `~/.ssh/known_hosts_home` only when it is a symlink whose target is exactly `${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/known_hosts_home`; a regular file or any other link is left in place with one `log_warn` naming it.
- Keys are data measured by the orchestrator, never typed by an executor: Task 1 copies the measured file in.
- `make test` runs several minutes: Tasks 2 and 3 gate on their own bats files and `make lint`; the orchestrator runs `make test` after Task 3.
- `CLAUDE.md` is not edited (it names neither file; 84992/85000 bytes).

## Measured state (2026-12-12, from claude)

Each host's RSA key was read with `ssh -o HostKeyAlgorithms=ssh-ed25519 <host> cat /etc/ssh/ssh_host_rsa_key.pub` (claude: the local file) after `-t ssh-harden --stage keys` ran on it, and its fingerprint equals `ssh-keyscan -t rsa <host>`:

| Host        | RSA bits | Fingerprint                                          |
| ----------- | -------- | ---------------------------------------------------- |
| claude      | 4096     | `SHA256:HyybzFqGxxpc6ULjhoY+0ngIV62S4eDVFNQUfuRfwz4` |
| workstation | 4096     | `SHA256:MEreHUxobkfX8sFBOI4M6PYQKIeiZN5xQkC54kEyZFY` |
| studio      | 4096     | `SHA256:Gl18+CJvTvF0+cWwZwy7uHYyQff4pJZvaNnELveMoBQ` |
| laptop      | 4096     | `SHA256:CsTEHnwcjn+xHj/iNbl/Ss2i5MeXjH7Xrzlslq0fxB0` |
| ratna       | 4096     | `SHA256:+8yGFVrYr/47ypoL+B8YzHutzTw9MbhccGUQUfjkRps` |

The file is at `/tmp/claude-1000/s/656996574455/scratchpad/known_hosts_fleet` (11 lines: 4 comments, 7 keys). Names per host: claude `claude,claude-home,claude.home.conecrazy.ca,192.168.51.17`; workstation `workstation,workstation-home,workstation.home.conecrazy.ca,192.168.51.12`; `studio,studio-1`; `laptop,laptop-1`; `ratna,ratna-1` (the `.ssh/config` literals that reach each host, plus the inventory names and addresses of claude and workstation).

## Verification (session level)

- `make test` exits 0; CI bash coverage stays at or above 91%.
- On claude after merge and `setup_user`: `ls -l ~/.ssh/known_hosts_fleet` is a link into the repo, `~/.ssh/known_hosts_home` is gone, and `ssh -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=rsa-sha2-512 -o UserKnownHostsFile=$HOME/.ssh/known_hosts_fleet <h> true` exits 0 for each of workstation, studio, laptop-1 and ratna (an RSA-only verification against the tracked file alone).
- Same from a Mac (studio): `ssh -G claude | grep userknownhostsfile` names both files, and `ssh claude true` still verifies.
- Edge: a Mac whose `~/.ssh/known_hosts_home` link dangles after the pull, before `setup_user`, still verifies claude and workstation through `known_hosts_fleet` only once `setup_user` has linked it. Until then `ssh claude` from a Mac fails closed on an unknown key, as README already warns.

---

### Task 1: Add the measured known_hosts_fleet

```yaml-task
id: 1
description: Copy the orchestrator-measured fleet file into .ssh/known_hosts_fleet (data only, no behavior, so TDD does not apply; Task 2 adds its tests)
role: executor
model: haiku
tdd: not-applicable
acceptance:
  - cmd: 'cmp .ssh/known_hosts_fleet /tmp/claude-1000/s/656996574455/scratchpad/known_hosts_fleet'
    exit_code: 0
  - cmd: 'ssh-keygen -lf .ssh/known_hosts_fleet'
    exit_code: 0
    stdout_match: 'SHA256:\+8yGFVrYr/47ypoL\+B8YzHutzTw9MbhccGUQUfjkRps ratna,ratna-1 \(RSA\)'
max_retries: 2
files_touched: [.ssh/known_hosts_fleet]
depends_on: []
```

- [ ] `cp /tmp/claude-1000/s/656996574455/scratchpad/known_hosts_fleet .ssh/known_hosts_fleet`
- [ ] Run both gates; commit `feat(ssh): add measured known_hosts_fleet`.

### Task 2: .ssh/config reads known_hosts_fleet for every host

```yaml-task
id: 2
description: Replace the three Darwin UserKnownHostsFile settings with one in Host *, delete known_hosts_home, rewrite the routing tests and add the R26 name test
role: executor
model: sonnet
tdd: required
requirements: [R22, R25, R26]
acceptance:
  - cmd: 'bats tests/scripts/ssh_routing.bats'
    exit_code: 0
  - cmd: 'make lint'
    exit_code: 0
  - cmd: 'test ! -e .ssh/known_hosts_home'
    exit_code: 0
max_retries: 3
files_touched: [.ssh/config, .ssh/known_hosts_home, tests/scripts/ssh_routing.bats, README.md]
depends_on: [1]
```

**Tests first** (`tests/scripts/ssh_routing.bats`), each red on the base tree:

- Add `RSA_FPRS` beside `CLAUDE_FPR`: the five fingerprints of the Measured state table, hand-typed (an oracle, never read from the file).
- Replace `userknownhostsfile adds known_hosts_home on Darwin only` with `userknownhostsfile is known_hosts then known_hosts_fleet for every host on both platforms`: for every literal from `config_literals` (below) plus `github.com` and `example.org`, on Darwin and Linux, `resolve` and assert the line `userknownhostsfile ${HOME}/.ssh/known_hosts ${HOME}/.ssh/known_hosts_fleet`; count iterations and assert the count is above 0.
- Rewrite `N4: Darwin changes only userknownhostsfile and its derived updatehostkeys for the jump hop` to `N4: the jump hop resolves identically on Darwin and Linux` (`[ "${darwin}" = "${output}" ]`).
- Replace `tracked keys: exactly three ed25519 entries ...` with `known_hosts_fleet: plain text, five RSA-4096 lines with the pinned fingerprints and two ed25519 lines`: no line starts with `|`; `ssh-keygen -lf` prints 7 lines; the RSA lines' bits are all 4096 and their fingerprints, sorted, equal `RSA_FPRS` sorted; the ed25519 fingerprints are `CLAUDE_FPR` and `WS_FPR`.
- Keep `tracked keys: fingerprints equal the ones pinned in the Match lines` (unchanged; it reads `.ssh/config` only).
- Add, with this helper:

```bash
# Every non-wildcard Host and Match-host literal in .ssh/config.
config_literals() {
  awk '$1 == "Host" { for (i = 2; i <= NF; i++) print $i }
       $1 == "Match" && $2 == "host" { n = split($3, a, ","); for (i = 1; i <= n; i++) print a[i] }' "${CONFIG}" \
    | command grep -v '[*?]' | LC_ALL=C sort -u
}

@test "known_hosts_fleet: every name a client uses for a pinned host finds that host's RSA key" {
  local fleet="${REPO_ROOT}/.ssh/known_hosts_fleet" host lit plat name want got n=0
  for host in $(awk '!/^#/ && $2 == "ssh-rsa" { split($1, a, ","); print a[1] }' "${fleet}"); do
    want="$(awk -v h="${host}" '!/^#/ && $2 == "ssh-rsa" { split($1, a, ","); if (a[1] == h) print $3 }' "${fleet}")"
    for lit in $(config_literals | command grep -xE "${host}(-1|-home)?"); do
      for plat in Darwin Linux; do
        resolve "${plat}" "${lit}"
        [ "${status}" -eq 0 ]
        for name in "${lit}" $(printf '%s' "${output}" | awk '$1 == "hostname" || $1 == "hostkeyalias" { print $2 }'); do
          got="$(ssh-keygen -F "${name}" -f "${fleet}" | awk '$2 == "ssh-rsa" { print $3 }')"
          [ "${got}" = "${want}" ] || { printf 'not found: %s (%s, %s)\n' "${name}" "${host}" "${plat}"; return 1; }
          n=$((n + 1))
        done
      done
    done
  done
  [ "${n}" -ge 20 ]
}
```

`n` is 20 or more because claude and workstation each contribute their bare and `-home` literals on two platforms with two or three names, and studio, laptop and ratna their bare and `-1` literals. Prove it can fail: delete `claude-home,` from the fleet file's claude RSA line, run it, see `not found: claude-home`, restore.

**Then the config** (`.ssh/config`): delete the `UserKnownHostsFile` lines from the two Darwin direct blocks, delete the `# The claude chain jumps ...` comment and the whole `Match host workstation.home.conecrazy.ca exec ...` block, and add `UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts_fleet` to the final `Host *` block. Rewrite the comment at lines 49-53 so it says `known_hosts_fleet` (linked on every platform by `setup_user`) ships the fleet's host keys, the bare-name keys among them, and drop the sentence about the `*-home` aliases not reading it. Extend the `Host *` comment with one sentence: the custom file turns off `UpdateHostKeys`, so a rotated host key is edited into `known_hosts_fleet`.

`git rm .ssh/known_hosts_home`. In `README.md` (the `ssh claude` paragraph), say the host keys are pinned in `.ssh/known_hosts_fleet`, which `setup_user` links on every machine, and that a rotation needs that file (and, for claude or workstation, the `Match` lines) updated.

- [ ] Write the tests; run `bats tests/scripts/ssh_routing.bats`, see the new and rewritten tests fail.
- [ ] Edit `.ssh/config`, remove `known_hosts_home`, edit README; run the three gates; commit `feat(ssh): read known_hosts_fleet for every host`.

### Task 3: setup_user links known_hosts_fleet on every platform

```yaml-task
id: 3
description: setup_dotfile_symlinks links .ssh/known_hosts_fleet and removes a stale known_hosts_home link into the repo; repo_sessions stops linking known_hosts_home
role: executor
model: sonnet
tdd: required
requirements: [R22, R36]
acceptance:
  - cmd: 'bats tests/setup_env/extracted_functions.bats tests/setup_env/repo_sessions.bats'
    exit_code: 0
  - cmd: 'make lint'
    exit_code: 0
  - cmd: 'git grep -l known_hosts_home -- . ":(exclude)docs/superpowers/specs/20*" ":(exclude)docs/superpowers/plans/20*" ":(exclude)docs/adr/" | tr "\n" " "'
    exit_code: 0
    stdout_match: '^lib/helpers.sh tests/setup_env/extracted_functions.bats tests/setup_env/repo_sessions.bats $'
max_retries: 3
files_touched: [lib/helpers.sh, lib/repo_sessions.sh, tests/setup_env/extracted_functions.bats, tests/setup_env/repo_sessions.bats]
depends_on: [2]
```

**Tests first.** In `tests/setup_env/extracted_functions.bats`, `_make_fake_dotfiles` gains `touch "${FAKE_DOTFILES_SRC}/.ssh/known_hosts_fleet"`. New tests, shaped like `setup_dotfile_symlinks links .gitconfig_mac on macOS`:

- `links .ssh/known_hosts_fleet on macOS` and `... on Linux`: `readlink "${FAKE_HOME}/.ssh/known_hosts_fleet"` equals `${FAKE_DOTFILES_SRC}/.ssh/known_hosts_fleet`.
- `removes a known_hosts_home link into the repo`: pre-create `ln -s "${FAKE_DOTFILES_SRC}/.ssh/known_hosts_home" "${FAKE_HOME}/.ssh/known_hosts_home"` (dangling); after the run, `[ ! -e ... ] && [ ! -L ... ]`.
- `keeps a regular known_hosts_home file and warns`: pre-create a regular file with content `x`; after the run the content is still `x` and `output` names `known_hosts_home`.
- `keeps a known_hosts_home link elsewhere and warns`: a link to `${BATS_TEST_TMPDIR}/other`; after the run `readlink` is unchanged and `output` names it.
- `with no known_hosts_home prints nothing about it`: `output` does not contain `known_hosts_home`.

In `tests/setup_env/repo_sessions.bats`: rename `install: macOS links only home-lan-probe and known_hosts_home` to `install: macOS links only home-lan-probe` and replace its `known_hosts_home` readlink line with `[ ! -e "${HOME}/.ssh/known_hosts_home" ]`; delete `install: failed macOS known_hosts_home link returns 1 naming the step` and `install: macOS cannot create ~/.ssh returns 1` (the step and the `~/.ssh` mkdir they cover are removed).

**Then the code.** In `setup_dotfile_symlinks` (`lib/helpers.sh`), right after `safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/config" "${HOME}/.ssh/config"`:

```bash
  safe_link "${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/known_hosts_fleet" "${HOME}/.ssh/known_hosts_fleet"
  # known_hosts_fleet replaced known_hosts_home: drop the old link only when it is
  # ours, so a file or link someone else made is never removed.
  local _old_kh="${HOME}/.ssh/known_hosts_home"
  if [[ -L "${_old_kh}" && "$(readlink "${_old_kh}")" == "${PERSONAL_GITREPOS}/${DOTFILES}/.ssh/known_hosts_home" ]]; then
    rm -f "${_old_kh}" && log_info "Removed stale link ${_old_kh}"
  elif [[ -e "${_old_kh}" || -L "${_old_kh}" ]]; then
    log_warn "${_old_kh} is not this repo's link; left in place (known_hosts_fleet replaces it)"
  fi
```

In `_repo_sessions_install_macos` (`lib/repo_sessions.sh`), delete the `~/.ssh` mkdir block and the `known_hosts_home` `_repo_sessions_link` call; it links only `home-lan-probe`.

- [ ] Write the tests; run the two bats files, see the new ones fail.
- [ ] Edit both libraries; run the three gates; commit `feat(ssh): link known_hosts_fleet on every platform`.
- [ ] Orchestrator: `make test` once, uncontended.

## Spec amendments (plan time)

Appended to the spec's `## Amendments` with this plan:

- R22: ADRs are exempt alongside dated specs and plans, because ADR-0059 records the decision that introduced `known_hosts_home` and an ADR is not rewritten.
- R26: one line per host and key type, with ed25519 lines for claude and workstation until PR5b, because their `home-lan-probe` `Match` lines pin ed25519 fingerprints that a test compares with the tracked keys.

## Non-goal check

Fresh reviewer, 2026-12-12: N1-N8 all CLEAR, none CONFLICT or UNCLEAR. N1: only public host keys are copied. N2: `UserKnownHostsFile` becomes `~/.ssh/known_hosts ~/.ssh/known_hosts_fleet`, with no `/dev/null`, `accept-new` or `StrictHostKeyChecking no`. N3: no host stops offering ed25519. N4: nothing is revoked and no `authorized_keys` changes. N5: no key is generated. N6-N8: sshd configuration and password login are untouched. No plan revision needed.

## Re-plan (Phase 2)

Task 3's third gate required zero mentions of `known_hosts_home`, which the plan's own stale-link removal and its tests contradict (helpers.sh 3, extracted_functions.bats 14, repo_sessions.bats 1). Before: `! git grep -l known_hosts_home ...` exit 0. After: the same listing equals exactly those three files. R22 amended on the branch to match. The implementer also deleted `install: macOS creates a missing ~/.ssh with mode 700`, which covered the removed `~/.ssh` mkdir.
