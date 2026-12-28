-- | Compose acceptance, owning-library workflow/session reads, and drain receipts.
-- A read failure stays an error; it is never evidence that an agent failed.
module Shikigami.AgentRun.Status
  ( RunLifecycle (..),
    RunFailureKind (..),
    RunFailure (..),
    RunStatusView (..),
    RunFacts (..),
    RunStatusFailure (..),
    runStatusFailureText,
    gatherRunFacts,
    gatherAdmittedRunFacts,
    gatherAdmittedBatch,
    classifyRun,
    deriveRunStatus,
    lifecycleText,
    failureKindText,
  )
where

import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Text qualified as Text
import Hasql.Pool qualified as Pool
import Hasql.Transaction.Sessions qualified as Tx
import Keiro.Workflow (PatchId (..), WorkflowId, WorkflowInstanceRow (..), patchSetStepName, patchStepName, unWorkflowId, unWorkflowName)
import Keiro.Workflow.Instance (WorkflowStatus (..), lookupInstance, lookupInstanceSession)
import Keiro.Workflow.Schema (lookupStepResult, lookupStepResultTx)
import Kioku.Id (SessionId, parseId)
import Kioku.Session (SessionRow (..))
import Kioku.Session qualified as Session
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (Playbook, Skill))
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Agent.RunJob (RunJob (..), TriggerKind (..))
import Shikigami.Agent.Workflow (StepResult (..))
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Ledger (RunDisposition (..), RunRequestRow (..), admittedRequests, lookupRunRequest, refreshRunDisposition)
import Shikigami.AgentRun.Outcome
import Shikigami.Behavior.Error (boundedBehaviorDetail)
import Shikigami.Directory.Store (RunSkip (..), lookupDrainSkip)
import Shikigami.Execution.Transcript qualified as Evidence
import Shikigami.Memory.Access (shikigamiMemorySpace)
import Shikigami.Prelude
import Shikigami.Repository.Evidence.Store (inspectEvidenceTx)

data RunLifecycle = Accepted | Running | Succeeded | Failed | Cancelled
  deriving stock (Eq, Show, Enum, Bounded)

data RunFailureKind = Refused | DeadLettered | BehaviorFailed | WorkflowFailed | TaskFailed | OutcomeMissing
  deriving stock (Eq, Show)

data RunFailure = RunFailure {kind :: !RunFailureKind, reason :: !Text}
  deriving stock (Generic, Eq, Show)

data RunStatusView = RunStatusView
  { runId :: !Text,
    agentName :: !Text,
    lifecycle :: !RunLifecycle,
    trigger :: !(Maybe Text),
    acceptedAt :: !(Maybe UTCTime),
    startedAt :: !(Maybe UTCTime),
    completedAt :: !(Maybe UTCTime),
    sessionId :: !(Maybe Text),
    summary :: !(Maybe Text),
    failure :: !(Maybe RunFailure),
    repositoryEvidence :: !(Maybe Aeson.Value),
    outcome :: !(Maybe RunOutcome)
  }
  deriving stock (Generic, Eq, Show)

data RunFacts = RunFacts
  { request :: !(Maybe RunRequestRow),
    instance_ :: !(Maybe WorkflowInstanceRow),
    steps :: !(Map Text Aeson.Value),
    session :: !(Maybe SessionRow),
    skip :: !(Maybe RunSkip),
    evidence :: !(Maybe (Maybe Text, Aeson.Value))
  }
  deriving stock (Generic, Eq, Show)

data RunStatusFailure = RunStatusStoreUnavailable | RunStatusHistoryInvalid
  deriving stock (Eq, Show)

runStatusFailureText :: RunStatusFailure -> Text
runStatusFailureText = \case
  RunStatusStoreUnavailable -> "The run status store is unavailable."
  RunStatusHistoryInvalid -> "The stored run history cannot be interpreted."

gatherRunFacts :: KirokuStore -> AgentName -> WorkflowId -> IO (Either RunStatusFailure (Maybe RunFacts))
gatherRunFacts store agent runId =
  gatherStoredFacts PublicStatus store agent runId >>= \case
    Right (Just facts) -> do
      let key = (.runKey) <$> facts.request <|> ((.idempotencyKey) <$> recordedJob facts.steps)
      skipped <- maybe (pure (Right Nothing)) (lookupDrainSkip store.pool agent) key
      -- Only requests with no workflow/refusal need queue reconciliation.
      -- Existing terminal receipts avoid touching the queue on repeated reads.
      refreshed <- case (facts.instance_, skipped, facts.request) of
        (Nothing, Right Nothing, Just row) -> fmap Just <$> refreshRunDisposition store.pool row
        _ -> pure (Right facts.request)
      pure $ case (skipped, refreshed) of
        (Right skip, Right request) -> Right (Just facts {request, skip})
        _ -> Left RunStatusStoreUnavailable
    other -> pure other

