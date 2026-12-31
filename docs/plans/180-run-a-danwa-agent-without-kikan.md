---
id: 180
slug: run-a-danwa-agent-without-kikan
title: "Run a Danwa agent without Kikan"
kind: exec-plan
created_at: 2026-12-30T17:05:51Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
master_plan: "docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-30T17:05:51Z
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-30T17:27:01Z
      mode: "update"
      note: "Architecture review before implementation: thread context, round rule, fewer Danwa calls, EP-2 mention limit, isolated live topic"
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      mode: "update"
      note: "M2 raises the Danwa pin with a stated condition to give it up; run steps configure Danwa by environment; boundary and Kikan-mode tests; three more guide limits"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T01:45:31Z
      mode: "implement"
      note: "Implement the standalone Danwa distribution"
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      verdict: "changes-requested"
      note: "Pin premise outdated; run steps depend on an override to avoid the shared topic and lack exact database commands; applied in the same day's update"
---

# Run a Danwa agent without Kikan

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

After this change, someone who runs Danwa but not Kikan can use Shikigami agents in Danwa
threads. Danwa is the conversation service in `mori://shinzui/danwa`. They start two
processes, mention an agent in a thread, and read its reply under that agent's own name.

To see it working, run `shikigami-danwa-consume-events` and `shikigami-danwa-worker`, post a
mention with `curl` and read the thread back. Neither executable links Kikan code. The same
author fix applies in the Kikan distribution.


## Progress

- [x] M1. A standalone distribution takes a mention from a live Danwa server, runs the agent and is authorized to send the reply. What Danwa answers is recorded. (2026-12-30)
- [x] M2. The reply appears in the live thread under the addressed agent's participant, and new threads work too.
- [x] M3. The setup guide, ADR and live transcript are published.


## Surprises & Discoveries

These come from reading the code of both projects. M1 checks the first one live.

- A current Danwa server probably refuses Shikigami's replies. The adapter sends the agent's
  identity text as the author (`agent_…` or `shikigami.agent.v2.<uuid>`). Danwa accepts only a
  `part_<typeid>` that is an active member of the conversation. Existing tests use a stub
  server that accepts any author. Danwa at commit `b71cc77` decodes `author` as a typed
  participant id before it looks at membership, so expect HTTP 400 `invalid_request_body`
  for the identity text and 422 `participant_not_active` for a valid id that has not
  joined. The 400 does not say which field was wrong.
- Nothing ties an agent to a participant. Every loaded agent that declares the event runs for
  every mention on the topic, and after M2 it signs the reply as whichever participant was
  mentioned. With one agent and a topic that carries only its mentions this is correct.
  Otherwise the agent answers for participants that are not its own.
- The default of `sinks.danwa.agent_participant` is `part_shikigami`, which is not a valid
  Danwa id. Opening a new thread with the default would fail for the same reason.
- The `local-operator` authority cannot authorize these replies. It refuses every output
  whose kind does not start with `local.`.

A second review on 2026-12-30 added these, from Shikigami's source and Danwa at `b71cc77`.

- Danwa moved to Keiro 0.29 that day (Danwa commit `85a725a`). Its packages now require
  `keiro ^>=0.29.0.0`, `keiki >=0.10`, `kiroku-store ^>=0.13.0.1` and
  `relay-pagination ^>=0.1.1.0`. Shikigami's `cabal.project` constrains 0.29.0.0, 0.10.0.0,
  0.13.0.2 and 0.1.1.2, and its Nix cohort already holds the relay-pagination packages. The
  pin at `301bc1b`, 174 commits back, is no longer forced.
- The current client types every id. `PostMessageRequest` takes a `ParticipantId`, so
  today's identity text cannot be sent through it at all.
- Danwa's worker loads `./danwa-integration.dhall` from its working directory when
  `DANWA_INTEGRATION_CONFIG` is not set, and that file names the shared default topic.
  Environment variables override it.
