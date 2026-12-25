# Changelog


## Bug Fixes

- scan what the remote lacks, not stale refs (#574)

- drop the legacy home key from the ssh agent (#577)



## Documentation

- record rex backend V7 gate

- record rex backend V2 gate

- add Rex.app client preferences (R16, R17, V9)

- rex session backend PR1 plan

- rex safe restart design

- mark rex session backend PR1 done

- document the rex repo-session backend in README

- lint for fd 9 in tracked shell

- rex-restart detaches and fails closed (lens round 1)

- rex-restart round 2: strays by origin, terminal-only confirm, 12h wait

- rex-restart round 3: strays by kind, re-list each poll

- notify when rex.service runs a replaced binary

- 2026-12-22-rex-safe-restart-design external review round 1

- approve rex safe restart design

- record rex-restart gates V1, V2(a-d), V3

- record rex-restart V2(e): ids stable, resume blocked by R12 hook

- record rex-restart dispositions and R12 shipped

- rex safe restart implementation plan

- mark rex-safe-restart Done (dotfiles#567)

- ssh-crypto-audit --algs design

- retire ssh-crypto-audit --algs

- TrueNAS ssh is a manual operator task

- TrueNAS ssh is hardened; log a flaky rex test

- every ssh server is pinned

- name the keys the agent drops; note the work bind servers

- drop the CI token row, add the Pillow alert

- add Anthropic weekly features digest 2026-12-14 (#544)

- add Claude Code weekly features digest 2026-12-14 (#545)

- add Anthropic weekly features digest 2026-12-21 (#561)

- add Claude Code weekly features digest 2026-12-21 (#562)



## Features

- Rex backend, managed Rex config and doctor checks (#566)

- rex-restart, a safe restart of rex.service for Claude panes (#567)

- install tshark on every Ubuntu host (#568)

- scan pushed commits with gitleaks (#569)

- pin GitHub to its RSA host key (#570)

- scan commit and tag messages (#571)

- trust and pin eight infra RSA host keys (#572)

- trust and pin the Proxmox RSA host keys (#573)

- trust and pin the TrueNAS RSA host key (#575)

- reach the work bind servers from the work Macs (#578)

- refuse joined checks that bats ignores (#579)

- install session-manager-plugin and add ssh lab (#580)

- stop generating documentation for installed gems (#581)

- remove the gems of old rubies on macOS (#582)

- remove old module versions after an update (#583)

- update PowerShell modules with everything else (#584)

- remove rubies older than the pinned one (#585)



## Testing

- signal the worker on evidence, not after a delay (#576)


