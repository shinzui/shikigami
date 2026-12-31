# Bundle Update Log

## 2026-12-30

* **Update**: Added [DOC-27](danwa-agents.md), from an empty database to an agent's answer in a Danwa thread with `packs/danwa-distribution`. The living-loop guide says that an answer comes from the mentioned participant and that `sinks.danwa.agent_participant` must be a Danwa participant id ([ExecPlan 180](../plans/180-run-a-danwa-agent-without-kikan.md)).
* **Validation scope**: The guide's own commands were run against a live Danwa server and broker ([transcript](../evidence/plan-180/first-answer.md)).

## 2026-12-28

- Added [DOC-26](agent-operations.md) for fleet observation, approvals,
  command confirmation and lost-reply recovery. Distinguished the public
  API, native inspection, private operations and local controls.
- Updated setup, CLI syntax, Skill tool selection and summaries, playbook
  verdicts, watchdog coverage and approval guidance. Checked the built
  command help, migration plan, stock validation and deterministic behavior example.

## 2026-12-27

* **Update**: DOC-21 explains the local run watch, action expiry and recovery after a missed update.


* DOC-21 covers run explanations, local review hints and usage by run or conversation. DOC-14 explains the optional run usage summary and bearer grants ([MasterPlan 26](../masterplans/26-explain-agent-progress-and-model-usage-to-operators.md)).
* Checked the built commands against PostgreSQL, the local approval trial, the authenticated typed client and the generated API contract.

## 2026-12-19

* **Update**: DOC-13's "Distributions" explains that `kikan-shikigami` and `shikigami-examples` are the `shikigami` front door under their own names, with `agent run` and the administration plane composed with their packs and their packs' verbs still accepted at the top level. DOC-6 shows the distribution's front-door `main` and `shikigami-examples agent run`; DOC-11 and DOC-15 run the examples flows with `shikigami-examples agent run` ([ExecPlan 153](../plans/153-give-each-distribution-the-same-front-door.md)).
* **Validation scope**: Checked against the distribution front-door tests in `shikigami-agent` and `kikan-shikigami-test`, and `shikigami-examples flows`, `admin flows` and `agent run --help` run through `build/cli-bin`.

* **Update**: DOC-13's "Earlier names" says `shikigami-agent-run` and `shikigami-run-behavior` were removed; `shikigami agent run` and `shikigami agent behavior` print `shikigami` for `--version` ([ExecPlan 152](../plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md), Milestone 3).
* **Validation scope**: Checked against the re-pinned `cli-shikigami-agent-run` golden and the agent front-door tests.

* **Update**: DOC-13 is organized as the command tree: the `shikigami` command, completion and configuration, then one section per plane (`local`, `agent`, `admin`, `api`, `db`), "Daemons", "Distributions" and "Earlier names", a table of each earlier spelling and whether it still works. DOC-2 gains "Installing" (`nix profile add .#shikigami`, one command with its completion) and builds the front door for the tutorial. Every other concept names a command by its plane spelling, and the lines that quote program output show what the commands now print (`shikigami local grants add`, `then: shikigami agent run … --resume`, `shikigami local ledger --run`) ([ExecPlan 152](../plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md)).
* **Validation scope**: Checked against the front door's help, the tutorial's `shikigami admin agents validate` and `shikigami agent behavior` run through `build/cli-bin`, and the agent command tests that assert the printed hints.

* **Update**: DOC-13 shows the administration commands as `shikigami admin …` with the object-and-verb spellings `agents validate`, `agents render-lifecycle`, `runs enqueue` and `approvals resolve`, adds "The administration plane" (its help groups and the earlier spellings that stay accepted), and shows the client as `shikigami api` ([ExecPlan 151](../plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md)).
* **Validation scope**: Checked against `shikigami admin --help`, the admin command tests of plan 151 and the re-pinned `cli-shikigami` goldens.

