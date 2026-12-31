module Shikigami.ExecutionSelectionWorkflowSpec (tests, driveExecutionChild) where

import Baikai.Api (Api (Custom, OpenAIResponses))
import Baikai.Content qualified as Content
import Baikai.Context (systemUser)
import Baikai.Cost qualified as Cost
import Baikai.Evidence qualified as Evidence
import Baikai.Model qualified as Model
import Baikai.Models.Generated (allModels)
import Baikai.Options qualified as Options
import Baikai.Response (Response (..), responseError)
import Baikai.StopReason (StopReason (ToolUse))
import Baikai.ThinkingLevel (ThinkingLevel (ThinkingHigh, ThinkingLow, ThinkingMedium))
import Baikai.Usage qualified as Tokens
import Contravariant.Extras (contrazip2)
import Control.Concurrent.Async (concurrently)
import Control.Exception (bracket_)
import Control.Monad (when)
import Data.Aeson (Value, eitherDecode, encode, object, toJSON, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as Lazy
import Data.Generics.Labels ()
import Data.IORef
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as AliasText
import Data.Text qualified as AssignmentText
import Data.Text qualified as ClaimText
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TextEncoding
import Data.Time (UTCTime, addUTCTime, getCurrentTime)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID4
import Data.Vector qualified as Vector
import Effectful (Eff)
import Effectful.Dispatch.Static (unsafeEff_)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Sessions
import Keiro.Outbox (listOutbox)
import Keiro.Workflow (StepName (..), WorkflowId, WorkflowOutcome (..), loadStepIndex, unWorkflowId)
import Keiro.Workflow.Awakeable (AwakeableId (..))
import Keiro.Workflow.Awakeable.Schema (AwakeableRow (..), lookupAwakeable, registerAwakeableTx)
import Keiro.Workflow.Awakeable.Schema qualified as Awakeable
import Keiro.Workflow.Child (runChildWorkflow)
import Kioku.Id (genSessionId)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Transaction (runTransaction)
import Network.HTTP.Types (status200, status500)
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp (testWithApplication)
import Shikigami.Agent.Approval (ApprovalDecision (..), approvalWorkflowId, resolveApproval)
import Shikigami.Agent.Approval.LocalInbox qualified as Inbox
import Shikigami.Agent.Approval.Workflow qualified as Approval
import Shikigami.Agent.Conversation qualified as Conversation
import Shikigami.Agent.Conversation.Channel (InboundMessage (..))
import Shikigami.Agent.Conversation.Lane qualified as Lane
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.Decl qualified as ConversationDecl
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity)
import Shikigami.Agent.RunJob (runJobWorkflowId)
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.AgentRun.Explanation qualified as Explain
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.App (AppEffects, AppEnv (..), noopTracer, runAppIO)
import Shikigami.Approval.Review qualified as Review
import Shikigami.Authority (allowAllForTests, recordedIn)
import Shikigami.Behavior.Provider.Coordinate qualified as Coordinate
import Shikigami.Behavior.Run (BehaviorEnv (..), completeBehaviorRequest, newBehaviorEnv)
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Capability.Overlay (emptyResolvedCapabilitySet)
import Shikigami.Decision.Contract (ModelDescriptor (..))
import Shikigami.Decision.ModelAlias qualified as Alias
import Shikigami.Decision.ModelCatalog
import Shikigami.Duration (parseDuration)
import Shikigami.Execution.AssignmentKey (AssignmentKey, parseAssignmentKey)
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Claim qualified as Claim
import Shikigami.Execution.Coordinate qualified as ExecutionValue
import Shikigami.Execution.Counter (AttemptCount, AttemptLimit, noAttempts, parseAttemptCount, parseAttemptLimit)
import Shikigami.Execution.Driver qualified as Driver
import Shikigami.Execution.Executor qualified as Executor
import Shikigami.Execution.Foreground (driveExecutionForeground)
import Shikigami.Execution.Identity
import Shikigami.Execution.Policy (ModelOperationInput (..), selectContextView)
import Shikigami.Execution.Policy.Types (RecoveryClass (RepeatableObservation), defaultHarnessPolicy)
import Shikigami.Execution.Policy.Types qualified as Harness
import Shikigami.Execution.Quantity (ResourceAmount, parseResourceAmount)
import Shikigami.Execution.Request
import Shikigami.Execution.Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.Selection
import Shikigami.Execution.SelectionRuntime
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Store qualified as Durable
import Shikigami.Execution.Transcript qualified as Replay
import Shikigami.Execution.Usage qualified as Facts
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as DriverGenerated
import Shikigami.ExecutionTranscriptSpec qualified as Transcript
import Shikigami.Fixture.Conversation (fixtureChannels, fixtureEventType)
import Shikigami.Fixture.ExamplePack (exampleFlowRegistry, fixtureDecisionServices)
import Shikigami.Fixture.ExecutionIdentity (fixtureAttemptId, fixtureOperationId, fixtureRootId)
import Shikigami.Fixture.Outputs (unreachableOutputs)
import Shikigami.Fixture.RawOutput (danwaConversationKind)
import Shikigami.Flow.Decision qualified as Decision
import Shikigami.Flow.Routing qualified as Routing
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Log qualified as Log
import Shikigami.Log.Correlation (runCorrelationId)
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Prelude ((&), (.~))
import Shikigami.RouterWorkflowSpec qualified as Fixture
import Shikigami.RunEvidence.Catalog qualified as Catalog
import Shikigami.Sink.GrantStore (GrantSource (StaticGrants))
import Shikigami.StateRevision (StateRevision, parseRevision)
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import Shikumi.Tool (mkDynTool, mkRegistry)
import Shikumi.Tool.Output qualified as ToolOutput
import System.Directory (createDirectory, getTemporaryDirectory, removeDirectoryRecursive)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "ExecutionSelectionWorkflow"
    [ testCase "only measured categories and explicit cost sources contribute to usage" do
        let available = Tokens.UsageAvailability Set.empty False Set.empty
            free = Cost.zeroCost {Cost.basis = Cost.providerReportedBasis}
            observed = Tokens.zeroUsage {Tokens.availability = Just available, Tokens.cost = free}
            measured =
              observed
                { Tokens.inputTokens = 5,
                  Tokens.outputTokens = 4,
                  Tokens.reasoningTokens = Just 2,
                  Tokens.cacheReadTokens = 3,
                  Tokens.cacheWriteTokens = 1,
                  Tokens.totalTokens = 13
                }
            inspect u = Facts.measure u Nothing
        (inspect Tokens.zeroUsage).total @?= Nothing
        (inspect Tokens.zeroUsage).charge @?= Nothing
        (inspect observed).total @?= Just 0
        (inspect observed).charge @?= Just (Facts.Charge "reported" 0 [])
        inspect measured @?= Facts.Observation 1 (Just 5) (Just 4) (Just 3) (Just 1) (Just 2) (Just 13) (Just (Facts.Charge "reported" 0 [])) Nothing
        (inspect measured {Tokens.availability = Just available {Tokens.inconsistent = True}}).total @?= Nothing
        let partial = inspect measured {Tokens.availability = Just available {Tokens.missingCategories = Set.singleton Tokens.CacheWriteUsage}}
        partial.total @?= Nothing
        partial.input @?= Just 5
        (inspect measured {Tokens.cost = free {Cost.usd = 1 / 3000000, Cost.basis = Cost.standardCostBasis}}).charge @?= Just (Facts.Charge "standard-rate" 1 []),
      testCase "malformed selection assignment is an owning refusal with coupled rollback" (malformedSelectionRow fixture AssignmentRow),
      testCase "malformed selection call refuses the whole bounded facts set with coupled rollback" (malformedSelectionRow fixture CallRow),
      testCase "three admitted aliases reach HTTP with distinct model and thinking tuples" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          let catalog = mustRight (modelCatalog bindings)
          selections <-
            mapM
              ( \alias -> do
                  let selection = select now root catalog alias
                  selected <- expectRight =<< buildExecutionEnv (runtime app store base catalog) selection
                  response <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") selected.options
                  responseError response @?= Nothing
                  Just (assignment, facts) <- expectRight =<< run app (Calls.inspectSelection selection.assignmentId)
                  assignment.attempts @?= (fixtureCount 1)
                  assignment.active @?= (fixtureCount 0)
                  assignment.unknown @?= (fixtureCount 1)
                  length facts @?= 1
                  (head facts).receipt.rootId @?= Just root
                  assertBool "request digest only" (not ("marker" `Text.isInfixOf` Text.pack (show facts)))
                  assertBool "stored inspection sources exclude credentials" (not ("fixture-secret" `Text.isInfixOf` Text.pack (show (encode (assignment, facts)))))
                  ((head facts).outcome >>= (.reportedModel)) @?= Just (Coordinate.providerCoordinate "served-model")
                  pure selection
              )
              aliases
          bodies <- observed
          length bodies @?= 3
          map (\v -> lookupField "model" v) bodies @?= map (Just . Model.modelId . bindingModel) bindings
          map (\v -> lookupReasoning v) bodies @?= map Just ["low", "medium", "high"]
          snapshot <- expectRight =<< run app (Roots.inspectRoot root)
          snapshot.active @?= (fixtureCount 0)
          Map.lookup ModelAttempts snapshot.usage.settled @?= Just (fixtureAmount 3)
          assertBool "different selection identities share one root" (all ((== Just root) . (.rootId)) selections),
      testCase "out-of-range HTTP usage retains its ceiling while valid usage settles exactly" $
        mapM_
          ( \(tokens, overflow) -> withRuntime fixture \app store base -> withHttpWithTokens tokens \bindings observed -> do
              now <- getCurrentTime
              root <- seed app now [(Tokens, Limited (fixtureAmount (toInteger (maxBound :: Int64))))]
              let catalog = mustRight (modelCatalog bindings)
                  selection = select now root catalog "coordinator"
              selected <- expectRight =<< buildExecutionEnv (runtime app store base catalog) selection
              response <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") selected.options
              responseError response @?= Nothing
              length <$> observed >>= (@?= 1)
              snapshot <- expectRight =<< run app (Roots.inspectRoot root)
              snapshot.active @?= (fixtureCount 0)
              snapshot.unknown @?= (fixtureCount 1)
              Map.lookup ModelAttempts snapshot.usage.settled @?= Just (fixtureAmount 1)
              if overflow
                then do
                  Map.lookup Tokens snapshot.known @?= Nothing
                  assertBool "unrepresentable usage keeps its held ceiling" (maybe False (> fixtureAmount 0) (Map.lookup Tokens snapshot.usage.held))
                else do
                  Map.lookup Tokens snapshot.known @?= Just (fixtureAmount tokens)
                  Map.lookup Tokens snapshot.usage.held @?= Just (fixtureAmount 0)
          )
          [(2, False), (toInteger (maxBound :: Int64) + 1, True)],
      testCase "an accepted prepared HTTP attempt commits replay and accounting together once" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          session <- genSessionId
          let catalog = mustRight (modelCatalog bindings)
              selection = select now root catalog "coordinator"
              selectedRuntime = runtime app store base catalog
              execution = Replay.executionIdFor selection.assignmentId
              snapshot = Replay.ExecutionSnapshot V1 execution (knownWorkflowId "prepared-http") (fixtureAgentName "worker") (compatibilityIdentity (fixtureAgentName "worker")) session selection Nothing (Replay.SkillInstructions (ExecutionValue.executionCoordinate "fixture") "system" "body") (Replay.ReplayContext Replay.LegacyContext (Just "system") [Replay.UserTurn [Replay.TextBlock "marker"] Nothing]) emptyResolvedCapabilitySet (toJSON ([] :: [Value])) defaultHarnessPolicy [] Nothing Nothing Nothing Nothing
              operationId = Replay.operationIdFor execution (fixtureRevision 0)
              specification = Replay.OperationSpec operationId Replay.ModelTurn RepeatableObservation (ExecutionValue.executionCoordinate "model") (ExecutionValue.executionDigestFor "shikigami.harness-policy/1" (toJSON snapshot.policy)) (ExecutionValue.executionDigest "scope") Nothing
              context = systemUser "system" "marker"
          _ <- expectRight =<< run app Catalog.registerProjectionCatalog
          run app (Durable.admitExecution snapshot) >>= (@?= Right Accepted)
          access <- expectRight =<< run app (Durable.authorizeReplay execution snapshot.identity (pure (Right ())))
          _ <- expectRight =<< run app (Durable.acceptOperation access (fixtureRevision 0) specification (toJSON context))
          (request, preparedCall) <- expectRight =<< preparePinnedExecutionCall selectedRuntime selection operationId (fixtureAttemptId "prepared-http-attempt") context Nothing
          let submission = Attempt.AttemptSubmission request (Just preparedCall) (Attempt.ExecutionWake (AwakeableId UUID.nil) ExecutionValue.initialExecutionGeneration)
              reference = Attempt.JobReference V1 execution operationId request.attemptId
          (_, attempt) <- expectRight =<< run app (Durable.submitExecutionAttemptWith access (fixtureRevision 1) submission (\_ -> pure ()))
          claim <-
            run app (Durable.claimExecutionAttempt access (fixtureRevision 2) reference (fixtureOwner "prepared-http-owner") 60) >>= \case
              Right (Attempt.ClaimGranted granted) -> pure granted
              other -> assertFailure (show other) >> fail "claim"
          run app (Durable.startExecutionAttempt access (fixtureRevision 3) claim) >>= (@?= Right Accepted)
          receipt <- maybe (assertFailure "missing reserved call" >> fail "receipt") pure attempt.call
          let commit _ accounting response = case response of
                Nothing -> assertFailure "expected terminal response"
                Just actual -> do
                  let outcome = Replay.ModelReturned (Replay.captureAssistant actual) (toJSON <$> actual.evidence)
                  ref <- expectRight (Durable.outcomeReference outcome)
                  run app (Durable.completeExecutionAttempt access (fixtureRevision 4) claim (Attempt.AttemptResult outcome (Replay.NeedValidation ref) (Just accounting))) >>= (@?= Right Accepted)
          selected <- expectRight =<< buildPreparedExecutionEnv selectedRuntime selection (PreparedSelectionCall receipt commit)
          response <- completeBehaviorRequest selected selected.model context selected.options
          responseError response @?= Nothing
          duplicate <- completeBehaviorRequest selected selected.model context selected.options
          assertBool "one prepared attempt cannot dispatch twice" (responseError duplicate /= Nothing)
          bodies <- observed
          length bodies @?= 1
          lookupField "model" (head bodies) @?= Just (Coordinate.providerCoordinateText selection.descriptor.modelId)
          (_, state) <- expectRight =<< run app (Durable.loadExecution access)
          state.cursor @?= (fixtureRevision 1)
          rootState <- expectRight =<< run app (Roots.inspectRoot root)
          rootState.active @?= (fixtureCount 0)
          Map.lookup ModelAttempts rootState.usage.settled @?= Just (fixtureAmount 1),
      testCase "executor restart repairs a lost wake without repeating the HTTP call" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          session <- genSessionId
          let catalog = mustRight (modelCatalog bindings)
              selection = select now root catalog "coordinator"
              selectedRuntime = runtime app store base catalog
              execution = Replay.executionIdFor selection.assignmentId
              snapshot = Replay.ExecutionSnapshot V1 execution (knownWorkflowId "executor-http") (fixtureAgentName "worker") (compatibilityIdentity (fixtureAgentName "worker")) session selection Nothing (Replay.SkillInstructions (ExecutionValue.executionCoordinate "fixture") "system" "body") (Replay.ReplayContext Replay.LegacyContext (Just "system") [Replay.UserTurn [Replay.TextBlock "marker"] Nothing]) emptyResolvedCapabilitySet (toJSON ([] :: [Value])) defaultHarnessPolicy [] Nothing Nothing Nothing Nothing
              operationId = Replay.operationIdFor execution (fixtureRevision 0)
              specification = Replay.OperationSpec operationId Replay.ModelTurn RepeatableObservation (ExecutionValue.executionCoordinate "model") (ExecutionValue.executionDigestFor "shikigami.harness-policy/1" (toJSON snapshot.policy)) (ExecutionValue.executionDigest "scope") Nothing
              executor authority = Executor.ExecutionRuntime app (const authority) (const authority) (const selectedRuntime) (\_ _ _ use -> Right <$> use []) ((either (error . show) id . parseDuration) (5))
          _ <- expectRight =<< run app Catalog.registerProjectionCatalog
          run app (Durable.admitExecution snapshot) >>= (@?= Right Accepted)
          access <- expectRight =<< run app (Durable.authorizeReplay execution snapshot.identity (pure (Right ())))
          view <- expectRight (selectContextView snapshot.policy snapshot.initialContext)
          let input = ModelOperationInput V1 view Nothing Nothing Nothing Nothing Nothing
          (_, operation) <- expectRight =<< run app (Durable.acceptOperation access (fixtureRevision 0) specification (toJSON input))
          context <- expectRight (Executor.modelContext snapshot operation input)
          (request, preparedCall) <- expectRight =<< preparePinnedExecutionCall selectedRuntime selection operationId (fixtureAttemptId "executor-http-attempt") context Nothing
          let reference = Attempt.JobReference V1 execution operationId request.attemptId
          _ <- expectRight =<< run app (Durable.submitExecutionAttemptWith access (fixtureRevision 1) (Attempt.AttemptSubmission request (Just preparedCall) (Attempt.ExecutionWake (AwakeableId UUID.nil) ExecutionValue.initialExecutionGeneration)) (\_ -> pure ()))
          Executor.executeAcceptedAttempt (executor (pure (Right ()))) snapshot.identity reference >>= (@?= Left (Replay.ExecutionPolicyRefused "execution wake is unavailable"))
          (_, committed) <- expectRight =<< run app (Durable.loadExecution access)
          committed.cursor @?= (fixtureRevision 1)
          observed >>= (\bodies -> length bodies @?= 1)
          run app (runTransaction (registerAwakeableTx UUID.nil "shikigami.execution" (unWorkflowId (Replay.executionWorkflowId execution))))
          -- A committed outcome needs no current provider/credential or new
          -- replay authorization to repair its already accepted wake.
          Executor.executeAcceptedAttempt (executor (pure (Left "revoked after commit"))) snapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
          observed >>= (\bodies -> length bodies @?= 1)
          Just wake <- run app (lookupAwakeable UUID.nil)
          wake.status @?= Awakeable.Completed
          rootState <- expectRight =<< run app (Roots.inspectRoot root)
          rootState.active @?= (fixtureCount 0)
          Map.lookup ModelAttempts rootState.usage.settled @?= Just (fixtureAmount 1),
      testCase "a terminal HTTP error releases transport capacity while retaining unknown billing" $
        withRuntime fixture \app store base -> withHttpWithFailure True \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          let catalog = mustRight (modelCatalog bindings)
              selection = select now root catalog "coordinator"
          selected <- expectRight =<< buildExecutionEnv (runtime app store base catalog) selection
          response <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") selected.options
          assertBool "terminal provider error" (responseError response /= Nothing)
          observed >>= (\bodies -> length bodies @?= 1)
          rootState <- expectRight =<< run app (Roots.inspectRoot root)
          rootState.active @?= (fixtureCount 0)
          rootState.unknown @?= (fixtureCount 1)
          Just (assignment, [call]) <- expectRight =<< run app (Calls.inspectSelection selection.assignmentId)
          assignment.active @?= (fixtureCount 0)
          case call.outcome of Just outcome -> outcome.phase @?= Calls.CallTerminal; _ -> assertFailure "missing terminal call facts",
      testCase "an interrupted response stream never creates a measured zero" $
        withRuntime fixture \app store base -> withHttpFrames False Nothing True \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          let catalog = mustRight (modelCatalog bindings)
              selection = select now root catalog "coordinator"
          selected <- expectRight =<< buildExecutionEnv (runtime app store base catalog) selection
          _ <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") selected.options
          length <$> observed >>= (@?= 1)
          Just (_, [call]) <- expectRight =<< run app (Calls.inspectSelection selection.assignmentId)
          (call.outcome >>= (.observation) >>= (.total)) @?= Nothing
          (call.outcome >>= (.observation) >>= (.charge)) @?= Nothing,
      testCase "fresh authority refusal after reservation sends no request" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          checks <- newIORef (0 :: Int)
          let catalog = mustRight (modelCatalog bindings)
              authority = atomicModifyIORef' checks (\n -> (n + 1, if n == 0 then Right () else Left "revoked"))
              selectedRuntime = (runtime app store base catalog) {authorize = authority}
              selection = select now root catalog "coordinator"
          selected <- expectRight =<< buildExecutionEnv selectedRuntime selection
          response <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") selected.options
          assertBool "typed provider refusal" (responseError response /= Nothing)
          observed >>= (@?= [])
          snapshot <- expectRight =<< run app (Roots.inspectRoot root)
          snapshot.active @?= (fixtureCount 0)
          snapshot.unknown @?= (fixtureCount 0),
      testCase "callers cannot weaken a pinned binding evidence requirement" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          original <- case bindings of first : _ -> pure first; _ -> assertFailure "binding missing"
          let options = bindingOptions original & #evidence .~ Just (Evidence.evidenceRequest "pinned" & #strictness .~ Evidence.EvidenceRequired Evidence.EvidenceFullyObserved)
              strict = mustRight (modelBinding (fixtureModelAlias "coordinator") "strict" "coordinator" "strict" (bindingModel original) options (bindingCredential original))
              catalog = mustRight (modelCatalog [strict])
          selected <- expectRight =<< buildExecutionEnv (runtime app store base catalog) (select now root catalog "coordinator")
          response <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") (selected.options & #evidence .~ Nothing)
          assertBool "unsupported evidence refused" (responseError response /= Nothing)
          observed >>= (@?= []),
      testCase "unsupported hard cost ceiling refuses before dispatch" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now [(CostMicroUsd, Limited (fixtureAmount 100))]
          let catalog = mustRight (modelCatalog bindings)
          selected <- expectRight =<< buildExecutionEnv (runtime app store base catalog) (select now root catalog "coordinator")
          response <- completeBehaviorRequest selected selected.model (systemUser "system" "marker") selected.options
          assertBool "refused" (responseError response /= Nothing)
          observed >>= (@?= [])
          snapshot <- expectRight =<< run app (Roots.inspectRoot root)
          snapshot.usage @?= emptyUsage,
      testCase "background summary reservation respects assignment concurrency with spare root slots" $
        withRuntime fixture \app _ _ -> do
          now <- getCurrentTime
          root <- seed app now [(ActiveWork, Limited (fixtureAmount 3))]
          let catalog = mustRight (modelCatalog [])
              selection = mustRight (resolveExecutionSelection (fixtureAssignment "background-assignment") catalog (defaultBinding stubModel Options.emptyOptions) Nothing Nothing Nothing Nothing (Just root) now)
              limits = Calls.CallLimits Nothing Nothing (Just (fixtureLimit 1)) Nothing Nothing
              request key = AttemptRequest (fixtureAttemptId key) (fixtureOperationId key) (Map.fromList [(ActiveWork, fixtureAmount 1), (ModelAttempts, fixtureAmount 1)]) AdmittedUnknownUsage
              reserve key = run app (Calls.reserveSelectionCall selection limits (request key) (ExecutionValue.executionDigest "digest") now)
          Right (Calls.NewCall _) <- reserve "foreground"
          reserve "summary" >>= (@?= Left Calls.AssignmentConcurrencyExceeded),
      testCase "root and assignment race has one winner; replay and settlement are atomic" $
        withRuntime fixture \app _ _ -> do
          now <- getCurrentTime
          root <- seed app now [(ActiveWork, Limited (fixtureAmount 1))]
          let catalog = mustRight (modelCatalog [])
              fallback = mustRight (defaultBinding stubModel Options.emptyOptions)
              selection = mustRight (resolveExecutionSelection (fixtureAssignment "ledger-assignment") catalog (Right fallback) Nothing Nothing Nothing Nothing (Just root) now)
              limits = Calls.CallLimits (Just (fixtureLimit 3)) (Just (fixtureLimit 1)) (Just (fixtureLimit 1)) Nothing Nothing
              request key = AttemptRequest (fixtureAttemptId key) (fixtureOperationId "logical") (Map.fromList [(ActiveWork, (fixtureAmount 1)), (ModelAttempts, (fixtureAmount 1))]) AdmittedUnknownUsage
              reserve key = run app (Calls.reserveSelectionCall selection limits (request key) (ExecutionValue.executionDigest "digest") now)
          (a, b) <- concurrently (reserve "one") (reserve "two")
          receipt <- case (a, b) of
            (Right (Calls.NewCall r), Left _) -> pure r
            (Left _, Right (Calls.NewCall r)) -> pure r
            other -> assertFailure (show other)
          let receiptWire = Aeson.object ["assignmentId" .= Aeson.String "ledger-assignment", "rootId" .= receipt.rootId, "request" .= receipt.request, "fingerprint" .= receipt.fingerprint, "ordinal" .= (1 :: Integer), "startedAt" .= receipt.startedAt]
          Aeson.eitherDecode (Aeson.encode receipt) @?= Right receipt
          Aeson.encode receipt @?= Aeson.encode receiptWire
          case receiptWire of
            Aeson.Object fields ->
              mapM_
                ( \number -> case Aeson.fromJSON (Aeson.Object (KeyMap.insert "ordinal" (Aeson.toJSON number) fields)) :: Aeson.Result Calls.CallReceipt of
                    Aeson.Error _ -> pure ()
                    Aeson.Success _ -> assertFailure "invalid complete receipt ordinal accepted"
                )
                [0, -1, toInteger (maxBound :: Int64) + 1]
            _ -> assertFailure "receipt wire was not an object"
          run app (Calls.reserveSelectionCall selection limits receipt.request (ExecutionValue.executionDigest "digest") now) >>= (@?= Right (Calls.ExistingCall receipt))
          let terminal = Calls.CallOutcome Calls.CallTerminal (Map.singleton Tokens (fixtureAmount 3)) [CostMicroUsd] (Just (Coordinate.providerCoordinate "served")) (Just (Coordinate.providerCoordinate "provider-call")) Nothing
          run app (Calls.finishSelectionCall receipt terminal) >>= (@?= Right Accepted)
          run app (Calls.finishSelectionCall receipt terminal) >>= (@?= Right AlreadyAccepted)
          next <- expectRight =<< reserve "retry"
          retried <- case next of Calls.NewCall r -> pure r; _ -> assertFailure "new actual retry required"
          run app (Calls.finishSelectionCall retried terminal) >>= (@?= Right Accepted)
          reserve "exhausted" >>= (@?= Left Calls.CallRetryLimitExceeded)
          Just (assignment, facts) <- expectRight =<< run app (Calls.inspectSelection selection.assignmentId)
          assignment.attempts @?= (fixtureCount 2)
          assignment.active @?= (fixtureCount 0)
          length facts @?= 2
          snapshot <- expectRight =<< run app (Roots.inspectRoot root)
          Map.lookup ModelAttempts snapshot.usage.settled @?= Just (fixtureAmount 2)
          Map.lookup Tokens snapshot.known @?= Just (fixtureAmount 6),
      testCase "assignment active-count underflow refuses before coupled root settlement" $
        refusedAssignmentSettlement fixture False,
      testCase "assignment unknown-count underflow refuses before coupled root reconciliation" $
        refusedAssignmentSettlement fixture True,
      testGroup
        "gated Skill"
        [ testCase (if allow then "accounts both model turns once" else "rejection removes the wait without executing the tool") $
            withRuntime fixture \app store base -> do
              _ <- expectRight =<< run app Catalog.registerProjectionCatalog
              ensureRunQueue store.pool >>= expectRight
              executions <- newIORef (0 :: Int)
              let request = Fixture.routerJob "gated-usage"
                  wid = runJobWorkflowId request
                  declaration = workerDecl & #execution .~ Nothing
                  tool = mkDynTool "observe" "Observe fixture." (object []) (\_ -> unsafeEff_ (modifyIORef' executions (+ 1)) >> pure (Right (ToolOutput.textToolOutput "observed")))
                  deps =
                    workflowDeps app store (base & #tools .~ mkRegistry [tool]) (mustRight (modelCatalog [])) declaration
                      & #harness
                      . #humanTools
                      .~ [ExecutionValue.executionCoordinate "observe"]
                  execution = Replay.executionIdFor (assignmentIdFor (unWorkflowId wid))
                  script n response
                    | n == 0 = response & #message . #stopReason .~ ToolUse & #message . #content .~ Vector.singleton (Content.AssistantToolCall (Content.ToolCall "first" "observe" (object [])))
                    | otherwise = response
              (scripted, calls, _) <- Transcript.scriptedDriverRuntime app False script
              let executor = (Agent.executionRuntime deps) {Executor.selectionRuntime = scripted.selectionRuntime}
                  drive = expectRight =<< driveExecutionForeground executor (Driver.ExecutionStart execution) 24
              Agent.runAgentRunWorkflow deps request >>= (@?= Right Suspended)
              drive >>= (@?= Nothing)
              Just (state, _, ops) <- expectRight =<< run app (Durable.inspectExecution execution)
              state.phase @?= Replay.Parked
              [permission] <- pure [p | op <- ops, Just p <- [op.permission]]
              let review = permission.reviewRequestId
              tmp <- getTemporaryDirectory
              unique <- UUID.toString <$> UUID4.nextRandom
              let inbox = tmp <> "/usage-" <> unique
                  child = run app (runChildWorkflow (shikigamiWorkflowRunOptions app) Approval.approvalWorkflowName (approvalWorkflowId review) (Approval.approvalWorkflow (Approval.ApprovalWorkflowEnv (Inbox.localInboxNotifier inbox)) Nothing))
                  inspect db = expectRight =<< Explain.explainRun db wid getCurrentTime (Just (Inbox.matchesPendingApproval inbox))
                  actions db = do
                    view <- inspect db
                    pure [a | n <- view.nodes, Just a <- [n.action]]
                  usage db = compareUsage db wid
              bracket_ (createDirectory inbox) (removeDirectoryRecursive inbox) do
                child >>= (@?= Suspended)
                actions store >>= (@?= [Explain.InspectReview review])
                nested <- inspect store
                Right (Just approval) <- Review.current store wid getCurrentTime
                approval.deadline @?= permission.expiresAt
                fmap (fmap (.reference)) <$> Review.current store wid (pure permission.expiresAt) >>= (@?= Right Nothing)
                (visible, _) <- expectRight (Graph.project Graph.Local Graph.emptyAliases nested)
                length (Graph.view visible).nodes @?= 3
                length (Graph.view visible).edges @?= 2
                Graph.expiry visible @?= Just permission.expiresAt
                expired <- expectRight =<< Explain.explainRun store wid (pure permission.expiresAt) (Just (Inbox.matchesPendingApproval inbox))
                [a | n <- expired.nodes, Just a <- [n.action]] @?= []
                before <- usage store
                before.summary.sent @?= Just 1
                withStore app.connectionSettings \reopened -> do
                  actions reopened >>= (@?= [Explain.InspectReview review])
                  usage reopened >>= (@?= before)
                  [ask] <- Inbox.listPendingApprovals inbox
                  Just token <- pure (Inbox.pendingToken ask)
                  let decision = if allow then Approved (object []) else Rejected "operator refused"
                  resolveApproval app token decision >>= (@?= True)
                  fmap (fmap (.reference)) <$> Review.current reopened wid getCurrentTime >>= (@?= Right Nothing)
                  actions reopened >>= (@?= [])
                  child >>= (@?= Completed (Approval.ApprovalResolved decision))
                  Just done <- drive
                  readIORef executions >>= (@?= if allow then 1 else 0)
                  when allow do
                    done.phase @?= Replay.Succeeded
                    assertCompleted =<< Agent.runAgentRunWorkflow deps request
                    after <- usage reopened
                    after.summary.sent @?= Just 2
                    assertCompleted =<< Agent.runAgentRunWorkflow deps request
                    usage reopened >>= (@?= after)
                    length <$> calls >>= (@?= 2)
        | allow <- [True, False]
        ],
      testCase "new Skill parent awaits the driver and completes after its provider binding is retired" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          _ <- expectRight =<< run app Catalog.registerProjectionCatalog
          ensureRunQueue store.pool >>= expectRight
          let request = Fixture.routerJob "durable-skill-parent"
              dependencies = workflowDeps app store base (mustRight (modelCatalog bindings)) workerDecl
              execution = Replay.executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId request)))
          Agent.runAgentRunWorkflow dependencies request >>= (@?= Right Suspended)
          let readUsage = compareUsage store (runJobWorkflowId request)
          before <- readUsage
          before.summary.sent @?= Just 0
          before.summary.total @?= Usage.Measurement Nothing 0 0
          let retained = mustRight (retainModelBindings (mustRight (modelCatalog [])) bindings)
              replacement = workflowDeps app store (base & #model . #modelId .~ "changed-process-default") retained workerDecl
          Just completed <- expectRight =<< driveExecutionForeground (Agent.executionRuntime replacement) (Driver.ExecutionStart execution) 20
          completed.phase @?= Replay.Succeeded
          observed >>= (\values -> length values @?= 1)
          let retired = workflowDeps app store (base & #model . #modelId .~ "changed-default") (mustRight (modelCatalog [])) workerDecl
          assertCompleted =<< Agent.runAgentRunWorkflow retired request
          after <- readUsage
          after.summary.sent @?= Just 1
          length after.attempts @?= 1
          assertCompleted =<< Agent.runAgentRunWorkflow retired request
          observed >>= (\values -> length values @?= 1)
          readUsage >>= (@?= after)
          view <- expectRight =<< Explain.explainRun store (runJobWorkflowId request) getCurrentTime Nothing
          view.edges @?= []
          index <- run app (loadStepIndex Agent.agentRunWorkflowName (runJobWorkflowId request) 0)
          assertBool "new admission journaled" (Map.member "admit-skill-execution" index)
          assertBool "coarse behavior branch unused" (Map.notMember "run-behavior-v2" index),
      testCase "a new pending Skill refuses a retired binding before model dispatch" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          _ <- expectRight =<< run app Catalog.registerProjectionCatalog
          ensureRunQueue store.pool >>= expectRight
          let request = Fixture.routerJob "durable-skill-retired-before-dispatch"
              dependencies = workflowDeps app store base (mustRight (modelCatalog bindings)) workerDecl
              execution = Replay.executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId request)))
              retired = workflowDeps app store base (mustRight (modelCatalog [])) workerDecl
          Agent.runAgentRunWorkflow dependencies request >>= (@?= Right Suspended)
          completed <- driveExecutionChild app (Agent.executionRuntime retired) execution 20
          completed.phase @?= Replay.Failed
          completed.failure @?= Just (Replay.ExecutionPolicyRefused "pinned execution binding is unavailable")
          observed >>= (@?= [])
          outcome <- Agent.runAgentRunWorkflow retired request
          case outcome of
            Right (Completed (Left _)) -> pure ()
            other -> assertFailure (show other),
      testCase "forbidden user alias leaves provider request count unchanged" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          let request = Fixture.routerJob "selection-forbidden" & #executionRequest .~ Just (ExecutionRequest (Just (fixtureModelAlias "forbidden")) Nothing Nothing)
          result <- Agent.runAgentRunWorkflow (workflowDeps app store base (mustRight (modelCatalog bindings)) workerDecl) request
          assertBool "named refusal" ("ExecutionAliasForbidden" `Text.isInfixOf` Text.pack (show result))
          observed >>= (@?= []),
      testCase "conversation rotation preserves root and user constraints without granting overlays" $
        withRuntime fixture \app store base -> withHttp \bindings observed -> do
          now <- getCurrentTime
          root <- seed app now []
          let declaration = workerDecl & #trigger .~ ConversationDecl.Event (declarationCoordinate fixtureEventType)
              dependencies = workflowDeps app store base (mustRight (modelCatalog bindings)) declaration
              env =
                Conversation.ConversationEnv
                  { appEnv = app,
                    behaviorEnv = base,
                    decisions = dependencies.decisions,
                    objectives = Nothing,
                    deliveryPool = Just store.pool,
                    resolveRunProfile = dependencies.resolveRunProfile,
                    runTimeout = (either (error . show) id (parseDuration (30))),
                    harness = Harness.defaultHarnessPolicy,
                    idleTimeout = (either (error . show) id (parseDuration (1800))),
                    agents = [declaration],
                    outputs = unreachableOutputs,
                    channels = fixtureChannels,
                    observe = const (pure ()),
                    grants = StaticGrants (Map.singleton (compatibilityIdentity (either (error . show) id (mkAgentName "router"))) (Set.singleton danwaConversationKind)),
                    directory = dependencies.directory
                  }
              context = ExecutionContext (Just root) (Just (ExecutionRequest (Just (fixtureModelAlias "worker-a")) Nothing Nothing)) (Just (map fixtureModelAlias ["worker-a"]))
              message n = InboundMessage (declarationCoordinate "conv_selection") (declarationCoordinate ("message" <> Text.pack (show n))) Nothing (declarationCoordinate "human") ("request-" <> Text.pack (show n)) (declarationCoordinate "participant") now
          _ <- expectRight =<< run app Catalog.registerProjectionCatalog
          ensureRunQueue store.pool >>= expectRight
          let firstMessage = message (1 :: Int)
              secondMessage = message (2 :: Int)
              workflowId = Conversation.conversationWorkflowId (Lane.Lane firstMessage.conversationId declaration.name Lane.ConversationLane 0)
              execution msg = Replay.executionIdFor (conversationAssignmentIdFor (unWorkflowId workflowId) (declarationCoordinateText msg.messageId))
          Conversation.submitConversationTurnWithExecution env declaration (compatibilityIdentity (fixtureAgentName "router")) (Just context) firstMessage >>= (@?= Right Conversation.ConversationAccepted)
          -- Repeated delivery observes its accepted turn and leaves the
          -- successor's input promise pending, without another model attempt.
          Conversation.submitConversationTurnWithExecution env declaration (compatibilityIdentity (fixtureAgentName "router")) (Just context) firstMessage >>= (@?= Right Conversation.ConversationAccepted)
          observed >>= (@?= [])
          index <- run app (loadStepIndex Conversation.conversationWorkflowName workflowId 0)
          token <- case Map.lookup "awkid:next-message" index >>= (\value -> case Aeson.fromJSON value of Aeson.Success token -> Just token; _ -> Nothing) of
            Just token -> pure (token :: AwakeableId)
            Nothing -> assertFailure "missing successor wake" >> fail "wake"
          let AwakeableId tokenId = token
          Just awakeable <- run app (lookupAwakeable tokenId)
          awakeable.status @?= Awakeable.Pending
          _ <- driveExecutionChild app (Agent.executionRuntime dependencies) (execution firstMessage) 20
          let retired = (env & #decisions .~ (fixtureDecisionServices (mustRight (modelCatalog []))))
          first <- expectRight =<< Conversation.runConversationTurnWithExecution retired declaration (compatibilityIdentity (fixtureAgentName "router")) (Just context) firstMessage
          Conversation.runConversationTurn retired declaration firstMessage >>= (@?= Right first)
          Conversation.submitConversationTurnWithExecution env declaration (compatibilityIdentity (fixtureAgentName "router")) Nothing secondMessage >>= (@?= Right Conversation.ConversationAccepted)
          _ <- driveExecutionChild app (Agent.executionRuntime dependencies) (execution secondMessage) 20
          second <- expectRight =<< Conversation.runConversationTurn env declaration secondMessage
          Conversation.runConversationTurn env declaration firstMessage >>= (@?= Right first)
          usage <- expectRight =<< Usage.readConversationUsage store "conv_selection" 0
          usage.summary.sent @?= Just 2
          usage.summary.inventoryComplete @?= True
          length usage.attempts @?= 2
          replies <- run app (listOutbox "shinzui/shikigami")
          length replies @?= 2
          first.sessionId @?= second.sessionId
          bodies <- observed
          map (lookupField "model") bodies @?= replicate 2 (Just (Model.modelId (bindingModel (bindings !! 1))))
          case bodies of
            [_, secondBody] -> assertBool "prior accepted turns are frozen in the next assignment" ("request-1" `Text.isInfixOf` TextEncoding.decodeUtf8 (Lazy.toStrict (encode secondBody)))
            _ -> assertFailure "conversation repeated provider work"
          refused <- Conversation.runConversationTurnWithExecution env declaration (compatibilityIdentity (fixtureAgentName "router")) (Just (context & #request .~ Just (ExecutionRequest (Just (fixtureModelAlias "worker-b")) Nothing Nothing))) (message (3 :: Int))
          assertBool "context cannot change within epoch" (either (const True) (const False) refused)
          observed >>= (\after -> length after @?= 2)
          snapshot <- expectRight =<< run app (Roots.inspectRoot root)
          Map.lookup ModelAttempts snapshot.usage.settled @?= Just (fixtureAmount 2)
    ]

aliases :: [Text]
aliases = ["coordinator", "worker-a", "worker-b"]

workerDecl :: AgentDecl
workerDecl = Fixture.routerDecl & #behavior .~ Skill (declarationCoordinate ("../agents/skills/triage-note")) & #routing .~ Nothing & #delegates .~ map fixtureAgentName [] & #execution .~ Just (ExecutionPolicy (fixtureModelAlias "coordinator") (map fixtureModelAlias aliases))

workflowDeps :: AppEnv -> KirokuStore -> BehaviorEnv -> ModelCatalog -> AgentDecl -> Agent.AgentRunDeps
workflowDeps app store base catalog declaration =
  (Fixture.routerDeps app base (Routing.RoutingRuntime (\_ -> pure Fixture.catalog) (\_ _ _ -> error "unused router")) [declaration])
    { Agent.actionAuthority = recordedIn Log.silentLogger Nothing store.pool allowAllForTests,
      Agent.decisions = fixtureDecisionServices catalog,
      Agent.flows = exampleFlowRegistry,
      Agent.deliveryPool = Just store.pool
    }

runtime :: AppEnv -> KirokuStore -> BehaviorEnv -> ModelCatalog -> SelectionRuntime
runtime app store base catalog = SelectionRuntime catalog Nothing (fixtureDecisionServices catalog).providers base (runCorrelationId "selection-fixture") (pure (Right ())) (selectionTransaction app (Just store.pool))

select :: UTCTime -> ExecutionRootId -> ModelCatalog -> Text -> ExecutionSelection
select now root catalog alias = mustRight (resolveExecutionSelection (fixtureAssignment ("assignment:" <> alias)) catalog (Left PinnedBindingUnavailable) (Just (ExecutionPolicy (fixtureModelAlias alias) (map fixtureModelAlias aliases))) Nothing Nothing Nothing (Just root) now)

seed :: AppEnv -> UTCTime -> [(Dimension, Limit)] -> IO ExecutionRootId
seed app now overrides = do
  let root = fixtureRootId "selection-root"
      limits = Map.union (Map.fromList overrides) (Map.fromList [(d, ExplicitlyUnbounded) | d <- [minBound .. maxBound]])
  run app (Roots.enrollRoot root (Envelope limits (addUTCTime 3600 now))) >>= (@?= Right Accepted)
  pure root

withRuntime :: DatabaseFixture -> (AppEnv -> KirokuStore -> BehaviorEnv -> IO a) -> IO a
withRuntime fixture use = withShikigamiFreshDatabase fixture \connection -> withStore (defaultConnectionSettings connection) \store -> do
  tracer <- noopTracer
  base <- newBehaviorEnv
  use (AppEnv (defaultConnectionSettings connection) tracer Nothing Nothing) store base

withHttp :: ([ModelBinding] -> IO [Value] -> IO a) -> IO a
withHttp = withHttpWithFailure False

withHttpWithFailure :: Bool -> ([ModelBinding] -> IO [Value] -> IO a) -> IO a
withHttpWithFailure failResponse = withHttpUsage failResponse Nothing

withHttpWithTokens :: Integer -> ([ModelBinding] -> IO [Value] -> IO a) -> IO a
withHttpWithTokens tokens = withHttpUsage False (Just tokens)

withHttpUsage :: Bool -> Maybe Integer -> ([ModelBinding] -> IO [Value] -> IO a) -> IO a
withHttpUsage failed reported = withHttpFrames failed reported False

withHttpFrames :: Bool -> Maybe Integer -> Bool -> ([ModelBinding] -> IO [Value] -> IO a) -> IO a
withHttpFrames failResponse reportedTokens interrupted use = do
  requests <- newIORef []
  let application request respond = do
        body <- Wai.strictRequestBody request
        value <- expectRight (eitherDecode body)
        atomicModifyIORef' requests (\xs -> (xs <> [value], ()))
        respond (if failResponse then Wai.responseLBS status500 [("Content-Type", "application/json")] "{\"error\":{\"message\":\"fixture failure\"}}" else Wai.responseLBS status200 [("Content-Type", "text/event-stream")] frames)
  testWithApplication (pure application) \port -> do
    let models = take 3 [m | m <- allModels, Model.api m == OpenAIResponses, Model.provider m == "openai", Model.reasoning m]
        bindings = zipWith3 (\alias model thinking -> mustRight (modelBinding (fixtureModelAlias alias) "1" alias "1" (model & #baseUrl .~ ("http://127.0.0.1:" <> Text.pack (show port) <> "/v1")) (Options.emptyOptions & #thinking .~ Just thinking & #maxTokens .~ (1024 <$ reportedTokens)) (Just (opaqueCredential "fixture-secret")))) aliases models [ThinkingLow, ThinkingMedium, ThinkingHigh]
    length bindings @?= 3
    use bindings (readIORef requests)
  where
    frames :: Lazy.ByteString
    frames
      | interrupted = "data: {\"type\":\"response.created\",\"response\":{\"id\":\"stopped\"}}\n\n"
      | otherwise = case reportedTokens of
          Nothing -> defaultFrames
          Just tokens ->
            "data: "
              <> encode
                ( object
                    [ "type" .= ("response.completed" :: Text),
                      "response"
                        .= object
                          [ "id" .= ("fixture-call" :: Text),
                            "model" .= ("served-model" :: Text),
                            "output" .= [object ["id" .= ("message" :: Text), "type" .= ("message" :: Text), "role" .= ("assistant" :: Text), "content" .= [object ["type" .= ("output_text" :: Text), "text" .= ("marker" :: Text)]]]],
                            "usage" .= object ["input_tokens" .= tokens, "output_tokens" .= (0 :: Integer), "input_tokens_details" .= object ["cached_tokens" .= (0 :: Integer), "cache_write_tokens" .= (0 :: Integer)], "output_tokens_details" .= object ["reasoning_tokens" .= (0 :: Integer)]]
                          ]
                    ]
                )
              <> "\n\n"
    defaultFrames :: Lazy.ByteString
    defaultFrames = "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"fixture-call\",\"model\":\"served-model\",\"output\":[{\"id\":\"message\",\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"marker\"}]}]}}\n\n"

lookupField :: Text -> Value -> Maybe Text
lookupField key value = case eitherDecode (encode value) :: Either String (Map.Map Text Value) of
  Right fields -> Map.lookup key fields >>= \v -> either (const Nothing) Just (eitherDecode (encode v))
  _ -> Nothing

lookupReasoning :: Value -> Maybe Text
lookupReasoning value = do
  fields <- either (const Nothing) Just (eitherDecode (encode value) :: Either String (Map.Map Text Value))
  Map.lookup "reasoning" fields >>= lookupField "effort"

crashBeforeBehavior :: IO Agent.AgentRunHooks
crashBeforeBehavior = do
  once <- newIORef True
  pure
    ( Agent.defaultAgentRunHooks
        & #beforeStepBody
        .~ ( \(StepName name) -> when (name == "run-behavior-v2") do
               crash <- atomicModifyIORef' once (\current -> (False, current))
               when crash (ioError (userError "selection fixture crash"))
           )
    )

driveExecutionChild :: AppEnv -> Executor.ExecutionRuntime -> Replay.ExecutionId -> Int -> IO Driver.ExecutionDriverResult
driveExecutionChild app executor execution remaining
  | remaining <= 0 = assertFailure "execution child exceeded its bounded fixture" >> fail "driver child"
  | otherwise = do
      outcome <- run app (runChildWorkflow (shikigamiWorkflowRunOptions app) DriverGenerated.workflowName (Replay.executionWorkflowId execution) (Driver.executionWorkflow executor Nothing))
      case outcome of
        Completed value -> pure value
        ContinuedAsNew -> driveExecutionChild app executor execution (remaining - 1)
        Suspended -> do
          Just (state, binding, _) <- expectRight =<< run app (Durable.inspectExecution execution)
          operation <- maybe (assertFailure "driver suspended without active work" >> fail "operation") pure state.activeOperation
          attempts <- expectRight =<< run app (Durable.inspectOperationAttempts operation)
          case filter Attempt.logicalAttempt attempts of
            [attempt] -> Executor.executeAcceptedAttempt executor binding.identity (Attempt.JobReference V1 execution operation attempt.request.attemptId) >>= (@?= Right Executor.ExecutorDone)
            _ -> assertFailure "driver child has no accepted attempt"
          driveExecutionChild app executor execution (remaining - 1)
        _ -> assertFailure (show outcome) >> fail "driver child outcome"

assertCompleted :: (Show e, Show failure, Show a) => Either e (WorkflowOutcome (Either failure a)) -> IO ()
assertCompleted (Right (Completed (Right _))) = pure ()
assertCompleted other = assertFailure (show other)

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = runAppIO env action >>= expectRight

expectRight :: (Show e) => Either e a -> IO a
expectRight = either (assertFailure . show) pure

mustRight :: (Show e) => Either e a -> a
mustRight = either (error . show) id

fixtureRevision :: Integer -> StateRevision scope
fixtureRevision value = either (error . show) id (parseRevision value)

fixtureAmount :: Integer -> ResourceAmount
fixtureAmount amount = either (error . show) id (parseResourceAmount amount)

fixtureCount :: Integer -> AttemptCount scope
fixtureCount count = either (error . show) id (parseAttemptCount count)

fixtureLimit :: Integer -> AttemptLimit scope
fixtureLimit number = either (error . show) id (parseAttemptLimit number)

-- Synthetic boundary state in the application-owned selection table. Both the
-- actual receipt and root are acquired through production admission first.
refusedAssignmentSettlement :: DatabaseFixture -> Bool -> IO ()
refusedAssignmentSettlement fixture reconcile = withRuntime fixture \app _ _ -> do
  now <- getCurrentTime
  root <- seed app now []
  let catalog = mustRight (modelCatalog [])
      fallback = mustRight (defaultBinding stubModel Options.emptyOptions)
      selection = mustRight (resolveExecutionSelection (fixtureAssignment "counter-refusal") catalog (Right fallback) Nothing Nothing Nothing Nothing (Just root) now)
      limits = mustRight (Calls.callLimitsFor selection Nothing)
      request = AttemptRequest (fixtureAttemptId "counter-refusal") (fixtureOperationId "counter-operation") (Map.fromList [(ActiveWork, fixtureAmount 1), (ModelAttempts, fixtureAmount 1), (Tokens, fixtureAmount 10), (CostMicroUsd, fixtureAmount 0)]) EnforcedCeiling
      terminal = Calls.CallOutcome Calls.CallTerminal (Map.fromList [(Tokens, fixtureAmount 3), (CostMicroUsd, fixtureAmount 0)]) [] Nothing Nothing Nothing
  admitted <- expectRight =<< run app (Calls.reserveSelectionCall selection limits request (ExecutionValue.executionDigest "counter-fingerprint") now)
  receipt <- case admitted of Calls.NewCall value -> pure value; _ -> assertFailure "new admitted call expected"
  if reconcile
    then run app (Calls.finishSelectionCall receipt (Calls.CallOutcome Calls.CallTransportUnknown Map.empty [Tokens, CostMicroUsd] Nothing Nothing Nothing)) >>= (@?= Right Accepted)
    else pure ()
  Just (before, facts) <- expectRight =<< run app (Calls.inspectSelection selection.assignmentId)
  beforeRoot <- expectRight =<< run app (Roots.inspectRoot root)
  let invalid = if reconcile then before & #unknown .~ noAttempts else before & #active .~ noAttempts
  run
    app
    ( runTransaction
        ( Tx.statement
            (toJSON invalid)
            ( preparable
                "UPDATE shikigami.execution_selections SET state=$1 WHERE assignment_id='counter-refusal'"
                (E.param (E.nonNullable E.jsonb))
                D.noResult
            )
        )
    )
  result <- run app (if reconcile then runTransaction (Calls.reconcileSelectionCallTx receipt terminal) else Calls.finishSelectionCall receipt terminal)
  assertBool "count underflow refused" (case result of Left (Calls.CallResourcesRefused (InvalidResourceRequest _)) -> True; _ -> False)
  run app (Calls.inspectSelection selection.assignmentId) >>= (@?= Right (Just (invalid, facts)))
  afterRoot <- expectRight =<< run app (Roots.inspectRoot root)
  afterRoot @?= beforeRoot

fixtureAssignment :: AssignmentText.Text -> AssignmentKey
fixtureAssignment = either (error . show) id . parseAssignmentKey

fixtureOwner :: ClaimText.Text -> Claim.ClaimOwner
fixtureOwner value = either (error . show) id (Claim.parseClaimOwner value)

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

-- Positive admissions and inspection precede each isolated application-row
-- mutation. A valid second call prevents silently dropping the bad list member.
data CorruptSelectionRow = AssignmentRow | CallRow

malformedSelectionRow :: DatabaseFixture -> CorruptSelectionRow -> IO ()
malformedSelectionRow fixture row = withRuntime fixture \app _ _ -> do
  now <- getCurrentTime
  root <- seed app now []
  let catalog = mustRight (modelCatalog [])
      fallback = mustRight (defaultBinding stubModel Options.emptyOptions)
      selection = mustRight (resolveExecutionSelection (fixtureAssignment "corrupt-selection") catalog (Right fallback) Nothing Nothing Nothing Nothing (Just root) now)
      limits = mustRight (Calls.callLimitsFor selection Nothing)
      request = AttemptRequest (fixtureAttemptId "corrupt-selection-1") (fixtureOperationId "corrupt-operation") (Map.fromList [(ActiveWork, fixtureAmount 1), (ModelAttempts, fixtureAmount 1), (Tokens, fixtureAmount 10), (CostMicroUsd, fixtureAmount 0)]) EnforcedCeiling
      terminal = Calls.CallOutcome Calls.CallTerminal (Map.fromList [(Tokens, fixtureAmount 3), (CostMicroUsd, fixtureAmount 0)]) [] Nothing Nothing Nothing
      reserve call = run app (Calls.reserveSelectionCall selection limits call (ExecutionValue.executionDigest "corrupt-fingerprint") now)
  admitted <- expectRight =<< reserve request
  receipt <- case admitted of Calls.NewCall value -> pure value; _ -> assertFailure "new admitted call expected"
  _ <- expectRight =<< reserve (request & #attemptId .~ fixtureAttemptId "corrupt-selection-2")
  Just (_, calls) <- expectRight =<< run app (Calls.inspectSelection selection.assignmentId)
  length calls @?= 2
  beforeRoot <- expectRight =<< run app (Roots.inspectRoot root)
  run
    app
    ( runTransaction
        ( Tx.sql
            ( case row of
                AssignmentRow -> "UPDATE shikigami.execution_selections SET state='{}'::jsonb"
                CallRow -> "UPDATE shikigami.execution_selection_calls SET state='{}'::jsonb WHERE ordinal=1"
            )
        )
    )
  run app (Calls.inspectSelection selection.assignmentId) >>= (@?= Left Calls.CallStateCorrupt)
  reserve request >>= (@?= Left Calls.CallStateCorrupt)
  run app (Calls.finishSelectionCall receipt terminal) >>= (@?= Left Calls.CallStateCorrupt)
  run app (runTransaction (Calls.reconcileSelectionCallTx receipt terminal)) >>= (@?= Left Calls.CallStateCorrupt)
  run app (Roots.inspectRoot root) >>= (@?= Right beforeRoot)
  let other = fixtureRootId "selection-coupled-publication"
      insert =
        preparable
          "INSERT INTO shikigami.execution_roots(root_id,state) VALUES ($1,$2)"
          (contrazip2 (E.param (E.nonNullable E.text)) (E.param (E.nonNullable E.jsonb)))
          D.noResult
  run
    app
    ( runTransaction do
        Tx.statement (executionRootIdText other, toJSON beforeRoot) insert
        Calls.finishSelectionCallTx receipt terminal
    )
    >>= (@?= Left Calls.CallStateCorrupt)
  run app (Roots.inspectRoot other) >>= (@?= Left RootMissing)
  run app (Roots.inspectRoot root) >>= (@?= Right beforeRoot)
  run
    app
    ( runTransaction
        ( Tx.sql
            ( case row of
                AssignmentRow -> "ALTER TABLE shikigami.execution_selections RENAME TO fixture_unavailable_selections"
                CallRow -> "ALTER TABLE shikigami.execution_selection_calls RENAME TO fixture_unavailable_calls"
            )
        )
    )
  unavailable <- runAppIO app (Calls.inspectSelection selection.assignmentId)
  assertBool "SQL failure remains an outer store error" (case unavailable of Left _ -> True; _ -> False)

fixtureModelAlias :: AliasText.Text -> Alias.ModelAlias
fixtureModelAlias = either (error . show) id . Alias.parseModelAlias

compareUsage :: KirokuStore -> WorkflowId -> IO Usage.Report
compareUsage db wid = do
  report <- expectRight =<< Usage.readRunUsage db wid 0
  Just first <- expectRight =<< Index.lookupFirstAdmission db wid
  let readSelected grants = expectRight =<< Pool.use db.pool (Sessions.transaction Sessions.RepeatableRead Sessions.Read (Usage.readOperationsTx grants))
      grant = Usage.OperationsGrant wid first
  selected <- expectRight =<< readSelected [grant]
  selected.totals @?= report.summary
  readSelected [grant, grant] >>= (@?= Left Usage.Invalid)
  readSelected [Usage.OperationsGrant wid (first {Index.sequenceNumber = first.sequenceNumber + 1})] >>= (@?= Left Usage.Missing)
  pure report
