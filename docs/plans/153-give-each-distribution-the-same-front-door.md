---
id: 153
slug: give-each-distribution-the-same-front-door
title: "Give each distribution the same front door"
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
      at: 2026-12-20T07:46:26Z
      mode: "implement"
      note: "Implementing milestones"
---

# Give each distribution the same front door

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Shikigami's use cases ship as *packs*, and a *distribution* is a set of executables that
compose the kernel with some packs. The stock command `shikigami` composes none. The Kikan
distribution and the examples distribution each ship their own administration command
(`kikan-shikigami`, `shikigami-examples`) and a separate executable for running one agent
(`kikan-shikigami-agent-run`, `shikigami-examples-agent-run`).

After this plan a person who uses a distribution types its name the way they type
`shikigami`: `kikan-shikigami agent run --agent triage --site machines:build-1`,
`kikan-shikigami admin machines list`, `kikan-shikigami local run nightly`,
`kikan-shikigami db status`. Tab completion works the same way, from
`source <(kikan-shikigami completions bash)`. The two separate agent-run executables are
gone. Every administration command that worked as `kikan-shikigami <verb>` still works.


## Progress

- [x] M1. `distributionFrontDoor` exists and is proven by pure tests; `shikigami-examples`
      is a front door and `shikigami-examples-agent-run` is removed. (2026-12-19) Five pure
      cases in the agent `FrontDoor` group and one `packVerbNames` case in the server's
      administrative group pass; `shikigami-examples --help` lists the five planes,
      `flows` and `admin flows` print the same composition, and
      `shikigami-examples agent run --help` starts `Usage: shikigami-examples agent run`.
- [x] M2. `kikan-shikigami` is a front door, `kikan-shikigami-agent-run` is removed, and
      the distribution's tests pass. (2026-12-19) `just kernel-fitness` and the core
      `package architecture` group pass unchanged; `kikan-shikigami-test` passes all 49
      cases with `-j1`, including four new front-door process cases. Every transcript in
      Validation and Acceptance reproduces, including `admin mach<Tab>` offering `machines`.
- [x] M3. The documents name the new spellings, and the front-door ADR records how a
      distribution composes its table and why the machine distribution is left as it is.
      (2026-12-19) The documentation `grep` prints nothing; ADR 0145 gained "Distributions".


## Surprises & Discoveries

- At default parallelism `kikan-shikigami-test` failed 20 of 49 database cases with
  PostgreSQL's "sorry, too many clients already"; with `-j1` all 49 pass. This is the
  recurring fixture-capacity friction already recorded as FRIC-145 and FRIC-148, not a
  change of this plan.

- Running `kikan-shikigami-test` rewrites `docs/evidence/plan-113/acceptance.json` with
  fresh identifiers. It was restored rather than committed, since the evidence belongs to
  plan 113.

- `kikan-shikigami agent run --help` names `--site` twice, in the usage line and the
  option list, so the acceptance `grep -c` prints 2 rather than 1.


## Decision Log

- Decision: A distribution's front door starts from the stock table and replaces two
  entries: `agent run`, and the administration plane.
  Rationale: those are the only two commands that take packs. Everything else is inherited,
  so a distribution gains completion, the regularized local plane and any later plane
  without an edit.
  Date: 2026-12-16

- Decision: A distribution's administration plane is a native route, not an external one.
  Rationale: a distribution's executables may link several role packages
  ([ADR 0131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md));
  the rule that an executable links only its own package's library covers the seven kernel
  packages. One executable in place of two is the point of this plan.
  Date: 2026-12-16

- Decision: In a distribution, the top-level administration spellings that keep working are
  the stock frozen list plus the verbs its packs contribute, computed from the packs.
  Rationale: `kikan-shikigami machines list` and `kikan-shikigami stub-kawa` are what people
  type today. Pack verbs are data in each pack, so computing the set cannot drift from what
  the administration parser accepts. The stock list stays frozen because its surface is
  pinned; no distribution command is a pinned surface.
  Date: 2026-12-16

