-- Migration: attributable-model-usage
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.

-- Qualify every persistent object with its owning schema. Migration SQL may
-- not mutate search_path. Validate with: just migration-schema-isolation.

-- An assignment exists before its first reservation. Keep turn ownership
-- independent of the rotating session index and of workflow retention.
CREATE TABLE IF NOT EXISTS shikigami.usage_members (
  assignment_id text PRIMARY KEY,
  workflow_id text NOT NULL,
  agent text NOT NULL,
  principal text NOT NULL,
  run_key text,
  parent_id text,
  conversation_id text,
  epoch bigint,
  generation bigint NOT NULL CHECK (generation >= 0),
  message_id text,
  session_id text,
  covered boolean NOT NULL,
  CHECK ((conversation_id IS NULL AND run_key IS NOT NULL AND message_id IS NULL AND epoch IS NULL)
      OR (conversation_id IS NOT NULL AND message_id IS NOT NULL AND epoch >= 0 AND session_id IS NOT NULL AND run_key IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS usage_run ON shikigami.usage_members(workflow_id) WHERE conversation_id IS NULL;
CREATE INDEX IF NOT EXISTS usage_children ON shikigami.usage_members(parent_id);
CREATE INDEX IF NOT EXISTS usage_turns ON shikigami.usage_members(conversation_id,epoch,generation);
CREATE INDEX IF NOT EXISTS usage_sessions ON shikigami.usage_members(session_id);
CREATE TABLE IF NOT EXISTS shikigami.usage_observations (
  namespace text NOT NULL CHECK (namespace IN ('selection','decision')),
  attempt_id text NOT NULL,
  owner_id text NOT NULL,
  facts jsonb NOT NULL CHECK (facts->>'revision' = '1'),
  PRIMARY KEY(namespace,attempt_id)
);
CREATE INDEX IF NOT EXISTS usage_observation_owner ON shikigami.usage_observations(owner_id,namespace,attempt_id);
CREATE INDEX IF NOT EXISTS usage_decision_attempt ON shikigami.decision_resource_calls((receipt#>>'{request,attemptId}'));
