module Shikigami.Agent.Command.AgentRun
  ( runAgentRun,
  )
where

import Baikai.Options qualified as Options
import Control.Concurrent (threadDelay)
import Control.Exception (finally)
import Control.Monad (unless, void, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LazyByteString
import Data.Either (rights)
import Data.Foldable (for_)
import Data.Functor ((<&>))
import Data.List (isInfixOf, isSuffixOf)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Text.IO qualified as TIO
import Data.Time (UTCTime, addUTCTime, getCurrentTime)
import Data.UUID qualified as UUID
import Hasql.Pool qualified
import Keiro.Workflow (StepName (..), WorkflowId, WorkflowOutcome (..), loadStepIndex, unWorkflowId)
import Keiro.Workflow.Child (runChildWorkflow)
import Kioku.Id (idText)
import Kiroku.Store.Connection (KirokuStore (..), withStore)
import Kiroku.Store.Effect (runStoreIO)
import Shikigami.Activity (ActivityEnvelope)
import Shikigami.Agent.Approval qualified as Approval
import Shikigami.Agent.Approval.LocalInbox (PendingApproval (..), localInboxDirectory, localInboxNotifier)
import Shikigami.Agent.Approval.Workflow (approvalWorkflow, approvalWorkflowName)
import Shikigami.Agent.Approval.Workflow qualified as ApprovalWorkflow
import Shikigami.Agent.CliSession (RunProvider (..), openRunProvider)
import Shikigami.Agent.Command.Approvals (askSummary)
import Shikigami.Agent.Command.Parking (ParkBehavior (..), WaitOutcome (..), Waiting (..), awaitAnswer, earliestOf, parkProblem, resumeCommand, runAsks)
import Shikigami.Agent.Command.PlaybookAdmission (PlaybookAdmission (..), PlaybookRun (..), admitPlaybookRun)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (CoordinatingSkill, Playbook, Skill), IdentityDecl (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Loader (AgentLoadEntry (..), AgentLoadReport (..), loadAgentFile)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Payload (readPayloadArgument)
import Shikigami.Agent.Preflight (PreflightHost (..), localRunChecks, passed, renderCheck, renderProposal)
import Shikigami.Agent.Principal (AgentIdentity, compatibilityIdentity)
import Shikigami.Agent.Run (AgentRunResult (..), recordActivityAsMemory, renderMemoryRecord)
import Shikigami.Agent.Run.Key (newCliRunKey, runKeyFromUUID)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (AgentWorkflowRoute), TriggerKind (TriggeredByOperator), runJobWorkflowId)
import Shikigami.Agent.Trust (LightSites (..), WorkspaceArgument (..), compatibilityPrincipal, lightComposition, parseWorkspaceArgument, terminalInteraction, withGrantHint, workspaceArgumentText, workspaceSelector)
import Shikigami.Agent.Workflow qualified as AgentWorkflow
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName, ingestJobStepName)
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (AppConfig)
import Shikigami.App.Config qualified as Config
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Attestation.Resolve qualified as Profile
import Shikigami.Authority (denyAll, mkOutputKind)
import Shikigami.Authority.Adapter (AuthorityAdapter)
import Shikigami.Authority.Configured (buildConfiguredAuthority)
import Shikigami.Behavior.Provider (newBehaviorEnvFor)
import Shikigami.Behavior.Run (withProgramTasks)
import Shikigami.CodingAgent.Types (renderOutcome)
import Shikigami.CodingAgent.Workflow (codingAgentStepWorkflow, codingAgentStepWorkflowName)
import Shikigami.DeclaredTool.Workflow (declaredToolStepWorkflow, declaredToolStepWorkflowName, renderToolStepOutcome)
import Shikigami.Directory (DirectoryHandle, DirectoryRuntime (..), DirectorySources, disabledDirectoryHandle)
import Shikigami.Directory qualified as Directory
import Shikigami.Execution.Admission (enrollRootRun)
import Shikigami.Execution.Driver (ExecutionStart (..))
import Shikigami.Execution.Foreground (driveExecutionForeground)
import Shikigami.Execution.Quantity (parseResourceAmount)
import Shikigami.Execution.Resources (Dimension (..), Envelope (..), Limit (..))
import Shikigami.Execution.SelectionRuntime (assignmentIdFor)
import Shikigami.Execution.Transcript (executionIdFor)
import Shikigami.Flow.Builtin (builtinPack)
import Shikigami.Flow.Pack qualified as FlowPack
import Shikigami.Flow.Routing qualified as Routing
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Output (OutputReceipt (..))
import Shikigami.Output.Registration (AdapterContext (..), OutputRegistration, buildOutputRegistry)
import Shikigami.Record (ActionRecord (..), KindFilter (..), RecordEvent (..), RecordQuery (..), mkRecordEntry, mkRecordKind, mkRecordLimit, mkTierLabel, observedRecord, postgresRecord, readRecord, recordEntry, recordErrorText)
import Shikigami.Repository (repositoryIdText)
import Shikigami.Runtime (registerRuntimeCatalog, runtimeConnectionSettings)
import Shikigami.Sink (GrantSource (DbGrants))
import Shikigami.Sink.Http (HttpLimits (..))
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.Trust.LocalOperator.Approvals (Budget (..), defaultApprovalsPath, loadLocalApprovals, renderApprovalsError)
import Shikigami.Trust.LocalOperator.Grant (Interaction (..), defaultStateDirectory, openGrantStore)
import Shikigami.Trust.LocalOperator.Host (recordGrantIn)
import Shikigami.Trust.Runtime (RunSubject (..), TierComposition (..), TierRuntime (..), renderTierRefusal)
import Shikigami.Trust.Tier (TrustTier (LocalOperator), trustTierText)
import Shikigami.Workflow.Identity (checkWorkflowId)
import Shikigami.Workflow.StepChild (StepChild (..), StepChildKind (..), stepChildOf)
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Site (WorkspaceSite (..), WorkspaceSiteRegistration, isCentralSite, workspaceSiteText)
import System.Directory (makeAbsolute)
import System.Exit (ExitCode (..), exitFailure, exitWith)
import System.IO (hFlush, hPutStrLn, stderr, stdout)

