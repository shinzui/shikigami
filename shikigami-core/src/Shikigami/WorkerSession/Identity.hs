{-# LANGUAGE DataKinds #-}

-- | Assignment children are keyed by the retained session, rather than the
-- coordinator's current workflow generation or epoch.
module Shikigami.WorkerSession.Identity
  ( sessionWorkflowId,
    sessionWorkflowName,
    assignmentDelegationKey,
    assignmentChildWorkflowIdV2,
  )
where

import Data.List.NonEmpty (NonEmpty (..))
import Keiro.Workflow.Types (WorkflowId, WorkflowName)
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Delegate (delegatedWorkflowIdV2)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Prelude
import Shikigami.WorkerSession.Types (AssignmentId (..), WorkerSessionId (..))
import Shikigami.Workflow.Identity (checkWorkflowId, knownWorkflowName, scopedWorkflowId)

-- | The session id itself. A session id is any text, so one that Keiro would
-- refuse as a workflow id is escaped instead.
sessionWorkflowId :: WorkerSessionId -> WorkflowId
sessionWorkflowId session = either (const (scopedWorkflowId ("worker-session" :| []) session.value)) id (checkWorkflowId session.value)

sessionWorkflowName :: WorkflowName
sessionWorkflowName = knownWorkflowName "shikigami.worker-session"

assignmentDelegationKey :: AssignmentId -> DeclarationCoordinate "delegation-key"
assignmentDelegationKey assignment = declarationCoordinate assignment.value

assignmentChildWorkflowIdV2 :: WorkerSessionId -> AgentName -> AssignmentId -> WorkflowId
assignmentChildWorkflowIdV2 session target assignment =
  delegatedWorkflowIdV2 (sessionWorkflowId session) target (assignmentDelegationKey assignment)
