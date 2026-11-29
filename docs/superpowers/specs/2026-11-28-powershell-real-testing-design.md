# PowerShell tests that run on Windows and check real effects

- **Date:** 2026-11-28
- **Status:** Approved
- **Approved:** 2026-11-28

## Problem

The PowerShell side of dotfiles (`setup_windows.ps1`, `install_powershell_modules.ps1`,
`update_powershell_modules.ps1`, `profile.ps1`) has been tested far less carefully than the shell
side, and the operator wants real testing before more Windows code lands. Measured on `claude`
(pwsh 7.7.0, Pester 6.2.0, PSScriptAnalyzer 1.25.0) at `2ad1960f` unless stated:

- **No test has ever run on Windows.** CI's only PowerShell job, `powershell`, runs on
  `ubuntu-24.04` (`grep runs-on .github/workflows/*.yml` finds no Windows runner, and `git log -S
windows-latest -- .github` finds none ever). Tests needing Windows carry `-Skip:$IsWindows` and
  run nowhere: `runners.Tests.ps1:65` and `profile.Tests.ps1:89,101`.
- **Most `setup_windows.ps1` tests assert only that a mocked cmdlet was called.**
- **The link functions are broken on every platform.** `Set-ClaudeConfig`, `Set-CursorConfig` and
  `Copy-GitConfig` build paths from `~`, and `New-SafeLink` receives targets that still contain a
  literal `~`. Measured by replaying `Set-ClaudeConfig` against a fake home on Linux: symlinks were
  written with the literal target `~/git-repos/personal/ai-config/.claude/...` (dangling), the
  "already linked" comparison can never match so every run deletes and recreates each link, and
  junction creation was refused ("requires an absolute path for the target") after the existing
  link had been deleted, with no backup to restore. On Windows this is a prediction (V2).
- **`HOME` does not move `~`.** In pwsh, setting `$env:HOME` (or `$env:USERPROFILE`) leaves `$HOME`
  and `~` on the real home; only `(Get-PSProvider FileSystem).Home` moves `~`. So a test that
  "points HOME at TestDrive" and runs these functions for real would act on the operator's live
  home. On `claude` that means `~/.claude/settings.json`, `CLAUDE.md` and `~/.claude/skills`, and
  `Copy-GitConfig` replacing the `~/.gitconfig` link with the Windows config.
- **A missed mock is safe on Linux but not on Windows.** `setup_windows.Tests.ps1` stubs `wsl`,
  `choco`, the DISM and firewall cmdlets only when they are absent. On Windows they all exist, and
  a call that matches none of a command's filtered mocks reaches the real command.
- **`Install-WSL` probably misparses `wsl --status`.** `wsl.exe` writes UTF-16LE, which pwsh reads
  with NUL characters between letters, so `-match "Default Version: 2"` would never match and
  `wsl --install` would run on every setup. This is a prediction (V3).
- **Coverage measures one script.** `run-tests.ps1` sets `CodeCoverage.Path` to
  `./setup_windows.ps1`. Widened to all four scripts, the same suite (98 passed, 0 failed) covers
  69.4%: `setup_windows.ps1` 174/182, `install_powershell_modules.ps1` 36/37,
  `update_powershell_modules.ps1` 3/3, `profile.ps1` 0/85. The profile reports 0% because its
  tests extract two functions from the AST and run them with `Invoke-Expression`; dot-sourcing the
  whole file does attribute coverage (46/85 from one load, measured).
- **The Linux job installs Pester and PSScriptAnalyzer unpinned.**
- **The profile is slow to start.** The operator reports `pwsh` taking minutes to start on the
  Windows machine (not reproduced here: `claude` has none of the pinned modules installed and starts
  in 0.6 s, and the Studio has no profile installed). On the Studio, which has the modules (749
  installed, 12 versions of `AWSPowerShell.NetCore`, 5 of `PSFzf`), the profile's own steps cost:
  a full `Get-Module -ListAvailable` 7.3 s, then per module `AWSPowerShell.NetCore` 2.2 s scan plus
  2.8 s import, `PSFzf` 2.4 s import and `Terminal-Icons` 1.4 s import. `Import-PinnedModule` calls
  `Get-Module -ListAvailable -Name` once per module, each a fresh scan of every module path, and
  imports `AWSPowerShell.NetCore`, the AWS monolith, at every start. The Windows breakdown comes
  from the operator (V4). No code has ever installed `profile.ps1` on Windows, so which file
  cruncher loads is itself unknown (V4).

**What a Windows runner cannot test.** GitHub-hosted Windows runners have WSL installed but no
Hyper-V, so no WSL2 VM runs (actions/runner-images `Windows2025-Readme.md` lists WSL 3.0.5.0;
runner-images issues #12646 and #11265 describe WSL enabled with no distribution, and
`wsl --install` failing with `HCS_E_HYPERV_NOT_INSTALLED`). The follow-on cruncher ssh work
(`.wslconfig`, the Hyper-V firewall, sshd inside WSL) is therefore not testable on these runners,
and a green Windows job says nothing about it. This harness covers provisioning, linking and
profile code.

Population note: every measured figure is from `claude` (Linux). Every Windows claim is a
prediction for the Windows job or the operator to settle (V1 to V4).

## Design

### 1. CI

- A new job `powershell-windows` in `.github/workflows/ci.yml`, `runs-on: windows-2025`,
  `permissions: contents: read`, `timeout-minutes: 10`. The image is pinned rather than
  `windows-latest` (which resolves to the same image today) so the next image migration cannot
  turn a required job red with no code change; the comment says so. In `powershell/` it reads the
  `Test` pins from `powershell_module_pins.psd1`, installs exactly those versions (with
  `-SkipPublisherCheck`, since the image ships a Microsoft-signed Pester 3.4.0), then runs
  `pwsh -NoProfile -File ./run-lint.ps1` and `pwsh -NoProfile -File ./run-tests.ps1` (no `make` on
  Windows runners). It does not publish the coverage badge.
