---
id: 184
slug: run-the-peer-agents-in-the-kikan-distribution
title: "Run the peer agents in the Kikan distribution"
kind: exec-plan
created_at: 2026-12-31T05:26:21Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-31T05:26:21Z
---

# Run the peer agents in the Kikan distribution

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).
Implement this plan from its first milestone to its last without stopping for confirmation
between milestones. Pause only for something that needs the user's judgment, such as a
material deviation from this plan.


## Purpose / Big Picture

After this plan, two agents have held a bounded exchange in a Danwa thread while Kikan-En decided
every post. Today that is shown only for the standalone distribution, where a local authority
decides ([transcript](../evidence/plan-178/two-agents.md)). The Kikan distribution runs the same
Danwa code and accepts the same setting, but no conversation has run there.

To see it working, mention `planner` in a Danwa thread and watch it ask `researcher` and post a
final answer. Then remove one agent's grant in Kikan-En and see its next reply refused.

This plan was split from
[plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md) on 2026-12-30, when
[MasterPlan 32](../masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md)
was closed.


## Progress

- [ ] M1. The example agents have identities Kikan-En accepts, and the way to grant an agent a
  thread is known and written down.
- [ ] M2. One exchange completes in the Kikan distribution, and a removed grant stops a reply.
  Needs the user's Kikan stack.


## Surprises & Discoveries

Found by reading `mori://shinzui/kikan-en` at `3a6be36` while this plan was written. Nothing here
has been run.

- Kikan-En decides a Danwa post for one exact thread. The agent needs the relation `attacher` on
  `danwa_thread:<conversation id>`. A new thread therefore needs a new grant for each agent
  before that agent can reply.
- Kikan-En has no HTTP route that writes `attacher`. Its thread-grant route accepts `viewer`,
  `participant` and `manager` only, and a contract test keeps `attacher` out. Kikan-En's own
  tests write the relation straight to the store.
- An agent that opens a thread is checked against its declared topic, because there is no
  conversation yet: the object is `danwa_thread:release-planning`.
- Kikan-En accepts only an agent principal that starts with `agent_`. `planner` and `researcher`
  declare no identity, so plan 178's wording, "the same declarations", could not have passed.


## Decision Log

- Decision: Give the two example declarations an identity, and do not make copies for Kikan.
  Rationale: One set of declarations then runs in both distributions, which is what the packages
  promise. The standalone authority ignores the identity's form.
  Date: 2026-12-30
- Decision: Do not add a way for agents to receive thread grants in this plan.
  Rationale: Who may let an agent into a thread is Kikan-En's policy. If M1 finds no supported way
  to write the grant, that is an improvement request to `mori://shinzui/kikan-en`, and the live
  run uses a direct write to a disposable store.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

Paths are relative to the repository root.

**Danwa** (`mori://shinzui/danwa`) holds conversations. **Kikan-En** (`mori://shinzui/kikan-en`)
answers whether an agent may do one action, from relationships it stores. **Shomei**
(`mori://shinzui/shomei`) issues the token Shikigami uses to ask it. A **distribution** is a set
of executables composed from the same packages. `packs/danwa-distribution` is the standalone one
and `packs/kikan-shikigami` is the Kikan one. Both compose `packs/danwa-pack`.

- `packs/danwa-distribution/agents/peers/` holds `planner.dhall` and `researcher.dhall`.
- `packs/danwa-pack/src/DanwaPack/Output.hs` names the target of a post: the conversation id for a
  reply, the topic for a new thread.
- `packs/kikan-shikigami-binding/src/Kikan/Shikigami/Binding/Authority.hs` turns that into Kikan-En's
  `AttachDanwa` action and lists the seven settings the authority needs.
- `docs/operations/action-authorization.md` explains those settings.
- `docs/user/danwa-agents.md` is the walkthrough for the standalone distribution, with the peer
  setting `sinks.danwa.peers`.

