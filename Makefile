MAKEFLAGS += --no-print-directory
# MAKEFLAGS is an exported environment variable, not a file-local setting --
# it removes print-directory variance at the source rather than repeating
# --no-print-directory at every -C call site, including ones not yet
# written. GNU Make >= 4.0 prints "Entering directory"/"Leaving directory" on
# stdout whenever -C changes directory; 3.81 (still shipped by macOS) does
# not. Any test that measures this must invoke make through
# `env -u MAKEFLAGS`, or it measures this exported variable rather than the
# Makefile (tests/scripts/makefile_lint_scope.bats; ci.md pitfall G).

# JOBS is the parallel worker count for three targets: bats in `make test`,
# shellcheck's xargs workers in `make lint`, and COVERAGE_BATS_JOBS in
# `make bash-coverage`. Validated here in pure make --
# no $(shell), no fork -- and BEFORE every other assignment in this file, so a
# bad value aborts at parse time rather than after four subprocesses have run.
# The three terms are: exactly one word, nothing left once the digits are
# stripped, and no leading zero. $(origin JOBS) is in the message because a
# command-line JOBS reaches a nested make through BOTH MAKEFLAGS and the
# recipe environment, so "where did this value come from" is a real question.
JOBS ?= 24
_JOBS_NONDIGIT := $(subst 0,,$(subst 1,,$(subst 2,,$(subst 3,,$(subst 4,,$(subst 5,,$(subst 6,,$(subst 7,,$(subst 8,,$(subst 9,,$(JOBS)))))))))))
ifneq ($(words $(JOBS))$(_JOBS_NONDIGIT)$(filter 0%,$(JOBS)),1)
$(error JOBS must be a positive integer, got '$(JOBS)' (from $(origin JOBS)))
endif

BATS := $(shell command -v bats 2>/dev/null)
# bats 1.10 (what CI installs) prints a failing test's $output only with
# this flag, so without it a one-off CI flake leaves no record of what the
# test saw (update_signals.bats on PR #340).
BATS_FLAGS := --print-output-on-failure
SHELLCHECK := $(shell command -v shellcheck 2>/dev/null)
PYTHON3 := $(shell command -v python3 2>/dev/null)
# A make variable, not a literal, so a test can name a missing path and reach
# the skip and refusal branches without touching the tracked file.
LIB_TRAP_SCANNER := scripts/check-lib-exit-traps.sh
BATS_AND_SCANNER := scripts/check-bats-and-lists.sh

# Every tool guard below skips rather than fails, so a machine without the tool
# can still commit the change that installs it. CI provides each tool (an
# install step, or the runner image) and sets REQUIRE_TOOLS=1, which turns
# every skip into a failure: there a skip would be a silent pass. Read from the
# environment by the recipe shell. $(1) is what is missing, $(2) what it would
# skip, $(3) where CI gets the tool, so the remedy names a place that exists.
REQUIRE_TOOLS_REFUSE = if [ "$${REQUIRE_TOOLS:-}" = 1 ]; then printf '%s and REQUIRE_TOOLS=1: refusing to skip %s (%s)\n' "$(1)" "$(2)" "$(3)"; exit 1; fi
REQUIRE_TOOLS_FROM_IMAGE = the CI runner image provides it; check the job's runs-on image

# SHELL_FILES is content-derived (every tracked file whose first line is a
# bash/sh shebang), not pathspec-derived: a pathspec cannot express "every
# tracked shell script" (shell.md), which is why the previous
# '*.sh' '*.bash' plus two named hooks left every extensionless mock under
# tests/mocks/ (64 of them) and config/local.sh.example out of scope, with
# the omission invisible in the gate's own output (tdd.md Coverage
# Denominators). The env -u strip for a leaked GIT_DIR (ci.md) now lives
# inside scripts/list-shell-files.sh rather than around this assignment,
# since the script's own git calls are what need it.
SHELL_FILES := $(shell ./scripts/list-shell-files.sh)
# Bats suites are shell too, and were never shellchecked — SHELL_FILES's
# shebang-derived set does not include them (a bats file carries no bash/sh
# shebang). They are linted separately because they need --severity=warning:
# bats' run/@test model emits SC2030 and SC2031 subshell notices structurally
# (over 2200 of them here) which say nothing about correctness, while
# SHELL_FILES runs at the default severity and should stay there.
#
# BATS_FILES is derived from `git ls-files`, not a filesystem walk: a walk
# also matches an untracked parked worktree under .claude/worktrees/ and the
# git-ignored, machine-local config/local.sh — neither should be linted here.
# The env -u prefix strips a GIT_DIR that git exports into this hook's
# environment when a push originates from a worktree (ci.md); without it this
# parse-time assignment can silently resolve against the wrong repository.
BATS_FILES := $(shell env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
                 git ls-files '*.bats')

