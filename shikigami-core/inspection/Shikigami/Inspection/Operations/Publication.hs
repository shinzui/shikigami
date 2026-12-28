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
import System.IO (IOMode (ReadMode), withBinaryFile)

data Publication = Publication Text Word64 [Assignment]

data Assignment = Assignment Text ExecutionRootId UTCTime

instance FromJSON Publication where
  parseJSON = withObject "publication" \fields -> do
    guard (Keys.size fields == 3)
    Publication <$> fields .: "deployment" <*> fields .: "revision" <*> fields .: "roots"

instance FromJSON Assignment where
  parseJSON = withObject "assignment" \fields -> do
    guard (Keys.size fields == 3)
    Assignment <$> fields .: "subject" <*> fields .: "root" <*> fields .: "expires"

publishRootGrants :: KirokuStore -> InspectionSettings -> FilePath -> FilePath -> IO Bool
publishRootGrants store native policyPath assignmentsPath = do
  snapshot <- readBounded policyPath
  manifest <- readBounded assignmentsPath
  case (native.operations, snapshot, manifest) of
    (Just settings, Just policy@(Snapshot deployment revision operators), Just (Publication expected number assignments))
      | validSnapshot native settings policy,
        expected == deployment,
        revision == number,
        length assignments <= 1024 -> do
          let allowed = Map.fromList [(subject, expires) | Entry _ subject expires permissions target <- operators, let scope = Scope deployment revision subject expires permissions target, eligible scope]
              grant (Assignment subject root expiry) = do
                deadline <- Map.lookup subject allowed
                guard (expiry <= deadline)
                pure (Command.RootGrant deployment subject (T.pack (show revision)) root, expiry)
          case traverse grant assignments of
            Nothing -> pure False
            Just grants -> do
              result <-
                Pool.use
                  store.pool
                  ( Session.transaction Session.ReadCommitted Session.Write do
                      advanced <- Tx.statement (object ["deployment" .= deployment, "revision" .= revision]) advance
                      if not advanced
                        then pure False
                        else do
                          Tx.statement deployment retire
                          installed <- traverse (uncurry Command.installGrantTx) grants
                          if and installed then pure True else Tx.condemn >> pure False
                  )
              pure (either (const False) id result)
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
    retire = preparable "UPDATE shikigami.operator_root_grants SET revoked_at=clock_timestamp() WHERE deployment=$1 AND revoked_at IS NULL" (E.param (E.nonNullable E.text)) D.noResult
