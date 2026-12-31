module Main (main) where

import Shikigami.ActionRecordStoreSpec qualified as ActionRecordStoreSpec
import Shikigami.AdaptiveDeliverySpec qualified as AdaptiveDeliverySpec
import Shikigami.AdaptiveWorkflowSpec qualified as AdaptiveWorkflowSpec
import Shikigami.AgentRun.IndexSpec qualified as IndexSpec
import Shikigami.AgentRun.LedgerSpec qualified as LedgerSpec
import Shikigami.AgentWorkflowSpec qualified as AgentWorkflowSpec
import Shikigami.AppSpec qualified as AppSpec
import Shikigami.ApprovalObservationSpec qualified as ApprovalObservationSpec
import Shikigami.CampaignRecoverySpec qualified as Campaign
import Shikigami.CodingAgentFlowSpec qualified as CodingAgentFlowSpec
import Shikigami.ConversationRoundSpec qualified as ConversationRoundSpec
import Shikigami.DecisionEvidenceSpec qualified as DecisionEvidenceSpec
import Shikigami.DecisionExecutionSpec qualified as DecisionExecutionSpec
import Shikigami.DecisionWorkflowSpec qualified as DecisionWorkflowSpec
import Shikigami.DeclaredToolFlowSpec qualified as DeclaredToolFlowSpec
import Shikigami.DelegationBudgetSpec qualified as DelegationBudgetSpec
import Shikigami.DirectoryStoreSpec qualified as DirectoryStoreSpec
import Shikigami.ExecutionInstanceSpec qualified as ExecutionInstanceSpec
import Shikigami.ExecutionResourcesSpec qualified as ExecutionResourcesSpec
import Shikigami.ExecutionSelectionWorkflowSpec qualified as ExecutionSelectionWorkflowSpec
import Shikigami.ExecutionTranscriptSpec qualified as ExecutionTranscriptSpec
import Shikigami.FlowLifecycleSpec qualified as FlowLifecycleSpec
import Shikigami.GrantStoreSpec qualified as GrantStoreSpec
import Shikigami.MandateStoreSpec qualified as MandateStoreSpec
import Shikigami.McpStdioFixture (fixtureMain)
import Shikigami.Migrations.TestSupport (withShikigamiMigratedSuite)
import Shikigami.ObjectiveCheckpointSpec qualified as ObjectiveCheckpointSpec
import Shikigami.ObjectiveStoreSpec qualified as ObjectiveStoreSpec
import Shikigami.ObjectiveTrackerStoreSpec qualified as ObjectiveTrackerStoreSpec
import Shikigami.ObjectiveWorkflowSpec qualified as ObjectiveWorkflowSpec
import Shikigami.PlaybookAdmissionSpec qualified as PlaybookAdmissionSpec
import Shikigami.ProfileResolutionSpec qualified as ProfileResolutionSpec
import Shikigami.RemoteMcpWorkflowSpec qualified as RemoteMcpWorkflowSpec
import Shikigami.RepositoryEvidenceSpec qualified as RepositoryEvidenceSpec
import Shikigami.RouterWorkflowSpec qualified as RouterWorkflowSpec
import Shikigami.RunEvidenceSpec qualified as RunEvidenceSpec
import Shikigami.SpikeWorkflowSpec qualified as SpikeWorkflowSpec
import Shikigami.TypeSafeDecisionWorkflowSpec qualified as TypeSafeDecisionWorkflowSpec
import Shikigami.WorkerSessionCapabilitySpec qualified as WorkerSessionCapabilitySpec
import Shikigami.WorkerSessionHandoffSpec qualified as WorkerSessionHandoffSpec
import Shikigami.WorkerSessionSpec qualified as WorkerSessionSpec
import Shikigami.WorkerSessionStoreSpec qualified as WorkerSessionStoreSpec
import Shikigami.WorkflowInputSpec qualified as WorkflowInputSpec
import Shikigami.WorkflowVersioningSpec qualified as WorkflowVersioningSpec
import Shikigami.WorkspaceProcessProfileStoreSpec qualified as WorkspaceProcessProfileStoreSpec
import Shikigami.WorkspaceTransferSpec qualified as WorkspaceTransferSpec
import System.Environment (getArgs)
import Test.Tasty (defaultMain, testGroup)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--objective-commit-and-exit"] -> ObjectiveStoreSpec.crashWriter
    ["--tracker-commit-and-exit"] -> ObjectiveTrackerStoreSpec.crashWriter
    ["--installed-judgment", operator, worker, agents] -> TypeSafeDecisionWorkflowSpec.qualifyInstalled operator worker agents
    _ | Just server <- fixtureMain args -> server
    _ -> suite

suite :: IO ()
suite = withShikigamiMigratedSuite \databaseFixture -> do
  campaign <- Campaign.tests databaseFixture
  defaultMain
    ( testGroup
        "shikigami postgres"
        [ AppSpec.tests databaseFixture,
          ApprovalObservationSpec.tests databaseFixture,
          AdaptiveDeliverySpec.tests databaseFixture,
          AdaptiveWorkflowSpec.tests databaseFixture,
          WorkflowInputSpec.tests databaseFixture,
          MandateStoreSpec.tests databaseFixture,
          ObjectiveStoreSpec.tests databaseFixture,
          ObjectiveTrackerStoreSpec.tests databaseFixture,
          ObjectiveCheckpointSpec.tests databaseFixture,
          ObjectiveWorkflowSpec.tests databaseFixture,
          IndexSpec.tests databaseFixture,
          LedgerSpec.tests databaseFixture,
          AgentWorkflowSpec.tests databaseFixture,
          ConversationRoundSpec.tests databaseFixture,
          DecisionExecutionSpec.tests databaseFixture,
          DecisionEvidenceSpec.tests databaseFixture,
          DecisionWorkflowSpec.tests databaseFixture,
          TypeSafeDecisionWorkflowSpec.tests databaseFixture,
          DelegationBudgetSpec.tests databaseFixture,
          ExecutionInstanceSpec.tests databaseFixture,
          ExecutionResourcesSpec.tests databaseFixture,
          ExecutionSelectionWorkflowSpec.tests databaseFixture,
          ExecutionTranscriptSpec.tests databaseFixture,
          WorkerSessionStoreSpec.tests databaseFixture,
          WorkerSessionSpec.tests databaseFixture,
          WorkerSessionHandoffSpec.tests databaseFixture,
          WorkspaceTransferSpec.tests databaseFixture,
          WorkspaceProcessProfileStoreSpec.tests databaseFixture,
          WorkerSessionCapabilitySpec.tests databaseFixture,
          DirectoryStoreSpec.tests databaseFixture,
          FlowLifecycleSpec.tests databaseFixture,
          CodingAgentFlowSpec.tests databaseFixture,
          campaign,
          PlaybookAdmissionSpec.tests databaseFixture,
          DeclaredToolFlowSpec.tests databaseFixture,
          RemoteMcpWorkflowSpec.tests databaseFixture,
          GrantStoreSpec.tests databaseFixture,
          ActionRecordStoreSpec.tests databaseFixture,
          ProfileResolutionSpec.tests databaseFixture,
          RouterWorkflowSpec.tests databaseFixture,
          RepositoryEvidenceSpec.tests databaseFixture,
          RunEvidenceSpec.tests databaseFixture,
          SpikeWorkflowSpec.tests databaseFixture,
          WorkflowVersioningSpec.tests databaseFixture
        ]
    )
