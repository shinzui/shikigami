---
id: 138
slug: read-pinned-allowlisted-repository-evidence-in-durable-runs
title: "Read pinned, allowlisted repository evidence in durable runs"
kind: exec-plan
created_at: 2026-11-28T19:10:49Z
intention: "intention_01m8hs26tae5888mnfekq7ck80"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-28T19:10:49Z
  reviews:
    - model: "gpt-6.2-astra"
      harness: "codex-cli"
      at: 2026-11-30T12:05:45Z
      verdict: "changes-requested"
      note: "Bind replay to the requested path, keep Git in local-host, preserve declaration syntax, and project refusals without loading blob-bearing steps."
  revisions:
    - model: "gpt-6.2-astra"
      harness: "codex-cli"
      at: 2026-11-30T12:06:27Z
      mode: "update"
      note: "Applied review findings to replay integrity, component boundaries, declaration compatibility, status projection and qualification."
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-30T21:37:17Z
      mode: "implement"
      note: "Implemented the read capability, worker admission, receipt accounting and status projection, and added native restart qualification."
---

# Read pinned, allowlisted repository evidence in durable runs

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A weekly review can start from a native schedule with an empty payload, read the Markdown files its
operator permits, and cite exactly the bytes it saw. Given the run ID, an operator can recover the
repository, one immutable commit, and a digest for each successful read. Advancing the branch during
the review affects the next admission. The same compiled Haskell Flow works when started by HTTP or
a stream event. The consumer chooses the files, including the option to read a committed selection
manifest first.
[IR-24](../improvement-requests/read-pinned-allowlisted-repository-evidence-in-durable-runs.md)


## Progress

- [x] M1 (2026-11-30). The compiled example Flow read the committed UTF-8 text through the SDK
  and journaled the 4-byte result and independently checked SHA-256. The examples suite also
  passed literal-path checks and the journaled request-conflict case.
- [x] M2 (2026-11-30). The common worker path pinned the ref after schedule enqueue and used the
  pin for HTTP and stream jobs. The configured Kikan adapter authorized the exact connection and
  tool coordinates through signed fixture proofs. The legacy Flow declaration retained its
  constructor syntax, journal bytes and digest.
- [x] M3 (2026-11-30). Nine PostgreSQL cases passed for insert-once receipts, exact request replay,
  concurrent budget debit, worker and generation fencing, site ceilings, revocation and refusal
  projection. The worker fixture charged nine bytes before the third read refused under a
  fourteen-byte limit and verified that the run dispatched no report. Separate acquisition and
  invocation counters proved both authority and path refusals.
- [x] M4 (2026-11-30). Fresh worker processes finished the three-file review after interruptions
  immediately following both receipt commits. The branch was absent during recovery. The next
  schedule tick read the advanced commit and a different first-file SHA-256. The operator
  configuration, authenticated HTTP metadata, legacy replay and release gates passed.


## Surprises & Discoveries

- 2026-11-30. The examples pack transitively depends on the worker package through the
  Kikan binding. Cabal cannot link the pack into the worker test suite (FRIC-131).
  The pack tests exercise the teaching Flow through the restricted SDK and real Git.
  The worker process fixture uses the same SDK capability and the configured production
  host with a test Flow owned by the worker suite.

- 2026-11-30. Running all PostgreSQL-backed suites with default concurrency exhausted
  the local fixture's connections (FRIC-132). The final qualification uses one Cabal
  test target at a time and caps Tasty threads and GHC capabilities.


## Decision Log

- 2026-11-28. Pin at the common worker admission that records `run.admitted`. The scheduler, HTTP
  acceptance ledger and stream inbox acknowledge delivery before execution. They need neither a
  checkout nor credentials for repository reads. The worker must have stored the pin before it
  records successful admission, even if the Flow does other work before its first read.
- 2026-11-28. Expose exact-file reads to compiled Flows in this plan. IR-24 makes Skill exposure
  optional. The existing `workspace.read` descriptor also promises grep and glob. Adding it would
  require separately governing enumeration, search results and model tool registration. Keep those
  operations and the product-specific review in their own scopes.
