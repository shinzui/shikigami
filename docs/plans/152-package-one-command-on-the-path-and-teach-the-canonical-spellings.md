---
id: 152
slug: package-one-command-on-the-path-and-teach-the-canonical-spellings
title: "Package one command on the path and teach the canonical spellings"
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
      at: 2026-12-20T07:22:22Z
      mode: "implement"
      note: "Implementing milestones"
---

# Package one command on the path and teach the canonical spellings

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

The earlier plans of this initiative made every Shikigami command reachable as
`shikigami <plane> ...`, with Tab completion. But a person who installs Shikigami still
gets a directory of separately named executables, the documents still teach those names,
and two executables that the `shikigami` command now replaces completely are still built.

After this plan, installing Shikigami with Nix puts one command for people on `PATH`,
`shikigami`, with its bash, zsh and fish completion installed and working in a new shell
without any setup. The user and operations documents show one spelling for each command,
the `shikigami <plane> ...` one, and a test keeps a retired name from coming back into
them. `shikigami-agent-run` and `shikigami-run-behavior` no longer exist as executables;
`shikigami agent run` and `shikigami agent behavior` are what they were.


## Progress

- [x] M1. `nix build .#shikigami-local` yields a `bin/` holding only `shikigami`, with the
      three completion scripts under `share/`, and the install check passes. (2026-12-20)
      Built from commit 4562c32c (M1 and M3 together): the package and
      `checks.aarch64-darwin.shikigami-local-install` both exit 0; `bin/` is `shikigami`,
      each completion directory holds only its `shikigami` script, and the installed bash
      script offers `run` and `runs` for `shikigami local r`.
- [x] M2. The user and operations documents and the README use the plane spellings, the
      documentation bundles validate, and a test fails on a retired name. (2026-12-19)
      `docs/user/cli.md` is the command tree, with "Daemons", "Distributions" and "Earlier
      names"; 19 user concepts, 25 capabilities, the operations pages, the architecture pages
      that name commands and `README.md` were swept. `Shikigami.App.CliDocumentationSpec`
      (3 cases) passes. The hints the commands print, which the documents quote, were moved
      to the plane spellings too, and the OpenAPI client campaign now starts
      `shikigami agent run`; its suite passes.
- [x] M3. `shikigami-agent-run` and `shikigami-run-behavior` are removed, every caller in
      the repository uses the front door, and `just api-baseline` is clean after the
      provisional surface is re-pointed. (2026-12-19) The new
      `shikigami.agent.run.txt` golden differs from the deleted one only in its usage line;
      the cohort diff removes only the two `exe:` entries; `just api-baseline` is clean on
      all 24 surfaces; the agent, campaign and core CLI suites pass. `tests/cli/contracts.py`
      still stops at the earlier `watchdog inspect --help` check, a pack-only verb.


## Surprises & Discoveries

- The documents quote program output, and that output named the executables: the resume
  hint `then: shikigami-agent-run --agent … --resume`, the grant refusal's
  `shikigami-local grant <DECLARATION> --in …`, the record summary's
  `shikigami-local ledger --run …`, the runs footer and `up`'s skip line. A sweep that left
  quoted output alone would have kept `shikigami-agent-run` in `docs/user` and failed the
  new test, so the hints changed in Milestone 2 rather than Milestone 3.
  Evidence: `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs` and
  `shikigami-core/test/Shikigami/LocalOperatorSpec.hs` assert the new hints.

- Linking the runtime's whole `share/` into the installed package, as the plan first said,
  also installed completion scripts for `shikigami-server`, `shikigami-worker`,
  `shikigami-scheduler` and the two retiring executables, none of which are on `PATH`
  there. The package now links only `shikigami`'s three scripts and `share/shikigami`, and
  the install check requires each completion directory to hold that one file.

- The front-door parity test compared `shikigami agent run --check-config` with the
  standalone binary's output. With the binary gone, it now checks each command's own role:
  `behavior` needs nothing (exit 0), and `run` reports
  `shikigami agent run: database.connection_string is required ...` with exit 4.

- Errors and hints of the local plane still said `shikigami-local: ...` and
  `create it with: shikigami-local new ...` when typed as `shikigami local`. `runRoleAs`
  now runs a role's action under `withProgName` with the invoked name, the local commands'
  error helpers read `getProgName`, and the hints a person acts on (`new`, `doctor`,
  `mcp`, `schema upgrade`) use the plane spelling. `shikigami local run nope` now prints
  `shikigami local: no routine agent nope ...; create it with: shikigami local new nope`,
  and the standalone executable still prints `shikigami-local:`. The playbook step's
  recorded `check` field keeps its text, since it is part of a run's journaled result.

