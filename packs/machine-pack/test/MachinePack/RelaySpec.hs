{-# LANGUAGE DataKinds #-}

-- | The relay check (plan 122, Milestone 2): provisioning, tool calls,
-- delivery, receipts and publication between the machine site, the
-- gateway's relay and an in-process fake daemon over PostgreSQL.
--
-- The fake daemon stands where the gateway's session socket would: it
-- receives the frames the relay delivers, answers each command from a
-- ledger as a real daemon would, and hands its receipts to the relay's
-- hooks. It can lose a command frame or an acknowledgement, and be
-- disconnected and reconnected.
module MachinePack.RelaySpec (tests) where

import Baikai.Options (emptyOptions)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (Async, async, cancel, wait, withAsync)
import Control.Concurrent.STM (TVar, atomically, modifyTVar', newTQueueIO, newTVarIO, readTQueue, readTVar, readTVarIO, writeTQueue, writeTVar)
import Control.Exception (try)
import Control.Monad (forever, unless, void, when)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson (object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (IORef, modifyIORef, newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (diffUTCTime, getCurrentTime)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Kioku.Id (genSessionId)
import MachinePack.CommandFixture (Fixture (..), newFixture, revisionAt)
import MachinePack.Gateway (GatewayHooks (..))
import MachinePack.Protocol
import MachinePack.Registry
import MachinePack.Relay
import MachinePack.Setting (RelaySettings (..), defaultRelaySettings)
import MachinePack.Site
import MachinePack.Store
import MachinePack.Types
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEnv)
import Shikigami.Authority (allowAllForTests)
import Shikigami.Behavior.Skill (SkillDir (..))
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), capabilityIdText, capabilityRevisionText, emptyResolvedCapabilitySet, mkCapabilityId)
import Shikigami.Capability.Provider (DurableAdapter (..))
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Directory (disabledDirectoryHandle)
import Shikigami.Execution.AssignmentKey (AssignmentKey, parseAssignmentKey)
import Shikigami.Execution.Coordinate (executionDigest)
import Shikigami.Execution.Identity (AttemptId, newAttemptId, newExecutionRootId)
import Shikigami.Execution.Payload (parsePayloadDigest)
import Shikigami.Execution.Policy.Types (defaultHarnessPolicy)
import Shikigami.Execution.Runner (DispatchContext (..), OperationContext (..))
import Shikigami.Execution.Selection (ExecutionSelection (..), defaultBinding, resolveExecutionSelection)
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Transcript (ExecutionError (..), NextWork (..), executionIdFor)
import Shikigami.Flow.Pack (noPackMetrics)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Record (RecordEvent (..), memoryRecord, recordEntry, recordKindText)
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (StateRevision, advanceRevision, initialRevision, parseRevision)
import Shikigami.Trust.LocalOperator.Approvals (ruleNameText)
import Shikigami.WorkerSession.Input (parseProviderReceipt, providerReceiptFor, workerCommitmentFor)
import Shikigami.WorkerSession.Transfer (FenceOutcome (..), FenceProof (..), PartitionProof (..), TransferIntent (..), WorkspaceProvider (..), WorkspaceRef (..), transferFingerprint)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Catalog (RepositoryPolicy (..), mkWorkspaceCatalog, resolveRepository)
import Shikigami.Workspace.GitStore (inspectGitPageTx, inspectGitTx, reserveGitTx)
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..), GitPhase (..), GitRecord (..), GitRecordFormat (..), GitRouting (..), gitFingerprint, siteGitProfileDigest)
import Shikigami.Workspace.Instructions (InstructionBundle, WorkspaceAdmission (..), bundleBase, bundleDigest, bundleRepository, mkInstructionBundle)
import Shikigami.Workspace.Process (ProcessPhase (..), ProcessRouting (..), ProcessRoutingFormat (..))
import Shikigami.Workspace.Protocol (ProcessView (..))
import Shikigami.Workspace.Provider (FileReceipt (..), FileRegistration (..), ReceiptState (..), Replacement (..), SiteProcess (..), SiteProcessPhase (..), contentDigest)
import Shikigami.Workspace.Settings (WorkspaceGrant (..))
import Shikigami.Workspace.Site (SiteContext (..), SiteHost (..), SiteRoot (..), WorkerSiteRun (..), WorkerWorkspace (..), WorkspaceSite (..), parseSiteTarget, parseWorkspaceSite)
import Shikigami.Workspace.Store (inspectFilePageTx, inspectRegisteredFileTx, inspectSiteProcessTx, inspectWorkspaceTx, markWorkspaceReadyTx, registerFileForOwnerTx, reserveSiteProcessTx, reserveSiteWorkspaceTx, reserveWorkspaceEffectTx, workspaceEffectsSettledTx, workspaceRefForRequest)
import Shikigami.Workspace.Types (AllocationState (..), WorkspaceBinding (..), WorkspaceRequest (..), workspaceBindingDigest)
import Shikigami.Workspace.Value (FilePolicy (LocalHostFilesV1), workspaceCoordinate, workspaceCoordinateText, workspaceLocator)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "machine relay"
    [ testCase "provisioning comes first, and the admission's bundle and base are the machine's" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (machineRun, events) <- runOf h "run-a"
        provisioned <- provisionRun machineRun h.assignment h.f.identity >>= either (assertFailure . Text.unpack) pure
        (provisioned.commit, provisioned.instructions) @?= (h.f.commitC, bundleOf h.f)
        expectStored h.env (unpublishedSettlementsTx defaultCommandPage) >>= \rows -> length rows @?= 1
        kinds <- map (\event -> recordKindText (fst (recordEntry event.entry))) <$> events
        kinds @?= ["machine.provisioned"]
        -- Provisioning the same run again converges on its first command.
        again <- provisionRun machineRun h.assignment h.f.identity >>= either (assertFailure . Text.unpack) pure
        again.bindingDigest @?= provisioned.bindingDigest
        readTVarIO fake.calls >>= (@?= 1),
      testCase "a refused provisioning admits nothing and names the refusal" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f \_ operation -> case operation of
          Provision _ -> RefusedByMachine UnknownRepository
          _ -> Unresolved
        (_, _) <- connect h fake
        (machineRun, events) <- runOf h "run-b"
        provisionRun machineRun h.assignment h.f.identity >>= \result -> either id (const "provisioned") result @?= "machine relay-a refused to provision: unknown-repository"
        events >>= (@?= []) . map (const ()),
      testCase "one replace is one command, one machine call and one tool result" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-c"
        origin <- freshOrigin h.f
        result <- relayCall machineRun binding origin "workspace.edit" "replace" replaceInput
        result @?= Right (object ["path" .= ("notes.md" :: Text), "contentDigest" .= ("sha256:written" :: Text)])
        readTVarIO fake.calls >>= (@?= 2)
        expectStored h.env (unpublishedSettlementsTx defaultCommandPage) >>= \rows -> length rows @?= 2,
      testCase "the record names each command, a commit's id and a machine refusal, never a path" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f \envelope -> \case
          GitCommit request -> GitCommitted GitCandidate {parent = request.expectedParent, tree = workspaceCoordinate "tree-1", result = workspaceCoordinate "commit-1", paths = [workspaceCoordinate "notes.md"]}
          ReadFile _ _ -> RefusedByMachine PathUnavailable
          operation -> cannedAnswer h.f envelope operation
        (_, _) <- connect h fake
        (machineRun, binding, events) <- provisionedRunRecorded h "run-record"
        committed <- freshOrigin h.f
        _ <- relayCall machineRun binding committed "workspace.git" "commit" (object ["message" .= ("docs: notes" :: Text), "expectedParent" .= h.f.commitC])
        missing <- freshOrigin h.f
        relayCall machineRun binding missing "workspace.read" "read" (object ["path" .= ("secret-name.md" :: Text)])
          >>= (@?= Left "the path names no readable file in the workspace, names .git, or passes through a symbolic link")
        -- A late receipt's publication says what the waiting tool said, or
        -- it conflicts with the result recorded for the attempt.
        refusalMessage PathUnavailable @?= "the path names no readable file in the workspace, names .git, or passes through a symbolic link"
        ids <- map fst <$> allRows h.env
        entries <- map (\event -> recordEntry event.entry) <$> events
        map (recordKindText . fst) entries @?= ["machine.provisioned", "machine.command.settled", "commit.created", "machine.command.refused"]
        let fieldOf name value = case value of
              Aeson.Object fields -> KeyMap.lookup name fields
              _ -> Nothing
            commands = [command | (_, value) <- entries, Just (Aeson.String command) <- [fieldOf "command" value]]
        commands @?= map machineCommandIdText ids
        map (fieldOf "commit" . snd) entries @?= [Just (Aeson.toJSON h.f.commitC), Just (Aeson.String "commit-1"), Just (Aeson.String "commit-1"), Nothing]
        fieldOf "site" (snd (entries !! 2)) @?= Just (Aeson.String "machines:relay-a")
        fieldOf "refusal" (snd (last entries)) @?= Just (Aeson.String "path-unavailable")
        assertBool "no entry names a path" (not (any (Text.isInfixOf "secret-name" . Text.Encoding.decodeUtf8 . Lazy.toStrict . Aeson.encode . snd) entries)),
      testCase "a redelivered dispatch converges on its first command, and another request under its origin conflicts" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-d"
        origin <- freshOrigin h.f
        first' <- relayCall machineRun binding origin "workspace.edit" "replace" replaceInput
        second' <- relayCall machineRun binding origin "workspace.edit" "replace" replaceInput
        second' @?= first'
        readTVarIO fake.calls >>= (@?= 2)
        relayCall machineRun binding origin "workspace.git" "status" (object []) >>= (@?= Left "the command was refused: command-request-conflict"),
      testCase "a command frame lost after delivery is sent again on the next session and settles once" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, close) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-e"
        atomically (writeTVar fake.dropCommands 1)
        origin <- freshOrigin h.f
        pending <- async (relayCall machineRun binding origin "workspace.git" "status" (object []))
        command <- awaitRow h \view -> view.state == CommandDelivered
        close
        (_, _) <- connect h fake
        result <- waitResult pending
        result @?= Right (object ["head" .= h.f.commitC, "changed" .= ([] :: [Text])])
        readTVarIO fake.calls >>= (@?= 2)
        Just view <- expectStored h.env (inspectCommandTx command)
        view.state @?= CommandSettled,
      testCase "a lost acknowledgement resends the receipt on the next session, which is acknowledged again and changes nothing" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, close) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-f"
        atomically (writeTVar fake.dropAcks 1)
        origin <- freshOrigin h.f
        _ <- relayCall machineRun binding origin "workspace.git" "status" (object [])
        command <- awaitRow h \view -> view.state == CommandSettled && isGitStatus view
        Just before <- expectStored h.env (inspectCommandTx command)
        readTVarIO fake.acked >>= \acked -> assertBool "the acknowledgement was lost" (not (Set.member command acked))
        close
        (_, _) <- connect h fake
        eventually "the resent receipt is acknowledged" (Set.member command <$> readTVarIO fake.acked)
        Just after <- expectStored h.env (inspectCommandTx command)
        (after.state, after.settledAt, after.outcome) @?= (before.state, before.settledAt, before.outcome)
        readTVarIO fake.calls >>= (@?= 2),
      testCase "a forged partition receipt is refused and not acknowledged" $ withRelay fixture True \h -> do
        session <- openSession h
        command <- enqueue h (revisionAt 3) GitStatus
        proof <- partitionProof h.f
        let forged = ReceiptEnvelope {commandId = command.commandId, binding = command.binding, outcome = Fenced (SupersededAcrossPartition proof)}
        (relayHooks h.relay).onReceipt h.record.machine session forged >>= (@?= Nothing)
        Just view <- expectStored h.env (inspectCommandTx command.commandId)
        (view.state, view.settledAt) @?= (CommandQueued, Nothing),
      testCase "an absent machine leaves the command queued and the tool throws; on reconnection the receipt settles once" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, close) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-g"
        close
        origin <- freshOrigin h.f
        thrown <- try @MachineCommandPending (relayCall machineRun binding origin "workspace.git" "status" (object []))
        MachineCommandPending command <- either pure (const (assertFailure "an absent machine must not answer")) thrown
        Just queued <- expectStored h.env (inspectCommandTx command)
        (queued.state, queued.settledAt) @?= (CommandQueued, Nothing)
        (_, _) <- connect h fake
        settled <- awaitRow h \view -> view.state == CommandSettled && isGitStatus view
        settled @?= command
        readTVarIO fake.calls >>= (@?= 2)
        -- With no execution behind the dispatch, publication refuses and the
        -- settled row stays unpublished, to be tried again.
        publishMachineReceipt h.env (\_ -> pure (Right ())) command >>= \case
          Left (RelayPublicationFailed _) -> pure ()
          other -> assertFailure ("publication without an execution must fail, not " <> show other)
        expectStored h.env (unpublishedSettlementsTx defaultCommandPage) >>= \rows -> assertBool "still unpublished" (command `elem` rows),
      testCase "publication after a central restart records a settled receipt once" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        _ <- provisionedRun h "run-h"
        [provision] <- expectStored h.env (unpublishedSettlementsTx defaultCommandPage)
        -- The first gateway settled and stopped; the next one publishes.
        withAsync (runPublication h.relay) \_ ->
          eventually "the settlement is published" (null <$> expectStored h.env (unpublishedSettlementsTx defaultCommandPage))
        publishMachineReceipt h.env (\_ -> pure (Right ())) provision >>= (@?= Right AlreadyPublished)
        Just view <- expectStored h.env (inspectCommandTx provision)
        assertBool "published once" (view.publishedAt /= Nothing),
      testCase "a revoked machine refuses new calls and provisioning, and its rows stay readable" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-i"
        [provision] <- expectStored h.env (unpublishedSettlementsTx defaultCommandPage)
        _ <- expectStored h.env (revokeMachineTx h.record.name (at 50))
        origin <- freshOrigin h.f
        relayCall machineRun binding origin "workspace.git" "status" (object []) >>= (@?= Left "the machine refused: machine-revoked")
        (other, _) <- runOf h "run-j"
        provisionRun other h.assignment h.f.identity >>= \result -> either id (const "provisioned") result @?= "machine relay-a refused to provision: machine-revoked"
        Just view <- expectStored h.env (inspectCommandTx provision)
        view.state @?= CommandSettled,
      testCase "an unknown or unenrolled machine, and processes on a machine without a profile, are refused" $ withRelay fixture True \h -> do
        target <- either (assertFailure . show) pure (parseSiteTarget "ghost")
        admitMachine h.env Set.empty target >>= (@?= Left "machine ghost is not enrolled")
        _ <- offerFixture h.env "pending-b"
        pending <- either (assertFailure . show) pure (parseSiteTarget "pending-b")
        admitMachine h.env Set.empty pending >>= (@?= Left "machine pending-b is not enrolled")
        exec <- either (assertFailure . show) pure (mkCapabilityId "workspace.exec")
        enrolled <- either (assertFailure . show) pure (parseSiteTarget "relay-a")
        admitMachine h.env (Set.singleton exec) enrolled >>= (@?= Left "machine relay-a has no process containment profile, so workspace.exec cannot run there")
        admitMachine h.env Set.empty enrolled >>= \admitted -> (.name) <$> admitted @?= Right h.record.name,
      testCase "on a contained machine workspace.exec is admitted and relays the named rule with the requested timeout" $ withRelay fixture True \h -> do
        -- The fake answers only the expected rule and limits, reporting the
        -- process unresolved, which needs no collector evidence.
        fake <- newFakeWith h.f \envelope -> \case
          LaunchProcess rule input
            | ruleNameText rule == "build",
              launchSeconds input == Just 60,
              launchOutputBytes input == Nothing,
              ToolDispatch operationId attemptId _ generation <- envelope.binding.origin ->
                ProcessObserved ProcessView {operationId, attemptId, generation, bindingDigest = envelope.binding.bindingDigest, phase = ProcessUnresolved, receipt = Nothing} noOutput
            | otherwise -> RefusedByMachine MalformedCommand
          operation -> cannedAnswer h.f envelope operation
        session <- newMachineSessionId
        instance' <- gatewayInstance "central" <$> newMachineSessionId
        now <- getCurrentTime
        let contained = MachineFacts {platform = LinuxPlatform, containment = SystemdCgroupV2 (workspaceCoordinate ("sha256:" <> Text.replicate 64 "a")), policy = Nothing}
        _ <- expectStored h.env (recordSessionOpenedTx session h.record.machine (machinePublicKeyFrom h.secret) contained instance' now)
        exec <- either (assertFailure . show) pure (mkCapabilityId "workspace.exec")
        enrolled <- either (assertFailure . show) pure (parseSiteTarget "relay-a")
        admitMachine h.env (Set.singleton exec) enrolled >>= \admitted -> (.containment) <$> admitted @?= Right (Just contained.containment)
        (_, _) <- connect h fake
        (machineRun, binding) <- provisionedRun h "run-x"
        origin <- freshOrigin h.f
        relayCall machineRun binding origin "workspace.exec" "run" (object ["rule" .= ("build" :: Text), "timeoutSeconds" .= (60 :: Int)])
          >>= (@?= Left "the machine cannot establish how the command ended")
        relayCall machineRun binding origin "workspace.exec" "run" (object ["rule" .= ("../build" :: Text)])
          >>= \result -> assertBool "an invalid rule name is refused before a command row" (either (const True) (const False) result),
      testCase "a worker's workspace is provisioned on the machine first, then reserved centrally under the same ref" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (run, reserved) <- workerRun h (\_ -> pure ())
        site <- workerSite h run
        assignment <- workerAssignment h "worker-run-a"
        admission <- site.host.load assignment >>= either (assertFailure . show) pure
        [(bundle, machineCalls, binding)] <- readIORef reserved
        -- The machine had provisioned before the worker reserved.
        machineCalls @?= 1
        bundle @?= bundleOf h.f
        (binding.site, binding.base) @?= (relaySite, h.f.commitC)
        (admission.workspace, admission.bindingDigest, admission.site, admission.filePolicy) @?= (binding.workspace, workspaceBindingDigest binding, relaySite, Just LocalHostFilesV1)
        admission.instructions @?= bundleOf h.f
        stored <- transact h.env (inspectWorkspaceTx binding.workspace)
        fmap (fmap snd) stored @?= Right (Just Ready)
        -- The provisioning command names the reserved workspace.
        rows <- allRows h.env
        [command.envelope.binding.workspace | (_, command) <- rows] @?= [binding.workspace]
        -- Loading again converges on the command and the row.
        again <- site.host.load assignment >>= either (assertFailure . show) pure
        again.bindingDigest @?= admission.bindingDigest
        readTVarIO fake.calls >>= (@?= 1)
        length <$> allRows h.env >>= (@?= 1),
      testCase "a worker request the kernel refuses provisions nothing, and a refused reservation admits nothing" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (run, _) <- workerRun h (\_ -> pure ())
        refusing <- workerSite h run {request = \_ -> pure (Left "workspace root refused")}
        assignment <- workerAssignment h "worker-run-b"
        refusing.host.load assignment >>= \result -> either show (const "admitted") result @?= show (ExecutionPolicyRefused "workspace root refused")
        allRows h.env >>= (@?= []) . map (const ())
        unapproved <- workerSite h run {reserve = \_ _ _ -> pure (Left "the site's instruction bundle is not the one approved for this base")}
        unapproved.host.load assignment >>= \result -> either show (const "admitted") result @?= show (ExecutionPolicyRefused "the site's instruction bundle is not the one approved for this base")
        readTVarIO fake.calls >>= (@?= 1),
      testCase "a follow-up resumes the session's workspace from its settled provisioning, sending nothing; one never provisioned is refused" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (run, _) <- workerRun h (\_ -> pure ())
        site <- workerSite h run
        first' <- workerAssignment h "worker-run-first"
        original <- site.host.load first' >>= either (assertFailure . show) pure
        Right (Just (binding, Ready)) <- transact h.env (inspectWorkspaceTx original.workspace)
        resumed <- newIORef []
        let resuming planned =
              run
                { request = \_ -> pure (Right WorkerWorkspace {request = planned.request, workspace = planned.workspace, resumed = Just planned}),
                  reserve = \_ _ bundle -> modifyIORef resumed (<> [bundle]) >> pure (Right planned)
                }
        followup <- workerSite h (resuming binding)
        next <- workerAssignment h "worker-run-next"
        admission <- followup.host.load next >>= either (assertFailure . show) pure
        -- The same workspace, at the machine's bundle, admitted to the
        -- follow-up's run; the machine was asked nothing more.
        (admission.workspace, admission.bindingDigest, admission.instructions, admission.runId, admission.owner, admission.epoch) @?= (binding.workspace, workspaceBindingDigest binding, bundleOf h.f, knownWorkflowId "worker-run-next", original.owner, original.epoch)
        readIORef resumed >>= (@?= [bundleOf h.f])
        readTVarIO fake.calls >>= (@?= 1)
        length <$> allRows h.env >>= (@?= 1)
        -- A binding the machine never provisioned is not resumed.
        root <- maybe (assertFailure "no root") pure first'.selection.rootId
        Right (unprovisioned, _) <- transact h.env (reserveSiteWorkspaceTx "/private/workspaces" relaySite (WorkspaceRequest (knownWorkflowId "never-provisioned") Nothing root first'.identity first'.identity initialRevision) run.repository)
        orphan <- workerSite h (resuming unprovisioned)
        orphan.host.load next >>= \result -> either show (const "admitted") result @?= show (ExecutionPolicyRefused "machine relay-a never provisioned the session's workspace")
        readTVarIO fake.calls >>= (@?= 1),
      testCase "a connected machine is fenced between the worker's freeze and its retained fence; one never connected leaves the transfer unresolved and unbegun" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f \envelope operation -> case operation of
          FenceOwner intent -> Fenced (FencedAndSettled (machineProof intent))
          _ -> cannedAnswer h.f envelope operation
        (run, _) <- workerRun h (\_ -> pure ())
        begun <- newIORef []
        retained <- newIORef (0 :: Int)
        let transferring binding =
              run
                { beginTransfer = \intent -> modifyIORef begun (<> [intent]) >> pure (Right (binding, Nothing)),
                  retainFence = \intent -> modifyIORef retained (+ 1) >> pure (FencedAndSettled (machineProof intent))
                }
            isFence = \case FenceOwner _ -> True; _ -> False
            fenceRows = filter (isFence . (.envelope.operation) . snd) <$> allRows h.env
        -- Never connected: nothing is begun and nothing is sent.
        absent <- workerSite h (transferring (error "never begun"))
        Just absentRoute <- pure absent.transfers
        absentRoute.reconcile h.f.intentT >>= (@?= FenceUnresolved)
        readIORef begun >>= (@?= [])
        fenceRows >>= (@?= []) . map (const ())
        (_, _) <- connect h fake
        site <- workerSite h run
        admission <- site.host.load =<< workerAssignment h "worker-run-fence"
        loaded <- either (assertFailure . show) pure admission
        Right (Just (binding, Ready)) <- transact h.env (inspectWorkspaceTx loaded.workspace)
        let base = h.f.intentT
            intent = TransferIntent {format = base.format, sessionId = base.sessionId, objective = base.objective, actor = base.actor, operationId = base.operationId, expected = base.expected, oldOwner = loaded.owner, newOwner = base.newOwner, newWorker = base.newWorker, oldEpoch = loaded.epoch, newEpoch = advanceRevision loaded.epoch, rootId = base.rootId, workspace = binding.workspace}
        fencing <- workerSite h (transferring binding)
        Just route <- pure fencing.transfers
        route.reconcile intent >>= (@?= FencedAndSettled (machineProof intent))
        readIORef begun >>= (@?= [intent])
        readIORef retained >>= (@?= 1)
        -- The machine was asked under the old owner and epoch, at the
        -- workspace's base; a retry converges on that command.
        [(_, command)] <- fenceRows
        (command.envelope.binding.workspace, command.envelope.binding.owner, command.envelope.binding.epoch, command.envelope.binding.base) @?= (binding.workspace, loaded.owner, loaded.epoch, Just binding.base)
        route.reconcile intent >>= (@?= FencedAndSettled (machineProof intent))
        length <$> fenceRows >>= (@?= 1),
      testCase "a transfer away from a machine that is gone waits for an operator's base, records the fence the machine applies first, supersedes the former owner's queued commands, and stays relocated once the machine returns" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f \envelope operation -> case operation of
          FenceOwner intent -> Fenced (FencedAndSettled (machineProof intent))
          _ -> cannedAnswer h.f envelope operation
        (_, close) <- connect h fake
        call <- workerCall h "worker-run-partition"
        close
        -- The former owner's command waits for the machine.
        thrown <- try @MachineCommandPending (relayCall call.run call.site call.origin "workspace.git" "status" (object []))
        MachineCommandPending queued <- either pure (const (assertFailure "an absent machine must not answer")) thrown
        (run, _) <- workerRun h (\_ -> pure ())
        begun <- newIORef []
        relocated <- newIORef []
        let base = h.f.intentT
            intent = TransferIntent {format = base.format, sessionId = base.sessionId, objective = base.objective, actor = base.actor, operationId = base.operationId, expected = base.expected, oldOwner = call.admission.owner, newOwner = base.newOwner, newWorker = base.newWorker, oldEpoch = call.admission.epoch, newEpoch = advanceRevision call.admission.epoch, rootId = base.rootId, workspace = call.binding.workspace}
            pendingFence = FenceEnvelope {workspace = call.binding.workspace, fencedBelow = intent.newEpoch, transfer = intent.operationId}
            partition commit fence = PartitionProof {format = V1, workspace = intent.workspace, operationId = intent.operationId, fingerprint = transferFingerprint intent, oldEpoch = intent.oldEpoch, newEpoch = intent.newEpoch, pendingFence = providerReceiptFor "fixture.pending-fence/1" fence, explicitBase = commit, successor = WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "relocated")}
            transferring =
              run
                { beginTransfer = \actual -> modifyIORef begun (<> [actual]) >> pure (Right (call.binding, Nothing)),
                  relocate = \_ commit fence -> modifyIORef relocated (<> [(commit, fence)]) >> pure (Right (partition commit fence))
                }
            isFence = \case FenceOwner _ -> True; _ -> False
            fenceRows = filter (isFence . (.envelope.operation) . snd) <$> allRows h.env
            expected = SupersededAcrossPartition (partition h.f.commitC (fenceValue pendingFence))
        site <- workerSite h transferring
        Just route <- pure site.transfers
        -- Without an operator's base, nothing is begun or recorded.
        route.reconcile intent >>= (@?= FenceUnresolved)
        readIORef begun >>= (@?= [])
        expectStored h.env (pendingFencesTx h.record.machine) >>= (@?= [])
        -- The operator relocates; the same base converges and another is refused.
        operator <- either (assertFailure . show) pure (parseOperatorLabel "fixture-operator")
        now <- getCurrentTime
        relocation <- expectStored h.env (recordRelocationTx intent.operationId h.f.commitC operator now)
        relocation.base @?= h.f.commitC
        expectStored h.env (recordRelocationTx intent.operationId h.f.commitC operator now) >>= (@?= relocation)
        transact h.env (recordRelocationTx intent.operationId h.f.commitD operator now) >>= (@?= Left RelocationConflict)
        route.reconcile intent >>= (@?= expected)
        readIORef begun >>= (@?= [intent])
        readIORef relocated >>= (@?= [(h.f.commitC, fenceValue pendingFence)])
        -- The machine applies the fence before anything else when it
        -- returns, and the former owner's queued command is superseded.
        expectStored h.env (pendingFencesTx h.record.machine) >>= (@?= [pendingFence])
        Just superseded <- expectStored h.env (inspectCommandTx queued)
        superseded.state @?= CommandSuperseded
        route.reconcile intent >>= (@?= expected)
        expectStored h.env (pendingFencesTx h.record.machine) >>= (@?= [pendingFence])
        -- Once the machine is back the transfer stays relocated: it is
        -- never fenced in place.
        (returned, _) <- connect h fake
        route.reconcile intent >>= (@?= expected)
        fenceRows >>= (@?= []) . map (const ())
        -- A receipt the machine sends late for the superseded command is
        -- acknowledged and kept for accounting; the command stays superseded.
        let late = ReceiptEnvelope {commandId = queued, binding = superseded.envelope.binding, outcome = cannedAnswer h.f superseded.envelope superseded.envelope.operation}
        (relayHooks h.relay).onReceipt h.record.machine returned late >>= (@?= Just queued)
        Just kept <- expectStored h.env (inspectCommandTx queued)
        (kept.state, isJust kept.settledAt) @?= (CommandSuperseded, True)
        (relayHooks h.relay).onReceipt h.record.machine returned late >>= (@?= Just queued),
      testCase "a fence recorded while the machine is connected is sent to its session at once and recorded applied" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        call <- workerCall h "worker-run-live-fence"
        let fence = FenceEnvelope {workspace = call.binding.workspace, fencedBelow = advanceRevision call.admission.epoch, transfer = h.f.intentT.operationId}
        now <- getCurrentTime
        expectStored h.env (recordPendingFenceTx h.record.machine fence now)
        applied <- timeout 3000000 (untilApplied h)
        applied @?= Just (),
      testCase "a worker's reserved replacement is recorded centrally when it settles, and central recovery never pages it" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f (daemonAnswer h.f)
        (_, _) <- connect h fake
        (binding, prepared, result) <- reservedReplace h "worker-run-e"
        result @?= Right (object ["path" .= ("notes.md" :: Text), "contentDigest" .= contentDigest "hello\n"])
        Just (_, _, recorded) <- expectStored h.env (inspectRegisteredFileTx prepared.operationId)
        recorded @?= Just ((prepared :: FileReceipt) {state = EditApplied})
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= True)
        expectStored h.env (inspectFilePageTx Nothing) >>= assertBool "a site's registration is not paged centrally" . notElem prepared.operationId,
      testCase "a receipt that does not answer its reservation settles the command and leaves the effect unsettled" $ withRelay fixture True \h -> do
        fake <- newFake h.f
        (_, _) <- connect h fake
        (binding, prepared, _) <- reservedReplace h "worker-run-f"
        settled <- filter (\(_, view) -> view.state == CommandSettled && isReplace view) <$> allRows h.env
        length settled @?= 1
        Just (_, _, recorded) <- expectStored h.env (inspectRegisteredFileTx prepared.operationId)
        recorded @?= Nothing
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= False),
      testCase "a machine's refusal of a reserved replacement records it refused" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f \envelope -> \case
          ReplaceFile _ -> RefusedByMachine PathUnavailable
          operation -> cannedAnswer h.f envelope operation
        (_, _) <- connect h fake
        (binding, prepared, result) <- reservedReplace h "worker-run-g"
        result @?= Left (refusalMessage PathUnavailable)
        Just (_, _, recorded) <- expectStored h.env (inspectRegisteredFileTx prepared.operationId)
        recorded @?= Just ((prepared :: FileReceipt) {state = EditRefused})
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= True),
      testCase "a worker's reserved commit is applied centrally with the machine's commit, and central recovery never pages it" $ withRelay fixture True \h -> do
        let candidate = GitCandidate {parent = h.f.commitC, tree = workspaceCoordinate (Text.replicate 40 "e"), result = workspaceCoordinate (Text.replicate 40 "f"), paths = [workspaceCoordinate "notes.md"]}
        fake <- newFakeWith h.f \envelope -> \case
          GitCommit _ -> GitCommitted candidate
          operation -> cannedAnswer h.f envelope operation
        (_, _) <- connect h fake
        (binding, reserved, result) <- reservedCommit h "worker-run-h"
        assertBool "the commit is answered" (either (const False) (const True) result)
        Just recorded <- expectStored h.env (inspectGitTx reserved.operation.operationId)
        (recorded.phase, recorded.candidate) @?= (GitApplied, Just candidate)
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= True)
        transact h.env (inspectGitPageTx Nothing) >>= assertBool "a site's commit is not paged centrally" . notElem reserved.operation.operationId,
      testCase "a reserved commit the machine does not make is recorded refused" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f \envelope -> \case
          GitCommit _ -> GitObserved h.f.commitD [] Nothing
          operation -> cannedAnswer h.f envelope operation
        (_, _) <- connect h fake
        (binding, reserved, _) <- reservedCommit h "worker-run-i"
        Just recorded <- expectStored h.env (inspectGitTx reserved.operation.operationId)
        recorded.phase @?= GitRefused
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= True),
      testCase "a reserved process the machine refuses to launch is recorded refused; an unresolved one stays reserved" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f (launchAnswer h.f ProcessRefused)
        (_, _) <- connect h fake
        (binding, reserved, _) <- reservedProcess h "worker-run-j"
        Just (_, recorded) <- expectStored h.env (inspectSiteProcessTx reserved.operation.operationId)
        recorded.phase @?= SiteProcessRefused
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= True),
      testCase "an unresolved reserved process stays reserved and blocks the workspace's other effects" $ withRelay fixture True \h -> do
        fake <- newFakeWith h.f (launchAnswer h.f ProcessUnresolved)
        (_, _) <- connect h fake
        (binding, reserved, result) <- reservedProcess h "worker-run-k"
        result @?= Left "the machine cannot establish how the command ended"
        Just (_, recorded) <- expectStored h.env (inspectSiteProcessTx reserved.operation.operationId)
        recorded.phase @?= SiteProcessReserved
        expectStored h.env (workspaceEffectsSettledTx binding) >>= (@?= False),
      testCase "a worker's site on a machine without a containment profile offers read, edit and Git at the machine revision" $ withRelay fixture True \h -> do
        (run, _) <- workerRun h (\_ -> pure ())
        site <- workerSite h run
        map (capabilityIdText . (.capability) . (.descriptor)) site.adapters @?= ["workspace.read", "workspace.edit", "workspace.git"]
        map (capabilityRevisionText . (.revision) . (.descriptor)) site.adapters @?= replicate 3 machineRevision,
      testCase "without notifications, delivery waits at most five seconds, the tool at most two, and an idle session queries once per five seconds" $ withRelay fixture False \h -> do
        fake <- newFake h.f
        session <- openSession h
        (_, _) <- serve h fake session
        threadDelay 500000
        command <- enqueue h (revisionAt 3) GitStatus
        started <- getCurrentTime
        eventually "the command is delivered" (Map.member command.commandId <$> readTVarIO fake.ledger)
        delivered <- getCurrentTime
        assertBool ("delivered within five seconds, not " <> show (diffUTCTime delivered started)) (diffUTCTime delivered started <= 5.5)
        -- The tool's own wait: the machine drops the command, and the row is
        -- settled by a write that notifies nobody.
        atomically (writeTVar fake.dropCommands 1)
        waiting <- enqueue h (revisionAt 3) (GitDiff h.f.captured)
        waited <- async (awaitCommand h.env h.settings waiting.commandId)
        threadDelay 300000
        let receipt = ReceiptEnvelope {commandId = waiting.commandId, binding = waiting.binding, outcome = GitObserved h.f.commitC [] Nothing}
        sql h.env ("UPDATE shikigami.machine_commands SET state = 'settled', receipt = '" <> quoted (receiptValue receipt) <> "'::jsonb, settled_at = now() WHERE command_id = '" <> machineCommandIdText waiting.commandId <> "'")
        written <- getCurrentTime
        _ <- waitAwaited waited
        observed <- getCurrentTime
        assertBool ("the tool observed settlement within two seconds, not " <> show (diffUTCTime observed written)) (diffUTCTime observed written <= 2.5)
        -- Idle: one delivery query per five seconds at most.
        before <- deliveryQueries h.relay
        threadDelay 15000000
        after <- deliveryQueries h.relay
        assertBool ("at most four queries in fifteen idle seconds, not " <> show (after - before)) (after - before <= 4)
    ]
  where
    replaceInput = object ["path" .= ("notes.md" :: Text), "expected" .= ("" :: Text), "content" .= ("hello\n" :: Text)]
    isGitStatus view = case view.envelope.operation of
      GitStatus -> True
      _ -> False
    isReplace view = case view.envelope.operation of
      ReplaceFile _ -> True
      _ -> False
    quoted value = Text.replace "'" "''" (Text.Encoding.decodeUtf8 (Lazy.toStrict (Aeson.encode value)))
    waitResult pending = do
      outcome <- timeoutResult pending
      maybe (assertFailure "the tool did not answer") pure outcome
    waitAwaited waited = do
      outcome <- timeoutResult waited
      maybe (assertFailure "the wait did not end") pure outcome

