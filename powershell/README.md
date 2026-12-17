# powershell

Windows setup scripts. `bootstrap.ps1` prepares a fresh box (Windows PowerShell 5.1) and hands off to `setup_windows.ps1` (PowerShell 7).

## Fresh box, in order

1. Install Git machine-wide, from an elevated Windows PowerShell:

   ```powershell
   winget install --id Git.Git -e --scope machine --accept-source-agreements --accept-package-agreements
   ```

   Without winget, run the machine-wide Git for Windows installer instead. Bootstrap looks for Git at `%ProgramFiles%\Git\cmd\git.exe`.

2. Clone over HTTPS, using git's full path (a new session may not have it on `PATH` yet):

   ```powershell
   & "$env:ProgramFiles\Git\cmd\git.exe" clone https://github.com/brujack/dotfiles.git "$env:USERPROFILE\git-repos\personal\dotfiles"
   ```

3. From an elevated prompt, run bootstrap:

   ```powershell
   powershell -ExecutionPolicy Bypass -File <path>\bootstrap.ps1
   ```

   It creates `%USERPROFILE%\.ssh\github_rsa` and `%USERPROFILE%\.ssh\fleet_rsa` (RSA-4096, no passphrase) and prints `github_rsa.pub`. It installs Chocolatey from a pinned, checksum-verified nupkg, installs and pins `powershell-core`, then runs `setup_windows.ps1 -setup` under pwsh.

4. Register `%USERPROFILE%\.ssh\github_rsa.pub` at https://github.com/settings/ssh/new, then re-run `bootstrap.ps1` (the same command as step 3).

   Bootstrap and `setup_windows.ps1 -setup` also print an `install -m 644 "$(wslpath -u '...')/.ssh/<purpose>_rsa.pub" keys/ssh/<name>.<purpose>.pub` line per key. Run each from the root of the WSL dotfiles checkout, commit there, then `git pull` the Windows checkout. The lines repeat on every run until you do. The machine name is the computer name in lower case plus `-win` (`cruncher-win` on cruncher).

Bootstrap refuses, prints why and exits 1 when:

- not elevated: `bootstrap.ps1 must run as Administrator`
- the script is not in `%USERPROFILE%\git-repos\personal\dotfiles\powershell`, that directory is not a git clone, or Git is missing: it prints the winget and clone commands
- Git's bundled ssh is missing: `Git's ssh not found at <path>`
- the SSH check fails: `GitHub SSH check failed: register %USERPROFILE%\.ssh\github_rsa.pub at https://github.com/settings/ssh/new, then re-run`
- the Chocolatey nupkg SHA256 does not match the pin, or a Chocolatey or `powershell-core` step fails
- `%ProgramData%\chocolatey` is not trustworthy. Bootstrap creates it itself, locked to Administrators and SYSTEM, when it is absent. Whether new or existing, it refuses when any item in it (apart from the contents of `logs`) is a link, is writable by anyone but Administrators or SYSTEM, or is owned by anyone else; when an item cannot be read; or when `bin\choco.exe` or `choco.exe` is not validly signed by `Chocolatey Software, Inc` or `Chocolatey Software, Inc.`. Remove the folder and re-run.

`reboot required` from bootstrap: restart, then re-run `bootstrap.ps1`.

## Re-runs

Run `setup_windows.ps1` from an elevated pwsh 7 (Windows PowerShell 5.1 is refused with a pointer to `bootstrap.ps1`). Use the MSI pwsh at `$env:ProgramFiles\PowerShell\7\pwsh.exe`, which `bootstrap.ps1` installs. A Microsoft Store pwsh (its `$PSHOME` is under `WindowsApps`) is refused before any step: elevated, it still cannot write `HKLM` (`Requested registry access is not allowed`, measured on cruncher with pwsh 7.7.1).

| Command           | Effect                                                                                                                                                             |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `-setup`          | First run applies machine settings and writes the marker, the `SetupApplied` value under `HKLM:\SOFTWARE\dotfiles`. With the marker present it only reports drift. |
| `-setup -Enforce` | Re-applies machine settings over the marker.                                                                                                                       |
| `-update`         | Updates packages, modules and Windows.                                                                                                                             |
| `-update -Reboot` | As `-update`, and restarts right away when Windows Update needs it; any other pending restart (a Chocolatey 3010, a feature) is only reported.                     |

