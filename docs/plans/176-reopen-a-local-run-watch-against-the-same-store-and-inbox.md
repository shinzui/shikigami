---
id: 176
slug: reopen-a-local-run-watch-against-the-same-store-and-inbox
title: "Reopen a local run watch against the same store and inbox"
kind: exec-plan
created_at: 2026-12-27T18:54:23Z
intention: "intention_01mawdgp95ee1ap871peshppwa"
master_plan: "docs/masterplans/31-support-the-program-resume-protocol-for-shikigami-terminal-watches.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-27T18:54:23Z
---

# Reopen a local run watch against the same store and inbox

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Reopen a human-readable run watch after a terminal restart. The operator sees
a new observation of the same run, with only actions still available to that
operator. No restored command can resolve an approval, start work or resume a
parked workflow. A changed database or inbox must stop restoration before any read.


## Progress

- [ ] M1. The CLI can reconstruct and check a read-only target without exposing connection details.
- [ ] M2. An active watch registers and reopens from fresh evidence. JSON and other commands remain unchanged.
- [ ] M3. A disposable PostgreSQL run proves target mismatch refusal, repeatability and selective clearing.


## Surprises & Discoveries


## Decision Log

2026-12-27. Add a watch-only target check to prevent a changed shell environment
from silently selecting a different store. Treat unsupported connection shapes as
ordinary non-reporting watches. Keep credentials in existing configuration.


## Outcomes & Retrospective


## Context and Orientation

The prerequisite `docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md` must be Complete. It supplies
`Shikigami.App.Cli.ProgramResume` in `shikigami-core:local-host` and a test-only
`Shikigami.ProgramResumeFixture` in `shikigami-core:resume-test-support`.
The [Program Resume Protocol, revision 0.6](https://www.superlogical.com/rex/docs/build/program-resume) lets a terminal optionally start a fresh process with
the reported arguments, possibly more than once, under changed shell settings.

Use `withReporter` to scope a viewer. It stays inactive without a valid
`OSC7577_TOKEN` or a foreground terminal shared by input and output. Give
`publish` a checked `ResumeCommand` with separate arguments. It owns byte
encoding, size checks, authentication and reissue after SIGCONT. Use `finish`
on confirmed completion and `withdraw` when a previously reported target
becomes invalid. The adapter handles Ctrl-C. Never clear on hangup, TERM, lost
output or generic exception cleanup. No registration failure may fail the watch.
Use the actual executable's absolute path and known route, skipping ambiguous
identities. Never parse display text, trust `SHIKIGAMI_INVOKED_AS` as executable
input, or replay the original argument list.

[ADR 72](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) fixes explicit input and redaction. [ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) distinguishes the native
`shikigami local` route from `shikigami-local`. [ADR 146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md) keeps completion offline.
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) governs additive CLI changes. [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) and [ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md) require fresh owner
evidence, including the local approval inbox, and invalidate actions on stale
views. A watch subscribes to current state. It has no persistent event cursor.

`shikigami-agent/src/Shikigami/Agent/Command.hs` builds `localRole` and parses
`WatchRun` with `mkWorkflowId`. `Shikigami.App.Role.runRoleAs` in
`shikigami-core/src/Shikigami/App/Role.hs` resolves configuration before running
an action. `shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs` obtains
the connection and `approvalInboxDirectory`, checks migrations and uses
`Watch.withRegistry` and `Watch.withViewer`. Its `consume` loop applies frames,
flushes each view, and ends on a confirmed terminal frame. The separate
`shikigami-agent/src/Shikigami/Agent/Command/Parking.hs` suggests a mutating
`agent run --resume` invocation. That suggestion must never enter a report.


## Plan of Work

### M1. Pin the watch target without persisting configuration

Add `shikigami-agent/src/Shikigami/Agent/Command/WatchTarget.hs` and a
watch-only `--resume-target` option accepting a versioned comparison value
(`v1-` and 64 lowercase hex digits). It grants no permissions. Validate even
when the new terminal supplies no token. Reject malformed input as usage,
and refuse a missing, unsupported or changed guarded target with a short
redacted error and nonzero status before migration checks, store or inbox IO.
Ordinary unguarded watches still accept all existing configuration forms.

Use a narrow, testable subset for automatic reporting. Require an explicit single
PostgreSQL URI with user, host, port and database. Accept an explicit absolute
Unix socket directory encoded in the host for the local fixture. Parse with a
reviewed URI library, checking its interpretation against the actual PostgreSQL
client. Reject ambiguous escapes, missing fields, multiple hosts, relative sockets,
fragments, query options, service-based resolution and ambient host-address
overrides. Decline any form whose effective destination cannot be proven.
Never rewrite the connection used by the existing store. Credential changes
alone should not alter the public destination.

Compute a stable SHA-256 comparison value over versioned, length-delimited UTF-8
fields for the non-secret endpoint, port, database, user, absolute normalized
inbox and exact workflow ID. Exclude passwords, the raw connection string,
tokens and configuration contents completely. The comparison detects drift
in the selected coordinates. It cannot detect replacement of a database behind
the same address. Use the existing configuration resolver on every start. Pass only
ordered absolute paths for explicit regular `--config` files, if any. Ignore
unrelated settings. Suppress registration when named overrides or `--set`
inputs are present. Never forward those arguments.