-- Harness ---------------------------------------------------------------------------

data Harness = Harness
  { env :: !AppEnv,
    relay :: !Relay,
    settings :: !RelaySettings,
    record :: !MachineRecord,
    secret :: !Ed25519.SecretKey,
    f :: !Fixture,
    assignment :: !AssignmentKey
  }

-- | An enrolled machine, its relay, and with @listening@ the gateway's
-- notification listener.
withRelay :: DatabaseFixture -> Bool -> (Harness -> IO a) -> IO a
withRelay database listening use = withRegistry database \env -> do
  (record, secret) <- approveFixture env "relay-a"
  let settings = defaultRelaySettings {waitSeconds = 4}
  relay <- newRelay Log.silentLogger env settings (\_ -> pure (Right ())) noPackMetrics
  f <- newFixture
  assignment <- either (assertFailure . show) pure (parseAssignmentKey "assignment-1")
  let harness = Harness {env, relay, settings, record, secret, f, assignment}
  if listening
    then withAsync (runListener relay) \_ -> threadDelay 300000 >> use harness
    else use harness

-- | Provision the workspace of a run 'runOf' made.
provisionRun :: MachineRun -> AssignmentKey -> AgentIdentity -> IO (Either Text ProvisionedWorkspace)
provisionRun machineRun assignment identity = do
  runId <- maybe (assertFailure "the machine run names no run") pure machineRun.runId
  provisionWorkspace machineRun runId assignment identity

