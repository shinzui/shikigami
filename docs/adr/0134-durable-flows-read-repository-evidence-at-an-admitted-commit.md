# 0134. Durable Flows read repository evidence at an admitted commit

Date: 2026-11-30

Status: accepted


## Context

A scheduled review needs exact committed file bytes and reproducible citations. The
scheduler, HTTP run ledger and stream inbox all hand off work to the AgentRun worker.
Their delivery transactions can complete before the worker has acquired a repository
provider. [ADR 0013](0013-flow-bodies-reach-the-world-only-through-capabilities.md) and
[ADR 0123](0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)
govern the capability and its authority checks.


## Decision

Exact-file reading is a kernel primitive under the `Flow` and `Repository` roots.
A compiled Flow declares a bounded inventory of stable read sites. Each read returns
complete UTF-8 text and a citation containing a repository identity, immutable commit,
literal path and SHA-256 of its raw bytes. The examples pack owns the demonstration
review and its site labels. The local Git implementation belongs to the host component
defined by [ADR 0125](0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md).

A Flow declaration may request a policy key. The worker verifies the run principal
and its exact operator grant before resolving the approved selector. A receipt pins
the successful admission before the action record can register `run.admitted`. The
policy digest binds the source, selector, path rules and limits. Provider acquisition
and each invocation require separate recorded decisions.

A receipt binds the run, generation and site to the exact read request. Its successful
result and budget debit commit together under the run lock and workflow fence. The
journal independently checks the request digest before exposing a replayed result.
Fresh reads require the same policy and an active grant. Protected receipts allow
already committed steps to replay across worker restarts and ref changes.

The agent-scoped HTTP status reads a bounded metadata projection containing the pin,
byte counts, citations and sanitized outcomes. The projection reads neither rich
receipts nor file-bearing workflow steps.


## Consequences

A branch advance affects only runs admitted after it. Operators retain pinned objects
for the lifetime of active runs. Changing a configured policy or removing its grant
prevents fresh reads under the former policy when workers load the change. A protected
journal and receipt can outlive the source it read. Reusable exact-file access leaves
file selection, interpretation and reporting with the consuming Flow.

See [Plan 138](../plans/138-read-pinned-allowlisted-repository-evidence-in-durable-runs.md)
and [the operator guide](../operations/repository-evidence.md).
