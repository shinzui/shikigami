---
type: "Guide"
title: "Run agents on your own machine"
description: "Run a declared agent against your own repository under the local-operator trust tier, confirm its grant once, and read the action record."
docId: "DOC-21"
tags: ["local-operator", "trust", "authority", "record"]
generated:
  by: claude-code/claude-opus-5-5
  at: 2026-12-19T12:00:00Z
---

# Running agents on your own machine

Under the `local-operator` trust tier you authorize a declared agent to work in a repository
on your machine. Shikigami checks protected actions against the repository grant and records
each decision. Local processes run as your OS user. Durable local runs need migrated PostgreSQL.
A real model also needs its provider credential or vendor CLI login.
[ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)
records the design.

## One command, one confirmation

```bash
shikigami agent run --set trust.tier=local-operator \
  --set behavior.provider=openai --set behavior.model=gpt-5.4-mini \
  --agent agents/local-maintainer.dhall --workspace mori://shinzui/fsrs-hs \
  --payload '{"task":"Summarize what src/ implements and which module owns scheduling."}'
```

`--workspace` takes a checkout path or a Mori identity; without it the run uses the Git checkout
containing the current directory. The first time, the command shows what the declaration asks
for and asks once:

```text
local-operator: local-maintainer asks for
  repository   mori://shinzui/fsrs-hs (/Users/shinzui/Keikaku/bokuno/fsrs-hs)
  placement    separate worktree on a run branch
  capabilities workspace.read
  budget       30 model attempts, 120 tool attempts, 3000000 tokens, 60 minutes
Grant this declaration? [y/N] y
…
reply:
`src/` implements the FSRS spaced-repetition library. …
local-operator: repository mori://shinzui/fsrs-hs (/Users/shinzui/Keikaku/bokuno/fsrs-hs)
local-operator: record 17 approved, 0 refused — shikigami local ledger --run 5c4414c8-…
```

The answer is stored against the digest of the declaration and the repository, so the next run
does not ask. Editing the declaration asks again. A run with no terminal (standard input or output
redirected, or `--no-confirm`) never asks; with no stored grant it refuses before calling the
model:

```text
agent-run: no stored grant for this declaration on mori://shinzui/fsrs-hs; confirm it once in a terminal with: shikigami local grants add <DECLARATION> --in mori://shinzui/fsrs-hs
```

To confirm without starting a run, for example before a long playbook or for a run you will
start unattended, use `shikigami local grants add`. It takes a routine agent's name or any declaration
path, shows the same request and asks once:

```bash
shikigami local grants add agents/campaigns/keiro-modernization/keiro-modernization.dhall \
  --in mori://shinzui/keiei --placement in-place
```

Repeat `--in` to grant several repositories with one answer. For a playbook, `--payload` adds every
repository its steps work in with that payload, so one command prepares a whole campaign:

```bash
shikigami local grants add agents/playbooks/two-repo-review-agent.dhall --placement separate-worktree \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"focus":"Haddock gaps"}'
```

The request lists each repository with its checkout and placement. Repositories already granted
are named and left out of the question. If a grant cannot be stored, the command says
which ones were, and repeating it asks only for the rest. `--payload -` reads the payload from
standard input: one line when that is the terminal, and your answer is read separately.

It must run in a terminal. A pipe such as `| tee` makes its output not a terminal, and it then
refuses rather than ask. It prints `already granted` when the stored grant already has that
placement, and leaves an approvals-file grant to the file. `shikigami local doctor --agent <file>
--workspace <repository>` shows each grant's placement and the `grant` command for a missing one.

The local runner writes a [local report](outputs.md) by default. It refuses a declaration
that explicitly names a Kikan output before the first model call. For example:

```text
output kind kizashi.signal is not registered here (registered: local.report)
```

## Your Claude Code or Codex login as the model

A Skill can use your own Claude Code or Codex login as its model instead of an API key:

```bash
shikigami agent run --set trust.tier=local-operator \
  --set behavior.provider=claude-code --set behavior.model=sonnet \
  --agent agents/local-maintainer.dhall --workspace mori://shinzui/fsrs-hs \
  --payload '{"task":"Append the line `cli session 2026` to NOTES.md and commit."}'
```

`behavior.provider=codex` does the same with Codex. `behavior.model` is optional; without it the
CLI uses its own default model. The run needs:

