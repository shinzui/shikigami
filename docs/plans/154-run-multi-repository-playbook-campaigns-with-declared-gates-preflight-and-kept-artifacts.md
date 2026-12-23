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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-22T01:29:23Z
      verdict: "changes-requested"
      note: "Require complete gate evidence, preflight of the admitted bundle, safe artifact export, accurate proposal outcomes and current CLI and schema acceptance steps."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-22T01:50:49Z
      mode: "update"
      note: "Apply the review to gate evidence, pinned preflight, safe export, proposal outcomes, CLI and schema qualification, and reproducible acceptance."
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-22T23:28:29Z
      mode: "implement"
      note: "Implement the campaign milestones, starting with M1's readable asks"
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

1. Read the ask with `shikigami local approvals pending`, then pull the coding agent's full
   report out of an attempt directory with `jq`, because the inbox keeps only the first 4,096
   characters of an ask.
2. Run about eight checks by hand, each with a fixed right answer.
3. Approve, under the user's standing rule "approve when every check passes, ask when
   anything is off".
4. Resume the run by hand after each decision.
5. Copy the agent's report and the reflection's answer into the campaign's repository.

Between waves the operator also checked that every target tree was clean and granted, asked
the user to confirm thirteen grants one at a time in a terminal, and folded the reflections'
suggestions into the playbook by hand, because every automatic proposal failed.

With this plan a campaign can declare a `Gate` that continues when its checks pass
and asks a person when a check fails or evidence is incomplete. A gate can also ask
every time during a pilot. Existing unconditional approvals and step failures retain
their behavior. A foreground run started with `--wait` continues after each answer.
Before any campaign work, the local runner checks the repositories named by the
admitted bundle and payload. One terminal confirmation can grant the declaration
on all of them. The operator can inspect full asks and export coding-agent answers
up to 1 MiB each, with a visible marker for longer text. Parsed reflection suggestions
remain in the run result even when no proposal can be made.

Run `agents/playbooks/gated-review-agent.dhall` over two repositories with
`--wait --no-confirm` as described in Concrete Steps. With `HEAD` both gates report
`passed` and `3 of 3 checks passed` without asking. With a branch missing in both
repositories, each gate parks in turn. In another terminal inspect each failure with
`shikigami local approvals show <REVIEW-ID>` and answer it with
`shikigami local approvals resolve <REVIEW-ID>`. The waiting command finishes after
the second answer without a manual resume.

This plan does not add a "campaign operator" agent. The Decision Log says why: once the
checks are declared, a passing `OnFailure` gate already continues without a model or a
second approval authority.


## Progress

- [x] M1 (2026-12-22): An approval ask names its run and visibly marks any truncation.
  `shikigami local approvals show <REVIEW-ID>` prints the stored prompt, context and run, plus
  matching artifacts after M2; `approvals pending` prints one bounded line per ask; both accept
  `--json`, and tests assert that no form prints the token. The core (951), agent (97) and
  PostgreSQL (574) suites pass.
- [x] M2 (2026-12-22): Run artifacts are kept. A collected answer is written whole to
  `final-message.md`; `shikigami local runs show <RUN-ID> --artifacts [--tools] [--out DIR]`
  lists or copies answers by step key and reads older envelopes; `approvals show` lists its
  item's answers; a run's result lists every parsed suggestion; a proposal without a grant is
  `skipped`, tested through the real local composition. Core 956, agent 105 and PostgreSQL 574
  tests pass.
- [x] M3 (2026-12-22): `shikigami agent run --wait` continues a parked run when another terminal
  answers. Beyond the fake-clock tests it was exercised with two processes and a scratch database
  on an output approval: it continued after an answer, printed one JSON result, showed only its
  own asks, and exited 3 at an expired deadline. Core 956, agent 113 and PostgreSQL 574 tests pass.
- [x] M4 (2026-12-22): Every repository is checked before the first step and granted with one
  answer. `shikigami local doctor --payload`, `grants add --payload` with repeated `--in`, and the
  start of a local playbook run share one enumeration and one set of checks; the bundle that was
  checked is the one journaled and run. In the two-repository fixture, with A granted by a scratch
  approvals file, doctor and an unattended run each exit 1, name B and leave no worktree; a terminal
  read the payload and the answer (a "no") separately. A "yes" was exercised only through the
  confirmation function in tests. Core 961, agent 121 and PostgreSQL 575 tests and the keiro gate pass.
- [x] M5 (2026-12-22): The `Gate` step. A bundle declares checks over earlier steps and the run asks
  only when one fails, or always. Coding steps verify their change list against Git and tool steps
  report every dropped byte, so incomplete evidence makes a gate ask. The schema change is published as
  shikigami-schema `0e69a1b` and both playbook surfaces are re-pinned;
  [ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md), the example
  campaign, the guide's "Gates" section and the review-as-gates section of M6 are written. Core 978, agent
  121 and PostgreSQL 575 tests, `api-baseline`, `kernel-fitness` and `keiro-gate api-baseline-v1` pass.
- [x] M6 (2026-12-22): Real use over `mori://shinzui/fsrs-hs` and `mori://shinzui/mina`, granted by the
  operator with one answer. With `HEAD` the run asked nothing; with a missing branch it asked twice in
  turn, and `--wait` continued after each answer. The guide shows the campaign review as gates.


## Surprises & Discoveries

- 2026-12-21. The current validator accepted a step named `../report` and a nested
  `FromStep` that reused an outer payload variable in a workspace. M2 must treat keys
  as data when exporting. M4 must check the same variable bindings as execution.
- 2026-12-21. The local tool runner retains 262,144 bytes per stream and journals a
  combined count of dropped bytes. A Git diff error currently looks like no changes,
  and a rename records only its destination. M5 needs evidence from the producers.
- 2026-12-21. The existing playbook tests already exercise the interpreter. The
  standalone agent-run Cabal target is gone and the published schema is a submodule.
  M2 extends the tests and M5 follows the current publication process.


- 2026-12-22. `shikigami-agent-test` was built without the threaded runtime, so under load a
  `waitForProcess` in one case blocked the thread that closes a fake vendor's input and the suite
  hung. It now links `-threaded`, as the other suites do.
- 2026-12-22. An empty change list could hide a repository's own Git settings
  (`status.showUntrackedFiles`, ignored submodules), a failed commit or a switched branch. The runner now
  overrides those settings, checks each Git command and requires the run's branch before it calls a
  change list verified. Files Git ignores remain invisible, which the guide states.
- 2026-12-22. The cli session tests flake in code this plan does not touch (FRIC-156).

## Decision Log

- Decision: No "campaign operator" agent is built, in this plan or as a follow-up it
  prepares for.
  Rationale: The proposal was a thin declaration with read-only tools that resolves an
  approval only when the gate passed and escalates everything else. After M5 a passing
  `OnFailure` gate does not ask, so that agent has nothing to resolve. What remains is exactly what it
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
  replays, with no separate verdict step. The meaning of an expectation never changes once
  shipped; a different meaning is a new alternative.
  Rationale: Checks consume only durable child results. M5 makes evidence completeness
  explicit before allowing automatic continuation. A different predicate on replay
  could skip a previously requested approval. The existing workflow labels suffice.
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

