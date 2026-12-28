-- | Retained, read-only metadata. An operation position is an order, never
-- a timestamp. Keep events in owner order even across clock corrections.
module Shikigami.AgentRun.Timeline (Event (..), Snapshot (..), history, evidence) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Data.UUID qualified as UUID
import Data.UUID.V5 qualified as UUID
import Hasql.Transaction (Transaction)
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Shikigami.AgentRun.Fleet (Proof)
import Shikigami.AgentRun.Index (FirstAdmission (..))
import Shikigami.AgentRun.Relations qualified as Relations
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Observation qualified as E
import Shikigami.Execution.Transcript qualified as Transcript
import Shikigami.Prelude (nameBytes)
import Shikigami.Record qualified as Record
import Shikigami.RunEvidence.Query qualified as Evidence
import Shikigami.StateRevision (revisionNumber)
import Shikigami.WorkerSession.Observation qualified as Session

data Event = Event
  { eventId :: !Text,
    source :: !Text,
    kind :: !Text,
    at :: !(Maybe UTCTime),
    state :: !Text
  }
  deriving stock (Eq, Show)

data Snapshot = Snapshot {complete :: !Bool, events :: ![Event]} deriving stock (Eq, Show)

-- The UUID is an event locator, never a run reference or authorization.
event :: WorkflowId -> Text -> Text -> Text -> Maybe UTCTime -> Text -> Event
event wid source key kind at state =
  let name = T.intercalate "/" ["shikigami.activity.v1", source, T.pack (show (T.length (unWorkflowId wid))), unWorkflowId wid, key]
   in Event ("event_" <> UUID.toText (UUID.generateNamed UUID.namespaceURL (nameBytes name))) source kind at state

gap :: WorkflowId -> Text -> Event
gap wid source = event wid source "gap" "gap" Nothing "unavailable"

evidence :: WorkflowId -> FirstAdmission -> Transaction Snapshot
evidence wid admission = do
  metadata <- maybe (pure Nothing) (Evidence.findMetadata (unWorkflowId wid)) admission.idempotencyKey
  pure case metadata of
    Nothing -> Snapshot False [gap wid "attestation"]
    Just info ->
      let verdict = event wid "attestation" "verdict" info.status (Just info.updatedAt) (maybe "unknown" id info.verdict)
          call (key, at, relationship, status) = event wid "call" ("call/" <> key) relationship (Just at) status
       in Snapshot info.complete (verdict : map call info.calls <> [gap wid "call" | not info.complete])

history :: Bool -> Proof -> WorkflowId -> FirstAdmission -> Transaction Snapshot
history reviews proof wid admission = do
  (workerCoverage, work, settled) <- Relations.retainedWork wid proof
  let workerRows = case work of
        Just (Relations.Work _ (Just (_, Session.ProgressObservation _ pending stage))) ->
          [event wid "worker" "checkpoint" "checkpoint" Nothing "pending" | pending]
            <> [event wid "worker" "handoff" "handoff" Nothing (label phase) | Just phase <- [stage]]
        _ -> []
      results = case settled of
        Nothing -> []
        Just (disposition, consumed) ->
          [event wid "worker" "cursor" "result-consumed" Nothing "recorded" | consumed]
            <> [event wid "worker" "result" "result" Nothing (label disposition)]
      workerComplete = workerCoverage == Relations.Complete
  rows <- Record.readActivity wid admission.sequenceNumber
  let action (key, at, kind, status) = event wid "record" (T.pack (show key)) kind (Just at) status
      full = length rows <= 256 && [(n, kind) | (n, _, kind, _) <- rows, kind == "run.admitted"] == [(admission.sequenceNumber, "run.admitted")]
      identifier = Transcript.executionIdFor (assignmentIdFor (unWorkflowId wid))
  observed <- E.observeExecutionsFor (identifier :| [])
  execution <- case observed of
    Right [(key, Right current)] | current.runId == wid && key == identifier && current.executionId == key -> do
      let operations = reverse current.operations
          complete = current.operationsComplete && current.activityComplete && all (.attemptsComplete) operations
          outcome = event wid "execution" "phase" "phase" (Just current.updatedAt) (label current.phase)
      attempts <- E.retainedAttempts identifier
      validation <- E.retainedValidation identifier
      summaries <- E.retainedSummaries identifier
      let receipts = [event wid "attempt" key' "dispatch" Nothing status | (key', status) <- take 100 attempts]
          checked = case validation of
            Left _ -> [gap wid "validation"]
            Right Nothing -> []
            Right (Just passed) -> [event wid "validation" "decision" "workspace" Nothing (if passed then "passed" else "unmet")]
          summary (n, status, joined) =
            let key' = T.pack (show n)
             in event wid "summary" key' "candidate" Nothing (T.toLower status)
                  : [event wid "summary" (key' <> "/join") "join" Nothing "recorded" | joined]
          bounded = complete && length attempts <= 100 && length summaries <= 100 && either (const False) (const True) validation
      pure (Snapshot bounded (outcome : checked <> concatMap operation operations <> receipts <> concatMap summary (take 100 summaries) <> [gap wid "execution" | not bounded]))
    _ -> pure (Snapshot False [gap wid "execution"])
  pure (Snapshot (full && execution.complete && workerComplete) (map action (take 256 rows) <> [gap wid "record" | not full] <> execution.events <> workerRows <> results <> [gap wid "worker" | not workerComplete]))
  where
    label value = T.toLower (T.pack (show value))
    operation op =
      let key = T.pack (show (revisionNumber op.position))
          state = if op.uncertain == Transcript.MarkedUncertain then "uncertain" else "recorded"
          kind = case op.specification.kind of
            Transcript.ModelTurn -> "model"
            Transcript.ModelSummary -> "summary"
            Transcript.ToolOperation -> "tool"
            Transcript.TypedDecision -> "decision"
            Transcript.ModelRepair -> "repair"
          decision = case op.permission of
            Just permission
              | reviews ->
                  [event wid "approval" (key <> "/decision") "approval" Nothing (label resolution) | Just resolution <- [permission.resolution]]
                    <> [event wid "approval" (key <> "/requested") "approval" Nothing "requested"]
            _ -> []
       in event wid "operation" key kind Nothing state : decision
