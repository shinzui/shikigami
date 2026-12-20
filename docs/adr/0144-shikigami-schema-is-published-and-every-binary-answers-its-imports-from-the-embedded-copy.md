# 0144. shikigami-schema is published, and every binary answers its imports from the embedded copy

Date: 2026-12-19

Status: accepted. Builds on [ADR 133](0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).

## Context

Declarations outside this repository, such as routine agents under
`~/.config/shikigami`, the approvals file, the tools ceiling and campaigns in
other repositories, imported the schema by an absolute path into a checkout or
an installed Nix profile. Moving the checkout or removing a profile generation
broke them. `shikigami-local new` wrote such a path, and `SHIKIGAMI_SCHEMA`
redirected it. Dhall's own remedy, a remote import with an integrity hash,
freezes the schema the declaration was written against, so the next additive
field would fail the integrity check and ask for a confirmation again.

## Decision

The `schema/` directory is the public repository `shinzui/shikigami-schema`,
kept here as a Git submodule. A declaration outside this repository imports
`https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/<file>`
with that commit's `sha256`.

Every Shikigami binary embeds the schema at one commit (`embeddedCommit` in
`Shikigami.Schema.Embedded`) and answers every import in the trust root, at any
commit, from the embedded copy, offline. It clears the import's hash in the
entry file and in nested local fragments. The commit is a label for tools
outside Shikigami, such as `dhall` and editors, which fetch and check it as
usual. The binary still loads a file that names another commit, and prints a
notice naming both commits. `shikigami-local schema pin` prints the canonical
imports. `schema upgrade` repins a file by rewriting each import at its exact
source span, and reports whether the declaration's value changed.

The commit is named in three places: the gitlink, the `shikigami-schema-src`
flake input and lock, and `embeddedCommit`. `just schema-pin-check` requires
all three to agree, the submodule to be clean, and the commit to be on the
published main. The pinned API-baseline corpora load with the network refused.

## Alternatives

Fetching the named commit would make loads depend on the network and run code
against a schema the decoder was not built for. Honouring the hash freezes
every declaration at its first schema. A path into an installed profile is
what broke. Vendoring the schema into each consumer repository forks it.

## Consequences

A stable schema file must stay additive with defaults. A declaration pinned to
an older commit gets the current defaults. A declaration written for a newer
schema may fail to decode. Its error carries the skew note ("upgrade
shikigami"). Repinning never invalidates a stored grant by itself, because
grant digests come from the decoded declaration. A schema change is two
commits: one in shikigami-schema, pushed first, and one here that bumps all
three references. A fresh clone or worktree needs `git submodule update
--init`. The cabal package embeds `../schema` through `extra-source-files`
outside the package, which cabal accepts with a warning. The submodule cannot
be a flake input of this repository's own flake, so Nix reads it as a separate
non-flake input.