- Decision: A parked run continues by waiting (`shikigami agent run --wait`), not by having
  `approvals resolve` restart it.
  Rationale: Continuing a run needs the declaration file, the trust tier, the configuration
  overrides and the composed packs of the process that started it. The waiting process has
  all of them; `approvals resolve` has none and would have to rediscover each. Waiting is a
  loop in one command and changes no workflow. It is opt-in, so a script that expects the
  command to exit at an ask keeps working.
  Date: 2026-12-17

- Decision: Reflect proposals keep their mechanism. Parsed suggestions remain in the
  run result. Only an absent grant makes a grant refusal `skipped`. Other refusals
  remain failures. Preflight says before the run what will happen to proposals. No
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
  Rationale: These changes deliver operator benefits independently. The gate depends
  on M1 for readable asks and requires a coordinated schema release under
  [plan 147](147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md).
  Date: 2026-12-17

- Decision: A coding agent's attached skill still cannot read its own `references/` files
  (`mori://shinzui/kikan/okf/friction-log/concepts/FRIC-6`), and this plan does not fix it.
  Rationale: It cost one detour when the campaign was written (the files were inlined into
  the prompt with Dhall `as Text` imports), not work per repository. The fix is in how the
  runner hands a skill directory to the vendor tool and under which Baikai ceiling. That is
  a separate question from the operator's loop and deserves its own change.
  Date: 2026-12-17

- Decision: Check a single immutable bundle for a new local run and pass it into
  the existing `playbook-admission` step. Use journaled admission on recovery.
  Rationale: Reopening a mutable file after confirming grants could run different
  steps against repositories that were never checked.
  Date: 2026-12-21

- Decision: Keep the local tool capture limit of 256 KiB per stream. Require successful
  probes for text checks, exact matches for files, and a trailing slash for directories.
  Rationale: A larger interpreter limit cannot recover discarded bytes. A failed probe
  or a similarly named file cannot establish the promised check.
  Date: 2026-12-21

- Decision: A run whose `playbook-admission` is already journaled is not checked again and keeps
  its existing per-step confirmation.
  Rationale: It may have started before this check existed. Refusing its later steps for want of
  a terminal answer would fail a durable run that could still go on.
  Date: 2026-12-22

- Decision: `playbookRunChecks` takes a `PreflightHost` record and its result carries the repair
  command as well as the checks, the missing grants and the blockers.
  Rationale: Doctor and the run must print the same repair command, and four positional host
  arguments were easy to transpose.
  Date: 2026-12-22

- Decision: One `--placement` applies to every repository of a `grants add`; mixed placements
  take one command each.
  Rationale: A per-repository syntax would be a permanent option for a case one more command covers.
  Date: 2026-12-22

- Decision: Validation has one more error than planned, `AmbiguousStepKey`, and refuses two forms the
  plan did not name: a `NoNewLines` whose baseline is its own step, and a marker that spans lines.
  Rationale: The first compares a result with itself and the second matches no line, so both would
  always pass.
  Date: 2026-12-22

- Decision: `NoNewLines` looks for the marker in the line as printed and compares lines without
  surrounding whitespace.
  Rationale: A marker with a leading or trailing space would never match a trimmed line, and the
  check would pass on anything.
  Date: 2026-12-22

## Outcomes & Retrospective

All six milestones are done, and the two real runs behaved as Validation and Acceptance describes.

The passing run, `b7ec9a15-bd10-5517-8612-60ed4434abf8` (`"branch":"HEAD"`), took about half a minute,
printed no ask and was not resumed. Both gates, `each-repository.0.review` and `each-repository.1.review`,
have the outcome `passed` and the summary
`3 of 3 checks passed: improve changed only README.md; tree is clean; branch exists`, with every verdict in
the result. `runs show --artifacts --out` copied two answers, and repeating it changed neither.

The asking run, `cf83d0cc-bb7a-54f2-9883-0c497444f756` (`"branch":"refs/heads/no-such-branch"`), parked at
each gate in turn. `approvals pending` printed one line with `1 of 3 checks failed`, and `show` began:

```text
Gate each-repository.0.review: 1 of 3 checks failed.
FAILED  branch exists (branch): the command exited 1
passed  improve changed only README.md (improve)
passed  tree is clean (tree-after)

Continue after reviewing the change in mori://shinzui/fsrs-hs?
```

followed by the run id and the path of that repository's kept answer. With the operator's agreement the
implementing session answered both asks. Both gates ended `approved` with
`approved with 1 of 3 checks failed: branch exists`.

**Not exercised as written.** The refusal check with the gated declaration used an empty grant store,
not one holding only the first repository: a declaration with declared tools can be granted only by a
person on a terminal, and the operator was asked once. Doctor and the run each exited 1, named both
repositories, printed one repair command and opened no worktree. The case with one repository granted
passed in M4 with the `two-repo-review` declaration.

**Left behind.** Four worktrees under `~/.local/state/shikigami/worktrees/`, each on a run branch with one
README commit for the operator to keep or discard:

| Repository | Run | Branch | Commit |
|---|---|---|---|
| fsrs-hs | passing | `shikigami/gated-review/59014e6eccd3` | `5c39660` |
| fsrs-hs | asking | `shikigami/gated-review/d90dfeadbfa1` | `0cad89c` |
| mina | passing | `shikigami/gated-review/25a2bfd0cd3c` | `60f29ae` |
| mina | asking | `shikigami/gated-review/429666407b06` | `8bb51bd` |

**Friction.** FRIC-154 (the agent suite was not threaded) is resolved. FRIC-155 (the baseline reads the
index) is accepted: stage first. FRIC-156 (the cli session tests flake, and hung once) stays logged; its
cause is in the session bridge, outside this plan.

**Lessons.** Most of the work in the gate was not deciding checks but making the producers admit what they
did not know: an empty change list, an absent log and a cut stream had all looked like good news. That rule and
the closed expectation set are recorded in
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md); no other
decision here outlives the plan.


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
`pinPlaybook`. Validation rejects direct workspace references to observed
step output (`ObservedWorkspace`). Its outer-first lookup misses nested shadowing, and
`{{learnings}}` is also dynamic. M4 closes both gaps for campaign preflight.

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

A tool step journals `ToolRun { exit, stdout, stderr, droppedBytes, elapsedMs }` in
`shikigami-core/src/Shikigami/DeclaredTool/Workflow.hs`. The local producer is
`shikigami-core/local-host/Shikigami/DeclaredTool/Local.hs`. A coding-agent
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
prints `continue the run with shikigami agent run --resume`. `GrantDeclaration` confirms
one declaration on one repository and refuses unless standard input and output are both
terminals. The parser for these commands is in `shikigami-agent/src/Shikigami/Agent/Command.hs`.

`shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs` implements `shikigami agent run`.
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
`shikigami local doctor --agent <DECLARATION> --workspace <REPOSITORY>` checks one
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
  journaled `changes` is a bounded summary. M5 must establish that it covers both
  sides of renames and that collection succeeded.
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
`just api-baseline-pin playbook-bundle`. The `shikigami-local` and `shikigami agent run`
commands are *provisional*: an option keeps its name and meaning and new ones may be added.
[ADR-12](../adr/0012-a-declared-workflow-body-only-grows-behind-a-patch.md) and
[docs/workflow-versioning.md](../workflow-versioning.md) govern durable workflow bodies.

[ADR-144](../adr/0144-shikigami-schema-is-published-and-every-binary-answers-its-imports-from-the-embedded-copy.md)
requires the published schema commit, flake input and embedded copy to agree.
[ADR-145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md)
and [ADR-146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md)
route `shikigami agent run` and `shikigami local …` through the current parsers.
Use the existing local command groups and offline completers. Check both canonical
verbs and retained aliases. The provisional surface name `cli-shikigami-agent-run`
still exists even though the executable is now `shikigami`.

M1 changes the inbox adapter under `Agent/`. M4 changes the producer of the existing
`playbook-admission` step in `shikigami-core/src/Shikigami/Agent/Workflow.hs`.
Keep its label, position and result type. M2 and M5 extend child data additively.
Read old journal values with their original meanings. An older bundle cannot
contain `Gate`, so its approval sequence stays unchanged. A new gate either emits
nothing or uses the existing `playbook-<key>` acknowledgement path. No change to
the declared body in `domain/` is planned. Prove this with pre-change decoding,
replay tests and the durable workflow gate. If any retained result needs a different
interpretation or a declared step changes, apply the patch rules in
[workflow versioning](../workflow-versioning.md) before proceeding. Roll forward
once new journal data exists.


## Plan of Work

Work through the six milestones in order. Verify and commit each outcome with the
trailers in Concrete Steps. M5 also requires the separate schema publication commit.

### M1: Show the stored ask, its size and its run

This milestone lets a person inspect the stored ask without opening its token-bearing file.

In `shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs`, store the prompt up to
1 MiB (1,048,576 UTF-8 bytes). Keep the longest prefix ending at a character boundary
within that budget. Append a separate line `[cut at 1 MiB; N bytes omitted]` when
bytes were lost, counting the marker outside the content budget. Reuse this function
in M2. Store the original byte count as `promptBytes`. Decode older files with a
default for this field (the UTF-8 byte length of the stored prompt).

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
  `(N bytes; shikigami local approvals show <REVIEW-ID>)` when there is more. With `--json`
  it prints one JSON object per line with `reviewId`, `askedAt`, `deadline`, `promptBytes`,
  `firstLine` and `context`.
- A new verb `approvals show <REVIEW-ID> [--json]` prints the stored prompt with any
  cut marker, the context as indented JSON, the run id (through `approvalParent`), the line that resolves it and, once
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
prints all 9,000 characters and the run id. Cover a multibyte boundary, an older file,
an unavailable database, and an unknown review. Use the existing pending review id
completer on `show`. Never serialize `PendingApproval` directly to the terminal.

### M2: Keep coding-agent answers and parsed suggestions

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
step. Log the write failure and continue. This file never supplies workflow inputs.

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

-- | The artifacts of one run, sorted by key and kind, at most 2,000.
data ArtifactScope = WholeRun | ItemPrefix !Text
data ArtifactSelection = MessagesOnly | IncludeToolLogs

runArtifacts ::
  FilePath -> Map Text Value -> WorkflowId -> ArtifactScope -> ArtifactSelection ->
  IO (Either Text [RunArtifact])
```

Pass the state directory, generation-zero step index, run id, scope and selection. Reuse `runDetail` in
`shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs` to load the index.
Identify spawn entries for the exact run and generation, excluding result entries.
Use the same child-id grammar as `codingAgentChildId` and `declaredToolChildId`.
Export `safeName` from `Shikigami.CodingAgent.Local` only for locating existing
attempt directories. It collapses punctuation, so refuse ambiguous attempts when two
child ids map to the same directory. If a legacy attempt lacks `final-message.md`,
list its `envelope.json` as the source and extract the bounded answer on copy.
Never copy the envelope itself. Include `stdout.log` and `stderr-tool.log` only with
`--tools`. Filter by the requested item and kind before applying the 2,000-entry
limit. Make overflow explicit and refuse a partial export.

Wire `--artifacts [--tools] [--out DIR]` into both `shikigami local runs show <RUN-ID>`
and `shikigami local runs <RUN-ID>` in `shikigami-agent/src/Shikigami/Agent/Command.hs`.
List step key, kind, byte count and source path. With `--out` copy only final messages
and show the destination. Re-pin both help forms. For `approvals show` use the
associated run and the step in its context. An ask at `repos.2.register-review`
selects only `repos.2.`, never `repos.20.`. A top-level ask selects the run.

Treat every journal key as untrusted filename input. Preserve ordinary dotted keys
made of nonempty ASCII letter, digit, underscore or hyphen components up to 180 bytes
in total. For every other key use `~` followed by a fixed-length hex digest of the
exact UTF-8 key, then append `.md` in either case. Reject collisions including
case-insensitive aliases before writing. Anchor all writes to the opened destination
directory. Refuse symlinks and non-regular targets, create private files exclusively
and publish without replacing an existing entry. An existing regular file with
identical bytes is a successful retry. A difference is an error. Test traversal,
absolute names, long keys, aliases, symlinks, identical retries and different content.
Assert no file outside the destination was created or changed.

In `shikigami-core/src/Shikigami/Playbook/Run.hs` keep the originating step with each
parsed suggestion. Emit `"suggestions": [{"step": KEY, "text": TEXT}]` in the result
regardless of the proposal outcome. Preserve the existing order and text passed to
`propose`. Reflection parsing still uses the journaled message. If a long answer loses
its closing JSON, report it as unparsed and point the operator to its artifact.

In `shikigami-core/src/Shikigami/CodingAgent/Types.hs` add a distinct `MissingGrant Text`
alternative to `FailureReason` and update renderers and exhaustive matches. In
`shikigami-agent/src/Shikigami/Agent/Trust.hs` preserve that distinction at
`workspaceFor` only for `NoStoredGrant`. In `propose` only `Failed (MissingGrant reason)`
among grant failures becomes `{"outcome":"skipped","reason":reason}`. Preserve the
existing skip outside a Git repository. Operator refusal, capability mismatch, a broken
store and historical `TierRefused` values remain failures. Never parse diagnostic text.
Normal coding steps still stop on any refusal. Round-trip the new result and decode
a pre-change child failure unchanged. Update “Learnings and suggestions” in
`docs/user/playbooks.md` with these distinctions and the separate-worktree grant.

Extend the existing `runPureEff` interpreter tests in
`shikigami-core/test/Shikigami/PlaybookSpec.hs`. Factor their canned coding-agent,
tool, memory and acknowledgement handlers into a shared helper for M5. Capture the
requests and returned result. Register new test modules in the owning Cabal test
stanza and test entry point only if split out.

Acceptance uses temporary directories in the native test suites. Settle a Claude
envelope containing 40,000 characters and verify the file contains all 40,000 while
the journal contains 16,384. Exercise the 1 MiB cut and a failed write with envelope
fallback. Feed `runArtifacts` a synthetic index with five item prefixes and four
coding children per item, corresponding legacy envelopes, result keys, a tool and a
different run. Assert exactly twenty correct messages, four for one item, two extra
streams with `--tools`, and safe repeatable export. No historical run or personal
state directory is required. Run a reflection through the interpreter for missing
grant, other refusal and successful proposal. Check suggestion retention and distinct
outcomes, including a legacy failure. Test the actual refusal mapping in the agent
suite as well as the interpreter.


### M3: A parked run continues when its ask is answered

This milestone removes the `--resume` after every approval.

Add `--wait` to `shikigami agent run` (parser in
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
help text. Use `observeApprovalAssociations` and the current pending children to
filter inbox entries by this parent and review id before displaying or timing them.
Do not print the entire inbox. Distinguish a resolved file removed by the other
terminal from an unavailable inbox or failed journal lookup. Re-drive once on a
missing file and report an actionable error if still parked with no identifiable
ask. Bound sleeps by the remaining deadline and check expiry before the next drive.
Handle `--wait` before the existing JSON early return. Preserve `--json`'s
`--no-confirm` requirement and emit one final machine result. Reject `--wait`
with `--from-activity` or outside the local tier. A journal lookup error must
propagate through `foregroundChildren` instead of becoming `Map.empty`.

After `ResolveApproval` succeeds, explain that `--wait` continues automatically.
For manual recovery print the command from Idempotence and Recovery, substituting
the run id from `approvalParent` when known.

Keep the waiting loop testable without a database by giving it its effects as a value:

```haskell
-- | What the waiting loop needs from the world.
data Waiting = Waiting
  { now :: !(IO UTCTime),
    -- | Sleep for this many seconds.
    pause :: !(Int -> IO ()),
    -- | This run's open ask with the earliest deadline, if any.
    earliestAsk :: !(IO (Either Text (Maybe (Text, UTCTime)))),
    -- | Drive the pending children once; whether any of them finished.
    drive :: !(IO (Either Text Bool))
  }

