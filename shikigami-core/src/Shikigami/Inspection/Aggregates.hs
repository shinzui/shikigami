-- | Explicit display authority, independent of protected payload/snapshot JSON.
module Shikigami.Inspection.Aggregates (aggregateCatalog, topologyAggregateCatalog) where

import Data.Aeson (object, (.=))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Keiki.Core ((!))
import Keiro.Inspection.Aggregate (AggregateInspector (..), AggregateInspectors, SomeAggregateInspector (..), aggregateInspector, aggregateInspectors)
import Keiro.Stream (categoryText)
import Shikigami.ExecutionLifecycle.Generated.EventStream (executionLifecycleCategory, executionLifecycleEventStream)
import Shikigami.Generated.Inspection qualified as Generated
import Shikigami.MandateLifecycle.Generated.EventStream (mandateLifecycleCategory, mandateLifecycleEventStream)
import Shikigami.ObjectiveLifecycle.Generated.EventStream (objectiveLifecycleCategory, objectiveLifecycleEventStream)
import Shikigami.ObjectiveTurnAdmission.Generated.EventStream (objectiveTurnAdmissionCategory, objectiveTurnAdmissionEventStream)
import Shikigami.RunEvidence.Generated.EventStream (runEvidenceCategory, runEvidenceEventStream)
import Shikigami.WorkerSessionLifecycle.Generated.EventStream (workerSessionLifecycleCategory, workerSessionLifecycleEventStream)

-- Duplicate descriptors are a startup definition failure. Each display has an
-- explicit allowlist; adding a register never makes it public automatically.
aggregateCatalog :: AggregateInspectors
aggregateCatalog =
  either (error . Text.unpack) id $
    aggregateInspectors
      [ SomeAggregateInspector $
          aggregateInspector "ExecutionLifecycle" executionLifecycleEventStream executionLifecycleCategory \_ registers ->
            object
              [ "executionId" .= (registers ! #executionId),
                "revision" .= (registers ! #revision),
                "pendingReceipts" .= (registers ! #pendingReceipts)
              ],
        SomeAggregateInspector $
          aggregateInspector "WorkerSessionLifecycle" workerSessionLifecycleEventStream workerSessionLifecycleCategory \_ registers ->
            object ["sessionId" .= (registers ! #sessionId), "revision" .= (registers ! #revision)],
        SomeAggregateInspector $
          aggregateInspector "MandateLifecycle" mandateLifecycleEventStream mandateLifecycleCategory \_ registers ->
            object ["mandateId" .= (registers ! #mandateId), "revision" .= (registers ! #revision)],
        SomeAggregateInspector $
          aggregateInspector "ObjectiveLifecycle" objectiveLifecycleEventStream objectiveLifecycleCategory \_ registers ->
            object ["objectiveId" .= (registers ! #objectiveId), "revision" .= (registers ! #revision)],
        SomeAggregateInspector $
          aggregateInspector "ObjectiveTurnAdmission" objectiveTurnAdmissionEventStream objectiveTurnAdmissionCategory \_ registers ->
            object ["admissionKey" .= (registers ! #source)],
        SomeAggregateInspector $
          aggregateInspector "RunEvidence" runEvidenceEventStream runEvidenceCategory \_ registers ->
            object ["runEvidenceId" .= (registers ! #runEvidenceId), "runId" .= (registers ! #runId)]
      ]

-- Give the topology one selector per generated category. Both selectors use the
-- same reviewed descriptor, including its original stream resolver and encoder.
topologyAggregateCatalog :: Either Text AggregateInspectors
topologyAggregateCatalog = do
  overrides <- aggregateInspectors (map categoryAlias legacy)
  generated <- aggregateInspectors Generated.aggregateInspectorCatalog
  if Map.keysSet overrides == Map.keysSet generated
    then aggregateInspectors (legacy <> Map.elems overrides)
    else Left ("Shikigami inspection categories lack a matching reviewed catalog: " <> Text.intercalate ", " (Map.keys (Map.difference generated overrides) <> Map.keys (Map.difference overrides generated)))
  where
    legacy = Map.elems aggregateCatalog
    categoryAlias (SomeAggregateInspector inspector) =
      SomeAggregateInspector inspector {name = categoryText inspector.category}
