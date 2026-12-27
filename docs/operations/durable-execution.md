# Skill execution policies

New leaf Skill agent runs and conversations freeze their instructions, initial
input, exact model selection, tool menu and harness policy before starting the
durable execution child. Model and tool outcomes are protected accepted facts.
Changing a manifest or process default applies to new assignments. Unfinished
work still requires the exact pinned binding and fresh authorization.

Set operator policy through `behavior.harness` in YAML, `--set`, or the JSON
environment variable `SHIKIGAMI_BEHAVIOR_HARNESS`. For example:

```yaml
behavior:
  harness:
    maxModelTurns: 12
    outputRepairs: 2
    recoveryAttempts: 2
    contextBytes: 262144
    keepRecentMessages: 4
    deniedTools: [delete]
    humanTools: [publish]
    permissionSeconds: 600
    output: {tag: NonemptyReply}
    summaryTokens: 512
```

The defaults are eight model turns, zero repairs, 262144 context bytes, four
recent messages, no added tool restrictions, a 900-second permission window,
any reply, two safe recovery attempts per logical operation and no model-assisted summary. Summaries and output repairs consume
ordinary model turns and actual resource allowances. A summary cannot request
tools. Required context overflow refuses explicitly. Compaction preserves the
current request, complete tool groups and supported signed continuations; it
does not reset accounting or grant authority.

New Skill admissions pin the selected model window and reserve the configured
maximum output (or the model maximum when unset). Missing or changed limits
refuse dispatch. The first estimator charges one token per encoded UTF-8 byte,
plus 256 tokens for framing. It includes the frozen tool menu except on summary
requests. The serialized context also has its own byte ceiling. The worker
checks the assembled request again before calling the provider.

Protected input coverage records the original positions retained, summarized
or omitted with summaries disabled. Counts can be inspected without displaying
message contents. When compaction needs a summary, one quarter of the available
context bytes, up to 4096 bytes, is reserved for its label and escaped text.
The entire summary source must fit in a separate request. Oversize results,
blank text, tool calls and token cutoffs stop the execution after accounting
for the attempt. Coverage describes which inputs were supplied. It cannot
guarantee the accuracy of generated prose.

Set `behavior.harness.prefixSummaries: true` alongside a positive
`summaryTokens` to enable prefix selection on newly admitted durable Skill
runs. A declaration can turn summaries off with `summaryTokens: 0`.
Conversations, ephemeral execution and session-backed CLI models keep the
ordinary rules. Deploy the new readers before changing the setting. Turning
it off affects new admissions only.

At pressure, the worker tries the shortest contiguous sequence of complete
older groups that leaves room for a labeled summary and the entire suffix.
It preserves the request even when history precedes it. A mandatory group
ends the search. If no cut fits, ordinary covered selection applies. The
worker checks the protected request and settled response again at admission.
An inconsistent proof or an oversized or incomplete blocking answer stops
the run without resampling. Search results select the next ordinary menu,
and only accepted tool receipts can update a page notice.

A summary for a repair requires two remaining turns. Its receipt returns to
validation of the original response. Only the matching repair spends the repair
allowance. Restart reuses the retained summary and correction. Older snapshots
keep their original selection rules.

An agent can narrow operator policy with the canonical Dhall schema:

```dhall
let S = ../../schema/Agent.dhall

in S.Agent::{
     name = "bounded-worker",
     trigger = S.Trigger.Event { eventType = "work.requested" },
     behavior = S.Behavior.Skill { path = "agents/skills/triage-note" },
     harness = Some (S.Harness::{
       maxModelTurns = Some 6,
       output = Some S.OutputRequirement.NonemptyReply,
       deniedTools = [ "delete" ]
     })
   }
```

Agent overrides lower turn, repair, recovery, context, permission and summary ceilings;
retain at least the operator's recent-message minimum; and add denials or human
requirements. They cannot enable summaries when the operator disabled them.
Output requirements compose, including the union of required JSON fields.
The JSON output form for required fields is
`{"tag":"JsonFields","contents":["result","evidence"]}`. Tool names are exact
offered names. Naming a tool in policy grants no capability or external action.
Permission binds one accepted operation, immutable scope and absolute expiry.
Approval is followed by fresh external authorization before dispatch.