-- | Read a retained instance for a known admission without reconciling the
-- queue. The recorded job still has to establish ownership of the instance.
gatherAdmittedRunFacts :: KirokuStore -> AgentName -> WorkflowId -> IO (Either RunStatusFailure (Maybe RunFacts))
gatherAdmittedRunFacts = gatherStoredFacts AdmittedIndex

-- | Only gather facts that affect the fleet lifecycle or validate its journal.
-- Session content, evidence, delivery locations and refusal details belong to
-- other views. Use one pool checkout and a shared read-only step snapshot.
-- Keiro still requires point queries for each header and named step.
gatherAdmittedBatch :: KirokuStore -> [(AgentName, WorkflowId)] -> IO [Either RunStatusFailure (Maybe RunFacts)]
gatherAdmittedBatch _ [] = pure []
gatherAdmittedBatch store keys = do
  let unavailable = replicate (length keys) (Left RunStatusStoreUnavailable)
      headers = traverse (lookupInstanceSession agentRunWorkflowName . snd) keys
  admittedRequests store.pool keys >>= \case
    Left _ -> pure unavailable
    Right rows -> do
      let receipts = Map.fromList [((row.agentName, row.runId), row) | row <- rows]
          readOne (_, Nothing) = pure (Right Nothing)
          readOne (key@(agent, runId), Just row) = do
            let fetch = lookupStepResultTx (unWorkflowId runId) (unWorkflowName agentRunWorkflowName) (fromIntegral row.generation)
            ingest <- fetch "ingest-job"
            let initial = maybe Map.empty (Map.singleton "ingest-job") ingest
            case recordedJob initial of
              Just job | job.agentName == agent -> do
                linked <- forM lifecycleLabels \label -> (label,) <$> fetch label
                let steps = initial <> Map.fromList [(label, value) | (label, Just value) <- linked]
                pure do
                  _ <- outcomeFacts steps
                  _ <- sessionLink steps
                  pure (Just (RunFacts (Map.lookup key receipts) (Just row) steps Nothing Nothing Nothing))
              _ -> pure (Left RunStatusHistoryInvalid)
      result <- Pool.use store.pool do
        before <- headers
        facts <- Tx.transaction Tx.RepeatableRead Tx.Read (traverse readOne (zip keys before))
        after <- headers
        -- A replacement must never inherit the original admission's proof.
        let identity = fmap (\row -> (row.createdAt, row.generation))
        pure (if map identity before == map identity after then facts else unavailable)
      pure (either (const unavailable) id result)

lifecycleLabels :: [Text]
lifecycleLabels = ["open-session", "complete", "lookup-agent", patchSetStepName, patchStepName outcomePatch, "outcome-contract", "run-outcome"]

data FactsRead = PublicStatus | AdmittedIndex

gatherStoredFacts :: FactsRead -> KirokuStore -> AgentName -> WorkflowId -> IO (Either RunStatusFailure (Maybe RunFacts))
gatherStoredFacts source store agent runId = do
  request <- lookupRunRequest store.pool agent runId
  case request of
    Left _ -> pure (Left unavailable)
    Right accepted -> do
      stored <- runStoreIO store do
        instance_ <- lookupInstance agentRunWorkflowName runId
        let lookupAt label = case instance_ of
              Nothing -> pure Nothing
              Just row -> lookupStepResult agentRunWorkflowName runId (fromIntegral row.generation) label
        ingest <- lookupAt "ingest-job"
        let job = recordedJob (maybe Map.empty (Map.singleton "ingest-job") ingest)
            owned = maybe False ((== agent) . (.agentName)) job
            gather extraLabels = do
              linked <- forM ("record" : lifecycleLabels <> extraLabels) \label -> (label,) <$> lookupAt label
              let steps = Map.fromList [(label, value) | (label, Just value) <- ("ingest-job", ingest) : linked]
              evidence <- runTransaction (inspectEvidenceTx runId)
              case outcomeFacts steps >> sessionLink steps of
                Left err -> pure (Left err)
                Right Nothing -> pure (Right (Just (RunFacts accepted instance_ steps Nothing Nothing evidence)))
                Right (Just sid) ->
                  Session.getById shikigamiMemorySpace sid >>= \case
                    Left _ -> pure (Left unavailable)
                    Right session -> pure (Right (Just (RunFacts accepted instance_ steps session Nothing evidence)))
        case source of
          PublicStatus
            | isJust accepted || (isJust instance_ && owned) -> gather []
            | otherwise -> pure (Right Nothing)
          AdmittedIndex
            | isNothing instance_ -> pure (Right Nothing)
            | owned -> gather ["deliver-outputs"]
            | otherwise -> pure (Left RunStatusHistoryInvalid)
      pure (either (const (Left unavailable)) id stored)
  where
    unavailable = RunStatusStoreUnavailable

