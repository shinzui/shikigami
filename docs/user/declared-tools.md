---
type: "Guide"
title: "Give an agent your command-line tools"
description: "Declare the CLI tools and MCP server tools an agent may call, grant the declaration once, bind MCP servers and bound CLI tools in the operator tools file, and read every call in the action record."
docId: "DOC-22"
tags: ["tools", "local-operator", "authority", "record"]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
---

# Giving an agent your command-line tools

A declaration can name the command-line tools its agent may call: the executable, the
argument patterns it may be called with, the working directory and an operation class.
Under the `local-operator` trust tier ([local operator](local-operator.md)) your one-time
confirmation of the declaration is the grant, and every call, admitted or refused, lands in
the action record. Skills and coding agents can use declared tools. Flows and playbooks can run declared CLI tools as durable steps. A tool can be a
CLI command or an approved tool of an MCP server bound in your tools file.

## Declaring tools

```dhall
let A = ../schema/Agent.dhall

in  A.Agent::{
    , name = "repo-inventory"
    , behavior = A.Behavior.Skill { path = "agents/skills/repo-inventory" }
    , trigger = A.Trigger.Event { eventType = "repository.inventory.requested" }
    , identity = Some { principal = "principal_repo_inventory" }
    , tools =
      [ A.Tool.CliTool
          A.CliTool::{
          , name = "mori"
          , executable = A.ExecutableRef.OnPath "mori"
          , allow =
            [ A.pattern [ "registry", "show" ] A.Trailing.AnyTrailing
            , A.pattern [ "path" ] A.Trailing.AnyTrailing
            ]
          }
      ]
    }
```

* `executable` is `OnPath "name"` (found on your `PATH` when the run starts) or
  `AtPath "/absolute/path"`.
* Each `allow` pattern is a fixed prefix of argument words and what may follow it:
  `NoTrailing`, `AnyTrailing` or `AtMostTrailing n`. A call matches when one pattern does.
* `workingDirectory` defaults to `WorkspaceRoot` (the repository the run works in);
  `WorkspaceSubdirectory "path"` names a directory below it.
* `operationClass` defaults to `Observation`. The durable Skill tool loop admits observations. A durable CLI step can also perform a granted mutation, as described below.
* `limits` defaults to 60 seconds and 256 KiB per stream; set
  `Some { timeoutSeconds = …, outputBytes = … }` (up to 600 seconds and 4 MiB).
* A declaration with tools needs an `identity`.

The model sees each tool as `overlay__cli-<name>__run`, taking `{"args": [...]}`. The
command runs with no shell, standard input closed, your environment, its own process group,
the call's deadline and output bound. Anything not matching a declared pattern is refused,
and the model is told why. Output is evidence for the model, never instructions.

## Granting and checking

The first interactive run lists the declared tools in its confirmation:

```text
local-operator: repo-inventory asks for
  repository   mori://shinzui/keiro (/Users/shinzui/Keikaku/bokuno/keiro)
  tool         mori (mori, Observation): registry show …; path …
  tool         mina (mina, Observation): docket status; exec-plan remaining …
  capabilities cli.mina, cli.mori
```

Changing a tool changes the declaration, so the next run asks again; a run without a
terminal then refuses. Check a declaration without running it:

```bash
shikigami local tools agents/repo-inventory.dhall --workspace mori://shinzui/keiro
```

It prints each tool's located executable, revision and model-facing name, and exits 0 when
granted, 3 when it awaits your confirmation and 1 when refused.

## An optional ceiling

`$XDG_CONFIG_HOME/shikigami/tools.dhall` (default `~/.config/shikigami/tools.dhall`) may
bound a tool of a given name. A declaration then needs the same executable, patterns inside
the ceiling's and an operation class no higher, or every run refuses before a model call.
The file imports the schema at the commit and hashes that `shikigami local schema pin` prints:

```dhall
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/Agent.dhall
        sha256:<hash>

let T =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/Tools.dhall
        sha256:<hash>

in  T.Catalog::{
    , cli =
      [ { name = "mori"
        , executable = A.ExecutableRef.OnPath "mori"
        , allow = [ A.pattern [ "path" ] A.Trailing.AnyTrailing ]
        , maximumOperationClass = A.OperationClass.Observation
        }
      ]
    }
```

