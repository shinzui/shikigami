# 0157. A Danwa distribution authorizes its own posts, and nothing else

Date: 2026-12-30

Status: accepted.


## Context

One authority decides every outside action a run takes, and every decision is recorded
([ADR 0123](0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)).
Two authorities existed. Kikan-En serves a composed organization and needs its services.
`local-operator` serves one person's own machine and refuses every output but its own
([ADR 0124](0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)).

Neither fits an operator who runs agents that talk through Danwa without Kikan
([ADR 0156](0156-danwa-and-the-kafka-intake-are-packages-of-their-own-beside-the-kikan-binding.md)).
With no authority configured, every post is refused.


## Decision

**`packs/danwa-pack` provides an authority, `danwa-grants`.** It allows the
`danwa.conversation` output and refuses every other output, capability and coding-agent launch
with a reason that names the mode. Its decisions are recorded as the operator's, with the
reference `danwa-grants`. The existing output grant still says which agents may post, so an
agent needs both.

**Only `standaloneDanwaPack` registers it.** `packs/danwa-distribution` composes that value.
The Kikan distribution composes `danwaPack`, which registers no authority, so a Kikan worker
cannot be configured to skip Kikan-En. Tests check both sides.

**It is for one operator, and the documentation says so.** The kernel builds the configured
authority in every trust tier, and an authority cannot see the tier it is built for. So nothing
refuses `danwa-grants` under `trust.tier=multi-tenant`, where it would not separate tenants.


## Alternatives considered

- **Extend `local-operator` to allow Danwa.** Its grants are tied to one repository and one
  person's confirmation at a terminal. A mention arrives with neither.
- **Allow everything in the standalone distribution.** It is simpler, and it would let any
  person who can mention an agent start a coding agent or reach a declared tool.
- **Register the authority in `danwaPack`.** One setting would then turn off Kikan-En in the
  Kikan distribution.


## Consequences

- An agent in this distribution is limited to talking. Anything more needs an authority that
  can decide it.
- Who may start a run is Danwa's question: anyone who can mention the agent can.
- Another distribution that wants the same limits can compose `standaloneDanwaPack`.
- If the pack interface gives authorities the trust tier, `danwa-grants` should refuse
  `multi-tenant` itself.
