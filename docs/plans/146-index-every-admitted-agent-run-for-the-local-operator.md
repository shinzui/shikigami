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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-16T12:00:01Z
      verdict: "changes-requested"
      note: "Missing instances can trigger reconciliation writes, recorded deliveries can omit reports, and the baseline and approval checks need executable steps."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-16T12:00:01Z
      mode: "update"
      note: "Specify read-only status and delivery recovery, bounded paging, representative measurements, milestone gates and an isolated approval trial."
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-12-16T12:39:12Z
      mode: "implement"
      note: "Build and qualify the read-only admitted-run index and local command."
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
raw workflow status instead of the lifecycle in `shikigami runs show ... --json` and HTTP.
The HTTP `GET /agents/{agentName}/runs` lists only HTTP acceptance receipts, so it misses
scheduled, stream, event and delegated runs.

After this plan, `shikigami-local runs` lists every run the agent-run workflow admitted,
newest first, whatever started it. Each row shows the agent, how the run was started
(`schedule`, `operator`, `stream`, `event` or `delegation`), when it started and ended, and
its lifecycle as the shared status classifier reports it. A running run that is waiting on a
durable wait (an approval, an input or a timer) is shown as parked. Each row also shows how
many recorded authority decisions were allowed or refused, and where the run's report went. The
list pages with an explicit cursor, filters by agent, and prints one JSON document with
`--json`. When approval asks are waiting in the local inbox, the list ends with a line that
counts them and names the command that shows them.

The same listing is a public read in `shikigami-core`, `Shikigami.AgentRun.Index`. A later
Shikigami console, or an HTTP route, can serve that read without a second model of what a
run is. This plan builds the read and the command. The console and any HTTP route are
separate work.

To see it working, run a routine agent twice and a third run that waits for report approval,
then run `shikigami-local runs`. Three rows appear, two `succeeded` and one
`running (parked)`, followed by `1 approval ask waiting: shikigami-local approvals pending`.


## Progress

- [x] Milestone 1 (2026-12-16). `readRunIndex` pages admitted runs without changing queue or receipt state. All 573 core PostgreSQL tests and 10 public status composition tests passed. The API baseline passed on all 21 surfaces after adding the index module. The measurements below cover missing and retained workflows.
- [x] Milestone 2 (2026-12-16). `shikigami-local runs` lists from the index with agent filters, cursor paging, JSON and an inbox count. All 52 agent tests, all 21 API surfaces and strict user-documentation validation passed. An isolated PostgreSQL trial with the stub provider moved the same parked run to success after approval.

The trial began with an empty index, then listed two distinct successful
`digest` runs, newest first, each with a report.

```text
d9741ecb-399f-598f-9dd5-3dc48e8a1cfe  portable-note  operator  2026-12-16T12:45:45.8667Z    running (parked)  -     0 allowed, 0 refused
1 approval ask waiting: shikigami-local approvals pending
d9741ecb-399f-598f-9dd5-3dc48e8a1cfe  portable-note  operator  2026-12-16T12:45:45.8667Z    succeeded  1s    1 allowed, 0 refused
next page: shikigami-local runs --limit 1 --agent 'digest' --after r7
```

The resumed run's detail included its action record and report. The printed
continuation returned only the older `digest` run with no successor. The JSON
assertions passed for the parked run and one waiting ask, then for the
successful run and empty inbox, and for the complete filtered page.
`--limit 101` printed the paging diagnostic and exited 2. The private server
was stopped and its state discarded.


## Surprises & Discoveries

2026-12-16 review. In `shikigami-core/src/Shikigami/AgentRun/Status.hs`, an HTTP receipt
can outlive its instance. In that case `gatherRunFacts` can call `refreshRunDisposition`
in `shikigami-core/src/Shikigami/AgentRun/Ledger.hs`, touching the dead-letter queue
(the queue of jobs that could not be processed) and updating a receipt. Without a receipt,
a bad or mismatched `ingest-job` can instead look like an absent run.

