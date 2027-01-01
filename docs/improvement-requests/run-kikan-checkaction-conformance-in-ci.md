---
type: Improvement Request
title: "Verify composed agent action authorization in CI"
description: "Gate the owner CI job on the real service and retain the service and fixture revisions."
status: proposed
origin: mori://shinzui/kikan
originPlan: mori://shinzui/kikan/plans/20-re-point-the-conformance-harnesses-at-real-services
timestamp: "2026-12-03T23:15:51Z"
requestId: IR-29
generated:
  by: codex-cli/gpt-6.2-astra
  at: "2026-12-03T23:15:51Z"
acceptanceCriteria:
  - id: AC-1
    statement: "Record the real service revision, Kikan revision, target mode and check outcomes."
    verification: "Run the job on the supported native setup and archive its transcript."
  - id: AC-2
    statement: "A new mismatch fails the build even when another mismatch is expected."
    verification: "Remove the expectation or introduce a failing assertion in a disposable checkout. Observe a red job. An unreachable endpoint also fails."
reviews:
  - kind: model
    reviewer: codex-cli/gpt-6.2-astra
    reviewed_at: "2026-12-03T23:15:51Z"
    document_timestamp: "2026-12-03T23:15:51Z"
    scope: content-and-metadata
    outcome: commented
    context: "Author checked acceptance against the cited owner sources."
    provider: openai
    model: gpt-6.2-astra
    effort: unspecified
---

# Verify composed agent action authorization in CI

Check out a pinned `mori://shinzui/kikan` revision and run its project-relative `docs/architecture/evolution/conformance/shikigami/check-checkaction.sh` (artifact-level URI pending). Set CONFORMANCE_BASE_URL to the disposable owner endpoint. Boot the Kikan distribution, Shomei and seeded Kikan-En. Export CONFORMANCE_BEARER_TOKEN with kikan-en:authorize-agent-action and CONFORMANCE_SHIKIGAMI_ADAPTER pointing at the worker driver. It must observe protected effects and report the exact worker revision and normalized results. Keep the producer and database state isolated per run. An allowed target produces one protected effect. A different target of the same kind produces none. Outage or an invalid proof fails closed and must not appear as a policy denial.

## Acceptance

1. Record the real service revision, Kikan revision, target mode and check outcomes. Run the job on the supported native setup and archive its transcript.

2. A new mismatch fails the build even when another mismatch is expected. Remove the expectation or introduce a failing assertion in a disposable checkout. Observe a red job. An unreachable endpoint also fails.

Requested under `mori://shinzui/kikan/plans/20-re-point-the-conformance-harnesses-at-real-services`. The serving contract is `mori://shinzui/kikan`, project-relative `docs/architecture/serving-conventions.md` (artifact-level URI pending).
