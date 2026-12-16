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

1. `<purpose>_rsa` exists: leave it unchanged, never overwrite.
2. `<purpose>_rsa` absent but `keys\ssh\<name>.<purpose>.pub` exists: refuse for that purpose
   with `keys/ssh/<name>.<purpose>.pub already exists; not generating`, plus the rotation hint
   (`git rm` the registry file, then re-run). This mirrors `_ssh_keys_generate`: a missing key
   with a registered `.pub` means a lost or moved key, not a fresh box.
3. Otherwise generate it: `ssh-keygen.exe -q -t rsa -b 4096 -N <empty> -f <key> -C "<comment>"`,
   then prove it: `ssh-keygen.exe -y -P <empty> -f <key>` must exit 0 and print the same type
   and base64 body as the `.pub`. On a failure or mismatch the purpose fails.
4. When `keys\ssh\<name>.<purpose>.pub` is absent from the checkout, print the registry
   instruction instead of writing the file (operator decision, 2026-12-16): the `.pub` line
   itself, and the command to add it from WSL,
   `cp /mnt/c/Users/<user>/.ssh/<purpose>_rsa.pub keys/ssh/<name>.<purpose>.pub`, to be committed
   from a Linux checkout with its hooks. Writing an untracked copy into the Windows checkout
   was rejected: once the same file is committed elsewhere, that checkout's `git pull` aborts
   with `untracked working tree files would be overwritten by merge` (reproduced in a scratch
   repo by two Step 8 lenses), and committing from the Windows HTTPS checkout runs no hooks.

**The empty passphrase is the one argument that differs between the two scripts.** Windows
PowerShell 5.1 drops an empty-string argument to a native command, so `-N ''` reaches
ssh-keygen as `-N -f <key>`, which fails with `Too many arguments.` (the trap
`setup_windows.ps1`'s `Invoke-OpenSshTool` already records for pwsh's Legacy mode). bootstrap
passes the two-character string `'""'`, which 5.1 hands to the process as an empty argv entry;
`setup_windows.ps1` passes `''` through a wrapper that sets `$PSNativeCommandArgumentPassing =
'Standard'`, where `'""'` would arrive as two literal quote characters. Mocked Pester cannot see
this, so a Windows CI test runs the real Git `ssh-keygen.exe` under 5.1 (R18).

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
4. Checks each `<purpose>_rsa` with `Get-OpenSshAclSummary`: it fails the step unless the
   owner and every SID holding an allow rule are the current user's SID, `S-1-5-18` (SYSTEM)
   or `S-1-5-32-544` (Administrators); deny rules are ignored. The check protects Windows'
   own ssh (`C:\Windows\System32\OpenSSH`, and Win32-OpenSSH 10.4 on cruncher), which refuses
   such a key; Git's bundled msys ssh, which the ai-config clone uses, does not read Windows
   ACLs. It names the cause instead of a later `UNPROTECTED PRIVATE KEY FILE`.
5. Registers `github_rsa.pub` on GitHub. If `gh` resolves and `gh ssh-key list` succeeds, it
   runs `gh ssh-key add <pub> --title "<name> <YYYY-MM-DD>"` unless the list already shows an
   authentication key with the same base64 body. If `gh` is absent or `gh ssh-key list` fails,
   it prints `gh auth login -s admin:public_key` and
   `then re-run, or add <pub> at https://github.com/settings/ssh/new` only in the run that
   generated `github_rsa`, and never fails on that account; a later run prints nothing, since
   the default `gh auth login` scopes lack `read:public_key` and the hint would repeat forever
   after a web-UI registration. A failed `gh ssh-key add` fails the step.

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
`$script:SshKeygenPathOverride` for `ssh-keygen.exe` (called through a new `Invoke-SshKeygen`
wrapper that sets `Standard` argument passing), and a thin `Invoke-Gh` wrapper for `gh`.
`bootstrap.ps1` gets the same through its existing seam pattern (`$script:BootstrapUserProfile`,
`$script:BootstrapProgramFiles`) plus a `$script:BootstrapRunKeygen` seam beside
`$script:BootstrapRunGit`.

### Rejected: key creation in `bootstrap.ps1` only

A Step 8 lens proposed one implementation, in bootstrap, with cruncher re-running
`bootstrap.ps1`. Rejected: bootstrap runs `choco install powershell-core` unconditionally, which
on cruncher (pwsh from the Microsoft Store) would install a second pwsh beside it (an existing
Backlog row). Until that row is fixed, `-setup` is the only safe re-entry point on a box that
is past bootstrap.

## Requirements

