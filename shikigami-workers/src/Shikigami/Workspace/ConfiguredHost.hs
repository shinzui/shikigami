-- | Production composition of reviewed repository policy, exact agent grants,
-- current principal/profile authority and exact retained workspace adapters.
module Shikigami.Workspace.ConfiguredHost (configuredWorkspaceHost, configuredWorkspaceHostWithTransfers, configuredWorkerWorkspaceHost, configuredWorkspaceTransfers, routedWorkspaceTransfers, WorkerSites (..), noWorkerSites, workerSiteRun) where

import Control.Monad (foldM, mfilter)
import Data.Bifunctor (first)
import Data.Generics.Labels ()
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Effectful (Eff)
import Hasql.Pool (Pool)
import Hasql.Transaction (Transaction)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity, identityText)
import Shikigami.App (AppEffects, AppEnv, runAppIO)
import Shikigami.Attestation.Resolve qualified as Profile
import Shikigami.Authority (Authority)
import Shikigami.Capability.Catalog (withAgentCapabilities)
import Shikigami.Capability.Provider (CapabilityRuntime (..), DurableAdapter (..), DurableToolContract (..), installDurableAdapters)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Directory (DirectoryHandle, identityLifecycleAdmission)
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Policy.Types
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.Runner (DispatchContext (..), OperationContext (..))
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.SelectionRuntime (currentExecutionAuthority)
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Store qualified as Execution
import Shikigami.Execution.Transcript (ExecutionError (..), ExecutionSnapshot (..), Operation (..), OperationKind (..), OperationOutcome (..), OperationSpec (..), PayloadRef (..), ToolBinding (..), ToolInvocation (..), ToolOperationInput (..), toolContinuation)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Pack.Setting (PackSettings, noPackSettings)
import Shikigami.Prelude
import Shikigami.Record (ActionRecord (..))
import Shikigami.StateRevision (initialRevision)
import Shikigami.WorkerSession.Input (providerReceiptFor)
import Shikigami.WorkerSession.Transfer (FenceOutcome (..), PartitionProof (..), TransferIntent (..), WorkspaceProvider (..), matchesFence, transferFingerprint)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Catalog
import Shikigami.Workspace.FileProvider
import Shikigami.Workspace.GitProvider (transferredWorkspaceGitAdapter, workspaceGitAdapter, workspaceIntegrationAdapter)
import Shikigami.Workspace.GitStore qualified as GitStore
import Shikigami.Workspace.GitTypes qualified as Git
import Shikigami.Workspace.Host
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Process (ProcessRouting (..), ProcessRoutingFormat (..))
import Shikigami.Workspace.ProcessProvider
import Shikigami.Workspace.Profile (retainedFileProfile)
import Shikigami.Workspace.Provider (FileReceipt (..), FileRegistration (..), ReceiptState (..), SiteProcess (..), SiteProcessPhase (..), workspaceAllocationAction, workspaceSiteFileAction, workspaceSiteFollowupAction, workspaceSiteGitAction, workspaceSiteProcessAction, workspaceSiteSuccessorAction, workspaceTransferAction, workspaceWriteAdmissionAction)
import Shikigami.Workspace.Provision
import Shikigami.Workspace.Settings
import Shikigami.Workspace.Site
import Shikigami.Workspace.Store qualified as Store
import Shikigami.Workspace.Systemd qualified as Systemd
import Shikigami.Workspace.TransferClient (configuredWorkspaceTransfers)
import Shikigami.Workspace.TransferStore (SessionChild (..))
import Shikigami.Workspace.TransferStore qualified as Transfers
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value

-- | The workspace sites the composed packs serve (plan 122), and what a site
-- provider is told about this worker.
data WorkerSites = WorkerSites
  { registrations :: ![WorkspaceSiteRegistration],
    settings :: !PackSettings,
    record :: !ActionRecord
  }

-- | Only the central site.
noWorkerSites :: WorkerSites
noWorkerSites = WorkerSites {registrations = [], settings = noPackSettings, record = ActionRecord {append = \_ -> pure (Right ())}}

configuredWorkspaceHost :: WorkerSites -> AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> Either Text WorkspaceHost
configuredWorkspaceHost = configuredWorkspaceHostFor False Map.empty

-- Transfer-aware composition retains the exact historical adapters for
-- previously accepted snapshots alongside fresh successor-aware revisions.
configuredWorkspaceHostWithTransfers :: WorkerSites -> AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> Either Text WorkspaceHost
configuredWorkspaceHostWithTransfers = configuredWorkspaceHostFor True Map.empty

