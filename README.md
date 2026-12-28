# Shikigami

Shikigami runs agents declared in Dhall, from a local repository task to a
durable workflow with multiple workers and human approvals. Use the stock
`shikigami` command for local work or run the server, worker and scheduler
against PostgreSQL. The Kikan distribution adds organizational workflows
and service integrations.

| I want to… | Start here |
| --- | --- |
| Try an agent without a database or model key | [Quick start](#quick-start) |
| Automate a task in my checkout | [Routine agents](docs/user/routine-agents.md) and [local grants](docs/user/local-operator.md) |
| Run a coding agent or a multi-repository procedure | [Behaviors](docs/user/behaviors.md) and [playbooks](docs/user/playbooks.md) |
| Submit a run from another service | [Public HTTP API](docs/user/http-api.md) |
| Find a wait, review an approval or recover a command receipt | [Agent operations](docs/user/agent-operations.md) |

## Why The Name

The project name is written as **式神** and read **Shikigami**.

In Japanese folklore, a shikigami is a summoned spirit-servant bound to its
master's will. That is the intended metaphor here: a small, declared agent that
can be summoned by the system to observe, decide, coordinate, and act within the
authority it has been granted.

Within **Kikan** (機関), the AI-native organization platform, Shikigami is the
augmentation-layer runtime for autonomous system agents. Kikan is the broader
institutional mechanism: humans, agents, memory, awareness, conversations, and
flows working as one inspectable system. Shikigami is one way that mechanism acts.

## What It Does

A [declaration](docs/user/writing-agents.md) selects behavior, trigger,
outputs, identity and memory policy. A manual request, schedule or event can
start a run. Choose a registered program, a Skill with authorized tools, a
coding agent, a playbook or a compiled [Haskell Flow](docs/user/flows.md).
A coordinating Skill can assign work to continuing workers.

Durable runs retain decisions, model and tool receipts, and pending waits
across restarts. A [validated commit](docs/user/http-api.md#follow-status-and-history)
can tie success to checks on the exact workspace tree. The
[capability catalog](docs/capabilities/index.md) lists prerequisites, evidence
and limits for each feature. Its [maintenance guide](docs/capabilities-maintenance.md)
explains how to check the catalog.

The Kikan distribution can consume activity and addressed messages and deliver
authorized Kawa digests, Kizashi signals, Rei actions and Danwa conversations.
The [living loop](docs/user/living-loop.md) shows how outputs and memory
influence later work.

## Repository Shape

Seven stock Cabal packages share the kernel with optional packs and distributions.
See [docs/architecture/packages.md](docs/architecture/packages.md) for the authoritative map.

```text
shikigami-core/        Domain: declarations, agent runs, behaviors, flows, sinks, memory
shikigami-core/src/Shikigami/Flow/
                       Haskell Flow DSL definitions and registered flow bodies
shikigami-agent/       The shikigami command, local tasks and one-off agent runs
shikigami-api/         Public HTTP contract: route records, DTOs, OpenAPI generation
shikigami-server/      Public API, optional private operations and shikigami-admin
shikigami-workers/     Supervised background loops: queue, streams, scheduler, timers
shikigami-client/      Typed HTTP client derived from the served route type
shikigami-migrations/  Database migrations for Shikigami and composed Kioku state
packs/                 Flow packs, bindings and distributions
contracts/operations/  Private operations HTTP and WebSocket contracts
domain/                The checked keiro-dsl service specification
agents/                Example and proof agent declarations
schema/                Dhall schema for declared agents (Git submodule)
docs/architecture/     Package map, implementation order, domain inventory
docs/adr/              Architecture decision records
docs/user/             User guide and CLI reference
docs/use-cases/        User journeys and acceptance scenarios
docs/capabilities/     Evidence-backed OKF capability catalog
docs/plans/            ExecPlans for the runtime build-out
docs/initial-spec.md   Original architecture spec
```

## Quick Start

Initialize the [schema submodule](mori://shinzui/shikigami-schema) before
entering the development shell. The [dependency cohort](docs/dependency-cohort.md)
describes the sources pinned in [cabal.project](cabal.project).

```sh
git submodule update --init
nix develop
```

Build the tutorial commands inside the shell.

```sh
cabal build exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-migrate
just cli-bin
export PATH="$PWD/build/cli-bin:$PATH"
```

`just cli-bin` links the built executables where `shikigami` can find them.
For an installation with shell completion, see [Installing](docs/user/getting-started.md#installing).

Validate a stock Skill and run a deterministic program. Neither step needs
PostgreSQL or a model key.

```sh
shikigami admin agents validate agents/proof/portable-note.dhall
shikigami agent behavior --agent agents/proof/code-researcher.dhall
```

For an existing database, read the [Keiro 0.29 rollout](docs/operations/keiro-0.29-rollout.md)
before switching writers. For a fresh local setup, start the bundled
PostgreSQL service in a separate dev-shell terminal.

```sh
process-compose up
```

It creates and migrates the database after PostgreSQL is ready. If PostgreSQL is
already running, create and migrate explicitly:

```sh
just create-database
```

Run the Skill from this checkout. Review the repository grant at the prompt.
The default stub exercises the lifecycle and writes a private local report.

```sh
shikigami local run agents/proof/portable-note.dhall "Summarize this note: the build passed."
shikigami local runs list
```

Use [Getting Started](docs/user/getting-started.md) for setup and the
[local operator guide](docs/user/local-operator.md) to select a real model.

## Main Commands

Use `shikigami local` and `shikigami agent` on this machine. Use
`shikigami admin`, `shikigami api` and `shikigami db` to manage a service.
Long-running roles have separate executables so operators can scale and
restart them independently.

```text
shikigami local runs explain <RUN-ID>
shikigami local runs watch <RUN-ID> [--json]
shikigami local runs usage <RUN-ID>
shikigami local approvals pending
shikigami api runs request <AGENT> --key <KEY>

shikigami admin agents validate <FILE>    # administrative, from shikigami-server
shikigami admin agents render-lifecycle <FILE>
shikigami admin runs enqueue <AGENT> [--payload <JSON>]
shikigami admin grants list|grant|revoke

shikigami agent behavior --agent <FILE> [--workspace <DIR>]  # one-off, from shikigami-agent
shikigami agent run --agent <NAME|FILE> [--workspace <DIR>]

shikigami-worker [--agents <DIR>]      # long-running, from shikigami-workers
shikigami-scheduler [--agents <DIR>]

kikan-shikigami-consume-stream [--agents <DIR>]  # stream intake, Kikan distribution only
kikan-shikigami-consume-events [--agents <DIR>]

shikigami-server                       # the public HTTP API
shikigami db up                        # database migrations
```

The [CLI reference](docs/user/cli.md) covers all five command groups.
For the deployed service, `shikigami api` uses the public listener.
[Operations v1](contracts/operations/v1/README.md) runs on the server's
optional loopback inspection listener with separate operator grants.
It provides fleet views, live run graphs, usage, an approval inbox and
previewed controls. Writes default to disabled. This repository supplies
the API and a [qualification kit](docs/evidence/operations/README.md).
The browser application and managed deployment are separate work.

## Documentation

- [Use cases](docs/use-cases/index.md) connect intended outcomes to feature coverage,
  improvement requests, existing plans, and acceptance scenarios. Start with
  [adaptive autonomous delivery](docs/use-cases/adaptive-autonomous-delivery.md)
  or [supervising a run](docs/use-cases/supervise-agent-runs.md).
- [User guide](docs/user/README.md) explains the declared-agent model.
- [Getting started](docs/user/getting-started.md) covers local setup and the
  first validate/run path.
- [Writing agents](docs/user/writing-agents.md) explains the Dhall declaration
  schema.
- [Triggers](docs/user/triggers.md), [behaviors](docs/user/behaviors.md),
  [sinks](docs/user/sinks.md), and [memory](docs/user/memory.md) cover the four
  main runtime parts.
- [Flows](docs/user/flows.md) covers the embedded Haskell DSL and
  [typed decisions](docs/user/typed-decisions.md).
- [Baikai execution](docs/operations/baikai-execution.md) covers provider options
  and foreground launches. [The Skill model guide](docs/user/local-operator.md#your-claude-code-or-codex-login-as-the-model)
  explains using a Claude Code or Codex login with authorized tools.
- [The living loop](docs/user/living-loop.md) shows Shikigami operating end to
  end with the stream and stub services.
- [Operator CLI](docs/operations/operator-cli.md),
  [configuration](docs/operations/configuration.md), and
  [action authorization](docs/operations/action-authorization.md) cover deployment.
- [Workflow versioning](docs/workflow-versioning.md) governs durable code changes.
- [Initial architecture spec](docs/initial-spec.md) records the original design
  and Kikan contract context.

## Status

The [stock operations trials](docs/operations/shikigami-ui.md#recorded-stock-profile)
cover one server on macOS arm64. Linux checks covered binary versions and
migrations. Larger deployments and optional workspace providers need separate
qualification. [Finite adaptive delivery](docs/user/adaptive-delivery.md)
has deterministic recovery evidence. Its live-model trial and trusted billing
reconciliation remain open.