- The job runs on every PR, with no `paths` filter. Only 3 of 1159 master commits since 2026-08-28
  touched PowerShell, but a path-scoped required job is skipped on the rest, and a skipped job
  makes `auto-merge` need its own allow-path for `skipped`, which is a looser gate than running a
  free job (the repo is public) that sits off the critical path (the slowest job is a macOS shard
  at about 600 s).
- `auto-merge`'s `needs:` gains `powershell-windows`, with no `continue-on-error`.
- The Linux `powershell` job stays, so every test runs on both, and reads its pins from the same
  file.
- Pester `6.2.0` and PSScriptAnalyzer `1.25.0` are pinned in a `Test` section of the existing
  `powershell_module_pins.psd1`, its one source of PowerShell module versions. `run-tests.ps1` and
  `run-lint.ps1` import them with `-RequiredVersion` and fail closed with the install command, so
  the pin holds locally as well as in CI. This also keeps the runner tests' child process from
  loading the image's Pester 5.9.0 on Windows.
- A Windows-only failure cannot be reproduced on any development machine here; each fix costs a CI
  round trip of roughly ten minutes.

### 2. A home seam, and the `~` fix

- `setup_windows.ps1` gains `function Get-DotfilesHome { if ($script:DotfilesHomeOverride) {
  $script:DotfilesHomeOverride } else { [Environment]::GetFolderPath('UserProfile') } }`.
  `Install-AiConfig`, `New-DirectoryStructure`, `Copy-GitConfig`, `Set-ClaudeConfig` and
  `Set-CursorConfig` build every path with `Join-Path (Get-DotfilesHome) ...`, never `~`.
  `Set-CursorConfig` keeps `$env:APPDATA` for the Cursor user directory.
- So `New-SafeLink` receives absolute targets. This fixes the dangling-link and junction-refused
  defects above, on every platform. `New-SafeLink` also compares the existing link's target and the
  wanted target as normalised full paths (`[IO.Path]::GetFullPath`, trailing separators trimmed),
  so a junction whose stored target Windows normalised (backslashes, `.` segments) still
  counts as already linked (whether 8.3 short names also need expanding is left to the V2 run) and is not deleted and recreated.
- Tests set `$script:DotfilesHomeOverride` and `$env:APPDATA` to TestDrive directories. Every
  real-effect test file has a guard in `BeforeAll` that throws unless both `(Get-DotfilesHome)` and
  `$env:APPDATA` start with `$TestDrive`, so a missed override fails before anything runs.

### 3. Installing the profile on Windows

- No code has ever installed `profile.ps1` on Windows: the only installers link
  `~/.config/powershell/profile.ps1` on Linux and macOS, and `git log -S` finds no Windows profile
  path in any `.ps1`. The profile cruncher runs was placed by hand or synced, so profile fixes in
  this repo may never reach it.
- `setup_windows.ps1` gains `Set-PowerShellProfile`, called from both `Invoke-DotfilesSetup` and
  `Invoke-DotfilesUpdate`, so an already-provisioned machine gets the profile from `-update` without
  re-running `-setup` (which would turn the firewall off again, reinstall removed packages and
  re-enable Hyper-V). Linking is idempotent through `New-SafeLink`'s already-linked branch.
- It creates `<Documents>\PowerShell` if absent (Documents from
  `[Environment]::GetFolderPath('MyDocuments')`, which follows OneDrive redirection), then links
  `<Documents>\PowerShell\profile.ps1` (CurrentUserAllHosts, the same name Linux and macOS use) to
  the repo's `profile.ps1` through `New-SafeLink`, which backs up any existing file.
- pwsh also loads `<Documents>\PowerShell\Microsoft.PowerShell_profile.ps1` (CurrentUserCurrentHost,
  the path `$PROFILE` names) after `profile.ps1`. If that file is a link resolving to the repo's
  profile, the link is removed (a reparse point, no data), because leaving it loads the profile
  twice (probed). Any other file there is renamed to
  `Microsoft.PowerShell_profile.ps1.bak-<UTC timestamp>` with a warning naming the new path, so an
  old hand copy no longer runs.
- The profile creates its aliases with `New-Alias -Force`, so a reload (`. $PROFILE`) does not
  error on aliases that already exist.
- Its tests run against TestDrive through a `$script:DocumentsOverride` seam guarded like the home
  seam, and one test starts with no `PowerShell` directory.
- A symlink inside OneDrive-synced Documents may not survive sync (OneDrive documents no support
  for syncing symbolic links); this cannot be tested in CI and is part of V4.

### 4. Test kinds

- **Real effect**, against TestDrive through the seams: `New-DirectoryStructure`, `Copy-GitConfig`,
  `New-SafeLink`, `Set-ClaudeConfig`, `Set-CursorConfig`, `Set-PowerShellProfile`. Tests assert the
  files, directories and link targets on disk. Junctions exist only on Windows: `New-Item -ItemType
  Junction` on Linux returns nothing, raises no error and creates nothing (measured), so every
  junction assertion runs only on Windows, and the Linux runs assert the symlink links only.
- **Untouched on a second run.** The test first asserts the first run created as many links as
  the fixture defines (more than zero), then runs again with a call-through spy on `New-Item`
  (`Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }`;
  the module-qualified form `Microsoft.PowerShell.Management\New-Item` calls the mock again and
  overflows the call depth, measured), asserts `New-Item` was not called, and asserts every link
  still resolves to its target. `New-SafeLink` deletes links with `.Delete()`, not `Remove-Item`,
  so a `Remove-Item` spy would see nothing. A call-through spy is the one permitted mock of these
  cmdlets.