# zsh -n needs its own file list: none of the globs above name a file zsh
# actually interprets. This is every tracked zsh source — the interactive
# init modules, the theme file, and the two dotfiles that are symlinked live
# into $HOME and sourced by an interactive zsh — derived from git ls-files
# for the same reason SHELL_FILES/BATS_FILES are. config/profiles.sh is
# named explicitly rather than picked up by a glob: it is a bash file (and
# stays in SHELL_FILES), but config/profiles.zsh sources it from
# .zprofile/1_init.zsh on every login and interactive shell, so zsh -n must
# parse it too.
ZSH_FILES := $(shell env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
                 git ls-files '*.zsh' '*.zsh-theme' '.zshrc' '.zprofile' '.zshenv' 'config/profiles.sh')

# Detection asks what the binary IS, not that a binary of that name exists.
# moreutils ships an incompatible `parallel` under the same name (dpkg
# diverts it to /usr/bin/parallel.moreutils on this box), and `command -v`
# is true for it -- so a presence check would send `bats --jobs` at a program
# that does something else with those arguments instead of taking the serial
# path this promises. The guard is required rather than defensive:
# bats-exec-suite calls parallel even when it is absent, so without it
# `bats --jobs` dies with `command not found` rather than declining cleanly.
HAVE_PARALLEL := $(shell parallel --version 2>/dev/null | grep -q '^GNU parallel' && echo yes)

# Files that run alone, after the parallel phase. Empty today: the per-file
# check measured every file clean at --jobs 12, and the one that was not was
# fixed (39704a12) rather than carved out. A name here needs a measurement
# beside it, not a suspicion -- a carve-out is a permanent exemption from the
# gate everything else runs under.
BATS_SERIAL_FILES :=
# A filesystem walk, not `git ls-files`: an untracked .bats file is exactly
# what a TDD red step produces, and a tracked-only list would report it green
# by never running it. This is the same set `bats --recursive tests/` walks.
BATS_ALL_FILES := $(shell find tests -name '*.bats' 2>/dev/null | sort)

# What test-bats runs: the shard list when BATS_FILES_FROM is set, else every
# file. A set-but-missing list yields empty (the wildcard guard also keeps
# `cat` from complaining), which test-bats refuses. GNU Make 3.81 (the macOS
# runner's): no $(file ...), so the list is read with $(shell cat).
# Unexported: bats must not inherit it from the environment. Not BATS_FILES,
# which is the lint list.
unexport BATS_FILES_FROM
ifneq ($(strip $(BATS_FILES_FROM)),)
BATS_RAN_FILES := $(if $(wildcard $(BATS_FILES_FROM)),$(shell cat $(BATS_FILES_FROM)))
else
BATS_RAN_FILES := $(BATS_ALL_FILES)
endif
# Filtered per pass from the ran list; each pass is guarded on its own so a
# list with only serial (or only parallel) files runs just that pass.
BATS_SERIAL_RAN := $(filter $(BATS_SERIAL_FILES),$(BATS_RAN_FILES))
BATS_PARALLEL_RAN := $(filter-out $(BATS_SERIAL_FILES),$(BATS_RAN_FILES))

# Message text only, never the $(error ...) call itself: $(error) fires wherever
# it is expanded, so folding it into a := assignment would abort every make
# invocation (including `make help`) at parse time regardless of target.
# One-shot fix leads; the durable fix (full provisioning re-run) follows.
BATS_MISSING := bats not found. Install: brew install bats-core (macOS) or sudo apt-get install bats (Linux). Durable fix: ./setup_env.sh -t setup_user (full provisioning re-run)

.PHONY: test test-python test-unit lint bash-coverage install-hooks ledger-symlink help changelog validate-plan check-claude-md-budget check-bats-manifest test-bats test-prereqs install-pinned-uv