data WaitOutcome
  = -- | A child finished: run the parent again.
    Progressed
  | -- | The named ask passed its deadline unanswered.
    AskExpired !Text
  | WaitFailed !Text

awaitAnswer :: Waiting -> IO WaitOutcome
```

Acceptance: unit tests in `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs` drive
`awaitAnswer` with a fake clock. A `drive` that answers true on its fourth call gives
`Progressed` after pauses of 2, 2 and 2 seconds; a `drive` that never answers gives
`AskExpired` with the review id once the fake clock passes the deadline, with pauses of 10
seconds after the first minute. Cover unrelated earlier deadlines, the removed-file
race, lookup failure and JSON output. Exercise the two-terminal path before M5 with
the existing `two-repo-review-agent.dhall` example on approved test repositories,
or a PostgreSQL fixture driving an `Approval` with a second resolver. Verify one ask
per item and no repeated completed steps. M6 repeats this with gates.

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
bundleRepositories :: Bundle -> Value -> Either [PlaybookError] [Text]

-- | Whether any step of the bundle, reachable from its main playbook, is a 'Reflect'.
bundleReflects :: Bundle -> Bool
```

Walk from the main playbook. Share the binding and rendering rules with
`itemsFor` and `runSteps` in `shikigami-core/src/Shikigami/Playbook/Run.hs`.
In `validateBundle` put the innermost binding first, as execution does with
`Map.union bound variables`. Reject workspaces naming an observed item, its fields,
`steps.*` or `learnings`. Track full reference names, including dotted bindings
and possible object fields. Reject ambiguous dynamic bindings that can override
a static name. A `FromStep` loop can then be visited once, retaining its static
outer bindings, even if the loop may be empty at execution. Refuse unresolvable
workspace placeholders before prompting. Keep the empty workspace for the run's
own repository. Preserve the established rendering of literal and payload items.
Test against `api-baseline/corpus/playbooks/keiro-modernization.dhall` using its
`repos` field. Compare the selected repositories with the targets captured by the
M2 interpreter helper for nested loops, sibling calls and duplicate selectors.

In `shikigami-agent/src/Shikigami/Agent/Preflight.hs`, add:

```haskell
-- | What will happen to a Reflect suggestion at the end of a run.
data ProposalDisposition
  = ProposedOnRunBranch !RepositoryId
  | CommittedInPlace !RepositoryId
  | KeptInReportOnly !Text
  | ProposalUnavailable !Text

data PlaybookReadiness = PlaybookReadiness
  { checks :: ![Check],
    missing :: ![LocalRepository],
    blockers :: ![Check],
    proposal :: !(Maybe ProposalDisposition)
  }

-- | The checks of every repository a playbook run will touch: selectable,
-- granted, and for an in-place grant a clean tree that no other run holds.
playbookRunChecks ::
  LocalApprovals -> GrantStore -> FilePath -> AgentDecl -> PinnedPlaybook -> Value ->
  Maybe RepositorySelector -> Maybe WorkflowId -> IO PlaybookReadiness
```

Select the run's own repository (explicit workspace or current checkout) and every
enumerated selector with `selectRepository`. Deduplicate by resolved repository
identity in first-use order. Keep enough typed detail from each check to distinguish
missing confirmations from hard failures. Populate `missing` only on `NoStoredGrant`
and `blockers` with all other failed checks. Factor the typed lookup out of
`grantCheck` and use `resolveGrant Unattended`. For in-place placement check the
clean tree, attached branch, resolvable HEAD and lock using the same functions as
`Shikigami.Workspace.Local.Worktree`. Export a nonmutating inspection function
there. Pass the run id for same-owner recovery and `Nothing` for doctor. Never
acquire a lock in doctor. Each failed check names its fix.

Compute the proposal disposition only when `bundleReflects` is true. If `pinned.repository` is absent, explain the existing no-repository skip.
When it is present, resolve the optional proposal target unattended. A missing grant
gives `KeptInReportOnly` with the grant command. A separate worktree gives
`ProposedOnRunBranch` and an in-place grant gives `CommittedInPlace`. Report other
resolution errors explicitly as `ProposalUnavailable Text`. This note predicts what
can happen if a suggestion is made. Never prompt for a proposal-only repository or
allow its absence to block the campaign. If it is also a required step target, the
ordinary checks still apply. Preserve execution-time checks for grants, cleanliness
and locks. Preflight cannot reserve a repository against concurrent changes.