- With a Nix build compiling beside it, 30 database-backed `shikigami-workers-test` cases
  timed out; each passes alone (`-j1`). This is the same load sensitivity seen with
  `TypeSafeDecisionSpec` under plan 149, not a regression.


## Decision Log

- Decision: The Nix runtime derivation keeps every executable in its `bin/`; only the
  user-facing packages change, and they expose `shikigami` alone.
  Rationale: the Linux qualification fixtures, the machine image and the workspace
  supervisor refer to executables by their path inside the runtime. The user-facing
  packages are symbolic-link farms over the runtime, so what a person sees on `PATH` can
  change without moving a file. The front door finds each plane binary beside its own real
  executable inside the runtime.
  Date: 2026-12-16

- Decision: `packages.shikigami-local` becomes the same package as `packages.shikigami`.
  Rationale: both are now "the `shikigami` command". The runtime already contains every
  plane binary, so a bundle can no longer be distinguished by what it leaves out. The
  attribute stays so existing flake references keep working.
  Date: 2026-12-16

- Decision: Milestone 3, the retirement, is last and may be deferred without affecting the
  first two milestones.
  Rationale: `tools/openapi-client-campaign` starts `shikigami-agent-run` as a process, so
  retiring it changes a working tool. Everything else in this plan is valuable without it.
  Date: 2026-12-16

- Decision: Historical records are not rewritten.
  Rationale: files under `docs/plans/`, `docs/masterplans/`, `docs/evidence/`,
  `docs/friction-log/`, `docs/reviews/` and `docs/adr/` describe what was true when they
  were written. Only living documents are swept.
  Date: 2026-12-16

- Decision: The provisional surface `cli-shikigami-agent-run` pins
  `shikigami agent run --help` from Milestone 3 on, and the `shikigami-agent-run`
  executable is removed.
  Rationale: the command is unchanged and is reached through the front door. The pack
  distributions' own agent-run executables are separate programs and are handled by
  `docs/plans/153-give-each-distribution-the-same-front-door.md`.
  Date: 2026-12-16


- Decision: The printed hints a person acts on use the plane spellings from Milestone 2:
  `shikigami local grants add`, `shikigami local ledger`, `shikigami local runs list`,
  `shikigami local approvals …` and `shikigami agent run … --resume`. The configuration
  diagnostics' prefix (`roleBinary`) and the remaining labels stay for Milestone 3.
  Rationale: the documents quote these lines; changing both together keeps every quoted
  transcript true. The machine distribution's resume hint names the stock command, as it
  did before; `docs/plans/153-give-each-distribution-the-same-front-door.md` gives that
  distribution its own front door.
  Date: 2026-12-19

- Decision: `docs/user/log.md` is exempt from the retired-name test, beside the "Earlier
  names" section of the CLI reference.
  Rationale: the log records what each change said when it was made, like the historical
  directories that are not swept.
  Date: 2026-12-19

- Decision: The OpenAPI client campaign moved to `shikigami agent run` in Milestone 2.
  Rationale: its operations page builds and puts the executable it starts on `PATH`; the
  page cannot name the plane spelling while the tool starts the other. The move is the
  first step of Milestone 3 and does not depend on the removal.
  Date: 2026-12-19


## Outcomes & Retrospective

A person installs one command (2026-12-20). `nix profile add .#shikigami` puts `shikigami`
alone on `PATH` with its bash, zsh and fish completion; the runtime keeps every other
executable for the front door to find, so the Linux fixtures and the machine image were not
touched. The documents teach the plane spellings, organized as the command tree, and
`CliDocumentationSpec` keeps the two retired names out of them. `shikigami-agent-run` and
`shikigami-run-behavior` are gone; the campaign tool, the baseline surface and the tests
use `shikigami agent run`.

What the plan did not foresee: the documents quote program output, so the hints the
programs print had to change with them (Milestone 2, not 3), and an error printed under
`shikigami local` still named `shikigami-local` until roles ran their action under the
invoked name. Linking the runtime's whole `share/` would have installed completion for
commands not on `PATH`. No friction entry was recorded under this plan; the database
suites' sensitivity to parallel load met here is FRIC-145 and FRIC-148.