help:
	@printf "Available targets:\n"
	@printf "  make test              Run all BATS tests\n"
	@printf "  make test-prereqs      Run the non-bats half of make test (lint, lock and requirements drift, python, CLAUDE.md budget)\n"
	@printf "  make test-unit         Run unit tests only\n"
	@printf "  make lint              bash -n + ShellCheck over SHELL_FILES, zsh -n over ZSH_FILES, lib EXIT-trap ratchet, bats joined-check scan\n"
	@printf "  make bash-coverage     Measure bash line coverage via PS4 xtrace tracer\n"
	@printf "  make install-hooks     Install pre-commit and pre-push hooks (run once per checkout)\n"
	@printf "  make sync-requirements-ci  Render the five CI requirements files from uv.lock\n"
	@printf "  make check-requirements-ci Fail if any rendering has drifted from uv.lock\n"
	@printf "  make check-requirements-install Install the consumed renderings on the required Python (network)\n"
	@printf "  make install-pinned-uv Install the pinned uv under ~/.local/share/dotfiles/pinned (no HAS_DEVTOOLS gate)\n"
	@printf "  make help              Show this help\n"

# Byte-for-byte copies from ai-config whose sha256 a test pins, so an info-level finding
# cannot be suppressed inline. Linted at --severity=warning instead, like the bats files.
PINNED_COPY_FILES := tests/helpers/gitleaks-fake tests/helpers/git-fake

# shellcheck is single-threaded, so both passes fan the file list out through
# xargs with 4 files per process and JOBS workers (measured on claude: 27.4s to 3.5s and 28.6s to
# 8.6s). xargs -P exists in GNU and BSD xargs. Any non-zero xargs exit
# (GNU 123-125, BSD 1) fails the pass, so a finding in any chunk is not lost.
lint:
	@if [ -z "$(SHELL_FILES)" ]; then \
	  printf 'lint: derived shell file list is EMPTY — refusing to report a pass having linted nothing.\n' >&2; \
	  printf '      scripts/list-shell-files.sh is missing, broken, or not executable — try:\n' >&2; \
	  printf '      chmod +x scripts/list-shell-files.sh\n' >&2; \
	  exit 1; \
	fi
	@if [ -z "$(ZSH_FILES)" ]; then \
	  printf 'lint: derived zsh file list is EMPTY — refusing to report a pass having linted nothing.\n' >&2; \
	  printf '      (git absent from PATH, or this tree was exported without .git?)\n' >&2; \
	  exit 1; \
	fi
	@failed=0; bash_ok=0; \
	for f in $(SHELL_FILES); do \
	  bash -n "$$f" && bash_ok=$$((bash_ok + 1)) || failed=1; \
	done; \
	if [ "$$failed" -eq 0 ]; then \
	  printf "bash -n OK (%s files)\n" "$$bash_ok"; \
	fi; \
	for f in $(ZSH_FILES); do \
	  zsh  -n "$$f" && printf "zsh   OK  %s\n" "$$f" || { printf "zsh  FAIL %s\n" "$$f"; failed=1; }; \
	done; \
	if [ -n "$(SHELLCHECK)" ]; then \
	  if [ -n "$(SHELL_FILES)" ]; then \
	    printf '%s\n' $(filter-out $(PINNED_COPY_FILES),$(SHELL_FILES)) | xargs -n 4 -P $(JOBS) shellcheck && printf "shellcheck OK\n" || { printf "shellcheck FAIL\n"; failed=1; }; \
	  fi; \
	  if [ -n "$(BATS_FILES)" ]; then \
	    printf '%s\n' $(BATS_FILES) $(filter $(PINNED_COPY_FILES),$(SHELL_FILES)) | xargs -n 4 -P $(JOBS) shellcheck --severity=warning && printf "shellcheck bats OK\n" || { printf "shellcheck bats FAIL\n"; failed=1; }; \
	  fi; \
	elif [ "$${REQUIRE_TOOLS:-}" = 1 ]; then \
	  printf "shellcheck not found and REQUIRE_TOOLS=1: refusing to skip shellcheck (CI installs the pinned shellcheck before lint; check that step)\n"; \
	  failed=1; \
	else \
	  if [ "$${_OVERRIDE_PLATFORM:-$$(uname -s)}" = Darwin ]; then \
	    printf "shellcheck not found, skipping (install: brew install shellcheck)\n"; \
	  else \
	    printf "shellcheck not found, skipping (install: ./setup_env.sh -t developer on Ubuntu (installs the pinned SHELLCHECK_VER))\n"; \
	  fi; \
	fi; \
	if [ -f "$(LIB_TRAP_SCANNER)" ]; then \
	  bash "$(LIB_TRAP_SCANNER)" || failed=1; \
	elif [ "$${REQUIRE_TOOLS:-}" = 1 ]; then \
	  printf "%s missing and REQUIRE_TOOLS=1: refusing to skip the lib exit-trap scan (a tracked file; restore it: git checkout %s)\n" "$(LIB_TRAP_SCANNER)" "$(LIB_TRAP_SCANNER)"; \
	  failed=1; \
	else \
	  printf "%s missing, skipping (restore it: git checkout %s)\n" "$(LIB_TRAP_SCANNER)" "$(LIB_TRAP_SCANNER)"; \
	fi; \
	if [ -f "$(BATS_AND_SCANNER)" ]; then \
	  bash "$(BATS_AND_SCANNER)" $(BATS_FILES) || failed=1; \
	elif [ "$${REQUIRE_TOOLS:-}" = 1 ]; then \
	  printf "%s missing and REQUIRE_TOOLS=1: refusing to skip the bats joined-check scan (a tracked file; restore it: git checkout %s)\n" "$(BATS_AND_SCANNER)" "$(BATS_AND_SCANNER)"; \
	  failed=1; \
	else \
	  printf "%s missing, skipping (restore it: git checkout %s)\n" "$(BATS_AND_SCANNER)" "$(BATS_AND_SCANNER)"; \
	fi; \
	exit $$failed