In `shikigami-agent/src/Shikigami/Agent/Command/Doctor.hs`, add `--payload JSON|-` to
`DoctorOptions`. With it, and for each `--agent` whose behavior is a `Playbook`, print the
`playbookRunChecks` and, if applicable, one `note  proposals: …` line. Use the
same run workspace default as execution. Read the payload once with the existing
bounded payload reader. Without `--payload` keep the current doctor behavior.

In `shikigami-core/src/Shikigami/Trust/LocalOperator/Grant.hs`, add the batch
confirmation:

```haskell
-- | One request for one declaration on several repositories.
renderGrantRequests :: NonEmpty GrantRequest -> Text

data BatchGrantFailure = BatchGrantFailure
  { stored :: ![LocalGrant], failedTarget :: !(Maybe RepositoryId), reason :: !GrantRefusal }

-- | Show one request, and on a yes record and store one grant per
-- repository. A no grants nothing. A grant already stored for a repository
-- under the same placement is left as it is and is not asked for again.
confirmGrants ::
  (Text -> IO Bool) -> GrantStore -> (LocalGrant -> IO (Either Text ())) ->
  AgentDecl -> NonEmpty LocalRepository -> IO (Either BatchGrantFailure (NonEmpty LocalGrant))
```

`renderGrantRequests` prints what is common once (the coding agent, the tools, the
capabilities, the budget) and one line per repository with its checkout and placement. Each
grant is recorded as its own `authority.granted` event before it is stored, exactly as
`confirmGrant` does, so the action record and the grant store are unchanged in shape. If
recording or storing fails partway, report which repositories were granted; running the
command again asks only for the rest.

Update `grantParser` in `shikigami-agent/src/Shikigami/Agent/Command.hs` and the
handler in `shikigami-agent/src/Shikigami/Agent/Command/Local.hs`. Both `grants add`
and `grant` accept repeated `--in` and `--payload JSON|-`. Add explicit selectors to the
playbook's enumerated targets, deduplicate by identity and preserve the existing
single-target default without a payload. Require an explicit `--in` for an additional
run repository outside the payload. Reject a payload for a non-playbook or an empty
target set. Keep stdin and stdout on a terminal for confirmation. For `--payload -` on a terminal,
read one bounded line of JSON and require a separate answer after displaying the
request. Piped input cannot confirm a grant. Test refusal with piped input and a
successful separate answer from a terminal.
Keep existing site restrictions. Apply the current placement choice per repository
and honor file policy first. Never override a file refusal with a stored grant.
Prompt only for missing grants or explicitly requested placement changes. Return
partial-success details on a write failure, including the failed target.

In `shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs` use `runDurableAgent`
after resolving the journaled job and before composing the tier or opening any
worktree. Both `--resume` and an existing `--run-id` can recover a job. Inspect
the generation-zero step index for `playbook-admission` and propagate lookup errors.
For a local playbook without a recorded admission, use the job's effective payload
and workspace, even on an interrupted start. If `lookup-agent` has already resolved
the declaration, use that journaled value and refuse a conflicting declaration
before granting anything. Otherwise use the loaded declaration. Pin once from the
anchored bundle path supplied by `shikigami-core/src/Shikigami/Agent/Loader.hs`.
Run the checks above on that value. A hard failure stops before confirmation.
Unattended runs refuse missing grants and print a single repair command with
`--payload` and the necessary `--in`. With a terminal, confirm the missing set once,
then recheck all targets using the same pin. Refusal or any remaining failure
stops the run before campaign work. Send diagnostics to stderr in JSON mode.

Add a process-local bundle loader to `AgentRunHooks` in
`shikigami-core/src/Shikigami/Agent/Workflow.hs` taking the workflow id and then
the same argument and result as `pinPlaybook`.
Have `defaultAgentRunHooks` ignore the id and call the existing loader and update any explicit constructors.
Inside the existing `playbook-admission` step invoke that loader. For this local
run supply the checked value only for the matching root job and bundle path.
Fail closed on a mismatched root path. Scope this override to the root, keeping
unrelated workflows on their normal loaders. A recorded admission always replays
from the journal without reading today's bundle or rechecking fresh-tree conditions.
Keep the tier's per-use authorization, using unattended lookup after preflight so a
revocation fails at use instead of triggering another confirmation. Do the same for
optional proposals. Preserve current behavior for other tiers and non-playbooks.

Update `docs/user/playbooks.md` ("Running one") and `docs/user/local-operator.md` where
they describe granting. Say there that a campaign-specific readiness condition, such as a
vendored kit being current, is a `Tool` step at the top of the main playbook: it must exit
0, so the run ends before the first repository when the condition does not hold.

Acceptance covers an outer `FromPayload "repos"` binding named `repo` shadowed
by an inner `FromStep` also named `repo`. A child workspace `{{repo}}` must be
refused before confirmation. Cover dotted fields and `{{learnings}}` too. In the
PostgreSQL tests at `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`
change the source bundle from target A to target B after checking A. Assert the
journal contains A, only A executes, and replay after deleting the source still
uses A. Check recovery with both invocation forms and an interrupted start before
admission. Verify that a pre-change journal replays without new effects.

Use a temporary state directory and three temporary Git repositories. One yes
stores three grants, a no stores none, and a retry after failure on the third asks
only for that target. Test duplicate selectors, a conflicting file policy, a dirty
or locked in-place checkout, and a run repository outside the payload. In the
following commands set `A` and `B` to the absolute paths of two fixture repositories.
Use a ready local host and a new state directory outside both repositories.
Confirm the grant on A only. The doctor and run commands
must each exit 1, identify B and leave no campaign step or worktree for this invocation.

```bash
fixture_state=$(mktemp -d)
shikigami local grants add agents/playbooks/two-repo-review-agent.dhall \
  --in "$A" --placement separate-worktree --set "trust.local_operator.state_dir=$fixture_state"
payload=$(jq -cn --arg a "$A" --arg b "$B" '{repositories:[$a,$b],focus:"x"}')
shikigami local doctor --agent-only --agent agents/playbooks/two-repo-review-agent.dhall \
  --workspace "$A" --payload "$payload" --set "trust.local_operator.state_dir=$fixture_state"
shikigami agent run --set trust.tier=local-operator --no-confirm \
  --agent agents/playbooks/two-repo-review-agent.dhall --workspace "$A" \
  --payload "$payload" --set "trust.local_operator.state_dir=$fixture_state"
```


### M5: The Gate step

