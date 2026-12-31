# The operator command line

Everything an operator can inspect or change from a terminal lives behind one
command, `shikigami admin`, which reads and changes a deployed service through its
database; `shikigami api` asks the running service over HTTP and `shikigami db`
manages its schema. This document maps questions to verbs, and records the
handful of behaviours that are surprising enough to cost you an incident if you
meet them for the first time at 3am.

An installed deployment runs `shikigami admin <command>` directly. In the Nix dev
shell, build the executables and put them where the front door finds them:

```bash
nix develop
cabal build exe:shikigami exe:shikigami-admin exe:shikigami-client exe:shikigami-migrate
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
shikigami admin <command>
```

`shikigami-admin <command>` and `shikigami admin <command>` take the same
commands. Database-backed verbs, including `agents sync`, need
`database.connection_string` resolved — from a config file,
`--set database.connection_string=…`, or the `PG_CONNECTION_STRING` environment
binding. `agents list`, `agents validate`, and `agents render-lifecycle` remain
available without PostgreSQL. `shikigami admin --explain-config` shows what it
resolved and from where.

`shikigami admin --help` groups its commands under Agents and runs, Authority, Work,
Record, a composed distribution's Packs, and Earlier spellings, followed by the
Keiro operator verbs. The earlier spellings `validate`, `render-lifecycle`,
`enqueue-run` and `resolve-approval` remain accepted beside `agents validate`,
`agents render-lifecycle`, `runs enqueue` and `approvals resolve`, and so does every
top-level spelling such as `shikigami enqueue-run`; scripts that use them keep
working.


## Where the verbs come from

Two halves, and it matters which is which when something behaves unexpectedly.

**Shikigami's own**: `agents`, `runs`, `flows`, `approvals`, `grants`, `mandates`,
`directory`, `objectives`, `workers`, `executions`, `resources` and `record`, and the
earlier spellings `validate`, `render-lifecycle`, `enqueue-run` and `resolve-approval`. These
are defined in this repository. The Kikan distribution's `kikan-shikigami` adds `stub-kawa`,
`stub-kanmon` and `publish-fixture`.

**Keiro's**: `wf`, `timer`, `outbox`, `inbox`, `pgmq`, `projection`, `shard`,
`snapshot`, and `stream`. These come from the `keiro-ops` package, whose command
tree is mounted whole into this binary. They are documented by Keiro
(`mori://shinzui/keiro/packages/keiro-ops`), and when one of them behaves in a
way this repository did not define, that is where to look. Their global options —
`--json`, `--force`, `--database-url`, `--allow-schema-drift` — belong to that
tree and work across all of them.


## Agent operations access

The [agent operations HTTP contract](../../contracts/operations/v1/README.md#recover-a-retained-receipt)
provides receipt and audit reads. It has no preview or submission route.
Migration 0063 creates an empty grant table. Neither an inspection token
nor an admin CLI grant enables a root stop through that API. No production
publisher installs these grants. Do not populate the table manually.
A stop closes admission permanently and lets already accepted work settle.

## Which verb answers which question

**"Which declarations and principals are joined, and is either side missing?"**
— `agents list`.

```bash
shikigami admin agents list
```

The table is the union of one completed manifest load report and one principal
directory snapshot. `MANIFEST` distinguishes `loaded`, `failed`, and `NO
MANIFEST`; `PRINCIPAL` shows the joined stable id or `NO PRINCIPAL`; and
`LIFECYCLE` shows `active`, `paused`, or `deactivated`. `ENABLED` remains the
declaration-local switch. A failed manifest's full Dhall diagnostic prints
below the table. `--json` gives the same states machine-readably.

When `directory.mode=disabled`, loaded declarations show `NO PRINCIPAL` and
`DISABLED`. That is explicit compatibility behavior, not proof that Meibo says
the principal is active. In file mode, an unreadable or invalid initial
snapshot makes the command fail closed, just as it does for a worker process.

`agents list` opens no database. It answers when PostgreSQL is down, which is
often exactly when you are asking.

**"What does the configured directory say, and would this agent be admitted?"**
— `directory check`.

```bash
shikigami admin directory check --principal agent_01h000000000000000heartbeat
cabal run kikan-shikigami -- directory check --principal agent_… --list --watch
```

It starts the directory exactly as a role does, from `directory.*` and the
composed packs' sources, so `meibo` mode needs the Kikan distribution's
`kikan-shikigami`. It prints the source and freshness bound, then the snapshot:
principal count, semantic `version`, the source's `revision` (Meibo:
`<datastore_id>@<newest source_position>`), when it was read and the last
refresh error. Then one admission line for `--principal` (an authoritative id)
or `--handle` (a declaration without an id): `admitted` with the principal's
handle and lifecycle, or `refused` with the reason: `principal lifecycle is
paused`, `unknown principal`, or `directory unavailable: directory snapshot is
stale …`. `--list` prints every agent principal. It exits 0 when admitted or
when no subject is named, 3 when refused, and 1 when the directory cannot start.

