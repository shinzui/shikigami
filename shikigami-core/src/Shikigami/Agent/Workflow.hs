{-# LANGUAGE DataKinds #-}
{-# LANGUAGE RankNTypes #-}
{-# OPTIONS_GHC -O0 #-}

-- GHC 9.12.4 at -O1 crashes in GC after the expanded Flow interpreter suspends,
-- including a fresh build. Keep this boundary unoptimized until a compiler
-- upgrade passes the forced-GC replay regression (FRIC-13). Model/tool execution
-- and the remaining modules retain their ordinary optimization settings.

module Shikigami.Agent.Workflow
  ( AgentRunDeps (..),
    executionRuntime,
    adaptiveRuntime,
    executeAcceptedOperation,
    executeAcceptedSummary,
    workerSessionRuntime,
    AgentRunFailure (..),
    agentRunFailureDetail,
    -- | The journaled step value that carries a kioku refusal. Exported so
    -- "Shikigami.WireCompatSpec" can pin that a produced value still encodes as
    -- the bare value the step wrote before this shape existed.
    StepResult (..),
    AgentRunHooks (..),
    defaultAgentRunHooks,
    noCodingAgents,
    noDeclaredTools,
    agentRunWorkflowName,
    agentRunWorkflow,
    runAgentRunWorkflow,
    runAgentRunWorkflowLeased,
    LeasedRun (..),
    agentRunRegistry,
    resolveCapabilitiesForRun,
    runBehaviorWithCapabilities,
    PreparedSinkIntent,
    -- | The outboxed wire type. Exported so
    -- "Shikigami.WireCompatSpec" can pin its JSON encoding.
    SinkIntent (..),
    enqueueSinkIntentStep,
    enqueuePreparedSinkIntentTx,
    prepareSinkIntent,
    preparedSinkResult,
    permanentPublishOutcome,
    publishSinkIntent,
    reconcilePublishedSinkIntent,
  )
where

import Control.Exception (fromException, throwIO)
import Data.Aeson (Key, Value, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Bifunctor (first)
import Data.ByteString qualified as ByteString
import Data.Foldable (for_, traverse_)
import Data.Generics.Labels ()
import Data.KindID.V7 qualified as KindID
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TextEncoding
import Data.Time (NominalDiffTime)
import Data.Time.Format.ISO8601 (iso8601Show)
import Data.UUID.V5 qualified as UUID.V5
import Effectful (Eff, IOE, (:>))
import Effectful.Error.Static (Error, throwError_)
import Effectful.Exception (trySync)
import Effectful.Exception qualified as EffException
import Hasql.Pool (Pool)
import Keiro.Integration.Event qualified as Integration
import Keiro.Outbox (OutboxRow (..), PublishOutcome (..), mkPublishRejection)
import Keiro.Telemetry (traceContextFromCurrentSpan)
import Keiro.Workflow
  ( StepName (..),
    Workflow,
    WorkflowId,
    WorkflowOutcome,
    currentWorkflow,
    runWorkflowWith,
    step,
  )
import Keiro.Workflow qualified as Workflow
import Keiro.Workflow.Child (WorkflowChildFailed (..))
import Keiro.Workflow.Instance qualified as WorkflowInstance
import Keiro.Workflow.Resume (WorkflowDef (..), WorkflowRegistry)
import Keiro.Workflow.Types (unWorkflowId)
import Kioku.Api.Types (Confidence (MediumConfidence), MemoryRecord, MemoryType (MemoryPattern))
import Kioku.Id (MemoryId, SessionId, genSessionId, idText)
import Kioku.Memory qualified as Memory
import Kioku.Memory.Domain (RecordMemoryData (..))
import Kioku.Session qualified as Session
import Kioku.Session.Domain (CompleteSessionData (..), FailSessionData (..), StartSessionData (..))
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction)
import OpenTelemetry.Trace.Core qualified as Otel
import Shibuya.Telemetry.Effect (SpanArguments, SpanKind (..), Tracing, addAttribute, withSpan')
import Shikigami.Activity qualified as Activity
import Shikigami.Agent.Approval
  ( ApprovalDecision (..),
    ApprovalPolicySnapshot,
    ApprovalRequest (..),
    approvalPolicyChannel,
    approvalPolicyDeadline,
    requiresApprovalFor,
  )
import Shikigami.Agent.Approval.Workflow qualified as ApprovalWorkflow
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), DelegationBudget, IdentityDecl (..), MemoryPolicy (..), ProfileRequirement (..), RecordPolicy (..), Trigger (..), codingAgentStepOf, requestedOverlays)
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Delegate (awaitAllDelegated, delegate)
import Shikigami.Agent.Delegate.Context (DelegateCtx (..))
import Shikigami.Agent.Delegate.Depth (depthInt, initialDepth)
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (UnresolvedLegacyIdentity), ResolvedAgentIdentity, identityText, resolveAgentIdentity, resolvedIdentityText)
import Shikigami.Agent.Run (AgentRunResult (..), behaviorKindText, recallAgentLearnings, recallQuery, renderLearning)
import Shikigami.Agent.Run.Key (runKeyText)
import Shikigami.Agent.RunFailure (AgentRunFailure (..), agentRunFailureDetail)
import Shikigami.Agent.RunJob (RunJob (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.RunRecord qualified as RunRecord
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName, ingestJobStepName)
import Shikigami.AgentRun.Outcome qualified as Outcome
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Attestation.PolicyValue qualified as DecisionLimits
import Shikigami.Attestation.Profile (ProfileId (..), ProfileVersion (..))
import Shikigami.Attestation.Resolve (ProfileResolutionError, ResolvedProfile, ResolvedProfileView (..), renderProfileResolutionError, resolvedProfileView)
import Shikigami.Authority (Action (EmitOutput), Authority, AuthorityFailure (InvalidCoordinates), OutputKind, mkOutputTarget, outputKindText, recordRunEntry, scopeToRun)
import Shikigami.Behavior.Error (RunError, TransientBehaviorFailure (..), boundedBehaviorDetail)
import Shikigami.Behavior.Provider (ProfileViolation, constrainBehaviorEnv, renderProfileViolation)
import Shikigami.Behavior.Provider.Coordinate (providerCoordinateText)
import Shikigami.Behavior.Run (BehaviorEnv (..), BehaviorInput (..), behaviorModelId, runBehavior, runBehaviorAttemptWith, withCapabilityTools)
import Shikigami.Behavior.Skill (SkillDir (..))
import Shikigami.Capability.Catalog qualified as Capability
import Shikigami.Capability.Overlay (CapabilityDescriptor, ResolvedCapabilitySet, capabilityIdText)
import Shikigami.Capability.Provider
  ( CapabilityRun (..),
    CapabilityRuntime (..),
    CapabilityRuntimeError,
    CapabilityScope (..),
    durableAdapterInstalled,
    withCapabilityOverlays,
  )
import Shikigami.CodingAgent.Types qualified as CodingAgent
import Shikigami.CodingAgent.Workflow (CodingAgentRunners, codingAgentStepRegistry, fixedCodingAgentRunner, refusingCodingAgentRunner, runCodingAgentChild)
import Shikigami.Coordination.Capability qualified as Adaptive
import Shikigami.Coordination.DecisionAuthority qualified as AdaptiveAuthority
import Shikigami.Coordination.Runtime qualified as AdaptiveRuntime
import Shikigami.Decision.Contract (renderDecisionFailure)
import Shikigami.Decision.Contract qualified as DecisionContract
import Shikigami.Decision.Evidence qualified as DecisionEvidence
import Shikigami.Decision.Execution qualified as DecisionExecution
import Shikigami.Decision.ModelCatalog qualified as ModelCatalog
import Shikigami.DeclaredTool.Workflow (DeclaredToolRunners, declaredToolStepRegistry, noDeclaredTools)
import Shikigami.Directory (DirectoryHandle, consultIdentityLifecycle)
import Shikigami.Directory qualified as Directory
import Shikigami.Duration
import Shikigami.Execution.Attempt qualified as ExecutionAttempt
import Shikigami.Execution.Driver qualified as ExecutionDriver
import Shikigami.Execution.Executor qualified as Executor
import Shikigami.Execution.Identity (executionRootIdText)
import Shikigami.Execution.Policy.Types qualified as Harness
import Shikigami.Execution.Request (ExecutionPolicy (..), ExecutionRequest (..))
import Shikigami.Execution.Resources (ResourceError)
import Shikigami.Execution.ResourcesStore qualified as ExecutionResources
import Shikigami.Execution.Selection qualified as Selection
import Shikigami.Execution.SelectionRuntime qualified as SelectionRuntime
import Shikigami.Execution.Start qualified as ExecutionStart
import Shikigami.Execution.Tools qualified as ExecutionTools
import Shikigami.Execution.Transcript qualified as Execution
import Shikigami.Execution.Usage qualified as Reporting
import Shikigami.Flow qualified as Flow
import Shikigami.Flow.Acknowledgement
  ( ApprovalAcknowledgementFailed (..),
    runAcknowledgementWithChild,
  )
import Shikigami.Flow.Capability qualified as FlowCapability
import Shikigami.Flow.CodingAgent qualified as FlowCodingAgent
import Shikigami.Flow.Decision qualified as FlowDecision
import Shikigami.Flow.DeclaredTool qualified as FlowDeclaredTool
import Shikigami.Flow.Delegate qualified as FlowDelegate
import Shikigami.Flow.Objectives qualified as FlowObjectives
import Shikigami.Flow.Pack qualified as FlowPack
import Shikigami.Flow.RepositoryEvidence qualified as FlowEvidence
import Shikigami.Flow.Routing (RoutingRuntime)
import Shikigami.Flow.Routing qualified as FlowRouting
import Shikigami.Flow.Workers qualified as FlowWorkers
import Shikigami.Log qualified as Log
import Shikigami.Log.Correlation (runCorrelationId)
import Shikigami.Memory.Access (agentActor, shikigamiMemorySpace, shikigamiWriteContext)
import Shikigami.Memory.Scope (agentScope)
import Shikigami.Objective.Runtime qualified as Objectives
import Shikigami.Objective.Store qualified as ObjectiveStore
import Shikigami.Objective.Tools qualified as ObjectiveTools
import Shikigami.Objective.Types qualified as Objective
import Shikigami.Output (OutputDelivery (..), OutputRegistry, lookupAdapter, resolveOutputs, resolvedOutputList)
import Shikigami.Output qualified as Output
import Shikigami.Pack.Setting (PackSettings)
import Shikigami.Playbook (PinnedPlaybook, pinPlaybook)
import Shikigami.Playbook qualified as Playbook
import Shikigami.Playbook.Run (PlaybookAgent (..), runPlaybookWithOutcome, stoppedByEnvironment)
import Shikigami.Prelude hiding ((.=))
import Shikigami.Program.DecisionRunner (DecisionAbort (..))
import Shikigami.Program.DecisionRunner qualified as DecisionRunner
import Shikigami.Record (RecordEntry, RecordError, recordErrorText)
import Shikigami.Repository (RepositoryId)
import Shikigami.Repository.Evidence qualified as Evidence
import Shikigami.Repository.Evidence.Runtime qualified as Evidence
import Shikigami.Repository.Evidence.Store qualified as EvidenceStore
import Shikigami.RuntimePolicy (DefaultModelRequirement (DefaultModelOptional), defaultModelRequired)
import Shikigami.Sink (DeliveryGuard (..), GrantSource, OutboxDelivery (..), SinkOutcome (..), SinkResult (..), dispatchOutbox)
import Shikigami.Sink.Delivery qualified as Delivery
import Shikigami.Sink.GrantStore (withAuthority)
import Shikigami.Sink.Intent
  ( PreparedSinkIntent,
    SinkIntent (..),
    decodeSinkIntentEvent,
    deliveryContextFor,
    deliveryReceiptFor,
    deliveryReceiptForKey,
    enqueuePreparedSinkIntentTx,
    enqueueSinkIntentStep,
    enqueueSinkIntents,
    prepareSinkIntent,
    preparedSinkResult,
  )
import Shikigami.Sink.Types (OutboxRoute (..))
import Shikigami.Telemetry.TraceContext qualified as TraceContext
import Shikigami.WorkerSession.Capability qualified as WorkerCapability
import Shikigami.WorkerSession.Handoff qualified as WorkerHandoff
import Shikigami.WorkerSession.Store qualified as WorkerStore
import Shikigami.WorkerSession.Tools qualified as WorkerTools
import Shikigami.WorkerSession.Workflow qualified as WorkerSession
import Shikigami.Workflow.Versioning (LeasedRun (..), runWorkflowLeased, shikigamiWorkflowRunOptions)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Validation qualified as Validation

data AgentRunDeps = AgentRunDeps
  { appEnv :: !AppEnv,
    behaviorEnv :: !BehaviorEnv,
    decisions :: !FlowDecision.DecisionServices,
    -- | The packs this executable composed at start. A flow, its pack and its
    -- interpreter are found here and nowhere else; the lookup is pure and
    -- sits outside every step.
    flows :: !FlowPack.FlowRegistry,
    -- | Process-local C13 authorizer. The value never crosses a workflow or
    -- outbox boundary; every protected IO boundary asks it afresh.
    actionAuthority :: !Authority,
    -- | Operator-owned overlay catalog, policy, and exact-revision provider
    -- factories. Only its pure resolution result crosses the journal boundary.
    capabilities :: !CapabilityRuntime,
    workspace :: !(Maybe WorkspaceHost),
    repositoryEvidence :: !(Maybe Evidence.EvidenceHost),
    -- | No production scope/provider is selected until IR-11/IR-13 deliver it.
    coordination :: !(Maybe WorkerCapability.CoordinationHost),
    objectives :: !(Maybe Objectives.ObjectiveRuntime),
    -- | A composed pack's bounded counter, by pack name. The worker backs it
    -- with the process metrics; a one-off run and a test count nothing.
    packMetrics :: !(FlowPack.FlowPackName -> FlowPack.PackMetrics),
    -- | The repositories of the operator's workspace catalog, by identity. A
    -- pack flow may offer them to a model; their source locators stay private.
    workspaceCatalog :: ![RepositoryId],
    agents :: ![AgentDecl],
    hooks :: !AgentRunHooks,
    -- | The tier's coding-agent runner, resolved per run (EP-2). Tiers that
    -- do not admit coding agents use 'noCodingAgents'.
    codingAgents :: !CodingAgentRunners,
    -- | How each declared-tool step finds its runner (EP-3 M4).
    declaredTools :: !DeclaredToolRunners,
    -- | Output adapters and the composition's default output (EP-8 M2).
    -- The publisher dispatches an outbox intent through the same registry,
    -- so each adapter closes over its own service clients (plan 135, M3).
    outputs :: !OutputRegistry,
    -- | Mutable process policy, snapshotted once in each new run.
    approvalPolicy :: !ApprovalPolicySnapshot,
    -- | Process resources for the approval child registered alongside this
    -- agent-run workflow. The value itself never crosses a journal boundary.
    approvalWorkflow :: !ApprovalWorkflow.ApprovalWorkflowEnv,
    runTimeout :: !(Duration "agent-run"),
    harness :: !Harness.HarnessPolicy,
    -- | Root-run descendant limit used when an agent declaration leaves its
    -- own delegation budget absent.
    delegationBudget :: !DelegationBudget,
    -- | Which grant source the enqueue-time and publish-time C11 checks
    -- consult.
    grants :: !GrantSource,
    -- | Cached principal lifecycle and attribution view shared with trigger and
    -- drain gates.
    directory :: !DirectoryHandle,
    -- | Process-local catalog/evaluator seam. Catalog and raw decision values
    -- cross the workflow journal before they can influence delegation.
    routing :: !RoutingRuntime,
    -- | The validated settings of the composed flow packs, handed to a
    -- pack's interpreter in its run context. Empty when no pack is composed.
    packSettings :: !PackSettings,
    -- | The Shikigami receipt store for delivery, decisions and repository evidence.
    -- Production always supplies it. Focused tests can omit it.
    deliveryPool :: !(Maybe Pool),
    -- | Where this run's log lines go. A workflow runs in whichever process
    -- picked the job up, so the logger arrives with the dependencies rather
    -- than being reached for globally.
    logger :: !Log.Logger,
    -- | Resolve the profile named by an agent declaration. A function seam
    -- keeps the durable workflow independent of PostgreSQL and lets replay tests
    -- prove exactly how often resolution executed.
    resolveRunProfile ::
      !(ProfileId -> Maybe ProfileVersion -> IO (Either ProfileResolutionError ResolvedProfile))
  }
  deriving stock (Generic)

data AgentRunHooks = AgentRunHooks
  { beforeStepBody :: !(StepName -> IO ()),
    afterStepBody :: !(StepName -> IO ()),
    -- | Load, check and pin the bundle a run's @playbook-admission@ step
    -- journals. A local command supplies the bundle its preflight checked, so
    -- a file edited in between cannot run unchecked. A replay never calls it.
    loadPlaybook :: !(WorkflowId -> FilePath -> IO (Either [Text] PinnedPlaybook))
  }
  deriving stock (Generic)

-- | The runner of compositions that admit no coding agent.
noCodingAgents :: CodingAgentRunners
noCodingAgents = fixedCodingAgentRunner . refusingCodingAgentRunner $ "coding agents are admitted only under the local-operator trust tier until the batch qualification of ADR-40 passes"

defaultAgentRunHooks :: AgentRunHooks
defaultAgentRunHooks =
  AgentRunHooks
    { beforeStepBody = \_ -> pure (),
      afterStepBody = \_ -> pure (),
      loadPlaybook = \_ -> pinPlaybook
    }

agentDeclName :: AgentDecl -> Text
agentDeclName AgentDecl {name} = agentNameText name

jobIdempotencyKey :: RunJob -> Text
jobIdempotencyKey RunJob {idempotencyKey} = runKeyText idempotencyKey

-- | Named rather than used as a bare selector because 'SinkContext' also has a
-- @logger@ field, and @DuplicateRecordFields@ makes the unqualified use
-- ambiguous wherever both records are in scope.
depsLogger :: AgentRunDeps -> Log.Logger
depsLogger AgentRunDeps {logger = l} = l

-- | Named for the same reason as 'depsLogger': 'SinkContext' and
-- 'FlowCapability.SinkEnv' also carry a @grants@ field.
depsGrants :: AgentRunDeps -> GrantSource
depsGrants AgentRunDeps {grants = g, actionAuthority} = withAuthority actionAuthority g

depsDirectory :: AgentRunDeps -> DirectoryHandle
depsDirectory AgentRunDeps {directory = value} = value

depsRouting :: AgentRunDeps -> RoutingRuntime
depsRouting AgentRunDeps {routing = value} = value

depsRunTimeout :: AgentRunDeps -> Duration "agent-run"
depsRunTimeout AgentRunDeps {runTimeout = timeout} = timeout

depsDelegationBudget :: AgentRunDeps -> DelegationBudget
depsDelegationBudget AgentRunDeps {delegationBudget = value} = value

depsApprovalPolicy :: AgentRunDeps -> ApprovalPolicySnapshot
depsApprovalPolicy AgentRunDeps {approvalPolicy = value} = value

declDelegationBudget :: AgentDecl -> Maybe DelegationBudget
declDelegationBudget AgentDecl {delegationBudget = value} = value

runJobOccurredAt :: RunJob -> UTCTime
runJobOccurredAt RunJob {occurredAt} = occurredAt

agentRunWorkflow ::
  AgentRunDeps ->
  Maybe RunJob ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
agentRunWorkflow deps mJob = do
  job <- runStep deps ingestJobStepName (ingestJob mJob)
  admission <- runStep deps (StepName "validate-execution-root") (validateExecutionRoot job)
  case admission of
    Left refusal -> pure (Left (PermanentAgentRunFailure (Text.pack (show refusal))))
    Right () -> runAdmittedAgent deps job

validateExecutionRoot :: (Store :> es) => RunJob -> Eff es (Either ResourceError ())
validateExecutionRoot job = case job.executionRootId of
  Nothing -> pure (Right ())
  Just root -> fmap (fmap (const ())) (ExecutionResources.inspectRoot root)

runAdmittedAgent :: AgentRunDeps -> RunJob -> Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
runAdmittedAgent deps job = do
  mDecl <- runStep deps (StepName "lookup-agent") do
    -- Same step and result codec. Only new native pinned admissions supply a
    -- catalog; historical/unassociated runs retain their original lookup.
    catalog <- runTransaction (WorkerStore.childCatalogTx (runJobWorkflowId job))
    declarations <- case catalog of
      Right [] -> pure deps.agents
      Right pinned -> pure pinned
      Left _ -> liftIO (throwIO (TransientBehaviorFailure "native worker catalog is unavailable or fenced"))
    pure (find ((== agentNameText job.agentName) . agentDeclName) declarations)
  case mDecl of
    Nothing -> pure (Left (PermanentAgentRunFailure ("unknown agent " <> (agentNameText ((.agentName) job)))))
    -- Every decision made for this run is recorded against it. The authority
    -- is process-local wiring and is never journaled.
    Just decl -> do
      let scoped = deps & #actionAuthority %~ scopeToRun (Just (runJobWorkflowId job)) job.agentName
      admitted <- case decl.repositoryEvidence of
        Nothing -> pure (Right Nothing)
        Just key -> do
          useEvidence <- Workflow.patch (Workflow.PatchId "shikigami-repository-evidence-v1")
          if useEvidence then admitRunEvidence scoped job decl key else pure (Right Nothing)
      case admitted of
        Left refusal -> pure (Left (PermanentAgentRunFailure (Evidence.refusalCode refusal)))
        Right reader -> do
          runStep scoped (StepName "record-admission") do
            liftIO (recordAdmission scoped job decl)
            generation <- Workflow.currentRunGeneration
            let wid = unWorkflowId (runJobWorkflowId job)
                covered = case decl.behavior of
                  CodingAgent {} -> False
                  _ -> True
            runTransaction
              ( Reporting.recordMember
                  ( Reporting.Member
                      (SelectionRuntime.assignmentIdFor wid)
                      wid
                      (agentNameText job.agentName)
                      (either (const "") id (identityText job.identity))
                      (Just (jobIdempotencyKey job))
                      (fmap unWorkflowId job.parentRunWorkflowId)
                      Nothing
                      Nothing
                      generation
                      Nothing
                      Nothing
                      covered
                  )
              )
          result <- runResolvedAgent scoped reader job decl
          runStep scoped (StepName "record-finish") (liftIO (recordFinish scoped job result))
          pure result

admitRunEvidence ::
  AgentRunDeps ->
  RunJob ->
  AgentDecl ->
  Text ->
  Eff (Workflow : AppEffects) (Either Evidence.EvidenceRefusal (Maybe FlowEvidence.EvidenceReader))
admitRunEvidence deps job decl key = do
  (workflow, runId) <- currentWorkflow
  generation <- Workflow.currentRunGeneration
  -- Capture the owner before Keiro enters any new step. Keiro renews the
  -- execution's own lease before a fresh action, and receipt transactions
  -- reject an owner or generation that changed after that check.
  instanceRow <- WorkflowInstance.lookupInstance workflow runId
  let fence = EvidenceStore.RunFence workflow runId generation (instanceRow >>= (.leasedBy))
      run = Evidence.EvidenceRun fence job.identity decl.name key deps.directory deps.actionAuthority
      host = case decl.behavior of
        Flow {name = flowName} | isJust (FlowPack.lookupFlow deps.flows flowName) -> deps.repositoryEvidence
        _ -> Nothing
  case deps.deliveryPool of
    Nothing -> pure (Left Evidence.EvidenceDisabled)
    Just pool -> do
      admitted <- runStep deps (StepName "repository-evidence-admission") (liftIO (Evidence.admitEvidence pool host run))
      pure $
        admitted <&> \pin ->
          let service = Evidence.evidenceReader pool host run pin
              readReceipt request = do
                let label = StepName ("repository-evidence-" <> request.site)
                deps.hooks.beforeStepBody label
                result <- service.read request
                deps.hooks.afterStepBody label
                pure result
           in Just service {FlowEvidence.read = readReceipt}

-- | Append @run.admitted@ for the journaled declaration.
recordAdmission :: AgentRunDeps -> RunJob -> AgentDecl -> IO ()
recordAdmission deps job decl = do
  lifecycle <- consultIdentityLifecycle (depsDirectory deps) job.identity
  let admission =
        RunRecord.RunAdmission
          { digest = RunRecord.declarationDigest decl,
            trigger = runTriggerLabel job.triggerKind,
            idempotencyKey = jobIdempotencyKey job,
            root = executionRootIdText <$> job.executionRootId,
            timeout = durationTime deps.runTimeout,
            lifecycle = RunRecord.lifecycleLabel lifecycle,
            outputs = resolveOutputs deps.outputs decl.outputs
          }
  appendRunEntry deps job (RunRecord.admissionEntry admission) >>= \case
    Right () -> pure ()
    Left problem -> throwIO (TransientBehaviorFailure ("run admission could not be recorded: " <> problem))

-- | Append @run.finished@. A run that already ended is not failed again
-- because its last entry could not be written; the operator log says so.
recordFinish :: AgentRunDeps -> RunJob -> Either AgentRunFailure AgentRunResult -> IO ()
recordFinish deps job result =
  appendRunEntry deps job (RunRecord.finishEntry (either (RunRecord.FinishedFailed . agentRunFailureDetail) (const RunRecord.Finished) result)) >>= \case
    Right () -> pure ()
    Left problem -> Log.logError (depsLogger deps) "record.run_finished_unrecorded" ["reason" .= problem, Log.runIdKey .= unWorkflowId (runJobWorkflowId job)]

-- | Append one of the run's entries. A run whose identity has no principal
-- text (an unresolved legacy identity) is recorded with an empty principal,
-- which @record check@ reports as a K1 violation, rather than not at all.
appendRunEntry :: AgentRunDeps -> RunJob -> Either RecordError RecordEntry -> IO (Either Text ())
appendRunEntry deps job = \case
  Left problem -> pure (Left (recordErrorText problem))
  Right entry -> first recordErrorText <$> recordRunEntry deps.actionAuthority (declarationCoordinate (either (const "") id (identityText job.identity))) entry

runTriggerLabel :: TriggerKind -> Text
runTriggerLabel = \case
  TriggeredBySchedule -> "schedule"
  TriggeredByStream -> "stream"
  TriggeredByEvent -> "event"
  TriggeredByDelegation -> "delegation"
  TriggeredByOperator -> "operator"

runAgentRunWorkflow ::
  AgentRunDeps ->
  RunJob ->
  IO (Either StoreError (WorkflowOutcome (Either AgentRunFailure AgentRunResult)))
runAgentRunWorkflow deps job =
  let env = (.appEnv) deps
   in runAppIO env $
        runWorkflowWith
          (shikigamiWorkflowRunOptions env)
          agentRunWorkflowName
          (runJobWorkflowId job)
          (agentRunWorkflow deps (Just job))

-- | 'runAgentRunWorkflow' for a process that also runs the resume worker: the
-- run holds its instance lease, so the resume worker cannot re-enter it while
-- it is in flight ('runWorkflowLeased').
runAgentRunWorkflowLeased ::
  AgentRunDeps ->
  RunJob ->
  IO (Either StoreError (LeasedRun (Either AgentRunFailure AgentRunResult)))
runAgentRunWorkflowLeased deps job =
  runAppIO deps.appEnv $
    runWorkflowLeased
      deps.appEnv
      (durationTime deps.runTimeout)
      agentRunWorkflowName
      (runJobWorkflowId job)
      (agentRunWorkflow deps (Just job))

agentRunRegistry :: AgentRunDeps -> WorkflowRegistry AppEffects
agentRunRegistry deps =
  Map.singleton agentRunWorkflowName (WorkflowDef \_wid -> agentRunWorkflow deps Nothing)
    `Map.union` ApprovalWorkflow.approvalRegistry ((.approvalWorkflow) deps)
    `Map.union` codingAgentStepRegistry deps.codingAgents
    `Map.union` declaredToolStepRegistry deps.declaredTools

ingestJob :: (IOE :> es) => Maybe RunJob -> Eff es RunJob
ingestJob = \case
  Just job -> pure job
  Nothing -> liftIO (ioError (userError "agent run workflow resumed before ingest-job was journaled"))

runResolvedAgent ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  RunJob ->
  AgentDecl ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
runResolvedAgent deps reader job decl = do
  profileResolution <- runStep deps (StepName "resolve-profile") (liftIO (resolveRequiredProfile deps decl))
  case profileResolution of
    Left refusal -> pure (Left (PermanentAgentRunFailure (renderProfileResolutionError refusal)))
    Right resolvedProfile -> do
      capabilityResolution <-
        runStep
          deps
          (StepName (if requestsWorkspace decl then "resolve-governed-capability-overlays" else "resolve-capability-overlays"))
          (pure (if requestsWorkspace decl then resolveGovernedCapabilitiesForRun deps.capabilities decl resolvedProfile else resolveCapabilitiesForRun deps.capabilities decl resolvedProfile))
      case capabilityResolution of
        Left refusal ->
          pure
            ( Left
                ( PermanentAgentRunFailure
                    (boundedBehaviorDetail (Text.pack (show refusal)))
                )
            )
        Right resolvedOverlays ->
          runProfiledAgent deps reader job decl resolvedProfile resolvedOverlays

-- | Resolve an agent-authored request through one operator runtime snapshot.
-- The already journaled profile is part of the authorization subject; policy
-- never re-reads mutable profile state independently of the workflow.
resolveCapabilitiesForRun ::
  CapabilityRuntime ->
  AgentDecl ->
  Maybe ResolvedProfile ->
  Either Capability.CapabilityResolutionError ResolvedCapabilitySet
resolveCapabilitiesForRun = resolveRunCapabilities (const False)

resolveGovernedCapabilitiesForRun :: CapabilityRuntime -> AgentDecl -> Maybe ResolvedProfile -> Either Capability.CapabilityResolutionError ResolvedCapabilitySet
resolveGovernedCapabilitiesForRun runtime = resolveRunCapabilities (durableAdapterInstalled runtime.providers) runtime

requestsWorkspace :: AgentDecl -> Bool
requestsWorkspace decl = any ((`elem` ["workspace.edit", "workspace.exec", "workspace.git"]) . capabilityIdText) decl.capabilityOverlays

resolveRunCapabilities :: (CapabilityDescriptor -> Bool) -> CapabilityRuntime -> AgentDecl -> Maybe ResolvedProfile -> Either Capability.CapabilityResolutionError ResolvedCapabilitySet
resolveRunCapabilities installed CapabilityRuntime {catalog, authorize} decl@AgentDecl {behavior, delegates, identity} resolvedProfile
  | not (null (requestedOverlays decl)) && not (null delegates) =
      Left Capability.CapabilityBehaviorUnsupported {Capability.behaviorKind = "DelegatingSkill"}
  | otherwise =
      Capability.resolveGovernedCapabilityOverlays
        installed
        -- An agent whose workspace grant is at a pack site resolves that
        -- site's descriptors; every other agent the catalog unchanged.
        (Capability.capabilitiesForAgent decl.name catalog)
        authorize
        Capability.ResolutionSubject
          { Capability.principal = declared <$> identity,
            Capability.mode = Capability.Durable,
            Capability.behavior = behavior,
            Capability.profile = resolvedProfile
          }
        (requestedOverlays decl)
  where
    declared IdentityDecl {principal} = principal

runProfiledAgent ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  RunJob ->
  AgentDecl ->
  Maybe ResolvedProfile ->
  ResolvedCapabilitySet ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
runProfiledAgent deps reader job decl resolvedProfile resolvedOverlays = do
  selected <- runStep deps (StepName "resolve-execution-selection") do
    now <- liftIO getCurrentTime
    pure (resolveRunSelection deps job decl resolvedProfile now)
  case selected of
    Left refusal -> pure (Left (PermanentAgentRunFailure (selectionRefusalDetail deps job decl resolvedProfile Nothing refusal)))
    Right Nothing -> runWith ((.behaviorEnv) deps) (job & #executionPermissions .~ inheritedPermissions decl job)
    Right (Just selection)
      | durableSkill decl ->
          let permissions = case selection.source of
                Selection.DeclaredAlias -> Just selection.permittedAliases
                Selection.ProcessDefault -> inheritedPermissions decl job
           in runProfiledAgentWith deps reader deps.behaviorEnv (Just selection) resolvedProfile resolvedOverlays (job & #executionPermissions .~ permissions) decl
    Right (Just selection) -> do
      built <- liftIO (SelectionRuntime.buildExecutionEnv (selectionRuntime deps job resolvedProfile) selection)
      case built of
        Left refusal -> pure (Left (PermanentAgentRunFailure (selectionRefusalDetail deps job decl resolvedProfile (Just selection) refusal)))
        Right active ->
          let permissions = case selection.source of
                Selection.DeclaredAlias -> Just selection.permittedAliases
                Selection.ProcessDefault -> inheritedPermissions decl job
           in runWith active (job & #executionPermissions .~ permissions)
  where
    runWith active selectedJob = case behaviorEnvForProfile deps.flows decl resolvedProfile active of
      Left violation -> pure (Left (PermanentAgentRunFailure (renderProfileViolation violation)))
      Right constrained -> runProfiledAgentWith deps reader constrained Nothing resolvedProfile resolvedOverlays selectedJob decl

durableSkill :: AgentDecl -> Bool
durableSkill decl = case decl.behavior of
  Skill {} -> null decl.delegates && isNothing decl.routing
  CoordinatingSkill {} -> isNothing decl.routing
  _ -> False

resolveRunSelection :: AgentRunDeps -> RunJob -> AgentDecl -> Maybe ResolvedProfile -> UTCTime -> Either Selection.ExecutionSelectionFailure (Maybe Selection.ExecutionSelection)
resolveRunSelection deps job decl profile now
  | usesDefaultModel deps.flows decl = Just <$> Selection.resolveExecutionSelection (SelectionRuntime.assignmentIdFor (unWorkflowId (runJobWorkflowId job))) deps.decisions.catalog (Selection.defaultBinding deps.behaviorEnv.model deps.behaviorEnv.options) decl.execution job.executionRequest job.executionPermissions profile job.executionRootId now
  | isJust job.executionRequest = Left Selection.ExecutionBehaviorUnsupported
  | otherwise = Right Nothing

usesDefaultModel :: FlowPack.FlowRegistry -> AgentDecl -> Bool
usesDefaultModel flows decl = case decl.behavior of
  Skill {} -> null decl.delegates || isJust decl.routing
  CoordinatingSkill {} -> True
  Flow {name} -> maybe True (\entry -> defaultModelRequired entry.flow.definition.requiresDefaultModel) (FlowPack.lookupFlow flows name)
  _ -> isJust decl.routing

inheritedPermissions :: AgentDecl -> RunJob -> Maybe [DecisionContract.ModelAlias]
inheritedPermissions decl job =
  foldr
    intersect
    Nothing
    [ job.executionPermissions,
      job.executionRequest >>= (.permittedAliases),
      (.permittedAliases) <$> decl.execution
    ]
  where
    intersect Nothing current = current
    intersect (Just allowed) Nothing = Just allowed
    intersect (Just allowed) (Just current) = Just (filter (`elem` allowed) current)

selectionRefusalDetail :: AgentRunDeps -> RunJob -> AgentDecl -> Maybe ResolvedProfile -> Maybe Selection.ExecutionSelection -> Selection.ExecutionSelectionFailure -> Text
selectionRefusalDetail deps job decl profile selected refusal =
  boundedBehaviorDetail
    (Text.pack (show refusal) <> " model " <> model <> maybe "" (\p -> " profile " <> Text.pack (show (resolvedProfileView p).ref)) profile)
  where
    model = case selected of
      Just pinned -> providerCoordinateText pinned.descriptor.modelId
      Nothing -> case decl.execution of
        Nothing -> behaviorModelId deps.behaviorEnv
        Just permission ->
          let alias = fromMaybe permission.defaultAlias (job.executionRequest >>= (.alias))
           in maybe (DecisionContract.modelAliasText alias) (providerCoordinateText . (.modelId)) (find (\d -> d.alias == alias) (ModelCatalog.catalogDescriptors deps.decisions.catalog))

-- The queue executor and the future driver share these process-owned
-- dependencies. No live function or credential enters an execution snapshot.
executionRuntime :: AgentRunDeps -> Executor.ExecutionRuntime
executionRuntime deps =
  Executor.ExecutionRuntime
    { appEnv = deps.appEnv,
      replayAuthority = Directory.identityLifecycleAdmission (depsDirectory deps),
      authorize = authority,
      selectionRuntime = \snapshot ->
        SelectionRuntime.SelectionRuntime
          { catalog = deps.decisions.catalog,
            profile = snapshot.sanctionedProfile,
            providers = deps.decisions.providers,
            baseEnv = deps.behaviorEnv,
            runId = runCorrelationId (unWorkflowId snapshot.runId),
            authorize = authority snapshot,
            transact = SelectionRuntime.selectionTransaction deps.appEnv deps.deliveryPool
          },
      withTools = ExecutionTools.withExecutionTools deps.logger deps.actionAuthority deps.capabilities.providers (executionTools deps),
      timeoutSeconds = deps.runTimeout
    }
  where
    authority (snapshot :: Execution.ExecutionSnapshot) = do
      base <- SelectionRuntime.currentExecutionAuthority (Directory.identityLifecycleAdmission (depsDirectory deps) snapshot.identity) snapshot.sanctionedProfile deps.resolveRunProfile
      worker <- case base of
        Right () -> Objectives.authorizeWorkerExecution deps.appEnv deps.objectives snapshot
        _ -> pure base
      case worker of
        Right () -> AdaptiveAuthority.authorizeRun deps.appEnv (adaptiveRuntime deps) snapshot
        _ -> pure worker

-- Only the worker dispatch route can run a candidate.
executeAcceptedSummary :: AgentRunDeps -> AgentIdentity -> ExecutionAttempt.CandidateReference -> IO (Either Execution.ExecutionError Executor.ExecutorResult)
executeAcceptedSummary deps = Executor.executeCandidate (executionRuntime deps)

-- Typed decisions are queue work, never a long workflow step. This compatible
-- executor entry point keeps the original runtime constructor for other callers.
executeAcceptedOperation :: AgentRunDeps -> AgentIdentity -> ExecutionAttempt.JobReference -> IO (Either Execution.ExecutionError Executor.ExecutorResult)
executeAcceptedOperation deps identity reference =
  Executor.executeAcceptedAttemptWithDecision runTyped (executionRuntime deps) identity reference
  where
    runTyped snapshot work authorize = case deps.deliveryPool of
      Nothing -> pure (Left Execution.ExecutionStorageUnavailable)
      Just pool -> do
        let evidence = DecisionEvidence.postgresDecisionEvidenceStore pool
            runtime =
              DecisionRunner.DecisionRuntime
                { runtime = deps.behaviorEnv.runtime,
                  programs = deps.decisions.programs,
                  catalog = deps.decisions.catalog,
                  profile = snapshot.sanctionedProfile,
                  hooks = DecisionEvidence.decisionCallHooks evidence snapshot.sanctionedProfile,
                  providers = deps.decisions.providers,
                  timeoutMicros = either (error . show) id (DecisionContract.parseDecisionTimeout (max 1 (floor (durationTime deps.runTimeout * 1000000)))),
                  callLimit = either (error . show) id (DecisionLimits.mkCeiling 64)
                }
        case adaptiveRuntime deps of
          Nothing -> pure (Left (Execution.ExecutionPolicyRefused "adaptive decision authority is unavailable"))
          Just adaptive ->
            let fresh =
                  authorize >>= \case
                    Left err -> pure (Left err)
                    Right () -> AdaptiveAuthority.authorize adaptive snapshot work
             in DecisionExecution.executeDecisionWork evidence (const runtime) snapshot work fresh

-- New workflow families share the production owners and providers. Missing
-- services refuse admission; no fixture backend is installed implicitly.
adaptiveRuntime :: AgentRunDeps -> Maybe AdaptiveRuntime.Runtime
adaptiveRuntime deps = do
  objectives <- deps.objectives
  workers <- deps.coordination
  pool <- deps.deliveryPool
  timeout <- either (const Nothing) Just (DecisionContract.parseDecisionTimeout (max 1 (floor (durationTime deps.runTimeout * 1000000))))
  pure
    AdaptiveRuntime.Runtime
      { objectives,
        workers,
        execution = executionRuntime deps,
        decisions = deps.decisions,
        behavior = deps.behaviorEnv,
        evidence = DecisionEvidence.postgresDecisionEvidenceStore pool,
        routing = deps.routing,
        timeout,
        budget = deps.delegationBudget,
        beforeStep = deps.hooks.beforeStepBody,
        afterStep = deps.hooks.afterStepBody
      }

executionTools :: AgentRunDeps -> ExecutionTools.NativeToolFactory
-- Accepted execution bindings determine which coordination scope is reacquired.
executionTools deps = WorkerTools.appendNativeFactory (WorkerTools.appendNativeFactory (ExecutionTools.staticNativeTools deps.behaviorEnv.tools) (WorkerTools.coordinationTools deps.coordination deps.actionAuthority)) (ObjectiveTools.objectiveTools deps.objectives)

workerSessionRuntime :: AgentRunDeps -> WorkerSession.SessionRuntime
workerSessionRuntime deps = case deps.coordination of
  Just host -> host.services.sessions
  Nothing -> WorkerSession.SessionRuntime deps.appEnv deps.agents deps.directory (Directory.identityLifecycleAdmission deps.directory) Nothing Nothing

selectionRuntime :: AgentRunDeps -> RunJob -> Maybe ResolvedProfile -> SelectionRuntime.SelectionRuntime
selectionRuntime deps job profile =
  SelectionRuntime.SelectionRuntime
    { catalog = deps.decisions.catalog,
      profile,
      providers = deps.decisions.providers,
      baseEnv = deps.behaviorEnv,
      runId = runCorrelationId (jobIdempotencyKey job),
      authorize = SelectionRuntime.currentExecutionAuthority (Directory.identityLifecycleAdmission (depsDirectory deps) job.identity) profile deps.resolveRunProfile,
      transact = SelectionRuntime.selectionTransaction deps.appEnv deps.deliveryPool
    }

behaviorEnvForProfile ::
  FlowPack.FlowRegistry ->
  AgentDecl ->
  Maybe ResolvedProfile ->
  BehaviorEnv ->
  Either ProfileViolation BehaviorEnv
behaviorEnvForProfile _ AgentDecl {behavior = Skill {}} (Just resolvedProfile) =
  constrainBehaviorEnv resolvedProfile
behaviorEnvForProfile _ AgentDecl {behavior = CoordinatingSkill {}} (Just resolvedProfile) =
  constrainBehaviorEnv resolvedProfile
behaviorEnvForProfile flows AgentDecl {behavior = Flow {name}} (Just resolvedProfile) =
  case FlowPack.lookupFlow flows name of
    Just entry | not (defaultModelRequired entry.flow.definition.requiresDefaultModel) -> Right
    _ -> constrainBehaviorEnv resolvedProfile
behaviorEnvForProfile _ AgentDecl {routing = Just _} (Just resolvedProfile) =
  constrainBehaviorEnv resolvedProfile
behaviorEnvForProfile _ _decl _resolvedProfile = Right

runProfiledAgentWith ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  BehaviorEnv ->
  Maybe Selection.ExecutionSelection ->
  Maybe ResolvedProfile ->
  ResolvedCapabilitySet ->
  RunJob ->
  AgentDecl ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
runProfiledAgentWith deps reader activeBehaviorEnv durableSelection resolvedProfile resolvedOverlays job decl =
  case resolveAgentIdentity (job ^. #identity) of
    Left problem -> pure (Left (PermanentAgentRunFailure problem))
    Right recordedIdentity -> runResolved recordedIdentity
  where
    runResolved recordedIdentity = do
      withSpan' "trigger" (spanArgs Internal) \traceSpan -> do
        addAttribute traceSpan "agent.name" ((agentNameText ((.agentName) job)))
        addAttribute traceSpan "trigger.kind" (triggerKindText ((.trigger) decl))
        addAttribute traceSpan "run.idempotency_key" (jobIdempotencyKey job)
      approvalPolicyForRun <- runStep deps (StepName "resolve-approval-policy") (pure (depsApprovalPolicy deps))
      opened <- runStep deps (StepName "open-session") (requireStore (openSession deps recordedIdentity job decl))
      case opened of
        -- kioku refused to open the session. The same command will be refused on
        -- every replay, so there is nothing to retry and the run is over.
        StepRefused detail -> pure (Left (PermanentAgentRunFailure detail))
        StepProduced sid -> runSessionedAgent deps reader activeBehaviorEnv durableSelection resolvedProfile resolvedOverlays approvalPolicyForRun recordedIdentity job decl sid

-- | The rest of one agent run, once its kioku session is open.
data BehaviorCompletion = ProducedOutput !Value | StoppedPlaybook !Outcome.RunOutcome

runSessionedAgent ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  BehaviorEnv ->
  Maybe Selection.ExecutionSelection ->
  Maybe ResolvedProfile ->
  ResolvedCapabilitySet ->
  ApprovalPolicySnapshot ->
  ResolvedAgentIdentity ->
  RunJob ->
  AgentDecl ->
  SessionId ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
runSessionedAgent deps reader activeBehaviorEnv durableSelection resolvedProfile resolvedOverlays approvalPolicyForRun recordedIdentity job decl@AgentDecl {memory = MemoryPolicy {recallLimit = declaredRecallLimit}} sid = do
  prior <- runStep deps (StepName "recall") do
    runTransaction (Reporting.bindSession (SelectionRuntime.assignmentIdFor (unWorkflowId (runJobWorkflowId job))) (idText sid))
    (liftIO (recallAgentLearnings ((.appEnv) deps) ((.deliveryPool) deps) declaredRecallLimit recordedIdentity (recallQuery decl (behaviorKindText ((.behavior) decl)) ((.triggerPayload) job))))
  behaviorE <-
    withSpan' "behavior" (spanArgs Internal) \traceSpan -> do
      addAttribute traceSpan "agent.name" (agentDeclName decl)
      addAttribute traceSpan "behavior.kind" (behaviorKindText ((.behavior) decl))
      useObjectives <- Workflow.patch (Workflow.PatchId "shikigami-objective-tracking-v1")
      let requested = isJust job.objective || maybe False (\host -> ObjectiveStore.creationAllowed host.settings (Objective.RecordedAgent job.identity)) deps.objectives
          supported = case decl.behavior of Flow {} -> True; Playbook {} -> True; Skill {} -> isJust durableSelection; CoordinatingSkill {} -> isJust durableSelection; _ -> False
      if useObjectives && requested && not supported
        then pure (Left (PermanentAgentRunFailure "objective work requires durable Skill or Flow execution"))
        else case decl.behavior of
          Playbook {bundle, provider, access, model, effort} -> do
            enabled <- Workflow.patch Outcome.outcomePatch
            when enabled do
              _ <- runStep deps (StepName "outcome-contract") (pure Outcome.PlaybookContract)
              pure ()
            admitted <- runStep deps (StepName "playbook-admission") (liftIO (deps.hooks.loadPlaybook (runJobWorkflowId job) (Text.unpack bundle)))
            let agent = PlaybookAgent {provider, access, model, effort}
                publish outcome = runStep deps (StepName "run-outcome") (pure outcome)
            case admitted of
              Left problems | not enabled -> pure (Left (PermanentAgentRunFailure (Text.intercalate "; " problems)))
              Left _ -> Right . StoppedPlaybook <$> publish (Outcome.playbookOutcome (Just Outcome.Environment) Nothing 0 0)
              Right pinned -> do
                result <-
                  runFlowDefinition
                    deps
                    reader
                    activeBehaviorEnv
                    resolvedProfile
                    approvalPolicyForRun
                    recordedIdentity
                    sid
                    decl
                    job
                    Nothing
                    playbookDefinition
                    (\_ -> runPlaybookWithOutcome (if enabled then Just (\outcome -> runStep deps (StepName "run-outcome") (pure outcome)) else Nothing) agent pinned)
                pure case result of
                  Left reason -> Left (PermanentAgentRunFailure reason)
                  Right (Just outcome, _) | isJust outcome.stoppedBy -> Right (StoppedPlaybook outcome)
                  Right (_, output) -> Right (ProducedOutput output)
          Skill {path} | Just _ <- decl.validatedCommit -> do
            enabled <- Workflow.patch Outcome.outcomePatch
            case durableSelection of
              Just selection | enabled -> do
                _ <- runStep deps (StepName "outcome-contract") (pure Outcome.WorkspaceContract)
                first PermanentAgentRunFailure . fmap ProducedOutput <$> runDurableSkillStep deps resolvedProfile resolvedOverlays job decl sid prior selection path
              _ -> pure (Left (PermanentAgentRunFailure "validatedCommit requires a durable workspace Skill"))
          _ -> fmap (fmap ProducedOutput) do
            case decl.behavior of
              CoordinatingSkill {path}
                | Just selection <- durableSelection ->
                    first PermanentAgentRunFailure <$> runDurableSkillStep deps resolvedProfile resolvedOverlays job decl sid prior selection path
                | otherwise -> pure (Left (PermanentAgentRunFailure "coordinating Skills require compatible durable execution and no routing policy"))
              Skill {path}
                | Just selection <- durableSelection ->
                    first PermanentAgentRunFailure <$> runDurableSkillStep deps resolvedProfile resolvedOverlays job decl sid prior selection path
              Flow {} -> first PermanentAgentRunFailure <$> runBehaviorStep deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl job prior
              CodingAgent {} | Just requested <- codingAgentStepOf decl.behavior -> first PermanentAgentRunFailure <$> runCodingAgentBehavior job decl requested
              _
                | not (null ((.delegates) decl)) ->
                    first PermanentAgentRunFailure <$> runBehaviorStep deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl job prior
                | otherwise ->
                    first PermanentAgentRunFailure
                      <$> runStep
                        deps
                        (StepName "run-behavior-v2")
                        ( liftIO
                            ( runBehaviorAttemptWith
                                (durationTime (depsRunTimeout deps))
                                do
                                  acquired <-
                                    runBehaviorWithCapabilities
                                      (depsLogger deps)
                                      ((.actionAuthority) deps)
                                      ((.capabilities) deps)
                                      (capabilityScopeForRun job)
                                      resolvedOverlays
                                      activeBehaviorEnv
                                      decl
                                      BehaviorInput {payload = (.triggerPayload) job, recalled = prior}
                                  case acquired of
                                    Left runtimeError ->
                                      throwIO
                                        ( TransientBehaviorFailure
                                            (boundedBehaviorDetail (Text.pack (show runtimeError)))
                                        )
                                    Right behaviorResult -> pure behaviorResult
                            )
                        )
  case behaviorE of
    Left err -> finishRunFailure deps recordedIdentity decl sid err
    Right (StoppedPlaybook outcome) -> do
      let failureDecl = if outcome.stoppedBy == Just Outcome.Environment then decl & #memory . #recordPolicy .~ Never else decl
          reason = "playbook stopped" <> maybe "" (" at " <>) outcome.stoppingStep
      finishRunFailure deps recordedIdentity failureDecl sid (PermanentAgentRunFailure reason)
    Right (ProducedOutput output) -> finishSuccessfulRun deps (maybe (behaviorModelId activeBehaviorEnv) (\selection -> providerCoordinateText selection.descriptor.modelId) durableSelection) approvalPolicyForRun recordedIdentity job decl sid prior output

-- The new branch journals admission metadata and awaits a registered child.
-- The terminal body is a protected read; memory and sinks retain their existing
-- owners and step labels below.

-- | A @CodingAgent@ declaration is one keyed coding-agent child. A
-- completed run with exit 0 is the behavior's result; every other outcome is
-- the run's failure, and stays readable from the child either way.
runCodingAgentBehavior :: RunJob -> AgentDecl -> CodingAgent.CodingAgentStep -> Eff (Workflow : AppEffects) (Either Text Value)
runCodingAgentBehavior job decl requested = do
  outcome <- runCodingAgentChild decl.name job.identity (declarationCoordinate "behavior") requested job.triggerPayload job.repository decl.tools
  pure case outcome of
    CodingAgent.Completed CodingAgent.CompletedRun {exit = 0, finalMessage} -> Right (Aeson.object ["reply" .= finalMessage, "codingAgent" .= outcome])
    _ -> Left (CodingAgent.renderOutcome outcome)

runDurableSkillStep :: AgentRunDeps -> Maybe ResolvedProfile -> ResolvedCapabilitySet -> RunJob -> AgentDecl -> SessionId -> [MemoryRecord] -> Selection.ExecutionSelection -> DeclarationCoordinate "skill-path" -> Eff (Workflow : AppEffects) (Either Text Value)
runDurableSkillStep deps profile overlays job decl sid prior selection path = do
  useObjectives <- Workflow.patch (Workflow.PatchId "shikigami-objective-tracking-v1")
  let runtime = executionRuntime deps
      loadObjectives = case deps.objectives of
        Nothing | isNothing job.objective -> pure (Right Nothing)
        Nothing -> pure (Left (Execution.ExecutionPolicyRefused "objective authority is unavailable"))
        Just host -> Objectives.resolveExecutionScope host job decl sid selection >>= objectiveAdmission
      coordinating = case decl.behavior of CoordinatingSkill {} -> True; _ -> False
      factory = executionTools deps
      describe snapshot
        | coordinating && isNothing deps.coordination = pure (Left (Execution.ExecutionPolicyRefused "coordinating Skill authority is unavailable"))
        | otherwise = do
            menu <- ExecutionTools.describeExecutionTools deps.logger deps.actionAuthority deps.capabilities.providers factory snapshot
            pure do
              admitted <- menu
              when (coordinating && not (any (\binding -> binding.name == Execution.executionCoordinate "workers") admitted.toolBindings)) (Left (Execution.ExecutionPolicyRefused "coordinating Skill scope was not admitted"))
              pure admitted
      assignment =
        ExecutionStart.SkillAssignment
          { validatedCommit = decl.validatedCommit,
            runId = runJobWorkflowId job,
            agent = job.agentName,
            identity = job.identity,
            sessionId = sid,
            selection,
            sanctionedProfile = profile,
            capabilities = overlays,
            policy = Harness.skillPolicy Harness.DurableRun deps.harness decl.harness,
            skillDir = SkillDir (Text.unpack (declarationCoordinateText path)),
            input = pure (Right (ExecutionStart.SkillInput (BehaviorInput job.triggerPayload prior) []))
          }
  admitted <-
    if requestsWorkspace decl
      then
        runStep
          deps
          (StepName "admit-workspace-skill-execution")
          ( liftIO
              ( case deps.workspace of
                  Nothing -> pure (Left (Execution.ExecutionPolicyRefused "workspace host is unavailable"))
                  Just host -> if useObjectives then ExecutionStart.admitObjectiveWorkspaceSkillExecution (host.load assignment) loadObjectives runtime describe assignment else ExecutionStart.admitWorkspaceSkillExecution (host.load assignment) runtime describe assignment
              )
              >>= liftIO . executionResult
          )
      else runStep deps (StepName "admit-skill-execution") (liftIO ((if useObjectives then ExecutionStart.admitObjectiveSkillExecution loadObjectives runtime describe assignment else ExecutionStart.admitSkillExecution runtime describe assignment) >>= executionResult))
  case admitted of
    Left err -> pure (Left err)
    Right start -> do
      accepted <- ExecutionDriver.requestExecution runtime start
      let readResult = liftIO (ExecutionStart.readExecutionResult runtime job.identity accepted >>= executionResult)
      case decl.validatedCommit of
        Nothing -> readResult
        Just names -> do
          verdict <- liftIO (ExecutionStart.readExecutionVerdict runtime job.identity start accepted >>= executionResult)
          case verdict of
            Left err -> pure (Left err)
            Right Nothing -> readResult
            Right (Just decision) | map (.rule) decision.checks == names && (accepted.phase /= Execution.Succeeded || Validation.satisfied decision) -> do
              let expected = Outcome.workspaceOutcome (accepted.phase == Execution.Succeeded) decision
              recorded <- runStep deps (StepName "run-outcome") (pure expected)
              if recorded == expected then readResult else pure (Left "workspace verdict mismatch")
            _ -> pure (Left "workspace requirement mismatch")
  where
    executionResult :: Either Execution.ExecutionError a -> IO (Either Text a)
    executionResult = \case
      Left Execution.ExecutionStorageUnavailable -> throwIO (TransientBehaviorFailure "execution storage unavailable")
      Left Execution.ProjectionUnavailable -> throwIO (TransientBehaviorFailure "execution projection unavailable")
      Left Execution.ExecutionRevisionConflict -> throwIO (TransientBehaviorFailure "execution admission changed concurrently")
      Left Execution.ExecutionTaskFailed {} -> pure (Left "workspace completion requirements were not met")
      Left err -> pure (Left (boundedBehaviorDetail (Text.pack (show err))))
      Right value -> pure (Right value)

objectiveAdmission :: Either Objective.ObjectiveError a -> IO (Either Execution.ExecutionError a)
objectiveAdmission = \case
  Left Objective.ObjectiveUnavailable -> throwIO (TransientBehaviorFailure "objective authority unavailable")
  Left Objective.ObjectiveUnresolved -> throwIO (TransientBehaviorFailure "objective authority unresolved")
  Left err -> pure (Left (Execution.ExecutionPolicyRefused (Text.pack (show err))))
  Right value -> pure (Right value)

finishSuccessfulRun ::
  AgentRunDeps ->
  Text ->
  ApprovalPolicySnapshot ->
  ResolvedAgentIdentity ->
  RunJob ->
  AgentDecl ->
  SessionId ->
  [MemoryRecord] ->
  Value ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
finishSuccessfulRun deps selectedModelId approvalPolicyForRun recordedIdentity job decl sid prior output = do
  delivered <- deliverOutputs deps approvalPolicyForRun sid job decl output
  case delivered of
    Left err -> finishRunFailure deps recordedIdentity decl sid err
    Right () -> recordAndComplete deps selectedModelId recordedIdentity decl sid prior output

-- | Learn from the run and complete its session.
recordAndComplete ::
  AgentRunDeps ->
  Text ->
  ResolvedAgentIdentity ->
  AgentDecl ->
  SessionId ->
  [MemoryRecord] ->
  Value ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
recordAndComplete deps selectedModelId recordedIdentity decl sid prior output = do
  recorded <- runStep deps (StepName "record") (requireStore (recordLearning deps recordedIdentity decl sid output))
  case recorded of
    StepRefused detail -> pure (Left (PermanentAgentRunFailure detail))
    StepProduced mem -> do
      completed <- runStep deps (StepName "complete") (requireStore (completeSession deps selectedModelId recordedIdentity sid))
      pure case completed of
        StepRefused detail -> Left (PermanentAgentRunFailure detail)
        StepProduced () ->
          Right
            AgentRunResult
              { sessionId = sid,
                recalledPrior = prior,
                behaviorOutput = output,
                recordedMemId = mem
              }

-- | The run's outputs: resolved once and journaled (the declaration's own
-- list, else the composition's default), each approved when the run's policy
-- asks for it, then delivered by its adapter. An outbox adapter's outputs are
-- journaled and enqueued together in @dispatch-sinks@ and delivered later by
-- the publisher; an inline adapter's are authorized as 'EmitOutput' and
-- delivered in @deliver-outputs@. Each keeps its position in the resolved
-- list as its ordinal.
deliverOutputs ::
  AgentRunDeps ->
  ApprovalPolicySnapshot ->
  SessionId ->
  RunJob ->
  AgentDecl ->
  Value ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure ())
deliverOutputs deps policy sid job decl output = do
  resolved <- runStep deps (StepName "resolve-outputs") (pure (resolveOutputs deps.outputs decl.outputs))
  let listed = zip [0 :: Int ..] (resolvedOutputList resolved)
  approvals <- traverse approve listed
  case sequence approvals of
    Left err -> pure (Left err)
    Right approved -> do
      let kept = [entry | (entry, True) <- zip listed approved]
          routed = [(entry, (.route) <$> lookupAdapter deps.outputs decl'.kind) | entry@(_, decl') <- kept]
      case [decl' | ((_, decl'), Nothing) <- routed] of
        unregistered : _ -> pure (Left (PermanentAgentRunFailure ("output kind " <> kindOf unregistered <> " is not registered")))
        [] -> do
          let outboxed = [entry | (entry, Just (Output.DeliverByOutbox _)) <- routed]
              inline = [(entry, deliver) | (entry, Just (Output.DeliverInline deliver)) <- routed]
          sinkResults <-
            withSpan' "sink.dispatch" (spanArgs Producer) \traceSpan -> do
              addAttribute traceSpan "agent.name" (agentDeclName decl)
              addAttribute traceSpan "sink.count" (length outboxed)
              enqueueSinkIntents deps.outputs (depsDirectory deps) (depsGrants deps) ((.agentName) job) ((.identity) job) (runJobOccurredAt job) (activityFromJob job) outboxed sid output
          liftIO (traverse_ (logSinkResult (depsLogger deps) job) sinkResults)
          if null inline
            then pure (Right ())
            else do
              receipts <- runStep deps (StepName "deliver-outputs") (liftIO (traverse deliverInline inline))
              pure case [problem | Left problem <- receipts] of
                [] -> Right ()
                problem : _ -> Left (PermanentAgentRunFailure ("output delivery failed: " <> problem))
  where
    kindOf decl' = outputKindText decl'.kind
    approve (ordinal, decl')
      | not (requiresApprovalFor policy decl'.kind) = pure (Right True)
      | otherwise = do
          requested <-
            trySync
              ( ApprovalWorkflow.requestApproval
                  ("output-" <> kindOf decl' <> "-" <> Text.pack (show ordinal))
                  sid
                  ApprovalRequest
                    { prompt = "Deliver the " <> kindOf decl' <> " output of agent " <> agentNameText ((.agentName) job) <> "?",
                      context = output,
                      channel = approvalPolicyChannel policy
                    }
                  (approvalPolicyDeadline policy)
              )
          case requested of
            Left err ->
              case fromException err of
                Just (WorkflowChildFailed childName childId detail) ->
                  pure (Left (PermanentAgentRunFailure ("approval child " <> Text.pack (show childName) <> "/" <> Text.pack (show childId) <> " failed: " <> detail)))
                Nothing -> EffException.throwIO err
            Right (ApprovalWorkflow.ApprovalNotificationFailed detail) -> pure (Left (PermanentAgentRunFailure ("approval notification failed: " <> detail)))
            Right (ApprovalWorkflow.ApprovalResolved (Approved _)) -> pure (Right True)
            Right (ApprovalWorkflow.ApprovalResolved _) -> pure (Right False)
    deliverInline ((ordinal, decl'), deliver) = do
      let runId = runJobWorkflowId job
      decided <- case (identityText ((.identity) job), mkOutputTarget (unWorkflowId runId :| [Text.pack (show ordinal)])) of
        (Right principal, Right target) -> do
          let action = EmitOutput decl'.kind target
          fmap (action,) <$> deps.actionAuthority.decide (declarationCoordinate principal) action
        (Left problem, _) -> pure (Left (InvalidCoordinates problem))
        (_, Left problem) -> pure (Left (InvalidCoordinates problem))
      case decided of
        Left refusal -> pure (Left (kindOf decl' <> " was refused: " <> Text.pack (show refusal)))
        Right (action, _) -> do
          delivered <- deliver OutputDelivery {run = runId, agent = decl.name, ordinal, output = decl', result = output}
          -- The effect is recorded after it happened; the decision was
          -- recorded before. A delivered output whose entry cannot be
          -- written is reported, not delivered twice.
          for_ delivered \receipt ->
            appendRunEntry deps job (RunRecord.deliveredEntry "deliver-outputs" action receipt) >>= \case
              Right () -> pure ()
              Left problem -> Log.logError (depsLogger deps) "record.output_delivered_unrecorded" ["reason" .= problem, Log.runIdKey .= unWorkflowId runId]
          pure delivered

finishRunFailure ::
  AgentRunDeps ->
  ResolvedAgentIdentity ->
  AgentDecl ->
  SessionId ->
  AgentRunFailure ->
  Eff (Workflow : AppEffects) (Either AgentRunFailure AgentRunResult)
finishRunFailure deps recordedIdentity decl sid err = do
  failed <- runStep deps (StepName "fail-session") (requireStore (failSession deps recordedIdentity decl sid (agentRunFailureDetail err)))
  pure case failed of
    StepProduced () -> Left err
    -- The run failed either way; if the failure could not be recorded, say
    -- both things rather than only the half that reached a store.
    StepRefused detail ->
      Left
        ( PermanentAgentRunFailure
            (agentRunFailureDetail err <> " (and " <> detail <> ")")
        )

capabilityScopeForRun :: RunJob -> CapabilityScope
capabilityScopeForRun job =
  CapabilityScope
    { runId = WorkflowRun (runJobWorkflowId job),
      -- C13 always binds to the identity admitted for this concrete run. The
      -- manifest principal remains part of pure catalog admission, but it must
      -- never replace a verified Meibo run principal at an IO boundary.
      principal = declarationCoordinate (either (const "") id (identityText ((.identity) job))),
      mode = Capability.Durable
    }

-- | Acquire the exact revisions from a journaled resolution, derive one
-- callback-local behavior environment, run the behavior, and release every
-- lease before returning.
runBehaviorWithCapabilities ::
  Log.Logger ->
  Authority ->
  CapabilityRuntime ->
  CapabilityScope ->
  ResolvedCapabilitySet ->
  BehaviorEnv ->
  AgentDecl ->
  BehaviorInput ->
  IO (Either CapabilityRuntimeError (Either RunError Value))
runBehaviorWithCapabilities logger actionAuthority CapabilityRuntime {providers} scope resolvedOverlays baseEnv@BehaviorEnv {tools = baseTools} decl input =
  withCapabilityOverlays
    logger
    actionAuthority
    providers
    scope
    resolvedOverlays
    baseTools
    (\registry _active -> runBehavior (withCapabilityTools resolvedOverlays registry baseEnv) decl input)

resolveRequiredProfile ::
  AgentRunDeps ->
  AgentDecl ->
  IO (Either ProfileResolutionError (Maybe ResolvedProfile))
resolveRequiredProfile deps AgentDecl {sanctionedProfile} =
  case sanctionedProfile of
    Nothing -> pure (Right Nothing)
    Just ProfileRequirement {profileId, version} ->
      fmap Just
        <$> (.resolveRunProfile)
          deps
          profileId
          version

-- | A journaled step value that may record a refusal instead of a result.
--
-- Kioku answers a write on two layers, and they mean different things. The outer
-- @Either StoreError@ says whether the store could be reached at all; the inner
-- @Either SessionWriteError@ (or @MemoryWriteError@) says whether the store
-- accepted the command. A transport failure is retryable and is never journaled
-- — 'requireStore' rethrows it. A refusal is not retryable: the same command
-- built from the same job will be refused on every replay, so it belongs in the
-- journal as what that step actually answered.
--
-- Per [ADR 0011](docs\/adr\/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md)
-- an additive shape must leave the previous bytes untouched, so 'StepProduced'
-- encodes as the bare value exactly as these steps already wrote it, and only
-- 'StepRefused' introduces a key. That holds as long as @a@ never encodes as an
-- object carrying @stepRefused@; the three uses here encode as a string, a
-- string-or-null, and an empty array.
data StepResult a
  = StepProduced !a
  | StepRefused !Text
  deriving stock (Eq, Show, Functor)

instance (ToJSON a) => ToJSON (StepResult a) where
  toJSON = \case
    StepProduced value -> Aeson.toJSON value
    StepRefused detail -> Aeson.object [stepRefusedKey .= detail]

instance (FromJSON a) => FromJSON (StepResult a) where
  parseJSON value = case value of
    Aeson.Object fields
      | Just refusal <- KeyMap.lookup stepRefusedKey fields -> StepRefused <$> Aeson.parseJSON refusal
    _ -> StepProduced <$> Aeson.parseJSON value

stepRefusedKey :: Key
stepRefusedKey = "stepRefused"

-- | Classify one kioku write's two answers into the one journaled value.
kiokuWrite :: (Show e) => Text -> IO (Either StoreError (Either e a)) -> IO (Either StoreError (StepResult a))
kiokuWrite what written =
  written >>= \case
    Left storeError -> pure (Left storeError)
    Right (Left refusal) -> pure (Right (StepRefused (what <> " was refused: " <> Text.pack (show refusal))))
    Right (Right value) -> pure (Right (StepProduced value))

-- | Fail the run rather than journal a step that did not happen.
--
-- When the store cannot be reached nothing durable was written, so there is no
-- honest value to journal for that step. Rethrowing into the workflow driver's
-- 'Error' 'StoreError' — which 'runAgentRunWorkflow' already runs outside
-- 'runWorkflowWith' — surfaces the failure as its @Left storeError@, which the
-- run-job worker's outcome table already maps to a retry. The alternative,
-- discarding the result, is what let a run report success having opened no
-- session and persisted no memory.
requireStore :: (Error StoreError :> es) => Eff es (Either StoreError a) -> Eff es a
requireStore action = action >>= either throwError_ pure

runStep ::
  (Workflow :> es, IOE :> es, ToJSON a, FromJSON a) =>
  AgentRunDeps ->
  StepName ->
  Eff es a ->
  Eff es a
runStep deps stepName action =
  step stepName do
    liftIO ((.beforeStepBody) ((.hooks) deps) stepName)
    result <- action
    liftIO ((.afterStepBody) ((.hooks) deps) stepName)
    pure result

-- | Open the run's kioku session.
--
-- Neither of kioku's two answers is discarded any more. A run whose session was
-- never opened has no durable record to attach memories or a completion to, and
-- reporting success for it is a lie about what happened: an unreachable store
-- becomes the workflow driver's retryable store-error arm, and a refused command
-- becomes a journaled 'StepRefused' the caller turns into a permanent failure.
openSession :: (IOE :> es) => AgentRunDeps -> ResolvedAgentIdentity -> RunJob -> AgentDecl -> Eff es (Either StoreError (StepResult SessionId))
openSession deps recordedIdentity job decl = liftIO do
  startedAt' <- getCurrentTime
  sid <- genSessionId
  let sessionAgentId = resolvedIdentityText recordedIdentity
      focusTxt = behaviorKindText ((.behavior) decl)
      RunJob {parentSessionId = jobParentSessionId, delegationDepth = jobDelegationDepth} = job
  -- kioku answers with the session id it started, which is the one generated
  -- above; taking it from the answer keeps the step value the store's word.
  kiokuWrite "opening the run's kioku session" $
    Session.startWithContext
      (shikigamiWriteContext recordedIdentity)
      StartSessionData
        { sessionId = sid,
          memorySpaceId = shikigamiMemorySpace,
          actorPrincipal = agentActor recordedIdentity,
          ownerPrincipal = Nothing,
          agentId = sessionAgentId,
          focus = focusTxt,
          scope = agentScope recordedIdentity,
          subjectRef = Just (idText sid),
          previousSessionId = Nothing,
          parentSessionId = jobParentSessionId,
          delegationDepth = maybe 0 depthInt jobDelegationDepth,
          startedAt = startedAt'
        }
      & runKioku deps

-- | Run the declared behavior on the trigger payload and the memories the
-- @recall@ step returned.
--
-- @prior@ is the journaled result of @recall@, not a fresh fetch: a run resumed
-- after a crash replays the recorded list, so the behavior sees the same
-- memories the original attempt did. The step's name and result shape are
-- unchanged — only what the body is given.
runBehaviorStep ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  BehaviorEnv ->
  Maybe ResolvedProfile ->
  ApprovalPolicySnapshot ->
  ResolvedAgentIdentity ->
  SessionId ->
  AgentDecl ->
  RunJob ->
  [MemoryRecord] ->
  Eff (Workflow : AppEffects) (Either Text Value)
runBehaviorStep deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl@AgentDecl {behavior = currentBehavior} job@RunJob {triggerPayload} prior =
  case currentBehavior of
    Flow {name = flowName} -> runFlowBehavior deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl job flowName
    _
      | not (null ((.delegates) decl)) -> Right <$> runDeclaredSupervisor deps decl sid job
      | otherwise ->
          liftIO
            ( first (Text.pack . show)
                <$> runBehavior activeBehaviorEnv decl BehaviorInput {payload = triggerPayload, recalled = prior}
            )

runFlowBehavior ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  BehaviorEnv ->
  Maybe ResolvedProfile ->
  ApprovalPolicySnapshot ->
  ResolvedAgentIdentity ->
  SessionId ->
  AgentDecl ->
  RunJob ->
  DeclarationCoordinate "flow" ->
  Eff (Workflow : AppEffects) (Either Text Value)
runFlowBehavior deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl job flowName =
  case FlowPack.lookupFlow deps.flows flowName of
    Nothing -> pure (Left ("unknown flow " <> declarationCoordinateText flowName))
    Just entry -> do
      Log.logInfo deps.logger "flow.selected" ["agent" .= agentNameText decl.name, "flow" .= declarationCoordinateText flowName, "pack" .= FlowPack.flowPackNameText entry.pack, "run_id" .= runCorrelationId (jobIdempotencyKey job)]
      case entry.flow of
        FlowPack.PackFlow {definition, run} -> runFlowDefinition deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl job (Just entry.pack) definition run

playbookDefinition :: Flow.FlowDef
playbookDefinition =
  Flow.FlowDef
    { Flow.name = declarationCoordinate "playbook",
      Flow.lifecycle = Flow.LifecycleDiagram "flowchart LR\n Admit --> Steps --> Report" [],
      Flow.decisionSlots = [],
      Flow.requiresDefaultModel = DefaultModelOptional,
      Flow.decisionMode = Flow.StrictDecisions
    }

runFlowDefinition ::
  AgentRunDeps ->
  Maybe FlowEvidence.EvidenceReader ->
  BehaviorEnv ->
  Maybe ResolvedProfile ->
  ApprovalPolicySnapshot ->
  ResolvedAgentIdentity ->
  SessionId ->
  AgentDecl ->
  RunJob ->
  -- | The pack that owns the flow; 'Nothing' for a flow the kernel builds.
  Maybe FlowPack.FlowPackName ->
  Flow.FlowDef ->
  (forall es. (Flow.FlowEffects es, IOE :> es, Store :> es, Error StoreError :> es) => FlowPack.FlowRunContext -> Value -> Eff es a) ->
  Eff (Workflow : AppEffects) (Either Text a)
runFlowDefinition deps reader activeBehaviorEnv resolvedProfile approvalPolicyForRun recordedIdentity sid decl job owner flow runFlow = do
  (flowWorkflowName, childWorkflowId) <- currentWorkflow
  -- The read view a pack's interpreter is given. It is plain data built
  -- outside every step, so it adds nothing to the journal.
  let runContext =
        FlowPack.FlowRunContext
          { FlowPack.agent = decl,
            FlowPack.identity = recordedIdentity,
            FlowPack.session = sid,
            FlowPack.workflowName = flowWorkflowName,
            FlowPack.runId = childWorkflowId,
            FlowPack.occurredAt = runJobOccurredAt job,
            FlowPack.activity = activityFromJob job,
            FlowPack.executionRoot = job.executionRootId,
            FlowPack.directory = depsDirectory deps,
            FlowPack.declarations = deps.agents,
            FlowPack.requestIdentity = job.identity,
            FlowPack.parentRunId = job.parentRunWorkflowId,
            FlowPack.parentSession = job.parentSessionId,
            FlowPack.model = FlowPack.runModel activeBehaviorEnv,
            FlowPack.settings = deps.packSettings,
            FlowPack.app = deps.appEnv,
            FlowPack.grants = depsGrants deps,
            FlowPack.outputs = deps.outputs,
            FlowPack.metrics = maybe FlowPack.noPackMetrics deps.packMetrics owner,
            FlowPack.repositories = deps.workspaceCatalog,
            FlowPack.repositoryEvidence = reader,
            FlowPack.objectiveSettings = maybe Objective.defaultObjectiveSettings (.settings) deps.objectives
          }
  let coordinator = WorkerCapability.CoordinatorRun childWorkflowId job.identity sid job.executionRootId job.executionPermissions
  coordinationPolicy <- step (StepName "worker-coordination-policy") (liftIO (FlowWorkers.resolveCoordinationPolicy deps.coordination deps.actionAuthority coordinator))
  useObjectives <- Workflow.patch (Workflow.PatchId "shikigami-objective-tracking-v1")
  objectivePolicy <-
    if useObjectives
      then step (StepName "objectives-policy") do
        (nativeName, nativeRun) <- currentWorkflow
        generation <- Workflow.currentRunGeneration
        liftIO case deps.objectives of
          Nothing | isNothing job.objective -> pure (Right Nothing)
          Nothing -> pure (Left Objective.ObjectiveDenied)
          Just host ->
            Objectives.resolveFlowScope host nativeName nativeRun (toInteger generation) job sid (either (const Nothing) id coordinationPolicy) >>= \case
              Left Objective.ObjectiveUnavailable -> throwIO (TransientBehaviorFailure "objective authority unavailable")
              value -> pure value
      else pure (Right Nothing)
  let inventory = Flow.flowDecisionSlotsFor decl flow
      decisionTimeout = DecisionContract.parseDecisionTimeout (floor (durationTime (depsRunTimeout deps) * 1000000))
      decisionInterpreter action
        | null inventory = FlowDecision.runDecisionDisabled action
        | Left refusal <- decisionTimeout = EffException.throwIO (DecisionAbort (DecisionContract.decisionFailure DecisionContract.InvalidSlot refusal))
        | Just pool <- (.deliveryPool) deps,
          Right timeout <- decisionTimeout =
            (case flow.decisionMode of Flow.AdvisoryDecisions -> FlowDecision.runDecisionAdvisory; Flow.StrictDecisions -> FlowDecision.runDecision)
              FlowDecision.DecisionEnv
                { agent = decl,
                  inventory = inventory,
                  services = (.decisions) deps,
                  runtime = activeBehaviorEnv.runtime,
                  profile = resolvedProfile,
                  evidence = DecisionEvidence.postgresDecisionEvidenceStore pool,
                  routing = depsRouting deps,
                  timeoutMicros = timeout,
                  root = job.executionRootId,
                  beforeStep = ((.hooks) deps).beforeStepBody,
                  afterStep = ((.hooks) deps).afterStepBody
                }
              action
        | otherwise = FlowDecision.runDecisionDisabled action
  attempted <-
    trySync
      ( FlowCapability.runActivity (activityFromJob job)
          . FlowCapability.runMemory memoryEnv
          . FlowCapability.runSink sinkEnv
          . FlowDelegate.runDelegate delegateEnv
          . FlowCodingAgent.runCodingAgent FlowCodingAgent.CodingAgentEnv {agent = decl.name, identity = job.identity, repository = job.repository, tools = decl.tools}
          . FlowDeclaredTool.runDeclaredToolCapability FlowDeclaredTool.DeclaredToolEnv {agent = decl.name, identity = job.identity, tools = decl.tools, repository = job.repository}
          . FlowWorkers.runWorkers deps.coordination deps.actionAuthority coordinator coordinationPolicy
          . Adaptive.runAdaptiveDelivery (adaptiveRuntime deps) coordinator resolvedProfile (Harness.narrowHarnessPolicy deps.harness decl.harness)
          . FlowObjectives.runObjectives deps.objectives objectivePolicy
          . FlowRouting.runRouting routingEnv
          . decisionInterpreter
          . acknowledgementInterpreter
          $ runFlow runContext ((.triggerPayload) job)
      )
  when (not (null inventory)) do
    forM_ ((.deliveryPool) deps) \pool -> do
      finalized <- liftIO (DecisionEvidence.finalizeDecisionReport (DecisionEvidence.postgresDecisionEvidenceStore pool) (runCorrelationId (jobIdempotencyKey job)))
      either (EffException.throwIO . DecisionAbort) (const (pure ())) finalized
  case attempted of
    Left err | Just (FlowEvidence.EvidenceAbort refusal) <- fromException err -> pure (Left (Evidence.refusalCode refusal))
    Left err | Just (DecisionAbort failure) <- fromException err -> pure (Left (renderDecisionFailure failure))
    Left err ->
      case fromException err of
        Just (ApprovalAcknowledgementFailed detail) -> pure (Left detail)
        Nothing -> EffException.throwIO err
    Right output -> pure (Right output)
  where
    acknowledgementInterpreter =
      runAcknowledgementWithChild
        sid
        (approvalPolicyChannel approvalPolicyForRun)
        (approvalPolicyDeadline approvalPolicyForRun)
    memoryEnv =
      FlowCapability.MemoryEnv
        { FlowCapability.appEnv = (.appEnv) deps,
          FlowCapability.agent = decl,
          FlowCapability.identity = recordedIdentity,
          FlowCapability.aliasPool = (.deliveryPool) deps,
          FlowCapability.sessionId = Just sid
        }
    delegateEnv =
      FlowDelegate.DelegateEnv
        { FlowDelegate.agent = decl,
          FlowDelegate.context = delegateContext deps decl sid job,
          FlowDelegate.agents = (.agents) deps,
          FlowDelegate.directory = depsDirectory deps
        }
    routingEnv =
      FlowRouting.RoutingEnv
        { FlowRouting.agent = decl,
          FlowRouting.sessionId = sid,
          FlowRouting.behaviorEnv = activeBehaviorEnv,
          FlowRouting.runtime = depsRouting deps
        }
    sinkEnv =
      FlowCapability.SinkEnv
        { FlowCapability.onBatchCommitted = deps.hooks.afterStepBody,
          FlowCapability.agent = (.agentName) job,
          FlowCapability.runId = sid,
          FlowCapability.occurredAt = Just (runJobOccurredAt job),
          FlowCapability.activity = Just (activityFromJob job),
          FlowCapability.outputs = deps.outputs,
          FlowCapability.grants = depsGrants deps,
          FlowCapability.directory = depsDirectory deps,
          FlowCapability.identity = (.identity) job
        }

activityFromJob :: RunJob -> Activity.ActivityEnvelope
activityFromJob job@RunJob {triggerPayload} =
  case Aeson.fromJSON triggerPayload of
    Aeson.Success activity -> activity
    Aeson.Error _ -> syntheticActivityFromJob job

syntheticActivityFromJob :: RunJob -> Activity.ActivityEnvelope
syntheticActivityFromJob RunJob {agentName, occurredAt, triggerPayload, idempotencyKey} =
  Activity.ActivityEnvelope
    { Activity.activityId = Activity.activityCoordinate (runKeyText idempotencyKey),
      Activity.occurredAt = Activity.activityCoordinate (Text.pack (iso8601Show occurredAt)),
      Activity.source = Activity.activityCoordinate "shinzui/shikigami",
      Activity.actor = Activity.Actor {Activity.kind = Activity.ServiceActor, Activity.id = Activity.activityCoordinate (agentNameText agentName), Activity.session = Nothing},
      Activity.subject = Activity.Subject {Activity.kind = Activity.activityCoordinate "run", Activity.subjectId = Activity.activityCoordinate (runKeyText idempotencyKey)},
      Activity.verb = Activity.activityCoordinate "run.triggered",
      Activity.payload = triggerPayload,
      Activity.contextRefs = [],
      Activity.idempotencyKey = Activity.activityCoordinate (runKeyText idempotencyKey)
    }

runDeclaredSupervisor ::
  (Workflow :> es, Store :> es, IOE :> es) =>
  AgentRunDeps ->
  AgentDecl ->
  SessionId ->
  RunJob ->
  Eff es Value
runDeclaredSupervisor deps decl@AgentDecl {delegates = delegateTargets} currentSession job@RunJob {triggerPayload} = do
  let ctx = delegateContext deps decl currentSession job
      delegationKey ordinal = declarationCoordinate ("delegate-" <> Text.pack (show ordinal))
      resultLabel target = let raw = agentNameText target in fromMaybe raw (Text.stripSuffix "-researcher" raw)
      childPayload target =
        Aeson.object
          [ (.=) "role" (resultLabel target),
            (.=) "input" triggerPayload
          ]
  childHandles <-
    traverse
      (\(ordinal, target) -> delegate ((.agents) deps) (depsDirectory deps) decl ctx (delegationKey ordinal) target (childPayload target))
      (zip [(0 :: Int) ..] delegateTargets)
  findings <- awaitAllDelegated childHandles
  pure
    ( Aeson.object
        ( (.=) "summary" (agentDeclName decl <> " synthesized delegated findings")
            : zipWith
              (\target finding -> (.=) (Key.fromText (resultLabel target)) (either Aeson.String id finding))
              delegateTargets
              findings
        )
    )

delegateContext :: AgentRunDeps -> AgentDecl -> SessionId -> RunJob -> DelegateCtx
delegateContext deps decl currentSession RunJob {agentName, identity, parentSessionId, parentRunWorkflowId, delegationDepth, lineage, delegationBudgetId, executionRootId, executionPermissions} =
  DelegateCtx
    { depth = fromMaybe initialDepth delegationDepth,
      identity,
      sessionId = Just currentSession,
      parentSessionId,
      parentRunWorkflowId,
      lineage = if null lineage then [agentName] else lineage,
      delegationBudgetId,
      executionRootId,
      executionPermissions,
      budgetLimit = fromMaybe (depsDelegationBudget deps) (declDelegationBudget decl)
    }

-- | Mark the run's session failed, after one best-effort learning write.
--
-- The two writes are deliberately different in kind. Marking the session failed
-- is truth-bearing: a run that reports a failure it never recorded leaves a
-- session open forever and tells nobody. The learning write above it is the one
-- genuinely optional write on this path — the run has already failed, and losing
-- a note about /why/ does not make the recorded outcome wrong — so it is named
-- for what it is and says so when it fails rather than vanishing.
failSession :: (IOE :> es) => AgentRunDeps -> ResolvedAgentIdentity -> AgentDecl -> SessionId -> Text -> Eff es (Either StoreError (StepResult ()))
failSession deps recordedIdentity decl@AgentDecl {memory = MemoryPolicy {recordPolicy}} sid err = liftIO do
  when (recordPolicy == Always) $
    recordFailureLearningBestEffort deps recordedIdentity decl sid err
  failedAt' <- getCurrentTime
  kiokuWrite "marking the run's kioku session failed" $
    (fmap . fmap) void $
      Session.failSessionWithContext
        (shikigamiWriteContext recordedIdentity)
        FailSessionData
          { sessionId = sid,
            memorySpaceId = shikigamiMemorySpace,
            actorPrincipal = agentActor recordedIdentity,
            failedAt = failedAt',
            errorMessage = err
          }
        & runKioku deps

-- | Write the "why did this run fail" learning, and carry on if the store will
-- not take it.
--
-- Named @BestEffort@ because that is the whole contract: the caller is already
-- on the failure path and must still mark the session failed, so this write may
-- not decide the run's outcome. What it may not do is disappear, which is what
-- the discarded result before it did.
recordFailureLearningBestEffort :: AgentRunDeps -> ResolvedAgentIdentity -> AgentDecl -> SessionId -> Text -> IO ()
recordFailureLearningBestEffort deps recordedIdentity decl sid err = do
  recorded <-
    recordMemory
      deps
      recordedIdentity
      decl
      sid
      ("run failed: " <> err)
      (Set.fromList ["agent-run", "failure"])
  case recorded of
    Right (StepProduced _) -> pure ()
    Right (StepRefused detail) -> bestEffortFailed detail
    Left storeError -> bestEffortFailed (Text.pack (show storeError))
  where
    bestEffortFailed detail =
      Log.logError
        (depsLogger deps)
        "agent.memory.best_effort_failed"
        [ "agent" .= agentDeclName decl,
          "write" .= ("failure_learning" :: Text),
          "error" .= detail
        ]

publishSinkIntent :: (IOE :> es) => AgentRunDeps -> OutboxRow -> Eff es PublishOutcome
publishSinkIntent AgentRunDeps {appEnv = depsAppEnv, outputs = registry, logger = intentLogger, grants = rawIntentGrants, actionAuthority, directory = intentDirectory, deliveryPool} row =
  let OutboxRow {event = integrationEvent} = row
   in case decodeSinkIntentEvent integrationEvent of
        Left err -> pure (PublishFailed (Text.pack (show err)))
        Right intent@SinkIntent {agent, identity = recordedIdentity, runId, run, ordinal, occurredAt, output, address, result} -> liftIO do
          let messageId = Integration.messageId integrationEvent
              kind = output.kind
              -- The publish-time decision and the delivery belong to the run
              -- that enqueued the output (plan 135, M6); an intent from
              -- before the run was recorded on it stays run-less.
              runAuthority = maybe actionAuthority (\enqueuing -> scopeToRun (Just enqueuing) agent actionAuthority) run
              publish =
                Otel.inSpan' (depsAppEnv.tracer) "sink.publish" (spanArgs Consumer) \traceSpan -> do
                  Otel.addAttribute traceSpan "sink.kind" (Otel.toAttribute (outputKindText kind))
                  currentTraceContext <- traceContextFromCurrentSpan
                  admittedIdentity <- case recordedIdentity of
                    UnresolvedLegacyIdentity ->
                      Directory.identityAdmission intentDirectory Nothing agent
                    _ -> pure (Right recordedIdentity)
                  let delivery =
                        OutboxDelivery
                          { identity = either (const recordedIdentity) id admittedIdentity,
                            agent,
                            runId,
                            ordinal,
                            occurredAt,
                            kind,
                            config = output.config,
                            address,
                            result,
                            traceHeaders = maybe [] TraceContext.traceHeaders currentTraceContext,
                            receipts = (\pool -> deliveryGuard pool messageId kind intent) <$> deliveryPool,
                            logger = intentLogger
                          }
                      send = case (admittedIdentity, lookupAdapter registry kind >>= Output.outboxRouteOf) of
                        (Left reason, _) -> pure (SinkResult kind (SkippedLifecycle reason))
                        -- Retryable: a publisher composed with the adapter
                        -- can still deliver it.
                        (_, Nothing) -> pure (SinkResult kind (Failed ("output kind " <> outputKindText kind <> " is not registered with this publisher")))
                        (Right _, Just route) -> do
                          sent <- dispatchOutbox intentDirectory (withAuthority runAuthority rawIntentGrants) route delivery
                          noteDelivered intentLogger runAuthority messageId route delivery run sent
                          pure sent
                  case deliveryPool of
                    Nothing -> publishUntracked <$> send
                    Just pool -> publishTracked intentLogger pool messageId kind intent send
          case Integration.traceContext integrationEvent of
            Nothing -> publish
            Just storedContext -> do
              (continued, result) <- TraceContext.withRemoteTraceContext storedContext publish
              unless continued $
                Log.logWarn
                  intentLogger
                  "sink.trace_context.invalid"
                  ["outbox_message_id" .= messageId]
              pure result

-- | Record the effect of an output the publisher delivered for a run, after
-- the delivery: @output.delivered@ in step @outbox-publish@, keyed by the
-- outbox message, naming the action the authority allowed at publish. A
-- delivery whose entry cannot be written is reported, never sent again.
noteDelivered :: Log.Logger -> Authority -> Text -> OutboxRoute -> OutboxDelivery -> Maybe WorkflowId -> SinkResult -> IO ()
noteDelivered logger runAuthority messageId route delivery run sent = case (run, sent.outcome) of
  (Just _, Delivered downstream) ->
    case (identityText delivery.identity, mkOutputTarget =<< route.target delivery.config delivery.address) of
      (Right principal, Right target) -> do
        let receipt = Output.OutputReceipt {kind = outputKindText delivery.kind, location = declarationCoordinateText downstream, detail = ""}
        noted <- case RunRecord.publishedEntry messageId (EmitOutput delivery.kind target) receipt of
          Left problem -> pure (Left (recordErrorText problem))
          Right entry -> first recordErrorText <$> recordRunEntry runAuthority (declarationCoordinate principal) entry
        either (\problem -> Log.logError logger "record.output_delivered_unrecorded" ["reason" .= problem, "outbox_message_id" .= messageId]) pure noted
      _ -> Log.logError logger "record.output_delivered_unrecorded" ["reason" .= ("the delivery has no principal or target" :: Text), "outbox_message_id" .= messageId]
  _ -> pure ()

publishUntracked :: SinkResult -> PublishOutcome
publishUntracked result = case (.outcome) result of
  Failed err -> PublishFailed err
  AuthorizationFailed err -> PublishFailed err
  PermanentFailure err -> either PublishFailed id (permanentPublishOutcome err)
  Enqueued detail -> PublishFailed ("dispatcher returned enqueue-only outcome during publish: " <> declarationCoordinateText detail)
  _ -> PublishSucceeded

-- | Build the terminal Keiro verdict for a transport-classified permanent
-- failure. Keiro keeps rejection values abstract so every caller passes the
-- bounded audit contract through its smart constructor.
permanentPublishOutcome :: Text -> Either Text PublishOutcome
permanentPublishOutcome detail =
  first
    (("invalid terminal sink rejection: " <>) . Text.pack . show)
    (PublishRejected <$> mkPublishRejection "sink.permanent-failure" (Just detail))

publishTracked :: Log.Logger -> Pool -> Text -> OutputKind -> SinkIntent -> IO SinkResult -> IO PublishOutcome
publishTracked logger pool messageId kind intent send = do
  existing <- Delivery.lookupDeliveryFor pool (deliveryContextFor messageId kind intent) (Delivery.deliveryReceiptKey messageId)
  case existing of
    Left err -> do
      logReceiptError logger "sink.delivery.lookup_failed" messageId kind err
      pure (PublishFailed ("delivery receipt lookup failed: " <> err))
    Right (Just Delivery.DeliveryReceipt {Delivery.status = Delivery.Delivered}) -> do
      Log.logInfo
        logger
        "sink.delivery.skipped"
        [ "outbox_message_id" .= messageId,
          "sink_kind" .= outputKindText kind,
          "reason" .= ("proven-delivered" :: Text)
        ]
      pure PublishSucceeded
    Right _ -> do
      attempting <- recordReceipt Delivery.Attempting Nothing
      case attempting of
        Left err -> do
          logReceiptError logger "sink.delivery.attempt_refused" messageId kind err
          pure (PublishFailed ("delivery receipt attempt write failed: " <> err))
        Right () -> do
          result <- send
          finish result
  where
    recordReceipt receiptStatus receiptDetail = do
      now <- getCurrentTime
      Delivery.recordDelivery pool (deliveryReceiptFor messageId kind receiptStatus receiptDetail now intent)

    finish result = case (.outcome) result of
      Delivered downstreamId -> do
        recordReceipt Delivery.Delivered (Just (declarationCoordinateText downstreamId)) >>= \case
          Right () -> pure PublishSucceeded
          Left err -> do
            unknownResult <- recordReceipt Delivery.Unknown (Just ("downstream acknowledged, receipt commit failed: " <> err))
            Log.logError
              logger
              "sink.delivery.unknown"
              [ "outbox_message_id" .= messageId,
                "sink_kind" .= outputKindText kind,
                "downstream_id" .= downstreamId,
                "receipt_error" .= err,
                "unknown_write" .= either id (const ("recorded" :: Text)) unknownResult
              ]
            -- A retry here would knowingly repeat an acknowledged downstream
            -- effect. Keiro may publish the outbox row; the critical unknown
            -- event is the operator-visible repair target.
            pure PublishSucceeded
      Failed err -> recordRetryableFailure err
      AuthorizationFailed err -> recordRetryableFailure err
      PermanentFailure err ->
        case permanentPublishOutcome err of
          Left rejectionError -> recordRetryableFailure (rejectionError <> "; sink failure: " <> err)
          Right rejected -> do
            recorded <- recordReceipt Delivery.Dead (Just err)
            case recorded of
              Left receiptError -> do
                logReceiptError logger "sink.delivery.dead_write_failed" messageId kind receiptError
                pure (PublishFailed ("terminal delivery receipt write failed: " <> receiptError))
              Right () -> pure rejected
      Enqueued detail -> recordRetryableFailure ("dispatcher returned enqueue-only outcome during publish: " <> declarationCoordinateText detail)
      DeniedOutcome reason -> recordTerminalNonSend ("permission denied at publish: " <> reason)
      SkippedLifecycle reason -> recordTerminalNonSend ("lifecycle skipped at publish: " <> reason)
      Stubbed -> recordTerminalNonSend "deprecated stubbed sink outcome"

    recordRetryableFailure err = do
      recordReceipt Delivery.Failed (Just err) >>= reportReceiptWrite "sink.delivery.failed_write_failed"
      pure (PublishFailed err)

    recordTerminalNonSend reason = do
      recorded <- recordReceipt Delivery.Dead (Just reason)
      case recorded of
        Left err -> do
          logReceiptError logger "sink.delivery.terminal_write_failed" messageId kind err
          pure (PublishFailed ("terminal non-send receipt write failed: " <> err))
        Right () -> pure PublishSucceeded

    reportReceiptWrite eventName = \case
      Right () -> pure ()
      Left err -> logReceiptError logger eventName messageId kind err

logReceiptError :: Log.Logger -> Text -> Text -> OutputKind -> Text -> IO ()
logReceiptError logger eventName messageId kind err =
  Log.logError
    logger
    eventName
    [ "outbox_message_id" .= messageId,
      "sink_kind" .= outputKindText kind,
      "error" .= err
    ]

deliveryGuard :: Pool -> Text -> OutputKind -> SinkIntent -> DeliveryGuard
deliveryGuard pool messageId kind intent =
  DeliveryGuard
    { lookupReceipt = \substep -> do
        lookedUp <- Delivery.lookupDeliveryFor pool (deliveryContextFor messageId kind intent) (Delivery.subReceiptKey messageId (declarationCoordinateText substep))
        case lookedUp of
          Left err -> receiptIoError "lookup" err
          Right (Just Delivery.DeliveryReceipt {Delivery.status = Delivery.ConversationStarted, Delivery.detail = Just (Delivery.DownstreamReference recorded)}) -> pure (Just (declarationCoordinate (declarationCoordinateText recorded)))
          Right Nothing -> pure Nothing
          Right (Just _) -> receiptIoError "lookup" "inconsistent retained conversation receipt",
      recordReceipt = \substep recorded -> do
        now <- getCurrentTime
        let receipt =
              deliveryReceiptForKey
                (Delivery.subReceiptKey messageId (declarationCoordinateText substep))
                messageId
                kind
                Delivery.ConversationStarted
                (Just (declarationCoordinateText recorded))
                now
                intent
        Delivery.recordDelivery pool receipt >>= \case
          Left err -> receiptIoError "write" err
          Right () -> pure ()
    }
  where
    receiptIoError operation err =
      ioError (userError (Text.unpack ("delivery sub-receipt " <> operation <> " failed: " <> err)))

-- | Repair the receipt side after Keiro has durably accepted a successful
-- publication outcome. Ordinarily 'publishTracked' already wrote 'Delivered' or
-- 'Dead'. The only expected gap is a downstream acknowledgement followed by a
-- database failure; this second pass materializes the uncertainty once the
-- outbox transaction proves the row itself reached a terminal state.
reconcilePublishedSinkIntent :: AgentRunDeps -> OutboxRow -> IO ()
reconcilePublishedSinkIntent AgentRunDeps {deliveryPool = Nothing} _ = pure ()
reconcilePublishedSinkIntent AgentRunDeps {deliveryPool = Just pool, logger} row = do
  let OutboxRow {event = integrationEvent} = row
      messageId = Integration.messageId integrationEvent
  case decodeSinkIntentEvent integrationEvent of
    Left err ->
      Log.logError
        logger
        "sink.delivery.reconciliation_decode_failed"
        [ "outbox_message_id" .= messageId,
          "error" .= Text.pack (show err)
        ]
    Right intent@SinkIntent {output} -> do
      let kind = output.kind
      Delivery.lookupDeliveryFor pool (deliveryContextFor messageId kind intent) (Delivery.deliveryReceiptKey messageId) >>= \case
        Left err -> logReceiptError logger "sink.delivery.reconciliation_lookup_failed" messageId kind err
        Right (Just Delivery.DeliveryReceipt {Delivery.status = receiptStatus})
          | receiptStatus `elem` [Delivery.Delivered, Delivery.Dead, Delivery.Unknown] -> pure ()
        Right _ -> do
          now <- getCurrentTime
          let detail = Just "outbox published without a terminal delivery receipt"
          Delivery.recordDelivery pool (deliveryReceiptFor messageId kind Delivery.Unknown detail now intent) >>= \case
            Left err -> logReceiptError logger "sink.delivery.reconciliation_write_failed" messageId kind err
            Right () ->
              Log.logError
                logger
                "sink.delivery.reconciled_unknown"
                [ "outbox_message_id" .= messageId,
                  "sink_kind" .= outputKindText kind
                ]

-- | Record the run's learning, if the declared policy asks for one.
--
-- A declaration that says @recordPolicy = Always@ and a run that reports success
-- having persisted nothing disagree about what the agent did. The store result
-- is therefore returned, not discarded; 'requireStore' at the call site fails the
-- run instead.
recordLearning :: (IOE :> es) => AgentRunDeps -> ResolvedAgentIdentity -> AgentDecl -> SessionId -> Value -> Eff es (Either StoreError (StepResult (Maybe MemoryId)))
recordLearning deps recordedIdentity decl@AgentDecl {memory = MemoryPolicy {recordPolicy}} sid output = liftIO do
  case recordPolicy of
    Never -> pure (Right (StepProduced Nothing))
    -- A playbook that stopped before it could attempt a step (a missing
    -- helper, a ceiling refusal, a prompt over the limit) learned nothing
    -- about the repository; recording it would be recalled by later runs as
    -- a lesson (FRIC-104). The step's result type is unchanged.
    _ | stoppedByEnvironment output -> pure (Right (StepProduced Nothing))
    OnSuccess -> recordedJust
    Always -> recordedJust
  where
    recordedJust = (fmap . fmap) (fmap Just) recordSuccess

    recordSuccess =
      recordMemory
        deps
        recordedIdentity
        decl
        sid
        (renderLearning output)
        (Set.fromList ["agent-run", behaviorKindText ((.behavior) decl)])

recordMemory :: AgentRunDeps -> ResolvedAgentIdentity -> AgentDecl -> SessionId -> Text -> Set.Set Text -> IO (Either StoreError (StepResult MemoryId))
recordMemory deps recordedIdentity decl sid content' tags' = do
  -- There is one automatic outcome learning per durable session. Kioku
  -- accepts a replay of the same payload under its original id and rejects
  -- a conflicting write. The session was journaled before this step began.
  let mid =
        KindID.decorateKindID $
          UUID.V5.generateNamed UUID.V5.namespaceURL $
            ByteString.unpack (TextEncoding.encodeUtf8 ("shikigami:run-learning:" <> idText sid))
  recordedAt' <- getCurrentTime
  kiokuWrite "recording the run's learning" $
    Memory.recordWithContext
      (shikigamiWriteContext recordedIdentity)
      RecordMemoryData
        { memoryId = mid,
          memorySpaceId = shikigamiMemorySpace,
          actorPrincipal = agentActor recordedIdentity,
          ownerPrincipal = Nothing,
          agentId = agentDeclName decl,
          sessionId = Just sid,
          scope = agentScope recordedIdentity,
          memoryType = MemoryPattern,
          content = content',
          priority = 100,
          confidence = MediumConfidence,
          tags = tags',
          supersedes = Nothing,
          recordedAt = recordedAt'
        }
      & runKioku deps

-- | Close the kioku session, recording which model produced its output.
--
-- @modelUsed@ is the durable answer to \"was this a real run?\". A stub run
-- records @stub-v1@ and a real one records the upstream model id, so a session
-- read back weeks later says what answered it — which the startup log, belonging
-- to a process that has since restarted, cannot.
--
-- This changes what the @complete@ step body writes, not the journal: the step
-- name and its recorded result shape are untouched, so a workflow parked before
-- this change still replays.
completeSession :: (IOE :> es) => AgentRunDeps -> Text -> ResolvedAgentIdentity -> SessionId -> Eff es (Either StoreError (StepResult ()))
completeSession deps selectedModelId recordedIdentity sid = liftIO do
  completedAt' <- getCurrentTime
  kiokuWrite "completing the run's kioku session" $
    (fmap . fmap) void $
      Session.completeWithContext
        (shikigamiWriteContext recordedIdentity)
        CompleteSessionData
          { sessionId = sid,
            memorySpaceId = shikigamiMemorySpace,
            actorPrincipal = agentActor recordedIdentity,
            completedAt = completedAt',
            modelUsed = Just selectedModelId,
            summary = Just "agent-run completed"
          }
        & runKioku deps

runKioku :: AgentRunDeps -> Eff AppEffects a -> IO (Either StoreError a)
runKioku deps = runAppIO deps.appEnv

-- | Say what one sink actually did.
--
-- This was a no-op (@logSinkResult _job _result = pure ()@), which meant per-sink
-- outcomes were recorded in the workflow journal and nowhere an operator could
-- see them. Now every dispatched sink leaves one @sink.result@ line carrying the
-- agent, the run, the sink kind, and the outcome.
--
-- A failure logs at 'Log.Error' and a denial at 'Log.Warn', because those are the
-- two an operator wants to find without reading the successes.
logSinkResult :: Log.Logger -> RunJob -> SinkResult -> IO ()
logSinkResult logger job result =
  Log.logEvent
    logger
    (levelFor ((.outcome) result))
    "sink.result"
    ( [ "agent" .= (agentNameText ((.agentName) job)),
        Log.runIdKey .= unWorkflowId (runJobWorkflowId job),
        "sink_kind" .= outputKindText ((.kind) result),
        "outcome" .= outcomeText ((.outcome) result)
      ]
        <> detailField ((.outcome) result)
    )
  where
    levelFor = \case
      Failed _ -> Log.Error
      PermanentFailure _ -> Log.Error
      AuthorizationFailed _ -> Log.Error
      DeniedOutcome _ -> Log.Warn
      SkippedLifecycle _ -> Log.Warn
      _ -> Log.Info
    outcomeText :: SinkOutcome -> Text
    outcomeText = \case
      Delivered _ -> "delivered"
      Enqueued _ -> "enqueued"
      Stubbed -> "stubbed"
      DeniedOutcome _ -> "denied"
      AuthorizationFailed _ -> "authorization_failed"
      SkippedLifecycle _ -> "skipped_lifecycle"
      Failed _ -> "failed"
      PermanentFailure _ -> "permanent_failure"
    -- The detail rides under a key that says what kind of detail it is, so that
    -- a query for failures can read @error@ without also matching the returned
    -- id of a successful delivery.
    detailField = \case
      Delivered detail -> ["detail" .= detail]
      Enqueued detail -> ["detail" .= detail]
      Stubbed -> []
      DeniedOutcome reason -> ["reason" .= reason]
      AuthorizationFailed reason -> ["error" .= reason]
      SkippedLifecycle reason -> ["reason" .= reason]
      Failed err -> ["error" .= err]
      PermanentFailure err -> ["error" .= err]

triggerKindText :: Trigger -> Text
triggerKindText = \case
  Schedule {} -> "schedule"
  Stream {} -> "stream"
  Event {} -> "event"
  Manual -> "manual"

spanArgs :: SpanKind -> SpanArguments
spanArgs spanKind =
  Otel.defaultSpanArguments {Otel.kind = spanKind}
