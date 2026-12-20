---
id: 150
slug: regularize-the-local-and-agent-planes-for-routine-agents
title: "Regularize the local and agent planes for routine agents"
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
      at: 2026-12-20T06:32:18Z
      mode: "implement"
      note: "Implementing milestones"
---

# Regularize the local and agent planes for routine agents

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A person who runs routine agents on their own machine uses two parts of the `shikigami`
command: `shikigami local` and `shikigami agent`. After this plan both read as one
consistent tree.

Every command answers `--help`; today `shikigami local run --help` fails with "Invalid
option". `shikigami local --help` is grouped by what the person is doing instead of listing
fifteen commands in one column, and no longer shows three commands that only other programs
call. Grants and runs, the two things a person lists and inspects, are objects with verbs
(`shikigami local grants add`, `shikigami local runs show`), the same shape the other planes
use. `shikigami agent run`, `shikigami agent behavior` and `shikigami agent launch` run
inside the `shikigami` executable, so the two separate executables that used to provide
them are no longer needed. Help wraps to the width of the terminal.

Every spelling that works today keeps working.


## Progress

- [x] M1. The agent plane's three commands run natively in the front door, proven by
      process tests that need no sibling executable. Done 2026-12-19: with an empty
      `SHIKIGAMI_LIBEXEC` and `PATH`, `shikigami agent run|behavior|launch --help` exit 0
      under `Usage: shikigami agent ...`; with a cleared environment,
      `shikigami agent behavior --agent x --check-config` and
      `shikigami agent run --agent x --check-config` give the same status and bytes as the
      standalone executables (`configuration valid`, exit 0; the missing
      `database.connection_string`, exit 4). All 71 agent tests pass.
- [x] M2. Every local and agent command answers `--help` (closing FRIC-117); the three hook
      commands are absent from `shikigami local` and hidden in `shikigami-local --help`.
      Done 2026-12-19: a test walks the command tree of `localPlaneRoleInfo`,
      `localRoleInfo`, `agentRunRoleInfo` and `runBehaviorRoleInfo` and asks each path for
      `--help`; every one exits 0 with a usage line. Neither help names a hook;
      `shikigami-local gate tools.json` parses and the plane refuses it; Tab on
      `shikigami local ` offers no hook. FRIC-117 resolved.
- [x] M3. `grants` and `runs` have verbs, the earlier spellings parse to the same actions,
      and `shikigami local --help` and `shikigami agent run --help` are grouped. Done
      2026-12-19: `grants [list|add|revoke]`, `runs list` and `runs show` parse to the same
      `LocalCommand` and `RunsQuery` values as `approvals`, `grant`, `revoke`, `runs` and
      `runs RUN-ID`; both helps list their groups in order. 79 agent tests pass. DOC-13,
      DOC-21 and DOC-24 use the new spellings. The `cli-shikigami-local` and
      `cli-shikigami-agent-run` surfaces were re-pinned here, not in M4 (see the Decision
      Log); `just api-baseline` is clean on all 24 surfaces.
- [x] M4. Help wraps to the terminal width when standard output is a terminal and is
      byte-stable when it is not; `just api-baseline` is clean after a reviewed re-pin.
      Done 2026-12-19: under a pseudo-terminal the longest line of `shikigami local --help`
      is 100 characters at 100 columns and 120 at 200; at 40 columns help keeps 80; piped
      it stays within 80. `terminal-size` 0.3.4 is the only package the regenerated cohort
      adds. The later help groups are `hidden`, so the usage line reads `COMMAND` once;
      that re-pinned `cli-shikigami-local`'s root golden, and `just api-baseline` is clean
      on all 24 surfaces. `nix build` of that commit (`5d77fc5`) succeeded with the new
      cohort entry.


## Surprises & Discoveries

