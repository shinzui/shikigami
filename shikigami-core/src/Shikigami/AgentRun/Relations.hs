-- | Owner evidence for one level of delegation, before any display filtering.
-- A read is not a cancellation fence. Consumers must reject partial or changed
-- inventories and recheck the complete affected set when committing an effect.
module Shikigami.AgentRun.Relations
  ( Delegation (..),
    Inventory (..),
    Coverage (..),
    Wait (..),
    Work (..),
    readWork,
    retainedWork,
    reviewedSession,
    readDelegations,
    readDelegationsWith,
    readAlongside,
  )
where

import Control.Monad (guard)
import Data.Aeson qualified as A
import Data.Int (Int32)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (catMaybes)
import Data.Text (Text)
import Data.Time (UTCTime)
import Hasql.Pool qualified as Pool
import Hasql.Transaction (Transaction)
import Keiro.Workflow (WorkflowId, WorkflowInstanceRow (..), unWorkflowId, unWorkflowName)
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema qualified as Child
import Keiro.Workflow.Inspection qualified as I
import Keiro.Workflow.Instance (WorkflowStatus (..), lookupInstance, lookupTraceAwaitedStep)
import Keiro.Workflow.Schema (stepExists)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Fleet (Failure (..), Proof (..))
import Shikigami.Objective.Association qualified as Associations
import Shikigami.Objective.Observation qualified as Goals
import Shikigami.Objective.Reference (ObjectiveAssociation (..))
import Shikigami.Objective.Store qualified as Objectives
import Shikigami.Objective.Types qualified as Objective
import Shikigami.WorkerSession.Observation qualified as Sessions
import Shikigami.WorkerSession.Types qualified as Worker
import Shikigami.Workflow.Identity (checkWorkflowId)

data Coverage = Complete | Partial | Changed deriving stock (Eq, Show)

data Wait = Unknown | NotWaiting | Awaiting !WorkflowId deriving stock (Eq, Show)

data Delegation = Delegation
  { parent :: !WorkflowId,
    parentGeneration :: !Int32,
    child :: !WorkflowId,
    childGeneration :: !Int32,
    createdAt :: !UTCTime,
    unresolved :: !Bool
  }
  deriving stock (Eq, Show)

data Inventory = Inventory
  { coverage :: !Coverage,
    links :: ![Delegation],
    wait :: !Wait
  }
  deriving stock (Eq, Show)

-- | Two bounded reads bracket projection. Verify the whole child page again
-- (including additions and removals), the parent's current journal and hint,
-- and all child headers and input bindings. Never infer wait from display order.
readDelegations :: KirokuStore -> WorkflowId -> IO (Either Failure Inventory)
readDelegations = readDelegationsWith (pure ())

-- | The interleaving point lets the owner exercise rotation between reads.
readDelegationsWith :: IO () -> KirokuStore -> WorkflowId -> IO (Either Failure Inventory)
readDelegationsWith between = readAlongside between []

-- A second owner may establish exact non-delegation children. It must
-- verify that edge independently. Never ignore an entire family of links.
readAlongside :: IO () -> [(Text, Text)] -> KirokuStore -> WorkflowId -> IO (Either Failure Inventory)
readAlongside between other store parent = do
  let name = agentRunWorkflowName
      owner = unWorkflowName name
      changed = Inventory Changed [] Unknown
      sample = runStoreIO store do
        header <- lookupInstance name parent
        case header of
          Just row | row.generation == 0 && row.streamShare == 0 -> do
            hint <- lookupTraceAwaitedStep name parent 0
            page <- I.listWorkflowChildrenPage name parent (I.OwnerPageQuery 99 Nothing)
            case page of
              Left _ -> pure (Left Unavailable)
              Right children -> do
                let candidates = [(link, wid) | link <- children.items, link.childName == owner, Right wid <- [checkWorkflowId link.childId]]
                evidence <-
                  traverse
                    ( \(link, wid) -> do
                        spawned <- stepExists name parent 0 (childSpawnStepName wid)
                        finished <- stepExists name parent 0 (childResultStepName wid)
                        pure (link, wid, spawned, finished)
                    )
                    candidates
                pure (Right (Just (row, hint, children.items, children.nextCursor, evidence)))
          _ -> pure (Right Nothing)
      inputs evidence = Pool.use store.pool (I.lookupCurrentWorkflowsSession [(name, wid) | (_, wid, _, _) <- evidence] ["ingest-job"])
      verify (link, wid, spawned, finished) current = do
        I.CurrentWorkflow child [Just value] <- current
        A.Success job <- pure (A.fromJSON @RunJob value)
        guard (wid /= parent && link.parentId == unWorkflowId parent && link.parentName == owner)
        guard (link.awaitStep == childResultStepName wid && spawned && child.generation == 0 && child.streamShare == 0)
        guard (child.createdAt == link.createdAt && job.triggerKind == TriggeredByDelegation)
        guard (job.routeKind == AgentWorkflowRoute && job.parentRunWorkflowId == Just parent && runJobWorkflowId job == wid)
        let active = link.status == Child.Running
        guard (active /= finished && active == (child.status `elem` [WfRunning, WfSuspended]))
        pure (Delegation parent 0 wid child.generation child.createdAt active)
  sample >>= \case
    Right (Right Nothing) -> pure (Right changed)
    Right (Right first@(Just (row, hint, items, next, evidence))) -> do
      before <- inputs evidence
      between
      again <- sample
      after <- inputs evidence
      pure case (before, again, after) of
        (Right (Right children), Right (Right second), Right (Right latest))
          | first /= second || children /= latest -> Right changed
          | otherwise ->
              let links = catMaybes (zipWith verify evidence children)
                  extra = [(link.childName, link.childId) | link <- items, link.childName /= owner]
                  complete = next == Nothing && sort extra == sort other && length links + length extra == length items
                  active = [link.child | link <- links, link.unresolved]
                  waiting
                    | I.statusClassOf row /= I.ClassAwaiting = NotWaiting
                    | not complete = Unknown
                    | otherwise = case filter (\wid -> maybe (length links == 1) (== childResultStepName wid) hint) active of
                        [wid] -> Awaiting wid
                        _ -> Unknown
               in Right (Inventory (if complete then Complete else Partial) links waiting)
        _ -> Left Unavailable
    _ -> pure (Left Unavailable)

