-- | Rebuild and authorize the bounded selection before every page, including
-- continuations. Only admitted children get a navigation reference.
module Shikigami.Inspection.Operations.Relations (Source, newSource, enabled, list) where

import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Data.Time
import Hasql.Pool qualified as Pool
import Hasql.Transaction.Sessions qualified as Tx
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination (PageRequest (..))
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Relations qualified as R
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as Execution
import Shikigami.Execution.RootObservation qualified as Root
import Shikigami.Execution.Transcript qualified as Transcript
import Shikigami.Flow.Pack (SiteReader)
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Selection qualified as Selection
import Shikigami.StateRevision (revisionNumber)
import Shikigami.WorkerSession.Observation qualified as Session
import Shikigami.Workspace.ProcessObservation qualified as Process

type GraphRead = Scope -> RunReference -> IO (Either E.Failure E.Explanation)

data Source = Source !References !KirokuStore !(Selection.Cache Relation) !(Maybe GraphRead) ![SiteReader]

newSource :: IO UTCTime -> Maybe GraphRead -> [SiteReader] -> (References, KirokuStore) -> IO Source
newSource clock graph sites (refs, store) = Source refs store <$> Selection.newCache clock <*> pure graph <*> pure sites

enabled :: Scope -> Bool
enabled scope = granted scope ReadRelations && granted scope ReadRun

