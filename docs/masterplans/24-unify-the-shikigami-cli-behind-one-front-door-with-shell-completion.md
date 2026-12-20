---
id: 24
slug: unify-the-shikigami-cli-behind-one-front-door-with-shell-completion
title: "Unify the Shikigami CLI behind one front door with shell completion"
kind: master-plan
created_at: 2026-12-17T00:15:50Z
intention: "intention_01ma0nnrazeeztqwe92m5fbdqm"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-17T00:15:50Z
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-20T05:48:39Z
      mode: "implement"
      note: "Coordinating EP-1 onward"
---

# Unify the Shikigami CLI behind one front door with shell completion

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

Shikigami ships thirteen stock executables and fourteen more in its three pack distributions.
The ones a person types are split by Cabal package, not by what the person is doing. Starting
a run has five spellings (`shikigami-local run`, `shikigami-agent-run --agent`,
`shikigami-run-behavior --agent`, `shikigami enqueue-run`, `shikigami-client runs request`),
`runs` exists in three binaries with three meanings, and the bare name `shikigami` belongs
to the direct-database administration tool, which is the surface a routine-agent user needs
least. Shell completion exists only as per-binary scripts that the Nix runtime generates.

When this initiative is complete a person types one command, `shikigami`, and reads one help
tree. The first word after `shikigami` is a *plane*: it selects the authority and the
transport. The words after it are an object and a verb.

```text
shikigami local   run | new | up | doctor                    routine agents on this machine
                  runs | grants | approvals | ledger | tools | mcp | playbook
shikigami agent   run | behavior | launch                    one declared agent, once
shikigami admin   agents | runs | approvals | grants | ...   a deployed service, through its database
shikigami api     health | agents | runs                     a deployed service, over HTTP
shikigami db      plan | status | up | verify-schema | ...   the database schema
shikigami version                                            every installed part and its build
shikigami completions bash | zsh | fish                      the script for a shell
```

Pressing Tab after any prefix of that tree completes commands and options, with their
descriptions in zsh and fish, and completes the names a person would otherwise have to look
up when they can be read from local files: routine agent names, declaration files, pending
approval ids and closed option values. Installing Shikigami with Nix puts `shikigami` on
`PATH` and nothing else, with its completion scripts; each daemon stays its own package.

The terms this plan uses:

- The **front door** is the executable named `shikigami`. It holds no business logic. It
  reads its first words, then either runs a command in its own process or replaces itself
  with another executable.
- A **plane** is the first word after `shikigami`: `local`, `agent`, `admin`, `api` or `db`.
  Two planes may offer an object with the same name (`runs`), and it means a different thing
  in each because the plane fixed where the answer comes from.
- A **route** is one entry of the front door's table. A *native* route runs a parser that is
  linked into the front door. An *external* route executes a sibling binary.
- A **plane binary** is an executable an external route executes: `shikigami-admin`,
  `shikigami-client`, `shikigami-migrate`. Each stays runnable by its own name.
- A **role binary** is a long-running process named in a unit file: `shikigami-server`,
  `shikigami-worker`, `shikigami-scheduler`, `shikigami-workspace-supervisor`. This
  initiative does not change them.
- A **helper** is an executable another Shikigami process starts and a person does not:
  `shikigami-agent-launch`, `shikigami-workspace-collector`, and the `gate`, `mcp-bridge`
  and `tool-attempt` subcommands of `shikigami-local`.
- A **legacy spelling** is an administration command typed without the plane, such as
  `shikigami validate agents/heartbeat.dhall`. Those spellings were pinned as a stable
  public surface on 2026-11-18 and keep working.

In scope: the front door and its routing contract; one object and verb grammar across the
five planes, added beside the spellings that exist; shell completion through the front door,
including completers that read local files; help that is grouped and answers `--help` on
every command; Nix packaging that puts one command on `PATH`; the user and operations
documents; and the same front door for the Kikan and examples distributions.

Out of scope, deliberately:

- Linking every command into one executable. That is the `shikigami-cli` package deleted on
  2026-07-22, and the architecture test refuses it.
- Merging or renaming the role binaries.
- The machine distribution's executables. Its operator command is a pinned provisional
  surface that another initiative is still extending, and the Kikan distribution composes
  the machine pack (see Decision Log).
