{-# LANGUAGE ViewPatterns #-}

-- | Live views share samples only within one immutable grant snapshot.
module Shikigami.Inspection.Operations.Live (Live, newLive, countersOf, graphRead, upgrade, GraphProvider) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (bracket, onException)
import Control.Monad (unless)
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Time
import Keiro.Ops.Http.Budget qualified as Budget
import Keiro.Ops.Http.Feed qualified as Feed
import Keiro.Wake qualified as Wake
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore)
import Network.WebSockets qualified as WS
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.TaskGraph qualified as G
import Shikigami.AgentRun.Watch qualified as Watch
import Shikigami.Inspection.Operations.Agents qualified as Agents
import Shikigami.Inspection.Operations.Attention qualified as Attention
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Fleet qualified as Fleet
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Relations qualified as Relations
import Shikigami.Inspection.Operations.Resources qualified as Resources
import Shikigami.Inspection.Operations.Stats qualified as Stats
import Shikigami.Inspection.Operations.Views qualified as Views
import Shikigami.Inspection.Settings
import Shikigami.Inspection.TaskGraph
import System.Timeout (timeout)

type GraphProvider = Scope -> RunReference -> IO (Either E.Failure E.Explanation)

graphRead :: References -> KirokuStore -> GraphProvider
graphRead refs store scope ref = do
  let owner = resolveRun refs store scope ReadGraph ref
  owner >>= \case
    Left Unavailable -> pure (Left E.Unavailable)
    Left _ -> pure (Left E.MissingAdmission)
    Right run -> do
      sample <- E.explainRun store (ownerId run) getCurrentTime Nothing
      latest <- owner
      pure do
        e <- sample
        unless (latest == Right run && e.root.identifier == unWorkflowId (ownerId run) && e.root.generation == fromIntegral (ownerGeneration run)) (Left E.Unavailable)
        restrict scope (ownerTarget run) (referenceText ref) e

-- Only follow the verified prefix. Never retain a private child deadline,
-- an edge to a hidden node, or an explanation derived from that node.
restrict :: Scope -> Target -> Text -> E.Explanation -> Either E.Failure E.Explanation
restrict scope facts alias e = do
  _ <- G.project G.Inspection G.emptyAliases e
  let visible key = case key.owner of
        "shikigami.execution" -> permits scope ReadEvidence facts
        "shikigami.approval" -> permits scope ReadReview facts
        _ -> False
      keyOf key = if key == e.root then key {E.identifier = alias} else key
      walk key = do
        node <- maybe (Left E.InvalidHistory) Right (find ((== key) . (.key)) e.nodes)
        let shown = node {E.key = keyOf key, E.action = Nothing}
        case find ((== key) . (.waiting)) e.edges of
          Just edge | visible edge.dependency -> (shown :) <$> walk edge.dependency
          Just _ -> pure [shown {E.reason = "unknown", E.deadline = Nothing}]
          Nothing -> pure [shown]
  nodes <- walk e.root
  let edges = zipWith (\a b -> E.Edge a.key b.key) nodes (drop 1 nodes)
  pure e {E.root = keyOf e.root, E.nodes = nodes, E.edges = edges, E.coverage = if length nodes < length e.nodes then E.Partial else e.coverage}

data Group = Group !Int !Watch.Registry !(Async ())

data Live = Live !(MVar (Map.Map Scope Group)) !Views.Views !Stats.Stats

newLive :: Stats.Stats -> IO Live
newLive counters = Live <$> newMVar Map.empty <*> Views.newViews <*> pure counters

countersOf :: Live -> Stats.Stats
countersOf (Live _ _ counters) = counters