Supported operator ranges are 1–10000 model turns, 0–10 repairs, 1024–1048576
context bytes, 1–1000 recent messages, 0–100 recovery attempts, 1–86400 permission seconds and 1–32768
summary output tokens. `summaryTokens: 0` disables summaries. Unknown options and
invalid values fail configuration resolution. Root resource and admitted profile
limits still apply. `worker.run_timeout_seconds` bounds individual external
attempts; the durable executor additionally caps one attempt at 3500 seconds.

`shikigami agent run` opens the store, accepts durable work and locally drives
only its accepted execution child through the same fenced executor as workers.
It does not drain other queue entries. A human decision or existing live claim
leaves the run accepted for a later durable wake. Its local workspace provider
must remain available to unfinished tools; this adds no cross-process workspace
recovery provider.

`shikigami agent behavior` opens no database. It applies the same pure policy rules
and retains a protected in-memory recording during the invocation. Its
`execution.mode` log explicitly reports `ephemeral` and `resumable: false`.
Human permission requests refuse with guidance to use the durable command.
Native tools use a private empty nested-model registry, and uncertain outcomes
are never automatically retried. Other behavior arms keep their existing runner.

Existing coarse workflow populations retain their recorded branch. Activation
and rolling forward follow [workflow versioning](../workflow-versioning.md).
Conversations retain their existing atomic reply owner and base tools;
capability overlays remain unavailable for that lifecycle.

A lost dispatched transport remains unknown. Trusted repeatable observations and
idempotent effects may spend a fresh attempt under the same accepted input and
logical key; uncertain effects await reconciliation. The old reservation stays
held, so finite active capacity can refuse a safe retry. Recovery refusal leaves
the original unresolved operation intact. Historical policies with no
`recoveryAttempts` field retain a zero allowance.

A replacement can finish while an older actual attempt still awaits a receipt.
`pendingReceipts` exposes that count. A late former-owner receipt settles its own
actual accounting without replacing the chosen output or advancing the cursor.
Partial invoice uncertainty remains visible in the resource ledger. Duplicate
queue delivery or receipt publication never authorizes another physical effect.

Inspect accepted work without acquiring replay-body access:

```bash
shikigami admin executions inspect EXECUTION --json
shikigami admin executions inspect EXECUTION --json --after 19 --limit 10
```

The versioned JSON includes the observed phase/revision, logical cursor, model
turns/repairs, pending receipts, public selection binding, protected payload
references and resource holds. It pages operations in ascending position, with
at most 20 per page and 10 attempt summaries per operation. `nextAfter` continues
history pagination; active work appears separately even when it is outside the
page. Attempt counts and `attemptsTruncated` make truncation explicit, with live
and unresolved attempts prioritized. Snapshot/input/output bodies, arguments,
credentials and wake tokens are excluded. Inspection is observational; a displayed
revision does not authorize dispatch or mutation.

Observation timers use the serving process's existing bounded timer pass. Keiro
requeues an ordinary timer left `Firing` for five minutes, and the generation-bound
handler repairs the original wake idempotently. A stale generation is cancelled
without appending to a successor journal. No second timer loop is required.

## Optional background summaries

