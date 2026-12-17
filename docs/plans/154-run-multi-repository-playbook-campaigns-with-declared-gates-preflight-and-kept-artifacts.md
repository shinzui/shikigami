---
id: 154
slug: run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts
title: "Run multi-repository playbook campaigns with declared gates, preflight and kept artifacts"
kind: exec-plan
created_at: 2026-12-17T00:36:46Z
intention: "intention_01ma0pw2gve7v8rsdptkmhm7en"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-17T00:36:46Z
---

# Run multi-repository playbook campaigns with declared gates, preflight and kept artifacts

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A *campaign* is one playbook run over many repositories: the same probes, coding-agent steps
and reviews, repeated for each repository named in the run's payload. Shikigami can run one
today, and on 2026-12-16 it ran one for real. The Kikan plan
`mori://shinzui/kikan/plans/58-adopt-mori-s-keiro-and-ddd-extensions-across-the-keiro-based-kikan-backends-with-a-shikigami-campaign`
converted eleven repositories in four runs with the `mori-keiro-ddd` campaign. The runs worked.
The operator, a Claude session acting for the user, did the same manual work for every
repository:

1. Read the ask with `shikigami-local approvals pending`, then pull the coding agent's full
   report out of an attempt directory with `jq`, because the inbox keeps only the first 4,096
   characters of an ask.
2. Run about eight checks by hand, each with a fixed right answer.
3. Approve, under the user's standing rule "approve when every check passes, ask when
   anything is off".
4. Run `shikigami-agent-run --resume <run>` again.
5. Copy the agent's report and the reflection's answer into the campaign's repository.

Between waves the operator also checked that every target tree was clean and granted, asked
the user to confirm thirteen grants one at a time in a terminal, and folded the reflections'
suggestions into the playbook by hand, because every automatic proposal failed.

After this plan a campaign stops for a person only when a declared check fails. The bundle
declares the checks as a `Gate` step. A gate whose checks all pass lets the run continue and
records each verdict; a gate with a failed check parks the run and shows the person exactly
which check failed and why. A run started with `--wait` continues by itself once its ask is
answered. Before its first step a run refuses to start unless every repository it will touch
is selectable, granted and, where it works in place, clean; one terminal confirmation grants
a declaration on every repository of a payload. Every coding agent's full answer is kept as
a file that one command lists or copies, an ask is never cut silently, and a reflection's
suggestion for the playbook is kept in the run's report even when no proposal can be made.

To see it working after the last milestone, start the example campaign
`agents/playbooks/gated-review-agent.dhall` over two repositories with `--wait --no-confirm`.
It runs to the end without asking, and its report records each gate with the outcome
`passed` and the summary `3 of 3 checks passed`. Start it again with a payload that makes one check fail: the
run parks, `shikigami-local approvals show <REVIEW-ID>` prints the failed check first, and
after `shikigami-local approvals resolve <REVIEW-ID>` from another terminal the waiting run
finishes without being resumed by hand.

This plan does not add a "campaign operator" agent. The Decision Log says why: once the
checks are declared, the only thing such an agent would do is approve when they pass, and a
gate does that without a model or a second authority.


## Progress

- [ ] M1: An approval ask is kept whole and names its run. `shikigami-local approvals show
  <REVIEW-ID>` prints the full prompt, the context, the run and that run's kept artifacts;
  `approvals pending` prints one bounded line per ask; both accept `--json`.
- [ ] M2: Run artifacts are kept. Each coding-agent attempt holds `final-message.md`;
  `shikigami-local runs <RUN-ID> --artifacts [--out DIR]` lists or copies them by step key;
  a playbook run's result lists every reflection suggestion; a proposal the bundle's
  repository has no grant for is `skipped`, not `failed`.
- [ ] M3: `shikigami-agent-run --wait` keeps a parked run attached and continues it when its
  ask is answered from another terminal.
- [ ] M4: Repository preflight and one confirmation for many repositories.
  `shikigami-local doctor --agent <DECLARATION> --payload <JSON>` checks every repository
  the run will touch; `shikigami-local grant <DECLARATION> --payload <JSON>` (or repeated
  `--in`) confirms them all with one answer; a fresh local playbook run settles every grant
  and clean-tree check before its first step.
- [ ] M5: The `Gate` step. A bundle declares checks over earlier steps; the run asks only
  when one fails (or always, when the gate says so). The playbook schema, validation, step
  tree, interpreter, API baseline corpus and pin, the playbook guide and a new ADR are
  updated together.
- [ ] M6: Real use. The example campaign runs over two of the operator's repositories with
  no ask when its checks pass and one ask when a check fails, and the guide shows how the
  `mori-keiro-ddd` review would be written as gates.


## Surprises & Discoveries

(None yet.)


## Decision Log

- Decision: No "campaign operator" agent is built, in this plan or as a follow-up it
  prepares for.
  Rationale: The proposal was a thin declaration with read-only tools that resolves an
  approval only when the gate passed and escalates everything else. After M5 a gate that
  passed does not ask, so that agent has nothing to resolve. What remains is exactly what it
  was told never to do: grant, change the playbook, coordinate with other sessions, judge an
  anomaly. It would add a model call per repository and a second holder of approval
  authority. The local inbox is built so that only the inbox file holds an approval token
  (`shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs`). A runner would need that
  token for no judgement it is allowed to exercise. The same reasoning holds for an operator
  that is a Claude session: it should read the gate's verdict, not recompute it.
  Date: 2026-12-17