- 2026-11-28. Reuse catalog identity and source validation, with an evidence-only revision selector.
  A moving evidence ref conveys no authority to allocate a mutable workspace at its tip. Use the
  shared 40-hex `RepoRef` for evidence and report an unsupported object format explicitly. Existing
  fixed workspace policies retain their 40- or 64-hex contract.

- 2026-11-30. Evaluate the evidence patch only when the journaled declaration requests a
  policy. The lifecycle replay test checks the complete ordinary-run step set, including
  patch decisions. This keeps the ordinary run on its original sequence.


## Outcomes & Retrospective

Plan 138 shipped optional pinned repository evidence for compiled Flows. The named
worker, stream and addressed HTTP fixtures verified the same admission and accounting
path. The distribution fixture used the actual examples pack and the configured
Kikan authority adapter with local signed proofs. Each successful read returned its
canonical path, byte count and SHA-256. The scheduled fixture verified exactly one
ref resolution for the recovered run and one for the next tick.

The full suites passed on 2026-11-30 with one active Cabal target and two test threads.
Results were 819 core unit, 560 core PostgreSQL, 296 worker, 97 server, 45 distribution,
36 API, 17 examples, 9 migration and 11 migration smoke cases. The PostgreSQL result
included nine repository evidence cases and the suspended pre-change workflow checks.
The worker accepted the guide's YAML through `--check-config`. `just keiro-gate
api-baseline-v1` classified the patch as additive, and `just api-baseline` reported
all 19 surfaces clean after the reviewed pins. Migration isolation, capability and
improvement-request validation passed.

FRIC-131 was accepted. The worker fixture stays below the pack dependency boundary,
and the distribution exercises the compiled teaching Flow. FRIC-132 was accepted
with bounded suite concurrency for native PostgreSQL qualification.



## Context and Orientation

A Git ref is an operator-named pointer such as `refs/heads/main`. A commit identifies a tree of
named objects. A blob contains the raw bytes of a file. Resolving a ref gives a commit once. Reading
that tree by object ID avoids uncommitted files, ignored archives and later branch movement. A
content reference identifies the repository, commit, repository-relative path and digest of those
exact bytes. The local reader documents its digest algorithm. Other evidence providers can use their
existing opaque hashes. [ADR 0008, shared repository
vocabulary](../adr/0008-repository-provenance-is-shared-domain-vocabulary.md) · [ADR 0092,
structured
citations](../adr/0092-review-values-are-checked-and-source-citations-use-structured-coordinates.md)

`shikigami-core/src/Shikigami/Workspace/Catalog.hs` implements CAP-30. Its pure resolver accepts a
canonical project identity, an operator-owned source location and approved fixed object IDs. It
performs no Git IO. Its production configuration in
`shikigami-core/src/Shikigami/Workspace/Settings.hs` also asks for workspace grants and instruction
digests. A read-only deployment needs the catalog's identity/source checks without those
mutable-workspace settings. `shikigami-core/src/Shikigami/Repository.hs` owns `RepoRef` and
`RelativePath`. Its path constructor *normalizes* empty and dot components. The observation reader
in `shikigami-agent/src/Shikigami/Agent/Capability/Workspace.hs` refuses those spellings before
normalization and excludes reserved components. Reuse the observation rules at the raw-path
boundary. Its working-tree filesystem reader is unsuitable for committed evidence.
[CAP-30](../capabilities/repository-catalog-admission.md) ·
[CAP-12](../capabilities/revision-pinned-tool-overlays.md)

The request's reference to a core practice-review module describes an older checkout. Today
`packs/flow-pack-practice-review/bodies/FlowPack/PracticeReview/Evidence.hs` defines a
five-operation `EvidenceReader` covering ref resolution, blobs, diffs, trees and grep.
`packs/flow-pack-practice-review/bodies/FlowPack/PracticeReview/Types.hs` owns `ContentReference`,
including the review-specific project wrapper.
`packs/flow-pack-practice-review/src/FlowPack/PracticeReview.hs` installs a fail-closed runtime.
IR-24 permits an equivalent Flow capability. Implement only the shared file-read primitive, with a
citation that can be converted losslessly to the review representation. Keep practice selection,
reports and the richer reader in the pack. Delivery does not depend on the shared content service
proposed in `mori://shinzui/kikan/okf/improvement-requests/concepts/IR-5`.
[CAP-15](../capabilities/advisory-practice-review.md) · [ADR 0129, kernel and pack
ownership](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)

