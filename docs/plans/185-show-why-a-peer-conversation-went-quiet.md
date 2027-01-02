---
id: 185
slug: show-why-a-peer-conversation-went-quiet
title: "Show why a peer conversation went quiet"
kind: exec-plan
created_at: 2027-01-01T20:56:44Z
intention: "intention_01mb9gmgt1e9zs5kv6j1gk50re"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2027-01-01T20:56:44Z
---

# Show why a peer conversation went quiet

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).
Implement this plan from its first milestone to its last without stopping for confirmation
between milestones. Pause only for something that needs the user's judgment, such as a
material deviation from this plan.


## Purpose / Big Picture

A person asks `planner` a question. The last reply says `granted` for `researcher` and
then the thread goes quiet. The operator needs to know whether anyone picked up the
request, when that happened and whether there was an answer. Today the same record can
mean the worker stopped, the peer is thinking or the peer failed.

After this change, run `shikigami admin conversations show "$C"` with the conversation
id in `C`. Follow the person's message and each permitted handoff separately, even before
the peer has appeared in the thread. See when each state began, which names were refused
and how many wakes the round allowed. The same facts are available with `--json`. A new
reader must be able to explain [all eight cases](../evidence/plan-182/quiet-conversations.md)
from these records and a field guide, without reading the messages, the queue or a log.


## Progress

- [ ] M1. A stored decision distinguishes a refused name from silence and preserves the round's limit across replay, a settings change and a later round.
- [ ] M2. Inspection follows a person's message and each granted peer from intake through an answer or the single recorded failure, including before a lane exists.
- [ ] M3. The operator command and guide explain those facts in text and JSON, with bounded history and no message bodies.
- [ ] M4. A real stop and restart shows every transition, and a fresh reader explains eight of eight shuffled records without seeing the causes.


## Surprises & Discoveries


## Decision Log

- 2027-01-01. Build on [Plan 182](182-tell-the-thread-and-the-operator-when-a-conversation-turn-fails.md).
  It owns turn failure, notice and recovery. Join its failure by the exact message and
  agent. A failure cannot disappear because a newer message succeeded or twenty other
  failures pushed it off the command's page.
- 2027-01-01. Treat a grant, the posted reply that carries it and each recipient's turn as
  distinct facts. Use the sender's delivery receipt to connect them. A later turn on the
  same lane could answer an unrelated question. A stalled state alone cannot establish
  that a process has died.
- 2027-01-01. Fix the allowance when a new round first counts a reply. The current code
  consults the live setting for every decision, which can change the budget halfway
  through a round. This makes the fixed allowance in ADR 158 enforceable and auditable.
  Changing the setting in either direction takes effect with the next round.


## Outcomes & Retrospective


## Context and Orientation

[IR-37](../improvement-requests/show-why-a-peer-conversation-went-quiet.md) is about
the local operator's record for a peer conversation. In the January 1 experiment a
reader explained four of eight cases. The record collapsed a forbidden proposal into
`none` and provided no progress after `granted`. [IR-38](../improvement-requests/serve-peer-conversations-on-the-operations-api.md)
owns the later permission, list and paginated API. Do not add routes, a UI, a process
monitor, a new retry policy or new grants here.

At planning revision `591a621c` all five Plan 182 milestones remain open. Its proposed
`shikigami-core/src/Shikigami/Agent/Conversation/Failure.hs` and
`shikigami.conversation_turn_failures` do not exist yet. Schedule this work after
Plan 182. Verify its migration, `rememberFailedTurn`, `failures` view and same-thread
recovery in the tree before integrating M2. M1 can proceed independently if needed.
If that prerequisite is still absent, record the dependency and finish independent
work. Never substitute a second failure writer or silently treat failed turns as running.

[Plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md) and
[ADR 158](../adr/0158-each-agent-has-its-own-lane-in-a-conversation-and-a-person-bounds-how-often-agents-wake-each-other.md)
define the unit of work. A lane is one agent's workflow and session in one conversation.
A turn answers one incoming message on that lane. A round counts how often agents may
wake each other after a person writes. A wake here is permission for one named peer to
respond. The kernel's internal signal for the next message is a different mechanism.
An agent opening a thread spends no wake. All the recipients of a counted reply fit in
the remaining allowance or none are granted. An author outside the peer directory counts
as a person. The directory alone decides who may address whom.

