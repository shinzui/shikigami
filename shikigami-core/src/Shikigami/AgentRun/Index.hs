-- | A bounded page of first admissions, with live status for retained runs.
module Shikigami.AgentRun.Index
  ( RunIndexQuery (..),
    RunIndexLimit,
    mkRunIndexLimit,
    defaultRunIndexLimit,
    maxRunIndexLimit,
    runIndexLimitInt,
    RunCursor,
    parseRunCursor,
    runCursorText,
    RunIndexPage (..),
    RunIndexRow (..),
    RowStatus (..),
    RunActivity (..),
    DecisionTally (..),
    Reports (..),
    RunIndexFailure (..),
    runIndexFailureText,
    readRunIndex,
    lookupAdmission,
    FirstAdmission (..),
    lookupFirstAdmission,
    lookupFirstAdmissions,
    lookupFirstAdmissionsTx,
    scanFirstAdmissions,
  )
where

import Control.Monad.Trans.Except (ExceptT (..), except, runExceptT, throwE)
import Data.Aeson (object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Types (Pair)
import Data.Bifunctor (first)
import Data.Either (rights)
import Data.Functor.Contravariant ((>$<))
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Text qualified as Text
import Hasql.Decoders qualified as Decoders
import Hasql.Encoders qualified as Encoders
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId, WorkflowInstanceRow (..), unWorkflowId)
import Keiro.Workflow.Instance (WorkflowStatus (..))
import Keiro.Workflow.Types (unWorkflowId)
import Kiroku.Store.Connection (KirokuStore (..))
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.Output (OutputReceipt (..))
import Shikigami.Prelude hiding (view, (.=))
import Shikigami.Workflow.Identity (checkWorkflowId)
import Text.Read (readMaybe)

data RunIndexQuery = RunIndexQuery
  { agent :: !(Maybe AgentName),
    after :: !(Maybe RunCursor),
    limit :: !RunIndexLimit
  }
  deriving stock (Eq, Show)

newtype RunIndexLimit = RunIndexLimit Int
  deriving stock (Eq, Show)

mkRunIndexLimit :: Int -> Either Text RunIndexLimit
mkRunIndexLimit n
  | n < 1 || n > maxRunIndexLimit = Left ("limit must be between 1 and " <> Text.pack (show maxRunIndexLimit))
  | otherwise = Right (RunIndexLimit n)

defaultRunIndexLimit :: RunIndexLimit
defaultRunIndexLimit = RunIndexLimit 20

maxRunIndexLimit :: Int
maxRunIndexLimit = 100

runIndexLimitInt :: RunIndexLimit -> Int
runIndexLimitInt (RunIndexLimit n) = n

-- | The sequence of a first admission, encoded as r followed by a positive
-- signed 64-bit integer in canonical ASCII decimal.
newtype RunCursor = RunCursor Int64
  deriving stock (Eq, Show)

parseRunCursor :: Text -> Either Text RunCursor
parseRunCursor input
  | Just digits <- Text.stripPrefix "r" input,
    Just (leading, _) <- Text.uncons digits,
    leading /= '0',
    Text.length digits <= 19,
    Text.all (\c -> '0' <= c && c <= '9') digits,
    Just n <- readMaybe @Integer (Text.unpack digits),
    n <= toInteger (maxBound :: Int64) =
      Right (RunCursor (fromInteger n))
  | otherwise = Left "invalid run cursor; use the cursor from the previous page"

runCursorText :: RunCursor -> Text
runCursorText (RunCursor n) = "r" <> Text.pack (show n)

data RunIndexPage = RunIndexPage
  { rows :: ![RunIndexRow],
    next :: !(Maybe RunCursor)
  }
  deriving stock (Eq, Show)

data RunIndexRow = RunIndexRow
  { runId :: !WorkflowId,
    agent :: !AgentName,
    principal :: !Text,
    trigger :: !Text,
    admittedAt :: !UTCTime,
    status :: !RowStatus,
    decisions :: !DecisionTally,
    reports :: !Reports
  }
  deriving stock (Eq, Show)

