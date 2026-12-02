-- | The kernel's workspace-site port (plan 122, [ADR 0135]).
--
-- A pack that can host workspaces somewhere other than the central host
-- contributes a 'WorkspaceSiteRegistration' through @FlowPack.workspaceSites@.
-- Both composition roots — @shikigami-agent-run@ under the local-operator
-- tier, and the worker — call 'selectSite' for a grant whose site is not
-- central, and install the returned 'SiteHost' in place of the central
-- workspace host. Everything is refused before any workspace is reserved.
module Shikigami.Workspace.Site
  ( -- * Values
    module Shikigami.Workspace.SiteValue,

    -- * Registration
    SiteContext (..),
    SiteRoot (..),
    LocalSiteRun (..),
    WorkerSiteRun (..),
    SiteHost (..),
    WorkspaceSiteRegistration (..),

    -- * Selection
    SiteRefusal (..),
    renderSiteRefusal,
    selectSite,
  )
where

import Data.List (find)
import Data.Set (Set)
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (WorkflowId)
import Shikigami.Agent.Name (AgentName)
import Shikigami.App (AppEnv)
import Shikigami.Authority (Authority, Principal)
import Shikigami.Capability.Overlay (CapabilityId)
import Shikigami.Capability.Provider (DurableAdapter)
import Shikigami.Directory (DirectoryHandle)
import Shikigami.Pack.Setting (PackSettings)
import Shikigami.Record (ActionRecord)
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals (LocalRepository)
import Shikigami.Trust.LocalOperator.Grant (LocalGrant)
import Shikigami.WorkerSession.Transfer (WorkspaceProvider)
import Shikigami.Workspace.Admission (WorkspaceHost)
import Shikigami.Workspace.Catalog (ResolvedRepository)
import Shikigami.Workspace.Settings (WorkspaceGrant)
import Shikigami.Workspace.SiteValue

-- | What a root tells a site provider about one run or one worker.
data SiteContext = SiteContext
  { root :: !SiteRoot,
    appEnv :: !AppEnv,
    -- | The providing pack's validated settings.
    settings :: !PackSettings,
    -- | The run's (local operator) or the worker's composed authority.
    authority :: !Authority,
    record :: !ActionRecord,
    -- | The capabilities the grant allows this agent.
    requested :: !(Set CapabilityId)
  }

data SiteRoot
  = LocalOperatorRoot !LocalSiteRun
  | WorkerRoot !WorkerSiteRun

-- | One @shikigami-agent-run@ invocation under the local-operator tier.
data LocalSiteRun = LocalSiteRun
  { runId :: !WorkflowId,
    agent :: !AgentName,
    principal :: !Principal,
    grant :: !LocalGrant,
    repository :: !LocalRepository
  }

-- | One worker serving the grant's workspaces.
data WorkerSiteRun = WorkerSiteRun
  { directory :: !DirectoryHandle,
    grant :: !WorkspaceGrant,
    repository :: !ResolvedRepository
  }

-- | What a site provider returns: the host that admits and runs workspace
-- tools at the site, the durable adapters it installed, and its transfer
-- route, through which a fence for one of its workspaces reaches the site.
data SiteHost = SiteHost
  { host :: !WorkspaceHost,
    adapters :: ![DurableAdapter],
    transfers :: !(Maybe WorkspaceProvider)
  }

data WorkspaceSiteRegistration = WorkspaceSiteRegistration
  { provider :: !SiteProvider,
    -- | Refuses with a bounded reason that names no path, key or secret.
    hostFor :: !(SiteContext -> SiteTarget -> IO (Either Text SiteHost))
  }

data SiteRefusal
  = UnregisteredSiteProvider !SiteProvider
  | -- | The pack's bounded reason.
    SiteHostRefused !SiteProvider !Text
  | DeclaredToolsOffCentralSite
  | CodingAgentOffCentralSite
  | RepositoryEvidenceOffCentralSite !RepositoryId
  deriving stock (Eq, Show)

renderSiteRefusal :: SiteRefusal -> Text
renderSiteRefusal = \case
  UnregisteredSiteProvider provider -> "no pack in this distribution serves the site provider " <> quoted (siteProviderText provider)
  SiteHostRefused provider reason -> "the site provider " <> quoted (siteProviderText provider) <> " refused: " <> Text.take 512 reason
  DeclaredToolsOffCentralSite -> "an agent with declared tools runs only on the central site"
  CodingAgentOffCentralSite -> "a coding agent runs only on the central site"
  RepositoryEvidenceOffCentralSite repository -> "repository evidence cannot be read for " <> repositoryIdText repository <> ", which a workspace grant places on a non-central site"
  where
    quoted text = "\"" <> text <> "\""

-- | 'Nothing' for 'CentralSite', which the root serves itself. A pack site
-- goes to the one registration for its provider.
selectSite :: [WorkspaceSiteRegistration] -> SiteContext -> WorkspaceSite -> IO (Either SiteRefusal (Maybe SiteHost))
selectSite registrations context = \case
  CentralSite -> pure (Right Nothing)
  PackSite provider target -> case find (\registration -> registration.provider == provider) registrations of
    Nothing -> pure (Left (UnregisteredSiteProvider provider))
    Just registration ->
      registration.hostFor context target >>= \case
        Left reason -> pure (Left (SiteHostRefused provider reason))
        Right site -> pure (Right (Just site))
