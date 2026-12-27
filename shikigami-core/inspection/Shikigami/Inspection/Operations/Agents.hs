module Shikigami.Inspection.Operations.Agents (Catalog, newCatalog, handlers, counts) where

import Control.Monad.IO.Class (liftIO)
import Data.Either (isRight)
import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time
import Data.UUID.V4 qualified as UUID
import Network.HTTP.Types (renderQuery)
import Relay.Pagination (PageRequest (..))
import Servant.Server.Generic (AsServer)
import Shikigami.Agent.Catalog (AgentCatalog (..))
import Shikigami.Agent.Decl qualified as Decl
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Principal (mkAgentPrincipal)
import Shikigami.Directory qualified as Directory
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Selection qualified as Selection

data Catalog = Catalog !(Map.Map AgentReference Decl.AgentDecl) !Directory.DirectoryHandle !(Selection.Cache AgentReference)

newCatalog :: IO UTCTime -> AgentCatalog -> Directory.DirectoryHandle -> IO Catalog
newCatalog clock catalog directory = do
  entries <- traverse (\decl -> (,decl) . AgentReference <$> UUID.nextRandom) (Map.elems catalog.declarations)
  Catalog (Map.fromList entries) directory <$> Selection.newCache clock

handlers :: Bool -> Catalog -> AgentRoutes AsServer
handlers hasRuns source@(Catalog catalog _ cache) =
  AgentRoutes
    { listAgents = \scope request -> liftIO do
        let invalid = BadPage (Selection.pageError request)
        if not (granted scope ListAgents)
          then pure (PageFault Missing (snd (problem Missing)))
          else
            if request.pageSize <= 0
              then pure invalid
              else do
                (now, rows) <- observe hasRuns source scope ListAgents catalog
                let ordered = map fst (sortOn (\(_, row) -> row.name) (Map.toList rows))
                selected <- case request.cursor of
                  Nothing -> Just <$> Selection.freeze cache scope "agents" "catalog" ordered request
                  Just _ -> fmap snd <$> Selection.resume cache scope "agents" request
                pure case selected >>= traverse (\ref -> Map.lookup ref rows) of
                  Just page -> PageOk (Observed (T.pack (formatTime defaultTimeLocale "%FT%T%QZ" now)) "catalog" page)
                  Nothing -> invalid,
      getAgent = \ref scope -> liftIO do
        (_, found) <- observe hasRuns source scope ReadAgent (Map.restrictKeys catalog (Set.singleton ref))
        pure (maybe (refuse Missing) Ok (Map.lookup ref found)),
      batchGetAgents = \scope (AgentIds ids) -> liftIO do
        let wanted = Set.fromList ids
        (_, found) <- observe hasRuns source scope ReadAgent (Map.restrictKeys catalog wanted)
        pure (Ok (AgentBatch (Map.elems found) (Set.toList (Set.difference wanted (Map.keysSet found)))))
    }

counts :: Catalog -> Scope -> Maybe T.Text -> IO (Maybe Int, Maybe Int)
counts source@(Catalog catalog _ _) scope agent
  | not (granted scope ListAgents) = pure (Nothing, Nothing)
  | otherwise = do
      (_, rows) <- observe False source scope ListAgents catalog
      let selected = filter (\row -> maybe True (== row.name) agent) (Map.elems rows)
      pure (Just (length selected), Just (length (filter (.admissionAvailable) selected)))

observe :: Bool -> Catalog -> Scope -> Operation -> Map.Map AgentReference Decl.AgentDecl -> IO (UTCTime, Map.Map AgentReference AgentDetail)
observe hasRuns (Catalog _ directory _) scope operation candidates = do
  snapshot <- Directory.readDirectorySnapshot directory
  now <- getCurrentTime
  let lookupRecord = Directory.snapshotPrincipal snapshot
      visible decl = permits scope operation (Target (Just (agentNameText decl.name)) Nothing Nothing Nothing)
      render identifier decl =
        let name = agentNameText decl.name
            enabled = Decl.agentEnabled decl.enabled
            (freshness, lifecycle, allowed) = case snapshot of
              Directory.DirectoryDisabledSnapshot {} -> ("disabled", "unverified", True)
              Directory.DirectoryUnavailableSnapshot {} -> ("unavailable", "unknown", False)
              Directory.DirectoryConfiguredSnapshot {} -> case lookupRecord ((.principal) <$> decl.identity) name of
                Nothing -> ("current", "unknown", False)
                Just record -> case record.lifecycle of
                  Directory.Paused -> ("current", "paused", False)
                  Directory.Deactivated -> ("current", "deactivated", False)
                  Directory.Active -> ("current", "active", isRight (mkAgentPrincipal (Decl.declarationCoordinateText record.principalId)))
            trigger = case decl.trigger of
              Decl.Schedule {} -> "schedule"
              Decl.Stream {} -> "stream"
              Decl.Event {} -> "event"
              Decl.Manual -> "manual"
            behavior = case decl.behavior of
              Decl.ShikumiProgram {} -> "shikumi_program"
              Decl.Skill {} -> "skill"
              Decl.CoordinatingSkill {} -> "coordinating_skill"
              Decl.Flow {} -> "flow"
              Decl.CodingAgent {} -> "coding_agent"
              Decl.Playbook {} -> "playbook"
            recent =
              if hasRuns && permits scope ListRuns (Target (Just name) Nothing Nothing Nothing)
                then Just ("/v1/shikigami/ops/runs" <> T.decodeUtf8 (renderQuery True [("agent", Just (T.encodeUtf8 name))]))
                else Nothing
         in AgentDetail identifier name enabled trigger behavior lifecycle (enabled && allowed) recent freshness
  pure (now, Map.mapWithKey render (Map.filter visible candidates))