- New capabilities that happen to be commands, such as cancelling a parked local run
  (FRIC-80). This initiative changes how existing commands are reached, not what they do.
- Interactive pickers, clipboard copying, user-defined aliases, an embedded help-topic
  registry, and assistant-context commands. [ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md)
  excluded them and this initiative re-examined and keeps that exclusion (see Decision Log).
- Any change to a durable workflow body. No file under `shikigami-core/src/Shikigami/Agent/`
  or `shikigami-core/src/Shikigami/Flow/` that defines workflow steps is touched, so
  `docs/workflow-versioning.md` does not apply.


## Decomposition Strategy

The work is split by what a person can observe working, in the order that delivers the daily
path first.

EP-1 delivers the front door itself. After it, every plane is reachable from `shikigami` and
every legacy spelling still works, with no change to what any command does. It also owns the
three things every later plan consumes: the routing types, the way a plane binary learns the
name it was invoked under, and the rule for finding a sibling executable. EP-2 delivers
completion, which the user named as the most useful pattern. It needs only the routing
contract, so it starts as soon as EP-1 is accepted. EP-3 and EP-4 apply one grammar to the
commands themselves. They are separate because they change different packages under
different compatibility rules: EP-3 changes `shikigami-agent` and two provisional surfaces,
EP-4 changes `shikigami-server`, `shikigami-client` and `shikigami-migrations` and one
stable surface. EP-5 is the only plan that removes anything. It moves the packaging and the
documents to the new spellings and then retires the two executables that have become
redundant, so every earlier plan stays additive. EP-6 gives the Kikan and examples
distributions the same front door. It is last because the distributions keep working
unchanged through EP-1 to EP-5, and it can be cancelled without affecting them.

Three alternatives were rejected.

*One linked executable holding every command.* It is the simplest thing to explain and the
thing the repository already tried. [ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md)
records why `shikigami-cli` was deleted: it sat above every package, so the command that runs
a behavior with no database linked the HTTP server and the worker loops.
`shikigami-core/test/Shikigami/PackageArchitectureSpec.hs` now fails any executable in the
seven packages that depends on a sibling library other than its own.

*Adding the planes as subcommands of the existing administration command.* This would keep
`shikigami` inside `shikigami-server`, so a person who only runs routine agents would have to
build the server stack to get the command they type, which ADR 0003 forbids. It would also
leave fifteen administration verbs and twelve mounted Keiro verbs at the root beside the
planes.

*A front door that discovers `shikigami-*` executables on `PATH`, as git does.* The planes
are a closed vocabulary that selects authority. A closed table can be read, tested, completed
and documented; discovery would let any file on `PATH` become a plane.

The patterns of `mori://shinzui/haskell-jitsurei/docs/cli-overview` were each checked against
the code. Shikigami already follows three: the Git revision in `--version`
(`mori://shinzui/haskell-jitsurei/docs/cli-version-git-sha`, in
`shikigami-core/src/Shikigami/App/Version.hs`), explicit standard input
(`mori://shinzui/haskell-jitsurei/docs/cli-stdin-integration`, as `--stdin` and `--payload -`),
and Settei configuration options
(`mori://shinzui/keiro-runtime-patterns/docs/config-settei-cli-standard`). This initiative
adopts three more: shell completion
(`mori://shinzui/haskell-jitsurei/docs/cli-shell-completions`, EP-2), option and command
groups (`mori://shinzui/haskell-jitsurei/docs/cli-option-groups`, EP-3 and EP-4), and
terminal-aware help width (`mori://shinzui/haskell-jitsurei/docs/cli-help-width`, applied to
`--help` in EP-3). The rest stay excluded; the Decision Log says why.

Relevant ADRs, all read for this plan:

- [ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md): one-off agent
  runs live in the light `shikigami-agent` package, and an executable links only its own
  package's library. The front door is therefore an executable of `shikigami-agent` and
  reaches other packages' commands by executing them.
- [ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md): operator verbs over
  Keiro's state are mounted from `keiro-ops` whole, and a mounted verb's spelling wins. EP-4
  does not rename any mounted verb.
- [ADR 0032](../adr/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md):
  `shikigami-migrate` stays a separate executable that reads `DATABASE_URL`. The `db` plane
  executes it and changes nothing inside it.
