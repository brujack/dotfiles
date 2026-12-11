Tools: Read, Bash, SubagentHandback

The spec gets several things right, and they should stay as they are. The removal-list `KexAlgorithms` is correct. I re-measured it: `ssh -G -F /dev/null -o 'KexAlgorithms=-curve25519-sha256*,ecdh-*,diffie-hellman-*' x` on OpenSSH_10.2p1 Ubuntu-2ubuntu3.8 leaves `mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com`. Overriding `UserKnownHostsFile` does turn `updatehostkeys` to false, as the spec says. The agent-order reasoning behind R27 is right. Ordering sshd changes as "add, verify from a second client, then remove" is right. Keychain 2.8.5 on `claude` does ship `--ignore-missing`. Gating the audit's USERKEY on key identity rather than size is the correct answer to a transcript that carries no key size. The defects below sit where the new design meets mechanisms already in the repo, which the spec did not read.

## F1.1 `known_hosts_fleet` never reaches a Linux client, so the step-4 pin breaks or TOFUs the ansible controller

**Defect.** Today the tracked known_hosts file is a macOS-only mechanism:

- `lib/repo_sessions.sh:52` links `.ssh/known_hosts_home` only in `_repo_sessions_install_macos`.
- `.ssh/config` sets `UserKnownHostsFile … known_hosts_home` only inside `Match … exec "[ \"$(uname -s)\" = Darwin ]"` blocks.
- `tests/scripts/ssh_routing.bats` pins that: "userknownhostsfile adds known_hosts_home on Darwin only", plus the two "N4: … Linux unchanged" tests.

The spec relies on `known_hosts_fleet` being present on workstation, the Linux ansible controller (section 8 step 3, the order constraint, N3). But R22 only renames the file, and no requirement links it into `~/.ssh` on Linux.

**Failure.**

1. On workstation, `~/.ssh/known_hosts_fleet` does not exist. ssh silently skips a missing `UserKnownHostsFile` entry.
2. Step 3 pins `HostKeyAlgorithms rsa-sha2-*` for host M, or step 4 makes M RSA-only.
3. Workstation holds no RSA key for M. Its outcome depends on the checking mode:
   - Under `StrictHostKeyChecking yes` or BatchMode, the connection fails.
   - Under ansible's `accept-new`, the new RSA key is added without any check. That is trust on first use, which decision 9 forbids.
4. The R18 gate cannot see this. It checks `origin/master`, not the client.

**Measurement.** The Darwin-only scope is read from the code and tests cited above. The `accept-new` behaviour is from ssh_config(5) on 10.2p1: "automatically add new host keys … but will not permit connections to hosts with changed host keys". A host whose only known key is of a different type counts as "new". That last point is unmeasured because it needs a live sshd; check it with a throwaway sshd that offers only RSA against a known_hosts holding only that host's ed25519 key.

**Fix.**

- Add a requirement: `known_hosts_fleet` is linked into `~/.ssh` on every client, Linux included, by `setup_dotfile_symlinks` or the Linux arm of `repo_sessions`.
- State in R25 that the Darwin-only `UserKnownHostsFile` tests are deliberately rewritten.
- Add a V row: after PR5, `test -r ~/.ssh/known_hosts_fleet` passes and `ssh -G <infra host>` shows both files, both on workstation.

## F1.2 PR2 removes the only working route for the ed25519 `F2Nay…` key on machines whose `home.pub` is wrong

**Defect.** R27 stops loading `home` into the agent, and R13 adds `IdentitiesOnly yes`. With `IdentitiesOnly`, ssh matches identities by the `.pub` file, not by the private key.

**Measurement.** I made an ed25519 key `k_ed` and overwrote `k_ed.pub` with an RSA public key. `ssh -vvv -o IdentitiesOnly=yes -i k_ed` against a local TCP listener logs `identity file …/k_ed type 0`, which is RSA (OpenSSH_10.2p1, Ubuntu, Linux 7.0).

**Failure.**

- On `claude` and the Studio, `home.pub` is a copy of `id_rsa.pub` (the spec measured this). Listing `~/.ssh/home` last therefore offers `id_rsa` a second time, and `F2Nay…` is never offered.
- Today `F2Nay…` still works because keychain loads the real private key into the agent and, without `IdentitiesOnly`, every agent key is offered.
- The spec says terraform_ansible's root template authorises `F2Nay…` and not `id_rsa`, and that workstation authorises it too. After PR2, any login that depends on that key fails. That includes root on infrastructure hosts, if anything logs in that way.
- Workstation's `home.pub` state is unmeasured, and so is which logins use `F2Nay…` today.

