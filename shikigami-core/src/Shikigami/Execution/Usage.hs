-- | The bounded, non-billing portion of a terminal provider response.
module Shikigami.Execution.Usage where

import Baikai.Cost qualified as C
import Baikai.Evidence qualified as Evidence
import Baikai.Usage qualified as U
import Data.Aeson (FromJSON, ToJSON, object, toJSON, (.=))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Generics (Generic)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Numeric.Natural (Natural)
import Shikigami.Execution.AssignmentKey (AssignmentKey)

data Charge = Charge {basis :: !Text, microUsd :: !Natural, reasons :: ![Text]}
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Observation = Observation
  { revision :: !Int,
    input :: !(Maybe Natural),
    output :: !(Maybe Natural),
    cacheRead :: !(Maybe Natural),
    cacheWrite :: !(Maybe Natural),
    reasoning :: !(Maybe Natural),
    total :: !(Maybe Natural),
    charge :: !(Maybe Charge),
    observedModel :: !(Maybe Text)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

observe :: Evidence.ModelCallEvidence -> Observation
observe evidence = case Evidence.observedValue evidence.usage of
  Nothing -> empty
  Just usage -> measure usage model
  where
    model = Text.take 256 <$> Evidence.observedValue evidence.observedModel
    empty = Observation 1 Nothing Nothing Nothing Nothing Nothing Nothing Nothing model

measure :: U.Usage -> Maybe Text -> Observation
measure usage model =
  let available category = case usage.availability of
        Just info -> not info.inconsistent && Set.notMember category info.missingCategories
        _ -> False
      known category quantity = if available category then Just quantity else Nothing
      input = known U.InputUsage usage.inputTokens
      output = known U.OutputUsage usage.outputTokens
      cacheRead = known U.CacheReadUsage usage.cacheReadTokens
      cacheWrite = known U.CacheWriteUsage usage.cacheWriteTokens
      reasoning = case (output, usage.reasoningTokens) of
        (Just n, Just r) | r <= n -> Just r
        _ -> Nothing
      total = do
        parts <- sequence [input, output, cacheRead, cacheWrite]
        if sum parts == usage.totalTokens then Just usage.totalTokens else Nothing
      cost = usage.cost
      sources = cost.basis.sources
      reasons = cost.basis.estimateReasons
      -- Drop provider-supplied values in reasons such as tier mismatch.
      labels = Set.toAscList (Set.map (Text.takeWhile (/= ' ') . Text.pack . show) reasons)
      amount = ceiling (cost.usd * 1000000)
      charge
        | cost.usd < 0 || cost.usd > fromIntegral (maxBound :: Int) = Nothing
        | sources == Set.singleton C.ProviderReportedTotal && Set.null reasons = Just (Charge "reported" amount [])
        | sources == Set.singleton C.StandardTokenRates = Just (Charge "standard-rate" amount labels)
        | sources == Set.singleton C.ResolvedTokenRates = Just (Charge "resolved-rate" amount labels)
        | otherwise = Nothing
   in Observation 1 input output cacheRead cacheWrite reasoning total charge model

-- | Fill gaps only inside the accepting transaction. An immutable conflict
-- must roll back its owner's write, even during late settlement.
publish :: Text -> Text -> Text -> Observation -> Tx.Transaction ()
publish namespace attempt owner facts =
  Tx.statement
    (object ["namespace" .= namespace, "attempt" .= attempt, "owner" .= owner, "facts" .= facts])
    ( preparable
        """
        -- The selection owner already publishes a mapped decision in this
        -- transaction. Root-only and evidence-only calls have no such owner.
        WITH mapped AS (
          SELECT true FROM shikigami.decision_resource_calls
          WHERE $1->>'namespace' = 'decision' AND call_id = $1->>'attempt' AND receipt ? 'assignmentId'
        ), published AS (
          INSERT INTO shikigami.usage_observations AS o (namespace,attempt_id,owner_id,facts)
          SELECT $1->>'namespace',$1->>'attempt',$1->>'owner',$1->'facts'
          WHERE NOT EXISTS (SELECT FROM mapped)
          ON CONFLICT (namespace,attempt_id) DO UPDATE SET facts=EXCLUDED.facts
          WHERE o.owner_id=EXCLUDED.owner_id
            AND jsonb_strip_nulls(o.facts) <@ jsonb_strip_nulls(EXCLUDED.facts)
          RETURNING true
        )
        SELECT * FROM published UNION ALL SELECT * FROM mapped
        """
        (E.param (E.nonNullable E.jsonb))
        (D.singleRow (D.column (D.nonNullable D.bool)))
    )
    >> pure ()

data Member = Member
  { assignment :: !AssignmentKey,
    workflow :: !Text,
    agent :: !Text,
    principal :: !Text,
    runKey :: !(Maybe Text),
    parent :: !(Maybe Text),
    conversation :: !(Maybe Text),
    epoch :: !(Maybe Int),
    generation :: !Int,
    message :: !(Maybe Text),
    session :: !(Maybe Text),
    covered :: !Bool
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

recordMember :: Member -> Tx.Transaction ()
recordMember member =
  Tx.statement
    (toJSON member)
    ( preparable
        """
        INSERT INTO shikigami.usage_members AS m
        (assignment_id,workflow_id,agent,principal,run_key,parent_id,conversation_id,epoch,generation,message_id,session_id,covered)
        VALUES ($1->>'assignment',$1->>'workflow',$1->>'agent',$1->>'principal',$1->>'runKey',$1->>'parent',
                $1->>'conversation',($1->>'epoch')::bigint,($1->>'generation')::bigint,$1->>'message',$1->>'session',($1->>'covered')::boolean)
        ON CONFLICT (assignment_id) DO UPDATE SET session_id=COALESCE(m.session_id,EXCLUDED.session_id)
          WHERE (m.workflow_id,m.agent,m.principal,m.run_key,m.parent_id,m.conversation_id,m.epoch,m.generation,m.message_id,m.covered)
            IS NOT DISTINCT FROM (EXCLUDED.workflow_id,EXCLUDED.agent,EXCLUDED.principal,EXCLUDED.run_key,EXCLUDED.parent_id,
                                  EXCLUDED.conversation_id,EXCLUDED.epoch,EXCLUDED.generation,EXCLUDED.message_id,EXCLUDED.covered)
            AND (m.session_id IS NULL OR EXCLUDED.session_id IS NULL OR m.session_id=EXCLUDED.session_id)
        RETURNING true
        """
        (E.param (E.nonNullable E.jsonb))
        (D.singleRow (D.column (D.nonNullable D.bool)))
    )
    >> pure ()

-- This update intentionally does not create coverage for pre-migration runs.
bindSession :: AssignmentKey -> Text -> Tx.Transaction ()
bindSession key session =
  Tx.statement
    (object ["assignment" .= key, "session" .= session])
    ( preparable
        """
        UPDATE shikigami.usage_members SET session_id=CASE WHEN session_id IS NULL OR session_id=$1->>'session'
          THEN $1->>'session' ELSE NULL END WHERE assignment_id=$1->>'assignment' RETURNING session_id
        """
        (E.param (E.nonNullable E.jsonb))
        (D.rowMaybe (D.column (D.nonNullable D.text)))
    )
    >> pure ()

-- External coding agents can make calls invisible to the selection ledger.
-- Losing coverage is monotonic and coupled to the child's journal admission.
markOpaque :: Text -> Tx.Transaction ()
markOpaque parent =
  Tx.statement
    parent
    ( preparable
        "UPDATE shikigami.usage_members SET covered=false WHERE workflow_id=$1 AND conversation_id IS NULL AND covered"
        (E.param (E.nonNullable E.text))
        D.noResult
    )
