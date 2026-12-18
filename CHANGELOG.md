# Changelog


## Bug Fixes

- keep UpdateHostKeys off, per the fleet spec (#541)

- one registry host name for ssh-keys and the audit (#543)

- give every fleet host name its full name (#548)

- read sshd -T keywords case-insensitively in ssh-harden (#549)

- load DISM via Windows PowerShell, install mongodb-shell (#552)

- refuse setup under Microsoft Store pwsh (#555)

- log in to cruncher's Windows sshd as bruja (#558)



## Documentation

- mark PQ ssh PR3 plan done

- PQ ssh PR5a plan and R22/R26 amendments

- mark PQ ssh PR5a plan done

- PQ ssh PR5b plan (RSA host-key pin)

- mark PQ ssh PR5b plan done

- amend PQ ssh R20/R21 for cruncher's measured state

- PQ ssh PR4 cruncher split-port sshd plan

- mark PQ ssh PR4 cruncher plan done

- add the DONE banner to the PQ ssh PR4 plan

- native-Windows per-machine ssh keys (cruncher-win)

- revise Windows ssh keys after Step 8 round 1

- revise Windows ssh keys after Step 8 round 2

- name the round-2 revision commit

- revise Windows ssh keys after Step 8 round 3

- 2026-12-16-windows-per-machine-ssh-keys-design external review round 1

- approve Windows per-machine ssh keys; amend world-class R10, R26, V4

- native-Windows per-machine ssh keys plan

- four Windows ssh-keys review findings

- mark windows-ssh-keys done (dotfiles#553)

- native Windows per-machine ssh keys in README

- gitleaks 8.30.1 fleet install design

- gitleaks install per version, refresh all slots

- gitleaks bounded rollout, stale-checkout warning

- gitleaks stale-checkout seam and quote parsing

- 2026-12-16-gitleaks-fleet-install-design external review round 1

- approve gitleaks fleet install, record dispositions

- gitleaks fleet install plan

- four gitleaks install review findings

- mark gitleaks-fleet-install done (dotfiles#554)

- three cruncher ssh findings

- setup_windows needs the MSI pwsh (dotfiles#555)

- cruncher-win login; close its backlog row (dotfiles#558)



## Features

- fleet_rsa first for bare claude/workstation on Linux (#538)

- fleet_rsa first for every bare fleet hostname (#539)

- track fleet host keys in known_hosts_fleet (#540)

- pin RSA host keys for the fleet hosts (#547)

- cruncher split-port sshd for the PQ rollout (#551)

- per-machine ssh keys on native Windows (#553)

- install pinned gitleaks per version before the hook sweep (#554)

- pin cruncher's RSA-4096 host keys (#556)


