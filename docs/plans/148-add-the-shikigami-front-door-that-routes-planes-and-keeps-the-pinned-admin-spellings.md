---
id: 148
slug: add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings
title: "Add the shikigami front door that routes planes and keeps the pinned admin spellings"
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
      at: 2026-12-20T05:48:39Z
      mode: "implement"
      note: "Implementing milestones"
---

# Add the shikigami front door that routes planes and keeps the pinned admin spellings

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Today a person who wants to run a routine agent types `shikigami-local run`, one who wants to
inspect a deployed service types `shikigami runs show`, one who wants to ask that service
over HTTP types `shikigami-client runs list`, and one who wants to migrate the database types
`shikigami-migrate up`. Four names, and the shortest one belongs to the tool most people need
least.

After this plan there is one command, `shikigami`, called the *front door*. Its first word
is a *plane*, which says where the answer comes from and under whose authority:

```text
shikigami local run nightly-triage        routine agents on this machine
shikigami agent run --agent heartbeat     one declared agent, once
shikigami admin runs show heartbeat ID    a deployed service, through its database
shikigami api runs list heartbeat         a deployed service, over HTTP
shikigami db status                       the database schema
```

`shikigami --help` lists those five planes. Every command that worked before still works:
`shikigami-local`, `shikigami-client` and `shikigami-migrate` are untouched, and the
administration commands people typed as `shikigami validate`, `shikigami runs show` and so
on keep working with the same output, because they are a pinned public surface. A new
`shikigami version` prints the front door's build and the build of every part it can reach,
so a mixed install is visible.

This plan changes how commands are reached. It does not change what any command does.


## Progress

- [x] M1. The API baseline tool reads commands under a group heading, proven by
      `cabal test api-baseline-test` with a new case for a grouped help text. Done
      2026-12-19: three new cases pass, every one of the 53 goldens yields the same
      command set as the old rule, and `just api-baseline` is clean.
- [x] M2. `Shikigami.App.Cli` exists in `shikigami-core`; every executable that calls
      `runRole`, and the administration command, renders help under the name in
      `SHIKIGAMI_INVOKED_AS`; the administration executable is built as `shikigami-admin`.
      Done 2026-12-19: seven `CliSpec` cases pass; with the variable set to
      `shikigami admin`, `shikigami-admin runs --help` prints
      `Usage: shikigami admin runs COMMAND`, an invalid value falls back to the
      process name, and `SHIKIGAMI_INVOKED_AS=shikigami shikigami-admin validate --help` is
      byte-identical to `api-baseline/goldens/cli/shikigami.validate.txt`; 49 server
      command-line cases still pass.
- [x] M3. `Shikigami.App.Cli.FrontDoor` resolves an argument list to a resolution purely,
      with tests covering every rule in the routing order. Done 2026-12-19: 20
      `FrontDoorSpec` cases pass; `just haskell-conventions` and `just kernel-fitness`
      pass.
- [x] M4. The `shikigami` executable is the front door: the five planes, `version` and the
      legacy spellings work from a Cabal build, proven by process tests and the transcripts
      in Validation and Acceptance. Done 2026-12-19: 11 `FrontDoorSpec` process cases and
      the whole `shikigami-agent-test` suite (63) pass, the architecture test passes, and
      every transcript in Validation and Acceptance behaves as written;
      `tests/cli/contracts.py`, which now puts `build/cli-bin` on its `PATH`, stops at the
      same `watchdog` check (line 50) as before the plan.
- [x] M5. `just api-baseline` is clean after a reviewed re-pin under a new ADR, the Nix
      runtime builds with the renamed executable, and `docs/user/cli.md` describes the
      front door. Done 2026-12-19: ADR 0145; the `cli-shikigami` re-pin changed exactly
      `shikigami.txt` and added `shikigami.admin.txt`, and `core-exposed-modules` gained the
      two new modules; all 24 surfaces are clean. `nix build .#shikigami` succeeded from a
      cold dependency graph: through the installed link, `shikigami --help` lists the
      planes, `shikigami admin runs --help` starts `Usage: shikigami admin runs`,
      `shikigami validate --help` equals the pinned golden, and `shikigami version` finds
      every part in the runtime with one revision and exits 0. The cohort export changed
      only the two component arrays.


## Surprises & Discoveries

- `shikigami version` reports a mixed revision in an ordinary Cabal tree. The Git
  revision is compiled in by Template Haskell, so an executable Cabal did not need to
  rebuild keeps the revision of its last build: on 2026-12-19 `shikigami-migrate` showed
  `bf38647` beside `0b609bc` for every other part, and the command exited 1. That is the
  behavior the plan asked for; a Nix build has one revision throughout.
- The plan's step to give the Nix `shikigami` the `SHIKIGAMI_SCHEMA` default of
  `shikigami-local` was stale: plan 147 removed that variable (every binary answers schema
  imports from its embedded copy, [ADR 0144](../adr/0144-shikigami-schema-is-published-and-every-binary-answers-its-imports-from-the-embedded-copy.md)),
  so the front door is copied without a wrapper.
