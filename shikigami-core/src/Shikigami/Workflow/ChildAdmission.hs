{-# LANGUAGE MultilineStrings #-}

-- | The pre-spawn reservation is private writer metadata. It adds no journal
-- step and does not change the name, arguments or result of Keiro's spawn.
-- If interrupted after reservation, replay reuses the exact same row.
module Shikigami.Workflow.ChildAdmission (spawnChild, reserveTx) where

import Control.Monad (unless, when)
import Data.Aeson (object, (.=))
import Data.Map.Strict qualified as Map
import Effectful (Eff, (:>))
import Effectful.Exception (throwIO)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (Workflow, WorkflowError (WorkflowJournalAppendError), WorkflowId, WorkflowKey, WorkflowName, currentRunGeneration, currentWorkflow, unWorkflowId, unWorkflowName)
import Keiro.Workflow.Child qualified as Child
import Keiro.Workflow.Guard qualified as Guard
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)

spawnChild :: (Workflow :> es, Store :> es) => WorkflowName -> WorkflowId -> Eff (Workflow : es) a -> Eff es (Child.ChildHandle a)
spawnChild name wid body = do
  parent <- currentWorkflow
  when (fst parent == agentRunWorkflowName) do
    generation <- currentRunGeneration
    accepted <- runTransaction (reserveTx parent generation (name, wid))
    unless accepted (throwIO (WorkflowJournalAppendError "agent child admission unavailable"))
  Child.spawnChild name wid body

-- Both writers take the same workflow guard before inspecting the other
-- writer's rows. A concurrent cancellation either sees this reservation
-- or prevents it, including retries before the child has journaled input.
reserveTx :: WorkflowKey -> Int -> WorkflowKey -> Transaction Bool
reserveTx parent generation (name, wid) =
  Guard.lockWorkflowInstancesTx [parent] >>= \case
    Right rows
      | Just observation <- Map.lookup parent rows,
        let expected = Guard.expectation observation,
        fromIntegral expected.generation == generation ->
          Tx.statement (object ["parent" .= expected, "name" .= unWorkflowName name, "id" .= unWorkflowId wid]) insert
    _ -> pure False
  where
    insert =
      preparable
        """
        WITH allowed AS (
          SELECT $1::jsonb->'parent' AS parent
           WHERE NOT EXISTS (SELECT 1 FROM shikigami.agent_cancellation_barriers WHERE target=$1->'parent')
        ), reserve AS (
          INSERT INTO shikigami.agent_child_reservations (parent,child_name,child_id)
          SELECT parent,$1->>'name',$1->>'id' FROM allowed ON CONFLICT DO NOTHING
        )
        SELECT EXISTS (SELECT 1 FROM allowed)
        """
        (E.param (E.nonNullable E.jsonb))
        (D.singleRow (D.column (D.nonNullable D.bool)))