- Four pinned goldens (`doctor`, `up`, `approvals`, `ledger`) held the root help, because
  those verbs printed the root usage for `--help` (FRIC-117). Re-pinning showed their own
  help for the first time, so the baseline reported them as no longer offering the root
  options. That was the fix showing, not a removal.
- The optparse-applicative build this project uses has `CmdReader (Maybe String)
  [(String, ParserInfo a)]`; the newer source in the local corpus has `NonEmpty String`
  names. The parser-walking test matches the build's form.
- `approvals --help` already printed its own help once the command was inside an
  `hsubparser`, with its default (`pure ShowApprovals`) kept.
- Five `hsubparser` groups render the usage line as `(COMMAND | COMMAND | COMMAND |
  COMMAND | COMMAND)`. Marking every group after the first `hidden` keeps all of them in
  the command listing and leaves one `COMMAND` in the usage line.
- `just keiro-gate` (inside `just api-baseline`'s `durable-wire` check) diffs the whole of
  `shikigami-core/src` against the index, so an unstaged hand edit anywhere under it, here
  `Shikigami/App/Cli.hs`, reports the generated layer as out of date and the surface as
  BREAKING. Staging the edit clears it (FRIC-153, accepted).
- The acceptance transcript's `grant ""` comparison prints the same refusal for both
  spellings, not nothing: `no routine agent  in …/agents; create it with: shikigami-local
  new `. That message still names the executable and doubles a space; plan 153 owns the
  wording of messages.


## Decision Log

- Decision: The four daily verbs `run`, `new`, `up` and `doctor` stay bare.
  Rationale: the grammar is `shikigami <plane> <object> <verb>`, and for these four the
  object, a routine agent, is implied by the plane. `shikigami local agents run x` would
  make the most-typed command longer for no gain in clarity.
  Date: 2026-12-16

- Decision: New spellings are added beside the existing ones; nothing is removed or
  repurposed.
  Rationale: `cli-shikigami-local` is a pinned provisional surface whose rule is that a
  command that existed keeps its name and meaning. `grant` and `revoke` stay as commands,
  and bare `approvals` keeps listing grants.
  Date: 2026-12-16

- Decision: The hook commands leave the parser that the front door mounts and remain only
  in the `shikigami-local` executable.
  Rationale: optparse-applicative completes a hidden command, so hiding alone would still
  offer `gate` on Tab. A running coding agent holds the absolute path of `shikigami-local`
  in its hook configuration, so that executable and its hook commands must stay.
  Date: 2026-12-16

- Decision: Terminal width uses the `terminal-size` package and costs one dependency cohort
  export.
  Rationale: `mori://shinzui/haskell-jitsurei/docs/cli-help-width` documents that
  `ansi-terminal`'s size query writes escape sequences and can hang; `terminal-size` makes
  one `ioctl` call and has no dependency beyond `base`.
  Date: 2026-12-16

- Decision: `gate`, `mcp-bridge` and `tool-attempt` no longer appear in
  `shikigami-local --help`, which the baseline tool reports as a breaking change to the
  provisional surface `cli-shikigami-local`.
  Rationale: the surface's own inventory comment in `api-baseline/surfaces.dhall` says they
  are internal hooks, not operator commands. They still parse; only their listing is
  removed.
  Date: 2026-12-16


- Decision: The fourth help group is "Declarations" (`tools`, `mcp`, `playbook`, `schema`)
  rather than "Declared tools".
  Rationale: `schema` checks and repins declaration files and is not a tool; the plan's
  list left it out. The five titles and their order are otherwise as planned.
  Date: 2026-12-19

- Decision: `grants add ""` is shown to be refused like `grant ""` by parsing both to the
  same `GrantDeclaration` value.
  Rationale: the parser accepts an empty name and `runLocal` refuses it, so equal values
  give the same message without opening the grant store in a unit test.
  Date: 2026-12-19

- Decision: Re-pin `cli-shikigami-local` and `cli-shikigami-agent-run` with M2 and M3, and
  leave M4 to re-pin only what the width change touches.
  Rationale: the baseline has to be clean at each commit. M2 is a provisional break (the
  hooks leave help), recorded here as the surface's rule requires; M3 is additive. Piped
  help, which the goldens capture, does not change in M4.
  Date: 2026-12-19

- Decision: The local plane's parsers are separate exported values (`grantsParser`,
  `grantParser`, `revokeParser`, `approvalsParser`, `runsParser`) and `LocalCommand`,
  `LedgerOptions` and `RunsQuery` derive `Eq` and `Show`.
  Rationale: the "same value" tests compare what two spellings parse to, which the
  role's `AppConfig -> IO ()` result cannot show.
  Date: 2026-12-19