[ADR 9](../adr/0009-kafka-offsets-advance-only-after-durable-dispositions.md)
requires the durable inbox disposition and job send to commit together.
`shikigami-workers/src/Shikigami/Trigger/Intake.hs` chooses recipients in
`prepareEventHits` and enqueues inside `eventInboxHandler`. A job may wait here before
`shikigami-workers/src/Shikigami/Agent/RunJob/Worker.hs` submits it to a workflow.
[ADR 58](../adr/0058-conversation-acceptance-and-wakes-retain-their-generation.md)
separates accepted input from a finished turn. While one turn runs, the workflow can
accept the following message for the next generation, its next journal after rotation.
[ADR 18](../adr/0018-a-workflow-that-ends-is-re-keyed-by-epoch.md) and
[ADR 155](../adr/0155-one-module-builds-every-workflow-id.md) keep an idle restart
in a separate epoch. Keep the established workflow ids and rotation.

In `shikigami-core/src/Shikigami/Agent/Conversation.hs`, `decideReply` reserves wakes
in a transaction **before** `recordAssistantTurnAndEnqueueReply` stores an assistant
turn and its outgoing message. That outgoing message waits in a durable outbox.
[ADR 22](../adr/0022-the-journal-ends-at-enqueue-and-receipts-own-delivery-truth.md)
gives publication evidence to the sink receipt. In
`packs/danwa-pack/src/DanwaPack/Output/Client.hs`, `post` returns the posted message id
after adding the mentions. `packs/danwa-pack/src/DanwaPack/Conversation.hs` decodes the
next addressed event. If the question is `m1` and the reply is `m2`, the decision is
keyed by `m1`. The recipient processes `m2` with parent `m1`. Both agents could have been
asked the same question. Parent alone is ambiguous.

[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) require
exact owner evidence. Keep inspection within Shikigami's records and supported reads.
[ADR 156](../adr/0156-danwa-and-the-kafka-intake-are-packages-of-their-own-beside-the-kikan-binding.md)
keeps Danwa protocol knowledge in the pack. [ADR 157](../adr/0157-a-danwa-distribution-authorizes-its-own-posts-and-nothing-else.md)
requires both output grants and the standalone authority for the live test.

Follow [workflow versioning](../workflow-versioning.md),
[ADR 4](../adr/0004-one-options-value-and-a-checked-patch-set.md),
[ADR 12](../adr/0012-a-declared-workflow-body-only-grows-behind-a-patch.md) and
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).
Add repeatable writes inside existing operations. Keep step names, order, result
meanings, codecs, seeds, `continueAsNew` and Plan 182's patch branches intact. This
requires no new journal step. A declared step change would require a real guarded
branch in `domain/shikigami/conversation.keiro`, checked patch registration and replay
tests. Preserve the constructors of the channel port and the journaled `InboundMessage`
in `shikigami-core/src/Shikigami/Agent/Conversation/Channel.hs`, consistent with
[ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md).


## Plan of Work

### M1. Preserve the decision the agent received

Start with `shikigami-migrations/sql-migrations/0069-conversation-rounds.sql` as a
reference. Create the additive migration in Concrete Steps. Add nullable integer
`wake_limit` checked from 1 to 100 to both `shikigami.conversation_rounds` and
`shikigami.conversation_round_replies`. The first table retains only the current round,
so each reply needs its own snapshot to explain old rounds. Add nullable `refused text[]`
and `refused_truncated boolean` to the reply table. Require both or neither, at most
eight entries and no null elements. Leave old facts null. Use idempotent DDL.

In `shikigami-core/src/Shikigami/Agent/Conversation/Round.hs`, extend `lockRoundStmt`,
`roundOfReply` and the inserts and updates in `reserveWakes`. Under the current row
lock, initialize the limit only when opening a new round, including an agent-opened
round. Use that value for both the all-or-none test and the saved decision. Preserve
shared openers, late-message ordering and the lookup before spending again. For a
legacy round whose original limit is unknowable, leave its round limit null, apply the
configured limit to each further reservation in that legacy round as before and save
the actual limit on each new reply. Start freezing with the next round.

