# Native-Windows per-machine ssh keys (cruncher-win)

- **Status:** Approved
- **Approved:** 2026-12-16, operator: "yes"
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

1. `<purpose>_rsa` exists: leave it unchanged and never overwrite it, but verify it every run
   before anything uses its `.pub` (a port of `lib/ssh_keys.sh`'s `_ssh_keys_verify_pub` and
   the comparison in `_ssh_keys_registry_copy`):
   - the native-free format and cipher check of step 3: a file without the `OPENSSH PRIVATE
     KEY` armour or the `openssh-key-v1` magic fails with `<key> is not an openssh-key-v1 key`;
     a cipher other than `none` fails with `<key> is encrypted (cipher <name>); delete it and
     its .pub by hand, rotate keys/ssh/<name>.<purpose>.pub as below, then re-run`;
   - the `-y` derivation of step 3: a failure, or a `.pub` that is absent or whose first two
     fields differ from the derived key, fails with `<key>.pub is missing or does not match its
     private key; rewrite it with ssh-keygen -y -f <key>, then re-run`;
   - when `keys\ssh\<name>.<purpose>.pub` exists, its first two fields must equal the derived
     key's, or the purpose fails with the rotation text of rule 2. This catches a registry file
     copied from the wrong machine (for example WSL's own `github_rsa.pub`), which
     `ssh_key_registry.bats` cannot, since it checks key strength only.
   Every later step (registry instruction, GitHub upload) runs only for a purpose that passed,
   so the `.pub` it names is proven to be this key's. R4: the script never deletes or rewrites
   a key or `.pub`.
2. `<purpose>_rsa` absent but `keys\ssh\<name>.<purpose>.pub` exists: refuse for that purpose
   (a missing key with a registered `.pub` means a lost or moved key, not a fresh box, as in
   `_ssh_keys_generate`). The message names the rotation in the order that keeps the Windows
   checkout pullable: remove and commit the registry file from a Linux or WSL checkout, pull
   the Windows checkout, delete the old key at https://github.com/settings/keys (for
   `github`), then re-run.
3. Otherwise, if `<purpose>_rsa.pub` exists without its private key, fail the purpose with
   `<key>.pub exists without its private key; move it aside, then re-run` (ssh-keygen would
   silently replace it, measured on OpenSSH 10.2p1). Otherwise generate it: `ssh-keygen.exe -q -t rsa -b 4096 -N <empty> -f <key> -C "<comment>"`,
   then prove it two ways. First, independently of argument passing, PowerShell reads the key
   file, base64-decodes the body between the `OPENSSH PRIVATE KEY` armour lines, checks the
   `openssh-key-v1` magic and requires the cipher name (the first length-prefixed string after
   it) to be `none`; a key encrypted by a mangled `-N` argument has `aes256-ctr` there. Second,
   `ssh-keygen.exe -y -P <empty> -f <key>` (in bootstrap, inside the same `Legacy` scriptblock)
   must exit 0 and print the same type and base64 body as the `.pub`. On a failure or mismatch the purpose fails.
4. When `keys\ssh\<name>.<purpose>.pub` is absent from the checkout, print the registry
   instruction instead of writing the file (operator decision, 2026-12-16): the `.pub` line
   itself, and the command to add it, run from the root of the WSL dotfiles checkout,
   `install -m 644 "$(wslpath -u '<$env:USERPROFILE>')/.ssh/<purpose>_rsa.pub" keys/ssh/<name>.<purpose>.pub`
   (WSL resolves the drive, the automount root and any space in the profile name, which can
   differ from `$env:USERNAME`; `install -m 644` because drvfs files read as 0777 and `cp`
   would give git mode 100755 where every registry file is 100644), to be committed from a
   Linux checkout with its hooks. The instruction repeats on each run until the Windows checkout is pulled,
   since neither `-setup` nor `-update` pulls dotfiles. Writing an untracked copy into the Windows checkout
   was rejected: once the same file is committed elsewhere, that checkout's `git pull` aborts
   with `untracked working tree files would be overwritten by merge` (reproduced in a scratch
   repo by two Step 8 lenses), and committing from the Windows HTTPS checkout runs no hooks.

