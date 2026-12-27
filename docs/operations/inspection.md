# Administrative inspection

Inspection is optional and belongs to the answering process. Set the secret Settei
`inspection` object (environment binding `SHIKIGAMI_INSPECTION`) for each role that
needs a listener. Omission disables it. The one-off agent has no inspection host.
The seven-package boundary is preserved through the optional
`shikigami-core:inspection` component; the ordinary core and agent do not acquire
HTTP hosting dependencies.

Use a different loopback port per colocated role, for example:

| Process | Suggested port | Native mounts |
| --- | ---: | --- |
| Server | 9092 | `/keiro`, `/kiroku`, `/pgmq`, `/shikigami` |
| Job worker | 9093 | `/keiro`, `/kiroku`, `/pgmq`, `/shibuya` |
| Trigger stream | 9094 | `/keiro`, `/kiroku`, `/pgmq`, `/shibuya` |
| Event stream | 9095 | `/keiro`, `/kiroku`, `/pgmq`, `/shibuya` |
| Scheduler | 9096 | `/keiro`, `/kiroku`, `/pgmq` |
| Workspace daemon | 9097 | `/keiro`, `/kiroku`, `/pgmq` |

The default address is `127.0.0.1:9092`; port zero selects a temporary port and the
structured `inspection.listening` event reports it. Allocate secrets through the
deployment's secret source. A minimal profile is:

```json
{"host":"127.0.0.1","port":9092,"readToken":"replace-with-a-random-secret-of-at-least-32-characters","allowedOrigins":["https://ops.example"]}
```

Tokens must be 32–4096 printable non-space ASCII characters. The secret object has
no `Show`/JSON encoder and Settei diagnostics redact it. Unknown settings, invalid
origins and nonpositive/inconsistent budgets fail configuration. A write token
must differ from the read token. Mutations additionally require
`"mutationsEnabled":true`. Shibuya pause/resume stays disabled even in that profile.

All actual requests and WebSocket upgrades require exactly one
`Authorization: Bearer …` header. OPTIONS only performs native preflight. CORS
does not grant caller authority. Configure the actual HTTPS page Origin even
behind a TLS proxy: native Keiro normalization and Kiroku/Shibuya serialized
Origin rules remain in force. Browser WebSocket APIs cannot set this header; a
browser deployment needs an authenticated operational proxy that supplies it for
upgrades. Do not place tokens in query strings, pages, logs or subprotocol names.

For a trusted operator shell with `INSPECTION_READ_TOKEN` populated from its secret
source, a read looks like:

```bash
curl --fail-with-body -H "Authorization: Bearer ${INSPECTION_READ_TOKEN}" \
  http://127.0.0.1:9092/keiro/aggregate/types
```

The metadata grant covers safe aggregate displays and bounded workflow headers,
timers, projection/shard status, backlog counts and companion metrics, health,
subscriptions and checkpoints. Aggregate display encoders omit protected digests,
tool arguments, histories and model payloads. Kiroku capabilities explicitly
disable browse, dead-letter bodies and event tails; the host refuses raw workflow
journals and PGMQ message browsing. A valid read token is not authority to disclose
those payloads. Trusted local `shikigami ops` remains the full native console with
its own database access, preview and application policy. Its explicit
`--database-url` participates in Settei precedence without an environment adapter.

Preview a native mutation with an empty POST body and the write credential. Save
the exact target, preview, operator/incident identity, database target and binary
revision. Confirm with `Content-Type: application/json` and the exact body
`{"confirm":"execute"}`. Invalid, duplicate or foreign Origin and non-JSON
confirmation are refused. The host audits invocation UUID, bounded path, method
and HTTP status; the native typed result determines the operation outcome. A
deadline can expire after commit: retain the target/operation identity and
reconcile before deciding whether to retry. An HTTP status alone is not proof of
rollback or mutation success.

