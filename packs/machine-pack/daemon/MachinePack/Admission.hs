-- | Local admission (plan 120, Milestone 2; ADR 0136): the machine's own,
-- independent decision about one bound command.
--
-- 'admitCommand' is pure and total. It runs these checks in this order, and
-- the first that fails names the refusal (plan 122 relies on the order):
--
--  1. 'MalformedCommand': @issuedAt@ after @deadline@; a binding digest that
--     is not a SHA-256 digest; a 'Provision' with a base, or any other
--     operation without one; a tool dispatch whose claim generation is not
--     above the initial revision; a path that is not a valid workspace path.
--  2. 'DeadlinePassed': @deadline <= now@.
--  3. 'WrongMachine': the binding names another machine.
--  4. 'StaleEpoch': the epoch is below the workspace's applied fence. A
--     'FenceOwner' retried for the transfer that set the fence is admitted
--     with @retriedFence@, and the host answers it from the ledger.
--  5. 'UnknownRepository': the repository is not hosted; a 'Provision'
--     selector is neither the entry's base nor an exact commit; any other
--     operation's workspace is not provisioned at the binding's base; or an
--     'Integrate' names a workspace that is not provisioned here.
--  6. 'PrincipalNotApproved': no approval for the principal and repository.
--  7. 'OutsidePolicy': the operation's class is not allowed by the approval.
--  8. 'UnqualifiedContainment': a process operation on a machine with no
--     process profile.
--  9. 'OutsidePolicy' 'ProcessClass': a launch names no rule of the approval.
-- 10. 'CeilingExceeded': concurrency for work operations, then a launch's
--     seconds, then its output bytes.
--
-- Admission does not check disk; the host checks it at provisioning.
module MachinePack.Admission
  ( -- * Applied fences
    FenceView,
    AppliedFence (..),
    emptyFences,
    raiseFence,
    appliedFence,
    fenceEntries,

    -- * Admission
    AdmissionState (..),
    AdmittedCommand,
    Launch (..),
    admitCommand,
    isWorkOperation,
    exactCommit,
  )
where

import Control.Monad (forM_, unless, when)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import GHC.Records (HasField (..))
import MachinePack.Policy
import MachinePack.Protocol
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.Execution.Identity (OperationId)
import Shikigami.Repository (RepositoryId)
import Shikigami.StateRevision (StateRevision, initialRevision)
import Shikigami.Trust.LocalOperator.Approvals qualified as Approvals
import Shikigami.WorkerSession.Transfer (TransferIntent (..))
import Shikigami.Workspace.Instructions (validWorkspacePath)
import Shikigami.Workspace.Process (digestText)
import Shikigami.Workspace.Provider (Replacement (..))
import Shikigami.Workspace.Reference (WorkspaceRef)
import Shikigami.Workspace.Value (WorkspaceCoordinate, processOutputBytesNumber, processSecondsNumber, workspaceCoordinate, workspaceCoordinateText)

-- Applied fences ----------------------------------------------------------------

-- | The fence a workspace applied: the greatest @fencedBelow@ and the
-- transfer that set it.
data AppliedFence = AppliedFence {fencedBelow :: !(StateRevision "worker-owner"), transfer :: !OperationId}
  deriving stock (Eq, Show)

-- | Per workspace, the applied fence.
newtype FenceView = FenceView (Map WorkspaceRef AppliedFence)
  deriving stock (Eq, Show)

emptyFences :: FenceView
emptyFences = FenceView Map.empty

-- | Keep the maximum: a lower or equal fence changes nothing.
raiseFence :: FenceEnvelope -> FenceView -> FenceView
raiseFence fence (FenceView fences) = FenceView (Map.alter raise fence.workspace fences)
  where
    raise = \case
      Just current | current.fencedBelow >= fence.fencedBelow -> Just current
      _ -> Just AppliedFence {fencedBelow = fence.fencedBelow, transfer = fence.transfer}

appliedFence :: WorkspaceRef -> FenceView -> Maybe AppliedFence
appliedFence workspace (FenceView fences) = Map.lookup workspace fences

fenceEntries :: FenceView -> [(WorkspaceRef, AppliedFence)]
fenceEntries (FenceView fences) = Map.toList fences

-- Admission ---------------------------------------------------------------------

-- | What admission reads besides the policy: this machine, its applied
-- fences, the commands admitted and not yet settled, and the commit each
-- workspace was provisioned at.
data AdmissionState = AdmissionState
  { machine :: !MachineId,
    fences :: !FenceView,
    inFlight :: !Natural,
    provisioned :: !(Map WorkspaceRef (WorkspaceCoordinate "git-object"))
  }
  deriving stock (Eq, Show)

-- | A command the machine admitted. Constructor private, no 'Generic', no
-- @FromJSON@: only 'admitCommand' builds one. Read through 'HasField' views.
data AdmittedCommand
  = AdmittedCommand
      !CommandEnvelope
      !OperationClass
      !HostedRepository
      !(Maybe (Approvals.ApprovedRule, Launch))
      !Bool
      !(Maybe (WorkspaceCoordinate "git-object"))
      !UTCTime

