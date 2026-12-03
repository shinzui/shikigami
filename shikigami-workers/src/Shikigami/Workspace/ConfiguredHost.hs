-- | Production composition of reviewed repository policy, exact agent grants,
-- current principal/profile authority and exact retained workspace adapters.
module Shikigami.Workspace.ConfiguredHost (configuredWorkspaceHost, configuredWorkspaceHostWithTransfers, configuredWorkerWorkspaceHost, configuredWorkspaceTransfers, WorkerSites (..), noWorkerSites) where

import Control.Monad (foldM)
import Data.Bifunctor (first)
import Data.Generics.Labels ()
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Time (getCurrentTime)
import Hasql.Pool (Pool)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity, identityText)
import Shikigami.App (AppEnv, runAppIO)
import Shikigami.Attestation.Resolve qualified as Profile
import Shikigami.Authority (Authority)
import Shikigami.Capability.Catalog (withAgentCapabilities)
import Shikigami.Capability.Provider (CapabilityRuntime (..), DurableAdapter (..), DurableToolContract (..), installDurableAdapters)
import Shikigami.Directory (DirectoryHandle, identityLifecycleAdmission)
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.SelectionRuntime (currentExecutionAuthority)
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Transcript (ExecutionError (..), ExecutionSnapshot (..))
import Shikigami.Pack.Setting (PackSettings, noPackSettings)
import Shikigami.Prelude
import Shikigami.Record (ActionRecord (..))
import Shikigami.StateRevision (initialRevision)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Catalog
import Shikigami.Workspace.FileProvider
import Shikigami.Workspace.GitProvider (transferredWorkspaceGitAdapter, workspaceGitAdapter, workspaceIntegrationAdapter)
import Shikigami.Workspace.Host
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.ProcessProvider
import Shikigami.Workspace.Profile (retainedFileProfile)
import Shikigami.Workspace.Provider (workspaceAllocationAction)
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
configuredWorkerWorkspaceHost :: WorkerSites -> AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> IO (Either Text (WorkspaceHost, [(AgentName, Text)]))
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
          Right (Just site) -> (grant.agent, Right site)
    let hosts = Map.fromList [(agent, site) | (agent, Right site) <- selected]
    pure ((,[(agent, problem) | (agent, Left problem) <- selected]) <$> configuredWorkspaceHostFor True hosts sites appEnv pool directory authorizer settings)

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
    targetPolicy binding admission _scoped kind path = pure do
      entry <- case filter (\entry -> entry.identity == binding.repository && binding.policyRevision `elem` [workspacePolicyIdentity entry, configuredPolicyIdentity settings entry] && entry.source == binding.source) settings.repositories of
        [entry] -> Right entry
        _ -> refused
      revision <- case filter (\revision -> revision.base == binding.base) entry.revisions of
        [revision] -> Right revision
        _ -> refused
      -- Approval covers the complete scope-labelled bundle, so explicit
      -- conflicts must be resolved by the operator before this digest is listed.
      unless (revision.instructionDigest == bundleDigest admission.instructions) refused
      case workspaceCoordinateText kind of
        "admit" -> Right ()
        "read" -> unless (pathAdmitted entry.readPaths path) refused
        "replace" -> unless (pathAdmitted entry.writePaths path) refused
        _ -> refused

-- | The current lifecycle and profile authority of an identity.
currentAuthority :: Pool -> DirectoryHandle -> AgentIdentity -> Maybe Profile.ResolvedProfile -> IO (Either Text ())
currentAuthority pool directory identity profile = currentExecutionAuthority (identityLifecycleAdmission directory identity) profile resolveProfile
  where
    resolveProfile profile' version = getCurrentTime >>= \now -> Profile.resolveProfile (Profile.postgresProfileStore pool) now profile' version

-- Worker sites -----------------------------------------------------------------

-- | What one grant at a pack site is told about this worker: the callbacks
-- by which the site's workspaces get their central binding rows.
workerSiteRun :: AppEnv -> Pool -> DirectoryHandle -> Authority -> WorkspaceSettings -> WorkspaceGrant -> ResolvedRepository -> WorkerSiteRun
workerSiteRun appEnv pool directory authorizer settings grant repository = WorkerSiteRun {directory, grant, repository, request, reserve, active}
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
        mapped <- runAppIO appEnv (runTransaction (Transfers.lookupSessionChildTx assignment.runId))
        pure do
          checked
          child <- case mapped of
            Right (Right child) -> Right child
            _ -> Left "workspace session admission refused"
          (assignment', epoch) <- case child of
            Nothing -> Right (Nothing, initialRevision)
            Just value
              | value.owner /= assignment.identity || Just value.rootId /= assignment.selection.rootId -> Left "workspace session admission refused"
              -- A successor or a follow-up resumes a workspace the site
              -- would have to hand over; that is plan 122's transfer step.
              | value.epoch > initialRevision || value.sequence > initialRevision -> Left "a site workspace cannot yet pass to a session's successor or follow-up"
              | otherwise -> Right (Just (value.session, value.assignment), value.epoch)
          let request' = WorkspaceRequest assignment.runId assignment' root assignment.identity assignment.identity epoch
          Right WorkerWorkspace {request = request', workspace = Store.workspaceRefForRequest request'}
    reserve assignment planned bundle
      | not (approvedBundle settings repository bundle) = pure (Left "the site's instruction bundle is not the one approved for this base")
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
    active snapshot
      | not (granted snapshot.agent snapshot.identity) = pure refused
      | otherwise = currentAuthority pool directory snapshot.identity snapshot.sanctionedProfile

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