data RowStatus
  = Classified !Status.RunStatusView !(Maybe RunActivity)
  | Uninterpretable
  | NotRetained
  deriving stock (Eq, Show)

data RunActivity = Executing | Parked
  deriving stock (Eq, Show)

data DecisionTally = DecisionTally {allowed :: !Int, refused :: !Int}
  deriving stock (Generic, Eq, Show)
  deriving anyclass (ToJSON)

-- | At most five locations, with the total before truncation.
data Reports = Reports {locations :: ![Text], total :: !Int}
  deriving stock (Generic, Eq, Show)
  deriving anyclass (ToJSON)

data RunIndexFailure
  = RunIndexStoreUnavailable
  | RunIndexRecordInvalid !Text
  deriving stock (Eq, Show)

runIndexFailureText :: RunIndexFailure -> Text
runIndexFailureText = \case
  RunIndexStoreUnavailable -> "the run index is unavailable"
  RunIndexRecordInvalid runId -> "invalid admission or delivery record for run " <> runId

instance ToJSON RunIndexPage where
  toJSON RunIndexPage {rows, next} = object ["runs" .= rows, "next" .= next]

instance ToJSON RunCursor where
  toJSON = toJSON . runCursorText

instance ToJSON RunIndexRow where
  toJSON RunIndexRow {runId, agent, principal, trigger, admittedAt, status, decisions, reports} =
    object
      ( [ "runId" .= unWorkflowId runId,
          "agent" .= agent,
          "principal" .= principal,
          "trigger" .= trigger,
          "admittedAt" .= admittedAt,
          "decisions" .= decisions,
          "reports" .= reports
        ]
          <> statusFields status
      )

statusFields :: RowStatus -> [Pair]
statusFields status =
  [ "status" .= label,
    "activity" .= activity,
    "startedAt" .= startedAt,
    "completedAt" .= completedAt,
    "failure" .= fmap failureObject failure
  ]
    <> ["outcome" .= value | Classified view _ <- [status], Just value <- [view.outcome]]
  where
    (label, activity, startedAt, completedAt, failure) = case status of
      Classified view running -> (Status.lifecycleText view.lifecycle, activityText <$> running, view.startedAt, view.completedAt, view.failure)
      Uninterpretable -> ("uninterpretable", Nothing, Nothing, Nothing, Nothing)
      NotRetained -> ("not-retained", Nothing, Nothing, Nothing, Nothing)
    activityText :: RunActivity -> Text
    activityText Executing = "executing"
    activityText Parked = "parked"
    failureObject Status.RunFailure {kind, reason} = object ["kind" .= Status.failureKindText kind, "reason" .= reason]

readRunIndex :: KirokuStore -> RunIndexQuery -> IO (Either RunIndexFailure RunIndexPage)
readRunIndex store query = runExceptT do
  admissions <- ExceptT (first (const RunIndexStoreUnavailable) <$> Pool.use store.pool (Session.statement query indexStatement))
  let (page, extra) = splitAt (runIndexLimitInt query.limit) admissions
      next = case extra of
        [] -> Nothing
        _ -> fst <$> listToMaybe (reverse page)
  rows <- traverse (readRow store . snd) page
  pure RunIndexPage {rows, next}

