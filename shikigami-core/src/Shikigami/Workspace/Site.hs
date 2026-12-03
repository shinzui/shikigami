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
    WorkerWorkspace (..),
    workerSiteAdmission,
    SiteFileEffect (..),
    SiteHost (..),
    WorkspaceSiteRegistration (..),

    -- * Selection
    SiteRefusal (..),
    renderSiteRefusal,
    selectSite,
  )
where

import Data.Aeson (Value)
import Data.List (find)
import Data.Set (Set)
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (WorkflowId)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEnv)
import Shikigami.Authority (Authority, Principal)
import Shikigami.Capability.Overlay (CapabilityId)
import Shikigami.Capability.Provider (DurableAdapter)
import Shikigami.Directory (DirectoryHandle)
import Shikigami.Execution.Identity (OperationId)
import Shikigami.Execution.Runner (DispatchContext)
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Transcript (ExecutionSnapshot)
import Shikigami.Pack.Setting (PackSettings)
import Shikigami.Record (ActionRecord)
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.StateRevision (StateRevision)
import Shikigami.Trust.LocalOperator.Approvals (LocalRepository)
import Shikigami.Trust.LocalOperator.Grant (LocalGrant)
import Shikigami.WorkerSession.Transfer (FenceOutcome, FenceProof, PartitionProof, TransferIntent, WorkspaceProvider, WorkspaceRef)
import Shikigami.WorkerSession.Types (WorkerSessionId)
import Shikigami.Workspace.Admission (WorkspaceHost)
import Shikigami.Workspace.Catalog (ResolvedRepository)
import Shikigami.Workspace.GitTypes (GitRecord)
import Shikigami.Workspace.Instructions (InstructionBundle, WorkspaceAdmission (..))
import Shikigami.Workspace.Provider (FileReceipt, FileRegistration, SiteProcess)
import Shikigami.Workspace.Settings (WorkspaceGrant)
import Shikigami.Workspace.SiteValue
import Shikigami.Workspace.Types (WorkspaceBinding (..), WorkspaceRequest (..), workspaceBindingDigest)
import Shikigami.Workspace.Value (FilePolicy (..), WorkspaceCoordinate)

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

