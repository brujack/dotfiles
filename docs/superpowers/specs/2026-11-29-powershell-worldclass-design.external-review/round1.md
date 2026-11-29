Tools: Read, Bash, SubagentHandback

Keep three things as they are. The bootstrap/pwsh split puts all 5.1 exposure in one small guarded file, with a real 5.1 CI step proving the refusal path. The step-local `Stop` inside `Invoke-Step` holds up: I measured native stderr under it on pwsh 7.7 and it does not turn a clean exit into a failure. Chocolatey now comes from a SHA256-pinned nupkg and nothing else. I also confirmed two of the spec's assumptions. Pester 6.x supports 5.1 (manifest `PowerShellVersion = '5.1'`, ships `bin/net462`). The compat canary is sound: one `??` line gives exactly one finding under the three rules with PSScriptAnalyzer 1.25.0. Four rounds have converged on the design. The two items below are small. Both sit in areas the last round rewrote.

### F1.1 The Explorer-options step fails on every fresh box: powershell.exe never sees Boxstarter's new module path

**Defect.** The spec says the `boxstarter` package "adds its module folder to the machine PSModulePath that `powershell.exe` reads". That premise is false here. A `powershell.exe` started directly by pwsh does not read the machine registry. It gets `WinPSModulePath`, which is built from the pwsh process's own `$Env:PSModulePath` with the PS7 paths removed. Since round 4, `-setup` reloads PATH only, so that value is still the one pwsh started with, before Boxstarter existed.

**Failure.**
1. On a fresh box (V4, and any rebuild of the 7900X), `Import-Module Boxstarter.WinConfig` fails in the child process.
2. The child then hits `CommandNotFound` and exits non-zero.
3. The first `-setup` therefore always ends with `1 step(s) failed: Explorer options` and exit 1, and the bootstrap passes that 1 on.
4. A second run succeeds, because a new shell reads the registry.

cruncher already has Boxstarter, so V2 will not show this.

**Measurement (documentation and source, not run on Windows).**
- `about_PSModulePath` (PowerShell-Docs, 7.5), section "Starting Windows PowerShell from PowerShell 7": "The value of `$Env:PSModulePath` is copied to `WinPSModulePath` … The `WinPSModulePath` value is used when starting Windows PowerShell."
- The same page says 5.1 at startup, when `PSModulePath` exists, uses it "as defined" (inserting only AllUsers).
- `chocolatey/boxstarter` `BuildScripts/setup.ps1`, `PersistBoxStarterPathToEnvironmentVariable`, writes the Machine and User registry values plus `env:` of its own process only. That process is choco's child, not pwsh.

**Smallest fix.** Either of these:
- Import by full path: `Import-Module (Join-Path $env:ProgramData 'Boxstarter\Boxstarter.WinConfig')`.
- The cheaper route the spec never weighed: drop Boxstarter for this step. `Set-WindowsExplorerOptions` with the four switches used writes only these HKCU values, then restarts Explorer:
  - `Explorer\Advanced` `Hidden=1`
  - `Explorer\Advanced` `HideFileExt=0`
  - `Explorer\Advanced` `ShowSuperHidden=1`
  - `Explorer\CabinetState` `FullPath=1`

  I read these from `Boxstarter.WinConfig/Set-WindowsExplorerOptions.ps1`. Four `Set-ItemProperty` calls in pwsh would remove the `powershell.exe -Command` child, the PSModulePath dependency and the N5 exception, and would make the step testable through a registry seam. `boxstarter` could then leave `choco_packages.psd1`, which drops the R18 clause and N7's caveat.

**Spec changes.** Design "Explorer options", R16 and R18. Also add to V4: "the Explorer-options step succeeds on the first run".

### F1.2 The `powershell-core` pin only reaches boxes built by the bootstrap; V5 checks it on cruncher, which never runs it