2026-12-16 review. In `shikigami-core/src/Shikigami/Agent/Workflow.hs`, a successful
inline delivery survives a failed action-record append in the `deliver-outputs` journal.
`shikigami-core/src/Shikigami/Agent/RunRecord.hs` also truncates recorded locations to
512 characters. The existing list reads the journal and can show a path missing from the record.

2026-12-16 review checks. The SQL sketch on disposable PostgreSQL returned one first
admission per run, 1000 allowed and one refused decision, and five of eight locations
with seven publisher events. The existing binaries and stub moved `portable-note`
from `suspended` with one inbox ask to `completed` with a report and an empty inbox.
These checks establish the fixtures. Both milestones still need implementation.


2026-12-16 implementation measurement. On PostgreSQL 18.6 (arm64 macOS), a
disposable fixture held 10,000 admissions across five agents and 20 decisions
per run. The median of seven warm executions of `EXPLAIN (ANALYZE, BUFFERS)`
was 0.620 ms unfiltered and 0.641 ms filtered for a page of 100. Both used
a backward scan on `action_record_kind` for the page, with `action_record_run`
for the duplicate check and decision tallies. The empty-delivery subquery used
`action_record_kind`. The filtered page was below the 50 ms migration threshold.

Median wall time over seven warm reads was 10.3 ms for 100 missing instances.
After creating 100 distinct successful runs with the workflow harness, pages
of 20 and 100 retained runs took 11.1 ms and 54.5 ms. Every timed retained row
classified as succeeded.

The Keiro gate's scaffold check compares the entire unstaged core source tree
against the index. Staging the inspected handwritten files cleared its false
generated-drift finding ([FRIC-147](../friction-log/147-keiro-scaffold-reports-unstaged-handwritten-source-as-generated-drift.md)).
The full PostgreSQL suite exhausted fixture connections at default test
concurrency. All 573 tests passed with four workers
([FRIC-148](../friction-log/148-default-core-postgres-test-parallelism-exhausts-fixture-connections.md)).


## Decision Log

- Decision: The index lists runs from the `run.admitted` entries of the action record
  (`shikigami.action_record`), not from Keiro's workflow table and not from a new
  projection table.
  Rationale: The action record is Shikigami's own table, so a query over it respects Keiro's
  rule that an application must not read Keiro's private tables
  (`mori://shinzui/keiro/okf/adrs/concepts/ADR-28`). Every agent run writes `run.admitted`
  in its `record-admission` step, whatever started it. The table already has an index on
  `(kind, seq)` for paging from the last admission seen. Keiro's own `listWorkflowInstances`
  orders by `(workflow_name, workflow_id)`, which does not encode admission order.
  A projection table would add a writer, a migration and a recovery story
  before anyone has used the index.
  Date: 2026-12-16

- Decision: Factor a read-only path for admitted runs out of `gatherRunFacts` in
  `Shikigami.AgentRun.Status`. Use the existing `classifyRun` for retained instances.
  Read live status for at most 100 returned rows per page. Never reconcile queue state
  while listing, even if the HTTP acceptance receipt survives the workflow.
  Rationale: [ADR 0049](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md)
  keeps one classification, shared by HTTP and operator output, and the index must show the
  same lifecycle, timestamps and failure reason as `runs show ... --json` for valid retained runs. The action record alone
  cannot provide terminal status for every run. A cancelled run and a run whose workflow
  failed never reach `record-finish`. `recordFinish` only logs when its append fails, so a
  finished run can lack `run.finished`. Its `detail` is also a different text from the
  classifier's bounded reason. ADR 0049 rejected live per-row joins for the public HTTP
  history resource, which serves remote callers at any rate. This is a bounded local
  operator page, and Milestone 1 measures its cost with real workflows.
  Date: 2026-12-16

- Decision: Use successful journal receipts for inline outputs when available. Count
  separately published outputs from their recorded deliveries. Fall back to recorded
  inline deliveries when the step is absent.
  Rationale: This preserves the paths operators can see today and avoids counting a
  journal receipt and the corresponding event twice. A publisher runs after enqueue
  and has no inline receipt. Its count describes recorded deliveries only.
  Date: 2026-12-16

