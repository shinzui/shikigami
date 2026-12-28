{-# LANGUAGE DataKinds #-}
{-# LANGUAGE ViewPatterns #-}

module Shikigami.Agent.Approval
  ( ApprovalRequest (..),
    ApprovalChannel,
    mkApprovalChannel,
    approvalChannelText,
    localInboxChannel,
    configuredApprovalChannel,
    ApprovalDecision (..),
    ApprovalRequirement (..),
    ReviewRequestId,
    parseReviewRequestId,
    reviewRequestIdText,
    reviewDetailPath,
    ApprovalPolicySnapshot (..),
    reviewRequestIdFor,
    approvalWorkflowId,
    requiresApprovalFor,
    withApprovalChannel,
    approvalPolicyChannel,
    approvalPolicyDeadline,
    autoApprovePolicy,
    parseRequiredOutputKinds,
    renderRequiredOutputKinds,
    parseApprovalChannel,
    renderApprovalChannel,
    ApprovalEnv (..),
    defaultApprovalEnv,
    awaitApproval,
    awaitInput,
    deliverInput,
    resolveApproval,
    approvalTimeoutFireAction,
    approvalTimeoutKind,
    inspectDecisionTimer,
    armApprovalDeadline,
    retireApprovalDeadline,
  )
where

import Data.Aeson (Value)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.Aeson.Types (Parser, parseMaybe)
import Data.Bits ((.&.))
import Data.Foldable (traverse_)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time (NominalDiffTime, addUTCTime)
import Data.UUID qualified as UUID
import Data.UUID.V5 qualified as UUID.V5
import Effectful (Eff, IOE, (:>))
import GHC.Records (HasField (..))
import Keiro.Timer (TimerId (..), TimerRequest (..), TimerRow (..), cancelTimer, scheduleTimerOnceTx)
import Keiro.Timer qualified as Timer
import Keiro.Workflow
  ( CancellationReview (..),
    StepName (..),
    Workflow,
    WorkflowExpectation (..),
    WorkflowId,
    WorkflowJournalEvent (StepRecorded),
    WorkflowName,
    appendJournalEntryReturningId,
    awakeableStepPrefix,
    currentRunGeneration,
    currentWorkflow,
    previewWorkflowCancellation,
    step,
  )
import Keiro.Workflow.Awakeable (AwakeableId, ReviewedAwakeable (..), awakeableIdText, awakeableIdToUuid, awakeableNamed, reviewAwakeable, signalAwakeable)
import Keiro.Workflow.Awakeable.Schema (AwakeableRow (..), lookupAwakeable)
import Keiro.Workflow.Child (childResultStepName)
import Keiro.Workflow.Schema (lookupStepResult)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Kioku.Id (SessionId)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction)
import Kiroku.Store.Types (EventId)
import Shikigami.Agent.Workflow.Input (awaitInput, deliverInput)
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Approval.Binding qualified as Binding
import Shikigami.Approval.Decision qualified as Decision
import Shikigami.Approval.Generated.WorkflowRuntime qualified as Generated
import Shikigami.Authority (OutputKind, mkOutputKind, outputKindText)
import Shikigami.Duration
import Shikigami.Prelude
import Shikigami.Sink.Permission (AgentIdentity)
import Shikigami.Workflow.Identity (awakeableOwner, knownWorkflowId)

data ApprovalRequest = ApprovalRequest
  { prompt :: !Text,
    context :: !Value,
    channel :: !ApprovalChannel
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | Where an ask is posted: a channel a composition registers by name
-- (plan 135, M3), such as the kernel's @local-inbox@ or the Kikan binding's
-- @danwa@ and @kizashi@. A checked lowercase name, at most 64 characters.
newtype ApprovalChannel = ApprovalChannel Text
  deriving stock (Eq, Ord, Show)

mkApprovalChannel :: Text -> Either Text ApprovalChannel
mkApprovalChannel raw
  | Text.null raw = Left "an approval channel name must be non-empty"
  | Text.length raw > 64 = Left "an approval channel name has at most 64 characters"
  | Just (first', _) <- Text.uncons raw,
    first' >= 'a' && first' <= 'z',
    Text.all (\c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c `elem` ("-." :: String)) raw =
      Right (ApprovalChannel raw)
  | otherwise = Left "an approval channel name is lowercase letters, digits, '-' and '.', starting with a letter"

approvalChannelText :: ApprovalChannel -> Text
approvalChannelText (ApprovalChannel name) = name

instance ToJSON ApprovalChannel where
  toJSON = toJSON . approvalChannelText

instance FromJSON ApprovalChannel where
  parseJSON = Aeson.withText "ApprovalChannel" (either (fail . Text.unpack) pure . mkApprovalChannel)

-- | A file the local operator resolves with @shikigami-local approvals@
-- (EP-8 M2). The kernel's own channel.
localInboxChannel :: ApprovalChannel
localInboxChannel = ApprovalChannel "local-inbox"

-- | Whatever channel the composition is configured with
-- (@approval.channel@). A flow or the execution driver asks this way; the
-- run's policy names the channel.
configuredApprovalChannel :: ApprovalChannel
configuredApprovalChannel = ApprovalChannel "configured"

data ApprovalDecision
  = Approved !Value
  | Rejected !Text
  | TimedOut
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ApprovalRequirement
  = ApprovalNotRequired
  | ApprovalRequired !ApprovalRequest
  deriving stock (Eq, Show, Generic)

-- | Stable public identity for one human review. This value is safe to retain
-- in logs and attestations; it is deliberately distinct from the random,
-- one-shot 'AwakeableId' that authorizes a decision.
newtype ReviewRequestId = ReviewRequestId Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (ToJSON)

parseReviewRequestId :: Text -> Either Text ReviewRequestId
parseReviewRequestId raw = case UUID.fromText (Text.drop 7 raw) of
  Just value
    | let (_, version, variant, _) = UUID.toWords value,
      raw == "review_" <> UUID.toText value,
      version .&. 0xf000 == 0x5000,
      variant .&. 0xc0000000 == 0x80000000 ->
        Right (ReviewRequestId raw)
  _ -> Left "ReviewRequestId requires its canonical UUIDv5 commitment"

instance HasField "value" ReviewRequestId Text where getField = reviewRequestIdText

instance FromJSON ReviewRequestId where
  parseJSON = Aeson.withText "review request identity" (either (fail . Text.unpack) pure . parseReviewRequestId)

-- | The approval policy recorded once in an agent-run journal. Replaying a run
-- consults this value instead of whichever process configuration happens to be
-- active when the run resumes.
data ApprovalPolicySnapshot = ApprovalPolicySnapshot
  { -- | Output kinds whose delivery waits for approval.
    requireFor :: !(Set OutputKind),
    channel :: !ApprovalChannel,
    deadline :: !(Duration "approval")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | Derive the stable public review id from durable parent coordinates and a
-- caller-owned request key.
reviewRequestIdFor :: WorkflowName -> WorkflowId -> Int -> Text -> ReviewRequestId
reviewRequestIdFor (unWorkflowName -> workflowName) (unWorkflowId -> workflowId) generation requestKey =
  ReviewRequestId
    ( "review_"
        <> UUID.toText
          ( UUID.V5.generateNamed
              UUID.V5.namespaceURL
              ( nameBytes
                  ( Text.intercalate
                      ":"
                      [ "shikigami",
                        "approval-review",
                        workflowName,
                        workflowId,
                        Text.pack (show generation),
                        requestKey
                      ]
                  )
              )
          )
    )

reviewRequestIdText :: ReviewRequestId -> Text
reviewRequestIdText (ReviewRequestId reviewId) = reviewId

-- | The notifier may run before parking. Navigation still requires
-- a current wait and an independently authenticated operator.
reviewDetailPath :: ReviewRequestId -> Text
reviewDetailPath key = "/v1/shikigami/ops/approvals/review_" <> UUID.toText (Binding.publicReference (reviewRequestIdText key))

approvalWorkflowId :: ReviewRequestId -> WorkflowId
approvalWorkflowId = knownWorkflowId . reviewRequestIdText

requiresApprovalFor :: ApprovalPolicySnapshot -> OutputKind -> Bool
requiresApprovalFor ApprovalPolicySnapshot {requireFor} = (`Set.member` requireFor)

withApprovalChannel :: ApprovalChannel -> ApprovalRequest -> ApprovalRequest
withApprovalChannel selected ApprovalRequest {prompt, context} =
  ApprovalRequest {prompt, context, channel = selected}

approvalPolicyChannel :: ApprovalPolicySnapshot -> ApprovalChannel
approvalPolicyChannel ApprovalPolicySnapshot {channel} = channel

approvalPolicyDeadline :: ApprovalPolicySnapshot -> Duration "approval"
approvalPolicyDeadline ApprovalPolicySnapshot {deadline} = deadline

autoApprovePolicy :: Duration "approval" -> ApprovalPolicySnapshot
autoApprovePolicy deadline =
  ApprovalPolicySnapshot
    { requireFor = Set.empty,
      channel = configuredApprovalChannel,
      deadline
    }

-- | Output kinds, comma-separated and unique. The legacy sink names
-- (@KawaDigest@, @KizashiSignal@, ...) still name their output kinds, so an
-- existing configuration keeps working.
parseRequiredOutputKinds :: Text -> Either Text (Set OutputKind)
parseRequiredOutputKinds raw
  | Text.null (Text.strip raw) = Right Set.empty
  | otherwise = do
      parsed <- traverse parseKind pieces
      let selected = Set.fromList parsed
      if Set.size selected == length parsed
        then Right selected
        else Left "approval.require contains a duplicate output kind"
  where
    pieces = fmap Text.strip (Text.splitOn "," raw)
    parseKind name = mkOutputKind (fromMaybe name (lookup name legacySinkNames))

renderRequiredOutputKinds :: Set OutputKind -> Text
renderRequiredOutputKinds selected = Text.intercalate "," (outputKindText <$> Set.toAscList selected)

legacySinkNames :: [(Text, Text)]
legacySinkNames =
  [ ("KawaDigest", "kawa.digest"),
    ("KizashiSignal", "kizashi.signal"),
    ("ReiAction", "rei.action"),
    ("DanwaConversation", "danwa.conversation"),
    ("ChannelEgress", "channel.egress")
  ]

parseApprovalChannel :: Text -> Either Text ApprovalChannel
parseApprovalChannel = mkApprovalChannel . Text.strip

renderApprovalChannel :: ApprovalChannel -> Text
renderApprovalChannel = approvalChannelText

data ApprovalTimeoutPayload = ApprovalTimeoutPayload
  { kind :: !Text,
    awakeableId :: !AwakeableId
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ApprovalEnv = ApprovalEnv
  { currentSession :: !SessionId,
    requiresApproval :: !(AgentIdentity -> OutputKind -> Value -> IO ApprovalRequirement),
    recordPark :: !(SessionId -> AwakeableId -> ApprovalRequest -> IO ()),
    postAsk :: !(ApprovalChannel -> ApprovalRequest -> AwakeableId -> IO ())
  }

defaultApprovalEnv :: SessionId -> ApprovalEnv
defaultApprovalEnv currentSession =
  ApprovalEnv
    { currentSession,
      requiresApproval = \_ _ _ -> pure ApprovalNotRequired,
      recordPark = \_ _ _ -> pure (),
      postAsk = \_ _ _ -> pure ()
    }

awaitApproval ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  ApprovalEnv ->
  StepName ->
  ApprovalRequest ->
  Maybe (Duration "approval") ->
  Eff es ApprovalDecision
awaitApproval env stepName req deadline = do
  (aid, awaitAnswer) <- awakeableNamed stepName
  _ <-
    step (notifyStepName stepName) $
      liftIO do
        (.recordPark) env ((.currentSession) env) aid req
        (.postAsk) env (requestChannel req) req aid
  traverse_ (armApprovalDeadline stepName aid) deadline
  awaitAnswer

requestChannel :: ApprovalRequest -> ApprovalChannel
requestChannel ApprovalRequest {channel} = channel

resolveApproval :: AppEnv -> AwakeableId -> ApprovalDecision -> IO Bool
resolveApproval appEnv aid decision = do
  result <-
    runApp
      appEnv
      ( classifyWait aid >>= \case
          Legacy -> signalAwakeable aid decision
          Bound saved timer
            | timer.status == Timer.Scheduled && decision /= TimedOut ->
                attemptDecision saved timer aid decision >>= \case
                  Decision.Won _ -> pure True
                  _ -> pure False
          _ -> pure False
      )
  either (ioError . userError . show) pure result

data Wait = Legacy | Bound Binding.Stored TimerRow | InvalidWait

-- The approval workflow never rotates. Require the exact v0 ingest
-- shape for its legacy path. Inline named waits belong to other workflows.
classifyWait :: (Store :> es) => AwakeableId -> Eff es Wait
classifyWait aid =
  lookupAwakeable (awakeableIdToUuid aid) >>= \case
    Just row
      | Right (owner, wid) <- awakeableOwner row ->
          if owner /= Generated.workflowName
            then pure Legacy
            else do
              input <- lookupStepResult owner wid 0 "ingest-approval"
              saved <- runTransaction (Binding.lookupTx (unWorkflowId wid))
              case (input, saved) of
                (Just value, Nothing) | parseMaybe (oldInput wid) value == Just True -> pure Legacy
                (Just value, Just entry)
                  | entry.binding.child.key == (owner, wid),
                    entry.binding.child.generation == 0,
                    entry.review == unWorkflowId wid,
                    Binding.stamp value == value,
                    Binding.inputDigest value == entry.binding.digest -> do
                      Timer.lookupTimer (approvalTimeoutTimerId owner wid 0 (StepName "decision")) >>= \case
                        Just timer
                          | timer.processManagerName == unWorkflowName owner,
                            timer.correlationId == unWorkflowId wid,
                            timer.payload == toJSON (approvalTimeoutPayload aid) ->
                              pure (Bound entry timer)
                        _ -> pure InvalidWait
                _ -> pure InvalidWait
    _ -> pure InvalidWait
  where
    oldInput wid = Aeson.withObject "legacy approval" \fields -> do
      review <- fields Aeson..: "reviewRequestId"
      _ <- fields Aeson..: "sessionId" :: Parser SessionId
      _ <- fields Aeson..: "request" :: Parser ApprovalRequest
      _ <- fields Aeson..: "deadline" :: Parser (Duration "approval")
      pure (Keys.size fields == 4 && approvalWorkflowId review == wid)

attemptDecision :: (Store :> es, IOE :> es) => Binding.Stored -> TimerRow -> AwakeableId -> ApprovalDecision -> Eff es Decision.Outcome
attemptDecision entry timer aid decision = do
  let b = entry.binding
      (name, wid) = b.child.key
      deadline = case b.subject of
        Binding.Permission _ expires -> min expires timer.fireAt
        _ -> timer.fireAt
      actor = if decision == TimedOut then "scheduler" else "local-operator"
      answer = case decision of Approved _ -> "approved"; Rejected _ -> "rejected"; TimedOut -> "timeout"
  observed <- previewWorkflowCancellation name wid
  target <- reviewAwakeable name wid 0 (StepName "decision") aid
  case (observed, target) of
    (Right link, Right wait)
      | link == CancellationReview b.child (Just (b.parent, childResultStepName wid)),
        wait.owner == b.child ->
          Decision.deliver (Decision.Call (actor <> "/" <> UUID.toText entry.reference) actor answer (toJSON decision) entry wait deadline (pure True) (pure True) (pure True) (pure True))
    _ -> pure Decision.Refused

approvalTimeoutFireAction ::
  (Store :> es, IOE :> es) =>
  TimerRow ->
  Eff es (Maybe EventId)
approvalTimeoutFireAction claimed@TimerRow {payload = timerPayload} =
  case parseApprovalTimeoutPayload timerPayload of
    Nothing -> pure Nothing
    Just aid ->
      classifyWait aid >>= \case
        InvalidWait -> pure Nothing
        Bound entry actual
          | claimed.status == Timer.Firing,
            claimed.attempts > 0,
            actual == claimed
              || ( actual.status `elem` [Timer.Cancelled, Timer.Fired]
                     && actual {Timer.status = Timer.Firing, Timer.firedEventId = Nothing} == claimed
                 ) -> do
              now <- liftIO getCurrentTime
              if now < actual.fireAt
                then pure Nothing
                else do
                  let wait = ReviewedAwakeable entry.binding.child (StepName "decision") aid
                      winner = runTransaction (Decision.winnerTx entry wait)
                  winner >>= \case
                    Just event -> pure (Just event)
                    Nothing | actual.status == Timer.Firing -> attemptDecision entry actual aid TimedOut >> winner
                    Nothing -> pure Nothing
          | otherwise -> pure Nothing
        Legacy -> do
          _ <- signalAwakeable aid TimedOut
          lookupAwakeable (awakeableIdToUuid aid) >>= \case
            Just row@AwakeableRow {payload = storedPayload} | Right (owner, workflowId) <- awakeableOwner row -> do
              now <- liftIO getCurrentTime
              let eventPayload = fromMaybe (toJSON TimedOut) storedPayload
              Just <$> appendJournalEntryReturningId owner workflowId (StepRecorded (awakeableStepPrefix <> awakeableIdText aid) eventPayload now)
            _ -> pure Nothing

-- | Use the shared service interpreter for store ownership and command options.
runApp :: AppEnv -> Eff AppEffects a -> IO (Either StoreError a)
runApp = runAppIO

notifyStepName :: StepName -> StepName
notifyStepName (StepName name) = StepName (name <> ":notify")

armApprovalDeadline ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  StepName ->
  AwakeableId ->
  Duration "approval" ->
  Eff es ()
armApprovalDeadline stepName aid deadline = do
  (workflowName, workflowId) <- currentWorkflow
  generation <- currentRunGeneration
  now <- liftIO getCurrentTime
  let request =
        TimerRequest
          { timerId = approvalTimeoutTimerId workflowName workflowId generation stepName,
            processManagerName = unWorkflowName workflowName,
            correlationId = unWorkflowId workflowId,
            fireAt = addUTCTime (durationTime deadline) now,
            payload = Aeson.toJSON (approvalTimeoutPayload aid),
            traceContext = Nothing
          }
  -- Keiro 0.4 reports whether this arm won the first-arm-wins insert. Arming an
  -- approval deadline is idempotent by construction (the timer id is derived
  -- from the workflow, generation, and step), so either answer is correct here.
  void (runTransaction (scheduleTimerOnceTx request))

-- | The durable answer has already won. Re-entering this cleanup after a
-- crash is harmless even when the timer worker delivered the answer.
retireApprovalDeadline :: (Workflow :> es, Store :> es) => StepName -> Eff es ()
retireApprovalDeadline stepName = do
  (name, wid) <- currentWorkflow
  generation <- currentRunGeneration
  void (cancelTimer (approvalTimeoutTimerId name wid generation stepName))

approvalTimeoutTimerId :: WorkflowName -> WorkflowId -> Int -> StepName -> TimerId
approvalTimeoutTimerId (unWorkflowName -> workflowName) (unWorkflowId -> workflowId) generation (StepName stepName) =
  TimerId $
    UUID.V5.generateNamed UUID.V5.namespaceURL $
      nameBytes $
        Text.intercalate ":" ["shikigami", "approval-timeout", workflowName, workflowId, Text.pack (show generation), stepName]

approvalTimeoutPayload :: AwakeableId -> ApprovalTimeoutPayload
approvalTimeoutPayload aid =
  ApprovalTimeoutPayload
    { kind = approvalTimeoutKind,
      awakeableId = aid
    }

parseApprovalTimeoutPayload :: Value -> Maybe AwakeableId
parseApprovalTimeoutPayload value = do
  ApprovalTimeoutPayload {kind, awakeableId} <- parseMaybe Aeson.parseJSON value
  if kind == approvalTimeoutKind
    then Just awakeableId
    else Nothing

approvalTimeoutKind :: Text
approvalTimeoutKind = "shikigami.approval-timeout"

-- | Check the private decision binding here. Neither payload nor timer id
-- belongs in an operator observation.
inspectDecisionTimer :: (Store :> es) => WorkflowName -> WorkflowId -> Int -> AwakeableId -> Eff es (Maybe (Timer.TimerStatus, UTCTime))
inspectDecisionTimer name wid generation aid = do
  found <- Timer.lookupTimerInspection (approvalTimeoutTimerId name wid generation (StepName "decision"))
  pure do
    row <- (.timer) <$> found
    guard (row.processManagerName == unWorkflowName name && row.correlationId == unWorkflowId wid)
    guard (row.payload == Aeson.toJSON (approvalTimeoutPayload aid))
    pure (row.status, row.fireAt)
