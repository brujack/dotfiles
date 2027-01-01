# 2026-12 Retrospective — dotfiles

Period: 2026-12-01 → 2026-12-31
Previous: [2026-11-retrospective.md](./2026-11-retrospective.md)

---

## PRs Merged This Period

GitHub search reports 109 merged PRs for the period; 50 commits on master. Titles below are grouped by theme (PR numbers from the search listing, #522–#623).

**SSH / post-quantum rollout (largest theme, ~30 PRs)**
#532 ssh-crypto-audit; #533 per-machine RSA-4096 keys, registry, keychain, PQ-only kex; #534/#535/#542/#546/#557 key registration; #537 authorized_keys render and ssh-harden; #538/#539 fleet_rsa first; #540 known_hosts_fleet; #541 UpdateHostKeys off; #543/#548 registry host names; #547/#556/#570/#572/#573/#575/#620 host-key pinning (fleet, cruncher, GitHub, infra, Proxmox, TrueNAS, work DNS); #549 ssh-harden sshd -T case fix; #551 cruncher split-port sshd; #553 Windows per-machine keys; #558 cruncher Windows sshd login; #577 drop legacy home key from agent; #578 work bind servers; #622 **retire the shared ssh keys (breaking)**.

**Rex / sessions / Warp**
#536, #564, #565, #566, #567, #589, #590 (Rex theme, dmg verification, apt pin, backend, rex-restart, workstation session); #594 tmux memory limits; #618 reception Claude tab; #531 MATH_PROOFS_WORKER_URL.

**Update / pins / packages**
#554 pinned gitleaks before hook sweep; #563 gdb, #568 tshark; #580 session-manager-plugin; #581, #582, #585, #616 gem/ruby cleanup on macOS; #583, #584 PowerShell module cleanup and update; #592 cargo builds with system openssl; #597 systemd /tmp reload retry; #599 failed gems/npm no longer reported OK; #606 apt pinned keys per source; #607 check-versions coverage; #608, #609, #612 pin bumps (go, python, yq, packer, tflint, elan, npm, cargo, uv 0.13.15, shellcheck 0.12.0, ruby 4.0.10); #611 remove terraform (OpenTofu replaces it); #617 packer/vagrant hold note.

**Gates / security / CI**
#530 hold vulnerability PRs out of automerge; #569, #571, #574 pre-push gitleaks scanning of commits and messages; #579 lint refuses joined checks bats ignores; #587 CI install-check for mutation-lines; #588 warn on stuck run records; #598 refuse a real update from an agent shell; #600 pre-push runs suite in CI's bare env; #623 refuse setup_env.sh as root; #593/#595 cadence Monday security alert and own ntfy topic; #603 Renovate works at any time; #604, #522, #528, #550, #613 dependency/lock refreshes.

**Windows / PowerShell**
#552 DISM and mongodb-shell; #555 refuse Store pwsh; #559 stop linking .cursor/plugins; #586 drop spotify/atom; #610 Microsoft 2025 key.

**Misc**
#560 nofile soft limit; #601 seventeen small backlog repairs; #602 delete pyenv rehash hook; #619 profile `home` wired name; weekly Anthropic/Claude Code digests (#523–#526, #544/#545, #561/#562, #614/#615).

## Recurring Patterns and Gotchas

- **Host-key/SSH work dominated**: each new host class (cruncher, Proxmox, TrueNAS, infra, work DNS) got its own registry + pin PR; naming mismatches recurred (#543, #548, #619).
- **Security-hardening of gates continued** from November: pre-push scanning needed follow-up (#574 scan only what the remote lacks), and #598/#623 add agent/root refusals.
- **Backlog hygiene**: a large pass cut 246 done rows and produced a 17-fix sweep (#601); many small `docs(backlog)` commits on the last days.
- **Shared-key retirement (#622)** was gated on a long checklist of per-host checks recorded as backlog commits — worked, but noisy.

## Test Health

- 140 bats files (`tests/bats-files.txt` matches the tracked count); no files added/removed relative to the manifest check.
- Commits mentioning tests: 2 (#576 Rex signal on evidence instead of delay; #591 gitleaks config allowlist test); no flaky-test reports in commit subjects. #579 adds a lint refusing joined checks bats ignores.
- Coverage figure not re-measured in this run (no CI access from the scheduled session); bash floor 91% / PowerShell 90% unchanged in CLAUDE.md.

## What Went Well

- Breaking SSH key retirement landed with documented verification steps.
- Pin bumps and check-versions coverage widened (#607, #608).
- Gate hardening: bare-env suite, gitleaks scans, root/agent refusals.

## What to Improve

- Commit mix (this period): 12 feat, 6 fix, ~25 docs commits — the backlog docs churn could be batched.
- SSH features arrived as many tiny PRs per host; a table-driven host registry PR would reduce review overhead.
- `gh pr list` (GraphQL) is blocked in scheduled sessions; the routine should use the REST search instead.

## Action Items for Next Period

1. Re-measure bash and PowerShell coverage from CI and record them.
2. Confirm no remaining dependency on the retired shared ssh keys (#622) across hosts.
3. Revisit the packer/vagrant hold (#617) and the pending Renovate behaviour change (#603).
4. Update the retrospective routine to use `gh api search/issues` instead of `gh pr list`.
5. Consolidate backlog doc commits.
