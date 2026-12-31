{-# LANGUAGE DataKinds #-}
{-# LANGUAGE ViewPatterns #-}

module Shikigami.Agent.Conversation
  ( ConversationEnv (..),
    ConversationEvent (..),
    ConversationTurnFailure (..),
    ConversationSubmission (..),
    submitConversationTurnWithExecution,
    conversationTurnFailureDetail,
    ConversationTurnResult (..),
    conversationIdleTimeoutFireAction,
    conversationIdleTimeoutKind,
    conversationRegistry,
    conversationWorkflowId,
    conversationWorkflowName,
    deliverConversationInput,
    deliverConversationInputFromApp,
    runConversationTurn,
    runConversationTurnWithIdentity,
    runConversationTurnWithExecution,
  )
where

import Baikai.StopReason (StopReason (Stop))
import Control.Exception (throwIO)
import Data.Aeson (FromJSON (..), ToJSON (..), Value, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseMaybe)
import Data.Bifunctor (first)
import Data.Foldable (toList, traverse_)
import Data.Generics.Labels ()
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time (NominalDiffTime, addUTCTime, diffUTCTime)
import Data.UUID.V5 qualified as UUID.V5
import Effectful (Eff, IOE, (:>))
import Effectful.Error.Static (Error)
import Hasql.Pool (Pool)
import Hasql.Transaction qualified as Tx
import Keiro.Command (defaultRunCommandOptions, runCommandWithSqlEvents)
import Keiro.Projection (InlineProjection (InlineProjection, apply))
import Keiro.Timer (TimerId (..), TimerRequest (..), TimerRow (..), cancelTimer, scheduleTimerOnceTx)
import Keiro.Workflow
  ( JournalAppendOutcome (..),
    StepName (..),
    Workflow,
    WorkflowError (..),
    WorkflowId,
    WorkflowJournalEvent (StepRecorded),
    WorkflowName,
    WorkflowOutcome (..),
    awakeableAllocStepPrefix,
    awakeableStepPrefix,
    continueAsNew,
    currentGeneration,
    currentRunGeneration,
    currentWorkflow,
    deterministicJournalId,
    loadStepIndex,
    prepareJournalAppend,
    restoreSeed,
    runWorkflowWith,
    step,
  )
import Keiro.Workflow qualified as Workflow
import Keiro.Workflow.Awakeable (AwakeableId, awakeableIdText, awakeableIdToUuid, cancelAwakeable)
import Keiro.Workflow.Awakeable.Schema (AwakeableRow (..), completeAwakeableTx, lookupAwakeable)
import Keiro.Workflow.Awakeable.Schema qualified as Awakeable
import Keiro.Workflow.Instance (WorkflowInstanceRow (..), WorkflowStatus (..), lookupInstance)
import Keiro.Workflow.Resume (WorkflowDef (..), WorkflowRegistry)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Kioku.Distill.Timer (l1TimerScheduleProjection)
import Kioku.Id (SessionId, genSessionId, idText, parseId)
import Kioku.Session qualified as Session
import Kioku.Session.Domain (CompleteSessionData (..), RecordTurnData (..), SessionCommand (..), StartSessionData (..))
import Kioku.Session.EventStream (sessionEventStream, sessionStream)
import Kioku.Session.ReadModel (SessionRow (..), TurnRow (..), sessionInlineProjection)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Effect.Resource (KirokuStoreResource)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction)
import Kiroku.Store.Types (EventId)
import Shikigami.Agent.Conversation.Channel (ConversationChannel (..), ConversationChannels, InboundMessage (..), channelDirectory, channelForAgent, channelReply, channelThreadReader)
import Shikigami.Agent.Conversation.Lane (Lane (..), LaneBusy (..), LaneScope (..), claimLane, conversationEpochOfWorkflowId, conversationWorkflowId, conversationWorkflowName, endLaneEpoch, laneBusyDetail, laneOfWorkflow, laneSession, laneTurnId, rememberLaneSession)
import Shikigami.Agent.Conversation.Peer (Peer (..), PeerDirectory, ProposedAddress (..), Speaker (..), ThreadMessage (..), ThreadReader (..), addressedPeers, directoryWakeLimit, peerForAgent, speakerOfParticipant, threadContentLimit, threadMessageLimit)
import Shikigami.Agent.Conversation.Round (Reservation (..), WakeDecision (..), reserveWakes)
import Shikigami.Agent.Decl (AgentDecl (..), IdentityDecl (..), requestedOverlays)
import Shikigami.Agent.Decl qualified as Agent
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.Agent.Principal
  ( AgentIdentity (..),
    ResolvedAgentIdentity,
    resolveAgentIdentity,
    resolvedIdentity,
    resolvedIdentityText,
  )
import Shikigami.Agent.Run (renderLearning)
import Shikigami.Agent.Workflow qualified as AgentWorkflow
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Attestation.Profile (ProfileId (..), ProfileVersion (..))
import Shikigami.Attestation.Resolve (ProfileResolutionError, ResolvedProfile, renderProfileResolutionError)
import Shikigami.Authority (denyAll, mkOutputKind)
import Shikigami.Behavior.Error (TransientBehaviorFailure (..), boundedBehaviorDetail)
import Shikigami.Behavior.Run (BehaviorEnv (..), runBehaviorAttempt, triggerOnly)
import Shikigami.Behavior.Skill (SkillDir (..))
import Shikigami.Capability.Overlay (emptyResolvedCapabilitySet)
import Shikigami.Capability.Provider (emptyCapabilityProviderRegistry)
import Shikigami.Conversation.Generated.WorkflowRuntime qualified as ConversationGenerated
import Shikigami.Decision.ModelAlias (ModelAlias)
import Shikigami.Directory (DirectoryHandle)
import Shikigami.Directory qualified as Directory
import Shikigami.Duration
import Shikigami.Execution.AssignmentKey (AssignmentKey)
import Shikigami.Execution.Driver qualified as ExecutionDriver
import Shikigami.Execution.Executor qualified as Executor
import Shikigami.Execution.Identity (ExecutionRootId)
import Shikigami.Execution.Policy.Types qualified as Harness
import Shikigami.Execution.Request (ExecutionContext (..))
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Resources
import Shikigami.Execution.Selection qualified as Selection
import Shikigami.Execution.SelectionRuntime qualified as SelectionRuntime
import Shikigami.Execution.Start qualified as ExecutionStart
import Shikigami.Execution.Tools qualified as ExecutionTools
import Shikigami.Execution.Transcript qualified as Execution
import Shikigami.Execution.Usage qualified as Reporting
import Shikigami.Flow.Decision qualified as FlowDecision
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Log qualified as Log
import Shikigami.Log.Correlation (runCorrelationId)
import Shikigami.Memory.Access (agentActor, shikigamiMemorySpace, shikigamiWriteContext)
import Shikigami.Memory.Scope (agentScope)
import Shikigami.Objective.Runtime qualified as Objectives
import Shikigami.Objective.Scope (ObjectiveScope)
import Shikigami.Objective.Tools qualified as ObjectiveTools
import Shikigami.Objective.Types qualified as Objective
import Shikigami.Output (OutputDecl (..), OutputRegistry)
import Shikigami.Prelude hiding ((.=))
import Shikigami.Sink.GrantStore (GrantSource)
import Shikigami.Sink.Types (SinkOutcome (Delivered, Enqueued), SinkResult (..))
import Shikigami.WorkerSession.Tools qualified as WorkerTools
import Shikigami.Workflow.Identity (awakeableOwner)
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import System.Timeout (timeout)

data ConversationEnv = ConversationEnv
  { appEnv :: !AppEnv,
    behaviorEnv :: !BehaviorEnv,
    decisions :: !FlowDecision.DecisionServices,
    objectives :: !(Maybe Objectives.ObjectiveRuntime),
    deliveryPool :: !(Maybe Pool),
    resolveRunProfile :: !(ProfileId -> Maybe ProfileVersion -> IO (Either ProfileResolutionError ResolvedProfile)),
    runTimeout :: !(Duration "agent-run"),
    harness :: !Harness.HarnessPolicy,
    -- | How long a parked conversation waits for its next human message before
    -- ending its epoch. This is the /between-turns/ window; 'runTimeout' bounds
    -- a turn. There is deliberately no rotation cadence beside it: the journal
    -- is bounded by construction, not by a tuning constant.
    idleTimeout :: !(Duration "conversation-idle"),
    agents :: ![AgentDecl],
    -- | Which grant source the conversation reply's C11 check consults.
    grants :: !GrantSource,
    -- | The output adapters. A reply is the output its channel names.
    outputs :: !OutputRegistry,
    -- | The conversation channels the composition's packs register; an agent
    -- converses in the one its event trigger names.
    channels :: !ConversationChannels,
    directory :: !DirectoryHandle,
    -- | Told what happens in turns, for metrics and logs. A repeated step may
    -- tell it the same turn's start twice.
    observe :: !(ConversationEvent -> IO ())
  }
  deriving stock (Generic)

-- | What a turn reports to its process.
data ConversationEvent
  = -- | A turn started this long after its agent was mentioned.
    TurnStarted !Speaker !NominalDiffTime
  | -- | Peers a reply addressed were woken, or the round had no wakes left.
    PeerWakesDecided
      { lane :: !Lane,
        messageId :: !(DeclarationCoordinate "conversation-message"),
        round :: !Int,
        decision :: !WakeDecision,
        addressed :: ![AgentName]
      }
  | -- | A reply began a line with a name this agent may not address.
    AddressNotPermitted
      { lane :: !Lane,
        messageId :: !(DeclarationCoordinate "conversation-message"),
        named :: !Text
      }
  deriving stock (Eq, Show)

conversationRunTimeout :: ConversationEnv -> Duration "agent-run"
conversationRunTimeout ConversationEnv {runTimeout = timeout} = timeout

conversationIdleTimeout :: ConversationEnv -> Duration "conversation-idle"
conversationIdleTimeout ConversationEnv {idleTimeout = timeout} = timeout

declaredPrincipalId :: AgentDecl -> Maybe (DeclarationCoordinate "principal")
declaredPrincipalId AgentDecl {identity} = declared <$> identity
  where
    declared IdentityDecl {principal} = principal

data ConversationTurnResult = ConversationTurnResult
  { sessionId :: !SessionId,
    userTurnId :: !(DeclarationCoordinate "conversation-turn"),
    asstTurnId :: !(DeclarationCoordinate "conversation-turn"),
    replyMessageId :: !(DeclarationCoordinate "reply-receipt")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ConversationTurnFailure
  = ConversationPermanentFailure !Text
  | ConversationTransientFailure !Text
  | ConversationTerminalFailure !Text
  | -- | The conversation is alive and mid-turn, so this message could not be
    -- handed to it yet. Not a failure of anything — it is backpressure, and the
    -- distinction matters because the other three arms are worth an error-level
    -- log and this one is the routine consequence of a human typing while the
    -- agent is still answering.
    ConversationBusy !Text
  deriving stock (Eq, Show)

-- Queue acceptance is separate from a finished reply. A durable workflow or
-- recorded next-message wake owns accepted input after its delivery is ACKed.
data ConversationSubmission = ConversationAccepted | ConversationCompleted !ConversationTurnResult
  deriving stock (Eq, Show)

submitConversationTurnWithExecution :: ConversationEnv -> AgentDecl -> AgentIdentity -> Maybe ExecutionContext -> InboundMessage -> IO (Either ConversationTurnFailure ConversationSubmission)
submitConversationTurnWithExecution env decl identity context msg = do
  result <- runConversationTurnWithExecution env decl identity context msg
  case result of
    Right turn -> pure (Right (ConversationCompleted turn))
    Left failure@ConversationBusy {} -> acceptedOrFailure failure
    Left failure@ConversationTransientFailure {} -> acceptedOrFailure failure
    Left failure -> pure (Left failure)
  where
    acceptedOrFailure failure = do
      claimed <- claimTurnLane env decl identity msg
      accepted <- either (pure . Left) (\lane -> conversationMessageAccepted env lane msg) claimed
      pure $ case accepted of
        Right True -> Right ConversationAccepted
        Right False -> Left failure
        Left err -> Left err

conversationMessageAccepted :: ConversationEnv -> Lane -> InboundMessage -> IO (Either ConversationTurnFailure Bool)
conversationMessageAccepted env lane msg = do
  loaded <- runKioku env do
    let workflowId = conversationWorkflowId lane
    generation <- currentGeneration conversationWorkflowName workflowId
    indexes <- traverse (loadStepIndex conversationWorkflowName workflowId) [generation, generation - 1]
    pure (any owns indexes)
  pure (first (const (ConversationTransientFailure "conversation acceptance state unavailable")) loaded)
  where
    owns index = admitted index || queued index
    admitted index = case (Map.lookup "ingest-start" index >>= parseMaybe Aeson.parseJSON, Map.lookup "admit-conversation-skill" index >>= parseMaybe Aeson.parseJSON) of
      (Just (start :: ConversationStart), Just (Right (_ :: ExecutionDriver.ExecutionStart) :: Either Text ExecutionDriver.ExecutionStart)) -> start.initialMessage.messageId == msg.messageId
      _ -> False
    queued index =
      or
        [ case Map.lookup (awakeableStepPrefix <> awakeableIdText token) index >>= parseMaybe Aeson.parseJSON of
            Just (NextMessage accepted) -> accepted.messageId == msg.messageId
            _ -> False
        | token <- pendingInputAids index
        ]

conversationTurnFailureDetail :: ConversationTurnFailure -> Text
conversationTurnFailureDetail = \case
  ConversationPermanentFailure detail -> detail
  ConversationTransientFailure detail -> detail
  ConversationTerminalFailure detail -> detail
  ConversationBusy detail -> detail

data ConversationStart = ConversationStart
  { agentName :: !AgentName,
    identity :: !AgentIdentity,
    initialMessage :: !InboundMessage,
    executionContext :: !(Maybe ExecutionContext)
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ConversationStart where
  toJSON value = omitExecutionContext value.executionContext (Aeson.genericToJSON Aeson.defaultOptions value)

instance FromJSON ConversationStart where
  parseJSON = Aeson.withObject "ConversationStart" \fields ->
    Aeson.genericParseJSON Aeson.defaultOptions (Aeson.Object (if KeyMap.member "executionContext" fields then fields else KeyMap.insert "executionContext" Aeson.Null fields))

newtype ConversationTurnIndex = ConversationTurnIndex Int
  deriving stock (Eq, Ord, Show)
  deriving newtype (ToJSON)

parseConversationTurnIndex :: Integer -> Either Text ConversationTurnIndex
parseConversationTurnIndex value
  | value >= 0 && value <= 2147483647 = Right (ConversationTurnIndex (fromInteger value))
  | otherwise = Left "conversation turn index must be within 0..2147483647"

instance FromJSON ConversationTurnIndex where
  parseJSON value = parseJSON @Integer value >>= either (fail . Text.unpack) pure . parseConversationTurnIndex

conversationTurnIndexNumber :: ConversationTurnIndex -> Int
conversationTurnIndexNumber (ConversationTurnIndex value) = value

data RecordedTurn = RecordedTurn
  { turnId :: !(DeclarationCoordinate "conversation-turn"),
    turnIndex :: !ConversationTurnIndex
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

recordedTurnView :: Text -> Int -> Either Text RecordedTurn
recordedTurnView raw index = RecordedTurn (declarationCoordinate raw) <$> parseConversationTurnIndex (toInteger index)

-- | The typed result journaled by the static assistant-and-reply step.
data AssistantTurnAndReply = AssistantTurnAndReply
  { assistantTurn :: !RecordedTurn,
    assistantReply :: !SinkResult
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | What woke a parked conversation.
--
-- __One awakeable, two signalers.__ Keiro's @awaitStep@ suspends on one step
-- name and cannot await a sum of two sources, so the race between "the human
-- sent another message" and "this conversation has been idle too long" is
-- resolved by pointing both signalers at the same @next-message@ awakeable and
-- letting the payload say which arrived. Whichever gets there first wins;
-- 'signalAwakeable' returns 'False' on an already-completed awakeable, so the
-- loser is a no-op rather than a conflict. This is the shape
-- "Shikigami.Agent.Approval" already uses for approval deadlines.
data ConversationWake
  = NextMessage !InboundMessage
  | IdleTimedOut
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | What one generation carries to the next.
--
-- The complete current seed is the pre-v1 baseline. Future changes must follow
-- docs/workflow-versioning.md when generations written by this version exist.
--
-- @pendingMessage@ is the message this generation is to process. It is
-- 'Nothing' only on generation 0, where the @ConversationStart@ payload supplies
-- it instead. @lastMessageId@ is the message the previous generation finished,
-- which lets a generation recognise a redelivery before doing any work.
data ConversationSeed = ConversationSeed
  { agentName :: !(Maybe AgentName),
    identity :: !AgentIdentity,
    turnsSoFar :: !Int,
    pendingMessage :: !(Maybe InboundMessage),
    lastMessageId :: !(Maybe (DeclarationCoordinate "conversation-message")),
    executionContext :: !(Maybe ExecutionContext)
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ConversationSeed where
  toJSON value = omitExecutionContext value.executionContext case Aeson.genericToJSON Aeson.defaultOptions value of
    Aeson.Object fields -> Aeson.Object (KeyMap.insert "agentName" (toJSON (maybe "" agentNameText value.agentName)) fields)
    other -> other

omitExecutionContext :: Maybe ExecutionContext -> Aeson.Value -> Aeson.Value
omitExecutionContext Nothing (Aeson.Object fields) = Aeson.Object (KeyMap.delete "executionContext" fields)
omitExecutionContext _ value = value

-- The initial seed is an explicit unbound value, not an ingress agent name.
-- Retain its bytes while requiring every field and rejecting an empty name in
-- any carried generation. ConversationStart and RunJob use strict AgentName.
instance FromJSON ConversationSeed where
  parseJSON = Aeson.withObject "ConversationSeed" \obj -> do
    rawName <- obj .: "agentName"
    identity <- obj .: "identity"
    turnsSoFar <- obj .: "turnsSoFar"
    pendingMessage <- obj .: "pendingMessage"
    lastMessageId <- obj .: "lastMessageId"
    executionContext <- obj .:? "executionContext"
    let initial = identity == UnresolvedLegacyIdentity && turnsSoFar == 0 && pendingMessage == Nothing && lastMessageId == Nothing && executionContext == Nothing
    agentName <-
      if Text.null rawName
        then if initial then pure Nothing else fail "a carried conversation seed requires an agent name"
        else Just <$> either (fail . Text.unpack) pure (mkAgentName rawName)
    pure ConversationSeed {agentName, identity, turnsSoFar, pendingMessage, lastMessageId, executionContext}

-- | The seed generation 0 starts from, before any rotation has happened.
emptyConversationSeed :: ConversationSeed
emptyConversationSeed =
  ConversationSeed
    { agentName = Nothing,
      identity = UnresolvedLegacyIdentity,
      turnsSoFar = 0,
      pendingMessage = Nothing,
      lastMessageId = Nothing,
      executionContext = Nothing
    }

runConversationTurn :: ConversationEnv -> AgentDecl -> InboundMessage -> IO (Either ConversationTurnFailure ConversationTurnResult)
runConversationTurn env decl msg = do
  admitted <- Directory.identityAdmission ((.directory) env) (declaredPrincipalId decl) ((.name) decl)
  case admitted of
    Left reason -> pure (Left (ConversationPermanentFailure reason))
    Right identity -> runConversationTurnWithIdentity env decl identity msg

runConversationTurnWithIdentity :: ConversationEnv -> AgentDecl -> AgentIdentity -> InboundMessage -> IO (Either ConversationTurnFailure ConversationTurnResult)
runConversationTurnWithIdentity env decl identity = runConversationTurnWithExecution env decl identity Nothing

runConversationTurnWithExecution :: ConversationEnv -> AgentDecl -> AgentIdentity -> Maybe ExecutionContext -> InboundMessage -> IO (Either ConversationTurnFailure ConversationTurnResult)
runConversationTurnWithExecution env decl identity executionContext msg
  | Nothing <- channelForAgent env.channels decl = pure (Left (ConversationPermanentFailure (noChannelDetail decl)))
  | otherwise =
      -- The lane and its live epoch are resolved once, before anything
      -- addresses the conversation, because the workflow id depends on them.
      claimTurnLane env decl identity msg >>= \case
        Left failure -> pure (Left failure)
        Right lane -> do
          compatible <- compatibleExecutionContext env lane executionContext
          case compatible of
            Left refusal -> pure (Left refusal)
            Right False -> pure (Left (ConversationPermanentFailure "conversation execution context is pinned for its epoch"))
            Right True -> drive lane
  where
    drive lane = do
      recorded <- loadConversationResult env lane msg.messageId
      case recorded of
        Just result -> pure (Right result)
        Nothing -> do
          current <- currentConversationMessage env lane msg
          case current of
            Left refusal -> pure (Left refusal)
            Right (Just True) -> driveConversationTurn env lane msg conversationDriveBudget Nothing
            Right (Just False) -> pure (Left (ConversationBusy ("conversation is processing " <> declarationCoordinateText msg.messageId)))
            Right Nothing -> deliverNew lane
    deliverNew lane = do
      delivered <- deliverConversationInput env lane msg
      if delivered
        then driveConversationTurn env lane msg conversationDriveBudget Nothing
        else do
          -- Nothing accepted the message. Two very different situations look
          -- identical from here, and conflating them is what made the routine
          -- case run down an error path: either this conversation has never run
          -- (so it needs starting), or it is alive and mid-turn between
          -- journaled steps (so it needs a moment, not a restart).
          live <- liveConversationInstance env lane
          if live
            then
              pure
                ( Left
                    ( ConversationBusy
                        ("conversation is mid-turn; redelivering " <> declarationCoordinateText msg.messageId)
                    )
                )
            else driveConversationTurn env lane msg conversationDriveBudget (Just ConversationStart {agentName = ((.name) decl), identity, initialMessage = msg, executionContext})

-- | The lane this agent converses in, claimed on its first message here.
claimTurnLane :: ConversationEnv -> AgentDecl -> AgentIdentity -> InboundMessage -> IO (Either ConversationTurnFailure Lane)
claimTurnLane env decl identity msg =
  resolveConversationIdentity env decl identity >>= \case
    Left reason -> pure (Left (ConversationTransientFailure reason))
    Right resolved -> do
      claimed <- runKioku env (claimLane msg.conversationId decl.name resolved)
      pure case claimed of
        Left err -> Left (ConversationTransientFailure (Text.pack (show err)))
        Right (Left busy@LaneOwnerNotRecorded) -> Left (ConversationBusy (laneBusyDetail busy))
        Right (Left busy@LaneOwnerUnavailable) -> Left (ConversationTransientFailure (laneBusyDetail busy))
        Right (Right lane) -> Right lane

-- A redelivery of the running turn must observe it, not complete the wake that
-- belongs to its successor. This remains a bounded current-generation read.
currentConversationMessage :: ConversationEnv -> Lane -> InboundMessage -> IO (Either ConversationTurnFailure (Maybe Bool))
currentConversationMessage env lane msg = do
  loaded <- runKioku env do
    let workflowId = conversationWorkflowId lane
    generation <- currentGeneration conversationWorkflowName workflowId
    index <- loadStepIndex conversationWorkflowName workflowId generation
    instanceRow <- lookupInstance conversationWorkflowName workflowId
    let terminal = maybe False (\row -> row.status `elem` [WfCompleted, WfCancelled, WfFailed]) instanceRow
        observable = Map.member "admit-conversation-skill" index || Map.member "run-behavior-v2" index || terminal
    pure (Map.lookup "ingest-start" index, observable)
  pure $ case loaded of
    Left _ -> Left (ConversationTransientFailure "conversation input state unavailable")
    Right (Nothing, _) -> Right Nothing
    Right (Just value, observable) -> case parseMaybe Aeson.parseJSON value of
      Just (start :: ConversationStart) -> Right (if start.initialMessage.messageId == msg.messageId then Just observable else Nothing)
      Nothing -> Left (ConversationPermanentFailure "conversation input state is unreadable")

-- | An unadorned follow-up keeps the epoch's admitted context. An explicitly
-- different context is refused before a message can wake the live generation.
compatibleExecutionContext :: ConversationEnv -> Lane -> Maybe ExecutionContext -> IO (Either ConversationTurnFailure Bool)
compatibleExecutionContext _ _ Nothing = pure (Right True)
compatibleExecutionContext env lane wanted = do
  loaded <- runKioku env do
    let workflowId = conversationWorkflowId lane
    instanceRow <- lookupInstance conversationWorkflowName workflowId
    case instanceRow of
      Just WorkflowInstanceRow {status} | status `elem` [WfRunning, WfSuspended] -> do
        generation <- currentGeneration conversationWorkflowName workflowId
        index <- loadStepIndex conversationWorkflowName workflowId generation
        pure (True, Map.lookup "ingest-start" index)
      _ -> pure (False, Nothing)
  pure case loaded of
    Left _ -> Left (ConversationTransientFailure "conversation execution state unavailable")
    Right (False, _) -> Right True
    Right (True, Nothing) -> Left (ConversationBusy "conversation admission is still being recorded")
    Right (True, Just value) -> case parseMaybe Aeson.parseJSON value of
      Nothing -> Left (ConversationPermanentFailure "conversation execution context is unreadable")
      Just start -> Right ((start :: ConversationStart).executionContext == wanted)

-- | Is there a workflow instance for this epoch that could still accept work?
--
-- 'Keiro.Workflow.Instance.lookupInstance' is asked directly rather than
-- inferred from the journal, because "has a journal" and "can still accept
-- work" are different questions: a failed or cancelled instance has a journal
-- and would be reported busy forever, which would turn a permanent problem into
-- an unbounded retry.
liveConversationInstance :: ConversationEnv -> Lane -> IO Bool
liveConversationInstance env lane = do
  looked <- runKioku env (lookupInstance conversationWorkflowName (conversationWorkflowId lane))
  pure case looked of
    Right (Just WorkflowInstanceRow {status = WfRunning}) -> True
    Right (Just WorkflowInstanceRow {status = WfSuspended}) -> True
    _ -> False

-- | How many times one call will re-enter a rotating workflow before handing the
-- job back to the queue.
--
-- The ordinary case needs two runs: one that accepts the message and rotates,
-- and one in which the new generation actually processes it. The budget is well
-- above that so that concurrent deliveries -- which can rotate a generation out
-- from under this call -- still resolve here rather than bouncing, and small
-- enough that a pathological pattern becomes queue backpressure instead of a
-- spin.
conversationDriveBudget :: Int
conversationDriveBudget = 8

-- | Drive the workflow until this message's turn is journaled.
--
-- __A rotation is progress, not an answer.__ 'continueAsNew' accepts the message
-- and seeds the next generation with it, then unwinds -- so at the moment the
-- run returns 'ContinuedAsNew' the message has been /accepted/ and not yet
-- /processed/; its turn is the work the next generation does. That is why a
-- rotation re-enters rather than returning. It used to map to a terminal
-- failure, which was correct only while nothing rotated: under one turn per
-- generation it would dead-letter every single turn, because
-- 'conversationJobOutcome' maps a terminal failure to a dead-letter.
--
-- The journal is consulted before re-entering, because under concurrent
-- delivery the rotation this call observed may be the one that /followed/ its
-- own turn.
driveConversationTurn ::
  ConversationEnv ->
  Lane ->
  InboundMessage ->
  Int ->
  Maybe ConversationStart ->
  IO (Either ConversationTurnFailure ConversationTurnResult)
driveConversationTurn env lane msg budget mStart = do
  outcomeE <- runConversationWorkflow env lane mStart
  case outcomeE of
    Left err -> pure (Left (ConversationTransientFailure (Text.pack (show err))))
    Right Failed -> pure (Left (ConversationTerminalFailure "conversation workflow failed"))
    Right Cancelled -> pure (Left (ConversationTerminalFailure "conversation workflow cancelled"))
    Right (Completed result) -> pure (first ConversationPermanentFailure result)
    Right Suspended -> completedTurn env lane msg
    Right ContinuedAsNew -> do
      loaded <- loadConversationResult env lane msg.messageId
      case loaded of
        Just result -> pure (Right result)
        Nothing
          | budget > 0 -> driveConversationTurn env lane msg (budget - 1) Nothing
          | otherwise ->
              pure
                ( Left
                    ( ConversationTransientFailure
                        ("conversation workflow kept rotating without recording a turn result for " <> declarationCoordinateText msg.messageId)
                    )
                )

-- | Read back the turn this run journaled.
completedTurn :: ConversationEnv -> Lane -> InboundMessage -> IO (Either ConversationTurnFailure ConversationTurnResult)
completedTurn env lane msg = do
  loaded <- loadConversationResult env lane msg.messageId
  pure case loaded of
    Just result -> Right result
    Nothing -> Left (ConversationBusy ("conversation is processing " <> declarationCoordinateText ((.messageId) msg)))

conversationRegistry :: ConversationEnv -> WorkflowRegistry AppEffects
conversationRegistry env =
  Map.singleton conversationWorkflowName (WorkflowDef \_wid -> conversationWorkflow env Nothing)

-- | The current conversation baseline: one generation, one turn, static labels.
conversationWorkflow ::
  ConversationEnv ->
  Maybe ConversationStart ->
  Eff (Workflow : AppEffects) (Either Text ConversationTurnResult)
conversationWorkflow = rotatingConversation

-- | One generation, one turn, then rotate.
--
-- The journal is bounded by construction rather than by a tuning constant: a
-- generation's replay cost is a fixed handful of steps no matter how many
-- messages the conversation has carried, because the previous turns are on
-- previous generations and nothing replays them.
rotatingConversation ::
  ConversationEnv ->
  Maybe ConversationStart ->
  Eff (Workflow : AppEffects) (Either Text ConversationTurnResult)
rotatingConversation env mStart = do
  seed <- restoreSeed emptyConversationSeed
  start <- step (StepName "ingest-start") (ingestStart seed mStart)
  decl <- resolveDeclStep env start
  recordedIdentity <- liftIO (requireRight =<< resolveConversationIdentity env decl (start ^. #identity))
  -- __The next turn's promise is armed before this turn's behavior runs.__
  -- Allocating it after the turn would leave the whole turn -- a model call, on
  -- the order of seconds -- as a window in which a message arriving for this
  -- conversation finds nothing to signal and has to be bounced back to the
  -- queue. Allocating it here shrinks that window to the few journaled steps
  -- between a generation starting and this line. The allocation is itself a
  -- journaled step (@awkid:next-message@), so it is replay-stable: a resumed
  -- generation hands out the id it already handed out.
  (aid, awaitWake) <- ConversationGenerated.allocateDeclaredAwait ConversationGenerated.nextMessageAwait
  turn <- processRotatingTurn env recordedIdentity decl ((.initialMessage) start) start.executionContext
  case turn of
    -- The promise was armed before we knew the turn would fail, so it is
    -- withdrawn rather than left pending on a workflow that is about to end.
    Left err -> do
      _ <- cancelAwakeable aid
      pure (Left err)
    Right result -> do
      -- The idle window starts when the conversation goes quiet, so the timer is
      -- armed here rather than beside the allocation -- otherwise the turn's own
      -- duration would count against it. Arming immediately before the await is
      -- also what satisfies keiro's obligation 3 for a custom wake source: the
      -- arm re-runs on every resume until the awaited result is journaled.
      armConversationIdleTimeout (conversationIdleTimeout env) aid
      wake <- awaitWake
      case wake of
        NextMessage next -> continueAsNew (nextConversationSeed seed start next)
        IdleTimedOut -> completeEpoch env recordedIdentity decl ((.initialMessage) start) result

resolveConversationIdentity :: ConversationEnv -> AgentDecl -> AgentIdentity -> IO (Either Text ResolvedAgentIdentity)
resolveConversationIdentity env decl recorded =
  case resolveAgentIdentity recorded of
    Right resolved -> pure (Right resolved)
    Left _ -> do
      admitted <- Directory.identityAdmission ((.directory) env) (declaredPrincipalId decl) ((.name) decl)
      pure (admitted >>= resolveAgentIdentity)

-- | The one place the two entry paths meet.
--
-- Generation 0 of a fresh conversation is driven with an explicit
-- 'ConversationStart' payload. Every later generation is rotated into, so there
-- is no payload — the message to process rides on the seed instead, put there by
-- the rotation that closed the previous generation. Having neither means the
-- workflow was resumed before @ingest-start@ was ever journaled, which is not a
-- state the runtime can invent an answer for.
ingestStart :: (IOE :> es) => ConversationSeed -> Maybe ConversationStart -> Eff es ConversationStart
ingestStart ConversationSeed {agentName = seedAgentName, identity = seedIdentity, pendingMessage, executionContext} mStart =
  case (pendingMessage, seedAgentName, mStart) of
    (Just carried, Just agentName, _) -> pure ConversationStart {agentName, identity = seedIdentity, initialMessage = carried, executionContext}
    (Just _, Nothing, _) -> liftIO (ioError (userError "carried conversation seed has no agent name"))
    (Nothing, _, Just start) -> pure start
    (Nothing, _, Nothing) ->
      liftIO (ioError (userError "conversation workflow resumed before ingest-start was journaled"))

-- | The seed the next generation starts from.
nextConversationSeed :: ConversationSeed -> ConversationStart -> InboundMessage -> ConversationSeed
nextConversationSeed ConversationSeed {turnsSoFar} ConversationStart {agentName = startAgentName, identity, initialMessage = finished, executionContext} next =
  ConversationSeed
    { agentName = Just startAgentName,
      identity,
      turnsSoFar = turnsSoFar + 1,
      pendingMessage = Just next,
      lastMessageId = Just ((.messageId) finished),
      executionContext
    }

-- | End this epoch: close the kioku session, then let the workflow complete.
--
-- __The session is closed through 'Session.completeWithContext'__, not through
-- the deprecated unsuffixed wrapper, which is confined to kioku's legacy memory
-- space. Shikigami answers the space-and-principal question in exactly one
-- module, "Shikigami.Memory.Access", and this plan does not add a call site that
-- another one has to come back and fix.
--
-- Closing it is the point of the timeout. Nothing ever completed a conversation
-- session before, so @status = "running"@ sessions accumulated forever, and
-- session resolution — which only ever reused a running session — had a growing
-- set to walk. A completed session with a stable @subjectRef@ also gives the
-- next epoch a lineage to continue through kioku's @previousSessionId@.
--
-- The completion is journaled, so a replay of this generation returns the
-- recorded answer rather than re-issuing the command; kioku's own completion is
-- idempotent besides, which is what makes the at-least-once step safe.
completeEpoch ::
  ConversationEnv ->
  ResolvedAgentIdentity ->
  AgentDecl ->
  InboundMessage ->
  ConversationTurnResult ->
  Eff (Workflow : AppEffects) (Either Text ConversationTurnResult)
completeEpoch env recordedIdentity decl InboundMessage {conversationId = msgConversationId} result@ConversationTurnResult {sessionId = sid} = do
  (_, workflowId) <- currentWorkflow
  let lane = laneOfWorkflow workflowId msgConversationId decl.name
  _ <- step (StepName "idle-timeout") (liftIO (requireRight =<< endConversationEpoch env recordedIdentity lane sid))
  pure (Right result)

-- | Close the session and hand the conversation to its next epoch.
--
-- Two writes, in that order and for that reason. Closing the session is the
-- point of the timeout. Advancing the epoch is what makes the /next/ message
-- coherent: this workflow instance is about to complete, and a completed keiro
-- instance cannot be restarted under its id — running it again replays this
-- completion — so the next message must address a different instance or be
-- silently swallowed.
--
-- Both are safe to repeat, which is what a journaled step needs: kioku's
-- completion is idempotent on an already-completed session, and
-- 'endLaneEpoch' sets an absolute value under a
-- @GREATEST@ rather than incrementing.
endConversationEpoch :: ConversationEnv -> ResolvedAgentIdentity -> Lane -> SessionId -> IO (Either Text Text)
endConversationEpoch env recordedIdentity lane sid = do
  now <- getCurrentTime
  outcome <-
    runKioku env $
      Session.completeWithContext
        (shikigamiWriteContext recordedIdentity)
        CompleteSessionData
          { sessionId = sid,
            memorySpaceId = shikigamiMemorySpace,
            actorPrincipal = agentActor recordedIdentity,
            completedAt = now,
            modelUsed = Nothing,
            summary = Just "conversation idle timeout"
          }
  -- Both layers are bound, per
  -- docs/adr/0015-a-kioku-write-answers-on-two-layers-and-a-journaled-step-keeps-its-bytes.md:
  -- an unreachable store is a different fact from a refused command, and only
  -- the first is worth another attempt.
  case outcome of
    Left storeErr -> pure (Left ("conversation session completion could not reach the store: " <> Text.pack (show storeErr)))
    Right (Left refusal) -> pure (Left ("conversation session completion was refused: " <> Text.pack (show refusal)))
    Right (Right completed) -> do
      advanced <- runKioku env (endLaneEpoch lane now)
      pure case advanced of
        Left storeErr -> Left ("conversation epoch could not be advanced: " <> Text.pack (show storeErr))
        Right () -> Right (idText completed)

-- | Arm the durable idle timer for this generation's awakeable.
--
-- Modelled on 'Shikigami.Agent.Approval.armApprovalDeadline', including the
-- staleness property that matters most here: the timer id is derived from
-- @(workflowName, workflowId, generation, label)@, and under one turn per
-- generation __the generation is the turn token__. A timer armed for turn /n/
-- belongs to a generation that turn /n+1/ has closed, so it cannot terminate a
-- later turn. There is no second counter to keep in step.
armConversationIdleTimeout ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  Duration "conversation-idle" ->
  AwakeableId ->
  Eff es ()
armConversationIdleTimeout deadline aid = do
  (workflowName, workflowId) <- currentWorkflow
  generation <- currentRunGeneration
  now <- liftIO getCurrentTime
  let request =
        TimerRequest
          { timerId = conversationIdleTimeoutTimerId workflowName workflowId generation,
            processManagerName = unWorkflowName workflowName,
            correlationId = unWorkflowId workflowId,
            fireAt = addUTCTime (durationTime deadline) now,
            payload = Aeson.toJSON (conversationIdleTimeoutPayload aid generation),
            traceContext = Nothing
          }
  void (runTransaction (scheduleTimerOnceTx request))

conversationIdleTimeoutTimerId :: WorkflowName -> WorkflowId -> Int -> TimerId
conversationIdleTimeoutTimerId (unWorkflowName -> workflowName) (unWorkflowId -> workflowId) generation =
  TimerId $
    UUID.V5.generateNamed UUID.V5.namespaceURL $
      nameBytes $
        Text.intercalate ":" ["shikigami", conversationIdleTimeoutKind, workflowName, workflowId, Text.pack (show generation), "next-message"]

data ConversationIdleTimeoutPayload = ConversationIdleTimeoutPayload
  { kind :: !Text,
    awakeableId :: !AwakeableId,
    generation :: !(Maybe Int)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

conversationIdleTimeoutPayload :: AwakeableId -> Int -> ConversationIdleTimeoutPayload
conversationIdleTimeoutPayload aid generation =
  ConversationIdleTimeoutPayload
    { kind = conversationIdleTimeoutKind,
      awakeableId = aid,
      generation = Just generation
    }

-- | The discriminator that keeps one timer loop able to route three kinds of row.
conversationIdleTimeoutKind :: Text
conversationIdleTimeoutKind = "shikigami.conversation-idle-timeout"

parseConversationIdleTimeoutPayload :: Value -> Maybe ConversationIdleTimeoutPayload
parseConversationIdleTimeoutPayload value = do
  timer <- parseMaybe Aeson.parseJSON value
  if timer.kind == conversationIdleTimeoutKind && maybe True (>= 0) timer.generation then Just timer else Nothing

-- A legacy payload without a generation is accepted only when its token still
-- belongs to the live allocation. New payloads retain their original owner
-- generation and never append an old wake to a successor journal.
conversationIdleTimeoutFireAction :: (Store :> es, IOE :> es) => TimerRow -> Eff es (Maybe EventId)
conversationIdleTimeoutFireAction row = case parseConversationIdleTimeoutPayload row.payload of
  Nothing -> pure Nothing
  Just timer -> do
    owner <- lookupAwakeable (awakeableIdToUuid timer.awakeableId)
    case owner of
      Just awakeable
        | Right (name, workflowId) <- awakeableOwner awakeable,
          name == conversationWorkflowName -> do
            current <- currentGeneration conversationWorkflowName workflowId
            index <- loadStepIndex conversationWorkflowName workflowId current
            if maybe True (== current) timer.generation && timer.awakeableId `elem` pendingInputAids index
              then do
                _ <- signalConversationWake workflowId current timer.awakeableId IdleTimedOut
                status <- lookupAwakeable (awakeableIdToUuid timer.awakeableId)
                case status of
                  Just completed | completed.status == Awakeable.Completed -> pure (Just (deterministicJournalId conversationWorkflowName workflowId current (awakeableStepPrefix <> awakeableIdText timer.awakeableId)))
                  _ -> void (cancelTimer row.timerId) >> pure Nothing
              else void (cancelTimer row.timerId) >> pure Nothing
      _ -> void (cancelTimer row.timerId) >> pure Nothing

resolveDeclStep :: ConversationEnv -> ConversationStart -> Eff (Workflow : AppEffects) AgentDecl
resolveDeclStep env ConversationStart {agentName} =
  step (StepName "lookup-agent") do
    case find ((== agentName) . (.name)) ((.agents) env) of
      Just decl -> pure decl
      Nothing -> liftIO (ioError (userError ("unknown conversation agent " <> Text.unpack (agentNameText agentName))))

-- | One turn, on static labels.
--
-- Every label here is written at most once, because a generation holds exactly
-- one turn. That is the whole reason they can be compile-time wire words with no
-- computed suffix, and therefore the whole reason
-- @domain\/shikigami-conversation.keiro@ can hold them and @just keiro-gate@ can
-- govern them.
--
-- Replay identity for a redelivered message does not come from the label and
-- never did: 'recordTurnOnce' keys on @conversation:user:\<messageId\>@ and
-- 'recordAssistantTurnAndEnqueueReply' keys on @conversation:assistant:\<messageId\>@,
-- and both return the existing turn when it is already recorded. Dropping the
-- suffix costs nothing there.
processRotatingTurn ::
  ConversationEnv ->
  ResolvedAgentIdentity ->
  AgentDecl ->
  InboundMessage ->
  Maybe ExecutionContext ->
  Eff (Workflow : AppEffects) (Either Text ConversationTurnResult)
processRotatingTurn env recordedIdentity decl msg executionContext = do
  admitted <-
    if not (null (requestedOverlays decl))
      then pure (Left "capability overlay mismatch: conversations do not admit overlays")
      else admitConversationExecution env recordedIdentity decl msg executionContext
  case admitted of
    Left refusal -> pure (Left refusal)
    Right selected -> processSelectedTurn env selected recordedIdentity decl msg

-- Process-local resources stay out of both selection journals and snapshots.
data ConversationExecution
  = InlineConversation !BehaviorEnv
  | DurableConversation !(Maybe ResolvedProfile) !Selection.ExecutionSelection

admitConversationExecution :: ConversationEnv -> ResolvedAgentIdentity -> AgentDecl -> InboundMessage -> Maybe ExecutionContext -> Eff (Workflow : AppEffects) (Either Text ConversationExecution)
admitConversationExecution env recordedIdentity decl msg executionContext = do
  profileResolution <- step (StepName "resolve-conversation-profile") $ liftIO case decl.sanctionedProfile of
    Nothing -> pure (Right Nothing)
    Just Agent.ProfileRequirement {profileId, version} -> fmap Just <$> env.resolveRunProfile profileId version
  case profileResolution of
    Left refusal -> pure (Left (renderProfileResolutionError refusal))
    Right profile -> do
      (_, workflowId) <- currentWorkflow
      let context = fromMaybe (ExecutionContext Nothing Nothing Nothing) executionContext
          assignment = SelectionRuntime.conversationAssignmentIdFor (unWorkflowId workflowId) (declarationCoordinateText msg.messageId)
      selected <- step (StepName "resolve-conversation-execution") do
        now <- liftIO getCurrentTime
        root <- traverse Resources.inspectRoot context.rootId
        pure do
          stored <- either (const (Left Selection.ExecutionRootUnavailable)) Right (sequence root)
          forM_ stored \state -> either (const (Left Selection.ExecutionRootUnavailable)) Right (Resources.checkRoot now state.revision state)
          case decl.behavior of
            Agent.Skill {} -> Just <$> Selection.resolveExecutionSelection assignment env.decisions.catalog (Selection.defaultBinding env.behaviorEnv.model env.behaviorEnv.options) decl.execution context.request context.permittedAliases profile context.rootId now
            _ | isJust context.request -> Left Selection.ExecutionBehaviorUnsupported
            _ -> Right Nothing
      case selected of
        Left refusal -> pure (Left (Text.pack (show refusal)))
        Right Nothing -> pure (Right (InlineConversation env.behaviorEnv))
        Right (Just selection) | null decl.delegates && isNothing decl.routing -> pure (Right (DurableConversation profile selection))
        Right (Just selection) -> do
          result <-
            liftIO
              ( SelectionRuntime.buildExecutionEnv
                  SelectionRuntime.SelectionRuntime
                    { catalog = env.decisions.catalog,
                      profile,
                      providers = env.decisions.providers,
                      baseEnv = env.behaviorEnv,
                      runId = runCorrelationId (unWorkflowId workflowId),
                      authorize = SelectionRuntime.currentExecutionAuthority (Directory.identityLifecycleAdmission env.directory (resolvedIdentity recordedIdentity)) profile env.resolveRunProfile,
                      transact = SelectionRuntime.selectionTransaction env.appEnv env.deliveryPool
                    }
                  selection
              )
          pure (either (Left . Text.pack . show) (Right . InlineConversation) result)

processSelectedTurn :: ConversationEnv -> ConversationExecution -> ResolvedAgentIdentity -> AgentDecl -> InboundMessage -> Eff (Workflow : AppEffects) (Either Text ConversationTurnResult)
processSelectedTurn env selectedBehavior recordedIdentity decl msg@InboundMessage {conversationId = msgConversationId, messageId = msgMessageId, content = msgContent} = do
  (_, laneWorkflow) <- currentWorkflow
  let lane = laneOfWorkflow laneWorkflow msgConversationId decl.name
  sid <- step (StepName "resolve-session") (liftIO (requireRight =<< resolveSession env recordedIdentity lane))
  userTurn <-
    step (StepName "record-user") do
      liftIO do
        now <- getCurrentTime
        env.observe (TurnStarted (maybe SpeakerPerson (`speakerOfParticipant` msg.author) (turnPeers env decl)) (diffUTCTime now msg.occurredAt))
      (_, workflow) <- currentWorkflow
      generation <- currentRunGeneration
      let message = declarationCoordinateText msgMessageId
          assignment = SelectionRuntime.conversationAssignmentIdFor (unWorkflowId workflow) message
          covered = case decl.behavior of Agent.Skill {} -> True; _ -> False
      runTransaction
        ( Reporting.recordMember
            ( Reporting.Member
                assignment
                (unWorkflowId workflow)
                (agentNameText decl.name)
                (resolvedIdentityText recordedIdentity)
                Nothing
                Nothing
                (Just (declarationCoordinateText msgConversationId))
                (Just (conversationEpochOfWorkflowId workflow))
                generation
                (Just message)
                (Just (idText sid))
                covered
            )
        )
      liftIO do
        turns <- loadTurns env sid
        recordTurnOnce env recordedIdentity sid (laneTurnId lane "user" msgMessageId) Nothing "user" msgContent turns
  outputE <- case selectedBehavior of
    DurableConversation profile selection -> case decl.behavior of
      Agent.Skill {path} -> runConversationSkillStep env recordedIdentity decl msg sid userTurn profile selection path
      _ -> pure (Left "durable conversation execution requires a Skill")
    InlineConversation active -> do
      useObjectives <- Workflow.patch (Workflow.PatchId "shikigami-conversation-objective-tracking-v1")
      policy <-
        if useObjectives
          then step (StepName "objectives-inline-policy") do
            (_, run) <- currentWorkflow
            liftIO case (env.objectives, Objective.parseConversationRef (declarationCoordinateText msgConversationId)) of
              (Nothing, _) -> pure (Right Nothing)
              (Just host, Right conversation) ->
                conversationObjectives lane host run (resolvedIdentity recordedIdentity) sid Nothing [] (SelectionRuntime.conversationAssignmentIdFor (unWorkflowId run) (declarationCoordinateText msgMessageId)) conversation (Objective.turnReference (declarationCoordinateText userTurn.turnId)) >>= \case
                  Left Objective.ObjectiveUnavailable -> throwIO (TransientBehaviorFailure "conversation objective authority unavailable")
                  value -> pure value
              _ -> pure (Left Objective.ObjectiveDenied)
          else pure (Right Nothing)
      case policy of
        Left err -> pure (Left (Text.pack (show err)))
        Right (Just _) -> pure (Left "objective work requires durable Skill execution")
        Right Nothing -> step (StepName "run-behavior-v2") do
          prior <- liftIO (loadTurns env sid)
          payload <- liftIO (peerAwarePayload env decl msg (behaviorPayload msg prior))
          liftIO (runBehaviorAttempt (durationTime (conversationRunTimeout env)) active decl (triggerOnly payload))
  case outputE of
    Left err -> pure (Left err)
    Right output -> do
      let replyText = renderLearning output
      AssistantTurnAndReply {assistantTurn = asstTurn, assistantReply = sinkResult} <-
        step (StepName "record-assistant-and-reply") do
          turns <- liftIO (loadTurns env sid)
          let RecordedTurn {turnIndex = userTurnIndex} = userTurn
          channel <- maybe (liftIO (ioError (userError (Text.unpack (noChannelDetail decl))))) pure (channelForAgent env.channels decl)
          reply <- decideReply env channel lane decl msg replyText
          assistantAndReplyE <- recordAssistantTurnAndEnqueueReply env.outputs reply lane ((.directory) env) ((.grants) env) recordedIdentity decl sid msg replyText (conversationTurnIndexNumber userTurnIndex) turns
          (recordedTurn, recordedReply) <- either (liftIO . ioError . userError . Text.unpack) pure assistantAndReplyE
          pure AssistantTurnAndReply {assistantTurn = recordedTurn, assistantReply = recordedReply}
      let replyMessageId = sinkResultDetail sinkResult
          RecordedTurn {turnId = recordedUserTurnId} = userTurn
          RecordedTurn {turnId = recordedAsstTurnId} = asstTurn
          result =
            ConversationTurnResult
              { sessionId = sid,
                userTurnId = recordedUserTurnId,
                asstTurnId = recordedAsstTurnId,
                replyMessageId
              }
      Right <$> step (StepName "turn-result") (pure result)

-- | The objective work a turn may do. An objective is linked to a conversation
-- through its one indexed session, which belongs to the 'ConversationLane'. An
-- agent in a lane of its own gets no objective tools, and a link that names it
-- is refused, so its work is never credited to the other agent.
conversationObjectives :: Lane -> Objectives.ObjectiveRuntime -> WorkflowId -> AgentIdentity -> SessionId -> Maybe ExecutionRootId -> [ModelAlias] -> AssignmentKey -> Objective.ConversationRef -> Objective.TurnReference -> IO (Either Objective.ObjectiveError (Maybe ObjectiveScope))
conversationObjectives lane host run identity sid root aliases assignment conversation turn = case lane.scope of
  ConversationLane -> Objectives.resolveConversationScope host run identity sid root aliases assignment conversation turn
  AgentLane -> Objectives.refuseLinkedConversation host identity conversation

runConversationSkillStep :: ConversationEnv -> ResolvedAgentIdentity -> AgentDecl -> InboundMessage -> SessionId -> RecordedTurn -> Maybe ResolvedProfile -> Selection.ExecutionSelection -> DeclarationCoordinate "skill-path" -> Eff (Workflow : AppEffects) (Either Text Value)
runConversationSkillStep env recordedIdentity decl msg sid userTurn profile selection path = do
  (_, workflowId) <- currentWorkflow
  useObjectives <- Workflow.patch (Workflow.PatchId "shikigami-conversation-objective-tracking-v1")
  let runtime = conversationExecutionRuntime env
      describe = ExecutionTools.describeExecutionTools Log.silentLogger denyAll emptyCapabilityProviderRegistry (conversationTools env)
      loadObjectives = case env.objectives of
        Nothing -> pure (Right Nothing)
        Just host -> case Objective.parseConversationRef (declarationCoordinateText msg.conversationId) of
          Left _ -> pure (Left (Execution.ExecutionPolicyRefused "invalid objective conversation"))
          Right conversation ->
            conversationObjectives (laneOfWorkflow workflowId msg.conversationId decl.name) host workflowId (resolvedIdentity recordedIdentity) sid selection.rootId selection.permittedAliases selection.assignmentId conversation (Objective.turnReference (declarationCoordinateText userTurn.turnId)) >>= \case
              Left Objective.ObjectiveUnavailable -> throwIO (TransientBehaviorFailure "conversation objective authority unavailable")
              Left Objective.ObjectiveUnresolved -> throwIO (TransientBehaviorFailure "conversation objective authority unresolved")
              Left err -> pure (Left (Execution.ExecutionPolicyRefused (Text.pack (show err))))
              Right scope -> pure (Right scope)
      assignment =
        ExecutionStart.SkillAssignment
          { validatedCommit = decl.validatedCommit,
            runId = workflowId,
            agent = decl.name,
            identity = resolvedIdentity recordedIdentity,
            sessionId = sid,
            selection,
            sanctionedProfile = profile,
            capabilities = emptyResolvedCapabilitySet,
            policy = Harness.skillPolicy Harness.OtherContext env.harness decl.harness,
            skillDir = SkillDir (Text.unpack (declarationCoordinateText path)),
            input = do
              prior <- loadTurns env sid
              payload <- peerAwarePayload env decl msg case behaviorPayload msg [] of
                Aeson.Object fields -> Aeson.Object (KeyMap.delete "turns" fields)
                value -> value
              pure do
                history <- traverse historicalTurn (filter (\row -> row.turnIndex < conversationTurnIndexNumber userTurn.turnIndex) prior)
                Right (ExecutionStart.SkillInput (triggerOnly payload) history)
          }
  admitted <- step (StepName "admit-conversation-skill") (liftIO ((if useObjectives then ExecutionStart.admitObjectiveSkillExecution loadObjectives runtime describe assignment else ExecutionStart.admitSkillExecution runtime describe assignment) >>= executionResult))
  case admitted of
    Left err -> pure (Left err)
    Right start -> do
      accepted <- ExecutionDriver.requestExecution runtime start
      liftIO (ExecutionStart.readExecutionResult runtime (resolvedIdentity recordedIdentity) accepted >>= executionResult)
  where
    executionResult :: Either Execution.ExecutionError a -> IO (Either Text a)
    executionResult = \case
      Left Execution.ExecutionStorageUnavailable -> throwIO (TransientBehaviorFailure "conversation execution storage unavailable")
      Left Execution.ProjectionUnavailable -> throwIO (TransientBehaviorFailure "conversation execution projection unavailable")
      Left Execution.ExecutionRevisionConflict -> throwIO (TransientBehaviorFailure "conversation execution admission changed concurrently")
      Left err -> pure (Left (boundedBehaviorDetail (Text.pack (show err))))
      Right value -> pure (Right value)

-- These are initial conversation facts, not a reconstructed provider response
-- from another assignment. Unknown roles cannot introduce a system instruction.
historicalTurn :: TurnRow -> Either Execution.ExecutionError Execution.ReplayMessage
historicalTurn row = case row.role of
  "user" -> Right (Execution.UserTurn [Execution.TextBlock row.content] Nothing)
  "assistant" -> Right (Execution.AssistantTurn (Execution.ReplayAssistant Execution.LegacyAssistant [Execution.TextBlock row.content] Stop Nothing Nothing (Aeson.object []) Nothing))
  _ -> Left Execution.UnsupportedReplay

-- Supported conversation tools are exactly the existing base registry; this
-- branch does not enable overlays, workspace mutations or another tool owner.
conversationExecutionRuntime :: ConversationEnv -> Executor.ExecutionRuntime
conversationExecutionRuntime env =
  Executor.ExecutionRuntime
    { appEnv = env.appEnv,
      replayAuthority = Directory.identityLifecycleAdmission env.directory,
      authorize = authority,
      selectionRuntime = \snapshot ->
        SelectionRuntime.SelectionRuntime
          { catalog = env.decisions.catalog,
            profile = snapshot.sanctionedProfile,
            providers = env.decisions.providers,
            baseEnv = env.behaviorEnv,
            runId = runCorrelationId (unWorkflowId snapshot.runId),
            authorize = authority snapshot,
            transact = SelectionRuntime.selectionTransaction env.appEnv env.deliveryPool
          },
      withTools = ExecutionTools.withExecutionTools Log.silentLogger denyAll emptyCapabilityProviderRegistry (conversationTools env),
      timeoutSeconds = env.runTimeout
    }
  where
    authority :: Execution.ExecutionSnapshot -> IO (Either Text ())
    authority snapshot = SelectionRuntime.currentExecutionAuthority (Directory.identityLifecycleAdmission env.directory snapshot.identity) snapshot.sanctionedProfile env.resolveRunProfile

conversationTools :: ConversationEnv -> ExecutionTools.NativeToolFactory
conversationTools env = WorkerTools.appendNativeFactory (ExecutionTools.staticNativeTools env.behaviorEnv.tools) (ObjectiveTools.objectiveTools env.objectives)

runConversationWorkflow ::
  ConversationEnv ->
  Lane ->
  Maybe ConversationStart ->
  IO (Either StoreError (WorkflowOutcome (Either Text ConversationTurnResult)))
runConversationWorkflow env lane mStart =
  runAppIO env.appEnv $
    runWorkflowWith
      (shikigamiWorkflowRunOptions ((.appEnv) env))
      conversationWorkflowName
      (conversationWorkflowId lane)
      (conversationWorkflow env mStart)

deliverConversationInput :: ConversationEnv -> Lane -> InboundMessage -> IO Bool
deliverConversationInput env = deliverConversationInputFromApp ((.appEnv) env)

-- | Signal the live @next-message@ awakeable, if one is armed.
--
-- __The generation is resolved, never assumed.__ This read used to pass a
-- literal @0@, which was correct only because nothing rotated the journal. An
-- awakeable id is allocated fresh in each generation and journaled under
-- @awkid:next-message@ in /that/ generation's step index, so once
-- 'continueAsNew' moves the conversation to generation 1 a generation-0 read
-- finds the previous generation's abandoned id and signals something nobody is
-- awaiting.
deliverConversationInputFromApp :: AppEnv -> Lane -> InboundMessage -> IO Bool
deliverConversationInputFromApp appEnv' lane msg = do
  result <- runAppIO appEnv' do
    -- The lane decides which instance, the generation decides which journal
    -- inside it. Both are resolved; neither is assumed.
    let wid = conversationWorkflowId lane
    generation <- currentGeneration conversationWorkflowName wid
    stepIndex <- loadStepIndex conversationWorkflowName wid generation
    let aids = pendingInputAids stepIndex
        current = Map.lookup "ingest-start" stepIndex >>= parseMaybe Aeson.parseJSON
    if maybe False (\(start :: ConversationStart) -> start.initialMessage.messageId == msg.messageId) current
      then pure False
      else signalFirst wid generation msg aids
  pure case result of
    Right delivered -> delivered
    Left _ -> False

-- | Read the published opaque id from the current generation's allocation.
-- There is one declared input label, and both ingress and idle expiry signal
-- its ConversationWake payload. Never derive a generation-zero token.
pendingInputAids :: Map.Map Text Value -> [AwakeableId]
pendingInputAids stepIndex =
  maybe [] pure (Map.lookup (awakeableAllocStepPrefix <> "next-message") stepIndex >>= parseMaybe Aeson.parseJSON)

signalFirst :: (Store :> es, IOE :> es) => WorkflowId -> Int -> InboundMessage -> [AwakeableId] -> Eff es Bool
signalFirst workflowId generation msg = \case
  [] -> pure False
  aid : rest -> do
    signalled <- signalConversationWake workflowId generation aid (NextMessage msg)
    if signalled then pure True else signalFirst workflowId generation msg rest

-- Current-generation reads and asynchronous publication are separate actions.
-- Carry the publishing generation into the atomic append instead of allowing a
-- previously completed token to be repaired into the current generation.
signalConversationWake :: (Store :> es, IOE :> es) => WorkflowId -> Int -> AwakeableId -> ConversationWake -> Eff es Bool
signalConversationWake workflowId generation aid wake = do
  row <- lookupAwakeable (awakeableIdToUuid aid)
  case row of
    Just previous | previous.ownerWorkflowName == unWorkflowName conversationWorkflowName && previous.ownerWorkflowId == unWorkflowId workflowId && previous.status /= Awakeable.Cancelled -> do
      now <- liftIO getCurrentTime
      let candidate = if previous.status == Awakeable.Completed then previous.payload else Just (Aeson.toJSON wake)
      case candidate of
        Nothing -> pure False
        Just payload -> do
          -- Repair only the generation that published this token. A stored
          -- completion must never append an orphan wake to its successor.
          append <- prepareJournalAppend conversationWorkflowName workflowId generation (StepRecorded (awakeableStepPrefix <> awakeableIdText aid) payload now)
          (won, outcome) <- runTransaction do
            won <- if previous.status == Awakeable.Pending then completeAwakeableTx (awakeableIdToUuid aid) payload now else pure False
            if won || previous.status == Awakeable.Completed
              then do
                outcome <- append
                case outcome of JournalAppendConflict {} -> Tx.condemn; _ -> pure ()
                pure (won, Just outcome)
              else pure (False, Nothing)
          case outcome of
            Just JournalAppendConflict {} -> liftIO (throwIO (WorkflowJournalAppendError "conversation input journal conflict"))
            _ -> pure won
    _ -> pure False

-- | Read this message's turn result back out of the journal.
--
-- Two things make this less direct than it looks, and both come from rotation.
--
-- __Which generation.__ The hard-coded @0@ this used to read was right only
-- while nothing rotated. It is now resolved, and /two/ generations are
-- consulted, because how the run ended decides where the answer is: a run that
-- parked left the result on the live generation, and a run that rotated left it
-- on the generation that just closed.
--
-- __Which turn.__ Under the rotating shape the label is the bare @turn-result@,
-- with no message id in it, so "the turn-result step" is not by itself an answer
-- to "the result for /this/ message". The match is made on
-- 'ConversationTurnResult.userTurnId', which is derived from the message id
-- (@conversation:user:\<messageId\>@) and is therefore exact.
loadConversationResult :: ConversationEnv -> Lane -> DeclarationCoordinate "conversation-message" -> IO (Maybe ConversationTurnResult)
loadConversationResult env lane messageId = do
  result <- runAppIO ((.appEnv) env) do
    generation <- currentGeneration conversationWorkflowName workflowId
    traverse (loadStepIndex conversationWorkflowName workflowId) (generationsToSearch generation)
  pure case result of
    Right stepIndexes -> listToMaybe (mapMaybe turnResultIn stepIndexes)
    Left _ -> Nothing
  where
    workflowId = conversationWorkflowId lane
    wantedUserTurnId = declarationCoordinate (laneTurnId lane "user" messageId)

    -- The live generation first, then the one a rotation just closed. Bounded at
    -- two: a single run advances the conversation by at most one turn, so the
    -- result it journaled cannot be further back than that.
    generationsToSearch generation = [generation, generation - 1]

    turnResultIn stepIndex =
      listToMaybe
        [ result
        | label <- ["turn-result"],
          Just value <- [Map.lookup label stepIndex],
          Just result <- [parseMaybe Aeson.parseJSON value],
          (.userTurnId) result == wantedUserTurnId
        ]

-- | The directory of the channel this agent converses in, when there is one.
turnPeers :: ConversationEnv -> AgentDecl -> Maybe PeerDirectory
turnPeers env decl = channelForAgent env.channels decl >>= channelDirectory env.channels . (.eventType)

-- | What an agent with peers is told besides the message: who wrote it, whom
-- it may address, and the thread. Its own turns hold only what was addressed to
-- it, so a peer that has just been woken would not know what a person asked.
--
-- Thread text is evidence, like the message, and gives no authority. A thread
-- that cannot be read delays the turn: an answer without it would be worse.
peerAwarePayload :: ConversationEnv -> AgentDecl -> InboundMessage -> Value -> IO Value
peerAwarePayload env decl msg payload = case (turnPeers env decl, payload) of
  (Just peers, Aeson.Object fields) -> do
    earlier <- maybe (pure (Left "no thread reader is open")) readEarlier reader
    thread <- either (\detail -> throwIO (TransientBehaviorFailure ("the conversation's thread could not be read: " <> boundedBehaviorDetail detail))) pure earlier
    pure (Aeson.Object (fields <> KeyMap.fromList ["from" .= speaker peers msg.author, "mayAddress" .= maybe [] (map agentNameText . Set.toAscList . (.mayAddress)) (peerForAgent peers decl.name), "thread" .= map (entry peers) thread]))
  _ -> pure payload
  where
    reader = channelForAgent env.channels decl >>= channelThreadReader env.channels . (.eventType)
    -- One more than is shown, because the message being answered is among them.
    readEarlier open =
      maybe (Left "it took too long") (fmap (takeEnd threadMessageLimit . filter ((/= msg.messageId) . (.messageId))))
        <$> timeout 5000000 (open.latest msg.conversationId (threadMessageLimit + 1))
    takeEnd count values = drop (length values - count) values
    speaker peers participant = case speakerOfParticipant peers participant of
      SpeakerAgent name -> Aeson.object ["kind" .= ("agent" :: Text), "name" .= agentNameText name]
      SpeakerPerson -> Aeson.object ["kind" .= ("person" :: Text)]
    entry peers earlier =
      Aeson.object
        [ "messageId" .= earlier.messageId,
          "from" .= speaker peers earlier.author,
          "content" .= Text.take threadContentLimit earlier.content,
          "postedAt" .= earlier.postedAt
        ]

-- | The output that posts this reply. The wakes it spends are reserved first,
-- in a transaction of their own: a repeat after a crash reads the same decision
-- and builds the same output.
decideReply :: (IOE :> es, Store :> es) => ConversationEnv -> ConversationChannel -> Lane -> AgentDecl -> InboundMessage -> Text -> Eff es OutputDecl
decideReply env channel lane decl msg replyText = case channelDirectory env.channels channel.eventType of
  Nothing -> pure (channelReply channel msg [])
  Just peers -> do
    let proposed = addressedPeers peers decl.name replyText
        permitted = [peer | Permitted peer <- proposed]
    now <- liftIO getCurrentTime
    reserved <- runTransaction (reserveWakes (directoryWakeLimit peers) lane msg (speakerOfParticipant peers msg.author) permitted now)
    unless reserved.repeated $ liftIO do
      forM_ [named | NotPermitted named <- proposed] \named -> env.observe AddressNotPermitted {lane, messageId = msg.messageId, named}
      unless (null permitted) (env.observe PeerWakesDecided {lane, messageId = msg.messageId, round = reserved.round, decision = reserved.decision, addressed = (.agent) <$> permitted})
    pure $ channelReply channel msg case reserved.decision of
      WakesGranted names -> mapMaybe (peerForAgent peers) (toList names)
      _ -> []

replySinkStepName :: Text -> StepName
replySinkStepName msgMessageId =
  StepName ("conversation-reply:" <> msgMessageId)

behaviorPayload :: InboundMessage -> [TurnRow] -> Value
behaviorPayload InboundMessage {conversationId = msgConversationId, messageId = msgMessageId, author = msgAuthor, content = msgContent, agentParticipantId = msgAgentParticipantId} priorTurns =
  Aeson.object
    [ "conversationId" .= msgConversationId,
      "messageId" .= msgMessageId,
      "author" .= msgAuthor,
      "content" .= msgContent,
      "agentParticipantId" .= msgAgentParticipantId,
      "turns" .= fmap turnPayload priorTurns
    ]

turnPayload :: TurnRow -> Value
turnPayload TurnRow {turnIndex, role, content} =
  Aeson.object
    [ "turnIndex" .= turnIndex,
      "role" .= role,
      "content" .= content
    ]

-- | Which kioku session this conversation is being recorded into.
--
-- __Keyed, not scanned.__ This used to ask kioku for every session the agent had
-- ever had ('Session.getByScope') and then linearly scan for one whose
-- @subjectRef@ matched — O(sessions per agent) on every turn, over a set that
-- only grows because nothing ever completed a session. It now asks
-- the lane for its session id.
--
-- Kioku remains the authority. The index answers with an id and kioku is still
-- asked to produce the row, so a stale or wrong pointer can only cause a miss —
-- it can never invent a session that does not exist.
--
-- Three arms, in cost order:
--
-- 1. The index hits and kioku confirms a running session for this conversation.
--    That is the routine case and the only one a healthy conversation takes.
-- 2. The index misses, or points at something that is no longer this
--    conversation's running session, so the old scan runs and __backfills the
--    index__ if it finds one. This is what repairs a session started before the
--    index existed, and a session whose index write was lost to a crash between
--    the two transactions.
-- 3. Nothing running exists, so a new session is started — __chained to the
--    completed session of the previous epoch, when there is one.__ That is the
--    other half of what the idle timeout buys: an epoch that ends closes its
--    session, and the next message opens a session that names the closed one as
--    its @previousSessionId@, so @Session.getChain@ can walk the whole
--    conversation across every epoch it has had.
resolveSession :: ConversationEnv -> ResolvedAgentIdentity -> Lane -> IO (Either Text SessionId)
resolveSession env recordedIdentity lane = do
  indexedE <- runKioku env (laneSession lane)
  case indexedE of
    Left err -> pure (Left (Text.pack (show err)))
    Right indexed -> do
      confirmed <- maybe (pure Nothing) (confirmIndexedSession env (declarationCoordinateText lane.conversationId)) indexed
      case confirmed of
        Just sid -> pure (Right sid)
        Nothing -> scanForConversationSession env recordedIdentity lane indexed

-- | Re-read an indexed pointer through kioku before trusting it.
--
-- Every way this can disagree with kioku — an unparseable id, a session that was
-- deleted, one that belongs to a different conversation, one that is no longer
-- running — resolves to 'Nothing', which sends the caller to the scan. The index
-- is never allowed to be the reason a turn fails.
confirmIndexedSession :: ConversationEnv -> Text -> Text -> IO (Maybe SessionId)
confirmIndexedSession env conversationId sidText =
  case parseId sidText of
    Left _ -> pure Nothing
    Right sid -> do
      rowE <- runKioku env (Session.getById shikigamiMemorySpace sid)
      pure case rowE of
        Right (Right (Just row))
          | isRunningConversationSession conversationId row -> Just sid
        _ -> Nothing

-- | The pre-index resolution path, kept as the repair arm behind an index miss.
--
-- @indexed@ is what the index said, which is 'Nothing' only for a conversation
-- that has never had a session. When it points at a /completed/ session — the
-- shape an idle timeout leaves behind — that id becomes the new session's
-- lineage predecessor.
scanForConversationSession :: ConversationEnv -> ResolvedAgentIdentity -> Lane -> Maybe Text -> IO (Either Text SessionId)
scanForConversationSession env recordedIdentity lane indexed = do
  let scope = agentScope recordedIdentity
      conversationId = declarationCoordinateText lane.conversationId
  rowsE <- runKioku env (Session.getByScope shikigamiMemorySpace scope)
  case rowsE of
    Left err -> pure (Left (Text.pack (show err)))
    Right (Left err) -> pure (Left (Text.pack (show err)))
    Right (Right rows) ->
      case find (isRunningConversationSession conversationId) rows of
        Just (SessionRow {sessionId = sidText}) ->
          case parseId sidText of
            Left err -> pure (Left ("parse session id: " <> err))
            Right sid -> fmap (const sid) <$> rememberSession env lane sid
        Nothing -> do
          previous <- previousEpochSession env conversationId indexed rows
          startSession env recordedIdentity lane previous

-- | The completed session the next epoch continues from, if there is one.
--
-- Prefers the index, which points at the most recent session this conversation
-- had, and falls back to the scan's rows for a conversation whose session
-- predates the index. Only a /completed/ session is chained: a failed one is not
-- a predecessor this conversation should claim continuity with, and a running
-- one would have been reused rather than reaching here.
previousEpochSession :: ConversationEnv -> Text -> Maybe Text -> [SessionRow] -> IO (Maybe SessionId)
previousEpochSession env conversationId indexed rows = do
  fromIndex <- maybe (pure Nothing) (completedSessionId env conversationId) indexed
  pure case fromIndex of
    Just sid -> Just sid
    Nothing ->
      listToMaybe
        [ sid
        | SessionRow {sessionId, subjectRef, status} <- rows,
          subjectRef == Just conversationId,
          status == "completed",
          Right sid <- [parseId sessionId]
        ]

completedSessionId :: ConversationEnv -> Text -> Text -> IO (Maybe SessionId)
completedSessionId env conversationId sidText =
  case parseId sidText of
    Left _ -> pure Nothing
    Right sid -> do
      rowE <- runKioku env (Session.getById shikigamiMemorySpace sid)
      pure case rowE of
        Right (Right (Just SessionRow {subjectRef, status}))
          | subjectRef == Just conversationId && status == "completed" -> Just sid
        _ -> Nothing

-- | Point the index at this conversation's session.
--
-- The failure is propagated rather than swallowed. An upsert has no domain
-- refusal layer, so the only way it fails is that the store was unreachable —
-- and 'resolveSession' runs inside the @resolve-session@ journaled step, so
-- surfacing it retries the turn, which re-runs the scan and re-attempts the
-- write. Discarding it would leave the conversation permanently on the scan
-- path with nothing anywhere saying so.
rememberSession :: ConversationEnv -> Lane -> SessionId -> IO (Either Text ())
rememberSession env lane sid = do
  now <- getCurrentTime
  result <- runKioku env (rememberLaneSession lane (idText sid) now)
  pure (first (\err -> "index conversation session: " <> Text.pack (show err)) result)

isRunningConversationSession :: Text -> SessionRow -> Bool
isRunningConversationSession conversationId (SessionRow {subjectRef = rowSubjectRef, status = rowStatus}) =
  rowSubjectRef == Just conversationId && rowStatus == "running"

-- | Open a session for this conversation, chained to the previous epoch's.
--
-- @previousSessionId@ used to be unconditionally 'Nothing', which was the only
-- honest answer while nothing ever completed a session — there was never a
-- previous epoch to name. Now that an idle timeout closes one, naming it is what
-- makes a conversation's history walkable across epochs.
startSession :: ConversationEnv -> ResolvedAgentIdentity -> Lane -> Maybe SessionId -> IO (Either Text SessionId)
startSession env recordedIdentity lane previousSession = do
  now <- getCurrentTime
  sid <- genSessionId
  let sessionAgentId = resolvedIdentityText recordedIdentity
  result <-
    runKioku env $
      Session.startWithContext
        (shikigamiWriteContext recordedIdentity)
        StartSessionData
          { sessionId = sid,
            memorySpaceId = shikigamiMemorySpace,
            actorPrincipal = agentActor recordedIdentity,
            ownerPrincipal = Nothing,
            agentId = sessionAgentId,
            focus = "conversation",
            scope = agentScope recordedIdentity,
            subjectRef = Just (declarationCoordinateText lane.conversationId),
            previousSessionId = previousSession,
            parentSessionId = Nothing,
            delegationDepth = 0,
            startedAt = now
          }
  case result of
    Left err -> pure (Left (Text.pack (show err)))
    Right (Left err) -> pure (Left (Text.pack (show err)))
    -- The index write follows the session it points at, so a crash between the
    -- two leaves a pointer-less session rather than a pointer to nothing. That
    -- is the direction 'scanForConversationSession' can repair.
    Right (Right _) -> fmap (const sid) <$> rememberSession env lane sid

loadTurns :: ConversationEnv -> SessionId -> IO [TurnRow]
loadTurns env sid = do
  result <- runKioku env (Session.getTurns shikigamiMemorySpace sid)
  pure case result of
    Right (Right turns) -> turns
    _ -> []

recordTurnOnce :: ConversationEnv -> ResolvedAgentIdentity -> SessionId -> Text -> Maybe Int -> Text -> Text -> [TurnRow] -> IO RecordedTurn
recordTurnOnce env recordedIdentity sid turnId desiredIndex role content turns =
  case find (\TurnRow {turnId = existingTurnId} -> existingTurnId == turnId) turns of
    Just TurnRow {turnIndex} -> requireRight (recordedTurnView turnId turnIndex)
    Nothing -> do
      let turnIndex = fromMaybe (length turns) desiredIndex
      accepted <- requireRight (recordedTurnView turnId turnIndex)
      requireRight =<< recordTurn env recordedIdentity sid turnId turnIndex role content
      pure accepted

recordAssistantTurnAndEnqueueReply ::
  OutputRegistry ->
  OutputDecl ->
  Lane ->
  (IOE :> es, Store :> es, KirokuStoreResource :> es, Error StoreError :> es) =>
  DirectoryHandle ->
  GrantSource ->
  ResolvedAgentIdentity ->
  AgentDecl ->
  SessionId ->
  InboundMessage ->
  Text ->
  Int ->
  [TurnRow] ->
  Eff es (Either Text (RecordedTurn, SinkResult))
recordAssistantTurnAndEnqueueReply registry reply lane directoryHandle grantSource recordedIdentity decl sid msg@InboundMessage {messageId = msgMessageId} replyText userTurnIndex turns =
  case find (\TurnRow {turnId = existingTurnId} -> existingTurnId == turnId) turns of
    Just TurnRow {turnIndex = existingTurnIndex} -> do
      accepted <- either (liftIO . ioError . userError . Text.unpack) pure (recordedTurnView turnId existingTurnIndex)
      now <- liftIO getCurrentTime
      prepared <- liftIO (prepareConversationReplySinkIntent registry reply lane directoryHandle grantSource recordedIdentity decl sid msg replyText now)
      pure (Right (accepted, AgentWorkflow.preparedSinkResult prepared))
    Nothing -> do
      now <- liftIO getCurrentTime
      prepared <- liftIO (prepareConversationReplySinkIntent registry reply lane directoryHandle grantSource recordedIdentity decl sid msg replyText now)
      existing <- Session.getById shikigamiMemorySpace sid
      case existing of
        Left err -> pure (Left (Text.pack (show err)))
        Right Nothing -> pure (Left "SessionNotFound")
        Right (Just SessionRow {status = rowStatus})
          | rowStatus /= "running" -> pure (Left "SessionNotRunning")
          | otherwise -> appendAssistantTurn now prepared
  where
    turnId = laneTurnId lane "assistant" msgMessageId
    turnIndex = userTurnIndex + 1

    appendAssistantTurn recordedAt prepared = do
      accepted <- either (liftIO . ioError . userError . Text.unpack) pure (recordedTurnView turnId turnIndex)
      commandResult <-
        runCommandWithSqlEvents
          defaultRunCommandOptions
          sessionEventStream
          (sessionStream sid)
          ( RecordTurn
              RecordTurnData
                { sessionId = sid,
                  memorySpaceId = shikigamiMemorySpace,
                  actorPrincipal = agentActor recordedIdentity,
                  turnId,
                  turnIndex,
                  role = "assistant",
                  content = replyText,
                  toolSummary = Nothing,
                  promptTokens = Nothing,
                  outputTokens = Nothing,
                  recordedAt
                }
          )
          ( \pairs _appendResult -> do
              applyInlineProjections pairs [sessionInlineProjection, l1TimerScheduleProjection]
              AgentWorkflow.enqueuePreparedSinkIntentTx prepared
          )
      pure case commandResult of
        Left err -> Left (Text.pack (show err))
        Right _ -> Right (accepted, AgentWorkflow.preparedSinkResult prepared)

    applyInlineProjections pairs projections =
      traverse_
        ( \InlineProjection {apply = applyProjection} ->
            traverse_ (uncurry applyProjection) pairs
        )
        projections

prepareConversationReplySinkIntent ::
  OutputRegistry ->
  OutputDecl ->
  Lane ->
  DirectoryHandle ->
  GrantSource ->
  ResolvedAgentIdentity ->
  AgentDecl ->
  SessionId ->
  InboundMessage ->
  Text ->
  UTCTime ->
  IO AgentWorkflow.PreparedSinkIntent
prepareConversationReplySinkIntent registry reply lane directoryHandle grantSource recordedIdentity decl sid msg@InboundMessage {messageId = msgMessageId} replyText now =
  AgentWorkflow.prepareSinkIntent
    registry
    directoryHandle
    grantSource
    (resolvedIdentity recordedIdentity)
    -- A message is answered once per lane, whatever epoch answers it.
    (conversationWorkflowId lane {epoch = 0})
    (replySinkStepName (declarationCoordinateText msgMessageId))
    ((.name) decl)
    sid
    0
    Nothing
    -- No activity envelope: the turn was triggered by an addressed message.
    -- The shared intent preparation path therefore derives no activity-backed
    -- recipient or channel-egress metadata.
    Nothing
    reply
    (Aeson.object ["reply" .= replyText])
    now

recordTurn :: ConversationEnv -> ResolvedAgentIdentity -> SessionId -> Text -> Int -> Text -> Text -> IO (Either Text ())
recordTurn env recordedIdentity sid turnId turnIndex role content = do
  now <- getCurrentTime
  result <-
    runKioku env $
      Session.recordTurnWithContext
        (shikigamiWriteContext recordedIdentity)
        RecordTurnData
          { sessionId = sid,
            memorySpaceId = shikigamiMemorySpace,
            actorPrincipal = agentActor recordedIdentity,
            turnId,
            turnIndex,
            role,
            content,
            toolSummary = Nothing,
            promptTokens = Nothing,
            outputTokens = Nothing,
            recordedAt = now
          }
  pure case result of
    Left err -> Left (Text.pack (show err))
    Right (Left err) -> Left (Text.pack (show err))
    Right (Right _) -> Right ()

runKioku :: ConversationEnv -> Eff AppEffects a -> IO (Either StoreError a)
runKioku env action = runAppIO ((.appEnv) env) action

requireRight :: Either Text a -> IO a
requireRight = \case
  Right value -> pure value
  Left err -> ioError (userError (Text.unpack err))

sinkResultDetail :: SinkResult -> DeclarationCoordinate "reply-receipt"
sinkResultDetail SinkResult {outcome = Delivered detail} = declarationCoordinate (declarationCoordinateText detail)
sinkResultDetail SinkResult {outcome = Enqueued detail} = declarationCoordinate (declarationCoordinateText detail)
sinkResultDetail SinkResult {outcome = other} = declarationCoordinate (Text.pack (show other))

-- | Why an agent cannot converse here: no composed pack registers a channel
-- for the event type it declares.
noChannelDetail :: AgentDecl -> Text
noChannelDetail decl =
  "agent " <> agentNameText decl.name <> " declares no event type a conversation channel here serves"
