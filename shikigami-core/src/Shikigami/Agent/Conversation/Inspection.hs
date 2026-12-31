{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultilineStrings #-}

-- | What an operator is shown of one conversation: its lanes, its round and
-- the latest decisions about waking peers. It holds ids and names, and no
-- message text.
module Shikigami.Agent.Conversation.Inspection
  ( ConversationView (..),
    LaneView (..),
    RoundView (..),
    ReplyView (..),
    replyViewLimit,
    inspectConversation,
  )
where

import Contravariant.Extras (contrazip2)
import Data.Aeson (object, (.=))
import Data.Functor.Contravariant ((>$<))
import Hasql.Decoders qualified as Decoders
import Hasql.Encoders qualified as Encoders
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Shikigami.Agent.Conversation.Lane (Lane (..), LaneScope (..), conversationWorkflowId, conversationWorkflowName)
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate, declarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Prelude hiding ((.=))

data ConversationView = ConversationView
  { conversationId :: !(DeclarationCoordinate "conversation"),
    -- | In the order the agents were first addressed.
    lanes :: ![LaneView],
    -- | Absent until an agent that has peers replies.
    round :: !(Maybe RoundView),
    -- | The latest first, at most 'replyViewLimit'.
    replies :: ![ReplyView]
  }
  deriving stock (Eq, Show)

data LaneView = LaneView
  { agent :: !AgentName,
    workflowId :: !WorkflowId,
    epoch :: !Int
  }
  deriving stock (Eq, Show)

data RoundView = RoundView
  { number :: !Int,
    wakesUsed :: !Int,
    -- | The person's message that opened the round. Absent when an agent
    -- opened the conversation.
    openedBy :: !(Maybe Text),
    openedAt :: !(Maybe UTCTime)
  }
  deriving stock (Eq, Show)

data ReplyView = ReplyView
  { agent :: !Text,
    -- | The message that was answered.
    messageId :: !Text,
    round :: !Int,
    -- | @none@, @granted@ or @limit_reached@.
    decision :: !Text,
    addressed :: ![Text],
    decidedAt :: !UTCTime
  }
  deriving stock (Eq, Show)

instance ToJSON ConversationView where
  toJSON ConversationView {conversationId, lanes, round, replies} =
    object ["conversationId" .= conversationId, "lanes" .= lanes, "round" .= round, "replies" .= replies]

instance ToJSON LaneView where
  toJSON LaneView {agent, workflowId, epoch} =
    object ["agent" .= agent, "workflowName" .= unWorkflowName conversationWorkflowName, "workflowId" .= unWorkflowId workflowId, "epoch" .= epoch]

instance ToJSON RoundView where
  toJSON RoundView {number, wakesUsed, openedBy, openedAt} =
    object ["number" .= number, "wakesUsed" .= wakesUsed, "openedBy" .= openedBy, "openedAt" .= openedAt]

instance ToJSON ReplyView where
  toJSON ReplyView {agent, messageId, round, decision, addressed, decidedAt} =
    object ["agent" .= agent, "messageId" .= messageId, "round" .= round, "decision" .= decision, "addressed" .= addressed, "decidedAt" .= decidedAt]

replyViewLimit :: Int
replyViewLimit = 20

-- | Read a conversation. 'Nothing' when no agent has a lane in it. It takes
-- no row locks and gives up after five seconds.
inspectConversation :: DeclarationCoordinate "conversation" -> Tx.Transaction (Maybe ConversationView)
inspectConversation conversationId = do
  Tx.sql "SET LOCAL statement_timeout = '5s'"
  lanes <- Tx.statement conversation selectLanesStmt
  if null lanes
    then pure Nothing
    else do
      round <- Tx.statement conversation selectRoundStmt
      replies <- Tx.statement (conversation, replyViewLimit) selectRepliesStmt
      pure (Just ConversationView {conversationId, lanes, round, replies})
  where
    conversation = declarationCoordinateText conversationId

-- | A lane with the scope @conversation@ keeps its epoch with the
-- conversation's session, where it was before lanes.
selectLanesStmt :: Statement Text [LaneView]
selectLanesStmt =
  preparable
    """
    SELECT lanes.conversation_id, lanes.agent_name, lanes.scope = 'conversation',
      CASE WHEN lanes.scope = 'conversation' THEN COALESCE(sessions.epoch, 0) ELSE lanes.epoch END
    FROM shikigami.conversation_lanes AS lanes
    LEFT JOIN shikigami.conversation_sessions AS sessions USING (conversation_id)
    WHERE lanes.conversation_id = $1
    ORDER BY lanes.created_at, lanes.agent_name
    """
    text
    ( Decoders.rowList
        ( laneView
            <$> column Decoders.text
            <*> column (Decoders.refine mkAgentName Decoders.text)
            <*> column Decoders.bool
            <*> column int
        )
    )
  where
    laneView conversation agent whole epoch =
      LaneView {agent, workflowId = conversationWorkflowId Lane {conversationId = declarationCoordinate conversation, agent, scope = if whole then ConversationLane else AgentLane, epoch}, epoch}

selectRoundStmt :: Statement Text (Maybe RoundView)
selectRoundStmt =
  preparable
    """
    SELECT round, wakes_used, opener_message_id, opener_at
    FROM shikigami.conversation_rounds
    WHERE conversation_id = $1
    """
    text
    ( Decoders.rowMaybe
        ( RoundView
            <$> column int
            <*> column int
            <*> Decoders.column (Decoders.nullable Decoders.text)
            <*> Decoders.column (Decoders.nullable Decoders.timestamptz)
        )
    )

selectRepliesStmt :: Statement (Text, Int) [ReplyView]
selectRepliesStmt =
  preparable
    """
    SELECT agent_name, message_id, round, decision, addressed, decided_at
    FROM shikigami.conversation_round_replies
    WHERE conversation_id = $1
    ORDER BY decided_at DESC, message_id, agent_name
    LIMIT $2
    """
    (contrazip2 text (fromIntegral >$< Encoders.param (Encoders.nonNullable Encoders.int4)))
    ( Decoders.rowList
        ( ReplyView
            <$> column Decoders.text
            <*> column Decoders.text
            <*> column int
            <*> column Decoders.text
            <*> column (Decoders.listArray (Decoders.nonNullable Decoders.text))
            <*> column Decoders.timestamptz
        )
    )

text :: Encoders.Params Text
text = Encoders.param (Encoders.nonNullable Encoders.text)

column :: Decoders.Value a -> Decoders.Row a
column = Decoders.column . Decoders.nonNullable

int :: Decoders.Value Int
int = fromIntegral <$> Decoders.int4
