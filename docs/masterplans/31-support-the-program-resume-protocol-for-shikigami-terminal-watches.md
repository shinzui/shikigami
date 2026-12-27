---
id: 31
slug: support-the-program-resume-protocol-for-shikigami-terminal-watches
title: "Support the Program Resume Protocol for Shikigami terminal watches"
kind: master-plan
created_at: 2026-12-27T18:54:12Z
intention: "intention_01mawdgp95ee1ap871peshppwa"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-27T18:54:12Z
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:01:27Z
      verdict: "changes-requested"
      note: "Assign composed-route qualification and specify when a restored owner can clear before its first publication."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:04:01Z
      mode: "update"
      note: "Coordinate initial ownership, independent linked-route checks and proposed ADR 154."
---

# Support the Program Resume Protocol for Shikigami terminal watches

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

When a terminal restarts, an operator can come back to the same live run or
file-backed principal directory. A supporting terminal such as Rex may start
the command zero, one or several times. Each start reads the current state.
The terminal receives a repeatable viewing command through the
[Program Resume Protocol, revision 0.6](https://www.superlogical.com/rex/docs/build/program-resume) (OSC 7577). It receives no credentials or authority to change a run.

Offer this for human-readable `shikigami local runs watch RUN-ID` when the
database and approval inbox can be identified safely, and for
`shikigami admin directory check --watch` in file mode. Cover equivalent direct and composed
entry points where their executable and route are unambiguous. Preserve
ordinary behavior on unsupported terminals and keep machine output clean.
Publish a reusable, independently runnable Haskell pattern in
[mori://shinzui/haskell-jitsurei](mori://shinzui/haskell-jitsurei).

Do not replay prompts, jobs, `agent run --resume`, `--wait`, approvals,
`local up`, daemon startup or migrations. The attended vendor owns its session.
Other one-shot commands, hooks, stdio servers, diagnostics, completions, JSON,
pipes, remote directory bindings and ambiguous targets stay silent. No changes
to Rex, terminal restore policy, durable workflows, journals or database schemas.


## Decomposition Strategy

The terminal protocol has one sender and two different decisions about what
is safe to reopen. EP-1 owns the sender, child token isolation and a shared
test terminal. EP-2 can prove the first real restart using a disposable JSON
file. EP-3 must also prevent database and inbox drift, and demonstrate that
reopening a view cannot advance the run. A global replay of the original
arguments could repeat a mutation, expose a connection string or start a
second agent. EP-4 owns a general example that Haskell authors can adopt
without linking Shikigami.

[ADR 125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md) assigns process adapters to the host library. [ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) leaves command
ownership with each plane. [ADR 72](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) and [ADR 146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md) protect explicit input,
redaction and offline discovery. [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) requires reviewing changes against
the baseline. [ADR 40](../adr/0040-response-options-and-foreground-launches-have-separate-authority.md), [ADR 124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md) and [ADR 140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md) separate foreground use, operator
authority and restricted model sessions. [ADR 24](../adr/0024-a-configured-principal-directory-fails-closed-to-its-last-valid-snapshot.md) and [ADR 142](../adr/0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md) require a valid
directory source and its freshness policy. [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) and [ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md) require
current, authorized evidence for a run view. Mori searches for program resume
and OSC 7577 found no governing cross-repository ADR.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Implement OSC 7577 reporting and protect the terminal token | [docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md](../plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md) | None | None | Not Started |
| 2 | Restore file-backed directory watches in the terminal | [docs/plans/175-restore-file-backed-directory-watches-in-the-terminal.md](../plans/175-restore-file-backed-directory-watches-in-the-terminal.md) | EP-1 | None | Not Started |
| 3 | Reopen a local run watch against the same store and inbox | [docs/plans/176-reopen-a-local-run-watch-against-the-same-store-and-inbox.md](../plans/176-reopen-a-local-run-watch-against-the-same-store-and-inbox.md) | EP-1 | EP-2 | Not Started |
| 4 | Publish a reusable Haskell Program Resume pattern in haskell-jitsurei | [docs/plans/177-publish-a-reusable-haskell-program-resume-pattern-in-haskell-jitsurei.md](../plans/177-publish-a-reusable-haskell-program-resume-pattern-in-haskell-jitsurei.md) | None | EP-1 | Not Started |


## Dependency Graph

EP-1 and EP-4 may start immediately. EP-2 and EP-3 each require all of EP-1,
including the terminal harness and child-environment checks. They can then
proceed independently. Prefer EP-2's inexpensive file round trip first to
catch signal or command routing mistakes early. EP-4 can reuse EP-1's evidence
when available. Their integration check is required at closeout in either order.


## Integration Points

EP-1 owns [proposed ADR 154](../adr/0154-terminal-resume-reopens-only-a-verified-view.md),
the reserved token checks in core configuration and delegated processes,
`Shikigami.App.Cli.ProgramResume` in `shikigami-core:local-host`,
`shikigami-core/shikigami-core.cabal`, the `resume-test-support` test component
and its pseudo-terminal fixture. A checked `ResumeCommand` contains literal arguments and
optional absolute cwd. A scoped `Reporter` authenticates and serializes updates,
withdraws invalid targets, reports again on foreground return and clears on
deliberate exit or confirmed completion. Loss of the terminal, SIGHUP and
SIGTERM cause no clear. EP-3 marks a validated guarded reopen when entering
the reporter so an already completed run can clear its inherited record.
EP-2 and unguarded EP-3 use `Fresh`. Only a validated EP-3 reopen uses
`Restored`. EP-1 proves both cases in a pseudo-terminal before either command
adopts the adapter. No plan registers from a generic router, parser or workflow.

EP-2 owns the server's directory builder and operator guide. EP-3 owns the
agent's watch-only target check, local guide and the corresponding ADR
amendment. Both construct an absolute executable and an explicit route from
known entry points. Neither saves shell input or credentials. Each owns its
package's Cabal wiring and tests. For each, use EP-1's fixture to verify a
real report and run its decoded arguments in a fresh process before broadening
coverage. Treat the terminal's actual restore choice as discretionary.

EP-1 defines how the fixture accepts the absolute path of a freshly built
`shikigami-examples`. EP-2 checks its linked admin route and owns any admin
wiring in the distribution entry points. EP-3 checks its native local route
through the agent's existing front door. Each runs its own linked check
without depending on the other or adding a pack dependency to a stock suite.
EP-2 checks unchanged admin help. EP-3 owns any reviewed local help re-pin.

EP-4 owns `mori://shinzui/haskell-jitsurei/docs/cli-program-resume` and
`mori://shinzui/haskell-jitsurei/okf/patterns/concepts/cli/program-resume`,
both pending creation. It owns the independent example and catalog checks.
At closeout compare the two published byte vectors, exit behavior and
child-token rules between EP-1 and EP-4. The coordinator records evidence
for both real viewer round trips, negative cases and catalog discovery here.
Resolve differences against the linked specification. Revisit ADR 154 at
closeout with evidence from both viewers before marking it accepted.


## Progress

Planning complete. No implementation has started. EP-1 and EP-4 are ready.
EP-2 and EP-3 await EP-1. The two command round trips and comparison against
the runnable catalog example remain open.


## Surprises & Discoveries

The examples executable is built separately from both stock suites. During
review a previously built copy handled directory checks but lacked the current
local watch command. Finding a binary on PATH alone cannot qualify either route.


## Decision Log

2026-12-27. Separate terminal reporting from application recovery. The local
watch and file directory can observe current state repeatedly. A foreground
prompt, a scheduler or a workflow resume can initiate work. The vendor launcher
also has no stable session identifier to report on the vendor's behalf.

2026-12-27. Keep the Haskell cookbook independently verifiable against the
published vectors so it remains useful outside the Shikigami release cycle.

Revision 2026-12-27. Assigned each linked route a fresh-process check and made
restored ownership explicit so the two viewers can qualify independently.


## Outcomes & Retrospective
