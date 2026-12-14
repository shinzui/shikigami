-- | A durable Skill calling an approved remote MCP observation (plan 142, M3).
-- The run goes through the ordinary agent workflow and execution driver: the
-- remote provider is acquired for the menu and again for the accepted tool
-- operation, an accepted result replays with the endpoint offline, and pending
-- tool work reacquires only its exact binding under fresh authority.
module Shikigami.RemoteMcpWorkflowSpec (tests) where

import Baikai.Content (AssistantContent (AssistantToolCall), ToolCall (..), emptyToolCall)
import Baikai.Context qualified as Context
import Baikai.Message (Message (ToolResultMessage))
import Baikai.Provider.Registry (newProviderRegistryFrom)
import Baikai.Provider.Registry qualified as Provider
import Baikai.StopReason (StopReason (ToolUse))
import Baikai.Stream (liftCompleteToStream)
import Control.Lens ((&), (.~))
import Data.Aeson (Value, object, (.=))
import Data.Generics.Labels ()
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Vector qualified as V
import Effectful (Eff)
import Keiro.Workflow (WorkflowId (..), WorkflowOutcome (..))
import Keiro.Workflow.Child (runChildWorkflow)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Shikigami.Agent.Decl (Behavior (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.RunJob (RunJob, runJobWorkflowId)
import Shikigami.Agent.Workflow (AgentRunDeps (..), defaultAgentRunHooks, executionRuntime, runAgentRunWorkflow)
import Shikigami.AgentWorkflowSpec (capabilityDecl, capabilityJob, isCompleted, overlayIdentity, testDepsWithAgents)
import Shikigami.App (AppEffects, AppEnv (..), noopTracer, runAppIO)
import Shikigami.Authority (Action (UseCapability), Authority, AuthorityFailure (PolicyDenied), CapabilityOperation (..), DecisionSource (DecidedByFixture), allowAllForTests, authority)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.Behavior.StubProvider (stubApiProvider)
import Shikigami.Capability.Catalog qualified as CapabilityCatalog
import Shikigami.Capability.Mcp (RemoteMcpBinding (..), RemoteMcpLimits (..), mcpCapabilityId, mkMcpToolName)
import Shikigami.Capability.Mcp.Local (mcpToolProvider)
import Shikigami.Capability.Mcp.Provider (McpHost (..))
import Shikigami.Capability.Mcp.Remote (RemoteMcpHost (..), environmentCredentials, remoteMcpToolProvider)
import Shikigami.Capability.Provider qualified as CapabilityProvider
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Driver qualified as Driver
import Shikigami.Execution.Executor qualified as Executor
import Shikigami.Execution.Resources (AttemptRequest (..))
import Shikigami.Execution.SelectionRuntime (assignmentIdFor)
import Shikigami.Execution.Store qualified as Durable
import Shikigami.Execution.Transcript qualified as Replay
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as DriverGenerated
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.McpHttpFixture
import Shikigami.McpStdioFixture (StdioEra (..), StdioFixture (..), fixtureMessages, messageMethod, withStdioFixture)
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Record (memoryRecord, unspecifiedTier)
import Shikigami.RemoteMcpSpec (echoBinding, echoServer)
import Shikigami.RunEvidence.Catalog qualified as ExecutionCatalog
import Shikigami.Trigger.Enqueue qualified as Enqueue
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase)

tests :: DatabaseFixture -> TestTree
tests databaseFixture =
  testGroup
    "remote MCP durable Skill"
    [ testCase "a durable Skill calls a remote observation once and replays the accepted result offline" do
        withRemoteSkill databaseFixture "remote-mcp-replay" \harness -> do
          (completed, terminal) <- withMcpFixture (echoServer Nothing) \fixture -> do
            let deps = harness.depsFor allowAllForTests (echoBinding fixture.url)
            parent <- runAgentRunWorkflow deps harness.job
            assertEqual "the parent releases its advance" (Right Suspended) parent
            completed <- finished . fst =<< driveExecution harness.appEnv (const (executionRuntime deps)) harness.execution 20
            assertEqual ("the durable remote run succeeds: " <> show completed) Replay.Succeeded completed.phase
            terminal <- runAgentRunWorkflow deps harness.job
            assertBool (show terminal) (isCompleted terminal)
            seen <- fixture.requests
            assertEqual
              "the server received exactly one native call with the model's arguments"
              [(Just "echo", Just (object ["text" .= ("durable" :: Text)]))]
              [(request.target, request.arguments) | request <- seen, request.method == "tools/call"]
            pure (completed, terminal)
          acquiredOnline <- readIORef harness.acquisitions
          assertBool "the menu and the accepted call each leased the provider" (acquiredOnline >= 2)
          observations <- readIORef harness.observations
          assertBool ("the structured result reached the next turn: " <> show observations) (any ("durable" `Text.isInfixOf`) observations)
          turns <- readIORef harness.turns
          -- The endpoint is gone. A replay must read the accepted result
          -- without acquiring the provider or calling the model again.
          let offline = harness.depsFor allowAllForTests (echoBinding "http://127.0.0.1:9/mcp")
          replayed <- run harness.appEnv (runChildWorkflow (shikigamiWorkflowRunOptions harness.appEnv) DriverGenerated.workflowName (Replay.executionWorkflowId harness.execution) (Driver.executionWorkflow (executionRuntime offline) Nothing))
          assertEqual "the execution child replays its completed result" (Completed completed) replayed
          again <- runAgentRunWorkflow offline harness.job
          assertEqual "the parent replays the same terminal" (show terminal) (show again)
          readIORef harness.acquisitions >>= assertEqual "replay acquires no provider" acquiredOnline
          readIORef harness.turns >>= assertEqual "replay calls no model" turns,
      testCase "pending tool work refuses a changed binding without calling the server" do
        withRemoteSkill databaseFixture "remote-mcp-rebind" \harness ->
          withMcpFixture (echoServer Nothing) \fixture -> do
            let approved = echoBinding fixture.url
                changed = approved {limits = approved.limits {requestSeconds = approved.limits.requestSeconds + 1}}
                admitted = harness.depsFor allowAllForTests approved
                rebound = harness.depsFor allowAllForTests changed
            runAgentRunWorkflow admitted harness.job >>= assertEqual "the parent releases its advance" (Right Suspended)
            (driven, toolSteps) <- driveExecution harness.appEnv (\tool -> executionRuntime (if tool then rebound else admitted)) harness.execution 20
            result <- finished driven
            assertEqual "the accepted tool operation was reached once" 1 toolSteps
            assertEqual ("a changed binding fails the run: " <> show result) (Replay.Failed, Just (Replay.ExecutionPolicyRefused "accepted operation refused further execution")) (result.phase, result.failure)
            calls <- toolCalls fixture
            assertEqual "the server received no call" [] calls,
      testCase "pending tool work rechecks authority and a revoked grant sends no call" do
        withRemoteSkill databaseFixture "remote-mcp-revoked" \harness ->
          withMcpFixture (echoServer Nothing) \fixture -> do
            denials <- newIORef (0 :: Int)
            let binding = echoBinding fixture.url
                admitted = harness.depsFor allowAllForTests binding
                revoked = harness.depsFor (denyInvoke denials) binding
            runAgentRunWorkflow admitted harness.job >>= assertEqual "the parent releases its advance" (Right Suspended)
            (driven, toolSteps) <- driveExecution harness.appEnv (\tool -> executionRuntime (if tool then revoked else admitted)) harness.execution 20
            -- The overlay guard reports a denial as a thrown tool error, which
            -- the durable executor records as an uncertain outcome: each
            -- bounded attempt rechecks authority, then the run parks for its owner.
            case driven of
              Stalled Replay.Unresolved -> pure ()
              other -> assertFailure ("a revoked grant must not complete the tool: " <> show other)
            denied <- readIORef denials
            assertEqual "every tool attempt was decided afresh and denied" toolSteps denied
            assertBool "the accepted tool operation was attempted" (toolSteps >= 1)
            calls <- toolCalls fixture
            assertEqual "the server received no call" [] calls,
      testCase "a durable Skill calls a stdio observation and replays without starting the server" do
        withRemoteSkill databaseFixture "stdio-mcp-replay" \harness ->
          withStdioFixture ModernStdio False \fixture -> do
            let deps = harness.depsWith allowAllForTests \shared -> mcpToolProvider shared fixture.root fixture.binding (either (error . show) id (mkMcpToolName "echo") :| [])
            runAgentRunWorkflow deps harness.job >>= assertEqual "the parent releases its advance" (Right Suspended)
            completed <- finished . fst =<< driveExecution harness.appEnv (const (executionRuntime deps)) harness.execution 20
            assertEqual ("the durable stdio run succeeds: " <> show completed) Replay.Succeeded completed.phase
            terminal <- runAgentRunWorkflow deps harness.job
            assertBool (show terminal) (isCompleted terminal)
            calls <- filter (\message -> messageMethod message == Just "tools/call") <$> fixtureMessages fixture
            assertEqual "the server received exactly one call" 1 (length calls)
            observations <- readIORef harness.observations
            assertBool ("the result reached the next turn: " <> show observations) (any ("durable" `Text.isInfixOf`) observations)
            started <- startedProcesses fixture
            acquiredOnline <- readIORef harness.acquisitions
            turns <- readIORef harness.turns
            -- A replay reads the accepted result; it starts no server.
            replayed <- run harness.appEnv (runChildWorkflow (shikigamiWorkflowRunOptions harness.appEnv) DriverGenerated.workflowName (Replay.executionWorkflowId harness.execution) (Driver.executionWorkflow (executionRuntime deps) Nothing))
            assertEqual "the execution child replays its completed result" (Completed completed) replayed
            again <- runAgentRunWorkflow deps harness.job
            assertEqual "the parent replays the same terminal" (show terminal) (show again)
            startedProcesses fixture >>= assertEqual "replay starts no server process" started
            readIORef harness.acquisitions >>= assertEqual "replay acquires no provider" acquiredOnline
            readIORef harness.turns >>= assertEqual "replay calls no model" turns
    ]

-- | How many times the fixture server started: each start opens with
-- @server/discover@ in the modern era.
startedProcesses :: StdioFixture -> IO Int
startedProcesses fixture = length . filter (\message -> messageMethod message == Just "server/discover") <$> fixtureMessages fixture

data Harness = Harness
  { appEnv :: !AppEnv,
    job :: !RunJob,
    execution :: !Replay.ExecutionId,
    depsFor :: !(Authority -> RemoteMcpBinding -> AgentRunDeps),
    depsWith :: !(Authority -> (McpHost -> CapabilityProvider.CapabilityProvider) -> AgentRunDeps),
    acquisitions :: !(IORef Int),
    turns :: !(IORef Int),
    observations :: !(IORef [Text])
  }

-- | Run one durable Skill fixture against a fresh database. The scripted model
-- asks for the remote observation once and answers after reading its result.
withRemoteSkill :: DatabaseFixture -> Text -> (Harness -> IO ()) -> IO ()
withRemoteSkill databaseFixture label body =
  withShikigamiFreshDatabase databaseFixture \connStr ->
    withStore (defaultConnectionSettings connStr) \store -> do
      tracer <- noopTracer
      acquisitions <- newIORef 0
      turns <- newIORef 0
      observations <- newIORef []
      let handler model ctx options = do
            modifyIORef' turns (+ 1)
            response <- Provider.complete stubApiProvider model ctx options
            let results = [toolResult | ToolResultMessage toolResult <- V.toList (Context.messages ctx)]
            if null results
              then pure (response & #message . #stopReason .~ ToolUse & #message . #content .~ V.singleton (AssistantToolCall (call "call-remote" overlayName (object ["text" .= ("durable" :: Text)]))))
              else do
                modifyIORef' observations (<> [Text.pack (show results)])
                pure response
      -- Durable selection admits only HTTP APIs or the stub API, so the
      -- scripted handler replaces the stub in this run's private registry.
      registry <- newProviderRegistryFrom [stubApiProvider & #complete .~ handler & #stream .~ liftCompleteToStream handler]
      base <- newBehaviorEnv
      (record, _) <- memoryRecord
      let appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
          behaviorEnv = base & #providerRegistry .~ Just registry
          agent = "remote-mcp-skill"
          declaration = capabilityDecl agent (Skill {path = declarationCoordinate "../agents/skills/triage-note"}) [mcpCapabilityId (echoBinding "https://unused.example/mcp").server] (Just overlayIdentity) []
          requested = either (error . show) id (mkMcpToolName "echo") :| []
          depsWith authorizer build =
            let provider = build McpHost {record, tier = unspecifiedTier, agent = either (error . show) id (mkAgentName agent), authority = authorizer}
                counted = provider {CapabilityProvider.acquire = \scope -> modifyIORef' acquisitions (+ 1) >> provider.acquire scope}
                runtime =
                  CapabilityProvider.CapabilityRuntime
                    { CapabilityProvider.catalog = either (error . show) id (CapabilityCatalog.mkCapabilityCatalog [provider.descriptor]),
                      CapabilityProvider.providers = either (error . show) id (CapabilityProvider.mkCapabilityProviderRegistry [counted]),
                      CapabilityProvider.authorize = \_ _ -> Right ()
                    }
             in (testDepsWithAgents appEnv behaviorEnv defaultAgentRunHooks [declaration]) {capabilities = runtime, actionAuthority = authorizer}
          depsFor authorizer binding =
            depsWith authorizer \shared -> remoteMcpToolProvider RemoteMcpHost {record = shared.record, tier = shared.tier, agent = shared.agent, authority = shared.authority, resolver = environmentCredentials} binding requested
          job = capabilityJob agent (label <> ":run")
          execution = Replay.executionIdFor (assignmentIdFor (runJobWorkflowId job).unWorkflowId)
      registered <- runAppIO appEnv ExecutionCatalog.registerProjectionCatalog
      assertBool (show registered) (case registered of Right (Right _) -> True; _ -> False)
      Enqueue.ensureRunQueue store.pool >>= assertEqual "execution queue ready" (Right ())
      body Harness {appEnv, job, execution, depsFor, depsWith, acquisitions, turns, observations}

overlayName :: Text
overlayName = "overlay__mcp-echo__echo"

-- | Every invocation is denied and counted; connecting and discovery stay allowed.
denyInvoke :: IORef Int -> Authority
denyInvoke denials =
  authority DecidedByFixture \principal action -> case action of
    UseCapability InvokeTool {} _ -> modifyIORef' denials (+ 1) >> pure (Left (PolicyDenied "remote grant revoked"))
    _ -> allowAllForTests.decide principal action

toolCalls :: McpFixture -> IO [FixtureRequest]
toolCalls fixture = filter (\request -> request.method == "tools/call") <$> fixture.requests

-- | Where a driven execution stopped, and how many tool attempts it executed.
data Driven
  = Finished Driver.ExecutionDriverResult
  | -- | The execution parked its uncertain operation for its owner.
    Stalled Replay.ExecutionPhase
  deriving stock (Show)

-- | Drive the execution child until it finishes or parks unresolved work,
-- executing each accepted attempt with the runtime chosen for its operation
-- kind (tool or model).
driveExecution :: AppEnv -> (Bool -> Executor.ExecutionRuntime) -> Replay.ExecutionId -> Int -> IO (Driven, Int)
driveExecution app runtimeFor execution = go 0
  where
    go toolSteps remaining
      | remaining <= 0 = assertFailure "execution child exceeded its bounded fixture" >> fail "driver child"
      | otherwise = do
          outcome <- run app (runChildWorkflow (shikigamiWorkflowRunOptions app) DriverGenerated.workflowName (Replay.executionWorkflowId execution) (Driver.executionWorkflow (runtimeFor False) Nothing))
          case outcome of
            Completed value -> pure (Finished value, toolSteps)
            ContinuedAsNew -> go toolSteps (remaining - 1)
            Suspended -> do
              Just (state, binding, operations) <- expectRight =<< run app (Durable.inspectExecution execution)
              if state.phase == Replay.Unresolved
                then pure (Stalled state.phase, toolSteps)
                else do
                  active <- maybe (assertFailure "driver suspended without active work" >> fail "operation") pure state.activeOperation
                  let tool = any (\operation -> operation.specification.operationId == active && operation.specification.kind == Replay.ToolOperation) operations
                  attempts <- expectRight =<< run app (Durable.inspectOperationAttempts active)
                  case filter Attempt.logicalAttempt attempts of
                    [attempt] -> Executor.executeAcceptedAttempt (runtimeFor tool) binding.identity (Attempt.JobReference V1 execution active attempt.request.attemptId) >>= assertEqual "the executor settles its attempt" (Right Executor.ExecutorDone)
                    _ -> assertFailure "driver child has no accepted attempt"
                  go (if tool then toolSteps + 1 else toolSteps) (remaining - 1)
            _ -> assertFailure (show outcome) >> fail "driver child outcome"

finished :: Driven -> IO Driver.ExecutionDriverResult
finished = \case
  Finished result -> pure result
  other -> assertFailure ("the execution did not finish: " <> show other) >> fail "unfinished"

call :: Text -> Text -> Value -> ToolCall
call callId toolName arguments =
  emptyToolCall
    & #id_ .~ callId
    & #name .~ toolName
    & #arguments .~ arguments

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = runAppIO env action >>= expectRight

expectRight :: (Show e) => Either e a -> IO a
expectRight = either (assertFailure . show) pure