`--watch` keeps refreshing at `directory.refresh_interval_seconds` and prints a
timestamped snapshot and admission line whenever the version, the revision or
the decision changes, and a `refresh failed` line when refreshing starts failing.
Pausing the agent in Meibo shows a newer revision and `admission refused …
lifecycle=paused`; reactivating shows `admitted` again, without a restart. It
reads only; it never writes to the directory.

**"Persist what loaded and bind verified principals to existing grants."** —
`agents sync`.

```bash
shikigami admin agents sync
shikigami admin agents sync --json
```

Sync records the complete current manifest report in
`shikigami.agent_load_state`, including full diagnostics for failed manifests.
For each one-to-one declaration/principal join it fills null
`shikigami.sink_grants.principal_id` values or verifies the same id already
stored. It never creates or deletes grants and never replaces a different
principal id.

Each declaration without a principal, directory principal without a manifest,
failed manifest, disabled directory, or ambiguous join is printed as an
`ISSUE` and skipped. Those inventory gaps do not stop independent valid joins.
An existing conflicting grant principal prints `CONFLICT`, leaves every grant
row for that agent untouched, and makes the command exit non-zero. Repair the
identity deliberately and rerun; a clean rerun is idempotent and reports
`filled=0` with the verified count.

**"Keep a renamed agent's legacy memories available."** — `agents sync --alias`.

```bash
shikigami admin agents sync --alias old-agent-name=agent_01h000000000000000heartbeat
```

The option is repeatable. Each target is a principal id with an unambiguous current declaration/directory join.
Shikigami records the legacy name in `shikigami.agent_scope_aliases` and includes
that scope when recalling the principal's memories. It does not rewrite historical
Kioku rows. An alias already owned by another principal is a conflict.

**"How do I run the hermetic ChannelEgress downstream?"** — `stub-kanmon`.

```bash
SHIKIGAMI_KANMON_TOKEN=test-token \
  cabal run kikan-shikigami:exe:kikan-shikigami -- stub-kanmon --port 8090 --allow-conversation conv_55012
```

`--allow-conversation` is repeatable and defaults to `conv_55012` when omitted. The stub
accepts only `intercom/reply_to_conversation`, checks the token before parsing its body, and
deduplicates `(channel, idempotency_key)` in memory. Its state clears on restart, matching
Kanmon's current offline proof store. There is deliberately no token flag: the token comes
only from the secret `credentials.sinks.kanmon.token` setting, whose environment binding is
`SHIKIGAMI_KANMON_TOKEN`.

**"What is running right now?"** — `wf list`.

```bash
shikigami admin wf list --status running
```

`--status` may be repeated. `--name` filters to one workflow definition —
`shikigami.agent-run` for agent runs, or the conversation workflow name. Paging
is by keyset: pass the last row's name and id to `--after NAME ID`.

**"Why did these agents stop answering each other?"** — `conversations show`.

```bash
shikigami admin conversations show <conversation-id> [--json]
```

