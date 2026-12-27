-- Preview expiry never deletes the operation or its idempotency binding.
CREATE TABLE IF NOT EXISTS shikigami.operator_previews (
  preview_ref text PRIMARY KEY,
  operation_ref text NOT NULL UNIQUE,
  deployment text NOT NULL,
  subject text NOT NULL,
  policy_revision text NOT NULL,
  command_kind text NOT NULL,
  target_ref text NOT NULL,
  reviewed jsonb NOT NULL CHECK (jsonb_typeof(reviewed) = 'object'),
  expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS operator_previews_expiry
  ON shikigami.operator_previews (expires_at, preview_ref);

CREATE TABLE IF NOT EXISTS shikigami.operator_receipts (
  operation_ref text PRIMARY KEY,
  preview_ref text NOT NULL UNIQUE,
  deployment text NOT NULL,
  subject text NOT NULL,
  key_digest text NOT NULL,
  request_digest text NOT NULL,
  policy_revision text NOT NULL,
  command_kind text NOT NULL,
  target_ref text NOT NULL,
  reviewed jsonb NOT NULL CHECK (jsonb_typeof(reviewed) = 'object'),
  outcome text NOT NULL CHECK (outcome IN ('accepted', 'refused', 'in_progress', 'unresolved', 'final')),
  claim_ref text,
  claim_until timestamptz,
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  UNIQUE (deployment, subject, key_digest),
  CHECK ((claim_ref IS NULL) = (claim_until IS NULL))
);
CREATE INDEX IF NOT EXISTS operator_receipt_history
  ON shikigami.operator_receipts (deployment, subject, recorded_at DESC, operation_ref);
CREATE INDEX IF NOT EXISTS operator_receipt_recovery
  ON shikigami.operator_receipts (deployment, outcome, recorded_at, operation_ref);

-- Keep redacted attribution independently of preview cleanup. The receipt
-- reference doubles as the stable key at an external dispatch boundary.
CREATE TABLE IF NOT EXISTS shikigami.operator_audit (
  seq bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deployment text NOT NULL,
  subject text NOT NULL,
  policy_revision text NOT NULL,
  operation_ref text,
  command_kind text NOT NULL,
  target_ref text,
  outcome text NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS operator_audit_history
  ON shikigami.operator_audit (deployment, seq DESC);