-- | The run of one local-operator invocation at @machines:relay-a@, and its
-- action record.
runOf :: Harness -> Text -> IO (MachineRun, IO [RecordEvent])
runOf h run = do
  (record, events) <- memoryRecord
  target <- either (assertFailure . show) pure (parseSiteTarget "relay-a")
  pure
    ( MachineRun
        { env = h.env,
          relay = h.settings,
          authority = allowAllForTests,
          principal = declarationCoordinate "principal_local_maintainer",
          record,
          runId = Just (knownWorkflowId run),
          agent = h.f.agent,
          repository = repositoryId "mori://fixture/repo",
          base = "HEAD",
          machine = h.record,
          site = PackSite machinesProvider target,
          tier = "local-operator",
          workspaceProvider = machineWorkspaceProvider,
          active = \_ -> pure (Right ()),
          reserveFile = Nothing,
          reserveGit = Nothing,
          reserveProcess = Nothing
        },
      events
    )

-- | The proof the daemon answers a fence with.
machineProof :: TransferIntent -> FenceProof
machineProof intent =
  FenceProof
    { format = V1,
      workspace = intent.workspace,
      operationId = intent.operationId,
      fingerprint = transferFingerprint intent,
      oldEpoch = intent.oldEpoch,
      newEpoch = intent.newEpoch,
      receipt = providerReceiptFor "shikigami.machine-fence/1" (Aeson.toJSON intent)
    }