A Flow is compiled code run inside the durable AgentRun workflow. Its public imports come from
`shikigami-core/src/Shikigami/Flow/Sdk.hs`. The interpreter, which performs IO on its behalf, is
wired at `runFlowDefinition` in `shikigami-core/src/Shikigami/Agent/Workflow.hs`. Keiro re-executes
the body on restart, returning a previously recorded step result whenever its stable step name is
encountered. The step body can run again after an external effect succeeds but before the journal
commits. A receipt is a separately committed result for a particular logical operation that closes
that crash window. [ADR 0013, replay-safe
capabilities](../adr/0013-flow-bodies-reach-the-world-only-through-capabilities.md) · [Workflow
versioning](../workflow-versioning.md)

`shikigami-workers/src/Shikigami/Trigger/Scheduler.hs`,
`shikigami-workers/src/Shikigami/Trigger/Intake.hs` and
`shikigami-server/src/Shikigami/AgentRun/Handler.hs` send ordinary run jobs. The HTTP transaction
commits its receipt and queue send together. All three routes reach `runAdmittedAgent` in the
workflow, where the worker looks up the declaration and scopes its authority to the run.
`shikigami-workers/src/Shikigami/Workers/Command/Worker.hs` constructs the recorded authority and
`shikigami-workers/src/Shikigami/Workers/Config.hs` supplies the workflow dependencies. A configured
authority decides on provider connection and individual tool invocation. Each decision must be
recorded successfully before the external action. [ADR 0048, HTTP
acceptance](../adr/0048-http-run-acceptance-and-queue-send-commit-as-one-fact.md) · [ADR 0036, exact
authorization](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) · [ADR 0123,
kernel authority and action
record](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)

`shikigami-core/src/Shikigami/AgentRun/Status.hs` derives lifecycle and failure from the request,
workflow, recorded job and session. It can identify an agent-owned workflow without an HTTP request
row. The sanctioned-run evidence aggregate has its own lifecycle. Ordinary Flows must also be
inspectable. Store file references and budget facts together under the native workflow ID, exposing
only metadata through the operator-facing read surface. The kernel action record contains bounded
decision coordinates. [ADR 0010, atomic evidence
projection](../adr/0010-run-evidence-lifecycle-and-payloads-have-one-atomic-boundary.md) · [ADR
0133, public surface
compatibility](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)


## Plan of Work

### M1. Read one committed file through the real Flow interface

Introduce checked evidence policy, pin, read-result and refusal types beside
`shikigami-core/src/Shikigami/Repository.hs`. Add a replay-safe reader in a new
`shikigami-core/src/Shikigami/Flow/RepositoryEvidence.hs`. Expose an additive SDK operation for a
caller-supplied, stable read site and requested path. A site identifies one logical read, even if
the same path appears twice. Use pack-prefixed sites, allowing a bounded, deterministic ordinal for
a Flow that reads a manifest and then visits its entries. Validate the site length and uniqueness.
Preserve existing `kernelCapabilityFlow` callers. Document the new reusable primitive in an ADR and
the kernel classification required by ADR 0129. Place the compiled demonstration in the examples
pack and register it for the qualification distribution. The kernel must work with any registered
evidence-reading Flow.

First exercise one full path through the SDK, interpreter, real local Git object database, and a
journaled result with a fixed catalog policy and an explicitly supplied test authority. Use a
disposable repository with a committed UTF-8 file and a different dirty working copy. Validate the
operator's source and anchor Git to that repository's own object database. Use a trusted Git
executable with literal arguments, a cleared configuration/environment and disabled replacements,
external helpers, text conversions and lazy fetching. Resolve only the exact admitted ref or fixed
object. Verify commit object type and full canonical ID. Walk tree components by literal name,
inspecting the Git mode at each component. Read only regular blob entries. Bound metadata output as
well as blob output, check size before loading content and cap actual bytes consumed even on
malformed output. Return typed source failures with sanitized details. The acceptance case must
return the committed text, byte length and `sha256:` plus lowercase SHA-256 over the raw bytes,
including any trailing newline. No model call is needed.