* **Addition**: DOC-13 gains "Shell completion": the line that enables it in bash, zsh and fish, what Tab completes and what it does not, the 150 ms bound, and `SHIKIGAMI_COMPLETION_TRACE`; it says `agent` now runs in the front door's process too ([ExecPlan 149](../plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md), ADR 0146).
* **Validation scope**: Checked against the completion process tests of plan 149 and a bash simulated Tab; zsh and fish loading was checked for syntax only.

* **Update**: DOC-13, DOC-21 and DOC-24 show local commands as `shikigami local …`, with `runs list`, `runs show`, `grants`, `grants add` and `grants revoke`; DOC-13 lists the earlier spellings that still work, the help groups, and the hooks (`gate`, `mcp-bridge`, `tool-attempt`) that only the `shikigami-local` executable takes ([ExecPlan 150](../plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md)). Lines that quote program output keep the text the programs print today.
* **Validation scope**: Checked against `shikigami local --help` and the parser tests of plan 150.

* **Update**: DOC-13 opens with the `shikigami` command: its five planes, `version`, the top-level administration spellings it still accepts, where it finds each plane's executable, and `just cli-bin` for a development tree. The administration binary is named `shikigami-admin` ([ExecPlan 148](../plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md)).

* **Addition**: DOC-3 explains importing the schema from outside this repository: the published `shinzui/shikigami-schema` URL at a commit with its hash, `shikigami-local schema pin`, `schema upgrade`, the notice for another commit and why a fragment's own import stays unhashed ([ExecPlan 147](../plans/147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md)).
* **Update**: DOC-13 lists `shikigami-local schema pin` and `schema upgrade`. DOC-24 says `new` writes the pinned import and drops `SHIKIGAMI_SCHEMA`. DOC-21 and DOC-22 show the approvals and tools files importing the published schema.
* **Validation scope**: Checked against the command parsers and the scaffold of plan 147; `schema pin` hashes were compared with `dhall hash` of the published files.

## 2026-12-16

* **Update** DOC-13 and DOC-24 describe the admitted-run index, agent filters, cursor paging, JSON output and waiting approval asks in [ExecPlan 146](../plans/146-index-every-admitted-agent-run-for-the-local-operator.md).

## 2026-12-14

* DOC-6 restores the original v1 pack example and explains how to migrate workspace sites and live directory sources to `FlowPackWithServices` under ADR 0143.

## 2026-12-03
* **Addition**: DOC-21 explains working on an enrolled machine: `shikigami-local grant --site machines:<name>`, `shikigami-machine-agent-run`, the machine's own approvals, what a machine site refuses, and the open two-Mac gate of plan 122.
* **Addition**: DOC-6 explains reading pinned repository evidence from a Flow (`repositoryEvidenceFlow`, `readRepositoryFile`, `repositoryEvidence` in the declaration), lists the `repository-review` example and adds `workspaceSites` to the pack value (plan 138, ADR 0134).
* **Update**: DOC-13 adds `--site` to `shikigami-agent-run` and `shikigami-local grant` and points to the machine pack's executables. DOC-22 says a durable denied overlay call is parked as uncertain (plan 142) and that a machine site refuses declared tools.
* **Update**: DOC-1 routes to the CLI-login model providers, remote MCP servers, enrolled machines, repository evidence and Keiro UI inspection; it names the CLI-login providers as local-operator only and notes that Kikan-En released its launch action (`mori://shinzui/kikan-en/improvement-requests/IR-5`) but the binding has not adopted it.
* **Correction**: DOC-18 no longer says an admitted unrequested objective reaches its artifact; IR-21 was reopened for that evidence. DOC-19 and DOC-1 credit the guarded live adapter's key-free qualification and name trusted billing reconciliation beside the open actual-model trial (plan 86).
* **Validation scope**: Checked against plans 86, 122, 138, 142, 143 and 144, ADR 0134, IR-21 and the command parsers. No runtime test was rerun.

## 2026-11-21

- Clarified which local-operator features need a new Kikan-En launch action.