-- | The worker's host: the transfer-aware central host, and the host of
-- every grant at a pack site, each composed once, here (plan 122). An agent
-- whose grant is at a site resolves that site's descriptors, loads its
-- workspaces there, and calls the site's adapters. A site that refuses is
-- returned with its agent for the worker to log; that agent's runs are
-- refused when they load. Enrolling a machine therefore takes a restart.
configuredWorkerWorkspaceHost :: WorkerSites -> AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> IO (Either Text (WorkspaceHost, [(AgentName, Text)], Map.Map WorkspaceSite WorkspaceProvider))
configuredWorkerWorkspaceHost sites appEnv pool directory authorizer settings = case validateWorkspaceSettings settings of
  Left problem -> pure (Left problem)
  Right catalog -> do
    selected <- forM [grant | grant <- settings.grants, not (isCentralSite grant.site)] \grant -> case resolveRepository catalog grant.repository grant.base of
      Left _ -> pure (grant.agent, Left "the grant's repository revision is not in the catalog")
      Right repository -> do
        let context =
              SiteContext
                { root = WorkerRoot (workerSiteRun appEnv pool directory authorizer settings grant repository),
                  appEnv,
                  settings = sites.settings,
                  authority = authorizer,
                  record = sites.record,
                  requested = Set.empty
                }
        selectSite sites.registrations context grant.site <&> \case
          Left refusal -> (grant.agent, Left (renderSiteRefusal refusal))
          Right Nothing -> (grant.agent, Left "the grant's site is central")
          Right (Just site) -> (grant.agent, Right (grant.site, site))
    let hosts = Map.fromList [(agent, site) | (agent, Right (_, site)) <- selected]
        -- One transfer route per site: a transfer acts for the session's
        -- coordinator, not for the agent whose grant composed the route.
        transfers = Map.fromListWith (\_ first' -> first') [(site, route) | (_, Right (site, host)) <- selected, Just route <- [host.transfers]]
    pure ((,[(agent, problem) | (agent, Left problem) <- selected],transfers) <$> configuredWorkspaceHostFor True hosts sites appEnv pool directory authorizer settings)

-- | The worker's transfer services: a workspace at a pack site goes to its
-- site's transfer route, any other to the central fence owner.
routedWorkspaceTransfers :: AppEnv -> Map.Map WorkspaceSite WorkspaceProvider -> Maybe WorkspaceProvider -> Maybe WorkspaceProvider
routedWorkspaceTransfers appEnv sites central
  | Map.null sites = central
  | otherwise = Just WorkspaceProvider {reconcile, admitWrite}
  where
    route workspace =
      runAppIO appEnv (runTransaction (Store.inspectWorkspaceTx workspace)) <&> \case
        Right (Right (Just (binding, _))) | not (isCentralSite binding.site) -> Right (Map.lookup binding.site sites)
        Right (Right _) -> Right central
        _ -> Left ()
    reconcile intent =
      route intent.workspace >>= \case
        Right (Just provider) -> provider.reconcile intent
        _ -> pure FenceUnavailable
    admitWrite workspace session owner epoch operation =
      route workspace >>= \case
        Right (Just provider) -> provider.admitWrite workspace session owner epoch operation
        _ -> pure (Left "workspace write admission refused")

