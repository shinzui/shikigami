{-# LANGUAGE DataKinds #-}

-- | Only the session owner may execute worker commands. Observation and
-- receipt recovery have no capability to advance a handoff or close a slot.
module Shikigami.Inspection.Operations.Worker (WorkerProvider (..), WorkerReview (..), preview, confirm, recover, targets) where

import Data.Aeson qualified as A
import Data.Text (Text)
import Data.Text qualified as T
import GHC.Generics (Generic)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Session
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..))
import Shikigami.AgentRun.Relations qualified as Relations
import Shikigami.Execution.Identity (OperationId, parseOperationId)
import Shikigami.Inspection.Command qualified as C
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Supervision qualified as S
import Shikigami.StateRevision (StateRevision, revisionNumber)
import Shikigami.WorkerSession.Observation (SessionObservation (..))
import Shikigami.WorkerSession.Store qualified as Store
import Shikigami.WorkerSession.Types qualified as W

data WorkerProvider = WorkerProvider {handoffs :: !Bool, execute :: KirokuStore -> OperationId -> WorkerReview -> IO ()}

data WorkerReview = WorkerReview {run :: !Text, session :: !W.WorkerSessionId, revision :: !(StateRevision "worker-session"), epoch :: !(StateRevision "worker-owner"), transfer :: !(Maybe OperationId)}
  deriving stock (Generic, Eq)
  deriving anyclass (A.ToJSON, A.FromJSON)

kind :: WorkerReview -> Text
kind review = maybe "cancel-worker" (const "resume-handoff") review.transfer

select :: WorkerProvider -> Scope -> VerifiedRun -> Tx.Transaction (Maybe WorkerReview)
select provider scope owner
  | eligible scope,
    ownerGeneration owner == 0,
    permits scope ReadRun (ownerTarget owner) = do
      let wid = ownerId owner
          run = unWorkflowId wid
      cancel <- S.grantedTx scope "cancel-worker" run
      resume <- if provider.handoffs then S.grantedTx scope "resume-handoff" run else pure False
      if not (cancel || resume)
        then pure Nothing
        else
          Relations.reviewedSession wid (ownerProof owner) >>= \case
            Nothing -> pure Nothing
            Just observed -> do
              saved <- Store.controlStateTx observed.sessionId
              pure do
                state <- saved
                let review = WorkerReview run state.sessionId state.revision state.epoch
                if state.revision /= observed.revision || state.epoch /= observed.epoch || state.phase /= observed.phase
                  then Nothing
                  else case state.phase of
                    W.Idle | cancel, state.activeAssignment == Nothing, observed.queuedAssignments == 0 -> Just (review Nothing)
                    W.Transferring | resume, Just progress <- state.handoff, progress.stage /= W.TransferEstablished -> Just (review (Just progress.operationId))
                    _ -> Nothing
select _ _ _ = pure Nothing

targets :: Maybe WorkerProvider -> KirokuStore -> Scope -> [(RunReference, VerifiedRun)] -> IO [(RunReference, [CommandTarget])]
targets (Just provider) store scope rows | eligible scope = do
  result <-
    Pool.use
      store.pool
      ( Session.transaction Session.ReadCommitted Session.Read do
          grants <-
            Tx.statement (A.object ["subject" A..= scope.subject, "revision" A..= scope.revision, "deployment" A..= scope.deployment]) $
              preparable "SELECT target FROM shikigami.operator_control_grants WHERE subject=$1::jsonb->>'subject' AND policy_revision=$1->>'revision' AND deployment=$1->>'deployment' AND permission IN ('cancel-worker','resume-handoff') AND expires_at>clock_timestamp() LIMIT 1025" (E.param (E.nonNullable E.jsonb)) (D.rowList (D.column (D.nonNullable D.text)))
          traverse (\(ref, run) -> (ref,) <$> select provider scope run) [(ref, run) | (ref, run) <- rows, unWorkflowId (ownerId run) `elem` grants]
      )
  pure [(ref, [CommandTarget (kind review) (referenceText ref)]) | Right found <- [result], (ref, Just review) <- found]
targets _ _ _ _ = pure []

