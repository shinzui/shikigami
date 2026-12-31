# Validate use-case feature coverage and request metadata. Independent review
# provenance is added only when a review occurs, so these recipes omit --strict.
[group("docs")]
use-cases-validate:
    okf validate docs/use-cases \
      --profile docs/use-cases/profile.dhall \
      --profile-enforce \
      --log-enforce

[group("docs")]
use-cases-index:
    okf index docs/use-cases --write --okf-version 0.2
    python3 -c 'from pathlib import Path; [p.write_text(p.read_text().rstrip() + "\n") for p in Path("docs/use-cases").rglob("index.md")]'

[group("docs")]
improvement-requests-validate:
    okf validate docs/improvement-requests \
      --profile docs/improvement-requests/profile.dhall \
      --profile-enforce \
      --log-enforce

[group("docs")]
improvement-requests-index:
    okf index docs/improvement-requests --write --okf-version 0.2
    python3 -c 'from pathlib import Path; p = Path("docs/improvement-requests/index.md"); p.write_text(p.read_text().rstrip() + "\n")'

# Validate capability claims and the evidence/dependency links the profile cannot check.
# Independent reviews are recommended; do not invent provenance to satisfy --strict.
[group("docs")]
capabilities-validate:
    okf validate docs/capabilities \
      --profile docs/capabilities/profile.dhall \
      --profile-enforce \
      --log-enforce
    python3 tools/check-capabilities.py

[group("docs")]
capabilities-index:
    okf index docs/capabilities --write --okf-version 0.2
    python3 -c 'from pathlib import Path; p = Path("docs/capabilities/index.md"); p.write_text(p.read_text().rstrip() + "\n")'

# Validate user documentation against the shared reader-intent profile.
[group("docs")]
user-docs-validate:
    okf validate docs/user \
      --strict \
      --profile docs/user/profile.dhall \
      --profile-enforce \
      --log-enforce

# Regenerate the user documentation catalog while preserving the curated README.
[group("docs")]
user-docs-index:
    okf index docs/user --write --okf-version 0.2

# Strictly validate commit-pinned review records against the shared
# assurance.reviews profile. Findings stay in the review body or become records
# in the owning bug-report or improvement-request bundle.
[group("docs")]
reviews-validate:
    okf validate docs/reviews \
      --strict \
      --profile docs/reviews/profile.dhall \
      --profile-enforce \
      --log-enforce

# Create the dev database (idempotent) and apply the full schema.
# Relies on the PG* environment variables set by the nix devShell (flake.nix):
# PGHOST is a Unix-socket dir inside the repo, PGDATABASE=shikigami.
create-database:
    #!/usr/bin/env bash
    set -euo pipefail
    # Create the database only if it does not already exist (idempotent).
    if ! psql -h "$PGHOST" -d postgres -tAc \
        "SELECT 1 FROM pg_database WHERE datname='$PGDATABASE'" | grep -q 1; then
      createdb -h "$PGHOST" "$PGDATABASE"
    fi
    just migrate

# Apply the full schema via the shikigami-migrate executable (pg-migrate). One
# pass applies the kiroku, keiro, kioku, pgmq and shikigami migration components in
# dependency order — no copied .sql files; each library embeds its own — and
# then reconciles keiro's read-model registry. pg-migrate records what it applied
# and skips it next time, so re-running is a no-op.
#
# The leading `touch` forces cabal to re-run the Template Haskell splice that
# embeds sql-migrations/*.sql into the binary. pg-migrate's recompile plugin
# already tracks the manifest, but touching the .cabal also covers a stale
# configure after a git pull, and costs one tiny recompile.
#
# libpq's connection-string parser needs a 'user' value; the trust-auth
# superuser role is the current OS user (initdb default).
migrate:
    #!/usr/bin/env bash
    set -euo pipefail
    touch shikigami-migrations/shikigami-migrations.cabal
    DATABASE_URL="host=$PGHOST dbname=$PGDATABASE user=$(id -un)" \
      cabal run shikigami-migrate -- up

# Show what the migration plan would do without touching the database.
migrate-status:
    #!/usr/bin/env bash
    set -euo pipefail
    DATABASE_URL="host=$PGHOST dbname=$PGDATABASE user=$(id -un)" \
      cabal run shikigami-migrate -- status

# Reject migration SQL whose object ownership depends on the caller's
# search_path. The checker reports the single checksum-immutable historical
# exception and separately scans the vendored PGMQ snapshot.
migration-schema-isolation:
    bash tools/check-migration-schema-isolation.sh

# Run the public HTTP contract against an isolated server and disposable
# PostgreSQL instance. The runner owns and cleans up every process it starts.
hurl:
    bash tests/hurl/run.sh

