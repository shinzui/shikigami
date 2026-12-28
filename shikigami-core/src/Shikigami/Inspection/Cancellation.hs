{-# LANGUAGE MultilineStrings #-}

-- | Private cancellation review. Never display partial trees or use a
-- previously displayed selection as proof of authority. This read alone
-- does not fence a later spawn or establish a right to dispatch.
module Shikigami.Inspection.Cancellation (Tree, review, impact, members, requests, unchanged, fenceTx, receiptFor) where

import Control.Monad (guard)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Maybe (runMaybeT)
import Data.Aeson (Value, object, (.=))
import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Time (getCurrentTime)
import Data.UUID.V4 qualified as UUID
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId)
import Keiro.Workflow qualified as K
import Keiro.Workflow.Awakeable (ReviewedAwakeable (..))
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema qualified as Child
import Keiro.Workflow.Guard qualified as Guard
import Keiro.Workflow.Inspection qualified as I
import Keiro.Workflow.Instance qualified as Instance
import Keiro.Workflow.Schema (stepExists)
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval.Workflow (approvalWorkflowName)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Relations qualified as R
import Shikigami.Approval.Review qualified as Approval
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as E
import Shikigami.Execution.Progress (noPendingReceipts)
import Shikigami.Execution.Transcript qualified as T
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as Driver

-- Preserve terminal members. A change in their status or parent delivery
-- invalidates the review, even when the set of workflow ids did not change.
data Tree = Tree !WorkflowId ![(K.CancellationReview, [R.Delegation])]
  deriving stock (Eq, Show)

impact :: Tree -> Value
impact (Tree _ rows) = object ["members" .= map fst rows, "links" .= [object ["parent" .= K.unWorkflowId edge.parent, "child" .= K.unWorkflowId edge.child, "createdAt" .= edge.createdAt, "unresolved" .= edge.unresolved] | (_, links) <- rows, edge <- links]]

members :: Tree -> [K.CancellationReview]
members (Tree _ rows) = map fst rows

review :: KirokuStore -> (WorkflowId -> Bool) -> WorkflowId -> IO (Maybe Tree)
review store permitted root = runMaybeT do
  first <- snapshot
  second <- snapshot
  guard (first == second)
  pure (Tree root first)
  where
    snapshot = do
      target <- lookupReview root
      -- If cancelling a subtree, verify the incoming edge as well. Its
      -- result can wake the parent even though the parent is not cancelled.
      case target.parent of
        Nothing -> pure ()
        Just (owner, step) -> do
          let (name, wid) = owner.key
          guard (name == agentRunWorkflowName && owner.generation == 0 && permitted wid && step == childResultStepName root)
          links <- children wid
          guard (length [() | link <- links, link.child == root, link.unresolved] == 1)
      walk Set.empty [(root, target.parent)]
    lookupReview wid = do
      guard (permitted wid)
      Right (Right current) <- liftIO (runStoreIO store (K.previewWorkflowCancellation agentRunWorkflowName wid))
      guard (current.target.key == (agentRunWorkflowName, wid) && current.target.generation == 0)
      pure current
    children wid = do
      Right inventory <- liftIO (R.readDelegations store wid)
      guard (inventory.coverage == R.Complete)
      pure inventory.links
    -- A completed execution can precede an output approval. It is still
    -- part of the reviewed set and must have an exact owner result.
    finishedDriver parent = do
      let (_, wid) = parent.key
          execution = T.executionIdFor (assignmentIdFor (K.unWorkflowId wid))
          child = T.executionWorkflowId execution
          name = Driver.workflowName
      Right (Right rows) <- liftIO (runStoreIO store (runTransaction (E.observeExecutionsFor (execution :| []))))
      case rows of
        [] -> pure []
        [(eid, Right fact)] -> do
          guard
            ( eid == execution
                && fact.executionId == eid
                && fact.runId == wid
                && fact.phase == T.Succeeded
                && fact.pendingReceipts == noPendingReceipts
                && fact.uncertainOperations == 0
                && fact.operationsComplete
                && fact.activityComplete
                && all (.attemptsComplete) fact.operations
            )
          Right (Right driver, Just header, Just link, True, True, Right descendants) <-
            liftIO
              ( runStoreIO store do
                  (,,,,,)
                    <$> K.previewWorkflowCancellation name child
                    <*> Instance.lookupInstance name child
                    <*> Child.lookupChild (K.unWorkflowId child) (K.unWorkflowName name)
                    <*> stepExists agentRunWorkflowName wid 0 (childSpawnStepName child)
                    <*> stepExists agentRunWorkflowName wid 0 (childResultStepName child)
                    <*> I.listWorkflowChildrenPage name child (I.OwnerPageQuery 1 Nothing)
              )
          guard
            ( driver.parent == Just (parent, childResultStepName child)
                && driver.target.key == (name, child)
                && driver.target.generation == header.generation
                && header.status == Instance.WfCompleted
                && link.status == Child.ChildCompleted
                && null descendants.items
                && descendants.nextCursor == Nothing
            )
          pure [(driver, [])]
        _ -> fail "unsupported execution"
    walk _ [] = pure []
    walk seen ((wid, expected) : rest) = do
      guard (Set.size seen < 100 && Set.notMember wid seen)
      current <- lookupReview wid
      guard (current.parent == expected)
      Right inventory <- liftIO (R.readDelegations store wid)
      (links, nested) <- case inventory.coverage of
        R.Complete -> pure (inventory.links, [])
        R.Partial -> do
          Right (Just wait) <- liftIO (Approval.current store wid getCurrentTime)
          Approval.Output _ <- pure wait.subject
          let childKey@(name, identifier) = wait.reviewed.owner.key
          guard (name == approvalWorkflowName)
          Right (Right childReview) <- liftIO (runStoreIO store (uncurry K.previewWorkflowCancellation childKey))
          guard (childReview.target == wait.reviewed.owner && childReview.parent == Just (current.target, childResultStepName identifier))
          drivers <- finishedDriver current.target
          let nested = (childReview, []) : drivers
              keys = [(K.unWorkflowName n, K.unWorkflowId i) | (r, _) <- nested, let (n, i) = r.target.key]
          Right siblings <- liftIO (R.readAlongside (pure ()) keys store wid)
          guard (siblings.coverage == R.Complete)
          pure (siblings.links, nested)
        R.Changed -> fail "unstable cancellation scope"
      guard (Set.size seen + 1 + length links + length rest + length nested <= 100)
      let child link = (link.child, Just (current.target, childResultStepName link.child))
      more <- walk (Set.insert wid seen) (rest <> map child links)
      guard (length more + 1 + length nested <= 100)
      pure ((current, links) : nested <> more)