Reuse `addressedPeers` in `shikigami-core/src/Shikigami/Agent/Conversation/Peer.hs`.
At `decideReply` pass the ordered `NotPermitted` tokens beside the permitted peers.
Only permitted peers enter `addressed` or count toward the budget. Store the first eight
distinct refused tokens in proposal order, each at most 64 Unicode code points. Replace
controls, format characters including bidi overrides, and line separators with a visible
replacement character before storage. Flag any omission, shortening or replacement.
Store an empty array and false for a new reply with none. Never store a line of prose,
turn a refused token into an agent id or use it to address someone. Keep the existing
event and use safe bounded values for its name. A repeated reservation keeps the original
evidence even after configuration changes and emits no new decision event.

Extend `shikigami-core/src/Shikigami/Agent/Conversation/Inspection.hs` to return the
snapshots on `RoundView` and `ReplyView`. Keep existing labels, including `none` when
all proposals were refused. Update constructors in the server and core tests in the
same change. Run M1's commands. Read the result of a real reservation through
`inspectConversation` and its JSON encoder before proceeding. A refusal and an ordinary
finish must now differ even though both decisions say `none`.


### M2. Follow the message before a lane exists

Add the second migration and a small Haskell module
`shikigami-core/src/Shikigami/Agent/Conversation/Progress.hs`. Register it in the
internal library and re-export it through `shikigami-core/shikigami-core.cabal` for
the workers. Keep the Hasql statements and typed helpers together. Store one
`shikigami.conversation_turn_progress` row per `(conversation_id, message_id, agent_name)`.
Use that primary key, the speaker kind (person or peer), author and recipient participant
ids, optional parent message id, and nullable `skipped_at`, `queued_at`, `started_at` and `answered_at`
of type `timestamptz`. Store the answer's enqueue outcome and, only for an enqueued
answer, its exact receipt context. Require all context fields together. Index the
conversation and speaker kind with descending first observation time and deterministic
message and agent tie breaks. Store neither a failure nor a mutable state label.
The decision's existing granted names are already the inventory of expected wakes.
In this migration also add nullable `sender_participant` and `recipient_participants`
to `shikigami.conversation_round_replies`. Populate them at reservation for new grants
from the replying participant and the permitted peers, in the order of `addressed`.
Require one recipient id per granted name when present. A remapped name must never
adopt a previous grant.

First prove the join for one real handoff. In
`shikigami-core/test-postgres/Shikigami/ConversationRoundSpec.hs` use `withChat` to
answer `m1`, decode its actual outbox intent and exercise the main receipt writer with
`Delivered` and `m2`. Use the production intake write for `m2`. Inspect before and
after that write with no recipient lane. Require exactly one wake to change from
`not_picked_up` to `queued`. Cross-check the actual returned id and mention against
`packs/danwa-pack/test/DanwaPack/PeerPostSpec.hs` and the channel decoder in
`packs/danwa-pack/test/DanwaPack/ConversationSpec.hs`. Then cover both arrival orders
and multiple recipients.

At intake, carry the decoded message metadata and `speakerOfParticipant` result for
each matched peer-channel job through a private preparation value. Keep `RunJob` and
`EventHit` bytes and routing unchanged. In `eventInboxHandler` compose the progress
insert with `commitTrigger` for `EnqueueTrigger`. For a matched lifecycle skip, keep
the existing skip and surface `skipped` with its recorded time and no free-form reason.
A queue or store failure must roll the entire inbox transaction back. Do not write from
the post-commit callback. Unmatched participants, self mentions, undecodable payloads,
ordinary events and deployments without a peer directory retain their behavior.
Use `turnPeers` to guard the corresponding workflow writes. For a previously tracked
address always finish its row, even if the directory is later removed.
A person's question addressed to two agents creates two independent observations.

