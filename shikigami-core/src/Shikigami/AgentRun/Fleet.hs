-- | Read-only inventory. Never reconcile a queue, follow a session name,
-- or use a later admission to repair the original principal.
module Shikigami.AgentRun.Fleet
  ( Access (..),
    Owner (..),
    Proof (..),
    Row (..),
    Retention (..),
    Activity (..),
    Scan,
    initial,
    advance,
    lookupRows,
    inspectAdmission,
    Failure (..),
  )
where

import Control.Monad (guard)
import Data.Aeson qualified as A
import Data.Bifunctor (first)
import Data.Int (Int32)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Time (UTCTime)
import Keiro.Workflow (WorkflowId (..), WorkflowInstanceRow (..))
import Keiro.Workflow.Instance (WorkflowStatus (..))
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination qualified as Relay
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (identityText)
import Shikigami.Agent.Run.Key (RunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), runJobWorkflowId)
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Objective.Reference (ObjectiveAssociation (..))
import Shikigami.Objective.Types (objectiveIdText)

data Access = Access
  { caller :: !Ledger.CallerAttribution,
    agent :: !(Maybe AgentName),
    visible :: !(AgentName -> WorkflowId -> Maybe Text -> Maybe Text -> Bool)
  }

data Failure = Unavailable deriving stock (Eq, Show)

data Retention = Pending | Retained | NotRetained | InvalidHistory deriving stock (Eq, Show)

data Activity = Waiting | Executing deriving stock (Eq, Show)

-- | Only identity evidence belongs in navigation bindings. Do not cache
-- workflows, jobs, acceptance payloads, or mutable lifecycle data.
data Proof = Proof
  { createdAt :: !UTCTime,
    generation :: !Int32,
    repository :: !(Maybe Text),
    objective :: !(Maybe Text)
  }
  deriving stock (Eq)

data Owner
  = Receipt !Ledger.CallerAttribution !AgentName !RunKey !UTCTime
  | Admission !Index.FirstAdmission !(Maybe Proof)
  deriving stock (Eq)

data Row = Row
  { runId :: !WorkflowId,
    agent :: !AgentName,
    owner :: !Owner,
    observedSince :: !UTCTime,
    retention :: !Retention,
    disposition :: !(Maybe Ledger.RunDisposition),
    lifecycle :: !(Maybe Status.RunLifecycle),
    trigger :: !(Maybe Text),
    activity :: !(Maybe Activity)
  }
  deriving stock (Eq)

authorized :: Access -> Row -> Bool
authorized access row =
  let proof = case row.owner of Admission _ verified -> verified; Receipt {} -> Nothing
   in maybe True (== row.agent) access.agent
        && access.visible row.agent row.runId (proof >>= (.repository)) (proof >>= (.objective))

-- | Only the original generation has a proven link to the admission.
-- Even unrestricted operators cannot navigate to a replacement workflow.
inspectAdmission :: KirokuStore -> WorkflowId -> Index.FirstAdmission -> IO (Either Failure (Maybe Row))
inspectAdmission store wid admission = do
  result <- Status.gatherAdmittedRunFacts store admission.agent wid
  pure (fromOwner wid admission result)

fromOwner :: WorkflowId -> Index.FirstAdmission -> Either Status.RunStatusFailure (Maybe Status.RunFacts) -> Either Failure (Maybe Row)
fromOwner wid admission result =
  let historic retention = Row wid admission.agent (Admission admission Nothing) admission.admittedAt retention Nothing Nothing Nothing Nothing
   in case result of
        Left Status.RunStatusStoreUnavailable -> Left Unavailable
        Left Status.RunStatusHistoryInvalid -> Right (Just (historic InvalidHistory))
        Right Nothing -> Right (Just (historic NotRetained))
        Right (Just facts) -> Right do
          row <- facts.instance_
          value <- Map.lookup "ingest-job" facts.steps
          A.Success job <- pure (A.fromJSON @RunJob value)
          guard (job.routeKind == AgentWorkflowRoute && job.agentName == admission.agent && runJobWorkflowId job == wid)
          guard (Just (runKeyText job.idempotencyKey) == admission.idempotencyKey && identityText job.identity == Right admission.principal)
          guard (row.createdAt <= admission.admittedAt && row.generation == 0)
          guard (all (\receipt -> receipt.runKey == job.idempotencyKey && receipt.payloadFingerprint == Ledger.runRequestFingerprint job) facts.request)
          let proof = Proof row.createdAt row.generation job.repository (objectiveIdText . (.objectiveId) <$> job.objective)
              status = Status.classifyRun admission.agent wid facts
              activity = case (status.lifecycle, row.status) of
                (Status.Running, WfSuspended) -> Just Waiting
                (Status.Running, WfRunning) -> Just Executing
                _ -> Nothing
          pure (Row wid admission.agent (Admission admission (Just proof)) admission.admittedAt Retained ((.disposition) <$> facts.request) (Just status.lifecycle) status.trigger activity)

