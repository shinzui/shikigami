---
type: Improvement Request
title: "Serve attributable model usage and cost per run"
description: "Expose model choice, observed token categories and cost basis for ordinary runs and conversations."
status: completed
completedAt: "2026-12-27T02:45:34Z"
targetPlan: docs/plans/160-report-model-usage-and-cost-by-run-and-conversation.md
resolution: "Plan 160 delivers run and conversation usage, separate reported and estimated amounts and an optional authorized HTTP summary. Live invoice qualification remains with Plan 86."
origin: mori://shinzui/kikan
originPlan: mori://shinzui/kikan/plans/22-shikigami-serving-surface-api-production-approvals-and-cost-capture-plans
timestamp: "2026-12-03T23:19:12Z"
requestId: IR-32
generated:
  by: codex-cli/gpt-6.2-astra
  at: "2026-12-03T23:19:12Z"
acceptanceCriteria:
  - id: AC-1
    statement: "Link each actual model invocation to its run, session, attempt and observed usage."
    verification: "Exercise a conversational turn, ordinary run and retry. Count the attempted calls once each and retain unknown historical quantities as null."
  - id: AC-2
    statement: "Separate monetary currency, unit, basis and evidence revision."
    verification: "Compare provider-reported, estimated and absent cost. No estimate or missing observation qualifies as billed zero."
  - id: AC-3
    statement: "Expose the aggregate through authorized run reads."
    verification: "Compare per-attempt totals with the served run, preserve partial coverage and hide cost for a viewer denied that run. Execute live billing reconciliation only under the owner trial."
reviews:
  - kind: model
    reviewer: codex-cli/gpt-6.2-astra
    reviewed_at: "2026-12-03T23:19:12Z"
    document_timestamp: "2026-12-03T23:19:12Z"
    scope: content-and-metadata
    outcome: commented
    context: "Author checked acceptance against the cited owner sources."
    provider: openai
    model: gpt-6.2-astra
    effort: unspecified
---

# Serve attributable model usage and cost per run

At a31caeaa, `shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` distinguishes provider-reported cost from estimates when settling resource bounds. Extend attribution to ordinary run and turn reads. Preserve the selection and attempt identities and carry unavailable categories explicitly. Trusted billing and the actual-provider trial remain under [Plan 86](../plans/86-qualify-integrated-adaptive-autonomous-delivery.md).

## Implementation

[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) exercised real attempt receipts and Kioku sessions.
The CLI and authorized reader agreed on three dispatches and 140 known tokens from
two observations. The HTTP fixture also separated a provider-reported zero from a
rate estimate, excluded a hidden child and denied a different caller replaying the
request. See [local usage](../user/local-operator.md#inspect-model-usage) and
[HTTP grants](../user/http-api.md#read-usage-on-a-run).

## Acceptance

1. Link each actual model invocation to its run, session, attempt and observed usage. Exercise a conversational turn, ordinary run and retry. Count the attempted calls once each and retain unknown historical quantities as null.

2. Separate monetary currency, unit, basis and evidence revision. Compare provider-reported, estimated and absent cost. No estimate or missing observation qualifies as billed zero.

3. Expose the aggregate through authorized run reads. Compare per-attempt totals with the served run, preserve partial coverage and hide cost for a viewer denied that run. Execute live billing reconciliation only under the owner trial.

Requested under `mori://shinzui/kikan/plans/22-shikigami-serving-surface-api-production-approvals-and-cost-capture-plans`. The serving contract is `mori://shinzui/kikan`, project-relative `docs/architecture/serving-conventions.md` (artifact-level URI pending).
