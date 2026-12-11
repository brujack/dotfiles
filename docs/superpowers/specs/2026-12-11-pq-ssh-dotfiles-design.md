# Post-quantum ssh and elliptic-curve key rotation: the dotfiles side

- **Date:** 2026-12-11
- **Status:** Draft
- **Backlog rows:** "Post-quantum crypto for every ssh and cloudflared link" and "Rotate every ssh user and host key off 256-bit elliptic curves" (both P1, `docs/superpowers/README.md`)
- **Sibling spec:** terraform_ansible writes its own spec for the infrastructure hosts (phase 3); this spec is the dotfiles part (phases 1, 2, 2w, 3c and the dotfiles half of 5)

## Problem

Two threats, one programme of work.

1. **Harvest now, decrypt later.** A recorded ssh session whose key exchange is classical is
   readable once a quantum computer exists. The fix is a post-quantum hybrid key exchange,
   `mlkem768x25519-sha256` (OpenSSH 9.9+) or `sntrup761x25519-sha512` (OpenSSH 9.0+), pinned so
   that a downgrade fails closed.
2. **A classical weakness in elliptic curves.** On 2026-12-05 Anthropic and OpenAI said in a joint
   statement that researchers at each company found weaknesses in widely used cryptography. No
   official statement names a curve. Press reporting and one researcher's public comments say
   the attacks are classical, on elliptic curves, and apply to more than one curve; NSA's
   2026-12-02 advisory asks for an inventory of everything except P-384/P-521. This spec
   therefore treats every 256-bit curve as suspect (Ed25519, P-256, X25519), and does not rely
   on P-384 either, since nobody has said the attack is size-bounded. Ssh _signatures_ (host
   keys and user keys) are the exposed part; the key exchange hybrids stay secure while their
   post-quantum half holds.

OpenSSH has no post-quantum signature key type (`ssh -Q key` on `claude`, OpenSSH 10.2p1), so
the signature answer is RSA, which this attack does not reach.

## Measured baseline (premise check)

Read-only, 2026-12-11, `claude` as the client, `ssh -vvv -o BatchMode=yes -o
StrictHostKeyChecking=yes -o UpdateHostKeys=no`, by IP. Population: the 21 targets listed;
one client (`claude`); one day.

| Negotiated key exchange         | Targets (server OpenSSH)                                                                                            |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `mlkem768x25519-sha256`         | github.com, claude, workstation (10.2p1), studio (10.5), common-1 (10.2p1), prox-1, prox-2 (10.0p2), pfSense (10.3) |
| `sntrup761x25519-sha512`        | bastion, bind-master, bind-slave, docker-server, downloads, nut, plex-2 (9.6p1), TrueNAS (9.2p1)                    |
| `curve25519-sha256` (classical) | synology-1, synology-2 (8.2)                                                                                        |
| not measured                    | prox-0 (no route; retired), cruncher ports 22 and 2222 (no sshd yet)                                                |

- Every target negotiated an `ssh-ed25519` host key, and every reachable target also offers
  `rsa-sha2-512` (from each server's KEXINIT proposal).
- `claude` authenticated to github.com with the shared ed25519 key `~/.ssh/github`, created on
  the laptop and copied to every machine; it is the only key on the GitHub account
  (`gh api users/<login>/keys`: one `ssh-ed25519` entry). Its public half is published at
  `github.com/<login>.keys`.
- The fleet login key `~/.ssh/home` is RSA-2048, shared the same way.
- `claude`'s `known_hosts` holds almost no infrastructure host (0 of 12 by short or full name,
  except docker-server and prox-1/2 by FQDN); `workstation`'s (hashed, 55 entries) holds all of
  them except pfSense and TrueNAS, which only the Studio holds (ed25519 and RSA entries). So
  "host key verification failed" on most baseline lines is "unknown to this client", not an attack.
- Not measured from `claude`: ratna (macOS 13), the laptop, the three work Macs. Their client
  OpenSSH decides what they negotiate, so the audit runs from each of them too.

