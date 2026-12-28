{-# LANGUAGE DataKinds #-}

-- | Protected allocation metadata. These values are not workflow journal input
-- and confer no read, mutation, process or transfer authority.
module Shikigami.Workspace.Types
  ( WorkspaceId,
    parseWorkspaceId,
    workspaceIdFromUUID,
    workspaceIdText,
    newWorkspaceId,
    WorkspaceRequest (..),
    WorkspaceBinding (..),
    AllocationState (..),
    WorkspaceError (..),
    workspaceBindingDigest,
    matchesWorkspaceAdmission,
    laterAdmissionPolicy,
  )
where

import Data.Aeson (object, withObject, withText, (.:), (.:?), (.=))
import Data.Bifunctor (first)
import Data.KindID.V7 qualified as KindID
import Data.Text qualified as Text
import Data.UUID (UUID)
import Keiro.Workflow.Types (WorkflowId, unWorkflowId)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (ExecutionRootId)
import Shikigami.Prelude hiding ((.=))
import Shikigami.Repository (RepositoryId, repositoryId, repositoryIdText)
import Shikigami.StateRevision
import Shikigami.WorkerSession.Transfer (WorkspaceRef)
import Shikigami.WorkerSession.Types (AssignmentId, WorkerSessionId)
import Shikigami.Workflow.Identity (parseWorkflowId)
import Shikigami.Workspace.Instructions (WorkspaceAdmission (..), bundleBase, bundleRepository, transferableFilePolicy)
import Shikigami.Workspace.SiteValue (WorkspaceSite (..), isCentralSite)
import Shikigami.Workspace.Value

-- | The allocated workspace outlives its initial run/assignment and can retain
-- its physical locator through handoff. Its entity identity is separate.
newtype WorkspaceId = WorkspaceId (KindID.KindID "shikigami_workspace")
  deriving stock (Eq, Ord, Show)

parseWorkspaceId :: Text -> Either Text WorkspaceId
parseWorkspaceId input = do
  value <- first (const "invalid workspace ID encoding or prefix") (KindID.parseText @"shikigami_workspace" input)
  case KindID.checkKindID value of
    Just _ -> Left "workspace ID requires UUIDv7"
    Nothing
      | KindID.toText value == input -> Right (WorkspaceId value)
      | otherwise -> Left "workspace ID requires canonical encoding"

-- | Capture an allocator's UUID through the same version/variant contract.
workspaceIdFromUUID :: UUID -> Either Text WorkspaceId
workspaceIdFromUUID uuid =
  let value = KindID.decorateKindID @"shikigami_workspace" uuid
   in case KindID.checkKindID value of
        Just _ -> Left "workspace ID requires UUIDv7"
        Nothing -> Right (WorkspaceId value)

workspaceIdText :: WorkspaceId -> Text
workspaceIdText (WorkspaceId value) = KindID.toText value

newWorkspaceId :: IO WorkspaceId
newWorkspaceId = WorkspaceId <$> KindID.genKindID @"shikigami_workspace"

instance ToJSON WorkspaceId where
  toJSON = toJSON . workspaceIdText
  toEncoding = toEncoding . workspaceIdText

instance FromJSON WorkspaceId where
  parseJSON = withText "workspace ID" (either (fail . Text.unpack) pure . parseWorkspaceId)

data WorkspaceRequest = WorkspaceRequest
  { runId :: !WorkflowId,
    assignment :: !(Maybe (WorkerSessionId, AssignmentId)),
    rootId :: !ExecutionRootId,
    principal :: !AgentIdentity,
    owner :: !AgentIdentity,
    epoch :: !(StateRevision "worker-owner")
  }
  deriving stock (Eq, Generic)

instance ToJSON WorkspaceRequest where
  toJSON value = object ["runId" .= unWorkflowId value.runId, "assignment" .= value.assignment, "rootId" .= value.rootId, "principal" .= value.principal, "owner" .= value.owner, "epoch" .= value.epoch]

instance FromJSON WorkspaceRequest where
  parseJSON = withObject "WorkspaceRequest" \fields -> WorkspaceRequest <$> (fields .: "runId" >>= parseWorkflowId) <*> fields .:? "assignment" <*> fields .: "rootId" <*> fields .: "principal" <*> fields .: "owner" <*> fields .: "epoch"

instance Show WorkspaceRequest where show _ = "WorkspaceRequest <protected>"

data WorkspaceBinding = WorkspaceBinding
  { id :: !WorkspaceId,
    request :: !WorkspaceRequest,
    workspace :: !WorkspaceRef,
    repository :: !(RepositoryId),
    base :: !(WorkspaceCoordinate "git-object"),
    policyRevision :: !(WorkspaceCoordinate "policy-identity"),
    storageRoot :: !(WorkspaceLocator "storage-root"),
    source :: !(WorkspaceLocator "repository-source"),
    -- | Where the workspace's files live. A central binding omits it, so its
    -- JSON and its digest are what they were before sites existed.
    site :: !WorkspaceSite
  }
  deriving stock (Eq, Generic)

instance ToJSON WorkspaceBinding where
  toJSON value =
    object
      ( [ "id" .= value.id,
          "request" .= value.request,
          "workspace" .= value.workspace,
          "repository" .= value.repository,
          "base" .= value.base,
          "policyRevision" .= value.policyRevision,
          "storageRoot" .= value.storageRoot,
          "source" .= value.source
        ]
          <> ["site" .= value.site | not (isCentralSite value.site)]
      )

instance FromJSON WorkspaceBinding where
  parseJSON = withObject "WorkspaceBinding" \fields ->
    WorkspaceBinding
      <$> fields .: "id"
      <*> fields .: "request"
      <*> fields .: "workspace"
      <*> fields .: "repository"
      <*> fields .: "base"
      <*> fields .: "policyRevision"
      <*> fields .: "storageRoot"
      <*> fields .: "source"
      <*> (fields .:? "site" >>= maybe (pure CentralSite) pure)

instance Show WorkspaceBinding where show _ = "WorkspaceBinding <protected>"

data AllocationState = Reserved | Ready
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data WorkspaceError = InvalidWorkspaceRequest | WorkspaceBindingConflict | WorkspaceMissing | WorkspaceAllocationRefused
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | Protected snapshot correlation, distinct from an allocation completion marker.
workspaceBindingDigest :: WorkspaceBinding -> WorkspaceCoordinate "binding-digest"
workspaceBindingDigest = workspaceCoordinate . versionedDigest "shikigami.workspace-binding/1" . toJSON

-- | The file policy under which another run than the allocating one is
-- admitted to a workspace: the transferable policy centrally, and the
-- site's own policy at a site, whose files the site edits.
laterAdmissionPolicy :: WorkspaceBinding -> WorkspaceAdmission -> Bool
laterAdmissionPolicy binding admission
  | isCentralSite binding.site = admission.filePolicy == Just transferableFilePolicy
  | otherwise = admission.filePolicy == Just LocalHostFilesV1

-- Pure shape only. Successor authority additionally requires its exact retained
-- admission and current session/owner checks in TransferStore at the IO boundary.
matchesWorkspaceAdmission :: WorkspaceBinding -> WorkspaceAdmission -> Bool
matchesWorkspaceAdmission binding admission =
  admission.workspace == binding.workspace
    && admission.bindingDigest == workspaceBindingDigest binding
    && admission.rootId == binding.request.rootId
    && admission.site == binding.site
    && bundleRepository admission.instructions == binding.repository
    && bundleBase admission.instructions == binding.base
    && ( (admission.runId == binding.request.runId && admission.owner == binding.request.owner && admission.epoch == binding.request.epoch)
           || (laterAdmissionPolicy binding admission && admission.epoch >= binding.request.epoch && (admission.epoch /= binding.request.epoch || admission.owner == binding.request.owner) && revisionNumber admission.epoch < 9223372036854775808 && admission.runId /= binding.request.runId && unWorkflowId admission.runId /= "")
       )
