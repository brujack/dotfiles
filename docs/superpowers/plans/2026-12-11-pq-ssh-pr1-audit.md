# Post-quantum ssh PR1: `bin/ssh-crypto-audit` Implementation Plan

> **Status: DONE** — merged as dotfiles#532 (ebe9e0fa) 2026-12-12.

spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
scope: PR1

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a read-only audit that reports, per ssh target, the negotiated key exchange, host key, accepted user key and classical-refusal state, and exits fail-closed.

**Architecture:** one bash 3.2 script, `bin/ssh-crypto-audit`, sourceable for tests (main runs only when executed). Pure functions parse a saved `ssh -vvv` transcript and classify each column; a runner reads the target file, invokes ssh through seams, and aggregates exit codes. Tests replay transcripts captured from real runs.

**Tech Stack:** bash 3.2, POSIX `sed`/`awk`, OpenSSH client, bats.

## Global Constraints

- bash 3.2 compatible: no associative arrays, no `${var,,}` / `${var^^}` (R9). Never calls `sudo`.
- The ssh invocation passes `-o BatchMode=yes`, `-o StrictHostKeyChecking=yes`, `-o UpdateHostKeys=no`, `-o ControlMaster=no`, `-o ControlPath=none`, `-o ConnectTimeout=5`; the audit never writes any `known_hosts` (R2).
- Exit 0 all requested checks PASS; 1 any FAIL, `MISMATCH`, `UNKNOWN` or `NONE`; 2 anything unmeasured, a self-check failure, an unknown `--only` label, or a selection that leaves zero checks (R6, R34).
- Seams (production default in brackets): `_SSH_BIN` [`ssh`], `_PING_BIN` [`ping`], `_AUDIT_REGISTRY_DIR` [`<repo>/keys/ssh`], `_AUDIT_HOST` [`hostname -s` minus a trailing `-1`], `_AUDIT_TARGETS` [`<repo>/config/ssh-audit-targets`], `_AUDIT_UNAME` [`uname -s`].
- Fixtures under `tests/fixtures/ssh-audit/` are transcripts captured from real runs, never hand-typed; each file starts with one `#` comment line naming the command, client version and date it came from.
- Suite: `make test` takes several minutes here, so tasks gate on the new bats file and `make lint`; the orchestrator runs `make test` once after Task 3.

## Verification (session level)

- `make test` exits 0 with `tests/scripts/ssh_crypto_audit.bats` in the run.
- From `claude`: `bin/ssh-crypto-audit --targets <scratch copy of the baseline list>` prints `ssh -V` first, one row per target, `KEX PASS` for github.com, `HOSTKEY FAIL` (ed25519) for github.com, and exits 1 (V1 shape). `--only synology-1` with checks `refused` exits 0; `--only nosuch` exits 2.
- Edge cases covered by tests: empty transcript (exit 2), unknown host, mismatch, auth refused with kex measured, missing registry file, zero-check selection.
- Measured 2026-12-12 at the end of Phase 3: `make test` 5027 ok, 0 not ok (claude); `tests/scripts/ssh_crypto_audit.bats` 171/171 on claude and on the Studio under the stock `/bin/bash` 3.2.57. The `claude` run of the second bullet happens after merge, as V1.

---

### Task 1: Transcript parser and column classifiers

```yaml-task
id: 1
description: Sourceable bin/ssh-crypto-audit with parse and classify functions, self-check, and captured fixtures
role: executor
model: sonnet
tdd: required
requirements: [R1, R3, R4, R7, R9, R29]
acceptance:
  - cmd: bats tests/scripts/ssh_crypto_audit.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ self-check'
  - cmd: make lint
    exit_code: 0
max_retries: 3
files_touched: [bin/ssh-crypto-audit, tests/scripts/ssh_crypto_audit.bats, tests/fixtures/ssh-audit/mlkem-github-auth.txt, tests/fixtures/ssh-audit/sntrup-unknown-host.txt, tests/fixtures/ssh-audit/classical.txt, tests/fixtures/ssh-audit/rsa-hostkey.txt, tests/fixtures/ssh-audit/mismatch.txt, tests/fixtures/ssh-audit/refused-kex.txt, tests/fixtures/ssh-audit/proxyjump.txt, tests/fixtures/ssh-audit/revoked.txt, tests/fixtures/ssh-audit/banner-spoof.txt, tests/fixtures/ssh-audit/two-accepted-keys.txt, tests/bats-files.txt, .gitattributes]
depends_on: []
```

