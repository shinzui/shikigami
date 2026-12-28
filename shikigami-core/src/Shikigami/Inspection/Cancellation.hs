{-# LANGUAGE MultilineStrings #-}

-- | Private cancellation review. Never display partial trees or use a
-- previously displayed selection as proof of authority. This read alone
-- does not fence a later spawn or establish a right to dispatch.
module Shikigami.Inspection.Cancellation (Tree, review, requests, unchanged, fenceTx, receiptFor) where

import Control.Monad (guard)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Maybe (runMaybeT)
import Data.Aeson (object, (.=))
import Data.List (nub)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.UUID.V4 qualified as UUID
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId)
import Keiro.Workflow qualified as K
import Keiro.Workflow.Child (childResultStepName)
import Keiro.Workflow.Guard qualified as Guard
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (runStoreIO)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Relations qualified as R

-- Preserve terminal members. A change in their status or parent delivery
-- invalidates the review, even when the set of workflow ids did not change.
data Tree = Tree !WorkflowId ![(K.CancellationReview, [R.Delegation])]
  deriving stock (Eq, Show)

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
    walk _ [] = pure []
    walk seen ((wid, expected) : rest) = do
      guard (Set.size seen < 100 && Set.notMember wid seen)
      current <- lookupReview wid
      guard (current.parent == expected)
      links <- children wid
      guard (Set.size seen + 1 + length links + length rest <= 100)
      let child link = (link.child, Just (current.target, childResultStepName link.child))
      more <- walk (Set.insert wid seen) (rest <> map child links)
      pure ((current, links) : more)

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
          edges = [object ["parent" .= parent.target, "name" .= K.unWorkflowName agentRunWorkflowName, "id" .= K.unWorkflowId link.child] | (parent, links) <- rows, link <- links]
          payload = object ["requests" .= batch, "operation" .= first.attribution, "edges" .= edges]
      guarded <- Guard.withExpectedWorkflowsTx expected (const (Tx.statement payload insert))
      case guarded of
        Right count | count == fromIntegral (length batch) -> pure True
        _ -> refused
  | otherwise = refused
  where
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
