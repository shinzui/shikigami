{-# LANGUAGE DataKinds #-}

-- | Application-owned attempt claims. Queue entries carry only JobReference;
-- they never allocate an attempt or grant replay/dispatch authority.
module Shikigami.Execution.Attempt where

import Data.Aeson qualified as Aeson
import Data.Text qualified as Text
import Keiro.Workflow.Awakeable (AwakeableId)
import Shikigami.Execution.Claim
import Shikigami.Execution.Coordinate
import Shikigami.Execution.Identity
import Shikigami.Execution.Resources (AttemptRequest (..))
import Shikigami.Execution.SelectionStore (CallLimits, CallOutcome, CallReceipt (..))
import Shikigami.Execution.Transcript
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude
import Shikigami.StateRevision

data JobReference = JobReference
  { format :: !(FormatVersion "execution-job"),
    executionId :: !ExecutionId,
    operationId :: !OperationId,
    attemptId :: !AttemptId
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON JobReference where
  parseJSON value = do
    reference <- genericParseJSON (defaultOptions {Aeson.rejectUnknownFields = True}) value
    unless (reference.format == V1) (fail "unsupported execution job version")
    pure reference

-- A distinct tag and strict readers prevent a candidate being dispatched as
-- an ordinary operation. Only the observation wake uses the V1 projection.
data CandidateReference = CandidateReference
  { summaryFormat :: !(FormatVersion "summary-job"),
    executionId :: !ExecutionId,
    operationId :: !OperationId,
    attemptId :: !AttemptId
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON CandidateReference where
  parseJSON = genericParseJSON (defaultOptions {Aeson.rejectUnknownFields = True})

notification :: CandidateReference -> JobReference
notification ref = JobReference V1 ref.executionId ref.operationId ref.attemptId

data CandidateStatus = Pending | Ready | Discarded | Consumed | Uncertain
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data SummaryWait = SummaryWait
  { deadline :: !UTCTime,
    revision :: !(StateRevision "execution"),
    generation :: !ExecutionGeneration,
    wake :: !PayloadRef
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Candidate = Candidate
  { source :: !OperationId,
    input :: !PayloadRef,
    attempt :: !ExecutionAttempt,
    frontier :: !Int,
    status :: !CandidateStatus,
    reason :: !Text,
    cutoff :: !UTCTime,
    deliverAfter :: !UTCTime,
    wait :: !(Maybe SummaryWait),
    joined :: !Bool
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

candidateReference :: Candidate -> CandidateReference
candidateReference c = CandidateReference V1 c.attempt.executionId c.attempt.operationId c.attempt.request.attemptId

data ExecutionWake = ExecutionWake {token :: !AwakeableId, generation :: !ExecutionGeneration}
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show ExecutionWake where show _ = "ExecutionWake <protected>"

data ModelCallPreparation = ModelCallPreparation
  { limits :: !CallLimits,
    fingerprint :: !(ExecutionDigest "input")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data AttemptSubmission = AttemptSubmission
  { request :: !AttemptRequest,
    modelCall :: !(Maybe ModelCallPreparation),
    wake :: !ExecutionWake
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show AttemptSubmission where show _ = "AttemptSubmission <protected>"

data AttemptPhase = AwaitingDispatch | Claimed | DispatchStarted | AttemptCommitted | AttemptAbandoned | AttemptUncertain | AttemptSuperseded
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ExecutionAttempt = ExecutionAttempt
  { format :: !(FormatVersion "execution-attempt"),
    executionId :: !ExecutionId,
    operationId :: !OperationId,
    request :: !AttemptRequest,
    fingerprint :: !(ExecutionDigest "attempt"),
    call :: !(Maybe CallReceipt),
    wake :: !PayloadRef,
    phase :: !AttemptPhase,
    owner :: !(Maybe ClaimOwner),
    generation :: !(StateRevision "execution-attempt"),
    expiresAt :: !(Maybe UTCTime),
    outcome :: !(Maybe PayloadRef),
    lateReceipt :: !(Maybe PayloadRef),
    uncertainty :: !(Maybe PayloadRef)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON ExecutionAttempt where
  parseJSON value = do
    attempt <- genericParseJSON defaultOptions value
    unless (attempt.format == V1 && attempt.request.operationId == attempt.operationId && not (Text.null (executionDigestText attempt.fingerprint)) && Text.length (executionDigestText attempt.fingerprint) <= 256) (fail "unsupported execution attempt identity")
    unless (maybe True (\receipt -> receipt.request == attempt.request) attempt.call) (fail "execution call receipt differs from its attempt")
    when (attempt.phase `elem` [Claimed, DispatchStarted, AttemptUncertain, AttemptSuperseded]) do
      unless (attempt.generation > initialRevision && isJust attempt.owner && isJust attempt.expiresAt) (fail "execution claim has no owner")
    pure attempt

data AttemptClaim = AttemptClaim
  { reference :: !JobReference,
    owner :: !ClaimOwner,
    generation :: !(StateRevision "execution-attempt")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ClaimResult = ClaimGranted !AttemptClaim | AttemptBusy | AttemptFinished | AttemptNeedsReconciliation
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data AttemptResult = AttemptResult
  { outcome :: !OperationOutcome,
    next :: !NextWork,
    accounting :: !(Maybe CallOutcome)
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show AttemptResult where show _ = "AttemptResult <protected>"

-- Superseded transport attempts retain their unknown accounting and claims,
-- but another explicitly admitted attempt owns logical progress.
logicalAttempt :: ExecutionAttempt -> Bool
logicalAttempt attempt = attempt.phase `notElem` [AttemptAbandoned, AttemptSuperseded]
