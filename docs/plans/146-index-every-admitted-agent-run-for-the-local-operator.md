---
id: 146
slug: index-every-admitted-agent-run-for-the-local-operator
title: "Index every admitted agent run for the local operator"
kind: exec-plan
created_at: 2026-12-16T11:00:35Z
intention: "intention_01m9z85majezdrg5qpx3xwh52j"
provenance:
  created_by:
    model: "claude-opus-5-5"
    harness: "claude-code"
    at: 2026-12-16T11:00:35Z
---

# Index every admitted agent run for the local operator

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An operator who runs routine agents on a schedule needs to answer three questions without
knowing any internal identifier: what ran, what is running now, and what each run did.
Today no single command answers them. `shikigami-local runs` exists, but it reconstructs its
list from the most recent 1000 action-record events of any kind, so a few busy runs push
older runs out of the list and the list can undercount a run's decisions. It shows Keiro's
raw workflow status rather than the run lifecycle that `runs show` and the HTTP API report.
The HTTP `GET /agents/{agentName}/runs` lists only HTTP acceptance receipts, so it misses
scheduled, stream, event and delegated runs.

After this plan, `shikigami-local runs` lists every run the agent-run workflow admitted,
newest first, whatever started it. Each row shows the agent, how the run was started
(`schedule`, `operator`, `stream`, `event` or `delegation`), when it started and ended, and
its lifecycle as the shared status classifier reports it. A running run that is waiting on a
durable wait (an approval, an input or a timer) is shown as parked. Each row also shows how
many tool and output decisions were allowed or refused, and where the run's report went. The
list pages with an explicit cursor, filters by agent, and prints one JSON document with
`--json`. When approval asks are waiting in the local inbox, the list ends with a line that
counts them and names the command that shows them.

The same listing is a public read in `shikigami-core`, `Shikigami.AgentRun.Index`. A later
Shikigami console, or an HTTP route, can serve that read without a second model of what a
run is. This plan builds the read and the command. The console and any HTTP route are
separate work.

To see it working: run a routine agent twice and a coding agent that stops at an approval,
then run `shikigami-local runs`. Three rows appear, two `succeeded` and one
`running (parked)`, followed by `1 approval ask waiting: shikigami-local approvals pending`.


## Progress

- [ ] Milestone 1: `Shikigami.AgentRun.Index.readRunIndex` returns pages of admitted runs, newest first, with status, decision tallies and report locations. A new `RunIndex` group in `shikigami-core-postgres-test` passes, and a seeded 10,000-run measurement is recorded.
- [ ] Milestone 2: `shikigami-local runs` lists from the index with `--agent`, `--after` and `--json` and counts waiting approval asks. The API baseline is re-pinned, the user documents are updated, and a real local trial shows succeeded and parked runs.


## Surprises & Discoveries

(None yet.)


## Decision Log

- Decision: The index lists runs from the `run.admitted` entries of the action record
  (`shikigami.action_record`), not from Keiro's workflow table and not from a new
  projection table.
  Rationale: The action record is Shikigami's own table, so a query over it respects Keiro's
  rule that an application must not read Keiro's private tables
  (`mori://shinzui/keiro/okf/adrs/concepts/ADR-28`). Every agent run writes `run.admitted`
  in its `record-admission` step, whatever started it. The table already has an index on
  `(kind, seq)` for newest-first keyset paging. Keiro's own `listWorkflowInstances` orders by
  `(workflow_name, workflow_id)`, and an agent-run workflow id is a hash, so that order is not
  chronological. A projection table would add a writer, a migration and a recovery story
  before anyone has used the index.
  Date: 2026-12-16

- Decision: Each row's lifecycle comes from the existing `gatherRunFacts` and `classifyRun`
  in `Shikigami.AgentRun.Status`, read live for every row of a page. The page size is
  limited to 100.
  Rationale: [ADR 0049](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md)
  keeps one classification, shared by HTTP and operator output, and the index must show the
  same lifecycle, timestamps and failure reason as `runs show`. The action record alone
  cannot provide terminal status for every run. A cancelled run and a run whose workflow
  failed never reach `record-finish`. `recordFinish` only logs when its append fails, so a
  finished run can lack `run.finished`. Its `detail` is also a different text from the
  classifier's bounded reason. ADR 0049 rejected live per-row joins for the public HTTP
  history resource, which serves remote callers at any rate. This is a bounded local
  operator page, and Milestone 1 measures its cost. If a console later needs a cheaper page,
  the first step is a hybrid: rows with `run.finished` skip the live read, keeping the
  classifier's text by storing it at finish. A projection would be the step after that.
  Date: 2026-12-16

