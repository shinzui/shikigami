-- | Random, process-local navigation handles. The handle never supplies
-- permission. Even a cache hit requires a new read from both owners.
module Shikigami.Inspection.Operations.Reference
  ( References,
    newReferences,
    RunReference,
    referenceText,
    parseReference,
    VerifiedRun,
    issueRun,
    resolveRun,
    ownerTarget,
    ownerId,
    ownerGeneration,
  )
where

import Control.Concurrent.STM
import Control.Monad (guard, unless)
import Data.Aeson qualified as A
import Data.Int (Int32)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Keiro.Workflow (WorkflowId (..), WorkflowInstanceRow (..))
import Kiroku.Store.Connection (KirokuStore)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Principal (identityText)
import Shikigami.Agent.Run.Key (runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), runJobWorkflowId)
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Inspection.Operations.Authority
import Shikigami.Objective.Reference (ObjectiveAssociation (..))
import Shikigami.Objective.Types (objectiveIdText)

newtype RunReference = RunReference UUID.UUID deriving stock (Eq, Ord)

referenceText :: RunReference -> Text
referenceText (RunReference value) = "run_" <> UUID.toText value

parseReference :: Text -> Maybe RunReference
parseReference raw = do
  ref <- RunReference <$> (T.stripPrefix "run_" raw >>= UUID.fromText)
  guard (referenceText ref == raw)
  pure ref

data VerifiedRun = VerifiedRun
  { runId :: !WorkflowId,
    first :: !Index.FirstAdmission,
    createdAt :: !UTCTime,
    generation :: !Int32,
    target :: !Target
  }
  deriving stock (Eq)

ownerTarget :: VerifiedRun -> Target
ownerTarget run = run.target

ownerId :: VerifiedRun -> WorkflowId
ownerId run = run.runId

ownerGeneration :: VerifiedRun -> Int32
ownerGeneration run = run.generation

data Binding = Binding !UTCTime !Text !VerifiedRun

newtype References = References (TVar (Map.Map RunReference Binding))

newReferences :: IO References
newReferences = References <$> newTVarIO Map.empty

issueRun :: References -> KirokuStore -> Scope -> Operation -> WorkflowId -> IO (Either Fault RunReference)
issueRun (References table) store scope op wid = do
  verifyRun store scope op wid >>= \case
    Left err -> pure (Left err)
    Right run -> do
      now <- getCurrentTime
      fresh <- RunReference <$> UUID.nextRandom
      atomically do
        active <- Map.filter (\(Binding deadline _ _) -> deadline > now) <$> readTVar table
        case [key | (key, Binding _ deployment known) <- Map.toList active, deployment == scope.deployment, known == run] of
          key : _ -> pure (Right key)
          [] | Map.size active >= 4096 -> pure (Left Busy)
          [] -> do
            writeTVar table (Map.insert fresh (Binding (addUTCTime 900 now) scope.deployment run) active)
            pure (Right fresh)

resolveRun :: References -> KirokuStore -> Scope -> Operation -> RunReference -> IO (Either Fault VerifiedRun)
resolveRun (References table) store scope op ref = do
  now <- getCurrentTime
  bindings <- readTVarIO table
  case Map.lookup ref bindings of
    Just (Binding deadline deployment original)
      | deadline > now,
        deployment == scope.deployment -> do
          result <- verifyRun store scope op original.runId
          pure do
            current <- result
            unless (current.first == original.first && current.createdAt == original.createdAt && current.generation == original.generation && current.target == original.target) (Left Missing)
            pure current
    _ -> pure (Left Missing)

verifyRun :: KirokuStore -> Scope -> Operation -> WorkflowId -> IO (Either Fault VerifiedRun)
verifyRun store scope op wid
  | not (granted scope op) = pure (Left Missing)
  | otherwise =
      Index.lookupFirstAdmission store wid >>= \case
        Left Index.RunIndexStoreUnavailable -> pure (Left Unavailable)
        Right (Just first) ->
          Status.gatherAdmittedRunFacts store first.agent wid >>= \case
            Left Status.RunStatusStoreUnavailable -> pure (Left Unavailable)
            Right (Just facts)
              | Just row <- facts.instance_,
                Just value <- Map.lookup "ingest-job" facts.steps,
                A.Success job <- A.fromJSON @RunJob value,
                job.agentName == first.agent,
                runJobWorkflowId job == wid,
                Just (runKeyText job.idempotencyKey) == first.idempotencyKey,
                identityText job.identity == Right first.principal,
                row.createdAt <= first.admittedAt,
                -- No generation-changing continuation is proven by an ingestion
                -- record alone. Fail closed until the owner supplies that proof.
                row.generation == 0 -> do
                  let target = Target (Just (agentNameText first.agent)) job.repository (objectiveIdText . (.objectiveId) <$> job.objective) (Just wid.unWorkflowId)
                  pure do
                    unless (permits scope op target) (Left Missing)
                    pure (VerifiedRun wid first row.createdAt row.generation target)
            _ -> pure (Left Missing)
        _ -> pure (Left Missing)