- Danwa's server answers 503 `projection_timeout` until its worker is running, because the
  worker maintains the views its handlers wait on.
- The front door's `db` command runs the separate executable `shikigami-migrate`, which
  reads `DATABASE_URL`. The other roles read `PG_CONNECTION_STRING`.
- The worker builds the configured authority in every trust tier, and `trust.tier`
  defaults to `contained`. Nothing in the kernel stops `danwa-grants` under `multi-tenant`,
  because an authority is built from the logger and the pack settings only.

Found while implementing M1, on 2026-12-30:

- The first finding above is confirmed live. With Danwa at `b71cc77` and the old client pin, a
  mention led to one conversation turn, two `authority.decided` rows (`allowed`,
  `reference: danwa-grants`, one at enqueue and one at delivery), and one delivery. Danwa
  answered 400, and the receipt is `dead` with "permanent HTTP failure: unexpected status 400":

  ```text
  {"code":"invalid_request_body","detail":"Invalid JSON request body","status":400,…}
  ```

  A valid participant id that has not joined gets 422 `participant_not_active`.
- The package boundary check did not see a dependency that a stanza inherits from a `common`
  stanza, or one written on the `build-depends:` line itself. The planted Kikan dependency
  this milestone asks for passed the check. The parser now reads both, which tightened every
  package rule and exposed one old case: `shikigami-core:postgres-fixtures`, a library of test
  fixtures, uses the migrations test support. The rule now names it as a fixture library that
  only test suites may depend on.
- The newer `danwa-core` needs a fourth package, `danwa-migrations`, for its `configuration`
  library. It joins `cabal.project` and the cohort. No constraint line changed, so the pin was
  raised.
- Danwa's typed client refuses its own server's `204` answers, because they carry no content
  type. Joining a fresh thread would have failed after the server had applied it. The pack reads
  that one answer as success (FRIC-170). The fix belongs in `mori://shinzui/danwa`.
- The newer client also reads Danwa's declared error bodies, so a proxy's 503 in another format
  became an unreadable response, which is permanent. The kernel's typed-client runner now
  classifies an unreadable error answer by its status.
- Five mentions were answered in 3.4 to 3.9 seconds, inside the expected two to four.
- The first run of the guide stopped at its own migration step. It now sets `DATABASE_URL`.
- Port 8080 was in use on this machine, so the live runs put Danwa on 8097.


## Decision Log

- Decision: Add an authority, `danwa-grants`, that allows Danwa posts and nothing else.
  Rationale: Shikigami needs one authority to decide every output, and the only service
  authority today is Kikan-En. The existing output grant still names which agents may post, so
  the operator makes one explicit decision for each agent.
  Date: 2026-12-30
- Decision: Register that authority only in the standalone distribution.
  Rationale: If the shared pack carried it, a Kikan deployment could select it and bypass
  Kikan-En.
  Date: 2026-12-30
- Decision: Author a reply as the participant that was addressed.
  Rationale: Danwa sends the event only when that participant is an active member, so it can
  always post. It needs no new setting.
  Date: 2026-12-30
- Decision: Keep `part_shikigami` as the default, and explain it when it is used.
  Rationale: Refusing it at startup would stop deployments that never open a Danwa thread.
  Date: 2026-12-30
- Decision: Do not tie agents to participants in this plan. State the limit in the guide.
  Rationale: Choosing the agent by the participant that was mentioned needs a change to how
  the kernel matches events, which the first milestone of
  [plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md) makes. One
  agent on its own topic works without it, and that is the shortest path to a real reply.
  Date: 2026-12-30
- Decision: Run the live check on a Kafka topic made for it.
  Rationale: The broker is shared. A consumer elsewhere that reads the default topic would
  run its own agents on this run's mentions, and this one would run on theirs.
  Date: 2026-12-30