- Decision: Out of scope are runs that never reached admission (HTTP-accepted runs not yet
  started, dead-lettered jobs and drain refusals), Danwa conversations, the database-free
  `shikigami-agent-run` file record, attribution of a pending approval ask to its run, and
  any HTTP route or browser console.
  Rationale: Pre-admission outcomes already have a home in the HTTP acceptance index. A
  conversation is a separate workflow with one session per epoch. A local inbox ask file
  does not name its run, and its review id is a one-way hash (`reviewRequestIdFor` in
  `shikigami-core/src/Shikigami/Agent/Approval.hs`), so linking needs a change to the
  approval notifier that this plan does not make. The waiting-ask count gives the operator
  the fact without the link. An HTTP route's transport and authority belong to the console
  plan.
  Date: 2026-12-16

- Decision: No migration. Filtering by agent uses the existing `action_record_kind` index
  plus a row filter.
  Rationale: A local installation holds thousands of admitted runs, not millions. Milestone
  1 measures a filtered page over 10,000 seeded runs. A partial index on `(agent, seq) WHERE
  kind = 'run.admitted'` is added only if that page takes longer than 50 ms before status
  reads. That outcome would be recorded here as a revision.
  Date: 2026-12-16

- Decision: `--limit` keeps its name and its default of 20 but refuses values above 100. The
  refusal names `--after` for further pages.
  Rationale: The `cli-shikigami-local` surface is provisional, and its rule keeps an option's
  name and meaning. A bound is required for the per-row status reads. A clear refusal is
  more honest than silently clamping.
  Date: 2026-12-16


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

Shikigami runs each agent run as a durable workflow. A durable workflow is a function whose
every side-effecting step is journaled by the Keiro library, so a restarted process replays
the journal and continues where it stopped. The agent-run workflow body is
`shikigami-core/src/Shikigami/Agent/Workflow.hs`. Its id is derived from the run job's
idempotency key by hashing, so ids are stable but not ordered by time. The workflow name is
`agentRunWorkflowName` in `shikigami-core/src/Shikigami/Agent/Workflow/Name.hs`. This plan
changes no workflow body, so the deploy-safety rules in `docs/workflow-versioning.md` and
`just keiro-gate` are not involved.

Three libraries hold a run's state, and none of them can answer "what happened to this run"
alone. Keiro holds the workflow instance (status `running`, `suspended`, `completed`,
`failed` or `cancelled`, plus timestamps) and the step journal. Kioku holds the run's
session (summary, error). Shikigami holds its own tables, two of which matter here.

The **action record** is the table `shikigami.action_record`, created by
`shikigami-migrations/sql-migrations/0050-action-record.sql`, with columns `seq` (an
increasing identity), `at`, `run_id`, `principal`, `tier`, `agent`, `kind` and a JSON
`payload`. It is append-only and has indexes on `(run_id, seq)` and `(kind, seq)`. Its
Haskell port is `shikigami-core/src/Shikigami/Record.hs` (`RecordEvent`, `readRecord`,
`postgresRecord`). The agent-run workflow appends these kinds, built in
`shikigami-core/src/Shikigami/Agent/RunRecord.hs`:

- `run.admitted`, in the `record-admission` step before the behavior runs. Its payload holds
  `trigger` (`schedule`, `stream`, `event`, `delegation` or `operator`), `idempotencyKey`,
  `declarationDigest`, `root`, `timeoutSeconds`, `lifecycle` (the directory's answer) and
  `outputs`. The row's `agent` and `principal` columns are set because the workflow scopes
  its authority to the run (see `scopeToRun` in `Workflow.hs`).
- `run.finished`, in the `record-finish` step, with `outcome` `completed` or `failed`.
- `output.delivered`, one per delivered output, with a `location` such as a report's file
  path.

The authority appends `authority.decided` for every allowed or refused action, with a
`decision` field (`allowed` or another value). A step body can run more than once if the
process dies between the append and the journal commit. So the record can hold two
`run.admitted` entries for one run, and the index must keep only the first one.

**Run status** is derived in `shikigami-core/src/Shikigami/AgentRun/Status.hs`.
`gatherRunFacts store agent runId` reads the HTTP acceptance ledger row (if any), the Keiro
instance and the steps `ingest-job`, `open-session`, `record` and `complete` through Keiro's
exported reads. It also reads the Kioku session, repository evidence and any drain refusal.
`classifyRun` turns those facts into `RunStatusView`, whose `lifecycle` is `Accepted`,
`Running`, `Succeeded`, `Failed` or `Cancelled`. A suspended instance is `Running`.
`deriveRunStatus` composes the two. A read failure is `RunStatusStoreUnavailable` and is
never reported as a failed run. A journal value that cannot be decoded is
`RunStatusHistoryInvalid`. `gatherRunFacts` returns `Nothing` when neither an acceptance row
nor a Keiro instance exists for that agent and id. `classifyRun` is pure; `RunFacts` exposes
`instance_`, from which the index reads whether a running instance is suspended.

The current **local runs command** is
`shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs`, wired as the `runs` verb of
`shikigami-local` in `shikigami-agent/src/Shikigami/Agent/Command.hs` (the `runsCommand`
parser, with `RUN-ID` and `--limit`, default 20). With a run id, it prints that run's record
events and report locations; this plan keeps that view unchanged. Without one, it reads the
1000 most recent events of every kind and groups them by run, which is the defect described
in the purpose. The **local approval inbox** is a directory of ask files, one per waiting
approval. `listPendingApprovals` and `localInboxDirectory` in
`shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs` read it. `shikigami-local
approvals pending` (in `shikigami-agent/src/Shikigami/Agent/Command/Local.hs`) finds the
directory from `config.localOperatorStateDirectory` or `defaultStateDirectory`.

`shikigami-core` has an internal sublibrary and a main library that re-exports a pinned set
of modules. A new module is listed in the internal library's `exposed-modules`, near
`Shikigami.AgentRun.Status`, and in the main library's re-export list. Both lists are in
`shikigami-core/shikigami-core.cabal`. The **API baseline** (`api-baseline/surfaces.dhall`,
policy in `docs/architecture/api-baseline.md`) checks public surfaces with `just
api-baseline`. Two surfaces change here, and both are provisional. `core-exposed-modules`
pins the re-exported modules, so exposing a module is a reviewed re-pin.
`cli-shikigami-local` pins `--help` goldens, so a new option is a re-pin. Re-pin with `just
api-baseline-pin <surface>`.

Postgres-backed core tests live in `shikigami-core/test-postgres/`. `Main.hs` registers each
spec's `tests :: DatabaseFixture -> TestTree`, and `ActionRecordStoreSpec.hs` shows how to
get a pool on a fresh migrated database (`withShikigamiFreshDatabase`) and append events with
`postgresRecord`. `AgentWorkflowSpec.hs` drives real agent-run workflows to completion
against that database.

Relevant decisions, summarized so this plan stands alone:

- [ADR 0049](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md):
  run status joins Shikigami's ledger, Keiro's exported reads and Kioku's session in core,
  shared by HTTP and operator output. Read failures are errors, not failed runs. It rejected
  live per-row status on the public HTTP history resource. The Decision Log explains why
  this bounded operator read differs.
- [ADR 0050](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md):
  status may reconcile a dead-lettered HTTP acceptance when no workflow exists. Every
  admitted run has a workflow, so the index never triggers that reconciliation.
- [ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md):
  the kernel owns the action record. Every decision is recorded before its effect, and
  payloads carry bounded coordinates, never tool input or credentials. The index can
  therefore print payload fields without a disclosure review.
- [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md):
  every public surface has a stability level. An additive change to a provisional surface
  is a reviewed re-pin. A narrowing needs a Decision Log entry, which this plan has for
  `--limit`.
- [ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md): CLI
  input is explicit. The page cursor is an explicit `--after` value printed by the previous
  page, not an interactive pager.
- Keiro's `mori://shinzui/keiro/okf/adrs/concepts/ADR-28`: an application reads Keiro and
  Kioku state only through their exported operations.


## Plan of Work


### Milestone 1: the index read in core

At the end of this milestone, `readRunIndex` in a new module
`shikigami-core/src/Shikigami/AgentRun/Index.hs` returns one page of admitted runs and a
cursor for the next page. It is proved by a new Postgres test group and a recorded
measurement.

The read runs in two parts. The first is one SQL statement over `shikigami.action_record`
that selects the page of first admissions, newest first. The second derives each row's
status with the existing classifier. The statement selects `run.admitted` rows with a
non-null `run_id` that have no earlier `run.admitted` row for the same run (the duplicate
guard). The `agent` filter is optional, and so is `seq < cursor`. Rows are ordered by `seq
DESC`, and the statement fetches `limit + 1` rows to learn whether another page exists. Two
lateral subqueries add the tallies. One counts the run's `authority.decided` rows by whether
`payload->>'decision' = 'allowed'`. The other collects the `location` of the run's first five
`output.delivered` rows in `seq` order and the total count of such rows. Both use the
`(run_id, seq)` index. A sketch, to be adjusted to the hasql encoders used in `Record.hs`:

```sql
SELECT a.seq, a.at, a.run_id, a.principal, a.agent, a.payload->>'trigger',
       coalesce(d.allowed, 0), coalesce(d.refused, 0),
       coalesce(o.locations, '{}'), coalesce(o.total, 0)
  FROM shikigami.action_record a
  LEFT JOIN LATERAL (
         SELECT count(*) FILTER (WHERE payload->>'decision' = 'allowed') AS allowed,
                count(*) FILTER (WHERE payload->>'decision' IS DISTINCT FROM 'allowed') AS refused
           FROM shikigami.action_record
          WHERE run_id = a.run_id AND kind = 'authority.decided') d ON true
  LEFT JOIN LATERAL (
         SELECT (array_agg(payload->>'location' ORDER BY seq))[1:5] AS locations,
                count(*) AS total
           FROM shikigami.action_record
          WHERE run_id = a.run_id AND kind = 'output.delivered') o ON true
 WHERE a.kind = 'run.admitted'
   AND a.run_id IS NOT NULL
   AND ($1::text IS NULL OR a.agent = $1)
   AND ($2::bigint IS NULL OR a.seq < $2)
   AND NOT EXISTS (SELECT 1 FROM shikigami.action_record b
                    WHERE b.run_id = a.run_id AND b.kind = 'run.admitted' AND b.seq < a.seq)
 ORDER BY a.seq DESC
 LIMIT $3
```

For each selected row, call `gatherRunFacts store agent (WorkflowId runId)` and then
`classifyRun`. A `RunStatusStoreUnavailable` from any row fails the whole page with
`RunIndexStoreUnavailable`, because a partial list would look complete. A
`RunStatusHistoryInvalid` marks only that row `Uninterpretable`, so one corrupt journal
cannot hide every other run. `Nothing` marks the row `NotRetained`, because an admitted run
whose instance is gone was pruned by retention. When the lifecycle is `Running`, set
`activity` to `Parked` if `facts.instance_` has status `WfSuspended` and to `Executing`
otherwise. An `agent` column that does not parse with `mkAgentName`, or a missing `trigger`,
is a record defect: report it as `RunIndexRecordInvalid` with the run id, matching how
`readRecord` treats undecodable rows.

The interface, following the repository's record conventions (unprefixed fields under
`DuplicateRecordFields`, checked constructors for bounded values, closed sums instead of
booleans):

