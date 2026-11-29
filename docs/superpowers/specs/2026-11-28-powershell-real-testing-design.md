# PowerShell tests that run on Windows and check real effects

- **Date:** 2026-11-28
- **Status:** Draft

## Problem

The PowerShell side of dotfiles (`setup_windows.ps1`, `install_powershell_modules.ps1`,
`update_powershell_modules.ps1`, `profile.ps1`) has been tested far less carefully than the shell
side, and the operator wants real testing before more Windows code lands. That next code is the
WSL ssh work for `cruncher`, a separate spec that depends on this one. Measured on `claude`
(pwsh 7.7.0, Pester 6.2.0) at `2ad1960f`:

- **No test has ever run on Windows.** CI's only PowerShell job, `powershell`, runs on
  `ubuntu-24.04`. Tests that need Windows behaviour carry `-Skip:$IsWindows` and run nowhere:
  `runners.Tests.ps1`'s fail-closed runner tests and `profile.Tests.ps1`'s symlinked-profile
  tests.
- **Most `setup_windows.ps1` tests assert only that a mocked cmdlet was called.** For example
  `Install-WSL` is tested by mocking `wsl` and checking which arguments it received. The real
  `wsl --status` output, which the function parses with `-match "Default Version: 2"`, has never
  been seen by a test. `wsl.exe` is widely reported to write UTF-16, which PowerShell can read
  with NUL bytes between characters; if so, the match never succeeds on real Windows and
  `wsl --install` runs on every setup. That is unverified here (no Windows host is reachable from
  this session) and is the first thing the Windows job must settle.
- **Coverage measures one script.** `run-tests.ps1` sets `CodeCoverage.Path` to
  `./setup_windows.ps1` only. Widened to all four scripts, the same suite (98 passed, 0 failed,
  0 skipped on Linux) covers 69.4%:

  | Script                           | Commands hit / total |
  | -------------------------------- | -------------------- |
  | `setup_windows.ps1`              | 174 / 182            |
  | `install_powershell_modules.ps1` | 36 / 37              |
  | `update_powershell_modules.ps1`  | 3 / 3                |
  | `profile.ps1`                    | 0 / 85               |

- **`profile.ps1` reports 0% although tests exist.** `profile.Tests.ps1` extracts two functions
  from the profile's AST and runs them with `Invoke-Expression`, because the profile runs
  starship, zoxide and PSReadLine setup at top level and "cannot be dot-sourced in a test" (its
  own comment). Code run that way is not attributed to the file.
- **The Linux job installs Pester and PSScriptAnalyzer unpinned** (`Install-Module` with only
  `-MinimumVersion 5.0` for Pester).

Population note: every figure above is from `claude` (Linux). The Windows behaviour claims are
predictions the Windows job will confirm or refute (V1, V2).

## Design

### 1. CI

- A new job `powershell-windows` in `.github/workflows/ci.yml`, `runs-on: windows-latest`,
  `permissions: contents: read`, `timeout-minutes: 10`. It uses the runner's preinstalled
  `pwsh`, installs the pinned Pester and PSScriptAnalyzer, and runs `pwsh -NoProfile -File
./run-lint.ps1` then `pwsh -NoProfile -File ./run-tests.ps1` in `powershell/` (no `make` on
  Windows runners). It does not publish the coverage badge (the Linux job keeps that).
- `auto-merge`'s `needs:` gains `powershell-windows`, so a Windows failure blocks merging. Like
  every job in `needs:` it has no `continue-on-error`.
- The Linux `powershell` job stays, so every test runs on both operating systems.
- Both jobs install exact versions: `Pester` `6.2.0` and `PSScriptAnalyzer` `1.25.0` (the
  versions measured on `claude`), via `Install-Module -RequiredVersion`. The versions live in one
  place, `powershell/test_module_pins.psd1`, read by a small install step in each job.

### 2. Test kinds

Every test in `powershell/tests/` is one of three kinds.

- **Real effect.** The code runs for real and the test checks the result on disk, against
  directories in Pester's `TestDrive` with `HOME` (or `$env:USERPROFILE` on Windows) pointed
  there. Used for:
  - `New-DirectoryStructure` and `Copy-GitConfig`;
  - `New-SafeLink`: real symlinks and junctions on Windows, real symlinks on Linux (junctions are
    Windows-only, so those cases run only on Windows). The link-target checks, the `.bak` move,
    the restore on failure and the refusal when a `.bak` exists are all asserted on disk;
  - `Set-ClaudeConfig` and `Set-CursorConfig`, linking into a TestDrive home and a TestDrive
    `$env:APPDATA`.
- **Captured output.** Where a function parses a system tool's output, the test feeds it the
  tool's real bytes, captured once on a Windows runner and committed under
  `powershell/tests/fixtures/`. Used for `Install-WSL` (`wsl --status`). If the capture confirms
  the UTF-16 problem, `Install-WSL` is fixed to read the output correctly (for example by setting
  `WSL_UTF8=1` for the call), and the fixture pins both the installed and not-installed shapes.
