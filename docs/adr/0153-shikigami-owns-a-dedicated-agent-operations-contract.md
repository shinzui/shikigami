# 0153. Shikigami owns a dedicated agent operations contract

Date: 2026-12-27

Status: Accepted under [MasterPlan 30](../masterplans/30-expose-agent-operations-for-shikigami-ui-from-observation-through-production-supervision.md).

## Context

The future `shikigami-ui` needs to discover work, explain delays and safely act on individual
requests. An application-independent runtime console understands queues and workflows. It
cannot establish an agent's authority, the meaning of a held charge or the right to decide a
review. The shared inspection tokens in [ADR 71](0071-first-release-inspection-is-an-isolated-administrative-runtime.md) identify an access level shared by multiple
operators. A browser cannot be trusted to derive an actor or a grant.

## Decision

Publish a separate, opt-in, server-only operations API at `/v1/shikigami/ops` on the isolated
inspection listener. Use the version as the first segment for HTTP and WebSocket paths.
Publish no suffix-versioned alias. Give the dedicated client versioned HTTP contracts, a read-only live
protocol and executable examples. Keep the public agent API, native runtime tools and
[one-run watch](0152-live-run-graphs-share-only-authorized-observations.md) independently usable.
The generic runtime UI has no role in hosting or consuming these application features.

Route the exact operations prefix to its own verifier before the generic inspection credential
check. Only the trusted gateway holds upstream operator credentials. Resolve one verified
operator, deployment and current grants per request. Revalidate subscriptions and close them
on lost authority. A native inspection token, public caller, browser header, graph reference
or parent relationship alone supplies no operator grant. Scope every lookup, page, count,
cached frame and receipt. Separate discovery, evidence, spending, review and control rights.

Follow `mori://shinzui/haskell-jitsurei/docs/api-overview` for all operations HTTP
families. Derive OpenAPI 3.1 from the served NamedRoutes and MultiVerb responses.
Use problem details except for documented protocol responses including the Relay
pagination 400. Growing collections use Relay. Entity lookups ship with bounded
batch reads. Describe single-target operator exemptions explicitly. Keep the
read-only WebSocket upgrade and its message schemas separate.

Owners supply facts and accept commands. Apply [ADR 149](0149-operator-reads-follow-owner-evidence-and-visibility.md) to current observations and [ADR 123](0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) to
decisions before effects. Preserve original public caller restrictions. Any additional administrative
display requires explicit scoped policy. Keep historical evidence separate from current waits.
Use bounded authoritative reads to recover from dropped frames. Resource observations
must leave admission locks available to workers. Keep the HTTP compatibility check
independent of the public agent schema and the native graph examples.

A visible page can omit affected work. Require the command owner to verify the full
affected scope and its generations at commitment, including any transfer identity.
One confirmed preview yields at most one operation. Retain an attributed receipt across
disconnects and check the actual owner outcome before claiming success. For bound
reviews, remote decisions, local resolution and timeout share a single winning transition.
Use the original resolver only for proven legacy waits. A missing or unreadable binding
for a new wait must fail closed.
A stopped resource root can still have outstanding effects under [ADR 82](0082-root-control-decisions-and-execution-termination-have-distinct-types.md).

Use separate live registries for each verified grant snapshot. Reuse the
bounded transport and inspection admission budget from
[ADR 152](0152-live-run-graphs-share-only-authorized-observations.md). Substitute
the opaque navigation reference for the root and remove inaccessible dependencies
before projection or comparison. A child alias never becomes a navigation handle.
Revalidate at refresh, before delivery and during idle periods. Revoking a binding
must retire queued work even if the view has stopped changing.

Resolve navigation through the first admission and the journaled ingestion job.
Require matching agent, principal, run key and workflow identity. A repository
or objective restriction needs an exact admitted binding. Refuse an unverified
generation transition. Expired host-local handles require rediscovery.

For a local root stop, publish the original operation reference, receipt
and audit row in the resource transaction. Preserve the active cap. The
receipt outlives the preview and binds the submitted request digest to the
actor and deployment. For an external owner, a lost dispatch claim moves
recovery to receipt lookup. Only a matching owner result can settle it.
Neither a timeout nor an observed change of state proves that operation ran.

Bind a stop to a separate, expiring write grant for exactly one deployment,
subject, policy revision and root. Serialize revocation with the resource
transaction and never reactivate a retired revision. Check authority for
every member again under the root lock. A missing reservation, admission,
journal binding or workflow generation guard prevents confirmation.
The file verifier alone cannot serialize revocation with a database commit.
An offline administrator publishes the complete replacement grant set
before activating the matching private file. Advance a durable deployment
revision even for an empty policy. Revoke all older grants in the same
transaction. An interrupted rotation can withhold writes until the new
credentials reach the host. Never install authority from an HTTP request.
A separate pool admits two control requests at a time. Root review uses
one guard over the entire set of 1–100 workflow instances. Keep command
submission off by default and until the matching writers and collector
are deployed. A root stop controls local admission. Any separate agent
action still requires its recorded kernel decision.

