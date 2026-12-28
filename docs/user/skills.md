---
type: "Guide"
title: "Skills — authoring a SKILL.md behavior"
description: "Author and validate a skill directory for a Shikigami Skill behavior."
docId: "DOC-8"
tags: ["skills", "behaviors"]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
---

# Skills — authoring a `SKILL.md` behavior

A **skill** is the lightweight behavior arm: a directory of instructions (and optional tools)
the runtime drives through `mori://shinzui/baikai`, instead of a typed program. It follows the open
[Agent Skills specification](https://agentskills.io/specification), so skills are *reused, not
invented* — the same format the portfolio already uses.

An agent points at a skill by directory path:

```dhall
behavior = A.Behavior.Skill { path = "agents/skills/triage-note" }
```

## Anatomy of a skill directory

```text
agents/skills/triage-note/
  SKILL.md         -- REQUIRED: YAML frontmatter + Markdown instructions
  scripts/         -- optional executable code (NOT run by this runtime — see below)
  references/      -- optional supporting docs (not automatically loaded)
  assets/          -- optional templates / data
```

Put `SKILL.md` in a directory whose basename matches its `name`. The validator
checks the YAML frontmatter. The behavior loader reads the name and description
as flat fields, so use single-line text for both.

## The `SKILL.md` file

```markdown
---
name: triage-note
description: Read a support ticket and draft a one-line triage note for the owner.
---

# Triage Note

Read the ticket text in the trigger payload and produce a concise triage note.
```

### Frontmatter fields

| Field | Current Shikigami handling |
| --- | --- |
| `name` | Required. The validator compares it with the directory basename. |
| `description` | Required, nonempty text. The behavior supplies it as the system prompt. |
| `license`, `compatibility`, `metadata` | Not interpreted. |
| `allowed-tools` | Ignored by the current parser; does not restrict or grant tools. |

The loader splits flat `key: value` lines rather than parsing full YAML. Use plain
single-line values for the required fields. Nested metadata and YAML multiline
scalars are not supported by this loader.

### The body

The Markdown body supplies the model instructions. Supporting files may be useful
when authoring a skill, but this runtime does not automatically read `references/`
or `assets/` on demand. Any file access needs an installed and authorized tool.

## How the runtime runs a skill

When a skill-agent fires, the runtime:

1. Loads `SKILL.md` from the declared directory.
2. Builds a `baikai` context whose system prompt / messages carry the skill's instructions
   and the trigger payload and recalled memories.
3. Selects tools from the admitted registry. With [tool discovery](declared-tools.md#discover-tools-and-read-retained-output),
   the model can search for tools to include in the next request. The runtime
   checks authorization for each call. `allowed-tools` in the Skill has no effect.
4. Calls the model and feeds tool results back until it receives a final
   answer or reaches its turn limit (eight by default).
5. Checks any required outcome before dispatching outputs. A durable workspace
   Skill can require [validation on the exact commit](http-api.md#follow-status-and-history).

Durable leaf Skills retain accepted calls and the menu for each request.
A worker can [summarize older exchanges in the background](../operations/durable-execution.md#optional-background-summaries)
when explicitly configured with spare capacity. Local foreground runs do
not launch background summaries. A summary consumes a turn on acceptance
and a sent call counts toward [usage](local-operator.md#inspect-model-usage)
even if the result is discarded. A late receipt can settle costs after the
run finishes without changing its verdict.

The default **stub provider** needs no model key. Setting `behavior.provider=anthropic`
and supplying its credential enables real model calls. Tool-using Skills additionally
need installed tools and action authorization. For a personal repository, configure [local grants](local-operator.md) and [declared tools](declared-tools.md).

> **Sandbox note.** Instructions are supplied to the model; tools come from the runtime registry. Executing a skill's
> `scripts/` (arbitrary executable code) needs a sandbox and is a **deferred** concern — this
> runtime does not execute `scripts/`.

## Instructions vs. grounding

A skill's *instructions* (the how-to in `SKILL.md`) are deliberately **distinct from OKF
grounding** (the *knowledge* an agent loads to understand what things mean). Don't put concept
definitions in a skill body when they belong in reusable knowledge. The schema has
a `ShikumiProgram.grounding` field, but the current dispatcher does not resolve it. The three input axes for any agent are:
**behavior** (program or skill) × **grounding** (knowledge) × the **trigger/sink** wiring.

## Validate a skill

`validate` checks that the skill-agent's `SKILL.md` can be loaded and contains
`name` and `description` fields. The name must match the directory basename and the description must be nonempty. Validate the Kikan example with the distribution command:

```bash
$ cabal run kikan-shikigami:exe:kikan-shikigami -- validate agents/triage-note.dhall
AgentDecl {name = "triage-note", behavior = Skill {path = "agents/skills/triage-note"}, ...}
OK: 1 agent parsed (skill agents/skills/triage-note valid).
```
