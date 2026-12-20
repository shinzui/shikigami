---
id: 149
slug: complete-commands-options-and-names-from-the-shell-through-the-front-door
title: "Complete commands, options and names from the shell through the front door"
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
      at: 2026-12-20T06:26:29Z
      mode: "implement"
      note: "Implementing milestones"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-20T07:02:38Z
      mode: "implement"
      note: "Completed M1-M3"
---

# Complete commands, options and names from the shell through the front door

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

After this plan a person can press Tab anywhere in a `shikigami` command line.
`shikigami lo<Tab>` becomes `shikigami local`, `shikigami local r<Tab>` offers `run` and
`runs`, `shikigami admin runs <Tab>` offers that command's verbs, and
`shikigami local run <Tab>` offers the names of the routine agents the person has written.
In zsh and fish each candidate command and option shows its one-line description.

They turn it on with one line, for example `source <(shikigami completions bash)`, and the
same script covers every plane because it asks the `shikigami` command itself what to offer.
Nothing has to be regenerated when a command is added.

Completion already exists in a weaker form: each Shikigami executable can print a script for
itself through a built-in option, and the Nix runtime installs one per executable. Those
scripts know nothing about the front door's planes, complete no names, and are reachable
only from a Nix install.


## Progress

- [x] M1. The front door answers the completion protocol across native and external routes,
      proven by pure tests and by process tests against stand-in plane binaries. Done
      2026-12-19: 13 new pure cases in `FrontDoorSpec` and 4 process cases pass. Mean cost
      of one request over twenty, on this Mac: 38 ms at the root, 37 ms through the native
      `local` route, 67 ms through the external `admin` route (bounds 150 and 250 ms).
      `tests/cli/contracts.py` stops at the same `watchdog` check as before.
- [x] M2. `shikigami completions bash|zsh|fish` prints a working script; in bash a
      simulated Tab on `shikigami local ru` yields `run` and `runs`. Done 2026-12-19: five
      `CompletionsSpec` cases; process cases show `completions bash` equals
      `--bash-completion-script x`, `bash -n` and `zsh -n` accept the scripts (fish is not
      installed here, so its check skips), and the simulated Tab prints `runs` and `run`.
      An interactive zsh session has not been observed by hand yet.
- [x] M3. Agent names, declaration files, pending approval ids and closed option values
      complete from local files under a deadline, with an opt-in trace, and a new ADR
      records the rules. Done 2026-12-19: nine `CompletersSpec` cases pass, including a
      FIFO, a dangling link and a directory left out without blocking, a listing that
      sleeps five seconds answered empty at the 150 ms deadline, five hundred agents cut
      at two hundred, and the real `shikigami local run ni` offering `nightly-triage` with
      a trace that holds `local` but neither typed word. Over twenty requests through the
      routine-agent completer with fifty agents the mean was 42 ms. In zsh, sourcing the
      script registers `_shikigami` for `shikigami`. ADR 0146 written; DOC-13 has "Shell
      completion".


## Surprises & Discoveries

- The enriched protocol cuts each description at 40 characters by default
  (`--bash-completion-command-desc-length`), so `admin ru` answers
  `runs\tInspect an agent run across its keiro...`, not the whole summary. The front door
  passes those options through unchanged, so a script that wants longer descriptions can ask.
- optparse-applicative lists a parser's commands in its own order, so the native `local`
  route answers `runs` before `run`. Shells sort the candidates they show.
- The development shell's `bash` is built without the `complete` builtin, so sourcing the
  bash script there prints `complete: command not found`; the function still works, and
  `/bin/bash` has the builtin.


## Decision Log

- Decision: A `completions` verb prints the scripts, following
  `mori://shinzui/haskell-jitsurei/docs/cli-shell-completions`, and the three built-in
  optparse script options keep working at the front door by printing the same scripts.
  Rationale: a verb is discoverable from `--help`; the built-in options are hidden. Keeping
  them working preserves the Nix runtime's generation loop and the existing contract test.
  Date: 2026-12-16