```haskell
module Shikigami.AgentRun.Index
  ( RunIndexQuery (..),
    RunIndexLimit,
    mkRunIndexLimit,
    defaultRunIndexLimit,
    maxRunIndexLimit,
    runIndexLimitInt,
    RunCursor,
    parseRunCursor,
    runCursorText,
    RunIndexPage (..),
    RunIndexRow (..),
    RowStatus (..),
    RunActivity (..),
    DecisionTally (..),
    Reports (..),
    RunIndexFailure (..),
    runIndexFailureText,
    readRunIndex,
  )
where

data RunIndexQuery = RunIndexQuery
  { agent :: !(Maybe AgentName),
    after :: !(Maybe RunCursor),
    limit :: !RunIndexLimit
  }

-- | 1 to 'maxRunIndexLimit' (100); the default is 20.
newtype RunIndexLimit = RunIndexLimit Int
mkRunIndexLimit :: Int -> Either Text RunIndexLimit

-- | The admission's action-record sequence number, rendered as "r<seq>". Opaque to
-- callers; 'parseRunCursor' refuses anything else.
newtype RunCursor = RunCursor Int64

data RunIndexPage = RunIndexPage
  { rows :: ![RunIndexRow],
    next :: !(Maybe RunCursor)
  }

data RunIndexRow = RunIndexRow
  { runId :: !WorkflowId,
    agent :: !AgentName,
    principal :: !Text,
    trigger :: !Text,
    admittedAt :: !UTCTime,
    status :: !RowStatus,
    decisions :: !DecisionTally,
    reports :: !Reports
  }

data RowStatus
  = Classified !RunStatusView !(Maybe RunActivity) -- activity only while Running
  | Uninterpretable
  | NotRetained

data RunActivity = Executing | Parked

data DecisionTally = DecisionTally {allowed :: !Int, refused :: !Int}

-- | At most five locations in delivery order, and how many outputs there were.
data Reports = Reports {locations :: ![Text], total :: !Int}

data RunIndexFailure
  = RunIndexStoreUnavailable
  | RunIndexRecordInvalid !Text

readRunIndex :: KirokuStore -> RunIndexQuery -> IO (Either RunIndexFailure RunIndexPage)
```

