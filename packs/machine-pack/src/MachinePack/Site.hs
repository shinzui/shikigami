{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultiWayIf #-}

-- | The @machines@ workspace site (plan 122, Milestone 2): a run's workspace
-- on an enrolled machine.
--
-- A grant at @machines:<name>@ selects this registration. In the
-- local-operator root its host provisions the workspace on the machine
-- before it admits anything, then serves @workspace.read@,
-- @workspace.edit@ and @workspace.git@ at revision @machine-1@ by relaying
-- each call as a durable command. The central host opens no worktree and
-- reads nothing of the repository.
--
-- Every tool asks the run's authority before it writes a command row
-- (ADR 0036), waits for the machine's receipt, and reports a refusal by its
-- kind only. A receipt that does not arrive in time leaves the command
-- queued and throws, so the executor keeps the attempt uncertain until the
-- gateway publishes the receipt.
module MachinePack.Site
  ( -- * The registration
    machinesProvider,
    machinesSite,
    machineSiteHost,
    admitMachine,
    machineWorkspaceProvider,
    machineRevision,

    -- * One run's site
    MachineRun (..),
    ProvisionedWorkspace (..),
    provisionWorkspace,
    relayCall,
    relayCallWith,
    preparedReplacement,

    -- * Envelopes
    SiteBinding (..),
    commandFor,
    provisioningOperation,

    -- * Waiting for a receipt
    CommandWait (..),
    awaitCommand,
    MachineCommandPending (..),

    -- * Answers, shared with the relay's publication
    toolOperation,
    outcomeKind,
    refusalKind,
    refusalMessage,
  )
where

import Control.Concurrent.Async (async, cancel)
import Control.Concurrent.MVar (newEmptyMVar, takeMVar, tryPutMVar)
import Control.Exception (Exception, SomeAsyncException, SomeException, bracket, fromException, throwIO, try)
import Control.Monad (void, when)
import Data.Aeson (Value (..), object, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseEither)
import Data.Bifunctor (first)
import Data.ByteString qualified as ByteString
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (NominalDiffTime, UTCTime, addUTCTime, diffUTCTime, getCurrentTime)
import Effectful.Dispatch.Static (unsafeEff_)
import Hasql.Connection qualified as Connection
import Hasql.Connection.Settings qualified as Connection.Settings
import Hasql.Notifications (listen, toPgIdentifier, waitForNotifications)
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Kiroku.Store.Connection (ConnectionSettingsM (..))
import MachinePack.Protocol
import MachinePack.Setting (RelaySettings (..), relaySettingsFrom)
import MachinePack.Store
import MachinePack.Types
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEnv (..), runAppIO)
import Shikigami.Authority (Authority, Principal, invokeToolAction)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.AssignmentKey (AssignmentKey, assignmentIdFor)
import Shikigami.Execution.Coordinate (ExecutionCoordinate, executionCoordinate, executionCoordinateText)
import Shikigami.Execution.Identity (operationIdText, operationIdWithPrefix)
import Shikigami.Execution.Transcript (ExecutionSnapshot (..))
import Shikigami.Pack.Sdk
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.StateRevision (StateRevision, initialRevision)
import Shikigami.Trust.LocalOperator.Approvals (mkRuleName)
import Shikigami.WorkerSession.Transfer (FenceOutcome (..), TransferIntent (..), WorkspaceProvider (..), WorkspaceRef (..), matchesFence)
import Shikigami.Workspace.Catalog (repositoryBase, repositoryIdentity)
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..), GitRecord)
import Shikigami.Workspace.Instructions (InstructionBundle, WorkspaceAdmission (..), bundleBase, bundleDigest, bundleRepository, validWorkspacePath)
import Shikigami.Workspace.Provider (FileReceipt (..), ReceiptState (..), Replacement (..), SiteProcess, contentDigest)
import Shikigami.Workspace.Settings (WorkspaceGrant (..))
import Shikigami.Workspace.Site
import Shikigami.Workspace.Types (WorkspaceBinding (..), WorkspaceRequest (..), workspaceBindingDigest)
import Shikigami.Workspace.Value (CapturedBytes, FilePolicy (LocalHostFilesV1), OutputTruncation (..), WorkspaceCoordinate, parseCapturedBytes, workspaceCoordinate, workspaceCoordinateText)
import Shikumi.Tool (SomeTool, ToolError (..), mkDynTool)
import Shikumi.Tool.Output (textToolOutput)
import System.Timeout (timeout)

machinesProvider :: SiteProvider
machinesProvider = either (error . show) id (parseSiteProvider "machines")

-- | The workspace provider coordinate of every machine-site workspace.
machineWorkspaceProvider :: Text
machineWorkspaceProvider = "shikigami.machines/1"

machineRevision :: Text
machineRevision = "machine-1"

machinesSite :: WorkspaceSiteRegistration
machinesSite = WorkspaceSiteRegistration {provider = machinesProvider, hostFor = machineSiteHost}

-- Envelopes ---------------------------------------------------------------------

-- | What every command of one workspace shares.
data SiteBinding = SiteBinding
  { machine :: !MachineId,
    workspace :: !WorkspaceRef,
    bindingDigest :: !(WorkspaceCoordinate "binding-digest"),
    repository :: !RepositoryId,
    base :: !(Maybe (WorkspaceCoordinate "git-object")),
    assignment :: !AssignmentKey,
    principal :: !AgentName,
    owner :: !AgentIdentity,
    epoch :: !(StateRevision "worker-owner")
  }

-- | The envelope of one operation; its deadline is @commandSeconds@ after
-- it is issued.
commandFor :: SiteBinding -> CommandOrigin -> MachineOperation -> UTCTime -> NominalDiffTime -> MachineCommandId -> CommandEnvelope
commandFor site origin operation issuedAt commandSeconds commandId =
  CommandEnvelope
    { commandId,
      binding =
        CommandBinding
          { machine = site.machine,
            workspace = site.workspace,
            bindingDigest = site.bindingDigest,
            repository = site.repository,
            base = site.base,
            assignment = site.assignment,
            principal = site.principal,
            owner = site.owner,
            epoch = site.epoch,
            origin
          },
      operation,
      deadline = addUTCTime commandSeconds issuedAt,
      issuedAt
    }

