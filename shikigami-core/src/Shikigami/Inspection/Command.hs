{-# LANGUAGE DataKinds #-}

-- | Transactional root-control owner. The host supplies current permissions.
-- The owner guards every affected workflow through commit. Never dispatch
-- through this module using an operator-supplied description of the impact.
module Shikigami.Inspection.Command
  ( Actor (..),
    RootGrant (..),
    installGrantTx,
    revokeGrantTx,
    Preview (..),
    References,
    newReferences,
    Receipt (..),
    Failure (..),
    previewStopTx,
    confirmStopTx,
    lookupReceiptTx,
    Claim,
    claimExternalTx,
    claimCancellationTx,
    recordCancellationTx,
    recordTerminalTx,
    unresolvedCancellationTx,
    originalOperation,
    mayDispatchTx,
    OwnerResult (..),
    finishExternalTx,
  )
where

import Data.Aeson (Value, object, (.:), (.=))
import Data.Aeson qualified as A
import Data.Aeson.Types (parseMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow qualified as K
import Kiroku.Store.Types (EventId (..))
import Shikigami.Agent.RunJob (RunJob)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (ExecutionRootId)
import Shikigami.Execution.Resources (Cancellation (..), Root (..))
import Shikigami.Execution.ResourcesStore (inspectRootTx, setRootControlTx)
import Shikigami.Inspection.RootImpact qualified as Impact
import Shikigami.StateRevision (StateRevision)

data Actor = Actor
  { deployment :: !Text,
    subject :: !Text,
    policyRevision :: !Text,
    validUntil :: !UTCTime,
    permitted :: !(RunJob -> Bool),
    canInspect :: !(ExecutionRootId -> Transaction Bool)
  }

data References = References !Text !Text

newReferences :: IO References
newReferences = References <$> fresh "preview_" <*> fresh "operation_"
  where
    fresh prefix = (prefix <>) . UUID.toText <$> UUID.nextRandom

data Preview = Preview
  {reference :: !Text, operation :: !Text, expires :: !UTCTime, revision :: !(StateRevision "execution-root"), affected :: !Int}
  deriving stock (Eq, Show)

data Receipt = Receipt {operation :: !Text, target :: !Text, recordedAt :: !UTCTime}
  deriving stock (Eq, Show)

data Failure = Invalid | Missing | Expired | Conflict | Unavailable deriving stock (Eq, Show)

type Revision = StateRevision "execution-root"

binding :: Actor -> Text -> Value
binding actor ref = object ["deployment" .= actor.deployment, "subject" .= actor.subject, "revision" .= actor.policyRevision, "ref" .= ref, "expires" .= actor.validUntil]

json :: E.Params Value
json = E.param (E.nonNullable E.jsonb)

text :: D.Row Text
text = D.column (D.nonNullable D.text)

timestamp :: D.Row UTCTime
timestamp = D.column (D.nonNullable D.timestamptz)

-- | Only the trusted policy publisher may supply these coordinates.
-- Never install a grant in response to preview or confirmation.
data RootGrant = RootGrant
  {deployment :: !Text, subject :: !Text, policyRevision :: !Text, rootId :: !ExecutionRootId}

grantBinding :: RootGrant -> Value
grantBinding grant = object ["deployment" .= grant.deployment, "subject" .= grant.subject, "revision" .= grant.policyRevision, "root" .= grant.rootId]

-- | A revision is immutable. Repeating an install cannot reactivate or
-- extend an earlier grant, even after revocation or expiry.
installGrantTx :: RootGrant -> UTCTime -> Transaction Bool
installGrantTx grant expiry =
  Tx.statement (object ["grant" .= grantBinding grant, "expiry" .= expiry]) insert
  where
    insert =
      preparable
        """
        INSERT INTO shikigami.operator_root_grants (deployment,subject,policy_revision,root_id,expires_at)
        SELECT g->>'deployment',g->>'subject',g->>'revision',g->>'root',expiry
          FROM (SELECT $1::jsonb->'grant' g, ($1->>'expiry')::timestamptz expiry) input
         WHERE expiry > clock_timestamp()
        ON CONFLICT DO NOTHING
        """
        json
        ((== 1) <$> D.rowsAffected)

-- | Retain a tombstone even if revocation arrives before installation.
revokeGrantTx :: RootGrant -> Transaction ()
revokeGrantTx grant = Tx.statement (grantBinding grant) revoke
  where
    revoke =
      preparable
        """
        INSERT INTO shikigami.operator_root_grants AS g
          (deployment,subject,policy_revision,root_id,expires_at,revoked_at)
        SELECT $1::jsonb->>'deployment',$1->>'subject',$1->>'revision',$1->>'root',clock_timestamp(),clock_timestamp()
        ON CONFLICT (deployment,subject,policy_revision,root_id)
        DO UPDATE SET revoked_at=clock_timestamp() WHERE g.revoked_at IS NULL
        """
        json
        D.noResult

-- | The deployment publishes a separate, revocable write grant. A file
-- credential can identify the operator but cannot serialize with a stop.
-- Hold this row through commit. The publication statements check the
-- deadline again after any wait for root or membership locks.
lockGrant :: Actor -> ExecutionRootId -> Transaction (Maybe UTCTime)
lockGrant actor root =
  Tx.statement (grantBinding (RootGrant actor.deployment actor.subject actor.policyRevision root)) query
  where
    query =
      preparable
        """
        SELECT expires_at FROM shikigami.operator_root_grants
         WHERE deployment=$1::jsonb->>'deployment' AND subject=$1->>'subject'
           AND policy_revision=$1->>'revision' AND root_id=$1->>'root'
           AND revoked_at IS NULL AND expires_at>clock_timestamp()
         FOR SHARE
        """
        json
        (D.rowMaybe timestamp)

previewStopTx :: Actor -> References -> ExecutionRootId -> Text -> Transaction (Either Failure Preview)
previewStopTx actor (References ref operation) root target =
  lockGrant actor root >>= \case
    Nothing -> pure (Left Missing)
    Just deadline ->
      inspectRootTx root >>= \case
        Left _ -> pure (Left Missing)
        Right state ->
          Impact.reviewTx actor.permitted root >>= \case
            Just impact | state.cancelled == ContinueWork -> do
              let reviewed = object ["version" .= (2 :: Int), "root" .= root, "revision" .= state.revision, "impact" .= impact.digest, "members" .= impact.members]
                  bounded = actor {validUntil = min actor.validUntil deadline}
                  input = object ["actor" .= binding bounded ref, "operation" .= operation, "target" .= target, "reviewed" .= reviewed]
              expiry <- Tx.statement input insert
              pure (maybe (Left Expired) (\end -> Right (Preview ref operation end state.revision (length impact.members))) expiry)
            _ -> pure (Left Missing)
  where
    insert =
      preparable
        """
        INSERT INTO shikigami.operator_previews
          (preview_ref, operation_ref, deployment, subject, policy_revision, command_kind, target_ref, reviewed, expires_at)
        SELECT a->>'ref', $1->>'operation', a->>'deployment', a->>'subject', a->>'revision',
               'stop-root', $1->>'target', $1->'reviewed',
               least((a->>'expires')::timestamptz,clock_timestamp()+interval '60 seconds')
          FROM (SELECT $1::jsonb->'actor' a) b WHERE (a->>'expires')::timestamptz > clock_timestamp()
        RETURNING expires_at
        """
        json
        (D.rowMaybe timestamp)

decodeReview :: Value -> Maybe (ExecutionRootId, Revision, Text)
decodeReview = parseMaybe (A.withObject "root review" \fields -> (,,) <$> fields .: "root" <*> fields .: "revision" <*> fields .: "impact")

-- Version-one receipts remain readable. An old preview lacks an
-- incarnation proof and can never authorize a new effect.
decodePreview :: Value -> Maybe (ExecutionRootId, Revision, Impact.Review)
decodePreview value = do
  (root, revision, digest) <- decodeReview value
  (2 :: Int, members) <- parseMaybe (A.withObject "guarded root" \fields -> (,) <$> fields .: "version" <*> fields .: "members") value
  if null members || length members > 100 then Nothing else Just (root, revision, Impact.Review digest members)

receipt :: D.Row Receipt
receipt = Receipt <$> text <*> text <*> timestamp

-- | Caller and deployment are always derived from the current host scope.
lookupReceiptTx :: Actor -> Text -> Transaction (Maybe Receipt)
lookupReceiptTx actor operation = do
  row <- Tx.statement (binding actor operation) query
  case row of
    Just (result, reviewed) | Just (root, _, _) <- decodeReview reviewed -> do
      allowed <- actor.canInspect root
      pure (if allowed then Just result else Nothing)
    _ -> pure Nothing
  where
    query =
      preparable
        """
        SELECT operation_ref, target_ref, recorded_at, reviewed FROM shikigami.operator_receipts
         WHERE operation_ref=$1::jsonb->>'ref' AND subject=$1->>'subject' AND deployment=$1->>'deployment'
           AND command_kind='stop-root' AND outcome='final' AND ($1->>'expires')::timestamptz>clock_timestamp()
        """
        json
        (D.rowMaybe ((,) <$> receipt <*> D.column (D.nonNullable D.jsonb)))

-- | At READ COMMITTED serialize both the idempotency coordinate and the
-- preview. Recheck durable receipts after waiting. Cleanup cannot turn
-- an already spent preview back into a new effect.
confirmStopTx :: Actor -> Text -> Text -> Bool -> Text -> Transaction (Either Failure Receipt)
confirmStopTx actor ref key decision reason = do
  result <- confirm actor ref key decision reason
  case result of
    Right _ -> pure ()
    Left _ -> Tx.statement (binding actor "") denial
  pure result
  where
    -- Never persist a caller-supplied target, reason, or identifier on a
    -- refusal. Invisible and nonexistent targets have the same audit shape.
    denial =
      preparable
        """
        INSERT INTO shikigami.operator_audit (deployment,subject,policy_revision,command_kind,outcome)
        SELECT $1::jsonb->>'deployment',$1->>'subject',$1->>'revision','stop-root','refused'
        """
        json
        D.noResult

confirm :: Actor -> Text -> Text -> Bool -> Text -> Transaction (Either Failure Receipt)
confirm actor ref key decision reason
  | not decision || not (valid 128 key) || not (valid 512 reason) || not (valid 128 ref) = pure (Left Invalid)
  | otherwise = do
      Tx.statement input lockKey
      candidate <- Tx.statement input lockPreview
      previous <- Tx.statement input prior
      case previous of
        [(operation, same)] ->
          lookupReceiptTx actor operation >>= \case
            Just result | same -> pure (Right result)
            Just _ -> pure (Left Conflict)
            _ -> pure (Left Missing)
        [] -> case candidate of
          Nothing -> pure (Left Missing)
          Just reviewed -> case decodePreview reviewed of
            Nothing -> pure (Left Expired)
            Just (root, revision, impact) ->
              lockGrant actor root >>= \case
                Nothing -> pure (Left Missing)
                Just deadline -> commit root revision impact deadline
        _ -> pure (Left Conflict)
  where
    commit root revision impact deadline =
      inspectRootTx root >>= \case
        Left _ -> pure (Left Missing)
        Right state
          | state.revision /= revision || state.cancelled /= ContinueWork -> pure (Left Conflict)
          | otherwise -> do
              guarded <- Impact.confirmTx actor.permitted root impact do
                let bounded = actor {validUntil = min actor.validUntil deadline}
                result <- Tx.statement (submission bounded) publish
                case result of
                  Nothing -> pure (Left Expired)
                  Just accepted -> do
                    Tx.statement input audit
                    setRootControlTx root revision StopWork state.activeLimit >>= \case
                      Left _ -> Tx.condemn >> pure (Left Conflict)
                      Right () -> pure (Right accepted)
              pure case guarded of
                Left Impact.Changed -> Left Conflict
                Left Impact.Ineligible -> Left Missing
                Right result -> result
    valid limit value = not (T.null (T.strip value)) && T.length value <= limit
    keyDigest = versionedDigest "shikigami.operator-key/1" (actor.deployment, actor.subject, key)
    requestDigest = versionedDigest "shikigami.stop-root/1" (ref, keyDigest, decision, reason)
    input = submission actor
    submission caller = object ["actor" .= binding caller ref, "key" .= keyDigest, "request" .= requestDigest]
    lockKey = preparable "SELECT pg_advisory_xact_lock(hashtextextended($1::jsonb->>'key',0))" json D.noResult
    lockPreview =
      preparable
        """
        SELECT reviewed FROM shikigami.operator_previews
         WHERE preview_ref=$1::jsonb#>>'{actor,ref}' AND deployment=$1#>>'{actor,deployment}'
           AND subject=$1#>>'{actor,subject}' AND policy_revision=$1#>>'{actor,revision}'
           AND command_kind='stop-root' FOR UPDATE
        """
        json
        (D.rowMaybe (D.column (D.nonNullable D.jsonb)))
    prior =
      preparable
        """
        SELECT operation_ref, request_digest=$1::jsonb->>'request' FROM shikigami.operator_receipts
         WHERE deployment=$1#>>'{actor,deployment}' AND subject=$1#>>'{actor,subject}'
           AND (key_digest=$1->>'key' OR preview_ref=$1#>>'{actor,ref}')
        """
        json
        (D.rowList ((,) <$> text <*> D.column (D.nonNullable D.bool)))
    publish =
      preparable
        """
        INSERT INTO shikigami.operator_receipts
          (operation_ref,preview_ref,deployment,subject,key_digest,request_digest,policy_revision,command_kind,target_ref,reviewed,outcome)
        SELECT operation_ref,preview_ref,deployment,subject,$1::jsonb->>'key',$1->>'request',policy_revision,command_kind,target_ref,reviewed,'final'
          FROM shikigami.operator_previews
         WHERE preview_ref=$1#>>'{actor,ref}' AND expires_at>clock_timestamp()
           AND ($1#>>'{actor,expires}')::timestamptz>clock_timestamp()
        RETURNING operation_ref,target_ref,recorded_at
        """
        json
        (D.rowMaybe receipt)
    audit =
      preparable
        """
        INSERT INTO shikigami.operator_audit (deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome)
        SELECT deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome
          FROM shikigami.operator_receipts WHERE preview_ref=$1::jsonb#>>'{actor,ref}'
        """
        json
        D.noResult

-- | A lease on one retained owner key. Only an accepted intent is eligible
-- for initial dispatch. A lost claim can only inspect the owning receipt.
data Claim = Claim !Text !Text !Text !Bool

originalOperation :: Claim -> Text
originalOperation (Claim _ operation _ _) = operation

claimExternalTx :: Text -> Text -> Transaction (Maybe Claim)
claimExternalTx deployment operation = do
  let input = object ["deployment" .= deployment, "operation" .= operation]
  Tx.statement input claim
  where
    claim =
      preparable
        """
        WITH candidate AS (
          SELECT operation_ref, outcome FROM shikigami.operator_receipts
           WHERE deployment=$1::jsonb->>'deployment' AND operation_ref=$1->>'operation'
             AND command_kind IN ('cancel-run','cancel-worker','resume-handoff','reconcile-worker','decide-review')
             AND outcome IN ('accepted','in_progress','unresolved')
             AND (claim_until IS NULL OR claim_until<=clock_timestamp())
           FOR UPDATE SKIP LOCKED
        )
        UPDATE shikigami.operator_receipts r
           SET outcome='in_progress',claim_ref=gen_random_uuid()::text,
               claim_until=clock_timestamp()+interval '30 seconds'
          FROM candidate c WHERE c.operation_ref=r.operation_ref
        RETURNING r.claim_ref, c.outcome='accepted'
        """
        json
        (D.rowMaybe (Claim deployment operation <$> text <*> D.column (D.nonNullable D.bool)))

claimKey :: Claim -> Text -> Value
claimKey (Claim deployment operation token _) outcome =
  object ["deployment" .= deployment, "operation" .= operation, "token" .= token, "outcome" .= outcome]

-- | Recheck the exact actor, operation kind and reviewed owner coordinates.
-- The owner must deduplicate on originalOperation, even across process loss.
mayDispatchTx :: Claim -> (Text -> Text -> Text -> Value -> Transaction Bool) -> Transaction Bool
mayDispatchTx claim@(Claim _ _ _ fresh) authorize
  | not fresh = pure False
  | otherwise = do
      current <- Tx.statement (claimKey claim "") statement
      case current of
        Nothing -> pure False
        Just (subject, revision, kind, reviewed) -> do
          allowed <- authorize subject revision kind reviewed
          if allowed then Tx.statement (claimKey claim "") spend else pure False
  where
    spend =
      preparable
        """
        UPDATE shikigami.operator_receipts SET claim_ref='sent:'||claim_ref
         WHERE deployment=$1::jsonb->>'deployment' AND operation_ref=$1->>'operation'
           AND claim_ref=$1->>'token' AND claim_until>clock_timestamp() AND outcome='in_progress'
        """
        json
        ((== 1) <$> D.rowsAffected)
    statement =
      preparable
        """
        SELECT subject, policy_revision, command_kind, reviewed
          FROM shikigami.operator_receipts
         WHERE deployment=$1::jsonb->>'deployment' AND operation_ref=$1->>'operation'
           AND command_kind<>'cancel-run'
           AND claim_ref=$1->>'token' AND claim_until>clock_timestamp() AND outcome='in_progress'
         FOR UPDATE
        """
        json
        (D.rowMaybe ((,,,) <$> text <*> text <*> text <*> D.column (D.nonNullable D.jsonb)))

data OwnerResult = OwnerAccepted !Text | OwnerRefused !Text | NoEvidence

-- | Only an owner receipt for the original operation can settle a claim.
-- Missing evidence releases it for observation, never another dispatch.
finishExternalTx :: Claim -> OwnerResult -> Transaction Bool
finishExternalTx claim result =
  case result of
    OwnerAccepted key | key == originalOperation claim -> finish "final"
    OwnerRefused key | key == originalOperation claim -> finish "refused"
    NoEvidence -> finish "unresolved"
    _ -> pure False
  where
    finish outcome = Tx.statement (claimKey claim outcome) statement
    statement =
      preparable
        """
        WITH settled AS (
          UPDATE shikigami.operator_receipts
             SET outcome=$1::jsonb->>'outcome', claim_until=NULL, claim_ref=NULL
           WHERE deployment=$1->>'deployment' AND operation_ref=$1->>'operation'
             AND (command_kind<>'cancel-run' OR $1->>'outcome'='unresolved')
             AND claim_ref IN ($1->>'token','sent:'||($1->>'token'))
             AND claim_until>clock_timestamp() AND outcome='in_progress'
          RETURNING deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome
        )
        INSERT INTO shikigami.operator_audit (deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome)
        SELECT deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome FROM settled
        """
        json
        ((== 1) <$> D.rowsAffected)

-- | A cancellation recovery call can perform the first write. Spend a
-- separate claim on just the first outstanding immutable request. A lost
-- claim never becomes fresh again. Repeating requires a new claim, the
-- original request and a new positive decision while the claim is locked.
claimCancellationTx :: Claim -> (Text -> Text -> Value -> K.CancellationRequest -> Transaction Bool) -> Transaction (Maybe K.CancellationRequest)
claimCancellationTx claim authorize = do
  let input = claimKey claim ""
  Tx.statement input selectNext >>= \case
    Just (subject, policy, reviewed, raw)
      | A.Success request <- A.fromJSON raw,
        request.attribution == originalOperation claim -> do
          permitted <- authorize subject policy reviewed request
          if not permitted
            then finishExternalTx claim NoEvidence >> pure Nothing
            else do
              spent <- Tx.statement (object ["claim" .= input, "id" .= request.operationId]) consume
              pure (if spent then Just request else Nothing)
    _ -> pure Nothing
  where
    selectNext =
      preparable
        """
        SELECT r.subject,r.policy_revision,r.reviewed,b.request
          FROM shikigami.operator_receipts r
         CROSS JOIN LATERAL jsonb_array_elements(r.reviewed->'requests') WITH ORDINALITY wanted(item,position)
          JOIN shikigami.agent_cancellation_barriers b ON b.operation_ref=r.operation_ref
            AND b.owner_key=(wanted.item->>'operationId')::uuid AND b.request=wanted.item
         WHERE r.deployment=$1::jsonb->>'deployment' AND r.operation_ref=$1->>'operation'
           AND r.command_kind='cancel-run' AND r.outcome='in_progress'
           AND r.claim_ref=$1->>'token' AND r.claim_until>clock_timestamp()
           AND b.evidence IS NULL
           AND jsonb_array_length(r.reviewed->'requests')=(
             SELECT count(*) FROM shikigami.agent_cancellation_barriers members
              WHERE members.operation_ref=r.operation_ref)
         ORDER BY wanted.position LIMIT 1 FOR UPDATE OF r,b
        """
        json
        (D.rowMaybe ((,,,) <$> text <*> text <*> D.column (D.nonNullable D.jsonb) <*> D.column (D.nonNullable D.jsonb)))
    consume =
      preparable
        """
        UPDATE shikigami.operator_receipts
           SET claim_ref='cancel:'||($1::jsonb->>'id')||':'||claim_ref
         WHERE deployment=$1#>>'{claim,deployment}' AND operation_ref=$1#>>'{claim,operation}'
           AND claim_ref=$1#>>'{claim,token}' AND claim_until>clock_timestamp() AND outcome='in_progress'
        """
        json
        ((== 1) <$> D.rowsAffected)

-- | Record the exact marker and parent delivery. Partial progress releases
-- the claim so a later attempt starts at the next unsettled request.
recordCancellationTx :: Claim -> K.CancellationReceipt -> Transaction Bool
recordCancellationTx claim proof = do
  let EventId marker = proof.markerId
      delivery :: Text
      delivery = case proof.delivery of
        K.NoParent -> "no-parent"
        K.Delivered -> "delivered"
        K.DeliveryAlreadyPresent -> "already-present"
        K.DeliveryWithheld K.ParentFailed -> "withheld-failed"
        K.DeliveryWithheld K.ParentCancelled -> "withheld-cancelled"
      evidence = object ["marker" .= marker, "at" .= proof.receiptTime, "delivery" .= delivery]
  recordEvidence claim proof.request evidence

-- A terminal result has no marker attributable to this operation. Retain
-- that distinction even when the status already happens to be cancelled.
recordTerminalTx :: Claim -> K.CancellationRequest -> K.WorkflowStatus -> Transaction Bool
recordTerminalTx claim request status
  | status `elem` [K.WfCompleted, K.WfFailed, K.WfCancelled] =
      recordEvidence claim request (object ["alreadyTerminal" .= show status])
  | otherwise = pure False

unresolvedCancellationTx :: Claim -> K.CancellationRequest -> Transaction Bool
unresolvedCancellationTx (Claim deployment op token initial) request =
  finishExternalTx (Claim deployment op ("cancel:" <> UUID.toText request.operationId <> ":" <> token) initial) NoEvidence

recordEvidence :: Claim -> K.CancellationRequest -> Value -> Transaction Bool
recordEvidence claim request evidence = do
  let input = object ["claim" .= claimKey claim "", "request" .= request, "evidence" .= evidence]
  updated <- Tx.statement input record
  if not updated
    then pure False
    else do
      published <- Tx.statement input publish
      if published then pure True else Tx.condemn >> pure False
  where
    record =
      preparable
        """
        WITH current_claim AS (
          SELECT operation_ref FROM shikigami.operator_receipts
           WHERE deployment=$1::jsonb#>>'{claim,deployment}' AND operation_ref=$1#>>'{claim,operation}'
             AND command_kind='cancel-run' AND outcome='in_progress' AND claim_until>clock_timestamp()
             AND claim_ref='cancel:'||($1#>>'{request,operationId}')||':'||($1#>>'{claim,token}') FOR UPDATE
        )
        UPDATE shikigami.agent_cancellation_barriers b SET evidence=$1->'evidence'
          FROM current_claim c WHERE c.operation_ref=b.operation_ref AND b.request=$1->'request'
            AND b.owner_key=($1#>>'{request,operationId}')::uuid AND b.evidence IS NULL
        """
        json
        ((== 1) <$> D.rowsAffected)
    publish =
      preparable
        """
        WITH progress AS (
          UPDATE shikigami.operator_receipts r
             SET claim_until=NULL, claim_ref=NULL, outcome=CASE WHEN EXISTS (
               SELECT 1 FROM shikigami.agent_cancellation_barriers b
                WHERE b.operation_ref=r.operation_ref AND b.evidence IS NULL)
               THEN 'in_progress' ELSE 'final' END
           WHERE deployment=$1::jsonb#>>'{claim,deployment}' AND operation_ref=$1#>>'{claim,operation}'
             AND claim_until>clock_timestamp()
          RETURNING deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome
        )
        INSERT INTO shikigami.operator_audit (deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome)
        SELECT deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome FROM progress
        """
        json
        ((== 1) <$> D.rowsAffected)