Keep the effect, interpreter and provider port in core. Put the Git subprocess implementation in
the worker-accessible `shikigami-core:local-host` component, for example in
`shikigami-core/local-host/Shikigami/Repository/Evidence/Local.hs`, and inject it at composition.
The package architecture test excludes process libraries from the domain library. Compile the example
body against the restricted Flow SDK and run the real Git fixture in a suite that links the host adapter.
[ADR 0125, host process adapters](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)

### M2. Bind the policy once at worker admission

Add optional worker evidence configuration through `shikigami-core/src/Shikigami/App/Config.hs` and
`shikigami-core/src/Shikigami/App/Config/Load.hs`. Share CAP-30's validated repository identity/source mapping with both fixed workspace
admission and evidence admission. An evidence-only operator file can supply that mapping without a
writable workspace grant, an objective, storage root or daemon. Reject conflicting mappings for the
same identity. An evidence policy owns its immutable identity/digest, canonical repository, exactly
one selector (approved fixed commit or fully qualified literal branch ref), allow and deny rules,
and three positive bounds. Restrict the first ref syntax to full `refs/heads/…` names accepted by
Git's ref-name grammar. Reject aliases, revision expressions and a selector supplied by a run. A ref
resolves against the configured local source as maintained by its operator.

Add `repositoryEvidence : Optional Text` to `Agent.Type` in `schema/Agent.dhall` with
`None Text` in `Agent.default`. Existing declarations construct `Behavior.Flow { name = … }`;
preserve this constructor. In `shikigami-core/src/Shikigami/Agent/Decl.hs` follow the existing
`execution` field's absent-key JSON encoding and legacy decoding. Refuse a present evidence request
on a non-Flow behavior during declaration validation. Operator grants bind the verified run principal, agent
and requested policy. A declaration may request a granted policy by key only. Ignore payload fields,
`RunJob.repository` and the current directory as sources of authority. Resolve only for an eligible
Flow. Prove an empty configuration is a valid boot and an explicit unsatisfied request fails closed.
Preserve historical journal decoding and the original encoding/digest of declarations with the field
absent. Load an unchanged `Behavior.Flow { name = … }` fixture and compare its encoded bytes
and declaration digest with the pre-change values. [ADR 0011, defaulted declaration fields](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md)

In `runAdmittedAgent`, after declaration lookup and run-scoping, require an eligible active
principal before touching the source. Add a declared Keiro patch around the new admission path in
`domain/shikigami/agent-run.keiro`. A patch records the workflow version that a generation runs.
Keep the old branch and its result codecs. Journal a successful pin or a typed refusal before
admitting the Flow to execute. Use the recorded authority for provider connection and `resolve`
before opening the source or resolving its configured selector. Record one admission receipt keyed
by run ID, with the policy digest, repository, commit and admitted limits/rules or immutable
references to them. Keep local paths and credentials off all wire surfaces. Publish `run.admitted`
for the evidence-enabled run only once its pin is durable. Route refusals through the existing
lifecycle machinery so operators can see them even when no Flow body started.

Create the run-pin receipt in an additive migration under `shikigami-migrations/sql-migrations/`.
Update its manifest, lock and `shikigami-migrations/expected-schema.txt`. Use an insert-once receipt
and the workflow instance's fenced ownership. On duplicate work, look up the receipt before touching
Git, verify principal/policy/run identity, and adopt the committed winner. Fence stale writers and
treat differing request coordinates as a conflict. If a process dies before any durable pin was
committed, admission is incomplete and can retry. After the commit, neither retry nor replay may
consult the ref. Test all three job producers feeding this common worker path, including a branch
move while a job is queued and another between admission and its first read. Preserve HTTP's
65,536-byte bound, conflict and idempotency semantics, the schedule's due-minute key and the stream
inbox/offset transaction.

### M3. Enforce each read and record the result exactly once

Wire the worker reader to the run's pin and retained policy. The caller supplies a relative path.
Define rules as literal, case-sensitive POSIX component paths, with a trailing slash denoting a
subtree. Require a nonempty allowlist, default the denylist to empty, and apply deny first.
`reviews/` matches descendants of that directory and excludes `reviews-private/`. Refuse malformed
rules at startup. Validate raw requested spelling before normalization, rejecting absolute paths,
empty or dot segments, traversal, backslashes, NULs and reserved components from the workspace
observation provider. Check membership before probing path existence. Refuse symlinks at any level,
submodules, directories as files, invalid UTF-8 and binary content. Preserve legitimate empty files
as a successful zero-byte read with a digest. Return distinct outcomes for denied, invalid, missing,
symlink, unsupported content, unavailable source or pin, file-count limit, per-file limit and
run-byte limit.

