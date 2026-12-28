module Shikigami.AgentRun.HandlerSpec (tests, withRunServer, right) where

import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as LBS
import Data.Generics.Labels ()
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Keiro.PGMQ qualified as Job
import Keiro.Workflow (StepName (..), WorkflowId, WorkflowRunOptions (..), defaultWorkflowRunOptions, patch, runWorkflow, runWorkflowWith, step)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types (statusCode)
import Network.Wai.Handler.Warp (testWithApplication)
import OpenTelemetry.Trace qualified as Trace
import Pgmq qualified
import Relay.Pagination (Connection (..), Direction (..), PageRequest (..), cursorToText)
import Relay.Pagination.Conformance (checkConformance, conformancePassed, defaultConformanceConfig, renderConformanceReport)
import Relay.Pagination.Servant (RelayPageError (..))
import Servant.Health (ProbeVerdict (Healthy))
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Api (AgentApi (..))
import Shikigami.Agent.Catalog (AgentCatalog (..))
import Shikigami.Agent.Decl (Behavior (Playbook, Skill))
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Api
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.Outcome qualified as Outcome
import Shikigami.AgentRun.RequestKey (parseRequestKey)
import Shikigami.AgentRun.Status (deriveRunStatus)
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.Api.Problem (ProblemDetails (..))
import Shikigami.App.Config (AppConfig (..), HttpAuthSettings (..), defaultAppConfig, opaqueSecretText)
import Shikigami.Behavior.Run (BehaviorEnv (..), newBehaviorEnv)
import Shikigami.Client qualified as Client
import Shikigami.CodingAgent.Types (CodingAgentProvider (ClaudeCode), WorkspaceAccess (ReadOnly))
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Directory qualified as Directory
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Coordinate (executionDigest)
import Shikigami.Execution.Identity qualified as Identity
import Shikigami.Execution.Quantity (parseResourceAmount)
import Shikigami.Execution.Resources qualified as R
import Shikigami.Execution.Selection qualified as Selection
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Transcript (RuleResult (..), ValidationDecision (..))
import Shikigami.Execution.Usage qualified as Facts
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport
import Shikigami.Prelude hiding ((.=))
import Shikigami.Repository.Evidence (EvidenceRefusal (EvidenceDisabled))
import Shikigami.Repository.Evidence.Store (RunFence (..), commitAdmission)
import Shikigami.RunJobs qualified as RunJobs
import Shikigami.Server.App (shikigamiApplication)
import Shikigami.Server.Boot (newServerEnvWith)
import Shikigami.Trigger.Enqueue (ensureRunQueue, runQueueName)
import Shikigami.Trigger.Schedule (parseCron)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Value (workspaceCoordinate)
import Test.Tasty
import Test.Tasty.HUnit

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "agent-run HTTP"
    [ testCase "administrative run graph routes are absent from the application listener" $
        withRunServer fixture Directory.disabledDirectoryHandle \_ request ->
          mapM_ (\path -> request "GET" path Aeson.Null >>= (@?= 404) . statusCode . Http.responseStatus) ["/shikigami/runs/natural/graph", "/shikigami/ws"],
      testCase "development anonymous access cannot associate an objective" $
        withRunServer fixture Directory.disabledDirectoryHandle \pool request -> do
          response <- request "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("anonymous-objective" :: Text), "payload" .= Aeson.object [], "objective" .= Aeson.object ["objectiveId" .= ("shikigami_objective_01h455vb4pex5vsknk084sn02q" :: Text), "assignmentId" .= Aeson.object ["value" .= ("worker-a" :: Text)]]])
          assertProblem 400 "invalid_body" response
          metrics <- right =<< Pool.use pool (Pgmq.queueMetrics runQueueName)
          metrics.queueLength @?= 0,
      testCase "only the granted original bearer receives usage through the typed client" $
        withShikigamiFreshDatabase fixture \connection -> withStore (defaultConnectionSettings connection) \store -> do
          _ <- right =<< ensureRunQueue store.pool
          declaration <- loadAgent "../agents/heartbeat.dhall" >>= right
          provider <- Trace.createTracerProvider [] Trace.emptyTracerProviderOptions
          let agent = fixtureAgentName "heartbeat"
              catalog = AgentCatalog (Map.singleton agent declaration) 0
              token = "fixture-authentication-token"
              serve :: Text -> Set.Set (Text, Text) -> (Text -> IO a) -> IO a
              serve caller grants use = do
                let config = defaultAppConfig & #httpAuth .~ AuthBearer (opaqueSecretText token) (declarationCoordinate caller) & #usageGrants .~ grants
                    tracer = Trace.makeTracer provider "usage-test" Trace.tracerOptions
                    env =
                      newServerEnvWith tracer config store.pool Log.silentLogger catalog Directory.disabledDirectoryHandle (pure Healthy) (pure Healthy)
                        & #readRunStatus
                        .~ deriveRunStatus store
                        & #readRunUsage
                        .~ Usage.readAuthorizedUsage store grants
                testWithApplication (pure (shikigamiApplication env)) (\port -> use ("http://127.0.0.1:" <> Text.pack (show port)))
              api = (Client.agentsClient (Client.credentialFor (Just token))).runs agent
              grants = Set.fromList [("owner", "heartbeat"), ("other", "heartbeat")]
              submit url = do
                key <- right (parseRequestKey "usage")
                right =<< Client.callServer url (api.request (AgentRunRequest key (Aeson.object []) Nothing))
              readUsage rid url = do
                RunFound view <- right =<< Client.callServer url (api.show rid)
                pure view.usage
          RunAccepted (accepted, _) <- serve "owner" grants submit
          let rid = accepted.runId
              assignment = assignmentIdFor rid
              member = Facts.Member assignment rid "heartbeat" "fixture" (Just rid) Nothing Nothing Nothing 0 Nothing Nothing True
          serve "owner" grants (readUsage rid) >>= (@?= Just (Usage.aggregate False []))
          right =<< runStoreIO store (runTransaction (Facts.recordMember member))
          serve "owner" grants (readUsage rid) >>= (@?= Just (Usage.aggregate True []))
          base <- newBehaviorEnv
          now <- getCurrentTime
          models <- right (modelCatalog [])
          selection <- right (Selection.resolveExecutionSelection assignment models (Selection.defaultBinding base.model base.options) Nothing Nothing Nothing Nothing Nothing now)
          operation <- right (Identity.parseOperationId "model-operation")
          one <- right (parseResourceAmount 1)
          let dispatchFor chosen observation = do
                attempt <- Identity.newAttemptId
                let request = R.AttemptRequest attempt operation (Map.fromList [(R.ActiveWork, one), (R.ModelAttempts, one)]) R.AdmittedUnknownUsage
                    outcome = Calls.RecordedOutcome Calls.CallTerminal Map.empty [R.Tokens, R.CostMicroUsd] Nothing Nothing Nothing observation
                Calls.NewCall receipt <- right =<< right =<< runStoreIO store (Calls.reserveSelectionCall chosen (Calls.CallLimits Nothing Nothing Nothing Nothing Nothing) request (executionDigest "model") now)
                R.Accepted <- right =<< right =<< runStoreIO store (Calls.finishSelectionCall receipt outcome)
                R.AlreadyAccepted <- right =<< right =<< runStoreIO store (Calls.finishSelectionCall receipt outcome)
                pure ()
              dispatch = dispatchFor selection
              measured count basis amount = Just (Facts.Observation 1 (Just count) (Just 0) (Just 0) (Just 0) Nothing (Just count) (Just (Facts.Charge basis amount [])) Nothing)
          dispatch (measured 100 "reported" 0)
          dispatch (measured 40 "standard-rate" 8)
          dispatch Nothing
          Just summary <- serve "owner" grants (readUsage rid)
          summary.sent @?= Just 3
          summary.total @?= Usage.Measurement (Just 140) 2 3
          map (\cost -> (cost.basis, cost.amount.known)) summary.costs @?= [("reported", Just 0), ("standard-rate", Just 8)]
          let hidden = member {Facts.assignment = assignmentIdFor "hidden", Facts.workflow = "hidden", Facts.parent = Just rid, Facts.covered = False}
          right =<< runStoreIO store (runTransaction (Facts.recordMember hidden))
          dispatchFor (selection & #assignmentId .~ hidden.assignment) (measured 777 "reported" 999)
          serve "owner" grants (readUsage rid) >>= (@?= Just summary)
          forM_ [1 .. 98 :: Int] (const (dispatch Nothing))
          Just full <- serve "owner" grants (readUsage rid)
          full.sent @?= Just 101
          full.total @?= Usage.Measurement (Just 140) 2 101
          RunReplayed (other, _) <- serve "other" grants submit
          other.runId @?= rid
          right =<< Pool.use store.pool (Session.script "UPDATE shikigami.execution_selections SET state = '{}'::jsonb")
          Usage.readAuthorizedUsage store grants "owner" agent (knownWorkflowId rid) >>= (@?= Left Usage.Invalid)
          -- A denied request must not even need the usage tables.
          right =<< Pool.use store.pool (Session.script "DROP TABLE shikigami.usage_members")
          serve "other" grants (readUsage rid) >>= (@?= Nothing)
          serve "owner" Set.empty (readUsage rid) >>= (@?= Nothing)
          serve "owner" (Set.singleton ("owner", "other-agent")) (readUsage rid) >>= (@?= Nothing),
      testCase "HTTP reconciles automatic pre-workflow exhaustion and retains failure after purge" $
        withRunServerStore fixture Directory.disabledDirectoryHandle \store request -> do
          response <- request "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("exhaustion" :: Text), "payload" .= Aeson.object []])
          accepted <- decodeBody response
          forM_ ([1 .. 5] :: [Int]) \_ -> void (right =<< Pool.use store.pool (Pgmq.readMessage (Pgmq.ReadMessage runQueueName 0 (Just 1) Nothing)))
          let runtime = Job.JobRuntime store.pool Nothing
          _ <- right =<< Job.runJobEff runtime (Job.runJobOnce 1 RunJobs.runJob (\_ -> liftIO (assertFailure "exhausted job reached handler")))
          result <- request "GET" ("/agents/heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null
          statusCode (Http.responseStatus result) @?= 200
          view <- right (Aeson.eitherDecode (Http.responseBody result) :: Either String AgentRunStatus)
          view.status @?= "failed"
          fmap (.kind) view.failure @?= Just "dead_lettered"
          fmap (.reason) view.failure @?= Just "max_retries_exceeded"
          _ <- right =<< Job.runJobEff runtime (Job.purgeDlq RunJobs.runJob)
          repeated <- request "GET" ("/agents/heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null
          Http.responseBody repeated @?= Http.responseBody result
          Ledger.lookupRunRequest store.pool (fixtureAgentName "heartbeat") (knownWorkflowId accepted.runId) >>= \case
            Right (Just row) -> row.disposition @?= Ledger.RunDeadLettered
            _ -> assertFailure "terminal receipt was not persisted",
      testCase "corrupt stored run history is a non-retryable typed internal failure" $
        withRunServerStore fixture Directory.disabledDirectoryHandle \store request -> do
          response <- request "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("corrupt-history" :: Text), "payload" .= Aeson.object []])
          accepted <- decodeBody response
          _ <- right =<< runStoreIO store (runWorkflow agentRunWorkflowName (knownWorkflowId accepted.runId) (step (StepName "open-session") (pure (Aeson.object ["private" .= ("MUST_NOT_LEAK" :: Text)]))))
          result <- request "GET" ("/agents/heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null
          assertProblem 500 "internal_error" result
          details <- right (Aeson.eitherDecode (Http.responseBody result) :: Either String ProblemDetails)
          details.retryable @?= False
          assertBool "stored payload is not an HTTP diagnostic" (not ("MUST_NOT_LEAK" `Text.isInfixOf` Text.decodeUtf8 (LBS.toStrict (Http.responseBody result)))),
      testCase "HTTP distinguishes a declined nested gate, an approved exception and missing or corrupt outcomes" $
        withRunServerStore fixture Directory.disabledDirectoryHandle \store request -> do
          declaration <- loadAgent "../agents/heartbeat.dhall" >>= right
          let playbook = declaration & #behavior .~ Playbook "fixture" ClaudeCode ReadOnly Nothing Nothing
              options = defaultWorkflowRunOptions {activePatches = Set.singleton Outcome.outcomePatch}
              terminal = recorded playbook Outcome.PlaybookContract
              skill = declaration & #behavior .~ Skill (declarationCoordinate "fixture") & #validatedCommit .~ Just ["build"]
              validated = recorded skill Outcome.WorkspaceContract
              recorded agent contract key outcome complete = do
                accepted <- decodeBody =<< request "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= (key :: Text), "payload" .= Aeson.object []])
                _ <-
                  right
                    =<< runStoreIO
                      store
                      ( runWorkflowWith options agentRunWorkflowName (knownWorkflowId accepted.runId) do
                          _ <- step (StepName "lookup-agent") (pure (Just agent))
                          when (key /= "lost-marker") do
                            _ <- patch Outcome.outcomePatch
                            void (step (StepName "outcome-contract") (pure contract))
                          forM_ outcome \value -> void (step (StepName "run-outcome") (pure (value :: Aeson.Value)))
                          when complete (step (StepName "complete") (pure ()))
                      )
                let readBack = request "GET" ("/agents/heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null
                firstRead <- readBack
                when (statusCode (Http.responseStatus firstRead) == 200) do
                  secondRead <- readBack
                  Http.responseBody secondRead @?= Http.responseBody firstRead
                pure firstRead
              decode response = right (Aeson.eitherDecode (Http.responseBody response) :: Either String AgentRunStatus)
              stopped = Just (toJSON (Outcome.playbookOutcome (Just Outcome.Work) (Just "repo.review") 0 0))
          declined <- terminal "declined" stopped False >>= decode
          declined.status @?= "failed"
          fmap (.kind) declined.failure @?= Just "task_failed"
          declined.outcome @?= Just (RunOutcomeView 1 "playbook" (Just "work") (Just "repo.review") 0 0 Nothing)
          environment <- terminal "environment" (Just (toJSON (Outcome.playbookOutcome (Just Outcome.Environment) Nothing 0 0))) False >>= decode
          environment.status @?= "failed"
          fmap (.kind) environment.failure @?= Just "task_failed"
          environment.outcome @?= Just (RunOutcomeView 1 "playbook" (Just "environment") Nothing 0 0 Nothing)
          approved <- terminal "approved" (Just (toJSON (Outcome.playbookOutcome Nothing Nothing 0 1))) True >>= decode
          approved.status @?= "succeeded"
          fmap (.overriddenGates) approved.outcome @?= Just 1
          missing <- terminal "missing" Nothing True >>= decode
          fmap (.kind) missing.failure @?= Just "outcome_missing"
          let sha = Text.replicate 40
              oid = Just . workspaceCoordinate . sha
              decision = ValidationDecision "mori://fixture/repo" (sha "a") 4 (oid "b") (oid "a") (oid "c") [RuleResult "build" (Just 1) False]
              passing = decision & #checks .~ [RuleResult "build" (Just 0) True]
              facts ok evidence = Just (toJSON (Outcome.workspaceOutcome ok evidence))
          exhausted <- validated "exhausted" (facts False decision) False >>= decode
          fmap (.kind) exhausted.failure @?= Just "task_failed"
          (exhausted.outcome >>= (.workspace)) @?= Just (ValidationView "mori://fixture/repo" (sha "a") (Just (sha "b")) (Just (sha "a")) (Just (sha "c")) [ValidationCheckView "build" (Just 1) False])
          repaired <- validated "repaired" (facts True passing) True >>= decode
          repaired.status @?= "succeeded"
          fmap (.mode) repaired.outcome @?= Just "validated_commit"
          absent <- validated "lost-marker" Nothing True >>= decode
          fmap (.kind) absent.failure @?= Just "outcome_missing"
          validated "false-success" (facts True decision) True >>= assertProblem 500 "internal_error"
          validated "wrong-mode" stopped False >>= assertProblem 500 "internal_error"
          terminal "corrupt" (Just Aeson.Null) True >>= assertProblem 500 "internal_error"
          terminal "contradictory" stopped True >>= assertProblem 500 "internal_error",
      testCase "HTTP completion without a successful complete step is failed" $
        withRunServerStore fixture Directory.disabledDirectoryHandle \store request -> do
          response <- request "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("terminal" :: Text), "payload" .= Aeson.object []])
          accepted <- decodeBody response
          _ <- right =<< runStoreIO store (runWorkflow agentRunWorkflowName (knownWorkflowId accepted.runId) (pure ()))
          result <- request "GET" ("/agents/heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null
          statusCode (Http.responseStatus result) @?= 200
          view <- right (Aeson.eitherDecode (Http.responseBody result) :: Either String AgentRunStatus)
          view.status @?= "failed"
          fmap (.kind) view.failure @?= Just "behavior_failed",
      testCase "RepositoryEvidence admission refusal is visible only under the addressed agent" $
        withRunServerStore fixture Directory.disabledDirectoryHandle \store request -> do
          let body = Aeson.object ["idempotencyKey" .= ("evidence-refusal" :: Text), "payload" .= Aeson.object []]
          accepted <- decodeBody =<< request "POST" "/agents/heartbeat/runs" body
          repeated <- decodeBody =<< request "POST" "/agents/heartbeat/runs" body
          repeated.runId @?= accepted.runId
          let runId = knownWorkflowId accepted.runId
              fence = RunFence agentRunWorkflowName runId 0 Nothing
          _ <-
            right
              =<< runStoreIO
                store
                ( runWorkflow agentRunWorkflowName runId do
                    step (StepName "test-start") (pure ())
                    step (StepName "repository-evidence-admission") (liftIO (commitAdmission store.pool fence "addressed-evidence-refusal" (Left EvidenceDisabled)))
                )
          response <- request "GET" ("/agents/heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null
          statusCode (Http.responseStatus response) @?= 200
          view <- right (Aeson.eitherDecode (Http.responseBody response) :: Either String AgentRunStatus)
          fmap (.reason) view.failure @?= Just "repository-evidence-disabled"
          view.sessionId @?= Nothing
          case view.repositoryEvidence of
            Just (RepositoryEvidenceView payload) ->
              payload @?= Aeson.object ["admissionRefusal" .= ("repository-evidence-disabled" :: Text), "files" .= (0 :: Int), "bytes" .= (0 :: Int), "reads" .= ([] :: [Text])]
            Nothing -> assertFailure "evidence refusal missing"
          request "GET" ("/agents/disabled-heartbeat/runs/" <> Text.unpack accepted.runId) Aeson.Null >>= assertProblem 404 "run_not_found",
      testCase "accepted status, cross-agent guard and run history paginate without gaps" $
        withRunServer fixture Directory.disabledDirectoryHandle \_ request -> do
          let payload key = Aeson.object ["idempotencyKey" .= key, "payload" .= Aeson.object []]
          accepted <- forM ([1 .. 7] :: [Int]) \index -> do
            response <- request "POST" "/agents/heartbeat/runs" (payload ("history-" <> Text.pack (show index)))
            decodeBody response
          let latest = last accepted
          response <- request "GET" ("/agents/heartbeat/runs/" <> Text.unpack latest.runId) Aeson.Null
          statusCode (Http.responseStatus response) @?= 200
          view <- right (Aeson.eitherDecode (Http.responseBody response) :: Either String AgentRunStatus)
          view.status @?= "accepted"
          view.acceptedAt @?= Just latest.acceptedAt
          view.failure @?= Nothing
          request "GET" ("/agents/disabled-heartbeat/runs/" <> Text.unpack latest.runId) Aeson.Null >>= assertProblem 404 "run_not_found"
          request "GET" "/agents/heartbeat/runs/no-such-run" Aeson.Null >>= assertProblem 404 "run_not_found"
          request "GET" "/agents/absent/runs" Aeson.Null >>= assertProblem 404 "agent_not_found"
          request "GET" "/agents/absent/runs/any-run" Aeson.Null >>= assertProblem 404 "agent_not_found"
          request "GET" "/agents/heartbeat/runs?first=0" Aeson.Null >>= assertPageError "invalid_page_size"
          request "GET" "/agents/heartbeat/runs?after=e30" Aeson.Null >>= assertPageError "invalid_cursor"
          let fetch page = do
                let size = show page.pageSize
                    suffix = maybe "" (("&" <>) . ((if page.direction == Forward then "after=" else "before=") <>) . Text.unpack . cursorToText) page.cursor
                    query = (if page.direction == Forward then "?first=" else "?last=") <> size <> suffix
                response <- request "GET" ("/agents/heartbeat/runs" <> query) Aeson.Null
                connection <- right (Aeson.eitherDecode (Http.responseBody response) :: Either String (Connection RunRequestView))
                pure (fmap (.runId) connection)
          report <- checkConformance (defaultConformanceConfig 3) id fetch (fmap (.runId) (reverse accepted))
          assertBool (Text.unpack (renderConformanceReport report)) (conformancePassed report),
      testCase "accept and replay return one resource and one message; conflict is typed" $
        withRunServer fixture Directory.disabledDirectoryHandle \pool post -> do
          let body = Aeson.object ["idempotencyKey" .= ("http-1" :: Text), "payload" .= Aeson.object []]
          first <- post "POST" "/agents/heartbeat/runs" body
          statusCode (Http.responseStatus first) @?= 202
          accepted <- decodeBody first
          accepted.runId @?= "114ab443-f469-59bb-a640-56502b5ae5bf"
          lookup "Location" (Http.responseHeaders first) @?= Just "/agents/heartbeat/runs/114ab443-f469-59bb-a640-56502b5ae5bf"
          repeated <- post "POST" "/agents/heartbeat/runs" body
          statusCode (Http.responseStatus repeated) @?= 200
          Http.responseBody repeated @?= Http.responseBody first
          conflict <- post "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("http-1" :: Text), "payload" .= Aeson.object ["changed" .= True]])
          assertProblem 409 "idempotency_key_conflict" conflict
          metrics <- right =<< Pool.use pool (Pgmq.queueMetrics runQueueName)
          metrics.queueLength @?= 1,
      testCase "unknown, disabled, malformed and oversized requests use problem details" $
        withRunServer fixture Directory.disabledDirectoryHandle \_ post -> do
          let valid = Aeson.object ["idempotencyKey" .= ("invalids" :: Text), "payload" .= Aeson.object []]
          post "POST" "/agents/absent/runs" valid >>= assertProblem 404 "agent_not_found"
          post "POST" "/agents/disabled-heartbeat/runs" valid >>= assertProblem 409 "agent_not_runnable"
          forM_ [Aeson.object [], Aeson.object ["idempotencyKey" .= ("key" :: Text), "payload" .= ([] :: [Text])], Aeson.object ["idempotencyKey" .= Text.replicate 201 "k", "payload" .= Aeson.object []]] \invalid ->
            post "POST" "/agents/heartbeat/runs" invalid >>= assertProblem 400 "invalid_body"
          post "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("large" :: Text), "payload" .= Aeson.object ["value" .= Text.replicate 70000 "x"]]) >>= assertProblem 413 "payload_too_large",
      testCase "a store failure is a 503 and rolls back acceptance" $
        withRunServer fixture Directory.disabledDirectoryHandle \pool post -> do
          _ <- right =<< Pool.use pool (Session.script "DROP TABLE shikigami.agent_run_requests")
          post "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("store-down" :: Text), "payload" .= Aeson.object []]) >>= assertProblem 503 "unavailable",
      testCase "paused identities cannot request runs" do
        directory <- Directory.newDirectoryHandle (Directory.staticDirectorySource [Directory.PrincipalRecord (declarationCoordinate ("agent_heartbeat")) (declarationCoordinate ("heartbeat")) Directory.Paused])
        _ <- Directory.refreshDirectory directory
        withRunServer fixture directory \_ post ->
          post "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("paused" :: Text), "payload" .= Aeson.object []]) >>= assertProblem 409 "agent_not_runnable",
      testCase "unavailable directory refuses with a retryable service problem" do
        directory <- Directory.newDirectoryHandle (pure (Left "offline"))
        withRunServer fixture directory \_ post ->
          post "POST" "/agents/heartbeat/runs" (Aeson.object ["idempotencyKey" .= ("offline" :: Text), "payload" .= Aeson.object []]) >>= assertProblem 503 "unavailable"
    ]

decodeBody :: Http.Response LBS.ByteString -> IO AgentRunAccepted
decodeBody = right . Aeson.eitherDecode . Http.responseBody

assertProblem :: Int -> Text -> Http.Response LBS.ByteString -> IO ()
assertProblem status code response = do
  statusCode (Http.responseStatus response) @?= status
  lookup "Content-Type" (Http.responseHeaders response) @?= Just "application/problem+json"
  problem <- right (Aeson.eitherDecode (Http.responseBody response) :: Either String ProblemDetails)
  problem.code @?= code

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure

withRunServer :: DatabaseFixture -> Directory.DirectoryHandle -> (Pool.Pool -> (String -> String -> Aeson.Value -> IO (Http.Response LBS.ByteString)) -> IO a) -> IO a
withRunServer fixture directory body = withRunServerStore fixture directory (\store -> body store.pool)

withRunServerStore :: DatabaseFixture -> Directory.DirectoryHandle -> (KirokuStore -> (String -> String -> Aeson.Value -> IO (Http.Response LBS.ByteString)) -> IO a) -> IO a
withRunServerStore fixture directory body =
  withShikigamiFreshDatabase fixture \connection -> withStore (defaultConnectionSettings connection) \store -> do
    _ <- right =<< ensureRunQueue store.pool
    declaration <- loadAgent "../agents/heartbeat.dhall" >>= right
    let catalog = AgentCatalog (Map.fromList [(fixtureAgentName "heartbeat", declaration), (fixtureAgentName "disabled-heartbeat", declaration & #name .~ fixtureAgentName "disabled-heartbeat" & #enabled .~ AgentDisabled)]) 0
    provider <- Trace.createTracerProvider [] Trace.emptyTracerProviderOptions
    let tracer = Trace.makeTracer provider "run-test" Trace.tracerOptions
        env = newServerEnvWith tracer defaultAppConfig store.pool Log.silentLogger catalog directory (pure Healthy) (pure Healthy) & #readRunStatus .~ deriveRunStatus store
    testWithApplication (pure (shikigamiApplication env)) \port -> do
      manager <- Http.newManager Http.defaultManagerSettings
      body store \method path value -> do
        request <- Http.parseRequest ("http://127.0.0.1:" <> show port <> path)
        Http.httpLbs request {Http.method = Text.encodeUtf8 (Text.pack method), Http.requestHeaders = [("Content-Type", "application/json")], Http.requestBody = Http.RequestBodyLBS (Aeson.encode value)} manager

assertPageError :: Text -> Http.Response LBS.ByteString -> IO ()
assertPageError expected response = do
  statusCode (Http.responseStatus response) @?= 400
  error <- right (Aeson.eitherDecode (Http.responseBody response) :: Either String RelayPageError)
  error.code @?= expected
  error.retryable @?= False

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName
