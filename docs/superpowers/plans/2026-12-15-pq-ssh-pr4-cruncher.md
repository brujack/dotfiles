# Post-quantum ssh PR4: cruncher split-port sshd Implementation Plan

> **Status: DONE** — merged as dotfiles#551 (4fd0e45a), 2026-12-15.

spec: docs/superpowers/specs/2026-12-11-pq-ssh-dotfiles-design.md
scope: PR4

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** cruncher answers ssh on two LAN ports, both key-only and post-quantum: Windows OpenSSH on 2222 (`setup_windows.ps1 -setup`) and its WSL distribution's sshd on 22 (mirrored networking, kept running from boot).

**Architecture:** the Windows half is four new functions in `powershell/setup_windows.ps1`, run by `Invoke-DotfilesSetup` after `Install-WSL`. Every native binary (msiexec, sshd, ssh-keygen, icacls, choco) is reached through a thin PowerShell wrapper so Pester can mock it, and every path through a `$script:*Override` seam so tests write only under `TestDrive`. The WSL half is one new bash library, `lib/ssh_wsl.sh`, whose `run_wsl_sshd_dropin` is a `setup_user` step that writes a two-line sshd drop-in on the `wsl2_workstation` profile.

**Tech Stack:** PowerShell 7 + Pester 5 + PSScriptAnalyzer (`make -C powershell test`), bash + bats, Win32-OpenSSH 10.4.0.0 MSI.

## Global Constraints

