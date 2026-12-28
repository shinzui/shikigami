-- | Read-only foreground dependencies. The supported paths form a finite
-- grammar: run -> execution -> summary or run -> [execution ->] approval. Unknown children are never chased.
module Shikigami.AgentRun.Explanation
  ( Explanation (..),
    Node (..),
    Key (..),
    Edge (..),
    Action (..),
    Coverage (..),
    Failure (..),
    LocalEvidence,
    explainRun,
    pendingReview,
  )
where

import Control.Monad (filterM, guard)
import Data.Aeson (ToJSON (..), object, (.=))
import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Time (UTCTime)
import Effectful (Eff, IOE, liftIO, (:>))
import GHC.Generics (Generic)
import Keiro.Timer qualified as Timer
import Keiro.Workflow (WorkflowId, WorkflowInstanceRow (..), WorkflowName, unWorkflowId, unWorkflowName)
import Keiro.Workflow.Awakeable (AwakeableId (..))
import Keiro.Workflow.Awakeable.Schema qualified as Wake
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema qualified as Child
import Keiro.Workflow.Inspection qualified as I
import Keiro.Workflow.Instance (StoredWorkflow (..), WorkflowStatus (..), lookupInstance, lookupStoredWorkflow, lookupTraceAwaitedStep)
import Keiro.Workflow.Schema (stepExists)
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (Store, runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (ReviewRequestId, approvalWorkflowId, inspectDecisionTimer)
import Shikigami.Agent.Approval.Workflow (approvalWorkflowName)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Approval.Observation (ApprovalAssociation (..), observeApprovalAssociations)
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as E
import Shikigami.Execution.Transcript qualified as T
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as Driver
import Shikigami.Workflow.Identity (checkWorkflowId, checkWorkflowName)

data Key = Key {owner :: !Text, identifier :: !Text, generation :: !Int}
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass (ToJSON)

data Action = InspectReview ReviewRequestId deriving stock (Eq, Show)

instance ToJSON Action where
  toJSON (InspectReview review) = object ["inspectReview" .= review]

data Node = Node {key :: !Key, state :: !Text, reason :: !Text, deadline :: !(Maybe UTCTime), action :: !(Maybe Action)}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

data Edge = Edge {waiting :: !Key, dependency :: !Key}
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass (ToJSON)

data Coverage = Complete | Partial | Stale
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

data Explanation = Explanation
  { lifecycle :: !Status.RunLifecycle,
    root :: !Key,
    observedAt :: !UTCTime,
    coverage :: !Coverage,
    nodes :: ![Node],
    edges :: ![Edge]
  }
  deriving stock (Eq, Show)

instance ToJSON Explanation where
  toJSON Explanation {lifecycle, root, observedAt, coverage, nodes, edges} =
    object
      [ "lifecycle" .= Status.lifecycleText lifecycle,
        "root" .= root,
        "observedAt" .= observedAt,
        "coverage" .= coverage,
        "nodes" .= nodes,
        "edges" .= edges
      ]

data Failure = MissingAdmission | NotRetained | InvalidHistory | Unavailable deriving stock (Eq, Show)

type LocalEvidence = ReviewRequestId -> AwakeableId -> IO Bool

explainRun :: KirokuStore -> WorkflowId -> IO UTCTime -> Maybe LocalEvidence -> IO (Either Failure Explanation)
explainRun store runId clock local =
  Index.lookupAdmission store runId >>= \case
    Left Index.RunIndexStoreUnavailable -> pure (Left Unavailable)
    Left _ -> pure (Left InvalidHistory)
    Right Nothing -> pure (Left MissingAdmission)
    Right (Just (agent, _)) ->
      Status.gatherAdmittedRunFacts store agent runId >>= \case
        Left Status.RunStatusHistoryInvalid -> pure (Left InvalidHistory)
        Left _ -> pure (Left Unavailable)
        Right (Just facts) | Just row <- facts.instance_ -> do
          let lifecycle = (Status.classifyRun agent runId facts).lifecycle
          result <- runStoreIO store do
            (coverage, path, verify) <-
              if lifecycle == Status.Running
                then traceWait runId clock local row Nothing 100
                else pure (Complete, [(node row) {reason = Status.lifecycleText lifecycle, deadline = Nothing}], pure True)
            valid <- verify
            current <- lookupInstance agentRunWorkflowName runId
            now <- liftIO clock
            let fresh = valid && current == Just row && all (\n -> not (isJust n.action) || maybe False (> now) n.deadline) path
                visible = if fresh then path else [(node row) {reason = "changed", deadline = Nothing}]
                edges = zipWith (\a b -> Edge a.key b.key) visible (drop 1 visible)
            pure (Explanation lifecycle (node row).key now (if fresh then coverage else Stale) (sortOn (.key) visible) (sortOn id edges))
          pure (either (const (Left Unavailable)) Right result)
        Right _ -> pure (Left NotRetained)

node :: WorkflowInstanceRow -> Node
node row =
  let cls = I.statusClassOf row
      label = I.statusClassToText cls
      deadline = case cls of
        I.ClassSleeping -> row.wakeAfter
        I.ClassRetrying -> row.nextAttemptAt
        _ -> Nothing
   in Node (Key row.workflowName row.workflowId (fromIntegral row.generation)) label (if cls == I.ClassAwaiting then "unknown" else label) deadline Nothing

-- The final check runs after the optional inbox IO. Recheck exact coordinates
-- rather than rereading whole child pages or exposing private evidence.
type Path es = (Coverage, [Node], Eff es Bool)

traceWait :: (IOE :> es, Store :> es) => WorkflowId -> IO UTCTime -> Maybe LocalEvidence -> WorkflowInstanceRow -> Maybe E.ExecutionObservation -> Int -> Eff es (Path es)
traceWait runId clock local row execution budget = case (,) <$> checkWorkflowName row.workflowName <*> checkWorkflowId row.workflowId of
  -- Keiro parks a row whose stored id it refuses, so nothing explains its wait.
  Left _ -> pure (Partial, [node row], pure True)
  Right (name, wid) -> traceFrom runId clock local (name, wid) row execution budget

traceFrom :: (IOE :> es, Store :> es) => WorkflowId -> IO UTCTime -> Maybe LocalEvidence -> (WorkflowName, WorkflowId) -> WorkflowInstanceRow -> Maybe E.ExecutionObservation -> Int -> Eff es (Path es)
traceFrom runId clock local (name, wid) row execution budget
  | Just e <- execution, e.phase == T.Unresolved = pure (quality, [base {reason = "unresolved effect", deadline = Nothing}], pure True)
  | I.statusClassOf row /= I.ClassAwaiting = pure (quality, [base], pure True)
  | budget <= 0 = unknown
  | Just e <- execution,
    e.phase == T.Active,
    Nothing <- e.activeOperation = do
      observed <- runTransaction (E.summaryWait execId)
      case observed of
        Just (generation, limit)
          | generation == fromIntegral base.key.generation ->
              pure (quality, [base {reason = "waiting for background summary", deadline = Just limit}], (== observed) <$> runTransaction (E.summaryWait execId))
        _ -> unknown
  | otherwise =
      I.listWorkflowChildrenPage name wid (I.OwnerPageQuery budget Nothing) >>= \case
        Right page | Nothing <- page.nextCursor -> do
          active <- filterM currentLink page.items
          case active of
            [link] | link.childName == unWorkflowName approvalWorkflowName -> do
              associations <- runTransaction (observeApprovalAssociations ((name, wid) :| []))
              case associations of
                Right links | [review] <- [a.review | a <- links, unWorkflowId (approvalWorkflowId a.review) == link.childId] ->
                  case execution of
                    Nothing -> reviewWait link review Nothing
                    Just e
                      | e.phase == T.Parked,
                        Just op <- e.activeOperation,
                        Just p <- e.activePermission,
                        p.reviewRequestId == review,
                        Nothing <- p.resolution,
                        any (\o -> o.operationId == op && o.permission == Just p) e.operations ->
                          reviewWait link review (Just p.expiresAt)
                    _ -> unknown
                _ -> unknown
            [link]
              | Nothing <- execution,
                link.childName == unWorkflowName Driver.workflowName,
                link.childId == unWorkflowId (T.executionWorkflowId execId) -> do
                  observed <- readExecution execId
                  case observed of
                    Just e
                      | e.runId == runId,
                        e.executionId == execId ->
                          withChild link \child -> do
                            (coverage, path, check) <- traceWait runId clock local child (Just e) (budget - length page.items)
                            pure
                              ( coverage,
                                path,
                                do
                                  same <- (== observed) <$> readExecution execId
                                  if same then check else pure False
                              )
                    _ -> unknown
            _ -> unknown
        _ -> unknown
  where
    execId = T.executionIdFor (assignmentIdFor (unWorkflowId runId))
    base = node row
    quality = case execution of
      Just e | not (e.operationsComplete && e.activityComplete && all (.attemptsComplete) e.operations) -> Partial
      _ -> Complete
    unknown = pure (Partial, [base], pure True)
    currentLink (link :: Child.ChildRow)
      | Right child <- checkWorkflowId link.childId,
        link.status == Child.Running && link.parentName == row.workflowName && link.parentId == row.workflowId && link.awaitStep == childResultStepName child = do
          let recorded = stepExists name wid base.key.generation
          spawned <- recorded (childSpawnStepName child)
          finished <- recorded (childResultStepName child)
          awaited <- lookupTraceAwaitedStep name wid base.key.generation
          pure (spawned && not finished && maybe True (== link.awaitStep) awaited)
      | otherwise = pure False
    withChild (link :: Child.ChildRow) next = do
      let lookupRow = fmap (.instanceRow) <$> lookupStoredWorkflow link.childName link.childId
      lookupRow >>= \case
        Just child | child.status `elem` [WfSuspended, WfRunning] -> do
          (coverage, path, check) <- next child
          let verify = do
                same <- (== Just child) <$> lookupRow
                active <- currentLink link
                stillLinked <- (== Just link) <$> Child.lookupChild link.childId link.childName
                if same && active && stillLinked then check else pure False
          pure (coverage, base {reason = "waiting for child"} : path, verify)
        _ -> unknown
    reviewWait link review expiry = withChild link \child -> do
      let observed = node child
          inspect = pendingReview child
      inspect >>= \case
        Just (aid, status, fireAt) -> do
          let deadline = maybe fireAt (min fireAt) expiry
          now <- liftIO clock
          matching <- case local of
            Just matches | quality == Complete && status == Timer.Scheduled && now < deadline -> liftIO (matches review aid)
            _ -> pure False
          let approval =
                observed
                  { reason = if now >= deadline then "approval expired" else "approval pending",
                    deadline = Just deadline,
                    action = InspectReview review <$ guard matching
                  }
          pure (quality, [approval], (== Just (aid, status, fireAt)) <$> inspect)
        Nothing -> pure (Partial, [observed], pure True)

readExecution :: (Store :> es) => T.ExecutionId -> Eff es (Maybe E.ExecutionObservation)
readExecution identifier =
  runTransaction (E.observeExecutionsFor (identifier :| [])) >>= \case
    Right [(_, Right observation)] -> pure (Just observation)
    _ -> pure Nothing

pendingReview :: (IOE :> es, Store :> es) => WorkflowInstanceRow -> Eff es (Maybe (AwakeableId, Timer.TimerStatus, UTCTime))
pendingReview row
  | row.status == WfSuspended,
    Right wid <- checkWorkflowId row.workflowId =
      I.listWorkflowAwakeablesPage approvalWorkflowName wid (I.OwnerPageQuery 1 Nothing) >>= \case
        Right page
          | Nothing <- page.nextCursor,
            [wake] <- page.items,
            wake.status == Wake.Pending,
            wake.ownerWorkflowId == row.workflowId,
            wake.ownerWorkflowName == row.workflowName -> do
              let aid = AwakeableId wake.awakeableId
              fmap (\(status, deadline) -> (aid, status, deadline)) <$> inspectDecisionTimer approvalWorkflowName wid (fromIntegral row.generation) aid
        _ -> pure Nothing
  | otherwise = pure Nothing