- Decision: Out of scope are runs that never reached admission (HTTP-accepted runs not yet
  started, dead-lettered jobs and drain refusals), Danwa conversations, the database-free
  `shikigami-run-behavior` file record, attribution of a pending approval ask to its run, and
  any HTTP route or browser console.
  Rationale: Pre-admission outcomes already have a home in the HTTP acceptance index. A
  conversation is a separate workflow with one session per epoch. A local inbox ask file
  does not name its run, and its review id is a one-way hash (`reviewRequestIdFor` in
  `shikigami-core/src/Shikigami/Agent/Approval.hs`), so linking needs a change to the
  approval notifier that this plan does not make. The waiting-ask count gives the operator
  the fact without the link. An HTTP route's transport and authority belong to the console
  plan.
  Date: 2026-12-16

- Decision: Start without a migration. Filtering by agent uses the existing `action_record_kind` index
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

The operator can now see every admitted run, page backward, filter by agent
and read the same page as JSON. Retained rows share the public run lifecycle
classifier. The index keeps admission facts available after Keiro retention
removes the instance. Listing uses the existing action record indexes.
[ADR 0049](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md)
records the bounded operator read and the source of each delivery location.

[FRIC-147](../friction-log/147-keiro-scaffold-reports-unstaged-handwritten-source-as-generated-drift.md)
was accepted. The baseline steps record when to stage inspected handwritten
code before the Keiro scaffold check.
[FRIC-148](../friction-log/148-default-core-postgres-test-parallelism-exhausts-fixture-connections.md)
was accepted. The documented four-worker invocation passed the full
PostgreSQL suite.


## Context and Orientation

Shikigami runs each agent run as a durable workflow. A durable workflow is a function whose
every side-effecting step is journaled by the Keiro library, so a restarted process replays
the journal and continues where it stopped. The agent-run workflow body is
`shikigami-core/src/Shikigami/Agent/Workflow.hs`. In
`shikigami-core/src/Shikigami/Agent/RunJob.hs`, `runJobWorkflowId` preserves a valid
workflow key and otherwise derives a deterministic UUID. Neither guarantees time order.
The workflow name is
`agentRunWorkflowName` in `shikigami-core/src/Shikigami/Agent/Workflow/Name.hs`. This plan
changes no workflow body or journal format. No patch is needed under
`docs/workflow-versioning.md`. The API baseline still runs the Keiro gate.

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
- `output.delivered`, a best-effort record with a `location` such as a report path.
  The `step` is `deliver-outputs` for immediate delivery or `outbox-publish` for an
  output queued for a separate publisher.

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
`RunStatusHistoryInvalid` once ownership has been established. The public reader can also
return `Nothing` when it cannot establish ownership. See Surprises & Discoveries for why
the index needs a distinct read path. `classifyRun` is pure. `RunFacts` exposes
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
`cli-shikigami-local` pins `--help` output. The current
`api-baseline/goldens/cli/shikigami-local.runs.txt` repeats the top-level help and
does not even show `--limit`. Milestone 2 must make subcommand help observable before
pinning it. The inventory names [Plan 126](126-run-declared-agents-on-the-operator-s-own-machine-through-a-local-operator-trust-tier.md)
as the CLI owner.

`shikigami-core/test-postgres/Main.hs` registers each spec's
`tests :: DatabaseFixture -> TestTree`.
`shikigami-core/test-postgres/Shikigami/ActionRecordStoreSpec.hs` shows how to get
a pool on a fresh migrated database (`withShikigamiFreshDatabase`) and append events
with `postgresRecord`. The workflow harness used below drives real agent runs.

Relevant decisions, summarized so this plan stands alone:

- [ADR 0049](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md):
  run status joins Shikigami's ledger, Keiro's exported reads and Kioku's session in core,
  shared by HTTP and operator output. Read failures are errors, not failed runs. It rejected
  live per-row status on the public HTTP history resource. The Decision Log explains why
  this bounded operator read differs.
- [ADR 0050](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md):
  the public status reader can reconcile dead letters for an acceptance without a
  workflow. Leave this behavior intact for that reader and exclude it from the index.
- [ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md):
  the kernel owns the action record. Every decision is recorded before its effect, and
  the record holds bounded coordinates. Explicitly select the fields below. Keep raw
  payloads, journal values, receipt details, approval tokens and session internals out
  of both output formats.
