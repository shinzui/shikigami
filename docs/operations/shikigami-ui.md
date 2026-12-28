# Shikigami operations v1 operator guide

Use this guide with the v1 HTTP and socket contracts in the kit. The server
owns observation and supervision. There is no browser application in this
release. Do not enable a managed deployment from these test results alone.

## Trial and prerequisites

From a clean checkout initialize the schema submodule, enter the development
shell and run `just operations-qualify smoke`. Use `load` and `recovery`
for the longer trials. For a recorded binary revision set
`OPERATIONS_CANDIDATE` to its full Git commit. Keep the same runtime
sources, schema and frozen client. The driver records its own harness
revision separately. The development switch bypasses binary matching
and disqualifies a run.

To assemble the independent consumer run `just operations-kit /tmp/ops-kit`
with a new directory. Copy the kit to a matching host with the runtime
closure installed. Set RUNTIME_BIN to the absolute bin directory of
that exact Nix runtime. In the kit run `bash rehearse.sh smoke`.
Recovery also requires PRIOR_BIN for b9f2e8f0d93eaa283a6ec86ddb6b9d4459181045.
Use an unprivileged account with private temporary storage, PostgreSQL 18
client and server tools, Bash, cp, ps, Hurl and a Chrome executable.
Set CHROME to the absolute path of Chrome for Testing headless shell to
pin the browser. The runner prefers this executable on PATH, then a
local Playwright arm64 macOS installation, then desktop Chrome. The
desktop build intermittently stalled before login on this test host.
Keep the driver on the build platform with its linked libraries available.
The runner uses temporary local sockets, a new database cluster with TCP
disabled, a fresh browser profile, loopback ports, generated credentials
and a stub provider. It removes all runtime material on exit. No checkout,
existing database, coding-agent login, cloud key or UI build is needed
to run the assembled kit.

## Authority and exposure

The isolated listener requires SHIKIGAMI_INSPECTION. Omit that setting to
remove the listener. Omit operations to retain only native inspection.
Set operations.reads to enable discovery and read-only batch POSTs.
Keep operations.mutations false until all hosts and the database have
matching policy. Native mutationsEnabled and writeToken are independent.
See the v1 README for precise grant publication and request examples.
Use a private file readable only by the operator service. Stage higher
revisions and fresh tokens. Publish exact assignments with
`shikigami admin publish-root-grants` before atomic policy replacement.
Close admission during rollout. Confirm all replicas have switched and
invalidate old gateway sessions and queued frames. Never reuse revisions.

| Principal or provider | Allowed when explicitly granted | Exclusions |
| --- | --- | --- |
| Scoped viewer | Discovery, fleet, run detail, safe evidence and live replacements within scope | Review contents, commands and other subjects' receipts |
| Review reader | Pending review metadata and authorized parent | No decision token or private ask |
| Approver | Review read, decision, submit and own receipts | A stale or legacy wait cannot be decided remotely |
| Controller | Own receipts, stop on an assigned root, reviewed cancellation with every affected run granted | No inherited control over siblings or successors |
| Auditor | Retained redacted attribution | No command authority |
| Stock server, worker and scheduler | Only the server exposes operations. Worker and scheduler execute ordinary jobs | No worker replacement without the workspace owner. Stock delivery rejects local.report |
| Optional machine, site or watchdog integration | Only the evidence and operations advertised for the current subject | No optional pack or remote workspace control qualified by the stock trial |

Route only /v1/shikigami/ops/ to the loopback listener. Terminate TLS at
a trusted gateway. Require a verified browser session and secure HttpOnly
SameSite cookie. Validate Host and an exact Origin for unsafe requests
and every upgrade. Reject null origins, ambiguous paths, duplicate
credentials, supplied identity headers and cross-deployment requests.
Strip cookies, caller authorization and forwarding headers. Set a loopback
Host, preserve the verified allowlisted Origin and add exactly one operator
bearer from the gateway's private binding. Permit only the necessary methods,
body types and idempotency header. Never follow redirects or cache responses.
Recheck the session before delivery and on buffered upgrades. The kit's
one-time loopback test login is unsuitable for deployment.

## Observe and recover

Read capabilities on every target change and check deployment and major
before retaining any references. On a missing frame, changed stream, stale
view or resync, clear the affected projection and fetch a snapshot. Poll
during socket failure. Restart invalid cursors from the first page. A
partial result cannot establish absence. On 409 inspect fresh state and
request a new preview. After a lost reply load the caller's command
history. Never submit a second effect to repair a missing response.
Do not turn unknown usage into zero or treat an approval as proof of
successful output delivery.