-- | The control operation that provisions a workspace: one per workspace,
-- so a retried provisioning converges on its origin.
provisioningOperation :: WorkspaceRef -> CommandOrigin
provisioningOperation workspace = SiteControl (operationIdWithPrefix ('m' :| "achine-provision-") (workspaceResource workspace))

-- The host -----------------------------------------------------------------------

-- | What the site's tools act for: one local-operator run, or one worker's
-- grant, whose run is the snapshot's or the assignment's.
data MachineRun = MachineRun
  { env :: !AppEnv,
    relay :: !RelaySettings,
    -- | The run's authority, asked before every command row.
    authority :: !Authority,
    principal :: !Principal,
    record :: !ActionRecord,
    -- | Absent until a worker's load or tool call names its run.
    runId :: !(Maybe WorkflowId),
    agent :: !AgentName,
    repository :: !RepositoryId,
    -- | The approvals entry's base text, which the machine resolves.
    base :: !Text,
    machine :: !MachineRecord,
    site :: !WorkspaceSite,
    -- | The tier its record entries carry.
    tier :: !Text,
    -- | The provider of the workspace refs this root admits: the machine's
    -- own under the local-operator tier, the kernel's for a worker, which
    -- keeps the central binding row.
    workspaceProvider :: !Text,
    -- | Before each tool call, the snapshot's identity still has authority.
    active :: !(ExecutionSnapshot -> IO (Either Text ())),
    -- | For a worker: check a replacement's dispatch and reserve its effect
    -- centrally before the command row exists.
    reserveFile :: !(Maybe (ExecutionSnapshot -> DispatchContext -> Value -> FileReceipt -> IO (Either Text SiteFileEffect))),
    -- | For a worker: likewise for a commit.
    reserveGit :: !(Maybe (ExecutionSnapshot -> DispatchContext -> Value -> WorkspaceCoordinate "git-object" -> IO (Either Text GitRecord))),
    -- | For a worker: likewise for a process.
    reserveProcess :: !(Maybe (ExecutionSnapshot -> DispatchContext -> Value -> IO (Either Text SiteProcess)))
  }

-- | A workspace the machine provisioned: the commit it resolved, the
-- instruction bundle at that commit, and the digest every later command of
-- the workspace carries.
data ProvisionedWorkspace = ProvisionedWorkspace
  { workspace :: !WorkspaceRef,
    commit :: !(WorkspaceCoordinate "git-object"),
    instructions :: !InstructionBundle,
    bindingDigest :: !(WorkspaceCoordinate "binding-digest")
  }

-- | The host that provisions and relays, once 'admitMachine' admits the
-- target.
machineSiteHost :: SiteContext -> SiteTarget -> IO (Either Text SiteHost)
machineSiteHost context target = case context.root of
  WorkerRoot run ->
    admitMachine context.appEnv context.requested target >>= \case
      Left problem -> pure (Left problem)
      Right record -> do
        let machineRun =
              MachineRun
                { env = context.appEnv,
                  relay = relaySettingsFrom context.settings,
                  authority = context.authority,
                  principal = run.grant.principal,
                  record = context.record,
                  runId = Nothing,
                  agent = run.grant.agent,
                  repository = repositoryIdentity run.repository,
                  base = workspaceCoordinateText (repositoryBase run.repository),
                  machine = record,
                  site = PackSite machinesProvider target,
                  tier = "worker",
                  -- The kernel's provider: the worker's reservation keeps the row.
                  workspaceProvider = "shikigami.workspace/1",
                  active = run.active,
                  reserveFile = Just run.reserveFile,
                  reserveGit = Just run.reserveGit,
                  reserveProcess = Just run.reserveProcess
                }
            adapters = machineAdapters machineRun
        pure case durableCapabilityRuntime adapters of
          Left problem -> Left problem
          Right capabilities -> Right SiteHost {host = WorkspaceHost {capabilities, load = provisionForWorker machineRun run}, adapters, transfers = Just (machineTransfers machineRun run)}
  LocalOperatorRoot run ->
    admitMachine context.appEnv context.requested target >>= \case
      Left problem -> pure (Left problem)
      Right record -> do
        let machineRun =
              MachineRun
                { env = context.appEnv,
                  relay = relaySettingsFrom context.settings,
                  authority = context.authority,
                  principal = run.principal,
                  record = context.record,
                  runId = Just run.runId,
                  agent = run.agent,
                  repository = run.repository.identity,
                  base = run.repository.base,
                  machine = record,
                  site = PackSite machinesProvider target,
                  tier = "local-operator",
                  workspaceProvider = machineWorkspaceProvider,
                  active = \_ -> pure (Right ()),
                  reserveFile = Nothing,
                  reserveGit = Nothing,
                  reserveProcess = Nothing
                }
            adapters = machineAdapters machineRun
        pure case durableCapabilityRuntime adapters of
          Left problem -> Left problem
          Right capabilities -> Right SiteHost {host = WorkspaceHost {capabilities, load = provision machineRun}, adapters, transfers = Nothing}

