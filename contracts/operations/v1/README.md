# Shikigami operations v1

This preview describes the server and loopback contract for the operations client. A gateway
terminates browser sessions. It must remove caller-supplied identity and authorization
headers and cookies before attaching exactly one operator bearer upstream. Keep
upstream credentials on the server. Browser upgrades require an explicitly configured
Origin. Writes default to disabled. The socket always exposes reads only.

## Discover and observe

Start with `GET /v1/shikigami/ops/capabilities`. Check the deployment and major
before using the response. Ignore additional response fields. Reject missing required
fields, unsupported versions and an unexpected deployment. Drop local state on a
change of target. [Capabilities](capabilities.json) shows an operator whose graph
provider is unavailable. Enabled operations are the intersection of the deployed
providers and that operator's current grants.

With `agents.list`, page through `GET /v1/shikigami/ops/agents`. For
`agents.read`, use `GET /v1/shikigami/ops/agents/{agent}` or the read-only
`POST /v1/shikigami/ops/agents/batch` with 1–100 `ids`. Each batch uses one
directory snapshot. Use the opaque `catalog_` handle from discovery and
rediscover after restart. [Agent detail](agent.json) separates declaration
enablement, trigger and behavior from directory lifecycle. An unavailable
directory prevents admission. Disabled directory integration permits
compatibility identities and reports an unverified lifecycle.
`admissionAvailable` describes the declaration and identity checks. It
confers no operator permission to launch work.

Use `GET /v1/shikigami/ops/runs?first=20` with `runs.list` to discover runs.
Each edge contains a node and an exclusive cursor. Supply `first` and `after`
to continue forward or `last` and `before` to go backwards. Use 1–100 rows.
Pagination failures return JSON RelayPageError with status 400. On
`invalid_cursor`, start over. A cursor is bound to this host, deployment,
subject, policy revision and ordered selection. The host retains up to 32
selections for two minutes, evicting the oldest on overflow. A restart
invalidates all of them.

Read `X-Observed-At` and `X-Coverage` before interpreting an
[empty page](empty-runs.json). Coverage of `admissions-and-own-receipts`
includes admitted runs and the operator's own pending HTTP receipts. Set
the operator subject to the verified HTTP caller identifier to see those
receipts. Other triggers have no guaranteed pre-admission visibility.
For `partial`, refresh the first page to continue scanning. Each scan reads
up to 20 first admissions and 20 pending receipts, retaining at most 256
visible rows per window. Up to 16 scopes retain scan progress for two
minutes. A partial window cannot establish a total or absence.

Follow `recentRuns` from [agent detail](agent.json) when present.
The run list and `GET /v1/shikigami/ops/overview` support exact `agent`
(name), `objective`, `trigger` (operator, delegation, schedule, event or
stream), `lifecycle` (accepted, running, succeeded, failed or cancelled)
and `activity` (executing or waiting). Supply UTC timestamps for inclusive
`from` and exclusive `until` against admission or pending acceptance.
A missing binding cannot match an exact filter. Invalid selections return
a 422 problem. Start a new page sequence when a filter changes.

The [overview](overview.json) requires `runs.list` and `overview.read`.
Totals cover the authorized selection independently of page length. Count
running work as active, including waiting work. Terminal includes failed,
cancelled and successful runs. Pending receipts and unclassified rows
are separate. Treat all counts as provisional under `partial` coverage.
When `agents.list` is available, visible and available agent counts apply
only the agent filter to the directory. Otherwise both fields are null.

With `runs.read`, use `GET /v1/shikigami/ops/runs/{run}` for
[detail](run.json). `POST /v1/shikigami/ops/runs/batch` takes a JSON
object with an `ids` array of 1–100 run references before deduplication.
This retry-safe read works with mutations disabled. The result partitions
distinct inputs into `runs` and `missing` in unspecified order. Invisible
references count as missing. A pending receipt loses its link on admission.
Refresh the list to obtain the admitted identity. Only a verified retained
workflow can expose graph navigation and command targets.