Immediately before each real provider acquisition, check the exact connection action. Before each
real resolve or read, check the exact invocation through the worker's run-scoped recorded
`Authority`. Use `connectProviderAction` and `invokeToolAction` from
`shikigami-core/src/Shikigami/Authority.hs` with a reserved capability ID, an immutable revision
bound to the admitted policy, and distinct `resolve` and `read` tool names. The authority adapter sees capability, revision and
tool. The worker must independently match the repository and commit to the run receipt and check
the exact path against its retained rules on every new call. Exercise two paths under the same
allowed tool decision and show that the denied path never reaches Git. Recheck current grant and policy
validity before new IO. A changed policy or removed grant refuses outstanding reads until the
retained policy is again authorized. Prior journal results remain replayable. Preserve the existing
distinction between policy denial and retryable authority/proof/record failure. Instrument
acquisition and invocation separately so tests can prove neither happened after a denial at its
boundary.

Extend the M2 schema with a receipt table for per-site outcomes and counters on the run pin.
Register the new migration and update the schema fixture. Key outcomes by run, generation and read
site, binding each to its exact request. Account count and total raw bytes across the entire run,
including successive generations, with one success charge per logical read. Fresh sites reading the
same path each count. A replay of one site consumes nothing. Check per-file size and remaining
allowance before buffering, then recheck under a locked run row at commit so concurrent reads cannot
overdraw. Commit the complete successful read receipt, content reference and debit atomically.
Record typed permanent refusals without content or a success charge. Replay a committed outcome
across the gap before its workflow step commits, and refuse a site reused for differing input. Give
configured bounds finite validation ceilings and use overflow-safe byte arithmetic. Bound failed
requests per Flow through the read-site inventory. Size the maximum number of sites and canonical
path length so the metadata projection also has a fixed upper bound. Enforce a run-wide ceiling
on retained site outcomes, including refusals across generations. Once full, use a single terminal
limit outcome on the run row without allocating further sites. Never put partial text into a
successful result.

Journal each permitted bounded file result separately so the Flow can deterministically recover its
original text and reference. Each journaled outcome, including a refusal, carries a digest of the
exact request (pin, site and raw path, encoded as a versioned structured value). Derive the step
name from the site. Compare the digest *after* the step returns, before exposing text to the Flow.
Keiro can satisfy a step from its journal without running the receipt lookup inside the step.
A mismatch terminates the run without disclosing either result. Test both an already-journaled
site and a committed receipt whose step has yet to be journaled by requesting a different path
at that site. Neither case may return the earlier text, read Git again or charge the run.
Keep the retry receipt in protected storage with run retention, and bound the encoded journal result as well as the raw file. Store only allowed contents there. Extend
the existing authenticated `GET /agents/{agentName}/runs/{runId}` response with an optional, bounded
`repositoryEvidence` field for the pin, references, raw byte counts and outcome codes. Omit the
field for ordinary runs. Reuse the existing failure kind with a stable refusal code in
`failure.reason`. Logs, action records and public status omit file bodies, local source paths,
untrusted error text and denied path details. Make permanent budget exhaustion terminal for the run,
including when a Flow would otherwise return a report. Journal the budget refusal and propagate it
out of the interpreter as a terminal behavior failure before `finishSuccessfulRun` can dispatch
outputs or record learning. Test that the rejected run produces no report delivery. Return a typed refusal to the Flow for a
missing or denied file so its own policy can handle the result. Surface disabled authorization and
terminal budget codes on the agent-scoped status response without enlarging its response with file
contents. Test the existing status projector against these failures, including an early admission
refusal. In `gatherRunFacts`, replace the full-generation `loadStepIndex` read with named lookups
for `ingest-job`, `open-session`, `record` and `complete`. Establish agent ownership before fetching
evidence metadata. Read a dedicated admission outcome even when refusal created neither a pin nor a
session. Teach `classifyRun` to use its sanitized code for a completed workflow that returned failure.
Read counters and public receipt fields in one consistent snapshot, without selecting text payloads.
Use explicit JSON omission for absent evidence and cover both old and new response shapes.