-- | Refuse, before any row exists, a target that is not an enrolled
-- machine, and process tools on a machine without a containment profile.
admitMachine :: AppEnv -> Set.Set CapabilityId -> SiteTarget -> IO (Either Text MachineRecord)
admitMachine env requested target = case parseMachineName (siteTargetText target) of
  Left _ -> pure (Left "the site target is not a machine name")
  Right name ->
    transact env (inspectMachineTx name) >>= \case
      Right (Right (Just (record, _)))
        | record.status /= Enrolled -> pure (Left (notEnrolled name))
        | requestsProcesses && not (contained record) -> pure (Left ("machine " <> machineNameText name <> " has no process containment profile, so workspace.exec cannot run there"))
        | otherwise -> pure (Right record)
      Right (Right Nothing) -> pure (Left (notEnrolled name))
      _ -> pure (Left "the machine registry is unavailable")
  where
    requestsProcesses = either (const False) (`Set.member` requested) (mkCapabilityId "workspace.exec")
    notEnrolled name = "machine " <> machineNameText name <> " is not enrolled"

-- | Provision the run's workspace on the machine and admit it. Nothing is
-- admitted until the machine has resolved the base and returned the
-- instruction bundle at that commit.
provision :: MachineRun -> SkillAssignment -> IO (Either ExecutionError WorkspaceAdmission)
provision machineRun assignment = case assignment.selection.rootId of
  Nothing -> refused "a machine workspace needs a resource root"
  Just rootId
    | Just assignment.runId /= machineRun.runId -> refused "the assignment is not this run's"
    | otherwise ->
        provisionWorkspace machineRun assignment.runId assignment.selection.assignmentId assignment.identity >>= \case
          Left problem -> refused problem
          Right provisioned ->
            pure
              ( Right
                  WorkspaceAdmission
                    { workspace = provisioned.workspace,
                      bindingDigest = provisioned.bindingDigest,
                      runId = assignment.runId,
                      assignmentId = assignment.selection.assignmentId,
                      rootId,
                      owner = assignment.identity,
                      epoch = initialRevision,
                      instructions = provisioned.instructions,
                      filePolicy = Just LocalHostFilesV1,
                      site = machineRun.site
                    }
              )
  where
    refused = pure . Left . ExecutionPolicyRefused

-- | Provision a worker's workspace on the machine at the grant's approved
-- commit, then have the worker reserve its central binding row. The
-- workspace is the one the worker's reservation binds, so every command
-- and the row name the same ref; the row's digest is the binding digest
-- every later command carries.
provisionForWorker :: MachineRun -> WorkerSiteRun -> SkillAssignment -> IO (Either ExecutionError WorkspaceAdmission)
provisionForWorker template run assignment =
  run.request assignment >>= \case
    Left problem -> refused problem
    -- A follow-up resumes the session's workspace, which the machine
    -- provisioned for the session's first assignment: its settled
    -- provisioning answers the commit and bundle, and nothing is sent.
    Right planned | Just _ <- planned.resumed -> do
      provisioned <- transact machineRun.env (inspectOriginTx (provisioningOperation planned.workspace))
      case provisioned of
        Right (Right (Just view))
          | view.envelope.binding.machine == machineRun.machine.machine,
            view.envelope.binding.workspace == planned.workspace,
            Just (Provisioned commit instructions) <- view.outcome ->
              admit "machine.resumed" planned view.envelope.commandId commit instructions
        Right (Right _) -> refused ("machine " <> name <> " never provisioned the session's workspace")
        _ -> refused "the command store is unavailable"
    Right planned -> case parseBaseSelector machineRun.base of
      Left _ -> refused "the grant's base is not a base selector"
      Right selector -> do
        let request = planned.request
            site =
              SiteBinding
                { machine = machineRun.machine.machine,
                  workspace = planned.workspace,
                  bindingDigest = workspaceCoordinate (versionedDigest "shikigami.machine-provision/1" (object ["site" .= workspaceSiteText machineRun.site, "workspace" .= workspaceResource planned.workspace, "repository" .= repositoryIdText machineRun.repository, "selector" .= baseSelectorText selector, "owner" .= request.owner])),
                  repository = machineRun.repository,
                  base = Nothing,
                  assignment = assignment.selection.assignmentId,
                  principal = machineRun.agent,
                  owner = request.owner,
                  epoch = request.epoch
                }
        relayed machineRun site (provisioningOperation planned.workspace) (Provision selector) >>= \case
          Left problem -> refused problem
          Right (CommandSettledWith command (Provisioned commit instructions)) -> admit "machine.provisioned" planned command commit instructions
          Right (CommandSettledWith _ outcome) -> refused ("machine " <> name <> " answered provisioning with " <> outcomeKind outcome)
          Right (CommandRefusedWith _ refusal) -> refused ("machine " <> name <> " refused to provision: " <> refusalKind refusal)
          Right (CommandPending _) -> refused ("machine " <> name <> " did not provision in time")
  where
    machineRun :: MachineRun
    machineRun = template {runId = Just assignment.runId}
    name = machineNameText machineRun.machine.name
    refused = pure . Left . ExecutionPolicyRefused
    admit event planned command commit instructions
      | workspaceCoordinateText commit /= machineRun.base = refused "the machine provisioned another commit than the grant's base"
      | otherwise =
          run.reserve assignment planned instructions >>= \case
            Left problem -> refused problem
            Right binding -> do
              note machineRun event (object ["machine" .= machineRun.machine.name, "command" .= command, "workspace" .= workspaceResource planned.workspace, "commit" .= commit])
              pure (Right (workerSiteAdmission machineRun.site assignment planned binding instructions))

-- | The control operation that fences a workspace for one transfer: a
-- retried transfer converges on its command.
fenceOperation :: TransferIntent -> CommandOrigin
fenceOperation intent = SiteControl (operationIdWithPrefix ('m' :| "achine-fence-") (operationIdText intent.operationId))

