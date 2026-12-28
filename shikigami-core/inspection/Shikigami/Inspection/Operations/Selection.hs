-- | Bounded, immutable membership. The only key sent to a caller is a
-- fresh random handle. It has no reuse across selections or processes.
module Shikigami.Inspection.Operations.Selection (Cache, newCache, freeze, resume, resumeCurrent, resumeRetained, pageError, interval) where

import Control.Concurrent.STM
import Data.List (isSubsequenceOf)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Relay.Pagination
import Relay.Pagination.Hasql qualified as SQL
import Relay.Pagination.Servant (RelayPageError (..))
import Shikigami.Inspection.Operations.Authority (Scope (..))

interval :: Maybe Text -> Maybe Text -> Maybe (Maybe UTCTime, Maybe UTCTime)
interval start end = do
  let stamp = parseTimeM True defaultTimeLocale "%FT%T%QZ" . T.unpack
  lower <- traverse stamp start
  upper <- traverse stamp end
  case (lower, upper) of
    (Just lo, Just hi) | lo >= hi -> Nothing
    _ -> Just (lower, upper)

data Entry a = Entry !UUID.UUID !a

-- Input order is frozen by the owner. The ordinal tree is strictly private.
-- Use Relay's connection semantics with opaque per-row cursor values.
data Frozen a = Frozen !Scope !Text !UTCTime !Text !(Map.Map Cursor Int) !(Map.Map Int (Entry a))

data Cache a = Cache !(IO UTCTime) !(TVar [Frozen a])

newCache :: IO UTCTime -> IO (Cache a)
newCache clock = Cache clock <$> newTVarIO []

handles :: SQL.SortSpec (Entry a)
handles = SQL.SortSpec (SQL.KeyColumn "handle" SQL.Asc (\(Entry key _) -> key) SQL.uuidKey :| [])

freeze :: (Eq a) => Cache a -> Scope -> Text -> Text -> [a] -> PageRequest -> IO (Connection a)
freeze (Cache clock cache) scope filters coverage rows request = do
  now <- clock
  entries <- traverse (\row -> flip Entry row <$> UUID.nextRandom) rows
  let table = Map.fromAscList (zip [0 ..] entries)
      keys = Map.fromList [(SQL.mintCursor handles entry, rank) | (rank, entry) <- Map.toList table]
      frozen = Frozen scope filters (min scope.expires (addUTCTime 120 now)) coverage keys table
  chosen <- atomically do
    active <- filter (\(Frozen _ _ end _ _ _) -> end > now) <$> readTVar cache
    -- An equivalent fresh read must repeat every edge cursor. Reuse only
    -- the ordering and handles, never the old payload or its authority.
    case [ old
         | Frozen owner query _ label _ old <- active,
           scope == owner,
           filters == query,
           label == coverage,
           [row | Entry _ row <- Map.elems old] == rows
         ] of
      old : _ -> pure old
      [] -> writeTVar cache (take 32 (frozen : active)) >> pure table
  pure (window request chosen)

resume :: Cache a -> Scope -> Text -> PageRequest -> IO (Maybe (Text, Connection a))
resume = resumeIf (\_ _ -> True)

-- Revalidate every member of a small, fully reconstructed selection.
resumeCurrent :: (Eq a) => Cache a -> Scope -> Text -> Text -> [a] -> PageRequest -> IO (Maybe (Connection a))
resumeCurrent cache scope filters coverage rows request =
  fmap snd <$> resumeIf (\label entries -> coverage == label && rows == entries) cache scope filters request

-- New source rows may arrive before or between previously frozen rows.
-- Reject deletion or mutation, preserve the original window on append.
resumeRetained :: (Eq a) => Cache a -> Scope -> Text -> [a] -> PageRequest -> IO (Maybe (Connection a))
resumeRetained cache scope filters rows request =
  fmap snd <$> resumeIf (\_ entries -> entries `isSubsequenceOf` rows) cache scope filters request

resumeIf :: (Text -> [a] -> Bool) -> Cache a -> Scope -> Text -> PageRequest -> IO (Maybe (Text, Connection a))
resumeIf matches (Cache clock cache) scope filters request = do
  now <- clock
  selections <- readTVarIO cache
  pure case [ (coverage, table, rank)
            | Frozen owner query end coverage keys table <- selections,
              scope == owner,
              query == filters,
              end > now,
              Just key <- [request.cursor],
              Just rank <- [Map.lookup key keys],
              matches coverage [row | Entry _ row <- Map.elems table]
            ] of
    [(coverage, table, rank)] ->
      let (older, newer) = Map.split rank table
       in Just (coverage, window request (if request.direction == Forward then newer else older))
    _ -> Nothing

window :: PageRequest -> Map.Map Int (Entry a) -> Connection a
window request table =
  let ordered = if request.direction == Forward then Map.toAscList table else Map.toDescList table
   in fmap (\(Entry _ row) -> row) (SQL.mkConnection handles request (map snd (take (request.pageSize + 1) ordered)))

pageError :: PageRequest -> RelayPageError
pageError request =
  let forward = request.direction == Forward
   in if request.pageSize <= 0
        then RelayPageError "invalid_page_size" "Use a positive page size." False (Just (if forward then "first" else "last"))
        else RelayPageError "invalid_cursor" "Refresh the selection." False (Just (if forward then "after" else "before"))