- [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md):
  every public surface has a stability level. An additive change to a provisional surface
  is a reviewed re-pin. Narrowing `--limit` needs a Decision Log entry in the owning
  plan as part of Milestone 2.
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
lateral subqueries (aggregates for the current run) add the tallies. Count every recorded
`authority.decided` row, including provider and launch decisions, using the same refusal
rule as `readRecord`. Keep the first five recorded locations and total, plus the same
figures for the publisher alone. Check index use with the measurement below. This sketch
uses the parameter order to encode with Hasql as in `Record.hs`.

```sql
SELECT a.seq, a.at, a.run_id, a.principal, a.agent, a.payload->>'trigger',
       coalesce(d.allowed, 0), coalesce(d.refused, 0),
       coalesce(o.locations, '{}'), o.total, coalesce(o.is_published, '{}'),
       coalesce(o.published, '{}'), o.published_total
  FROM shikigami.action_record a
  LEFT JOIN LATERAL (
         SELECT count(*) FILTER (WHERE payload->>'decision' = 'allowed') AS allowed,
                count(*) FILTER (WHERE payload->>'decision' IS DISTINCT FROM 'allowed') AS refused
           FROM shikigami.action_record
          WHERE run_id = a.run_id AND kind = 'authority.decided') d ON true
  LEFT JOIN LATERAL (
         SELECT array_agg(location ORDER BY seq) FILTER (WHERE n <= 5) AS locations,
                count(*) AS total,
                array_agg(published ORDER BY seq) FILTER (WHERE n <= 5) AS is_published,
                array_agg(location ORDER BY seq) FILTER (WHERE published AND pn <= 5) AS published,
                count(*) FILTER (WHERE published) AS published_total
           FROM (
             SELECT seq, payload->>'location' AS location,
                    (payload->>'step') IS NOT DISTINCT FROM 'outbox-publish' AS published,
                    row_number() OVER (ORDER BY seq) AS n,
                    count(*) FILTER (WHERE payload->>'step' = 'outbox-publish')
                      OVER (ORDER BY seq) AS pn
               FROM shikigami.action_record
              WHERE run_id = a.run_id AND kind = 'output.delivered'
           ) deliveries) o ON true
 WHERE a.kind = 'run.admitted'
   AND a.run_id IS NOT NULL
   AND ($1::text IS NULL OR a.agent = $1)
   AND ($2::bigint IS NULL OR a.seq < $2)
   AND NOT EXISTS (SELECT 1 FROM shikigami.action_record b
                    WHERE b.run_id = a.run_id AND b.kind = 'run.admitted' AND b.seq < a.seq)
 ORDER BY a.seq DESC
 LIMIT $3
```

Bind `$3` to `limit + 1`. Drop the extra row before validating record fields or reading
status. Only when it exists, set `next` to the sequence of the **last returned row**.
Use the same agent filter on continuation. This visits each first admission once for
a fixed set of committed events. Each command reads fresh data. Newer admissions appear
on refresh and status can change between reads. Sequence order is independent of commit
time, so a late commit above a cursor also requires a refresh.

Factor the instance, journal, evidence and session reads in
`shikigami-core/src/Shikigami/AgentRun/Status.hs` into shared code. Preserve
`gatherRunFacts` and `deriveRunStatus` behavior for existing callers. Add
`gatherAdmittedRunFacts` with the same signature as `gatherRunFacts`, using the same
instance lookup for the presence check and step generation. On this path return
`Right Nothing` only for an absent instance, even with a surviving HTTP receipt.
Skip queue reconciliation entirely. A missing, undecodable or wrong-agent `ingest-job`
on a retained instance is `RunStatusHistoryInvalid`. Never expose another agent's facts.
Read `deliver-outputs` into `RunFacts.steps` on this path only.

For each returned admission, translate absence to `NotRetained` (instance unavailable,
cause unknown) and invalid history to `Uninterpretable` for that row alone. Otherwise
call `classifyRun`. For `Running` use `Parked` on `WfSuspended` and `Executing` on
`WfRunning`. Activity is absent for every other status. A statement or status store
failure fails the page with `RunIndexStoreUnavailable`. Decode nullable columns before
validation so a missing or invalid agent, missing trigger or missing selected location
can be reported as `RunIndexRecordInvalid` with its run id.