### M4. Qualify restart, evidence inspection and compatibility

Extend the M1 compiled example Flow for qualification and add a native test driver using the migrated PostgreSQL fixtures,
real Git, the normal trigger entry points and worker composition. Make the test Flow read three
allowlisted files with distinct sites, pause at an observable boundary after the first receipt, and
emit a summary containing only references. The harness must stop the worker instance it started,
start a fresh worker against the same database and source, and wait for the run's terminal status.
Advance the ref during the pause and make a second checkout-only edit. A subsequent tick gets a
fresh run ID and the newer commit. Exercise the HTTP handler and stream intake with the same policy,
including a duplicate addressed request and redelivered stream event.

Add operator instructions and a runnable example beside the repository capability documentation.
Show how to maintain the trusted local source, set limits, bind a principal, inspect the run by ID,
recompute hashes, and recognize a stale policy or missing object. Update IR-24 and its capability
evidence with the actual command and outcomes when the checks pass. Run the API baseline and
workflow gates, review all changed stable exports/defaults, retain pack label goldens and test a
suspended pre-change generation. Record only sanitized qualification artifacts. No release claim
depends on a live model, an external content service or a consumer-specific review.


## Concrete Steps

From the repository root, enter the development shell. The following are implementation checks. The
repository evidence test groups and their cases are deliverables of this plan.

```bash
nix develop
cabal build shikigami-core shikigami-workers shikigami-server flow-pack-examples
cabal test shikigami-core-test flow-pack-examples-test --test-show-details=direct
cabal test shikigami-core-postgres-test --test-options='-p RepositoryEvidence' --test-show-details=direct
cabal test shikigami-workers-test shikigami-server-test kikan-shikigami-test --test-show-details=direct
```

Register the core receipt and accounting PostgreSQL cases under `RepositoryEvidence` in `shikigami-core/test-postgres/Main.hs`.
Use `shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs` for disposable migrated
databases. Keep pack and cross-role cases in their owning suites. Use
`shikigami-workers/test/Shikigami/SchedulerSpec.hs`,
`shikigami-workers/test/Shikigami/StreamInboxSpec.hs` and
`shikigami-server/test/Shikigami/AgentRun/HandlerSpec.hs` for producer coverage. The filtered run
must report a positive case count for its receipt and budget cases. Require the worker and
distribution suites to report their named branch-advance, fresh-worker restart and configured
authorization cases. For the final candidate run the entire PostgreSQL suite and the migration
and baseline checks.

```bash
cabal test shikigami-core-postgres-test shikigami-migrations-test --test-show-details=direct
just migration-schema-isolation
just keiro-scaffold
just keiro-gate api-baseline-v1
cabal build exe:api-baseline exe:shikigami exe:shikigami-agent-run exe:shikigami-local shikigami-core kikan-shikigami-binding
just api-baseline
just capabilities-validate
just improvement-requests-validate
git diff --check
```

Commit reviewed regenerated outputs before running the scaffold cleanliness gate. Review deliberate
additive surface changes individually and re-pin the affected entries with the repository's baseline
tool. The final gates should exit zero. For an independent check, set the following three shell
variables to the fixture source and two values copied from a returned citation. Require a successful
pipeline and a hex digest equal to the suffix of the citation’s `sha256:` value. A missing object must fail even if the hasher prints
the digest of empty input.

```bash
set -o pipefail
git --no-replace-objects -C "$evidence_source" cat-file blob "$evidence_commit:$evidence_path" | shasum -a 256
```


## Validation and Acceptance

For the positive fixture, allow `reviews/`, deny `reviews/raw/`, and commit three files containing
4, 5 and 6 UTF-8 bytes. Grant three files, six bytes per file and fifteen bytes total. Schedule a
Flow that receives no evidence payload. Expect three complete results at the inclusive limits, one
full commit and three independently reproducible SHA-256 references. Looking up that run ID under a
different agent must return 404. Change only the total to fourteen in a new run. The final read must
yield `total-bytes-exceeded`, zero bytes or references for that failed site, two success receipts
totaling nine bytes, and failed run status. Independently exceed the file-count and per-file
ceilings, then distinguish all three reasons. Test extra JSON or declarations pretending to widen
each boundary.