In Kikan-En, `src/Kikan/En/Schema.hs` defines `danwa_thread`, and
`kikan-en-contract/src/Kikan/En/DanwaThread.hs` defines what its grant route accepts.

Relevant decisions:

- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md): Kikan
  services are bindings over one kernel.
- [ADR-156](../adr/0156-danwa-and-the-kafka-intake-are-packages-of-their-own-beside-the-kikan-binding.md):
  both distributions compose the same Danwa package.
- [ADR-158](../adr/0158-each-agent-has-its-own-lane-in-a-conversation-and-a-person-bounds-how-often-agents-wake-each-other.md):
  lanes, peers and the wake limit.


## Plan of Work

### Milestone 1: identities and grants

Add `identity = Some { principal = "agent_planner" }` and the same for `researcher` to the two
declarations. Load them in both distributions, and repeat one standalone exchange to show that
nothing changed there.

Then find how an operator is meant to write `attacher`. Read Kikan-En's current source and
improvement requests, since both may have moved. If there is no supported way, write an
improvement request in that repository's bundle, and use a direct write to a disposable store in
M2. Add the result to `docs/user/danwa-agents.md`: what an agent needs in the Kikan distribution
before it can answer in a thread.

This milestone needs nothing from the user.

### Milestone 2: the exchange

**This needs the user.** Ask once for all of it: a Kikan-En to use, or agreement to start a
disposable one; the Shomei client it trusts, given through the environment and never written to a
file in this repository; and agreement to run Danwa in standalone mode beside it. Danwa's verified
mode is out of scope.

Use a Kafka topic and databases of this plan's own. Start `kikan-shikigami-worker` and
`kikan-shikigami-consume-events` with the seven authority settings, `sinks.danwa.peers` and a
model. On the user's own machine the model can be their command-line login
([guide](../user/local-operator.md#a-worker-on-your-login)); the tier it needs, `local-operator`,
does not change the authority that `authorization.actions.mode=kikan` selects.

1. Create the thread, grant both agents `attacher` on it, and mention `planner`. Expect
   `planner` to ask `researcher`, `researcher` to answer, and the exchange to end by itself.
2. Create a second thread and grant it to nobody. Expect no reply and a refusal in the log.
3. In the first thread, remove `researcher`'s grant and mention `planner` again. Expect
   `planner` to reply and `researcher` to be refused.


## Concrete Steps

From the repository root, inside `nix develop`:

```bash
cabal build kikan-shikigami:exes danwa-distribution:exes
cabal run kikan-shikigami-worker -- --check-config
cabal test kikan-shikigami-test danwa-distribution-test
```

With the seven settings in the environment, the check exits 0. Follow
`docs/user/danwa-agents.md` for Danwa, the topic and the mention, with the Kikan executables in
place of the standalone ones.


## Validation and Acceptance

M1 is accepted when both declarations load in both distributions, one standalone exchange still
completes, the two test suites above pass, `just user-docs-validate` passes, and the guide says how
an agent gets its thread grant or names the improvement request that would add it.

M2 is accepted when the three steps behave as written. The log's `agent_action.authorization`
events must show an allow from Kikan-En for each post and a denial in steps 2 and 3. Record the
times, the authors and the decisions in `docs/evidence/plan-184/kikan-exchange.md`, without
message text from private conversations and without any credential.

If the exchange fails because of a fault in Shikigami, fix it here with a test.


## Idempotence and Recovery

Every step can be repeated in a new thread. Save each process id when you start it and stop it with
`kill <pid>`. Never stop a process by name. Delete the topic, the databases and the grants this
plan made. Do not write test grants to a Kikan-En that others use unless the user agrees.


## Interfaces and Dependencies

No public interface changes. The run depends on Kikan-En's `danwa_thread` object, its `attacher`
relation and `POST /v1/agent-actions/authorize`, and on Danwa's standalone mode.
