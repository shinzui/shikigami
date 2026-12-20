---
id: 151
slug: align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar
title: "Align the admin, api and db planes on one object and verb grammar"
kind: exec-plan
created_at: 2026-12-17T00:15:54Z
intention: "intention_01ma0nnrazeeztqwe92m5fbdqm"
master_plan: "docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-17T00:15:54Z
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-20T07:06:45Z
      mode: "implement"
      note: "Implementing milestones"
---

# Align the admin, api and db planes on one object and verb grammar

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A person operating a deployed Shikigami service uses three parts of the `shikigami`
command: `shikigami admin`, which reads and changes the service through its database;
`shikigami api`, which asks the service over HTTP; and `shikigami db`, which manages the
schema. After this plan all three read as part of one tool.

Their help shows the words the person typed (`Usage: shikigami api runs ...`), not the name
of the executable behind the plane. The four administration commands that are spelled verb
first get an object-and-verb spelling beside the old one: `shikigami admin runs enqueue`
for `enqueue-run`, `shikigami admin approvals resolve` for `resolve-approval`,
`shikigami admin agents validate` for `validate`, and `shikigami admin agents
render-lifecycle` for `render-lifecycle`. `shikigami admin --help` is grouped by what the
operator is doing instead of listing twenty-seven commands in one column. A pack can no
longer add an administration verb that hides a plane.

Every spelling that works today keeps working, including the top-level ones such as
`shikigami enqueue-run`.


## Progress

- [x] M1. `shikigami api ...` and `shikigami db ...` render usage and errors under the
      words typed, proven by process tests through the front door. Done 2026-12-19: 12
      client tests (three new: usage under `shikigami api`, the variable read and removed,
      the name rule) and 12 migration tests (three new process cases: `--help` with and
      without the variable, and `shikigami db: DATABASE_URL is required`, exit 1) pass.
      Through the front door `shikigami api runs --help` prints
      `Usage: shikigami api runs COMMAND`, bare `shikigami api` prints
      `shikigami api: choose a command; see --help` and exits 2, and `shikigami db --help`
      prints `Usage: shikigami db (COMMAND | COMMAND | COMMAND | COMMAND) [--version]`.
      `just api-baseline` is clean.
- [x] M2. The four object-and-verb spellings exist in the administration command and reach
      the same actions as the earlier spellings; `shikigami admin --help` is grouped. Done
      2026-12-19: 55 admin tests pass, six new: the verbs and their groups, each new and
      earlier spelling parsing, their helps offering the same options and arguments, the
      groups in order with every earlier verb listed, a pack's verb under Packs, a pack verb
      named `approvals` or `local` refused, and the empty agent name refused with exit 2
      under both spellings by the built `shikigami-admin`.
- [x] M3. `just api-baseline` is clean after an additive, reviewed re-pin of
      `cli-shikigami`, and `docs/operations/operator-cli.md` teaches the new spellings. Done
      2026-12-19: the tool reported `cli-shikigami` and `cli-shikigami-machine-admin` as
      CHANGED only; both re-pinned (seven new goldens, four changed), and all 24 surfaces
      are clean. The operator runbook and DOC-13 use `shikigami admin`, `shikigami api` and
      `shikigami db`. `tests/cli/contracts.py` stops at the same pack-only `watchdog` check
      as before this initiative.


## Surprises & Discoveries

- `shikigami-migrate` refused a missing `DATABASE_URL` with `fail`, which prints
  `shikigami-migrate: user error (DATABASE_URL is required)`. It now prints
  `<name>: DATABASE_URL is required` with the same exit status, 1, so the message follows
  the invoked name like the others.
- Every group after the first is marked `hidden`, as in the local plane, so the usage line
  reads `[COMMAND | <keiro-ops usage>]` rather than one `COMMAND` per group. The machine
  distribution's `machines` verb appears under Packs with no code of its own.
- ADR 0145 enumerates no administration commands, and already says a verb the administration
  command gains later is reached only as `shikigami admin VERB`, which covers `approvals`;
  it needed no edit.
