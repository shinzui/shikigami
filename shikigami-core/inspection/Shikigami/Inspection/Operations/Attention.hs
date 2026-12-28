-- | Advisory reads only. Every refresh (including continuation) rebuilds the
-- authorized inventory. No review state, action or resolution is inferred.
module Shikigami.Inspection.Operations.Attention (Source, newSource, approvals, enabled, list) where

import Control.Exception (SomeAsyncException, SomeException, fromException, throwIO, try)
import Control.Monad (forM)
import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V5 qualified as UUID
import Hasql.Pool qualified as Pool
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Tx
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination (PageRequest (..))
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Relations qualified as R
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as E
import Shikigami.Execution.ResourcesStore qualified as Store
import Shikigami.Execution.Transcript qualified as TScript
import Shikigami.Flow.Pack qualified as Pack
import Shikigami.Inspection.Operations.Approvals qualified as Approvals
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Commands qualified as Commands
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Resources qualified as Resources
import Shikigami.Inspection.Operations.Selection qualified as Selection
import Shikigami.Prelude (nameBytes)
import Shikigami.StateRevision (revisionNumber)
import Shikigami.WorkerSession.Types qualified as Worker
import System.Timeout (timeout)

data Source = Source !References !KirokuStore !(Selection.Cache AttentionItem) ![Pack.ObservationProvider] ![Pack.WatchdogReader] !Approvals.Source

approvals :: Source -> Approvals.Source
approvals (Source _ _ _ _ _ reader) = reader

newSource :: Bool -> IO UTCTime -> [Pack.ObservationProvider] -> [Pack.WatchdogReader] -> (References, KirokuStore) -> IO Source
newSource control clock observers watchdogs (refs, store) = do
  cache <- Selection.newCache clock
  Source refs store cache observers watchdogs <$> Approvals.newSource control clock (refs, store)

enabled :: Scope -> Bool
enabled scope = granted scope ReadAttention && granted scope ReadRun

episodeId :: [Text] -> Text
episodeId keys = "episode_" <> UUID.toText (UUID.generateNamed UUID.namespaceURL (nameBytes (T.pack (show ("shikigami.attention.v1" : keys)))))

entry :: Text -> Text -> Text -> Text -> Maybe UTCTime -> Maybe UTCTime -> AttentionItem
entry key source severity reason at deadline = AttentionItem (episodeId [source, key]) source severity reason at deadline "complete" Nothing [] Nothing Nothing

notice :: Text -> Text -> AttentionItem
notice source state = (entry "coverage" source "info" state Nothing Nothing) {coverage = state}

-- Only synchronous provider failures become stale. Cancellation must still
-- tear down the sampler and release its pool lease.
bounded :: IO a -> IO (Maybe a)
bounded sample =
  try @SomeException (timeout 250000 sample) >>= \case
    Left exception | Just (_ :: SomeAsyncException) <- fromException exception -> throwIO exception
    Left _ -> pure Nothing
    Right result -> pure result

