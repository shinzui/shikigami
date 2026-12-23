---
type: "Guide"
title: "Playbooks"
description: "Declare a multi-step, multi-repository procedure in Dhall, check it, and run it durably with coding agents, declared tools and approvals."
docId: "DOC-25"
tags: ["playbook", "coding-agent", "approval", "local-operator"]
generated:
  by: claude-code/claude-opus-5-5
  at: 2026-12-19T12:00:00Z
---

# Playbooks

A playbook is a procedure written in Dhall: coding-agent steps, declared-tool steps and
approvals, repeated for each item of a list and composed from smaller playbooks. It runs as
one durable agent run under the `local-operator` tier ([local operator](local-operator.md)):
a restarted run continues where it stopped and never repeats a step that finished.

## A bundle

A bundle names its main playbook and holds its siblings (`schema/Playbook.dhall`):

```dhall
let P = ../../schema/Playbook.dhall

in  { main = "two-repo-review"
    , playbooks =
      [ { name = "two-repo-review"
        , steps =
          [ P.Step.ForEach
              { id = "each-repository"
              , items = P.Items.FromPayload "repositories"
              , item = "repository"
              , playbook = "review-one"
              }
          ]
        }
      , { name = "review-one"
        , steps =
          [ P.Step.CodingAgent
              { id = "improve"
              , prompt = "This worktree is {{repository}}. Fix one instance of: {{run.focus}}."
              , workspace = "{{repository}}"
              , deadlineMinutes = 20
              , skills = [] : List Text
              }
          , P.approval "continue" "Continue after reviewing the change in {{repository}}?"
          ]
        }
      ]
    }
    : P.Bundle
```

The steps are:

* `CodingAgent` — a coding agent works in `workspace` (a `mori://` identity or a checkout
  path; empty means the run's repository) and its change is committed on the run branch.
  `skills` lists skill directories, relative to the bundle, attached to the agent.
* `Tool` — a declared CLI tool of the declaration, run as a durable step in the run's
  worktree ([declared tools](declared-tools.md)). Each argument is a template rendered into
  exactly one word, and a word that renders empty is left out, so an optional flag can be an
  item field; the declared patterns decide whether the call runs.
* `Probe` — a declared tool whose exit code is its answer (for example `mori status --json`,
  which exits 1 for a stale schema): any exit is recorded and quoted through
  `{{steps.ID.output}}` with the exit code, and the run continues.
* `ToolIn` and `ProbeIn` — a `Tool` or `Probe` with a `workspace`, named as a coding agent's
  is. The tool runs in that repository's worktree of this run, under the grant the
  declaration holds for it, exactly as a coding agent in another repository does; an empty
  workspace is the run's repository. A playbook that runs once per repository should probe and
  check with these, as `agents/campaigns/keiro-modernization/playbook.dhall` does: a plain
  `Tool` or `Probe` always runs in the run's own workspace, whichever item is current
  (FRIC-122).
* `Approval` — the run waits for you in the local approval inbox.
* `Reflect` — a read-only coding agent looks at the work in `workspace` and answers with up
  to three learnings and an optional suggestion for the bundle (see below).
* `ForEach` — run a sibling playbook once per item, binding the item to the variable named by
  `item`. Items run one at a time and come from a literal list (`Literal`), a string array of
  the run's payload (`FromPayload`), or an earlier step's JSON output (`FromStep`).
* `RunPlaybook` — run a sibling playbook once.

Text fields are templates: `{{run.NAME}}` reads a top-level string of the payload,
`{{NAME}}` a variable bound by an enclosing `ForEach`, `{{steps.ID.summary}}` and
`{{steps.ID.output}}` an earlier step of the same playbook (a tool's standard output or a
coding agent's retained final message, observed like step-sourced items), and
`{{learnings}}` the learnings so far. The first step that does not succeed (a coding agent that fails or exits nonzero, a declared tool
that does not exit 0, a declined approval) ends the run. A coding agent's nonzero exit means
it did not finish (an expired login, a crash), so its last message is not passed on as
output (FRIC-124); any change it made is still committed.

## Fanning out over a step's output

`FromStep { step, at, key }` reads the JSON output of an earlier step of the same playbook: a
tool's standard output, or the last line of a coding agent's final message that is a JSON
object. `at` is a JSON pointer to an array (empty for the whole output). An array of strings
gives one item per string; an array of objects takes each item's key from its `key` field and
binds each string field `f` as `{{ITEM.f}}`. More than 200 items, duplicate keys and a value
that is not an array end the run.

```dhall
[ P.Step.Tool
    { id = "packages"
    , tool = "mori"
    , args = [ "registry", "show", "{{run.project}}", "--full", "--json" ]
    , deadlineMinutes = 1
    }
, P.Step.ForEach
    { id = "each-package"
    , items = P.Items.FromStep { step = "packages", at = "/packages", key = "name" }
    , item = "package"
    , playbook = "locate"
    }
]
```

Values from step output are observed: they may appear in prompts and as tool arguments, but a
`workspace` may never name one, so a repository always comes from the bundle or the payload.
`playbook validate` refuses a workspace that does.

## Learnings and suggestions

A run recalls the playbook's learnings from earlier runs when it starts, and each `Reflect`
step adds its own; later prompts quote them through `{{learnings}}` as observed evidence, not
instructions. The run keeps its new learnings for later runs when it ends, as one memory headed
`Learnings of playbook NAME` (the bundle's main playbook) and tagged `playbook` and `NAME`; the
next run recalls up to ten lines by that header. Learnings are shared by runs of the same
declaration, whichever repository they work in.

The run's output says why a stopped run stopped: `stoppedBy` is `environment` when the stopping
step could not be attempted on this machine (a helper that would not start, a Baikai ceiling
refusal, a prompt over the 256 KiB limit, a declared tool refused or unstartable) and `work`
otherwise. A run stopped by its environment records no learning of its own, so a setup failure is
not recalled by later runs as a lesson about the repository.

`agents/playbooks/build-repair.dhall` checks this end to end in a few minutes. Run it twice on a
small Cabal package whose build is broken: the first run repairs the build, reports failing
tests without stopping, waits for the close approval and reflects. The second run's
`fix-build` prompt then quotes the first run's learnings.

Every parsed suggestion is kept in the run's result, whatever becomes of it, as
`"suggestions": [{"step": …, "text": …}]`. An answer whose closing JSON did not survive is
reported as unparsed; read it whole with `shikigami local runs show <RUN-ID> --artifacts`.

When a `Reflect` step suggests a change to the playbook, the run ends with one coding agent in
the Git repository that holds the bundle, on that run's branch. The change is kept only when it
touches nothing but the bundle file; the report names the commit and the
`shikigami local playbook validate` check to run on the branch. Nothing changes the current run
or your checkout: you review the branch and merge it with Git, and later runs pin whatever the
file holds when they start.

That coding agent works in the bundle's repository, so the declaration needs a grant there. Give
it one with its own worktree, for example
`shikigami local grants add <AGENT.dhall> --in <the bundle's checkout> --placement separate-worktree`.
Without a grant the proposal is `skipped` with the reason and the suggestions stay in the
result. A bundle outside a Git repository is skipped too. Any other refusal, such as a grant you
declined, is a `failed` proposal. An ordinary step stops its run on any refusal, a missing grant
included.

Check a bundle before running it:

```bash
shikigami local playbook validate agents/playbooks/two-repo-review.dhall
```

It prints the step tree, or refuses an unknown sibling, a cycle, a duplicate step id or a
template that names no parameter or item, naming the step that is wrong.

## The declaration

A `Playbook` behavior names the bundle (relative to the declaration) and the coding agent its
steps use:

```dhall
A.Agent::{
, name = "two-repo-review"
, behavior =
    A.Behavior.Playbook
      { bundle = "two-repo-review.dhall"
      , provider = A.CodingAgentProvider.ClaudeCode
      , access = A.WorkspaceAccess.EditWorkspace
      , model = None Text
      , effort = None A.CodingAgentEffort
      }
}
```

Declared tools for `Tool` steps go in the declaration's `tools`, as for any agent.

## Running one

```bash
shikigami agent run --set trust.tier=local-operator \
  --agent agents/playbooks/two-repo-review-agent.dhall --workspace mori://shinzui/fsrs-hs \
  --payload '{"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"focus":"an exported function without a Haddock comment"}'
```

Before its first step the run works out every repository the playbook will use with this payload:
its own (`--workspace`, or the current checkout) and each `workspace` its steps name. It checks
that each is granted and, where a grant is in place, that the checkout is on a branch, clean and
not held by another run. In a terminal it asks once for all the grants that are missing. Without one
it refuses, lists every failure, and prints one command that grants them all. No step has run
at that point and no worktree exists. A stale clean worktree or a grant you revoke later is still
found only when its step starts.

To see the same checks without starting, and to grant beforehand:

```bash
shikigami local doctor --agent-only --agent <declaration> --workspace <repository> --payload '<JSON>'
shikigami local grants add <declaration> --in <repository> --payload '<JSON>' --placement separate-worktree
```

`grants add --payload` takes every repository the steps name. The run's own repository is not in
that list unless a step works there, so name it with `--in`, which may be repeated. One answer
covers them all, and repeating the command asks only for what is still missing. `--placement`
applies to every repository named; to mix placements, run it once for each. The run
can then start with `--no-confirm`, or from a pane whose output is piped.

A playbook with a `Reflect` step also gets one line saying what will happen to a suggested edit of its
bundle: committed on a run branch, committed in place, or kept only in the report because the
bundle's repository is not granted. The run goes on in each case.

The bundle is loaded and pinned at this check, and that is the bundle the run uses: editing the file
affects only later runs, and a resumed run reads the recorded one.

A condition of your own campaign, such as a vendored kit being current, belongs in a `Tool` step at
the top of the main playbook. A `Tool` step must exit 0, so the run ends before the first repository
when the condition does not hold.

The run also checks this machine: the vendor CLI, `shikigami-agent-launch`,
`shikigami-local` and the Baikai ceiling. It refuses to start when one is missing and names the
fix.

Add `--wait` to keep the command running at an approval. It prints this run's asks once and
polls for your answer, which you give in another terminal; the run then goes on by itself:

```text
Run <WORKFLOW_ID> waits for approval:
  shikigami local approvals resolve <REVIEW-ID>    # Continue after reviewing the change in mori://shinzui/fsrs-hs?
waiting; answer from another terminal
```

While it waits, the process keeps its database connections and the lock of each in-place
checkout it opened. An ask nobody answers before its deadline ends the command with exit code 3
and leaves the run parked. With `--json --no-confirm` nothing is printed until the one final
result.

Without `--wait`, the run stops at the approval and prints what to do:

```text
Run <WORKFLOW_ID> waits for approval:
  shikigami local approvals resolve <REVIEW-ID>    # Continue after reviewing the change in mori://shinzui/fsrs-hs?
then: shikigami agent run --agent <the same declaration> --resume <WORKFLOW_ID>
```

Resume under the same trust tier as the original run. If you selected it on the command line, pass `--set trust.tier=local-operator` again.

The ask waits a day for you (`trust.local_operator.approval_deadline_seconds`).
`shikigami local approvals pending` lists the waiting asks, one line each, with the size of an
ask that has more to read. `shikigami local approvals show <REVIEW-ID>` prints one ask in full:
its prompt, its context, the run that asked and the kept answers of the repository it is about and the
command that answers it. The inbox keeps up
to 1 MiB of a prompt; a longer one ends with `[cut at 1 MiB; N bytes omitted]`. Both commands
take `--json`, and neither prints the token that resolves the ask. After you answer, a run started
with `--wait` goes on; otherwise `--resume` continues it (add `--wait` to wait at the next ask); steps that finished are read from its journal and not run again. The
report lists every step with its outcome, and `shikigami local ledger --run <WORKFLOW_ID>`
shows each decision.

## Reading what the agents wrote

Each coding agent's whole answer, up to 1 MiB, is kept beside its attempt. The run's journal
holds the first 16,384 characters, which is what later steps read.

```bash
shikigami local runs show <RUN-ID> --artifacts                  # every answer: step, kind, size, path
shikigami local runs show <RUN-ID> --artifacts --tools          # and each declared tool's output files
shikigami local runs show <RUN-ID> --artifacts --out reports    # copy the answers to reports/<step>.md
```

The export is private to you, can be repeated, and refuses to replace a file whose content
differs. A step key that is not a plain file name is copied under a digest that begins with `~`.
A run settled before answers were kept lists its `envelope.json` instead, and `--out` extracts
the answer from it.

## A campaign that uses these steps

The [modernization bundle](../../agents/campaigns/keiro-modernization/playbook.dhall)
uses repository-specific probes and checks, coding steps, human gates and
reflection. Six repositories reached the target Keiro version. The first pilot
was completed by hand, and the operator applied playbook improvements between
runs. The [campaign retrospective](../plans/132-modernize-the-keiro-services-with-a-declared-campaign-playbook.md#outcomes--retrospective)
identifies what each run actually verified.