- `shikigami db`'s usage line has four `COMMAND` alternatives, not the two the plan's
  transcript shows: they come from the mounted `pg-migrate-cli` parser, which this plan
  does not change (ADR 0032).


## Decision Log

- Decision: The earlier administration spellings stay visible in `shikigami admin --help`,
  under a group titled "Earlier spellings".
  Rationale: `cli-shikigami` is a stable surface, and the baseline tool treats a command
  that is no longer listed as removed. Keeping them listed makes this plan's change purely
  additive, which needs a re-pin and no new ADR.
  Date: 2026-12-16

- Decision: No Keiro operator verb is renamed or regrouped.
  Rationale: [ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md) mounts the
  `keiro-ops` command tree whole so that a command line in Keiro's documentation parses the
  same way here. Its verbs keep the heading and spelling their library gives them.
  Date: 2026-12-16

- Decision: `shikigami api runs request` and `shikigami admin runs enqueue` keep different
  verbs.
  Rationale: they are different operations under different authorities. `request` asks the
  HTTP API to accept a run and returns its acceptance; `enqueue` writes an addressed job to
  the queue directly. One word for both would hide which one a script performs.
  Date: 2026-12-16

- Decision: `shikigami-client` and `shikigami-migrate` each carry their own copy of the
  invoked-name helper.
  Rationale: `shikigami-client` may depend only on `shikigami-api`, and
  `shikigami-migrations` on no sibling at all, so neither may import
  `Shikigami.App.Cli` from `shikigami-core`. Both already carry their own `Version` module
  for the same reason. The helper is about fifteen lines.
  Date: 2026-12-16


- Decision: The two copies of the invoked-name helper also export `invokedAsVariable` and
  `wellFormedProgramName`, and `invokedProgramName` falls back to the process's own name
  before the default, as `resolveProgramName` does.
  Rationale: the plan asks for the core rule reproduced exactly; exporting the predicate
  lets the client test pin it without a process.
  Date: 2026-12-19

- Decision: The client and migration commands render help with `defaultPrefs`, so they do
  not follow the terminal's width the way `helpPrefs` does.
  Rationale: `helpPrefs` needs `terminal-size`, and this plan adds no package to either.
  Their piped help, which is what scripts and the baseline read, is the same either way.
  Date: 2026-12-19

- Decision: `adminSubcommandsWith` returns `[AdminSubcommand]`, a record of `name`, `group`
  and `fields` (the `Mod CommandFields`), and the Shikigami verbs are listed in group order.
  Rationale: the plan asked for a group tag beside the name and parser; a record states
  the three parts by name instead of a triple's position, following the record guide.
  Date: 2026-12-19

## Outcomes & Retrospective

Complete on 2026-12-19. `shikigami api` and `shikigami db` print usage and errors under
those words; `shikigami admin` groups its commands and gives the four verb-first commands an
object-and-verb spelling that shares their parsers, so the two cannot drift. Every earlier
spelling still parses and is still listed, so the stable `cli-shikigami` surface changed
additively. A distribution's admin command (`shikigami-machine-admin`) picked up the same
grouping, and its pack verbs appear under Packs.

No new friction. The baseline's group-aware reading from plan 148 meant the regrouping read
as CHANGED rather than as removals, which is what kept this plan to a re-pin.


## Context and Orientation

The `shikigami` command is a *front door*: a small executable whose first word, a *plane*,
selects a *route*. For the planes of this plan the route is *external*: the front door
replaces its process with another executable. `admin` runs `shikigami-admin`, `api` runs
`shikigami-client`, `db` runs `shikigami-migrate`. The front door was built by
`docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md`,
which must be complete before this plan starts.

Before it replaces its process, the front door sets the environment variable
`SHIKIGAMI_INVOKED_AS` to the words the person typed up to the route, such as
`shikigami api`. A program that honors the variable prints `Usage: shikigami api ...`
instead of `Usage: shikigami-client ...`, and removes the variable so its own children do
not inherit it. `shikigami-admin` already honors it, through `execParserAs` and
`resolveProgramName` in `shikigami-core/src/Shikigami/App/Cli.hs`. The other two do not
yet.

