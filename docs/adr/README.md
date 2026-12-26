# Architectural Decision Records

Cross-cutting decisions that apply across personal repos. Repo-specific decisions live in that repo's own `docs/adr/`.

| ADR                                                              | Title                                                                                       | Date       | Status                                                |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------------------------- | ---------- | ----------------------------------------------------- |
| [0001](0001-use-bats-for-shell-testing.md)                       | Use BATS for shell testing                                                                  | 2026-03-27 | Accepted                                              |
| [0002](0002-use-gitleaks-for-secret-scanning.md)                 | Use gitleaks for secret scanning                                                            | 2026-04-08 | Accepted                                              |
| [0003](0003-profile-capability-model-for-machine-detection.md)   | Profile/capability model for machine detection                                              | 2026-03-31 | Accepted                                              |
| [0004](0004-lib-modular-structure-for-setup-env.md)              | Modular lib/ structure for setup_env.sh                                                     | 2026-03-31 | Accepted                                              |
| [0005](0005-require-secrets-guarding-in-all-personal-repos.md)   | Require secrets guarding in all personal repos                                              | 2026-04-09 | Accepted                                              |
| [0006](0006-shell-script-testability-conventions.md)             | Shell script testability conventions                                                        | 2026-04-11 | Accepted                                              |
| [0007](0007-branch-protection-automation.md)                     | Codify branch protection via script                                                         | 2026-05-19 | Superseded 2026-12-25 (script deleted, ai-config#442) |
| [0008](0008-bash-coverage-ps4-xtrace.md)                         | Use PS4 xtrace for bash coverage measurement                                                | 2026-06-01 | Accepted (amended 2026-08-07, 2026-08-09, 2026-08-14) |
| [0009](0009-powerlevel10k-removal-starship-sole-prompt.md)       | Powerlevel10k removal — Starship as sole prompt                                             | 2026-05-27 | Accepted                                              |
| [0010](0010-renovate-replacing-dependabot.md)                    | Renovate replacing Dependabot for dependency updates                                        | 2026-05-18 | Accepted (amended 2026-08-23)                         |
| [0011](0011-linux-sh-split-ubuntu-shared.md)                     | linux.sh split into linux_ubuntu.sh and linux_shared.sh                                     | 2026-04-28 | Accepted                                              |
| [0012](0012-brewfile-drift-detection.md)                         | Brewfile drift detection in update summary                                                  | 2026-04-29 | Accepted                                              |
| [0013](0013-no-curl-bash-installs.md)                            | Replace curl\|bash installers with verified installs                                        | 2026-06-22 | Accepted                                              |
| [0014](0014-state-ledger-cmdb-integration.md)                    | State-ledger CMDB integration for update run metadata                                       | 2026-06-28 | Accepted (amended 2026-09-09)                         |
| [0015](0015-release-sbom-vulnerability-monitoring.md)            | Continuous vulnerability monitoring of release SBOMs                                        | 2026-07-16 | Accepted                                              |
| [0016](0016-auto-install-git-hooks.md)                           | Auto-install git hooks across personal repos                                                | 2026-07-28 | Accepted                                              |
| [0017](0017-pre-push-trigger-fail-closed.md)                     | The pre-push trigger fails closed                                                           | 2026-08-01 | Accepted                                              |
| [0018](0018-gnu-make-4-on-macos.md)                              | GNU Make 4.x on macOS                                                                       | 2026-08-13 | Accepted                                              |
| [0019](0019-shebang-derived-lint-scope.md)                       | Shebang-derived shell lint scope                                                            | 2026-08-15 | Accepted                                              |
| [0020](0020-single-identity-table-across-bash-and-zsh.md)        | Single identity table across bash and zsh                                                   | 2026-08-17 | Accepted (amends 0003)                                |
| [0021](0021-hand-typed-test-oracle-for-the-identity-table.md)    | Hand-typed test oracle for the identity table                                               | 2026-08-18 | Accepted                                              |
| [0022](0022-ci-dependency-slices-by-purpose.md)                  | CI dependency renderings sliced by purpose                                                  | 2026-08-23 | Accepted                                              |
| [0023](0023-identity-table-load-failure-diverges-by-shell.md)    | Identity table load failure diverges by shell                                               | 2026-08-23 | Accepted (amends 0020)                                |
| [0024](0024-launchagent-for-the-renovate-held-cadence.md)        | LaunchAgent for the Renovate held-major cadence                                             | 2026-08-25 | Accepted                                              |
| [0025](0025-no-mechanical-guard-for-ci-job-timeouts.md)          | No mechanical guard for CI job timeout-minutes                                              | 2026-08-27 | Accepted                                              |
| [0026](0026-cadence-detector-contract-is-two-streams.md)         | The cadence detector contract is two streams, and stderr is published                       | 2026-08-28 | Accepted                                              |
| [0027](0027-update-run-exit-code-from-section-status.md)         | The update run's exit code                                                                  | 2026-08-29 | Accepted                                              |
| [0028](0028-awscli-download-signature-verification.md)           | AWS CLI download signature verification                                                     | 2026-09-01 | Accepted                                              |
| [0029](0029-gate-gpu-provisioning-on-hardware-not-capability.md) | Gate GPU provisioning on hardware, not a profile capability                                 | 2026-09-12 | Accepted                                              |
| [0030](0030-dry-run-gates-outbound-writes.md)                    | `--dry-run` gates outbound writes, and fails closed                                         | 2026-09-14 | Accepted                                              |
| [0031](0031-gnu-coreutils-precedence-on-resolute.md)             | GNU coreutils precedence on resolute (Ubuntu 26.04)                                         | 2026-09-15 | Accepted                                              |
| [0032](0032-pyenv-rehash-hook.md)                                | A tracked pyenv rehash hook, installed as a copy                                            | 2026-09-17 | Accepted                                              |
| [0033](0033-hook-target-at-depth-one-and-sweep-threat-model.md)  | Git-hooks sweep resolves the target one level down; threat model excludes your own checkout | 2026-09-18 | Accepted                                              |
| [0034](0034-claude-plugins-from-ai-config-settings.md)           | Claude plugin provisioning reads ai-config's `settings.json`                                | 2026-09-19 | Accepted                                              |
| [0035](0035-parallel-bats-under-a-validated-jobs-knob.md)        | `make test` runs bats in parallel under a validated `JOBS` knob                              | 2026-09-21 | Accepted                                              |
| [0036](0036-claude-md-rule-bullets-with-knowledge-pointers.md) | CLAUDE.md carries rule bullets; narratives live in ai-config knowledge | 2026-09-26 | Accepted |
| [0037](0037-macos-suite-gates-merge.md) | The macOS test suite gates merge | 2026-10-02 | Accepted |
| [0038](0038-master-guard-default-deny.md) | The direct-to-master guard is default-deny | 2026-10-02 | Superseded by ai-config ADR-0091 (2026-10-31) |
| [0039](0039-apt-keys-are-scoped-and-pinned.md) | Third-party apt keys are scoped and pinned, never global | 2026-10-03 | Accepted |
| [0040](0040-apt-conffile-prompts-answered-unattended.md) | apt/dpkg conffile prompts are answered unattended | 2026-10-03 | Accepted |
| [0041](0041-ubuntu-installs-stage-then-rename-and-stamp.md) | Ubuntu installs stage, then rename, and stamp on success | 2026-10-05 | Accepted |
| [0042](0042-credentials-reach-curl-on-stdin.md) | GitHub credentials reach curl on stdin, and credential-carrying seams are allowlisted | 2026-10-07 | Accepted |
| [0043](0043-executed-installer-pins-are-report-only.md) | Pins on executed installers are report-only, checked against the installer's own history | 2026-10-08 | Accepted |
| [0044](0044-host-kernel-limits-persist-via-sysctl-d.md) | Host kernel limits persist via sysctl.d, never lowering a higher value | 2026-10-08 | Accepted |
| [0045](0045-tracked-zshenv-for-non-interactive-macos-python3.md) | A tracked .zshenv puts Homebrew's python3 first for non-interactive macOS zsh | 2026-10-11 | Accepted |
| [0046](0046-release-asset-pins-from-the-github-api-digest.md) | Release asset pins come from the GitHub API digest | 2026-10-14 | Accepted |
| [0047](0047-claude-md-size-ceiling.md) | CLAUDE.md has a hard size ceiling, one line per rule | 2026-10-18 | Accepted |
| [0048](0048-tmp-mount-inode-ceiling.md) | tmp.mount inode ceiling via drop-in | 2026-10-20 | Accepted |
| [0049](0049-pre-push-refuses-a-push-not-at-the-tested-tree.md) | pre-push refuses a push whose refs are not at the tested tree | 2026-10-22 | Accepted |
| [0050](0050-ai-config-links-come-from-the-tracked-list.md) | ai-config links come from git's tracked list | 2026-10-25 | Accepted |
| [0051](0051-pre-push-tests-a-dirty-tree-in-a-clean-checkout.md) | pre-push tests a dirty tree's pushed commit in a clean checkout | 2026-10-25 | Accepted |
| [0052](0052-pre-commit-triages-the-ggshield-exit-code.md) | pre-commit triages the ggshield scan exit code | 2026-10-30 | Accepted |
| [0053](0053-shard-test-macos-by-cpu-seconds.md) | Shard test-macos across three runners, weighted by CPU seconds | 2026-10-31 | Accepted |
| [0054](0054-single-linux-gate-sharded-coverage.md) | One sharded, traced Linux gate replaces the untraced test job and bash-coverage | 2026-10-31 | Accepted |
| [0055](0055-prune-claude-plugin-project-records.md) | Prune Claude plugin project records after user-scope updates | 2026-11-05 | Accepted |
| [0056](0056-weekly-uv-lock-refresh-workflow.md) | Weekly uv.lock refresh as a bot PR from a split-trust workflow | 2026-11-08 | Accepted |
| [0057](0057-uv-lock-refresh-release-cooldown.md) | Per-package 14-day release cooldown in the weekly uv.lock refresh | 2026-11-09 | Accepted |
| [0058](0058-pinned-uv-for-renderings-and-lock-check.md) | Pin uv for the requirements renderings and the lock check | 2026-11-19 | Accepted |
| [0059](0059-repo-sessions-on-linux-hosts-and-pinned-lan-routing.md) | Repo sessions on the Linux hosts, with LAN routing pinned by host key | 2026-11-20 | Accepted |
| [0060](0060-bats-suite-hooks-sentinel-home.md) | Bats suite hooks give every run a sentinel HOME | 2026-11-21 | Accepted |
| [0061](0061-doctor-hook-identity-and-ggshield-probe.md) | Doctor judges hook identity by name-matched source and probes ggshield with `quota` | 2026-11-22 | Accepted |
| [0062](0062-ci-root-writes-scan.md) | CI scans the real root directories for suite writes | 2026-11-27 | Accepted |
| [0063](0063-checkov-from-homebrew.md) | Install checkov from Homebrew, outside the shared uv lock | 2026-11-28 | Accepted |
| [0064](0064-superlogical-rex-install.md) | Install Superlogical Rex from its signed apt repo and notarized dmg | 2026-11-28 | Accepted |
| [0065](0065-tflint-pinned-release-binary.md) | Install tflint as a pinned release binary on every platform, accepting its BUSL terms | 2026-11-28 | Accepted |
| [0066](0066-powershell-windows-ci-and-real-effect-tests.md) | Gate every PR on a Windows PowerShell job, and test setup_windows.ps1 by its effects | 2026-11-29 | Accepted |
| [0067](0067-post-quantum-ssh-rsa-keys-and-measured-rollout.md) | Post-quantum ssh key exchange, RSA-4096 keys, and a measured rollout | 2026-12-12 | Accepted |
| [0068](0068-session-memory-limit.md) | Limit the memory of each tmux session, and stop systemd-oomd ending user work | 2026-12-25 | Accepted |
