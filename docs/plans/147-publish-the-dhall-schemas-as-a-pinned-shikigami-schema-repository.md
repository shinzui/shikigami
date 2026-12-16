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
named commit is not its own, it still loads the declaration and prints a warning that says
which commit the file names, which one the binary embeds and how to repin. `shikigami-local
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

- [ ] Milestone 1: `shinzui/shikigami-schema` exists, is public, and carries the history of
  `schema/`. This repository's `schema/` is a Git submodule of it, and every build
  (cabal and Nix) and `just api-baseline` pass unchanged.
- [ ] Milestone 2: `shikigami-core` embeds the schema and its commit, and every declaration
  loader answers a shikigami-schema import from the embedded copy, offline, at any commit,
  including inside nested local fragments. Tests in `shikigami-core` prove it with the network
  refused.
- [ ] Milestone 3: `shikigami-local schema pin`, `shikigami-local schema upgrade`, the
  pin warning on load, and the pinned import written by `shikigami-local new`.
- [ ] Milestone 4: the API baseline holds a corpus pinned to older shikigami-schema commits
  that must keep loading, `just schema-pin-check` catches a drifted pin, and the user
  documentation and an ADR describe the rule.
- [ ] Milestone 5: existing declarations outside the repository are migrated:
  `~/.config/shikigami/agents/repo-digest.dhall` here, and the mori-keiro-ddd campaign in
  mori://shinzui/kikan through its owning session. Each reports an unchanged value, and each
  stored grant still applies.


## Surprises & Discoveries

(None yet.)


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


## Outcomes & Retrospective

(To be filled during and after implementation.)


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
`let R = <schemaDirectory>/Routine.dhall`. `schemaDirectory` reads `SHIKIGAMI_SCHEMA` or
searches upward from the executable for a `schema/Routine.dhall`. The Nix packages set
`SHIKIGAMI_SCHEMA` to a copy of `schema/` under `share/shikigami/schema`
(`nix/qualification-package.nix`). The user's one routine agent today,
`~/.config/shikigami/agents/repo-digest.dhall`, imports
`/Users/shinzui/Keikaku/bokuno/shikigami/schema/Routine.dhall`.

**Declarations outside the repository.** Besides `repo-digest.dhall`, the mori-keiro-ddd
campaign in mori://shinzui/kikan under `agents/campaigns/mori-keiro-ddd/` has three files.
`mori-keiro-ddd.dhall` and `tools.dhall` import
`/Users/shinzui/Keikaku/bokuno/shikigami/schema/Agent.dhall`, and `playbook.dhall` imports
`…/schema/Playbook.dhall`. `tools.dhall` is a fragment that `mori-keiro-ddd.dhall` imports,
so the campaign has a schema import inside a nested local file. That campaign is driven by
mori://shinzui/kikan/plans/58-adopt-mori-s-keiro-and-ddd-extensions-across-the-keiro-based-kikan-backends-with-a-shikigami-campaign,
whose session asked for this plan. The Kikan binding's Dhall helpers
(`packs/kikan-shikigami-binding/dhall/Outputs.dhall`) are a separate provisional surface owned
by the binding. They are not published by this plan.

**How mori does it** (the model this plan follows). mori://shinzui/mori keeps
mori://shinzui/mori-schema as a submodule at `schema/`. Paths below are within
mori://shinzui/mori; artifact-level URIs for source files are pending in Mori.
`mori-core/src/Mori/Schema/Embedded.hs` embeds every schema file with Template Haskell
(`file-embed`'s `embedDir`/`embedFile`) into a table keyed by repository-relative path.
`mori-schema-pin/src/Mori/Schema/TrustRoot.hs` defines the "trust root": the host
`raw.githubusercontent.com`, the owner `shinzui`, the repository `mori-schema`, a 40-hex
commit check, and `stripTrustRootUrl`. `mori-core/src/Mori/Config/EmbeddedResolver.hs`
replaces Dhall's remote fetch (`Dhall.Import.Status`'s `_remote` and `_remoteBytes` fields)
so that a trust-root URL at any commit returns the embedded bytes. It also strips the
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
loader, not a workflow body. It changes no step and no journaled value: the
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
checkout of `master`. Push that branch as `main` of the new repository. Add three files there
in one further commit: `README.md` (usage, modelled on seihou-schema's: the import form, how to
get the commit and hash from `shikigami-local schema pin`, and the compatibility promise from
ADR-133), `mori.dhall` registering the project the way seihou-schema's does (type library,
language dhall, the GitHub repository), and a `LICENSE` matching Shikigami's. Do not add a
`package.dhall`. Every declaration imports the one file it needs, and per-file imports keep
each hash narrow.

In this repository, replace `schema/` with the submodule:
`git rm -r schema`, `git submodule add https://github.com/shinzui/shikigami-schema.git schema`,
then check the submodule out at the new repository's head. Use the HTTPS URL, so a clone
without SSH keys works. Because the new repository's tree at that commit holds the same six
files, `git diff HEAD~1 --stat -- schema` shows only the mode change to a gitlink, plus the
three new top-level files inside the submodule.

