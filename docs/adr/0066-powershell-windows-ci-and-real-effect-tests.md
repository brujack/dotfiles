# ADR-0066: Gate every PR on a Windows PowerShell job, and test setup_windows.ps1 by its effects

**Date:** 2026-11-29
**Status:** Accepted

## Context

`setup_windows.ps1` and its companions ran under Pester only on the Linux `powershell` job. The
tests mocked almost every command and asserted the mocks were called, so they passed while the
script was wrong on Windows: link targets built from `~` pointed at the wrong place, `wsl`
output is UTF-16LE and was probably misread, and a missed mock would have reached the real
command. On Linux, pwsh's `~` follows `(Get-PSProvider FileSystem).Home`, not `HOME`, so a test
that "pointed HOME at TestDrive" and ran the functions for real rewrote the operator's live
`~/.claude` and `~/.gitconfig` when replayed in a fake home. An unmocked mutant once installed 129
real modules into the real home.

On the Windows runner a Pester `Mock` cannot intercept every native command: `npm` resolves to the
ExternalScript `npm.ps1`, which a mock of `npm` never sees (measured on the `windows-2025`
runner). A throwing default mock therefore has to be a global function that shadows the command.

## Decision

- **A `powershell-windows` job runs on every PR as a required gate.** It uses `windows-2025`
  (pinned rather than `windows-latest`, which is the same image today, so an image migration
  cannot turn a required job red with no code change), has no `paths` filter and no
  `continue-on-error`, and is in `auto-merge`'s `needs:`. Pester and PSScriptAnalyzer are pinned
  in `powershell_module_pins.psd1` (`Test` section) and loaded by exact version in the runners and CI.
- **Paths come from seams, never `~`.** `Get-DotfilesHome` returns `$script:DotfilesHomeOverride`
  when set and the UserProfile known folder otherwise; `Set-PowerShellProfile` takes Documents
  from `$script:DocumentsOverride`. Every real-effect test file fails closed in `BeforeAll`
  unless `(Get-DotfilesHome)`, `$env:APPDATA` and, where used, the Documents override start with
  `$TestDrive`, so a missed override stops the run before anything is written.
- **Machine-changing commands throw by default.** Each test file defines unconditional global
  functions that throw `unmocked call: <command>` for every command that would change the machine
  (`choco`, `wsl`, `git`, `npm`, `Install-Module` and the rest). Tests then add filtered mocks
  and assert exact arguments. A global function shadows an ExternalScript, which a `Mock` does not.
- **Real-effect tests use call-through spies.** Tests of the link and file functions run them
  against TestDrive and assert files and link targets on disk. The only permitted mocks of
  `New-Item`, `Copy-Item`, `Remove-Item` and `Move-Item` call through to the real cmdlet, so a
  second run can be shown to leave existing links alone.
- **Coverage is measured over `setup_windows.ps1`, `install_powershell_modules.ps1`,
  `update_powershell_modules.ps1` and `profile.ps1`, floor 90%.**

## Consequences

- Every PR waits for a Windows runner (budget 10 minutes). A Windows-only failure now blocks the
  merge instead of surfacing on the operator's machine.
- Real-effect tests are only safe because of the guard and the throwing defaults; a new test file
  that runs these functions must copy both, or it can write to the real home.
- Junction creation does nothing on Linux, so junction assertions run only on the Windows job and
  the Linux job asserts symbolic links alone.
- `CLAUDE.md` lines on the Pester prerequisites, the coverage scope, `auto-merge` needs and job
  timeouts are stale until its size ceiling allows the edit (Backlog row).

## Related

- Spec: `docs/superpowers/specs/2026-11-28-powershell-real-testing-design.md`
- Plan: `docs/superpowers/plans/2026-11-28-powershell-real-testing.md`
- PR: dotfiles#509
- ADR-0057: 14-day cooldown for pinned versions
