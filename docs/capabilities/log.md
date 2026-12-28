# Bundle Update Log

## 2026-12-28

- Added [CAP-41](agent-operations-observation.md) for scoped observation
  and [CAP-42](reviewed-agent-supervision.md) for reviewed commands.
  Documented the single-server qualification boundary.
- Updated CAP-10, CAP-17, CAP-19, CAP-25, CAP-28 and CAP-33 for approval
  channels, native graphs, schema verification, task outcomes, tool menus,
  background summaries, local watches and usage. Reviewed existing contracts,
  tests and trial records without rerunning the operations trials.

## 2026-12-19

- Updated every capability whose interface or adoption text names a command a person types to its `shikigami` plane spelling (`shikigami local`, `shikigami agent run`, `shikigami agent behavior`, `shikigami agent launch`, `shikigami admin`, `shikigami api`, `shikigami db`), for Milestone 2 of [ExecPlan 152](../plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md). Package lists and evidence paths keep the executable and package names.
- Checked against the front door's help and the parser tests of plans 148–151; no capability's behavior changed.

## 2026-12-05

- Updated CAP-6 with the freshness bound on directory snapshots, the Kikan binding's Meibo directory source and `shikigami directory check` (ADR-0142), for Milestone 5 of `mori://tan/tan-ng-labs/plans/27-deploy-meibo-as-the-labs-directory`.
- The kernel and binding directory tests were run for this change.

## 2026-12-03

- Added CAP-39 for enrolled machine daemons: outbound daemons, durable relay, partition relocation, and operator inspection and metrics.
- Added CAP-40 for Claude Code and Codex as governed Skill model providers through a per-run MCP bridge (plan 144). Local-operator only; the machine-site run (plan 144 Milestone 4) stays open. CAP-3 points to it.
- Updated CAP-39 with the contained `SystemdProcess` backend for Linux machines and its evidence, and stated that the two-Mac real-use gate (plan 122) and the severable-machine qualification (plan 123 Milestones 3 and 4) remain open.
- Updated CAP-35 with the stdio and remote MCP tests (plans 142 and 143) and the open limit that a denied durable overlay invocation parks as uncertain rather than being refused.
- Updated CAP-17 with the inspection listener's Keiro UI path (plan 141); managed-console verification remains a MasterPlan 23 gate.
- Evidence paths were opened and checked; runtime tests were not rerun for this documentation change.

## 2026-11-21

- Corrected the authorization record to distinguish the local-operator restriction on declared tools from the missing Kikan-En coding-agent launch action.

- Added CAP-33 through CAP-38 for local runs, coding agents, declared tools, playbooks, pack composition and the action record. Updated the declaration, authorization, trigger, output and approval records and corrected the fixture publisher evidence path.

## 2026-11-06
* **Addition**: CAP-32 documents the independently funded advisory watchdog, bounded observation, scoped inspection and independent completion-age telemetry.

## 2026-11-04
* **Addition**: CAP-31 documents proposing unrequested work from observed activity, with human acceptance by default and admission only under a revocable standing policy.

## 2026-11-03
* **Correction**: Refresh the moved health Hurl and Health.SupervisionSpec evidence paths so capability validation reaches their current owning packages.
* **Qualification**: Plan 84 completes continuing-worker consumer acceptance with 1703 passing package cases, 177 workflow conformance controls and nine focused Linux ownership/restart cases including original and duplicate operator recovery replies. Configure the real providers; adaptive/live coding/recurrence remain separate.

## 2026-10-29
* **Addition**: CAP-26 through CAP-30 document root accounting, immutable assignment
selection, protected recoverable Skill execution, continuing-session primitives
and pure repository admission. Plan 84 and real-provider limits remain explicit.
* **Correction**: Recount all 226 public modules, twelve executables and fourteen
administrative families. Remove the obsolete planned-harness claim in CAP-3.
* **Evidence**: Inspect implementation, public declarations and focused test sources.
Runtime tests were not rerun and independent review is not claimed.

## 2026-10-25
* **Addition**: CAP-21 documents governed typed Flow decisions, immutable model
and program pins, retained results, and durable actual-attempt/compliance facts.
CAP-22 through CAP-25 cover HTTP discovery, caller authentication, idempotent
run acceptance, and lifecycle/history with pre-workflow DLQ reconciliation.
* **Correction**: Remove the health-only HTTP limitation and connect declaration,
Flow, synchronous behavior, profile, and evidence records to the new provisions.
Refresh the public-module census against current Cabal exports.
* **Evidence**: Inspect current source, handler/ledger/decision tests, HTTP fixtures,
and completed MasterPlans 13/15. Runtime suites were not rerun for this
documentation change; no independent review provenance is asserted.
* **Validation**: Regenerate both bundle indexes; validate 25 capability records
and 15 user pages. Check 86 evidence links, 25 mirrored requirements, 578 local
documentation links, HTML/SVG targets, and all 183 public module mappings.

## 2026-10-10
* **Adoption**: Bootstrap OKF 0.2 with the shared
`mori://shinzui/okf-profiles/profiles/capabilities` profile from the upstream
`v0.20.0` tag and a frozen Dhall integrity hash.
* **Addition**: CAP-1 through CAP-18 document typed declarations, durable intake,
program/Skill execution, agent Flows, memory, principal continuity, exact-action
authorization, routing/delegation, sink delivery, human approval, conversations,
tool overlays, profile pinning, run evidence, advisory practice review, HTTP
health, worker operations, and foreground launches. Evidence paths were opened
and checked; linked runtime tests were not rerun for this documentation change.
* **Integration**: Register the bundle in `mori.dhall`, link it from the repository
README, and add index/profile/log/evidence/dependency validation commands.
* **Scope**: Records are experimental and unreleased because Shikigami has no
release tags or published releases. Unsupported deterministic rules, background
CLI response providers, shared recall, public run/attestation HTTP endpoints,
signing, mutable workspaces, cross-runtime A2A, and complete production review
evidence are excluded from provision claims. Independent review is pending;
no review or verification provenance is asserted.
* **Coverage audit**: Census all seven Cabal packages, their 163 exposed modules
(including the public test-support sublibrary), twelve executables, and eleven
repository-owned administrative command families. Add CAP-19 for migration and
database bootstrap and CAP-20 for local integration fixtures. Expand existing
records for direct enqueue, client/worker health, Skill validation, joined run
inspection, configuration diagnostics, and request logs. Correct CAP-14's
consumer interface to the public evidence-store query instead of its private
implementation module. Record the mappings and exclusions in
`../capabilities-coverage.md`.