Decode a present `deliver-outputs` as `[Either Text OutputReceipt]`, as in today's
`LocalRuns.hs`. Count successful inline receipts plus the recorded publisher total.
Keep the first five events in sequence order when the inline count agrees and the
visible inline locations match the corresponding receipt prefixes. Use `is_published`
to replace each inline location with its full journal path in receipt order.
If the evidence disagrees, the missing events have no reliable sequence. In that
case take up to five successful inline locations followed by publisher locations,
capping the combined list at five. When the step is absent or history cannot be
interpreted, use the all-deliveries aggregate in sequence order. An invalid receipt
encoding makes the row `Uninterpretable`. Never print a receipt's `detail`. Counts
from the append-only record describe recorded events, including retries. Only
admission is deduplicated.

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

-- | "r" followed by a positive Int64 in canonical ASCII decimal.
newtype RunCursor = RunCursor Int64
parseRunCursor :: Text -> Either Text RunCursor
runCursorText :: RunCursor -> Text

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

-- | At most five locations, with the total before truncation.
data Reports = Reports {locations :: ![Text], total :: !Int}

data RunIndexFailure
  = RunIndexStoreUnavailable
  | RunIndexRecordInvalid !Text

readRunIndex :: KirokuStore -> RunIndexQuery -> IO (Either RunIndexFailure RunIndexPage)
```

`KirokuStore` is the store handle the status reader already needs. Its `pool` field runs the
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
`{"kind": …, "reason": …}` or null. Use `executing`, `parked` or null for activity.
Keep absent timestamps, failure, activity and final-page `next` as explicit nulls.
Register the module in both lists of
`shikigami-core/shikigami-core.cabal`, as described in Context and Orientation.

Add `shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs` and register it in the
suite's `other-modules` and in `test-postgres/Main.hs`. Seed a fresh database with
`postgresRecord` appends to test the statement. The tests prove these behaviors:

1. Pages are newest first by admission, and following `next` visits every run exactly once,
   even with more than 1000 decision events seeded across the runs. This is the old defect.
2. A duplicated `run.admitted` across a page boundary yields one row at the first entry.
   Include an exact-size last page, an empty page and a one-row page with a successor.
3. The agent filter returns only that agent's runs, including after the first page.
4. The decision tally counts allowed and other decisions, and ignores other runs' decisions.
5. Test the five-location cap and full count with recorded deliveries alone and with
   mixed receipts and publisher events. Include a successful inline receipt with no
   corresponding event, a path over 512 characters, interleaved publication and
   inline delivery, one delivery with both forms of evidence and a refused output.
6. Limits of 0 and 101 are refused. Round-trip valid cursors and reject zero, leading
   zeros, signs, spaces, trailing text and values above the maximum signed 64-bit integer.
7. Seeded runs with no instance show `not-retained`. Include one with an HTTP receipt
   and a matching dead letter. Adapt the acceptance and dead-letter setup from
   `shikigami-workers/test/Shikigami/AgentRun/StatusSpec.hs`. Verify repeated listings
   leave the receipt and queue read count unchanged, then show that the public reader
   still reconciles it.
8. A retained workflow with corrupt or mismatched input yields `uninterpretable`
   alongside a valid row. An invalid admission reports its id. A store failure returns
   a page error without leaking the underlying exception. Check the JSON for each
   status variant, nulls, bounded failure reasons and the absence of private fields.

Exercise the real join early. In
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`, the exported
`testDepsWithAgents` starts with an unrecorded authority. Override `actionAuthority`
with `recordedIn Log.silentLogger Nothing store.pool allowAllForTests` from
`shikigami-core/src/Shikigami/Authority.hs` so the workflow itself creates the admission.
Use the exported `decl` and `job` and `runAgentRunWorkflow`. Assert a nonempty successful
row and compare lifecycle, timestamps and failure with `deriveRunStatus`. Repeat with
a permanent behavior failure to distinguish a completed workflow from a successful run.

