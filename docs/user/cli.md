---
type: "Reference"
title: "CLI Reference"
description: "Look up Shikigami commands, options, and database recipes."
docId: "DOC-13"
tags: ["cli", "commands"]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
---

# CLI Reference

## The `shikigami` command

Type `shikigami`. Its first word is a *plane*, which says where an answer comes from and
under whose authority; the words after it are the command:

```text
shikigami local   run | new | up | doctor | runs | ...    routine agents on this machine, under your own authority
shikigami agent   run | behavior | launch                 one declared agent, once
shikigami admin   agents | runs | grants | wf | ...       a deployed service, through its database
shikigami api     health | agents | runs                  a deployed service, over HTTP
shikigami db      plan | status | up | ...                the database schema
shikigami version                                         every installed part and its build
```

`shikigami --help` lists the planes and `shikigami PLANE --help` shows a plane's commands.
This reference has one section per plane, then the [daemons](#daemons) a service manager
starts, the [distributions](#distributions) composed with a flow pack, and the
[earlier names](#earlier-names) of these commands. Usage lines and errors show the words you
typed.

`shikigami` is a front door, not a merged binary
([ADR 0145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md)):
`local` and `agent` run in its own process, and every other plane replaces it with that plane's
executable, found in `SHIKIGAMI_LIBEXEC`, in `../libexec/shikigami/` or beside the real
`shikigami`, or on `PATH`. A plane whose executable is missing exits 127 and names the
package that installs it. `shikigami version` lists every part it can find with its build and
path; it exits 1 when one reports a different Git revision, which in a development tree also
shows an executable Cabal did not rebuild. GHC runtime options written as `+RTS ... -RTS` on
the `shikigami` command line apply to the front door and to the `local` and `agent` planes, not to an
executable it hands over to; set `GHCRTS` to reach those.

An installed Shikigami (`nix profile add .#shikigami`, see
[Getting Started](./getting-started.md#installing)) puts `shikigami` alone on `PATH` with its
completion scripts. In the dev shell, build the executables and link them where the front
door finds them:

```bash
$ cabal build exe:shikigami exe:shikigami-admin exe:shikigami-client exe:shikigami-migrate exe:shikigami-local exe:shikigami-agent-launch
$ just cli-bin
$ export PATH="$PWD/build/cli-bin:$PATH"
```

## Shell completion

Enable Tab completion once per shell:

```bash
# bash, in ~/.bashrc
source <(shikigami completions bash)
# zsh, in ~/.zshrc after compinit (or save the script as _shikigami on your fpath)
source <(shikigami completions zsh)
# fish
shikigami completions fish > ~/.config/fish/completions/shikigami.fish
```

The script asks `shikigami` what to offer on each Tab, so a new command completes without a
new script. zsh and fish also show each command's one-line summary. Tab completes the
planes, every command and option of every plane, `--placement`'s two values, routine agent
names (`shikigami local run <Tab>`), `.dhall` files for options that take a declaration, and
the review ids waiting in the local approval inbox (`approvals resolve <Tab>`). It does not
complete run ids, MCP server names or anything the administration plane would have to ask a
service for, and it never reads a declaration's contents or opens a database. A name that
takes longer than 150 ms to list completes nothing rather than holding the shell
([ADR 0146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md)).

If Tab offers nothing where you expect a name, set `SHIKIGAMI_COMPLETION_TRACE` to a file
and press Tab again: each request appends one JSON line saying how it was routed, how many
candidates each completer found, how long it took and whether it hit the deadline. The trace
records only the command's own plane and command words, never other words you typed.

## Configuration and the database

Commands that record sessions, use the run queue, or use the Keiro inbox
(`shikigami agent run`, `shikigami admin runs enqueue`, `shikigami admin approvals resolve`, `kikan-shikigami-consume-stream`,
`kikan-shikigami-consume-events`, `shikigami-worker`, `shikigami-scheduler`) need the
`database.connection_string` setting and a migrated database (`just create-database`). The
dev shell exports `PG_CONNECTION_STRING`, the environment variable bound to that setting.
`shikigami admin agents validate`, `shikigami admin agents render-lifecycle`, and
`shikigami agent behavior` need neither a database nor a model key.

Application-configured commands also accept `--config PATH`, `--set KEY=VALUE`, and the five configuration
diagnostics (`--describe-config`, `--describe-config-json`, `--explain-config`,
`--explain-config-json`, `--check-config`). See
[Configuration](../operations/configuration.md) for the complete accepted surface, the
precedence order, and which command refuses to start without what. `shikigami db` uses
its own command parser and `DATABASE_URL`; `shikigami-openapi` takes no
arguments or configuration options. `shikigami api` (the `shikigami-client` executable) has a
separate parser: `shikigami api health [--server URL]` queries both probes (default server
`http://localhost:8080`) and does not accept the shared configuration flags.

---

## `shikigami local`

```bash
$ shikigami local new <NAME> [--coder] [--every <CRON>]
$ shikigami local run <AGENT> [TASK…] [--in <DIR|mori://…>] [--no-confirm]
$ shikigami local runs list [--agent <NAME>] [--limit <N>] [--after <CURSOR>] [--json]
$ shikigami local runs show <RUN-ID> [--json] [--artifacts [--tools] [--out <DIR>]]
$ shikigami local runs explain <RUN-ID> [--json]
$ shikigami local runs watch <RUN-ID> [--json]
$ shikigami local runs usage <RUN-ID> [--json] [--offset N]
$ shikigami local conversations usage <CONVERSATION-ID> [--json] [--offset N]
$ shikigami local doctor [--agent <AGENT.dhall>]… [--agent-only] [--workspace <DIR|mori://…>] [--payload <JSON|->]
$ shikigami local up [--for <MINUTES>]
$ shikigami local grants [list]
$ shikigami local approvals pending [--json]
$ shikigami local approvals show <REVIEW-ID> [--json]
$ shikigami local approvals resolve <REVIEW-ID> [--reject <REASON>]
$ shikigami local grants add <AGENT> [--in <DIR|mori://…>]… [--payload <JSON|->] [--placement in-place|separate-worktree] [--site <PROVIDER:TARGET>]
$ shikigami local grants revoke <DIGEST>
$ shikigami local ledger [--run <WORKFLOW-ID>] [--refusals] [--limit <N>] [--json]
$ shikigami local tools <AGENT.dhall> [--workspace <DIR|mori://…>]
$ shikigami local playbook validate <BUNDLE.dhall>
$ shikigami local mcp <SERVER> [--workspace <DIR|mori://…>]
$ shikigami local schema pin [--json]
$ shikigami local schema upgrade <FILE>… [--apply]
```

The local operator's command under the `local-operator` trust tier. `new` writes a routine
agent — a declaration of a few lines built on `Routine.dhall`, imported from the published
shikigami-schema at the commit the binary embeds, and, for a Skill, its `SKILL.md` — under
`~/.config/shikigami/agents`; `run` runs one by name (or path) in the current
checkout (its top level, or `--in`), with the words after it as the payload's `task`, asks once,
and prints where its report went.

`runs list` lists admitted runs newest first, across schedules, operator starts, streams, events
and delegation. It shows lifecycle, start time, duration, decision counts and report locations.
`running (parked)` means the workflow is waiting for an approval, input or timer. A
`not retained` row still shows its admission and recorded evidence. Filter by `--agent` and
follow the printed `--after` command for the next page. The page size defaults to 20 and
accepts 1–100. Use `--json` for one document with `runs`, the next cursor (or null), and the
inbox-wide `pendingApprovalAsks` count. The text footer directs you to `approvals pending`
when asks are waiting. `runs show` with a run ID shows its action record and reports;
`--artifacts` lists the coding agents' kept answers instead, `--tools` adds the declared tools'
output, and `--out` copies the answers to a directory.

Use `runs explain` for a snapshot of current dependencies and `runs watch`
for changes until a confirmed terminal state. With `--json` the watch emits
one frame per line. A successful watch can report a failed or cancelled run.
Interrupting it stops observation only. See [watch recovery](local-operator.md#what-you-granted-and-what-happened).

Both `usage` commands page through 100 attempts at a time. Pass `next` as
`--offset` to continue. Totals include all attributable calls across the
selection. See [usage and cost coverage](local-operator.md#inspect-model-usage).

The earlier spellings `runs`, `runs <RUN-ID>`, bare `approvals`, `grant` and `revoke` still
work and do the same thing as `runs list`, `runs show`, `grants`, `grants add` and
`grants revoke`.

`shikigami local --help` groups its commands under Routine agents, Runs and record,
Authority, Declarations and Earlier spellings; every command answers `--help`. The
standalone `shikigami-local` executable takes the same commands, and also the hooks that
other programs call by its path: `gate` (Claude Code's tool hook), `mcp-bridge --socket
<PATH>` (a governed session's MCP server) and `tool-attempt` (one durable tool step).
Those are hidden from its help and are not part of `shikigami local`.

`doctor` checks the database, the model
provider, the agents directory, each declaration and its tools and vendor CLI, the helpers
`shikigami-agent-launch` and `shikigami-local` executables a coding agent or a declared tool needs, and the
Baikai ceiling a coding agent launches under, and prints the fix for each failure (`--agent` adds
a declaration outside the agents directory, such as a playbook campaign; `--workspace` also
checks that each declaration is granted on that repository; `--payload` checks every repository a
playbook given with `--agent` works in, as its run would, and says what becomes of its suggestions). `shikigami agent run` makes the
same machine checks before a local run's first step and refuses to start when one fails; `up` runs scheduled routine agents that have a stored approval and says why the
others are skipped ([Routine agents](./routine-agents.md)). `grants` validates the
approvals file and lists its repositories, approvals and every stored confirmation with its
placement; `grants add` confirms a declaration (a routine agent's name or a path) on a repository in a
terminal without starting a run (repeat `--in`, or give a playbook's `--payload`, to confirm several with one
answer), under the placement `--placement` chooses, and its runs then work
there (`--site machines:<NAME>` confirms it for an enrolled machine instead of this computer); `grants revoke`
deletes a stored confirmation (give at least eight characters of its digest); `ledger` prints the
action record oldest first; `approvals pending` and `approvals resolve` list and answer the asks
in the local approval inbox ([Where a run's result goes](./outputs.md)); `tools` checks a declaration's CLI tools without running it (exit 0
granted, 3 awaiting confirmation, 1 refused); `mcp` starts a server bound in the tools file and
lists its tools as approved, approved-schema-changed or not approved. `schema pin` prints the shikigami-schema commit the binary
embeds and a ready-to-paste import, with its hash, for every schema file (`--json`: one object with
`commit` and `files`, each with `path`, `url` and `hash`). `schema upgrade` repins each file's
schema imports, a published URL at another commit or a local path into a `schema/` directory, to
that commit; it writes only with `--apply`, and for each file says whether its value, and so a
stored grant, changes ([Importing the schema from outside this repository](./writing-agents.md#importing-the-schema-from-outside-this-repository)).
`run`, `doctor` and `playbook validate` print a notice for a file that names another commit.
→ See [Running agents on your own machine](./local-operator.md)
and [Giving an agent your command-line tools](./declared-tools.md).

## `shikigami agent`

```bash
$ shikigami agent run --agent <NAME|FILE> [--from-activity <FILE>] [--workspace <DIR>] [--site <PROVIDER:TARGET>] [--resume <WORKFLOW_ID>] [--wait]
$ shikigami agent behavior --agent <FILE> [--payload <JSON>] [--workspace <DIR>]
$ shikigami agent launch interactive|unattended ...
```

One declared agent, once. These commands come from `shikigami-agent`, which links none of the
platform's messaging, queueing, or telemetry stack, so a consumer who is not running the Kikan
platform can build and use just these.

### `shikigami agent behavior`

```bash
$ shikigami agent behavior --agent <FILE> [--payload <JSON>] [--workspace <DIR>]
```

Load a manifest and run **only a registered program or Skill**, printing the output
JSON. `behavior.provider` defaults to `stub`; an explicitly configured Anthropic
provider makes real model calls. Does not touch the DB or dispatch sinks. `--payload` supplies the trigger payload as
JSON (defaults to `null`; invalid JSON exits non-zero). **No DB or key.**

An identity-bearing Skill agent may declare the `workspace.read` capability overlay. Only
then does the command resolve `--workspace` (or the Git worktree containing the current
directory) and prepare the bounded observation tools
`overlay__workspace-read__read`, `overlay__workspace-read__grep`, and
`overlay__workspace-read__glob`. Paths must be relative to that worktree; absolute paths,
traversal, symlinks, Git internals, noisy build directories, binary files, and excessive
input or output are refused. Agents without the request receive no workspace tools, and the
command performs no Git discovery for them.

**Authority.** Under the default `contained` trust tier both one-off commands install the
deny-all authority, so a workspace request fails before acquiring its provider. Under
`--set trust.tier=local-operator` you are the authority: the command shows what the declaration
asks for, asks once, and runs what you granted; see
[Running agents on your own machine](./local-operator.md). Every decision is recorded:
`shikigami agent run` appends to the action record in the database, and `shikigami agent behavior`
appends JSON Lines to `$XDG_STATE_HOME/shikigami/record.jsonl` (normally
`~/.local/state/shikigami/record.jsonl`, mode 0600). Both take `--workspace DIR|mori://…`,
`--payload JSON|-` and `--no-confirm`.

`shikigami agent behavior` rejects sanctioned-profile requirements before dispatch;
use `shikigami agent run` to resolve those from the database. It also rejects
the `Flow` behavior arm.

→ See [Behaviors](./behaviors.md).

### `shikigami agent run`

```bash
$ shikigami agent run --agent <NAME|FILE> [--from-activity <FILE>] [--workspace <DIR>] [--site <PROVIDER:TARGET>] [--resume <WORKFLOW_ID>] [--wait]
```

Run an agent through the full **kioku** lifecycle — open session, recall prior learnings, run
behavior, record the new learning, complete — and print the across-run report. A bare `<NAME>`
resolves to `agents/<NAME>.dhall`; a path (contains `/` or ends in `.dhall`) is used as-is.

With `--from-activity <FILE>`, it folds an `activity.v1`
envelope (JSON) directly into the agent's memory (payload → content; verb/subject → tags).
**Needs the DB** (`database.connection_string`).

For a normal run, `--payload JSON|-` supplies the trigger payload. Under
`local-operator` the runner checks the repository grant, can acquire the
declared tools, and writes a local report. It can run a durable `CodingAgent`
or `Playbook`. Under deployment tiers the selected composition supplies the
directory, authority and output registrations. Activity ingestion uses
`--from-activity` separately.

`--resume <WORKFLOW_ID>` continues an interrupted run of the same agent from its journal,
for example after the command was killed. Use the original agent and trust tier. Omit
`--workspace` to use the repository recorded in the journal, or pass the same workspace
explicitly. Find the workflow ID with `shikigami local runs list`. The runner reads completed steps
from the journal and reattaches to a `CodingAgent` launcher that is still running. If the
launcher is gone without a result, the run ends `uncertain` and leaves the worktree for you
to inspect. Resuming a finished run prints its recorded result.

`--wait` keeps the command running when the run reaches an approval, until the answer is given
in another terminal. It works under `local-operator` only and not with `--from-activity`. While
it waits, the process keeps its database connections and the lock of each in-place checkout it
opened. It exits 3 when an ask expires unanswered; the run stays parked and `--resume` continues
it. With `--json`, one result is printed at the end.

Under `local-operator`, `--set behavior.provider=claude-code` or `codex` runs a Skill's model
turns through your logged-in vendor CLI, which sees only the run's tools; the run then prints a
`cli-session:` summary line. Any other tier refuses the setting before the run starts. See
[Your Claude Code or Codex login as the model](./local-operator.md#your-claude-code-or-codex-login-as-the-model).

`--site` says where the run's workspace lives: `central` (this host, the default) or a site a
composed pack serves. The stock command composes no such pack. `shikigami-machine-agent-run`
is the same command composed with the machine pack, and `--site machines:<NAME>` places a
local-operator run's workspace on that enrolled machine. See
[Working on an enrolled machine](./local-operator.md#working-on-an-enrolled-machine).

→ See [Memory & Sessions](./memory.md).

### `shikigami agent launch`

```bash
$ shikigami agent launch interactive [--config <FILE>] ...
$ shikigami agent launch unattended agent run|show|list ...
```

`interactive` opens an attended terminal session with a vendor coding agent; `unattended`
mounts the Baikai named jobs a durable coding step starts. The same command is the
`shikigami-agent-launch` executable, which durable coding steps start by name.

→ See [Baikai execution](../operations/baikai-execution.md).

## `shikigami admin`

`shikigami admin` reads and changes a deployed service through its database. It is the
`shikigami-admin` executable from `shikigami-server`. Its help groups
the commands under Agents and runs, Authority, Work, Record, a distribution's Packs, and Earlier
spellings, then the Keiro operator verbs (`wf`, `timer`, `outbox`, `pgmq` and the rest). The
four verb-first commands have object-and-verb spellings: `agents validate`,
`agents render-lifecycle`, `runs enqueue` and `approvals resolve`. The earlier spellings
`validate`, `render-lifecycle`, `enqueue-run` and `resolve-approval` remain accepted, under
`shikigami admin` and at the top level (`shikigami enqueue-run`), and so does every other
top-level administration spelling.

```text
shikigami admin agents validate <FILE>
shikigami admin agents render-lifecycle <FILE>
shikigami admin flows
shikigami admin runs enqueue <AGENT> [--payload <JSON>] [--conversation] [--key <TEXT>] [--workspace <DIR|mori://…>]
shikigami admin approvals resolve <TOKEN> (--approve | --reject <REASON>)
shikigami admin publish-root-grants --policy <FILE> --grants <FILE>
shikigami admin mandates create|inspect|update|cancel ...
shikigami admin grants list [--limit <N>] [--after <AGENT:KIND>]
shikigami admin grants grant <AGENT> <KIND> [--by <WHO>]
shikigami admin grants revoke <AGENT> <KIND> [--by <WHO>]
shikigami admin agents list [--json]
shikigami admin agents sync [--json] [--alias <LEGACY_NAME=agent_...>]
shikigami admin runs show <WORKFLOW-NAME> <WORKFLOW-ID> [--json]
shikigami admin conversations show <CONVERSATION-ID> [--json]
shikigami admin resources inspect <ROOT> [--json]
shikigami admin executions inspect <EXECUTION> [--json] [--after <POSITION>] [--limit <N>]
shikigami admin workers inspect <SESSION> [--json] [--after <POSITION>] [--limit <N>]
shikigami admin workers send|interrupt|cancel|transfer|reconcile|reconcile-checkpoint|integrate ...
shikigami admin objectives create|inspect|history|command ...
shikigami admin objectives trackers bind|command|inspect|proposals|deliveries|operation ...
```

The administration command also mounts Keiro's `wf`, `timer`, `outbox`, `inbox`,
`pgmq`, `projection`, `shard`, `snapshot`, and `stream` commands. See the
[operator CLI](../operations/operator-cli.md) for their usage and mutation previews.

### `shikigami admin agents validate`

```bash
$ shikigami admin agents validate <FILE>
```

Parse a `.dhall` manifest, decode it into the typed `AgentDecl`, and pretty-print it. For a
**skill-agent** it also loads `SKILL.md` and requires `name` and `description`
frontmatter keys, a directory-matching name and a nonempty description. The command also checks output registrations and Flow names against the executable’s composition. Exits 0 on
success, non-zero with a typed error on any load/skill failure. **No DB or key.**

→ See [Getting Started](./getting-started.md), [Writing Agents](./writing-agents.md).

### `shikigami admin agents render-lifecycle`

```bash
$ shikigami admin agents render-lifecycle <FILE>
```

Render a Flow agent's declared lifecycle as a Mermaid state diagram on standard output. Reads
the manifest, resolves its `Flow{name}` against the registered flows, and prints the diagram
for that flow's Keiki transducer. **No DB or key.**

→ See [Flows](./flows.md).

### `shikigami admin runs enqueue`

```bash
$ shikigami admin runs enqueue <AGENT> [--payload <JSON>] [--conversation] [--key <TEXT>] [--workspace <DIR|mori://…>]
```

Enqueue an **addressed run job** for a named agent onto the worker's `shikigami_run_jobs`
queue, independently of its declared trigger. `--payload` is the addressed run payload as JSON. A running
`worker` drains and executes it. `--conversation` selects the conversation
route explicitly (the Kikan binding supplies the Danwa channel); `--key` overrides the idempotency key. By default that key is
derived from the agent and payload, so repeat submissions can deduplicate.
`--workspace` names the repository the run works in, as a Mori identity or an absolute
path; it joins the derived key, so the same request against two repositories is two runs.
A `local-operator` worker opens a queued coding agent's worktree there
([local operator](local-operator.md)).

→ See [Triggers](./triggers.md), [The Living Loop](./living-loop.md).

### `shikigami admin approvals resolve`

```bash
$ shikigami admin approvals resolve <TOKEN> --approve
$ shikigami admin approvals resolve <TOKEN> --reject "reason"
```

Use the private UUID token from the original approval channel. A successful
answer prints `resolved: true` and exits 0. An unknown, expired or consumed
token prints `resolved: false (unknown or already resolved)` and exits 1.
A worker still has to resume the workflow. A notification's relative
[operations link](agent-operations.md#review-an-approval) uses a separate
review reference. Keep the token private, including command output.

**Needs the DB** (`database.connection_string`).

### Publishing operations grants

```bash
shikigami admin publish-root-grants --policy next-policy.json --grants next-grants.json
```

This replaces write authority on the configured primary. It requires inspection
configuration and a migrated database. Close admission before rollout. Stage
two private files for the same deployment and higher revision. The policy
defines operators with fresh credentials. The grant manifest names the complete
set of exact root assignments and optional run commands using trusted owner
IDs. Decision authority comes from the staged operator policy.

Publication revokes prior grants. Only after success, atomically replace
`grantsFile` with the staged policy on every host. If the result is uncertain,
verify the committed revision and assignments before switching files. See
[policy publication](../../contracts/operations/v1/README.md#publish-root-grants-in-a-disposable-qualification-environment)
and [deployment precautions](../operations/shikigami-ui.md#authority-and-exposure).
Use [agent operations](agent-operations.md) to preview and confirm individual
actions. The `grants` commands below manage sink permissions separately.

### `shikigami admin grants`

```bash
$ shikigami admin grants list [--limit <N>] [--after <AGENT:KIND>]
$ shikigami admin grants grant <AGENT> <KIND> [--by <WHO>]
$ shikigami admin grants revoke <AGENT> <KIND> [--by <WHO>]
```

Inspect and change the per-agent sink permission table that gates every dispatch. `KIND` is one
of `KawaDigest`, `KizashiSignal`, `ReiAction`, `DanwaConversation`, `ChannelEgress`. `list`
pages most-significant first (1–200 rows, default 50); `--by` is recorded in the table's
`granted_by` / `revoked_by` column. A worker picks a change up on its next dispatch — there is
no cache to invalidate. **Needs the DB** (`database.connection_string`).

→ See [Sinks](./sinks.md).

### `shikigami admin record`

```bash
$ shikigami admin record list [--run <WORKFLOW-ID>] [--refusals | --kind <PREFIX>] [--limit <N>] [--json]
```

Print the action record: one event per authority decision and per external effect, the most
recent `N` (1–1000, default 50) printed oldest first. Each line shows the time, run, agent,
principal, tier and kind, then the action tag, resource, decision and who decided, for example:

```text
2026-11-15T15:44:28Z 0c28b4fb-… triage-note shikigami.agent.v2.… unspecified authority.decided emit_output kizashi.signal:person:nadeem refused unavailable: … (source: none)
```

`--refusals` keeps only decisions that did not allow; `--kind authority.` keeps kinds with that
prefix; `--json` prints JSON Lines. A decision whose record append fails is refused, so every
action that ran has a row. **Needs the DB** (`database.connection_string`).

```bash
$ shikigami admin record check --run <WORKFLOW-ID> [--json]
```

Read one run's whole record and check it against the kernel invariants. Every admitted run
appends `run.admitted` (the declaration digest it pins, its trigger, idempotency key, resource
root or lease, the directory's answer for its principal and where its outputs go) and
`run.finished`; a delivered output appends `output.delivered`. The check reports:

| Invariant | Violation |
| --- | --- |
| K1 | an event names no principal, the run acts for a second principal, or a paused principal acted |
| K2, K3 | an effect has no earlier allowed `authority.decided` for its exact action and resource |
| K4 | no `run.admitted`, or one that pins no declaration digest |
| K5 | the admission names neither a resource root nor a lease |
| K6 | an effect names no journaled step, or one effect is recorded twice |
| K8 | more than one run was admitted under the run's idempotency key |

K7 (observed content is evidence, never instruction) holds by construction and is not read
from the record. An effect entry that names no action (`process.finished`, `tool.called`) is
counted as unchecked rather than passed:

```text
record check: 4 events, 1 effects paired with a decision and a step; K1 K2/K3 K4 K5 K6 K8 hold (K7 by construction)
```

Exit 0 when nothing is broken, 1 when a violation is printed, 2 when the run has no events or
more than 10,000. `--json` prints one object with the kinds, the invariants held and each
violation.

### Objectives

These administrative commands use the migrated database and shared
configuration flags. Objective and tracker mutations act as the configured local
operator. The remote `shikigami api` commands cover agents and runs;
use these commands for the additional surfaces.

```bash
shikigami admin --config config.json objectives inspect OBJECTIVE_ID --after 0 --limit 20 --json
shikigami admin --config config.json objectives history OBJECTIVE_ID --limit 20 --json
shikigami admin --config config.json objectives trackers inspect OBJECTIVE_ID --json
```

Objective creation and conditional commands use JSON documents, stable operation
keys and expected revisions. Tracker commands retain their own operation keys,
proposal pages and delivery receipts. See [objectives](objectives.md) and
[external trackers](objective-trackers.md) for the exact documents and retry rules.
Objective inspection includes bounded adaptive hierarchy, decision and accounting
metadata; follow both page cursors as described in
[finite adaptive delivery](adaptive-delivery.md).

### Durable execution and continuing workers

`resources inspect` reports root limits, held reservations, actual usage and unknown
attempts. `executions inspect` pages accepted operation metadata (1–20 per page)
without revealing transcript bodies. `workers inspect` pages assignments/results,
owner epochs and pending checkpoints/handoffs. These reads require the database.
See [resource accounting](../operations/execution-resources.md),
[execution recovery](../operations/durable-execution.md) and the
[operator command forms](../operations/operator-cli.md).

Worker mutations require stable operation keys, fresh parent authority and the
relevant revision/epoch. With objective tracking and trusted associations configured,
the CLI uses the authoritative checkpoint/ownership providers for follow-ups and
integration. Transfer additionally requires the process-backed workspace supervisor;
file-only workspace settings cannot fence a former writer. See
[workspace setup](../operations/workspaces.md) and the
[accepted worker matrix](../evidence/plan-84/acceptance.md) for the qualified
configuration and recovery boundaries.

## `shikigami api`

`shikigami api` calls a running server through the typed client; it is the `shikigami-client`
executable. `shikigami api health [--server URL]` queries both probes (default server
`http://localhost:8080`). It also provides these HTTP commands. Each accepts `--server URL` with
the same localhost default:

```text
shikigami api [--token TOKEN] agents list [--first N] [--after CURSOR]
shikigami api [--token TOKEN] agents show NAME
shikigami api [--token TOKEN] runs request AGENT --key KEY [--payload JSON]
shikigami api [--token TOKEN] runs show AGENT RUN_ID
shikigami api [--token TOKEN] runs list AGENT [--first N] [--after CURSOR]
shikigami api [--token TOKEN] runs wait AGENT RUN_ID [--timeout SECONDS] [--interval SECONDS]
```

`runs request` asks the HTTP API to accept a run; `shikigami admin runs enqueue` writes a job to
the queue directly, under the database's authority. The two keep different verbs because they are
different operations.

The global token falls back to `SHIKIGAMI_API_TOKEN`. List sizes default to 50;
the API maximum is 200. Request payload defaults to `{}`. First acceptance prints
`accepted RUN_ID`; matching request replay prints `replayed RUN_ID`, followed by
the same resource Location. Neither response is a terminal result.

Wait defaults to a 600-second timeout and a 5-second interval. Exit codes are 0
for success, 1 for failure/cancellation, 2 for timeout, and 3 for a transport or
problem response. History lists HTTP acceptance receipts; use `runs show` for
lifecycle. The [HTTP API guide](http-api.md) covers setup, authentication,
idempotency, state meanings, and dead-letter retention.

For local database inspection, `shikigami admin runs show shikigami.agent-run RUN_ID
--json` includes the same derived lifecycle alongside workflow and session
objects. It also works for HTTP acceptances before a workflow exists, with those
objects null. See the [operator runbook](../operations/operator-cli.md).

## `shikigami db`

```bash
$ shikigami db plan | status | verify | list | check | verify-schema
$ shikigami db up | repair
$ shikigami db new <SLUG>
```

Use `verify` to check the ledger and `verify-schema` to compare the live
PostgreSQL 18 schema. Before upgrading an existing database, follow the
[Keiro 0.29 rollout](../operations/keiro-0.29-rollout.md) and
[operations restore procedure](../operations/shikigami-ui.md#upgrade-and-rollback).

`shikigami db` manages the database schema through the `shikigami-migrate` executable from
`shikigami-migrations`. It reads `DATABASE_URL` itself, not the shared configuration
([Configuration](../operations/configuration.md)); `shikigami db --help` groups its commands
under Inspection, Execution and Authoring.

### `just` recipes (database)

| Recipe | Effect |
| --- | --- |
| `just create-database` | create the dev DB if missing, then `just migrate` (idempotent) |
| `just migrate` | apply Kiroku, Keiro, Kioku, PGMQ and Shikigami components and reconcile read models |
| `just migrate-status` | inspect the migration status |
| `just new-migration <slug>` | scaffold the next numbered migration file and append it to the manifest |

→ See [Getting Started](./getting-started.md).

---

## Daemons

Each long-running role is its own executable, named in unit files rather than reached through
a plane, so an operator can scale, restart, and roll them out independently, and because one
process could not honestly link both the HTTP server and the worker implementations. See
[the package architecture](../architecture/packages.md).

`shikigami-server` serves the [public HTTP API](http-api.md) and optionally
[private agent operations](agent-operations.md) on its inspection listener.
`shikigami-openapi` regenerates
`docs/api/openapi.json` (it takes no arguments and writes the file), and
`shikigami-workspace-supervisor` is the process-backed workspace supervisor
([workspace setup](../operations/workspaces.md)).

One wrinkle worth knowing: `cabal run shikigami-server` is ambiguous, because the name is both a
package and one of that package's two executables. Disambiguate it:

```bash
$ cabal run shikigami-server:exe:shikigami-server
```

### `shikigami-worker`

```bash
$ shikigami-worker [--agents <DIR>]
```

Boot the supervised worker. Loads every `.dhall` in `--agents`, then drains
`shikigami_run_jobs`: for each job, run the agent's behavior, deliver its (permission-gated)
outputs through the adapters the composed packs register, and record a kioku session.
Default: `--agents agents`.

The stock worker registers no output kind, so its declarations keep their results in the
journal. The Kikan distribution's `kikan-shikigami-worker` registers the five Kikan outputs
and reads their endpoints from the binding's settings: set them with `--set`, for example
`--set sinks.kawa.base_url=http://localhost:8088`, or with their variables
(`SHIKIGAMI_SINKS_KAWA_BASE_URL` and so on). The worker flags `--kawa-url`, `--kizashi-url`,
`--kanmon-url`, `--danwa-url` and `--danwa-agent` were removed with the kernel keys they set
(plan 135, M3).
**Needs the DB** (`database.connection_string`). `behavior.provider=claude-code` or `codex` needs
`trust.tier=local-operator`; with any other tier the worker refuses to start. See
[A worker on your login](./local-operator.md#a-worker-on-your-login).

→ See [The Living Loop](./living-loop.md).

### `shikigami-scheduler`

```bash
$ shikigami-scheduler [--agents <DIR>]
```

Arm Schedule triggers and drive Keiro timer firing. Loads every `.dhall` in `--agents`
(default `agents`), computes each schedule agent's next due minute, and arms a Keiro timer for
it; the same loop fires due timers, including approval timeouts.
**Needs the DB** (`database.connection_string`).

→ See [Triggers](./triggers.md).

## Distributions

A distribution's command is the `shikigami` front door under the distribution's name:
`kikan-shikigami` and `shikigami-examples` have the same five planes, `version` and
`completions` (`source <(kikan-shikigami completions bash)`). `agent run` and the
administration plane are composed with the distribution's packs, so
`kikan-shikigami agent run --site machines:NAME` and `kikan-shikigami admin machines list`
work; the other planes are the stock ones. Its top-level administration spellings are the
stock ones plus the verbs its packs add, so `kikan-shikigami machines list` and
`kikan-shikigami stub-kawa` keep working.

A use case that ships as a flow pack adds its verbs to the administration plane of a
distribution composed with it. `kikan-shikigami` has every `shikigami admin` command and:

```text
kikan-shikigami proposals inspect|list|candidates|admissions|prune ...
kikan-shikigami proposals policy install|list|revoke ...
kikan-shikigami watchdog inspect [--agents DIR] [--grace SECONDS] [--fail-when-overdue] [--json]
kikan-shikigami watchdog episodes [--open] [--objective ID] [--after ID] [--limit N] [--json]
kikan-shikigami watchdog findings EPISODE_ID [--after ID] [--limit N] [--json]
```

For the Kikan admin command use `cabal run kikan-shikigami:exe:kikan-shikigami -- …`. Its
stream intake runs as its own roles:

```text
kikan-shikigami-consume-stream [--agents <DIR>] [--broker <HOST:PORT>] [--topic <TOPIC>] [--group <GROUP>] [--include-agent-actors]
kikan-shikigami-consume-events [--agents <DIR>] [--broker <HOST:PORT>] [--topic <TOPIC>] [--group <GROUP>]
```

The machine pack ships its own executables in `machine-distribution`. They are documented in
[Enroll and run machines](../operations/machines.md):

```text
shikigami-machine-admin machines offer|approve|revoke|relocate|list|inspect ...
shikigami-machine-gateway
shikigami-machine enroll|run|reload|containment|status|check-policy ...
shikigami-machine-agent-run --agent <NAME|FILE> --site machines:<NAME> ...
```

### Proposals and watchdog inspection

```bash
kikan-shikigami --config config.json proposals inspect --fail-when-exhausted --json
kikan-shikigami --config config.json proposals list --status pending --json
kikan-shikigami --config config.json proposals candidates --principal agent_shikigami_proposer --json
kikan-shikigami --config config.json proposals admissions --json
kikan-shikigami --config config.json proposals policy list --json
```

Proposal inspection includes configured observers even when they have no usage,
and reports live policy capacity. `--fail-when-exhausted` exits nonzero when an
observer window is full. Policy installation takes `--file FILE`; revocation takes
`POLICY_ID --expected-revision N`. Revocation stops fresh admission and leaves
already admitted work under its objective/root controls. See
[proposal operations](../operations/unrequested-work.md) for setup, policy
documents, filtering and pruning, and [unrequested work](unrequested-work.md) for
the person's acceptance path.

```bash
kikan-shikigami --config config.json watchdog inspect --agents packs/flow-pack-watchdog/agents --fail-when-overdue --json
kikan-shikigami --config config.json watchdog episodes --open --limit 20 --json
kikan-shikigami --config config.json watchdog findings EPISODE_ID --limit 20 --json
```

Watchdog reads use the configured principal and observation scope. `inspect`
requires the actual scheduled `watchdog-sweep` declaration (`--agents` defaults
to `agents`). It distinguishes the latest attempt from the last completion.
`--grace` defaults to 60 seconds and must be nonnegative. With
`--fail-when-overdue`, exit 2 means overdue, no completion or an uncomputable
schedule. Configuration/storage failures fail the command. Episode and finding
pages default to 20 and accept 1–100 entries with `--after` cursors; episodes also
filter by objective and open state. See [watchdog notices](watchdog.md) and
[watchdog operations](../operations/watchdog.md). These checks can run independently
of the supervised workflows; HTTP readiness and liveness do not include them.

### `kikan-shikigami stub-kawa` and `kikan-shikigami stub-kanmon`

```bash
$ kikan-shikigami stub-kawa --port <PORT> [--republish-topic <TOPIC>] [--broker <HOST:PORT>]
$ kikan-shikigami stub-kanmon --port <PORT> [--allow-conversation <KEY>]
```

The Kikan service stubs are verbs of the Kikan distribution's admin command,
`kikan-shikigami` (from `packs/kikan-shikigami`); the stock `shikigami` command does not
offer them. Each requires the bearer token the binding's outputs send, read from
`credentials.sinks.kawa.token` (`SHIKIGAMI_KAWA_TOKEN`) or
`credentials.sinks.kanmon.token` (`SHIKIGAMI_KANMON_TOKEN`).

`stub-kawa` runs the **kawa ingest doorway stub** (contract C2). Accepts
`POST /v1/sources/{source_id}/events`, returns `{ "activity_id": "<uuid>", "deduplicated": false }`,
enforces idempotency on `(source, source_event_id)`, and logs each envelope. With
`--republish-topic` (and `--broker`) it re-publishes each accepted envelope onto that Kafka
topic — the mechanism that **closes the living loop**.

`stub-kanmon` runs the authenticated Kanmon channel-action route, accepting only the
conversations given with `--allow-conversation` (default `conv_55012`).

→ See [The Living Loop](./living-loop.md), [Sinks](./sinks.md).

### `kikan-shikigami publish-fixture`

```bash
$ kikan-shikigami publish-fixture <FILE> [--broker <HOST:PORT>] [--topic <TOPIC>]
```

Publish one Activity Envelope (JSON) onto the activity stream **with the required `keiro-*`
headers** so the keiro inbox accepts it. Defaults: `--broker 127.0.0.1:9092`,
`--topic activity.v1`. Useful for driving the stream from fixtures (`fixtures/*.json`). It is a
verb of the Kikan distribution's admin command, because no stock package links a Kafka client
(plan 135, M5); unlike the consumers it takes its broker and topic as flags, not settings.

→ See [The Living Loop](./living-loop.md).

### `kikan-shikigami-consume-stream`

```bash
$ kikan-shikigami-consume-stream [--agents <DIR>] [--broker <HOST:PORT>] [--topic <TOPIC>] [--group <GROUP>] [--include-agent-actors]
```

The Kikan distribution's stream consumer (the stock role set has no consumer). Consume the
`activity.v1` stream, reconstruct each envelope (deduped via the keiro idempotent
inbox), match it against every declared **Stream** agent's predicate, and enqueue a run job per
match. Defaults: `--agents agents`, `--broker 127.0.0.1:9092`, `--topic activity.v1`,
`--group shikigami-stream`.

`--include-agent-actors` matches agent-produced activities too (meta-detectors); **off by
default** is the feedback guard.

→ See [Triggers](./triggers.md), [Detectors](./detectors.md).

### `kikan-shikigami-consume-events`

```bash
$ kikan-shikigami-consume-events [--agents <DIR>] [--broker <HOST:PORT>] [--topic <TOPIC>] [--group <GROUP>]
```

The Kikan distribution's event consumer. Consume a public integration-event topic, reconstruct each Keiro integration event, match it
against declared **Event** agents by `eventType`, and enqueue a run job per match. Defaults:
`--agents agents`, `--broker 127.0.0.1:9092`, `--topic danwa.message-addressed.v1`,
`--group shikigami-events`.

Use this for Danwa addressed-message events. Danwa publishes
`danwa.message-addressed-to-agent` on `danwa.message-addressed.v1` when Danwa integration
events are enabled. Shikigami consumes that public topic only; it does not read Danwa's
database, event store, read models, or outbox tables.

→ See [Triggers](./triggers.md), [The Living Loop](./living-loop.md).

## Earlier names

Each plane is also an executable, and earlier releases documented the executables. These
spellings and the plane spellings run the same command:

| Earlier spelling | Plane spelling | Still works |
| --- | --- | --- |
| `shikigami-local VERB` | `shikigami local VERB` | yes; it also takes the hooks `gate`, `mcp-bridge` and `tool-attempt` |
| `shikigami-local runs`, `runs <RUN-ID>`, `approvals`, `grant`, `revoke` | `shikigami local runs list`, `runs show`, `grants`, `grants add`, `grants revoke` | yes, under both spellings |
| `shikigami-agent-run ...` | `shikigami agent run ...` | no; the executable was removed |
| `shikigami-run-behavior ...` | `shikigami agent behavior ...` | no; the executable was removed |
| `shikigami-agent-launch ...` | `shikigami agent launch ...` | yes; durable coding steps start it by name |
| `shikigami-client ...` | `shikigami api ...` | yes |
| `shikigami-migrate ...` | `shikigami db ...` | yes |
| `shikigami-admin ...` | `shikigami admin ...` | yes |
| `shikigami validate`, `render-lifecycle`, `enqueue-run`, `resolve-approval` | `shikigami admin agents validate`, `agents render-lifecycle`, `runs enqueue`, `approvals resolve` | yes, with and without `admin` |
| `shikigami VERB` for another administration verb | `shikigami admin VERB` | yes |

The administration commands may still be typed without `admin`, as earlier releases spelled
them: `shikigami validate FILE`, `shikigami runs show ...`, `shikigami --json wf list` and the
rest keep working with the same output. Only the commands that existed when this surface was
pinned are accepted that way; a newer administration command is reached as
`shikigami admin VERB`.