readRow :: KirokuStore -> Admission -> ExceptT RunIndexFailure IO RunIndexRow
readRow store Admission {runId, principal, agent = agentText, trigger = triggerText, admittedAt, decisions, deliveries} = do
  (agent, trigger, recorded) <- except $ maybe (Left invalid) Right do
    agent <- agentText >>= either (const Nothing) Just . mkAgentName
    trigger <- triggerText
    locations <- sequence deliveries.locations
    pure (agent, trigger, Reports locations deliveries.total)
  facts <- liftIO (Status.gatherAdmittedRunFacts store agent runId)
  (status, reports) <- case facts of
    Left Status.RunStatusStoreUnavailable -> throwE RunIndexStoreUnavailable
    Left Status.RunStatusHistoryInvalid -> pure (Uninterpretable, recorded)
    Right Nothing -> pure (NotRetained, recorded)
    Right (Just retained) -> case traverse Aeson.fromJSON (Map.lookup "deliver-outputs" retained.steps) of
      Aeson.Error _ -> pure (Uninterpretable, recorded)
      Aeson.Success receipts -> do
        let view = Status.classifyRun agent runId retained
            activity = case (view.lifecycle, (.status) <$> retained.instance_) of
              (Status.Running, Just WfSuspended) -> Just Parked
              (Status.Running, Just WfRunning) -> Just Executing
              _ -> Nothing
        reports <- except (maybe (Right recorded) (maybe (Left invalid) Right . mergeReports deliveries recorded) receipts)
        pure (Classified view activity, reports)
  pure RunIndexRow {runId, agent, principal, trigger, admittedAt, status, decisions, reports}
  where
    invalid = RunIndexRecordInvalid (unWorkflowId runId)

mergeReports :: RecordedDeliveries -> Reports -> [Either Text OutputReceipt] -> Maybe Reports
mergeReports recorded visible receipts = do
  locations <-
    if length inline == recorded.total - recorded.publishedTotal
      then case restoreOrder (zip recorded.isPublished visible.locations) inline of
        Just ordered -> Just ordered
        Nothing -> fallback
      else fallback
  pure Reports {locations, total = length inline + recorded.publishedTotal}
  where
    inline = map (.location) (rights receipts)
    fallback = (firstInline <>) <$> sequence (take (5 - length firstInline) recorded.published)
      where
        firstInline = take 5 inline

    -- The record holds up to 512 characters of each journal path.
    restoreOrder [] _ = Just []
    restoreOrder ((True, location) : rest) paths = (location :) <$> restoreOrder rest paths
    restoreOrder ((False, location) : rest) (path : paths)
      | Text.take 512 path == location = (path :) <$> restoreOrder rest paths
    restoreOrder _ _ = Nothing

data Admission = Admission
  { admittedAt :: !UTCTime,
    runId :: !WorkflowId,
    principal :: !Text,
    agent :: !(Maybe Text),
    trigger :: !(Maybe Text),
    decisions :: !DecisionTally,
    deliveries :: !RecordedDeliveries
  }

data RecordedDeliveries = RecordedDeliveries
  { locations :: ![Maybe Text],
    total :: !Int,
    isPublished :: ![Bool],
    published :: ![Maybe Text],
    publishedTotal :: !Int
  }

