-- | Each assignment is selected under current operator permissions. The
-- usage owner never expands this set. Recheck membership after the snapshot.
module Shikigami.Inspection.Operations.Resources (Source, newSource, enabled, operations, snapshot, balances, groups, render) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, mapMaybe)
import Data.Text qualified as T
import Data.Time
import Hasql.Pool qualified as Pool
import Hasql.Transaction.Sessions qualified as Tx
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination (PageRequest (..))
import Shikigami.AgentRun.Fleet qualified as F
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.Execution.Capacity qualified as Capacity
import Shikigami.Execution.Counter (attemptNumber)
import Shikigami.Execution.Quantity (amountUnits)
import Shikigami.Execution.Resources qualified as R
import Shikigami.Execution.ResourcesStore qualified as Store
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Selection qualified as Selection
import Shikigami.StateRevision (revisionNumber)

data Source = Source !References !KirokuStore !(Selection.Cache UsageGroup)

newSource :: IO UTCTime -> (References, KirokuStore) -> IO Source
newSource clock (refs, store) = Source refs store <$> Selection.newCache clock

enabled :: Scope -> Bool
enabled scope = granted scope ReadRun && granted scope ReadUsage

deploymentWide :: Scope -> Operation -> Bool
deploymentWide scope op = permits scope op (Target Nothing Nothing Nothing Nothing)

operations :: Scope -> [Operation]
operations scope
  | enabled scope = ReadUsage : [op | op <- [ReadRoot, ReadCapacity], deploymentWide scope op]
  | otherwise = []

select :: Source -> Scope -> Maybe RunReference -> IO (Either Fault (Bool, [VerifiedRun]))
select (Source refs store _) scope target
  | not (enabled scope) = pure (Left Missing)
  | Just ref <- target = do
      selected <- resolveRun refs store scope ReadUsage ref
      pure do
        run <- selected
        if permits scope ReadRun (ownerTarget run) then Right (True, [run]) else Left Missing
  | Right limit <- Index.mkRunIndexLimit 20 = do
      result <- F.advance store (accessFor scope ReadUsage) limit F.initial
      pure case result of
        Left _ -> Left Unavailable
        Right (rows, next) ->
          let selected = filter (permits scope ReadRun . ownerTarget) (mapMaybe verified rows)
           in Right (not (isJust next) && length selected == length rows && scope.restrictions == Target Nothing Nothing Nothing Nothing, selected)
  | otherwise = pure (Left Internal)

snapshot :: Maybe Source -> Scope -> Maybe RunReference -> IO (Result UsageSnapshot)
snapshot source scope target =
  observe source scope target >>= \case
    Left err -> pure (refuse err)
    Right (view, _) -> pure (Ok view)

observe :: Maybe Source -> Scope -> Maybe RunReference -> IO (Either Fault (UsageSnapshot, [UsageGroup]))
observe Nothing _ _ = pure (Left Missing)
observe (Just source@(Source _ store _)) scope target =
  select source scope target >>= \case
    Left err -> pure (Left err)
    Right selection@(complete, runs) -> do
      let grants = [Usage.OperationsGrant (ownerId run) admission | run <- runs, Just admission <- [ownerAdmission run]]
      result <-
        Pool.use
          store.pool
          ( Tx.transaction Tx.RepeatableRead Tx.Read do
              summary <- Usage.readOperationsTx grants
              capacity <- if target == Nothing && deploymentWide scope ReadCapacity then fmap Just <$> Capacity.observeCapacityTx else pure (Right Nothing)
              link <- case (target, runs) of
                (Just ref, [run])
                  | deploymentWide scope ReadRoot,
                    Just rid <- (ownerProof run).rootId,
                    Just first <- ownerAdmission run -> do
                      Store.observeOriginTx (ownerId run) (ownerProof run).identity first.agent rid >>= \case
                        Right _ -> pure (Just (RootReference ref))
                        _ -> pure Nothing
                _ -> pure Nothing
              pure (summary, capacity, link)
          )
      current <- select source scope target
      now <- getCurrentTime
      pure case (result, current) of
        (_, Left err) -> Left err
        (Right (Right report, Right capacity, root), Right latest)
          | latest == selection,
            length grants == length runs ->
              let coverage = if complete && report.totals.inventoryComplete then "complete" else "partial"
                  project (c :: Capacity.CapacitySnapshot) = ExecutionCapacity (Capacity.capacityLimit c.maximum) c.active c.waiting (revisionNumber c.revision)
                  scoped totals = if complete then totals else totals {Usage.inventoryComplete = False, Usage.sent = if totals.sent == Just 0 then Nothing else totals.sent}
                  view = UsageSnapshot now coverage (length grants) (scoped report.totals) report.retries root (project <$> capacity)
               in Right (view, [UsageGroup provider model (scoped totals) | ((provider, model), totals) <- report.groups])
        _ -> Left Unavailable