# Scaffold a new shikigami migration and append it to the manifest.
#
# pg-migrate orders migrations by their position in
# shikigami-migrations/sql-migrations/manifest, not by filename. Filenames use
# increasing four-digit numbers. Preserve historical gaps and deployed identities.
# The durable migration identity is <component>/<filename without extension>,
# so names are fixed once deployed; append new migrations without renumbering.
#
# Both the manifest and every file it lists are compilation dependencies: a stray
# .sql file or a missing manifest entry fails the build rather than silently
# shipping an incomplete component.
# Usage: just new-migration add-foo
new-migration name="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -z "{{name}}" ]; then
      echo "usage: just new-migration name=<slug>   (slug: [a-z0-9-])" >&2
      exit 1
    fi
    if ! printf '%s' "{{name}}" | grep -Eq '^[a-z0-9][a-z0-9-]*$'; then
      echo "error: name must match [a-z0-9-] (got '{{name}}')" >&2
      exit 1
    fi
    dir="shikigami-migrations/sql-migrations"
    previous=0
    while IFS= read -r entry || [ -n "$entry" ]; do
      if [[ ! "$entry" =~ ^([0-9]{4})-[a-z0-9][a-z0-9-]*\.sql$ ]]; then
        echo "error: invalid migration filename '$entry'" >&2
        exit 1
      fi
      number=$((10#${BASH_REMATCH[1]}))
      if (( number <= previous )); then
        echo "error: migration filenames must increase, got '$entry'" >&2
        exit 1
      fi
      previous=$number
    done < "${dir}/manifest"
    next=$((previous + 1))
    if (( next > 9999 )); then
      echo "error: four-digit migration numbers are exhausted" >&2
      exit 1
    fi
    file="$(printf '%04d' "$next")-{{name}}.sql"
    dest="${dir}/${file}"
    if [ -e "$dest" ]; then
      echo "error: $dest already exists" >&2
      exit 1
    fi
    cat > "$dest" <<EOF
    -- Migration: {{name}}
    -- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

    -- Qualify every persistent object with its owning schema. Migration SQL may
    -- not mutate search_path. Validate with: just migration-schema-isolation.
    EOF
    if [[ -s "${dir}/manifest" && -n "$(tail -c 1 "${dir}/manifest")" ]]; then
      printf '\n' >> "${dir}/manifest"
    fi
    printf '%s\n' "$file" >> "${dir}/manifest"
    echo "Created $dest and appended it to ${dir}/manifest"

# ── The keiro-dsl specification gate ────────────────────────────────────────
#
# domain/shikigami.keiro-workspace is the checked source of truth for
# Shikigami's durable workflow identities. These recipes are the gate: run
# `just keiro-gate` before merging anything that touches domain/, the generated
# layer under shikigami-core/src/Shikigami/*/Generated/, or a durable identity.
# Run `just api-baseline` before every merge: since the declaration baseline it
# exits non-zero on a breaking change to an enforcing public surface.
#
# keiro-dsl is pinned to the cohort version by cabal.project (constraints +
# extra-packages), so `cabal run keiro-dsl` is the same toolchain for everyone
# and does not depend on PATH or on a keiro checkout.

# Check the composed workspace with the language floor, every warning denied,
# and both machine-readable reports.
#
# --min-language 6 fails any member whose *effective* version is below 6 with
# LanguageVersionBelowMinimum. --deny-warnings is the fleet standard
# (mori://shinzui/keiro-runtime-patterns/docs/keiro-dsl-adoption): a keiro-dsl
# warning is a real finding, and a new one appearing on a toolchain upgrade is
# a finding about this specification, not a reason to pre-commit to ignoring
# it. --fail-on-opaque raises CoverageOpaqueGateExceeded as an error if a new
# opaque boundary appears on a persisted root.
domain-diagrams:
    cabal test shikigami-core-diagrams-test --test-options=--write-atlas

keiro-check:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p build
    cabal run -v0 keiro-dsl -- check domain/shikigami.keiro-workspace \
      --min-language 6 \
      --deny-warnings \
      --explain-bindings \
      --report-out build/keiro-check-report.json \
      --coverage-report build/keiro-coverage.json \
      --fail-on-opaque

# Assert that every member declares its language rather than inheriting one.
#
# This is part of the gate, not a convenience. A member that loses its preamble
# falls back to legacy version 1 *silently*, and composition then fails with
# WorkspaceLanguageVersionMismatch rather than naming the real cause. Asserting
# sourceForm == "declared" reports the real cause.
keiro-inspect:
    #!/usr/bin/env bash
    set -euo pipefail
    report="$(cabal run -v0 keiro-dsl -- inspect domain/shikigami.keiro-workspace --format=json)"
    printf '%s\n' "$report"
    fail() { echo "keiro-inspect: $1" >&2; exit 1; }
    printf '%s' "$report" | grep -q '"languageSupport":"stable"' \
      || fail "the effective contract is not the expected stable Language 6"
    forms="$(printf '%s' "$report" | grep -o '"sourceForm":"[^"]*"' | sort -u)"
    [ "$forms" = '"sourceForm":"declared"' ] \
      || fail "a member does not declare its language version: $forms"
    versions="$(printf '%s' "$report" | grep -o '"effectiveLanguageVersion":[0-9]*' | sort -u)"
    [ "$versions" = '"effectiveLanguageVersion":6' ] \
      || fail "a member's effective language version is not 6: $versions"
    members="$(printf '%s' "$report" | grep -o '"sourceForm"' | wc -l | tr -d ' ')"
    [ "$members" -ge 1 ] || fail "the workspace reported no members"
    echo "keiro-inspect: $members member(s), all declared at language 6 (stable)"

keiro-topology-check:
    cabal run -v0 keiro-dsl -- topology domain/shikigami.keiro-workspace --check shikigami-core/data/shikigami.topology.json

# Regenerate the generated layer, then prove the regeneration was a no-op.
#
# Determinism is the property that makes a committed generated file trustworthy:
# it is what the current specification produces, not what someone's editor left
# behind. `git diff --exit-code` after a scaffold is the whole test.
keiro-scaffold:
    #!/usr/bin/env bash
    set -euo pipefail
    cabal run -v0 keiro-dsl -- scaffold domain/shikigami.keiro-workspace \
      --out shikigami-core/src --topology-out shikigami-core/data/shikigami.topology.json
    git diff --exit-code -- shikigami-core/src shikigami-core/data/shikigami.topology.json \
      || { echo "keiro-scaffold: the committed generated layer is out of date; commit the regeneration" >&2; exit 1; }

# Classify a proposed change to a durable contract across the six compatibility
# surfaces and exit non-zero on a gated BREAKING finding.
#
# `diff` reconstructs the old manifest *and* its old member set with `git show`,
# so it must run inside the repository. Pass a ref: `just keiro-diff HEAD^`, or
# the merge base with master for a branch.
keiro-diff since="HEAD^":
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p build
    cabal run -v0 keiro-dsl -- diff domain/shikigami.keiro-workspace \
      --since {{since}} \
      --explain \
      --deny AggGuardRelationUnknown,AggGuardRemedyUnavailable \
      --report-out build/keiro-diff.json \
      --replay-impact-out build/keiro-replay-impact.json

# The whole gate, in the order a failure is cheapest to read.
keiro-gate since="HEAD^":
    #!/usr/bin/env bash
    set -euo pipefail
    just keiro-check
    just keiro-inspect
    just keiro-topology-check
    just keiro-scaffold
    just keiro-diff {{since}}
    cabal test keiro-shikigami-conformance

# Stable language/package invariants with mutation checks.
haskell-conventions:
    python3 tools/style/check_haskell.py
    python3 -m unittest discover -s tools/style -v

# Check that the three places naming the embedded shikigami-schema commit agree
# (docs/architecture/schema-publication.md): the `schema` submodule's gitlink,
# `embeddedCommit` in Shikigami.Schema.Embedded, and the shikigami-schema-src
# input in flake.nix and flake.lock. Also that the submodule is clean and its
# commit is on the published main. Run it before merging, beside api-baseline.
schema-pin-check:
    #!/usr/bin/env bash
    set -euo pipefail
    fail() { echo "schema-pin-check: $*" >&2; exit 1; }
    gitlink="$(git ls-tree HEAD schema | awk '$2 == "commit" { print $3 }')"
    [ -n "$gitlink" ] || fail "schema is not a submodule at HEAD"
    embedded="$(sed -n 's/.*mkSchemaCommit "\([0-9a-f]\{40\}\)".*/\1/p' shikigami-core/src/Shikigami/Schema/Embedded.hs)"
    [ "$embedded" = "$gitlink" ] || fail "embeddedCommit is ${embedded:-missing} but the schema submodule records $gitlink"
    flake="$(sed -n 's|.*"github:shinzui/shikigami-schema/\([0-9a-f]\{40\}\)".*|\1|p' flake.nix)"
    [ "$flake" = "$gitlink" ] || fail "flake.nix pins shikigami-schema-src at ${flake:-nothing} but the schema submodule records $gitlink"
    locked="$(python3 -c 'import json; print(json.load(open("flake.lock"))["nodes"]["shikigami-schema-src"]["locked"]["rev"])' 2>/dev/null || true)"
    [ "$locked" = "$gitlink" ] || fail "flake.lock locks shikigami-schema-src at ${locked:-nothing} but the schema submodule records $gitlink; run: nix flake lock"
    [ -e schema/Agent.dhall ] || fail "schema/ is empty: run git submodule update --init"
    checkedOut="$(git -C schema rev-parse HEAD)"
    [ "$checkedOut" = "$gitlink" ] || fail "schema/ has $checkedOut checked out but HEAD records $gitlink: run git submodule update, or commit the bump"
    [ -z "$(git -C schema status --porcelain)" ] || fail "schema/ has uncommitted changes: commit and push them to shikigami-schema first"
    git -C schema fetch --quiet origin main || fail "cannot fetch shikigami-schema's main to check that $gitlink is published"
    git -C schema merge-base --is-ancestor "$gitlink" origin/main || fail "$gitlink is not on shikigami-schema's published main: push it first"
    echo "schema-pin-check: shikigami-schema $gitlink (gitlink, embeddedCommit, flake input and lock agree; published on main)"

# Link every built stock Shikigami executable into build/cli-bin, so the
# shikigami front door finds the plane binaries it executes when that
# directory is on PATH. Skips an executable that is not built.
cli-bin:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p build/cli-bin
    for name in shikigami shikigami-admin shikigami-client shikigami-migrate shikigami-local shikigami-agent-launch shikigami-server shikigami-worker shikigami-scheduler shikigami-workspace-supervisor shikigami-workspace-collector shikigami-examples kikan-shikigami; do
      binary="$(cabal list-bin -v0 "exe:$name" 2>/dev/null || true)"
      if [ -n "$binary" ] && [ -x "$binary" ]; then
        ln -sfn "$binary" "build/cli-bin/$name"
      else
        rm -f "build/cli-bin/$name"
        echo "cli-bin: $name is not built; skipped" >&2
      fi
    done

# Check every registered public surface against its pinned baseline
# (docs/architecture/api-baseline.md). Run `just schema-pin-check` beside it
# before merging. Build the checked executables, then link them, first:
# cabal build api-baseline shikigami shikigami-admin shikigami-local shikigami-machine-admin shikigami-machine shikigami-core kikan-shikigami-binding danwa-pack && just cli-bin
# The shikigami front door reaches shikigami-admin through build/cli-bin.
api-baseline *args:
    PATH="{{justfile_directory()}}/build/cli-bin:$PATH" cabal run -v0 api-baseline -- check api-baseline/surfaces.dhall {{args}}

# Re-pin one surface after a deliberate, reviewed change.
api-baseline-pin surface:
    PATH="{{justfile_directory()}}/build/cli-bin:$PATH" cabal run -v0 api-baseline -- pin api-baseline/surfaces.dhall {{surface}}

# The kernel fitness check (docs/adr/0129): every top-level shikigami-core
# namespace is classified in tools/style/module-ownership.json, the leaving
# groups are frozen, and packages under packs/ depend only on the SDK.
kernel-fitness:
    cabal test shikigami-core-test --test-options='-p "kernel boundary"'

# Heni is installed separately; run this recipe inside the development shell.
mutation-tests heni output:
    cabal build shikigami-core-test
    cabal exec -- {{quote(absolute_path(heni))}} run tests/mutation/heni.json --tag pilot --output {{quote(output)}}

# Check nominal value scopes and opaque construction with the selected compiler.
domain-value-types:
    cabal build shikigami-core shikigami-agent:lib:shikigami-agent shikigami-workers:lib:shikigami-workers flow-pack-practice-review:lib:bodies flow-pack-initiative:lib:bodies flow-pack-watchdog machine-pack machine-pack:daemon
    python3 tests/types/revision-domains.py
    python3 tests/types/opaque-values.py
    python3 tests/types/initiative-values.py
    python3 tests/types/watchdog-values.py
    python3 tests/types/machine-values.py
    python3 tests/types/workspace-scope.py
    python3 tests/types/resume-policy.py

# Frozen 0.22 consumer evidence and the explicitly bounded macOS profile.
keiro-upgrade-audit:
    python3 tools/qualification/keiro_022_audit.py
    python3 -m unittest discover -s tools/qualification -p 'test_*.py' -v

# Compare the served types with the standalone contract and exercise a migrated host.
operations-contract:
    bash tests/operations/check.sh

# Disposable qualification from installed roles. No host service credentials.
operations-qualify mode="smoke":
    bash tests/operations/qualify.sh {{quote(mode)}}

# Package the independent native driver and browser assets without secrets.
operations-kit out:
    bash tests/operations/bundle.sh {{quote(out)}} "${OPERATIONS_CANDIDATE:-HEAD}"