- MSI pin (R20): `OpenSSH-Win64-v10.4.0.0.msi` from `https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi`, sha256 `788d8643464a01eb63640a2fd746f9ed23d106b5a901a35f88dc8cd40e446ac9` (measured 2026-12-15: GitHub's asset digest and a local `sha256sum` agree; 6889472 bytes). A hash mismatch throws before `msiexec` runs.
- Version floor: after install, `sshd.exe -V` must report `OpenSSH_for_Windows_<major>.<minor>` at or above 9.0, else throw. The install is skipped when the installed sshd already reports at or above 10.4.
- A Chocolatey `openssh` package, when `choco list --limit-output` shows one, is uninstalled (`choco uninstall openssh -y`) before the MSI installs (operator, 2026-12-15).
- Windows `sshd_config` is rendered whole, exactly the lines in Task 3; `PasswordAuthentication no` and `KbdInteractiveAuthentication no`; the only `HostKey` is the RSA key; the KexAlgorithms and HostKeyAlgorithms lines are R17's: `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*`, `HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256`.
- `administrators_authorized_keys` sources: `keys/ssh/*.fleet.pub` plus `keys/ssh/legacy-shared.home.pub` and `keys/ssh/legacy-shared.fleet-ed25519.pub` when they exist (first line of each, ordinal sort by file name, first of a duplicate key wins); zero keys throws; ACL is SYSTEM (`*S-1-5-18`) and Administrators (`*S-1-5-32-544`) only, inheritance removed.
- Host gate (N7): the four Windows steps run only when `Test-IsCruncher` is true (`$env:COMPUTERNAME` equals `cruncher`, case-insensitive; seam `$script:ComputerNameOverride`); on any other machine `Invoke-DotfilesSetup` writes one line, `skip: OpenSSH server and WSL networking run on cruncher only`, and changes nothing.
- No firewall rule of any kind, Windows or Hyper-V (amended R20, R21: both firewalls are measured off on cruncher).
- `.wslconfig`: `[wsl2] networkingMode=mirrored`, `[wsl2] vmIdleTimeout=-1`, `[general] instanceIdleTimeout=-1`; every other line kept. Nothing runs `wsl --shutdown` (it would kill the operator's sessions); the step prints that the change applies after `wsl --shutdown`.
- WSL drop-in: `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf`, exactly `PasswordAuthentication no` then `KbdInteractiveAuthentication no`, mode 644; written only when `PROFILE` is `wsl2_workstation`, `LINUX` is set and sshd is enabled (`_authkeys_sshd_enabled`); `sshd -t` failure restores the previous state. Root-written path and binaries resolve through the existing `_harden_etc`, `_harden_sshd_bin`, `_harden_systemctl` seams (bats-only, `_bats_seam`).
- Tests touch no real `C:\ProgramData`, `C:\Program Files`, `$env:USERPROFILE`, `/etc/ssh`, scheduler, service or registry; Pester seams are set in `BeforeAll`/`BeforeEach`, and every new native wrapper is mocked or shadowed by a throwing global function, as `choco`/`wsl` already are.
- PowerShell coverage floor 90% on `setup_windows.ps1` (`make -C powershell test` enforces it); bash coverage 91% in CI.
- `make test` runs several minutes: Task 1 gates on its bats files and `make lint`; the orchestrator runs `make test` after Task 1 and again before push. PowerShell tasks gate on `make -C powershell test`, which does not run bats.
- `CLAUDE.md` is not edited (84992/85000 bytes).

## Measured state (cruncher, 2026-12-15)

| Item                            | Value                                                                                                          |
| ------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| Windows                         | 26H2, build 26300, Professional                                                                                |
| `sshd.exe`                      | absent (`Test-Path` False, no `sshd` service)                                                                  |
| `Get-WindowsCapability -Online` | 56 min, then `Class not registered`                                                                            |
| Chocolatey `openssh`            | 8.0.0.1 (too old; not in `choco_packages.psd1`)                                                                |
| Windows ssh client              | `OpenSSH_for_Windows_9.5p2`                                                                                    |
| WSL                             | 3.0.5.0, kernel 6.18.58.1-1; `.wslconfig` absent (NAT mode)                                                    |
| Hyper-V firewall                | VM setting `Enabled False`; all three profiles `Enabled False`                                                 |
| WSL OpenSSH                     | 10.2p1; `ssh.socket` enabled and active, `ssh.service` disabled; `sshd_config.d` empty; RSA host key 3072 bits |

## Verification (session level)

- `make test` exits 0 and `make -C powershell test` exits 0 with `Coverage:` at or above 90%.
- On cruncher (operator, console) after merge: `.\setup_windows.ps1 -setup` from an admin pwsh; then `& 'C:\Program Files\OpenSSH\sshd.exe' -V` reports `OpenSSH_for_Windows_10.4`, `Get-Service sshd` is Running and Automatic, `Get-Content $env:USERPROFILE\.wslconfig` shows the three keys; `wsl --shutdown`, reopen WSL; in WSL `./setup_env.sh -t setup_user` writes the `20-` drop-in and `./setup_env.sh -t ssh-harden --stage keys` makes a 4096-bit key.
- From claude: `ssh-keyscan -t rsa -p 2222 cruncher` and `ssh-keyscan -t rsa cruncher` each return one RSA key whose fingerprint equals the console's `ssh-keygen -lf` of the matching host key (section 7 first trust).
- From claude: `ssh -v -p 2222 -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<scratch file holding the console-verified `[cruncher]:2222` RSA line> cruncher exit` shows `kex: algorithm: mlkem768x25519-sha256` and `host key algorithm: rsa-sha2-512`; `-o KexAlgorithms=curve25519-sha256` is refused; `-o PreferredAuthentications=password` is refused. The same on port 22 before the pin shows the 10.2p1 defaults.
- V12: after a reboot with nobody logged in, `ssh cruncher true` and `ssh -p 2222 cruncher true` from claude succeed.
- Edge cases covered by tests: hash mismatch, sshd below 9.0 after install, already-current sshd (no download), choco `openssh` present and absent, choco uninstall failure, existing 3072-bit host key, unchanged `sshd_config` (no write, no restart), `sshd -t` failure (previous config restored), empty registry, `.wslconfig` absent / with other keys / already correct, existing boot task, drop-in on another profile, sshd disabled, unchanged drop-in.

---

### Task 1: WSL sshd drop-in

```yaml-task
id: 1
description: lib/ssh_wsl.sh run_wsl_sshd_dropin writes the 20-dotfiles-cruncher.conf drop-in on wsl2_workstation and setup_user runs it
role: executor
model: sonnet
tdd: required
requirements: [R21]
acceptance:
  - cmd: bats tests/setup_env/ssh_wsl.bats
    exit_code: 0
  - cmd: bats -f 'defines a marker from every lib' tests/setup_env/unit.bats
    exit_code: 0
    stdout_match: 'ok 1 setup_env.sh sourced by a relative path defines a marker from every lib'
  - cmd: make lint
    exit_code: 0
  - cmd: make check-bats-manifest
    exit_code: 0
max_retries: 3
files_touched: [lib/ssh_wsl.sh, tests/setup_env/ssh_wsl.bats, setup_env.sh, lib/workflows.sh, tests/setup_env/unit.bats, tests/bats-files.txt]
depends_on: []
```

**Files:** create `lib/ssh_wsl.sh`, `tests/setup_env/ssh_wsl.bats`; modify `setup_env.sh` (source the lib after `lib/ssh_harden.sh`, line 60), `lib/workflows.sh` (call after the `run_authorized_keys` block, about line 519), `tests/setup_env/unit.bats` (add `ssh_wsl.sh:run_wsl_sshd_dropin` to the marker list, about line 3700), `tests/bats-files.txt` (regenerate: `git ls-files '*.bats' | LC_ALL=C sort > tests/bats-files.txt` after `git add`).

**Behaviour of `run_wsl_sshd_dropin`** (rc 0 done or skipped, 1 failed):

- Skip with rc 0 and no output unless `PROFILE` is `wsl2_workstation` and `LINUX` is set; skip with `log_info` when `_authkeys_sshd_enabled` fails.
- Target `"$(_harden_etc)/sshd_config.d/20-dotfiles-cruncher.conf"`; content `printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n'`.
- When the file exists with identical bytes (`sudo cat` to a mktemp copy, `cmp -s`), `log_info` unchanged and return 0 with no `sudo tee` and no reload.
- Otherwise save the previous copy, `sudo tee` + `sudo chmod 644`, then `sudo "$(_harden_sshd_bin)" -t`; on any failure `_harden_restore_or_warn <file> <saved-or-empty>` and return 1; on success `_harden_reload` and `log_info "ssh: wrote <file>"`.
- In `lib/workflows.sh`: `run_wsl_sshd_dropin || return 1`.
- Last line: `[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return 0`. No `trap`.

**Tests** (setup scope: `_SSH_HARDEN_ETC`, `_SSHD_BIN`, `_SYSTEMCTL_BIN` stubs in `BATS_TEST_TMPDIR`, a recording `sudo` shim that execs its arguments; `PROFILE=wsl2_workstation`, `LINUX=1`): writes exact two lines mode 644; second run no write and no reload (assert shim log); other profile writes nothing; `LINUX` unset writes nothing; sshd disabled writes nothing; failing `sshd -t` with no previous file leaves none; failing `sshd -t` with a previous file restores its bytes; reload called once on a write. Mutation control: delete the restore call and confirm the restore test goes red.

**Interfaces:** Consumes `_harden_etc`, `_harden_sshd_bin`, `_harden_reload`, `_harden_restore_or_warn` (`lib/ssh_harden.sh`), `_authkeys_sshd_enabled` (`lib/ssh_authorized_keys.sh`). Produces `run_wsl_sshd_dropin`.

### Task 2: Windows OpenSSH install

```yaml-task
id: 2
description: setup_windows.ps1 Install-OpenSshServer removes choco openssh, installs the pinned sha256-verified Win32-OpenSSH MSI and enforces the 9.0 floor
role: executor
model: sonnet
tdd: required
requirements: [R20, R33]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: []
```

**Add to `setup_windows.ps1`** (near `$FirecrawlCliVersion`): `$OpenSshMsiVersion = '10.4.0.0'`, `$OpenSshMsiUrl`, `$OpenSshMsiSha256` (Global Constraints values); `$OpenSshMinVersion = [version]'9.0'`.

Functions:

- `Get-OpenSshInstallDir` → `$script:OpenSshInstallDirOverride` or `Join-Path $env:ProgramFiles 'OpenSSH'`.
- `Invoke-OpenSshTool -Tool <exe name> -ArgumentList <string[]>` → runs `& (Join-Path (Get-OpenSshInstallDir) $Tool) @ArgumentList 2>&1`, returns `[pscustomobject]@{ Output = <string joined by "`n">; ExitCode = $LASTEXITCODE }`. Every sshd/ssh-keygen call in Tasks 2 and 3 goes through it.
- `Get-OpenSshServerVersion` → `$null` when `sshd.exe` is absent; else parses `OpenSSH_for_Windows_(\d+)\.(\d+)` from `Invoke-OpenSshTool sshd.exe -V` into `[version]`; `$null` when unparseable.
- `Invoke-Msiexec -Path <msi>` → `Start-Process msiexec.exe -ArgumentList '/i', "`"$Path`"", '/qn', '/norestart' -Wait -PassThru`, returns exit code; 0 and 3010 are success (3010 sets `$script:RebootRequired = $true`), anything else throws `msiexec exit <n>`.
- `Install-OpenSshServer`: if `Get-ChocoInstalledName` contains `openssh`, `choco uninstall openssh -y` (non-zero exit throws `choco uninstall openssh failed: exit <n>`). If `Get-OpenSshServerVersion` is at or above `[version]'10.4'`, write `OpenSSH server <v> already installed` and return. Else download with `Invoke-WebRequest -Uri $OpenSshMsiUrl -OutFile <temp path>` (temp path from `$script:OpenSshDownloadDirOverride` or `[IO.Path]::GetTempPath()`), compare `(Get-FileHash -Algorithm SHA256).Hash` case-insensitively to `$OpenSshMsiSha256` (mismatch: delete the file, throw `OpenSSH MSI sha256 mismatch`), `Invoke-Msiexec`, delete the MSI, then re-read the version: `$null` or below `$OpenSshMinVersion` throws `sshd <v> is below 9.0`.

**Tests:** shadow `msiexec.exe` with a throwing global like `choco`; mock `Get-ChocoInstalledName`, `choco`, `Invoke-WebRequest` (writes a TestDrive file), `Get-FileHash`, `Invoke-Msiexec`, `Get-OpenSshServerVersion`. Cases: hash mismatch throws and `Invoke-Msiexec` is not called; choco openssh present → uninstall called once before `Invoke-WebRequest`; absent → not called; uninstall exit 1 throws; current 10.4 → no download; post-install 8.1 throws; post-install `$null` throws; msiexec 3010 sets `RebootRequired`; msiexec 1603 throws; `Get-OpenSshServerVersion` parses `OpenSSH_for_Windows_10.4p1, LibreSSL 3.8.2` to 10.4 and returns `$null` for absent exe and garbage output (mock `Invoke-OpenSshTool`, `Test-Path`).

**Interfaces:** Produces `Get-OpenSshInstallDir`, `Invoke-OpenSshTool`, `Get-OpenSshServerVersion`, `Install-OpenSshServer`, script seams `OpenSshInstallDirOverride`, `OpenSshDownloadDirOverride`.

### Task 3: Windows sshd configuration

```yaml-task
id: 3
description: setup_windows.ps1 Set-OpenSshServerConfig renders the RSA-4096 host key, sshd_config and administrators_authorized_keys, checks sshd -t and restarts the service
role: executor
model: sonnet
tdd: required
requirements: [R20]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [2]
```

Functions (`Get-OpenSshDataDir` → `$script:OpenSshDataDirOverride` or `Join-Path $env:ProgramData 'ssh'`):

- `Get-OpenSshRsaBits <pub path>` → bits from `Invoke-OpenSshTool ssh-keygen.exe -lf <path>` (first field), 0 when absent or unparseable.
- `New-OpenSshHostKey`: when bits < 4096, rename `ssh_host_rsa_key` and `.pub` to `.bak-<UTC yyyyMMddTHHmmssZ>` and run `ssh-keygen.exe -q -t rsa -b 4096 -N '' -f <key>`; non-zero exit renames the backups back and throws.
- `Get-OpenSshAdminKeyLine` → registry lines per Global Constraints from `Join-Path (Get-DotfilesRepoPath) 'keys/ssh'` (override `$script:SshKeysRegistryOverride`); a first line not starting with `ssh-`/`ecdsa-`/`sk-` throws naming the file.
- `Get-OpenSshConfigText` returns exactly (LF line ends, trailing LF):
  ```
  # Rendered by dotfiles setup_windows.ps1 (Set-OpenSshServerConfig); local edits are overwritten.
  Port 2222
  HostKey __PROGRAMDATA__/ssh/ssh_host_rsa_key
  KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*
  HostKeyAlgorithms rsa-sha2-512,rsa-sha2-256
  PubkeyAuthentication yes
  PasswordAuthentication no
  KbdInteractiveAuthentication no
  AuthorizedKeysFile .ssh/authorized_keys
  Subsystem sftp sftp-server.exe
  Match Group administrators
         AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
  ```
- `Remove-OpenSshStrayHostKey`: deletes every `ssh_host_*_key` and `.pub` in the data dir other than `ssh_host_rsa_key*` (ecdsa, ed25519, dsa, any newer type the installer or first service start created), logging each name; such keys are never served, since the config's only `HostKey` is the RSA key.
- `Set-OpenSshProtectedAcl <path>`: applies SDDL `O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)` (owner Administrators, protected, SYSTEM and Administrators full control), reads the ACL back and throws unless both SIDs hold Allow FullControl, no other SID and no Deny rule is present and the ACL is protected. It is applied to `administrators_authorized_keys` and `ssh_host_rsa_key`; there is no `icacls` wrapper.
- `Set-OpenSshServerConfig`: a missing data dir throws (`install the OpenSSH MSI first`) rather than being created; `New-OpenSshHostKey`; build both texts; for each of `sshd_config` and `administrators_authorized_keys` whose bytes differ, copy the old file to `.bak-<UTC>` and write UTF-8 without BOM; `Set-OpenSshProtectedAcl` on both the admin keys file and the host key; then `Invoke-OpenSshTool sshd.exe -t -f <sshd_config>`: non-zero restores both backups (or removes a file that had none), undoes the host key and throws `sshd -t failed on <path>: exit <n>: <output>`. `Set-Service sshd -StartupType Automatic`; `Restart-Service sshd` only when something was written, the host key was regenerated or the service is not Running; nothing changed and Running means no restart. `Remove-OpenSshStrayHostKey` runs last, only after validation and the restart, in case first start generated defaults.

**Tests** (all paths under TestDrive; stub `Set-Service`/`Restart-Service`/`Get-Service` if absent; mock `Invoke-OpenSshTool`, `Get-OpenSshAclSummary`, `Set-OpenSshAcl`): config text equals the block byte for byte; 3072-bit key → keygen called with `-b 4096` and backups made; 4096 → keygen not called; keygen failure restores; empty registry throws, no write; dedupe and file-order; `sshd -t` failure restores the previous `sshd_config` bytes and removes a new admin file; unchanged files → no write, no restart; an ACL read-back with a stray SID, a Deny rule or an unprotected ACL throws; stray `ssh_host_ed25519_key`/`ssh_host_ecdsa_key.pub` removed while the RSA pair stays. Mutation control: drop the restore and confirm the `sshd -t` test goes red.

**Interfaces:** Consumes `Invoke-OpenSshTool`, `Get-OpenSshInstallDir` (Task 2), `Get-DotfilesRepoPath`. Produces `Set-OpenSshServerConfig`, `Set-OpenSshProtectedAcl`, seams `OpenSshDataDirOverride`, `SshKeysRegistryOverride`.

### Task 4: WSL networking, boot task and setup wiring

```yaml-task
id: 4
description: setup_windows.ps1 Set-WslConfig and Register-WslBootTask, and Invoke-DotfilesSetup runs the four new steps after Install-WSL
role: executor
model: sonnet
tdd: required
requirements: [R20, R21]
acceptance:
  - cmd: make -C powershell test
    exit_code: 0
max_retries: 3
files_touched: [powershell/setup_windows.ps1, powershell/tests/setup_windows.Tests.ps1]
depends_on: [3]
```

- `Get-WslConfigPath` → `$script:WslConfigPathOverride` or `Join-Path $env:USERPROFILE '.wslconfig'`.
- `Set-IniValue -Line <string[]> -Section <name> -Key <k> -Value <v>` → returns lines with `k=v` set in `[section]` (replace an existing `k` line, case-insensitive on key and section, else append after the section's last line, else append `[section]` and the line); other lines untouched.
- `Set-WslConfig`: read (absent → empty), apply the three values, write only when changed (UTF-8 no BOM), then `Write-Information 'WSL networking changes apply after: wsl --shutdown'`; never calls `wsl`.
- `Get-WslDefaultDistro` → `DistributionName` of the key named by `DefaultDistribution` under `HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss`; throws when absent.
- `Register-WslBootTask`: task `dotfiles-wsl-boot`, action `wsl.exe` with `-d <distro> --exec /bin/true`, trigger `New-ScheduledTaskTrigger -AtStartup`, principal `New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType S4U`, `New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries`, `Register-ScheduledTask -Force`; it always re-registers, with no check for an existing task.
- `Test-IsCruncher` → true when the computer name (`$script:ComputerNameOverride` when set, else `$env:COMPUTERNAME`) equals `cruncher` case-insensitively; written without PowerShell 7-only operators (`??`), since the script is linted for 5.1 compatibility.
- `Invoke-DotfilesSetup`: when `Test-IsCruncher` is false, write `skip: OpenSSH server and WSL networking run on cruncher only` and add none of the four steps; otherwise, after `Install-WSL`, `Invoke-Step` for `Install-OpenSshServer`, `Set-OpenSshServerConfig` (skipped by `Invoke-Step` semantics when the install step failed: guard with the failed-step count like `Write-SetupMarker`), `Set-WslConfig`, `Register-WslBootTask`. Update every existing test that asserts the step list or count.

**Tests:** a non-cruncher computer name runs none of the four steps and calls no mocked installer; INI cases (absent file, other keys and sections kept, key replaced in place, section appended, already correct → no write); distro lookup with a mocked `Get-ItemProperty`; task registered with S4U and the exact arguments; existing matching task → no register; `Invoke-DotfilesSetup` order and the config step skipped after an install failure. Stub the ScheduledTasks cmdlets when absent, as `Set-NetFirewallProfile` is stubbed.

**Interfaces:** Consumes Tasks 2 and 3. Produces `Set-WslConfig`, `Register-WslBootTask`, seam `WslConfigPathOverride`.

### Task 5: documentation

```yaml-task
id: 5
description: README and powershell/README describe cruncher's two listeners, the first-trust steps and the plan index row (docs-only, no behavior change)
role: executor
model: sonnet
tdd: not-applicable
requirements: []
acceptance:
  - cmd: 'grep -q "2222" powershell/README.md'
    exit_code: 0
  - cmd: 'grep -q "20-dotfiles-cruncher.conf" README.md'
    exit_code: 0
  - cmd: 'grep -q "2026-12-15-pq-ssh-pr4-cruncher" docs/superpowers/README.md'
    exit_code: 0
max_retries: 2
files_touched: [README.md, powershell/README.md, docs/superpowers/README.md]
depends_on: [4]
```

- `README.md` ssh section (beside the `ssh-harden` paragraph, about line 307): `setup_user` on the `wsl2_workstation` profile writes `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf` (password and keyboard-interactive login off) where sshd is enabled.
- `powershell/README.md`: `-setup` installs Win32-OpenSSH 10.4.0.0 from the pinned MSI (sha256-checked), listens on 2222 key-only, renders `administrators_authorized_keys` from `keys/ssh`, sets `.wslconfig` mirrored networking and the `dotfiles-wsl-boot` task; the first-trust check from spec section 7 (`ssh-keygen -lf` at the console against `ssh-keyscan -t rsa -p <port> cruncher` from claude); bumping the MSI means editing `$OpenSshMsiVersion`, `$OpenSshMsiUrl` and `$OpenSshMsiSha256` together.
- `docs/superpowers/README.md`: plan row for this file, status In progress.

## Non-goal check

Reviewer (fresh subagent, 2026-12-15): CLEAR 5 (N1, N3, N4, N6, N8), CONFLICT 1, UNCLEAR 2.

- **N7 CONFLICT** — reviewer: "`Invoke-DotfilesSetup` runs `Install-OpenSshServer` and `Set-OpenSshServerConfig` with no check that the host is cruncher ... `setup_windows.ps1 -setup` on any other Windows machine would enable sshd." Resolution, plan revised: before, Task 4 added the four steps unconditionally; after, a Global Constraints host gate plus `Test-IsCruncher` in Task 4 skip all four on any computer not named cruncher, with a test.
- **N2 UNCLEAR** — reviewer: the session verification ran `ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null cruncher`. Resolution, plan revised: before, that probe; after, `-o StrictHostKeyChecking=yes -o UserKnownHostsFile=<scratch file holding the console-verified line>`, so no step loosens host key checking.
- **N5 UNCLEAR** — reviewer: the plan "does not say whether the Win32-OpenSSH 10.4 MSI install, or sshd's first start, creates ecdsa/ed25519 host keys". Resolution, plan revised and spec amendment `N5 reviewed:`: before, nothing addressed installer-made keys; after, Task 3's `Remove-OpenSshStrayHostKey` deletes any non-RSA host key file after configuring and after the restart, and the only `HostKey` line is RSA, so none is ever served. dotfiles itself generates only the RSA-4096 key.

## Execution notes

Review-driven changes made while implementing, by commit subject:

- `fix(powershell): verify MSI before removing choco openssh` and `fix(powershell): pin native error preference and version edge`: the sha256 check precedes the Chocolatey uninstall.
- `fix(powershell): keep the skip path advisory`: an already-current sshd only warns about a leftover Chocolatey `openssh`.
- `fix(powershell): verified host key ACLs and safe sshd rollback` and `fix(powershell): pin ACL read-back and stray-key timing`: `Set-OpenSshProtectedAcl` replaces the planned `Invoke-Icacls`; stray host keys are removed only after validation and restart.
- `feat(powershell): wire cruncher sshd and WSL networking into setup`: one skip line from `Invoke-DotfilesSetup` replaces the per-step skip lines.
- `fix(powershell): always re-register WSL boot task, harden ini edits`: `Register-WslBootTask` always re-registers with `-Force` and passes battery settings.
