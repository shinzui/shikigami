{-# LANGUAGE DataKinds #-}

module Shikigami.Inspection.Operations.Fleet (Source, newSource, handlers, overview, Filters, filtered, list, totals) where

import Control.Concurrent.STM
import Control.Monad (guard)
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
import Servant.Server (Handler)
import Servant.Server.Generic (AsServer)
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Inspection.Operations.Agents qualified as Agents
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Selection qualified as Selection

data Filters = Filters
  { agent :: !(Maybe Text),
    trigger :: !(Maybe Text),
    objective :: !(Maybe Text),
    lifecycle :: !(Maybe Text),
    activity :: !(Maybe Text),
    start :: !(Maybe UTCTime),
    end :: !(Maybe UTCTime)
  }
  deriving stock (Eq, Ord, Show)

type Query a = Maybe Text -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe Text -> a

filtered :: (Filters -> a) -> (Problem -> a) -> Query a
filtered accept reject agent trigger objective lifecycle activity start end =
  let valid = do
        (lower, upper) <- Selection.interval start end
        guard (all (\t -> not (T.null (T.strip t)) && T.length t <= 512) [t | Just t <- [agent, objective]])
        guard (all (`elem` ["event", "stream", "schedule", "delegation", "operator"]) trigger)
        guard (all (`elem` ["accepted", "running", "succeeded", "failed", "cancelled"]) lifecycle)
        guard (all (`elem` ["waiting", "executing"]) activity)
        pure (Filters agent trigger objective lifecycle activity lower upper)
   in maybe (reject (Problem "about:blank" "Unprocessable Entity" 422 "Check the requested filters and UTC time range." "invalid_filter" False)) accept valid

matches :: Filters -> F.Row -> Bool
matches filters row =
  let same expected actual = maybe True (\value -> actual == Just value) expected
      objective = case row.owner of F.Admission _ (Just proof) -> proof.objective; _ -> Nothing
   in same filters.trigger row.trigger
        && same filters.objective objective
        && same filters.lifecycle (Status.lifecycleText <$> row.lifecycle)
        && same filters.activity (activityText row)
        && maybe True (<= row.observedSince) filters.start
        && maybe True (> row.observedSince) filters.end
        && maybe True (== agentNameText row.agent) filters.agent

activityText :: F.Row -> Maybe Text
activityText row = case row.activity of Nothing -> Nothing; Just F.Waiting -> Just "waiting"; Just F.Executing -> Just "executing"

overview :: Maybe Source -> Agents.Catalog -> Scope -> Query (Handler (FilterResult (Result Overview)))
overview source catalog scope = filtered (\filters -> liftIO (Selected <$> totals source catalog scope filters)) (pure . BadFilter)

totals :: Maybe Source -> Agents.Catalog -> Scope -> Filters -> IO (Result Overview)
totals (Just (Source _ store _ progress)) catalog scope filters
  | granted scope ReadOverview && granted scope ListRuns = do
      build store progress scope filters >>= \case
        Left fault -> pure (refuse fault)
        Right (coverage, rows) -> do
          (visible, available) <- Agents.counts catalog scope filters.agent
          now <- getCurrentTime
          let count test = length (filter test rows)
              active = count (\row -> row.lifecycle == Just Status.Running)
              waiting = count (\row -> row.activity == Just F.Waiting)
              failed = count (\row -> row.lifecycle == Just Status.Failed)
              terminal = count (\row -> row.lifecycle `elem` map Just [Status.Succeeded, Status.Failed, Status.Cancelled])
              pending = count (\row -> row.retention == F.Pending)
              unknown = length rows - active - terminal - pending
          pure (Ok (Overview now coverage (length rows) active waiting failed terminal pending unknown visible available))
totals _ _ _ _ = pure (refuse Missing)

data Progress = Progress !UTCTime !F.Scan !Bool ![F.Row]

data Source = Source !References !KirokuStore !(Selection.Cache RunReference) !(TVar (Map.Map (Scope, Filters) Progress))

newSource :: IO UTCTime -> (References, KirokuStore) -> IO Source
newSource clock (refs, store) = Source refs store <$> Selection.newCache clock <*> newTVarIO Map.empty

handlers :: Maybe Source -> Bool -> (Scope -> [(RunReference, VerifiedRun)] -> IO [(RunReference, [CommandTarget])]) -> FleetRoutes AsServer
handlers source graphs targets =
  FleetRoutes
    { listRuns = \scope ->
        filtered
          ( \filters request -> liftIO case source of
              Just provider | granted scope ListRuns -> Selected <$> list provider scope filters request
              _ -> pure (Selected (denied Missing))
          )
          (\issue _ -> pure (BadFilter issue)),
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
          Right found -> do
            links <- Map.fromListWith (<>) <$> targets scope (Map.toList (Map.mapMaybe verified found))
            pure (Right (Map.mapWithKey (detail links scope) found))
    detail links scope ref row =
      let available = Map.findWithDefault [] ref links
          visible = maybe False (permits scope ReadGraph . ownerTarget) (verified row)
          disabled =
            [DisabledCommand name "unsupported" | name <- ["pause", "resume", "retry"]]
              <> [DisabledCommand name "unavailable" | name <- ["stop-root", "cancel-run", "cancel-worker", "resume-handoff"], name `notElem` map (.operation) available]
       in RunDetail (summary ref row) (graphs && visible) available disabled

denied :: Fault -> PageResult a
denied fault = PageFault fault (snd (problem fault))

list :: Source -> Scope -> Filters -> PageRequest -> IO (PageResult RunSummary)
list (Source refs store cache progress) scope filters request
  | request.pageSize <= 0 = pure invalid
  | otherwise = do
      selection <- case request.cursor of
        Nothing -> do
          build store progress scope filters >>= \case
            Left fault -> pure (Left fault)
            Right (coverage, rows) ->
              issueRows refs scope rows >>= \case
                Left fault -> pure (Left fault)
                Right keys -> do
                  page <- Selection.freeze cache scope (T.pack (show filters)) coverage keys request
                  pure (Right (Just (coverage, page)))
        Just _ -> Right <$> Selection.resume cache scope (T.pack (show filters)) request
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
build :: KirokuStore -> TVar (Map.Map (Scope, Filters) Progress) -> Scope -> Filters -> IO (Either Fault (Text, [F.Row]))
build store progress scope filters = do
  now <- getCurrentTime
  active <- Map.filter (\(Progress end _ _ _) -> end > now) <$> readTVarIO progress
  let Progress end scan windowed prior = Map.findWithDefault (Progress (addUTCTime 120 now) F.initial False []) (scope, filters) active
  let access = accessFor scope ListRuns
      narrowed = case filters.agent of
        Nothing -> access
        Just name | Nothing <- access.agent -> F.Access access.caller (either (const Nothing) Just (mkAgentName name)) access.visible
        Just _ -> access
  F.advance store narrowed Index.defaultRunIndexLimit scan >>= \case
    Left _ -> pure (Left Unavailable)
    Right (batch, next) -> do
      refreshed <- if null prior then pure (Right []) else F.lookupRows store narrowed (map (.runId) prior)
      case refreshed of
        Left _ -> pure (Left Unavailable)
        Right previous -> do
          let combined = Map.fromList [(row.runId, row) | row <- previous <> batch]
              rows = sortOn (\row -> (Down row.observedSince, row.runId)) (Map.elems combined)
              -- A fetch adds at most 20 rows per lane. Flush a complete window
              -- before another fetch could exceed 256. Never drop its tail.
              full = length rows > 216
              remaining = case next of
                Just cursor -> Just (Progress end cursor (windowed || full) (if full then [] else rows))
                _ -> Nothing
          atomically do
            modifyTVar' progress (Map.take 16 . Map.alter (const remaining) (scope, filters) . Map.filter (\(Progress expiry _ _ _) -> expiry > now))
          pure (Right (case next of Nothing | not windowed -> "admissions-and-own-receipts"; _ -> "partial", filter (matches filters) rows))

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
    (activityText row)
