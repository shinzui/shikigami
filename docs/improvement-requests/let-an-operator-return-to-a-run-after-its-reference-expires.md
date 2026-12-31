---
type: Improvement Request
title: "Let an operator return to a run after its reference expires"
description: "Give operations clients a way back to a run that was saved, shared or left open for longer than fifteen minutes, without weakening authorization."
status: proposed
origin: mori://shinzui/shikigami-ui
timestamp: "2026-12-31T23:58:58Z"
requestId: IR-34
generated:
  by: claude-code/claude-opus-5-6
  at: "2026-12-31T23:58:58Z"
acceptanceCriteria:
  - id: AC-1
    statement: "An authorized operator can reopen a run from an address saved before a server restart and more than fifteen minutes earlier."
    verification: "Save the address of a run, restart the host, advance the clock past the reference lifetime and reopen it with the same grants."
  - id: AC-2
    statement: "The address gives no access and does not reveal whether the run exists."
    verification: "Open it as an operator outside the scope, after revocation, and with an invented value. All three answers equal the answer for a missing run."
  - id: AC-3
    statement: "A view that stays open keeps working while its operator remains authorized."
    verification: "Keep a run open for longer than one reference lifetime, then refresh and resubscribe. Revoke the grant and confirm that both are refused."
  - id: AC-4
    statement: "The address never leads to a different run or to an unproven successor."
    verification: "Repeat the existing generation and instance identity checks through the durable address."
reviews: []
links:
  - mori://shinzui/shikigami-ui/okf/designs/concepts/BRIEF-1
---
# Let an operator return to a run after its reference expires

The console planned in `mori://shinzui/shikigami-ui` gives each run an address, `/runs/:run`. Its
specification expects a person to bookmark it, send it to a colleague or follow it from a
notification, and to be authorized again on arrival (`mori://shinzui/shikigami-ui/docs/initial-spec`,
section 3.1).

A `run_` reference cannot carry that. `issueRows` in
`shikigami-core/inspection/Shikigami/Inspection/Operations/Reference.hs` binds a random value in host
memory for 900 seconds. Listing the run again returns the same reference and does not extend its
deadline, so a page that has been open for fifteen minutes loses its next read. A restart ends all
references at once, and another replica does not know them.

[Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) chose this on
purpose, and [ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) says that
expired handles require rediscovery. This request keeps the reasons for that: a reference is opaque,
carries no permission, and is checked against the admission and instance on every use. It asks for a
way to rediscover one known run. Today the client can only search the fleet again, and `GET /runs` has
no filter that names a run.

The owner chooses the shape. Three possibilities are a durable navigation reference stored with the
admission, as approvals already have for their notifications, a renewal of a live reference on
authorized use together with a durable one for addresses, or an exact lookup by an identifier that is
safe to put in an address. Raw workflow identifiers are not safe there.

## Until then

The console can explain that the address has expired and offer the list of runs. It cannot say which
run was meant.