- **Argument-checking mock**, only where a real run would change the machine: `choco`,
  `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, `Get-UpdateSession`,
  `Get-UpdateSearcher`, `Get-UpdateInstaller`, `shutdown.exe`, `Set-ItemProperty`,
  `Set-ExecutionPolicy`, `wsl`, `git` and `npm`. Each test asserts exact arguments with
  `Should -Invoke -Exactly` and a `-ParameterFilter`, and no test mocks one of them without a
  `-ParameterFilter` (an unfiltered inner mock silently replaces the fail-closed default, measured).
- **Fail-closed defaults.** `setup_windows.Tests.ps1` defines, for each of those commands, a stub
  function when it is absent and then an unfiltered `Mock <command> { throw "unmocked call: <command> $args" }`
  whether or not it exists. A call no specific mock matches therefore fails the test on both
  platforms instead of reaching the real command (measured: an inner filtered mock still wins, and
  an unmatched call throws).
- **Environment isolation.** Every test file saves `$env:HOME`, `$env:USERPROFILE`, `$env:APPDATA`
  and `(Get-PSProvider FileSystem).Home` in `BeforeAll` and restores them in `AfterAll`; nothing
  sets one without restoring it (today `setup_windows.Tests.ps1` sets `$env:APPDATA` and never
  restores it).

### 5. `Install-WSL`

- `Install-WSL` reads `wsl --status` with `$env:WSL_UTF8 = '1'` set for the call (restored after)
  and also strips NUL characters before matching, so it works whether the output arrives as UTF-8
  or as NUL-interleaved UTF-16. It runs `wsl --install` only when the status does not show
  `Default Version: 2`.
- Tests mock `wsl --status` returning three shapes: plain text with `Default Version: 2`, the same
  text NUL-interleaved as pwsh reads UTF-16, and text without it. They assert `--install` is called
  exactly once for the third and never for the first two, and that `--status` is called exactly
  once in each. The NUL-interleaved case fails on the current code, so it discriminates.
- The real bytes come from the operator: `wsl --status | Format-Hex` on cruncher, recorded in the
  PR (V3). No fixture is captured on a CI runner, whose WSL has no distribution and so cannot
  produce cruncher's shape.

### 6. `profile.ps1`

- The profile gains `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))` as its first statement, uses
  `$OnUnix` for every platform check in its top-level code, and turns each `elseif ($IsWindows)`
  into `else`, so either value selects a branch on any OS. It calls `starship.exe` and `zoxide.exe`
  by name (they are already found with `Get-Command` first) rather than by full path. Its last
  statement is `Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue`.
- `Import-PinnedModule` takes its own `[bool]$OnUnix = ($IsLinux -or $IsMacOS)` parameter and the
  profile passes `-OnUnix $OnUnix`, so a later call by hand, after the profile removed the
  variable, still picks the right module list.
- `Import-PinnedModule` scans once: a single `Get-Module -ListAvailable -Name <every wanted module>`
  call, then picks the pinned version of each from that result (measured on `claude` with 717
  dummy modules: six per-name scans about 600 ms, one combined scan about 180 ms).
- `AWSPowerShell.NetCore` is removed from the profile's module lists. Nothing the operator runs
  needs it at startup: `posh-awsp` declares no dependency on it and works on `AWS_PROFILE`, and the
  deleted helpers were the only callers of `Set-AWSCredential`. Its cmdlets now autoload on first
  use at the newest installed version, not the pin; the profile's "never import an unpinned
  module" comment is reworded to cover only the modules the profile imports, and removing old
  installed versions is a Backlog row.
- `PSFzf` and `Terminal-Icons` stay imported at startup: `Set-PsFzfOption` runs at the top level
  and would autoload PSFzf anyway, and Terminal-Icons' format data does not autoload.
- These changes cut measured cost on the Studio (the AWS module's 5 s and the repeated scans) but
  do not explain "minutes". V4 records where the Windows time goes; OneDrive-redirected Documents
  in the module path and Defender scanning are the untested candidates, and any fix for them is a
  separate change.
- `AWSProfilePrd`, `AWSProfileTest` and `ShowIdleDisconnect` are deleted (operator decision: an old
  employer's AWS profiles and AppStream fleets, called from nowhere).
- `profile.Tests.ps1` dot-sources the whole profile inside each `It`, with `-OnUnix $true` and
  `-OnUnix $false`, after stubbing (when absent) and mocking `starship`, `starship.exe`, `zoxide`,
  `zoxide.exe` (each returning non-empty init text, since `Invoke-Expression` refuses an empty
  string), `Get-Command`, `Get-Module`, `Invoke-Expression`, `Set-PSReadLineOption`,
  `Set-PSReadLineKeyHandler`, `Set-PsFzfOption`, `Invoke-FzfTabCompletion` and `Import-Module`.
  Each test asserts which of those were called and with what (for example the starship init for
  the branch chosen), not only that loading did not throw. `BackOne`, `BackTwo`, `ShowIcons` and
  the aliases get direct tests.

### 7. Coverage

- `run-tests.ps1`'s `CodeCoverage.Path` lists all four scripts and fails below 90%, measured per
  job, so each OS must reach it alone. The floor is never lowered. If a job is below 90% after the
  rework, this change adds tests until it is not.

### 8. Order of work, and fixes the runs expose

- The Windows job and the reworked tests land before the code fixes, in their own commits, so the
  first Windows run shows which tests fail on the unfixed code; that run's failing test names are
  V2's evidence.
- A test that fails on one OS only is a finding: either the code is wrong there (fix it, the test
  is the regression) or the test assumes the other OS (fix the test).
- The `-Skip:$IsWindows` tests are unskipped and adapted where Windows differs: module paths come
  from Documents, not `HOME`, and links need Developer Mode or elevation (the runner is elevated).
  `runners.Tests.ps1`'s assertion of the old `Pester >= 5.0` message changes to the pinned-version
  message.
- `CLAUDE.md`'s PowerShell prerequisites (`-MinimumVersion 5.0`) go stale; `CLAUDE.md` is at its
  size ceiling, so the fix is a Backlog row, not an edit here.

### Scope note

- `Set-PowerShellProfile`, the profile startup changes and the deletion of the three AWS helpers
  are production changes, not testing. They ride on this harness by operator choice: they need its
  real-effect tests and Windows job to land safely.

### Not handled

- The firewall policy in `Set-WindowsOption` (it disables every profile); tested as an
  argument-checking mock, not changed.
- `.wslconfig`, the Hyper-V firewall and sshd inside WSL: the follow-on cruncher ssh spec, which
  these runners cannot test.
- Splitting `setup_windows.ps1` into a module.
- Windows PowerShell 5.1: the operator's slow shell is pwsh 7, and nothing links the profile into
  5.1's folder.

## Requirements

- **R1.** `.github/workflows/ci.yml` has a job `powershell-windows` with `runs-on: windows-2025`, `permissions: contents: read`, `timeout-minutes: 10` and no `paths` filter, which runs `pwsh -NoProfile -File ./run-lint.ps1` and then `pwsh -NoProfile -File ./run-tests.ps1` with `working-directory: powershell`.
- **R2.** `auto-merge`'s `needs:` includes `powershell-windows`, and `powershell-windows` has no `continue-on-error`.
- **R3.** The Linux `powershell` job remains and still runs the Pester suite.
- **R4.** `powershell_module_pins.psd1` has a `Test` section pinning `Pester` to `6.2.0` and `PSScriptAnalyzer` to `1.25.0`; both CI jobs read the versions from that file, not from literals in `ci.yml`, and install them with `-RequiredVersion`, the Windows job adding `-SkipPublisherCheck`; `run-tests.ps1` and `run-lint.ps1` import them with `-RequiredVersion` and exit 1 with an install command naming the pinned version when it cannot be loaded.
- **R5.** `setup_windows.ps1` defines `Get-DotfilesHome`, returning `$script:DotfilesHomeOverride` when it is set and `[Environment]::GetFolderPath('UserProfile')` otherwise, and `Install-AiConfig`, `New-DirectoryStructure`, `Copy-GitConfig`, `Set-ClaudeConfig` and `Set-CursorConfig` contain no `~` in any path.
- **R6.** `New-SafeLink` treats an existing link as already linked when `[IO.Path]::GetFullPath` of its target and of the wanted target are equal after trimming trailing separators, and is called only with absolute `-Target` and `-Link` paths.
- **R7.** A test runs `Set-ClaudeConfig` against a TestDrive home, asserts the first run created as many links as the fixture defines and more than zero (on Linux, counting only the symbolic links, since junction creation does nothing there), runs it again with a call-through spy `Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }`, and asserts every counted link still resolves to its target and `New-Item` was not invoked during the second run: on Windows with no filter, on Linux with `-ParameterFilter { $ItemType -eq 'SymbolicLink' }`; the same test shape covers `Set-CursorConfig`.
- **R8.** `New-DirectoryStructure`, `Copy-GitConfig`, `New-SafeLink`, `Set-ClaudeConfig`, `Set-CursorConfig` and `Set-PowerShellProfile` are tested by running them against TestDrive and asserting files, directories and link targets on disk; the only mocks of `New-Item`, `Copy-Item`, `Remove-Item` or `Move-Item` in those tests call through to the real cmdlet.
- **R9.** Every test file that runs those six for real throws in `BeforeAll` unless `(Get-DotfilesHome)`, `$env:APPDATA` and, where `Set-PowerShellProfile` runs, `$script:DocumentsOverride` all start with `$TestDrive`.
- **R10.** Every junction assertion runs only on Windows (`-Skip:(-not $IsWindows)`); on Linux the symlink assertions run.
- **R11.** `setup_windows.Tests.ps1` defines an unfiltered throwing default mock, plus a stub when the command is absent, for `choco`, `Enable-WindowsOptionalFeature`, `Set-NetFirewallProfile`, `Get-UpdateSession`, `Get-UpdateSearcher`, `Get-UpdateInstaller`, `shutdown.exe`, `Set-ItemProperty`, `Set-ExecutionPolicy`, `wsl`, `git` and `npm`; every other mock of those commands has a `-ParameterFilter`, and every test of them asserts exact arguments with `Should -Invoke -Exactly`. `install_powershell_modules.Tests.ps1` and `update_powershell_modules.Tests.ps1` define the same unfiltered throwing defaults for `Install-Module`, `Update-Module` and `Set-PSRepository`, with every other mock of them filtered.
- **R12.** Every test file restores `$env:HOME`, `$env:USERPROFILE`, `$env:APPDATA` and `(Get-PSProvider FileSystem).Home` to their values before the file ran.
- **R13.** `Install-WSL` sets `$env:WSL_UTF8 = '1'` for the `wsl --status` call and restores the previous value, strips NUL characters from the output before matching `Default Version: 2`, and runs `wsl --install` only when that text is absent.
- **R14.** Tests of `Install-WSL` cover plain `Default Version: 2` output, the same output NUL-interleaved, and output without it, asserting `wsl --install` exactly once only for the last, `wsl --status` exactly once in each, `$env:WSL_UTF8` equal to `'1'` inside the `--status` mock, and `$env:WSL_UTF8` back to its previous value after the call, including when it was unset.
- **R15.** `setup_windows.ps1` defines `Set-PowerShellProfile`, called from both `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate`, which creates `<Documents>\PowerShell` when absent and links `<Documents>\PowerShell\profile.ps1` to `Join-Path (Get-DotfilesHome) 'git-repos/personal/dotfiles/profile.ps1'` (the repo's profile below) through `New-SafeLink`, taking Documents from `$script:DocumentsOverride` when set and `[Environment]::GetFolderPath('MyDocuments')` otherwise; an existing `<Documents>\PowerShell\Microsoft.PowerShell_profile.ps1` that is a link resolving to the repo's profile is removed, and any other file there is renamed to `Microsoft.PowerShell_profile.ps1.bak-<UTC timestamp>` with a warning naming the new path; its tests include one starting with no `PowerShell` directory and one with a `Microsoft.PowerShell_profile.ps1` link to the repo's profile.
- **R16.** `profile.ps1` starts with `param([bool]$OnUnix = ($IsLinux -or $IsMacOS))`, uses `$OnUnix` for every platform check in its top-level code, has no `elseif ($IsWindows)`, calls `starship.exe` and `zoxide.exe` by name, creates every alias with `New-Alias -Force`, and ends with `Remove-Variable -Name OnUnix -ErrorAction SilentlyContinue`.
- **R17.** `Import-PinnedModule` has a `[bool]$OnUnix = ($IsLinux -or $IsMacOS)` parameter used for its platform choice, the profile calls it with `-OnUnix $OnUnix`, and a test calls it after loading the profile with each value and asserts the matching module list.
- **R18.** `Import-PinnedModule` calls `Get-Module -ListAvailable` exactly once per invocation, and a test asserts it with `Should -Invoke Get-Module -Exactly -Times 1`.
- **R19.** No module list in `profile.ps1` names `AWSPowerShell.NetCore`.
- **R20.** `profile.ps1` no longer defines `AWSProfilePrd`, `AWSProfileTest` or `ShowIdleDisconnect`.
- **R21.** `profile.Tests.ps1` dot-sources the whole `profile.ps1` with `-OnUnix $true` and with `-OnUnix $false`, with `starship`, `starship.exe`, `zoxide`, `zoxide.exe`, `Get-Command`, `Get-Module`, `Invoke-Expression`, `Set-PSReadLineOption`, `Set-PSReadLineKeyHandler`, `Set-PsFzfOption`, `Invoke-FzfTabCompletion` and `Import-Module` stubbed when absent and mocked, the four starship and zoxide mocks returning non-empty text; it asserts which of them each branch called, and no longer extracts functions from the AST.
- **R22.** `run-tests.ps1` measures coverage over `setup_windows.ps1`, `install_powershell_modules.ps1`, `update_powershell_modules.ps1` and `profile.ps1`, and fails below 90%.
- **R23.** No test in `powershell/tests/` carries `-Skip:$IsWindows`.

- **V1.** The first `powershell-windows` run with every commit applied passes every test on `windows-2025`, and its log shows coverage of 90% or more; the Linux `powershell` job also shows 90% or more.
- **V2.** A `powershell-windows` run on the reworked tests before the code fixes is recorded in the PR body with its failing test names, and the final run shows the `Set-ClaudeConfig`, `New-SafeLink` and `Set-PowerShellProfile` real-effect tests passing with junctions and links created and resolvable.
- **V3.** The operator runs `wsl --status | Format-Hex` on cruncher; the PR body records whether the output is UTF-16LE and contains `Default Version: 2`.
- **V4.** On cruncher the operator records, before the change: `Measure-Command { pwsh -NoProfile -Command exit }` and `Measure-Command { pwsh -Command exit }`, `$PROFILE | Format-List -Force`, `$env:PSModulePath` and `[Environment]::GetFolderPath('MyDocuments')`; and after `setup_windows.ps1 -update`: the same two timings and `(Get-Item <Documents>\PowerShell\profile.ps1).LinkType` and `.Target`, again after one OneDrive sync cycle and a reboot; the PR body or a follow-up comment records them.

- **N1.** No change to what `Set-WindowsOption`, `Enable-RequiredWindowsOptionalFeature`, `Install-ChocolateyPackage` or `Install-WindowsUpdate` do on a real machine.
- **N2.** No `.wslconfig`, Hyper-V firewall or WSL sshd code.
- **N3.** No test runs a real Chocolatey, Windows Update, optional-feature, firewall, registry (`HKLM:`), execution-policy, `wsl`, `git`, `npm`, `Install-Module`, `Update-Module` or `Set-PSRepository` command.
- **N4.** No test writes outside TestDrive.
- **N5.** The 90% coverage floor is not lowered and no script is dropped from the coverage path.
- **N6.** `setup_windows.ps1` is not split into a module.
- **N7.** No existing Windows profile file is deleted; one that is replaced is kept as a backup.

## Multi-Lens Review

Reviewed at commit: `90d2792f` (round 1, the first draft)

### Goal-Fit

Finding: Windows runners have WSL but no Hyper-V, so the follow-on WSL ssh work cannot be tested by this harness; the `wsl --status` fixtures could not come from a runner (no distribution there) and the not-installed fixture test passed on empty output; the profile rework did not cover the Windows branches (`elseif ($IsWindows)`), the literal-path `starship.exe` call could not be mocked, and with everything mocked the profile test checked only calls; a second pin file contradicted `powershell_module_pins.psd1`; the commit-message rule (old R14) changed no decision.
Assumption: a `windows-latest` runner can produce the `wsl --status` shapes that matter; settled by a runner `wsl --status | Format-Hex` against the same on cruncher.
Disposition:

### Ergonomics

Finding: `Set-PsFzfOption` (profile lines 134-136) was missing from the mock list, so the profile tests fail in CI and on the operator's box rebind real keys; the Linux job would start below 90% (profile 57%, total about 85.7%), partly from never-called AWS helpers; `windows-latest` should be pinned like `ubuntu-24.04`; the new pins had no owner and `run-tests.ps1` did not honour them locally; Windows-only fixes cost a CI round trip each; `$OnUnix` leaks into the global scope.
Assumption: same as Goal-Fit; settled by a `workflow_dispatch` job on `windows-2025` uploading `wsl --status` and `wsl --list --verbose` bytes.
Disposition:

### Risk

Finding: pointing `HOME` at TestDrive does not move pwsh's `~` (only `(Get-PSProvider FileSystem).Home` does), so the planned real-effect tests would have rewritten `~/.claude/settings.json` and `CLAUDE.md`, deleted `~/.claude/skills` and replaced `~/.gitconfig` on `claude` (replayed in a fake home); the same probe showed the `~`-target defect in `New-SafeLink` callers on Linux too; junction calls on Linux create nothing and raise nothing; on Windows a missed filtered mock reaches the real command (`wsl --install` as admin); `$env:APPDATA` leaks between test files; the R12 mock list missed `Set-PsFzfOption`, and `starship`/`zoxide` ran for real as arguments.
Assumption: same as Goal-Fit.
Disposition:

### Adversarial Spec Review (comparison/judge designs only)

N/A — spec has no comparison/evaluator/ambiguous-criteria trigger.

### Revision after round 1

Revised at the commit that adds this section: Windows-runner limits stated in the Problem; a `Get-DotfilesHome` seam with a fail-closed TestDrive guard, and the `~` defect fixed through it; junction assertions Windows-only; fail-closed default mocks and environment restore; `Install-WSL` fixed unconditionally (`WSL_UTF8=1` plus NUL stripping) with mocked shapes and the real bytes from the operator (V3); profile `elseif` arms made `else`, `starship.exe`/`zoxide.exe` called by name, `$OnUnix` removed at the end, full mock list, the three old AWS helpers deleted (operator decision); `windows-2025` pinned; Pester and PSScriptAnalyzer pinned in the existing `powershell_module_pins.psd1` and honoured by the local runners; old R14 dropped. Added after the operator reported minutes-long `pwsh` starts on Windows: a single module scan and no `AWSPowerShell.NetCore` import at startup (R19, R20), with the Windows timings to come from the operator (V4).

### Round 2

Reviewed at commit: `242bf829`

- **Goal-Fit.** Finding: nothing installs `profile.ps1` on Windows, so the startup fixes may never reach cruncher; R19 counts calls and passes with startup still slow; R20 gives up the AWS module pin; deferring PSFzf saves nothing (top-level `Set-PsFzfOption`) and deferring Terminal-Icons loses icons; the Windows job gates every PR; `Install-AiConfig` keeps `~`; the default-mock list misses `git` and `npm`; V2 needs the tests committed before the fix. Assumption: cruncher runs this repo's profile, linked, in pwsh 7 (operator: pwsh 7, origin unknown; `git log -S` finds no code that ever installed it on Windows).
- **Ergonomics.** Finding: `Remove-Variable OnUnix` makes a later `Import-PinnedModule` call take the Windows list (probed); AWS autoload ignores the pin; Pester install on `windows-2025` may need `-SkipPublisherCheck`; CI must read pins from the psd1; `runners.Tests.ps1` asserts the old Pester message and `CLAUDE.md`'s prerequisites go stale; the `windows-2025` unpin condition cannot trigger; the second-run check cannot see delete-and-recreate without a spy. Assumption: Pester 6.2.0 installs and imports on `windows-2025` beside the signed 3.4.0.
- **Risk.** Finding: the guard ignored `$env:APPDATA`, so `Set-CursorConfig` could write outside TestDrive; the default-mock list missed `git`, `npm` and the three Windows Update wrappers, and bare inner `Mock choco` replaces the default (mock precedence measured 6/6); the starship and zoxide mocks must return non-empty text; `Get-Module` should be mocked in profile tests; the Linux second-run check is vacuous for junctions. Assumption: `$existing.Target -eq $Target` matches on Windows for normalised junction targets; settled by a `windows-2025` probe.
- **Adversarial gate.** N/A — no comparison, evaluator or ambiguous-criteria trigger.

### Revision after round 2

Revised at the commit that adds this section: `Set-PowerShellProfile` links the profile on Windows and backs up a hand-placed `Microsoft.PowerShell_profile.ps1` (R15, N7); `Install-AiConfig` joins the home seam; `New-SafeLink` compares normalised full paths (R6); the guard covers `$env:APPDATA` and the Documents seam (R9); call-through spies prove a second run leaves links alone (R7); the default-mock list adds `git`, `npm` and the update wrappers and bans unfiltered inner mocks (R11); `Import-PinnedModule` takes its own `-OnUnix` (R17); `AWSPowerShell.NetCore` leaves the profile with the pin change stated; PSFzf and Terminal-Icons stay; the Windows job runs on every PR with the reason stated; pins read from the psd1 with `-SkipPublisherCheck` on Windows; the tests land before the fixes (V2); V4 records which profile cruncher loads and its timings.

### Round 3

Reviewed at commit: `fb709701`

- **Goal-Fit.** Finding: `Set-PowerShellProfile` reached cruncher only through `-setup`, which re-runs the firewall, package and Hyper-V steps; the `Remove-Item` spy cannot fail because `New-SafeLink` deletes with `.Delete()` (measured); the obvious call-through form overflows the call depth (measured); a `-NoProfile` timing on cruncher decides whether profile code is the cause. Assumption: cruncher's slow start comes from profile code; settled by the two `Measure-Command` timings in V4.
- **Ergonomics.** Finding: a hand link at `Microsoft.PowerShell_profile.ps1` to the repo loads the profile twice beside the new `profile.ps1` link, and the second load errors on `New-Alias` (probed); the second-run test passed with zero links. Assumption: a symlink in OneDrive-redirected Documents survives sync.
- **Risk.** Finding: the same double load (probed with two links); `Set-PowerShellProfile` fails without a `Documents\PowerShell` directory and a pre-created fixture hides it; the call-through form and the inert `Remove-Item` half as above. Assumption: the OneDrive link survives, settled on cruncher.
- **Adversarial gate.** N/A — no comparison, evaluator or ambiguous-criteria trigger.

### Revision after round 3

Revised at the commit that adds this section: `Set-PowerShellProfile` also runs from `-update`, creates the directory, removes a redundant `Microsoft.PowerShell_profile.ps1` link to the repo and backs up any other file (R15); aliases use `New-Alias -Force` (R16); the second-run test asserts links were created, spies only `New-Item` through the working call-through form and checks links still resolve (R7); V4 adds the `-NoProfile` comparison and the OneDrive link check.

## External Review

### Round 1 (reviewed at `141e34cf`)

Report: [round1.md](2026-11-28-powershell-real-testing-design.external-review/round1.md)

#### Author response

| finding | disposition | evidence | reviewer verdict | operator (Step 9) |
| ------- | ----------- | -------- | ---------------- | ----------------- |
| F1.1 | Fixed | R7 counts only symbolic links on Linux and filters the `New-Item` spy to `SymbolicLink` there; unfiltered on Windows; same shape for `Set-CursorConfig`. Chose the test split over making `New-SafeLink -Junction` symlink on Linux, to keep production code free of a test-only branch. | unjudged | |
| F1.2 | Fixed | R14 asserts `$env:WSL_UTF8` is `'1'` inside the `--status` mock and restored after, including the unset case. | unjudged | |
| F1.3 | Fixed | The `RUNNER~1` claim is removed from Design section 2; whether 8.3 names need expanding is left to the V2 run, where a mismatch shows as a red second-run test. | unjudged | |
| F1.4 | Fixed | R15 names the target: `Join-Path (Get-DotfilesHome) 'git-repos/personal/dotfiles/profile.ps1'`. | unjudged | |
| F1.5 | Fixed | R11 adds throwing defaults for `Install-Module`, `Update-Module` and `Set-PSRepository` in the install and update test files; N3 names them. | unjudged | |
| F1.6 | Fixed | New Design "Scope note" says the profile and helper changes are production work riding on the harness by operator choice. | unjudged | |

Stopped: reviewer recommended stopping in round 1

## Amendments

- finding R4 (2026-11-29, reviewer both): DIFFERS — Pins (powershell_module_pins.psd1:35), pin-file reads, -RequiredVersion installs and imports are present, but (a) install-test-modules.ps1 adds -SkipPublisherCheck only for Pester on Windows, not for both installs, and (b) the exit-1 message names the pinned version in its prose ('Pester 6.2.0 cannot be loaded') while the install command it gives, `pwsh -NoProfile -File ./install-test-modules.ps1`, names no version.
- R4 -> `powershell_module_pins.psd1` has a `Test` section pinning `Pester` to `6.2.0` and `PSScriptAnalyzer` to `1.25.0`; both CI jobs install them through `powershell/install-test-modules.ps1`, which reads the versions from that file (no version literal in `ci.yml`) and installs with `-RequiredVersion`, adding `-SkipPublisherCheck` only for Pester on Windows; `run-tests.ps1` and `run-lint.ps1` import them with `-RequiredVersion` and exit 1 with a message naming the pinned version followed by the install command `pwsh -NoProfile -File ./install-test-modules.ps1`. — the security review narrowed -SkipPublisherCheck to the one module that needs it (the image's signed Pester 3.4.0), and the install command reads the pin itself, so naming the version in the message is enough.
- finding R6 (2026-11-29, reviewer A): DIFFERS — Besides comparing GetFullPath of both targets with trailing separators trimmed, the code also requires [IO.Path]::IsPathRooted on the stored target, so a link whose relative stored target normalises to the wanted target is relinked rather than treated as already linked (test 'relinks a link whose stored target is relative...'); callers pass only absolute paths.
- R6 -> `New-SafeLink` treats an existing link as already linked only when its stored target is rooted (`[IO.Path]::IsPathRooted`) and `[IO.Path]::GetFullPath` of it and of the wanted target are equal after trimming trailing separators; a relative stored target is always relinked; callers pass only absolute `-Target` and `-Link` paths. — security review: a relative stored target resolved against the process cwd could match a wrong link.
- finding R10 (2026-11-29, reviewer both): DIFFERS — On-disk junction assertions carry -Skip:(-not $IsWindows), but the two 'asks for one junction per directory' tests (Set-ClaudeConfig, Set-CursorConfig) run on Linux too and assert `Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' ... }`; a spy assertion, but still a junction assertion without the Windows-only skip, read literally.
- R10 -> Every assertion of a junction on disk runs only on Windows (`-Skip:(-not $IsWindows)`); on Linux the symlink assertions run, and junction requests (the `New-Item -ItemType Junction` call and its target) are asserted on both OSes through a call-through `New-Item` spy. — junction creation is a no-op on Linux, so the request is the only junction behaviour Linux can check; asserting it there killed a mutant that dropped a directory link.
- finding R15 (2026-11-29, reviewer A): DIFFERS — Set-PowerShellProfile matches the spec (called from setup and update, creates the dir, links via New-SafeLink, Documents override, .bak-<UTC> rename with warning, tests for no directory and for a CurrentHost link to the repo profile), but it removes a CurrentHost link only when its stored target is absolute and normalises to the repo profile; a link resolving to the repo profile through a relative target (or a chain) is renamed instead of removed (test 'renames a CurrentHost link with a relative target instead of deleting it').
- R15 -> `setup_windows.ps1` defines `Set-PowerShellProfile`, called from both `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` (where a failure warns and the update continues), which creates `<Documents>\PowerShell` when absent and links `<Documents>\PowerShell\profile.ps1` to `Join-Path (Get-DotfilesHome) 'git-repos/personal/dotfiles/profile.ps1'` through `New-SafeLink`, taking Documents from `$script:DocumentsOverride` when set and `[Environment]::GetFolderPath('MyDocuments')` otherwise; an existing `<Documents>\PowerShell\Microsoft.PowerShell_profile.ps1` that is a symlink or junction whose stored target is rooted and normalises to the repo's profile is removed, and any other item there is renamed to `Microsoft.PowerShell_profile.ps1.bak-<UTC timestamp>` with a warning naming the new path; its tests include one starting with no `PowerShell` directory and one with a `Microsoft.PowerShell_profile.ps1` link to the repo's profile. — a relative or chained link is kept as a backup rather than deleted (N7's safe direction), and the operator chose warn-and-continue for -update on 2026-11-28.
- finding R22 (2026-11-29, reviewer B): NOT-BUILT — CodeCoverage.Path now lists the four scripts, but no hunk of run-tests.ps1 (or any test in the diff) shows the below-90% failure check, so the diff carries no evidence for the 'fails below 90%' half (it may be unchanged pre-existing code outside the hunks).
- R22 reviewed: the below-90% failure is unchanged existing code, `if ($result.CodeCoverage.CoveragePercent -lt 90)` then `exit 1` (run-tests.ps1:87, origin/master:62), outside the diff's hunks; CI logs show it applied to the four-script figure (96.3% Linux, 96.8% Windows).

## Spec alignment (2026-11-29)

- spec: docs/superpowers/specs/2026-11-28-powershell-real-testing-design.md
- anchor: 56e531c21a54bb7a6ffb66495cacc2def8779430
- in scope: R1, R2, R3, R4, R5, R6, R7, R8, R9, R10, R11, R12, R13, R14, R15, R16, R17, R18, R19, R20, R21, R22, R23
- out of scope: none

### Findings

| ID | Reviewer | Verdict | Reason | Amendment |
| --- | --- | --- | --- | --- |
| R4 | both | DIFFERS | Pins (powershell_module_pins.psd1:35), pin-file reads, -RequiredVersion installs and imports are present, but (a) install-test-modules.ps1 adds -SkipPublisherCheck only for Pester on Windows, not for both installs, and (b) the exit-1 message names the pinned version in its prose ('Pester 6.2.0 cannot be loaded') while the install command it gives, `pwsh -NoProfile -File ./install-test-modules.ps1`, names no version. | - R4 -> `powershell_module_pins.psd1` has a `Test` section pinning `Pester` to `6.2.0` and `PSScriptAnalyzer` to `1.25.0`; both CI jobs install them through `powershell/install-test-modules.ps1`, which reads the versions from that file (no version literal in `ci.yml`) and installs with `-RequiredVersion`, adding `-SkipPublisherCheck` only for Pester on Windows; `run-tests.ps1` and `run-lint.ps1` import them with `-RequiredVersion` and exit 1 with a message naming the pinned version followed by the install command `pwsh -NoProfile -File ./install-test-modules.ps1`. — the security review narrowed -SkipPublisherCheck to the one module that needs it (the image's signed Pester 3.4.0), and the install command reads the pin itself, so naming the version in the message is enough. |
| R6 | A | DIFFERS | Besides comparing GetFullPath of both targets with trailing separators trimmed, the code also requires [IO.Path]::IsPathRooted on the stored target, so a link whose relative stored target normalises to the wanted target is relinked rather than treated as already linked (test 'relinks a link whose stored target is relative...'); callers pass only absolute paths. | - R6 -> `New-SafeLink` treats an existing link as already linked only when its stored target is rooted (`[IO.Path]::IsPathRooted`) and `[IO.Path]::GetFullPath` of it and of the wanted target are equal after trimming trailing separators; a relative stored target is always relinked; callers pass only absolute `-Target` and `-Link` paths. — security review: a relative stored target resolved against the process cwd could match a wrong link. |
| R10 | both | DIFFERS | On-disk junction assertions carry -Skip:(-not $IsWindows), but the two 'asks for one junction per directory' tests (Set-ClaudeConfig, Set-CursorConfig) run on Linux too and assert `Should -Invoke New-Item -ParameterFilter { $ItemType -eq 'Junction' ... }`; a spy assertion, but still a junction assertion without the Windows-only skip, read literally. | - R10 -> Every assertion of a junction on disk runs only on Windows (`-Skip:(-not $IsWindows)`); on Linux the symlink assertions run, and junction requests (the `New-Item -ItemType Junction` call and its target) are asserted on both OSes through a call-through `New-Item` spy. — junction creation is a no-op on Linux, so the request is the only junction behaviour Linux can check; asserting it there killed a mutant that dropped a directory link. |
| R15 | A | DIFFERS | Set-PowerShellProfile matches the spec (called from setup and update, creates the dir, links via New-SafeLink, Documents override, .bak-<UTC> rename with warning, tests for no directory and for a CurrentHost link to the repo profile), but it removes a CurrentHost link only when its stored target is absolute and normalises to the repo profile; a link resolving to the repo profile through a relative target (or a chain) is renamed instead of removed (test 'renames a CurrentHost link with a relative target instead of deleting it'). | - R15 -> `setup_windows.ps1` defines `Set-PowerShellProfile`, called from both `Invoke-DotfilesSetup` and `Invoke-DotfilesUpdate` (where a failure warns and the update continues), which creates `<Documents>\\PowerShell` when absent and links `<Documents>\\PowerShell\\profile.ps1` to `Join-Path (Get-DotfilesHome) 'git-repos/personal/dotfiles/profile.ps1'` through `New-SafeLink`, taking Documents from `$script:DocumentsOverride` when set and `[Environment]::GetFolderPath('MyDocuments')` otherwise; an existing `<Documents>\\PowerShell\\Microsoft.PowerShell_profile.ps1` that is a symlink or junction whose stored target is rooted and normalises to the repo's profile is removed, and any other item there is renamed to `Microsoft.PowerShell_profile.ps1.bak-<UTC timestamp>` with a warning naming the new path; its tests include one starting with no `PowerShell` directory and one with a `Microsoft.PowerShell_profile.ps1` link to the repo's profile. — a relative or chained link is kept as a backup rather than deleted (N7's safe direction), and the operator chose warn-and-continue for -update on 2026-11-28. |
| R22 | B | NOT-BUILT | CodeCoverage.Path now lists the four scripts, but no hunk of run-tests.ps1 (or any test in the diff) shows the below-90% failure check, so the diff carries no evidence for the 'fails below 90%' half (it may be unchanged pre-existing code outside the hunks). | - R22 reviewed: the below-90% failure is unchanged existing code, `if ($result.CodeCoverage.CoveragePercent -lt 90)` then `exit 1` (run-tests.ps1:87, origin/master:62), outside the diff's hunks; CI logs show it applied to the four-script figure (96.3% Linux, 96.8% Windows). |

### Reviewed

- R22 reviewed: the below-90% failure is unchanged existing code, `if ($result.CodeCoverage.CoveragePercent -lt 90)` then `exit 1` (run-tests.ps1:87, origin/master:62), outside the diff's hunks; CI logs show it applied to the four-script figure (96.3% Linux, 96.8% Windows).

### Verifications

- V1: CI run 46281246199 at ed01c962 (all tasks plus Phase 3 fixes): Linux powershell 179 passed, 0 failed, 5 skipped (junction-on-disk), coverage 96.3% over four scripts; powershell-windows 184 passed, 0 failed, 0 skipped, coverage 96.8%. Final HEAD re-run pending.
- V2: Before-fix Windows runs recorded: 46213285423 (npm real-call failures), 46217282109 (relink-every-run, idempotence tests), 46221744874 (three normalised New-SafeLink tests red), 46222633703 (NUL and WSL_UTF8 Install-WSL tests red); final runs green with Set-ClaudeConfig, New-SafeLink and Set-PowerShellProfile real-effect and junction tests passing (46281246199).
- V3: pending: operator runs wsl --status | Format-Hex on cruncher after merge (PR body checklist).
- V4: pending: operator records the cruncher timings, $PROFILE resolution and the OneDrive link survival after merge (PR body checklist).
