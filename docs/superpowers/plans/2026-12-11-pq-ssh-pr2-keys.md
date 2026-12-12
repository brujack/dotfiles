# Post-quantum ssh PR2: per-machine keys, registry, keychain and client config Implementation Plan

> **Status: DONE** — merged as dotfiles#533 (4e1c4f4c) 2026-12-12.

spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
scope: PR2

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** each machine gets its own RSA-4096 `github` and `fleet` keys, the agent and `.ssh/config` prefer them, and clients refuse classical key exchange, with the legacy keys still working until phase 5.

**Architecture:** a new `lib/ssh_keys.sh` holds `run_ssh_keys`, wired as `-t ssh-keys`; `keys/ssh/` is the tracked public-key registry; the keychain block in `5_general.zsh` and `.ssh/config` change in place. Every new path has a seam so no test touches the real `~/.ssh`, agent or GitHub.

**Tech Stack:** bash, zsh, OpenSSH, keychain, gh, bats.

## Global Constraints

- RSA 4096, empty passphrase, comment `bruce@<host> <purpose> <YYYY-MM-DD>`; `<host>` is `hostname -s` minus a trailing `-1`. Purposes `github` and `fleet` only; no `gitlab` key (R10).
- No private key is copied, committed or sent anywhere (N1). No ECDSA or ed25519 key is generated (N5). No legacy key is revoked or removed from any `authorized_keys` (N4).
- `.ssh/config` `KexAlgorithms` is the removal list `-curve25519-sha256*,ecdh-*,diffie-hellman-*`, never an allow list (R14).
- Seams: `_SSH_KEYS_HOME` [`${HOME}/.ssh`], `_SSH_KEYS_REGISTRY` [`<repo>/keys/ssh`], `_SSH_KEYGEN_BIN` [`ssh-keygen`], `_SSH_ADD_BIN` [`ssh-add`], `_GH_BIN` [`gh`], `_SSH_KEYS_HOST` [derived host]. Tests use a fixture `HOME`, a throwaway `ssh-agent` and a `gh` stub.
- Suite runs several minutes: tasks gate on their bats files and `make lint`; the orchestrator runs `make test` after Task 5.
- R14 merges only after V2 (orchestrator step 2).

## Verification (session level)

- `make test` exits 0.
- On claude after merge and `-t ssh-keys`: `ssh-keygen -lf ~/.ssh/github_rsa.pub` shows `4096 … (RSA)`; `ssh-keygen -lf ~/.ssh/home.pub` shows `SHA256:F2Nay…` (ED25519); the audit (PR1) shows `USERKEY PASS` for github.com from a new interactive shell (V3).
- `ssh -G github.com` lists `identitiesonly yes`, `identityfile ~/.ssh/github_rsa` then `~/.ssh/github`, and `kexalgorithms` with no `curve25519`, `ecdh` or `diffie-hellman` entry.

---

### Task 1: Key registry with legacy keys

```yaml-task
id: 1
description: keys/ssh registry holding the three legacy shared public keys, plus the R12 type test
role: executor
model: sonnet
tdd: required
requirements: [R12]
acceptance:
  - cmd: bats tests/scripts/ssh_key_registry.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ registry rejects a non-legacy ed25519 key'
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [keys/ssh/legacy-shared.home.pub, keys/ssh/legacy-shared.fleet-ed25519.pub, keys/ssh/legacy-shared.github.pub, tests/scripts/ssh_key_registry.bats, tests/bats-files.txt]
depends_on: []
parallel_group: wave-1
```

Write the legacy files from public data only: `legacy-shared.home.pub` = `~/.ssh/id_rsa.pub` on claude (RSA-2048 `SHA256:1oxk…`); `legacy-shared.fleet-ed25519.pub` = `ssh-keygen -y -f ~/.ssh/home` on claude (`SHA256:F2Nay…`); `legacy-shared.github.pub` = `~/.ssh/github.pub` (`SHA256:avf/…`). Never copy a private file. Test: every `keys/ssh/*.pub` parses with `ssh-keygen -lf`; every file other than the three named legacy files is RSA ≥4096 (read bits and type from `ssh-keygen -lf`); `registry rejects a non-legacy ed25519 key` runs the same check function against a temp directory holding a generated ed25519 `x.fleet.pub` and expects failure; and the same for a 2048-bit RSA one. Add the bats file to `tests/bats-files.txt`.

**Produces:** `keys/ssh/` layout `<machine>.<purpose>.pub`.

### Task 2: `-t ssh-keys`