When `graphAvailable` is true, call `GET /v1/shikigami/ops/runs/{run}/graph`.
A reference is opaque, carries no permission, and currently lives
for 15 minutes or until host restart. The host holds at most 4096 references.
Refresh discovery if the link is lost. The server verifies the first admission,
journaled identity and workflow generation on each lookup. It refuses an unproven
successor. Child aliases only identify nodes within that view.

With `relations.read` and `runs.read`, use
`GET /v1/shikigami/ops/runs/{run}/relations` for the current relationships.
Use 1–99 rows. Keep the selected run as `root` even on an empty page.
The server rechecks membership on every continuation. Restart pagination
if the selection changes. A `partial` result cannot establish absence.
A restricted scope always has partial coverage. Expand one level at a
time by following a child reference. Preserve the root and merge pages by
their connection cursors within the selected view. A child requires its own verified admission and scope.
Follow `run` on a delegation to open the child. A worker session or handoff
links back to the owning run. Refresh its detail and check `commands` before
previewing a control. Never expand that link as a child or infer authority
from it. The `source` and `destination`
aliases are local to this selection. A null `blocking` means that waiting
is unconfirmed. A recorded operation can coexist with foreground work.
Graph waits require `graph.read` and the corresponding review or evidence
grant. Operation metadata, current assignments, worker state, pending
checkpoints, handoffs, processes and execution sites require `evidence.read`.
A `resource` row additionally needs `usage.read`. It confirms admission of
the operation and gives no amount. An `execution-site` row confirms that
at least one verified attempt reached the enrolled machine command store.
An absent site row leaves the location unknown.

With `runs.read` and `evidence.read`, use
`GET /v1/shikigami/ops/runs/{run}/timeline` and
`GET /v1/shikigami/ops/runs/{run}/evidence`. Both return connections of
[activity events](activity.json) with 1–100 rows per page. The timeline
groups actions in descending record sequence, then execution observations
in owner order. Approval metadata additionally requires `reviews.read`.
A null `at` means the owner did not retain an event time. An update time
describes the observed state. Do not infer causality from timestamps or
sum overlapping durations. Treat `eventId` as an opaque identity within
the run and replace its state on refresh.

Resume with an exclusive cursor. Appends do not change a frozen page.
If a retained row disappears or changes, reopen the head. After restart
rediscover the run and merge by event identity. A `gap` or partial coverage
means some history is unavailable. Each selection samples at most 256
actions, 32 operations, 100 attempts and 100 summary candidates. The
evidence view includes the attestation and up to 256 call headers in
stable key order. A missing source is distinct from a negative verdict.
Call inputs, tool results, local paths and private identifiers are excluded.

Open `/v1/shikigami/ops/ws` on the same gateway. Send the first message in the
[example sequence](socket.json). An ack reserves the local subscription id.
Wait for a snapshot before rendering. Apply an update only when the stream matches,
the base equals the current sequence, and the next sequence is exactly one greater.
Remove edges and nodes before upserting nodes and edges. Replace the view on a new
snapshot. On a gap, stale notice, resync, error or disconnect, invalidate the view
and resubscribe for a fresh snapshot. Unsubscribe when the panel closes. The
[socket schema](socket.schema.json) defines messages independently of HTTP.

For `relations`, subscribe with exactly one `run` reference in `filters`.
Use the [relations sequence](socket.json) to replace the first page.
Fetch subsequent pages over HTTP and discard them on a new replacement.

For `fleet` or `overview`, send a subscription with the view name and
a `filters` object. Use the same string values as the HTTP query or an
empty object. Each `replacement` carries the full first 20 rows or the
overview with its coverage and observation time. Replace the entire panel.
A row leaving a page does not establish termination. On resync, restart
the subscription or fetch the corresponding HTTP view. Each distinct
authorized selection polls at the inspection refresh interval. Viewers
with identical grants, subject, view and filters share those reads.