Since the baseline: the operator turned sshd off on both Synologys (2026-12-11; synology-1
refuses port 22, synology-2 still answered at 2026-12-11 and is to be re-checked), and retired
prox-0.

## Decisions (operator, 2026-12-11)

1. **Per-machine keys.** Every machine generates its own keys and never copies a private key.
   Bootstrap of a new machine: HTTPS clone of the public dotfiles repo, keys generated on the
   machine, public keys registered through `gh auth login -s admin:public_key` (device flow)
   and `gh ssh-key add`, or pasted into GitHub's web UI.
2. **Key type RSA-4096** for user and host keys. Not P-384: safe only if the attack is
   size-bounded, which is unconfirmed.
3. **Purposes:** `github`, `gitlab`, `fleet`. `fleet` (login to machines the operator owns)
   replaces the old `home` name, which collides with the machine name `home-1`.
4. **The old shared keys stay valid until the work Macs are rotated in person.** The work
   Macs `reception`, `home-1` and `office` cannot be reached remotely. They run sshd for logins
   from the work LAN.
5. **Ownership split with terraform_ansible.** dotfiles owns sshd and `authorized_keys` on the
   machines the operator works at: claude, workstation, studio, laptop, ratna, cruncher (WSL and
   Windows), reception, home-1, office. terraform_ansible owns the infrastructure hosts.
   pfSense and TrueNAS are configured by hand in their own UIs.
6. **cruncher gets inbound ssh on split ports:** Windows OpenSSH Server on 2222, configured by
   `setup_windows.ps1`; WSL2 sshd on 22 through mirrored networking.
7. **The audit is a reusable tool**, `bin/ssh-crypto-audit`, used as every phase's done-check.
8. **Blink (`bruce@blink`, ecdsa P-256) is retired**; terraform_ansible removes it.
9. **First trust comes from a client that already holds the host's key**: workstation for the
   infrastructure hosts, the Studio for pfSense and TrueNAS. Where no client can fetch the RSA
   key over a verified session, the operator reads its fingerprint in the appliance's UI; trust
   on first use is never the method.

## Phases

| Phase | Owner               | Content                                                                                     | Done when                                                                                          |
| ----- | ------------------- | ------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| 1     | dotfiles            | `bin/ssh-crypto-audit`, the target list, baseline runs                                      | audit runs from claude, workstation, studio and laptop; results in the PR body                     |
| 2     | dotfiles            | `-t ssh-keys`, key registry, `.ssh/config` identities and client KEX pin, GitHub keys added | audit `USERKEY PASS` for github.com from each rotated machine; `KEX PASS` everywhere it was before |
| 2w    | dotfiles            | cruncher split-port sshd                                                                    | audit reaches cruncher on 22 and 2222                                                              |
| 2s    | dotfiles            | `authorized_keys` rendering and `-t ssh-harden` on dotfiles-owned sshd machines             | audit `HOSTKEY PASS` and `REFUSES-CLASSICAL PASS` per machine                                      |
| 3     | terraform_ansible   | infrastructure hosts (its own spec)                                                         | same audit columns per host, plus the Proxmox cluster check                                        |
| 3a    | operator            | pfSense, TrueNAS host keys and pins through their UIs; Synology sshd off                    | audit per host; Synology port 22 refused                                                           |
| 3c    | dotfiles            | `.ssh/known_hosts_fleet`, client host-key pins, `home-lan-probe` on RSA                     | audit `HOSTKEY PASS` for every target from every client                                            |
| 4     | both                | cloudflared post-quantum on the tunnel and the clients                                      | measured version and negotiated group                                                              |
| 5     | operator, in person | work Macs rotated; legacy keys revoked                                                      | GitHub lists no ed25519 key; no `legacy-shared` file remains                                       |

