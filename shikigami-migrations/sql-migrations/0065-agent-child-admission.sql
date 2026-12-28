-- A registered child may be between reservation, spawn and journal input.
-- Parent JSON is the exact name, id, generation and incarnation.
CREATE TABLE IF NOT EXISTS shikigami.agent_child_reservations (
  parent jsonb NOT NULL CHECK (jsonb_typeof(parent) = 'object'),
  child_name text NOT NULL,
  child_id text NOT NULL,
  PRIMARY KEY (parent, child_name, child_id)
);

-- Commit the barrier and the operator intent together. Recovery must
-- preserve the original target even when the workflow id is later reused.
CREATE TABLE IF NOT EXISTS shikigami.agent_cancellation_barriers (
  target jsonb PRIMARY KEY CHECK (jsonb_typeof(target) = 'object'),
  operation_ref text NOT NULL REFERENCES shikigami.operator_receipts(operation_ref),
  owner_key uuid NOT NULL UNIQUE,
  request jsonb NOT NULL CHECK (jsonb_typeof(request) = 'object'),
  evidence jsonb
);
CREATE INDEX IF NOT EXISTS agent_cancellation_operation
  ON shikigami.agent_cancellation_barriers (operation_ref);
REVOKE ALL ON shikigami.agent_child_reservations, shikigami.agent_cancellation_barriers FROM PUBLIC;
