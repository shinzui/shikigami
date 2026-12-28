-- | Private owner evidence. Call only for an already entitled run. Keep
-- the token with the reviewed observation, never in a response or cursor.
module Shikigami.Approval.Review (Pending (..), Subject (..), candidates, current, inbox) where

import Control.Monad (guard)
import Data.Aeson (toJSON)
import Data.List (sortOn)
import Data.Maybe (catMaybes)
import Data.Time (UTCTime)
import Data.UUID (UUID)
import Effectful (liftIO)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Timer qualified as Timer
import Keiro.Workflow (CancellationReview (..), StepName (..), WorkflowExpectation (..), WorkflowId, previewWorkflowCancellation, unWorkflowName)
import Keiro.Workflow.Awakeable (ReviewedAwakeable (..), reviewAwakeable)
import Keiro.Workflow.Child (childResultStepName)
import Keiro.Workflow.Child.Schema qualified as Child
import Keiro.Workflow.Instance (lookupInstance)
import Keiro.Workflow.Schema (lookupStepResult)
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (approvalWorkflowId, parseReviewRequestId, reviewRequestIdFor)
import Shikigami.Agent.Approval.Workflow (approvalWorkflowName)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Explanation qualified as Path
import Shikigami.Approval.Binding (Subject (..))
import Shikigami.Approval.Binding qualified as B
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as Driver
import Shikigami.Workflow.Identity (checkWorkflowId)

data Pending = Pending
  {reference :: !UUID, subject :: !Subject, deadline :: !UTCTime, reviewed :: !ReviewedAwakeable}
  deriving stock (Eq)

-- Establish a total order over the entire authorized population before
-- freezing the Relay selection. Tied deadlines never inherit scan order.
inbox :: UTCTime -> [(Pending, a)] -> [a]
inbox now rows =
  map snd (sortOn (\(wait, _) -> (wait.deadline, wait.reference)) (filter ((> now) . (.deadline) . fst) rows))

-- The foreground path checks the active operation, permission, parent
-- journal, child relation, timer and sole pending allocation. Bind the
-- observation to both incarnations and ask Keiro for this exact suspension.
current :: KirokuStore -> WorkflowId -> IO UTCTime -> IO (Either Path.Failure (Maybe Pending))
current store run clock =
  Path.explainRun store run clock Nothing >>= \case
    Left problem -> pure (Left problem)
    Right path
      | path.coverage == Path.Complete,
        [edge] <- [e | e <- path.edges, e.dependency.owner == unWorkflowName approvalWorkflowName],
        let key = edge.dependency,
        Right review <- parseReviewRequestId key.identifier,
        [effective] <- [t | n <- path.nodes, n.key == key, Just t <- [n.deadline]] -> do
          let name = approvalWorkflowName
              wid = approvalWorkflowId review
              gen = key.generation
          result <- runStoreIO store do
            saved <- runTransaction (B.lookupTx key.identifier)
            link <- previewWorkflowCancellation name wid
            input <- lookupStepResult name wid gen "ingest-approval"
            row <- lookupInstance name wid
            wait <- maybe (pure Nothing) Path.pendingReview row
            case (saved, link, wait) of
              (Just entry, Right observed, Just (aid, Timer.Scheduled, fireAt))
                | entry.review == key.identifier,
                  let b = entry.binding,
                  observed == CancellationReview b.child (Just (b.parent, childResultStepName wid)),
                  Just b.digest == fmap B.inputDigest input -> do
                    checked <- reviewAwakeable name wid gen (StepName "decision") aid
                    now <- liftIO clock
                    pure do
                      wake <- either (const Nothing) Just checked
                      guard (wake.owner == b.child && now < effective)
                      case b.subject of
                        Output label ->
                          guard
                            ( b.parent.key == (agentRunWorkflowName, run)
                                && reviewRequestIdFor agentRunWorkflowName run (fromIntegral b.parent.generation) label == review
                                && effective == fireAt
                            )
                        Permission _ expires -> guard (fst b.parent.key == Driver.workflowName && effective == min expires fireAt)
                        Other -> Nothing
                      pure (Pending entry.reference b.subject effective wake)
              _ -> pure Nothing
          pure (either (const (Left Path.Unavailable)) Right result)
    Right _ -> pure (Right Nothing)

-- Candidate ids are not evidence of a live wait or of access. Direct
-- lookups are independent of the inbox scan. Do not publish a truncated
-- window or an unfiltered count when the owner bound is exceeded.
candidates :: Maybe [UUID] -> Tx.Transaction (Maybe [(UUID, WorkflowId)])
candidates ids = do
  rows <-
    Tx.statement (toJSON <$> ids) $
      preparable
        "SELECT b.review_ref,b.binding#>>'{parent,name}',b.binding#>>'{parent,id}' FROM shikigami.approval_bindings b WHERE ($1::jsonb IS NULL OR b.review_ref IN (SELECT value::uuid FROM jsonb_array_elements_text($1))) AND NOT EXISTS (SELECT 1 FROM shikigami.approval_decisions d WHERE d.review_id=b.review_id) AND NOT EXISTS (SELECT 1 FROM shikigami.agent_cancellation_barriers c WHERE c.target IN (b.binding->'parent',b.binding->'child')) ORDER BY b.review_ref LIMIT 1001"
        (E.param (E.nullable E.jsonb))
        (D.rowList ((,,) <$> D.column (D.nonNullable D.uuid) <*> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.text)))
  if length rows > 1000 then pure Nothing else Just . catMaybes <$> traverse root rows
  where
    root (ref, name, identifier)
      | name == unWorkflowName agentRunWorkflowName = pure (checked ref identifier)
      | name == unWorkflowName Driver.workflowName =
          Child.lookupChildTx identifier name >>= \case
            Just link | link.parentName == unWorkflowName agentRunWorkflowName -> pure (checked ref link.parentId)
            _ -> pure Nothing
      | otherwise = pure Nothing
    checked ref = either (const Nothing) (Just . (ref,)) . checkWorkflowId
