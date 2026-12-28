{-# LANGUAGE ViewPatterns #-}

module Shikigami.AgentRun.IndexSpec (tests) where

import Control.Concurrent.Async (concurrently_)
import Control.Monad (forM_, replicateM_)
import Data.Aeson (Value, object, toJSON, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Either (isLeft)
import Data.Foldable (toList)
import Data.Int (Int64)
import Data.List (sort)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (getCurrentTime)
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Keiro.PGMQ (Job (..), QueueRef (..))
import Keiro.Workflow (WorkflowId, WorkflowOutcome (..), unWorkflowId, unWorkflowName)
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema (registerChildTx)
import Keiro.Workflow.Instance (WorkflowInstanceRow (..), WorkflowStatus (..), recordCrashTx, upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Kiroku.Store.Connection (ConnectionSettingsM (poolSize), KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Pgmq qualified
import Relay.Pagination qualified as Relay
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (parseRunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow (AgentRunDeps (..), AgentRunFailure (..), StepResult (..), defaultAgentRunHooks, runAgentRunWorkflow)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Explanation qualified as Explain
import Shikigami.AgentRun.Fleet qualified as Fleet
import Shikigami.AgentRun.Index hiding (FirstAdmission (..))
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.RequestKey (parseRequestKey)
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.AgentWorkflowSpec (decl, isCompleted, job, missingTaskDecl, permanentFailureJob, testDepsWithAgents)
import Shikigami.App (AppEnv (..), noopTracer)
import Shikigami.Authority (allowAllForTests, recordedIn)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture, preparedExecutions, withShikigamiFreshDatabase)
import Shikigami.Output (OutputReceipt (..))
import Shikigami.Record (ActionRecord (..), RecordEvent (..), mkRecordEntry, mkRecordKind, postgresRecord, unspecifiedTier)
import Shikigami.RunJobs qualified as RunJobs
import Shikigami.Trigger.Enqueue (addressedRunJob, ensureRunQueue)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "RunIndex"
    [ testCase "pages first admissions across a busy record and duplicate boundary" $ withFixture fixture \store -> do
        admit store older (Just alpha)
        firstOwner <- right =<< lookupFirstAdmission store older
        admit store middle (Just beta)
        admit store newer (Just alpha)
        admit store older (Just beta)
        lookupFirstAdmission store older >>= (@?= Right firstOwner)
        owners <- right =<< lookupFirstAdmissions store [older, older, newer, middle]
        Map.lookup older owners @?= fmap Right firstOwner
        let scan agent cursor = right =<< scanFirstAdmissions store (RunIndexQuery agent cursor (checked (mkRunIndexLimit 1)))
        (visible, boundary) <- scan (Just alpha) Nothing
        map fst visible @?= [newer]
        (rest, end) <- scan (Just alpha) boundary
        map fst rest @?= [older]
        end @?= Nothing
        (other, _) <- scan (Just beta) Nothing
        map fst other @?= [middle]
        original <- right =<< lookupAdmission store older
        fmap fst original @?= Just alpha
        history <- right =<< Usage.readRunUsage store older 0
        history.summary @?= Usage.aggregate False []
        Explain.explainRun store older (pure job.occurredAt) Nothing >>= (@?= Left Explain.NotRetained)
        replicateM_ 1000 (append store newer (Just alpha) "authority.decided" (object ["decision" .= ("allowed" :: Text)]))
        append store newer (Just alpha) "authority.decided" (object [])
        append store middle (Just beta) "authority.decided" (object ["decision" .= ("denied" :: Text)])
        append store newer (Just alpha) "run.finished" (object [])
        first <- readPage store 1 Nothing Nothing
        map (.runId) first.rows @?= [newer]
        map (.decisions) first.rows @?= [DecisionTally 1000 1]
        next <- successor first
        lastPage <- readPage store 2 Nothing (Just next)
        map (.runId) lastPage.rows @?= [middle, older]
        map (.decisions) lastPage.rows @?= [DecisionTally 0 1, DecisionTally 0 0]
        map (.status) lastPage.rows @?= [NotRetained, NotRetained]
        lastPage.next @?= Nothing
        filtered <- readPage store 1 (Just alpha) Nothing
        map (.runId) filtered.rows @?= [newer]
        filteredNext <- successor filtered
        finalFiltered <- readPage store 1 (Just alpha) (Just filteredNext)
        map (.runId) finalFiltered.rows @?= [older]
        finalFiltered.next @?= Nothing
        betaPage <- readPage store 10 (Just beta) Nothing
        map (.runId) betaPage.rows @?= [middle]
        empty <- readPage store 1 Nothing (Just (checked (parseRunCursor "r1")))
        empty @?= RunIndexPage [] Nothing
        mapM_ (assertPublicFields "not-retained" Aeson.Null) lastPage.rows,
      testCase "reconstructs inline and published locations with bounded output" $ withFixture fixture \store -> do
        let longPath = "/report/" <> Text.replicate 600 "あ"
            refused = Left ("private refusal" :: Text)
            receipt path = Right (OutputReceipt "report" path "private receipt detail")
            retained = [("ingest-job", toJSON job)]
        admit store older (Just alpha)
        forM_ [1 .. 8 :: Int] \n -> deliver store older "outbox-publish" ("publisher-" <> Text.pack (show n))
        admit store middle (Just job.agentName)
        seedInstance store middle WfRunning Nothing (retained <> [("deliver-outputs", toJSON [receipt longPath, refused, receipt "/inline-2"])])
        deliver store middle "outbox-publish" "/published-1"
        deliver store middle "deliver-outputs" (Text.take 512 longPath)
        deliver store middle "outbox-publish" "/published-2"
        deliver store middle "deliver-outputs" "/inline-2"
        admit store newer (Just job.agentName)
        seedInstance store newer WfSuspended Nothing (retained <> [("deliver-outputs", toJSON [receipt longPath, refused, receipt "/unrecorded"])])
        deliver store newer "deliver-outputs" (Text.take 512 longPath)
        forM_ [1 .. 7 :: Int] \n -> deliver store newer "outbox-publish" ("publisher-" <> Text.pack (show n))
        page <- readPage store 10 Nothing Nothing
        map (.reports) page.rows
          @?= [ Reports [longPath, "/unrecorded", "publisher-1", "publisher-2", "publisher-3"] 9,
                Reports ["/published-1", longPath, "/published-2", "/inline-2"] 4,
                Reports ["publisher-1", "publisher-2", "publisher-3", "publisher-4", "publisher-5"] 8
              ]
        case page.rows of
          [parked, executing, _] -> do
            assertPublicFields "running" (Aeson.String "parked") parked
            assertPublicFields "running" (Aeson.String "executing") executing
          _ -> assertFailure "expected three runs",
      testCase "retry and terminal reads leave owner facts unchanged and exclude private errors" $ withFixture fixture \store -> do
        let observe run = right =<< Explain.explainRun store run (pure job.occurredAt) Nothing
        Explain.explainRun store older (pure job.occurredAt) Nothing >>= (@?= Left Explain.MissingAdmission)
        admit store older (Just job.agentName)
        seedInstance store older WfRunning Nothing [("ingest-job", toJSON job)]
        _ <- right =<< runStoreIO store (runTransaction (recordCrashTx (unWorkflowId older) (unWorkflowName agentRunWorkflowName) "private"))
        retry <- observe older
        map (.reason) retry.nodes @?= ["retrying"]
        observe older >>= (@?= retry)
        admit store middle (Just job.agentName)
        seedInstance store middle WfCancelled Nothing [("ingest-job", toJSON job)]
        terminal <- observe middle
        terminal.edges @?= []
        map (.action) terminal.nodes @?= [Nothing],
      testCase "cycles, completed results and oversized child sets cannot authorize an action" $ withFixture fixture \store -> do
        let name = unWorkflowName agentRunWorkflowName
            link parent child = registerChildTx (unWorkflowId child) name (unWorkflowId parent) name (childResultStepName child)
            check run = do
              view <- right =<< Explain.explainRun store run (pure job.occurredAt) Nothing
              view.coverage @?= Explain.Partial
              view.edges @?= []
              map (.action) view.nodes @?= [Nothing]
        forM_ [older, middle, newer] \run -> do
          admit store run (Just job.agentName)
          seedInstance store run WfSuspended Nothing ([("ingest-job", toJSON job), (childSpawnStepName run, Aeson.Null)] <> [(childResultStepName run, Aeson.Null) | run == middle])
        right
          =<< runStoreIO
            store
            ( runTransaction do
                link older older
                link middle middle
                forM_ [1 .. 101 :: Int] (link newer . knownWorkflowId . Text.pack . show)
            )
        mapM_ check [older, middle, newer],
      testCase "checked limits and canonical cursor bounds" do
        assertBool "reject zero" (isLeft (mkRunIndexLimit 0))
        assertBool "reject 101" (isLeft (mkRunIndexLimit 101))
        runIndexLimitInt defaultRunIndexLimit @?= 20
        runIndexLimitInt (checked (mkRunIndexLimit maxRunIndexLimit)) @?= 100
        forM_ ["r1", "r9223372036854775807"] \raw -> fmap runCursorText (parseRunCursor raw) @?= Right raw
        forM_ ["", "1", "r", "r0", "r01", "r-1", "r+1", "r 1", "r1 ", "r1z", "r１", "r9223372036854775808"] \raw ->
          assertBool (Text.unpack raw) (isLeft (parseRunCursor raw)),
      testCase "a missing workflow never reconciles an HTTP receipt" $ withFixture fixture \store -> do
        _ <- right =<< ensureRunQueue store.pool
        let key = checked (parseRequestKey "run-index")
            acceptedJob = addressedRunJob job.occurredAt (compatibilityIdentity alpha) alpha AgentWorkflowRoute (object []) (Ledger.httpRunKey alpha key)
        accepted <- right =<< Ledger.acceptRunRequest store.pool acceptedJob key (Ledger.callerAttribution "test")
        receipt <- case accepted of
          Ledger.Accepted row -> pure row
          other -> assertFailure (show other)
        let pending caller = do
              page <- right =<< Ledger.pendingRequests store.pool (Ledger.callerAttribution caller) (Just alpha) (Relay.PageRequest 20 Relay.Forward Nothing)
              exact <- right =<< Ledger.pendingRequestsById store.pool (Ledger.callerAttribution caller) [receipt.runId, receipt.runId]
              map (.node) page.edges @?= exact
              pure exact
        pending "test" >>= (@?= [receipt])
        pending "other" >>= (@?= [])
        admit store receipt.runId (Just alpha)
        pending "test" >>= (@?= [])
        let queue = RunJobs.runJob.jobQueue.dlqName
            body = object ["original_message_id" .= receipt.queueMessageId, "original_message" .= Aeson.Null, "dead_letter_reason" .= ("matching failure" :: Text)]
        message <- right =<< Pool.use store.pool (Pgmq.sendMessage (Pgmq.SendMessage queue (Pgmq.MessageBody body) Nothing))
        replicateM_ 2 do
          page <- readPage store 10 Nothing Nothing
          map (.status) page.rows @?= [NotRetained]
          Ledger.lookupRunRequest store.pool alpha receipt.runId >>= (@?= Right (Just receipt))
        -- This intentional probe is the first read and therefore returns count one.
        visible <- right =<< Pool.use store.pool (Pgmq.readMessage (Pgmq.ReadMessage queue 0 (Just 1) Nothing))
        map (\entry -> (entry.messageId, entry.readCount)) (toList visible) @?= [(message, 1)]
        public <- right =<< Status.deriveRunStatus store alpha receipt.runId
        fmap (.lifecycle) public @?= Just Status.Failed
        fmap (.kind) (public >>= (.failure)) @?= Just Status.DeadLettered,
      testCase "invalid journal history is isolated to its row" $ withFixture fixture \store -> do
        admit store older (Just alpha)
        seedInstance store older WfCompleted Nothing [("ingest-job", toJSON job)]
        admit store middle (Just job.agentName)
        seedInstance store middle WfCompleted Nothing [("ingest-job", Aeson.Null)]
        admit store newer (Just job.agentName)
        seedInstance store newer WfCompleted Nothing [("ingest-job", toJSON job), ("deliver-outputs", Aeson.String "bad")]
        let missingIngest = knownWorkflowId "missing-ingest"
            cancelled = knownWorkflowId "cancelled"
        admit store missingIngest (Just job.agentName)
        seedInstance store missingIngest WfCompleted Nothing []
        admit store cancelled (Just job.agentName)
        seedInstance store cancelled WfCancelled Nothing [("ingest-job", toJSON job)]
        page <- readPage store 10 Nothing Nothing
        case page.rows of
          first : invalid -> do
            assertPublicFields "cancelled" Aeson.Null first
            map (.status) invalid @?= replicate 4 Uninterpretable
            forM_ invalid (assertPublicFields "uninterpretable" Aeson.Null)
          _ -> assertFailure "expected admitted runs",
      testCase "invalid record names the run and extra rows are validated only when returned" $ withFixture fixture \store -> do
        admit store older Nothing
        admit store newer (Just alpha)
        first <- readPage store 1 Nothing Nothing
        next <- successor first
        query store 1 Nothing (Just next) >>= (@?= Left (RunIndexRecordInvalid (unWorkflowId older)))
        append store middle (Just alpha) "run.admitted" (object [])
        query store 1 Nothing Nothing >>= (@?= Left (RunIndexRecordInvalid (unWorkflowId middle)))
        let badDelivery = knownWorkflowId "missing-location"
        admit store badDelivery (Just alpha)
        append store badDelivery (Just alpha) "output.delivered" (object [])
        query store 1 Nothing Nothing >>= (@?= Left (RunIndexRecordInvalid (unWorkflowId badDelivery))),
      testCase "store errors from either read fail the page with a safe diagnostic" $ withFixture fixture \store -> do
        admit store older (Just alpha)
        right =<< Pool.use store.pool (Session.script "DROP TABLE shikigami.agent_run_requests")
        query store 10 Nothing Nothing >>= (@?= Left RunIndexStoreUnavailable)
        right =<< Pool.use store.pool (Session.script "DROP TABLE shikigami.action_record")
        query store 10 Nothing Nothing >>= (@?= Left RunIndexStoreUnavailable)
        Explain.explainRun store older (pure job.occurredAt) Nothing >>= (@?= Left Explain.Unavailable)
        runIndexFailureText RunIndexStoreUnavailable @?= "the run index is unavailable",
      testCase "fleet batches preserve lifecycle, misses, duplicates and nulls with bounded SQL" $ withShikigamiFreshDatabase fixture \connection ->
        withStore (defaultConnectionSettings connection) {poolSize = 1} \store -> do
          let valid = [("ingest-job", toJSON job)]
              corrupt = knownWorkflowId "invalid-session"
              missing = knownWorkflowId "absent"
              counts = right =<< Pool.use store.pool (traverse preparedExecutions ["FROM keiro.keiro_workflows", "FROM keiro.keiro_workflow_steps", "keiro-workflow-batch-v1", "FROM shikigami.agent_run_requests", "SELECT a.seq, a.at, a.run_id"])
              measure :: [Int64] -> IO a -> IO a
              measure expected action = do
                before <- counts
                result <- action
                after <- counts
                zipWith (-) after before @?= expected
                pure result
              observe keys = Status.gatherAdmittedBatch store keys
              project (agent, wid) = fmap (fmap ((.lifecycle) . Status.classifyRun agent wid))
              inputs = [(job.agentName, wid) | wid <- [older, middle, newer, missing, corrupt]] <> [(alpha, older)]
          seedInstance store older WfSuspended Nothing valid
          seedInstance store middle WfCompleted Nothing (("complete", toJSON (StepProduced ())) : valid)
          seedInstance store newer WfFailed Nothing valid
          seedInstance store corrupt WfRunning Nothing (("open-session", Aeson.Null) : valid)
          reference <- traverse (uncurry (Status.gatherAdmittedRunFacts store)) inputs
          forM_ [(1, 1), (20, 1), (100, 1), (101, 2), (216, 3)] \(size, batches) -> do
            let keys = take size (cycle inputs)
            results <- measure [batches, batches, batches, 1, 0] (observe keys)
            zipWith project keys results @?= zipWith project keys (cycle reference)
          measure [0, 0, 0, 0, 0] (observe []) >>= (@?= [])
          forM_ ["bad\0id", Text.replicate 90000 "界"] \invalid ->
            measure [0, 0, 0, 0, 0] (observe [(alpha, knownWorkflowId invalid)]) >>= (@?= [Left Status.RunStatusStoreUnavailable])
          let ids = [knownWorkflowId ("lost-" <> Text.pack (show i)) | i <- [1 .. 121 :: Int]]
              access = Fleet.Access (Ledger.callerAttribution "operator") Nothing (\_ _ _ _ -> True)
          forM_ ids \wid -> admit store wid (Just alpha)
          rows <- right =<< measure [2, 2, 2, 2, 1] (Fleet.lookupRows store access ids)
          map (.retention) rows @?= replicate 121 Fleet.NotRetained
          seedInstance store missing WfRunning Nothing (("lookup-agent", Aeson.String (Text.replicate 4194304 "x")) : valid)
          measure [1, 1, 1, 1, 0] (observe [(job.agentName, older), (job.agentName, missing)]) >>= (@?= replicate 2 (Left Status.RunStatusStoreUnavailable))
          admit store missing (Just job.agentName)
          failed <- Fleet.lookupRows store access [missing]
          assertBool "overflow cannot become an empty selection" (isLeft failed)
          right =<< Pool.use store.pool (Session.script "DROP TABLE keiro.keiro_workflow_steps")
          observe [(job.agentName, older)] >>= (@?= [Left Status.RunStatusStoreUnavailable]),
      testCase "fleet rotation keeps the header and journal together and retires navigation" $ withShikigamiFreshDatabase fixture \connection -> do
        let settings = defaultConnectionSettings connection
        withStore settings \store -> withStore settings \writer -> do
          let wid = runJobWorkflowId job
              keys = replicate 100 (job.agentName, wid)
              access = Fleet.Access (Ledger.callerAttribution "operator") Nothing (\_ _ _ _ -> True)
              install generation =
                right
                  =<< runStoreIO
                    writer
                    ( runTransaction do
                        let workflowName = unWorkflowName agentRunWorkflowName
                            workflowId = unWorkflowId wid
                            input = job {triggerPayload = toJSON generation}
                        upsertInstanceTx workflowId workflowName generation WfRunning Nothing
                        recordStepTx (WorkflowStepRow workflowId workflowName (fromIntegral generation) "ingest-job" (toJSON input) job.occurredAt)
                    )
              observe = do
                facts <- Status.gatherAdmittedBatch store keys
                let pair (Right (Just retained)) = do
                      row <- retained.instance_
                      value <- Map.lookup "ingest-job" retained.steps
                      Aeson.Success input <- pure (Aeson.fromJSON @RunJob value)
                      pure (row.generation, input.triggerPayload)
                    pair _ = Nothing
                Just (generation, payload) : _ <- pure (map pair facts)
                payload @?= toJSON generation
                map pair facts @?= replicate 100 (Just (generation, payload))
                pure generation
          install 0
          stamp <- getCurrentTime
          principal <- right (identityText job.identity)
          entry <- right (mkRecordEntry (checked (mkRecordKind "run.admitted")) (object ["idempotencyKey" .= runKeyText job.idempotencyKey]))
          right =<< (postgresRecord store.pool).append (RecordEvent stamp (Just wid) principal unspecifiedTier (Just job.agentName) entry)
          initial <- right =<< Fleet.lookupRows store access [wid]
          map (.retention) initial @?= [Fleet.Retained]
          observe >>= (@?= 0)
          concurrently_ (mapM_ install [1 .. 12]) (replicateM_ 12 observe)
          observe >>= (@?= 12)
          replaced <- right =<< Fleet.lookupRows store access [wid]
          length replaced @?= 0,
      testCase "fleet receipt becomes one authoritative run and never supplies a missing repository" $ withShikigamiFreshDatabase fixture \connection -> do
        let settings = defaultConnectionSettings connection
        withStore settings \store -> do
          _ <- right =<< ensureRunQueue store.pool
          tracer <- noopTracer
          behaviorEnv <- newBehaviorEnv
          let env = AppEnv {connectionSettings = settings, tracer, metrics = Nothing, store = Just store}
              deps = (testDepsWithAgents env behaviorEnv defaultAgentRunHooks [decl]) {actionAuthority = recordedIn Log.silentLogger Nothing store.pool allowAllForTests}
              key = checked (parseRequestKey "fleet-acceptance")
              caller = Ledger.callerAttribution "operator"
              request = job {idempotencyKey = Ledger.httpRunKey job.agentName key}
              wid = runJobWorkflowId request
              access = Fleet.Access caller (Just job.agentName) (\_ _ _ _ -> True)
              scoped = access {Fleet.visible = \_ _ repo _ -> repo == Just "restricted"}
              observe policy = do
                (rows, Nothing) <- right =<< Fleet.advance store policy defaultRunIndexLimit Fleet.initial
                exact <- right =<< Fleet.lookupRows store policy [wid, wid]
                assertBool "batch agrees with selection" (rows == exact)
                pure (map (\row -> (row.runId, row.retention, row.lifecycle)) rows)
          Ledger.Accepted receipt <- right =<< Ledger.acceptRunRequest store.pool request key caller
          observe access >>= (@?= [(wid, Fleet.Pending, Nothing)])
          observe scoped >>= (@?= [])
          result <- runAgentRunWorkflow deps request
          assertBool (show result) (isCompleted result)
          observe access >>= (@?= [(wid, Fleet.Retained, Just Status.Succeeded)])
          observe scoped >>= (@?= [])
          Ledger.lookupRunRequest store.pool job.agentName wid >>= (@?= Right (Just receipt)),
      testCase "fleet discovery follows the journaled trigger across all five admission kinds" $ withShikigamiFreshDatabase fixture \connection -> do
        let settings = defaultConnectionSettings connection
        withStore settings \store -> do
          tracer <- noopTracer
          behaviorEnv <- newBehaviorEnv
          let env = AppEnv {connectionSettings = settings, tracer, metrics = Nothing, store = Just store}
              deps = (testDepsWithAgents env behaviorEnv defaultAgentRunHooks [decl]) {actionAuthority = recordedIn Log.silentLogger Nothing store.pool allowAllForTests}
              triggers = [(TriggeredBySchedule, "schedule"), (TriggeredByOperator, "operator"), (TriggeredByEvent, "event"), (TriggeredByStream, "stream"), (TriggeredByDelegation, "delegation")]
              inputs = [(job {triggerKind = trigger, idempotencyKey = checked (parseRunKey ("heartbeat:fleet-" <> label))}, label) | (trigger, label) <- triggers]
              access = Fleet.Access (Ledger.callerAttribution "operator") (Just job.agentName) (\_ _ _ _ -> True)
              expected = Map.fromList [(runJobWorkflowId input, Just label) | (input, label) <- inputs]
          forM_ inputs \(input, _) -> do
            result <- runAgentRunWorkflow deps input
            assertBool (show result) (isCompleted result)
          -- A fleet observer must not depend on evidence availability or
          -- materialize the session, report paths or delivery bodies.
          right =<< Pool.use store.pool (Session.script "DROP TABLE shikigami.repository_evidence_reads")
          facts <- Status.gatherAdmittedBatch store [(job.agentName, wid) | wid <- Map.keys expected]
          forM_ facts \case
            Right (Just retained) -> do
              retained.session @?= Nothing
              retained.evidence @?= Nothing
              assertBool "no report or record payloads" (all (`Map.notMember` retained.steps) ["record", "deliver-outputs"])
            other -> assertFailure (show other)
          (rows, Nothing) <- right =<< Fleet.advance store access defaultRunIndexLimit Fleet.initial
          batch <- right =<< Fleet.lookupRows store access (Map.keys expected)
          forM_ [rows, batch] \visible -> do
            length visible @?= length inputs
            Map.fromList [(row.runId, row.trigger) | row <- visible] @?= expected
            map (.lifecycle) visible @?= replicate (length inputs) (Just Status.Succeeded),
      testCase "real successful and permanently failed runs agree with the public reader" $ withShikigamiFreshDatabase fixture \connection -> do
        let settings = defaultConnectionSettings connection
        withStore settings \store -> do
          tracer <- noopTracer
          behaviorEnv <- newBehaviorEnv
          let appEnv = AppEnv {connectionSettings = settings, tracer, metrics = Nothing, store = Just store}
              deps =
                (testDepsWithAgents appEnv behaviorEnv defaultAgentRunHooks [decl, missingTaskDecl])
                  { actionAuthority = recordedIn Log.silentLogger Nothing store.pool allowAllForTests
                  }
              realJob = job {idempotencyKey = checked (parseRunKey "heartbeat:index-completed")}
          result <- runAgentRunWorkflow deps realJob
          assertBool (show result) (isCompleted result)
          failed <- runAgentRunWorkflow deps permanentFailureJob
          case failed of
            Right (Completed (Left (PermanentAgentRunFailure _))) -> pure ()
            other -> assertFailure (show other)
          let failedWorkflow = knownWorkflowId "failed-workflow"
          admit store failedWorkflow (Just job.agentName)
          seedInstance store failedWorkflow WfFailed (Just ("token=private " <> Text.replicate 1000 "x")) [("ingest-job", toJSON job)]
          page <- readPage store 10 Nothing Nothing
          case page.rows of
            [crashed, failedRun, succeeded] -> do
              assertPublicFields "failed" Aeson.Null crashed
              case jsonField "failure" (toJSON crashed) of
                Just failure -> do
                  jsonField "kind" failure @?= Just (Aeson.String "workflow_failed")
                  case jsonField "reason" failure of
                    Just (Aeson.String reason) -> do
                      assertBool "bounded reason" (Text.length reason <= 512)
                      assertBool "redacted reason" (not ("private" `Text.isInfixOf` reason))
                    other -> assertFailure (show other)
                other -> assertFailure (show other)
              compareStatus store permanentFailureJob Status.Failed failedRun
              compareStatus store realJob Status.Succeeded succeeded
              assertPublicFields "failed" Aeson.Null failedRun
              assertPublicFields "succeeded" Aeson.Null succeeded
            _ -> assertFailure "expected three admitted runs"
    ]

assertPublicFields :: Text -> Value -> RunIndexRow -> IO ()
assertPublicFields status activity row = do
  let encoded = toJSON row
  case encoded of
    Aeson.Object fields ->
      sort (KeyMap.keys fields) @?= sort ["runId", "agent", "principal", "trigger", "admittedAt", "status", "activity", "startedAt", "completedAt", "failure", "decisions", "reports"]
    _ -> assertFailure "expected an object"
  jsonField "status" encoded @?= Just (Aeson.String status)
  jsonField "activity" encoded @?= Just activity
  case row.status of
    Classified classified _ -> do
      jsonField "startedAt" encoded @?= Just (toJSON classified.startedAt)
      jsonField "completedAt" encoded @?= Just (toJSON classified.completedAt)
      case classified.failure of
        Nothing -> jsonField "failure" encoded @?= Just Aeson.Null
        Just _ -> pure ()
    _ -> forM_ ["startedAt", "completedAt", "failure"] \field -> jsonField field encoded @?= Just Aeson.Null

jsonField :: Aeson.Key -> Value -> Maybe Value
jsonField key (Aeson.Object fields) = KeyMap.lookup key fields
jsonField _ _ = Nothing

compareStatus :: KirokuStore -> RunJob -> Status.RunLifecycle -> RunIndexRow -> IO ()
compareStatus store runJob expected row = do
  row.runId @?= runJobWorkflowId runJob
  fromPublic <- right =<< Status.deriveRunStatus store runJob.agentName row.runId
  case row.status of
    Classified classified Nothing -> do
      classified.lifecycle @?= expected
      Just classified @?= fromPublic
    other -> assertFailure (show other)

withFixture :: DatabaseFixture -> (KirokuStore -> IO a) -> IO a
withFixture fixture use =
  withShikigamiFreshDatabase fixture \connection -> withStore (defaultConnectionSettings connection) use

query :: KirokuStore -> Int -> Maybe AgentName -> Maybe RunCursor -> IO (Either RunIndexFailure RunIndexPage)
query store count agent after = readRunIndex store RunIndexQuery {agent, after, limit = checked (mkRunIndexLimit count)}

readPage :: KirokuStore -> Int -> Maybe AgentName -> Maybe RunCursor -> IO RunIndexPage
readPage store count agent after = right =<< query store count agent after

successor :: RunIndexPage -> IO RunCursor
successor page = maybe (assertFailure "expected a next cursor") pure page.next

seedInstance :: KirokuStore -> WorkflowId -> WorkflowStatus -> Maybe Text -> [(Text, Value)] -> IO ()
seedInstance store (unWorkflowId -> workflowId) status lastError steps =
  right
    =<< runStoreIO
      store
      ( runTransaction do
          let workflowName = unWorkflowName agentRunWorkflowName
              generation = 2
          upsertInstanceTx workflowId workflowName generation status lastError
          forM_ steps \(stepName, result) ->
            recordStepTx WorkflowStepRow {workflowId, workflowName, generation = fromIntegral generation, stepName, result, recordedAt = job.occurredAt}
      )

append :: KirokuStore -> WorkflowId -> Maybe AgentName -> Text -> Value -> IO ()
append store runId agent kind payload =
  right
    =<< (postgresRecord store.pool).append
      RecordEvent
        { at = job.occurredAt,
          run = Just runId,
          principal = "test-principal",
          tier = unspecifiedTier,
          agent,
          entry = checked (mkRecordEntry (checked (mkRecordKind kind)) payload)
        }

admit :: KirokuStore -> WorkflowId -> Maybe AgentName -> IO ()
admit store runId agent = append store runId agent "run.admitted" (object ["trigger" .= ("schedule" :: Text)])

deliver :: KirokuStore -> WorkflowId -> Text -> Text -> IO ()
deliver store runId step path = append store runId Nothing "output.delivered" (object ["step" .= step, "location" .= path])

older, middle, newer :: WorkflowId
older = knownWorkflowId "older"
middle = knownWorkflowId "middle"
newer = knownWorkflowId "newer"

alpha, beta :: AgentName
alpha = checked (mkAgentName "alpha")
beta = checked (mkAgentName "beta")

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure

checked :: (Show e) => Either e a -> a
checked = either (error . show) id
