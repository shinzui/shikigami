-- Migration: workspace-validation-evidence
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

-- Reservations serialize on the workspace control row. The sequence orders
-- file, Git and process reservations across both tables. Existing entries
-- predate evidence admission and cannot supply positive evidence.
CREATE SEQUENCE IF NOT EXISTS shikigami.workspace_registration_order AS bigint;
ALTER TABLE shikigami.workspace_effects ADD COLUMN IF NOT EXISTS registration_order bigint;
ALTER TABLE shikigami.workspace_processes ADD COLUMN IF NOT EXISTS registration_order bigint;
ALTER TABLE shikigami.workspace_effects ALTER COLUMN registration_order
  SET DEFAULT nextval('shikigami.workspace_registration_order'::regclass);
ALTER TABLE shikigami.workspace_processes ALTER COLUMN registration_order
  SET DEFAULT nextval('shikigami.workspace_registration_order'::regclass);
CREATE INDEX IF NOT EXISTS workspace_effect_order
  ON shikigami.workspace_effects(resource, registration_order DESC);
CREATE INDEX IF NOT EXISTS workspace_process_order
  ON shikigami.workspace_processes(resource, registration_order DESC);
