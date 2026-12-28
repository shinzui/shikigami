{-# LANGUAGE DataKinds #-}

-- | The durable child workflow for one human approval request.
module Shikigami.Agent.Approval.Workflow
  ( ApprovalWorkflowInput (..),
    ApprovalWorkflowResult (..),
    ApprovalNotificationResult (..),
    ApprovalNotificationError (..),
    ApprovalNotificationTransientFailure (..),
    ApprovalNotifier (..),
    ApprovalWorkflowEnv (..),
    defaultApprovalWorkflowEnv,
    approvalWorkflowName,
    approvalWorkflow,
    approvalRegistry,
    requestApproval,
    requestBoundApproval,
    requestToolApproval,
  )
where

import Control.Exception (Exception)
import Data.Aeson qualified as Aeson
import Data.Map.Strict qualified as Map
import Effectful (Eff, IOE, (:>))
import Effectful.Exception (throwIO)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow
  ( JournalAppendOutcome (..),
    StepName (..),
    Workflow,
    WorkflowJournalEvent (..),
    WorkflowName,
    currentRunGeneration,
    currentWorkflow,
    prepareJournalAppend,
    step,
  )
import Keiro.Workflow.Awakeable (AwakeableId (..), awakeableIdToUuid, cancelAwakeable)
import Keiro.Workflow.Awakeable.Schema qualified as Promises
import Keiro.Workflow.Child (awaitChild)
import Keiro.Workflow.Resume (WorkflowDef (..), WorkflowRegistry)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Kioku.Id (SessionId)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval
  ( ApprovalDecision,
    ApprovalRequest,
    ReviewRequestId,
    approvalWorkflowId,
    armApprovalDeadline,
    retireApprovalDeadline,
    reviewRequestIdFor,
    reviewRequestIdText,
  )
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.App (AppEffects)
import Shikigami.Approval.Binding qualified as Binding
import Shikigami.Approval.Generated.WorkflowRuntime qualified as Generated
import Shikigami.Approval.Observation (recordApprovalAssociationTx)
import Shikigami.Duration
import Shikigami.Prelude
import Shikigami.Workflow.ChildAdmission (spawnChild)

data ApprovalWorkflowInput = ApprovalWorkflowInput
  { reviewRequestId :: !ReviewRequestId,
    sessionId :: !SessionId,
    request :: !ApprovalRequest,
    deadline :: !(Duration "approval")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ApprovalWorkflowResult
  = ApprovalResolved !ApprovalDecision
  | ApprovalNotificationFailed !Text
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ApprovalNotificationResult
  = ApprovalNotificationSent
  | ApprovalNotificationPermanentFailure !Text
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ApprovalNotificationError
  = TransientNotification !Text
  | PermanentNotification !Text
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

newtype ApprovalNotificationTransientFailure = ApprovalNotificationTransientFailure Text
  deriving stock (Eq, Show)

instance Exception ApprovalNotificationTransientFailure

-- | Process resources used to publish a human-visible ask. These functions do
-- not cross the workflow journal; only 'ApprovalNotificationResult' does.
data ApprovalNotifier = ApprovalNotifier
  { recordPark :: !(SessionId -> ReviewRequestId -> AwakeableId -> ApprovalRequest -> IO ()),
    postAsk :: !(ReviewRequestId -> AwakeableId -> Duration "approval" -> ApprovalRequest -> IO (Either ApprovalNotificationError ()))
  }

newtype ApprovalWorkflowEnv = ApprovalWorkflowEnv
  { notifier :: ApprovalNotifier
  }

defaultApprovalWorkflowEnv :: ApprovalWorkflowEnv
defaultApprovalWorkflowEnv =
  ApprovalWorkflowEnv
    { notifier =
        ApprovalNotifier
          { recordPark = \_ _ _ _ -> pure (),
            postAsk = \_ _ _ _ -> pure (Right ())
          }
    }

approvalWorkflowName :: WorkflowName
approvalWorkflowName = Generated.workflowName

approvalWorkflow ::
  ApprovalWorkflowEnv ->
  Maybe ApprovalWorkflowInput ->
  Eff (Workflow : AppEffects) ApprovalWorkflowResult
approvalWorkflow ApprovalWorkflowEnv {notifier} mInput = do
  input <- step (StepName "ingest-approval") (ingestApproval mInput)
  (awakeableId, awaitDecision) <-
    Generated.allocateDeclaredAwait Generated.decisionAwait
  retireUnusedAllocations awakeableId
  notification <-
    step (StepName "notify") do
      liftIO
        ( (.recordPark)
            notifier
            ((.sessionId) input)
            ((.reviewRequestId) input)
            awakeableId
            ((.request) input)
        )
      liftIO ((.postAsk) notifier ((.reviewRequestId) input) awakeableId ((.deadline) input) ((.request) input)) >>= \case
        Right () -> pure ApprovalNotificationSent
        Left (PermanentNotification detail) -> pure (ApprovalNotificationPermanentFailure detail)
        Left (TransientNotification detail) -> throwIO (ApprovalNotificationTransientFailure detail)
  case notification of
    ApprovalNotificationPermanentFailure detail -> do
      void (cancelAwakeable awakeableId)
      pure (ApprovalNotificationFailed detail)
    ApprovalNotificationSent -> do
      armApprovalDeadline (StepName "decision") awakeableId ((.deadline) input)
      decision <- awaitDecision
      retireApprovalDeadline (StepName "decision")
      pure (ApprovalResolved decision)

-- This child has exactly one named await and never rotates. Registration
-- precedes the allocation step's journal commit. Only the committed id may
-- leave this child through notify. Recover any prior interrupted allocation
-- without exposing its token or touching another workflow's promises.
retireUnusedAllocations :: (Workflow :> es, Store :> es) => AwakeableId -> Eff es ()
retireUnusedAllocations retained = do
  (owner, wid) <- currentWorkflow
  let scan cursor = do
        rows <- Promises.lookupAwakeablesOfOwnerPage (unWorkflowName owner) (unWorkflowId wid) cursor 64
        forM_ rows \row ->
          when (row.status == Promises.Pending && row.awakeableId /= awakeableIdToUuid retained) $
            void (cancelAwakeable (AwakeableId row.awakeableId))
        case reverse rows of
          lastRow : _ | length rows == 64 -> scan (Just (lastRow.createdAt, lastRow.awakeableId))
          _ -> pure ()
  scan Nothing

approvalRegistry :: ApprovalWorkflowEnv -> WorkflowRegistry AppEffects
approvalRegistry env =
  Map.singleton Generated.workflowName (WorkflowDef \_workflowId -> approvalWorkflow env Nothing)

requestApproval ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  Text ->
  SessionId ->
  ApprovalRequest ->
  Duration "approval" ->
  Eff es ApprovalWorkflowResult
requestApproval requestKey sessionId request deadline = do
  (parentName, parentId) <- currentWorkflow
  generation <- currentRunGeneration
  let reviewRequestId = reviewRequestIdFor parentName parentId generation requestKey
  requestWithSubject (if parentName == agentRunWorkflowName then Binding.Output requestKey else Binding.Other) reviewRequestId sessionId request deadline

-- A caller that has already persisted the immutable permission binding keeps
-- its review identity across driver rotations. Child labels and codecs are the
-- same as the original approval path.
requestBoundApproval ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  ReviewRequestId -> SessionId -> ApprovalRequest -> Duration "approval" -> Eff es ApprovalWorkflowResult
requestBoundApproval = requestWithSubject Binding.Other

requestToolApproval ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  Text -> UTCTime -> ReviewRequestId -> SessionId -> ApprovalRequest -> Duration "approval" -> Eff es ApprovalWorkflowResult
requestToolApproval tool expires = requestWithSubject (Binding.Permission tool expires)

requestWithSubject ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  Binding.Subject -> ReviewRequestId -> SessionId -> ApprovalRequest -> Duration "approval" -> Eff es ApprovalWorkflowResult
requestWithSubject subject reviewRequestId sessionId request deadline = do
  let childId = approvalWorkflowId reviewRequestId
      input = ApprovalWorkflowInput {reviewRequestId, sessionId, request, deadline}
  child <-
    spawnChild
      Generated.workflowName
      childId
      (pure (ApprovalNotificationFailed "approval child is driven from the workflow registry"))
  now <- liftIO getCurrentTime
  (parentName, parentId) <- currentWorkflow
  generation <- currentRunGeneration
  let encoded = Binding.stamp (Aeson.toJSON input)
      -- Tool retries recompute remaining time from the same absolute
      -- expiry. Only the original duration may survive in the journal.
      matches stored = case Aeson.fromJSON stored of
        Aeson.Success (original :: ApprovalWorkflowInput) ->
          let expected = case subject of
                Binding.Permission {} -> input {deadline = original.deadline}
                _ -> input
           in original == expected && stored == Binding.stamp (Aeson.toJSON original)
        _ -> False
      reject = Tx.condemn >> pure (Left "approval ingest binding changed")
      bind fresh stored = do
        ok <- Binding.publishTx fresh (reviewRequestIdText reviewRequestId) (parentName, parentId) generation (Generated.workflowName, childId) subject stored
        if ok then pure (Right ()) else reject
  appendTx <-
    prepareJournalAppend
      Generated.workflowName
      childId
      0
      StepRecorded {stepName = "ingest-approval", result = encoded, recordedAt = now}
  admitted <- runTransaction do
    recordApprovalAssociationTx reviewRequestId parentName parentId >>= \case
      Left problem -> pure (Left (show problem))
      Right () ->
        appendTx >>= \case
          JournalAppended {} -> bind True encoded
          JournalAlreadyPresent stored
            | matches stored -> bind False stored
            | Aeson.Success (original :: ApprovalWorkflowInput) <- Aeson.fromJSON stored,
              stored == Aeson.toJSON original,
              original == (case subject of Binding.Permission {} -> input {deadline = original.deadline}; _ -> input) -> do
                existing <- Binding.lookupTx (unWorkflowId childId)
                if existing == Nothing then pure (Right ()) else reject
            | otherwise -> reject
          other -> Tx.condemn >> pure (Left (show other))
  either (liftIO . ioError . userError) pure admitted
  awaitChild child

ingestApproval :: (IOE :> es) => Maybe ApprovalWorkflowInput -> Eff es ApprovalWorkflowInput
ingestApproval = \case
  Just input -> pure input
  Nothing -> liftIO (ioError (userError "approval workflow resumed before ingest-approval was journaled"))
