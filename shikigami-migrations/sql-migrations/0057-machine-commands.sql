-- Migration: machine-commands
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

-- The durable command relay of the machine pack (MasterPlan 21, plan 122).
-- Every change goes through MachinePack.Store as a conditional transition on
-- the current state. 'settled' and 'refused' are terminal, and nothing moves
-- on time alone: absence is 'queued' or 'delivered'.

CREATE TABLE IF NOT EXISTS shikigami.machine_commands (
  command_id text PRIMARY KEY,
  machine_id text NOT NULL REFERENCES shikigami.machines (machine_id),
  -- The session the command was last delivered on.
  session_id text,
  -- dispatch/<operation>/<attempt> or control/<operation>; convergence key.
  origin_key text NOT NULL UNIQUE,
  -- Over the binding and the operation only, so a fresh envelope converges.
  request_digest text NOT NULL,
  envelope jsonb NOT NULL,
  state text NOT NULL CHECK (state IN ('queued', 'delivered', 'settled', 'refused', 'unresolved', 'superseded')),
  receipt jsonb,
  refusal jsonb,
  enqueued_at timestamptz NOT NULL,
  delivered_at timestamptz,
  settled_at timestamptz,
  published_at timestamptz,
  -- Central-only, never sent to a machine.
  workspace_resource text NOT NULL,
  operation_class text NOT NULL,
  routing jsonb,
  CHECK (published_at IS NULL OR settled_at IS NOT NULL),
  -- A settled or refused command has its settlement time; a superseded one
  -- has one only once a late receipt is kept for accounting.
  CHECK (CASE state WHEN 'settled' THEN settled_at IS NOT NULL WHEN 'refused' THEN settled_at IS NOT NULL WHEN 'superseded' THEN true ELSE settled_at IS NULL END)
);

-- The unsettled commands of a machine, in enqueue order.
CREATE INDEX IF NOT EXISTS machine_commands_deliverable
  ON shikigami.machine_commands (machine_id, enqueued_at) WHERE state IN ('queued', 'delivered');

-- Settlements not yet published to their execution.
CREATE INDEX IF NOT EXISTS machine_commands_unpublished
  ON shikigami.machine_commands (settled_at) WHERE published_at IS NULL;

-- Fences recorded centrally for a machine's workspace, delivered in Welcome.
CREATE TABLE IF NOT EXISTS shikigami.machine_fences (
  workspace_resource text NOT NULL,
  machine_id text NOT NULL REFERENCES shikigami.machines (machine_id),
  fenced_below bigint NOT NULL,
  transfer_operation_id text NOT NULL,
  -- The fence as the machine receives it.
  fence jsonb NOT NULL,
  recorded_at timestamptz NOT NULL,
  applied_at timestamptz,
  UNIQUE (workspace_resource, fenced_below)
);

CREATE INDEX IF NOT EXISTS machine_fences_pending
  ON shikigami.machine_fences (machine_id) WHERE applied_at IS NULL;

-- The explicit base an operator supplies for a partition transfer.
CREATE TABLE IF NOT EXISTS shikigami.machine_relocations (
  transfer_operation_id text PRIMARY KEY,
  base text NOT NULL CHECK (base ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  operator text NOT NULL,
  recorded_at timestamptz NOT NULL
);