configuredWorkspaceHostFor :: Bool -> Map.Map AgentName SiteHost -> WorkerSites -> AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> Either Text WorkspaceHost
configuredWorkspaceHostFor transferable siteHosts sites appEnv pool directory authorizer settings =
  withSiteHosts siteHosts =<< do
    catalog <- validateWorkspaceSettings settings
    let grantFor agent identity = do
          principal <- either (const refused) Right (identityText identity)
          case filter (\grant -> grant.agent == agent && grant.principal == declarationCoordinate principal) settings.grants of
            [grant] -> Right grant
            _ -> refused
        -- The central host serves only central grants; a grant at another
        -- site is answered by 'siteSelection' and never reaches a central
        -- adapter.
        resolve agent identity = do
          grant <- grantFor agent identity
          unless (isCentralSite grant.site) refused
          either (const refused) Right (resolveRepository catalog grant.repository grant.base)
        siteSelection grant = case (grant.site, resolveRepository catalog grant.repository grant.base) of
          (PackSite provider _, Right repository) -> do
            let context =
                  SiteContext
                    { root = WorkerRoot (workerSiteRun appEnv pool directory authorizer settings grant repository),
                      appEnv,
                      settings = sites.settings,
                      authority = authorizer,
                      record = sites.record,
                      requested = Set.empty
                    }
            selectSite sites.registrations context grant.site <&> \case
              Left refusal -> Left (siteRefused refusal)
              -- The worker composes its sites when it starts; a site that
              -- refused then, or a composition without sites, serves no run.
              Right _ -> Left (siteRefused (SiteHostRefused provider "the site was not composed when this worker started"))
          _ -> pure refused
        authority = currentAuthority pool directory
        activeSnapshot snapshot = case resolve snapshot.agent snapshot.identity of
          Left err -> pure (Left err)
          Right selected -> case snapshot.workspace of
            Just admission | bundleRepository admission.instructions == repositoryIdentity selected && bundleBase admission.instructions == repositoryBase selected -> authority snapshot.identity snapshot.sanctionedProfile
            _ -> pure refused
        runtime = FileRuntime appEnv authorizer activeSnapshot (identityLifecycleAdmission directory . (.identity)) targetPolicy
        select assignment = do
          supported <- case settings.process of
            Nothing -> pure (Right ())
            Just _ -> fmap (either (const refused) (const (Right ()))) Systemd.systemdBootIdentity
          case grantFor assignment.agent assignment.identity of
            Right grant | not (isCentralSite grant.site) -> siteSelection grant
            _ -> pure (supported >> resolve assignment.agent assignment.identity)
        current assignment = case resolve assignment.agent assignment.identity of Left err -> pure (Left err); Right _ -> authority assignment.identity assignment.sanctionedProfile
    case settings.process of
      Nothing -> fileWorkspaceHost runtime (workspaceLocatorPath settings.storageRoot) select current
      Just process -> do
        let client = ProcessClient process.socketPath process.serverUser process.requestSeconds process.waitSeconds
            prepare assignment binding admission = case Map.lookup binding.repository process.policies of
              Nothing -> pure refused
              Just policy
                | admission.runId /= binding.request.runId -> do
                    retained <- retainedFileProfile appEnv binding admission
                    pure (either (const refused) (const (Right admission)) retained)
                | otherwise -> do
                    let provision = ProvisionRuntime appEnv authorizer (current assignment) nativeProvisionBackend
                        accepted = if transferable then admission else admission & #filePolicy .~ Just supervisedFilePolicy
                    result <- provisionWorkspaceProfile provision binding accepted policy process.identities
                    pure (either (const refused) (const (Right accepted)) result)
            selected = if transferable then [transferredWorkspaceEditAdapter runtime, transferredWorkspaceExecAdapter client, transferredWorkspaceGitAdapter runtime, workspaceIntegrationAdapter runtime] else [supervisedWorkspaceEditAdapter runtime, workspaceExecAdapter client, workspaceGitAdapter runtime]
            historical = if transferable then [workspaceEditAdapter runtime, supervisedWorkspaceEditAdapter runtime, workspaceExecAdapter client, workspaceGitAdapter runtime] else [workspaceEditAdapter runtime]
            host = if transferable then governedWorkspaceHostWithTransfers else governedWorkspaceHost
        host runtime selected historical prepare (workspaceLocatorPath settings.storageRoot) select current
  where
    refused = Left "workspace operator policy refused"
    siteRefused refusal = "workspace operator policy refused: " <> renderSiteRefusal refusal
    targetPolicy = targetPolicyFor settings

-- | The operator's repository policy for one file operation: the binding's
-- repository entry and base revision, the admission's approved bundle, and
-- the entry's read or write paths.
targetPolicyFor :: WorkspaceSettings -> WorkspaceBinding -> WorkspaceAdmission -> [RepositoryInstruction] -> WorkspaceCoordinate "policy-operation" -> WorkspaceCoordinate "relative-path" -> IO (Either Text ())
targetPolicyFor settings binding admission _scoped kind path = pure do
  entry <- case filter (\entry -> entry.identity == binding.repository && binding.policyRevision `elem` [workspacePolicyIdentity entry, configuredPolicyIdentity settings entry] && entry.source == binding.source) settings.repositories of
    [entry] -> Right entry
    _ -> refusedPolicy
  revision <- case filter (\revision -> revision.base == binding.base) entry.revisions of
    [revision] -> Right revision
    _ -> refusedPolicy
  -- Approval covers the complete scope-labelled bundle, so explicit
  -- conflicts must be resolved by the operator before this digest is listed.
  unless (revision.instructionDigest == bundleDigest admission.instructions) refusedPolicy
  case workspaceCoordinateText kind of
    "admit" -> Right ()
    "read" -> unless (pathAdmitted entry.readPaths path) refusedPolicy
    "replace" -> unless (pathAdmitted entry.writePaths path) refusedPolicy
    _ -> refusedPolicy
  where
    refusedPolicy = Left "workspace operator policy refused"

-- | The current lifecycle and profile authority of an identity.
currentAuthority :: Pool -> DirectoryHandle -> AgentIdentity -> Maybe Profile.ResolvedProfile -> IO (Either Text ())
currentAuthority pool directory identity profile = currentExecutionAuthority (identityLifecycleAdmission directory identity) profile resolveProfile
  where
    resolveProfile profile' version = getCurrentTime >>= \now -> Profile.resolveProfile (Profile.postgresProfileStore pool) now profile' version

