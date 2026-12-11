Tools: Read, Bash, SubagentHandback

The round-1 fixes went in the right places. Keep these four: the `.pub` repair before `IdentitiesOnly`, the wire-versus-disk equality check on the host key, V10's per-client `HOSTKEY PASS` before the server pin, and the explicit `MISMATCH` state. The section 8 claim that overriding `UserKnownHostsFile` turns off `UpdateHostKeys` is correct. I checked it against ssh_config(5) on OpenSSH_10.2p1, which says "UpdateHostKeys is enabled by default if the user has not overridden the default UserKnownHostsFile setting". One new defect is load-bearing. It sits in how the F1.1 fix is delivered, not in what it says.

## F2.1 The client pin arrives with `git pull`, but `known_hosts_fleet` only arrives with `setup_user`, so F1.1 reopens in the gap

**Defect.** `~/.ssh/config` is a symlink into the checkout (`lib/helpers.sh:2582`), so every config change in PR5 takes effect the moment a client pulls. That includes the per-host `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256` pin (R24) and the new `UserKnownHostsFile`. The `~/.ssh/known_hosts_fleet` link (R36) is created only by `setup_dotfile_symlinks`. Its only caller is `run_setup_user` (`lib/workflows.sh:510`). `-t update` pulls repos but never re-links. Section 8 step 3 lands the link and the pin in the same commit.

**Failure.** Take a client that has pulled PR5 but not run `setup_user`: the laptop, the Studio, or workstation after a `-t update`. M still offers ed25519, and the client trusts that key. But the pin forces RSA, and the client holds no RSA key for M, because the fleet file is not linked.
- The Darwin `claude`/`workstation` blocks set `StrictHostKeyChecking yes`, so those connections fail hard.
- Default `ask` prompts the user to accept the key on first use, which decision 9 forbids.
- The ansible controller runs with `accept-new`. As I recall it either fails or writes the RSA key unverified into `~/.ssh/known_hosts`. I did not measure which. It is ansible's first-use acceptance case either way.

V9 checks workstation only, and only after PR5. V10 guards the server pin, not this window, which opens earlier: at PR5's merge.

**Measurement.** Read-only, in the clone: `grep -n setup_dotfile_symlinks lib/*.sh` finds one caller, `lib/workflows.sh:510` inside `run_setup_user`. Nothing on the update path calls it.

**Fix (smallest).** Split PR5.
- **PR5a:** add the link and the `UserKnownHostsFile` line. The two-file list is harmless while one file is missing. Then run V9's `test -r ~/.ssh/known_hosts_fleet` on every client, not just workstation.
- **PR5b:** add the R24 pins.

An alternative is to guard each pin with `exec "test -r $HOME/.ssh/known_hosts_fleet"` on its `Match` line. Either way, change R24 (a pin only where the client holds the file), V9 (every client) and section 9 (order).

## F2.2 The list of names each host is filed under is written from memory, and it misses the off-network route