queued :: Access -> Ledger.RunRequestRow -> Maybe Row
queued access receipt = do
  guard (receipt.requestedBy == access.caller && receipt.runKey == Ledger.httpRunKey receipt.agentName receipt.idempotencyKey)
  let owner = Receipt receipt.requestedBy receipt.agentName receipt.runKey receipt.acceptedAt
      row = Row receipt.runId receipt.agentName owner receipt.acceptedAt Pending (Just receipt.disposition) Nothing Nothing Nothing
  guard (authorized access row)
  pure row

-- | Both lanes have private, exclusive keysets. A completed lane stays
-- closed while the other advances. The caller freezes the resulting union.
data Lane cursor = Start | More !cursor | Done

data Scan = Scan !(Lane Index.RunCursor) !(Lane Relay.Cursor)

initial :: Scan
initial = Scan Start Start

boundary :: Lane a -> Maybe a
boundary (More key) = Just key
boundary _ = Nothing

advance :: KirokuStore -> Access -> Index.RunIndexLimit -> Scan -> IO (Either Failure ([Row], Maybe Scan))
advance store access limit (Scan admitted pending) = do
  receipts <- case pending of
    Done -> pure (Right ([], Done))
    _ -> do
      let request = Relay.PageRequest (Index.runIndexLimitInt limit) Relay.Forward (boundary pending)
      result <- Ledger.pendingRequests store.pool access.caller access.agent request
      pure do
        page <- first (const Unavailable) result
        let next = if page.pageInfo.hasNextPage then maybe Done More page.pageInfo.endCursor else Done
        pure (map (.node) page.edges, next)
  admissions <- case admitted of
    Done -> pure (Right ([], Nothing))
    _ -> Index.scanFirstAdmissions store (Index.RunIndexQuery access.agent (boundary admitted) limit)
  case (admissions, receipts) of
    (Right (rows, cursor), Right (requests, next)) -> do
      resolved <- classify store access rows requests
      let scan = case (cursor, next) of
            (Nothing, Done) -> Nothing
            _ -> Just (Scan (maybe Done More cursor) next)
      pure ((,scan) <$> resolved)
    _ -> pure (Left Unavailable)

lookupRows :: KirokuStore -> Access -> [WorkflowId] -> IO (Either Failure [Row])
lookupRows store access ids = do
  let distinct = Set.toList (Set.fromList ids)
  receipts <- Ledger.pendingRequestsById store.pool access.caller distinct
  admissions <- Index.lookupFirstAdmissions store distinct
  case (admissions, receipts) of
    (Right rows, Right requests) -> classify store access (Map.toList rows) requests
    _ -> pure (Left Unavailable)

classify :: KirokuStore -> Access -> [(WorkflowId, Either Index.RunIndexFailure Index.FirstAdmission)] -> [Ledger.RunRequestRow] -> IO (Either Failure [Row])
classify store access rows requests = do
  let claimed = Set.fromList (map fst rows)
      candidates = [(wid, admission) | (wid, Right admission) <- rows, maybe True (== admission.agent) access.agent]
      pending = mapMaybe (queued access) [receipt | receipt <- requests, Set.notMember receipt.runId claimed]
  facts <- Status.gatherAdmittedBatch store [(admission.agent, wid) | (wid, admission) <- candidates]
  let results = zipWith (uncurry fromOwner) candidates facts
  pure do
    admitted <- catMaybes <$> sequence results
    pure (filter (authorized access) admitted <> pending)
