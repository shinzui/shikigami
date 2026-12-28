-- | Revalidate the resource and source rows on each continuation. Cursors
-- never outlive owner access or resurrect evidence removed by retention.
module Shikigami.Inspection.Operations.Timeline (Source, newSource, enabled, list) where

import Data.Text qualified as T
import Data.Time
import Hasql.Pool qualified as Pool
import Hasql.Transaction.Sessions qualified as Tx
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination (PageRequest (..))
import Shikigami.AgentRun.Timeline qualified as History
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Selection qualified as Selection

data Source = Source !References !KirokuStore !(Selection.Cache ActivityEvent)

newSource :: IO UTCTime -> (References, KirokuStore) -> IO Source
newSource clock (refs, store) = Source refs store <$> Selection.newCache clock

enabled :: Scope -> Bool
enabled scope = granted scope ReadRun && granted scope ReadEvidence

list :: Maybe Source -> HistoryView -> RunReference -> Scope -> PageRequest -> IO (PageResult ActivityEvent)
list Nothing _ _ _ _ = pure (fault Missing)
list (Just (Source refs store cache)) view ref scope request
  | not (enabled scope) = pure (fault Missing)
  | otherwise =
      resolve >>= \case
        Right root | Just admission <- ownerAdmission root -> do
          let query = case view of
                Timeline -> History.history (permits scope ReadReview (ownerTarget root)) (ownerProof root)
                Evidence -> History.evidence
          result <- Pool.use store.pool (Tx.transaction Tx.RepeatableRead Tx.Read (query (ownerId root) admission))
          latest <- resolve
          case (result, latest) of
            (Right snapshot, Right current) | current == root -> do
              let key = (case view of Timeline -> "history/"; Evidence -> "evidence/") <> referenceText ref
                  rows = map render snapshot.events
                  coverage = if snapshot.complete then "complete" else "partial"
              page <- case request.cursor of
                Nothing -> Just <$> Selection.freeze cache scope key coverage rows request
                Just _ -> Selection.resumeRetained cache scope key rows request
              stamp <- T.pack . formatTime defaultTimeLocale "%FT%T%QZ" <$> getCurrentTime
              pure (maybe (BadPage (Selection.pageError request)) (PageOk . Observed stamp coverage) page)
            (_, Left Missing) -> pure (fault Missing)
            _ -> pure (fault Unavailable)
        Left err -> pure (fault err)
        _ -> pure (fault Missing)
  where
    resolve = resolveRun refs store scope ReadEvidence ref
    render event = ActivityEvent event.eventId event.source event.kind event.at event.state (event.at == Nothing || event.state `elem` ["unknown", "uncertain", "unavailable"])

fault :: Fault -> PageResult a
fault reason = PageFault reason (snd (problem reason))