Nix: a flake's own source does not include submodules. Find where each Nix build reads
`schema/`. `nix/qualification-package.nix` copies `${source}/schema` into
`share/shikigami/schema`, and Milestone 2's Template Haskell embedding needs the files at
compile time. Follow seihou: add a non-flake input `shikigami-schema-src` to `flake.nix`,
pinned to the submodule's commit, and copy it to `schema/` in the source handed to each
package build. Comment the input with "bump together with `git ls-tree HEAD schema`". Milestone
4's `just schema-pin-check` checks that.

Acceptance: `cabal build all` succeeds; `just api-baseline` reports no finding (every schema
semantic hash is unchanged, because the bytes are unchanged); `bash
tests/workspace/build-apple.sh shikigami-local` (or the configured remote builder) builds; and
the raw URL serves the submodule's bytes (see Concrete Steps).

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

-- | Which published form a URL used.
data SchemaSource
  = -- | raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/<path>
    PublishedSchema
  | -- | raw.githubusercontent.com/shinzui/shikigami/<commit>/schema/<path>, the interim form
    MonorepoSchema
  deriving stock (Eq, Show)

data SchemaUrl = SchemaUrl
  { source :: !SchemaSource,
    commit :: !SchemaCommit,
    path :: !SchemaPath
  }
  deriving stock (Eq, Show)

-- | Recognize a trust-root URL. HTTPS only; any other host, owner, repository or
-- a malformed commit is Nothing, and Dhall resolves it as usual.
parseSchemaUrl :: Dhall.Core.URL -> Maybe SchemaUrl

-- | The canonical HTTPS URL text, always the PublishedSchema form.
renderSchemaUrl :: SchemaCommit -> SchemaPath -> Text
```

`Shikigami.Schema.Embedded` (`shikigami-core/src/Shikigami/Schema/Embedded.hs`) holds the
bytes and the commit:

```haskell
-- | The shikigami-schema commit this binary embeds. Checked in; `just
-- schema-pin-check` compares it with `git ls-tree HEAD schema`.
embeddedCommit :: SchemaCommit

-- | Every *.dhall file under schema/, keyed by its path in the repository.
embeddedFiles :: Map SchemaPath ByteString

lookupEmbedded :: SchemaPath -> Maybe ByteString

-- | The semantic hash ("sha256:…") of an embedded file, computed by resolving it
-- against embeddedFiles. These are the hashes `schema pin` prints and `schema
-- upgrade` writes, so no hash constant can drift from the bytes.
embeddedHash :: SchemaPath -> Either SchemaLoadError Text
```

Embed with `file-embed` (already a `shikigami-core` dependency):
`makeRelativeToProject "../schema" >>= embedDir`, keeping only `.dhall` files. List
`../schema/**/*.dhall` in `extra-source-files` so cabal rebuilds when a schema file changes.
If cabal refuses a path outside the package directory in `extra-source-files`, use
`addDependentFile` from the Template Haskell splice instead. Record which one worked in
Surprises & Discoveries.

`Shikigami.Schema.Load` (`shikigami-core/src/Shikigami/Schema/Load.hs`) is the resolver:

```haskell
-- | Where a declaration named a schema file.
data SchemaPin = SchemaPin
  { file :: !FilePath, -- the local file whose import named it
    url :: !SchemaUrl
  }
  deriving stock (Eq, Show)

