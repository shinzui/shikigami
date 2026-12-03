-- | A machine's policy (plan 120, Milestone 2; ADR 0136): its local-operator
-- approvals file with a @machine@ section, sealed.
--
-- The policy is built only from the file. Nothing in the daemon reads the
-- stored-confirmation store, so an interactive confirmation never grants
-- anything on a machine.
module MachinePack.Policy
  ( MachinePolicy,
    HostedRepository (..),
    PolicyError (..),
    renderPolicyError,
    machinePolicy,
    loadMachinePolicy,
    policyRevision,
    containmentProfile,
    approvalOf,
    approvedPrincipals,
    allowedClasses,
  )
where

import Data.Aeson (object, (.=))
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import GHC.Records (HasField (..))
import MachinePack.Types (ContainmentProfile (..), OperationClass (..), PolicyRevision)
import MachinePack.Types qualified as Types
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Capability.Overlay (CapabilityId, capabilityIdText)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals qualified as Approvals
import Shikigami.Workspace.Value (processOutputBytesNumber, processSecondsNumber, workspaceCoordinate, workspaceCoordinateText, workspaceIdentityNumber)

-- | A repository the machine hosts, with the machine's own checkout.
data HostedRepository = HostedRepository
  { identity :: !RepositoryId,
    source :: !FilePath,
    -- | The approved selector: a commit or a reference.
    base :: !Text,
    placement :: !Approvals.WorkspacePlacement
  }
  deriving stock (Eq, Show)

-- | Constructor private; read through 'HasField' views (@containment@,
-- @ceilings@, @repositories@).
data MachinePolicy
  = MachinePolicy
      !Approvals.MachineSection
      !(Map RepositoryId HostedRepository)
      !(Map (AgentName, RepositoryId) Approvals.AgentApproval)
      !PolicyRevision

instance Show MachinePolicy where
  show policy = "MachinePolicy " <> show (Types.policyRevisionText (policyRevision policy))

instance HasField "containment" MachinePolicy Approvals.MachineContainment where
  getField (MachinePolicy section _ _ _) = section.containment

instance HasField "ceilings" MachinePolicy Approvals.MachineCeilings where
  getField (MachinePolicy section _ _ _) = section.ceilings

instance HasField "repositories" MachinePolicy [HostedRepository] where
  getField (MachinePolicy _ repositories _ _) = Map.elems repositories

data PolicyError
  = -- | The file has no @machine@ section; a missing file has none either.
    NoMachineSection
  | ApprovalsInvalid !Approvals.ApprovalsError
  deriving stock (Eq, Show)

renderPolicyError :: PolicyError -> Text
renderPolicyError = \case
  NoMachineSection -> "the approvals file has no machine section; add one (docs/user/local-operator.md, \"Serving a machine\")"
  ApprovalsInvalid problem -> Approvals.renderApprovalsError problem

machinePolicy :: Approvals.LocalApprovals -> Either PolicyError MachinePolicy
machinePolicy approvals = case approvals.machine of
  Nothing -> Left NoMachineSection
  Just section ->
    let repositories = Map.fromList [(repository.identity, hosted repository) | repository <- approvals.repositories]
        entries = Map.fromList [((entry.agent, entry.repository), entry) | entry <- approvals.approvals]
     in Right (MachinePolicy section repositories entries (revisionOf section repositories entries))
  where
    hosted repository =
      HostedRepository
        { identity = repository.identity,
          source = repository.source,
          base = repository.base,
          placement = repository.placement
        }

-- | 'Approvals.loadLocalApprovals' followed by 'machinePolicy'. The daemon
-- passes the local-host checkout resolver.
loadMachinePolicy :: Approvals.CheckoutResolver -> FilePath -> IO (Either PolicyError MachinePolicy)
loadMachinePolicy resolver path =
  either (Left . ApprovalsInvalid) machinePolicy <$> Approvals.loadLocalApprovals resolver path

-- | The digest of every decoded value, independent of list order.
policyRevision :: MachinePolicy -> PolicyRevision
policyRevision (MachinePolicy _ _ _ revision) = revision

-- | What the daemon reports in 'MachinePack.Protocol.MachineFacts'.
containmentProfile :: MachinePolicy -> ContainmentProfile
containmentProfile policy = case policy.containment of
  Approvals.NoProcessTools -> NoProcessProfile
  Approvals.SystemdProcess properties _ -> SystemdCgroupV2 properties