## Context and Orientation

The `shikigami` command is a *front door*: a small executable in the `shikigami-agent`
package whose first word, a *plane* (`local`, `agent`, `admin`, `api`, `db`), selects a
*route*. The local and agent planes run inside the front door. The others replace the
process with a *plane binary*: `shikigami-admin`, `shikigami-client`, `shikigami-migrate`.
The front door finds a plane binary with `locateExecutable` in
`shikigami-core/src/Shikigami/App/Cli.hs`, which looks in an explicit environment
variable, then the directory named by `SHIKIGAMI_LIBEXEC`, then `../libexec/shikigami`
relative to the running executable, then the running executable's own directory, then
`PATH`.

This plan requires four earlier plans to be complete:

- `docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md`
  built the front door and renamed the administration executable to `shikigami-admin`.
- `docs/plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md`
  added `shikigami completions bash|zsh|fish`; the built-in options
  `--bash-completion-script`, `--zsh-completion-script` and `--fish-completion-script` of
  `shikigami` print the same scripts.
- `docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md` made
  `shikigami agent run`, `shikigami agent behavior` and `shikigami agent launch` run inside
  the front door, and added `shikigami local grants ...` and `shikigami local runs
  list|show`.
- `docs/plans/151-align-the-admin-api-and-db-planes-on-one-object-and-verb-grammar.md`
  added `shikigami admin runs enqueue`, `shikigami admin approvals resolve`,
  `shikigami admin agents validate` and `shikigami admin agents render-lifecycle`.

The Nix packaging has two layers.

`nix/qualification-package.nix` builds the *runtime*: one derivation that compiles the
workspace from a frozen dependency set and copies a fixed list of executables into
`$out/bin`. It wraps some of them with environment defaults (`SHIKIGAMI_SCHEMA` for the
commands that scaffold a routine agent, `shikigami_core_datadir` for those that read the
topology file) and, for each executable except a few daemons and helpers, writes three
completion scripts into `$out/share/bash-completion/completions/`,
`$out/share/zsh/site-functions/` and `$out/share/fish/vendor_completions.d/` by calling the
executable's built-in script options. `nix/qualification/cohort.json` lists the components
of each package and is regenerated by `tools/qualification/export-cohort.py`;
`docs/dependency-cohort.md` records each change.

`flake.module.nix` defines the *user-facing packages* over the runtime. `role binary` makes
a package whose `bin/` holds a link to one runtime executable (and, for `shikigami`, also
`shikigami-agent-launch`) and whose `share` is the runtime's. `localOperator` makes
`packages.shikigami-local`: links to `shikigami-local`, `shikigami-agent-run`,
`shikigami-agent-launch` and `shikigami-migrate`. `packages.default` is `role "shikigami"`.
`checks.shikigami-local-install` puts the local-operator package on `PATH` in an unrelated
Git repository and runs each executable's `--version`, `shikigami-migrate plan` and
`shikigami-local new install-smoke`.

The executables to retire are two stanzas in `shikigami-agent/shikigami-agent.cabal`,
`executable shikigami-agent-run` (`app/agent-run/Main.hs`) and `executable
shikigami-run-behavior` (`app/run-behavior/Main.hs`). Each `Main.hs` is
`runRole` over a `RoleInfo` from `shikigami-agent/src/Shikigami/Agent/Command.hs`
(`agentRunRoleInfo`, `runBehaviorRoleInfo`), whose `binaryName` field holds the installed
name. `roleBinary` in `shikigami-core/src/Shikigami/App/Config.hs` maps each configuration
role to an installed name for diagnostics. Callers of the two executables inside the
repository (the first command under Concrete Steps for Milestone 3 lists them) are: `tests/cli/contracts.py`, `tools/openapi-client-campaign/` (its Cabal file's
`build-tool-depends`, `src/Campaign/Sweep.hs`, which starts `shikigami-agent-run`, and
`test/Main.hs`, which stands in for it), `nix/qualification-package.nix`,
`nix/qualification/cohort.json`, `flake.module.nix` and a comment in the `Justfile`. About
twenty-four source and test files in the seven packages mention the names in messages and
comments. The pack distributions' own executables (`kikan-shikigami-agent-run`,
`shikigami-machine-agent-run`, `shikigami-examples-agent-run`) are different programs and
are not retired here.

