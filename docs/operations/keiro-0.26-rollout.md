# Upgrade a Shikigami database from Keiro 0.22 to 0.26

Use PostgreSQL 18 and the matching Shikigami server, worker, scheduler and
migration binaries from the same build. The dependency cohort and qualification
are recorded in [the dependency matrix](../dependency-cohort.md) and
[Plan 140](../plans/140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md).

1. Stop application writers through their supervisors. Save the old binary and
   configuration set, capture migration status and take a restorable PostgreSQL
   backup. Rehearse on a restored copy before the cutover.
2. Point `DATABASE_URL` at the database. Run this sequence with the candidate
   migration executable.

   ```bash
   shikigami-migrate plan
   shikigami-migrate up
   shikigami-migrate status
   shikigami-migrate verify-schema
   shikigami-migrate up
   ```

   A complete Keiro 0.22 framework ledger gains Kiroku `0017` and Keiro
   `0033`. Review other pending entries by component against the source
   release. Every prior ID and checksum must match. The final `up`
   applies zero migrations. Application read-model reconciliation is part
   of `up`.
3. Start the matching application roles and verify readiness. Watch a retained
   scheduler timer or workflow progress, then verify its effects and check
   the before-and-after aggregate display through the
   [administrative inspection listener](inspection.md).

Keiro `0033` adds nullable creation trace context to timers and an advisory
workflow trace hint. Existing timers carry empty context and remain claimable.
Before reopening traffic, resolve any migration or schema refusal against the
preserved ledger and backup. To restore the old release, stop the candidate
roles and restore the matching old database backup, binaries and configuration
together. Account for any work accepted after reopening traffic before
restoring a backup.
