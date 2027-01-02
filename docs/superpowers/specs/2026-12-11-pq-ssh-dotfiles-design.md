# Post-quantum ssh and elliptic-curve key rotation: the dotfiles side

- **Date:** 2026-12-11
- **Status:** Approved
- **Approved:** 2026-12-11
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

OpenSSH 10.6 (2026-10-06) added the hybrid post-quantum signature `ssh-mldsa44-ed25519`,
secure while ML-DSA holds. No endpoint here runs 10.6: distribution sshd is 9.2 to 10.3, the
Studio's client 10.5p1, and `ssh -Q key` on `claude` (10.2p1) lists no ML-DSA type. So this
rollout uses RSA-4096, which every endpoint accepts and which the NSA advisory's inventory list
does not name (it lists DSA, curves other than P-384/P-521, EdDSA, old Diffie-Hellman groups and
pairing-based schemes; one cryptographer's reading, words.filippo.io/nsa-advisory, calls RSA and
P-384 a stopgap). No primary source says RSA is unaffected; it is the best signature available
on every endpoint today. Moving to `ssh-mldsa44-ed25519` as endpoints reach 10.6 is a backlog
row, not this spec.

## Measured baseline (premise check)

Read-only, 2026-12-11, `claude` as the client, `ssh -vvv -o BatchMode=yes -o
StrictHostKeyChecking=yes -o UpdateHostKeys=no`, by IP. Population: the 21 targets listed;
one client (`claude`); one day.

| Negotiated key exchange         | Targets (server OpenSSH)                                                                                            |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `mlkem768x25519-sha256`         | github.com, claude, workstation (10.2p1), studio (10.5), common-1 (10.2p1), prox-1, prox-2 (10.0p2)                 |
| `sntrup761x25519-sha512`        | bastion, bind-master, bind-slave, docker-server, downloads, nut, plex-2 (9.6p1), TrueNAS (9.2p1)                    |
| `curve25519-sha256` (classical) | synology-1, synology-2 (8.2)                                                                                        |
| not measured                    | prox-0 (no route; retired), cruncher ports 22 and 2222 (no sshd yet)                                                |

- Every target negotiated an `ssh-ed25519` host key, and every reachable target also offers
  `rsa-sha2-512` (from each server's KEXINIT proposal).
- `claude` authenticated to github.com with the shared ed25519 key `~/.ssh/github`, created on
  the laptop and copied to every machine; it is the only key on the GitHub account
  (`gh api users/<login>/keys`: one `ssh-ed25519` entry). Its public half is published at
  `github.com/<login>.keys`.
- The key files are not what their names say. On `claude`, `~/.ssh/home` is an ed25519
  private key (`SHA256:F2Nay…`) beside a `home.pub` that is a copy of `id_rsa.pub`; fleet
  logins actually use `~/.ssh/id_rsa` (RSA-2048, `SHA256:1oxk…`), the only key in `claude`'s
  `authorized_keys`. All five private keys there open with an empty passphrase. The ansible
  templates also authorise `ssh-ed25519 bruce@laptop.home.conecrazy.ca` on about 17 playbooks'
  hosts, so fleet login through an ed25519 key does exist. Other machines are not inventoried;
  phase 2 starts with a per-machine inventory (section 2).
- `claude`'s `known_hosts` holds almost no infrastructure host (0 of 12 by short or full name,
  except docker-server and prox-1/2 by FQDN); `workstation`'s (hashed, 55 entries) holds all of
  them except TrueNAS, which only the Studio holds (ed25519 and RSA entries). So
  "host key verification failed" on most baseline lines is "unknown to this client", not an attack.
- Not measured from `claude`: ratna (macOS 13), the laptop, the three work Macs. Their client
  OpenSSH decides what they negotiate, so the audit runs from each of them too. The operator
  states (2026-12-11) that the laptop and the three work Macs run macOS 27.2.1, the Studio's
  release, whose client measured `OpenSSH_10.5p1`; so ratna is the only client expected below
  OpenSSH 9.9, to be confirmed by V2's per-client `ssh -V`.

Since the baseline: the operator turned sshd off on both Synologys (2026-12-11; synology-2's
was kept alive by DSM's rsync service and turned off there). Both now answer ping and refuse
TCP 22 with `Connection refused`. prox-0 is retired.

## Decisions (operator, 2026-12-11)

1. **Per-machine keys.** Every machine generates its own keys and never copies a private key.
   Bootstrap of a new machine: HTTPS clone of the public dotfiles repo, keys generated on the
   machine, public keys registered through `gh auth login -s admin:public_key` (device flow)
   and `gh ssh-key add`, or pasted into GitHub's web UI.
2. **Key type RSA-4096** for user and host keys. Not P-384: safe only if the attack is
   size-bounded, which is unconfirmed. `ssh-mldsa44-ed25519` follows later, per endpoint, once
   it runs OpenSSH 10.6 (backlog row).
3. **Purposes:** `github` and `fleet`. `fleet` (login to machines the operator owns)
   replaces the old `home` name, which collides with the machine name `home-1`. GitLab is
   dropped: the operator has not used it in years and holds no code there, so no `gitlab` key
   is generated and the `Host gitlab.com` block is deleted.
4. **The old shared keys stay valid until the work Macs are rotated in person.** The work
   Macs `reception`, `home-1` and `office` cannot be reached remotely. They run sshd for logins
   from the work LAN. Re-confirmed after Step 8 pointed out that, with the key registry, the
   published ed25519 GitHub key also gates login to every dotfiles-owned machine.
5. **Ownership split with terraform_ansible.** dotfiles owns sshd and `authorized_keys` on the
   machines the operator works at: claude, workstation, studio, laptop, ratna, cruncher (WSL and
   Windows), reception, home-1, office. terraform_ansible owns the infrastructure hosts.
   TrueNAS is configured by hand in its own UI.
6. **cruncher gets inbound ssh on split ports:** Windows OpenSSH Server on 2222, configured by
   `setup_windows.ps1`; WSL2 sshd on 22 through mirrored networking.
7. **The audit is a reusable tool**, `bin/ssh-crypto-audit`, used as every phase's done-check.
8. **Blink (`bruce@blink`, ecdsa P-256) is retired**; terraform_ansible removes it.
9. **First trust comes from a client that already holds the host's key**: workstation for the
   infrastructure hosts, the Studio for TrueNAS. Where no client can fetch the RSA
   key over a verified session, the operator reads its fingerprint in the appliance's UI; trust
   on first use is never the method.
10. **New user keys have no passphrase**, as the existing keys have none. The keys rely on file
    mode 0600 and the machine's disk; keychain still loads them into the agent.
11. **Password login stays on workstation and claude.** It is deliberate network design:
    cloudflared runs on `bastion`, on a separate network, and `bastion` may reach only
    workstation and only by password, so that a compromise of `bastion` leaks no key. The
    journal shows it in use (16 `Accepted password for bruce from 192.168.41.4` on workstation
    and 16 from 192.168.51.12 on claude, the jump hop, over 60 days to 2026-12-09). No part of
    this programme changes `PasswordAuthentication` or `KbdInteractiveAuthentication` on workstation
    or claude. cruncher's two new listeners are not on that path and are key-only (section 7).

## Phases

| Phase | Owner               | Content                                                                                     | Done when                                                                                          |
| ----- | ------------------- | ------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| 1     | dotfiles            | `bin/ssh-crypto-audit`, the target list, baseline runs                                      | audit runs from claude, workstation, studio and laptop; results in the PR body                     |
| 2     | dotfiles            | `-t ssh-keys`, key registry, `.ssh/config` identities and client KEX pin, GitHub keys added | audit `USERKEY PASS` for github.com from each rotated machine; `KEX PASS` everywhere it was before |
| 2w    | dotfiles            | cruncher split-port sshd                                                                    | audit reaches cruncher on 22 and 2222                                                              |
| 2s    | dotfiles            | `authorized_keys` rendering; `-t ssh-harden --stage keys`, then `--stage pin` after 3c, on dotfiles-owned sshd machines | audit `USERKEY PASS` (fleet) per machine after the render; `HOSTKEY PASS` and `REFUSES-CLASSICAL PASS` after the pin |
| 3     | terraform_ansible   | infrastructure hosts (its own spec)                                                         | same audit columns per host, plus the Proxmox cluster check                                        |
| 3a    | operator            | TrueNAS host key and pins through its UI; Synology sshd off                                 | audit per host; Synology port 22 refused                                                           |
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
version, whether host verification failed, and the accepted user key's fingerprint
(`Server accepts key: <path> <type> SHA256:…`). The transcript carries no key size, so the
audit judges the user key by identity, not size: it compares the fingerprint with
`keys/ssh/<this host>.<purpose>.pub`, where `<purpose>` is the target's purpose column.

Columns and verdicts:

| Column              | PASS                                                                                                          | FAIL                                    | Other                                                   |
| ------------------- | ------------------------------------------------------------------------------------------------------------- | --------------------------------------- | ------------------------------------------------------- |
| `KEX`               | `mlkem768x25519-sha256` or `sntrup761x25519-sha512` (with or without `@openssh.com`)                          | any other                               | `-` when no `kex:` line                                 |
| `HOSTKEY`           | `rsa-sha2-512` or `rsa-sha2-256` negotiated and verified                                                      | `ssh-ed25519`, any `ecdsa-*`, `ssh-rsa`; `MISMATCH` when the host's key differs from the one held | `UNKNOWN` when this client does not hold the host's key |
| `USERKEY`           | accepted key's fingerprint equals this host's registry key for the target's purpose                           | any other accepted key (a legacy key included) | `NONE` when key exchange completed but no key was accepted: counts as FAIL |
| `REFUSES-CLASSICAL` | three more connections, with `-o KexAlgorithms=` `curve25519-sha256`, `ecdh-sha2-nistp256` and `diffie-hellman-group14-sha256`, each end in `no matching key exchange method found` | any of them gets past key exchange | unmeasured (timeout, refused, unreachable): exit 2      |

Exit codes: 0 when every requested check passes for every target; 1 when any requested check
fails or is `UNKNOWN` or `MISMATCH`; 2 when any target could not be measured (no `kex:` line:
refused, unreachable, timeout; or the refusal connection neither passed nor failed) or the
self-check failed. Unmeasured is never a pass. Which checks apply is a property of the target,
recorded in the target file (below). A full-list run stays red until phase 3c is done, so a
phase's done-check narrows the run: `--only <label>[,<label>…]` picks targets and `--check
kex,hostkey,userkey,refusal` picks columns. A selection that leaves no check to run (for
example `--check userkey` on a target whose line has no `userkey`) exits 2, never 0. `--targets <file>` chooses the list; `--tsv`
prints tab-separated output for recording. Output is one aligned row per target plus the
server version, and the client's own `ssh -V` on the first line.

Self-check: before any target, the parser is run on a bundled transcript of a classical
negotiation and must classify it `KEX FAIL` and `HOSTKEY FAIL`; otherwise exit 2. A parser
that reads nothing therefore cannot report a clean fleet.

Target list: `config/ssh-audit-targets`, lines of `<label> <name> <port> <user> <purpose>
<checks>`, `#` comments. `<purpose>` is `github` or `fleet`. `<checks>` is a comma
list of `kex`, `hostkey`, `userkey`, `refusal`, or the single word `refused`, meaning the
target must refuse TCP connections (exit 0 only on `Connection refused`, with the host
answering one ping; a timeout or no route is exit 2; the ping flags differ by platform, Linux
`ping -c 1 -W 2` and macOS `ping -c 1 -t 2`). Third-party servers (github.com)
omit `refusal`, since GitHub accepts a classical exchange (measured 2026-12-11); the Synologys
are `refused`; a target whose sshd is not built yet (cruncher before phase 2w) is commented
out. Git-ignored because the list differs per site and per client (the work LAN has its own),
not for secrecy: the network's names and addresses are already public in `.ssh/config`, this
spec and `known_hosts_fleet` (operator, 2026-12-11). `config/ssh-audit-targets.example` is
tracked. A host reached under several names (for example `bastion` on the LAN and
`home-secure.conecrazy.ca` through cloudflared) gets one target line per name, each run from a
client that uses that name. A site with a different network (the work LAN)
keeps its own local file.

Portability: bash 3.2 compatible (no associative arrays, no `${var,,}`), POSIX `sed`/`awk`, so
it runs on stock macOS including ratna. Never calls `sudo`.

### 2. Per-machine user keys: `./setup_env.sh -t ssh-keys`

First, an inventory: for every private key in `~/.ssh` (a file whose first line is
`-----BEGIN OPENSSH PRIVATE KEY-----` or another PEM private-key header) it prints the private
key's real type (from `ssh-keygen -y -P ''`, so it never prompts; a key that needs a passphrase
is reported and skipped), whether it opens without a passphrase, and whether the `.pub` beside it
matches, then `ssh-add -l` (keys the agent holds, forwarded ones included). It changes
nothing. Then it repairs any `.pub` that does not match its private key: the old `.pub` is
moved to `<name>.pub.bak-<UTC>` and rewritten with `ssh-keygen -y -f <name>`. Only public data
is written (N1 holds). This matters because with `IdentitiesOnly yes` ssh identifies a key file
by its `.pub` (measured: an ed25519 private key beside an RSA `.pub` is logged as `type 0`, RSA),
so on `claude` and the Studio `~/.ssh/home` would otherwise offer `id_rsa` twice and never the
ed25519 `F2Nay…` key it holds. Then, for each purpose in `github fleet`:

1. If `~/.ssh/<purpose>_rsa` exists, report it and skip it; never overwrite. Rotating again
   means deleting it by hand first.
2. `ssh-keygen -t rsa -b 4096 -N "" -f ~/.ssh/<purpose>_rsa -C "bruce@<host> <purpose> <YYYY-MM-DD>"`,
   where `<host>` is `hostname -s` with the `-1` wireless suffix removed.
3. Copy the `.pub` to `keys/ssh/<host>.<purpose>.pub` in the dotfiles checkout and print the
   commit command (it does not commit or push).
4. For `github`: if `gh` is authenticated with `admin:public_key`, run
   `gh ssh-key add ~/.ssh/github_rsa.pub --title "<host> <YYYY-MM-DD>"`; otherwise print the
   `gh auth login -s admin:public_key` command and the web-UI fallback.

The agent decides which key is used: ssh tries agent keys in the agent's order, not in
`IdentityFile` order, even with `IdentitiesOnly yes` (measured on `claude` with both `-i`
orders). keychain reuses a long-lived agent and only adds missing keys, so an agent that holds
the legacy keys keeps offering them first. So the keychain block in
`.config/.zshrc.d/5_general.zsh`, on every interactive shell, loads per purpose the
`<purpose>_rsa` file when it exists and the legacy file only when it does not, in one
`keychain --eval --ignore-missing` call, and then removes from the agent each legacy key whose
`<purpose>_rsa` exists, plus the retired `~/.ssh/gitlab` key, but only when `ssh-add -L` shows
that key loaded (`ssh-add -d <legacy>.pub` on an absent key prints `agent refused operation`
and exits 1, measured on 10.2p1, so it is never run blind). That is idempotent and silent,
needs no one-time step, and cannot run before the new block is live. The legacy pairs are
`github` (legacy `~/.ssh/github`) and `fleet` (legacy `~/.ssh/id_rsa`, the RSA-2048 key that
logs in to the bruce accounts; `~/.ssh/home`, the ed25519 `F2Nay…` key, is listed last in
`.ssh/config` once its `.pub` is repaired). On a Linux machine without `HAS_DEVTOOLS`, which loads
only `id_rsa` today, the block loads only the `fleet` purpose, so no machine gains a key it did
not hold. Claude Code sessions do not re-run keychain; they keep whatever
agent they started with, and their ssh falls back to the key files on disk, which have no
passphrase. The legacy files stay on disk and in `IdentityFile` until phase 5.

### 3. Key registry `keys/ssh/`

Tracked public keys, `<machine>.<purpose>.pub`, one key per file. During the transition it
also holds the shared keys in use today, all deleted in phase 5:
`legacy-shared.home.pub` (RSA-2048 `SHA256:1oxk…`, the `id_rsa` key),
`legacy-shared.fleet-ed25519.pub` (ed25519 `SHA256:F2Nay…`, the private `~/.ssh/home` on
`claude`; one key with two comments: `bruce@laptop.conecrazy.io` in workstation's
`authorized_keys` and `bruce@laptop.home.conecrazy.ca` in the ansible templates, same
fingerprint, measured) and `legacy-shared.github.pub`
(the ed25519 GitHub key). A test asserts every file parses with `ssh-keygen -l -f` and that no
file other than the `legacy-shared.*` ones is anything but RSA of at least 4096 bits.

### 4. `.ssh/config`

- The `Host gitlab.com` block is deleted.
- The `github.com`, `192.168.51.*`, `*.home.conecrazy.ca`, `*-home` and the
  claude/workstation `Match` blocks list the new `<purpose>_rsa` first (`fleet_rsa` for every
  block except github.com) and the working legacy file second (`~/.ssh/github` for github.com,
  `~/.ssh/id_rsa` for every other block), and, in the non-github blocks only, `~/.ssh/home`
  last, plus `IdentitiesOnly yes`, so the agent stops offering every key (today workstation is
  offered the GitHub key). `home` stays listed until phase 5 because terraform_ansible's root
  template authorises its key (`F2Nay…`) and not `id_rsa`; `-t ssh-keys` repairs its `.pub`
  first (section 2), without which it would offer `id_rsa` a second time. The comment above
  these blocks in `.ssh/config` ("IdentityFile lists id_rsa after home") is rewritten in the
  same change. The
  `*.amazonaws.com`, `3.*`, `13.*` and `18.*` blocks are left unchanged: the AWS inventory is
  inactive.
- A global `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*` goes in only after the
  phase-1 audit shows `KEX PASS` for every target from every client that has run it. It is a
  removal list, not an allow list, on purpose: OpenSSH rejects the whole config when an allow
  list names an algorithm it does not know (`Bad SSH2 KexAlgorithms`, rc 255, measured on
  10.2p1), and `mlkem768x25519-sha256` and the unsuffixed `sntrup761x25519-sha512` exist only
  from 9.9, so an allow list would stop every ssh, including the `git pull` that fixes it, on
  ratna (macOS 13) and possibly the work Macs. A removal list's unknown names are ignored
  (measured: rc 0, leaving `mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com`
  on 10.2p1), so each client keeps the hybrids it has and refuses classical ones. A removal
  list subtracts from the client's default set, and `sntrup761x25519-sha512@openssh.com` is in
  the default set only from OpenSSH 9.0, so a client below 9.0 would be left with no key
  exchange and fail every connection; V2's per-client `ssh -V` rules that out first. The
  laptop and work Macs run macOS 27.2.1 (client 10.5p1 on the Studio); ratna's macOS 13 is
  expected at 9.0 or later. The list fails open for a future classical algorithm outside these
  three families; the audit's `KEX` column flags any negotiated non-hybrid.
- Phase 5 removes the old `IdentityFile` lines.

### 5. `authorized_keys` on dotfiles-owned sshd machines

A new `setup_user` step, run only where sshd is already enabled (Linux: `systemctl
is-enabled ssh.service` or `systemctl is-enabled ssh.socket` succeeds, because Ubuntu 24.04
and later start sshd from the socket: on `claude` the service is `disabled` and the socket
`enabled`; macOS: `launchctl print system/com.openssh.sshd` succeeds). It never enables
sshd; cruncher's is enabled by its own explicit setup (section 7).

It renders `~/.ssh/authorized_keys` from `keys/ssh/*.fleet.pub` plus
`keys/ssh/legacy-shared.home.pub` and `keys/ssh/legacy-shared.fleet-ed25519.pub` while those
files exist. The registry is the only source: a
key added by hand is removed. A real file, mode 0600, not a symlink (sshd `StrictModes`).
Before writing it copies the current file to `~/.ssh/authorized_keys.bak-<UTC timestamp>`,
prints the keys added and removed (by fingerprint and comment), and refuses to write a set
with zero keys. An unchanged result writes nothing. Removing a key that is not in the registry
needs an explicit `--prune`: without it the step lists the keys it would remove, writes
nothing, and returns 2, which `setup_user` reports as a WARN and continues past, because a
hand-managed file may hold a key something depends on (workstation's current contents are
unmeasured).

Trust: whoever can push to dotfiles master can add a login key to these machines. That is the
trust `setup_env.sh` already has on them, since it runs as the operator there.

### 6. `./setup_env.sh -t ssh-harden [--stage keys|pin|users]`

Run deliberately, one machine at a time, with sudo.

- `--stage keys`: if `/etc/ssh/ssh_host_rsa_key` is missing or under 4096 bits, regenerate it
  with `ssh-keygen -t rsa -b 4096 -N "" -f /etc/ssh/ssh_host_rsa_key` (old pair moved aside to
  `.bak-<UTC>`), then reloads as in `--stage pin` so the running listener serves the new key.
  Nothing else changes; clients that hold an ed25519 or ECDSA key for the host still negotiate
  it. A client that holds only the host's old RSA key sees a changed key; the audit reports it
  as `MISMATCH`.
- `--stage pin`: refuses unless the RSA host key is at least 4096 bits. Writes
  `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf`:

  ```
  KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*
  HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256
  HostKey /etc/ssh/ssh_host_rsa_key
  ```

  It sets nothing about authentication methods (decision 11). It then runs `sshd -t` and `sshd -T`; if either fails, or `sshd -T` lists any `hostkey` other
  than `/etc/ssh/ssh_host_rsa_key`, it deletes the drop-in and exits 1 without reloading.
  `HostKey` accumulates across the main file and every drop-in (measured: two `HostKey` lines
  give two `hostkey` entries), so a `HostKey` line elsewhere must be found here, before the
  reload. Only then does it reload sshd on Linux (`systemctl try-reload-or-restart
  ssh.service`, which does nothing when the socket-activated service is not running; the next
  connection then reads the new config). macOS needs no
  reload: its sshd is launchd `inetd-compatible`, one process per connection reading the config
  fresh (measured on the Studio: `state = not running`), and `launchctl kickstart -k` is never
  used. The file is `10-` so it sorts first, because sshd keeps
  the first value of each single-valued keyword. The removal-list `KexAlgorithms` is valid on
  every sshd version here (measured with `sshd -T` on 10.2p1). It
  must not run before the machine's RSA host key is in `known_hosts_fleet` on master
  (section 8); it checks that by fingerprint and refuses otherwise.
- `--stage users` (phase 5, after the legacy keys are retired): adds
  `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256` to the drop-in, with the same `sshd -t`,
  `sshd -T` and reload rules. It is separate from `pin` because that line refuses every ed25519
  user key, including the legacy shared ones N4 keeps valid until phase 5.

### 7. cruncher

