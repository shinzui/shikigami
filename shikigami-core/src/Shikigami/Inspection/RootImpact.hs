-- | Review ordinary, enrolled agent runs and their delegated descendants.
-- An unverified reservation or an unsupported owner closes the whole review.
-- No production guard may be built from a point-in-time header observation.
module Shikigami.Inspection.RootImpact (Review (..), Refusal (..), reviewTx, confirmTx) where

import Control.Monad (guard)
import Control.Monad.Trans.Maybe (MaybeT (..), runMaybeT)
import Data.Aeson qualified as A
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Time (UTCTime)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Keiro.Workflow.Guard qualified as Guard
import Shikigami.Agent.Delegate.Context (delegationBudgetIdFor, delegationBudgetIdText)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Principal (identityText)
import Shikigami.Agent.Run.Key (runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName, ingestJobStepName)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (ExecutionRootId, executionRootIdText)
import Shikigami.Execution.Resources (Root (..))
import Shikigami.Execution.ResourcesStore (inspectRootTx)
import Shikigami.Workflow.Identity (checkWorkflowId)

-- Private proof. The digest alone cannot distinguish a replacement at
-- the same generation, creation time and journal contents.
data Review = Review {digest :: !Text, members :: ![Guard.WorkflowExpectation]}
  deriving stock (Eq, Show)

data Refusal = Ineligible | Changed deriving stock (Eq, Show)

data Admission = Admission
  { runId :: !WorkflowId,
    sequenceNumber :: !Int64,
    at :: !UTCTime,
    agent :: !(Maybe Text),
    principal :: !Text,
    key :: !(Maybe A.Value)
  }

-- | Take the same root lock as reserveEnrolledDelegationSlots before
-- enumerating membership. A replay can fill an outstanding slot, so even
-- one reserved child without a verified admission prevents a stop.
reviewTx :: (RunJob -> Bool) -> ExecutionRootId -> Transaction (Maybe Review)
reviewTx permitted root =
  prepare permitted root >>= \case
    Nothing -> pure Nothing
    Just (keys, verify) -> Guard.lockWorkflowInstancesTx keys >>= either (const (pure Nothing)) verify

-- | Acquire application locks first. After the guard, only publish to
-- the already locked root and the reserved receipt and audit coordinates.
confirmTx :: (RunJob -> Bool) -> ExecutionRootId -> Review -> Transaction a -> Transaction (Either Refusal a)
confirmTx permitted root expected publish =
  prepare permitted root >>= \case
    Nothing -> pure (Left Ineligible)
    Just (keys, verify)
      | Set.fromList keys /= Set.fromList (map (.key) expected.members) -> pure (Left Changed)
      | otherwise -> do
          result <- Guard.withExpectedWorkflowsTx expected.members \locked ->
            verify locked >>= \case
              Nothing -> pure (Left Ineligible)
              Just current | current == expected -> Right <$> publish
              _ -> pure (Left Changed)
          pure (either (const (Left Changed)) id result)

prepare :: (RunJob -> Bool) -> ExecutionRootId -> Transaction (Maybe ([Guard.WorkflowKey], Guard.WorkflowReview -> Transaction (Maybe Review)))
prepare permitted root = runMaybeT do
  state <- MaybeT (either (const Nothing) Just <$> inspectRootTx root)
  let readRoot :: Statement Text a -> Transaction a
      readRoot statement = Tx.statement (executionRootIdText root) statement
  (origin, binding, budgetId) <- MaybeT (readRoot originQuery)
  admissions <- MaybeT (Just <$> readRoot admissionsQuery)
  let keys = map (.runId) admissions
  guard (length keys <= 100 && origin `elem` keys && Set.size (Set.fromList keys) == length keys)
  let wanted = [(agentRunWorkflowName, wid) | wid <- keys]
  pure
    ( wanted,
      \identities -> runMaybeT do
        guard (Map.keysSet identities == Set.fromList wanted)
        jobs <- traverse (verify identities) admissions
        let owners = Map.fromList (zip keys jobs)
            reachesOrigin seen wid
              | wid == origin = True
              | Set.member wid seen = False
              | otherwise = maybe False (reachesOrigin (Set.insert wid seen)) (Map.lookup wid owners >>= (.parentRunWorkflowId))
            budget = delegationBudgetIdFor origin
            child job = job.triggerKind == TriggeredByDelegation && job.delegationBudgetId == Just budget && reachesOrigin Set.empty (runJobWorkflowId job)
        parent <- MaybeT (pure (Map.lookup origin owners))
        guard (parent.parentRunWorkflowId == Nothing && parent.triggerKind /= TriggeredByDelegation)
        guard (maybe True (== delegationBudgetIdText budget) budgetId && maybe True (== budget) parent.delegationBudgetId)
        guard (binding == A.object ["format" A..= (1 :: Int), "creator" A..= parent.identity, "agent" A..= parent.agentName, "envelope" A..= state.envelope])
        guard (all child (Map.elems (Map.delete origin owners)))
        let impact = [(unWorkflowId a.runId, a.sequenceNumber, Guard.createdAt <$> Map.lookup (agentRunWorkflowName, a.runId) identities, job) | (a, job) <- zip admissions jobs]
        pure (Review (versionedDigest "shikigami.agent-root-impact/2" (root, impact)) (map Guard.expectation (Map.elems identities)))
    )
  where
    verify identities admission = do
      observed <- MaybeT (pure (Map.lookup (agentRunWorkflowName, admission.runId) identities))
      guard ((Guard.expectation observed).generation == 0 && Guard.createdAt observed <= admission.at)
      raw <- MaybeT (Guard.lookupReviewedStepTx observed ingestJobStepName)
      job <- MaybeT (pure (case A.fromJSON raw of A.Success value -> Just value; _ -> Nothing))
      guard (job.routeKind == AgentWorkflowRoute && runJobWorkflowId job == admission.runId && job.executionRootId == Just root)
      guard (Just (agentNameText job.agentName) == admission.agent && identityText job.identity == Right admission.principal)
      guard (admission.key == Just (A.String (runKeyText job.idempotencyKey)))
      guard (job.objective == Nothing && permitted job)
      pure job