- Decision: Raise the Danwa client pin to the revision the live run uses, as the first
  step of M2.
  Rationale: Danwa now builds on Shikigami's Keiro. The newer client makes the author a
  typed participant id, so the wrong author becomes impossible to send and a malformed id
  is reported here by name, where Danwa would answer only `invalid_request_body`. M1 still
  runs on the old pin, so that the transcript records what Danwa says to today's replies.
  Plan 178 needs four requests the old client cannot make, and gets them from the new one.
  Date: 2026-12-30
- Decision: Give the raise up if it needs a change to any version that `cabal.project`
  already constrains.
  Rationale: The raise is worth one package's edits. It is not worth moving the dependency
  cohort that every deployment role shares (ADR-39). Without it this plan still delivers its
  outcome on the old client, and plan 178 writes its requests by hand.
  Date: 2026-12-30


## Outcomes & Retrospective

Complete on 2026-12-30. A person mentions an agent in Danwa and the agent answers under its
own participant, with no Kikan package or service. Five live mentions were answered in 3.4 to
3.9 seconds each ([transcript](../evidence/plan-180/first-answer.md)), and the
[guide's](../user/danwa-agents.md) own commands reach an answer from an empty database.
[ADR-157](../adr/0157-a-danwa-distribution-authorizes-its-own-posts-and-nothing-else.md) records
the distribution.

The pin raise worked, with one more Danwa package in `subdir`. The Kikan worker's Nix package
builds for Linux with it, at `f073ffd7`. Three things were not foreseen:

- Danwa's client refuses the empty answer Danwa's server gives to a join, after the join has
  happened ([FRIC-170](../friction-log/170-danwa-s-typed-client-refuses-danwa-s-own-204-answers.md)).
  The pack treats that one answer as success. Danwa should fix it.
- The client reads only Danwa's own error format, so a proxy's 502 became a permanent
  failure. The kernel now classifies such an answer by its status.
- `sinks.danwa.agent_participant` no longer accepts its placeholder for a new thread. A
  deployment that never set it sees its deliveries fail with a message naming the key.


## Context and Orientation

[Plan 179](179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md) must be complete.
It creates the two packages this plan uses. `packs/danwa-pack` holds Danwa's output, channel,
approval channel and settings as one value, `danwaPack`. `packs/kafka-intake` holds the Kafka
consumer roles.

A *distribution* is a package of executables that passes a list of packs to Shikigami's entry
points. `packs/machine-distribution` is a small example, and `packs/kikan-shikigami/app/`
shows a worker, a consumer and the combined command.

In Danwa, a *participant* is a member of a conversation with an id such as
`part_01h455vb4pex5vsknk084sn02q`. A *mention* is an annotation that names an agent
participant on a message. Danwa then publishes `danwa.message-addressed-to-agent` to the Kafka
topic `danwa.message-addressed.v1`. The consumer queues a run, and the worker runs one
conversation turn and stores the reply in an *outbox*, a table whose rows are delivered at
least once. `DanwaPack.Output.Client` delivers it.

Two checks stand between the outbox and Danwa. The *output grant* is a row in
`shikigami.sink_grants` that lets one agent use one output kind; an operator adds it with
`admin grants grant`. The *authority* decides each action, and
`authorization.actions.mode` selects it from those the packs register. With no mode set,
everything is refused. The types are `AuthorityAdapter` in
`shikigami-core/src/Shikigami/Authority/Adapter.hs` and `Authority` in
`shikigami-core/src/Shikigami/Authority.hs`.

Relevant decisions:

- [ADR-123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md):
  one authority decides each outside action, and every decision is recorded.
- [ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md):
  `local-operator` covers work on the operator's own machine. This plan does not extend it.
- [ADR-22](../adr/0022-the-journal-ends-at-enqueue-and-receipts-own-delivery-truth.md):
  delivery may repeat after a crash.
- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md),
  as amended by plan 179: executables choose their services by composing packs.
- [ADR-39](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md): every
  deployment role builds from one frozen set of package versions, listed in
  `nix/qualification/cohort.json`. M2 changes three entries of it.


## Plan of Work