Probe public and role /health/live and /health/ready separately. Use the
native inspection read credential for /keiro/health and /keiro/ready.
A live server can fail readiness on schema drift. Stop admission, check
migration status, verify and verify-schema before reopening. Keep these
paths off the gateway. A 421 indicates an invalid upstream Host, 401 or
403 warrants checking session, origin and grant freshness, and a 404
may conceal a forbidden resource. Respect 429 and use bounded backoff
for unavailable reads. Close writes if audit, verifier or owner evidence
is unavailable. Do not log bearer, body, captures, raw URLs, query,
private reasons or browser storage.

## Recorded stock profile

Use server, worker, scheduler, migrator and CLI v0.1.0.0 from
`d360c9c6cec94721d957fb43cb83623477df6c7f`, Keiro 0.29 and
PostgreSQL 18.6. Use the recorded harness at
`7cd46d3237dc68b7a23583816516ce460b945390` or its documentation-only
successors. Chrome for Testing 161.0.8219.4 ran the browser probe.
Only the arm64 macOS stock configuration on the Apple M5 Ultra was
tested end to end. The arm64 Apple Linux guest ran the binary version
and database migration checks. Neither a multi-replica production
topology nor an optional machine or workspace provider was load tested.

Each row below compares the same cloned seed, four warmup workflows
and 24 timed public workflows, four at a time. The predeclared floors
were 90% throughput and a p95 ceiling of 120% of the disabled arm.

| Round | Disabled runs/s | Capacity runs/s | Throughput retained | Disabled p95 ms | Capacity p95 ms | p95 ratio |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 3.830 | 3.867 | 101.0% | 1034 | 1041 | 100.7% |
| 2 | 3.888 | 3.815 | 98.1% | 1031 | 1034 | 100.3% |
| 3 | 3.817 | 3.896 | 102.1% | 1136 | 1030 | 90.7% |

The largest measured workload was two operators with four simultaneous
subscriptions across two sockets on one server. Every overload trial
refused 12 excess reads immediately and four blocked reads at the
deadline. All 288 timed workflows finished. Six durable confirmations
took 10.5 ms at p50 and 13.1 ms at p95 and p99. With six samples both
upper percentiles are the maximum. The highest sampled server RSS was
322,624 KiB and database occupancy reached 20 connections including the
sampler. These are sampled values, unsuitable as hard memory or pool
ceilings. The busiest observed socket queue held 7,390 bytes. The
workload did not saturate the 256 KiB frame ceiling. Do not size larger
frames, wider fleet scans or additional replicas by extrapolation.

## Limits and alerts

The single-replica trial configures four inspection reads, two command
slots, two operations sockets with two subscriptions each, 500 ms refresh,
one second read deadline, 800 ms SQL timeout, four queued frames per
socket, 256 KiB per frame and 512 KiB per socket. Allow the database
capacity of every replica plus public, worker, scheduler, migration and
maintenance pools. Socket counters are local. Do not multiply measured
throughput by replica count. Inspect operations.metrics every five seconds
and at shutdown. Alert on sustained overload, repeated stale observations,
drops, resyncs, rising denial rates or refresh time approaching the
deadline. Investigate any AuditUnavailable, CommandUnavailable,
ReceiptProbeFailures or rising UnresolvedSeconds immediately. A missed
probe retains the last age. After shutdown require Connections, Views,
Reads, Commands, Queued and QueuedBytes all zero.

## Upgrade and rollback

Rehearse on isolated copies. Drain ingress, stop admission, close sockets
and join all workers, schedulers and collectors. Finish or cancel running
or suspended ids containing a colon or number sign with the old binaries
first. Save a consistent custom pg_dump, exact role closures, migration
heads, configuration, private approval inbox and grant state separately
under restricted backup access. Compare counts and immutable owner rows.
Restore into an empty database using pg_restore with exit-on-error.
Run status, up, verify, verify-schema and up again, through Keiro 0037
and Shikigami 0067. Use matching binaries only. Resolve proven old waits
through their original resolver. Never synthesize new suspension evidence.

Keep admission closed after restore. Compare receipt attribution and
audit, original root revision, markers, decision event identities and
pending charges. Reconcile every effect accepted since the backup with
its owner before cutover. Retain audit and idempotency coordinates
independently of preview eviction. Rotate credentials and retire stale
sessions. Check readiness and representative replay first. Roll back by
restoring the prior data, inbox, settings and matching binaries together
to a separate target. Never run old writers against an upgraded schema.
Protect retained evidence under the site's audit policy and dispose of
scratch databases, grant files and browser profiles after verification.