data Work = Work
  { state :: !Objective.AssignmentState,
    worker :: !(Maybe (Worker.SessionPhase, Sessions.ProgressObservation))
  }
  deriving stock (Eq, Show)

-- A job alone cannot authorize inspection of an objective. Require its
-- retained assignment and the exact owner. A finished child can identify
-- a quiescent session, never another assignment on the same session.
readWork :: WorkflowId -> Proof -> Transaction (Coverage, Maybe Work)
readWork wid proof = do
  (coverage, work, _) <- retainedWork wid proof
  pure (coverage, work)

retainedWork :: WorkflowId -> Proof -> Transaction (Coverage, Maybe Work, Maybe (Worker.ResultDisposition, Bool))
retainedWork wid proof = do
  (summary, _) <- workOwner wid proof
  pure summary

-- Even an idle worker needs a retained finished message for the exact
-- selected child and epoch. Return the same observation we verified.
reviewedSession :: WorkflowId -> Proof -> Transaction (Maybe Sessions.SessionObservation)
reviewedSession wid proof = snd <$> workOwner wid proof

workOwner :: WorkflowId -> Proof -> Transaction ((Coverage, Maybe Work, Maybe (Worker.ResultDisposition, Bool)), Maybe Sessions.SessionObservation)
workOwner wid proof = case proof.association of
  Nothing -> pure ((Complete, Nothing, Nothing), Nothing)
  Just ref -> do
    retained <- Associations.lookupRunTx wid
    if retained /= Right (Just ref)
      then pure unknown
      else do
        goals <- Goals.observeObjectivesFor (ref.objectiveId :| [])
        case goals of
          Right [(_, Right goal)]
            | goal.relationshipsComplete,
              goal.objectiveId == ref.objectiveId,
              [assignment] <- filter ((== ref.assignmentId) . (.assignmentId)) goal.assignments,
              assignment.owner == proof.identity -> do
                let work = Work assignment.state
                case assignment.sessionId of
                  Nothing -> pure ((Complete, Just (work Nothing), Nothing), Nothing)
                  Just sid -> do
                    sessions <- Sessions.observeSessionsFor (sid :| [])
                    case sessions of
                      Right [(key, Right current)]
                        | key == sid,
                          current.sessionId == sid,
                          current.boundObjective == Just ref.objectiveId,
                          current.objective == Objectives.referenceFor ref.objectiveId ref.assignmentId,
                          current.epoch == assignment.ownerEpoch,
                          Just current.rootId == assignment.rootId,
                          current.assignmentObserved -> do
                            progress <- Sessions.observeProgress current
                            case progress of
                              Just facts | facts.owner == proof.identity -> do
                                (linked, result) <- Sessions.observeChild current wid
                                let settled = fmap (\(disposition, cursor) -> (disposition, cursor <= current.consumedCursor)) result
                                pure case (linked, settled) of
                                  (Just _, _) -> ((Complete, Just (work (Just (current.phase, facts))), settled), linked)
                                  (_, Just _) -> ((Complete, Just (work Nothing), settled), Nothing)
                                  _ -> ((Partial, Just (work Nothing), Nothing), Nothing)
                              _ -> pure ((Partial, Just (work Nothing), Nothing), Nothing)
                      _ -> pure ((Partial, Just (work Nothing), Nothing), Nothing)
          _ -> pure unknown
  where
    unknown = ((Partial, Nothing, Nothing), Nothing)
