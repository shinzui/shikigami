{-# LANGUAGE DataKinds #-}
{-# LANGUAGE RankNTypes #-}

-- | One queue delivery observes or executes an already prepared attempt.
-- Claims and dispatch-start are conditional database facts; queue visibility
-- and process ownership never substitute for those facts.
module Shikigami.Execution.Executor
  ( ExecutionRuntime (..),
    BoundTool (..),
    ExecutorResult (..),
    executeAcceptedAttempt,
    executeCandidate,
    executeAcceptedAttemptWithDecision,
    runExecutionStore,
    modelContext,
  )
where

import Baikai.Context qualified as Context
import Baikai.Provider.Registry (newProviderRegistryFrom)
import Baikai.Response (Response (..))
import Baikai.StopReason (StopReason (ToolUse))
import Control.Exception qualified as Exception
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Bifunctor (first)
import Data.ByteString.Lazy qualified as Lazy
import Data.Generics.Labels ()
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List (find)
import Data.Text.Encoding qualified as Text
import Data.Time (diffUTCTime)
import Data.UUID.V4 qualified as UUID
import Data.Vector qualified as Vector
import Effectful (Eff, runEff)
import Effectful.Error.Static (runErrorNoCallStack)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Behavior.Compatibility (validateResponseRequest)
import Shikigami.Behavior.Run (BehaviorEnv (..), completeBehaviorRequest)
import Shikigami.Decision.Contract (DecisionOutcome, versionedDigest)
import Shikigami.Duration
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Claim
import Shikigami.Execution.Identity (OperationId, operationIdText)
import Shikigami.Execution.Instance (withExecutorInstance)
import Shikigami.Execution.Policy
import Shikigami.Execution.Policy.Limits (policyNumber)
import Shikigami.Execution.Resources (Admission (..), AttemptRequest (..))
import Shikigami.Execution.ResultPage qualified as Page
import Shikigami.Execution.Runner qualified as Runner
import Shikigami.Execution.SelectionRuntime
import Shikigami.Execution.SelectionRuntime qualified as SelectionRuntime
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Store qualified as Store
import Shikigami.Execution.ToolMenu qualified as Menu
import Shikigami.Execution.ToolPosition
import Shikigami.Execution.Transcript
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude
import Shikumi.Error (ShikumiError)
import Shikumi.LLM (runLLMWith)
import Shikumi.Tool (SomeTool, renderToolError, runErasedOutput, someToolName, someToolSchema)
import System.Timeout (timeout)

data BoundTool
  = BoundTool {binding :: !ToolBinding, tool :: !SomeTool}
  | GuardedTool
      { binding :: !ToolBinding,
        tool :: !SomeTool,
        captures :: !Bool,
        consumeRefusal :: !(IO (Maybe (Runner.DispatchContext, ToolBinding)))
      }
  | ReaderTool
      { binding :: !ToolBinding,
        tool :: !SomeTool,
        authorizeRead :: !(ToolBinding -> IO Bool)
      }

data ExecutionRuntime = ExecutionRuntime
  { appEnv :: !AppEnv,
    replayAuthority :: !(AgentIdentity -> IO (Either Text ())),
    authorize :: !(ExecutionSnapshot -> IO (Either Text ())),
    selectionRuntime :: !(ExecutionSnapshot -> SelectionRuntime),
    withTools :: !(forall a. ExecutionSnapshot -> Runner.DispatchContext -> Maybe (ExecutionCoordinate "tool-name") -> ([BoundTool] -> IO a) -> IO (Either ExecutionError a)),
    timeoutSeconds :: !(Duration "agent-run")
  }

data ExecutorResult = ExecutorDone | ExecutorDeferred | ExecutorRetry | ExecutorWait !(Duration "executor-wait") | ExecutorInvalidReference
  deriving stock (Eq, Show)

runExecutionStore :: ExecutionRuntime -> Eff AppEffects (Either ExecutionError a) -> IO (Either ExecutionError a)
runExecutionStore env action = runAppIO env.appEnv action <&> either (const (Left ExecutionStorageUnavailable)) id

executeAcceptedAttempt :: ExecutionRuntime -> AgentIdentity -> Attempt.JobReference -> IO (Either ExecutionError ExecutorResult)
executeAcceptedAttempt = executeAcceptedAttemptWithDecision (\_ _ _ -> pure (Left (ExecutionPolicyRefused "typed decision executor is unavailable")))

-- | The typed runner receives the complete pinned work and an exact live claim
-- check. Long provider work runs outside transactions and workflow advances.
executeAcceptedAttemptWithDecision :: (ExecutionSnapshot -> DecisionWork -> IO (Either Text ()) -> IO (Either ExecutionError DecisionOutcome)) -> ExecutionRuntime -> AgentIdentity -> Attempt.JobReference -> IO (Either ExecutionError ExecutorResult)
executeAcceptedAttemptWithDecision runDecision env@ExecutionRuntime {withTools} identity reference = do
  now <- getCurrentTime
  metadata <- runExecutionStore env (Store.inspectExecution reference.executionId)
  attempt <- runExecutionStore env (Store.inspectExecutionAttempt reference.attemptId)
  case (metadata, attempt) of
    (Right (Just (state, binding, _)), Right (Just current))
      | binding.identity /= identity -> pure (Right ExecutorInvalidReference)
      | current.executionId /= reference.executionId || current.operationId /= reference.operationId || reference.format /= V1 -> pure (Right ExecutorInvalidReference)
      | current.phase `elem` [Attempt.AttemptCommitted, Attempt.AttemptAbandoned, Attempt.AttemptUncertain, Attempt.AttemptSuperseded] -> publish
      | current.phase == Attempt.DispatchStarted ->
          if maybe False (now >=) current.expiresAt
            then runExecutionStore env (Store.markExpiredExecutionAttemptUncertain identity state.revision reference) >>= \case Right _ -> publish; Left err -> pure (Left err)
            else waitFor current.expiresAt
      | otherwise -> do
          access <- runExecutionStore env (Store.authorizeReplay reference.executionId identity (env.replayAuthority identity))
          case access of
            Left ReplayReadRefused | current.phase `elem` [Attempt.AwaitingDispatch, Attempt.Claimed] -> do
              refused <- runExecutionStore env (Store.refuseUndispatchedExecutionAttempt identity state.revision reference)
              case refused of Right _ -> publish; Left err -> pure (Left err)
            Left err -> pure (Left err)
            Right permit -> do
              loaded <- runExecutionStore env (Store.loadExecution permit)
              case loaded of
                Left err -> pure (Left err)
                Right (snapshot, freshState) -> do
                  owner <- claimOwnerFor <$> UUID.nextRandom
                  -- The claim and its run hold this process's instance lock, so a
                  -- crash frees the permit for reclamation (ADR 0132). Without an
                  -- instance the claim still proceeds and only settlement releases it.
                  withExecutorInstance (env.appEnv.connectionSettings ^. #connString) \claimant -> do
                    let acquire revision = owned (Store.claimExecutionAttemptAs claimant permit revision reference owner (max 1 (min 3500 (floor (durationTime env.timeoutSeconds))) + 30))
                    -- The optional debit may have won the submission race.
                    -- Reuse the exact delivery and owner on the newer revision.
                    claim <-
                      acquire freshState.revision >>= \case
                        Left ExecutionRevisionConflict -> currentState permit >>= either (pure . Left) (acquire . (.revision) . snd)
                        result -> pure result
                    case claim of
                      Right Attempt.AttemptFinished -> publish
                      Right Attempt.AttemptBusy -> waitFor current.expiresAt
                      Right Attempt.AttemptNeedsReconciliation -> case current.owner of
                        Nothing -> pure (Left AttemptClaimLost)
                        Just formerOwner -> do
                          let oldClaim = Attempt.AttemptClaim reference formerOwner current.generation
                          result <- runExecutionStore env (Store.markExecutionAttemptUncertain permit freshState.revision oldClaim)
                          case result of Right _ -> publish; Left err -> pure (Left err)
                      -- The accepted driver owns the retained ticket and bounded timer
                      -- repair. Capacity pressure is not a failed provider delivery.
                      Left ExecutionCapacityUnavailable -> pure (Right ExecutorDeferred)
                      Left ResourceAdmissionRefused {} -> owned (Store.refuseUndispatchedExecutionAttempt identity freshState.revision reference) >>= \case Right _ -> publish; Left err -> pure (Left err)
                      Left err -> pure (Left err)
                      Right (Attempt.ClaimGranted lease) -> runClaim permit snapshot lease
    (Left err, _) -> pure (Left err)
    (_, Left err) -> pure (Left err)
    _ -> pure (Right ExecutorInvalidReference)
  where
    waitFor expiry = do
      now <- getCurrentTime
      let seconds = maybe 60 (\deadline -> max 1 (min 3600 (ceiling (diffUTCTime deadline now) + 1))) expiry
      pure (first ExecutionPolicyRefused (ExecutorWait <$> parseDuration (fromIntegral seconds)))
    owned :: Eff AppEffects (Either ExecutionError a) -> IO (Either ExecutionError a)
    owned = runExecutionStore env
    publish = owned (Store.publishExecutionWake reference) <&> fmap (const ExecutorDone)
    currentState _access = owned (Store.inspectExecution reference.executionId) <&> (>>= maybe (Left ExecutionMissing) (\(state, binding, _) -> Right (binding, state)))
    runClaim access snapshot lease = do
      fresh <- env.authorize snapshot
      before <- currentState access
      case (fresh, before) of
        (Left _, Right (_, state)) -> owned (Store.abandonExecutionAttempt access state.revision reference) >>= \case Right _ -> publish; Left err -> pure (Left err)
        (_, Left err) -> pure (Left err)
        (Right (), Right (_, state)) -> do
          started <- owned (Store.startExecutionAttempt access state.revision lease)
          case started of
            Right AlreadyAccepted -> pure (Right ExecutorRetry)
            Left ResourceAdmissionRefused {} -> owned (Store.abandonExecutionAttempt access state.revision reference) >>= \case Right _ -> publish; Left err -> pure (Left err)
            Left ExecutionPolicyRefused {} -> owned (Store.abandonExecutionAttempt access state.revision reference) >>= \case Right _ -> publish; Left err -> pure (Left err)
            Left err -> pure (Left err)
            Right Accepted -> runStarted access snapshot lease
    runStarted access snapshot lease = do
      result <-
        Exception.finally
          ( Exception.mask \restore -> do
              dispatched <- Exception.try @Exception.SomeException (restore (timeout (max 1 (min 3500 (floor (durationTime env.timeoutSeconds))) * 1000000) (dispatch access snapshot lease)))
              result <- case dispatched of
                Right (Just value) -> pure value
                _ -> markUnknown access lease
              case dispatched of
                Left exception | Just (_ :: Exception.SomeAsyncException) <- Exception.fromException exception -> Exception.throwIO exception
                _ -> pure result
          )
          (void (owned (Store.releaseStoppedExecutionAttempt lease)))
      case result of Right () -> publish; Left err -> pure (Left err)

    markUnknown access lease =
      currentState access >>= \case
        Right (_, state) -> do
          result <- owned (Store.inspectExecutionAttempt reference.attemptId)
          case result of
            Right (Just current) | current.phase `elem` [Attempt.AttemptCommitted, Attempt.AttemptUncertain, Attempt.AttemptSuperseded] -> pure (Right ())
            Right _ -> owned (Store.markExecutionAttemptUncertain access state.revision lease) <&> fmap (const ())
            Left err -> pure (Left err)
        Left err -> pure (Left err)
    commit access lease result =
      currentState access >>= \case
        Left err -> pure (Left err)
        Right (_, state) ->
          owned (Store.completeExecutionAttempt access state.revision lease result) >>= \case
            Right _ -> pure (Right ())
            Left AttemptClaimLost -> do
              unknown <- markUnknown access lease
              case unknown of
                Left err -> pure (Left err)
                Right () ->
                  currentState access >>= \case
                    Left err -> pure (Left err)
                    Right (_, pending) -> owned (Store.recordLateExecutionReceipt access pending.revision lease result) <&> fmap (const ())
            Left err -> pure (Left err)
    dispatch access snapshot lease =
      owned (Store.inspectOperation reference.operationId) >>= \case
        Left err -> pure (Left err)
        Right Nothing -> pure (Left OperationMissing)
        Right (Just operation) -> case operation.specification.kind of
          TypedDecision -> do
            loaded <- owned (Store.readReplayPayload @DecisionWork access "operation-input" operation.input)
            case loaded of
              Left err -> pure (Left err)
              Right work ->
                runDecision snapshot work (dispatchAuthority access snapshot lease) >>= \case
                  Left _ -> denied access lease "typed decision execution refused"
                  Right decision -> do
                    let outcome = DecisionReturned decision
                    ref <- either (Exception.throwIO . userError . show) pure (Store.outcomeReference outcome)
                    commit access lease (Attempt.AttemptResult outcome (NeedValidation ref) Nothing)
          ToolOperation -> dispatchTool access snapshot lease operation
          _ -> dispatchModel access snapshot lease operation
    dispatchModel access snapshot lease operation = do
      input <- owned (Store.readReplayPayload @ModelOperationInput access "operation-input" operation.input)
      attempt <- owned (Store.inspectExecutionAttempt reference.attemptId)
      case (input, attempt) of
        (Right request, Right (Just current)) -> case (modelContext snapshot operation request, current.call) of
          (Right context, Just receipt) -> do
            let terminal _ accounting response = case response of
                  Nothing -> markUnknown access lease >>= requireIO
                  Just actual -> do
                    let outcome = ModelReturned (captureAssistant actual) (toJSON <$> actual.evidence)
                    responseRef <- either (Exception.throwIO . userError . show) pure (Store.outcomeReference outcome)
                    let next = if operation.specification.kind == ModelSummary then summaryContinuation request else if not (null (toolInvocations (captureAssistant actual))) && (captureAssistant actual).stopReason == ToolUse then NeedTool responseRef firstToolPosition else NeedValidation responseRef
                    commit access lease (Attempt.AttemptResult outcome next (Just accounting)) >>= requireIO
            let selectedRuntime = (env.selectionRuntime snapshot) {SelectionRuntime.authorize = deliveryAuthority access snapshot lease operation}
            built <- buildPreparedExecutionEnv selectedRuntime snapshot.selection (PreparedSelectionCall receipt terminal)
            case built of
              Left _ -> denied access lease "pinned model binding is unavailable"
              Right _ | Left _ <- checkPinnedBounds selectedRuntime snapshot.selection snapshot.inputBounds -> denied access lease "pinned model limits changed"
              Right selected -> case narrowOutput selected.options (requestedOutput request) of
                Left _ -> denied access lease "requested model output is outside the pinned ceiling"
                Right options | Left _ <- validateResponseRequest selected.model options context -> denied access lease "model request is incompatible with the pinned API"
                Right options -> completeBehaviorRequest selected selected.model context options >> pure (Right ())
          _ -> denied access lease "model replay or prepared receipt is unavailable"
        (Left _, _) -> denied access lease "model replay is unsupported"
        (_, Left err) -> pure (Left err)
        _ -> pure (Left AttemptMissing)
    dispatchTool access snapshot lease operation = do
      let context = Runner.OperationContext snapshot.executionId operation.specification.operationId operation.specification.operationId operation.fingerprint operation.specification.scopeDigest
      let dispatchContext = Runner.DispatchContext context lease.reference.attemptId lease.owner lease.generation
      -- A lease release error may hide the callback's return value. Once
      -- entered, preserve even a failed commit or an unresolved dispatch.
      completed <- newIORef Nothing
      handled <- withTools snapshot dispatchContext (Just operation.specification.name) \tools -> do
        result <- invoke dispatchContext access snapshot lease operation tools
        writeIORef completed (Just result)
        pure result
      case handled of
        Right result -> pure result
        Left _ -> readIORef completed >>= maybe (denied access lease "tool lease is unavailable") pure
    invoke dispatchContext access snapshot lease operation tools = do
      now <- getCurrentTime
      prepared <- owned (Runner.prepareAcceptedTool now False Nothing access operation.specification.operationId (map (.binding) tools) (const (dispatchAuthority access snapshot lease)))
      case prepared of
        Left _ -> denied access lease "tool preparation or fresh authorization refused"
        Right Runner.ToolPermissionNeeded -> denied access lease "tool permission is unavailable"
        Right (Runner.ToolReady request) -> case find (\bound -> bound.binding == request.input.binding) tools of
          Nothing -> denied access lease "pinned tool binding is unavailable"
          Just ReaderTool {authorizeRead} -> do
            response <- owned (Store.readReplayPayload @OperationOutcome access "operation-outcome" request.input.response)
            case response of
              Right (ModelReturned assistant _) -> do
                let refused = ToolReturned [TextBlock "Result unavailable."] ToolFailed
                result <- case request.input.invocation.arguments of
                  Aeson.Object fields
                    | KeyMap.size fields == 1,
                      Just value <- KeyMap.lookup "cursor" fields,
                      Aeson.Success cursor <- Aeson.fromJSON value ->
                        owned (Store.readResultPage access cursor authorizeRead) <&> either (const refused) (ReadPage cursor)
                  _ -> pure refused
                commit access lease (Attempt.AttemptResult result (toolContinuation request.input assistant) Nothing)
              _ -> denied access lease "reader context unavailable"
          Just bound | isJust snapshot.policy.discovery && bound.binding.name == executionCoordinate "search_tools" -> do
            window <- owned (Store.loadModelReplayWindow access)
            response <- owned (Store.readReplayPayload @OperationOutcome access "operation-outcome" request.input.response)
            case (window, response) of
              (Right (source, _, _), Right (ModelReturned assistant _)) ->
                commit access lease (Attempt.AttemptResult (Menu.search snapshot source request.input.invocation.arguments) (toolContinuation request.input assistant) Nothing)
              _ -> denied access lease "search context unavailable"
          Just bound | someToolName bound.tool == executionCoordinateText bound.binding.name && executionDigestFor "shikigami.tool-schema/1" (someToolSchema bound.tool) == bound.binding.schemaDigest -> do
            -- Nested LLM operations cannot escape root admission through the
            -- process-global provider registry. They require their own work.
            emptyRegistry <- newProviderRegistryFrom []
            source <- owned (Store.readReplayPayload @OperationOutcome access "operation-outcome" request.input.response)
            case source of
              Right (ModelReturned assistant _) -> do
                let next = toolContinuation request.input assistant
                result <- runEff . runErrorNoCallStack @ShikumiError . runLLMWith emptyRegistry $ runErasedOutput bound.tool request.input.invocation.arguments
                refusal <- case bound of
                  BoundTool {} -> pure Nothing
                  GuardedTool {consumeRefusal} -> consumeRefusal
                case result of
                  _ | refusal == Just (dispatchContext, request.input.binding) -> denied access lease "tool invocation refused"
                  Left _ -> markUnknown access lease
                  Right (Left err) -> commit access lease (Attempt.AttemptResult (ToolReturned [TextBlock (renderToolError err)] ToolFailed) next Nothing)
                  Right (Right output) -> do
                    let captured = captureToolOutput output
                        retain = Page.retain snapshot.executionId operation.specification.operationId
                        outcome = case bound of
                          GuardedTool {captures = True} -> case captured.blocks of
                            [TextBlock body]
                              | Just (code, timedOut, stdout, stderr) <- Aeson.decodeStrict (Text.encodeUtf8 body) ->
                                  RetainedResult (Page.Result code timedOut [retain Page.Stdout stdout, retain Page.Stderr stderr])
                            _ -> ToolReturned [TextBlock "Result unavailable."] ToolFailed
                          _ -> RichToolReturned captured
                    commit access lease (Attempt.AttemptResult outcome next Nothing)
              _ -> denied access lease "accepted tool response is unavailable"
          _ -> denied access lease "live tool schema differs from its immutable binding"
    deliveryAuthority access snapshot lease operation = do
      valid <- dispatchAuthority access snapshot lease
      case valid of
        Right () | isJust snapshot.policy.resultReader -> do
          let context = Runner.OperationContext snapshot.executionId operation.specification.operationId operation.specification.operationId operation.fingerprint operation.specification.scopeDigest
              dispatch = Runner.DispatchContext context lease.reference.attemptId lease.owner lease.generation
              refuse = Left "Result unavailable."
          pending <- owned (Store.pendingPages access)
          case pending of
            Right [] -> pure (Right ())
            Right pages -> do
              allowed <- withTools snapshot dispatch (Just (executionCoordinate "read_tool_result")) \tools ->
                case [check | ReaderTool {authorizeRead = check} <- tools] of
                  [check] -> and <$> traverse (\(cursor, page) -> (== Right page) <$> owned (Store.readResultPage access cursor check)) pages
                  _ -> pure False
              pure (if allowed == Right True then Right () else refuse)
            _ -> pure refuse
        _ -> pure valid
    dispatchAuthority access snapshot lease = do
      authority <- env.authorize snapshot
      case authority of
        Left _ -> pure (Left "fresh execution authority refused")
        Right () -> owned (Store.checkStartedExecutionAttempt access lease) <&> either (const (Left "execution attempt is no longer dispatchable")) (const (Right ()))
    denied access lease reason =
      owned (Store.inspectExecutionAttempt reference.attemptId) >>= \case
        Right (Just current) -> commit access lease (Attempt.AttemptResult (OperationDenied reason) WorkFinished ((const (Calls.CallOutcome Calls.CallRefused mempty [] Nothing Nothing Nothing)) <$> current.call))
        Left err -> pure (Left err)
        _ -> pure (Left AttemptMissing)
    requireIO = either (Exception.throwIO . userError . show) pure
    operationKey = operationIdText

modelContext :: ExecutionSnapshot -> Operation -> ModelOperationInput -> Either ExecutionError Context.Context
modelContext snapshot operation input = do
  checkPrefixScope snapshot input
  unless (input.format == V1 && input.view.context.systemPrompt == snapshot.initialContext.systemPrompt) (Left CorruptReplay)
  unless (Lazy.length (Aeson.encode input.view.context) <= fromIntegral (policyNumber snapshot.policy.contextBytes)) (Left (ExecutionPolicyRefused "model context exceeds the pinned byte ceiling"))
  unless (contextRequest input.view.context.messages == contextRequest snapshot.initialContext.messages) (Left CorruptReplay)
  context <- restoreContext input.view.context
  menu <- acceptedMenu snapshot operation.specification.kind input
  when (operation.specification.kind == ModelSummary && (isNothing snapshot.policy.summaryTokens || maybe True (\requested -> maybe True (\cap -> requested > cap) snapshot.policy.summaryTokens) input.maxOutputTokens)) (Left (ExecutionPolicyRefused "summary output exceeds the pinned ceiling"))
  let request = context & #tools .~ Vector.fromList menu.definitions
  unless (snapshot.inputBounds == ((.bounds) <$> input.coverage)) (Left CorruptReplay)
  forM_ snapshot.inputBounds \bounds -> checkRequestSize snapshot.policy bounds request
  pure request

-- A candidate has a separate fence and can never dispatch a tool or
-- advance the driver's ordinary operation. The pinned adapter calls
-- authorize immediately before the one prepared transport.
executeCandidate :: ExecutionRuntime -> AgentIdentity -> Attempt.CandidateReference -> IO (Either ExecutionError ExecutorResult)
executeCandidate env identity ref = do
  owner <- claimOwnerFor <$> UUID.nextRandom
  withExecutorInstance (env.appEnv.connectionSettings ^. #connString) \instanceId -> do
    result <- owned (Store.claimCandidate instanceId identity ref owner (seconds + 30))
    case result of
      Left ExecutionCapacityUnavailable -> pure (Right ExecutorDeferred)
      Left err | err `elem` [AttemptConflict, AttemptMissing, ReplayReadRefused, ExecutionMissing] -> pure (Right ExecutorInvalidReference)
      Left err -> pure (Left err)
      Right Nothing -> notify
      Right (Just (claim, candidate)) -> do
        Exception.finally
          (void (timeout (seconds * 1000000) (dispatch claim candidate)))
          (void (owned (Store.summaryStopped identity ref claim)))
        notify
  where
    owned :: Eff AppEffects (Either ExecutionError a) -> IO (Either ExecutionError a)
    owned = runExecutionStore env
    seconds = max 1 (min 3500 (floor (durationTime env.timeoutSeconds)))
    notify = owned (Store.notifyCandidate ref) <&> fmap (const ExecutorDone)
    dispatch claim candidate = do
      permit <- owned (Store.authorizeReplay ref.executionId identity (env.replayAuthority identity))
      case permit of
        Left _ -> pure ()
        Right access -> do
          loaded <- owned (Store.loadExecution access)
          source <- owned (Store.inspectOperation candidate.source)
          input <- owned (Store.readReplayPayload @ModelOperationInput access "operation-input" candidate.input)
          case (loaded, source, input, candidate.attempt.call) of
            (Right (snapshot, _), Right (Just operation), Right request, Just receipt) -> do
              original <- owned (Store.readReplayPayload @ModelOperationInput access "operation-input" operation.input)
              let runtime = env.selectionRuntime snapshot
                  prepare = do
                    unless (supportsBackground runtime snapshot.selection && operation.executionId == ref.executionId && operation.specification.kind == ModelTurn) (Left UnsupportedReplay)
                    expected <- original >>= earlySummary snapshot
                    logical <- Store.candidateOperation operation request
                    unless (expected == Just request && logical.specification.operationId == ref.operationId && logical.input == candidate.input && receipt.request.attemptId == ref.attemptId) (Left CorruptReplay)
                    checkPinnedBounds runtime snapshot.selection snapshot.inputBounds
                    modelContext snapshot logical request
                  fence = (== Right True) <$> owned (Store.startCandidate identity ref claim (supportsBackground runtime snapshot.selection))
                  terminal actual accounting response = do
                    unless (actual == receipt) (Exception.throwIO (userError "summary receipt mismatch"))
                    let outcome = (\reply -> ModelReturned (captureAssistant reply) (toJSON <$> reply.evidence)) <$> response
                    owned (Store.finishCandidate identity ref claim accounting outcome) >>= either (Exception.throwIO . userError . show) pure
              case prepare of
                Left _ -> pure ()
                Right context -> do
                  built <- buildFencedExecutionEnv fence (runtime {SelectionRuntime.authorize = env.authorize snapshot}) snapshot.selection (PreparedSelectionCall receipt terminal)
                  case built of
                    Right selected
                      | Right options <- narrowOutput selected.options (requestedOutput request),
                        Right () <- validateResponseRequest selected.model options context ->
                          void (completeBehaviorRequest selected selected.model context options)
                    _ -> pure ()
            _ -> pure ()