-- | The limits a launch runs with: what it asked for, or for a limit it
-- left out, the smaller of its rule's and the machine's.
data Launch = Launch {seconds :: !Natural, outputBytes :: !Natural}
  deriving stock (Eq, Show)

instance Show AdmittedCommand where
  show admitted = "AdmittedCommand " <> show admitted.operationClass <> " <protected>"

instance HasField "envelope" AdmittedCommand CommandEnvelope where getField (AdmittedCommand envelope _ _ _ _ _ _) = envelope

instance HasField "operationClass" AdmittedCommand OperationClass where getField (AdmittedCommand _ class' _ _ _ _ _) = class'

instance HasField "repository" AdmittedCommand HostedRepository where getField (AdmittedCommand _ _ repository _ _ _ _) = repository

-- | The approved rule, for a 'LaunchProcess' only.
instance HasField "rule" AdmittedCommand (Maybe Approvals.ApprovedRule) where getField (AdmittedCommand _ _ _ rule _ _ _) = fst <$> rule

-- | The limits an admitted 'LaunchProcess' runs with.
instance HasField "launch" AdmittedCommand (Maybe Launch) where getField (AdmittedCommand _ _ _ rule _ _ _) = snd <$> rule

-- | A 'FenceOwner' retried for the transfer that set the applied fence.
instance HasField "retriedFence" AdmittedCommand Bool where getField (AdmittedCommand _ _ _ _ retried _ _) = retried

-- | For a 'Provision' of an exact commit other than the entry's base.
instance HasField "explicitBase" AdmittedCommand (Maybe (WorkspaceCoordinate "git-object")) where getField (AdmittedCommand _ _ _ _ _ base _) = base

instance HasField "admittedAt" AdmittedCommand UTCTime where getField (AdmittedCommand _ _ _ _ _ _ at) = at

admitCommand :: MachinePolicy -> AdmissionState -> UTCTime -> CommandEnvelope -> Either MachineRefusal AdmittedCommand
admitCommand policy state now envelope = do
  let binding = envelope.binding
      operation = envelope.operation
      class' = operationClass operation
  -- 1
  when (envelope.issuedAt > envelope.deadline) (Left MalformedCommand)
  -- A process receipt must repeat the digest, and one that is not a digest
  -- could never be retained.
  unless (digestText (workspaceCoordinateText binding.bindingDigest)) (Left MalformedCommand)
  unless (basePresenceValid operation binding.base) (Left MalformedCommand)
  case binding.origin of
    ToolDispatch _ _ _ generation -> unless (generation > initialRevision) (Left MalformedCommand)
    SiteControl _ -> pure ()
  unless (pathsValid operation) (Left MalformedCommand)
  -- 2
  when (envelope.deadline <= now) (Left DeadlinePassed)
  -- 3
  when (binding.machine /= state.machine) (Left WrongMachine)
  -- 4
  retried <- case appliedFence binding.workspace state.fences of
    Just fence
      | binding.epoch < fence.fencedBelow ->
          if retriesFence operation fence then Right True else Left StaleEpoch
    _ -> Right False
  -- 5
  repository <- maybe (Left UnknownRepository) Right (hostedRepository policy binding.repository)
  explicitBase <- case operation of
    Provision selector
      | baseSelectorText selector == repository.base -> Right Nothing
      | Just commit <- exactCommit (baseSelectorText selector) -> Right (Just commit)
      | otherwise -> Left UnknownRepository
    _ -> do
      unless (provisionedAt binding.workspace binding.base) (Left UnknownRepository)
      forM_ (integrated operation) \workspace ->
        when (isNothing (Map.lookup workspace state.provisioned)) (Left UnknownRepository)
      pure Nothing
  -- 6
  entry <- maybe (Left PrincipalNotApproved) Right (approvalOf policy binding.principal binding.repository)
  -- 7
  unless (class' `Set.member` allowedClasses entry) (Left (OutsidePolicy class'))
  -- 8
  when (class' == ProcessClass && policy.containment == Approvals.NoProcessTools) (Left UnqualifiedContainment)
  -- 9
  rule <- case operation of
    LaunchProcess name _ -> maybe (Left (OutsidePolicy ProcessClass)) (Right . Just) (findRule name entry)
    _ -> Right Nothing
  -- 10
  let ceilings = policy.ceilings
  when (isWorkOperation operation && state.inFlight >= Approvals.commandConcurrencyNumber ceilings.concurrentCommands) (Left (CeilingExceeded ConcurrentCommands))
  launched <- case (operation, rule) of
    (LaunchProcess _ input, Just approved) -> do
      let seconds = min (Approvals.launchDeadlineSeconds approved.deadline) (fromIntegral (processSecondsNumber ceilings.processSeconds))
          bytes = min (Approvals.outputLimitBytes approved.outputLimit) (fromIntegral (processOutputBytesNumber ceilings.outputBytes))
      when (maybe False (> seconds) (launchSeconds input)) (Left (CeilingExceeded ProcessSeconds))
      when (maybe False (> bytes) (launchOutputBytes input)) (Left (CeilingExceeded OutputBytes))
      pure (Just (approved, Launch {seconds = fromMaybe seconds (launchSeconds input), outputBytes = fromMaybe bytes (launchOutputBytes input)}))
    _ -> pure Nothing
  pure (AdmittedCommand envelope class' repository launched retried explicitBase now)
  where
    provisionedAt workspace base = case (Map.lookup workspace state.provisioned, base) of
      (Just recorded, Just bound) -> recorded == bound
      _ -> False
    findRule name entry = case filter (\approved -> approved.name == name) entry.rules of
      approved : _ -> Just approved
      [] -> Nothing

hostedRepository :: MachinePolicy -> RepositoryId -> Maybe HostedRepository
hostedRepository policy repository = case filter (\hosted -> hosted.identity == repository) policy.repositories of
  hosted : _ -> Just hosted
  [] -> Nothing

-- | Step 1: 'Provision' carries no base; every other operation carries the
-- provisioned commit.
basePresenceValid :: MachineOperation -> Maybe (WorkspaceCoordinate "git-object") -> Bool
basePresenceValid operation base = case operation of
  Provision _ -> isNothing base
  ReadFile _ _ -> present
  ListFiles _ _ -> present
  ReplaceFile _ -> present
  LaunchProcess _ _ -> present
  ObserveProcess -> present
  CancelProcess -> present
  GitStatus -> present
  GitDiff _ -> present
  GitCommit _ -> present
  Integrate _ -> present
  FenceOwner _ -> present
  AdmitWrite _ -> present
  Cleanup -> present
  where
    present = not (isNothing base)

-- | Step 1: every path an operation names is a valid workspace path. A
-- listing prefix may be empty, which lists from the root.
pathsValid :: MachineOperation -> Bool
pathsValid = \case
  Provision _ -> True
  ReadFile path _ -> validWorkspacePath (workspaceCoordinateText path)
  ListFiles prefix _ -> Text.null (workspaceCoordinateText prefix) || validWorkspacePath (workspaceCoordinateText prefix)
  ReplaceFile Replacement {path} -> validWorkspacePath (workspaceCoordinateText path)
  LaunchProcess _ _ -> True
  ObserveProcess -> True
  CancelProcess -> True
  GitStatus -> True
  GitDiff _ -> True
  GitCommit _ -> True
  Integrate _ -> True
  FenceOwner _ -> True
  AdmitWrite _ -> True
  Cleanup -> True

-- | Step 4's exception: the same transfer's fence, retried.
retriesFence :: MachineOperation -> AppliedFence -> Bool
retriesFence operation fence = case operation of
  FenceOwner intent -> intent.operationId == fence.transfer
  Provision _ -> False
  ReadFile _ _ -> False
  ListFiles _ _ -> False
  ReplaceFile _ -> False
  LaunchProcess _ _ -> False
  ObserveProcess -> False
  CancelProcess -> False
  GitStatus -> False
  GitDiff _ -> False
  GitCommit _ -> False
  Integrate _ -> False
  AdmitWrite _ -> False
  Cleanup -> False

-- | Step 5: the other workspaces an 'Integrate' names.
integrated :: MachineOperation -> [WorkspaceRef]
integrated = \case
  Integrate workspaces -> NonEmpty.toList workspaces
  Provision _ -> []
  ReadFile _ _ -> []
  ListFiles _ _ -> []
  ReplaceFile _ -> []
  LaunchProcess _ _ -> []
  ObserveProcess -> []
  CancelProcess -> []
  GitStatus -> []
  GitDiff _ -> []
  GitCommit _ -> []
  FenceOwner _ -> []
  AdmitWrite _ -> []
  Cleanup -> []

-- | The operations that do work and so count against the concurrency
-- ceiling. The control operations are never refused for concurrency.
isWorkOperation :: MachineOperation -> Bool
isWorkOperation = \case
  Provision _ -> True
  ReadFile _ _ -> True
  ListFiles _ _ -> True
  ReplaceFile _ -> True
  LaunchProcess _ _ -> True
  GitStatus -> True
  GitDiff _ -> True
  GitCommit _ -> True
  Integrate _ -> True
  ObserveProcess -> False
  CancelProcess -> False
  FenceOwner _ -> False
  AdmitWrite _ -> False
  Cleanup -> False

-- | A full lowercase hexadecimal object id, 40 or 64 characters.
exactCommit :: Text -> Maybe (WorkspaceCoordinate "git-object")
exactCommit value
  | Text.length value `elem` [40, 64] && Text.all (\c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) value = Just (workspaceCoordinate value)
  | otherwise = Nothing
