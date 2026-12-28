module Shikigami.ExecutionResourcesSpec (tests) where

import Contravariant.Extras (contrazip2)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (concurrently, replicateConcurrently, wait, withAsync)
import Control.Lens ((&), (.~))
import Control.Monad.IO.Class (liftIO)
import Data.Aeson qualified as Aeson
import Data.Generics.Labels ()
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text qualified
import Data.Time (UTCTime (..), addUTCTime, diffUTCTime, fromGregorian, getCurrentTime)
import Effectful (Eff)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Sessions
import Keiro.Workflow.Instance (WorkflowStatus (..), upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Decl (mkDelegationBudget)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (ResolvedAgentIdentity (CompatibilityAgent), compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (parseRunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.RunRecord qualified as RunRecord
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentWorkflowSpec qualified as Workflow
import Shikigami.App (AppEffects, AppEnv (..), noopTracer, runAppIO)
import Shikigami.Delegation.BudgetStore
import Shikigami.Execution.Capacity qualified as Capacity
import Shikigami.Execution.Coordinate (executionCoordinate)
import Shikigami.Execution.Counter (AttemptCount, noAttempts, parseAttemptCount)
import Shikigami.Execution.Identity
import Shikigami.Execution.Quantity (ResourceAmount, parseResourceAmount)
import Shikigami.Execution.Resources
import Shikigami.Execution.ResourcesStore
import Shikigami.Execution.RootObservation qualified as RootObservation
import Shikigami.Fixture.ExecutionIdentity (fixtureAllocationId, fixtureAttemptId, fixtureOperationId, fixtureRootId)
import Shikigami.Inspection.Command qualified as Command hiding (RootGrant (..))
import Shikigami.Inspection.Command qualified as Grant (RootGrant (..))
import Shikigami.Inspection.RootImpact qualified as Impact
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Output (ResolvedOutputs (JournalOnly))
import Shikigami.Record qualified as Record
import Shikigami.StateRevision (StateRevision, parseRevision)
import Shikigami.Workflow.Identity (knownWorkflowId)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "ExecutionResources"
    [ testCase "observation sees committed balances while admission holds both locks" $ withFixture fixture \env -> do
        seed env []
        withStore env.connectionSettings \writer -> withStore env.connectionSettings \reader -> do
          let observe = Pool.use reader.pool (Sessions.transaction Sessions.RepeatableRead Sessions.Read ((,) <$> observeBalanceTx rid <*> Capacity.observeCapacityTx))
          Right before@(Right balance, Right capacity) <- observe
          Right during <- Pool.use writer.pool do
            Session.script "BEGIN; UPDATE shikigami.execution_roots SET state=jsonb_set(state,'{cancelled}','true'); UPDATE shikigami.execution_capacity SET maximum=2,revision=revision+1 WHERE singleton"
            result <- liftIO (timeout 2000000 observe)
            Session.script "COMMIT"
            pure result
          case during of
            Just (Right snapshot) -> snapshot @?= before
            _ -> assertFailure "read-only poll waited on admission or failed"
          Right (Right changed, Right latest) <- observe
          balance.cancelled @?= ContinueWork
          changed.cancelled @?= StopWork
          Capacity.capacityLimit capacity.maximum @?= 1
          Capacity.capacityLimit latest.maximum @?= 2
          run env (inspectRoot rid) >>= (@?= Right changed)
          run env (runTransaction Capacity.inspectTx) >>= (@?= Right latest),
      testGroup
        "owned resource row decoding"
        [ testCase "malformed root is a data refusal and rolls back coupled tentative publication" $ withFixture fixture \env -> do
            seed env []
            before <- root env
            let other = fixtureRootId "coupled-publication"
                insert =
                  preparable
                    "INSERT INTO shikigami.execution_roots(root_id,state) VALUES ($1,$2)"
                    (contrazip2 (E.param (E.nonNullable E.text)) (E.param (E.nonNullable E.jsonb)))
                    D.noResult
            run env (runTransaction (Tx.sql "UPDATE shikigami.execution_roots SET state='{}'::jsonb"))
            run env (inspectRoot rid) >>= (@?= Left ResourceStateCorrupt)
            run env (enrollRoot rid (envelope [])) >>= (@?= Left ResourceStateCorrupt)
            run
              env
              ( runTransaction do
                  Tx.statement (executionRootIdText other, Aeson.toJSON before) insert
                  inspectRootTx rid
              )
              >>= (@?= Left ResourceStateCorrupt)
            run env (inspectRoot other) >>= (@?= Left RootMissing),
          testCase "malformed operation retains the reservation before attempt admission" $ withFixture fixture \env -> do
            seed env []
            reserveModel env "one"
            run env (reserveOperation rid (fixtureRevision 0) (model "one") now) >>= (@?= Right AlreadyAccepted)
            before <- root env
            run env (runTransaction (Tx.sql "UPDATE shikigami.execution_operations SET request='{}'::jsonb"))
            run env (reserveOperation rid (fixtureRevision 0) (model "one") now) >>= (@?= Left ResourceStateCorrupt)
            run env (begin "a" "one") >>= (@?= Left ResourceStateCorrupt)
            root env >>= (@?= before),
          testCase "malformed attempt retains active and held accounting before completion" $ withFixture fixture \env -> do
            seed env []
            reserveModel env "one"
            run env (begin "a" "one") >>= (@?= Right Accepted)
            run env (inspectAttempt rid (fixtureAttemptId "a")) >>= (assertBool "positive attempt lookup" . \case Right (Just _) -> True; _ -> False)
            before <- root env
            run env (runTransaction (Tx.sql "UPDATE shikigami.execution_attempts SET state='{}'::jsonb"))
            run env (inspectAttempt rid (fixtureAttemptId "a")) >>= (@?= Left ResourceStateCorrupt)
            run env (begin "a" "one") >>= (@?= Left ResourceStateCorrupt)
            run env (settleAttempt rid (fixtureAttemptId "a") (KnownUsage (measure 3))) >>= (@?= Left ResourceStateCorrupt)
            root env >>= (@?= before),
          testCase "malformed allocation retains its exclusive hold" $ withFixture fixture \env -> do
            seed env []
            let allocation = fixtureAllocationId "allocation"
                allowance = envelope [(Tokens, fixtureAmount 10)]
                reserve key = reserveOperation rid (fixtureRevision 0) ((model key) {allocationId = Just allocation}) now
            run env (narrowAllocation rid (fixtureRevision 0) allocation Nothing allowance now) >>= (@?= Right Accepted)
            run env (reserve "before") >>= (@?= Right Accepted)
            before <- root env
            run env (runTransaction (Tx.sql "UPDATE shikigami.execution_allocations SET state='{}'::jsonb"))
            run env (narrowAllocation rid (fixtureRevision 0) allocation Nothing allowance now) >>= (@?= Left ResourceStateCorrupt)
            run env (reserve "after") >>= (@?= Left ResourceStateCorrupt)
            root env >>= (@?= before),
          testCase "late malformed operation rolls back an earlier batch member" $ withFixture fixture \env -> do
            seed env []
            reserveModel env "one"
            before <- root env
            run env (runTransaction (Tx.sql "UPDATE shikigami.execution_operations SET request='{}'::jsonb"))
            run env (reserveOperations rid (fixtureRevision 0) [child "new", model "one"] now) >>= (@?= Left ResourceStateCorrupt)
            root env >>= (@?= before)
            run env (begin "a" "new") >>= (@?= Left OperationMissing)
        ],
      testCase "root origin allocates once across concurrent and missing-response retries" $ withFixture fixture \env -> do
        let caller = either (error . show) id (mkAgentName "root-owner")
            create supplied = allocateRootForWorkflow (CompatibilityAgent caller) caller (knownWorkflowId "native-root-run") supplied (envelope [])
        values <- replicateConcurrently 8 (run env (create Nothing))
        identifier <- case values of Right first : _ -> pure first; other -> assertFailure (show other)
        values @?= replicate 8 (Right identifier)
        run env (create Nothing) >>= (@?= Right identifier)
        run env (create (Just identifier)) >>= (@?= Right identifier)
        rootOriginCounts env >>= (@?= (1, 1))
        run env (allocateRootForWorkflow (CompatibilityAgent caller) caller (knownWorkflowId "native-root-run") Nothing (envelope [(Tokens, fixtureAmount 3)])) >>= (@?= Left IdentityConflict)
        other <- newExecutionRootId
        run env (create (Just other)) >>= (@?= Left IdentityConflict)
        run env (allocateRootForWorkflow (CompatibilityAgent caller) caller (knownWorkflowId "unknown-run") (Just identifier) (envelope [])) >>= (@?= Left IdentityConflict)
        rootOriginCounts env >>= (@?= (1, 1)),
      testCase "root origin binds the current creator and agent" $ withFixture fixture \env -> do
        let caller = either (error . show) id (mkAgentName "root-owner")
            other = either (error . show) id (mkAgentName "other-owner")
            create creator agent = allocateRootForWorkflow creator agent (knownWorkflowId "native-root-run") Nothing (envelope [])
        _ <- run env (create (CompatibilityAgent caller) caller)
        run env (create (CompatibilityAgent other) caller) >>= (@?= Left IdentityConflict)
        run env (create (CompatibilityAgent caller) other) >>= (@?= Left IdentityConflict)
        rootOriginCounts env >>= (@?= (1, 1)),
      testCase "a root publication failure rolls its origin back before retry" $ withFixture fixture \env -> do
        let caller = either (error . show) id (mkAgentName "root-owner")
            create = allocateRootForWorkflow (CompatibilityAgent caller) caller (knownWorkflowId "native-root-run") Nothing (envelope [])
        run env (runTransaction (Tx.sql "CREATE FUNCTION shikigami.reject_root_fixture() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'fixture root refusal'; END $$; CREATE TRIGGER reject_root_fixture BEFORE INSERT ON shikigami.execution_roots FOR EACH ROW EXECUTE FUNCTION shikigami.reject_root_fixture()"))
        failed <- runAppIO env create
        case failed of Left _ -> pure (); other -> assertFailure (show other)
        rootOriginCounts env >>= (@?= (0, 0))
        run env (runTransaction (Tx.sql "DROP TRIGGER reject_root_fixture ON shikigami.execution_roots; DROP FUNCTION shikigami.reject_root_fixture()"))
        recovered <- run env create
        case recovered of Right _ -> pure (); other -> assertFailure (show other)
        rootOriginCounts env >>= (@?= (1, 1)),
      testCase "last-slot race admits exactly one dispatch" $ withFixture fixture \env -> do
        seed env [(ActiveWork, (fixtureAmount 1))]
        reserveModel env "one"
        reserveModel env "two"
        (a, b) <- concurrently (run env (begin "a" "one")) (run env (begin "b" "two"))
        assertBool
          "one winner, one exhausted, so dispatcher can run exactly once"
          ((a == Right Accepted && b == Left (ResourceExhausted ActiveWork)) || (b == Right Accepted && a == Left (ResourceExhausted ActiveWork)))
        snapshot <- root env
        snapshot.active @?= (fixtureCount 1),
      testCase "all dimensions reserve together or none" $ withFixture fixture \env -> do
        seed env [(Tokens, (fixtureAmount 5))]
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Left (ResourceExhausted Tokens))
        snapshot <- root env
        snapshot.usage @?= emptyUsage
        run env (beginAttempt rid (fixtureRevision 0) (attempt "a" "one" 5) now) >>= (@?= Right Accepted),
      testCase "whole operation batch rolls back on exhaustion" $ withFixture fixture \env -> do
        seed env [(LifetimeDescendants, (fixtureAmount 1))]
        run env (reserveOperations rid (fixtureRevision 0) [child "one", child "two"] now) >>= (@?= Left (ResourceExhausted LifetimeDescendants))
        snapshot <- root env
        snapshot.usage @?= emptyUsage
        run env (reserveOperation rid (fixtureRevision 0) (child "one") now) >>= (@?= Right Accepted),
      testCase "conflicting duplicate batch rolls back its first insert" $ withFixture fixture \env -> do
        seed env []
        let altered = OperationRequest (fixtureOperationId "one") Nothing ToolOperation Map.empty (executionCoordinate "different")
        run env (reserveOperations rid (fixtureRevision 0) [model "one", altered] now) >>= (@?= Left IdentityConflict)
        run env (begin "a" "one") >>= (@?= Left OperationMissing),
      testCase "replay after lost response spends nothing and cannot widen" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        let charges key = run env (runTransaction (RootObservation.observeCharges key (fixtureOperationId "one" :| [fixtureOperationId "other"])))
        charges rid >>= (@?= Right [fixtureOperationId "one"])
        charges (fixtureRootId "sibling") >>= (@?= Right [])
        run env (begin "a" "one") >>= (@?= Right Accepted)
        before <- root env
        run env (begin "a" "one") >>= (@?= Right AlreadyAccepted)
        run env (beginAttempt rid (fixtureRevision 0) (attempt "a" "one" 11) now) >>= (@?= Left IdentityConflict)
        after <- root env
        after @?= before
        run env (enrollRoot rid (envelope [(Tokens, (fixtureAmount 500))])) >>= (@?= Left IdentityConflict),
      testCase "fresh transport attempts spend cumulative counters" $ withFixture fixture \env -> do
        seed env [(ModelAttempts, (fixtureAmount 2))]
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        settle env "a" 4
        run env (begin "b" "one") >>= (@?= Right Accepted)
        settle env "b" 3
        run env (begin "c" "one") >>= (@?= Left (ResourceExhausted ModelAttempts))
        snapshot <- root env
        Map.lookup ModelAttempts snapshot.usage.settled @?= Just (fixtureAmount 2)
        Map.lookup Tokens snapshot.known @?= Just (fixtureAmount 7),
      testCase "unknown attempts survive reopen and require reconciliation" $ withFixture fixture \env -> do
        seed env [(ActiveWork, (fixtureAmount 1))]
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        run env (settleAttempt rid (fixtureAttemptId "a") (UnknownUsage "transport outcome unknown")) >>= (@?= Right Accepted)
        snapshot <- root env
        run env (inspectAttempt rid (fixtureAttemptId "a")) >>= (@?= Right (Just (Attempt (attempt "a" "one" 10) (Just (UnknownUsage "transport outcome unknown")))))
        snapshot.unknown @?= (fixtureCount 1)
        snapshot.active @?= (fixtureCount 1)
        run env (begin "b" "one") >>= (@?= Left (ResourceExhausted ActiveWork))
        run env (settleAttempt rid (fixtureAttemptId "a") (KnownUsage (measure 3))) >>= (@?= Left SettlementConflict)
        run env (reconcileAttempt rid (fixtureAttemptId "a") (measure 3)) >>= (@?= Right Accepted)
        final <- root env
        final.unknown @?= (fixtureCount 0)
        run env (runTransaction (observeUnknownTx rid final)) >>= (@?= Right (Just Map.empty))
        final.active @?= (fixtureCount 0)
        Map.lookup Tokens final.known @?= Just (fixtureAmount 3),
      testCase "racing identical settlements commit only once" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        let finish = run env (settleAttempt rid (fixtureAttemptId "a") (KnownUsage (measure 3)))
        (a, b) <- concurrently finish finish
        assertBool "exactly one writes" ([a, b] == [Right Accepted, Right AlreadyAccepted] || [b, a] == [Right Accepted, Right AlreadyAccepted])
        run env (settleAttempt rid (fixtureAttemptId "a") (KnownUsage (measure 4))) >>= (@?= Left SettlementConflict)
        snapshot <- root env
        Map.lookup Tokens snapshot.known @?= Just (fixtureAmount 3),
      testCase "known-counter overflow refuses before changing the root or attempt" $
        refusedSettlement fixture False (\before -> before & #known .~ Map.singleton ModelAttempts (fixtureAmount (toInteger (maxBound :: Int64)))),
      testCase "active-count underflow refuses before changing the root or attempt" $
        refusedSettlement fixture False (\before -> before & #active .~ noAttempts),
      testCase "unknown-count underflow refuses reconciliation without changing the root or attempt" $
        refusedSettlement fixture True (\before -> before & #unknown .~ noAttempts),
      testCase "overage is retained and stops future dispatch" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        settle env "a" 11
        snapshot <- root env
        snapshot.overage @?= OverageDetected
        Map.lookup Tokens snapshot.known @?= Just (fixtureAmount 11)
        run env (begin "b" "one") >>= (@?= Left OverageRecorded),
      testCase "operator recovery fences the lost claimant and never redispatches uncertain work" $ withFixture fixture \env -> do
        -- Synthetic owner with a separately committed intent and a lost reply.
        run env (runTransaction (Tx.sql "INSERT INTO shikigami.operator_receipts(operation_ref,preview_ref,deployment,subject,key_digest,request_digest,policy_revision,command_kind,target_ref,reviewed,outcome) VALUES ('op','review','test','alice','key','input','7','cancel-worker','target','{}','accepted')"))
        let takeClaim = run env (runTransaction (Command.claimExternalTx "test" "op"))
            confirm claim result = run env (runTransaction (Command.finishExternalTx claim result))
            permitted subject revision kind reviewed = pure (subject == "alice" && revision == "7" && kind == "cancel-worker" && reviewed == Aeson.object [])
            authorized claim = run env (runTransaction (Command.mayDispatchTx claim permitted))
        Nothing <- run env (runTransaction (Command.claimExternalTx "other" "op"))
        Just first <- takeClaim
        Nothing <- takeClaim
        run env (runTransaction (Command.mayDispatchTx first (\_ _ _ _ -> pure False))) >>= (@?= False)
        authorized first >>= (@?= True)
        authorized first >>= (@?= False)
        run env (runTransaction (Tx.sql "UPDATE shikigami.operator_receipts SET claim_until=clock_timestamp()-interval '1 second' WHERE operation_ref='op'"))
        Just next <- takeClaim
        authorized next >>= (@?= False)
        Command.originalOperation next @?= Command.originalOperation first
        confirm first (Command.OwnerAccepted "op") >>= (@?= False)
        confirm next (Command.OwnerAccepted "wrong") >>= (@?= False)
        confirm next Command.NoEvidence >>= (@?= True)
        Just lastClaim <- takeClaim
        authorized lastClaim >>= (@?= False)
        confirm lastClaim (Command.OwnerAccepted "op") >>= (@?= True)
        Nothing <- takeClaim
        confirm lastClaim (Command.OwnerAccepted "op") >>= (@?= False),
      testCase "stop review covers the entire admitted delegation set and refuses unproven slots" $ withFixture fixture \env -> do
        Right hidden <- pure (mkAgentName "hidden")
        Right key <- pure (parseRunKey "child")
        let parent = Workflow.job {executionRootId = Just rid}
            origin = runJobWorkflowId parent
            budget = delegationBudgetIdFor origin
            descendant = parent {agentName = hidden, identity = compatibilityIdentity hidden, triggerKind = TriggeredByDelegation, idempotencyKey = key, parentRunWorkflowId = Just origin, delegationBudgetId = Just budget}
            childId = runJobWorkflowId descendant
            full = const True
            visible input = input.agentName == parent.agentName
            check allowed = run env (runTransaction (Impact.reviewTx allowed rid))
        Right allocated <- run env (runTransaction (allocateRootForWorkflowTx rid (CompatibilityAgent parent.agentName) parent.agentName origin Nothing (envelope [])))
        allocated @?= rid
        check full >>= (@?= Nothing)
        recordMember env parent
        Just original <- check full
        installStopGrant env
        expiry <- addUTCTime 600 <$> getCurrentTime
        let actor = Command.Actor "test" "alice" "7" expiry full (const (pure True))
            preview caller = do
              refs <- Command.newReferences
              run env (runTransaction (Command.previewStopTx caller refs rid "target_1"))
        Right first <- preview actor
        Right limit <- pure (mkDelegationBudget 2)
        run env (reserveDelegationSlots budget (Just (origin, limit)) (childId :| []) now) >>= (@?= Left (DelegationResourceRefused IdentityConflict))
        check full >>= (@?= Just original)
        Right _ <- run env (reserveEnrolledDelegationSlots rid budget (Just (origin, limit)) (childId :| []) now)
        check full >>= (@?= Nothing)
        recordMember env descendant
        Just expanded <- check full
        assertBool "new member changes impact even at the same root revision" (expanded /= original)
        check visible >>= (@?= Nothing)
        length expanded.members @?= 2
        before <- root env
        preview actor {Command.permitted = visible} >>= (@?= Left Command.Missing)
        let submit caller ref = run env (runTransaction (Command.confirmStopTx caller ref "stop" True "incident"))
        submit actor first.reference >>= (@?= Left Command.Conflict)
        Right current <- preview actor
        submit actor {Command.permitted = visible} current.reference >>= (@?= Left Command.Missing)
        root env >>= (@?= before)
        Right receipt <- submit actor current.reference
        receipt.operation @?= current.operation
        stopped <- root env
        stopped.cancelled @?= StopWork,
      testCase "stop rejects rotation, collection and recreation with identical creation time" $ withFixture fixture \env -> do
        seedCommand env
        installStopGrant env
        expiry <- addUTCTime 600 <$> getCurrentTime
        let actor = Command.Actor "test" "alice" "7" expiry (const True) (const (pure True))
            execute sql = run env (runTransaction (Tx.sql sql))
        refs <- Command.newReferences
        Right reviewed <- run env (runTransaction (Command.previewStopTx actor refs rid "target_1"))
        before <- root env
        let refuse = do
              run env (runTransaction (Command.confirmStopTx actor reviewed.reference "stop" True "incident")) >>= (@?= Left Command.Conflict)
              run env (runTransaction (Command.lookupReceiptTx actor reviewed.operation)) >>= (@?= Nothing)
              root env >>= (@?= before)
        execute "UPDATE keiro.keiro_workflows SET generation=1"
        refuse
        execute "UPDATE keiro.keiro_workflows SET generation=0,gc_started=true"
        refuse
        execute "CREATE TABLE shikigami.original_workflow AS TABLE keiro.keiro_workflows; DELETE FROM keiro.keiro_workflow_steps; DELETE FROM keiro.keiro_workflows"
        refuse
        ingest env (Workflow.job {executionRootId = Just rid})
        execute "UPDATE keiro.keiro_workflows w SET created_at=o.created_at,updated_at=o.updated_at FROM shikigami.original_workflow o WHERE w.workflow_id=o.workflow_id"
        Just fresh <- run env (runTransaction (Impact.reviewTx (const True) rid))
        length fresh.members @?= 1
        refuse,
      testCase "busy workflow refuses immediately and confirmation holds workflow and root until commit" $ withFixture fixture \env -> do
        seedCommand env
        installStopGrant env
        expiry <- addUTCTime 600 <$> getCurrentTime
        let actor = Command.Actor "test" "alice" "7" expiry (const True) (const (pure True))
        refs <- Command.newReferences
        Right reviewed <- run env (runTransaction (Command.previewStopTx actor refs rid "target_1"))
        let submit = Command.confirmStopTx actor reviewed.reference "stop" True "incident"
        withStore env.connectionSettings \controller -> do
          Right locked <- Pool.use controller.pool do
            Session.script "BEGIN; SELECT * FROM keiro.keiro_workflows FOR UPDATE"
            result <- liftIO (timeout 2000000 (run env (runTransaction submit)))
            Session.script "ROLLBACK"
            pure result
          locked @?= Just (Left Command.Conflict)
          run env (runTransaction (Command.lookupReceiptTx actor reviewed.operation)) >>= (@?= Nothing)
          let commit =
                run
                  env
                  ( runTransaction do
                      result <- submit
                      Tx.sql "SELECT pg_advisory_xact_lock(617171)"
                      pure result
                  )
              blocked = do
                waiting <- run env (runTransaction (Tx.statement () (preparable "SELECT EXISTS (SELECT 1 FROM pg_locks WHERE database=(SELECT oid FROM pg_database WHERE datname=current_database()) AND locktype='advisory' AND objid=617171 AND NOT granted)" E.noParams (D.singleRow (D.column (D.nonNullable D.bool))))))
                if waiting then pure () else threadDelay 10000 >> blocked
          withAsync
            ( do
                Right observed <- Pool.use controller.pool do
                  Session.script "BEGIN; SELECT pg_advisory_xact_lock(617171)"
                  result <- liftIO (timeout 5000000 blocked)
                  lockedRows <- Session.statement () (preparable "SELECT EXISTS (SELECT 1 FROM keiro.keiro_workflows FOR UPDATE SKIP LOCKED) OR EXISTS (SELECT 1 FROM shikigami.execution_roots FOR UPDATE SKIP LOCKED)" E.noParams (D.singleRow (D.column (D.nonNullable D.bool))))
                  Session.script "COMMIT"
                  pure (result, lockedRows)
                pure observed
            )
            \probe -> do
              let ready = do
                    held <- run env (runTransaction (Tx.statement () (preparable "SELECT NOT pg_try_advisory_xact_lock(617171)" E.noParams (D.singleRow (D.column (D.nonNullable D.bool))))))
                    if held then pure () else threadDelay 10000 >> ready
              Just () <- timeout 2000000 ready
              Right receipt <- commit
              wait probe >>= (@?= (Just (), False))
              run env (runTransaction (Command.lookupReceiptTx actor reviewed.operation)) >>= (@?= Just receipt),
      testCase "only the exact current write grant can spend a preview" $ withFixture fixture \env -> do
        seedCommand env
        expiry <- addUTCTime 600 <$> getCurrentTime
        let actor = Command.Actor "test" "alice" "7" expiry (const True) (const (pure True))
            preview caller target = do
              refs <- Command.newReferences
              run env (runTransaction (Command.previewStopTx caller refs target "target_1"))
        before <- root env
        preview actor rid >>= (@?= Left Command.Missing)
        run env (runTransaction (Command.installGrantTx stopGrant (addUTCTime (-1200) expiry))) >>= (@?= False)
        let deadline = addUTCTime (-570) expiry
        run env (runTransaction (Command.installGrantTx stopGrant deadline)) >>= (@?= True)
        run env (runTransaction (Command.installGrantTx stopGrant expiry)) >>= (@?= False)
        let other = fixtureRootId "ungranted"
        run env (enrollRoot other (envelope [])) >>= (@?= Right Accepted)
        preview actor other >>= (@?= Left Command.Missing)
        preview actor {Command.subject = "bob"} rid >>= (@?= Left Command.Missing)
        preview actor {Command.deployment = "foreign"} rid >>= (@?= Left Command.Missing)
        preview actor {Command.policyRevision = "8"} rid >>= (@?= Left Command.Missing)
        Right reviewed <- preview actor rid
        assertBool "grant lifetime bounds preview" (abs (diffUTCTime reviewed.expires deadline) < 0.000001)
        let submit = run env (runTransaction (Command.confirmStopTx actor reviewed.reference "key" True "incident"))
        revokeStopGrant env
        run env (runTransaction (Command.installGrantTx stopGrant expiry)) >>= (@?= False)
        let next = stopGrant {Grant.policyRevision = "8"}
        run env (runTransaction (Command.revokeGrantTx next))
        run env (runTransaction (Command.installGrantTx next expiry)) >>= (@?= False)
        submit >>= (@?= Left Command.Missing)
        preview actor rid >>= (@?= Left Command.Missing)
        run env (runTransaction (Command.lookupReceiptTx actor reviewed.operation)) >>= (@?= Nothing)
        root env >>= (@?= before),
      testCase "simultaneous identical confirmations recover one receipt" $ withFixture fixture \env -> do
        seedCommand env
        installStopGrant env
        expiry <- addUTCTime 600 <$> getCurrentTime
        let actor = Command.Actor "test" "alice" "7" expiry (const True) (const (pure True))
        refs <- Command.newReferences
        Right reviewed <- run env (runTransaction (Command.previewStopTx actor refs rid "target_1"))
        let submit = run env (runTransaction (Command.confirmStopTx actor reviewed.reference "shared" True "incident"))
        (Right first, Right second) <- concurrently submit submit
        first @?= second
        first.operation @?= reviewed.operation
        snapshot <- root env
        snapshot.revision @?= fixtureRevision 1
        snapshot.cancelled @?= StopWork,
      testCase "operator root confirmation is atomic and replayable after preview cleanup" $ withFixture fixture \env -> do
        seedCommand env
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        let cap = Just (fixtureAmount 0)
        run env (setRootControl rid (fixtureRevision 0) ContinueWork cap) >>= (@?= Right ())
        expiry <- addUTCTime 600 <$> getCurrentTime
        let actor = Command.Actor "test" "alice" "7" expiry (const True) (pure . (== rid))
            preview = do
              refs <- Command.newReferences
              Right value <- run env (runTransaction (Command.previewStopTx actor refs rid "target_1"))
              pure value
            submit caller ref key decision reason = run env (runTransaction (Command.confirmStopTx caller ref key decision reason))
            counts = run env (runTransaction (Tx.statement () (preparable "SELECT (SELECT count(*) FROM shikigami.operator_receipts), (SELECT count(*) FROM shikigami.operator_audit WHERE subject='alice' AND outcome='final')" E.noParams (D.singleRow ((,) <$> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.int8))))))
        installStopGrant env
        first <- preview
        stale <- preview
        let confirm key = submit actor first.reference key True "incident"
        before <- root env
        submit actor first.reference "key" False "incident" >>= (@?= Left Command.Invalid)
        submit actor {Command.subject = "bob"} first.reference "key" True "incident" >>= (@?= Left Command.Missing)
        submit actor {Command.deployment = "other"} first.reference "key" True "incident" >>= (@?= Left Command.Missing)
        submit actor {Command.policyRevision = "8"} first.reference "key" True "incident" >>= (@?= Left Command.Missing)
        submit actor {Command.permitted = const False} first.reference "key" True "incident" >>= (@?= Left Command.Missing)
        legacy <- preview
        run env (runTransaction (Tx.statement legacy.reference (preparable "UPDATE shikigami.operator_previews SET reviewed=reviewed-'members'-'version' WHERE preview_ref=$1" (E.param (E.nonNullable E.text)) D.noResult)))
        submit actor legacy.reference "legacy" True "incident" >>= (@?= Left Command.Expired)
        submit actor {Command.validUntil = addUTCTime (-1200) expiry} first.reference "key" True "incident" >>= (@?= Left Command.Expired)
        counts >>= (@?= (0, 0))
        root env >>= (@?= before)
        let denials = preparable "SELECT count(*) FROM shikigami.operator_audit WHERE outcome='refused' AND operation_ref IS NULL AND target_ref IS NULL" E.noParams (D.singleRow (D.column (D.nonNullable D.int8)))
        run env (runTransaction (Tx.statement () denials)) >>= (@?= 7)
        run env (runTransaction (Tx.sql "ALTER TABLE shikigami.operator_audit ADD CONSTRAINT refuse_audit CHECK (false) NOT VALID"))
        rejected <- runAppIO env (runTransaction (Command.confirmStopTx actor first.reference "key" True "incident"))
        case rejected of
          Left _ -> pure ()
          Right _ -> assertFailure "receipt survived audit failure"
        run env (runTransaction (Tx.sql "ALTER TABLE shikigami.operator_audit DROP CONSTRAINT refuse_audit"))
        counts >>= (@?= (0, 0))
        root env >>= (@?= before)
        (a, b) <- concurrently (confirm "key") (confirm "other-key")
        (winner, receipt) <- case (a, b) of
          (Right result, Left Command.Conflict) -> pure ("key", result)
          (Left Command.Conflict, Right result) -> pure ("other-key", result)
          other -> assertFailure (show other)
        receipt.operation @?= first.operation
        snapshot <- root env
        snapshot.activeLimit @?= cap
        snapshot.cancelled @?= StopWork
        snapshot.revision @?= fixtureRevision 2
        submit actor stale.reference "new" True "incident" >>= (@?= Left Command.Conflict)
        revokeStopGrant env
        run env (runTransaction (Tx.sql "DELETE FROM shikigami.operator_previews"))
        run env (runTransaction (Tx.sql "UPDATE shikigami.operator_receipts SET reviewed=reviewed-'members'-'version'"))
        replicateConcurrently 3 (confirm winner) >>= (@?= replicate 3 (Right receipt))
        submit actor first.reference winner True "different" >>= (@?= Left Command.Conflict)
        run env (runTransaction (Command.lookupReceiptTx actor first.operation)) >>= (@?= Just receipt)
        run env (runTransaction (Command.lookupReceiptTx actor {Command.canInspect = const (pure False)} first.operation)) >>= (@?= Nothing)
        counts >>= (@?= (1, 1))
        run env (beginAttempt rid (fixtureRevision 2) (attempt "b" "one" 10) now) >>= (@?= Left RootCancelled)
        settle env "a" 5
        final <- root env
        final.revision @?= fixtureRevision 2
        Map.lookup Tokens final.known @?= Just (fixtureAmount 5),
      testCase "cancellation and cutoff deny admission but preserve recording" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        run env (beginAttempt rid (fixtureRevision 0) (attempt "b" "one" 10) (addUTCTime 3600 now)) >>= (@?= Left CutoffReached)
        run env (setRootControl rid (fixtureRevision 0) StopWork Nothing) >>= (@?= Right ())
        run env (beginAttempt rid (fixtureRevision 1) (attempt "b" "one" 10) now) >>= (@?= Left RootCancelled)
        settle env "a" 5
        run env (begin "a" "one") >>= (@?= Right AlreadyAccepted)
        run env (setRootControl rid (fixtureRevision 1) ContinueWork Nothing) >>= (@?= Left (InvalidResourceRequest "cancellation is irreversible")),
      testCase "reduced active cap drains accepted work without fabricating cancellation" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        run env (setRootControl rid (fixtureRevision 0) ContinueWork (Just (fixtureAmount 0))) >>= (@?= Right ())
        run env (beginAttempt rid (fixtureRevision 1) (attempt "b" "one" 10) now) >>= (@?= Left (ResourceExhausted ActiveWork))
        settle env "a" 5
        snapshot <- root env
        snapshot.active @?= (fixtureCount 0)
        snapshot.cancelled @?= ContinueWork,
      testCase "unknown policy cannot claim a finite token cap" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        let request = AttemptRequest (fixtureAttemptId "a") (fixtureOperationId "one") (Map.fromList [(ActiveWork, (fixtureAmount 1)), (ModelAttempts, (fixtureAmount 1))]) AdmittedUnknownUsage
        result <- run env (beginAttempt rid (fixtureRevision 0) request now)
        assertBool "refused before dispatch" (case result of Left (InvalidResourceRequest _) -> True; _ -> False)
        snapshot <- root env
        snapshot.usage @?= emptyUsage,
      testCase "absent dimension is denied; explicitly unbounded usage is admitted" $ withFixture fixture \env -> do
        let restricted = Envelope (Map.singleton ActiveWork (Limited (fixtureAmount 1))) (addUTCTime 3600 now)
        run env (enrollRoot rid restricted) >>= (@?= Right Accepted)
        run env (reserveOperation rid (fixtureRevision 0) (child "one") now) >>= (@?= Left (DimensionNotAdmitted LifetimeDescendants))
        let other = fixtureRootId "explicit-root"
            explicit = Envelope (Map.fromList [(ActiveWork, Limited (fixtureAmount 1)), (ModelAttempts, ExplicitlyUnbounded), (Tokens, ExplicitlyUnbounded), (CostMicroUsd, ExplicitlyUnbounded)]) (addUTCTime 3600 now)
        run env (enrollRoot other explicit) >>= (@?= Right Accepted)
        run env (reserveOperation other (fixtureRevision 0) (model "one") now) >>= (@?= Right Accepted)
        let request = AttemptRequest (fixtureAttemptId "a") (fixtureOperationId "one") (Map.fromList [(ActiveWork, (fixtureAmount 1)), (ModelAttempts, (fixtureAmount 1))]) AdmittedUnknownUsage
        run env (beginAttempt other (fixtureRevision 0) request now) >>= (@?= Right Accepted),
      testCase "suballocations hold root capacity and cannot reset consumption" $ withFixture fixture \env -> do
        seed env [(LifetimeDescendants, (fixtureAmount 2))]
        let allocation = fixtureAllocationId "worker"
            slice = Envelope (Map.singleton LifetimeDescendants (Limited (fixtureAmount 2))) (addUTCTime 3600 now)
            scoped = OperationRequest (fixtureOperationId "one") (Just allocation) ChildOperation (Map.singleton LifetimeDescendants (fixtureAmount 1)) (executionCoordinate "child-v1")
        run env (narrowAllocation rid (fixtureRevision 0) allocation Nothing slice now) >>= (@?= Right Accepted)
        run env (reserveOperation rid (fixtureRevision 0) (child "direct") now) >>= (@?= Left (ResourceExhausted LifetimeDescendants))
        run env (reserveOperation rid (fixtureRevision 0) scoped now) >>= (@?= Right Accepted)
        let narrower = Envelope (Map.singleton LifetimeDescendants (Limited (fixtureAmount 1))) slice.cutoff
        run env (narrowAllocation rid (fixtureRevision 0) allocation Nothing narrower now) >>= (@?= Right Accepted)
        run env (narrowAllocation rid (fixtureRevision 0) allocation Nothing slice now) >>= \result -> assertBool "cannot widen" (case result of Left _ -> True; _ -> False)
        run env (reserveOperation rid (fixtureRevision 0) (child "direct") now) >>= (@?= Right Accepted)
        run env (reserveOperation rid (fixtureRevision 0) (child "third") now) >>= (@?= Left (ResourceExhausted LifetimeDescendants)),
      testCase "missing roots and scopes never seed allowance" $ withFixture fixture \env -> do
        run env (reserveOperation rid (fixtureRevision 0) (child "one") now) >>= (@?= Left RootMissing)
        seed env []
        let scoped = OperationRequest (fixtureOperationId "one") (Just (fixtureAllocationId "missing")) ChildOperation (Map.singleton LifetimeDescendants (fixtureAmount 1)) (executionCoordinate "child-v1")
        run env (reserveOperation rid (fixtureRevision 0) scoped now) >>= (@?= Left AllocationMissing),
      testCase "transaction hook rolls settlement back with the accepted outcome" $ withFixture fixture \env -> do
        seed env []
        reserveModel env "one"
        run env (begin "a" "one") >>= (@?= Right Accepted)
        before <- root env
        run
          env
          ( runTransaction do
              result <- settleAttemptTx rid (fixtureAttemptId "a") (KnownUsage (measure 2))
              Tx.condemn
              pure result
          )
          >>= (@?= Right Accepted)
        after <- root env
        after @?= before
        settle env "a" 2,
      testCase "historical delegation exhaustion rolls back new root reservations" $ withFixture fixture \env -> do
        seed env []
        let workflow = knownWorkflowId "delegating-root"
            budgetId = delegationBudgetIdFor workflow
            cap = either (error . show) id (mkDelegationBudget 1)
            children = knownWorkflowId "first" :| [knownWorkflowId "second"]
        run env (reserveEnrolledDelegationSlots rid budgetId (Just (workflow, cap)) children now) >>= (@?= Right DelegationBatchExhausted)
        snapshot <- root env
        snapshot.usage @?= emptyUsage
        run env (reserveEnrolledDelegationSlots rid budgetId (Just (workflow, cap)) (knownWorkflowId "first" :| []) now) >>= (@?= Right (DelegationBatchReserved (reservationCount 1) (reservationCount 0))),
      testCase "resource refusal leaves historical descendant allowance untouched" $ withFixture fixture \env -> do
        seed env [(LifetimeDescendants, (fixtureAmount 1))]
        let workflow = knownWorkflowId "delegating-root"
            budgetId = delegationBudgetIdFor workflow
            cap = either (error . show) id (mkDelegationBudget 2)
            children = knownWorkflowId "first" :| [knownWorkflowId "second"]
        run env (reserveEnrolledDelegationSlots rid budgetId (Just (workflow, cap)) children now) >>= (@?= Left (DelegationResourceRefused (ResourceExhausted LifetimeDescendants)))
        run env (reserveDelegationSlots budgetId (Just (workflow, cap)) children now) >>= (@?= Right (DelegationBatchReserved (reservationCount 2) (reservationCount 0))),
      testCase "descendant cannot replace its bound root to regain allowance" $ withFixture fixture \env -> do
        seed env []
        let workflow = knownWorkflowId "delegating-root"
            budgetId = delegationBudgetIdFor workflow
            cap = either (error . show) id (mkDelegationBudget 2)
            other = fixtureRootId "replacement-root"
        run env (reserveEnrolledDelegationSlots rid budgetId (Just (workflow, cap)) (knownWorkflowId "first" :| []) now) >>= (@?= Right (DelegationBatchReserved (reservationCount 1) (reservationCount 0)))
        run env (reserveDelegationSlots budgetId Nothing (knownWorkflowId "second" :| []) now) >>= (@?= Left (DelegationResourceRefused IdentityConflict))
        run env (enrollRoot other (envelope [])) >>= (@?= Right Accepted)
        run env (reserveEnrolledDelegationSlots other budgetId Nothing (knownWorkflowId "second" :| []) now) >>= (@?= Left (DelegationResourceRefused IdentityConflict))
        run env (inspectRoot other) >>= \result -> case result of
          Right snapshot -> snapshot.usage @?= emptyUsage
          Left err -> assertFailure (show err)
        run env (reserveEnrolledDelegationSlots rid budgetId Nothing (knownWorkflowId "second" :| []) now) >>= (@?= Right (DelegationBatchReserved (reservationCount 1) (reservationCount 0))),
      testCase "duplicate delegated children spend once across both ledgers" $ withFixture fixture \env -> do
        seed env []
        let workflow = knownWorkflowId "delegating-root"
            budgetId = delegationBudgetIdFor workflow
            cap = either (error . show) id (mkDelegationBudget 1)
            children = knownWorkflowId "same" :| [knownWorkflowId "same"]
        run env (reserveEnrolledDelegationSlots rid budgetId (Just (workflow, cap)) children now) >>= (@?= Right (DelegationBatchReserved (reservationCount 1) (reservationCount 0)))
        run env (reserveEnrolledDelegationSlots rid budgetId Nothing children now) >>= (@?= Right (DelegationBatchReserved (reservationCount 0) (reservationCount 1)))
        snapshot <- root env
        Map.lookup LifetimeDescendants snapshot.usage.settled @?= Just (fixtureAmount 1),
      testCase "terminal transport releases active work while unknown cost remains held" $ withFixture fixture \env -> do
        seed env [(ActiveWork, (fixtureAmount 1)), (CostMicroUsd, (fixtureAmount 10))]
        reserveModel env "one"
        let request = AttemptRequest (fixtureAttemptId "a") (fixtureOperationId "one") (Map.fromList [(ActiveWork, (fixtureAmount 1)), (ModelAttempts, (fixtureAmount 1)), (Tokens, (fixtureAmount 10)), (CostMicroUsd, (fixtureAmount 10))]) EnforcedCeiling
            partial = PartialUsage (Map.singleton Tokens (fixtureAmount 3)) [CostMicroUsd] "invoice usage unavailable"
        run env (beginAttempt rid (fixtureRevision 0) request now) >>= (@?= Right Accepted)
        run env (settleAttempt rid (fixtureAttemptId "a") partial) >>= (@?= Right Accepted)
        run env (settleAttempt rid (fixtureAttemptId "a") partial) >>= (@?= Right AlreadyAccepted)
        snapshot <- root env
        snapshot.active @?= (fixtureCount 0)
        snapshot.unknown @?= (fixtureCount 1)
        Map.lookup CostMicroUsd snapshot.usage.held @?= Just (fixtureAmount 10)
        run env (runTransaction (observeUnknownTx rid snapshot)) >>= (@?= Right (Just (Map.singleton CostMicroUsd (fixtureAmount 10))))
        Map.lookup Tokens snapshot.known @?= Just (fixtureAmount 3)
        run env (beginAttempt rid (fixtureRevision 0) (AttemptRequest (fixtureAttemptId "b") (fixtureOperationId "one") (Map.fromList [(ActiveWork, (fixtureAmount 1)), (ModelAttempts, (fixtureAmount 1)), (Tokens, (fixtureAmount 10)), (CostMicroUsd, (fixtureAmount 1))]) EnforcedCeiling) now) >>= (@?= Left (ResourceExhausted CostMicroUsd))
        run env (reconcileAttempt rid (fixtureAttemptId "a") (Map.fromList [(Tokens, (fixtureAmount 4)), (CostMicroUsd, (fixtureAmount 3))])) >>= (@?= Left SettlementConflict)
        run env (reconcileAttempt rid (fixtureAttemptId "a") (Map.fromList [(Tokens, (fixtureAmount 3)), (CostMicroUsd, (fixtureAmount 3))])) >>= (@?= Right Accepted)
        final <- root env
        final.active @?= (fixtureCount 0)
        final.unknown @?= (fixtureCount 0)
        run env (runTransaction (observeUnknownTx rid final)) >>= (@?= Right (Just Map.empty))
        Map.lookup ModelAttempts final.known @?= Just (fixtureAmount 1)
        Map.lookup Tokens final.known @?= Just (fixtureAmount 3)
        Map.lookup CostMicroUsd final.known @?= Just (fixtureAmount 3)
    ]

seedCommand :: AppEnv -> IO ()
seedCommand env = do
  let parent = Workflow.job {executionRootId = Just rid}
  Right allocated <- run env (runTransaction (allocateRootForWorkflowTx rid (CompatibilityAgent parent.agentName) parent.agentName (runJobWorkflowId parent) Nothing (envelope [])))
  allocated @?= rid
  recordMember env parent

ingest :: AppEnv -> RunJob -> IO ()
ingest env input = do
  let workflow = runJobWorkflowId input
      name = unWorkflowName agentRunWorkflowName
  run
    env
    ( runTransaction do
        upsertInstanceTx (unWorkflowId workflow) name 0 WfRunning Nothing
        recordStepTx (WorkflowStepRow (unWorkflowId workflow) name 0 "ingest-job" (Aeson.toJSON input) now)
    )

recordMember :: AppEnv -> RunJob -> IO ()
recordMember env input = do
  ingest env input
  let workflow = runJobWorkflowId input
      admission =
        RunRecord.RunAdmission
          { digest = RunRecord.declarationDigest Workflow.decl,
            trigger = if input.triggerKind == TriggeredByDelegation then "delegation" else "event",
            idempotencyKey = runKeyText input.idempotencyKey,
            root = executionRootIdText <$> input.executionRootId,
            timeout = 60,
            lifecycle = "unmanaged",
            outputs = JournalOnly
          }
  Right entry <- pure (RunRecord.admissionEntry admission)
  Right principal <- pure (identityText input.identity)
  stamp <- getCurrentTime
  withStore env.connectionSettings \store ->
    (Record.postgresRecord store.pool).append (Record.RecordEvent stamp (Just workflow) principal Record.unspecifiedTier (Just input.agentName) entry) >>= (@?= Right ())

stopGrant :: Grant.RootGrant
stopGrant = Grant.RootGrant "test" "alice" "7" rid

installStopGrant :: AppEnv -> IO ()
installStopGrant env = do
  expiry <- addUTCTime 300 <$> getCurrentTime
  run env (runTransaction (Command.installGrantTx stopGrant expiry)) >>= (@?= True)

revokeStopGrant :: AppEnv -> IO ()
revokeStopGrant env = run env (runTransaction (Command.revokeGrantTx stopGrant))

rid :: ExecutionRootId
rid = fixtureRootId "root"

now :: UTCTime
now = UTCTime (fromGregorian 2026 10 27) 0

envelope :: [(Dimension, ResourceAmount)] -> Envelope
envelope overrides = Envelope (Map.map Limited (Map.union (Map.fromList overrides) (Map.fromList [(d, fixtureAmount 100) | d <- [minBound .. maxBound]]))) (addUTCTime 3600 now)

seed :: AppEnv -> [(Dimension, ResourceAmount)] -> IO ()
seed env limits = run env (enrollRoot rid (envelope limits)) >>= (@?= Right Accepted)

model :: String -> OperationRequest
model key = OperationRequest (fixtureOperationId (fromString key)) Nothing ModelOperation Map.empty (executionCoordinate "model-v1")

child :: String -> OperationRequest
child key = OperationRequest (fixtureOperationId (fromString key)) Nothing ChildOperation (Map.singleton LifetimeDescendants (fixtureAmount 1)) (executionCoordinate "child-v1")

reserveModel :: AppEnv -> String -> IO ()
reserveModel env key = run env (reserveOperation rid (fixtureRevision 0) (model key) now) >>= (@?= Right Accepted)

attempt :: String -> String -> Integer -> AttemptRequest
attempt key operation tokens = AttemptRequest (fixtureAttemptId (fromString key)) (fixtureOperationId (fromString operation)) (Map.fromList [(ActiveWork, (fixtureAmount 1)), (ModelAttempts, (fixtureAmount 1)), (Tokens, fixtureAmount tokens), (CostMicroUsd, (fixtureAmount 0))]) EnforcedCeiling

begin :: String -> String -> Eff AppEffects (Either ResourceError Admission)
begin key operation = beginAttempt rid (fixtureRevision 0) (attempt key operation 10) now

settle :: AppEnv -> String -> Integer -> IO ()
settle env key tokens = run env (settleAttempt rid (fixtureAttemptId (fromString key)) (KnownUsage (Map.fromList [(Tokens, fixtureAmount tokens), (CostMicroUsd, (fixtureAmount 0))]))) >>= (@?= Right Accepted)

root :: AppEnv -> IO Root
root env = run env (inspectRoot rid) >>= either (\err -> assertFailure (show err)) pure

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = runAppIO env action >>= either (\err -> assertFailure (show err)) pure

withFixture :: DatabaseFixture -> (AppEnv -> IO a) -> IO a
withFixture fixture use = withShikigamiFreshDatabase fixture \connection -> do
  tracer <- noopTracer
  use AppEnv {connectionSettings = defaultConnectionSettings connection, tracer, metrics = Nothing, store = Nothing}

fromString :: String -> Data.Text.Text
fromString = Data.Text.pack

measure :: Integer -> Quantities
measure n = Map.fromList [(Tokens, fixtureAmount n), (CostMicroUsd, (fixtureAmount 0))]

fixtureRevision :: Integer -> StateRevision scope
fixtureRevision value = either (error . show) id (parseRevision value)

fixtureAmount :: Integer -> ResourceAmount
fixtureAmount amount = either (error . show) id (parseResourceAmount amount)

fixtureCount :: Integer -> AttemptCount scope
fixtureCount count = either (error . show) id (parseAttemptCount count)

-- Isolated boundary seeds use only the application's own table. No framework
-- journal, receipt or projection is edited, and successful admission precedes
-- each refusal so unrelated setup failure cannot satisfy the assertion.
refusedSettlement :: DatabaseFixture -> Bool -> (Root -> Root) -> IO ()
refusedSettlement fixture reconcile change = withFixture fixture \env -> do
  seed env []
  reserveModel env "one"
  run env (begin "a" "one") >>= (@?= Right Accepted)
  if reconcile
    then run env (settleAttempt rid (fixtureAttemptId "a") (UnknownUsage "fixture missing billing")) >>= (@?= Right Accepted)
    else pure ()
  before <- root env
  beforeAttempt <- run env (inspectAttempt rid (fixtureAttemptId "a"))
  let invalid = change before
  run
    env
    ( runTransaction
        ( Tx.statement
            (Aeson.toJSON invalid, executionRootIdText rid)
            ( preparable
                "UPDATE shikigami.execution_roots SET state=$1 WHERE root_id=$2"
                (contrazip2 (E.param (E.nonNullable E.jsonb)) (E.param (E.nonNullable E.text)))
                D.noResult
            )
        )
    )
  root env >>= (@?= invalid)
  result <- run env (if reconcile then reconcileAttempt rid (fixtureAttemptId "a") (measure 3) else settleAttempt rid (fixtureAttemptId "a") (KnownUsage (measure 3)))
  assertBool "invalid accounting refused" (case result of Left (InvalidResourceRequest _) -> True; _ -> False)
  root env >>= (@?= invalid)
  run env (inspectAttempt rid (fixtureAttemptId "a")) >>= (@?= beforeAttempt)

rootOriginCounts :: AppEnv -> IO (Int64, Int64)
rootOriginCounts env = run env (runTransaction (Tx.statement () statement))
  where
    statement = preparable "SELECT (SELECT count(*) FROM shikigami.execution_roots), (SELECT count(*) FROM shikigami.execution_root_origins)" E.noParams (D.singleRow ((,) <$> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.int8)))
