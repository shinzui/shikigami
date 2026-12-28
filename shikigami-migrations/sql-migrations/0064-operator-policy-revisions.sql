-- Retain the high-water mark even for an empty replacement policy.
-- The publisher advances it and retires previous write grants atomically.
CREATE TABLE IF NOT EXISTS shikigami.operator_policy_revisions (
  deployment text PRIMARY KEY CHECK (length(deployment) BETWEEN 1 AND 128),
  revision numeric(20,0) NOT NULL CHECK (revision BETWEEN 1 AND 18446744073709551615),
  published_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON shikigami.operator_policy_revisions FROM PUBLIC;