relaySite :: WorkspaceSite
relaySite = either (error . show) id (parseWorkspaceSite "machines:relay-a")

-- | A worker's grant at @machines:relay-a@ whose callbacks are the kernel's
-- reservation itself; the second result lists what each reservation was
-- given and how many machine calls preceded it.
workerRun :: Harness -> (SkillAssignment -> IO ()) -> IO (WorkerSiteRun, IORef [(InstructionBundle, Int, WorkspaceBinding)])
workerRun h seen = do
  agent <- pure h.f.agent
  repository <- either (assertFailure . show) pure do
    catalog <- mkWorkspaceCatalog [RepositoryPolicy (repositoryId "mori://fixture/repo") (workspaceLocator "/operator/repo") [h.f.commitC] h.f.commitC (workspaceCoordinate "policy-1")]
    resolveRepository catalog (repositoryId "mori://fixture/repo") Nothing
  reserved <- newIORef []
  let grant = WorkspaceGrant agent (declarationCoordinate "agent_relay") (repositoryId "mori://fixture/repo") Nothing relaySite
      request assignment = do
        seen assignment
        root <- maybe (assertFailure "no root") pure assignment.selection.rootId
        let request' = WorkspaceRequest assignment.runId Nothing root assignment.identity assignment.identity initialRevision
        pure (Right WorkerWorkspace {request = request', workspace = workspaceRefForRequest request', resumed = Nothing})
      reserve _ planned bundle = do
        result <- transact h.env (reserveSiteWorkspaceTx "/private/workspaces" relaySite planned.request repository)
        case result of
          Left problem -> pure (Left (Text.pack (show problem)))
          Right (binding, state) -> do
            when (state /= Ready) (transact h.env (markWorkspaceReadyTx binding) >>= either (assertFailure . show) pure)
            calls <- countCalls
            modifyIORef reserved (<> [(bundle, calls, binding)])
            pure (Right binding)
      countCalls = length . filter (\(_, command) -> command.state == CommandSettled) <$> allRows h.env
  pure (WorkerSiteRun {directory = disabledDirectoryHandle, grant, repository, request, reserve, active = \_ -> pure (Right ()), reserveFile = \_ _ _ _ -> pure (Left "not reserved in this check"), reserveGit = \_ _ _ _ -> pure (Left "not reserved in this check"), reserveProcess = \_ _ _ -> pure (Left "not reserved in this check"), beginTransfer = \_ -> pure (Left FenceUnavailable), retainFence = \_ -> pure FenceUnavailable, relocate = \_ _ _ -> pure (Left FenceUnavailable), admitWrite = \_ _ _ _ _ -> pure (Left "not admitted in this check")}, reserved)