- Decision: A completer reads only local files, under a deadline, and uses default
  locations.
  Rationale: Tab must never block, prompt or reach a service. Resolving configuration to
  find an overridden directory would read configuration files on every keypress, and
  [ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md)
  requires discovery to work when a configured file is unreadable or is a FIFO. A person who
  overrides a directory in configuration keeps command and option completion and loses name
  completion.
  Date: 2026-12-16

- Decision: Run ids, MCP server names and anything in the administration and HTTP planes
  beyond commands and options are not completed.
  Rationale: run ids are in PostgreSQL; MCP server names require evaluating a Dhall file,
  which can fetch remote imports; administration names require resolved configuration.
  Date: 2026-12-16

- Decision: Legacy top-level administration verbs are completed when already typed but are
  never offered as candidates.
  Rationale: a person who types `shikigami runs <Tab>` should not be punished, and the root
  should teach only the planes.
  Date: 2026-12-16


- Decision: `CompleteHere` carries `(Text, Text)` candidates rather than `CommandWord`s, and
  the front door also completes `completions`' shells and `version`'s `--json`.
  Rationale: the root offers `--help` and `--version`, which are not command words. Both
  verbs are the front door's own, so no other parser could answer for them.
  Date: 2026-12-19

- Decision: `offlineCompleter` takes the completer's name as its first argument
  (`offlineCompleter :: Text -> CompletionBudget -> (String -> IO [String]) -> Completer`),
  and runs the listing on its own thread, waiting on an `MVar` under `timeout`.
  Rationale: the trace line names the completer; and `timeout` cannot interrupt a thread
  blocked in a file-system call, while a waiting `takeMVar` can be, so the deadline holds
  even when a listing does not return.
  Date: 2026-12-19

- Decision: Completers follow symbolic links with `stat` rather than skipping links.
  Rationale: `stat` reads metadata and opens nothing, so a FIFO is still never opened and a
  dangling link still fails and is skipped, while an agent a person linked into
  `~/.config/shikigami/agents` is offered.
  Date: 2026-12-19

- Decision: The zsh script ends by calling its function when autoloaded from `fpath` and by
  registering it with `compdef` when sourced.
  Rationale: the plan's script only worked from `fpath`; `source <(shikigami completions
  zsh)` would have run the function once at source time and registered nothing.
  Date: 2026-12-19

- Decision: `runFrontDoor` tests for a completion request through a pure `dispatch` in
  `Shikigami.App.Cli.FrontDoor`, so the order (completion before `resolve`) is itself
  tested; `runCompletion` in `Shikigami.App.Cli.FrontDoor.Run` acts on the result.
  Rationale: plan 148 put the runner in `shikigami-core:local-host`; keeping the decision
  pure keeps it testable there.
  Date: 2026-12-19

## Outcomes & Retrospective

Complete on 2026-12-19. Tab completes the whole `shikigami` command line in bash, zsh and
fish from three static scripts that ask the program: the front door answers planes and
group commands itself, rewrites the request for a native or external leaf, and passes
legacy administration spellings through unchanged. Names complete from a directory listing
under a 150 ms and 200-candidate budget, and an opt-in trace explains an empty Tab without
recording what was typed (ADR 0146).

Measured cost on this Mac: about 38 ms per request at the root, 37 ms through `local`,
42 ms through a routine-agent completer and 67 ms through the external `admin` plane.
Not observed: an interactive zsh or fish session by hand, and fish at all (not installed
here); zsh was checked by loading the script under `compinit`. Two baseline pins this plan
owed (the root `completions` verb and the `Completions` module) were made in a follow-up
commit, because the completion commit was made before running `just api-baseline`.


## Context and Orientation

The `shikigami` command is a *front door*: a small executable whose first word, a *plane*
(`local`, `agent`, `admin`, `api`, `db`), selects a *route*. A *native* route runs a parser
linked into the front door; an *external* route replaces the process with another
executable (`shikigami-admin`, `shikigami-client`, `shikigami-migrate`, and until plan 150
the three agent executables). The front door was built by
`docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md`,
which must be complete before this plan starts. What this plan uses from it:

- `shikigami-core/src/Shikigami/App/Cli/FrontDoor.hs` defines `Route` (`Group`, `Native`,
  `External`), `FrontDoor`, the pure `resolve :: FrontDoor -> [String] -> Resolution` and
  `runFrontDoor`. Rule 6 of `resolve` sends any argument list that begins with an option the
  front door does not own to the administration binary; this is how the completion options
  are handled today, and this plan takes them over.
- `shikigami-core/src/Shikigami/App/Cli.hs` defines `ProgramName`, `execParserAs` (which
  answers a completion request under a given program name), `locateExecutable` and
  `reservedFrontDoorWords`, which already contains `completions`.
- `shikigami-agent/src/Shikigami/Agent/Command/FrontDoor.hs` defines `stockFrontDoor`, the
  stock table.

Every Shikigami parser is built with optparse-applicative 0.19.0.0. That library has a
*completion protocol*: when a program built with it is run with
`--bash-completion-index N` and one `--bash-completion-word W` per word of the command
line, it prints the candidates for word number N, one per line, and exits. Adding
`--bash-completion-enriched` makes each line `word<TAB>description` for commands and
options. A shell script registered for the program turns a Tab press into that invocation.
The library can also print such a script through `--bash-completion-script`,
`--zsh-completion-script` and `--fish-completion-script`.

Two facts about the library, read from its source at
`mori://pcapriotti/optparse-applicative` (file `src/Options/Applicative/BashCompletion.hs`):
it completes a subcommand whether or not the subcommand is hidden from help, and a
*completer* attached to an argument returns plain words, so descriptions are available for
commands and options but not for completed names.

