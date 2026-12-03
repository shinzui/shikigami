# Shikigami roadmap

Refreshed 2026-12-03 UTC against implementation checkpoint `f09d4cea`, Cabal pins,
MasterPlan registries, child Progress/Outcomes, request metadata and retained
qualification evidence. The previous full refresh was at `6d3a7076` (2026-11-06);
the HTML roadmap was partly refreshed on 2026-11-21. Recorded acceptance applies to
its named candidate and environment.
See the [HTML roadmap](artifacts/roadmap.html),
[engineer onboarding map](artifacts/shikigami-engineer-onboarding.html) and
[adaptive delivery guide](artifacts/adaptive-autonomous-objectives.html).

## What changed since 2026-11-21

- **Machine daemons are mostly built.** Plans 119–121 of
  [MasterPlan 21](masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
  are complete and plan 122 has three of four milestones. A worker's or local
  operator's workspace can live on an enrolled machine whose outbound daemon holds no
  central credential. The remaining gates are the operator's two-Mac real-use run
  (plan 122 M3) and the severable-machine qualification (plan 123 M3–M4).
  [IR-20](improvement-requests/execute-governed-work-through-machine-daemons.md) moved to
  in progress.
- **Keiro 0.26 and Keiro UI.** [MasterPlan 23](masterplans/23-upgrade-keiro-pg-migrate-and-settei-and-expose-shikigami-operations-to-keiro-ui.md)
  qualified the Keiro 0.26 runtime stage (plan 140) and exposed Shikigami inspection to
  Keiro UI (plan 141). The Settei 0.3 stage waits for a compatible Baikai Agent release.
- **Tools and model providers.** Approved remote HTTPS MCP tools run through the
  declared-tool provider (plan 142), and stdio MCP now uses the Baikai client (plan 143).
  Claude Code and Codex can serve as a Skill's model under the local-operator tier
  through a per-run MCP bridge (plan 144; only the machine-site milestone remains).
- **Repository evidence.** Durable Flows can read allowlisted paths of an admitted
  repository at a commit pinned at admission (plan 138; IR-24 complete).
- **Client campaign.** An unattended campaign generated and published the first missing
  Kikan OpenAPI TypeScript client (plan 139).
- **Request register.** IR-21 was reopened on 2026-11-23: the retained case-3 evidence
  stops at admission and does not yet show a reviewable artifact. IR-27 and IR-28 were
  added as proposals.

## Current delivery boundary

The declared-agent kernel is complete under
[MasterPlan 22](masterplans/22-rebuild-shikigami-as-a-kernel-where-use-cases-are-declared-not-coded.md).
Use cases ship as declarations, Skills, playbooks or flow packs. The stock executables
compose the kernel; the Kikan distribution adds the Kikan binding and the practice-review,
initiative, watchdog and example packs. The machine pack composes into both the Kikan
distribution and its own machine distribution.

Implemented and qualified at their recorded scope:

- Durable agent runs, approvals, conversations, coding agents, declared tools and
  playbooks, with patch-guarded workflow evolution and the per-run action record.
- Typed Flow decisions (plans 73–76), with plan 74's failure-path milestone reopened.
- The authenticated HTTP agent catalog and idempotent run acceptance/status/history
  (MasterPlan 15).
- Root resource accounting, assignment model selection, recoverable Skill turns,
  continuing worker sessions and adaptive coordination (plans 81–85), and recurring
  checkpoint mandates (plan 87).
- Governed mutable workspaces (plan 96), authoritative objectives (MasterPlan 17) and
  external tracker synchronization (MasterPlan 18).
- The independent watchdog (MasterPlan 19) and unrequested-work proposals (MasterPlan 20,
  with IR-21's case-3 evidence gap).
- Local-operator runs, routine agents, declared CLI and MCP tools, Dhall playbooks, flow
  packs and the v1 API baseline (MasterPlan 22).
- Pinned repository evidence for Flows (plan 138), remote and Baikai-backed MCP tools
  (plans 142–143) and Keiro UI inspection (plan 141).
- Enrolled machines: enrollment and outbound sessions (119), local policy and the
  crash-safe ledger (120), machine-hosted workspace operations with a contained Linux
  backend (121), and placement, relay, absence and partition fencing proved against an
  in-process daemon (122 M1, M2, M4).

Not yet delivered or qualified: plan 86's trusted billing and production-authorized
actual-model trial; the service stack and graceful drain (31); practice-review safety
and closeout (60–63, 46); signed attestation (52); memory lifecycle and deployment-tier
MCP overlays (34, 12); Kioku distillation timers (137); batch CLI response promotion
(80); the live local workload (79); and the machine gates named above.

The configured cohort pins Keiro 0.26.0.0, Kioku 0.14.0.0, Baikai 0.11.0.0 with
`baikai-agent` 0.3.0.0 and `baikai-mcp` 0.1.0.1, Shikumi 0.5.1.1 with `shikumi-tools`
0.5.0.0, Settei 0.2.0.0 and pg-migrate 1.2.0.0. Plan 140 qualified the runtime stage on
arm64 macOS with fresh provisioning, a populated upgrade and a retained timer
([rollout runbook](operations/keiro-0.26-rollout.md)). A scoped `allow-newer` remains
until a Kioku release admits Baikai 0.11 (FRIC-134). The
[dependency cohort](dependency-cohort.md) retains adoption history, and the
[domain inventory](architecture/shikigami-domain-inventory.md) the domain audit.

## Portfolio snapshot

This audit covers 23 MasterPlans and 144 ExecPlan files. Fifteen MasterPlans have
completed their registered children: 1–5, 8, 11–12, 15–20 and 22. Eight have remaining
work. Plan 97 is a superseded design, replaced by MasterPlan 17 and plans 98–102. Counts
describe artifacts, not feature readiness or effort.

| MasterPlan | Current state | Remaining work |
| --- | --- | --- |
| [6](masterplans/6-operations-and-observability-run-shikigami-as-a-real-service.md) | 3 of 4 children complete; plan 31 in progress | Full service stack and drain proof |
| [7](masterplans/7-platform-feature-completion-egress-schema-memory-lifecycle-delegation.md) | 3 of 5 complete | Plan 34 memory lifecycle and plan 12 deployment-tier MCP overlays |
| [9](masterplans/9-architecture-practice-review-flow.md) | 3 of 8 registered children complete; plans 46/62 in progress | Repairs 60/61, profile provisioning/guidance in 62, full conformance in 63, then plan 46 acceptance |
| [10](masterplans/10-sanctioned-execution-attestation-for-agent-runs.md) | 3 of 4 complete | Plan 52 shared signed envelope, read API/verifier and live proof |
| [13](masterplans/13-compose-shikumi-decisions-in-durable-flows.md) | 3 of 4 complete; plan 74 M3 reopened | Reject unterminated successful streams; qualify cancellation, evidence-write, retry and refusal paths |
| [14](masterplans/14-deliver-adaptive-autonomous-objectives-with-durable-workers.md) | 6 of 7 complete | Plan 86 trusted billing reconciliation and bounded actual-model trial |
| [21](masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md) | 3 of 5 complete; plans 122/123 in progress | Two-Mac real-use gate (122 M3), three-guest smoke and nine-case IR-20 qualification (123 M3–M4) |
| [23](masterplans/23-upgrade-keiro-pg-migrate-and-settei-and-expose-shikigami-operations-to-keiro-ui.md) | 1 of 2 complete; plan 140 in progress | Settei 0.3 stage after a compatible Baikai Agent release; managed Keiro UI deployment verification |

MasterPlan 22 ([kernel rebuild](masterplans/22-rebuild-shikigami-as-a-kernel-where-use-cases-are-declared-not-coded.md))
moves through three adoption stages:
- Stage 1, the pilot, is complete. The declaration baseline was reached at `c54933b5` on
  2026-11-17, after the keiro campaign upgraded koyomi.
- Stage 2, the baseline, was reached in two named commits. The declaration baseline is
  `c54933b5`. The kernel baseline is `89151747`, tagged `api-baseline-v1` on 2026-11-18;
  every public surface enforces there, and the pre-release exception of ADR-27 ended
  ([ADR-133](adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
  The inventory has since grown to 21 surfaces (13 stable, 8 provisional) with the two
  machine CLIs.
- Stage 3 is open: organizational use through the Kikan distribution, and use by anyone
  other than the operator. Its Kikan-En prerequisite,
  `mori://shinzui/kikan-en/improvement-requests/IR-5`, completed on 2026-12-03 with the
  Kikan-En 0.3.0.0 coding-agent launch action. Shikigami has not adopted it yet: the
  Kikan binding still refuses coding-agent launches, and declared tools still run only
  under the local-operator tier.

Recent completed work:

| Owner | Accepted delivery and limits |
| --- | --- |
| [Plans 119–121](masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md) | Machine enrollment with an Ed25519 key per session over a pinned gateway certificate; local admission within the intersection of the central binding and the approvals file; machine-hosted provisioning, reads, edits and Git in private worktrees with receipts retained before sending; a contained `SystemdProcess` backend passes Linux qualification. Macs refuse process tools. [ADRs 0135–0139](adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md), [operator guide](operations/machines.md) |
| [Plan 141](plans/141-expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint.md) | Packaged topology, redacted aggregate displays and per-worker connections in Keiro UI through a local gateway; managed deployment verification remains with MasterPlan 23. [Inspection runbook](operations/inspection.md) |
| [Plan 138](plans/138-read-pinned-allowlisted-repository-evidence-in-durable-runs.md) | Flows read allowlisted paths at a commit resolved once at admission; each read returns path, byte count and SHA-256; IR-24 complete. [ADR 0134](adr/0134-durable-flows-read-repository-evidence-at-an-admitted-commit.md), [operator guide](operations/repository-evidence.md) |
| [Plans 142–143](plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md) | Approved remote HTTPS MCP tools checked before every send, with drift refused and offline replay; stdio servers of either protocol era through the Baikai client. A denied durable overlay invocation is still parked as uncertain; delegated OAuth is later work |
| [Plan 139](plans/139-generate-missing-kikan-openapi-typescript-clients-unattended-and-qualify-shikigami-recovery.md) | An unattended campaign generated, checked and published `mori://shinzui/shikigami-ts-client`; publishing the Seihou registry revision and installing the LaunchAgent remain operator steps. [Runbook](operations/openapi-client-campaign.md) |
| [MasterPlan 22](masterplans/22-rebuild-shikigami-as-a-kernel-where-use-cases-are-declared-not-coded.md) | Eleven children (126–136): local-operator tier, durable coding agents, declared tools, playbooks, flow packs, kernel shrink, the keiro campaign, kernel action/output contracts, routine agents, the Kikan distribution and the v1 API baseline |
| [Plan 87](plans/87-supervise-recurring-objectives-from-current-durable-checkpoints.md) | Explicit recurring mandates with bounded checkpoint cycles, restart recovery and stop controls; IR-18 complete. [Evidence](evidence/plan-87/acceptance.md) |
| [MasterPlan 19](masterplans/19-supervise-active-work-with-an-independent-watchdog-agent.md) | All five children (109–113); scheduled advisory observation, scoped inspection, independent telemetry and eight-case deterministic IR-19 qualification |
| [MasterPlan 20](masterplans/20-propose-unrequested-work-from-observed-activity-under-governed-standing-policies.md) | All five children (114–118); bounded observation, human acceptance and revocable standing-policy admission. IR-21 reopened for case 3's missing reviewable-artifact evidence |
| [Plan 124](plans/124-remove-handan-by-owning-the-shikumi-execution-adapter-in-shikigami.md) | Complete/streaming Shikumi adapter owned locally; Handan removed; plan 80 qualification remains separate |
| [Plans 84–85](plans/85-adapt-durable-delivery-through-validated-coordinator-decisions.md) | Continuing-worker consumer acceptance (IR-15) and adaptive coordination with typed-call accounting and shared capacity; [plan 84](evidence/plan-84/acceptance.md) and [plan 85](evidence/plan-85/acceptance.md) evidence |
| [MasterPlans 16–18](masterplans/17-track-durable-objectives-and-authoritative-assignment-checkpoints-without-rei.md) | Keiro 0.22 upgrade (bounded macOS), authoritative objectives (IR-13) and Rei tracker synchronization |

## Delivery order and gates

**Machine daemons.** Plan 122 M3 is the operator's real-use gate: a local-operator run on
one Mac edits and commits on a second real Mac through the gateway, every command
settles and the action record shows each decision. It was rehearsed on one Mac with
loopback, first with a scripted model and on 2026-12-02 with Claude Code as the Skill's
model; both rehearsals held all five evidence items. Plan 144 M4, the same run on a
machine site, completes with it. Plan 123 M3–M4 then run the three-guest Apple-container
smoke and the nine IR-20 cases, after which MasterPlan 21 closes. Native relay cases
moved to plan 123 because Apple `container` has no network-disconnect verb.

**Typed decisions.** Finish plan 74 M3 and its core/PostgreSQL regressions. It needs no
live credential or upstream release. The runner must refuse a normal completion after a
begun stream that never persisted a terminal.

**Practice review.** Plans 60/61 fix attention reservation and resolver entitlement
before production practice review is enabled. Plan 62's profile provisioning and
operator examples follow, then plan 63's conformance matrix and plan 46. Production
evidence acquisition still depends on
`mori://shinzui/kikan/okf/improvement-requests/concepts/IR-5`.

**Service and qualification.** Plan 31 needs the composed service smoke, NixOS module
and graceful drain; immutable role builds alone do not close it. Plan 79's live workload
is blocked on integration services. Plan 80 still needs deadlines, bounded retained
output and descendant confinement before batch CLI responses are promoted. Plan 144's CLI
sessions are a separate, local-operator-only model provider and do not close plan 80.

**Adaptive delivery.** Plans 81–85 and 87 are complete. Plan 86's native repository,
recovery and refusal matrix passes, and the guarded live adapter and its key-free
qualification are delivered. Its last milestone needs trusted billing reconciliation and
the bounded actual-model trial under production authority and approved limits.

**Attestation.** Plan 52 requires the shared contract at
`mori://shinzui/kikan/okf/improvement-requests/concepts/IR-6`, then signing, rotation, a
bounded read API, an offline verifier and the conformance matrix. Its live positive case
also owns plan 13's transferred provider proof.

**Platform breadth.** Plans 34 and 12 define staged contract and fixture gates. Plan 12 now
covers MCP capability overlays for deployment tiers; local-operator agents already call
declared stdio and remote MCP tools. Plan 137 routes Kioku distillation timers through
Kioku's fire API. Read-only Kubernetes observation (77) and external jobs (78) are
separate planned surfaces.

**Keiro cohort.** Plan 140's Settei 0.3 stage waits for a published Baikai Agent release
that admits Settei 0.3 (FRIC-129). MasterPlan 23 also owns verification of a managed
Keiro UI deployment.

**Kikan adoption.** Adopt Kikan-En 0.3.0.0 and map its coding-agent launch action in the
Kikan binding, which today refuses a launch. That, with a decision on declared tools
outside the local-operator tier, is what MasterPlan 22's stage 3 now waits for. No plan
owns it yet.

**Proposals awaiting triage.** IR-22 (attested run outcomes in run status), IR-23
(publishing workspace commits), IR-25 (subscription-backed generative steps in Flows),
IR-26 (a product-review Flow), IR-27 (budgeted investigation with an attributed
proposal) and IR-28 (a clean `just haskell-conventions` at HEAD) have no selected plan.
IR-2, IR-5 and IR-6 remain proposed; IR-5 now also supplies governed rollout receipts for
Kikan UC-45.

## Open implementation and qualification work

| Plan | Current state and remaining gate |
| --- | --- |
| [8](plans/8-conversational-agent-loop-bound-to-danwa.md) | Implementation landed; legacy live Danwa validation remains |
| [12](plans/12-per-agent-mcp-server-declaration-in-agent-dhall.md) | Not started; deployment-tier MCP overlays with bounded discovery, invocation and fresh authority |
| [31](plans/31-deployable-service-stack-process-compose-packaging-and-configuration.md) | In progress; packaging slice landed, full stack and drain proof remain |
| [34](plans/34-memory-lifecycle-distillation-retention-and-shared-scope.md) | Not started; staged memory contracts/fixtures and bounded recall/retention gates |
| [46](plans/46-orchestrate-review-delivery-and-end-to-end-conformance.md) | In progress; plans 60–63 gate truthful closeout |
| [48](plans/48-add-a-portable-one-off-repository-agent-harness.md) | Partial portable harness; mutable/command slices remain; separate from durable plan 96 |
| [52](plans/52-signed-attestation-read-api-and-uc-8-conformance.md) | Not started; shared signed envelope and live-provider proof |
| [60](plans/60-harden-practice-review-attention-reservation-and-specialist-failure-boundaries.md) | Not started; atomic attention/outbox and specialist failure boundaries |
| [61](plans/61-enforce-practice-review-resolver-entitlement-and-harden-the-authorization-envelope.md) | Not started; resolver entitlement and credential handling |
| [62](plans/62-make-the-practice-review-closeout-and-operator-documentation-true.md) | M1 documentation reconciliation accepted; profile provisioning and operator guidance remain |
| [63](plans/63-extend-practice-review-conformance-to-the-claimed-end-to-end-matrix.md) | Not started; complete claimed conformance matrix |
| [74](plans/74-run-shikumi-decisions-through-governed-provider-calls.md) | M3 reopened; unterminated-stream refusal and failure-path qualification |
| [77](plans/77-add-a-read-only-k8s-observe-capability-provider-for-durable-agents.md) | Not started; bounded read-only Kubernetes provider |
| [78](plans/78-run-external-operations-from-durable-flows-through-idempotent-shiki-jobs.md) | Authorization request filed; executor catalog, accepted-attempt worker, Flow integration and restart proofs remain |
| [79](plans/79-qualify-local-agent-execution-and-prioritize-production-readiness.md) | Partial packaging qualification; live workload/fault/human-wait gates remain |
| [80](plans/80-configure-model-providers-and-agent-launches-through-baikai.md) | HTTP/foreground, structured judgments and streaming delivered; wire/error matrix, Linux CLI, deadline/output/confinement and fresh immutable-role qualification remain |
| [86](plans/86-qualify-integrated-adaptive-autonomous-delivery.md) | Native milestones and guarded live adapter pass; trusted billing and actual-model trial remain |
| [122](plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md) | M1, M2, M4 done; M3 two-Mac real-use gate is the operator's action |
| [123](plans/123-make-machines-observable-to-operators-and-qualify-ir-20-across-severable-machines.md) | M1–M2 done (`machines list/inspect`, daemon `status`/`check-policy`, gauges); three-guest smoke and nine-case qualification remain |
| [137](plans/137-settle-kioku-distillation-timers-through-kioku-s-fire-api-in-the-shared-timer-dispatcher.md) | Not started; route Kioku distillation timers through the shared dispatcher |
| [140](plans/140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md) | Runtime stage qualified on arm64 macOS; Settei 0.3 stage waits on a Baikai Agent release |
| [144](plans/144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md) | M1–M3 and M5 done (both vendors confine; real Claude Code runs commit under per-call decisions; guide and ADR 0140); M4 machine site remains |

## Improvement-request lifecycle and implementation coverage

Lifecycle below mirrors request metadata checked on 2026-12-03: twelve completed, seven
in progress and nine proposed. Completed implementation slices do not close requests with
remaining acceptance gates; the owning plans and parent completion matrix define those
gates.

| Request | Recorded lifecycle | Current coverage |
| --- | --- | --- |
| [IR-1](improvement-requests/consult-meibo-agent-lifecycle.md) | completed | Plan 23 |
| [IR-2](improvement-requests/authorized-cross-cluster-diagnostic-tools.md) | proposed | Cross-cluster scope remains proposed; plan 77 is narrower |
| [IR-3](improvement-requests/add-declarative-router-agents.md) | completed | MasterPlan 8 |
| [IR-4](improvement-requests/add-architecture-practice-review-flow.md) | in-progress | Plans 43–45 complete; plan 46 and plans 60–63 remain |
| [IR-5](improvement-requests/governed-agent-evolution.md) | proposed | No accepted implementation lane; also supplies rollout receipts for Kikan UC-45 |
| [IR-6](improvement-requests/support-a2a-cross-runtime-agent-interoperability.md) | proposed | No accepted implementation lane |
| [IR-7](improvement-requests/attest-sanctioned-agent-execution.md) | in-progress | Plans 49–51 complete; plan 52 remains |
| [IR-8](improvement-requests/expose-addressed-agent-runs-over-http.md) | completed | MasterPlan 15 complete |
| [IR-9](improvement-requests/key-agent-continuity-by-meibo-principal.md) | completed | Plan 54 |
| [IR-10](improvement-requests/expose-agent-run-status-over-http.md) | completed | MasterPlan 15 complete |
| [IR-11](improvement-requests/provide-governed-mutable-repository-workspaces.md) | completed | Plan 96: full 25-case native matrix |
| [IR-12](improvement-requests/compose-shikumi-decisions-in-durable-flows.md) | completed | MasterPlan 13 delivery; plan 74 failure-path qualification reopened |
| [IR-13](improvement-requests/support-optional-major-task-tracking.md) | completed | Plans 98–102 |
| [IR-14](improvement-requests/record-durable-model-tool-turns-and-compose-harness-policies.md) | in-progress | Plans 83/84 complete; integrated UC-1 recheck remains in plan 86 |
| [IR-15](improvement-requests/support-continuing-worker-sessions.md) | completed | Plan 84 |
| [IR-16](improvement-requests/support-adaptive-durable-orchestration.md) | in-progress | Plan 85 complete; plan 86 actual-model acceptance remains |
| [IR-17](improvement-requests/select-governed-models-for-agent-runs.md) | in-progress | Plans 82–85 qualify selection; integrated delivery remains in plan 86 |
| [IR-18](improvement-requests/support-recurring-objective-supervision.md) | completed | Plan 87, 2026-11-09 |
| [IR-19](improvement-requests/supervise-active-work-with-an-independent-watchdog-agent.md) | completed | MasterPlan 19 / plans 109–113 |
| [IR-20](improvement-requests/execute-governed-work-through-machine-daemons.md) | in-progress | Plans 119–121 complete; 122 M3 and 123 M3–M4 remain |
| [IR-21](improvement-requests/propose-unrequested-work-from-observed-activity.md) | in-progress | MasterPlan 20 delivered; case 3 must show a reviewable artifact without publication |
| [IR-22](improvement-requests/attest-workspace-run-outcomes-in-run-status.md) | proposed | No selected plan |
| [IR-23](improvement-requests/publish-workspace-commits-to-the-source-repository.md) | proposed | No selected plan |
| [IR-24](improvement-requests/read-pinned-allowlisted-repository-evidence-in-durable-runs.md) | completed | Plan 138 |
| [IR-25](improvement-requests/run-subscription-backed-generative-steps-in-durable-flows.md) | proposed | No selected plan; plan 144 covers local-operator Skills only |
| [IR-26](improvement-requests/register-a-product-review-flow-over-payload-supplied-evidence.md) | proposed | No selected plan |
| [IR-27](improvement-requests/shikigami-scoped-investigation.md) | proposed | No selected plan |
| [IR-28](improvement-requests/make-the-haskell-conventions-gate-pass-at-head.md) | proposed | No selected plan; promoted from FRIC-135 |

## Review disposition

| Review | Historical outcome | Current disposition |
| --- | --- | --- |
| REV-1 — Plan 46 closeout | Changes requested | Open; plan 62 M1 accepted, provisioning/guidance and plan 63 conformance remain |
| REV-2 — Attention reservation | Changes requested | Open; plans 60 and 63 not started |
| REV-3 — Attention migration | Approved | Approval stands; advisory index work is in plan 60 |
| REV-4 — Resolution authorization | Changes requested | Open; plan 61 not started |
| REV-5 — Specialist Flow | Commented | Advisory work remains in plans 60 and 62 |
| REV-6 — Capability ports | Approved | Approval stands; advisory work remains in plans 60 and 62 |
| REV-7 — User guide | Changes requested | Open; plan 61 entitlement and plan 62 operator guidance remain |
| REV-8 — Improvement-request corpus | Changes requested | Resolved locally by plan 64 on 2026-09-21; historical review outcome is unchanged |

## Status maintenance

Keep child Progress/Outcomes, parent registry and summary documents consistent.
Mark completion only when acceptance evidence supports it. Historical reviews
remain evidence about their reviewed revision; later fixes change disposition,
not the original review outcome. Maintain generated OKF indexes through the
bundle recipes. Keep both roadmap representations aligned, including counts,
diagram states, filters and remaining gates. Runtime tests were inspected as
documentation evidence and were not rerun by this documentation pass.
