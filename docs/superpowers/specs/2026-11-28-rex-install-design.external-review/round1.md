Tools: Read, Bash, SubagentHandback

The spec gets the hard parts right, and these should stay as they are. The apt pin premise holds on `claude`: `apt-cache policy rex` (apt 3.2.1) shows Ubuntu's 1.16.1-1 at -1 and every Superlogical build at 1001. apt_preferences(5) confirms that "the first specific-form record matching" sets the priority, so the spec's stanza-order claim is correct. Reusing `_build_pinned_keyring` gives a primary-key fingerprint gate. On macOS the trust anchor (designated requirement plus `spctl`) does not depend on any digest, and the staged-copy-then-rename install fixes the partial-app hole. Install-only-when-absent is the right split with Sparkle. The design itself is sound; the defects are in the failure signals and the tests.

## F1.1 A stale Rex key is reported with a remedy that the next `-t developer` undoes, and the install step never sees it

**Defect.** The spec's "Not handled" section says a re-signed repo "fails `apt update` for this source". It does not fail. On a host that already has the lists, `apt update` exits 0 with W: lines only. Rex then silently stays on its last build.

**Who sees it today.** The repo already has a detector. `-t update`'s `_update_apt_signer_check` (`lib/workflows.sh:877`) would flag `pkgs.superlogical.com`. But `_apt_signer_remedy` (`lib/linux_shared.sh:321`) has no arm for that host. It falls through to "refresh its key by hand". A hand refresh is then overwritten by the vendored `keys/superlogical-rex.asc` on the next `-t developer`. So the only remedy offered is one this change reverts.

**Measured** on `claude`, apt 3.2.1, gpg 2.4.8. I built a local `file:` deb822 repo signed by key A. I ran `apt-get update` with a custom `Dir::*`, `Dir::Etc::sourcelist=<x>.sources` and `Dir::Etc::sourceparts=-`, then switched `Signed-By` to key B:

| Case | Exit code |
| --- | --- |
| right key | 0 |
| wrong key, lists already present | 0 (`W: An error occurred during the signature verification. The repository is not updated and the previous index files will be used.`) |
| same, with `--error-on=any` | 100 |
| wrong key, fresh lists | 100 |

An unreachable `URIs: http://127.0.0.1:9/...` behaves the same way: 0 plain, 100 with `--error-on=any`. That matches the comment at `lib/linux_ubuntu.sh:1441`.

**Smallest fix:**
- Add a `pkgs.superlogical.com` arm to `_apt_signer_remedy`. It should say: refresh `keys/superlogical-rex.asc` and `REX_GPG_FPR`, then re-run `-t developer`.
- In Design 2 step 4, use the hashicorp shape (`lib/linux_ubuntu.sh:1443`): `sudo -H apt-get update --error-on=any -o Dir::Etc::sourcelist=<rex.sources> -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0`. I measured that a `.sources` file is accepted as `sourcelist`.
- This fixes two things at once:
  - A rotated key or an outage becomes a failed `rex` step instead of a silent pass.
  - An unrelated broken source can no longer fail the rex step. With today's plain whole-system `apt update`, both causes give the same signal.
- Correct the "Not handled" sentence.
- Add a requirement for the remedy arm, plus a test that the rex step returns non-zero on an update error.

## F1.2 The macOS tests can pass with `spctl` removed or with the wrong requirement string

**Defect.** R11's only negative case is a `codesign` rejection. Nothing fails if:
- the `spctl` call is dropped;
- the staged re-verify is dropped;
- the `-R=` text is wrong. An "accepting" stub accepts any arguments.

The real requirement string is checked only by V3, on the laptop. Per the operator's own profile, the laptop is rarely used, so that check may never run.

**Concrete failure.** A plan task types `AG92C3PT7` or drops `and identifier ...`, and every bats test stays green. On a real Mac, a wrong team ID rejects every install. A dropped clause weakens the trust anchor silently.

**Smallest fix.** Amend R11:
- The accepting `codesign` stub accepts only when its argv contains the exact R9 requirement. It is called twice: once for the image, once for the staged copy.
- Add a case where `codesign` accepts and the `spctl` stub rejects. It must leave no `Rex.app` and no staging copy.

## F1.3 R8's "stub that fails the test if called" is vacuous as worded

**Defect.** Suppose the early return breaks and the function calls the `curl` stub. The stub's non-zero exit only makes `_install_macos_rex` warn and return 1. The existing `Rex.app` is untouched, so a "no change" assertion still passes.

**Smallest fix.** R8 should require all three:
- rc 0;
- an empty call log;
- an unchanged mtime on `Rex.app`.

## Smaller items

- F1.4: R10 says "always removes ... any staging copy", but a `kill -9` leaves `/Applications/.Rex.app.dotfiles-staging` behind. As I recall, `ditto` merges into an existing destination (unmeasured; I had no macOS host). Then the next run's `codesign --strict` fails, and only the run after that succeeds. Fix: `rm -rf` the staging path before `ditto`.
- F1.5: V2 compares against "the hand-installed" files, but the run overwrites them. Copy `rex.sources` and `preferences.d/rex` aside before the run.
- F1.6: The spec never states what `_install_ubuntu_rex` returns when `apt install` fails (Design 2.4). R7 depends on "its failure". State "returns 1, warning names the step".
- F1.7: Design 5 says rex runs before `brew bundle` "so a later failure cannot skip it". `brew_update` rc 1 and `brew_tap_if_missing` still return before `install_macos_casks` is reached (`lib/macos.sh:226-229`, `lib/workflows.sh:747-750`). That is acceptable, but the sentence overclaims.

What I checked and am not raising:
- the pin-before-source order;
- the keyring byte-identity;
- the `_bats_seam` coverage of Linux paths;
- the `HAS_DEVTOOLS` scope;
- N5 (ai-config ownership);
- the `codesign -R=` attached-argument idiom (as I recall the leading `=` marks inline text; unmeasured, and V3 covers it).

There is no previous `Author response` table, so I have no accepted / not accepted lines.

F1.1 must be fixed before the plan, because it changes the design of step 4 and adds a remedy arm. F1.2 and F1.3 are requirement wording to fix before the plan. The rest can be fixed during the plan. Another round would mostly re-check test wording, so it is not worth running.

Which runbook should the `pkgs.superlogical.com` remedy name, given the key URL sits behind Superlogical's Discord login? Re-exporting from a host's working keyring only works while some host still has a good one.

Recommend: stop
