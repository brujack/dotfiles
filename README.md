# dotfiles

![bash coverage](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/brujack/dotfiles/coverage-data/bash.json)
![PowerShell coverage](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/brujack/dotfiles/coverage-data/powershell.json)

Personal development environment bootstrap for macOS, Linux (Ubuntu), and Windows/WSL.

## What This Does

Running `setup_env.sh -t setup` on a fresh machine:

- Creates `~/git-repos/personal/` and clones related repos
- Installs all tools defined in `Brewfile` (via Homebrew)
- Symlinks dotfiles from this repo into `$HOME` (`.zshrc`, `.vimrc`, `.tmux.conf`, `.gitconfig_*`, etc.)
- Symlinks the Claude Code and Cursor config items git tracks in the `ai-config` repo into `~/.claude/` and `~/.cursor/` (see [ADR-0050](docs/adr/0050-ai-config-links-come-from-the-tracked-list.md))
- Installs Oh-My-Zsh, Starship, tpm (tmux plugins), pyenv, rbenv, and Ansible virtualenv
- Sets zsh as the default shell
- Applies macOS system defaults (`.osx.sh`)
- On Linux **only if an NVIDIA card is detected** (PCI vendor `10de`): installs the pinned NVIDIA driver and the container toolkit, so Docker and `ollama` can reach the GPU. Machines without one — including WSL2, where the driver lives on the Windows side — skip this entirely. See [ADR-0029](docs/adr/0029-gate-gpu-provisioning-on-hardware-not-capability.md)

## Prerequisites

**macOS:**

- Xcode Command Line Tools: `xcode-select --install`
- SSH key configured for GitHub (needed to clone via `git@github.com:...`)

**Linux (Ubuntu 24.04 Noble or 26.04 Resolute Raccoon):**

- `sudo apt-get install -y git curl`
- SSH key configured for GitHub

**All platforms:**

- This repo cloned to `~/git-repos/personal/dotfiles` — the path is hardcoded in `lib/constants.sh`
- The companion `ai-config` repo at `~/git-repos/personal/ai-config` (Claude Code and Cursor config live there)

## Getting Started

### 1. Fork and customize

This is a personal dotfiles repo. Before using it on your own machine:

1. Fork the repo on GitHub
2. Add your machine's hostname to `config/profiles.sh`:

```bash
declare -A PROFILE_MAP=(
  [my-macbook]="personal_laptop"      [my-macbook-1]="personal_laptop"
  ...
)
```

**Add both names.** `hostname -s` returns a different value depending on which
interface is active — many machines report `<name>` on wired and `<name>-1` on
wireless. A machine mapped under only one of them resolves `PROFILE=unknown` with
**zero** capabilities whenever it is on the other, and nothing reports it: `unknown`
is a well-formed answer, so the Brewfile drift check silently skips every
capability-gated entry and the snap/flatpak branches go dark. Run
`./setup_env.sh -t doctor` after adding a machine — it fails on an unmapped hostname
and names it.

**A broken table is a different failure from an unmapped hostname, and it stops
setup rather than degrading it.** If `config/profiles.sh` cannot be sourced at all —
a syntax error introduced while editing it, or the file made unreadable — `-t setup`,
`-t setup_user`, `-t update` and the rest abort with `Refusing to continue` instead
of provisioning a machine with no identity. `-t doctor` and `-t check-versions` still
run, deliberately, so you can see what broke:

```
[FAIL] PROFILE: config/profiles.sh did not load this run — any PROFILE value shown
       above came from the parent shell, not from this process.
```

An unmapped hostname is the milder case above and still provisions.

