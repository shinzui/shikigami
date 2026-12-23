# 0147. A gate decides by declared checks and asks only when one fails

Date: 2026-12-22

Status: accepted. Adds a step to
[ADR 128](0128-playbooks-are-the-default-extension-mechanism.md). Keeps the authority rule of
[ADR 124](0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md).

## Context

A campaign playbook stopped at an `Approval` in every repository, and at each one the operator
ran the same commands by hand: did the command exit 0, is the tree clean, does the output hold a
known error text, are there failures that were not there before, did the commit touch only the
allowed files. The answers were already in the run's own steps. Asking a person to repeat them
costs attention where nothing is wrong, and an agent placed there to answer in their place would
hold approval authority in order to do arithmetic.

## Decision

A playbook has a `Gate` step. It declares checks, each a label, an earlier step of the same
playbook and an expectation, and it asks the operator only when a check fails (`OnFailure`) or
every time (`Always`).

**The expectations are a closed set:** `ExitZero`, `StdoutEmpty`, `OutputLacks`, `NoNewLines` and
`ChangesWithin`. Their texts are literal. A condition they cannot express is a declared tool of
the campaign whose exit code is the verdict, read with `ExitZero`. The kernel gains no pattern or
arithmetic language.

**A gate fails closed.** A check passes only when it is shown to hold. A missing result, an output
cut at its limit or not valid text, and a change list that could not be established or is too long
to list each fail it. The producers say which they are: a tool result counts its dropped bytes and a
missing capture is a failure, and a coding agent's result says whether its change list was
verified against Git (`changeEvidence`). A result journaled before that field existed counts as
unverified.

**A verdict is a pure function of journaled results.** It is computed again on every replay and has
no step of its own, so the meaning of an expectation never changes once shipped. A different meaning
is a new alternative. A gate that asks uses the same acknowledgement step as `Approval`.

**Authority stays with a person.** Grants are confirmed on a terminal; one answer can cover every
repository of a payload. No operator agent holds approval authority: when the checks pass nothing
is asked, and when one fails a person judges it.

## Alternatives rejected

- *Checks on `Approval`.* A record in a union alternative cannot gain a field without breaking
  every bundle that writes it, and the bundle is a stable surface
  ([ADR 133](0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
- *Regular expressions or a comparison language.* None of the checks that prompted this needed one,
  and it would be permanent.
- *An agent that resolves approvals when the checks pass.* It has nothing left to decide, and it is
  a second holder of the approval token.
- *Journaling the verdict.* It would add a step whose content the journal already determines.

## Consequences

- A gate that passes sends nothing. Its verdicts are in the run's result, each with its label.
- An unreadable result costs a question, never a silent pass. A noisy command that prints more than
  256 KiB on a stream always asks; make it print less.
- `ChangesWithin` reads the step's committed change. A file Git ignores is not part of it.
- Step ids in a bundle with a gate may not contain `.` or `:` or differ only in ways an attempt
  directory name loses, because a gate reads results by key. Bundles without a gate are unaffected.
- A scanner that exits nonzero for known findings needs a wrapper that exits 0 only for a complete
  report. `|| true` would hide a scan that failed.
- A binary without `Gate` cannot decode a journal that holds one, so a run with a gate only moves
  forward to newer binaries.