-- | A worker's workspace loaded on the machine, and one tool dispatch in
-- it: the ready binding, the admission, the dispatch's origin and context,
-- the binding its commands carry, and the worker's machine run.
data WorkerCall = WorkerCall
  { binding :: !WorkspaceBinding,
    admission :: !WorkspaceAdmission,
    origin :: !CommandOrigin,
    dispatch :: !DispatchContext,
    site :: !SiteBinding,
    run :: !MachineRun
  }

workerCall :: Harness -> Text -> IO WorkerCall
workerCall h runName = do
  (workerSiteRun', _) <- workerRun h (\_ -> pure ())
  siteHost <- workerSite h workerSiteRun'
  assignment <- workerAssignment h runName
  admission <- siteHost.host.load assignment >>= either (assertFailure . show) pure
  binding <-
    transact h.env (inspectWorkspaceTx admission.workspace) >>= \case
      Right (Just (binding, Ready)) -> pure binding
      other -> assertFailure ("no ready binding: " <> show (fmap (fmap snd) other))
  origin <- freshOrigin h.f
  (operationId, attemptId, owner, generation) <- case origin of
    ToolDispatch operationId attemptId owner generation -> pure (operationId, attemptId, owner, generation)
    SiteControl _ -> assertFailure "a tool origin is needed"
  let digest = executionDigest ("sha256:" <> Text.replicate 64 "d")
      dispatch = DispatchContext (OperationContext (executionIdFor h.assignment) operationId operationId digest digest) attemptId owner generation
  (machineRun, _) <- runOf h runName
  pure
    WorkerCall
      { binding,
        admission,
        origin,
        dispatch,
        site =
          SiteBinding
            { machine = h.record.machine,
              workspace = admission.workspace,
              bindingDigest = admission.bindingDigest,
              repository = bundleRepository admission.instructions,
              base = Just (bundleBase admission.instructions),
              assignment = admission.assignmentId,
              principal = h.f.agent,
              owner = admission.owner,
              epoch = admission.epoch
            },
        run = machineRun {site = relaySite, tier = "worker", workspaceProvider = "shikigami.workspace/1"} :: MachineRun
      }

-- | The routing a reservation records for a call.
callRouting :: WorkerCall -> IO ProcessRouting
callRouting call = do
  payload <- either (assertFailure . Text.unpack) pure (parsePayloadDigest ("sha256:" <> Text.replicate 64 "c"))
  pure (ProcessRouting ProcessRoutingV1 call.dispatch.operation.executionId call.admission.owner payload NeedModel)

-- | Load a worker's workspace on the machine, reserve one replacement of
-- @notes.md@ centrally as the worker's 'reserveFile' would (with the receipt
-- the machine site prepares), and relay it.
reservedReplace :: Harness -> Text -> IO (WorkspaceBinding, FileReceipt, Either Text Aeson.Value)
reservedReplace h runName = do
  call <- workerCall h runName
  routing <- callRouting call
  let prepared = preparedReplacement call.admission call.dispatch (Replacement (workspaceCoordinate "notes.md") Nothing "hello\n")
      registration = FileRegistration call.dispatch.operation call.dispatch.owner routing prepared
  expectStored h.env (reserveWorkspaceEffectTx call.binding call.admission.owner call.admission.epoch prepared.operationId prepared.fingerprint) >>= (@?= Nothing)
  expectStored h.env (registerFileForOwnerTx call.binding call.admission.owner call.admission.epoch registration)
  result <- relayCall call.run call.site call.origin "workspace.edit" "replace" (object ["path" .= ("notes.md" :: Text), "expected" .= ("" :: Text), "content" .= ("hello\n" :: Text)])
  pure (call.binding, prepared, result)