### Milestone 1: a standalone distribution reaches Danwa

At the end of this milestone, a mention in a live Danwa server produces an authorized delivery
attempt from executables that contain no Kikan code.

Create `packs/danwa-distribution` with three executables: `shikigami-danwa-worker`,
`shikigami-danwa-consume-events` and `shikigami-danwa`, the combined command. All use one
pack list, `[standaloneDanwaPack]`. Copy the shape of the matching mains in
`packs/kikan-shikigami/app/`.

Add `DanwaPack.Authority` with the `danwa-grants` adapter, and export `standaloneDanwaPack`,
which is `danwaPack` plus that adapter. It allows `EmitOutput` for `danwa.conversation`, and
refuses every other action with a reason that names the mode. Build it with `authority
DecidedByOperator` from `Shikigami.Authority`, as `localOperatorAuthority` in
`shikigami-core/src/Shikigami/Trust/LocalOperator/Authority.hs` does.

Plan 179 added a rule to `shikigami-core/test/Shikigami/KernelBoundarySpec.hs` that keeps
Kikan packages and modules out of `danwa-pack` and `kafka-intake`. Add `danwa-distribution`
to the packages it covers. In `packs/kikan-shikigami/test`, add a test that no pack in the
Kikan distribution's list registers the `danwa-grants` mode.

Add a declaration, `packs/danwa-distribution/agents/greeter.dhall`, that uses the Danwa
pack's own Dhall helper and the built-in `noop-summary` task, so no model key is needed. Then
follow Concrete Steps against a real server and record Danwa's exact response. If Danwa
accepts the reply, correct the first finding above and still do Milestone 2, because the
author must be the agent that was addressed.


### Milestone 2: the reply has the right author

At the end of this milestone, the live thread shows the reply from the agent's participant.

Start by raising the Danwa client pin. In `cabal.project`, set the `tag` of the `danwa`
`source-repository-package` to the commit of the Danwa checkout the live run uses, which
must be on Danwa's remote because Cabal fetches it from there:

```bash
git -C "$(mori path mori://shinzui/danwa | tail -1)" rev-parse origin/master
```

That was `b71cc77` when this was written. Then make `packs/danwa-pack` compile. The current
`Danwa.Client` types every id, so the adapter parses each participant, conversation and
message id before a call. A value that is not a valid id is a usage error that names where
the value came from, and no request is sent. `PostMessageRequest` is now a pattern over a
larger record; keep building it through the pattern, which leaves the new optional fields
unset. Update the three `danwa-*` entries of `nix/qualification/cohort.json` with
`tools/qualification/export-cohort.py` (`tools/qualification/README.md` gives the command)
and rebuild the Kikan worker's Nix package, as Concrete Steps shows.

Give the raise up if Cabal cannot solve without a change to a version that `cabal.project`
already constrains. In that case restore the old tag, keep the client as it is, record the
solver's message in Surprises & Discoveries, and note in the MasterPlan that plan 178 must
write its requests by hand. The rest of this milestone does not depend on the raise.

Add an optional `author` to `DanwaConversationOutput`. When it is absent, the JSON is the
same as before, so stored outputs keep decoding. `danwaChannel` sets it to the inbound
message's `agentParticipantId`. A post with no `author` uses `sinks.danwa.agent_participant`,
which is also the participant that opens and joins a new thread. Stop sending the identity
text as an author.

The placeholder `part_shikigami` is not a valid id. With the raised pin it fails the parse
above; make that failure say that `sinks.danwa.agent_participant` must be set. Without the
raise, say the same when Danwa answers 400 to a post that used the placeholder.

Replace the stub in `danwa-pack:test-support` with one that applies Danwa's rules: 400
`invalid_request_body` for an author that is not a valid `part_` id, and 422 with
`participant_not_active` for an author that has not joined. The old stub accepted anything,
which is how the wrong author went unnoticed. Keep the stub's membership in one small
record of state, because plan 178 extends it with operation keys, mentions and the message
list.


