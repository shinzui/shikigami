{-# LANGUAGE DataKinds #-}
-- Constructs AgentRunDeps; see FRIC-60 and the same boundary in Shikigami.Agent.Workflow.
{-# OPTIONS_GHC -O0 #-}

-- | What every worker loop needs, and how each loop's own environment is derived
-- from it.
--
-- The worker process runs four loops — draining the run-job queue, resuming
-- suspended workflows, publishing the sink outbox, and firing timers — and they
-- share a database pool, a kioku application environment, the loaded agent
-- declarations, the behavior runner, and the downstream sink configurations.
-- Building that once and deriving each loop's view of it here is what keeps
-- 'Shikigami.Workers.Registry' a composition root rather than a place where
-- behavior accumulates.
--
-- Resolution of these values — connection strings, base URLs, participant ids —
-- is owned by
-- @docs\/plans\/37-adopt-settei-configuration-across-shikigami-binaries.md@. This
-- module only says what the loops need, not where it comes from.
module Shikigami.Workers.Config
  ( WorkerEnv (..),
    envLogger,
    envMetrics,
    envKeiroMetrics,
    envGrants,
    envCatchUpPolicy,
    envHeartbeats,
    envDirectory,
    envDirectoryRefresher,
    agentRunDeps,
    configuredEvidenceHost,
    conversationEnv,
    startConversationChannels,
    persistAgentLoadReport,
    schedulerSchedules,
    principalIdsByAgent,
    schedulerEnv,
    directoryLoopRegistration,
    startProcessDirectory,
  )
where

import Control.Monad (forM_)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Foldable (traverse_)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Data.Time (NominalDiffTime)
import Hasql.Pool (Pool)
import Keiro.Telemetry (KeiroMetrics)
import Shikigami.Agent.Approval qualified as Approval
import Shikigami.Agent.Approval.Workflow qualified as ApprovalWorkflow
import Shikigami.Agent.Conversation qualified as Conversation
import Shikigami.Agent.Conversation.Channel (ConversationChannel (..), ConversationChannels, channelDirectory, conversationChannelList, withChannelPeers)
import Shikigami.Agent.Conversation.Lane (Lane (..))
import Shikigami.Agent.Conversation.Peer (Peer (..), Speaker (..), directoryPeers, directoryWakeLimit, wakeLimitCount)
import Shikigami.Agent.Conversation.Round (WakeDecision (..), wakeDecisionLabel)
import Shikigami.Agent.Decl (AgentDecl (..), DelegationBudget, IdentityDecl (..), Trigger (..))
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Loader (AgentLoadReport)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Workflow qualified as AgentWorkflow
import Shikigami.App (AppEnv (..))
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Attestation.Resolve qualified as Profile
import Shikigami.Authority (Authority)
import Shikigami.Behavior.Run (BehaviorEnv)
import Shikigami.Capability.Provider (emptyCapabilityRuntime)
import Shikigami.CodingAgent.Workflow (CodingAgentRunners)
import Shikigami.Directory (DirectoryHandle, DirectoryRuntime (..), DirectorySettings (..), DirectorySources, directoryRefreshInterval, startDirectoryWith)
import Shikigami.Directory.Store (recordLoadStates)
import Shikigami.Duration
import Shikigami.Execution.Capacity (RuntimeLimits)
import Shikigami.Execution.Policy.Types (HarnessPolicy)
import Shikigami.Flow.Decision qualified as FlowDecision
import Shikigami.Flow.Pack (FlowPackName, FlowRegistry, PackMetrics, registeredConversationChannels, scheduleIntakeOf)
import Shikigami.Flow.Routing qualified as Routing
import Shikigami.Health.Worker (Heartbeats, LoopName (DirectoryLoop), LoopStaleness, beat, loopStaleness)
import Shikigami.Inspection.Consumer (ConsumerInspection)
import Shikigami.Log qualified as Log
import Shikigami.Objective.Runtime qualified as Objectives
import Shikigami.Objective.Tracker.Store qualified as Tracker
import Shikigami.Objective.Types (ObjectiveSettings)
import Shikigami.Output (OutputRegistry)
import Shikigami.Pack.Setting (PackSettings)
import Shikigami.Prelude hiding ((.=))
import Shikigami.Repository (RepositoryId)
import Shikigami.Repository.Evidence.Local (acquireLocalEvidence)
import Shikigami.Repository.Evidence.Runtime (EvidenceHost (..))
import Shikigami.Repository.Evidence.Settings (evidencePolicyRepositories, mergeEvidenceSources)
import Shikigami.RuntimePolicy
import Shikigami.Sink (GrantSource)
import Shikigami.Sink.GrantStore (withAuthority)
import Shikigami.Telemetry.Metrics (ShikigamiMetrics, recordPeerWakes, recordWakeDelay)
import Shikigami.Trigger.Schedule (CatchUpPolicy, CronSchedule, cronExpressionText, parseCron)
import Shikigami.Trigger.Scheduler qualified as Scheduler
import Shikigami.WorkerSession.Transfer (WorkspaceProvider)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Settings (WorkspaceGrant (..), WorkspaceRepository (..), WorkspaceSettings (..))
import Shikigami.Workspace.Site (SiteRefusal (..), isCentralSite, renderSiteRefusal)
import Shikigami.Workspace.Value (workspaceLocatorPath)
import System.Directory (findExecutable, makeAbsolute)
import System.Exit (exitFailure)

-- | Persist the one completed loader report before strict mode may refuse boot.
--
-- A failure is fatal and structured: continuing would recreate the invisible
-- manifest failure that durable load state exists to eliminate.
persistAgentLoadReport :: Log.Logger -> Pool -> FilePath -> AgentLoadReport -> IO ()
persistAgentLoadReport logger pool directory report =
  recordLoadStates pool directory report >>= \case
    Right () -> pure ()
    Left problem -> do
      Log.logError
        logger
        "agents.manifest.persistence_failed"
        [ "directory" .= directory,
          "error" .= problem
        ]
      exitFailure

-- | Everything the worker loops need.
data WorkerEnv = WorkerEnv
  { pool :: !Pool,
    appEnv :: !AppEnv,
    inspection :: !ConsumerInspection,
    agents :: ![AgentDecl],
    -- | The exact completed startup report, retained because routing catalogs
    -- must include disabled declarations and the bounded failure count rather
    -- than reconstructing a less truthful view from enabled agents.
    agentReport :: !AgentLoadReport,
    behaviorEnv :: !BehaviorEnv,
    decisions :: !FlowDecision.DecisionServices,
    -- | The packs this worker composed at start.
    flows :: !FlowRegistry,
    -- | The composed packs' conversation channels, with the peers their
    -- settings name ('startConversationChannels').
    conversations :: !ConversationChannels,
    actionAuthority :: !Authority,
    workspace :: !(Maybe WorkspaceHost),
    repositoryEvidence :: !(Maybe EvidenceHost),
    -- | How each coding-agent step finds its runner: per step under
    -- @local-operator@ (EP-2 M2b), refused otherwise.
    codingAgents :: !CodingAgentRunners,
    workspaceTransfers :: !(Maybe WorkspaceProvider),
    runTimeout :: !(Duration "agent-run"),
    harness :: !HarnessPolicy,
    capacity :: !RuntimeLimits,
    delegationBudget :: !DelegationBudget,
    approvalDeadline :: !(Duration "approval"),
    approvalPolicy :: !Approval.ApprovalPolicySnapshot,
    approvalNotifier :: !ApprovalWorkflow.ApprovalNotifier,
    -- | How long a parked conversation waits for its next message before its
    -- epoch ends and its kioku session is completed. Resolved from
    -- @conversation.idle_timeout_seconds@.
    conversationIdleTimeout :: !(Duration "conversation-idle"),
    -- | What the timer loop does about cron minutes that passed while the
    -- process was down. Resolved from @scheduler.catch_up@.
    catchUpPolicy :: !CatchUpPolicy,
    -- | Every scheduled agent whose declared cron parsed, resolved once at boot
    -- by 'schedulerSchedules' so that an unparseable cron is reported there
    -- rather than dropped silently on every timer pass.
    schedules :: !(Map AgentName CronSchedule),
    -- | Shikigami-owned process metrics. The provider may be real or no-op;
    -- recording sites never branch on telemetry configuration.
    metrics :: !ShikigamiMetrics,
    -- | Which grant source every C11 check in this process consults. Built once
    -- at boot as 'DbGrants' over the store pool, so a grant or revocation takes
    -- effect on the next dispatch with no restart.
    grants :: !GrantSource,
    -- | Where every loop's log lines go. Built once by the command that boots
    -- the process and shared by all four loops, so that one worker's output is
    -- one stream of JSON objects rather than four.
    logger :: !Log.Logger,
    -- | What each loop last said about its own progress, read by this process's
    -- @\/health\/live@ probe. Shared by all four loops for the same reason the
    -- logger is: one process answers with one registry, or the probe reports on
    -- whichever copy it happens to hold.
    heartbeats :: !Heartbeats,
    directory :: !DirectoryHandle,
    directoryRefresher :: !(Maybe (IO ())),
    objectiveSettings :: !ObjectiveSettings,
    packMetrics :: !(FlowPackName -> PackMetrics),
    workspaceCatalog :: ![RepositoryId],
    trackers :: !(Maybe Tracker.TrackerHost),
    -- | The validated settings of the composed flow packs.
    packSettings :: !PackSettings,
    -- | Output adapters the composed packs register, and the default for a
    -- declaration that lists none.
    outputs :: !OutputRegistry
  }

-- | The process-wide logger. Named rather than used as a bare selector
-- because several of the records below also carry a @logger@ field, which makes
-- the unqualified use ambiguous under @DuplicateRecordFields@.
envLogger :: WorkerEnv -> Log.Logger
envLogger WorkerEnv {logger = l} = l

-- | Named because both 'WorkerEnv' and Kioku's 'AppEnv' carry a @metrics@
-- field under @DuplicateRecordFields@.
envMetrics :: WorkerEnv -> ShikigamiMetrics
envMetrics WorkerEnv {metrics = value} = value

envKeiroMetrics :: WorkerEnv -> Maybe KeiroMetrics
envKeiroMetrics WorkerEnv {appEnv = AppEnv {metrics = value}} = value

-- | Named for the same reason as 'envLogger': several of the records below also
-- carry a @grants@ field.
envGrants :: WorkerEnv -> GrantSource
envGrants WorkerEnv {grants = g, actionAuthority} = withAuthority actionAuthority g

-- | Named for the same reason as 'envLogger': field access through a bare
-- selector is ambiguous under @DuplicateRecordFields@.
envHeartbeats :: WorkerEnv -> Heartbeats
envHeartbeats WorkerEnv {heartbeats = h} = h

envDirectory :: WorkerEnv -> DirectoryHandle
envDirectory WorkerEnv {directory = value} = value

envDirectoryRefresher :: WorkerEnv -> Maybe (IO ())
envDirectoryRefresher WorkerEnv {directoryRefresher = value} = value

envRunTimeout :: WorkerEnv -> Duration "agent-run"
envRunTimeout WorkerEnv {runTimeout = timeout} = timeout

envDelegationBudget :: WorkerEnv -> DelegationBudget
envDelegationBudget WorkerEnv {delegationBudget = limit} = limit

-- | Named for the same reason as 'envLogger': 'Scheduler.SchedulerEnv' also
-- carries a @catchUpPolicy@ field.
envCatchUpPolicy :: WorkerEnv -> CatchUpPolicy
envCatchUpPolicy WorkerEnv {catchUpPolicy = policy} = policy

envApprovalDeadline :: WorkerEnv -> Duration "approval"
envApprovalDeadline WorkerEnv {approvalDeadline = deadline} = deadline

envApprovalPolicy :: WorkerEnv -> Approval.ApprovalPolicySnapshot
envApprovalPolicy WorkerEnv {approvalPolicy = policy} = policy

envApprovalNotifier :: WorkerEnv -> ApprovalWorkflow.ApprovalNotifier
envApprovalNotifier WorkerEnv {approvalNotifier = notifier} = notifier

-- | Named for the same reason as 'envLogger': 'Conversation.ConversationEnv'
-- also carries a @conversationIdleTimeout@-shaped field.
envConversationIdleTimeout :: WorkerEnv -> Duration "conversation-idle"
envConversationIdleTimeout WorkerEnv {conversationIdleTimeout = timeout} = timeout

-- | The agent-run workflow's dependencies.
-- | The same operator configuration is used on initial drive and restart.
configuredEvidenceHost :: AppConfig -> IO (Either Text (Maybe EvidenceHost))
configuredEvidenceHost config = case config.repositoryEvidenceSettings of
  Nothing -> pure (Right Nothing)
  -- Evidence is read from central Git objects; a repository whose
  -- workspaces live on another site has none here (plan 122).
  Just evidence
    | (repository : _) <- filter (`elem` offCentral) (evidencePolicyRepositories evidence) ->
        pure (Left ("shikigami-worker: " <> renderSiteRefusal (RepositoryEvidenceOffCentralSite repository)))
  Just evidence -> case mergeEvidenceSources sources evidence of
    Left detail -> pure (Left ("shikigami-worker: " <> detail))
    Right checked -> do
      installed <- findExecutable "git"
      case installed of
        Nothing -> pure (Left "shikigami-worker: repository evidence requires Git")
        Just program -> do
          git <- makeAbsolute program
          pure (Right (Just (EvidenceHost checked (acquireLocalEvidence git . workspaceLocatorPath))))
  where
    sources = [(entry.identity, entry.source) | entry <- maybe [] (.repositories) config.workspaceSettings, entry.identity `notElem` offCentral]
    offCentral = [grant.repository | grant <- maybe [] (.grants) config.workspaceSettings, not (isCentralSite grant.site)]

agentRunDeps :: WorkerEnv -> AgentWorkflow.AgentRunDeps
agentRunDeps env =
  AgentWorkflow.AgentRunDeps
    { AgentWorkflow.appEnv = (.appEnv) env,
      AgentWorkflow.behaviorEnv = (.behaviorEnv) env,
      AgentWorkflow.decisions = (.decisions) env,
      AgentWorkflow.flows = env.flows,
      AgentWorkflow.actionAuthority = (.actionAuthority) env,
      AgentWorkflow.capabilities = maybe emptyCapabilityRuntime (.capabilities) env.workspace,
      AgentWorkflow.workspace = env.workspace,
      AgentWorkflow.repositoryEvidence = env.repositoryEvidence,
      AgentWorkflow.coordination = Just (Objectives.coordinationHost env.appEnv env.objectiveSettings env.directory env.actionAuthority env.agents env.delegationBudget env.workspaceTransfers),
      AgentWorkflow.objectives = Just (objectiveRuntime env),
      AgentWorkflow.packMetrics = env.packMetrics,
      AgentWorkflow.workspaceCatalog = env.workspaceCatalog,
      AgentWorkflow.agents = (.agents) env,
      AgentWorkflow.hooks = AgentWorkflow.defaultAgentRunHooks,
      AgentWorkflow.codingAgents = env.codingAgents,
      AgentWorkflow.outputs = env.outputs,
      AgentWorkflow.declaredTools = AgentWorkflow.noDeclaredTools,
      AgentWorkflow.approvalPolicy = envApprovalPolicy env,
      AgentWorkflow.approvalWorkflow = ApprovalWorkflow.ApprovalWorkflowEnv {ApprovalWorkflow.notifier = envApprovalNotifier env},
      AgentWorkflow.runTimeout = envRunTimeout env,
      AgentWorkflow.harness = (.harness) env,
      AgentWorkflow.delegationBudget = envDelegationBudget env,
      AgentWorkflow.logger = envLogger env,
      AgentWorkflow.grants = envGrants env,
      AgentWorkflow.directory = envDirectory env,
      AgentWorkflow.routing = Routing.routingRuntime ((.agentReport) env) (envDirectory env),
      AgentWorkflow.packSettings = env.packSettings,
      AgentWorkflow.deliveryPool = Just (envPool env),
      AgentWorkflow.resolveRunProfile = \profileId version -> do
        now <- getCurrentTime
        Profile.resolveProfile (Profile.postgresProfileStore (envPool env)) now profileId version
    }

envPool :: WorkerEnv -> Pool
envPool WorkerEnv {pool = p} = p

-- | The composed channels with their peers, read once when a process starts.
-- A setting that does not describe a peer directory is fatal. A peer without a
-- declaration here may run in another deployment, so it is only reported.
startConversationChannels :: Log.Logger -> PackSettings -> FlowRegistry -> [AgentDecl] -> IO ConversationChannels
startConversationChannels logger settings flows agents =
  case withChannelPeers settings (registeredConversationChannels flows) of
    Left problem -> do
      Log.logError logger "conversation.peers.invalid" ["reason" .= problem]
      exitFailure
    Right channels -> do
      forM_ (conversationChannelList channels) \channel ->
        forM_ (channelDirectory channels channel.eventType) \peers -> do
          let declared = [name | AgentDecl {name} <- agents]
              names = (.agent) <$> directoryPeers peers
          Log.logInfo
            logger
            "conversation.peers.loaded"
            [ "channel" .= channel.name,
              "agents" .= names,
              "undeclared_here" .= filter (`notElem` declared) names,
              "wake_limit" .= wakeLimitCount (directoryWakeLimit peers)
            ]
      pure channels

-- | The conversation workflow's environment.
conversationEnv :: WorkerEnv -> Conversation.ConversationEnv
conversationEnv env =
  Conversation.ConversationEnv
    { Conversation.appEnv = (.appEnv) env,
      Conversation.behaviorEnv = (.behaviorEnv) env,
      Conversation.decisions = env.decisions,
      Conversation.objectives = Just (objectiveRuntime env),
      Conversation.deliveryPool = Just (envPool env),
      Conversation.resolveRunProfile = (agentRunDeps env).resolveRunProfile,
      Conversation.runTimeout = envRunTimeout env,
      Conversation.harness = (.harness) env,
      Conversation.idleTimeout = envConversationIdleTimeout env,
      Conversation.agents = (.agents) env,
      Conversation.grants = envGrants env,
      Conversation.outputs = env.outputs,
      Conversation.channels = env.conversations,
      Conversation.directory = envDirectory env,
      Conversation.observe = observeConversation (envLogger env) (envMetrics env)
    }

-- | Metrics carry no ids. Logs carry ids and names, and no message text.
observeConversation :: Log.Logger -> ShikigamiMetrics -> Conversation.ConversationEvent -> IO ()
observeConversation logger metrics = \case
  Conversation.TurnStarted speaker waited ->
    recordWakeDelay metrics (case speaker of SpeakerPerson -> "person"; SpeakerAgent _ -> "agent") (realToFrac waited)
  Conversation.PeerWakesDecided {lane, messageId, round, decision, addressed} -> do
    recordPeerWakes metrics (wakeDecisionLabel decision) (fromIntegral (length addressed))
    let details = ["agent" .= lane.agent, "conversation" .= lane.conversationId, "message" .= messageId, "round" .= round, "addressed" .= addressed]
    case decision of
      WakeLimitReached -> Log.logInfo logger "conversation.peer_limit_reached" details
      _ -> Log.logInfo logger "conversation.peers_addressed" details
  Conversation.AddressNotPermitted {lane, messageId, named} ->
    Log.logInfo logger "conversation.address_not_permitted" ["agent" .= lane.agent, "conversation" .= lane.conversationId, "message" .= messageId, "named" .= Text.take 128 named]

objectiveRuntime :: WorkerEnv -> Objectives.ObjectiveRuntime
objectiveRuntime env = Objectives.ObjectiveRuntime env.appEnv env.objectiveSettings env.directory env.actionAuthority (Just (Objectives.coordinationHost env.appEnv env.objectiveSettings env.directory env.actionAuthority env.agents env.delegationBudget env.workspaceTransfers))

-- | Resolve every scheduled agent's declared cron, once, at boot.
--
-- This used to be a pure @mapMaybe@ inside 'schedulerEnv', which is why it could
-- only drop: an agent whose @cron@ did not parse was silently removed from the
-- timer loop's map, so it loaded fine, logged nothing, and never fired. A
-- declaration this process cannot act on is a misconfiguration, and it belongs
-- where a deploy can see it, so each offender is named and — under
-- @agents.strict@, the same switch that governs a manifest that will not load —
-- the process refuses to start after reporting all of them.
schedulerSchedules :: Log.Logger -> ManifestStrictness -> [AgentDecl] -> IO (Map AgentName CronSchedule)
schedulerSchedules logger strictMode declarations = do
  let scheduled =
        [ (agentName, cron)
        | AgentDecl {name = agentName, trigger = Schedule {cron}} <- declarations
        ]
      parsed = [(agentName, parseCron (cronExpressionText cron)) | (agentName, cron) <- scheduled]
      invalid = [(agentName, err) | (agentName, Left err) <- parsed]
  traverse_ reportInvalid invalid
  unless (null invalid) do
    when (manifestsStrict strictMode) do
      Log.logError
        logger
        "scheduler.cron.strict_refused"
        ["invalid" .= length invalid]
      exitFailure
  pure (Map.fromList [(agentName, schedule) | (agentName, Right schedule) <- parsed])
  where
    reportInvalid (agentName, err) =
      Log.logError
        logger
        "scheduler.cron.invalid"
        ["agent" .= agentName, "error" .= err]

-- | The scheduler's view: the pool, the schedules resolved at boot, the catch-up
-- policy, and the logger the timer loop reports through.
schedulerEnv :: WorkerEnv -> Scheduler.SchedulerEnv
schedulerEnv env =
  Scheduler.SchedulerEnv
    { Scheduler.declarations = env.agents,
      Scheduler.allowances = scheduleIntakeOf env.flows env.packSettings,
      Scheduler.pool = (.pool) env,
      Scheduler.schedules = envSchedules env,
      Scheduler.principalIds = principalIdsByAgent ((.agents) env),
      Scheduler.directory = envDirectory env,
      Scheduler.catchUpPolicy = envCatchUpPolicy env,
      Scheduler.logger = envLogger env
    }

-- | Named for the same reason as 'envLogger': 'Scheduler.SchedulerEnv' also
-- carries a @schedules@ field.
envSchedules :: WorkerEnv -> Map AgentName CronSchedule
envSchedules WorkerEnv {schedules = s} = s

principalIdsByAgent :: [AgentDecl] -> Map AgentName (Maybe (DeclarationCoordinate "principal"))
principalIdsByAgent =
  Map.fromList . fmap (\AgentDecl {name, identity} -> (name, declaredPrincipal <$> identity))
  where
    declaredPrincipal IdentityDecl {principal} = principal

-- | Register the directory loop only when lifecycle enforcement is enabled.
-- Its liveness deadline scales with the configured cadence: three missed
-- attempts, with the same ten-second floor as the one-second worker loops.
directoryLoopRegistration :: DirectorySettings -> [(LoopName, LoopStaleness)]
directoryLoopRegistration settings =
  [(DirectoryLoop, loopStaleness (max 10 (durationTime refreshInterval * 3))) | Just refreshInterval <- [directoryRefreshInterval settings]]

-- | Cold-start the process directory and bind refresh attempts to liveness.
-- A configured source without an initial valid snapshot is fail-closed and
-- therefore fatal before any trigger or drain loop starts.
-- A registered mode is built from the composed packs' sources.
startProcessDirectory :: DirectorySources -> Log.Logger -> Heartbeats -> DirectorySettings -> IO DirectoryRuntime
startProcessDirectory sources logger registry settings =
  startDirectoryWith sources logger (beat registry DirectoryLoop) settings >>= \case
    Left problem -> do
      Log.logError logger "directory.start_failed" ["reason" .= problem]
      exitFailure
    Right runtime -> pure runtime
