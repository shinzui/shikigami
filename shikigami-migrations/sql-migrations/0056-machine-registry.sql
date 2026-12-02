-- Migration: machine-registry
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

-- The enrolled-machine registry of the machine pack (MasterPlan 21, plan 119).
-- Every change goes through MachinePack.Store as a conditional transition on
-- the current status; 'revoked' is terminal.

CREATE TABLE IF NOT EXISTS shikigami.machines (
  machine_id text PRIMARY KEY,
  name text NOT NULL UNIQUE CHECK (length(name) BETWEEN 1 AND 64),
  status text NOT NULL CHECK (status IN ('offered', 'awaiting-approval', 'enrolled', 'revoked')),
  key_fingerprint text UNIQUE,
  public_key bytea CHECK (public_key IS NULL OR octet_length(public_key) = 32),
  platform text,
  containment jsonb,
  policy_revision text,
  enrolled_at timestamptz,
  revoked_at timestamptz,
  CHECK ((key_fingerprint IS NULL) = (public_key IS NULL))
);

CREATE TABLE IF NOT EXISTS shikigami.machine_enrollments (
  offer_id text PRIMARY KEY,
  name text NOT NULL,
  code_digest text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  claimed_at timestamptz,
  approved_by text,
  approved_at timestamptz,
  machine_id text NOT NULL REFERENCES shikigami.machines (machine_id)
);

CREATE TABLE IF NOT EXISTS shikigami.machine_sessions (
  session_id text PRIMARY KEY,
  machine_id text NOT NULL REFERENCES shikigami.machines (machine_id),
  gateway_instance text NOT NULL,
  opened_at timestamptz NOT NULL,
  closed_at timestamptz,
  close_reason text CHECK (close_reason IN ('superseded', 'revoked', 'heartbeat-missed', 'daemon-closed', 'gateway-stopping')),
  CHECK ((closed_at IS NULL) = (close_reason IS NULL))
);

-- At most one open session per machine, even when two gateway instances race.
CREATE UNIQUE INDEX IF NOT EXISTS machine_sessions_one_open
  ON shikigami.machine_sessions (machine_id) WHERE closed_at IS NULL;

-- The newest session of a machine, for its connection state.
CREATE INDEX IF NOT EXISTS machine_sessions_by_machine
  ON shikigami.machine_sessions (machine_id, opened_at DESC);