-- | How many distinct agents the file approves for any repository.
approvedPrincipals :: MachinePolicy -> Int
approvedPrincipals (MachinePolicy _ _ entries _) = Set.size (Set.map fst (Map.keysSet entries))

approvalOf :: MachinePolicy -> AgentName -> RepositoryId -> Maybe Approvals.AgentApproval
approvalOf (MachinePolicy _ _ entries _) agent repository = Map.lookup (agent, repository) entries

-- | ADR 0136's mapping from an approval's capabilities to operation classes.
-- @workspace.exec@ allows processes; check 9 of admission restricts them to
-- the entry's named rules. Provisioning, ownership and cleanup follow any of
-- the four.
allowedClasses :: Approvals.AgentApproval -> Set OperationClass
allowedClasses entry =
  let named = Set.map capabilityIdText entry.capabilities
      granted = Set.unions [classes | (capability, classes) <- mapping, capability `Set.member` named]
   in if Set.null granted then Set.empty else granted <> Set.fromList [ProvisionClass, OwnershipClass, CleanupClass]
  where
    mapping =
      [ ("workspace.read", Set.singleton ReadClass),
        ("workspace.edit", Set.singleton EditClass),
        ("workspace.git", Set.fromList [GitClass, IntegrationClass]),
        ("workspace.exec", Set.singleton ProcessClass)
      ]

-- The revision ----------------------------------------------------------------

revisionOf :: Approvals.MachineSection -> Map RepositoryId HostedRepository -> Map (AgentName, RepositoryId) Approvals.AgentApproval -> PolicyRevision
revisionOf section repositories entries =
  Types.policyRevision (workspaceCoordinate (versionedDigest "shikigami.machine-policy/1" canonical))
  where
    canonical =
      object
        [ "repositories" .= map repositoryValue (sortOn (repositoryIdText . (.identity)) (Map.elems repositories)),
          "approvals" .= map approvalValue (sortOn (\entry -> (agentNameText entry.agent, repositoryIdText entry.repository)) (Map.elems entries)),
          "machine" .= machineValue section
        ]
    repositoryValue repository =
      object
        [ "identity" .= repositoryIdText repository.identity,
          "source" .= repository.source,
          "base" .= repository.base,
          "placement" .= repository.placement
        ]
    approvalValue entry =
      object
        [ "agent" .= agentNameText entry.agent,
          "repository" .= repositoryIdText entry.repository,
          "capabilities" .= map capabilityText (Set.toAscList entry.capabilities),
          "rules" .= map ruleValue (sortOn (Approvals.ruleNameText . (.name)) entry.rules),
          "budget" .= entry.budget
        ]
    ruleValue (rule :: Approvals.ApprovedRule) =
      object
        [ "name" .= Approvals.ruleNameText rule.name,
          "program" .= Approvals.programPathText rule.program,
          "arguments" .= rule.arguments,
          "inherit" .= rule.inherit,
          "deadlineSeconds" .= Approvals.launchDeadlineSeconds rule.deadline,
          "outputBytes" .= Approvals.outputLimitBytes rule.outputLimit
        ]
    machineValue (machine :: Approvals.MachineSection) =
      object
        [ "containment" .= containmentValue machine.containment,
          "concurrentCommands" .= Approvals.commandConcurrencyNumber machine.ceilings.concurrentCommands,
          "processSeconds" .= processSecondsNumber machine.ceilings.processSeconds,
          "outputBytes" .= processOutputBytesNumber machine.ceilings.outputBytes,
          "diskBytes" .= Approvals.diskAllowanceBytes machine.ceilings.diskBytes
        ]
    containmentValue = \case
      Approvals.NoProcessTools -> object ["kind" .= ("no-process-tools" :: Text)]
      Approvals.SystemdProcess properties range ->
        object
          [ "kind" .= ("systemd-process" :: Text),
            "properties" .= workspaceCoordinateText properties,
            "firstId" .= workspaceIdentityNumber range.firstId,
            "lastId" .= workspaceIdentityNumber range.lastId
          ]
    capabilityText :: CapabilityId -> Text
    capabilityText = capabilityIdText