- the vendor CLI on `PATH` (or named by `behavior.executable`), already logged in: `claude`
  with its own login, `codex` with `codex login` (its `auth.json` under `~/.codex` or
  `$CODEX_HOME`);
- `shikigami-local` beside the run command, on `PATH`, or named by `SHIKIGAMI_LOCAL`. The CLI
  starts it as its only MCP server, and it carries the CLI's tool calls back to the run.

Each model turn of the Skill is a turn of the CLI session. The CLI sees exactly the tools the run
offers, as `mcp__shikigami__<tool>`. When it calls one, the turn ends there and the run executes
the call. The run's authority decides and records each call, the same way as for an HTTP model.
The CLI never touches the repository itself. The run's last lines name the session:

```text
local-operator: commit 770f0e2 on shikigami/machine-editor/59cdd919a41f
local-operator: record 7 approved, 0 refused — shikigami local ledger --run b4532a77-…
cli-session: claude-code 2.1.334 (Claude Code), 5 turns, 4 tool calls, usage reported once per session
```

**What is switched off.** The CLI runs in an empty working directory, in its own process group,
with only `PATH`, `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG` and `LC_ALL` from your
environment, so an `ANTHROPIC_API_KEY` or `OPENAI_API_KEY` in your shell never replaces your
login. Claude Code runs with its built-in tools, your settings, hooks, MCP servers, `CLAUDE.md`
files, slash commands and session persistence switched off. Codex runs with a session-only
`CODEX_HOME` that holds just a link to your login, its shell, web search and other optional
features off, and a read-only sandbox. A session whose CLI reports any other tool, or that
starts a command, a file change or a web search, ends as `unconfined` and fails the turn.

**Limits.**

