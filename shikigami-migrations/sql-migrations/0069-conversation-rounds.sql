-- Migration: conversation-rounds
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.
--
-- How often agents have woken each other in a conversation since a person last
-- wrote. A round opens with a person's message; the replies counted in it may
-- wake a limited number of peers.
CREATE TABLE IF NOT EXISTS shikigami.conversation_rounds (
  conversation_id text PRIMARY KEY,
  round integer NOT NULL CHECK (round >= 0),
  wakes_used integer NOT NULL CHECK (wakes_used >= 0),
  -- The person's message that opened the round. Null when an agent opened the
  -- conversation and no person has written since.
  opener_message_id text,
  opener_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((opener_message_id IS NULL) = (opener_at IS NULL))
);

-- What was decided for one agent's reply to one message. A repeated attempt
-- reads its decision here instead of counting again.
CREATE TABLE IF NOT EXISTS shikigami.conversation_round_replies (
  conversation_id text NOT NULL,
  message_id text NOT NULL,
  agent_name text NOT NULL,
  round integer NOT NULL,
  decision text NOT NULL CHECK (decision IN ('none','granted','limit_reached')),
  -- The peers the reply asked to wake. They were woken only if granted.
  addressed text[] NOT NULL,
  decided_at timestamptz NOT NULL,
  PRIMARY KEY (conversation_id, message_id, agent_name)
);

CREATE INDEX IF NOT EXISTS conversation_round_replies_latest
  ON shikigami.conversation_round_replies (conversation_id, decided_at DESC);
