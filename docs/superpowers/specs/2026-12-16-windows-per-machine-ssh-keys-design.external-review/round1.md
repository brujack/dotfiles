Tools: Read, Bash, SubagentHandback

The spec is sound in its main choices, and the round-2 and round-3 fixes hold up. These should stay as they are:

- the `-win` registry name;
- the rule that a missing key with a registered `.pub` means rotate, not regenerate;
- the cipher-name check done in PowerShell, which is the one check that sees a mangled `-N`;
- the R18 skip guard and the rule that a skipped test cannot count as a pass;
- printing the `cp` command instead of writing into the HTTPS checkout.

The premise matches the code at 474b2f84:

- `.ssh/config:20-21` offers `github_rsa`, then `github`.
- `Get-OpenSshAdminKeyLine` (`setup_windows.ps1:434`) reads every `*.fleet.pub`.
- bootstrap's refusal text is at `bootstrap.ps1:375`.
- `.gitconfig_windows` sets no `core.sshCommand`.

The cost is in what the spec left out of the Linux code it says it ports, `lib/ssh_keys.sh`.

### F1.1 On a re-run, an existing key gets only the cipher check, so a wrong `.pub` or registry file is printed, uploaded or kept without a word

- **The defect.** Rule 1 and R21 run only the cipher check on an existing `<purpose>_rsa`. After that:
  - R7 prints the `.pub` file as it stands.
  - R13 uploads `github_rsa.pub` as it stands.
  - When `keys\ssh\<name>.<purpose>.pub` already exists, nothing compares it with the local key.

  The R6 `-y` match runs only in the run that generates the key. `lib/ssh_keys.sh` guards exactly these cases and says why:
  - `_ssh_keys_verify_pub` (lines 182-192, 219-223) checks the key before every upload or hint ("Verify before anything names the .pub").
  - `_ssh_keys_registry_copy` (lines 113-135) builds the registry line from the private key, "never the .pub file, which may be stale or forged". It refuses a registry file that differs, with the rotate hint.
  - `_ssh_keys_repair_pub` handles a `.pub` that does not match its key.

- **How it fails.** The most likely slip is in the R7 step. In WSL on cruncher, the operator runs `cp ~/.ssh/github_rsa.pub keys/ssh/cruncher-win.github.pub` instead of the printed `wslpath` form. WSL has its own `github_rsa.pub`, so the copy succeeds.
  - `cruncher-win.*.pub` now holds the WSL key.
  - Windows sees the registry file exists and stops printing. It never compares the file with its own key.
  - `ssh_key_registry.bats` passes, because it checks strength only, not ownership.
  - Every fleet `authorized_keys` gets the WSL key twice and the Windows key never.
  - V3 fails, and nothing in the spec points to the cause.

  The same gap exists for a `.pub` that the operator or an earlier failed run left out of step with its key: R13 registers the wrong body on GitHub.

- **Measured.** OpenSSH_10.2p1 (Ubuntu), Linux. With `github_rsa` absent and `github_rsa.pub` holding `stale-pub-content`, `ssh-keygen -q -t rsa -b 1024 -N '' -f k/github_rsa` exits 0 and silently replaces the `.pub`. So a generating run also breaks R4's "never overwrites `<purpose>_rsa.pub`" as written.
- **Smallest fix.** Port the Linux rule. On every run, for each existing key, run R6's `-y` derivation (in bootstrap, inside the `Legacy` scriptblock) before anything uses the `.pub`:
  - print and upload the derived `type body`, not the file;
  - when the registry file exists and its first two fields differ from the derived key, fail the purpose with the R5 rotate text;
  - when the derivation fails, fail the purpose.

  Changes:
  - extend R6 and R21 from "after generating" to "every run";
  - add a requirement for the registry comparison;
  - reword R4 to "never overwrites an existing private key", or refuse when the `.pub` exists without its key;
  - add a Pester case: registry file present with a foreign key, purpose fails.

### F1.2 A key that is not `openssh-key-v1` gets no defined result from the cipher check

- **The defect.** R21 reads "its `openssh-key-v1` cipher name". It does not say what happens to a PEM key (`-----BEGIN RSA PRIVATE KEY-----`, possibly with `Proc-Type: 4,ENCRYPTED`), a PuTTY key, or a file with no readable armour. One check now has to cover three cases: "encrypted", "unreadable" and "other format".
- **How it fails.** An operator-placed legacy-format `github_rsa` falls into whichever branch the implementer picks, and nothing fails closed by requirement. Linux already covers this: `lib/ssh_keys.sh:29` handles "ssh-keygen reports a passphrase problem, or a PEM header says ENCRYPTED".
- **Fix.** R21 fails the purpose with a separate message, "`<key>` is not an openssh-key-v1 key", whenever the armour or magic is missing. If the F1.1 fix is adopted, a `-y` failure covers the encrypted PEM case.

### Smaller items

- **F1.3** V3 can fail for reasons the design does not cover. From PowerShell, `ssh` is System32 or Win32-OpenSSH. The only blocks for `claude` that set `User` are `Match host claude exec "uname -s | ..."`, and `uname` does not exist under cmd.exe. This is unmeasured: as I recall, Win32-OpenSSH runs `Match exec` through cmd.exe; check with `ssh -G claude | findstr /b "user hostname"` on cruncher. If that holds, no `User bruce` applies and ssh logs in as the Windows account name, which the spec itself says may not match the profile. Fix: write V3 as `ssh ... bruce@claude true`.
- **F1.4** R7's `cp` from drvfs leaves the `.pub` executable. Measured on Linux with coreutils `cp` and umask 022: a 0777 source gives 0755 (`stat`: `777 src`, `755 dst`). drvfs files read as 0777 by default, so git records 100755, while all 21 existing registry files are 100644. Print `install -m 644 <src> <dst>` instead, and say the command runs from the root of the WSL dotfiles checkout.
- **F1.5** R18 prescribes `-Skip:(-not $IsWindows -and $PSVersionTable.PSEdition -ne 'Desktop')`. The file's existing guard `-Skip:([Environment]::OSVersion.Platform -ne 'Win32NT')` (`bootstrap.Tests.ps1:652, 832, 839, 856`) does the same on both editions and is easier to read. Allow either form.
- **F1.6** The real-binary test covers only bootstrap's `'""'` form. `setup_windows.ps1`'s `''` under `Standard` against Git's msys `ssh-keygen.exe` has never been run. `Invoke-OpenSshTool` proves that form only against Win32-OpenSSH's keygen. The cipher check catches a failure at runtime, so the cost is one failed cruncher run. Adding an `Invoke-SshKeygen` case to the pwsh step of `powershell-windows` is cheap.
- **F1.7** Linux keeps the rule "the registry must hold every key GitHub holds" (`lib/ssh_keys.sh:267-268`). This design breaks it: R13 and bootstrap register `github_rsa` before the registry file exists, and the R7 reminder is the only follow-up. That trade may be right, since bootstrap needs GitHub before WSL exists, but the spec should say it is deliberate.
- **F1.8** A box with `<purpose>_rsa` but no `.pub` is skipped by R7 and R13 without any message. With the F1.1 derivation, print the derived line instead.

There is no earlier `Author response` table: this is the first external round.

Fix F1.1 before the plan. It is the one design gap, and the fix copies a reviewed Linux mechanism rather than inventing one. F1.2 and F1.3 are one-line requirement edits, and the rest can wait for the plan or the first red test. The design is otherwise stable. If F1.1 is fixed by porting `_ssh_keys_verify_pub` and the `_ssh_keys_registry_copy` comparison as written, another round is not worth running.

Recommend: stop