`pgmq dlq read` is a mutation that leases visible entries for 30 seconds. Its
preview does not lease. Use native peek/lookup for authorized nonleasing
observation. Preserve live-only target policies: lifecycle events cannot recreate
protected payloads, and administrative confirmation cannot invent a replay
adapter. Catalog operations use the single validated application catalog. No
process-manager, foreground timer-fire or resource-aware workflow-resume hook is
mounted without a corresponding application authority. Permanent deletion still
requires the governed erasure decision; HTTP hard-delete is refused because this
host has no such application hook. A write credential is not that decision.

Keep inbox deduplication and projection redelivery evidence for the longest
reachable retry/replay window. Inbox GC does not promise permanent deduplication
after deletion; `mark-failed` is an operator decision, not a retry control. Outbox
requeue repairs stranded publishers only after their destination is repaired.
Sent-row GC must retain the required audit horizon and leaves rejected rows
alone; rejected, dead and sink receipt evidence has its own retention owner.
Never clear a backlog by indiscriminate timer dead-lettering, lease release or
evidence deletion. A live worker's lease/shards must not be stolen for inspection.

Default host limits are four active reads, 5-second reads, 30-second mutations,
5-second delivery, 2-second statements, 1 MiB encoded HTTP responses and 16 KiB
requests. Inspection uses a dedicated four-connection pool with 2-second connect,
10-second finite acquisition and 250-ms lock timeouts. The shorter application
deadline also covers acquisition, schema verification, reads and encoding.
Companion HTTP reads have a separate four-slot admission budget. Checkpoint
inventory is unpaginated; its polls are serialized and bounded by the same time
and byte limits. Database diagnostics in dependency health are sanitized.

The configurable socket defaults are 16 connections per surface, 16 retained
views/selections, 16 queued frames, 256 KiB Keiro/Kiroku/PGMQ frames, 512 KiB retained queue bytes and
one-second refresh. Keiro shares its HTTP/feed read budget and uses the smaller
read/delivery deadline for native feed sends. Kiroku metrics additionally enforce
the host's incoming message, encoded outgoing frame and send limits through the
public stream adapter. Shibuya retains its independent sampler/writer and native
byte/send policy. A popped frame and transient encoding can be additional to a
retained queue budget. The pool separates connection capacity; it does not isolate
database CPU, I/O, locks or a blackholed network. Keep process supervision enabled
and size cadence from the executed workload evidence.

Retain each protocol's recovery rules:

- `/keiro/ws` supplies shared workflow, timer and projection first pages. Empty
  handles own no polling driver or wake cursor. Overflow invalidates delta state;
  obtain a fresh subscription snapshot. A retiring view keeps its slot until its
  cleanup joins. Reconnect starts from a fresh first page, not a durable event cursor.
- `/kiroku/ws/metrics` sends process-local complete snapshots.
  `unsubscribe_metrics` stops sampling for that connection; `subscribe_metrics`
  requests a new snapshot. Durable checkpoint inventory is separate from the live
  subscriber registry. An empty registry does not describe another process.
- `/pgmq/ws` uses authoritative polling in this host (`push_available:false`).
  Recover overflow/reconnect through a fresh generation snapshot; partitioned
  queues supply no insert notifications. No LISTEN listener is configured.
- `/shibuya/ws` inspects the worker's actual Master. Apply snapshots as
  replacements, retain terminal stopped/failed outcomes separately and discard
  dependent deltas at `queue_overflow` until its replacement snapshot. Optional
  latency/in-flight/partition detail is unavailable under basic metrics. A paused
  processor remains distinct from stopped or failed; progress uses the role's
  workload timeout (job timeout plus 30 seconds, stream stale threshold 60 seconds).

Keep mount prefixes and opaque cursors unchanged, including filters and ordering.
Handle additive fields and unknown frame kinds. Parse signed-int64 IDs/positions
losslessly before a JavaScript `Number` can round them; converting a rounded value
to `BigInt` cannot recover it. Metrics resynchronization does not define durable
event-tail recovery. No event-tail client is selected here.