```yaml-task
id: 2
description: lib/ssh_keys.sh run_ssh_keys (inventory, .pub repair, key generation, registry copy, gh registration) wired as -t ssh-keys
role: executor
model: sonnet
tdd: required
requirements: [R10, R11, R28]
acceptance:
  - cmd: bats tests/setup_env/ssh_keys.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ ssh-keys repairs a mismatched pub'
  - cmd: bats tests/setup_env/unit.bats
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/ssh_keys.sh, setup_env.sh, lib/helpers.sh, lib/workflows.sh, tests/setup_env/ssh_keys.bats, tests/setup_env/unit.bats, tests/bats-files.txt]
depends_on: [1]
```

`lib/helpers.sh` `process_args`: add arm `ssh-keys) readonly SSH_KEYS=1 ;;`, extend the SC2034 comment's list, add `ssh-keys : Generate this machine's RSA-4096 github and fleet keys` to `usage()`. `setup_env.sh`: `source lib/ssh_keys.sh` with the others and `[[ -n ${SSH_KEYS:-} ]] && _run_or_exit run_ssh_keys`. `lib/workflows.sh` untouched unless `_run_or_exit` needs nothing (then drop it from the list).

`run_ssh_keys` in order: (1) inventory: for each file in `_SSH_KEYS_HOME` whose first line matches `^-----BEGIN .*PRIVATE KEY-----$`, print name, `ssh-keygen -y -P '' -f` type or `passphrase: skipped`, and `pub: match|mismatch|missing`; then `ssh-add -l` output (or `agent: none`). (2) For each `mismatch`, `mv <name>.pub <name>.pub.bak-<UTC %Y%m%dT%H%M%SZ>` and write `ssh-keygen -y -P '' -f <name>` to `<name>.pub`. (3) For `github fleet`: skip an existing `<purpose>_rsa` with a message; else `ssh-keygen -q -t rsa -b 4096 -N '' -f … -C "bruce@<host> <purpose> <date>"`, then copy the `.pub` to `_SSH_KEYS_REGISTRY/<host>.<purpose>.pub` and print `git -C <repo> add keys/ssh/<host>.<purpose>.pub`. (4) `github`: if `gh auth status` lists `admin:public_key`, `gh ssh-key add … --title "<host> <date>"`, else print `gh auth login -s admin:public_key` and `https://github.com/settings/ssh/new`; a failing `gh ssh-key add` warns and returns 2. Never calls `ssh-add -D` or `-d`.

**Tests** (`HOME` fixture, stub `gh` recording argv): `ssh-keys creates github and fleet RSA 4096`, `ssh-keys comment format`, `ssh-keys skips existing key unchanged` (mtime and checksum), `ssh-keys creates no gitlab key`, `ssh-keys copies pub to registry`, `ssh-keys does not commit` (no new commit in a fixture repo), `ssh-keys repairs a mismatched pub` (backup exists, new pub matches private), `ssh-keys leaves matching pub untouched`, `ssh-keys skips passphrase key` (generated with `-N pw`), `ssh-keys inventory writes nothing` (tree checksum before/after with no mismatch and keys present), `ssh-keys registers with gh when scoped`, `ssh-keys prints fallback without scope`, `ssh-keys never clears agent` (stub `ssh-add` records no `-D`/`-d`). Add a `process_args` test for `-t ssh-keys` to `tests/setup_env/unit.bats`.

### Task 3: keychain block

```yaml-task
id: 3
description: 5_general.zsh keychain loads new keys or legacy fallback in one call and removes loaded legacy keys
role: executor
model: sonnet
tdd: required
requirements: [R27]
acceptance:
  - cmd: bats tests/zshrc.d/unit.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ keychain removes a loaded legacy key'
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [.config/.zshrc.d/5_general.zsh, tests/zshrc.d/unit.bats]
depends_on: []
parallel_group: wave-1
```

Replace the per-key loop with one `eval "$("${_keychain}" --eval --ignore-missing <keys>)"` where keys are, per purpose, `github_rsa` if `~/.ssh/github_rsa` exists else `github`, and `fleet_rsa` if `~/.ssh/fleet_rsa` exists else `id_rsa`; Linux without `HAS_DEVTOOLS` uses only the `fleet` purpose. Never `gitlab` or `home`. Then for each pair (`github`→`github_rsa`, `id_rsa`→`fleet_rsa`) where the new key exists, and for `gitlab` always: if `ssh-add -L` contains the legacy `.pub`'s key blob (field 2), run `ssh-add -d <legacy>.pub >/dev/null 2>&1`. Keep the `[[ -o interactive ]]` guard, the quoted `"${_keychain}"`, and the `_OVERRIDE_KEYCHAIN_BIN` seam. Add `_OVERRIDE_SSH_DIR` [`${HOME}/.ssh`] for tests.

