-- | One bounded sampler per subject, grant, view and validated query. The
-- last detach joins the worker. A viewer joining mid-stream receives the
-- next fresh replacement, even when the preceding sample was identical.
module Shikigami.Inspection.Operations.Views (Views, newViews, prepare) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (SomeAsyncException, SomeException, fromException, throwIO, try)
import Control.Monad (forM_, guard, when)
import Data.Aeson (Object, Value (..), object, toJSON, (.=))
import Data.Aeson.KeyMap qualified as Keys
import Data.IORef
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import GHC.Clock (getMonotonicTimeNSec)
import Keiro.Ops.Http.Budget qualified as Budget
import Keiro.Ops.Http.Feed qualified as Feed
import Relay.Pagination (Direction (..), PageRequest (..))
import Shikigami.Inspection.Operations.Agents qualified as Agents
import Shikigami.Inspection.Operations.Approvals qualified as Approvals
import Shikigami.Inspection.Operations.Attention qualified as Attention
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Fleet qualified as Fleet
import Shikigami.Inspection.Operations.Reference (RunReference, parseReference)
import Shikigami.Inspection.Operations.Relations qualified as Relations
import Shikigami.Inspection.Operations.Resources qualified as Resources
import Shikigami.Inspection.Operations.Stats qualified as Stats
import Shikigami.Inspection.Settings
import Shikigami.Inspection.TaskGraph (AttachView)

type Key = (Scope, Text, Either RunReference Fleet.Filters)

data Viewer = Viewer !(IORef Integer) !(Maybe Value -> IO ())

data Worker = Worker !(TVar (Map.Map UUID.UUID Viewer)) !(Async ())

newtype Views = Views (MVar (Map.Map Key Worker))

newViews :: IO Views
newViews = Views <$> newMVar Map.empty

parseFilters :: Object -> Maybe Fleet.Filters
parseFilters fields = do
  guard (all (`elem` ["agent", "trigger", "objective", "lifecycle", "activity", "from", "until"]) (Keys.keys fields))
  parsed <- traverse (\case String value -> Just value; _ -> Nothing) fields
  let get name = Keys.lookup name parsed
  Fleet.filtered Just (const Nothing) (get "agent") (get "trigger") (get "objective") (get "lifecycle") (get "activity") (get "from") (get "until")

