module Shikigami.SchedulerSpec (tests) where

import Control.Exception (bracket, try)
import Control.Lens ((&), (.~))
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as ByteString.Char8
import Data.Generics.Labels ()
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), addUTCTime, fromGregorian, getCurrentTime, secondsToDiffTime)
import Data.Vector qualified as Vector
import Effectful (Eff)
import Hasql.Pool qualified as Pool
import Hasql.Pool.Config qualified as Pool.Config
import Keiro.Timer (TimerRow (..), TimerStatus (Firing), lookupTimer)
import Keiro.Workflow qualified as Workflow
import Keiro.Workflow.Schema (lookupStepResult)
import Keiro.Workflow.Sleep qualified as Sleep
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Kiroku.Store.Connection qualified as StoreConnection
import Pgmq (Message (..), MessageBody (..), ReadMessage (..), readMessage)
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Approval qualified as Approval
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), IdentityDecl (..), Trigger (..), defaultMemoryPolicy)
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..), mkAgentPrincipal)
import Shikigami.Agent.Run.Key (RunKey, parseRunKey)
import Shikigami.Agent.RunJob (RunJob (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.App (AppEffects, AppEnv (..), noopTracer, runAppIO)
import Shikigami.Directory (DirectoryHandle, Lifecycle (..), PrincipalRecord (..), disabledDirectoryHandle, newDirectoryHandle, refreshDirectory, staticDirectorySource)
import Shikigami.Directory.Store qualified as DirectoryStore
import Shikigami.Duration qualified
import Shikigami.Execution.Quantity (parseResourceAmount)
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.RepositoryEvidenceFixture qualified as Evidence
import Shikigami.RunJobs qualified as RunJobs
import Shikigami.RuntimePolicy (ManifestStrictness (..))
import Shikigami.Trigger.Enqueue (ensureRunQueue, runQueueName)
import Shikigami.Trigger.Hook (PackAllowance (..), ScheduledAllowance (..), noScheduleIntake)
import Shikigami.Trigger.Schedule (CatchUpPolicy (..), CronSchedule, cronExpressionClaim, nextDue, parseCron)
import Shikigami.Trigger.Scheduler (SchedulerEnv (..), armNextRun, parseSchedulePayload, runSchedulerTimerWorker, scheduleFireAction, scheduleTimerId, scheduleTimerPayload, shikigamiTimerFallback)
import Shikigami.Workers.Config (schedulerSchedules)
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import System.Exit (ExitCode (ExitFailure))
import System.IO.Temp (withSystemTempDirectory)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests databaseFixture =
  testGroup
    "Scheduler"
    [ testCase "one bounded dispatcher wakes a batch and cancellation wins" do
        withShikigamiFreshDatabase databaseFixture \connStr ->
          withStore (defaultConnectionSettings connStr) \store -> do
            tracer <- noopTracer
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                env = testSchedulerEnv (StoreConnection.pool store) Map.empty SkipMissed Log.silentLogger
                name = knownWorkflowName "plan65.sleep"
                first = knownWorkflowId "first"
                second = knownWorkflowId "second"
                cancelled = knownWorkflowId "cancelled"
                sleeper = Sleep.sleepNamed (Workflow.StepName "wait") 60
            mapM_
              ( \wid -> do
                  parked <- runAppIO appEnv (Workflow.runWorkflow name wid sleeper)
                  assertEqual "sleep parks" (Right Workflow.Suspended) parked
              )
              [first, second, cancelled]
            now <- getCurrentTime
            early <- runAppIO appEnv (runSchedulerTimerWorker appEnv env now)
            assertEqual "parked sleeps are quiescent before due" (Right 0) early
            _ <- runAppIO appEnv (Workflow.cancelWorkflow name cancelled)
            batch <- runAppIO appEnv (runSchedulerTimerWorker appEnv env (addUTCTime 120 now))
            assertBool "one pass drains both live sleeps" (either (const False) (>= 2) batch)
            mapM_
              ( \wid -> do
                  completed <- runAppIO appEnv (Workflow.runWorkflow name wid sleeper)
                  assertEqual "due sleep completes" (Right (Workflow.Completed ())) completed
              )
              [first, second]
            terminal <- runAppIO appEnv (Workflow.runWorkflow name cancelled sleeper)
            assertEqual "cancelled workflow never advances" (Right Workflow.Cancelled) terminal
            drained <- runAppIO appEnv (runSchedulerTimerWorker appEnv env (addUTCTime 120 now))
            assertEqual "no further timer delivery" (Right 0) drained,
      testCase "nextDue returns the next minute for every-minute cron" do
        cron <- parseCronOrFail "* * * * *"
        let now = atSecond 30
            expected = atMinute 1
        assertEqual "next due minute" (Just expected) (nextDue cron now),
      testCase "payload round-trips" do
        let dueAt = atMinute 5
            payload = scheduleTimerPayload (fixtureAgentName "heartbeat") dueAt
        assertEqual "recognized payload" (Just (fixtureAgentName "heartbeat", dueAt)) (parseSchedulePayload payload),
      testCase "timer id is deterministic" do
        let dueAt = atMinute 5
        assertEqual "same agent and due time produce same id" (scheduleTimerId (fixtureAgentName "heartbeat") dueAt) (scheduleTimerId (fixtureAgentName "heartbeat") dueAt),
      testCase "fire action enqueues a run job and re-arms" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \kirokuStore -> do
            tracer <- noopTracer
            cron <- parseCronOrFail "* * * * *"
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                pool = StoreConnection.pool kirokuStore
                firstDue = atMinute 1
                env = testSchedulerEnv pool (Map.singleton (fixtureAgentName "heartbeat") cron) FireAll Log.silentLogger

            -- enqueueRunJob no longer reconciles the queue on every send, so the
            -- startup step every real producer now performs happens here too.
            ensureQueue pool

            armed <- runAppIO appEnv (armNextRun cron (fixtureAgentName "heartbeat") (atSecond 30))
            assertEqual "initial arm succeeds" (Right ()) armed

            fired <- runAppIO appEnv (runSchedulerTimerWorker appEnv env firstDue)
            assertBool "due schedule timer fired" (either (const False) (> 0) fired)

            messages <- readRunJobs pool
            case messages of
              [RunJob {agentName, triggerKind, occurredAt, idempotencyKey, triggerPayload}] -> do
                assertEqual "agent name" (fixtureAgentName "heartbeat") agentName
                assertEqual "trigger kind" TriggeredBySchedule triggerKind
                assertEqual "occurred at due minute" firstDue occurredAt
                assertEqual "stable schedule idempotency key" (fixtureRunKey "schedule-run-v2:sha256:fc2f27254279da17338ac783aadd4fde27e2d75c79a9036f16b720a6c60ac4a6") idempotencyKey
                assertEqual "payload parses as schedule" (Just (fixtureAgentName "heartbeat", firstDue)) (parseSchedulePayload triggerPayload)
              other -> assertFailure ("expected one run job, got " <> show other)

            refired <- runAppIO appEnv (runSchedulerTimerWorker appEnv env (atMinute 2))
            assertBool "re-armed next schedule timer fired" (either (const False) (> 0) refired),
      testCase "RepositoryEvidence pins on worker admission and survives pin and read receipt loss" $
        withSystemTempDirectory "scheduled-repository-evidence" \temporary ->
          withShikigamiFreshDatabase databaseFixture \database ->
            withStore (defaultConnectionSettings database) \store -> do
              (source, initial) <- Evidence.withRepository temporary
              tracer <- noopTracer
              directory <- directoryWith Active
              cron <- parseCronOrFail "* * * * *"
              let declaration =
                    scheduledAgent "heartbeat" "* * * * *"
                      & #behavior .~ Flow (declarationCoordinate "repository-review")
                      & #repositoryEvidence .~ Just ("review" :: Text)
                      & #identity .~ Just (IdentityDecl (declarationCoordinate "agent_heartbeat"))
                  env =
                    (testSchedulerEnv store.pool (Map.singleton declaration.name cron) FireAll Log.silentLogger)
                      { declarations = [declaration],
                        principalIds = Map.singleton declaration.name (Just (declarationCoordinate "agent_heartbeat")),
                        directory
                      }
                  app = AppEnv (defaultConnectionSettings database) tracer Nothing (Just store)
                  run :: Eff AppEffects a -> IO a
                  run action = either (assertFailure . show) pure =<< runAppIO app action
                  onlyJob =
                    readRunJobs store.pool >>= \case
                      [job] -> pure job
                      jobs -> assertFailure ("expected one scheduled job, got " <> show jobs)
                  leaseExpired job = run (Workflow.forceReleaseInstanceLease agentRunWorkflowName (runJobWorkflowId job)) >>= (@?= True)
                  inspect job revision digest = do
                    inspected <- Status.deriveRunStatus store declaration.name (runJobWorkflowId job)
                    view <- case inspected of
                      Right (Just value) -> pure value
                      other -> assertFailure (show other)
                    view.lifecycle @?= Status.Succeeded
                    case view.repositoryEvidence of
                      Just (Aeson.Object fields) -> do
                        Keys.lookup "files" fields @?= Just (Aeson.toJSON (3 :: Int))
                        Keys.lookup "bytes" fields @?= Just (Aeson.toJSON (15 :: Int))
                        case Keys.lookup "pin" fields of
                          Just (Aeson.Object pin) -> case Keys.lookup "repository" pin of
                            Just (Aeson.Object ref) -> Keys.lookup "revision" ref @?= Just (Aeson.String revision)
                            _ -> assertFailure "expected pinned repository"
                          _ -> assertFailure "expected evidence pin"
                        assertBool "the changed file has the expected raw digest" (digest `Text.isInfixOf` Text.pack (show fields))
                        assertBool "source paths and raw body are absent" (not (Text.pack source `Text.isInfixOf` Text.pack (show fields)) && not ("sentinel" `Text.isInfixOf` Text.pack (show fields)))
                      _ -> assertFailure "expected repository evidence metadata"
              ensureQueue store.pool
              run (armNextRun cron declaration.name (atSecond 30))
              _ <- run (runSchedulerTimerWorker app env staleDue)
              firstJob <- onlyJob
              admitted <- Evidence.advanceBranch source "mid\n"
              assertBool "branch advanced while the job was queued" (initial /= admitted)
              Evidence.pauseWorker "pin" database source firstJob
              next <- Evidence.advanceBranch source "new\n"
              Evidence.removeBranch source
              leaseExpired firstJob
              Evidence.pauseWorker "file" database source firstJob
              leaseExpired firstJob
              Evidence.driveWorker "resume" database source firstJob
              Evidence.resolutions source >>= (@?= 1)
              inspect firstJob admitted "sha256:e9c2db5a0883fdd31b5eec1fe5bd1162b59cf9893ddd36d62a817e195966c075"
              Status.deriveRunStatus store (fixtureAgentName "other") (runJobWorkflowId firstJob) >>= (@?= Right Nothing)
              Evidence.restoreBranch source next
              _ <- run (runSchedulerTimerWorker app env (atMinute 2))
              secondJob <- onlyJob
              assertBool "next minute gets a new run" (runJobWorkflowId firstJob /= runJobWorkflowId secondJob)
              Evidence.driveWorker "fresh" database source secondJob
              Evidence.resolutions source >>= (@?= 2)
              inspect secondJob next "sha256:7aa7a5359173d05b63cfd682e3c38487f3cb4f7f1d60659fe59fab1505977d4c"
              let withKey key = secondJob & #idempotencyKey .~ fixtureRunKey key
                  budgeted = withKey "bounded-example"
                  disabled = withKey "disabled-example"
                  denied = withKey "deny-read-example"
                  deniedPath = withKey "deny-path-example"
                  publicStatus job =
                    Status.deriveRunStatus store declaration.name (runJobWorkflowId job) >>= \case
                      Right (Just view) -> pure view
                      other -> assertFailure (show other)
              acquiredBefore <- Evidence.acquisitions source
              readsBefore <- Evidence.blobCalls source
              Evidence.driveWorker "disabled" database source disabled
              Evidence.acquisitions source >>= (@?= acquiredBefore)
              Evidence.blobCalls source >>= (@?= readsBefore)
              disabledView <- publicStatus disabled
              disabledView.lifecycle @?= Status.Failed
              fmap (.reason) disabledView.failure @?= Just "repository-evidence-authority-denied"
              Evidence.driveWorker "deny-read" database source denied
              Evidence.blobCalls source >>= (@?= (readsBefore + 1))
              Evidence.driveWorker "denied-path" database source deniedPath
              Evidence.blobCalls source >>= (@?= (readsBefore + 2))
              deniedPathView <- publicStatus deniedPath
              case deniedPathView.repositoryEvidence of
                Just (Aeson.Object fields) -> do
                  assertBool "refusal contains a stable code" ("path-denied" `Text.isInfixOf` Text.pack (show fields))
                  assertBool "refusal omits the denied path" (not ("reviews/raw" `Text.isInfixOf` Text.pack (show fields)))
                _ -> assertFailure "path refusal did not retain metadata"
              Evidence.driveWorker "budget" database source budgeted
              budgetedView <- publicStatus budgeted
              budgetedView.lifecycle @?= Status.Failed
              fmap (.reason) budgetedView.failure @?= Just "total-bytes-exceeded"
              case budgetedView.repositoryEvidence of
                Just (Aeson.Object fields) -> do
                  Keys.lookup "bytes" fields @?= Just (Aeson.toJSON (9 :: Int))
                  Keys.lookup "files" fields @?= Just (Aeson.toJSON (2 :: Int))
                _ -> assertFailure "budget refusal did not retain metadata"
              let absentStep label = run (lookupStepResult agentRunWorkflowName (runJobWorkflowId budgeted) 0 label) >>= (@?= Nothing)
              mapM_ absentStep ["dispatch-sinks", "deliver-outputs", "record", "complete"],
      testCase "a pack's allowance enrolls a tick once at receipt, and a retry retains the original allowance" do
        withShikigamiFreshDatabase databaseFixture \connStr ->
          withStore (defaultConnectionSettings connStr) \store -> do
            tracer <- noopTracer
            directory <- directoryWith Active
            cron <- parseCronOrFail "* * * * *"
            principal <- either (assertFailure . Text.unpack) pure (mkAgentPrincipal "agent_heartbeat")
            let amount = Resources.Limited . either (error . show) id . parseResourceAmount
                limits = Map.fromList [(Resources.ActiveWork, amount 1), (Resources.ModelAttempts, amount 1), (Resources.Tokens, amount 1000), (Resources.CostMicroUsd, Resources.ExplicitlyUnbounded)]
                -- A fixture pack's answer for every tick: one decision, by lifetime.
                allowing lifetime = const (Just PackAllowance {pack = "fixture", allowance = Right (Just ScheduledAllowance {principal, limits, lifetime})})
                refusing = const (Just PackAllowance {pack = "fixture", allowance = Left "fixture allowance is disabled"})
            let pool = StoreConnection.pool store
                appEnv = AppEnv (defaultConnectionSettings connStr) tracer Nothing Nothing
                declaration = scheduledAgent "heartbeat" "* * * * *" & #behavior .~ Flow (declarationCoordinate "funded-sweep")
                env =
                  (testSchedulerEnv pool (Map.singleton declaration.name cron) SkipMissed Log.silentLogger)
                    { declarations = [declaration],
                      allowances = allowing 240,
                      principalIds = Map.singleton declaration.name (Just (declarationCoordinate "agent_heartbeat")),
                      directory
                    }
                tick settings now = runAppIO appEnv (scheduleFireAction settings now (staleScheduleRow staleDue))
            ensureQueue pool
            tick env aDayLater >>= assertBool "late tick admitted" . either (const False) (maybe False (const True))
            jobs <- readRunJobs pool
            original <- case jobs of [job] -> pure job; _ -> assertFailure (show jobs)
            root <- maybe (assertFailure "the enrolled job has no root") pure original.executionRootId
            state <- runAppIO appEnv (Roots.inspectRoot root) >>= either (assertFailure . show) (either (assertFailure . show) pure)
            state.envelope.cutoff @?= addUTCTime 240 aDayLater
            tick (env {allowances = allowing 480}) (addUTCTime 60 aDayLater) >>= assertBool "retry admitted" . either (const False) (maybe False (const True))
            replayed <- readRunJobs pool
            map (.executionRootId) replayed @?= [Just root]
            retained <- runAppIO appEnv (Roots.inspectRoot root) >>= either (assertFailure . show) (either (assertFailure . show) pure)
            retained.envelope @?= state.envelope
            tick (env {allowances = refusing}) aDayLater >>= assertBool "disabled tick acknowledged as skip" . either (const False) (maybe False (const True))
            readRunJobs pool >>= (@?= [])
            skips <- either (assertFailure . Text.unpack) pure =<< DirectoryStore.listRunSkips pool
            length skips @?= 1,
      testCase "paused schedule commits a trigger skip and enqueues no job" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \kirokuStore -> do
            tracer <- noopTracer
            cron <- parseCronOrFail "* * * * *"
            directory <- directoryWith Paused
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                pool = StoreConnection.pool kirokuStore
                env =
                  (testSchedulerEnv pool (Map.singleton (fixtureAgentName "heartbeat") cron) FireAll Log.silentLogger)
                    { principalIds = Map.singleton (fixtureAgentName "heartbeat") (Just (declarationCoordinate "agent_heartbeat")),
                      directory
                    }
            ensureQueue pool
            fired <- runAppIO appEnv (scheduleFireAction env (atMinute 1) (staleScheduleRow (atMinute 1)))
            assertEqual "durably skipped timer advances" (Right True) (fmap (maybe False (const True)) fired)
            assertEqual "paused schedule enqueues no run" [] =<< readRunJobs pool
            skips <- either (assertFailure . Text.unpack) pure =<< DirectoryStore.listRunSkips pool
            case skips of
              [runSkip] -> do
                assertEqual "agent" (fixtureAgentName "heartbeat") ((.agentName) runSkip)
                assertEqual "principal" (Just "agent_heartbeat") (fmap DirectoryStore.reportedPrincipalClaimText ((.principalId) runSkip))
                assertEqual "trigger boundary" DirectoryStore.TriggerStage ((.stage) runSkip)
                assertEqual "source" "schedule" ((.detail) runSkip)
                assertEqual "same key the run would use" (fixtureRunKey "schedule-run-v2:sha256:fc2f27254279da17338ac783aadd4fde27e2d75c79a9036f16b720a6c60ac4a6") ((.idempotencyKey) runSkip)
              other -> assertFailure ("expected one schedule skip, got " <> show other),
      -- The catch-up policy is a choice of what instant the next timer is armed
      -- from. Before it, a schedule fire always re-armed from the tick that just
      -- fired, so a process that had been down for a day walked forward one
      -- stale minute per pass: 1440 runs with 1440 distinct idempotency keys.
      testCase "waking a day late arms exactly one future run (SkipMissed)" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \kirokuStore -> do
            tracer <- noopTracer
            cron <- parseCronOrFail "* * * * *"
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                pool = StoreConnection.pool kirokuStore
                env = testSchedulerEnv pool (Map.singleton (fixtureAgentName "heartbeat") cron) SkipMissed Log.silentLogger

            ensureQueue pool
            fired <- runAppIO appEnv (scheduleFireAction env aDayLater (staleScheduleRow staleDue))
            assertEqual "the stale tick fired" (Right True) (fmap (maybe False (const True)) fired)

            messages <- readRunJobs pool
            assertEqual
              "waking a day late enqueues exactly the one run it was armed for"
              [fixtureRunKey "schedule-run-v2:sha256:fc2f27254279da17338ac783aadd4fde27e2d75c79a9036f16b720a6c60ac4a6"]
              [(.idempotencyKey) job | job <- messages]

            staleNext <- expectedNext cron staleDue
            skippedNext <- expectedNext cron aDayLater
            stale <- runAppIO appEnv (lookupTimer (scheduleTimerId (fixtureAgentName "heartbeat") staleNext))
            assertEqual "no timer is armed for the next stale minute" (Right Nothing) (fmap (fmap fireAt) stale)
            armed <- runAppIO appEnv (lookupTimer (scheduleTimerId (fixtureAgentName "heartbeat") skippedNext))
            case armed of
              Right (Just TimerRow {fireAt}) ->
                assertBool
                  ("the re-armed tick is in the future: " <> show fireAt <> " vs " <> show aDayLater)
                  (fireAt > aDayLater)
              other -> assertFailure ("expected one timer armed after now, got " <> show (fmap (fmap fireAt) other)),
      testCase "FireAll still arms from the tick that fired" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \kirokuStore -> do
            tracer <- noopTracer
            cron <- parseCronOrFail "* * * * *"
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                pool = StoreConnection.pool kirokuStore
                env = testSchedulerEnv pool (Map.singleton (fixtureAgentName "heartbeat") cron) FireAll Log.silentLogger

            ensureQueue pool
            fired <- runAppIO appEnv (scheduleFireAction env aDayLater (staleScheduleRow staleDue))
            assertEqual "the stale tick fired" (Right True) (fmap (maybe False (const True)) fired)

            staleNext <- expectedNext cron staleDue
            armed <- runAppIO appEnv (lookupTimer (scheduleTimerId (fixtureAgentName "heartbeat") staleNext))
            case armed of
              Right (Just TimerRow {fireAt}) ->
                assertBool
                  ("the re-armed tick is still in the past: " <> show fireAt <> " vs " <> show aDayLater)
                  (fireAt < aDayLater)
              other -> assertFailure ("expected the next stale minute to be armed, got " <> show (fmap (fmap fireAt) other)),
      -- Returning Nothing is how the fire action tells keiro "not fired, leave
      -- the row for requeue". Before this the Left was discarded, so at the
      -- composition point a failed enqueue and "this is not a schedule timer"
      -- were the same answer, and neither said anything.
      testCase "a failed schedule enqueue leaves the timer for requeue" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \_kirokuStore ->
            withUnreachablePool connStr \brokenPool -> do
              tracer <- noopTracer
              cron <- parseCronOrFail "* * * * *"
              (logger, captured) <- capturingLogger
              let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                  env = testSchedulerEnv brokenPool (Map.singleton (fixtureAgentName "heartbeat") cron) SkipMissed logger

              fired <- runAppIO appEnv (scheduleFireAction env aDayLater (staleScheduleRow staleDue))
              assertEqual "a failed enqueue does not report the timer as fired" (Right Nothing) (fmap (fmap (const ())) fired)

              lines' <- readIORef captured
              assertBool
                ("expected scheduler.schedule.enqueue_failed in " <> show lines')
                (any (ByteString.Char8.isInfixOf "\"event\":\"scheduler.schedule.enqueue_failed\"") lines')
              assertBool
                ("expected the agent name in " <> show lines')
                (any (ByteString.Char8.isInfixOf "\"agent\":\"heartbeat\"") lines')

              -- Nothing was enqueued anywhere, so the good pool's queue stays empty.
              skipped <- runAppIO appEnv (lookupTimer (scheduleTimerId (fixtureAgentName "heartbeat") (atMinute 1441)))
              assertEqual "no next tick was armed after the failure" (Right Nothing) (fmap (fmap fireAt) skipped),
      -- Both payloads this runtime writes are kind-guarded, so the old
      -- try-then-fall-through never actually mis-fired an approval. What it did
      -- do was leave a row whose kind nobody claims indistinguishable from one
      -- the approval action declined, and say nothing about either.
      testCase "an unknown timer kind is reported, not silently approved" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \kirokuStore -> do
            tracer <- noopTracer
            (logger, captured) <- capturingLogger
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                env = testSchedulerEnv (StoreConnection.pool kirokuStore) Map.empty SkipMissed logger
                row =
                  (staleScheduleRow staleDue)
                    { payload = Aeson.object ["kind" .= ("shikigami.not-a-timer-kind" :: Text)]
                    }

            fired <- runAppIO appEnv (shikigamiTimerFallback env aDayLater row)
            assertEqual "an unclaimed kind is not fired" (Right Nothing) (fmap (fmap (const ())) fired)

            lines' <- readIORef captured
            assertBool
              ("expected scheduler.timer.unknown_kind in " <> show lines')
              (any (ByteString.Char8.isInfixOf "\"event\":\"scheduler.timer.unknown_kind\"") lines'),
      -- The worker's schedule extraction was a pure mapMaybe, which is why it
      -- could only drop: an agent whose cron did not parse was removed from the
      -- timer loop's map, so it loaded fine, logged nothing, and never fired.
      testCase "an unparseable cron is reported, not dropped" do
        (logger, captured) <- capturingLogger
        schedules <- schedulerSchedules logger LenientManifests [scheduledAgent "good-agent" "* * * * *", scheduledAgent "bad-agent" "not a cron"]
        assertEqual "only the parseable agent is scheduled" [fixtureAgentName "good-agent"] (Map.keys schedules)
        lines' <- readIORef captured
        assertBool
          ("expected scheduler.cron.invalid in " <> show lines')
          (any (ByteString.Char8.isInfixOf "\"event\":\"scheduler.cron.invalid\"") lines')
        assertBool
          ("the line names the offending agent: " <> show lines')
          (any (ByteString.Char8.isInfixOf "\"agent\":\"bad-agent\"") lines'),
      testCase "strict mode refuses to start on an unparseable cron" do
        (logger, captured) <- capturingLogger
        outcome <- try @ExitCode (schedulerSchedules logger StrictManifests [scheduledAgent "bad-agent" "not a cron"])
        case outcome of
          Left code -> assertEqual "refusal exit code" (ExitFailure 1) code
          Right _ -> assertFailure "strict mode must refuse to start on an unparseable cron"
        lines' <- readIORef captured
        assertBool
          ("the offender is reported before the refusal: " <> show lines')
          (any (ByteString.Char8.isInfixOf "\"event\":\"scheduler.cron.invalid\"") lines'),
      testCase "a parseable cron under strict mode still starts" do
        (logger, _captured) <- capturingLogger
        schedules <- schedulerSchedules logger StrictManifests [scheduledAgent "good-agent" "*/5 * * * *"]
        assertEqual "the agent is scheduled" [fixtureAgentName "good-agent"] (Map.keys schedules),
      testCase "an approval-timeout payload still reaches the approval action" do
        (withShikigamiFreshDatabase databaseFixture) \connStr ->
          withStore (defaultConnectionSettings connStr) \kirokuStore -> do
            tracer <- noopTracer
            (logger, captured) <- capturingLogger
            let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                env = testSchedulerEnv (StoreConnection.pool kirokuStore) Map.empty SkipMissed logger
                row =
                  (staleScheduleRow staleDue)
                    { payload =
                        Aeson.object
                          [ "kind" .= Approval.approvalTimeoutKind,
                            "awakeableId" .= ("awk_absent" :: Text)
                          ]
                    }

            -- No such awakeable exists, so the approval action declines. What is
            -- being proved is which action was asked: the schedule dispatch did
            -- not claim the row, and it was not reported as an unknown kind.
            _ <- runAppIO appEnv (shikigamiTimerFallback env aDayLater row)
            lines' <- readIORef captured
            assertBool
              ("an approval payload must not be reported as unknown: " <> show lines')
              (not (any (ByteString.Char8.isInfixOf "scheduler.timer.unknown_kind") lines'))
    ]

-- | A minimal schedule-triggered declaration, for driving cron resolution.
scheduledAgent :: Text -> Text -> AgentDecl
scheduledAgent agentName cron =
  AgentDecl
    { name = fixtureAgentName agentName,
      description = "scheduler spec fixture",
      trigger = Schedule {cron = cronExpressionClaim cron},
      behavior = Flow {name = declarationCoordinate "test-flow"},
      delegates = map fixtureAgentName [],
      delegationBudget = Nothing,
      sanctionedProfile = Nothing,
      capabilityOverlays = [],
      tools = [],
      outputs = [],
      identity = Nothing,
      memory = defaultMemoryPolicy,
      enabled = agentEnablement (True),
      expertise = [],
      execution = Nothing,
      repositoryEvidence = Nothing,
      validatedCommit = Nothing,
      harness = Nothing,
      decisionModels = [],
      routing = Nothing
    }

-- | A 'SchedulerEnv' with the two fields every case below varies made explicit.
testSchedulerEnv :: Pool.Pool -> Map.Map AgentName CronSchedule -> CatchUpPolicy -> Log.Logger -> SchedulerEnv
testSchedulerEnv pool schedules catchUpPolicy logger =
  SchedulerEnv {pool, schedules, declarations = [], allowances = noScheduleIntake, principalIds = Map.empty, directory = disabledDirectoryHandle, catchUpPolicy, logger}

directoryWith :: Lifecycle -> IO DirectoryHandle
directoryWith lifecycle = do
  directory <-
    newDirectoryHandle
      (staticDirectorySource [PrincipalRecord {principalId = declarationCoordinate ("agent_heartbeat"), handle = declarationCoordinate ("heartbeat"), lifecycle}])
  refreshDirectory directory >>= \case
    Left problem -> assertFailure (Text.unpack problem)
    Right () -> pure directory

-- | The minute the stale timer below was armed for: 2026-06-20T00:01:00Z.
staleDue :: UTCTime
staleDue = atMinute 1

-- | Twenty-four hours after 'staleDue', standing in for a process that was down
-- for a day and has just claimed the one timer it left behind.
aDayLater :: UTCTime
aDayLater = addUTCTime (24 * 60 * 60) staleDue

-- | The row keiro hands a fire action when it claims a due schedule timer.
staleScheduleRow :: UTCTime -> TimerRow
staleScheduleRow dueAt =
  TimerRow
    { timerId = scheduleTimerId (fixtureAgentName "heartbeat") dueAt,
      processManagerName = "shikigami.scheduler",
      correlationId = "heartbeat",
      fireAt = dueAt,
      payload = scheduleTimerPayload (fixtureAgentName "heartbeat") dueAt,
      status = Firing,
      attempts = 1,
      firedEventId = Nothing,
      traceContext = Nothing
    }

expectedNext :: CronSchedule -> UTCTime -> IO UTCTime
expectedNext cron from =
  maybe (assertFailure ("no next tick after " <> show from)) pure (nextDue cron from)

-- | A pool that cannot reach a database, for driving the enqueue-failure path.
--
-- libpq takes the last occurrence of a parameter, so appending a database name
-- that was never created turns the ephemeral server's own connection string into
-- one that cannot connect. This is a bare 'Pool.Pool' rather than a kioku store
-- because opening a store connects eagerly, and the point here is a pool whose
-- first use is its first failure — which is exactly what 'enqueueScheduledRun'
-- takes.
withUnreachablePool :: Text -> (Pool.Pool -> IO a) -> IO a
withUnreachablePool connStr =
  bracket
    ( Pool.acquire $
        Pool.Config.settings
          [ Pool.Config.staticConnectionSettings
              (fromString (Text.unpack (connStr <> " dbname=shikigami_no_such_database"))),
            Pool.Config.size 1,
            Pool.Config.acquisitionTimeout 5
          ]
    )
    Pool.release

-- | A logger that keeps every line it is given, so a case can assert on the
-- structured event rather than on a side effect the event happens to accompany.
capturingLogger :: IO (Log.Logger, IORef [ByteString])
capturingLogger = do
  captured <- newIORef []
  pure
    ( Log.Logger
        { Log.minLevel = Log.Debug,
          Log.sink = \line -> modifyIORef' captured (<> [line])
        },
      captured
    )

parseCronOrFail :: Text -> IO CronSchedule
parseCronOrFail expr =
  case parseCron expr of
    Right cron -> pure cron
    Left err -> assertFailure ("parse failed: " <> show err)

ensureQueue :: Pool.Pool -> IO ()
ensureQueue pool =
  ensureRunQueue pool >>= \case
    Left err -> assertFailure ("run-job queue reconciliation failed: " <> show err)
    Right () -> pure ()

readRunJobs :: Pool.Pool -> IO [RunJob]
readRunJobs pool = do
  result <-
    Pool.use pool $
      readMessage
        ReadMessage
          { queueName = runQueueName,
            delay = 30,
            batchSize = Just 10,
            conditional = Nothing
          }
  case result of
    Left err -> assertFailure ("readMessage failed: " <> show err)
    Right messages ->
      traverse
        (either (assertFailure . show) pure . RunJobs.decodeRunJob)
        [payload | Message {body = MessageBody payload} <- Vector.toList messages]

atMinute :: Integer -> UTCTime
atMinute minute =
  UTCTime (fromGregorian 2026 6 20) (secondsToDiffTime (minute * 60))

atSecond :: Integer -> UTCTime
atSecond second =
  UTCTime (fromGregorian 2026 6 20) (secondsToDiffTime second)

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

fixtureRunKey :: Text -> RunKey
fixtureRunKey = either (error . show) id . parseRunKey

limited :: Integer -> Resources.Limit
limited = Resources.Limited . either (error . show) id . parseResourceAmount
