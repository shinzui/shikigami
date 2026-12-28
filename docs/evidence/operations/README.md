# Operations v1 qualification

The stock gateway, load and recovery runs use the same macOS arm64
runtime. The [operating guide](../../operations/shikigami-ui.md)
records versions, prerequisites, capacity and exclusions. The driver
reports each result independently. Its productionQualified field
remains false because no individual run authorizes deployment.

| Evidence | What the driver verified |
| --- | --- |
| [Gateway smoke](smoke.json) | Same transcript from the recipe and from a kit outside the checkout. Five Hurl families ran 26 requests. A private browser profile completed cookie, Origin, batch and socket checks. |
| [Load samples](load.json) | Three rounds of four arms against the same seed. All deadlines and ratios were fixed before measurement. |
| [Recovery](recovery.json) | Upgrade from the pre-operations binary, matching prior rollback, populated restore, loss of the server during a claim and replay of a timer wake. |
| [Linux probe](linux.json) | Native arm64 version and PostgreSQL migration checks in a disposable Apple guest. |

## How to reproduce

From the repository development shell run the following on a clean tree
containing the recorded harness. The immutable Git revision selects all
roles together.

```bash
export OPERATIONS_CANDIDATE=d360c9c6cec94721d957fb43cb83623477df6c7f
just operations-contract
just operations-qualify smoke
just operations-qualify load
just operations-qualify recovery
SHIKIGAMI_BUILD_REV="$OPERATIONS_CANDIDATE" bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-runtime operations
```

## Reading the results

The gateway denied absent sessions, foreign origins, forged subject and
deployment headers, upstream credentials presented as sessions, and native
probe access. A direct non-loopback Host returned 421. An expired grant
returned 401 and a missing verifier returned 503. An old tree preview
returned 409 after a new child arrived. A blocked audit write returned
503 with neither decision nor receipt committed. Recovery checked
readiness failure during deliberate schema drift while liveness stayed
healthy. Stock worker rejection of an unregistered local report was the
expected parent verdict. CLI delivery of the separate local job succeeded.

Each enabled arm's shutdown object contains process-local counters.
Received bytes are the frames consumed by the two clients, including
the extra expiry observation in round three. Blocks count PostgreSQL
buffer hits and physical reads during the timed window. The observer
samples database connections and server RSS every half second for five
seconds. A slow client stops consuming after its first complete
replacements. Kernel buffering can absorb data. This trial establishes
no drop rate for a saturated network. Lower-level socket tests cover
overflow and resync. CLI, worker, database and browser fixtures used
disposable identities. Raw owner state and credential files are excluded.
