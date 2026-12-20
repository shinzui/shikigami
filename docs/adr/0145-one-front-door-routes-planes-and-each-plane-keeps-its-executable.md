# 0145. One front door routes planes, and each plane keeps its executable

Date: 2026-12-19

Status: accepted. Amends [ADR 3](0003-a-seventh-package-keeps-one-off-agent-runs-light.md)
(a fifth executable in `shikigami-agent`) and
[ADR 133](0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
(one breaking change to the stable surface `cli-shikigami`, with its compatibility path).
Applies [ADR 125](0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md).

## Context

Shikigami's commands were split by Cabal package, not by what a person was doing. A run
could be started five ways, `runs` meant three things in three binaries, and the name
`shikigami` belonged to the administration command, which opens a deployed service's
database: the surface a routine-agent user needs least. Linking every command into one
executable is what the deleted `shikigami-cli` package did, and ADR 3 records why it was
removed: the command that runs a behavior with no database linked the HTTP server and the
worker loops. The architecture test fails any executable that depends on a sibling package
other than its own. The administration command's help text was pinned on 2026-11-18 as the
stable surface `cli-shikigami`, whose rule is that a command that existed keeps its name and
meaning.

## Decision

`shikigami` is a *front door*: a light executable of `shikigami-agent` that holds no
business logic. Its first word is a *plane*, which selects the authority and the transport;
the words after it are an object and a verb: `shikigami <plane> <object> <verb>`.

- `local`: routine agents on this machine, under the operator's own authority. Linked into
  the front door and run in its process.
- `agent`: one declared agent, once (`run`, `behavior`, `launch`).
- `admin`: a deployed service, through its database (`shikigami-admin`, the administration
  command renamed).
- `api`: a deployed service, over HTTP (`shikigami-client`).
- `db`: the database schema (`shikigami-migrate`).

The plane comes first because it fixes where an answer comes from: `runs` under `local`,
`admin` and `api` is read from the local action record, the database and the HTTP API, under
three authorities, and [ADR 72](0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md)
forbids merging authority models behind an implicit resolver.

A plane that another package owns stays that package's executable, runnable by its own name.
The front door replaces its process with it (`execv`), so no parent lingers and the exit
status is the plane's. The words typed up to the route travel in `SHIKIGAMI_INVOKED_AS`; a
plane binary renders usage, errors and completion under that name and removes the variable
from its own environment. `Shikigami.App.Cli` in `shikigami-core` implements this once
(`resolveProgramName`, `execParserAs`) for every executable that links the core.

The routing table is closed, hand-written and pure (`Shikigami.App.Cli.FrontDoor.resolve`),
not an optparse-applicative parser, because the remaining arguments must reach the plane
unchanged. Its rules apply in order: no argument is refused; `--help`, `-h` and `--version`
at the root are the front door's; a plane follows its route; `version` reports every part;
a legacy verb goes to the administration command; any other leading option does too; anything
else is refused with the close words and exit 2.

The *legacy spellings* are the compatibility path for `cli-shikigami`: the 27 commands its
root help listed when pinned (`validate`, `runs`, `wf` and so on) are a frozen list, and
`shikigami VERB ...` or `shikigami --option ... VERB` reaches the administration command with
every argument and under the name `shikigami`, so its help is byte-identical to the pinned
goldens. They are kept for as long as that surface is stable, print no deprecation warning,
and the baseline keeps pinning them. A verb the administration command gains later is reached
only as `shikigami admin VERB`. The planes and the front door's own verbs (`version`,
`completions`) are reserved: no administration or pack verb may take them.

A sibling executable is found by one rule (`locateExecutable`): an explicit environment
variable when the caller names one, then the directory in `SHIKIGAMI_LIBEXEC`, then
`../libexec/shikigami/` relative to the running executable with links resolved, then the
running executable's own directory, then `PATH`. The local operator's helper lookups use it.

`runFrontDoor` and the `version` probes live in `shikigami-core:local-host`, because they
start processes and ADR 125 keeps the process library out of the core's domain library.

## Alternatives

**One linked executable holding every command.** Rejected for the reason ADR 3 deleted
`shikigami-cli`, and refused by the architecture test.

**Planes added as subcommands of the administration command.** `shikigami` would stay in
`shikigami-server`, so a routine-agent user would build the server stack to get the command
they type, and fifteen administration verbs and twelve mounted Keiro verbs would sit at the
root beside the planes.