The three executables:

- `shikigami-admin` is `shikigami-server/app/admin/Main.hs` over
  `shikigami-server/src/Shikigami/Server/Command.hs`. `runAdminAs :: ProgramName ->
  [FlowPack] -> [String] -> IO ()` parses with `adminInfoWith packs`, whose commands come
  from the list `adminSubcommandsWith packs`: fifteen Shikigami verbs (`validate`,
  `render-lifecycle`, `flows`, `enqueue-run`, `resolve-approval`, `grants`, `agents`,
  `runs`, `resources`, `executions`, `workers`, `objectives`, `mandates`, `record`,
  `directory`), then the verbs of any composed *flow pack* (a package of use-case code; the
  stock command composes none). Beside that list, `opsAction` mounts the `keiro-ops` tree:
  `wf`, `timer`, `outbox`, `inbox`, `pgmq`, `projection`, `shard`, `snapshot`, `stream`,
  `replay-audit`, `rebuild`, `aggregate`. `agents` has the verbs `list` and `sync`; `runs`
  has `show`; `grants` has `list`, `grant` and `revoke`. The functions that build the four
  verb-first commands are `enqueueRunInfo`, `resolveApprovalInfo`, `validateInfo` and
  `renderLifecycleInfo` in the same file.
- `shikigami-client` is `shikigami-client/app/Main.hs`, which runs
  `join (execParser clientInfo)`; `clientInfo` is in
  `shikigami-client/src/Shikigami/Client/Command.hs` and already has an object-and-verb
  tree: `health`, `agents list|show`, `runs request|show|list|wait`. Its messages are
  prefixed with the literal `shikigami-client:`.
- `shikigami-migrate` is `shikigami-migrations/app/Main.hs`. It mounts the command parser
  of the `pg-migrate-cli` library (`plan`, `list`, `check`, `status`, `verify`, `up`,
  `repair`, `new`) and adds `verify-schema`.
  [ADR 0032](../adr/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md)
  keeps it a separate executable that reads `DATABASE_URL`, and applies ADR 0021's rule to
  it: the mounted library's commands are not renamed here.

optparse-applicative is the parsing library (version 0.19.0.0). Its `execParser` shows the
process's own name in usage lines. To show another name one calls `execParserPure prefs
info arguments` and then, for a failure or help request, `renderFailure failure name`, and
for a completion request, `execCompletion completion name`. `commandGroup "Title"` on a
`subparser` replaces the "Available commands" heading for that subparser's commands;
several subparsers joined with `<|>` give several headed groups.

The API baseline (`docs/architecture/api-baseline.md`) pins the stable surface
`cli-shikigami` in `api-baseline/surfaces.dhall`: it runs `shikigami <verb> --help` for the
paths in `adminVerbs` and compares with files under `api-baseline/goldens/cli/`. After plan
148 that list holds the eighteen legacy top-level paths and `admin`. A command or option
that disappears from a pinned text is a breaking change, which for a stable surface needs a
new ADR; a text that only gains commands is an additive change, which needs only
`just api-baseline-pin cli-shikigami` and a reviewed diff
([ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
The baseline tool reads commands under group headings; plan 148's first milestone made that
change.

`reservedFrontDoorWords` in `Shikigami.App.Cli` is the set of words the front door owns:
the five planes, `version` and `completions`. Plan 148 made `runAdminWith` refuse a pack
verb with one of those names. This plan adds the same guard for the new object names.

The grammar this plan applies is recorded in the front-door ADR written by plan 148 (find
it with `ls docs/adr | grep front-door`): `shikigami <plane> <object> <verb>`; an object
with one obvious read may be typed bare; a spelling that existed keeps working and is never
repurposed.

`tests/cli/contracts.py` runs the real executables with no database and asserts exit codes
and messages for many administration and client commands. It must keep passing as far as
it passes before this plan.

This plan is the fourth child of
`docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md`.
It does not depend on the other children. If
`docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md` is complete,
help already wraps to the terminal width through `helpPrefs`; nothing here needs it.


## Plan of Work

### Milestone 1: the client and the migration command know their invoked name

Add `shikigami-client/src/Shikigami/Client/Invocation.hs` to the client library, and
`shikigami-migrations/app/Shikigami/Migrations/Invocation.hs` as an `other-modules` entry of
the `shikigami-migrate` executable, beside its `Version` module. Each exports:

```haskell
-- | The name to show in usage and messages: the words in SHIKIGAMI_INVOKED_AS
-- when the front door set them and they are well formed (one to four words of
-- lower-case letters, digits and hyphens, at most 64 characters), otherwise
-- the given default. Removes the variable from this process's environment.
invokedProgramName :: String -> IO String

