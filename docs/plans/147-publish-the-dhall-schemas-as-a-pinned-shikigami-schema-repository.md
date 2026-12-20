---
id: 147
slug: publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository
title: "Publish the Dhall schemas as a pinned shikigami-schema repository"
kind: exec-plan
created_at: 2026-12-16T16:06:27Z
intention: "intention_01m9zsnncrea29vsaw62q41kk5"
provenance:
  created_by:
    model: "claude-opus-5-5"
    harness: "claude-code"
    at: 2026-12-16T16:06:27Z
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-16T16:34:50Z
      verdict: "changes-requested"
      note: "Checked against the working tree: Nix staging, Milestone 2 interfaces, baseline corpus layout and the approvals-file migration needed correction"
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-16T16:34:50Z
      mode: "update"
      note: "Applied the review's corrections; dropped the interim monorepo URL form and the licence file"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-20T05:02:25Z
      mode: "implement"
      note: "Milestones 1-5 implemented; Kikan campaign repin handed to its owning session"
---

# Publish the Dhall schemas as a pinned shikigami-schema repository

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A Shikigami declaration is a Dhall file: an agent, a playbook, a tools file or the
local-operator approvals file. It is checked against Shikigami's schema, the Dhall files in
this repository's `schema/` directory. A declaration inside this repository imports that
schema by a relative path such as `../schema/Agent.dhall`. A declaration anywhere else has
no good import today. `shikigami-local new` writes an absolute path into the user's checkout,
for example `let R = /Users/shinzui/Keikaku/bokuno/shikigami/schema/Routine.dhall`. The
operator's approvals file, `~/.config/shikigami/local-operator.dhall`, imports
`…/schema/LocalOperator.dhall` the same way. The
mori-keiro-ddd campaign, which moved to the Kikan repository on 2026-12-16 (commit
`04cdc0d5` removed it here on purpose), imports
`/Users/shinzui/Keikaku/bokuno/shikigami/schema/Agent.dhall` and `…/Playbook.dhall` the
same way. Such a declaration loads on one machine only, and it loads whatever the
Shikigami working tree holds at that moment, including uncommitted edits. A schema change
in the checkout can make it stop loading, or change the value it loads to, partway through
a campaign.

After this plan, Shikigami's schema is published as the public GitHub repository
`shinzui/shikigami-schema`, the same way mori publishes mori://shinzui/mori-schema and
seihou publishes mori://shinzui/seihou-schema. A declaration anywhere imports a file at
a fixed commit, with an integrity hash:

```dhall
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/Agent.dhall
        sha256:<hash>
```

Every Shikigami binary embeds the schema it was built with and knows that schema's commit.
It answers such an import from its own copy, offline, whatever commit the URL names. When the
named commit is not its own, it still loads the declaration and prints a notice that says
which commit the file names, which one the binary embeds and how to repin. The binary cannot
tell an older commit from a newer one, so the notice also says that a declaration written
for a newer schema needs a newer Shikigami, and a declaration that fails to load carries the
same note in its error. `shikigami-local
schema pin` prints the embedded commit and the import lines to use. `shikigami-local schema
upgrade FILE…` rewrites a declaration's schema imports to the embedded commit. It also
reports whether the declaration's value changed, so the operator knows before running it
whether a stored grant still applies. `shikigami-local new` writes the pinned import instead
of a local path.

To see it working, run `shikigami-local new hello` on a machine where no Shikigami checkout
exists at the old path. The generated file imports
`https://raw.githubusercontent.com/shinzui/shikigami-schema/…/Routine.dhall sha256:…`, and
`shikigami-local run hello` loads it with the network turned off. Then run
`shikigami-local schema upgrade ~/.config/shikigami/agents/repo-digest.dhall --apply` on
the existing routine agent. The report says the value is unchanged, and
`shikigami-local run repo-digest --no-confirm` still runs on its stored grant without asking
again.


## Progress

- [x] Milestone 1 (2026-12-19, commit `836301b8`): `shinzui/shikigami-schema` exists, is public, and carries the history of
  `schema/`. This repository's `schema/` is a Git submodule of it, and every build
  (cabal and Nix) and `just api-baseline` pass unchanged.
  Evidence: the split history (32 commits) plus `f6651118` (README, `mori.dhall`) is on
  `main`; the in-tree files compared byte for byte with the submodule and with the raw URLs;
  `cabal build all`, `just api-baseline` (21 surfaces clean) and `nix build .#shikigami-local`
  on aarch64-darwin passed, with the six schema files under `share/shikigami/schema`.
- [x] Milestone 2 (2026-12-19, commit `f2cc1c70`): `shikigami-core` embeds the schema and its commit, and every declaration
  loader answers a shikigami-schema import from the embedded copy, offline, at any commit,
  including inside nested local fragments. Tests in `shikigami-core` prove it with the network
  refused.
  Evidence: `Shikigami.Schema.LoadSpec` 13/13 with an empty `XDG_CACHE_HOME`; disabling
  nested clearing fails the nested case with "Import integrity check failed"; real `dhall`
  loads the older and nested fixtures over the network, so their hashes are real; `just
  keiro-gate` PASS; a Nix build of `shikigami-local` at this commit succeeded, so the
  Template Haskell embed works in the sandbox.
- [x] Milestone 3 (2026-12-19, commit `7d5d5f29`): `shikigami-local schema pin`, `shikigami-local schema upgrade`, the
  pin notice on load, and the pinned import written by `shikigami-local new`.
  Evidence: all six `schema pin --json` hashes equal `dhall hash` of the published URLs with
  an empty cache; `new hello` in an empty config writes the pinned `Routine.dhall` import and
  `dhall resolve` accepts it; an older-pinned copy prints the notice on `run` and in `doctor`,
  `schema upgrade --apply` repins it with `value unchanged`, and the next `run` prints none;
  `Shikigami.Schema.UpgradeSpec` 6/6; `shikigami-agent` tests 52/52.
- [x] Milestone 4 (2026-12-19, commit `1b71a799`): the API baseline holds a corpus of declarations that import
  shikigami-schema by URL, at the embedded commit and at older ones, and they must keep
  loading offline. `just schema-pin-check` catches a drifted pin, and the user documentation
  and an ADR describe the rule.
  Evidence: `just api-baseline` with an empty cache: 24 surfaces, all clean; renaming the
  recognized repository to `shikigami-schema-x` makes the three pinned surfaces BREAKING
  with "network refused"; `just schema-pin-check` passes, and one flipped hex digit in
  `embeddedCommit` fails it naming both commits; `just user-docs-validate` OK (25 concepts);
  [ADR 0144](../adr/0144-shikigami-schema-is-published-and-every-binary-answers-its-imports-from-the-embedded-copy.md).
- [x] Milestone 5 (2026-12-19; Kikan commit `c63b668`): existing declarations outside the repository are migrated:
  `~/.config/shikigami/agents/repo-digest.dhall` and
  `~/.config/shikigami/local-operator.dhall` here, and the mori-keiro-ddd campaign in
  mori://shinzui/kikan through its owning session. Each reports an unchanged value, and each
  stored grant still applies.
  Done here (2026-12-19): after a backup at `~/.config/shikigami.bak-20261219`, `schema
  upgrade --apply` reported `value unchanged` for both files; `shikigami-local run repo-digest
  --in mori://shinzui/kanmon --no-confirm` ran on its stored grant (exit 0, report written);
  `doctor` loads both; `grep -rln '/Keikaku/bokuno/shikigami/schema' ~/.config/shikigami`
  prints nothing; no tracked file outside `docs/plans` names the checkout's schema path.
  Kikan: the plan 58 session repinned the three mori-keiro-ddd files with `schema upgrade
  --apply`, each `value unchanged`, and committed them as `c63b668` in mori://shinzui/kikan.
  Checked from here, read-only: all three report `already current`, `git grep` finds no
  checkout path under `agents/campaigns`, and `playbook validate` loads the bundle. The
  installed profile binaries predate `7d5d5f29`, so they fetch the hashed URL rather than
  answer it from an embedded copy. `doctor` and `playbook validate` pass with them too, as
  the design intends for a binary that does not know the trust root.


## Surprises & Discoveries

- Cabal accepts `extra-source-files: ../schema/*.dhall` outside the package directory. It
  warns (`relative-path-outside`) on configure, but it tracks the files: editing
  `schema/Tools.dhall` rebuilds `Shikigami.Schema.Embedded`. No copy step into the package
  was needed.
  Evidence: a one-character edit to `schema/Tools.dhall` recompiled the module.
- Dhall's `subExpressions` traversal is one level deep. Finding every import, including
  those inside `let` bodies, needs `universeOf subExpressions`. The first upgrade draft
  found only the top-level import.
- The Template Haskell helpers that list and embed the directory must live in their own
  module (`Shikigami.Schema.Splice`), because of GHC's stage restriction.