Order constraints: a server stops offering its ed25519 host key (2s, 3, 3a) only after every
client that connects to it, including the ansible controller on workstation, holds its RSA
host key (3c's `known_hosts_fleet`). The legacy keys are revoked only in phase 5. Until then
every change only adds.

## Design

### 1. `bin/ssh-crypto-audit`

Per target, runs

```
ssh -vvv -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes \
    -o UpdateHostKeys=no -o ControlMaster=no -o ControlPath=none \
    -p <port> <user>@<name> exit </dev/null
```

with the client's own `.ssh/config` in force, so it measures what that client really does.
`StrictHostKeyChecking=yes` and `UpdateHostKeys=no` mean it never writes `known_hosts`. It
connects by the name clients use, never by IP, because `known_hosts` is keyed by name.

From the `-vvv` transcript it reads: the negotiated key exchange (`kex: algorithm:`), the
negotiated host-key algorithm (`kex: host key algorithm:`), the server's offered host-key
algorithms (the `host key algorithms:` line after `peer server KEXINIT proposal`), the server
version, whether host verification failed, and the accepted user key (`Server accepts key:`
with its type).

Columns and verdicts:

| Column              | PASS                                                                                                          | FAIL                                    | Other                                                   |
| ------------------- | ------------------------------------------------------------------------------------------------------------- | --------------------------------------- | ------------------------------------------------------- |
| `KEX`               | `mlkem768x25519-sha256` or `sntrup761x25519-sha512` (with or without `@openssh.com`)                          | any other                               | `-` when no `kex:` line                                 |
| `HOSTKEY`           | `rsa-sha2-512` or `rsa-sha2-256` negotiated and verified                                                      | `ssh-ed25519`, any `ecdsa-*`, `ssh-rsa` | `UNKNOWN` when this client does not hold the host's key |
| `USERKEY`           | accepted key is RSA of at least 3072 bits                                                                     | accepted key is ed25519 or ECDSA        | `-` when no key was accepted                            |
| `REFUSES-CLASSICAL` | a second connection with `-o KexAlgorithms=curve25519-sha256` ends in `no matching key exchange method found` | that connection gets past key exchange  |                                                         |

Exit codes: 0 when every requested check passes for every target; 1 when any requested check
fails or is `UNKNOWN`; 2 when any target could not be measured (no `kex:` line: refused,
unreachable, timeout) or the self-check failed. Unmeasured is never a pass. `--check
kex,hostkey,userkey,refusal` chooses the columns that decide the exit code (default all);
`--targets <file>` chooses the list; `--tsv` prints tab-separated output for recording. Output
is one aligned row per target plus the server version.

Self-check: before any target, the parser is run on a bundled transcript of a classical
negotiation and must classify it `KEX FAIL` and `HOSTKEY FAIL`; otherwise exit 2. A parser
that reads nothing therefore cannot report a clean fleet.

Target list: `config/ssh-audit-targets`, lines of `<label> <name> <port> <user>`, `#`
comments. Git-ignored, because dotfiles is public and the list maps the home network;
`config/ssh-audit-targets.example` is tracked. A site with a different network (the work LAN)
keeps its own local file.

Portability: bash 3.2 compatible (no associative arrays, no `${var,,}`), POSIX `sed`/`awk`, so
it runs on stock macOS including ratna. Never calls `sudo`.

### 2. Per-machine user keys: `./setup_env.sh -t ssh-keys`

Interactive, because `ssh-keygen` prompts for a passphrase; keychain loads the keys as today.
For each purpose in `github gitlab fleet`:

1. If `~/.ssh/<purpose>_rsa` exists, report it and skip it; never overwrite. Rotating again
   means deleting it by hand first.
2. `ssh-keygen -t rsa -b 4096 -a 100 -f ~/.ssh/<purpose>_rsa -C "bruce@<host> <purpose> <YYYY-MM-DD>"`,
   where `<host>` is `hostname -s` with the `-1` wireless suffix removed.
3. Copy the `.pub` to `keys/ssh/<host>.<purpose>.pub` in the dotfiles checkout and print the
   commit command (it does not commit or push).
4. For `github`: if `gh` is authenticated with `admin:public_key`, run
   `gh ssh-key add ~/.ssh/github_rsa.pub --title "<host> <YYYY-MM-DD>"`; otherwise print the
   `gh auth login -s admin:public_key` command and the web-UI fallback. `gitlab` prints its
   web-UI instruction only.

### 3. Key registry `keys/ssh/`

Tracked public keys, `<machine>.<purpose>.pub`, one key per file. During the transition it
also holds `legacy-shared.home.pub` (the current RSA-2048 fleet key) and
`legacy-shared.github.pub` (the current ed25519 GitHub key), deleted in phase 5. A test
asserts every file parses with `ssh-keygen -l -f` and that no file other than the two
`legacy-shared` ones is anything but RSA of at least 4096 bits.

### 4. `.ssh/config`

- Each `Host` that names an `IdentityFile` lists the new `<purpose>_rsa` first and the old
  file second, plus `IdentitiesOnly yes`, so the agent stops offering every key (today
  workstation is offered the GitHub key).
- A global `KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512` goes in only after the
  phase-1 audit shows `KEX PASS` for every target from every client that has run it. The
  Synologys no longer run sshd; nothing else in the baseline needs a classical exchange.
- Phase 5 removes the old `IdentityFile` lines.

### 5. `authorized_keys` on dotfiles-owned sshd machines

A new `setup_user` step, run only where sshd is already enabled (Linux: `systemctl
is-enabled ssh`; macOS: `launchctl print system/com.openssh.sshd` succeeds). It never enables
sshd; cruncher's is enabled by its own explicit setup (section 7).

It renders `~/.ssh/authorized_keys` from `keys/ssh/*.fleet.pub` plus
`keys/ssh/legacy-shared.home.pub` while that file exists. The registry is the only source: a
key added by hand is removed. A real file, mode 0600, not a symlink (sshd `StrictModes`).
Before writing it copies the current file to `~/.ssh/authorized_keys.bak-<UTC timestamp>`,
prints the keys added and removed (by fingerprint and comment), and refuses to write a set
with zero keys. An unchanged result writes nothing. Removing a key that is not in the registry
needs an explicit `--prune`: without it the step lists the keys it would remove, writes
nothing, and returns non-zero, because a hand-managed file may hold a key something depends on
(workstation's current contents are unmeasured).

Trust: whoever can push to dotfiles master can add a login key to these machines. That is the
trust `setup_env.sh` already has on them, since it runs as the operator there.

### 6. `./setup_env.sh -t ssh-harden [--stage keys|pin]`

Run deliberately, one machine at a time, with sudo.

- `--stage keys`: if `/etc/ssh/ssh_host_rsa_key` is missing or under 4096 bits, regenerate it
  with `ssh-keygen -t rsa -b 4096 -N "" -f /etc/ssh/ssh_host_rsa_key` (old pair moved aside to
  `.bak-<UTC>`). Nothing else changes; clients still negotiate ed25519.
- `--stage pin`: refuses unless the RSA host key is at least 4096 bits. Writes
  `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf`:

  ```
  KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512
  HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256
  PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256
  HostKey /etc/ssh/ssh_host_rsa_key
  PasswordAuthentication no
  KbdInteractiveAuthentication no
  ```

  then runs `sshd -t`; on failure it deletes the drop-in and exits 1 without reloading. On
  success it reloads (`systemctl reload ssh` on Linux, `launchctl kickstart -k
system/com.openssh.sshd` on macOS), and `sshd -T` must list exactly one `hostkey`, the RSA
  one. The file is `10-` so it sorts first (sshd keeps the first value of each keyword). It
  must not run before the machine's RSA host key is in `known_hosts_fleet` on master
  (section 8); it checks that by fingerprint and refuses otherwise.

### 7. cruncher

- **Windows** (`setup_windows.ps1 -setup`): install the OpenSSH Server capability, set
  `Port 2222`, an RSA-4096 host key only, the same algorithm lines as section 6, key-only
  login; `administrators_authorized_keys` rendered from the registry with the ACL that file
  requires (SYSTEM and Administrators only); a firewall rule allowing TCP 2222 from
  192.168.51.0/24 only; service start type Automatic.
- **WSL2**: `.wslconfig` gets `networkingMode=mirrored` and a raised `vmIdleTimeout`; a
  Hyper-V firewall rule allows TCP 22 inbound from 192.168.51.0/24 only; a scheduled task at
  boot starts the distribution; inside WSL, systemd enables `ssh`, and sections 5 and 6 apply
  as on any Linux machine.
- First run is at the console. After it the audit must reach `cruncher` on 22 and
  `cruncher-win` on 2222. Windows OpenSSH's version is unmeasured; the audit records it.

### 8. Host-key changeover and `known_hosts_fleet`

For each sshd machine M, with the audit between steps:

1. M gets an RSA-4096 host key (`-t ssh-harden --stage keys`, or terraform_ansible, or the
   appliance UI). Clients notice nothing.
2. From a client whose `known_hosts` already trusts M (workstation for infrastructure hosts,
   the Studio for pfSense and TrueNAS):
   `ssh -o HostKeyAlgorithms=ssh-ed25519 M cat /etc/ssh/ssh_host_rsa_key.pub`; that line,
   keyed by every name and every IP any client uses for M (ansible reaches bind-master and
   bind-slave by IP, 192.168.51.40 and .41, so their lines carry `name,fqdn,ip`), goes into
   the tracked `.ssh/known_hosts_fleet`
   (which replaces `.ssh/known_hosts_home`). Where the appliance's shell cannot print the key,
   the operator reads the RSA fingerprint in its UI and it must equal `ssh-keyscan -t rsa`
   before the line is committed. GitHub's RSA host key must match both
   `api.github.com/meta` (`ssh_keys`) and the key fetched over the current ed25519-verified
   connection.
3. `.ssh/config` sets `UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts_fleet` for
   all hosts, in that order: ssh writes newly accepted keys (ansible's `accept-new`) to the
   first file, so the tracked file is never written. The option replaces the default list,
   so both files are named. Overriding it also turns off OpenSSH's default `UpdateHostKeys`
   (ssh_config(5)); that is intended, because `known_hosts_fleet` is the authoritative source
   of RSA host keys and no client learns one any other way. dotfiles owns this setting; the
   ansible controller picks it up from `~/.ssh/config`, because ansible's `ssh_args` override
   only the options they name (agreed with terraform_ansible 2026-12-11). Then it pins
   `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` for M. `bin/home-lan-probe` switches to
   `ssh-keyscan -t rsa` and the RSA fingerprints in the same commit.
4. M stops offering ed25519 (`-t ssh-harden --stage pin`, terraform_ansible, or the UI).
5. M's ed25519 lines leave `known_hosts_fleet`. A global client `HostKeyAlgorithms` pin goes in
   once every target passes.

Rollback: steps 1 to 3 only add and are reverted by reverting their commit. Step 4 is reverted
by deleting the drop-in and reloading; `ssh-harden` keeps the operator's current session alive
(reload, not restart), and the audit runs from a second client before that session is closed.

## Error handling

- Audit: unreachable or unparseable is exit 2 and never a pass; host unknown is `UNKNOWN`,
  exit 1.
- `-t ssh-keys`: an existing key is skipped, never overwritten; a failing `gh ssh-key add` is a
  warning that names the fallback, and the key files stay.
- `authorized_keys` render: refuses an empty set; backs up before every write; unchanged
  writes nothing.
- `ssh-harden --stage pin`: `sshd -t` failure removes the drop-in and does not reload; refuses
  without a 4096-bit RSA host key or without that key's line on master.

## Testing

Bats, under the suite isolation rules in `CLAUDE.md`; nothing touches the real `~/.ssh`,
`/etc/ssh`, `known_hosts` or GitHub.

- Audit parser against `-vvv` transcripts captured from real runs (claude to github.com and to
  workstation; a local `sshd -D -p <port> -f <tmp config>` in `BATS_TEST_TMPDIR` for an RSA
  host key and for a refused classical exchange), never hand-typed. Cases: mlkem, sntrup,
  classical, ed25519 host key, RSA host key, unknown host, auth refused with key exchange still
  measured, refusal, empty output (exit 2), unreachable (exit 2), and a corrupted self-check
  transcript (exit 2).
- `-t ssh-keys` with `HOME` redirected and a `gh` mock: generates RSA-4096 with the stated
  comment, skips an existing key, never writes outside the fixture.
- Render step against a fixture registry: added/removed report, backup made, empty set
  refused, unchanged writes nothing, mode 0600, not a symlink.
- `ssh-harden` against a fixture `/etc/ssh` through a seam and a `sudo` shim: a 2048-bit key
  is regenerated, `--stage pin` refuses without a 4096-bit key, an `sshd -t` failure leaves no
  drop-in.

## Requirements

- **R1.** `[PR1]` `bin/ssh-crypto-audit` exists and, per target, prints the negotiated key exchange, the negotiated host-key algorithm, the accepted user key type and the server version.
- **R2.** `[PR1]` The audit's ssh invocation passes `-o BatchMode=yes`, `-o StrictHostKeyChecking=yes` and `-o UpdateHostKeys=no`, and the audit never writes to any `known_hosts` file.
- **R3.** `[PR1]` The audit classifies `KEX` PASS only for `mlkem768x25519-sha256` or `sntrup761x25519-sha512` (with or without the `@openssh.com` suffix), and FAIL for any other negotiated key exchange.
- **R4.** `[PR1]` The audit classifies `HOSTKEY` PASS only for a verified `rsa-sha2-512` or `rsa-sha2-256` host key, FAIL for `ssh-ed25519`, any `ecdsa-*` or `ssh-rsa`, and `UNKNOWN` when host key verification failed because the client holds no key for the host.
- **R5.** `[PR1]` The audit's `REFUSES-CLASSICAL` check connects with `-o KexAlgorithms=curve25519-sha256` and is PASS only when that connection fails with `no matching key exchange method found`.
- **R6.** `[PR1]` The audit exits 0 when every requested check passes, 1 when any requested check is FAIL or `UNKNOWN`, and 2 when any target produced no `kex:` line or the self-check failed.
- **R7.** `[PR1]` Before measuring any target, the audit classifies a bundled classical transcript and exits 2 unless the result is `KEX FAIL` and `HOSTKEY FAIL`.
- **R8.** `[PR1]` `config/ssh-audit-targets` is git-ignored and `config/ssh-audit-targets.example` is tracked.
- **R9.** `[PR1]` The audit runs under bash 3.2: it uses no associative arrays and no `${var,,}` or `${var^^}` expansion.
- **R10.** `[PR2]` `./setup_env.sh -t ssh-keys` creates `~/.ssh/github_rsa`, `~/.ssh/gitlab_rsa` and `~/.ssh/fleet_rsa` as RSA 4096-bit keys with comment `bruce@<host> <purpose> <YYYY-MM-DD>`, and skips without modifying any that already exists.
- **R11.** `[PR2]` `-t ssh-keys` copies each new public key to `keys/ssh/<host>.<purpose>.pub`, where `<host>` is `hostname -s` without a trailing `-1`, and does not commit or push.
- **R12.** `[PR2]` A test fails if any `keys/ssh/*.pub` other than `legacy-shared.home.pub` and `legacy-shared.github.pub` is not an RSA key of at least 4096 bits.
- **R13.** `[PR2]` Every `.ssh/config` `Host` block that names an `IdentityFile` sets `IdentitiesOnly yes` and lists the `<purpose>_rsa` file before the legacy file.
- **R14.** `[PR2]` `.ssh/config` sets `KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512` for all hosts.
- **R15.** `[PR3]` The `authorized_keys` step renders `~/.ssh/authorized_keys` only from `keys/ssh/*.fleet.pub` and `keys/ssh/legacy-shared.home.pub`, as a regular file with mode 0600, and runs only where sshd is already enabled.
- **R16.** `[PR3]` The `authorized_keys` step copies the existing file to `authorized_keys.bak-<UTC timestamp>` before writing, prints added and removed keys by fingerprint, refuses to write zero keys, writes nothing when the result is unchanged, and, without `--prune`, writes nothing and returns non-zero when the result would remove any existing key.
- **R17.** `[PR3]` `-t ssh-harden --stage pin` writes `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf` with exactly the six lines `KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512`, `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256`, `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256`, `HostKey /etc/ssh/ssh_host_rsa_key`, `PasswordAuthentication no` and `KbdInteractiveAuthentication no`.
- **R18.** `[PR3]` `--stage pin` refuses when `/etc/ssh/ssh_host_rsa_key` is under 4096 bits or its public key is not in `.ssh/known_hosts_fleet` on `origin/master`, and when `sshd -t` fails it deletes the drop-in and does not reload sshd.
- **R19.** `[PR3]` `--stage keys` replaces an RSA host key under 4096 bits with a new 4096-bit one, moving the old pair to `.bak-<UTC timestamp>`, and changes nothing else.
- **R20.** `[PR4]` `setup_windows.ps1 -setup` configures Windows OpenSSH Server on port 2222 with only an RSA-4096 host key, the key exchange, host-key and pubkey algorithm lines of R17, key-only login, an `administrators_authorized_keys` rendered from the registry, and a firewall rule allowing TCP 2222 from 192.168.51.0/24 only.
- **R21.** `[PR4]` cruncher's WSL setup writes `networkingMode=mirrored` to `.wslconfig`, adds a Hyper-V firewall rule allowing TCP 22 from 192.168.51.0/24 only, and registers a boot task that starts the distribution.
- **R22.** `[PR5]` `.ssh/known_hosts_fleet` replaces `.ssh/known_hosts_home`, and no tracked file other than dated specs and plans names `known_hosts_home` (`.ssh/config`'s `UserKnownHostsFile` lines and `lib/repo_sessions.sh` included).
- **R23.** `[PR5]` `bin/home-lan-probe` scans with `ssh-keyscan -t rsa`, and the fingerprints in `.ssh/config`'s `home-lan-probe` `Match` lines are the RSA host keys of claude and workstation.
- **R24.** `[PR5]` `.ssh/config` pins `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` for a host only when that host's RSA key is in `known_hosts_fleet`.
- **R25.** `[PR5]` Every `UserKnownHostsFile` setting in `.ssh/config` is `~/.ssh/known_hosts ~/.ssh/known_hosts_fleet`, the personal file first, and one applies to all hosts.
- **R26.** `[PR5]` Every `known_hosts_fleet` line for a host lists each name and IP clients use for it, and the lines for bind-master and bind-slave include 192.168.51.40 and 192.168.51.41.
- **V1.** Baseline: the audit runs from claude, workstation, studio and the laptop over the full target list; each output is pasted in PR1's body.
- **V2.** Before R14 merges, the audit shows `KEX PASS` for every target from every client that has run it, ratna included.
- **V3.** After `-t ssh-keys` on a machine and the key's registration, the audit shows `USERKEY PASS` for github.com from that machine.
- **V4.** After `--stage pin` on each dotfiles-owned sshd machine, the audit from a second client shows `HOSTKEY PASS` and `REFUSES-CLASSICAL PASS`, and `sshd -T` lists exactly one `hostkey`.
- **V5.** pfSense's and TrueNAS's RSA host keys in `known_hosts_fleet` were fetched over a session the Studio verified, or their fingerprints read in the appliance UI equal `ssh-keyscan -t rsa`.
- **V6.** synology-1 and synology-2 refuse TCP 22.
- **V7.** After phase 5, `gh api users/<login>/keys` lists no `ssh-ed25519` key and `keys/ssh/` holds no `legacy-shared` file.
- **N1.** No private key is copied between machines, committed, or sent anywhere.
- **N2.** No change disables or loosens host key checking (`StrictHostKeyChecking no`, `accept-new` added, `UserKnownHostsFile /dev/null`).
- **N3.** No server stops offering its ed25519 host key before its RSA host key is in `known_hosts_fleet` on master.
- **N4.** The legacy shared keys are not revoked on GitHub or removed from any `authorized_keys` before phase 5.
- **N5.** No ECDSA key of any size and no ed25519 key is generated.
- **N6.** dotfiles does not configure sshd on any terraform_ansible-owned host.
- **N7.** Nothing enables sshd on a machine where it is disabled, except cruncher's setup in R20 and R21.
