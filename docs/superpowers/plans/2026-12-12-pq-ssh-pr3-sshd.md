# Post-quantum ssh PR3: authorized_keys render and ssh-harden Implementation Plan

> **Status: DONE** — merged as dotfiles#537 (f793363b) 2026-12-12.

spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
scope: PR3

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** every dotfiles-owned machine with sshd enabled trusts exactly the registry's `fleet` keys (plus the two legacy shared keys until phase 5), and `-t ssh-harden` can move a machine's sshd to an RSA-4096 host key and a post-quantum-only key exchange, refusing until the client side (phase 3c) is ready.

**Architecture:** two new libraries. `lib/ssh_authorized_keys.sh` holds `run_authorized_keys`, a `setup_user` step that renders `~/.ssh/authorized_keys` from `keys/ssh/`. `lib/ssh_harden.sh` holds `run_ssh_harden`, wired as `-t ssh-harden --stage keys|pin|users`. Both resolve every path and binary through a seam, so no test touches the real `~/.ssh`, `/etc/ssh`, sshd, systemd or launchd.

**Tech Stack:** bash (3.2-safe is not required: both run under `setup_env.sh`'s bash 5), OpenSSH, git, bats.

## Global Constraints

- Render sources: `keys/ssh/*.fleet.pub` plus `keys/ssh/legacy-shared.home.pub` and `keys/ssh/legacy-shared.fleet-ed25519.pub` when they exist; nothing else (R31). Result: a regular file, mode 0600, not a symlink (R15).
- Render runs only when sshd is already enabled: Linux `systemctl is-enabled ssh.service` or `systemctl is-enabled ssh.socket` succeeds; macOS `launchctl print system/com.openssh.sshd` succeeds (R15, R31). Nothing enables sshd (N7).
- Render: backup `authorized_keys.bak-<UTC %Y%m%dT%H%M%SZ>` before any write; print added and removed keys by fingerprint and comment; refuse zero keys (rc 1); unchanged writes nothing; a removal without `--prune` writes nothing and returns 2, which `run_setup_user` reports as WARN and continues past (R16). The legacy shared keys are never removed while their registry files exist (N4).
- `--stage pin` drop-in is exactly three lines, in order: `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*`, `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256`, `HostKey /etc/ssh/ssh_host_rsa_key`, at `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf` (R17). `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256` is added only by `--stage users` (R32).
- Every Linux reload is `sudo systemctl try-reload-or-restart ssh.service`; macOS never reloads and never calls `launchctl kickstart` (R32, R35). No stage writes `PasswordAuthentication` or `KbdInteractiveAuthentication` (R35, N8).
- No ECDSA or ed25519 key is generated as a user or host key (N5, amended): the host key is `ssh-keygen -t rsa -b 4096 -N ""`.
- Seams (production default in brackets): `_AUTHKEYS_SSH_DIR` [`${HOME}/.ssh`], `_SSH_KEYS_REGISTRY` [`${DOTFILES_REPO_ROOT}/keys/ssh`, shared with `lib/ssh_keys.sh`], `_SYSTEMCTL_BIN` [`systemctl`], `_SSHD_LAUNCHCTL_BIN` [`launchctl`], `_SSH_HARDEN_ETC` [`/etc/ssh`], `_SSHD_BIN` [`/usr/sbin/sshd`], `_SSH_KEYGEN_BIN` [`ssh-keygen`, shared], `_SSH_HARDEN_REPO` [`${DOTFILES_REPO_ROOT}`], `_SSH_HARDEN_FLEET_REF` [`origin/master`], `_SSH_HARDEN_CONFIG` [`${DOTFILES_REPO_ROOT}/.ssh/config`], `_SSH_KEYS_HOST` [shared]. Tests set every one at `setup()` scope; stubs are written into `BATS_TEST_TMPDIR`, never into `tests/stubs/` or `tests/mocks/`.
- Ownership (N6): both `run_authorized_keys` and `run_ssh_harden` refuse when `PROFILE` is `unknown` or unset after `detect_env` (`log_warn` naming the hostname, render rc 0, harden rc 1). `PROFILE_MAP` holds exactly decision 5's dotfiles-owned machines (laptop, studio, reception, ratna, office, home-1, workstation, claude, cruncher), so a terraform_ansible host never qualifies.
- `_SSH_HARDEN_FLEET_REF`, `_SSH_HARDEN_REPO` and `_SSH_HARDEN_CONFIG` decide what the N3 gate trusts, and `_SSH_HARDEN_ETC`, `_SSHD_BIN`, `_SYSTEMCTL_BIN` and `_SSH_KEYGEN_BIN` choose a root-written path or a binary run under `sudo`, so inside `lib/ssh_harden.sh` all seven are read through `_bats_seam` (honoured only under bats; the rule in `_bats_seam`'s doc comment); an exported value outside bats is ignored. (Revised in Phase 2 after Task 3's spec review; the plan first gated only the first three.)
- Every git call that reads the fleet ref uses `env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE git -C "${repo}"` (shell-007).
- `CLAUDE.md` is 84995/85000 bytes: Task 4's edit must not grow it.
- `make test` runs several minutes: Tasks 1 to 3 gate on their own bats files and `make lint`; the orchestrator runs `make test` after Task 3 and after Task 4.

## Measured state (2026-12-12, from claude over ssh)

| Host        | sshd enabled by                 | `authorized_keys` now                         | RSA host key |
| ----------- | ------------------------------- | --------------------------------------------- | ------------ |
| claude      | `ssh.socket` (service disabled) | 600: `1oxk…`                                  | 3072         |
| workstation | service and socket              | 600: `1oxk…`, `F2Nay…`, Blink `w5/M…` (ECDSA) | 3072         |
| studio      | launchd                         | 600: `1oxk…`, `F2Nay…`, Blink                 | 3072         |
| laptop      | launchd                         | 400: `1oxk…`                                  | 3072         |
| ratna       | launchd                         | 400: `F2Nay…`, `1oxk…`, Blink                 | 2048         |

So the first render adds the five `*.fleet.pub` keys everywhere and keeps `1oxk…` (`legacy-shared.home.pub`) and `F2Nay…` (`legacy-shared.fleet-ed25519.pub`). On workstation, studio and ratna it would also remove Blink (retired, decision 8), so it returns 2 there until it is re-run with `--prune`. Every `sshd_config` includes `sshd_config.d/*`; the drop-ins already present are `50-cloud-init.conf` (claude) and `100-macos.conf` (the Macs), both sorting after `10-`.

## Verification (session level)

- `make test` exits 0; CI's bash coverage stays at or above 91%.
- On claude after merge: `./setup_env.sh -t setup_user` exits 0; `ssh-keygen -lf ~/.ssh/authorized_keys` lists the five `fleet` fingerprints, `1oxk…` and `F2Nay…` (7 lines); `stat -c %a` is `600`; one `authorized_keys.bak-*` exists. A second run prints no change and creates no new backup.
- V8 for claude: `bin/ssh-crypto-audit --only claude --check userkey` from workstation, studio, laptop and ratna, each with a `claude … fleet userkey` target line, shows `USERKEY PASS`.
- On workstation: the first run prints Blink's `w5/M…` fingerprint as a key it would remove, writes nothing, and `setup_user` ends with a WARN and exit 0; `--prune` then writes.
- `./setup_env.sh -t ssh-harden --stage pin` on claude (it calls `sudo` itself) exits 1 naming the missing `known_hosts_fleet` entry, and `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf` does not exist afterwards.
- Edge cases covered by tests: symlinked `authorized_keys`, a key line with options, mode 400 file, empty registry, sshd disabled on each platform, a `HostKey` line elsewhere in the config, a failing `sshd -t`, a stale fleet ref.

---

### Task 1: authorized_keys render

```yaml-task
id: 1
description: lib/ssh_authorized_keys.sh run_authorized_keys renders ~/.ssh/authorized_keys from the registry where sshd is enabled
role: executor
model: sonnet
tdd: required
requirements: [R15, R16, R31]
acceptance:
  - cmd: bats tests/setup_env/ssh_authorized_keys.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ authorized-keys without prune writes nothing and returns 2'
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/ssh_authorized_keys.sh, tests/setup_env/ssh_authorized_keys.bats]
depends_on: []
parallel_group: wave-1
```

`run_authorized_keys` (reads `AUTHKEYS_PRUNE`, set by Task 2):

1. `PROFILE` unknown or unset → `log_warn "<host> is not a dotfiles-owned machine (PROFILE=unknown); authorized_keys left unchanged"`, return 0. Then `_authkeys_sshd_enabled`: `LINUX` → `"${_SYSTEMCTL_BIN:-systemctl}" is-enabled ssh.service` or `… ssh.socket` (stdout and stderr discarded); `MACOS` → `"${_SSHD_LAUNCHCTL_BIN:-launchctl}" print system/com.openssh.sshd`. Neither → `log_info "sshd not enabled; authorized_keys left unchanged"`, return 0.
2. Build the rendered text: the sources in Global Constraints, `LC_ALL=C` sorted by file name, one line per file (`type body comment`, the file's first line). Zero lines → `log_error`, return 1.
3. Current keys: parse `${dir}/authorized_keys` if it exists (a symlink is read through), taking the key as the `ssh-*`/`ecdsa-*`/`sk-*` token and the following token, so a line with options still matches. Removed = current keys not rendered; added = rendered keys not current. Print each as `+ <fp> <comment>` / `- <fp> <comment>` (fingerprint from `"${_SSH_KEYGEN_BIN:-ssh-keygen}" -lf` on a one-line temp file).
4. Removed non-empty and `AUTHKEYS_PRUNE` unset → print `re-run with --prune to remove the keys marked -`, write nothing, return 2.
5. Unchanged (path is a regular file, not a symlink, mode 600, bytes equal the rendered text) → `log_info "authorized_keys unchanged"`, return 0.
6. Write: `mkdir -p`/`chmod 700` the dir; if the path exists, `cp` it (through a symlink, the content) to `authorized_keys.bak-<UTC>`; write the text to a temp file in the same dir, `chmod 600`, `rm -f` the path if it is a symlink, `mv -f` the temp file onto it. Any failure → `log_error`, remove the temp file, return 1.

**Tests** (fixture `HOME`, registry with 2 generated RSA-4096 `*.fleet.pub`, the two legacy files copied from the repo, recording `systemctl`/`launchctl` stubs exiting per a file): `authorized-keys renders registry fleet and legacy keys`, `authorized-keys ignores github and legacy github pubs`, `authorized-keys mode 600 regular file`, `authorized-keys replaces a symlink with a regular file` (target untouched), `authorized-keys backs up before writing`, `authorized-keys unchanged writes nothing` (no backup, mtime same), `authorized-keys rewrites a mode 400 file`, `authorized-keys reports added and removed fingerprints`, `authorized-keys without prune writes nothing and returns 2`, `authorized-keys with prune removes the extra key`, `authorized-keys matches a key line with options`, `authorized-keys refuses an empty registry`, `authorized-keys skips when sshd disabled on linux`, `authorized-keys runs when only ssh.socket enabled`, `authorized-keys skips when launchd has no sshd on macos`, `authorized-keys never enables sshd` (stub calls contain only `is-enabled`/`print`), `authorized-keys skips an unknown profile` (no stub call, no write), `registry holds legacy-shared.fleet-ed25519.pub` (the real repo file, R31). The file `source`s `lib/ssh_authorized_keys.sh` after `load_setup_env` until Task 2 wires it.

**Phase 2 review revision:** every existing line that will not survive the rewrite as a key line counts as removed and triggers the prune gate: a final line with no newline, an unparseable non-comment line (`- unparseable: …`), and a kept key whose options would be dropped (`- <fp> … (options dropped: …)`). Registry first lines must fingerprint (else rc 1), duplicates are written once, `\r` is stripped, `AUTHKEYS_PRUNE` counts only when it equals `1`, the unchanged check is a byte compare that excludes a symlink, an existing `~/.ssh` is never chmodded, and a backup name collision falls back to `mktemp`.

**Produces:** `run_authorized_keys` (rc 0 done or skipped, 1 refused/failed, 2 removal needs `--prune`).

### Task 2: wiring and `--prune`, `-t ssh-harden`, `--stage`

```yaml-task
id: 2
description: process_args --prune, -t ssh-harden and --stage; setup_env sources both libs and dispatches ssh-harden; run_setup_user calls the render
role: executor
model: sonnet
tdd: required
requirements: [R16]
acceptance:
  - cmd: bats tests/setup_env/unit.bats tests/setup_env/workflows.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ setup_user warns and continues when authorized-keys returns 2'
  - cmd: make check-bats-manifest
    exit_code: 0
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/helpers.sh, setup_env.sh, lib/workflows.sh, tests/setup_env/unit.bats, tests/setup_env/workflows.bats, tests/bats-files.txt]
depends_on: [1, 3]
```

`process_args` long options: `--prune) [[ -n "${AUTHKEYS_PRUNE+x}" ]] || readonly AUTHKEYS_PRUNE=1 ;;` and `--stage` taking a value exactly like `--venv-name` (missing or empty → `Error: --stage requires a value`, exit 1) into `readonly SSH_HARDEN_STAGE`. `-t` arm `ssh-harden) readonly SSH_HARDEN=1 ;;`; extend the SC2034 comment's consumer list. `usage()`: `ssh-harden : Move sshd to an RSA-4096 host key and post-quantum key exchange (--stage keys|pin|users, run with sudo)` and a `--prune` line under setup_user. `setup_env.sh`: `source` both new libs after `ssh_keys.sh`; `[[ -n ${SSH_HARDEN:-} ]] && _run_or_exit run_ssh_harden`. `run_setup_user`: right after `setup_dotfile_symlinks || return 1`: `local _ak_rc=0; run_authorized_keys || _ak_rc=$?`; rc 1 → `return 1`; rc 2 → `log_warn "authorized_keys has keys outside the registry; review the list above and re-run with --prune"`. Add both new bats files to `tests/bats-files.txt` (`git ls-files '*.bats' | LC_ALL=C sort`, after `git add -N`).

**Tests:** `unit.bats`: `process_args -t ssh-harden sets SSH_HARDEN`, `process_args --stage pin sets SSH_HARDEN_STAGE`, `process_args --stage without a value exits 1`, `process_args --prune sets AUTHKEYS_PRUNE`. `workflows.bats` (stub `run_authorized_keys`): `setup_user warns and continues when authorized-keys returns 2`, `setup_user fails when authorized-keys returns 1`, `setup_user calls authorized-keys after symlinks`.

### Task 3: `-t ssh-harden`

```yaml-task
id: 3
description: lib/ssh_harden.sh run_ssh_harden stages keys, pin and users with sshd -t/-T checks, fleet known_hosts gate and reload rules
role: executor
model: sonnet
tdd: required
requirements: [R17, R18, R19, R32, R35]
acceptance:
  - cmd: bats tests/setup_env/ssh_harden.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ ssh-harden pin removes the drop-in when sshd -T lists another hostkey'
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [lib/ssh_harden.sh, tests/setup_env/ssh_harden.bats]
depends_on: []
parallel_group: wave-1
```

`run_ssh_harden` reads `SSH_HARDEN_STAGE` (`keys|pin|users`, else `log_error` and return 1) and refuses (rc 1) unless `LINUX` or `MACOS`, and when `PROFILE` is unknown or unset (N6). `etc="$(_harden_etc)"` (`_SSH_HARDEN_ETC` via `_bats_seam`, default `/etc/ssh`), `key="${etc}/ssh_host_rsa_key"`, `dropin="${etc}/sshd_config.d/10-dotfiles-pq.conf"`. Writes into `etc` go through `sudo` (`sudo mv`, `sudo ssh-keygen`, `sudo tee`, `sudo rm -f`).

- `_harden_rsa_bits`: bits from `ssh-keygen -lf "${key}.pub"`, empty when missing.
- `_harden_reload`: `LINUX` → `sudo "$(_harden_systemctl)" try-reload-or-restart ssh.service` (the resolver honours `_SYSTEMCTL_BIN` only under bats); `MACOS` → nothing.
- `keys`: bits ≥ 4096 → `log_info`, return 0, no reload. Else move `key` and `key.pub` (each if present) to `.bak-<UTC>`, `sudo ssh-keygen -q -t rsa -b 4096 -N "" -f "${key}"`, then `_harden_reload`. A failed move or keygen moves back whatever was moved, removes a partial new key when there was no old pair, and returns 1.
- `_harden_fleet_check`: names = `_ssh_keys_host`, `<host>.home.conecrazy.ca`, plus every `HostName`/`HostKeyAlias` value inside a `Host`, `Match host` or `Match originalhost` block of the config whose pattern list (whitespace- and comma-split, `kw value` or `kw=value`, keywords case-insensitive, negations never matching) contains `<host>`, `<host>.home.conecrazy.ca` or `<host>-home` (amended R18). Ref, repo and config come through `_bats_seam` (defaults `origin/master`, `${DOTFILES_REPO_ROOT}`, its `.ssh/config`). Read `git show "<ref>:.ssh/known_hosts_fleet"` (GIT_* stripped) into a temp file; a failed read refuses with `run git fetch, then re-run; known_hosts_fleet is not on <ref>`. Each name: `ssh-keygen -F <name> -f <tmp>` must return a line whose type and body equal `key.pub`'s; list every name that fails, return 1.
- `pin`: refuse (rc 1) when bits < 4096 or the fleet check fails, before any write. Save an existing drop-in; write the three R17 lines (with `${key}`), plus the `PubkeyAcceptedAlgorithms` line only when the saved drop-in held it (amended R17/R32), via `sudo tee`, mode 644; `sudo sshd -t`, `sudo sshd -T`. Fail when either exits non-zero, or `-T` does not show exactly one `hostkey ${key}`, a `kexalgorithms` line with no `curve25519`/`ecdh`/`diffie-hellman` entry, `hostkeyalgorithms rsa-sha2-512,rsa-sha2-256` (and `pubkeyacceptedalgorithms rsa-sha2-512,rsa-sha2-256` when the users line was kept). On failure restore the saved drop-in, or `sudo rm -f` the new one when there was none (amended R18), print why, return 1 without reload; a failed restore prints `do not restart sshd until <path> is fixed or removed`. Else `_harden_reload`.
- `users`: refuse when the drop-in is missing (run `pin` first) or any `keys/ssh/legacy-shared.*` exists (N4, phase 5). Save the drop-in, append `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256` only if absent (`grep -qxF`), same `-t`/`-T` checks plus `pubkeyacceptedalgorithms`; on failure restore the saved copy (pin stays in force), return 1; else reload.

**Tests** (fixture `etc` with an `sshd_config.d`, fixture git repo whose `origin/master` ref holds `known_hosts_fleet`, fixture `.ssh/config`, recording `sshd` stub driven by files for `-t` rc and `-T` output, recording `systemctl` and `launchctl` stubs, `load_mocks` for `sudo`/`tee`): `ssh-harden keys replaces a 2048-bit host key`, `ssh-harden keys keeps a 4096-bit key and does not reload`, `ssh-harden keys backs up the old pair`, `ssh-harden pin refuses a 3072-bit key`, `ssh-harden pin refuses when known_hosts_fleet lacks a name`, `ssh-harden pin refuses when the fleet ref is missing`, `ssh-harden pin fleet names include HostName and HostKeyAlias`, `ssh-harden pin writes exactly the three lines`, `ssh-harden pin removes the drop-in when sshd -t fails`, `ssh-harden pin removes the drop-in when sshd -T lists another hostkey`, `ssh-harden pin reloads with try-reload-or-restart on linux`, `ssh-harden macos never calls launchctl`, `ssh-harden never writes password settings`, `ssh-harden pin does not write PubkeyAcceptedAlgorithms`, `ssh-harden users refuses while legacy keys exist`, `ssh-harden users restores the drop-in on failure`, `ssh-harden rejects an unknown stage`, `ssh-harden refuses an unknown profile` (no write, no sudo call), `ssh-harden ignores an exported fleet ref outside bats` (unset `BATS_TEST_TMPDIR` in a subshell, assert the default ref is read). The file `source`s `lib/ssh_harden.sh` after `load_setup_env` until Task 2 wires it.

**Produces:** `run_ssh_harden` (rc 0 done, 1 refused or failed).

### Task 4: Docs

```yaml-task
id: 4
description: README for authorized_keys and -t ssh-harden, CLAUDE.md seam pointer without growth, plan row, redundant backlog row removed (docs-only, no behavior change)
role: executor
model: sonnet
tdd: not-applicable
acceptance:
  - cmd: 'grep -q "ssh-harden" README.md'
    exit_code: 0
  - cmd: 'grep -q "2026-12-12-pq-ssh-pr3-sshd" docs/superpowers/README.md'
    exit_code: 0
  - cmd: '! grep -q "must keep .sntrup761x25519. for ratna" docs/superpowers/README.md'
    exit_code: 0
  - cmd: make check-claude-md-budget
    exit_code: 0
max_retries: 2
files_touched: [README.md, CLAUDE.md, docs/superpowers/README.md]
depends_on: [2]
```

README: `ssh-harden` row in the workflow table; under the ssh keys section a paragraph on the `authorized_keys` step (sources, sshd-enabled guard, backup, `--prune`) and one on the three stages and their order (keys, then pin only after phase 3c; users only in phase 5). `CLAUDE.md` line 318: replace `` `lib/ssh_keys.sh` `` with `` `lib/ssh_*.sh` `` (3 bytes shorter; the pointer stays § `ssh-keys and keychain seams`, which the orchestrator extends in ai-config). Plan index: All Plans row, In Progress. Delete the Backlog row `PR3 sshd KexAlgorithms must keep sntrup761x25519 for ratna`: R17's removal list already keeps every hybrid a server has.

## Orchestrator steps

1. Wave 1 (Tasks 1 and 3), then Task 2, then `make test`; fix until 0. Task 4, then `make test` again.
2. Before Phase 3 (pointer must resolve): in an ai-config worktree, append to `docs/knowledge/dotfiles-test-seams.md` § `ssh-keys and keychain seams` one paragraph naming the PR3 seams and their defaults (Global Constraints list); `make validate-knowledge`; commit to ai-config master after messaging the ai-config session.
3. Phase 3 chain, PR, CI green, merge.
4. Rollout, one machine at a time, operator's yes before each: pull, `./setup_env.sh -t setup_user`; on rc-2 machines review the `-` list (expect only Blink `w5/M…`), re-run with `--prune`; V8 audit from each client. `-t ssh-harden` stages run only per spec section 8, after phase 3c.

## Non-goal check

Reviewer run 2026-12-12 against the 8 effective non-goals (N5 as amended): 7 CLEAR, 0 CONFLICT, 1 UNCLEAR.

- N6 UNCLEAR. Quote: "`run_ssh_harden` reads `SSH_HARDEN_STAGE` (`keys|pin|users`, else `log_error` and return 1) and refuses unless `LINUX` or `MACOS`." Neither entry point checked host ownership, so `-t ssh-harden` would write a drop-in and a host key on any Linux host. Resolution (plan revision): both entry points refuse when `PROFILE` is unknown. Task 3 before: "refuses unless `LINUX` or `MACOS`." After: "refuses (rc 1) unless `LINUX` or `MACOS`, and when `PROFILE` is unknown or unset (N6)." Task 1 step 1 gained the same guard (rc 0, warn). Global Constraints gained the ownership line; both tasks gained a test.
- Reviewer side note (not scored): an exported `_SSH_HARDEN_FLEET_REF` could point the N3 gate at a non-master ref. Resolution (plan revision): the three trust-deciding seams are read through `_bats_seam`, with a test.
- CLEAR: N1, N2, N3 (pin refuses unless every name's RSA key is on the fleet ref), N4 (users refuses while legacy files exist; the render always includes them), N5 (only an RSA-4096 host key is generated), N7 (only `is-enabled`/`print`; `try-reload-or-restart` starts nothing inactive), N8 (test pins no password settings).