`KirokuStore` is the store handle `gatherRunFacts` already needs; its `pool` field runs the
SQL statement. Add `ToJSON` instances for `RunIndexPage` and its parts beside the types,
because both the command and a later HTTP route need the same JSON. Use lower-case
lifecycle and failure-kind text from `lifecycleText` and `failureKindText` in `Status.hs`.
Use ISO-8601 times and the cursor as text. The document shape is:

```json
{
  "runs": [
    {
      "runId": "…",
      "agent": "local-maintainer",
      "principal": "…",
      "trigger": "schedule",
      "admittedAt": "2026-12-16T09:00:02Z",
      "status": "succeeded",
      "activity": null,
      "startedAt": "…",
      "completedAt": "…",
      "failure": null,
      "decisions": {"allowed": 12, "refused": 2},
      "reports": {"locations": ["/Users/…/report.md"], "total": 1}
    }
  ],
  "next": "r1234"
}
```

`status` is the lifecycle text, or `uninterpretable` or `not-retained`. `failure` is
`{"kind": …, "reason": …}` or null. Register the module in both lists of
`shikigami-core/shikigami-core.cabal`, as described in Context and Orientation.

Add `shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs` and register it in the
suite's `other-modules` and in `test-postgres/Main.hs`. Seed a fresh database with
`postgresRecord` appends to test the statement. The tests prove these behaviors:

1. Pages are newest first by admission, and following `next` visits every run exactly once,
   even with more than 1000 decision events seeded across the runs. This is the old defect.
2. A duplicated `run.admitted` for one run yields one row, positioned at the first entry.
3. The agent filter returns only that agent's runs.
4. The decision tally counts allowed and other decisions, and ignores other runs' decisions.
5. Report locations keep delivery order, and the list is capped at five while `total`
   counts every output.
6. Limits of 0 and 101 are refused by `mkRunIndexLimit`, and a cursor that is not `r`
   followed by digits is refused by `parseRunCursor`.
7. Seeded runs with no workflow instance show `not-retained`.

Then add one end-to-end case that reuses the harness in `AgentWorkflowSpec.hs` to complete a
real agent run. It asserts that the index row's lifecycle and timestamps equal
`deriveRunStatus` for the same run, which proves the join against real journal data.

Finally, measure. Seed 10,000 admitted runs across five agents with 20 decisions each, using
a throwaway test or a `psql` script in the scratch area that is not committed. Record the
`EXPLAIN (ANALYZE, BUFFERS)` timing of the statement for an unfiltered and an agent-filtered
page of 100, and the wall time of `readRunIndex` for a page of 100 whose runs have no
instances. Record the numbers in Surprises & Discoveries. If the filtered statement exceeds
50 ms, follow the Decision Log entry about the partial index.


### Milestone 2: `shikigami-local runs` on the index

At the end of this milestone, the list form of `shikigami-local runs` is built on
`readRunIndex`, the API baseline is re-pinned, the user documents describe it, and a real
local trial has been recorded.

