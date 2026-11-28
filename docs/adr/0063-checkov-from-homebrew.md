# ADR-0063: Install checkov from Homebrew, outside the shared uv lock

**Date:** 2026-11-28
**Status:** Accepted

## Context

`checkov` was declared in the `runtime` group of the one `uv.lock` that builds the `ansible` venv.
Its own pins held that lock in place: checkov 3.4.11, the newest release, declares
`packaging<24.0,>=23.0` and `asteval==1.0.6`. Every `virtualenv` from 21.14.6 needs
`packaging>=26.3`, so 12 `virtualenv` advisories stayed open in the local development set, and no
checkov release clears the constraint. The operator held the move on 2026-11-10 and chose it on
2026-11-28.

The `asteval` and `ecdsa` advisories are a different case. The Homebrew formula vendors the same
versions, so moving checkov does not fix them. It only moves them out of Dependabot's view.

## Decision

Install checkov from Homebrew on the devtools machines (`Brewfile.devtools` on macOS, the formula
list in `_install_ubuntu_brew_packages` on Ubuntu) and delete it from `pyproject.toml` and the lock.

Alternatives rejected:

- **`uv tool install checkov`.** Isolates checkov and could keep a cooldown, but needs a new install
  function, an update section and tests for one tool.
- **A second lock for checkov alone.** Keeps the cooldown and Dependabot's view, at the cost of a
  second lock and sync path. Too heavy for one tool.
- **`override-dependencies = ["packaging>=26.3"]`.** Keeps the cooldown, but forces checkov past its
  own `packaging<24` pin and clears none of the `asteval` or `ecdsa` alerts.
- **The main `Brewfile` with a `[HAS_DEVTOOLS]` tag.** Installs checkov and its Python on the
  non-devtools `mac_mini` hosts, and a failed build there stops `brew bundle` before the GUI and
  devtools bundles.
- **Keep holding.** Leaves the 12 `virtualenv` advisories in the local venv with no upstream release
  in sight.

## Consequences

- **Three advisories remain, now unmonitored.** Inside the formula, `asteval` 1.0.6 carries
  GHSA-9w56-46f6-3qhx (arbitrary process-memory read and write through numpy ctypes, in the default
  configuration) and GHSA-89v8-rhwq-hf77 (CVE-2026-55244, sandbox escape through `BaseException`
  subclasses). `ecdsa` 0.19.2 carries GHSA-wj6h-64fc-37mp (CVE-2024-23342, a Minerva timing attack on
  P-256 signing) and has no upstream fix.
- **The whole vendored tree is unmonitored.** The formula vendors 85 Python packages (its `resource` blocks in homebrew-core `Formula/c/checkov.rb` at 3.4.11) and takes certifi, cffi, numpy, pydantic and rpds-py from linked formulae. Dependabot sees
  none of them, and `brew upgrade` applies no 14-day cooldown (ADR-0057), so a new release of any of
  them lands as soon as homebrew-core ships it.
- **Manual re-check.** Run `pip-audit --path <site-packages>` on the formula's site-packages. Locate
  it with `ls "$(brew --prefix checkov)/libexec/lib"`. Nothing runs this on a schedule; the
  superpowers Backlog carries a row for it.
- **Accepted-risk condition, carried over from the deleted `pyproject.toml` comment.** None of the
  three advisories is reachable while every policy checkov evaluates is the operator's own: each
  needs an attacker-controlled expression or a signing operation, and checkov signs nothing. That is
  a property of how checkov is deployed, not of the packages. The condition expires silently if
  checkov is pointed at a repository that carries third-party custom policies (wiring it into
  terraform_ansible's cloud directories would be one such change). No gate re-reads this record, so
  re-affirm it then rather than inherit it.
- **etch-config transient.** etch-config's `ansible.yaml` recreates the `ansible` venv and
  pip-installs an unpinned `checkov` into it. After an `etch apply`, that copy and its pyenv shim
  precede the Homebrew copy on `PATH`, with `packaging` below 24, until the next `-t update` removes
  them.
- **Architecture of the laptop and work macs is unmeasured.** Homebrew has no Intel-mac bottle for
  checkov, so an Intel devtools mac builds it from source. The Studio is arm64 and bottled.
- **Not covered.** A login non-interactive shell on Linux finds no `checkov` after the move, because
  linuxbrew's `bin` is added only by the interactive `6_path.zsh`.

## Related

- Spec: `docs/superpowers/specs/2026-11-28-checkov-to-homebrew-design.md`
- Plan: `docs/superpowers/plans/2026-11-28-checkov-to-homebrew.md`
- [ADR-0057](0057-uv-lock-refresh-release-cooldown.md)
- Backlog row: Homebrew checkov's vendored dependency tree has no automated advisory check
  (`docs/superpowers/README.md`)