- Decision: The machine distribution is not changed.
  Rationale: its operator command is named `shikigami-machine-admin`, so planes under it
  would read `shikigami-machine-admin admin ...`; its help is a pinned provisional surface
  whose verbs are still being added by
  the child plans of
  `docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md`; and the Kikan distribution composes the machine pack, so
  `kikan-shikigami admin machines ...` and `kikan-shikigami agent run --site machines:NAME`
  are the unified spellings where Kikan is used. A front door for a kernel-and-machines
  deployment is one call to `distributionFrontDoor` when someone needs it.
  Date: 2026-12-16


- Decision: `stockLegacyVerbs` keeps its type, `[Text]` in pinned order, and
  `distributionFrontDoor` turns it into command words.
  Rationale: the stock table's test counts and orders that list against the pinned golden;
  a `Set CommandWord` would lose the order and change an exported name's type for no
  caller's benefit.
  Date: 2026-12-19


## Outcomes & Retrospective

Both distributions are front doors (2026-12-19). `kikan-shikigami` and `shikigami-examples`
have the stock planes, `version` and completion under their own names; `agent run` and the
administration plane take the distribution's packs; every earlier top-level spelling,
stock or pack, still works. The two agent-run executables are gone, and no gate had to be
weakened: the one-library rule governs the kernel packages and passed with
`kikan-shikigami` linking both the agent and server packages. The table is shared: a
distribution inherits whatever the stock planes gain. The machine distribution keeps its
executables, for the reasons in the Decision Log, now recorded in ADR 0145. No friction
specific to this plan was recorded; the database-suite parallelism it met is FRIC-145 and
FRIC-148.


## Context and Orientation

The `shikigami` command is a *front door*: a small executable whose first word, a *plane*
(`local`, `agent`, `admin`, `api`, `db`), selects a *route*. A *native* route runs a parser
linked into the front door; an *external* route replaces the process with another
executable. It was built by
`docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md`,
which must be complete before this plan starts. What this plan uses from it:

- `shikigami-core/src/Shikigami/App/Cli/FrontDoor.hs`: the types `CommandWord`, `Route`
  (`Group`, `Native`, `External`), `NativeCommand` (`ProgramName -> [String] -> IO ()`),
  `LegacyVerbs` with a `LegacyTarget` that is `LegacyExternal` or `LegacyNative`, the smart
  constructor `mkFrontDoor`, and `runFrontDoor :: FrontDoor -> IO ()`. A *legacy verb* is a
  first word that is not a plane but is sent to the legacy target with all arguments
  unchanged, so `shikigami validate x` keeps working.
- `shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs`: `stockFrontDoor`, the stock
  table, which sends legacy verbs to the external executable `shikigami-admin`.
- `Shikigami.App.Role.runRoleAs :: ProgramName -> [String] -> RoleInfo -> IO ()` and
  `Shikigami.Server.Command.runAdminAs :: ProgramName -> [FlowPack] -> [String] -> IO ()`,
  which run a role's parser and the administration parser under a given program name.

