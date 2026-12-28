{-# LANGUAGE DataKinds #-}

-- | Insert-once admission and file receipts, keyed by native run and site.
module Shikigami.Repository.Evidence.Store
  ( RunFence (..),
    Admission,
    ReadOutcome,
    ReadStart (..),
    lookupAdmission,
    commitAdmission,
    startRead,
    commitRead,
    inspectEvidenceTx,
  )
where

import Contravariant.Extras (contrazip2, contrazip4, contrazip6)
import Control.Applicative ((<|>))
import Control.Exception (throwIO)
import Data.Aeson ((.=))
import Data.Aeson qualified as JSON
import Data.Functor.Contravariant ((>$<))
import Data.Int (Int32)
import Data.Text (Text)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool (Pool)
import Hasql.Pool qualified as Pool
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as TxSession
import Keiro.Workflow (WorkflowId, WorkflowLeaseLost (..), WorkflowName, unWorkflowId, unWorkflowName)
import Shikigami.Behavior.Error (TransientBehaviorFailure (..))
import Shikigami.Flow.RepositoryEvidence (ReadRequest (..))
import Shikigami.Repository.Evidence

-- | Bound to the workflow instance observed by this execution. The transaction
-- takes the instance row lock before it may publish a receipt.
data RunFence = RunFence
  { workflow :: !WorkflowName,
    runId :: !WorkflowId,
    generation :: !Int,
    owner :: !(Maybe Text)
  }

type Admission = Either EvidenceRefusal EvidencePin

type ReadOutcome = Either EvidenceRefusal EvidenceFile

data ReadStart = Replay !ReadOutcome | Fresh !Int !Int
  deriving stock (Eq, Show)

data RunRow = RunRow !Text !Admission !Int !Int !Int !(Maybe EvidenceRefusal)

lookupAdmission :: Pool -> WorkflowId -> Text -> IO (Maybe Admission)
lookupAdmission pool runId binding =
  runTx pool do
    row <- loadRun runId False
    pure (fmap (admissionFor binding) row)

commitAdmission :: Pool -> RunFence -> Text -> Admission -> IO Admission
commitAdmission pool fence binding outcome = fenced pool fence do
  let (pin, refused) = either (\refusal -> (Nothing, Just (refusalCode refusal))) (\value -> (Just (JSON.toJSON value), Nothing)) outcome
  Tx.statement (fence.runId, binding, pin, refused) insertRun
  row <- loadRun fence.runId False
  pure (maybe (Left RequestConflict) (admissionFor binding) row)

admissionFor :: Text -> RunRow -> Admission
admissionFor binding (RunRow retained outcome _ _ _ _)
  | binding == retained = outcome
  | otherwise = Left RequestConflict

startRead :: Pool -> RunFence -> Text -> EvidencePin -> ReadRequest -> IO ReadStart
startRead pool fence binding pin request = fenced pool fence do
  withRead fence binding pin request \files bytes sites terminal ->
    case terminal <|> siteLimit sites of
      Just refusal -> do
        Tx.statement (fence.runId, refusalCode refusal) markTerminal
        pure (Replay (Left refusal))
      Nothing -> pure (Fresh files bytes)

commitRead :: Pool -> RunFence -> Text -> EvidencePin -> ReadRequest -> Maybe EvidenceLimits -> ReadOutcome -> IO ReadOutcome
commitRead pool fence binding pin request limits proposed = do
  result <- fenced pool fence do
    withRead fence binding pin request \files bytes sites terminal ->
      case terminal <|> siteLimit sites of
        Just refusal -> do
          Tx.statement (fence.runId, refusalCode refusal) markTerminal
          pure (Replay (Left refusal))
        Nothing -> do
          let outcome = account files bytes
              (fileDelta, byteDelta, metadata) = case outcome of
                Left refusal -> (0, 0, JSON.object ["outcome" .= refusalCode refusal])
                Right file -> (1 :: Int, file.bytes, JSON.object ["outcome" .= ("read" :: Text), "bytes" .= file.bytes, "reference" .= file.reference])
              terminalCode = case outcome of
                Left refusal | terminalRefusal refusal -> Just (refusalCode refusal)
                _ -> Nothing
          Tx.statement (fence.runId, fromIntegral request.generation, request.site, request.requestDigest, JSON.toJSON outcome, metadata) insertRead
          Tx.statement (fence.runId, fromIntegral fileDelta, fromIntegral byteDelta, terminalCode) debit
          pure (Replay outcome)
  case result of
    Replay outcome -> pure outcome
    Fresh {} -> throwIO (TransientBehaviorFailure "repository evidence receipt missing")
  where
    account files bytes = case (limits, proposed) of
      (Just budget, Right file)
        | files >= budget.files -> Left FileCountExceeded
        | file.bytes > budget.fileBytes -> Left FileBytesExceeded
        | file.bytes > budget.totalBytes - bytes -> Left TotalBytesExceeded
        | otherwise -> Right file
      (Nothing, Right _) -> Left PolicyDenied
      (_, Left refusal) -> Left refusal

withRead ::
  RunFence ->
  Text ->
  EvidencePin ->
  ReadRequest ->
  (Int -> Int -> Int -> Maybe EvidenceRefusal -> Tx.Transaction ReadStart) ->
  Tx.Transaction ReadStart
withRead fence binding pin request fresh = do
  row <- loadRun fence.runId True
  case row of
    Just value@(RunRow _ _ files bytes sites terminal)
      | admissionFor binding value == Right pin && request.generation == fence.generation -> do
          receipt <- Tx.statement (fence.runId, fromIntegral request.generation, request.site, request.requestDigest) selectRead
          case receipt of
            Just (Just outcome) -> pure (Replay (either Left id (decodeOrConflict outcome)))
            Just Nothing -> pure (Replay (Left RequestConflict))
            Nothing -> fresh files bytes sites terminal
    _ -> pure (Replay (Left RequestConflict))

siteLimit :: Int -> Maybe EvidenceRefusal
siteLimit sites
  | sites >= 128 = Just SiteLimitExceeded
  | otherwise = Nothing

decodeOrConflict :: (JSON.FromJSON value) => JSON.Value -> Either EvidenceRefusal value
decodeOrConflict value = case JSON.fromJSON value of
  JSON.Success result -> Right result
  JSON.Error _ -> Left RequestConflict

loadRun :: WorkflowId -> Bool -> Tx.Transaction (Maybe RunRow)
loadRun runId locked = Tx.statement runId (if locked then lockedRun else selectRun)

-- | The lifecycle and generation must still match when the row lock is
-- acquired. A lease takeover waits for any already-committing receipt.
fenced :: Pool -> RunFence -> Tx.Transaction a -> IO a
fenced pool fence action = do
  outcome <- runTx pool do
    held <- Tx.statement (fence.runId, fence.workflow, fromIntegral fence.generation, fence.owner) lockOwner
    if held then Just <$> action else pure Nothing
  maybe (throwIO WorkflowLeaseLost) pure outcome

runTx :: Pool -> Tx.Transaction a -> IO a
runTx pool tx =
  Pool.use pool (TxSession.transaction TxSession.ReadCommitted TxSession.Write tx)
    >>= either (const (throwIO (TransientBehaviorFailure "repository evidence store unavailable"))) pure

-- | One statement sees consistent counters and selects only public metadata.
-- Callers establish agent ownership before querying it.
inspectEvidenceTx :: WorkflowId -> Tx.Transaction (Maybe (Maybe Text, JSON.Value))
inspectEvidenceTx runId = Tx.statement runId inspect
  where
    inspect =
      preparable
        """
        SELECT runs.admission_refusal,
               jsonb_strip_nulls(jsonb_build_object(
                 'pin', runs.pin,
                 'admissionRefusal', runs.admission_refusal,
                 'terminalRefusal', runs.terminal_refusal,
                 'files', runs.files,
                 'bytes', runs.bytes,
                 'reads', COALESCE((
                   SELECT jsonb_agg(jsonb_build_object('generation', generation, 'site', site) || metadata ORDER BY generation, site)
                   FROM shikigami.repository_evidence_reads
                   WHERE run_id = runs.run_id
                 ), '[]'::jsonb)
               ))
        FROM shikigami.repository_evidence_runs AS runs
        WHERE runs.run_id = $1
        """
        runParam
        (D.rowMaybe ((,) <$> D.column (D.nullable D.text) <*> D.column (D.nonNullable D.jsonb)))

selectRun, lockedRun :: Statement WorkflowId (Maybe RunRow)
selectRun = preparable runColumns runParam (D.rowMaybe runDecoder)
lockedRun = preparable (runColumns <> " FOR UPDATE") runParam (D.rowMaybe runDecoder)

runColumns :: Text
runColumns = "SELECT binding_digest, pin, to_jsonb(admission_refusal), files, bytes, sites, to_jsonb(terminal_refusal) FROM shikigami.repository_evidence_runs WHERE run_id = $1"

runDecoder :: D.Row RunRow
runDecoder =
  makeRow
    <$> D.column (D.nonNullable D.text)
    <*> D.column (D.nullable D.jsonb)
    <*> D.column (D.nullable D.jsonb)
    <*> count
    <*> count
    <*> count
    <*> D.column (D.nullable D.jsonb)
  where
    count = fromIntegral <$> D.column (D.nonNullable D.int4)
    makeRow binding pin refused files bytes sites terminal =
      let outcome = case (pin, refused) of
            (Just value, Nothing) -> decodeOrConflict value
            (Nothing, Just refusal) -> either Left Left (decodeOrConflict refusal)
            _ -> Left RequestConflict
       in RunRow binding outcome files bytes sites (either id id . decodeOrConflict <$> terminal)

insertRun :: Statement (WorkflowId, Text, Maybe JSON.Value, Maybe Text) ()
insertRun =
  preparable
    "INSERT INTO shikigami.repository_evidence_runs (run_id, binding_digest, pin, admission_refusal) VALUES ($1, $2, $3, $4) ON CONFLICT (run_id) DO NOTHING"
    (contrazip4 runParam textParam (E.param (E.nullable E.jsonb)) nullableText)
    D.noResult

selectRead :: Statement (WorkflowId, Int32, Text, Text) (Maybe (Maybe JSON.Value))
selectRead =
  preparable
    "SELECT CASE WHEN request_digest = $4 THEN result END FROM shikigami.repository_evidence_reads WHERE run_id = $1 AND generation = $2 AND site = $3"
    (contrazip4 runParam intParam textParam textParam)
    (D.rowMaybe (D.column (D.nullable D.jsonb)))

insertRead :: Statement (WorkflowId, Int32, Text, Text, JSON.Value, JSON.Value) ()
insertRead =
  preparable
    "INSERT INTO shikigami.repository_evidence_reads (run_id, generation, site, request_digest, result, metadata) VALUES ($1, $2, $3, $4, $5, $6)"
    (contrazip6 runParam intParam textParam textParam jsonParam jsonParam)
    D.noResult

debit :: Statement (WorkflowId, Int32, Int32, Maybe Text) ()
debit =
  preparable
    "UPDATE shikigami.repository_evidence_runs SET files = files + $2, bytes = bytes + $3, sites = sites + 1, terminal_refusal = COALESCE(terminal_refusal, $4) WHERE run_id = $1"
    (contrazip4 runParam intParam intParam nullableText)
    D.noResult

markTerminal :: Statement (WorkflowId, Text) ()
markTerminal =
  preparable
    "UPDATE shikigami.repository_evidence_runs SET terminal_refusal = COALESCE(terminal_refusal, $2) WHERE run_id = $1"
    (contrazip2 runParam textParam)
    D.noResult

lockOwner :: Statement (WorkflowId, WorkflowName, Int32, Maybe Text) Bool
lockOwner =
  preparable
    """
    SELECT true FROM keiro.keiro_workflows
    WHERE workflow_id = $1 AND workflow_name = $2 AND generation = $3
      AND status IN ('running', 'suspended') AND leased_by IS NOT DISTINCT FROM $4
      AND (leased_by IS NULL OR lease_expires_at > clock_timestamp())
    FOR UPDATE
    """
    (contrazip4 runParam (unWorkflowName >$< textParam) intParam nullableText)
    (maybe False id <$> D.rowMaybe (D.column (D.nonNullable D.bool)))

runParam :: E.Params WorkflowId
runParam = unWorkflowId >$< textParam

textParam :: E.Params Text
textParam = E.param (E.nonNullable E.text)

nullableText :: E.Params (Maybe Text)
nullableText = E.param (E.nullable E.text)

intParam :: E.Params Int32
intParam = E.param (E.nonNullable E.int4)

jsonParam :: E.Params JSON.Value
jsonParam = E.param (E.nonNullable E.jsonb)
