{-# LANGUAGE MultilineStrings #-}

-- | Private approval metadata. The version lives in the original ingest
-- object so a missing row cannot turn a guarded wait into a legacy one.
module Shikigami.Approval.Binding (Subject (..), Binding (..), Stored (..), stamp, publicReference, inputDigest, publishTx, lookupTx) where

import Data.Aeson (FromJSON, ToJSON (..), Value (..), object, (.=))
import Data.Aeson qualified as A
import Data.Aeson.KeyMap qualified as KM
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Time (UTCTime)
import Data.UUID (UUID)
import Data.UUID.V5 qualified as UUID
import GHC.Generics (Generic)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowExpectation (..), WorkflowKey, unWorkflowId)
import Keiro.Workflow.Guard qualified as Guard
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Prelude (nameBytes)

data Subject = Output Text | Permission Text UTCTime | Other
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Binding = Binding
  { parent :: !WorkflowExpectation,
    child :: !WorkflowExpectation,
    subject :: !Subject,
    digest :: !Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Stored = Stored {reference :: !UUID, review :: !Text, binding :: !Binding}
  deriving stock (Eq, Show)

stamp :: Value -> Value
stamp (Object fields) = Object (KM.insert "reviewVersion" (Number 1) fields)
stamp value = value

-- Derive an opaque navigation key distinct from both the workflow id
-- and its secret allocation. Only a live binding can resolve this key.
publicReference :: Text -> UUID
publicReference key = UUID.generateNamed UUID.namespaceURL (nameBytes ("shikigami.operations.review/1/" <> key))

inputDigest :: Value -> Text
inputDigest = versionedDigest "shikigami.approval.ingest/1"

-- The association lock and journal append precede the Keiro guard. Never
-- append inside the guard. A replay must find the row created by the first
-- append, including the incarnation and the original duration.
publishTx :: Bool -> Text -> WorkflowKey -> Int -> WorkflowKey -> Subject -> Value -> Transaction Bool
publishTx fresh identifier parent generation child subject stored =
  Guard.lockWorkflowInstancesTx [parent, child] >>= \case
    Right rows
      | Just p <- Guard.expectation <$> Map.lookup parent rows,
        Just c <- Guard.expectation <$> Map.lookup child rows,
        fromIntegral p.generation == generation,
        c.generation == 0 -> do
          let binding = Binding p c subject (inputDigest stored)
              key = unWorkflowId (snd child)
          if fresh
            then
              Tx.statement (object ["reference" .= publicReference identifier, "review" .= identifier, "id" .= key, "binding" .= binding]) $
                preparable
                  """
                  INSERT INTO shikigami.approval_bindings(review_ref,review_id,child_id,binding)
                  VALUES (($1::jsonb->>'reference')::uuid,$1->>'review',$1->>'id',$1->'binding')
                  ON CONFLICT DO NOTHING RETURNING true
                  """
                  (E.param (E.nonNullable E.jsonb))
                  ((== Just True) <$> D.rowMaybe (D.column (D.nonNullable D.bool)))
            else
              lookupTx key >>= \case
                Just saved -> pure (saved.review == identifier && saved.binding == binding)
                Nothing -> pure False
    _ -> pure False

lookupTx :: Text -> Transaction (Maybe Stored)
lookupTx key =
  Tx.statement key $
    preparable
      "SELECT review_ref,review_id,binding FROM shikigami.approval_bindings WHERE child_id=$1"
      (E.param (E.nonNullable E.text))
      (D.rowMaybe (Stored <$> D.column (D.nonNullable D.uuid) <*> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable (D.refine decode D.jsonb))))
  where
    decode value = case A.fromJSON value of
      A.Success binding -> Right binding
      A.Error _ -> Left "invalid approval binding"