data SchemaPinWarning
  = -- | Pinned to a commit other than the embedded one; loaded against the embedded one.
    PinnedElsewhere {file :: !FilePath, pinned :: !SchemaCommit, embedded :: !SchemaCommit}
  | -- | The interim monorepo form.
    MonorepoPin {file :: !FilePath, pinned :: !SchemaCommit}
  deriving stock (Eq, Show)

data SchemaLoadError
  = -- | A trust-root URL names a file this binary does not embed, typically a
    -- newer schema; the message names the pinned and embedded commits.
    NotEmbedded {file :: !FilePath, url :: !SchemaUrl, embedded :: !SchemaCommit}
  | DhallFailure !Text
  deriving stock (Eq, Show)

-- | How a remote import other than the trust root is fetched. Production uses
-- Dhall's own fetch; tests pass 'refuseNetwork' to prove a load is offline.
newtype RemoteFetch = RemoteFetch (Dhall.Core.URL -> IO ByteString)

dhallFetch, refuseNetwork :: RemoteFetch

data Resolved = Resolved
  { expression :: !(Dhall.Core.Expr Dhall.Src.Src Void),
    pins :: ![SchemaPin]
  }

-- | Parse, resolve every import (trust-root URLs from the embedded copy, with their
-- hashes cleared in this file and in every local file it imports), and normalize.
resolveDeclaration :: RemoteFetch -> FilePath -> IO (Either SchemaLoadError Resolved)

-- | Decode a resolved declaration against a Haskell type, with the type check that
-- `Dhall.inputFile auto` performs today.
decodeResolved :: Dhall.Decoder a -> Resolved -> Either SchemaLoadError a

schemaPinWarnings :: [SchemaPin] -> [SchemaPinWarning]
renderSchemaPinWarning :: SchemaPinWarning -> Text
```

Implement `resolveDeclaration` the way mori's `EmbeddedResolver` does, and read that module
before starting. Build a `Dhall.Import.Status` from `emptyStatusWithManager`. Override
`_remote` and `_remoteBytes` so a `parseSchemaUrl` match returns the embedded bytes, a miss
on the path raises `NotEmbedded`, and any other URL goes to the `RemoteFetch`. Record each
match in an `IORef [SchemaPin]`. Before handing an expression to Dhall, map over its imports
and set `hash = Nothing` on each trust-root import. Do the same for every local file the
expression imports, recursively (mori's `loadClearingNestedHashes`). Otherwise a fragment
such as the campaign's `tools.dhall` keeps its hash. That hash is then checked against the
embedded bytes, or answered from the Dhall cache with the old schema. Leave hashes on every
other import alone. Their checks remain Dhall's.

`decodeResolved` must keep today's semantics exactly: annotate the expression with the
decoder's `expected` type, type-check, then `extract`. This plan adds no tolerance in the
decoders. Tolerance comes from replay plus additive schema evolution.

Then move each of the four loaders onto `resolveDeclaration dhallFetch` and `decodeResolved`,
keeping each loader's existing type and behavior: `Shikigami.Agent.Loader.loadAgent`,
`Shikigami.Playbook.loadBundle`, `Shikigami.Capability.Declared.Catalog.loadToolCatalog`
(both its current and its `ToolCatalogV1` attempt), and
`Shikigami.Trust.LocalOperator.Approvals.loadLocalApprovals`. Add the warnings without
changing those exported types. Add `loadAgentWithPins :: FilePath -> IO (Either LoadError
(AgentDecl, [SchemaPinWarning]))` beside `loadAgent`, and have `loadAgentsLoud` log one line
per warning:

```json
{"event":"agents.manifest.schema_pin","path":"…","pinned":"<commit>","embedded":"<commit>","form":"published"}
```

Acceptance is the test module `shikigami-core/test/Shikigami/Schema/LoadSpec.hs`, run with
`refuseNetwork`. It needs fixtures under `shikigami-core/test/fixtures/schema-pins/`, each
written with real URLs and real hashes:

1. A declaration importing `Agent.dhall` at `embeddedCommit` loads to the same `AgentDecl`
   as the same declaration with `../../../../schema/Agent.dhall`, and reports no warning.
2. The same declaration pinned to an older shikigami-schema commit loads to the same value,
   with one `PinnedElsewhere` warning naming both commits. Pick a commit from the
   subtree-split history after the declaration baseline of 2026-11-17 (`c54933b5`), so that
   its `Agent.dhall` is additive-compatible with today's.
3. A declaration whose local fragment imports `Agent.dhall` at an older commit, with that
   commit's hash, loads. This is the mori nested-hash case.
4. The interim monorepo form loads, with a `MonorepoPin` warning.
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
means a trust-root URL at another commit, the interim monorepo form, or a local import whose
path ends in `schema/` followed by an embedded file's path (`schema/Agent.dhall`,
`schema/outputs/Local.dhall`). Each such import is rewritten, by replacing exactly its
source span as mori's `rewriteRootSchemaImport` does, to `renderSchemaUrl embeddedCommit
path` and `embeddedHash path`. Without `--apply` the command prints what it would change and
writes nothing. With `--apply` it writes the file, then parses it again.

For each file it also loads the whole file before and after the rewrite, through
`resolveDeclaration`, and compares the semantic hashes of the two resolved expressions. Equal
means the declaration's value, and so every grant digest and declaration digest computed
from it, is unchanged. It prints `value unchanged: stored grants still apply`. Different
prints `value changes: a stored grant for this declaration will ask again`, followed by the
first lines of a structural diff of the two normal forms (`Dhall.Diff.diffNormalized`). When
the "before" load fails, for example because an absolute path no longer exists, it prints
`value before: not loadable (<reason>)` and still rewrites with `--apply`. The command exits
0 when every file was rewritten or was already current, 1 when a file could not be parsed or
would not load after the rewrite (that file is then left unchanged), and 2 on a usage error.

`shikigami-local new` (`scaffoldRoutine` in
`shikigami-agent/src/Shikigami/Agent/Command/Routine.hs`) writes the prelude as:

```dhall
let R =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/<embeddedCommit>/Routine.dhall
        sha256:<embeddedHash "Routine.dhall">