`-Enforce` needs `-setup`, `-Reboot` needs `-update`, and exactly one of `-setup` or `-update` is required; otherwise it prints `usage: setup_windows.ps1 -setup [-Enforce] | -update [-Reboot]` and exits 1.

Output lines:

- `drift: firewall <profile> enabled`, `drift: rdp disabled`, `drift: feature <name> not enabled`, then `run setup_windows.ps1 -setup -Enforce to apply`
- `failed: <step>: <message>` per failed step, and `<n> step(s) failed: <steps>` at the end
- `reboot required` when a restart is pending; `reboot required: restart in progress` when one started, followed by `<n> step(s) not run: <steps>`

Exit code is 0 when every step succeeded, 1 on any failed step or a restart that cut the run short.

## cruncher sshd

On a machine whose computer name is `cruncher` only, `setup_windows.ps1 -setup` also sets up Windows sshd and WSL networking; any other machine prints `skip: OpenSSH server and WSL networking run on cruncher only` and changes nothing. In order:

- `Install-OpenSshServer` installs Win32-OpenSSH 10.4.0.0 from the pinned MSI, checked against its sha256 (`sha256 mismatch` throws). Chocolatey's `openssh` is uninstalled only after that check passes. An sshd at or above the target version is left alone.
- `Set-OpenSshServerConfig` renders `sshd_config`: `Port 2222`, key-only (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`), RSA-only `HostKeyAlgorithms`, and the one `HostKey` `ssh_host_rsa_key`, regenerated at 4096 bits when smaller. It renders `administrators_authorized_keys` from `keys/ssh` and sets SYSTEM and Administrators only, protected ACLs on it and on the private host key, read back and verified. `sshd -t` must pass or both files and the host key are restored. It then sets sshd to Automatic, restarts it when something changed, and deletes every non-RSA host key (`ssh_host_*_key`, `.pub`). A missing `C:\ProgramData\ssh` throws: install the MSI first.
- `Set-WslConfig` sets `networkingMode=mirrored` under `[wsl2]`, `vmIdleTimeout=-1` under `[wsl2]` and `instanceIdleTimeout=-1` under `[general]` in `%USERPROFILE%\.wslconfig`. Apply with `wsl --shutdown`; the script never runs it.
- `Register-WslBootTask` registers `dotfiles-wsl-boot` (at startup, S4U, `wsl.exe -d <default distro> --exec /bin/true`) on every run with `-Force`.

First trust (spec section 7): at the cruncher console run `ssh-keygen -lf C:\ProgramData\ssh\ssh_host_rsa_key.pub`, then from `claude` run `ssh-keyscan -t rsa -p 2222 cruncher | ssh-keygen -lf -` and compare the fingerprints before trusting it.

From a fleet client, reach it as `ssh cruncher-win` or `ssh -p 2222 cruncher`. `.ssh/config` logs in as `bruja`, the Windows account; port 22 (WSL) stays `bruce`. `cruncher-win` sets the user itself, because Win32-OpenSSH cannot run the port `Match` (its `exec` goes through `cmd.exe`, which has no `test`).

After the first run, check the ACL: `(Get-Acl C:\ProgramData\ssh\administrators_authorized_keys).Sddl` should hold only SYSTEM and Administrators.

Boot caveat (V12): S4U tasks are reported not to start Store WSL (microsoft/WSL#8835, #10732). Reboot cruncher with nobody logged in and check that sshd on port 22 in WSL answers; if it does not, switch the task to a Password logon or a long-running action.

Bumping the MSI means editing `$OpenSshMsiVersion`, `$OpenSshMsiUrl` and `$OpenSshMsiSha256` together in `setup_windows.ps1`.

## Refreshing the Chocolatey pin

`bootstrap.ps1` pins `$script:ChocolateyVersion`, `$script:ChocolateyNupkgUrl` and `$script:ChocolateyNupkgSha256`.

1. Pick a release at least 14 days old.
2. Download `chocolatey.<version>.nupkg` from `https://community.chocolatey.org/api/v2/package/chocolatey/<version>`.
3. Hash it:

   ```powershell
   Get-FileHash -Algorithm SHA256 .\chocolatey.<version>.nupkg
   ```

4. Set the three constants in `bootstrap.ps1` to the new version, the URL with that version, and the hash.
5. Run `make -C powershell test`.
