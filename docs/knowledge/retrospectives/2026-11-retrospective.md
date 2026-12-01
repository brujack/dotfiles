# 2026-11 Retrospective — dotfiles

Period: 2026-11-01 → 2026-11-30
Previous: [2026-10-retrospective.md](./2026-10-retrospective.md)

---

## PRs Merged This Period

49 PRs merged.

| # | Title | Merged |
|---|-------|--------|
| #463 | feat(uv): pin uv for the requirements renderings and lock check | Nov 19 |
| #464 | chore(claude): disable code-review and code-simplifier | Nov 19 |
| #465 | chore: remove Teleport | Nov 19 |
| #466 | feat(repo-sessions): per-repo tmux sessions, boot unit, LAN-aware ssh | Nov 20 |
| #467 | docs: add Anthropic weekly features digest 2026-11-16 | Nov 20 |
| #468 | docs: add Claude Code weekly features digest 2026-11-16 | Nov 20 |
| #469 | fix(digest): open a scoped PR instead of a bare push | Nov 20 |
| #470 | fix(ssh): offer id_rsa after home on the direct route | Nov 20 |
| #471 | fix(warp): update-laptop falls back to laptop-1 | Nov 20 |
| #472 | feat(warp): local working tabs for studio, reception and laptop | Nov 20 |
| #473 | feat(warp): reorder the Studio's tabs; ansible-local sets ENV | Nov 20 |
| #474 | feat(zshenv): load the progress mod via CLAUDE_CODE_PLUGIN_DIRS | Nov 21 |
| #475 | fix(test): isolate macos.bats path constants from real HOME | Nov 21 |
| #476 | test: run every bats suite under a sentinel HOME | Nov 22 |
| #477 | fix(security): scrub ntfy credentials from cadence detector and redact notifications | Nov 22 |
| #478 | fix(test): make clone and listener checks TMPDIR-shape proof | Nov 22 |
| #479 | feat(doctor): check installed hooks and ggshield authentication | Nov 22 |
| #480 | fix(security): drop unused gitleaks path allowlists | Nov 22 |
| #481 | fix(security): load Google Cloud creds per command | Nov 22 |
| #482 | fix(hooks): account for every cloned repo in the hook config | Nov 22 |
| #483 | feat(doctor): flag symlinked hooks that drift from the default branch | Nov 22 |
| #484 | feat(doctor): warn on .gitguardian config that sets ggshield ignore rules | Nov 23 |
| #485 | fix(zsh): put pyenv shims on PATH without activation | Nov 23 |
| #486 | feat(perf): hold perf_event_paranoid at 2 on devtools hosts | Nov 25 |
| #487 | docs(constants): note JSCPD_VER bump needs ai-config | Nov 25 |
| #488 | feat(pre-push): run the push-time gates through ai-config's stub | Nov 25 |
| #489 | fix(security): gate sudo seams on BATS_TEST_TMPDIR | Nov 26 |
| #490 | fix(security): harden Windows PowerShell setup | Nov 26 |
| #491 | fix(security): honour checksum and root-path seams only under bats | Nov 26 |
| #492 | fix(security): honour root-path and install seams only under bats | Nov 27 |
| #493 | fix(npm): install pinned globals through Homebrew npm, never the system npm | Nov 27 |
| #494 | test: keep workflows e2e tests off real /etc paths | Nov 27 |
| #495 | fix(security): honour verifier and trust-anchor seams only under bats | Nov 27 |
| #496 | fix(security): honour the AWS verifier and key seams only under bats | Nov 27 |
| #497 | test: run the root-path and refusing-sudo guards across the whole suite | Nov 27 |
| #498 | fix(test): hold the SIGINT control's gap open until the leaf reports it | Nov 27 |
| #499 | docs: add Anthropic weekly features digest 2026-11-23 | Nov 27 |
| #500 | docs: add Claude Code weekly features digest 2026-11-23 | Nov 27 |
| #501 | fix: open the weekly digest PR from a workflow, since the routine cannot | Nov 28 |
| #502 | feat(brew): install SolidCraft on devtools macs | Nov 28 |
| #504 | ci: fail a shard that wrote to the real host roots | Nov 28 |
| #505 | fix(deps): install checkov from Homebrew, outside the shared uv lock | Nov 28 |
| #506 | feat: install Superlogical Rex on devtools hosts | Nov 28 |
| #507 | build(deps): pin zizmor 1.32.0 and clear workflow security findings | Nov 28 |
| #508 | fix(macos): install tflint as the pinned release binary | Nov 28 |
| #509 | feat(ps): PowerShell tests run on Windows and check real effects | Nov 29 |
| #510 | refactor(ps): world-class pass PR 1, lint and restructure with no behaviour change | Nov 30 |
| #513 | fix(zsh): drop oh-my-zsh git plugin in agent shells | Nov 30 |
| #514 | feat(powershell): world-class pass PR 2: bootstrap, failure reporting, Chocolatey trust | Dec 1 |

