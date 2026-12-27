-- A verified operator also needs a revocable command grant for this
-- exact root. No grant is created from a read token or an old preview.
CREATE TABLE IF NOT EXISTS shikigami.operator_root_grants (
  deployment text NOT NULL CHECK (length(deployment) BETWEEN 1 AND 128),
  subject text NOT NULL CHECK (length(subject) BETWEEN 1 AND 512),
  policy_revision text NOT NULL CHECK (length(policy_revision) BETWEEN 1 AND 128),
  root_id text NOT NULL REFERENCES shikigami.execution_roots(root_id),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  PRIMARY KEY (deployment, subject, policy_revision, root_id)
);
REVOKE ALL ON shikigami.operator_root_grants FROM PUBLIC;