-- Registry lifetime follows the last socket, including interrupted upgrades.
withGroup :: Live -> Scope -> Watch.Limits -> Watch.Source -> Watch.Budget -> (Watch.Registry -> IO ()) -> IO ()
withGroup (Live groups _ _) scope limits source budget = bracket acquire release
  where
    acquire = modifyMVarMasked groups \current -> case Map.lookup scope current of
      Just (Group count registry thread) -> pure (Map.insert scope (Group (count + 1) registry thread) current, registry)
      Nothing -> do
        ready <- newEmptyMVar
        thread <- asyncWithUnmask \unmask -> unmask (Watch.withRegistry limits source budget \registry -> putMVar ready registry >> atomically retry)
        result <- race (takeMVar ready) (wait thread) `onException` cancel thread
        case result of
          Right () -> fail "operations registry closed during startup"
          Left registry -> pure (Map.insert scope (Group 1 registry thread) current, registry)
    release _ = modifyMVarMasked_ groups \current -> case Map.lookup scope current of
      Just (Group 1 _ thread) -> cancel thread >> pure (Map.delete scope current)
      Just (Group count registry thread) -> pure (Map.insert scope (Group (count - 1) registry thread) current)
      Nothing -> pure current

upgrade :: Live -> Maybe GraphProvider -> Maybe Fleet.Source -> Maybe Relations.Source -> Maybe Resources.Source -> Maybe Attention.Source -> Agents.Catalog -> GraphHooks -> InspectionSettings -> Feed.FeedHandle -> Scope -> IO (Either Fault ()) -> WS.ServerApp
upgrade live@(Live _ replacements counters) provider inventory relations resources attention catalog hooks settings handle scope current pending = do
  let deliver :: IO a -> IO a
      deliver = Budget.withInspectionDelivery (inspectionLimitInt settings.deliveryDeadlineSeconds)
      valid = (== Just (Right ())) <$> timeout 500000 current
      observe (unWorkflowId -> raw) = do
        allowed <- valid
        case (provider, parseReference raw) of
          (Just sample, Just ref) | allowed && granted scope ReadGraph -> sample scope ref
          _ -> pure (Left E.MissingAdmission)
      source = Watch.Source G.Inspection observe hooks.clock (pure Wake.neverWake) hooks.beforeSample
      views = inspectionLimitInt settings.maxViews
      interval = inspectionLimitInt settings.refreshMillis * 1000
      limits = Watch.Limits views (views * inspectionLimitInt settings.maxConnections) interval interval
      budget = Watch.Budget \sample -> do
        result <- Stats.refreshed counters $ Budget.withInspectionBudget (Feed.handleBudget handle) (inspectionLimitInt settings.readDeadlineSeconds) do
          Feed.checkFeedSchema handle >>= \case
            Feed.FeedSchemaMatches -> Just <$> sample
            _ -> pure Nothing
        pure (either (const Nothing) id result)
      fenced =
        hooks
          { beforeSend = \name -> do
              hooks.beforeSend name
              ok <- valid
              unless ok (fail "operator grant changed")
          }
      protocol = Operations (\raw -> isJust provider && granted scope ReadGraph && isJust (parseReference raw)) (Views.prepare counters replacements inventory relations resources attention catalog settings handle scope valid)
      monitor = do
        remaining <- diffUTCTime scope.expires <$> getCurrentTime
        if remaining <= 0
          then pure ()
          else do
            threadDelay (ceiling (min 0.25 remaining * 1000000))
            ok <- valid
            if ok then monitor else atomically (Stats.add counters Stats.Denied 1)
  admitted <- Feed.withFeedConnection handle $ Stats.counted counters Stats.Connections do
    stats <- newTVarIO (GraphStats 0 0 0 0 0 0)
    withGroup live scope limits source budget \registry -> do
      conn <- deliver (WS.acceptRequest pending)
      race_ monitor (connectionLoop (Just counters) protocol settings handle fenced stats registry conn)
  case admitted of
    Just () -> pure ()
    Nothing -> deliver (WS.rejectRequestWith pending WS.defaultRejectRequest {WS.rejectCode = 429, WS.rejectMessage = "Busy"})