- **R1.** `setup_windows.ps1 -setup` runs a step named `Initialize-SshUserKey` after `Set-GitConfigLink` and before `Install-AiConfig`.
- **R2.** The Windows machine name used for key comments, `gh` titles and registry files is `$env:COMPUTERNAME` in lower case followed by `-win` (`cruncher-win` on cruncher), in both `bootstrap.ps1` and `setup_windows.ps1`.
- **R3.** For each purpose `github` then `fleet`, when `%USERPROFILE%\.ssh\<purpose>_rsa` is absent and `keys\ssh\<name>.<purpose>.pub` is absent, both scripts run `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe -q -t rsa -b 4096 -N <empty> -f %USERPROFILE%\.ssh\<purpose>_rsa -C "bruce@<name> <purpose> <YYYY-MM-DD>"` by absolute path, where `<empty>` is the PowerShell argument `'""'` in `bootstrap.ps1` and `''` (with `$PSNativeCommandArgumentPassing = 'Standard'`) in `setup_windows.ps1`.
- **R4.** Neither script ever overwrites or deletes an existing `<purpose>_rsa` or `<purpose>_rsa.pub`.
- **R5.** When `<purpose>_rsa` is absent but `keys\ssh\<name>.<purpose>.pub` exists, both scripts generate nothing for that purpose and fail it with `keys/ssh/<name>.<purpose>.pub already exists; not generating; to rotate: git -C <checkout> rm keys/ssh/<name>.<purpose>.pub, then re-run`.
- **R6.** After generating a key, both scripts run `ssh-keygen.exe -y -P <empty> -f <key>` (same `<empty>` forms as R3) and fail that purpose unless it exits 0 and its first two fields equal the first two fields of `<key>.pub`.
- **R7.** When `keys\ssh\<name>.<purpose>.pub` is absent from the checkout and `<purpose>_rsa.pub` exists, both scripts print the `.pub` line and `cp /mnt/c/Users/<user>/.ssh/<purpose>_rsa.pub keys/ssh/<name>.<purpose>.pub` (`<user>` from `$env:USERNAME`); neither script writes any file under `keys\ssh` or runs a git command that changes the checkout or a remote.
- **R8.** `bootstrap.ps1` runs the per-purpose key steps after the pinned GitHub host-key line and before `git ls-remote`, and when it generated `github_rsa` in this run prints `Register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run bootstrap.ps1`.
- **R9.** `bootstrap.ps1`'s `ls-remote` refusal message is `GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run`; the check itself (Git's bundled `ssh.exe` by absolute path, `-o BatchMode=yes`, local `Continue`) is unchanged.
- **R10.** `Initialize-SshUserKey` creates `%USERPROFILE%\.ssh` when absent and copies the tracked `.ssh/config` to `%USERPROFILE%\.ssh\config` only when that file is absent.
- **R11.** `Initialize-SshUserKey` copies the tracked `.ssh/known_hosts_fleet` to `%USERPROFILE%\.ssh\known_hosts_fleet` when the destination is absent or its bytes differ, and leaves it untouched when the bytes are equal.
- **R12.** `Initialize-SshUserKey` fails unless, for each `<purpose>_rsa`, the owner and every SID holding an allow rule (from `Get-OpenSshAclSummary`, extended to report allow-rule SIDs) are the current user's SID, `S-1-5-18` or `S-1-5-32-544`, ignoring deny rules, naming the file and the offending SID in the error.
- **R13.** When `gh ssh-key list` succeeds, `Initialize-SshUserKey` runs `gh ssh-key add <%USERPROFILE%\.ssh\github_rsa.pub> --title "<name> <YYYY-MM-DD>"` only when no listed authentication key has the same base64 body, and a failed `gh ssh-key add` fails the step.
- **R14.** When `gh` does not resolve or `gh ssh-key list` fails, `Initialize-SshUserKey` does not fail on that account, and prints `gh auth login -s admin:public_key` and `then re-run, or add <pub> at https://github.com/settings/ssh/new` only in a run that generated `github_rsa`.
- **R15.** `Install-AiConfig`'s clone failure message is `git clone failed with exit code <n>: register %USERPROFILE%\.ssh\github_rsa.pub on GitHub (see Initialize-SshUserKey), then re-run`.
- **R16.** Pester tests reach the profile, registry directory, computer name, `ssh-keygen.exe` and `gh` only through seams (`$script:DotfilesHomeOverride`, `$script:SshKeysRegistryOverride`, `$script:ComputerNameOverride`, a new `$script:SshKeygenPathOverride`, a new `Invoke-Gh` wrapper; in bootstrap `$script:BootstrapUserProfile`, `$script:BootstrapProgramFiles` and a new `$script:BootstrapRunKeygen`).
- **R17.** `powershell/README.md`'s fresh-box order replaces "copy the GitHub key to `%USERPROFILE%\.ssh\github`" with: run `bootstrap.ps1`, register the printed `github_rsa.pub` at https://github.com/settings/ssh/new, re-run `bootstrap.ps1`; and, separately, add the two printed `keys/ssh/<name>.<purpose>.pub` files from WSL or a Linux checkout and commit them there.
- **R18.** The `powershell-windows` CI job's Windows PowerShell 5.1 step runs one test that calls bootstrap's real `$script:BootstrapRunKeygen` against `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe` into `TestDrive`, and asserts the key file exists and the `-y -P '""'` output's first two fields equal the `.pub`'s.
- **V1.** On cruncher, `.\setup_windows.ps1 -setup` creates `github_rsa` and `fleet_rsa`, writes `keys\ssh\cruncher-win.github.pub` and `cruncher-win.fleet.pub`, and after `github_rsa.pub` is registered a re-run clones ai-config and passes `Install-AiConfig`, `Set-ClaudeConfig` and `Set-CursorConfig`.
- **V2.** On cruncher, `& "$env:ProgramFiles\Git\usr\bin\ssh.exe" -v -T git@github.com` (the client `git clone` uses) shows authentication with `github_rsa` in its `Offering`/`Server accepts key` lines and a post-quantum hybrid `kex: algorithm:` (`mlkem768x25519-sha256`, or `sntrup761x25519-sha512` with or without `@openssh.com`); the algorithm and client version go in the PR body.
- **V3.** After `cruncher-win.fleet.pub` is committed and `-t ssh-harden --stage keys` runs on claude, `ssh -i $HOME\.ssh\fleet_rsa -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=~/.ssh/known_hosts_fleet claude true` from cruncher's PowerShell exits 0.
- **N1.** No private key is copied between machines or written anywhere except `%USERPROFILE%\.ssh`.
- **N2.** `Install-AiConfig` keeps cloning over SSH; no HTTPS clone of ai-config is added.
- **N3.** No change to `lib/ssh_authorized_keys.sh`, `lib/ssh_keys.sh` or `Get-OpenSshAdminKeyLine`.
- **N4.** Neither script overwrites an existing `%USERPROFILE%\.ssh\config`.
- **N5.** The legacy `~/.ssh/github` key is neither deleted nor revoked by this change.