# The non-bats half of `make test`, separate so one CI shard can run it while
# the others skip it. The literal prerequisites are repeated on the `test:`
# line below on purpose: tests read that line, and make runs each target once.
test-prereqs: lint check-lock check-requirements-ci test-python check-claude-md-budget check-bats-manifest

test: test-prereqs lint check-lock check-requirements-ci test-python check-claude-md-budget check-bats-manifest test-bats

# The bats phase of `make test`, separate so a CI shard can run it on its own
# list. BATS_FILES_FROM names a file of one .bats path per line (a shard);
# unset, the whole find-derived set runs. Read in the ENVIRONMENT by design and
# unexported above: bats must not inherit it. A command-line assignment would
# not reach recipes under unexport, but it rides MAKEFLAGS into every nested
# make, which is why callers set it in the environment instead.
test-bats:
ifndef BATS
	$(error $(BATS_MISSING))
endif
ifeq ($(strip $(BATS_RAN_FILES)),)
# Refuses to report a pass on an empty list, the same way SHELL_FILES and
# BATS_FILES do. bats does exit 1 on no arguments, but its message
# ("Must specify at least one <test>") reads as a usage mistake rather than
# as "the file list derivation returned nothing", which is the actual fault
# -- a missing find, a moved tests/ directory, a shard list that is missing
# or empty. A conditional, not a parse-time $(error): that would abort
# `make help` too.
	@printf "no .bats files to run (BATS_RAN_FILES is empty; BATS_FILES_FROM='%s') -- refusing to report a pass over zero tests\n" "$(BATS_FILES_FROM)" >&2; exit 1
else
ifneq ($(strip $(BATS_PARALLEL_RAN)),)
ifeq ($(HAVE_PARALLEL),yes)
	bats --jobs $(JOBS) $(BATS_FLAGS) $(BATS_PARALLEL_RAN) < /dev/null
else
	@printf "running bats serially: HAVE_PARALLEL is not yes -- GNU parallel absent, or overridden on the command line (install: brew install parallel / sudo apt-get install parallel; force with make test HAVE_PARALLEL=)\n"
# BATS_PARALLEL_RAN, not BATS_RAN_FILES: a carved-out file is run by the
# phase below, so the unfiltered list would run it twice. Both runs pass, so
# no assertion about outcomes would have caught it.
	bats $(BATS_FLAGS) $(BATS_PARALLEL_RAN) < /dev/null
endif
endif
ifneq ($(strip $(BATS_SERIAL_RAN)),)
	bats $(BATS_FLAGS) $(BATS_SERIAL_RAN) < /dev/null
endif
endif

# Python here is the scripts/ and lib/ helpers (scripts/phrase_check.py,
# lib/claude_plugin_prune.py and the rest) that `unittest discover` finds a
# tests/test_*.py for. Each ships with its suite rather than untested: a repo
# gating at 90% coverage does not take unverified code to unblock a gate.
#
# This runs SERIAL, and as a prerequisite of `test` -- so under a serial
# `make test` (what CI and pre-push run; not under -j, which may overlap
# prerequisites) it finishes before the parallel bats phase starts and gets
# none of `--jobs`. With several suites
# here that is worth saying: the figure a `make test` run
# reports for wall-clock is the bats phase, and this phase is invisible in it.
# Parallelising it is backlogged, not done.
test-python:
ifndef PYTHON3
	@$(call REQUIRE_TOOLS_REFUSE,python3 not found,Python tests,$(REQUIRE_TOOLS_FROM_IMAGE)); \
	printf "python3 not found, skipping Python tests (install: brew install python@3 / apt-get install python3)\n"
else
	python3 -m unittest discover -s tests -p 'test_*.py'
endif

# Reads CLAUDE.md only through `git show HEAD:CLAUDE.md`, never the working tree.
check-claude-md-budget:
ifndef PYTHON3
	@$(call REQUIRE_TOOLS_REFUSE,python3 not found,the CLAUDE.md budget check,$(REQUIRE_TOOLS_FROM_IMAGE)); \
	printf "python3 not found, skipping CLAUDE.md budget check (install: brew install python@3 / apt-get install python3)\n"
else
	python3 scripts/claude_md_budget.py HEAD
endif

# The tracked .bats files must equal tests/bats-files.txt. The CI suite gates
# derive their expected set from the walk that builds the shard lists, so a
# deleted test file passes them; this manifest is the independent anchor.
check-bats-manifest:
	bash scripts/check-bats-manifest.sh

# Shard inputs reach run-bash-coverage.sh as arguments only. COVERAGE_TRACE_DIR
# is read from the environment like BATS_FILES_FROM and unexported for the same
# reason; _OVERRIDE_COVERAGE_ROOT is the script's test seam and a stray export
# must never reach a real coverage run. --trace-only and --json are mutually
# exclusive in the script; this target never passes --json.
unexport COVERAGE_TRACE_DIR
unexport _OVERRIDE_COVERAGE_ROOT
COVERAGE_ARGS :=
ifneq ($(strip $(BATS_FILES_FROM)),)
COVERAGE_ARGS += --files '$(BATS_FILES_FROM)'
endif
ifneq ($(strip $(COVERAGE_TRACE_DIR)),)
COVERAGE_ARGS += --trace-only '$(COVERAGE_TRACE_DIR)'
endif

bash-coverage:
ifndef BATS
	$(error $(BATS_MISSING))
endif
ifneq ($(strip $(BATS_FILES_FROM)),)
ifeq ($(strip $(BATS_RAN_FILES)),)
# Same refusal as test-bats: a missing or empty shard list is a fault, not a pass.
	@printf "no .bats files to trace (BATS_RAN_FILES is empty; BATS_FILES_FROM='%s') -- refusing to report a pass over zero tests\n" "$(BATS_FILES_FROM)" >&2; exit 1
endif
endif
# Parse-time conditional so `make -n` shows one arm; env -u keeps an exported
# value from turning a serial run parallel; a non-empty BATS_SERIAL_FILES
# sends the whole run serial.
ifeq ($(HAVE_PARALLEL)|$(strip $(BATS_SERIAL_FILES)),yes|)
	@COVERAGE_BATS_JOBS=$(JOBS) bash scripts/run-bash-coverage.sh $(COVERAGE_ARGS)
else
	@env -u COVERAGE_BATS_JOBS bash scripts/run-bash-coverage.sh $(COVERAGE_ARGS)
endif

ledger-symlink:
	@mkdir -p "${HOME}/.local/bin"
	@if [ ! -L "${HOME}/.local/bin/ledger" ]; then \
		ln -s "${HOME}/.local/share/state-ledger/scripts/ledger.py" "${HOME}/.local/bin/ledger"; \
		chmod +x "${HOME}/.local/share/state-ledger/scripts/ledger.py" 2>/dev/null || true; \
		printf "ledger symlink created\n"; \
	else \
		printf "ledger symlink already exists\n"; \
	fi

