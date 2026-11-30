-- Migration: repository-evidence-reads
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

ALTER TABLE shikigami.repository_evidence_runs
  ADD COLUMN IF NOT EXISTS files integer NOT NULL DEFAULT 0 CHECK (files BETWEEN 0 AND 128),
  ADD COLUMN IF NOT EXISTS bytes integer NOT NULL DEFAULT 0 CHECK (bytes BETWEEN 0 AND 4194304),
  ADD COLUMN IF NOT EXISTS sites integer NOT NULL DEFAULT 0 CHECK (sites BETWEEN 0 AND 128),
  ADD COLUMN IF NOT EXISTS terminal_refusal text;

CREATE TABLE IF NOT EXISTS shikigami.repository_evidence_reads (
  run_id text NOT NULL REFERENCES shikigami.repository_evidence_runs (run_id) ON DELETE CASCADE,
  generation integer NOT NULL CHECK (generation >= 0),
  site text NOT NULL CHECK (length(site) BETWEEN 1 AND 64),
  request_digest text NOT NULL,
  result jsonb NOT NULL,
  metadata jsonb NOT NULL,
  PRIMARY KEY (run_id, generation, site)
);