**The empty passphrase is the one argument that differs between the two scripts.** Windows
PowerShell 5.1 drops an empty-string argument to a native command, so `-N ''` reaches
ssh-keygen as `-N -f <key>`, which fails with `Too many arguments.` (the trap
`setup_windows.ps1`'s `Invoke-OpenSshTool` already records for pwsh's Legacy mode). bootstrap
passes the two-character string `'""'` from a keygen scriptblock that sets
`$PSNativeCommandArgumentPassing = 'Legacy'`: under Legacy (pwsh) and under 5.1 (which ignores
the variable) `'""'` becomes an empty argv entry, while under pwsh's default `Windows` or
`Standard` mode it would arrive as two literal quote characters and encrypt the key with the
passphrase `""` (measured on pwsh 7.7.1 by a Step 8 lens: `ssh-keygen -N '""'` exits 0, the
cipher reads `aes256-ctr`, and `-y -P '""'` still succeeds). bootstrap carries no edition guard,
and cruncher has a Store pwsh, so it can be run from either edition. `setup_windows.ps1` (pwsh
only; it refuses Desktop) passes `''` through a wrapper that sets `Standard`. The cipher-name
check in step 3 is what catches a wrong form, because the `-y` proof receives the same
mangling as the generation. Mocked Pester cannot see any of this, so a Windows CI test runs
the real Git `ssh-keygen.exe` under 5.1 (R18).

**A failed purpose does not stop the other.** Each purpose runs its rules inside its own
`try`/`catch` (`Invoke-Step` runs the step under `$ErrorActionPreference = 'Stop'`, so without
it the first error would end the step). A purpose that failed in this run, or whose key is
absent, is skipped by the registry instruction (step 4), the GitHub registration and the ACL
check. The order in `-setup` is: both purposes, then GitHub registration, then the ACL check,
then one throw listing every failure. bootstrap reports every failed purpose and returns 1
before `ls-remote`.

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
4. Registers `github_rsa.pub` on GitHub. If `gh` resolves and `gh ssh-key list` succeeds, it
   runs `gh ssh-key add <pub> --title "<name> <YYYY-MM-DD>"` unless the list already shows an
   authentication key with the same base64 body. If `gh` is absent or `gh ssh-key list` fails,
   it prints `gh auth login -s admin:public_key` and
   `then re-run, or add <pub> at https://github.com/settings/ssh/new` only in the run that
   generated `github_rsa`, and never fails on that account; a later run prints nothing, since
   the default `gh auth login` scopes lack `read:public_key` and the hint would repeat forever
   after a web-UI registration. A failed `gh ssh-key add` fails the step.
5. Last, checks each `<purpose>_rsa` with `Get-OpenSshAclSummary`: it fails the step unless the
   owner and every SID holding an allow rule are the current user's SID, `S-1-5-18` (SYSTEM)
   or `S-1-5-32-544` (Administrators); deny rules are ignored. The check protects Windows'
   own ssh (`C:\Windows\System32\OpenSSH`, and Win32-OpenSSH 10.4 on cruncher), which refuses
   such a key; Git's bundled msys ssh, which the ai-config clone uses, does not read Windows
   ACLs, so the check runs after registration and never blocks it. Its error names the
   offending SID and the repair commands (R12 as amended: `/setowner` when the owner offends,
   then `/inheritance:r /grant:r "<user>:F"`, then `/remove:g *<sid>` per offending allow SID),
   which change the ACL only, not the key (R4).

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

### Deliberate departure: GitHub before the registry