list :: Maybe Source -> Scope -> PageRequest -> IO (PageResult AttentionItem)
list (Just (Source refs store cache observers watchdogs inbox)) scope request
  | enabled scope,
    Right limit <- Index.mkRunIndexLimit 20 = do
      now <- getCurrentTime
      let access = accessFor scope ReadAttention
      F.advance store access limit F.initial >>= \case
        Left _ -> pure (fault Unavailable)
        Right (rows, next) -> do
          let selected = [(row, run) | row <- rows, Just run <- [verified row], permits scope ReadRun (ownerTarget run)]
          issueRows refs scope (map fst selected) >>= \case
            Left err -> pure (fault err)
            Right keys -> do
              let runs = zip keys (map snd selected)
              core <- Pool.use store.pool (Tx.transaction Tx.RepeatableRead Tx.Read (traverse (native now scope) runs))
              providers <- sampleProviders scope observers runs
              reviews <-
                if Approvals.enabled scope
                  then
                    Approvals.visible (Just inbox) scope Nothing >>= \case
                      Left _ -> pure [notice "approval" "unavailable"]
                      Right waits -> pure [(entry (UUID.toText ref) "approval" "warning" "pending" Nothing (Just wait.deadline)) {run = Just wait.run, episode = "review_" <> UUID.toText ref} | wait <- waits, ReviewReference ref <- [wait.id]]
                  else pure []
              receipts <- outcomes store scope
              advisory <- watchdog now store scope watchdogs
              latest <- resolveRows refs store scope ReadAttention keys
              case (core, latest) of
                (Right batches, Right current) | all (\(ref, run) -> (Map.lookup ref current >>= verified) == Just run) runs -> do
                  let items = reviews <> concatMap snd batches <> providers <> advisory <> receipts
                      ranked = sortOn priority (Map.elems (Map.fromList [(row.episode, row) | row <- items]))
                      complete = not (isJust next) && length rows == length selected && all fst batches && all ((== "complete") . (.coverage)) items && scope.restrictions == Target Nothing Nothing Nothing Nothing
                      coverage = if complete then "complete" else "partial"
                      stamp = T.pack (formatTime defaultTimeLocale "%FT%T%QZ" now)
                  page <- case request.cursor of
                    Nothing -> Just <$> Selection.freeze cache scope "attention" coverage ranked request
                    Just _ -> Selection.resumeCurrent cache scope "attention" coverage ranked request
                  pure (maybe (BadPage (Selection.pageError request)) (PageOk . Observed stamp coverage) page)
                _ -> pure (fault Unavailable)
  where
    priority row = (case row.severity of "critical" -> 0 :: Int; "warning" -> 1; _ -> 2, row.episode)
list _ _ _ = pure (fault Missing)

fault :: Fault -> PageResult a
fault err = PageFault err (snd (problem err))

issue :: (RunReference, VerifiedRun) -> Text -> Text -> Text -> Text -> Maybe UTCTime -> Maybe UTCTime -> AttentionItem
issue (ref, run) key source severity reason at deadline =
  let version = T.pack (show ((ownerProof run).createdAt, ownerGeneration run))
      identity = episodeId [unWorkflowId (ownerId run), version, key]
   in (entry identity source severity reason at deadline) {run = Just ref}

native :: UTCTime -> Scope -> (RunReference, VerifiedRun) -> Tx.Transaction (Bool, [AttentionItem])
native now scope pair@(_, run) = do
  let wid = ownerId run
      proof = ownerProof run
      permitted operation = permits scope operation (ownerTarget run)
      identifier = TScript.executionIdFor (assignmentIdFor (unWorkflowId wid))
      record = issue pair
  funds <- case (proof.rootId, ownerAdmission run) of
    (Just rid, Just first) | ReadRoot `elem` Resources.operations scope -> do
      Store.observeOriginTx wid proof.identity first.agent rid >>= \case
        Right balance -> do
          let view = Resources.render now balance Nothing
          pure [record (dimension.dimension <> T.pack (show view.revision)) "budget" "critical" "exhausted" Nothing (Just view.cutoff) | dimension <- view.dimensions, dimension.limit == "limited", dimension.exhausted]
        _ -> pure []
    _ -> pure []
  (workQuality, work) <- R.readWork wid proof
  let blocked = [record "blocked" "assignment" "warning" "blocked" Nothing Nothing | Just (R.Work _ (Just (phase, _))) <- [work], phase `elem` [Worker.Unresolved, Worker.Failed]]
      base = funds <> blocked
      covered = workQuality == R.Complete
  if not (permitted ReadEvidence)
    then pure (False, base)
    else do
      E.observeExecutionsFor (identifier :| []) >>= \case
        Right [] -> pure (covered, base)
        Right [(key, Right current)]
          | key == identifier,
            current.executionId == key,
            current.runId == wid -> do
              validation <- E.retainedValidation identifier
              let lastAt = Just current.updatedAt
                  position = T.pack (show (revisionNumber current.cursor))
                  unresolved = [record position "execution" "critical" "unresolved" lastAt Nothing | current.phase == TScript.Unresolved || current.uncertainOperations > 0]
                  checks = [record position "verification" "warning" "unmet" lastAt Nothing | validation == Right (Just False)]
                  waits = [record position "wait" "warning" (if permission.expiresAt <= now then "expired" else "expiring") lastAt (Just permission.expiresAt) | permitted ReadReview, Just permission <- [current.activePermission], permission.resolution == Nothing, permission.expiresAt <= addUTCTime 300 now]
              pure (covered && current.operationsComplete && current.activityComplete && either (const False) (const True) validation, base <> unresolved <> checks <> waits)
        _ -> pure (False, base)

