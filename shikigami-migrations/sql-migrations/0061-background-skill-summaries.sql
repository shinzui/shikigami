-- A candidate is an accounted call, outside the foreground position index.
-- References in state point into the execution's protected payload store.
CREATE TABLE IF NOT EXISTS shikigami.execution_summary_candidates (
  operation_id text PRIMARY KEY,
  execution_id text NOT NULL REFERENCES shikigami.executions(execution_id),
  attempt_id text NOT NULL UNIQUE REFERENCES shikigami.execution_selection_calls(attempt_id),
  state jsonb NOT NULL,
  sequence bigint GENERATED ALWAYS AS IDENTITY,
  CHECK (state #>> '{attempt,operationId}' = operation_id),
  CHECK (state #>> '{attempt,executionId}' = execution_id),
  CHECK (state #>> '{attempt,request,attemptId}' = attempt_id),
  CHECK (state->>'status' IN ('Pending','Ready','Consumed','Discarded','Uncertain'))
);
CREATE UNIQUE INDEX IF NOT EXISTS execution_summary_outstanding
  ON shikigami.execution_summary_candidates(execution_id)
  WHERE state->>'status' IN ('Pending','Ready','Uncertain');
CREATE INDEX IF NOT EXISTS execution_summary_history
  ON shikigami.execution_summary_candidates(execution_id, sequence DESC);
CREATE INDEX IF NOT EXISTS execution_summary_delivery
  ON shikigami.execution_summary_candidates((state->>'deliverAfter'))
  WHERE state->>'status' = 'Pending';