sessionLink :: Map Text Aeson.Value -> Either RunStatusFailure (Maybe SessionId)
sessionLink steps
  | Just value <- Map.lookup "ingest-job" steps,
    Aeson.Error _ <- (Aeson.fromJSON value :: Aeson.Result RunJob) =
      Left RunStatusHistoryInvalid
  | Just value <- Map.lookup "complete" steps,
    Aeson.Error _ <- (Aeson.fromJSON value :: Aeson.Result (StepResult ())) =
      Left RunStatusHistoryInvalid
  | otherwise = case Map.lookup "open-session" steps of
      Nothing -> Right Nothing
      Just value -> case Aeson.fromJSON value :: Aeson.Result (StepResult Text) of
        Aeson.Success (StepProduced raw) -> either (const (Left RunStatusHistoryInvalid)) (Right . Just) (parseId raw)
        Aeson.Success (StepRefused _) -> Right Nothing
        Aeson.Error _ -> Left RunStatusHistoryInvalid

-- The recorded patch snapshot also identifies a new playbook if both
-- outcome steps are missing. A suspended workflow may still be before them.
outcomeFacts :: Map Text Aeson.Value -> Either RunStatusFailure (Bool, Maybe RunOutcome)
outcomeFacts steps = do
  let readStep :: (FromJSON a) => Text -> Either RunStatusFailure (Maybe a)
      readStep name =
        traverse
          ( \value -> case Aeson.fromJSON value of
              Aeson.Error _ -> Left RunStatusHistoryInvalid
              Aeson.Success result -> Right result
          )
          (Map.lookup name steps)
  patches <- readStep patchSetStepName
  branch <- readStep (patchStepName outcomePatch)
  contract <- readStep @OutcomeContract "outcome-contract"
  outcome <- readStep "run-outcome"
  let enabled = maybe False (elem outcomePatch.unPatchId) (patches :: Maybe [Text])
  when (maybe False (/= enabled) branch) (Left RunStatusHistoryInvalid)
  -- A validatedCommit declaration cannot predate this patch. Preserve the
  -- historical decoder path for every declaration that did predate it.
  let requiresWorkspace = case Map.lookup "lookup-agent" steps of
        Just (Aeson.Object fields) -> KeyMap.member "validatedCommit" fields
        _ -> False
  when (requiresWorkspace && not enabled) (Left RunStatusHistoryInvalid)
  declaration <- if enabled then readStep @(Maybe AgentDecl) "lookup-agent" else pure Nothing
  let expected = case declaration of
        Just (Just AgentDecl {behavior = Playbook {}}) -> Just PlaybookContract
        Just (Just AgentDecl {behavior = Skill {}, validatedCommit = Just _}) -> Just WorkspaceContract
        _ -> Nothing
  when (branch == Just True && isNothing expected) (Left RunStatusHistoryInvalid)
  when (isJust contract && (branch /= Just True || expected /= contract)) (Left RunStatusHistoryInvalid)
  forM_ outcome \result -> case (contract, result.workspace) of
    (Just PlaybookContract, Nothing) -> pure ()
    (Just WorkspaceContract, Just decision) | (fromMaybe Nothing declaration >>= (.validatedCommit)) == Just (map (.rule) decision.checks) -> pure ()
    _ -> Left RunStatusHistoryInvalid
  when (isJust (outcome >>= (.stoppedBy)) && Map.member "complete" steps) (Left RunStatusHistoryInvalid)
  pure (isJust expected, outcome)