Apply migration 0061 and upgrade **all** queue consumers, resume workers,
timer handlers, replay and usage readers before enabling this on a worker.
Set the shared execution capacity to at least two and check database pool
headroom as described [below](#shared-execution-capacity). For example,
add these keys to the operator's existing `behavior.harness` mapping.

```yaml
prefixSummaries: true
summaryTokens: 512
backgroundSummary:
  leadBytes: 32768
  minSavedBytes: 8192
  waitSeconds: 10
```

The two positive byte values must fit within `contextBytes`. The worker
considers a full ordinary turn after submitting its foreground job. With
less than `leadBytes` left under the context and pinned model limits,
it looks for the earliest complete prefix that saves at least
`minSavedBytes` after the summary reserve. It skips the launch when
the assignment, root or turn budget cannot cover the extra call, another
answer and the remaining repair allowance. Ordinary tickets have priority
across roots and optional work leaves at least one slot for ordinary work.

Only new durable Skill runs on the supported stateless bindings can start
this work. The allowlist covers OpenAI Chat Completions, OpenAI Responses,
Anthropic Messages and the built-in test stub. The local foreground runner
does not launch candidates. Removing `backgroundSummary` restores synchronous
selection for new runs. Keep compatible workers draining older admissions.

**Cost and recovery.** Each acceptance debits a model turn, including a
later unsent withdrawal. A discarded send still counts as a sent summary.
An unresolved send keeps its charge. The resume worker checks for missed
deliveries every five seconds and republishes the same unsent reference
for up to two minutes. It never repairs a delivery by resending a dispatched
call. Check `worker.summary.recovery_failed` for recovery errors. Keep the
protected result and receipt until settlement, even after cancellation.

The driver proceeds while a full request fits. At pressure the first join
sets an absolute deadline, preserved across wake replacement.
`waitSeconds` accepts 1 through 86400. Earlier assignment, root and
candidate cutoffs apply, including a one-hour candidate lifetime. The wait
uses no executor slot. A ready result must still pass coverage, current
menu and request-size checks. On expiry an unsent candidate is fenced off
before synchronous selection. A definitive refusal or unusable result may
also fall back within the remaining budget. An unresolved dispatch at the
deadline fails the foreground request. A late receipt can settle accounting
but cannot change the verdict.

Execution inspection includes `backgroundSummary`. Starts count accepted
candidates. Skips count submitted ordinary turns without a candidate on
an enabled execution. Hits count adoptions, waits count candidates joined
at least once, and discards count definitive unused results or withdrawals.
Reasons group the current dispositions. Compare these with `ModelSummary`
attempts in run usage. The run explanation shows a background dependency
only for a matching active wait. A ready summary alone never blocks a run.

## Shared execution capacity

`worker.capacity` configures independent positive `execution` and `advances`
bounds (each 1..128). Both default to one. The worker validates database pool
headroom before intake and uses `advances` through the central workflow options
owner. All runtime replicas share the persisted execution limit; each executor
claim checks it together with its root reservation and attempt fence.

For example, an initially qualified two-call worker can use:

```bash
export SHIKIGAMI_WORKER_CAPACITY='{"execution":2,"advances":2}'
```

Initial configuration may bootstrap the shared limit once. Later changes supply
the observed revision as `expectedRevision`; mismatched replica configuration
refuses startup. An operator can read the small control record using the same
administrative database connection used for migration:

```sql
SELECT maximum, revision FROM shikigami.execution_capacity;
```

If the returned revision is 1, a configuration lowering execution to one is:

```bash
export SHIKIGAMI_WORKER_CAPACITY='{"execution":1,"advances":2,"expectedRevision":1}'
```

Existing permits drain without cancellation or duplicate work. A trusted executor releases its runtime permit after its local dispatch has
returned or unwound. A process that dies cannot do that, so each process claims
under an enrolled instance and holds a PostgreSQL session lock on it while any of
its executors is in flight ([ADR-132](../adr/0132-a-stopped-process-instance-releases-its-runtime-permits.md)).
When that lock is free, none of the instance's executors is running, and the next
claim reclaims the runtime permits of its dispatched attempts. Otherwise,
dispatched attempts retain occupancy until factual reconciliation; lease expiry
alone cannot free them. While executing, a process therefore holds one database
connection outside its pool. To see which permits are held and by which instance:

```sql
SELECT t.ticket_key, t.phase, t.instance_id, i.started_at
FROM shikigami.execution_capacity_tickets t
LEFT JOIN shikigami.execution_instances i USING (instance_id)
WHERE t.phase = 'active';
```

A worker that logs `execution.instance.lost` has lost its lock connection and
re-takes the lock on a fresh one for its next executor. A worker that logs
`execution.instance.refused` could not enroll, and claims without an instance,
whose permits only settlement releases. Unknown root usage remains authoritative even after local execution stops
or runtime capacity is increased. Capacity
pressure acknowledges only the current queue delivery; the accepted driver's
bounded timer repairs delivery of the same reference, without spending a provider
retry or allocating a replacement operation.

The `ExecutionCapacity` worker tests qualify shared last-slot admission, bounded
rounds between ready roots, lowering and stale-replica refusal. The PostgreSQL
`ExecutionTranscript` barrier test holds two fixture provider calls open through the production executor,
records overlapping execution intervals, advances an unrelated workflow and
checks that both permits settle. Typed coordinator decision execution is a
separate acceptance gate in plan 85.
