-- | Approvals are selected from owner bindings, never from notifications.
-- Rebuild the authorized set before cutting any page, including backwards.
module Shikigami.Inspection.Operations.Approvals (Source, newSource, enabled, list, batch, detail, visible) where

import Control.Monad (forM)
import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time
import Hasql.Pool qualified as Pool
import Hasql.Transaction.Sessions qualified as Tx
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination (PageRequest (..))
import Shikigami.Agent.Name (agentNameText)
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.Approval.Review qualified as R
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.ReviewControl qualified as Control
import Shikigami.Inspection.Operations.Selection qualified as Selection
import Shikigami.Inspection.Operations.Supervision qualified as S

data Source = Source !Bool !References !KirokuStore !(Selection.Cache ApprovalItem)

newSource :: Bool -> IO UTCTime -> (References, KirokuStore) -> IO Source
newSource control clock (refs, store) = Source control refs store <$> Selection.newCache clock

enabled :: Scope -> Bool
enabled scope = granted scope ReadReview && granted scope ReadRun

visible :: Maybe Source -> Scope -> Maybe [ReviewReference] -> IO (Either Fault [ApprovalItem])
visible (Just (Source control refs store _)) scope wanted
  | enabled scope = do
      let keys = map (\(ReviewReference key) -> key) <$> wanted
      Pool.use store.pool (Tx.transaction Tx.ReadCommitted Tx.Read (R.candidates keys)) >>= \case
        Right (Just rows) -> do
          result <- load rows
          now <- getCurrentTime
          pure (sortOn (\row -> (row.deadline, row.id)) . filter (\row -> row.deadline > now) <$> result)
        _ -> pure (Left Unavailable)
  where
    load [] = pure (Right [])
    load candidates = do
      let (chunk, rest) = splitAt 100 candidates
          access = accessFor scope ReadReview
      F.lookupRows store access (map snd chunk) >>= \case
        Left _ -> pure (Left Unavailable)
        Right rows -> do
          let entitled = [(row, run) | row <- rows, Just run <- [verified row], permits scope ReadRun (ownerTarget run)]
          samples <- forM entitled \(row, run) -> do
            current <- R.current store row.runId getCurrentTime
            pure $ case current of
              Left _ -> Left Unavailable
              Right (Just wait) | (wait.reference, row.runId) `elem` chunk -> Right [(row, run, wait)]
              _ -> Right []
          case concat <$> sequence samples of
            Left err -> pure (Left err)
            Right selected ->
              issueRows refs scope [row | (row, _, _) <- selected] >>= \case
                Left err -> pure (Left err)
                Right handles -> do
                  latest <- resolveRows refs store scope ReadReview handles
                  case latest of
                    Right owners | all (same owners) (zip handles selected) -> do
                      more <- load rest
                      grantedNow <-
                        if control && Control.enabled scope
                          then
                            Pool.use store.pool (Tx.transaction Tx.ReadCommitted Tx.Read (S.grantedTx scope "reviews.decide" ""))
                          else pure (Right False)
                      pure ((zipWith (render (either (const False) id grantedNow)) handles selected <>) <$> more)
                    _ -> pure (Left Unavailable)
    same owners (ref, (_, run, _)) = (Map.lookup ref owners >>= verified) == Just run
    render authorized ref (row, _, wait) =
      let (operation, target, consequence) = case wait.subject of
            R.Output label -> ("deliver-output", Text.take 128 label, "Permit delivery of this output after the agent rechecks authority.")
            R.Permission tool _ -> ("run-tool", Text.take 128 tool, "Permit this tool request subject to fresh execution authorization.")
            R.Other -> ("unknown", "unavailable", "Insufficient context.")
       in ApprovalItem (ReviewReference wait.reference) ref (agentNameText row.agent) operation target consequence wait.deadline (authorized && Control.actionable wait.subject)
visible _ _ _ = pure (Left Missing)

list :: Maybe Source -> Scope -> PageRequest -> IO (PageResult ApprovalItem)
list source scope request =
  visible source scope Nothing >>= \case
    Right rows | Just (Source _ _ _ cache) <- source -> do
      now <- getCurrentTime
      page <- case request.cursor of
        Nothing -> Just <$> Selection.freeze cache scope "approvals" "complete" rows request
        Just _ -> Selection.resumeCurrent cache scope "approvals" "complete" rows request
      pure (maybe (BadPage (Selection.pageError request)) (PageOk . Observed (Text.pack (formatTime defaultTimeLocale "%FT%T%QZ" now)) "complete") page)
    Left err -> pure (PageFault err (snd (problem err)))
    _ -> pure (PageFault Missing (snd (problem Missing)))

detail :: Maybe Source -> ReviewReference -> Scope -> IO (Result ApprovalItem)
detail source key scope =
  visible source scope (Just [key]) >>= \case
    Left err -> pure (refuse err)
    Right [row] -> pure (Ok row)
    _ -> pure (refuse Missing)

batch :: Maybe Source -> Scope -> ReviewIds -> IO (Result ApprovalBatch)
batch source scope (ReviewIds keys) = do
  let wanted = Set.fromList keys
      response rows = Ok (ApprovalBatch rows (Set.toList (wanted `Set.difference` Set.fromList (map (.id) rows))))
  visible source scope (Just (Set.toList wanted)) >>= \case
    Left Missing -> pure (response [])
    Left err -> pure (refuse err)
    Right rows -> pure (response rows)