Each socket uses one writer and shares the inspection connection and read budgets.
Pending and in-flight frames count toward the same byte and frame caps. The server
checks authority before sampling and sending and polls idle sessions every 250 ms.
The verifier has a 500 ms socket deadline. Expiry shortens the idle interval.
Lost authority ends the connection and discards pending work. The loopback test
requires disconnect within two seconds, including a writer held before delivery.

## Follow resource use

With `runs.read` and `usage.read`, request `GET /runs/{run}/usage` or
subscribe to `usage` with a single `run` filter. A run reports its own
assignment. Parentage and conversation links grant no access to other
assignments. Keep the subscription open after completion to receive late
settlements. A fresh snapshot supersedes everything received before reconnect.

Use `GET /resources` or a `resources` subscription with empty filters for
a fleet snapshot. The reader examines at most 20 recent admissions and 20
pages of 100 calls in total. Restricted, truncated and uncertain inventories
are partial. A null measurement means no observation. Compare `observed`
with `eligible` before interpreting a known subtotal. Each currency, unit,
basis and revision has a separate charge group. Follow the Relay connection
at `GET /resources/groups` for provider and selected model subtotals.
Supply an optional `run` selector to match the single assignment. Refresh
the first page when the inventory changes.

Unrestricted `capacity.read` adds shared execution concurrency and waiting
tickets to the fleet view. Unrestricted `roots.read` allows a verified
origin run to link to `GET /roots/{root}/resources`. Both permissions
supplement the run and usage grants. The six effective limits distinguish
denied, finite and explicitly unbounded capacity. The warning threshold is
80 percent of a finite positive limit, measured against settled plus reserved
units. Known usage across allocations and uncertain holds overlap those
amounts. Never add them again. Null held amounts mean that the bounded
attempt inspection could not establish their distribution.

## Triage attention

Use `attention.read` with `runs.read` for `GET /attention` or subscribe
to `attention` with empty filters. The first page is ordered by severity,
then episode. Follow the Relay cursor for additional findings and source
coverage. A replacement supersedes the first page. Discard subsequent pages
when the selection changes. Disappearance from a page never proves resolution.

The feed examines at most 20 recent admissions. A restricted or incomplete
selection reports partial coverage. Execution evidence needs `evidence.read`,
review rows need `reviews.read`, command outcomes need `receipts.read`, and
shared budget findings need both usage and unrestricted root access.
A permission deadline within five minutes is a wait observation. Only a
registered review source can report a pending review. No intervention is
available from an advisory observation alone.

A deployment-wide viewer receives the watchdog coverage row even when
the pack is unavailable. A configured source reports its latest attempt,
last completed sweep and up to 100 open episodes. The due time includes the
same 60-second grace as the operator command. Each optional provider has
a 250 ms read budget. Treat stale sources as unknown and refresh the view.

## Stop new work on a root

Use an explicitly allowed Origin on both POSTs. When capabilities include
`commands.submit`, look for `stop-root` in the admitted run's `commands`.
Send `{"kind":"stop-root","target":"root_…"}` with the supplied reference
to `POST /v1/shikigami/ops/commands/preview`. The owner verifies the entire
root and its enrolled delegations, including work beyond the displayed page.
Only ordinary generation-zero roots with 1–100 proven members are eligible.
An unavailable review discloses no affected count. No command follows from
the presence of a link alone.

Display the [preview](preview.json), including its scope, revision, affected
count, irreversible consequence and deadline. Keep its operation reference
for recovery. Only after explicit confirmation, send
`{"preview":"preview_…","confirm":true,"reason":"incident response"}`
to `POST /v1/shikigami/ops/commands` with exactly one `Idempotency-Key`
of 1–128 characters. Supply 1–512 characters of nonblank reason. Never
put credentials in either field. Do not persist the key or preview in
browser storage. The preview lasts at most 60 seconds. On conflict (409)
refresh the receipt and review before attempting any new effect.