-- | A worker's transfer route for its workspaces on this machine. A
-- connected machine is fenced: the worker freezes the workspace centrally,
-- the machine settles it and raises its fence for the new epoch, and the
-- worker then retains the fence, once every effect there has settled. A
-- machine that is not connected leaves the transfer unresolved and nothing
-- changes; a transfer across a partition is plan 122's later step. A write
-- is admitted centrally: the machine refuses every command below its fence.
machineTransfers :: MachineRun -> WorkerSiteRun -> WorkspaceProvider
machineTransfers machineRun run = WorkspaceProvider {reconcile, admitWrite = run.admitWrite}
  where
    -- A transfer already relocated stays relocated, even once the machine
    -- returns. Otherwise a connected machine is fenced, and an absent one
    -- waits for an operator's explicit base (@machines relocate@).
    reconcile intent =
      transact machineRun.env (transferFenceTx intent.operationId) >>= \case
        Right (Right (Just _)) -> relocate intent
        Right (Right Nothing) ->
          transact machineRun.env (inspectMachineTx machineRun.machine.name) >>= \case
            Right (Right (Just (_, Connected _ _))) -> fence intent
            Right (Right _) -> relocate intent
            _ -> pure FenceUnavailable
        _ -> pure FenceUnavailable
    -- Across a partition: freeze the workspace centrally, record the fence
    -- the machine applies before anything else when it returns, supersede
    -- the former owner's unsettled commands, and answer the partition
    -- record, whose successor works in a new workspace at the base.
    relocate intent =
      transact machineRun.env (relocationBaseTx intent.operationId) >>= \case
        Right (Right Nothing) -> pure FenceUnresolved
        Right (Right (Just base)) ->
          run.beginTransfer intent >>= \case
            Left outcome -> pure outcome
            Right (_, Just proof) -> pure (FencedAndSettled proof)
            Right (binding, Nothing) -> do
              let pending = FenceEnvelope {workspace = binding.workspace, fencedBelow = intent.newEpoch, transfer = intent.operationId}
              now <- getCurrentTime
              transact machineRun.env (relocateAcrossPartitionTx machineRun.machine.machine pending now) >>= \case
                Right (Right superseded) ->
                  run.relocate intent base (fenceValue pending) >>= \case
                    Left outcome -> pure outcome
                    Right proof -> do
                      note machineRun "machine.relocated" (object ["machine" .= machineRun.machine.name, "workspace" .= workspaceResource binding.workspace, "superseded" .= superseded])
                      pure (SupersededAcrossPartition proof)
                _ -> pure FenceUnavailable
        _ -> pure FenceUnavailable
    fence intent =
      run.beginTransfer intent >>= \case
        Left outcome -> pure outcome
        Right (_, Just proof) -> pure (FencedAndSettled proof)
        Right (binding, Nothing) -> do
          let site =
                SiteBinding
                  { machine = machineRun.machine.machine,
                    workspace = binding.workspace,
                    bindingDigest = workspaceBindingDigest binding,
                    repository = machineRun.repository,
                    base = Just binding.base,
                    assignment = assignmentIdFor (unWorkflowId binding.request.runId),
                    principal = machineRun.agent,
                    owner = intent.oldOwner,
                    epoch = intent.oldEpoch
                  }
          relayed machineRun site (fenceOperation intent) (FenceOwner intent) >>= \case
            Right (CommandSettledWith command (Fenced (FencedAndSettled proof)))
              | matchesFence intent proof -> do
                  note machineRun "machine.fenced" (object ["machine" .= machineRun.machine.name, "command" .= command, "workspace" .= workspaceResource binding.workspace])
                  run.retainFence intent
            Right (CommandSettledWith _ (Fenced _)) -> pure FenceUnresolved
            Right (CommandSettledWith _ _) -> pure FenceConflict
            Right (CommandRefusedWith _ MachineRevoked) -> pure FenceUnresolved
            Right (CommandRefusedWith _ _) -> pure FenceConflict
            Right (CommandPending _) -> pure FenceUnresolved
            Left _ -> pure FenceUnavailable

-- | Enqueue the workspace's 'Provision' and wait for the machine to resolve
-- the base. A refusal names its kind; a machine that does not answer in time
-- leaves the command queued, to converge when the run is admitted again.
provisionWorkspace :: MachineRun -> WorkflowId -> AssignmentKey -> AgentIdentity -> IO (Either Text ProvisionedWorkspace)
provisionWorkspace machineRun runId assignment owner = case parseBaseSelector machineRun.base of
  Left _ -> pure (Left "the approvals entry's base is not a base selector")
  Right selector -> do
    let repository = machineRun.repository
        name = machineNameText machineRun.machine.name
        workspace = WorkspaceRef (workspaceCoordinate machineWorkspaceProvider) (workspaceCoordinate (runSuffix runId machineRun.machine.name repository))
        site =
          SiteBinding
            { machine = machineRun.machine.machine,
              workspace,
              bindingDigest = workspaceCoordinate (versionedDigest "shikigami.machine-provision/1" (object ["site" .= workspaceSiteText machineRun.site, "workspace" .= workspaceResource workspace, "repository" .= repositoryIdText repository, "selector" .= baseSelectorText selector, "owner" .= owner])),
              repository,
              base = Nothing,
              assignment,
              principal = machineRun.agent,
              owner,
              epoch = initialRevision
            }
    relayed machineRun site (provisioningOperation workspace) (Provision selector) >>= \case
      Left problem -> pure (Left problem)
      Right (CommandSettledWith command (Provisioned commit instructions))
        | bundleRepository instructions /= repository || bundleBase instructions /= commit -> pure (Left "the machine's instruction bundle does not match its provisioned commit")
        | otherwise -> do
            note machineRun "machine.provisioned" (object ["machine" .= machineRun.machine.name, "command" .= command, "workspace" .= workspaceResource workspace, "commit" .= commit])
            let bindingDigest = workspaceCoordinate (versionedDigest "shikigami.machine-binding/1" (object ["site" .= workspaceSiteText machineRun.site, "repository" .= repositoryIdText repository, "commit" .= commit, "workspace" .= workspaceResource workspace, "run" .= unWorkflowId runId]))
            pure (Right ProvisionedWorkspace {workspace, commit, instructions, bindingDigest})
      Right (CommandSettledWith _ outcome) -> pure (Left ("machine " <> name <> " answered provisioning with " <> outcomeKind outcome))
      Right (CommandRefusedWith _ refusal) -> pure (Left ("machine " <> name <> " refused to provision: " <> refusalKind refusal))
      Right (CommandPending _) -> pure (Left ("machine " <> name <> " did not provision in time"))