- Only the `local-operator` tier can use it. Any other tier refuses before the run starts:
  `behavior.provider=claude-code runs only under the local-operator tier (this run is
  contained)`. A worker under this tier can use it too; see
  [A worker on your login](#a-worker-on-your-login).
- `behavior.options.timeout_ms` limits one model turn. Without it only the session's own limits
  apply.
- A session ends when the run's deadline passes, after 60 minutes, after 15 idle minutes, or
  past 4 MiB of output. If a session is lost, the next turn starts a new one from the
  conversation so far; the record shows `cli-session.restarted`.
- Options a CLI cannot honor are refused before any session starts: `response_format`,
  `temperature`, `thinking`, `top_p`, `seed` and `stop_sequences`. `max_tokens` is accepted.
- The CLI reports token usage once, when its session ends, so turns that end in a tool call
  report none and the run's token budget sees the whole session at its final turn.

The action record carries `cli-session.started` (vendor, version, model), `cli-session.restarted`
and `cli-session.ended` (reason and output size). None of them contains prompt or output text.
After a vendor upgrade, requalify the flags with the probe in
[plan 144](../plans/144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md)
("Concrete Steps"). [ADR 0140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md)
records the design.

### A worker on your login

A worker on your own machine can answer queued runs and chat mentions the same way:

```bash
export SHIKIGAMI_LOCAL=$(cabal list-bin exe:shikigami-local)
shikigami-worker --set trust.tier=local-operator --set behavior.provider=claude-code
```

Any worker takes these settings, such as `shikigami-danwa-worker`
([agents in Danwa threads](danwa-agents.md)). Two things follow, and both are yours to accept:

- **Everyone who can queue a run or mention an agent uses your login and its usage limits.**
  Load only agents you would let any of them start.
- **Whether your plan with the vendor allows this use is yours to check.**

The worker checks at start that the CLI runs and is logged in, and refuses with the reason if
not. Under a service manager, give it the `HOME` and `PATH` of the account that is logged in.
It then logs `worker.cli_session.enabled` with the limits below.

| Limit | Value |
| --- | --- |
| One model turn | `behavior.options.timeout_ms`; by default 30 seconds less than `worker.run_timeout_seconds`, so 270 seconds. A larger value is refused at start. |
| A session that sends nothing | After half of that it is ended, and the turn starts once more. |
| Sessions alive at once | 8, or `worker.capacity`'s `execution` if that is larger. At the limit, the session that has waited longest for a tool result is ended. Its run continues in a new session. |

The CLI sometimes hangs without a word. The second limit is for that: lower `timeout_ms` to get
an answer sooner when it happens. A turn that needs longer than the limit fails.

Each session logs `behavior.cli_session.started`, `behavior.cli_session.restarted` and
`behavior.cli_session.ended` with its `run_id`; the action record does not repeat them. The
metric `shikigami.cli_session.ended` counts sessions by `vendor` and `reason`:

| Reason | Meaning |
| --- | --- |
| `finished` | It gave its final answer. |
| `silent` | It sent nothing for half a turn and was replaced. |
| `deadline-passed` | The turn or the session took too long. |
| `displaced` | Another session needed its place. |
| `cancelled` | The run's own timeout or a stop ended the turn. |
| `idle` | No tool result came for 15 minutes. |
| `released` | The worker stopped. |
| `exited` | The CLI stopped by itself. The log line has its exit code. |
| `output-exceeded`, `unconfined` | It broke a limit above. |

To stop the worker, send SIGTERM and allow it 45 seconds. Work in progress gets up to 30
seconds to finish; then every session is ended. An interrupted turn is answered after the worker
starts again. It first waits for the interrupted attempt's lease to end,
`worker.run_timeout_seconds` plus 30 seconds after that attempt began: about seven minutes in all by
default. After a `kill -9`, the
next start ends the sessions that were left.
[ADR 0159](../adr/0159-a-local-operator-worker-shares-one-cli-session-bridge-among-its-runs.md)
records the design.

## Editing, running and committing

Grant `workspace.edit`, `workspace.exec` and `workspace.git` (in the approvals file, which is also
where command rules are approved) and the agent works in its own Git worktree on a run branch:

```text
local-operator: worktree ~/.local/state/shikigami/worktrees/shinzui-fsrs-hs/598f19875bf8 on shikigami/local-maintainer/598f19875bf8 from a53bcfe
local-operator: commit f7e88a0 on shikigami/local-maintainer/598f19875bf8
local-operator: record 17 approved, 1 refused — shikigami local ledger --run b96bfa61-…
```

`workspace.edit` reads and replaces files (a `replace` names the digest it read, so a stale edit
is refused and a replay is harmless); `..`, absolute paths, `.git` and symbolic links are refused.
`workspace.exec` runs only approved rules, each under its deadline with bounded output, in its own
process group; any other rule is refused and recorded. `workspace.git` shows `status` and `diff`
and makes one commit against the `HEAD` the agent last saw, with `Shikigami-Run:` and
`Shikigami-Agent:` trailers and without signing or hooks (the branch is a proposal you review).
With the default `SeparateWorktree` placement your checkout stays on its current branch. Review with
`git log shikigami/local-maintainer/<suffix>`; discard with `git worktree remove <root>` and
`git branch -D <branch>`.

A run works where its grant says. A grant from the approvals file takes the placement of the
file's repository entry. A confirmation takes the placement shown when you confirmed it, which is
the file's entry, or a separate worktree for an unlisted repository, unless you chose another with
`shikigami local grants add --placement`. Confirming again with another placement replaces the stored
grant.

A repository worked `in-place` (`placement = L.Placement.InPlace` in the file, or
`--placement in-place`) is worked on directly, on its current branch, with no worktree or
branch. Use it only where nobody else is working. The run refuses a
dirty tree or a detached `HEAD`, holds an exclusive lock under `<state>/locks/` until it ends, and
records the starting commit, so `git reset --hard <base>` undoes it. A run that mutates the
repository spends under a resource root sized by the grant's budget; tokens are bounded only when
`behavior.options.max_tokens` is set.

## Working on an enrolled machine

A run's workspace can live on another computer enrolled as a machine
([enrolled machines](../operations/machines.md)). The model calls, the durable workflow and the
database stay on your computer. The checkout, the edits and the commit are on the machine, made
by its `shikigami-machine` daemon. Confirm the declaration for the machine's site once, then run
it with `shikigami-machine-agent-run`, the run command composed with the machine pack:

```bash
shikigami local grants add agents/local-maintainer.dhall --in mori://shinzui/fsrs-hs --site machines:mac-b
shikigami-machine-agent-run --set trust.tier=local-operator \
  --set behavior.provider=openai --set behavior.model=gpt-5.4-mini \
  --agent agents/local-maintainer.dhall --workspace mori://shinzui/fsrs-hs --site machines:mac-b \
  --payload '{"task":"Append the line `machine run` to NOTES.md and commit."}'
```

The confirmation shows the usual request plus a `site machines:mac-b` line. A grant for your own
computer does not cover the machine: without the site grant the run refuses before calling the
model. The machine's approvals file must also admit the agent and the repository (see
[Serving a machine](#serving-a-machine)); a command runs only where both allow it. The run's last
lines name the site, and the commit exists only on the machine:

```text
local-operator: repository mori://shinzui/fsrs-hs at site machines:mac-b
local-operator: commit cb7c59f at site machines:mac-b
```

A machine site takes a Skill with workspace capabilities. A declaration with declared tools, a
`CodingAgent` or a `Playbook` is refused before anything is asked. `workspace.exec` works only on
a Linux machine whose approvals declare `SystemdProcess`; a Mac runs no process tools. The
operator's gate for this path, a run between two real Macs, is still open in
[plan 122](../plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md);
it has been rehearsed on one Mac, including with Claude Code as the model.

## What you granted, and what happened

Use `shikigami local runs explain RUN-ID` to see current dependencies, retries and deadlines.
Add `--json` for the observed graph. A partial or stale observation can miss a wait.
Follow the suggested `shikigami local approvals show REVIEW-ID` command to inspect a pending
local ask. After a decision the suggestion disappears even if the run still awaits resume.

To follow one run until it finishes, use either command below. The second form writes
one version 1 JSON object per line. Diagnostics go to standard error.

```bash
shikigami local runs watch RUN-ID
shikigami local runs watch RUN-ID --json
```

A `snapshot` replaces the whole graph. For an `update`, match `stream` and `base` to
your current stream and sequence. Apply the node and edge removals and upserts together
with the lifecycle, coverage and observation time, then advance to `sequence`. Restart
the watch after a gap or stream mismatch. A `stale` or `resync` notice invalidates
the current view and any suggested action. Wait for a new snapshot. Even without a
notice, stop using an action at its deadline. Missing dependencies in a partial view
do not establish completion.

Only matching views of one run on one store with the same display policy, inbox and
options can share reads. The command polls at least once per second when reads finish
promptly. It can skip intermediate changes. It exits successfully after reporting
`succeeded`, `failed` or `cancelled`. A watch error exits nonzero. Interrupting the
watch leaves the run alone.

```bash
shikigami local grants                    # the approvals file and every stored grant, with its placement
shikigami local grants add <AGENT> --in <REPO> # confirm without a run (repeat --in; --payload JSON for a playbook; --placement in-place|separate-worktree, --site machines:<NAME>)
shikigami local grants revoke 7a43f1bf4d53 # delete a stored confirmation (8+ digest characters)
shikigami local ledger --run <workflow-id> [--refusals] [--limit N] [--json]
```

The ledger is the action record: one `authority.granted` event per confirmation and one
`authority.decided` event per decision, refusals included, each with the run, the principal,
the action and who decided.

## Inspect model usage

Run either command against the same migrated database as the worker.

```bash
shikigami local runs usage RUN-ID
shikigami local conversations usage CONVERSATION-ID --json
```

Both commands accept `--json` and `--offset N`. The summary covers all attributable calls.
The first 100 attempts follow it. Pass the returned `next` offset to retrieve another page.
Pages reflect the database at the time of each read, so start again if calls settle between reads.
A conversation includes accepted turns across session changes. Use its conversation ID.
A session ID can span multiple assignments.

`Tokens  140 (2/3 measured)` means two of three sent attempts reported 140 tokens between
them. Input, output, cache reads and cache writes are disjoint. Reasoning is part of output.
Retries and discarded summaries count when sent. Replaying a receipt adds nothing.
Uncertain dispatches and refusals have separate counts. A complete inventory can show zero
attempts before a first call. A missing historical inventory or an opaque provider leaves
coverage incomplete. An unknown measurement appears as `null` in JSON. A measured zero has
a positive `observed` count.

Costs use millionths of a US dollar, rounded up per call. Read the `reported`, `standard-rate`
and `resolved-rate` groups separately. The latter two are estimates. Check the evidence
revision, estimation reasons and coverage before comparing costs. `groupsTruncated` flags a
limit of 100 model names or cost groups. You can still inspect each attempt. A later receipt
can fill a gap after the run finishes. These observations cannot establish an invoice.

## The explicit approvals file

Instead of confirming in a terminal you may write the grant. An entry for an agent and a
repository replaces the confirmation for that pair, and it is the only place a `workspace.exec`
command rule is approved. Import the schema at the commit and hash that
`shikigami local schema pin` prints.

```dhall
-- ~/.config/shikigami/local-operator.dhall
let L =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/LocalOperator.dhall
        sha256:<hash>

in  L.Approvals::{
    , repositories = [ L.Repository::{ identity = "mori://shinzui/fsrs-hs" } ]
    , agents =
      [ L.AgentApproval::{
        , agent = "local-maintainer"
        , repository = "mori://shinzui/fsrs-hs"
        , capabilities = [ "workspace.read" ]
        , budget = Some L.Budget::{ minutes = 30 }
        }
      ]
    }
```

A repository's `source` defaults to `mori path <identity>` and must be the top level of a Git
checkout. `placement` is `SeparateWorktree` (the default) or `InPlace`. A missing file is an
empty set of approvals.

### Serving a machine

A computer enrolled as a machine ([enrolled machines](../operations/machines.md)) is governed
by the same file, read by its `shikigami-machine` daemon
([ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)). The
`machine` section says what the machine has qualified and how much it allows; on any other
computer it is ignored.

```dhall
, machine = Some L.Machine::{
  , containment = L.Containment.NoProcessTools
  , ceilings = L.Ceilings::{ concurrentCommands = 2 }
  }
```

`containment` is either of these:

- `NoProcessTools`: the machine provisions, edits and commits, but runs no process tools.
- `SystemdProcess { properties, identities }`: the machine runs approved rules in contained
  systemd units, and a run's `workspace.exec` tool reaches them. `properties` is the
  `sha256:` digest `shikigami-machine containment` prints, and `identities` is the range of
  unprivileged user ids it runs commands as (`first` at least 1000, `count` at least 1, fewer
  than 65536 ids). A rule's program is a path inside the machine's process image; see
  [Run commands on a Linux machine](../operations/machines.md#6-run-commands-on-a-linux-machine).

`ceilings` bound the machine as a whole:

| Ceiling | Default | Range |
| --- | --- | --- |
| `concurrentCommands` | `2` | 1 to 64 commands admitted and not yet settled |
| `processSeconds` | `600` | 1 to 3600 seconds per process |
| `outputBytes` | `262144` | 1 to 1048576 bytes of output per process |
| `diskBytes` | `10737418240` | 1 MiB to 1 TiB of workspace disk |

On a machine, a repository entry's `base` is the selector the machine provisions a workspace
from, and the agent entries decide which principals may work there and in which operation
classes. Interactive confirmations stored by `shikigami-local` never apply on a machine: only
this file grants.

## Settings

| Key | Default | Meaning |
|-----|---------|---------|
| `trust.tier` (`SHIKIGAMI_TRUST_TIER`) | `contained` | `local-operator`, `contained` or `multi-tenant`. |
| `trust.local_operator.approvals_file` | `$XDG_CONFIG_HOME/shikigami/local-operator.dhall` | The explicit approvals file. |
| `trust.local_operator.state_dir` | `$XDG_STATE_HOME/shikigami` | Stored grants, run worktrees and in-place locks. |
| `trust.local_operator.approval_deadline_seconds` | `86400` | How long a run's approval ask waits in the local inbox (1-86400). `approval.deadline_seconds` governs the other tiers. |
| `behavior.provider` (`SHIKIGAMI_BEHAVIOR_PROVIDER`) | `stub` | `claude-code` or `codex` uses your CLI login as the model, under this tier only. |
| `behavior.executable` (`SHIKIGAMI_BEHAVIOR_EXECUTABLE`) | `claude` or `codex` | The vendor CLI a `claude-code` or `codex` provider runs. |

## Queued coding agents in a worker

A `shikigami-worker` started with `trust.tier=local-operator` runs queued `CodingAgent`
declarations on your machine, so a long run survives the terminal that started it:

```bash
shikigami-worker --set trust.tier=local-operator          # keep it running
shikigami admin runs enqueue haddock-gaps --workspace mori://shinzui/mina
```

`--workspace` is a Mori identity or an absolute checkout path; the run journals it and
the worker opens the run's worktree there. A worker never asks for a grant: confirm the
declaration once with `shikigami agent run`, or list it in the approvals file. If the
worker stops while the agent runs, start it again; once the old worker's lease expires
(about five minutes), it collects the agent's result or reattaches to it, and never
launches a second agent. A worker under `local-operator` runs only coding-agent steps
locally; its other agents keep the configured authority.