## Outcomes & Retrospective

Complete on 2026-12-19. `shikigami agent run|behavior|launch` run in the front door's
process; `shikigami local` is grouped, gives `grants` and `runs` their verbs while keeping
every earlier spelling, and leaves the three hooks to `shikigami-local`, where they still
parse but are hidden. Every command of both planes answers `--help` (FRIC-117 resolved),
proven by a test that walks the parser, so a later command is covered without editing it.
Help follows the terminal's width between 80 and 120 columns and is the pinned 80-column
text when piped.

The hard part was keeping the API baseline honest: four goldens had pinned the wrong help
for years, and their correction reads like a removal. The surface stays provisional until
the plans that follow settle the remaining wording (plan 153). Friction: FRIC-117 resolved; FRIC-153 (the `keiro-gate` behaviour above, one rerun) logged and
accepted.


## Context and Orientation

The `shikigami` command is a *front door*: a small executable whose first word, a *plane*,
selects a *route*. A *native* route runs a parser linked into the front door; an *external*
route replaces the process with another executable. It was built by
`docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md`,
which must be complete before this plan starts. The pieces this plan touches:

- `shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs` holds `stockFrontDoor`, the
  table. Its `local` entry is a `Native` route over `localRoleInfo`. Its `agent` entry is a
  `Group` of three `External` routes to `shikigami-agent-run`, `shikigami-run-behavior` and
  `shikigami-agent-launch`.
- `shikigami-agent/src/Shikigami/Agent/Command.hs` defines the three role parsers:
  `localRoleInfo` (the local plane), `agentRunRoleInfo` and `runBehaviorRoleInfo`. The
  local parser is `subparser (newRoutine <> runRoutineCommand <> runsCommand <> doctor <>
  up) <|> (runLocal <$> subparser (approvals <> grant <> revoke <> ledger <> tools <> mcp <>
  gate <> mcpBridge <> toolAttempt <> playbook))`. The second half produces a `LocalCommand`
  value, defined in `shikigami-agent/src/Shikigami/Agent/Command/Local.hs`, which `runLocal`
  interprets.
- `shikigami-agent/src/Shikigami/Agent/Command/Launch.hs` defines `runLaunch`, the whole
  `main` of `shikigami-agent-launch`, with its own parser `launchParserInfo`.
- `shikigami-core/src/Shikigami/App/Role.hs` exports `runRoleAs :: ProgramName -> [String]
  -> RoleInfo -> IO ()`, and `shikigami-core/src/Shikigami/App/Cli.hs` exports
  `execParserAs` and `helpPrefs :: PrefsMod -> IO ParserPrefs`. `helpPrefs` currently
  returns plain preferences; it is the single place every Shikigami parser gets its
  preferences from, so adding the terminal width here reaches all of them.

Three of the local commands are *hooks*: programs other software calls, not a person.
`gate` is the command Claude Code runs before each tool call of a governed coding agent;
`mcp-bridge` is the MCP server a governed session starts; `tool-attempt` runs one declared
command for a durable step. The code that starts them finds the `shikigami-local`
executable through `gateExecutable` in
`shikigami-core/local-host/Shikigami/Trust/LocalOperator/Host.hs`.