indexStatement :: Statement RunIndexQuery [(RunCursor, Admission)]
indexStatement =
  preparable
    """
    WITH page AS MATERIALIZED (
      SELECT a.seq, a.at, a.run_id, a.principal, a.agent,
             CASE WHEN jsonb_typeof(a.payload->'trigger') = 'string' THEN a.payload->>'trigger' END AS trigger
        FROM shikigami.action_record a
       WHERE a.kind = 'run.admitted'
         AND a.run_id IS NOT NULL
         AND ($1::text IS NULL OR a.agent = $1)
         AND ($2::bigint IS NULL OR a.seq < $2)
         AND NOT EXISTS (
           SELECT 1 FROM shikigami.action_record b
            WHERE b.run_id = a.run_id AND b.seq < a.seq AND b.kind = 'run.admitted')
       ORDER BY a.seq DESC
       LIMIT $3
    )
    SELECT a.seq, a.at, a.run_id, a.principal, a.agent, a.trigger,
           d.allowed, d.refused,
           coalesce(o.locations, '{}'), o.total, coalesce(o.is_published, '{}'),
           coalesce(o.published, '{}'), o.published_total
      FROM page a
      CROSS JOIN LATERAL (
        SELECT count(*) FILTER (WHERE payload->>'decision' = 'allowed') AS allowed,
               count(*) FILTER (WHERE payload->>'decision' IS DISTINCT FROM 'allowed') AS refused
          FROM shikigami.action_record
         WHERE run_id = a.run_id AND kind = 'authority.decided'
      ) d
      CROSS JOIN LATERAL (
        SELECT array_agg(location ORDER BY seq) FILTER (WHERE n <= 5) AS locations,
               count(*) AS total,
               array_agg(published ORDER BY seq) FILTER (WHERE n <= 5) AS is_published,
               array_agg(location ORDER BY seq) FILTER (WHERE published AND pn <= 5) AS published,
               count(*) FILTER (WHERE published) AS published_total
          FROM (
            SELECT seq,
                   CASE WHEN jsonb_typeof(payload->'location') = 'string' THEN payload->>'location' END AS location,
                   (payload->>'step') IS NOT DISTINCT FROM 'outbox-publish' AS published,
                   row_number() OVER (ORDER BY seq) AS n,
                   count(*) FILTER (WHERE payload->>'step' = 'outbox-publish') OVER (ORDER BY seq) AS pn
              FROM shikigami.action_record
             WHERE run_id = a.run_id AND kind = 'output.delivered'
          ) deliveries
      ) o
     ORDER BY a.seq DESC
    """
    indexParams
    (Decoders.rowList ((,) <$> (RunCursor <$> column Decoders.int8) <*> admission))
  where
    column = Decoders.column . Decoders.nonNullable
    text = Decoders.column (Decoders.nullable Decoders.text)
    count = fromIntegral <$> column Decoders.int8
    locations = column (Decoders.listArray (Decoders.nullable Decoders.text))
    admission =
      Admission
        <$> column Decoders.timestamptz
        <*> column (Decoders.refine checkWorkflowId Decoders.text)
        <*> column Decoders.text
        <*> text
        <*> text
        <*> (DecisionTally <$> count <*> count)
        <*> (RecordedDeliveries <$> locations <*> count <*> column (Decoders.listArray (Decoders.nonNullable Decoders.bool)) <*> locations <*> count)

-- | The original admission is authoritative even if a duplicate was appended
-- under another principal. Never filter the owner before choosing the row.
lookupAdmission :: KirokuStore -> WorkflowId -> IO (Either RunIndexFailure (Maybe (AgentName, Text)))
lookupAdmission store runId =
  fmap (fmap (fmap (\row -> (row.agent, row.principal)))) (lookupFirstAdmission store runId)