- The full `shikigami-core` suite failed 18 of 900 decision-provider fixtures by timeout
  while a Nix build loaded the machine, and all 18 pass with `-j1`. They are unrelated to
  this plan and recur from FRIC-72 and FRIC-130. See FRIC-149 in `docs/friction-log/`.
- `just keiro-gate` reports drift for any uncommitted `shikigami-core/src` edit, so it is
  run after committing (FRIC-150 in `docs/friction-log/`, a recurrence of FRIC-6).


## Decision Log

- Decision: The binary answers every shikigami-schema import from its embedded copy, whatever
  commit the URL names, and ignores the import's `sha256`. This follows mori's resolver. It
  does not follow seihou, which fetches the named commit and makes each decoder tolerate
  missing fields. The URL's commit is a label that tools outside Shikigami (`dhall`, an
  editor's language server) honor with a real fetch and a real hash check.
  Rationale: The agent declaration, the playbook bundle, the tools ceiling and the
  local-operator file are already stable or provisional API surfaces
  ([ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
  On a stable surface every change is additive with a Dhall default, and the API baseline
  corpus must keep loading. So a declaration written against an older commit type-checks
  against the current schema, and it gets the current defaults for fields it does not
  set. Seihou's approach would mean hand-writing a tolerant decoder for every record that
  ever gains a field. Shikigami decodes with generic `FromDhall` through `Dhall.inputFile
  auto`, which also type-checks against the exact current type. And seihou's approach
  would still need the network or a warm Dhall cache to load an old pin. Replay is offline,
  needs no per-field code, and inherits the compatibility rule the baseline already enforces
  (Milestone 4 extends the corpus to old pins so the rule is checked, not assumed).
  Date: 2026-12-16

- Decision: `schema/` becomes a Git submodule of `shinzui/shikigami-schema`, as mori and
  seihou keep theirs, and the new repository is created with `git subtree split` so it keeps
  the history of the schema files. The commit the binary embeds is the submodule's recorded
  commit. A checked-in constant names it, and `just schema-pin-check` fails when the two
  differ.
  Rationale: One source of truth: the bytes at the published commit are, byte for byte, the
  bytes the binary embeds. Every in-repository relative import (`../schema/Agent.dhall`,
  about 100 files) keeps working because the submodule is checked out at the same path. The
  rejected alternative was to keep `schema/` in-tree and copy it to the published repository
  with a publish script. That keeps one-commit schema changes, but two copies of the schema
  can then disagree, and "the published commit" becomes a claim instead of a fact. The cost
  of the submodule is that a schema change becomes two commits: one in shikigami-schema, then
  the submodule bump here, in the same change as the Haskell that needs it.
  Date: 2026-12-16

- Decision: The interim form `https://raw.githubusercontent.com/shinzui/shikigami/<commit>/schema/<file>`
  (Shikigami itself is public) is acceptable now as a stopgap for a declaration outside the
  repository. It is not this plan's destination. After Milestone 2 the binary also recognizes
  that form, answers it from the embedded copy and warns. `shikigami-local schema upgrade`
  rewrites it to the shikigami-schema form.
  Rationale: Today's binaries fetch that URL over the network the first time, check its hash
  and keep the result in Dhall's cache under `~/.cache/dhall`. So it works for the Kikan
  campaign immediately, without code. But today's loaders type-check against the exact
  current Haskell type. An interim pin therefore loads only while the binary's schema equals
  the pinned commit's. The pin must be repinned when the binary's schema gains a field, and
  every Shikigami commit is a candidate pin, not only schema releases. Recognizing the form
  after Milestone 2 makes the stopgap a stepping stone rather than a dead end.
  Date: 2026-12-16
  Superseded in part on 2026-12-16 by the entry "The binary recognizes one URL form" below.
  The binary does not recognize this form, and no declaration took it.

- Decision: Declarations inside this repository keep their relative imports. The pinned form
  is for declarations outside the repository, and for documentation meant to be copied out.
  Rationale: An in-repository declaration (the API baseline corpus, test fixtures, examples,
  the in-repository campaigns under `agents/campaigns/`) must load against the schema of the
  same commit. A relative import into the submodule gives exactly that. Pinning those files
  would make every schema change also a mass repin. A campaign that moves out of the
  repository, as mori-keiro-ddd did, is migrated with `shikigami-local schema upgrade` when
  it moves.
  Date: 2026-12-16

- Decision: The repinning commands never change a grant digest by themselves, and
  `shikigami-local schema upgrade` proves it for each file it rewrites. A grant digest
  (`Shikigami.Trust.LocalOperator.Grant.grantDigestAt`) is a hash of the decoded declaration's
  JSON and the repository identity, not of the Dhall source. Under replay, the commit in an
  import URL never changes the bytes used. So a repin changes nothing a digest covers. The
  one migration that can change a value is the move from a local-path import to the pinned
  form, when the local file differs from the embedded copy. `schema upgrade` compares the
  semantic hash of the whole file before and after and says so.
  Rationale: The worry behind this plan is that a campaign's in-place grants ask again
  partway through. That is fixed by decoupling the schema from the working tree, and the
  operator needs to see that a migration is safe before running it.
  Date: 2026-12-16

- Decision: The binary recognizes one URL form, the published
  `https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/<path>`. It does not
  recognize the interim monorepo form `…/shinzui/shikigami/<commit>/schema/<path>`. This
  supersedes the part of the interim-form entry above that had the binary answer that form,
  warn about it and rewrite it.
  Rationale: Nothing uses the form. The one consumer that could have, the Kikan campaign,
  keeps its absolute-path imports until this plan lands (the user's decision of 2026-12-16,
  recorded in Kikan commit `4d219eb`). The form also stops existing at Milestone 1. Once
  `schema/` is a submodule, GitHub serves no `schema/<file>` under a Shikigami commit, so only
  commits before the conversion could ever be pinned that way. Recognizing it would add a
  second URL grammar, a warning constructor, a rewrite rule, a test case and a corpus file
  for a pin nobody holds. A declaration that does use the form still loads as it does today,
  through Dhall's own fetch and hash check.
  Date: 2026-12-16

- Decision: The Nix builds read the schema from a non-flake input `shikigami-schema-src`,
  declared in the seihou-managed `flake.nix` and passed to `nix/qualification-package.nix` as
  a new `schema` argument. The packages keep installing the files under
  `share/shikigami/schema`.
  Rationale: A flake's own source holds no submodule content, so `${source}/schema` is empty
  after Milestone 1. An input can be declared only in `flake.nix`, which seihou regenerates.
  mori://shinzui/seihou carries its own `seihou-schema-src` input the same way and states the
  cost in a comment: a later `seihou update` reports a conflict there, and it is resolved by
  accepting the generated file and adding the block back. The installed copy stays because
  the installed qualification fixtures import it by relative path
  (`fixtures/qualification/agents/*.dhall` import `../../../schema/Agent.dhall`, which is
  `share/shikigami/schema` once installed), and because a declaration written by an installed
  `shikigami-local new` before this plan imports it by absolute path.
  Date: 2026-12-16

- Decision: The pinned corpus of Milestone 4 holds the import form. The existing corpora keep
  holding schema compatibility.
  Rationale: Under replay the commit in a URL selects no bytes. A corpus file pinned to an
  older commit therefore loads exactly as the same file with a relative import does, and it
  cannot catch a schema change that the relative-import corpora miss. What it can catch, and
  nothing else in the baseline does, is a change to the URL grammar or to hash clearing in
  an entry file or a fragment. So the new surface's rule is about the URL form, its value
  check is a second `JournalCodec` surface (a `DhallSchema` check only proves a file loads),
  and its acceptance breaks the URL recognition, not the schema.
  Date: 2026-12-16

- Decision: The import rewrite lives in the core as `Shikigami.Schema.Upgrade`, and the
  command in `shikigami-agent` only renders it. The rewrite replaces each import at its exact
  source span from the Dhall parser, keeps the whitespace before the hash, and reparses the
  result before writing. `schema upgrade` computes every file's "before" value first, writes
  only with `--apply`, and reloads the written files from disk to report the "after" value.
  Rationale: A pretty-printed rewrite would reformat the operator's file and drop comments.
  The rewrite is also testable without the executable.
  Date: 2026-12-19

- Decision: The pin notice is computed by resolving the file with `resolveDeclaration`,
  without decoding. `run` covers the declaration, its playbook bundle, the approvals file and
  the tools file, and `doctor` prints `note` lines that never fail it.
  Rationale: A file at another commit loads correctly. The notice is advice to repin, not a
  defect, and a nonzero `doctor` would block scheduling for no fault.
  Date: 2026-12-19


## Outcomes & Retrospective

Declarations outside this repository no longer depend on where a Shikigami checkout or
profile lives. A routine agent written by `shikigami-local new` imports
`https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/Routine.dhall` with its
hash. Every binary loads it offline from its embedded schema, and tools outside Shikigami can
fetch and check it. The local operator's real configuration was migrated with values
unchanged, and its stored grant still ran `repo-digest` without asking. The guarantee is
enforced in three places. The pinned baseline surfaces guard the URL grammar and hash
clearing. `just schema-pin-check` guards the single commit named in three places. ADR 0144
records the rule.

The Kikan campaign was repinned by its owning session (Kikan `c63b668`), with every value
unchanged. The plan's estimate held: the resolver mirrored mori's, the span-preserving
rewrite needed only megaparsec positions from the Dhall parser, and grant digests were
unaffected by design.

Friction recorded under this plan:
- FRIC-149 (provider-fixture timeouts under parallel load) stays `logged`. It is the third
  occurrence of the same cause after FRIC-72 and FRIC-130. That makes it a candidate for an
  improvement request on the fixtures' deadlines or the suite's default concurrency.
- FRIC-150 (keiro-scaffold fails on uncommitted core edits) is `accepted`: committing first
  is cheap, and FRIC-6 tracks the cause.
- FRIC-151 (treefmt aborts a commit it reformats) is `accepted`: the retry with the same
  message file is mechanical.


## Context and Orientation

**The schema files.** `schema/` at the repository root holds six Dhall files.
`schema/Agent.dhall` (the agent declaration: `Agent`, `Behavior`, `Trigger`, `Tool`,
`Output`, and more) imports nothing. `schema/Playbook.dhall` (playbook bundles) and
`schema/LocalOperator.dhall` (the operator's approvals file) import nothing.
`schema/Routine.dhall` (short forms for routine agents: `skill`, `coder`, `every`, `reads`,
`edits`), `schema/Tools.dhall` (the tools ceiling file) and `schema/outputs/Local.dhall` (the
`local.report` output helper) import `./Agent.dhall` or `../Agent.dhall`. Relative imports
between schema files keep working in the published repository because its layout copies the
directory. Each file is a record of types and of "schemas". A Dhall schema is a record
`{ Type, default }` used with the record-completion operator `::`, so `A.Agent::{ name = "x",
behavior = … }` fills every unset field from `A.Agent.default`.

**How declarations are loaded.** Four loaders read declarations, and every Shikigami
executable goes through them:

- `Shikigami.Agent.Loader.loadAgent` (`shikigami-core/src/Shikigami/Agent/Loader.hs`) reads
  an agent declaration with `Dhall.inputFile auto`. `loadAgentFile` canonicalizes the path
  first. `loadAgentsReport` and `loadAgentsLoud` load a whole directory and log one JSON line
  per failure (`agents.manifest.load_failed`).
- `Shikigami.Playbook.loadBundle` (`shikigami-core/src/Shikigami/Playbook.hs`) reads a
  playbook bundle the same way, then validates it.
- `Shikigami.Capability.Declared.Catalog.loadToolCatalog`
  (`shikigami-core/src/Shikigami/Capability/Declared/Catalog.hs`) reads the tools file and
  falls back to a `ToolCatalogV1` shape for a file written before `remoteMcp` existed.
- `Shikigami.Trust.LocalOperator.Approvals.loadLocalApprovals`
  (`shikigami-core/src/Shikigami/Trust/LocalOperator/Approvals.hs`) reads the approvals file.

`Dhall.inputFile auto` parses the file and resolves its imports with Dhall's standard
resolver. A remote import is fetched over HTTP. If it carries `sha256:<hash>`, the hash is
checked, and the result is cached in `~/.cache/dhall`, so a hashed import is fetched once.
The loader then type-checks the result against the exact Dhall type that the Haskell
`FromDhall` instance expects. A record with a missing or extra field fails at this step. This
is why a declaration pinned to an older schema cannot simply be fetched and decoded by
today's loaders.

**Grant digests.** Under the local-operator trust tier, the operator grants a declaration
once per repository, either in the approvals file or by a confirmation in the terminal, which
is stored under the operator's state directory
([ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)).
A stored confirmation is keyed by a grant digest, `grantDigestAt` in
`shikigami-core/src/Shikigami/Trust/LocalOperator/Grant.hs`. It is `versionedDigest
"shikigami.local-grant/1"` over `toJSON` of the decoded `AgentDecl` plus the repository's
identity, and for a pack site also the site. Any change to the decoded declaration's JSON
makes the operator confirm again. The import line that produced the value is not part of
the digest. The run's own `declarationDigest` (`shikigami-core/src/Shikigami/Agent/RunRecord.hs`)
is the same kind of hash, without the repository.
[ADR-11](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md) requires
that a defaulted field added to `AgentDecl` is omitted from the JSON when it has its default.
So adding a schema field does not by itself change any existing declaration's digest.

**The API baseline.** `api-baseline/surfaces.dhall` lists Shikigami's public surfaces, and
`just api-baseline` checks them (policy: `docs/architecture/api-baseline.md`,
[ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
The agent declaration (`schema/Agent.dhall`), the playbook bundle, the local-operator file
and the `local.report` helper are *stable*. The tools ceiling is *provisional*. Each has a
`DhallSchema` check: a pinned semantic hash of the schema file and a corpus directory, such
as `api-baseline/corpus/agents`, whose files must keep loading through the real loaders
(`tools/api-baseline/src/ApiBaseline/Check/DhallSchema.hs`). The `agent-journal-codec`
surface pins the JSON of each corpus declaration under `api-baseline/goldens/agents`. A
*semantic hash* is what `dhall hash` prints: the SHA-256 of the import-resolved,
normalized expression. It is the value a `sha256:` import annotation must match. The rule
for a stable surface is that a breaking change needs a new ADR, a compatibility path and a
re-pin in the same commit, and an additive change is a reviewed re-pin.

**`shikigami-local new`.** `shikigami-agent/src/Shikigami/Agent/Command/Routine.hs`,
`scaffoldRoutine`, writes `~/.config/shikigami/agents/<name>.dhall` with the prelude line
`let R = <schemaDirectory>/Routine.dhall`. `scaffoldRoutine` takes the schema directory as
its second argument, and `shikigami-agent/test/Shikigami/Agent/RoutineSpec.hs` passes one.
`schemaDirectory` reads `SHIKIGAMI_SCHEMA` or
searches upward from the executable for a `schema/Routine.dhall`. The Nix packages set
`SHIKIGAMI_SCHEMA` to a copy of `schema/` under `share/shikigami/schema`
(`nix/qualification-package.nix`).

**Declarations outside the repository.** On this machine `~/.config/shikigami` holds two.
The user's one routine agent, `agents/repo-digest.dhall`, imports
`/Users/shinzui/Keikaku/bokuno/shikigami/schema/Routine.dhall`. The approvals file,
`local-operator.dhall`, imports `/Users/shinzui/Keikaku/bokuno/shikigami/schema/LocalOperator.dhall`.
The approvals file holds the operator's written grants, so it matters most that its value
does not change. The mori-keiro-ddd campaign in mori://shinzui/kikan under
`agents/campaigns/mori-keiro-ddd/` has four Dhall files, and three of them import the schema.
`mori-keiro-ddd.dhall` and `tools.dhall` import
`/Users/shinzui/Keikaku/bokuno/shikigami/schema/Agent.dhall`, and `playbook.dhall` imports
`…/schema/Playbook.dhall`. `repos.dhall` imports no schema file. `tools.dhall` is a fragment
that `mori-keiro-ddd.dhall` imports,
so the campaign has a schema import inside a nested local file. That campaign is driven by
mori://shinzui/kikan/plans/58-adopt-mori-s-keiro-and-ddd-extensions-across-the-keiro-based-kikan-backends-with-a-shikigami-campaign,
whose session asked for this plan. The Kikan binding's Dhall helpers
(`packs/kikan-shikigami-binding/dhall/Outputs.dhall`) are a separate provisional surface owned
by the binding. They import `../../../schema/Agent.dhall` by relative path, which keeps
working inside this repository. They are not published by this plan, so a declaration
outside the repository cannot import them by URL: GitHub serves no `schema/` under a
Shikigami commit once it is a submodule.

**The Nix builds.** `flake.nix` is generated by seihou and imports `flake.module.nix`, which
is this project's own. `flake.module.nix` builds every package through
`nix/qualification-package.nix` (five calls) and passes it `source = runtimeSource`: the
flake's own source (`inputs.self`), filtered to the package directories, `schema` and
`fixtures/qualification`. `nix/qualification-package.nix` copies each local package to
`packages/<name>` (`stagePackage`) and builds there with a generated `cabal.project`
(`packages: packages/*/*.cabal`). Its three install branches copy `${source}/schema` (the
machine daemon branch copies only `LocalOperator.dhall`) to `$out/share/shikigami/schema`.
The installed qualification fixtures import that copy by relative path. Two facts follow for
this plan. A flake's own source contains no submodule content, so after Milestone 1
`${source}/schema` is empty. And during the build `shikigami-core` sits at
`packages/shikigami-core`, so `../schema` from that package is `packages/schema`, which
nothing creates today. `tests/workspace/run-apple.sh` also copies `schema/Agent.dhall` and
`schema/LocalOperator.dhall` out of the working tree, which needs the submodule checked out.

**How mori does it** (the model this plan follows). mori://shinzui/mori keeps
mori://shinzui/mori-schema as a submodule at `schema/`. Paths below are within
mori://shinzui/mori; artifact-level URIs for source files are pending in Mori.
`mori-core/src/Mori/Schema/Embedded.hs` embeds every schema file with Template Haskell
(`file-embed`'s `embedDir`/`embedFile`) into a table keyed by repository-relative path. It
writes the path plainly, `$(embedDir "../schema/types")`, and `mori-core.cabal` does not list
the schema files, so mori relies on a source edit to trigger a rebuild.
`mori-schema-pin/src/Mori/Schema/TrustRoot.hs` defines the "trust root": the host
`raw.githubusercontent.com`, the owner `shinzui`, the repository `mori-schema`, a 40-hex
commit check, and `stripTrustRootUrl`. `mori-core/src/Mori/Config/EmbeddedResolver.hs`
replaces Dhall's remote fetch (`Dhall.Import.Status`'s `_remote` and `_remoteBytes` fields)
so that a trust-root URL at any commit returns the embedded bytes. Its fetch type is
`type RemoteFetch = URL -> StateT Status IO Text`, the type of Dhall's own
`Dhall.Import.fetchRemote`: the HTTP connection manager and the import stack that Dhall's
cross-origin check reads both live in `Status`. It also strips the
`sha256` from every trust-root import, in the entry file *and in every local file it
imports* (`loadClearingNestedHashes`). The module comment records why: when only the entry
file was cleared, a fragment kept its hash. That hash was then checked against the embedded
bytes, or answered from a warm Dhall cache with the old schema, so an additive change broke
every project split into fragments. `mori-schema-pin/src/Mori/Schema/Pin.hs` holds the
pinned URL and hash constants. `mori schema pin [--json]` prints them, and a `just
check-schema-pin` recipe guards their drift. `mori schema upgrade` rewrites a file's schema
import through `Mori.Config.AstMigration.rewriteRootSchemaImport`. It finds the import in
the parsed expression and replaces exactly that source span, so the file's formatting
survives. Mori's audit rules flag a stale pin.

**How seihou does it.** mori://shinzui/seihou also keeps its schema as a `schema/`
submodule. Its Nix flake adds a non-flake input `seihou-schema-src` pinned to the same commit
as the submodule and copies it into place before building, because a flake's own source does
not include submodules. `seihou-cli/src/Seihou/CLI/SchemaVersion.hs` holds the pinned URL and
hash used for generated files. Seihou does *not* intercept. Dhall fetches the named commit,
and `seihou-core/src/Seihou/Dhall/Eval.hs` decodes with `inputExprWithSettings` (no
type annotation) and `withDefaults`. That adds a default for a field that an older pin
omits, decoder by decoder (`moduleDecoder`, `agentLaunchDecoder`, `blueprintMigrationDecoder`,
`evalJudgementRefsFromFile`). The Decision Log explains why this plan follows mori instead.

**Durable workflows.** `AGENTS.md` requires that any change to a workflow body under
`shikigami-core/src/Shikigami/Agent/` or `shikigami-core/src/Shikigami/Flow/` follows
`docs/workflow-versioning.md`. This plan edits `Shikigami/Agent/Loader.hs`, which is a
loader, not a workflow body. One loader is reached from a workflow body:
`shikigami-core/src/Shikigami/Agent/Workflow.hs` runs `Shikigami.Playbook.pinPlaybook`, which
calls `loadBundle`, inside its `playbook-admission` step, and journals the result. The plan
changes how `loadBundle` resolves imports and nothing about what it returns for a bundle that
loads today, so it changes no step and no journaled value: the
`agent-journal-codec` baseline proves a corpus declaration still journals the same JSON. Run
`just keiro-gate` once at the end of Milestone 2 to confirm it reports nothing.

**Relevant ADRs.**
[ADR-11](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md)
(defaulted fields keep the journaled JSON, so additive schema changes keep digests).
[ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)
(the local operator grants a declaration once, under its digest).
[ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
(stable surfaces change additively, and the corpus must keep loading). No ADR yet covers how a
declaration outside the repository imports the schema; Milestone 4 writes one.


## Plan of Work

### Milestone 1: publish the repository and make `schema/` its submodule

Scope: create `shinzui/shikigami-schema` with the history of `schema/`, and replace the
in-tree directory with a submodule at the same commit's content. At the end, nothing a user
can observe in Shikigami has changed, and the raw URL of every schema file serves the same
bytes as `schema/` here.

Creating a public GitHub repository is outward-facing. Confirm with the user before running
`gh repo create`, unless the user has already approved this step in the session that
implements it.

Split the history with `git subtree split --prefix=schema -b schema-split` from a clean
checkout of `master`. Push that branch as `main` of the new repository. Add two files there
in one further commit: `README.md` (usage, modelled on seihou-schema's: the import form, how to
get the commit and hash from `shikigami-local schema pin`, and the compatibility promise from
ADR-133) and `mori.dhall` registering the project the way seihou-schema's does (type library,
language dhall, the GitHub repository). Add no licence file. Shikigami has none, its cabal
files carry no `license` field, and neither mori-schema nor seihou-schema has one. Which
licence a public repository carries is the user's decision; raise it in the same question
that confirms creating the repository. Do not add a
`package.dhall`. Every declaration imports the one file it needs, and per-file imports keep
each hash narrow.

In this repository, replace `schema/` with the submodule:
`git rm -r schema`, then `git submodule add https://github.com/shinzui/shikigami-schema.git schema`,
which checks out the new repository's head. Use the HTTPS URL in `.gitmodules`, so a clone
without SSH keys works (mori and seihou record the SSH URL, which a keyless clone cannot
fetch). Pushing a later schema change then needs a push URL in the local checkout, which is
not committed: `git -C schema remote set-url --push origin git@github.com:shinzui/shikigami-schema.git`.
The new repository's tree holds the same six schema files, so the commit replaces six
tracked files with one gitlink. Concrete Steps compares the bytes file by file.

A submodule changes what a checkout needs, and the plan must say so where a contributor
looks. A plain `git clone` and every `git worktree add` leave `schema/` empty until
`git submodule update --init` runs. An empty `schema/` breaks every relative import in the
repository and, after Milestone 2, the build. Add that command to the Quick Start of
`README.md` and a short "Schema submodule" section to `AGENTS.md`, since agents working in
this repository often start from a fresh worktree.

Nix: a flake's own source does not include submodule content (see "The Nix builds" in
Context and Orientation). Follow seihou and add a non-flake input to `flake.nix`, pinned to
the submodule's commit:

```nix
    # --- project-added input (NOT module-owned) ---------------------------------
    # Inputs cannot be declared from an imported flake-parts module, so this one
    # lives in the seihou-managed flake.nix: a future `seihou update` reports a
    # conflict here. Accept the generated file and re-add this block.
    #
    # The Dhall schema at the commit the `schema` submodule records
    # (`git ls-tree HEAD schema`); bump both together (`just schema-pin-check`).
    shikigami-schema-src = {
      url = "github:shinzui/shikigami-schema/<commit>";
      flake = false;
    };
```

Run `nix flake lock` so `flake.lock` gains the entry, and commit both files. Give
`nix/qualification-package.nix` a new argument `schema`, pass
`schema = inputs.shikigami-schema-src` at every call in `flake.module.nix`, and replace the
three `${source}/schema` reads with `${schema}`. The installed `share/shikigami/schema` stays
(see the Decision Log). In the configure phase, after the `verify-cohort.py` line so that the
verifier still sees only package directories, add `rm -rf packages/schema` and
`cp -R ${schema} packages/schema` when `dependenciesOnly` is false. The `rm` matters because
a restored build cache carries the previous `packages/` tree. That copy is what Milestone 2's
embedding reads as `../schema` from `packages/shikigami-core`. Remove `"schema"` from the
filter list of `runtimeSource` in `flake.module.nix`, because the flake source no longer
carries those files.

Acceptance: `cabal build all` succeeds; `just api-baseline` reports no finding (every schema
semantic hash is unchanged, because the bytes are unchanged); `bash
tests/workspace/build-apple.sh shikigami-local` (or the configured remote builder) builds, and
the built package still has `share/shikigami/schema/Agent.dhall`; and the raw URL serves the
submodule's bytes (see Concrete Steps).

### Milestone 2: embed the schema and answer pinned imports from it

Scope: a small set of modules in `shikigami-core` that embed the schema, recognize
shikigami-schema URLs, and resolve a declaration's imports with those URLs answered locally.
The four loaders are moved onto them. At the end, a declaration importing
`https://raw.githubusercontent.com/shinzui/shikigami-schema/<any commit>/Agent.dhall sha256:<any>`
loads with the network refused, and tests in `shikigami-core` show it.

Add these modules (names are a proposal; keep the shapes). Records follow the house rule of
unprefixed field names with `DuplicateRecordFields`.

`Shikigami.Schema.TrustRoot` (`shikigami-core/src/Shikigami/Schema/TrustRoot.hs`) owns the
URL grammar, the way mori's `Mori.Schema.TrustRoot` does:

```haskell
-- | A 40-character lowercase hexadecimal Git commit of shikigami-schema.
newtype SchemaCommit = SchemaCommit Text
  deriving stock (Eq, Ord, Show)

mkSchemaCommit :: Text -> Either Text SchemaCommit
schemaCommitText :: SchemaCommit -> Text

-- | A schema file's path within the repository, such as "Agent.dhall" or
-- "outputs/Local.dhall": relative, no "..", ending in ".dhall".
newtype SchemaPath = SchemaPath FilePath
  deriving stock (Eq, Ord, Show)

mkSchemaPath :: FilePath -> Either Text SchemaPath

-- | https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/<path>
data SchemaUrl = SchemaUrl
  { commit :: !SchemaCommit,
    path :: !SchemaPath
  }
  deriving stock (Eq, Show)

-- | Recognize a trust-root URL. HTTPS only, with no query and no `using` headers;
-- any other host, owner, repository or a malformed commit is Nothing, and Dhall
-- resolves it as usual.
parseSchemaUrl :: Dhall.Core.URL -> Maybe SchemaUrl

-- | The canonical HTTPS URL text.
renderSchemaUrl :: SchemaCommit -> SchemaPath -> Text
```

`Shikigami.Schema.Embedded` (`shikigami-core/src/Shikigami/Schema/Embedded.hs`) holds the
bytes and the commit:

```haskell
-- | The shikigami-schema commit this binary embeds. Checked in; `just
-- schema-pin-check` compares it with `git ls-tree HEAD schema`.
embeddedCommit :: SchemaCommit

-- | Every schema file under schema/, keyed by its path in the repository.
embeddedFiles :: Map SchemaPath ByteString

lookupEmbedded :: SchemaPath -> Maybe ByteString
```

Embed with `file-embed`. It is a dependency of `shikigami-core`'s `inspection` sub-library
only, so add it to the main library's `build-depends`. No new package enters the build plan,
so `nix/qualification/cohort.json` does not change. Use
`makeRelativeToProject "../schema" >>= embedDir` and keep the `.dhall` files, except
`mori.dhall` and anything under `mori/`: the published repository carries its own Mori
registration at the top level, and that is not a schema file. Have the splice fail with a
plain message when the result holds no `Agent.dhall`: `schema/ is empty: run git submodule
update --init`.

`embedDir` registers each embedded file with GHC, but cabal decides whether to rebuild a
package from the package's own file list, and `schema/` lies outside the package. Try listing
`../schema/*.dhall` and `../schema/outputs/*.dhall` in `extra-source-files`. If cabal refuses
a path outside the package directory, leave the list out, as mori does. Every committed
schema change still rebuilds, because a bump always edits `embeddedCommit`, which sits in the
same module as the splice. Only an uncommitted edit under `schema/` then needs a `touch` of
`Embedded.hs` before a binary sees it. Record which one applied in Surprises & Discoveries.

`Shikigami.Schema.Load` (`shikigami-core/src/Shikigami/Schema/Load.hs`) is the resolver:

```haskell
-- | Where a declaration named a schema file.
data SchemaPin = SchemaPin
  { file :: !FilePath, -- the local file whose import named it
    url :: !SchemaUrl
  }
  deriving stock (Eq, Show)

-- | A file pinned to a commit other than the embedded one. It was loaded against
-- the embedded one. The binary cannot tell an older commit from a newer one.
data SchemaPinWarning = SchemaPinWarning
  { file :: !FilePath,
    pinned :: !SchemaCommit,
    embedded :: !SchemaCommit
  }
  deriving stock (Eq, Show)

data SchemaLoadError
  = -- | A trust-root URL names a file this binary does not embed, typically a
    -- newer schema; the message names the pinned and embedded commits.
    NotEmbedded {file :: !FilePath, url :: !SchemaUrl, embedded :: !SchemaCommit}
  | -- | Dhall's own parse, import or type error, as `show` renders it today, and
    -- the pins seen before it failed.
    DhallFailure {message :: !Text, pins :: ![SchemaPin]}
  deriving stock (Eq, Show)

-- | Dhall's message unchanged. When a pin names another commit, one more
-- paragraph names both commits and says "upgrade shikigami".
renderSchemaLoadError :: SchemaLoadError -> Text

-- | How a remote import other than the trust root is fetched. This is the type
-- of Dhall's own 'Dhall.Import.fetchRemote', which reads its connection manager
-- and the import stack of its cross-origin check from 'Status'.
newtype RemoteFetch
  = RemoteFetch (Dhall.Core.URL -> StateT Dhall.Import.Status IO Text)

-- | Production: 'Dhall.Import.fetchRemote'. Tests and the API baseline:
-- 'refuseNetwork', which throws an error naming the URL.
dhallFetch, refuseNetwork :: RemoteFetch

data Resolved = Resolved
  { -- | Imports resolved, source positions kept, not yet normalized.
    expression :: !(Dhall.Core.Expr Dhall.Src.Src Void),
    file :: !FilePath,
    pins :: ![SchemaPin]
  }

-- | Parse and resolve every import: trust-root URLs from the embedded copy, with
-- their hashes cleared in this file and in every local file it imports.
resolveDeclaration :: RemoteFetch -> FilePath -> IO (Either SchemaLoadError Resolved)

-- | Decode a resolved declaration against a Haskell type, with the type check
-- that `Dhall.inputFile auto` performs today.
decodeResolved :: Dhall.Decoder a -> Resolved -> Either SchemaLoadError a

-- | A decoded declaration and the pins its files named.
data Loaded a = Loaded {value :: !a, pins :: ![SchemaPin]}

-- | 'resolveDeclaration', then 'decodeResolved'.
loadDeclaration ::
  RemoteFetch -> Dhall.Decoder a -> FilePath -> IO (Either SchemaLoadError (Loaded a))

-- | The semantic hash ("sha256:…") of a resolved expression: of its
-- alpha-beta-normal form, as `dhall hash` prints it.
semanticHash :: Resolved -> Text

-- | The semantic hash of an embedded file, from resolving its canonical URL at
-- 'embeddedCommit' with 'refuseNetwork'. These are the hashes `schema pin`
-- prints and `schema upgrade` writes, so no hash constant can drift from the
-- bytes.
embeddedHash :: SchemaPath -> IO (Either SchemaLoadError Text)

schemaPinWarnings :: [SchemaPin] -> [SchemaPinWarning]
renderSchemaPinWarning :: SchemaPinWarning -> Text
```

`embeddedHash` lives here, not in `Shikigami.Schema.Embedded`: it needs the resolver, which
imports `Embedded`, and Dhall resolution runs in `IO`.

Implement `resolveDeclaration` the way mori's `EmbeddedResolver` does, and read that module
before starting. Build a `Dhall.Import.Status` from `emptyStatusWithManager`. Override
`_remote` and `_remoteBytes` so a `parseSchemaUrl` match returns the embedded bytes, a miss
on the path raises `NotEmbedded`, and any other URL goes to the `RemoteFetch`. Record each
match in an `IORef [SchemaPin]`. Before handing an expression to Dhall, map over its imports
and set `hash = Nothing` on each trust-root import. Do the same for every local file the
expression imports, recursively (mori's `loadClearingNestedHashes`). Otherwise a fragment
such as the campaign's `tools.dhall` keeps its hash. That hash is then checked against the
embedded bytes, or answered from the Dhall cache with the old schema. Leave hashes on every
other import alone. Their checks remain Dhall's. One limit follows, and mori has it too: a
fragment that the declaration imports *with its own hash* (`./tools.dhall sha256:…`), or a
hashed remote import that is not the trust root, is checked by Dhall against a hash that
froze the old schema. Such a file fails with Dhall's integrity error after a schema change.
No declaration does this today; the user documentation of Milestone 4 says not to.

`decodeResolved` must keep today's semantics exactly, error text included, because
`LoadError` carries Dhall's message to the operator. Type-check the resolved expression
against the decoder's `expected` type while it still carries source positions
(`Dhall.expectWithSettings`, with `sourceName` and `rootDirectory` set from the file as
`Dhall.inputFile` sets them), then normalize, then `extract`. Do not normalize in
`resolveDeclaration`: a normalized expression has lost its positions, and a type error would
no longer name the line. This plan adds no tolerance in the decoders. Tolerance comes from
replay plus additive schema evolution.

Then move each of the four loaders onto `loadDeclaration`, keeping each loader's existing
name, type and behavior: `Shikigami.Agent.Loader.loadAgent` and `loadAgentFile`,
`Shikigami.Playbook.loadBundle`, `Shikigami.Capability.Declared.Catalog.loadToolCatalog`
(resolve once, then decode twice, for its current and its `ToolCatalogV1` attempt), and
`Shikigami.Trust.LocalOperator.Approvals.loadLocalApprovals`. Beside each, add a variant
that takes the fetch and returns the pins. The existing function is that variant at
`dhallFetch` with the pins dropped:

```haskell
loadAgentPinned :: RemoteFetch -> FilePath -> IO (Either LoadError (Loaded AgentDecl))
loadAgentFilePinned :: RemoteFetch -> FilePath -> IO (Either LoadError (Loaded AgentDecl))
loadBundlePinned :: RemoteFetch -> FilePath -> IO (Either [Text] (Loaded Bundle))
loadToolCatalogPinned :: RemoteFetch -> FilePath -> IO (Either Text (Loaded ToolCatalog))
loadLocalApprovalsPinned ::
  RemoteFetch -> CheckoutResolver -> FilePath -> IO (Either ApprovalsError (Loaded LocalApprovals))
```

`loadAgentFilePinned` canonicalizes the path as `loadAgentFile` does. `shikigami-local run`,
`up` and `doctor` load through `loadAgentFile`, so it is the variant Milestone 3 reads its
notices from. The fetch argument is what lets Milestone 4 run the baseline corpus with
`refuseNetwork`. Each loader's error text comes from `renderSchemaLoadError`, so a
declaration that fails against the embedded schema while naming another commit says so.
Have `loadAgentsLoud` log one line per warning:

```json
{"event":"agents.manifest.schema_pin","path":"…","pinned":"<commit>","embedded":"<commit>"}
```

Acceptance is the test module `shikigami-core/test/Shikigami/Schema/LoadSpec.hs`, run with
`refuseNetwork`. It needs fixtures under `shikigami-core/test/fixtures/schema-pins/`, each
written with real URLs and real hashes:

1. A declaration importing `Agent.dhall` at `embeddedCommit` loads to the same `AgentDecl`
   as the same declaration with `../../../../schema/Agent.dhall`, and reports no warning.
2. The same declaration pinned to an older shikigami-schema commit loads to the same value,
   with one `SchemaPinWarning` naming both commits. Pick a commit from the
   subtree-split history after the declaration baseline of 2026-11-17 (`c54933b5`), so that
   its `Agent.dhall` is additive-compatible with today's. Four commits touched `schema/`
   after it (`git log --oneline c54933b5..HEAD -- schema`), so the split history has four
   such commits, and the commit that adds `README.md` makes each of them older than the
   embedded one.
3. A declaration whose local fragment imports `Agent.dhall` at an older commit, with that
   commit's hash, loads. This is the mori nested-hash case.
4. A declaration pinned to another commit that sets a field the embedded `Agent.dhall` does
   not have fails. Its rendered error keeps Dhall's type error and adds both commits and
   "upgrade shikigami". This is the case of a declaration written for a newer schema than
   the binary's.
5. A trust-root URL naming a file the binary does not embed fails with `NotEmbedded`, and
   the rendered message names the pinned commit, the embedded commit and "upgrade
   shikigami".
6. A non-trust-root remote import with a wrong hash still fails with Dhall's integrity
   error. Serve it from a local HTTP fixture, or assert on an unhashed import that
   `refuseNetwork` refused it, whichever the test suite's existing helpers make simpler.

`just api-baseline` must still report nothing: the corpus loads, and the journal goldens are
unchanged. `just keiro-gate` reports nothing.

### Milestone 3: pin, upgrade, warn, and scaffold

Scope: the operator-facing commands. At the end, an operator can ask a binary which schema it
embeds, repin a file, see a warning when a declaration names another commit, and get a pinned
import from `new`.

Add a `schema` command group to `shikigami-local`
(`shikigami-agent/src/Shikigami/Agent/Command.hs`, with the implementation in a new
`shikigami-agent/src/Shikigami/Agent/Command/Schema.hs`).

`shikigami-local schema pin` prints the embedded commit and one ready-to-paste import per
schema file. `--json` prints one object with stable, additive keys:

```json
{"commit":"<40 hex>","files":[{"path":"Agent.dhall","url":"https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/Agent.dhall","hash":"sha256:<64 hex>"},…]}
```

`shikigami-local schema upgrade FILE… [--apply]` finds, in each file, every import that names
a Shikigami schema file and is not already the canonical form at `embeddedCommit`. That
means a trust-root URL at another commit, or a local import, absolute, home-anchored
(`~/…`) or relative, whose
path ends in `schema/` followed by an embedded file's path (`schema/Agent.dhall`,
`schema/outputs/Local.dhall`). The local rule also matches a path into an installed
`share/shikigami/schema`. Each such import is rewritten, by replacing exactly its
source span as mori's `rewriteRootSchemaImport` does, to `renderSchemaUrl embeddedCommit
path` and `embeddedHash path`. Without `--apply` the command prints what it would change and
writes nothing. With `--apply` it writes the file, then parses it again.

For each file it also loads the whole file before and after the rewrite, through
`resolveDeclaration`, and compares the two with `semanticHash`. It computes every file's
"before" value first and writes afterwards, so that rewriting a fragment such as
`tools.dhall` cannot hide a change in the "before" value of the file that imports it. Equal
means the declaration's value, and so every grant digest and declaration digest computed
from it, is unchanged. It prints `value unchanged: stored grants still apply`. Different
prints `value changes: a stored grant for this declaration will ask again`, followed by the
first lines of a structural diff of the two normal forms (`Dhall.Diff.diffNormalized`). When
the "before" load fails, for example because an absolute path no longer exists, it prints
`value before: not loadable (<reason>)` and still rewrites with `--apply`. The command exits
0 when every file was rewritten or was already current, and 1 when a file could not be parsed
or would not load after the rewrite (that file is then left unchanged). A usage error exits
as every other `shikigami-local` command's does, through the option parser.

`shikigami-local new` (`scaffoldRoutine` in
`shikigami-agent/src/Shikigami/Agent/Command/Routine.hs`) writes the prelude as:

```dhall
let R =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<embeddedCommit>/Routine.dhall
        sha256:<embeddedHash "Routine.dhall">
```

`scaffoldRoutine` then no longer needs a schema directory. Remove its second `FilePath`
parameter and `schemaDirectory`; nothing else reads either. Update
`shikigami-agent/test/Shikigami/Agent/RoutineSpec.hs`, which passes a schema directory today,
and have it load the scaffolded file with `loadAgentPinned refuseNetwork`. Remove the
`SHIKIGAMI_SCHEMA` wrapper line from `nix/qualification-package.nix` in the same change,
since only `schemaDirectory` read it. Keep the `share/shikigami/schema` copy (see the
Decision Log).

Surface the notice where an operator looks. `shikigami-local run` prints one
`renderSchemaPinWarning` line to stderr for each file it loaded that names another commit,
before the run starts. That covers the declaration and its fragments, and the tools and
approvals files, through the `…Pinned` loaders. It does not cover the playbook bundle: the
run loads the bundle inside the durable workflow (`pinPlaybook`, in the `playbook-admission`
step of `shikigami-core/src/Shikigami/Agent/Workflow.hs`), where nothing prints to the
operator's terminal. `doctor` and `shikigami-local playbook validate` report a bundle's pin.
For example:

```text
shikigami-local: repo-digest.dhall names shikigami-schema 3f1c…e2 but this binary embeds 9a07…41; loaded against 9a07…41. Repin with: shikigami-local schema upgrade /Users/…/repo-digest.dhall --apply (if 3f1c…e2 is the newer commit, upgrade shikigami instead)
```

`shikigami-local doctor` lists the same notices for every declaration under
`~/.config/shikigami/agents`, for the bundle of a declaration whose behavior is a playbook,
and for the approvals and tools files. Workers get them through
`loadAgentsLoud`'s JSON line from Milestone 2.

The CLI help of `shikigami-local` is a provisional API surface (`CliHelp`). The new `schema`
subcommands are additive. Add `[ "schema" ]`, `[ "schema", "pin" ]` and
`[ "schema", "upgrade" ]` to `localVerbs` in `api-baseline/surfaces.dhall`, then re-pin the
surface with `just api-baseline-pin cli-shikigami-local`
in the same commit, and add a Decision Log line to the surface's owning plan if
`docs/architecture/api-baseline.md` asks for one on a provisional surface.

### Milestone 4: hold the rule with the baseline, a drift check, docs and an ADR

Scope: make "a declaration that imports shikigami-schema by URL keeps loading, offline,
whatever commit it names" a checked rule, catch a
binary whose commit constant disagrees with its submodule, and document both.

Read the Decision Log entry on the pinned corpus first. Under replay an older pin loads the
embedded schema, so this corpus guards the import form: the URL grammar and the hash
clearing. Schema compatibility stays with the existing corpora, which already hold
declarations as they were written against older schemas.

The baseline tool shapes the layout. `loadCorpusFile` in
`tools/api-baseline/src/ApiBaseline/Check/DhallSchema.hs` picks one loader per surface from
the surface's `schema` string, and `corpusFiles` lists the `.dhall` files directly in the
corpus directory, not in its subdirectories. So use one directory per loader, and keep a
fragment in a subdirectory, where it is not itself loaded as a declaration:

- `api-baseline/corpus/pinned/agents/`: one declaration importing `Agent.dhall` at the
  embedded commit, one at an older commit, one importing `Routine.dhall` at a second older
  commit, and one whose fragment `fragments/tools.dhall` imports `Agent.dhall` at an older
  commit with that commit's hash.
- `api-baseline/corpus/pinned/playbooks/`: one bundle importing `Playbook.dhall` at an older
  commit.

Wire them into `api-baseline/surfaces.dhall` as three surfaces, each `stability = Stable`
and enforced. `agent-declaration-pinned` is a `DhallSchema` check with
`schema = "schema/Agent.dhall"`, the same `hash` as `agent-declaration` and
`corpus = "api-baseline/corpus/pinned/agents"`, with the rule "A declaration that imports
shikigami-schema by its published URL keeps loading offline, whatever commit it names".
`playbook-bundle-pinned` is the same for `schema/Playbook.dhall` and the playbooks directory.
`agent-journal-codec-pinned` is a `JournalCodec` check over
`api-baseline/corpus/pinned/agents` with goldens in `api-baseline/goldens/pinned`, created by
`just api-baseline-pin agent-journal-codec-pinned`. It is what holds the value: a
`DhallSchema` check only proves a file loads. Make `loadCorpusFile` call the `…Pinned`
loaders with `refuseNetwork` for every corpus, so the whole check is offline and
reproducible, and do the same for the two `loadAgent` calls of the `JournalCodec` check and
pin in `tools/api-baseline/src/ApiBaseline/Run.hs`. Run
it once with `XDG_CACHE_HOME` pointing at an empty scratch directory, to prove that no
cached Dhall fetch is answering.

Add `just schema-pin-check`. It fails, with a message naming both values, when `git ls-tree
HEAD schema` and `embeddedCommit` differ, when `git -C schema status --porcelain` is
non-empty, when the `shikigami-schema-src` input in `flake.nix` or its entry in `flake.lock`
names a different commit, or when
the submodule's commit is not on the published repository's `main` (`git -C schema branch -r
--contains <commit>`). Call it from the same place `just api-baseline` is documented as a
pre-merge check, in the `justfile` comment above it.

Write the user documentation. Add a section to `docs/user/writing-agents.md`, "Importing the
schema from outside this repository": the pinned form, `schema pin`, `schema upgrade`, what
the notice means, that a repin never changes a grant, and that a fragment should not be
imported with its own `sha256`. Four more pages show a schema import or the commands and need
the same change. `docs/user/routine-agents.md` shows what `new` writes, and its paragraph on
keeping an old profile generation and on `SHIKIGAMI_SCHEMA` no longer applies.
`docs/user/local-operator.md` shows `let L = /path/to/shikigami/schema/LocalOperator.dhall`.
`docs/user/declared-tools.md` shows `~/Keikaku/bokuno/shikigami/schema/Agent.dhall` and
`Tools.dhall`. `docs/user/cli.md` lists the `shikigami-local` commands and gains the two
`schema` commands. Write
`docs/user/` content in the bundle's profile (`docs/user/profile.dhall`) and run
`just user-docs-validate`. Document the developer workflow for a schema change in a new short
`docs/architecture/schema-publication.md`, and link it from `AGENTS.md`'s "Schema submodule"
section:
commit in `schema/`, push shikigami-schema, then in one commit here bump the gitlink, the
flake input with `nix flake lock`, and `embeddedCommit`, together with the Haskell that needs
the change; re-pin the API baseline and run `just schema-pin-check`.

Write the ADR. `docs/adr/` follows a plain filesystem convention, `NNNN-<slug>.md` with no
OKF profile, and the highest number today is 0143, so the new record is 0144 unless another
has landed (`ls docs/adr | tail -2`). Its title: "A declaration outside the repository imports
shikigami-schema at a pinned commit, and the binary answers every pin from its embedded
schema". It records the replay decision, the rejected seihou-style tolerant decoders and the
rejected copy-publish, the in-repository relative-import rule, and the digest argument from
the Decision Log.

### Milestone 5: migrate the declarations that exist

Scope: move the existing out-of-repository declarations to the pinned form without
disturbing their grants. At the end, no declaration on this machine imports the Shikigami
checkout by absolute path.

In this repository's reach, `~/.config/shikigami` holds two files that import the checkout
by absolute path: `agents/repo-digest.dhall` and the approvals file `local-operator.dhall`.
Run `shikigami-local schema upgrade ~/.config/shikigami/agents/repo-digest.dhall
~/.config/shikigami/local-operator.dhall`, read the report, then run it again with
`--apply`. It must say `value unchanged` for both. Then confirm that `shikigami-local run
repo-digest --no-confirm` in a repository where it already holds a stored grant runs without
asking. `--no-confirm` refuses rather than asks, so success proves the digest held. For the
approvals file, run an agent that is granted only by an entry in it, again with
`--no-confirm`; if the file grants nothing today, `shikigami-local doctor` loading it without
a problem is the proof. Then check that nothing is left:
`grep -rln '/Keikaku/bokuno/shikigami/schema' ~/.config/shikigami` prints nothing.

The mori-keiro-ddd campaign lives in mori://shinzui/kikan. Do not commit to the Kikan
repository from a Shikigami session unless the user asks. Send the plan 58 session (or the
user) the exact commands instead: `shikigami-local schema upgrade
agents/campaigns/mori-keiro-ddd/{mori-keiro-ddd,tools,playbook}.dhall`, then `--apply`,
committed in Kikan with its own trailers. Record the reported value lines in this plan's
Progress when they come back. On 2026-12-16 the user decided that the campaign keeps its
absolute-path imports until this plan is implemented; it does not take the interim monorepo
form. Kikan plan 58 records that in its Decision Log and cites this plan (Kikan commit
`4d219eb`). Expect the
three files to still import `/Users/shinzui/Keikaku/bokuno/shikigami/schema/…` when this
milestone runs.

In-repository declarations keep their relative imports (see the Decision Log); nothing to
migrate. Check that no in-repository file uses an absolute path:
`grep -rln '/Users/.*/schema/' --include='*.dhall' . | grep -v dist-newstyle` prints nothing.


## Concrete Steps

All commands run from the repository root, `/Users/shinzui/Keikaku/bokuno/shikigami`, unless
a step says otherwise.

Milestone 1, after the user confirms creating the public repository:

```bash
git switch master && git status --short   # must print nothing
git subtree split --prefix=schema -b schema-split
gh repo create shinzui/shikigami-schema --public \
  --description "Dhall schema for Shikigami declarations (agents, playbooks, tools, local operator)"
git push git@github.com:shinzui/shikigami-schema.git schema-split:main
```

Add `README.md` and `mori.dhall` in a scratch clone of the new repository, commit,
and push. Then in this repository:

```bash
git rm -r schema
git submodule add https://github.com/shinzui/shikigami-schema.git schema
git -C schema remote set-url --push origin git@github.com:shinzui/shikigami-schema.git
# HEAD still holds the in-tree files. Each must equal the submodule's copy.
for f in $(git ls-tree -r --name-only HEAD schema); do
  git show "HEAD:$f" | cmp - "$f" || echo "DIFFERS: $f"
done
git commit    # .gitmodules and the gitlink, with the Nix changes of Milestone 1
git ls-tree HEAD schema        # 160000 commit <commit>	schema
git branch -D schema-split
```

The loop prints nothing.

Check that the published bytes equal the submodule's:

```bash
c=$(git -C schema rev-parse HEAD)
curl -fsSL "https://raw.githubusercontent.com/shinzui/shikigami-schema/$c/Agent.dhall" | cmp - schema/Agent.dhall && echo same
echo "https://raw.githubusercontent.com/shinzui/shikigami-schema/$c/Agent.dhall" | dhall hash
```

Expected: `same`, then one `sha256:…` line. Then `cabal build all`, `just api-baseline` (no
findings), and the Nix build named in Milestone 1.

Milestones 2 and 3:

```bash
cabal test shikigami-core --test-options='--match "Shikigami.Schema"'
cabal build shikigami-local
cabal run -v0 shikigami-local -- schema pin
```

Expected shape of `schema pin`:

```text
shikigami-schema 9a07…41 (embedded in this binary)

let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/9a07…41/Agent.dhall
        sha256:…
let P =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/9a07…41/Playbook.dhall
        sha256:…
…
```

The hashes the binary computes from its embedded copy must be the ones the published files
have. With network, and with the `dhall` and `jq` commands on `PATH`:

```bash
cabal run -v0 shikigami-local -- schema pin --json \
  | jq -r '.files[] | "\(.url) \(.hash)"' \
  | while read -r url hash; do
      [ "$(echo "$url" | dhall hash)" = "$hash" ] || echo "HASH DIFFERS: $url"
    done
```

It prints nothing.

Milestone 5:

```bash
cabal run -v0 shikigami-local -- schema upgrade \
  ~/.config/shikigami/agents/repo-digest.dhall ~/.config/shikigami/local-operator.dhall
```

```text
~/.config/shikigami/agents/repo-digest.dhall
  line 2: /Users/shinzui/Keikaku/bokuno/shikigami/schema/Routine.dhall
       -> https://raw.githubusercontent.com/shinzui/shikigami-schema/9a07…41/Routine.dhall sha256:…
  value unchanged: stored grants still apply
~/.config/shikigami/local-operator.dhall
  line 5: /Users/shinzui/Keikaku/bokuno/shikigami/schema/LocalOperator.dhall
       -> https://raw.githubusercontent.com/shinzui/shikigami-schema/9a07…41/LocalOperator.dhall sha256:…
  value unchanged: stored grants still apply
dry run: nothing written (pass --apply)
```


## Validation and Acceptance

The plan is accepted when all of the following hold on a fresh build of `master`:

1. Offline load at any commit. `cabal test shikigami-core` passes, including
   `Shikigami.Schema.LoadSpec`'s six cases under `refuseNetwork`. The cases are: the embedded
   commit loads with no warning; an older commit loads to the same value with a warning; a
   nested fragment with an old hash loads; a declaration pinned elsewhere that does not
   type-check fails with Dhall's error and both commits; a file the
   binary does not embed fails naming both commits; another remote import's integrity check
   still applies.
2. The import form is held by the baseline. `just api-baseline` reports no finding with
   `XDG_CACHE_HOME` set to an empty directory, and its corpus includes
   `api-baseline/corpus/pinned/agents` and `api-baseline/corpus/pinned/playbooks`, which
   between them name at least two older commits. Breaking it on purpose shows the check
   works: temporarily change the repository name that `Shikigami.Schema.TrustRoot` recognizes
   (for example to `shikigami-schema-x`) and run `just api-baseline`. Every pinned corpus
   file is reported as "no longer loads", naming the URL that `refuseNetwork` refused, and
   the command exits 1. Revert. Schema compatibility itself is held as before, by the
   relative-import corpora.
3. No drift. `just schema-pin-check` exits 0. Temporarily change one hex digit of
   `embeddedCommit`, rerun, see it exit non-zero naming both commits, and revert.
4. The scaffold is portable. `XDG_CONFIG_HOME=$(mktemp -d) "$(cabal list-bin shikigami-local)"
   new hello` writes a declaration whose prelude is the shikigami-schema URL at the embedded
   commit with a hash. Set only `XDG_CONFIG_HOME`, which is where the agents directory is
   looked up; changing `HOME` would also move cabal's own store. `dhall resolve --file <that
   file>` run from another directory, with network,
   resolves it, which proves the hash is the real published one. The offline load is proved
   by `RoutineSpec`, which loads the scaffolded file with `refuseNetwork`. To see it on a
   real run, `shikigami-local run hello` inside a scratch Git repository loads it with the
   network unavailable, for example in a disposable Apple container without network.
5. Warning and repin. A copy of `repo-digest.dhall` pinned to an older commit makes
   `shikigami-local run` print the `names shikigami-schema … but this binary embeds …` line
   and still run. `shikigami-local schema upgrade <copy> --apply` rewrites it, reports
   `value unchanged`, and a second run prints no warning.
6. Grants survive migration. After Milestone 5, `shikigami-local run repo-digest
   --no-confirm` in a repository with an existing stored grant runs without a grant prompt or
   refusal, `schema upgrade` reported `value unchanged` for the approvals file, and
   `grep -rln '/Keikaku/bokuno/shikigami/schema' ~/.config/shikigami` prints nothing.
7. Nothing durable moved. `just keiro-gate` reports no finding, and the `agent-journal-codec`
   goldens are unchanged.


## Idempotence and Recovery

`git subtree split` is deterministic for the same history, and the split branch is local
until pushed. If the push or repository creation fails halfway, delete the local branch and
rerun. If the GitHub repository was created but the push failed, push again. Do not delete
and recreate a public repository once anyone has pinned a commit from it. A pinned commit must
stay fetchable forever, so never force-push `main` of shikigami-schema and never rewrite its
history.

The submodule conversion is one commit in this repository. `git revert` of it restores the
in-tree `schema/`. Until Milestone 2 nothing reads the submodule differently, so reverting
is safe.

`shikigami-local schema upgrade` without `--apply` writes nothing and can be run any number
of times. With `--apply` it rewrites only non-canonical imports, so running it twice changes
nothing the second time and reports `already current`. A file that fails to parse or load
after the rewrite is left as it was. Before migrating `~/.config/shikigami`, copy it
(`cp -a ~/.config/shikigami ~/.config/shikigami.bak-$(date +%Y%m%d)`), so the
original imports of the agents and of the approvals file can be restored by hand.

A checkout whose `schema/` is empty (a fresh clone or worktree) is repaired with
`git submodule update --init`. If the flake input and the gitlink disagree after a partial
bump, `just schema-pin-check` names both commits; set all three places (gitlink, flake input
with `nix flake lock`, `embeddedCommit`) to the submodule's commit and rerun it.

Stored grants are never edited by this plan. If a migration reports `value changes`, the
operator can restore the backup and keep running the old file until they choose to confirm
the new value.


## Interfaces and Dependencies

Dependencies already in the build plan: `dhall` (pinned to 1.42.3 in `cabal.project`;
`Dhall.Import.Status` with `_remote`/`_remoteBytes`, `Dhall.Import.fetchRemote`,
`emptyStatusWithManager`, `chainImport`, `localToPath`, `hashExpressionToCode`,
`Dhall.Core.alphaNormalize`, `Dhall.expectWithSettings`,
`Dhall.Diff.diffNormalized`, `Dhall.Parser.exprFromText`, `Dhall.Src`) and `file-embed`
(0.0.16.0), which the main library of `shikigami-core` must add to its `build-depends`.
These names were checked on 2026-12-16 against the local `dhall` source that
`mori registry show dhall-lang/dhall-haskell --full` points to.
Mori's `EmbeddedResolver` was written against the same API.

New modules, all in `shikigami-core`, as sketched in Milestone 2:
`Shikigami.Schema.TrustRoot` (`SchemaCommit`, `SchemaPath`, `SchemaUrl`,
`parseSchemaUrl`, `renderSchemaUrl`), `Shikigami.Schema.Embedded` (`embeddedCommit`,
`embeddedFiles`, `lookupEmbedded`) and `Shikigami.Schema.Load` (`SchemaPin`,
`SchemaPinWarning`, `SchemaLoadError`, `renderSchemaLoadError`, `RemoteFetch`, `dhallFetch`,
`refuseNetwork`, `Resolved`, `resolveDeclaration`, `decodeResolved`, `Loaded`,
`loadDeclaration`, `semanticHash`, `embeddedHash`, `schemaPinWarnings`,
`renderSchemaPinWarning`). The four loader modules gain `loadAgentPinned`,
`loadAgentFilePinned`, `loadBundlePinned`, `loadToolCatalogPinned` and
`loadLocalApprovalsPinned`. No existing
exported type changes. The exposed-module set of `shikigami-core` is pinned by the
provisional `core-exposed-modules` surface (an `ExposedSet` check), so the three new modules
are an additive re-pin: `just api-baseline-pin core-exposed-modules`.

New commands: `shikigami-local schema pin [--json]` and `shikigami-local schema upgrade FILE…
[--apply]`, in `shikigami-agent/src/Shikigami/Agent/Command/Schema.hs`.

New external artifact: the public GitHub repository `shinzui/shikigami-schema`, its `main`
history append-only, and a matching non-flake input `shikigami-schema-src` in `flake.nix`.
Register it in Mori after it exists (its own `mori.dhall`, then `mori observe` or the user's
usual registration step), so that mori://shinzui/shikigami-schema resolves.

This plan has no parent MasterPlan. Mori and seihou are models, not dependencies: no Shikigami
package depends on mori-core or seihou-core. Mirror the roughly 150 lines of resolver logic
rather than taking a dependency. A shared Dhall "embedded trust root" library for all three
tools is a possible follow-up and not part of this plan. The consumer that motivated it is
mori://shinzui/kikan/plans/58-adopt-mori-s-keiro-and-ddd-extensions-across-the-keiro-based-kikan-backends-with-a-shikigami-campaign.
Its campaign keeps its absolute-path imports until then and moves to the published form in
Milestone 5.


## Revision Notes

2026-12-16: Review against the working tree, before implementation. Corrected the Nix wiring
(the build stages packages under `packages/`, and the flake source carries no submodule
content), the Milestone 2 interface sketch (an import cycle, a fetch type that could not wrap
Dhall's, normalization that lost error positions, loader variants that return pins and take
the fetch), and the baseline corpus layout to fit the baseline tool. Added the approvals
file `~/.config/shikigami/local-operator.dhall` to the migration, and three more user pages
to the documentation work. Dropped recognition of the interim monorepo URL form and the
licence file, and corrected the Kikan commit that records the campaign's decision. The
reasons are in the last three Decision Log entries.