Finally, measure. Seed 10,000 admitted runs across five agents with 20 decisions each, using
a throwaway test or a `psql` script in the scratch area that is not committed. Record the
`EXPLAIN (ANALYZE, BUFFERS)` timing of the statement for an unfiltered and an agent-filtered
page of 100, and the wall time of `readRunIndex` for a page of 100 whose runs have no
instances. Also time pages of 20 and 100 real completed runs using distinct job keys
from the same harness. Check that each timed row actually classified as succeeded.
The missing-instance path skips the journal and session work that motivates the limit.
Record the database version, fixture sizes, repeat count, warm median times and index
choices in Surprises & Discoveries. If the filtered statement exceeds 50 ms, follow
the Decision Log, add a new migration under `shikigami-migrations/sql-migrations/`
using the next available number, append its filename to
`shikigami-migrations/sql-migrations/manifest`, run `just migration-schema-isolation`
and repeat the measurement on a freshly migrated fixture. Never edit migration 0050.

Re-pin `core-exposed-modules` in this milestone. Check that only
`Shikigami.AgentRun.Index` was added to `api-baseline/goldens/exposed/shikigami-core.txt`.


### Milestone 2: `shikigami-local runs` on the index

At the end of this milestone, the list form of `shikigami-local runs` is built on
`readRunIndex`, the API baseline is re-pinned, the user documents describe it, and a real
local trial has been recorded.

Rewrite the list branch of `runLocalRuns` in
`shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs`. Keep the `RUN-ID` branch
unchanged. Reject the new list-only flags with `RUN-ID` before database access, keeping
the existing detail behavior for `--limit`. Carry the raw limit as text until validation.
Extend `RunsQuery` with `agent :: Maybe Text`, `after :: Maybe Text` and
`json :: RunsFormat`, where `data RunsFormat = RunsText | RunsJson`. Extend the parser in
`shikigami-agent/src/Shikigami/Agent/Command.hs` with these options:

- `--agent NAME`: only this agent's runs.
- `--after CURSOR`: continue from a page's `next` line.
- `--json`: print the page as one JSON document.

