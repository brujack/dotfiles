# ADR-0068: Limit the memory of each tmux session, and stop systemd-oomd ending user work

**Date:** 2026-12-25
**Status:** Accepted

## Context

Seven Claude sessions and a proof audit share `claude` (247 GiB of RAM, 628 GiB of swap). A
command that an agent starts had no memory limit, and two different killers ended whole sessions.

**The kernel, and then systemd.** The kernel ends the largest process when memory runs out.
systemd then ends everything else in that process's scope (the group of processes that systemd
keeps for one tmux pane), because the default is `OOMPolicy=stop`.

- 2026-11-15: a test run in the math session reached 239 GB. The session, nine days old, was gone.
- 2026-11-23: the kernel ended a program in a session's scope that had peaked at 227 GB. The
  session, five days old, was gone.

**`systemd-oomd`** (systemd's own program that ends work when memory is short). Ubuntu's package
tells it to watch `user@.service` and to end a whole scope or service there when tasks stall on
memory for more than 50% of 20 seconds. It ignores `OOMPolicy` and every `MemoryMax`.

- 2026-12-08: three sessions within 30 minutes. Two of them were three weeks old.
- 2026-12-25, 00:56: an audit inside its own limit of 150 GiB, because it was swapping. The audit
  that ran when this was decided was in the same state: 149 of 150 GiB and 104 GiB of swap.

ai-config#445 limits one program, the mutation gate. None of these incidents came from it.

Measured on `claude` on 2026-12-25 (systemd 259, tmux 3.6): a drop-in folder for the name prefix
(`tmux-spawn-.scope.d/`) applies to every pane's scope; a runaway is ended (exit 137) and the shell
that started it goes on; a running scope takes the new settings after
`systemctl --user daemon-reload`, with no new session.

Alternatives rejected:

- **A hook that wraps each Bash command, or a `ulimit`.** It misses MCP servers, counts each
  process on its own, and is code in the path of every command.
- **Only `OOMPolicy=continue`.** A runaway could still take the machine and the audit with it.
- **`ManagedOOMPreference=omit` for scopes** (a mark that tells `systemd-oomd` to skip them). The
  tmux server would be next. For scopes and services together it does not reach the terminals of
  Rex.
- **Leave `systemd-oomd` as it is.** Everything that it ended on `claude` since November was a
  session or an audit.
- **A smaller `/tmp`,** so that a writer gets an error before the session reaches its limit. All
  sessions share `/tmp`, and it held 39 GiB at the time.
- **A limit for Rex, now.** `workstation` has had no kill, and `rex.service` already has
  `OOMPolicy=continue`. Rex makes the groups of its terminals itself, so no systemd file sets a
  limit for one session.

## Decision

Two drop-in files, on every Linux host with an entry in `config/repo-sessions.sh`. The operator
approved both on 2026-12-25.

`~/.config/systemd/user/tmux-spawn-.scope.d/memory.conf`, for each tmux pane. A repo session has one
pane; a session with two has two limits:

```ini
[Scope]
OOMPolicy=continue
MemoryMax=25%
MemorySwapMax=8G
```

`/etc/systemd/system/user@.service.d/50-no-pressure-kill.conf`, for all users of the machine,
written with `sudo` and only where Ubuntu's `10-oomd-user-service-defaults.conf` exists:

```ini
[Service]
ManagedOOMMemoryPressure=auto
```

- **25%** is 62 GiB on `claude`. One runaway beside an audit of 150 GiB is 212 of 247.
- **8 GiB of swap**, because without a limit a runaway would move into 628 GiB of swap instead of
  ending.
- **`auto`** is systemd's own default. It undoes the `kill` that Ubuntu's package sets, so
  `systemd-oomd` no longer ends anything of a user. That covers scopes, services and Rex's
  terminals, and leaves no wrong target.

`install_repo_sessions` installs both. `-t doctor` reads the values that systemd applies, not the
files. Nothing restarts a session, the tmux server or an audit.

## Consequences

What stays possible:

- A machine that stalls on memory is no longer rescued. The audit that ran at the time had a limit
  on memory but none on swap, and held 104 GiB of swap already. Such a program can make `claude`
  slow for a long time, until most of the 628 GiB of swap is used.
- A session that writes about 70 GiB to `/tmp` loses Claude before the writer, because ending a
  process does not free its files. They go on counting until someone deletes them. Before this
  change such a session lived until `/tmp` was full. The most that a session held there at the time
  was 7 GiB, and the largest known file was 45.5 GiB.
- Several runaway sessions at once can still fill the machine, and the audit can then be the one
  that the kernel ends.
- Two large jobs in one session can reach the limit. Two runs of math-proofs' Lean tests need about
  54 GiB by its own estimate. Near the limit a session gets slower first, because the kernel takes
  back page cache (copies of files that it keeps in memory).
- A runaway made of many small processes can cost Claude's own process before the last of them.
- A command that starts its own scope has only the limit that it sets, and Rex sessions have none.

## Related

- Spec: [session-memory-limit-design](../superpowers/specs/2026-12-25-session-memory-limit-design.md)
- Plan: [session-memory-limit](../superpowers/plans/2026-12-25-session-memory-limit.md)
- ai-config#445 (memory cap on the mutation gate)
- [ADR-0059](0059-repo-sessions-on-linux-hosts-and-pinned-lan-routing.md) (repo sessions on Linux hosts)
