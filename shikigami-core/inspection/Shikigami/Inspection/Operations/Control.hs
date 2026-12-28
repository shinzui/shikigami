{-# LANGUAGE MultilineStrings #-}

-- | Separate mutation pool. Navigation handles prove neither membership nor
-- authority. The owner reviews all members under the exact durable grant.
module Shikigami.Inspection.Operations.Control (Source (..), targets, preview, confirm) where

import Data.Aeson (object, (.=))
import Data.Text (Text)
import Data.Text qualified as T
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction.Sessions qualified as Tx
import Keiro.Workflow (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..))
import Shikigami.AgentRun.Fleet (Proof (..))
import Shikigami.AgentRun.Index (FirstAdmission (..))
import Shikigami.Execution.Resources (Cancellation (..), Root (..))
import Shikigami.Execution.ResourcesStore qualified as Store
import Shikigami.Inspection.Command qualified as C
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.ReviewControl qualified as Review
import Shikigami.Inspection.Operations.Supervision qualified as S
import Shikigami.StateRevision (revisionNumber)

data Source = Source References KirokuStore

-- One grant query for a batch. No workflow locks and no lookups in the
-- mutation pool on the read path.
targets :: KirokuStore -> Scope -> [(RunReference, VerifiedRun)] -> IO [(RunReference, [CommandTarget])]
targets store scope rows
  | eligible scope,
    not (null rows) = do
      let candidates = [object ["id" .= unWorkflowId (ownerId run), "root" .= root, "ref" .= referenceText ref] | (ref, run) <- rows, ownerGeneration run == 0, Just root <- [(ownerProof run).rootId]]
          input = object ["subject" .= scope.subject, "revision" .= scope.revision, "deployment" .= scope.deployment, "rows" .= candidates]
      result <- Pool.use store.pool (Session.statement input query)
      pure [(ref, [CommandTarget "stop-root" (rootText ref)]) | Right found <- [result], raw <- found, Just ref <- [parseReference raw]]
  | otherwise = pure []
  where
    query =
      preparable
        """
        SELECT r.ref FROM jsonb_to_recordset($1::jsonb->'rows') AS r(id text,root text,ref text)
          JOIN shikigami.execution_root_origins o ON o.workflow_id=r.id AND o.root_id=r.root
        JOIN shikigami.execution_roots e ON e.root_id=r.root AND e.state->'cancelled'='false'::jsonb
          JOIN shikigami.operator_root_grants g ON g.root_id=r.root
         WHERE g.subject=$1->>'subject' AND g.policy_revision=$1->>'revision'
           AND g.deployment=$1->>'deployment' AND g.revoked_at IS NULL AND g.expires_at>clock_timestamp()
        """
        (E.param (E.nonNullable E.jsonb))
        (D.rowList (D.column (D.nonNullable D.text)))

rootText :: RunReference -> Text
rootText ref = "root_" <> T.drop 4 (referenceText ref)

actor :: Scope -> C.Actor
actor scope = C.Actor scope.deployment scope.subject (T.pack (show scope.revision)) scope.expires (const (eligible scope)) (const (pure (permits scope ReadReceipt (Target Nothing Nothing Nothing Nothing))))

submit :: KirokuStore -> Transaction (Either C.Failure a) -> (a -> Result b) -> IO (Result b)
submit store action render = do
  result <- Pool.use store.pool (Tx.transaction Tx.ReadCommitted Tx.Write action)
  pure case result of
    Left _ -> refuse Unavailable
    Right (Right value) -> render value
    Right (Left issue) -> refuse case issue of
      C.Invalid -> Invalid
      C.Missing -> Missing
      C.Conflict -> Conflict
      C.Expired -> Conflict
      C.Unavailable -> Unavailable

preview :: Maybe Source -> Scope -> PreviewRequest -> IO (Result CommandPreview)
preview (Just (Source _ store)) scope (PreviewRequest kind (ReviewControl ref)) = Review.preview store scope kind ref
preview (Just (Source refs store)) scope (PreviewRequest StopRoot target@(RootControl (RootReference ref)))
  | eligible scope =
      resolveRun refs store scope ReadRun ref >>= \case
        Right run
          | ownerGeneration run == 0,
            Just root <- (ownerProof run).rootId,
            Just admission <- ownerAdmission run -> do
              identifiers <- C.newReferences
              let action =
                    Store.observeOriginTx (ownerId run) (ownerProof run).identity admission.agent root >>= \case
                      Right state | state.cancelled == ContinueWork -> C.previewStopTx (actor scope) identifiers root (rootText ref)
                      _ -> pure (Left C.Missing)
              submit store action \review -> case parseCommandReference review.operation of
                Left _ -> refuse Internal
                Right operation -> Ok (CommandPreview review.reference operation StopRoot target review.expires (revisionNumber review.revision) review.affected "Permanently block new admissions across this root. Accepted work can still settle.")
        Left fault -> pure (refuse fault)
        _ -> pure (refuse Missing)
preview _ _ _ = pure (refuse Missing)

confirm :: Maybe Source -> Scope -> Text -> Confirmation -> IO (Result CommandReceipt)
confirm (Just (Source _ store)) scope key body@(Confirmation ref decision reason)
  | permits scope ReadReceipt (Target Nothing Nothing Nothing Nothing) =
      case S.input scope key body of
        Nothing -> pure (refuse Invalid)
        Just submission ->
          S.submit store ((,) <$> S.existingTx submission <*> S.lookupTx submission) >>= \case
            Left err -> pure (refuse err)
            Right (Left err, _) -> pure (refuse err)
            Right (Right (Just receipt), _) -> pure (Ok receipt)
            Right (_, Just ticket) | ticket.kind `elem` ["approve-review", "reject-review"] -> Review.confirm store scope submission ticket
            _ -> root
  where
    root = submit store (C.confirmStopTx (actor scope) ref key decision reason) \receipt -> case parseCommandReference receipt.operation of
      Left _ -> refuse Internal
      Right operation -> Ok (CommandReceipt operation "stop-root" "final" receipt.recordedAt)
confirm _ _ _ _ = pure (refuse Missing)
