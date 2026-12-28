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
    accessFor,
    issueRows,
    resolveRows,
    verified,
    ownerTarget,
    ownerId,
    ownerGeneration,
    ownerProof,
    ownerAdmission,
  )
where

import Control.Concurrent.STM
import Control.Monad (guard, replicateM)
import Data.Int (Int32)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Kiroku.Store.Connection (KirokuStore)
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.AgentRun.Fleet qualified as Fleet
import Shikigami.AgentRun.Index (FirstAdmission)
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.Inspection.Operations.Authority

newtype RunReference = RunReference UUID.UUID deriving stock (Eq, Ord)

referenceText :: RunReference -> Text
referenceText (RunReference value) = "run_" <> UUID.toText value

parseReference :: Text -> Maybe RunReference
parseReference raw = do
  ref <- RunReference <$> (T.stripPrefix "run_" raw >>= UUID.fromText)
  guard (referenceText ref == raw)
  pure ref

data VerifiedRun = VerifiedRun !WorkflowId !Fleet.Owner !Fleet.Proof !Target deriving stock (Eq)

ownerTarget :: VerifiedRun -> Target
ownerTarget (VerifiedRun _ _ _ target) = target

ownerId :: VerifiedRun -> WorkflowId
ownerId (VerifiedRun wid _ _ _) = wid

ownerAdmission :: VerifiedRun -> Maybe FirstAdmission
ownerAdmission (VerifiedRun _ (Fleet.Admission row _) _ _) = Just row
ownerAdmission _ = Nothing

ownerProof :: VerifiedRun -> Fleet.Proof
ownerProof (VerifiedRun _ _ proof _) = proof

ownerGeneration :: VerifiedRun -> Int32
ownerGeneration (VerifiedRun _ _ proof _) = proof.generation

verified :: Fleet.Row -> Maybe VerifiedRun
verified row = case row.owner of
  Fleet.Admission _ (Just proof) -> Just (VerifiedRun row.runId row.owner proof (Target (Just (agentNameText row.agent)) proof.repository proof.objective (Just (unWorkflowId row.runId))))
  _ -> Nothing

accessFor :: Scope -> Operation -> Fleet.Access
accessFor scope op =
  Fleet.Access
    (Ledger.callerAttribution scope.subject)
    (scope.restrictions.agent >>= either (const Nothing) Just . mkAgentName)
    (\agent wid repository objective -> permits scope op (Target (Just (agentNameText agent)) repository objective (Just (unWorkflowId wid))))

data Binding = Binding !UTCTime !Text !WorkflowId !Fleet.Owner

newtype References = References (TVar (Map.Map RunReference Binding))

newReferences :: IO References
newReferences = References <$> newTVarIO Map.empty

issueRun :: References -> KirokuStore -> Scope -> Operation -> WorkflowId -> IO (Either Fault RunReference)
issueRun refs store scope op wid
  | not (granted scope op) = pure (Left Missing)
  | otherwise =
      Fleet.lookupRows store (accessFor scope op) [wid] >>= \case
        Left _ -> pure (Left Unavailable)
        Right [row] | Just _ <- verified row -> do
          result <- issueRows refs scope [row]
          pure case result of
            Left fault -> Left fault
            Right [ref] -> Right ref
            _ -> Left Internal
        _ -> pure (Left Missing)

-- | Mint a whole visible page or none. A retained receipt may be replaced
-- by an admission, but its link can never confer access to the new identity.
issueRows :: References -> Scope -> [Fleet.Row] -> IO (Either Fault [RunReference])
issueRows (References table) scope rows = do
  now <- getCurrentTime
  fresh <- replicateM (length rows) (RunReference <$> UUID.nextRandom)
  atomically do
    active <- Map.filter (\(Binding deadline _ _ _) -> deadline > now) <$> readTVar table
    let existing = Map.fromListWith (<>) [(wid, [(owner, ref)]) | (ref, Binding _ deployment wid owner) <- Map.toList active, deployment == scope.deployment]
        choose candidate row = case Map.lookup row.runId existing >>= lookup row.owner of
          Just ref -> ref
          Nothing -> candidate
        keys = zipWith choose fresh rows
        new = Map.fromList [(key, Binding (addUTCTime 900 now) scope.deployment row.runId row.owner) | (key, row) <- zip keys rows]
        next = Map.union active new
    if Map.size next > 4096
      then pure (Left Busy)
      else writeTVar table next >> pure (Right keys)

resolveRows :: References -> KirokuStore -> Scope -> Operation -> [RunReference] -> IO (Either Fault (Map.Map RunReference Fleet.Row))
resolveRows (References table) store scope op refs
  | not (granted scope op) = pure (Right Map.empty)
  | otherwise = do
      now <- getCurrentTime
      bindings <- readTVarIO table
      let wanted = [(ref, wid, owner) | ref <- refs, Just (Binding deadline deployment wid owner) <- [Map.lookup ref bindings], deployment == scope.deployment, deadline > now]
      if null wanted
        then pure (Right Map.empty)
        else do
          result <- Fleet.lookupRows store (accessFor scope op) [wid | (_, wid, _) <- wanted]
          pure do
            rows <- either (const (Left Unavailable)) Right result
            let current = Map.fromList [(row.runId, row) | row <- rows]
                match (ref, wid, owner) = do
                  row <- Map.lookup wid current
                  guard (row.owner == owner)
                  pure (ref, row)
            pure (Map.fromList (mapMaybe match wanted))

resolveRun :: References -> KirokuStore -> Scope -> Operation -> RunReference -> IO (Either Fault VerifiedRun)
resolveRun refs store scope op ref = do
  resolved <- resolveRows refs store scope op [ref]
  pure do
    rows <- resolved
    maybe (Left Missing) Right (Map.lookup ref rows >>= verified)