- **Argument-checking mock.** Only where a real run would change the machine: Chocolatey,
  `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, the Windows Update COM objects and
  `shutdown.exe`, `Set-ItemProperty` on `HKLM:`, `Set-ExecutionPolicy`, and `wsl --install`. These
  tests assert the exact arguments, and assert that no other state-changing command ran
  (`Should -Invoke ... -Exactly`), not only that a mock was called.

### 3. `profile.ps1`

- The profile gains `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))` as its first statement and
  uses `$OnUnix` everywhere it now tests `$IsLinux -or $IsMacOS`. A normal profile load passes no
  arguments, so behaviour is unchanged.
- `profile.Tests.ps1` dot-sources the whole profile, with `-OnUnix $true` and `-OnUnix $false`,
  after mocking every external effect: `Get-Command` for `starship`, `starship.exe`, `zoxide` and
  `zoxide.exe`, `Invoke-Expression` (the init scripts), `Set-PSReadLineOption`,
  `Set-PSReadLineKeyHandler` and `Import-Module`. The existing `Import-PinnedModule` and
  `Get-ModulePinFile` tests keep their assertions but run against the dot-sourced functions.
- Both platform branches are therefore covered on either runner.

### 4. Coverage

- `run-tests.ps1`'s `CodeCoverage.Path` lists all four scripts. The floor stays 90%, measured per
  job, so each OS must reach it on its own.
- The floor is never lowered. If a job is below 90% after the rework, this change adds tests
  until it is not.

### 5. Fixes the Windows run exposes

- Every test that fails only on Windows is a finding. Either the code is wrong on Windows (fix
  it, with the test as the regression) or the test assumes Linux (fix the test). Each fix names
  which in its commit message.
- The `-Skip:$IsWindows` tests in `runners.Tests.ps1` and `profile.Tests.ps1` are unskipped and
  adapted where Windows genuinely differs: module paths come from Documents, not `HOME`, and
  creating symlinks needs Developer Mode or elevation (the GitHub Windows runner allows it).

### Not handled

- The firewall policy in `Set-WindowsOption` (it disables every profile). Tested as an
  argument-checking mock, not changed.
- `.wslconfig`, the Hyper-V firewall and sshd inside WSL: the follow-on cruncher ssh spec.
- Splitting `setup_windows.ps1` into a module: considered and rejected for now, as a refactor of
  working provisioning code with no Windows machine reachable to try it on.

## Requirements

- **R1.** `.github/workflows/ci.yml` has a job `powershell-windows` with `runs-on: windows-latest`, `permissions: contents: read` and `timeout-minutes: 10`, which runs `pwsh -NoProfile -File ./run-lint.ps1` and then `pwsh -NoProfile -File ./run-tests.ps1` with `working-directory: powershell`.
- **R2.** `auto-merge`'s `needs:` includes `powershell-windows`, and `powershell-windows` has no `continue-on-error`.
- **R3.** The Linux `powershell` job remains and still runs the Pester suite.
- **R4.** Both PowerShell jobs install Pester `6.2.0` and PSScriptAnalyzer `1.25.0` with `-RequiredVersion`, read from `powershell/test_module_pins.psd1`, the only place those versions are written.
- **R5.** `run-tests.ps1` measures coverage over `setup_windows.ps1`, `install_powershell_modules.ps1`, `update_powershell_modules.ps1` and `profile.ps1`, and fails below 90%.
- **R6.** `New-DirectoryStructure`, `Copy-GitConfig`, `New-SafeLink`, `Set-ClaudeConfig` and `Set-CursorConfig` are tested by running them against `TestDrive` paths and asserting the resulting files, directories and links on disk; no test of these five mocks `New-Item`, `Copy-Item`, `Remove-Item`, `Move-Item` or the link-creation call.
- **R7.** `New-SafeLink`'s junction cases run on Windows and are skipped elsewhere with `-Skip:(-not $IsWindows)`; its symlink cases run on every OS.
- **R8.** A test feeds `Install-WSL`'s parsing the bytes of `wsl --status` captured on a Windows runner and committed under `powershell/tests/fixtures/`, for both the WSL2-default and the not-installed output.
- **R9.** If the captured `wsl --status` output is UTF-16, `Install-WSL` is changed so that it does not run `wsl --install` when WSL2 is already the default, and the captured-output test fails on the unchanged function.
- **R10.** Every test of a command that would change the machine (Chocolatey, `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, the Windows Update COM objects, `shutdown.exe`, `Set-ItemProperty` on `HKLM:`, `Set-ExecutionPolicy`, `wsl --install`) asserts its exact arguments with `Should -Invoke -Exactly` and a `-ParameterFilter`.
- **R11.** `profile.ps1` starts with `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))` and uses `$OnUnix` for every check that was `$IsLinux -or $IsMacOS`.
- **R12.** `profile.Tests.ps1` dot-sources the whole `profile.ps1` with `-OnUnix $true` and with `-OnUnix $false`, with `starship`, `zoxide`, `Invoke-Expression`, `Set-PSReadLineOption`, `Set-PSReadLineKeyHandler` and `Import-Module` mocked, and no longer extracts functions from the AST.
- **R13.** No test in `powershell/tests/` carries `-Skip:$IsWindows`.
- **R14.** Each commit fixing a Windows-only failure says in its message whether the code or the test was wrong.

- **V1.** The first `powershell-windows` run on the PR shows every test passing on `windows-latest`, and its log shows the coverage line at 90% or more.
- **V2.** The captured `wsl --status` bytes are inspected (hex dump) and the spec's UTF-16 prediction is recorded as confirmed or refuted in the PR body.
- **V3.** The Linux `powershell` job and `powershell-windows` both report coverage of 90% or more over all four scripts.

- **N1.** No change to what `Set-WindowsOption`, `Enable-RequiredWindowsOptionalFeature`, `Install-ChocolateyPackage` or `Install-WindowsUpdate` do on a real machine.
- **N2.** No `.wslconfig`, Hyper-V firewall or WSL sshd code.
- **N3.** No test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry (`HKLM:`), execution-policy or `wsl --install` call.
- **N4.** The 90% coverage floor is not lowered and no script is dropped from the coverage path.
- **N5.** `setup_windows.ps1` is not split into a module.