```

`scaffoldRoutine` then no longer needs a schema directory. Remove its `FilePath` parameter
and `schemaDirectory` if nothing else uses it; `grep -rn schemaDirectory shikigami-agent`
decides. Keep `SHIKIGAMI_SCHEMA` in the Nix wrapper if another consumer reads it, and
otherwise remove it in the same change.

Surface the warning where an operator looks. `shikigami-local run` prints each
`renderSchemaPinWarning` line to stderr before it starts, for example:

```text
shikigami-local: repo-digest.dhall names shikigami-schema 3f1c…e2 but this binary embeds 9a07…41; loaded against 9a07…41. Repin with: shikigami-local schema upgrade /Users/…/repo-digest.dhall --apply
```

`shikigami-local doctor` lists the same warnings for every declaration under
`~/.config/shikigami/agents`. Workers get them through `loadAgentsLoud`'s JSON line from
Milestone 2.

The CLI help of `shikigami-local` is a provisional API surface (`CliHelp`). The new `schema`
subcommands are additive. Re-pin the surface with `just api-baseline-pin cli-shikigami-local`
in the same commit, and add a Decision Log line to the surface's owning plan if
`docs/architecture/api-baseline.md` asks for one on a provisional surface.

### Milestone 4: hold the rule with the baseline, a drift check, docs and an ADR

Scope: make "a declaration pinned to an older commit keeps loading" a checked rule, catch a
binary whose commit constant disagrees with its submodule, and document both.

Add `api-baseline/corpus/pinned/`, a corpus of declarations that import shikigami-schema by
URL. Include one at the embedded commit and one at each of at least two older commits from
the split history, covering `Agent.dhall`, `Playbook.dhall` and `Routine.dhall`. Add one more
whose fragment imports at an older commit. Wire it into `api-baseline/surfaces.dhall`. Either
add it as a second corpus on the `agent-declaration` surface, if `Surface.dhall`'s
`DhallSchema` check can take more than one, or add a new surface
`agent-declaration-pinned` with `stability = Stable` and `rule = "A declaration pinned to any
published shikigami-schema commit keeps loading to the same value"`. Make the API baseline's
loader use `resolveDeclaration refuseNetwork`, so the check is offline and reproducible. Run
it once with `XDG_CACHE_HOME` pointing at an empty scratch directory, to prove that no
cached Dhall fetch is answering.