The [final receipt](receipt.json) confirms the admission stop. It cannot
establish that already accepted work has settled. A timeout or an interrupted
response leaves the outcome unknown. Look up the reserved operation first.
An identical retry with its original key can perform the first execution
if the preview remains authorized and unspent. Never automatically retry
a write. A new login can use receipt history without audit authority.
The unrestricted attention feed includes up to 20 recent personal command
outcomes under current receipt permission.

## Recover a retained receipt

With deployment-wide `receipts.read`, use `GET /v1/shikigami/ops/commands`
to rediscover your own retained stop-root operations. Look up a
[receipt](receipt.json) by its opaque `operation_` reference at
`GET /v1/shikigami/ops/commands/{id}`. A missing receipt cannot establish
that a submission failed. Use the read-only, retry-safe
`POST /v1/shikigami/ops/commands/batch` with 1–100 `ids` to fetch distinct
references in one request. Other subjects' operations count as missing.
These reads never submit, retry or confirm work. A final stop closes new
admissions and permits accepted work to settle.

Deployment-wide `audit.read` separately enables `GET /v1/shikigami/ops/audit`
for retained stop-root [decisions](audit.json) across subjects. A denial
can have a null operation. Neither grant enables submission. Redacted
records cannot establish narrower resource membership, so the host
withholds both histories under resource restrictions.

Both lists accept the Relay parameters and inclusive `from` and exclusive
`until` UTC recording times. They use the same 32-selection, two-minute
limits as run discovery. Each selection holds at most 1,024 identities.
On 413 narrow the time interval. The `retained` coverage header describes
only records available in the store. If retention removes a selected row,
discard that cursor and refresh. Audit orders by newest decision and
receipts by descending recording time with a stable reference tie-break.

## Wire conventions

[OpenAPI](openapi.json) describes the HTTP routes. Times are UTC. Graph coverage
is Complete or Partial for a usable view. A missing dependency or deadline in a
partial view cannot establish completion. Money and unbounded exact quantities
use decimal strings. Treat future pagination cursors as opaque exclusive boundaries
bound to the deployment, subject, grant revision, filters and selection.

Errors use [problem details](unauthorized.json) and a server-generated
`X-Request-Id`. Missing and invisible resources both return `not_found` (404).
Resolve `unauthorized` (401) by authenticating again. Do not retry under a stronger
credential. Check the request for `invalid_request` (400), `forbidden` (403)
and `too_large` (413). Refresh after `conflict` (409). Back off on `busy` (429)
and `unavailable` (503). Report `internal_error` (500) with the request id.
Framework method and negotiation errors can have empty 405, 406 or 415 bodies.

## Check the contract

From the repository root in the development shell, run the following command.
It compares the generated document byte for byte, validates examples, and starts
a migrated test host with temporary credentials for the independent client and Hurl.

```bash
just operations-contract
```

Use `bash tests/operations/run.sh "$FIXTURE_URL" "$SECRETS_FILE"` to rerun the
read-only Hurl cases. Supply an absolute path to a private Hurl secrets file
containing disposable variables `operator`, `reviewer`, `receipts` and `auditor`.
Grant `reviewer` both `reviews.read` and `runs.read` with a pending output
approval. Withhold review access from `operator` and command submission
from both viewers. Keep Hurl concurrency below the read budget so the
contract check can run independently of overload qualification. Give
`receipts` only unrestricted `receipts.read` with a retained stop-root
receipt. Give `auditor` unrestricted `audit.read` with at least one
retained decision. Seed at least one visible run for `operator` and grant `agents.list`, `agents.read`, `overview.read`, `runs.list` and `runs.read` for that agent. Never commit the file.

## Server configuration