-- | One workspace per run, machine and repository, found again when the
-- run resumes.
runSuffix :: WorkflowId -> MachineName -> RepositoryId -> Text
runSuffix runId name repository = "run-" <> Text.take 32 (Text.drop 7 (versionedDigest "shikigami.machine-workspace/1" (object ["run" .= unWorkflowId runId, "machine" .= name, "repository" .= repositoryIdText repository])))

-- | Enqueue the operation, converging on its origin, and wait for it.
relayed :: MachineRun -> SiteBinding -> CommandOrigin -> MachineOperation -> IO (Either Text CommandWait)
relayed machineRun site origin operation = do
  commandId <- newMachineCommandId
  now <- getCurrentTime
  transact machineRun.env (enqueueCommandTx (commandFor site origin operation now machineRun.relay.commandSeconds commandId) Nothing) >>= \case
    Left _ -> pure (Left "the command store is unavailable")
    Right (Left (CommandRefusedFor refusal)) -> pure (Right (CommandRefusedWith Nothing refusal))
    Right (Left problem) -> pure (Left ("the command was refused: " <> commandStoreErrorName problem))
    Right (Right enqueued) -> Right <$> awaitCommand machineRun.env machineRun.relay (enqueuedEnvelope enqueued).commandId

-- Waiting --------------------------------------------------------------------------

data CommandWait
  = CommandSettledWith !MachineCommandId !MachineOutcome
  | -- | No command when the store refused it before it was queued.
    CommandRefusedWith !(Maybe MachineCommandId) !MachineRefusal
  | -- | Unresolved on the machine, superseded, or not settled in time.
    CommandPending !MachineCommandId

-- | Thrown by a tool whose command did not settle, so the executor keeps the
-- attempt's uncertain effect until the receipt is published.
newtype MachineCommandPending = MachineCommandPending MachineCommandId
  deriving stock (Show)

instance Exception MachineCommandPending