See [Machine Profiles](#machine-profiles) for available profiles and their capabilities.

### 2. Clone to the required path

```bash
mkdir -p ~/git-repos/personal
git clone git@github.com:<your-fork>/dotfiles.git ~/git-repos/personal/dotfiles
cd ~/git-repos/personal/dotfiles
```

> **Note:** The path `~/git-repos/personal/dotfiles` is required. `lib/constants.sh` hardcodes this location.

### 3. (Optional) Set up machine-local config

Copy the example and add secrets/overrides that should not be committed:

```bash
cp config/local.sh.example config/local.sh
```

### 4. Bootstrap and run setup

**macOS:**

```bash
# One-time: installs Homebrew and bash 5
./scripts/bootstrap_mac.sh

# Full setup (installs everything)
./setup_env.sh -t setup --brew-install --mas-install
```

**Linux (Ubuntu):**

```bash
# One-time: installs Homebrew prerequisites + Homebrew
./scripts/bootstrap_linux.sh

# Full setup
./setup_env.sh -t setup
```

Never put `sudo` before `setup_env.sh`: it calls `sudo` itself where a step needs it, and it refuses to run as root.

### 5. Post-setup

```bash
# Restart your shell to pick up the new config
exec zsh
```

**If setup installed the NVIDIA driver, reboot before expecting the GPU to work.** Installing
the driver does not bind it: nouveau still owns the card until the machine restarts, so
`nvidia-smi` stays absent and `ollama` keeps running on CPU until then. `exec zsh` is not
enough for this one. After the reboot, `nvidia-smi` should report the card and
`lspci -k` should show `Kernel driver in use: nvidia`.
The same holds for a later driver upgrade: until the reboot the old module stays loaded,
and `nvidia-smi` and GPU containers fail. `./setup_env.sh -t doctor` and the `-t update`
summary report that mismatch, and a failed `nvidia-cdi-refresh` unit, as a reboot or remedy.

Git hooks install themselves. `-t setup_user` and `-t update` both sweep every repo under
`~/git-repos/personal/` that carries an `install-hooks` target (in its root Makefile, or in
exactly one tracked Makefile one directory down, as terraform_ansible's `ansible/` does) and run it, so a hook
edited on one machine goes live on the rest at the next update. `make install-hooks` still
works if you want them immediately in a fresh clone.

### Subsequent machines

On a machine where the repo is already cloned (e.g. synced from another workstation), just run:

```bash
./setup_env.sh -t setup --brew-install
```

### Keeping up to date

```bash
./setup_env.sh -t update
```

This updates Homebrew, apt/snap packages, system flatpaks, pip, Ruby gems (removing Rubies older than the pinned version, with their gems), PowerShell modules (where some are installed), Mac App Store apps, and Claude plugins in one pass, and sweeps git hooks across every personal repo carrying an `install-hooks` target — reporting which repos were updated and which are missing hooks entirely. See [Update Log](#update-log-dotfiles-updatelog) for the output format.

**It exits non-zero when a section fails.** Before #250 every run exited 0 regardless, so
nothing could branch on the outcome — a cron job or wrapper had no way to tell a clean run
from a broken one. A `WARN` section still exits 0: `git-repos`, `legacy-rsync` and
`git-hooks` map partial success to a warning deliberately, because a machine that
legitimately carries a subset of the expected repos has not failed.

A non-zero exit means one of two things, and only the first leaves evidence behind: the run
completed and some section recorded `FAIL` (summary, log line and state-ledger entry all
written); or it could not create its run directory and aborted before any section ran.
**A non-zero exit with no new log line is the second case.** ADR-0027 described a third —
aborting mid-run on one of five `cd` guards — which #251 removed; those sites now run in a
subshell and record a section status like any other. See
[ADR-0027](docs/adr/0027-update-run-exit-code-from-section-status.md).

## Quick Start (Fresh Mac)

```bash
# Step 1: Install Homebrew and bash 5 (one-time, uses macOS default shell)
./scripts/bootstrap_mac.sh

# Step 2: Run setup
./setup_env.sh -t setup
```

## Quick Start (Fresh Linux)

```bash
# Step 1: Install Homebrew prerequisites + Homebrew (one-time)
./scripts/bootstrap_linux.sh

# Step 2: Run setup
./setup_env.sh -t setup
```

## Usage

```bash
./setup_env.sh -t <type>
```

| Type             | Description                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ---------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `setup_user`     | Sets up user environment: configs, symlinks, shell, directory structure, installs git hooks across personal repos, installs GNU make on macOS, registers the Claude marketplaces and installs the enabled plugins declared in ai-config's `settings.json` (see [ADR-0034](docs/adr/0034-claude-plugins-from-ai-config-settings.md)), and — **on the Studio only** — installs three weekly LaunchAgents that summon dependency triage and report waiting security updates (see [ADR-0024](docs/adr/0024-launchagent-for-the-renovate-held-cadence.md))                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `setup`          | Full machine setup (`setup_user` + all apps and tools). Flags: `--brew-install`, `--mas-install`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `developer`      | Dev packages + Python/Ansible virtualenv                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `ansible`        | Ansible venv only — typically used after a Python update                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `recreate-venv`  | Force-delete and recreate a named pyenv virtualenv. Flags: `--venv-name` (default: `ansible`). Installs a missing `PYTHON_VER` interpreter first; if that install fails it exits non-zero before deleting the venv. SIGINT/SIGTERM during the rebuild abort the shell, leaving the toolchain deleted — recover by re-running, repeating `--venv-name` if the original invocation carried it                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `recreate-ruby`  | Force-delete and reinstall the pinned Ruby version (`RUBY_VER` in `lib/constants.sh`), reusing `install_ruby()`. SIGINT/SIGTERM during the rebuild abort the shell, leaving the toolchain deleted — recover by re-running                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `ssh-keys`       | Generate this machine's RSA-4096 `github_rsa` and `fleet_rsa` keys and register the github key; see [ssh keys](#ssh-keys).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `ssh-harden`     | Move this machine's sshd to a 4096-bit RSA host key and post-quantum key exchange in three `--stage` steps (`keys`, `pin`, `users`); calls sudo itself; see [ssh keys](#ssh-keys).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| `update`         | Update all packages (brew, apt/snap, flatpak, pip, mas, Claude plugins at user scope, etc.), then prune stale project-scope Claude plugin install records ([ADR-0055](docs/adr/0055-prune-claude-plugin-project-records.md)). Prints a structured summary at the end; each run is appended to `~/.dotfiles-update.log`. **Exits 1 when any section reports FAIL** (a WARN section still exits 0)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `doctor`         | Active health checks: symlinks, tool presence, credential dir permissions, version drift, global/system `core.hooksPath` pins, Claude plugin configs pinning a deleted Homebrew node, the GNU coreutils provider (Ubuntu 26.04 only — see [ADR-0031](docs/adr/0031-gnu-coreutils-precedence-on-resolute.md)), kept conffile copies (`.dpkg-dist`/`.ucf-dist` under `/etc`, Linux only — see [ADR-0040](docs/adr/0040-apt-conffile-prompts-answered-unattended.md)), the inotify instance limit and kernel keys limits (Linux docker hosts), `perf_event_paranoid` held at 2 (Linux devtools hosts), flatpak NVIDIA GL extensions missing or left from an unloaded driver (Linux), dangling Homebrew links and unlinked kegs (WARN only, from Homebrew's own `brew doctor` checks; macOS and linuxbrew), installed git hooks across the personal repos (present, the repo's own script or a runnable pre-commit shim — see [ADR-0061](docs/adr/0061-doctor-hook-identity-and-ggshield-probe.md)), ggshield present and authenticated, no `.gitguardian*` config overriding its scan in `$HOME` or a listed repo, and weekly-cadence heartbeats (Studio only — a silent agent is indistinguishable from a healthy one, so liveness is checked separately from findings). Exits non-zero on any failure |
| `check-versions` | Compare pinned tool versions in `lib/constants.sh` against upstream (GitHub releases; the npm registry for npm globals; go.dev for go, python.org for python3 within its series; crates.io for cargo pins). zizmor is the exception: it is uv-locked and kept out of Renovate automerge, so its row compares the installed binary with `ZIZMOR_VER`, warns on a difference, and counts an absent binary as skipped. Exits 1 if any are outdated, and 2 if `GITHUB_TOKEN` contains a line break (the token-using checks are then skipped and counted `not checked`; see [ADR-0042](docs/adr/0042-credentials-reach-curl-on-stdin.md)); `--update` prompts to apply each update in-place (homebrew-install is report-only; kind, yq and gitleaks pins and their sha256 digests are refreshed together, see [ADR-0046](docs/adr/0046-release-asset-pins-from-the-github-api-digest.md); a go update also writes the tarball's `GO_SHA256_AMD64`/`GO_SHA256_ARM64` digests from go.dev, and is refused if go.dev lists none)                                                                                                                                                                                                                                                                                                               |

**Options:**

- `--dry-run` — **guarantees no outbound write**: no `git push`, no `rsync --delete`, no state-ledger **entry** write. Nothing it covers mutates state on another machine. It is **not** an offline mode: `git fetch` still contacts every personal repo's remote, `pull --ff-only` still fast-forwards clean repos that are behind, `ensure_state_ledger` still clones/pulls the state-ledger repo and runs `ledger.py init` (a local write — it never pushes), and package upgrades, venv rebuilds, the pinned `npm install -g` globals (through Homebrew's npm, never the system one), and `uv sync` still run under `-t update --dry-run`.
- `--brew-install` — (setup only) Ensure Homebrew is installed, update, and run brew bundle installs
- `--mas-install` — (setup only) Install/update Mac App Store apps via mas (macOS only)
- `--brew-only` — update Homebrew formulae and casks only (with `-t update`)
- `--pip-only` — update pip packages only (with `-t update`)
- `--gems-only` — update Ruby gems only (with `-t update`); a gems update also removes the rubies older than `RUBY_VER` with their gems, once `RUBY_VER` is installed and in use (on Linux: is rbenv's global version). The gem folders of macOS's own ruby, `2.6.0`, and of the current series, `X.Y.0`, stay. `-t recreate-ruby` does the same after its rebuild
- `--mas-only` — update Mac App Store apps only (with `-t update`)
- `--claude-only` — reconcile and update Claude plugins only (with `-t update`). It skips the `ai-config` pull a full run does first, so it reconciles against whatever that checkout already has on disk
- `--pkgs-only` — update Linux system packages only (apt/snap/flatpak) (with `-t update`)
- `--update` — (check-versions only) interactively prompt to update each outdated pin in `lib/constants.sh` (homebrew-install and cargo pins are report-only; a tool whose bump also edits a checksum or a second copy prints the hand steps)

In a shell that Claude Code started, `-t update` and `scripts/sync_git_repos.sh` refuse to run for real unless the command carries a reason of 10 characters or more, not counting spaces: `DOTFILES_AGENT_RUN='<reason>' ./setup_env.sh -t update`. A command typed with `!` inside Claude Code needs it too. Your own terminals and commands over ssh are not affected (except panes of a tmux server that a Claude shell started: `unset CLAUDECODE` there), and `--dry-run` needs no reason.

Flags are additive: `./setup_env.sh -t update --brew-only --pip-only` runs only brew and pip.

### Update Log (`~/.dotfiles-update.log`)

Each `update` run appends a timestamped entry to `~/.dotfiles-update.log`. The entry lists every tracked section with its status and what changed:

```
=== Update Summary — 2026-04-13 10:00:00 ===

[OK]   brew                 3 formulae (git 2.47.0, curl 8.12.1, openssl 3.4.1)
[OK]   softwareupdate       1 update(s) installed (Xcode-16.3); 1 still pending (macOS Sequoia 15.4.1)
[OK]   apt                  14 package(s) (curl 7.88.1, git 2.44.0, ...)
[OK]   snap                 2 package(s) (firefox 124.0, chromium 123.0)
[OK]   mas                  1 app(s) (Slack (4.42))
[OK]   claude               2 plugin(s) updated (superpowers: 5.0.8, caveman: 4.0.1)
[OK]   pip                  3 package(s) (ansible, boto3, requests)
[OK]   pyenv-shims          every venv entry has a shim
[OK]   cargo-tools          1 crate(s) (cargo-tarpaulin 0.35.2)
[OK]   oh-my-zsh            2 commit(s)
[OK]   zsh-autosuggestions  no changes
[OK]   tpm                  no changes
[OK]   cheat.sh             ran
[WARN] brew-drift           2 untracked formulae, 1 missing tap
[SKIP] gems                 flag not set

brew-drift details:
  Untracked (installed, not in Brewfile):
    bat
    jq
  Missing (in Brewfile, not installed):
    tap: teamookla/speedtest

16 sections: 14 OK, 0 failed, 1 warnings, 1 skipped
```

Sections show `[OK]`, `[WARN]`, `[FAIL]`, or `[SKIP]`. `WARN` entries are non-blocking advisory findings (e.g. Brewfile drift); detail lines are printed below the table. `FAIL` entries include the exit code; scroll up in the terminal to see the full command output. The log is append-only and never rotated automatically.

### Machine-Local Overrides

To customize a specific machine without committing changes, copy the example and edit:

```bash
cp config/local.sh.example config/local.sh
```

`config/local.sh` is git-ignored and sourced after `detect_env` runs. The `HAS_*` vars, `PROFILE`, and OS vars are all available to override.

### Repo sessions (tmux or Rex, Warp)

Each repo under active work has a session running `claude --remote-control` on `claude`
(tmux) or `workstation` (Rex), listed per host in `config/repo-sessions.sh`.

- `repo-session <dir>` (dir relative to `~/git-repos/personal`) attaches to that repo's
  session, or creates it and starts `claude`.
- On a listed Linux host, `setup_user` installs the `repo-sessions.service` user unit and
  enables linger. After a reboot the unit recreates a tmux host's sessions detached; on a Rex
  host it creates nothing, because Rex restores its own sessions and resumes Claude in them.
  `-t doctor` reports linger, the unit and any missing session.
- `REPO_SESSION_BACKEND` in `config/repo-sessions.sh` picks `tmux` or `rex` per host:
  `claude` is `tmux` until its cutover, `workstation` is `rex`. On a `rex` host
  `repo-session --detached` creates a Rex session instead, and interactive use exits 4: attach
  through Rex.app. `setup_user` links
  `config/rex/init.lua` (trusted resume of `claude --remote-control` under
  `~/git-repos/personal`) into `~/.config/rex/`; on a Mac it links `clients.lua` (the
  `repo_sessions` action) and applies the Rex.app look from `config/rex/app-settings`
  with `defaults write` (left vertical tabs, dark, the green-on-black theme). `-t doctor`
  reports drift in both. A restart of `rex.service` ends every pane's in-flight work, so
  `repo-session` never starts tmux inside it.
- On each Mac, connect Rex.app to both hosts once by hand: Shift+Cmd+P, **Add Remote Host…**,
  `ssh://claude`, then again for `ssh://workstation`. Rex.app 1.0.2 does not offer the hosts
  `clients.lua` declares. Leave out the user name: the `repo_sessions` action looks for hosts
  named exactly `claude` and `workstation`. Then **Recreate repo Claude sessions** in the same
  palette starts the listed sessions that are missing on a Rex host, and shows its output in a
  `repo-sessions-run` session per host, which you close. On a tmux host it reports the running
  sessions but refuses to start a missing one: use that repo's Warp tab.
- `rex-restart` (linked into `~/.local/bin` on a listed Linux host) is the one sanctioned way
  to restart `rex.service`: the operator runs it, it confirms at a terminal and waits for
  idle. Setup, update and doctor never restart.
- On a listed Linux host, each tmux pane has a memory limit of 25% of RAM and 8 GiB of swap. A
  repo session has one pane. Files that it writes to `/tmp` count too. A command that reaches
  the limit is ended, and the session goes on. Rex sessions have no limit.
- A command that ends with 137, 143, `Killed` or unexpectedly empty output may have hit it. Run
  a bigger job in its own scope, with at most what `free -g` shows as available:
  `systemd-run --user --scope -q --collect -p MemoryMax=<n>G -p MemorySwapMax=0 bash -c '<command>'`.
  Write files of more than 10 GB to `/var/tmp`, not `/tmp`.
- `systemd-oomd` (systemd's program that ends work when memory is short) no longer watches users
  on these hosts. `setup_user` undoes Ubuntu's setting with `sudo`, in
  `/etc/systemd/system/user@.service.d/50-no-pressure-kill.conf`. A machine that stalls on
  memory is then not rescued. See `docs/adr/0068-session-memory-limit.md`.
- `-t doctor` reports a running tmux pane with a wrong limit, tmux sessions while there is no
  scope at all (the systemd group that holds the limit), and `systemd-oomd` still able to end whole sessions.
- Each Mac has a Warp launch config (`.warp/launch_configurations/studio.yaml`,
  `laptop.yaml`, `reception.yaml`) with one tab per tmux session. `studio.yaml` also keeps the
  Studio's update tabs and its local working tabs (`ansible-local`, `ratna`,
  `codex-ai-config` and two `scratch` tabs). `reception.yaml` opens with
  `update-reception`, `ansible-local`, `update-home`, `update-office`, `scratch` and `reception`
  (a local Claude session with Remote Control on);
  `laptop.yaml` with `update-laptop` and `scratch`. `ansible-local` exports the ansible `ENV`
  (`home` on the Studio, `genexxe_centrepointe` on reception). None runs an update or `make`
  at launch.
- From a Mac, `ssh claude` and `ssh workstation` go direct on the home LAN and through
  Cloudflare elsewhere. The route comes from `home-lan-probe`, which compares the RSA host-key
  fingerprint the LAN IP offers with the pinned one; the security boundary is the pinned
  host key itself (`HostKeyAlias` with `StrictHostKeyChecking yes`), so an impostor is
  refused rather than prompted. The host keys are pinned in `.ssh/known_hosts_fleet`,
  which `setup_user` links on every machine: run it after pulling on a Mac, or `ssh claude`
  refuses an unknown key. A host-key rotation needs that file (and, for claude or
  workstation, the `.ssh/config` `Match` lines) updated.
- `ssh` and git to github.com accept only GitHub's RSA host key, which also ships in
  `.ssh/known_hosts_fleet`. If a pull or push fails with `Host key for github.com has changed`,
  check that `~/.ssh/known_hosts_fleet` exists. If it does not, link it by hand from the
  checkout (`ln -s "$PWD/.ssh/known_hosts_fleet" ~/.ssh/known_hosts_fleet`), because `setup_user`
  pulls from GitHub before it links the file. If it does, compare the key with the `ssh_keys` at
  <https://api.github.com/meta> before changing anything. If GitHub rotates the key, update both
  `.ssh/known_hosts_fleet` and `powershell/bootstrap.ps1`.
- `ssh` accepts only the RSA host keys of the infrastructure servers, from `.ssh/known_hosts_fleet`.
  Its `@revoked` lines are their retired keys, which `ssh` refuses even where
  `~/.ssh/known_hosts` still trusts them. To retire a key, add the new trusted line, the
  `@revoked` line and the `HostKeyAlgorithms` pin in `.ssh/config` in one commit: a client
  without the pin can pick a revoked key that the server still serves, and is refused.
  On native Windows, `setup_windows.ps1 -setup` refreshes `known_hosts_fleet` but never an
  existing `~/.ssh/config`, so replace that file by hand to get the pin.
- On the work Macs (reception, office, home) `ssh bind-master` and `ssh bind-slave` reach the
  work site's servers; everywhere else those names mean the home servers, whose full names
  are never rerouted. If ssh reports `no matching key exchange method found`, the server is too
  old for the post-quantum key exchange: until it is upgraded, add
  `-o KexAlgorithms=+curve25519-sha256` to that one command.
- On claude and workstation `ssh lab` reaches the AWS lab server, when one is running, through an
  AWS Session Manager tunnel. The proxy script and the server live in `terraform_ansible`
  (`aws-terraform/lab`); this repo supplies the `Host lab` entry and the pinned
  `session-manager-plugin` (`setup_env.sh -t developer`). One connection is shared and stays open
  for an hour after its last use; `ssh -O exit lab` closes it.

Design: `docs/superpowers/specs/2026-11-19-repo-session-management-design.md`; Rex backend:
`docs/superpowers/specs/2026-12-22-rex-session-backend-design.md`.

### ssh keys

`./setup_env.sh -t ssh-keys` creates this machine's own RSA-4096 `~/.ssh/github_rsa` and `~/.ssh/fleet_rsa` with an empty passphrase, and sets `~/.ssh` to 700. It first prints an inventory of every private key under `~/.ssh` (`passphrase: skipped`, `unreadable`, or its type, with `pub: match`, `mismatch`, `missing` or `unchecked`) and lists the agent; a mismatched `.pub` is rewritten from its private key after a timestamped `.pub.bak-<UTC>` copy. A key that already exists is left unchanged. Each `.pub` is copied to `keys/ssh/<host>.<purpose>.pub` (`<host>` is `hostname -s` less a trailing `-1`, unless `config/profiles.sh` lists only the `-1` name, which no machine has today; `bin/ssh-crypto-audit` uses the same rule) and the run prints the exact `git add` line. The registry file is compared with the public half derived from the private key, by type and key body only (a different comment is accepted): a mismatch is refused (rc 1) and a missing file is restored. The github key is registered with `gh ssh-key add` only after its registry copy succeeded, it derives to its own `.pub`, the token has the `admin:public_key` scope and, for an existing key, `gh ssh-key list` does not already show it. Without the scope, a key generated by this run (even when the fleet key is refused) gets `gh auth login -s admin:public_key` and `https://github.com/settings/ssh/new` printed once; a later run with an existing key stays silent. If creating the github key fails partway (its registry copy, say), the run stops with rc 1 and uploads nothing; a key it created that derives to its `.pub` gets a re-run hint with no manual-add link, so GitHub never holds a key `keys/ssh` lacks. A key that does not derive to its `.pub` is never uploaded or suggested (rc 2 on the registration path). It never commits, never clears the agent (only `ssh-add -l`), never prints or copies a private key, and never touches legacy keys (`id_rsa`, `github`, `home`).

`-t setup_user` and `-t setup` also run an authorized_keys step on a profiled machine where sshd is already enabled. It renders `~/.ssh/authorized_keys` from `keys/ssh/*.fleet.pub` plus the two legacy shared keys (`legacy-shared.home.pub`, `legacy-shared.fleet-ed25519.pub`) while their files exist, copies the old file to `authorized_keys.bak-<UTC>` before writing, and prints the keys it added and removed. If the write would remove a key, an unparseable line or a key's options (dropped by the render), it stops with a WARN and writes nothing until re-run with `--prune`.

`./setup_env.sh -t ssh-harden --stage keys|pin|users` moves sshd in three steps and calls sudo itself. `keys` makes a 4096-bit RSA host key when the existing one is missing or smaller (the old pair is kept as `.bak-<UTC>`). `pin` writes `/etc/ssh/sshd_config.d/10-dotfiles-pq.conf` (the same `KexAlgorithms` removal list as above, RSA-only `HostKeyAlgorithms` and `HostKey`) and refuses until this machine's RSA host key is in `.ssh/known_hosts_fleet` on origin/master for every name clients use (phase 3c). `users` adds RSA-only `PubkeyAcceptedAlgorithms` and refuses while any `keys/ssh/legacy-shared.*` exists (phase 5). Each stage checks `sshd -t` and `sshd -T`, restores the previous drop-in on failure, and reloads only on Linux (`systemctl try-reload-or-restart ssh.service`).

On the `wsl2_workstation` profile (cruncher's WSL distribution), `setup_user` also writes `/etc/ssh/sshd_config.d/20-dotfiles-cruncher.conf` (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`) wherever sshd is enabled; it skips with `ssh: sshd is not enabled; not writing the WSL drop-in` otherwise and logs `unchanged` when the file already matches. It runs `sshd -t` on the result and restores the previous drop-in on failure, then reloads sshd (`lib/ssh_wsl.sh`, `run_wsl_sshd_dropin`). Windows sshd on the same host listens on 2222 (see `powershell/README.md`).

Interactive shells load keys through `keychain` in one call: `github_rsa` and `fleet_rsa` first, falling back to the legacy `github` and `id_rsa` while a new key is absent. A Linux host without `HAS_DEVTOOLS` loads only the fleet key. ssh offers agent keys before key files, so once a replacement exists the matching legacy keys are unloaded from the agent: `github` for `github_rsa`, `id_rsa` and `home` for `fleet_rsa`, and `gitlab` always. `.ssh/config` sets `IdentitiesOnly yes` with the new key listed first for `github.com` and the LAN and `*-home` hosts, and ends with `Host *` / `KexAlgorithms -curve25519-sha256*,ecdh-*,diffie-hellman-*`, a removal list that drops the classical key exchanges and keeps the post-quantum ones.

Native Windows has its own pair, `%USERPROFILE%\.ssh\github_rsa` and `fleet_rsa`, registered as `keys/ssh/<computername>-win.{github,fleet}.pub`. `bootstrap.ps1` and `setup_windows.ps1 -setup` (step `Initialize-SshUserKey`) create, check and print them, and never write under `keys/ssh`; commit the printed `.pub` lines from WSL. See [powershell/README.md](powershell/README.md).

### ssh crypto audit

`bin/ssh-crypto-audit` reports, per ssh target, whether the connection negotiated a post-quantum key exchange, whether the host key is RSA, whether this machine's user key is the one registered for it, and whether the server refuses classical key exchanges. It is read-only: it never writes `known_hosts` and never calls `sudo`.

Targets come from `config/ssh-audit-targets` (git-ignored, one per site; copy `config/ssh-audit-targets.example`). One target per line, six fields: `<label> <name> <port> <user> <purpose> <checks>`. `purpose` is `github` or `fleet`; `checks` is a comma list of `kex,hostkey,userkey,refusal`, or the single word `refused` (the connection must fail with "Connection refused" while the host still answers one ping). A malformed line or duplicate label exits 2.

```bash
bin/ssh-crypto-audit [--targets FILE] [--only LABEL[,LABEL...]] [--check COL[,COL...]] [--tsv]
```

- `--targets FILE` reads that file instead of `config/ssh-audit-targets`.
- `--only` limits the run to the named labels; an unknown label exits 2, and so does a named label that `--check` leaves nothing to check (it is reported on stderr, never dropped).
- `--check` limits the columns to `kex`, `hostkey`, `userkey`, `refusal` or `refused`, intersected with each target's own list.
- `--tsv` prints tab-separated rows (`label name kex hostkey userkey refuses server_version`) instead of `label name KEX=.. HOSTKEY=.. USERKEY=.. REFUSES=.. version`.

Every run that reaches the targets prints `client: <ssh -V output>` as the first line of stdout, before any row and in `--tsv` mode too (a usage or target-file error exits 2 before it); a consumer of the rows must skip it.

Columns: `KEX` is `PASS` for a post-quantum hybrid (`mlkem768x25519-sha256`, `sntrup761x25519-sha512`), `FAIL` for any other algorithm. `HOSTKEY` is `PASS` for an RSA host key (`rsa-sha2-512`, `rsa-sha2-256`) whose key verified against `known_hosts`, `FAIL` for another algorithm or a failed check, `UNKNOWN` when the key is not held, `MISMATCH` when it changed. `USERKEY` is `PASS` when the accepted key's fingerprint matches this machine's registry key (`keys/ssh/<host>.<purpose>.pub`), `FAIL` when it differs or when the registry file is missing or unreadable (`keys/ssh/` arrives with PR2, so until then every `USERKEY` check that reaches the comparison reads `FAIL`), `NONE` when no key was accepted. `REFUSES` is `PASS` when three single-classical-algorithm connections are all refused, `FAIL` when any negotiates; for a `refused` target it is `PASS` on "Connection refused" plus a ping answer. `-` means not negotiated, `n/a` means not requested, `UNMEASURED` means no trustworthy reading.

Exit codes: `0` every requested column passed, `1` at least one failed, `2` something was unmeasured or the invocation was bad; `2` wins over `1`.

Routing: before connecting, the audit resolves each target with `ssh -G -p <port> -l <user> -- <name>`. A target routed through `ProxyJump` is reached through a `ProxyCommand` the audit builds itself and passes with `-o` on every connection (the main one and the three refusal probes), because OpenSSH starts each jump hop as its own `ssh -W` and forwards none of the audit's options: the hops would otherwise keep `UpdateHostKeys` at its default (it can write `known_hosts`) and could prompt. Each hop runs with `BatchMode=yes`, `StrictHostKeyChecking=yes`, `UpdateHostKeys=no`, `CheckHostIP=no`, no control socket, no forwardings and `PermitLocalCommand=no`. A direct target and every hop not given a chain of its own also pin their jump decision on the command line (a routed target is already pinned by the built `ProxyCommand`, which overrides a config `ProxyJump`), because ssh re-reads its config on each invocation and a `Match exec` (for example a network probe) can answer differently at connect time than at `-G` time: `-o ProxyJump=none`, plus `-o ProxyCommand=none` when the config has no `ProxyCommand` (a config `ProxyCommand` is left alone so its `%h` expands at the ssh that owns it). `HostName` is never pinned, since a `HostName` on the command line changes what `Match host` tests and so which config blocks apply; user and port are passed as `-l`/`-p` (the target as `user@name`) with the values `-G` resolved; the final `-G` reads the hostname (a consistency check against the first resolve), `ProxyJump` and `ProxyCommand` back. Nothing embedded in a nested command may contain `%`. A hop with its own `ProxyCommand` (for example `cloudflared access ssh`) keeps it; a hop with its own `ProxyJump` is hardened recursively, to at most 4 hops in all. Before connecting, `ssh -G` is run again on the final options and must show no `ProxyJump` and exactly the built `ProxyCommand` (OpenSSH omits the `proxyjump` line when it is none); any mismatch, a `-G` failure, an `ssh://` or otherwise out-of-charset jump entry, or a longer chain makes that target `UNMEASURED` (exit 2) without connecting, with the reason on stderr. A routed target's row ends with a `via=<J1,...,Jk>` field (the last tab-separated field with `--tsv`, so the row has 8 fields instead of 7); direct targets print exactly the 7 fields.

The audit reads only ssh's own `-E` debug log. A `PASS` needs a completed connection (ssh status 0-123 and exactly one `Authenticated to` line), so a target that does not accept this machine's key reads unmeasured.

Known limits:

- A server that genuinely completes authentication can still claim which user key it accepted; `USERKEY` trusts a verified, authenticated server.
- Host certificates read as unmeasured.
- A rekey during the session reads as unmeasured.
- A `refused` IPv6 literal on macOS reads unmeasured (the ping there is IPv4-only).
- A config `ProxyCommand` is left as configured: if it itself runs `ssh -W`, that nested ssh does not get the audit's hardening. Today's config uses only `cloudflared`.

### Re-running after shell change

After switching to zsh, run setup again from the new shell:

```bash
./setup_env.sh -t setup
```

### Re-running ansible after Python update

```bash
rm ~/.virtualenvs/ansible && ./setup_env.sh -t ansible
```

## Repository Layout

```
dotfiles/
├── setup_env.sh              # Main entry point — sources lib/, dispatches workflows
├── Brewfile                  # Homebrew bundle manifest (100+ formulae/casks)
├── Brewfile.devtools         # Dev-tools-only Brewfile subset
├── Brewfile.gui              # GUI-only Brewfile subset
├── config/
│   └── profiles.sh           # hostname → profile map; edit here to add a new machine
├── lib/
│   ├── constants.sh          # Version pins, download URLs, directory vars
│   ├── helpers.sh            # Logging, safe_link, install guards, brew helpers
│   ├── detect_env.sh         # OS/version detection + profile/capability resolution
│   ├── macos.sh              # macOS-specific install functions
│   ├── linux_shared.sh       # Shared Linux install functions (git, zsh, bats)
│   ├── linux_ubuntu.sh       # Ubuntu-specific install functions
│   ├── developer.sh          # Cross-platform dev tooling (Ruby, Python, Ansible, etc.)
│   ├── update_summary.sh     # Update run tracking and summary reporting
│   ├── launch_agents.sh      # Weekly cadence agents + their doctor heartbeat check
│   └── workflows.sh          # Top-level workflow functions dispatched by setup_env.sh
├── LaunchAgents/
│   └── cadence.plist.template # One template, both weekly agents (see docs/adr/0024)
├── scripts/
│   ├── bootstrap_mac.sh      # One-time macOS prerequisite installer (Homebrew + bash 5)
│   ├── bootstrap_linux.sh    # One-time Linux prerequisite installer (Homebrew prerequisites + Homebrew)
│   ├── cadence-notify.sh     # Delivery arm for the weekly cadence agents
│   ├── .osx.sh               # macOS system defaults
│   └── ...                   # utility scripts
├── powershell/
│   ├── setup_windows.ps1     # Windows/PowerShell bootstrap
│   ├── choco_packages.psd1   # Chocolatey package list read by setup_windows.ps1
│   ├── runner-common.ps1     # Setup and lint shared by run-lint.ps1 and run-tests.ps1
│   └── tests/                # Pester tests (version pinned in powershell_module_pins.psd1)
├── powershell_module_pins.psd1 # PowerShell module versions, read by install/update_powershell_modules.ps1 and profile.ps1; the updater then removes old versions nothing needs
├── .zshrc                    # Main zsh config (sources .zshrc.d modules)
├── .zprofile                 # Zsh login shell config
├── .zshenv                   # Every zsh: CLAUDE_CODE_PLUGIN_DIRS (progress mod), soft nofile raised to the hard limit; non-interactive: Homebrew python3 first on macOS; sources ~/.zshenv.local
├── .vimrc                    # Vim config with 50+ plugins
├── .tmux.conf                # Tmux config (Dracula theme, tpm, C-a prefix)
├── .gemrc                    # RubyGems config: no documentation for installed gems
├── .gitconfig_mac            # Git config for macOS
├── .gitconfig_linux          # Git config for Linux
├── .gitconfig_windows        # Git config for Windows
├── .config/.zshrc.d/         # Modular zsh config (7 numbered files)
├── .claude/                  # This repo's own Claude Code project settings (not linked; ~/.claude and ~/.cursor come from ai-config, see Symlink Strategy)
├── docs/
│   ├── adr/                  # Architectural Decision Records → [index](docs/adr/README.md)
│   ├── claude-code-new-features/  # Weekly Claude Code feature digests
│   ├── anthropic-new-features/    # Weekly Anthropic & Claude API digests
│   ├── cursor/               # Cursor specs and plans
│   ├── knowledge/            # Reference material (architecture, domain docs)
│   └── superpowers/          # Design specs and implementation plans → [index](docs/superpowers/README.md)
├── tests/
│   ├── setup_env/            # BATS tests (unit, profiles, install_guards, etc.)
│   ├── zshrc.d/              # BATS tests for zsh config modules
│   ├── mocks/                # PATH-injected mock executables
│   └── helpers/              # shared bats helpers; suite_isolation.bash gives every run a sentinel HOME (ADR-0060)
├── .github/
│   └── workflows/
│       └── ci.yml            # test-shard (3 legs) + test gate + lint-macos + test-macos-shard (3 legs) + test-macos gate + powershell + powershell-windows (windows-2025) + secret-scan + auto-merge
└── ubuntu_*_packages.txt     # Package lists per Ubuntu version
```

## Machine Profiles

Each profile grants a fixed set of capabilities; machines are mapped to profiles in `config/profiles.sh`:

| Profile             | Capabilities                                         |
| ------------------- | ---------------------------------------------------- |
| `personal_laptop`   | GUI, devtools, AWS, k8s, Docker, Rust, printing      |
| `mac_workstation`   | GUI, devtools, AWS, k8s, Docker, Rust, printing      |
| `mac_mini`          | GUI, printing                                        |
| `linux_workstation` | GUI, devtools, AWS, k8s, Docker, Rust, snap, flatpak |
| `wsl2_workstation`  | GUI, devtools, AWS, k8s, Docker, Rust                |

**linux_workstation vs wsl2_workstation:** `linux_workstation` (hostnames: `workstation`, `claude`) is a desktop Ubuntu machine with full snap support. `wsl2_workstation` (hostname: `cruncher`) is WSL2 Ubuntu where snap is unavailable — snap-gated installs (Albert, Microsoft Edge, ollama, snap classic packages) are skipped, and Helm is installed via apt instead of snap.

### Adding a New Machine

Edit `config/profiles.sh`, adding the machine under **both** its wired and its
wireless hostname:

```bash
declare -A PROFILE_MAP=(
  [laptop]="personal_laptop"       [laptop-1]="personal_laptop"
  [my-new-mac]="mac_workstation"   [my-new-mac-1]="mac_workstation"   # ← add both
  ...
)
```

`hostname -s` returns `<name>` on the wired interface and `<name>-1` on wireless, so a
machine mapped under only one loses every capability whenever it is on the other —
silently, since `PROFILE=unknown` is a well-formed answer with no capabilities. A `-1`
name is a second DHCP/DNS registration for a machine that **connects** on both a wired
and a wireless interface — not a property of the hardware. A machine that only ever
holds one DHCP/DNS registration takes a single key (`workstation`, `cruncher`, `claude` — `claude`'s wired side is a bond, so several NICs hold one registration between them), even
if it has wireless hardware it never uses.

Then run `./setup_env.sh -t doctor`: it fails on an unmapped hostname and names it, so a
missed row surfaces immediately rather than as a capability that quietly stopped applying.

Push a feature branch — CI validates and auto-merges to master.

## Symlink Strategy

Dotfiles live at the repo root. `.claude/` and `.cursor/` live in the ai-config repo (`~/git-repos/personal/ai-config`). `setup_env.sh` creates symlinks from `$HOME` into the repos. For `.claude/`, each item is symlinked individually into `~/.claude/`, preserving any other files already there (history, sessions, cache, etc.). Cursor user files are symlinked to:

- macOS: `~/Library/Application Support/Cursor/User/`
- Linux: `~/.config/Cursor/User/`

## Windows / WSL Setup

1. Windows 10 Pro or later (required for containers and WSL)
2. Enable WSL2: `wsl --install` in an elevated PowerShell terminal
3. Install Ubuntu from the Microsoft Store (or `wsl --install -d Ubuntu`)
4. Clone this repo into WSL: `git clone git@github.com:<your-fork>/dotfiles.git ~/git-repos/personal/dotfiles`
5. Run `powershell/setup_windows.ps1` in an elevated PowerShell 7 terminal, using the MSI pwsh at `$env:ProgramFiles\PowerShell\7\pwsh.exe` (a Microsoft Store pwsh is refused: it cannot write HKLM), to set up native Windows tooling (Chocolatey, Claude Code, Cursor, symlinks into `~/.claude/` and `~/.cursor/`)
6. Inside WSL, run `./setup_env.sh -t setup`

## Claude Code Integration

### Troubleshooting: Claude Code plugins after `brew upgrade node` (Linux)

When Node.js is upgraded via Homebrew on Linux, Claude Code plugins bake in
the old Cellar path at install time. Symptom at Claude startup:

```
SessionStart:startup hook error
Failed with non-blocking status code: /bin/sh: 1:
  /home/linuxbrew/.linuxbrew/Cellar/node/<old-version>/bin/node: not found
```

**Fix:** replace the hardcoded Cellar path with the stable symlink path across
all plugin caches:

```bash
grep -rl "Cellar/node/" ~/.claude/plugins/cache/ 2>/dev/null \
  | xargs sed -i "s|Cellar/node/[^/]*/bin/node|bin/node|g" 2>/dev/null
```

Then restart Claude Code. Run this after every `brew upgrade node` on Linux.

## Branch Workflow

All changes go on feature branches. The pre-push hook runs `make test` locally before the push reaches GitHub. It **fails closed** ([ADR-0017](docs/adr/0017-pre-push-trigger-fail-closed.md)): the suite runs unless every changed path is provably inert, so most pushes run it. Inert means a `.md` outside the root `tests/`, or the root `LICENSE`, that is a regular file whose content does not start with `#!` ([ADR-0038](docs/adr/0038-master-guard-default-deny.md)). Every push except a branch deletion, docs-only pushes included, is scanned by gitleaks for secrets in the commits the remote does not have yet, their messages and the message of any pushed tag. It is refused when it adds a merge of three or more branches, whose own changes the scan cannot read (merge one branch at a time), and on a machine without gitleaks 8.30.1, which `setup_env.sh` installs (ai-config ADR-0104). A push to `master` is judged by ai-config's shared push-content gate, which the hook loads from GitHub and which refuses the push when it cannot load ([ADR-0038](docs/adr/0038-master-guard-default-deny.md), superseded by ai-config ADR-0091). Every push also runs ai-config's push gates (the maintainability check and the migration-classifier verdict), loaded from ai-config's GitHub master; they need `gh auth` and jscpd 5.4.1, and they refuse the push when they cannot load, except when every pushed ref is a branch deletion or a docs-only branch (ai-config ADR-0099). Before running the suite it refuses a push whose refs are not at the checkout's `HEAD` ([ADR-0049](docs/adr/0049-pre-push-refuses-a-push-not-at-the-tested-tree.md)), and when the working tree has uncommitted or untracked changes it tests the pushed commit in a locked temporary clean checkout instead of the dirty tree ([ADR-0051](docs/adr/0051-pre-push-tests-a-dirty-tree-in-a-clean-checkout.md)). It runs bats at `--jobs $(JOBS)` when GNU `parallel` is present (`JOBS` defaults to 24, [ADR-0035](docs/adr/0035-parallel-bats-under-a-validated-jobs-knob.md)) and serially with a notice otherwise — roughly a minute on a many-core box against roughly twelve serial, so if a push still takes ten minutes, check whether GNU `parallel` is installed. `git push --no-verify` skips the suite, the secret scan and both ai-config gates, so it is the operator's last resort (the emergency route in CLAUDE.md), never a way to save the suite's minute. GitHub Actions CI runs `test` (an ubuntu gate over three traced `test-shard` legs that also scores bash coverage, [ADR-0054](docs/adr/0054-single-linux-gate-sharded-coverage.md)), `lint-macos`, `test-macos` (an ubuntu gate over three `test-macos-shard` legs, [ADR-0053](docs/adr/0053-shard-test-macos-by-cpu-seconds.md)), `powershell`, `powershell-windows` (windows-2025), and `secret-scan` on PRs only, and auto-merges a non-draft PR when every required check passes, retrying only GitHub's transient `base branch policy prohibits the merge` refusal (`scripts/auto-merge-merge.sh`, read from the base commit).

```bash
git checkout -b my-feature
# ... make changes ...
git push -u origin my-feature
gh pr create
# CI runs → auto-merges on green
```

### Security updates that are waiting

The Studio checks every fleet repo on Mondays at 09:14 and sends one phone message when security
updates are waiting ([design](docs/superpowers/specs/2026-12-25-monday-security-alert-design.md)).
No message normally means that nothing is waiting. The weekly checks go to the ntfy topic
`NTFY_WEEKLY_TOPIC` in `config/local.sh` when it is set, otherwise to `NTFY_TOPIC`. Each finding ends
with a link:

- `<repo>#<number>  …  security PR  …`: Renovate opened a PR. Merge it by hand once CI is green.
- `<repo>  …  <severity>  <package>  …`: GitHub knows a fixed version. Without a PR in the same
  message, update the package in that repo's lock file. When you accept the risk, or the fix cannot
  be installed, dismiss the alert on GitHub; until then it comes back every Monday.
- `INCOMPLETE`: the check could not read everything; the message names the cause.

A Python security PR in this repo changes only `uv.lock`, so CI stays red until the generated
requirements files are rendered on its branch. Fill in the PR's number and branch; the steps are
joined, so a failed one stops the rest:

```bash
n=522 b=renovate/pypi-filelock-vulnerability
git fetch origin && git worktree add -b "$b" ".claude/worktrees/security-$n" "origin/$b" \
  && cd ".claude/worktrees/security-$n" && make sync-requirements-ci \
  && git commit -am "chore(deps): render requirements" && git push origin "$b" \
  && bash ~/.claude/scripts/pr_checks_watch.sh "$n" && gh pr merge "$n" --squash
```

Afterwards, from the main checkout: `git worktree remove ".claude/worktrees/security-$n"` and
`git branch -D "$b"`.

## Testing

Uses [BATS](https://github.com/bats-core/bats-core) (Bash Automated Testing System), installed natively.

Every bats invocation, `make` or a direct `bats tests/x.bats`, runs under a throwaway `HOME`, XDG dirs and `/dev/null` git config, set up by bats' own `setup_suite` hooks in `tests/helpers/suite_isolation.bash` ([ADR-0060](docs/adr/0060-bats-suite-hooks-sentinel-home.md)); a new test directory needs its own `setup_suite.bash`.

```bash
make test          # lint + Python tests + all BATS tests (parallel; override with JOBS=N, force serial with HAVE_PARALLEL=)
make test-unit     # unit + profiles tests only (faster)
make test-python   # the Python helper suites only (tests/test_*.py)
make lint          # syntax, shellcheck (JOBS parallel workers), lib EXIT-trap and bats joined-check scans
make bash-coverage # measure bash line coverage (PS4 xtrace, parallel under JOBS); CI gates at 91%
make install-hooks # install pre-commit hook (runs lint + ggshield before each commit)
make sync-requirements-ci  # render the five requirements-ci*.txt files from uv.lock's groups
make check-requirements-ci # fail if any of the five renderings has drifted from uv.lock
make check-requirements-install # install the three consumed renderings on the required Python (network; CI job renderings-install)
make install-pinned-uv     # install the pinned uv the renderings and check-lock use (ADR-0058)
```

The renderings and `check-lock` run only the pinned uv at
`~/.local/share/dotfiles/pinned/uv-<UV_VER>/uv`, never the uv on `PATH`, and fail when it is
missing or the wrong version; `make install-pinned-uv` fixes that.

`setup_env.sh -t setup_user` and a full `-t update` install the pinned gitleaks at
`~/.local/share/dotfiles/pinned/gitleaks-<GITLEAKS_VER>/gitleaks` (linux and darwin, amd64 and
arm64, sha256-verified) before the git-hooks sweep, because ai-config's pre-push hook scans for
secrets with exactly that version. Old versions stay installed. A gitleaks bump re-pins every
repo's hook stub in the same rollout; pull dotfiles before running setup, or the update summary
shows `gitleaks` as WARN and the newly pinned version installs on the next run.

`.github/workflows/uv-lock-refresh.yml` runs `uv lock --upgrade` and `make sync-requirements-ci` every Monday and proposes the result as the `chore/uv-lock-refresh` PR, which is merged by hand.

Install bats-core first: `brew install bats-core` (macOS) or `sudo apt-get install bats` (Ubuntu).
The durable fix is `./setup_env.sh -t setup_user`, which provisions bats on both platforms —
a machine that needs the one-liner above is a machine whose provisioning has not been re-run.
`make lint`/`make test` print both remedies when bats is missing rather than only the one-liner,
for that reason.

- `brew install git-cliff` — CHANGELOG generation (`make changelog`)

### Pre-commit Hook (required)

Run `make install-hooks` once per checkout. The hook runs before every `git commit`:

1. `make lint` — syntax check, shellcheck and two scans; blocks the commit on failure
2. `ggshield secret scan pre-commit` — scans staged changes for secrets before they leave the machine; requires [GitGuardian CLI](https://docs.gitguardian.com/ggshield-docs/getting-started) (`brew install gitguardian/tap/ggshield` + `ggshield auth login`); skipped with a loud `SECRET SCAN DID NOT RUN` warning if not installed or if the credential is bad (scan exit 3); a found secret, an unreachable GitGuardian (exit 4) or any other scan failure blocks the commit

This is the last line of defence before code reaches the remote. The CI `secret-scan` job (gitleaks) is a backstop, not a substitute.

### PowerShell

`powershell/` has its own Makefile. Run from the `powershell/` directory:

```bash
cd powershell
make test        # lint then run Pester tests
make lint        # PSScriptAnalyzer over every script and tests/*.Tests.ps1
```

Prerequisites (one-time install):

```bash
cd powershell
pwsh -NoProfile -File ./install-test-modules.ps1   # Pester and PSScriptAnalyzer at the versions pinned in powershell_module_pins.psd1 (Test section)
```
