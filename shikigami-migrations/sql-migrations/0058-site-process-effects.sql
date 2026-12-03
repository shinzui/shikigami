-- Migration: site-process-effects
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

-- A process a pack site runs for a worker (MasterPlan 21, plan 122) is
-- reserved as a workspace effect of its own kind before its command row
-- exists. The site resolves the approved rule into its own command, so the
-- central row records the dispatch and how the process ended, not a
-- supervised process record. Every pending-effect check already covers
-- every kind.
ALTER TABLE shikigami.workspace_effects
  DROP CONSTRAINT IF EXISTS workspace_effects_kind_check;

ALTER TABLE shikigami.workspace_effects
  ADD CONSTRAINT workspace_effects_kind_check
    CHECK (kind IN ('file', 'git', 'site-process'));