In `processSelectedTurn` record the start beside `Reporting.recordMember` inside
`record-user`. At this point the exact incoming message owns this turn. Accepting a
future input, claiming a lane or retrying a busy queue delivery cannot start it. In
`recordAssistantTurnAndEnqueueReply` write the answer outcome alongside
`AgentWorkflow.enqueuePreparedSinkIntentTx` in the new assistant turn's transaction.
Leave the already-recorded turn branch read-only. An interrupted reservation alone is
insufficient evidence of an answer. Upsert missing metadata for a peer turn started
directly or queued before the upgrade. Leave unobserved times absent. Use first-write
timestamps from the owning transaction, preserve previously recorded facts on conflict,
and never advance a different agent or message. Use the same identity even after an
idle restart. Never copy message content or failure diagnostics into this table.

Add a read-only accessor in `shikigami-core/src/Shikigami/Sink/Intent.hs` for the
prepared main receipt's `Maybe ReceiptContext`. Keep `PreparedSinkIntent` opaque.
Use `lookupDeliveryForTx` in `shikigami-core/src/Shikigami/Sink/Delivery.hs` with
the stored outbox message id, session, agent, ordinal and output kind. Only a matching
main `Delivered` receipt with a downstream message reference identifies the post.
Never parse the journal's `outbox:…` string, a diagnostic or a sub-receipt. Surface a
corrupt or mismatched owner read as a store error. Propagate the typed refusal from
the receipt lookup through a checked inspection read to the command's existing
unavailable-store path. Keep publication status separate from the turn state.
Use `renderDeliveryStatus` for main receipts, `unknown` for a missing expected receipt
and `denied`, `authorization_failed` or `skipped_lifecycle` for an answer withheld
before enqueue. No delivery diagnostic belongs in this view.

For each grant read the source turn by the decision key. Match the delivered post id
against the recipient's incoming message id in that conversation, with the granted
agent, parent and both participant ids checked. If the event beats the receipt, keep
the inbound observation and join it on the next read once the receipt arrives.
Until then report that pickup is unconfirmed and show the source publication status.
Never attach a nearby message by time, round, count, author or lane alone. A reply
shared by two peers has one post id and two recipient states. An agent's uncounted
opening post creates no fictitious grant.

Compute both kinds of state with one closed Haskell type. Read Plan 182's failure
row by exact key, independently of the separate latest-failures list. Attach its
cause and timestamp by reference to that fact. The first terminal observation wins
in the exceptional case of conflicting terminal records across epochs, with failure
winning an exact tie. Read nonterminal evidence by stage, never by comparing clocks.

| `state` | What `since` records, in UTC |
| --- | --- |
| `not_picked_up` | Grant time (`decided_at`) while there is no confirmed matching intake or later turn. This state applies only to a wake. |
| `queued` | First committed job send for this addressee. No turn start has been recorded yet. |
| `running` | First recorded turn start. Includes waiting on a model, a retry or a child. |
| `answered` | Commit of the assistant answer and its enqueue outcome. Consult publication status to learn whether it reached the thread. |
| `failed` | Plan 182's `failed_at`. The notice never counts as an answer. |
| `skipped` | An intake lifecycle decision declined this address before queueing. |
| `unknown` | Historical or incomplete evidence cannot support a state. Only this case has null `since`. |

Prefer actual work over a skip on duplicate input.
For a historical grant without the new correlation evidence, use `unknown`. A request
that has never reached this deployment cannot appear. Document that `queued` and
`running` describe the last durable observation, without guaranteeing current worker
health. Run M2's focused checks and require stable times over replay and restart.


### M3. Explain the record in both command formats

Extend `inspectConversation` and its explicit JSON instances. Return a view if any
relevant observation exists, including a first queued message with zero lanes and
no round. Keep the unknown-conversation error for a genuinely empty lookup. In
`shikigami-server/src/Shikigami/Server/Command/Conversations.hs` use a single
read-only repeatable-read transaction as in `readScope` in
`shikigami-core/src/Shikigami/AgentRun/Usage.hs`. Keep the five-second statement
timeout. Bound the person's message list, replies and failures independently to the
latest twenty entries each. Fetch one extra to signal truncation. For messages order
by first observation descending then message id and agent, for replies and failures
retain their existing order. Load each displayed grant's recipients by indexed keys
even when they fall outside those pages. Batch recipient reads per page and read each
source receipt once. A reader never needs an unbounded journal or session scan.