This milestone replaces hand checks with a gate. First prove the real local producers
and the pure interpreter agree about missing and incomplete evidence. Then publish
the stable schema as described in Concrete Steps. `schema/` is already a submodule of
`mori://shinzui/shikigami-schema`. Its `Playbook.dhall` is the source of the union
(artifact-level URI pending). Coordinate the schema commit and the parent update
under [the publication guide](../architecture/schema-publication.md).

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
- `StdoutEmpty` requires exit zero and blank standard output.
- `OutputLacks needles` requires exit zero and no literal needle in either stream.
- `NoNewLines { baseline, marker }` requires exit zero from both probes. Compare the
  two streams as separate sequences of lines, trim surrounding whitespace and
  ignore blank lines. Every current line containing the literal marker must occur
  in the baseline set. An empty marker selects all nonblank lines. A campaign
  whose scanner uses nonzero exits for known findings must wrap it in a declared
  command that distinguishes a complete report from a failed scan. Only the
  former may be normalized to exit zero. Never discard all failures with `|| true`.
- `ChangesWithin allowed` requires a complete list of changed repository-relative
  paths. An entry without a trailing slash matches exactly, so `README.md.bak`
  fails `README.md`. An entry such as `mori/` matches descendants only, so
  `mori-old/x` fails. Compare case-sensitively without filesystem lookups.
  A verified empty diff passes. Validate a nonempty allowlist of relative paths
  without empty, `.` or `..` components, apart from the final directory slash.

Needles, markers and allowed paths are literal text. Reject empty needle lists
and empty needles. The gate prompt is a template. Use `Probe` or `ProbeIn` to
take a nonzero exit to a gate. A failed `Tool` or `ToolIn` still stops immediately.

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
  | InvalidExpectation !Text !Text !Text
```

`validateBundle` reports them, naming the playbook, gate and offending step or
argument. Validate the baseline as well as the primary source. An empty
`OnFailure` gate is invalid. `Always` may have no checks. Reject ambiguous expanded
step keys for gated bundles before evaluating facts. Dotted paths and the runner's
lossy `safeName` can otherwise make two steps appear to share evidence. For gated
bundles reserve dots for generated separators, reject reserved child delimiters and
check collisions between synthesized paths and attempt names before reuse. Keep
legacy ungated bundles loadable.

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
  | UnavailableFacts !Text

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

`evaluateCheck` fails with a bounded reason for absent, unavailable or wrong-kind
facts, a cut stream or omitted paths, including on the baseline. Even `ExitZero`
requires complete capture. Quote at most five offending lines or paths within 512
characters. Build one baseline set per comparison. Never reopen logs, Git or the
worktree from a gate or during replay.

In `shikigami-core/local-host/Shikigami/DeclaredTool/Local.hs` retain the existing
262,144-byte limit per stream. In the interpreter construct `Cut` whenever `ToolRun.droppedBytes > 0`
or either encoded stream exceeds that limit. The count covers both streams. Do
not infer completeness from the retained text length alone. A missing or unreadable
capture must fail settlement as `ToolFailed` instead of synthesizing an empty
stream. Detect oversized logs before slicing. Conservatively reject lossy decoding
as incomplete, including replacement characters from the existing lenient decoder.
Retain normal failure handling for timeouts or a command that never ran.

In `shikigami-core/local-host/Shikigami/CodingAgent/Local.hs` require a verified
starting HEAD at admission and check staging, commit and final HEAD results.
Measure the committed delta from that step's base with Git's NUL-delimited
`diff --no-renames --name-status -z <base>..HEAD --`. Read raw bytes without
`gitIn`'s trimming, decode paths strictly and reject malformed records. A rename
becomes a deletion and an addition, so both paths count toward the existing
200-file limit. Verify the final worktree is clean before claiming a complete
delta. A failure before launch remains a step failure. After launch, preserve
uncertainty about the change set for the gate.

Add `changeEvidence :: Maybe ChangeEvidence` to `CompletedRun` in
`shikigami-core/src/Shikigami/CodingAgent/Types.hs`, with `VerifiedDelta` and
`UnverifiedDelta Text` for a bounded diagnostic. A missing field decodes as
`Nothing` for old results. Preserve their displayed summaries. Only verified
deltas can supply `ChangeFacts`. An unavailable diff, parse error or unsettled
worktree yields `UnavailableFacts` even when the summary lists zero files.
Update constructors, tests and consumers. Do not claim a commit succeeded on a
failed write. Keep the existing stop behavior for failed coding steps and avoid
reporting an unverified proposal as successful. Prove compatibility with a
pre-change completed child and a journaled admission without a gate.

In `shikigami-core/src/Shikigami/Playbook/Run.hs`, add `facts :: Map Text StepFacts` to
`Carried`. The `probe` and `declaredTool` branches insert `ToolFacts` from the `ToolRun`
they already hold, and the coding-agent branch inserts `ChangeFacts` from
`CompletedRun.changes` and its evidence flag. The `Gate` case looks facts up by `prefix <> step`, the rule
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

Extend the shared M2 tests in `shikigami-core/test/Shikigami/PlaybookSpec.hs`.
Exercise all five expectations and each validation error. A pass sends no
acknowledgement. A failed check sends exactly one, with the gate header followed
by failed checks first and all verdicts in context. `Always` sends one even on
success. Decline and timeout stop the run. Include the danwa example with two
existing `✗` lines on stderr, a changed header, then a third failure named in
the reason. Test a nonzero primary or baseline exit, missing facts, incorrect
kinds, omitted paths and an ambiguous key. Retain structured per-check verdicts
in the step result for passing, approved, declined and timed-out gates. Keep
the summary concise and ensure the local report's existing 1 MiB truncation
marker is visible if the full result exceeds that limit.

In `shikigami-core/test/Shikigami/CodingAgentSpec.hs` and
`shikigami-core/test/Shikigami/LocalHostSpec.hs` exercise settlement with temporary Git
repositories and real captured streams. Verify the exact byte boundary, one
dropped byte with a forbidden suffix, missing logs, an invalid diff base,
a rename from an unapproved path into `mori/`, a similarly named file, a
filename containing a tab, an empty verified delta and 201 paths. Feed the
serialized and decoded child outcomes to the gate. Only complete matching
evidence may continue. Repeat after changing the files and confirm identical
verdicts. Register new modules in `shikigami-core/shikigami-core.cabal`
and `shikigami-core/test/Main.hs` as appropriate.

Add the example campaign: `agents/playbooks/gated-review.dhall` and
`agents/playbooks/gated-review-agent.dhall`, modeled on `two-repo-review`. For each
repository of `run.repositories` it runs one coding agent (`improve`, told to make one
unclear sentence of `README.md` clearer and to change no other file), probes
`git status --porcelain` (`tree-after`) and
`git rev-parse --verify --quiet {{run.branch}}` (`branch`), then gates on
`ChangesWithin [ "README.md" ]` for `improve`, `StdoutEmpty` for `tree-after` and
`ExitZero` for `branch`. The task names one file that every repository has, because a
check's allowed paths are literal text and the example must hold for repositories with
different layouts. The `branch` probe exists so that a payload can make a check fail
without depending on what a model does. Its agent declares `git` as a declared tool with
those two argument patterns. Follow `agents/playbooks/build-repair-agent.dhall`
for the required principal identity and CLI tool declaration. Use `ProbeIn` for
both probes with the same workspace as `improve`. Copy the bundle to
`api-baseline/corpus/playbooks/gated-review.dhall` and adjust the relative schema
import to `../../../schema/Playbook.dhall`. Check both the local and pinned
playbook corpora as described below.

Write `docs/adr/` a new record, "A gate decides by declared checks and asks only when one
fails", following ADR.md beside the exec-plan skill for the handle and format this
repository uses. It records the closed expectation set and its escape hatch, the
fail-closed rule, that a verdict is a pure function of journaled results, that grants stay
a person's confirmation, and that no operator agent holds approval authority. Update
`docs/user/playbooks.md` (a "Gates" section and the step list),
`docs/capabilities/declared-playbooks.md`, and
[ADR-128](../adr/0128-playbooks-are-the-default-extension-mechanism.md)'s step list by a
dated note that points to the new record.

Acceptance: the tests above pass; `shikigami local playbook validate
agents/playbooks/gated-review.dhall` prints a tree whose gate line reads
`gate, asks on failure: 3 checks`; a bundle with an empty `OnFailure` gate is refused with a message
naming the gate; both playbook surfaces pass after the reviewed re-pin,
`just schema-pin-check`
passes on the committed parent, and `just keiro-gate api-baseline-v1` passes.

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
`NoNewLines { baseline = "refs-before", marker = "✗" }` on `refs-after`. Use the
same validated scanner wrapper for both if existing broken references yield a
nonzero exit. Keep the strict Keiro validation step before registration. Explain which
checks stay with a campaign-owned command (the stable-id comparison and the deleted-line
count), and that a pilot run can use `ask = P.Ask.Always` to review every verdict before
the waves switch to `OnFailure`; that switch is a bundle edit and needs no new grant. This
plan does not edit the campaign in `mori://shinzui/kikan`; its owners adopt the gates when
they next run it.

