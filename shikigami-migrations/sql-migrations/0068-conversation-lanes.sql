-- Migration: conversation-lanes
-- Write idempotent DDL (CREATE ... IF NOT EXISTS) so re-application is safe.
--
-- Which workflow and session one agent uses in one conversation.
--
-- A conversation used to be one workflow and one session, whoever was
-- addressed in it. An agent now has a lane of its own. One lane per
-- conversation may have the scope 'conversation': it keeps the workflow id and
-- the shikigami.conversation_sessions row that every conversation had before
-- lanes, so a conversation that already exists continues unchanged. Every
-- other agent has an 'agent' lane, whose session and epoch are in this table.
-- session_id and epoch are not read for a 'conversation' lane.
CREATE TABLE IF NOT EXISTS shikigami.conversation_lanes (
  conversation_id text NOT NULL,
  agent_name text NOT NULL,
  scope text NOT NULL CHECK (scope IN ('conversation','agent')),
  session_id text,
  epoch integer NOT NULL DEFAULT 0 CHECK (epoch >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (conversation_id, agent_name)
);

CREATE UNIQUE INDEX IF NOT EXISTS conversation_lanes_one_conversation_lane
  ON shikigami.conversation_lanes (conversation_id)
  WHERE scope = 'conversation';