-- | 'Options.Applicative.execParser' under a given program name.
execParserNamed :: String -> ParserPrefs -> ParserInfo a -> [String] -> IO a
```

The validation rule and the behavior must match `mkProgramName`, `resolveProgramName` and
`execParserAs` in `shikigami-core/src/Shikigami/App/Cli.hs`; read that file and reproduce
its rule exactly. Add each module to its package's Cabal file, and to `compositionModules`
in `tools/style/module-ownership.json` if `just haskell-conventions` asks for it (see how
the `Version` modules beside them are listed).

In `shikigami-client/app/Main.hs`, resolve the name with the default `shikigami-client`,
read the arguments, and run `clientInfo` through `execParserNamed`. Thread the name to the
places in `shikigami-client/src/Shikigami/Client/Command.hs` that print the literal
`shikigami-client:` prefix, so a message reads `shikigami api: choose a command; see
--help` when reached through the front door. The simplest shape is to make `clientInfo`
take the name: `clientInfo :: String -> ParserInfo (IO ())`.

In `shikigami-migrations/app/Main.hs`, do the same with the default `shikigami-migrate`.

Tests. `shikigami-client/test/Main.hs` already parses with `execParserPure` and renders
failures with `renderFailure`. Add: a failing parse rendered under `shikigami api` starts
`Usage: shikigami api`; `invokedProgramName` returns the variable's value when it is well
formed and the default when it is empty or contains a newline, and in both cases the
variable is no longer in the environment afterwards. The existing tests that render under
the default name keep passing.

Neither package's test suite runs its executable today. Add one process case to
`shikigami-migrations-test` (add `build-tool-depends: shikigami-migrations:shikigami-migrate`
and `process` to that suite): `shikigami-migrate --help` with `SHIKIGAMI_INVOKED_AS` set to
`shikigami db` exits 0 and starts `Usage: shikigami db`, and without the variable starts
`Usage: shikigami-migrate`. It needs no database. The executable's module cannot be
imported by a test suite, which is why this check is at the process level.

### Milestone 2: object-and-verb spellings and grouped help

In `shikigami-server/src/Shikigami/Server/Command.hs`:

Add `enqueue` to `runsSubcommands`, built from the same parser as `enqueueRunInfo`. Add
`validate` and `render-lifecycle` to `agentsSubcommands`, built from the same parsers as
`validateInfo` and `renderLifecycleInfo`. Add a new top-level object `approvals` with one
verb, `resolve`, built from the same parser as `resolveApprovalInfo`. Share each parser as a
value; do not copy option definitions, so the two spellings can never drift.

Replace the single `subparser (foldMap snd (adminSubcommandsWith packs))` with one
`subparser` per group, joined with `<|>`, each carrying `commandGroup`. Keep
`adminSubcommandsWith` returning the flat list of names and parsers, because tests and the
`repeatedVerbs` check use it; add a group tag to each entry and build the grouped parser
from it:

```haskell
-- | Where a verb is listed in `shikigami admin --help`.
data AdminGroup
  = AgentsAndRuns
  | Authority
  | Work
  | Record
  | Packs
  | EarlierSpellings
  deriving stock (Eq, Ord, Show, Bounded, Enum)

