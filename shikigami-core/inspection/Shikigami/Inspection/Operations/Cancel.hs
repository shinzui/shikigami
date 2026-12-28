{-# LANGUAGE MultilineStrings #-}

-- | A run cancellation is a durable intent. Only an authorized retry of
-- the same request can advance it. Status lookups never dispatch work.
module Shikigami.Inspection.Operations.Cancel (targets, preview, confirm, recover) where

import Data.Aeson (Value, object, (.:), (.=))
import Data.Aeson qualified as A
import Data.Aeson.Types (parseMaybe)
import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Session
import Keiro.Workflow qualified as K
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Relations qualified as R
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as Execution
import Shikigami.Execution.Transcript qualified as Transcript
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as Driver
import Shikigami.Inspection.Cancellation qualified as Tree
import Shikigami.Inspection.Command qualified as C
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Supervision qualified as S

-- Permissions are explicitly published for each run, including any
-- supervisor that can be woken by cancellation of its child.
grants :: KirokuStore -> Scope -> IO (Either Fault (Set.Set Text))
grants store scope = do
  let args = object ["deployment" .= scope.deployment, "subject" .= scope.subject, "revision" .= scope.revision]
      query =
        preparable
          """
          SELECT target FROM shikigami.operator_control_grants WHERE deployment=$1::jsonb->>'deployment'
            AND subject=$1->>'subject' AND policy_revision=$1->>'revision'
            AND permission='cancel-run' AND expires_at>clock_timestamp() LIMIT 1025
          """
          (E.param (E.nonNullable E.jsonb))
          (D.rowList (D.column (D.nonNullable D.text)))
  result <- Pool.use store.pool (Session.transaction Session.ReadCommitted Session.Read (Tx.statement args query))
  pure $ case result of
    Right ids | length ids <= 1024 -> Right (Set.fromList ids)
    _ -> Left Unavailable

targets :: KirokuStore -> Scope -> [(RunReference, VerifiedRun)] -> IO [(RunReference, [CommandTarget])]
targets store scope rows
  | eligible scope =
      grants store scope >>= \case
        Right allowed -> pure [(ref, [CommandTarget "cancel-run" (referenceText ref)]) | (ref, run) <- rows, ownerGeneration run == 0, Set.member (K.unWorkflowId (ownerId run)) allowed]
        _ -> pure []
  | otherwise = pure []

affected :: [K.CancellationReview] -> [K.WorkflowId]
affected members = nub [wid | member <- members, coordinate <- member.target : [parent | Just (parent, _) <- [member.parent]], let (name, wid) = coordinate.key, name == agentRunWorkflowName]

inventory :: KirokuStore -> Scope -> K.WorkflowId -> IO (Either Fault Tree.Tree)
inventory store scope root
  | eligible scope =
      grants store scope >>= \case
        Left err -> pure (Left err)
        Right allowed ->
          Tree.review store (flip Set.member allowed . K.unWorkflowId) root >>= \case
            Nothing -> pure (Left Missing)
            Just tree -> do
              let ids = affected (Tree.members tree)
              if null ids || length ids > 100
                then pure (Left Missing)
                else
                  F.lookupRows store (accessFor scope Command) ids >>= \case
                    Right rows
                      | length rows == length ids,
                        any (\r -> r.runId == root && r.lifecycle == Just Status.Running) rows -> do
                          valid <- S.submit store (traverse (supported tree) rows)
                          pure $ case valid of
                            Right checks | and checks -> Right tree
                            Left err -> Left err
                            _ -> Left Missing
                    Left _ -> pure (Left Unavailable)
                    _ -> pure (Left Missing)
  where
    supported tree row = case verified row of
      Just run | ownerGeneration run == 0 && permits scope ReadRun (ownerTarget run) -> do
        let wid = ownerId run
            execution = Transcript.executionIdFor (assignmentIdFor (K.unWorkflowId wid))
        work <- R.readWork wid (ownerProof run)
        evidence <- Execution.observeExecutionsFor (execution :| [])
        -- Cancellation only covers the reviewed workflows. An independently
        -- owned worker or execution must be controlled through its owner.
        let checked = case evidence of
              Right [] -> True
              Right [(key, Right fact)] -> key == execution && fact.runId == wid && any (\m -> m.target.key == (Driver.workflowName, Transcript.executionWorkflowId execution)) (Tree.members tree)
              _ -> False
        pure $ case work of
          (R.Complete, Nothing) -> checked
          (R.Complete, Just (R.Work _ Nothing)) -> checked
          _ -> False
      _ -> pure False
inventory _ _ _ = pure (Left Missing)

authorize :: Scope -> [K.CancellationRequest] -> Tx.Transaction Bool
authorize scope batch = do
  let ids = affected (map (.cancellationReview) batch)
  checks <- traverse (S.grantTx scope "cancel-run" . K.unWorkflowId) ids
  pure (eligible scope && not (null ids) && and checks)

preview :: References -> KirokuStore -> Scope -> RunReference -> IO (Result CommandPreview)
preview refs store scope ref =
  resolveRun refs store scope Command ref >>= \case
    Left err -> pure (refuse err)
    Right run ->
      inventory store scope (ownerId run) >>= \case
        Left err -> pure (refuse err)
        Right tree -> do
          ids@(_, operation) <- S.ticketReference
          batch <- Tree.requests operation tree
          let details = object ["run" .= K.unWorkflowId (ownerId run), "requests" .= batch, "impact" .= Tree.impact tree]
          saved <- S.submit store do
            allowed <- authorize scope batch
            if allowed then S.issueTx scope ids "cancel-run" (referenceText ref) details scope.expires else pure Nothing
          pure $ case saved of
            Right (Just ticket)
              | Right op <- parseCommandReference ticket.operation ->
                  Ok (CommandPreview ticket.ref op CancelRun (RunControl ref) ticket.expires (fromIntegral (ownerGeneration run)) (length batch) "Cancel the reviewed workflow tree. The resource root stays open. External effects may still settle.")
            Left err -> refuse err
            _ -> refuse Missing

decode :: Value -> Maybe [K.CancellationRequest]
decode = parseMaybe (A.withObject "cancellation" (.: "requests"))

confirm :: KirokuStore -> Scope -> S.Submission -> S.Ticket -> IO (Result CommandReceipt)
confirm store scope input ticket
  | Just requests <- decode ticket.reviewed,
    first : _ <- requests,
    length requests <= 100,
    let (name, root) = first.cancellationReview.target.key,
    name == agentRunWorkflowName = do
      selected <- inventory store scope root
      result <- S.submit store do
        locked <- S.lockTx input ticket
        allowed <- if locked then authorize scope requests else pure False
        case selected of
          Right tree
            | allowed,
              ticket.reviewed == object ["run" .= K.unWorkflowId root, "requests" .= requests, "impact" .= Tree.impact tree] -> do
                saved <- S.publishTx input "accepted"
                if saved then Tree.fenceTx tree requests else Tx.condemn >> pure False
          _ -> pure False
      case result of
        Left err -> pure (refuse err)
        Right _ -> recover store scope input ticket.operation
confirm _ _ _ _ = pure (refuse Missing)

recover :: KirokuStore -> Scope -> S.Submission -> Text -> IO (Result CommandReceipt)
recover store scope input operation = reread 100
  where
    reread :: Int -> IO (Result CommandReceipt)
    reread remaining =
      S.submit store (S.existingTx input) >>= \case
        Right (Right (Just receipt))
          | remaining > 0,
            receipt.kind == "cancel-run",
            receipt.outcome /= "final",
            eligible scope,
            Right receipt.id == parseCommandReference operation -> do
              next <- S.submit store do
                C.claimExternalTx scope.deployment operation >>= \case
                  Just claim -> fmap ((claim,) <$>) (C.claimCancellationTx claim recheck)
                  Nothing -> pure Nothing
              case next of
                Right (Just (claim, request)) -> do
                  dispatched <- runStoreIO store (K.cancelReviewedWorkflow request)
                  saved <- S.submit store $ case dispatched of
                    Right outcome | Just evidence <- Tree.receiptFor request outcome -> C.recordCancellationTx claim evidence
                    Right (K.CancellationAlreadyTerminal status) -> C.recordTerminalTx claim request status
                    _ -> C.unresolvedCancellationTx claim request
                  case (dispatched, saved) of
                    (Right (K.CancellationAccepted _), Right True) -> reread (remaining - 1)
                    (Right (K.CancellationReplayed _), Right True) -> reread (remaining - 1)
                    (Right (K.CancellationAlreadyTerminal _), Right True) -> reread (remaining - 1)
                    _ -> reread 0
                _ -> reread 0
          | otherwise -> pure (Ok receipt)
        Right (Left err) -> pure (refuse err)
        Left err -> pure (refuse err)
        _ -> do
          _ <- S.submit store (S.denyTx scope "cancel-run")
          pure (refuse Conflict)
    recheck subject policy reviewed request
      | subject == scope.subject,
        policy == T.pack (show scope.revision),
        Just batch <- decode reviewed,
        request `elem` batch =
          authorize scope batch
      | otherwise = pure False