-- | One worker serving the grant's workspaces. The worker owns the central
-- binding row of every workspace a site hosts for it, so a site prepares
-- the workspace and then asks the worker to reserve it, and a later fence
-- or transfer finds it where it finds a central one.
data WorkerSiteRun = WorkerSiteRun
  { directory :: !DirectoryHandle,
    grant :: !WorkspaceGrant,
    -- | The grant's repository at its approved base.
    repository :: !ResolvedRepository,
    -- | The workspace an assignment would reserve, after its resource root
    -- and its agent's current authority are checked. A session's follow-up
    -- or successor names the session's workspace at this site, which it
    -- resumes.
    request :: !(SkillAssignment -> IO (Either Text WorkerWorkspace)),
    -- | Reserve the workspace at the grant's site once the site has
    -- prepared it and read this instruction bundle there, which must be the
    -- operator's approved bundle at the approved base; ask the allocation
    -- action; mark it ready. A retry converges on the same row. For a
    -- follow-up or a successor, admit the assignment to the workspace it
    -- resumes once every earlier assignment and effect there is settled
    -- (and, for a successor, its handoff is established), under the exact
    -- follow-up or successor action, and answer that workspace.
    reserve :: !(SkillAssignment -> WorkerWorkspace -> InstructionBundle -> IO (Either Text WorkspaceBinding)),
    -- | Before each tool call: the snapshot's identity still holds current
    -- lifecycle and profile authority.
    active :: !(ExecutionSnapshot -> IO (Either Text ())),
    -- | Before a replacement is sent to the site, check the dispatch as the
    -- supervised adapters do (it is the snapshot's accepted tool operation
    -- for this input, its attempt is current, the workspace is the admitted
    -- one at its owner and epoch, and the exact action is authorized), then
    -- reserve the effect with this prepared receipt, which must be the one
    -- the site will return. Answers how the effect stands.
    reserveFile :: !(ExecutionSnapshot -> DispatchContext -> Value -> FileReceipt -> IO (Either Text SiteFileEffect)),
    -- | Before a commit is sent to the site, check the dispatch the same way
    -- and reserve a commit on the expected parent. Answers the reserved
    -- record, or the one already reserved or settled for the operation.
    reserveGit :: !(ExecutionSnapshot -> DispatchContext -> Value -> WorkspaceCoordinate "git-object" -> IO (Either Text GitRecord)),
    -- | Before a process is sent to the site, check the dispatch the same way
    -- and reserve the process. Answers the reserved record, or the one
    -- already reserved or ended for the operation.
    reserveProcess :: !(ExecutionSnapshot -> DispatchContext -> Value -> IO (Either Text SiteProcess)),
    -- | Begin a transfer of one of this site's workspaces: it is ready at
    -- this grant's site, the actor's authority is current, the exact
    -- transfer action is granted, and it is frozen under the old owner.
    -- Answers the binding, with the proof once the fence is retained; a
    -- refusal answers the outcome to return.
    beginTransfer :: !(TransferIntent -> IO (Either FenceOutcome (WorkspaceBinding, Maybe FenceProof))),
    -- | Once the site has applied the transfer's fence: retain it, which
    -- needs every effect in the workspace settled.
    retainFence :: !(TransferIntent -> IO FenceOutcome),
    -- | Across a partition, once the transfer is begun and frozen and the
    -- site has recorded the pending fence it describes here: the transfer's
    -- partition record, naming that fence and an explicit base, which must
    -- be one of the repository's approved revisions. The successor then
    -- allocates its own workspace there.
    relocate :: !(TransferIntent -> WorkspaceCoordinate "git-object" -> Value -> IO (Either FenceOutcome PartitionProof)),
    -- | A write in one of this site's workspaces, by the session's current
    -- owner under its current epoch, with the exact write action granted.
    admitWrite :: !(WorkspaceRef -> WorkerSessionId -> AgentIdentity -> StateRevision "worker-owner" -> OperationId -> IO (Either Text ()))
  }

-- | A worker site's replacement once reserved.
data SiteFileEffect
  = -- | Reserved by this attempt or an earlier one, whose registration names
    -- the attempt the site's command belongs to and its routing.
    FileEffectReserved !FileRegistration
  | -- | The operation's receipt is already recorded.
    FileEffectRecorded !FileReceipt
  deriving stock (Eq, Show)

-- | What a worker's reservation will bind, known before the site prepares
-- it: the site names this workspace in every command it sends.
data WorkerWorkspace = WorkerWorkspace
  { request :: !WorkspaceRequest,
    workspace :: !WorkspaceRef,
    -- | For a session's follow-up or successor, the session's workspace at
    -- the site, which the site has already prepared. @request@ is then that
    -- workspace's request under the owner and epoch the assignment is
    -- admitted with.
    resumed :: !(Maybe WorkspaceBinding)
  }

-- | The admission a worker's site workspace gives an assignment: the
-- reserved binding, the bundle the site read at its base, and the
-- planned owner and epoch. The site and the worker build it alike, so the
-- admission a follow-up records is the one the site admits.
workerSiteAdmission :: WorkspaceSite -> SkillAssignment -> WorkerWorkspace -> WorkspaceBinding -> InstructionBundle -> WorkspaceAdmission
workerSiteAdmission site assignment planned binding instructions =
  WorkspaceAdmission
    { workspace = binding.workspace,
      bindingDigest = workspaceBindingDigest binding,
      runId = assignment.runId,
      assignmentId = assignment.selection.assignmentId,
      rootId = planned.request.rootId,
      owner = planned.request.owner,
      epoch = planned.request.epoch,
      instructions,
      filePolicy = Just LocalHostFilesV1,
      site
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