Rewrite the list branch of `runLocalRuns` in
`shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs`. Keep the `RUN-ID` branch
unchanged. Extend `RunsQuery` with `agent :: Maybe Text`, `after :: Maybe Text` and `json ::
RunsFormat`, where `data RunsFormat = RunsText | RunsJson`. Then extend the parser in
`shikigami-agent/src/Shikigami/Agent/Command.hs` with these options:

- `--agent NAME`: only this agent's runs.
- `--after CURSOR`: continue from a page's `next` line.
- `--json`: print the page as one JSON document.

Keep `--limit N` (default 20). Validate the agent name, the cursor and the limit before
opening the database. On a refusal, print the reason to stderr and exit 2, without echoing
an invalid value beyond the reason. For a limit above 100, print `--limit must be between
1 and 100; use --after <cursor> for more`.

The text output prints a header, then one line per run. Full run ids are printed because
`shikigami-local runs <RUN-ID>` and `--resume` take them:

```text
RUN                                   AGENT             TRIGGER    STARTED               STATUS             TOOK  DECISIONS
5f0c2a8e-7a43-5c1e-9b7e-3c6d9a1f2b40  local-maintainer  schedule   2026-12-16T09:00:02Z  succeeded          41s   12 allowed, 0 refused
  report  /Users/me/.local/state/shikigami/reports/local-maintainer/2026-12-16T09-00-43Z.md
0b8d…                                 dependency-bump   operator   2026-12-16T08:12:10Z  running (parked)   -     3 allowed, 1 refused
c41e…                                 repo-digest       schedule   2026-12-16T08:00:01Z  failed             9s    0 allowed, 0 refused
  failure  behavior_failed: the model provider refused the request
next page: shikigami-local runs --after r1180
1 approval ask waiting: shikigami-local approvals pending
```

`TOOK` is `completedAt - startedAt` in seconds, or `-` while running. `report` lines print
`locations`, plus `(+N more)` when `total` is larger. `failure` lines print
`failureKindText` and the bounded reason. `Uninterpretable` and `NotRetained` rows show
`uninterpretable` or `not retained` in the status column. The `next page` line appears only
when `next` is present. An empty index prints `no admitted runs in the action record`. The
approval line counts `listPendingApprovals` in the inbox directory, resolved exactly as
`PendingApprovals` resolves it in `Local.hs`. Factor that resolution into one helper both
commands call. The line appears only when the count is nonzero. `--json` prints the
`RunIndexPage` JSON from Milestone 1 and adds `"pendingApprovalAsks": <count>`.

A `RunIndexStoreUnavailable` failure prints `the run index is unavailable: <reason>` to
stderr and exits 1. A `RunIndexRecordInvalid` failure prints the run id and exits 1. Neither
is shown as a run outcome.

Then re-pin and document. Run `just api-baseline-pin cli-shikigami-local` and `just
api-baseline-pin core-exposed-modules`, review the golden diffs (new options and a new
exposed module only), and confirm `just api-baseline` is clean. Update `docs/user/cli.md` (the
`shikigami-local` synopsis and the paragraph on `runs`) and `docs/user/routine-agents.md`
(the "See and fix" block). Add a dated entry at the top of `docs/user/log.md` in its
existing style, naming DOC-13 and DOC-24 and this plan, and run `just user-docs-validate`.

Last, run the real trial described in Validation and Acceptance and record its transcript
excerpt in Progress.


## Concrete Steps

All commands run from the repository root, `/Users/shinzui/Keikaku/bokuno/shikigami`,
inside `nix develop`.

Build and run the core tests while working on Milestone 1:

```bash
cabal build shikigami-core
cabal test shikigami-core-postgres-test --test-options='-p RunIndex'
```

The expected outcome is every `RunIndex` case passing, for example:

```text
RunIndex
  pages newest first and visits every run once:           OK
  a duplicated admission yields one row:                  OK
  ...
  a completed agent run agrees with deriveRunStatus:      OK

All 8 tests passed
```

Before committing either milestone, run the repository checks that cover these surfaces:

```bash
cabal test shikigami-core-postgres-test
cabal test shikigami-agent-test
just haskell-conventions
cabal build api-baseline shikigami shikigami-agent-run shikigami-local shikigami-machine-admin shikigami-machine shikigami-core kikan-shikigami-binding
just api-baseline
```