The local plane's parser is `localRoleInfo` in
`shikigami-agent/src/Shikigami/Agent/Command.hs`. The arguments worth completing with names
are there: `run AGENT`, `grant AGENT`, `tools AGENT.dhall`, `playbook validate BUNDLE.dhall`,
`approvals resolve REVIEW-ID`, `--placement in-place|separate-worktree`, and the `--agent
FILE` options of `agentRunRoleInfo` and `runBehaviorRoleInfo` in the same file. Where those
names live on disk:

- Routine agents are `<name>.dhall` files in the directory returned by
  `defaultAgentsDirectory` in `shikigami-agent/src/Shikigami/Agent/Command/Routine.hs`,
  which is `$XDG_CONFIG_HOME/shikigami/agents`.
- A pending approval is one file `<review-id>.json` in the directory
  `localInboxDirectory stateDirectory`, defined in
  `shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs`; the default state directory
  is `defaultStateDirectory`, used in `shikigami-agent/src/Shikigami/Agent/Command/Local.hs`.
  The file name alone is the id; no file needs to be opened.

`nix/qualification-package.nix` generates three scripts per executable by calling the
built-in script options, and `tests/cli/contracts.py` asserts that
`shikigami --bash-completion-script shikigami` prints text containing `shikigami`. Both must
keep working.

Decisions that bind this plan:
[ADR 0072](../adr/0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md) names
native optparse shell completion as a discovery surface, requires discovery to work
offline, and excludes fuzzy selection; this plan extends it and amends it.
[ADR 0075](../adr/0075-service-composition-has-a-closed-reviewed-module-budget.md) requires a
new wiring module to be added to `compositionModules` in `tools/style/module-ownership.json`.
The pattern this plan follows is
`mori://shinzui/haskell-jitsurei/docs/cli-shell-completions`; its three script generators
are reproduced under Plan of Work so this plan can be implemented without that repository.

This plan is the second child of
`docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md`.
Milestones 1 and 2 need only plan 148. Milestone 3 attaches completers to the local plane's
parser, which
`docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md` reshapes; do
Milestone 3 after plan 150 is complete if it is in progress or about to start, so the
completers are attached once. If plan 150 is not scheduled, attach them to the parser as it
stands.


## Plan of Work

### Milestone 1: the protocol crosses the front door

The front door receives, for the command line `shikigami local ru` with the cursor on the
third word:

```text
shikigami --bash-completion-index 2 --bash-completion-word shikigami --bash-completion-word local --bash-completion-word ru
```

Add to `shikigami-core/src/Shikigami/App/Cli/FrontDoor.hs`:

```haskell
-- | One completion request, as optparse-applicative's protocol states it.
data CompletionRequest = CompletionRequest
  { index :: !Int,
    words :: ![String],
    richness :: !Richness,
    -- | The protocol options other than index and words, passed on unchanged.
    passthrough :: ![String]
  }

data Richness = Plain | Enriched

-- | Read the protocol options from an argument list that consists only of them.
parseCompletionRequest :: [String] -> Maybe CompletionRequest

data CompletionResolution
  = -- | The cursor is on a word the front door owns.
    CompleteHere ![(CommandWord, Text)] !String
  | CompleteNative !ProgramName !NativeCommand ![String]
  | CompleteExternal !ProgramName !ExecutableName ![String]
  | CompleteNothing

resolveCompletion :: FrontDoor -> CompletionRequest -> CompletionResolution
```

`resolveCompletion` walks the words after the first along the route tree, exactly as
`resolve` does. While the cursor's word is one the front door owns (the plane, or the child
of a `Group`), the answer is `CompleteHere` with the words at that level and their
summaries, plus at the root `version`, `completions`, `--help` and `--version`; the caller
filters by the prefix typed. Once the walk passes a `Native` or `External` leaf with the
cursor beyond it, the request is rewritten for the leaf: the consumed route words are
removed from `words`, the first word becomes the leaf's program name, `index` is reduced by
the number of words removed, and the arguments are re-encoded in protocol form. If the
second word is a legacy administration verb, the request goes unchanged to the table's
legacy target: the external `shikigami-admin` in the stock table, a native command in a
distribution's. A cursor beyond the end of the words, a negative index and an unknown plane
give `CompleteNothing`.

In `runFrontDoor`, before calling `resolve`, test the arguments with
`parseCompletionRequest`. For `CompleteHere`, print the matching candidates, one per line,
as `word` or `word<TAB>summary`. For `CompleteNative`, call the command with the rewritten
arguments; `execParserAs` already prints candidates for a completion request and exits. For
`CompleteExternal`, locate the executable and replace the process as for a normal run; when
it is not installed, print nothing and exit 0. Completion never prints an error and never
exits non-zero, because a shell shows whatever a completion function writes.

Because `runFrontDoor` tests for a completion request before it calls `resolve`, rule 6 of
`resolve` (an argument list that begins with an unknown option is a legacy spelling) no
longer sees one. Add a pure test that states this: for every argument list
`parseCompletionRequest` accepts, `runFrontDoor`'s dispatch chooses completion.

Tests in `shikigami-core/test/Shikigami/App/Cli/FrontDoorSpec.hs`: one case per branch
above, using a table with a group, a native leaf and an external leaf; the rewrite of
`shikigami admin runs sh` with index 3 is `shikigami admin`, `runs`, `sh` with index 2;
enriched requests keep their `passthrough` options; a request whose index points at the
plane word with prefix `a` yields `agent`, `admin` and `api`, in table order.

Process tests in `shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`, with
`SHIKIGAMI_LIBEXEC` pointing at stand-in scripts as plan 148's tests do: the stand-in for
`shikigami-admin` records its arguments, and a request for `shikigami admin runs sh` reaches
it as `--bash-completion-index 2 --bash-completion-word 'shikigami admin'
--bash-completion-word runs --bash-completion-word sh`; a request for `shikigami local ru`
prints `run` and `runs` from the real native parser; a request for a plane whose binary is
absent prints nothing and exits 0.

### Milestone 2: the scripts

Create `shikigami-core/src/Shikigami/App/Cli/Completions.hs` (add it to the Cabal file and
to `compositionModules`):

```haskell
data Shell = Bash | Zsh | Fish
  deriving stock (Eq, Show, Bounded, Enum)

parseShell :: Text -> Either Text Shell
completionScript :: ProgramName -> Shell -> Text
```

`completionScript` returns one of three static texts with the program's first word
substituted. Function names use that word with every character outside `[A-Za-z0-9_]`
replaced by `_`, so a distribution command such as `kikan-shikigami` gets
`_kikan_shikigami_completions`. Bash cannot show descriptions and uses the plain protocol;
zsh and fish use the enriched protocol and split each line at the tab. For a program named
`shikigami` the bash script is:

```bash
_shikigami_completions() {
    local CMDLINE
    local IFS=$'\n'
    CMDLINE=(--bash-completion-index $COMP_CWORD)

    for arg in ${COMP_WORDS[@]}; do
        CMDLINE=(${CMDLINE[@]} --bash-completion-word "$arg")
    done

    COMPREPLY=( $(shikigami "${CMDLINE[@]}" 2>/dev/null) )
}

complete -o filenames -F _shikigami_completions shikigami
```

The zsh script:

```zsh
#compdef shikigami

_shikigami() {
    local -a completions
    local CMDLINE
    local IFS=$'\n'

    CMDLINE=(--bash-completion-enriched --bash-completion-index $((CURRENT - 1)))

    for arg in ${words[@]}; do
        CMDLINE=(${CMDLINE[@]} --bash-completion-word "$arg")
    done

    local line
    for line in $(shikigami "${CMDLINE[@]}" 2>/dev/null); do
        local word=${line%%$'\t'*}
        local desc=${line#*$'\t'}
        if [[ "$word" != "$desc" ]]; then
            completions+=("${word//:/\\:}:${desc}")
        else
            completions+=("$word")
        fi
    done

    if [[ ${#completions[@]} -gt 0 ]]; then
        _describe 'shikigami' completions
    fi
}

_shikigami
```

The fish script:

```fish
complete -c shikigami -f

function __shikigami_complete
    set -l tokens (commandline -cop)
    set -l current (commandline -ct)
    set -l index (count $tokens)

    set -l args --bash-completion-enriched --bash-completion-index $index
    for token in $tokens
        set args $args --bash-completion-word $token
    end
    set args $args --bash-completion-word "$current"

    for line in (shikigami $args 2>/dev/null)
        set -l parts (string split \t -- $line)
        if test (count $parts) -ge 2
            printf '%s\t%s\n' $parts[1] $parts[2]
        else
            echo $line
        end
    end
end

complete -c shikigami -a '(__shikigami_complete)'
```

Add a `Resolution` constructor `PrintCompletions !Shell` and two routing rules to `resolve`:
the first argument `completions` followed by a shell name prints that script, and
`completions` alone, with `--help`, or with an unknown shell prints a short usage naming
the three shells (exit 0 for `--help`, 2 otherwise); and the first argument
`--bash-completion-script`, `--zsh-completion-script` or `--fish-completion-script` prints
the same script, ignoring the path that follows. Add `completions` to the "This command"
group of the root help.

Tests: `completionScript` for each shell contains the program name and the protocol option
it relies on; for the program name `kikan-shikigami` no function name contains a hyphen;
`shikigami completions bash` and `shikigami --bash-completion-script x` print identical
text. Where the shells are installed in the development shell, a process test
checks syntax with `bash -n`, `zsh -n` and `fish --no-execute`; a missing shell skips its
case with a message and does not fail.

### Milestone 3: names

Create `shikigami-agent/src/Shikigami/Agent/Command/Completers.hs`:

```haskell
-- | How long a completer may run and how much it may return.
data CompletionBudget = CompletionBudget
  { deadlineMilliseconds :: !Int,
    candidateLimit :: !Int
  }

defaultCompletionBudget :: CompletionBudget     -- 150 ms, 200 candidates

-- | Wrap an action that lists candidates for a prefix. The result is empty
-- when the action throws, when it exceeds the deadline, and is cut at the
-- limit. This is the only way a completer in this package is built.
offlineCompleter :: CompletionBudget -> (String -> IO [String]) -> Completer

routineAgentCompleter :: Completer
declarationFileCompleter :: Completer
pendingApprovalCompleter :: Completer
```