`lib/ssh_keys.sh` keeps the rule that the registry holds every key GitHub holds, and offers
no manual add for a key not yet in the registry. This design registers `github_rsa` on GitHub
(bootstrap through the web UI, R13 through `gh`) before `keys/ssh/<name>.github.pub` exists,
because a fresh Windows box needs GitHub before it has WSL or a Linux checkout to commit from.
The registry instruction (rule 4) repeats on every run until the file is committed and pulled,
which is the follow-up; rule 1's registry comparison then binds the file to the key.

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
- **R4.** Neither script ever overwrites, rewrites or deletes an existing `<purpose>_rsa` or `<purpose>_rsa.pub`; when `<purpose>_rsa.pub` exists without `<purpose>_rsa`, both scripts generate nothing for that purpose and fail it with `<key>.pub exists without its private key; move it aside, then re-run`.
- **R5.** When `<purpose>_rsa` is absent but `keys\ssh\<name>.<purpose>.pub` exists, both scripts generate nothing for that purpose and fail it with `keys/ssh/<name>.<purpose>.pub already exists; not generating; to rotate: git rm and commit keys/ssh/<name>.<purpose>.pub from a Linux or WSL checkout, git pull this checkout, delete the old key at https://github.com/settings/keys, then re-run` (the GitHub sentence only for `github`).
- **R6.** On every run, for each key that exists or was just generated, both scripts run `ssh-keygen.exe -y -P <empty> -f <key>` (same `<empty>` forms as R3; in bootstrap inside `$script:BootstrapRunKeygen`) and fail that purpose with `<key>.pub is missing or does not match its private key; rewrite it with ssh-keygen -y -f <key>, then re-run` unless it exits 0 and its first two fields equal the first two fields of an existing `<key>.pub`, and unless the key file's `openssh-key-v1` cipher name, read by PowerShell from the base64 body without any native call, is `none`.
- **R7.** When `keys\ssh\<name>.<purpose>.pub` is absent from the checkout and `<purpose>_rsa.pub` exists, both scripts print the `.pub` line and, to run from the root of the WSL dotfiles checkout, `install -m 644 "$(wslpath -u '<$env:USERPROFILE>')/.ssh/<purpose>_rsa.pub" keys/ssh/<name>.<purpose>.pub`, skipping any purpose that failed in this run or whose `.pub` is absent; neither script writes any file under `keys\ssh` or runs a git command that changes the checkout or a remote.
- **R8.** `bootstrap.ps1` runs the per-purpose key steps after the pinned GitHub host-key line and before `git ls-remote`, and when it generated `github_rsa` in this run prints `Register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run bootstrap.ps1`.
- **R9.** `bootstrap.ps1`'s `ls-remote` refusal message is `GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run`; the check itself (Git's bundled `ssh.exe` by absolute path, `-o BatchMode=yes`, local `Continue`) is unchanged.
- **R10.** `Initialize-SshUserKey` creates `%USERPROFILE%\.ssh` when absent and copies the tracked `.ssh/config` to `%USERPROFILE%\.ssh\config` only when that file is absent.
- **R11.** `Initialize-SshUserKey` copies the tracked `.ssh/known_hosts_fleet` to `%USERPROFILE%\.ssh\known_hosts_fleet` when the destination is absent or its bytes differ, and leaves it untouched when the bytes are equal.
- **R12.** After the GitHub registration, `Initialize-SshUserKey` checks each existing key that did not fail this run, and fails unless, for each `<purpose>_rsa`, the owner and every SID holding an allow rule (from `Get-OpenSshAclSummary`, extended to report allow-rule SIDs) are the current user's SID, `S-1-5-18` or `S-1-5-32-544`, ignoring deny rules, naming the file, the offending SID and the repair `icacls <key> /inheritance:r /grant:r "<user>:F"` in the error.
- **R13.** When `github` did not fail this run, `github_rsa.pub` exists and `gh ssh-key list` succeeds, `Initialize-SshUserKey` runs `gh ssh-key add <%USERPROFILE%\.ssh\github_rsa.pub> --title "<name> <YYYY-MM-DD>"` only when no listed authentication key has the same base64 body, and a failed `gh ssh-key add` fails the step.
- **R14.** When `gh` does not resolve or `gh ssh-key list` fails, `Initialize-SshUserKey` does not fail on that account, and prints `gh auth login -s admin:public_key` and `then re-run, or add <pub> at https://github.com/settings/ssh/new` only in a run that generated `github_rsa`.
- **R15.** `Install-AiConfig`'s clone failure message is `git clone failed with exit code <n>: register %USERPROFILE%\.ssh\github_rsa.pub on GitHub (see Initialize-SshUserKey), then re-run`.
- **R16.** Pester tests reach the profile, registry directory, computer name, `ssh-keygen.exe` and `gh` only through seams (`$script:DotfilesHomeOverride`, `$script:SshKeysRegistryOverride`, `$script:ComputerNameOverride`, a new `$script:SshKeygenPathOverride`, a new `Invoke-Gh` wrapper; in bootstrap `$script:BootstrapUserProfile`, `$script:BootstrapProgramFiles` and a new `$script:BootstrapRunKeygen`).
- **R17.** `powershell/README.md`'s fresh-box order replaces "copy the GitHub key to `%USERPROFILE%\.ssh\github`" with: run `bootstrap.ps1`, register the printed `github_rsa.pub` at https://github.com/settings/ssh/new, re-run `bootstrap.ps1`; and, separately, add the two printed `keys/ssh/<name>.<purpose>.pub` files from WSL or a Linux checkout, commit them there, and `git pull` the Windows checkout (the instruction repeats on every run until it does).
- **R18.** The `powershell-windows` CI job's Windows PowerShell 5.1 step runs one test that calls bootstrap's real `$script:BootstrapRunKeygen` against `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe` into `TestDrive`, and asserts the key file exists and its `openssh-key-v1` cipher name is `none`. The test is skipped only off Windows, with `-Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')` (the file's existing guard) or an equivalent that never skips by edition, so the pwsh `powershell-windows` step runs it too; both Windows steps fail unless this test is reported as passed by name, not skipped, so bootstrap's argument form is proven under both editions. The pwsh step also runs one real-binary test of `setup_windows.ps1`'s `Invoke-SshKeygen` (`''` under `Standard`) against the same `ssh-keygen.exe`, asserting cipher `none`.
- **R19.** `$script:BootstrapRunKeygen` sets `$PSNativeCommandArgumentPassing = 'Legacy'` in its own scope before calling ssh-keygen.
- **R20.** Each purpose runs in its own `try`/`catch`; when one fails, both scripts still run the other purpose's rules and report every failed purpose. bootstrap then returns 1 before `git ls-remote`; `Initialize-SshUserKey` runs, in order, both purposes, the GitHub registration (R13), the ACL check (R12), and then throws once listing every failure.
- **R21.** On every run, for each existing `<purpose>_rsa`, both scripts read it in PowerShell (no native call) and fail that purpose with `<key> is not an openssh-key-v1 key` when the `OPENSSH PRIVATE KEY` armour or the `openssh-key-v1` magic is missing, and with `<key> is encrypted (cipher <name>); delete it and its .pub by hand, rotate keys/ssh/<name>.<purpose>.pub, then re-run` when its cipher name is not `none`.
- **R22.** On every run, when `keys\ssh\<name>.<purpose>.pub` exists, both scripts fail that purpose with R5's rotation message unless its first two fields equal the first two fields of the key derived by R6; a Pester case puts a foreign key in the registry file and asserts the purpose fails.
- **R23.** The registry instruction (R7), the GitHub registration (R13) and the ACL check (R12) run only for a purpose that passed R4, R6, R21 and R22 in this run.
- **V1.** On cruncher, whose `%USERPROFILE%\.ssh` holds only `known_hosts` before the run, `.\setup_windows.ps1 -setup` creates `github_rsa` and `fleet_rsa` and prints both `.pub` lines and `cp` commands without writing under `keys\ssh`; after the operator commits `keys/ssh/cruncher-win.{github,fleet}.pub` from WSL and `github_rsa.pub` is registered, a re-run clones ai-config and passes `Install-AiConfig`, `Set-ClaudeConfig` and `Set-CursorConfig`.
- **V2.** On cruncher, `& "$env:ProgramFiles\Git\usr\bin\ssh.exe" -v -T git@github.com` (the client `git clone` uses) shows authentication with `github_rsa` in its `Offering`/`Server accepts key` lines and a post-quantum hybrid `kex: algorithm:` (`mlkem768x25519-sha256`, or `sntrup761x25519-sha512` with or without `@openssh.com`); the algorithm and client version go in the PR body.
- **V3.** After `cruncher-win.fleet.pub` is committed and `-t ssh-harden --stage keys` runs on claude, `ssh -i $HOME\.ssh\fleet_rsa -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=~/.ssh/known_hosts_fleet bruce@claude true` from cruncher's PowerShell exits 0 (`bruce@` explicit: the `.ssh/config` blocks that set `User` for claude use `Match exec "uname ..."`, which Windows ssh cannot run).
- **N1.** No private key is copied between machines or written anywhere except `%USERPROFILE%\.ssh`.
- **N2.** `Install-AiConfig` keeps cloning over SSH; no HTTPS clone of ai-config is added.
- **N3.** No change to `lib/ssh_authorized_keys.sh`, `lib/ssh_keys.sh` or `Get-OpenSshAdminKeyLine`.
- **N4.** Neither script overwrites an existing `%USERPROFILE%\.ssh\config`.
- **N5.** The legacy `~/.ssh/github` key is neither deleted nor revoked by this change.

## Amendments

- N1 -> No per-machine private key (`github_rsa`, `fleet_rsa`) is copied between machines or written anywhere except `%USERPROFILE%\.ssh`; throwaway keys a test generates in Pester's `TestDrive` are outside this non-goal. — plan non-goal check 2026-12-16: the RealKeygen tests write a real throwaway key to `TestDrive`.
- R8 -> `bootstrap.ps1` runs the per-purpose key steps after the pinned GitHub host-key line and before `git ls-remote`, and when it generated `github_rsa` in this run and that key passed R6, R21 and R22, prints `Register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run bootstrap.ps1`. — Task 3 spec review 2026-12-16: telling the operator to register a key that just failed its own checks would register a bad key; matches R23's rule that later steps run only for a passing purpose.
- R12 -> After the GitHub registration, `Initialize-SshUserKey` checks each existing key that did not fail this run, and fails unless, for each `<purpose>_rsa`, the owner and every SID holding an allow rule (from `Get-OpenSshAclSummary`, extended to report allow-rule SIDs) are the current user's SID, `S-1-5-18` or `S-1-5-32-544`, ignoring deny rules, naming the file, each offending SID and the repair commands in the error: `icacls <key> /setowner "<user>"` when the owner offends, then `icacls <key> /inheritance:r /grant:r "<user>:F"`, then `icacls <key> /remove:g *<sid>` for each offending allow SID. — Task 2 code review 2026-12-16: `/inheritance:r /grant:r` alone changes neither a wrong owner nor an explicit (non-inherited) allow entry such as Everyone, so the single command could not repair either case R12 detects.
- finding R16 (2026-12-16, reviewer A): DIFFERS — setup_windows tests use the named seams, but bootstrap.Tests.ps1 reaches the computer name by assigning $env:COMPUTERNAME directly (BeforeEach 'CRUNCHER' and the Get-BootstrapSshKeyName test) because bootstrap's Get-BootstrapSshKeyName has no seam, so the computer name is not reached only through a seam in bootstrap tests.
- R16 -> Pester tests reach the profile, registry directory, computer name, `ssh-keygen.exe` and `gh` only through seams (`$script:DotfilesHomeOverride`, `$script:SshKeysRegistryOverride`, `$script:ComputerNameOverride`, a new `$script:SshKeygenPathOverride`, a new `Invoke-Gh` wrapper; in bootstrap `$script:BootstrapUserProfile`, `$script:BootstrapProgramFiles` and a new `$script:BootstrapRunKeygen`), except that bootstrap's tests set `$env:COMPUTERNAME` directly, saved before and restored after each test, because bootstrap reads the computer name from the environment and carries no seam for it; the Windows-only RealKeygen tests call the real Git `ssh-keygen.exe` into `TestDrive`. — spec alignment 2026-12-16: built this way; the environment variable is restored per test, and a real-binary test is what R18 requires.
- finding R17 (2026-12-16, reviewer A): DIFFERS — README replaces the old copy-the-key step with run bootstrap, register github_rsa.pub, re-run, and the repeating registry instruction, but tells the operator to run the install lines 'from the root of the WSL dotfiles checkout' only, omitting the required 'from WSL or a Linux checkout' alternative.
- R17 -> `powershell/README.md`'s fresh-box order replaces "copy the GitHub key to `%USERPROFILE%\.ssh\github`" with: run `bootstrap.ps1`, register the printed `github_rsa.pub` at https://github.com/settings/ssh/new, re-run `bootstrap.ps1`; and, separately, run the printed `install -m 644 …` lines from the root of the WSL dotfiles checkout, commit there, and `git pull` the Windows checkout (the instruction repeats on every run until it does). — spec alignment 2026-12-16: the printed line uses `wslpath`, so it runs only in WSL; "or a Linux checkout" was unrunnable advice.
- finding R18 (2026-12-16, reviewer both): DIFFERS — Both real-binary tests exist with the Win32NT -Skip guard, but the CI gates (ci.yml:484-490 pwsh, :506-507 5.1) check counts by -Tag RealKeygen (PassedCount >= 2 or >= 1, SkippedCount 0), not that the bootstrap test is reported as passed by name as the requirement states.
- R18 -> The `powershell-windows` CI job's Windows PowerShell 5.1 step runs one test that calls bootstrap's real `$script:BootstrapRunKeygen` against `$env:ProgramFiles\Git\usr\bin\ssh-keygen.exe` into `TestDrive`, and asserts the key file exists and its `openssh-key-v1` cipher name is `none`. The test is skipped only off Windows, with `-Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')` (the file's existing guard) or an equivalent that never skips by edition, so the pwsh `powershell-windows` step runs it too. The real-binary tests carry `-Tag RealKeygen`; the 5.1 step fails unless the `RealKeygen` run of `bootstrap.Tests.ps1` reports at least 1 passed and 0 skipped, and a pwsh step fails unless the `RealKeygen` run of both test files reports at least 2 passed and 0 skipped. The pwsh step's second test is a real-binary test of `setup_windows.ps1`'s `Invoke-SshKeygen` (`''` under `Standard`) against the same `ssh-keygen.exe`, asserting cipher `none`. — spec alignment 2026-12-16: the tag names exactly these two tests, so a passed-and-not-skipped count over the tag proves the same thing as a by-name check.
- finding N3 (2026-12-16, reviewer both): VIOLATED — Get-OpenSshAdminKeyLine's body is edited to call the new Get-SshKeysRegistryPath helper; behaviour-equivalent, but N3 says no change to that function.
- N3 -> No change to `lib/ssh_authorized_keys.sh`, `lib/ssh_keys.sh`, or the set of keys `Get-OpenSshAdminKeyLine` renders; its registry-path lookup may move into a shared helper. — spec alignment 2026-12-16: `Get-OpenSshAdminKeyLine` now reads the registry path from `Get-SshKeysRegistryPath`, which `Initialize-SshUserKey` also uses; same seam, same default, same keys.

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
Assumption: open; settled by the cruncher measurement or Phase 2's first Windows run.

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
SIDs only, and the design states its scope. Assumption: open; settled by the cruncher measurement or Phase 2's first Windows run.

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

### Round 2 (all three lenses, re-run on `852b1698`)

Goal-fit, Ergonomics and Risk each found that the round-1 revision left V1 contradicting R7
(V1 still said `-setup` writes the registry files), and that R6's `-y -P <empty>` proof shares
the generation's argument form, so a key encrypted with the literal passphrase `""` (bootstrap
run from pwsh, whose default `Windows` mode passes `'""'` verbatim; measured on pwsh 7.7.1)
passes R6 and R18. Ergonomics also found R5's rotation hint sends the operator back into the
Windows checkout and omits deleting the old GitHub key; two lenses found R7's `cp` path built
from `$env:USERNAME` instead of `%USERPROFILE%`; Risk found "fail that purpose" undefined and
the R12 check placed before, and so blocking, the GitHub registration, with no repair path.
Assumption (Goal-fit, Ergonomics, unchanged from round 1): Git's bundled ssh resolves `~` to
`%USERPROFILE%` with no `HOME`, `GIT_SSH` or `core.sshCommand` override; still unmeasured.
Assumption (Risk): under 5.1 Git's msys2 runtime turns `""` into one empty argv entry; settled by
R18's real-binary test, which now checks the cipher name.
Revision (commit after `852b1698`, "revise ... round 2"): V1 prints instead of writes; R6 adds a cipher-name `none` check read
by PowerShell; R19 forces `Legacy` passing in bootstrap's keygen scriptblock; R18 runs the real
binary under both editions; R5 names the Linux-side rotation and GitHub deletion; R7 derives the
WSL path from `%USERPROFILE%`; R20 defines per-purpose failure; R12 runs last and names an
`icacls` repair.
Disposition: Accepted, operator 2026-12-16: "yes".

### Round 3 (Risk, scoped to the round-2 diff `852b1698..4b5caeb9`)

Finding: probes confirmed the cipher-name parse (`-N ''` reads `none`, `-N '""'` under Standard
reads `aes256-ctr`) and R19's scriptblock-local `Legacy` (printf shows `[a][][b]`, caller
unchanged). Defects in the revision: (1) the cipher check ran only on generation, so an
encrypted key passed every later run (rule 1) and R13 could register a key that had just failed;
(2) R18's pwsh half could pass by being skipped (the file's precedent skips by edition); (3) R20
and R12 disagreed on the final order, `Invoke-Step`'s `Stop` defeats per-purpose continuation,
and R12/R13 were undefined for an absent key; (4) R7's printed path was unquoted and wrong for
UNC profiles or a non-default automount; (5) R6 did not say bootstrap's `-y` runs under `Legacy`.
Assumption: pwsh 7.7's `Legacy` mode on Windows passes `'""'` as an empty argument (measured on
Linux only); settled by R18's pwsh half on `windows-2025`.
Revision: R21 runs the cipher check on every existing key; R7, R12 and R13 skip a purpose that
failed or whose key is absent; R18 names the exact skip guard and requires the test reported as
passed in both Windows steps; R20 fixes the order (purposes, registration, ACL check, one throw)
with a `try`/`catch` per purpose; R7 prints `"$(wslpath -u '<profile>')"`; R6 places bootstrap's
`-y` in the `Legacy` scriptblock.
Stop: the round-3 findings were ordering, test-guard and printed-text precision on the round-2
additions; the remaining open assumptions are measurements on cruncher and the Windows runner,
which Phase 2's first CI run and the operator's cruncher commands settle, not another lens.
Disposition: Accepted, operator 2026-12-16: "yes".