Acceptance is the two real runs, as described under Validation and Acceptance.


## Concrete Steps

Work from the repository root in the project's development shell. Initialize a fresh
checkout with `git submodule update --init`. For live commands use a migrated local
PostgreSQL database with `PG_CONNECTION_STRING` configured. Run the focused tests
during development, then the affected suites, including PostgreSQL for M1, M3,
M4 and M5. Require actual passing cases in the output, not a zero-match filter.

```bash
cabal build shikigami-core shikigami-agent
cabal test shikigami-core-test --test-options='-p playbook'
cabal test shikigami-core-test shikigami-agent-test
cabal test shikigami-core-postgres-test
```

After CLI or schema edits build the current executables and refresh the development
links. Run this before using the example commands in each terminal.

```bash
cabal build api-baseline shikigami shikigami-admin shikigami-local shikigami-agent-launch \
  shikigami-machine-admin shikigami-machine shikigami-core kikan-shikigami-binding
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
shikigami agent run --help
shikigami local runs show --help
just api-baseline
```

Inspect the help and completion for changed verbs and options. Review the reported
differences before re-pinning only the affected surfaces. The two CLI pins below
apply to the local verbs and agent run respectively. Re-run the check after each
milestone and require no unexplained changes.

```bash
just api-baseline-pin cli-shikigami-local
just api-baseline-pin cli-shikigami-agent-run
git diff -- api-baseline
just api-baseline
```

For M5 first test the schema edit with the local Haskell changes and corpus. The
baseline reports semantic hash changes for `playbook-bundle` and
`playbook-bundle-pinned`. Review the schema diff for additive changes and require
both corpora to load. No schema pin is appropriate for a broken corpus. Publish the
reviewed schema commit on its main branch first, following the two-commit process
in [schema publication](../architecture/schema-publication.md). Use the plan and
intention trailers below, qualifying the parent plan with its canonical
`mori://shinzui/shikigami/plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts`
URI in the schema repository. Read the published commit with `git -C schema rev-parse HEAD`.
Set `shikigami-schema-src` in `flake.nix` and `embeddedCommit` in
`shikigami-core/src/Shikigami/Schema/Embedded.hs` to that commit. Refresh `flake.lock` and rebuild the binaries with those
changes before checking the embedded schema.

```bash
nix flake lock
git add schema flake.nix flake.lock shikigami-core/src/Shikigami/Schema/Embedded.hs
cabal build api-baseline shikigami shikigami-local
just cli-bin
just api-baseline-pin playbook-bundle
git diff -- api-baseline/surfaces.dhall
just api-baseline
just keiro-gate api-baseline-v1
```

The pin command currently replaces every occurrence of the old hash. Verify both
playbook entries changed together and no unrelated pin changed. If the pinned
surface still differs, review it and run `just api-baseline-pin playbook-bundle-pinned`,
then repeat `just api-baseline`. Commit the gitlink, both other references, tests, implementation, reviewed pins and docs
together here. Run `just schema-pin-check` after committing because it reads the
gitlink from `HEAD`. Require agreement with published main before marking M5 done.

Check the example bundle (M5):

```bash
shikigami local playbook validate agents/playbooks/gated-review.dhall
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
shikigami local grants add agents/playbooks/gated-review-agent.dhall \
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

In the same environment, check the same workspace the run will use and start it:

```bash
shikigami local doctor --agent-only --agent agents/playbooks/gated-review-agent.dhall \
  --workspace mori://shinzui/fsrs-hs \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"HEAD"}'

shikigami agent run --set trust.tier=local-operator --no-confirm --wait \
  --agent agents/playbooks/gated-review-agent.dhall --workspace mori://shinzui/fsrs-hs \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"HEAD"}'
```

After checking the passing result, verify that `refs/heads/no-such-branch` is absent
in both repositories and run the asking case. Substitute the chosen repositories
consistently in all three commands and this one.

```bash
shikigami agent run --set trust.tier=local-operator --no-confirm --wait \
  --agent agents/playbooks/gated-review-agent.dhall --workspace mori://shinzui/fsrs-hs \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"refs/heads/no-such-branch"}'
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

The passing run. With both repositories granted, the `shikigami agent run … --wait` command
of Concrete Steps, with `"branch":"HEAD"`, runs to the end without printing an ask and
without being resumed. Its report, whose path the command prints as `report  …`, holds in
its result's `steps` array a record per gate with all three check verdicts.
The following excerpt shows the required summary fields for the first one.

```json
{
  "key": "each-repository.0.review",
  "outcome": "passed",
  "summary": "3 of 3 checks passed: improve changed only README.md; tree is clean; branch exists"
}
```

Set `run_id` to the passing run id. Export into a fresh directory, then repeat
the command with the same directory.

```bash
out=$(mktemp -d)
shikigami local runs show "$run_id" --artifacts --out "$out"
shikigami local runs show "$run_id" --artifacts --out "$out"
```

Both listings identify `each-repository.0.improve` and `each-repository.1.improve`.
Exactly two Markdown files hold the bounded answers and the retry changes neither.