Update `renderConversation` to show the current allowance and historical per-reply
limits, one line per message and granted recipient with state and time, refused names
quoted as plain text and a visible indication of omissions. Render these sections
independently of the presence of a round. Keep Plan 182's failed turns section.
Use safe fixed cause descriptions for any untrusted failure detail that could echo
a prompt or reply. A length cap and credential filtering alone cannot establish that
a provider diagnostic is free of message text. Keep the `detail` key and controlled
reason prefixes such as `model call failed:`. If the stored text lacks a trustworthy
distinction, derive the public explanation from the typed cause for both encoders.
Keep Plan 182's diagnostic in its owner and update its presentation tests to cover
that boundary. Do not copy detail into a wake or a message.

Revise `docs/user/danwa-agents.md` under “See why an exchange stopped” and
`docs/capabilities/addressed-conversations.md`. Correct the claims that `granted`
proves a wake ran and `none` proves nobody was named. Explain the field meanings,
unknown history, truncation and when a changed limit applies. Record the lasting
storage and interpretation rules following `docs/adr/README.md`. Keep ADR 158's
original decision intact. Run M3's command tests and guide checks.


### M4. Repeat the eight cases without telling the reader what happened

Follow the live procedure below. Keep the actual Danwa post, mention, Kafka delivery,
inbox, worker, database and command. Script only the model so the same answers,
failures and pauses can be reproduced. Record the builds, settings, redacted command
captures, blind prompt, answers and scoring in `docs/evidence/plan-185/quiet-conversations.md`.
Reserve a new reader who has never seen this plan or the cases. Use a fresh isolated
reader session with no inherited context or repository access. Provide only the eight
shuffled records, capture instants and the field definitions. Ask what stopped each
exchange, what is still pending and what evidence supports each answer. Keep the key
out of the prompt, filenames and ids. Do not coach the reader or infer a pass from
automated assertions. If a case fails, improve the record or definitions, recapture
and use a different fresh reader. Preserve the failed score. Only eight correct
explanations complete this milestone.


## Concrete Steps

Run commands from the Shikigami repository root except where noted. Initialize an
empty schema submodule with `git submodule update --init`, enter `nix develop` and
use the local PostgreSQL setup in [Getting started](../user/getting-started.md).
If it is down, run `process-compose up` in another dev shell. Save the implementation
base in the shell for the final gate. Confirm the prerequisite against the source
and tests, even if the older plan's checkboxes are stale.

```bash
BASE=$(git rev-parse HEAD)
rg 'rememberFailedTurn|conversation_turn_failures' shikigami-core/src shikigami-migrations/sql-migrations
cabal test shikigami-core-postgres-test --test-options='-p "failed turn"'
```

Expect the owner and migration and a passing failure/recovery test. For M1 run
`just new-migration conversation-decision-evidence`. For M2 run
`just new-migration conversation-turn-progress`. Run each generator once, edit the
SQL file named by the recipe, then run this sequence for each migration separately.

```bash
(cd shikigami-migrations/sql-migrations &&
  while IFS= read -r f; do shasum -a 256 "$f"; done < manifest > migrations.lock)
touch shikigami-migrations/shikigami-migrations.cabal
just migration-schema-isolation
cabal test shikigami-migrations-test
SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations-smoke
git diff -- shikigami-migrations/expected-schema.txt shikigami-migrations/sql-migrations
cabal test shikigami-migrations-smoke
```

Expect only the new migration, its manifest and checksum entry, and the intended
columns, checks and indexes in the snapshot. M1's focused commands are below.

```bash
cabal test shikigami-core-test --test-options='-p "conversation peers"'
cabal test shikigami-core-postgres-test --test-options='-p "conversation rounds"'
cabal test shikigami-server-test --test-options='-p conversation'
```

Put “conversation progress” in the new M2 and M3 test names. Require nonzero matching
test counts and passing suites. Run the first two M2 commands for the early handoff.

```bash
cabal test danwa-pack-test
cabal test shikigami-core-postgres-test --test-options='-p "conversation progress"'
cabal test shikigami-workers-test --test-options='-p "conversation progress"'
cabal test shikigami-core-test shikigami-core-postgres-test shikigami-workers-test
```

