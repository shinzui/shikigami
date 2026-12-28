{-# LANGUAGE MultilineStrings #-}

-- | The sole writer for versioned approval decisions. The application
-- reservation, Keiro wake and any caller receipt share one transaction.
module Shikigami.Approval.Decision (Call (..), Outcome (..), deliver, winnerTx, retainTx) where

import Control.Monad (guard)
import Data.Aeson (Value, object, (.=))
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Time (UTCTime)
import Data.UUID (UUID)
import Data.UUID.V4 qualified as UUID
import Effectful (Eff, IOE, liftIO, (:>))
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (StepName (..), WorkflowExpectation (..), unWorkflowId, unWorkflowName)
import Keiro.Workflow.Awakeable (ReviewedAwakeable (..), WakeCandidate (..), prepareGuardedAwakeableSignal)
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema qualified as Child
import Keiro.Workflow.Schema (currentGenerationTx, lookupStepResultTx, workflowLifecycleMarkersTx)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Transaction (runTransaction)
import Kiroku.Store.Types (EventId (..))
import Shikigami.Approval.Binding (Binding (..), Stored (..), Subject (..), inputDigest)
import Shikigami.Decision.Contract (versionedDigest)

data Call = Call
  { operation :: !Text,
    actor :: !Text,
    answer :: !Text,
    payload :: !Value,
    stored :: !Stored,
    target :: !ReviewedAwakeable,
    deadline :: !UTCTime,
    lockAuthority :: !(Transaction Bool),
    publish :: !(Transaction Bool),
    stillValid :: !(Transaction Bool),
    canRead :: !(Transaction Bool)
  }

data Outcome = Won EventId | Replay EventId | Lost | Refused deriving stock (Eq, Show)

json :: E.Params Value
json = E.param (E.nonNullable E.jsonb)

flag :: D.Result Bool
flag = D.singleRow (D.column (D.nonNullable D.bool))

-- Persist at preview or at local admission, never from a read-only feed.
-- No subsequent attempt may replace the selected promise or deadline.
retainTx :: Stored -> ReviewedAwakeable -> UTCTime -> Transaction Bool
retainTx entry wait expires
  | wait.owner /= entry.binding.child || wait.allocationLabel /= StepName "decision" = pure False
  | otherwise =
      Tx.statement (object ["review" .= entry.review, "binding" .= entry.binding, "wait" .= wait, "deadline" .= expires]) $
        preparable
          """
          UPDATE shikigami.approval_bindings SET reviewed=$1::jsonb->'wait', deadline=($1->>'deadline')::timestamptz
          WHERE review_id=$1->>'review' AND binding=$1->'binding'
            AND ((reviewed IS NULL AND deadline IS NULL) OR (reviewed=$1->'wait' AND deadline=($1->>'deadline')::timestamptz))
          RETURNING true
          """
          json
          ((== Just True) <$> D.rowMaybe (D.column (D.nonNullable D.bool)))

-- A timer recovering a lost acknowledgement may encounter the human
-- winner too. Match both the private allocation and the original binding.
winnerTx :: Stored -> ReviewedAwakeable -> Transaction (Maybe EventId)
winnerTx entry wait =
  Tx.statement (object ["review" .= entry.review, "wait" .= wait, "binding" .= entry.binding]) $
    preparable
      """
      SELECT d.event_id FROM shikigami.approval_bindings b JOIN shikigami.approval_decisions d USING (review_id)
       WHERE b.review_id=$1::jsonb->>'review' AND b.binding=$1->'binding'
         AND d.target=b.reviewed AND b.reviewed=$1->'wait'
      """
      json
      (D.rowMaybe (EventId <$> D.column (D.nonNullable D.uuid)))

data Receipt = Receipt !Bool !UUID !EventId

-- If either unique key is in use we cannot dispatch again, even when
-- a different operation returned the same deterministic event id.
receipts :: Value -> Transaction [Receipt]
receipts details =
  Tx.statement details $
    preparable
      """
      SELECT operation_ref=$1::jsonb->>'operation' AND target=$1->'wait' AND actor=$1->>'actor'
             AND answer=$1->>'answer' AND input_digest=$1->>'digest' AND review_id=$1->>'review',
             attempt,event_id
        FROM shikigami.approval_decisions
       WHERE operation_ref=$1->>'operation' OR target=$1->'wait' OR review_id=$1->>'review'
      """
      json
      (D.rowList (Receipt <$> D.column (D.nonNullable D.bool) <*> D.column (D.nonNullable D.uuid) <*> (EventId <$> D.column (D.nonNullable D.uuid))))

deliver :: (Store :> es, IOE :> es) => Call -> Eff es Outcome
deliver call = do
  attempt <- liftIO UUID.nextRandom
  let entry = call.stored
      wait = call.target
      details =
        object
          [ "review" .= entry.review,
            "binding" .= entry.binding,
            "operation" .= call.operation,
            "actor" .= call.actor,
            "answer" .= call.answer,
            "digest" .= versionedDigest "shikigami.approval.answer/1" call.payload,
            "wait" .= wait,
            "attempt" .= attempt,
            "deadline" .= call.deadline
          ]
      veto ok = if ok then Right () else Left ()
      check = do
        allowed <- call.stillValid
        valid <- activeTx entry
        timely <-
          Tx.statement details $
            preparable
              """
              SELECT EXISTS (SELECT FROM shikigami.approval_bindings b
               WHERE b.review_id=$1::jsonb->>'review' AND b.binding=$1->'binding' AND b.reviewed=$1->'wait'
                 AND b.deadline=($1->>'deadline')::timestamptz
                 AND (b.deadline<=clock_timestamp())=($1->>'answer'='timeout')
                 AND NOT EXISTS (SELECT FROM shikigami.agent_cancellation_barriers
                                  WHERE target IN (b.binding->'parent',b.binding->'child')))
              """
              json
              flag
        pure (veto (allowed && valid && timely))
      reserve candidate
        | candidate.reviewed /= wait || candidate.encodedResult /= call.payload = pure (Left ())
        | otherwise =
            check >>= \case
              Left () -> pure (Left ())
              Right () -> do
                let EventId event = candidate.wakeEventId
                saved <-
                  Tx.statement (object ["call" .= details, "event" .= event]) $
                    preparable
                      """
                      INSERT INTO shikigami.approval_decisions(operation_ref,review_id,target,actor,answer,input_digest,attempt,event_id)
                      SELECT c->>'operation',c->>'review',c->'wait',c->>'actor',c->>'answer',c->>'digest',
                             (c->>'attempt')::uuid, ($1::jsonb->>'event')::uuid FROM (SELECT $1->'call' AS c) q
                      ON CONFLICT DO NOTHING RETURNING true
                      """
                      json
                      ((== Just True) <$> D.rowMaybe (D.column (D.nonNullable D.bool)))
                if saved then veto <$> call.publish else pure (Left ())
  signal <- prepareGuardedAwakeableSignal Nothing wait call.payload reserve check
  runTransaction do
    allowed <- call.lockAuthority
    held <- if allowed then retainTx entry wait call.deadline else pure False
    prior <- receipts details
    if held && null prior
      then do
        _ <- signal
        pure ()
      else Tx.condemn
  runTransaction do
    readable <- call.canRead
    rows <- receipts details
    pure $
      if not readable
        then Refused
        else case rows of
          [Receipt True winner event]
            | winner == attempt -> Won event
            | otherwise -> Replay event
          [] -> Refused
          _ -> Lost

-- Keiro owns the lifecycle and child records. Use its transaction reads
-- before reservation and again after the wake, without taking a workflow
-- row lock ahead of the guarded signal.
activeTx :: Stored -> Transaction Bool
activeTx entry = do
  let b = entry.binding
      (name, wid) = b.parent.key
      (childName, childId) = b.child.key
      gen = fromIntegral b.parent.generation
      step = lookupStepResultTx (unWorkflowId wid) (unWorkflowName name) gen
  current <- currentGenerationTx name wid
  terminal <- workflowLifecycleMarkersTx (unWorkflowId wid) (unWorkflowName name) gen
  spawned <- step (childSpawnStepName childId)
  result <- step (childResultStepName childId)
  link <- Child.lookupChildTx (unWorkflowId childId) (unWorkflowName childName)
  input <- lookupStepResultTx (unWorkflowId childId) (unWorkflowName childName) 0 "ingest-approval"
  let verified = do
        row <- link
        guard (row.parentName == unWorkflowName name && row.parentId == unWorkflowId wid && row.status == Child.Running && row.awaitStep == childResultStepName childId)
        value <- input
        guard (b.digest == inputDigest value && current == gen && null terminal && isJust spawned && result == Nothing)
        pure value
  case (verified, b.subject) of
    (Nothing, _) -> pure False
    (Just value, Permission _ expiry) ->
      Tx.statement (object ["ingest" .= value, "expires" .= expiry, "review" .= entry.review]) $
        preparable
          """
          SELECT EXISTS (SELECT 1 FROM shikigami.executions e
            JOIN shikigami.execution_transcript_operations o ON o.execution_id=e.execution_id AND o.operation_id=e.state->>'activeOperation'
            WHERE e.execution_id=$1::jsonb#>>'{ingest,request,context,executionId}' AND e.state->>'phase'='Parked'
              AND o.state#>>'{permission,reviewRequestId}'=$1->>'review'
              AND o.state#>'{permission,resolution}'='null'::jsonb
              AND o.state#>'{permission,fingerprint}'=$1#>'{ingest,request,context,fingerprint}'
              AND o.state#>'{permission,scopeDigest}'=$1#>'{ingest,request,context,scopeDigest}'
              AND o.state#>'{permission,expiresAt}'=$1->'expires' FOR SHARE OF e,o)
          """
          json
          flag
    _ -> pure True