- [ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md): input
  is explicit, diagnostics run offline, and native optparse completion is a discovery
  surface. EP-2 extends this with rules for completers and amends the record.
- [ADR 0075](../adr/0075-service-composition-has-a-closed-reviewed-module-budget.md):
  composition modules come from a reviewed list in `tools/style/module-ownership.json`. EP-1
  adds its modules to that list.
- [ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)
  and [ADR 0131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md):
  a distribution composes packs into its own executables and may link several role packages.
  EP-6 relies on this.
- [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
  and [the API baseline](../architecture/api-baseline.md): the administration command's help
  text is the stable surface `cli-shikigami`; `shikigami-local` and `shikigami-agent-run` are
  provisional surfaces. A breaking change to a stable surface needs a new ADR, a
  compatibility path and a re-pin in one commit.

Cross-repository decision: `mori://shinzui/keiro/okf/adrs/concepts/ADR-28`, which ADR 0021
applies, says an operator command wraps an exported operation of the library that owns the
state. Nothing here writes a query against another library's tables.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Add the shikigami front door that routes planes and keeps the pinned admin spellings | docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md | None | None | Complete |
| 2 | Complete commands, options and names from the shell through the front door | docs/plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md | EP-1 | EP-3 | Complete |
| 3 | Regularize the local and agent planes for routine agents | docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md | EP-1 | None | Complete |
| 4 | Align the admin, api and db planes on one object and verb grammar | docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md | EP-1 | None | Complete |
| 5 | Package one command on the path and teach the canonical spellings | docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md | EP-1, EP-2, EP-3, EP-4 | None | Complete |
| 6 | Give each distribution the same front door | docs/plans/153-give-each-distribution-the-same-front-door.md | EP-1 | EP-2, EP-3, EP-4 | Complete |

Status values: Not Started, In Progress, Complete, Cancelled.
Hard Deps and Soft Deps reference other rows by their # prefix (e.g., EP-1, EP-3).
A whole-child hard dependency requires that child to be Complete. If only a milestone's
accepted output is needed, name it explicitly (e.g., EP-1 M1) and explain it below.


## Dependency Graph

EP-1 blocks everything. EP-2 needs the routing table to walk and the invoked-name contract to
forward a completion request to a plane. EP-3 and EP-4 need the routes their commands are
reached through, the `execParserAs` function that renders help under the invoked name, and
the baseline tool's ability to read grouped command sections, which is EP-1's first
milestone. EP-5 documents and packages the final spellings and installs the completion
scripts, so it needs EP-2, EP-3 and EP-4 complete. EP-6 needs only the front door library.

After EP-1, EP-2, EP-3 and EP-4 can proceed in parallel, with one ordering inside EP-2. Its
third milestone attaches completers to arguments of the local plane, and EP-3 reshapes that
parser. EP-2's soft dependency on EP-3 means: do EP-2's first two milestones (the completion
protocol and the scripts) at any time, and do its third milestone after EP-3 is complete so
the completers are attached once. If EP-3 is delayed, EP-2 M3 may attach completers to the
parser as it stands and EP-3 carries them through its edits.

The recommended sequence for one contributor is EP-1, EP-2 M1 and M2, EP-3, EP-2 M3, EP-4,
EP-5, EP-6. That order gives a working `shikigami local run` with command completion after
the first two steps.

EP-6 may start any time after EP-1. Its soft dependencies mean a distribution front door
built early simply gains completion and the regularized trees when those plans land, because
it calls the same library.


## Integration Points

**The command tree and its grammar.** EP-1 writes the grammar into a new ADR and
implements the root: the five plane words, `version`, and the legacy spellings. EP-2 adds
the root verb `completions`. EP-3 owns everything under `local` and `agent`, EP-4 everything
under `admin`, `api` and `db`. The grammar is: `shikigami <plane> <object> <verb>`; an
object with one obvious read may be typed bare (`runs` means `runs list`); the four daily
verbs of the local plane (`run`, `new`, `up`, `doctor`) are bare because their object, a
routine agent, is implied; a spelling that existed keeps working and is never silently
repurposed. A plan that needs to depart from the grammar amends the ADR in the same commit.

**`Shikigami.App.Cli` in `shikigami-core`.** EP-1 creates this module and owns its exports:
`ProgramName`, `invokedAsVariable`, `resolveProgramName`, `execParserAs`, `helpPrefs`,
`ExecutableName`, `locateExecutable` and `reservedFrontDoorWords`. Every later plan calls
them and none redefines them. `helpPrefs` is a seam: EP-1 returns the default preferences and
EP-3 adds the terminal width. EP-4 calls `helpPrefs` for the administration command and so
picks up the width without depending on EP-3.

**`Shikigami.App.Cli.FrontDoor` in `shikigami-core`.** EP-1 defines `Route`, `FrontDoor`,
`Resolution` and the pure `resolve`. The effectful `runFrontDoor` (and `runResolution`, which
acts on one resolution) is in `Shikigami.App.Cli.FrontDoor.Run` in the public sublibrary
`shikigami-core:local-host`, because `shikigami version` starts processes (ADR 0125); EP-2
edits it for the completion dispatch and EP-6 imports it, as `shikigami-agent` does. EP-2 adds completion
resolution to the same module. EP-3 changes the stock table in
`shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs` from external to native routes
for the agent plane. EP-6 adds `distributionFrontDoor` to that module: the stock table
with `agent run` and the administration plane composed with a distribution's packs. The
legacy target of a table is external in the stock command and native in a distribution;
EP-1 defines both forms (`LegacyExternal`, `LegacyNative`) so EP-6 changes no type.

**The invoked-name contract.** The front door sets the environment variable
`SHIKIGAMI_INVOKED_AS` to the words the person typed up to the route, for example
`shikigami admin`, before it executes a plane binary. A plane binary that finds the variable
renders usage, errors and completion under that name and removes the variable from its own
environment so its children do not inherit it. EP-1 implements the reading side once in
`Shikigami.App.Cli` for every executable that links `shikigami-core`. EP-4 implements it for
`shikigami-client` and `shikigami-migrate`, which may not import that module and carry a
small local copy, as they already do for `--version`. The representative check is EP-1's:
`shikigami validate --help` through the front door must be byte-identical to the pinned
golden `api-baseline/goldens/cli/shikigami.validate.txt`.

**The API baseline.** `api-baseline/surfaces.dhall` pins help text per executable and verb.
EP-1 owns the tool change that lets `helpVocabulary` in
`tools/api-baseline/src/ApiBaseline/Check/CliHelp.hs` read command sections that have a
group heading instead of "Available commands"; EP-3 and EP-4 introduce such headings and
depend on it. EP-1 makes the one breaking change to the stable surface `cli-shikigami` (the
root help now lists planes) under a new ADR, keeps every legacy verb pinned as the
compatibility path, and pins `shikigami admin`. EP-3 re-pins the provisional
`cli-shikigami-local`. EP-4 re-pins `cli-shikigami` additively. EP-5 re-points the
provisional `cli-shikigami-agent-run` to `shikigami agent run` when it retires the
executable. EP-6 changes no pinned surface: neither distribution command it converts is in
the inventory, and it leaves the machine distribution alone. Each re-pin is reviewed as a
diff.

**The local plane's parser.** `shikigami-agent/src/Shikigami/Agent/Command.hs` is edited by
EP-3 (its shape) and by EP-2 M3 (one `completer` per argument). EP-3 owns the shape. EP-2
puts its completer values in a new module, `Shikigami.Agent.Command.Completers`, and touches
`Command.hs` only to attach them.

**Completion rules.** EP-2 owns the rule that a completer reads only local files under a
deadline, never evaluates Dhall, never opens a socket or a database and never starts a
process. EP-3, EP-4 and EP-6 add no completer that breaks it. EP-2's ADR records the rule.
EP-2's `completionScript` takes the program name, so a distribution's command prints a
script for its own name.

**Finding a sibling executable.** EP-1's `locateExecutable` is the one rule: an explicit
environment variable, then `SHIKIGAMI_LIBEXEC`, then `../libexec/shikigami/` relative to the
running executable, then the running executable's own directory, then `PATH`. The existing
helper lookups in `shikigami-core/local-host/Shikigami/Trust/LocalOperator/Host.hs` move
onto it in EP-1. EP-5's Nix package links `shikigami` into `bin/` from the runtime, whose
own directory holds every plane binary, so it relies on the "own directory" step; the
`libexec` steps serve an install that copies the front door alone into a `bin/`. EP-5 must
not add another rule.

**The Nix runtime and the dependency cohort.** `nix/qualification-package.nix` copies a
fixed list of executables and wraps some with environment defaults, and
`nix/qualification/cohort.json` lists each package's components. EP-1 makes the minimal
change so the build still succeeds after the administration executable is renamed and the
front door is added. EP-3 adds the `terminal-size` package to the cohort. EP-5 owns the final
list and the user-facing package layout in `flake.module.nix`. EP-6 changes no Nix file:
the executables it removes are not named in one.

**`docs/user/cli.md`.** Every plan adds what it ships to this file so the document is never
behind the code. EP-5 owns its final structure, one section per plane, and the sweep of the
other documents.


## Progress

All six child plans are complete (2026-12-20). `shikigami` routes the five planes, keeps
the pinned administration spellings and reports versions; Tab completes the whole command
line in bash, zsh and fish, names included, under a budget (ADR 0146); the agent plane runs
in process, every plane's help is grouped and follows the terminal width, and every plane
speaks under the name typed. The installed package exposes `shikigami` alone, the documents
teach the plane spellings, and `shikigami-agent-run` and `shikigami-run-behavior` are gone.
`kikan-shikigami` and `shikigami-examples` are the same front door composed with their
packs, and their agent-run executables are gone too.

- [x] After EP-5, a fresh `nix build .#shikigami-local` on this Mac yields a `bin/` that
      contains `shikigami` and no other Shikigami command, and in a new bash session
      `shikigami local r<Tab>` offers `run` and `runs`. (2026-12-20, commit 4562c32c: the
      package and its install check exit 0; the installed script, sourced in a clean
      `bash --norc`, offers `run`, `runs` and the earlier spelling `revoke`.)


## Surprises & Discoveries

- The administration command is not free to rename. The v1 kernel baseline (tag
  `api-baseline-v1`, 2026-11-18) pins the help text of `shikigami` and eighteen of its verbs
  as the stable surface `cli-shikigami`, and
  [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
  ended the pre-release exception. This is why the front door keeps every legacy spelling
  instead of moving the verbs under `admin` outright, and why EP-1 writes an ADR.

- optparse-applicative completes a command whether or not it is hidden from help. In
  `Options/Applicative/BashCompletion.hs` of version 0.19.0.0 the `CmdReader` case returns
  every command name without consulting visibility. Hiding the three hook subcommands from
  `--help` does not hide them from Tab, so EP-3 removes them from the parser the front door
  mounts and leaves them only in the `shikigami-local` executable.

- The Nix runtime already generates a bash, zsh and fish completion script for each
  executable from optparse's built-in flags (`nix/qualification-package.nix`). Completion is
  therefore not absent today; it is per binary, has no names in it and is not reachable
  outside a Nix install.

- EP-1 found that `runFrontDoor` cannot live beside the pure router: the core's domain
  library may not link the `process` library
  ([ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)),
  and `shikigami version` probes sibling processes. It lives in
  `Shikigami.App.Cli.FrontDoor.Run` in `shikigami-core:local-host`; Integration Points is
  corrected. EP-2 and EP-6 edit or import that module.
- After EP-1, a Cabal tree routes external planes only with the plane binaries on `PATH`:
  `just cli-bin` links them into `build/cli-bin`, which `just api-baseline`,
  `just api-baseline-pin` and `tests/cli/contracts.py` put on `PATH`. Until EP-2, the
  completion options at the root (`shikigami --bash-completion-script x`, the protocol
  options) reach `shikigami-admin` through the legacy rule, so `shikigami <Tab>` in a Nix
  install still completes the administration tree.
- `shikigami version` flags a revision mismatch in a Cabal tree whenever Cabal did not
  rebuild an executable after a commit, because the revision is compiled in.

- `terminal-size` is not in `nix/qualification/cohort.json`, so terminal-aware help width
  costs one cohort export. `unix`, which the front door needs to replace its process, is a
  GHC boot package and costs nothing.
- Each plan that changes help text owes a re-pin of its own surfaces in the same commit.
  EP-2's completion commit missed two (the root `completions` verb and the exposed
  `Shikigami.App.Cli.Completions` module); they were pinned in a follow-up. Run
  `just api-baseline` before each commit of EP-4 to EP-6, with every hand edit staged:
  `just keiro-gate` inside it reports `durable-wire` as BREAKING for any unstaged edit under
  `shikigami-core/src` (FRIC-153, accepted).
- EP-3 found that four pinned `shikigami-local` goldens had held the root help, because
  those verbs printed it for `--help` (FRIC-117). Correct goldens read like removals in the
  baseline's report; EP-4 to EP-6 should expect the same when a parser stops falling back to
  the root.
- The completion protocol needs no work in EP-4 to EP-6: a native parser built from
  `runRoleAs` or `runAdminAs` answers it, and the front door rewrites the request for it.
  Messages that name `shikigami-local` (for example the empty-agent refusal of
  `grants add ""`) were left for EP-6, but EP-6's plan never took them; EP-5 did, by running
  each role's action under the invoked name (see
  `docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md`).