list :: Source -> Scope -> RunReference -> PageRequest -> IO (PageResult Relation)
list (Source refs store cache graph sites) scope ref request
  | not (enabled scope) = pure (denied Missing)
  | request.pageSize <= 0 || request.pageSize > 99 = pure invalid
  | otherwise =
      owner >>= \case
        Left fault -> pure (denied fault)
        Right root -> do
          R.readDelegations store (ownerId root) >>= \case
            Left _ -> pure (denied Unavailable)
            Right inventory | inventory.coverage == R.Changed -> pure (denied Unavailable)
            Right inventory -> do
              let keys = map (.child) inventory.links
              visible <- if null keys then pure (Right []) else F.lookupRows store (accessFor scope ReadRelations) keys
              waits <- foreground
              activity <- operations root
              latest <- owner
              case (visible, waits, activity, latest) of
                (Right rows, Right (graphComplete, edges), Right (known, actions), Right current) | current == root -> do
                  let authorized = Map.fromList [(row.runId, row) | row <- rows, Just run <- [verified row], permits scope ReadRun (ownerTarget run)]
                      select link = do
                        row <- Map.lookup link.child authorized
                        F.Admission _ (Just proof) <- pure row.owner
                        if proof.createdAt == link.createdAt && proof.generation == link.childGeneration
                          then Just (link, row)
                          else Nothing
                      chosen = mapMaybe select inventory.links
                  issueRows refs scope (map snd chosen) >>= \case
                    Left fault -> pure (denied fault)
                    Right handles -> do
                      let blocking link
                            | not link.unresolved = Just False
                            | otherwise = case inventory.wait of
                                R.NotWaiting -> Just False
                                R.Awaiting child | Map.member child authorized -> Just (child == link.child)
                                _ -> Nothing
                          delegated n (link, key) = Relation Delegation (if link.unresolved then "active" else "settled") "root" ("agent-" <> T.pack (show n)) (Just key) (blocking link)
                          connections = zipWith delegated [1 :: Int ..] (zip (map fst chosen) handles)
                          selection = edges <> connections <> actions
                          -- Restricted coverage must not signal whether there
                          -- are other siblings outside the operator's scope.
                          unrestricted = scope.restrictions == Target Nothing Nothing Nothing Nothing
                          complete = unrestricted && graphComplete && known && length selection <= 99 && inventory.coverage == R.Complete && length connections == length inventory.links
                      page (if complete then "complete" else "partial") (take 99 selection)
                (_, _, _, Left Missing) -> pure (denied Missing)
                _ -> pure (denied Unavailable)
  where
    denied fault = PageFault fault (snd (problem fault))
    invalid = BadPage (Selection.pageError request)
    owner = resolveRun refs store scope ReadRelations ref
    operations root
      | not (permits scope ReadEvidence (ownerTarget root)) = pure (Right (True, []))
      | otherwise = do
          let wid = ownerId root
              identifier = Transcript.executionIdFor (assignmentIdFor (unWorkflowId wid))
          result <-
            Pool.use
              store.pool
              ( Tx.transaction Tx.RepeatableRead Tx.Read do
                  (coverage, work) <- R.readWork wid (ownerProof root)
                  let linked = (coverage == R.Complete, maybe [] workRows work)
                  executions <- Execution.observeExecutionsFor (identifier :| [])
                  case executions of
                    Right [] -> pure (Right linked)
                    Right [(key, Right observed)] | key == identifier && observed.executionId == identifier && observed.runId == wid -> do
                      let operations' = observed.operations
                          identifiers = NE.nonEmpty (map (.operationId) operations')
                          complete = fst linked && observed.operationsComplete && observed.activityComplete && all (.attemptsComplete) operations'
                      processes <- maybe (pure (Right [])) Process.observeUnsettledProcesses identifiers
                      charges <- case (observed.rootId, identifiers) of
                        (Just rid, Just ids) | permits scope ReadUsage (ownerTarget root) -> Root.observeCharges rid ids
                        _ -> pure (Right [])
                      (sitesKnown, remote) <- case NE.nonEmpty [op.operationId | op <- operations', op.specification.kind == Transcript.ToolOperation] of
                        Nothing -> pure (True, [])
                        Just _ | null sites || length sites > 4 -> pure (False, [])
                        Just ids ->
                          Execution.observedDispatches identifier ids >>= \case
                            Nothing -> pure (False, [])
                            Just [] -> pure (True, [])
                            Just pairs -> do
                              answers <- traverse (\reader -> reader (assignmentIdFor (unWorkflowId wid)) (ownerProof root).identity pairs) sites
                              pure case sequence answers of
                                Just selected | all (\xs -> length (take 33 xs) <= 32 && all (\x -> x `elem` map fst pairs) xs) selected -> (True, concat selected)
                                _ -> (False, [])
                      pure case (processes, charges) of
                        (Right rows, Right admitted) ->
                          let settled = [(key', process) | (key', Right process) <- rows, key' == process.operationId]
                              project = operation observed.activeOperation settled admitted remote
                           in Right (complete && sitesKnown && length settled == length rows, snd linked <> concatMap project operations')
                        _ -> Left Unavailable
                    _ -> pure (Left Unavailable)
              )
          pure (either (const (Left Unavailable)) id result)
    workRows (R.Work state worker) =
      Relation Assignment (label state) "root" "assignment" Nothing Nothing
        : case worker of
          Nothing -> []
          Just (phase, Session.ProgressObservation _ pending stage) ->
            Relation WorkerSession (label phase) "assignment" "worker" (Just ref) Nothing
              : [Relation Checkpoint "pending" "worker" "checkpoint" Nothing Nothing | pending]
                <> [Relation Handoff (label value) "worker" "handoff" (Just ref) Nothing | Just value <- [stage]]
    label value = T.toLower (T.pack (show value))
    operation active processes charges remote op =
      let kind = \case
            Transcript.ModelTurn -> Model
            Transcript.ToolOperation -> Tool
            Transcript.ModelSummary -> Summary
            Transcript.ModelRepair -> Repair
            Transcript.TypedDecision -> Decision
          state = if Just op.operationId == active then "current" else "recorded"
          target = "operation-" <> T.pack (show (revisionNumber op.position))
          related tag status suffix = Relation tag status target (target <> suffix) Nothing Nothing
       in Relation (kind op.specification.kind) state "root" target Nothing Nothing
            : [related Resource "admitted" "-resource" | op.operationId `elem` charges]
              <> [related ExecutionSite "machine" "-site" | op.operationId `elem` remote]
              <> [related Process (label process.phase) "-process" | Just process <- [lookup op.operationId processes]]
    foreground = case graph of
      Just readGraph | granted scope ReadGraph -> do
        result <- readGraph scope ref
        pure do
          view <- Graph.view . fst <$> (result >>= Graph.project Graph.Inspection Graph.emptyAliases)
          let alias key = if key == view.root then "root" else key.identifier
              edge e =
                let state = maybe "unknown" (.reason) (find ((== e.dependency) . (.key)) view.nodes)
                 in Relation (if e.dependency.owner == "shikigami.execution" then Execution else Approval) state (alias e.waiting) (alias e.dependency) Nothing (Just True)
          pure (view.coverage == E.Complete, map edge view.edges)
      _ -> pure (Right (True, []))
    page coverage rows = do
      let key = referenceText ref
      selected <- case request.cursor of
        Nothing -> Just <$> Selection.freeze cache scope key coverage rows request
        Just _ -> Selection.resumeCurrent cache scope key coverage rows request
      stamp <- T.pack . formatTime defaultTimeLocale "%FT%T%QZ" <$> getCurrentTime
      pure (maybe invalid (PageOk . Observed stamp coverage) selected)