- Updated the first-run, declaration and CLI examples for stock and Kikan execution. Documented manual triggers, composition defaults, the six behaviors, playbook recovery and the roles that own the organizational packs.
- Checked a scaffolded Skill through first confirmation, report delivery and a second unattended run against disposable PostgreSQL. The typed-decision example completed with the stub provider, and the stock HTTP heartbeat progressed from acceptance to success. Validated the campaign bundle and the stock/Kikan heartbeat output boundary.

## 2026-11-16
* **Addition**: DOC-13 documents `shikigami record check` and the `run.admitted`, `run.finished` and `output.delivered` entries; DOC-23 explains the `kawa.digest` output, the worker's `outputs.default` and the portability check (EP-8 M3).

## 2026-11-15
* **Update**: DOC-25 covers `Reflect` steps, learnings, suggestion branches, `FromStep` fan-out and attached skills; DOC-6 points to playbooks (EP-4 M3, M4).
* **Addition**: DOC-25 explains playbooks: bundles, `playbook validate`, the `Playbook` behavior, approvals and `--resume` (EP-4).
* **Addition**: DOC-22 explains declared tools as durable steps (`run-declared-tool`, `--resume`, uncertain outcomes) (EP-3 M4).
* **Addition**: DOC-24 is the routine-agent guide: `new`, `run`, scheduling with `up`, `runs` and `doctor` (EP-9 M3).
* **Addition**: DOC-13 documents `shikigami-local runs` and `shikigami-local doctor` (EP-9 M2).
* **Addition**: DOC-13 documents `shikigami-local new` and `shikigami-local run` for routine agents (EP-9 M1).
* **Addition**: DOC-23 explains outputs, the composition default (a local report), `Trigger.Manual` as the default, `approval.require_outputs` and the local approval inbox (EP-8 M2). DOC-13 lists `shikigami-local approvals pending|resolve`.
* **Addition**: DOC-22 explains declared tools for coding agents: the gate hook, strict MCP configuration, the Codex rule and the Baikai ceiling setting (EP-3 M3).
* **Addition**: DOC-22 explains MCP server tools: the operator binding, `shikigami-local mcp` discovery and the schema check at acquisition (EP-3 M2). DOC-13 lists `shikigami-local mcp`.
* **Addition**: DOC-22 explains declared CLI tools: the `tools` field, the one-time grant, `shikigami-local tools`, the optional ceiling file and the `tool.called` record (EP-3 M1). DOC-13 lists `shikigami-local tools`.
* **Addition**: DOC-21 explains queued coding agents in a `local-operator` worker; DOC-13 documents `shikigami enqueue-run --workspace` (EP-2 M2b).
* **Addition**: DOC-13 documents `shikigami-agent-run --resume`; DOC-5 says how an interrupted coding-agent step is continued (EP-2 M2).
* **Addition**: DOC-5 documents the `CodingAgent` behavior arm: Claude Code or Codex as a durable step that commits on the run branch, its outcomes, attached skills and the local-operator tier requirement (MasterPlan 22, EP-2 M1).
* **Addition**: DOC-21 covers editing, approved command rules, commits on a run branch and in-place repositories (EP-1 M2).
* **Addition**: DOC-21 explains the local-operator trust tier: one confirmation per declaration, the explicit approvals file, `shikigami-local` and the action record (MasterPlan 22, EP-1 M1).
* **Correction**: DOC-13 (`cli.md`) documents `shikigami record list`, the record written by both one-off commands, `shikigami-agent-run --payload/--no-confirm` and `shikigami-local`, and replaces the deny-all limitation with the local-operator path.

