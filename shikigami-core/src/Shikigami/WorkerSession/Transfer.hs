{-# LANGUAGE DataKinds #-}

-- | Consumer contracts for authoritative workspace fencing and objective
-- ownership. These adapters do not supply the separately owned real providers.
module Shikigami.WorkerSession.Transfer
  ( WorkspaceRef (..),
    TransferIntent (..),
    FenceProof (..),
    FenceOutcome (..),
    PartitionProof (..),
    OwnershipReceipt (..),
    OwnershipOutcome (..),
    WorkspaceProvider (..),
    OwnershipProvider (..),
    transferFingerprint,
    ownershipFingerprint,
    matchesFence,
    matchesPartition,
    matchesOwnership,
  )
where

import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (ExecutionRootId, OperationId)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude
import Shikigami.StateRevision
import Shikigami.WorkerSession.Checkpoint (ObjectiveVersion (..))
import Shikigami.WorkerSession.Input
import Shikigami.WorkerSession.Types (ObjectiveRef, WorkerSessionId)
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Value (WorkspaceCoordinate)

data TransferIntent = TransferIntent
  { format :: !(FormatVersion "transfer-intent"),
    sessionId :: !WorkerSessionId,
    objective :: !ObjectiveRef,
    actor :: !AgentIdentity,
    operationId :: !OperationId,
    expected :: !ObjectiveVersion,
    oldOwner :: !AgentIdentity,
    newOwner :: !AgentIdentity,
    newWorker :: !AgentName,
    oldEpoch :: !(StateRevision "worker-owner"),
    newEpoch :: !(StateRevision "worker-owner"),
    rootId :: !ExecutionRootId,
    workspace :: !WorkspaceRef
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data FenceProof = FenceProof
  { format :: !(FormatVersion "workspace-fence"),
    workspace :: !WorkspaceRef,
    operationId :: !OperationId,
    fingerprint :: !(WorkerCommitment "workspace-fence"),
    oldEpoch :: !(StateRevision "worker-owner"),
    newEpoch :: !(StateRevision "worker-owner"),
    receipt :: !ProviderReceipt
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | 'SupersededAcrossPartition' is not a settled fence: the former writer
-- was never proven stopped. Its successor works in a new workspace at an
-- explicit base, and the former workspace stays frozen until its site applies
-- the pending fence (plan 122). Every consumer that requires a settled fence
-- treats it as unresolved.
data FenceOutcome = FencedAndSettled !FenceProof | FenceUnresolved | FenceConflict | FenceUnavailable | SupersededAcrossPartition !PartitionProof
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | The record of a transfer away from an unreachable site.
data PartitionProof = PartitionProof
  { format :: !(FormatVersion "workspace-partition"),
    -- | The superseded workspace.
    workspace :: !WorkspaceRef,
    -- | The transfer.
    operationId :: !OperationId,
    fingerprint :: !(WorkerCommitment "workspace-fence"),
    oldEpoch :: !(StateRevision "worker-owner"),
    newEpoch :: !(StateRevision "worker-owner"),
    -- | Names the pending fence the site applies when it returns.
    pendingFence :: !ProviderReceipt,
    explicitBase :: !(WorkspaceCoordinate "git-object"),
    -- | The successor's new workspace.
    successor :: !WorkspaceRef
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data OwnershipReceipt = OwnershipReceipt
  { format :: !(FormatVersion "ownership-receipt"),
    objective :: !ObjectiveRef,
    operationId :: !OperationId,
    fingerprint :: !(WorkerCommitment "ownership"),
    revision :: !(StateRevision "objective")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data OwnershipOutcome = OwnershipAccepted !OwnershipReceipt | OwnershipConflict | OwnershipUnresolved | OwnershipUnavailable
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data WorkspaceProvider = WorkspaceProvider
  { -- Must fence former writes before returning settled, including processes
    -- already executing. Expiry alone returns unresolved. The operation is
    -- deduplicated; retries reconcile rather than allocating a new workspace.
    reconcile :: !(TransferIntent -> IO FenceOutcome),
    -- Every real write requires both fresh current-session authority and a
    -- conditional provider epoch check at the effect boundary. A text epoch
    -- supplied by a model is not an authorization grant.
    admitWrite :: !(WorkspaceRef -> WorkerSessionId -> AgentIdentity -> StateRevision "worker-owner" -> OperationId -> IO (Either Text ()))
  }

newtype OwnershipProvider = OwnershipProvider
  { -- Deduplicate before checking expected versions. An accepted update must
    -- change the owner and epoch atomically, preserve accepted evidence and
    -- reject stale concurrent checkpoint updates that would restore an owner.
    transfer :: TransferIntent -> FenceProof -> IO OwnershipOutcome
  }

transferFingerprint :: TransferIntent -> WorkerCommitment "workspace-fence"
transferFingerprint intent = workerCommitmentFor "shikigami.worker-session-transfer/1" (toJSON intent)

ownershipFingerprint :: TransferIntent -> FenceProof -> WorkerCommitment "ownership"
ownershipFingerprint intent proof = workerCommitmentFor "shikigami.worker-session-owner/1" (toJSON (intent, proof))

matchesFence :: TransferIntent -> FenceProof -> Bool
matchesFence intent proof =
  proof.format == V1
    && proof.workspace == intent.workspace
    && proof.operationId == intent.operationId
    && proof.fingerprint == transferFingerprint intent
    && proof.oldEpoch == intent.oldEpoch
    && proof.newEpoch == intent.newEpoch
    && providerReceiptText proof.receipt /= ""

-- | The proof records this transfer, and its successor is a different
-- workspace.
matchesPartition :: TransferIntent -> PartitionProof -> Bool
matchesPartition intent proof =
  proof.format == V1
    && proof.workspace == intent.workspace
    && proof.operationId == intent.operationId
    && proof.fingerprint == transferFingerprint intent
    && proof.oldEpoch == intent.oldEpoch
    && proof.newEpoch == intent.newEpoch
    && providerReceiptText proof.pendingFence /= ""
    && proof.successor /= intent.workspace

matchesOwnership :: TransferIntent -> FenceProof -> OwnershipReceipt -> Bool
matchesOwnership intent proof receipt =
  matchesFence intent proof
    && receipt.format == V1
    && receipt.objective == intent.objective
    && receipt.operationId == intent.operationId
    && receipt.fingerprint == ownershipFingerprint intent proof
    && receipt.revision > intent.expected.revision