**Reads-it angle.** R28's inventory prints "whether the `.pub` matches", but no rule acts on a mismatch.

**Fix.**

- Have `-t ssh-keys` rewrite a mismatched `.pub` from its private key: back it up, then `ssh-keygen -y -f ~/.ssh/home > ~/.ssh/home.pub`. This is public data only, so it is consistent with N1.
- Or keep `home` in the agent until phase 5, and drop `IdentitiesOnly` on the blocks that need it.
- Add a V row in the same change: after PR2, workstation can still reach one host that authorises only `F2Nay…`.

## F1.3 The pre-pin gate checks master, not the clients

**Defect.** The order constraint is that every client of M holds M's RSA key. The checks that stand in for it are weaker:

- R18/N3 check only that the key is in `known_hosts_fleet` on `origin/master`.
- V4 audits from only one second client.

**Failure.** Some clients have not pulled when M is pinned: the laptop, ratna, or a work Mac on its in-person-only cadence. Their Darwin `StrictHostKeyChecking yes` blocks for claude and workstation then fail with "Host key verification failed". This fails closed and is recoverable with `git pull`, but it locks out exactly the remote-session clients.

**Fix.** Before `--stage pin` on M, require the audit `--only M --check hostkey` to PASS from every client of M. After step 3, a client's HOSTKEY PASS on RSA proves it holds the key. Record this as a V row and in section 8 step 4. N3's wording can stay.

## F1.4 Section 8 step 2 reads the host key from disk, not from the wire

**Defect.**

- `--stage keys` regenerates `/etc/ssh/ssh_host_rsa_key` and does not reload sshd.
- Step 2 records `cat /etc/ssh/ssh_host_rsa_key.pub`.
- R18 then compares that same file with master.
- Nothing compares the recorded key with what sshd presents.

**Failure.** If a running sshd listener keeps its previously loaded RSA-3072 key, clients get a "HOST IDENTIFICATION HAS CHANGED" refusal between step 3 (client pins RSA) and step 4 (reload). On Ubuntu with socket activation, `ssh.service` is long-lived after the first connection. As I recall, the 9.8+ listener loads host keys at startup and hands them to `sshd-session`. That is unmeasured; check it by regenerating the key under a throwaway `sshd -D` and running `ssh-keyscan -t rsa` before and after.

**Fix.** Step 2 for every host: the `cat` output must equal `ssh-keyscan -t rsa -p <port> M`, the same rule already used for appliances. Alternatively, `--stage keys` ends with the R35 reload.

## Smaller items

- **F1.5** The Testing section has no test for:
  - R27, the keychain block's load-or-fallback and `ssh-add -L`-gated delete, the subtlest logic in the spec;
  - R13, R14 and R22–R26 config resolution (the `ssh -G` pattern in `ssh_routing.bats` fits);
  - R20, R21 and R33 (Pester).
- **F1.6** Stale or broken text:
  - Section 4's first bullet has a stray fragment: "…stays listed last until phase 5. plus `IdentitiesOnly yes`,".
  - The `F2Nay…` key's comment is `bruce@laptop.conecrazy.io` in section 3 but `bruce@laptop.home.conecrazy.ca` in the baseline. Say whether these are the same key.
  - The current `.ssh/config` comment says "IdentityFile lists id_rsa after home", which PR2 inverts. Update it with PR2.
- **F1.7** The target list is git-ignored "because dotfiles is public and the list maps the home network". Meanwhile the tracked `known_hosts_fleet` will carry every infrastructure host's name and IP (R26). Pick one position and record it.
- **F1.8** R27 widens the keys on non-`HAS_DEVTOOLS` Linux hosts, which load only `id_rsa` today, by adding the github key. State whether that is intended.
- **F1.9** Section 8 step 1's "Clients notice nothing" holds only for clients that know a non-RSA key for M. A client that holds only M's old RSA key sees a changed key after `--stage keys`. The step-1 audit would show it as MISMATCH. Say so in the step.

There is no previous Author response table, so there are no accepted or not-accepted lines.

F1.1 and F1.2 must be fixed before the plan: each changes which mechanism ships (Linux distribution of the fleet file; the `home.pub` repair or keeping the agent load). F1.3 and F1.4 are one V row and one equality check each, and can go in with them. These are design findings, but their fixes are narrow. One more round, limited to the diff of the F1.1 and F1.2 fixes, is enough; a full re-read is not needed.

Recommend: another round