Add `just schema-pin-check`. It fails, with a message naming both values, when `git ls-tree
HEAD schema` and `embeddedCommit` differ, when `git -C schema status --porcelain` is
non-empty, when the flake's `shikigami-schema-src` input names a different commit, or when
the submodule's commit is not on the published repository's `main` (`git -C schema branch -r
--contains <commit>`). Call it from the same place `just api-baseline` is documented as a
pre-merge check, in the `justfile` comment above it.

Write the user documentation. Add a section to `docs/user/writing-agents.md`, "Importing the
schema from outside this repository": the pinned form, `schema pin`, `schema upgrade`, what
the warning means, and that a repin never changes a grant. Update `docs/user/routine-agents.md`
where it shows what `new` writes. Write
`docs/user/` content in the bundle's profile (`docs/user/profile.dhall`) and run
`just user-docs-validate`. Document the developer workflow for a schema change in
`docs/workflow-versioning.md` or a new short `docs/architecture/schema-publication.md`:
commit in `schema/`, push shikigami-schema, bump the gitlink, the flake input and
`embeddedCommit` together, re-pin the API baseline, run `just schema-pin-check`.

Write the ADR, using the repository's existing filesystem convention (see the skill's ADR.md
for how to choose the next number): "A declaration outside the repository imports
shikigami-schema at a pinned commit, and the binary answers every pin from its embedded
schema". It records the replay decision, the rejected seihou-style tolerant decoders and the
rejected copy-publish, the in-repository relative-import rule, and the digest argument from
the Decision Log.

### Milestone 5: migrate the declarations that exist

Scope: move the existing out-of-repository declarations to the pinned form without
disturbing their grants. At the end, no declaration on this machine imports the Shikigami
checkout by absolute path.

In this repository's reach: run `shikigami-local schema upgrade
~/.config/shikigami/agents/repo-digest.dhall`, read the report, then run it again with
`--apply`. It must say `value unchanged`. Then confirm that `shikigami-local run repo-digest
--no-confirm` in a repository where it already holds a stored grant runs without asking.
`--no-confirm` refuses rather than asks, so success proves the digest held. Grep for any
other absolute import: `grep -rln '/Keikaku/bokuno/shikigami/schema' ~/.config/shikigami`.

The mori-keiro-ddd campaign lives in mori://shinzui/kikan. Do not commit to the Kikan
repository from a Shikigami session unless the user asks. Send the plan 58 session (or the
user) the exact commands instead: `shikigami-local schema upgrade
agents/campaigns/mori-keiro-ddd/{mori-keiro-ddd,tools,playbook}.dhall`, then `--apply`,
committed in Kikan with its own trailers. Record the reported value lines in this plan's
Progress when they come back. On 2026-12-16 the user decided that the campaign keeps its
absolute-path imports until this plan is implemented; it does not take the interim monorepo
form. Kikan plan 58 cites this plan in its Decision Log (Kikan commit `0df6586`). Expect the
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

Add `README.md`, `mori.dhall` and `LICENSE` in a scratch clone of the new repository, commit,
and push. Then in this repository:

```bash
git rm -r schema
git submodule add https://github.com/shinzui/shikigami-schema.git schema
git -C schema checkout <head commit of main>
git ls-tree HEAD schema        # after committing: 160000 commit <commit>	schema
git branch -D schema-split
```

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

Milestone 5:

```bash
cabal run -v0 shikigami-local -- schema upgrade ~/.config/shikigami/agents/repo-digest.dhall
```

```text
~/.config/shikigami/agents/repo-digest.dhall
  line 2: /Users/shinzui/Keikaku/bokuno/shikigami/schema/Routine.dhall
       -> https://raw.githubusercontent.com/shinzui/shikigami-schema/9a07…41/Routine.dhall sha256:…
  value unchanged: stored grants still apply