For M3 and again on the final candidate, run the following. Stage only the reviewed
implementation changes or run after committing them. The scaffold check rejects
unrelated unstaged changes under `shikigami-core/src`. Inspect the baseline diff, then
use `just api-baseline-pin core-exposed-modules` for the reviewed addition of
`Shikigami.Agent.Conversation.Progress` in M2. Do not refresh unrelated pins.
Expect all suites to pass, no breaking wire changes, unchanged command help and
both documentation checks to succeed.

```bash
cabal build all
just cli-bin
cabal test shikigami-server-test --test-options='-p "conversation progress"'
cabal test shikigami-core-test shikigami-core-postgres-test shikigami-workers-test
cabal test shikigami-server-test shikigami-migrations-test shikigami-migrations-smoke
cabal test danwa-pack-test kafka-intake-test danwa-distribution-test
just keiro-gate "$BASE"
just api-baseline
just user-docs-validate
just capabilities-validate
git diff --check
```

### Live procedure for M4

Use a disposable topic on the local broker and a dedicated standalone Danwa database.
Record the actual revisions, including local changes, of Shikigami and
`mori://shinzui/danwa`. In the Shikigami shell run the following and copy the printed
topic name to the Danwa worker shell. Never reuse the shared default topic.

```bash
rpk cluster info --brokers 127.0.0.1:9092
export TOPIC="shikigami-185-$(date -u +%Y%m%d%H%M%S)"
echo "$TOPIC"
rpk topic create "$TOPIC" --brokers 127.0.0.1:9092
mori path mori://shinzui/danwa
```

In the returned checkout, enter its `nix develop` shell and start its local PostgreSQL
if needed. Pick an unused database name, export the same `DATABASE_URL` in both Danwa
shells and use a free local HTTP port. Stop on any creation failure. These commands
assume port 8080 is free. Run the worker before the server and keep both in the
foreground in separate terminals.

```bash
export PGDATABASE="danwa_185_$(date -u +%Y%m%d%H%M%S)"
createdb "$PGDATABASE"
export DATABASE_URL="host=$PGHOST dbname=$PGDATABASE user=$(id -un)"
just migrate
just migration-verify
unset DANWA_MEIBO_ENABLED DANWA_DOCUMENT_OPERATOR_TOKEN DANWA_INTEGRATION_CONFIG
export DANWA_INTEGRATION_EVENTS_ENABLED=true DANWA_INTEGRATION_BROKERS=127.0.0.1:9092
export DANWA_INTEGRATION_TOPIC="${TOPIC:?set the isolated topic}"
cabal run -fkafka danwa-workers:danwa-worker
```

```bash
unset DANWA_MEIBO_ENABLED DANWA_DOCUMENT_OPERATOR_TOKEN
DANWA_HTTP_PORT=8080 cabal run danwa-server
```

Make the live proof repeatable as an opt-in Haskell test in
`packs/danwa-distribution/test/QuietConversations.hs` registered by
`packs/danwa-distribution/test/Main.hs` and `packs/danwa-distribution/danwa-distribution.cabal`.
Reuse `withShikigamiFreshDatabase` and the worker process brackets. Add the consumer to
the test's build tools. Use the existing WAI and Warp fixture pattern and `chatFrames`
in `shikigami-core/test/Shikigami/BehaviorProviderSpec.hs` for a loopback-only model.
Set `behavior.provider=openai`, `behavior.model=gpt-5.6`, `behavior.base_url` to the
fixture's `/v1` endpoint and `OPENAI_API_KEY` to a fake value in the child environment.
Never inherit real credentials. Respond by scripted call order, hold a request on a
synchronization variable when instructed, and keep returning HTTP 500 throughout an
intended failure including retries. Use bounded waits with a diagnostic at timeout.

In the harness use the participants, peer settings and step 4 HTTP requests from
[Agents in Danwa threads](../user/danwa-agents.md). Grant `danwa.conversation` to
`planner` and `researcher` with `shikigami-danwa admin grants grant AGENT danwa.conversation --by operator`.
Start `shikigami-danwa-consume-events --broker 127.0.0.1:9092 --topic "$TOPIC" --group "$TOPIC"`
and `shikigami-danwa-worker --set authorization.actions.mode=danwa-grants` with the same
database, `SHIKIGAMI_SINKS_DANWA_PEERS` and `SHIKIGAMI_AGENTS_DIRECTORY=packs/danwa-distribution/agents/peers`.
Use a new thread per case except the repair. Restart both roles on setting changes.
Capture `shikigami-danwa admin conversations show "$C"` and the same command with
`--json` after polling for each expected observation. Run from Shikigami as follows.