Only the server role mounts this prefix. Put an optional `operations` object
inside the secret inspection setting. Use an absolute `grantsFile` path and
a private file owned by the administrator. With no block or with reads off,
there is no usable operations route. Keep mutations off. Separate native
inspection credentials still control the existing administrative protocols.

```json
{
  "operations": {
    "deployment": "test",
    "reads": true,
    "mutations": false,
    "origins": ["https://ops.example"],
    "grantsFile": "/run/secrets/shikigami-operators.json"
  }
}
```

The grants file is a JSON object containing the same `deployment`, a positive
integer `revision`, and an `operators` array. Each entry requires a unique
`subject`, a unique opaque `token` of 32 to 4096 printable non-space ASCII
characters excluding commas, UTC `expires`, an array of `operations`, and a
`restrictions` object. Generate independent random credentials and never reuse
a credential across subjects, deployments or grant versions. Keep `agent`,
`repository`, `objective` and `run` explicit in every restrictions object.
Use an exact string for a required match and JSON null for unrestricted.
The host rejects unknown fields, malformed snapshots, duplicate credentials
and native-token overlap. The maximum file size is 1 MiB with 1024 operators.

Grant `graph.read` for the scoped run root. The graph also requires
`evidence.read` for an execution dependency and `reviews.read` for a review
dependency. An invisible dependency cuts off its entire path. A review grant
does not enable a decision. Use capabilities to check which other operations are enabled.

Replace the whole file atomically, increasing its revision on every change.
The verifier reopens it for each check. A missing or invalid source fails
closed. Rotate every active token when publishing a new revision. Each process
remembers up to 8192 unexpired retired tokens and refuses a rotation that would
exceed this limit or reactivate one of them. The revision high-water mark and
retired token set are process-local, so keep the latest file
across restart and never roll it back during an application rollback.

## Publish root grants in a disposable qualification environment

Complete the [writer and collector rollout](../../../docs/operations/keiro-0.29-rollout.md)
and application migration 0064 first. Keep production writes disabled
pending the operating trials. Use a single trusted administrative publisher.
Stage the next complete private policy with fresh credentials and a higher
revision. A supervisor needs unrestricted `commands.submit`, `runs.read`
and `receipts.read`. Grant `runs.list` separately for discovery. Stage a
separate private JSON manifest with matching deployment and revision.

```json
{
  "deployment": "test",
  "revision": 8,
  "roots": [
    {"subject": "supervisor", "root": "<owner root id>", "expires": "2027-01-01T00:00:00Z"}
  ]
}
```

Use exact owner ids from the deployment, never browser aliases. Include
at most 1024 assignments, each expiring no later than its credential.
Run the following against that deployment's primary.

```sh
shikigami admin publish-root-grants --policy next-policy.json --grants next-roots.json
```

This commits the new revision, revokes every preceding root grant and
installs the new set atomically. Only after success, atomically replace
`grantsFile` with that exact staged policy on every host. An empty
`roots` array retires all writes. Never rotate an enabled write policy by
replacing the file first. A failed activation leaves previous credentials
without write authority. After an uncertain administrative reply inspect
`shikigami.operator_policy_revisions` and the exact committed assignments
on the primary. Use a fresh higher revision to correct any mismatch.

Enable `operations.mutations` explicitly with reads and an Origin allowlist
only for the trial. Two dedicated connections serve control, with the
configured mutation deadline and database timeouts. Close writes first
on rollback and keep reads available for receipt recovery. Preview cleanup
must preserve committed receipts, key bindings and the independent audit
history. No automatic deletion runs here.

## Pending approvals

A caller needs both `reviews.read` and `runs.read` for the requesting run.
Use `GET /approvals?first=20` and continue exclusively with `after`, or use
`last` and `before` to walk backwards. The maximum page size is 100.
Rows sort by the earlier of the permission and timer deadlines, then by
opaque review reference. Restart on a rejected cursor. Membership changes
invalidate a selection. The server fails closed above 1,000 outstanding
owner bindings. Direct lookup remains independent of this scan.

