---
id: 177
slug: publish-a-reusable-haskell-program-resume-pattern-in-haskell-jitsurei
title: "Publish a reusable Haskell Program Resume pattern in haskell-jitsurei"
kind: exec-plan
created_at: 2026-12-27T18:54:23Z
intention: "intention_01mawdgp95ee1ap871peshppwa"
master_plan: "docs/masterplans/31-support-the-program-resume-protocol-for-shikigami-terminal-watches.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-27T18:54:23Z
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:01:27Z
      verdict: "comments"
      note: "The vectors and catalog steps agree with their sources. Exercise the child filter and the actual redirected example in isolation."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:04:01Z
      mode: "update"
      note: "Check child filtering and compare redirected document output with and without a synthetic token."
---

# Publish a reusable Haskell Program Resume pattern in haskell-jitsurei

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Give authors of Haskell terminal applications a way to decide when automatic
reopening is useful and to implement it without depending on Shikigami. A reader
should find the pattern from the CLI overview, run its example in isolation and
verify authenticated reports without using a real terminal credential.


## Progress

- [ ] M1. A standalone Haskell example exercises the decision rules, published vectors and lifecycle without a live Rex session.
- [ ] M2. Both catalog navigation and Mori lead to the pattern and the owning repository's checks pass.


## Surprises & Discoveries


## Decision Log

2026-12-27. Publish one general CLI cookbook with an executable example.
The application decides what is repeatable. The protocol adapter only reports it.
Keep Shikigami as a worked application of the decision rules.


## Outcomes & Retrospective


## Context and Orientation