```bash
export SHIKIGAMI_SINKS_DANWA_BASE_URL=http://127.0.0.1:8080
export SHIKIGAMI_QUIET_TOPIC="${TOPIC:?set the isolated topic}"
export SHIKIGAMI_QUIET_OUTPUT="$(mktemp -d)"
cabal test danwa-distribution-test --test-options='-p "quiet conversations"' --test-show-details=direct
```

Register the live test only when explicitly enabled with the dedicated topic and output
directory. Require one executed live case group, eight captures and the restart sequence.
After the run, `unset SHIKIGAMI_QUIET_TOPIC` before running the ordinary suites again.
A routine test run without these settings cannot satisfy M4.


## Validation and Acceptance

**M1, AC-2 and AC-3.** In `shikigami-core/test/Shikigami/ConversationPeerSpec.hs` and
the round fixture, compare `@researcher` under empty `mayAddress` with ordinary prose.
Expect `["researcher"]` versus `[]`, both `none`, zero wakes. Include duplicates,
punctuation, inline and fenced mentions, mixed permitted and refused names, unknown
names, terminal escapes, overlong Unicode tokens and nine distinct tokens. Verify
the stored bounds before rendering. Crash after reservation, change permissions and
retry. The names, count, decision and time stay fixed. Race reservations against a
limit of one. Raise to six and restart. The old round still refuses the second wake
and shows one of one. A later question uses six, with one still visible on the older
reply. Also lower the configured limit, exercise a late reply, two agents sharing an
opener, a round without a person and pre-migration nulls.

**M2, AC-1.** Extend `shikigami-workers/test/Shikigami/StreamInboxSpec.hs` through
`processDecodedIntegrationEventWithDirectory`. Before starting a worker the person
has a queued message and no lane. Reuse the queue rollback fixture to prove a failed
send leaves no observation. Redelivery keeps the original time. Cover a matched skip,
self and foreign mentions and the existing no-directory path. In the round fixture
hold a turn, deliver the following input and release it. Only the first is running
until rotation. Force rollback at the assistant write and retry. Check the original
grant, one answer, stable timestamps and no second charge. Exercise an early event,
a late receipt, a wrong receipt context, a missing post, two peers on one grant and
two replies to one parent. A second recipient can fail while the first answers.
Use `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` for a
real failed model call followed by a successful message. Match Plan 182's exact time
and cause and prove a notice, a denied send and a transport retry cannot create a
second turn failure.

**M3, AC-1 through AC-3 and AC-5.** In
`shikigami-server/test/Shikigami/Server/CommandSpec.hs` assert the text lines and
decoded JSON fields, preserving existing keys and Plan 182's section. Seed 21 messages,
decisions and failures with tied times and a displayed wake referring to a failure
outside the first twenty. Check deterministic truncation and the exact failure join.
Check an unknown id and a queued-only view. Put separate unique markers in human and
agent prose, including after a refused name. Search both complete command outputs
and the new stored metadata. Expect zero matches, including when a provider echoes
a marker in an error. The refused token alone is the intentional exception to excluding
model-authored text. A typical excerpt during the stop looks like this.

```text
wakes used    1 of 6
  planner  granted  researcher  answering m1
    researcher  queued since 2027-01-01T20:00:02Z  message m2
```

**M4, AC-4 and the live checks for AC-1, AC-2, AC-3 and AC-5.** Use the following
private answer key. Score each record separately. Require the reader to identify the
affected agent, the last stage and the explanation supported by that record.