Follow the returned `id` with `GET /approvals/{review}`. For up to 100
identifiers use `POST /approvals/batch` with an `ids` array. Hidden,
expired and settled waits have the same missing response. A WebSocket
subscription to `approvals` takes empty filters and replaces the first
20 items. An `approval` attention episode uses the same review reference
only for callers who can also read attention. Refresh detail before making
a decision. An ask can arrive before the owner has parked. A missing item
does not prove a particular decision or that a downstream action ran.

The owner retains the original request, wait token and permission evidence
privately. Display only the supplied operation, target, agent, consequence
and deadline. An item with `canDecide` false is read-only.

## Confirming a review

With mutations enabled, an unrestricted supervisor needs `runs.read`,
`receipts.read`, `commands.submit`, `reviews.read` and `reviews.decide`.
The offline policy publication installs decision authority for these
subjects with the same expiry. Publishing an empty or newer replacement
revokes earlier grants before the gateway switches credentials. An old
file cannot authorize another decision.

If `canDecide` is true, pass the opaque review reference as `target` and
`approve-review` or `reject-review` as `kind` to `POST /commands/preview`.
The preview expires at the earliest of the review deadline, grant expiry
and 60 seconds. Confirm with the ordinary command protocol. A successful
receipt records the decision. The protected action can still fail or be
refused. Poll the run for that outcome.

Keep the same idempotency key, preview and reason on a retry. A lost
reply can also be recovered from the operation reference or the caller's
command history. Never put a wake token, tool arguments or a proposed
answer in these requests. The server selects the configured answer. A
competing local decision, timeout or supervisor can win first.

## Following notifications

The operator link on a new Danwa or Kizashi ask is a relative detail path.
Use it on the authenticated gateway. An ask may arrive before the wait is
armed. Refresh the inbox to check whether it is still actionable. A retried
notification repeats the link. The link grants no authority. Keep the
private CLI token out of browser traffic, logs and telemetry.

## Cancelling a run or controlling a worker

Apply migrations through 0067. The staged grant document accepts an
optional `runs` array alongside `roots`. Each entry contains `subject`,
`command`, `run` and `expires`. The publisher takes a trusted workflow
identifier. The client submits only the opaque reference returned by a
run detail. Install exact grants for each affected run, including a
supervisor that could receive a child result. The caller needs unrestricted
`runs.read`, `commands.submit` and `receipts.read`.

Run details list preview candidates in `commands`. Check `disabled` for
controls that cannot be offered. An unavailable action may lack a provider,
permission or a suitable owner state. Pause, resume and retry are unsupported.
Never infer a hidden child from refusal or turn a refused request into a
different command. Use the same preview and confirmation protocol as root
stop. Each action has a different effect.

* `cancel-run` targets the verified workflow tree, parent first. It leaves
  the resource root open. A partial tree, an unverified child or an
  independently active execution prevents confirmation. Review the
  affected count before confirming. A completed execution may already
  have delivered its result.
* `cancel-worker` closes an idle session with no active or queued assignment.
  It cannot interrupt an active job.
* `resume-handoff` asks the owner to continue the specific retained transfer.
  This may fence a workspace and publish the successor. A changed revision,
  owner epoch or transfer requires a fresh review.

Use the original operation for receipt lookup. For cancellation each
entry of `targets` identifies a position in the reviewed order. A
`cancelled` entry has a matching owner marker. `already-terminal` records
prior completion without attributing it to the operator. Parent delivery
may have been withheld. `downstream` remains `unconfirmed` because an
external effect may still settle. For other commands the array is empty.

A read never dispatches work. An authorized resubmission with identical
inputs may issue the next outstanding cancellation or recover a marker
after a lost reply. An expired worker claim can only check retained owner
evidence. Treat unresolved outcomes as uncertain. Do not submit a new
blanket command to fill missing receipts.