The change belongs in [mori://shinzui/haskell-jitsurei](mori://shinzui/haskell-jitsurei).
All catalog paths below are relative to that project. Discover it with Mori and
read its `AGENTS.md`. The Open Knowledge Format (OKF) groups Markdown concepts
in [the patterns bundle](mori://shinzui/haskell-jitsurei/okf/patterns).
The same document also has a named reference in `mori.dhall`. Use
[getting started](mori://shinzui/haskell-jitsurei/docs/patterns-getting-started),
[CLI overview](mori://shinzui/haskell-jitsurei/docs/cli-overview),
[terminal width](mori://shinzui/haskell-jitsurei/docs/cli-help-width) and
[review policy](mori://shinzui/haskell-jitsurei/docs/governance-review-policy)
as the navigation, metadata and change-history examples.

The specification is the [Program Resume Protocol, revision 0.6](https://www.superlogical.com/rex/docs/build/program-resume). No governing cross-project ADR for
OSC 7577 surfaced in Mori. In Shikigami, [ADR 72](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) keeps diagnostics offline and
secrets redacted, [ADR 40](../adr/0040-response-options-and-foreground-launches-have-separate-authority.md) assigns interactive sessions to the foreground provider
and [ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md) requires fresh views after a disconnect. These are examples of
application policy. The pattern must work outside this application.


## Plan of Work

### M1. Teach the decision and prove the bytes

Create `patterns/cli/program-resume.md` in `mori://shinzui/haskell-jitsurei`.
Start with a positive example such as reopening a saved read-only document at a
stable identity. Explain the risks of rerunning a submission, replaying a prompt,
starting another scheduled worker or resuming whichever account is current.
Explain that a terminal can skip, reject or repeat a command in a new shell.
Only advertise a foreground interaction whose executable, destination, scope and
working directory can be reconstructed safely. Show how to withhold a report
when credentials or ambiguous environment defaults would be required. Handle
a vendor-owned interactive terminal separately from a restricted subprocess.
Keep help, completions, pipelines, JSON and noninteractive jobs byte-stable.

Include one complete, copyable, POSIX Haskell program in a single `haskell`
fence with imports, Cabal dependencies, a pure encoder, an IO adapter and a
`--self-test` path. Use a simple viewer with a fixed command and separate
arguments. Provide exact instructions for running it. Use established packages
for standard Base64, SHA-256, process identity and time. Look up dependency
sources through Mori first. Verify current package registry releases and
upstream tags before recommending bounds. Avoid introducing a new shared
library. Identify any POSIX-only facilities and avoid promises for other systems.

Describe the operating system command (OSC) as terminal control bytes. Detect
`OSC7577_TOKEN`, requiring 22–64 ASCII alphanumeric, underscore or hyphen
characters and a foreground terminal. No query or Rex executable is needed.
Keep tokens opaque, out of logs, files, shell commands, captured output and
restricted, remote or container child environments. Show explicit child
environment filtering. Explain that same-user processes can know the token.
Do not promise authentication of a process ID or entitlement to execute.

Use positive decimal owner PID and current whole Unix seconds. Encode each
UTF-8 argument separately with standard Base64 and join with commas. Require
a bare non-option executable name or absolute path. Permit empty later arguments.
Reject control characters U+0000–001F and U+007F–009F, malformed text and
relative paths for cwd. Encode optional absolute cwd separately. Use either
`argv` or `clear=1`. Join the body fields with colons and append `:mac=`
plus lowercase hex SHA-256 of that original body, a colon and token. Exclude
framing from the digest. Send one serialized write with ESC, `]7577;`, body
including MAC, ESC and backslash, then flush. Use a conservative 64 arguments
and 2048 total bytes. Distinguish these portability choices from rejection rules.

Show fresh reporting at startup, target change and foreground return, withdrawal
on invalidation or an oversize replacement, and clear on intentional quit.
Explicitly cover SIGHUP, SIGTERM and terminal loss, where clearing would erase
the useful record. Recompute time for each report. Explain why unconditional
cleanup is wrong. If describing optional state files, cover private per-instance
storage, safe missing-file handling, repeat reads, expiry and cleanup on clear.
Keep the example independent of any such store.

With the public example token `dummy-token-replace-me`, PID 74877 and time 1795543200, the
`clear=1` MAC must equal `c30603369f98fef581a4098be889175b0c74f0641e49f8b25f4326cb38f97c93`.
For argv containing only `lazygit` and cwd `/home/user/src/project`, in pid, time, argv, cwd
order with padding, expect `35cb909805c380336efd3689a125acc774a9dec8422a1d21492ebec06ca758e1`.
Self-tests should compare full frame bytes, cover Unicode, empty arguments,
forbidden controls, invalid paths and limits, and drive intentional exit versus
terminal loss through an injected sink. Apply the example's actual child
environment builder to synthetic inputs, including an explicit request for
the token, and assert the reserved name is absent while an unrelated variable
survives. Print only `PASS` on success and fail
with nonzero status on mismatch. Never read a real token in test mode.

Give the ordinary viewer a finite redirected path that prints the document
and exits at end of input. Compare that path separately from the self-test,
which bypasses token lookup. Use the same absolute document argument twice.

### M2. Make the tested example discoverable

In `mori://shinzui/haskell-jitsurei` use `type: Pattern`, current lifecycle,
a concise title and description, accurate creation metadata, RFC 3339 timestamp
and tags including Haskell, CLI, terminal, OSC 7577 and resume. Set `resource`
to `mori://shinzui/haskell-jitsurei/docs/cli-program-resume`. Add the matching
Cookbook DocRef with User audience in `mori.dhall`. Link the concept from
`patterns/cli/overview.md` and `patterns/getting-started.md`. Update timestamps
and the nearest logs (`patterns/cli/log.md` and `patterns/log.md`). Preserve
prior reviews and do not claim a review for authorship or test execution.
Regenerate indexes through OKF. Cross-project references in the pattern must
use exact Mori URIs. If citing the Shikigami initiative, use
`mori://shinzui/shikigami/masterplans/31-support-the-program-resume-protocol-for-shikigami-terminal-watches`.
Label planned behavior accurately until implemented.


## Concrete Steps

From Shikigami, locate the catalog and enter its root. The directory change
applies to every subsequent command.

```bash
mori registry bundles shinzui/haskell-jitsurei
mori registry concepts shinzui/haskell-jitsurei --bundle patterns
cd "$(mori path mori://shinzui/haskell-jitsurei)"
git status --short
okf show patterns cli/help-width
okf show patterns governance/review-policy
```

For M1 use a temporary Cabal script with its dependency header included in the
example. Extract the only Haskell fence, then run outside any application project.

```bash
trial=$(mktemp -d) || exit 1
awk '/^```haskell$/ {copy=1; next} /^```$/ {copy=0} copy' patterns/cli/program-resume.md > "$trial/Viewer.hs"
(
  set -e
  cd "$trial"
  unset OSC7577_TOKEN
  cabal run -v0 ./Viewer.hs -- --self-test
  printf '%s\n' 'example document' > "sample file"
  cabal run -v0 ./Viewer.hs -- "$PWD/sample file" </dev/null > plain
  OSC7577_TOKEN=dummy-token-replace-me cabal run -v0 ./Viewer.hs -- "$PWD/sample file" </dev/null > supported
  cmp plain supported
  cmp plain "sample file"
)
```

At M2 use the owning project's validation sequence.

```bash
okf index patterns --write
mori validate
okf validate patterns --strict --profile okf/patterns.dhall --profile-enforce --log-enforce
scripts/review-status --check
okf show patterns cli/program-resume
git diff --check
```

After validation refresh the local registration from the catalog root, following
its current registration policy. Check the named document and bundle concept.

```bash
mori register --local
mori path mori://shinzui/haskell-jitsurei/docs/cli-program-resume
mori path mori://shinzui/haskell-jitsurei/okf/patterns/concepts/cli/program-resume
```


## Validation and Acceptance

Require a passing self-test with no control bytes, passing catalog checks,
both references resolving to the same file and working navigation from both
entry points. Test a redirected invocation with a dummy token. Its output
must match a run without the token. Compare the example vectors, quit and
loss behavior with `docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md` before initiative sign-off.
If the catalog completes first, record the example evidence for later comparison.


## Idempotence and Recovery

Use a fresh temporary build directory. Review the catalog diff for unrelated
changes before and after index generation. Re-running generation should yield
the same index. Correct metadata or registration at its source and rerun the
checks. Keep the implementation evidence in this plan. Never overwrite other
contributors' work or record a synthetic review.


## Interfaces and Dependencies

No hard dependency. The shared interface is the published protocol and fixed
vectors in `docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md`. The example has no Shikigami dependency.
The catalog owns both canonical references. Keep changes in the owning checkout
separate from Shikigami plan updates and use canonical Mori references for
cross-repository plan trailers.

Revision 2026-12-27. Check the real redirected viewer separately from its
self-test and make child token filtering part of the executable evidence.
