# 0156. Danwa and the Kafka intake are packages of their own, beside the Kikan binding

Date: 2026-12-30

Status: accepted. Amends [ADR 0131](0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md).


## Context

ADR-131 put every piece that knows an outside service into one pack,
`packs/kikan-shikigami-binding`. Danwa's output, approval channel and conversation channel went
there, and so did the two Kafka consumer roles. That made one package a Kikan service catalog
with two members that are not Kikan services.

Danwa is a chat server that runs without Kikan. Its own standalone mode needs no Shomei
credential and no Kikan-En. The consumers read public topics from a broker. An operator who
wanted agents that talk through Danwa still had to compose the binding, which brings Kikan-En
authority, the Shomei client, the Meibo directory and settings for five other services.


## Decision

**`packs/danwa-pack` owns Danwa.** It is one flow pack value, `danwaPack`, with the
`danwa.conversation` output, the `danwa` approval channel, the conversation channel that reads
Danwa's addressed messages, the settings under `sinks.danwa`, and the typed output and its Dhall
helper. The approval channel stays the preferred one.

**`packs/kafka-intake` owns the Kafka transport and both consumer roles.** It has one public
library, `consumer`, and no main library: a pack's main library may not use `shikigami-workers`,
which a role needs. A role takes the executable's name and telemetry service name from the
distribution that builds it.

**Both name nothing of Kikan's.** No stanza of either, tests included, depends on a `kikan-*`,
`shomei-*` or `rei-*` package or imports a `Kikan.` module. `KernelBoundarySpec` checks it, so
a distribution can compose them without Kikan.

**The Kikan distribution composes them beside the binding.** Its settings, outputs, channels,
command names and help did not change. The binding re-exports the typed Danwa outputs and its
Dhall file still offers `danwaConversation`, because packs and declarations already import them
from there. It also keeps the authority mapping that asks Kikan-En about a Danwa post: which
authority judges an action is the distribution's choice, not Danwa's.


## Alternatives considered

**Compose the binding and leave the Kikan services unconfigured.** The binding registers an
authority and settings that an operator without Kikan has to understand and then ignore.

**Move only the event consumer.** Both roles share one transport and neither uses a Kikan
service. Splitting them would leave two copies, or make the binding depend on the new package.

**Drop the binding's Danwa names.** It would break declarations and packs for no gain. The
API baseline pins those names.


## Consequences

A new chat or signal service that works without Kikan gets a pack of its own. The binding holds
services that only make sense inside Kikan.

`renderApprovalMessage` now belongs to the kernel's approval channel port, since channels in two
packs render the same ask. It is part of the stable `kernel-ports` surface.

A distribution that composes the binding without `danwaPack` accepts no `sinks.danwa` setting
and delivers no `danwa.conversation` output, although the binding's helpers can still declare
one. The refusal names the kind.