`just api-baseline` must exit 0. Exit 1 names a surface with an unreviewed change, which
should be only the two re-pinned surfaces before you re-pin. Exit 2 means a check could not
run and is never a pass.

Commit each milestone with Conventional Commits and the plan trailers, for example:

```text
feat(core): index admitted agent runs from the action record

ExecPlan: docs/plans/146-index-every-admitted-agent-run-for-the-local-operator.md
Intention: intention_01m9z85majezdrg5qpx3xwh52j
```


## Validation and Acceptance

Milestone 1 is accepted when the `RunIndex` group passes. It must include the end-to-end
case that agrees with `deriveRunStatus` on a real completed run. The 10,000-run measurement
must also be recorded in Surprises & Discoveries, and the full `shikigami-core-postgres-test`
suite must still pass.

Milestone 2 is accepted when the agent test suite and `just api-baseline` pass, and a real
local trial shows this behavior. The trial uses a local PostgreSQL with migrations applied
(`just create-database`, or the installed `shikigami-local` setup from
`docs/user/routine-agents.md`) and the stub or a real model:

1. Create a routine agent with `shikigami-local new digest` and run it twice with
   `shikigami-local run digest`. Then run `shikigami-local runs`. Two `digest` rows appear,
   newest first, each `succeeded` with a `report` line and a `TOOK` value.
2. Start a run that waits on approval, for example a declaration whose `approval
   .require_outputs` names its report output. Then run `shikigami-local runs`. Its row reads
   `running (parked)`, and the last line reads `1 approval ask waiting: shikigami-local
   approvals pending`. Resolve the ask with `shikigami-local approvals resolve <REVIEW-ID>`
   and continue the run as `docs/user/local-operator.md` describes. `shikigami-local runs`
   now shows it `succeeded`, and the approval line is gone.
3. Run `shikigami-local runs --limit 1`. One row and a `next page` line appear. Run the
   printed command and the next row appears.
4. Run `shikigami-local runs --agent digest --json | jq '.runs | length'`. It prints `2`.
5. Run `shikigami-local runs --limit 101`. It exits 2 with the limit message.
6. For one listed run, `shikigami-local runs <RUN-ID>` still prints its record as before.

The old defect must stay fixed: the Milestone 1 test that seeds more than 1000 decision
events across runs still pages through every run.


## Idempotence and Recovery

The plan adds no migration and no workflow change, and the index only reads. Every command
in it can be repeated. The Postgres tests use fresh databases cloned per case, so reruns
leave nothing behind. Seed the measurement data in a disposable database or in the test
fixture, never in a database that holds real runs. If a re-pin was made by mistake, `git
checkout api-baseline/goldens` restores the pinned files. Re-running the pin after the code
is right produces the same goldens.


## Interfaces and Dependencies

The plan uses only libraries already in the build. Hasql (`Hasql.Statement`,
`Hasql.Encoders`, `Hasql.Decoders`, `Hasql.Pool`) runs the index statement, as in
`shikigami-core/src/Shikigami/Record.hs`. Keiro's exported `Keiro.Workflow.Instance` types
(`WorkflowInstanceRow`, `WorkflowStatus (WfSuspended)`) are read through `RunFacts`. Status
comes from `Shikigami.AgentRun.Status` (`gatherRunFacts`, `classifyRun`, `RunStatusView`,
`RunStatusFailure`, `lifecycleText`, `failureKindText`). Names come from
`Shikigami.Agent.Name` (`AgentName`, `mkAgentName`, `agentNameText`), and the inbox count
from `Shikigami.Agent.Approval.LocalInbox` (`listPendingApprovals`,
`localInboxDirectory`).

The new public surface is `Shikigami.AgentRun.Index`, re-exported by `shikigami-core` under
the provisional `core-exposed-modules` surface, with its JSON document. A later console plan
depends on `readRunIndex`, `RunIndexPage` and that JSON shape. Change them additively, or
record the break in this plan's Decision Log. The `shikigami-local runs` options `--agent`,
`--after` and `--json` join the provisional `cli-shikigami-local` surface.

This plan has no parent MasterPlan and no prerequisite plan. It needs no change to Keiro,
Kioku or the HTTP API.