Before an agent spawns a child, register the child identity against
the exact parent incarnation and generation. A cancellation must match
the whole registered set against verified spawns and admissions. Publish
one barrier per reviewed parent with its immutable cancellation request
and operation receipt. Acquire the same workflow guard on both paths.
A registration alone cannot authorize dispatch. Require fresh authority
for every recovery call that can initiate a write, and preserve the exact
owner marker and parent delivery before advancing to the next target.

A completed execution driver can be a sibling of an output approval.
Require its terminal journal and delivered result, matching execution,
empty descendant set and complete accounting. The driver may have
continued as new. Bind its actual generation and incarnation to the
same cancellation barrier. Keep its previous completion separate from
an operator cancellation. Lock the original approval binding before
checking for a competing decision.

For a worker, require the active child or a retained assignment result
for the exact run and epoch with no other assignment active. An earlier
result remains visible during follow-up work but grants no access to
the new assignment. The server reacquires the accepted admission,
directory and coordination authority through the same path as the CLI.
An idle close uses the command key. A handoff uses the original transfer,
revision and epoch. Reconciliation reads the retained close or ownership
receipt and never repeats fencing. Expose a generic unavailable reason
where more detail could reveal a protected relationship.

Keep the version of an approval binding in the immutable ingest object.
Retain the original digest and both workflow incarnations at admission.
A posted notification may precede the timer and suspension. Only the exact
parked decision is eligible. The CLI, timer and operator command all
reserve a winner inside the guarded wake. Require the primary clock to
be before the earlier permission or timer deadline for human decisions
and past or at expiry for timeout. A transaction veto discards both
receipt and wake. Preserve only a positively identified legacy ingest
or an independent inline wait on the original signaling path.

Publish decision authority with the same revision boundary as root grants.
Require review, run, command and receipt access as well as an unexpired
decision grant. Bind one answer per preview. Only offer decisions when
the server can describe their consequences without private arguments.
A decision authorizes no downstream action by itself.

A notification may include a relative detail path derived from the
canonical request commitment. Use a separate namespace for navigation.
A link can resolve only through a stored public reference and a live
authorized review. Keep CLI resolution tokens outside the operator API.

Check the loopback Host before authentication and upgrades on the
dedicated prefix. It branches outside the native router and must
apply the same guard. The gateway forwards a loopback Host, checks
the browser Origin and replaces credentials on both transports.

Close the isolated listener before reporting final slot counts. Release
every attached view even if joining another sampler is interrupted.
Keep diagnostic labels finite and count missing receipt-age samples.
Use the inspection budget for that observation. Suppress credentials,
query strings, identifiers and submitted reasons from transport
instrumentation.

## Owner evidence

The [Keiro 0.29 cohort](../dependency-cohort.md) supports these checks via
`mori://shinzui/keiro/packages/keiro`. A fleet snapshot proves a read at
one generation. Root confirmation also checks the instance UUID because
a recreated workflow can reuse generation zero. The application still
owns membership and permission checks while the workflow locks are held.

Reviewed cancellation covers one target and can replay its original
receipt. A call without an existing receipt can initiate cancellation,
so a lost dispatch claim alone never authorizes that call. For a bound
approval the application can reserve the winner in the wake transaction.
Confirm the committed receipt by operation and wait before attributing
the decision. An event id can identify the same wake for two contenders.

## Alternatives rejected

Adding application logic to a generic console would couple the release and permission models
of unrelated services. Giving a browser a shared inspection secret would prevent individual
revocation and attribution. Reconstructing truth from a stream would leave gaps across restarts.

## Consequences

The server must demonstrate a standalone consumer against the packaged contract and gateway.
The browser project can build and release separately. Pack-specific observations remain optional
through typed registrations under [ADR 143](0143-keep-the-v1-flow-pack-constructor-stable.md). Deployments can enable observation with every write
disabled. Approval, cancellation and handoff recovery remain unavailable wherever the owner cannot enforce
the reviewed target, current authority and durable outcome.

The [stock qualification](../evidence/operations/README.md) exercises
separate principals, the gateway, worker interruption, overload,
migration and receipt recovery. It authorizes no managed change.
The supported load and installed providers are properties of the
qualified deployment profile. Advertise only operations that the
current owner and verified scope can actually perform. Rehearse
additional providers and higher limits before granting them.
