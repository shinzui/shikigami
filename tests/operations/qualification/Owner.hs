{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- Fixture writer only. No application types cross the consumer boundary.
module Owner (withOwners, verifyParent, seedLoad, legacyCharge, lateChild, claimTimeout) where

import Baikai.Options (emptyOptions)
import Control.Monad (forM_, unless, void)
import Data.Aeson
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Data.Time
import Hasql.Transaction (Transaction)
import Keiro.Timer qualified as Timer
import Keiro.Workflow (unWorkflowId, unWorkflowName)
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema (registerChildTx)
import Keiro.Workflow.Instance (WorkflowStatus (..), markInstanceSuspendedAwaitingTraced, upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (approvalTimeoutFireAction)
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.Agent.Principal (ResolvedAgentIdentity (..), compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (parseRunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow (StepResult (..))
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Coordinate (executionDigest)
import Shikigami.Execution.Identity
import Shikigami.Execution.Quantity
import Shikigami.Execution.Resources
import Shikigami.Execution.ResourcesStore (allocateRootForWorkflowTx)
import Shikigami.Execution.Selection
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Usage qualified as Facts
import Shikigami.Record
import Shikigami.Trigger.Enqueue (addressedRunJob)
import Shikigami.Workflow.Identity (knownWorkflowId)
import System.Environment (getEnv)

withOwners :: (IO () -> IO a) -> IO a
withOwners action = do
  connection <- T.pack <$> getEnv "PG_CONNECTION_STRING"
  withStore (defaultConnectionSettings connection) \store -> do
    controlled store
    delegates False store
    settle <- accounting False store
    action settle

controlled :: KirokuStore -> IO ()
controlled store = do
  now <- getCurrentTime
  rid <- newExecutionRootId
  Right agent <- pure (mkAgentName "controlled")
  Right key <- pure (parseRunKey "controlled")
  let job = (addressedRunJob now (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key) {executionRootId = Just rid}
      wid = runJobWorkflowId job
      workflow = unWorkflowName agentRunWorkflowName
      envelope = Envelope (Map.fromList [(d, ExplicitlyUnbounded) | d <- [minBound .. maxBound]]) (addUTCTime 3600 now)
  Right principal <- pure (identityText job.identity)
  Right (Right allocated) <-
    runStoreIO
      store
      ( runTransaction do
          upsertInstanceTx (unWorkflowId wid) workflow 0 WfRunning Nothing
          recordStepTx (WorkflowStepRow (unWorkflowId wid) workflow 0 "ingest-job" (toJSON job) now)
          allocateRootForWorkflowTx rid (CompatibilityAgent agent) agent wid Nothing envelope
      )
  True <- pure (allocated == rid)
  Right () <- runStoreIO store (markInstanceSuspendedAwaitingTraced True agentRunWorkflowName wid 0 "wait-fixture")
  Right kind <- pure (mkRecordKind "run.admitted")
  Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= runKeyText key, "root" .= rid]))
  stamp <- getCurrentTime
  Right () <- (postgresRecord store.pool).append (RecordEvent stamp (Just wid) principal unspecifiedTier (Just agent) entry)
  pure ()

lateChild :: IO ()
lateChild = do
  connection <- T.pack <$> getEnv "PG_CONNECTION_STRING"
  withStore (defaultConnectionSettings connection) (delegates True)

delegates :: Bool -> KirokuStore -> IO ()
delegates late store = do
  stamp <- getCurrentTime
  let input name = do
        Right agent <- pure (mkAgentName name)
        Right key <- pure (parseRunKey ("private-trace-" <> name))
        let job = addressedRunJob stamp (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key
        pure job {repository = Just (if name == "hidden" then "other" else "scope")}
  parent <- input "coordinator"
  let pid = runJobWorkflowId parent
      workflow = unWorkflowName agentRunWorkflowName
      step wid name value = recordStepTx (WorkflowStepRow (unWorkflowId wid) workflow 0 name value stamp)
      seed job = do
        let wid = runJobWorkflowId job
        upsertInstanceTx (unWorkflowId wid) workflow 0 WfRunning Nothing
        step wid "ingest-job" (toJSON job)
  children <-
    traverse
      ( \name -> do
          job <- input name
          pure job {parentRunWorkflowId = Just pid, triggerKind = TriggeredByDelegation}
      )
      (if late then ["late"] else ["one", "two", "three", "four", "hidden"])
  Right () <-
    runStoreIO
      store
      ( runTransaction do
          unless late (seed parent)
          forM_ children \child -> do
            let wid = runJobWorkflowId child
            registerChildTx (unWorkflowId wid) workflow (unWorkflowId pid) workflow (childResultStepName wid)
            seed child
            step pid (childSpawnStepName wid) (toJSON ())
      )
  now <- getCurrentTime
  forM_ (if late then children else parent : children) \job -> do
    Right () <- runStoreIO store (markInstanceSuspendedAwaitingTraced True agentRunWorkflowName (runJobWorkflowId job) 0 "wait-fixture")
    Right kind <- pure (mkRecordKind "run.admitted")
    Right principal <- pure (identityText job.identity)
    Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= runKeyText job.idempotencyKey]))
    Right () <- (postgresRecord store.pool).append (RecordEvent now (Just (runJobWorkflowId job)) principal unspecifiedTier (Just job.agentName) entry)
    pure ()