The asking run. The same command with `"branch":"refs/heads/no-such-branch"` parks at the
first repository's gate and prints the ask with `waiting; answer from another terminal`.
In another terminal run `pending`, set `review_id` to this run’s displayed id
and inspect the request. Repeat with the new id at the second gate.

```bash
shikigami local approvals pending
shikigami local approvals show "$review_id"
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
`shikigami local approvals resolve "$review_id"`, the waiting run continues by itself, parks
again at the second repository's gate, and after that ask is resolved finishes with both
gates reported with the outcome `approved` and the summary
`approved with 1 of 3 checks failed: branch exists`.

The refusal. Repeat the M4 isolated-store check with the gated declaration,
the two M6 selectors and the passing payload. Use a new `fixture_state` for all
three commands, grant only the first target there and keep `--no-confirm` on the
run. Verify a `FAIL` naming the other repository, a usable repair command and no
campaign steps. Leave existing operator grants alone.

Each gate records every verdict in the result and, when it asks, in its context.
No command prints a token. The M6 reports must contain all verdicts. Test the
separate report truncation marker in `shikigami-core/src/Shikigami/Output/Local.hs`
for oversized results. The prompt and final-message content budgets are 1 MiB each
plus any marker. Tool streams retain 256 KiB each and a dropped byte fails a check.
Artifacts are limited to 2,000 entries per listing. Preflight traverses observed
loops once and deduplicates resolved repositories.

Proposed additional scope, not required for acceptance: running the next Kikan campaign
with gates. It belongs to that campaign's owners and plan.


## Idempotence and Recovery

An inbox file written by an older binary still reads (its
prompt is simply the cut one it stored), and one written by the new binary is read by an
older binary, which ignores the unknown field. `final-message.md` is written with a
rename, so a crash leaves either no file or a whole one; `runs --artifacts` falls back to
the envelope when the file is absent. `runs --artifacts --out DIR` can be repeated: it
skips a file that already holds the same bytes and refuses to overwrite one that differs.

`shikigami local grants add` with several repositories can be repeated: a repository already
granted under the same placement is reported and not asked for again. A no stores nothing.
To undo a grant, `shikigami local grants revoke <DIGEST>`.

If the waiting process exits while parked, use the same declaration, tier and
configuration to resume. Set `agent` and `run_id` to the original declaration path
and run id. Omit `--wait` to exit at the next ask. The next invocation picks up an
answer given while no process was waiting.

```bash
shikigami agent run --set trust.tier=local-operator --agent "$agent" --resume "$run_id" --wait
```

If the edited schema fails to load an existing corpus example, fix it before
publishing. If publication succeeds but the parent change fails, leave the
published commit available and resume the coordinated update. Never rewrite
published history. Roll forward once a run journals `MissingGrant`, a new gate
or other data that the previous binary cannot decode. Verify old journals with
the new reader before deploying.

M6 leaves separate worktrees. Record each path and run branch from the action
record. If discarding a test run, first verify its worktree is clean, review any
commits to retain and remove only that run's worktree with `git worktree remove`
before deleting its branch. Leave unrelated grants and checkouts intact.


## Interfaces and Dependencies

No new library is needed. The work uses `dhall`, `aeson`, `effectful`, `keiro` and `tasty`
as the touched modules already do.

Public surfaces this plan changes, each additively, with the owner recorded in
`api-baseline/surfaces.dhall`:

- `playbook-bundle` and `playbook-bundle-pinned` (stable):
  `schema/Playbook.dhall` gains `Expectation`, `Check`, `Ask`,
  the `Gate` alternative of `Step` and the `gate` helper. Nothing is removed or renamed.
- `cli-shikigami-local` (provisional): new verb `approvals show`; new options
  `approvals pending --json`, `runs --artifacts`, `runs --out`, `runs --tools`,
  `doctor --payload`, `grants add --payload` and repeated `--in`. Keep the
  `grant` and `runs <RUN-ID>` aliases aligned with `grants add` and `runs show`.
- `cli-shikigami-agent-run` (provisional): new option `--wait`.

The declared workflow shape in `domain/`, the agent declaration, the local
approvals schema and the grant store format stay unchanged. Old coding-agent
child JSON must decode after adding the missing-grant reason and optional change
evidence. Keep local-host IO outside the pure interpreter.

Modules and the names that must exist at the end:

- `Shikigami.Playbook` (`shikigami-core/src/Shikigami/Playbook.hs`): `Expectation (..)`,
  `Check (..)`, `Ask (..)`, the `Gate` constructor, `bundleRepositories`, `bundleReflects`,
  and the `PlaybookError` constructors `EmptyGate`, `UnknownCheckStep`,
  `CheckKindMismatch` and `InvalidExpectation`.
- `Shikigami.Playbook.Gate` (new, pure): `StepFacts (..)`, `OutputCut (..)`,
  `CheckVerdict (..)`, `CheckResult (..)`, `GateVerdict (..)`, `evaluateCheck`,
  `evaluateGate`, `renderGateVerdict`, `gateContext`. If `just kernel-fitness` or the
  exposed-module check reports the new module, follow its message: a module only the
  interpreter and tests import stays internal.
- `Shikigami.Playbook.Run`: the `Gate` case, `Carried.facts`, `suggestions` in the result,
  `skipped` proposals.
- `Shikigami.Approval.Observation`: `approvalParent`.
- `Shikigami.Agent.Approval.LocalInbox`: `PendingApproval.promptBytes` and the 1 MiB bound.
- `Shikigami.Agent.Workflow`: a process-local loader on `AgentRunHooks` for the
  existing admission step.
- `Shikigami.CodingAgent.Types`: `MissingGrant`, `ChangeEvidence` and
  `CompletedRun.changeEvidence`.
- `Shikigami.CodingAgent.Local`: `fullFinalMessage`, `safeName` exported, and
  `final-message.md` written at settle.
- `Shikigami.Trust.LocalOperator.Grant`: `renderGrantRequests`, `BatchGrantFailure (..)`, `confirmGrants`.
- `Shikigami.Agent.Preflight`: `ProposalDisposition (..)`, `PlaybookReadiness (..)`, `playbookRunChecks`.
- `Shikigami.Agent.Command.Artifacts` (new): `RunArtifact (..)`, `ArtifactKind (..)`,
  `runArtifacts`.
- `Shikigami.Agent.Command.AgentRun`: `ParkBehavior (..)`.

Keep the gate in the shared interpreter. It asks through the existing
`Acknowledgement` capability, so other trust tiers retain their configured channel.
The inbox, terminal confirmation, preflight and artifact files belong to the
local operator. Preserve the command routing established by
[MasterPlan 24](../masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md).


## Revision note

2026-12-21. Applied the review to prevent automatic approval on incomplete evidence,
check the exact admitted bundle, contain artifact exports and distinguish missing
grants from failures. Updated CLI and schema publication steps, reused the existing
test harness and aligned acceptance with two sequential asks.