prepare :: Stats.Stats -> Views -> Maybe Fleet.Source -> Maybe Relations.Source -> Maybe Resources.Source -> Maybe Attention.Source -> Agents.Catalog -> InspectionSettings -> Feed.FeedHandle -> Scope -> IO Bool -> Text -> Object -> Maybe AttachView
prepare counters (Views groups) source relations resources attention catalog settings handle scope valid view fields = do
  provider <- source
  filters <- case view of
    "approvals" -> do
      guard (Approvals.enabled scope && Keys.null fields)
      Right <$> parseFilters fields
    "attention" -> do
      guard (Attention.enabled scope && Keys.null fields)
      Right <$> parseFilters fields
    "resources" -> do
      guard (Resources.enabled scope && Keys.null fields)
      Right <$> parseFilters fields
    "usage" -> do
      guard (Resources.enabled scope && Keys.size fields == 1)
      String key <- Keys.lookup "run" fields
      Left <$> parseReference key
    "relations" -> do
      guard (Relations.enabled scope && Keys.size fields == 1)
      String key <- Keys.lookup "run" fields
      Left <$> parseReference key
    _ -> do
      guard (granted scope ListRuns && (view == "fleet" || view == "overview" && granted scope ReadOverview))
      Right <$> parseFilters fields
  let key = (scope, view, filters)
      -- Never wait for a query to stop while holding the registry.
      -- Another disconnect can arrive concurrently with server shutdown.
      release identifier = do
        retire <- modifyMVarMasked groups \active -> case Map.lookup key active of
          Nothing -> pure (active, Nothing)
          Just (Worker listeners thread) -> do
            empty <- atomically do
              modifyTVar' listeners (Map.delete identifier)
              Map.null <$> readTVar listeners
            pure (if empty then (Map.delete key active, Just thread) else (active, Nothing))
        forM_ retire cancel
  pure \send -> do
    identifier <- UUID.nextRandom
    listener <- Viewer <$> newIORef 0 <*> pure send
    modifyMVarMasked_ groups \active -> case Map.lookup key active of
      Just (Worker listeners _) -> do
        atomically (modifyTVar' listeners (Map.insert identifier listener))
        pure active
      Nothing -> do
        listeners <- newTVarIO (Map.singleton identifier listener)
        stream <- UUID.toText <$> UUID.nextRandom
        worker <- asyncWithUnmask \unmask -> unmask (getMonotonicTimeNSec >>= loop listeners stream provider filters 0 Nothing)
        pure (Map.insert key (Worker listeners worker) active)
    pure (release identifier)
  where
    sample provider filters = do
      ok <- valid
      if not ok
        then pure Nothing
        else
          Feed.checkFeedSchema handle >>= \case
            Feed.FeedSchemaMatches
              | view == "approvals" ->
                  Approvals.list (Attention.approvals <$> attention) scope (PageRequest 20 Forward Nothing) >>= \case
                    PageOk (Observed at coverage page) -> pure (Just (String at, coverage, toJSON page))
                    _ -> pure Nothing
              | view == "attention" ->
                  Attention.list attention scope (PageRequest 20 Forward Nothing) >>= \case
                    PageOk (Observed at coverage page) -> pure (Just (String at, coverage, toJSON page))
                    _ -> pure Nothing
              | view == "usage" || view == "resources" ->
                  Resources.snapshot resources scope (either Just (const Nothing) filters) >>= \case
                    Ok totals -> pure (Just (toJSON totals.observedAt, totals.coverage, toJSON totals))
                    _ -> pure Nothing
              | Left key <- filters,
                Just reader <- relations ->
                  Relations.list reader scope key (PageRequest 20 Forward Nothing) >>= \case
                    PageOk (Observed at coverage page) -> pure (Just (String at, coverage, toJSON page))
                    _ -> pure Nothing
              | Right query <- filters,
                view == "overview" ->
                  Fleet.totals source catalog scope query >>= \case
                    Ok totals -> pure (Just (toJSON totals.observedAt, totals.coverage, toJSON totals))
                    _ -> pure Nothing
              | Right query <- filters ->
                  Fleet.list provider scope query (PageRequest 20 Forward Nothing) >>= \case
                    PageOk (Observed at coverage page) -> pure (Just (String at, coverage, toJSON page))
                    _ -> pure Nothing
            _ -> pure Nothing

    loop listeners stream provider filters serial previous lastGood = do
      outcome <- Stats.refreshed counters $ try @SomeException (Budget.withInspectionBudget (Feed.handleBudget handle) (inspectionLimitInt settings.readDeadlineSeconds) (sample provider filters))
      viewers <- readTVarIO listeners
      now <- getMonotonicTimeNSec
      (next, latest, good) <- case outcome of
        Left exception | Just (_ :: SomeAsyncException) <- fromException exception -> throwIO exception
        Right (Right (Just (stamp, coverage, body))) -> do
          let stable = case body of Object fields' -> Object (Keys.delete "observedAt" fields'); other -> other
          bounded <- Budget.encodeBounded (inspectionLimitInt settings.maxFrameBytes) (toJSON (coverage, stable))
          let current = if bounded /= Nothing && previous == bounded then serial else serial + 1
              frame = object ["version" .= Number 1, "type" .= String "replacement", "view" .= view, "stream" .= stream, "sequence" .= current, "observedAt" .= stamp, "coverage" .= coverage, "body" .= body]
          forM_ viewers \(Viewer sent deliver) -> do
            lastSent <- readIORef sent
            when (lastSent /= current) (deliver (Just frame) >> writeIORef sent current)
          pure (current, bounded, now)
        _ -> do
          forM_ viewers \(Viewer _ deliver) -> deliver Nothing
          atomically $ Stats.high counters Stats.MaxStaleMicros (toInteger (now - lastGood) `div` 1000)
          pure (serial, Nothing, lastGood)
      threadDelay (1000 * inspectionLimitInt settings.refreshMillis)
      loop listeners stream provider filters next latest good
