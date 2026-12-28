{-# LANGUAGE MultilineStrings #-}

-- | One fixed set of process-local counters for the isolated operations
-- listener. No key can originate in a credential, request or selection.
module Shikigami.Inspection.Operations.Stats (Stats, Metric (..), new, counted, refreshed, add, high, probe, report) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Concurrent.STM
import Control.Exception (bracket_, finally)
import Control.Monad (forever)
import Data.Aeson ((.=))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import GHC.Clock (getMonotonicTimeNSec)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Hasql.Statement (preparable)
import Keiro.Ops.Http.Budget qualified as Budget
import Keiro.Ops.Http.Feed qualified as Feed
import Kiroku.Store.Connection (KirokuStore (..))
import Shikigami.Log qualified as Log

data Metric
  = Connections
  | Views
  | Reads
  | Commands
  | Queued
  | QueuedBytes
  | PeakQueue
  | PeakBytes
  | Refreshes
  | RefreshMicros
  | MaxRefreshMicros
  | Stale
  | MaxStaleMicros
  | Dropped
  | Resyncs
  | Denied
  | Overload
  | AuditUnavailable
  | ReceiptProbeFailures
  | UnresolvedSeconds
  | CommandUnavailable
  deriving stock (Eq, Ord, Show, Enum, Bounded)

newtype Stats = Stats (TVar (Map.Map Metric Integer))

new :: IO Stats
new = Stats <$> newTVarIO (Map.fromList [(key, 0) | key <- [minBound .. maxBound]])

add :: Stats -> Metric -> Integer -> STM ()
add (Stats ref) key delta = modifyTVar' ref (Map.adjust (+ delta) key)

high :: Stats -> Metric -> Integer -> STM ()
high (Stats ref) key value = modifyTVar' ref (Map.adjust (max value) key)

counted :: Stats -> Metric -> IO a -> IO a
counted stats key = bracket_ (atomically (add stats key 1)) (atomically (add stats key (-1)))

refreshed :: Stats -> IO a -> IO a
refreshed stats action = counted stats Reads do
  start <- getMonotonicTimeNSec
  action `finally` do
    end <- getMonotonicTimeNSec
    let micros = toInteger (end - start) `div` 1000
    atomically do
      add stats Refreshes 1
      add stats RefreshMicros micros
      high stats MaxRefreshMicros micros

-- Only an indexed, deployment-local oldest timestamp. Never scan
-- receipt payloads. Keep the last value and count missing observations.
probe :: Stats -> KirokuStore -> Feed.FeedHandle -> Int -> Text -> IO ()
probe stats@(Stats ref) store handle deadline deployment = do
  result <-
    Budget.withInspectionBudget (Feed.handleBudget handle) deadline $
      counted stats Reads $
        Pool.use store.pool (Session.statement deployment oldest)
  atomically $ case result of
    Right (Right seconds) -> modifyTVar' ref (Map.insert UnresolvedSeconds (toInteger seconds))
    _ -> add stats ReceiptProbeFailures 1
  where
    oldest =
      preparable
        """
        SELECT COALESCE((
          SELECT greatest(0, floor(extract(epoch FROM now() - recorded_at)))::bigint
            FROM shikigami.operator_receipts
           WHERE deployment=$1 AND outcome='unresolved'
           ORDER BY recorded_at, operation_ref LIMIT 1
        ), 0)
        """
        (E.param (E.nonNullable E.text))
        (D.singleRow (D.column (D.nonNullable D.int8)))

-- Emit one final snapshot after the socket scope joins. Logging requires
-- no database connection, no operator grant and no new network listener.
report :: Log.Logger -> Stats -> IO () -> IO a -> IO a
report logger (Stats ref) sample action =
  withAsync (forever (threadDelay 5000000 >> sample >> publish False)) (const action) `finally` publish True
  where
    publish final = do
      snapshot <- readTVarIO ref
      Log.logInfo logger "operations.metrics" ["final" .= final, "counters" .= Map.mapKeys show snapshot]
