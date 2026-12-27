{-# LANGUAGE DataKinds #-}

module Shikigami.Inspection.Operations.Fleet (Source, newSource, handlers) where

import Control.Concurrent.STM
import Control.Monad.IO.Class (liftIO)
import Data.Foldable (toList)
import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Ord (Down (..))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Kiroku.Store.Connection (KirokuStore)
import Relay.Pagination (PageRequest (..))
import Servant.Server.Generic (AsServer)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Selection qualified as Selection

data Progress = Progress !UTCTime !F.Scan !Bool ![F.Row]

data Source = Source !References !KirokuStore !(Selection.Cache RunReference) !(TVar (Map.Map Scope Progress))

newSource :: (References, KirokuStore) -> IO Source
newSource (refs, store) = Source refs store <$> Selection.newCache <*> newTVarIO Map.empty

handlers :: Maybe Source -> Bool -> (Scope -> VerifiedRun -> IO [CommandTarget]) -> FleetRoutes AsServer
handlers source graphs targets =
  FleetRoutes
    { listRuns = \scope request -> liftIO case source of
        Just provider | granted scope ListRuns -> list provider scope request
        _ -> pure (denied Missing),
      batchGetRuns = \scope (RunIds ids) -> liftIO do
        let wanted = Set.fromList ids
        details scope (Set.toList wanted) >>= \case
          Left fault -> pure (refuse fault)
          Right found -> pure (Ok (RunBatch (Map.elems found) (Set.toList (Set.difference wanted (Map.keysSet found))))),
      getRun = \ref scope -> liftIO do
        details scope [ref] >>= \case
          Left fault -> pure (refuse fault)
          Right found -> pure (maybe (refuse Missing) Ok (Map.lookup ref found))
    }
  where
    details scope ids = case source of
      Nothing -> pure (Left Missing)
      Just (Source refs store _ _) -> do
        resolveRows refs store scope ReadRun ids >>= \case
          Left fault -> pure (Left fault)
          Right found -> Right <$> Map.traverseWithKey (detail scope) found
    detail scope ref row = case verified row of
      Nothing -> pure (RunDetail (summary ref row) False [])
      Just run -> RunDetail (summary ref row) (graphs && permits scope ReadGraph (ownerTarget run)) <$> targets scope run

denied :: Fault -> PageResult a
denied fault = PageFault fault (snd (problem fault))

list :: Source -> Scope -> PageRequest -> IO (PageResult RunSummary)
list (Source refs store cache progress) scope request
  | request.pageSize <= 0 = pure invalid
  | otherwise = do
      selection <- case request.cursor of
        Nothing -> do
          build store progress scope >>= \case
            Left fault -> pure (Left fault)
            Right (coverage, rows) ->
              issueRows refs scope rows >>= \case
                Left fault -> pure (Left fault)
                Right keys -> do
                  page <- Selection.freeze cache scope "runs" coverage keys request
                  pure (Right (Just (coverage, page)))
        Just _ -> Right <$> Selection.resume cache scope "runs" request
      case selection of
        Left fault -> pure (denied fault)
        Right Nothing -> pure invalid
        Right (Just (coverage, page)) -> do
          resolveRows refs store scope ListRuns (toList page) >>= \case
            Left fault -> pure (denied fault)
            Right current -> do
              now <- getCurrentTime
              let stamp = T.pack (formatTime defaultTimeLocale "%FT%T%QZ" now)
              pure case traverse (\key -> summary key <$> Map.lookup key current) page of
                Nothing -> invalid
                Just result -> PageOk (Observed stamp coverage result)
  where
    invalid = BadPage (Selection.pageError request)

-- Every refresh advances a bounded scan. Never splice discoveries into
-- an issued connection. Each scope has its own private continuation.
build :: KirokuStore -> TVar (Map.Map Scope Progress) -> Scope -> IO (Either Fault (Text, [F.Row]))
build store progress scope = do
  now <- getCurrentTime
  active <- Map.filter (\(Progress end _ _ _) -> end > now) <$> readTVarIO progress
  let Progress end scan windowed prior = Map.findWithDefault (Progress (addUTCTime 120 now) F.initial False []) scope active
  F.advance store (accessFor scope ListRuns) Index.defaultRunIndexLimit scan >>= \case
    Left _ -> pure (Left Unavailable)
    Right (batch, next) -> do
      let combined = Map.fromList [(row.runId, row) | row <- prior <> batch]
          rows = sortOn (\row -> (Down row.observedSince, row.runId)) (Map.elems combined)
          -- A fetch adds at most 20 rows per lane. Flush a complete window
          -- before another fetch could exceed 256. Never drop its tail.
          full = length rows > 216
          remaining = case next of
            Just cursor -> Just (Progress end cursor (windowed || full) (if full then [] else rows))
            _ -> Nothing
      atomically do
        modifyTVar' progress (Map.take 16 . Map.alter (const remaining) scope . Map.filter (\(Progress expiry _ _ _) -> expiry > now))
      pure (Right (case next of Nothing | not windowed -> "admissions-and-own-receipts"; _ -> "partial", rows))

summary :: RunReference -> F.Row -> RunSummary
summary ref row =
  RunSummary
    ref
    (agentNameText row.agent)
    row.observedSince
    (case row.retention of F.Pending -> "pending"; F.Retained -> "retained"; F.NotRetained -> "not_retained"; F.InvalidHistory -> "invalid_history")
    (Ledger.renderRunDisposition <$> row.disposition)
    (Status.lifecycleText <$> row.lifecycle)
    row.trigger
    (case row.activity of Nothing -> Nothing; Just F.Waiting -> Just "waiting"; Just F.Executing -> Just "executing")
