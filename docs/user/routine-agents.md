---
type: "Guide"
title: "Routine agents"
description: "Create a routine agent with one command, run it in a repository with one confirmation, schedule it on your machine, and see and fix its runs."
docId: "DOC-24"
tags: ["routine", "local-operator", "schedule", "getting-started"]
generated:
  by: claude-code/claude-opus-5-5
  at: 2026-12-19T12:00:00Z
---

# Routine agents

A routine agent is a declaration of a few lines that does one job in your repositories. It
runs on your machine under the `local-operator` tier ([local operator](local-operator.md)):
you confirm it once, its report goes to `~/.local/state/shikigami/reports`, and every action
is in the record.

## Install on one machine

From the Shikigami checkout, install the `shikigami` command. It brings the local commands,
the launcher, the migrator and the Dhall schema with it, and its shell completion; it works
from any Git checkout once the Nix profile's `bin` directory is on `PATH`. Use Git and a
running PostgreSQL instance on the same machine.

```bash
nix profile add .#shikigami
```

`.#shikigami-local` is the same package, kept for existing profiles.

Create a PostgreSQL database for Shikigami. Set both connection variables to that database,
using your PostgreSQL role and authentication settings. The migrator reads `DATABASE_URL`
and the local commands read `PG_CONNECTION_STRING`.

```bash
createdb shikigami
export DATABASE_URL=postgresql://localhost/shikigami
export PG_CONNECTION_STRING="$DATABASE_URL"
shikigami db up
shikigami db verify
```

For a model, follow the [local operator provider setup](local-operator.md#one-command-one-confirmation),
or use an existing [Claude Code or Codex login](local-operator.md#your-claude-code-or-codex-login-as-the-model).
For example, with Claude Code already on `PATH` and logged in, set
`SHIKIGAMI_BEHAVIOR_PROVIDER=claude-code` in the environment of both the interactive command
and the scheduled process. After creating your first declaration, run `shikigami local doctor`.

New declarations import the schema from the published
[shikigami-schema](https://github.com/shinzui/shikigami-schema) repository, at the commit your
build embeds and with its hash, so they need no Shikigami checkout and load offline. After an
upgrade an older declaration still loads, and `run` prints a notice naming both commits;
`shikigami local schema upgrade FILE --apply` repins it and says whether a stored grant still
applies ([Importing the schema from outside this repository](writing-agents.md#importing-the-schema-from-outside-this-repository)).
A declaration written before this imported a path into a checkout or an installed profile;
`schema upgrade` rewrites that import too.

## Create and run one

```bash
shikigami local new repo-digest
```

This writes `~/.config/shikigami/agents/repo-digest.dhall` and
`~/.config/shikigami/agents/skills/repo-digest/SKILL.md`. Describe the task in `SKILL.md`, and
give the declaration the tools it needs:

```dhall
let R =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/Routine.dhall
        sha256:<hash>

in  R.skill "repo-digest" "/Users/you/.config/shikigami/agents/skills/repo-digest"
      // { capabilityOverlays = R.reads
         , tools = [ R.cli "git" [ [ "log" ], [ "status" ] ] ]
         }
```

The generated Skill requests workspace reads. Configure a [real model provider](local-operator.md#one-command-one-confirmation) for a repository summary. The default stub is enough to exercise the run and report lifecycle.

Run it in a checkout; the words after the name become the run's `task`:

```bash
cd ~/src/keiro
shikigami local run repo-digest "focus on the release"
```

The first run asks once, listing the repository, tools and budget; later runs do not, for the same repository and declaration digest. A new repository or changed declaration needs its own grant. The run ends with the report's path:

```text
report  ~/.local/state/shikigami/reports/repo-digest/4b2ca292-…-0.md
```

`R.coder NAME PROMPT` (or `shikigami local new NAME --coder`) is a Claude Code coding agent
that commits a change on a run branch with the default separate-worktree placement. The [local operator](local-operator.md) can also grant in-place placement.

## Schedule it

Add a schedule, confirm the changed declaration once by hand, then start the local scheduler:

```dhall
// { trigger = R.every "0 7 * * *" }        -- or R.daily 7
```

```bash
shikigami local run repo-digest            # confirm the new declaration once
shikigami local up                         # keep it running; --for MINUTES to stop
```

`up` prints what it will run and why it skips the rest:

```text
armed     repo-digest   */2 * * * *   mori://shinzui/keiro
skipped   weekly-audit   0 9 * * 1   no stored approval; run once by hand: shikigami local run weekly-audit --in DIR
```

An agent runs in the repository of its stored approval. A scheduled run never asks: a
declaration changed since its approval is skipped until you run it by hand again.

## See and fix

```bash
shikigami local runs list                      # admitted runs, newest first
shikigami local runs list --agent digest --limit 5 # one agent's latest five runs
shikigami local runs show <RUN-ID>                 # one run's record and outputs
shikigami local approvals pending              # asks waiting in the local inbox
shikigami local doctor                         # every prerequisite, with a fix for each failure
```

The list shows how each run started, its lifecycle, duration, authority decisions and
report locations. A run marked `running (parked)` is waiting for an approval, input or
timer. The footer counts waiting approval asks across the inbox. Follow the printed
next-page command to see older admissions, or use `--json` to read a page in a script.