adminGroupTitle :: AdminGroup -> String
```

with this assignment:

```text
Agents and runs      agents  runs  flows
Authority            approvals  grants  mandates  directory
Work                 objectives  workers  executions  resources
Record               record
Packs                every verb a composed pack contributes
Earlier spellings    validate  render-lifecycle  enqueue-run  resolve-approval
```

A group with no verbs, such as "Packs" in the stock command, is omitted. The Keiro verbs
come from `opsAction` and keep the heading their library renders.

Extend the guard in `runAdminWith`: a pack verb named `approvals` or any other Shikigami
verb is already refused by `repeatedVerbs`; confirm a test covers the new `approvals`
object, and that a pack verb named after a plane is still refused.

Tests in `shikigami-server/test/Shikigami/Server/CommandSpec.hs`: each new spelling parses,
and `<new spelling> --help` and `<earlier spelling> --help` list the same options (compare
the option names extracted from the two rendered help texts); the root help contains the
group titles in order and every one of the fifteen earlier verb names still appears in it;
a synthetic pack contributing a verb is listed under "Packs". Add process checks to the
same suite for refusals that need no database, mirroring `tests/cli/contracts.py`:

```text
shikigami-admin runs enqueue "" --payload -      exit 2, "agent name must not be empty"
shikigami-admin enqueue-run "" --payload -       exit 2, the same message
```

### Milestone 3: the baseline and the documents

Add to `adminVerbs` in `api-baseline/surfaces.dhall` the paths `[ "admin", "runs" ]`,
`[ "admin", "runs", "enqueue" ]`, `[ "admin", "approvals" ]`,
`[ "admin", "approvals", "resolve" ]`, `[ "admin", "agents" ]`,
`[ "admin", "agents", "validate" ]` and `[ "admin", "agents", "render-lifecycle" ]`.

Run `just api-baseline --only cli-shikigami`. Expect `CHANGED`, never `BREAKING`:
`shikigami admin --help` changed layout and gained `approvals`; the legacy `shikigami runs
--help` and `shikigami agents --help` gained verbs; the new paths have no pinned text; every
other pinned text is unchanged. If the tool reports `BREAKING`, a command or option went
missing from a help text; fix that instead of pinning. Then run
`just api-baseline-pin cli-shikigami`, review the diff, and commit the inventory, the
goldens and the code together.

In `docs/operations/operator-cli.md` and the administration sections of
`docs/user/cli.md`, show each command as `shikigami admin ...`, use the four new spellings,
and add one short paragraph saying the earlier and top-level spellings remain accepted. In
the client and migration sections, show `shikigami api ...` and `shikigami db ...`. Add the
grouped command list to the front-door ADR's description of the administration plane if it
enumerates commands.


## Concrete Steps

All commands run from the repository root inside the development shell.

Record the starting point:

```bash
python3 tests/cli/contracts.py
```

Note the line at which it stops, if it does.

```bash
cabal build exe:shikigami exe:shikigami-admin exe:shikigami-client exe:shikigami-migrate
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
cabal test shikigami-client-test
cabal test shikigami-migrations-test
cabal test shikigami-server-test --test-options='-p /Command/'
just haskell-conventions
```

For Milestone 3:

```bash
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-agent-run exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just api-baseline --only cli-shikigami
just api-baseline-pin cli-shikigami
git diff --stat api-baseline/
just api-baseline
python3 tests/cli/contracts.py
```

`shikigami-machine-admin` and the Kikan and example distributions call `runAdminWith` with
their packs, so they pick up the grouped help. Build them and run the machine surface check
to see what moved:

```bash
cabal build exe:shikigami-machine-admin exe:kikan-shikigami exe:shikigami-examples
just api-baseline --only cli-shikigami-machine-admin
```

That surface is provisional. A `CHANGED` finding there is the same additive change and is
re-pinned with `just api-baseline-pin cli-shikigami-machine-admin`; a `BREAKING` finding is
a defect in this plan.

Commits follow Conventional Commits with these trailers:

```text
feat(cli): give admin commands object and verb spellings and grouped help