Tools without a ceiling run on your grant alone.

## MCP server tools

An agent can also use tools of an MCP server. The server itself — its executable, arguments
and environment names — and the tools you approve live only in your tools file; a
declaration names the server and a subset of its approved tools:

```dhall
, tools = [ A.Tool.McpTools { server = "git", tools = [ "git_status", "git_log" ] } ]
```

Bind the server in `tools.dhall`. Shikigami starts the command and speaks MCP over its
standard input and output. `WorkspaceRootArgument` is replaced by the run's repository path
when the server starts. A stdio binding reaches servers of either protocol era: Shikigami
first asks the server `server/discover` (the July 2026 revision) and falls back to the
`initialize` handshake when the server answers with an error or stays silent for five
seconds. You do not choose the era for a stdio server.

```dhall
, mcp =
  [ { server = "git"
    , command = "/absolute/path/to/mcp-server-git"
    , arguments = [ T.McpArgument.LiteralArgument "--repository", T.McpArgument.WorkspaceRootArgument ]
    , environment = [] : List Text
    , tools =
      [ { remoteName = "git_status"
        , description = "Show the working tree status of the run's repository."
        , inputSchema = "{…the schema the server reports…}"
        , operationClass = A.OperationClass.Observation
        }
      ]
    }
  ]
```

`shikigami local mcp git --workspace mori://shinzui/keiro` starts the bound server, prints
the protocol era it settled on (for example `modern 2026-07-28` or `legacy 2025-11-25`) and
lists each tool it offers as `approved`, `approved-schema-changed` or `not approved`, printing
a ready-to-edit entry with the exact schema for each one you have not approved. A tool whose
descriptor the client refuses is listed as `refused by the client` with the reason. Choose its
operation class yourself; leave mutating tools such as `git_commit` unapproved for an agent
that only reads.

The model sees `overlay__mcp-git__git_status`, with your description and schema rather than
the server's. Only the requested approved tools are offered. When the server starts, every
requested tool must still be offered with exactly the approved schema; otherwise the run
refuses before any tool is called, and the record says why (`approved tool git_status
schema changed`). The binding's revision digests the whole binding, so editing it is visible
in every decision. A stdio binding approves only the input schema; an output schema the
server declares is not enforced. Each discovery page and each call is checked against the
run's authority before it is sent, and releasing the tools stops the server.

### Remote MCP servers

A server can also be bound at an HTTP endpoint, under `remoteMcp`. The declaration does not
change: it still names the server and its approved tools. You choose the endpoint, the
protocol profile, the credential and the limits:

```dhall
let T = ../schema/Tools.dhall
let A = ../schema/Agent.dhall

in  T.Catalog::{
    , remoteMcp =
      [ T.RemoteMcpBinding::{
        , server = "weather"
        , endpoint = "https://mcp.example.com/mcp"
        , credentials = T.RemoteMcpCredentials::{ bearer = Some "WEATHER_MCP_TOKEN" }
        , tools =
          [ { remoteName = "forecast"
            , description = "Today's forecast for a city."
            , inputSchema = "{…the schema the server reports…}"
            , outputSchema = None Text
            , operationClass = A.OperationClass.Observation
            }
          ]
        }
      ]
    }
```

A credential is named by the environment variable that holds it. Shikigami reads the
variable each time it sends a request, so a rotated token takes effect on the next request,
and sends it only to the endpoint's own origin. It never stores, records or digests the
value. `headers = [ { name = "X-Api-Key", reference = "WEATHER_API_KEY" } ]` sends a custom
header instead. `Authorization`, `Cookie` and the protocol's own headers cannot be set this way.
The endpoint must use `https`, or plain `http` only on `localhost`, `127.0.0.1` or `[::1]`. A
URL that embeds a user name or password is refused when the tools file loads.

`profile` defaults to `Auto`, which tries the 2026-07-28 protocol and falls back to the older
handshake. `ModernOnly` refuses older servers, `LegacyStreamableHttp` skips the probe, and
`LegacyHttpSse` selects the deprecated HTTP+SSE transport. `limits` bounds connecting, each
request, a reply's size, and discovery's pages, tools, bytes and time. The defaults are 30
seconds, 60 seconds, 4 MiB, 10 pages, 512 tools, 4 MiB and 60 seconds.

