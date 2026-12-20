# Read committed repository evidence from a Flow

The distribution's [repository-review example](../../packs/flow-pack-examples/agents/repository-review.dhall)
reads `reviews/first.md`, `reviews/second.md` and `reviews/third.md`. It returns content
references. A native schedule needs no file data in its run payload.

Provision an active directory principal and place the example's Dhall declaration in
the distribution's agent directory. Adjust its principal identifier to the one your
directory issued. Workers need Git on their trusted executable search path. Point the
worker to an operator-maintained bare repository or checkout with its own Git object
database. Keep the pinned objects reachable until their active runs finish, including
when publishing non-fast-forward updates to the configured ref.

Set `repository_evidence` in the worker configuration. This example authorizes three
files of at most six bytes apiece and fifteen raw bytes in total.

```yaml
repository_evidence:
  repositories:
    - identity: mori://example/review
      source: /srv/shikigami/review.git
  policies:
    review:
      repository: mori://example/review
      ref: refs/heads/main
      allow: [reviews/]
      deny: [reviews/raw/]
      limits:
        files: 3
        fileBytes: 6
        totalBytes: 15
  grants:
    - agent: repository-review
      principal: agent_repository_review
      policy: review
```

You can supply the same object as JSON in `SHIKIGAMI_REPOSITORY_EVIDENCE`. For a fixed
revision, replace `ref` with `commit` and a full lowercase SHA-1 commit ID. Exact rules
name a single path. A trailing slash matches descendants on a path-component boundary.
A deny rule takes precedence. Limits are inclusive and bounded to 128 successful reads,
64 KiB per file and 4 MiB of raw bytes per run. A zero-byte file counts as a successful
read. A run retains up to 128 distinct site outcomes.

Authorize `shikigami.repository-evidence` for the verified principal through the
worker's configured authority. The action record identifies the exact revision, derived
from the immutable evidence policy digest with `:` rendered as `-`. Grant provider
connection and the two distinct invocation names `resolve` and `read`. An initial
denied action can show the exact target for provisioning.

```bash
shikigami admin record list --run "$run_id" --refusals --json
curl --fail --silent --show-error \
  -H "Authorization: Bearer $token" \
  "$base_url/agents/repository-review/runs/$run_id" | jq .repositoryEvidence
```

The status includes the pin, counters and per-site outcomes. A successful site's
`reference` has a repository coordinate, canonical path and digest. Use the referenced
commit and path against the trusted local source to verify its bytes.

```bash
set -o pipefail
git --no-replace-objects -C "$evidence_source" cat-file blob "$evidence_commit:$evidence_path" |
  shasum -a 256
```

Deploy the additive migrations before evidence-enabled workers. A changed policy or a
removed grant takes effect when the worker loads the new configuration. A pending read
against a changed policy returns `repository-evidence-policy-denied`. If an admitted
object is lost, a fresh read returns `pinned-source-unavailable`. A committed read can
replay even in that case. A budget refusal ends the run before it delivers outputs.