-- | @agent-run --agent <name|path> [--from-activity <file>]@: open the kioku store and
-- either run the durable agent workflow (open session → recall → run behavior →
-- record learning → complete) and print the across-run report, or — with
-- @--from-activity@ — map an @activity.v1@ envelope into a memory under the agent
-- scope. The connection string comes from @database.connection_string@, which the
-- development shell still supplies as @PG_CONNECTION_STRING@.
runAgentRun :: [FlowPack.FlowPack] -> String -> Maybe FilePath -> Maybe String -> WorkspaceSite -> Maybe String -> Bool -> Maybe Text -> Maybe Text -> ParkBehavior -> Bool -> AppConfig -> IO ()
runAgentRun packs agentArg mActivity workspace site payloadArgument noConfirm resume requestedId park json config = do
  when (isJust resume && isJust requestedId) $
    dieAgentRun "--run-id and --resume are mutually exclusive"
  when (isJust mActivity && (isJust requestedId || json)) $
    dieAgentRun "--run-id and --json require a workflow run"
  when (json && not noConfirm) $
    dieAgentRun "--json requires --no-confirm"
  for_ (parkProblem park config.trustTier (isJust mActivity)) dieAgentRun
  logger <- Log.newStderrLogger Log.Info
  flows <- FlowPack.composeFlowRegistryOrExit logger "shikigami agent run" (builtinPack : packs)
  let path = resolvePath agentArg
  declE <- loadAgentFile path
  case declE of
    Left err -> do
      hPutStrLn stderr ("agent-run: load error in " <> path <> ": " <> show err)
      exitFailure
    Right decl -> do
      connStr <- Config.revealSecretText <$> requireDatabaseUrl "shikigami agent run" config
      verifyShikigamiMigrations connStr
      tr <- noopTracer
      let settings = runtimeConnectionSettings logger Nothing connStr
      withStore settings $ \store -> do
        registerRuntimeCatalog store
        let appEnv = AppEnv {connectionSettings = settings, tracer = tr, metrics = Nothing, store = Just store}
        case mActivity of
          Just actPath -> do
            decoded <- Aeson.eitherDecodeFileStrict' actPath
            case decoded :: Either String ActivityEnvelope of
              Left e -> do
                hPutStrLn stderr ("agent-run: cannot decode activity " <> actPath <> ": " <> e)
                exitFailure
              Right env -> do
                recE <- recordActivityAsMemory appEnv decl env
                case recE of
                  Left e -> hPutStrLn stderr ("agent-run: " <> Text.unpack e) >> exitFailure
                  Right m -> putStrLn ("recorded activity memory " <> Text.unpack (idText m))
          Nothing -> do
            supplied <- readPayloadArgument payloadArgument
            triggerPayload <- case supplied of
              Nothing -> pure Aeson.Null
              Just raw -> maybe (dieAgentRun "payload input is not valid JSON") pure (Aeson.decodeStrict (TE.encodeUtf8 (Text.pack raw)))
            -- Refused before a session opens: a manifest naming a flow this
            -- executable was not composed with can never run here.
            case FlowPack.flowDeclarationErrors flows decl of
              [] -> pure ()
              problems -> dieAgentRun (Text.intercalate "; " problems)
            -- A local run checks this machine before its first step: a missing
            -- helper or a refusing Baikai ceiling would otherwise fail a step
            -- after the run's probes and approvals (FRIC-100, FRIC-101).
            when (config.trustTier == LocalOperator) do
              failures <- filter (not . passed) <$> localRunChecks decl
              unless (null failures) do
                mapM_ (TIO.hPutStrLn stderr . renderCheck) failures
                dieAgentRun "this machine is not ready for the run; shikigami local doctor --agent <declaration> checks it again"
            interaction <-
              withGrantHint
                ("  (to choose where it works, answer N and run: shikigami local grants add " <> Text.pack agentArg <> maybe "" ((" --in " <>) . Text.pack) workspace <> (if isCentralSite site then "" else " --site " <> workspaceSiteText site) <> " --placement in-place|separate-worktree)")
                <$> terminalInteraction noConfirm
            runDurableAgent path flows (concatMap (.outputs) packs) (concatMap (.authorities) packs) (concatMap (.workspaceSites) packs) (FlowPack.packDirectorySources packs config.packSettings) logger store appEnv (parseWorkspaceArgument <$> workspace) site triggerPayload interaction config decl resume requestedId park json