**Discovering `shikigami-*` executables on `PATH`, as git does.** The planes are a closed
vocabulary that selects authority. A closed table can be read, tested, completed and
documented; discovery would let any file on `PATH` become a plane.

**A catch-all legacy route.** Every unknown word would reach the administration command and
fail there with an unrelated error. The frozen list lets the front door refuse a mistyped
plane with a suggestion.

## Consequences

The administration executable is `shikigami-admin`. The root help of `shikigami` lists the
planes, which is the one breaking change to `cli-shikigami`; every pinned verb still renders
its pinned bytes through the legacy path, and `shikigami admin` is pinned beside them. An
external plane costs one process replacement. GHC runtime options written as `+RTS ... -RTS`
on the `shikigami` command line are consumed by the front door and reach a native plane but
not an external one; `GHCRTS` reaches both. A development tree needs the plane binaries on
`PATH`: `just cli-bin` links them into `build/cli-bin`, which `just api-baseline` and
`tests/cli/contracts.py` use. `shikigami version` reports a differing revision with exit 1,
which in a Cabal tree also flags an executable Cabal did not rebuild. A pack distribution
builds its own front door from the same library, with the administration command linked as a
native legacy target.

## Amendment, 2026-12-19: two executables retired

`shikigami-agent-run` and `shikigami-run-behavior` were removed
([ExecPlan 152](../plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md)).
Their commands run inside the front door as `shikigami agent run` and
`shikigami agent behavior`, which print `shikigami` for `--version` and name themselves that
way in their configuration diagnostics. The provisional surface `cli-shikigami-agent-run` now
pins `shikigami agent run --help`. The Nix package a person installs exposes `shikigami`
alone; the runtime keeps every other executable for the front door to find.

`shikigami-local` and `shikigami-agent-launch` stay executables. A running coding agent holds
the path of `shikigami-local` in its hook configuration (`gate`, `mcp-bridge`,
`tool-attempt`) and is reattached, never relaunched, so removing that path would break a run
in flight. Durable coding steps start `shikigami-agent-launch` by name. `shikigami-client`,
`shikigami-migrate` and `shikigami-admin` stay because their planes run as separate
processes. The distributions' own agent-run executables are separate programs, handled by
[ExecPlan 153](../plans/153-give-each-distribution-the-same-front-door.md).

Every plane speaks under the name typed: `runRoleAs` runs a role's action with the process
name set to the invoked name, so `shikigami local` reports `shikigami local: ...` and the
standalone `shikigami-local` reports `shikigami-local: ...`; `shikigami api` and
`shikigami db` read the invoked-name variable themselves. Hints that tell a person what to
type next name the plane spelling. `Shikigami.App.CliDocumentationSpec` fails when a user
or operations document names a retired executable.

## Distributions, 2026-12-19

A distribution's command is the stock table with two entries composed with its packs: `agent
run` (`agentRunRoleInfoWith packs`) and the administration plane, both native routes
([ExecPlan 153](../plans/153-give-each-distribution-the-same-front-door.md)).
`distributionFrontDoor` in `Shikigami.Agent.Command.FrontDoor` builds it from a
`Distribution` value, which receives the administration command as a function, so
`shikigami-agent` still links no server code (ADR 3). A distribution executable may link
several role packages ([ADR 131](0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md));
the one-library rule governs the seven kernel packages, and `just kernel-fitness` passes with
`kikan-shikigami` linking both. Its top-level administration spellings are the stock frozen
list plus the verbs its packs add (`packVerbNames`), computed from the packs so they cannot
drift from what its administration parser accepts. `kikan-shikigami` and `shikigami-examples`
are such commands, and their separate agent-run executables are gone.

The machine distribution is unchanged, for three reasons. Its operator command is named
`shikigami-machine-admin`, so planes under it would read `shikigami-machine-admin admin ...`.
Its help is a pinned provisional surface whose verbs are still being added by the child plans
of `docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md`. The Kikan
distribution composes the machine pack, so `kikan-shikigami admin machines ...` and
`kikan-shikigami agent run --site machines:NAME` are the unified spellings where Kikan is used.
A front door for a kernel-and-machines deployment is one call to `distributionFrontDoor`.