-- | Wait up to @waitSeconds@ for the command to settle, be refused or be
-- reported unresolved. A settlement notification wakes the wait at once;
-- without one the row is read again every @adapterFallbackSeconds@.
awaitCommand :: AppEnv -> RelaySettings -> MachineCommandId -> IO CommandWait
awaitCommand env relay command = do
  until' <- addUTCTime relay.waitSeconds <$> getCurrentTime
  wake <- newEmptyMVar
  let settledPayload = Text.Encoding.encodeUtf8 ("settled:" <> machineCommandIdText command)
      -- Without a listening connection the wait still re-reads the row.
      listener = do
        acquired <- Connection.acquire (Connection.Settings.connectionString env.connectionSettings.connString)
        case acquired of
          Left _ -> pure Nothing
          Right connection ->
            try @SomeException (listen connection (toPgIdentifier commandsChannel)) >>= \case
              Left problem | Just (_ :: SomeAsyncException) <- fromException problem -> Connection.release connection >> throwIO problem
              Left _ -> Connection.release connection >> pure Nothing
              Right () -> Just . (connection,) <$> async (waitForNotifications (\_ payload -> when (payload == settledPayload) (void (tryPutMVar wake ()))) connection)
      release = \case
        Nothing -> pure ()
        Just (connection, thread) -> cancel thread >> Connection.release connection
      loop = do
        view <- transactCommand env (inspectCommandTx command)
        case view of
          Just found | Just outcome <- terminal found -> pure outcome
          _ -> do
            now <- getCurrentTime
            if now >= until'
              then pure (CommandPending command)
              else do
                let pause = min relay.adapterFallbackSeconds (diffUTCTime until' now)
                _ <- timeout (ceiling (pause * 1000000)) (takeMVar wake)
                loop
  bracket (try @SomeException listener >>= either (\problem -> maybe (pure Nothing) (\(async' :: SomeAsyncException) -> throwIO async') (fromException problem)) pure) release (const loop)
  where
    terminal found = case (found.state, found.outcome) of
      (CommandSettled, Just outcome) -> Just (CommandSettledWith command outcome)
      (CommandRefused, Just (RefusedByMachine refusal)) -> Just (CommandRefusedWith (Just command) refusal)
      (CommandUnresolved, _) -> Just (CommandPending command)
      (CommandSuperseded, _) -> Just (CommandPending command)
      _ -> Nothing

-- Adapters ---------------------------------------------------------------------------

-- | Whether the machine reported a process containment profile, so its
-- daemon runs the rules its own approvals file declares.
contained :: MachineRecord -> Bool
contained record = case record.containment of
  Just (SystemdCgroupV2 _) -> True
  _ -> False

machineAdapters :: MachineRun -> [DurableAdapter]
machineAdapters machineRun =
  [ adapter "workspace.read" [("read", Observation), ("glob", Observation)] [readContract, globContract],
    adapter "workspace.edit" [("read", Observation), ("replace", IdempotentMutation)] [readContract, replaceContract],
    adapter "workspace.git" [("status", Observation), ("diff", Observation), ("commit", IdempotentMutation)] [statusContract, diffContract, commitContract]
  ]
    -- The machine's own approvals file approves each rule (its program,
    -- arguments and limits); the run's authority approves the capability.
    <> [adapter "workspace.exec" [("run", IdempotentMutation)] [runContract] | contained machineRun.machine]
  where
    runContract =
      contract
        "run"
        "Run one command rule that the machine's operator approved for this agent, in the run's workspace on the machine, under the rule's deadline and containment. Omit timeoutSeconds to use the rule's deadline; a shorter one stops the command sooner, and a longer one is refused. Returns the exit outcome and stdout and stderr, each up to the rule's output limit."
        ( object
            [ "type" .= ("object" :: Text),
              "properties" .= object ["rule" .= object ["type" .= ("string" :: Text)], "timeoutSeconds" .= object ["type" .= ("integer" :: Text), "minimum" .= (1 :: Int), "maximum" .= (86400 :: Int)]],
              "required" .= ["rule" :: Text],
              "additionalProperties" .= False
            ]
        )
        UncertainEffect
    adapter capability tools contracts =
      let descriptor' = CapabilityDescriptor (must (mkCapabilityId capability)) (must (mkCapabilityRevision machineRevision)) [CapabilityToolDescriptor (executionCoordinate name) class' | (name, class') <- tools]
       in DurableAdapter descriptor' contracts (prepare machineRun capability contracts)
    readContract = contract "read" "Read a UTF-8 file of the run's workspace on the machine (at most 256 KiB). Returns its content and contentDigest." (schema ["path"]) RepeatableObservation
    globContract = contract "glob" "List the files of the run's workspace on the machine that match a pattern: * within one path segment, ** across segments, ? one character." (schema ["pattern"]) RepeatableObservation
    replaceContract = contract "replace" "Write a file of the run's workspace on the machine. Give the contentDigest read before (empty for a new file); replaying the same content succeeds." (schema ["path", "expected", "content"]) IdempotentEffect
    statusContract = contract "status" "Show the HEAD of the run's workspace on the machine and its changed paths." (schema []) RepeatableObservation
    diffContract = contract "diff" "Show the diff of the run's workspace on the machine (at most 32 KiB)." (schema []) RepeatableObservation
    commitContract = contract "commit" "Commit every change in the run's workspace on the machine with a message. expectedParent must be the HEAD that status reported." (schema ["message", "expectedParent"]) UncertainEffect
    contract name description schema' recovery = DurableToolContract (executionCoordinate name) description schema' recovery NoInvoiceCost
    schema fields =
      object
        [ "type" .= ("object" :: Text),
          "properties" .= object [Key.fromText field .= object ["type" .= ("string" :: Text)] | field <- fields],
          "required" .= fields,
          "additionalProperties" .= False
        ]

-- | Refuse a snapshot this site did not admit, then build the named tool.
prepare :: MachineRun -> Text -> [DurableToolContract] -> ExecutionSnapshot -> DispatchContext -> ExecutionCoordinate "tool-name" -> IO (Either ExecutionError SomeTool)
prepare template capability contracts snapshot dispatch requested = case snapshot.workspace of
  Just admitted
    | admitted.site == machineRun.site,
      workspaceCoordinateText admitted.workspace.provider == machineRun.workspaceProvider,
      admitted.filePolicy == Just LocalHostFilesV1 -> case [c | c <- contracts, c.name == requested] of
        [] -> pure (Left (ExecutionPolicyRefused "unknown machine workspace tool"))
        DurableToolContract {description, schema} : _ -> do
          let name = executionCoordinateText requested
              site =
                SiteBinding
                  { machine = machineRun.machine.machine,
                    workspace = admitted.workspace,
                    bindingDigest = admitted.bindingDigest,
                    repository = bundleRepository admitted.instructions,
                    base = Just (bundleBase admitted.instructions),
                    assignment = admitted.assignmentId,
                    principal = machineRun.agent,
                    owner = admitted.owner,
                    epoch = admitted.epoch
                  }
              origin = ToolDispatch dispatch.operation.operationId dispatch.attemptId dispatch.owner dispatch.generation
          pure
            ( Right
                ( mkDynTool name description schema \input -> unsafeEff_ do
                    result <-
                      machineRun.active snapshot >>= \case
                        Left problem -> pure (Left problem)
                        Right () -> relayCallWith (reserveEffect admitted) machineRun site origin capability name input
                    pure (either (Left . ToolRunFailed name) (Right . textToolOutput . Text.Encoding.decodeUtf8 . ByteString.toStrict . Aeson.encode) result)
                )
            )
  _ -> pure (Left (ExecutionPolicyRefused "the snapshot was not admitted by this machine site"))
  where
    machineRun :: MachineRun
    machineRun = template {runId = Just snapshot.runId}
    -- A worker's replacement is reserved with the receipt the machine
    -- will return, its commit on the expected parent, and its process,
    -- before the command row exists.
    reserveEffect admitted input = \case
      ReplaceFile replacement
        | Just reserve <- machineRun.reserveFile ->
            fmap (const ()) <$> reserve snapshot dispatch input (preparedReplacement admitted dispatch replacement)
      GitCommit request
        | Just reserve <- machineRun.reserveGit ->
            fmap (const ()) <$> reserve snapshot dispatch input request.expectedParent
      LaunchProcess _ _
        | Just reserve <- machineRun.reserveProcess ->
            fmap (const ()) <$> reserve snapshot dispatch input
      _ -> pure (Right ())

-- | The receipt a replacement's machine returns once applied, prepared: a
-- worker reserves the effect with it before the command row exists.
preparedReplacement :: WorkspaceAdmission -> DispatchContext -> Replacement -> FileReceipt
preparedReplacement admitted dispatch replacement =
  FileReceipt
    { operationId = dispatch.operation.operationId,
      attemptId = dispatch.attemptId,
      generation = dispatch.generation,
      fingerprint = replacementFingerprint admitted.bindingDigest dispatch.operation.operationId replacement,
      bindingDigest = admitted.bindingDigest,
      instructionDigest = bundleDigest admitted.instructions,
      path = replacement.path,
      target = workspaceCoordinate (workspaceCoordinateText replacement.path),
      expected = replacement.expected,
      result = contentDigest replacement.content,
      state = EditPrepared
    }

-- | One tool call: authorize, relay, wait, and answer from the receipt. A
-- command that does not settle in time throws 'MachineCommandPending'.
relayCall :: MachineRun -> SiteBinding -> CommandOrigin -> Text -> Text -> Value -> IO (Either Text Value)
relayCall = relayCallWith (\_ _ -> pure (Right ()))

-- | 'relayCall', with a step after authorization and before the command
-- row: a worker's effect reservation.
relayCallWith :: (Value -> MachineOperation -> IO (Either Text ())) -> MachineRun -> SiteBinding -> CommandOrigin -> Text -> Text -> Value -> IO (Either Text Value)
relayCallWith before machineRun site origin capability name input = case toolOperation capability name input of
  Left problem -> pure (Left problem)
  Right (operation, answer) ->
    (authorize `andThen` \() -> before input operation) >>= \case
      Left problem -> pure (Left problem)
      Right () ->
        relayed machineRun site origin operation >>= \case
          Left problem -> pure (Left problem)
          Right (CommandRefusedWith command refusal) -> do
            note machineRun "machine.command.refused" (object ["machine" .= machineRun.machine.name, "command" .= command, "capability" .= capability, "tool" .= name, "refusal" .= refusalKind refusal])
            pure (Left (refusalMessage refusal))
          Right (CommandPending command) -> throwIO (MachineCommandPending command)
          Right (CommandSettledWith command outcome) -> do
            -- The command and its outcome's kind, and a commit's id; never
            -- a path or content.
            let committed = case outcome of
                  GitCommitted candidate -> ["commit" .= candidate.result]
                  _ -> []
            note machineRun "machine.command.settled" (object (["machine" .= machineRun.machine.name, "command" .= command, "capability" .= capability, "tool" .= name, "outcome" .= outcomeKind outcome] <> committed))
            -- The kind every host records for a commit; the run's summary
            -- names it with the site.
            case outcome of
              GitCommitted candidate -> note machineRun "commit.created" (object ["site" .= workspaceSiteText machineRun.site, "parent" .= candidate.parent, "commit" .= candidate.result, "repository" .= repositoryIdText site.repository])
              _ -> pure ()
            pure (answer outcome)
  where
    authorize = case invokeToolAction capability machineRevision name of
      Left problem -> pure (Left problem)
      Right action -> first (const ("the operator did not grant " <> capability <> " " <> name)) . fmap (const ()) <$> machineRun.authority.decide machineRun.principal action
    andThen first' next = first' >>= either (pure . Left) next

-- | The operation a tool call sends, and how its receipt answers the model.
-- The gateway answers a late receipt through the same function.
-- | What a machine's refusal tells the model. The waiting tool and a late
-- receipt's publication say the same, or the publication conflicts with
-- the result already recorded for the attempt.
refusalMessage :: MachineRefusal -> Text
refusalMessage = \case
  PathUnavailable -> "the path names no readable file in the workspace, names .git, or passes through a symbolic link"
  refusal -> "the machine refused: " <> refusalKind refusal

toolOperation :: Text -> Text -> Value -> Either Text (MachineOperation, MachineOutcome -> Either Text Value)
toolOperation capability name input = case (capability, name) of
  (_, "read") -> do
    path <- pathIn input
    pure
      ( ReadFile (workspaceCoordinate path) (bytes 262144),
        \case
          FileRead digest content truncation -> case Text.Encoding.decodeUtf8' (boundedContentBytes content) of
            Left _ -> Left "the file is not UTF-8 text"
            Right text
              | truncation == OutputTruncated -> Left "the file is larger than 256 KiB"
              | otherwise -> Right (object ["path" .= path, "content" .= text, "contentDigest" .= digest])
          other -> unexpected other
      )
  ("workspace.read", "glob") -> do
    pattern' <- field "pattern"
    pure
      ( ListFiles (workspaceCoordinate (literalPrefix pattern')) (bytes 65536),
        \case
          FilesListed paths truncation -> Right (object ["pattern" .= pattern', "paths" .= filter (globMatches pattern') (workspaceCoordinateText <$> paths), "truncated" .= (truncation == OutputTruncated)])
          other -> unexpected other
      )
  ("workspace.edit", "replace") -> do
    path <- pathIn input
    expected <- field "expected"
    content <- field "content"
    when (ByteString.length (Text.Encoding.encodeUtf8 content) > 262144) (Left "the content is larger than 256 KiB")
    pure
      ( ReplaceFile Replacement {path = workspaceCoordinate path, expected = if Text.null expected then Nothing else Just (workspaceCoordinate expected), content},
        \case
          FileReplaced receipt
            | receipt.state == EditRefused -> Left "the file changed since it was read; read it again"
            | otherwise -> Right (object ["path" .= path, "contentDigest" .= receipt.result])
          other -> unexpected other
      )
  ("workspace.git", "status") ->
    pure
      ( GitStatus,
        \case
          GitObserved head' changed _ -> Right (object ["head" .= head', "changed" .= changed])
          other -> unexpected other
      )
  ("workspace.git", "diff") ->
    pure
      ( GitDiff (bytes 32768),
        \case
          GitObserved head' changed diff -> Right (object ["head" .= head', "changed" .= changed, "diff" .= maybe "" (Text.Encoding.decodeUtf8Lenient . boundedContentBytes) diff])
          other -> unexpected other
      )
  ("workspace.git", "commit") -> do
    message <- field "message"
    expectedParent <- field "expectedParent"
    when (Text.null (Text.strip message)) (Left "the commit message is empty")
    pure
      ( GitCommit GitCommitRequest {expectedParent = workspaceCoordinate expectedParent, message = workspaceCoordinate (Text.strip message)},
        \case
          GitCommitted candidate -> Right (object ["commit" .= candidate.result, "parent" .= candidate.parent, "paths" .= candidate.paths])
          -- The machine made no commit and reports what it sees.
          GitObserved head' changed _
            | null changed -> Left "nothing changed; there is nothing to commit"
            | otherwise -> Left ("HEAD is " <> workspaceCoordinateText head' <> ", not the expected parent; call status again")
          other -> unexpected other
      )
  ("workspace.exec", "run") -> do
    rule <- field "rule"
    name' <- mkRuleName rule
    seconds <- first Text.pack (parseEither (Aeson.withObject "input" (.:? "timeoutSeconds")) input)
    launch <- mkLaunchInput seconds Nothing
    pure (LaunchProcess name' launch, processAnswer rule)
  _ -> Left "unknown tool"
  where
    field key = first Text.pack (parseEither (Aeson.withObject "input" (.: Key.fromText key)) input)
    unexpected outcome = Left ("the machine answered with an unexpected receipt: " <> outcomeKind outcome)
    bytes :: Integer -> CapturedBytes
    bytes = either (error . show) id . parseCapturedBytes

-- | A settled process's answer: its outcome and bounded output. The view
-- is read through its wire form, which is all the SDK exposes of it.
processAnswer :: Text -> MachineOutcome -> Either Text Value
processAnswer rule = \case
  ProcessObserved view output -> case Aeson.toJSON view of
    Object fields -> case (KeyMap.lookup "phase" fields, KeyMap.lookup "receipt" fields) of
      (Just (String "ProcessSettled"), Just (Object receipt)) ->
        Right
          ( object
              [ "rule" .= rule,
                "outcome" .= case (KeyMap.lookup "termination" receipt, KeyMap.lookup "exitCode" receipt) of
                  (Just (String "ProcessExited"), Just (Number code)) -> Text.pack (show (round code :: Int))
                  (Just (String "ProcessTimedOut"), _) -> "deadline expired"
                  (Just (String "ProcessCancelled"), _) -> "cancelled"
                  _ -> "unknown",
                "stdout" .= Text.Encoding.decodeUtf8Lenient (boundedContentBytes output.stdout.bytes),
                "stderr" .= Text.Encoding.decodeUtf8Lenient (boundedContentBytes output.stderr.bytes),
                "stdoutTruncated" .= (output.stdout.truncation == OutputTruncated),
                "stderrTruncated" .= (output.stderr.truncation == OutputTruncated)
              ]
          )
      (Just (String "ProcessUnresolved"), _) -> Left "the machine cannot establish how the command ended"
      _ -> Left "the command has not settled"
    _ -> Left "the machine's process view is malformed"
  other -> Left ("the machine answered with an unexpected receipt: " <> outcomeKind other)

-- | A model-supplied relative path: a workspace path naming no @.git@.
pathIn :: Value -> Either Text Text
pathIn input = do
  raw <- first Text.pack (parseEither (Aeson.withObject "path" (.: "path")) input)
  if
    | not (validWorkspacePath raw) -> Left "the path must be a relative workspace path"
    | ".git" `elem` Text.splitOn "/" raw -> Left "the path may not name .git"
    | otherwise -> Right raw

-- | The directories before a pattern's first wildcard: what the machine
-- lists, which the central filter then narrows.
literalPrefix :: Text -> Text
literalPrefix pattern' = Text.intercalate "/" (takeWhile (not . Text.any (`elem` ("*?[" :: String))) (initOrEmpty (Text.splitOn "/" pattern')))
  where
    initOrEmpty parts = if null parts then [] else take (length parts - 1) parts