**Defect.** Section 8 step 2 and R26 require one line "per name and IP clients use". Only bind-master's and bind-slave's IPs are enumerated. Nothing derives the name set, and R26's `ssh-keygen -F <name>` has no defined list of names to check. The tracked `.ssh/config` already uses names the spec never mentions:
- `home-secure.conecrazy.ca`, the Cloudflare entry to the bastion (presumably `bastion`'s sshd);
- `claude.home.conecrazy.ca`, the `HostName` of `claude-home`;
- the `HostKeyAlias` names `claude` and `workstation`.

The audit also has one name per target line, so V10 checks one name per host.

**Failure.** terraform_ansible pins `bastion`'s host key (phase 3). If `home-secure.conecrazy.ca` was never written into `known_hosts_fleet`, every off-site Mac either fails or is invited to accept the new key unverified. That is the 3am remote-access path. The LAN audit never exercises that route, so nothing goes red beforehand.

**Measurement.** None. I did not check which sshd the tunnel's origin is.

**Fix.**
- Derive each host's names from `.ssh/config` (`Host`, `HostName` and `HostKeyAlias` literals) plus the ansible inventory.
- Add a bats test: for each such literal whose host is pinned, `ssh-keygen -F` finds an RSA line.
- Allow several audit target lines per host, one per name, including `home-secure.conecrazy.ca` run from a Mac.

This changes R26 and V10.

## F2.3 Hashing `known_hosts_fleet` hides nothing and blinds review of the trust anchor (the F1.7 fix)

**Defect.** The network is already public in this public repo:
- this spec names every host, the IPs .40, .41, .12 and .17, and 192.168.41.4;
- the tracked `.ssh/config` names `192.168.51.*`, `*.home.conecrazy.ca` and the two LAN IPs.

A hashed /24 also falls to brute force in under a second.

**Failure.** `known_hosts_fleet` is declared "the authoritative source of RSA host keys", yet in a hashed file a reviewer cannot see which host a line is filed under. R18 checks only that the key blob is present. A correct key filed under the wrong name therefore passes R18 and passes review. Locking out a client on the wrong name, or not locking it out where it should be, then becomes invisible.

**Measurement.** Linux, OpenSSH_10.2p1 Ubuntu-2ubuntu3.8:
- I hashed a two-line file holding the entries `192.168.51.40` and `bind-master`. Running `ssh-keygen -F 192.168.51.$i -f kh` over i = 0..255 printed `found 192.168.51.40` in 0.905 s total.
- Re-running `ssh-keygen -H` on an already-hashed file leaves it byte-identical, so re-hashing does not churn the diffs.

**Fix.** Store plain names. Make R18 check `ssh-keygen -F <each of M's names> -f known_hosts_fleet` returns M's key, not only that the blob is present. Either un-ignore the target list, or move the network map out of the public repo entirely, spec included. That is the operator's call. This changes R26, R18 and R8.

## Smaller items

- **F2.4** GitHub's RSA host key must equal "the key fetched over the current ed25519-verified connection", but GitHub has no shell to `cat` from. Either name the mechanism or drop that half and rely on `api.github.com/meta` over TLS. As I recall, the mechanism would be `ssh -o UpdateHostKeys=yes -o UserKnownHostsFile=<tmp copy> git@github.com`, reading the RSA line that gets learned. To check: run it and grep the tmp file for `ssh-rsa`.
- **F2.5** On simpler routes: OpenSSH's `UpdateHostKeys` already rotates host keys over a verified session. The server proves possession through `hostkeys-00`. After `--stage keys`, any client that is still on the defaults and connects once over ed25519 learns M's new RSA key. Record why the tracked file is still needed, presumably for clients that never connected, plus the work Macs and new machines. Also record whether to set `UpdateHostKeys yes` explicitly alongside the two-file list rather than losing it.
- **F2.6** The `.pub` repair runs `ssh-keygen -y -f <name>`, which prompts on the tty for a key that has a passphrase. Today's keys have none, but the inventory exists precisely because other machines have not been inventoried. Use `-P ''` and treat a failure as "skip and report". The inventory should also select private keys rather than "every file in `~/.ssh`".
- **F2.7** R19 covers only "under 4096 bits", but section 6 also generates a key when the RSA host key is missing. Add the missing case to R19.
- **F2.8** The Testing section has no test for R36, the link on Linux. Add one next to the `ssh_routing.bats` rewrite.

## Round-1 verdicts

F1.1: not accepted — the content is right, but the link is delivered by `setup_user` while the pin is delivered by `git pull` (F2.1)
F1.2: accepted
F1.3: accepted
F1.4: accepted
F1.5: accepted
F1.6: accepted
F1.7: not accepted — hashing buys no secrecy against a public spec and a 0.9 s brute force, and costs reviewability of the trust anchor (F2.3)
F1.8: accepted
F1.9: accepted

Fix F2.1 and F2.2 before the plan; neither adds machinery. F2.1 needs a PR split and F2.2 needs a derived name list. F2.3 is an operator decision about what the public repo carries. The rest are wording or test apparatus. F2.1's fix is a reordering the author can check against this report, so another round is not worth its cost.

Recommend: stop