accounting :: Bool -> KirokuStore -> IO (IO ())
accounting legacy store = do
  now <- getCurrentTime
  rid <- newExecutionRootId
  let jobFor name = do
        Right agent <- pure (mkAgentName name)
        Right key <- pure (parseRunKey ("account-" <> name))
        pure (addressedRunJob now (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key) {executionRootId = Just rid}
      amount = either (error . show) id . parseResourceAmount
      limits = Map.insert Tokens (Limited (amount 100)) (Map.fromList [(d, ExplicitlyUnbounded) | d <- [minBound .. maxBound]])
      transact :: Transaction a -> IO (Either StoreError a)
      transact action = runStoreIO store (runTransaction action)
      admitRun job = do
        let wid = runJobWorkflowId job
            raw = unWorkflowId wid
            workflow = unWorkflowName agentRunWorkflowName
            step name value = recordStepTx (WorkflowStepRow raw workflow 0 name value now)
            key = runKeyText job.idempotencyKey
            assignment = assignmentIdFor raw
        Right principal <- pure (identityText job.identity)
        Right () <- transact do
          unless legacy (upsertInstanceTx raw workflow 0 WfCompleted Nothing)
          step "ingest-job" (toJSON job)
          step "complete" (toJSON (StepProduced ()))
          Facts.recordMember (Facts.Member assignment raw (agentNameText job.agentName) principal (Just key) (unWorkflowId <$> job.parentRunWorkflowId) Nothing Nothing 0 Nothing Nothing True)
        Right kind <- pure (mkRecordKind "run.admitted")
        Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= key]))
        stamp <- getCurrentTime
        Right () <- (postgresRecord store.pool).append (RecordEvent stamp (Just wid) principal unspecifiedTier (Just job.agentName) entry)
        Right catalog <- pure (modelCatalog [])
        Right fallback <- pure (defaultBinding stubModel emptyOptions)
        Right selection <- pure (resolveExecutionSelection assignment catalog (Right fallback) Nothing Nothing Nothing Nothing (Just rid) now)
        Right policy <- pure (Calls.callLimitsFor selection Nothing)
        Right operation <- pure (parseOperationId key)
        attempt <- newAttemptId
        let request = AttemptRequest attempt operation (Map.fromList [(ActiveWork, amount 1), (ModelAttempts, amount 1), (Tokens, amount 50), (CostMicroUsd, amount 0)]) EnforcedCeiling
        Right (Right (Calls.NewCall receipt)) <- transact (Calls.reserveSelectionCallTx selection policy request (executionDigest key) now)
        pure receipt
      terminal count = Calls.RecordedOutcome Calls.CallTerminal (Map.fromList [(Tokens, amount count), (CostMicroUsd, amount 0)]) [] Nothing Nothing Nothing (Just (Facts.Observation 1 (Just (fromInteger count)) (Just 0) (Just 0) (Just 0) Nothing (Just (fromInteger count)) Nothing Nothing))
  parent <- jobFor (if legacy then "predecessor" else "accounting")
  let pid = runJobWorkflowId parent
  Right (Right enrolled) <- transact (allocateRootForWorkflowTx rid (CompatibilityAgent parent.agentName) parent.agentName pid Nothing (Envelope limits (addUTCTime 3600 now)))
  True <- pure (enrolled == rid)
  receipt <- admitRun parent
  Right (Right Accepted) <- transact (Calls.finishSelectionCallTx receipt (Calls.CallOutcome Calls.CallTransportUnknown Map.empty [Tokens, CostMicroUsd] Nothing Nothing Nothing))
  pure do
    Right (Right Accepted) <- transact (Calls.reconcileSelectionCallTx receipt (terminal 3))
    pure ()