- The shared PostgreSQL test fixture's client limit cost a serial rerun under two children:
  `shikigami-workers-test` under EP-5 (30 load-dependent failures) and
  `kikan-shikigami-test` under EP-6 (20 of 49), each passing with `-j1`; under EP-2,
  `TypeSafeDecisionSpec` timed out the same way beside a Nix build. This is FRIC-145
  (logged under plan 122) and FRIC-148 (accepted). Its recurrence across this initiative
  and earlier ones makes it the strongest candidate in the log for an improvement request
  on the fixture's capacity or the suites' default parallelism.
- The documents quote program output, so renaming a command means renaming the hints the
  programs print. EP-5 found this when its sweep met `then: shikigami-agent-run ...` and
  `confirm it once ... with: shikigami-local grant`, and changed the hints with the
  documents.

## Decision Log

- Decision: The front door is a separate light executable that takes the name `shikigami`,
  lives in `shikigami-agent`, and reaches the administration, HTTP and migration commands by
  executing their binaries.
  Rationale: ADR 0003 and the architecture test forbid an executable that links two sibling
  packages. A routine-agent user must get the command they type without building the server.
  Executing a sibling keeps every link closure as it is today.
  Date: 2026-12-16

- Decision: Legacy administration spellings keep working at the root, silently, through a
  frozen list of verbs in the front door, and the baseline keeps pinning them.
  Rationale: `cli-shikigami` is a stable surface whose rule is that a command that existed
  keeps its name and meaning. A frozen list, not a catch-all, means a mistyped plane gets an
  error from the front door with a suggestion instead of an unrelated administration error.
  No deprecation warning is printed because scripts are the main consumers of the pinned
  spellings and ADR 0072 values byte-stable output.
  Date: 2026-12-16