unchanged :: KirokuStore -> (WorkflowId -> Bool) -> Tree -> IO Bool
unchanged store permitted previous@(Tree root _) = (== Just previous) <$> review store permitted root

-- Allocate once and persist the entire list before the first owner call.
-- Parent first so cancelling descendants cannot wake a still-running
-- supervisor that is itself due for cancellation.
requests :: Text -> Tree -> IO [K.CancellationRequest]
requests operation (Tree _ rows) = traverse (\(target, _) -> K.CancellationRequest target <$> UUID.nextRandom <*> pure operation) rows

receiptFor :: K.CancellationRequest -> K.ReviewedCancellationOutcome -> Maybe K.CancellationReceipt
receiptFor expected result = do
  receipt <- case result of
    K.CancellationAccepted value -> Just value
    K.CancellationReplayed value -> Just value
    _ -> Nothing
  guard (receipt.request == expected)
  pure receipt

-- | Called after reserving the authorized command in this same transaction.
-- Every failure rolls that intent back. The workflow locks serialize the
-- comparison with pre-spawn enrollment. Never dispatch inside this guard.
fenceTx :: Tree -> [K.CancellationRequest] -> Tx.Transaction Bool
fenceTx (Tree _ rows) batch
  | map (.cancellationReview) batch == map fst rows,
    first : _ <- batch,
    all ((== first.attribution) . (.attribution)) batch,
    Set.size (Set.fromList (map (.operationId) batch)) == length batch = do
      let targets = map (\(reviewed, _) -> reviewed.target) rows
          expected = nub (targets <> [owner | (r, _) <- rows, Just (owner, _) <- [r.parent]])
          edges = [object ["parent" .= owner, "name" .= K.unWorkflowName name, "id" .= K.unWorkflowId wid] | (r, _) <- rows, Just (owner, _) <- [r.parent], owner `elem` targets, let (name, wid) = r.target.key]
          waits = [r.target | (r, _) <- rows, fst r.target.key == approvalWorkflowName]
          payload = object ["requests" .= batch, "operation" .= first.attribution, "edges" .= edges]
      -- A human, timer or cancellation takes the application decision
      -- row first. Re-read winners after waiting, before instance locks.
      ready <- traverse lockPending waits
      if not (and ready)
        then refused
        else do
          guarded <- Guard.withExpectedWorkflowsTx expected (const (Tx.statement payload insert))
          case guarded of
            Right count | count == fromIntegral (length batch) -> pure True
            _ -> refused
  | otherwise = refused
  where
    lockPending expected = do
      let input = object ["child" .= expected, "id" .= K.unWorkflowId (snd expected.key)]
          json = E.param (E.nonNullable E.jsonb)
      locked <- Tx.statement input (preparable "SELECT true FROM shikigami.approval_bindings WHERE child_id=$1::jsonb->>'id' AND binding->'child'=$1->'child' FOR UPDATE" json (D.rowMaybe (D.column (D.nonNullable D.bool))))
      clear <- Tx.statement input (preparable "SELECT NOT EXISTS(SELECT 1 FROM shikigami.approval_decisions WHERE review_id=$1::jsonb->>'id')" json (D.singleRow (D.column (D.nonNullable D.bool))))
      pure (locked == Just True && clear)
    refused = Tx.condemn >> pure False
    insert =
      preparable
        """
        WITH batch AS (
          SELECT item, item#>'{review,target}' AS target
            FROM jsonb_array_elements($1::jsonb->'requests') item
        ), wanted AS (
          SELECT parent,name,id FROM jsonb_to_recordset($1->'edges') e(parent jsonb,name text,id text)
        ), reserved AS (
          SELECT r.parent,r.child_name,r.child_id
            FROM batch b JOIN shikigami.agent_child_reservations r ON r.parent=b.target
        )
        INSERT INTO shikigami.agent_cancellation_barriers (target,operation_ref,owner_key,request)
        SELECT target, $1->>'operation', (item->>'operationId')::uuid, item FROM batch
         WHERE EXISTS (SELECT 1 FROM shikigami.operator_receipts
                        WHERE operation_ref=$1->>'operation' AND outcome='accepted'
                          AND command_kind='cancel-run' AND reviewed->'requests'=$1->'requests')
           AND NOT EXISTS (TABLE wanted EXCEPT TABLE reserved)
           AND NOT EXISTS (TABLE reserved EXCEPT TABLE wanted)
        ON CONFLICT DO NOTHING
        """
        (E.param (E.nonNullable E.jsonb))
        D.rowsAffected