The API baseline (`docs/architecture/api-baseline.md`) pins help texts in
`api-baseline/surfaces.dhall`. The provisional surface `cli-shikigami-agent-run` runs
`shikigami-agent-run --help`. A provisional surface may change in a breaking way with a
Decision Log entry in the owning plan and a re-pin
([ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).

The documents. `docs/user/` is an OKF bundle (a directory of Markdown concepts with
frontmatter, an `index.md` and a `log.md`) checked by `just user-docs-validate`, which runs
`okf validate docs/user --strict --profile docs/user/profile.dhall --profile-enforce
--log-enforce`; `just user-docs-index` regenerates its catalog. A concept whose
`timestamp` advances needs a log entry (`okf log add`). `docs/capabilities/` and
`docs/use-cases/` are bundles with their own `just` recipes. `docs/operations/` and
`docs/architecture/` are plain Markdown. Counted with `grep -rlE`, the names to sweep
appear in this many living files across `docs/user`, `docs/operations`,
`docs/architecture`, `docs/capabilities`, `docs/use-cases` and `README.md`:
`shikigami-agent-run` 21, `shikigami-local` 21, `shikigami-client` 13,
`shikigami-run-behavior` 10, `shikigami-migrate` 10, and a top-level administration
spelling such as `shikigami validate` 33. `docs/user/cli.md` is the command reference, 608
lines, one section per executable.

Decisions that bind this plan:
[ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md) (the agent
package's executables; this plan amends its list),
[ADR 0039](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md) (the
deployment roles share the frozen runtime build),
[ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md),
and the front-door ADR written by plan 148 (find it with `ls docs/adr | grep front-door`).
`AGENTS.md` asks for Haskell for new tests and for Apple containers when a Linux build is
needed on this Mac.

This plan is the fifth child of
`docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md`.


## Plan of Work

### Milestone 1: one command on the path

In `nix/qualification-package.nix`, the loop that copies executables ends with a `case`
that skips completion scripts for a few names and generates them for the rest. Add
`shikigami-admin`, `shikigami-client`, `shikigami-migrate`, `shikigami-local` and
`shikigami-agent-launch` to the names it skips. The front door's script covers every plane,
and a script per plane binary would register a completion for a name a person no longer
types. Leave the other names alone: the daemons and the pack executables keep theirs. Keep
the executable list and the wrapping as they are.

In `flake.module.nix`, add a derivation for the command a person installs:

```nix
cli = pkgs.runCommand "shikigami" { } ''
  mkdir -p "$out/bin"
  ln -s ${runtime}/bin/shikigami "$out/bin/shikigami"
  ln -s ${runtime}/share "$out/share"
'';
```

This is what `role "shikigami"` produces once its special case is removed; define `cli` as
that if it reads better. Set `packages.default` (which is set with `lib.mkForce` today;
keep that), `packages.shikigami` and `packages.shikigami-local` to `cli`.
Leave the role packages for the daemons (`shikigami-server`, `shikigami-worker`,
`shikigami-scheduler`, `shikigami-workspace-supervisor`), for `shikigami-migrate`, for the
helpers (`shikigami-agent-launch`, `shikigami-workspace-collector`) and
`shikigami-runtime` unchanged: a deployment that runs migrations alone still has a package
for it. Remove the `localOperator` binding and the special case in `role` that added
`shikigami-agent-launch` to the `shikigami` package; the install check refers to
`localOperator` and is rewritten below.

The front door in the runtime is a wrapper script that runs the real executable by its
absolute path inside `${runtime}/bin`, so the real executable's own directory holds every
plane binary and helper. That is the "running executable's own directory" step of
`locateExecutable`; no `libexec` directory is needed in these packages.

Rewrite `checks.shikigami-local-install` for the new shape:

```nix
checks.shikigami-local-install = pkgs.runCommand "shikigami-local-install" { nativeBuildInputs = [ pkgs.git pkgs.bash ]; } ''
  export XDG_CONFIG_HOME="$TMPDIR/config"
  export PATH="${cli}/bin:$PATH"
  export GHCRTS=-N2
  unset SHIKIGAMI_SCHEMA
  test "$(ls ${cli}/bin)" = shikigami
  git init -q "$TMPDIR/unrelated"
  cd "$TMPDIR/unrelated"
  shikigami --version
  shikigami version
  shikigami db plan > migration-plan
  grep -F 'shikigami depends=' migration-plan
  shikigami local new install-smoke
  schema="${runtime}/share/shikigami/schema"
  grep -Fx "let R = $schema/Routine.dhall" "$XDG_CONFIG_HOME/shikigami/agents/install-smoke.dhall"
  test -f "$XDG_CONFIG_HOME/shikigami/agents/skills/install-smoke/SKILL.md"
  bash -c 'source ${cli}/share/bash-completion/completions/shikigami
           COMP_WORDS=(shikigami local run inst); COMP_CWORD=3; _shikigami_completions
           test "''${COMPREPLY[0]}" = install-smoke'
  touch "$out"
'';
```

`GHCRTS` is used instead of `+RTS -N2 -RTS` on each command line because options written
on the command line are consumed by the front door and do not reach a plane binary it
executes. The current check also scaffolds a second agent with `SHIKIGAMI_SCHEMA` set
explicitly and greps the schema path it wrote; keep that case, spelled
`shikigami local new custom-schema`.

Add a "Installing" subsection to `docs/user/getting-started.md`: installing the package
gives the `shikigami` command and its completion; for a shell that does not load Nix
profile completions automatically, the one line from `shikigami completions <shell>`.

### Milestone 2: the documents

Rewrite `docs/user/cli.md` so its structure is the command tree: an opening section on the
`shikigami` command, the planes and completion; then one section per plane, `local`,
`agent`, `admin`, `api`, `db`, each listing its objects and verbs with the content of
today's per-executable sections moved under them; then "Daemons", for `shikigami-server`,
`shikigami-worker`, `shikigami-scheduler` and `shikigami-workspace-supervisor`, which are
named in unit files and are not planes; then "Distributions", for the `kikan-shikigami`
sections; then "Earlier names", a short table mapping each earlier spelling to its plane
spelling and saying which still work (`shikigami-local`, `shikigami-client`,
`shikigami-migrate` and the top-level administration spellings do; `shikigami-agent-run`
and `shikigami-run-behavior` are removed in this plan's third milestone). Keep every fact
the sections state today; this is a reorganization.

Sweep the other living documents. For each file under `docs/user`, `docs/operations`,
`docs/architecture`, `docs/capabilities`, `docs/use-cases` and for `README.md`, replace a
command a person types with its plane spelling:

```text
shikigami-local <verb>          shikigami local <verb>
shikigami-agent-run ...         shikigami agent run ...
shikigami-run-behavior ...      shikigami agent behavior ...
shikigami-agent-launch ...      shikigami agent launch ...   (when a person runs it)
shikigami-client <verb>         shikigami api <verb>
shikigami-migrate <verb>        shikigami db <verb>
shikigami <admin verb>          shikigami admin <admin verb>
shikigami enqueue-run           shikigami admin runs enqueue
shikigami resolve-approval      shikigami admin approvals resolve
shikigami validate              shikigami admin agents validate
shikigami render-lifecycle      shikigami admin agents render-lifecycle
shikigami-local grant|revoke    shikigami local grants add|revoke
```

Leave a name as it is where the text is about the executable itself: a package table, a
unit file, an environment variable such as `SHIKIGAMI_LOCAL`, the helper lookup, a Cabal
target such as `cabal run shikigami-migrate`, or a `just` recipe. Do not touch the
historical directories named in the Decision Log.

After editing a bundle, advance the `timestamp` of each changed concept, add the log entry
its profile requires, and run the bundle's recipes: `just user-docs-validate` and
`just user-docs-index`, `just capabilities-validate` and `just capabilities-index`,
`just use-cases-validate` and `just use-cases-index`.

Update `docs/architecture/packages.md`: the paragraph "Two ways to use Shikigami", the row
for `shikigami-agent`, and any list of executables.

Add a test that keeps the documents from drifting back. Create
`shikigami-core/test/Shikigami/App/CliDocumentationSpec.hs`, in the `shikigami-core-test`
suite, beside `shikigami-core/test/Shikigami/KernelBoundarySpec.hs`, which already reads
files under `docs/`. It reads every `.md` file under `docs/user` and `docs/operations` and
`README.md`, and fails, naming the file and line, when a line outside the "Earlier names"
section of `docs/user/cli.md` contains `shikigami-agent-run` or `shikigami-run-behavior`
not immediately preceded by a letter or a hyphen (so `kikan-shikigami-agent-run` is
allowed). Keep the rule that narrow: it guards the two removed names, which would send a
reader to a command that does not exist.

### Milestone 3: retire the two executables

Do this milestone only after Milestones 1 and 2 are accepted.

Move the remaining callers first, so the removal breaks nothing:

- `tools/openapi-client-campaign/src/Campaign/Sweep.hs` starts `shikigami-agent-run`. Make
  it start `shikigami` with `agent` and `run` before its existing arguments. Update the
  messages that name the executable, the stand-in in
  `tools/openapi-client-campaign/test/Main.hs`, and the tool's `build-tool-depends` to
  `shikigami-agent:shikigami`. Run that tool's test suite.
- `tests/cli/contracts.py`: remove the two names from the list of executables it checks.
- Messages and comments in the seven packages that name the executables, such as the
  `requireDatabaseUrl "shikigami-agent-run"` and `composeFlowRegistryOrExit logger
  "shikigami-agent-run"` calls in `shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs`:
  use `shikigami agent run` and `shikigami agent behavior`.

Then remove:

- the two stanzas from `shikigami-agent/shikigami-agent.cabal` and the directories
  `shikigami-agent/app/agent-run` and `shikigami-agent/app/run-behavior`;
- the two names from the executable list in `nix/qualification-package.nix`;
- `exe:shikigami-agent-run` and `exe:shikigami-run-behavior` from the `shikigami-agent`
  components in `nix/qualification/cohort.json`, by running
  `tools/qualification/export-cohort.py` as `docs/dependency-cohort.md` describes and
  confirming the diff touches only that array.

Set `binaryName = "shikigami"` in `agentRunRoleInfoWith` and `runBehaviorRoleInfo`, and the
program label passed to `withConfigOptions` in each, so `shikigami agent run --version`
prints the installed name. `roleBinary` in `shikigami-core/src/Shikigami/App/Config.hs`
supplies the prefix of two configuration diagnostics ("`<name>`: `<key>` is required by this
process ..."). Change `RunBehaviorRole` to `shikigami agent behavior` and `AgentRunRole` to
`shikigami agent run`, and update any test that asserts those messages. Leave the other
roles as they are: `AdminRole` stays `shikigami`, which is still a spelling that reaches
the administration command, and `shikigami-local` and `shikigami-migrate` remain
executables.

Re-point the baseline surface. In `api-baseline/surfaces.dhall`, change
`cli-shikigami-agent-run` to `executable = "shikigami"` and
`verbs = [ [ "agent", "run" ] ]`. Delete `api-baseline/goldens/cli/shikigami-agent-run.txt`,
run `just api-baseline-pin cli-shikigami-agent-run`, and compare the new
`shikigami.agent.run.txt` with the deleted file: apart from the program name in the usage
line they must offer the same options. Update the build command in the comment above the
`api-baseline` recipe in the `Justfile` and in `docs/architecture/api-baseline.md`. The
last entry of this plan's Decision Log is the record that a breaking change to a
provisional surface requires.

Amend the front-door ADR with a dated note that the two executables were retired and why
`shikigami-local` and `shikigami-agent-launch` were not: a running coding agent holds the
path of `shikigami-local` in its hook configuration and is reattached, never relaunched,
and the launcher is started by name.


## Concrete Steps

All commands run from the repository root inside the development shell.

Milestone 1. The runtime build compiles the frozen dependency graph when cold and can take
a long time; start it in the background.

```bash
nix build .#shikigami-local
ls result/bin
ls result/share/bash-completion/completions result/share/zsh/site-functions result/share/fish/vendor_completions.d
nix build .#checks.aarch64-darwin.shikigami-local-install
```

Expected: `ls result/bin` prints `shikigami` and nothing else, and each completion
directory holds a file for `shikigami` and none for `shikigami-admin`, `shikigami-client`,
`shikigami-migrate`, `shikigami-local` or `shikigami-agent-launch`.

Milestone 2:

```bash
just user-docs-validate && just user-docs-index
just capabilities-validate && just capabilities-index
just use-cases-validate && just use-cases-index
cabal test shikigami-core-test --test-options='-p /CliDocumentation/'
grep -rnE '(^|[^-a-z])shikigami-(agent-run|run-behavior)\b' docs/user docs/operations README.md
```

The last command should print only lines from the "Earlier names" section of
`docs/user/cli.md`.

Milestone 3. List the callers to move, then build and test:

```bash
grep -rlE '(^|[^-a-z])shikigami-(agent-run|run-behavior)\b' tests tools nix flake.module.nix Justfile
cabal build all
cabal test shikigami-agent-test
cabal test campaign-test
cabal test shikigami-core-test --test-options='-p /PackageArchitecture/'
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
python3 tests/cli/contracts.py
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just api-baseline-pin cli-shikigami-agent-run
just api-baseline
nix build .#shikigami-local
```

Commits follow Conventional Commits with these trailers:

```text
feat(nix): install the shikigami command alone with its completion

MasterPlan: docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md
ExecPlan: docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md
Intention: intention_01ma0nnrazeeztqwe92m5fbdqm
```


## Validation and Acceptance

A fresh install has one command and working completion. In a new bash session with the
package in the profile:

```console
$ ls result/bin
shikigami
$ result/bin/shikigami version
shikigami               v0.1.0.0 (abc1234)
  admin   shikigami-admin         v0.1.0.0 (abc1234)  /nix/store/...-shikigami-runtime/bin/shikigami-admin
  api     shikigami-client        v0.1.0.0 (abc1234)  /nix/store/...
  db      shikigami-migrate       v0.1.0.0 (abc1234)  /nix/store/...
  helper  shikigami-local         v0.1.0.0 (abc1234)  /nix/store/...
  helper  shikigami-agent-launch  v0.1.0.0 (abc1234)  /nix/store/...
$ bash -c 'source result/share/bash-completion/completions/shikigami; COMP_WORDS=(shikigami local r); COMP_CWORD=2; _shikigami_completions; printf "%s\n" "${COMPREPLY[@]}"'
run
runs
```

Every part reports the same revision, and `shikigami version` exits 0. This is the
cross-plan gate recorded in the MasterPlan's Progress section; check it off there when it
passes.

The documents teach one spelling. `docs/user/cli.md` has a section for each of the five
planes, and following `docs/user/getting-started.md` and `docs/user/routine-agents.md` from
the top uses only `shikigami ...` commands.

After Milestone 3 the removed names are gone and their commands are not:

```console
$ cabal list-bin exe:shikigami-agent-run
Error: ... Unknown target 'exe:shikigami-agent-run'
$ shikigami agent run --help | head -1
Usage: shikigami agent run --agent NAME|FILE ...
$ shikigami agent run --version
shikigami v0.1.0.0 (abc1234)
```

Required acceptance: the Nix build and install check pass; the three bundle validations
pass; the documentation test passes and fails when a line naming `shikigami-agent-run` is
added to a file under `docs/user` (try it, then remove the line); after Milestone 3,
`cabal build all`, the listed test suites and `just api-baseline` pass, and the campaign
tool's tests pass with the front door standing in for the removed executable.


## Idempotence and Recovery

The Nix and documentation steps can be repeated freely. `okf index` and the validations
are idempotent.

Milestone 3 removes files. Commit the caller changes first and the removal second, so the
removal is one commit that `git revert` restores cleanly. If a caller outside this
repository turns out to depend on `shikigami-agent-run`, revert that commit: the front
door's native route does not depend on the stanza, so both can exist together again.

A run that is in flight when a machine is upgraded is unaffected by the retirement: a run
is resumed by `shikigami agent run --resume`, which is the same function, and no stored
record names the removed executable as something to execute.

Nothing here changes stored data, a database schema or a workflow body.


## Interfaces and Dependencies

No new library. Tools: Nix, `okf`, and `tools/qualification/export-cohort.py`.

At the end of this plan: `packages.default`, `packages.shikigami` and
`packages.shikigami-local` are one derivation exposing `bin/shikigami` and the completion
scripts; `shikigami-agent` builds three executables (`shikigami`, `shikigami-local` and
`shikigami-agent-launch`); `Shikigami.App.Config.roleBinary` names `shikigami agent run`
and `shikigami agent behavior` for the two roles whose executables were removed;
`Shikigami.App.CliDocumentationSpec` guards the documents.

Prerequisites: plans 148, 149, 150 and 151 complete. Consumer:
`docs/plans/153-give-each-distribution-the-same-front-door.md` edits the "Distributions"
section this plan creates in `docs/user/cli.md`; it does not depend on this plan and edits
the existing `kikan-shikigami` sections if it runs first.
