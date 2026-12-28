{-# LANGUAGE DataKinds #-}

module Shikigami.WorkspaceTransferSpec (tests) where

import Baikai.Options (emptyOptions)
import Control.Concurrent.Async (withAsync)
import Control.Exception (bracket)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Functor.Contravariant ((>$<))
import Data.Generics.Labels ()
import Data.IORef
import Data.Map.Strict qualified as Map
import Data.Text qualified as ClaimText
import Data.Text qualified as Text
import Data.Time (addUTCTime)
import Data.UUID.V4 qualified as UUID4
import Effectful (Eff)
import Effectful.Dispatch.Static (unsafeEff_)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Pool.Config qualified as Pool.Config
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow.Types (WorkflowId, unWorkflowId)
import Kioku.Id (genSessionId)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Decl (defaultDelegationBudget)
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Delegate.Context (DelegateCtx (..))
import Shikigami.Agent.Delegate.Depth (DelegationDepth, parseDelegationDepth)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity, compatibilityIdentity, identityText)
import Shikigami.App (AppEffects, AppEnv, runAppIO)
import Shikigami.Authority
import Shikigami.Behavior.Skill (SkillDir (..))
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Capability.Overlay
import Shikigami.Capability.Provider
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Directory (disabledDirectoryHandle)
import Shikigami.Execution.Attempt (JobReference (..))
import Shikigami.Execution.Claim qualified as Claim
import Shikigami.Execution.Coordinate qualified as ExecutionValue
import Shikigami.Execution.Executor qualified as Executor
import Shikigami.Execution.Identity (AttemptId, ExecutionRootId, OperationId)
import Shikigami.Execution.Policy.Types
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.Selection
import Shikigami.Execution.SelectionRuntime qualified as Selection
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Store qualified as Execution
import Shikigami.Execution.Transcript
import Shikigami.Fixture.ExecutionIdentity (fixtureAttemptId, fixtureOperationId, fixtureRootId)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Prelude hiding ((.=))
import Shikigami.RunEvidence.Catalog qualified as Catalog
import Shikigami.StateRevision (StateRevision, advanceRevision, parseRevision)
import Shikigami.StateRevision qualified as Generation
import Shikigami.Trigger.Schedule (parseCron)
import Shikigami.WorkerSession.Checkpoint (ObjectiveVersion (..))
import Shikigami.WorkerSession.Input (InstructionText, SessionLimit (..), parseInstructionText)
import Shikigami.WorkerSession.Input qualified as WorkerInput
import Shikigami.WorkerSession.Store qualified as Sessions
import Shikigami.WorkerSession.Transfer
import Shikigami.WorkerSession.Types hiding (assignmentIdFor)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Allocation
import Shikigami.Workspace.Catalog
import Shikigami.Workspace.CleanupStore (cleanupEligibleTx, listWorkspacesTx)
import Shikigami.Workspace.ConfiguredHost (routedWorkspaceTransfers, workerSiteRun)
import Shikigami.Workspace.ContainedFile (ensurePrivateDirectory, withWorkspaceLock)
import Shikigami.Workspace.FileProvider
import Shikigami.Workspace.Host
import Shikigami.Workspace.InstructionLoader
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Process
import Shikigami.Workspace.ProcessPolicy
import Shikigami.Workspace.ProcessProfileStore
import Shikigami.Workspace.ProcessProvider (ProcessClient (..))
import Shikigami.Workspace.ProcessStore qualified as Processes
import Shikigami.Workspace.Provider (FileReceipt (..), ReceiptState (..), SiteProcess (..), SiteProcessPhase (..))
import Shikigami.Workspace.Rpc
import Shikigami.Workspace.Settings (WorkspaceGrant (..), WorkspaceRepository (..), WorkspaceRevision (..), WorkspaceSettings (..), validateWorkspaceSettings)
import Shikigami.Workspace.Site (WorkerSiteRun (..), WorkerWorkspace (..), WorkspaceSite, parseWorkspaceSite, workerSiteAdmission)
import Shikigami.Workspace.Store qualified as Workspaces
import Shikigami.Workspace.Supervisor
import Shikigami.Workspace.Systemd qualified as Systemd
import Shikigami.Workspace.Transfer
import Shikigami.Workspace.TransferClient
import Shikigami.Workspace.TransferStore qualified as Transfers
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import Shikigami.WorkspaceFileProviderSpec qualified as FileFixture
import Shikigami.WorkspaceRpcSpec (withListener)
import Shikigami.WorkspaceStoreSpec qualified as Fixture
import Shikumi.Tool (mkDynTool)
import Shikumi.Tool.Output (textToolOutput)
import System.Directory (createDirectory, doesFileExist)
import System.FilePath ((</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "workspace concrete transfer owner"
    [ testCase "a site follow-up resumes the session's workspace at the site once the earlier assignment and its effects settle" (siteFollowup fixture),
      testCase "a site transfer freezes the workspace, retains its fence once its effects settle, and admits the successor alone" (siteSuccessor fixture),
      testCase "a site transfer across a partition leaves the workspace frozen and starts the successor in a new one at the explicit base" (sitePartition fixture),
      testCase "same-owner follow-up reuses retained bytes and unknown effects prevent a fresh-copy fallback" $ do
        properties <- Systemd.systemdPropertiesIdentity
        let digest :: WorkspaceCoordinate scope
            digest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")
            policy = ((either (error . show) id . mkProcessPolicy) (ProcessPolicyInput ProcessPolicyV1 (((either (error . show) id . mkProcessImage) (ProcessImageInput (workspaceLocator "/qualified/root") digest (workspaceLocator "/bin/env") (workspaceLocator "/bin/deadline") (workspaceLocator "/qualified/collector")))) properties [((either (error . show) id . mkCommandRule) (CommandRuleInput (workspaceCoordinate "validate") (workspaceCoordinate "/bin/validate") [] (workspaceCoordinate "") Map.empty ((either (error . show) id . parseProcessSeconds) 30) ((either (error . show) id . parseProcessOutputBytes) 1024)))] [(workspaceCoordinate "")] [(workspaceCoordinate "")]))
        withWorkspacePolicy False (Just policy) fixture \env binding context _ _ -> do
          original <- (\admission -> admission & #filePolicy .~ Just transferableFilePolicy) <$> (right =<< loadWorkspaceAdmission binding (Selection.assignmentIdFor (unWorkflowId binding.request.runId)) 65536)
          (profile, _) <- right =<< run env (runTransaction (reserveProcessProfileTx binding (bundleDigest original.instructions) policy (((either (error . show) id . mkIdentityRange) (IdentityRangeInput ((either (error . show) id . parseWorkspaceIdentity) 62000) ((either (error . show) id . parseWorkspaceIdentity) 62001))))))
          run env (runTransaction (readyProcessProfileTx binding profile)) >>= (@?= Right ())
          let runtime = FileRuntime env allowAllForTests (const (pure (Right ()))) (const (pure (Right ()))) (\_ _ _ _ _ -> pure (Right ()))
              input = Aeson.object ["path" .= ("dependency.txt" :: Text)]
          token <- UUID4.nextRandom
          execution <- FileFixture.withAcceptedWorkspaceTool 1 transferredWorkspaceEditAdapter (fixtureAgentName "worker") "overlay__workspace-edit__read" token env original runtime input \snapshot access reference -> do
            Executor.executeAcceptedAttempt (FileFixture.executorForAdapter transferredWorkspaceEditAdapter runtime) snapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
            (_, state) <- right =<< run env (Execution.loadExecution access)
            _ <- right =<< run env (Execution.stopExecution snapshot.identity snapshot.executionId state.revision StopAsFailure (ExecutionPolicyRefused "fixture terminal"))
            pure snapshot.executionId
          parent <- right =<< run env (Sessions.authorizeSession context.sessionId context.actor (pure (Right ())))
          Just (_, first) <- pure binding.request.assignment
          Just (active, _) <- right =<< run env (Sessions.inspectSession context.sessionId)
          _ <- right =<< run env (Sessions.recordResult parent active.revision (fixtureRevision 0) (fixtureOperationId "finish-first") (AssignmentResult V1 first AssignmentFailed (Just execution) Aeson.Null []))
          Just (idle, _) <- right =<< run env (Sessions.inspectSession context.sessionId)
          (_, message) <- right =<< run env (Sessions.acceptMessage parent idle.revision (fixtureRevision 0) (fixtureOperationId "follow-up") (Instruction V1 FollowUp (fixtureInstruction "continue accepted work") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
          (_, started) <- right =<< run env (Sessions.startAssignment parent (advanceRevision idle.revision) (fixtureRevision 0) (fixtureOperationId "start-follow-up") message.assignmentId)
          child <- maybe (fail "missing follow-up child") pure started.childWorkflowId
          now <- getCurrentTime
          memory <- genSessionId
          selection <- right (resolveExecutionSelection (Selection.assignmentIdFor (unWorkflowId child)) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just context.rootId) now)
          let assignment = SkillAssignment Nothing child (fixtureAgentName "worker") binding.request.owner memory selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "host cannot dispatch models")
          catalog <- right (mkWorkspaceCatalog [RepositoryPolicy binding.repository binding.source [binding.base] binding.base binding.policyRevision])
          repository <- right (resolveRepository catalog binding.repository Nothing)
          host <- right (governedWorkspaceHostWithTransfers runtime [transferredWorkspaceEditAdapter runtime] [] (\_ _ admission -> pure (Right admission)) (workspaceLocatorPath binding.storageRoot) (const (pure (Right repository))) (const (pure (Right ()))))
          -- This fixture datum stands for retained accepted work; native owned
          -- writes remain qualified separately by the Linux handoff fixture.
          writeFile (workspaceFiles (workspaceLocatorPath binding.storageRoot) binding </> "dependency.txt") "ACCEPTED_PRIOR_CHANGE\n"
          let operation = fixtureOperationId "uncertain-prior-effect"
              prepared = FileReceipt operation (fixtureAttemptId "prior-actual") (fixtureGeneration 1) digest (workspaceBindingDigest binding) (bundleDigest original.instructions) (workspaceCoordinate "dependency.txt") (workspaceCoordinate "1:2") Nothing digest EditPrepared
          _ <- right =<< run env (runTransaction (Workspaces.reserveWorkspaceEffectTx binding binding.request.owner (fixtureRevision 0) operation digest))
          run env (runTransaction (Workspaces.recordWorkspaceReceiptTx binding prepared)) >>= (@?= Right ())
          host.load assignment >>= \case Left _ -> pure (); Right _ -> assertFailure "unknown effect was bypassed"
          fmap length <$> run env (runTransaction (listWorkspacesTx (workspaceLocatorPath binding.storageRoot) Nothing)) >>= (@?= Right 1)
          run env (runTransaction (Workspaces.recordWorkspaceReceiptTx binding (prepared & #state .~ EditRefused))) >>= (@?= Right ())
          let replaceBinding value = run env (runTransaction (Tx.statement value (preparable "UPDATE shikigami.workspace_bindings SET binding=$1" (E.param (E.nonNullable E.jsonb)) D.noResult)))
          -- A complete binding with a corrupt locator field used to disappear
          -- from the JSON-based lookup and permit a fresh-copy fallback.
          replaceBinding (Aeson.toJSON (binding & #request . #assignment .~ Nothing))
          host.load assignment >>= \case Left _ -> pure (); Right _ -> assertFailure "corrupt retained origin authorized a replacement workspace"
          replaceBinding (Aeson.toJSON binding)
          fmap length <$> run env (runTransaction (listWorkspacesTx (workspaceLocatorPath binding.storageRoot) Nothing)) >>= (@?= Right 1)
          readFile (workspaceFiles (workspaceLocatorPath binding.storageRoot) binding </> "dependency.txt") >>= (@?= "ACCEPTED_PRIOR_CHANGE\n")
          forM_ [("worker_session_messages", "input"), ("worker_session_results", "output")] \(table, field) -> do
            originalMetadata <- run env (runTransaction (Tx.statement first.value (preparable ("SELECT state FROM shikigami." <> table <> " WHERE assignment_id=$1") (E.param (E.nonNullable E.text)) (D.singleRow (D.column (D.nonNullable D.jsonb))))))
            let replaceMetadata value = run env (runTransaction (Tx.statement (first.value, value) (preparable ("UPDATE shikigami." <> table <> " SET state=$2 WHERE assignment_id=$1") ((fst >$< E.param (E.nonNullable E.text)) <> (snd >$< E.param (E.nonNullable E.jsonb))) D.noResult)))
                corrupt = case originalMetadata of Aeson.Object fields -> Aeson.Object (KeyMap.delete field fields); _ -> error "complete prior metadata was not an object"
            replaceMetadata corrupt
            host.load assignment >>= \case Left _ -> pure (); Right _ -> assertFailure "unreadable prior assignment authorized follow-up admission"
            replaceMetadata originalMetadata
          fmap length <$> run env (runTransaction (listWorkspacesTx (workspaceLocatorPath binding.storageRoot) Nothing)) >>= (@?= Right 1)
          admission <- right =<< host.load assignment
          admission.workspace @?= binding.workspace
          run env (runTransaction (Workspaces.inspectWorkspaceTx binding.workspace)) >>= (@?= Right (Just (binding, Ready)))
          admission.owner @?= binding.request.owner
          admission.epoch @?= (fixtureRevision 0)
          host.load assignment >>= (@?= Right admission)
          nextToken <- UUID4.nextRandom
          latest <- FileFixture.withAcceptedWorkspaceTool 1 transferredWorkspaceEditAdapter (fixtureAgentName "worker") "overlay__workspace-edit__read" nextToken env admission runtime input \snapshot access reference -> do
            Executor.executeAcceptedAttempt (FileFixture.executorForAdapter transferredWorkspaceEditAdapter runtime) snapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
            Just operation <- right =<< run env (Execution.inspectOperation reference.operationId)
            result <- maybe (fail "missing follow-up result") pure operation.outcome
            output <- right =<< run env (Execution.readReplayPayload @OperationOutcome access "operation-outcome" result)
            assertBool "follow-up sees accepted work" ("ACCEPTED_PRIOR_CHANGE" `Text.isInfixOf` Text.pack (show (Aeson.encode output)))
            Just (active, _) <- right =<< run env (Sessions.inspectSession context.sessionId)
            _ <- right =<< run env (Sessions.recordResult parent active.revision (fixtureRevision 0) (fixtureOperationId "premature-second-result") (AssignmentResult V1 message.assignmentId AssignmentFailed (Just snapshot.executionId) Aeson.Null []))
            Just (idle, _) <- right =<< run env (Sessions.inspectSession context.sessionId)
            (_, third) <- right =<< run env (Sessions.acceptMessage parent idle.revision (fixtureRevision 0) (fixtureOperationId "third-message") (Instruction V1 FollowUp (fixtureInstruction "continue again") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
            (_, started) <- right =<< run env (Sessions.startAssignment parent (advanceRevision idle.revision) (fixtureRevision 0) (fixtureOperationId "third-start") third.assignmentId)
            thirdRun <- maybe (fail "missing third child") pure started.childWorkflowId
            selection <- right (resolveExecutionSelection (Selection.assignmentIdFor (unWorkflowId thirdRun)) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just context.rootId) now)
            let next = assignment & #runId .~ thirdRun & #selection .~ selection
            host.load next >>= \case Left _ -> pure (); Right _ -> assertFailure "a session result hid an active prior execution"
            (_, state) <- right =<< run env (Execution.loadExecution access)
            _ <- right =<< run env (Execution.stopExecution snapshot.identity snapshot.executionId state.revision StopAsFailure (ExecutionPolicyRefused "fixture terminal"))
            resumed <- right =<< host.load next
            resumed.workspace @?= binding.workspace
            pure thirdRun
          effective <- right =<< run env (runTransaction (Transfers.currentWorkspaceRequestTx binding))
          fmap (.runId) effective @?= Just latest
          run env (runTransaction (inspectProcessProfileTx binding.workspace)) >>= (@?= Right (Just (profile, ProfileReady))),
      testCase "successor host admits the real retained child and exact read adapter without reallocating or provisioning" $ do
        properties <- Systemd.systemdPropertiesIdentity
        let digest :: WorkspaceCoordinate scope
            digest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")
            policy = ((either (error . show) id . mkProcessPolicy) (ProcessPolicyInput ProcessPolicyV1 (((either (error . show) id . mkProcessImage) (ProcessImageInput (workspaceLocator "/qualified/root") digest (workspaceLocator "/bin/env") (workspaceLocator "/bin/deadline") (workspaceLocator "/qualified/collector")))) properties [((either (error . show) id . mkCommandRule) (CommandRuleInput (workspaceCoordinate "validate") (workspaceCoordinate "/bin/validate") [] (workspaceCoordinate "") Map.empty ((either (error . show) id . parseProcessSeconds) 30) ((either (error . show) id . parseProcessOutputBytes) 1024)))] [(workspaceCoordinate "")] [(workspaceCoordinate "")]))
        withTransferPolicy (Just policy) fixture \env binding intent supervisor _ -> do
          original <- right =<< loadWorkspaceAdmission binding (Selection.assignmentIdFor (unWorkflowId binding.request.runId)) 65536
          (profile, _) <- right =<< run env (runTransaction (reserveProcessProfileTx binding (bundleDigest original.instructions) policy (((either (error . show) id . mkIdentityRange) (IdentityRangeInput ((either (error . show) id . parseWorkspaceIdentity) 62000) ((either (error . show) id . parseWorkspaceIdentity) 62001))))))
          run env (runTransaction (readyProcessProfileTx binding profile)) >>= (@?= Right ())
          -- Mutable instruction proposals cannot replace the pinned base.
          writeFile (workspaceFiles (workspaceLocatorPath binding.storageRoot) binding </> "AGENTS.md") "MUTABLE_POLICY_PROPOSAL"
          FencedAndSettled proof <- (workspaceTransferProvider supervisor).reconcile intent
          childRun <- establishSuccessor env binding intent proof
          session <- genSessionId
          now <- getCurrentTime
          selection <- right (resolveExecutionSelection (Selection.assignmentIdFor childRun) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just intent.rootId) now)
          let fileRuntime = FileRuntime env allowAllForTests (const (pure (Right ()))) (const (pure (Right ()))) (\_ admission _ kind _ -> pure (if kind == (workspaceCoordinate ("admit")) && map (.text) (bundleFiles admission.instructions) /= ["PINNED_ROOT_POLICY: validate before committing"] then Left "changed instruction identity" else Right ()))
              assignment = SkillAssignment Nothing (knownWorkflowId childRun) intent.newWorker intent.newOwner session selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "host loading cannot call a model")
          catalog <- right (mkWorkspaceCatalog [RepositoryPolicy binding.repository binding.source [binding.base] binding.base binding.policyRevision])
          repository <- right (resolveRepository catalog binding.repository Nothing)
          let hostFor runtime = right (governedWorkspaceHostWithTransfers runtime [transferredWorkspaceEditAdapter runtime] [workspaceEditAdapter runtime, supervisedWorkspaceEditAdapter runtime] (\_ _ admission -> pure (Right admission)) (workspaceLocatorPath binding.storageRoot) (const (pure (Right repository))) (const (pure (Right ()))))
          denied <- hostFor (fileRuntime & #authorizer .~ denyAll)
          denied.load assignment >>= \case Left _ -> pure (); Right _ -> assertFailure "denied successor admitted"
          run env (runTransaction (Workspaces.checkWorkspaceOwnerTx binding intent.newOwner (fixtureRevision 1))) >>= (@?= Left WorkspaceBindingConflict)
          host <- hostFor fileRuntime
          admission <- right =<< host.load assignment
          admission.owner @?= intent.newOwner
          admission.epoch @?= (fixtureRevision 1)
          admission.runId @?= knownWorkflowId childRun
          admission.filePolicy @?= Just transferableFilePolicy
          host.load assignment >>= (@?= Right admission)
          token <- UUID4.nextRandom
          FileFixture.withAcceptedWorkspaceTool 1 transferredWorkspaceEditAdapter intent.newWorker "overlay__workspace-edit__read" token env admission fileRuntime (Aeson.object ["path" .= ("dependency.txt" :: Text)]) \snapshot access reference -> do
            Executor.executeAcceptedAttempt (FileFixture.executorForAdapter transferredWorkspaceEditAdapter fileRuntime) snapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
            (_, state) <- right =<< run env (Execution.loadExecution access)
            state.cursor @?= (fixtureRevision 2)
            Just operation <- right =<< run env (Execution.inspectOperation reference.operationId)
            result <- maybe (fail "missing successor result") pure operation.outcome
            output <- right =<< run env (Execution.readReplayPayload @OperationOutcome access "operation-outcome" result)
            assertBool "successor reads retained accepted bytes" ("old dependency" `Text.isInfixOf` Text.pack (show (Aeson.encode output)))
            parent <- right =<< run env (Sessions.authorizeSession intent.sessionId intent.actor (pure (Right ())))
            Just (active, _) <- right =<< run env (Sessions.inspectSession intent.sessionId)
            assignment <- maybe (fail "missing successor assignment") pure active.activeAssignment
            _ <- right =<< run env (Sessions.recordResult parent active.revision (fixtureRevision 1) (fixtureOperationId "finish-successor") (AssignmentResult V1 assignment AssignmentFailed (Just snapshot.executionId) Aeson.Null []))
            -- Idleness never retires the continuing session's workspace. Once
            -- closed, eligibility follows the successor execution, despite no
            -- terminal original-allocation execution being present.
            run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Right False)
            Just (idle, _) <- right =<< run env (Sessions.inspectSession intent.sessionId)
            (_, nextMessage) <- right =<< run env (Sessions.acceptMessage parent idle.revision (fixtureRevision 1) (fixtureOperationId "successor-followup-message") (Instruction V1 FollowUp (fixtureInstruction "continue successor") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
            (_, nextStarted) <- right =<< run env (Sessions.startAssignment parent (advanceRevision idle.revision) (fixtureRevision 1) (fixtureOperationId "successor-followup-start") nextMessage.assignmentId)
            nextRun <- maybe (fail "missing successor followup child") (pure . unWorkflowId) nextStarted.childWorkflowId
            nextSelection <- right (resolveExecutionSelection (Selection.assignmentIdFor nextRun) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just intent.rootId) now)
            let nextAssignment = assignmentFor nextRun nextSelection
                assignmentFor run selected = SkillAssignment Nothing (knownWorkflowId run) intent.newWorker intent.newOwner session selected Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "host cannot call models")
            host.load nextAssignment >>= \case Left _ -> pure (); Right _ -> assertFailure "live prior successor execution admitted followup"
            _ <- right =<< run env (Execution.stopExecution snapshot.identity snapshot.executionId state.revision StopAsFailure (ExecutionPolicyRefused "fixture terminal"))
            nextAdmission <- right =<< host.load nextAssignment
            nextToken <- UUID4.nextRandom
            FileFixture.withAcceptedWorkspaceTool 1 transferredWorkspaceEditAdapter intent.newWorker "overlay__workspace-edit__read" nextToken env nextAdmission fileRuntime (Aeson.object ["path" .= ("dependency.txt" :: Text)]) \nextSnapshot nextAccess nextReference -> do
              Executor.executeAcceptedAttempt (FileFixture.executorForAdapter transferredWorkspaceEditAdapter fileRuntime) nextSnapshot.identity nextReference >>= (@?= Right Executor.ExecutorDone)
              (_, nextState) <- right =<< run env (Execution.loadExecution nextAccess)
              _ <- right =<< run env (Execution.stopExecution nextSnapshot.identity nextSnapshot.executionId nextState.revision StopAsFailure (ExecutionPolicyRefused "fixture terminal"))
              Just (running, _) <- right =<< run env (Sessions.inspectSession intent.sessionId)
              _ <- right =<< run env (Sessions.recordResult parent running.revision (fixtureRevision 1) (fixtureOperationId "finish-successor-followup") (AssignmentResult V1 nextMessage.assignmentId AssignmentFailed (Just nextSnapshot.executionId) Aeson.Null []))
              pure ()
            Just (finished, _) <- right =<< run env (Sessions.inspectSession intent.sessionId)
            _ <- right =<< run env (Sessions.closeSession parent finished.revision (fixtureRevision 1) (fixtureOperationId "close-successor") AssignmentFailed)
            run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Right True)
          run env (runTransaction (Workspaces.inspectWorkspaceTx binding.workspace)) >>= (@?= Right (Just (binding, Ready)))
          run env (runTransaction (inspectProcessProfileTx binding.workspace)) >>= (@?= Right (Just (profile, ProfileReady)))
          (workspaceTransferProvider supervisor).admitWrite binding.workspace intent.sessionId intent.oldOwner (fixtureRevision 0) (fixtureOperationId "late-original") >>= assertRefused,
      testCase "private peer client recovers one retained fence across service restart and revocation" $ withTransfer fixture \env binding intent runtime _ -> withListener \path listener uid -> do
        let client = workspaceTransferClient (ProcessClient (workspaceLocator path) ((either (error . show) id . parseRpcPeerUserId) uid) ((either (error . show) id . parseRpcRequestSeconds) 3) ((either (error . show) id . parseRpcWaitSeconds) 3))
            serve selected = serveRpc (RpcPolicy [(either (error . show) id . parseRpcPeerUserId) uid] ((either (error . show) id . parseRpcConcurrency) 2) ((either (error . show) id . parseRpcRequestSeconds) 3)) listener (dispatchSupervisorRpc selected)
        proof <- withAsync (serve runtime) \_ -> do
          outcome <- client.reconcile intent
          case outcome of
            FencedAndSettled value -> pure value
            _ -> assertFailure (show outcome) >> fail "missing fence"
        assertBool "full retained coordinates match" (matchesFence intent proof)
        withAsync (serve (runtime & #authorizer .~ denyAll & #replayAuthority .~ const (pure (Left "revoked")))) \_ -> do
          client.reconcile intent >>= (@?= FencedAndSettled proof)
          client.admitWrite binding.workspace intent.sessionId intent.oldOwner (fixtureRevision 0) (fixtureOperationId "late-old") >>= assertRefused
          client.admitWrite binding.workspace intent.sessionId intent.newOwner (fixtureRevision 1) (fixtureOperationId "premature-successor") >>= assertRefused
        run env (runTransaction (Workspaces.inspectWorkspaceTx binding.workspace)) >>= (@?= Right (Just (binding, Ready))),
      testCase "freeze cancels the retained process but cannot prove descendant settlement from a stop request" $ withTransferProcess fixture \env binding intent runtime record stopped -> do
        provider <- pure (workspaceTransferProvider runtime)
        provider.reconcile intent >>= (@?= FenceUnresolved)
        readIORef stopped >>= (@?= 1)
        doesFileExist (processDirectory binding record </> "cancel") >>= (@?= True)
        readFile (workspaceFiles (workspaceLocatorPath binding.storageRoot) binding </> "dependency.txt") >>= (@?= "old dependency\n")
        provider.admitWrite binding.workspace intent.sessionId intent.newOwner (fixtureRevision 1) (fixtureOperationId "premature") >>= assertRefused
        -- Instrumented factual backend evidence, not a real process qualification.
        let empty = CapturedOutput (workspaceCoordinate "stdout") (workspaceCoordinate ("sha256:" <> Text.replicate 64 "b")) ((either (error . show) id . parseCapturedBytes) 0) (outputTruncation False)
            receipt = ProcessReceipt record.operationId record.attemptId record.generation record.fingerprint record.bindingDigest record.unit boot invocation (Just ((either (error . show) id . parseProcessExitStatus) 143)) ProcessCancelled empty (empty & #artifact .~ (workspaceCoordinate ("stderr"))) (descendantSettlement True) (outputCompleteness True)
        run env (runTransaction (Processes.recordProcessReceiptTx receipt)) >>= (@?= Right ())
        outcome <- (workspaceTransferProvider (runtime & #authorizer .~ denyAll)).reconcile intent
        assertBool "only retained full settlement produces a fence" (case outcome of FencedAndSettled proof -> matchesFence intent proof; _ -> False)
        provider.admitWrite binding.workspace intent.sessionId intent.oldOwner (fixtureRevision 0) (fixtureOperationId "late-old") >>= assertRefused,
      testCase "a reserved process is refused without launch while unknown launch evidence remains pending" $ withTransfer fixture \env binding intent runtime _ -> do
        record <- reserveProcess env binding
        (workspaceTransferProvider runtime).reconcile intent >>= \outcome -> assertBool "proven unlaunched reservation permits settlement" (case outcome of FencedAndSettled proof -> matchesFence intent proof; _ -> False)
        Just retained <- right =<< run env (runTransaction (Processes.inspectProcessTx record.operationId))
        retained.phase @?= ProcessRefused,
      testCase "denied fresh authority never freezes or stops an unadmitted workspace" $ withTransferProcess fixture \env binding intent runtime _ stopped -> do
        (workspaceTransferProvider (runtime & #authorizer .~ denyAll)).reconcile intent >>= (@?= FenceUnavailable)
        readIORef stopped >>= (@?= 0)
        run env (runTransaction (Workspaces.checkWorkspaceOwnerTx binding intent.oldOwner (fixtureRevision 0))) >>= (@?= Right ()),
      testCase "an independently held writer lock cannot be mistaken for successful write or fence admission" $ withTransfer fixture \_ binding intent runtime _ -> do
        withWorkspaceLock
          (workspaceMetadata (workspaceLocatorPath binding.storageRoot) binding)
          ( do
              (workspaceTransferProvider runtime).reconcile intent >>= (@?= FenceUnresolved)
              (workspaceTransferProvider runtime).admitWrite binding.workspace intent.sessionId intent.oldOwner (fixtureRevision 0) (fixtureOperationId "locked-write") >>= assertRefused
              pure (Right ())
          )
          >>= (@?= Right ())
    ]

boot :: WorkspaceCoordinate "boot-id"
invocation :: WorkspaceCoordinate "invocation-id"
boot = workspaceCoordinate "11111111-1111-4111-8111-111111111111"

invocation = workspaceCoordinate "22222222-2222-4222-8222-222222222222"

withTransfer :: DatabaseFixture -> (AppEnv -> WorkspaceBinding -> TransferIntent -> SupervisorRuntime -> IORef Int -> IO a) -> IO a
withTransfer = withTransferPolicy Nothing

withTransferPolicy :: Maybe ProcessPolicy -> DatabaseFixture -> (AppEnv -> WorkspaceBinding -> TransferIntent -> SupervisorRuntime -> IORef Int -> IO a) -> IO a
withTransferPolicy = withWorkspacePolicy True

withWorkspacePolicy :: Bool -> Maybe ProcessPolicy -> DatabaseFixture -> (AppEnv -> WorkspaceBinding -> TransferIntent -> SupervisorRuntime -> IORef Int -> IO a) -> IO a
withWorkspacePolicy transferring policy fixture callback = Fixture.withFixture fixture \env source storage originalRepository -> do
  repository <- case policy of
    Nothing -> pure originalRepository
    Just selected -> do
      writeFile (source </> "AGENTS.md") "PINNED_ROOT_POLICY: validate before committing"
      original <- Fixture.commitRepository source
      let base = repositoryBase original
      catalog <- right (mkWorkspaceCatalog [RepositoryPolicy (repositoryIdentity original) (workspaceLocator source) [base] base (processPolicyIdentity selected)])
      right (resolveRepository catalog (repositoryIdentity original) Nothing)
  now <- getCurrentTime
  parentSession <- genSessionId
  parent <- right =<< loadAgent "../agents/heartbeat.dhall"
  let root = fixtureRootId "transfer-root"
      old = compatibilityIdentity (fixtureAgentName "worker")
      successor = compatibilityIdentity (fixtureAgentName "successor")
      actor = compatibilityIdentity (fixtureAgentName "coordinator")
      session = SessionAdmission V1 (SessionScope (WorkerInput.workerCoordinate "fixture-parent") (WorkerInput.workerCoordinate "worker")) (ObjectiveRef (WorkerInput.workerCoordinate "fixture-checkpoints") (WorkerInput.workerCoordinate "objective")) (parent & #name .~ fixtureAgentName "coordinator" & #delegates .~ map fixtureAgentName ["worker", "successor"]) (DelegateCtx (fixtureDelegationDepth 0) actor (Just parentSession) Nothing (Just (knownWorkflowId "parent")) [fixtureAgentName "coordinator"] Nothing (Just root) Nothing defaultDelegationBudget) (fixtureAgentName "worker") old (fixtureLimit 10) (fixtureLimit 4)
  _ <- right =<< run env Catalog.registerProjectionCatalog
  run env (Roots.enrollRoot root (Resources.Envelope (Map.fromList [(dimension, Resources.ExplicitlyUnbounded) | dimension <- [minBound .. maxBound]]) (addUTCTime 3600 now))) >>= (@?= Right Resources.Accepted)
  _ <- right =<< run env (Sessions.openSession session)
  access <- right =<< run env (Sessions.authorizeSession (sessionIdFor session) actor (pure (Right ())))
  (_, message) <- right =<< run env (Sessions.acceptMessage access (fixtureRevision 0) (fixtureRevision 0) (fixtureOperationId "send") (Instruction V1 FollowUp (fixtureInstruction "fixture") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
  (_, started) <- right =<< run env (Sessions.startAssignment access (fixtureRevision 1) (fixtureRevision 0) (fixtureOperationId "start") message.assignmentId)
  child <- maybe (fail "missing child") pure started.childWorkflowId
  (binding, _) <- right =<< run env (runTransaction (Workspaces.reserveWorkspaceTx storage (WorkspaceRequest child (Just (sessionIdFor session, message.assignmentId)) root old old (fixtureRevision 0)) repository))
  allocateWorkspace storage binding Reserved >>= (@?= Right ())
  run env (runTransaction (Workspaces.markWorkspaceReadyTx binding)) >>= (@?= Right ())
  let version = ObjectiveVersion (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 0) old WorkerInput.ObjectiveActive root (addUTCTime 3600 now)
  intent <-
    if transferring
      then snd <$> (right =<< run env (Sessions.requestTransfer access (fixtureRevision 2) (fixtureRevision 0) (fixtureOperationId "transfer") version binding.workspace (fixtureAgentName "successor") successor))
      else pure (TransferIntent V1 (sessionIdFor session) session.objective actor (fixtureOperationId "not-requested") version old successor (fixtureAgentName "successor") (fixtureRevision 0) (fixtureRevision 1) root binding.workspace)
  stopped <- newIORef 0
  let backend = SupervisorBackend (pure (Right boot)) (\_ _ _ -> fail "transfer cannot capture") (\_ _ _ _ _ -> fail "transfer cannot launch") (const (pure (Right True))) (\_ -> modifyIORef' stopped (+ 1) >> pure (Right ()))
      runtime = SupervisorRuntime env allowAllForTests (const (pure (Right ()))) (const (pure (Right ()))) (\_ _ _ -> fail "transfer cannot select new commands") backend
  callback env binding intent runtime stopped

-- | A session whose first assignment's workspace is at a worker's machine
-- site, and a follow-up through the worker's real site callbacks.
-- | A worker session whose first assignment's workspace is at the machine
-- site @machines:relay-a@, reserved as the worker reserves it; its files
-- stand in for the machine's. Grants put the session's worker and its
-- successor at that site.
data SiteSession = SiteSession
  { env :: !AppEnv,
    binding :: !WorkspaceBinding,
    admission :: !WorkspaceAdmission,
    settings :: !WorkspaceSettings,
    grant :: !WorkspaceGrant,
    successorGrant :: !WorkspaceGrant,
    repository :: !ResolvedRepository,
    site :: !WorkspaceSite,
    sessionId :: !WorkerSessionId,
    actor :: !AgentIdentity,
    old :: !AgentIdentity,
    successor :: !AgentIdentity,
    root :: !ExecutionRootId,
    storage :: !FilePath,
    first :: !AssignmentId,
    child :: !WorkflowId,
    started :: !UTCTime
  }

withSiteSession :: DatabaseFixture -> (SiteSession -> IO a) -> IO a
withSiteSession fixture use = Fixture.withFixture fixture \env source storage original -> do
  now <- getCurrentTime
  parentSession <- genSessionId
  parent <- right =<< loadAgent "../agents/heartbeat.dhall"
  let root = fixtureRootId "site-session-root"
      old = compatibilityIdentity (fixtureAgentName "worker")
      successor = compatibilityIdentity (fixtureAgentName "successor")
      actor = compatibilityIdentity (fixtureAgentName "coordinator")
      session = SessionAdmission V1 (SessionScope (WorkerInput.workerCoordinate "fixture-parent") (WorkerInput.workerCoordinate "worker")) (ObjectiveRef (WorkerInput.workerCoordinate "fixture-checkpoints") (WorkerInput.workerCoordinate "objective")) (parent & #name .~ fixtureAgentName "coordinator" & #delegates .~ map fixtureAgentName ["worker", "successor"]) (DelegateCtx (fixtureDelegationDepth 0) actor (Just parentSession) Nothing (Just (knownWorkflowId "parent")) [fixtureAgentName "coordinator"] Nothing (Just root) Nothing defaultDelegationBudget) (fixtureAgentName "worker") old (fixtureLimit 10) (fixtureLimit 4)
      site = either (error . show) id (parseWorkspaceSite "machines:relay-a")
      grantFor name identity = WorkspaceGrant (fixtureAgentName name) (declarationCoordinate (either (error . Text.unpack) id (identityText identity))) (repositoryIdentity original) Nothing site
      base = repositoryBase original
      entry digest = WorkspaceRepository {identity = repositoryIdentity original, source = workspaceLocator source, revisions = [WorkspaceRevision base digest], defaultRevision = base, policyRevision = workspaceCoordinate "fixture-policy", readPaths = [workspaceCoordinate "src"], writePaths = [workspaceCoordinate "src"]}
      settingsFor digest = WorkspaceSettings {storageRoot = workspaceLocator storage, repositories = [entry digest], grants = [grantFor "worker" old, grantFor "successor" successor], process = Nothing}
  catalog <- right (validateWorkspaceSettings (settingsFor (workspaceCoordinate ("sha256:" <> Text.replicate 64 "0"))))
  repository <- right (resolveRepository catalog (repositoryIdentity original) Nothing)
  _ <- right =<< run env Catalog.registerProjectionCatalog
  run env (Roots.enrollRoot root (Resources.Envelope (Map.fromList [(dimension, Resources.ExplicitlyUnbounded) | dimension <- [minBound .. maxBound]]) (addUTCTime 3600 now))) >>= (@?= Right Resources.Accepted)
  _ <- right =<< run env (Sessions.openSession session)
  access <- right =<< run env (Sessions.authorizeSession (sessionIdFor session) actor (pure (Right ())))
  (_, message) <- right =<< run env (Sessions.acceptMessage access (fixtureRevision 0) (fixtureRevision 0) (fixtureOperationId "send") (Instruction V1 FollowUp (fixtureInstruction "fixture") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
  (_, started) <- right =<< run env (Sessions.startAssignment access (fixtureRevision 1) (fixtureRevision 0) (fixtureOperationId "start") message.assignmentId)
  child <- maybe (fail "missing child") pure started.childWorkflowId
  (binding, _) <- right =<< run env (runTransaction (Workspaces.reserveSiteWorkspaceTx storage site (WorkspaceRequest child (Just (sessionIdFor session, message.assignmentId)) root old old (fixtureRevision 0)) repository))
  allocateWorkspace storage binding Reserved >>= (@?= Right ())
  run env (runTransaction (Workspaces.markWorkspaceReadyTx binding)) >>= (@?= Right ())
  admission <- (#filePolicy .~ Just LocalHostFilesV1) <$> (right =<< loadWorkspaceAdmission binding (Selection.assignmentIdFor (unWorkflowId child)) 65536)
  use
    SiteSession
      { env,
        binding,
        admission,
        settings = settingsFor (bundleDigest admission.instructions),
        grant = grantFor "worker" old,
        successorGrant = grantFor "successor" successor,
        repository,
        site,
        sessionId = sessionIdFor session,
        actor,
        old,
        successor,
        root,
        storage,
        first = message.assignmentId,
        child,
        started = now
      }

-- | An offline pool: the site callbacks' profile checks find no profile
-- and fall back to lifecycle authority alone.
withOfflinePool :: (Pool.Pool -> IO a) -> IO a
withOfflinePool = bracket (Pool.acquire (Pool.Config.settings [Pool.Config.staticConnectionSettings "host=/nonexistent dbname=shikigami_no_such_database", Pool.Config.size 1, Pool.Config.acquisitionTimeout 1])) Pool.release

-- | A follow-up in a session whose workspace is at a worker's machine site,
-- through the worker's real site callbacks.
siteFollowup :: DatabaseFixture -> Assertion
siteFollowup fixture = withSiteSession fixture \SiteSession {env, binding, admission, settings, grant, repository, site, sessionId, actor, old, root, storage, first = firstAssignment, started = now} -> do
  access <- right =<< run env (Sessions.authorizeSession sessionId actor (pure (Right ())))
  let denying = authority DecidedByFixture (\_ _ -> pure (Left (PolicyDenied "fixture denies")))
      runtime = FileRuntime env allowAllForTests (const (pure (Right ()))) (const (pure (Right ()))) (\_ _ _ _ _ -> pure (Right ()))
      schema = Aeson.object ["type" .= ("object" :: Text)]
      descriptor = CapabilityDescriptor (either (error . show) id (mkCapabilityId "site.probe")) (either (error . show) id (mkCapabilityRevision "site-1")) [CapabilityToolDescriptor (ExecutionValue.executionCoordinate "probe") IdempotentMutation]
  -- What the probe does when called: nothing in the first assignment, and
  -- reserve a process at the site in the follow-up.
  probing <- newIORef (\_ _ _ -> pure ())
  let install _ = DurableAdapter descriptor [DurableToolContract (ExecutionValue.executionCoordinate "probe") "A site probe." schema UncertainEffect NoInvoiceCost] \snapshot dispatch _ -> pure (Right (mkDynTool "probe" "A site probe." schema \accepted -> unsafeEff_ (readIORef probing >>= \probe -> probe snapshot dispatch accepted) >> pure (Right (textToolOutput "probed"))))
  token <- UUID4.nextRandom
  withOfflinePool \pool -> do
    let worker = workerSiteRun env pool disabledDirectoryHandle allowAllForTests settings grant repository
        refusing = workerSiteRun env pool disabledDirectoryHandle denying settings grant repository
    FileFixture.withAcceptedWorkspaceTool 1 install (fixtureAgentName "worker") "overlay__site-probe__probe" token env admission runtime (Aeson.object []) \snapshot executionAccess reference -> do
      Executor.executeAcceptedAttempt (FileFixture.executorForAdapter install runtime) snapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
      Just (active, _) <- right =<< run env (Sessions.inspectSession (sessionId))
      _ <- right =<< run env (Sessions.recordResult access active.revision (fixtureRevision 0) (fixtureOperationId "finish-first") (AssignmentResult V1 firstAssignment AssignmentFailed (Just snapshot.executionId) Aeson.Null []))
      Just (idle, _) <- right =<< run env (Sessions.inspectSession (sessionId))
      (_, followup) <- right =<< run env (Sessions.acceptMessage access idle.revision (fixtureRevision 0) (fixtureOperationId "follow-up") (Instruction V1 FollowUp (fixtureInstruction "continue at the site") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
      (_, next) <- right =<< run env (Sessions.startAssignment access (advanceRevision idle.revision) (fixtureRevision 0) (fixtureOperationId "start-follow-up") followup.assignmentId)
      nextRun <- maybe (fail "missing follow-up child") pure next.childWorkflowId
      memory <- genSessionId
      selection <- right (resolveExecutionSelection (Selection.assignmentIdFor (unWorkflowId nextRun)) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just root) now)
      let assignment = SkillAssignment Nothing nextRun (fixtureAgentName "worker") old memory selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "the site cannot call a model")
      -- The follow-up names the session's workspace at the site.
      planned <- right =<< worker.request assignment
      (planned.workspace, fmap (.workspace) planned.resumed, planned.request) @?= (binding.workspace, Just binding.workspace, binding.request)
      -- The first assignment's execution is still live, so nothing is admitted.
      worker.reserve assignment planned admission.instructions >>= \case Left _ -> pure (); Right _ -> assertFailure "a live earlier execution admitted the follow-up"
      (_, state) <- right =<< run env (Execution.loadExecution executionAccess)
      _ <- right =<< run env (Execution.stopExecution snapshot.identity snapshot.executionId state.revision StopAsFailure (ExecutionPolicyRefused "fixture terminal"))
      -- An unsettled effect at the site holds the follow-up back.
      let digest :: WorkspaceCoordinate scope
          digest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")
          operation = fixtureOperationId "unsettled-site-effect"
          prepared = FileReceipt operation (fixtureAttemptId "site-actual") (fixtureGeneration 1) digest (workspaceBindingDigest binding) (bundleDigest admission.instructions) (workspaceCoordinate "src/dependency.txt") (workspaceCoordinate "1:2") Nothing digest EditPrepared
      _ <- right =<< run env (runTransaction (Workspaces.reserveWorkspaceEffectTx binding old (fixtureRevision 0) operation digest))
      run env (runTransaction (Workspaces.recordWorkspaceReceiptTx binding prepared)) >>= (@?= Right ())
      worker.reserve assignment planned admission.instructions >>= \case Left _ -> pure (); Right _ -> assertFailure "an unsettled site effect admitted the follow-up"
      run env (runTransaction (Workspaces.recordWorkspaceReceiptTx binding (prepared & #state .~ EditRefused))) >>= (@?= Right ())
      -- A denied follow-up action, or a bundle that is not the approved one,
      -- admits nothing.
      refusing.reserve assignment planned admission.instructions >>= \case Left _ -> pure (); Right _ -> assertFailure "a denied follow-up action admitted it"
      run env (runTransaction (Transfers.currentWorkspaceRequestTx binding)) >>= (@?= Right (Just binding.request))
      -- Then the follow-up is admitted to the same workspace, and a retry
      -- converges.
      worker.reserve assignment planned admission.instructions >>= (@?= Right binding)
      worker.reserve assignment planned admission.instructions >>= (@?= Right binding)
      effective <- right =<< run env (runTransaction (Transfers.currentWorkspaceRequestTx binding))
      fmap (.runId) effective @?= Just nextRun
      fmap length <$> run env (runTransaction (listWorkspacesTx storage Nothing)) >>= (@?= Right 1)
      -- The follow-up's own call reserves at the site through its recorded
      -- admission.
      reserved <- newIORef []
      writeIORef probing \probeSnapshot dispatch input -> worker.reserveProcess probeSnapshot dispatch input >>= \result -> modifyIORef reserved (<> [fmap (.phase) result])
      nextToken <- UUID4.nextRandom
      FileFixture.withAcceptedWorkspaceTool 1 install (fixtureAgentName "worker") "overlay__site-probe__probe" nextToken env (workerSiteAdmission site assignment planned binding admission.instructions) runtime (Aeson.object []) \nextSnapshot _ nextReference ->
        Executor.executeAcceptedAttempt (FileFixture.executorForAdapter install runtime) nextSnapshot.identity nextReference >>= (@?= Right Executor.ExecutorDone)
      readIORef reserved >>= (@?= [Right SiteProcessReserved])

-- | A transfer of a session whose workspace is at a worker's machine site:
-- the central half the machine site's route calls around its fence.
siteSuccessor :: DatabaseFixture -> Assertion
siteSuccessor fixture = withSiteSession fixture \SiteSession {env, binding, admission, settings, grant, successorGrant, repository, site, sessionId, actor, old, successor, root, started = now} -> do
  access <- right =<< run env (Sessions.authorizeSession sessionId actor (pure (Right ())))
  let version = ObjectiveVersion (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 0) old WorkerInput.ObjectiveActive root (addUTCTime 3600 now)
  (_, intent) <- right =<< run env (Sessions.requestTransfer access (fixtureRevision 2) (fixtureRevision 0) (fixtureOperationId "transfer") version binding.workspace (fixtureAgentName "successor") successor)
  let digest :: WorkspaceCoordinate scope
      digest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")
      operation = fixtureOperationId "unsettled-before-transfer"
      prepared = FileReceipt operation (fixtureAttemptId "site-actual") (fixtureGeneration 1) digest (workspaceBindingDigest binding) (bundleDigest admission.instructions) (workspaceCoordinate "src/dependency.txt") (workspaceCoordinate "1:2") Nothing digest EditPrepared
      control = run env (runTransaction (Workspaces.inspectWorkspaceControlTx binding))
      denying = authority DecidedByFixture (\_ _ -> pure (Left (PolicyDenied "fixture denies")))
  -- The former owner left an effect the machine has not yet answered.
  _ <- right =<< run env (runTransaction (Workspaces.reserveWorkspaceEffectTx binding old (fixtureRevision 0) operation digest))
  run env (runTransaction (Workspaces.recordWorkspaceReceiptTx binding prepared)) >>= (@?= Right ())
  withOfflinePool \pool -> do
    let worker = workerSiteRun env pool disabledDirectoryHandle allowAllForTests settings grant repository
        taker = workerSiteRun env pool disabledDirectoryHandle allowAllForTests settings successorGrant repository
        refusing chosen = workerSiteRun env pool disabledDirectoryHandle denying settings chosen repository
    -- A denied transfer action freezes nothing.
    (refusing grant).beginTransfer intent >>= (@?= Left FenceUnavailable)
    control >>= (@?= Right (Just (Workspaces.WorkspaceControl old (fixtureRevision 0) Workspaces.AdmissionOpen)))
    -- The workspace freezes under the former owner, once.
    worker.beginTransfer intent >>= (@?= Right (binding, Nothing))
    control >>= (@?= Right (Just (Workspaces.WorkspaceControl old (fixtureRevision 0) Workspaces.AdmissionFrozen)))
    worker.beginTransfer intent >>= (@?= Right (binding, Nothing))
    -- The fence is retained only once every effect there has settled.
    worker.retainFence intent >>= (@?= FenceUnresolved)
    run env (runTransaction (Workspaces.recordWorkspaceReceiptTx binding (prepared & #state .~ EditRefused))) >>= (@?= Right ())
    proof <-
      worker.retainFence intent >>= \case
        FencedAndSettled proof -> pure proof
        other -> assertFailure ("no retained fence: " <> show other)
    assertBool "the proof is the transfer's" (matchesFence intent proof)
    worker.beginTransfer intent >>= (@?= Right (binding, Just proof))
    worker.admitWrite binding.workspace sessionId old (fixtureRevision 0) (fixtureOperationId "late-original") >>= assertRefused
    -- The successor resumes the workspace under its own owner and epoch.
    childRun <- establishSuccessor env binding intent proof
    memory <- genSessionId
    selection <- right (resolveExecutionSelection (Selection.assignmentIdFor childRun) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just root) now)
    let assignment = SkillAssignment Nothing (knownWorkflowId childRun) intent.newWorker successor memory selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "the site cannot call a model")
    planned <- right =<< taker.request assignment
    (planned.workspace, fmap (.workspace) planned.resumed, planned.request.owner, planned.request.epoch) @?= (binding.workspace, Just binding.workspace, successor, fixtureRevision 1)
    (refusing successorGrant).reserve assignment planned admission.instructions >>= \case Left _ -> pure (); Right _ -> assertFailure "a denied successor action admitted it"
    taker.reserve assignment planned admission.instructions >>= (@?= Right binding)
    taker.reserve assignment planned admission.instructions >>= (@?= Right binding)
    effective <- right =<< run env (runTransaction (Transfers.currentWorkspaceRequestTx binding))
    fmap (\request -> (request.runId, request.owner, request.epoch)) effective @?= Just (knownWorkflowId childRun, successor, fixtureRevision 1)
    control >>= (@?= Right (Just (Workspaces.WorkspaceControl successor (fixtureRevision 1) Workspaces.AdmissionOpen)))
    -- Only the successor writes now.
    taker.admitWrite binding.workspace sessionId successor (fixtureRevision 1) (fixtureOperationId "successor-write") >>= (@?= Right ())
    worker.admitWrite binding.workspace sessionId old (fixtureRevision 0) (fixtureOperationId "late-original-again") >>= assertRefused
  -- The worker's router sends the site's workspace to the site's route and
  -- any other to the central fence owner; a site without a route refuses.
  routed <- newIORef []
  let route label = WorkspaceProvider {reconcile = \_ -> modifyIORef routed (<> [label]) >> pure FenceUnresolved, admitWrite = \_ _ _ _ _ -> modifyIORef routed (<> [label]) >> pure (Right ())}
      elsewhere = either (error . show) id (parseWorkspaceSite "machines:relay-b")
  Just router <- pure (routedWorkspaceTransfers env (Map.singleton site (route "site")) (Just (route "central")))
  router.reconcile intent >>= (@?= FenceUnresolved)
  router.admitWrite binding.workspace sessionId successor (fixtureRevision 1) (fixtureOperationId "routed-write") >>= (@?= Right ())
  router.reconcile (intent & #workspace .~ WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "absent")) >>= (@?= FenceUnresolved)
  readIORef routed >>= (@?= ["site", "site", "central"])
  Just unrouted <- pure (routedWorkspaceTransfers env (Map.singleton elsewhere (route "elsewhere")) (Just (route "central")))
  unrouted.reconcile intent >>= (@?= FenceUnavailable)
  readIORef routed >>= (@?= ["site", "site", "central"])

-- | A transfer of a session whose machine is gone: the central half the
-- machine site's route calls once the operator supplies a base.
sitePartition :: DatabaseFixture -> Assertion
sitePartition fixture = withSiteSession fixture \SiteSession {env, binding, admission, settings, grant, successorGrant, repository, site, sessionId, actor, old, successor, root, started = now} -> do
  access <- right =<< run env (Sessions.authorizeSession sessionId actor (pure (Right ())))
  let runtime = FileRuntime env allowAllForTests (const (pure (Right ()))) (const (pure (Right ()))) (\_ _ _ _ _ -> pure (Right ()))
      schema = Aeson.object ["type" .= ("object" :: Text)]
      descriptor = CapabilityDescriptor (either (error . show) id (mkCapabilityId "site.probe")) (either (error . show) id (mkCapabilityRevision "site-1")) [CapabilityToolDescriptor (ExecutionValue.executionCoordinate "probe") IdempotentMutation]
      install _ = DurableAdapter descriptor [DurableToolContract (ExecutionValue.executionCoordinate "probe") "A site probe." schema UncertainEffect NoInvoiceCost] \_ _ _ -> pure (Right (mkDynTool "probe" "A site probe." schema \_ -> pure (Right (textToolOutput "probed"))))
  let version = ObjectiveVersion (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 0) old WorkerInput.ObjectiveActive root (addUTCTime 3600 now)
  (_, intent) <- right =<< run env (Sessions.requestTransfer access (fixtureRevision 2) (fixtureRevision 0) (fixtureOperationId "transfer") version binding.workspace (fixtureAgentName "successor") successor)
  let control = run env (runTransaction (Workspaces.inspectWorkspaceControlTx binding))
      base = repositoryBase repository
      fence = Aeson.object ["fixture" .= ("pending fence" :: Text)]
      assignmentFor childRun = do
        memory <- genSessionId
        selection <- right (resolveExecutionSelection (Selection.assignmentIdFor childRun) (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just root) now)
        pure (SkillAssignment Nothing (knownWorkflowId childRun) intent.newWorker successor memory selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "the site cannot call a model"))
  withOfflinePool \pool -> do
    let worker = workerSiteRun env pool disabledDirectoryHandle allowAllForTests settings grant repository
        taker = workerSiteRun env pool disabledDirectoryHandle allowAllForTests settings successorGrant repository
    -- Nothing is relocated before the transfer is begun and frozen.
    worker.relocate intent base fence >>= (@?= Left FenceUnresolved)
    worker.beginTransfer intent >>= (@?= Right (binding, Nothing))
    -- A base that is not one of the repository's approved revisions is refused.
    worker.relocate intent (workspaceCoordinate (Text.replicate 40 "e")) fence >>= (@?= Left FenceConflict)
    proof <- worker.relocate intent base fence >>= either (assertFailure . show) pure
    assertBool "the partition record is the transfer's" (matchesPartition intent proof)
    (proof.explicitBase, proof.successor) @?= (base, Workspaces.workspaceRefForRelocation sessionId intent.operationId)
    worker.relocate intent base fence >>= (@?= Right proof)
    -- The former workspace stays frozen under the former owner, who cannot
    -- write; no fence is ever retained for it.
    control >>= (@?= Right (Just (Workspaces.WorkspaceControl old (fixtureRevision 0) Workspaces.AdmissionFrozen)))
    worker.admitWrite binding.workspace sessionId old (fixtureRevision 0) (fixtureOperationId "late-original") >>= assertRefused
    -- The successor's first assignment allocates the relocation's workspace
    -- at the explicit base, under its own owner and epoch.
    (childRun, firstSuccessorAssignment) <- establishHandoff env binding intent (RelocatedHandoff proof)
    assignment <- assignmentFor childRun
    planned <- right =<< taker.request assignment
    (planned.workspace, planned.resumed, planned.request.owner, planned.request.epoch) @?= (proof.successor, Nothing, successor, fixtureRevision 1)
    relocated <- right =<< taker.reserve assignment planned admission.instructions
    (relocated.workspace, relocated.base, relocated.request.owner, relocated.request.epoch) @?= (proof.successor, base, successor, fixtureRevision 1)
    taker.reserve assignment planned admission.instructions >>= (@?= Right relocated)
    control >>= (@?= Right (Just (Workspaces.WorkspaceControl old (fixtureRevision 0) Workspaces.AdmissionFrozen)))
    -- The successor's first assignment runs there and ends.
    current <- right =<< run env (Sessions.authorizeSession sessionId actor (pure (Right ())))
    token <- UUID4.nextRandom
    FileFixture.withAcceptedWorkspaceTool 1 install (fixtureAgentName "successor") "overlay__site-probe__probe" token env (workerSiteAdmission site assignment planned relocated admission.instructions) runtime (Aeson.object []) \snapshot executionAccess reference -> do
      Executor.executeAcceptedAttempt (FileFixture.executorForAdapter install runtime) snapshot.identity reference >>= (@?= Right Executor.ExecutorDone)
      Just (active, _) <- right =<< run env (Sessions.inspectSession sessionId)
      _ <- right =<< run env (Sessions.recordResult current active.revision (fixtureRevision 1) (fixtureOperationId "finish-successor") (AssignmentResult V1 firstSuccessorAssignment AssignmentFailed (Just snapshot.executionId) Aeson.Null []))
      (_, state) <- right =<< run env (Execution.loadExecution executionAccess)
      void (right =<< run env (Execution.stopExecution snapshot.identity snapshot.executionId state.revision StopAsFailure (ExecutionPolicyRefused "fixture terminal")))
    -- The successor's later assignment resumes the relocation's workspace.
    Just (idle, _) <- right =<< run env (Sessions.inspectSession sessionId)
    (_, message) <- right =<< run env (Sessions.acceptMessage current idle.revision (fixtureRevision 1) (fixtureOperationId "successor-follow-up") (Instruction V1 FollowUp (fixtureInstruction "continue in the new workspace") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
    (_, started) <- right =<< run env (Sessions.startAssignment current (advanceRevision idle.revision) (fixtureRevision 1) (fixtureOperationId "start-successor-follow-up") message.assignmentId)
    nextRun <- maybe (fail "missing successor follow-up child") (pure . unWorkflowId) started.childWorkflowId
    next <- assignmentFor nextRun
    resumed <- right =<< taker.request next
    (resumed.workspace, resumed.resumed) @?= (proof.successor, Just relocated)
    taker.reserve next resumed admission.instructions >>= (@?= Right relocated)
    taker.admitWrite relocated.workspace sessionId successor (fixtureRevision 1) (fixtureOperationId "successor-write") >>= (@?= Right ())

reserveProcess :: AppEnv -> WorkspaceBinding -> IO ProcessRecord
reserveProcess env binding = do
  now <- getCurrentTime
  let digest :: WorkspaceCoordinate scope
      digest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")
      operation = fixtureOperationId "retained-process"
      command = ProcessCommand (workspaceCoordinate "validate") digest (workspaceCoordinate "/bin/validate") [] (workspaceCoordinate "") Map.empty ((either (error . show) id . parseProcessSeconds) 30) ((either (error . show) id . parseProcessOutputBytes) 1024) Nothing
      record = ProcessRecord operation (fixtureAttemptId "original-process-actual") (fixtureOwner "actual-owner") (fixtureGeneration 1) (workspaceBindingDigest binding) digest digest command (addUTCTime 30 now) (processUnit operation digest) Nothing Nothing ProcessReserved Nothing Nothing
  right =<< run env (runTransaction (Processes.reserveProcessTx binding record))

withTransferProcess :: DatabaseFixture -> (AppEnv -> WorkspaceBinding -> TransferIntent -> SupervisorRuntime -> ProcessRecord -> IORef Int -> IO a) -> IO a
withTransferProcess fixture callback = withTransfer fixture \env binding intent runtime stopped -> do
  record <- reserveProcess env binding
  run env (runTransaction (Processes.requestProcessLaunchTx binding record boot)) >>= (@?= Right True)
  run env (runTransaction (Processes.observeProcessInvocationTx record boot invocation)) >>= (@?= Right ())
  createDirectory (processDirectory binding record)
  ensurePrivateDirectory (processDirectory binding record) >>= (@?= Right ())
  Just current <- right =<< run env (runTransaction (Processes.inspectProcessTx record.operationId))
  callback env binding intent runtime current stopped

assertRefused :: Either Text () -> Assertion
assertRefused = \case Left _ -> pure (); Right () -> assertFailure "unsafe write admission"

-- The objective receipt exercises the existing consumer contract only. Native
-- workspace qualification must not claim this as IR-13 provider evidence.
establishSuccessor :: AppEnv -> WorkspaceBinding -> TransferIntent -> FenceProof -> IO Text
establishSuccessor env binding intent proof = fst <$> establishHandoff env binding intent (SettledHandoff proof)

-- | Retain the handoff's proof, establish the successor, and start its
-- first assignment: its run and its assignment.
establishHandoff :: AppEnv -> WorkspaceBinding -> TransferIntent -> HandoffProof -> IO (Text, AssignmentId)
establishHandoff env binding intent proof = do
  access <- right =<< run env (Sessions.authorizeSession intent.sessionId intent.actor (pure (Right ())))
  let current = do
        Just (state, _) <- right =<< run env (Sessions.inspectSession intent.sessionId)
        pure state
  state <- current
  _ <- right =<< run env (Sessions.retainTransferFence access state.revision (fixtureRevision 0) (fixtureOperationId "retain-fence") intent.operationId (case proof of SettledHandoff fence -> FencedAndSettled fence; RelocatedHandoff partition -> SupersededAcrossPartition partition))
  Just (_, original) <- pure binding.request.assignment
  pending <- current
  _ <- right =<< run env (Sessions.recordResult access pending.revision (fixtureRevision 0) (fixtureOperationId "finish-original") (AssignmentResult V1 original AssignmentFailed Nothing Aeson.Null []))
  ready <- current
  let receipt = OwnershipReceipt V1 intent.objective intent.operationId (ownershipFingerprint intent proof) (advanceRevision intent.expected.revision)
  _ <- right =<< run env (Sessions.establishOwner access ready.revision (fixtureRevision 0) (fixtureOperationId "establish") intent.operationId proof receipt)
  established <- current
  (_, message) <- right =<< run env (Sessions.acceptMessage access established.revision (fixtureRevision 1) (fixtureOperationId "successor-message") (Instruction V1 FollowUp (fixtureInstruction "continue fixture") (fixtureRevision 1) (fixtureRevision 1) (fixtureRevision 1) Nothing))
  (_, started) <- right =<< run env (Sessions.startAssignment access (advanceRevision established.revision) (fixtureRevision 1) (fixtureOperationId "successor-start") message.assignmentId)
  maybe (fail "missing actual successor child") (pure . (,message.assignmentId) . unWorkflowId) started.childWorkflowId

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = runAppIO env action >>= right

right :: (Show e) => Either e a -> IO a
right = either (\err -> assertFailure (show err) >> fail "unreachable") pure

fixtureRevision :: Integer -> StateRevision scope
fixtureRevision value = either (error . show) id (parseRevision value)

fixtureInstruction :: Text -> InstructionText
fixtureInstruction value = either (error . show) id (parseInstructionText value)

fixtureLimit :: (SessionLimit a) => Integer -> a
fixtureLimit value = either (error . show) id (parseSessionLimit value)

fixtureGeneration :: Integer -> Generation.StateRevision "execution-attempt"
fixtureGeneration value = either (error . show) id (Generation.parseRevision value)

fixtureOwner :: ClaimText.Text -> Claim.ClaimOwner
fixtureOwner value = either (error . show) id (Claim.parseClaimOwner value)

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

fixtureDelegationDepth :: Int -> DelegationDepth
fixtureDelegationDepth = either (error . show) id . parseDelegationDepth . toInteger
