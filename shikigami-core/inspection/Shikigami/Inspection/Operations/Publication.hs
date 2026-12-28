{-# LANGUAGE MultilineStrings #-}

-- | Offline administrative publication. Retire the previous write policy
-- before switching the gateway's credential file. A failed or delayed
-- credential rollout then leaves writes unavailable for the old revision.
module Shikigami.Inspection.Operations.Publication (publishRootGrants) where

import Control.Monad (guard)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Data.Word (Word64)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Session
import Kiroku.Store.Connection (KirokuStore (..))
import Shikigami.Execution.Identity (ExecutionRootId)
import Shikigami.Inspection.Command qualified as Command
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Settings
import Shikigami.Workflow.Identity (checkWorkflowId)
import System.IO (IOMode (ReadMode), withBinaryFile)

data Publication = Publication Text Word64 [Assignment] [RunGrant]

data RunGrant = RunGrant Text Text Text UTCTime

instance FromJSON RunGrant where
  parseJSON = withObject "run grant" \fields -> do
    guard (Keys.size fields == 4)
    grant@(RunGrant _ kind wid _) <- RunGrant <$> fields .: "subject" <*> fields .: "command" <*> fields .: "run" <*> fields .: "expires"
    guard (kind `elem` ["cancel-run", "cancel-worker", "resume-handoff"])
    either (fail . show) (const (pure grant)) (checkWorkflowId wid)

data Assignment = Assignment Text ExecutionRootId UTCTime

instance FromJSON Publication where
  parseJSON = withObject "publication" \fields -> do
    guard (all (`elem` ["deployment", "revision", "roots", "runs"]) (Keys.keys fields))
    Publication <$> fields .: "deployment" <*> fields .: "revision" <*> fields .: "roots" <*> (if Keys.member "runs" fields then fields .: "runs" else pure [])

instance FromJSON Assignment where
  parseJSON = withObject "assignment" \fields -> do
    guard (Keys.size fields == 3)
    Assignment <$> fields .: "subject" <*> fields .: "root" <*> fields .: "expires"

publishRootGrants :: KirokuStore -> InspectionSettings -> FilePath -> FilePath -> IO Bool
publishRootGrants store native policyPath assignmentsPath = do
  snapshot <- readBounded policyPath
  manifest <- readBounded assignmentsPath
  case (native.operations, snapshot, manifest) of
    (Just settings, Just policy@(Snapshot deployment revision operators), Just (Publication expected number assignments runs))
      | validSnapshot native settings policy,
        expected == deployment,
        revision == number,
        length assignments + length runs <= 1024 -> do
          let allowed = Map.fromList [(subject, expires) | Entry _ subject expires permissions target <- operators, let scope = Scope deployment revision subject expires permissions target, eligible scope]
              grant (Assignment subject root expiry) = do
                deadline <- Map.lookup subject allowed
                guard (expiry <= deadline)
                pure (Command.RootGrant deployment subject (T.pack (show revision)) root, expiry)
              control subject kind target expires = object ["deployment" .= deployment, "subject" .= subject, "revision" .= revision, "permission" .= (kind :: Text), "target" .= (target :: Text), "expires" .= expires]
              approvals = [control subject "reviews.decide" "" expires | Entry _ subject expires permissions target <- operators, Map.member subject allowed, let scope = Scope deployment revision subject expires permissions target, granted scope ReadReview && granted scope DecideReview]
              runGrant (RunGrant subject kind wid expiry) = do
                deadline <- Map.lookup subject allowed
                guard (expiry <= deadline)
                pure (control subject kind wid expiry)
          case (traverse grant assignments, traverse runGrant runs) of
            (Just grants, Just controls) -> do
              result <-
                Pool.use
                  store.pool
                  ( Session.transaction Session.ReadCommitted Session.Write do
                      advanced <- Tx.statement (object ["deployment" .= deployment, "revision" .= revision]) advance
                      if not advanced
                        then pure False
                        else do
                          Tx.statement deployment retire
                          Tx.statement deployment (preparable "DELETE FROM shikigami.operator_control_grants WHERE deployment=$1" (E.param (E.nonNullable E.text)) D.noResult)
                          Tx.statement (toJSON (approvals <> controls)) install
                          installed <- traverse (uncurry Command.installGrantTx) grants
                          if and installed then pure True else Tx.condemn >> pure False
                  )
              pure (either (const False) id result)
            _ -> pure False
    _ -> pure False
  where
    readBounded :: (FromJSON a) => FilePath -> IO (Maybe a)
    readBounded file = withBinaryFile file ReadMode \handle -> do
      bytes <- BS.hGet handle 1048577
      pure (if BS.length bytes <= 1048576 then decodeStrict' bytes else Nothing)
    advance =
      preparable
        """
        INSERT INTO shikigami.operator_policy_revisions AS current (deployment,revision)
        SELECT $1::jsonb->>'deployment',($1->>'revision')::numeric
        ON CONFLICT (deployment) DO UPDATE
           SET revision=EXCLUDED.revision, published_at=clock_timestamp()
         WHERE current.revision < EXCLUDED.revision
        """
        (E.param (E.nonNullable E.jsonb))
        ((== 1) <$> D.rowsAffected)
    install =
      preparable
        "INSERT INTO shikigami.operator_control_grants(deployment,subject,policy_revision,permission,target,expires_at) SELECT r->>'deployment',r->>'subject',r->>'revision',r->>'permission',r->>'target',(r->>'expires')::timestamptz FROM jsonb_array_elements($1) r"
        (E.param (E.nonNullable E.jsonb))
        D.noResult
    retire = preparable "UPDATE shikigami.operator_root_grants SET revoked_at=clock_timestamp() WHERE deployment=$1 AND revoked_at IS NULL" (E.param (E.nonNullable E.text)) D.noResult