-- | Likewise for a commit on the fixture's commit C, reserved as the
-- worker's 'reserveGit' would.
reservedCommit :: Harness -> Text -> IO (WorkspaceBinding, GitRecord, Either Text Aeson.Value)
reservedCommit h runName = do
  call <- workerCall h runName
  routing <- callRouting call
  now <- getCurrentTime
  let raw = GitRecord GitRecordV1 call.dispatch.operation call.dispatch.attemptId call.dispatch.owner call.dispatch.generation (workspaceBindingDigest call.binding) (bundleDigest call.admission.instructions) (siteGitProfileDigest call.binding.site) (workspaceCoordinate "HEAD") h.f.commitC (workspaceCoordinate "") now (GitRouting routing.executionId routing.identity routing.inputDigest routing.next) GitReserved Nothing
      proposed = raw {fingerprint = gitFingerprint call.binding raw} :: GitRecord
  reserved <- expectStored h.env (reserveGitTx call.binding proposed)
  result <- relayCall call.run call.site call.origin "workspace.git" "commit" (object ["message" .= ("docs: notes" :: Text), "expectedParent" .= h.f.commitC])
  pure (call.binding, reserved, result)

-- | Likewise for a process running the approved rule @build@, reserved as
-- the worker's 'reserveProcess' would.
reservedProcess :: Harness -> Text -> IO (WorkspaceBinding, SiteProcess, Either Text Aeson.Value)
reservedProcess h runName = do
  call <- workerCall h runName
  routing <- callRouting call
  let input = object ["rule" .= ("build" :: Text), "timeoutSeconds" .= (60 :: Int)]
      proposed = SiteProcess call.dispatch.operation call.dispatch.attemptId call.dispatch.owner call.dispatch.generation (workspaceBindingDigest call.binding) (bundleDigest call.admission.instructions) (workspaceCoordinate "sha256:process-input") routing SiteProcessReserved
  reserved <- expectStored h.env (reserveSiteProcessTx call.binding call.admission.owner call.admission.epoch proposed)
  result <- relayCall call.run call.site call.origin "workspace.exec" "run" input
  pure (call.binding, reserved, result)