verifyParent :: String -> String -> IO ()
verifyParent raw expected = do
  connection <- T.pack <$> getEnv "PG_CONNECTION_STRING"
  withStore (defaultConnectionSettings connection) \store -> do
    Right agent <- pure (mkAgentName "portable-note")
    let wid = knownWorkflowId (T.pack raw)
    Right (Just facts) <- Status.gatherAdmittedRunFacts store agent wid
    let result = Status.classifyRun agent wid facts
    True <- pure (Status.lifecycleText result.lifecycle == T.pack expected)
    case result.failure of
      Nothing | expected == "succeeded" -> pure ()
      Just (Status.RunFailure Status.BehaviorFailed "output kind local.report is not registered") | expected == "failed" -> pure ()
      _ -> fail "unexpected owner failure"

seedLoad :: IO ()
seedLoad = do
  connection <- T.pack <$> getEnv "PG_CONNECTION_STRING"
  withStore (defaultConnectionSettings connection) \store -> do
    Right agent <- pure (mkAgentName "archive")
    Right kind <- pure (mkRecordKind "run.admitted")
    forM_ [1 .. 128 :: Int] \ix -> do
      now <- getCurrentTime
      Right key <- pure (parseRunKey ("archived-" <> T.pack (show ix)))
      let job = addressedRunJob now (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key
          wid = runJobWorkflowId job
          raw = unWorkflowId wid
          workflow = unWorkflowName agentRunWorkflowName
          step name value = recordStepTx (WorkflowStepRow raw workflow 0 name value now)
      Right principal <- pure (identityText job.identity)
      Right () <-
        runStoreIO
          store
          ( runTransaction do
              upsertInstanceTx raw workflow 0 WfCompleted Nothing
              step "ingest-job" (toJSON job)
              step "complete" (toJSON (StepProduced ()))
          )
      Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= runKeyText key]))
      Right () <- (postgresRecord store.pool).append (RecordEvent now (Just wid) principal unspecifiedTier (Just agent) entry)
      pure ()

-- The old schema lacks the new incarnation and suspension fields. The
-- rollout fixture installs its historical summary after the owner writes.
legacyCharge :: IO ()
legacyCharge = do
  connection <- T.pack <$> getEnv "PG_CONNECTION_STRING"
  withStore (defaultConnectionSettings connection) (void . accounting True)

-- Keep only the owner's original claim and event across the store restart.
-- No live database connection survives to the backup step.
claimTimeout :: IO (IO ())
claimTimeout = do
  let once action = do
        connection <- T.pack <$> getEnv "PG_CONNECTION_STRING"
        withStore (defaultConnectionSettings connection) action
  once \store -> do
    now <- getCurrentTime
    Right (Just claim) <- runStoreIO store (Timer.claimDueTimer now)
    Right (Just event) <- runStoreIO store (approvalTimeoutFireAction claim)
    pure $ once \restored -> do
      Right (Just repeated) <- runStoreIO restored (approvalTimeoutFireAction claim)
      True <- pure (event == repeated)
      pure ()