## Multi-Lens Review

Reviewed at commit: `455fe813` (Step 7 self-review commit, before Step 8 dispatch)

### Goal-Fit

Finding: (1) V2 measured `ssh` from PATH (System32 or Win32-OpenSSH), not Git's bundled
`usr\bin\ssh.exe` that `Install-AiConfig`'s bare `git clone` uses, and omitted the
`@openssh.com` suffix of in-box 9.5's `sntrup761x25519-sha512`. (2) `fleet` has no named
consumer in the problem statement and adds a no-passphrase key every dotfiles host accepts.
(3) Simpler path: one implementation in `bootstrap.ps1`, cruncher re-running it.
Assumption: Git's bundled ssh, invoked by a bare `git` on cruncher, resolves `~` to
`%USERPROFILE%` and reads `%USERPROFILE%\.ssh\config`; refuted if `$env:HOME` is set elsewhere
or a system gitconfig sets `core.sshCommand`. Settled on cruncher by `echo $env:HOME`,
`git config --show-origin --get core.sshCommand` and Git's `ssh.exe -G github.com`.
Disposition: (1) Addressed: V2 names Git's `ssh.exe` and both algorithm spellings. (2)
Accepted, operator 2026-12-16: "keep". (3) Accepted, reason: bootstrap's unconditional
`choco install powershell-core` would add a second pwsh on cruncher (section "Rejected").
Assumption: pending the operator's cruncher measurement.

### Ergonomics

Finding: (1) Windows PowerShell 5.1 drops `-N ""`/`-P ""`, so bootstrap's key generation fails
on every fresh box, invisible to stubbed Pester. (2) An untracked registry `.pub` in the
Windows HTTPS checkout blocks its next `git pull` once committed elsewhere (reproduced), and
committing from Windows runs no hooks. (3) The `gh auth login` hint repeats on every run.
(4) V1 and V3 can pass without the mechanism.
Assumption: the registry `.pub` is committed from the Windows checkout; settled by the
operator's choice of commit point.
Disposition: (1) Addressed: per-script empty-argument forms (R3, R6) and a real-binary 5.1
CI test (R18). (2) Addressed, operator 2026-12-16 chose (a): print the `.pub` and the WSL copy
command, never write into the checkout (R7, R17). (3) Addressed: hint only in the generating
run (R14). (4) Addressed for V3 (strict host checking against `known_hosts_fleet`); V1 runs
once on cruncher, whose `.ssh` holds only `known_hosts` today.

### Risk

Finding: (1) Same 5.1 empty-argument defect as Ergonomics (1). (2) Same registry/pull defect.
(3) R12 never checked the owner, and its SID list included deny and zero-rights rules; it
guards Windows' ssh only, not Git's msys ssh. (4) V3 passes with R11 inert.
Assumption: Git's msys `ssh-keygen.exe` from an elevated session writes a key whose ACL R12
and Win32-OpenSSH accept (Git mounts `noacl`); settled on cruncher by generating a scratch key
and reading `icacls` and Win32 `ssh-keygen -y`.
Disposition: (1)(2)(4) Addressed as above. (3) Addressed: R12 checks the owner and allow-rule
SIDs only, and the design states its scope. Assumption: pending the operator's cruncher
measurement.

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.