It prints each agent's conversation workflow id and epoch, the round, the wakes used and the
latest 20 decisions, with ids and names and no message text. See
[Agents in Danwa threads](../user/danwa-agents.md#see-why-an-exchange-stopped).

**"What happened to this run?"** — `runs show`.

```bash
shikigami admin runs show shikigami.agent-run <workflow-id>
```

This is the one verb that shows both halves of a run. Keiro holds the workflow
instance — status, generation, attempts, last error; kioku holds the session —
which agent ran, its focus, summary, error, and turn count. Neither library
knows about the other, so nothing but this command puts them side by side.

Both arguments are required, because a workflow instance is keyed by
`(workflow_name, workflow_id)`. The workflow id of an agent run is the run job's
idempotency key, which `runs enqueue` prints when it enqueues.

The session half reports one of four things, and they mean different things:

- the session's own fields — the normal case;
- **no session opened yet on this generation** — the run has not reached its
  session step. It may still succeed;
- **kioku refused to open a session** — the run is permanently over, and the
  refusal detail says why;
- **recorded by the run, but kioku has no session row for it** — the run
  journaled a session id that kioku cannot find. That is a real inconsistency,
  not a normal state.

For the workflow half alone, `wf show` reports more — children and awakeables —
and `wf journal` and `wf steps` decode what the run actually recorded.

**"What has this continuing worker accepted, and who owns it?"** — `workers inspect`.

```bash
shikigami admin workers inspect <session-id> --json --after -1 --limit 10
```

The bounded page contains session phase, owner epoch, assignment/result references,
event and consumed cursors, and pending checkpoint/handoff metadata. Page sizes
are 1–20. An active assignment stays visible outside the requested history page.
Instruction bodies, delegation snapshots and wake tokens are protected and are
not returned by inspection. Session facts outlive terminal workflow journals.

Control commands use the accepted parent identity, original root and fresh exact
action authorization. Stable operation keys identify the intended command:

```bash
shikigami admin workers send <session-id> --operation follow-up-2 \
  --expected-revision 7 --epoch 0 --instruction-file instruction.json
shikigami admin workers interrupt <session-id> --operation interrupt-2 \
  --expected-revision 7 --epoch 0 --assignment <assignment-id> \
  --instruction-file instruction.json
shikigami admin workers cancel <session-id> --operation close-2 \
  --expected-revision 7 --epoch 0
shikigami admin workers transfer <session-id> --operation handoff-2 \
  --expected-revision 7 --epoch 0 --workspace-provider <provider> \
  --workspace-resource <resource> --target <declared-agent>
shikigami admin workers reconcile <session-id> --operation reconcile-2
shikigami admin workers integrate <session-id> --operation checkpoint-2
```

An instruction file is a closed JSON object, at most 1 MiB:

```json
{
  "text": "Check the retained finding against the current criteria.",
  "objectiveRevision": 3,
  "assignmentRevision": 2,
  "criteriaRevision": 1,
  "selection": null
}
```

Send queues a separate assignment; interruption names one exact assignment and
waits for reconciliation. Cancel closes only an idle session with no queued or
unresolved work. Reuse the original operation key and input after a lost
acknowledgement. Conflicting reuse or stale revisions refuse; retry never creates
a replacement root. Reconcile continues the retained handoff operation.

Enable objective tracking and configure the accepted objective/assignment
associations for send, interrupt and result integration. Repository transfer and
handoff recovery also require the process-backed `workspaces` settings used by
workers: the private supervisor socket, expected server UID and bounded request
deadline. The CLI selects that same peer-checked client; it does not start a
supervisor. The CLI's Unix identity must be admitted by the supervisor's socket
policy. File-only or absent workspace settings supply no process fence, and
missing providers leave protected work refused or the handoff unresolved.

Flows, admitted `CoordinatingSkill` tools and operator commands share the same
command owner. Inspection and authorized idle closure remain available without
a process provider. Declaration text alone supplies no control authority.

**"How do I answer a human approval request?"** — `approvals resolve`.

```bash
shikigami admin approvals resolve <token> --approve
shikigami admin approvals resolve <token> --reject "reason"
```

Copy the opaque UUID token from the Danwa or Kizashi ask, not its stable `review_…` identifier.
Exactly one decision flag is accepted. The first signal exits zero and prints `resolved: true`;
unknown, timed-out, and already-resolved tokens exit 1 and print the same explicit false result.
This command does not run a resume pass. The supervised worker advances the approval child and
parent after the signal, so inspect the run or outbox separately when you need its final outcome.

**"This run is stuck."** — first find out how.

```bash
shikigami admin wf show shikigami.agent-run <workflow-id>
```

If it is genuinely stuck and should stop, `wf cancel`. If a worker died holding
its lease and the instance is not being picked up, `wf lease release`. If it
failed terminally and should be retried from its journal rather than abandoned,
`wf resurrect`. Cancel is not the answer to all three, and using it for the
second loses the run.

```bash
shikigami admin wf cancel shikigami.agent-run <workflow-id>          # preview
shikigami admin wf cancel shikigami.agent-run <workflow-id> --force  # do it
```

**"Jobs are disappearing."** — look in the dead-letter queue.

```bash
shikigami admin pgmq dlq read --queue shikigami_run_jobs
```

Each row carries the reason it was dead-lettered and the original payload. Once
you have fixed whatever rejected them:

```bash
shikigami admin pgmq dlq redrive --queue shikigami_run_jobs --force
```

Read [the DLQ gotchas](#the-two-dlq-gotchas) before you do — both of them bite
here.

**"Sinks are not being delivered."** — `outbox backlog`, then `outbox list`.

```bash
shikigami admin outbox backlog
shikigami admin outbox list --source shikigami --status pending
```

`outbox backlog` counts claimable rows; a number that only grows means the
publisher loop is not running or not succeeding. `outbox show <id>` inspects one
row. `outbox requeue-stuck` returns rows abandoned mid-publish by a dead worker,
and `outbox maintenance-pass` runs the routine sweep.

**"Timers are not firing."** — `timer stuck list`.

```bash
shikigami admin timer stuck list --min-age 5m
```

Timers left in `firing` by an interrupted worker show up here. `timer requeue`
returns one to the scheduled queue, `timer cancel` withdraws it, and
`timer dead-letter` abandons it with a recorded reason.


## Nothing changes without `--force`

Every mutating verb from the Keiro half previews by default: it prints what it
would do, prints the exact command to run for real, and exits non-zero.

```text
$ shikigami admin wf cancel shikigami.agent-run heartbeat:evt:0aa8…
preview only; re-run with --force: 'keiro-ops' 'wf' 'cancel' 'shikigami.agent-run' 'heartbeat:evt:0aa8…' '--force'
operation  name                 id                  disposition       status
---------  -------------------  ------------------  ----------------  ---------
cancel     shikigami.agent-run  heartbeat:evt:0aa8…  already_terminal  completed
```

Two things to know about that message. It says **`keiro-ops`** because the
mounted tree composes its own name; substitute `shikigami` and the rest of the
line is correct as printed. And the non-zero exit is the contract, not a
failure — scripts must not treat it as one.

`pgmq dlq purge --force` additionally prompts on standard input for the queue
name, unless `--json` is also passed, in which case it proceeds unprompted.
Be careful automating it.

Every invocation of a Keiro-half verb emits two JSON audit lines on stderr, one
before and one after, sharing an `invocation` id:

```json
{"command":"pgmq dlq redrive --queue shikigami_run_jobs --force","event":"operator.ops.invoked","invocation":"c76fdbdd-…","level":"info","ts":"…"}
{"command":"pgmq dlq redrive --queue shikigami_run_jobs --force","event":"operator.ops.finished","exit_code":0,"invocation":"c76fdbdd-…","level":"info","ts":"…"}
```

They name the command and the exit code, and deliberately claim nothing about
the outcome — see [exit codes](#an-exit-code-is-not-an-outcome). Any
`--database-url` value is redacted before the line is written.


## The two DLQ gotchas

**`--queue` names the live queue, not the dead-letter queue.** Pass
`shikigami_run_jobs`; Keiro derives `shikigami_run_jobs_dlq` from it. Passing the
DLQ's own name does not merely double the suffix — a queue name already ending in
`_dlq` gets hashed, so you address a queue that does not exist.

**`pgmq dlq read` hides for 30 seconds what it shows you.** The read takes a 30
second visibility lease so concurrent inspections do not collide. A `redrive` or
`archive` issued inside that window can only claim *visible* rows, so it reports
`affected 0` — while the preview, which counts queue length including invisible
rows, cheerfully said it would affect them all:

```text
$ shikigami admin pgmq dlq read --queue shikigami_run_jobs      # 1 row shown, now hidden for 30s
$ shikigami admin pgmq dlq redrive --queue shikigami_run_jobs   # preview: available 1, would_affect 1
$ shikigami admin pgmq dlq redrive --queue shikigami_run_jobs --force
redrive    shikigami_run_jobs  0                          # <-- nothing moved
```

Nothing is wrong and nothing is lost. Wait out the window and redrive again.
The failure mode to avoid is concluding that redrive is broken and reaching for
`purge`.

Redrive is at-least-once by design: a crash between re-enqueueing a payload and
deleting the DLQ row leaves it in both places, so handlers must be idempotent.


## Two refusals that look like bugs

### Schema drift

Every Keiro-half invocation checks the live schema against the one its binary was
built for. Drift is reported as a warning on reads, and **refuses** any mutation:

```text
refusing mutation because the live schema differs from this binary; inspect the
warnings or pass --allow-schema-drift
```

`--allow-schema-drift` is right there and is almost never the answer. Drift means
the database has not been migrated to what this build expects; the fix is
`just migrate`. Reach for the flag only when you have read the warnings and
decided the difference is irrelevant to the command you are running.

Relatedly, `keiro-migrations` requires **PostgreSQL 18**. On any other major
version every one of these verbs fails before it runs, read-only ones included,
with `schema verification failed: UnsupportedPostgresVersion N`. The dev shell
pins PostgreSQL 18 for this reason.

### An exit code is not an outcome

`wf cancel --force` against an instance that has already finished reports
`already_completed` and exits **zero**. It did not cancel anything — there was
nothing left to cancel, and saying so is the honest answer. The same holds for
the other mutating verbs: read the `outcome` or `disposition` column, not the
exit status. This is why the audit lines record the command and exit code but do
not claim a verb-specific outcome; nothing at that layer can observe one.


## What is mounted but has no target here

`outbox dead-letters list` requires `--dispatcher NAME`, naming a process-manager
or router dispatcher. Shikigami has no process-manager or router dispatcher registered, so there
is no dispatcher to name. Its RunEvidence, execution and worker-session aggregates
and query models do not create such a dispatcher. It is present because the Keiro tree
mounts whole, not because it answers a question here.

The mounted `projection`, `shard`, `snapshot`, `stream`, `inbox` and `rebuild`
commands operate Keiro machinery. Shikigami registers application projection
catalogs; use their owning APIs and preserve-only operations. Rich execution,
worker-session and evidence payloads cannot be reconstructed from compact lifecycle
events. See [the domain inventory](../architecture/shikigami-domain-inventory.md).


## Related documents

- [`configuration.md`](configuration.md) — every configuration key, including
  `database.connection_string` and `agents.directory`.
- `docs/adr/0001-declare-only-what-the-runtime-executes.md` — why this document
  names what a verb cannot answer instead of quietly listing it.
- `docs/adr/0018-a-workflow-that-ends-is-re-keyed-by-epoch.md` — why inspecting a
  conversation workflow inspects one epoch of it.
- `docs/adr/0021-operator-verbs-wrap-the-owning-library.md` — why the substrate
  verbs are mounted from Keiro rather than written here.

## Foreground model/agent launches

The light agent package supplies `shikigami agent launch interactive` for attended sessions and `shikigami agent launch unattended agent run|show|list` for mounted Baikai named jobs. Explicit safety and operator ceilings remain mode-specific. These return process results and create no durable run, memory session or sink receipt. See [Baikai execution](baikai-execution.md) for configuration, exit semantics and login ownership.

The public HTTP equivalent of the declared-agent inventory is `GET /agents`
(with Relay pagination) and `GET /agents/{agentName}`. The typed client exposes
`shikigami api agents list` and `shikigami api agents show NAME`. These read
the server deployment’s boot-time declarations and its current lifecycle directory.

The HTTP run resource is `GET /agents/{agentName}/runs/{runId}`; the acceptance
index is `GET /agents/{agentName}/runs`. The typed client provides `runs show`,
`runs list`, and `runs wait`. Wait exits 0 on success, 1 on failure/cancellation,
2 on timeout, and 3 on a transport or problem response. `runs show --json` in the
operator CLI adds the same derived lifecycle alongside its existing workflow and
session objects. Supply the returned workflow UUID verbatim.

For an HTTP-accepted run without a workflow, status reads reconcile a matching
dead-letter entry by its original queue message id and persist a terminal receipt.
This covers automatic exhaustion before the domain handler runs. The matching
entry stays available for operators; its DLQ read count increases. An entry leased
by `pgmq dlq read` can delay reconciliation until that 30-second lease expires.

Retain DLQ entries until their HTTP runs have been reconciled. Before archive,
redrive or purge, run `shikigami api runs show AGENT RUN_ID` or
`shikigami admin runs show shikigami.agent-run RUN_ID --json` for each corresponding
accepted run and verify `failed` with `dead_lettered`. If the read is unavailable
or still accepted, keep the evidence and retry after any inspection lease expires.
The operator JSON command works before a workflow exists, with null workflow and
session objects. Once recorded, the receipt survives archive, purge and restart;
redrive may later create a workflow whose lifecycle takes precedence. Destructive
DLQ commands do not enforce this retention policy, and cleanup before
reconciliation can erase the only evidence. See
[ADR 0050](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md).

## Proposals

Read and govern unrequested work; see [Operating unrequested work](unrequested-work.md).
Reads need the database. Installing or revoking a policy and pruning act as the configured
local operator.

```bash
shikigami admin proposals inspect --json --fail-when-exhausted
shikigami admin proposals list --status pending --limit 20 --json
shikigami admin proposals candidates --principal agent_shikigami_proposer --json
shikigami admin proposals admissions --json
shikigami admin proposals policy install --file policy.json --json
shikigami admin proposals policy list --json
shikigami admin proposals policy revoke POLICY --expected-revision 0 --json
shikigami admin proposals prune --before 2026-10-01T00:00:00Z --batch 1000 --json
```

## Objectives

Enable tracking explicitly and record a local operator identity:

```bash
export SHIKIGAMI_OBJECTIVES='{"enabled":true,"operator":"local-operator","administration":"OwnObjectivesOnly"}'
shikigami admin objectives create --operation-key delivery-create --file create.json --json
shikigami admin objectives inspect OBJECTIVE --after 0 --limit 20 --json
shikigami admin objectives history OBJECTIVE --limit 20 --json
shikigami admin objectives command OBJECTIVE --operation-key delivery-next --expected-revision 0 --file command.json --json
```

The create file contains `title`, `goal`, `instructions`, a nonempty `criteria`
array and `external` references. The command file contains a closed command such
as `{"tag":"SetNextAction","contents":["Review combined artifact"]}`. Each
criterion has `key`, `description`, `kind` (`Automatic` or `HumanVerifiable`) and
`journeyRequired` (boolean).

Retry the exact operation key, expected revision and document after an uncertain
response. An identical replay returns its original receipt; changed input under
that key conflicts. A stale fresh command also conflicts. `inspect` pages safe
criterion, assignment, evidence and result-reference metadata, excluding
instructions and result bodies. Follow `next` as the next `--after` offset while
the objective revision stays unchanged; restart paging when that revision changes.
`history` shows accepted receipts in increasing revision order with recorded
principal attribution. Use the last receipt revision as `--after` for the next
page. Pages default to 20 and cap at 100; input files cap at 1 MiB.

The configured operator is a separate principal. `OwnObjectivesOnly` requires
membership; explicit `AdministerAll` permits administration across objectives.
Neither flags nor JSON can impersonate an API caller or agent. The authenticated
HTTP counterpart and exact envelopes are documented in
[the objective API](../api/objectives.md).

See [operating objectives](objective-tracking.md) for source settlement, retention,
creation policy and reproducible qualification.

## Objective trackers

The configured local operator uses the same protected tracker owner as HTTP. The
commands are kernel commands, but a connection opens only through a provider a composed
pack installs: the Rei provider is the Kikan binding's, so a Rei connection needs the
distribution's `kikan-shikigami` (plan 135, M4).

```bash
shikigami admin objectives trackers bind OBJECTIVE --file bind.json --json
shikigami admin objectives trackers inspect OBJECTIVE --binding BINDING --json
shikigami admin objectives trackers proposals OBJECTIVE BINDING --limit 3 --json
shikigami admin objectives trackers deliveries OBJECTIVE BINDING --after KEY --limit 3 --json
shikigami admin objectives trackers command OBJECTIVE --file command.json --json
shikigami admin objectives trackers operation OBJECTIVE OPERATION --json
```

Bind and provider reads return durable queued operations for a configured worker.
Local decisions return their original receipt on exact replay. Commands carry a
closed versioned envelope with operation key and request; no flag impersonates an
HTTP caller, agent or external performer. Histories distinguish provider-proved
and operator-attested delivery. See [the user guide](../user/objective-trackers.md)
for document examples and [operations](objective-trackers.md) for permissions,
reply bounds, incarnation replacement and Unknown recovery.
