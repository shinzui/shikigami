---
type: Improvement Request
title: "Verify Shomei callers on the agent and approval API"
description: "Bind human and machine requests to verified identities and authorize each addressed operation."
status: proposed
origin: mori://shinzui/kikan
originPlan: mori://shinzui/kikan/plans/22-shikigami-serving-surface-api-production-approvals-and-cost-capture-plans
timestamp: "2026-12-03T23:19:11Z"
requestId: IR-31
generated:
  by: codex-cli/gpt-6.2-astra
  at: "2026-12-03T23:19:11Z"
acceptanceCriteria:
  - id: AC-1
    statement: "Verify issuer, audience, lifetime and signature against Shomei and resolve actor attribution."
    verification: "Compare missing/invalid token, insufficient grants and an authorized human or service. Only the authorized caller sees protected data."
  - id: AC-2
    statement: "A Kanmon service token admits only a configured agent target under its dispatch scope."
    verification: "Post the same addressed trigger twice. Verify one accepted run, stable receipt and caller attribution. A token admitted to another agent cannot dispatch here."
  - id: AC-3
    statement: "List and resolve approvals under the same identity context and C13 owner filtering."
    verification: "Put a hidden review between two visible rows. Check paging, counts and resolution without disclosing the hidden review."
reviews:
  - kind: model
    reviewer: codex-cli/gpt-6.2-astra
    reviewed_at: "2026-12-03T23:19:11Z"
    document_timestamp: "2026-12-03T23:19:11Z"
    scope: content-and-metadata
    outcome: commented
    context: "Author checked acceptance against the cited owner sources."
    provider: openai
    model: gpt-6.2-astra
    effort: unspecified
---

# Verify Shomei callers on the agent and approval API

At a31caeaa, `shikigami-server/src/Shikigami/Caller/Verifier.hs` supports AuthDisabled and a configured bearer/caller pair. The public agent run route already accepts a request key and returns an existing receipt on replay. Extend inbound verification at that seam. Kanmon is a service caller. Keep this admission distinct from authority for effects performed later by an agent.

## Status

**Proposed; no implementation plan selected.** As of the 2027-01-01 audit, the public API
still accepts either no authentication or one configured bearer identity, and no inbound
verifier checks a Shomei issuer, audience, lifetime or signature.
[Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) and
[plan 172](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md)
added scoped operator identities and hidden-review filtering on the separate operations
listener. That is groundwork for the third criterion. Plan 167 keeps this request open
for its issuer and public API obligations.

## Acceptance

1. Verify issuer, audience, lifetime and signature against Shomei and resolve actor attribution. Compare missing/invalid token, insufficient grants and an authorized human or service. Only the authorized caller sees protected data.

2. A Kanmon service token admits only a configured agent target under its dispatch scope. Post the same addressed trigger twice. Verify one accepted run, stable receipt and caller attribution. A token admitted to another agent cannot dispatch here.

3. List and resolve approvals under the same identity context and C13 owner filtering. Put a hidden review between two visible rows. Check paging, counts and resolution without disclosing the hidden review.

Requested under `mori://shinzui/kikan/plans/22-shikigami-serving-surface-api-production-approvals-and-cost-capture-plans`. The serving contract is `mori://shinzui/kikan`, project-relative `docs/architecture/serving-conventions.md` (artifact-level URI pending).