- Decision: The plane is the first word and the object the second, not the reverse.
  Rationale: `runs` under `local`, `admin` and `api` is answered from the local action
  record, the database and the HTTP API under three different authorities. ADR 0072 forbids
  merging authority models behind an implicit resolver, so the person chooses the authority
  first.
  Date: 2026-12-16

- Decision: The routing table is hand-written and pure, not an optparse-applicative parser.
  Rationale: the front door must forward the remaining arguments unchanged, including
  options that precede a legacy verb (`shikigami --json wf list`). A pure function from an
  argument list to a resolution can be tested exhaustively and cannot reinterpret an option.
  Date: 2026-12-16

- Decision: Plane binaries keep their current names (`shikigami-client`, `shikigami-migrate`,
  `shikigami-local`); only the administration executable is renamed, to `shikigami-admin`.
  Rationale: the table maps a plane word to an executable name, so the names need not match.
  Keeping them avoids touching roughly a hundred files per name and leaves two provisional
  baseline surfaces untouched until the plans that own them.
  Date: 2026-12-16

- Decision: `shikigami-local` and `shikigami-agent-launch` stay as executables after the
  initiative; `shikigami-agent-run` and `shikigami-run-behavior` are retired in EP-5.
  Rationale: a coding agent that is already running holds the absolute path of
  `shikigami-local` in its hook configuration and is reattached, never relaunched, so that
  file must keep existing. The launcher is a spawned helper with its own environment
  override. The other two are commands only a person types and are fully replaced by
  `shikigami agent run` and `shikigami agent behavior`.
  Date: 2026-12-16

