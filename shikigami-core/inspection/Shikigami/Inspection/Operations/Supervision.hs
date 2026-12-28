{-# LANGUAGE MultilineStrings #-}

-- | Common admission for non-root operations. All caller-controlled text
-- except the opaque preview reference is committed to a versioned digest.
module Shikigami.Inspection.Operations.Supervision
  ( Ticket (..),
    Submission,
    input,
    issueTx,
    lookupTx,
    existingTx,
    targetsSql,
    targetsRow,
    lockTx,
    publishTx,
    denyTx,
    grantTx,
    grantedTx,
    validTx,
    submit,
    ticketReference,
  )
where

import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as A
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Session
import Kiroku.Store.Connection (KirokuStore (..))
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract

data Ticket = Ticket {ref :: !Text, operation :: !Text, kind :: !Text, target :: !Text, reviewed :: !Value, expires :: !UTCTime}

newtype Submission = Submission Value

ticketReference :: IO (Text, Text)
ticketReference = (,) <$> fresh "preview_" <*> fresh "operation_"
  where
    fresh prefix = (prefix <>) . UUID.toText <$> UUID.nextRandom

input :: Scope -> Text -> Confirmation -> Maybe Submission
input scope key (Confirmation ref True reason)
  | all (not . T.null . T.strip) [ref, key, reason],
    T.length ref <= 128,
    T.length key <= 128,
    T.length reason <= 512 =
      let digest = versionedDigest "shikigami.operator-key/1" (scope.deployment, scope.subject, key)
          request = versionedDigest "shikigami.operator-submission/1" (ref, digest, True, reason)
       in Just (Submission (object ["deployment" .= scope.deployment, "subject" .= scope.subject, "revision" .= scope.revision, "expires" .= scope.expires, "ref" .= ref, "key" .= digest, "request" .= request]))
input _ _ _ = Nothing

submit :: KirokuStore -> Transaction a -> IO (Either Fault a)
submit store action = either (const (Left Unavailable)) Right <$> Pool.use store.pool (Session.transaction Session.ReadCommitted Session.Write action)

json :: E.Params Value
json = E.param (E.nonNullable E.jsonb)

text :: D.Row Text
text = D.column (D.nonNullable D.text)

stamp :: D.Row UTCTime
stamp = D.column (D.nonNullable D.timestamptz)

ticket :: D.Result (Maybe Ticket)
ticket = D.rowMaybe (Ticket <$> text <*> text <*> text <*> text <*> D.column (D.nonNullable D.jsonb) <*> stamp)

grantTx :: Scope -> Text -> Text -> Transaction Bool
grantTx = checkGrant True

grantedTx :: Scope -> Text -> Text -> Transaction Bool
grantedTx = checkGrant False

checkGrant :: Bool -> Scope -> Text -> Text -> Transaction Bool
checkGrant lock scope permission target =
  Tx.statement (object ["deployment" .= scope.deployment, "subject" .= scope.subject, "revision" .= scope.revision, "expires" .= scope.expires, "permission" .= permission, "target" .= target]) $
    preparable
      ( """
        SELECT true FROM shikigami.operator_control_grants
         WHERE deployment=$1::jsonb->>'deployment' AND subject=$1->>'subject'
           AND policy_revision=$1->>'revision' AND permission=$1->>'permission' AND target=$1->>'target'
           AND least(expires_at,($1->>'expires')::timestamptz)>clock_timestamp()
        """
          <> if lock then " FOR SHARE" else ""
      )
      json
      ((== Just True) <$> D.rowMaybe (D.column (D.nonNullable D.bool)))

issueTx :: Scope -> (Text, Text) -> Text -> Text -> Value -> UTCTime -> Transaction (Maybe Ticket)
issueTx scope (ref, operation) kind target reviewed deadline =
  Tx.statement (object ["ref" .= ref, "operation" .= operation, "deployment" .= scope.deployment, "subject" .= scope.subject, "revision" .= scope.revision, "kind" .= kind, "target" .= target, "reviewed" .= reviewed, "expires" .= min deadline scope.expires]) $
    preparable
      """
      INSERT INTO shikigami.operator_previews(preview_ref,operation_ref,deployment,subject,policy_revision,command_kind,target_ref,reviewed,expires_at)
      SELECT $1::jsonb->>'ref',$1->>'operation',$1->>'deployment',$1->>'subject',$1->>'revision',$1->>'kind',$1->>'target',$1->'reviewed',
             least(clock_timestamp()+interval '60 seconds',($1->>'expires')::timestamptz)
       WHERE ($1->>'expires')::timestamptz>clock_timestamp()
      RETURNING preview_ref,operation_ref,command_kind,target_ref,reviewed,expires_at
      """
      json
      ticket

lookupTx :: Submission -> Transaction (Maybe Ticket)
lookupTx (Submission args) =
  Tx.statement args $
    preparable
      """
      SELECT preview_ref,operation_ref,command_kind,target_ref,reviewed,expires_at
        FROM shikigami.operator_previews WHERE preview_ref=$1::jsonb->>'ref'
         AND deployment=$1->>'deployment' AND subject=$1->>'subject' AND policy_revision=$1->>'revision'
      """
      json
      ticket

-- Expose the reviewed order and the owner's delivery evidence only.
-- A workflow marker cannot establish settlement of an external effect.
targetsSql :: Text
targetsSql =
  """
  CASE WHEN r.command_kind='cancel-run' THEN COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'position',w.ordinal,
      'owner',CASE WHEN w.item#>>'{review,target,name}'='shikigami.approval' THEN 'approval' WHEN w.item#>>'{review,target,name}'='shikigami.execution' THEN 'execution' ELSE 'run' END,
      'status',CASE WHEN b.evidence ? 'alreadyTerminal' THEN 'already-terminal'
                    WHEN b.evidence ? 'marker' THEN 'cancelled' ELSE 'unresolved' END,
      'delivery',COALESCE(b.evidence->>'delivery','unknown'),
      'downstream','unconfirmed') ORDER BY w.ordinal)
      FROM jsonb_array_elements(r.reviewed->'requests') WITH ORDINALITY w(item,ordinal)
      LEFT JOIN shikigami.agent_cancellation_barriers b ON b.operation_ref=r.operation_ref AND b.request=w.item
  ),'[]'::jsonb) ELSE '[]'::jsonb END
  """

targetsRow :: D.Row [CancellationTarget]
targetsRow = D.column (D.nonNullable (D.refine decode D.jsonb))
  where
    decode value = case A.fromJSON value of
      A.Error _ -> Left "invalid cancellation evidence"
      A.Success items -> Right items

existingTx :: Submission -> Transaction (Either Fault (Maybe CommandReceipt))
existingTx (Submission args) = do
  found <-
    Tx.statement args $
      preparable
        ( "SELECT operation_ref,command_kind,outcome,recorded_at,request_digest=$1::jsonb->>'request', "
            <> targetsSql
            <> " "
            <> """
               FROM shikigami.operator_receipts r WHERE deployment=$1->>'deployment' AND subject=$1->>'subject'
                AND (preview_ref=$1->>'ref' OR key_digest=$1->>'key') AND ($1->>'expires')::timestamptz>clock_timestamp()
               """
        )
        json
        (D.rowList ((,,,,,) <$> text <*> text <*> text <*> stamp <*> D.column (D.nonNullable D.bool) <*> targetsRow))
  pure $ case found of
    [] -> Right Nothing
    [(op, kind, outcome, at, True, items)] | Right ref <- parseCommandReference op -> Right (Just (CommandReceipt ref kind outcome at items))
    [(_, "stop-root", _, _, _, _)] -> Right Nothing
    _ -> Left Conflict

lockTx :: Submission -> Ticket -> Transaction Bool
lockTx submission@(Submission args) expected = do
  Tx.statement args (preparable "SELECT pg_advisory_xact_lock(hashtextextended($1::jsonb->>'key',0))" json D.noResult)
  locked <- Tx.statement args (preparable "SELECT true FROM shikigami.operator_previews WHERE preview_ref=$1::jsonb->>'ref' AND subject=$1->>'subject' AND deployment=$1->>'deployment' AND policy_revision=$1->>'revision' FOR UPDATE" json (D.rowMaybe (D.column (D.nonNullable D.bool))))
  actual <- lookupTx submission
  prior <- existingTx submission
  case (locked, actual, prior) of
    (Just True, Just saved, Right Nothing)
      | saved.operation == expected.operation && saved.kind == expected.kind && saved.target == expected.target && saved.reviewed == expected.reviewed -> validTx submission
    _ -> pure False

validTx :: Submission -> Transaction Bool
validTx (Submission args) =
  Tx.statement args $
    preparable
      "SELECT EXISTS(SELECT FROM shikigami.operator_previews WHERE preview_ref=$1::jsonb->>'ref' AND least(expires_at,($1->>'expires')::timestamptz)>clock_timestamp())"
      json
      (D.singleRow (D.column (D.nonNullable D.bool)))

publishTx :: Submission -> Text -> Transaction Bool
publishTx (Submission args) outcome =
  Tx.statement (object ["args" .= args, "outcome" .= outcome]) $
    preparable
      """
      WITH accepted AS (
        INSERT INTO shikigami.operator_receipts(operation_ref,preview_ref,deployment,subject,key_digest,request_digest,policy_revision,command_kind,target_ref,reviewed,outcome)
        SELECT operation_ref,preview_ref,deployment,subject,$1::jsonb#>>'{args,key}',$1#>>'{args,request}',policy_revision,command_kind,target_ref,reviewed,$1->>'outcome'
          FROM shikigami.operator_previews
         WHERE preview_ref=$1#>>'{args,ref}' AND subject=$1#>>'{args,subject}' AND deployment=$1#>>'{args,deployment}'
           AND policy_revision=$1#>>'{args,revision}' AND least(expires_at,($1#>>'{args,expires}')::timestamptz)>clock_timestamp()
        ON CONFLICT DO NOTHING RETURNING *
      )
      INSERT INTO shikigami.operator_audit(deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome)
      SELECT deployment,subject,policy_revision,operation_ref,command_kind,target_ref,outcome FROM accepted
      """
      json
      ((== 1) <$> D.rowsAffected)

denyTx :: Scope -> Text -> Transaction ()
denyTx scope kind =
  Tx.statement (object ["deployment" .= scope.deployment, "subject" .= scope.subject, "revision" .= scope.revision, "kind" .= kind]) $
    preparable "INSERT INTO shikigami.operator_audit(deployment,subject,policy_revision,command_kind,outcome) SELECT $1::jsonb->>'deployment',$1->>'subject',$1->>'revision',$1->>'kind','refused'" json D.noResult