Attach optparse-applicative's `helper` to the `runs` subcommand's own parser so
`runs --help` shows the positional argument and all four flags. Keep `--limit N`
(default 20). Parse the limit from raw text with a bounded decimal check so malformed
or overflowing inputs receive the same exit code as out-of-range values. For a list,
validate the agent name, cursor and limit before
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
next page: shikigami-local runs --limit 3 --after r1180
1 approval ask waiting: shikigami-local approvals pending
```

`STARTED` uses `startedAt` or `-` when absent. `TOOK` is `completedAt - startedAt` in
seconds, or `-` while running or if either timestamp is absent. `report` lines print
`locations`, plus `(+N more)` when `total` is larger. `failure` lines print
`failureKindText` and the bounded reason. `Uninterpretable` and `NotRetained` rows show
`uninterpretable` or `not retained` in the status column. The `next page` line appears only
when `next` is present. Preserve the effective limit and any agent filter in the
printed command. Quote the agent as one shell argument, including embedded single
quotes, since `mkAgentName` accepts any nonempty text. An empty page prints
`no admitted runs in the action record`. The
approval line counts `listPendingApprovals` in the inbox directory, resolved exactly as
`PendingApprovals` resolves it in `Local.hs`. Factor that resolution into one helper both
commands call. The count is inbox-wide even on filtered or empty pages. It counts
decodable ask files exactly like `approvals pending`, including any stale files.
Use the singular for one, plural for more and omit the line for zero. `--json` prints the
`RunIndexPage` JSON from Milestone 1 and adds `"pendingApprovalAsks": <count>`.

A `RunIndexStoreUnavailable` failure prints `the run index is unavailable` to
stderr and exits 1. A `RunIndexRecordInvalid` failure prints the run id and exits 1. Neither
is shown as a run outcome.

Extend `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs` with parser and rendering
checks for these combinations, a filtered continuation, inbox counts, text and JSON.
Exercise actual process exits for invalid cursor, empty agent and out-of-range or
malformed limits with an unreachable database. Use the existing `process` dependency
and add `build-tool-depends: shikigami-agent:shikigami-local` to the test suite in
`shikigami-agent/shikigami-agent.cabal`. Require exit 2, a safe diagnostic on stderr
and empty stdout. Ensure a database failure on valid input exits 1.

Record the `--limit` narrowing and its paging alternative in the CLI owner's Decision
Log (Plan 126, linked above), using the ExecPlan revision procedure. Re-pin
`cli-shikigami-local` after building and inspecting the subcommand help. Review the
diff for the intended `runs` help change and confirm `just api-baseline` is clean.
Update `docs/user/cli.md` (the `shikigami-local` synopsis and the paragraph on
`runs`) and `docs/user/routine-agents.md`
(the "See and fix" block). Add a dated entry at the top of `docs/user/log.md` in its
existing style, naming DOC-13 and DOC-24 and this plan, and run `just user-docs-validate`.

Last, run the real trial described in Validation and Acceptance and record its transcript
excerpt in Progress.


## Concrete Steps

Run commands at the repository root inside `nix develop`. Use the current checkout's
Cabal binaries throughout. For Postgres tests, follow the development setup in
`README.md` if the bundled service is needed (`process-compose up` in a separate
dev shell). The operator trial below uses its own database and socket.

Build and run the core tests while working on Milestone 1:

```bash
cabal build shikigami-core
cabal test shikigami-core-postgres-test --test-options='-p RunIndex'
```

Expect every `RunIndex` case to pass, including the real successful and failed runs.
Stage the inspected core source changes before the baseline so the scaffold check sees only
any fresh generator output in its unstaged source diff.
Before each milestone's re-pin, build the programs and libraries the checks inspect.

```bash
cabal build exe:api-baseline exe:shikigami exe:shikigami-agent-run exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just haskell-conventions
just api-baseline
```

At this point exit 1 should identify only the current milestone's intended surface.
Investigate unexpected differences before pinning. Exit 2 means the check could
not run. The final check for each milestone must exit 0.

For Milestone 1, check the core and the existing public status reader.

```bash
cabal test shikigami-core-postgres-test --test-options='--num-threads=4 +RTS -N4 -RTS'
cabal test shikigami-workers-test --test-option=-p --test-option='run status composition'
just api-baseline-pin core-exposed-modules
git diff -- api-baseline/goldens/exposed/shikigami-core.txt
just api-baseline
```

For Milestone 2, check the CLI and documentation. Confirm that the help actually
lists `RUN-ID`, `--limit`, `--agent`, `--after` and `--json` before pinning.

```bash
cabal test shikigami-agent-test
"$(cabal list-bin exe:shikigami-local)" runs --help
just api-baseline-pin cli-shikigami-local
git diff -- api-baseline/goldens/cli
just api-baseline
just user-docs-validate
```

Commit each milestone with Conventional Commits and the plan trailers. Also include the
Plan 126 trailer when its Decision Log changes. An example for Milestone 1 follows.

```text
feat(core): index admitted agent runs from the action record

