# 0142. A directory snapshot admits work only within its freshness bound, and a live source is a binding

Date: 2026-12-05

Status: accepted. Amends [ADR-0024](0024-a-configured-principal-directory-fails-closed-to-its-last-valid-snapshot.md).


## Context

[ADR-0024](0024-a-configured-principal-directory-fails-closed-to-its-last-valid-snapshot.md)
made every process serve its last valid directory snapshot until a newer complete
snapshot replaces it, with no limit on its age. With a file source that was a
reasonable default, because the operator owns the file. With a live source it is
not: if Meibo becomes unreachable after an agent is paused there, the pause never
arrives, and a process keeps admitting the paused agent for as long as the outage
lasts. The Labs pilot of Meibo,
`mori://tan/tan-ng-labs/plans/27-deploy-meibo-as-the-labs-directory`, requires that
neither a cached pre-pause view beyond its freshness bound nor an unknown agent may
admit a new action.

No live source existed. `MeiboClientSource` was only a reserved attribution label
([ADR-0028](0028-a-router-catalog-is-a-bounded-snapshot-of-declared-authority.md)).
[ADR-0131](0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
places every Kikan service connection in `kikan-shikigami-binding` and says a pack
that needs a new kind of service connection adds a `FlowPack` field with its first
executed consumer. Meibo is the Kikan principal directory (C14), and MasterPlan 22
lists "the Meibo directory source" among the binding's pieces.


## Decision

**A configured directory snapshot admits new work only while it is younger than the
directory's freshness bound. A live source is a registration a composed pack
contributes; the kernel keeps the refresh loop, validation, atomic publication and
the bound.**

`directory.max_snapshot_age_seconds` sets the bound. Age is measured from when the
source began reading the snapshot, so a slow fetch never makes old data look new.
A snapshot older than the bound makes `consultLifecycle`, and every admission built
on it, return `DirectoryUnavailable` with the age, the bound and the last refresh
failure. `readDirectorySnapshot` reports it unavailable, so a router catalog
excludes its candidates too. The snapshot is retained, not discarded: the next
complete refresh admits again, and an operator can still inspect it. The bound must
exceed `directory.refresh_interval_seconds`, or the directory refuses to start.

File mode keeps ADR-0024's unbounded behavior unless the operator sets a bound. A
registered mode always has one; it defaults to 60 seconds, twelve refresh attempts
at the default five-second cadence.

`directory.mode` accepts `disabled`, `file`, or the lowercase name of a source a
composed pack registers. `FlowPack.directorySources` carries
`DirectorySourceRegistration {mode, kind, build}`. `startDirectoryWith` builds the
selected source from the composed packs' settings and starts it as it starts the
file source. A process composed without that source refuses to start rather than
falling back to another mode. The worker, scheduler, stream and event consumers,
server, workspace supervisor, workspace maintenance, one-off agent run and the admin
commands that start the directory receive their packs' sources.

The Kikan binding registers `meibo`
(`Kikan.Shikigami.Binding.Directory`). Each refresh lists every principal through
`GET /v1/principals?first=100&cursor=…`, follows the Relay connection to its last
page, and keeps principals of kind `agent`. It decodes only `principal_id`, `kind`,
`handle`, `lifecycle`, `source_position` and `datastore_id`, and depends on no Meibo
package. A failed or malformed page, a next page without a cursor, a repeated
cursor, more than one datastore, or an agent with an unknown lifecycle fails the
whole candidate, so the kernel publishes nothing from a partial listing. The token
is a Shōmei `client_credentials` grant for `meibo:read` with HTTP Basic client
authentication. It is cached until 30 seconds before its expiry and renewed once
when Meibo answers 401. The client credential is read from an owner-only file of
`key: value` lines at each token request, so rotation needs no restart. The
snapshot carries an operator revision label, `<datastore_id>@<newest
source_position>`, which advances when any listed principal changes; it is not part
of the semantic snapshot version.

`shikigami directory check` loads the configured directory through the same path a
role uses and prints the snapshot and one admission decision. With `--watch` it
prints each change of snapshot, revision or decision.


## Alternatives rejected

**Keep serving the last snapshot without a bound.** A Meibo outage would silently
disable the kill switch for every pause made during it, which is the failure
ADR-0024 itself rejects for an empty or torn source.

**Make a stale snapshot a readiness failure.** As ADR-0024 and
[ADR-0020](0020-readiness-covers-only-what-restarting-can-fix.md) argue, restarting
a worker does not repair Meibo, and a restarted worker cannot start without a
snapshot. Refusing admission is the narrower and sufficient response.

**Put the Meibo client in the kernel.** It would be the first Kikan service
connection back in `shikigami-core` after plan 135 moved them all out, contradicting
ADR-0131, and the stock executables would carry a Kikan dependency they never use.

**Depend on Meibo's `meibo-client` package.** It is unreleased and untagged, plan 54
owns selecting it, and it would bring Meibo's whole wire model for four fields. The
narrow projection matches the file source and plan 54's interface decision.

**List only `kind=agent` from Meibo.** It would shorten the listing, but the
revision label would then miss changes to other principals, and the source would
depend on a server-side filter where a client-side one is exact and cheap at
pilot scale.

**Consume Meibo's change events.** The snapshot contract only needs complete
periodic reads. Event consumption needs ordering guarantees that Meibo's broker
does not provide yet (`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-71`)
and a recovery path; it remains future work.


## Consequences

A Meibo outage longer than the bound stops new work for every configured agent,
paused or not. Admission cannot tell an outage from a pause it has not seen, and the
directory fails closed. Operators size the bound against how long they accept a
missed pause, not against Meibo's availability, and watch
`directory.refresh_failed` warnings.

A pause in Meibo takes effect at the next successful refresh, at most one refresh
interval plus one fetch later. Work already admitted is not recalled; boundaries
that recheck lifecycle before an effect apply the new state, as before.

Paging over a live directory is not a consistent snapshot. A principal renamed
between two pages can appear twice, which fails that refresh on a duplicate id, or
not at all, which makes it unknown and refused until the next refresh. Both fail
closed.

The stock executables cannot select `meibo`, and the machine relay is composed
without the Kikan binding, so it cannot either. A deployment that wants Meibo runs
the Kikan distribution.


## References

* [ADR-0024](0024-a-configured-principal-directory-fails-closed-to-its-last-valid-snapshot.md)
  — the last-valid-snapshot policy this record bounds.
* [ADR-0131](0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
  — why the source lives in the Kikan binding.
* [docs/plans/23-agent-lifecycle-control-with-meibo-principals.md](../plans/23-agent-lifecycle-control-with-meibo-principals.md)
  — the directory port and lifecycle boundaries.
* [docs/plans/135-move-the-kikan-service-bindings-out-of-shikigami-core-and-compose-a-kikan-distribution.md](../plans/135-move-the-kikan-service-bindings-out-of-shikigami-core-and-compose-a-kikan-distribution.md)
  — the binding and the deferral of a Meibo source.
* `mori://tan/tan-ng-labs/plans/27-deploy-meibo-as-the-labs-directory` — the pilot
  that requires the bound, Milestone 5.
* `mori://shinzui/meibo/docs/initial-spec` — the principal and lifecycle contract.