**Tests** (keychain stub echoing its args into an `SSH_AUTH_SOCK` export; real throwaway `ssh-agent`): `keychain loads new keys when present`, `keychain falls back to legacy`, `keychain non-devtools linux fleet only`, `keychain removes a loaded legacy key`, `keychain silent when nothing to remove` (second interactive source prints nothing), `keychain never loads gitlab or home`, `keychain single call` (stub invoked once). Keep the existing keychain tests green; update any asserting the old four-key list.

### Task 4: `.ssh/config` identities and KEX removal list

```yaml-task
id: 4
description: IdentitiesOnly and new-key-first IdentityFile order, gitlab block removed, global removal-list KexAlgorithms
role: executor
model: sonnet
tdd: required
requirements: [R13, R14]
acceptance:
  - cmd: bats tests/scripts/ssh_routing.bats tests/ssh_config.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ kexalgorithms removal list'
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [.ssh/config, tests/scripts/ssh_routing.bats, tests/ssh_config.bats]
depends_on: []
parallel_group: wave-1
```

Edit `.ssh/config`: delete `Host gitlab.com`; `Host github.com` gets `IdentitiesOnly yes`, `IdentityFile ~/.ssh/github_rsa`, `IdentityFile ~/.ssh/github`; `Host 192.168.51.*`, `Host *.home.conecrazy.ca`, `Host *-home` and both Darwin `Match host claude|workstation exec "[ … = Darwin ]"` blocks get `IdentitiesOnly yes` and `IdentityFile ~/.ssh/fleet_rsa`, `~/.ssh/id_rsa`, `~/.ssh/home` in that order; the `*.amazonaws.com`, `3.*`, `13.*`, `18.*` blocks unchanged. Append `Host *` with `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*` as the last block (first-value-wins leaves per-host settings free). Rewrite the comment that says IdentityFile lists `id_rsa` after `home`.

**Tests** via `ssh -G -F <repo>/.ssh/config` (with the existing uname stub for Darwin): `github identities order`, `fleet blocks identities order` for each listed block on both platforms, `identitiesonly yes on listed blocks`, `aws blocks unchanged`, `no gitlab block`, `kexalgorithms removal list` (resolved list contains `sntrup761x25519-sha512@openssh.com` and none of `curve25519-sha256`, `ecdh-`, `diffie-hellman-`), `no KexAlgorithms allow list` (every `KexAlgorithms` value starts with `-`).

### Task 5: Docs

```yaml-task
id: 5
description: README usage for -t ssh-keys and the rollout checklist, plan index row (docs-only, no behavior change)
role: executor
model: sonnet
tdd: not-applicable
acceptance:
  - cmd: 'grep -q "ssh-keys" README.md'
    exit_code: 0
  - cmd: 'grep -q "2026-12-11-pq-ssh-pr2-keys" docs/superpowers/README.md'
    exit_code: 0
  - cmd: make check-claude-md-budget
    exit_code: 0
max_retries: 2
files_touched: [README.md, docs/superpowers/README.md]
depends_on: [2, 3, 4]
```

README: `-t ssh-keys` in the workflow list with one paragraph (what it creates, that it never commits or clears the agent, the gh scope). Plan index: All Plans row, In Progress.

## Orchestrator steps

1. After Task 5: `make test`; fix until 0.
2. V2 before merge: on claude, workstation, studio, laptop and ratna (by `ssh`), record `ssh -V` (≥9.0) and `ssh -G -F <branch .ssh/config> github.com; echo $?` (0); and the PR1 audit `--check kex` from each. Record in the PR body.
3. Phase 3 chain, PR, merge.
4. Per machine: pull, `./setup_env.sh -t ssh-keys`, collect `.pub` files into one registry PR; new interactive shell; audit `--only github --check userkey` (V3).

## Non-goal check

Reviewer run 2026-12-11 against the 8 effective non-goals (N5 as amended): 8 CLEAR, 0 CONFLICT, 0 UNCLEAR. Close calls judged CLEAR: N4 (`ssh-add -d` only unloads a key from the local agent; legacy keys stay in `IdentityFile` and on GitHub), N5 (the R12 test's ed25519 key is a throwaway in a temp directory), N1 (only `.pub` data is copied). No resolution needed.