outcomes :: KirokuStore -> Scope -> IO [AttentionItem]
outcomes store scope
  | ReadReceipt `elem` Commands.enabled scope && permits scope ReadAttention (Target Nothing Nothing Nothing Nothing) =
      Commands.recent store scope >>= \case
        Left _ -> pure [notice "command" "unavailable"]
        Right rows ->
          pure ([entry (UUID.toText ident) "command" (if item.outcome == "final" then "info" else "warning") (item.kind <> "-" <> item.outcome) (Just item.recordedAt) Nothing | item <- take 20 rows, CommandReference ident <- [item.id]] <> [notice "command" "partial" | length rows > 20])
  | otherwise = pure []

sampleProviders :: Scope -> [Pack.ObservationProvider] -> [(RunReference, VerifiedRun)] -> IO [AttentionItem]
sampleProviders _ [] _ = pure [notice "providers" "unavailable"]
sampleProviders scope providers runs = do
  results <- forM (zip [1 :: Int ..] (take 4 providers)) \(index, provider) -> do
    let status = notice ("provider-" <> T.pack (show index)) "stale"
    sample <-
      bounded
        ( forM runs \pair@(_, run) -> do
            let visible kind wid =
                  wid == ownerId run && permits scope ReadAttention (ownerTarget run) && case kind of
                    Pack.PendingReview -> permits scope ReadReview (ownerTarget run)
                    Pack.CommandOutcome -> permits scope ReadReceipt (ownerTarget run)
                    Pack.MachineWait -> permits scope ReadEvidence (ownerTarget run)
                    Pack.WatchdogFinding -> permits scope ReadAttention (Target Nothing Nothing Nothing Nothing)
                project row =
                  let (source, reason) = case row.kind of
                        Pack.PendingReview -> ("review", "pending")
                        Pack.CommandOutcome -> ("command", "outcome")
                        Pack.MachineWait -> ("site", "unavailable")
                        Pack.WatchdogFinding -> ("watchdog", "finding")
                   in issue pair (T.pack (show row.observedAt)) source "warning" reason (Just row.observedAt) Nothing
            Pack.observeAuthorized [provider] visible (ownerId run) >>= \case
              [Pack.Observed rows] | length (take 33 rows) <= 32 -> pure (Just (map project rows))
              _ -> pure Nothing
        )
    pure case sample >>= sequence of
      Just batches -> concat batches
      Nothing -> [status]
  pure (concat results <> [notice "providers" "partial" | length (take 5 providers) > 4])

watchdog :: UTCTime -> KirokuStore -> Scope -> [Pack.WatchdogReader] -> IO [AttentionItem]
watchdog now store scope readers
  | not (permits scope ReadAttention (Target Nothing Nothing Nothing Nothing)) = pure []
  | [reader] <- readers = do
      bounded (Pool.use store.pool (Tx.transaction Tx.RepeatableRead Tx.Read (reader now))) >>= \case
        Just (Right (Just report)) -> do
          let status = if isJust report.overdueSince then "overdue" else if report.complete then "current" else "incomplete"
              header = (entry "coverage" "watchdog" (if status == "current" then "info" else "warning") status report.lastCompleted report.overdueSince) {latestAttempt = report.latestAttempt, lastCompleted = report.lastCompleted, coverage = if report.complete then "complete" else "partial"}
          pure (header : [entry key "watchdog" "warning" reason (Just at) Nothing | (key, reason, at) <- take 100 report.findings, reason `elem` ["stuck", "unresolved", "stuck-coordinator", "drift"]])
        _ -> pure [notice "watchdog" "stale"]
  | otherwise = pure [notice "watchdog" "unavailable"]
