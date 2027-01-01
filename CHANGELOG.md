# Changelog


## Bug Fixes

- correct install_git uname condition (was != Darwin, should be ==)

- use [[ -x ]] for zsh path check; fix negated grep assertion in test

- use safe PATH filtering for rustup-absent test; add -n to FOCAL check

- add -n to JAMMY and NOBLE conditionals in update_system_packages

- correct install_zsh conditional syntax

- replace pipe with process substitution in count_lines scripts

- rename Enable-WindowsOptionalFeature to avoid shadowing built-in cmdlet

- enable only disabled features in Enable-RequiredWindowsOptionalFeature

- initialize Result to null before conditional assignment in Install-WindowsUpdate

- rename Set-WindowsOptions to Set-WindowsOption; suppress ShouldProcess lint rule

- use -match instead of -contains for wsl --status check in Install-WSL

- use -ErrorAction Stop on Copy-Item in Copy-GitConfig so failures propagate to catch

- replace multi-line pwsh command with run-tests.ps1 helper script

- use GetFolderPath('MyDocuments') to find modules on Windows

- warn instead of abort when brew upgrade --cask --greedy fails

- support Cursor v2 and v3 settings path on macOS

- remove duplicate cask slack (now managed via mas)

- revert Slack to cask, remove mas entry

- update renamed casks docker-desktop and gcloud-cli

