-- Migration: repository-evidence-admissions
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

CREATE TABLE IF NOT EXISTS shikigami.repository_evidence_runs (
  run_id text PRIMARY KEY,
  binding_digest text NOT NULL,
  pin jsonb,
  admission_refusal text,
  CHECK ((pin IS NULL) <> (admission_refusal IS NULL))
);
