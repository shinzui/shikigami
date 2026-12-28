-- Published only by the offline policy administrator. A replacement
-- revision atomically removes all old grants, including omitted kinds.
CREATE TABLE IF NOT EXISTS shikigami.operator_control_grants (
  deployment text NOT NULL REFERENCES shikigami.operator_policy_revisions(deployment),
  subject text NOT NULL,
  policy_revision text NOT NULL,
  permission text NOT NULL CHECK (permission IN ('reviews.decide','cancel-run','cancel-worker','resume-handoff')),
  target text NOT NULL,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (deployment,subject,permission,target),
  CHECK ((permission = 'reviews.decide') = (target = ''))
);
REVOKE ALL ON shikigami.operator_control_grants FROM PUBLIC;