- `cabal run shikigami -- VERB` in the README, the user guides and
  `docs/operations/operator-cli.md`, and `list-bin exe:shikigami` in `tests/hurl/run.sh` and
  `tests/objective-trackers/run.sh`, would now run the front door, which a bare Cabal tree
  cannot route without `build/cli-bin` on `PATH`. They name `shikigami-admin` now; plan 152
  still owns the sweep to the canonical spellings.
- `tests/cli/contracts.py` ran every binary from `dist-newstyle` with a cleaned
  environment, so the front door could not find `shikigami-admin` and the script stopped
  at its first `shikigami` check with exit 127. It now prepends `build/cli-bin` to the
  `PATH` it passes.


## Decision Log

- Decision: The front door executable lives in the `shikigami-agent` package and the routing
  library lives in `shikigami-core`.
  Rationale: the executable must be installable without the server stack, and
  `shikigami-agent` is the light package. The library goes in core, beside
  `Shikigami.App.Role`, because the pack distributions build their own front doors from it
  and core is the one package they all link.
  Date: 2026-12-16

- Decision: In this plan the local plane is a native route and every other plane, including
  `agent`, is an external route to an executable that already exists.
  Rationale: `shikigami local` is the daily command and one `RoleInfo`, so running it in
  process is a few lines and needs no sibling lookup in a development tree. The agent plane
  has three commands with three configuration roles; pointing it at the three existing
  executables is free here, and
  `docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md` makes it
  native.
  Date: 2026-12-16

- Decision: A legacy spelling is recognised from a frozen list of verbs, and an argument
  list that begins with an option the front door does not own is treated as legacy.
  Rationale: the pinned surface includes options before the verb
  (`shikigami --config f.yaml runs show ...`) and diagnostics with no verb
  (`shikigami --check-config`). A frozen list means a mistyped plane is refused by the front
  door with a suggestion.
  Date: 2026-12-16

- Decision: The front door replaces its process with the plane binary (`execv`) instead of
  starting a child.
  Rationale: no parent lingers, signals and the terminal belong to the plane directly, and
  the exit status is the plane's own. `unix` is a GHC boot package, so this adds no entry to
  the dependency cohort.
  Date: 2026-12-16


- Decision: A word in a help section counts as a command only when it starts with a
  lower-case letter, not merely when it does not start with `-`.
  Rationale: optparse lists positional arguments (`RUN-ID`, `TOKEN`, `WORKFLOW_ID`) under
  "Available options:" with the same two-space indent as commands. The rule as first written
  read four goldens as offering those metavariables as commands, so renaming one would later
  have been reported as a removed command. Commands are `[a-z][a-z0-9-]*` everywhere.
  Date: 2026-12-19

- Decision: `runFrontDoor` and the `version` probes live in a third module,
  `Shikigami.App.Cli.FrontDoor.Run`, in the public sublibrary `shikigami-core:local-host`;
  the types, `mkFrontDoor`, `resolve`, `renderHelp` and `renderRefusal` stay in
  `Shikigami.App.Cli.FrontDoor` in the main library.
  Rationale: `shikigami version` starts sibling processes, and
  [ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)
  keeps the `process` library out of the core's domain library (the architecture test
  treats it as a provider adapter). `shikigami-agent` and the distributions already
  depend on `local-host`. Plan 149 extends the pure module; plan 153 imports
  `runFrontDoor` from the `Run` module.
  Date: 2026-12-19

- Decision: `Shikigami.App.Cli` also exports `shikigamiProgramName`,
  `binaryProgramName`, `extendProgramName`, `programNameString`, `executableNameText`,
  `executableNameString`, and `Locator`, `currentLocator` and `locateExecutableWith`;
  `Shikigami.App.Cli.FrontDoor` also exports read accessors for the table and
  `externalParts`. `Shikigami.Server.Command` exports `reservedVerbs`.
  Rationale: literal fallbacks need a total constructor, the lookup rule needs a seam a
  test can supply a directory tree through, and the runner and plan 149 need to walk
  the table without its constructor.
  Date: 2026-12-19

## Outcomes & Retrospective

Completed 2026-12-19 in six commits. `shikigami` is a light front door in `shikigami-agent`:
`local` runs in process, every other plane replaces the process with its owning executable
under `SHIKIGAMI_INVOKED_AS`, the 27 pinned administration spellings keep their bytes, and
`shikigami version` reports the install. The design is recorded in
[ADR 0145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md).

What differed from the plan: `runFrontDoor` lives in `shikigami-core:local-host` rather than
beside the pure router (ADR 0125); the help-section rule counts only lower-case words so
argument names are not commands; a stale `SHIKIGAMI_SCHEMA` step was dropped; scripts and
documents that ran the administration command through Cabal were repointed at
`shikigami-admin` now, because the front door cannot route them in a bare Cabal tree; and
`core-exposed-modules` needed an additive re-pin the plan did not mention. A development tree
needs `just cli-bin` to route external planes, which is the cost of keeping every link closure
as it was.