-- Worker sites -----------------------------------------------------------------

-- | What one grant at a pack site is told about this worker: the callbacks
-- by which the site's workspaces get their central binding rows.
workerSiteRun :: AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> WorkspaceGrant -> ResolvedRepository -> WorkerSiteRun
workerSiteRun appEnv pool directory authorizer settings grant repository = WorkerSiteRun {directory, grant, repository, request, reserve, active, reserveFile, reserveGit, reserveProcess, beginTransfer, retainFence, relocate, admitWrite}
  where
    refused = Left "workspace operator policy refused"
    storageRoot = workspaceLocatorPath settings.storageRoot
    granted agent identity = either (const False) (\principal -> agent == grant.agent && declarationCoordinate principal == grant.principal) (identityText identity)
    -- The agent's grant is this one, its authority is current, and its
    -- resource root admits work.
    current assignment root
      | not (granted assignment.agent assignment.identity) = pure refused
      | otherwise = do
          authority <- currentAuthority pool directory assignment.identity assignment.sanctionedProfile
          inspected <- runAppIO appEnv (Roots.inspectRoot root)
          now <- getCurrentTime
          pure do
            authority
            state <- either (const (Left "workspace resource storage unavailable")) (either (const (Left "workspace root unavailable")) Right) inspected
            either (const (Left "workspace root refused")) Right (Resources.checkRoot now state.revision state)
    request assignment = case assignment.selection.rootId of
      Nothing -> pure (Left "a site workspace needs a resource root")
      Just root -> do
        checked <- current assignment root
        looked <- runAppIO appEnv (runTransaction (Transfers.lookupSessionChildTx assignment.runId))
        let fresh origin epoch =
              let request' = WorkspaceRequest assignment.runId origin root assignment.identity assignment.identity epoch
               in WorkerWorkspace {request = request', workspace = Store.workspaceRefForRequest request', resumed = Nothing}
        case (checked, looked) of
          (Left problem, _) -> pure (Left problem)
          (Right (), Right (Right Nothing)) -> pure (Right (fresh Nothing initialRevision))
          (Right (), Right (Right (Just child)))
            | child.owner /= assignment.identity || Just child.rootId /= assignment.selection.rootId -> pure (Left "workspace session admission refused")
            -- A successor resumes the workspace its established handoff
            -- fenced, under its own owner and epoch.
            | child.epoch > initialRevision ->
                stored (Transfers.successorWorkspaceTx child) >>= \case
                  Left problem -> pure (Left problem)
                  Right (Transfers.FencedWorkspace binding)
                    | binding.site == grant.site -> pure (Right WorkerWorkspace {request = binding.request & #owner .~ child.owner & #principal .~ child.owner & #epoch .~ child.epoch, workspace = binding.workspace, resumed = Just binding})
                    | otherwise -> pure (Left "workspace session admission refused")
                  -- After a partition the successor works in the
                  -- relocation's workspace: its first assignment allocates
                  -- it at the explicit base, and a later one resumes it.
                  Right (Transfers.RelocatedWorkspace partition)
                    | partition.explicitBase /= repositoryBase repository -> pure (Left "the relocation's base is not this grant's approved base")
                    | otherwise ->
                        stored (Store.inspectWorkspaceTx partition.successor) <&> \case
                          Left problem -> Left problem
                          Right (Just (binding, Ready))
                            | binding.request.runId /= assignment.runId ->
                                if binding.site == grant.site
                                  then Right WorkerWorkspace {request = binding.request, workspace = binding.workspace, resumed = Just binding}
                                  else Left "workspace session admission refused"
                          Right _ -> Right (fresh (Just (child.session, Store.relocationAssignment partition.operationId)) child.epoch)
            -- A follow-up resumes the session's earlier workspace at this
            -- site, or allocates its own when the session has none.
            | child.sequence > initialRevision ->
                stored (Transfers.findFollowupWorkspaceTx assignment.runId child storageRoot repository) <&> \case
                  Left problem -> Left problem
                  Right Nothing -> Right (fresh (Just (child.session, child.assignment)) child.epoch)
                  Right (Just binding)
                    | binding.site == grant.site -> Right WorkerWorkspace {request = binding.request, workspace = binding.workspace, resumed = Just binding}
                    | otherwise -> Left "workspace session admission refused"
            | otherwise -> pure (Right (fresh (Just (child.session, child.assignment)) child.epoch))
          _ -> pure (Left "workspace session admission refused")
    reserve assignment planned bundle
      | not (approvedBundle settings repository bundle) = pure (Left "the site's instruction bundle is not the one approved for this base")
      | Just binding <- planned.resumed = admitResumed assignment planned binding bundle
      | otherwise = do
          reserved <- runAppIO appEnv (runTransaction (Store.reserveSiteWorkspaceTx storageRoot grant.site planned.request repository))
          case (reserved, identityText assignment.identity) of
            (Right (Right (binding, state)), Right principal)
              | binding.workspace /= planned.workspace -> pure refused
              | Right action <- workspaceAllocationAction binding assignment.selection.assignmentId -> do
                  decided <- authorizer.decide (declarationCoordinate principal) action
                  fresh <- current assignment planned.request.rootId
                  case (decided, fresh) of
                    (Right _, Right ())
                      | state == Ready -> pure (Right binding)
                      | otherwise ->
                          runAppIO appEnv (runTransaction (Store.markWorkspaceReadyTx binding)) <&> \case
                            Right (Right ()) -> Right binding
                            _ -> Left "the workspace could not be marked ready"
                    _ -> pure refused
            (Left _, _) -> pure (Left "workspace storage unavailable")
            _ -> pure refused
    -- A follow-up's or a successor's admission to the session's workspace:
    -- still ready at this site, the allocation and the exact follow-up or
    -- successor action granted, the root current, and every earlier
    -- assignment and effect there settled, which the store checks as it
    -- records the admission. A successor's admission also needs its
    -- established handoff, and opens the workspace under its epoch.
    admitResumed assignment planned binding bundle = case identityText assignment.identity of
      Left _ -> pure refused
      Right principal -> do
        let admission = workerSiteAdmission grant.site assignment planned binding bundle
            successor = admission.epoch > binding.request.epoch
        stored (Store.inspectWorkspaceTx binding.workspace) `andThen` \case
          Just (bound, Ready)
            | bound == binding,
              bound.site == grant.site ->
                granting principal (workspaceAllocationAction binding assignment.selection.assignmentId) `andThen` \() ->
                  granting principal ((if successor then workspaceSiteSuccessorAction else workspaceSiteFollowupAction) binding admission) `andThen` \() ->
                    current assignment admission.rootId `andThen` \() ->
                      fmap (const binding) <$> stored ((if successor then Transfers.admitSuccessorTx else Transfers.admitFollowupTx) binding admission)
          _ -> pure refused
    -- The transfer's central half, as the supervisor's fence owner does it,
    -- without its lock: the site holds the files, and its own fence stops
    -- the former writer's commands.
    beginTransfer intent =
      stored (Store.inspectWorkspaceTx intent.workspace) >>= \case
        Right (Just (binding, Ready))
          | binding.site == grant.site ->
              stored (Transfers.inspectTransferTx binding intent.oldEpoch) >>= \case
                Left _ -> pure (Left FenceUnavailable)
                Right (Just (original, proof))
                  | original /= intent -> pure (Left FenceConflict)
                  | otherwise -> pure (Right (binding, mfilter (matchesFence intent) proof))
                Right Nothing -> case (identityText intent.actor, workspaceTransferAction binding intent) of
                  (Right principal, Right action) ->
                    actorAuthority intent.actor binding >>= \case
                      Left _ -> pure (Left FenceUnavailable)
                      Right () ->
                        authorizer.decide (declarationCoordinate principal) action >>= \case
                          Left _ -> pure (Left FenceUnavailable)
                          Right _ ->
                            actorAuthority intent.actor binding >>= \case
                              Left _ -> pure (Left FenceUnavailable)
                              Right () ->
                                stored (Transfers.beginTransferTx binding intent) <&> \case
                                  Right proof -> Right (binding, proof)
                                  Left _ -> Left FenceConflict
                  _ -> pure (Left FenceConflict)
        Right _ -> pure (Left FenceUnavailable)
        Left _ -> pure (Left FenceUnavailable)
    -- The partition record of a transfer this worker began and froze: the
    -- base is one of the repository's approved revisions, and the
    -- successor's workspace is the relocation's.
    relocate intent base fence =
      stored (Store.inspectWorkspaceTx intent.workspace) >>= \case
        Right (Just (binding, Ready))
          | binding.site == grant.site ->
              stored (Transfers.inspectTransferTx binding intent.oldEpoch) <&> \case
                Right (Just (original, Nothing))
                  | original == intent,
                    base `elem` approvedBases binding.repository ->
                      Right
                        PartitionProof
                          { format = V1,
                            workspace = intent.workspace,
                            operationId = intent.operationId,
                            fingerprint = transferFingerprint intent,
                            oldEpoch = intent.oldEpoch,
                            newEpoch = intent.newEpoch,
                            pendingFence = providerReceiptFor "shikigami.workspace-site-pending-fence/1" fence,
                            explicitBase = base,
                            successor = Store.workspaceRefForRelocation intent.sessionId intent.operationId
                          }
                  | original == intent -> Left FenceConflict
                Right Nothing -> Left FenceUnresolved
                Right _ -> Left FenceConflict
                Left _ -> Left FenceUnavailable
        Right _ -> pure (Left FenceUnavailable)
        Left _ -> pure (Left FenceUnavailable)
    approvedBases repositoryId = [revision.base | entry <- settings.repositories, entry.identity == repositoryId, revision <- entry.revisions]
    retainFence intent =
      stored (Store.inspectWorkspaceTx intent.workspace) >>= \case
        Right (Just (binding, Ready))
          | binding.site == grant.site -> stored (Transfers.retainFenceTx binding intent) <&> either (const FenceUnresolved) FencedAndSettled
        _ -> pure FenceUnavailable
    admitWrite workspace session owner epoch operation =
      stored (Store.inspectWorkspaceTx workspace) >>= \case
        Right (Just (binding, Ready))
          | binding.site == grant.site,
            Right principal <- identityText owner,
            Right action <- workspaceWriteAdmissionAction binding workspace session owner epoch operation ->
              actorAuthority owner binding `andThen` \() ->
                granting principal (Right action) `andThen` \() ->
                  actorAuthority owner binding `andThen` \() ->
                    stored (Transfers.checkSessionWriteTx binding session owner epoch operation)
        _ -> pure (Left "workspace write admission refused")
    -- The identity's lifecycle admits it, and the workspace's root is current.
    actorAuthority identity binding = do
      lifecycle <- identityLifecycleAdmission directory identity
      inspected <- runAppIO appEnv (Roots.inspectRoot binding.request.rootId)
      now <- getCurrentTime
      pure do
        lifecycle
        state <- either (const (Left "workspace resource storage unavailable")) (either (const (Left "workspace root unavailable")) Right) inspected
        either (const (Left "workspace root refused")) Right (Resources.checkRoot now state.revision state)
    active snapshot
      | not (granted snapshot.agent snapshot.identity) = pure refused
      | otherwise = currentAuthority pool directory snapshot.identity snapshot.sanctionedProfile
    -- The supervised adapters' checks, for a workspace whose files the site
    -- holds: the dispatch is the snapshot's accepted call of a tool with
    -- this recovery class, for this input, and its attempt is current; the
    -- workspace is the admitted one, ready, at this grant's site. Answers
    -- what an effect's reservation needs.
    siteDispatch snapshot dispatch input recovery =
      active snapshot `andThen` \() -> case (snapshot.workspace, identityText snapshot.identity) of
        (Just admission, Right principal) ->
          owned (Execution.authorizeReplay snapshot.executionId snapshot.identity (identityLifecycleAdmission directory snapshot.identity)) `andThen` \permit ->
            owned (Execution.loadExecution permit) `andThen` \(retained, _) ->
              owned (Execution.inspectOperation dispatch.operation.operationId) `andThen` \case
                Nothing -> pure refused
                Just operation ->
                  owned (Execution.readReplayPayload @ToolOperationInput permit "operation-input" operation.input) `andThen` \tool ->
                    stored (Store.inspectWorkspaceTx admission.workspace) `andThen` \case
                      Just (bound, Ready)
                        | retained == snapshot,
                          admission.owner == snapshot.identity,
                          Just admission.rootId == snapshot.selection.rootId,
                          admission.runId == snapshot.runId,
                          admission.assignmentId == snapshot.selection.assignmentId,
                          admission.bindingDigest == workspaceBindingDigest bound,
                          matchesWorkspaceAdmission bound admission,
                          not (isCentralSite bound.site),
                          bound.site == grant.site,
                          approvedBundle settings repository admission.instructions,
                          dispatch.operation.executionId == snapshot.executionId,
                          dispatch.operation.fingerprint == operation.fingerprint,
                          dispatch.operation.scopeDigest == operation.specification.scopeDigest,
                          dispatch.operation.idempotencyKey == dispatch.operation.operationId,
                          operation.specification.kind == ToolOperation,
                          operation.specification.name == tool.binding.name,
                          tool.invocation.name == tool.binding.name,
                          tool.invocation.arguments == input,
                          tool.binding `elem` snapshot.toolBindings,
                          tool.binding.recovery == recovery ->
                            -- A later run's admission, a follow-up's, is the
                            -- one the store recorded for the session's
                            -- current owner.
                            stored (Transfers.checkWorkspaceAdmissionOwnerTx bound admission) `andThen` \() ->
                              owned (Execution.checkStartedExecutionAttempt permit (Attempt.AttemptClaim (Attempt.JobReference V1 snapshot.executionId dispatch.operation.operationId dispatch.attemptId) dispatch.owner dispatch.generation)) `andThen` \() ->
                                owned (Execution.readReplayPayload @OperationOutcome permit "operation-outcome" tool.response) `andThen` \case
                                  ModelReturned assistant _ -> pure (Right (admission, principal, bound, ProcessRouting ProcessRoutingV1 snapshot.executionId snapshot.identity operation.input.digest (toolContinuation tool assistant)))
                                  _ -> pure refused
                      _ -> pure refused
        _ -> pure refused
    granting principal = \case
      Right action -> first (const "workspace operator policy refused") . fmap (const ()) <$> authorizer.decide (declarationCoordinate principal) action
      Left _ -> pure refused
    -- Then the replacement's own checks: the prepared receipt is this
    -- dispatch's, and the operator's write paths and the exact site action
    -- are granted. The effect is reserved with the receipt the site must
    -- return, or the one already reserved or recorded is answered.
    reserveFile snapshot dispatch input prepared =
      siteDispatch snapshot dispatch input IdempotentEffect `andThen` \(admission, principal, bound, routing) ->
        case instructionsForPath admission.instructions prepared.path of
          Right scoped
            | prepared.operationId == dispatch.operation.operationId,
              prepared.attemptId == dispatch.attemptId,
              prepared.generation == dispatch.generation,
              prepared.bindingDigest == workspaceBindingDigest bound,
              prepared.instructionDigest == bundleDigest admission.instructions,
              prepared.state == EditPrepared ->
                targetPolicyFor settings bound admission scoped (workspaceCoordinate "replace") prepared.path `andThen` \() ->
                  granting principal (workspaceSiteFileAction bound admission dispatch prepared.path (workspaceCoordinate (versionedDigest "shikigami.workspace-file-input/1" input))) `andThen` \() ->
                    stored (reserveSiteFile bound admission (FileRegistration dispatch.operation dispatch.owner routing prepared))
          _ -> pure refused
    -- A commit on the expected parent, under the site's profile; the exact
    -- site action names the reserved record.
    reserveGit snapshot dispatch input expectedParent =
      siteDispatch snapshot dispatch input UncertainEffect `andThen` \(admission, principal, bound, routing) -> do
        now <- getCurrentTime
        let raw = Git.GitRecord Git.GitRecordV1 dispatch.operation dispatch.attemptId dispatch.owner dispatch.generation (workspaceBindingDigest bound) (bundleDigest admission.instructions) (Git.siteGitProfileDigest bound.site) (workspaceCoordinate "HEAD") expectedParent (workspaceCoordinate "") now (Git.GitRouting routing.executionId routing.identity routing.inputDigest routing.next) Git.GitReserved Nothing
            proposed = raw & #fingerprint .~ Git.gitFingerprint bound raw
        stored (GitStore.inspectGitTx dispatch.operation.operationId) `andThen` \case
          -- A retry finds the first attempt's record, whose command the
          -- relay converges on.
          Just existing
            | existing.operation == proposed.operation && existing.expectedParent == expectedParent && existing.bindingDigest == proposed.bindingDigest -> pure (Right existing)
            | otherwise -> pure refused
          Nothing ->
            granting principal (workspaceSiteGitAction bound admission dispatch proposed) `andThen` \() ->
              stored (GitStore.reserveGitTx bound proposed)
    -- A process the site resolves from an approved rule; the exact site
    -- action names the reserved record, which names the tool input.
    reserveProcess snapshot dispatch input =
      siteDispatch snapshot dispatch input UncertainEffect `andThen` \(admission, principal, bound, routing) -> do
        let proposed = SiteProcess dispatch.operation dispatch.attemptId dispatch.owner dispatch.generation (workspaceBindingDigest bound) (bundleDigest admission.instructions) (workspaceCoordinate (versionedDigest "shikigami.workspace-site-process-input/1" input)) routing SiteProcessReserved
        stored (Store.inspectSiteProcessTx dispatch.operation.operationId) `andThen` \case
          -- A retry finds the first attempt's record, whose command the
          -- relay converges on.
          Just (_, existing)
            | existing.operation == proposed.operation && existing.input == proposed.input && existing.bindingDigest == proposed.bindingDigest -> pure (Right existing)
            | otherwise -> pure refused
          Nothing ->
            granting principal (workspaceSiteProcessAction bound admission dispatch proposed) `andThen` \() ->
              stored (Store.reserveSiteProcessTx bound admission.owner admission.epoch proposed)
    owned :: Eff AppEffects (Either ExecutionError a) -> IO (Either Text a)
    owned action = runAppIO appEnv action <&> either (const (Left "execution storage unavailable")) (first (const "workspace operator policy refused"))
    stored :: Transaction (Either WorkspaceError a) -> IO (Either Text a)
    stored action = runAppIO appEnv (runTransaction action) <&> either (const (Left "workspace storage unavailable")) (first (const "workspace operator policy refused"))

-- | Reserve one replacement at a site, or answer the one reserved or
-- recorded before: a retry by a later attempt finds the first attempt's
-- registration, whose command the relay converges on.
reserveSiteFile :: WorkspaceBinding -> WorkspaceAdmission -> FileRegistration -> Transaction (Either WorkspaceError SiteFileEffect)
reserveSiteFile bound admission registration =
  Store.reserveWorkspaceEffectTx bound admission.owner admission.epoch prepared.operationId prepared.fingerprint >>= \case
    Left err -> pure (Left err)
    Right (Just receipt) -> pure (Right (FileEffectRecorded receipt))
    Right Nothing ->
      Store.inspectRegisteredFileTx prepared.operationId >>= \case
        Left err -> pure (Left err)
        Right (Just (binding, existing, _))
          | binding == bound && existing.receipt.fingerprint == prepared.fingerprint && existing.receipt.path == prepared.path -> pure (Right (FileEffectReserved existing))
          | otherwise -> pure (Left WorkspaceBindingConflict)
        Right Nothing -> fmap (const (FileEffectReserved registration)) <$> Store.registerFileForOwnerTx bound admission.owner admission.epoch registration
  where
    prepared = registration.receipt

-- | Sequence two checks, stopping at the first refusal.
andThen :: IO (Either Text a) -> (a -> IO (Either Text b)) -> IO (Either Text b)
andThen first' next = first' >>= either (pure . Left) next

-- | The bundle a site read is the operator's approved bundle for the
-- grant's repository at its approved base.
approvedBundle :: WorkspaceSettings -> ResolvedRepository -> InstructionBundle -> Bool
approvedBundle settings repository bundle =
  bundleRepository bundle == repositoryIdentity repository
    && bundleBase bundle == repositoryBase repository
    && or
      [ revision.instructionDigest == bundleDigest bundle
      | entry <- settings.repositories,
        entry.identity == repositoryIdentity repository,
        repositoryPolicyRevision repository `elem` [workspacePolicyIdentity entry, configuredPolicyIdentity settings entry],
        revision <- entry.revisions,
        revision.base == repositoryBase repository
      ]

-- | Install the site hosts beside the central host. Each agent with a site
-- host resolves its site's descriptors and loads its workspaces there. A
-- site descriptor is served by one routing adapter, which hands the call to
-- the host of the snapshot's agent, so two grants at machine sites share the
-- descriptor without sharing a machine.
withSiteHosts :: Map.Map AgentName SiteHost -> WorkspaceHost -> Either Text WorkspaceHost
withSiteHosts hosts central
  | Map.null hosts = Right central
  | otherwise = do
      let offered = Map.fromListWith (flip (<>)) [(adapter.descriptor, [adapter]) | site <- Map.elems hosts, adapter <- site.adapters]
      routes <- traverse route (Map.toList offered)
      providers <- first (const "the site adapters cannot be installed beside the central ones") (installDurableAdapters routes central.capabilities.providers)
      catalog <- first (const "the site descriptors do not form a catalog") (foldM (\catalog' (agent, site) -> withAgentCapabilities agent (map (.descriptor) site.adapters) catalog') central.capabilities.catalog (Map.toList hosts))
      let authorize subject descriptor
            | descriptor `Map.member` offered = Right ()
            | otherwise = central.capabilities.authorize subject descriptor
      pure
        WorkspaceHost
          { capabilities = CapabilityRuntime {catalog, providers, authorize},
            load = \assignment -> maybe central.load (\site -> site.host.load) (Map.lookup assignment.agent hosts) assignment
          }
  where
    shape adapter = [(contract.name, contract.description, contract.schema) | contract <- adapter.contracts]
    route = \case
      (descriptor, adapters@(adapter : _))
        | all ((== shape adapter) . shape) adapters ->
            Right
              DurableAdapter
                { descriptor,
                  contracts = adapter.contracts,
                  prepare = \snapshot dispatch name -> case Map.lookup snapshot.agent hosts >>= \site -> find ((== descriptor) . (.descriptor)) site.adapters of
                    Just own -> own.prepare snapshot dispatch name
                    Nothing -> pure (Left (ExecutionPolicyRefused "the snapshot's agent has no workspace at this site"))
                }
      _ -> Left "two sites offer one descriptor with different tools"