-- | Durable identity for links. Always choose the first row before any
-- authorization filter, even if a later duplicate has better metadata.
data FirstAdmission = FirstAdmission
  { sequenceNumber :: !Int64,
    admittedAt :: !UTCTime,
    agent :: !AgentName,
    principal :: !Text,
    idempotencyKey :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

lookupFirstAdmission :: KirokuStore -> WorkflowId -> IO (Either RunIndexFailure (Maybe FirstAdmission))
lookupFirstAdmission store runId = do
  result <- lookupFirstAdmissions store [runId]
  pure (result >>= sequence . Map.lookup runId)

-- | A malformed first row still owns its position. Never fall through to a
-- later admission or interpret an invalid owner as a pending HTTP request.
lookupFirstAdmissions :: KirokuStore -> [WorkflowId] -> IO (Either RunIndexFailure (Map.Map WorkflowId (Either RunIndexFailure FirstAdmission)))
lookupFirstAdmissions store ids = do
  result <- Pool.use store.pool (Session.statement (map unWorkflowId ids) firstAdmissions)
  pure (admissionsById <$> first (const RunIndexStoreUnavailable) result)

lookupFirstAdmissionsTx :: [WorkflowId] -> Tx.Transaction (Map.Map WorkflowId (Either RunIndexFailure FirstAdmission))
lookupFirstAdmissionsTx ids = admissionsById <$> Tx.statement (map unWorkflowId ids) firstAdmissions

admissionsById :: [(RunCursor, WorkflowId, Either RunIndexFailure FirstAdmission)] -> Map.Map WorkflowId (Either RunIndexFailure FirstAdmission)
admissionsById = Map.fromList . map (\(_, wid, row) -> (wid, row))

firstAdmissions :: Statement [Text] [(RunCursor, WorkflowId, Either RunIndexFailure FirstAdmission)]
firstAdmissions =
  preparable
    """
    SELECT a.seq, a.at, a.run_id, a.agent, a.principal, a.payload->'idempotencyKey'
      FROM (SELECT DISTINCT unnest($1::text[]) AS run_id) AS wanted
      CROSS JOIN LATERAL (
        SELECT seq, at, run_id, agent, principal, payload
          FROM shikigami.action_record
         WHERE kind='run.admitted' AND run_id=wanted.run_id ORDER BY seq LIMIT 1
      ) AS a
    """
    (Encoders.param (Encoders.nonNullable (Encoders.foldableArray (Encoders.nonNullable Encoders.text))))
    (Decoders.rowList firstRow)

-- | Scan in descending sequence order without reading any reports or decisions.
-- The exclusive boundary is the last examined sequence, even for an invalid
-- owner. New admissions cannot displace an existing continuation.
scanFirstAdmissions :: KirokuStore -> RunIndexQuery -> IO (Either RunIndexFailure ([(WorkflowId, Either RunIndexFailure FirstAdmission)], Maybe RunCursor))
scanFirstAdmissions store query = do
  result <- Pool.use store.pool (Session.statement query statement)
  pure do
    rows <- first (const RunIndexStoreUnavailable) result
    let (page, probe) = splitAt (runIndexLimitInt query.limit) rows
        next = case (reverse page, probe) of
          ((cursor, _, _) : _, _ : _) -> Just cursor
          _ -> Nothing
    pure ([(wid, row) | (_, wid, row) <- page], next)
  where
    statement =
      preparable
        """
        SELECT a.seq, a.at, a.run_id, a.agent, a.principal, a.payload->'idempotencyKey'
          FROM shikigami.action_record a
         WHERE a.kind='run.admitted' AND a.run_id IS NOT NULL
           AND ($1::text IS NULL OR a.agent=$1)
           AND ($2::bigint IS NULL OR a.seq < $2)
           AND NOT EXISTS (
             SELECT 1 FROM shikigami.action_record b
              WHERE b.run_id=a.run_id AND b.kind='run.admitted' AND b.seq<a.seq)
         ORDER BY a.seq DESC LIMIT $3
        """
        indexParams
        (Decoders.rowList firstRow)

firstRow :: Decoders.Row (RunCursor, WorkflowId, Either RunIndexFailure FirstAdmission)
firstRow =
  assemble
    <$> column Decoders.int8
    <*> column Decoders.timestamptz
    <*> column (Decoders.refine checkWorkflowId Decoders.text)
    <*> Decoders.column (Decoders.nullable Decoders.text)
    <*> column Decoders.text
    <*> Decoders.column (Decoders.nullable Decoders.jsonb)
  where
    column = Decoders.column . Decoders.nonNullable
    assemble number timestamp run name principal value =
      let key = case value of Just (Aeson.String k) -> Just k; _ -> Nothing
          row = case name >>= either (const Nothing) Just . mkAgentName of
            Just agent | not (Text.null (Text.strip principal)) -> Right (FirstAdmission number timestamp agent principal key)
            _ -> Left (RunIndexRecordInvalid (unWorkflowId run))
       in (RunCursor number, run, row)

indexParams :: Encoders.Params RunIndexQuery
indexParams =
  ( ((fmap agentNameText . (.agent)) >$< Encoders.param (Encoders.nullable Encoders.text))
      <> (fmap (\(RunCursor n) -> n) . (.after) >$< Encoders.param (Encoders.nullable Encoders.int8))
      <> (fromIntegral . (+ 1) . runIndexLimitInt . (.limit) >$< Encoders.param (Encoders.nonNullable Encoders.int8))
  )