**Fixtures** (capture, never type; every capture is the client's own `-E` log, not stderr, revised in Phase 2; later additions proxyjump (real `-J`), revoked (`@revoked` known_hosts line), banner-spoof (sshd `Banner` with spoofed lines), two-accepted-keys, forge-kexinit and forge-debug (adversarial fake-server logs from review) follow the same rules): `mlkem-github-auth.txt` from `ssh -vvv -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -T git@github.com exit`; `sntrup-unknown-host.txt` from the same flags against `bruce@192.168.41.4`; `classical.txt`, `rsa-hostkey.txt`, `mismatch.txt` and `refused-kex.txt` from a throwaway `/usr/sbin/sshd -D -e -p <free port> -f <tmp cfg> -h <tmp key>` in `mktemp -d` (no root; `<tmp cfg>` sets `ListenAddress 127.0.0.1`; the process is killed after each capture and the temp directory removed; the system sshd is never touched; disposable keys only, per the N5 amendment): classical with client `-o KexAlgorithms=curve25519-sha256 -o HostKeyAlgorithms=ssh-ed25519` against an sshd holding an ed25519 key; rsa with `-o HostKeyAlgorithms=rsa-sha2-512` and a matching known_hosts; mismatch with a known_hosts holding a different RSA key for `[127.0.0.1]:<port>`; refused-kex with sshd `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*` and client `-o KexAlgorithms=curve25519-sha256`. Redact nothing except usernames/paths if desired; keep the `debug1:` lines intact.

**Functions** (in `bin/ssh-crypto-audit`, main guarded by `[[ "${BASH_SOURCE[0]}" == "${0}" ]]`):

- `audit_parse <file>` reads the ssh client's own `-E` debug log (never stderr: a login banner goes to stderr and an implicit ProxyJump child logs to stderr, measured 2026-12-11) and prints `kex=…`, `hostkey_alg=…`, `offered_hostkeys=…`, `server_version=…`, `hostkey_state=verified|unknown|mismatch|failed|unverified`, `accepted_type=…`, `accepted_fp=SHA256:…`, one per line, empty values allowed. Only `^debugN:` lines count; values are validated. Exactly one `Remote protocol version` line or every field is empty and the state `unverified`. `verified` only on `Host '…' is known and matches the … host key.`; `unknown`, `mismatch`, `failed` (any other verification failure, revoked keys included) win over it. The accepted key is the last `Server accepts key:` before `Authenticated to … using "publickey"`, else empty. (Revised during Phase 2 after review: the original `ok|unknown|mismatch` defaulted to ok and failed open.)
- `audit_kex <alg>` → `PASS` for `mlkem768x25519-sha256`, `sntrup761x25519-sha512`, `sntrup761x25519-sha512@openssh.com`; `-` for empty; else `FAIL`.
- `audit_hostkey <alg> <state>` → `-` for an empty or `(no match)` algorithm; `UNKNOWN`, `MISMATCH`, `FAIL` (failed) by state; `UNMEASURED` for `unverified`; for `verified`, `PASS` for `rsa-sha2-512`/`rsa-sha2-256` and `FAIL` otherwise.
- `audit_userkey <accepted_fp> <kex> <purpose> <hostkey_state>` → `-` unless the state is `verified` (authentication never ran); `NONE` when kex non-empty and fp empty; `FAIL` when `${_AUDIT_REGISTRY_DIR}/${_AUDIT_HOST}.<purpose>.pub` is missing or unreadable or its `ssh-keygen -lf` fingerprint differs; `PASS` when equal.
- `audit_self_check` runs `audit_parse` on a classical transcript embedded as a heredoc and returns 2 unless `audit_kex` gives `FAIL` and `audit_hostkey` gives `FAIL`.

**Tests** (names begin as shown so gates can match): `parse mlkem…`, `parse sntrup unknown…`, `kex PASS mlkem`, `kex PASS sntrup suffixed`, `kex FAIL classical`, `kex - empty`, `hostkey PASS rsa`, `hostkey FAIL ed25519`, `hostkey UNKNOWN`, `hostkey MISMATCH`, `userkey PASS registry match`, `userkey FAIL legacy key`, `userkey FAIL missing registry file`, `userkey NONE kex without key`, `self-check passes`, `self-check fails on corrupted transcript` (override the heredoc via a seam `_AUDIT_SELFCHECK_FILE`), `no bash 4 syntax` (`! grep -nE 'declare -A|local -A|\$\{[A-Za-z_]+(,,|\^\^)\}' bin/ssh-crypto-audit`). Add the bats file to `tests/bats-files.txt` (`git ls-files '*.bats' | LC_ALL=C sort` after `git add`).

**Interfaces — Produces:** the five functions above with those exact names and outputs; seams `_AUDIT_REGISTRY_DIR`, `_AUDIT_HOST`, `_AUDIT_SELFCHECK_FILE`.

### Task 2: Runner, target file and exit codes

```yaml-task
id: 2
description: Target-file parsing, ssh/ping invocation through seams, refusal probes, refused state, --only/--check/--tsv and exit aggregation
role: executor
model: sonnet
tdd: required
requirements: [R2, R5, R6, R8, R30, R34]
acceptance:
  - cmd: bats tests/scripts/ssh_crypto_audit.bats
    exit_code: 0
    stdout_match: 'ok [0-9]+ runner zero checks exits 2'
  - cmd: make lint
    exit_code: 0
  - cmd: 'git check-ignore -q config/ssh-audit-targets'
    exit_code: 0
max_retries: 3
files_touched: [bin/ssh-crypto-audit, tests/scripts/ssh_crypto_audit.bats, config/ssh-audit-targets.example, .gitignore]
depends_on: [1]
```

**Target file:** lines `<label> <name> <port> <user> <purpose> <checks>`; `#` comments and blank lines skipped; `<checks>` a comma list of `kex,hostkey,userkey,refusal` or the word `refused`. A malformed line exits 2 naming the line number. `config/ssh-audit-targets` added to `.gitignore`; `config/ssh-audit-targets.example` tracked, with github.com (`kex,hostkey,userkey`, no `refusal`), one fleet host (`kex,hostkey,userkey,refusal`) and one `refused` line, using RFC 5737 addresses.

**Runner:** prints `client: <_SSH_BIN -V 2>&1>` first. Per target: `"${_SSH_BIN}" -vvv -E <temp log> -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none -p <port> <user>@<name> exit </dev/null` with the `-E` log under one `mktemp -d` cleaned by a subshell `EXIT` trap (stderr is kept separately and read only for `Connection refused`); parse the log; no `kex:` line → row `UNMEASURED`, exit ≥2. `refusal` adds three runs with `-o KexAlgorithms=curve25519-sha256`, `ecdh-sha2-nistp256`, `diffie-hellman-group14-sha256`: PASS only if all three `-E` logs contain `no matching key exchange method found`; FAIL if any has a `kex: algorithm:` line; else unmeasured (exit 2). `refused`: PASS only if the transcript contains `Connection refused` and `"${_PING_BIN}"` answers (`-c 1 -W 2` when `_AUDIT_UNAME` is `Linux`, `-c 1 -t 2` on `Darwin`); else exit 2.

**Completion rule** (revised from exit 0: `ssh -T git@github.com exit` exits 1, connection failures exit 255, measured 2026-12-11): keep the ssh exit status of the main connection; when it is 255 (ssh's own error), every column that would be `PASS` becomes `UNMEASURED` (exit 2), while `FAIL`, `MISMATCH`, `UNKNOWN` and `NONE` stand. A refusal PASS counts only when the same target's main connection completed (status 0–123 and exactly one genuine `Authenticated to` line, revised after review) with a verified host key; otherwise the target exits 2 even if REFUSES shows FAIL. This closes a forge that injects verdict lines into the log and disconnects before the genuine ones (measured by Phase 2 review with a fake server); the parser's exactly-once rule closes the injected-beside-genuine case. Tests: a mocked ssh returning 255 with a PASS-shaped log reads UNMEASURED and exits 2.

**Exit mapping:** 2 for any requested column that is unmeasured (`KEX -`, `HOSTKEY -`/`UNMEASURED`, `USERKEY -`, refusal unmeasured, `refused` unmet by timeout), a self-check failure, an unknown `--only` label or a zero-check selection; otherwise 1 for any `FAIL`, `MISMATCH`, `UNKNOWN` or `NONE`; 2 wins over 1. Pass the parsed `hostkey_state` as `audit_userkey`'s 4th argument.

**Options:** `--targets <file>`, `--only <l1,l2>` (unknown label → exit 2), `--check <cols>` (columns outside a target's list are not evaluated; zero evaluated checks across the selection → exit 2), `--tsv` (tab-separated, same fields). Row fields: `label name KEX HOSTKEY USERKEY REFUSES server_version`.

**Tests** (mock ssh: a stub at `_SSH_BIN` that records argv to a file and prints a fixture chosen by its `-o KexAlgorithms=` argument or by `MOCK_AUDIT_FIXTURE`): `runner passes BatchMode StrictHostKeyChecking UpdateHostKeys` (argv file), `runner never writes known_hosts` (HOME fixture, no file created), `runner refusal PASS when all three refused`, `runner refusal FAIL when one negotiates`, `runner refusal unmeasured exits 2`, `runner refused PASS on Connection refused and ping`, `runner refused timeout exits 2`, `runner ping flags Darwin`, `runner unknown only label exits 2`, `runner zero checks exits 2`, `runner malformed line exits 2`, `runner exit 1 on FAIL`, `runner exit 0 all PASS`, `runner tsv has tabs`, `runner prints client version first`.

**Interfaces — Consumes:** Task 1 functions. **Produces:** CLI `bin/ssh-crypto-audit [--targets F] [--only L] [--check C] [--tsv]`.

### Task 3: Docs and index

```yaml-task
id: 3
description: Name the audit in CLAUDE.md within the byte ceiling, README usage, plan index row (docs-only, no behavior change)
role: executor
model: sonnet
tdd: not-applicable
acceptance:
  - cmd: make check-claude-md-budget
    exit_code: 0
  - cmd: 'grep -q "ssh-crypto-audit" README.md'
    exit_code: 0
  - cmd: 'grep -q "2026-12-11-pq-ssh-pr1-audit" docs/superpowers/README.md'
    exit_code: 0
max_retries: 2
files_touched: [CLAUDE.md, README.md, docs/superpowers/README.md]
depends_on: [2]
```

`CLAUDE.md` is 84993 of 85000 bytes. Replace "`bin/` (`repo-session`, `home-lan-probe`)" in the Layout line with "`bin/` (operator tools)", which also stops the list going stale; check `wc -c CLAUDE.md` ≤ 85000. README: a short usage section for `bin/ssh-crypto-audit` (target-file format, the example file, exit codes). `docs/superpowers/README.md`: an All Plans row for this plan, In Progress.

## Orchestrator steps

1. After Task 3: `make test` once (it exceeds the subagent timeout); fix and re-run until 0.
2. Phase 3 chain, then PR (not draft: every task is in before the push).
3. After merge: V1 baseline from claude, workstation, studio and laptop with a local `config/ssh-audit-targets`; paste outputs in the PR body.

## Non-goal check

Reviewer run 2026-12-11 against the 8 effective non-goals: 6 CLEAR, 1 CONFLICT, 1 UNCLEAR.

- N5 CONFLICT — quote: "classical with client `-o KexAlgorithms=curve25519-sha256 -o HostKeyAlgorithms=ssh-ed25519` against an sshd holding an ed25519 key" (a rootless sshd needs a generated ed25519 host key). Resolution: spec amendment to N5 exempting throwaway keys created and deleted inside a test or capture temp directory; plan text unchanged here.
- N7 UNCLEAR — quote: "from a throwaway `/usr/sbin/sshd -D -e -p <free port> -f <tmp cfg> -h <tmp rsa key>` in `mktemp -d` (no root)". Resolution: plan revised. Before: the quoted text. After: "… `-h <tmp key>` in `mktemp -d` (no root; `<tmp cfg>` sets `ListenAddress 127.0.0.1`; the process is killed after each capture and the temp directory removed; the system sshd is never touched; disposable keys only, per the N5 amendment)". The mismatch fixture's other key is stated as RSA.