-- | The declared principal, admitted by a snapshot of the configured
-- directory, and that snapshot. A one-shot command never runs the
-- directory's refresh loop. A principal the directory refuses, or a
-- directory that cannot start, stops the run before anything happens.
admitDeclaredIdentity :: DirectorySources -> AppConfig -> AgentDecl -> IO (AgentIdentity, DirectoryHandle)
admitDeclaredIdentity sources config decl = do
  runtime <-
    Directory.startDirectoryWith sources Log.silentLogger (pure ()) config.directorySettings
      >>= either (\problem -> dieAgentRun ("directory admission failed: " <> problem)) pure
  admitted <-
    Directory.identityAdmission runtime.handle ((\IdentityDecl {principal} -> principal) <$> decl.identity) decl.name
      >>= either dieAgentRun pure
  pure (admitted, runtime.handle)

runDurableAgent :: FilePath -> FlowPack.FlowRegistry -> [OutputRegistration] -> [AuthorityAdapter] -> [WorkspaceSiteRegistration] -> DirectorySources -> Log.Logger -> KirokuStore -> AppEnv -> Maybe WorkspaceArgument -> WorkspaceSite -> Aeson.Value -> Interaction -> AppConfig -> AgentDecl -> Maybe Text -> Maybe Text -> ParkBehavior -> Bool -> IO ()
runDurableAgent declarationPath flows outputRegistrations authorities sites directorySources logger store@KirokuStore {pool} appEnv workspace site triggerPayload interaction config decl resume requestedId park json = do
  occurredAt <- getCurrentTime
  freshKey <- case requestedId of
    Nothing -> newCliRunKey decl.name
    Just raw -> case UUID.fromText raw of
      Just uuid | UUID.toText uuid == raw -> pure (runKeyFromUUID uuid)
      _ -> dieAgentRun "--run-id requires a canonical UUID"
  -- With --resume, the run is the journaled job of an earlier invocation: the
  -- same workflow id replays its journal, so completed steps are read back and
  -- an interrupted coding-agent attempt is reattached, never relaunched.
  -- The run journals the repository it was given, as an absolute path or a
  -- Mori identity, so a resume (or a worker) finds the same one.
  given <- traverse absoluteWorkspace workspace
  journaled <- case (resume, requestedId) of
    (Just workflowId, _) ->
      Just <$> (journaledJob store decl workflowId >>= maybe (dieAgentRun ("no agent run " <> workflowId <> " has been journaled")) pure)
    (_, Just workflowId) -> do
      found <- journaledJob store decl workflowId
      for_ found \job ->
        when (job.triggerPayload /= triggerPayload || job.repository /= (workspaceArgumentText <$> given)) $
          dieAgentRun ("run " <> workflowId <> " was started with a different payload or workspace")
      pure found
    _ -> pure Nothing
  let named = maybe (parseWorkspaceArgument . Text.unpack <$> (journaled >>= (.repository))) Just given
  -- Outside the local tier a run acts as its declared principal, admitted by
  -- the directory as enqueue-run admits it, and its workflow reads the
  -- principal's lifecycle from that directory (plan 135, M6). The local
  -- operator's runs keep the name-keyed identity their file grants name.
  (identity, directory) <-
    if config.trustTier == LocalOperator
      then pure (compatibilityIdentity decl.name, disabledDirectoryHandle)
      else admitDeclaredIdentity directorySources config decl
  let fresh =
        RunJob
          { agentName = ((.name) decl),
            identity,
            triggerKind = TriggeredByOperator,
            occurredAt,
            triggerPayload,
            idempotencyKey = freshKey,
            parentSessionId = Nothing,
            parentRunWorkflowId = Nothing,
            delegationDepth = Nothing,
            lineage = [],
            executionRequest = Nothing,
            executionPermissions = Nothing,
            executionRootId = Nothing,
            delegationBudgetId = Nothing,
            objective = Nothing,
            routeKind = AgentWorkflowRoute,
            repository = workspaceArgumentText <$> given
          }
      unrooted = maybe fresh id journaled
      refuseRun failure = refuseProvider (renderTierRefusal failure)
      refuseProvider :: Text -> IO a
      refuseProvider detail = do
        when json (renderMachineResult (runJobWorkflowId unrooted) "refused" (Aeson.object ["reason" .= detail]))
        dieAgentRun detail
      record = observedRecord logger Nothing (postgresRecord pool)
      subject =
        RunSubject
          { agent = decl,
            principal = compatibilityPrincipal decl.name,
            run = Just (runJobWorkflowId unrooted),
            repository = workspaceSelector <$> named,
            site
          }
  -- A vendor CLI as the model opens its session bridge before any
  -- reservation, and only under the local operator (plan 144).
  stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
  let noteRun kind payload = do
        at <- getCurrentTime
        case (mkRecordKind kind, mkTierLabel (trustTierText config.trustTier)) of
          (Right kind', Right tier) -> case mkRecordEntry kind' payload of
            Right entry -> void (record.append RecordEvent {at, run = Just (runJobWorkflowId unrooted), principal = declarationCoordinateText subject.principal, tier, agent = Just decl.name, entry})
            Left _ -> pure ()
          _ -> pure ()
  -- A local playbook run checks every repository it can name, and asks for
  -- all missing grants once, before it opens a worktree or a session.
  let localTier = config.trustTier == LocalOperator
  playbookAdmission <- case decl.behavior of
    Playbook {} | localTier -> do
      let runId = runJobWorkflowId unrooted
      journal <- runAppIO appEnv (loadStepIndex agentRunWorkflowName runId 0) >>= either (\problem -> refuseProvider ("cannot read the run's journal: " <> Text.pack (show problem))) pure
      approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
      approvals <- loadLocalApprovals processCheckoutResolver approvalsPath >>= either (refuseProvider . renderApprovalsError) pure
      grants <- openGrantStore stateDirectory >>= either (refuseProvider . Text.pack . show) pure
      let host = PreflightHost {approvals, store = grants, stateDirectory, declaration = declarationPath}
      admitPlaybookRun host interaction (recordGrantIn record subject.principal (Just runId) decl.name) decl PlaybookRun {runId, payload = unrooted.triggerPayload, repository = workspaceSelector <$> named, journal}
        >>= either (refuseProvider . Text.intercalate "\n") pure
    _ -> pure NothingToCheck
  -- A grant revoked after the check fails at its use instead of asking again.
  (tierInteraction, hooks) <- case playbookAdmission of
    NothingToCheck -> pure (interaction, AgentWorkflow.defaultAgentRunHooks)
    ReadyToRun proposal loadChecked -> do
      for_ proposal \disposition -> TIO.hPutStrLn (if json then stderr else stdout) (renderProposal disposition)
      pure (Unattended, AgentWorkflow.defaultAgentRunHooks {AgentWorkflow.loadPlaybook = loadChecked})
  runProvider <- openRunProvider logger config.trustTier noteRun config.behaviorProvider >>= either (\detail -> refuseProvider detail) pure
  -- Outside the local tier a run's outputs are enqueued through the adapters
  -- the composed packs register, for a worker's publisher (plan 135, M3).
  let httpLimits =
        HttpLimits
          { requestBytes = (.httpRequestMaxBytes) config,
            responseBytes = (.httpResponseMaxBytes) config
          }
  organization <-
    buildOutputRegistry AdapterContext {logger, settings = config.packSettings, httpLimits} [] outputRegistrations config.defaultOutputKind
      >>= either (\problem -> dieAgentRun ("invalid outputs: " <> problem)) pure
  -- Resolve the run's ports before any model call: a refused grant, an
  -- unavailable repository or an undeliverable output stops here.
  -- A non-local run's actions are decided by the configured authority, built
  -- once from the composed packs' adapters, as the worker builds it.
  organizationAuthority <-
    if config.trustTier == LocalOperator
      then pure denyAll
      else buildConfiguredAuthority authorities logger config >>= either (\problem -> dieAgentRun ("refusing to run: " <> problem)) pure
  tierRuntime <- (lightComposition config LightSites {registrations = sites, appEnv = Just appEnv} organization organizationAuthority tierInteraction record).resolve subject >>= either refuseRun pure
  -- A run that may mutate the repository spends under a resource root sized by
  -- its grant's budget (K5).
  job <- case (journaled, tierRuntime.workspace, tierRuntime.grant) of
    (Just resumed, _, _) -> pure resumed
    (Nothing, Just _, Just grant) -> do
      now <- getCurrentTime
      enrolled <- runAppIO appEnv (enrollRootRun (grantEnvelope now (boundsTokens config) grant.budget) unrooted)
      case enrolled of
        Right (Right rooted) -> pure rooted
        Right (Left problem) -> dieAgentRun ("the run's resource root was refused: " <> Text.pack (show problem))
        Left problem -> dieAgentRun ("the run's resource root is unavailable: " <> Text.pack (show problem))
    _ -> pure unrooted
  -- Under the local operator, an output that needs approval asks through the
  -- local inbox (EP-8 M2).
  let approvalPolicy
        | localTier = Approval.ApprovalPolicySnapshot {requireFor = Set.fromList (rights (mkOutputKind <$> config.approvalRequiredOutputs)), channel = Approval.localInboxChannel, deadline = config.localOperatorApprovalDeadline}
        | otherwise = Approval.autoApprovePolicy ((.approvalDeadline) config)
      approvalEnv
        | localTier = ApprovalWorkflow.ApprovalWorkflowEnv {notifier = localInboxNotifier (localInboxDirectory stateDirectory)}
        | otherwise = ApprovalWorkflow.defaultApprovalWorkflowEnv
  behEnv <- withProgramTasks (FlowPack.lookupTask flows) <$> newBehaviorEnvFor logger ((.behaviorProvider) config) Nothing
  let capabilities = tierRuntime.capabilities
      deps =
        AgentWorkflow.AgentRunDeps
          { AgentWorkflow.appEnv = appEnv,
            AgentWorkflow.behaviorEnv = behEnv,
            AgentWorkflow.decisions = FlowPack.decisionServices flows (either (error . show) id config.decisionModelCatalog),
            AgentWorkflow.flows = flows,
            AgentWorkflow.actionAuthority = tierRuntime.authority,
            AgentWorkflow.capabilities = capabilities,
            AgentWorkflow.coordination = Nothing,
            AgentWorkflow.objectives = Nothing,
            AgentWorkflow.packMetrics = const FlowPack.noPackMetrics,
            AgentWorkflow.workspaceCatalog = [],
            AgentWorkflow.workspace = tierRuntime.workspace,
            AgentWorkflow.repositoryEvidence = Nothing,
            AgentWorkflow.agents = [decl],
            AgentWorkflow.hooks = hooks,
            AgentWorkflow.codingAgents = tierRuntime.codingAgents,
            AgentWorkflow.outputs = tierRuntime.outputs,
            AgentWorkflow.declaredTools = tierRuntime.declaredTools,
            AgentWorkflow.approvalPolicy = approvalPolicy,
            AgentWorkflow.approvalWorkflow = approvalEnv,
            AgentWorkflow.runTimeout = (.runTimeout) config,
            AgentWorkflow.harness = (.harness) config,
            AgentWorkflow.delegationBudget = (.delegationBudget) config,
            AgentWorkflow.grants = DbGrants pool,
            AgentWorkflow.directory = directory,
            AgentWorkflow.routing =
              Routing.routingRuntime
                (AgentLoadReport [AgentLoaded {path = "<agent-run>", declaration = decl}])
                directory,
            AgentWorkflow.packSettings = config.packSettings,
            AgentWorkflow.deliveryPool = Just pool,
            AgentWorkflow.logger = logger,
            AgentWorkflow.resolveRunProfile = \profileId version -> do
              now <- getCurrentTime
              Profile.resolveProfile (Profile.postgresProfileStore pool) now profileId version
          }
  ensureRunQueue pool >>= either (dieAgentRun . Text.pack . show) pure
  let runParent = AgentWorkflow.runAgentRunWorkflow deps job
      workflowId = unWorkflowId (runJobWorkflowId job)
      machine = renderMachineResult (runJobWorkflowId job)
      eligible = case decl of AgentDecl {behavior = Skill {}, delegates = [], routing = Nothing} -> True; AgentDecl {behavior = CoordinatingSkill {}, routing = Nothing} -> True; _ -> False
      execution = executionIdFor (assignmentIdFor (unWorkflowId (runJobWorkflowId job)))
      finish = \case
        Left err -> dieAgentRun ("workflow store failure: " <> Text.pack (show err))
        Right (Completed (Left failure)) -> dieAgentRun (AgentWorkflow.agentRunFailureDetail failure)
        Right (Completed (Right result))
          | json -> machine "completed" result.behaviorOutput
          | otherwise -> do
              renderRunResult decl result
              reportLocalRun pool tierRuntime job
              runProvider.summary >>= mapM_ TIO.putStrLn
              reportOutputs appEnv job
        Right Suspended -> do
          Log.logInfo logger "execution.durable.accepted" ["workflowId" .= unWorkflowId (runJobWorkflowId job)]
          if json then machine "pending" Aeson.Null else putStrLn "Agent run accepted; a durable wake is pending."
        Right Cancelled -> dieAgentRun "workflow was cancelled"
        Right Failed -> dieAgentRun "workflow journal carries a terminal failure"
        Right ContinuedAsNew -> dieAgentRun "parent advance requires a worker resume"
  -- Drive the pending children for as long as one of them finishes. Each
  -- round needs a finished child, so the loop ends when the run completes or
  -- every pending child waits on the operator. It has no round budget: a
  -- playbook's probes and coding agents each take a round, and a fixed budget
  -- left the run before its approval ask reached the inbox (FRIC-105).
  let runId = runJobWorkflowId job
      inbox = localInboxDirectory stateDirectory
      driveChildren =
        foregroundChildren appEnv deps job >>= \case
          Left problem -> pure (Left problem)
          Right driven -> do
            unless json $
              mapM_ (\(_, outcome) -> either (const (pure ())) (mapM_ TIO.putStrLn) outcome) driven
            pure (traverse snd driven)
      openAsks = pendingChildren appEnv job >>= either (pure . Left) (runAsks store inbox runId)
      drivePending :: IO ()
      drivePending =
        driveChildren >>= \case
          Left problem -> dieAgentRun problem
          Right outcomes
            -- Nothing to drive here: the parent waits on a timer or a
            -- worker, which a later --resume or a worker picks up.
            | null outcomes -> finish (Right Suspended)
            | any isJust outcomes -> advance
            -- Every pending child waits on the operator.
            | otherwise -> parked
      advance =
        runParent >>= \case
          Right Suspended -> drivePending
          next -> finish next
      parked = case park of
        ExitWhenParked
          | json -> machine "pending" Aeson.Null
          | otherwise -> do
              announce
              TIO.putStrLn ("then: shikigami agent run --agent <the same declaration> --resume " <> unWorkflowId runId)
        WaitWhenParked -> do
          unless json do
            announce
            TIO.putStrLn "waiting; answer from another terminal"
            hFlush stdout
          awaitAnswer
            Waiting
              { now = getCurrentTime,
                pause = \seconds -> threadDelay (seconds * 1000000),
                earliestAsk = fmap earliestOf <$> openAsks,
                -- A child another process finished is progress too.
                drive = fmap (\outcomes -> null outcomes || any isJust outcomes) <$> driveChildren
              }
            >>= \case
              Progressed -> advance
              AskExpired review -> do
                when json (machine "pending" (Aeson.object ["expiredApproval" .= review]))
                hPutStrLn stderr ("agent-run: approval " <> Text.unpack review <> " expired unanswered; the run stays parked")
                exitWith (ExitFailure 3)
              WaitFailed problem -> do
                when json (machine "pending" (Aeson.object ["reason" .= problem]))
                dieAgentRun ("stopped waiting: " <> problem <> "; the run stays parked. Continue it with: " <> resumeCommand (unWorkflowId runId))
      announce = do
        TIO.putStrLn ("Run " <> unWorkflowId runId <> " waits for approval:")
        openAsks >>= \case
          Left problem -> TIO.hPutStrLn stderr ("agent-run: " <> problem)
          Right asks -> mapM_ (\ask -> TIO.putStrLn ("  shikigami local approvals resolve " <> ask.reviewId <> "    # " <> askSummary ask)) asks
  (`finally` tierRuntime.release) . (`finally` runProvider.release) $ do
    initial <- runParent
    case initial of
      -- The parent awaits a child (a coding-agent step or an approval): this
      -- command drives each pending child in the foreground and resumes the
      -- parent while that makes progress. An approval waits for the operator.
      Right Suspended | not eligible -> drivePending
      Right Suspended | eligible -> do
        -- The parent has released its workflow lease. Only its accepted child
        -- can perform local work, through the same fenced executor as a worker.
        result <- driveExecutionForeground (AgentWorkflow.executionRuntime deps) (ExecutionStart execution) 10000
        case result of
          Right (Just _) ->
            runParent >>= \case
              -- After the behavior, an output may still wait on an approval.
              Right Suspended -> drivePending
              next -> finish next
          Right Nothing -> finish initial
          Left err -> dieAgentRun ("accepted execution requires recovery: " <> Text.pack (show err))
      _ -> finish initial

-- | The children this run's journal spawned and holds no result for.
pendingChildren :: AppEnv -> RunJob -> IO (Either Text [Text])
pendingChildren appEnv job =
  runAppIO appEnv (loadStepIndex agentRunWorkflowName (runJobWorkflowId job) 0) <&> \case
    Left problem -> Left ("cannot read the run's journal: " <> Text.pack (show problem))
    Right journal ->
      Right
        [ child
        | key <- Map.keys journal,
          Just child <- [Text.stripPrefix "child:" key],
          not (":result" `Text.isSuffixOf` child),
          not (Map.member ("child:" <> child <> ":result") journal)
        ]

-- | Drive each pending child of the run once: its outcome to print, or
-- 'Nothing' for one that still waits.
foregroundChildren ::
  AppEnv ->
  AgentWorkflow.AgentRunDeps ->
  RunJob ->
  IO (Either Text [(Text, Either Text (Maybe Text))])
foregroundChildren appEnv deps job =
  pendingChildren appEnv job >>= traverse (traverse driveChild)
  where
    options = shikigamiWorkflowRunOptions appEnv
    -- Keiro parks a child whose stored id it refuses, so nothing can drive it.
    driveChild child = either (\problem -> pure (child, Left ("the step cannot be resumed: " <> problem))) (driveStep child) (checkWorkflowId child)
    driveStep child workflowId = case (.kind) <$> stepChildOf child of
      Just DeclaredToolChild ->
        runAppIO appEnv (runChildWorkflow options declaredToolStepWorkflowName workflowId (declaredToolStepWorkflow deps.declaredTools Nothing)) <&> \case
          Right (Completed outcome) -> (child, Right (Just ("declared-tool: " <> renderToolStepOutcome outcome)))
          Right Suspended -> (child, Right Nothing)
          Right other -> (child, Left ("the declared-tool step did not finish: " <> Text.pack (show (void other))))
          Left problem -> (child, Left (Text.pack (show problem)))
      Just CodingAgentChild ->
        runAppIO appEnv (runChildWorkflow options codingAgentStepWorkflowName workflowId (codingAgentStepWorkflow deps.codingAgents Nothing)) <&> \case
          Right (Completed outcome) -> (child, Right (Just ("coding-agent: " <> renderOutcome outcome)))
          Right Suspended -> (child, Right Nothing)
          Right other -> (child, Left ("the coding-agent step did not finish: " <> Text.pack (show (void other))))
          Left problem -> (child, Left (Text.pack (show problem)))
      Nothing ->
        runAppIO appEnv (runChildWorkflow options approvalWorkflowName workflowId (approvalWorkflow deps.approvalWorkflow Nothing)) <&> \case
          Right (Completed _) -> (child, Right (Just ("approval " <> child <> " resolved")))
          Right Suspended -> (child, Right Nothing)
          Right other -> (child, Left ("the approval did not finish: " <> Text.pack (show (void other))))
          Left problem -> (child, Left (Text.pack (show problem)))

absoluteWorkspace :: WorkspaceArgument -> IO WorkspaceArgument
absoluteWorkspace = \case
  WorkspacePath path -> WorkspacePath <$> makeAbsolute path
  named -> pure named

-- | The job journaled by an earlier invocation of this one-off run. One-off
-- runs never continue as new, so the job is in generation 0.
journaledJob :: KirokuStore -> AgentDecl -> Text -> IO (Maybe RunJob)
journaledJob store decl workflowId = do
  run <- either (\problem -> dieAgentRun (workflowId <> " is not a run id: " <> problem)) pure (checkWorkflowId workflowId)
  steps <- runStoreIO store (loadStepIndex agentRunWorkflowName run 0)
  case steps of
    Left problem -> dieAgentRun ("cannot read run " <> workflowId <> ": " <> Text.pack (show problem))
    Right journal -> case Map.lookup ingestJob journal of
      Nothing -> pure Nothing
      Just value -> case Aeson.fromJSON value of
        Aeson.Error problem -> dieAgentRun ("run " <> workflowId <> " has an unreadable job: " <> Text.pack problem)
        Aeson.Success job
          | job.agentName /= decl.name -> dieAgentRun ("run " <> workflowId <> " belongs to agent " <> agentNameText job.agentName <> ", not " <> agentNameText decl.name)
          | unWorkflowId (runJobWorkflowId job) /= workflowId -> dieAgentRun ("run " <> workflowId <> " journals another run's job")
          | otherwise -> pure (Just job)
  where
    StepName ingestJob = ingestJobStepName

-- | The resource envelope of a local run: the grant's attempts, one active
-- unit of work, no descendants, cost unbounded (no provider reports it), and
-- a cutoff the grant's minutes from now. Tokens are bounded only when
-- @behavior.options.max_tokens@ is configured, because a finite token bound
-- reserves each attempt's output plus its whole context window; otherwise the
-- attempts and the cutoff bound the run and usage is recorded as unknown.
grantEnvelope :: UTCTime -> Bool -> Budget -> Envelope
grantEnvelope now finiteTokens Budget {modelAttempts, toolAttempts, tokens, minutes} =
  Envelope
    { limits =
        Map.fromList
          [ (ActiveWork, amount 1),
            (LifetimeDescendants, amount 0),
            (ModelAttempts, amount (fromIntegral modelAttempts)),
            (ToolAttempts, amount (fromIntegral toolAttempts)),
            (Tokens, if finiteTokens then amount (fromIntegral tokens) else ExplicitlyUnbounded),
            (CostMicroUsd, ExplicitlyUnbounded)
          ],
      cutoff = addUTCTime (fromIntegral (minutes * 60)) now
    }
  where
    amount n = either (error . Text.unpack) Limited (parseResourceAmount n)

-- | Whether the configured model call names an output-token ceiling.
boundsTokens :: AppConfig -> Bool
boundsTokens config = case config.behaviorProvider of
  Config.UseHttp _ options _ -> isJust (Options.maxTokens options)
  _ -> False

-- | Under the local operator, name the repository, the run and its record.
-- | Where the run's outputs went: each delivery receipt journaled by
-- @deliver-outputs@, or that the result stayed in the journal (EP-8 M2).
reportOutputs :: AppEnv -> RunJob -> IO ()
reportOutputs appEnv job = do
  steps <- runAppIO appEnv (loadStepIndex agentRunWorkflowName (runJobWorkflowId job) 0)
  let journal = either (const Map.empty) id steps
  case Map.lookup "deliver-outputs" journal of
    Nothing -> TIO.putStrLn "report  none (the result is in the journal)"
    Just value -> case Aeson.fromJSON value of
      Aeson.Success (receipts :: [Either Text OutputReceipt]) ->
        mapM_ (either (\problem -> TIO.putStrLn ("report  failed: " <> problem)) (\receipt -> TIO.putStrLn ("report  " <> receipt.location))) receipts
      Aeson.Error _ -> TIO.putStrLn "report  unreadable delivery receipt"

reportLocalRun :: Hasql.Pool.Pool -> TierRuntime -> RunJob -> IO ()
reportLocalRun pool tierRuntime job = case tierRuntime.grant of
  Nothing -> pure ()
  Just grant -> do
    let runId = runJobWorkflowId job
    -- A pack's site works in its own checkout, not the central one.
    TIO.putStrLn $ case grant.site of
      CentralSite -> "local-operator: repository " <> repositoryIdText grant.repository <> " (" <> Text.pack grant.source <> ")"
      site -> "local-operator: repository " <> repositoryIdText grant.repository <> " at site " <> workspaceSiteText site
    events <- readRecord pool RecordQuery {run = Just runId, kinds = KindPrefix "authority.decided", limit = maxLimit}
    commits <- readRecord pool RecordQuery {run = Just runId, kinds = KindPrefix "commit.created", limit = maxLimit}
    opened <- readRecord pool RecordQuery {run = Just runId, kinds = KindPrefix "workspace.opened", limit = maxLimit}
    mapM_ (\event -> TIO.putStrLn ("local-operator: worktree " <> field "root" event <> " on " <> field "branch" event <> " from " <> Text.take 7 (field "base" event))) (either (const []) id opened)
    mapM_ (\event -> TIO.putStrLn ("local-operator: commit " <> Text.take 7 (field "commit" event) <> maybe (" on " <> field "branch" event) (" at site " <>) (optional "site" event))) (either (const []) id commits)
    case events of
      Left problem -> TIO.putStrLn ("local-operator: record unavailable: " <> recordErrorText problem)
      Right decided -> do
        let refused = length (filter refusal decided)
        TIO.putStrLn
          ( "local-operator: record "
              <> Text.pack (show (length decided - refused))
              <> " approved, "
              <> Text.pack (show refused)
              <> " refused — shikigami local ledger --run "
              <> unWorkflowId runId
          )
  where
    maxLimit = either (error . Text.unpack) id (mkRecordLimit 1000)
    refusal RecordEvent {entry} = case snd (recordEntry entry) of
      Aeson.Object fields -> KeyMap.lookup "decision" fields /= Just (Aeson.String "allowed")
      _ -> True
    field name RecordEvent {entry} = case snd (recordEntry entry) of
      Aeson.Object fields | Just (Aeson.String value) <- KeyMap.lookup name fields -> value
      _ -> "?"
    optional name RecordEvent {entry} = case snd (recordEntry entry) of
      Aeson.Object fields | Just (Aeson.String value) <- KeyMap.lookup name fields -> Just value
      _ -> Nothing

renderRunResult :: AgentDecl -> AgentRunResult -> IO ()
renderRunResult decl result = do
  putStrLn ("agent " <> show (agentNameText ((.name) decl)) <> " run " <> Text.unpack (idText ((.sessionId) result)))
  putStrLn ("recalled " <> show (length ((.recalledPrior) result)) <> " prior memories:")
  mapM_ (TIO.putStrLn . ("  - " <>) . renderMemoryRecord) ((.recalledPrior) result)
  maybe
    (pure ())
    (\memoryId -> putStrLn ("recorded learning " <> Text.unpack (idText memoryId)))
    ((.recordedMemId) result)
  -- The behavior's answer, so the operator can read what the agent did.
  case result.behaviorOutput of
    Aeson.Object fields | Just (Aeson.String reply) <- KeyMap.lookup "reply" fields -> TIO.putStrLn ("reply:\n" <> reply)
    Aeson.Null -> pure ()
    other -> TIO.putStrLn ("output: " <> TE.decodeUtf8Lenient (LazyByteString.toStrict (Aeson.encode other)))

renderMachineResult :: WorkflowId -> Text -> Aeson.Value -> IO ()
renderMachineResult workflowId status output =
  LazyByteString.putStr (Aeson.encode (Aeson.object ["workflowId" .= unWorkflowId workflowId, "status" .= status, "output" .= output]) <> "\n")

dieAgentRun :: Text -> IO a
dieAgentRun detail = do
  hPutStrLn stderr ("agent-run: " <> Text.unpack detail)
  exitFailure

-- | A bare agent name resolves to @agents/<name>.dhall@; anything that already looks
-- like a path (contains @/@ or ends in @.dhall@) is used as-is.
resolvePath :: String -> FilePath
resolvePath arg
  | ".dhall" `isSuffixOf` arg = arg
  | "/" `isInfixOf` arg = arg
  | otherwise = "agents/" <> arg <> ".dhall"