**Defect.** Only `bootstrap.ps1` step 8 runs `choco pin add -n powershell-core`. PR 2 has no other pinning code, and no code in the repo ever installed `powershell-core` through Chocolatey (I searched all history with `git log -S`; it appears only in this spec's own commits). On cruncher, V2 runs `setup_windows.ps1 -setup` directly, not the bootstrap.

**Failure.** Two outcomes, depending on how cruncher's pwsh was installed:
- If it was not installed by Chocolatey, V5's `choco pin list shows powershell-core` cannot pass.
- If the operator once installed it by hand with `choco install powershell-core`, it is unpinned. `choco upgrade all` in `-update` then upgrades the running pwsh, which is exactly the round-2 defect the pin was meant to close, and it stays open on the one real machine.

Which case applies is unmeasured. Check with `choco list --limit-output | findstr /i powershell-core`.

**Smallest fix.** Have `Install-ChocolateyPackage` (or the `-update` path) add the pin whenever `choco list` shows `powershell-core` installed. The step is idempotent. Alternatively, make V5 conditional on that query and record cruncher's pwsh source. This changes R17/R18 and V5.

### F1.3 `exit` inside `Invoke-Main` destroys the whole Pester test file

**Defect.** R14 has `Invoke-Main` exit 1 or 0, and R8 requires tests to cover `Invoke-Main`. A test that calls a function which runs `exit` does not fail just that test. It aborts the container, so every test in the file reports Failed with no error record.

**Failure.** The first test of `Invoke-Main` in `setup_windows.Tests.ps1` (about 180 tests) turns the entire file red with no diagnostic. `Invoke-Bootstrap` ("exits with its exit code") has the same problem.

**Measurement.** pwsh 7.7.0, Pester 6.1.0 (6.2.0 is not visible on PSGallery from here), Linux. The fixture was `function Invoke-Main { try {'body'} finally {'summary'}; exit 1 }`, with test `a` calling it and test `b` being `1 | Should -Be 1`. Result: `PassedCount 0, FailedCount 2`, and neither test carries an error record. The same script under `pwsh -File` gives rc=1 as intended.

**Smallest fix.** Make `Invoke-Main` and `Invoke-Bootstrap` return the code, and change the guard line to `exit (Invoke-Main @PSBoundParameters)`. Tests then assert the returned value. This changes R12, R13, R14 and R8.

### Smaller items

- **F1.4** In R25, the `shell: powershell` step must expect exit 1 from the child. As I recall, GitHub's powershell wrapper appends `exit $LASTEXITCODE`, so the step goes red unless it ends with an explicit `exit 0` after the assertion. Unmeasured. The first CI run will show it.
- **F1.5** R24 needs a third lint pass: compat rules on `bootstrap.ps1` and `setup_windows.ps1` only. R3's `runner-common.ps1` names only two lists and two settings files. Name the compat settings file and the list it applies to.
- **F1.6** The compat rules do not flag `$IsWindows`, which is the exact defect class behind this spec. Measured: a canary line `$b = $IsWindows` produced no finding. The canary proves the rules are live, not that they catch this. The real 5.1 run in R25 is the only guard, so say so.
- **F1.7** For the bootstrap's nupkg download under 5.1, specify `Invoke-WebRequest -UseBasicParsing` (or `WebClient`) and `$ProgressPreference = 'SilentlyContinue'`. As I recall, without `-UseBasicParsing`, a fresh profile can fail on the IE-engine check, and the progress bar slows downloads badly. Unmeasured; V4 in Windows Sandbox would show it.
- **F1.8** `git` is in `choco_packages.psd1`, while the bootstrap installs Git with winget. `choco list` will not see it, so Chocolatey reinstalls it, and from then on two package managers own Git. Either drop `git` from the list or record this as intended.
- **F1.9** V2 records elapsed time against a run before PR 2, but nothing decides anything from that figure. Either name the decision it feeds (the later module-speed spec) or drop it.

No previous-round `Author response` table exists, so I have no accepted or not-accepted lines.

Fix F1.1 and F1.2 before the PR 2 plan. Each is a local change: a full-path import or four registry writes, and an idempotent pin. Fold F1.3 into the PR 2 plan's test design. Everything else is wording, or apparatus that the first red run will find. Another review round would cost more than it finds. The question that decides F1.1: do you keep Boxstarter for four registry values, or write them directly and drop the package?

Recommend: stop