-- | A machine that answers a launch with a view in this phase.
launchAnswer :: Fixture -> ProcessPhase -> CommandEnvelope -> MachineOperation -> MachineOutcome
launchAnswer f phase envelope = \case
  LaunchProcess _ _
    | ToolDispatch operationId attemptId _ generation <- envelope.binding.origin ->
        ProcessObserved ProcessView {operationId, attemptId, generation, bindingDigest = envelope.binding.bindingDigest, phase, receipt = Nothing} noOutput
  operation -> cannedAnswer f envelope operation

-- | A machine that answers a replacement as the daemon's hosts do, and
-- everything else as 'cannedAnswer'.
daemonAnswer :: Fixture -> CommandEnvelope -> MachineOperation -> MachineOutcome
daemonAnswer f envelope = \case
  ReplaceFile replacement
    | ToolDispatch operationId attemptId _ generation <- envelope.binding.origin ->
        FileReplaced
          FileReceipt
            { operationId,
              attemptId,
              generation,
              fingerprint = replacementFingerprint envelope.binding.bindingDigest operationId replacement,
              bindingDigest = envelope.binding.bindingDigest,
              instructionDigest = bundleDigest (bundleOf f),
              path = replacement.path,
              target = workspaceCoordinate (workspaceCoordinateText replacement.path),
              expected = replacement.expected,
              result = contentDigest replacement.content,
              state = EditApplied
            }
  operation -> cannedAnswer f envelope operation

-- | The machine site's host for a worker's grant.
workerSite :: Harness -> WorkerSiteRun -> IO SiteHost
workerSite h run = do
  (record, _) <- memoryRecord
  target <- either (assertFailure . show) pure (parseSiteTarget "relay-a")
  let context = SiteContext {root = WorkerRoot run, appEnv = h.env, settings = noPackSettings, authority = allowAllForTests, record, requested = Set.empty}
  machineSiteHost context target >>= either (assertFailure . Text.unpack) pure

-- | One worker assignment of the fixture's agent, in a fresh resource root.
workerAssignment :: Harness -> Text -> IO SkillAssignment
workerAssignment h run = do
  now <- getCurrentTime
  root <- newExecutionRootId
  session <- genSessionId
  selection <- either (assertFailure . show) pure (resolveExecutionSelection h.assignment (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just root) now)
  pure (SkillAssignment Nothing (knownWorkflowId run) h.f.agent h.f.identity session selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "the site cannot call a model"))

-- | A provisioned run and the binding its tool commands carry.
provisionedRun :: Harness -> Text -> IO (MachineRun, SiteBinding)
provisionedRun h run = (\(machineRun, binding, _) -> (machineRun, binding)) <$> provisionedRunRecorded h run

-- | A provisioned run and its action record.
provisionedRunRecorded :: Harness -> Text -> IO (MachineRun, SiteBinding, IO [RecordEvent])
provisionedRunRecorded h run = do
  (machineRun, events) <- runOf h run
  provisioned <- provisionRun machineRun h.assignment h.f.identity >>= either (assertFailure . Text.unpack) pure
  pure
    ( machineRun,
      SiteBinding
        { machine = h.record.machine,
          workspace = provisioned.workspace,
          bindingDigest = provisioned.bindingDigest,
          repository = repositoryId "mori://fixture/repo",
          base = Just provisioned.commit,
          assignment = h.assignment,
          principal = h.f.agent,
          owner = h.f.identity,
          epoch = initialRevision
        },
      events
    )

-- | A dispatch of the fixture's tool by a fresh attempt.
freshOrigin :: Fixture -> IO CommandOrigin
freshOrigin f = do
  attempt <- newAttemptId
  pure (withAttempt attempt (f.dispatch (revisionAt 1)))

withAttempt :: AttemptId -> CommandOrigin -> CommandOrigin
withAttempt attempt = \case
  ToolDispatch operation _ owner generation -> ToolDispatch operation attempt owner generation
  SiteControl operation -> SiteControl operation

-- | A command enqueued directly, as a tool would.
enqueue :: Harness -> StateRevision "worker-owner" -> MachineOperation -> IO CommandEnvelope
enqueue h epoch operation = do
  commandId <- newMachineCommandId
  origin <- freshOrigin h.f
  now <- getCurrentTime
  let binding =
        SiteBinding
          { machine = h.record.machine,
            workspace = h.f.first,
            bindingDigest = workspaceCoordinate "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            repository = repositoryId "mori://fixture/repo",
            base = Just h.f.commitC,
            assignment = h.assignment,
            principal = h.f.agent,
            owner = h.f.identity,
            epoch
          }
      envelope = commandFor binding origin operation now 900 commandId
  _ <- expectStored h.env (enqueueCommandTx envelope Nothing)
  pure envelope

