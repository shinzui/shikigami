---
type: Improvement Request
title: "Serve pending approvals and resolve them once"
description: "Expose the existing parked workflow and notifier through authorized list and resolution operations."
status: proposed
origin: mori://shinzui/kikan
timestamp: "2026-12-03T23:19:10Z"
requestId: IR-30
generated:
  by: codex-cli/gpt-6.2-astra
  at: "2026-12-03T23:19:10Z"
acceptanceCriteria:
  - id: AC-1
    statement: "An authorized approver sees a stable Connection of pending reviews and one actionable notification for the parked run."
    verification: "Park, restart, retry notification and compare the visible record and review identity. A non-approver cannot discover or resolve it."
  - id: AC-2
    statement: "Resolve a review under verified caller identity with an idempotency key and a single durable effect."
    verification: "Approve, reject, race two decisions, repeat the original request and try a different input with that key. Timeout and terminal states cannot resume a second time."
  - id: AC-3
    statement: "Run the Kikan list/resolve fixture against a native service in CI."
    verification: "Show the approval disappears after resolution, a rejected operation performs no protected effect, and the receipt names the deciding principal."
reviews:
  - kind: model
    reviewer: codex-cli/gpt-6.2-astra
    reviewed_at: "2026-12-03T23:19:10Z"
    document_timestamp: "2026-12-03T23:19:10Z"
    scope: content-and-metadata
    outcome: commented
    context: "Author checked acceptance against the cited owner sources."
    provider: openai
    model: gpt-6.2-astra
    effort: unspecified
---

# Serve pending approvals and resolve them once

At a31caeaa, the agent approval workflow, local inbox and CLI already exist. The Kikan binding's `packs/kikan-shikigami-binding/src/Kikan/Shikigami/Binding/Approval.hs` registers both Danwa and Kizashi ask transports. Reuse these adapters and the worker policy. The gateway needs an attributed list of actionable reviews and their deadlines. Use the Kikan project-relative `docs/architecture/evolution/conformance/shikigami/CONTRACT.md` under `mori://shinzui/kikan` (artifact-level URI pending).

## Acceptance

1. An authorized approver sees a stable Connection of pending reviews and one actionable notification for the parked run. Park, restart, retry notification and compare the visible record and review identity. A non-approver cannot discover or resolve it.

2. Resolve a review under verified caller identity with an idempotency key and a single durable effect. Approve, reject, race two decisions, repeat the original request and try a different input with that key. Timeout and terminal states cannot resume a second time.

3. Run the Kikan list/resolve fixture against a native service in CI. Show the approval disappears after resolution, a rejected operation performs no protected effect, and the receipt names the deciding principal.

Requested under `mori://shinzui/kikan/plans/22-shikigami-serving-surface-api-production-approvals-and-cost-capture-plans`. The serving contract is `mori://shinzui/kikan`, project-relative `docs/architecture/serving-conventions.md` (artifact-level URI pending).