`routineAgentCompleter` lists the regular files ending in `.dhall` in
`defaultAgentsDirectory` and returns their names without the extension. When the prefix
contains `/` or ends in `.dhall` it defers to `declarationFileCompleter`, because
`run AGENT` also accepts a path. `declarationFileCompleter` lists the entries of the
directory part of the prefix and returns directories (with a trailing `/`) and `.dhall`
files. `pendingApprovalCompleter` lists the `.json` file names of the default approval
inbox without the extension. Each uses `System.Directory.listDirectory` and file-type
checks only. None opens a file, evaluates Dhall, resolves configuration, opens a socket or
a database, or starts a process; a FIFO or a dangling link in a listed directory is skipped
by its file type and never opened.

Attach them in `shikigami-agent/src/Shikigami/Agent/Command.hs` with optparse's `completer`
modifier: `routineAgentCompleter` on the `AGENT` argument of `run` and `grant`;
`declarationFileCompleter` on `tools AGENT.dhall`, `playbook validate BUNDLE.dhall`,
`doctor --agent`, and the `--agent` options of the agent run and behavior parsers;
`pendingApprovalCompleter` on `approvals resolve REVIEW-ID`; and
`completeWith ["in-place", "separate-worktree"]` on `--placement`. Attaching a completer
changes no help text, so no baseline surface is affected.

Add an opt-in trace for diagnosing a completion that returns nothing. When the environment
variable `SHIKIGAMI_COMPLETION_TRACE` names a file, `runFrontDoor` appends one JSON line per
completion request: the time, the route words the front door consumed (which are words from
its own table), the cursor index, the number of words, how the request was handled
(`here`, `native`, `external`, `nothing`), and the elapsed milliseconds for `here`. It never
records a word the person typed that is not a route word, because a command line can hold a
token. `offlineCompleter` appends its own line when the variable is set: the completer's
name, the candidate count, the elapsed milliseconds and whether the deadline was hit.
Failure to write the trace is ignored.

Write the ADR. Find the next number with `ls docs/adr | tail -1` and create
`docs/adr/NNNN-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md` in
the plain format of `docs/adr/README.md`. It records the three scripts and why they
delegate to the program; the forwarding rule; the completer rule and the reasons run ids,
MCP names and administration names are excluded; the budget; the trace and what it may
contain; and that it amends ADR 0072 by adding a `completions` verb and dynamic completion
of local names while keeping that record's exclusion of interactive pickers.

Add a "Shell completion" section to `docs/user/cli.md`: the one line that enables it for
each shell, what completes and what does not, and the trace variable.

Tests in `shikigami-agent/test/Shikigami/Agent/CompletersSpec.hs`, each under a temporary
`XDG_CONFIG_HOME`: two agents are offered by name and filtered by prefix; a directory, a
dangling link and a FIFO inside the agents directory are not offered and the call returns
within the deadline; a missing directory yields nothing; an action that sleeps past the
deadline yields nothing; five hundred agents yield two hundred. A process test runs the real
`shikigami` with a completion request for `shikigami local run ni` and gets
`nightly-triage`.


## Concrete Steps

All commands run from the repository root inside the development shell.

```bash
cabal build exe:shikigami exe:shikigami-admin exe:shikigami-client exe:shikigami-migrate exe:shikigami-local
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
cabal test shikigami-core-test --test-options='-p /FrontDoor/'
cabal test shikigami-agent-test --test-options='-p /FrontDoor/'
cabal test shikigami-agent-test --test-options='-p /Completers/'
just haskell-conventions
```

Ask the protocol directly, which needs no shell setup:

```bash
shikigami --bash-completion-index 1 --bash-completion-word shikigami --bash-completion-word a
shikigami --bash-completion-enriched --bash-completion-index 2 --bash-completion-word shikigami --bash-completion-word admin --bash-completion-word ru
```

Measure the cost of a Tab press, twenty requests each, and put the numbers in Progress:

```bash
time (for i in $(seq 20); do shikigami --bash-completion-index 2 --bash-completion-word shikigami --bash-completion-word local --bash-completion-word ru >/dev/null; done)
time (for i in $(seq 20); do shikigami --bash-completion-index 2 --bash-completion-word shikigami --bash-completion-word admin --bash-completion-word ru >/dev/null; done)
```

Commits follow Conventional Commits with these trailers:

```text
feat(cli): complete commands and names through the front door

MasterPlan: docs/masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md
ExecPlan: docs/plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md
Intention: intention_01ma0nnrazeeztqwe92m5fbdqm
```