- Decision: Of the haskell-jitsurei CLI patterns, adopt shell completion, option and command
  groups and terminal-aware help width; keep the three already followed; keep excluding
  embedded help topics, fzf selection, clipboard copying, command aliases (both forms),
  agent-assist commands, per-command agent configuration and the skill registry.
  Rationale: ADR 0072 excluded those because Shikigami's commands name exact mutation
  targets and carry authority, and an optional interface needs its own contract for
  non-interactive use. Completion gives the discovery a picker would, without choosing for
  the person. Nothing found in this review changes that reasoning. Any one of them can be
  reopened as its own plan.
  Date: 2026-12-16

- Decision: A completer may read local files only.
  Rationale: Tab must never block, prompt, or reach a service. Run ids live in PostgreSQL and
  MCP server names require evaluating Dhall, which can fetch remote imports, so neither is
  completed. Agent names, declaration paths and pending approval ids are plain directory
  entries and are.
  Date: 2026-12-16

- Decision: Six child plans, with removal concentrated in EP-5.
  Rationale: every plan before EP-5 only adds spellings, so each can be accepted and used on
  its own and none leaves the documents or the Nix build describing a command that is gone.
  EP-6 removes two distribution executables, each in the commit that converts its
  distribution.
  Date: 2026-12-16