For path and authority checks, try an allowed missing file, a denied existing file and a denied
missing file, a sibling directory with the same text prefix, an absolute path, traversal, a symlink
file and a symlink ancestor, Git internals, binary data and a real empty file. Seed excluded content
with a sentinel. Assert its absence in all journal rows, receipt payloads, logs, status, outputs and
captured model inputs. A disabled authorizer yields an operator-visible refusal with zero provider
acquisitions, resolutions or blob reads. With connect and resolve allowed, deny the second read
through the real recorded authority interface and observe no second blob invocation. Verify an
authorized composition can succeed through the distribution’s configured authority adapter as well
as the isolated test authority. Put the adapter round trip in `packs/kikan-shikigami/test/Kikan/`
alongside the existing qualification fixtures.

For recovery, compare run ID, pin, returned references, bytes and budget before and after a fresh
worker resumes. Count actual ref resolutions and assert exactly one for the admitted run. Inject
loss both immediately after the pin receipt commits and after a read commits before its journal step
returns. Verify the new worker can finish after the ref is temporarily removed while the original
commit objects remain available. Restore the ref at the newer commit for the next tick. If a
required object disappears, report `pinned-source-unavailable`. A new run at the next due minute
must obtain the new commit and the changed file's new hash. For the three trigger routes, check
their normal queue/ledger/inbox facts as well as the downstream evidence. Re-run a pre-change Flow
and Skill without evidence configured, including a suspended old workflow and an agent with no
overlay requests. Their results, tool inventory, historical decoding and authority behavior must
match the existing fixtures.


## Idempotence and Recovery

Start with migrations and compatible readers, then deploy workers with evidence disabled. Enable an
evidence policy only once all workers that can claim its runs understand the new patch. Use the
workflow versioning guide for the patch declaration, generated inventory and deploy-simulation test.
An operator can disable new admissions and drain active runs before rolling back workers. Retain the
additive tables, old codecs and corpus. Keep the source's pinned objects available for the lifetime
of active runs. Fast-forwarding the configured branch leaves its ancestors reachable. A deployment
that force-updates refs must retain the old objects through the active-run window. A missing object
or removed policy leads to a bounded explicit refusal and never a second branch lookup. Replay of
committed read steps requires no source access. Scope receipt cleanup to the run retention policy
after live work and its retry horizon have ended.

Use a fresh disposable repository and database for each qualification run. For a lost transaction
response, compare the durable pin/read receipt with the full request coordinate before retry. A
matching receipt reproduces its result. A mismatch stops as an integrity error. Sum success receipts
and reconcile them with committed counters after duplicate delivery, simultaneous reads and injected
restarts.


## Interfaces and Dependencies

The worker supplies two narrow operations to the interpreter. Admission takes the verified run
identity and an operator-granted policy and returns a typed refusal or an immutable evidence pin.
File read takes that pin, a stable site and a validated relative path and returns a typed refusal or
complete text, raw length and content reference. The provider receives an opaque catalog source by
trusted wiring. Flow code receives neither a host path, a Git command interface nor an authorization
token. A future content service can implement these operations without a Flow change.

Use the repository's existing Haskell, Git, SHA-256, Hasql and Keiro facilities. Keep the core
independent of pack types and service-specific authorization clients. The concrete files that wire a
new public operation are `shikigami-core/src/Shikigami/Flow/Sdk.hs`,
`shikigami-core/src/Shikigami/Flow/Pack.hs` and `shikigami-core/src/Shikigami/Agent/Workflow.hs`.
Add a companion to `kernelCapabilityFlow` that accepts a body with one additional repository-read
effect and installs its interpreter from a run-bound service in `FlowRunContext`. Existing bodies
retain their current effect requirements. The public HTTP projection lives in
`shikigami-api/src/Shikigami/AgentRun/Api.hs` and
`shikigami-server/src/Shikigami/AgentRun/Handler.hs`. Reuse the agent-scoped ownership check for any
evidence view. Keep completed read metadata observable for ordinary runs without requiring a
sanctioned execution profile.


Revision 2026-11-30. Bound replay to the exact read request, placed Git in the host adapter,
specified compatible declaration and status changes, and assigned acceptance cases to their owning suites.