- skip projects/ in .claude/* symlink loop to prevent circular symlinks

- rename logi-options-plus cask to logi-options+

- strip leading alpha prefix from GitHub tag (golang uses go1.x.y), clean up dead _rc var

- quote basename args and add existence guard to .claude and .cursor loops

- quote basename arg and add existence guard to .claude/projects loop

- document glob dotfile exclusion, fix test name, add Linux cursor symlink tests

- remove Snyk API token from Cursor settings

- allowlist old Snyk token commit in gitleaks

- update plugin update commands in workflows.sh to use full identifiers

- three logic bugs in run_update / update summary (#27)

- make setup_env fail fast and allow bootstrap without brew (#28)

- resolve 16 logic bugs across helpers, linux, macos, workflows, developer, detect_env (#29)

- replace exit with return 1 in functions; fix curl|bash pipelines (#30)

- replace exit with return in functions; add propagation tests (#31)

- add return code propagation to brew and macos install functions (#32)

- repair prettier hook JSON in settings.json

- detect mas updates from upgrade output instead of mas list diff (#33)

- repair two pre-existing test failures (nala detection, tfenv rm mock) (#44)

- include hostname in ntfy notification title

- find kcov index.json regardless of merged vs single-run output path (#48)

- avoid reinstalling Rosetta when already installed (#51)

- restore Stop/Notification hooks dropped in merge conflict resolution (#53)

- update coverage floors for linux.sh split (#55)

- skip brew-drift check on Linux — Brewfile is macOS-only (#57)

- make pre-push hook worktree aware

- use brew leaves for untracked formula drift detection (#58)

- resolve .claude/CLAUDE.md path for Linux (#59)

- brew drift --full-name fix and Brewfile formula name updates (#60)

- suppress false 'Could not write' warning when log write succeeds (#61)

- filter homebrew auto-taps; sync Brewfile to installed state (#62)

- suppress untracked drift noise for inactive-capability packages (#65)

- refresh terraform-skill on full update and --claude-only (#72)

- remove terraform-skill gitlink; ignore via .gitignore

- prevent circular symlinks in .claude/projects/ setup (#75)

- stop tests from deleting config/local.sh

- update pr-review skill Step 2 to use ~/.claude/standards/ instead of stale references/

- post-ai-config-split bug fixes (#81)

- use --autostash on ai-config pull to survive uncommitted changes (#84)

- fix choco prefix-match bug; clean early-learning patterns (#86)

- skip nextest update when rustup not found

- tag mas as HAS_PRINTING to suppress Linux brew-drift false positive (#92)

- store 20KB state snapshots and cap claude -p prompt

- truncate current content before diff to match 20KB state window (#93)

- remove stCommitMsg commit template reference

- wire gitlab includeIf, drop stale commit template and needrestart

- guard readonly vars against re-source crash

- fix RUBY_VER, guard pyenv ansible, drop redundant plugin clone

- export -f install_homebrew stub for subshell visibility (#111)

- use ruby-install gem path; trust Homebrew taps on Linux

- trust remaining third-party taps for Homebrew 6.0 (#121)

- guard setup_claude_mcp against symlinked mcp.json

- symlink ~/.claude/projects to ai-config instead of leaving unset (#122)

- prepend ruby-install bin to PATH so it takes precedence over system gem (#123)

- exa-mcp install, npm update, and GIT_DIR test isolation (#125)

- tolerate missing virtualenv in delete step (#127)

- rehash pyenv shims after pip install (#130)

- add missing existence check for validate_memory.py fallback path (#132)

- guard mlx pip install behind macOS check (#135)

- brew trust, pip dep pins, Brewfile drift (#136)

- remove docker formula and dotnet cask aliases (#137)

- add docker formula, remove kitchen (#138)

- remove docker formula and powershell cask duplicates (#139)

- remove chef tap and trust reference (#140)

- fix 6 Ubuntu Noble setup failures + move Steam to Flatpak (#141)

- apt-get for base packages, sudo for flatpak Steam (#142)

- remove libncurses5-dev/libncursesw5-dev from common packages

- cgroup v2 daemon.json, glances via apt, passlib for Python 3.13 (#144)

- nala, ruby, Go PPA cleanup for Ubuntu 26.04 (#145)

- Ubuntu 26.04 housekeeping — HAS_FLATPAK, VirtualBox 7.1, dead OS vars (#147)

- add gitguardian/tap to install_macos_casks brew trust (#148)

- migrate restart_fah from init.d to systemctl (#150)

- suppress dependency prompt with NONINTERACTIVE=1 (#151)

- add molecule and molecule-plugins[docker] to ansible venv (#152)

- rbenv init on Linux never ran due to chruby guard (#153)

- Ubuntu 26.04 compatibility — ruby-build, Python build deps, helm/cloudflare/azure-cli APT repos (#154)

- Ubuntu 26.04 setup — nala comment filter, helm script, dotnet non-fatal (#155)

- refresh ruby-build defs from git for Ubuntu 26.04 (#156)

- purge stale helm/azure-cli sources.list.d on Ubuntu 26.04 (#157)

- drop rbenv local — silently overwrites project .ruby-version on every shell start (#158)

- add DEBIAN_FRONTEND=noninteractive to all nala/apt installs (#159)

- pass --yes to brew upgrade to skip Homebrew 6.0 prompt (#160)

- run _install_ubuntu_rust after brew so rustup is available to configure (#163)

- mkdir custom/themes after oh-my-zsh git clone (#164)

- symlink pyenv into PYENV_ROOT/bin when installed via brew

- remove duplicate powershell.md @-include

- system OpenSSL for gem HTTPS + Linux test hermeticity (#171)

- detect silent install failure in recreate_ruby (#173)

- run gem update after ruby recreate (#174)

- harden ensure_state_ledger against SSH hangs and corrupt clones (#177)

- brace $0/$1/$2/$3 in sync-agent-guidance.sh (#179)

- scripts/ cleanup — kill_zombie multi-PID bug, mkill/html2ascii modernize (#183)

- remove dangling tw alias for deleted tmux-workstation.sh (#184)

- strip GIT_DIR from the sweep's make invocation (#190)

- strip inherited git repo-location vars before make test (#191)

- install json2yaml globally, and pin it (#193)

- fail closed on unrecognized paths (#195)

- shellcheck the bats suites, revive six inert assertions (#197)

- read core.hooksPath through git config includes (#198)

- measure the whole repo, and count commands not lines (#199)

- clear 271 findings, derive lint scope from git ls-files (#200)

- correct the denominator, widen the instrumented set (#201)

- stop the tracer silencing every traced stderr (#202)

- refuse to report a figure over a red suite (#203)

- close three instrument deferrals and reject unknown flags (#204)

- honor exported LEDGER_BIN and MACHINE_ID_PATH (#205)

- stop six functions reporting success for work that did not happen (#218)

- guard keychain on interactive shell to stop bats hang (#220)

- quote the keychain path expansion (#221)

- collapse four hostname tables into one (#222)

- drop boto3, floor checkov, take shell-gpt 1.5.1 (#228)

- cosmic-ray belongs in test-lint, not runtime (#231)

- drop pylint — GPL-2.0-or-later and invoked by nothing (#233)

- resolve ggshield past PATH and announce the skip (#234)

- inline the preset — this repo has never once been processed (#238)

- fail closed when the identity table does not load (#239)

- call install_ledger_drift_agent from run_setup_user (#245)

- authenticate to ntfy, and give the heartbeat one path and a written bound (#246)

- put ~/.local/bin on the LaunchAgent PATH (#248)

- keep the detector's stderr out of the finding count (#249)

- mktemp -t is not portable, use an explicit template

- exit non-zero when a section fails (#250)

- stop run_update reporting OK over failures it cannot see (#251)

- delete the EXIT trap in _dotfiles_run_tmpdir_setup (#254)

- isolate cadence_notify from the real config/local.sh (#255)

- resolve the vendored signing key at source time, not call time (#256)

- correct four false comment claims and mark DOTFILES_REPO_ROOT readonly (#257)

- move Docker Desktop's PATH entry into 6_path.zsh (#259)

- skip .claude/rules in ai-config symlink loop (#261)

- name the GitHub identity so non-interactive actors can auth (#265)

- four provisioning defects found on the first 26.04 box (#266)

- drop the clone of a repo that no longer exists (#267)

- add brew's rustup shim dir so cargo is reachable (#268)

- make the login-shell change verifiable instead of assumed (#269)

- retire a zsh pin that never existed, bump go, drop a dead mirror (#270)

- write valid daemon.json, and prove it parses before continuing (#271)

- name the binary a version came from, not just the version (#272)

- provision rustup.rs and NVIDIA, and stop swallowing brew failures (#273)

- register the nvidia runtime, move dotnet to 10.0 (#274)

- propagate wget/tar failures in _install_go_from_tarball (#276)

- suppress outbound writes under --dry-run (#277)

- strip the git env in two fixtures, correct a comment (#278)

- stop nala upgrade hanging when stdout is piped (#280)

- close the gaps found on claude, and the pytest shim deletion behind them (#282)

- install the rehash hook on every setup_ansible, not only on create (#283)

- set _GO_BIN so the go probe reaches the stub, not real go (#284)

- pin the Linux install instead of taking apt's (#285)

- find install-hooks in a subdirectory Makefile (#286)

- point the Linux shellcheck hint at the pinned install (#287)

- repair Claude plugin configs pinning a deleted brew node (#288)

- update the toolchain on macOS too (#295)

- abort the run on Ctrl-C and SIGTERM (#296)

- bump platformdirs to 4.12.2 (#297)

- one failed Ubuntu step no longer aborts -t developer (#298)

- verify packages-microsoft-prod.deb before dpkg -i (#299)

- hold a uv.lock change without pyproject.toml from auto-merge (#301)

- bump urllib3 to 2.8.0 (#302)

- bump gitpython, tornado and virtualenv (#303)

- install google-cloud-cli packages and stop fighting the Edge package's apt source (#304)

- stop needrestart's kernel dialog hanging the update run (#305)

- name inert exclusions; strip git env in test helper (#308)

- pin albert apt key; move azure-cli to linuxbrew (#309)

- answer dpkg conffile prompts unattended (#310)

- install from Ubuntu archive, drop volian bootstrap (#311)

- use core go-task and qualified codeburn (#312)

- report mid-step install failures (#313)

- drop disabled macdown cask, find keg cargo (#314)

- report failed cask upgrades as WARN (#315)

- clear studio and laptop-1 brew drift (#316)

- keep verified edge keyring on transient build failure (#317)

- edge keep warning names a missing source (#318)

- write mcp.json with mode 0600 (#319)

- send bearer token on curl stdin, not argv (#320)

- remove broken _check_cv_oh_my_zsh, fix homebrew-install endpoint, add --max-time to cargo checks (#321)

- persist max(live,1024), refuse foreign conf lines (#324)

- unprivileged conf seam, refuse non-text confs, one live reader (#325)

- bound and make atomic the cheat.sh fetches (#326)

- bump python 3.14.8, ruby 4.0.7 (#328)

- go and python3 from vendor feeds (#329)

- guard ansible venv delete on proven interpreter (#332)

- WARN, not FAIL, when cheat.sh is down (#333)

- install nvidia-driver-<ver>-open, not the transitional (#334)

- treat a held driver or toolkit as installed (#336)

- drop delisted Better Rename 9 from the Brewfile (#341)

- never automerge python-version updates (#351)

- hold every bot PR on is_bot, not the Renovate login (#353)

- refuse a CLAUDE.md that is not a regular file (#355)

- refresh uv.lock to clear Dependabot advisories (#356)

- no-clobber keyring, seamed paths, run first (#360)

- atomic repair, run from setup/developer (#361)

- no false PASS, cause-specific remedies (#362)

- bump certifi, gitpython and pillow for CVEs (#364)

- stop bats runs inheriting the caller's stdin (#366)

- say dry run for git-hooks summary row (#372)

- name why state-ledger steps failed (#373)

- link only tracked ai-config items (#374)

- test a dirty tree's pushed commit in a clean checkout (#376)

- close SIGINT race in update_signals fixture (#378)

- strip inherited GIT_* before git -C (#380)

- fail plugin node check on unreadable cache dirs (#382)

- warn when an apt source host is unreachable (#383)

- never corrupt or delete the ai-config checkout (#384)

- strip GIT_* and require .git in the git-pull sections (#385)

- report SKIP, not OK, for sections that did nothing (#386)

- never lose or soften a row in the update summary (#387)

- warn on unfetchable apt sources and kept-back packages (#388)

- stop git-repos syncing nothing without a word (#389)

- stop failed snapshots reading as no changes (#390)

- print the summary with %s, never %b (#391)

- cut every tool-sourced detail line to printable ASCII (#392)

- stop failed apt, snap, claude and npm snapshots reading as no changes (#393)

- name what brew and mas left outdated; stop swallowing brew trust (#394)

- treat a held package as installed in every apt guard (#395)

- stage to .new and rename over the target (#396)

- keep every redirect-following download on https (#397)

- verify the release tarball before building it as root (#398)

- reinstall a package dpkg marks reinstall-required (#400)

- bound dev-tool probes with the gtimeout fallback (#401)

- run rustup and cargo from HOME, not the caller's cwd (#402)

- report a failed signer parser instead of no hint (#403)

- run provision apt non-interactively (#405)

- gate the repo URL seam and end clone options (#407)

- triage ggshield scan exit codes (#408)

- re-sync wiring block from ai-config#345 (#413)

- add ~/.local/bin on macOS too (#419)

- bump filelock to 4.2.1 (#422)

- bump msgpack, black, nbconvert, setuptools for Dependabot (#423)

- bump tornado 6.5.10 to 6.6 for Dependabot (#425)

- skip base .git; fail developer on clone error (#428)

- install azure-cli as a cask (#429)

- warn when vim-plug setup fails (#430)

- report half-installed casks in brew-drift (#434)

- refuse a run whose sources changed mid-trace (#435)

- retry every pinned third-party download (#436)

- verify gitleaks and the Microsoft key deb before use (#437)

- fail when a .bats file disappears (#438)

- refuse an unreadable root Makefile (#439)

- quote the macOS gnubin prepend (#440)

- never let CI's lint skip shellcheck (#441)

- never let CI's make test skip a tool (#442)

- report half-configured packages and a lost MS keyring (#443)

- pin ruff and keep its bumps out of automerge (#447)

- list past 30 issues in uv-lock-refresh lookups (#449)

- fail a requirements rendering when uv export fails (#452)

- quote only the failed job's log in the refresh report (#453)

- name where CI gets each refused tool (#456)

- pass reverted set to cross-check to avoid false positives (#457)

- open a scoped PR instead of a bare push (#469)

- offer id_rsa after home on the direct route (#470)

- update-laptop falls back to laptop-1 (#471)

- isolate macos.bats path constants from real HOME (#475)

- scrub ntfy credentials from cadence detector and redact notifications (#477)

- make clone and listener checks TMPDIR-shape proof (#478)

- drop unused gitleaks path allowlists (#480)

- load Google Cloud creds per command (#481)

- account for every cloned repo in the hook config (#482)

- put pyenv shims on PATH without activation (#485)

- gate sudo seams on BATS_TEST_TMPDIR (#489)

- harden Windows PowerShell setup (#490)

- honour checksum and root-path seams only under bats (#491)

- honour root-path and install seams only under bats (#492)

- install pinned globals through Homebrew npm, never the system npm (#493)

- honour verifier and trust-anchor seams only under bats (#495)

- honour the AWS verifier and key seams only under bats (#496)

- hold the SIGINT control's gap open until the leaf reports it (#498)

- open the weekly digest PR from a workflow, since the routine cannot (#501)

- install checkov from Homebrew, outside the shared uv lock (#505)

- install tflint as the pinned release binary (#508)

- drop oh-my-zsh git plugin in agent shells (#513)

- make the ansible venv pyenv's global version (#519)

- hold vulnerability PRs out of automerge (#530)

- keep UpdateHostKeys off, per the fleet spec (#541)

- one registry host name for ssh-keys and the audit (#543)

- give every fleet host name its full name (#548)

- read sshd -T keywords case-insensitively in ssh-harden (#549)

- load DISM via Windows PowerShell, install mongodb-shell (#552)

- refuse setup under Microsoft Store pwsh (#555)

- log in to cruncher's Windows sshd as bruja (#558)

- stop linking ai-config .cursor/plugins (#559)

- verify dmg before mount, diskutil mount, backlog one-liners (#564)

- allow rex-archive-keyring through the apt pin (#565)

- scan what the remote lacks, not stale refs (#574)

- drop the legacy home key from the ssh agent (#577)

- drop spotify and atom from the Chocolatey list (#586)

- install-check the shape mutation-lines uses (#587)

- ask to quit Rex.app only when needed (#590)

- build tools with the system openssl (#592)

- retry a failed systemd reload for /tmp (#597)

- stop reporting failed gems and npm parts as OK (#599)

- seventeen small repairs from the backlog check (#601)

- use the current ruby's gem folder on macOS (#616)

- add home, the wired name of home-1 (#619)

- refuse to run setup_env.sh as root (#623)



## CI

- add ShellCheck to lint, create GitHub Actions CI workflow

- install zsh on ubuntu runner for lint step

- Phase 4 — ShellCheck + GitHub Actions CI

- add ShellCheck to lint and GitHub Actions CI workflow (#2)

- add gitleaks secret scanning and document local-only state (#5)

- fix auto-merge condition and add lint-macos job (#8)

- restore auto-merge for all PRs (not just dependabot)

- fix auto-merge — remove --auto flag that required branch protection

- fix auto-merge branch ref for pull_request events

- hygiene improvements — master CI, plugin cache exclusions, GITLEAKS_VER pin, pre-commit hook, doctor symlink roots (#21)

- add Snyk code scan to CI pipeline

- fix gitleaks allowlist syntax and remove snyk-scan (#23)

- build kcov from source on Ubuntu 24.04 (not in apt repos) (#47)

- enable ptrace for kcov and gate auto-merge on bash-coverage (#49)

- enforce Cursor guidance sync from Claude sources

- add PR title lint workflow

- remove bash-coverage from auto-merge gate (#87)

- add bash and PowerShell coverage badges (#88)

- replace kcov gate with macOS xtrace gate at 90% (#116)

- raise test count floor from 779 to 840 (#170)

- hold unlabelled Renovate PRs for triage (#243)

- cap all 7 job runtimes with timeout-minutes (#247)

- run the bats suite on macOS and gate merge on it (#306)

- raise bash-coverage timeout to 60 minutes (#344)

- upload full make test log on failure (#359)

- pin powershell job to ubuntu-24.04 (#368)

- shard across three macOS runners (#411)

- shard traced Linux suite as the single Linux gate (#414)

- install consumed CI renderings on 3.14 before merge (#424)

- skip drafts, retry the policy refusal (#458)

- fail a shard that wrote to the real host roots (#504)



## Documentation

- rewrite README with current layout, options, and .claude info

- add BATS testing infrastructure design spec

- add BATS testing infrastructure implementation plan

- expand testing section in CLAUDE.md and README with mock pattern and rules

- update CLAUDE.md mock table with 23 new mock env vars

- add Makefile lint target design spec

- add Makefile lint target implementation plan

- add remaining test coverage design spec

- clarify brew_update absent test and sudo mock behavior in spec

- add remaining test coverage implementation plan

- update CLAUDE.md mock table with 13 new mock env vars

- update README with full scripts/ listing and make lint target

- move setup_windows.ps1 into powershell/ directory in README

- fix setup_windows.ps1 path reference in Windows setup steps

- add powershell test coverage design spec

- add powershell test coverage implementation plan

- add PowerShell testing instructions to README

- update CLAUDE.md for powershell/ directory, all scripts, and PowerShell standards

- require TDD as mandatory practice in global CLAUDE.md

- add powershell setup improvements design spec

- add powershell setup improvements implementation plan

- add zshrc.d test coverage design spec

- add zshrc.d test coverage implementation plan

- add spec for setup_env.sh function extraction

- add implementation plan for setup_env.sh function extraction

- add dotfiles modularization design spec

- add bootstrap_mac.sh + bash5 prereq check to modularization spec

- add implementation plans for dotfiles modularization phases 0-5

- update README.md for post-modularization architecture

- update CLAUDE.md for post-modularization architecture

- add Brewfile profile split design spec

- add Brewfile profile split implementation plan

- add mas brewfile integration design spec

- add mas brewfile integration implementation plan

- add macOS setup_env.sh capability migration design spec

- add Linux setup_env.sh capability migration design spec

- document wsl2_workstation profile and HAS_SNAP capability

- update Key Conventions to reflect removed WORKSTATION/CRUNCHER aliases

- document personal repo memory sharing policy in CLAUDE.md

- add memory commit rule to global CLAUDE.md

- add next-steps spec and mark prior plan partial

- plan hygiene and superpowers status index (#6)

- update README and CLAUDE.md for April PRs

- update auto-merge policy — dependabot only, all CI jobs required

- add 5 new feature specs for next improvement round

- write implementation plans for all 5 April round 2 features

- require secrets guarding in all repos

- add check-versions to usage, CLAUDE.md, README

- add ADR design spec

- add ADR requirement to global CLAUDE.md

- add docs/adr/ with five seed ADRs

- clarify ADR-0003 legacy hostname alias carve-out in Decision

- add docs/ subtree to CLAUDE.md layout

- add docs/ to README layout, fix stale auto-merge text

- update superpowers index — check-versions Done, add ADR plan

- document config/local.sh machine-local overrides

- document config/local.sh machine-local overrides

- mark local-overrides and granular-update-flags Done in superpowers index

- add adr-implementation plan file

- mark doctor-enhanced and workflow-test-coverage Done in superpowers index

- add design spec for brew-mas-install-flags

- update brew-mas-install spec to match setup_env.sh dispatch syntax

- add implementation plan for brew-mas-install-flags

- add design spec for logic review process

- add implementation plan for logic review process

- add mandatory test categories to TDD section in global CLAUDE.md

- add Logic Review section to global CLAUDE.md

- add pre-commit logic review reference to Committing Work section

- add brew-mas-install-flags and logic-review-process to superpowers index

- add cursor config sync design spec

- add cursor-sync implementation plan

- add feature branches, auto-merge, and secrets scan requirements to global CLAUDE.md

- update CLAUDE.md symlink strategy and layout for .claude/ and .cursor/

- add workflows-refactor and interactive-version-update design specs

- add workflows-refactor and interactive-version-update implementation plans

- mark interactive-version-update Done in superpowers index

- add PATH-based mock pass-through pattern to CLAUDE.md

- update CLAUDE.md with mock pass-through vars and test seams

- add branch cleanup instructions to CLAUDE.md

- add Cursor parity note and env which explanation to CLAUDE.md

- require docs/superpowers/README.md index in repos using superpowers workflow

- add update-summary design spec

- add update-summary implementation plan

- restrict Snyk CI guidance to supported language repos

- require pre-commit hook with lint + ggshield in all repos

- verify PR/branch exists before pushing to an open PR branch

- mark update-summary Done in superpowers index

- ADR 0006 — shell script testability conventions

- add bootstrap-tests design spec

- add bootstrap-tests implementation plan

- use ?event=pull_request for CI badges in personal repos

- add Backlog section to superpowers README; add format spec to CLAUDE.md

- mark bootstrap-tests Done in superpowers index

- add linux.sh split and Brewfile drift to backlog

- update README, CLAUDE.md, and memory for session work

- add shell script testing pitfalls section to CLAUDE.md

- add exit code propagation / fail-fast guidance and bash 3.2 note

- generalize testing pitfalls and pre-commit checklist for all languages

- add return code propagation rules to global CLAUDE.md

- add BATS direct-call error-capture pattern to memory

- add BATS direct-call error-capture pattern to global CLAUDE.md

- add pr-review gate design spec

- mark pr-review-gate plan as Done

- add GitHub MCP server design spec

- add full path to cli-config.json in cursor skill description

- align TDD rules with mattpocock tdd skill (#37)

- update refactor skill output format to use superpowers spec template (#39)

- add linux package update tracking design spec

- fix date in linux package update tracking spec (2026-04-16)

- fix refactor-skill entry and add linux-package-update-tracking to superpowers index

- link adr and superpowers indexes from README.md directory tree

- add refactor-skill plan file and link from index

- add linux-package-update-tracking implementation plan

- add MOCK_DPKG_QUERY_EXIT, MOCK_DPKG_OUTPUT, MOCK_SNAP_LIST_OUTPUT, MOCK_RPM_OUTPUT to mock table

- mark linux-package-update-tracking Done after PR #40 merged

- add subagent worktree path guidance to CLAUDE.md and memory

- add Comments section to CLAUDE.md — document why not what

- add external limitations to comments guidance — link to upstream bugs and decisions

- document pre-commit hook and ggshield as required in README and CLAUDE.md files

- add Idempotency section to CLAUDE.md — cornerstone of shell, Ansible, Terraform work

- add full stale branch cleanup procedure to global CLAUDE.md

- update remaining cleanups memory — batch 3 complete

- add PR monitoring rule to CLAUDE.md

- resolve merge conflict in CLAUDE.md

- broaden set -e exception to cover all git hooks

- add memory — use package-manager queries not command -v for mock-friendly detection

- update packer proxmox gotchas with session learnings

- session memory updates — packer gotchas, molecule Docker contention

- document stale pre-push hook gotcha in global CLAUDE.md

- require pr-review skill before every feature branch push

- update proxmox memory — remove stale TestProxmoxApply refs, add LVM sizing gotcha

- require >=90% line coverage as the project standard

- ask learn+document questions after every PR or master commit

- document bash coverage tooling failures and current state

- add behavior standards file

- mark powershell and bash coverage gate plans as done

- add linux.sh split design spec

- add linux-sh-split implementation plan

- add brewfile-drift design spec

- add brewfile-drift plan and move backlog item to In Progress

- clarify _update_ok/_update_warn lifecycle constraint; add conditional file write test memory

- add learning analysis as durable backup rule in git-workflow.md

- require common macOS/Linux .gitignore entries in every repo

- require docs/superpowers and docs/cursor in every repo

- add brewfile-drift-leaves spec

- add brewfile-drift-leaves implementation plan

- add exhaustive Cursor agent guidance

- add standards source mapping to Cursor rule

- require docs/cursor specs, plans, and index

- align cursor docs index structure

- document worktree-safe pre-push root resolution

- move cursor plan docs into dedicated plans directory

- cloud-init overwrites baked SSH keys; worktree tfvars schema mismatch

- require full post-merge cleanup (worktree + branches + pull) (#74)

- add etch-cli Phase 1 implementation plan

- move etch-cli phase1 plan to etch-cli repo

- add cargo fmt / tarpaulin compatibility memory for math repo

- add cursor sdk skill guidance

- save PR #45 learnings to memory

- document MOCK_CLAUDE_STDOUT and whats-new test seams in CLAUDE.md

- add Claude Code weekly features digest 2026-05-08

- add whats-new-anthropic design spec

- add whats-new-anthropic implementation plan

- add anthropic-new-features directory and README

- update CLAUDE.md for whats-new-anthropic script

- mark whats-new-anthropic plan done in superpowers README

- document pre-push stdin redirect requirement

- add Claude Code weekly features digest 2026-05-11

- add Rust standards — injectable I/O, tarpaulin patterns, io::Error::other

- add Python standards — __main__ guard, TDD stubs, ProcessPoolExecutor fallback

- trim PowerShell section in dotfiles CLAUDE.md

- trim Shell Scripts section in dotfiles CLAUDE.md

- add standards pointer to PowerShell Testing section in dotfiles CLAUDE.md

- add Rust clippy lints and shell pitfalls from dotfiles/etch-cli learnings

- route language learnings to per-language standards files in learning analysis

- document local skill modification policy in CLAUDE.md

- add ai-config split spec

- add Migration section to ai-config split spec

- add ai-config split implementation plan

- add .devcontainer removal spec

- add .devcontainer removal implementation plan

- add test-path grep rule to CLAUDE.md Testing Rules

- add knowledge directory for reference material

- add architecture docs and web research categories

- add Definition of Done

- 2026-05-17 retrospective — dotfiles drift + ai-config split

- add Committing Work section with caveman-commit reference

- add Claude Code weekly features digest 2026-05-18

- document pre-push selective test triggering

- document setup_claude_plugins in setup_user entry point

- mark windows-ai-native-setup plan Done; update test count

- document _UPDATE_SECTION_ORDER coupling in update workflow

- ADR-0007 — Codify branch protection via script

- update ADR-0007 — required_signatures removed

- add Anthropic weekly features digest 2026-05-25

- add Claude Code weekly features digest 2026-05-25

- remove RHEL/dnf/yum references after distro cleanup

- add missing Brewfile variants, docs/ subdirs, gitconfig_windows

- add getting started guide and fix Windows setup section

- move coverage-brewfile-helpers to Done, add backlog items

- update BATS test count to 590

- update test count to 602 and mark coverage-run-update-optional-tools Done

- update test count to 609 and mark coverage-run-update-sections Done

- update test count to 614 and mark coverage-install-terraform-skill Done

- update test count to 616, mark coverage-setup-env-direct-run Done, clear backlog

- document setup_env prereq bypass test assertion pattern

- note count assertion caveat for section removal

- mark coverage-workflows-setup-chains Done

- mark coverage-update-summary-gaps Done

- update bash coverage to 85% (2026-05-28, 662 tests)

- update test count to 674, mark coverage-workflows-gaps Done

- mark coverage-update-summary-casks Done

- add spec for helpers.sh gaps-2 coverage

- add plan for coverage-helpers-gaps-2

- update test count to 693, mark coverage-helpers-gaps-2 Done

- document load_setup_env OS detection side effect

- update bash coverage to 90% (2026-05-30, 693 tests)

- clear stale backlog entry (coverage-helpers-gaps-2 done)

- add coverage-per-file-gaps plan (In Progress)

- mark coverage-per-file-gaps Done, 705 tests

- add doctor test conventions section

- add per-file gap backlog and ceiling notes

- update test count to 709, mark coverage-macos-install-errors Done

- update test count to 714, mark coverage-helpers-doctor-error-paths Done

- mark coverage-helpers-setup-functions Done, 716 tests

- mark coverage-workflows-pip-update Done, 718 tests

- add Claude Code weekly features digest 2026-06-01

- add Anthropic weekly features digest 2026-06-01

- mark coverage-workflows-minor-paths Done, 720 tests

- update BATS test count to 723 after PR #117

- mark coverage-more-tests Done, 723 tests

- mark coverage-gap-tests Done, 726 tests

- add ADR-0008 for PS4 xtrace bash coverage approach

- add ADR-0009 and ADR-0010 for recent decisions

- add ADR-0011 and ADR-0012 for April decisions

- replace Powerlevel10k with Starship in README

- update BATS test count to 729 after PR #119

- document run_update pip hang pattern in Testing Rules

- remove DoD section (all items covered by global behavior.md)

- add 5 backlog items from 2026-06-05 retro

- update BATS test count 729 → 731 in CLAUDE.md

- note brew trust coupling when adding new taps

- add Claude Code weekly features digest 2026-06-08

- pointer stub per ADR-0020 (#134)

- add Claude Code weekly features digest 2026-06-15

- add Anthropic weekly features digest 2026-06-15

- sync CLAUDE.md with recent changes

- sync CLAUDE.md and plan index after PR #138

- document formula/cask dedup rule and fix docker example

- add Ubuntu 26.04 Resolute Raccoon support spec

- add PR1 Ubuntu 26.04 detection and package files spec

- add Ubuntu 26.04 PR1 implementation plan

- mark ubuntu-2604-pr1 Done after PR #143

- sync CLAUDE.md and README for Ubuntu 26.04 support

- add PR2 Ubuntu 26.04 Docker cgroup v2 and Python 3.13 spec

- add Ubuntu 26.04 PR2 implementation plan

- mark ubuntu-2604-pr2 Done after PR #144

- update test count 749 → 753

- document brew upgrade node plugin fix for Linux

- mark ubuntu-2604-pr3 Done after PR #145

- update test count 753 → 759

- ubuntu-2604-pr4 — ARM64 support + version bumps

- ubuntu-2604-pr4 ARM64 support + version bumps

- mark ubuntu-2604-pr4 Done, update test count to 765

- mark ubuntu-2604-pr5 Done after PR #147

- add HAS_FLATPAK to capability table

- update test count 769 → 772, mark ubuntu-2604-p3 Done after PR #149

- mark P3-6 resolved — restart_fah SysV init fixed in PR #150

- add pip-venv-audit backlog item

- add pip-venv-audit spec

- add ansible venv pkg list and ruff venv note

- move pip-venv-audit to All Plans (In Progress)

- add pip-venv-audit implementation plan

- mark pip-venv-audit Done

- bump test count floor 729→779, update BATS count to 782

- add env -i pyenv mock pattern and ubuntu26 noble fallback note

- ADR-0013, plan status Done, 806 test count after PR #162

- add Claude Code weekly features digest 2026-06-22

- add Anthropic weekly features digest 2026-06-22

- update Anthropic platform state 2026-06-22

- add bug-scan to Phase 3 chain

- bump test count floor to 806, note 810 tests as of 2026-06-25

- update test count to 834 after state-ledger-integration PR #166

- state-ledger integration — ADR-0014, test count 840, plan index

- update CLAUDE.md — ledger wiring for all run_* functions, 848 tests

- add PR #168 to superpowers plan index

- add Claude Code weekly features digest 2026-06-29

- add Anthropic weekly features digest 2026-06-29 (#169)

- compact CLAUDE.md layout tree, drop 3 redundant rows

- remove Installation Guards duplicate of shell.md

- add July 2026 retro action items

- note load_mocks pyenv default; bump test count to 850

- add recreate-ruby design spec

- add recreate-ruby implementation plan

- mark recreate-ruby plan done, bump test count to 861

- sync test count and plan index for dotfiles#174

- add Anthropic weekly features digest 2026-07-06

- add Claude Code weekly features digest 2026-07-06

- add state-ledger bootstrap design spec

- add state-ledger bootstrap plan

- sync test count to 874 after PR #177

- fix stale sync-agent-guidance description in README

- add Claude Code weekly features digest 2026-07-13

- add Anthropic weekly features digest 2026-07-13

- ADR-0015 — continuous vulnerability monitoring of release SBOMs

- add sync-git-repos design spec

- fix sync-git-repos spec per review

- fix contradictory legacy-rsync gate wording

- fix sync-git-repos no-upstream + DRY hostname gate

- add sync-git-repos implementation plan

- mark sync-git-repos plan Done (PR dotfiles#182)

- add scripts-dir-cleanup design spec

- mark scripts-dir-cleanup Done (PR dotfiles#183)

- update stale test count 927 -> 937

- add scripts-world-class design spec

- mark scripts-world-class Done (PR dotfiles#185)

- add Anthropic weekly features digest 2026-07-20

- add Claude Code weekly features digest 2026-07-20

- add maintainability-pass backlog row

- add Claude Code weekly features digest 2026-07-27

- add Anthropic weekly features digest 2026-07-27

- backlog auto-install of git hooks in setup_user

- spec auto-install of git hooks across repos

- pin sweep return-code handling at both call sites

- add multi-lens review to git-hooks spec

- apply lens dispositions and empty-HOOKS_DIR guard

- round-2 lens fixes -- content digest, hook post-condition

- move git-hooks item from backlog to plan index

- external review -- post-condition scope, cadence open question

- settle update cadence on the 7950X

- note digest is inversely coupled to symlink normalization

- plan for auto-install git hooks sweep

- backlog a fleet-critical bug hunt

- point the bug-hunt row at the dossier

- README reflects self-installing hooks and dry-run's real scope

- backlog the two items left open by #189

- backlog a doctor check for pinned core.hooksPath

- spec a doctor check for pinned core.hooksPath

- record multi-lens review on the hooksPath spec

- revise hooksPath spec against the multi-lens findings

- cut the hooksPath spec down to what survived review

- fold the git-hooks summary row into the hooksPath spec

- split the strip from the detector, promote the unexplained writer

- fix two test specifications that could not fail

- plan the hooksPath work as two PRs

- mark hooks-gitdir-strip plan done (dotfiles#190)

- spec stripping inherited git vars in BATS setup

- record Step 8 multi-lens review on git-env spec

- revise git-env spec per Step 8 dispositions

- record Step 8 round-2 lens findings on git-env spec

- cut git-env spec to the boundary fix

- record the round-3 lens skip and its reasoning

- close two gaps from the independent spec review

- settle both implementer items with real measurements

- add the plan DONE banner, correct the CI job list

- backlog the git-hook self-coverage gap

- close out npm global pinning, file its two follow-on rows

- retire the json2yaml backlog row, fixed in dotfiles#193

- document hooksPath doctor check in README, backlog two deferrals

- spec the two git-hook detection gaps

- record multi-lens review — Gap 2 premise refuted

- reframe Gap 2 as advisory, apply lens corrections

- round 2 lenses — detector is blind to include-borne pins

- split the hooksPath item out of the pre-push spec

- plan the pre-push self-coverage fix

- record the .zsh scope widening on the pre-push spec

- sync spec Design section with the widened regex

- ADR-0017 — the pre-push trigger fails closed

- correct ADR-0017's inert set and fail-open gap

- reconcile the pre-push plan with what shipped

- mark the pre-push plan Done (dotfiles#195)

- sync README and backlog after the fail-closed pre-push change

- backlog the core.quotePath path-anchor gap

- re-scope the maintainability backlog row, premise falsified

- add Claude Code weekly features digest 2026-08-03

- add Anthropic weekly features digest 2026-08-03

- mark the 2026-07-29 hooksPath spec contract superseded

- correct the projects/ memory tracking claim

- sync the surfaces PR #199 left stale

- say why the coverage set comes from git, not a glob

- publish the CI figure, not the local one

- refresh the bash coverage figure from CI

- record why the --json guard branch is untested (#206)

- add Anthropic weekly features digest 2026-08-10

- add Claude Code weekly features digest 2026-08-10

- spec bats provisioning parity and zsh lint scope

- self-review fixes on bats/zsh scope spec

- append multi-lens review to bats/zsh scope spec

- address all three lens findings on bats/zsh scope spec

- address round-2 lens findings on bats/zsh scope spec

- address scoped round-3 findings; ZSH_FILES was still short

- plan for bats provisioning parity and zsh lint scope

- enumerate rename blast radius, pin lint output format

- collect the two unmeasured field facts into one block

- park the third-instance learning for the Phase 3 pass

- record why ratna alone has no --exclude=personal (#207)

- reconcile the coverage figure against CI, name the durable bats fix

- CI's pinned download has no retry, so one 503 fails the job (#209)

- macs are blind to the Make 4.x behaviour class (#210)

- GNU Make 4.x on macOS (#211)

- make the MAKEFLAGS rule enforceable, flag the four parses (#212)

- delete the duplicated round-3 review section (#213)

- publish CI's coverage figure and close out the plan (#215)

- setup_user now installs GNU make on macOS (#216)

- the gnubin prepend reaches interactive shells only (#217)

- six return codes that report false success

- correct two cited line numbers in the cluster spec

- record round-1 Multi-Lens Review on the cluster spec

- address all three round-1 lens findings

- address round-2 findings, all three from round-1 corrections

- address round-3 findings, close the guard at install state

- move two warnings out of the spec and into checks

- eight tasks for the silent-false-success cluster

- mark silent-false-success cluster done

- record the Linux bats teardown hang

- correct the dpkg-query mock row from measurement

- point the mock row at the class write-up

- publish CI's figures, document the bats seam and the Linux PATH gate

- nine learnings artifacts owed, not four

- record the doctor gate-dependency detection gap

- publish CI's figures and close out the plan

- the agent tool shell is not the 3.81 actor

- drop the learnings-debt row, already paid

- system-wide GNU make on macOS

- self-review fixes to the system-make design

- three lenses killed the system-make design

- target the hooks, not the environment

- retire the hook-make design on a null result

- close the make-actor question with the measurement

- re-record coverage figures from a single CI run

- test count 1367 after PR #221

- spec single identity table for bash and zsh

- record step 8 lens skip on the identity spec

- plan single identity table, 10 tasks

- add Anthropic weekly features digest 2026-08-17

- add Claude Code weekly features digest 2026-08-17

- CI figures after PR #222

- README profile table and the add-a-machine rule

- record the two zsh actor traps from #222

- the any-key assumption resolved, confirmed

- spec the zsh legacy-identity consolidation

- revise the zsh legacy-identity spec after lens review

- round 2 reverses the gcloud design in the zsh spec

- round 3 cuts the gcloud work from the zsh spec

- move A3's invariant and Part A's scope into the artifacts

- give B2 and B4b a fixture method that actually works

- plan the zsh legacy-identity consolidation

- backlog the unpinned _pip_pkgs duplication

- the checkov pin is a decision, not a constraint

- backlog the discarded pip check verdict

- pip check is not sufficient, and results are discarded

- backlog the untested no_legacy exception path

- backlog the tolerated double detect_env call

- backlog the missing CI job timeouts

- record CI figures and close out #223

- ADR-0021 — hand-typed test oracle for the identity table

- ADR-0021's own receipt was wrong, fourth time

- say lines, not occurrences

- backlog the oracle comment's comment-to-code ratio

- name the receipt's expiry condition

- the closing rule rejected its own example

- document the mutation that actually isolates the variable (#224)

- backlog pep621 for dotfiles' renovate config

- spec adding uv to the Brewfile

- uv needs two edits, not one — Linux ignores the Brewfile

- revise uv spec against three lens findings

- backlog uv's unpinned drift, with its revisit trigger

- --inexact does not protect conflicting packages

- round 2 — two of my own corrections were defective

- record the Multi-Lens Review section

- plan adding uv to both platforms' install paths

- index the brewfile-uv plan

- Task 3 needs ssh -A, measured before dispatch

- coverage figures from CI for #225

- mark brewfile-uv plan done

- uv is installed on Linux but not reachable

- the reachability table was measured wrong

- linuxbrew on the login-shell PATH

- retire the linuxbrew login-PATH design

- backlog names .zshenv, not .zprofile

- brew reachability via a tracked .zshenv

- scope the .zshenv fix to Linux only

- name what would widen the .zshenv scope

- exclude cruncher, gate on PROFILE not LINUX

- include cruncher, dormant, per operator

- cruncher may become native Linux

- .zshenv design blocked, assumption refuted

- v2 -- guard on non-interactive, append not prepend

- v2 blocked -- same class as v1, one file over

- v2's exported append degrades tmux panes

- resolve brew by prefix inside setup_env.sh

- block the setup_env probe -- no consumer

- record the salvage path and the cruncher risk

- close the brew-reachability thread, four designs

- a capability tag does not gate installation

- close v2, its recommendation was stale on arrival

- bats' EXIT trap is what prints the TAP line

- clearing the trap and never installing one are opposite

- bash-coverage runs the same suite in a separate job

- coverage figures from #226, and 91% is now a rule

- drop the boto3 declaration

- checkov floor >=3.3.13, operator decision

- fold the checkov floor in with the boto3 drop

- coverage and test figures after #228, spec marked Done

- scope the accepted-risk claim to the deployment (#229)

- #227 was Dependabot, and auto-merge lets a lock-only diff through

- record the fleet-wide Dependabot decision

- #227's actor was Dependabot, not Renovate (#230)

- tracer's case-label regex misses numeric labels

- the preset fix is necessary and not sufficient

- narrow the Renovate row — PENDING is not INERT, Monday is the test

- the cause is mode=silent, set above every repo's config

- file the BASH_SOURCE tracer row I said I would not claim unmeasured

- sync CLAUDE.md figures, document renovate.json state, ADR-0022

- land two shipped backlog rows, correct one that went false

- spec bash-version guard for config/profiles.sh

- address Step 8 lens findings on the bash-guard spec

- measure the fragility claim, move its test to Group B

- rebuild the doctor fix on a sentinel after round 2

- cut the bash-version guard, narrow to the real gap

- prohibit env -i in the test harness, fix five case defects

- make T3's safety self-verifying, generalize the stopping rule

- plan the identity-table fail-closed change

- record #239's CI figures and close the plan

- Renovate is confirmed working here, and mode=silent is not

- add Anthropic weekly features digest 2026-08-24

- add Claude Code weekly features digest 2026-08-24

- projects/ IS symlinked, and this file said otherwise

- record CI's coverage figure and a counter-example to the local-vs-CI rule

- surface the weekly cadence in README's layout and usage tables

- record two review findings against ADR-0024

- document the heartbeat contract and amend ADR-0024

- design job timeout-minutes for all 7 CI jobs

- fix two self-review findings in the timeout spec

- address round-1 lens findings on the timeout spec

- reduce the guard and correct two over-claims

- drop the guard test, ship the seven timeout lines

- record the 6 Dependabot alerts as upgrade-proof

- scope the no-guard bet to the population actually counted

- name the self-reference in the no-guard bet

- plan the seven timeout-minutes lines

- two CI jobs documented advisory actually gate

- mark the timeout plan Done

- ADR-0025 — no mechanical guard for CI job timeouts

- correct advisory claim on two blocking jobs

- 7 orphaned worktrees hold 192 unique permission rules

- sync coverage provenance and the plist re-install requirement

- _count over-count now has a measured instance

- sync the figure and its provenance to #249

- ADR-0026 — the cadence detector contract is two streams

- -t update run truthfulness design

- retire the pip-check row, correct the summary row

- narrow update-truthfulness scope after multi-lens review

- correct the exit-rate window and the always-returns-0 claim

- ship the err_* one-liner ahead of the exit contract

- update-run truthfulness, 6 tasks

- sync the figure to CI's run on #250

- record the -t update exit contract

- add Anthropic weekly features digest 2026-08-31

- add Claude Code weekly features digest 2026-08-31

- update_run cd guards split 3/2, not 5

- self-review fixes to cd-guards spec

- record round-1 multi-lens review

- revise cd-guards spec on round-1 findings

- revise on round-2 findings, close review

- correct cheat.sh curl line refs

- 7 tasks for the cd-guards spec

- cadence_notify test defeated by real local.sh

- record measured gate falsifiability

- curl mock emits stdout alongside -o

- correct install-path function name to run_setup_user

- err_cheat.sh carries the body, not just errors

- gate 4 was impossible, corrected to -eq 1

- name the two docs this branch falsifies

- date the cheat.sh artifact sizes

- post-merge sync for #251

- correct update-run exit contract and summary sample in README

- awscli download signature verification design

- correct the coverage budget and an overstated inference

- drop the superseded coverage paragraph

- record CI coverage for #252 and close the shipped backlog row

- delete the EXIT trap in _dotfiles_run_tmpdir_setup

- add the run-tmpdir EXIT trap spec, retire its backlog row

- retract M8, add the destructive-window guard and class invariant

- ledger drift can never clear a dotfiles entity

- withdraw Group A2, rebuild G3 as an allowlist ratchet

- freeze review-section references by name as well as number

- run_tmpdir EXIT trap removal, 4 tasks

- mark run-tmpdir-exit-trap Done

- record #254's CI coverage and test count

- record #255's CI test count and coverage

- record two verified CLAUDE.md drift findings

- add Anthropic weekly features digest 2026-09-07

- add Claude Code weekly features digest 2026-09-07

- two drift findings from the model-generation-audit re-run

- record #257's CI test count and coverage

- re-anchor #257's squash-severed SHA, backlog one that cannot be

- correct eight drifted figures and a dangling standards path

- retract the ledger-drift row, its premise is false

- unwired units — delete two, wire one

- drop the wiring — the spool already drains, delete all three

- round 2 — fourth unit, and the acceptance check was inert

- unwired units cleanup, 8 tasks

- replace the local coverage preview with CI's figure

- give the b4ced0d anchor its PR pointer

- retire the b4ced0d anchor row, now fixed

- correct #259 backlog count, record its CI coverage

- correct nine CLAUDE.md claims found by audit

- retire three stale rows, narrow one

- anchor package-named install assertions

- record round-1 multi-lens review of install anchoring

- cut install anchoring to the one colliding site

- fix three claims from round-2 risk re-review

- record owner disposition for round-2 review

- fix three claims from round-3 review

- record owner disposition for round-3 review

- anchor the pyenv install assertion, 2 tasks

- record #260's CI figures, mark its plan Done

- record the plan-index table reflow on Edit

- mark rules symlink skip plan Done (#261)

- CLAUDE.md coverage figures vs tdd.md

- symlink loop links runtime state

- record dod-log.bak merge on workstation

- dotfiles CLAUDE.md re-sort design

- self-review fixes for CLAUDE.md re-sort

- record round-1 multi-lens review of re-sort

- address round-1 review of CLAUDE.md re-sort

- record round-2 multi-lens review of re-sort

- record edit-capable pointer probe results

- descope CLAUDE.md re-sort to clean subset

- record round-3 scoped risk review

- address round-3 review with measured dry run

- descoped CLAUDE.md re-sort, 4 tasks

- trim CLAUDE.md coverage records, table, links

- mark CLAUDE.md re-sort plan Done

- drop dated figures from coverage union bullet

- check-agent-guidance fails in worktrees

- fix re-sort index row link labels

- add the claude workstation to the identity table

- name the grep population, anchor CLAUDE.md citations

- round-1 review — add the claude-1 twin

- round-2 review — drop the twin, fix the criterion

- record cruncher's status in the twin criterion

- cruncher may move from WSL2 to CachyOS

- cruncher becomes a CachyOS gaming box

- claude workstation identity, 6 tasks

- replace two gates that pass on the base tree

- correct the suite count from 45 to 44

- correct the legacy-vars and edit-count claims

- drop the Machines column, fix the twin criterion

- add the claude workstation identity row

- mark claude workstation identity Done

- pre-push gates the wrong tree from the main checkout

- name claude in the wired-only list, drop "by design"

- name claude in the wired-only comment

- retire stale table counts, freeze the oracle's record (#262)

- record the direct-to-master CI gap and its measured cost

- key the wired-only rule on registrations, not interface count (#264)

- record two findings from the claude provision

- record an unchecked download that can delete the go toolchain

- record the CI-only extract_new_content failure

- record the Linux provisioning work from #273

- note the NVIDIA arm and its reboot requirement

- record the nvidia runtime registration and its test seam

- give GNU coreutils precedence on 26.04

- record that --dry-run executes destructive operations

- add Claude Code weekly features digest 2026-09-14

- add Anthropic weekly features digest 2026-09-14

- correct the mcp.json symlink claim, backlog its findings

- gate --dry-run on irreversible operations

- record Step 8 multi-lens review of the dry-run spec

- re-derive the dry-run spec from egress, not from a verb list

- record round-2 multi-lens review of the dry-run spec

- apply round-2 dispositions to the dry-run design

- implementation plan for dry-run egress gating

- fix a vacuous acceptance gate found at pre-flight

- record the docker-ci skew and the nala hang

- mark gnu-coreutils-resolute Done

- add two missing entry points, qualify the gnubin count

- shrink apt hazard rows to one-line pointers (#281)

- repoint docker-ci skew row to terraform_ansible#190

- docker-ci skew nudge rolled out on both runner hosts

- mark claude-provisioning-gaps Done

- track the shellcheck drift doctor arm as its own row

- track the coverage badge's missing liveness signal

- ADR-0033 — hook target at depth one, sweep threat model

- track the unreadable-root fallthrough in the hook resolver

- doctor asserts the resolved shellcheck matches the pin

- route the macOS verdict through doctor_warn, fix mutation list

- record Step 8 multi-lens review for the shellcheck pin check

- move the shellcheck pin check from doctor into make lint

- descope shellcheck pin rows to a platform-aware install hint

- scope the Linux hint to Ubuntu, name CLEAN_PATH in tests

- approve shellcheck hint spec, backlog absent-tool gap

- shellcheck install hint plan

- mark shellcheck install hint Done (#287)

- stop hand-listing _update_warn callers (#289)

- record missing fleet host keys on new boxes

- claude plugin provisioning from settings.json

- multi-lens review of plugin provisioning spec

- revise plugin provisioning after lens review

- revise plugin provisioning after round 2 review

- replace settings guard with git status check

- close round 4 review gaps in plugin provisioning spec

- approve claude plugin provisioning spec

- record registration and cwd-scope measurements

- add fourth plugin list copy and third caller

- claude plugin provisioning plan

- provision GNU parallel on Linux

- mark claude plugin provisioning Done

- add Anthropic weekly features digest 2026-09-21

- add Claude Code weekly features digest 2026-09-21

- move the JOBS measurements out of CLAUDE.md into ADR-0035

- record CLAUDE.md/source comment duplication

- four-class re-sort of dotfiles CLAUDE.md

- Step 8 multi-lens review, three findings

- address round-1 lens findings

- address external review, three findings

- restore deleted review record, fix cross-references

- void round-2 review, fix two transferable findings

- round-2 lens findings, gate mechanism rewritten

- replace estimated headroom with a measurement

- separate the ratio from the residual, disclose scope

- third probe tests the context model out of sample

- four repos measured, the fitted model is misspecified

- retire the bytes-to-tokens model, probe instead

- widen scope to the whole CLAUDE.md

- review the approved parent spec, adopt five findings

- four-class re-sort of CLAUDE.md, 13 tasks

- escalate task 13 off haiku on measured headroom

- record three run_update piped-section findings

- sync CLAUDE.md and the plan index after #293

- relocate narratives to ai-config knowledge (#294)

- close out CLAUDE.md relocation

- add Anthropic weekly features digest 2026-09-28

- add Claude Code weekly features digest 2026-09-28

- record rust section's rc-2 WARN mapping

- backlog update_rust cwd-sensitive toolchain probe

- triage 145 rows by priority and type

- requirements-runtime-ci.txt has no consumer today

- correct which tests still reach the unseamed albert write

- add macOS test gate design

- revise macOS test gate after round-1 review

- record round-1 multi-lens review for macOS test gate

- gate macOS job from first commit, record round-2 review

- record operator dispositions for macOS test gate

- add macOS test gate implementation plan

- state needrestart's real tty condition and cite dotfiles#305 in the backlog

- mark the macOS test gate plan done

- list the CI jobs ci.yml actually runs

- add direct-to-master default-deny guard design

- revise master guard after round-1 review

- P1 row for commits authored as Test on workstation

- revise master guard after round-2 review

- fold round-3 findings into master guard design

- pin the docs-inert premise with a test, record dispositions

- master guard default-deny implementation plan

- master guard plan in progress

- master guard default-deny done

- P3 row for pre-push refusal wording

- describe default-deny pre-push and six CI gates

- shared test helper strips the git env

- scope and pin azure-cli and albert apt keys

- record multi-lens review for scoped apt keys

- address multi-lens round 1 for scoped apt keys

- move azure-cli to linuxbrew; address review round 2

- run albert legacy cleanup outside HAS_SNAP

- keep albert legacy cleanup inside HAS_SNAP

- scope albert check to workstation; backlog claude profile

- revert claude-profile backlog row and albert check scope

- address scoped review round 3 for apt keys

- build keyring in temp and install on success

- R8 removes albert keyring on key mismatch

- approve scoped apt keys spec

- scoped apt keys plan; amend N3 for inherited writes

- scoped apt keys done (#309)

- 0039 scoped, pinned apt keys

- P3 rows deferred from #309 review

- apt/dpkg installs answer conffile prompts unattended

- record multi-lens review round 1 for apt conffile spec

- apt conffile spec round-1 revisions

- replace run-scoped .dpkg-dist advisory with a doctor check

- conffile doctor check covers ucf-dist; guard unreadable root

- scope confmiss repair to guarded calls; widen R2 to gate set

- V2 re-runs the final confmiss flags over both iU and ii states

- approve apt conffile spec

- apt conffile plan; amend V1 to keep grub.ucf-dist

- apt conffile plan done (#310)

- doctor lists kept conffile copies

- drop volian nala bootstrap

- volian removal round-1 revisions and review

- order R9 after R8

- approve volian removal spec

- drop volian nala bootstrap plan

- drop volian plan done (#311)

- ubuntu steps report mid-step failures

- record multi-lens review round 1

- address round-1 review findings

- replace artifact cleanup with stamped installs

- address round-3 review findings

- approve ubuntu mid-step failures spec

- ubuntu step mid-step failures plan

- mark ubuntu mid-step failures plan done (#313)

- record stage-rename-stamp install pattern

- add Anthropic weekly features digest 2026-10-05

- add Claude Code weekly features digest 2026-10-05

- note keg cargo in install_cargo_tools resolution order (#314)

- close brew cask P1 (#315), split link/keg drift to P2

- note edge follows the 0039 rc split since #317

- cite mcp.json call sites by name, not line

- github tokens off curl argv

- record step 8 multi-lens review for github token fix

- revise github token fix per step 8 round 1

- revise github token fix per step 8 round 2

- apply round 3 wording fixes to github token spec

- approve github token off argv spec

- github token off argv implementation plan

- mark github-token-off-argv done

- ADR-0042 credentials reach curl on stdin

- note check-versions rc 2

- bound check-versions curls with --max-time

- rescope check-versions fix after both GitHub checks found broken

- compare homebrew pin to install.sh history, report-only

- fold round-3 risk findings into check-versions spec

- approve check-versions curl spec

- check-versions curl fix implementation plan

- check-versions curl fix done; backlog go/python3

- ADR-0043 executed-installer pins report-only

- fetch_github_latest max-time substring test

- molecule host tuning — inotify limit, PARALLEL_JOBS

- molecule host tuning — Step 8 round 1 review

- molecule host tuning — round 1 revisions

- molecule host tuning — round 2 revisions

- molecule host tuning — round 3 revisions

- molecule host tuning — approved

- molecule host tuning plan; R4/R6 amendments

- molecule host tuning done; backlog #323 findings

- ADR-0044 host kernel limits via sysctl.d

- linuxbrew PATH prefix fakes doctor drift

- inotify follow-ups from #323 review

- inotify follow-ups multi-lens review

- inotify follow-ups option B, round-1 dispositions

- inotify follow-ups round-2 review

- inotify follow-ups round-2 dispositions

- inotify follow-ups round-3 risk fixes

- inotify follow-ups approved

- inotify follow-ups plan

- inotify follow-ups done (#324)

- ADR-0044 note on foreign-line refusal (#324)

- inotify seam, CRLF, live-value dedup

- inotify seam spec approved after review

- inotify seam, non-text, dedup plan

- approval line for inotify seam spec

- inotify seam, non-text, dedup done (#325)

- cheat.sh bounded atomic fetch

- cheat.sh fetch step 8 round 1 findings

- cheat.sh fetch round 1 dispositions addressed

- cheat.sh fetch round 2 dispositions addressed

- cheat.sh fetch round 3 dispositions addressed

- cheat.sh fetch approved after round 4

- cheat.sh bounded atomic fetch plan

- cheat.sh bounded atomic fetch done (#326)

- cite ensure_state_ledger by name, not stale line numbers

- kernel keyring limits on docker hosts

- kernel keyring limits round 1 review fixes

- kernel keys round 2 fixes and probe result

- kernel keys spec approved

- kernel keys limits plan

- kernel keys limits done (#327), backlog rows

- record kernel keys limits in ADR-0044 and README

- check-versions go/python3 from vendor feeds

- record check-versions multi-lens review round 1

- revise check-versions spec after lens round 1

- revise check-versions --update after lens round 2

- apply check-versions lens round 3 fixes

- close pin-ahead and partial-fetch gaps in check-versions

- scope check-versions feed tests, warn on unreleased series

- disambiguate check-versions R6 fetch failure

- approve check-versions go/python3 feeds spec

- check-versions go/python3 feeds plan

- bump python 3.14.8 and ruby 4.0.7

- python/ruby security bump plan

- drop spec and plan for the version-pin bump

- add workflows.bats to check-versions Task 3 scope

- backlog P2 row for bats hang on inherited stdin

- check-versions feeds done (#329), backlog row

- check-versions sources in README; version-neutral drift example

- macOS non-interactive python3 via .zshenv

- macOS python3 round-1 multi-lens review

- python3 spec round-1 dispositions

- python3 spec round-2 test fixture fix

- approve macOS non-interactive python3 spec

- macOS non-interactive python3 plan

- macOS python3 plan done (#330); narrow go/python backlog row

- check-versions misses most pins

- ansible venv interpreter guard

- record venv guard Step 8 review

- revise venv guard per Step 8 review

- record venv guard Step 8 round 2

- approve venv guard after round 2

- ansible venv interpreter guard plan

- venv guard plan done (#332); drop closed rows

- recreate-venv installs interpreter first

- add Anthropic weekly features digest 2026-10-12

- add Claude Code weekly features digest 2026-10-12

- backlog cheat.sh missing-curl message (#333)

- flatpak update section and NVIDIA GL check

- flatpak Step 8 round 1 review

- flatpak spec revision for Step 8 round 1

- flatpak Step 8 round 2 review

- flatpak drops the GL prune, doctor detects stale refs

- flatpak Step 8 round 3 review

- flatpak round 3 risk dispositions, DKMS note

- flatpak doctor remedy is a pastable line

- approve flatpak update spec

- flatpak update implementation plan

- mark flatpak plan done; add flatpak to rc-2 list

- flatpak in README update/doctor rows; GL32 backlog row

- go tarball sha256 verification

- go sha256 multi-lens review round 1

- go sha256 round-1 dispositions and revisions

- go sha256 round-2 fixes and dispositions

- go sha256 unreadable-file rc and shim-only PATH test

- note older sha256 callers keep coarse messages

- approve go tarball sha256 spec

- go tarball sha256 implementation plan

- mark go sha256 plan done; V2 evidence; backlog rows

- note check-versions --update writes go sha256 pins

- release asset sha256 pins

- release asset sha256 round-1 revisions

- narrow release asset pins to PR A scope

- release asset pins round-3 revisions

- release asset pins round-4 fixes, review stopped

- approve release asset pins (PR A)

- release asset sha256 pins (PR A)

- mark release asset pins plan done, add tar.xz backlog row

- HashiCorp apt for packer and vagrant (PR B)

- HashiCorp apt round-1 lens fixes

- HashiCorp apt round-2 lens fixes, P1 key-rotation row

- HashiCorp apt round-3 lens fixes

- HashiCorp apt round-4 lens fixes; key rotation is silent

- HashiCorp apt round-5 lens fixes; rotation check uses apt-get

- HashiCorp apt round-6 lens fixes; never-fetched source removal

- HashiCorp apt round-7 lens fixes; remove .list on any E: line

- HashiCorp apt round-8 lens fixes; single-source refresh

- name the machine the aws flake reproduces on

- HashiCorp apt round-9 fixes; transient apt source

- HashiCorp apt round-10 fixes; glob install, error-on=any

- HashiCorp apt round-11 fixes; source file outside /etc/apt

- HashiCorp apt round-12 fixes; keep the source file

- HashiCorp apt round-13 fixes; warn on a hand-written source

- HashiCorp apt round-14 fixes; live-entry rule for R30

- HashiCorp apt round-15 fixes; wait-first version hint

- HashiCorp apt round-16 fixes; default next action on install failure

- HashiCorp apt round-17 fixes; end of lens review

- HashiCorp apt noble measurements and pinned-digest alternative

- approve HashiCorp apt spec

- HashiCorp apt (PR B) implementation plan

- mark HashiCorp apt plan done; backlog a flaky signal test

- cite install_macos_casks guards by name, not line

- spec apt stale-signer detection in -t update

- record step 8 round 1 review of apt stale-signer spec

- revise apt stale-signer spec after step 8 round 1

- apply step 8 round 2 dispositions to apt stale-signer spec

- approve apt stale-signer spec

- plan apt stale-signer detection

- record V1/V2 results for apt stale-signer spec

- backlog four apt stale-signer review findings

- spec coverage exclusion for single-quoted program bodies

- revise coverage spec to a quote-state lexer after review

- retire coverage single-quote spec; backlog tracer gap

- backlog wrong pkg-config mechanism in ruby comment

- backlog two PR #343 pr-review findings

- mark apt stale-signer plan done

- note single-quoted program bodies count against coverage

- record measured cause of bash-coverage slowdown

- spec parallel bash-coverage run; backlog cargo libssl hazard

- revise parallel coverage spec after round 1 review

- revise parallel coverage spec after round 2 review

- cut filter rewrite from parallel coverage spec after round 3

- backlog parallel shellcheck in make lint as next

- move performance backlog rows to a P1 section

- approve parallel bash-coverage spec

- amend parallel coverage spec with parallel lint and parallel provisioning

- amend R10/R11 after addendum risk review

- plan parallel bash coverage, lint and parallel provisioning

- CLAUDE.md budget, one line per block

- multi-lens review round 1

- close parallel coverage plan and backlog rows after #346

- CLAUDE.md budget revision 3, local hard cap

- record private-repo constraints on deferred test-macos row

- CLAUDE.md budget revision 4, one line per rule, 70k ceiling

- CLAUDE.md budget ceiling 105k from dry run 2

- CLAUDE.md budget ceiling 105k from dry run 2

- approve CLAUDE.md budget

- CLAUDE.md budget plan

- mark CLAUDE.md budget done

- JOBS also drives lint and bash-coverage workers (#348)

- close JOBS comment row, log SIGINT flake output

- README make targets and a stale Makefile line cite

- add Anthropic weekly features digest 2026-10-19

- add Claude Code weekly features digest 2026-10-19

- close linux_ubuntu.bats parallel flake row

- doctor check for dangling brew links and unlinked kegs

- record brew links multi-lens review round 1

- revise brew links spec after review round 1

- revise brew links spec after review round 2

- record brew links spec approval

- doctor brew links implementation plan

- mark doctor brew links plan done

- list the brew links doctor check

- move uv lock refresh automation row to P2 CI

- gh cli keyring no-clobber, seams, run first

- gh cli step exits 0 on partial, ledger records 2

- approve gh cli keyring spec

- gh cli keyring implementation plan

- mark gh cli keyring plan done

- replace stale workflows.sh line cites

- one-line gh seam rule with knowledge pointer

- plugin node repair atomic write and setup call

- plugin node repair round-1 dispositions

- approve plugin node repair spec

- plugin node repair setup implementation plan

- mark plugin node repair setup done

- file -w refusal absence-check gap

- plugin node check hardening

- plugin node check round-1 lens review

- plugin node check round-1 dispositions

- plugin node check round-2 revisions

- plugin node check round-3 apparatus fixes

- approve plugin node check hardening spec

- plugin node check hardening implementation plan

- mark plugin node check hardening done

- close 8 resolved rows after re-audit

- close maintainability re-scope and argv note rows

- CLAUDE.md ceiling ratchet to 85,000 bytes

- move ceiling remedy into checker, round 1 review

- record ceiling ratchet round 2 dispositions

- approve CLAUDE.md ceiling ratchet spec

- CLAUDE.md ceiling ratchet implementation plan

- mark CLAUDE.md ceiling ratchet done

- pre-push wrong-tree refusal design

- pre-push wrong-tree round 1 multi-lens review

- pre-push wrong-tree round 1 dispositions

- pre-push wrong-tree round 2 multi-lens review

- pre-push wrong-tree round 2 dispositions

- pre-push wrong-tree round 3 scoped review

- approve pre-push wrong-tree refusal spec

- pre-push wrong-tree refusal implementation plan

- record pre-push wrong-tree refusal as shipped

- bats stdin hang design

- descope bats stdin to redirect and gpg fix

- bats stdin round 2 scoped review

- bats stdin goal-fit record and wording

- approve bats stdin hang spec

- bats stdin hang implementation plan

- bats stdin non-goal check (inline)

- mark bats stdin plan done, narrow backlog to timeout

- gpg mock unmodelled stdin forms

- retire sync-agent-guidance design

- address step 8 lenses for sync-agent-guidance retirement

- approve sync-agent-guidance retirement, tighten R5

- retire sync-agent-guidance plan + non-goal check

- mark sync-agent-guidance retirement plan done

- record ubuntu 26.04 CI tool versions

- close per-test bats timeout row

- close cheat.sh missing-curl message row

- stop managing MCP configuration

- address step 8 lenses for MCP config removal

- approve MCP config removal, name test and comment

- stop managing MCP config plan + non-goal check

- makefile_lint_scope C collation and CI coreutils probe

- pin locale in uutils collation test and CI probe

- print locale -a and guard command -v in CI probe

- probe /usr/bin sort and comm versions in CI

- approve uutils comm collation spec

- uutils comm collation plan

- record non-goal check, tighten CI gate

- record CI coreutils probe, mark plan done

- record uutils collation rule in CLAUDE.md

- mark MCP plan done, record dangling-link gap

- git-hooks summary row under --dry-run

- clearer dry-run text, unset DRY_RUN, optional V2

- fold git-hooks gap into existing backlog row

- approve git-hooks dry-run summary spec

- git-hooks dry-run summary row

- mark git-hooks dry-run plan done

- record git-repos dry-run OK as closed by decision

- ensure_state_ledger names why a step failed

- head+tail stderr lines, skip init after failed pull

- drop init-skip and redaction after round 2

- approve ensure_state_ledger failure-cause spec

- ensure_state_ledger failure cause

- mark ledger failure-cause plan done

- close rc-2 ternary row, premise false

- link only tracked ai-config items

- add multi-lens review round 1

- address round-1 lens findings

- address round-2 lens findings

- apply scoped round-3 wording fixes

- approve link-tracked-ai-config-items spec

- link only tracked ai-config items

- mark link-tracked-items plan done

- ADR-0050 — ai-config links come from git's tracked list

- point new seam rules at knowledge

- lint non-final bats && assertions

- pre-push dirty-tree refusal design

- pre-push dirty-tree multi-lens review round 1

- pre-push dirty-tree round-1 revisions

- pre-push dirty tree tests pushed commit in clean checkout

- pre-push dirty tree round-3 revisions

- pre-push dirty tree round-4 revisions

- record round-4 disposition and Studio suite run

- approve pre-push dirty-tree design

- pre-push dirty-tree clean checkout

- mark pre-push dirty-tree plan done

- pre-push wrong-tree and dirty-tree behaviour

- add Claude Code weekly features digest 2026-10-26

- add Anthropic weekly features digest 2026-10-26

- cite clone skip tests by name, not line

- cite dotfiles#380 for GIT_DIR lead, not branch

- close run_update rc lead, log stale exit-code comment

- point deep-dive row at the -t update audit

- record audit clusters B and C as fixed

- record audit cluster A as fixed

- record audit cluster E as fixed

- record audit cluster D as fixed

- record audit cluster F as fixed

- record audit cluster G as fixed

- point the bug hunt row at the macOS suspects

- record _apt_pkg_installed accepting iiR

- record the https-only gate's remaining scope

- record the open Linux ruby-install question and gaps

- record the _pwsh_probe_runs timeout comment drift

- close the rustup-init cwd row, premise false

- correct the sync-requirements-ci.sh header (#404)

- add ggshield exit-code triage design

- gate ggshield rc 4 on a single-chunk scan

- block ggshield rc 4, warn only on rc 3

- approve ggshield exit-code triage design

- add ggshield exit-code triage plan

- record test-macos hang and rerun-failed merge block

- record macOS dirty-tree TERM timing flake

- mark ggshield exit-code triage done

- ADR-0052 pre-commit triages the ggshield exit code

- note rerun rule landed in finishing skill

- add test-macos shard design

- record filelock 4.2.1 fix not yet locked

- revise test-macos shard design after round 1

- add lint-scope scanner prefilter design

- revise scanner prefilter after round 1

- approve scanner prefilter design

- add scanner prefilter plan

- add setup floor and stale scanner counts rows

- mark scanner prefilter plan done

- note dotfiles#410 on test-macos stall row

- shard spec round 2, weight by CPU seconds

- fold round-2 lens findings into shard spec

- V1 at 12 min with 3 shards (operator)

- fold round-3 review into shard spec

- approve test-macos shard design

- add test-macos shard plan

- mark test-macos shard done, update CI job list

- mark shared push-content gate PR2 done

- shard traced Linux suite as the test gate

- fold round-1 lens findings into Linux test shard spec

- fold round-2 lens findings into Linux test shard spec

- record accepted lens dispositions

- approve Linux test shard design

- add Linux test shard plan

- mark linux test shard done

- drop shipped test-macos P1 row

- setup floor quick wins

- setup floor round-1 dispositions

- setup floor round-2 dispositions

- setup floor round-3 dispositions

- approve setup floor quick wins

- setup floor quick wins

- mark setup floor quick wins done

- macOS shard weights measured on runner

- record macOS weights lens review

- retire macOS shard weights spec

- record same-SHA runner variance probe

- load_mocks setup trim

- revise setup trim per round-1 lenses

- approve setup trim after round 2

- load_mocks setup trim

- mark load_mocks setup trim done

- add Claude Code weekly features digest 2026-11-02

- run_update flag scoping (setup floor part 2b)

- multi-lens review round 1 for run_update flag scoping

- address round-1 lens findings for flag scoping

- multi-lens review round 2 for flag scoping

- address round-2 lens findings for flag scoping

- approve run_update flag scoping

- run_update flag scoping plan, V6 amendment

- mark run_update flag scoping done

- tidy P1 bats spawn-cost backlog row

- update_summary.sh cat forks (option B)

- fix R3 line wrap in cat-forks spec

- multi-lens review round 1 for cat-forks spec

- address round-1 lens findings for cat-forks spec

- multi-lens review round 2 for cat-forks spec

- address round-2 lens findings for cat-forks spec

- approve update_summary cat-forks spec

- update_summary cat-forks plan

- close P1 bats spawn-cost row; cat-forks done

- close detect_env inheritance sweep row

- filelock 4 upgrade

- multi-lens review round 1 for filelock spec

- address round-1 lens findings for filelock spec

- multi-lens review round 2 for filelock spec

- address round-2 lens findings for filelock spec

- approve filelock 4 upgrade spec

- filelock 4.2.1 upgrade plan

- filelock done; track virtualenv alerts blocked by checkov

- track msgpack 1.2.1 alert in backlog

- drop pre-ADR-0050 .cursor/.claude layout entries

- close downstream ci-audit re-copy row

- track missing install test for consumed CI renderings

- record dedicated CI venv option on rendering-install row

- list check-requirements-install target

- ledger run outcome for partial and failed runs

- record ledger-outcome multi-lens review round 1

- revise ledger-outcome after round 1 dispositions

- descope ledger-outcome to failed runs

- ledger-outcome round 3 — name the two writer-twice tests

- approve ledger-outcome spec

- ledger run outcome PR1 plan

- mark ledger run outcome PR1 done

- drop rows resolved by dotfiles#426

- ledger run outcome PR2 plan

- P2 row for project-scope plugin installs

- mark ledger run outcome PR2 done

- P3 row for GIT_SSH_COMMAND overriding core.sshCommand

- claude plugins at user scope only

- plugin user scope round 1 — prune all, drop strips

- plugin user scope round 2 — prune only updated ids

- plugin user scope round 3 — prune by file freshness

- plugin user scope round 4 — version first, 3.9 parse

- approve plugin user scope spec

- claude plugins at user scope plan

- mark claude plugin user scope done

- README update row and backlog after dotfiles#427

- record V1-V3 evidence for plugin user scope

- cite backlog code by symbol, not stale line

- re-measure git-hooks WARN source in backlog

- backlog rows after dotfiles#429

- cite dotfiles#430 in plug.vim backlog row

- spec doctor WARN for project-only Claude plugins

- record round-1 lens review of plugin scope spec

- revise plugin scope spec after round-1 review

- record round-2 lens review of plugin scope spec

- retire plugin project-scope doctor spec

- drop fixed and obsolete backlog rows

- correct 49 stale backlog rows

- file two backlog rows moved from ai-config

- drop phrase_check compound-paragraph backlog row

- record that Claude Code writes project plugin records

- note the prune already covers gone-path plugin records

- spec npm global pins for Windows and MCP servers

- fold round-1 lens findings into npm pins spec

- rewrite npm pins rollout around per-machine re-registration

- approve npm global pins spec

- plan npm global pins

- mark npm global pins plan done

- backlog brew-drift blind to half-installed casks

- weekly uv.lock refresh PR design

- revise uv.lock refresh after round-1 lens review

- revise uv.lock refresh after round-2 lens review

- simplify uv.lock refresh after round-3 review

- approve uv.lock refresh with round-4 fixes

- weekly uv.lock refresh implementation plan

- record uv.lock refresh CI probe result (PASS)

- mark the uv.lock refresh plan done

- note the weekly uv.lock refresh in README and its PR close

- record V1 and V2 for the uv.lock refresh

- note the ruff automerge exclusion in CLAUDE.md

- add Claude Code weekly features digest 2026-11-09

- add Anthropic weekly features digest 2026-11-09

- add uv.lock refresh 14-day cooldown design

- record Step 8 review of the cooldown design

- address Step 8 findings on the cooldown design

- address Step 8 round 2 on the cooldown design

- draft round-3 guard against a misreading lock parser

- approve uv.lock refresh cooldown design

- add uv.lock refresh cooldown plan and amend N4

- mark the uv.lock refresh cooldown plan done

- record V2 evidence for the lock refresh cooldown

- draft NVIDIA driver state check

- revise NVIDIA check after round-1 review

- revise NVIDIA check after round-2 review

- revise NVIDIA check after round-3 review

- approve NVIDIA driver state check

- add NVIDIA driver state check plan

- mark the NVIDIA driver state check plan done

- note NVIDIA mismatch reporting, drop shipped row

- re-measure macOS flake rows after sharding

- auto-merge draft hold and policy-refusal retry

- record auto-merge spec multi-lens review

- revise auto-merge spec after lens round 1

- record auto-merge spec lens round 2

- revise auto-merge spec after lens round 2

- record auto-merge risk round 3

- approve auto-merge draft-skip and retry spec

- add auto-merge draft-skip and retry plan

- mark the auto-merge retry plan done

- describe the auto-merge draft skip and retry

- backlog the auto-merge V1/V3 watch and stale p90 note

- close the flatpak GL32 backlog row, premise not observed

- close the install-then-disable backlog row, manual-only path

- plugin prune removes records whose project directory is gone

- record Step 8 round 1 review of the plugin prune gone-path spec

- address round 1 review of the plugin prune gone-path spec

- record round 2 review, extend fixture rule to the bats prune tests

- approve the plugin prune gone-path spec

- plugin prune gone-path implementation plan

- use the list-item approval line spec_contract reads

- mark the plugin prune gone-path plan done

- record the auto-merge V1 ready-half result

- record the auto-merge V1 draft-half result

- remove the wall-clock bound from the pre-push signal cases

- record round 1 multi-lens review of the signal-case bound spec

- address round 1 review of the signal-case bound spec

- record round 2 review of the signal-case bound spec

- approve the signal-case bound spec

- pre-push signal-case bound removal plan

- mark the pre-push signal-case bound plan done

- trace all 30 Dependabot alerts to checkov's pins

- Renovate Python security PRs leave renderings stale

- pin uv for requirements renderings and lock check

- revise pinned-uv spec after round-1 lens review

- record round-1 lens dispositions for pinned uv

- revise pinned-uv spec after round-2 lens review

- fold round-3 risk findings into pinned-uv spec

- approve pinned-uv spec

- pinned uv renderings implementation plan

- mark the pinned uv renderings plan done

- document make install-pinned-uv and the pinned uv

- move the crates.io contact out of the update source

- repo session management design

- repo session Multi-Lens Review round 1

- repo session revision 1 after Multi-Lens Review

- repo session revision 2 after round 2

- repo session: Linux hosts plain ssh, work macs via Cloudflare

- repo session: work LAN is 192.168.10/24, drop hostname rule

- repo session: probe host identity, not reachability

- repo session revision 3, drop home-ssh

- repo session revision 4, HostKeyAlias and macOS-only aliases

- repo-session-management external review round 1

- approve repo session management design

- repo session management implementation plan

- mark repo session management done

- ADR-0059 repo sessions, README host-key boundary

- add Anthropic weekly features digest 2026-11-16 (#467)

- add Claude Code weekly features digest 2026-11-16 (#468)

- Warp launch configurations are legacy

- update_signals SIGINT control flaked in CI

- describe .zshenv plugin-dir export in README tree

- bats suite under a sentinel HOME

- sentinel HOME round-1 lens revisions

- sentinel HOME round-2 lens revisions

- sentinel HOME round-3 lens revisions

- sentinel HOME round-4 lens revisions

- sentinel HOME round-5 lens revisions

- sentinel HOME moves to bats suite hooks (round 6)

- sentinel HOME round-7 lens revisions

- sentinel HOME round-8 lens revisions

- sentinel HOME round-9 lens revisions

- sentinel HOME round-10 lens revisions

- 2026-11-21-bats-sentinel-home-design external review round 1

- approve sentinel HOME design

- bats suite under a sentinel HOME

- mark sentinel HOME plan done, drop shipped F16-F20 row

- describe the bats sentinel HOME in README

- doctor checks for installed hooks and ggshield auth

- revise doctor hook checks after Step 8 round 1

- revise doctor hook checks after Step 8 round 2

- doctor hook checks external review round 1

- approve doctor hook and ggshield checks design

- doctor hook and ggshield checks

- mark doctor hook/ggshield plan done, update audit rows

- doctor check for hooks that drift from HEAD

- revise hook drift spec after round-1 lenses

- scope hook drift check to symlinks after round 2

- make hook drift requirements self-contained

- 2026-11-22-doctor-hook-drift-design external review round 1

- approve hook drift spec

- doctor hook drift check

- mark doctor hook drift plan done

- record jscpd version drift across boxes

- doctor jscpd version check

- retire doctor jscpd check after Step 8

- perf_event_paranoid ceiling design

- perf spec notes CLAUDE.md byte ceiling

- perf spec multi-lens review round 1

- perf spec persists exactly 2 after lens round 1

- perf spec round 2 revisions

- 2026-11-25-perf-event-paranoid-ceiling-design external review round 1

- approve perf_event_paranoid ceiling spec

- perf_event_paranoid ceiling plan

- mark perf ceiling done and list it in doctor

- note JSCPD_VER bump needs ai-config (#487)

- add manifest link drift and dir mode race

- add link-helper recurse, PSGallery trust, sudo seam

- list the PowerShell pin table, note Boxstarter drift gap

- close security audit F1 and F3/F4/F7/F12 rows

- describe the push gates and what skipping hooks skips

- extend the real-root-path guard beyond workflows.bats

- digest routines push but never open their PR

- add Claude Code weekly features digest 2026-11-23 (#500)

- add Anthropic weekly features digest 2026-11-23 (#499)

- digest routine replaced; first real run pending

- close the workstation python-build shadowing row

- root-writes scan around the bats suite

- root-writes scan revised after Step 8 round 1

- root-writes scan revised after Step 8 round 2

- root-writes scan revised after the scoped round-3 review

- 2026-11-27-root-writes-scan-design external review round 1

- approve root-writes scan design

- root-writes scan implementation plan

- mark the root-writes scan plan done (dotfiles#504)

- record the dotfiles#504 root-writes follow-ups

- move checkov out of the shared uv lock into Homebrew

- checkov to Homebrew revised after Step 8 round 1

- 2026-11-28-checkov-to-homebrew-design external review round 1

- approve checkov-to-Homebrew design

- checkov to Homebrew implementation plan

- mark the checkov-to-Homebrew plan done (dotfiles#505)

- two follow-ups from dotfiles#505

- install Superlogical Rex on the development machines

- rex Claude integration belongs to ai-config

- rex install revised after Step 8 round 1

- rex install revised after Step 8 round 2 and external round 1

- approve rex install design

- rex install implementation plan

- mark rex install done; backlog gitleaks test gaps and doctor prefix

- note zizmor beside ruff in automerge exclusions

- brew bundle fails on tflint on macOS

- PowerShell tests that run on Windows and check real effects

- PowerShell testing revised after Step 8 round 1

- PowerShell testing revised after Step 8 round 2

- PowerShell testing revised after Step 8 round 3

- move PowerShell rows to their P3 groups

- 2026-11-28-powershell-real-testing-design external review round 1

- approve PowerShell real-testing spec

- PowerShell real testing implementation plan

- PowerShell real testing plan row

- zizmor not on PATH in some sessions

- PowerShell real testing done (dotfiles#509), Backlog follow-ups

- close zizmor PATH row, stale session env

- world-class pass over the PowerShell scripts

- PowerShell world-class pass revised after Step 8 round 1

- PowerShell world-class pass revised after Step 8 round 2

- PowerShell world-class pass revised after Step 8 round 3

- PowerShell world-class pass revised after Step 8 round 4

- 2026-11-29-powershell-worldclass-design external review round 1

- approve PowerShell world-class pass

- amend R12 to enable Microsoft Update for pwsh (V6)

- PowerShell world-class pass PR 1 plan

- PowerShell world-class PR 1 done (dotfiles#510)

- PowerShell layout after world-class PR 1

- PR 2 carry-overs from dotfiles#510

- PowerShell world-class pass PR 2 plan

- move R29 and R30 amendments under Amendments

- PowerShell world-class PR 2 done (dotfiles#514)

- requirements_ci.bats swap control depends on one marker's text

- pinned elan install on the development machines

- elan round-1 lens revisions and review record

- 2026-12-03-elan-pinned-install-design external review round 1

- approve elan pinned install; record Studio measurement

- pinned elan install plan; amend V4

- pinned elan install done (dotfiles#517)

- record pwsh profile startup cost on cruncher

- bootstrap.ps1 ignores a Store-installed pwsh

- PowerShell module updater never prunes; cruncher startup re-measured

- add Anthropic weekly features digest 2026-11-30 (#523)

- add Claude Code weekly features digest 2026-11-30 (#526)

- add Anthropic weekly features digest 2026-12-07 (#525)

- add Claude Code weekly features digest 2026-12-07 (#524)

- add P1 backlog row for post-quantum ssh and cloudflared

- split ssh key rotation into a P2 backlog row

- record blast radius and staged rollout for the PQ ssh row

- raise ssh key rotation to P1 after the classical ECC weakness

- correct the joint-statement date in the key rotation row

- record the agreed order for the ssh crypto P1 rows

- record the fleet OS inventory in the PQ ssh row

- record appliance ssh constraints in the PQ ssh row

- record TrueNAS SCALE and clustered Proxmox 9 in the PQ ssh row

- record pfSense version in the PQ ssh row

- cite 5_general.zsh constructs by name, not line number

- post-quantum ssh and EC key rotation, dotfiles side

- known_hosts_fleet order, ownership and IP keys

- fold Step 8 round 1 into the PQ ssh spec

- record work Macs on macOS 27.2.1

- fold Step 8 round 2 into the PQ ssh spec

- fold Step 8 round 3 into the PQ ssh spec

- fold Step 8 round 4 into the PQ ssh spec

- 2026-12-11-pq-ssh-dotfiles-design external review round 1

- 2026-12-11-pq-ssh-dotfiles-design external review round 2

- approve the PQ ssh spec with operator dispositions

- PQ ssh PR1 audit plan and N5 amendment

- PQ ssh PR2 keys plan

- ADR-0067 for post-quantum ssh, mark PR1 audit plan done

- remove pfSense from the post-quantum ssh scope

- mark PQ ssh PR2 keys plan done

- backlog PR3 sshd kex must keep sntrup761 for ratna

- PQ ssh PR3 authorized_keys and ssh-harden plan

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

- run ver, not true, on cruncher's Windows sshd in V12

- rex dmg verification, diskutil mount and four backlog fixes

- revise rex/backlog spec after Step 8 round 1

- record Step 8 round 2 on rex/backlog spec

- 2026-12-21-rex-dmg-and-backlog-fixes-design external review round 1

- approve rex dmg and backlog fixes spec

- rex dmg and backlog fixes implementation plan

- Rex as the Claude Code session backend

- mark rex-dmg plan done, backlog Windows ssh dir ACL

- revise Rex backend spec after Step 8 round 1

- renumber Rex backend spec V items

- revise Rex backend spec after Step 8 round 2

- tighten Rex backend liveness, add remote action gate

- 2026-12-22-rex-session-backend-design external review round 1

- 2026-12-22-rex-session-backend-design external review round 2

- 2026-12-22-rex-session-backend-design external review round 3

- Rex apt keyring dependency, allowed with the fingerprint pin kept

- rex apt keyring dependency multi-lens review round 1

- reduce rex apt keyring design to the pin plus a held-back check

- cut rex apt keyring design to the pin stanza

- 2026-12-22-rex-apt-keyring-dependency-design external review round 1

- approve 2026-12-22-rex-apt-keyring-dependency-design

- rex apt keyring dependency plan

- mark rex apt keyring plan done

- record rex keyring post-merge verification

- approve rex session backend design

- record rex backend V1 gate, amend R12

- record rex backend V8 gate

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

- close the elevated PATH item

- trim the digest item to what remains

- record Rex resume and restart results

- daily security PR alert, re-render command

- limit the memory of Claude sessions

- name what the memory limit can slow down

- alert daily on waiting security updates

- session-memory-limit external review round 1

- send the security alert on Mondays only

- session-memory-limit external review round 2

- monday-security-alert external review round 1

- session-memory-limit external review round 3

- approve the Monday security alert

- limit the memory of tmux sessions

- Monday security alert

- record the live results of the session memory limit

- mark the Monday security alert done

- a test that clones from GitHub

- file the cloning test under P2

- drop the missing-digest report

- cut 246 rows that are done or hurt nobody

- Renovate can no longer stop or drift unseen

- add Anthropic weekly features digest 2026-12-28 (#614)

- add Claude Code weekly features digest 2026-12-28 (#615)

- note the hold on packer and vagrant (#617)

- correct the doctor and run_update rows

- name both rules the work keys depart from

- record the work servers' ssh audit

- tie the bind-master check to a removal

- list what blocks legacy key removal

- cruncher's key step needs --prune

- cruncher accepts the fleet keys

- ratna holds every fleet key

- shared key removed from GitHub

- Synology boxes have no ssh to check

- cruncher's Windows ssh checked

- VM key settings and root keys done

- shared keys are out of the config

- six logins refuse the shared keys

- home servers refuse the shared keys

- centre servers and images drop old keys



## Features

- add .claude dotfiles management and Claude plugins update

- add sequential thinking MCP server config

- enable context7 plugin in Claude Code settings

- add ccstatusline config to dotfiles and symlink setup

- add install_bats function and BATS_VER constant

- add sourcing guard to setup_env.sh for unit testing

- add Makefile with test targets

- add lint target to Makefile for bash/zsh syntax checking

- add powershell/Makefile with lint and test targets

- extract Set-WindowsOptions with tests

- extract Install-WSL with tests

- extract New-DirectoryStructure with tests; fix -ItemType File to -ItemType Directory

- extract Copy-GitConfig with tests; fix gitconfig copy to check source not destination

- restore -NoProfile for fast pwsh startup with explicit module path fix

- install superpowers, code-simplifier, context7 plugins after claude-code install

- sync Cursor user settings via dotfiles

- add bash 5 + Homebrew prerequisite check to setup_env.sh

- add scripts/bootstrap_mac.sh for fresh Mac prerequisites

- add log_info/log_warn/log_error and safe_link to lib/helpers.sh

- add profile abstraction with HAS_* capability vars

- add install_macos_casks() with HAS_* capability-based brew bundle

- add 25 universal macOS casks to Brewfile

- add Brewfile.gui for HAS_GUI desktop Mac casks

- add Brewfile.devtools for HAS_DEVTOOLS machine casks

- add universal mas app entries to Brewfile

- add Evernote mas entry to Brewfile.gui

- add devtools mas entries to Brewfile.devtools

- move inline brew installs to Brewfiles

- macOS and Linux capability migration (#4)

- share personal repo Claude memories via dotfiles

- add -t doctor mode and --dry-run flag (#9)

- add check-versions to process_args

- add run_check_versions for GitHub-based version drift detection

- dispatch -t check-versions to run_check_versions

- add config/local.sh.example template

- source config/local.sh after lib sources for machine-local overrides

- add granular update flags (--brew-only, --pip-only, --gems-only, --mas-only, --claude-only) (#13)

- enhanced doctor mode with active health checks (#14)

- add linux bootstrap helper for setup prerequisites (#17)

- add ~/.cursor loop symlinks in setup_dotfile_symlinks

- add cursor plugins and skills-cursor to dotfiles for cross-machine sync

- add run_brew_install workflow function

- add run_mas_install workflow function

- add --brew-install and --mas-install flags to setup_env.sh (#18)

- add --update flag to check-versions for interactive pin updates (#20)

- add gitleaks to check-versions tool list (#22)

- add ggshield pre-commit hook and Brewfile entry

- structured update summary with per-section diffs and log history (#24)

- refactor bootstrap scripts with testable functions per ADR 0006 (#25)

- show update details for pip, gems, mas, softwareupdate, claude (#26)

- wire pr-review as mandatory gate in finishing-a-development-branch (#34)

- GitHub MCP server integration (#35)

- add mattpocock/skills/tdd skill (#36)

- add refactor skill with design spec (#38)

- track Linux package updates (apt/snap/dnf/yum) in update summary (#40)

- append reboot-required warning to apt update summary (#41)

- install ggshield on Linux dev workstations (#42)

- dual-mode CI — permanent pre-push hook + PR-only GitHub Actions (#43)

- add claude-code notification hook for tmux + Warp

- update notify.sh to post to ntfy for SSH sessions

- add ntfy auth credentials to notify.sh hook

- add claude-ntfy hook and update settings to use ~/.claude/hooks path

- add 5s delay to ntfy notifications in SSH sessions

- PowerShell coverage gate (>=90% line coverage) (#45)

- bash/BATS coverage gate (kcov per-file floors) (#46)

- Brewfile drift detection in update summary (#56)

- filter Brewfile drift by machine capabilities (#64)

- install and update terraform skill for Claude and Cursor (#70)

- add code-review Claude plugin to setup and update flows (#71)

- mandate code-review plugin after every gh pr create

- register terraform-skill plugin for Claude Code

- manage ~/.warp/settings.toml via dotfiles symlink (#76)

- add Claude Code weekly features digest system (#78)

- add whats-new-anthropic fetch functions with tests

- add extract_new_content with state-file param and tests

- add generate_summary with combined prompt and tests

- add write_output, commit_and_push, send_ntfy with tests

- add main() orchestration with tests

- add /whats-new-anthropic slash command

- expand ansible.md and terraform.md with standards from terraform_ansible repo

- add rust-analyzer-lsp and pyright-lsp to Claude plugin update chain

- install rust-analyzer and pyright for terminal development

- migrate .claude/ and .cursor/ to ai-config repo (#80)

- add tools manifest — oh-my-zsh, p10k, TPM

- add etch manifests for dotfiles symlink migration (Phase 2) (#83)

- replace command.run chmod with file.chmod action

- use tilde path in etch.yaml — shellexpand fix merged

- use skip_if_exists for oh-my-zsh install

- add caveman plugin to Claude update chain

- add firecrawl to Claude plugin update chain

- add skill-creator plugin to Claude update chain

- add frontend-design plugin to Claude update chain

- add security-guidance plugin to Claude update chain

- add codeburn to Brewfile for macOS and Linux

- install and update firecrawl-cli npm package

- add npm global packages section to update summary

- auto-shellcheck on .sh writes, ruff --fix on .py writes

- add ansible-cop-review to Claude plugins update chain

- add PR template and conventional commits hook

- add warp to Claude plugin update chain

- add setup_claude_plugins to ensure plugins install on setup

- install and update cargo-nextest on dev machines

- add mutmut to pip install list

- add hypothesis to pip install list

- pull ai-config on full update run

- AI-native dev environment setup (#85)

- add Renovate dependency updates

- add git-cliff config and make target (#91)

- enable brew-drift check on Linux

- add memory and CPU to right prompt

- add bash coverage measurement via PS4 xtrace tracer

- capture stderr per-section for richer failure output (#119)

- add -t recreate-venv to force-recreate a pyenv virtualenv (#124)

- add terraform-skill to plugin install and update lists

- add mlx to ansible virtualenv pip install

- adopt 10-80-10 execution cycle (ai-config ADR-0009/0010) (#128)

- cosmic-ray in ansible venv; fix CoP plugin rename (#129)

- Ubuntu 26.04 Resolute Raccoon detection and package files (#143)

- track and symlink .gitignore_global via dotfiles

- ARM64 support + version bumps (PR4) (#146)

- add ruff, pytest, mypy, data science stack

- add OpenTofu install for macOS and Ubuntu (#161)

- replace curl|bash installs with brew/apt/SHA-pin (#162)

- dotfiles adds powershell.md language standard

- add cargo-cyclonedx and cyclonedx-python (#165)

- add advisory skill scan after claude plugin update

- state-ledger CMDB integration (T5/T6/T7) (#166)

- wire state-ledger writes into dotfiles update (#167)

- wire state-ledger into setup/developer/recreate_venv runs (#168)

- add recreate-ruby entry point to setup_env.sh (#172)

- auto clone/pull state-ledger on setup/update runs (#176)

- implement sync-agent-guidance / check-agent-guidance targets (#178)

- replace rsync-only sync_git_repos.sh with git-native + legacy split (#182)

- scripts/ world-class pass — -h/--help sweep, modernize, delete dead coverage tool (#185)

- add -h/--help to run-bash-coverage.sh and .osx.sh (#186)

- add codex cask to Brewfile (#188)

- auto-install git hooks across personal repos (#189)

- pin npm global packages, add jscpd (#192)

- detect global/system core.hooksPath pins (#194)

- provision bats on macOS and point zsh -n at the zsh files (#208)

- resolve macOS make to GNU 4.x and close the version-skew class (#214)

- derive the shell lint scope from first-line shebang (#219)

- install uv on macOS and Linux (#225)

- declare the venv package set once, install it from a lock (#226)

- render requirements-runtime-ci.txt alongside the test-lint one (#232)

- ci-test and ci-mutation renderings, scoped by purpose (#235)

- resize the CI slices, add ci-audit, gate the lock (#236)

- enable npm and pinDigests, document the pip_requirements trap (#237)

- weekly LaunchAgent that summons Renovate triage (#244)

- verify awscli download signatures before sudo (#252)

- add claude to the identity table

- refuse a direct push to master carrying executable files (#263)

- GNU coreutils precedence on Ubuntu 26.04 (#279)

- provision Claude plugins from ai-config settings.json (#290)

- run bats in parallel under a validated JOBS knob (#291)

- whitespace-normalised phrase manifest checker

- four-class re-sort with a manifest checker (#293)

- default-deny direct-to-master guard (#307)

- persist inotify instance limit for molecule hosts (#323)

- persist kernel keys floors on docker hosts (#327)

- Homebrew python3 for non-interactive macOS zsh and launchd (#330)

- flatpak section and NVIDIA GL doctor check (#335)

- verify tarball sha256 before install (#337)

- verify kind and yq downloads against sha256 pins (#338)

- keepalive and jump aliases for the home tunnel (#339)

- packer and vagrant from HashiCorp apt; drop consul, vault, nomad (#340)

- warn on stale apt signers in -t update (#343)

- one line per rule and a 105k byte ceiling (#347)

- add pytest-xdist to the ci-test group (#349)

- hold Python interpreter updates out of automerge (#354)

- raise /tmp inode ceiling via tmp.mount drop-in (#357)

- report dangling brew links and unlinked kegs (#358)

- lower CLAUDE.md ceiling to 85,000 bytes (#363)

- refuse a push whose tested tree is not the pushed commit (#365)

- load the shared push-content gate (PR2) (#412)

- record failed dotfiles runs with an outcome field (#426)

- user-scope plugin updates and project record prune (#427)

- pin Windows firecrawl-cli and firecrawl/context7 MCP npm globals (#433)

- weekly uv.lock refresh PR from a split-trust workflow (#445)

- hold fresh releases in the weekly lock refresh (#454)

- report NVIDIA driver and CDI refresh state (#455)

- prune plugin records whose project directory is gone (#459)

- pin uv for the requirements renderings and lock check (#463)

- per-repo tmux sessions, boot unit, LAN-aware ssh (#466)

- local working tabs for studio, reception and laptop (#472)

- reorder the Studio's tabs; ansible-local sets ENV (#473)

- load the progress mod via CLAUDE_CODE_PLUGIN_DIRS (#474)

- check installed hooks and ggshield authentication (#479)

- flag symlinked hooks that drift from the default branch (#483)

- warn on .gitguardian config that sets ggshield ignore rules (#484)

- hold perf_event_paranoid at 2 on devtools hosts (#486)

- run the push-time gates through ai-config's stub (#488)

- install SolidCraft on devtools macs (#502)

- install Superlogical Rex on devtools hosts (#506)

- PowerShell tests run on Windows and check real effects (#509)

- world-class pass PR 2: bootstrap, failure reporting, Chocolatey trust (#514)

- add a math-proofs repo session on claude (#515)

- expect the git hook set in math-proofs (#516)

- pinned, verified elan install on dev machines (#517)

- export MATH_PROOFS_WORKER_URL for the workstation Lean worker (#531)

- ssh-crypto-audit for the post-quantum ssh rollout (#532)

- per-machine RSA-4096 keys, registry, keychain and PQ-only kex (#533)

- register per-machine github and fleet keys (#534)

- register ratna github and fleet keys (#535)

- manage green-on-black theme via symlink (#536)

- authorized_keys render and ssh-harden stages (#537)

- fleet_rsa first for bare claude/workstation on Linux (#538)

- fleet_rsa first for every bare fleet hostname (#539)

- track fleet host keys in known_hosts_fleet (#540)

- pin RSA host keys for the fleet hosts (#547)

- cruncher split-port sshd for the PQ rollout (#551)

- per-machine ssh keys on native Windows (#553)

- install pinned gitleaks per version before the hook sweep (#554)

- pin cruncher's RSA-4096 host keys (#556)

- raise soft nofile to the hard limit in .zshenv (#560)

- install gdb on every Ubuntu host (#563)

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

- warn when run records are stuck (#588)

- run workstation's repo session in Rex (#589)

- limit the memory of every tmux session (#594)

- Monday phone alert for security updates (#593)

- own ntfy topic for the weekly checks (#595)

- refuse a real update from an agent's shell (#598)

- run the suite with CI's bare environment (#600)

- accept only the pinned key of each package source (#606)

- cover uv, elan, tflint, npm and more pins (#607)

- trust Microsoft's 2025 key and use its 26.04 packages (#610)

- remove terraform, OpenTofu replaces it (#611)

- add a local Claude session tab on reception (#618)

- pin the work DNS servers' new host keys (#620)

- retire the shared ssh keys (#622)



## Performance

- add -NoProfile to pwsh; merge lint+test into one session

- skip tests for non-shell file changes

- run the traced suite and lint shellcheck in parallel (#346)

- grep-prefilter the make -C partition scan (#410)

- cut bats setup floor quick wins (#415)

- trim load_mocks per-test setup (#416)

- read summary state files without forking cat (#420)



## Refactoring

- extract clone_or_update_dotfiles() and setup_dotfile_symlinks()

- extract setup_credential_directories() and setup_zsh_as_default_shell()

- extract update_system_packages(), update_aws_cli(), update_rust()

- move functions outside IsWindows guard for testability

- replace setup block inline code with function calls; update test count to 22

- split setup_env.sh into lib/*.sh modules

- migrate printf calls to log_info/log_warn/log_error in lib/*.sh

- replace rm -f + ln -s with safe_link in setup_dotfile_symlinks

- replace if/then cask blocks with install_macos_casks call

- remove manual mas install block from setup_env.sh

- replace ansible/pip hostname gates with HAS_DEVTOOLS

- extract workflow functions into lib/workflows.sh (#7)

- split platform-specific install functions into macos.sh and linux.sh (#16)

- split run_setup_or_developer and run_developer_or_ansible into named helpers (#19)

- split global CLAUDE.md into topical standards files

- split lib/linux.sh into linux_shared.sh, linux_ubuntu.sh, linux_rhel.sh (#54)

- deduplicate linux_ubuntu.sh install functions (#69)

- split code-standards.md into per-language standards files

- move linting rules from code-standards.md into per-language files

- remove RHEL, CentOS, and Fedora support (#89)

- drop Ubuntu 18.04/20.04/22.04 support (#90)

- remove Elementary OS support

- remove powerlevel10k support (#99)

- adopt canonical .claude/memory + .claude/retrospectives layout (#131)

- resolve legacy identity vars from one table (#223)

- delete four unwired lib/ units and their 37 tests (#258)

- pin plugin install scope explicitly (#275)

- stop building ruby-install on Linux (#399)

- world-class pass PR 1, lint and restructure with no behaviour change (#510)



## Testing

- add PATH-based mock stubs for brew, apt-get, sudo, which, curl, tar, uname

- add common.bash test helpers with load_mocks and load_setup_env

- add setup_env unit tests for quiet_which, app_dir_exists, process_args, constants

- add install_guards tests for brew helpers and install_bats

- add zshrc.d syntax and platform detection tests

- add mock executables for id, yum, awk, sw_vers, sysctl, pgrep, softwareupdate, wget, dpkg, chsh, apt, add-apt-repository, dnf, installer, unzip, git, mas, snap, nala

- fix sysctl mock absolute path and apt mock variable isolation

- add quick-win tests for ensure_not_root, brew_tap_installed, brew_install_cask, rhel_installed_package

- fix ensure_not_root assertion and clean up install_guards test quality

- tighten install_zsh Ubuntu assertion and document macOS dual-var dependency

- add install_rosetta and check_and_install_nala tests

- clean up check_and_install_nala test PATH manipulation

- fix _make_fake_dotfiles helper and add .config symlink coverage

- add xcode-select and xcodebuild mocks; update sudo mock to log invocations

- extend brew, curl, pgrep mocks with new env vars

- add usage and update_system_packages macOS tests

- add install_homebrew tests for xcode and brew install paths

- add brew_update tests for root check, absent brew, step failure, success

- add kill, tmux, rsync, hostname, sleep mocks for scripts/unit.bats

- add tests/scripts/unit.bats for all 8 scripts in scripts/

- add Install-ChocolateyPackage tests (4 tests)

- add Install-WindowsUpdate tests (3 tests)

- add Enable-RequiredWindowsOptionalFeature tests (2 tests)

- fix cross-platform stat and add cursor mock for CI

- fix macOS Cursor test by creating fake app settings dir

- add workflow behavioral tests for run_setup_user, run_setup_or_developer, run_update (#15)

- add URL-pattern dispatch to curl mock for multi-source scripts

- add error-path tests for whats-new-anthropic main()

- add brewfile helper function tests (#94)

- add run_update optional-tools installed-path tests (#95)

- add run_update claude/npm/pip section tests (#96)

- add install_terraform_skill tests (#97)

- add setup_env.sh -t doctor/-t check-versions bypass tests (#98)

- cover preamble bash-version and brew error paths (#100)

- cover update_rust branches and clone_personal_repos (#101)

- cover setup_dotfile_symlinks and credential dirs (#102)

- cover run_update single-flag isolation (#103)

- cover setup_claude_plugins branches and run_setup_user chain (#104)

- cover npm, tpm/tfenv/zsh-autosuggestions, default case (#105)

- coverage for _check_one_version and run_check_versions (#106)

- raise update_summary.sh coverage from 82% to 97% (#107)

- raise helpers.sh coverage from 83% to ≥90% (#108)

- per-file coverage gaps — helpers.sh and workflows.sh (#109)

- cover xcodebuild-fail, no-brew error paths (#110)

- cover doctor/process_args error paths (#112)

- cover OMZ-installed and Cursor-not-installed paths (#113)

- cover run_update pip block, 718 tests (#114)

- cover _check_one_version and _run_cv_check arg behavior, 720 tests (#115)

- add 3 tests targeting uncovered branches in linux_ubuntu/developer (#117)

- cover 3 behavioral gaps in helpers/linux_ubuntu (#118)

- isolate run_update --claude-only from real HOME (#126)

- tighten rbenv install assertion to match version-specific call

- fix opentofu tests failing when tofu installed on macOS

- add BATS coverage for git hooks, fix pre-push [ ] and bash-tracer.sh eval (#187)

- anchor pyenv install assertion (#260)

- pin claude identity, fail on unknown profile

- pin claude identity, fail on unknown profile

- cover the extraction and key-import failure branches (#300)

- pin #321 timeouts and report-only (#322)

- fix gpg expiry flake; print bats output on failure (#342)

- pin C collation in makefile_lint_scope under uutils (#370)

- assert run_update rc at every site (#379)

- pin GIT_COMMON_DIR strip, drop false inert claim (#381)

- assert all five renderings pairwise distinct (#406)

- scope flagless run_update tests and pin section coverage (#418)

- drop wall-clock bound from signal cases (#461)

- run every bats suite under a sentinel HOME (#476)

- keep workflows e2e tests off real /etc paths (#494)

- run the root-path and refusing-sudo guards across the whole suite (#497)

- signal the worker on evidence, not after a delay (#576)

- allow only known config lines (#591)