recordedJob :: Map Text Aeson.Value -> Maybe RunJob
recordedJob steps =
  Map.lookup "ingest-job" steps >>= \value -> case Aeson.fromJSON value of
    Aeson.Success job -> Just job
    Aeson.Error _ -> Nothing

classifyRun :: AgentName -> WorkflowId -> RunFacts -> RunStatusView
classifyRun agent runId facts =
  RunStatusView
    { runId = unWorkflowId runId,
      agentName = agentNameText agent,
      lifecycle,
      trigger = triggerText . (.triggerKind) <$> recordedJob facts.steps,
      acceptedAt = (.acceptedAt) <$> facts.request,
      startedAt = (.createdAt) <$> facts.instance_,
      completedAt = ((.completedAt) =<< facts.instance_) <|> ((.completedAt) =<< facts.session) <|> terminalDisposition,
      sessionId = (.sessionId) <$> facts.session,
      summary = if lifecycle == Succeeded then Text.take 2000 <$> ((.summary) =<< facts.session) else Nothing,
      failure,
      repositoryEvidence = snd <$> facts.evidence,
      outcome
    }
  where
    (required, outcome) = either (const (True, Nothing)) id (outcomeFacts facts.steps)
    (lifecycle, failure) = case facts.instance_ of
      Just row -> case row.status of
        WfCancelled -> (Cancelled, Nothing)
        WfFailed -> failed WorkflowFailed (fromMaybe "workflow failed" row.lastError)
        WfRunning -> (Running, Nothing)
        WfSuspended -> (Running, Nothing)
        WfCompleted
          | Just result <- outcome,
            Just cause <- result.stoppedBy ->
              if isJust result.workspace then failed TaskFailed "workspace completion requirements were not met" else failed TaskFailed ("playbook stopped (" <> stopCauseText cause <> ")" <> maybe "" (" at " <>) result.stoppingStep)
          | required && isNothing outcome && completedSuccessfully -> failed OutcomeMissing "required run outcome is missing"
          | otherwise ->
              if completedSuccessfully
                then (Succeeded, Nothing)
                else failed BehaviorFailed (fromMaybe "run completed without a successful session" behaviorReason)
      Nothing -> case facts.request of
        Just row | row.disposition == RunDeadLettered -> failed DeadLettered (fromMaybe "run job dead-lettered" row.dispositionDetail)
        _ -> case facts.skip of
          Just skip -> failed Refused skip.reason
          Nothing -> (Accepted, Nothing)
    failed kind reason = (Failed, Just (RunFailure kind (boundedBehaviorDetail reason)))
    completedSuccessfully = case Map.lookup "complete" facts.steps of
      Just value -> case Aeson.fromJSON value :: Aeson.Result (StepResult ()) of Aeson.Success (StepProduced ()) -> True; _ -> False
      Nothing -> False
    behaviorReason =
      (fst =<< facts.evidence)
        <|> ((.errorMessage) =<< facts.session)
        <|> listToMaybe
          [reason | name <- ["open-session", "record", "complete"], Just value <- [Map.lookup name facts.steps], Aeson.Success (StepRefused reason) <- [Aeson.fromJSON value :: Aeson.Result (StepResult ())]]
        <|> ((.lastError) =<< facts.instance_)
    terminalDisposition = case facts.request of
      Just row | row.disposition == RunDeadLettered -> row.dispositionAt
      _ -> Nothing

deriveRunStatus :: KirokuStore -> AgentName -> WorkflowId -> IO (Either RunStatusFailure (Maybe RunStatusView))
deriveRunStatus store agent runId = fmap (fmap (classifyRun agent runId)) <$> gatherRunFacts store agent runId

lifecycleText :: RunLifecycle -> Text
lifecycleText = \case Accepted -> "accepted"; Running -> "running"; Succeeded -> "succeeded"; Failed -> "failed"; Cancelled -> "cancelled"

failureKindText :: RunFailureKind -> Text
failureKindText = \case Refused -> "refused"; DeadLettered -> "dead_lettered"; BehaviorFailed -> "behavior_failed"; WorkflowFailed -> "workflow_failed"; TaskFailed -> "task_failed"; OutcomeMissing -> "outcome_missing"

triggerText :: TriggerKind -> Text
triggerText = \case TriggeredByEvent -> "event"; TriggeredByStream -> "stream"; TriggeredBySchedule -> "schedule"; TriggeredByDelegation -> "delegation"; TriggeredByOperator -> "operator"