### Milestone 3: make it usable by someone else

At the end of this milestone, a person who has not read this plan can set it up.

Write `docs/user/danwa-agents.md`, from an empty database to a reply in a thread, and link it
from the user guide index. State that anyone who can mention an agent in Danwa can make it
run. State the limit on mentions: load one Danwa agent, and read a topic that carries
mentions of that agent only, because every loaded agent answers every mention it receives
and signs as the participant that was mentioned. Plan 178 removes the limit and rewrites that
part of the guide. State that this distribution is for one operator and must not be used with
`trust.tier=multi-tenant`, because `danwa-grants` does not separate tenants and nothing in
the kernel refuses the combination; the default tier, `contained`, is the one to use. State
that an agent here can post to Danwa and do nothing else that needs an authority's decision:
`danwa-grants` refuses every capability and coding-agent launch. State that the distribution
has a worker, an event consumer and the combined command, and no scheduler. Update
`docs/architecture/packages.md` and `docs/operations/configuration.md`. Write an ADR on the
`danwa-grants` authority with the next free number in `docs/adr/`.


## Concrete Steps

Run from the repository root inside `nix develop`:

```bash
cabal build all
cabal test danwa-pack danwa-distribution kafka-intake kikan-shikigami-test
just kernel-fitness
just api-baseline
```

M2 adds a field to the provisional surface `kikan-output-helpers`. Review it, then run
`just api-baseline-pin kikan-output-helpers`.

For the live run, confirm the shared broker. It is managed globally, so do not start another
on its port. Other consumers may read `danwa.message-addressed.v1` on it, and they would run
their own agents on this run's mentions. Create a topic for this run and set `TOPIC` in every
terminal:

```bash
rpk cluster info --brokers 127.0.0.1:9092
export TOPIC=shikigami-plan-180.message-addressed
rpk topic create "$TOPIC" --brokers 127.0.0.1:9092
```

Start Danwa from its own checkout in standalone mode. Follow the Quick start in its
`README.md` to start PostgreSQL and create a database, and export `DATABASE_URL` as the
README gives it in both Danwa terminals. Use a database that has never served Danwa's
verified mode: one that has answers 503 `identity_required`.

Start the worker first. Danwa's server waits on views that only the worker maintains, and
answers 503 `projection_timeout` without it.

```bash
cd "$(mori path mori://shinzui/danwa | tail -1)"
unset DANWA_MEIBO_ENABLED DANWA_DOCUMENT_OPERATOR_TOKEN DANWA_INTEGRATION_CONFIG
export DANWA_INTEGRATION_EVENTS_ENABLED=true
export DANWA_INTEGRATION_BROKERS=127.0.0.1:9092
export DANWA_INTEGRATION_TOPIC="$TOPIC"
cabal run -fkafka danwa-workers:danwa-worker
```

The worker loads `./danwa-integration.dhall` from the checkout, and that file names the
shared default topic. The two variables above take precedence over it. A startup notice
that the file's shape is deprecated is expected. Without `-fkafka` the worker stops at
startup.

```bash
cd "$(mori path mori://shinzui/danwa | tail -1)"
unset DANWA_MEIBO_ENABLED DANWA_DOCUMENT_OPERATOR_TOKEN
DANWA_HTTP_PORT=8080 cabal run danwa-server
```

Back in Shikigami, with its development PostgreSQL running, create and migrate a disposable
database once. The migration tool reads `DATABASE_URL`. Do not reuse a Danwa terminal,
where that variable is Danwa's.

```bash
createdb -h "$PGHOST" shikigami_danwa_demo
DATABASE_URL="host=$PGHOST dbname=shikigami_danwa_demo user=$(id -un)" \
  cabal run shikigami-migrate -- up
```

Every other role reads `PG_CONNECTION_STRING`. Set these in every Shikigami terminal:

```bash
export PG_CONNECTION_STRING="host=$PGHOST dbname=shikigami_danwa_demo user=$(id -un)"
export SHIKIGAMI_SINKS_DANWA_BASE_URL=http://localhost:8080
```

```bash
cabal run shikigami-danwa -- admin grants grant greeter danwa.conversation --by operator
cabal run shikigami-danwa-consume-events -- --agents packs/danwa-distribution/agents \
  --broker 127.0.0.1:9092 --topic "$TOPIC" --group shikigami-danwa-demo
```

```bash
cabal run shikigami-danwa-worker -- --agents packs/danwa-distribution/agents \
  --set authorization.actions.mode=danwa-grants
```

Post a message as a person and mention the agent:

```bash
D=http://localhost:8080
ME=part_01h455vb4pex5vsknk084sn02s
AGENT=part_01h455vb4pex5vsknk084sn02q
J='Content-Type: application/json'
C=$(curl -s $D/conversations -H "$J" -d "{\"startedBy\":\"$ME\",\"kind\":\"thread\"}" | jq -r .conversationId)
curl -s $D/conversations/$C/participants -H "$J" -d "{\"participantId\":\"$ME\",\"participantType\":\"human\"}"
curl -s $D/conversations/$C/participants -H "$J" -d "{\"participantId\":\"$AGENT\",\"participantType\":\"agent\"}"
M=$(curl -s $D/conversations/$C/messages -H "$J" -d "{\"author\":\"$ME\",\"content\":\"Hello\"}" | jq -r .messageId)
curl -s $D/conversations/$C/messages/$M/embellishments -H "$J" \
  -d "{\"kind\":\"mention\",\"addedBy\":\"$ME\",\"payload\":{\"agentParticipantId\":\"$AGENT\"}}"
curl -s $D/conversations/$C/messages | jq '.. | objects | select(has("author")) | {author, content}'
```

Before posting anything else, confirm that the event went to this run's topic:

```bash
rpk topic consume "$TOPIC" --brokers 127.0.0.1:9092 --offset start --num 1
```

It prints one record whose value holds the message. If it waits and prints nothing, stop
Danwa's worker: the events are going to another topic.

On the old pin, in M1, the thread shows only the person's message, and the worker's log
shows the delivery that Danwa refused. After M2 the thread command prints the person's
message and one from the agent:

```text
{ "author": "part_01h455vb4pex5vsknk084sn02s", "content": "Hello" }
{ "author": "part_01h455vb4pex5vsknk084sn02q", "content": "…" }
```

After the pin raise in M2, rebuild what the cohort feeds:

```bash
nix build .#packages.aarch64-linux.kikan-shikigami-worker
```

If no Linux builder is configured, use
`bash tests/workspace/build-apple.sh packages.aarch64-linux.kikan-shikigami-worker`.


## Validation and Acceptance

M1 is accepted when the live mention leads to an approved decision by `danwa-grants` in the
action record and a delivery attempt whose response is written in this plan. Expect 400
`invalid_request_body`; record what Danwa answers if it differs. Tests show that
the authority refuses other output kinds, capabilities and coding-agent launches; that an
agent with no output grant posts nothing; and that the worker refuses to start with
`authorization.actions.mode=kikan`. The boundary test covers the new distribution's
dependencies and finds no Kikan package, and fails when one is added. The Kikan
distribution's pack list registers no `danwa-grants` mode.

M2 is accepted when the live run ends with exactly one reply, authored by the mentioned
participant. A run started directly with `shikigami-danwa admin enqueue-run` opens a new
thread when `sinks.danwa.agent_participant` is a valid id, and fails with a message naming
that key when it is the placeholder. An output stored without `author` still decodes. The
new stub makes the old behavior fail. The Kikan distribution's output tests pass with the
same author rule. If the pin was raised, `cabal build all` and the suites in Concrete Steps
pass with no existing `constraints` line of `cabal.project` changed, and the Kikan worker's
Nix package builds. If it was given up, the Decision Log and the MasterPlan say so.