Two things in optparse-applicative, the parsing library, matter here. A command built with
`command name (info parser ...)` answers `--help` only if `parser` includes `<**> helper`;
`hsubparser` adds it automatically and `subparser` does not, which is the cause of
FRIC-117. And `commandGroup "Title"` on a `subparser` replaces the "Available commands"
heading for that subparser's commands, while `parserOptionGroup "Title" parser` does the
same for options; several subparsers joined with `<|>` give several headed groups.

The friction entry this plan closes is
`docs/friction-log/117-several-shikigami-local-verbs-refuse-help.md` (FRIC-117):
`shikigami-local run`, `new`, `revoke`, `tools`, `mcp` and `playbook` answer `--help` with
"Invalid option" and exit 2.

The API baseline (`docs/architecture/api-baseline.md`) pins help texts. Two provisional
surfaces in `api-baseline/surfaces.dhall` are affected: `cli-shikigami-local`, which runs
`shikigami-local <verb> --help` for the fifteen verb paths in `localVerbs` and compares
with files such as `api-baseline/goldens/cli/shikigami-local.run.txt`; and
`cli-shikigami-agent-run`. A provisional surface may change in a breaking way with a
Decision Log entry in the owning plan and a re-pin
([ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
The baseline tool already reads commands under group headings; plan 148's first milestone
made that change.

`nix/qualification/cohort.json` lists every Hackage package the Nix build may use. A package
not in it cannot be built by Nix. `terminal-size` is not in it.
`tools/qualification/export-cohort.py` regenerates the file, and `docs/dependency-cohort.md`
records each change to it.

Other decisions that bind this plan:
[ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md) (the agent
package stays light; `terminal-size` is not a listener, exporter, queue adapter or stream
client, which are what that record forbids),
[ADR 0040](../adr/0040-response-options-and-foreground-launches-have-separate-authority.md)
and [ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md)
(the foreground launcher keeps its own configuration keys and authority; this plan changes
only how it is reached), and the front-door ADR written by plan 148, which states the
grammar. Find it with `ls docs/adr | grep front-door`.

This plan is the third child of
`docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md`.
`docs/plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md`
attaches completers to arguments of the local parser in its third milestone. If that
milestone has already been done, keep each `completer` modifier on its argument while
reshaping the parser, and attach `routineAgentCompleter` to the `AGENT` argument of the new
`grants add`.


## Plan of Work

### Milestone 1: the agent plane runs in process

In `shikigami-agent/src/Shikigami/Agent/Command/Launch.hs`, add
`runLaunchAs :: ProgramName -> [String] -> IO ()` holding the body of `runLaunch` with its
parse step replaced by `execParserAs name` over `helpPrefs`, and express `runLaunch` through
it (resolve the name with the default `shikigami-agent-launch`, read the arguments).

In `shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs`, change the three children of
`agent` from `External` to `Native`: `run` calls `runRoleAs name arguments
agentRunRoleInfo`, `behavior` calls it with `runBehaviorRoleInfo`, `launch` calls
`runLaunchAs`. The three separate executables keep their stanzas and keep working;
`docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md`
retires two of them.

`shikigami-agent-launch` is still found and started by name when Shikigami launches a
coding agent. That path is unchanged.

Process tests in `shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`, run with an empty
`SHIKIGAMI_LIBEXEC` and a `PATH` that contains no Shikigami executable other than the front
door: `shikigami agent run --help`, `shikigami agent behavior --help` and
`shikigami agent launch --help` each exit 0 and start `Usage: shikigami agent`. With the
environment cleared of database and provider variables, `shikigami agent behavior
--check-config` has the same exit status and output as `shikigami-run-behavior
--check-config`, and `shikigami agent run --check-config` the same as `shikigami-agent-run
--check-config`; this shows each native route applies its own role's configuration
requirements. (Both need `--agent x`: without it the parse fails first, and the two usage
texts differ only in the program name.)

### Milestone 2: help on every command, and the hooks apart

In `shikigami-agent/src/Shikigami/Agent/Command.hs`, split the local parser into two named
values:

```haskell
-- | What a person types after `shikigami local`.
localOperatorCommands :: Parser (AppConfig -> IO ())

-- | What other programs call: gate, mcp-bridge, tool-attempt.
localHookCommands :: Parser (AppConfig -> IO ())
```

and two roles: `localRoleInfo`, whose parser is `localOperatorCommands <|>
localHookCommands` with the hook subparser marked `internal` so it does not appear in help,
and `localPlaneRoleInfo`, whose parser is `localOperatorCommands` alone. Both use
`LocalRole` and the binary name `shikigami-local`. `shikigami-agent/app/local/Main.hs` keeps
using `localRoleInfo`. Change the `local` route in `stockFrontDoor` to `localPlaneRoleInfo`.
Add `localPlaneRoleInfo` to `agentRoles` so the existing parser tests cover it.

Give every command `--help`: build each command's `info` from `parser <**> helper`, or
build each subparser with `hsubparser`. Apply the same to the two agent parsers' nested
commands if any lacks it. `approvals` has a default action when no subcommand is given;
keep that, and make `approvals --help` print the help for `approvals`, not for the root.

Tests in `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs`: for every command path of
`localPlaneRoleInfo`, `agentRunRoleInfo` and `runBehaviorRoleInfo`, parsing `<path> --help`
with `execParserPure` yields a help request that exits 0, never a parse error. Derive the
list of paths by walking the parser, so a command added later is covered without editing
the test; if walking the parser proves impractical, keep an explicit list and add a test
that fails when the root help names a command absent from the list. Also: the help of
`localPlaneRoleInfo` contains none of `gate`, `mcp-bridge`, `tool-attempt`; the help of
`localRoleInfo` contains none of them either; `localRoleInfo` still parses `gate
tools.json`; `localPlaneRoleInfo` refuses it.

### Milestone 3: objects with verbs, and grouped help

Add these spellings to `localOperatorCommands`, each producing the same value as the
spelling beside it:

- `grants` and `grants list` list every stored grant, as bare `approvals` does today
  (`ShowApprovals`). `grants add AGENT [--in DIR|mori://…] [--placement …] [--site …]` is
  `grant`. `grants revoke DIGEST` is `revoke`.
- `runs list [--limit N] [--agent NAME] [--after CURSOR] [--json]` is `runs` with no id.
  `runs show RUN-ID [--json]` is `runs RUN-ID`. Bare `runs` and `runs RUN-ID` keep working;
  a run id is a UUID, so it cannot be mistaken for `list` or `show`.

`approvals pending` and `approvals resolve` already have this shape and do not change.

Group the root of `shikigami local --help` with `commandGroup`, one `subparser` per group,
in this order:

```text
Routine agents
  run          new          up           doctor
Runs and record
  runs         ledger
Authority
  grants       approvals
Declared tools
  tools        mcp          playbook
Earlier spellings
  grant        revoke
```

Group the options of `agentRunRoleInfo` with `parserOptionGroup`: "Agent" (`--agent`,
`--from-activity`, the payload argument), "Workspace" (`--workspace`, `--site`,
`--no-confirm`), "Recovery" (`--resume`, `--run-id`) and "Output" (`--json`). The
"Configuration" and "Diagnostics" groups that `withConfigOptions` adds stay as they are.

Tests: each new spelling and its earlier spelling parse successfully and, where the parsed
value is a comparable data type (`LocalCommand`, `RunsQuery`), to equal values; the root
help lists the five group titles in order; `grants add` with an empty agent name is refused
with the same message as `grant`.

Update `docs/user/cli.md`, `docs/user/routine-agents.md` and `docs/user/local-operator.md`
where they show a local command, to use `shikigami local …` with the new spellings for
grants and runs.

### Milestone 4: terminal width, and the baseline

Add `terminal-size` to the main library of `shikigami-core/shikigami-core.cabal` and
implement the width in `helpPrefs` in `shikigami-core/src/Shikigami/App/Cli.hs`:

```haskell
-- | Widest help an automatically detected terminal gets.
maxAutoColumns :: Int
maxAutoColumns = 120

-- | Preferences for every Shikigami parser. When standard output is a
-- terminal whose width is known, help is laid out to that width, at least 80
-- and at most 'maxAutoColumns'. Otherwise the layout is optparse's default of
-- 80 columns, so piped help is the same bytes on every machine.
helpPrefs :: PrefsMod -> IO ParserPrefs
helpPrefs modifiers = do
  terminal <- hIsTerminalDevice stdout
  window <- if terminal then Terminal.size else pure Nothing
  pure (prefs (modifiers <> foldMap (columns . clamp . Terminal.width) window))
  where
    clamp = max 80 . min maxAutoColumns
```

Regenerate `nix/qualification/cohort.json` with `tools/qualification/export-cohort.py` as
`docs/dependency-cohort.md` describes, confirm the diff adds only the `terminal-size`
package and its mention in `shikigami-core`'s dependencies, and add a dated section to
`docs/dependency-cohort.md` naming the package, its version and this plan.

Re-pin the baseline. Add `[ "grants" ]`, `[ "grants", "add" ]`, `[ "grants", "revoke" ]`,
`[ "runs", "list" ]` and `[ "runs", "show" ]` to `localVerbs` in
`api-baseline/surfaces.dhall`. Run `just api-baseline --only cli-shikigami-local`. Expect
the root to be `BREAKING` because `gate`, `mcp-bridge` and `tool-attempt` are no longer
listed; expect the six verbs FRIC-117 names to be `CHANGED` if their help now prints where
a refusal was pinned; expect the new verbs to have no pinned text. That breaking finding is
the deliberate change the last Decision Log entry of this plan records, which is the entry
a breaking change to a provisional surface requires. Then run
`just api-baseline-pin cli-shikigami-local`, review the diff of
`api-baseline/goldens/cli/shikigami-local*.txt`, and commit it.

`cli-shikigami-agent-run` pins `shikigami-agent-run --help`. The option groups change its
text but remove no option, so expect `CHANGED`; re-pin it and review the diff.

Mark FRIC-117 resolved with
`bun agents/skills/exec-plan/record-friction.ts update`, following
`agents/skills/exec-plan/FRICTION.md`.


## Concrete Steps

All commands run from the repository root inside the development shell.

```bash
cabal build exe:shikigami exe:shikigami-local exe:shikigami-agent-run exe:shikigami-run-behavior exe:shikigami-agent-launch
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
cabal test shikigami-agent-test --test-options='-p /Command/'
cabal test shikigami-agent-test --test-options='-p /FrontDoor/'
cabal test shikigami-core-test --test-options='-p /Cli/'
just haskell-conventions
```

For Milestone 4:

```bash
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-agent-run exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just api-baseline --only cli-shikigami-local --only cli-shikigami-agent-run
just api-baseline-pin cli-shikigami-local
just api-baseline-pin cli-shikigami-agent-run
git diff --stat api-baseline/
just api-baseline
nix build .#shikigami-local
```

The Nix build proves the cohort export; it is slow when cold, so start it in the
background.

Commits follow Conventional Commits with these trailers:

```text
feat(cli): give the local plane objects, verbs and grouped help

MasterPlan: docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md
ExecPlan: docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md
Intention: intention_01ma0nnrazeeztqwe92m5fbdqm
```


## Validation and Acceptance

Help everywhere, which fails before this plan:

```console
$ shikigami local run --help; echo "exit $?"
Usage: shikigami local run AGENT [TASK…] [--in DIR|mori://…] [--no-confirm]

  Run a routine agent in this repository under the local-operator tier
...
exit 0
```

The grouped root, with no hook command in it:

```console
$ shikigami local --help
Usage: shikigami local COMMAND ...

  Routine agents on this machine, under your own authority

Routine agents
  run                      Run a routine agent in this repository under the
                           local-operator tier
  new                      Write a routine agent's declaration and skill under
                           ~/.config/shikigami/agents
  up                       Run scheduled routine agents on this machine ...
  doctor                   Check every prerequisite of routine agents; each
                           failure names its fix

Runs and record
  runs                     List recent runs, or show one run
  ledger                   Print the action record, oldest first

Authority
  grants                   List, add and revoke confirmations of a declaration
  approvals                Asks waiting in the local approval inbox
...
$ shikigami local --help | grep -c -E '^  (gate|mcp-bridge|tool-attempt) '
0
```

Old and new spellings agree. With no stored grant, both print the same thing:

```console
$ diff <(shikigami local approvals 2>&1) <(shikigami local grants list 2>&1)
$ shikigami local grant "" 2>&1 | diff - <(shikigami local grants add "" 2>&1)
```

Both print nothing.

The agent plane needs no sibling executable:

```console
$ env -i HOME="$HOME" "$PWD/build/cli-bin/shikigami" agent behavior --help | head -1
Usage: shikigami agent behavior --agent FILE ...
```

Width follows the terminal and piping is stable. In a terminal 100 columns wide the longest
line of `shikigami local --help` is at most 100 characters, and at 200 columns at most 120.
Piped, the output is the same bytes whatever the terminal:

```console
$ shikigami local --help | awk '{ if (length($0) > n) n = length($0) } END { print n <= 80 }'
1
```

The terminal case cannot be observed through a pipe. Observe it by resizing a real
terminal, or with `script -q /dev/null sh -c 'stty cols 100; shikigami local --help'`, and
record the longest line in Progress.

Required acceptance: the three test commands pass; `just api-baseline` is clean after the
two re-pins; the goldens' diff shows the three hook commands leaving the root help and no
operator command or option removed; `nix build .#shikigami-local` succeeds; FRIC-117 is
marked resolved.


## Idempotence and Recovery

Every step can be repeated. If the cohort export changes more than the `terminal-size`
entry, discard it with `git checkout -- nix/qualification/cohort.json`, find what else
moved (a dependency resolved differently is the usual cause) and export again from a clean
solve. A re-pin made over an unintended change is undone with
`git checkout -- api-baseline/goldens/cli`.

The hook commands must keep parsing in `shikigami-local` at every commit: a coding agent
launched before an upgrade calls `shikigami-local gate` by absolute path for as long as its
session lasts.

Nothing here changes stored data, a database schema or a workflow body.


## Interfaces and Dependencies

Libraries: `optparse-applicative` 0.19.0.0 (`hsubparser`, `helper`, `commandGroup`,
`parserOptionGroup`, `internal`, `columns`), and one new package, `terminal-size`
(`System.Console.Terminal.Size.size`), which enters `nix/qualification/cohort.json`.

At the end of this plan: `Shikigami.Agent.Command` exports `localPlaneRoleInfo`,
`localOperatorCommands` and `localHookCommands` beside the existing role values;
`Shikigami.Agent.Command.Launch` exports `runLaunchAs`; `Shikigami.App.Cli.helpPrefs`
applies the terminal width and exports `maxAutoColumns`.

Prerequisite: plan 148 complete, including its first milestone (the baseline tool reads
grouped command sections). Consumers:
`docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md` gets
the terminal width through `helpPrefs` without any change of its own;
`docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md`
retires `shikigami-agent-run` and `shikigami-run-behavior` once this plan has made their
commands native;
`docs/plans/153-give-each-distribution-the-same-front-door.md` reuses the native agent
route with each distribution's packs.