Friction: FRIC-152 (the cohort exporter's default Cabal index path) — resolved; the exporter
now finds the XDG cache index.

For later plans: plan 149 edits `Shikigami.App.Cli.FrontDoor.Run` for the completion
dispatch and takes over the root completion options, which today reach `shikigami-admin`
through the legacy rule; plan 153 imports `runFrontDoor` from that module.


## Context and Orientation

Shikigami is a Haskell workspace of seven Cabal packages. A Cabal `executable` stanza
produces one installed program. The ones relevant here:

- `shikigami-server/shikigami-server.cabal` has `executable shikigami`, whose
  `shikigami-server/app/admin/Main.hs` calls `runAdmin` from
  `shikigami-server/src/Shikigami/Server/Command.hs`. This is the *administration command*:
  it opens the service's PostgreSQL database directly. Its parser is `adminInfoWith`, run
  with `customExecParser adminPrefs`. The same stanza's test suite names it in
  `build-tool-depends: shikigami-server:shikigami`.
- `shikigami-agent/shikigami-agent.cabal` has `shikigami-local`, `shikigami-agent-run`,
  `shikigami-run-behavior` and `shikigami-agent-launch`. Each `Main.hs` is a few lines over
  `shikigami-agent/src/Shikigami/Agent/Command.hs`, which exports one `RoleInfo` per
  executable: `localRoleInfo`, `agentRunRoleInfo`, `runBehaviorRoleInfo`.
- `shikigami-client/app/Main.hs` (`shikigami-client`) calls a running server over HTTP.
- `shikigami-migrations/app/Main.hs` (`shikigami-migrate`) manages the schema.

`shikigami-core/src/Shikigami/App/Role.hs` defines `RoleInfo` (a binary name, a
configuration role and an optparse-applicative `ParserInfo`) and `runRole`, which every
role-shaped `main` calls: it parses with `execParser`, resolves configuration, then acts.
optparse-applicative is the command-line parsing library; version 0.19.0.0 is pinned in
`cabal.project`. Its `execParser` takes the program name shown in usage lines from the
process's own name. To show a different name one calls `execParserPure`, then
`renderFailure failure name` for an error or help request and `execCompletion completion
name` for a completion request; that is what this plan wraps.

`shikigami-core/local-host/Shikigami/Trust/LocalOperator/Host.hs` finds two helper
executables by looking in an environment variable, then beside the running executable, then
on `PATH`: `codingAgentLauncher` (`SHIKIGAMI_AGENT_LAUNCH`, `shikigami-agent-launch`) and
`gateExecutable` (`SHIKIGAMI_LOCAL`, `shikigami-local`).

Three checks constrain the work.

The *architecture test*, `shikigami-core/test/Shikigami/PackageArchitectureSpec.hs`, fails
if an executable in one of the seven packages depends on a sibling package other than its
own. The case is named "every executable links only its own package's library". This is why
the front door cannot link the administration command and must execute it.

The *module budget*, `tools/style/module-ownership.json`, lists every module whose job is
wiring instead of domain behavior under `compositionModules`. `just haskell-conventions`
fails on an unlisted one. [ADR 0075](../adr/0075-service-composition-has-a-closed-reviewed-module-budget.md)
is the decision behind it.

The *API baseline*, described in `docs/architecture/api-baseline.md`, pins public surfaces.
`api-baseline/surfaces.dhall` has an entry `cli-shikigami`, stability `Stable`, that runs
`shikigami <verb> --help` for nineteen verb paths (the root, and eighteen verbs such as
`validate`, `runs show` and `directory check`) and compares each with a file under
`api-baseline/goldens/cli/`, for example `shikigami.validate.txt`. The tool is
`tools/api-baseline/`; `tools/api-baseline/src/ApiBaseline/Run.hs` finds each executable with
`cabal list-bin` and `tools/api-baseline/src/ApiBaseline/Check/CliHelp.hs` compares texts. Its
function `helpVocabulary` extracts option names and the command names listed under a line
starting "Available commands". If a pinned name is missing from the current text the finding
is *breaking*. For a stable surface a breaking change needs a new ADR, a compatibility path
and a re-pin in the same commit
([ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
`just api-baseline` runs every check and `just api-baseline-pin <name>` rewrites one
surface's pinned files.

Other decisions that bind this plan:
[ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md) (the light
package and the executable rule),
[ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md) (the Keiro operator verbs
`wf`, `timer`, `outbox`, `inbox`, `pgmq`, `projection`, `shard`, `snapshot`, `stream`,
`replay-audit`, `rebuild` and `aggregate` are mounted whole in the administration command),
[ADR 0032](../adr/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md)
(`shikigami-migrate` stays a separate executable) and
[ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) (usage
errors exit 2, output is explicit and stable).

This plan is the first child of
`docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md`
and has no prerequisite. Five later plans consume what it defines; the Interfaces and
Dependencies section lists exactly what they rely on.

Terms. A *plane* is the first word after `shikigami`: `local`, `agent`, `admin`, `api` or
`db`. A *route* is one entry of the front door's table; a *native* route runs a parser
linked into the front door, an *external* route executes another program. A *legacy
spelling* is an administration command typed without `admin`, such as `shikigami validate`.


## Plan of Work

### Milestone 1: the baseline tool reads grouped command sections

Later plans give help texts headings such as "Routine agents" in place of "Available
commands", and this plan's own root help uses "Planes". `helpVocabulary` finds commands only
under a line that starts with "Available commands", so a grouped text would look as if every
command had been removed.

In `tools/api-baseline/src/ApiBaseline/Check/CliHelp.hs`, change the `commands` part of
`helpVocabulary` to this rule: a *section* starts at a non-empty line with no leading space
that does not start with "Usage:", and runs to the next blank line; inside a section, a line
indented by exactly two spaces whose first word does not start with `-` contributes that
word as a command. Option extraction is unchanged. The program description line of an
optparse help text is indented two spaces but follows a blank line with no heading, so it is
not in a section and contributes nothing.

Add cases to the tool's own test suite (`tools/api-baseline/test/`, run with
`cabal test api-baseline-test`): a text with "Available commands:" yields the same set as
before; a text with two group headings yields the union of both groups; an option section
("Configuration" followed by `--config PATH`) yields no command; the description line yields
no command. Then run `just api-baseline` and confirm all surfaces are still `clean`, which
shows the new rule reads today's goldens identically.

### Milestone 2: one place that knows the invoked name

Create `shikigami-core/src/Shikigami/App/Cli.hs` with the exports listed under Interfaces
and Dependencies. Add the module to `exposed-modules` of the main library in
`shikigami-core/shikigami-core.cabal` and to `compositionModules` in
`tools/style/module-ownership.json`.

`resolveProgramName fallback` reads `SHIKIGAMI_INVOKED_AS`. If it is set and
`mkProgramName` accepts it, that is the name. Otherwise the name is the process's own, from
`System.Environment.getProgName`, when `mkProgramName` accepts that; this is what
`execParser` shows today, and it matters because the pack distributions run the same
`RoleInfo` values under their own executable names (`kikan-shikigami-agent-run` must keep
saying so). Only if neither is usable is it `fallback`. In every case the function then
removes the variable from the process environment with `System.Environment.unsetEnv`, so a
program this one starts does not inherit it.

`execParserAs name prefs info arguments` is `handleParseResult` with the name supplied:

```haskell
execParserAs :: ProgramName -> ParserPrefs -> ParserInfo a -> [String] -> IO a
execParserAs name prefs info arguments =
  case execParserPure prefs info arguments of
    Success value -> pure value
    Failure failure -> do
      let (message, exit) = renderFailure failure (programNameString name)
      case exit of
        ExitSuccess -> putStrLn message
        _ -> hPutStrLn stderr message
      exitWith exit
    CompletionInvoked completion -> do
      execCompletion completion (programNameString name) >>= putStr
      exitSuccess
```

`helpPrefs` takes the preference modifiers a caller wants and returns `ParserPrefs`. In this
plan it is `pure . prefs`; it exists so that plan 150 can add the terminal width in one
place.

Change `runRole` in `shikigami-core/src/Shikigami/App/Role.hs` to resolve the name with the
role's `binaryName` as the fallback, read the arguments, and call `execParserAs`. Add
`runRoleAs :: ProgramName -> [String] -> RoleInfo -> IO ()` for a caller that already has
both, and express `runRole` through it. Behavior with the variable unset must be identical
to today.

In `shikigami-server/src/Shikigami/Server/Command.hs`, add
`runAdminAs :: ProgramName -> [FlowPack] -> [String] -> IO ()` holding the body of
`runAdminWith` with `customExecParser adminPrefs` replaced by `execParserAs name` over
`helpPrefs` with the same `subparserInline` modifier, and with the two hard-coded
`"shikigami: ..."` messages using the name. `runAdminWith packs` becomes: resolve the name
with the default `shikigami-admin`, read the arguments, call `runAdminAs`. Change the
`--version` label inside `adminInfoWith` to `shikigami-admin`.

Rename the stanza in `shikigami-server/shikigami-server.cabal` from `executable shikigami`
to `executable shikigami-admin` and the test suite's `build-tool-depends` to
`shikigami-server:shikigami-admin`. Update the process invocations in
`shikigami-server/test/` that name `shikigami`. Between this rename and Milestone 4 the
workspace has no executable called `shikigami`. That is acceptable for the two milestones in
between because only the baseline check and the Nix build name it, and Milestone 5
re-establishes both; do not run `just api-baseline` or a Nix build in that window and
expect them to pass.

Move the two lookups in `shikigami-core/local-host/Shikigami/Trust/LocalOperator/Host.hs`
onto `locateExecutable`, passing their existing variables (`SHIKIGAMI_AGENT_LAUNCH`,
`SHIKIGAMI_LOCAL`). Their observable behavior gains the two `libexec` steps and is otherwise
the same; when nothing is found they keep returning the bare name, as now, so the preflight
checks in `shikigami-agent/src/Shikigami/Agent/Preflight.hs` report the missing helper.

Tests, in a new `shikigami-core/test/Shikigami/App/CliSpec.hs` added to the
`shikigami-core-test` suite: `mkProgramName` accepts `shikigami admin` and refuses an empty
string, a control character, five words and sixty-five characters; `execParserAs` renders
"Usage: shikigami admin" for a failing parse (use `execParserPure` and `renderFailure`
directly for the pure assertion); `locateExecutable` finds a file in each of the five
places in order, using a temporary directory tree, and reports every path it searched when
it finds nothing.

### Milestone 3: the pure router

Create `shikigami-core/src/Shikigami/App/Cli/FrontDoor.hs` (also added to the Cabal file
and the module budget) with the types under Interfaces and Dependencies and the function
`resolve :: FrontDoor -> [String] -> Resolution`. It applies these rules to the arguments
after the program name, in order, and the first that matches decides:

1. No arguments: `Refuse NoCommand`.
2. `--help` or `-h` first: `ShowHelp []`. `--version` first: `ShowVersion`.
3. The first argument is a plane word: follow the route. At a `Group`, the next argument
   selects the child; no next argument, `--help` or `-h` gives `ShowHelp` for that group;
   an unknown child gives `Refuse (UnknownCommand ...)`. At a `Native` or `External` leaf,
   the result is `RunNative` or `RunExternal` with the program name extended by the words
   consumed (`shikigami admin`) and the remaining arguments unchanged.
4. The first argument is `version`: `ReportVersions`, in JSON when `--json` follows.
5. The first argument is in the legacy verb set: run the legacy target, with the program
   name unchanged (`shikigami`) and all arguments unchanged. In the stock table the target
   is the external executable `shikigami-admin`, so the result is `RunExternal`; a table
   whose target is a native command gives `RunNative`.
6. The first argument starts with `-`: the same legacy target, all arguments unchanged.
7. Otherwise `Refuse (UnknownCommand ...)`, carrying the known words within edit distance
   two of what was typed.

`renderHelp :: FrontDoor -> [CommandWord] -> Text` produces the root or a group's help in
the layout shown under Validation, and `renderRefusal` the error text. Both are pure.

Tests, in `shikigami-core/test/Shikigami/App/Cli/FrontDoorSpec.hs`, build a small table with
a group, a native leaf, an external leaf and a legacy set, and assert one case per rule,
plus: arguments after a leaf are passed through byte for byte, including `--help`, `--`
and an empty string; a legacy verb followed by anything resolves with all arguments intact;
`--config x validate` resolves as legacy; a word one edit away from `local` is refused with
`local` suggested; a word equal to both a plane and a legacy verb cannot be constructed
(`mkFrontDoor` refuses the overlap).

### Milestone 4: the executable

Add `runFrontDoor :: FrontDoor -> IO ()` to the same module. It reads the arguments, calls
`resolve`, and acts: help and version to standard output with exit 0; a refusal to standard
error with exit 2; `RunNative` by calling the command; `RunExternal` by locating the
executable, setting `SHIKIGAMI_INVOKED_AS` to the program name, and calling
`System.Posix.Process.executeFile path False arguments Nothing`. When the executable is not
found it prints one message naming the plane, the executable, the places searched and the
package that installs it, and exits 127.

`ReportVersions` prints the front door's own version line, then one line per external route
and per helper: the plane or `helper`, the executable name, and either the first line of
its `--version` output and its path, or `not installed`. Each probe runs with a two-second
timeout and never reads standard input. The exit status is 1 when an installed part reports
a build revision different from the front door's, otherwise 0. With `--json` the same facts
are one JSON object.

Create `shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs` exporting
`stockFrontDoor :: FrontDoor`:

```haskell
stockFrontDoor :: FrontDoor
stockFrontDoor =
  frontDoor "shikigami" "Run and operate declared agents"
    [ ("local", Native "Routine agents on this machine, under your own authority" (\name arguments -> runRoleAs name arguments localRoleInfo)),
      ("agent", Group "Run one declared agent once"
          [ ("run", External "Run an agent with the durable workflow and memory lifecycle" "shikigami-agent-run" "shikigami-agent"),
            ("behavior", External "Run an agent's behavior once, with no database" "shikigami-run-behavior" "shikigami-agent"),
            ("launch", External "Open a foreground coding-agent session" "shikigami-agent-launch" "shikigami-agent")
          ]),
      ("admin", External "Operate a deployed service through its database" "shikigami-admin" "shikigami-server"),
      ("api", External "Ask a deployed service over HTTP" "shikigami-client" "shikigami-client"),
      ("db", External "Inspect and migrate the database schema" "shikigami-migrate" "shikigami-migrations")
    ]
    (legacyVerbs "shikigami-admin" [ "validate", "render-lifecycle", "flows", "enqueue-run", "resolve-approval", "grants", "agents", "runs", "resources", "executions", "workers", "objectives", "mandates", "record", "directory", "wf", "timer", "outbox", "inbox", "pgmq", "projection", "shard", "snapshot", "stream", "replay-audit", "rebuild", "aggregate" ])
    [ "shikigami-local", "shikigami-agent-launch" ]
```

The sketch shows the intent; the smart constructors validate every word and name and the
real code handles their `Either`. The twenty-seven legacy verbs are exactly the commands
listed in `api-baseline/goldens/cli/shikigami.txt` as it stands before this plan. That list
is frozen: a verb added to the administration command later is reached only as
`shikigami admin <verb>`.

Add `shikigami-agent/app/front-door/Main.hs` (`main = runFrontDoor stockFrontDoor`) and an
`executable shikigami` stanza to `shikigami-agent/shikigami-agent.cabal`, with the same
`ghc-options` and `build-depends: base, shikigami-agent` as its neighbours. Add
`shikigami-agent:shikigami` to the test suite's `build-tool-depends`.

Those `ghc-options` include `-rtsopts`, so GHC runtime options written as `+RTS ... -RTS`
on the `shikigami` command line are consumed by the front door. They apply to a native
route and are not forwarded to an external plane. The `GHCRTS` environment variable reaches
both. State this in the front door's help footer or in `docs/user/cli.md`, because the Nix
checks pass `+RTS -N2 -RTS` to limit cores.

In `shikigami-server/src/Shikigami/Server/Command.hs`, make `runAdminWith` refuse a pack
verb whose name is in `reservedFrontDoorWords`, beside the existing `repeatedVerbs` check
and with the same exit status, so a pack can never shadow a plane.

Add a `cli-bin` recipe to the `Justfile` that creates `build/cli-bin/` (the `build/`
directory is already ignored by Git) and fills it with one symbolic link per built
Shikigami executable, found with `cabal list-bin -v0 exe:<name>`, skipping any that is not
built. Change the `api-baseline` recipe to run with `build/cli-bin` prepended to `PATH`, and
update the comment above it that lists what to build first to include `shikigami-admin`.

Process tests, in a new `shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`. They run
the built `shikigami` and, for external routes, point `SHIKIGAMI_LIBEXEC` at a temporary
directory holding small shell scripts named like the plane binaries that print their
arguments and `SHIKIGAMI_INVOKED_AS`. This proves the execution contract without making the
agent package's tests build the server. Assert: `shikigami --help` exits 0 and lists the
five planes; `shikigami admin a b` reaches the fake `shikigami-admin` with arguments `a b`
and the variable `shikigami admin`; `shikigami validate x` reaches it with `validate x` and
the variable `shikigami`; `shikigami --json wf list` reaches it with all three arguments;
`shikigami lcoal` exits 2 and suggests `local`; with an empty `SHIKIGAMI_LIBEXEC` and an
empty `PATH`, `shikigami api health` exits 127 and names `shikigami-client`; `shikigami
local --help` exits 0 and its usage line starts `Usage: shikigami local`; the fake's exit
status 7 becomes the front door's exit status 7.

### Milestone 5: baseline, Nix and documents

Write the ADR first, because the re-pin commit must contain it. Find the next number with
`ls docs/adr | tail -1` (0144 at the time of writing) and create
`docs/adr/NNNN-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md` in the
plain format described in `docs/adr/README.md`. It records: the front door and why it is a
separate light executable; the five planes and the grammar `shikigami <plane> <object>
<verb>`, with the rule that the plane comes first because it selects authority; the frozen
legacy list as the compatibility path for `cli-shikigami`, kept for as long as that surface
is stable; the routing order; the invoked-name variable; the executable lookup order; and
the rejected alternatives (one linked executable, planes added to the administration
command, discovery on `PATH`). State that it amends ADR 0003 (a fifth executable in
`shikigami-agent`) and ADR 0133 (one breaking change to a stable surface, with its path).

In `api-baseline/surfaces.dhall`, extend `adminVerbs` with `[ "admin" ]`. Build the
executables, run `just cli-bin`, then `just api-baseline --only cli-shikigami`. Expect
exactly two findings: the root (`shikigami --help`) is `BREAKING`, because the
administration options and verbs are no longer listed at the root, and `shikigami admin
--help` has no pinned text. Every other verb must be `clean` with no change to its golden,
which is the proof that the legacy path renders the same bytes. If any other golden
differs, fix the cause; do not pin over it. Then run `just api-baseline-pin cli-shikigami`
and review the diff: `shikigami.txt` now holds the front door's help and a new
`shikigami.admin.txt` holds the administration help with every option and command that left
the root. Commit the ADR, the inventory change and the two goldens together.

In `nix/qualification-package.nix`, add `shikigami-admin` to the stock executable list
ahead of `shikigami`, move `shikigami_core_datadir` wrapping from `shikigami` to
`shikigami-admin`, and give `shikigami` the `SHIKIGAMI_SCHEMA` default that
`shikigami-local` has, since the front door now runs `local new`. In
`nix/qualification/cohort.json` the `components` of `shikigami-agent` gain `exe:shikigami`
and those of `shikigami-server` exchange `exe:shikigami` for `exe:shikigami-admin`; produce
this with `tools/qualification/export-cohort.py` as described in
`docs/dependency-cohort.md` and confirm the diff touches only those two arrays.

In `docs/user/cli.md`, add a section at the top, "The `shikigami` command", that shows the
plane table, says each existing section's command is also reachable through its plane, and
says the top-level administration spellings remain accepted. In
`docs/architecture/packages.md`, update the two rows of the package table and the paragraph
that names the executables.


## Concrete Steps

All commands run from the repository root, `/Users/shinzui/Keikaku/bokuno/shikigami`, inside
the development shell.

Before changing anything, record two baselines:

```bash
cabal build exe:api-baseline exe:shikigami exe:shikigami-agent-run exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just api-baseline
python3 tests/cli/contracts.py
```

`just api-baseline` must print every surface `clean`. `tests/cli/contracts.py` runs real
executables with no database; note the line at which it stops, if it does. It contains
checks for a `watchdog` verb that the stock command may no longer have. The front door must
not make it stop earlier than it does now.

Milestone 1:

```bash
cabal test api-baseline-test
just api-baseline
```

Milestones 2 and 3 (use test patterns without spaces; a pattern with a space cannot be
passed through `cabal test --test-options`):

```bash
cabal build shikigami-core shikigami-server
cabal test shikigami-core-test --test-options='-p /Cli/||/FrontDoor/'
cabal test shikigami-server-test --test-options='-p /admin/'
just haskell-conventions
just kernel-fitness
```

Milestone 4:

```bash
cabal build exe:shikigami exe:shikigami-admin exe:shikigami-client exe:shikigami-migrate exe:shikigami-local exe:shikigami-agent-run exe:shikigami-run-behavior exe:shikigami-agent-launch
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
cabal test shikigami-agent-test --test-options='-p /FrontDoor/'
cabal test shikigami-core-test --test-options='-p /PackageArchitecture/'
```

Milestone 5:

```bash
just api-baseline --only cli-shikigami
just api-baseline-pin cli-shikigami
git diff --stat api-baseline/
just api-baseline
nix build .#shikigami
```

The Nix build compiles the frozen dependency graph when it is cold and can take a long
time; start it in the background and continue with the documents.

Commits follow Conventional Commits and carry three trailers. A formatting hook may rewrite
files and abort the commit; stage the reformatted files and commit again with the same
message file.

```text
feat(cli): add the shikigami front door that routes planes

MasterPlan: docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md
ExecPlan: docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md
Intention: intention_01ma0nnrazeeztqwe92m5fbdqm
```


## Validation and Acceptance

With the executables built and `build/cli-bin` on `PATH`:

```console
$ shikigami --help
Usage: shikigami COMMAND [ARGS...]

  Run and operate declared agents

Planes
  local                    Routine agents on this machine, under your own
                           authority
  agent                    Run one declared agent once
  admin                    Operate a deployed service through its database
  api                      Ask a deployed service over HTTP
  db                       Inspect and migrate the database schema

This command
  version                  Show every installed part and its build

Available options:
  -h,--help                Show this help text
  --version                Show version

Earlier top-level spellings of admin commands, such as 'shikigami validate',
are still accepted. Prefer 'shikigami admin validate'.
```

The exact wording may differ; the five planes, `version` and both options must be present.

Each plane reaches its owner, and the usage line shows what was typed:

```console
$ shikigami local --help | head -1
Usage: shikigami local (COMMAND | COMMAND) [--config PATH] [--set KEY=VALUE]
$ shikigami admin runs --help | head -1
Usage: shikigami admin runs COMMAND
$ shikigami agent run --help | head -1
Usage: shikigami agent run --agent NAME|FILE ...
$ shikigami db --help | head -1
Usage: shikigami-migrate ...
```

The last line still shows the executable's own name: `shikigami-client` and
`shikigami-migrate` learn the invoked name in
`docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md`.

A legacy spelling and its plane spelling behave identically:

```console
$ diff <(shikigami validate agents/heartbeat.dhall 2>&1; echo $?) <(shikigami admin validate agents/heartbeat.dhall 2>&1; echo $?)
$ shikigami validate --help | diff - api-baseline/goldens/cli/shikigami.validate.txt
```

Both print nothing. The second is the representative producer and consumer check for the
invoked-name contract: the front door, the real administration binary and the pinned bytes.

A mistyped plane is refused by the front door:

```console
$ shikigami lcoal run x; echo "exit $?"
shikigami: unknown command 'lcoal'. Did you mean 'local'?
Run 'shikigami --help' for the commands.
exit 2
```

A missing plane binary is reported, not a raw execution error:

```console
$ env -i PATH=/usr/bin "$PWD/build/cli-bin/shikigami" api health; echo "exit $?"
shikigami: the api plane is not installed: shikigami-client was not found.
  It ships with the shikigami-client package.
exit 127
```

`shikigami version` lists the parts:

```console
$ shikigami version
shikigami               v0.1.0.0 (281fa5c)
  admin   shikigami-admin         v0.1.0.0 (281fa5c)  .../build/cli-bin/shikigami-admin
  api     shikigami-client        v0.1.0.0 (281fa5c)  .../build/cli-bin/shikigami-client
  db      shikigami-migrate       v0.1.0.0 (281fa5c)  .../build/cli-bin/shikigami-migrate
  helper  shikigami-local         v0.1.0.0 (281fa5c)  .../build/cli-bin/shikigami-local
  helper  shikigami-agent-launch  v0.1.0.0 (281fa5c)  .../build/cli-bin/shikigami-agent-launch
```

Required acceptance: the five test commands under Concrete Steps pass; `just api-baseline`
is clean after a re-pin whose diff is exactly `shikigami.txt` and a new
`shikigami.admin.txt`; `tests/cli/contracts.py` gets at least as far as it did before;
`nix build .#shikigami` succeeds and `result/bin/shikigami --help` prints the planes.

Bounds this plan sets: the front door performs no configuration resolution, opens no file
other than the executables it probes, and adds one process replacement to an external
route. `shikigami version` runs at most one two-second probe per part.


## Idempotence and Recovery

Every step can be repeated. `just cli-bin` recreates its links. `just api-baseline-pin`
rewrites only the goldens of the named surface; if a pin was made over an unintended
change, restore the files with `git checkout -- api-baseline/goldens/cli` and fix the cause.

If the rename of the administration executable has to be backed out, restore the
`executable shikigami` stanza in `shikigami-server/shikigami-server.cabal` and remove the
one in `shikigami-agent/shikigami-agent.cabal`; Cabal refuses two packages that both define
`exe:shikigami` for `cabal run`, so never leave both.

Nothing here changes stored data, a database schema or a workflow body.


## Interfaces and Dependencies

Libraries: `optparse-applicative` 0.19.0.0 (`execParserPure`, `renderFailure`,
`execCompletion`), `unix` (`System.Posix.Process.executeFile`), `directory`, `filepath`,
`process` (for the version probes only). No new package enters the dependency cohort.

`shikigami-core/src/Shikigami/App/Cli.hs` must end with at least:

```haskell
-- | The words a person typed to reach a parser, such as "shikigami admin".
-- One to four words of lower-case letters, digits and hyphens, at most 64
-- characters.
newtype ProgramName
mkProgramName :: Text -> Either Text ProgramName
programNameText :: ProgramName -> Text

invokedAsVariable :: String                      -- "SHIKIGAMI_INVOKED_AS"
-- | The variable, else the process's own name, else the given fallback.
resolveProgramName :: ProgramName -> IO ProgramName
execParserAs :: ProgramName -> ParserPrefs -> ParserInfo a -> [String] -> IO a
helpPrefs :: PrefsMod -> IO ParserPrefs

-- | A file name with no directory part.
newtype ExecutableName
mkExecutableName :: Text -> Either Text ExecutableName

data ExecutableSource = FromVariable !String | FromLibexecVariable | FromLibexecBeside | FromBeside | FromPath
data LocatedExecutable = LocatedExecutable {path :: !FilePath, source :: !ExecutableSource}
data MissingExecutable = MissingExecutable {name :: !ExecutableName, searched :: ![FilePath]}

libexecVariable :: String                        -- "SHIKIGAMI_LIBEXEC"
-- | The named variable if given, then SHIKIGAMI_LIBEXEC, then
-- ../libexec/shikigami beside the running executable, then its own
-- directory, then PATH.
locateExecutable :: Maybe String -> ExecutableName -> IO (Either MissingExecutable LocatedExecutable)

-- | Words no administration or pack verb may take: the planes and the front
-- door's own verbs, including "completions", which plan 149 adds.
reservedFrontDoorWords :: Set Text
```

`shikigami-core/src/Shikigami/App/Cli/FrontDoor.hs` must end with at least:

```haskell
newtype CommandWord                              -- [a-z][a-z0-9-]*, at most 32 characters
mkCommandWord :: Text -> Either Text CommandWord

type NativeCommand = ProgramName -> [String] -> IO ()

data Route
  = Group !Text !(NonEmpty (CommandWord, Route))
  | Native !Text !NativeCommand
  | -- | Summary, executable, and the package that installs it.
    External !Text !ExecutableName !Text

-- | Earlier top-level spellings and where they go.
data LegacyVerbs = LegacyVerbs {target :: !LegacyTarget, verbs :: !(Set CommandWord)}
data LegacyTarget = LegacyExternal !ExecutableName | LegacyNative !NativeCommand

data FrontDoor                                   -- built only by mkFrontDoor
mkFrontDoor ::
  ProgramName -> Text -> NonEmpty (CommandWord, Route) -> Maybe LegacyVerbs -> [ExecutableName] -> Either Text FrontDoor

data VersionFormat = VersionText | VersionJson
data Refusal = NoCommand | UnknownCommand ![CommandWord] !Text ![CommandWord]
data Resolution
  = RunNative !ProgramName !NativeCommand ![String]
  | RunExternal !ProgramName !ExecutableName ![String]
  | ShowHelp ![CommandWord]
  | ShowVersion
  | ReportVersions !VersionFormat
  | Refuse !Refusal

resolve :: FrontDoor -> [String] -> Resolution
renderHelp :: FrontDoor -> [CommandWord] -> Text
renderRefusal :: FrontDoor -> Refusal -> Text
runFrontDoor :: FrontDoor -> IO ()
```

`mkFrontDoor` refuses a table in which a plane word is also a legacy verb or is missing
from `reservedFrontDoorWords`. The stock table uses `LegacyExternal`; `LegacyNative` exists
for a pack distribution, whose executables may link the administration command directly
(`docs/plans/153-give-each-distribution-the-same-front-door.md`). Cover both in the pure
tests. Fields are strict and unprefixed, following
`mori://shinzui/haskell-jitsurei/docs/core-record-patterns`.

Also exported for later plans: `Shikigami.App.Role.runRoleAs`,
`Shikigami.Server.Command.runAdminAs`, and
`Shikigami.Agent.Command.FrontDoor.stockFrontDoor`.

What the later plans rely on, by path:
`docs/plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md`
adds completion resolution to `Shikigami.App.Cli.FrontDoor` and needs `Route`, `resolve`
and `execParserAs`.
`docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md` changes the
agent routes in `stockFrontDoor` to `Native`, fills in `helpPrefs`, and needs Milestone 1.
`docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md` needs
`runAdminAs`, `invokedAsVariable` and Milestone 1.
`docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md` needs
the step of `locateExecutable` that looks beside the running executable.
`docs/plans/153-give-each-distribution-the-same-front-door.md` needs `mkFrontDoor`,
`LegacyNative`, `runFrontDoor`, `runRoleAs` and `runAdminAs`.
