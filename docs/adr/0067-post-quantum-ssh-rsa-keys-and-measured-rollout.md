# ADR-0067: Post-quantum ssh key exchange, RSA-4096 keys, and a measured rollout

**Date:** 2026-12-12
**Status:** Accepted

## Context

Every ssh and cloudflared link in the fleet used 256-bit elliptic-curve user and host keys
(ed25519), and several older hosts negotiated a classical key exchange. A key exchange
recorded today can be decrypted later by a quantum attacker ("harvest now, decrypt later"),
and an elliptic-curve signature key offers no margin against the same attacker.

Measured from `claude` on 2026-12-11:

- GitHub, `claude`, `workstation`, the Studio, `common-1` and the Proxmox hosts already
  negotiated `mlkem768x25519-sha256`.
- The Ubuntu 24.04 hosts and TrueNAS negotiated `sntrup761x25519-sha512`.
- Every host key was ed25519, and every host also offered `rsa-sha2-512`.

Alternatives considered:

- **Post-quantum signature keys now.** OpenSSH 10.6 (2026-10-06) adds the hybrid
  `ssh-mldsa44-ed25519`. No endpoint runs 10.6 yet (distribution sshd 9.2 to 10.3, Studio client
  10.5p1), so this is not deployable today.
- **Keep ed25519 and harden only the key exchange.** This leaves every signature at 128-bit
  classical strength. Rejected by the operator.
- **RSA-3072 host keys.** Rejected by the operator in favour of one key size everywhere.

The three work Macs (reception, home-1, office) cannot be reached remotely and hold the current
keys. The bastion design is fixed: cloudflared runs on a host on a separate network that can reach
only `workstation`, and only with a password, so a key is never left on the bastion.

## Decision

1. **Key exchange:** only `mlkem768x25519-sha256` or `sntrup761x25519-sha512[@openssh.com]`.
   Classical exchanges are removed by a removal list (`KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*`).
   An allow-list is not used, because an algorithm the client does not know exits ssh with 255.
2. **Keys:** RSA-4096 for user keys and host keys, without a passphrase. Each machine gets its own
   user key, registered in `keys/ssh/`. The old GitHub ed25519 key stays until the work Macs are
   visited. ML-DSA replaces RSA per endpoint once both sides run OpenSSH 10.6 (Backlog row).
3. **First trust is out of band:** a tracked `known_hosts_fleet` uses plain host names, with the
   Studio and `workstation` as anchors. `UpdateHostKeys` stays off, so no client learns a host key
   any other way.
4. **Ownership:**
   - dotfiles owns sshd and `authorized_keys` on the machines the operator works at.
   - terraform_ansible owns the infrastructure hosts.
   - TrueNAS is configured by hand.
   - cruncher runs Windows sshd on port 2222, key-only, with its firewall left off; port 22 belongs to WSL2.
     Windows sshd comes from the pinned, sha256-verified Win32-OpenSSH MSI (10.4.0.0), not the
     Windows capability, which fails on cruncher's 26H2 build (measured 2026-12-15).
   - Password login stays on `workstation` and `claude` for the bastion path.
5. **The rollout is measured, not asserted.** `bin/ssh-crypto-audit` (dotfiles#532) is the instrument.
   - Each phase's done-check is an audit run, and a PASS requires a completed connection.
   - It parses only the client's own `-E` log, so server-sent text cannot forge a verdict.
   - It hardens every ProxyJump hop and never writes `known_hosts`.

## Consequences

- RSA-4096 signatures are slower and larger than ed25519. That cost is accepted for the interim.
  A second key migration (to ML-DSA) is now planned work, not optional.
- Per-machine keys make revocation surgical. They cost a registry and an `authorized_keys`
  renderer in dotfiles (PR2 onward), and a bootstrap step for each new machine.
- The work Macs remain on the old key until visited. The audit reports them as FAIL rather than
  hiding them.
- `known_hosts_fleet` must be regenerated out of band whenever a host key is rotated. A stale
  entry shows as `MISMATCH`, not as a silent re-trust.
- The audit becomes the phase gate, so its exit codes are part of the contract: 2 for anything
  unmeasured, which takes precedence over 1 for any FAIL.

## Amendment (2026-12-30): the work site's two keys

Decision 3 names the Studio and `workstation` as anchors. Neither can reach the work site, so
the keys of both its DNS servers were read from `reception`, a client there that already held
their ed25519 host keys. For `bind-slave` (192.168.10.6) that key was unchanged since October,
which is what spec decision 9 asks for.

The site's `bind-master` (192.168.10.5, `work-bind-master` in `known_hosts_fleet`) was
rebuilt on 2026-12-30, and no console was available to read its fingerprint. Its RSA host key
was read from `reception` over a session checked only by an ed25519 key that `reception` had
accepted on first use the same day.

The operator accepted it: they built the server that day and attest to it, and `reception`,
`office`, `home` and the site's `bind-slave` all saw the same RSA and ed25519 fingerprints.
That rules out interception of one client. It does not rule out a device that already held the
address before the first connection.

So `reception` stands in for decision 3's anchors for both keys, and `bind-master`'s key is
also an exception to spec decision 9, under which trust on first use is never the method.
Neither is a new method: both decisions are otherwise unchanged. When a console is attached,
`ssh-keygen -lf /etc/ssh/ssh_host_rsa_key.pub` there must print
`SHA256:SoOHYUVoWFzzhi0ko7KmP8R+Ui2bX3zGfXTzse0mm4A`. If it does not, revoke the pinned key.

## Amendment (2027-01-02): a new VM's key, read from its disk

`backup-server` is a new VM on `prox-2`, so no client held a key of it, which spec decision 9
starts from, and it has no appliance UI to read a fingerprint in. Its public host key was read
from the VM's disk on `prox-2`, without writing to it, over ssh to `prox-2`'s own pinned key:

    debugfs -R "cat /etc/ssh/ssh_host_rsa_key.pub" "/dev/pve/vm-102-disk-0?offset=<root partition start in bytes>" | ssh-keygen -lf -

Its fingerprint is `SHA256:msiC/pjQ69Sh3cLayV+nYC7N/9xc7g+Nd9gmCACPInU`, which is what the server's
sshd serves. The read was made from `claude`, not from decision 3's anchors; `claude` holds
`prox-2`'s key from `known_hosts_fleet`. This is out of band, so trust on first use is still
never the method. A new VM on a pinned Proxmox node may be added the same way.

## Related

- Spec: [pq-ssh-dotfiles-design](../superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md)
- Plans: [PR1 audit](../superpowers/plans/2026-12-11-pq-ssh-pr1-audit.md), [PR2 keys](../superpowers/plans/2026-12-11-pq-ssh-pr2-keys.md)
- dotfiles#532 (`bin/ssh-crypto-audit`)
- [ADR-0059](0059-repo-sessions-on-linux-hosts-and-pinned-lan-routing.md) (LAN routing that the ProxyJump hardening respects)