---

## Recurring Patterns and Gotchas

### Test isolation gaps caught by systematic seam audit

November's dominant theme was a broad audit of test seams: a cluster of `fix(security)` PRs (#489–#496) gated sudo-call overrides, checksum seams, root-path seams, and AWS/verifier overrides on `BATS_TEST_TMPDIR`. Before this work, those seams were activated by any export of the right variable — including from a developer shell — meaning production code could silently pick them up. The fix is consistent: every seam now checks `[[ -n ${BATS_TEST_TMPDIR} ]]` before activating. The lesson: test seam variables need an isolation guard, not just a default.

The same pattern was reinforced at the CI level: #504 fails a shard when it detects writes to real host paths (`/etc`, `/usr/local/bin`), giving a CI-level trip wire for any future seam regression.

### Security hardening cluster (Nov 22–27)

Ten security PRs landed in a six-day window: credential scrubbing in the cadence ntfy path (#477), Google Cloud creds loaded per-command (#481), dropping stale gitleaks allowlists (#480), and hardening the Windows PowerShell bootstrap (#490). These were driven by a systematic review pass rather than incident response — a good sign.

### PowerShell world-class pass (three PRs)

#509 added real-effects Windows testing, #510 did the structural refactor, and #514 (landed Dec 1) completed the bootstrap and failure-reporting work. This was planned across a spec document (`docs/superpowers/specs/2026-11-29-powershell-worldclass-design.md`), which itself was the most-revised file in November (12 commits). The two-PR split (lint/restructure first, behaviour second) made review tractable.

### Sentinel HOME enforcement

#476 made the sentinel-HOME requirement universal by adding `suite_isolation.bash` sourcing to all remaining test directories. #475 fixed a macOS test file that had been reading real-HOME paths directly. These were prerequisites for the security seam work — an unsandboxed HOME would have made some seam tests meaningless.

### Weekly digest automation friction

The digest PRs (#469, #501) show a recurring pattern: the automated routine that generates them cannot open its own PRs directly and has needed two workaround fixes in quick succession. Worth revisiting whether the workflow design is right.

### Checkov moved out of uv lock

#505 moved checkov to Homebrew to avoid conflicts in the shared `uv.lock`. This is a maintenance simplification — checkov's dependency footprint was causing resolution friction with the other packages in `pyproject.toml`.

---

## Test Health

- **Sentinel HOME coverage**: Now enforced across every test directory via `suite_isolation.bash`. This closed a long-standing gap where some test suites could read or write `$HOME` unexpectedly.
- **CI shard guard**: #504 added a CI-level assertion that no shard wrote to real system paths. This is a belt-and-suspenders guard on top of the seam audit.
- **SIGINT timing fix** (#498): A race in the SIGINT control gap was masked by the test not waiting for the leaf process to report readiness — fixed with a proper synchronisation point.
- **TMPDIR-shape proof fixes** (#478): Clone and listener path assertions were fragile under differently-shaped `TMPDIR` values; fixed to be path-shape agnostic.
- No coverage regressions reported in CI.

---

## What Went Well

- The security seam audit was systematic and self-reinforcing: each PR in the #489–#496 cluster used the same idiom, making review fast.
- The PowerShell world-class pass followed its spec document closely and split cleanly across three PRs.
- Sentinel HOME enforcement is now complete — a task that had been deferred for several months.
- `zizmor` 1.32.0 was pinned with the workflow security findings cleared (#507), keeping the CI security scan clean.
- The cadence ntfy credential scrubbing (#477) was identified and fixed before any leakage incident.

---

## What to Improve

- **Digest workflow**: Two fixes in one month for the same automated PR-opening flow (#469, #501) suggests the design needs a stable solution rather than patches.
- **seam guard pattern documentation**: The `[[ -n ${BATS_TEST_TMPDIR} ]]` guard is now the canonical idiom but lives only in CLAUDE.md. Consider adding a brief section to `dotfiles-test-seams.md` with the rationale and a concrete example.
- **PowerShell CI coverage floor**: The 90% floor is tracked; now that real-effects testing is in place (#509), watch for coverage gaps when new Pester tests run against the real Windows environment vs. the mocked environment.
- **Checkov Homebrew pin**: Needs a version pin and a `check-versions` entry if it is to be maintained intentionally, since Homebrew formulae auto-update.

---

## Action Items for Next Period

1. Stabilise the weekly digest PR workflow — either fix the routine's permissions to open PRs directly, or document the expected workflow clearly so the workaround does not need to be patched again.
2. Add a `dotfiles-test-seams.md` entry documenting the `BATS_TEST_TMPDIR` guard idiom, with the rationale from the November security audit.
3. Add `checkov` to `check-versions` with a Homebrew pin so version drift is visible.
4. Confirm PowerShell coverage stays above 90% with the new real-effects tests (#509) on the first Windows CI run.
5. Review `perf_event_paranoid` (#486) on the next devtools host setup to verify the conf precedence logic works as expected in practice.