## Validation and Acceptance

The protocol, at the root and across an external route:

```console
$ shikigami --bash-completion-index 1 --bash-completion-word shikigami --bash-completion-word a
agent
admin
api
$ shikigami --bash-completion-enriched --bash-completion-index 2 --bash-completion-word shikigami --bash-completion-word admin --bash-completion-word ru
runs	Inspect an agent run across its keiro workflow and its kioku session
```

A simulated Tab in bash, which is the required end-to-end check:

```console
$ bash -c 'source <(shikigami completions bash); COMP_WORDS=(shikigami local ru); COMP_CWORD=2; _shikigami_completions; printf "%s\n" "${COMPREPLY[@]}"'
run
runs
```

Names, with one routine agent written:

```console
$ shikigami local new nightly-triage
$ bash -c 'source <(shikigami completions bash); COMP_WORDS=(shikigami local run ni); COMP_CWORD=3; _shikigami_completions; printf "%s\n" "${COMPREPLY[@]}"'
nightly-triage
```

Completion stays offline and bounded. With every database and provider variable removed and
a FIFO standing where a configuration file would be, a request still answers at once:

```console
$ mkfifo /tmp/shikigami-poison && env -i PATH="$PATH" HOME="$HOME" shikigami --bash-completion-index 3 --bash-completion-word shikigami --bash-completion-word local --bash-completion-word --config --bash-completion-word /tmp/shikigami-poison; echo "exit $?"
exit 0
```

The trace shows why a request returned what it did:

```console
$ SHIKIGAMI_COMPLETION_TRACE=/tmp/shikigami-completion.jsonl shikigami --bash-completion-index 3 --bash-completion-word shikigami --bash-completion-word local --bash-completion-word run --bash-completion-word ni
nightly-triage
$ cat /tmp/shikigami-completion.jsonl
{"at":"2026-12-16T18:04:11Z","route":["local"],"index":3,"words":4,"handled":"native"}
{"at":"2026-12-16T18:04:11Z","completer":"routine-agents","candidates":1,"elapsedMs":2,"deadlineHit":false}
```

Required acceptance: the three test commands pass; the bash transcripts above reproduce;
`python3 tests/cli/contracts.py` gets at least as far as it did before this plan; the
measured mean per request is recorded, and a request through a native route completes in
under 150 ms and through an external route in under 250 ms on this Mac. If a measurement
exceeds its bound, record the number and the cause in Surprises & Discoveries before
changing the bound.

In an interactive zsh or fish session, `shikigami <Tab>` should list the planes with their
descriptions. This is observed by hand and recorded in Progress; it is not automated.


## Idempotence and Recovery

Every step can be repeated. Sourcing a completion script twice redefines the same function.
The trace file is append-only and may be deleted at any time. If a completer misbehaves in
use, unsetting nothing is required to recover: the person can still type the name, and
removing the `completer` modifier from one argument disables that completer alone.

Nothing here changes stored data, a database schema or a workflow body.


## Interfaces and Dependencies

Libraries: `optparse-applicative` 0.19.0.0 (`completer`, `completeWith`, `mkCompleter`),
`directory`, `base` (`System.Timeout.timeout`). No new package.

At the end of this plan `Shikigami.App.Cli.FrontDoor` additionally exports
`CompletionRequest`, `Richness`, `parseCompletionRequest`, `CompletionResolution` and
`resolveCompletion`, and `Resolution` has the constructor `PrintCompletions`.
`Shikigami.App.Cli.Completions` exports `Shell`, `parseShell` and `completionScript`.
`Shikigami.Agent.Command.Completers` exports `CompletionBudget`, `defaultCompletionBudget`,
`offlineCompleter` and the three completers.

Prerequisite: plan 148 complete. Consumers:
`docs/plans/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md`
installs the three scripts from `shikigami completions`, and
`docs/plans/153-give-each-distribution-the-same-front-door.md` calls `completionScript` with
each distribution's program name. A later plan that adds a completer builds it with
`offlineCompleter` and keeps to the rule in this plan's ADR.