- Decision: The machine distribution gets no front door in this initiative.
  Rationale: its operator command is named `shikigami-machine-admin`, so planes under it
  would read `shikigami-machine-admin admin ...`; its help is the provisional surface
  `cli-shikigami-machine-admin`, which the child plans of
  `docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md` are still
  extending; and the Kikan distribution composes the machine pack, so
  `kikan-shikigami admin machines ...` and `kikan-shikigami agent run --site machines:NAME`
  are the unified spellings where Kikan is used. `shikigami-machine-agent-run` therefore
  remains.
  Date: 2026-12-16

- Decision: The Nix package a person installs is a link to `shikigami` inside the runtime,
  not a separate tree with a `libexec` directory.
  Rationale: the Linux fixtures, the machine image and the supervisor refer to executables
  by their path inside the runtime, so the runtime keeps them in its `bin/`. The front door
  resolves its real location and finds the plane binaries beside it, which needs no second
  layout.
  Date: 2026-12-16


## Outcomes & Retrospective

Completed 2026-12-20. The initiative's purpose holds: a person installs one command,
`shikigami`, and reaches every part of Shikigami through it, with Tab completing planes,
commands, options and local names in bash, zsh and fish. Each plane chooses its authority
first (local, agent, admin, api, db), speaks under the name typed, and groups its help.
Every pinned spelling still works: the frozen administration verbs at the top level, the
earlier local spellings, and every pinned surface (`just api-baseline` clean on all 24).
Two executables a person typed (`shikigami-agent-run`, `shikigami-run-behavior`) and two
distribution executables (`kikan-shikigami-agent-run`, `shikigami-examples-agent-run`)
are gone; `shikigami-local` and `shikigami-agent-launch` stay, because running agents and
durable steps start them by path or name.

Compared with the plan: the decomposition held, with removal concentrated in EP-5 and EP-6.
Three things moved between children. The completion pins EP-2 missed were added later. The
printed hints moved from EP-5 Milestone 3 into Milestone 2, because the documents quote them.
Messages naming `shikigami-local`, assigned to EP-6, were done in EP-5 instead. The
installed package links only `shikigami`'s completion scripts, not the runtime's whole
`share/`.

Durable context is in [ADR 0145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md)
(the front door, its two amendments: retirement and the invoked name, and distributions)
and [ADR 0146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md)
(completion). Friction: FRIC-117 (help fallbacks hidden in goldens) and FRIC-152 were
resolved and FRIC-153 (the keiro gate and unstaged edits) accepted. The recurring one is the
PostgreSQL fixture's client limit (FRIC-145, FRIC-148), met under EP-2, EP-5 and EP-6.

Left open, by decision: the machine distribution keeps its own executables
(`shikigami-machine-admin`, `shikigami-machine-agent-run`) until someone needs a front door
for a kernel-and-machines deployment. `tests/cli/contracts.py` still stops at its earlier
`watchdog inspect --help` check, a pack-only verb, which predates this initiative.