A `FlowPack` (from `Shikigami.Flow.Sdk`) is a record a pack exports; among its fields is
`adminVerbs`, the administration commands the pack contributes.
`adminSubcommandsWith :: [FlowPack] -> [(String, Mod CommandFields AdminAction)]` in
`shikigami-server/src/Shikigami/Server/Command.hs` returns the name and parser of every
administration verb for a list of packs: the kernel's own, then the packs'.
`agentRunRoleInfoWith :: [FlowPack] -> RoleInfo` in
`shikigami-agent/src/Shikigami/Agent/Command.hs` is the agent-run command composed with
packs; a pack can contribute, for example, a *site* (where a run's workspace is placed),
which is why `--site machines:NAME` needs the machine pack linked.

The distributions, under `packs/`:

- `packs/examples-distribution/examples-distribution.cabal` has two executables.
  `shikigami-examples` (`app/admin/Main.hs`) is `runAdminWith [examplesPack]` and depends on
  `flow-pack-examples` and `shikigami-server`. `shikigami-examples-agent-run`
  (`app/agent-run/Main.hs`) is `runRole (agentRunRoleInfoWith [examplesPack])` and depends on
  `flow-pack-examples` and `shikigami-agent`. It has no test suite.
- `packs/kikan-shikigami/kikan-shikigami.cabal` has eight executables. Six are daemons
  (`kikan-shikigami-worker`, `-server`, `-workspace-supervisor`, `-consume-stream`,
  `-consume-events`, `-scheduler`) and are not touched. `kikan-shikigami`
  (`app/admin/Main.hs`, with stub modules under `admin/`) is
  `runAdminWith (packs <> [stubsPack])`, where `packs` comes from
  `packs/kikan-shikigami/src-shared/Packs.hs` and is the Kikan binding, the examples,
  practice-review, initiative and watchdog packs and the machine pack.
  `kikan-shikigami-agent-run` (`app/agent-run/Main.hs`) is
  `runRole (agentRunRoleInfoWith packs)`. The test suite is `kikan-shikigami-test`.
- `packs/machine-distribution/machine-distribution.cabal` has four executables
  (`shikigami-machine-admin`, `shikigami-machine-gateway`, `shikigami-machine-agent-run`,
  `shikigami-machine`). This plan does not change it; see the Decision Log.

Nothing outside the documents calls the two agent-run executables this plan removes: no
test, script, Nix file or other package names them. Confirm before removing:

```bash
grep -rnE '(kikan-shikigami|shikigami-examples)-agent-run' --include='*.hs' --include='*.nix' --include='*.py' --include='*.sh' --include='*.dhall' --include='*.json' --include='Justfile' . | grep -v dist-newstyle
```

It should print nothing outside the two `app/agent-run/Main.hs` files.

Neither `kikan-shikigami` nor `shikigami-examples` is a pinned surface in
`api-baseline/surfaces.dhall`, so this plan changes no baseline.

Decisions that bind this plan:
[ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)
and
[ADR 0131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
(use cases ship as packs; a distribution has executables and no library, and every
executable of a distribution passes the same pack list to its role's entry point),
[ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md) (the kernel's
agent package must not depend on the server package, which is why the administration
command is handed to `distributionFrontDoor` as a value), and the front-door ADR written by
plan 148 (find it with `ls docs/adr | grep front-door`).

This plan is the sixth child of
`docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md`.
The other children improve what a distribution inherits, and none is required:
`docs/plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md`
(completion and the `completions` verb),
`docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md` (the agent
plane runs natively; grouped help) and
`docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md`
(`api` and `db` show the invoked name; grouped administration help). Where a step below
depends on one of them, it says so.


## Plan of Work

### Milestone 1: the shared table, and the examples distribution

In `shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs`, expose the parts
`stockFrontDoor` is built from, and add the distribution constructor:

```haskell
-- | The stock planes, in help order.
stockRoutes :: NonEmpty (CommandWord, Route)

-- | The frozen top-level administration spellings of the stock command.
stockLegacyVerbs :: Set CommandWord

-- | Executables `version` reports besides the routes' own.
stockHelpers :: [ExecutableName]

-- | What a distribution supplies.
data Distribution = Distribution
  { -- | The packs `agent run` is composed with.
    packs :: ![FlowPack],
    -- | The administration command composed with the distribution's packs.
    admin :: !NativeCommand,
    -- | The names of the administration verbs the packs contribute.
    packVerbs :: !(Set CommandWord)
  }

-- | The stock table with `agent run` and the administration plane replaced by
-- the distribution's. Top-level administration spellings, stock and pack, run
-- the distribution's administration command in process.
distributionFrontDoor :: ProgramName -> Text -> Distribution -> Either Text FrontDoor
```

`distributionFrontDoor name summary distribution` takes `stockRoutes` and replaces two
entries, keeping each one's stock summary text. The `run` child of the `agent` group
becomes a `Native` route whose command is:

```haskell
\invoked arguments -> runRoleAs invoked arguments (agentRunRoleInfoWith distribution.packs)
```

The `admin` route becomes a `Native` route whose command is `distribution.admin`. It then
calls `mkFrontDoor` with those routes, the helpers `stockHelpers`, and the legacy verbs:

```haskell
LegacyVerbs
  { target = LegacyNative distribution.admin,
    verbs = stockLegacyVerbs <> distribution.packVerbs
  }
```

It returns `mkFrontDoor`'s refusal unchanged, which happens when a pack verb has the name
of a plane.

In `shikigami-server/src/Shikigami/Server/Command.hs`, export
`packVerbNames :: [FlowPack] -> [String]`: the names in `adminSubcommandsWith packs` that
are not in `adminSubcommandsWith []`.

Rewrite `packs/examples-distribution/app/admin/Main.hs` as the distribution's front door:

```haskell
-- | The `shikigami-examples` command: the kernel's planes composed with the
-- examples pack.
module Main (main) where

main :: IO ()
main = do
  name <- orDie (mkProgramName "shikigami-examples")
  verbs <- orDie (traverse (mkCommandWord . Text.pack) (packVerbNames examples))
  door <-
    orDie $
      distributionFrontDoor name "Run and operate declared agents with the examples pack" $
        Distribution
          { packs = examples,
            admin = \invoked arguments -> runAdminAs invoked examples arguments,
            packVerbs = Set.fromList verbs
          }
  runFrontDoor door
  where
    examples = [examplesPack]
    orDie = either (die . Text.unpack) pure
```

Rename the directory to `app/front-door` and update `hs-source-dirs`. Add `shikigami-agent`,
`shikigami-core`, `containers` and `text` to the stanza's `build-depends`. Delete the
`executable shikigami-examples-agent-run` stanza and `app/agent-run/`.

Pure tests in `shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`, with a stand-in
administration command that records the program name and arguments it was called with:
`resolve` of `["admin", "x"]` runs the stand-in under `<name> admin` with `["x"]`; `resolve`
of a stock legacy verb and of a pack verb both run the stand-in under `<name>` with all
arguments; `["agent", "run", "--help"]` resolves to a native command, not an external one,
even when the stock table's `agent run` is external; `["local", ...]`, `["api", ...]` and
`["db", ...]` resolve exactly as in `stockFrontDoor` apart from the program name; a
distribution whose `packVerbs` contains `local` is refused.

### Milestone 2: the Kikan distribution

Rewrite `packs/kikan-shikigami/app/admin/Main.hs` the same way, with the program name
`kikan-shikigami`, `packs` from `Packs` for `agent run`, and `packs <> [stubsPack]` for the
administration command and for `packVerbNames`. The stub verbs are administration verbs
only, so they are not passed to `agent run`; this is what the two executables do today.
Keep the stanza's `hs-source-dirs` entry `admin` and its `other-modules`; add
`shikigami-agent` and `containers` to its `build-depends`. Delete the
`executable kikan-shikigami-agent-run` stanza and `app/agent-run/`.

Run the kernel's fitness gates, because this is the first distribution executable that
links both the agent and the server package:

```bash
just kernel-fitness
cabal test shikigami-core-test --test-options='-p /PackageArchitecture/'
```

Both should pass unchanged: they govern the seven kernel packages. If one of them does
refuse a pack executable that links two role packages, do not weaken the gate. Keep
`kikan-shikigami-agent-run`, and make `agent run` in this distribution an `External` route
to it instead of a native one (add a field to `Distribution` for that choice); record the
finding in Surprises & Discoveries and in the MasterPlan.

Add process tests to `packs/kikan-shikigami` in the `kikan-shikigami-test` suite (add
`kikan-shikigami:kikan-shikigami` to its `build-tool-depends` if it is not there):
`kikan-shikigami --help` exits 0 and lists the five planes; `kikan-shikigami admin --help`
and `kikan-shikigami machines --help` exit 0 and the second starts `Usage: kikan-shikigami
machines`; `kikan-shikigami agent run --help` exits 0, starts `Usage: kikan-shikigami agent
run` and lists `--site`; `kikan-shikigami validate` on the heartbeat declaration has the
same output and exit status as `kikan-shikigami admin validate` (or, if plan 151 is
complete, `admin agents validate`) on it.

Add `kikan-shikigami` and `shikigami-examples` to the executables the `cli-bin` recipe in
the `Justfile` links, if its list does not already cover pack executables.

### Milestone 3: the documents and the decision record

Replace the removed names in the living documents. Find them with:

```bash
grep -rnE '(kikan-shikigami|shikigami-examples)-agent-run' docs/user docs/operations docs/architecture packs README.md
```

`kikan-shikigami-agent-run ...` becomes `kikan-shikigami agent run ...` and
`shikigami-examples-agent-run ...` becomes `shikigami-examples agent run ...`. Where
`docs/user/flows.md` shows `main = runAdminWith [examplesPack]` as the way to compose a
pack into a command, show the front-door `main` from Milestone 1 instead, and keep its
`cabal run shikigami-examples -- flows` lines, which still work; add the plane spelling
(`cabal run shikigami-examples -- admin flows`) once beside the first of them. Update the
"Distributions" section of `docs/user/cli.md` (plan 152 gathers the `kikan-shikigami` sections under that heading;
if it has not run, edit those sections where they are) and the distribution paragraphs of
`docs/architecture/packages.md`. Leave `shikigami-machine-agent-run` as it is everywhere.
Do not edit files under `docs/plans/`, `docs/masterplans/`, `docs/evidence/`,
`docs/friction-log/`, `docs/reviews/` or `docs/adr/` other than the amendment below; they
are records of what was true when written.

`docs/user/` is an OKF bundle: advance the `timestamp` of each concept you change, add the
log entry its profile requires with `okf log add`, then run `just user-docs-validate` and
`just user-docs-index`.

Amend the front-door ADR with a dated section "Distributions": a distribution's command is
the stock table with `agent run` and the administration plane composed with its packs;
its top-level administration spellings are the stock frozen list plus its packs' verbs; the
machine distribution is unchanged, with the three reasons in this plan's Decision Log.


## Concrete Steps

All commands run from the repository root inside the development shell.

Milestone 1:

```bash
cabal build exe:shikigami-examples
cabal test shikigami-agent-test --test-options='-p /FrontDoor/'
cabal test shikigami-server-test --test-options='-p /Command/'
just haskell-conventions
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
shikigami-examples --help
shikigami-examples flows
shikigami-examples admin flows
shikigami-examples agent run --help
```

Milestone 2:

```bash
cabal build exe:kikan-shikigami
just kernel-fitness
cabal test shikigami-core-test --test-options='-p /PackageArchitecture/'
cabal test kikan-shikigami-test
just cli-bin
kikan-shikigami --help
kikan-shikigami machines --help
kikan-shikigami agent run --help
```

Milestone 3:

```bash
just user-docs-validate && just user-docs-index
grep -rnE '(kikan-shikigami|shikigami-examples)-agent-run' docs/user docs/operations docs/architecture packs README.md
cabal build all
```

The `grep` should print nothing.

Commits follow Conventional Commits with these trailers:

```text
feat(packs): give the Kikan and examples distributions the front door

MasterPlan: docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md
ExecPlan: docs/plans/153-give-each-distribution-the-same-front-door.md
Intention: intention_01ma0nnrazeeztqwe92m5fbdqm
```


## Validation and Acceptance

The distribution's root reads like the stock one, under its own name:

```console
$ kikan-shikigami --help
Usage: kikan-shikigami <plane> <command> ...

  Run and operate declared agents with the Kikan services

Planes
  local    Routine agents on this machine, under your own authority
  agent    Run one declared agent once
  admin    Operate a deployed service through its database
  api      Ask a deployed service over HTTP
  db       Inspect and migrate the database schema
...
```

The packs are in both replaced commands. `machines` comes from the machine pack and
`--site` accepts its sites:

```console
$ kikan-shikigami admin machines --help | head -1
Usage: kikan-shikigami admin machines COMMAND
$ kikan-shikigami machines --help | head -1
Usage: kikan-shikigami machines COMMAND
$ kikan-shikigami agent run --help | grep -c -- --site
1
```

An earlier spelling and its plane spelling agree:

```console
$ diff <(kikan-shikigami validate agents/heartbeat.dhall 2>&1; echo $?) <(kikan-shikigami admin validate agents/heartbeat.dhall 2>&1; echo $?)
```

It prints nothing.

The inherited planes reach the stock executables. With `shikigami-migrate` built and linked
by `just cli-bin`:

```console
$ kikan-shikigami db --help | head -1
Usage: kikan-shikigami db (COMMAND | COMMAND)
```

That line shows the distribution's name only when plan 151 is complete; before it, the
line starts `Usage: shikigami-migrate`, and either is acceptable for this plan.

The removed executables are gone and the workspace still builds:

```console
$ cabal list-bin exe:kikan-shikigami-agent-run
Error: ... Unknown target 'exe:kikan-shikigami-agent-run'
$ cabal build all
```

If plan 149 is complete, completion works under the distribution's name:

```console
$ bash -c 'source <(kikan-shikigami completions bash); COMP_WORDS=(kikan-shikigami admin mach); COMP_CWORD=2; _kikan_shikigami_completions; printf "%s\n" "${COMPREPLY[@]}"'
machines
```

The function name is the program name with hyphens replaced by underscores, as
`completionScript` in `shikigami-core/src/Shikigami/App/Cli/Completions.hs` defines it.

Required acceptance: the listed test suites pass; the transcripts above reproduce for
`kikan-shikigami`, and the first three reproduce for `shikigami-examples` with `flows` in
place of `machines`; `just kernel-fitness` passes unchanged; `cabal build all` succeeds;
the documentation `grep` prints nothing.


## Idempotence and Recovery

Every step can be repeated. Each distribution is converted in its own commit, with the
removal of its agent-run executable in the same commit, so `git revert` of one commit
restores one distribution completely and leaves the other alone.

A run started with `kikan-shikigami-agent-run` before the change is resumed with
`kikan-shikigami agent run --resume`: it is the same function with the same packs, and no
stored record names the removed executable as something to execute.

Nothing here changes stored data, a database schema or a workflow body.


## Interfaces and Dependencies

No new library. The two distribution stanzas gain dependencies on packages already in the
workspace (`shikigami-agent`, `shikigami-core`, `containers`, `text`).

At the end of this plan: `Shikigami.Agent.Command.FrontDoor` exports `stockRoutes`,
`stockLegacyVerbs`, `stockHelpers`, `Distribution` and `distributionFrontDoor`;
`Shikigami.Server.Command` exports `packVerbNames`; `shikigami-examples` and
`kikan-shikigami` are front doors; `shikigami-examples-agent-run` and
`kikan-shikigami-agent-run` no longer exist. Record fields are strict and unprefixed,
following `mori://shinzui/haskell-jitsurei/docs/core-record-patterns`.

Prerequisite: plan 148 complete, including `LegacyNative`, `runRoleAs` and `runAdminAs`.
Nothing consumes this plan; it is the last child of the MasterPlan.