parameter :: E.Params Text
parameter = E.param (E.nonNullable E.text)

text :: D.Row Text
text = D.column (D.nonNullable D.text)

-- Other owner classes need their own membership proofs. Refuse a budget
-- attached to the wrong origin, incomplete accounting, or a child operation
-- without its matching reservation. Never trim the set to visible members.
originQuery :: Statement Text (Maybe (WorkflowId, A.Value, Maybe Text))
originQuery =
  preparable
    """
    SELECT o.workflow_id, o.binding,
           (SELECT b.budget_id FROM shikigami.delegation_budgets b WHERE b.root_workflow_id=o.workflow_id)
      FROM shikigami.execution_root_origins o
     WHERE o.root_id=$1
       AND NOT EXISTS (SELECT 1 FROM shikigami.worker_sessions WHERE binding->>'rootId'=$1)
       AND NOT EXISTS (SELECT 1 FROM shikigami.executions WHERE binding->>'rootId'=$1)
       AND NOT EXISTS (SELECT 1 FROM shikigami.initiative_admissions WHERE root_id=$1)
       AND NOT EXISTS (SELECT 1 FROM shikigami.execution_allocations WHERE root_id=$1)
       AND NOT EXISTS (
         SELECT 1 FROM shikigami.delegation_budgets b
          WHERE (b.execution_root_id=$1 OR b.root_workflow_id=o.workflow_id)
            AND (b.execution_root_id IS DISTINCT FROM $1 OR b.root_workflow_id<>o.workflow_id
              OR b.consumed>=100 OR b.consumed<>(SELECT count(*) FROM shikigami.delegation_reservations r WHERE r.budget_id=b.budget_id)))
       AND NOT EXISTS (
         SELECT 1 FROM shikigami.execution_operations e
          WHERE e.root_id=$1 AND (e.request->>'kind' IS NULL OR e.request->>'kind' NOT IN ('ModelOperation','ToolOperation'))
            AND NOT EXISTS (
              SELECT 1 FROM shikigami.delegation_reservations r JOIN shikigami.delegation_budgets b USING (budget_id)
               WHERE b.execution_root_id=$1 AND e.operation_id='delegate:'||r.child_workflow_id
                 AND e.request->>'kind'='ChildOperation' AND e.request->>'operationId'=e.operation_id))
    """
    parameter
    (D.rowMaybe ((,,) <$> D.column (D.nonNullable (D.refine checkWorkflowId D.text)) <*> D.column (D.nonNullable D.jsonb) <*> D.column (D.nullable D.text)))

-- Compare both directions before reading any journal. A later duplicate
-- admission cannot override the first one, even if it names this root.
admissionsQuery :: Statement Text [Admission]
admissionsQuery =
  preparable
    """
    WITH members AS (
      SELECT workflow_id AS run_id FROM shikigami.execution_root_origins WHERE root_id=$1
      UNION ALL
      SELECT r.child_workflow_id FROM shikigami.delegation_reservations r
        JOIN shikigami.delegation_budgets b USING (budget_id)
       WHERE b.execution_root_id=$1
    ), admitted AS (
      SELECT run_id, seq, at, agent, principal, payload FROM shikigami.action_record
       WHERE kind='run.admitted' AND payload->>'root'=$1 LIMIT 101
    )
    SELECT a.run_id, a.seq, a.at, a.agent, a.principal, a.payload->'idempotencyKey'
      FROM admitted a
     WHERE NOT EXISTS (SELECT 1 FROM members GROUP BY run_id HAVING count(*)>1)
       AND NOT EXISTS (
             SELECT 1 FROM members m FULL JOIN admitted r USING (run_id)
              WHERE m.run_id IS NULL OR r.run_id IS NULL)
       AND NOT EXISTS (
             SELECT 1 FROM admitted r JOIN shikigami.action_record earlier USING (run_id)
              WHERE earlier.kind='run.admitted' AND earlier.seq<r.seq)
       AND NOT EXISTS (
             SELECT 1 FROM shikigami.delegation_reservations r JOIN shikigami.delegation_budgets b USING (budget_id)
              WHERE b.execution_root_id=$1 AND NOT EXISTS (
                SELECT 1 FROM shikigami.execution_operations e WHERE e.root_id=$1
                  AND e.operation_id='delegate:'||r.child_workflow_id AND e.request->>'kind'='ChildOperation'))
     ORDER BY a.run_id LIMIT 101
    """
    parameter
    (D.rowList (Admission <$> D.column (D.nonNullable (D.refine checkWorkflowId D.text)) <*> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.timestamptz) <*> D.column (D.nullable D.text) <*> text <*> D.column (D.nullable D.jsonb)))
