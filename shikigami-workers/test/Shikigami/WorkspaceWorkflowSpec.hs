module Shikigami.WorkspaceWorkflowSpec (tests, withWorkflow, run, right) where

import Baikai.Content qualified as Content
import Baikai.Context qualified as Context
import Baikai.Provider.Registry qualified as Provider
import Baikai.StopReason (StopReason (ToolUse))
import Baikai.Stream (liftCompleteToStream)
import Control.Exception (throwIO)
import Control.Monad (forM_)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Generics.Labels ()
import Data.IORef
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (addUTCTime, getCurrentTime)
import Data.Vector qualified as Vector
import Effectful (Eff)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowOutcome (..), loadStepIndex, unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..), withStore)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (autoApprovePolicy)
import Shikigami.Agent.Approval.Workflow qualified as Approval
import Shikigami.Agent.Decl
import Shikigami.Agent.Delegate.Context (DelegateCtx (..))
import Shikigami.Agent.Delegate.Depth (DelegationDepth, parseDelegationDepth)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..), identityText)
import Shikigami.Agent.Run.Key (RunKey, parseRunKey)
import Shikigami.Agent.RunJob
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Attestation.Resolve (ProfileResolutionError (UnknownProfile))
import Shikigami.Authority
import Shikigami.Authority (mkOutputKind)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.Behavior.StubProvider (stubApiProvider)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..))
import Shikigami.Capability.Provider (emptyCapabilityRuntime)
import Shikigami.Directory (disabledDirectoryHandle)
import Shikigami.Duration (parseDuration)
import Shikigami.Execution.Driver (ExecutionStart (..))
import Shikigami.Execution.Foreground (driveExecutionForeground)
import Shikigami.Execution.Policy.Types (defaultHarnessPolicy)
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.SelectionRuntime (assignmentIdFor)
import Shikigami.Execution.Store qualified as Execution
import Shikigami.Execution.Transcript (ExecutionSnapshot (..), executionIdFor)
import Shikigami.Fixture.ExecutionIdentity (fixtureOperationId, fixtureRootId)
import Shikigami.Flow.Builtin (builtinFlowRegistry)
import Shikigami.Flow.Decision qualified as Decision
import Shikigami.Flow.Pack (noPackMetrics)
import Shikigami.Flow.Routing qualified as Routing
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Output (DefaultOutput (NoDefaultOutput), OutputAdapter (..), OutputRegistry, OutputRoute (..), mkOutputRegistry)
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Prelude ((&), (.~))
import Shikigami.Repository (repositoryId)
import Shikigami.RunEvidence.Catalog qualified as Catalog
import Shikigami.Sink (GrantSource (StaticGrants), defaultGrantTable)
import Shikigami.Sink.Types (OutboxRoute (..))
import Shikigami.Sink.Types qualified as Sink
import Shikigami.StateRevision (StateRevision, parseRevision)
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.WorkerSession.Input (SessionLimit (..))
import Shikigami.WorkerSession.Input qualified as WorkerInput
import Shikigami.WorkerSession.Store qualified as Sessions
import Shikigami.WorkerSession.Types qualified as Sessions
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Allocation
import Shikigami.Workspace.Catalog (repositoryBase)
import Shikigami.Workspace.Catalog qualified as WorkspaceCatalog
import Shikigami.Workspace.Cleanup
import Shikigami.Workspace.CleanupStore
import Shikigami.Workspace.ConfiguredHost
import Shikigami.Workspace.FileProvider
import Shikigami.Workspace.Instructions (WorkspaceAdmission (..), bundleDigest, mkInstructionBundle)
import Shikigami.Workspace.ProcessPolicy
import Shikigami.Workspace.Provider
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Settings
import Shikigami.Workspace.Site
import Shikigami.Workspace.Store qualified as Store
import Shikigami.Workspace.Systemd qualified as Systemd
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import Shikigami.WorkspaceStoreSpec qualified as Fixture
import System.Directory (createFileLink, doesPathExist, makeAbsolute)
import System.FilePath ((</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "workspace governed parent and child"
    [ testCase "terminal eligibility refuses corrupt execution metadata before deletion" (corruptTerminalMetadata fixture),
      testCase "historical cleanup plans retain their encoding without invented ownership" $ do
        let original = Aeson.object ["bindingDigest" .= ("sha256:" <> Text.replicate 64 "a"), "filesTarget" .= ("1:2" :: Text.Text), "scratchTarget" .= ("1:3" :: Text.Text), "userId" .= (62000 :: Int)]
        case Aeson.fromJSON original of
          Aeson.Success (plan :: CleanupPlan) -> do
            plan.ownership @?= Nothing
            Aeson.toJSON plan @?= original
          Aeson.Error err -> assertFailure err,
      testCase "terminal cleanup recovers interruption without removing source, metadata or a sibling" $
        withWorkflow fixture \env root job _ deps _ -> do
          binding <- finishWorkspace env job deps
          writeFile (root </> "retained-sibling") "sibling"
          let runtime = maintenance env root
              interrupted = (runtime & #afterFiles .~ (throwIO (userError "fixture lost cleanup acknowledgement")))
          cleanupWorkspace interrupted job.identity binding.workspace >>= (@?= Left CleanupUnresolved)
          doesPathExist (workspaceFiles root binding) >>= (@?= False)
          doesPathExist (workspaceScratch root binding) >>= (@?= True)
          Right (Just (_, False)) <- run env (runTransaction (inspectCleanupTx binding))
          cleanupWorkspace runtime job.identity binding.workspace >>= (@?= Right ())
          cleanupWorkspace runtime job.identity binding.workspace >>= (@?= Right ())
          doesPathExist (workspaceScratch root binding) >>= (@?= False)
          doesPathExist (workspaceMetadata root binding) >>= (@?= True)
          readFile ((workspaceLocatorPath binding.source) </> "dependency.txt") >>= (@?= "old dependency\n")
          readFile (root </> "retained-sibling") >>= (@?= "sibling")
          Right (Just (_, True)) <- run env (runTransaction (inspectCleanupTx binding))
          catalog <- right (WorkspaceCatalog.mkWorkspaceCatalog [WorkspaceCatalog.RepositoryPolicy binding.repository binding.source [binding.base] binding.base binding.policyRevision])
          repository <- right (WorkspaceCatalog.resolveRepository catalog binding.repository Nothing)
          run env (runTransaction (Store.reserveWorkspaceTx root binding.request repository)) >>= (@?= Left WorkspaceBindingConflict)
          (foreignBinding, _) <- right =<< run env (runTransaction (Store.reserveWorkspaceTx (root <> "-other") (binding.request & #runId .~ knownWorkflowId "foreign-workspace") repository))
          listing <- right =<< listWorkspaces runtime job.identity Nothing
          assertBool "operator listing omits other storage roots, local paths and private instructions" (all (\secret -> not (secret `Text.isInfixOf` Text.pack (show (Aeson.encode listing)))) [Text.pack root, Text.pack (workspaceLocatorPath binding.source), "PRIVATE_WORKFLOW_POLICY", (workspaceCoordinateText foreignBinding.workspace.resource)])
          Agent.runAgentRunWorkflow deps job >>= assertCompleted,
      testCase "corrupt cleanup refuses ignored reads and resumes the retained plan after repair" $
        withWorkflow fixture \env root job _ deps _ -> do
          binding <- finishWorkspace env job deps
          run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Right Nothing)
          let runtime = maintenance env root
              interrupted = runtime & #afterFiles .~ throwIO (userError "hold cleanup before scratch")
          cleanupWorkspace interrupted job.identity binding.workspace >>= (@?= Left CleanupUnresolved)
          Right (Just (plan, False)) <- run env (runTransaction (inspectCleanupTx binding))
          run env (runTransaction (prepareCleanupTx binding plan)) >>= (@?= Right False)
          let replace value = run env (runTransaction (Tx.statement value (preparable "UPDATE shikigami.workspace_cleanup SET plan=$1" (E.param (E.nonNullable E.jsonb)) D.noResult)))
          forM_ [Aeson.Null, (case Aeson.toJSON plan of Aeson.Object fields -> Aeson.Object (KeyMap.insert "userId" (Aeson.Number (-1)) fields); _ -> error "complete cleanup plan was not an object"), Aeson.toJSON (plan & #filesTarget .~ (workspaceCoordinate ("invalid"))), Aeson.toJSON (plan & #bindingDigest .~ (workspaceCoordinate ("wrong")))] \invalid -> do
            replace invalid
            run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Left WorkspaceBindingConflict)
            run env (runTransaction (prepareCleanupTx binding plan)) >>= (@?= Left WorkspaceBindingConflict)
            run env (runTransaction (completeCleanupTx binding plan)) >>= (@?= Left WorkspaceBindingConflict)
            run
              env
              ( runTransaction do
                  Tx.sql "UPDATE shikigami.workspace_controls SET frozen=false"
                  _ <- inspectCleanupTx binding
                  pure ()
              )
            control <- right =<< run env (runTransaction (Store.inspectWorkspaceControlTx binding))
            fmap Store.workspaceFrozen control @?= Just True
            cleanupWorkspace runtime job.identity binding.workspace >>= (@?= Left CleanupRefused)
            listWorkspaces runtime job.identity Nothing >>= (@?= Left CleanupRefused)
            doesPathExist (workspaceScratch root binding) >>= (@?= True)
          replace (Aeson.toJSON plan)
          cleanupWorkspace runtime job.identity binding.workspace >>= (@?= Right ())
          run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Right (Just (plan, True))),
      testCase "active execution and denied cleanup leave the worktree untouched" $
        withWorkflow fixture \env root job _ deps _ -> do
          Agent.runAgentRunWorkflow deps job >>= assertSuspended
          binding <- admittedBinding env job
          cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupRefused)
          run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Right Nothing)
          _ <- finishWorkspace env job deps
          let denied = (maintenance env root) & #authorizer .~ denyAll
          cleanupWorkspace denied job.identity binding.workspace >>= (@?= Left CleanupRefused)
          readFile (workspaceFiles root binding </> "dependency.txt") >>= (@?= "workflow replacement\n"),
      testCase "terminal cleanup refuses unsettled effects and a live idle session" $
        withWorkflow fixture \env root job _ deps _ -> do
          binding <- finishWorkspace env job deps
          parentSession <- pure (unWorkflowId binding.request.runId)
          parent <- right =<< loadAgent "../agents/heartbeat.dhall"
          access <- right =<< run env (Execution.authorizeReplay (executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))) job.identity (pure (Right ())))
          (snapshot, _) <- right =<< run env (Execution.loadExecution access)
          let coordinator = CompatibilityIdentity (fixtureAgentName "cleanup-coordinator")
              admission = Sessions.SessionAdmission V1 (Sessions.SessionScope (WorkerInput.workerCoordinate parentSession) (WorkerInput.workerCoordinate "worker")) (Sessions.ObjectiveRef (WorkerInput.workerCoordinate "fixture") (WorkerInput.workerCoordinate "objective")) (parent & #name .~ fixtureAgentName "cleanup-coordinator" & #delegates .~ map fixtureAgentName ["workspace-worker"]) (DelegateCtx (fixtureDelegationDepth 0) coordinator (Just snapshot.sessionId) Nothing (Just (knownWorkflowId "cleanup-parent")) [fixtureAgentName "cleanup-coordinator"] Nothing (Just binding.request.rootId) Nothing defaultDelegationBudget) (fixtureAgentName "workspace-worker") job.identity (fixtureLimit 10) (fixtureLimit 4)
          _ <- right =<< run env (Sessions.openSession admission)
          cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupRefused)
          run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Right Nothing)
          readFile (workspaceFiles root binding </> "dependency.txt") >>= (@?= "workflow replacement\n")
          retainedSession <- run env (runTransaction (Tx.statement () (preparable "SELECT binding FROM shikigami.worker_sessions" E.noParams (D.singleRow (D.column (D.nonNullable D.jsonb))))))
          let replaceSession value = run env (runTransaction (Tx.statement value (preparable "UPDATE shikigami.worker_sessions SET binding=$1" (E.param (E.nonNullable E.jsonb)) D.noResult)))
              missingRoot = case retainedSession of Aeson.Object fields -> Aeson.Object (KeyMap.delete "rootId" fields); _ -> error "complete session binding was not an object"
          forM_ [Aeson.Null, missingRoot] \invalid -> do
            replaceSession invalid
            run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Left WorkspaceBindingConflict)
            refused <-
              run
                env
                ( runTransaction do
                    Tx.sql "UPDATE shikigami.workspace_controls SET frozen=true"
                    cleanupEligibleTx binding
                )
            refused @?= Left WorkspaceBindingConflict
            control <- right =<< run env (runTransaction (Store.inspectWorkspaceControlTx binding))
            fmap Store.workspaceFrozen control @?= Just False
            cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupRefused)
            doesPathExist (workspaceFiles root binding) >>= (@?= True)
            replaceSession retainedSession
          run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Right False),
      testCase "terminal cleanup refuses a prepared mutation without inferring settlement from a free lock" $
        withWorkflow fixture \env root job _ deps _ -> do
          binding <- finishWorkspace env job deps
          run env (runTransaction (Store.reserveWorkspaceEffectTx binding job.identity (fixtureRevision 0) (fixtureOperationId "pending-cleanup-effect") (workspaceCoordinate ("pending")))) >>= (@?= Right Nothing)
          cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupRefused)
          run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Right Nothing)
          doesPathExist (workspaceFiles root binding) >>= (@?= True),
      testCase "hostile terminal tree is never followed or partly deleted" $
        withWorkflow fixture \env root job _ deps _ -> do
          binding <- finishWorkspace env job deps
          let marker = root </> "outside-marker"
          writeFile marker "outside"
          createFileLink marker (workspaceFiles root binding </> "escape")
          cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupUnresolved)
          readFile marker >>= (@?= "outside")
          readFile (workspaceFiles root binding </> "dependency.txt") >>= (@?= "workflow replacement\n"),
      testCase "real parent admission freezes instructions and child edits once across restart" $
        withWorkflow fixture \env root job host deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertSuspended
          let execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
          Just (_, _, _) <- right =<< run env (Execution.inspectExecution execution)
          -- The retained snapshot must resume even when today's repository
          -- selector is unavailable; its base/instructions never reload.
          let retired = (deps & #workspace .~ (Just ((host & #load .~ (\_ -> assertFailure "retained assignment reloaded source" >> fail "unreachable")))))
          Agent.runAgentRunWorkflow retired job >>= assertSuspended
          result <- right =<< driveExecutionForeground (Agent.executionRuntime retired) (ExecutionStart execution) 30
          assertBool "execution child completed" (maybe False (const True) result)
          (snapshot, _) <- do
            access <- right =<< run env (Execution.authorizeReplay execution job.identity (pure (Right ())))
            right =<< run env (Execution.loadExecution access)
          admission <- maybe (fail "workspace admission missing") pure snapshot.workspace
          let request = WorkspaceRequest snapshot.runId Nothing (fixtureRootId "workflow-root") job.identity job.identity (fixtureRevision 0)
              -- The binding itself is authoritative, never a model-selected path.
              storage = root
          Just (binding, _) <- right =<< run env (runTransaction (Store.inspectWorkspaceTx admission.workspace))
          binding.request @?= request
          readFile (workspaceFiles storage binding </> "dependency.txt") >>= (@?= "workflow replacement\n")
          contexts <- readIORef observed
          length contexts @?= 2
          assertBool "every real model request includes pinned repository instructions" (all (maybe False (Text.isInfixOf "PRIVATE_WORKFLOW_POLICY") . (.systemPrompt)) contexts)
          Agent.runAgentRunWorkflow retired job >>= assertCompleted
          Agent.runAgentRunWorkflow retired job >>= assertCompleted
          length <$> readIORef observed >>= (@?= 2)
          journal <- run env (loadStepIndex Agent.agentRunWorkflowName (runJobWorkflowId job) 0)
          assertBool "new admission label belongs to the real parent" (Map.member "admit-workspace-skill-execution" journal)
          assertBool "historical admission label is not reused" (not (Map.member "admit-skill-execution" journal)),
      testCase "installing the transfer-aware host preserves an admitted file-only execution without provisioning it" $
        withWorkflow fixture \env root job _ deps observed -> withStore env.connectionSettings \store -> do
          Agent.runAgentRunWorkflow deps job >>= assertSuspended
          binding <- admittedBinding env job
          let execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
          access <- right =<< run env (Execution.authorizeReplay execution job.identity (pure (Right ())))
          (snapshot, _) <- right =<< run env (Execution.loadExecution access)
          admission <- maybe (fail "workspace admission missing") pure snapshot.workspace
          principal <- right (identityText job.identity)
          let digest :: WorkspaceCoordinate scope
              digest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")
              policy = ((either (error . show) id . mkProcessPolicy) (ProcessPolicyInput ProcessPolicyV1 (((either (error . show) id . mkProcessImage) (ProcessImageInput (workspaceLocator "/qualified/root") digest (workspaceLocator "/bin/env") (workspaceLocator "/bin/deadline") (workspaceLocator "/qualified/collector")))) digest [((either (error . show) id . mkCommandRule) (CommandRuleInput (workspaceCoordinate "validate") (workspaceCoordinate "/bin/validate") [] (workspaceCoordinate "") Map.empty ((either (error . show) id . parseProcessSeconds) 30) ((either (error . show) id . parseProcessOutputBytes) 1024)))] [(workspaceCoordinate "")] [(workspaceCoordinate "dependency.txt")]))
              process = WorkspaceProcessSettings (workspaceLocator "/run/shikigami/supervisor.sock") ((either (error . show) id . parseRpcPeerUserId) 0) ((either (error . show) id . parseRpcRequestSeconds) 5) ((either (error . show) id . parseRpcWaitSeconds) 60) (((either (error . show) id . mkIdentityRange) (IdentityRangeInput ((either (error . show) id . parseWorkspaceIdentity) 64000) ((either (error . show) id . parseWorkspaceIdentity) 64031)))) (Map.singleton binding.repository policy)
              settings = WorkspaceSettings (workspaceLocator root) [WorkspaceRepository binding.repository binding.source [WorkspaceRevision binding.base (bundleDigest admission.instructions)] binding.base (workspaceCoordinate "policy-1") [(workspaceCoordinate "")] [(workspaceCoordinate "dependency.txt")]] [WorkspaceGrant ((either (error . show) id . mkAgentName) "workspace-worker") (declarationCoordinate principal) binding.repository Nothing CentralSite] (Just process)
          host <- right (configuredWorkspaceHostWithTransfers noWorkerSites env store.pool disabledDirectoryHandle allowAllForTests settings)
          let resumed = (deps & #capabilities .~ (host.capabilities) & #workspace .~ (Just ((host & #load .~ (\_ -> assertFailure "old file assignment attempted process provisioning" >> fail "unreachable")))))
          _ <- right =<< driveExecutionForeground (Agent.executionRuntime resumed) (ExecutionStart execution) 30
          Agent.runAgentRunWorkflow resumed job >>= assertCompleted
          readFile (workspaceFiles root binding </> "dependency.txt") >>= (@?= "workflow replacement\n")
          length <$> readIORef observed >>= (@?= 2),
      testCase "operator principal mismatch refuses before source allocation" $
        withWorkflowConfig (\settings -> settings & #grants .~ [WorkspaceGrant ((either (error . show) id . mkAgentName) "workspace-worker") (declarationCoordinate "other-principal") (repositoryId "mori://fixture/repo") Nothing CentralSite]) fixture \_ root job _ deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertRefused
          doesPathExist root >>= (@?= False)
          readIORef observed >>= (@?= []),
      testCase "a grant at an unregistered site refuses before source allocation or model dispatch" $
        withWorkflowConfig (atSite "machines:mac-b") fixture \_ root job _ deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertRefused
          doesPathExist root >>= (@?= False)
          readIORef observed >>= (@?= []),
      testCase "a registered site is asked with the worker's grant and refuses until worker-side sites exist" do
        asked <- newIORef []
        let registration =
              WorkspaceSiteRegistration
                { provider = either (error . show) id (parseSiteProvider "machines"),
                  hostFor = \context target -> do
                    case context.root of
                      WorkerRoot served -> modifyIORef' asked (<> [(served.grant.site, siteTargetText target)])
                      LocalOperatorRoot _ -> assertFailure "a worker asked as a local operator"
                    pure (Right SiteHost {host = WorkspaceHost {capabilities = emptyCapabilityRuntime, load = \_ -> assertFailure "a site host was installed" >> fail "unreachable"}, adapters = [], transfers = Nothing})
                }
            sites = WorkerSites {registrations = [registration], settings = noPackSettings, record = noWorkerSites.record}
        withWorkflowAuthorityAt sites allowAllForTests (atSite "machines:mac-b") fixture \_ root job _ deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertRefused
          doesPathExist root >>= (@?= False)
          readIORef observed >>= (@?= [])
        readIORef asked >>= (@?= [(either (error . show) id (parseWorkspaceSite "machines:mac-b"), "mac-b")]),
      testCase "unreviewed instruction digest refuses before protected execution or model dispatch" $
        withWorkflowConfig (\settings -> settings & #repositories .~ [(entry & #revisions .~ ([(revision & #instructionDigest .~ workspaceCoordinate ("sha256:" <> Text.replicate 64 "0")) | revision <- entry.revisions])) | entry <- settings.repositories]) fixture \env _ job _ deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertRefused
          let execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
          run env (Execution.inspectExecution execution) >>= (@?= Right Nothing)
          readIORef observed >>= (@?= []),
      testCase "allocation requires fresh external authority before reading the source" $
        withWorkflowAuthority denyAll id fixture \_ root job _ deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertRefused
          doesPathExist root >>= (@?= False)
          readIORef observed >>= (@?= []),
      testCase "configured process host description performs no provisioning and unsupported admission never allocates" $
        withWorkflowConfig supervised fixture \_ root job host deps observed -> do
          doesPathExist root >>= (@?= False)
          readIORef observed >>= (@?= [])
          -- Constructing the operator host exposes descriptions only. On an
          -- unsupported host its actual admission refuses before source IO.
          supported <- Systemd.systemdBootIdentity
          case supported of
            Left _ -> do
              Agent.runAgentRunWorkflow deps job >>= assertRefused
              doesPathExist root >>= (@?= False)
              readIORef observed >>= (@?= [])
            Right _ -> pure ()
          host `seq` pure (),
      testCase "a configured write restriction refuses the accepted target without a file effect" $
        withWorkflowConfig (\settings -> settings & #repositories .~ [entry & #writePaths .~ [(workspaceCoordinate "other")] | entry <- settings.repositories]) fixture \env root job _ deps observed -> do
          Agent.runAgentRunWorkflow deps job >>= assertSuspended
          let execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
          _ <- right =<< driveExecutionForeground (Agent.executionRuntime deps) (ExecutionStart execution) 30
          access <- right =<< run env (Execution.authorizeReplay execution job.identity (pure (Right ())))
          (snapshot, _) <- right =<< run env (Execution.loadExecution access)
          admission <- maybe (fail "workspace admission missing") pure snapshot.workspace
          Just (binding, _) <- right =<< run env (runTransaction (Store.inspectWorkspaceTx admission.workspace))
          readFile (workspaceFiles root binding </> "dependency.txt") >>= (@?= "old dependency\n")
          length <$> readIORef observed >>= (@?= 2)
    ]
  where
    supervised settings = settings & #process .~ Just (WorkspaceProcessSettings (workspaceLocator "/run/shikigami/supervisor.sock") ((either (error . show) id . parseRpcPeerUserId) 0) ((either (error . show) id . parseRpcRequestSeconds) 5) ((either (error . show) id . parseRpcWaitSeconds) 60) (((either (error . show) id . mkIdentityRange) (IdentityRangeInput ((either (error . show) id . parseWorkspaceIdentity) 64000) ((either (error . show) id . parseWorkspaceIdentity) 64031)))) (Map.fromList [(entry.identity, ((either (error . show) id . mkProcessPolicy) (ProcessPolicyInput ProcessPolicyV1 (((either (error . show) id . mkProcessImage) (ProcessImageInput (workspaceLocator "/qualified/root") (workspaceCoordinate (digest)) (workspaceLocator "/bin/env") (workspaceLocator "/bin/deadline") (workspaceLocator "/qualified/collector")))) (workspaceCoordinate (digest)) [((either (error . show) id . mkCommandRule) (CommandRuleInput (workspaceCoordinate "validate") (workspaceCoordinate "/bin/validate") [] (workspaceCoordinate "") Map.empty ((either (error . show) id . parseProcessSeconds) 30) ((either (error . show) id . parseProcessOutputBytes) 1024)))] entry.readPaths entry.writePaths))) | entry <- settings.repositories]))
    digest = "sha256:" <> Text.replicate 64 "a"

withWorkflow :: DatabaseFixture -> (AppEnv -> FilePath -> RunJob -> WorkspaceHost -> Agent.AgentRunDeps -> IORef [Context.Context] -> IO a) -> IO a
withWorkflow = withWorkflowConfig id

withWorkflowConfig :: (WorkspaceSettings -> WorkspaceSettings) -> DatabaseFixture -> (AppEnv -> FilePath -> RunJob -> WorkspaceHost -> Agent.AgentRunDeps -> IORef [Context.Context] -> IO a) -> IO a
withWorkflowConfig = withWorkflowAuthority allowAllForTests

withWorkflowAuthority :: Authority -> (WorkspaceSettings -> WorkspaceSettings) -> DatabaseFixture -> (AppEnv -> FilePath -> RunJob -> WorkspaceHost -> Agent.AgentRunDeps -> IORef [Context.Context] -> IO a) -> IO a
withWorkflowAuthority = withWorkflowAuthorityAt noWorkerSites

-- | Every grant at the given site (plan 122).
atSite :: Text.Text -> WorkspaceSettings -> WorkspaceSettings
atSite text settings = settings & #grants .~ [grant & #site .~ either (error . show) id (parseWorkspaceSite text) | grant <- settings.grants]

withWorkflowAuthorityAt :: WorkerSites -> Authority -> (WorkspaceSettings -> WorkspaceSettings) -> DatabaseFixture -> (AppEnv -> FilePath -> RunJob -> WorkspaceHost -> Agent.AgentRunDeps -> IORef [Context.Context] -> IO a) -> IO a
withWorkflowAuthorityAt sites authorizer configure fixture use = Fixture.withFixture fixture \env source root _ -> withStore env.connectionSettings \store -> do
  writeFile (source </> "AGENTS.md") "PRIVATE_WORKFLOW_POLICY: validate changes"
  repository <- Fixture.commitRepository source
  original <- right =<< loadAgent "../agents/triage-note.dhall"
  skill <- makeAbsolute "../agents/skills/triage-note"
  now <- getCurrentTime
  observed <- newIORef []
  base <- newBehaviorEnv
  let complete model context options = do
        ordinal <- atomicModifyIORef' observed (\values -> (values <> [context], length values))
        response <- Provider.complete stubApiProvider model context options
        pure (if ordinal == 0 then response & #message . #stopReason .~ ToolUse & #message . #content .~ Vector.singleton (Content.AssistantToolCall (Content.ToolCall "edit" "overlay__workspace-edit__replace" (Aeson.toJSON (Replacement (workspaceCoordinate ("dependency.txt")) (Just (contentDigest "old dependency\n")) "workflow replacement\n")))) else response)
      provider = (stubApiProvider & #complete .~ (complete) & #stream .~ (liftCompleteToStream complete))
  providers <- Provider.newProviderRegistryFrom [provider]
  expected <- right (mkInstructionBundle 65536 (repositoryId "mori://fixture/repo") (repositoryBase repository) [(workspaceCoordinate "AGENTS.md", "PRIVATE_WORKFLOW_POLICY: validate changes")])
  principal <- right (identityText (CompatibilityIdentity (fixtureAgentName "workspace-worker")))
  let settings = WorkspaceSettings (workspaceLocator root) [WorkspaceRepository (repositoryId "mori://fixture/repo") (workspaceLocator source) [WorkspaceRevision (repositoryBase repository) (bundleDigest expected)] (repositoryBase repository) (workspaceCoordinate "policy-1") [(workspaceCoordinate "")] [(workspaceCoordinate "dependency.txt")]] [WorkspaceGrant ((either (error . show) id . mkAgentName) "workspace-worker") (declarationCoordinate principal) (repositoryId "mori://fixture/repo") Nothing CentralSite] Nothing
  host <- right (configuredWorkspaceHost sites env store.pool disabledDirectoryHandle authorizer (configure settings))
  let declaration = original & #name .~ fixtureAgentName "workspace-worker" & #behavior .~ Skill (declarationCoordinate ((Text.pack skill))) & #identity .~ Just (IdentityDecl (declarationCoordinate ("workspace-principal"))) & #capabilityOverlays .~ [workspaceEditDescriptor.capability]
      identity = CompatibilityIdentity (fixtureAgentName "workspace-worker")
      rootId = fixtureRootId "workflow-root"
      job = RunJob (fixtureAgentName "workspace-worker") identity TriggeredBySchedule now Aeson.Null (fixtureRunKey "workspace-workflow-fixture") Nothing Nothing Nothing [] Nothing Nothing (Just rootId) Nothing Nothing AgentWorkflowRoute Nothing
      deps =
        Agent.AgentRunDeps
          { appEnv = env,
            behaviorEnv = base & #providerRegistry .~ Just providers,
            decisions = Decision.emptyDecisionServices,
            flows = builtinFlowRegistry,
            actionAuthority = authorizer,
            capabilities = host.capabilities,
            workspace = Just host,
            repositoryEvidence = Nothing,
            coordination = Nothing,
            objectives = Nothing,
            packMetrics = const noPackMetrics,
            workspaceCatalog = [],
            agents = [declaration],
            hooks = Agent.defaultAgentRunHooks,
            codingAgents = Agent.noCodingAgents,
            outputs = unreachableOutputs,
            declaredTools = Agent.noDeclaredTools,
            approvalPolicy = autoApprovePolicy ((either (error . show) id . parseDuration) (900)),
            approvalWorkflow = Approval.defaultApprovalWorkflowEnv,
            runTimeout = (either (error . show) id (parseDuration (30))),
            harness = defaultHarnessPolicy,
            delegationBudget = defaultDelegationBudget,
            grants = StaticGrants defaultGrantTable,
            directory = disabledDirectoryHandle,
            routing = Routing.RoutingRuntime (\_ -> error "no router") (\_ _ _ -> error "no router"),
            packSettings = noPackSettings,
            deliveryPool = Nothing,
            logger = Log.silentLogger,
            resolveRunProfile = \profile version -> pure (Left (UnknownProfile profile version))
          }
  _ <- right =<< run env Catalog.registerProjectionCatalog
  _ <- right =<< ensureRunQueue store.pool
  run env (Roots.enrollRoot rootId (Resources.Envelope (Map.fromList [(dimension, Resources.ExplicitlyUnbounded) | dimension <- [minBound .. maxBound]]) (addUTCTime 3600 now))) >>= (@?= Right Resources.Accepted)
  use env root job host deps observed

assertSuspended :: (Show e, Show a) => Either e (WorkflowOutcome a) -> IO ()
assertSuspended (Right Suspended) = pure ()
assertSuspended other = assertFailure ("expected suspended parent: " <> show other)

assertCompleted :: (Show e, Show a, Show b) => Either e (WorkflowOutcome (Either a b)) -> IO ()
assertCompleted (Right (Completed (Right _))) = pure ()
assertCompleted other = assertFailure ("expected completed parent: " <> show other)

assertRefused :: (Show e, Show a, Show b) => Either e (WorkflowOutcome (Either a b)) -> IO ()
assertRefused (Right (Completed (Left _))) = pure ()
assertRefused other = assertFailure ("expected refused parent: " <> show other)

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = runAppIO env action >>= right

right :: (Show e) => Either e a -> IO a
right = either (\err -> assertFailure (show err) >> fail "unreachable") pure

maintenance :: AppEnv -> FilePath -> MaintenanceRuntime
maintenance env root = MaintenanceRuntime env (workspaceLocator root) allowAllForTests (\_ -> pure (Right ())) (pure ())

admittedBinding :: AppEnv -> RunJob -> IO WorkspaceBinding
admittedBinding env job = do
  let execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
  access <- right =<< run env (Execution.authorizeReplay execution job.identity (pure (Right ())))
  (snapshot, _) <- right =<< run env (Execution.loadExecution access)
  admission <- maybe (fail "workspace admission missing") pure snapshot.workspace
  Just (binding, _) <- right =<< run env (runTransaction (Store.inspectWorkspaceTx admission.workspace))
  pure binding

finishWorkspace :: AppEnv -> RunJob -> Agent.AgentRunDeps -> IO WorkspaceBinding
finishWorkspace env job deps = do
  Agent.runAgentRunWorkflow deps job >>= assertSuspended
  let execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
  _ <- right =<< driveExecutionForeground (Agent.executionRuntime deps) (ExecutionStart execution) 30
  Agent.runAgentRunWorkflow deps job >>= assertCompleted
  admittedBinding env job

fixtureRevision :: Integer -> StateRevision scope
fixtureRevision value = either (error . show) id (parseRevision value)

fixtureLimit :: (SessionLimit a) => Integer -> a
fixtureLimit value = either (error . show) id (parseSessionLimit value)

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

fixtureDelegationDepth :: Int -> DelegationDepth
fixtureDelegationDepth = either (error . show) id . parseDelegationDepth . toInteger

fixtureRunKey :: Text -> RunKey
fixtureRunKey = either (error . show) id . parseRunKey

corruptTerminalMetadata :: DatabaseFixture -> IO ()
corruptTerminalMetadata fixture = withWorkflow fixture \env root job _ deps _ -> do
  binding <- finishWorkspace env job deps
  run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Right True)
  original <- run env (runTransaction (Tx.statement () (preparable "SELECT state FROM shikigami.executions" E.noParams (D.singleRow (D.column (D.nonNullable D.jsonb))))))
  let replace value = run env (runTransaction (Tx.statement value (preparable "UPDATE shikigami.executions SET state=$1" (E.param (E.nonNullable E.jsonb)) D.noResult)))
      withoutSnapshot = case original of Aeson.Object fields -> Aeson.Object (KeyMap.delete "snapshot" fields); _ -> error "complete execution was not an object"
      negativeReceipts = case original of Aeson.Object fields -> Aeson.Object (KeyMap.insert "pendingReceipts" (Aeson.Number (-1)) fields); _ -> error "complete execution was not an object"
  forM_ [Aeson.Null, withoutSnapshot, negativeReceipts] \invalid -> do
    replace invalid
    run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Left WorkspaceBindingConflict)
    refused <-
      run
        env
        ( runTransaction do
            Tx.sql "UPDATE shikigami.workspace_controls SET frozen=true"
            cleanupEligibleTx binding
        )
    refused @?= Left WorkspaceBindingConflict
    control <- right =<< run env (runTransaction (Store.inspectWorkspaceControlTx binding))
    fmap Store.workspaceFrozen control @?= Just False
    cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupRefused)
    doesPathExist (workspaceFiles root binding) >>= (@?= True)
    doesPathExist (workspaceScratch root binding) >>= (@?= True)
    run env (runTransaction (inspectCleanupTx binding)) >>= (@?= Right Nothing)
    replace original
    run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Right True)
  originalReceipts <- run env (runTransaction (Tx.statement () (preparable "SELECT receipt FROM shikigami.workspace_effects WHERE kind='file' AND settled" E.noParams (D.rowList (D.column (D.nonNullable D.jsonb))))))
  case originalReceipts of
    [receipt] -> do
      run env (runTransaction (Tx.sql "UPDATE shikigami.workspace_effects SET receipt='null'::jsonb WHERE kind='file' AND settled"))
      run env (runTransaction (cleanupEligibleTx binding)) >>= (@?= Left WorkspaceBindingConflict)
      refused <-
        run
          env
          ( runTransaction do
              Tx.sql "UPDATE shikigami.workspace_controls SET frozen=true"
              cleanupEligibleTx binding
          )
      refused @?= Left WorkspaceBindingConflict
      control <- right =<< run env (runTransaction (Store.inspectWorkspaceControlTx binding))
      fmap Store.workspaceFrozen control @?= Just False
      cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Left CleanupRefused)
      doesPathExist (workspaceFiles root binding) >>= (@?= True)
      run env (runTransaction (Tx.statement receipt (preparable "UPDATE shikigami.workspace_effects SET receipt=$1 WHERE kind='file' AND settled" (E.param (E.nonNullable E.jsonb)) D.noResult)))
    _ -> assertFailure "terminal fixture did not retain one settled file effect"
  cleanupWorkspace (maintenance env root) job.identity binding.workspace >>= (@?= Right ())
  doesPathExist (workspaceFiles root binding) >>= (@?= False)
  doesPathExist (workspaceScratch root binding) >>= (@?= False)

-- | The kinds the fixture declarations name; nothing is delivered.
unreachableOutputs :: OutputRegistry
unreachableOutputs =
  either (error . Text.unpack) id (mkOutputRegistry (adapter <$> ["kawa.digest", "kizashi.signal", "danwa.conversation"]) NoDefaultOutput)
  where
    adapter name =
      OutputAdapter
        { kind = either (error . Text.unpack) id (mkOutputKind name),
          validate = const (Right ()),
          route = DeliverByOutbox OutboxRoute {address = const Aeson.Null, target = \_ _ -> Right ("fixture" :| []), dispatch = const (pure (Sink.Failed "the fixture output is unreachable"))}
        }