| Case | Script and evidence the reader must recognize |
| --- | --- |
| Finished | Planner asks researcher, researcher asks planner, planner replies without a name. Both wakes answered, final `none` with no refusal. |
| In progress | Hold the researcher's model call. Its wake is running since a recorded instant. |
| Limit | Set one, ask back after the first grant and observe `limit_reached`. Restart at six and capture the old allowance of one. |
| Refused name | Empty the planner's `mayAddress` and begin a line with `@researcher`. The name is refused, no wake is granted. |
| Worker stopped | A published grant remains queued with no recorded start for researcher. The reader must identify the lack of worker pickup, with worker stoppage a possible explanation. |
| Peer failed | Fail the researcher's call. The precise wake failed with the recorded cause. |
| First turn failed | Fail the planner's first call. The person's message failed before any round or wake. |
| After repair | Restore success and mention planner again in that same thread. The new message was answered and the first failure remains. |

For the stop, hold the planner's model call until the consumer has stopped after
committing the question. Release the call, wait for the grant and confirmed post,
then stop the worker. Capture `not_picked_up` before restarting the consumer alone
with its original group. Capture `queued` without a researcher lane and check the
same `since` again after 30 seconds. Use that record in the blind test. Restart the
worker with the researcher's model call held, capture `running`, release it and
capture `answered`. Require the same grant and target throughout, distinct transition
times in this controlled sequence and one posted answer. No clock threshold establishes
a crash. A guess that both stopped and active cases are simply in progress fails.
Keep the eight blinded captures separate from this extra sequence. Record the result
against the original four of eight and retain sanitized evidence only.


## Idempotence and Recovery

The migration recipe allocates a new number on every invocation. Resume with the
existing uncommitted draft, rebuild the lock and snapshot and use a fresh test database
after a checksum change. Never edit a published migration. Before an upgrade back up
the database, drain old writers, run `DATABASE_URL="$PG_CONNECTION_STRING" cabal run shikigami-migrate -- up`
and restart the consumer and worker on the same version. Roll forward after new
writes. Old decisions stay readable without inventing a budget, refusals, progress
or a matching receipt. Old journaled steps may replay without executing their new
writes. Include a suspended pre-upgrade turn and an already-counted reply in the
PostgreSQL tests and prove they finish without duplicate effects or invented history.

Keep a single observation per address and one stored decision per source turn as
long as the existing reply history. The command bounds its reads. This plan adds
no deletion policy. Reading never enqueues a job or repairs a receipt.

Bracket test processes and save the exact PID of every background child. Stop only
those children, wait for exit and let the database fixture clean up. After copying
sanitized evidence, stop the dedicated Danwa processes, remove only the disposable
database created in the Danwa shell and delete only the topic created for this run
with `rpk topic delete "$TOPIC" --brokers 127.0.0.1:9092`. Remove the temporary
capture directory after confirming its identity. Leave shared services alone.
A failed run starts again with fresh names.


## Interfaces and Dependencies

Keep the interface of `admin conversations show CONVERSATION_ID [--json]`. Use
`DuplicateRecordFields` and short direct fields in the Haskell views. The JSON
changes are additive.

- `ConversationView.messages` lists person-to-agent observations with `agent`,
  `messageId`, `state`, `since`, `cause` and `publication`. Use nullable cause and
  publication when absent. Add `messagesTruncated`, `repliesTruncated` and
  `failuresTruncated` alongside the existing collections.
- `RoundView.wakeLimit` and `ReplyView.wakeLimit` are nullable integers.
  `ReplyView.refused` is a nullable array and `refusedTruncated` a nullable boolean.
  Unknown differs from an observed empty list.
- `ReplyView.publication` gives the source answer's delivery status. `ReplyView.wakes`
  contains one entry per granted name in stored order, otherwise an empty array.
  Use the message state fields above with `agent` naming the recipient and nullable
  `messageId` naming the posted reply when confirmed. Keep the enclosing reply's
  `messageId` as the id it answered. Render UTC instants with an explicit zone.
  Never project internal receipt coordinates, participant ids or provider payloads.

Use the repository's existing Hasql, Kiroku, Keiro and test dependencies. No new
production service or package pin is required. The live test alone needs standalone
Danwa, Kafka and the loopback model fixture. Record progress and the independent
reader's score here as work is accepted. Use both trailers on implementation commits.

```text
ExecPlan: docs/plans/185-show-why-a-peer-conversation-went-quiet.md
Intention: intention_01mb9gmgt1e9zs5kv6j1gk50re
```