dry run: nothing written (pass --apply)
```

Interim, for a declaration outside the repository that cannot wait for Milestone 2. This uses
today's binaries and needs no code. The commit must be on `origin/master`:

```bash
git fetch origin && c=$(git rev-parse origin/master)
echo "https://raw.githubusercontent.com/shinzui/shikigami/$c/schema/Agent.dhall" | dhall hash
```

Write `let A = https://raw.githubusercontent.com/shinzui/shikigami/<c>/schema/Agent.dhall
sha256:<hash>`. It loads while the binary in use was built from a commit whose `schema/` equals
`<c>`'s. Repin when the binary is rebuilt with a schema change.


## Validation and Acceptance

The plan is accepted when all of the following hold on a fresh build of `master`:

1. Offline load at any commit. `cabal test shikigami-core` passes, including
   `Shikigami.Schema.LoadSpec`'s six cases under `refuseNetwork`. The cases are: the embedded
   commit loads with no warning; an older commit loads to the same value with a warning; a
   nested fragment with an old hash loads; the monorepo form loads with a warning; a file the
   binary does not embed fails naming both commits; another remote import's integrity check
   still applies.
2. Older pins are held by the baseline. `just api-baseline` reports no finding, and its corpus
   includes `api-baseline/corpus/pinned/` with at least two older commits. Breaking it on
   purpose shows the check works: temporarily remove a field from `schema/Agent.dhall`'s
   `Agent.default` and run `just api-baseline`. It reports a pinned corpus file that "no longer
   loads" and exits 1. Revert.
3. No drift. `just schema-pin-check` exits 0. Temporarily change one hex digit of
   `embeddedCommit`, rerun, see it exit non-zero naming both commits, and revert.
4. The scaffold is portable. `HOME=$(mktemp -d) cabal run -v0 shikigami-local -- new hello`
   writes a declaration whose prelude is the shikigami-schema URL at the embedded commit with
   a hash. `dhall resolve --file <that file>` run from another directory, with network,
   resolves it, which proves the hash is the real published one. `shikigami-local run hello`
   inside a scratch Git repository loads it with networking unavailable (for example inside a
   disposable Apple container with no network, or by asserting through the `LoadSpec` path).
5. Warning and repin. A copy of `repo-digest.dhall` pinned to an older commit makes
   `shikigami-local run` print the `names shikigami-schema … but this binary embeds …` line
   and still run. `shikigami-local schema upgrade <copy> --apply` rewrites it, reports
   `value unchanged`, and a second run prints no warning.
6. Grants survive migration. After Milestone 5, `shikigami-local run repo-digest
   --no-confirm` in a repository with an existing stored grant runs without a grant prompt or
   refusal.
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
after the rewrite is left as it was. Before migrating `~/.config/shikigami/agents`, copy it
(`cp -a ~/.config/shikigami/agents ~/.config/shikigami/agents.bak-$(date +%Y%m%d)`), so the
original imports can be restored by hand.

Stored grants are never edited by this plan. If a migration reports `value changes`, the
operator can restore the backup and keep running the old file until they choose to confirm
the new value.


## Interfaces and Dependencies

Dependencies already in `shikigami-core`: `dhall >= 1.42` (`Dhall.Import.Status` with
`_remote`/`_remoteBytes`, `Dhall.Import.hashExpressionToCode`, `Dhall.Core.alphaNormalize`,
`Dhall.Diff.diffNormalized`, `Dhall.Parser.exprFromText`, `Dhall.Src`) and `file-embed`.
Check the exact field names of `Dhall.Import.Status` against the `dhall` version in the
build plan: `mori registry show dhall-lang/dhall-haskell --full` gives the local source path.
Mori's `EmbeddedResolver` was written against the same API.

New modules, all in `shikigami-core`, as sketched in Milestone 2:
`Shikigami.Schema.TrustRoot` (`SchemaCommit`, `SchemaPath`, `SchemaSource`, `SchemaUrl`,
`parseSchemaUrl`, `renderSchemaUrl`), `Shikigami.Schema.Embedded` (`embeddedCommit`,
`embeddedFiles`, `lookupEmbedded`, `embeddedHash`) and `Shikigami.Schema.Load` (`SchemaPin`,
`SchemaPinWarning`, `SchemaLoadError`, `RemoteFetch`, `dhallFetch`, `refuseNetwork`,
`Resolved`, `resolveDeclaration`, `decodeResolved`, `schemaPinWarnings`,
`renderSchemaPinWarning`). `Shikigami.Agent.Loader` gains `loadAgentWithPins`. No existing
exported type changes. If `shikigami-core`'s exposed-module set is pinned by the `ExposedSet`
surface, the three new modules are an additive re-pin, `just api-baseline-pin <surface>`.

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
It can proceed on the interim form today and moves to the published form in Milestone 5.