ExecPlan: docs/plans/146-index-every-admitted-agent-run-for-the-local-operator.md
Intention: intention_01m9z85majezdrg5qpx3xwh52j
```


## Validation and Acceptance

Accept Milestone 1 after its checks above pass, the regression with over 1000 events
visits every run, the real classifications agree with `deriveRunStatus`, and the
missing-instance test proves listing has no reconciliation side effects. Record both
the 10,000-run SQL measurement and timings for retained workflows.

Accept Milestone 2 after its checks above and this trial pass. In a fresh interactive
dev shell use a private PostgreSQL cluster and private config, grants and inbox. Use a
short socket path on macOS. Stop on any setup failure. Keep this shell for all blocks.

```bash
cabal build exe:shikigami-migrate exe:shikigami-local exe:shikigami-agent-run
export PATH="$(dirname "$(cabal list-bin exe:shikigami-local)")":"$(dirname "$(cabal list-bin exe:shikigami-agent-run)")":$PATH
trial=$(mktemp -d /tmp/shikigami146.XXXXXXXX)
echo "$trial"
export PGHOST="$trial" PGDATA="$trial/pg" PGDATABASE=postgres
export XDG_CONFIG_HOME="$trial/config" XDG_STATE_HOME="$trial/state"
export SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR="$trial/state/shikigami"
export SHIKIGAMI_SCHEMA="$PWD/schema" SHIKIGAMI_BEHAVIOR_PROVIDER=stub
export PG_CONNECTION_STRING="postgresql://$(jq -rn --arg x "$PGHOST" '$x|@uri')/postgres"
export DATABASE_URL="host=$PGHOST dbname=postgres user=$(id -un)"
initdb --auth=trust --no-locale --encoding=UTF8
pg_ctl start -w -l "$trial/postgres.log" -o "-k $trial -c listen_addresses=''"
trap 'pg_ctl stop -w -m fast -D "$trial/pg"' EXIT
"$(cabal list-bin exe:shikigami-migrate)" up
shikigami-local runs
shikigami-local new digest
shikigami-local run digest
shikigami-local run digest
shikigami-local runs
```

The first list is empty. Confirm the generated declaration's read grant in the terminal
on its first run. Expect two distinct successful `digest` rows, newest first, each with
duration and report. Start a third run using the configuration setting in
[Where a run's result goes](../user/outputs.md#approving-before-delivery).

```bash
shikigami-agent-run --set trust.tier=local-operator --set approval.require_outputs=local.report \
  --agent agents/proof/portable-note.dhall --payload '{"topic":"durable execution journals"}'
shikigami-local runs
shikigami-local approvals pending
shikigami-local runs --json | jq -e '.pendingApprovalAsks == 1 and .runs[0].activity == "parked"'
```

Expect `portable-note` to show `running (parked)` and the footer to name one approval.
Use the review id and run id printed for this trial only. Substitute them in the next
two commands. Resume with the same tier and declaration.

```bash
shikigami-local approvals resolve REVIEW-ID
shikigami-agent-run --set trust.tier=local-operator --set approval.require_outputs=local.report \
  --agent agents/proof/portable-note.dhall --resume RUN-ID
shikigami-local runs
shikigami-local runs RUN-ID
shikigami-local runs --agent digest --limit 1
shikigami-local runs --agent digest --json | jq -e '.pendingApprovalAsks == 0 and (.runs | length) == 2 and .next == null'
shikigami-local runs --limit 101
echo "$?"
```

The same run now succeeds with a report, the footer disappears, and detail still
prints the record and report. Follow the printed continuation command. It must return
only the older `digest` run, with no further cursor. Both JSON checks print `true`.
The last command prints 2 after the limit diagnostic.


## Idempotence and Recovery

The index only reads. Keep benchmark data in a disposable fixture. The only conditional
schema change is the additive index described in Milestone 1. If needed, check repeated
migration and preserve existing data. No workflow steps change.

The trial creates declarations, grants, runs and reports. Exit the trial shell to stop
its private server, verify shutdown and discard only the directory printed during
setup. Start afresh for another trial. Reusing the directory
would make `new` refuse an existing declaration and invalidate the expected counts.
Inspect `git diff` before and after each re-pin. Undo only your own mistaken hunks,
preserving unrelated edits. Repeating a correct pin should leave the diff unchanged.


## Interfaces and Dependencies

The plan uses only libraries already in the build. Hasql (`Hasql.Statement`,
`Hasql.Encoders`, `Hasql.Decoders`, `Hasql.Pool`) runs the index statement, as in
`shikigami-core/src/Shikigami/Record.hs`. Keiro's exported `Keiro.Workflow.Instance` types
(`WorkflowInstanceRow`, `WorkflowStatus (WfSuspended)`) are read through `RunFacts`. Status
comes from `Shikigami.AgentRun.Status` (new `gatherAdmittedRunFacts`, shared `classifyRun`, `RunStatusView`,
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

Revision note (2026-12-16). The review found that listing could reconcile an HTTP
receipt, lose a journaled report and pass a CLI check that never showed the options.
The revision isolates the read path, reconciles delivery evidence, measures retained
runs and gives each milestone a runnable baseline check and acceptance procedure.