To retain source information, adapt the local parser composition in `localRole`
to close over the parsed `ConfigOptions` from `withConfigOptions` in
`shikigami-core/src/Shikigami/App/Config/Load.hs`. Pass the watch builder only
paths and a flag for overrides. Keep the public `RoleInfo` result shape and
diagnostic ordering intact. Avoid parsing raw arguments again. Build a literal
vector ending in `runs watch RUN-ID --resume-target VALUE`. Use `local` before
the plane arguments for a known front door and omit it for `shikigami-local`.
Use only IDs that round trip as one positional argument. Absolute paths remove
the need for cwd. Test through the parser and actual configuration resolver in
`shikigami-agent/test/Shikigami/Agent/CommandSpec.hs`. A different inbox, role,
database, host, port or run ID must fail before a connection attempt.

### M2. Report only after successful observation

Scope the reporter around the entire text watch, outside the resubscription
loop. Publish once after the first successfully applied, displayed and flushed
nonterminal view. On a confirmed end call `finish` even if a restored watch
finds the run already finished. Leave a first unguarded terminal observation
unregistered. Keep stale and resync behavior, discard old actions, and require
a fresh snapshot on restoration. A stale frame is no evidence of completion.
Never serialize the graph, action hints, inbox data or stream coordinates.

Keep `RunsJson` and redirected output outside reporting, even on a terminal
with a token. In `shikigami-agent/shikigami-agent.cabal` register the new
module and test component dependencies. Extend
`shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs` using both executable
build tools and the prerequisite's pseudo-terminal fixture. For the first
round trip, verify the captured frame, then run its literal argument vector
twice in fresh processes with new dummy tokens. Both must begin with a new
snapshot. Test process exit and changed credentials independently of the
terminal's willingness to restore.

### M3. Verify a real parked run and document the boundary

Adapt the disposable trial below to the Haskell process fixture. Stop the
first viewer with TERM, resolve only the fixture approval in a separate
operator process, then replay the captured argv before the operator resumes
the run. The new viewer must withdraw the old action immediately. Only the
operator's explicit resume may advance the work. Confirm the watch clears
when the run finishes. Compare run IDs, pending decisions and action records
around repeated opens to exclude duplicate work.

Explain eligibility, the check's limitations, command spelling, unsupported
connections and the manual fallback in `docs/user/local-operator.md`.
Maintain its bundle log and index per local conventions. Document the target
guard in the terminal ADR established by the prerequisite.


## Concrete Steps

Start at the repository root. Initialize the schema if empty, enter the developer
shell and run the agent suite at each milestone. At M3 run the remaining checks.

```bash
git submodule update --init
nix develop
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding exe:shikigami-migrate
just cli-bin
just api-baseline
just user-docs-validate
```

For a manual check in a fresh Bash shell as a non-root user, create a disposable
socket-only database. Use a new temporary directory each time.

```bash
export PATH="$PWD/build/cli-bin:$PATH"
trial=$(mktemp -d)
export PGHOST="$trial" PGDATA="$trial/pg" PGDATABASE=postgres
export XDG_CONFIG_HOME="$trial/config" XDG_STATE_HOME="$trial/state"
export SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR="$trial/state/shikigami"
export SHIKIGAMI_BEHAVIOR_PROVIDER=stub
export PG_CONNECTION_STRING="postgresql://$(id -un)@$(jq -rn --arg x "$PGHOST" '$x|@uri'):5432/postgres"
export DATABASE_URL="host=$PGHOST port=5432 dbname=postgres user=$(id -un)"
initdb --auth=trust --no-locale --encoding=UTF8
pg_ctl start -w -l "$trial/postgres.log" -o "-k $trial -p 5432 -c listen_addresses=''"
trap 'pg_ctl stop -w -m fast -D "$trial/pg"' EXIT
shikigami db up
shikigami agent run --set trust.tier=local-operator --set approval.require_outputs=local.report \
  --agent agents/proof/portable-note.dhall --payload '{"topic":"terminal watch"}'
```

Set `RUN_ID` to the printed trial identifier. Leave this shell open for the
database lifetime. Observe the pending action and interrupt the watch with Ctrl-C.

```bash
shikigami local runs watch "$RUN_ID"
shikigami local runs explain "$RUN_ID" --json
```


## Validation and Acceptance

Require passing suites, a still-parked run after Ctrl-C, matching fresh views
and no unexpected baseline changes. Review any intentional additive help delta
against `api-baseline/surfaces.dhall` before refreshing only its affected golden.
Test token-bearing JSON, pipes, no token, already ended, unknown and initially
refused runs, help, completion, `runs explain`, `agent run --wait` and offline
diagnostics for absence of reports. Include an argument and credential sentinel
in negative tests and inspect decoded fields as well as raw streams. Verify
Ctrl-C and completion issue clear after registration. HUP, TERM, resync and
lost output must not. Test changed shell overrides, absent files and mismatched
stores without accessing a second real database.


## Idempotence and Recovery

Every trial owns only its directory, database and fixture PIDs. Exit the Bash
shell to stop PostgreSQL. Clean up only those test resources. If a destination
is ambiguous, keep normal watch behavior and withhold registration. On rollback
disable publishing first and retain refusal of stale guarded invocations.
No changes to workflow code, migrations, journals or approval authority.


## Interfaces and Dependencies

Hard dependency `docs/plans/174-implement-osc-7577-reporting-and-protect-the-terminal-token.md`. Use its reporter and test harness.
Verify dependency sources with Mori before selecting URI and digest APIs, and
check published releases and tags before setting bounds. This plan owns the
guard and local view builder. The database connection remains a secret of the
existing role. The terminal receives no environment snapshot or new state file.
