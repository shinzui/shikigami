{-# LANGUAGE DataKinds #-}

module Shikigami.WorkerSessionCapabilitySpec (tests, withConfiguredCapabilityFixture) where

import Baikai.Options (emptyOptions)
import Control.Exception (SomeException, try)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as Lazy
import Data.Generics.Labels ()
import Data.IORef
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as AliasText
import Data.Text qualified as AssignmentText
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Encoding
import Data.Time (addUTCTime)
import Data.UUID qualified as UUID
import Effectful (Eff, runEff)
import Effectful.Error.Static (runErrorNoCallStack)
import Keiro.Workflow (PatchId (..), Workflow, WorkflowJournalEvent (..), WorkflowName, WorkflowOutcome (Completed, ContinuedAsNew, Suspended), WorkflowRunOptions (..), appendJournalEntry, continueAsNew, loadStepIndex, runWorkflowWith, unWorkflowId)
import Keiro.Workflow.Awakeable (AwakeableId (..), awakeableIdText, awakeableIdToUuid)
import Keiro.Workflow.Awakeable.Schema qualified as Awakeable
import Keiro.Workflow.Gc (WorkflowGcPolicy (..), gcWorkflowsOnce)
import Keiro.Workflow.Instance (lookupInstance)
import Kioku.Id (genSessionId)
import Kiroku.Store.Connection (KirokuStore (..), withStore)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (CoordinatingSkill, Flow))
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Delegate.Context (DelegateCtx (..))
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.RunJob (RunJob (..), runJobWorkflowId)
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Authority (Authority, AuthorityFailure (..), DecisionSource (DecidedByFixture), allowAllForTests)
import Shikigami.Authority qualified as Authority
import Shikigami.Behavior.Provider.Coordinate qualified as Coordinate
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Capability.Overlay (emptyResolvedCapabilitySet)
import Shikigami.Decision.Contract (ModelAlias, ModelDescriptor (..))
import Shikigami.Decision.Contract qualified as Model
import Shikigami.Decision.ModelAlias qualified as Alias
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Directory (disabledDirectoryHandle)
import Shikigami.Execution.AssignmentKey (AssignmentKey, parseAssignmentKey)
import Shikigami.Execution.Coordinate qualified as ExecutionValue
import Shikigami.Execution.Driver qualified as Driver
import Shikigami.Execution.Executor (BoundTool (..))
import Shikigami.Execution.Executor qualified as Executor
import Shikigami.Execution.Identity (OperationId)
import Shikigami.Execution.Policy (ContextProvenance (..), ContextView (..), ModelOperationInput (..))
import Shikigami.Execution.Policy.Limits (PolicyNumber (..))
import Shikigami.Execution.Policy.Types (defaultHarnessPolicy)
import Shikigami.Execution.Quantity (parseResourceAmount)
import Shikigami.Execution.Resources (Admission (..))
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.Runner (OperationContext (..))
import Shikigami.Execution.Selection (ExecutionSelection (..), SelectionSource (ProcessDefault), defaultBinding, resolveExecutionSelection)
import Shikigami.Execution.SelectionRuntime (assignmentIdFor)
import Shikigami.Execution.Store qualified as Execution
import Shikigami.Execution.Tools (NativeToolFactory (..))
import Shikigami.Execution.Transcript qualified as Replay
import Shikigami.ExecutionDriver.Generated.WorkflowRuntime qualified as DriverGenerated
import Shikigami.ExecutionTranscriptSpec qualified as TranscriptFixture
import Shikigami.Fixture.ExecutionIdentity (fixtureOperationId)
import Shikigami.Flow.Routing qualified as Routing
import Shikigami.Flow.Workers qualified as Flow
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Prelude hiding ((.=))
import Shikigami.RouterWorkflowSpec qualified as Fixture
import Shikigami.StateRevision (StateRevision, initialRevision, parseRevision)
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.Trigger.Schedule (parseCron)
import Shikigami.WorkerSession.Capability
import Shikigami.WorkerSession.Handoff (HandoffReview (HandoffReview), TransferServices (..))
import Shikigami.WorkerSession.Identity (sessionWorkflowId, sessionWorkflowName)
import Shikigami.WorkerSession.Input (InstructionText, SessionLimit (..), parseInstructionText)
import Shikigami.WorkerSession.Input qualified as WorkerInput
import Shikigami.WorkerSession.Position (MessagePosition, parseMessagePosition)
import Shikigami.WorkerSession.Store qualified as Store
import Shikigami.WorkerSession.Tools qualified as Tools
import Shikigami.WorkerSession.Types qualified as Session
import Shikigami.WorkerSession.Workflow (SessionRuntime (..))
import Shikigami.WorkerSession.Workflow qualified as Sessions
import Shikigami.WorkerSessionSpec qualified as SessionFixture
import Shikigami.WorkerSessionStoreSpec (checkpointVersion, fixtureCheckpoints, withConfiguredFixture, withFixture)
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import Shikumi.Error (ShikumiError)
import Shikumi.LLM (runLLM)
import Shikumi.Tool (SomeTool (DynTool), lowerSomeTool, runErasedOutput)
import Shikumi.Tool.Output (ToolOutput (..))
import System.Mem (performGC)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "WorkerSessionCapability"
    [ testCase "native listener owner identities retain historical wire bytes" do
        let listener = Session.SessionListener (AwakeableId UUID.nil) (either (error . show) id (WorkerInput.parseWorkflowGeneration 3)) (knownWorkflowName "listener-name") (knownWorkflowId "listener-historical") initialRevision
            historical = "{\"after\":0,\"generation\":3,\"ownerId\":\"listener-historical\",\"ownerName\":\"listener-name\",\"token\":\"00000000-0000-0000-0000-000000000000\"}"
        Aeson.encode listener @?= historical
        Aeson.eitherDecode historical @?= Right listener,
      testCase "an idle worker closes once and recovery reads the exact owner key" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          grant <- permit env host scope authorizer
          let session = Session.sessionIdFor admission
              op = fixtureOperationId "operation_worker"
              cancel key revision epoch = run env (executeCommand host authorizer grant key (CancelWorker session (fixtureRevision revision) (fixtureRevision epoch)))
              observed key = run env (runTransaction (Store.closedByTx session initialRevision initialRevision key))
          observed op >>= (@?= False)
          cancel op 1 0 >>= (@?= Left Session.SessionRevisionConflict)
          cancel op 0 1 >>= either (const (pure ())) (const (assertFailure "accepted wrong worker epoch"))
          closed <- expectRight =<< cancel op 0 0
          case closed of
            WorkerClosed state -> state.phase @?= Session.Cancelled
            _ -> assertFailure "missing close acknowledgement"
          observed op >>= (@?= True)
          observed (fixtureOperationId "unrelated") >>= (@?= False)
          cancel op 0 0 >>= (@?= Right closed),
      testCase "admitted commands retain acknowledgements across objective changes and reject fresh revoked writes" $
        withCapabilityFixture fixture \env admission host scope authorizer revoked _ -> do
          grant <- permit env host scope authorizer
          let session = Session.sessionIdFor admission
              input = SendWorker session (fixtureRevision 0) (fixtureRevision 0) (draft "PRIVATE_COMMAND")
          first <- expectRight =<< run env (executeCommand host authorizer grant (fixtureOperationId "send") input)
          case first of MessageAcceptedReply Accepted _ -> pure (); _ -> assertFailure (show first)
          let unavailable = host & #services . #sessions . #checkpoints .~ Nothing
          replayWithoutProvider <- expectRight =<< run env (executeCommand unavailable authorizer grant (fixtureOperationId "send") input)
          case replayWithoutProvider of MessageAcceptedReply AlreadyAccepted _ -> pure (); _ -> assertFailure (show replayWithoutProvider)
          replay <- expectRight =<< run env (executeCommand host authorizer grant (fixtureOperationId "send") input)
          case replay of MessageAcceptedReply AlreadyAccepted _ -> pure (); _ -> assertFailure (show replay)
          run env (executeCommand host authorizer grant (fixtureOperationId "send") (SendWorker session (fixtureRevision 0) (fixtureRevision 0) (draft "changed"))) >>= (@?= Left Session.MessageConflict)
          run env (executeCommand host authorizer grant (fixtureOperationId "stale") (SendWorker session (fixtureRevision 1) (fixtureRevision 0) (draft "stale" & #objectiveRevision .~ (fixtureRevision 99)))) >>= (@?= Left Session.SessionOwnerRefused)
          let reviewed = HandoffReview session (fixtureRevision 1) (fixtureRevision 0) (fixtureOperationId "transfer")
              recover = run env (executeReviewedHandoff host authorizer grant (fixtureOperationId "guarded") reviewed)
          recover >>= (@?= Left Session.SessionRevisionConflict)
          writeIORef revoked True
          recover >>= (@?= Left Session.SessionOwnerRefused)
          run env (executeCommand host authorizer grant (fixtureOperationId "revoked") (SendWorker session (fixtureRevision 1) (fixtureRevision 0) (draft "no"))) >>= (@?= Left Session.SessionOwnerRefused)
          Just (state, _) <- expectRight =<< run env (Store.inspectSession session)
          state.nextSequence @?= (fixtureRevision 1),
      testCase "retry repairs driver registration after a mailbox acceptance acknowledgement was lost" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          let session = Session.sessionIdFor admission
          access <- expectRight =<< run env (Store.authorizeSession session admission.context.identity (pure (Right ())))
          _ <- expectRight =<< run env (Store.acceptMessage access (fixtureRevision 0) (fixtureRevision 0) (fixtureOperationId "send-before-registration") (Session.Instruction V1 Session.FollowUp (fixtureInstruction "retained") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
          run env (lookupInstance sessionWorkflowName (sessionWorkflowId session)) >>= (@?= Nothing)
          grant <- permit env host scope authorizer
          reply <- expectRight =<< run env (executeCommand host authorizer grant (fixtureOperationId "send-before-registration") (SendWorker session (fixtureRevision 0) (fixtureRevision 0) (draft "retained")))
          case reply of MessageAcceptedReply AlreadyAccepted _ -> pure (); _ -> assertFailure (show reply)
          registered <- run env (lookupInstance sessionWorkflowName (sessionWorkflowId session))
          assertBool "registered for the common resume registry" (isJust registered)
          entries <- run env (loadStepIndex sessionWorkflowName (sessionWorkflowId session) 0)
          Map.lookup "ingest-session" entries @?= Just (Aeson.object ["sessionId" .= session]),
      testCase "find reuses the admitted session after parent rotation without replacing frozen context" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          nextMemory <- genSessionId
          let rotated = scope & #run . #runId .~ knownWorkflowId "rotated-parent" & #run . #sessionId .~ nextMemory & #context . #sessionId .~ Just nextMemory
              authority = CoordinationAuthority (\_ -> pure (Right (Just rotated))) (\_ ref -> pure (if ref == scopeFingerprint rotated then Right rotated else Left "missing"))
              nextHost = CoordinationHost host.services authority
          grant <- permit env nextHost rotated authorizer
          result <- expectRight =<< run env (executeCommand nextHost authorizer grant (fixtureOperationId "find-again") (FindWorker admission.scope.workerKey))
          case result of WorkerFound state -> state.sessionId @?= Session.sessionIdFor admission; _ -> assertFailure (show result)
          access <- expectRight =<< run env (Store.authorizeSession (Session.sessionIdFor admission) admission.context.identity (pure (Right ())))
          original <- expectRight =<< run env (Store.loadAdmission access)
          original.context.sessionId @?= admission.context.sessionId,
      testCase "foreign sessions and a scope count reset refuse without changing accepted work" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          grant <- permit env host scope authorizer
          run env (executeCommand host authorizer grant (fixtureOperationId "foreign") (InspectWorker (Session.workerSessionId "foreign") (fixturePosition (-1)) WorkerInput.firstAssignmentPageSize)) >>= (@?= Left Session.SessionMissing)
          let slot = head scope.workers & #workerKey .~ WorkerInput.workerCoordinate "another-worker" & #sessionId .~ Nothing
              bounded = scope & #workers .~ [slot] & #maximumSessions .~ (fixtureLimit 1)
              authority = CoordinationAuthority (\_ -> pure (Right (Just bounded))) (\_ _ -> pure (Right bounded))
              restricted = CoordinationHost host.services authority
          limited <- permit env restricted bounded authorizer
          run env (executeCommand restricted authorizer limited (fixtureOperationId "excess-session") (FindWorker (WorkerInput.workerCoordinate "another-worker"))) >>= (@?= Left Session.SessionLimitExceeded),
      testCase "Flow event waits wake atomically and replay one retained event page" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          let session = Session.sessionIdFor admission
              body = Flow.runWorkers (Just host) authorizer scope.run (Right (Just (scopeFingerprint scope))) (Flow.awaitEvents (declarationCoordinate "findings") session (fixtureRevision 0) (fixtureLimit 100))
              drive = run env (runWorkflowWith (shikigamiWorkflowRunOptions env) flowName scope.run.runId body)
          drive >>= (@?= Suspended)
          grant <- permit env host scope authorizer
          _ <- expectRight =<< run env (executeCommand host authorizer grant (fixtureOperationId "send") (SendWorker session (fixtureRevision 1) (fixtureRevision 0) (draft "finding")))
          result <- drive
          case result of Completed (Right [_]) -> pure (); _ -> assertFailure (show result)
          drive >>= (@?= result)
          Just (state, _) <- expectRight =<< run env (Store.inspectSession session)
          state.nextSequence @?= (fixtureRevision 1),
      testCase "a listener journal conflict rolls back its wake and accepted message together" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          let session = Session.sessionIdFor admission
              body = Flow.runWorkers (Just host) authorizer scope.run (Right (Just (scopeFingerprint scope))) (Flow.awaitEvents (declarationCoordinate "findings") session (fixtureRevision 0) (fixtureLimit 100))
              workflow = scope.run.runId
          run env (runWorkflowWith (shikigamiWorkflowRunOptions env) flowName workflow body) >>= (@?= Suspended)
          token <- listenerToken env scope
          now <- getCurrentTime
          run env (appendJournalEntry flowName workflow (StepRecorded ("awk:" <> awakeableIdText token) (Aeson.String "conflict") now))
          grant <- permit env host scope authorizer
          run env (executeCommand host authorizer grant (fixtureOperationId "send") (SendWorker session (fixtureRevision 1) (fixtureRevision 0) (draft "rolled back"))) >>= (@?= Left Session.SessionStorageUnavailable)
          Just (state, _) <- expectRight =<< run env (Store.inspectSession session)
          state.revision @?= (fixtureRevision 1)
          state.eventCursor @?= (fixtureRevision 0)
          run env (runTransaction (Awakeable.lookupAwakeableStatusTx (awakeableIdToUuid token))) >>= (@?= Just Awakeable.Pending),
      testCase "an old listener cannot signal a rotated coordinator generation" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          let session = Session.sessionIdFor admission
              workflow = scope.run.runId
              options = shikigamiWorkflowRunOptions env
              body = Flow.runWorkers (Just host) authorizer scope.run (Right (Just (scopeFingerprint scope))) (Flow.awaitEvents (declarationCoordinate "findings") session (fixtureRevision 0) (fixtureLimit 100))
          run env (runWorkflowWith options flowName workflow body) >>= (@?= Suspended)
          token <- listenerToken env scope
          run env (runWorkflowWith options flowName workflow (continueAsNew (Aeson.object []) :: Eff (Workflow : AppEffects) ())) >>= (@?= ContinuedAsNew)
          grant <- permit env host scope authorizer
          _ <- expectRight =<< run env (executeCommand host authorizer grant (fixtureOperationId "send") (SendWorker session (fixtureRevision 1) (fixtureRevision 0) (draft "new fact")))
          successor <- run env (loadStepIndex flowName workflow 1)
          Map.lookup ("awk:" <> awakeableIdText token) successor @?= Nothing,
      testCase "a collected listener cannot poison the retained session mailbox" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          let session = Session.sessionIdFor admission
              workflow = scope.run.runId
              body = Flow.runWorkers (Just host) authorizer scope.run (Right (Just (scopeFingerprint scope))) (Flow.awaitEvents (declarationCoordinate "findings") session (fixtureRevision 0) (fixtureLimit 100))
          run env (runWorkflowWith (shikigamiWorkflowRunOptions env) flowName workflow body) >>= (@?= Suspended)
          token <- listenerToken env scope
          now <- getCurrentTime
          run env (appendJournalEntry flowName workflow (WorkflowCompleted now))
          _ <- run env (gcWorkflowsOnce (addUTCTime 1 now) (WorkflowGcPolicy 0 10))
          run env (Awakeable.lookupAwakeable (awakeableIdToUuid token)) >>= (@?= Nothing)
          access <- expectRight =<< run env (Store.authorizeSession session admission.context.identity (pure (Right ())))
          _ <- expectRight =<< run env (Store.acceptMessage access (fixtureRevision 1) (fixtureRevision 0) (fixtureOperationId "after-gc") (Session.Instruction V1 Session.FollowUp (fixtureInstruction "retained") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
          Just (state, _) <- expectRight =<< run env (Store.inspectSession session)
          state.eventCursor @?= (fixtureRevision 1),
      testCase "coordinating Skills require admitted scope and retain a worker tool instead of running a fixed supervisor" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          behavior <- newBehaviorEnv
          let declaration = scope.agent & #behavior .~ CoordinatingSkill (declarationCoordinate ("test/fixtures/durable-skill"))
              acceptedScope requested =
                scope
                  & #run
                  .~ requested
                  & #agent
                  .~ declaration
                  & #context
                  . #sessionId
                  .~ Just requested.sessionId
                  & #context
                  . #executionRootId
                  .~ requested.rootId
                  & #context
                  . #executionPermissions
                  .~ requested.permittedAliases
              authority = CoordinationAuthority (\requested -> pure (Right (Just (acceptedScope requested)))) (\requested ref -> pure (if scopeFingerprint (acceptedScope requested) == ref then Right (acceptedScope requested) else Left "unknown scope"))
              selected = host & #authority .~ authority
              dependencies =
                Fixture.routerDeps env behavior (Routing.RoutingRuntime (\_ -> fail "unexpected routing") (\_ _ _ -> fail "unexpected routing")) [declaration]
                  & #coordination
                  .~ Just selected
                  & #actionAuthority
                  .~ authorizer
              job key =
                Fixture.routerJob key
                  & #agentName
                  .~ declaration.name
                  & #identity
                  .~ admission.context.identity
                  & #lineage
                  .~ admission.context.lineage
                  & #executionRootId
                  .~ admission.context.executionRootId
              execution input = Replay.executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId input)))
              drive deps input = run env (runWorkflowWith (shikigamiWorkflowRunOptions env) Agent.agentRunWorkflowName (runJobWorkflowId input) (Agent.agentRunWorkflow deps (Just input)))
          let allowed = job "coordinator-admitted"
          drive dependencies allowed >>= (@?= Suspended)
          access <- expectRight =<< run env (Execution.authorizeReplay (execution allowed) admission.context.identity (pure (Right ())))
          (snapshot, _) <- expectRight =<< run env (Execution.loadExecution access)
          assertBool "admitted worker tool is frozen" (any (\binding -> binding.name == Replay.executionCoordinate "workers") snapshot.toolBindings)
          let refused = job "coordinator-no-authority"
          denied <- drive (dependencies & #coordination .~ Nothing) refused
          case denied of Completed (Left _) -> pure (); _ -> assertFailure (show denied)
          run env (Execution.inspectExecution (execution refused)) >>= (@?= Right Nothing),
      testCase "new parent permissions cannot widen the frozen worker delegation" $
        withCapabilityFixture fixture \env admission host scope authorizer _ _ -> do
          let narrowed = scope & #run . #permittedAliases .~ Just (map fixtureModelAlias ["other-model"]) & #context . #executionPermissions .~ Just (map fixtureModelAlias ["other-model"])
              authority = CoordinationAuthority (\_ -> pure (Right (Just narrowed))) (\_ _ -> pure (Right narrowed))
              selected = host & #authority .~ authority
          grant <- permit env selected narrowed authorizer
          run env (executeCommand selected authorizer grant (fixtureOperationId "disjoint-permissions") (SendWorker (Session.sessionIdFor admission) (fixtureRevision 0) (fixtureRevision 0) (draft "refused"))) >>= (@?= Left Session.SessionOwnerRefused)
          Just (state, _) <- expectRight =<< run env (Store.inspectSession (Session.sessionIdFor admission))
          state.nextSequence @?= (fixtureRevision 0),
      testCase "accepted worker schemas retain their original command set during checkpoint reconciliation rollout" $
        withCapabilityFixture fixture \_env admission host scope authorizer _ _ -> do
          snapshot <- snapshotFor scope
          let factory = Tools.coordinationTools (Just host) authorizer
          [described] <- expectRight =<< factory.describe snapshot
          let currentSchema = case described.tool of DynTool _ _ value _ _ -> value; _ -> error "native worker tool must be dynamic"
              legacySchema = case currentSchema of
                Aeson.Object fields -> case KeyMap.lookup "properties" fields of
                  Just (Aeson.Object properties) ->
                    let oldTags = ["FindWorker", "SendWorker", "InspectWorker", "ReadWorkerEvents", "ReadWorkerResult", "InterruptWorker", "CancelWorker", "TransferWorker", "ReconcileWorker", "IntegrateWorkerEvents"] :: [Text]
                        next = KeyMap.insert "tag" (Aeson.object ["type" .= ("string" :: Text), "enum" .= oldTags]) (KeyMap.delete "previousOperation" (KeyMap.delete "revalidation" properties))
                     in Aeson.Object (KeyMap.insert "properties" (Aeson.Object next) fields)
                  _ -> error "worker properties missing"
                _ -> error "worker schema missing"
              binding = described.binding & #schemaDigest .~ ExecutionValue.executionDigestFor "shikigami.tool-schema/1" legacySchema
              accepted = snapshot & #toolBindings .~ [binding]
              context = OperationContext accepted.executionId (fixtureOperationId "trusted-old-operation") (fixtureOperationId "trusted-old-key") (ExecutionValue.executionDigest "fingerprint") (ExecutionValue.executionDigest "scope")
              command = Aeson.object ["tag" .= ("ReconcileWorkerCheckpoint" :: Text), "sessionId" .= Session.sessionIdFor admission, "expectedRevision" .= (0 :: Int), "epoch" .= (0 :: Int), "previousOperation" .= fixtureOperationId "old-checkpoint", "revalidation" .= Aeson.object ["objectiveRevision" .= (1 :: Int), "assignmentRevision" .= (1 :: Int), "criteriaRevision" .= (1 :: Int), "statement" .= ("reviewed" :: Text)]]
          [prepared] <- expectRight =<< factory.prepare accepted context (Just (ExecutionValue.executionCoordinate "workers"))
          prepared.binding @?= binding
          bad <- runEff (runErrorNoCallStack @ShikumiError (runLLM (runErasedOutput prepared.tool command)))
          case bad of Right (Left _) -> pure (); _ -> assertFailure "accepted old menu gained a new mutation",
      testCase "continuing followup compacts and resumes with retained findings queued messages and deduplicated native control" $
        continuingRecoveryCase fixture,
      testCase "native tools pin a scope across replay and never accept model operation or root coordinates" $
        withCapabilityFixture fixture \env admission host scope authorizer _ current -> do
          snapshot <- snapshotFor scope
          let factory = Tools.coordinationTools (Just host) authorizer
          [described] <- expectRight =<< factory.describe snapshot
          let accepted = snapshot & #toolBindings .~ [described.binding] & #offeredTools .~ toJSON [lowerSomeTool described.tool]
              context = OperationContext accepted.executionId (fixtureOperationId "trusted-operation") (fixtureOperationId "trusted-key") (ExecutionValue.executionDigest "fingerprint") (ExecutionValue.executionDigest "scope")
              input = toJSON (SendWorker (Session.sessionIdFor admission) (fixtureRevision 0) (fixtureRevision 0) (draft "PRIVATE_NATIVE_INSTRUCTION"))
          [prepared] <- expectRight =<< factory.prepare accepted context (Just (ExecutionValue.executionCoordinate "workers"))
          output <- executeTool prepared input
          writeIORef current Nothing
          [reacquired] <- expectRight =<< factory.prepare accepted context (Just (ExecutionValue.executionCoordinate "workers"))
          replay <- executeTool reacquired input
          acceptedReply output @?= Accepted
          acceptedReply replay @?= AlreadyAccepted
          let forged = case input of Aeson.Object fields -> Aeson.Object (KeyMap.insert "operationId" (Aeson.String "model-chosen") fields); other -> other
          bad <- runEff (runErrorNoCallStack @ShikumiError (runLLM (runErasedOutput reacquired.tool forged)))
          case bad of Right (Left _) -> pure (); _ -> assertFailure "model operation key accepted"
          inspection <- expectRight =<< run env (Store.inspectSessionPage (Session.sessionIdFor admission) (fixturePosition (-1)) 20)
          assertBool "operator metadata has no private instruction" (not ("PRIVATE_NATIVE_INSTRUCTION" `Text.isInfixOf` Text.pack (show (Aeson.encode inspection))))
          Aeson.eitherDecode (Aeson.encode accepted) @?= Right accepted
    ]

-- Exercise the assignment workflow, compaction driver and native command owner
-- together. Every drive reconstructs persisted state through fresh store effects.
continuingRecoveryCase :: DatabaseFixture -> IO ()
continuingRecoveryCase fixture =
  withConfiguredCapabilityFixture fixture (\admission -> admission & #context . #executionPermissions .~ Just [fixtureModelAlias "__process_default__"]) \env admission host scope authorizer _ current -> do
    snapshot <- snapshotFor scope
    let factory = Tools.coordinationTools (Just host) authorizer
        session = Session.sessionIdFor admission
        runtime = host.services.sessions
        drive = run env (runWorkflowWith (shikigamiWorkflowRunOptions env) sessionWorkflowName (sessionWorkflowId session) (Sessions.sessionWorkflow runtime (Just (Sessions.WorkerSessionStart session))))
        inspectSession = do Just (state, _) <- expectRight =<< run env (Store.inspectSession session); pure state
        rootId = fromMaybe (error "fixture root missing") scope.run.rootId
    [described] <- expectRight =<< factory.describe snapshot
    let accepted = snapshot & #toolBindings .~ [described.binding] & #offeredTools .~ toJSON [lowerSomeTool described.tool]
        commandContext key = OperationContext accepted.executionId (fixtureOperationId key) (fixtureOperationId key) (ExecutionValue.executionDigest "fingerprint") (ExecutionValue.executionDigest "scope")
        send key revision instruction = do
          [tool] <- expectRight =<< factory.prepare accepted (commandContext key) (Just (ExecutionValue.executionCoordinate "workers"))
          executeTool tool (toJSON (SendWorker session revision initialRevision (draft instruction)))
    first <- send "first-assignment" initialRevision "Investigate the dependency."
    acceptedReply first @?= Accepted
    drive >>= (@?= Suspended)
    active <- inspectSession
    firstAssignment <- maybe (fail "first assignment absent") pure active.activeAssignment
    access <- expectRight =<< run env (Store.authorizeSession session admission.context.identity (pure (Right ())))
    firstRow <- expectRight =<< run env (Store.readAssignment access firstAssignment)
    firstChild <- maybe (fail "first child absent") pure firstRow.childWorkflowId
    callbacks <- newIORef (0 :: Int)
    SessionFixture.completeFixtureChild env firstChild callbacks (Aeson.object ["finding" .= ("dependency requires bounded validation" :: Text)])
    drive >>= (@?= ContinuedAsNew)
    drive >>= (@?= Suspended)
    idle <- inspectSession
    _ <- send "second-assignment" idle.revision "Apply the retained finding."
    drive >>= (@?= ContinuedAsNew)
    drive >>= (@?= Suspended)
    working <- inspectSession
    secondAssignment <- maybe (fail "followup absent") pure working.activeAssignment
    secondRow <- expectRight =<< run env (Store.readAssignment access secondAssignment)
    secondChild <- maybe (fail "followup child absent") pure secondRow.childWorkflowId
    assertBool "followup has a distinct child" (secondChild /= firstChild)
    job <- SessionFixture.childJob env secondChild
    findings <- expectRight =<< run env (Store.readAssignmentContext access secondAssignment)
    map (\finding -> finding.receipt.assignmentId) findings @?= [firstAssignment]
    let request = Encoding.decodeUtf8 (Lazy.toStrict (Aeson.encode job.triggerPayload))
    assertBool "accepted request carries earlier work" ("dependency requires bounded validation" `Text.isInfixOf` request)
    queued <- send "queued-after-followup" working.revision "Retain this pending next assignment."
    acceptedReply queued @?= Accepted
    before <- inspectSession
    now <- getCurrentTime
    selection <- expectRight (resolveExecutionSelection (assignmentIdFor (unWorkflowId secondChild)) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing job.executionRequest job.executionPermissions Nothing job.executionRootId now)
    memory <- genSessionId
    let replayContext =
          Replay.ReplayContext
            Replay.RequestContext
            (Just "Apply only accepted instructions.")
            ([Replay.RequestTurn [Replay.TextBlock request] Nothing] <> replicate 6 (Replay.UserTurn [Replay.TextBlock (Text.replicate 500 "x")] Nothing) <> [Replay.UserTurn [Replay.TextBlock "continue"] Nothing])
        -- Leave room for the frozen summary label and the full omitted groups.
        contextLimit = either (error . show) id (parsePolicyNumber (toInteger (Lazy.length (Aeson.encode replayContext)) - 500))
        workerSnapshot =
          TranscriptFixture.summaryConfiguration snapshot
            & #policy
            . #contextBytes
            .~ contextLimit
            & #executionId
            .~ Replay.executionIdFor selection.assignmentId
            & #runId
            .~ secondChild
            & #agent
            .~ job.agentName
            & #identity
            .~ job.identity
            & #sessionId
            .~ memory
            & #selection
            .~ selection
            & #initialContext
            .~ replayContext
    _ <- expectRight =<< run env (Execution.admitExecution workerSnapshot)
    workerAccess <- expectRight =<< run env (Execution.authorizeReplay workerSnapshot.executionId workerSnapshot.identity (pure (Right ())))
    withStore env.connectionSettings (\store -> ensureRunQueue store.pool >>= expectRight)
    (executor, modelCalls, _) <- TranscriptFixture.driverRuntime env False
    let advance = run env (runWorkflowWith (shikigamiWorkflowRunOptions env) DriverGenerated.workflowName (Replay.executionWorkflowId workerSnapshot.executionId) (Driver.executionWorkflow executor (Just (Driver.ExecutionStart workerSnapshot.executionId))))
    advance >>= (@?= ContinuedAsNew)
    advance >>= (@?= Suspended)
    reference <- TranscriptFixture.pendingReference env workerSnapshot
    Executor.executeAcceptedAttempt executor workerSnapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
    advance >>= (@?= ContinuedAsNew)
    advance >>= (@?= ContinuedAsNew)
    length <$> modelCalls >>= (@?= 1)
    -- Crash after accepting the summary, then reacquire the pinned native scope.
    writeIORef current Nothing
    saved <- expectRight =<< run env (Execution.loadExecution workerAccess)
    fst saved @?= workerSnapshot
    ledgerBefore <- expectRight =<< run env (Roots.inspectRoot rootId)
    replay <- send "queued-after-followup" working.revision "Retain this pending next assignment."
    acceptedReply replay @?= AlreadyAccepted
    afterReplay <- inspectSession
    afterReplay @?= before
    ledgerAfter <- expectRight =<< run env (Roots.inspectRoot rootId)
    ledgerAfter @?= ledgerBefore
    (restarted, restartedCalls, _) <- TranscriptFixture.driverRuntime env False
    result <- TranscriptFixture.pumpDriver env restarted workerSnapshot 12
    result.phase @?= Replay.Succeeded
    observed <- modelCalls
    length observed @?= 1
    resumedCalls <- restartedCalls
    length resumedCalls @?= 1
    assertBool "resumed model retains accepted finding" ("dependency requires bounded validation" `Text.isInfixOf` Text.pack (show (Aeson.encode (last resumedCalls))))
    Just (_, _, operations) <- expectRight =<< run env (Execution.inspectExecution workerSnapshot.executionId)
    map (\operation -> operation.specification.kind) operations @?= [Replay.ModelSummary, Replay.ModelTurn]
    regular <- expectRight =<< run env (Execution.readReplayPayload @ModelOperationInput workerAccess "operation-input" (last operations).input)
    assertBool "accepted summary is used after resume" (isJust (regular.provenance >>= (.summary)))
    assertBool "context really omitted old history" (not (null regular.view.omitted))
    finalSession <- inspectSession
    finalSession @?= before
    finalLedger <- expectRight =<< run env (Roots.inspectRoot rootId)
    Map.lookup Resources.ModelAttempts finalLedger.usage.settled @?= Just (either (error . show) id (parseResourceAmount 2))

flowName :: WorkflowName
flowName = knownWorkflowName "fixture.worker-events"

draft :: Text -> WorkerInstruction
draft text = WorkerInstruction (fixtureInstruction text) (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing

permit :: AppEnv -> CoordinationHost -> CoordinationScope -> Authority -> IO CoordinationGrant
permit env host scope authorizer = do
  Just grant <- expectRight =<< run env (resolveGrant host authorizer scope.run (Just (scopeFingerprint scope)))
  pure grant

withCapabilityFixture :: DatabaseFixture -> (AppEnv -> Session.SessionAdmission -> CoordinationHost -> CoordinationScope -> Authority -> IORef Bool -> IORef (Maybe CoordinationScope) -> IO a) -> IO a
withCapabilityFixture fixture = withConfiguredCapabilityFixture fixture id

withConfiguredCapabilityFixture :: DatabaseFixture -> (Session.SessionAdmission -> Session.SessionAdmission) -> (AppEnv -> Session.SessionAdmission -> CoordinationHost -> CoordinationScope -> Authority -> IORef Bool -> IORef (Maybe CoordinationScope) -> IO a) -> IO a
withConfiguredCapabilityFixture fixture configure callback = withConfiguredFixture fixture configure \env admission _ -> do
  memory <- maybe (assertFailure "missing parent session" >> fail "missing parent session") pure admission.context.sessionId
  version <- checkpointVersion admission
  (checkpoints, _) <- fixtureCheckpoints version False
  let run = CoordinatorRun (knownWorkflowId "capability-parent") admission.context.identity memory admission.context.executionRootId admission.context.executionPermissions
      scope = CoordinationScope V1 run admission.scope.parent (admission.delegator & #behavior .~ CoordinatingSkill (declarationCoordinate ("fixture-coordinator"))) admission.context [WorkerSlot admission.scope.workerKey admission.worker admission.identity admission.objective (Just (Session.sessionIdFor admission))] (fixtureLimit 8) admission.maximumAssignments admission.mailboxLimit
      sessions = SessionRuntime env [admission.delegator & #name .~ fixtureAgentName "worker" & #delegates .~ map fixtureAgentName []] disabledDirectoryHandle (const (pure (Right ()))) (Just (const checkpoints)) Nothing
  current <- newIORef (Just scope)
  revoked <- newIORef False
  let authority = CoordinationAuthority (\requested -> readIORef current <&> \value -> if requested == run then Right value else Left "foreign run") (\requested pinned -> pure (if requested == run && pinned == scopeFingerprint scope then Right scope else Left "retained scope unavailable"))
      host = CoordinationHost (TransferServices sessions Nothing Nothing) authority
      authorizer = Authority.authority DecidedByFixture (\principal action -> do denied <- readIORef revoked; if denied then pure (Left (PolicyDenied "revoked")) else allowAllForTests.decide principal action)
  callback env admission host scope authorizer revoked current

listenerToken :: AppEnv -> CoordinationScope -> IO AwakeableId
listenerToken env scope = do
  entries <- run env (loadStepIndex flowName scope.run.runId 0)
  value <- maybe (assertFailure "listener was not journaled" >> fail "missing listener") pure (Map.lookup "awkid:workers-events-findings" entries)
  case Aeson.fromJSON value of Aeson.Success token -> pure token; Aeson.Error err -> assertFailure err >> fail err

snapshotFor :: CoordinationScope -> IO Replay.ExecutionSnapshot
snapshotFor scope = do
  now <- getCurrentTime
  let alias = case scope.run.permittedAliases of Just (value : _) -> value; _ -> fixtureModelAlias "worker-model"
      descriptor = ModelDescriptor alias (fixtureModelRegistration "1") (Model.modelDescriptorDigest (toJSON ("fixture-model" :: Text))) (Coordinate.providerCoordinate "fixture") (Coordinate.providerCoordinate "fixture") (Coordinate.providerCoordinate "fixture") (Coordinate.providerCoordinate "fixture") Nothing (fixtureModelRegistration "fixture") (fixtureModelRegistration "1")
      selection = ExecutionSelection (fixtureAssignment "coordination-assignment") descriptor (Aeson.object []) (fromMaybe [alias] scope.run.permittedAliases) Nothing scope.run.rootId ProcessDefault now
  pure (Replay.ExecutionSnapshot V1 (Replay.executionIdFor selection.assignmentId) scope.run.runId (fixtureAgentName "coordinator") scope.run.identity scope.run.sessionId selection Nothing (Replay.SkillInstructions (ExecutionValue.executionCoordinate "fixture") "fixture" "fixture") (Replay.ReplayContext Replay.RequestContext Nothing [Replay.RequestTurn [Replay.TextBlock "coordinate"] Nothing]) emptyResolvedCapabilitySet (toJSON ([] :: [Aeson.Value])) defaultHarnessPolicy [] Nothing Nothing Nothing Nothing)

executeTool :: BoundTool -> Aeson.Value -> IO ToolOutput
executeTool tool arguments = expectRight =<< (expectRight =<< runEff (runErrorNoCallStack @ShikumiError (runLLM (runErasedOutput tool.tool arguments))))

acceptedReply :: ToolOutput -> Admission
acceptedReply output = case output.structuredContent >>= \value -> case Aeson.fromJSON @(Either Session.SessionError WorkerReply) value of Aeson.Success result -> Just result; _ -> Nothing of
  Just (Right (MessageAcceptedReply admission _)) -> admission
  _ -> error "expected native acceptance receipt"

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = runAppIO env action >>= either (assertFailure . show) pure

expectRight :: (Show e) => Either e a -> IO a
expectRight = either (\err -> assertFailure (show err) >> fail (show err)) pure

fixtureRevision :: Integer -> StateRevision scope
fixtureRevision value = either (error . show) id (parseRevision value)

fixturePosition :: Integer -> MessagePosition
fixturePosition value = either (error . show) id (parseMessagePosition value)

fixtureInstruction :: Text -> InstructionText
fixtureInstruction value = either (error . show) id (parseInstructionText value)

fixtureLimit :: (SessionLimit a) => Integer -> a
fixtureLimit value = either (error . show) id (parseSessionLimit value)

fixtureAssignment :: AssignmentText.Text -> AssignmentKey
fixtureAssignment = either (error . show) id . parseAssignmentKey

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

fixtureModelAlias :: AliasText.Text -> Alias.ModelAlias
fixtureModelAlias = either (error . show) id . Alias.parseModelAlias

fixtureModelRegistration :: AliasText.Text -> Model.ModelRegistration scope
fixtureModelRegistration = either (error . show) id . Model.parseModelRegistration