## External Review

### Round 1 (reviewed at `474b2f8411b5b6dce0d6d0859b9aa1b93c6162e0`)

Report: [round1.md](2026-12-16-windows-per-machine-ssh-keys-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | Rule 1 now verifies every existing key every run (format, cipher, `-y` derivation against `.pub`, registry comparison), ported from `_ssh_keys_verify_pub` and `_ssh_keys_registry_copy`; R6 runs every run; new R22 (registry comparison, with a foreign-key Pester case) and R23 (later steps only for a passing purpose); R4 refuses a `.pub` without its key | unjudged | accepted, "yes" (2026-12-16) |
| F1.2 | Fixed | R21 adds `<key> is not an openssh-key-v1 key` when the armour or magic is missing | unjudged | accepted, "yes" (2026-12-16) |
| F1.3 | Fixed | V3 uses `bruce@claude` and states why | unjudged | accepted, "yes" (2026-12-16) |
| F1.4 | Fixed | R7 and rule 4 print `install -m 644 …`, run from the root of the WSL dotfiles checkout | unjudged | accepted, "yes" (2026-12-16) |
| F1.5 | Fixed | R18 accepts `[Environment]::OSVersion.Platform -ne 'Win32NT'` or an equivalent that never skips by edition | unjudged | accepted, "yes" (2026-12-16) |
| F1.6 | Fixed | R18's pwsh step adds a real-binary `Invoke-SshKeygen` test asserting cipher `none` | unjudged | accepted, "yes" (2026-12-16) |
| F1.7 | Fixed | New section "Deliberate departure: GitHub before the registry" | unjudged | accepted, "yes" (2026-12-16) |
| F1.8 | Fixed | A missing `.pub` now fails the purpose with the `ssh-keygen -y` rewrite instruction (rule 1, R6) instead of being skipped silently | unjudged | accepted, "yes" (2026-12-16) |

Stopped: reviewer recommended stopping in round 1

## Spec alignment (2026-12-16)

- spec: docs/superpowers/specs/2026-12-16-windows-per-machine-ssh-keys-design.md
- anchor: 7b2e22530eea39ba2fa99b71806455832b177de6
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R23
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R16 | A | DIFFERS | setup_windows tests use the named seams, but bootstrap.Tests.ps1 reaches the computer name by assigning $env:COMPUTERNAME directly (BeforeEach 'CRUNCHER' and the Get-BootstrapSshKeyName test) because bootstrap's Get-BootstrapSshKeyName has no seam, so the computer name is not reached only through a seam in bootstrap tests. | - R16 -> Pester tests reach the profile, registry directory, computer name, `ssh-keygen.exe` and `gh` only through seams (`$script:DotfilesHomeOverride`, `$script:SshKeysRegistryOverride`, `$script:ComputerNameOverride`, a new `$script:SshKeygenPathOverride`, a new `Invoke-Gh` wrapper; in bootstrap `$script:BootstrapUserProfile`, `$script:BootstrapProgramFiles` and a new `$script:BootstrapRunKeygen`), except that bootstrap's tests set `$env:COMPUTERNAME` directly, saved before and restored after each test, because bootstrap reads the computer name from the environment and carries no seam for it; the Windows-only RealKeygen tests call the real Git `ssh-keygen.exe` into `TestDrive`. — spec alignment 2026-12-16: built this way; the environment variable is restored per test, and a real-binary test is what R18 requires. |
| R17 | A | DIFFERS | README replaces the old copy-the-key step with run bootstrap, register github_rsa.pub, re-run, and the repeating registry instruction, but tells the operator to run the install lines 'from the root of the WSL dotfiles checkout' only, omitting the required 'from WSL or a Linux checkout' alternative. | - R17 -> `powershell/README.md`'s fresh-box order replaces "copy the GitHub key to `%USERPROFILE%\\.ssh\\github`" with: run `bootstrap.ps1`, register the printed `github_rsa.pub` at https://github.com/settings/ssh/new, re-run `bootstrap.ps1`; and, separately, run the printed `install -m 644 …` lines from the root of the WSL dotfiles checkout, commit there, and `git pull` the Windows checkout (the instruction repeats on every run until it does). — spec alignment 2026-12-16: the printed line uses `wslpath`, so it runs only in WSL; "or a Linux checkout" was unrunnable advice. |
| R18 | both | DIFFERS | Both real-binary tests exist with the Win32NT -Skip guard, but the CI gates (ci.yml:484-490 pwsh, :506-507 5.1) check counts by -Tag RealKeygen (PassedCount >= 2 or >= 1, SkippedCount 0), not that the bootstrap test is reported as passed by name as the requirement states. | - R18 -> The `powershell-windows` CI job's Windows PowerShell 5.1 step runs one test that calls bootstrap's real `$script:BootstrapRunKeygen` against `$env:ProgramFiles\\Git\\usr\\bin\\ssh-keygen.exe` into `TestDrive`, and asserts the key file exists and its `openssh-key-v1` cipher name is `none`. The test is skipped only off Windows, with `-Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')` (the file's existing guard) or an equivalent that never skips by edition, so the pwsh `powershell-windows` step runs it too. The real-binary tests carry `-Tag RealKeygen`; the 5.1 step fails unless the `RealKeygen` run of `bootstrap.Tests.ps1` reports at least 1 passed and 0 skipped, and a pwsh step fails unless the `RealKeygen` run of both test files reports at least 2 passed and 0 skipped. The pwsh step's second test is a real-binary test of `setup_windows.ps1`'s `Invoke-SshKeygen` (`''` under `Standard`) against the same `ssh-keygen.exe`, asserting cipher `none`. — spec alignment 2026-12-16: the tag names exactly these two tests, so a passed-and-not-skipped count over the tag proves the same thing as a by-name check. |
| N3 | both | VIOLATED | Get-OpenSshAdminKeyLine's body is edited to call the new Get-SshKeysRegistryPath helper; behaviour-equivalent, but N3 says no change to that function. | - N3 -> No change to `lib/ssh_authorized_keys.sh`, `lib/ssh_keys.sh`, or the set of keys `Get-OpenSshAdminKeyLine` renders; its registry-path lookup may move into a shared helper. — spec alignment 2026-12-16: `Get-OpenSshAdminKeyLine` now reads the registry path from `Get-SshKeysRegistryPath`, which `Initialize-SshUserKey` also uses; same seam, same default, same keys. |

### Reviewed

- none

### Verifications

- V1: no evidence recorded
- V2: no evidence recorded
- V3: no evidence recorded
