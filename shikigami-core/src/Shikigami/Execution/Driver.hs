{-# LANGUAGE DataKinds #-}

-- | A bounded generation decides/submits work; the queue executor performs IO
-- outside the workflow lease. Durable rows, rather than a replay-local counter,
-- determine which operation and actual attempt may run next.
module Shikigami.Execution.Driver
  ( ExecutionStart (..),
    ExecutionSeed (..),
    ExecutionDriverResult (..),
    ExecutionAction (..),
    executionWorkflow,
    workerExecutionWorkflow,
    recoverSummaries,
    executionRegistry,
    requestExecution,
    advanceExecution,
  )
where

import Control.Exception qualified as Exception
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Generics.Labels ()
import Data.List (find)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Text qualified as Text
import Data.Time (diffUTCTime)
import Effectful (Eff, IOE, runEff, (:>))
import Effectful.Error.Static (Error, runErrorNoCallStack, throwError, tryError)
import Effectful.Exception (throwIO)
import Hasql.Transaction (Transaction)
import Keiro.Workflow (StepName (..), Workflow, WorkflowJournalEvent (..), appendJournalEntry, continueAsNew, currentRunGeneration, restoreSeed, step)
import Keiro.Workflow.Awakeable (cancelAwakeable)
import Keiro.Workflow.Child (awaitChild)
import Keiro.Workflow.Resume (WorkflowDef (..), WorkflowRegistry)
import Kioku.Id (SessionId)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (ApprovalDecision (..), ApprovalRequest (..), configuredApprovalChannel)
import Shikigami.Agent.Approval.Workflow qualified as Approval
import Shikigami.Agent.Name (agentNameFromNonEmpty)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.Agent.Run.Key (runKeyWithPrefix)
import Shikigami.Agent.RunJob (RunRouteKind (ExecutionOperationRoute))
import Shikigami.App (AppEffects)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Duration (remainingDuration)
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Executor (ExecutionRuntime (..), modelContext, runExecutionStore)
import Shikigami.Execution.Identity (newAttemptId)
import Shikigami.Execution.Policy
import Shikigami.Execution.Policy.Limits (policyNumber)
import Shikigami.Execution.Progress (modelTurnLimitReached, repairLimitReached)
import Shikigami.Execution.Resources (Admission (Accepted), AttemptRequest (..), Cancellation (StopWork), Envelope (..), Root (..))
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.SelectionRuntime (checkPinnedBounds, preparePinnedExecutionCall, supportsBackground)
import Shikigami.Execution.Store qualified as Store
import Shikigami.Execution.Timer (armObservation, armSummaryObservation)
import Shikigami.Execution.ToolPosition
import Shikigami.Execution.Transcript
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as Generated
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude hiding ((.=))
import Shikigami.Trigger.Enqueue (addressedRunJob, enqueueRunJobTx)
import Shikigami.Workflow.ChildAdmission (spawnChild)

newtype ExecutionStart = ExecutionStart {executionId :: ExecutionId}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

newtype ExecutionSeed = ExecutionSeed {start :: Maybe ExecutionStart}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ExecutionDriverResult = ExecutionDriverResult
  { executionId :: !ExecutionId,
    phase :: !ExecutionPhase,
    result :: !(Maybe PayloadRef),
    failure :: !(Maybe ExecutionError)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ExecutionAction
  = ExecutionDone !ExecutionDriverResult
  | ObserveExecution !Attempt.JobReference
  | AwaitSummary !Attempt.JobReference !UTCTime
  | ReviewTool !SessionId !(ExecutionCoordinate "tool-name") !PermissionBinding
  | RotateExecution
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

executionRegistry :: ExecutionRuntime -> WorkflowRegistry AppEffects
executionRegistry runtime = Map.singleton Generated.workflowName (WorkflowDef \_ -> workerExecutionWorkflow runtime Nothing)

requestExecution :: (Workflow :> es, Store :> es, IOE :> es) => ExecutionRuntime -> ExecutionStart -> Eff es ExecutionDriverResult
requestExecution _runtime start = do
  let workflowId = executionWorkflowId start.executionId
  child <- spawnChild Generated.workflowName workflowId (pure (ExecutionDriverResult start.executionId Failed Nothing (Just ExecutionMissing)))
  now <- liftIO getCurrentTime
  appendJournalEntry Generated.workflowName workflowId (StepRecorded "ingest-execution" (toJSON start) now)
  awaitChild child

executionWorkflow :: ExecutionRuntime -> Maybe ExecutionStart -> Eff (Workflow : AppEffects) ExecutionDriverResult
executionWorkflow = runDriver False

workerExecutionWorkflow :: ExecutionRuntime -> Maybe ExecutionStart -> Eff (Workflow : AppEffects) ExecutionDriverResult
workerExecutionWorkflow = runDriver True

runDriver :: Bool -> ExecutionRuntime -> Maybe ExecutionStart -> Eff (Workflow : AppEffects) ExecutionDriverResult
runDriver worker runtime initial = do
  seed <- restoreSeed (ExecutionSeed Nothing)
  start <- step (StepName "ingest-execution") (maybe (throwIO (userError "execution resumed without its admitted start")) pure (seed.start <|> initial))
  (token, awaitObservation) <- Generated.allocateDeclaredAwait Generated.observationAwait
  generationNumber <- currentRunGeneration
  generation <- either (throwIO . userError . Text.unpack) pure (parseExecutionGeneration generationNumber)
  let wake = Attempt.ExecutionWake token generation
  action <- step (StepName "advance-execution") (liftIO (advanceDriver worker runtime start wake) >>= require)
  case action of
    ExecutionDone result -> void (cancelAwakeable token) >> pure result
    RotateExecution -> void (cancelAwakeable token) >> continueAsNew (ExecutionSeed (Just start))
    AwaitSummary reference deadline -> do
      armSummaryObservation deadline wake reference
      _ <- awaitObservation :: Eff (Workflow : AppEffects) Attempt.JobReference
      continueAsNew (ExecutionSeed (Just start))
    ObserveExecution reference -> do
      armObservation wake reference
      _ <- awaitObservation :: Eff (Workflow : AppEffects) Attempt.JobReference
      continueAsNew (ExecutionSeed (Just start))
    ReviewTool session tool permission -> do
      void (cancelAwakeable token)
      now <- liftIO getCurrentTime
      decision <-
        Approval.requestToolApproval
          (executionCoordinateText tool)
          permission.expiresAt
          permission.reviewRequestId
          session
          (ApprovalRequest ("Allow tool " <> executionCoordinateText tool <> "?") (Aeson.object ["executionId" .= start.executionId, "fingerprint" .= permission.fingerprint, "scopeDigest" .= permission.scopeDigest]) configuredApprovalChannel)
          (remainingDuration (diffUTCTime permission.expiresAt now))
      _ <- step (StepName "resolve-tool-permission") do
        metadata <- liftIO (runExecutionStore runtime (Store.inspectExecution start.executionId)) >>= require
        (state, binding, _) <- maybe (throwIO (userError "execution disappeared during permission review")) pure metadata
        operation <- maybe (throwIO (userError "permission operation disappeared")) pure state.activeOperation
        resolvedAt <- liftIO getCurrentTime
        let resolution =
              if resolvedAt >= permission.expiresAt
                then TimedOut
                else case decision of
                  Approval.ApprovalResolved value -> value
                  Approval.ApprovalNotificationFailed _ -> Rejected "permission notification failed"
        liftIO (runExecutionStore runtime (Store.resolveOperationControlPermission binding.identity start.executionId state.revision operation permission.reviewRequestId resolution)) >>= require
      continueAsNew (ExecutionSeed (Just start))
  where
    require :: Either ExecutionError a -> Eff (Workflow : AppEffects) a
    require = either (throwIO . userError . show) pure

type DecisionEffects = '[Error ExecutionError, IOE]

checked :: IO (Either ExecutionError a) -> Eff DecisionEffects a
checked action = liftIO action >>= either throwError pure

advanceExecution :: ExecutionRuntime -> ExecutionStart -> Attempt.ExecutionWake -> IO (Either ExecutionError ExecutionAction)
advanceExecution = advanceDriver False

advanceDriver :: Bool -> ExecutionRuntime -> ExecutionStart -> Attempt.ExecutionWake -> IO (Either ExecutionError ExecutionAction)
advanceDriver worker runtime start wake = do
  decision <- runEff (runErrorNoCallStack (decide worker runtime start wake))
  case decision of
    Left err | err `notElem` [ExecutionRevisionConflict, ExecutionStorageUnavailable, ProjectionUnavailable] -> do
      metadata <- runExecutionStore runtime (Store.inspectExecution start.executionId)
      case metadata of
        Right (Just (state, binding, _)) | state.phase `elem` [Active, Parked] -> do
          stopped <- runExecutionStore runtime (Store.stopExecution binding.identity start.executionId state.revision StopAsFailure err)
          case stopped of
            Right _ -> pure (Right RotateExecution)
            Left UnresolvedOperation -> pure decision
            Left failure -> pure (Left failure)
        _ -> pure decision
    _ -> pure decision

decide :: Bool -> ExecutionRuntime -> ExecutionStart -> Attempt.ExecutionWake -> Eff DecisionEffects ExecutionAction
decide worker runtime start wake = do
  (state, binding, _) <- metadata
  if state.phase `elem` [Succeeded, Failed, Cancelled]
    then pure (ExecutionDone (ExecutionDriverResult start.executionId state.phase state.result state.failure))
    else do
      now <- liftIO getCurrentTime
      root <- traverse (\rootId -> checked (owned (Roots.inspectRoot rootId <&> either (const (Left (ResourceAdmissionRefused "execution root unavailable"))) Right))) binding.rootId
      let stopped = maybe False (\state -> state.cancelled == StopWork) root
          cutoff = maybe False (\value -> now >= value.envelope.cutoff) root
      stoppedResult <-
        if stopped || cutoff
          then do
            result <- liftIO (owned (Store.stopExecution binding.identity start.executionId state.revision (if stopped then StopAsCancelled else StopAsFailure) (ExecutionPolicyRefused (if stopped then "execution root cancelled" else "execution cutoff reached"))))
            case result of
              Right _ -> pure True
              Left UnresolvedOperation -> case state.activeOperation of
                Nothing -> pure False
                Just operationId -> do
                  attempts <- checked (owned (Store.inspectOperationAttempts operationId))
                  case find (\attempt -> attempt.phase `elem` [Attempt.AwaitingDispatch, Attempt.Claimed]) attempts of
                    Nothing -> pure False
                    Just attempt -> do
                      _ <- checked (owned (Store.refuseUndispatchedExecutionAttempt binding.identity state.revision (Attempt.JobReference V1 start.executionId operationId attempt.request.attemptId)))
                      pure True
              Left err -> throwError err
          else pure False
      if stoppedResult
        then pure RotateExecution
        else do
          when (state.phase `elem` [Active, Unresolved]) do
            _ <- checked (owned (Store.refreshExecutionControlWake binding.identity start.executionId state.revision wake))
            pure ()
          (current, _, _) <- metadata
          case current.activeOperation of
            Just operationId -> do
              operation <- checked (owned (Store.inspectOperation operationId)) >>= maybe (throwError OperationMissing) pure
              attempts <- checked (owned (Store.inspectOperationAttempts operationId))
              case find Attempt.logicalAttempt attempts of
                Just attempt -> observe binding.identity current attempt
                Nothing -> do
                  (access, snapshot, fresh) <- replay binding.identity
                  authority <- liftIO (runtime.authorize snapshot)
                  either (const (throwError (ExecutionPolicyRefused "fresh execution authority refused"))) pure authority
                  if fresh.phase == Parked then permissionAction snapshot operation else submit Nothing access snapshot fresh operation
            Nothing -> do
              (access, snapshot, fresh) <- replay binding.identity
              authority <- liftIO (runtime.authorize snapshot)
              either (const (throwError (ExecutionPolicyRefused "fresh execution authority refused"))) pure authority
              case fresh.next of
                NeedValidation ref -> do
                  outcome <- checked (owned (Store.readReplayPayload @OperationOutcome access "operation-outcome" ref))
                  case outcome of
                    DecisionReturned decision -> checked (owned (Store.finishExecution access fresh.revision (toJSON decision))) >> pure RotateExecution
                    ModelReturned assistant _ -> do
                      (repair, verdict) <- checked (owned (Store.proposeCompletion access ref))
                      case repair of
                        Nothing -> do
                          value <- either throwError pure (validateTerminalOutput snapshot.policy assistant)
                          checked (owned (Store.finishProposedExecution verdict access fresh.revision value)) >> pure RotateExecution
                        Just pending
                          | not (repairLimitReached fresh.repairs snapshot.policy.outputRepairs || modelTurnLimitReached fresh.modelTurns snapshot.policy.maxModelTurns) -> admitModel access snapshot fresh repair
                          | isJust snapshot.completion -> throwError (ExecutionTaskFailed ref (Store.repairDigest pending))
                          | otherwise -> throwError ExecutionOutputInvalid
                    _ -> throwError ExecutionOutputInvalid
                NeedModel -> admitModel access snapshot fresh Nothing
                NeedTool ref position -> do
                  outcome <- checked (owned (Store.readReplayPayload @OperationOutcome access "operation-outcome" ref))
                  assistant <- case outcome of ModelReturned value _ -> pure value; _ -> throwError CorruptReplay
                  offered <- checked (owned (Store.producingBindings access ref))
                  admission <- either throwError pure (validateToolInvocation snapshot.policy snapshot.toolBindings offered assistant position)
                  let binding = case admission of ToolAdmitted value -> value; ToolNeedsPermission value -> value
                  invocation <- maybe (throwError OperationConflict) pure (listToMaybe (drop (toolPositionNumber position) (toolInvocations assistant)))
                  let input = ToolOperationInput ref position invocation binding
                      spec = OperationSpec (operationIdFor start.executionId fresh.cursor) ToolOperation binding.recovery binding.name (policyDigest snapshot) (toolScopeDigest binding) (Just position)
                  _ <- checked (owned (Store.acceptOperation access fresh.revision spec (toJSON input)))
                  pure RotateExecution
                WorkFinished -> throwError (ExecutionPolicyRefused "accepted operation refused further execution")
  where
    owned :: Eff AppEffects (Either ExecutionError a) -> IO (Either ExecutionError a)
    owned = runExecutionStore runtime
    metadata = checked (owned (Store.inspectExecution start.executionId)) >>= maybe (throwError ExecutionMissing) pure
    replay identity = do
      access <- checked (owned (Store.authorizeReplay start.executionId identity (runtime.replayAuthority identity)))
      (snapshot, state) <- checked (owned (Store.loadExecution access))
      pure (access, snapshot, state)
    observe identity state attempt = do
      let reference = Attempt.JobReference V1 start.executionId attempt.operationId attempt.request.attemptId
      now <- liftIO getCurrentTime
      case attempt.phase of
        Attempt.AttemptUncertain ->
          if isJust attempt.lateReceipt
            then do
              _ <- checked (owned (Store.reconcileExecutionControlAttempt identity start.executionId state.revision attempt.request.attemptId))
              pure RotateExecution
            else recover reference identity attempt
        Attempt.DispatchStarted | maybe False (now >=) attempt.expiresAt -> do
          _ <- checked (owned (Store.markExpiredExecutionAttemptUncertain identity state.revision reference))
          pure RotateExecution
        Attempt.AttemptCommitted -> pure RotateExecution
        _ -> do
          -- At-least-once repair of a missing/expired queue delivery keeps the
          -- admitted actual attempt; executor claim/start supplies deduplication.
          when (attempt.phase == Attempt.AwaitingDispatch || maybe False (now >=) attempt.expiresAt) do
            (_, binding, _) <- metadata
            checked (owned (Right <$> runTransaction (enqueue now binding.identity (agentNameFromNonEmpty ('e' :| "xecution")) reference)))
          pure (ObserveExecution reference)
    recover reference identity attempt = do
      proposed <- tryError @ExecutionError do
        (access, snapshot, state) <- replay identity
        operation <- checked (owned (Store.inspectOperation attempt.operationId)) >>= maybe (throwError OperationMissing) pure
        unless (operation.specification.recovery `elem` [RepeatableObservation, IdempotentEffect] && policyNumber snapshot.policy.recoveryAttempts > 0) (throwError UnresolvedOperation)
        authority <- liftIO (runtime.authorize snapshot)
        either (const (throwError (ExecutionPolicyRefused "fresh recovery authority refused"))) pure authority
        submit (Just attempt.request.attemptId) access snapshot state operation
      case proposed of
        Right action -> pure action
        Left (_, err) | err `elem` [ExecutionStorageUnavailable, ProjectionUnavailable, ExecutionRevisionConflict] -> throwError err
        -- Refused recovery preserves the original unknown effect and hold.
        -- Observation remains available for a later real receipt or authority.
        Left _ -> pure (ObserveExecution reference)
    permissionAction snapshot operation = case operation.permission of
      Just permission -> pure (ReviewTool snapshot.sessionId operation.specification.name permission)
      Nothing -> throwError OperationConflict
    admitModel access snapshot state repair = do
      selection <-
        if isNothing repair && isJust snapshot.policy.backgroundSummary
          then checked (owned (Store.proposeSummary access state.revision wake))
          else pure Nothing
      case selection of
        Just (Left (ref, deadline)) -> pure (AwaitSummary ref deadline)
        choice -> do
          (acceptedKind, input) <- case choice of
            Just (Right candidate) -> pure (ModelTurn, candidate)
            _ -> do
              (source, predecessor, summary) <- checked (owned (Store.loadModelReplayWindow access))
              either throwError pure (prepareSnapshotInput snapshot repair source predecessor summary)
          let spec = OperationSpec (operationIdFor start.executionId state.cursor) acceptedKind RepeatableObservation (executionCoordinate (if acceptedKind == ModelSummary then "summary" else "model")) (policyDigest snapshot) (executionDigestFor "shikigami.execution-model-scope/1" (toJSON snapshot.selection)) Nothing
          accepted <- liftIO (owned (Store.acceptOperation access state.revision spec (toJSON input)))
          case accepted of
            Left OperationConflict -> do
              (current, _, _) <- metadata
              when (state.revision == current.revision) (throwError OperationConflict)
            Left ExecutionRevisionConflict -> pure ()
            Left err -> throwError err
            Right _ -> pure ()
          pure RotateExecution
    submit retired access snapshot state operation
      | operation.specification.kind == ToolOperation && operation.specification.name `elem` snapshot.policy.humanTools && isNothing operation.permission = do
          permission <- checked (owned (Store.parkOperationPermission access state.revision operation.specification.operationId))
          pure (ReviewTool snapshot.sessionId operation.specification.name permission)
      | otherwise = do
          attemptId <- liftIO newAttemptId
          (request, prepared) <-
            if operation.specification.kind == TypedDecision
              then pure (Store.decisionAttemptRequest attemptId operation.specification.operationId, Nothing)
              else
                if operation.specification.kind == ToolOperation
                  then do
                    input <- checked (owned (Store.readReplayPayload @ToolOperationInput access "operation-input" operation.input))
                    pure (Store.toolAttemptRequest attemptId operation.specification.operationId input.binding, Nothing)
                  else do
                    input <- checked (owned (Store.readReplayPayload @ModelOperationInput access "operation-input" operation.input))
                    either throwError pure (checkPinnedBounds (runtime.selectionRuntime snapshot) snapshot.selection snapshot.inputBounds)
                    context <- either throwError pure (modelContext snapshot operation input)
                    result <- liftIO (preparePinnedExecutionCall (runtime.selectionRuntime snapshot) snapshot.selection operation.specification.operationId attemptId context (requestedOutput input))
                    (request, prepared) <- either (throwError . ExecutionPolicyRefused) pure result
                    pure (request, Just prepared)
          now <- liftIO getCurrentTime
          (admission, accepted) <- checked (owned ((case retired of Nothing -> Store.submitExecutionAttemptWith; Just old -> \permit revision -> Store.recoverExecutionAttemptWith permit revision old) access state.revision (Attempt.AttemptSubmission request prepared wake) (enqueue now snapshot.identity snapshot.agent)))
          let reference = Attempt.JobReference V1 start.executionId accepted.operationId accepted.request.attemptId
          when (worker && admission == Accepted && isNothing retired && operation.specification.kind == ModelTurn && isJust snapshot.policy.backgroundSummary) do
            -- Optional work cannot undo or change observation of the
            -- already committed foreground reference.
            liftIO (Exception.catchJust synchronous (launch access snapshot operation reference) (const (pure ())))
          pure (ObserveExecution reference)
    synchronous exception = case Exception.fromException exception :: Maybe Exception.SomeAsyncException of
      Just _ -> Nothing
      Nothing -> Just (exception :: Exception.SomeException)
    launch access snapshot operation reference = do
      let selected = runtime.selectionRuntime snapshot
      when (supportsBackground selected snapshot.selection) do
        original <- owned (Store.readReplayPayload @ModelOperationInput access "operation-input" operation.input)
        let proposal = do
              planned <- original >>= earlySummary snapshot
              input <- maybe (Left UnsupportedReplay) Right planned
              logical <- Store.candidateOperation operation input
              context <- modelContext snapshot logical input
              pure (input, logical, context)
        forM_ proposal \(input, logical, context) -> do
          attempt <- newAttemptId
          now <- getCurrentTime
          prepared <- preparePinnedExecutionCall selected snapshot.selection logical.specification.operationId attempt context (requestedOutput input)
          forM_ prepared \(request, modelCall) ->
            void (owned (Store.submitCandidate access reference input request modelCall (enqueueSummary now snapshot.identity)))
    enqueue now identity agent reference = void (enqueueRunJobTx (addressedRunJob now identity agent ExecutionOperationRoute (toJSON reference) (runKeyWithPrefix ('e' :| "xecution:") (versionedDigest "shikigami.execution-job/1" (toJSON reference)))))
    policyDigest snapshot = executionDigestFor "shikigami.harness-policy/1" (toJSON snapshot.policy)

-- Each recovery publication has its own delivery key and the very same
-- opaque reference. Identity and dispatch deduplication belong to the store.
enqueueSummary :: UTCTime -> AgentIdentity -> Attempt.CandidateReference -> Transaction ()
enqueueSummary now identity ref = void (enqueueRunJobTx (addressedRunJob now identity (agentNameFromNonEmpty ('s' :| "ummary")) ExecutionOperationRoute (toJSON ref) (runKeyWithPrefix ('s' :| "ummary:") (versionedDigest "shikigami.summary-delivery/1" (toJSON (now, ref))))))

recoverSummaries :: ExecutionRuntime -> IO (Either ExecutionError ())
recoverSummaries runtime = runExecutionStore runtime (Store.recoverCandidates enqueueSummary)