-- | @*@ within one segment, @**@ across segments, @?@ one character.
globMatches :: Text -> Text -> Bool
globMatches pattern' path = segments (Text.splitOn "/" pattern') (Text.splitOn "/" path)
  where
    segments ("**" : rest) names = segments rest names || maybe False (segments ("**" : rest) . snd) (uncons' names)
    segments (p : rest) (n : names) = segment (Text.unpack p) (Text.unpack n) && segments rest names
    segments [] [] = True
    segments _ _ = False
    segment ('*' : ps) cs = segment ps cs || (not (null cs) && segment ('*' : ps) (drop 1 cs))
    segment ('?' : ps) (_ : cs) = segment ps cs
    segment (p : ps) (c : cs) = p == c && segment ps cs
    segment [] [] = True
    segment _ _ = False
    uncons' = \case
      [] -> Nothing
      x : xs -> Just (x, xs)

-- Records and names ------------------------------------------------------------------

-- | Append an effect this site performed. It names the machine, never file
-- content; one that cannot be appended is not retried.
note :: MachineRun -> Text -> Value -> IO ()
note machineRun kind payload = do
  at <- getCurrentTime
  case (mkRecordKind kind, mkTierLabel machineRun.tier) of
    (Right kind', Right tier) -> case mkRecordEntry kind' payload of
      Right entry -> void (machineRun.record.append RecordEvent {at, run = machineRun.runId, principal = declarationCoordinateText machineRun.principal, tier, agent = Just machineRun.agent, entry})
      Left _ -> pure ()
    _ -> pure ()

-- | The wire tag of an outcome, which names no content.
outcomeKind :: MachineOutcome -> Text
outcomeKind outcome = case outcomeValue outcome of
  Object fields | Just (String kind) <- KeyMap.lookup "kind" fields -> kind
  _ -> "unknown"

-- | The wire tag of a refusal.
refusalKind :: MachineRefusal -> Text
refusalKind refusal = case Aeson.toJSON refusal of
  Object fields | Just (String kind) <- KeyMap.lookup "kind" fields -> kind
  _ -> "unknown"

-- Stores --------------------------------------------------------------------------------

transact :: AppEnv -> Transaction (Either e a) -> IO (Either Text (Either e a))
transact env transaction = first (const "store unavailable") <$> runAppIO env (runTransaction transaction)

-- | A read that cannot be made reads as nothing yet; the wait goes on.
transactCommand :: AppEnv -> Transaction (Either CommandStoreError (Maybe a)) -> IO (Maybe a)
transactCommand env transaction = either (const Nothing) (either (const Nothing) id) <$> transact env transaction

must :: (Show e) => Either e a -> a
must = either (error . show) id