groups :: Maybe Source -> Scope -> Maybe RunReference -> PageRequest -> IO (PageResult UsageGroup)
groups Nothing _ _ _ = pure (PageFault Missing (snd (problem Missing)))
groups source@(Just (Source _ _ cache)) scope target request =
  observe source scope target >>= \case
    Left err -> pure (PageFault err (snd (problem err)))
    Right (view, rows) -> do
      let key = "groups/" <> maybe "fleet" referenceText target
          stamp = T.pack (formatTime defaultTimeLocale "%FT%T%QZ" view.observedAt)
      page <- case request.cursor of
        Nothing -> Just <$> Selection.freeze cache scope key view.coverage rows request
        Just _ -> Selection.resumeCurrent cache scope key view.coverage rows request
      pure (maybe (BadPage (Selection.pageError request)) (PageOk . Observed stamp view.coverage) page)

balances :: Maybe Source -> Scope -> RootReference -> IO (Result RootBalance)
balances (Just provider@(Source _ store _)) scope (RootReference ref)
  | deploymentWide scope ReadRoot =
      select provider scope (Just ref) >>= \case
        Right (_, [run])
          | Just rid <- (ownerProof run).rootId,
            Just first <- ownerAdmission run -> do
              result <-
                Pool.use
                  store.pool
                  ( Tx.transaction Tx.RepeatableRead Tx.Read do
                      metadata <- Store.observeRoots (rid :| [])
                      root <- Store.observeOriginTx (ownerId run) (ownerProof run).identity first.agent rid
                      case (metadata, root) of
                        (Right [(_, Right observed)], Right balance) | observed.revision == balance.revision -> do
                          holds <- Store.observeUnknownTx rid balance
                          pure ((balance,) <$> holds)
                        (_, Left R.RootMissing) -> pure (Left R.RootMissing)
                        _ -> pure (Left R.ResourceStateCorrupt)
                  )
              latest <- select provider scope (Just ref)
              now <- getCurrentTime
              pure case (result, latest) of
                (Right (Right (balance, holds)), Right (_, [current])) | run == current -> Ok (render now balance holds)
                (Right (Left R.RootMissing), _) -> refuse Missing
                (_, Left err) -> refuse err
                _ -> refuse Unavailable
        Left err -> pure (refuse err)
        _ -> pure (refuse Missing)
balances _ _ _ = pure (refuse Missing)

render :: UTCTime -> R.Root -> Maybe R.Quantities -> RootBalance
render now root holds = RootBalance now (if isJust holds then "complete" else "partial") (revisionNumber root.revision) root.envelope.cutoff (root.cancelled == R.StopWork) (root.overage == R.OverageDetected) (attemptNumber root.active) (attemptNumber root.unknown) threshold "settled-plus-reserved" (map dimension [minBound .. maxBound])
  where
    threshold = 80
    dimension key =
      let units values = maybe 0 amountUnits (Map.lookup key values)
          settled = units root.usage.settled
          reserved = units root.usage.held
          occupied = settled + reserved
          (kind, ceilingAmount) = case Map.lookup key (R.effectiveLimits root) of
            Nothing -> ("denied", Just 0)
            Just R.ExplicitlyUnbounded -> ("unbounded", Nothing)
            Just (R.Limited n) -> ("limited", Just (amountUnits n))
          remaining = max 0 . subtract occupied <$> ceilingAmount
          warning = maybe False (\n -> n > 0 && 100 * occupied >= threshold * n) ceilingAmount
       in DimensionBalance (T.pack (show key)) kind ceilingAmount reserved settled (units root.known) (units <$> holds) remaining (remaining == Just 0) warning