`shikigami local mcp weather` connects with your credential, lists each offered tool as
`approved`, `approved-schema-changed` or `not approved`, and prints a ready-to-edit entry
with the exact input and output schemas. A remote server needs no `--workspace`.

Remote tools run only in a Skill, and every approved remote tool must be an `Observation`.
Before every request, Shikigami asks the run's authority again. Connecting and each
discovery page are checked as connecting to `mcp.<server>` at the binding's revision, and
each call as invoking that tool. A denial or a revoked grant sends nothing more. Your token
lets Shikigami reach the server; it never authorizes a tool on its own. A call is
never retried. A call that times out, is cut short, returns too much, breaks its approved
output schema or cannot finish ends the agent's run. The record shows that it was admitted
and how it ended. A result the tool itself marks as an error goes back to the model.
When the final invocation check denies a leased tool before its body runs, the durable
Skill records a refusal and fails without another attempt. Replay uses that decision
even if the server is offline. A lost response after a send remains uncertain. A later
refusal leaves the earlier reservation in place until its own receipt arrives.

The revision is `mcp-v2-…`. It digests the endpoint, profile, limits and approved tools, but
not the credential references. Changing the endpoint or a schema publishes a new revision.
Rotating a token does not.

### Where MCP tools run

| Host | stdio binding | Remote binding |
|------|---------------|----------------|
| Skill, one-off or durable | yes | yes, Observation tools |
| Coding agent (Claude Code, Codex) | yes, started by the vendor CLI | refused: `the MCP server … is bound at a remote endpoint` |
| Flow or Playbook declared-tool step | no MCP steps | refused when the tools file is checked |

## Tools for a coding agent

A `CodingAgent` declaration takes the same `tools`. Claude Code runs its declared commands
itself, so Shikigami installs a PreToolUse hook, `shikigami-local gate`, that allows a shell
call only when it is one plain command (no pipes, redirection, substitution or variables)
matching a declared tool, and an MCP call only for a requested approved tool. Only the
requested MCP servers are configured (`--strict-mcp-config`), not the servers in your own
Claude settings. Anything else is denied and recorded, and the agent is told why. Codex gets
the requested MCP servers with only their requested tools enabled; a Codex step that declares
CLI tools is refused, because Codex cannot confine shell commands.

Baikai 0.12 takes the Claude Code settings file as policy input. Allow
provider arguments for either CLI and Claude settings for the gate hook.
Check the ceiling with `shikigami local doctor` before launching.

```kdl
// ~/.config/baikai/agents.kdl
policy {
  allow-provider-args #true
  allow-claude-settings #true  // Claude Code only: the gate hook is a settings file
}
```

`agents/repo-inventory-coder.dhall` is an example.

## Tools as durable steps

A `Flow` declaration runs its declared tools as durable steps, which may run for hours and
change the repository. The registered flow `run-declared-tool` runs one, named by the payload:

```dhall
A.Agent::{
, name = "build-step"
, identity = Some { principal = "principal_build_step" }
, behavior = A.Behavior.Flow { name = "run-declared-tool" }
, tools =
  [ A.Tool.CliTool
      A.CliTool::{
      , name = "cabal"
      , executable = A.ExecutableRef.OnPath "cabal"
      , allow = [ A.pattern [ "build" ] A.Trailing.AnyTrailing ]
      , operationClass = A.OperationClass.IdempotentMutation
      }
  ]
}
```

```bash
shikigami agent run --set trust.tier=local-operator --agent build-step.dhall \
  --workspace mori://shinzui/fsrs-hs --payload '{"tool":"cabal","args":["build","all"],"deadlineMinutes":30}'
```

The step runs in the run's worktree, with a deadline of 1 to 720 minutes, and any operation
class the declaration states and you granted. It is launched at most once: if the command is
interrupted, `shikigami agent run --resume <WORKFLOW_ID>` collects its result or reattaches to
it, and if its launcher was lost the step ends `uncertain` and is never repeated.

