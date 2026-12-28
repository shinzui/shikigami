-- | One fixed set of process-local counters for the isolated operations
-- listener. No key can originate in a credential, request or selection.
module Shikigami.Inspection.Operations.Stats (Stats, Metric (..), new, counted, refreshed, add, high, report) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Concurrent.STM
import Control.Exception (bracket_, finally)
import Control.Monad (forever)
import Data.Aeson ((.=))
import Data.Map.Strict qualified as Map
import GHC.Clock (getMonotonicTimeNSec)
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

-- Emit one final snapshot after the socket scope joins. Logging requires
-- no database connection, no operator grant and no new network listener.
report :: Log.Logger -> Stats -> IO a -> IO a
report logger (Stats ref) action =
  withAsync (forever (threadDelay 5000000 >> publish False)) (const action) `finally` publish True
  where
    publish final = do
      snapshot <- readTVarIO ref
      Log.logInfo logger "operations.metrics" ["final" .= final, "counters" .= Map.mapKeys show snapshot]