- Decision: The gate is a new alternative of the playbook `Step` union, with a closed set of
  five expectations: `ExitZero`, `StdoutEmpty`, `OutputLacks`, `NoNewLines` and
  `ChangesWithin`. A check the five cannot express is a declared tool of the campaign whose
  exit code is the verdict, read with `ExitZero`.
  Rationale: The playbook bundle is a stable public surface
  ([ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
  A record inside a union alternative cannot gain a field later without breaking every
  bundle that writes it, so `Approval { id, prompt }` cannot grow checks; a new alternative
  is the additive path, as `ToolIn` and `ProbeIn` were on 2026-11-18 (commit `dd0e51a0`).
  Each expectation answers a check the operator made by hand in the Kikan campaign: an exit
  code, a clean tree, a loader error that exits 0, new failures against a recorded baseline,
  and commits that touch only allowed paths. A regular-expression or arithmetic language
  would be permanent the day it ships and was needed by none of the eight checks. Two of
  the eight (two outputs that must name the same stable id; zero deleted lines in merge
  mode) need a comparison of extracted values, which is a few lines of script in the
  campaign and an open-ended language in the kernel.
  Date: 2026-12-17

- Decision: A gate's verdict is computed from journaled step results each time the run
  replays, and is not journaled itself. The meaning of an expectation never changes once
  shipped; a different meaning is a new alternative.
  Rationale: Every input of a check is already durable: a tool's exit code and output and a
  coding agent's changed paths are journaled child results. A pure function of them gives
  the same verdict on every replay, so a passed gate needs no journal entry and the durable
  workflow specification under `domain/` does not change. The cost is the rule above: if a
  predicate's implementation changed meaning, a parked run could replay to another verdict.
  That rule is the stable surface's own rule, so it adds no new obligation.
  Date: 2026-12-17

- Decision: A gate fails closed. A check passes only when it can be shown to hold. A step
  whose result is missing, an output cut at its limit, or a change list too long to
  enumerate fails the check, and the run asks.
  Rationale: The gate replaces a person's attention. An unverifiable check that counted as
  a pass would remove the review exactly where the evidence is weakest. The Kikan campaign
  recorded the same lesson about its own checks: "nothing to check" is not "passed".
  Date: 2026-12-17

- Decision: Grants stay confirmed by a person on a terminal. The cost is reduced to one
  confirmation for all repositories of a payload. The approvals file is not extended to
  grant declared tools.
  Rationale: [ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)
  makes the operator the authority and keeps the grant store where an agent cannot write
  it. The terminal requirement is what stops an operating session from granting itself. The
  cost in the Kikan campaign was thirteen prompts, each run through a Rex pane on request,
  and again whenever the declaration changed. One request that lists every repository keeps
  the decision human and makes it one answer. The approvals file can name only the four
  `workspace.*` capabilities (`workspaceCapabilityIds` in
  `shikigami-core/src/Shikigami/Trust/LocalOperator/Approvals.hs`), so it refuses any
  declaration with declared tools. Widening it would let a file an operating session can
  edit stand in for the confirmation, and it is a second change to a stable surface for a
  cost the batch confirmation already removes.
  Date: 2026-12-17

- Decision: A parked run continues by waiting (`shikigami-agent-run --wait`), not by having
  `approvals resolve` restart it.
  Rationale: Continuing a run needs the declaration file, the trust tier, the configuration
  overrides and the composed packs of the process that started it. The waiting process has
  all of them; `approvals resolve` has none and would have to rediscover each. Waiting is a
  loop in one command and changes no workflow. It is opt-in, so a script that expects the
  command to exit at an ask keeps working.
  Date: 2026-12-17

- Decision: Reflect proposals keep their mechanism. Suggestions are always kept in the
  run's result and artifacts; a proposal with no grant on the bundle's repository is
  reported as `skipped`; preflight says before the run what will happen to proposals. No
  narrower "proposal-only" authority is added.
  Rationale: The existing design already proposes on a run branch of the bundle's
  repository, which is the review branch the request asked for. It needs a grant there, and
  the operator chose not to give the campaign one on Kikan. All seven playbook reports on
  this machine that hold a proposal record it as `failed`, and none as `proposed`. What
  hurt was not the missing branch. The suggestion text was in no report, so it had to be
  dug out of an attempt's envelope, and the failure was a surprise at the end of each run.
  A grant narrower than the declaration would need a new kind of authority in the grant
  store. That is worth designing only after a proposal has been useful once.
  Date: 2026-12-17

- Decision: Milestones that do not touch the Dhall schema come first, and the `Gate` step
  comes after them.
  Rationale: The inbox, artifacts, `--wait` and preflight are local-host and command
  changes that remove operator work on their own. The gate changes
  `schema/Playbook.dhall`, which
  [plan 147](147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md) is
  turning into a Git submodule of a published `shikigami-schema` repository. Landing the
  gate last lets it follow whichever form `schema/` has by then, and a failed gate's ask is
  only readable once M1 keeps the whole ask.
  Date: 2026-12-17

- Decision: A coding agent's attached skill still cannot read its own `references/` files
  (`mori://shinzui/kikan/okf/friction-log/concepts/FRIC-6`), and this plan does not fix it.
  Rationale: It cost one detour when the campaign was written (the files were inlined into
  the prompt with Dhall `as Text` imports), not work per repository. The fix is in how the
  runner hands a skill directory to the vendor tool and under which Baikai ceiling. That is
  a separate question from the operator's loop and deserves its own change.
  Date: 2026-12-17


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

This section describes what exists today. Every path is relative to the root of this
repository, `mori://shinzui/shikigami`, unless it begins with `~` or `mori://`.

### Terms

A **declaration** is a Dhall file that describes one agent (`schema/Agent.dhall`). A
**playbook** is a list of steps written in Dhall; a **bundle** is a file holding a main
playbook and its sibling playbooks (`schema/Playbook.dhall`). A declaration whose behavior
is `Playbook` names a bundle and the vendor coding tool (Claude Code or Codex) its
coding-agent steps use. A **run** is one execution of a declaration. It is a durable
workflow: each finished step is written to a journal in PostgreSQL, and a restarted run
reads finished steps back from the journal instead of repeating them. That reading back is
called **replay**. A run is identified by its **run id**, a UUID that is also the workflow
id.

The **local-operator tier** is the configuration (`--set trust.tier=local-operator`) under
which the person at the machine is the authority. A **grant** is what the operator allowed
one declaration to do in one repository. It is stored as one JSON file under
`~/.local/state/shikigami/grants/`, named by a digest of the declaration and the
repository, so an edited declaration asks again. A grant has a **placement**:
`separate-worktree` gives each run its own Git worktree on a run branch, and `in-place`
works in the checkout on its current branch. The **state directory** is
`~/.local/state/shikigami/`; it also holds `approvals/` (the inbox), `attempts/` (one
directory per step attempt), `reports/` (one Markdown report per run) and `locks/`.

An **ask** is a run's request for a person's decision. Under the local-operator tier an ask
is one file in the **local approval inbox**, `~/.local/state/shikigami/approvals/`, named
by its **review id**. The file holds the prompt, a JSON context, a deadline and the token
that resolves it.

### The playbook format and its interpreter

`schema/Playbook.dhall` declares the `Step` union: `CodingAgent`, `Tool`, `Probe`,
`ToolIn`, `ProbeIn`, `Approval`, `ForEach`, `RunPlaybook` and `Reflect`. A `Tool` step runs
a command the declaration declared and must exit 0, or the run ends. A `Probe` step runs
one too, and any exit code is a result. `ToolIn` and `ProbeIn` do the same in a named
repository. `Approval { id, prompt }` always parks the run for a person. `Reflect` runs a
read-only coding agent that answers with up to three learnings and an optional suggestion
for the bundle. Text fields are templates: `{{run.NAME}}` reads the payload,
`{{NAME}}` a `ForEach` item, and `{{steps.ID.output}}` an earlier step of the same playbook.

`shikigami-core/src/Shikigami/Playbook.hs` holds the Haskell types (`Bundle`, `Playbook`,
`PlaybookStep`, `Items`), `validateBundle`, `renderStepTree`, `loadBundle` and
`pinPlaybook`. Validation already refuses a `workspace` that names a value from step
output (`ObservedWorkspace`), so the repositories a run can touch are fixed by the bundle
and the payload before the run starts. M4 relies on that.

`shikigami-core/src/Shikigami/Playbook/Run.hs` is the interpreter, `runPlaybook`. It holds
four capabilities and nothing else: `CodingAgent`, `DeclaredTool`, `Acknowledgement` (park
for a person) and `Memory`. Each coding-agent and tool step is a keyed child workflow whose
key is the step's path, for example `repos.2.bootstrap`. The interpreter carries a
`Carried` value from step to step with each finished step's summary and bounded output. An
`Approval` step calls `awaitAck (StepName ("playbook-" <> key))`. When the run ends,
`propose` runs one coding agent in the repository that holds the bundle file to turn the
reflections' suggestions into a change of that file, and the run's result is a JSON object
with `outcome`, `steps`, `learnings` and `proposal`. The suggestions themselves are not in
that object.

A tool step's journaled result is `ToolRun { exit, stdout, stderr }`. A coding-agent
step's is `CompletedRun { exit, changes, result, finalMessage, evidence }`
(`shikigami-core/src/Shikigami/CodingAgent/Types.hs`), where `changes` lists up to 200
changed paths with an `omitted` count and `finalMessage` is cut at 16,384 characters.

### Where a run's files are

`shikigami-core/local-host/Shikigami/CodingAgent/Local.hs` runs a coding-agent step. Each
attempt has a directory `~/.local/state/shikigami/attempts/<child>/`, where `<child>` is
the child workflow id with every character that is not a letter, a digit or `-` replaced
by `_` (for example `a173fe7e-…_coding-agent_0_repos_2_bootstrap`). It holds the prompt
(`prompt.md`) and `envelope.json`, the vendor tool's whole captured output, up to 32 MiB.
The agent's final answer exists in full only inside that envelope. `finalMessageOf` extracts
it and cuts it at 16,384 characters for the journal. A declared tool's attempt directory
holds `stdout.log` and `stderr-tool.log`.

`shikigami-core/src/Shikigami/Output/Local.hs` writes the run's report,
`~/.local/state/shikigami/reports/<agent>/<run-id>-0.md`: the summary line and the result
JSON. For a playbook run that is one line per step. It holds no agent answer and no
reflection text.

### Asking and resuming

`shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs` writes the inbox file. Line 60
stores `Text.take 4096 request.prompt`, with no sign that the prompt was cut. This is
`mori://shinzui/kikan/okf/friction-log/concepts/FRIC-7`.

`shikigami-agent/src/Shikigami/Agent/Command/Local.hs` implements `shikigami-local`.
`PendingApprovals` prints each ask as its review id, its deadline and the stored prompt.
`ResolveApproval` reads the token, resolves the ask in the database, deletes the file and
prints `continue the run with shikigami-agent-run --resume`. `GrantDeclaration` confirms
one declaration on one repository and refuses unless standard input and output are both
terminals. The parser for these commands is in `shikigami-agent/src/Shikigami/Agent/Command.hs`.

`shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs` implements `shikigami-agent-run`.
Under the local-operator tier there is no worker process: the command itself drives the
run's child workflows in a loop (`drivePending`). When every pending child waits for the
operator it prints the asks and the `--resume` line and exits. `--resume <run>` starts the
same loop again on the journaled run.

`shikigami-core/src/Shikigami/Approval/Observation.hs` records, for each review id, the
workflow that asked, in the table `shikigami.approval_observation_associations`. It
exports a lookup by parent, and none by review id.

### Grants and readiness

`shikigami-core/src/Shikigami/Trust/LocalOperator/Grant.hs` holds `resolveGrant`,
`confirmGrant`, the grant store and `renderGrantRequest`.
`shikigami-agent/src/Shikigami/Agent/Trust.hs` composes a local run. Its `workspaceFor`
resolves the grant of each *other* repository a playbook step names when that step first
runs. With a terminal it asks then. Without one the step fails with `no stored grant for
this declaration on <repository>`, and since the first failed step ends a playbook run, a
missing grant on the fourth repository ends the run after three.

`shikigami-agent/src/Shikigami/Agent/Preflight.hs` holds the checks a local run makes
before it starts (`localRunChecks`: the vendor tool, the helper executables, the Baikai
ceiling, the vendor login) and `grantCheck` for one repository.
`shikigami-agent/src/Shikigami/Agent/Command/Doctor.hs` prints them:
`shikigami-local doctor --agent <DECLARATION> --workspace <REPOSITORY>` checks one
repository's grant.

`shikigami-core/local-host/Shikigami/Workspace/Local/Worktree.hs` opens a run's workspace.
In place, it refuses a dirty tree (`CheckoutDirty`) and a checkout another run holds
(`CheckoutLocked`), when the step that needs the repository first runs.

### What the Kikan campaign showed

The campaign is `agents/campaigns/mori-keiro-ddd/` in `mori://shinzui/kikan` (artifact-level
URI pending): `mori-keiro-ddd.dhall`, `tools.dhall`, `playbook.dhall`. Its `per-repo`
playbook runs about thirty tool and probe steps and three coding agents, then the approval
`register-review`, then `mori register`, more probes and a `Reflect`. The approval's prompt
quotes the probe outputs so that a person can judge them. The Kikan plan records why: "A
playbook has no step that can test output text, so the gate is the approval."

The checks the operator made at each approval, and what decides each:

- The three coding steps committed only `mori.dhall` and files under `mori/`. Each step's
  journaled `changes` already lists its paths.
- The tree is clean: `git status --porcelain` prints nothing.
- `mori validate` and `mori keiro validate --strict` exit 0.
- Five `mori ddd` listings load the model. They exit 0 on a broken model and print
  `ddd config validation errors:` or `Error parsing ddd config:`.
- `mori validate --check-refs` has no failure that was not there before the run changed
  anything. In run `a173fe7e-c2e3-5bc7-a207-d28a38dce45a` the command wrote its whole
  report to standard error, one line per reference, failures marked `✗`. In danwa two `✗`
  lines predate the run, and its header line changed from `Checking 12 canonical
  reference(s)...` to `Checking 50 canonical reference(s)...`. A useful comparison
  therefore reads both streams and compares only marked lines.
- The stable id in the manifest equals the registry's, and in merge mode no line was
  deleted. These two compare values extracted from two outputs.

Three more facts from that campaign shape this plan. A grant covers the declaration and
its tools, not the bundle, so prompt and gate edits need no new grant, while a model, effort
or tool change does. Every `Reflect` proposal ended `coding agent failed: no stored grant
for this declaration on mori://shinzui/kikan`. And the operator saved, for each repository,
the bootstrap agent's final message and the reflection's prose into
`docs/plans/artifacts/58-keiro-ddd-reports/` of `mori://shinzui/kikan` (artifact-level URI
pending) by hand.

### Rules that govern these changes

[ADR-128](../adr/0128-playbooks-are-the-default-extension-mechanism.md) makes playbooks the
default way to declare a use case and one kernel interpreter the way to run them.
[ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)
makes the operator the authority under the local-operator tier and requires a confirmation
on a terminal or an entry in the approvals file.
[ADR-136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)
describes that file.
[ADR-30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) makes each ask a
durable child workflow.
[ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
names every public surface in `api-baseline/surfaces.dhall`. The playbook bundle is
*stable*: nothing is removed or renamed, and an additive change is a reviewed re-pin with
`just api-baseline-pin playbook-bundle`. The `shikigami-local` and `shikigami-agent-run`
commands are *provisional*: an option keeps its name and meaning and new ones may be added.
[ADR-12](../adr/0012-a-declared-workflow-body-only-grows-behind-a-patch.md) and
[docs/workflow-versioning.md](../workflow-versioning.md) govern durable workflow bodies.

How this plan stays inside workflow versioning: it changes no file under
`shikigami-core/src/Shikigami/Agent/` or `shikigami-core/src/Shikigami/Flow/` and nothing
under `domain/`. The interpreter in `shikigami-core/src/Shikigami/Playbook/Run.hs` runs as
a flow body, so the same reasoning is applied to it. A run journals its bundle in the step
`playbook-admission`, so a run that started before this change replays a bundle with no
`Gate` and takes exactly the steps it took. A `Gate` that asks parks under the label
`playbook-<key>`, the label an `Approval` in the same position uses. A `Gate` that passes
journals nothing. The JSON form of a journaled bundle gains one constructor, and old values
keep decoding. No patch id is needed. One consequence: a binary older than M5 cannot
replay a run that pinned a `Gate`, so do not roll a deployment back past such a run.

[MasterPlan 24](../masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md)
is putting every command behind one `shikigami` front door (`shikigami local approvals …`).
It routes to the same parsers, so the options and verbs added here appear there with no
further work. If its child plans have landed when a milestone here starts, add the new
verbs to the front door's route table and completion as those plans describe.


## Plan of Work

The work is six milestones. Each can be merged and used on its own. Commit at the end of
each, with the trailers shown in Concrete Steps.

### M1: Keep the whole ask and name its run

This milestone removes the `jq` step. At its end an ask is stored whole, and one command
shows everything a person needs to decide.

In `shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs`, store the prompt up to
1 MiB instead of 4,096 characters. When a prompt is longer, keep the first 1 MiB and append
a last line `[cut at 1 MiB; N bytes omitted]`, so a cut is always visible. Add a field
`promptBytes` with the original size. `PendingApproval` is decoded from files an older
binary may have written, so give its `FromJSON` instance a default for the new field (the
length of the stored prompt).

In `shikigami-core/src/Shikigami/Approval/Observation.hs`, add and export the reverse
lookup:

```haskell
-- | The workflow that asked for one review, when the association was recorded.
approvalParent :: ReviewRequestId -> Transaction (Maybe (WorkflowName, WorkflowId))
```

It is one bounded `SELECT parent_name, parent_id … WHERE review_id = $1` on the table the
module already owns. No migration is needed.

In `shikigami-agent/src/Shikigami/Agent/Command/Local.hs` and the parser in
`shikigami-agent/src/Shikigami/Agent/Command.hs`:

- `approvals pending` prints, for each ask, the review id, the deadline and the first
  nonblank line of the prompt cut at 160 characters, followed by
  `(N bytes; shikigami-local approvals show <REVIEW-ID>)` when there is more. With `--json`
  it prints one JSON object per line with `reviewId`, `askedAt`, `deadline`, `promptBytes`,
  `firstLine` and `context`.
- A new verb `approvals show <REVIEW-ID> [--json]` prints the whole prompt, the context as
  indented JSON, the run id (through `approvalParent`), the line that resolves it and, once
  M2 has landed, the kept artifacts of the same item (see M2). An unknown review id exits 1
  with `no pending approval <REVIEW-ID>`. The run id needs the database; when it cannot be
  reached, `show` still prints the ask and says `run unknown: database unreachable`.

Neither command ever prints the token. Assert that in a test: the token's text does not
occur in the output of `pending`, `pending --json`, `show` or `show --json`.

Add `[ "approvals", "show" ]` to `localVerbs` in `api-baseline/surfaces.dhall`, re-pin the
`shikigami-local` help goldens, and update `docs/user/playbooks.md` where it describes
`approvals pending`.

Acceptance: a test writes an ask whose prompt is 9,000 characters through
`localInboxNotifier` and reads it back whole; an ask of 2 MiB reads back with the cut
marker as its last line; `approvals pending` prints one line for it; `approvals show`
prints all 9,000 characters and the run id.

### M2: Keep every coding agent's answer and every suggestion

This milestone removes the copying of reports and stops suggestions from being lost.

In `shikigami-core/local-host/Shikigami/CodingAgent/Local.hs`, split `finalMessageOf` into
the extraction and the cut:

```haskell
-- | The agent's last message, whole.
fullFinalMessage :: Value -> Text

-- | What the journal keeps: the first 16,384 characters.
finalMessageOf :: Value -> Text
finalMessageOf = Text.take 16384 . fullFinalMessage
```

When `settleStep` collects an envelope, write `fullFinalMessage envelope` to
`<attempt>/final-message.md`, atomically (write `final-message.md.tmp`, then rename), mode
0600, cut at 1 MiB with the same visible marker as M1. A failed write must not fail the
step: log it and continue. The journaled outcome does not change, so no codec changes.

Add `shikigami-agent/src/Shikigami/Agent/Command/Artifacts.hs` with the listing:

```haskell
-- | One kept file of a run.
data RunArtifact = RunArtifact
  { -- | The step's path in the bundle, for example @repos.2.bootstrap@.
    step :: !Text,
    kind :: !ArtifactKind,
    path :: !FilePath,
    bytes :: !Integer
  }

data ArtifactKind = FinalMessage | ToolOutput

-- | The artifacts of one run, in step order, at most 2,000.
runArtifacts :: FilePath -> Map Text Value -> WorkflowId -> IO [RunArtifact]
```

Its arguments are the state directory and the run's step index (`loadStepIndex
agentRunWorkflowName runId 0`, as `foregroundChildren` in `AgentRun.hs` already loads it).
Each journal key `child:<run>:coding-agent:<generation>:<key>` gives the exact step key,
and the attempt directory is found by applying the runner's own `safeName` to the child
id. Export `safeName` from `Shikigami.CodingAgent.Local` for that, so the mapping has one
definition. An attempt that settled before this milestone has no `final-message.md`: derive
the text from its `envelope.json` with `fullFinalMessage` and report the envelope's path.
`ToolOutput` entries are a tool attempt's `stdout.log` and `stderr-tool.log`, listed only
with `--tools`.

`shikigami-local runs <RUN-ID> --artifacts` prints one line per artifact: the step key, the
kind, the size and the path. With `--out DIR` it also copies each final message to
`DIR/<step key>.md`, creating `DIR` and refusing to overwrite a file that differs. Add both
options to the `runs` command and re-pin its help golden. `approvals show` (M1) calls
`runArtifacts` and prints the artifacts whose step key shares the asking step's item
prefix: for an ask at `repos.2.register-review`, those under `repos.2.`.

In `shikigami-core/src/Shikigami/Playbook/Run.hs`:

- Carry each suggestion with the step that made it, and add
  `"suggestions": [{"step": KEY, "text": TEXT}]` to the run's result object, whatever
  happens to the proposal.
- In `propose`, map `Failed (TierRefused reason)` to
  `{"outcome": "skipped", "reason": reason}`. Other failures keep `outcomeLabel`.

Both change only the result of a run that has not finished, and that result is journaled
as opaque JSON, so no existing journal is affected.

Update the "Learnings and suggestions" section of `docs/user/playbooks.md`: where
suggestions are kept, what `skipped` means, and that granting the bundle's repository with
`--placement separate-worktree` is what turns a suggestion into a commit on a run branch.

This milestone also creates the interpreter test harness that M5 extends:
`shikigami-core/test/Shikigami/PlaybookRunSpec.hs`, registered in
`shikigami-core/test/Main.hs` and in the `shikigami-core-test` stanza of
`shikigami-core/shikigami-core.cabal`. No test runs `runPlaybook` today
(`shikigami-core/test/Shikigami/PlaybookSpec.hs` covers the loader and validation only).
The harness interprets the interpreter's four capabilities with canned results and records
every effect sent. Their constructors are exported for interpreters outside a run:
`RunCodingAgentStep` from `Shikigami.Flow.CodingAgent`, `AwaitAcknowledgement` from
`Shikigami.Flow.Acknowledgement`, and the declared-tool and memory constructors from
`Shikigami.Flow.DeclaredTool` and `Shikigami.Flow.Capability`.

Acceptance: a unit test settles a Claude-shaped envelope whose final message is 40,000
characters and finds all of it in `final-message.md` while the outcome's `finalMessage` is
16,384 characters; a harness test runs a bundle with one `Reflect` whose answer carries a
suggestion and a coding-agent capability that answers the proposal step with
`Failed (TierRefused …)`, and finds the suggestion under `suggestions` and
`proposal.outcome == "skipped"`. Against the real state directory,
`shikigami-local runs a173fe7e-c2e3-5bc7-a207-d28a38dce45a --artifacts` lists twenty final
messages (four coding steps in each of five repositories) derived from their envelopes.

### M3: A parked run continues when its ask is answered

This milestone removes the `--resume` after every approval.

Add `--wait` to `shikigami-agent-run` (parser in
`shikigami-agent/src/Shikigami/Agent/Command.hs`, behavior in
`shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs`). Represent it as a closed type,
not a `Bool`:

```haskell
-- | What a foreground run does when every pending child waits for the operator.
data ParkBehavior
  = -- | Print the asks and the resume line, then exit (today's behavior).
    ExitWhenParked
  | -- | Print the asks once, then poll until one is answered or expires.
    WaitWhenParked
```

In `drivePending`, the last branch (every pending child waits on the operator) becomes: under
`ExitWhenParked` do what it does now; under `WaitWhenParked` print the asks once, with
`waiting; answer from another terminal`, then sleep and call `foregroundChildren` again.
`foregroundChildren` already re-runs each pending approval child, and a resolved one
completes, after which the existing code runs the parent and the loop goes on. Sleep two
seconds for the first minute and ten seconds after that. Stop waiting when the earliest
deadline among this run's inbox asks has passed: print which ask expired, exit 3, and leave
the run parked exactly as an unanswered run is left today. With `--json`, print nothing
while waiting and the final status at the end.

A waiting process keeps the locks of the in-place checkouts it opened, which is correct:
the run is not finished. It holds one database connection pool. State both in the option's
help text.

Change `ResolveApproval`'s closing line to
`…; a run started with --wait continues by itself, otherwise: shikigami-agent-run --agent <DECLARATION> --resume <RUN-ID>`,
naming the run through `approvalParent`.

Keep the waiting loop testable without a database by giving it its effects as a value:

```haskell
-- | What the waiting loop needs from the world.
data Waiting = Waiting
  { now :: !(IO UTCTime),
    -- | Sleep for this many seconds.
    pause :: !(Int -> IO ()),
    -- | This run's open ask with the earliest deadline, if any.
    earliestAsk :: !(IO (Maybe (Text, UTCTime))),
    -- | Drive the pending children once; whether any of them finished.
    drive :: !(IO Bool)
  }

data WaitOutcome
  = -- | A child finished: run the parent again.
    Progressed
  | -- | The named ask passed its deadline unanswered.
    AskExpired !Text

awaitAnswer :: Waiting -> IO WaitOutcome
```

Acceptance: unit tests in `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs` drive
`awaitAnswer` with a fake clock. A `drive` that answers true on its fourth call gives
`Progressed` after pauses of 2, 2 and 2 seconds; a `drive` that never answers gives
`AskExpired` with the review id once the fake clock passes the deadline, with pauses of 10
seconds after the first minute. The behavior against a real database and inbox is observed
in M6, where a waiting run is answered from another terminal.

### M4: Check every repository before the first step, and grant them with one answer

This milestone removes the readiness checks between waves and the per-repository grant
prompts.

In `shikigami-core/src/Shikigami/Playbook.hs`, add the static enumeration:

```haskell
-- | Every repository a run of this bundle with this payload can name in a
-- step's workspace, in first-use order, without duplicates. The run's own
-- repository (an empty workspace) is not included. A step under a 'ForEach'
-- over step output is visited once: validation guarantees that its
-- workspace cannot name the observed item.
bundleRepositories :: Bundle -> Value -> [Text]

-- | Whether any step of the bundle, reachable from its main playbook, is a 'Reflect'.
bundleReflects :: Bundle -> Bool
```

It walks from the main playbook as `validateBundle` does, binds `Literal` and
`FromPayload` items exactly as `itemsFor` in `Run.hs` does, and renders each workspace with
`renderTemplate`. Test it against the corpus bundle
`api-baseline/corpus/playbooks/keiro-modernization.dhall` and a payload of two repositories.

In `shikigami-agent/src/Shikigami/Agent/Preflight.hs`, add:

```haskell
-- | What will happen to a Reflect suggestion at the end of a run.
data ProposalDisposition
  = ProposedOnRunBranch !RepositoryId
  | CommittedInPlace !RepositoryId
  | KeptInReportOnly !Text

-- | The checks of every repository a playbook run will touch: selectable,
-- granted, and for an in-place grant a clean tree that no other run holds.
playbookRunChecks ::
  LocalApprovals -> GrantStore -> FilePath -> AgentDecl -> PinnedPlaybook -> Value ->
  Maybe RepositorySelector -> IO ([Check], Maybe ProposalDisposition)
```

For each repository of `bundleRepositories` and the run's own: `selectRepository`; then
`resolveGrant Unattended` (the existing `grantCheck` does this for one repository; reuse
it); then, when the grant's placement is `InPlace`, `git status --porcelain` must print
nothing and `<state>/locks/<repository>.lock` must not name another run. Use the functions
`Shikigami.Workspace.Local.Worktree` already has for the lock and for `gitIn`, exporting
what is needed instead of repeating the path arithmetic. Each failed check names its fix,
as every existing check does. The disposition is computed only when `bundleReflects` is
true and `pinned.repository` is set: no grant on the bundle's repository gives
`KeptInReportOnly` with the command that would grant it; a separate-worktree grant gives
`ProposedOnRunBranch`; an in-place grant gives `CommittedInPlace`. The disposition is
information, never a failure.

In `shikigami-agent/src/Shikigami/Agent/Command/Doctor.hs`, add `--payload JSON|-` to
`DoctorOptions`. With it, and for each `--agent` whose behavior is a `Playbook`, print the
`playbookRunChecks` and one `note  proposals: …` line. `--workspace` keeps its meaning (the
run's own repository).

In `shikigami-core/src/Shikigami/Trust/LocalOperator/Grant.hs`, add the batch
confirmation:

```haskell
-- | One request for one declaration on several repositories.
renderGrantRequests :: NonEmpty GrantRequest -> Text

-- | Show one request, and on a yes record and store one grant per
-- repository. A no grants nothing. A grant already stored for a repository
-- under the same placement is left as it is and is not asked for again.
confirmGrants ::
  (Text -> IO Bool) -> GrantStore -> (LocalGrant -> IO (Either Text ())) ->
  AgentDecl -> NonEmpty LocalRepository -> IO (Either GrantRefusal (NonEmpty LocalGrant))
```

`renderGrantRequests` prints what is common once (the coding agent, the tools, the
capabilities, the budget) and one line per repository with its checkout and placement. Each
grant is recorded as its own `authority.granted` event before it is stored, exactly as
`confirmGrant` does, so the action record and the grant store are unchanged in shape. If
recording or storing fails partway, report which repositories were granted; running the
command again asks only for the rest.

In `shikigami-agent/src/Shikigami/Agent/Command/Local.hs`, `grant` accepts `--in` more
than once and a new `--payload JSON|-`. With `--payload` and a `Playbook` declaration the
repositories are `bundleRepositories` of the bundle and that payload, added to any `--in`.
One repository behaves exactly as today. Several use `confirmGrants`. A pack site
(`--site`) accepts one repository only. The terminal requirement is unchanged.

In `shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs`, a fresh run (not `--resume`)
of a `Playbook` declaration under the local-operator tier settles its repositories before
the first step, right after the existing `localRunChecks`. Pin the bundle with
`pinPlaybook` for this check only, giving it the declaration's `bundle` path exactly as
the `playbook-admission` step in `shikigami-core/src/Shikigami/Agent/Workflow.hs` does; the
run still pins its own there.
Unattended (`--no-confirm`, or no terminal), any failed `playbookRunChecks` check refuses
the run and prints the checks and the one `shikigami-local grant … --payload …` command
that would settle the grants. With a terminal, missing grants are asked for once through
`confirmGrants`; a refusal or a remaining failed check stops the run before it starts.
Print the proposals line in both cases.

Update `docs/user/playbooks.md` ("Running one") and `docs/user/local-operator.md` where
they describe granting. Say there that a campaign-specific readiness condition, such as a
vendored kit being current, is a `Tool` step at the top of the main playbook: it must exit
0, so the run ends before the first repository when the condition does not hold.

Acceptance: `bundleRepositories` tests pass. A test with a temporary state directory and
three temporary Git repositories shows `confirmGrants` storing three grants after one
answer, storing none after a no, and asking only for the missing one when two already
exist. `shikigami-local doctor --agent agents/playbooks/two-repo-review-agent.dhall
--payload '{"repositories":["<A>","<B>"],"focus":"x"}'` prints a granted or `FAIL` line for
each of A and B and exits 1 while one is ungranted. `shikigami-agent-run --no-confirm` with
that payload and one ungranted repository exits before any step and names the repository.

### M5: The Gate step

This milestone removes the hand checks and the approval that follows them. If
`git submodule status schema` shows that `schema/` is a submodule (plan 147's first
milestone has landed), make the schema edit in the `shikigami-schema` repository first and
bump the submodule here in the same change as the Haskell, as that plan describes.
Otherwise edit `schema/Playbook.dhall` in place.

Add to `schema/Playbook.dhall`, and export from its final record:

```dhall
-- What a Gate requires of one earlier step of the same playbook. ExitZero,
-- StdoutEmpty, OutputLacks and NoNewLines read a Tool, Probe, ToolIn or
-- ProbeIn step; ChangesWithin reads a CodingAgent step.
let Expectation =
      < ExitZero
      | StdoutEmpty
      | OutputLacks : List Text
      | NoNewLines : { baseline : Text, marker : Text }
      | ChangesWithin : List Text
      >

let Check = { label : Text, step : Text, expect : Expectation }

let Ask = < OnFailure | Always >
```

and to the `Step` union:

```dhall
      | Gate : { id : Text, prompt : Text, checks : List Check, ask : Ask }
```

with a helper beside `approval`:

```dhall
let gate =
      \(id : Text) ->
      \(prompt : Text) ->
      \(checks : List Check) ->
        Step.Gate { id, prompt, checks, ask = Ask.OnFailure }
```

The meanings, which are part of the stable surface and are stated in the schema's comments
and the guide:

- `ExitZero`: the step's command exited 0.
- `StdoutEmpty`: the step's standard output is blank.
- `OutputLacks needles`: none of the needles occurs in the step's standard output or
  standard error.
- `NoNewLines { baseline, marker }`: every line of the step's standard output and standard
  error that contains `marker` also occurs, after trimming surrounding white space, in the
  output of the earlier step `baseline`. An empty marker compares every nonblank line.
- `ChangesWithin prefixes`: every path the coding-agent step changed begins with one of
  the prefixes. A step that changed nothing passes.

Needles, markers and prefixes are literal text, not templates. The gate's `prompt` is a
template, as an approval's is.

In `shikigami-core/src/Shikigami/Playbook.hs`, mirror the types (`Expectation`, `Check`,
`Ask`, and the `Gate` constructor of `PlaybookStep`), deriving `FromDhall`, `ToJSON` and
`FromJSON` like their neighbors, with direct field names per the record patterns guide
`mori://shinzui/haskell-jitsurei/docs/core-record-patterns`. Extend `stepId`, `references`
(the gate's prompt) and `renderStepTree` (`gate, asks on failure: 6 checks`). Add to
`PlaybookError` and `renderPlaybookError`:

```haskell
  | -- | A gate that asks only on failure and has no check would never ask.
    EmptyGate !Text !Text
  | -- | A check (or a baseline) names a step that is not an earlier step of this playbook.
    UnknownCheckStep !Text !Text !Text
  | -- | The expectation cannot read that kind of step.
    CheckKindMismatch !Text !Text !Text
```

`validateBundle` reports them, naming the playbook, the gate and the offending step.

Add the pure module `shikigami-core/src/Shikigami/Playbook/Gate.hs`:

```haskell
-- | What a gate can read of one finished step.
data StepFacts
  = ToolFacts
      { exit :: !Int,
        stdout :: !Text,
        stderr :: !Text,
        -- | Whether either stream was cut at its limit.
        cut :: !OutputCut
      }
  | ChangeFacts {paths :: ![Text], omitted :: !Natural}

data OutputCut = Complete | Cut

data CheckVerdict
  = CheckPassed
  | -- | Why it did not pass, at most 512 characters.
    CheckFailed !Text

data CheckResult = CheckResult {label :: !Text, step :: !Text, verdict :: !CheckVerdict}

data GateVerdict
  = -- | Every check passed and the gate asks only on failure.
    GateContinues !(NonEmpty CheckResult)
  | -- | A check failed, or the gate always asks.
    GateAsks ![CheckResult]

evaluateCheck :: (Text -> Maybe StepFacts) -> Check -> CheckResult
evaluateGate :: Ask -> (Text -> Maybe StepFacts) -> [Check] -> GateVerdict

-- | The verdict lines an ask begins with, failed checks first.
renderGateVerdict :: Text -> [CheckResult] -> Text

-- | The @gate@ object of an ask's context.
gateContext :: Ask -> [CheckResult] -> Value
```

`evaluateCheck` fails closed: no facts for the step, facts of the wrong kind, `cut = Cut`,
or `omitted > 0` each give `CheckFailed` with a reason that says so. Each stream is read up
to 1 MiB; a longer one counts as cut. A failure reason quotes at most the first five
offending lines or paths. The work per check is linear in the output read, and
`NoNewLines` builds one set of the baseline's lines.

In `shikigami-core/src/Shikigami/Playbook/Run.hs`, add `facts :: Map Text StepFacts` to
`Carried`. The `probe` and `declaredTool` branches insert `ToolFacts` from the `ToolRun`
they already hold, and the coding-agent branch inserts `ChangeFacts` from
`CompletedRun.changes`. The `Gate` case looks facts up by `prefix <> step`, the rule
`steps.ID.output` already follows, and then:

- `GateContinues results` returns
  `attempted key "passed" "6 of 6 checks passed: <labels>"` and continues. It sends no
  effect.
- `GateAsks results` calls `awaitAck (StepName ("playbook-" <> key))` with the prompt
  `renderGateVerdict key results <> "\n" <> render carried prompt` and the context
  `{"step", "playbook", "gate"}`. `Acknowledged` gives outcome `approved` with a summary
  such as `approved with 1 of 6 checks failed: DDD model loads`. `Declined` and `TimedOut`
  end the run exactly as they do for `Approval`.

An ask begins like this, so the decisive lines are the first a person reads:

```text
Gate repos.2.register-review: 1 of 6 checks failed.
FAILED  DDD model loads (ddd-load): the output contains "ddd config validation errors:"
passed  pin-schema changed only mori files (pin-schema)
passed  tree is clean (tree-now)
```

Extend the interpreter harness M2 created,
`shikigami-core/test/Shikigami/PlaybookRunSpec.hs`. Cases: all checks pass, so no
`AwaitAcknowledgement` is sent and the step's outcome is `passed`; one check fails, so
exactly one is sent, its prompt begins with the `FAILED` line and its context holds the
verdicts; `ask = Always` with passing checks sends one; declining ends the run at the
gate. Add unit tests for each expectation in
`Shikigami.Playbook.Gate`, including the danwa case from Context: a baseline with two `✗`
lines and a different header line, a later output with the same two `✗` lines, and
`NoNewLines { baseline, marker = "✗" }` passing; then a third `✗` line failing and being
named in the reason. Add validation tests for the three new errors to
`shikigami-core/test/Shikigami/PlaybookSpec.hs`.

Add the example campaign: `agents/playbooks/gated-review.dhall` and
`agents/playbooks/gated-review-agent.dhall`, modeled on `two-repo-review`. For each
repository of `run.repositories` it runs one coding agent (`improve`, told to make one
unclear sentence of `README.md` clearer and to change no other file), probes
`git status --porcelain` (`tree-after`) and
`git rev-parse --verify --quiet {{run.branch}}` (`branch`), then gates on
`ChangesWithin [ "README.md" ]` for `improve`, `StdoutEmpty` for `tree-after` and
`ExitZero` for `branch`. The task names one file that every repository has, because a
check's prefixes are literal text and the example must hold for repositories with
different layouts. The `branch` probe exists so that a payload can make a check fail
without depending on what a model does. Its agent declares `git` as a declared tool with
those two argument patterns. Copy the bundle to `api-baseline/corpus/playbooks/` as
the other examples are, run `just api-baseline`, read the reported change (one added
alternative and three added types on `playbook-bundle`), and re-pin with
`just api-baseline-pin playbook-bundle`.

Write `docs/adr/` a new record, "A gate decides by declared checks and asks only when one
fails", following ADR.md beside the exec-plan skill for the handle and format this
repository uses. It records the closed expectation set and its escape hatch, the
fail-closed rule, that a verdict is a pure function of journaled results, that grants stay
a person's confirmation, and that no operator agent holds approval authority. Update
`docs/user/playbooks.md` (a "Gates" section and the step list),
`docs/capabilities/declared-playbooks.md`, and
[ADR-128](../adr/0128-playbooks-are-the-default-extension-mechanism.md)'s step list by a
dated note that points to the new record.

Acceptance: the tests above pass; `shikigami-local playbook validate
agents/playbooks/gated-review.dhall` prints a tree whose gate line reads
`gate, asks on failure: 3 checks`; a bundle with an empty gate is refused with a message
naming the gate; `just api-baseline` is clean after the re-pin; `just keiro-gate
api-baseline-v1` passes unchanged.

### M6: Real use

This milestone proves the pieces together on real repositories, with real model calls. It
needs the operator at a terminal once, for the grant.

Choose two repositories with the operator. The defaults are the two the playbook guide
already uses, `mori://shinzui/fsrs-hs` and `mori://shinzui/mina`, granted with
`--placement separate-worktree` so that nothing lands on a branch anyone uses. Ask the
operator to run the one grant command in Concrete Steps. Then run the example campaign
twice as Validation and Acceptance describes: once where every check passes, once with a
branch name that does not exist. Record the two run ids, the step lines of the gates and
the `approvals show` output in this plan's Outcomes & Retrospective.

Add to `docs/user/playbooks.md` a section "Writing a campaign's review as gates". It
shows the `register-review` approval of the Kikan campaign rewritten: one gate before
`mori register` with `ChangesWithin [ "mori.dhall", "mori/" ]` on each coding step,
`StdoutEmpty` on a tree probe, `ExitZero` on `mori validate`, and `OutputLacks` with the
two loader messages on each `mori ddd` probe; and one gate after registering with
`NoNewLines { baseline = "refs-before", marker = "✗" }` on `refs-after`. It says which
checks stay with a campaign-owned command (the stable-id comparison and the deleted-line
count), and that a pilot run can use `ask = P.Ask.Always` to review every verdict before
the waves switch to `OnFailure`; that switch is a bundle edit and needs no new grant. This
plan does not edit the campaign in `mori://shinzui/kikan`; its owners adopt the gates when
they next run it.

Acceptance is the two real runs, as described under Validation and Acceptance.


## Concrete Steps

Work from the repository root, `/Users/shinzui/Keikaku/bokuno/shikigami` on this machine,
inside the project's development shell, which provides `PG_CONNECTION_STRING` and a running
PostgreSQL.

Build and test what a milestone touches:

```bash
cabal build shikigami-core shikigami-agent
cabal test shikigami-core-test --test-options='-p "playbook"'
cabal test shikigami-agent-test
```

After a change to a command's options or to the schema, check the public surfaces. Build
the checked executables first, as the comment above the recipe in `justfile` says:

```bash
cabal build api-baseline shikigami shikigami-agent-run shikigami-local shikigami-machine-admin shikigami-machine shikigami-core kikan-shikigami-binding
just api-baseline
```

An additive change is reported for the surface it touched. Read the report, then re-pin
that surface and review the diff of the pin like code:

```bash
just api-baseline-pin cli-shikigami-local
just api-baseline-pin cli-shikigami-agent-run
just api-baseline-pin playbook-bundle
```

The surface names are the `name` fields in `api-baseline/surfaces.dhall`; confirm them
there before pinning. M5 also runs the durable-wire gate, which must report no change:

```bash
just keiro-gate api-baseline-v1
```

Check the example bundle (M5):

```bash
cabal run -v0 shikigami-local -- playbook validate agents/playbooks/gated-review.dhall
```

```text
playbook gated-review
  each-repository  for each repository in run.repositories run review-one
    playbook review-one
      improve  coding agent, 20 min in {{repository}}
      tree-after  probe git status --porcelain in {{repository}}
      branch  probe git rev-parse --verify --quiet {{run.branch}} in {{repository}}
      review  gate, asks on failure: 3 checks
```

The real runs (M6). The operator runs the grant once, in a terminal:

```bash
shikigami-local grant agents/playbooks/gated-review-agent.dhall \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"HEAD"}' \
  --placement separate-worktree
```

```text
local-operator: gated-review asks for
  coding agent claude with edit-workspace access, unattended
  tool         git (git, Observation): status --porcelain; rev-parse --verify --quiet …
  capabilities cli.git
  budget       30 model attempts, 120 tool attempts, 3000000 tokens, 60 minutes
  on 2 repositories:
    mori://shinzui/fsrs-hs (/Users/…/fsrs-hs), separate worktree on a run branch
    mori://shinzui/mina (/Users/…/mina), separate worktree on a run branch
Grant this declaration? [y/N] y
granted 3f1c… gated-review on mori://shinzui/fsrs-hs, separate worktree on a run branch
granted 9a07… gated-review on mori://shinzui/mina, separate worktree on a run branch
```

Then, from any shell:

```bash
shikigami-local doctor --agent-only --agent agents/playbooks/gated-review-agent.dhall \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"HEAD"}'

shikigami-agent-run --set trust.tier=local-operator --no-confirm --wait \
  --agent agents/playbooks/gated-review-agent.dhall --workspace mori://shinzui/fsrs-hs \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"HEAD"}'
```

Commit each milestone with a Conventional Commits subject and both trailers:

```text
feat(playbook): add Gate steps that ask only when a declared check fails

ExecPlan: docs/plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md
Intention: intention_01ma0pw2gve7v8rsdptkmhm7en
```


## Validation and Acceptance

Each milestone's own acceptance is stated with it. The plan as a whole is accepted by the
two real runs of M6 and the observations below. They are the difference between the
operator's loop of 2026-12-16 and the loop after this plan.

The passing run. With both repositories granted, the `shikigami-agent-run … --wait` command
of Concrete Steps, with `"branch":"HEAD"`, runs to the end without printing an ask and
without being resumed. Its report, whose path the command prints as `report  …`, holds in
its result's `steps` array one object like this for each repository:

```json
{
  "key": "each-repository.0.review",
  "outcome": "passed",
  "summary": "3 of 3 checks passed: improve changed only README.md; tree is clean; branch exists"
}
```

`shikigami-local runs <RUN-ID> --artifacts --out /tmp/gated-review` lists two final
messages, `each-repository.0.improve` and `each-repository.1.improve`, and writes two files.
Each file holds the agent's whole answer.

The asking run. The same command with `"branch":"refs/heads/no-such-branch"` parks at the
first repository's gate and prints the ask with `waiting; answer from another terminal`.
From another terminal:

```bash
shikigami-local approvals pending
shikigami-local approvals show <REVIEW-ID>
```

`pending` prints one line that begins with the review id and contains
`1 of 3 checks failed`. `show` prints first:

```text
Gate each-repository.0.review: 1 of 3 checks failed.
FAILED  branch exists (branch): the command exited 1
passed  improve changed only README.md (improve)
passed  tree is clean (tree-after)
```

then the gate's own prompt, the run id and the path of
`each-repository.0.improve`'s final message. After
`shikigami-local approvals resolve <REVIEW-ID>`, the waiting run continues by itself, parks
again at the second repository's gate, and after that ask is resolved finishes with both
gates reported with the outcome `approved` and the summary
`approved with 1 of 3 checks failed: branch exists`.

The refusal. Revoke one of the two grants with `shikigami-local revoke <DIGEST>` and start
the passing run again with `--no-confirm`. It exits before any step with a `FAIL` line
naming the ungranted repository and the `shikigami-local grant … --payload …` command.
Grant it again afterwards.

Observability and bounds are part of acceptance, not afterthoughts. Every gate verdict
appears in the run's report and, when it asks, in the ask's context. No command prints an
approval token. An ask, a kept final message and a stream read by a check are each bounded
at 1 MiB, and each bound is visible when it is reached: a cut marker, or a failed check
that says the output was cut. `runs --artifacts` lists at most 2,000 entries, and
`bundleRepositories` cannot exceed the bundle's literal and payload items.

Proposed additional scope, not required for acceptance: running the next Kikan campaign
with gates. It belongs to that campaign's owners and plan.


## Idempotence and Recovery

Every milestone is additive. An inbox file written by an older binary still reads (its
prompt is simply the cut one it stored), and one written by the new binary is read by an
older binary, which ignores the unknown field. `final-message.md` is written with a
rename, so a crash leaves either no file or a whole one; `runs --artifacts` falls back to
the envelope when the file is absent. `runs --artifacts --out DIR` can be repeated: it
skips a file that already holds the same bytes and refuses to overwrite one that differs.

`shikigami-local grant` with several repositories can be repeated: a repository already
granted under the same placement is reported and not asked for again. A no stores nothing.
To undo a grant, `shikigami-local revoke <DIGEST>`.

A run started with `--wait` that is interrupted (Ctrl-C, a closed pane, a reboot) is left
exactly as an unanswered run is left today, and `shikigami-agent-run … --resume <RUN-ID>`
continues it, with or without `--wait`. An ask answered while no process waits is picked
up by the next `--resume`.

The schema change of M5 is additive, and existing bundles load unchanged. If
`just api-baseline` reports anything other than additions on `playbook-bundle`, stop and
fix the schema; do not pin. Do not deploy a binary older than M5 against a database that
holds a run which pinned a `Gate`: that binary cannot decode the journaled bundle. Roll
forward instead, as [docs/workflow-versioning.md](../workflow-versioning.md) rule 9 says of
patches.

The M6 runs work in separate worktrees on run branches. To discard their effect, delete
the run branches the report names in each repository; nothing else was touched.


## Interfaces and Dependencies

No new library is needed. The work uses `dhall`, `aeson`, `effectful`, `keiro` and `tasty`
as the touched modules already do.

Public surfaces this plan changes, each additively, with the owner recorded in
`api-baseline/surfaces.dhall`:

- `playbook-bundle` (stable): `schema/Playbook.dhall` gains `Expectation`, `Check`, `Ask`,
  the `Gate` alternative of `Step` and the `gate` helper. Nothing is removed or renamed.
- `cli-shikigami-local` (provisional): new verb `approvals show`; new options
  `approvals pending --json`, `runs --artifacts`, `runs --out`, `runs --tools`,
  `doctor --payload`, `grant --payload`; `grant --in` may repeat.
- `cli-shikigami-agent-run` (provisional): new option `--wait`.

The durable wire (`domain/`), the agent declaration (`schema/Agent.dhall`), the
local-operator approvals file (`schema/LocalOperator.dhall`) and the grant store's file
format do not change.

Modules and the names that must exist at the end:

- `Shikigami.Playbook` (`shikigami-core/src/Shikigami/Playbook.hs`): `Expectation (..)`,
  `Check (..)`, `Ask (..)`, the `Gate` constructor, `bundleRepositories`, `bundleReflects`,
  and the `PlaybookError` constructors `EmptyGate`, `UnknownCheckStep` and
  `CheckKindMismatch`.
- `Shikigami.Playbook.Gate` (new, pure): `StepFacts (..)`, `OutputCut (..)`,
  `CheckVerdict (..)`, `CheckResult (..)`, `GateVerdict (..)`, `evaluateCheck`,
  `evaluateGate`, `renderGateVerdict`, `gateContext`. If `just kernel-fitness` or the
  exposed-module check reports the new module, follow its message: a module only the
  interpreter and tests import stays internal.
- `Shikigami.Playbook.Run`: the `Gate` case, `Carried.facts`, `suggestions` in the result,
  `skipped` proposals.
- `Shikigami.Approval.Observation`: `approvalParent`.
- `Shikigami.Agent.Approval.LocalInbox`: `PendingApproval.promptBytes` and the 1 MiB bound.
- `Shikigami.CodingAgent.Local`: `fullFinalMessage`, `safeName` exported, and
  `final-message.md` written at settle.
- `Shikigami.Trust.LocalOperator.Grant`: `renderGrantRequests`, `confirmGrants`.
- `Shikigami.Agent.Preflight`: `ProposalDisposition (..)`, `playbookRunChecks`.
- `Shikigami.Agent.Command.Artifacts` (new): `RunArtifact (..)`, `ArtifactKind (..)`,
  `runArtifacts`.
- `Shikigami.Agent.Command.AgentRun`: `ParkBehavior (..)`.

How the three standing aims of Shikigami planning are held. A routine agent is untouched:
no declaration gains a required field, and a person who never writes a `Gate` or passes
`--wait` sees the same commands, apart from an ask that is no longer cut. For Kikan's
organizational use, the gate lives in the kernel's interpreter and asks through the same
`Acknowledgement` capability an `Approval` uses, so under another trust tier it reaches
whatever approval channel that composition configures; the inbox, the grant confirmation,
preflight and artifacts are local-operator adapters and commands and stay outside the
kernel. For the APIs, the only stable surface changed is the playbook bundle, by five
closed expectations chosen so that none needs to be withdrawn, and every other change is
an option on a provisional command.

Dependencies on other plans. M5 follows the form of `schema/` that
[plan 147](147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md)
leaves; under that plan a declaration that pins an older schema commit is answered from
the binary's embedded schema, so a bundle written before the gate keeps loading. The
front door of
[MasterPlan 24](../masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md)
routes `shikigami local …` to the parsers changed here; if its completion tables exist
when a verb or option is added, add the new names there in the same change.