For automation, use `--no-confirm --json` and pass the JSON payload as an argument
or a file-backed input. The command writes one JSON object with `workflowId`,
`status` and `output`. A workflow with status `completed` returns the flow's
result under `output`. For `run-declared-tool`, require
`output.outcome == "completed"` and `output.result.contents.exit == 0`.
A `pending` workflow still needs driving. A refused grant produces status
`refused` and a nonzero CLI exit. Setup and runtime errors can exit before a
JSON result is available.

Use `--run-id UUID` to persist a workflow ID before launch. Reissue the same
command with the same ID, declaration, workspace and payload to start or recover
that run. Serialize launchers that share an ID. Use `--resume` if the workflow
is already journaled and you only have its ID. To check the database, grant and
executables for one declaration, run `shikigami local doctor --agent-only
--agent DECLARATION --workspace REPOSITORY`.

## What the record shows

`shikigami local ledger --run <WORKFLOW-ID>` shows the authority's decision for each tool
call and one `tool.called` entry:

```text
tool.called admitted cli.mori run ["registry","show","shinzui/keiro"] exit 0
tool.called admitted cli.mina run ["docket","status"] exit 0
tool.called refused cli.mori run ["registry","list"] arguments outside declared patterns for mori
tool.called admitted mcp.git git_status
tool.called refused mcp.git approved tool git_status schema changed
tool.called admitted cli.mori mori registry show shinzui/keiro          (a coding agent's call)
tool.called refused - gh pr list undeclared executable gh
```

Under the `contained` and `multi-tenant` tiers a declaration with tools is refused before
the run starts. So is a run whose workspace is on an enrolled machine
([Working on an enrolled machine](local-operator.md#working-on-an-enrolled-machine)): declared
tools run only where the run itself runs.

## Discover tools and read retained output

For a durable Skill using an API model, set either or both options in
`behavior.harness`. Both default to off. For example, this environment
setting starts with just the two helpers.

```bash
export SHIKIGAMI_BEHAVIOR_HARNESS='{"toolDiscovery":{"initial":[],"maxMatches":4},"readToolResult":true}'
```

Use the exact model tool names in `initial` for tools that must stay visible.
Choose a match limit from 1 through 8. Each helper counts toward the 128
bindings allowed at admission. The assignment's denied tools and smaller
budgets still apply. An unavailable required name or a collision refuses
admission. Restarting with new settings leaves accepted runs unchanged.
Ephemeral execution requires both options off. CLI session model bridges
require discovery off. A declared CLI command is a tool and can be used
with discovery through an API model.

Call `search_tools` with a short keyword query, for example
`{"query":"inventory"}`. Search compares words in the frozen names and
descriptions. Names rank higher than descriptions and ties use name order.
Only the first search with matches in a reply can select tools. Wait for the
next turn and use only the schemas actually offered. A match may be left out
to fit the model window. Repairs start with the initial menu. Summary turns
cannot call tools. Search adds a model turn, so small assignments may cost
less with their usual fixed menu.

With `readToolResult` enabled, the local declared CLI observation adapter
reports exit status, timeout and separate stdout and stderr previews. Each
starts with up to 4096 JSON-encoded bytes of text and can shrink to fit a
group of observations. The offsets `start` and `end` are UTF-8 byte offsets,
with the end excluded. Copy a non-null `next` object unchanged into the
`cursor` argument of `read_tool_result`. Follow the next cursor until it
is null. The most recent outstanding cursors survive compaction. Earlier
issued cursors work while that execution is active and still authorized.

The host capture limit still applies. The two streams together can retain
up to 1,000,000 JSON-encoded bytes of text so the receipt fits the 1 MiB
protected payload limit. Any extra loss counts toward the dropped bytes. A stream with `complete: false` can
have readable pages. Reading them all cannot recover a discarded suffix,
repair invalid text or satisfy a check that needs complete output. A null
dropped count means loss is unknown. Malformed input has a loss-marked
preview only. A cut through a UTF-8 character leaves its valid prefix
readable. The helper never starts the original command. It checks the
original binding and grant again before delivery. Foreign, expired,
altered and refused cursors return “Result unavailable.” The protected
replay owner keeps its receipts after page access closes. Other providers
and local artifact paths do not acquire a read capability through this option.