openSession :: Harness -> IO MachineSessionId
openSession h = do
  session <- newMachineSessionId
  instance' <- gatewayInstance "central" <$> newMachineSessionId
  now <- getCurrentTime
  expectStored h.env (recordSessionOpenedTx session h.record.machine (machinePublicKeyFrom h.secret) facts instance' now) >>= \case
    SessionOpened _ _ -> pure session
    other -> assertFailure ("session refused: " <> show other)

-- | Wait for a row the predicate selects.
awaitRow :: Harness -> (CommandView -> Bool) -> IO MachineCommandId
awaitRow h wanted = go (100 :: Int)
  where
    go 0 = assertFailure "no row reached the expected state"
    go n = do
      views <- allRows h.env
      case [command | (command, view) <- views, wanted view] of
        command : _ -> pure command
        [] -> threadDelay 100000 >> go (n - 1)

-- | Every command row, in enqueue order.
allRows :: AppEnv -> IO [(MachineCommandId, CommandView)]
allRows env = do
  ids <- transact env (Tx.statement () (preparable "SELECT command_id FROM shikigami.machine_commands ORDER BY enqueued_at, command_id" E.noParams (D.rowList (D.column (D.nonNullable D.text)))))
  commands <- traverse (either (assertFailure . Text.unpack) pure . parseMachineCommandId) ids
  views <- traverse (\command -> fmap (command,) <$> expectStored env (inspectCommandTx command)) commands
  pure [(command, view) | Just (command, view) <- views]

eventually :: String -> IO Bool -> IO ()
eventually label check = go (150 :: Int)
  where
    go 0 = assertFailure label
    go n = check >>= \done -> unless done (threadDelay 100000 >> go (n - 1))

-- | An answer within fifteen seconds.
timeoutResult :: Async a -> IO (Maybe a)
timeoutResult pending = timeout 15000000 (wait pending)

-- The fake daemon -----------------------------------------------------------------------

data Fake = Fake
  { calls :: !(TVar Int),
    ledger :: !(TVar (Map.Map MachineCommandId ReceiptEnvelope)),
    acked :: !(TVar (Set.Set MachineCommandId)),
    -- | Lose the next this many command frames.
    dropCommands :: !(TVar Int),
    -- | Lose the next this many acknowledgements.
    dropAcks :: !(TVar Int),
    answer :: !(CommandEnvelope -> MachineOperation -> MachineOutcome)
  }

newFake :: Fixture -> IO Fake
newFake f = newFakeWith f (cannedAnswer f)

newFakeWith :: Fixture -> (CommandEnvelope -> MachineOperation -> MachineOutcome) -> IO Fake
newFakeWith _ answer = Fake <$> newTVarIO 0 <*> newTVarIO Map.empty <*> newTVarIO Set.empty <*> newTVarIO 0 <*> newTVarIO 0 <*> pure answer

-- | A new session for the machine, served until the returned action closes
-- it.
connect :: Harness -> Fake -> IO (MachineSessionId, IO ())
connect h fake = openSession h >>= serve h fake

-- | What the gateway does around a daemon: the daemon first resends every
-- receipt it holds no acknowledgement for, then the relay delivers.
serve :: Harness -> Fake -> MachineSessionId -> IO (MachineSessionId, IO ())
serve h fake session = do
  queue <- newTQueueIO
  let hooks = relayHooks h.relay
      machine = h.record.machine
      send receipt = hooks.onReceipt machine session receipt >>= mapM_ acknowledge
      acknowledge command = atomically do
        lost <- readTVar fake.dropAcks
        if lost > 0 then writeTVar fake.dropAcks (lost - 1) else modifyTVar' fake.acked (Set.insert command)
      handle = \case
        Command envelope -> do
          dropping <- atomically do
            lost <- readTVar fake.dropCommands
            when (lost > 0) (writeTVar fake.dropCommands (lost - 1))
            pure (lost > 0)
          unless dropping do
            known <- Map.lookup envelope.commandId <$> readTVarIO fake.ledger
            receipt <- case known of
              Just retained -> pure retained
              Nothing -> do
                let fresh = ReceiptEnvelope {commandId = envelope.commandId, binding = envelope.binding, outcome = fake.answer envelope envelope.operation}
                atomically (modifyTVar' fake.calls (+ 1) >> modifyTVar' fake.ledger (Map.insert envelope.commandId fresh))
                pure fresh
            send receipt
        -- The daemon applies a fence before anything else and answers it.
        Fence fence -> hooks.onFenceApplied machine session fence
        _ -> pure ()
  unacknowledged <- atomically do
    held <- readTVar fake.ledger
    acknowledged <- readTVar fake.acked
    pure [receipt | (command, receipt) <- Map.toList held, not (Set.member command acknowledged)]
  mapM_ send unacknowledged
  worker <- async (forever (atomically (readTQueue queue) >>= handle))
  hooks.onSessionStarted machine session (atomically . writeTQueue queue)
  let close = do
        cancel worker
        now <- getCurrentTime
        void (expectStored h.env (recordSessionClosedTx session ClosedByDaemon now))
  pure (session, close)

-- | A machine that provisions at commit C and answers each tool.
cannedAnswer :: Fixture -> CommandEnvelope -> MachineOperation -> MachineOutcome
cannedAnswer f envelope = \case
  Provision _ -> Provisioned f.commitC (bundleOf f)
  ReplaceFile replacement -> case envelope.binding.origin of
    ToolDispatch operationId attemptId _ generation ->
      FileReplaced
        FileReceipt
          { operationId,
            attemptId,
            generation,
            fingerprint = workspaceCoordinate "sha256:fingerprint",
            bindingDigest = envelope.binding.bindingDigest,
            instructionDigest = workspaceCoordinate "sha256:instructions",
            path = replacement.path,
            target = workspaceCoordinate "notes.md",
            expected = replacement.expected,
            result = workspaceCoordinate "sha256:written",
            state = EditApplied
          }
    SiteControl _ -> Unresolved
  GitStatus -> GitObserved f.commitC [] Nothing
  GitDiff _ -> GitObserved f.commitC [] Nothing
  _ -> Unresolved

bundleOf :: Fixture -> InstructionBundle
bundleOf f = either (error . show) id (mkInstructionBundle 65536 (repositoryId "mori://fixture/repo") f.commitC [(workspaceCoordinate "AGENTS.md", "Work carefully.\n")])

partitionProof :: Fixture -> IO PartitionProof
partitionProof f = do
  pending <- either (assertFailure . show) pure (parseProviderReceipt "machine-fence:1")
  oldEpoch <- either (assertFailure . show) pure (parseRevision 3)
  newEpoch <- either (assertFailure . show) pure (parseRevision 4)
  pure
    PartitionProof
      { format = V1,
        workspace = f.first,
        operationId = f.transferT,
        fingerprint = workerCommitmentFor "test" (Aeson.String "transfer"),
        oldEpoch,
        newEpoch,
        pendingFence = pending,
        explicitBase = f.commitD,
        successor = f.second
      }

-- | Wait until the machine has no fence left to apply.
untilApplied :: Harness -> IO ()
untilApplied h = do
  pending <- expectStored h.env (pendingFencesTx h.record.machine)
  unless (null pending) (threadDelay 50000 >> untilApplied h)