install-hooks: ledger-symlink
	ln -sf "$(shell pwd)/scripts/pre-commit-hook.sh" .git/hooks/pre-commit
	ln -sf "$(shell pwd)/scripts/pre-push" .git/hooks/pre-push
	ln -sf "$(shell pwd)/scripts/commit-msg" .git/hooks/commit-msg
	@printf "Pre-commit, pre-push, and commit-msg hooks installed\n"

test-unit:
ifndef BATS
	$(error $(BATS_MISSING))
endif
	bats $(BATS_FLAGS) tests/setup_env/unit.bats tests/setup_env/profiles.bats tests/zshrc.d/unit.bats < /dev/null

changelog:
	git-cliff -o CHANGELOG.md

sync-requirements-ci:
	./scripts/sync-requirements-ci.sh sync

# Installs requirements-ci-{test,audit,mutation}.txt in each consumer's shape
# under the interpreter pyproject.toml requires (ai-config and state-ledger CI
# install them live from master). Not a `test` prerequisite: it needs the
# network and takes a minute; the renderings-install CI job runs it per PR.
# Pick the interpreter with RENDERINGS_INSTALL_PYTHON=<path>.
check-requirements-install:
	@./scripts/check-requirements-install.sh

# Fails closed: the pinned uv (lib/helpers.sh resolve_pinned_uv: PINNED_UV_BIN,
# else ~/.local/share/dotfiles/pinned/uv-<UV_VER>/uv, never PATH) is resolved
# inside the recipe, so an absent, non-executable or wrong-version uv fails
# with or without REQUIRE_TOOLS, and `make lint` never needs uv. Remedy:
# `make install-pinned-uv`. env -u strips a leaked GIT_* (ci-016).
PINNED_UV_RESOLVE = source lib/constants.sh; source lib/helpers.sh; uv="$$(resolve_pinned_uv)" || exit 1
check-requirements-ci:
	@env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE bash -c '$(PINNED_UV_RESOLVE); ./scripts/sync-requirements-ci.sh check'

# check-requirements-ci compares each RENDERING against uv.lock -- it runs
# `uv export --frozen`, which reads the lock, so an unchanged lock renders
# unchanged output. It therefore cannot see a pyproject.toml that the lock no
# longer satisfies: measured 2026-08-22, bumping a manifest constraint and
# leaving uv.lock untouched gives `uv lock --check` rc=1 and the drift gate
# rc=0. Rendering-to-lock and lock-to-manifest are different relationships and
# only one of them had a gate.
#
# This matters ahead of enabling Renovate's pep621 manager: a bump whose
# updateArtifacts step fails produces exactly that state, and without this
# target it would go green through CI and land a manifest the lock cannot
# satisfy. Same fail-closed pinned-uv resolution as above, for the same reason.
check-lock:
	@env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE bash -c '$(PINNED_UV_RESOLVE); "$$uv" lock --check'

# Installs the pinned uv that check-lock and check-requirements-ci require.
# install_uv_pinned dispatches on uname -s itself (no detect_env, so no
# HAS_DEVTOOLS gate); the Linux worker lives in lib/linux_ubuntu.sh, always
# sourced, and the Darwin worker in lib/macos.sh, sourced only on Darwin.
install-pinned-uv:
	@env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE bash -c 'source lib/constants.sh; source lib/helpers.sh; source lib/linux_ubuntu.sh; if [ "$${_OVERRIDE_PLATFORM:-$$(uname -s)}" = Darwin ]; then source lib/macos.sh; fi; install_uv_pinned'

# Introspection: `make print-VARNAME` prints a Makefile variable's resolved
# value, for tests that need to assert against the Makefile's own derivation
# rather than re-deriving it themselves.
print-%:
	@printf '%s\n' "$($*)"

# 10-80-10 cycle (ai-config ADR-0009/0010) — validate a plan file
validate-plan:
ifndef PLAN
	@printf "error: PLAN is required, e.g. make validate-plan PLAN=docs/superpowers/plans/foo.md\n" >&2
	@exit 2
endif
	@python3 ~/.claude/scripts/validate-plan.py "$(PLAN)"
