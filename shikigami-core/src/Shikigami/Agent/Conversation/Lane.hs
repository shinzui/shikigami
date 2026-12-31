{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultilineStrings #-}
{-# LANGUAGE ViewPatterns #-}

-- | One agent's own place in one conversation: its workflow, its session and
-- its epochs.
--
-- Two agents addressed in the same conversation must not share a journal, a
-- session or a delivery identity, so each claims a /lane/. At most one lane of
-- a conversation has the scope 'ConversationLane'. It keeps the workflow id
-- and the "Shikigami.Agent.Conversation.SessionIndex" row a conversation had
-- before lanes, so a conversation started by an earlier version continues
-- under its old id. Every other agent has an 'AgentLane'.
module Shikigami.Agent.Conversation.Lane
  ( Lane (..),
    LaneScope (..),
    LaneBusy (..),
    laneBusyDetail,
    claimLane,
    laneOfWorkflow,
    conversationWorkflowName,
    conversationWorkflowId,
    conversationEpochOfWorkflowId,
    laneTurnId,
    laneSession,
    rememberLaneSession,
    endLaneEpoch,
  )
where

import Contravariant.Extras (contrazip2, contrazip3, contrazip4)
import Data.Aeson ((.:))
import Data.Aeson qualified as Aeson
import Data.Aeson.Types (parseMaybe)
import Data.Functor.Contravariant ((>$<))
import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Effectful (Eff, IOE, (:>))
import Hasql.Decoders qualified as Decoders
import Hasql.Encoders qualified as Encoders
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId, WorkflowName, currentGeneration, loadStepIndex)
import Keiro.Workflow.Instance (WorkflowInstanceRow (..), WorkflowStatus (..), lookupInstance)
import Keiro.Workflow.Types (unWorkflowId)
import Kioku.Api.Scope (scopeKindText, scopeNamespaceText, scopeRefText)
import Kioku.Id (parseId)
import Kioku.Session qualified as Session
import Kioku.Session.ReadModel (SessionRow (..))
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Conversation.SessionIndex qualified as SessionIndex
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Agent.Principal (ResolvedAgentIdentity)
import Shikigami.Conversation.Generated.WorkflowRuntime qualified as ConversationGenerated
import Shikigami.Memory.Access (shikigamiMemorySpace)
import Shikigami.Memory.Scope (agentScope, legacyAgentScope)
import Shikigami.Prelude
import Shikigami.Workflow.Identity (scopedWorkflowId, workflowIdParts)
import Text.Read (readMaybe)

data LaneScope = ConversationLane | AgentLane
  deriving stock (Eq, Show)

data Lane = Lane
  { conversationId :: !(DeclarationCoordinate "conversation"),
    agent :: !AgentName,
    scope :: !LaneScope,
    -- | The live epoch when the lane was claimed. An idle timeout ends it.
    epoch :: !Int
  }
  deriving stock (Eq, Show)

-- | Why a lane cannot be claimed yet. Both pass, so the message is delivered
-- again.
data LaneBusy
  = -- | An earlier version is starting this conversation and has not recorded
    -- which agent it is for.
    LaneOwnerNotRecorded
  | LaneOwnerUnavailable
  deriving stock (Eq, Show)

laneBusyDetail :: LaneBusy -> Text
laneBusyDetail = \case
  LaneOwnerNotRecorded -> "the conversation is starting and its agent is not recorded yet"
  LaneOwnerUnavailable -> "the conversation's session could not be read"

-- | The literal lives in @domain\/shikigami\/conversation.keiro@ and reaches
-- Haskell through the generated module, so a rename is gated by
-- @just keiro-gate@.
conversationWorkflowName :: WorkflowName
conversationWorkflowName = ConversationGenerated.workflowName

-- | The workflow instance one epoch of a lane runs as.
--
-- A 'ConversationLane' keeps the ids conversations always had: epoch 0 is
-- named by the conversation alone and later epochs carry an @e\<n\>@ part. An
-- 'AgentLane' names its agent, and always its epoch. The epoch is in the id
-- because a completed keiro instance cannot be restarted: running it again
-- replays its recorded completion and would drop the new message.
conversationWorkflowId :: Lane -> WorkflowId
conversationWorkflowId Lane {conversationId, agent, scope, epoch} = case scope of
  ConversationLane
    | epoch <= 0 -> scopedWorkflowId ("conversation" :| []) conversation
    | otherwise -> scopedWorkflowId ("conversation" :| [conversation]) epochPart
  AgentLane -> scopedWorkflowId (agentLaneTag :| [conversation, agentNameText agent]) epochPart
  where
    conversation = declarationCoordinateText conversationId
    epochPart = "e" <> Text.pack (show (max 0 epoch))

agentLaneTag :: Text
agentLaneTag = "conversation-agent"

-- | Recover an epoch from a workflow id. The id is self-describing, so the
-- workflow body needs no journaled field to know its own epoch.
conversationEpochOfWorkflowId :: WorkflowId -> Int
conversationEpochOfWorkflowId (workflowIdParts . unWorkflowId -> parts) = case parts of
  [_, _, suffix] -> epochOf suffix
  [tag, _, _, suffix] | tag == agentLaneTag -> epochOf suffix
  _ -> 0
  where
    epochOf suffix = fromMaybe 0 (Text.stripPrefix "e" suffix >>= readMaybe . Text.unpack)

-- | The lane a running workflow belongs to, read from its id. A replayed body
-- therefore never depends on what the lane table says now.
laneOfWorkflow :: WorkflowId -> DeclarationCoordinate "conversation" -> AgentName -> Lane
laneOfWorkflow workflowId conversationId agent =
  Lane {conversationId, agent, scope, epoch = conversationEpochOfWorkflowId workflowId}
  where
    scope = case workflowIdParts (unWorkflowId workflowId) of
      tag : _ | tag == agentLaneTag -> AgentLane
      _ -> ConversationLane

-- | This agent's lane in this conversation, claimed on its first message.
--
-- A lane once claimed never changes. Otherwise the first agent gets the
-- conversation's one 'ConversationLane' and every other agent an 'AgentLane'.
-- A conversation started by an earlier version already has an owner, who is
-- found before anyone may take its lane: an agent that is not the owner gets
-- an 'AgentLane' and leaves the other one free.
claimLane ::
  (Store :> es, IOE :> es) =>
  DeclarationCoordinate "conversation" ->
  AgentName ->
  ResolvedAgentIdentity ->
  Eff es (Either LaneBusy Lane)
claimLane conversationId agent identity = do
  rows <- runTransaction (Tx.statement (conversation, agentNameText agent) selectLanesStmt)
  case find ((== agentNameText agent) . (.holder)) rows of
    Just LaneRow {scope = AgentLane, epoch} -> pure (Right (lane AgentLane epoch))
    Just LaneRow {scope = ConversationLane} -> Right . lane ConversationLane <$> SessionIndex.lookupConversationEpoch conversation
    Nothing
      | null rows ->
          ownsEarlierConversation conversationId agent identity >>= \case
            Left busy -> pure (Left busy)
            Right True -> claim ConversationLane
            Right False -> claim AgentLane
      | otherwise -> claim AgentLane
  where
    conversation = declarationCoordinateText conversationId
    lane scope epoch = Lane {conversationId, agent, scope, epoch}
    -- Reading again returns this agent's row, or the row of the agent that
    -- took the conversation's lane first, which leaves only an agent lane.
    claim scope = do
      runTransaction (Tx.statement (conversation, agentNameText agent, laneScopeText scope) insertLaneStmt)
      claimLane conversationId agent identity

-- | Whether this agent may take the 'ConversationLane' nobody holds: 'True'
-- when the conversation is new, or when an earlier version ran it for this
-- agent.
ownsEarlierConversation ::
  (Store :> es, IOE :> es) =>
  DeclarationCoordinate "conversation" ->
  AgentName ->
  ResolvedAgentIdentity ->
  Eff es (Either LaneBusy Bool)
ownsEarlierConversation conversationId agent identity = do
  indexed <- SessionIndex.lookupConversationSession conversation
  case parseId <$> (indexed >>= \sessionId -> if Text.null sessionId then Nothing else Just sessionId) of
    Just (Right sessionId) ->
      Session.getById shikigamiMemorySpace sessionId >>= \case
        Left _ -> pure (Left LaneOwnerUnavailable)
        Right (Just row) -> pure (Right (any (ownsSession row) [agentScope identity, legacyAgentScope (agentNameText agent)]))
        Right Nothing -> fromJournal
    _ -> fromJournal
  where
    conversation = declarationCoordinateText conversationId
    ownsSession row scope =
      row.namespace == scopeNamespaceText scope && row.scopeKind == scopeKindText scope && row.scopeRef == scopeRefText scope

    -- No session names the owner. A live instance has recorded its agent in
    -- its first step, before it opens a session.
    fromJournal = do
      epoch <- SessionIndex.lookupConversationEpoch conversation
      let workflowId = conversationWorkflowId Lane {conversationId, agent, scope = ConversationLane, epoch}
      live <- maybe False (\row -> row.status `elem` [WfRunning, WfSuspended]) <$> lookupInstance conversationWorkflowName workflowId
      if not live
        then pure (Right True)
        else do
          generation <- currentGeneration conversationWorkflowName workflowId
          steps <- loadStepIndex conversationWorkflowName workflowId generation
          pure case Map.lookup "ingest-start" steps >>= parseMaybe (Aeson.withObject "ConversationStart" (.: "agentName")) of
            Nothing -> Left LaneOwnerNotRecorded
            Just owner -> Right (owner == agentNameText agent)

-- | The Kioku turn that holds one side of one message in this lane. Kioku keeps
-- turn ids unique across sessions, so the turns of two agents that answer the
-- same message need different ids. A 'ConversationLane' keeps the ids every
-- conversation had before lanes.
laneTurnId :: Lane -> Text -> DeclarationCoordinate "conversation-message" -> Text
laneTurnId Lane {agent, scope} role messageId = case scope of
  ConversationLane -> "conversation:" <> role <> ":" <> message
  AgentLane -> agentLaneTag <> ":" <> role <> ":" <> unWorkflowId (scopedWorkflowId (agentNameText agent :| []) message)
  where
    message = declarationCoordinateText messageId

-- | The session this lane was last recorded into, if it is known. Kioku stays
-- the authority: a caller reads the session again before it trusts this.
laneSession :: (Store :> es) => Lane -> Eff es (Maybe Text)
laneSession Lane {conversationId, agent, scope} = case scope of
  ConversationLane -> SessionIndex.lookupConversationSession (declarationCoordinateText conversationId)
  AgentLane -> runTransaction (Tx.statement (declarationCoordinateText conversationId, agentNameText agent) selectLaneSessionStmt)

rememberLaneSession :: (Store :> es) => Lane -> Text -> UTCTime -> Eff es ()
rememberLaneSession Lane {conversationId, agent, scope} sessionId now = case scope of
  ConversationLane -> SessionIndex.rememberConversationSession (declarationCoordinateText conversationId) sessionId now
  AgentLane -> runTransaction (Tx.statement (declarationCoordinateText conversationId, agentNameText agent, sessionId, now) updateLaneSessionStmt)

-- | Move the lane past the epoch it names. It sets an absolute value, so the
-- at-least-once step that calls it may repeat.
endLaneEpoch :: (Store :> es) => Lane -> UTCTime -> Eff es ()
endLaneEpoch Lane {conversationId, agent, scope, epoch} now = case scope of
  ConversationLane -> SessionIndex.advanceConversationEpoch (declarationCoordinateText conversationId) (epoch + 1) now
  AgentLane -> runTransaction (Tx.statement (declarationCoordinateText conversationId, agentNameText agent, epoch + 1, now) advanceLaneEpochStmt)

data LaneRow = LaneRow
  { holder :: !Text,
    scope :: !LaneScope,
    epoch :: !Int
  }

laneScopeText :: LaneScope -> Text
laneScopeText = \case
  ConversationLane -> "conversation"
  AgentLane -> "agent"

-- | This agent's lane and the conversation's 'ConversationLane', if they exist.
selectLanesStmt :: Statement (Text, Text) [LaneRow]
selectLanesStmt =
  preparable
    """
    SELECT agent_name, scope = 'conversation', epoch
    FROM shikigami.conversation_lanes
    WHERE conversation_id = $1 AND (agent_name = $2 OR scope = 'conversation')
    """
    (contrazip2 text text)
    ( Decoders.rowList
        ( LaneRow
            <$> Decoders.column (Decoders.nonNullable Decoders.text)
            <*> Decoders.column (Decoders.nonNullable ((\whole -> if whole then ConversationLane else AgentLane) <$> Decoders.bool))
            <*> Decoders.column (Decoders.nonNullable (fromIntegral <$> Decoders.int4))
        )
    )

-- | Either conflict, on this agent's row or on the one 'ConversationLane',
-- leaves the table as it is.
insertLaneStmt :: Statement (Text, Text, Text) ()
insertLaneStmt =
  preparable
    """
    INSERT INTO shikigami.conversation_lanes (conversation_id, agent_name, scope)
    VALUES ($1, $2, $3)
    ON CONFLICT DO NOTHING
    """
    (contrazip3 text text text)
    Decoders.noResult

selectLaneSessionStmt :: Statement (Text, Text) (Maybe Text)
selectLaneSessionStmt =
  preparable
    """
    SELECT session_id
    FROM shikigami.conversation_lanes
    WHERE conversation_id = $1 AND agent_name = $2 AND session_id IS NOT NULL
    """
    (contrazip2 text text)
    (Decoders.rowMaybe (Decoders.column (Decoders.nonNullable Decoders.text)))

updateLaneSessionStmt :: Statement (Text, Text, Text, UTCTime) ()
updateLaneSessionStmt =
  preparable
    """
    UPDATE shikigami.conversation_lanes
    SET session_id = $3, updated_at = $4
    WHERE conversation_id = $1 AND agent_name = $2
    """
    (contrazip4 text text text (Encoders.param (Encoders.nonNullable Encoders.timestamptz)))
    Decoders.noResult

advanceLaneEpochStmt :: Statement (Text, Text, Int, UTCTime) ()
advanceLaneEpochStmt =
  preparable
    """
    UPDATE shikigami.conversation_lanes
    SET epoch = GREATEST(epoch, $3), updated_at = $4
    WHERE conversation_id = $1 AND agent_name = $2
    """
    ( contrazip4
        text
        text
        (fromIntegral >$< Encoders.param (Encoders.nonNullable Encoders.int4))
        (Encoders.param (Encoders.nonNullable Encoders.timestamptz))
    )
    Decoders.noResult

text :: Encoders.Params Text
text = Encoders.param (Encoders.nonNullable Encoders.text)
