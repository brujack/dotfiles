# Post-quantum ssh PR5b: RSA host-key pin and RSA LAN probe Implementation Plan

> **Status: DONE** — merged as dotfiles#547 (39eccea5) 2026-12-14.

spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
scope: PR5b

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** clients verify the five home machines by their RSA-4096 host keys only, so `-t ssh-harden --stage pin` (which stops sshd offering ed25519) can run on each machine without any client losing access.

**Architecture:** `bin/home-lan-probe` scans `ssh-keyscan -t rsa`, and the two `.ssh/config` probe `Match` lines carry claude's and workstation's RSA fingerprints. The ed25519 lines leave `.ssh/known_hosts_fleet`. `.ssh/config` sets `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` in every block that reaches a host with an RSA line in `known_hosts_fleet`, and in no other block.

**Tech Stack:** bash, OpenSSH (`ssh -G`, `ssh-keyscan`, `ssh-keygen`), bats.

## Global Constraints

- **Merge gate (V9):** this PR merges only after every client, the three work Macs (reception, office, home-1) included, has run `setup_user` and shown `test -r ~/.ssh/known_hosts_fleet`. The five home machines passed on 2026-12-13. A client without the file, connecting to a pinned host, would find no RSA key and refuse it. Open the PR as a draft (`gh pr create --draft`) and run `gh pr ready` only after the operator confirms the work Macs.
- **Branch from master after dotfiles' `fix/ssh-updatehostkeys-off` PR merges.** That PR also edits `tests/scripts/ssh_routing.bats` and the `Host *` block.
- Pinned hosts are exactly the hosts with an RSA line in `known_hosts_fleet`: claude, workstation, studio, laptop and ratna. cruncher, office, reception and home-1 are not pinned (R24).
- RSA fingerprints (measured 2026-12-13, equal to `ssh-keyscan -t rsa`): claude `SHA256:HyybzFqGxxpc6ULjhoY+0ngIV62S4eDVFNQUfuRfwz4`, workstation `SHA256:MEreHUxobkfX8sFBOI4M6PYQKIeiZN5xQkC54kEyZFY`.
- The value is exactly `rsa-sha2-512,rsa-sha2-256` (R17's server-side list), never `ssh-rsa`.
- A test RSA key made in `BATS_TEST_TMPDIR` is `-t rsa -b 2048 -N ''` (speed; N5 exempts test keys). No ed25519 or ECDSA key is generated anywhere.
- `make test` runs several minutes: Tasks 1 to 3 gate on their own bats files and `make lint`; the orchestrator runs `make test` after Task 3.

## Verification (session level)

- `make test` exits 0; CI bash coverage at or above 91%.
- After merge, on claude, workstation, studio, laptop and ratna: `git pull`. On a Mac, then `ssh -v claude true 2>&1 | grep 'host key algorithm'` prints `rsa-sha2-512` (or `-256`) and exits 0. The same for `ssh workstation`, `ssh studio`, `ssh laptop-1` and `ssh ratna`.
- On a Mac, `~/.local/bin/home-lan-probe 192.168.51.17 SHA256:HyybzFqGxxpc6ULjhoY+0ngIV62S4eDVFNQUfuRfwz4` exits 0 on the home LAN.
- Edge: `ssh -G cruncher | grep hostkeyalgorithms` shows OpenSSH's default list, not the pin.

---

### Task 1: home-lan-probe compares the RSA host key

```yaml-task
id: 1
description: bin/home-lan-probe scans ssh-keyscan -t rsa and compares the RSA fingerprint; its tests move to RSA test keys
role: executor
model: sonnet
tdd: required
requirements: [R23]
acceptance:
  - cmd: 'bats tests/scripts/home_lan_probe.bats < /dev/null'
    exit_code: 0
  - cmd: 'make lint < /dev/null'
    exit_code: 0
max_retries: 3
files_touched: [bin/home-lan-probe, tests/scripts/home_lan_probe.bats]
depends_on: []
```

**Tests first** (`tests/scripts/home_lan_probe.bats`):

- `setup()` generates the two keys with `ssh-keygen -q -t rsa -b 2048 -N ''` instead of ed25519.
- The header says RSA.
- The test `keyscan is called with exactly -T 1 -t ed25519 <ip>` becomes `... -t rsa <ip>` and asserts `-T 1 -t rsa 192.0.2.10`.
- Line 77's helper call uses `-t rsa`.
- Add a test, `an ed25519 key at the right IP is not accepted`: the stub prints an ed25519 public key (`ssh-keygen -q -t ed25519` is NOT allowed, so use a fixed public-key literal, `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINO7q0osgW75UMDI/oPQHwNKfVSb6mdefwN4zEQA7LIe`, claude's old public key). The fingerprint passed is that key's, `SHA256:ng/HWNyh2AZ1gm9iMy1Vd59+VFq8Sx00SJ6Uh3a7qfY`, and the probe exits 1. The stub in this test must also record its argv, so the test asserts `-t rsa` was requested.

**Then** `bin/home-lan-probe`: `-t ed25519` becomes `-t rsa`, and the header comment says "an RSA host key". A fingerprint check alone cannot tell key types apart, so also require `ssh-keygen -lf` column 4 to equal `(RSA)`: replace the awk with `awk 'NR == 1 && $4 == "(RSA)" {print $2}'`.

- [ ] Tests red, then code, then gates; commit `feat(ssh): home-lan-probe compares the RSA host key`.

### Task 2: RSA fingerprints in the probe Match lines; ed25519 lines leave the fleet file

```yaml-task
id: 2
description: The two .ssh/config probe Match lines carry claude's and workstation's RSA fingerprints, known_hosts_fleet drops its ed25519 lines, and the routing tests, README and fleet-file header follow
role: executor
model: sonnet
tdd: required
requirements: [R23]
acceptance:
  - cmd: 'bats tests/scripts/ssh_routing.bats < /dev/null'
    exit_code: 0
  - cmd: 'make lint < /dev/null'
    exit_code: 0
  - cmd: 'bash -c "! command grep -q ssh-ed25519 .ssh/known_hosts_fleet"'
    exit_code: 0
max_retries: 3
files_touched: [.ssh/config, .ssh/known_hosts_fleet, tests/scripts/ssh_routing.bats, README.md]
depends_on: [1]
```

**Tests first** (`tests/scripts/ssh_routing.bats`):

- `CLAUDE_FPR` and `WS_FPR` become the RSA fingerprints in Global Constraints.
- `FLEET_KEYS` drops its two `ED25519` rows.
- The plain-text test asserts 5 key lines (was 7), all RSA-4096.
- `tracked keys: fingerprints equal the ones pinned in the Match lines`: make it read the RSA fingerprints of the claude and workstation lines from `known_hosts_fleet` with `ssh-keygen -lf` and compare them with the `SHA256:` strings in `.ssh/config`.
- The probe-argv tests (lines ~183 and ~187) need no edit; they read the variables.

**Then:**

- `.ssh/config`: in the two `home-lan-probe` `Match` lines, replace `SHA256:ng/HWNyh2AZ1gm9iMy1Vd59+VFq8Sx00SJ6Uh3a7qfY` with claude's RSA fingerprint, and `SHA256:ZVFVKdcncNrEMmWrb/4gDdgn6NP0lgpQm1vxyFe1y/o` with workstation's.
- `.ssh/known_hosts_fleet`: delete the two `ssh-ed25519` lines. Rewrite header lines 3-4 to say each key was read over a verified session, equals `ssh-keyscan -t rsa`, and that the file holds RSA keys only.
- `README.md` line ~291: "compares the ed25519 fingerprint" becomes "compares the RSA host-key fingerprint".

- [ ] Tests red, then edits, then gates; commit `feat(ssh): RSA fingerprints for the LAN probe and fleet file`.

### Task 3: pin HostKeyAlgorithms to RSA for pinned hosts only

```yaml-task
id: 3
description: .ssh/config sets HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256 in every block reaching a host with an RSA line in known_hosts_fleet and nowhere else, with a test deriving both directions from the fleet file
role: executor
model: sonnet
tdd: required
requirements: [R24]
acceptance:
  - cmd: 'bats tests/scripts/ssh_routing.bats tests/ssh_config.bats < /dev/null'
    exit_code: 0
  - cmd: 'make lint < /dev/null'
    exit_code: 0
max_retries: 3
files_touched: [.ssh/config, tests/scripts/ssh_routing.bats]
depends_on: [2]
```

**Test first** (`tests/scripts/ssh_routing.bats`), using `config_literals` and `resolve`:

```bash
@test "hostkeyalgorithms is pinned to RSA exactly for names in known_hosts_fleet" {
  local fleet="${REPO_ROOT}/.ssh/known_hosts_fleet" lit plat name pinned pin=0 free=0
  local want=$'\nhostkeyalgorithms rsa-sha2-512,rsa-sha2-256\n'
  for lit in $(config_literals) github.com example.org; do
    for plat in Darwin Linux; do
      resolve "${plat}" "${lit}"
      [ "${status}" -eq 0 ]
      # The name ssh looks the key up by: hostkeyalias if set, else hostname.
      name="$(printf '%s' "${output}" | awk '$1 == "hostkeyalias" {a = $2} $1 == "hostname" {h = $2} END {print (a != "" ? a : h)}')"
      if ssh-keygen -F "${name}" -f "${fleet}" > /dev/null; then
        [[ "${output}" == *"${want}"* ]] || { printf 'not pinned: %s (%s, %s)\n' "${lit}" "${name}" "${plat}"; return 1; }
        pin=$((pin + 1))
      else
        [[ "${output}" != *"${want}"* ]] || { printf 'pinned without a fleet key: %s (%s)\n' "${lit}" "${plat}"; return 1; }
        free=$((free + 1))
      fi
    done
  done
  [ "${pin}" -ge 10 ]
  [ "${free}" -ge 4 ]
}
```

Prove both directions fail. In a scratch copy: delete one pin and see `not pinned`; add the pin to the cruncher list and see `pinned without a fleet key`.

**Then** `.ssh/config`. Add `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` to:

- the two Darwin direct blocks (`Match host claude exec ...Darwin"` and the workstation one);
- the Linux `Match host claude,workstation` block;
- `Host workstation-home` and `Host claude-home`.

Add a new block before `# fleet hostnames:` listing only the pinned names. It sets only the pin, so the fleet hostnames block and its drift test stay as they are:

```
# Hosts whose RSA host key is in known_hosts_fleet (R24): negotiate only RSA.
Host laptop laptop-1 ratna ratna-1 studio studio-1 workstation.home.conecrazy.ca claude.home.conecrazy.ca
  HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256
```

Run the test. If any literal resolves to a fleet name without the pin (for example a bare `claude` on Darwin taking the probe-fail ProxyJump route), the new test names it. Fix by pinning that block, never by weakening the test.

- [ ] Test red, then config, then gates; commit `feat(ssh): pin RSA host-key algorithms for fleet hosts`.
- [ ] Orchestrator: `make test` once.

## Non-goal check

Fresh reviewer, 2026-12-13: N1-N8 all CLEAR, none CONFLICT or UNCLEAR. N2: the RSA `HostKeyAlgorithms` pin narrows what clients accept, and dropping the ed25519 fleet lines affects only claude and workstation, both pinned to RSA. N3: the plan prepares for `--stage pin` but runs it nowhere, so no server stops offering ed25519 in this PR. N5: test keys are RSA-2048 in `BATS_TEST_TMPDIR`, and the ed25519 test uses a fixed public-key literal; no ed25519 or ECDSA key is generated. No plan revision needed.