The host brackets accepted clients, feed drivers and companion runtimes before
their inspection pool and writer store. On return/cancellation, accepted sockets
close and join, native feed/PGMQ/shutdown work joins, then pools release. Goodbye
delivery is best effort. Unexpected listener failure propagates to the owning
role. The worker inspection lifetime ends before its one native consumer owner
stops and joins admitted deliveries.

Executed listener, real TCP backpressure, overflow, cancellation and ownership
cases are recorded in [the inspection evidence](../evidence/keiro-0.22/native-inspection-runtime.md).

## Watch one agent run on the server

Only the server's enabled inspection listener mounts these read-only paths.
Use the administrative read credential. At an authenticated gateway forward
the original Origin and the upgrade headers, replace client Authorization
with the gateway's single bearer header and preserve the exact encoded path.
Route these paths to the server. Both refuse query strings, request bodies,
duplicate Origins and Origins outside the configured policy.

```bash
curl --fail-with-body -H "Authorization: Bearer ${INSPECTION_READ_TOKEN}" \
  "http://127.0.0.1:9092/shikigami/runs/${RUN_ID}/graph"
```

Encode the run id as one path segment. Natural keys and UUIDs follow the
workflow id rules. A successful GET has `version` 1 and a `graph` without
stream coordinates. Missing admission returns 404, unretained history 410,
invalid history or schema drift 409, oversized results 413, unavailable
evidence or busy inspection 503 and read timeout 504. Retry transient errors
with backoff. A poll never supplies a base for a live update.

Upgrade `GET /shikigami/ws` and send JSON text messages. Each subscription
id is local to the connection and contains 1–64 ASCII letters, digits,
hyphens, underscores or periods. For example, send the first line to start,
the second to check liveness and the last to stop.

```jsonl
{"version":1,"type":"subscribe","id":"a","run":"run"}
{"version":1,"type":"ping"}
{"version":1,"type":"unsubscribe","id":"a"}
```

Wait for `unsubscribed` before reusing an id. A `pong` acknowledges a ping.
Unknown versions, extra fields (including scope) and duplicate active ids
are errors. See the [listener examples](../../api-baseline/corpus/inspection-graphs.json)
for the normalized poll, snapshot, update, resync and error bodies.

A `snapshot` replaces everything for that id. Apply an `update` only when its
`stream` matches, `base` equals your sequence and `sequence` is exactly one
higher. Apply all removals and upserts with the new metadata in one step.
Edges point from waiter to dependency. The graph contains at most a run, an
execution and an approval. Summary waits and deadlines belong to existing
nodes. Only the requested run is named. Child aliases have meaning within
one view. The graph grants no authority to inspect or decide a review.

Discard invalid state on a gap, stream mismatch, disconnect or unknown
version. Reconnect and subscribe for a fresh snapshot. After `stale` the
subscription retries automatically and resumes with a snapshot. A `resync`
ends that subscription and requires a new subscribe. A `frame_too_large`
error leaves the separately bounded GET available. Partial coverage never
proves that a missing child completed. Only `succeeded`, `failed` or
`cancelled` ends the subscription with a confirmed verdict. Other subscriptions
on that connection continue. Intermediate changes can be missed.

The graph and Keiro share `maxConnections` and `maxConcurrentReads`. HTTP
holds admission through delivery. An upgrade and each shared refresh hold
read admission only during computation. Each refresh rechecks the schema.
`maxViews` caps both distinct graph producers per host and subscriptions per
connection. Keiro's native views have a separate cap. Identical subscriptions
share one serialized sample at `refreshMillis` cadence, including fallback
after missed notifications. A new viewer waits for the next sample.
`maxRequestBytes` limits inbound messages before assembly. `maxFrameBytes`
covers the complete outgoing envelope. `maxQueuedFrames` and `maxQueuedBytes`
charge controls, queued data and the in-flight send across the whole socket.
Overflow removes obsolete frames and signals resync or closes the socket.
`deliveryDeadlineSeconds` bounds each send. Store shutdown waits for readers
and connections to release their resources.