## 2026-11-06
* **Correction**: Refresh all three HTML artifacts and their supporting Markdown roadmap through plan 124 and IR-21, including completed workspace/objective providers, native adaptive recovery evidence, watchdog delivery, unrequested-work admission, and the planned machine-daemon lane.
* **Correction**: DOC-1/13 remove obsolete absent-provider wording; DOC-1 links DOC-18–20. DOC-4/5/6 link delivered schedule and Flow paths; DOC-13 covers objective/tracker, proposal and watchdog commands; DOC-19 distinguishes passing native qualification from the remaining actual-model trial; DOC-20 expands scoped inspection and independent overdue monitoring.
* **Validation scope**: Compare guides with current command parsers, registered Flows, owner plans and retained acceptance reports. Documentation checks do not rerun runtime qualification or close the live-model and recurring-mandate gates.
* **Checks**: Regenerated user index; strict profile validation passes for all 20 pages. Checked 625 local links/anchors across user guides, HTML artifacts and the Markdown roadmap, HTML structure and diagram labels, and portfolio counts/request lifecycle rows against repository records.
* **Addition**: DOC-20 explains watchdog notices, trusted recipients, bounded evidence and operator inspection.

## 2026-11-05
* **Correction**: Plan 124: describe registered programs and typed decisions through the Shikigami-owned Shikumi execution adapter in DOC-1, DOC-5 and DOC-15.

## 2026-11-04
* **Addition**: Add the unrequested-work guide for what a person sees when an agent proposes work nobody asked for.
* **Correction**: Give the adaptive-delivery guide the frontmatter the profile requires, so the bundle validates.

## 2026-11-03
* **Correction**: Document configured objective-backed coordination and shared process-backed supervisor requirements for CoordinatingSkill; remove obsolete absent-provider wording after plan 84 consumer acceptance.

## 2026-11-02
* **Addition**: DOC-17 explains explicit tracker binding, bounded review, scoped pages and uncertainty recovery. DOC-1 links it; DOC-16 distinguishes passive references from optional synchronization.
* **Addition**: DOC-16 documents durable objectives, creation and continuation, exact retries and explicit integrated completion. DOC-1 links the guide.

## 2026-10-29
* **Correction**: Document `execution` and `harness` manifest fields, resource/execution/
worker command families, retained assignment model bindings and remaining real-provider
gates. Link current operation guides; preserve the separate client parser and authority
requirements. This is documentation validation, not live runtime qualification.

## 2026-10-25
* **Addition**: DOC-14 explains authenticated HTTP discovery, atomic idempotent run
acceptance, lifecycle polling, HTTP acceptance history, and DLQ evidence retention.
DOC-15 provides a two-model typed-decision smoke path with replay and evidence limits.
* **Correction**: Add `decisionModels` to declaration guidance, update all FlowDef
examples with slot/default-model fields, and document remote client commands,
wait exit codes, direct HTTP intake, and navigation to the new guides.
* **Validation scope**: Compare claims and examples with current schemas, parsers,
handlers, workflow code, and existing acceptance tests. Runtime suites were not
rerun for these documentation-only changes.
* **Checks**: Strict user-profile validation passes for all 15 pages. Local links
and anchors pass across the user, capability, and HTML artifact directories;
regenerated navigation includes both new guides.

## 2026-09-07
* **Bootstrap**: convert the 13 existing user-guide pages (DOC-1 through DOC-13)
to OKF 0.2 using the shared
[user-documentation profile](mori://shinzui/okf-profiles/profiles/user-documentation),
pinned to v0.14.0. Preserve existing page paths and instructional content,
classify pages by reader intent, and add stable handles and migration provenance.
* **Addition**: provide a generated index, Mori bundle registration, and
`just user-docs-index` / `just user-docs-validate` maintenance commands.
* **Correction**: audit current README and user guidance against declaration schemas,
command parsers, behavior dispatch, Flow capabilities, durable identity, and action
authorization. Correct setup order, CLI coverage, executable detector status,
ignored Skill metadata, one-off overlay restrictions, and living-loop prerequisites.
Keep historical design and planning claims distinct from current runtime support.
* **Validation**: strict OKF validation passes for all 13 user pages. Checked 156
local guide links and Markdown anchors, all 49 configuration keys and environment
bindings, the dependency dry run, heartbeat validation/run, and the stub Skill run.
Confirmed the documented unsupported detector and denied workspace outcomes using
the built binary; the revised Haskell Flow example type-checks against the current
library. Regenerated OpenAPI from the served contract with no artifact drift.
Live database, broker, and downstream delivery were not exercised in this audit.