The same run measures the path. The example agent calls no model, so the time from adding
the mention to the reply's `postedAt` is the cost of the transport alone: Danwa's worker and
publisher, the broker, Shikigami's consumer, run queue and outbox publisher. Danwa's
publisher, Shikigami's run queue and Shikigami's outbox publisher each poll once a second,
so expect two to four seconds. Write the number in the transcript. If it
is more than ten, find the slow part before accepting the milestone, because every hop
between two agents in plan 178 pays the same cost.

M3 is accepted when following `docs/user/danwa-agents.md` alone, from an empty database,
reaches a reply. Save that transcript in `docs/evidence/plan-180/`. `just user-docs-validate`
passes.

Known limit: a reply is sent without a de-duplication key, as today, so a crash between
Danwa's acceptance and Shikigami's receipt can post it twice.
[Plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md) adds the key for
replies that address a peer.


## Idempotence and Recovery

There is no migration and no workflow step change. Repeated mentions of the same agent on the
same message produce one event. Use disposable databases, a topic and a consumer group name
of your own, and remove them afterwards; delete the topic with
`rpk topic delete "$TOPIC" --brokers 127.0.0.1:9092`. Stop only the processes you started, by
their saved process ids. Reverting M2 restores the old author; outputs already stored with `author` still decode,
because the older decoder ignores unknown fields. Confirm that with a test before relying on it.
The pin raise is one commit that touches `cabal.project`, the cohort file and the Danwa
pack, so it can be reverted alone. Commit it before the author change.


## Interfaces and Dependencies

Requires plan 179 complete. No new library is needed. M2 moves the three Danwa packages
(`danwa-core`, `danwa-api`, `danwa-client`) from commit `301bc1b` to Danwa's current
revision. They then require `keiro ^>=0.29.0.0`, `keiki >=0.10`, `kiroku-store ^>=0.13.0.1`
and `relay-pagination ^>=0.1.1.0`, all of which `cabal.project` already satisfies. The
client then offers `joinConversation`, `postMessage`, `replyToMessage`,
`addMessageEmbellishment` and `listMessages` with typed ids, which plan 178 uses.

In `packs/danwa-pack`:

```haskell
module DanwaPack.Authority (danwaGrantsAuthority) where
danwaGrantsAuthority :: AuthorityAdapter   -- mode "danwa-grants", DecidedByOperator

module DanwaPack (danwaPack, standaloneDanwaPack, danwaPackName) where
standaloneDanwaPack :: FlowPack            -- danwaPack with danwaGrantsAuthority

data DanwaConversationOutput = DanwaConversationOutput
  { topic :: !Text,
    thread :: !(Maybe DanwaTarget),
    author :: !(Maybe (DeclarationCoordinate "danwa-participant"))
  }
```

`packs/danwa-distribution` depends on `danwa-pack`, `kafka-intake:consumer`,
`shikigami-workers`, `shikigami-agent` and `shikigami-server`. Only the consumer executable
links Kafka.

Commits follow Conventional Commits and end with:

```text
MasterPlan: docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md
ExecPlan: docs/plans/180-run-a-danwa-agent-without-kikan.md
Intention: intention_01mb3y4ymheeva8fwnq3r6k1fc
```


Revision, 2026-12-30: reviewed against Shikigami and Danwa's source before implementation.
The plan now states which mentions a deployment answers until plan 178 ties agents to
participants, runs its live check on a topic of its own, measures the transport, and gives
the stub Danwa's two refusals.

Revision, 2026-12-30: reviewed again, against Danwa at `b71cc77`. Danwa now builds on
Shikigami's Keiro, so M2 raises the client pin before it fixes the author, with a stated
condition for giving the raise up. The run steps configure Danwa's worker through its
environment, start it before the server, create Shikigami's database with exact commands and
check the topic before posting more. M1 extends the boundary rule to the new distribution
and tests that Kikan cannot select `danwa-grants`. The guide states three more limits.
