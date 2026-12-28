-- No prompts, raw requests or answers. The input itself stays in the
-- approval journal. The child is unique even across different callers.
CREATE TABLE IF NOT EXISTS shikigami.approval_bindings (
  review_id text PRIMARY KEY REFERENCES shikigami.approval_observation_associations(review_id),
  review_ref uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  child_id text NOT NULL UNIQUE,
  binding jsonb NOT NULL CHECK (jsonb_typeof(binding) = 'object'),
  reviewed jsonb UNIQUE CHECK (jsonb_typeof(reviewed) = 'object'),
  deadline timestamptz
);
CREATE INDEX IF NOT EXISTS approval_bindings_parent
  ON shikigami.approval_bindings ((binding->'parent'->>'name'), (binding->'parent'->>'id'));

-- Enforce one operation per exact suspension and one suspension per
-- operation. Attempt identity distinguishes an acknowledgement from a win.
CREATE TABLE IF NOT EXISTS shikigami.approval_decisions (
  operation_ref text PRIMARY KEY,
  review_id text NOT NULL UNIQUE REFERENCES shikigami.approval_bindings(review_id),
  target jsonb NOT NULL UNIQUE REFERENCES shikigami.approval_bindings(reviewed),
  actor text NOT NULL,
  answer text NOT NULL CHECK (answer IN ('approved','rejected','timeout')),
  input_digest text NOT NULL,
  attempt uuid NOT NULL UNIQUE,
  event_id uuid NOT NULL,
  decided_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON shikigami.approval_bindings, shikigami.approval_decisions FROM PUBLIC;
