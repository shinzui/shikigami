{-# LANGUAGE ConstraintKinds #-}
{-# LANGUAGE DataKinds #-}

-- | Checked lifecycle events and protected replay data commit together. The
-- generated stream is the lifecycle authority; these rows retain its rich data.
module Shikigami.Execution.Store
  ( ReplayAccess,
    ExecutionBinding (..),
    ExecutionEffects,
    ExecutionReadEffects,
    admitExecution,
    resolveCompletion,
    proposeCompletion,
    repairDigest,
    authorizeReplay,
    loadExecution,
    inspectExecution,
    module Shikigami.Execution.Observation,
    inspectExecutionTx,
    rootExecutionsSettledTx,
    inspectExecutionPage,
    inspectOperation,
    readReplayPayload,
    acceptOperation,
    submitExecutionAttemptWith,
    claimCandidate,
    startCandidate,
    finishCandidate,
    summaryStopped,
    recoverCandidates,
    notifyCandidate,
    proposeSummary,
    submitCandidate,
    inspectCandidate,
    candidateOperation,
    decisionAttemptRequest,
    recoverExecutionAttemptWith,
    toolAttemptRequest,
    inspectExecutionAttempt,
    publishExecutionWake,
    refreshExecutionWake,
    refreshExecutionControlWake,
    stopExecution,
    inspectOperationAttempts,
    loadModelReplayWindow,
    producingBindings,
    readResultPage,
    pendingPages,
    refuseUndispatchedExecutionAttempt,
    claimExecutionAttempt,
    claimExecutionAttemptAs,
    releaseStoppedExecutionAttempt,
    startExecutionAttempt,
    checkStartedExecutionAttempt,
    abandonExecutionAttempt,
    completeExecutionAttempt,
    markExecutionAttemptUncertain,
    markExpiredExecutionAttemptUncertain,
    recordLateExecutionReceipt,
    recordIndependentToolReceipt,
    reconcileExecutionAttempt,
    reconcileExecutionControlAttempt,
    parkOperationPermission,
    resolveOperationPermission,
    resolveOperationControlPermission,
    recordOutcomeAndAdvance,
    recordOutcomeAndAdvanceWith,
    finishExecution,
    finishProposedExecution,
    payloadReference,
    outcomeReference,
  )
where

import Contravariant.Extras (contrazip2, contrazip3, contrazip4, contrazip5)
import Control.Exception (Exception, fromException, throw)
import Control.Monad (foldM, join)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT (..), except, runExceptT, throwE)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Bifunctor (first)
import Data.ByteString.Lazy qualified as Lazy
import Data.Either (isLeft)
import Data.Functor.Contravariant ((>$<))
import Data.Generics.Labels ()
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe, maybeToList)
import Data.Text qualified as Text
import Data.Time (addUTCTime)
import Effectful (Eff, IOE, (:>))
import Effectful.Error.Static (Error, tryError)
import Effectful.Exception (catchSync, throwIO)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Keiro.Command (CommandError (CommandRejected, RetryExhausted, StoreFailed), DomainCommandHandler (..), DomainCommandOutcome (..), DomainDecision (..), SilentDomainDecision (SilentRejected))
import Keiro.Projection (DomainProjectionCommandOutcome (..), GuardedCatalogOutcome (..), runDomainCommandWithCatalogProjectionsGuarded)
import Keiro.ReadModel (runQuery)
import Keiro.Stream qualified as Stream
import Keiro.Workflow (JournalAppendOutcome (..), WorkflowId (..), WorkflowJournalEvent (..), WorkflowName (..), awakeableStepPrefix, currentGeneration, prepareJournalAppend)
import Keiro.Workflow.Awakeable (awakeableIdText, awakeableIdToUuid)
import Keiro.Workflow.Awakeable.Schema (AwakeableRow (..), AwakeableStatus (Completed), completeAwakeableTx, lookupAwakeable, lookupAwakeableStatusTx)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Effect.Resource (KirokuStoreResource)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (ApprovalDecision (..), ReviewRequestId, reviewRequestIdFor)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (CommandEffects, commandOptions)
import Shikigami.Decision.Contract (DecisionOutcome (..), ModelDescriptor, PreparedDecision (..), ProgramDescriptor (..), programParameterDigest, versionedDigest)
import Shikigami.Execution.AssignmentKey (AssignmentKey)
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Capacity qualified as Capacity
import Shikigami.Execution.Catalog (withLiveExecution)
import Shikigami.Execution.Claim
import Shikigami.Execution.Coordinate
import Shikigami.Execution.Identity (AttemptId, ExecutionRootId, OperationId, attemptIdText, executionRootIdText, operationIdText, operationIdWithPrefix)
import Shikigami.Execution.Instance (ExecutorInstance)
import Shikigami.Execution.Observation
import Shikigami.Execution.Payload
import Shikigami.Execution.Policy (ContextView (..), ModelOperationInput (..), Repair (..), RepairPurpose (..), acceptedMenu, formatRepair, prepareSnapshotInput, projectReceipts, summaryContinuation, validateTerminalOutput, validateToolInvocation)
import Shikigami.Execution.Policy qualified as Policy
import Shikigami.Execution.Policy.Limits (policyNumber)
import Shikigami.Execution.Policy.Types (HarnessPolicy (..), RecoveryClass (..), ToolInvoiceCost (..))
import Shikigami.Execution.Progress
import Shikigami.Execution.Quantity (oneAmount, zeroAmount)
import Shikigami.Execution.Resources (Admission (..))
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.ResultPage qualified as Page
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.ToolMenu (ToolMenu (..))
import Shikigami.Execution.ToolMenu qualified as Menu
import Shikigami.Execution.ToolPosition
import Shikigami.Execution.Transcript
import Shikigami.ExecutionLifecycle.Generated.Domain qualified as Generated
import Shikigami.ExecutionLifecycle.Generated.EventStream (executionLifecycleCategory, executionLifecycleEventStream)
import Shikigami.ExecutionLookup.Generated.ReadModel (executionLookupReadModel)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude hiding ((.=))
import Shikigami.StateRevision
import Shikigami.Workspace.Instructions (WorkspaceAdmission (..))
import Shikigami.Workspace.Validation qualified as Validation
import Shikigami.Workspace.Value (workspaceCoordinateText)

type ExecutionReadEffects es = (IOE :> es, Store :> es, Error StoreError :> es)

type ExecutionEffects es = (ExecutionReadEffects es, KirokuStoreResource :> es, CommandEffects es)

