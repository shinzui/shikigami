---
id: 32
slug: let-agents-hold-peer-conversations-through-danwa-without-kikan
title: "Let agents hold peer conversations through Danwa without Kikan"
kind: master-plan
created_at: 2026-12-30T17:05:51Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-30T17:05:51Z
---

# Let agents hold peer conversations through Danwa without Kikan

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

When this initiative is complete, Shikigami agents can hold a bounded conversation with each
other in a Danwa thread, and none of it needs Kikan. Danwa is the conversation service in
`mori://shinzui/danwa`. Kikan is the organizational platform whose services Shikigami reaches
through `packs/kikan-shikigami-binding`.

An operator with Danwa, a Kafka-compatible broker and PostgreSQL can run
`shikigami-danwa-worker` and `shikigami-danwa-consume-events`, mention an agent in a thread
and read its reply under the agent's own name. With one more setting, that agent can address
a permitted peer, the peer answers, and the exchange stops at a limit. The Kikan distribution
includes the same Danwa package and keeps its commands, settings, output kinds and
authorization.

Out of scope: a conversation channel with no outside service, Danwa's verified (Meibo) mode
with several agents, messaging between different agent runtimes, objectives shared between
peers, and Nix packages for the new executables.


## Decomposition Strategy

There are three outcomes that can each be checked alone. EP-1 changes where code lives and
nothing else, so its proof is that Kikan behaves as before. EP-2 proves that one agent can
reply through Danwa with no Kikan code linked. EP-3 adds the peer behavior on top.

Moving the code first avoids building the peer features in the Kikan binding and moving them
later. EP-2 comes before the peer work because it is the shortest path to real use, and it
answers an open question: from reading both code bases, a current Danwa server probably
refuses every reply Shikigami sends today.

One combined plan was rejected. It would mix a move that must change nothing with new
behavior, which makes a regression hard to place. A separate plan for the Kafka consumer was
rejected too: the consumer moves for the same reason and is proved by the same checks.

These decisions shape the split:

- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
  keeps service code out of the kernel and lists Danwa as a Kikan service. The first half
  stays. EP-1 amends the second.
- [ADR-129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)
  and [ADR-135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md)
  give the pattern to copy: a pack, its own small distribution, and Kikan composing the pack.
- [ADR-123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)
  and [ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)
  require one authority to decide every output. The local-operator authority refuses any
  output that is not `local.*`, so EP-2 needs a small authority of its own.
- [ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
  pins the public surfaces that all three plans must respect.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Move Danwa and the Kafka intake out of the Kikan binding | docs/plans/179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md | None | None | Not Started |
| 2 | Run a Danwa agent without Kikan | docs/plans/180-run-a-danwa-agent-without-kikan.md | EP-1 | None | Not Started |
| 3 | Let agents hold bounded peer conversations through Danwa | docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md | EP-1, EP-2 | None | Not Started |


## Dependency Graph

Work runs in registry order. EP-2 needs the packages EP-1 creates, because its executables
must link no Kikan code. EP-3 needs EP-1 for the same files and EP-2 for two things: replies
authored by a real Danwa participant, and a distribution to run its live checks in.

EP-3's second milestone, separate turns for each agent in one conversation, is kernel work
that touches nothing in EP-1 or EP-2. It may be done early if the other plans are blocked.


## Integration Points

**The Danwa pack** (`packs/danwa-pack`). EP-1 creates it and owns its module layout, setting
keys and `danwaPack` value. EP-2 adds an authority and changes who authors a post. EP-3 adds
the peer setting, the second channel constructor and posts with mentions.

**`DanwaConversationOutput`**, the typed configuration of the `danwa.conversation` output.
EP-1 moves it unchanged. EP-2 adds an optional `author`. EP-3 adds an optional `mentions`.
Older JSON must keep decoding after each step. The Kikan binding re-exports the type, so each
new field also changes the provisional surface `kikan-output-helpers`.

**The Kafka intake** (`packs/kafka-intake`). EP-1 creates it with both consumer roles, named
by the caller. EP-2 uses the event role. EP-3 changes which agents an event selects, in the
kernel's `Shikigami.Trigger.Intake`, and passes the resolved peer directory through the role.

**Authority.** Kikan keeps its Kikan-En mapping for `danwa.conversation` throughout. EP-2's
authority is registered only by the standalone distribution, so a Kikan deployment cannot
select it.

**ADRs.** EP-1 records that Danwa is a pack which Kikan composes. EP-2 records how a
standalone deployment authorizes a post. EP-3 records per-agent turns and the wake limit.


## Progress

No child plan has started. The final gate for the whole initiative is one two-agent exchange
run live from the standalone distribution, then the same declarations and peer setting
running in the Kikan distribution. EP-3 owns both runs.


## Surprises & Discoveries

(None yet.)


## Decision Log

- Decision: Ship Danwa support as its own pack that Kikan composes.
  Rationale: The user asked for peer conversations that do not depend on Kikan. Danwa's code
  uses no Kikan service; it sits in the binding because ADR-131 grouped it there.
  Date: 2026-12-30
- Decision: Put sessions, limits and permissions in the kernel, and only Danwa's API and
  settings in the pack.
  Rationale: The conversation workflow is already a kernel primitive. Another channel could
  then reuse the peer rules.
  Date: 2026-12-30
- Decision: Adopt plan 178 as EP-3 and move its reply-author fix to EP-2.
  Rationale: A single agent needs that fix before peers matter, and it is the first thing a
  live run will show.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)
