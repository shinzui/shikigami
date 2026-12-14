# 0143. Keep the v1 flow pack constructor stable

Date: 2026-12-14

Status: accepted. Amends [ADR 131](0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md) and [ADR 133](0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).

## Context

Adding a strict field to a Haskell record breaks every construction site that
omits it. The SDK export check classified each new field as an addition.
The example pack at `api-baseline-v1` actually failed with GHC-95909 after
[workspace sites](0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md)
and [directory sources](0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md)
were added. Updating the example along with the library masked the break.

## Decision

Keep the fourteen fields of `FlowPack` at their original v1 shape. It supplies
no extra service registrations. A pack opting in uses `FlowPackWithServices`,
which shares all fourteen fields and adds a list of typed `PackService` values.
Introduce a service by adding a case to that list's element type. Keep the
registrations in declaration order. Common record updates must preserve them.
The kernel projects each kind through total `.workspaceSites` and
`.directorySources` reads. No runtime discovery or implicit grants are involved.

Compile a frozen v1 consumer inside the API checker and exercise its defaults on
every flow SDK check. Keep the normal export comparison as a separate check.

## Alternatives

Making fields lazy leaves missing fields undefined. Updating only the pins
would preserve the source break. A pattern that rebuilds the v1 record with
empty registrations on every update could silently drop active services.

## Consequences

This restores source compatibility for v1 construction. Haskell cannot give
one constructor three different sets of required fields. Code written to the
intermediate versions must migrate. Remove empty registration fields. Move
nonempty lists into the service constructor as shown in the
[guide](../user/flows.md#the-pack-value). The intermediate `workspaceSites`
record label has left the export list. Dot reads still work.

Consumers that pattern match a pack from a distribution must handle both
constructors. Only match `services` on `FlowPackWithServices`. GHC warns about
that constructor-specific field under `-Wpartial-fields`. Use the two total
projections to inspect arbitrary packs. This change affects composition only.
No durable workflow steps, codecs or journal identities change.