MasterPlan: docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md
ExecPlan: docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md
Intention: intention_01ma0nnrazeeztqwe92m5fbdqm
```


## Validation and Acceptance

Usage shows what was typed, on every plane:

```console
$ shikigami api runs --help | head -1
Usage: shikigami api runs COMMAND
$ shikigami db --help | head -1
Usage: shikigami db (COMMAND | COMMAND)
$ shikigami api; echo "exit $?"
shikigami api: choose a command; see --help
exit 2
$ shikigami-client --help | head -1
Usage: shikigami-client [--token TOKEN] [COMMAND] ...
```

The new spellings reach the same commands. Both refusals below happen before any database
is opened:

```console
$ shikigami admin runs enqueue "" --payload - </dev/null; echo "exit $?"
... agent name must not be empty
exit 2
$ shikigami enqueue-run "" --payload - </dev/null; echo "exit $?"
... agent name must not be empty
exit 2
$ diff <(shikigami admin agents validate agents/heartbeat.dhall 2>&1; echo $?) <(shikigami validate agents/heartbeat.dhall 2>&1; echo $?)
```

The last command prints nothing.

The grouped help:

```console
$ shikigami admin --help
Usage: shikigami admin [COMMAND | ...] [--config PATH] [--set KEY=VALUE] ...

  shikigami declared-agent runtime: administrative commands

Agents and runs
  agents                   Inspect, sync and validate declared agents
  runs                     Inspect an agent run, or enqueue one
  flows                    List every composed flow ...

Authority
  approvals                Approve or reject pending human approval tokens
  grants                   Inspect and change per-agent sink permission grants
  mandates                 ...
  directory                ...

Work
  objectives  ...

Record
  record      ...

Earlier spellings
  validate                 Parse and validate an agent manifest (.dhall)
  render-lifecycle         Render a Flow agent lifecycle as Mermaid
  enqueue-run              Enqueue an addressed run job for a named agent
  resolve-approval         Approve or reject one pending human approval token
...
```

Required acceptance: the test commands pass; `just api-baseline` is clean after a re-pin
that the tool reported as `CHANGED` only; `python3 tests/cli/contracts.py` gets at least as
far as it did before; the three `console` transcripts above reproduce.

Every command touched here keeps the exit codes it has: 2 for a usage error, 3 for an
unreadable configuration source, 4 for a configuration value that does not resolve.


## Idempotence and Recovery

Every step can be repeated. A re-pin made over an unintended change is undone with
`git checkout -- api-baseline/goldens/cli api-baseline/surfaces.dhall`.

Do not remove or rename an earlier spelling to make a test pass: every one of them is
pinned as a stable surface, and removing one requires a new ADR.

Nothing here changes stored data, a database schema or a workflow body.


## Interfaces and Dependencies

Libraries: `optparse-applicative` 0.19.0.0 (`execParserPure`, `renderFailure`,
`execCompletion`, `commandGroup`). No new package.

At the end of this plan: `Shikigami.Client.Invocation` (in the client library) and
`Shikigami.Migrations.Invocation` (a module of the `shikigami-migrate` executable) export
`invokedProgramName` and `execParserNamed`;
`Shikigami.Client.Command.clientInfo` takes the program name;
`Shikigami.Server.Command` exports `AdminGroup` and `adminGroupTitle`, and
`adminSubcommandsWith` carries a group for each verb.

Prerequisite: plan 148 complete, including its first milestone (the baseline tool reads
grouped command sections) and `runAdminAs`. Consumers:
`docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md`
documents these spellings across the remaining documents;
`docs/plans/153-give-each-distribution-the-same-front-door.md` mounts the grouped
administration parser natively in each distribution's front door.
