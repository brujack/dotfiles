# `ssh-crypto-audit --algs`: print the negotiated algorithm names

- **Date:** 2026-12-23
- **Status:** Draft
- **Related:** spec `2026-12-11-pq-ssh-dotfiles-design.md` (R1 amendment of 2026-12-12 backlogged this option), ADR-0103 in ai-config (evidence is the algorithm a real handshake negotiated).

## Problem

`bin/ssh-crypto-audit` prints verdicts, not names. `KEX=PASS` does not say whether a host
negotiated `mlkem768x25519-sha256` or `sntrup761x25519-sha512`, and that decides which hosts
still need an OpenSSH upgrade. A row whose connection did not complete says even less.

Measured 2026-12-23 on `claude`, over its 17-row local target list (one client, one run): ten rows
read `KEX=UNMEASURED HOSTKEY=UNKNOWN`, because this client holds no key for those hosts. The
key exchange had been negotiated, but nothing in the output names it.

`audit_parse` already extracts all four values (`kex`, `hostkey_alg`, `accepted_type`,
`offered_hostkeys`). `audit_eval_target` uses the first two only to compute verdicts, and no
code reads the last two. The names are lost when the run deletes its temporary logs.

## Consumer

The operator reads the output, for two decisions: which hosts need an OpenSSH upgrade
(`kex_alg`), and which hosts already offer a new host key type before it is pinned
(`offered_hostkeys`, for the ML-DSA backlog row). No script reads the rows today. The durable
record is the PR or commit body of the rollout step that cites them.

## Design

A new flag, `--algs`, appends four `key=value` fields to every row, after the server version
and after `via=` when that is present:

```
kex_alg=<name> hostkey_alg=<name> userkey_type=<type> offered_hostkeys=<comma list>
```

- **Default output does not change.** Without the flag, rows are byte-identical to today's.
- **Verdicts and exit codes do not change.** The fields are appended after the four verdict
  columns, which are the only ones `audit_row_flags` reads.
- **`key=value`, not positional.** `via=` is optional, so a positional field would move.
- **`n/a` when not requested.** A field prints a name only when its column is in the target's
  checks after `--check` is applied. `kex_alg` follows `kex`; `hostkey_alg` and
  `offered_hostkeys` follow `hostkey`; `userkey_type` follows `userkey`. A name therefore
  always sits beside its own verdict. A `refused` target prints `n/a` four times.
- **`-` when there is no value.** This covers a route that could not be prepared, a connection
  that negotiated nothing, and a transcript the parser rejected as forged.
- **An incomplete connection still prints its names.** The verdict beside it reads
  `UNMEASURED`, `UNKNOWN` or a failure. This is the case the Problem section measures. Such a
  name is a diagnostic reading, not evidence, and the README says so.
- **`userkey_type`** is the type word ssh prints in its "Server accepts key" line, for example
  `RSA` or `ED25519`. It is not an algorithm name.

In `--tsv` output the four fields are four tab-separated fields. In text output they are
separated by spaces. The server version is free text from the peer and can contain spaces, so
a peer can put a string like `kex_alg=x` in it. The parser drops any version that is not
printable ASCII, tabs included, so the peer cannot forge a field in `--tsv` output. That is
the form for a script to parse, and the README says so.

No parser change is needed: every value is already restricted to a closed character set.

## Alternatives rejected

- **Always print the names.** It breaks the documented 7/8-field row.
- **Keep the ssh logs (`--keep-logs`).** The operator would grep raw `-vvv` transcripts, without
  the parser's forgery checks.
- **Delete `offered_hostkeys` from the parser.** It is the only reading that shows a host
  already offers a key type before the client pins it.

## Testing

`tests/scripts/ssh_crypto_audit.bats`, with the existing ssh stub and fixtures. Assertions pin
exact names, not verdicts, so a field that is always `-` fails. Cases: ML-KEM, sntrup with an
unknown host key, classical, forged (names `-`), routed (`via=` first), route failure,
`refused`, `--check` limits, and the default row without the flag.

## Requirements

- **R1.** `bin/ssh-crypto-audit` accepts `--algs`, and `usage` lists `[--algs]`.
- **R2.** With `--algs`, every row ends with the four fields `kex_alg=`, `hostkey_alg=`, `userkey_type=` and `offered_hostkeys=` in that order, after the server version and after `via=` when present; they are tab-separated with `--tsv` and space-separated without it.
- **R3.** Without `--algs`, every row has the same bytes as before the change, and a test pins one full default row in text form and one in `--tsv` form.
- **R4.** `kex_alg` prints the `kex` value from `audit_parse` when `kex` is a requested column, `hostkey_alg` and `offered_hostkeys` print the values of those names when `hostkey` is requested, and `userkey_type` prints the `accepted_type` value when `userkey` is requested; a field whose column is not requested prints `n/a`, and a `refused` target prints `n/a` in all four.
- **R5.** A requested field with an empty parsed value prints `-`, and so does every requested field of a target whose route could not be prepared.
- **R6.** A requested field prints its parsed name even when the connection did not complete, so a row with `KEX=UNMEASURED HOSTKEY=UNKNOWN` still names the negotiated key exchange.
- **R7.** `--algs` changes no verdict column and no exit code.
- **R8.** The README section "ssh crypto audit" documents `--algs`, the four fields, the meaning of `n/a` and `-`, that a name beside a verdict other than `PASS` or `FAIL` is not evidence, and that a script must parse `--tsv` because the server version is free text.
- **R9.** The backlog row "`ssh-crypto-audit` prints negotiated algorithm names" is removed from `docs/superpowers/README.md`.
- **V1.** Run `bin/ssh-crypto-audit --algs` on `claude` against the real target list: every row that connected names a key exchange, and the verdict columns and exit code equal those of a run without the flag.
- **V2.** Run the suite on macOS bash through CI's `test-macos` job; it passes.
- **N1.** No change to `audit_parse` or to any verdict rule.
- **N2.** No ssh connection beyond those the audit makes today.
- **N3.** No log files kept after the run.
