-- | Rebuild and authorize the bounded selection before every page, including
-- continuations. Only admitted children get a navigation reference.
module Shikigami.Inspection.Operations.Relations (Source, newSource, enabled, list) where

import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Data.Time
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Relay.Pagination (PageRequest (..))
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Relations qualified as R
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as Execution
import Shikigami.Execution.Transcript qualified as Transcript
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Selection qualified as Selection
import Shikigami.StateRevision (revisionNumber)

type GraphRead = Scope -> RunReference -> IO (Either E.Failure E.Explanation)

data Source = Source !References !KirokuStore !(Selection.Cache Relation) !(Maybe GraphRead)

newSource :: IO UTCTime -> Maybe GraphRead -> (References, KirokuStore) -> IO Source
newSource clock graph (refs, store) = Source refs store <$> Selection.newCache clock <*> pure graph

enabled :: Scope -> Bool
enabled scope = granted scope ReadRelations && granted scope ReadRun

list :: Source -> Scope -> RunReference -> PageRequest -> IO (PageResult Relation)
list (Source refs store cache graph) scope ref request
  | not (enabled scope) = pure (denied Missing)
  | request.pageSize <= 0 = pure invalid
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
                (Right rows, Right edges, Right (known, actions), Right current) | current == root -> do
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
                      let delegated n (link, key) = Relation Delegation (if link.unresolved then "active" else "settled") "root" ("agent-" <> T.pack (show n)) (Just key) (case inventory.wait of R.Unknown | link.unresolved -> Nothing; R.Awaiting child -> Just (child == link.child); _ -> Just False)
                          connections = zipWith delegated [1 :: Int ..] (zip (map fst chosen) handles)
                          selection = edges <> connections <> actions
                          complete = known && length selection <= 99 && inventory.coverage == R.Complete && length connections == length inventory.links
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
          result <- runStoreIO store (runTransaction (Execution.observeExecutionsFor (identifier :| [])))
          pure case result of
            Right (Right []) -> Right (True, [])
            Right (Right [(key, Right observed)])
              | key == identifier && observed.executionId == identifier && observed.runId == wid ->
                  let kind = \case
                        Transcript.ModelTurn -> Model
                        Transcript.ToolOperation -> Tool
                        Transcript.ModelSummary -> Summary
                        Transcript.ModelRepair -> Repair
                        Transcript.TypedDecision -> Decision
                      operation op =
                        let state = if Just op.operationId == observed.activeOperation then "current" else "recorded"
                            target = "operation-" <> T.pack (show (revisionNumber op.position))
                         in Relation (kind op.specification.kind) state "root" target Nothing Nothing
                   in Right (observed.operationsComplete && observed.activityComplete && all (.attemptsComplete) observed.operations, map operation observed.operations)
            _ -> Left Unavailable
    foreground = case graph of
      Just readGraph | granted scope ReadGraph -> do
        result <- readGraph scope ref
        pure do
          view <- Graph.view . fst <$> (result >>= Graph.project Graph.Inspection Graph.emptyAliases)
          let alias key = if key == view.root then "root" else key.identifier
              edge e =
                let state = maybe "unknown" (.reason) (find ((== e.dependency) . (.key)) view.nodes)
                 in Relation (if e.dependency.owner == "shikigami.execution" then Execution else Approval) state (alias e.waiting) (alias e.dependency) Nothing (Just True)
          pure (map edge view.edges)
      _ -> pure (Right [])
    page coverage rows = do
      let key = referenceText ref
      selected <- case request.cursor of
        Nothing -> Just <$> Selection.freeze cache scope key coverage rows request
        Just _ -> Selection.resumeCurrent cache scope key coverage rows request
      stamp <- T.pack . formatTime defaultTimeLocale "%FT%T%QZ" <$> getCurrentTime
      pure (maybe invalid (PageOk . Observed stamp coverage) selected)