data ExecutionBinding = ExecutionBinding
  { identity :: !AgentIdentity,
    rootId :: !(Maybe ExecutionRootId),
    assignmentId :: !AssignmentKey,
    descriptor :: !ModelDescriptor,
    snapshotDigest :: !PayloadDigest,
    policyDigest :: !(ExecutionDigest "policy")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- Constructor is private. The permit is process-local, identity/execution-bound
-- and short-lived; ordinary inspection never obtains one or reads payloads.
data ReplayAccess = ReplayAccess !ExecutionId !AgentIdentity !UTCTime

data PayloadEnvelope = PayloadEnvelope
  { format :: !Int,
    kind :: !Text,
    content :: !Aeson.Value
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

newtype ExecutionAbort = ExecutionAbort ExecutionError
  deriving stock (Show)

instance Exception ExecutionAbort

data PersistenceFailure = EventRejected | CheckFailed !ExecutionError

abort :: ExecutionError -> Transaction a
abort = throw . ExecutionAbort

require :: Either ExecutionError a -> Transaction a
require = either abort pure

payloadReference :: Aeson.Value -> Either ExecutionError PayloadRef
payloadReference body = do
  let encodedBytes = toInteger (Lazy.length (Aeson.encode body))
  when (encodedBytes > 1048576) (Left PayloadTooLarge)
  first (const (CorruptReplay)) do
    digest <- parsePayloadDigest (versionedDigest "shikigami.execution-payload/1" body)
    payloadId <- parsePayloadId ("payload:" <> payloadDigestText digest)
    bytes <- parsePayloadByteCount encodedBytes
    pure (PayloadRef payloadId digest bytes)

envelope :: (ToJSON a) => Text -> a -> Aeson.Value
envelope kind value = toJSON (PayloadEnvelope 1 kind (toJSON value))

outcomeReference :: OperationOutcome -> Either ExecutionError PayloadRef
outcomeReference = payloadReference . envelope "operation-outcome"

writePayload :: ExecutionId -> Aeson.Value -> Transaction PayloadRef
writePayload execution body = do
  ref <- require (payloadReference body)
  Tx.statement (execution.value, ref.payloadId, ref.digest, ref.bytes, body) insertPayload
  stored <- Tx.statement (execution.value, ref.payloadId) selectPayload
  unless (stored == Just (Right (ref.digest, ref.bytes, body))) (abort CorruptReplay)
  pure ref

resolveCompletion :: (ExecutionReadEffects es) => ExecutionSnapshot -> Maybe [Text] -> Eff es (Either ExecutionError (Maybe CompletionRequirement))
resolveCompletion _ Nothing = pure (Right Nothing)
resolveCompletion snapshot (Just names) = protected (Just <$> completionTx snapshot names)

completionTx :: ExecutionSnapshot -> [Text] -> Transaction CompletionRequirement
completionTx snapshot names = do
  admission <- maybe (abort (ExecutionPolicyRefused "validation requires a supervised workspace")) pure snapshot.workspace
  (binding, profile) <- Validation.lockProfile admission >>= either abort pure
  unless (isJust snapshot.inputBounds && snapshot.runId == admission.runId && snapshot.identity == admission.owner && snapshot.selection.assignmentId == admission.assignmentId) (abort ExecutionIdentityConflict)
  Validation.resolveRequirement binding profile names & either abort pure

admitExecution :: (ExecutionEffects es) => ExecutionSnapshot -> Eff es (Either ExecutionError Admission)
admitExecution snapshot
  | Left err <- validateSnapshot snapshot = pure (Left err)
  | isJust snapshot.policy.discovery || isJust snapshot.policy.resultReader,
    isNothing snapshot.inputBounds || isLeft (Menu.menuFor snapshot (Menu.initialNames snapshot.policy)) =
      pure (Left (ExecutionPolicyRefused "invalid governed tool catalog"))
  | otherwise = catchExecutionWith id $ case payloadReference body of
      Left refusal -> pure (Left refusal)
      Right ref -> do
        let execution = snapshot.executionId
            binding = ExecutionBinding snapshot.identity snapshot.selection.rootId snapshot.selection.assignmentId snapshot.selection.descriptor ref.digest (executionDigestFor "shikigami.harness-policy/1" (toJSON snapshot.policy))
            state = ExecutionState V1 execution initialRevision Active initialRevision NeedModel ref Nothing Nothing noRepairs noModelTurns Nothing Nothing noPendingReceipts Nothing
        result <- persistChecked
          execution
          (Generated.AdmitExecution (Generated.AdmitExecutionData execution (payloadDigestText ref.digest)))
          ( do
              checkedLockRoot binding.rootId
              checkedAdmissionRoot binding.rootId
              existing <- checkedRows execution.value lockExecution
              when (isJust existing) (throwE ExecutionIdentityConflict)
              forM_ snapshot.completion \requirement -> do
                resolved <- lift (completionTx snapshot (map (workspaceCoordinateText . fst) requirement.rules))
                unless (resolved == requirement) (throwE ExecutionIdentityConflict)
              pure ()
          )
          \() -> do
            Tx.statement (execution.value, state, binding) insertExecution
            actual <- writePayload execution body
            unless (actual == ref) (abort CorruptReplay)
        case result of
          Right () -> pure (Right Accepted)
          Left EventRejected -> do
            existing <- readMetadata (readRows execution.value selectExecution)
            pure case existing of
              Just (previous, previousBinding) | previous.snapshot == ref && previousBinding == binding -> Right AlreadyAccepted
              _ -> Left ExecutionIdentityConflict
          Left (CheckFailed err) -> pure (Left err)
  where
    body = envelope "snapshot" snapshot

authorizeReplay :: (ExecutionEffects es) => ExecutionId -> AgentIdentity -> IO (Either Text ()) -> Eff es (Either ExecutionError ReplayAccess)
authorizeReplay execution identity authority = catchExecutionWith id do
  current <- liftIO authority
  now <- liftIO getCurrentTime
  existing <- readMetadata (readRows execution.value selectExecution)
  pure case (current, existing) of
    (Right (), Just (_, binding)) | identity == binding.identity -> Right (ReplayAccess execution identity (addUTCTime 60 now))
    _ -> Left ReplayReadRefused

checkAccess :: ReplayAccess -> ExecutionBinding -> Transaction ExecutionId
checkAccess (ReplayAccess execution identity expires) binding = do
  now <- Tx.statement () currentTime
  unless (identity == binding.identity && now < expires) (abort ReplayReadRefused)
  pure execution

-- An already accepted operation may record its facts after revocation or a
-- read permit's expiry. This grants no replay read or fresh dispatch authority.

loadExecution :: (ExecutionEffects es) => ReplayAccess -> Eff es (Either ExecutionError (ExecutionSnapshot, ExecutionState))
loadExecution access@(ReplayAccess execution _ _) = protected do
  (state, binding) <- getExecution execution
  _ <- checkAccess access binding
  snapshot <- readPayload access binding "snapshot" state.snapshot
  unless (state.snapshot.digest == binding.snapshotDigest && snapshot.executionId == execution && snapshot.selection.assignmentId == binding.assignmentId && snapshot.identity == binding.identity && snapshot.selection.rootId == binding.rootId && snapshot.selection.descriptor == binding.descriptor && executionDigestFor "shikigami.harness-policy/1" (toJSON snapshot.policy) == binding.policyDigest) (abort CorruptReplay)
  pure (snapshot, state)

-- Bounded metadata only. Protected body columns are never selected here.
inspectExecution :: (ExecutionReadEffects es) => ExecutionId -> Eff es (Either ExecutionError (Maybe (ExecutionState, ExecutionBinding, [Operation])))
inspectExecution execution = protected do
  existing <- readRows execution.value selectExecution
  traverse (\(state, binding) -> (state,binding,) <$> readRows execution.value listOperations) existing

-- | Metadata-only inspection for a caller-owned transaction. The owner keeps
-- corruption distinct from absence and condemns even an ignored refusal.
inspectExecutionTx :: ExecutionId -> Transaction (Either ExecutionError (Maybe (ExecutionState, ExecutionBinding)))
inspectExecutionTx execution = do
  retained <- Tx.statement execution.value selectExecution
  case sequence retained of
    Left () -> Tx.condemn >> pure (Left CorruptReplay)
    Right (Just pair@(state, binding))
      | state.executionId /= execution || executionIdFor binding.assignmentId /= execution -> Tx.condemn >> pure (Left CorruptReplay)
      | otherwise -> pure (Right (Just pair))
    Right Nothing -> pure (Right Nothing)

-- | Completion reads the actual execution owners under the already-held root
-- lock, including wrappers between transport calls and work not yet projected.
rootExecutionsSettledTx :: ExecutionRootId -> Transaction (Either ExecutionError Bool)
rootExecutionsSettledTx root = do
  rows <- Tx.statement root (preparable "SELECT state,binding FROM shikigami.executions WHERE binding->'rootId'=$1" jsonParam (D.rowList executionRow))
  outstanding <- Tx.statement root (preparable "SELECT EXISTS (SELECT 1 FROM shikigami.execution_summary_candidates c JOIN shikigami.executions e USING(execution_id) WHERE e.binding->'rootId'=$1 AND c.state->>'status' IN ('Pending','Uncertain'))" jsonParam (D.singleRow (D.column (D.nonNullable D.bool))))
  let checked = do
        executions <- either (const (Left CorruptReplay)) Right (sequence rows)
        forM_ executions \(state, binding) -> unless (binding.rootId == Just root && state.executionId == executionIdFor binding.assignmentId) (Left CorruptReplay)
        pure (not outstanding && all (\(state, _) -> state.phase `elem` [Succeeded, Failed, Cancelled] && state.pendingReceipts == noPendingReceipts && isNothing state.activeOperation) executions)
  when (case checked of Left _ -> True; _ -> False) Tx.condemn
  pure checked

-- Operational JSON is assembled from typed metadata only. No payload body or
-- wake is selected; active work stays visible even outside the history page.
inspectExecutionPage :: (ExecutionReadEffects es) => ExecutionId -> Integer -> Int -> Eff es (Either ExecutionError (Maybe Aeson.Value))
inspectExecutionPage execution after limit
  | after < -1 || after > 10000 || limit < 1 || limit > 20 = pure (Left (ExecutionPolicyRefused "inspection page requires after -1..10000 and limit 1..20"))
  | otherwise = protected do
      stored <- readRows execution.value selectExecution
      forM stored \(state, binding) -> do
        selected <- readRows (execution.value, fromInteger after, fromIntegral (limit + 1)) operationPage
        operations <- traverse operationView (take limit selected)
        summaries <- summaryCounts execution
        active <- traverse (\key -> readRows (operationKey key) selectOperation >>= traverse operationView) state.activeOperation
        resources <- traverse (\root -> Roots.inspectRootTx root >>= either (abort . ResourceAdmissionRefused . Text.pack . show) pure) binding.rootId
        pure
          ( Aeson.object
              [ "schema" .= ("shikigami.execution-inspection/1" :: Text),
                "backgroundSummary" .= summaries,
                "executionId" .= execution,
                "phase" .= state.phase,
                "revision" .= state.revision,
                "cursor" .= state.cursor,
                "next" .= state.next,
                "modelTurns" .= state.modelTurns,
                "repairs" .= state.repairs,
                "pendingReceipts" .= state.pendingReceipts,
                "result" .= state.result,
                "failure" .= state.failure,
                "snapshot" .= state.snapshot,
                "binding" .= binding,
                "resources" .= resources,
                "activeOperation" .= join active,
                "operations" .= operations,
                "nextAfter" .= (if length selected > limit then (.position) <$> listToMaybe (reverse (take limit selected)) else Nothing),
                "limit" .= limit
              ]
          )
  where
    operationView :: Operation -> Transaction Aeson.Value
    operationView operation = do
      (total, unknown) <- Tx.statement (operationKey operation.specification.operationId) inspectionAttemptCounts
      attempts <- readRows (operationKey operation.specification.operationId) inspectionAttempts
      let safeAttempt attempt = case toJSON attempt of
            Aeson.Object fields -> Aeson.Object (KeyMap.delete "wake" fields)
            value -> value
      pure (Aeson.object ["operation" .= operation, "attemptCount" .= total, "unresolvedAttempts" .= unknown, "attempts" .= map safeAttempt attempts, "attemptsTruncated" .= (total > fromIntegral (length attempts))])

inspectOperation :: (ExecutionReadEffects es) => OperationId -> Eff es (Either ExecutionError (Maybe Operation))
inspectOperation operation = protected (readRows (operationKey operation) selectOperation)

findOperation :: (ExecutionReadEffects es) => OperationId -> Eff es (Maybe Operation)
findOperation operation = readMetadata (readRows (operationKey operation) selectOperation)

readReplayPayload :: forall a es. (ExecutionReadEffects es, FromJSON a, ToJSON a) => ReplayAccess -> Text -> PayloadRef -> Eff es (Either ExecutionError a)
readReplayPayload access@(ReplayAccess execution _ _) kind ref = protected do
  (_, binding) <- getExecution execution
  readPayload access binding kind ref

readPayload :: (FromJSON a) => ReplayAccess -> ExecutionBinding -> Text -> PayloadRef -> Transaction a
readPayload access binding kind ref = do
  execution <- checkAccess access binding
  stored <- Tx.statement (execution.value, ref.payloadId) selectPayload
  case stored of
    Just (Right (digest, bytes, body)) | digest == ref.digest && bytes == ref.bytes -> do
      actual <- require (payloadReference body)
      unless (actual == ref) (abort CorruptReplay)
      PayloadEnvelope format actualKind content <- decode body
      unless (format == 1 && actualKind == kind) (abort UnsupportedReplay)
      decode content
    _ -> abort CorruptReplay

acceptOperation :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> OperationSpec -> Aeson.Value -> Eff es (Either ExecutionError (Admission, Operation))
acceptOperation access@(ReplayAccess execution _ _) expected specification input = catchExecutionWith id do
  stored <- readMetadata (readRows execution.value selectExecution)
  case stored of
    Nothing -> pure (Left ExecutionMissing)
    Just (state, binding) -> case payloadReference body of
      Left err -> pure (Left err)
      Right ref -> do
        let fingerprint = executionDigestFor "shikigami.execution-operation-request/1" (toJSON (specification, ref, binding.snapshotDigest))
            operation = Operation V1 execution state.cursor specification fingerprint ref Nothing Nothing NotMarkedUncertain Nothing
        old <- findOperation specification.operationId
        case old of
          Just previous -> pure (duplicate fingerprint previous)
          Nothing -> do
            result <- persistChecked
              execution
              (advance execution expected)
              ( do
                  checkedLockRoot binding.rootId
                  (current, actualBinding) <- checkedExecution execution
                  _ <- checkedAccess access actualBinding
                  checkedRevision expected current
                  unless (current.phase == Active && isNothing current.activeOperation && revisionNumber current.cursor < 10000) (throwE ExecutionNotActive)
                  unless (specification.operationId == operationIdFor execution current.cursor) (throwE OperationConflict)
                  except (validateOperation specification)
                  unless (specification.policyDigest == actualBinding.policyDigest) (throwE OperationConflict)
                  snapshot <- checkedPayload access actualBinding "snapshot" current.snapshot
                  let modelOperation = specification.kind `elem` [ModelTurn, ModelSummary, ModelRepair]
                  when (modelOperation && modelTurnLimitReached current.modelTurns (snapshot :: ExecutionSnapshot).policy.maxModelTurns) (throwE (ResourceAdmissionRefused "model-turn limit exhausted"))
                  when (specification.kind == ModelRepair && repairLimitReached current.repairs snapshot.policy.outputRepairs) (throwE ExecutionOutputInvalid)
                  when (specification.kind == ModelSummary && isNothing snapshot.policy.summaryTokens) (throwE (ExecutionPolicyRefused "model summaries are disabled"))
                  checkedOperationInput access actualBinding current snapshot specification input
                  checkedAdmissionRoot actualBinding.rootId
                  turns <- if modelOperation then except (either (Left . ExecutionPolicyRefused) Right (advanceProgress current.modelTurns)) else pure current.modelTurns
                  repairs <- if specification.kind == ModelRepair then except (either (Left . ExecutionPolicyRefused) Right (advanceProgress current.repairs)) else pure current.repairs
                  pure (current, turns, repairs, snapshot)
              )
              \(current, turns, repairs, snapshot) -> do
                when (specification.kind `elem` [ModelRepair, ModelSummary]) (invalidateSummary execution "superseded")
                when (specification.kind == ModelTurn && isJust snapshot.policy.backgroundSummary) do
                  accepted <- decode @ModelOperationInput input
                  forM_ (accepted.provenance >>= (.summary)) \ref -> do
                    latestCandidate execution >>= \case
                      Just candidate
                        | candidate.status == Attempt.Ready && candidate.attempt.operationId == ref.operationId ->
                            saveCandidate (candidate & #status .~ Attempt.Consumed & #reason .~ "adopted" & #wait .~ Nothing)
                      _ -> pure ()
                actual <- writePayload execution body
                unless (actual == ref) (abort CorruptReplay)
                Tx.statement (operationKey specification.operationId, execution.value, fromInteger (revisionNumber current.cursor), operation) insertOperation
                saveExecution (current & #revision .~ (advanceRevision expected) & #activeOperation .~ Just specification.operationId & #modelTurns .~ turns & #repairs .~ repairs)
            case result of
              Right () -> pure (Right (Accepted, operation))
              Left EventRejected -> do
                replay <- findOperation specification.operationId
                pure (maybe (Left ExecutionRevisionConflict) (duplicate fingerprint) replay)
              Left (CheckFailed err) -> pure (Left err)
  where
    body = envelope "operation-input" input
    duplicate fingerprint operation
      | operation.executionId == execution && operation.fingerprint == fingerprint = Right (AlreadyAccepted, operation)
      | otherwise = Left OperationConflict

-- Park the accepted tool itself. No new logical/model turn is allocated.
-- The review identity is independent of driver generation and wake tokens.
parkOperationPermission :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> OperationId -> Eff es (Either ExecutionError PermissionBinding)
parkOperationPermission access@(ReplayAccess execution _ _) expected operationId = catchExecutionWith id do
  operation <- findOperation operationId >>= maybe (throwIO (ExecutionAbort OperationMissing)) pure
  if operation.executionId /= execution
    then pure (Left OperationConflict)
    else case operation.permission of
      Just binding -> pure (Right binding)
      Nothing -> do
        (_, binding) <- readMetadata (getExecution execution)
        result <- persistChecked
          execution
          (Generated.ParkExecution (Generated.ParkExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))))
          ( do
              checkedLockRoot binding.rootId
              checkedAdmissionRoot binding.rootId
              (state, actualBinding) <- checkedExecution execution
              _ <- checkedAccess access actualBinding
              checkedRevision expected state
              unless (state.phase == Active && state.activeOperation == Just operationId) (throwE OperationConflict)
              current <- checkedRows (operationKey operationId) lockOperation >>= maybe (throwE OperationMissing) pure
              unless (current == operation && isNothing current.outcome) (throwE OperationConflict)
              snapshot <- checkedPayload access actualBinding "snapshot" state.snapshot
              unless (operation.specification.kind == ToolOperation && operation.specification.name `elem` (snapshot :: ExecutionSnapshot).policy.humanTools && operation.specification.name `notElem` snapshot.policy.deniedTools) (throwE (ExecutionPolicyRefused "tool permission is outside the pinned policy"))
              now <- checkedStatement () currentTime
              let review = reviewRequestIdFor (WorkflowName "shikigami.execution") (executionWorkflowId execution) 0 (operationKey operationId <> ":" <> executionDigestText operation.fingerprint)
                  permission = PermissionBinding review operation.fingerprint operation.specification.scopeDigest operation.specification.policyDigest (addUTCTime (fromIntegral (policyNumber snapshot.policy.permissionSeconds)) now) Nothing
              pure (state, current, permission)
          )
          \(state, current, permission) -> do
            Tx.statement (operationKey operationId, current & #permission .~ Just permission) updateOperation
            saveExecution (state & #revision .~ (advanceRevision expected) & #phase .~ Parked)
        case result of
          Left (CheckFailed err) -> pure (Left err)
          _ -> do
            stored <- findOperation operationId
            pure (maybe (Left ExecutionRevisionConflict) Right (stored >>= (.permission)))

-- Only the approval child result enters here; the opaque token is resolved by
-- the existing approval library. A review id alone never supplies a decision.
resolveOperationPermission :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> OperationId -> ReviewRequestId -> ApprovalDecision -> Eff es (Either ExecutionError Admission)
resolveOperationPermission access@(ReplayAccess execution _ _) expected operationId review decision = catchExecutionWith id do
  operation <- findOperation operationId >>= maybe (throwIO (ExecutionAbort OperationMissing)) pure
  permission <- maybe (throwIO (ExecutionAbort OperationConflict)) pure operation.permission
  unless (operation.executionId == execution && permission.reviewRequestId == review && permission.fingerprint == operation.fingerprint && permission.scopeDigest == operation.specification.scopeDigest && permission.policyDigest == operation.specification.policyDigest) (throwIO (ExecutionAbort OperationConflict))
  let resolution = case decision of Approved _ -> PermissionApproved; Rejected _ -> PermissionDenied; TimedOut -> PermissionExpired
  case permission.resolution of
    Just previous -> pure (if previous == resolution then Right AlreadyAccepted else Left OperationConflict)
    Nothing -> do
      (_, binding) <- readMetadata (getExecution execution)
      result <- persistChecked
        execution
        (Generated.ResumeExecution (Generated.ResumeExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))))
        ( do
            checkedLockRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            _ <- checkedAccess access actualBinding
            checkedRevision expected state
            unless (state.phase == Parked && state.activeOperation == Just operationId) (throwE OperationConflict)
            current <- checkedRows (operationKey operationId) lockOperation >>= maybe (throwE OperationMissing) pure
            unless (current == operation && isNothing current.outcome) (throwE OperationConflict)
            now <- checkedStatement () currentTime
            when (now >= permission.expiresAt && resolution /= PermissionExpired) (throwE (ExecutionPolicyRefused "tool permission expired"))
            when (now < permission.expiresAt && resolution == PermissionExpired) (throwE (ExecutionPolicyRefused "tool permission deadline has not elapsed"))
            pure (state, current)
        )
        \(state, current) -> do
          Tx.statement (operationKey operationId, current & #permission .~ Just (permission & #resolution .~ Just resolution)) updateOperation
          saveExecution (state & #revision .~ (advanceRevision expected) & #phase .~ Active)
      case result of
        Right () -> pure (Right Accepted)
        Left (CheckFailed err) -> pure (Left err)
        Left EventRejected -> do
          stored <- findOperation operationId
          pure (if (stored >>= (.permission) >>= (.resolution)) == Just resolution then Right AlreadyAccepted else Left OperationConflict)

-- A child decision records facts after waiting without reusing an expired read
-- permit. It grants neither replay reads nor a new effect authorization.
resolveOperationControlPermission :: (ExecutionEffects es) => AgentIdentity -> ExecutionId -> StateRevision "execution" -> OperationId -> ReviewRequestId -> ApprovalDecision -> Eff es (Either ExecutionError Admission)
resolveOperationControlPermission identity execution expected operation review decision = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution execution)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  now <- liftIO getCurrentTime
  resolveOperationPermission (ReplayAccess execution identity (addUTCTime 60 now)) expected operation review decision

-- One owner computes both the driver's proposal and the transaction's
-- independent check. The decision fingerprint covers the control revision,
-- accepted response, rule results and immutable requirement.
assess :: ExecutionSnapshot -> PayloadRef -> ReplayAssistant -> Transaction (Either ExecutionError (Maybe Repair, Maybe ValidationDecision))
assess snapshot response assistant = do
  observed <- traverse (Validation.readDecision snapshot) snapshot.completion
  pure do
    verdict <- sequence observed
    let invalid = isLeft (validateTerminalOutput snapshot.policy assistant)
        proposed = case verdict of
          Just decision
            | not (Validation.satisfied decision) ->
                let unmet = [r.rule | r <- decision.checks, not r.passed]
                    detail = if isNothing decision.commit then "commit_missing_or_stale" else "checks_missing_or_failed"
                    correction = "Required workspace evidence is incomplete (" <> detail <> "). Validate the exact tree and publish its matching commit. Required checks: " <> Text.intercalate ", " unmet <> ". Return a corrected reply using the required format."
                    digest = executionDigestFor "shikigami.workspace-repair/1" (toJSON (snapshot.executionId, response, snapshot.completion, decision))
                 in Just (Repair response (MissingEvidence digest) (Text.take 1024 correction))
          _ | invalid -> Just (formatRepair response)
          _ -> Nothing
    pure (proposed, verdict)

proposeCompletion :: (ExecutionReadEffects es) => ReplayAccess -> PayloadRef -> Eff es (Either ExecutionError (Maybe Repair, Maybe ValidationDecision))
proposeCompletion access@(ReplayAccess execution _ _) response = protected do
  (state, binding) <- getExecution execution
  _ <- checkAccess access binding
  unless (state.phase == Active && state.next == NeedValidation response && isNothing state.activeOperation) (abort OperationConflict)
  snapshot <- readPayload @ExecutionSnapshot access binding "snapshot" state.snapshot
  outcome <- readPayload @OperationOutcome access binding "operation-outcome" response
  case outcome of
    ModelReturned assistant _ -> assess snapshot response assistant >>= either abort pure
    _ -> abort OperationConflict

-- Terminal task failure is permitted only on the retained response and when
-- no repair can be admitted. A different revision requires a fresh proposal.
checkedTaskFailure :: ExecutionBinding -> ExecutionState -> PayloadRef -> ExecutionDigest "repair" -> ExecutionCheck ExecutionState
checkedTaskFailure binding state ref digest = do
  unless (state.next == NeedValidation ref && isNothing state.activeOperation && state.pendingReceipts == noPendingReceipts) (throwE OperationConflict)
  checkedAdmissionRoot binding.rootId
  now <- checkedStatement () currentTime
  let access = ReplayAccess state.executionId binding.identity (addUTCTime 60 now)
  snapshot <- checkedPayload @ExecutionSnapshot access binding "snapshot" state.snapshot
  response <- checkedPayload @OperationOutcome access binding "operation-outcome" ref
  case response of
    ModelReturned assistant _ -> do
      (pending, verdict) <- lift (assess snapshot ref assistant) >>= except
      repair <- maybe (throwE ExecutionRevisionConflict) pure pending
      unless (repairDigest repair == digest && isJust verdict) (throwE ExecutionRevisionConflict)
      unless (repairLimitReached state.repairs snapshot.policy.outputRepairs || modelTurnLimitReached state.modelTurns snapshot.policy.maxModelTurns) (throwE OperationConflict)
      pure (state & #verdict .~ verdict)
    _ -> throwE OperationConflict

repairDigest :: Repair -> ExecutionDigest "repair"
repairDigest = executionDigestFor "shikigami.checked-repair/1" . toJSON

checkedOperationInput :: ReplayAccess -> ExecutionBinding -> ExecutionState -> ExecutionSnapshot -> OperationSpec -> Aeson.Value -> ExecutionCheck ()
checkedOperationInput access binding state snapshot specification input = case specification.kind of
  TypedDecision -> do
    work <- checkedDecode @DecisionWork input
    unless (state.next == NeedModel && state.cursor == initialRevision && programParameterDigest work.parameterState == work.prepared.program.parameterDigest && work.prepared.model == snapshot.selection.descriptor && work.prepared.policy == snapshot.selection.profile && work.prepared.workflowId == snapshot.runId && null snapshot.toolBindings) (throwE OperationConflict)
  ToolOperation -> do
    tool <- checkedDecode @ToolOperationInput input
    unless (state.next == NeedTool tool.response tool.position && specification.responsePosition == Just tool.position && specification.name == tool.invocation.name && specification.name == tool.binding.name && specification.recovery == tool.binding.recovery && specification.scopeDigest == toolScopeDigest tool.binding) (throwE OperationConflict)
    outcome <- checkedPayload access binding "operation-outcome" tool.response
    case outcome of
      ModelReturned assistant _ -> do
        offered <- lift (producingMenu access binding snapshot tool.response)
        _ <- except (validateToolInvocation snapshot.policy snapshot.toolBindings offered assistant tool.position)
        unless (take 1 (drop (toolPositionNumber tool.position) (toolInvocations assistant)) == [tool.invocation] && tool.binding `elem` snapshot.toolBindings) (throwE OperationConflict)
      _ -> throwE OperationConflict
  _ | isJust snapshot.inputBounds -> do
    repair <- case state.next of
      NeedModel -> pure Nothing
      NeedValidation response -> do
        when (isJust snapshot.completion && state.pendingReceipts /= noPendingReceipts) (throwE UnresolvedOperation)
        when (repairLimitReached state.repairs snapshot.policy.outputRepairs) (throwE ExecutionOutputInvalid)
        outcome <- checkedPayload access binding "operation-outcome" response
        case outcome of
          ModelReturned assistant _ -> do
            (proposed, _) <- lift (assess snapshot response assistant) >>= except
            when (isNothing proposed) (throwE OperationConflict)
            pure proposed
          _ -> throwE OperationConflict
      _ -> throwE OperationConflict
    window@(source, predecessor, summary) <- lift (modelReplayWindow access binding snapshot)
    choice <- if isJust snapshot.policy.backgroundSummary && isNothing repair then lift (summaryChoice Nothing access state binding snapshot window) else pure Nothing
    (expectedKind, expected) <- case choice of
      Just (Right candidate) -> pure (ModelTurn, candidate)
      Just (Left _) -> throwE ExecutionRevisionConflict
      Nothing -> except (prepareSnapshotInput snapshot repair source predecessor summary)
    unless (expectedKind == specification.kind && input == toJSON expected) (throwE OperationConflict)
    when (expectedKind == ModelSummary && progressNumber state.modelTurns + 2 > toInteger (policyNumber snapshot.policy.maxModelTurns)) (throwE (ResourceAdmissionRefused "summary requires another model turn"))
  ModelRepair -> case state.next of
    NeedValidation response -> do
      outcome <- checkedPayload access binding "operation-outcome" response
      case outcome of
        ModelReturned assistant _ -> case validateTerminalOutput snapshot.policy assistant of
          Left ExecutionOutputInvalid -> pure ()
          _ -> throwE OperationConflict
        _ -> throwE OperationConflict
    _ -> throwE OperationConflict
  _ -> unless (state.next == NeedModel) (throwE OperationConflict)

-- Reservation, prepared attempt and queue acceptance share this transaction.
-- The callback is the existing queue owner's transaction, not external IO.
submitExecutionAttemptWith :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.AttemptSubmission -> (Attempt.JobReference -> Transaction ()) -> Eff es (Either ExecutionError (Admission, Attempt.ExecutionAttempt))
submitExecutionAttemptWith = submitAttempt Nothing

-- Retirement of the unknown actual attempt, reservation of its replacement,
-- queue acceptance and reopening logical progress commit together. A refusal
-- leaves the original unresolved work and accounting untouched.
recoverExecutionAttemptWith :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> AttemptId -> Attempt.AttemptSubmission -> (Attempt.JobReference -> Transaction ()) -> Eff es (Either ExecutionError (Admission, Attempt.ExecutionAttempt))
recoverExecutionAttemptWith access expected previous = submitAttempt (Just previous) access expected

submitAttempt :: (ExecutionEffects es) => Maybe AttemptId -> ReplayAccess -> StateRevision "execution" -> Attempt.AttemptSubmission -> (Attempt.JobReference -> Transaction ()) -> Eff es (Either ExecutionError (Admission, Attempt.ExecutionAttempt))
submitAttempt retired access@(ReplayAccess execution _ _) expected submission enqueue = catchExecutionWith id do
  when (retired == Just submission.request.attemptId) (throwIO (ExecutionAbort AttemptConflict))
  (_, binding) <- readMetadata (getExecution execution)
  operation <- findOperation submission.request.operationId >>= maybe (throwIO (ExecutionAbort OperationMissing)) pure
  wakeRef <- either (throwIO . ExecutionAbort) pure (payloadReference wakeBody)
  let fingerprint = executionDigestFor "shikigami.execution-attempt/1" (toJSON (operation.fingerprint, submission.request, submission.modelCall, wakeRef))
      reference = Attempt.JobReference V1 execution submission.request.operationId submission.request.attemptId
      duplicate existing = if existing.executionId == execution && existing.operationId == submission.request.operationId && existing.request == submission.request && existing.fingerprint == fingerprint then Right (AlreadyAccepted, existing) else Left AttemptConflict
  old <- readMetadata (readRows (attemptKey submission.request.attemptId) selectExecutionAttempt)
  case old of
    Just existing -> pure (duplicate existing)
    Nothing -> do
      result <- persistChecked
        execution
        (if isJust retired then Generated.RetryExecution (Generated.RetryExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))) else advance execution expected)
        ( do
            checkedLockRoot binding.rootId
            checkedAdmissionRoot binding.rootId
            (current, actualBinding) <- checkedExecution execution
            _ <- checkedAccess access actualBinding
            checkedRevision expected current
            unless (current.activeOperation == Just operation.specification.operationId && operation.executionId == execution && current.cursor == operation.position) (throwE OperationConflict)
            snapshot <- checkedPayload @ExecutionSnapshot access actualBinding "snapshot" current.snapshot
            retiring <- case retired of
              Nothing -> do
                unless (current.phase == Active && isNothing operation.outcome && operation.uncertain == NotMarkedUncertain) (throwE OperationConflict)
                pure Nothing
              Just previousId -> do
                unless (current.phase == Unresolved && operation.uncertain == MarkedUncertain && operation.specification.recovery `elem` [RepeatableObservation, IdempotentEffect]) (throwE UnresolvedOperation)
                previous <- checkedAttempt (Attempt.JobReference V1 execution operation.specification.operationId previousId)
                unless (previous.phase == Attempt.AttemptUncertain && isNothing previous.lateReceipt && isJust previous.uncertainty && operation.outcome == previous.uncertainty) (throwE AttemptConflict)
                attempts <- checkedRows (operationKey operation.specification.operationId) listOperationAttempts
                unless (length (filter (\attempt -> attempt.phase == Attempt.AttemptSuperseded) attempts) < policyNumber snapshot.policy.recoveryAttempts) (throwE (ExecutionPolicyRefused "recovery attempt ceiling exhausted"))
                pure (Just previous)
            void (checkedStatement ("shikigami.execution-attempt:" <> attemptKey submission.request.attemptId) lockAttemptIdentity)
            collision <- checkedRows (attemptKey submission.request.attemptId) selectExecutionAttempt
            when (isJust collision) (throwE AttemptConflict)
            except (either (const (Left AttemptConflict)) Right (Resources.validateKey (attemptKey submission.request.attemptId)))
            (count, pending) <- checkedStatement (operationKey operation.specification.operationId) executionAttemptInventory
            when (isNothing retired && pending) (throwE AttemptConflict)
            when (count >= 1000) (throwE (ExecutionPolicyRefused "operation attempt storage ceiling exceeded"))
            resumeNext <-
              if isJust retired && operation.specification.kind == ToolOperation
                then do
                  input <- checkedPayload @ToolOperationInput access actualBinding "operation-input" operation.input
                  pure (NeedTool input.response input.position)
                else pure current.next
            now <- checkedStatement () currentTime
            checkedDispatchPermission now operation snapshot
            checkedSubmission access actualBinding snapshot operation submission
            pendingReceipts <- if isJust retiring then except (either (Left . ExecutionPolicyRefused) Right (advanceProgress current.pendingReceipts)) else pure current.pendingReceipts
            pure (current, actualBinding, snapshot, retiring, resumeNext, now, pendingReceipts)
        )
        \(current, actualBinding, snapshot, retiring, resumeNext, now, pendingReceipts) -> do
          forM_ retiring \previous -> do
            saveAttempt (previous & #phase .~ Attempt.AttemptSuperseded)
            Tx.statement (operationKey operation.specification.operationId, operation & #outcome .~ Nothing & #continuation .~ Nothing & #uncertain .~ NotMarkedUncertain) updateOperation
          -- Retirement changes pending membership. This integrity check must
          -- observe the tentative write and retain whole-transaction rollback.
          when (isJust retiring) do
            (_, pending) <- Tx.statement (operationKey operation.specification.operationId) executionAttemptInventory
            when pending (abort AttemptConflict)
          receipt <- case (operation.specification.kind, submission.modelCall) of
            (TypedDecision, Nothing) -> pure Nothing
            (ToolOperation, Nothing) -> do
              void (readPayload @ToolOperationInput access actualBinding "operation-input" operation.input)
              forM_ actualBinding.rootId \rootId -> do
                root <- Roots.inspectRootTx rootId >>= either (abort . ResourceAdmissionRefused . Text.pack . show) pure
                let request = Resources.OperationRequest operation.specification.operationId Nothing Resources.ToolOperation Map.empty (executionCoordinate (executionDigestText operation.fingerprint))
                Roots.reserveOperationsTx rootId root.revision [request] now >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
                Roots.beginAttemptTx rootId root.revision submission.request now >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
              pure Nothing
            (kind, Just prepared) | kind `elem` [ModelTurn, ModelRepair, ModelSummary] -> do
              reservation <- Calls.reserveSelectionCallTx snapshot.selection prepared.limits submission.request prepared.fingerprint now >>= either (abort . ResourceAdmissionRefused . Text.pack . show) pure
              case reservation of Calls.NewCall receipt -> pure (Just receipt); _ -> abort AttemptConflict
            _ -> abort AttemptConflict
          actualWake <- writePayload execution wakeBody
          unless (actualWake == wakeRef) (abort CorruptReplay)
          let attempt = Attempt.ExecutionAttempt V1 execution operation.specification.operationId submission.request fingerprint receipt wakeRef Attempt.AwaitingDispatch Nothing initialRevision Nothing Nothing Nothing Nothing
          Tx.statement (attemptKey submission.request.attemptId, execution.value, operationKey operation.specification.operationId, attempt) insertExecutionAttempt
          Capacity.registerTx (capacityRoot actualBinding execution) (capacityTicket reference.attemptId) >>= either (abort . capacityFailure) pure
          enqueue reference
          saveExecution (current & #revision .~ (advanceRevision expected) & #phase .~ Active & #next .~ resumeNext & #pendingReceipts .~ pendingReceipts)
      case result of
        Left (CheckFailed err) -> pure (Left err)
        _ -> do
          stored <- readMetadata (readRows (attemptKey submission.request.attemptId) selectExecutionAttempt)
          pure (maybe (Left ExecutionRevisionConflict) (case result of Right () -> fmap (\(_, attempt) -> (Accepted, attempt)) . duplicate; _ -> duplicate) stored)
  where
    wakeBody = envelope "execution-wake" (toJSON submission.wake)

inspectExecutionAttempt :: (ExecutionReadEffects es) => AttemptId -> Eff es (Either ExecutionError (Maybe Attempt.ExecutionAttempt))
inspectExecutionAttempt attempt = protected (readRows (attemptKey attempt) selectExecutionAttempt)

-- Rotation publishes a new generation's wake without changing the accepted
-- request/attempt fingerprint. Completion always signals the latest publication.
refreshExecutionWake :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.ExecutionWake -> Eff es (Either ExecutionError Admission)
refreshExecutionWake access@(ReplayAccess execution _ _) expected wake = catchExecutionWith id do
  (state, binding) <- readMetadata (getExecution execution)
  ref <- either (throwIO . ExecutionAbort) pure (payloadReference body)
  if state.wake == Just ref
    then pure (Right AlreadyAccepted)
    else do
      let command = if state.phase == Unresolved then Generated.MarkExecutionUnresolved (Generated.MarkExecutionUnresolvedData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))) else advance execution expected
      result <- persistChecked
        execution
        command
        ( do
            checkedLockRoot binding.rootId
            (current, actualBinding) <- checkedExecution execution
            _ <- checkedAccess access actualBinding
            checkedRevision expected current
            unless (current.phase `elem` [Active, Unresolved]) (throwE ExecutionNotActive)
            pure current
        )
        \current -> do
          actual <- writePayload execution body
          unless (actual == ref) (abort CorruptReplay)
          saveExecution (current & #revision .~ (advanceRevision expected) & #wake .~ Just ref)
      pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)
  where
    body = envelope "execution-wake" (toJSON wake)

-- Updating a wake hint grants no replay read or dispatch authority. This
-- restricted writer keeps accepted work observable after principal revocation.
refreshExecutionControlWake :: (ExecutionEffects es) => AgentIdentity -> ExecutionId -> StateRevision "execution" -> Attempt.ExecutionWake -> Eff es (Either ExecutionError Admission)
refreshExecutionControlWake identity execution expected wake = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution execution)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  now <- liftIO getCurrentTime
  refreshExecutionWake (ReplayAccess execution identity (addUTCTime 60 now)) expected wake

stopExecution :: (ExecutionEffects es) => AgentIdentity -> ExecutionId -> StateRevision "execution" -> Termination -> ExecutionError -> Eff es (Either ExecutionError Admission)
stopExecution identity execution expected termination reason = catchExecutionWith id do
  let cancelled = termination == StopAsCancelled
  (stored, binding) <- readMetadata (getExecution execution)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  if stored.phase `elem` [Failed, Cancelled] && stored.failure == Just reason
    then pure (Right AlreadyAccepted)
    else do
      let command = if stored.pendingReceipts /= noPendingReceipts then (if cancelled then Generated.CancelExecutionPendingReceipts (Generated.CancelExecutionPendingReceiptsData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))) else Generated.FailExecutionPendingReceipts (Generated.FailExecutionPendingReceiptsData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected))))) else if cancelled then Generated.CancelExecution (Generated.CancelExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))) else Generated.FailExecution (Generated.FailExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected))))
      result <- persistChecked
        execution
        command
        ( do
            checkedLockRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            unless (actualBinding.identity == identity) (throwE ExecutionIdentityConflict)
            checkedRevision expected state
            unless (state.phase `elem` [Active, Parked]) (throwE UnresolvedOperation)
            pendingOperation <- forM state.activeOperation \operationId -> do
              (_, pending) <- checkedStatement (operationKey operationId) executionAttemptInventory
              when pending (throwE UnresolvedOperation)
              operation <- checkedRows (operationKey operationId) lockOperation >>= maybe (throwE OperationMissing) pure
              unless (isNothing operation.outcome && operation.uncertain == NotMarkedUncertain) (throwE UnresolvedOperation)
              pure (operationId, operation)
            when cancelled do
              root <- maybe (throwE OperationConflict) pure actualBinding.rootId
              result <- lift (Roots.inspectRootTx root)
              status <- either (throwE . ResourceAdmissionRefused . Text.pack . show) pure result
              unless (status.cancelled == Resources.StopWork) (throwE OperationConflict)
            unless (Lazy.length (Aeson.encode reason) <= 1024) (throwE UnsupportedReplay)
            checkedState <- case reason of
              ExecutionTaskFailed response digest | not cancelled -> checkedTaskFailure actualBinding state response digest
              _ -> pure state
            pure (checkedState, pendingOperation)
        )
        \(state, pendingOperation) -> do
          forM_ pendingOperation \(operationId, operation) -> do
            denied <- writePayload execution (envelope "operation-outcome" (toJSON (OperationDenied "execution stopped before dispatch")))
            Tx.statement (operationKey operationId, operation & #outcome .~ Just denied & #continuation .~ Just WorkFinished) updateOperation
          ref <- writePayload execution (envelope "execution-failure" (toJSON reason))
          saveExecution (state & #revision .~ (advanceRevision expected) & #phase .~ (if cancelled then Cancelled else Failed) & #next .~ WorkFinished & #result .~ Just ref & #failure .~ Just reason & #activeOperation .~ Nothing)
      pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)

inspectOperationAttempts :: (ExecutionReadEffects es) => OperationId -> Eff es (Either ExecutionError [Attempt.ExecutionAttempt])
inspectOperationAttempts operation = protected (readRows (operationKey operation) listOperationAttempts)

-- The current tool group can only follow the most recent ordinary model
-- operation in this execution. A response digest alone is insufficient.
producingBindings :: (ExecutionReadEffects es) => ReplayAccess -> PayloadRef -> Eff es (Either ExecutionError [ToolBinding])
producingBindings access@(ReplayAccess execution _ _) response = protected do
  (state, binding) <- getExecution execution
  _ <- checkAccess access binding
  snapshot <- readPayload @ExecutionSnapshot access binding "snapshot" state.snapshot
  producingMenu access binding snapshot response

producingMenu :: ReplayAccess -> ExecutionBinding -> ExecutionSnapshot -> PayloadRef -> Transaction [ToolBinding]
producingMenu access@(ReplayAccess execution _ _) binding snapshot response
  | isNothing snapshot.policy.discovery = pure snapshot.toolBindings
  | otherwise = do
      operation <- readRows execution.value lastAcceptedModelOperation >>= maybe (abort CorruptReplay) pure
      unless (operation.executionId == execution && operation.outcome == Just response) (abort CorruptReplay)
      input <- readPayload @ModelOperationInput access binding "operation-input" operation.input
      menu <- either abort pure (acceptedMenu snapshot operation.specification.kind input)
      pure menu.bindings

-- Reconstruct from the last accepted model-facing checkpoint, then append its
-- response and following tool observations. Earlier accepted payloads remain
-- immutable and reachable through the previous model-input reference.
loadModelReplayWindow :: (ExecutionReadEffects es) => ReplayAccess -> Eff es (Either ExecutionError (ReplayContext, Maybe PayloadRef, Maybe (Operation, ModelOperationInput, ReplayAssistant)))
loadModelReplayWindow access@(ReplayAccess execution _ _) = protected do
  (state, binding) <- getExecution execution
  _ <- checkAccess access binding
  snapshot <- readPayload @ExecutionSnapshot access binding "snapshot" state.snapshot
  modelReplayWindow access binding snapshot

-- Admission repeats the same selection under the execution lock so a caller
-- cannot substitute a different response, coverage, correction or summary.
modelReplayWindow :: ReplayAccess -> ExecutionBinding -> ExecutionSnapshot -> Transaction (ReplayContext, Maybe PayloadRef, Maybe (Operation, ModelOperationInput, ReplayAssistant))
modelReplayWindow access@(ReplayAccess execution _ _) binding snapshot = do
  lastModel <- readRows execution.value lastAcceptedModelOperation
  (base, after, predecessor) <- case lastModel of
    Nothing -> pure (snapshot.initialContext, -1, Nothing)
    Just operation -> do
      input <- readPayload @ModelOperationInput access binding "operation-input" operation.input
      ref <- maybe (abort CorruptReplay) pure operation.outcome
      outcome <- readPayload @OperationOutcome access binding "operation-outcome" ref
      case outcome of
        ModelReturned assistant _ -> pure (input.view.context & #messages %~ (<> [AssistantTurn assistant]), revisionNumber operation.position, Just operation.input)
        _ -> abort CorruptReplay
  tail <- readRows (execution.value, fromInteger after) acceptedOperationsAfter
  entries <- traverse load tail
  let project budget = do
        context <- projectReceipts snapshot.policy budget base [pair | Right pair <- entries]
        -- Selection charges the entire escaped envelope, other observations,
        -- and the selected schemas. Shrink only the uncommitted preview.
        when (any pageable entries) (void (prepareSnapshotInput snapshot Nothing context predecessor Nothing))
        pure context
      fit budget = case project budget of
        Left ExecutionPolicyRefused {} | budget > 8 && any pageable entries -> fit (budget `div` 2)
        other -> other
      summaries = [summary | Left summary <- entries]
  when (isJust snapshot.inputBounds && length summaries > 1) (abort CorruptReplay)
  context <- either abort pure (fit 4096)
  pure (context, predecessor, listToMaybe (reverse summaries))
  where
    pageable (Right (_, RetainedResult {})) = True
    pageable _ = False
    load operation = do
      outcome <- maybe (abort CorruptReplay) (readPayload @OperationOutcome access binding "operation-outcome") operation.outcome
      case operation.specification.kind of
        ModelSummary -> do
          input <- readPayload @ModelOperationInput access binding "operation-input" operation.input
          case outcome of ModelReturned assistant _ -> pure (Left (operation, input, assistant)); _ -> abort CorruptReplay
        ToolOperation -> do
          input <- readPayload @ToolOperationInput access binding "operation-input" operation.input
          pure (Right (input, outcome))
        _ -> abort CorruptReplay

-- Only the protected source invocation supplies the binding to authorize.
-- The callback receives neither the result nor model-supplied coordinates.
readResultPage :: (ExecutionReadEffects es) => ReplayAccess -> Page.Cursor -> (ToolBinding -> IO Bool) -> Eff es (Either ExecutionError Page.Page)
readResultPage access@(ReplayAccess execution _ _) cursor authorize = do
  source <- protected do
    (state, binding) <- getExecution execution
    _ <- checkAccess access binding
    snapshot <- readPayload @ExecutionSnapshot access binding "snapshot" state.snapshot
    unless (state.phase == Active && isJust snapshot.policy.resultReader && cursor.source.execution == execution) (abort ReplayReadRefused)
    op <- readRows (operationKey cursor.source.operation) selectOperation >>= maybe (abort ReplayReadRefused) pure
    unless (op.executionId == execution && op.specification.kind == ToolOperation && op.specification.operationId == cursor.source.operation) (abort ReplayReadRefused)
    input <- readPayload @ToolOperationInput access binding "operation-input" op.input
    unless (input.binding `elem` snapshot.toolBindings && input.binding.name == op.specification.name && input.binding.recovery == RepeatableObservation && toolScopeDigest input.binding == op.specification.scopeDigest) (abort ReplayReadRefused)
    pure input.binding
  case source of
    Left _ -> pure (Left ReplayReadRefused)
    Right original -> do
      allowed <- liftIO (authorize original)
      if not allowed
        then pure (Left ReplayReadRefused)
        else protected do
          (state, binding) <- getExecution execution
          _ <- checkAccess access binding
          unless (state.phase == Active) (abort ReplayReadRefused)
          op <- readRows (operationKey cursor.source.operation) selectOperation >>= maybe (abort ReplayReadRefused) pure
          outcome <- maybe (abort ReplayReadRefused) (readPayload @OperationOutcome access binding "operation-outcome") op.outcome
          case outcome of
            RetainedResult result
              | [stream] <- filter (\s -> s.reference == cursor.source) result.streams ->
                  maybe (abort ReplayReadRefused) pure (Page.resume cursor stream)
            _ -> abort ReplayReadRefused

-- A page in the undelivered group must pass the same live check at every
-- transport attempt, even if its helper operation already committed.
pendingPages :: (ExecutionReadEffects es) => ReplayAccess -> Eff es (Either ExecutionError [(Page.Cursor, Page.Page)])
pendingPages access@(ReplayAccess execution _ _) = protected do
  (state, binding) <- getExecution execution
  _ <- checkAccess access binding
  unless (state.phase == Active) (abort ReplayReadRefused)
  latest <- readRows execution.value lastAcceptedModelOperation
  operations <- readRows (execution.value, maybe (-1) (fromInteger . revisionNumber . (.position)) latest) acceptedOperationsAfter
  outcomes <- traverse (readPayload @OperationOutcome access binding "operation-outcome") [ref | op <- operations, op.specification.kind == ToolOperation, Just ref <- [op.outcome]]
  pure [(cursor, page) | ReadPage cursor page <- outcomes]

-- Accepted state is a sufficient authority to publish its wake hint. This
-- method never returns the opaque token or grants new reads/dispatch authority,
-- so a revoked principal cannot strand an already committed outcome.
publishExecutionWake :: (ExecutionReadEffects es) => Attempt.JobReference -> Eff es (Either ExecutionError ())
publishExecutionWake reference = catchExecutionWith id do
  loaded <- protected do
    current <- getAttempt reference
    if current.phase == Attempt.AttemptSuperseded
      then pure Nothing
      else do
        unless (current.phase `elem` [Attempt.AttemptCommitted, Attempt.AttemptAbandoned, Attempt.AttemptUncertain]) (abort ExecutionNotActive)
        (state, binding) <- getExecution reference.executionId
        now <- Tx.statement () currentTime
        Just <$> readPayload (ReplayAccess reference.executionId binding.identity (addUTCTime 60 now)) binding "execution-wake" (fromMaybe current.wake state.wake)
  case loaded of
    Left err -> pure (Left err)
    Right Nothing -> pure (Right ())
    Right (Just wake) -> publishWake (Left reference) wake

-- Redelivery of an old foreground receipt may find a newer control wake.
-- Check its owner under the execution lock in the same transaction as the
-- journal append, including the gap after loading the protected token.
publishWake :: (ExecutionReadEffects es) => Either Attempt.JobReference Attempt.CandidateReference -> Attempt.ExecutionWake -> Eff es (Either ExecutionError ())
publishWake delivery wake = catchExecutionWith id do
  let reference = either id Attempt.notification delivery
  lookupAwakeable (awakeableIdToUuid wake.token) >>= \case
    Nothing -> pure (Left (ExecutionPolicyRefused "execution wake is unavailable"))
    Just row -> do
      generation <- currentGeneration (WorkflowName row.ownerWorkflowName) (WorkflowId row.ownerWorkflowId)
      if generation /= executionGenerationInt wake.generation
        then pure (Right ())
        else do
          now <- liftIO getCurrentTime
          append <- prepareJournalAppend (WorkflowName row.ownerWorkflowName) (WorkflowId row.ownerWorkflowId) (executionGenerationInt wake.generation) (StepRecorded (awakeableStepPrefix <> awakeableIdText wake.token) (toJSON reference) now)
          runTransaction do
            (state, _) <- getExecution reference.executionId
            joined <-
              if state.phase == Active && isNothing state.activeOperation && state.next == NeedModel
                then latestCandidate reference.executionId
                else pure Nothing
            let owns = case (delivery, joined >>= (.wait)) of
                  (Left _, Nothing) -> True
                  (Right ref, Just waiting) ->
                    (Attempt.candidateReference <$> joined) == Just ref
                      && maybe False (\c -> c.status `elem` [Attempt.Ready, Attempt.Discarded]) joined
                      && waiting.revision == state.revision
                      && waiting.generation == wake.generation
                      && Just waiting.wake == state.wake
                      && payloadReference (envelope "execution-wake" (toJSON wake)) == Right waiting.wake
                  _ -> False
            if not owns
              then pure (Right ())
              else do
                transitioned <- completeAwakeableTx (awakeableIdToUuid wake.token) (toJSON reference) now
                status <- lookupAwakeableStatusTx (awakeableIdToUuid wake.token)
                if transitioned || status == Just Completed
                  then
                    append >>= \case
                      JournalAppendConflict {} -> Tx.condemn >> pure (Left ExecutionStorageUnavailable)
                      _ -> pure (Right ())
                  else pure (Right ())

-- The queue's admitted identity can record a conditional pre-dispatch refusal
-- even after revocation. No protected replay body is read or returned here.
refuseUndispatchedExecutionAttempt :: (ExecutionEffects es) => AgentIdentity -> StateRevision "execution" -> Attempt.JobReference -> Eff es (Either ExecutionError Admission)
refuseUndispatchedExecutionAttempt identity expected reference = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution reference.executionId)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  now <- liftIO getCurrentTime
  abandonExecutionAttempt (ReplayAccess reference.executionId identity now) expected reference

-- | A claim with no process instance. Its permit is never reclaimed, so this
-- suits in-process claimants (tests); executors claim through
-- 'claimExecutionAttemptAs'.
claimExecutionAttempt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.JobReference -> ClaimOwner -> Int -> Eff es (Either ExecutionError Attempt.ClaimResult)
claimExecutionAttempt = claimExecutionAttemptAs Nothing

-- | Claim under the claimant's process instance. Before admission, the claim
-- reclaims the permits that stopped instances left behind (ADR 0132), so a
-- killed executor cannot hold capacity that its own recovery needs.
claimExecutionAttemptAs :: (ExecutionEffects es) => Maybe ExecutorInstance -> ReplayAccess -> StateRevision "execution" -> Attempt.JobReference -> ClaimOwner -> Int -> Eff es (Either ExecutionError Attempt.ClaimResult)
claimExecutionAttemptAs claimant access@(ReplayAccess execution _ _) expected reference owner seconds = catchExecutionWith id do
  unless (reference.format == V1 && reference.executionId == execution && seconds >= 1 && seconds <= 3600) (throwIO (ExecutionAbort AttemptConflict))
  (_, binding) <- readMetadata (getExecution execution)
  previous <- readMetadata (readRows (attemptKey reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (matchesReference reference previous) (throwIO (ExecutionAbort AttemptConflict))
  now <- liftIO getCurrentTime
  let observation
        | previous.phase `elem` [Attempt.AttemptCommitted, Attempt.AttemptAbandoned, Attempt.AttemptSuperseded] = Just Attempt.AttemptFinished
        | previous.phase == Attempt.AttemptUncertain || (previous.phase == Attempt.DispatchStarted && maybe True (now >=) previous.expiresAt) = Just Attempt.AttemptNeedsReconciliation
        | previous.phase == Attempt.DispatchStarted || (previous.phase == Attempt.Claimed && maybe False (now <) previous.expiresAt) = Just Attempt.AttemptBusy
        | otherwise = Nothing
  case observation of
    Just value -> pure (Right value)
    Nothing -> do
      result <- persistChecked
        execution
        (advance execution expected)
        ( do
            checkedLockRoot binding.rootId
            checkedAdmissionRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            _ <- checkedAccess access actualBinding
            checkedRevision expected state
            unless (state.phase == Active && state.activeOperation == Just reference.operationId) (throwE OperationConflict)
            current <- checkedAttempt reference
            instant <- checkedStatement () currentTime
            unless (current == previous && (current.phase == Attempt.AwaitingDispatch || (current.phase == Attempt.Claimed && maybe False (instant >=) current.expiresAt))) (throwE AttemptClaimLost)
            -- Old accepted attempts are enrolled on first claim. The same
            -- transaction replaces only a verified expired undispatched claim.
            lift reclaimStoppedPermits
            registered <- lift (Capacity.registerTx (capacityRoot actualBinding execution) (capacityTicket reference.attemptId))
            either (throwE . capacityFailure) pure registered
            admitted <- lift (Capacity.admitTx (capacityTicket reference.attemptId) owner current.owner claimant)
            permit <- either (throwE . capacityFailure) pure admitted
            unless permit (throwE ExecutionCapacityUnavailable)
            pure (state, current, instant)
        )
        \(state, current, instant) -> do
          let claimed = current & #phase .~ Attempt.Claimed & #owner .~ Just owner & #generation .~ (advanceRevision current.generation) & #expiresAt .~ Just (addUTCTime (fromIntegral seconds) instant)
          saveAttempt claimed
          saveExecution (state & #revision .~ (advanceRevision expected))
      pure case result of
        Right () -> Right (Attempt.ClaimGranted (Attempt.AttemptClaim reference owner (advanceRevision previous.generation)))
        Left (CheckFailed err) -> Left err
        Left EventRejected -> Left ExecutionRevisionConflict

-- | Trusted executor cleanup, only after its local dispatch has returned or
-- unwound. Lease expiry alone never calls this. Root uncertainty remains held;
-- this releases only the now-stopped local executor's exact runtime permit.
releaseStoppedExecutionAttempt :: (ExecutionEffects es) => Attempt.AttemptClaim -> Eff es (Either ExecutionError ())
releaseStoppedExecutionAttempt claim = catchExecutionWith id do
  let execution = claim.reference.executionId
  (_, binding) <- readMetadata (getExecution execution)
  runTransaction do
    lockRoot binding.rootId
    (_, actual) <- getExecution execution
    unless (actual == binding) (abort AttemptClaimLost)
    current <- getAttempt claim.reference
    unless (claimMatches claim current && current.phase `elem` [Attempt.DispatchStarted, Attempt.AttemptCommitted, Attempt.AttemptUncertain, Attempt.AttemptSuperseded, Attempt.AttemptAbandoned]) (abort AttemptClaimLost)
    releaseCapacity current
  pure (Right ())

-- Only a successful transition from Claimed may run IO. Repeated start calls
-- return AlreadyAccepted, which is observation and never dispatch permission.
startExecutionAttempt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.AttemptClaim -> Eff es (Either ExecutionError Admission)
startExecutionAttempt access@(ReplayAccess execution _ _) expected claim = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution execution)
  previous <- readMetadata (readRows (attemptKey claim.reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  if claimMatches claim previous && previous.phase == Attempt.DispatchStarted
    then pure (Right AlreadyAccepted)
    else do
      result <- persistChecked
        execution
        (advance execution expected)
        ( do
            checkedLockRoot binding.rootId
            checkedAdmissionRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            _ <- checkedAccess access actualBinding
            checkedRevision expected state
            unless (state.phase == Active && state.activeOperation == Just claim.reference.operationId) (throwE OperationConflict)
            current <- checkedAttempt claim.reference
            now <- checkedStatement () currentTime
            unless (claimMatches claim current && current.phase == Attempt.Claimed && maybe False (now <) current.expiresAt) (throwE AttemptClaimLost)
            operation <- checkedRows (operationKey current.operationId) lockOperation >>= maybe (throwE OperationMissing) pure
            snapshot <- checkedPayload access actualBinding "snapshot" state.snapshot
            checkedDispatchPermission now operation snapshot
            pure (state, current)
        )
        \(state, current) -> do
          saveAttempt (current & #phase .~ Attempt.DispatchStarted)
          saveExecution (state & #revision .~ (advanceRevision expected))
      pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)

checkStartedExecutionAttempt :: (ExecutionReadEffects es) => ReplayAccess -> Attempt.AttemptClaim -> Eff es (Either ExecutionError ())
checkStartedExecutionAttempt access@(ReplayAccess execution _ _) claim = protected do
  (_, binding) <- readRows execution.value selectExecution >>= maybe (abort ExecutionMissing) pure
  lockRoot binding.rootId
  validateAdmissionRoot binding.rootId
  (state, actualBinding) <- getExecution execution
  _ <- checkAccess access actualBinding
  unless (state.phase == Active && state.activeOperation == Just claim.reference.operationId) (abort OperationConflict)
  current <- getAttempt claim.reference
  now <- Tx.statement () currentTime
  unless (claimMatches claim current && current.phase == Attempt.DispatchStarted && maybe False (now <) current.expiresAt) (abort AttemptClaimLost)
  operation <- readRows (operationKey current.operationId) lockOperation >>= maybe (abort OperationMissing) pure
  forM_ operation.permission \permission -> unless (permission.resolution == Just PermissionApproved && now < permission.expiresAt) (abort (ExecutionPolicyRefused "tool permission is unavailable or expired"))

-- A conditional refusal before dispatch is known to have made no external
-- call. It releases active capacity, retains the accounted attempt and permits
-- a safe new transport attempt under the same logical operation key.
abandonExecutionAttempt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.JobReference -> Eff es (Either ExecutionError Admission)
abandonExecutionAttempt access@(ReplayAccess execution _ _) expected reference = catchExecutionWith id do
  unless (reference.executionId == execution) (throwIO (ExecutionAbort AttemptConflict))
  previous <- readMetadata (readRows (attemptKey reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (matchesReference reference previous) (throwIO (ExecutionAbort AttemptConflict))
  if previous.phase == Attempt.AttemptAbandoned
    then pure (Right AlreadyAccepted)
    else do
      (_, binding) <- readMetadata (getExecution execution)
      result <- persistChecked
        execution
        (advance execution expected)
        ( do
            checkedLockRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            checkedOutcomeIdentity access actualBinding
            checkedRevision expected state
            unless (state.phase == Active && state.activeOperation == Just reference.operationId) (throwE OperationConflict)
            current <- checkedAttempt reference
            unless (current == previous && current.phase `elem` [Attempt.AwaitingDispatch, Attempt.Claimed]) (throwE AttemptClaimLost)
            pure (state, actualBinding, current)
        )
        \(state, actualBinding, current) -> do
          let terminal = Calls.CallOutcome Calls.CallRefused Map.empty [] Nothing Nothing Nothing
              receipt = Attempt.AttemptResult (OperationDenied "attempt refused before dispatch") state.next (terminal <$ current.call)
          case current.call of
            Just call -> Calls.finishSelectionCallTx call terminal >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
            Nothing -> settleWrapperAttempt actualBinding current (Resources.KnownUsage zeroModelBilling)
          ref <- writePayload execution (envelope "attempt-result" (toJSON receipt))
          releaseCapacity current
          saveAttempt (current & #phase .~ Attempt.AttemptAbandoned & #outcome .~ Just ref)
          saveExecution (state & #revision .~ (advanceRevision expected))
      pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)

completeExecutionAttempt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.AttemptClaim -> Attempt.AttemptResult -> Eff es (Either ExecutionError Admission)
completeExecutionAttempt access@(ReplayAccess execution _ _) expected claim result = catchExecutionWith id do
  previous <- readMetadata (readRows (attemptKey claim.reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (claim.reference.executionId == execution && claimMatches claim previous) (throwIO (ExecutionAbort AttemptClaimLost))
  when (previous.phase `elem` [Attempt.AttemptUncertain, Attempt.AttemptSuperseded]) (throwIO (ExecutionAbort AttemptClaimLost))
  ref <- either (throwIO . ExecutionAbort) pure (payloadReference body)
  if previous.phase == Attempt.AttemptCommitted
    then pure (if previous.outcome == Just ref then Right AlreadyAccepted else Left AttemptConflict)
    else do
      let accounting = case (previous.call, result.accounting) of (Just receipt, Just outcome) -> Just (receipt, outcome); _ -> Nothing
      unless (isJust previous.call == isJust result.accounting && maybe True (\outcome -> outcome.phase /= Calls.CallTransportUnknown) result.accounting) (throwIO (ExecutionAbort AttemptConflict))
      recordOutcomeAndAdvanceWith access expected previous.operationId result.outcome result.next accounting do
        current <- getAttempt claim.reference
        now <- Tx.statement () currentTime
        unless (claimMatches claim current && current.phase == Attempt.DispatchStarted && maybe False (now <) current.expiresAt) (abort AttemptClaimLost)
        case result.outcome of OperationUnresolved {} -> abort AttemptConflict; _ -> pure ()
        (_, binding) <- getExecution execution
        when (isNothing previous.call) (settleWrapperAttempt binding previous (toolSettlement result.outcome previous.request))
        actual <- writePayload execution body
        unless (actual == ref) (abort CorruptReplay)
        releaseCapacity current
        saveAttempt (current & #phase .~ Attempt.AttemptCommitted & #outcome .~ Just ref)
        pure (Right ())
  where
    body = envelope "attempt-result" (toJSON result)

markExpiredExecutionAttemptUncertain :: (ExecutionEffects es) => AgentIdentity -> StateRevision "execution" -> Attempt.JobReference -> Eff es (Either ExecutionError Admission)
markExpiredExecutionAttemptUncertain identity expected reference = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution reference.executionId)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  attempt <- readMetadata (readRows (attemptKey reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  now <- liftIO getCurrentTime
  unless (matchesReference reference attempt && attempt.phase == Attempt.DispatchStarted && maybe False (now >=) attempt.expiresAt) (throwIO (ExecutionAbort AttemptClaimLost))
  owner <- maybe (throwIO (ExecutionAbort AttemptClaimLost)) pure attempt.owner
  let claim = Attempt.AttemptClaim reference owner attempt.generation
  markExecutionAttemptUncertain (ReplayAccess reference.executionId identity now) expected claim

markExecutionAttemptUncertain :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.AttemptClaim -> Eff es (Either ExecutionError Admission)
markExecutionAttemptUncertain access@(ReplayAccess execution _ _) expected claim = catchExecutionWith id do
  previous <- readMetadata (readRows (attemptKey claim.reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (claim.reference.executionId == execution && claimMatches claim previous) (throwIO (ExecutionAbort AttemptClaimLost))
  if previous.phase `elem` [Attempt.AttemptUncertain, Attempt.AttemptSuperseded]
    then pure (Right AlreadyAccepted)
    else do
      (state, _) <- readMetadata (getExecution execution)
      let accounting = (\receipt -> (receipt, Calls.CallOutcome Calls.CallTransportUnknown Map.empty [] Nothing Nothing Nothing)) <$> previous.call
      recordOutcomeAndAdvanceWith access expected previous.operationId (OperationUnresolved "executor dispatch outcome is unavailable") state.next accounting do
        current <- getAttempt claim.reference
        unless (claimMatches claim current && current.phase == Attempt.DispatchStarted) (abort AttemptClaimLost)
        (_, binding) <- getExecution execution
        when (isNothing current.call) (settleWrapperAttempt binding current (Resources.UnknownUsage "executor dispatch outcome is unavailable"))
        unknownRef <- require (outcomeReference (OperationUnresolved "executor dispatch outcome is unavailable"))
        saveAttempt (current & #phase .~ Attempt.AttemptUncertain & #uncertainty .~ Just unknownRef)
        pure (Right ())

-- A former owner retains its actual receipt without changing the chosen
-- logical result. Superseded receipts settle only their own actual accounting.
recordLateExecutionReceipt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.AttemptClaim -> Attempt.AttemptResult -> Eff es (Either ExecutionError Admission)
recordLateExecutionReceipt access@(ReplayAccess execution _ _) expected claim receipt = catchExecutionWith id do
  previous <- readMetadata (readRows (attemptKey claim.reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  if previous.phase == Attempt.AttemptSuperseded
    then recordSupersededReceipt access expected claim receipt
    else do
      unless (claim.reference.executionId == execution && claimMatches claim previous && previous.phase == Attempt.AttemptUncertain) (throwIO (ExecutionAbort AttemptClaimLost))
      ref <- either (throwIO . ExecutionAbort) pure (payloadReference body)
      case previous.lateReceipt of
        Just existing -> pure (if existing == ref then Right AlreadyAccepted else Left AttemptConflict)
        Nothing -> do
          (_, binding) <- readMetadata (getExecution execution)
          result <- persistChecked
            execution
            (Generated.MarkExecutionUnresolved (Generated.MarkExecutionUnresolvedData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))))
            ( do
                checkedLockRoot binding.rootId
                (state, actualBinding) <- checkedExecution execution
                checkedOutcomeIdentity access actualBinding
                checkedRevision expected state
                unless (state.phase == Unresolved && state.activeOperation == Just previous.operationId) (throwE OperationConflict)
                current <- checkedAttempt claim.reference
                unless (current == previous && claimMatches claim current) (throwE AttemptClaimLost)
                pure (state, current)
            )
            \(state, current) -> do
              actual <- writePayload execution body
              unless (actual == ref) (abort CorruptReplay)
              saveAttempt (current & #lateReceipt .~ Just ref)
              saveExecution (state & #revision .~ (advanceRevision expected))
          pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)
  where
    body = envelope "late-attempt-receipt" (toJSON receipt)

-- Trusted independent providers call this only after validating their retained
-- factual receipt. Socket/model callers must never supply the result body.
-- Like factual control reconciliation, this returns metadata and no replay
-- permit. It confers neither fresh dispatch nor protected replay-read authority.
recordIndependentToolReceipt :: (ExecutionEffects es) => AgentIdentity -> StateRevision "execution" -> Attempt.AttemptClaim -> Attempt.AttemptResult -> Eff es (Either ExecutionError Admission)
recordIndependentToolReceipt identity expected claim receipt = catchExecutionWith id do
  let execution = claim.reference.executionId
  (_, binding) <- readMetadata (getExecution execution)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  previous <- readMetadata (readRows (attemptKey claim.reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (claimMatches claim previous && isNothing previous.call && isNothing receipt.accounting) (throwIO (ExecutionAbort AttemptConflict))
  operation <- readMetadata (readRows (operationKey previous.operationId) selectOperation) >>= maybe (throwIO (ExecutionAbort OperationMissing)) pure
  unless (operation.executionId == execution && operation.specification.kind == ToolOperation) (throwIO (ExecutionAbort AttemptConflict))
  case receipt.outcome of
    ToolReturned {} -> pure ()
    RichToolReturned {} -> pure ()
    _ -> throwIO (ExecutionAbort AttemptConflict)
  case receipt.next of
    NeedModel -> pure ()
    NeedTool _ position | position > firstToolPosition -> pure ()
    _ -> throwIO (ExecutionAbort AttemptConflict)
  if previous.phase == Attempt.AttemptCommitted
    then do
      reference <- either (throwIO . ExecutionAbort) pure (payloadReference (envelope "attempt-result" (toJSON receipt)))
      pure (if previous.outcome == Just reference then Right AlreadyAccepted else Left AttemptConflict)
    else do
      now <- liftIO getCurrentTime
      recordLateExecutionReceipt (ReplayAccess execution identity now) expected claim receipt

-- A superseded owner's receipt settles that actual attempt only. The logical
-- operation, chosen result and cursor remain exactly as the replacement left
-- them, including after the execution child has completed.
recordSupersededReceipt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.AttemptClaim -> Attempt.AttemptResult -> Eff es (Either ExecutionError Admission)
recordSupersededReceipt access@(ReplayAccess execution _ _) expected claim receipt = do
  (stored, binding) <- readMetadata (getExecution execution)
  previous <- readMetadata (readRows (attemptKey claim.reference.attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (claim.reference.executionId == execution && claimMatches claim previous && previous.phase == Attempt.AttemptSuperseded) (throwIO (ExecutionAbort AttemptClaimLost))
  ref <- either (throwIO . ExecutionAbort) pure (payloadReference body)
  case previous.lateReceipt of
    Just old -> pure (if old == ref then Right AlreadyAccepted else Left AttemptConflict)
    Nothing -> do
      result <- persistChecked
        execution
        (Generated.SettleExecutionReceipt (Generated.SettleExecutionReceiptData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected))) (progressNumber stored.pendingReceipts - 1)))
        ( do
            checkedLockRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            checkedOutcomeIdentity access actualBinding
            checkedRevision expected state
            unless (state.pendingReceipts /= noPendingReceipts && state.pendingReceipts == stored.pendingReceipts) (throwE AttemptConflict)
            current <- checkedAttempt claim.reference
            unless (current == previous && claimMatches claim current) (throwE AttemptClaimLost)
            operation <- checkedRows (operationKey current.operationId) lockOperation >>= maybe (throwE OperationMissing) pure
            checkedAttemptReceipt access actualBinding operation receipt
            pendingReceipts <- except (either (const (Left AttemptConflict)) Right (previousProgress state.pendingReceipts))
            pure (state, actualBinding, current, pendingReceipts)
        )
        \(state, actualBinding, current, pendingReceipts) -> do
          settleRetainedReceipt actualBinding current receipt
          actual <- writePayload execution body
          unless (actual == ref) (abort CorruptReplay)
          resultRef <- writePayload execution (envelope "attempt-result" (toJSON receipt))
          saveAttempt (current & #lateReceipt .~ Just ref & #outcome .~ Just resultRef)
          saveExecution (state & #revision .~ (advanceRevision expected) & #pendingReceipts .~ pendingReceipts)
      pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)
  where
    body = envelope "late-attempt-receipt" (toJSON receipt)

checkSummaryNext :: ReplayAccess -> ExecutionBinding -> Operation -> OperationOutcome -> NextWork -> Transaction ()
checkSummaryNext access binding operation outcome next = case outcome of
  ModelReturned {} | operation.specification.kind == ModelSummary -> do
    input <- readPayload @ModelOperationInput access binding "operation-input" operation.input
    unless (next == summaryContinuation input) (abort OperationConflict)
  _ -> pure ()

checkedAttemptReceipt :: ReplayAccess -> ExecutionBinding -> Operation -> Attempt.AttemptResult -> ExecutionCheck ()
checkedAttemptReceipt access binding operation receipt = do
  lift (checkSummaryNext access binding operation receipt.outcome receipt.next)
  case receipt.outcome of
    DecisionReturned {} -> unless (operation.specification.kind == TypedDecision && isNothing receipt.accounting) (throwE AttemptConflict)
    ModelReturned {} -> unless (operation.specification.kind `elem` [ModelTurn, ModelRepair, ModelSummary] && isJust receipt.accounting) (throwE AttemptConflict)
    RichToolReturned {} -> unless (operation.specification.kind == ToolOperation && isNothing receipt.accounting) (throwE AttemptConflict)
    RetainedResult {} -> unless (operation.specification.kind == ToolOperation && isNothing receipt.accounting) (throwE AttemptConflict)
    ReadPage {} -> unless (operation.specification.kind == ToolOperation && isNothing receipt.accounting) (throwE AttemptConflict)
    ToolReturned {} -> unless (operation.specification.kind == ToolOperation && isNothing receipt.accounting) (throwE AttemptConflict)
    OperationDenied {} -> pure ()
    _ -> throwE AttemptConflict
  when (maybe False (\accounting -> accounting.phase == Calls.CallTransportUnknown) receipt.accounting) (throwE AttemptConflict)

settleRetainedReceipt :: ExecutionBinding -> Attempt.ExecutionAttempt -> Attempt.AttemptResult -> Transaction ()
settleRetainedReceipt binding attempt receipt = do
  case (attempt.call, receipt.accounting) of
    (Just call, Just terminal) -> Calls.reconcileSelectionCallTx call terminal >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
    (Nothing, Nothing) -> do
      operation <- readRows (operationKey attempt.operationId) lockOperation >>= maybe (abort OperationMissing) pure
      unless (operation.specification.kind == TypedDecision) $ forM_ binding.rootId \root -> Roots.reconcileSettlementTx root attempt.request.attemptId (toolSettlement receipt.outcome attempt.request) >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
    _ -> abort AttemptConflict
  releaseCapacity attempt

-- Reconciliation consumes the retained former owner's actual receipt. It
-- never samples another result, dispatches IO or invents zero measurements.
reconcileExecutionAttempt :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> AttemptId -> Eff es (Either ExecutionError Admission)
reconcileExecutionAttempt access@(ReplayAccess execution _ _) expected attemptId = catchExecutionWith id do
  previous <- readMetadata (readRows (attemptKey attemptId) selectExecutionAttempt) >>= maybe (throwIO (ExecutionAbort AttemptMissing)) pure
  unless (previous.executionId == execution) (throwIO (ExecutionAbort AttemptConflict))
  if previous.phase `elem` [Attempt.AttemptCommitted, Attempt.AttemptSuperseded] && isJust previous.lateReceipt
    then pure (Right AlreadyAccepted)
    else do
      (_, binding) <- readMetadata (getExecution execution)
      result <- persistChecked
        execution
        (Generated.ReconcileExecution (Generated.ReconcileExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))))
        ( do
            checkedLockRoot binding.rootId
            (state, actualBinding) <- checkedExecution execution
            checkedOutcomeIdentity access actualBinding
            checkedRevision expected state
            unless (state.phase == Unresolved && state.activeOperation == Just previous.operationId) (throwE OperationConflict)
            current <- checkedRows (attemptKey attemptId) lockExecutionAttempt >>= maybe (throwE AttemptMissing) pure
            unless (current == previous && current.phase == Attempt.AttemptUncertain) (throwE AttemptConflict)
            late <- maybe (throwE UnresolvedOperation) pure current.lateReceipt
            now <- checkedStatement () currentTime
            receipt <- checkedPayload @Attempt.AttemptResult (ReplayAccess execution actualBinding.identity (addUTCTime 60 now)) actualBinding "late-attempt-receipt" late
            operation <- checkedRows (operationKey current.operationId) lockOperation >>= maybe (throwE OperationMissing) pure
            unless (operation.uncertain == MarkedUncertain && operation.outcome == current.uncertainty && isJust current.uncertainty) (throwE OperationConflict)
            checkedAttemptReceipt access actualBinding operation receipt
            pure (state, actualBinding, current, receipt, operation)
        )
        \(state, actualBinding, current, receipt, operation) -> do
          settleRetainedReceipt actualBinding current receipt
          outcomeRef <- writePayload execution (envelope "operation-outcome" (toJSON receipt.outcome))
          resultRef <- writePayload execution (envelope "attempt-result" (toJSON receipt))
          Tx.statement (operationKey current.operationId, operation & #outcome .~ Just outcomeRef & #continuation .~ Just receipt.next & #uncertain .~ NotMarkedUncertain) updateOperation
          saveAttempt (current & #phase .~ Attempt.AttemptCommitted & #outcome .~ Just resultRef)
          saveExecution (state & #revision .~ (advanceRevision expected) & #phase .~ Active & #activeOperation .~ Nothing & #cursor .~ (advanceRevision state.cursor) & #next .~ receipt.next)
      pure (case result of Right () -> Right Accepted; Left (CheckFailed err) -> Left err; Left EventRejected -> Left ExecutionRevisionConflict)

-- Applying a retained receipt records accepted facts and returns admission
-- metadata only, including when its principal can no longer read replay bodies.
reconcileExecutionControlAttempt :: (ExecutionEffects es) => AgentIdentity -> ExecutionId -> StateRevision "execution" -> AttemptId -> Eff es (Either ExecutionError Admission)
reconcileExecutionControlAttempt identity execution expected attempt = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution execution)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ExecutionIdentityConflict))
  now <- liftIO getCurrentTime
  reconcileExecutionAttempt (ReplayAccess execution identity now) expected attempt

matchesReference :: Attempt.JobReference -> Attempt.ExecutionAttempt -> Bool
matchesReference reference attempt = reference.format == V1 && reference.executionId == attempt.executionId && reference.operationId == attempt.operationId && reference.attemptId == attempt.request.attemptId

claimMatches :: Attempt.AttemptClaim -> Attempt.ExecutionAttempt -> Bool
claimMatches claim attempt = matchesReference claim.reference attempt && attempt.owner == Just claim.owner && attempt.generation == claim.generation

getAttempt :: Attempt.JobReference -> Transaction Attempt.ExecutionAttempt
getAttempt reference = do
  attempt <- readRows (attemptKey reference.attemptId) lockExecutionAttempt >>= maybe (abort AttemptMissing) pure
  unless (matchesReference reference attempt) (abort AttemptConflict)
  pure attempt

saveAttempt :: Attempt.ExecutionAttempt -> Transaction ()
saveAttempt attempt = Tx.statement (attemptKey attempt.request.attemptId, operationKey attempt.operationId, attempt) updateExecutionAttempt

capacityTicket :: AttemptId -> Text
capacityTicket identifier = "attempt:" <> attemptKey identifier

capacityRoot :: ExecutionBinding -> ExecutionId -> Text
capacityRoot binding execution = maybe ("execution:" <> execution.value) executionRootIdText binding.rootId

capacityFailure :: Capacity.CapacityError -> ExecutionError
capacityFailure = \case
  Capacity.CapacityCorrupt -> CorruptReplay
  Capacity.CapacityConflict -> AttemptClaimLost
  Capacity.CapacityUnavailable -> ExecutionCapacityUnavailable

-- | Reclaim the runtime permits of attempts whose process instance has
-- stopped. Root usage stays charged: only the stopped executor's occupancy is
-- released. An undispatched claim keeps its permit, because its next claim
-- transfers it from the expired owner; a ticket naming no retained attempt is
-- left alone.
reclaimStoppedPermits :: Transaction ()
reclaimStoppedPermits = do
  stopped <- Capacity.stoppedTicketsTx >>= either (abort . capacityFailure) pure
  forM_ stopped \ticket -> forM_ (Text.stripPrefix "summary:" ticket) \key -> do
    stored <- readRows key (preparable "SELECT state FROM shikigami.execution_summary_candidates WHERE attempt_id=$1" textParam (D.rowMaybe jsonRow))
    forM_ stored \candidate -> unless (unsent candidate) (Capacity.reclaimTx ticket >>= either (abort . capacityFailure) pure)
  forM_ stopped \ticket -> forM_ (Text.stripPrefix "attempt:" ticket) \key ->
    readRows key selectExecutionAttempt >>= \case
      Just attempt | attempt.phase `notElem` [Attempt.AwaitingDispatch, Attempt.Claimed] -> Capacity.reclaimTx ticket >>= either (abort . capacityFailure) pure
      _ -> pure ()

releaseCapacity :: Attempt.ExecutionAttempt -> Transaction ()
releaseCapacity attempt = do
  (_, binding) <- getExecution attempt.executionId
  Capacity.registerTx (capacityRoot binding attempt.executionId) (capacityTicket attempt.request.attemptId) >>= either (abort . capacityFailure) pure
  Capacity.releaseTx (capacityTicket attempt.request.attemptId) attempt.owner >>= either (abort . capacityFailure) pure

attemptKey :: AttemptId -> Text
attemptKey = attemptIdText

recordOutcomeAndAdvance :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> OperationId -> OperationOutcome -> NextWork -> Maybe (Calls.CallReceipt, Calls.CallOutcome) -> Eff es (Either ExecutionError Admission)
recordOutcomeAndAdvance access revision operation outcome next accounting = recordOutcomeAndAdvanceWith access revision operation outcome next accounting (pure (Right ()))

-- The final transaction hook admits claim/fence checks and deliberate fault
-- injection. A refusal rolls back lifecycle, payload, cursor and accounting.
recordOutcomeAndAdvanceWith :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> OperationId -> OperationOutcome -> NextWork -> Maybe (Calls.CallReceipt, Calls.CallOutcome) -> Transaction (Either ExecutionError ()) -> Eff es (Either ExecutionError Admission)
recordOutcomeAndAdvanceWith access@(ReplayAccess execution _ _) expected operationId outcome next accounting finalCheck = catchExecutionWith id do
  previous <- findOperation operationId
  case (previous, payloadReference body) of
    (Nothing, _) -> pure (Left OperationMissing)
    (_, Left err) -> pure (Left err)
    (Just operation, Right ref)
      | ModelReturned {} <- outcome, isNothing accounting -> pure (Left OperationConflict)
      | operation.executionId /= execution -> pure (Left OperationConflict)
      | operation.outcome == Just ref && operation.continuation == Just next -> pure (Right AlreadyAccepted)
      | isJust operation.outcome -> pure (Left OperationConflict)
      | otherwise -> do
          stored <- readMetadata (readRows execution.value selectExecution)
          case stored of
            Nothing -> pure (Left ExecutionMissing)
            Just (_, binding) -> do
              let unresolved = case outcome of OperationUnresolved {} -> MarkedUncertain; _ -> NotMarkedUncertain
                  command = if unresolved == MarkedUncertain then Generated.MarkExecutionUnresolved (Generated.MarkExecutionUnresolvedData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))) else advance execution expected
              let precondition = outcomePrecondition access expected operation outcome accounting binding
              result <- persistGuarded execution command precondition do
                -- The precondition retains root/execution/operation row locks.
                -- Reread transaction-local state rather than retaining callback cells.
                (state, actualBinding) <- getExecution execution
                checkSummaryNext access actualBinding operation outcome next
                case outcome of
                  DecisionReturned decision -> do
                    work <- readPayload @DecisionWork access actualBinding "operation-input" operation.input
                    unless (decision.preparationId == work.prepared.identity && decision.program == work.prepared.program && next == NeedValidation ref) (abort OperationConflict)
                  _ -> pure ()
                forM_ accounting \(receipt, terminal) ->
                  Calls.finishSelectionCallTx receipt terminal >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
                actual <- writePayload execution body
                unless (actual == ref) (abort CorruptReplay)
                Tx.statement (operationKey operationId, operation & #outcome .~ Just ref & #continuation .~ Just next & #uncertain .~ unresolved) updateOperation
                saveExecution (state & #revision .~ (advanceRevision expected) & #cursor .~ (if unresolved == MarkedUncertain then state.cursor else advanceRevision state.cursor) & #phase .~ (if unresolved == MarkedUncertain then Unresolved else Active) & #activeOperation .~ (if unresolved == MarkedUncertain then Just operationId else Nothing) & #next .~ next)
                finalCheck >>= require
              case result of
                Right () -> pure (Right Accepted)
                Left EventRejected -> do
                  recorded <- findOperation operationId
                  pure (if maybe False (\stored -> stored.outcome == Just ref && stored.continuation == Just next) recorded then Right AlreadyAccepted else Left ExecutionRevisionConflict)
                Left (CheckFailed err) -> pure (Left err)
  where
    body = envelope "operation-outcome" outcome

-- Bounded command authority under the same root -> execution -> operation lock
-- order as the inline writer. Accounting settlement and final hooks stay late:
-- their failures must escape the transaction through ExecutionAbort.
outcomePrecondition :: ReplayAccess -> StateRevision "execution" -> Operation -> OperationOutcome -> Maybe (Calls.CallReceipt, Calls.CallOutcome) -> ExecutionBinding -> Transaction (Either ExecutionError ())
outcomePrecondition (ReplayAccess execution identity _) expected operation outcome accounting binding = do
  root <- traverse Roots.inspectRootTx binding.rootId
  case sequence root of
    Left err -> pure (Left (ResourceAdmissionRefused (Text.pack (show err))))
    Right _ -> do
      stored <- readRows execution.value lockExecution
      actual <- readRows (operationKey operation.specification.operationId) lockOperation
      pure do
        (state, actualBinding) <- maybe (Left ExecutionMissing) Right stored
        unless (identity == actualBinding.identity) (Left ReplayReadRefused)
        unless (revisionNumber expected < toInteger (maxBound :: Int) && state.revision == expected) (Left ExecutionRevisionConflict)
        unless (state.activeOperation == Just operation.specification.operationId && state.phase == Active) (Left OperationConflict)
        actualOperation <- maybe (Left OperationMissing) Right actual
        unless (actualOperation == operation) (Left OperationConflict)
        forM_ accounting \(receipt, _) ->
          unless (receipt.request.operationId == operation.specification.operationId && receipt.rootId == actualBinding.rootId && receipt.assignmentId == actualBinding.assignmentId) (Left OperationConflict)
        case outcome of
          DecisionReturned {} -> unless (actualOperation.specification.kind == TypedDecision && isNothing accounting) (Left OperationConflict)
          ModelReturned {} -> unless (actualOperation.specification.kind `elem` [ModelTurn, ModelRepair, ModelSummary]) (Left OperationConflict)
          RichToolReturned {} -> toolOutcome actualOperation
          RetainedResult {} -> toolOutcome actualOperation
          ReadPage {} -> toolOutcome actualOperation
          ToolReturned {} -> toolOutcome actualOperation
          TerminalResult {} -> Left OperationConflict
          _ -> Right ()
  where
    toolOutcome actualOperation = do
      unless (actualOperation.specification.kind == ToolOperation && isNothing accounting) (Left OperationConflict)
      forM_ actualOperation.permission \permission ->
        unless (permission.resolution == Just PermissionApproved) (Left (ExecutionPolicyRefused "tool permission was not approved"))

finishExecution :: (ExecutionEffects es) => ReplayAccess -> StateRevision "execution" -> Aeson.Value -> Eff es (Either ExecutionError Admission)
finishExecution = finishProposedExecution Nothing

-- The driver can race another registration even when the execution cursor
-- has not changed. Re-read under the control lock before accepting its result.
finishProposedExecution :: (ExecutionEffects es) => Maybe ValidationDecision -> ReplayAccess -> StateRevision "execution" -> Aeson.Value -> Eff es (Either ExecutionError Admission)
finishProposedExecution proposal access@(ReplayAccess execution _ _) expected result = catchExecutionWith id $ case payloadReference body of
  Left err -> pure (Left err)
  Right ref -> do
    recorded <- readMetadata (readRows execution.value selectExecution)
    case recorded of
      Just (state, _) | state.phase == Succeeded && state.result == Just ref -> pure (Right AlreadyAccepted)
      Nothing -> pure (Left ExecutionMissing)
      Just (stored, binding) -> do
        let command = if stored.pendingReceipts /= noPendingReceipts then Generated.FinishExecutionPendingReceipts (Generated.FinishExecutionPendingReceiptsData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected)))) else Generated.FinishExecution (Generated.FinishExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected))))
        committed <- persistChecked
          execution
          command
          ( do
              checkedLockRoot binding.rootId
              checkedAdmissionRoot binding.rootId
              (state, actualBinding) <- checkedExecution execution
              _ <- checkedAccess access actualBinding
              checkedRevision expected state
              unless (isNothing state.activeOperation) (throwE OperationConflict)
              case state.next of
                NeedValidation responseRef -> do
                  response <- checkedPayload access actualBinding "operation-outcome" responseRef
                  snapshot <- checkedPayload access actualBinding "snapshot" state.snapshot
                  case response of
                    DecisionReturned decision -> do
                      unless (isNothing snapshot.completion && toJSON decision == result) (throwE ExecutionOutputInvalid)
                      pure state
                    ModelReturned assistant _ -> do
                      (pending, verdict) <- lift (assess snapshot responseRef assistant) >>= except
                      when (isJust proposal && verdict /= proposal) (throwE ExecutionRevisionConflict)
                      validated <- except (validateTerminalOutput snapshot.policy assistant)
                      unless (isNothing pending && validated == result && (isNothing verdict || state.pendingReceipts == noPendingReceipts)) (throwE ExecutionOutputInvalid)
                      pure (state & #verdict .~ verdict)
                    _ -> throwE ExecutionOutputInvalid
                _ -> throwE ExecutionOutputInvalid
          )
          \state -> do
            actual <- writePayload execution body
            unless (actual == ref) (abort CorruptReplay)
            saveExecution (state & #revision .~ (advanceRevision expected) & #phase .~ Succeeded & #result .~ Just ref & #next .~ WorkFinished)
        case committed of
          Right () -> pure (Right Accepted)
          Left (CheckFailed err) -> pure (Left err)
          Left EventRejected -> do
            stored <- readMetadata (readRows execution.value selectExecution)
            pure case stored of
              Just (state, _) | state.phase == Succeeded && state.result == Just ref -> Right AlreadyAccepted
              _ -> Left ExecutionCommandRefused
  where
    body = envelope "execution-result" result

validateOperation :: OperationSpec -> Either ExecutionError ()
validateOperation specification = do
  unless (all (\text -> not (Text.null text) && Text.length text <= 256) [executionCoordinateText specification.name, executionDigestText specification.policyDigest, executionDigestText specification.scopeDigest]) (Left OperationConflict)

advance :: ExecutionId -> StateRevision "execution" -> Generated.ExecutionLifecycleCommand
advance execution expected = Generated.AdvanceExecution (Generated.AdvanceExecutionData execution (fromInteger (revisionNumber expected)) (fromInteger (revisionNumber (advanceRevision expected))))

getExecution :: ExecutionId -> Transaction (ExecutionState, ExecutionBinding)
getExecution execution = readRows execution.value lockExecution >>= maybe (abort ExecutionMissing) pure

lockRoot :: Maybe ExecutionRootId -> Transaction ()
lockRoot = mapM_ (\root -> Roots.inspectRootTx root >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ())))

validateAdmissionRoot :: Maybe ExecutionRootId -> Transaction ()
validateAdmissionRoot = mapM_ \root -> do
  state <- Roots.inspectRootTx root >>= either (abort . ResourceAdmissionRefused . Text.pack . show) pure
  now <- Tx.statement () currentTime
  either (abort . ResourceAdmissionRefused . Text.pack . show) pure (Resources.checkRoot now state.revision state)

-- Every current lifecycle live edge emits an event. An unexpected future silent
-- edge refuses explicitly; it cannot fabricate an accepted persistence receipt.
persistGuarded :: (ExecutionEffects es) => ExecutionId -> Generated.ExecutionLifecycleCommand -> Transaction (Either ExecutionError ()) -> Transaction () -> Eff es (Either PersistenceFailure ())
persistGuarded execution command precondition action = catchExecutionWith CheckFailed do
  let (catalog, projections) = withLiveExecution (\_ _ -> action)
      handler = DomainCommandHandler {eventStream = executionLifecycleEventStream, classifySilent = \_ -> SilentRejected ExecutionCommandRefused}
  options <- commandOptions
  result <- runDomainCommandWithCatalogProjectionsGuarded options handler (Stream.entityStream executionLifecycleCategory execution.value) command catalog projections (const precondition)
  pure case result of
    Right (PreconditionRefused refusal) -> Left (CheckFailed refusal)
    Right (CatalogCommandOutcome (DomainProjectionCommandApplied DomainCommandOutcome {decision = DomainAccepted _})) -> Right ()
    Right (CatalogCommandOutcome (DomainProjectionCommandApplied DomainCommandOutcome {decision = DomainRejected refusal})) -> Left (CheckFailed refusal)
    Right _ -> Left (CheckFailed ProjectionUnavailable)
    Left CommandRejected -> Left EventRejected
    Left (StoreFailed _) -> Left (CheckFailed ExecutionStorageUnavailable)
    Left (RetryExhausted _ _) -> Left (CheckFailed ExecutionStorageUnavailable)
    Left _ -> Left (CheckFailed ExecutionCommandRefused)

protected :: (ExecutionReadEffects es, ToJSON a, FromJSON a) => Transaction a -> Eff es (Either ExecutionError a)
protected action = catchExecutionWith id do
  queried <- runQuery Nothing executionLookupReadModel (toJSON <$> action)
  pure case queried of
    Left _ -> Left ProjectionUnavailable
    Right raw -> case Aeson.fromJSON raw of
      Aeson.Success value -> Right value
      Aeson.Error _ -> Left CorruptReplay

readMetadata :: (ExecutionReadEffects es, ToJSON a, FromJSON a) => Transaction a -> Eff es a
readMetadata action = protected action >>= either (throwIO . ExecutionAbort) pure

catchExecutionWith :: (ExecutionReadEffects es) => (ExecutionError -> failure) -> Eff es (Either failure a) -> Eff es (Either failure a)
catchExecutionWith wrap action = do
  attempted <- tryError @StoreError (catchSync action handler)
  pure (either (const (Left (wrap ExecutionStorageUnavailable))) id attempted)
  where
    handler exception = case fromException exception of
      Just (ExecutionAbort err) -> pure (Left (wrap err))
      Nothing -> throwIO exception

decode :: (FromJSON a) => Aeson.Value -> Transaction a
decode value = case Aeson.fromJSON value of Aeson.Success result -> pure result; Aeson.Error _ -> abort CorruptReplay

operationKey :: OperationId -> Text
operationKey = operationIdText

textParam :: E.Params Text
textParam = E.param (E.nonNullable E.text)

jsonParam :: (ToJSON a) => E.Params a
jsonParam = toJSON >$< E.param (E.nonNullable E.jsonb)

jsonRow :: (FromJSON a) => D.Row (Either () a)
jsonRow = capture <$> D.column (D.nonNullable D.jsonb)
  where
    capture value = case Aeson.fromJSON value of
      Aeson.Success result -> Right result
      Aeson.Error _ -> Left ()

executionRow :: D.Row (Either () (ExecutionState, ExecutionBinding))
executionRow = (\state binding -> (,) <$> state <*> binding) <$> jsonRow <*> jsonRow

selectExecution, lockExecution :: Statement Text (Maybe (Either () (ExecutionState, ExecutionBinding)))
selectExecution = preparable "SELECT state,binding FROM shikigami.executions WHERE execution_id=$1" textParam (D.rowMaybe executionRow)
lockExecution = preparable "SELECT state,binding FROM shikigami.executions WHERE execution_id=$1 FOR UPDATE" textParam (D.rowMaybe executionRow)

insertExecution :: Statement (Text, ExecutionState, ExecutionBinding) ()
insertExecution = preparable "INSERT INTO shikigami.executions(execution_id,state,binding) VALUES ($1,$2,$3)" (contrazip3 textParam jsonParam jsonParam) D.noResult

saveExecution :: ExecutionState -> Transaction ()
saveExecution state = do
  when (state.phase `elem` [Succeeded, Failed, Cancelled]) (invalidateSummary state.executionId "terminal")
  Tx.statement (state.executionId.value, state) updateExecution

updateExecution :: Statement (Text, ExecutionState) ()
updateExecution = preparable "UPDATE shikigami.executions SET state=$2,updated_at=now() WHERE execution_id=$1" (contrazip2 textParam jsonParam) D.noResult

insertPayload :: Statement (Text, PayloadId, PayloadDigest, PayloadByteCount, Aeson.Value) ()
insertPayload = preparable "INSERT INTO shikigami.execution_payloads(execution_id,payload_id,digest,bytes,body) VALUES ($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING" (contrazip5 textParam (payloadIdText >$< textParam) (payloadDigestText >$< textParam) (payloadByteCountInt64 >$< E.param (E.nonNullable E.int8)) jsonParam) D.noResult

selectPayload :: Statement (Text, PayloadId) (Maybe (Either Text (PayloadDigest, PayloadByteCount, Aeson.Value)))
selectPayload = preparable "SELECT digest,bytes,body FROM shikigami.execution_payloads WHERE execution_id=$1 AND payload_id=$2" (contrazip2 textParam (payloadIdText >$< textParam)) (D.rowMaybe payloadRow)

-- Decode owned payload metadata as data, so malformed values remain corruption
-- refusals rather than being reported as database transport unavailability.
payloadRow :: D.Row (Either Text (PayloadDigest, PayloadByteCount, Aeson.Value))
payloadRow = capture <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.jsonb)
  where
    capture rawDigest rawBytes body = do
      digest <- parsePayloadDigest rawDigest
      bytes <- parsePayloadByteCount (toInteger rawBytes)
      pure (digest, bytes, body)

insertOperation :: Statement (Text, Text, Int64, Operation) ()
insertOperation = preparable "INSERT INTO shikigami.execution_transcript_operations(operation_id,execution_id,position,state) VALUES ($1,$2,$3,$4)" (contrazip4 textParam textParam (E.param (E.nonNullable E.int8)) jsonParam) D.noResult

selectOperation, lockOperation :: Statement Text (Maybe (Either () Operation))
selectOperation = preparable "SELECT state FROM shikigami.execution_transcript_operations WHERE operation_id=$1" textParam (D.rowMaybe jsonRow)
lockOperation = preparable "SELECT state FROM shikigami.execution_transcript_operations WHERE operation_id=$1 FOR UPDATE" textParam (D.rowMaybe jsonRow)

updateOperation :: Statement (Text, Operation) ()
updateOperation = preparable "UPDATE shikigami.execution_transcript_operations SET state=$2 WHERE operation_id=$1" (contrazip2 textParam jsonParam) D.noResult

listOperations :: Statement Text [Either () Operation]
listOperations = preparable "SELECT state FROM shikigami.execution_transcript_operations WHERE execution_id=$1 ORDER BY position LIMIT 100" textParam (D.rowList jsonRow)

operationPage :: Statement (Text, Int64, Int64) [Either () Operation]
operationPage = preparable "SELECT state FROM shikigami.execution_transcript_operations WHERE execution_id=$1 AND position>$2 ORDER BY position LIMIT $3" (contrazip3 textParam (E.param (E.nonNullable E.int8)) (E.param (E.nonNullable E.int8))) (D.rowList jsonRow)

inspectionAttempts :: Statement Text [Either () Attempt.ExecutionAttempt]
inspectionAttempts = preparable "SELECT value FROM shikigami.execution_transcript_operations,LATERAL jsonb_each(dispatches) WHERE operation_id=$1 ORDER BY CASE WHEN value->>'phase' IN ('AwaitingDispatch','Claimed','DispatchStarted','AttemptUncertain') THEN 0 WHEN value->>'phase'='AttemptSuperseded' AND value->'lateReceipt'='null'::jsonb THEN 1 ELSE 2 END,key LIMIT 10" textParam (D.rowList jsonRow)

inspectionAttemptCounts :: Statement Text (Int64, Int64)
inspectionAttemptCounts = preparable "SELECT count(*),count(*) FILTER (WHERE value->>'phase'='AttemptUncertain' OR (value->>'phase'='AttemptSuperseded' AND value->'lateReceipt'='null'::jsonb)) FROM shikigami.execution_transcript_operations,LATERAL jsonb_each(dispatches) WHERE operation_id=$1" textParam (D.singleRow ((,) <$> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.int8)))

currentTime :: Statement () UTCTime
currentTime = preparable "SELECT clock_timestamp()" E.noParams (D.singleRow (D.column (D.nonNullable D.timestamptz)))

-- Attempt metadata lives beside its logical operation, under the existing
-- catalog target/fence. Queries project one value instead of decoding the map.
selectExecutionAttempt, lockExecutionAttempt :: Statement Text (Maybe (Either () Attempt.ExecutionAttempt))
selectExecutionAttempt = preparable "SELECT dispatches->$1 FROM shikigami.execution_transcript_operations WHERE dispatches ? $1" textParam (D.rowMaybe jsonRow)
lockExecutionAttempt = preparable "SELECT dispatches->$1 FROM shikigami.execution_transcript_operations WHERE dispatches ? $1 FOR UPDATE" textParam (D.rowMaybe jsonRow)

insertExecutionAttempt :: Statement (Text, Text, Text, Attempt.ExecutionAttempt) ()
insertExecutionAttempt = preparable "UPDATE shikigami.execution_transcript_operations SET dispatches=jsonb_set(dispatches,ARRAY[$1],$4,true) WHERE execution_id=$2 AND operation_id=$3 AND NOT (dispatches ? $1)" (contrazip4 textParam textParam textParam jsonParam) D.noResult

updateExecutionAttempt :: Statement (Text, Text, Attempt.ExecutionAttempt) ()
updateExecutionAttempt = preparable "UPDATE shikigami.execution_transcript_operations SET dispatches=jsonb_set(dispatches,ARRAY[$1],$3,true) WHERE operation_id=$2 AND dispatches ? $1" (contrazip3 textParam textParam jsonParam) D.noResult

executionAttemptInventory :: Statement Text (Int64, Bool)
executionAttemptInventory = preparable "SELECT count(*),COALESCE(bool_or(COALESCE(value->>'phase','invalid') NOT IN ('AttemptAbandoned','AttemptSuperseded')),false) FROM shikigami.execution_transcript_operations,LATERAL jsonb_each(dispatches) WHERE operation_id=$1" textParam (D.singleRow ((,) <$> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.bool)))

-- ReadCommitted is the store interpreter's public transaction contract. This
-- nominal lock serializes collision checks across different execution roots.
lockAttemptIdentity :: Statement Text Int
lockAttemptIdentity = preparable "SELECT 1::int4 FROM pg_advisory_xact_lock(hashtextextended($1,0))" textParam (D.singleRow (fromIntegral <$> D.column (D.nonNullable D.int4)))

-- The tool interpreter admits no nested model calls. Native tool transports
-- therefore reserve and settle an enforced zero for model token/invoice usage.
zeroModelBilling :: Resources.Quantities
zeroModelBilling = Map.fromList [(Resources.Tokens, zeroAmount), (Resources.CostMicroUsd, zeroAmount)]

toolAttemptRequest :: AttemptId -> OperationId -> ToolBinding -> Resources.AttemptRequest
toolAttemptRequest attempt operation binding = Resources.AttemptRequest attempt operation (Map.fromList ([(Resources.ActiveWork, oneAmount), (Resources.ToolAttempts, oneAmount), (Resources.Tokens, zeroAmount)] <> [(Resources.CostMicroUsd, zeroAmount) | binding.invoiceCost == NoInvoiceCost])) Resources.EnforcedCeiling

toolSettlement :: OperationOutcome -> Resources.AttemptRequest -> Resources.Settlement
toolSettlement OperationDenied {} _ = Resources.KnownUsage zeroModelBilling
toolSettlement _ request
  | Map.member Resources.CostMicroUsd request.quantities = Resources.KnownUsage zeroModelBilling
  | otherwise = Resources.PartialUsage (Map.singleton Resources.Tokens zeroAmount) [Resources.CostMicroUsd] "tool invoice billing is unavailable"

listOperationAttempts :: Statement Text [Either () Attempt.ExecutionAttempt]
listOperationAttempts = preparable "SELECT value FROM shikigami.execution_transcript_operations,LATERAL jsonb_each(dispatches) WHERE operation_id=$1 ORDER BY key LIMIT 1000" textParam (D.rowList jsonRow)

lastAcceptedModelOperation :: Statement Text (Maybe (Either () Operation))
lastAcceptedModelOperation = preparable "SELECT state FROM shikigami.execution_transcript_operations WHERE execution_id=$1 AND state#>>'{specification,kind}' IN ('ModelTurn','ModelRepair') AND state->'outcome' <> 'null'::jsonb ORDER BY position DESC LIMIT 1" textParam (D.rowMaybe jsonRow)

acceptedOperationsAfter :: Statement (Text, Int64) [Either () Operation]
acceptedOperationsAfter = preparable "SELECT state FROM shikigami.execution_transcript_operations WHERE execution_id=$1 AND position>$2 AND state->'outcome' <> 'null'::jsonb ORDER BY position LIMIT 10000" (contrazip2 textParam (E.param (E.nonNullable E.int8))) (D.rowList jsonRow)

-- Only bounded SQL reads/row locks and pure validation belong in preparation.
-- Reservations, settlements and publications remain in the inline writer.
type ExecutionCheck a = ExceptT ExecutionError Transaction a

persistChecked :: (ExecutionEffects es) => ExecutionId -> Generated.ExecutionLifecycleCommand -> ExecutionCheck a -> (a -> Transaction ()) -> Eff es (Either PersistenceFailure ())
persistChecked execution command prepare write =
  persistGuarded execution command (fmap (fmap (const ())) (runExceptT prepare)) do
    -- No mutable cross-callback value: reread the same locked rows. A late
    -- access expiry or integrity failure still rolls back the whole transaction.
    prepared <- runExceptT prepare
    either abort write prepared

checkedStatement :: parameters -> Statement parameters result -> ExecutionCheck result
checkedStatement parameters statement = lift (Tx.statement parameters statement)

checkedExecution :: ExecutionId -> ExecutionCheck (ExecutionState, ExecutionBinding)
checkedExecution execution = checkedRows execution.value lockExecution >>= maybe (throwE ExecutionMissing) pure

checkedLockRoot :: Maybe ExecutionRootId -> ExecutionCheck ()
checkedLockRoot = mapM_ \root -> do
  result <- lift (Roots.inspectRootTx root)
  either (throwE . ResourceAdmissionRefused . Text.pack . show) (const (pure ())) result

checkedAdmissionRoot :: Maybe ExecutionRootId -> ExecutionCheck ()
checkedAdmissionRoot = mapM_ \root -> do
  result <- lift (Roots.inspectRootTx root)
  state <- either (throwE . ResourceAdmissionRefused . Text.pack . show) pure result
  now <- checkedStatement () currentTime
  either (throwE . ResourceAdmissionRefused . Text.pack . show) pure (Resources.checkRoot now state.revision state)

checkedAccess :: ReplayAccess -> ExecutionBinding -> ExecutionCheck ExecutionId
checkedAccess (ReplayAccess execution identity expires) binding = do
  now <- checkedStatement () currentTime
  unless (identity == binding.identity && now < expires) (throwE ReplayReadRefused)
  pure execution

checkedRevision :: StateRevision "execution" -> ExecutionState -> ExecutionCheck ()
checkedRevision expected state = except do
  unless (revisionNumber expected < toInteger (maxBound :: Int) && state.revision == expected) (Left ExecutionRevisionConflict)

checkedOutcomeIdentity :: ReplayAccess -> ExecutionBinding -> ExecutionCheck ()
checkedOutcomeIdentity (ReplayAccess _ identity _) binding = unless (identity == binding.identity) (throwE ReplayReadRefused)

checkedAttempt :: Attempt.JobReference -> ExecutionCheck Attempt.ExecutionAttempt
checkedAttempt reference = do
  attempt <- checkedRows (attemptKey reference.attemptId) lockExecutionAttempt >>= maybe (throwE AttemptMissing) pure
  unless (matchesReference reference attempt) (throwE AttemptConflict)
  pure attempt

-- Protected decode/access errors retain their read-side transaction boundary.
checkedPayload :: (FromJSON a) => ReplayAccess -> ExecutionBinding -> Text -> PayloadRef -> ExecutionCheck a
checkedPayload access binding kind reference = lift (readPayload access binding kind reference)

checkedDecode :: (FromJSON a) => Aeson.Value -> ExecutionCheck a
checkedDecode = lift . decode

checkedDispatchPermission :: UTCTime -> Operation -> ExecutionSnapshot -> ExecutionCheck ()
checkedDispatchPermission now operation snapshot = when (operation.specification.kind == ToolOperation) do
  when (operation.specification.name `elem` snapshot.policy.deniedTools) (throwE (ExecutionPolicyRefused "tool is denied by policy"))
  when (operation.specification.name `elem` snapshot.policy.humanTools) do
    permission <- maybe (throwE (ExecutionPolicyRefused "tool requires human permission")) pure operation.permission
    unless (permission.fingerprint == operation.fingerprint && permission.policyDigest == operation.specification.policyDigest && permission.scopeDigest == operation.specification.scopeDigest && permission.resolution == Just PermissionApproved && now < permission.expiresAt) (throwE (ExecutionPolicyRefused "tool permission is unavailable or expired"))

checkedSubmission :: ReplayAccess -> ExecutionBinding -> ExecutionSnapshot -> Operation -> Attempt.AttemptSubmission -> ExecutionCheck ()
checkedSubmission access binding snapshot operation submission =
  case (operation.specification.kind, submission.modelCall) of
    (TypedDecision, Nothing) -> unless (submission.request == decisionAttemptRequest submission.request.attemptId operation.specification.operationId) (throwE AttemptConflict)
    (ToolOperation, Nothing) -> do
      input <- checkedPayload @ToolOperationInput access binding "operation-input" operation.input
      unless (submission.request == toolAttemptRequest submission.request.attemptId operation.specification.operationId input.binding) (throwE AttemptConflict)
      forM_ binding.rootId \rootId -> do
        result <- lift (Roots.inspectRootTx rootId)
        root <- either (throwE . ResourceAdmissionRefused . Text.pack . show) pure result
        case (input.binding.invoiceCost, Map.lookup Resources.CostMicroUsd root.envelope.limits) of
          (_, Nothing) -> throwE (ResourceAdmissionRefused "tool invoice usage is not admitted")
          (UnreportedInvoiceCost, Just (Resources.Limited _)) -> throwE (ResourceAdmissionRefused "tool invoice ceiling is unsupported")
          _ -> pure ()
    (kind, Just prepared)
      | kind `elem` [ModelTurn, ModelRepair, ModelSummary] -> do
          admitted <- either (throwE . ResourceAdmissionRefused . Text.pack . show) pure (Calls.callLimitsFor snapshot.selection snapshot.sanctionedProfile)
          unless (Calls.callLimitsWithin prepared.limits admitted) (throwE (ExecutionPolicyRefused "prepared call limits exceed the pinned profile"))
    _ -> throwE AttemptConflict

-- Decode owned JSON inside the transaction. Invalid domain values abort before
-- commit; Hasql transport errors retain their separate store classification.
readRows :: (Traversable rows) => parameters -> Statement parameters (rows (Either () a)) -> Transaction (rows a)
readRows parameters statement = Tx.statement parameters statement >>= traverse (either (const (abort CorruptReplay)) pure)

checkedRows :: (Traversable rows) => parameters -> Statement parameters (rows (Either () a)) -> ExecutionCheck (rows a)
checkedRows parameters statement = lift (readRows parameters statement)

-- Typed program wrappers hold runtime capacity; only actual provider calls
-- have resource-root attempts. All other no-call attempts are tool work.
settleWrapperAttempt :: ExecutionBinding -> Attempt.ExecutionAttempt -> Resources.Settlement -> Transaction ()
settleWrapperAttempt binding attempt outcome = do
  operation <- readRows (operationKey attempt.operationId) lockOperation >>= maybe (abort OperationMissing) pure
  unless (operation.specification.kind == TypedDecision) $ forM_ binding.rootId \root -> Roots.settleAttemptTx root attempt.request.attemptId outcome >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))

decisionAttemptRequest :: AttemptId -> OperationId -> Resources.AttemptRequest
decisionAttemptRequest identifier operation = Resources.AttemptRequest identifier operation Map.empty Resources.AdmittedUnknownUsage

-- Background summaries have no transcript position. Only admission spends
-- a lifecycle revision. All later transitions lock the execution first and
-- fence on this independent attempt, never on the foreground cursor.
summaryTicket :: AttemptId -> Text
summaryTicket key = "summary:" <> attemptKey key

latestCandidate :: ExecutionId -> Transaction (Maybe Attempt.Candidate)
latestCandidate execution = readRows execution.value (preparable "SELECT state FROM shikigami.execution_summary_candidates WHERE execution_id=$1 ORDER BY sequence DESC LIMIT 1" textParam (D.rowMaybe jsonRow))

inspectCandidate :: (ExecutionReadEffects es) => ExecutionId -> Eff es (Either ExecutionError (Maybe Attempt.Candidate))
inspectCandidate = protected . latestCandidate

saveCandidate :: Attempt.Candidate -> Transaction ()
saveCandidate candidate = Tx.statement (operationKey candidate.attempt.operationId, candidate) (preparable "UPDATE shikigami.execution_summary_candidates SET state=$2 WHERE operation_id=$1" (contrazip2 textParam jsonParam) D.noResult)

candidateOperation :: Operation -> ModelOperationInput -> Either ExecutionError Operation
candidateOperation source request = do
  proof <- maybe (Left CorruptReplay) Right request.prefix
  ref <- payloadReference (envelope "operation-input" (toJSON request))
  let key = operationIdWithPrefix ('s' :| "ummary:") (versionedDigest "shikigami.summary-operation/1" (toJSON (source.executionId, source.specification.operationId, proof)))
      spec = source.specification & #kind .~ ModelSummary & #operationId .~ key & #name .~ executionCoordinate "summary"
  pure (Operation V1 source.executionId source.position spec (executionDigestFor "shikigami.summary-input/1" (toJSON request)) ref Nothing Nothing NotMarkedUncertain Nothing)

-- The post-submit transaction is optional. A lost foreground revision or
-- a queue failure rolls back this transaction alone.
submitCandidate :: (ExecutionEffects es) => ReplayAccess -> Attempt.JobReference -> ModelOperationInput -> Resources.AttemptRequest -> Attempt.ModelCallPreparation -> (Attempt.CandidateReference -> Transaction ()) -> Eff es (Either ExecutionError Attempt.CandidateReference)
submitCandidate access@(ReplayAccess execution _ _) foreground proposal request prepared enqueue = catchExecutionWith id do
  (before, binding) <- readMetadata (getExecution execution)
  let refusal = ResourceAdmissionRefused "background summary has insufficient headroom"
      key = Attempt.CandidateReference V1 execution request.operationId request.attemptId
      check = do
        checkedLockRoot binding.rootId
        checkedAdmissionRoot binding.rootId
        (state, actual) <- checkedExecution execution
        _ <- checkedAccess access actual
        checkedRevision before.revision state
        unless (foreground.executionId == execution && state.phase == Active && state.activeOperation == Just foreground.operationId) (throwE ExecutionRevisionConflict)
        active <- checkedAttempt foreground
        unless (active.phase == Attempt.AwaitingDispatch && isJust active.call) (throwE ExecutionRevisionConflict)
        source <- checkedRows (operationKey foreground.operationId) lockOperation >>= maybe (throwE OperationMissing) pure
        unless (source.specification.kind == ModelTurn && source.executionId == execution && source.position == state.cursor && isNothing source.outcome) (throwE OperationConflict)
        snapshot <- checkedPayload @ExecutionSnapshot access actual "snapshot" state.snapshot
        original <- checkedPayload @ModelOperationInput access actual "operation-input" source.input
        expected <- except (Policy.earlySummary snapshot original)
        unless (expected == Just proposal) (throwE OperationConflict)
        logical <- except (candidateOperation source proposal)
        unless (logical.specification.operationId == request.operationId) (throwE AttemptConflict)
        proof <- maybe (throwE CorruptReplay) pure proposal.prefix
        -- Every preceding non-summary operation emits one observation.
        -- Convert the cut to an absolute history position after prior cuts.
        count <- checkedStatement execution.value (preparable "SELECT count(*) FROM shikigami.execution_transcript_operations WHERE execution_id=$1 AND state#>>'{specification,kind}' <> 'ModelSummary' AND state->'outcome' <> 'null'::jsonb" textParam (D.singleRow (D.column (D.nonNullable D.int8))))
        let substantive = filter (\case ContinuationTurn {} -> False; _ -> True) original.view.context.messages
            frontier = length snapshot.initialContext.messages + fromIntegral count - length substantive + proof.frontier
        prior <- lift (latestCandidate execution)
        forM_ prior \old -> unless (old.status `elem` [Attempt.Consumed, Attempt.Discarded] && old.frontier < frontier) (throwE AttemptConflict)
        capacity <- lift Capacity.inspectTx >>= either (throwE . capacityFailure) pure
        when (Capacity.capacityLimit capacity.maximum < 2) (throwE ExecutionCapacityUnavailable)
        let remaining = 1 + policyNumber snapshot.policy.outputRepairs - fromInteger (progressNumber state.repairs)
        turns <- except (either (Left . ExecutionPolicyRefused) Right (advanceProgress state.modelTurns))
        when (progressNumber turns + toInteger remaining > toInteger (policyNumber snapshot.policy.maxModelTurns)) (throwE refusal)
        limits <- either (const (throwE refusal)) pure (Calls.callLimitsFor snapshot.selection snapshot.sanctionedProfile)
        unless (prepared.limits == limits) (throwE refusal)
        now <- checkedStatement () currentTime
        roots <- forM actual.rootId \root -> lift (Roots.inspectRootTx root) >>= either (const (throwE refusal)) (pure . (.envelope.cutoff))
        let cutoff = minimum (addUTCTime 3600 now : maybeToList roots <> maybeToList limits.cutoff)
        pure (state, snapshot, active, logical, turns, remaining, frontier, now, cutoff)
  result <- persistChecked execution (advance execution before.revision) check \(state, snapshot, active, logical, turns, remaining, frontier, now, cutoff) -> do
    reserved <- Calls.reserveSelectionCallTx snapshot.selection prepared.limits request prepared.fingerprint now
    receipt <- case reserved of Right (Calls.NewCall value) -> pure value; _ -> abort refusal
    room <- Calls.hasAnswerHeadroomTx snapshot.selection remaining active.request
    unless room (abort refusal)
    ref <- writePayload execution (envelope "operation-input" (toJSON proposal))
    unless (ref == logical.input) (abort CorruptReplay)
    let attempt = Attempt.ExecutionAttempt V1 execution request.operationId request (executionDigestFor "shikigami.summary-attempt/1" (toJSON (logical.fingerprint, request, prepared))) (Just receipt) active.wake Attempt.AwaitingDispatch Nothing initialRevision Nothing Nothing Nothing Nothing
        candidate = Attempt.Candidate foreground.operationId ref attempt frontier Attempt.Pending "accepted" cutoff (addUTCTime 5 now) Nothing False
    Tx.statement (operationKey request.operationId, execution.value, attemptKey request.attemptId, candidate) (preparable "INSERT INTO shikigami.execution_summary_candidates(operation_id,execution_id,attempt_id,state) VALUES ($1,$2,$3,$4)" (contrazip4 textParam textParam textParam jsonParam) D.noResult)
    Capacity.registerTx (capacityRoot binding execution) (summaryTicket request.attemptId) >>= either (abort . capacityFailure) pure
    enqueue key
    saveExecution (state & #revision .~ advanceRevision state.revision & #modelTurns .~ turns)
  pure case result of Right () -> Right key; Left (CheckFailed err) -> Left err; _ -> Left ExecutionRevisionConflict

-- Lock ordering matches foreground settlement. A candidate delivery cannot
-- mutate the execution state, even if the run terminated during provider IO.
withCandidate :: (ExecutionReadEffects es) => AgentIdentity -> Attempt.CandidateReference -> (UTCTime -> ExecutionState -> ExecutionBinding -> Attempt.Candidate -> Transaction a) -> Eff es (Either ExecutionError a)
withCandidate identity ref body = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution ref.executionId)
  unless (identity == binding.identity) (throwIO (ExecutionAbort ReplayReadRefused))
  Right <$> runTransaction do
    lockRoot binding.rootId
    (state, actual) <- getExecution ref.executionId
    unless (binding == actual) (abort ExecutionIdentityConflict)
    candidate <- readRows (operationKey ref.operationId) (preparable "SELECT state FROM shikigami.execution_summary_candidates WHERE operation_id=$1 FOR UPDATE" textParam (D.rowMaybe jsonRow)) >>= maybe (abort AttemptMissing) pure
    unless (ref == Attempt.candidateReference candidate && ((.assignmentId) <$> candidate.attempt.call) == Just binding.assignmentId) (abort AttemptConflict)
    now <- Tx.statement () currentTime
    body now state binding candidate

releaseSummary :: Attempt.ExecutionAttempt -> Transaction ()
releaseSummary attempt = Capacity.releaseTx (summaryTicket attempt.request.attemptId) attempt.owner >>= either (abort . capacityFailure) pure

-- An expired dispatch stays charged and keeps the permit until there is
-- positive stop evidence. A real late receipt reconciles that same call.
settleSummary :: UTCTime -> Attempt.Candidate -> Text -> Calls.CallOutcome -> Maybe OperationOutcome -> Transaction ()
settleSummary now candidate reason accounting outcome = do
  let attempt = candidate.attempt
      unknown = accounting.phase == Calls.CallTransportUnknown
      late = candidate.status == Attempt.Uncertain
      valid = case outcome of Just (ModelReturned reply _) -> Policy.validateSummary reply == Right (); _ -> False
      ready = valid && accounting.phase == Calls.CallTerminal && candidate.reason == "accepted" && not late && now < candidate.cutoff && maybe True (\w -> now < w.deadline) candidate.wait
      status | unknown = Attempt.Uncertain | ready = Attempt.Ready | otherwise = Attempt.Discarded
      phase | unknown = Attempt.AttemptUncertain | accounting.phase == Calls.CallRefused = Attempt.AttemptAbandoned | otherwise = Attempt.AttemptCommitted
      why | unknown && candidate.reason /= "accepted" = candidate.reason | unknown = "uncertain" | ready = "ready" | late = "late" | candidate.reason /= "accepted" = candidate.reason | valid = "expired" | otherwise = reason
  receipt <- maybe (abort AttemptConflict) pure attempt.call
  ref <- traverse (writePayload attempt.executionId . envelope "operation-outcome" . toJSON) outcome
  (if late then Calls.reconcileSelectionCallTx else Calls.finishSelectionCallTx) receipt accounting >>= either (abort . ResourceAdmissionRefused . Text.pack . show) (const (pure ()))
  unless unknown (releaseSummary attempt)
  saveCandidate (candidate & #status .~ status & #reason .~ why & #attempt . #phase .~ phase & #attempt . #outcome .~ ref)

unsent :: Attempt.Candidate -> Bool
unsent candidate = candidate.attempt.phase `elem` [Attempt.AwaitingDispatch, Attempt.Claimed]

withdrawSummary :: UTCTime -> Attempt.Candidate -> Text -> Transaction ()
withdrawSummary now candidate reason = do
  unless (unsent candidate) (abort AttemptClaimLost)
  settleSummary now candidate reason (Calls.CallOutcome Calls.CallRefused mempty [] Nothing Nothing Nothing) Nothing

invalidateSummary :: ExecutionId -> Text -> Transaction ()
invalidateSummary execution reason = do
  now <- Tx.statement () currentTime
  latestCandidate execution >>= mapM_ \current -> do
    let candidate = current & #wait .~ Nothing
    case current.status of
      Attempt.Pending | unsent current -> withdrawSummary now candidate reason
      Attempt.Pending -> saveCandidate (candidate & #reason .~ reason)
      Attempt.Uncertain -> saveCandidate (candidate & #reason .~ reason)
      Attempt.Ready -> saveCandidate (candidate & #status .~ Attempt.Discarded & #reason .~ reason)
      _ -> when (isJust current.wait) (saveCandidate candidate)

summaryAllowed :: UTCTime -> ExecutionState -> ExecutionBinding -> Attempt.Candidate -> Transaction Bool
summaryAllowed now state binding candidate = do
  capacity <- Capacity.inspectTx >>= either (abort . capacityFailure) pure
  root <- traverse (\key -> Roots.inspectRootTx key >>= either (const (abort ExecutionMissing)) pure) binding.rootId
  pure (state.phase == Active && candidate.reason == "accepted" && now < candidate.cutoff && maybe False (\receipt -> now < addUTCTime 120 receipt.startedAt) candidate.attempt.call && maybe True (\w -> now < w.deadline) candidate.wait && Capacity.capacityLimit capacity.maximum > 1 && maybe True (\r -> Resources.checkRoot now r.revision r == Right ()) root)

claimCandidate :: (ExecutionReadEffects es) => Maybe ExecutorInstance -> AgentIdentity -> Attempt.CandidateReference -> ClaimOwner -> Int -> Eff es (Either ExecutionError (Maybe (Attempt.AttemptClaim, Attempt.Candidate)))
claimCandidate instanceId identity ref owner seconds = withCandidate identity ref \now state binding candidate -> do
  let attempt = candidate.attempt
  if not (unsent candidate) || (attempt.phase == Attempt.Claimed && maybe False (now <) attempt.expiresAt)
    then pure Nothing
    else do
      reclaimStoppedPermits
      allowed <- summaryAllowed now state binding candidate
      if not allowed
        then withdrawSummary now candidate "ineligible" >> pure Nothing
        else do
          admitted <- Capacity.admitTx (summaryTicket ref.attemptId) owner attempt.owner instanceId >>= either (abort . capacityFailure) pure
          unless admitted (abort ExecutionCapacityUnavailable)
          let generation = advanceRevision attempt.generation
              expiry = min candidate.cutoff (addUTCTime (fromIntegral (max 1 (min 3600 seconds))) now)
              -- Even a long worker lease cannot postpone withdrawal of
              -- an undispatched claim past the delivery deadline.
              delivery = maybe now (min expiry . addUTCTime 120 . (.startedAt)) attempt.call
              changed = candidate & #attempt . #phase .~ Attempt.Claimed & #attempt . #generation .~ generation & #attempt . #owner .~ Just owner & #attempt . #expiresAt .~ Just expiry & #deliverAfter .~ delivery
          saveCandidate changed
          pure (Just (Attempt.AttemptClaim (Attempt.notification ref) owner generation, changed))

checkSummaryOwner :: Attempt.AttemptClaim -> Attempt.Candidate -> Transaction ()
checkSummaryOwner claim candidate =
  unless (claim.reference == Attempt.notification (Attempt.candidateReference candidate) && Just claim.owner == candidate.attempt.owner && claim.generation == candidate.attempt.generation) (abort AttemptClaimLost)

startCandidate :: (ExecutionReadEffects es) => AgentIdentity -> Attempt.CandidateReference -> Attempt.AttemptClaim -> Bool -> Eff es (Either ExecutionError Bool)
startCandidate identity ref claim authorized = withCandidate identity ref \now state binding candidate -> do
  checkSummaryOwner claim candidate
  unless (candidate.attempt.phase == Attempt.Claimed) (abort AttemptClaimLost)
  live <- summaryAllowed now state binding candidate
  room <- Capacity.summaryDispatchAllowedTx >>= either (abort . capacityFailure) pure
  let allowed = authorized && room && live && maybe False (now <) candidate.attempt.expiresAt
  if allowed
    then saveCandidate (candidate & #attempt . #phase .~ Attempt.DispatchStarted & #deliverAfter .~ fromMaybe now candidate.attempt.expiresAt)
    else withdrawSummary now candidate "refused"
  pure allowed

finishCandidate :: (ExecutionReadEffects es) => AgentIdentity -> Attempt.CandidateReference -> Attempt.AttemptClaim -> Calls.CallOutcome -> Maybe OperationOutcome -> Eff es (Either ExecutionError ())
finishCandidate identity ref claim accounting result = withCandidate identity ref \now _ _ candidate -> do
  checkSummaryOwner claim candidate
  case candidate.attempt.phase of
    Attempt.DispatchStarted -> settleSummary now candidate "invalid" accounting result
    Attempt.AttemptUncertain | accounting.phase /= Calls.CallTransportUnknown -> settleSummary now candidate "late" accounting result
    Attempt.Claimed | accounting.phase == Calls.CallRefused -> withdrawSummary now candidate "refused"
    _ -> pure ()

summaryStopped :: (ExecutionReadEffects es) => AgentIdentity -> Attempt.CandidateReference -> Attempt.AttemptClaim -> Eff es (Either ExecutionError ())
summaryStopped identity ref claim = withCandidate identity ref \now _ _ candidate -> do
  checkSummaryOwner claim candidate
  case candidate.attempt.phase of
    Attempt.Claimed -> withdrawSummary now candidate "refused"
    Attempt.DispatchStarted -> markSummaryUnknown now candidate >> releaseSummary candidate.attempt
    Attempt.AttemptUncertain -> releaseSummary candidate.attempt
    _ -> pure ()

markSummaryUnknown :: UTCTime -> Attempt.Candidate -> Transaction ()
markSummaryUnknown now candidate = settleSummary now candidate "uncertain" (Calls.CallOutcome Calls.CallTransportUnknown mempty [] Nothing Nothing Nothing) Nothing

recoverCandidates :: (ExecutionReadEffects es) => (UTCTime -> AgentIdentity -> Attempt.CandidateReference -> Transaction ()) -> Eff es (Either ExecutionError ())
recoverCandidates enqueue = catchExecutionWith id do
  -- Reclaim stopped instances even if there is no new foreground claim.
  runTransaction reclaimStoppedPermits
  due <- readMetadata (readRows () (preparable "SELECT state FROM shikigami.execution_summary_candidates WHERE state->>'status'='Pending' AND (state->>'deliverAfter')::timestamptz <= clock_timestamp() ORDER BY state->>'deliverAfter' LIMIT 32" E.noParams (D.rowList jsonRow)))
  forM_ due \old -> do
    let ref = Attempt.candidateReference old
    (_, binding) <- readMetadata (getExecution ref.executionId)
    result <- withCandidate binding.identity ref \now state actual candidate -> when (candidate == old) do
      if unsent candidate
        then do
          allowed <- summaryAllowed now state actual candidate
          if allowed
            then enqueue now actual.identity ref >> saveCandidate (candidate & #deliverAfter .~ addUTCTime 5 now)
            else withdrawSummary now candidate "expired"
        else when (candidate.attempt.phase == Attempt.DispatchStarted && maybe False (now >=) candidate.attempt.expiresAt) (markSummaryUnknown now candidate)
    either (throwIO . ExecutionAbort) pure result
    notifyCandidate ref >>= either (throwIO . ExecutionAbort) pure
  pure (Right ())

notifyCandidate :: (ExecutionReadEffects es) => Attempt.CandidateReference -> Eff es (Either ExecutionError ())
notifyCandidate ref = catchExecutionWith id do
  wake <- readMetadata do
    (state, binding) <- getExecution ref.executionId
    now <- Tx.statement () currentTime
    latestCandidate ref.executionId >>= \case
      Just c
        | Attempt.candidateReference c == ref,
          c.status `elem` [Attempt.Ready, Attempt.Discarded],
          Just wait <- c.wait,
          state.revision == wait.revision,
          state.wake == Just wait.wake,
          state.phase == Active ->
            Just <$> readPayload (ReplayAccess ref.executionId binding.identity (addUTCTime 60 now)) binding "execution-wake" wait.wake
      _ -> pure Nothing
  maybe (pure (Right ())) (publishWake (Right ref)) wake

type SummaryChoice = Maybe (Either (Attempt.JobReference, UTCTime) ModelOperationInput)

-- Registration and the ready check share the execution lock with settlement.
-- A replay replaces only the wake. The first pressure deadline is immutable.
proposeSummary :: (ExecutionReadEffects es) => ReplayAccess -> StateRevision "execution" -> Attempt.ExecutionWake -> Eff es (Either ExecutionError SummaryChoice)
proposeSummary access@(ReplayAccess execution _ _) expected wake = catchExecutionWith id do
  (_, binding) <- readMetadata (getExecution execution)
  Right <$> runTransaction do
    lockRoot binding.rootId
    (state, actual) <- getExecution execution
    unless (actual == binding && expected == state.revision && state.next == NeedModel && state.phase == Active && isNothing state.activeOperation) (abort ExecutionRevisionConflict)
    snapshot <- readPayload @ExecutionSnapshot access actual "snapshot" state.snapshot
    window <- modelReplayWindow access actual snapshot
    summaryChoice (Just wake) access state actual snapshot window

summaryChoice :: Maybe Attempt.ExecutionWake -> ReplayAccess -> ExecutionState -> ExecutionBinding -> ExecutionSnapshot -> (ReplayContext, Maybe PayloadRef, Maybe (Operation, ModelOperationInput, ReplayAssistant)) -> Transaction SummaryChoice
summaryChoice register access state binding snapshot (context, predecessor, latest)
  | isJust latest || state.next /= NeedModel = pure Nothing
  | Right (ModelTurn, _) <- prepareSnapshotInput snapshot Nothing context predecessor Nothing = pure Nothing
  | Just settings <- snapshot.policy.backgroundSummary = do
      now <- Tx.statement () currentTime
      let execution = state.executionId
          discard reason = do
            when (isJust register) (invalidateSummary execution reason)
            pure Nothing
      latestCandidate execution >>= \case
        Just candidate | candidate.status == Attempt.Ready -> do
          requireAdoption access binding snapshot candidate context predecessor >>= \case
            Right input -> pure (Just (Right input))
            Left Policy.StalePrefix -> discard "stale"
            Left Policy.PrefixTooLarge -> discard "oversize"
        Just candidate
          | candidate.status `elem` [Attempt.Pending, Attempt.Uncertain],
            candidate.reason `elem` ["accepted", "uncertain"] -> do
              let deadline = min candidate.cutoff (maybe (addUTCTime (fromIntegral settings.waitSeconds) now) (.deadline) candidate.wait)
              if now >= deadline
                then
                  if unsent candidate
                    then discard "expired"
                    else abort (ExecutionPolicyRefused "background summary dispatch unresolved at context limit")
                else do
                  forM_ register \wake -> do
                    ref <- require (payloadReference (envelope "execution-wake" (toJSON wake)))
                    unless (Just ref == state.wake) (abort ExecutionRevisionConflict)
                    let wait = Attempt.SummaryWait deadline state.revision wake.generation ref
                    saveCandidate (candidate & #wait .~ Just wait & #joined .~ True)
                  pure (Just (Left (Attempt.notification (Attempt.candidateReference candidate), deadline)))
        _ -> pure Nothing
  | otherwise = pure Nothing

-- Recover the actual source and each intervening ordinary input. A
-- replacement of even a single retained preview must reproduce an owner
-- projection at one of the original preview budgets.
requireAdoption :: ReplayAccess -> ExecutionBinding -> ExecutionSnapshot -> Attempt.Candidate -> ReplayContext -> Maybe PayloadRef -> Transaction (Either Policy.PrefixMiss ModelOperationInput)
requireAdoption access binding snapshot candidate context predecessor = do
  source <- readRows (operationKey candidate.source) selectOperation >>= maybe (abort CorruptReplay) pure
  unless (source.executionId == snapshot.executionId && source.specification.kind == ModelTurn) (abort CorruptReplay)
  original <- readPayload @ModelOperationInput access binding "operation-input" source.input
  request <- readPayload @ModelOperationInput access binding "operation-input" candidate.input
  expected <- require (Policy.earlySummary snapshot original)
  logical <- require (candidateOperation source request)
  unless (expected == Just request && logical.input == candidate.input && logical.specification.operationId == candidate.attempt.operationId) (abort CorruptReplay)
  outcome <- maybe (abort CorruptReplay) pure candidate.attempt.outcome
  result <- readPayload @OperationOutcome access binding "operation-outcome" outcome
  assistant <- case result of ModelReturned answer _ -> pure answer; _ -> abort CorruptReplay
  let operation = logical & #outcome .~ Just outcome & #continuation .~ Just NeedModel
  history <- readRows (snapshot.executionId.value, fromInteger (revisionNumber source.position - 1)) acceptedOperationsAfter
  unless (listToMaybe history == Just source && map (revisionNumber . (.position)) history == take (length history) [revisionNumber source.position ..]) (abort CorruptReplay)
  links <- chain history
  scope <- require (Policy.prefixScope snapshot original.menu)
  let fit matches = do
        selected <- require (traverse (const (Menu.menuFor snapshot (Menu.initialNames snapshot.policy <> matches))) snapshot.policy.discovery)
        current <- require (Policy.prefixScope snapshot selected)
        adoption <- require (Policy.adoptPrefix scope original.view.context (operation, request, assistant) links current context predecessor)
        case adoption of
          Left Policy.PrefixTooLarge | not (null matches) -> fit (init matches)
          other -> pure other
  fit (if isJust snapshot.policy.discovery then Menu.pending context else [])
  where
    loadOutcome op = maybe (abort CorruptReplay) (readPayload @OperationOutcome access binding "operation-outcome") op.outcome
    loadInput op = readPayload @ModelOperationInput access binding "operation-input" op.input
    chain [] = pure []
    chain (op : rest) = do
      unless (op.executionId == snapshot.executionId && op.specification.kind == ModelTurn) (abort CorruptReplay)
      input <- loadInput op
      reply <- loadOutcome op >>= \case ModelReturned value _ -> pure value; _ -> abort CorruptReplay
      let (tools, following) = span (\tool -> tool.specification.kind == ToolOperation) rest
      receipts <- forM tools \tool -> do
        unless (tool.executionId == snapshot.executionId) (abort CorruptReplay)
        (,) <$> readPayload @ToolOperationInput access binding "operation-input" tool.input <*> loadOutcome tool
      target <- case following of [] -> pure context; next : _ -> (.view.context) <$> loadInput next
      let base = input.view.context & #messages %~ (<> [AssistantTurn reply])
          matches budget = Policy.projectReceipts snapshot.policy budget base receipts == Right target
          budget = fromMaybe 4096 (listToMaybe (filter matches [4096, 2048, 1024, 512, 256, 128, 64, 32, 16, 8]))
      (Policy.PrefixLink op input reply receipts budget :) <$> chain following