- **Windows** (`setup_windows.ps1 -setup`): install the OpenSSH Server capability and refuse
  to continue unless `sshd.exe -V` reports 9.0 or later (Windows 11 24H2 ships 9.5p1; earlier
  builds ship 8.1p1, which knows neither `sntrup761` nor the removal list's result set); set
  `Port 2222`, an RSA-4096 host key only, the same algorithm lines as section 6;
  `administrators_authorized_keys` rendered from the registry with the ACL that file
  requires (SYSTEM and Administrators only); a firewall rule allowing TCP 2222 from
  192.168.51.0/24 only; service start type Automatic.
- **WSL2**: `.wslconfig` gets `networkingMode=mirrored` and a raised `vmIdleTimeout`; a
  Hyper-V firewall rule allows TCP 22 inbound from 192.168.51.0/24 only; a scheduled task at
  boot starts the distribution; inside WSL, systemd enables `ssh.socket` (the 24.04+
  default), and sections 5 and 6 apply as on any Linux machine.
- Both cruncher listeners set `PasswordAuthentication no` and `KbdInteractiveAuthentication no`
  (Windows in its `sshd_config`, WSL in a `20-dotfiles-cruncher.conf` drop-in): they are new
  endpoints this programme creates, not the bastion path of decision 11.
- First run is at the console. After it the audit must reach `cruncher` on 22 and
  `cruncher-win` on 2222. Windows OpenSSH's version is unmeasured; the audit records it.
  No client holds either cruncher host key, so first trust is read at the console: the
  operator runs `ssh-keygen -lf` on each RSA host key (Windows
  `C:\ProgramData\ssh\ssh_host_rsa_key.pub`, WSL `/etc/ssh/ssh_host_rsa_key.pub`), and each
  must equal the fingerprint of `ssh-keyscan -t rsa -p <port> cruncher | ssh-keygen -lf -`
  before its line enters
  `known_hosts_fleet`.

### 8. Host-key changeover and `known_hosts_fleet`

For each sshd machine M, with the audit between steps:

1. M gets an RSA-4096 host key (`-t ssh-harden --stage keys`, or terraform_ansible, or the
   appliance UI), served by the running sshd. Clients that hold a non-RSA key for M notice
   nothing; one that holds only M's old RSA key gets `MISMATCH` until step 3.
2. From a client whose `known_hosts` already trusts M (workstation for infrastructure hosts,
   the Studio for TrueNAS):
   `ssh -o HostKeyAlgorithms=ssh-ed25519 M cat /etc/ssh/ssh_host_rsa_key.pub`; that line,
   keyed by every name and every IP any client uses for M (ansible reaches bind-master and
   bind-slave by IP, 192.168.51.40 and .41), goes into the tracked `.ssh/known_hosts_fleet`
   (which replaces `.ssh/known_hosts_home`) in plain text, one line per host listing its names
   and IPs (operator, 2026-12-11: plain names, because hashing hides nothing in a public repo
   whose `.ssh/config` already names the network, and a hashed /24 falls to `ssh-keygen -F` in
   0.9 s, while a hashed file stops review seeing a key filed under the wrong name). The names
   are derived, not remembered: every `Host`, `HostName` and `HostKeyAlias` literal in
   `.ssh/config` that resolves to M, plus M's name and address in the terraform_ansible
   inventory; for `bastion` that includes `home-secure.conecrazy.ca`, the cloudflared route.
   The key must also equal the
   key the running sshd presents, `ssh-keyscan -t rsa -p <port> M`, before the line is
   committed: the file on disk and the wire can differ until a reload. Where the appliance's shell cannot print the key,
   the operator reads the RSA fingerprint in its UI and it must equal `ssh-keyscan -t rsa`
   before the line is committed. GitHub's RSA host key must match both
   `api.github.com/meta` (`ssh_keys`) and the RSA key OpenSSH learns over the current
   ed25519-verified connection with `ssh -o UpdateHostKeys=yes -o UserKnownHostsFile=<temporary
   copy of ~/.ssh/known_hosts> -T git@github.com`, where the server proves possession of the key
   (`hostkeys-00`); GitHub has no shell to read a file from.
3. Two commits, in this order, because `.ssh/config` takes effect on `git pull` while the
   `known_hosts_fleet` link takes effect only when `setup_user` runs. First (PR5a):
   `setup_dotfile_symlinks` links `.ssh/known_hosts_fleet` into `~/.ssh` on every client,
   Linux included (today `known_hosts_home` is linked only by the macOS arm of
   `lib/repo_sessions.sh`, so workstation, the ansible controller, would never see it).
   `.ssh/config` sets `UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts_fleet` for
   all hosts, on every platform, in that order (the Darwin-only `UserKnownHostsFile` tests in
   `tests/scripts/ssh_routing.bats` are rewritten deliberately): ssh writes newly accepted keys (ansible's `accept-new`) to the
   first file, so the tracked file is never written. The option replaces the default list,
   so both files are named. Overriding it also turns off OpenSSH's default `UpdateHostKeys`
   (ssh_config(5)); that is intended, because `known_hosts_fleet` is the authoritative source
   of RSA host keys and no client learns one any other way. dotfiles owns this setting; the
   ansible controller picks it up from `~/.ssh/config`, because ansible's `ssh_args` override
   only the options they name (agreed with terraform_ansible 2026-12-11). Then it pins
   `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` for M only in the second commit (PR5b), after
   every client has run `setup_user` and shown `test -r ~/.ssh/known_hosts_fleet` (V9); until
   then the two-file list is harmless because ssh skips a missing file. `bin/home-lan-probe`
   switches to `ssh-keyscan -t rsa` and the RSA fingerprints in PR5b. OpenSSH's own
   `UpdateHostKeys` would also teach an already-connected client M's RSA key over a verified
   session, but not a client that has never connected (new machines, the work Macs) and not in a
   form anyone reviews; the tracked file is the single reviewed source, and `UpdateHostKeys`
   stays at its overridden default, off.
4. Before M stops offering ed25519, the audit `--only M --check hostkey` shows `HOSTKEY PASS`
   from every client of M that can reach it now; a client that has not pulled step 3 holds no
   RSA key for M and would be locked out. Then M stops offering ed25519 (`-t ssh-harden
   --stage pin`, terraform_ansible, or the UI).
5. M's ed25519 lines leave `known_hosts_fleet`. A global client `HostKeyAlgorithms` pin goes in
   once every target passes.

Rollback: steps 1 to 3 only add and are reverted by reverting their commit. Step 4 is reverted
by deleting the drop-in and reloading on Linux (nothing to reload on macOS); `ssh-harden` keeps
the operator's current session alive (reload, not restart), and the audit runs from a second
client before that session is closed.

### 9. Rollout order and per-machine checklist

1. PR1 (audit) merges; baseline from claude, workstation, studio, laptop.
2. On each reachable machine: pull, `-t ssh-keys` (inventory printed, keys made, GitHub key
   added); collect every machine's `.pub` files in one registry PR rather than one per machine.
3. PR2 (`.ssh/config` identities, keychain list, removal-list KEX pin) merges after V2 on
   every client reachable from here, ratna included.
4. Each machine pulls; audit `USERKEY PASS` for github.com.
5. PR5a merges; every client pulls and runs `setup_user`; V9 on each. Then PR5b merges.
6. Per dotfiles-owned sshd machine: `setup_user` renders `authorized_keys` (review the
   removal list, re-run with `--prune` when it is right), then audit `USERKEY PASS` for that
   machine from each client that logs into it, then section 8 for host keys.
7. Each work Mac, at its first in-person pull after PR2: record `ssh -V` and run
   `ssh -G -F ~/git-repos/personal/dotfiles/.ssh/config github.com` before relying on it; then
   steps 2, 4 and 5 there, auditing from another work Mac with the work-site target file.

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
- The keychain block (R27) in `tests/zshrc.d/unit.bats` against a throwaway `ssh-agent` and
  fixture keys: loads `<purpose>_rsa` when present and the legacy file otherwise, removes a
  loaded legacy key, prints nothing and changes nothing on a second shell, and leaves a
  non-devtools Linux profile with only the `fleet` purpose.
- R36: `setup_dotfile_symlinks` links `known_hosts_fleet` with the platform forced to Linux
  and to macOS.
- R26: every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` for a pinned host
  is found by `ssh-keygen -F <name> -f .ssh/known_hosts_fleet`, and the key it returns is that
  host's.
- `.ssh/config` resolution (R13, R14, R22 to R26) with `ssh -G -F`, in the pattern of
  `tests/scripts/ssh_routing.bats`, on both platforms' branches.
- `-t ssh-keys` repairs a mismatched `.pub` (backup made, new `.pub` matches the private key) and
  leaves a matching one untouched.
- R20, R21 and R33 in Pester, under the repo's PowerShell test harness.

## Requirements

- **R1.** `[PR1]` `bin/ssh-crypto-audit` exists and, per target, prints the negotiated key exchange, the negotiated host-key algorithm, the accepted user key type and the server version.
- **R2.** `[PR1]` The audit's ssh invocation passes `-o BatchMode=yes`, `-o StrictHostKeyChecking=yes` and `-o UpdateHostKeys=no`, and the audit never writes to any `known_hosts` file.
- **R3.** `[PR1]` The audit classifies `KEX` PASS only for `mlkem768x25519-sha256` or `sntrup761x25519-sha512` (with or without the `@openssh.com` suffix), and FAIL for any other negotiated key exchange.
- **R4.** `[PR1]` The audit classifies `HOSTKEY` PASS only for a verified `rsa-sha2-512` or `rsa-sha2-256` host key, FAIL for `ssh-ed25519`, any `ecdsa-*` or `ssh-rsa`, `MISMATCH` when the presented key differs from the one the client holds, and `UNKNOWN` when the client holds no key for the host.
- **R5.** `[PR1]` The audit's `REFUSES-CLASSICAL` check makes three connections, with `-o KexAlgorithms=curve25519-sha256`, `-o KexAlgorithms=ecdh-sha2-nistp256` and `-o KexAlgorithms=diffie-hellman-group14-sha256`; it is PASS only when all three fail with `no matching key exchange method found`, FAIL when any gets past key exchange, and unmeasured (exit 2) otherwise.
- **R6.** `[PR1]` The audit exits 0 when every requested check passes, 1 when any requested check is FAIL, `MISMATCH` or `UNKNOWN`, and 2 when any target produced no `kex:` line, a refusal check was unmeasured, or the self-check failed.
- **R7.** `[PR1]` Before measuring any target, the audit classifies a bundled classical transcript and exits 2 unless the result is `KEX FAIL` and `HOSTKEY FAIL`.
- **R8.** `[PR1]` `config/ssh-audit-targets` is git-ignored, `config/ssh-audit-targets.example` is tracked, and each target line names its purpose (`github` or `fleet`) and its checks (a comma list of `kex`, `hostkey`, `userkey`, `refusal`, or the word `refused`).
- **R9.** `[PR1]` The audit runs under bash 3.2: it uses no associative arrays and no `${var,,}` or `${var^^}` expansion.
- **R10.** `[PR2]` `./setup_env.sh -t ssh-keys` creates `~/.ssh/github_rsa` and `~/.ssh/fleet_rsa` as RSA 4096-bit keys with an empty passphrase and comment `bruce@<host> <purpose> <YYYY-MM-DD>`, skips without modifying any that already exists, creates no `gitlab` key, and does not change the agent.
- **R11.** `[PR2]` `-t ssh-keys` copies each new public key to `keys/ssh/<host>.<purpose>.pub`, where `<host>` is `hostname -s` without a trailing `-1`, and does not commit or push.
- **R12.** `[PR2]` A test fails if any `keys/ssh/*.pub` other than `legacy-shared.home.pub`, `legacy-shared.fleet-ed25519.pub` and `legacy-shared.github.pub` is not an RSA key of at least 4096 bits.
- **R13.** `[PR2]` `.ssh/config` has no `Host gitlab.com` block; its `github.com`, `192.168.51.*`, `*.home.conecrazy.ca`, `*-home` and claude/workstation `Match` blocks set `IdentitiesOnly yes` and list `github_rsa` then `~/.ssh/github` (github.com), or `fleet_rsa` then `~/.ssh/id_rsa` then `~/.ssh/home` (every other listed block), in that order; the `*.amazonaws.com`, `3.*`, `13.*` and `18.*` blocks are unchanged.
- **R14.** `[PR2]` `.ssh/config` sets `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*` for all hosts, and no `KexAlgorithms` line in `.ssh/config` is an allow list.
- **R15.** `[PR3]` The `authorized_keys` step renders `~/.ssh/authorized_keys` only from the registry files named in R31, as a regular file with mode 0600, and runs only where sshd is already enabled.
- **R16.** `[PR3]` The `authorized_keys` step copies the existing file to `authorized_keys.bak-<UTC timestamp>` before writing, prints added and removed keys by fingerprint, refuses to write zero keys, writes nothing when the result is unchanged, and, without `--prune`, writes nothing and returns 2 (reported by `setup_user` as a WARN) when the result would remove any existing key.
- **R17.** `[PR3]` `-t ssh-harden --stage pin` writes `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf` with exactly the three lines `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*`, `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` and `HostKey /etc/ssh/ssh_host_rsa_key`.
- **R18.** `[PR3]` `--stage pin` refuses when `/etc/ssh/ssh_host_rsa_key` is under 4096 bits, or when `ssh-keygen -F <name> -f .ssh/known_hosts_fleet` on `origin/master` does not return that key for every name `.ssh/config` and the inventory use for the machine; and when `sshd -t` or `sshd -T` fails, or `sshd -T` lists any `hostkey` other than `/etc/ssh/ssh_host_rsa_key`, it deletes the drop-in and does not reload sshd; the reload happens only after both checks pass.
- **R19.** `[PR3]` `--stage keys` creates a 4096-bit RSA host key when none exists, or replaces one under 4096 bits, moving the old pair to `.bak-<UTC timestamp>`; then it reloads sshd as in R35 and changes nothing else.
- **R20.** `[PR4]` `setup_windows.ps1 -setup` configures Windows OpenSSH Server on port 2222 with only an RSA-4096 host key, the `KexAlgorithms` and `HostKeyAlgorithms` lines of R17, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, an `administrators_authorized_keys` rendered from the registry, and a firewall rule allowing TCP 2222 from 192.168.51.0/24 only, and checks the config with `sshd -t` before starting the service.
- **R21.** `[PR4]` cruncher's WSL setup writes `networkingMode=mirrored` to `.wslconfig`, adds a Hyper-V firewall rule allowing TCP 22 from 192.168.51.0/24 only, registers a boot task that starts the distribution, and writes `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf` with `PasswordAuthentication no` and `KbdInteractiveAuthentication no`.
- **R22.** `[PR5a]` `.ssh/known_hosts_fleet` replaces `.ssh/known_hosts_home`, and no tracked file other than dated specs and plans names `known_hosts_home` (`.ssh/config`'s `UserKnownHostsFile` lines and `lib/repo_sessions.sh` included).
- **R23.** `[PR5b]` `bin/home-lan-probe` scans with `ssh-keyscan -t rsa`, and the fingerprints in `.ssh/config`'s `home-lan-probe` `Match` lines are the RSA host keys of claude and workstation.
- **R24.** `[PR5b]` `.ssh/config` pins `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` for a host only when that host's RSA key is in `known_hosts_fleet`.
- **R25.** `[PR5a]` Every `UserKnownHostsFile` setting in `.ssh/config` is `~/.ssh/known_hosts ~/.ssh/known_hosts_fleet`, the personal file first, and one applies to all hosts.
- **R26.** `[PR5a]` `known_hosts_fleet` is plain text, one line per host listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address (192.168.51.40 and 192.168.51.41 for bind-master and bind-slave, `home-secure.conecrazy.ca` for bastion), and a test fails when any such literal for a pinned host is not found by `ssh-keygen -F`.
- **R27.** `[PR2]` On every interactive shell, the keychain block in `.config/.zshrc.d/5_general.zsh` makes one `keychain --eval --ignore-missing` call that loads, per purpose, `github_rsa` or else `~/.ssh/github`, and `fleet_rsa` or else `~/.ssh/id_rsa` (only the `fleet` purpose on a Linux machine without `HAS_DEVTOOLS`), loads no `gitlab` or `home` key, and then runs `ssh-add -d` only on a legacy key (`~/.ssh/github` when `github_rsa` exists, `~/.ssh/id_rsa` when `fleet_rsa` exists, and `~/.ssh/gitlab`) whose public key `ssh-add -L` lists, printing nothing when there is nothing to remove.
- **R28.** `[PR2]` `-t ssh-keys` prints, before generating anything, each `~/.ssh` private key's real type, whether it opens with an empty passphrase, whether its `.pub` matches it, and the output of `ssh-add -l`; then, for each `.pub` that does not match, it moves the old one to `.pub.bak-<UTC timestamp>` and writes `ssh-keygen -y` of the private key in its place, and writes no other file during the inventory.
- **R29.** `[PR1]` The audit's `USERKEY` is PASS only when the accepted key's fingerprint equals that of `keys/ssh/<host>.<purpose>.pub` for the running host and the target's purpose; it is FAIL for any other accepted key, FAIL when that registry file is missing or unreadable, and `NONE` (counted as FAIL) when key exchange completed but no key was accepted.
- **R30.** `[PR1]` For a target whose checks are `refused`, the audit exits 0 for it only when the connection fails with `Connection refused` and the host answers one ping (`ping -c 1 -W 2` on Linux, `ping -c 1 -t 2` on macOS); a timeout or unreachable host is exit 2.
- **R31.** `[PR3]` The `authorized_keys` step runs on Linux when `systemctl is-enabled ssh.service` or `systemctl is-enabled ssh.socket` succeeds, renders `keys/ssh/*.fleet.pub` plus every `keys/ssh/legacy-shared.home.pub` and `keys/ssh/legacy-shared.fleet-ed25519.pub` that exists, and the registry holds `legacy-shared.fleet-ed25519.pub` until phase 5.
- **R32.** `[PR3]` `--stage pin` does not write `PubkeyAcceptedAlgorithms`; only `--stage users` adds `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256`, and on macOS no `ssh-harden` stage runs `launchctl kickstart`.
- **R33.** `[PR4]` `setup_windows.ps1 -setup` refuses to configure Windows OpenSSH Server unless `sshd.exe -V` reports version 9.0 or later.
- **R34.** `[PR1]` `--only <label>[,<label>…]` limits the audit to the named target lines; the audit exits 2 when a named label is not in the target file or when the selected targets and `--check` columns leave no check to run.
- **R35.** `[PR3]` Every `ssh-harden` reload on Linux is `systemctl try-reload-or-restart ssh.service`, and no `ssh-harden` stage writes `PasswordAuthentication` or `KbdInteractiveAuthentication` on workstation or claude.
- **R36.** `[PR5a]` `setup_dotfile_symlinks` links `.ssh/known_hosts_fleet` into `~/.ssh` on Linux and macOS, and `.ssh/config` sets `UserKnownHostsFile ~/.ssh/known_hosts ~/.ssh/known_hosts_fleet` outside any Darwin-only `Match` block.
- **V1.** Baseline: the audit runs from claude, workstation, studio and the laptop over the full target list; each output is pasted in PR1's body.
- **V2.** Before R14 merges, on every client reachable from here (claude, workstation, studio, laptop, ratna): `ssh -V` is recorded and is 9.0 or later, `ssh -G -F <candidate .ssh/config> github.com` exits 0, and the audit shows `KEX PASS` for every target from that client. Each work Mac repeats the `ssh -V` and `ssh -G` checks in person at its first pull after the merge.
- **V3.** After `-t ssh-keys` on a machine and the key's registration, the audit shows `USERKEY PASS` for github.com from that machine.
- **V4.** After `--stage pin` on each dotfiles-owned sshd machine, the audit from a second client shows `HOSTKEY PASS` and `REFUSES-CLASSICAL PASS`, and `sshd -T` lists exactly one `hostkey`.
- **V5.** pfSense's and TrueNAS's RSA host keys in `known_hosts_fleet` were fetched over a session the Studio verified, or their fingerprints read in the appliance UI equal `ssh-keyscan -t rsa`.
- **V6.** synology-1 and synology-2 answer ping and refuse TCP 22 with `Connection refused`. Met 2026-12-11.
- **V7.** After phase 5, `gh api users/<login>/keys` returns a non-empty list containing no `ssh-ed25519` key, and `keys/ssh/` holds no `legacy-shared` file.
- **V8.** After the render on each dotfiles-owned sshd machine, `ssh-keygen -lf ~/.ssh/authorized_keys` there lists the `fleet` fingerprint of every machine in the registry, and the audit shows `USERKEY PASS` for that machine from each client that logs into it.
- **V9.** On every client after PR5a and `setup_user`, before PR5b merges: `test -r ~/.ssh/known_hosts_fleet` succeeds and `ssh -G <an infrastructure host>` lists both `~/.ssh/known_hosts` and `~/.ssh/known_hosts_fleet` under `userknownhostsfile`.
- **V10.** Before `--stage pin` (or terraform_ansible's equivalent) on each host M, the audit `--only <every target line for M> --check hostkey` shows `HOSTKEY PASS` from every client of M reachable at that time, including `home-secure.conecrazy.ca` from a Mac for bastion.
- **V11.** After PR2 on claude and the Studio, `ssh-keygen -lf ~/.ssh/home.pub` shows `SHA256:F2Nay…` (ED25519), and from workstation a login to one host that authorises only `F2Nay…` still succeeds.
- **N1.** No private key is copied between machines, committed, or sent anywhere.
- **N2.** No change disables or loosens host key checking (`StrictHostKeyChecking no`, `accept-new` added, `UserKnownHostsFile /dev/null`).
- **N3.** No server stops offering its ed25519 host key before its RSA host key is in `known_hosts_fleet` on master.
- **N4.** The legacy shared keys are not revoked on GitHub or removed from any `authorized_keys` before phase 5.
- **N5.** No ECDSA key of any size and no ed25519 key is generated.
- **N6.** dotfiles does not configure sshd on any terraform_ansible-owned host.
- **N7.** Nothing enables sshd on a machine where it is disabled, except cruncher's setup in R20 and R21.
- **N8.** No change in this programme disables password login on workstation or claude: `bastion` reaches workstation by password only, by design.

## Multi-Lens Review

Reviewed at commit: `c3529d2a` (Step 7 self-review commit, before Step 8 dispatch). Revisions
for terraform_ansible's three `known_hosts_fleet` points landed at `c3fa9774` while the lenses ran.

### Goal-Fit

Finding: (1) The published ed25519 GitHub key is the most exposed asset and stays valid until
phase 5; with the registry it also gates login to every dotfiles-owned machine. Suggested
revoking it once the reachable machines are rotated. (2) The baseline's key inventory was wrong:
`~/.ssh/home` on `claude` is an ed25519 private key beside an RSA `.pub`, and no key has a
passphrase (confirmed by the orchestrator). (3) Harvest-now-decrypt-later is nearly solved
already; the client KEX pin is the remaining step. (4) `REFUSES-CLASSICAL` had no third state and
`HOSTKEY` no mismatch verdict.
Assumption: that the disclosed weakness does not reach RSA. Checked: no primary source names
RSA; the NSA inventory list does not name it; OpenSSH 10.6 offers `ssh-mldsa44-ed25519` as the
post-quantum alternative, not yet on any endpoint.
Disposition: (1) Accepted, reason: operator kept the key until the work Macs are visited
(2026-12-11, re-asked with the registry point). (2) and (4) Addressed (baseline corrected, R28
inventory, R4/R5/R6 verdicts). (3) no action. Assumption: Addressed (problem statement, decision 2,
ML-DSA backlog row).

### Ergonomics

Finding: (1) R14's allow-list `KexAlgorithms` makes ssh exit 255 on any client older than 9.9
(ratna, possibly the work Macs), including the `git pull` that would fix it; V2 cannot see it.
(2) keychain's hardcoded key list never loads the new keys. (3) R13 did not say what to do with
the `id_rsa`-only blocks. (4) `--prune` absence failed `setup_user` on every run. (5) Many
manual steps per machine. V6 and V7 could pass on empty output.
Assumption: every client reading the shared config runs OpenSSH 9.9 or later; refuted for ratna
(macOS 13) by construction, unknown for the work Macs.
Disposition: Addressed (operator approved as fixed, 2026-12-11): R14/R17 removal list, V2 parse check and
`ssh -V`; R27 keychain; R13 scoped; R16 WARN rc 2; section 9 checklist; V6 refused plus ping,
V7 non-empty.

### Risk

Finding: (1) Same as Ergonomics (1), plus the same root cause on ratna's and cruncher's sshd.
(2) `HostKey` accumulates across drop-ins, and the exactly-one-hostkey check ran after the reload.
V2 and V6 pass on nothing.
Assumption: same as Ergonomics.
Disposition: Addressed (operator approved as fixed, 2026-12-11): removal list on servers too (R17, R20 adds
`sshd -t`); R18 runs `sshd -T` before the reload.

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

### Round 2

Reviewed at commit: `bd045140`. All three lenses, full re-read.

Goal-Fit — Finding: (1) ssh tries agent keys in agent order, not `IdentityFile` order, and
keychain keeps the legacy keys loaded, so rotation would not take effect while every check
stayed green; `USERKEY` could not read key size from the transcript. (2) The sshd gate missed
`claude` (socket-activated). (3) macOS sshd is per-connection; `launchctl kickstart -k` is wrong.
(4) Accept existing RSA-3072 host keys. (5) The version floor is 9.0, not 8.5.
Assumption: the work Macs run OpenSSH 9.0 or later; settled by the operator (macOS 27.2.1).
Disposition: (1), (2), (3), (5) Addressed (operator approved as fixed, 2026-12-11) (R29 identity `USERKEY`, R27 keychain per
purpose, R10 `ssh-add -D`, R31 socket gate, R32 no kickstart, section 4 floor). (4) Accepted,
reason: operator keeps RSA-4096 host keys everywhere (2026-12-11).

Ergonomics — Finding: (1) V2 as a merge gate for the work Macs protects nothing until they pull.
(2) The default audit could never exit 0 (GitHub accepts classical exchange; Synologys refuse).
(3) `USERKEY` size unreadable. (4) keychain warnings for missing keys. (5) gitlab keys are friction.
Assumption: work Macs at OpenSSH 8.5 or later; settled (macOS 27.2.1).
Disposition: Addressed (operator approved as fixed, 2026-12-11) (V2 split into a merge gate and an in-person first-pull check;
per-target checks R8 and `refused` R30; R29; `--ignore-missing` R27; GitLab dropped entirely,
operator 2026-12-11: unused for years, no code there).

Risk — Finding: (1) Same socket-activation gap; no V checked `authorized_keys` content.
(2) workstation authorises a second shared key (ed25519 `F2Nay…`) missing from the registry,
and `PubkeyAcceptedAlgorithms rsa-*` in `--stage pin` would refuse it before phase 5 (N4).
(3) Windows OpenSSH 8.1 lacks the keywords. (4) `REFUSES-CLASSICAL` probed one algorithm.
Assumption: cruncher's Windows OpenSSH is 9.0 or later; unmeasured, guarded by R33.
Disposition: Addressed (operator approved as fixed, 2026-12-11) (R31 and V8; `legacy-shared.fleet-ed25519.pub`, R32 `--stage
users`; R33; R5 three probes).

### Round 3

Reviewed at commit: `1318b596`. All three lenses, full re-read.

Goal-Fit — Finding: worth building. (1) R12 contradicted R31 (the ed25519 legacy fleet key).
(2) The one-time `ssh-add -D` ran before the new keychain block was live. (3) "One command is
every phase's done-check" overclaimed; the phase table put 2s's host-key checks before 3c.
(4) Ping flags differ by platform; `systemctl reload` on an inactive socket-activated service.
Assumption: the weakness does not reach RSA; unsettled, the ML-DSA backlog row is the exit.
Disposition: Addressed (operator approved as fixed, 2026-12-11) (R12 names all three legacy files; R27 removes legacy keys from
the agent on every shell, R10 no longer touches the agent; `--only` R34, phase table reordered;
R30 ping flags, R35 `try-reload-or-restart`). Assumption: Accepted, reason: no primary source
names RSA, and every endpoint accepts it today.

Ergonomics — Finding: (1) `IdentitiesOnly yes` with `~/.ssh/home` as the legacy file would lock
`claude-home` and `claude.home.conecrazy.ca` until the render (measured). (2) Same `-D` timing.
(3) Claude Code sessions keep their agent until a new shell. (4) Same R12. (5) Exit code red until
3c. (6) `USERKEY` with a missing registry file unspecified.
Assumption: which name the laptop and Studio use for `claude`; moot after (1)'s fix.
Disposition: Addressed (operator approved as fixed, 2026-12-11) (R13 legacy file `id_rsa`, never `home`; R27; section 2 note on
sessions; R12; R34; R29 missing file is FAIL).

Risk — Finding: (1) The pin's `PasswordAuthentication no` would cut the off-network route: 16
password logins on workstation from `bastion` in 60 days. (2) Same `-D` timing. (3) `~/.ssh/home`
cannot sign (its `.pub` is the RSA key), reproduced against a throwaway sshd. (4) Same R12, with
`--prune` then removing `F2Nay…` against N4. (5) cruncher first host-key trust unspecified.
Assumption: the off-network route can use a key before the pin; refuted by the operator: it is
password-only by design.
Disposition: (1) Addressed per operator (2026-12-11): bastion reaches workstation only by password
so a compromise of bastion leaks no key; decision 11, N8, R17 three lines, R35. (2)–(5) proposed
Addressed (R27, R13, R12, section 7 console fingerprint).


### Round 4

Reviewed at commit: `94b6b3c6`. Risk lens only, scoped to the round-3 diff
(`1318b596..94b6b3c6`); round 3's fixes removed surface (auth lines, the one-time agent clear),
so a full round was not repeated.

Risk — Finding: (1) Dropping every auth line also left cruncher's two new listeners accepting
passwords, which decision 11 never argued for. (2) `ssh-add -d` on an absent key exits 1 with
`agent refused operation`; "ignoring not found" matched nothing. (3) `--only` plus `--check` could
select zero checks and exit 0. (4) The retired gitlab key stays in the agent. (5) `~/.ssh/home`
may be intact on the laptop and is what the ansible root template authorises. (6) cruncher's
fingerprint check compared a fingerprint with a key line. Findings 2, 3 and 6 are apparatus.
Assumption: no client depends on `~/.ssh/home`; unmeasured on the laptop, made moot by listing it
last.
Disposition: Addressed (operator approved as fixed, 2026-12-11) (R20/R21 key-only cruncher, decision 11 and R35 scoped; R27
`ssh-add -L` check and gitlab removal; R34 zero-check exit 2; R13 `home` last; section 7
`| ssh-keygen -lf -`). Stopping Step 8 here: the round-4 findings sit mostly in the apparatus,
and the round-3 and round-4 corrections removed or narrowed mechanism rather than adding it.

## External Review

### Round 1 (reviewed at `a58d2a0a`)

Report: [round1.md](2026-12-11-pq-ssh-dotfiles-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | Section 8 step 3 and R36: `setup_dotfile_symlinks` links `known_hosts_fleet` on Linux and macOS; `UserKnownHostsFile` set outside Darwin-only blocks; `ssh_routing.bats` Darwin-only tests rewritten deliberately; V9 on workstation. | not accepted (R2) |  approved as fixed (2026-12-11) |
| F1.2 | Fixed | Section 2 and R28: `-t ssh-keys` repairs a mismatched `.pub` from its private key (backup first, public data only); V11 checks `home.pub` is `F2Nay…` and a `F2Nay…`-only login from workstation. | accepted (R2) |  approved as fixed (2026-12-11) |
| F1.3 | Fixed | Section 8 step 4 and V10: `--only M --check hostkey` PASS from every reachable client of M before the pin. | accepted (R2) |  approved as fixed (2026-12-11) |
| F1.4 | Fixed | Section 8 step 2: the recorded key must equal `ssh-keyscan -t rsa -p <port> M`; R19 `--stage keys` reloads after regenerating. | accepted (R2) |  approved as fixed (2026-12-11) |
| F1.5 | Fixed | Testing: keychain block (R27) against a throwaway agent, `.ssh/config` resolution with `ssh -G -F`, `.pub` repair, Pester for R20/R21/R33. | accepted (R2) |  approved as fixed (2026-12-11) |
| F1.6 | Fixed | Section 4 stray fragment removed; section 3 records one key, two comments, same fingerprint; the `.ssh/config` comment is rewritten with PR2. | accepted (R2) |  approved as fixed (2026-12-11) |
| F1.7 | Fixed | R26 and section 8 step 2: `known_hosts_fleet` lines are hashed (`ssh-keygen -H`), so neither tracked file lists the network; the target list keeps the same reason. | not accepted (R2) |  approved as fixed (2026-12-11) |
| F1.8 | Fixed | Section 2 and R27: a Linux machine without `HAS_DEVTOOLS` loads only the `fleet` purpose, as today it loads only `id_rsa`. | accepted (R2) |  approved as fixed (2026-12-11) |
| F1.9 | Fixed | Section 8 step 1 and section 6: a client holding only M's old RSA key sees `MISMATCH` after `--stage keys`. | accepted (R2) |  approved as fixed (2026-12-11) |


### Round 2 (reviewed at `38d3420c`)

Report: [round2.md](2026-12-11-pq-ssh-dotfiles-design.external-review/round2.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F2.1 | Fixed | PR5 split: PR5a (link, `UserKnownHostsFile`, R22/R25/R26/R36), then V9 `test -r` on every client after `setup_user`, then PR5b (R23/R24 pins); section 8 step 3 and section 9 step 5. | unjudged |  approved as fixed (2026-12-11) |
| F2.2 | Fixed | Section 8 step 2 and R26: names derived from every `Host`/`HostName`/`HostKeyAlias` literal plus the inventory, `home-secure.conecrazy.ca` for bastion; a test checks each literal; audit target lines per name; V10 covers `home-secure.conecrazy.ca` from a Mac. | unjudged |  approved as fixed (2026-12-11) |
| F2.3 | Fixed | Operator decision 2026-12-11: plain names. R26 plain text; R18 checks `ssh-keygen -F` per name returns the key; target list stays git-ignored for per-site reasons, rationale rewritten. | unjudged |  approved as fixed (2026-12-11) |
| F2.4 | Fixed | Section 8 step 2: GitHub's RSA key learned with `UpdateHostKeys=yes` into a temporary `UserKnownHostsFile` copy over the ed25519-verified session, and compared with `api.github.com/meta`. | unjudged |  approved as fixed (2026-12-11) |
| F2.5 | Fixed | Section 8 step 3 records why the tracked file stays (never-connected clients, work Macs, single reviewed source) and that `UpdateHostKeys` stays off. | unjudged |  approved as fixed (2026-12-11) |
| F2.6 | Fixed | Section 2: inventory selects private-key files by header and runs `ssh-keygen -y -P ''`; a passphrase key is reported and skipped. | unjudged |  approved as fixed (2026-12-11) |
| F2.7 | Fixed | R19 covers creating a missing RSA host key. | unjudged |  approved as fixed (2026-12-11) |
| F2.8 | Fixed | Testing: R36 link test with the platform forced to Linux and macOS. | unjudged |  approved as fixed (2026-12-11) |

Stopped: reviewer recommended stopping in round 2

## Amendments

- N5 -> No ECDSA key of any size and no ed25519 key is generated as a user or host key on any machine; throwaway keys created inside a test's or a fixture capture's temporary directory and deleted with it are exempt. — plan-time non-goal check (PR1): fixture capture and tests need disposable ed25519 keys to produce classical transcripts, as tests/scripts/home_lan_probe.bats already does; the non-goal is about keys that authenticate anything
- R2 -> The audit's ssh invocation passes `-E <temporary log>`, `-o BatchMode=yes`, `-o StrictHostKeyChecking=yes` and `-o UpdateHostKeys=no`, parses the `-E` log rather than stderr, and never writes to any `known_hosts` file. — Phase 2 review (PR1 Task 1): a login banner and an implicit ProxyJump child both write to stderr, so stderr parsing let a server or jump host forge a verdict; the `-E` log holds only the client's own debug lines (measured 2026-12-11, OpenSSH 10.2p1, loopback sshd with a spoofing Banner)
- R4 -> The audit classifies `HOSTKEY` PASS only for an `rsa-sha2-512` or `rsa-sha2-256` host key verified by OpenSSH's `is known and matches` line, FAIL for `ssh-ed25519`, any `ecdsa-*`, `ssh-rsa` or any other verification failure (revoked included), `MISMATCH` when the presented key differs from the one the client holds, `UNKNOWN` when the client holds no key for the host, `UNMEASURED` when a host-key algorithm was negotiated without a verdict, and `-` when none was negotiated. — Phase 2 review: the first parser defaulted to verified and failed open
- R6 -> The audit exits 0 when every requested check passes; 2 when any target produced no `kex:` line, any requested column is unmeasured (`-` or `UNMEASURED`), a refusal check was unmeasured, a `refused` target timed out or was unreachable, or the self-check failed; otherwise 1 when any requested check is FAIL, `MISMATCH`, `UNKNOWN` or `NONE`. Exit 2 takes precedence over 1. — Phase 2 review: the original wording gave unmeasured host-key and user-key columns no exit code
- R29 -> The audit's `USERKEY` is PASS only when the fingerprint of the key that authenticated (the last `Server accepts key:` before `Authenticated to … using "publickey"`) equals that of `keys/ssh/<host>.<purpose>.pub` for the running host and the target's purpose; it is FAIL for any other key, FAIL when that registry file is missing or unreadable, `NONE` (counted as FAIL) when the host key was verified but no key authenticated, and `-` (unmeasured) when the host key was not verified. — Phase 2 review: the first accepted key is not always the one that signs, and authentication never runs when host-key verification fails
- R6 -> The audit exits 0 when every requested check passes; 2 when any target produced no `kex:` line, any requested column is unmeasured (`-` or `UNMEASURED`), a column would be PASS but the target's ssh did not exit 0, a refusal check was unmeasured or its target's main connection did not exit 0 with a verified host key, a `refused` target timed out or was unreachable, or the self-check failed; otherwise 1 when any requested check is FAIL, `MISMATCH`, `UNKNOWN` or `NONE`. Exit 2 takes precedence over 1. — Phase 2 review measured a forged PASS: a fake server injects verdict lines into the client's log and disconnects; only genuine completion (ssh exit 0) proves the genuine lines (operator, 2026-12-11)
- R6 -> The audit exits 0 when every requested check passes; 2 when any target produced no `kex:` line, any requested column is unmeasured (`-` or `UNMEASURED`), a column would be PASS but the target's ssh exited with status 255, a refusal check was unmeasured or its target's main connection exited 255 or lacked a verified host key, a `refused` target timed out or was unreachable, or the self-check failed; otherwise 1 when any requested check is FAIL, `MISMATCH`, `UNKNOWN` or `NONE`. Exit 2 takes precedence over 1. — ssh reserves 255 for its own errors and any other status is the remote command's, which needs a genuinely completed session; GitHub refuses shells and exits 1 (measured 2026-12-11), so "exit 0" would leave it unmeasurable
- R20 -> `setup_windows.ps1 -setup` configures Windows OpenSSH Server on port 2222 with only an RSA-4096 host key, the `KexAlgorithms` and `HostKeyAlgorithms` lines of R17, `PasswordAuthentication no`, `KbdInteractiveAuthentication no` and an `administrators_authorized_keys` rendered from the registry, checks the config with `sshd -t` before starting the service, and adds no Windows Firewall rule. — operator, 2026-12-11: the Windows Firewall stays fully off on cruncher (the 2026-11-29 PowerShell decision), so a LAN-only rule would do nothing; key-only login is the control
- finding R1 (2026-12-12, PR1, reviewer both): DIFFERS — Each row prints the label, name, PASS/FAIL-style verdicts for KEX/HOSTKEY/USERKEY/REFUSES and the server version, but never the negotiated key-exchange name, the negotiated host-key algorithm name or the accepted user key type; audit_parse emits accepted_type but audit_eval_target never reads it, and kex/hostkey_alg are used only to compute verdicts.
- R1 -> `bin/ssh-crypto-audit` exists and, per target, prints the label, the target name, the `KEX`, `HOSTKEY`, `USERKEY` and `REFUSES` verdicts and the server version (plus `via=` for a routed target); the negotiated algorithm names stay in the target's `ssh -E` log and are not printed. — the verdict is the measurement the phases gate on, and the README documents the 7/8-field row; printing raw algorithm names is backlogged as an output option
- finding R3 (2026-12-12, PR1, reviewer both): DIFFERS — audit_kex accepts sntrup761x25519-sha512 with and without @openssh.com but mlkem768x25519-sha256 only without the suffix, so mlkem768x25519-sha256@openssh.com classifies FAIL although R3 allows the suffix on either algorithm.
- R3 -> The audit classifies `KEX` PASS only for `mlkem768x25519-sha256` or `sntrup761x25519-sha512` (the latter with or without the `@openssh.com` suffix), and FAIL for any other negotiated key exchange. — OpenSSH names the ML-KEM hybrid only without the suffix (`ssh -Q kex` on OpenSSH 10.2p1), so the old wording allowed a name that does not exist
- finding R6 (2026-12-12, PR1, reviewer B): DIFFERS — The R6 trigger for downgrading a PASS (and the refusal gate) is ssh exit status 255, but audit_completed requires status <=123 AND exactly one 'Authenticated to ... publickey' line, so a session ending with remote status 124-254, or with no authentication, also turns PASS into UNMEASURED (exit 2) where R6 calls for exit 0; the other R6 conditions (no kex line, -/UNMEASURED columns, refused unmeasured, self-check, 1 on FAIL/MISMATCH/UNKNOWN/NONE, 2 over 1) are implemented at 737-740 and 747-804.
- R6 -> The audit exits 0 when every requested check passes; 2 when any target produced no `kex:` line, any requested column is unmeasured (`-` or `UNMEASURED`), a column would be PASS but the target's connection did not complete (completed means ssh status 0-123 and exactly one genuine `Authenticated to ... using "publickey".` line), a refusal check was unmeasured or its target's main connection did not complete or lacked a verified host key, a `refused` target timed out or was unreachable, a ProxyJump route could not be built or verified, or the self-check failed; otherwise 1 when any requested check is FAIL, `MISMATCH`, `UNKNOWN` or `NONE`. Exit 2 takes precedence over 1. — 255 is ssh's own error and 124 and above are timeouts or signals; an injected log line could otherwise fake an early disconnect, so completion also needs the single Authenticated line (review fixes on this branch)
- finding R28 (2026-12-12, PR2, reviewer both): DIFFERS — For a passphrase-protected key the inventory prints `passphrase: skipped` in place of the key type, and for an unreadable key it prints `unreadable`, so it does not print each private key's real type as R28 requires; the empty-passphrase status is shown only implicitly, and the .pub-match, ssh-add -l, .pub.bak-<UTC> backup and `ssh-keygen -y` rewrite parts are present.
- R28 -> `-t ssh-keys` prints, before generating anything, one line per `~/.ssh` private key: its type (from `ssh-keygen -y` of the key) when it opens with an empty passphrase, `passphrase: skipped` when it does not, or `unreadable` when ssh-keygen cannot read it, followed by `pub: match`, `mismatch`, `missing` or `unchecked`; then the output of `ssh-add -l`, or `agent: none` when the agent is absent or empty; then, for each `.pub` that does not match, it moves the old one to `.pub.bak-<UTC timestamp>` and writes `ssh-keygen -y` of the private key in its place, and writes no other file during the inventory. — the type of a key that does not open with an empty passphrase cannot be derived without the passphrase, which the run never asks for (decision 10; every measured key opens empty), and `ssh-add -l` exits non-zero with no useful output for an empty or absent agent
- finding R10 (2026-12-12, PR2, reviewer B): DIFFERS — Generation (ssh-keygen -q -t rsa -b 4096 -N '' -C "bruce@<host> <purpose> <UTC date>", lines 153-154), skip-if-exists (line 144), no gitlab purpose (loop `for _purpose in github fleet`, line 229) and no agent change all match, but _ssh_keys_generate adds a condition R10 does not have: when keys/ssh/<host>.<purpose>.pub already exists and the private key does not, it refuses with rc 1 and creates no key (lines 149-152), and a github refusal before the key exists returns from run_ssh_keys before fleet_rsa is attempted (line 243).
- R10 -> `./setup_env.sh -t ssh-keys` creates `~/.ssh/github_rsa` and `~/.ssh/fleet_rsa` as RSA 4096-bit keys with an empty passphrase and comment `bruce@<host> <purpose> <YYYY-MM-DD>`, skips without modifying any that already exists, creates no `gitlab` key, and does not change the agent. It refuses (rc 1) to create a key whose `keys/ssh/<host>.<purpose>.pub` is already in the registry, and prints the rotation steps; a github failure that leaves no key created by this run stops the run before `fleet_rsa`. — a committed registry file with no private key means a rotation is half done, and generating a new key over it would leave the registry naming a key nobody holds (rotation steps in R11's refusal); stopping on a github failure keeps a broken run from reaching the fleet key
- R10 -> `./setup_env.sh -t ssh-keys` creates `~/.ssh/github_rsa` and `~/.ssh/fleet_rsa` as RSA 4096-bit keys with an empty passphrase and comment `bruce@<host> <purpose> <YYYY-MM-DD>`, skips without modifying any that already exists, creates no `gitlab` key, and does not change the agent. It refuses (rc 1) to create a key whose `keys/ssh/<host>.<purpose>.pub` is already in the registry, and prints the rotation steps; any github failure stops the run (rc 1) before `fleet_rsa` and before any upload. — supersedes the 2026-12-12 R10 amendment: a github key whose registry copy failed must never reach `gh ssh-key add`, so GitHub never holds a key `keys/ssh` lacks (push-time security review, operator-approved fix, 2026-12-12)
- finding R10 (2026-12-12, PR2, reviewer B): DIFFERS — Generation (ssh-keygen -q -t rsa -b 4096 -N '' -C "bruce@<host> <purpose> <UTC YYYY-MM-DD>", :159-160), skip-if-exists (:150-153), no gitlab purpose (loop `for _purpose in github fleet`, :258), agent untouched (only ssh-add -l), registry refusal with rotation hint (:155-157) and return 1 before fleet on a github generate failure (:272-277) all match; but when an existing or new github_rsa cannot be derived (e.g. passphrase-protected), _ssh_keys_registry_copy only warns and returns 0 (:123-126), so this github failure (no registry copy) does not stop the run: fleet_rsa is still processed and the run ends rc 0 (no gh scope) or rc 2 (verify refuses upload), not rc 1; no upload happens, so only the stop/rc part differs.
- R10 -> `./setup_env.sh -t ssh-keys` creates `~/.ssh/github_rsa` and `~/.ssh/fleet_rsa` as RSA 4096-bit keys with an empty passphrase and comment `bruce@<host> <purpose> <YYYY-MM-DD>`, skips without modifying any that already exists, creates no `gitlab` key, and does not change the agent. It refuses (rc 1) to create a key whose `keys/ssh/<host>.<purpose>.pub` is already in the registry, and prints the rotation steps. When the github step returns a failure (refusal, `ssh-keygen`, `chmod` or a failed registry write), the run stops (rc 1) before `fleet_rsa` and before any upload; an existing github key that cannot be derived from its private key is not a failure of that step: its registry copy is skipped with a warning, the run continues, and the key is never uploaded or suggested. — the previous R10 amendment overstated "any github failure"; an underivable existing key (for example passphrase-protected) only warns, by design of the R28 inventory, and the registration path refuses it with rc 2
- R18 -> `--stage pin` refuses when `/etc/ssh/ssh_host_rsa_key` is under 4096 bits, or when `ssh-keygen -F <name> -f .ssh/known_hosts_fleet` on `origin/master` does not return that key for every name a client uses for the machine: its short host name, `<host>.home.conecrazy.ca`, and every `HostName` and `HostKeyAlias` value in a `.ssh/config` `Host` or `Match host`/`Match originalhost` block naming `<host>`, `<host>.home.conecrazy.ca` or `<host>-home`; and when `sshd -t` or `sshd -T` fails, or `sshd -T` lists any `hostkey` other than `/etc/ssh/ssh_host_rsa_key` or shows the drop-in's `KexAlgorithms` or `HostKeyAlgorithms` not in effect, it restores the previous drop-in (or deletes the new one when there was none) and does not reload sshd; the reload happens only after both checks pass. — the terraform_ansible inventory names dotfiles-owned machines only by bare host name with no `ansible_host` (measured 2026-12-12, `ansible/environments/home/hosts`: `workstation`, `claude`), which the short-name entry already covers, so dotfiles does not read another repo's inventory; the effect check and the restore come from Phase 2 review (a re-run of pin must not delete a drop-in in force, and a `KexAlgorithms` read earlier by sshd would otherwise leave pin reporting success with classical exchange still allowed)
- R17 -> `-t ssh-harden --stage pin` writes `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf` with exactly the three lines `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*`, `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` and `HostKey /etc/ssh/ssh_host_rsa_key`, followed by `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256` only when the drop-in it replaces already held that line. — Phase 2 review: a pin re-run after `--stage users` would otherwise silently undo users and reopen ed25519 user keys after phase 5
- R32 -> `--stage pin` never adds `PubkeyAcceptedAlgorithms` to a drop-in that lacks it (it only keeps one `--stage users` already wrote); only `--stage users` adds `PubkeyAcceptedAlgorithms rsa-sha2-512,rsa-sha2-256`, and on macOS no `ssh-harden` stage runs `launchctl kickstart`. — same reason as the R17 amendment of this date
- R13 -> `.ssh/config` has no `Host gitlab.com` block; its `github.com`, `192.168.51.*`, `*.home.conecrazy.ca`, `*-home` and claude/workstation `Match` blocks, including a Linux-only `Match host claude,workstation` block that sets identities without changing name resolution, set `IdentitiesOnly yes` and list `github_rsa` then `~/.ssh/github` (github.com), or `fleet_rsa` then `~/.ssh/id_rsa` then `~/.ssh/home` (every other listed block), in that order; the `*.amazonaws.com`, `3.*`, `13.*` and `18.*` blocks are unchanged. — measured 2026-12-12 during the PR3 rollout (V8): a Linux client reaching the bare names `claude` or `workstation` matched none of the listed blocks, which are macOS-only for those names, so it offered the default `id_rsa` and the claude audit from workstation read USERKEY FAIL; phase 5's legacy retirement would have cut workstation, the ansible controller, off from claude
- R13 -> `.ssh/config` has no `Host gitlab.com` block; its `github.com`, `192.168.51.*`, `*.home.conecrazy.ca`, `*-home` and claude/workstation `Match` blocks (including the Linux-only bare-name block), and a `Host` block naming every other `config/profiles.sh` `PROFILE_MAP` hostname, set `IdentitiesOnly yes` and list `github_rsa` then `~/.ssh/github` (github.com), or `fleet_rsa` then `~/.ssh/id_rsa` then `~/.ssh/home` (every other listed block), in that order; the bare-name blocks change no HostName or routing; the `*.amazonaws.com`, `3.*`, `13.*` and `18.*` blocks are unchanged. — supersedes the earlier 2026-12-12 R13 amendment: the studio V8 audit failed from workstation, laptop and ratna because the bare name `studio` matched no fleet block, the same defect the first amendment fixed only for claude and workstation; every fleet hostname is now covered, and a test compares the block with PROFILE_MAP
- V5 -> TrueNAS's RSA host key in `known_hosts_fleet` was fetched over a session the Studio verified, or its fingerprint read in the appliance UI equals `ssh-keyscan -t rsa`. — operator, 2026-12-12: pfSense is removed from scope entirely; no ssh login is used there, and a baseline attempt only tripped its lockout
- R22 -> `.ssh/known_hosts_fleet` replaces `.ssh/known_hosts_home`, and no tracked file other than dated specs and plans and `docs/adr/` names `known_hosts_home` (`.ssh/config`'s `UserKnownHostsFile` lines and `lib/repo_sessions.sh` included). — ADR-0059 records the decision that introduced `known_hosts_home`, and an ADR is a dated decision record that is not rewritten (PR5a plan, 2026-12-12).
- R26 -> `known_hosts_fleet` is plain text, one line per host and key type (an RSA line for every pinned host, and an ed25519 line for claude and workstation until PR5b moves `home-lan-probe` to RSA keys), each listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address (192.168.51.40 and 192.168.51.41 for bind-master and bind-slave, `home-secure.conecrazy.ca` for bastion), and a test fails when any such literal for a pinned host is not found by `ssh-keygen -F`. — claude's and workstation's `home-lan-probe` `Match` lines pin ed25519 fingerprints until R23, and a routing test compares them with the tracked ed25519 keys (PR5a plan, 2026-12-12).
- R22 -> `.ssh/known_hosts_fleet` replaces `.ssh/known_hosts_home`, and no tracked file other than dated specs and plans and `docs/adr/` names `known_hosts_home` (`.ssh/config`'s `UserKnownHostsFile` lines and `lib/repo_sessions.sh` included), except the `setup_dotfile_symlinks` step that removes a stale `~/.ssh/known_hosts_home` link into this repo and the tests of that step and of `lib/repo_sessions.sh` no longer linking it. — Removing the old link needs its name, so zero mentions was unreachable; found by PR5a Task 3 (2026-12-12).
- finding R26 (2026-12-13, PR5a, reviewer both): DIFFERS — The file is plain text and has RSA lines only for claude, workstation, studio, laptop and ratna, plus ed25519 lines for claude and workstation. It has no line for bind-master (192.168.51.40), bind-slave (192.168.51.41) or bastion (home-secure.conecrazy.ca), although the requirement names those addresses. The ssh-keygen -F test takes its pinned-host set from the file itself, so it cannot fail when a host is missing from the file.
- R26 -> `known_hosts_fleet` is plain text, one line per host and key type (an RSA line for every pinned host, and an ed25519 line for claude and workstation until PR5b moves `home-lan-probe` to RSA keys), each listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the pinned hosts are claude, workstation, studio, laptop and ratna, and bind-master (192.168.51.40), bind-slave (192.168.51.41), bastion (`home-secure.conecrazy.ca`) and TrueNAS join, with those names, when terraform_ansible phase 3 rotates their RSA host keys; a test fails when any such literal for a pinned host is not found by `ssh-keygen -F`, and a hand-typed host-to-fingerprint list fails when a pinned host's line is missing. — Infrastructure host keys are rotated by terraform_ansible phase 3, so PR5a pins only the five dotfiles-owned machines; PR5a plan Global Constraints (2026-12-13, spec alignment).
- R26 -> `known_hosts_fleet` is plain text: one trusted RSA line per host and port, listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the trusted hosts are claude, workstation, studio, laptop, ratna, cruncher (22 and 2222), github.com, and nut, bastion (with `home-secure.conecrazy.ca`), bind-master (192.168.51.40), bind-slave (192.168.51.41), docker-server, downloads, plex-2 and common-1; every name of those last eight also has `@revoked` lines for its retired RSA-3072, ed25519 and ECDSA host keys and is pinned to RSA in `.ssh/config`; prox-1, prox-2 and TrueNAS join when their RSA host keys are rotated; a test fails when a client name of a trusted host does not find that host's key, when a hand-typed host-to-fingerprint or retired-key list differs, or when a revoked key is also trusted. — terraform_ansible phase 3 rotated the eight servers on 2026-12-23; without the pin, a client that still holds the ed25519 key picks it and is refused by the `@revoked` line (measured from workstation on common-1 and docker-server)
- R26 -> `known_hosts_fleet` is plain text: one trusted RSA line per host and port, listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the trusted hosts are claude, workstation, studio, laptop, ratna, cruncher (22 and 2222), github.com, and nut, bastion (with `home-secure.conecrazy.ca`), bind-master (192.168.51.40), bind-slave (192.168.51.41), docker-server, downloads, plex-2, common-1, prox-1 and prox-2; every name of those last ten also has `@revoked` lines for its retired RSA-3072, ed25519 and ECDSA host keys and is pinned to RSA in `.ssh/config`; TrueNAS joins when its RSA host key is rotated; a test fails when a client name of a trusted host does not find that host's key, when a hand-typed host-to-fingerprint or retired-key list differs, or when a revoked key is also trusted. — terraform_ansible phase 3 rotated the Proxmox nodes after the first eight servers, on 2026-12-23
- R26 -> `known_hosts_fleet` is plain text: one trusted RSA line per host and port, listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the trusted hosts are claude, workstation, studio, laptop, ratna, cruncher (22 and 2222), github.com, and nut, bastion (with `home-secure.conecrazy.ca`), bind-master (192.168.51.40), bind-slave (192.168.51.41), docker-server, downloads, plex-2, common-1, prox-1, prox-2 and truenas (192.168.51.5); every name of those last eleven also has `@revoked` lines for its retired RSA-3072, ed25519 and ECDSA host keys and is pinned to RSA in `.ssh/config`; a test fails when a client name of a trusted host does not find that host's key, when a hand-typed host-to-fingerprint or retired-key list differs, or when a revoked key is also trusted. — TrueNAS's RSA host key was rotated by hand on 2026-12-24
- R26 -> `known_hosts_fleet` is plain text: one trusted RSA line per host and port, listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the trusted hosts are claude, workstation, studio, laptop, ratna, cruncher (22 and 2222), github.com, and nut, bastion (with `home-secure.conecrazy.ca`), bind-master (192.168.51.40), bind-slave (192.168.51.41), docker-server, downloads, plex-2, common-1, prox-1, prox-2 and truenas (192.168.51.5), and the work site's two DNS servers, listed by HostKeyAlias and address as work-bind-master (192.168.10.5) and work-bind-slave (192.168.10.6); every name of those last thirteen also has `@revoked` lines for its retired RSA-3072, ed25519 and ECDSA host keys (work-bind-master for both its present and its previous installation) and is pinned to RSA in `.ssh/config`; a test fails when a client name of a trusted host does not find that host's key, when a hand-typed host-to-fingerprint or retired-key list differs, or when a revoked key is also trusted. — the work site's DNS servers got new RSA-4096 host keys on 2026-12-30 (terraform_ansible#355); work-bind-master's was trusted by an exception to decision 9, see the ADR-0067 amendment of that date
- R26 -> `known_hosts_fleet` is plain text: one trusted RSA line per host and port, listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the trusted hosts are claude, workstation, studio, laptop, ratna, cruncher (22 and 2222), github.com, and nut, bastion (with `home-secure.conecrazy.ca`), bind-master (192.168.51.40), bind-slave (192.168.51.41), docker-server, downloads, plex-2, common-1, prox-1, prox-2, truenas (192.168.51.5) and backup-server (192.168.51.44), and the work site's two DNS servers, listed by HostKeyAlias and address as work-bind-master (192.168.10.5) and work-bind-slave (192.168.10.6); every name of those last fourteen is pinned to RSA in `.ssh/config`, and every name of them except backup-server's also has `@revoked` lines for its retired RSA-3072, ed25519 and ECDSA host keys (work-bind-master for both its present and its previous installation); a test fails when a client name of a trusted host does not find that host's key, when a hand-typed host-to-fingerprint or retired-key list differs, or when a revoked key is also trusted. — backup-server, a new Debian 13 VM, was added on 2027-01-02. It was built with its RSA-4096 key, so there is no replaced set to revoke. Its key was read from the VM's disk on prox-2, over ssh to prox-2's pinned key.
- R27 -> On every interactive shell, the keychain block in `.config/.zshrc.d/5_general.zsh` makes one `keychain --eval --ignore-missing` call that loads, per purpose, `github_rsa` or else `~/.ssh/github`, and `fleet_rsa` or else `~/.ssh/id_rsa` (only the `fleet` purpose on a Linux machine without `HAS_DEVTOOLS`), loads no `gitlab` or `home` key, and then runs `ssh-add -d` only on a legacy key (`~/.ssh/github` when `github_rsa` exists, `~/.ssh/id_rsa` and `~/.ssh/home` when `fleet_rsa` exists, and `~/.ssh/gitlab`) whose public key `ssh-add -L` lists, printing nothing when there is nothing to remove — an agent holding `home` offered it before `fleet_rsa`, so reception logged in to bastion with the legacy ed25519 key until 2026-12-24
- R20 -> `setup_windows.ps1 -setup` installs Win32-OpenSSH from the pinned `OpenSSH-Win64-v10.4.0.0.msi` only after its sha256 equals the pinned value (refusing on a mismatch) and refuses to continue when `sshd.exe -V` reports a version below 9.0; it then configures Windows OpenSSH Server on port 2222 with only an RSA-4096 host key, the `KexAlgorithms` and `HostKeyAlgorithms` lines of R17, `PasswordAuthentication no`, `KbdInteractiveAuthentication no` and an `administrators_authorized_keys` rendered from `keys/ssh/*.fleet.pub` plus every `keys/ssh/legacy-shared.home.pub` and `keys/ssh/legacy-shared.fleet-ed25519.pub` that exists, readable only by SYSTEM and Administrators; checks the config with `sshd -t` before starting the service, sets the service start type to Automatic, and adds no Windows Firewall rule. — measured 2026-12-15 on cruncher (Windows 26H2, build 26300): sshd.exe is absent, `Get-WindowsCapability -Online` ran 56 minutes and failed with `Class not registered`, and Chocolatey's `openssh` is 8.0.0.1, below the 9.0 floor; operator chose the pinned Win32-OpenSSH MSI.
- R21 -> cruncher's WSL setup writes `networkingMode=mirrored` and `vmIdleTimeout=-1` under `[wsl2]` and `instanceIdleTimeout=-1` under `[general]` in `.wslconfig`, keeping every other key in that file; registers a boot task that starts the distribution; adds no Hyper-V firewall rule; and writes `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf` with `PasswordAuthentication no` and `KbdInteractiveAuthentication no`. — measured 2026-12-15 on cruncher: the Hyper-V firewall is disabled for the WSL VM and for all three profiles, so a rule would be inert; operator kept cruncher's firewalls off as ADR-0067 records.
- adds V12 [PR4]: After a cruncher reboot with no user logged in, `ssh cruncher true` and `ssh -p 2222 cruncher true` from claude both succeed. — the boot task's ability to start WSL with no interactive logon is unmeasured.
- N5 reviewed: the Win32-OpenSSH MSI or the sshd service's first start may create default ecdsa/ed25519 host keys that dotfiles does not generate; PR4 deletes every non-RSA host key file after configuring and after the restart, and the only HostKey line is RSA, so none is served. — PR4 non-goal check, 2026-12-15.
- finding R21 (2026-12-15, PR4, reviewer both): DIFFERS — The .wslconfig keys (Set-WslConfig, setup_windows.ps1:598-622, other keys kept via Set-IniValue), the boot task (Register-WslBootTask 643-655, default distro) and the absence of any Hyper-V firewall rule match, but run_wsl_sshd_dropin writes 20-dotfiles-cruncher.conf only when _authkeys_sshd_enabled is true and otherwise returns 0 with 'ssh: sshd is not enabled; not writing the WSL drop-in', a condition R21 does not have (N7 explicitly exempts R21 from the no-enable rule, so the spec contemplates the drop-in on a host where WSL sshd is not yet enabled); it is also scoped by PROFILE=wsl2_workstation rather than by cruncher.
- R21 -> cruncher's WSL setup writes `networkingMode=mirrored` and `vmIdleTimeout=-1` under `[wsl2]` and `instanceIdleTimeout=-1` under `[general]` in `.wslconfig`, keeping every other key in that file; registers a boot task that starts the distribution; adds no Hyper-V firewall rule; and, on the `wsl2_workstation` profile where sshd is already enabled (`systemctl is-enabled ssh.service` or `ssh.socket`), writes `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf` with `PasswordAuthentication no` and `KbdInteractiveAuthentication no`. — the drop-in follows the authorized_keys step's rule (R15, R31) that dotfiles writes sshd config only where sshd is already enabled; cruncher's WSL ssh.socket is enabled (measured 2026-12-15), so the condition holds there and nothing enables sshd.
- finding N3 (2026-12-15, PR4, reviewer A): VIOLATED — Set-OpenSshServerConfig makes cruncher's Windows sshd serve RSA only and deletes every ssh_host_ed25519_key/.pub with no check that cruncher's RSA host key is in known_hosts_fleet on master (unlike the Linux pin stage, which README.md:7 says refuses until it is), so if cruncher's Windows sshd offered an ed25519 host key before this run it stops doing so ungated; RESPECTED only if no Windows sshd on cruncher ever served one, which the diff does not establish.
- N3 reviewed: cruncher's Windows sshd is a new endpoint (sshd.exe absent and no sshd service before PR4, measured 2026-12-15), so it never offered an ed25519 host key to any client, and section 7 has first trust read at the console before its RSA line enters known_hosts_fleet; PR4 does not touch the WSL sshd's host keys, which change only through `-t ssh-harden --stage keys|pin` and its known_hosts_fleet check.
- V12 -> After a cruncher reboot with no user logged in, `ssh cruncher true` and `ssh -p 2222 cruncher ver` from claude both exit 0. — first reboot check (2026-12-21): the Windows sshd's default shell is `cmd`, which has no `true`, so `ssh -p 2222 cruncher true` exits 1 ("'true' is not recognized as an internal or external command") against a working server; `ver` exited 0 there and printed `Microsoft Windows [Version 10.0.26300.10251]`
- R12 -> A test fails if any `keys/ssh/*.pub` is not an RSA key of at least 4096 bits, or if any `keys/ssh/legacy-shared.*` file exists. — phase 5: the shared keys are retired, so the exemption goes with them
- R13 -> `.ssh/config` names no identity file other than `~/.ssh/github_rsa` (github.com) and `~/.ssh/fleet_rsa` (every other block that names one, the AWS blocks included). The github.com, `192.168.51.*`, `*.home.conecrazy.ca`, `*-home`, claude/workstation, infrastructure and fleet-hostname blocks set `IdentitiesOnly yes`. claude and workstation get `User bruce` and `fleet_rsa` from a plain `Host` block on every platform. — phase 5; measured 2026-12-31 on cruncher: Windows runs `Match exec` through cmd.exe, which has no `uname`, so `ssh claude` offered no fleet key there
- R27 -> On every interactive shell, the keychain block in `.config/.zshrc.d/5_general.zsh` makes one `keychain --eval --ignore-missing` call for `github_rsa` and `fleet_rsa` (only `fleet_rsa` on a Linux machine without `HAS_DEVTOOLS`), names no other key, and runs no `ssh-add`. — phase 5: with no fallback nothing loads a shared key, so there is nothing to unload
- R31 -> The `authorized_keys` step runs on Linux when `systemctl is-enabled ssh.service` or `systemctl is-enabled ssh.socket` succeeds, and renders only `keys/ssh/*.fleet.pub`. — phase 5
- R20 -> `setup_windows.ps1 -setup` installs Win32-OpenSSH from the pinned `OpenSSH-Win64-v10.4.0.0.msi` only after its sha256 equals the pinned value (refusing on a mismatch) and refuses to continue when `sshd.exe -V` reports a version below 9.0; it then configures Windows OpenSSH Server on port 2222 with only an RSA-4096 host key, the `KexAlgorithms` and `HostKeyAlgorithms` lines of R17, `PasswordAuthentication no`, `KbdInteractiveAuthentication no` and an `administrators_authorized_keys` rendered from `keys/ssh/*.fleet.pub`, readable only by SYSTEM and Administrators; checks the config with `sshd -t` before starting the service, sets the service start type to Automatic, and adds no Windows Firewall rule. — phase 5: only the fleet keys are rendered

## Spec alignment (2026-12-12, PR1)

- spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
- anchor: 1943d827e4c3530150b9f32bad286d90502856cc
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R29, R30, R34
- out of scope: R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R23, R24, R25, R26, R27, R28, R31, R32, R33, R35, R36

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R1 | both | DIFFERS | Each row prints the label, name, PASS/FAIL-style verdicts for KEX/HOSTKEY/USERKEY/REFUSES and the server version, but never the negotiated key-exchange name, the negotiated host-key algorithm name or the accepted user key type; audit_parse emits accepted_type but audit_eval_target never reads it, and kex/hostkey_alg are used only to compute verdicts. | - R1 -> `bin/ssh-crypto-audit` exists and, per target, prints the label, the target name, the `KEX`, `HOSTKEY`, `USERKEY` and `REFUSES` verdicts and the server version (plus `via=` for a routed target); the negotiated algorithm names stay in the target's `ssh -E` log and are not printed. — the verdict is the measurement the phases gate on, and the README documents the 7/8-field row; printing raw algorithm names is backlogged as an output option |
| R3 | both | DIFFERS | audit_kex accepts sntrup761x25519-sha512 with and without @openssh.com but mlkem768x25519-sha256 only without the suffix, so mlkem768x25519-sha256@openssh.com classifies FAIL although R3 allows the suffix on either algorithm. | - R3 -> The audit classifies `KEX` PASS only for `mlkem768x25519-sha256` or `sntrup761x25519-sha512` (the latter with or without the `@openssh.com` suffix), and FAIL for any other negotiated key exchange. — OpenSSH names the ML-KEM hybrid only without the suffix (`ssh -Q kex` on OpenSSH 10.2p1), so the old wording allowed a name that does not exist |
| R6 | B | DIFFERS | The R6 trigger for downgrading a PASS (and the refusal gate) is ssh exit status 255, but audit_completed requires status <=123 AND exactly one 'Authenticated to ... publickey' line, so a session ending with remote status 124-254, or with no authentication, also turns PASS into UNMEASURED (exit 2) where R6 calls for exit 0; the other R6 conditions (no kex line, -/UNMEASURED columns, refused unmeasured, self-check, 1 on FAIL/MISMATCH/UNKNOWN/NONE, 2 over 1) are implemented at 737-740 and 747-804. | - R6 -> The audit exits 0 when every requested check passes; 2 when any target produced no `kex:` line, any requested column is unmeasured (`-` or `UNMEASURED`), a column would be PASS but the target's connection did not complete (completed means ssh status 0-123 and exactly one genuine `Authenticated to ... using "publickey".` line), a refusal check was unmeasured or its target's main connection did not complete or lacked a verified host key, a `refused` target timed out or was unreachable, a ProxyJump route could not be built or verified, or the self-check failed; otherwise 1 when any requested check is FAIL, `MISMATCH`, `UNKNOWN` or `NONE`. Exit 2 takes precedence over 1. — 255 is ssh's own error and 124 and above are timeouts or signals; an injected log line could otherwise fake an early disconnect, so completion also needs the single Authenticated line (review fixes on this branch) |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: no evidence recorded
- V8: no evidence recorded
- V9: no evidence recorded
- V10: no evidence recorded
- V11: no evidence recorded

## Spec alignment (2026-12-12, PR2)

- spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
- anchor: 1943d827e4c3530150b9f32bad286d90502856cc
- in scope: R10, R11, R12, R13, R14, R27, R28
- out of scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R15, R16, R17, R18, R19, R20, R21, R22, R23, R24, R25, R26, R29, R30, R31, R32, R33, R34, R35, R36

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R10 | B | DIFFERS | Generation (ssh-keygen -q -t rsa -b 4096 -N '' -C "bruce@<host> <purpose> <UTC YYYY-MM-DD>", :159-160), skip-if-exists (:150-153), no gitlab purpose (loop `for _purpose in github fleet`, :258), agent untouched (only ssh-add -l), registry refusal with rotation hint (:155-157) and return 1 before fleet on a github generate failure (:272-277) all match; but when an existing or new github_rsa cannot be derived (e.g. passphrase-protected), _ssh_keys_registry_copy only warns and returns 0 (:123-126), so this github failure (no registry copy) does not stop the run: fleet_rsa is still processed and the run ends rc 0 (no gh scope) or rc 2 (verify refuses upload), not rc 1; no upload happens, so only the stop/rc part differs. | - R10 -> `./setup_env.sh -t ssh-keys` creates `~/.ssh/github_rsa` and `~/.ssh/fleet_rsa` as RSA 4096-bit keys with an empty passphrase and comment `bruce@<host> <purpose> <YYYY-MM-DD>`, skips without modifying any that already exists, creates no `gitlab` key, and does not change the agent. It refuses (rc 1) to create a key whose `keys/ssh/<host>.<purpose>.pub` is already in the registry, and prints the rotation steps. When the github step returns a failure (refusal, `ssh-keygen`, `chmod` or a failed registry write), the run stops (rc 1) before `fleet_rsa` and before any upload; an existing github key that cannot be derived from its private key is not a failure of that step: its registry copy is skipped with a warning, the run continues, and the key is never uploaded or suggested. — the previous R10 amendment overstated "any github failure"; an underivable existing key (for example passphrase-protected) only warns, by design of the R28 inventory, and the registration path refuses it with rc 2 |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: Met 2026-12-12 for every reachable client: claude, workstation (OpenSSH 10.2p1), studio and laptop via laptop-1 (10.5p1) parse the branch config with ssh -G rc 0 and resolve KexAlgorithms to mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com; ratna (9.0p1) parses after the Match exec fix (b4c48d03) with sntrup761x25519-sha512@openssh.com; V1 baseline showed KEX PASS on every completed target. Work Macs repeat ssh -V and ssh -G in person at first pull.
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: no evidence recorded
- V8: no evidence recorded
- V9: no evidence recorded
- V10: no evidence recorded
- V11: no evidence recorded

## Spec alignment (2026-12-12, PR3)

- spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
- anchor: 1943d827e4c3530150b9f32bad286d90502856cc
- in scope: R15, R16, R17, R18, R19, R31, R32, R35
- out of scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R20, R21, R22, R23, R24, R25, R26, R27, R28, R29, R30, R33, R34, R36

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: Met 2026-12-12 on laptop, workstation, studio, claude and ratna: bin/ssh-crypto-audit --only github.com --check userkey shows USERKEY PASS from each after -t ssh-keys and registration (claude with the agent after the R27 legacy-key unload; ratna after dotfiles#535, KEX via sntrup761x25519-sha512@openssh.com).
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: no evidence recorded
- V8: no evidence recorded
- V9: no evidence recorded
- V10: no evidence recorded
- V11: no evidence recorded

## Spec alignment (2026-12-13, PR5a)

- spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
- anchor: 1943d827e4c3530150b9f32bad286d90502856cc
- in scope: R22, R25, R26, R36
- out of scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R23, R24, R27, R28, R29, R30, R31, R32, R33, R34, R35

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R26 | both | DIFFERS | The file is plain text and has RSA lines only for claude, workstation, studio, laptop and ratna, plus ed25519 lines for claude and workstation. It has no line for bind-master (192.168.51.40), bind-slave (192.168.51.41) or bastion (home-secure.conecrazy.ca), although the requirement names those addresses. The ssh-keygen -F test takes its pinned-host set from the file itself, so it cannot fail when a host is missing from the file. | - R26 -> `known_hosts_fleet` is plain text, one line per host and key type (an RSA line for every pinned host, and an ed25519 line for claude and workstation until PR5b moves `home-lan-probe` to RSA keys), each listing every `Host`, `HostName` and `HostKeyAlias` literal in `.ssh/config` that reaches the host plus its inventory name and address; the pinned hosts are claude, workstation, studio, laptop and ratna, and bind-master (192.168.51.40), bind-slave (192.168.51.41), bastion (`home-secure.conecrazy.ca`) and TrueNAS join, with those names, when terraform_ansible phase 3 rotates their RSA host keys; a test fails when any such literal for a pinned host is not found by `ssh-keygen -F`, and a hand-typed host-to-fingerprint list fails when a pinned host's line is missing. — Infrastructure host keys are rotated by terraform_ansible phase 3, so PR5a pins only the five dotfiles-owned machines; PR5a plan Global Constraints (2026-12-13, spec alignment). |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: no evidence recorded
- V8: no evidence recorded
- V9: no evidence recorded
- V10: no evidence recorded
- V11: no evidence recorded

## Spec alignment (2026-12-14, PR5b)

- spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
- anchor: 1943d827e4c3530150b9f32bad286d90502856cc
- in scope: R23, R24
- out of scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R25, R26, R27, R28, R29, R30, R31, R32, R33, R34, R35, R36

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: no evidence recorded
- V8: no evidence recorded
- V9: no evidence recorded
- V10: no evidence recorded
- V11: no evidence recorded

## Spec alignment (2026-12-15, PR4)

- spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
- anchor: 1943d827e4c3530150b9f32bad286d90502856cc
- in scope: R20, R21, R33
- out of scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R22, R23, R24, R25, R26, R27, R28, R29, R30, R31, R32, R34, R35, R36

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R21 | both | DIFFERS | The .wslconfig keys (Set-WslConfig, setup_windows.ps1:598-622, other keys kept via Set-IniValue), the boot task (Register-WslBootTask 643-655, default distro) and the absence of any Hyper-V firewall rule match, but run_wsl_sshd_dropin writes 20-dotfiles-cruncher.conf only when _authkeys_sshd_enabled is true and otherwise returns 0 with 'ssh: sshd is not enabled; not writing the WSL drop-in', a condition R21 does not have (N7 explicitly exempts R21 from the no-enable rule, so the spec contemplates the drop-in on a host where WSL sshd is not yet enabled); it is also scoped by PROFILE=wsl2_workstation rather than by cruncher. | - R21 -> cruncher's WSL setup writes `networkingMode=mirrored` and `vmIdleTimeout=-1` under `[wsl2]` and `instanceIdleTimeout=-1` under `[general]` in `.wslconfig`, keeping every other key in that file; registers a boot task that starts the distribution; adds no Hyper-V firewall rule; and, on the `wsl2_workstation` profile where sshd is already enabled (`systemctl is-enabled ssh.service` or `ssh.socket`), writes `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf` with `PasswordAuthentication no` and `KbdInteractiveAuthentication no`. — the drop-in follows the authorized_keys step's rule (R15, R31) that dotfiles writes sshd config only where sshd is already enabled; cruncher's WSL ssh.socket is enabled (measured 2026-12-15), so the condition holds there and nothing enables sshd. |
| N3 | A | VIOLATED | Set-OpenSshServerConfig makes cruncher's Windows sshd serve RSA only and deletes every ssh_host_ed25519_key/.pub with no check that cruncher's RSA host key is in known_hosts_fleet on master (unlike the Linux pin stage, which README.md:7 says refuses until it is), so if cruncher's Windows sshd offered an ed25519 host key before this run it stops doing so ungated; RESPECTED only if no Windows sshd on cruncher ever served one, which the diff does not establish. | - N3 reviewed: cruncher's Windows sshd is a new endpoint (sshd.exe absent and no sshd service before PR4, measured 2026-12-15), so it never offered an ed25519 host key to any client, and section 7 has first trust read at the console before its RSA line enters known_hosts_fleet; PR4 does not touch the WSL sshd's host keys, which change only through `-t ssh-harden --stage keys\|pin` and its known_hosts_fleet check. |

### Reviewed

- N5 reviewed: the Win32-OpenSSH MSI or the sshd service's first start may create default ecdsa/ed25519 host keys that dotfiles does not generate; PR4 deletes every non-RSA host key file after configuring and after the restart, and the only HostKey line is RSA, so none is served. — PR4 non-goal check, 2026-12-15.
- N3 reviewed: cruncher's Windows sshd is a new endpoint (sshd.exe absent and no sshd service before PR4, measured 2026-12-15), so it never offered an ed25519 host key to any client, and section 7 has first trust read at the console before its RSA line enters known_hosts_fleet; PR4 does not touch the WSL sshd's host keys, which change only through `-t ssh-harden --stage keys|pin` and its known_hosts_fleet check.

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
- V4: no evidence recorded
- V5: no evidence recorded
- V6: no evidence recorded
- V7: no evidence recorded
- V8: no evidence recorded
- V9: no evidence recorded
- V10: no evidence recorded
- V11: no evidence recorded
- V12: no evidence recorded
