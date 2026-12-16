# Native-Windows per-machine ssh keys (cruncher-win)

- **Status:** Draft
- **Date:** 2026-12-16
- **Amends:** `2026-11-29-powershell-worldclass-design.md` (R10, R26, V4) and
  `2026-12-11-pq-ssh-dotfiles-design.md` (section 2 gains a Windows counterpart)

## Problem

`setup_windows.ps1 -setup` on cruncher fails `Install-AiConfig`:
`git@github.com: Permission denied (publickey)`, then `Set-ClaudeConfig` and `Set-CursorConfig`
fail because ai-config is missing. Measured on cruncher, 2026-12-16, as the operator:

- `Get-ChildItem $HOME\.ssh` lists only `known_hosts`: no private key and no `config`.
- `ssh -T git@github.com` (`C:\Windows\System32\OpenSSH\ssh.exe`) is denied; `ssh -G github.com`
  shows only the default `id_*` identity files.
- The dotfiles checkout's remote is `https://github.com/brujack/dotfiles.git`, which is why
  dotfiles pulls while the SSH clone of the private ai-config repo fails.

The PowerShell world-class spec (R10, R26, V4) expects the operator to copy the shared GitHub
key to `%USERPROFILE%\.ssh\github` and run `bootstrap.ps1`, whose `git ls-remote
git@github.com:brujack/ai-config HEAD` check refuses until SSH works. cruncher skipped that. The
post-quantum ssh spec has since replaced shared keys with per-machine RSA-4096 keys
(`<purpose>_rsa`, registered in `keys/ssh/<host>.<purpose>.pub`; decision 1: "Every machine
generates its own keys and never copies a private key"), but only for Linux and macOS through
`./setup_env.sh -t ssh-keys` (`lib/ssh_keys.sh`). Copying the shared key to Windows now would
add one more holder to rotate off in phase 5.

## Decisions (operator, 2026-12-16)

1. Native Windows gets its own per-machine keys, as the PQ model gives every other machine.
2. Both `bootstrap.ps1` and `setup_windows.ps1 -setup` create them: bootstrap keeps its
   SSH-check-first stop for a fresh box, and `-setup` covers boxes already past bootstrap.
3. Both purposes: `github` and `fleet`.

## Design

### Identity

The machine name is `$env:COMPUTERNAME` in lower case followed by `-win`, so cruncher's Windows
side is `cruncher-win`, the label the PQ spec already uses for its sshd on 2222. WSL keeps
`cruncher` (`hostname -s`), whose `keys/ssh/cruncher.github.pub` and `cruncher.fleet.pub` are
already registered; without the suffix the two would collide on one registry name.

Keys live in `%USERPROFILE%\.ssh` as `github_rsa` and `fleet_rsa` (with `.pub`), RSA 4096, no
passphrase (PQ decision 10), comment `bruce@<name> <purpose> <YYYY-MM-DD>`. They are generated
with Git's bundled `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe`, called by absolute path
(Git is the one prerequisite on every Windows box, and bootstrap already uses its `ssh.exe` the
same way for CWE-426).

### Per purpose (shared rules, both scripts)

For `github` then `fleet`:

1. `<purpose>_rsa` exists: leave it unchanged, never overwrite; ensure the registry copy (step 4).
2. `<purpose>_rsa` absent but `keys\ssh\<name>.<purpose>.pub` exists: refuse for that purpose
   with `keys/ssh/<name>.<purpose>.pub already exists; not generating`, plus the rotation hint
   (`git rm` the registry file, then re-run). This mirrors `_ssh_keys_generate`: a missing key
   with a registered `.pub` means a lost or moved key, not a fresh box.
3. Otherwise generate it: `ssh-keygen.exe -q -t rsa -b 4096 -N "" -f <key> -C "<comment>"`.
4. Copy the `.pub` to `keys\ssh\<name>.<purpose>.pub` in the checkout when that file is
   absent, and print `git -C <checkout> add keys/ssh/<name>.<purpose>.pub` plus the commit
   command. It never commits or pushes.
5. After generation, prove the key: `ssh-keygen.exe -y -P "" -f <key>` must exit 0 and print the
   same type and base64 body as the `.pub`. On a mismatch or failure the purpose fails.

### `bootstrap.ps1` (Windows PowerShell 5.1)

After the existing `.ssh` directory, `config` copy and pinned GitHub host-key line, and before
the `git ls-remote` check, bootstrap runs the per-purpose rules for both purposes. When it
generated `github_rsa` it prints `Register %USERPROFILE%\.ssh\github_rsa.pub at
https://github.com/settings/ssh/new, then re-run bootstrap.ps1` (`gh` is not installed yet).
The `ls-remote` check is unchanged except its refusal, which becomes `GitHub SSH check failed:
register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run`.
The tracked `.ssh/config` already offers `~/.ssh/github_rsa` first for `github.com`, then the
legacy `~/.ssh/github`, so a box that still holds the shared key keeps passing until phase 5.

### `setup_windows.ps1 -setup`: step `Initialize-SshUserKey`

A new step, run before `Install-AiConfig` (after `Set-GitConfigLink`). It:

1. Creates `%USERPROFILE%\.ssh` when absent, and copies the tracked `.ssh/config` to
   `%USERPROFILE%\.ssh\config` only when that file is absent (as bootstrap does; it never
   overwrites an operator's config).
2. Copies the tracked `.ssh/known_hosts_fleet` to `%USERPROFILE%\.ssh\known_hosts_fleet` when
   the destination is absent or its bytes differ, so `UserKnownHostsFile ~/.ssh/known_hosts
~/.ssh/known_hosts_fleet` verifies fleet hosts from Windows. This file is dotfiles-owned
   (it is a symlink to the tracked file on Linux and macOS).
3. Runs the per-purpose rules for both purposes.
4. Checks each `<purpose>_rsa` ACL with `Get-OpenSshAclSummary`: it fails the step unless every
   SID in its access rules is the current user's, `S-1-5-18` (SYSTEM) or `S-1-5-32-544`
   (Administrators). Windows ssh refuses a
   private key other principals can read; failing here names the cause instead of a later
   `Permission denied (publickey)`.
5. Registers `github_rsa.pub` on GitHub. If `gh` resolves and `gh ssh-key list` succeeds, it
   runs `gh ssh-key add <pub> --title "<name> <YYYY-MM-DD>"` unless the list already shows an
   authentication key with the same base64 body. If `gh` is absent or `gh ssh-key list` fails,
   it prints `gh auth login -s admin:public_key` and
   `then re-run, or add <pub> at https://github.com/settings/ssh/new` and does not fail the
   step. A failed `gh ssh-key add` fails the step.

`fleet_rsa.pub` takes effect once committed: `lib/ssh_authorized_keys.sh` and
`Get-OpenSshAdminKeyLine` already include every `keys/ssh/*.fleet.pub`, so the key reaches each
dotfiles machine's `authorized_keys` at its next `-t ssh-harden --stage keys` and cruncher's
`administrators_authorized_keys` at its next `-setup`. No render code changes.

`Install-AiConfig` still clones `git@github.com:brujack/ai-config`. Its clone failure message
becomes `git clone failed with exit code <n>: register %USERPROFILE%\.ssh\github_rsa.pub on
GitHub (see Initialize-SshUserKey), then re-run`.

### Seams and tests

Pester tests drive everything through seams, never the real profile, Program Files or `gh`:
`$script:DotfilesHomeOverride` (exists) for the profile, `$script:SshKeysRegistryOverride`
(exists) for `keys/ssh`, `$script:ComputerNameOverride` (exists) for the name, a new
`$script:SshKeygenPathOverride` for `ssh-keygen.exe`, and a thin `Invoke-Gh` wrapper for `gh`.
`bootstrap.ps1` gets the same through its existing seam pattern (`$script:BootstrapUserProfile`,
`$script:BootstrapProgramFiles`) plus a `$script:BootstrapRunKeygen` seam beside
`$script:BootstrapRunGit`.

## Requirements

- **R1.** `setup_windows.ps1 -setup` runs a step named `Initialize-SshUserKey` after `Set-GitConfigLink` and before `Install-AiConfig`.
- **R2.** The Windows machine name used for key comments, `gh` titles and registry files is `$env:COMPUTERNAME` in lower case followed by `-win` (`cruncher-win` on cruncher), in both `bootstrap.ps1` and `setup_windows.ps1`.
- **R3.** For each purpose `github` then `fleet`, when `%USERPROFILE%\.ssh\<purpose>_rsa` is absent and `keys\ssh\<name>.<purpose>.pub` is absent, both scripts run `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe -q -t rsa -b 4096 -N "" -f %USERPROFILE%\.ssh\<purpose>_rsa -C "bruce@<name> <purpose> <YYYY-MM-DD>"` by absolute path.
- **R4.** Neither script ever overwrites or deletes an existing `<purpose>_rsa` or `<purpose>_rsa.pub`.
- **R5.** When `<purpose>_rsa` is absent but `keys\ssh\<name>.<purpose>.pub` exists, both scripts generate nothing for that purpose and fail it with `keys/ssh/<name>.<purpose>.pub already exists; not generating; to rotate: git -C <checkout> rm keys/ssh/<name>.<purpose>.pub, then re-run`.
- **R6.** After generating a key, both scripts run `ssh-keygen.exe -y -P "" -f <key>` and fail that purpose unless it exits 0 and its first two fields equal the first two fields of `<key>.pub`.
- **R7.** When `keys\ssh\<name>.<purpose>.pub` is absent and `<purpose>_rsa.pub` exists, both scripts copy the `.pub` there and print `git -C <checkout> add keys/ssh/<name>.<purpose>.pub`; neither script runs `git commit` or `git push`.
- **R8.** `bootstrap.ps1` runs the per-purpose key steps after the pinned GitHub host-key line and before `git ls-remote`, and when it generated `github_rsa` in this run prints `Register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run bootstrap.ps1`.
- **R9.** `bootstrap.ps1`'s `ls-remote` refusal message is `GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run`; the check itself (Git's bundled `ssh.exe` by absolute path, `-o BatchMode=yes`, local `Continue`) is unchanged.
- **R10.** `Initialize-SshUserKey` creates `%USERPROFILE%\.ssh` when absent and copies the tracked `.ssh/config` to `%USERPROFILE%\.ssh\config` only when that file is absent.
- **R11.** `Initialize-SshUserKey` copies the tracked `.ssh/known_hosts_fleet` to `%USERPROFILE%\.ssh\known_hosts_fleet` when the destination is absent or its bytes differ, and leaves it untouched when the bytes are equal.
- **R12.** `Initialize-SshUserKey` fails unless every SID in each `<purpose>_rsa` ACL's access rules (the `Sid` list from `Get-OpenSshAclSummary`) is the current user's SID, `S-1-5-18` or `S-1-5-32-544`, naming the file and the extra SID in the error.
- **R13.** When `gh ssh-key list` succeeds, `Initialize-SshUserKey` runs `gh ssh-key add <%USERPROFILE%\.ssh\github_rsa.pub> --title "<name> <YYYY-MM-DD>"` only when no listed authentication key has the same base64 body, and a failed `gh ssh-key add` fails the step.
- **R14.** When `gh` does not resolve or `gh ssh-key list` fails, `Initialize-SshUserKey` prints `gh auth login -s admin:public_key` and `then re-run, or add <pub> at https://github.com/settings/ssh/new` and does not fail on that account.
- **R15.** `Install-AiConfig`'s clone failure message is `git clone failed with exit code <n>: register %USERPROFILE%\.ssh\github_rsa.pub on GitHub (see Initialize-SshUserKey), then re-run`.
- **R16.** Pester tests reach the profile, registry directory, computer name, `ssh-keygen.exe` and `gh` only through seams (`$script:DotfilesHomeOverride`, `$script:SshKeysRegistryOverride`, `$script:ComputerNameOverride`, a new `$script:SshKeygenPathOverride`, a new `Invoke-Gh` wrapper; in bootstrap `$script:BootstrapUserProfile`, `$script:BootstrapProgramFiles` and a new `$script:BootstrapRunKeygen`).
- **R17.** `powershell/README.md`'s fresh-box order replaces "copy the GitHub key to `%USERPROFILE%\.ssh\github`" with: run `bootstrap.ps1`, register the printed `github_rsa.pub` at https://github.com/settings/ssh/new, commit the two `keys/ssh/<name>.<purpose>.pub` files, re-run `bootstrap.ps1`.
- **V1.** On cruncher, `.\setup_windows.ps1 -setup` creates `github_rsa` and `fleet_rsa`, writes `keys\ssh\cruncher-win.github.pub` and `cruncher-win.fleet.pub`, and after `github_rsa.pub` is registered a re-run clones ai-config and passes `Install-AiConfig`, `Set-ClaudeConfig` and `Set-CursorConfig`.
- **V2.** From cruncher's PowerShell, `ssh -v -T git@github.com` authenticates with `github_rsa` and negotiates a post-quantum hybrid key exchange (`mlkem768x25519-sha256` or `sntrup761x25519-sha512`); the negotiated algorithm and client version go in the PR body.
- **V3.** After `cruncher-win.fleet.pub` is committed and `-t ssh-harden --stage keys` runs on claude, `ssh -i $HOME\.ssh\fleet_rsa -o IdentitiesOnly=yes claude true` from cruncher's PowerShell succeeds with host-key verification from `known_hosts_fleet`.
- **N1.** No private key is copied between machines or written anywhere except `%USERPROFILE%\.ssh`.
- **N2.** `Install-AiConfig` keeps cloning over SSH; no HTTPS clone of ai-config is added.
- **N3.** No change to `lib/ssh_authorized_keys.sh`, `lib/ssh_keys.sh` or `Get-OpenSshAdminKeyLine`.
- **N4.** Neither script overwrites an existing `%USERPROFILE%\.ssh\config`.
- **N5.** The legacy `~/.ssh/github` key is neither deleted nor revoked by this change.