## Connect Keiro UI

The server, scheduler and workers load the topology from the installed
Shikigami role assets when inspection is enabled. Keep the asset from the
same build as the binary at `share/shikigami/shikigami.topology.json`.
The Nix launcher supplies its data directory. Missing,
invalid or mismatched topology bytes cause enabled inspection startup to fail.
In the source checkout, `just keiro-topology-check` checks freshness and
`just keiro-scaffold` regenerates the asset from the authoritative workspace.

Set `SHIKIGAMI_INSPECTION` independently on the server and each job worker
with distinct loopback ports and read tokens. Set `allowedOrigins` to the
exact external console Origin, including its scheme and port. Start the server
and each worker with their normal configuration. The `inspection.listening`
event reports the bound port for that process.

The [development catalog](keiro-ui/console-config.json) selects Shikigami and
registers two example job workers. The [Caddy configuration](keiro-ui/Caddyfile)
serves a Keiro UI bundle built for `/console/`. For a local rehearsal, set
`SHIKIGAMI_CONSOLE_ASSETS` to the bundle directory and
`SHIKIGAMI_CONSOLE_CONFIG_DIR` to the directory containing `console-config.json`.
Set `SHIKIGAMI_CONSOLE_USER` and `SHIKIGAMI_CONSOLE_PASSWORD_HASH` for local
operator authentication. Give Caddy a private `XDG_DATA_HOME` and
`XDG_CONFIG_HOME` for the rehearsal. After setting the upstream variables
below, start the loopback gateway from the repository root.

```bash
caddy run --adapter caddyfile --config docs/operations/keiro-ui/Caddyfile
```

| Browser route under `/inspection/dev/shikigami` | Upstream process and path | Gateway's read credential |
| --- | --- | --- |
| `/keiro/*` | `SHIKIGAMI_SERVER_INSPECTION`, `/keiro/*` | `SHIKIGAMI_SERVER_READ_TOKEN` |
| `/kiroku/*` | same server, `/kiroku/*` | same server token |
| `/pgmq/*` | same server, `/pgmq/*` | same server token |
| `/workers/job-worker-0/shibuya/*` | `SHIKIGAMI_WORKER_0_INSPECTION`, `/shibuya/*` | `SHIKIGAMI_WORKER_0_READ_TOKEN` |
| `/workers/job-worker-1/shibuya/*` | `SHIKIGAMI_WORKER_1_INSPECTION`, `/shibuya/*` | `SHIKIGAMI_WORKER_1_READ_TOKEN` |

Set upstream addresses as `host:port`. Resolve read tokens from the gateway's
secret source. The gateway replaces the browser Authorization header after
authenticating the operator, including WebSocket handshakes. It preserves
Origin and the query string. The exact catalog and inspection paths take
precedence over the application shell. Leave unconfigured inspection paths at
404.

Open `/console/topology/map?target=shikigami-dev`. Follow an aggregate
declaration to its live instances and check the redacted folded state. The
lower-camel-case topology categories and the legacy capitalized names select
the same stored streams. Compare the topology digest with the source asset.
Open **Queues** for queue metadata and **Processors** for the selected
worker's native rows. Switch to each worker and verify that its HTTP reads and
`/shibuya/ws` reach its own process. The other WebSocket routes are
`/keiro/ws`, `/kiroku/ws/metrics`, `/pgmq/ws` and `/shikigami/ws` on the server prefix.
Generic console controls for raw snapshots, workflow journals, raw Kiroku
events and PGMQ message bodies receive 403 under the read grant.

For a managed deployment, merge the catalog entry and route blocks into a new
configuration generation owned by
`mori://tan/tan-app-infrastructure/packages/tan-keiro-ui`. Use the
environment's target ID and paths and bind the server and each worker to their
actual private endpoints. Replace the local authentication block with the
deployment's operator authentication and use HTTPS at the browser boundary.
Validate the new generation using the owning console's schema and keep its
previous generation for rollback. Record the target and process-local worker
checks after deployment.
