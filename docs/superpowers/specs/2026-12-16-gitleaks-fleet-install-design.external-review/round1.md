Tools: Read, Bash, SubagentHandback

The design is sound and should keep its shape. Four things in it are right and should not change. The per-version path keeps old pins pushing through a bump without sudo or `PATH`. The R7 version regex is correct: bash 5.3.9 on Linux and /bin/bash 3.2.57 on the Studio both expand `${V//./\\.}` to `8\.30\.1`. Install and refresh go through `_release_asset_url`/`_release_asset_sha`, which section 7 asks for. And `_resolve_pins` is fixed to loop over every slot instead of adding a gitleaks special case. I checked the premise in code. `_install_pinned_release_binary` (lib/linux_ubuntu.sh:2403) skips on a `--version` regex match, runs `mkdir -p` as the user, and stages then renames the binary. `_resolve_pins` has `for _i in 0 1` at lines 149 and 169 of scripts/refresh-sha256-pins.sh. `_UNAME_M` comes from lib/constants.sh:56. All match the spec. One remaining defect is in the test apparatus and one is in how the stale-checkout warning is reported. Neither changes the design.

### F1.1 The end-to-end test cannot pass using `tests/mocks/curl`

- **Defect.** Design 7's end-to-end case serves a gzip tarball through the shared `tests/mocks/curl`. That mock writes `printf "%s" "${MOCK_CURL_STDOUT}"` to the `-o` target. A shell variable cannot hold NUL bytes, and `$(...)` also strips trailing newlines, so the file it writes is a corrupted tarball.
- **Failure.** `_sha256_check` refuses the file, because its digest differs from the fixture digest in `_GITLEAKS_SHA256`. The test goes red for the apparatus, not for the code under test.
- **Measurement.** bash 5.3.9, Linux x86_64. I tarred a one-file stub, exported it as `MOCK_CURL_STDOUT="$(cat g.tgz)"`, and ran the mock with the installer's argv (`--proto "=https" --proto-redir "=https" -fsSL -o out.tgz https://x`):
  - bash printed `warning: command substitution: ignored null byte in input`.
  - The mock returned rc 0.
  - The digests differed: `bad1bfd8…` for g.tgz and `95fd9a4b…` for out.tgz.
  - `tar -tzf out.tgz` printed `gzip: stdin: header checksum 0x8514 != computed checksum 0xc75c`.
- **Precedent.** The repo already handles this in tests/setup_env/release_binary.bats:104-165 and pinned_elan.bats. Each uses a local curl shim that runs `cp`s the fixture archive to the `-o` target, with a comment saying why.
- **Fix.** In Design 7, replace "served by the `tests/mocks/curl` mock" with "served by a test-local curl shim that copies the fixture tarball to the `-o` target, as release_binary.bats does". The `--proto '=https'` rationale still holds. No requirement changes.

### F1.2 On the update path, the stale-checkout warning ends up under an OK row

- **Defect.** Decision 7 exists because round 2 found that "the first [run] reports OK". The spec's own fix keeps that outcome on the update path:
  - `install_gitleaks` warns, then returns the installer's rc 0.
  - R12 maps only rc 0 versus non-zero.
  - So the `gitleaks` section records OK, and the warning sits in `err_gitleaks` and the scrollback.
- **Failure.** Take a machine behind master at a bump that runs `-t update`. Its summary shows `gitleaks OK` while the new version is not installed. The repo's existing WARN tier is the right signal here (CLAUDE.md: `-t update` maps section rc 2 to WARN and exits 0). The instrument added to fix "reports OK" therefore does not change the signal the operator reads.
- **Fix.**
  1. `install_gitleaks` returns 2 when the stale check fired and the install succeeded.
  2. The update section records rc 2 as WARN.
  3. `run_setup_user` prints its "install failed" warning on rc 1 only. Otherwise R11 would print a false failure for the stale case.
  - This changes R11, R12 and R17, and adds two tests: stale with rc 0 from the installer gives rc 2, and the section shows WARN.
- **Alternative.** If the operator does not want the rc change, drop Decision 7, the `_GITLEAKS_CONSTANTS_FILE` seam and R17 together, and rely on R15's "pull first". As written, the mechanism costs one seam, a parser and three tests, and moves no decision.

### Smaller items

- **F1.3** Design 4 step 3 says the pin comes "from `_release_asset_sha`". That helper prints `<VAR> <value>` (lib/linux_ubuntu.sh:1837-1841). R7 should say "the second field of", so the URL argument is not followed by `GITLEAKS_SHA256_… <hex>` as two words.
- **F1.4** Several existing tests break and need updating in the same PR:
  - release_asset_pins.bats:120 says "six … pins".
  - release_asset_pins.bats:135 says "each of the eight".
  - Gitleaks fixtures in refresh_sha256_pins.bats: `_validate_tool` will now require the two DARWIN lines in every gitleaks fixture constants file, or it fails with "line missing".
  - The plan should list these rather than find them red.
- **F1.5** Nothing measures the darwin-amd64 binary. V2 covers arm64 only. The residual covers a different `--version` string, but nobody has confirmed the x64 tarball's layout or that it runs. Note it as unmeasured until the first Intel or work Mac runs setup.

I deliberately left three things alone:

- Decision 6 is enforced by instruction only, through the R15 message. The operator chose and priced that.
- A run from a non-canonical checkout never gets the stale warning. Round 3 already recorded this.
- I did not re-read the `run_setup_user`/`run_update` call sites: a privacy hook refused Bash greps on lib/workflows.sh. R11 to R13's claims about the sweep's position are taken from the spec and unverified by me.

No previous `Author response` table exists; this spec has no `## External Review` section at this SHA, so there are no accepted / not accepted lines.

F1.1 must be fixed before the plan, because as written the named test cannot pass. F1.2 needs one decision before the plan: make the stale warning a WARN row with rc 2, or delete Decision 7. The other items can be handled in the plan. Both main findings are in test apparatus and status mapping, and neither changes the install mechanism. Rounds 2 and 3 found no design defect either, so another round would cost more than the first red tests.

Recommend: stop
