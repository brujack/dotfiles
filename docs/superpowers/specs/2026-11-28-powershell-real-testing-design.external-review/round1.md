Tools: Read, Bash, SubagentHandback

The spec is sound where it matters most. The `Get-DotfilesHome` seam plus a fail-closed `$TestDrive` guard is the right answer to "`HOME` does not move `~`". The fail-closed default mocks are the right answer to "a missed mock reaches the real command on Windows". Landing the tests before the fixes gives V2 real evidence, not a claim. I confirmed the seam works under Pester 6.2.0. `$script:DotfilesHomeOverride` set in a file-level `BeforeAll` is visible to a dot-sourced function inside `It`. `$TestDrive` is the same across `Describe` blocks. A dot-sourced `param([bool]$OnUnix ...)` followed by `Remove-Variable` leaves nothing behind. Do not change any of these.

## F1.1 R7's second-run check always fails on Linux, because the junctions are never created there

`Set-ClaudeConfig` makes 5 links: 2 symlinks (`settings.json`, `CLAUDE.md`) and 3 junctions (`skills`, `commands`, `standards`). On Linux the junction `New-Item` creates nothing. So on the second run `Get-Item` finds no link, and `New-SafeLink` calls `New-Item` again for each junction. R7 asserts that `New-Item` was not called at all during the second run, and says only "on Linux it covers the symlink links". The assertion itself is not limited to symlinks. Its first half, "created as many links as the fixture defines", also fails on Linux, where 2 of 5 links exist.

- **Concrete failure:** the Linux `powershell` job is red on the final, fixed code. It is a required job, so every PR is blocked. The tempting quick fix is to wrap the whole test in `-Skip:(-not $IsWindows)`. That would quietly drop the symlink check on Linux, which is the opposite of R10.
- **Measurement:** pwsh 7.7.0, Pester 6.2.0, Linux 7.0.0-43. I used a cut-down `New-SafeLink` (existing-target compare, then `New-Item` Junction or SymbolicLink) with one symlink and one junction under a TestDrive home. After the first run only the symlink existed. The second run used the spy `Mock New-Item { & $ExecutionContext.InvokeCommand.GetCmdlet('New-Item') @PesterBoundParameters }` and `Should -Invoke New-Item -Exactly -Times 0`. Result: `Expected New-Item to be called 0 times exactly, but was called 1 time ... New-Item -ErrorAction Stop -ItemType 'Junction' -Value '/tmp/Pester_lj5m/src/d' -Path @('/tmp/Pester_lj5m/dst/d')`.
- **Smallest fix (changes R7):** on Linux, count only the symlinks the fixture defines. Assert `Should -Invoke New-Item -Exactly -Times 0 -ParameterFilter { $ItemType -eq 'SymbolicLink' }`. On Windows, keep the unfiltered assertion. The same per-OS split applies to `Set-CursorConfig`, which has 4 junctions and 2 files.
- **Alternative:** make `New-SafeLink -Junction` create a symbolic link when not on Windows. Today it prints `Linked:` and creates nothing. Then Linux covers all links, at the cost of a test-motivated branch in production code. Record which one you chose.

## Smaller items

- **F1.2** R13 requires `$env:WSL_UTF8 = '1'` during the `wsl --status` call and the old value restored afterwards. R14 tests neither, so a version that never sets it, or sets it and leaks it, passes. Fix: in the `wsl` mock, record `$env:WSL_UTF8` at call time and assert it is `'1'`. After the call, assert the previous value is back, including the unset case. Add this to R14.
- **F1.3** The R6 rationale says `[IO.Path]::GetFullPath` makes a short `RUNNER~1` path equal to the long form. As I recall, .NET (Core) `GetFullPath` does not expand 8.3 short names; that took `GetLongPathNameW`. I did not measure this, because no Windows host was available. If the stored junction target and the wanted target differ only in short versus long form, the Windows second-run test goes red. That is visible, not silent, so V2 will settle it. Drop the `RUNNER~1` claim from the text, or measure it in the V2 run.
- **F1.4** R15 says "the repo's `profile.ps1`" but does not say how the path is built: from `$PSScriptRoot`, or from `Get-DotfilesHome` plus `git-repos/personal/dotfiles`. The choice decides what the fixture must contain and what "a link resolving to the repo's profile" is compared against. Name the source in R15.
- **F1.5** The fail-closed list (R11, N3) is limited to `setup_windows.Tests.ps1`. It omits `Install-Module`, `Update-Module` and `Set-PSRepository`, which the install and update scripts call. Those scripts are now in the coverage path. Their tests use unfiltered `Mock ... { }` today, so nothing leaks now. But N4 ("no test writes outside TestDrive") is enforced for them only by convention. On `claude` a missed mock would install into the real `~/.local/share/powershell/Modules`. Add them to N3, or state that the boundary is accepted.
- **F1.6** Scope is wider than testing: `Set-PowerShellProfile` is a new production feature, along with the profile startup rework and the deletion of the three AWS helpers. Each is justified in the spec, and the first two are operator-driven. There is no need to split now. Record in the spec that the startup work rides on this harness by choice, so the backlog row is not read as "testing only".

There is no previous `Author response` table (no `## External Review` section exists yet), so there are no accepted or not-accepted lines.

What I checked and did not raise:
- The `if ($IsWindows)` dispatcher when the tests dot-source the script on Windows. It is inert, because the switches bind false.
- The root `make test` and pre-push hook. Neither runs pwsh, so the tests-first commits can be pushed red.
- The `Test` section in the pins file. `Get-ModulePin` and `Import-PinnedModule` read only `Common` and `Unix`, so they ignore it.
- `Remove-Variable OnUnix` scoping.
- `TestDrive` lifetime across blocks.

F1.1 must be fixed before the plan, since as written it is a guaranteed red on the required Linux job. The rest can go into the plan. The design has stopped moving: every finding this round is about test apparatus or wording, and the first red tests will find whatever remains. I recommend no further round.

Recommend: stop