preview :: Maybe WorkerProvider -> References -> KirokuStore -> Scope -> CommandKind -> RunReference -> IO (Result CommandPreview)
preview (Just provider) refs store scope command ref
  | command `elem` [CancelWorker, ResumeHandoff] =
      resolveRun refs store scope Command ref >>= \case
        Right run -> do
          ids <- S.ticketReference
          let (label, consequence) =
                if command == CancelWorker
                  then ("cancel-worker", "Close an idle worker. No running assignment will be interrupted.")
                  else ("resume-handoff", "Resume the retained transfer. This may fence the former workspace and establish a new owner.")
          saved <- S.submit store do
            select provider scope run >>= \case
              Just review | kind review == label -> do
                allowed <- S.grantTx scope label review.run
                if allowed then fmap (review,) <$> S.issueTx scope ids label (referenceText ref) (A.toJSON review) scope.expires else pure Nothing
              _ -> pure Nothing
          pure case saved of
            Right (Just (review, ticket))
              | Right op <- parseCommandReference ticket.operation ->
                  Ok (CommandPreview ticket.ref op command (RunControl ref) ticket.expires (revisionNumber review.revision) 1 consequence)
            Left fault -> refuse fault
            _ -> refuse Missing
        Left fault -> pure (refuse fault)
preview _ _ _ _ _ _ = pure (refuse Missing)

confirm :: Maybe WorkerProvider -> References -> KirokuStore -> Scope -> S.Submission -> S.Ticket -> IO (Result CommandReceipt)
confirm (Just provider) refs store scope input ticket
  | Just ref <- parseReference ticket.target,
    A.Success review <- A.fromJSON ticket.reviewed,
    ticket.kind == kind review,
    Right key <- parseOperationId ticket.operation =
      resolveRun refs store scope Command ref >>= \case
        Left _ -> pure (refuse Conflict)
        Right run -> do
          accepted <- S.submit store do
            locked <- S.lockTx input ticket
            now <- if locked then select provider scope run else pure Nothing
            if now /= Just review
              then pure Nothing
              else do
                allowed <- S.grantTx scope ticket.kind review.run
                saved <- if allowed then S.publishTx input "accepted" else pure False
                claim <- if saved then C.claimExternalTx scope.deployment ticket.operation else pure Nothing
                case claim of
                  Just reserved -> do
                    fresh <- C.mayDispatchTx reserved \subject version label value ->
                      if (subject, version, label, value) == (scope.subject, T.pack (show scope.revision), ticket.kind, ticket.reviewed)
                        then (&&) <$> S.validTx input <*> S.grantedTx scope label review.run
                        else pure False
                    if fresh then pure claim else Tx.condemn >> pure Nothing
                  Nothing -> Tx.condemn >> pure Nothing
          case accepted of
            Left err -> pure (refuse err)
            Right Nothing -> recover store scope input ticket
            Right (Just claim) -> do
              provider.execute store key review
              _ <- S.submit store (settle claim key review)
              readReceipt store input
confirm _ _ _ _ _ _ = pure (refuse Missing)

-- Expired claims can observe a retained result. They never call execute.
recover :: KirokuStore -> Scope -> S.Submission -> S.Ticket -> IO (Result CommandReceipt)
recover store scope input ticket
  | A.Success review <- A.fromJSON ticket.reviewed,
    kind review == ticket.kind,
    Right key <- parseOperationId ticket.operation = do
      _ <- S.submit store do
        C.claimExternalTx scope.deployment ticket.operation >>= \case
          Just claim -> settle claim key review
          Nothing -> pure False
      readReceipt store input
recover _ _ _ _ = pure (refuse Conflict)

settle :: C.Claim -> OperationId -> WorkerReview -> Tx.Transaction Bool
settle claim key review = do
  confirmed <- case review.transfer of
    Nothing -> Store.closedByTx review.session review.revision review.epoch key
    Just transfer -> Store.establishedTx review.session review.epoch transfer
  C.finishExternalTx claim (if confirmed then C.OwnerAccepted (C.originalOperation claim) else C.NoEvidence)

readReceipt :: KirokuStore -> S.Submission -> IO (Result CommandReceipt)
readReceipt store input =
  S.submit store (S.existingTx input) >>= \case
    Right (Right (Just receipt)) -> pure (Ok receipt)
    Left err -> pure (refuse err)
    _ -> pure (refuse Conflict)
