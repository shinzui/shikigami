-- | Usage inventory follows admitted assignments. Neither session balances
-- nor a transcript (which can be replayed) are an attempt inventory.
module Shikigami.AgentRun.Usage
  ( Failure (..),
    Report (..),
    Summary (..),
    Measurement (..),
    CostGroup (..),
    Detail (..),
    OperationsGrant (..),
    Breakdown (..),
    readOperationsTx,
    aggregate,
    readRunUsage,
    readConversationUsage,
    readAuthorizedUsage,
  )
where

import Control.Monad (foldM, forM, unless)
import Control.Monad.Trans.Except (ExceptT (..), runExceptT, throwE)
import Data.Aeson (FromJSON, ToJSON (..), Value, object, (.=))
import Data.Aeson qualified as A
import Data.Aeson.KeyMap qualified as Keys
import Data.List (sortOn)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Generics (Generic)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Statement (preparable)
import Hasql.Transaction qualified as Tx
import Hasql.Transaction.Sessions qualified as Tx
import Keiro.Workflow.Types (WorkflowId, unWorkflowId)
import Kioku.Id (parseId)
import Kioku.Session qualified as Session
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.Decision.Evidence (InvocationBinding)
import Shikigami.Execution.AssignmentKey
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Usage (Charge (..), Member (..), Observation (..))
import Shikigami.Memory.Access (shikigamiMemorySpace)
import Shikigami.Workflow.Identity (checkWorkflowId)

data Failure = Missing | Invalid | Unavailable deriving stock (Eq, Show)

data Measurement = Measurement {known :: !(Maybe Integer), observed :: !Integer, eligible :: !Integer}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data CostGroup = CostGroup {currency :: !Text, unit :: !Text, basis :: !Text, revision :: !Int, reasons :: ![Text], amount :: !Measurement}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Summary = Summary
  { inventoryComplete :: !Bool,
    sent :: !(Maybe Integer),
    uncertain :: !Integer,
    refused :: !Integer,
    input :: !Measurement,
    output :: !Measurement,
    cacheRead :: !Measurement,
    cacheWrite :: !Measurement,
    reasoning :: !Measurement,
    total :: !Measurement,
    costs :: ![CostGroup],
    costObserved :: !Integer,
    models :: ![Text],
    groupsTruncated :: !Bool
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Detail = Detail
  { workflow :: !Text,
    session :: !(Maybe Text),
    assignment :: !(Maybe AssignmentKey),
    operation :: !Text,
    epoch :: !(Maybe Int),
    generation :: !Int,
    message :: !(Maybe Text),
    ordinal :: !Integer,
    attempt :: !Text,
    purpose :: !Text,
    selectedModel :: !Text,
    observedModel :: !(Maybe Text),
    phase :: !Text,
    observation :: !(Maybe Observation)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Report = Report {summary :: !Summary, attempts :: ![Detail], next :: !(Maybe Int)}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- A measured zero contributes one observation. Reasoning never adds to total.
aggregate :: Bool -> [Detail] -> Summary
aggregate covered rows =
  let calls = filter ((== "sent") . (.phase)) rows
      count = toInteger (length calls)
      uncertain = toInteger (length (filter ((== "uncertain") . (.phase)) rows))
      refused = toInteger (length (filter ((== "refused") . (.phase)) rows))
      facts = mapMaybe (.observation) calls
      measure project = foldl' (\m n -> add m (toInteger n)) (Measurement Nothing 0 count) (mapMaybe project facts)
      add m n = Measurement (Just (maybe n (+ n) m.known)) (m.observed + 1) count
      amounts = [((c.basis, o.revision, c.reasons), toInteger c.microUsd) | o <- facts, Just c <- [o.charge]]
      grouped = Map.toAscList (Map.fromListWith (++) [(key, [n]) | (key, n) <- amounts])
      costs = [CostGroup "USD" "millionth" basis revision reasons (foldl' add (Measurement Nothing 0 count) ns) | ((basis, revision, reasons), ns) <- take 100 grouped]
      models = Set.toAscList (Set.fromList [maybe d.selectedModel id d.observedModel | d <- calls])
   in Summary
        (covered && uncertain == 0)
        (if (covered && uncertain == 0) || count > 0 then Just count else Nothing)
        uncertain
        refused
        (measure (.input))
        (measure (.output))
        (measure (.cacheRead))
        (measure (.cacheWrite))
        (measure (.reasoning))
        (measure (.total))
        costs
        (toInteger (length amounts))
        (take 100 models)
        (length grouped > 100 || length models > 100)

-- Each merge retains only the lowest 100 keys. A key omitted by either
-- side cannot become one of the lowest 100 in their union.
combine :: Summary -> Summary -> Summary
combine left right =
  let plus Nothing Nothing = Nothing
      plus a b = Just (maybe 0 id a + maybe 0 id b)
      add (Measurement a b c) (Measurement x y z) = Measurement (plus a x) (b + y) (c + z)
      total = add left.total right.total
      complete = left.inventoryComplete && right.inventoryComplete
      groups = Map.fromListWith add [((g.basis, g.revision, g.reasons), g.amount) | g <- left.costs <> right.costs]
      costs = [CostGroup "USD" "millionth" basis revision reasons (amount {eligible = total.eligible}) | ((basis, revision, reasons), amount) <- take 100 (Map.toAscList groups)]
      models = Set.fromList (left.models <> right.models)
   in Summary
        complete
        (if complete || total.eligible > 0 then Just total.eligible else Nothing)
        (left.uncertain + right.uncertain)
        (left.refused + right.refused)
        (add left.input right.input)
        (add left.output right.output)
        (add left.cacheRead right.cacheRead)
        (add left.cacheWrite right.cacheWrite)
        (add left.reasoning right.reasoning)
        total
        costs
        (left.costObserved + right.costObserved)
        (take 100 (Set.toAscList models))
        (left.groupsTruncated || right.groupsTruncated || Map.size groups > 100 || Set.size models > 100)

data Scope = LocalRun WorkflowId AgentName Text | Conversation Text | Granted WorkflowId AgentName Text (Set (Text, Text))

readRunUsage :: KirokuStore -> WorkflowId -> Int -> IO (Either Failure Report)
readRunUsage store wid offset =
  Index.lookupAdmission store wid >>= \case
    Left Index.RunIndexStoreUnavailable -> pure (Left Unavailable)
    Left _ -> pure (Left Invalid)
    Right Nothing -> pure (Left Missing)
    Right (Just (agent, principal)) -> readScope store (LocalRun wid agent principal) offset

readConversationUsage :: KirokuStore -> Text -> Int -> IO (Either Failure Report)
readConversationUsage store conversation = readScope store (Conversation conversation)

readAuthorizedUsage :: KirokuStore -> Set (Text, Text) -> Text -> AgentName -> WorkflowId -> IO (Either Failure (Maybe Summary))
readAuthorizedUsage store grants caller agent wid
  | caller == "anonymous" || Text.null caller || Set.notMember (caller, agentNameText agent) grants = pure (Right Nothing)
  | otherwise =
      readScope store (Granted wid agent caller grants) 0 >>= \case
        Left Missing -> pure (Right Nothing)
        Left failure -> pure (Left failure)
        Right report -> pure (Right (Just report.summary))

-- | Each selection is an independently authorized, generation-zero run.
-- A grant never expands through a parent id, message id or conversation id.
data OperationsGrant = OperationsGrant !WorkflowId !Index.FirstAdmission

data Breakdown = Breakdown
  { totals :: !Summary,
    retries :: !Integer,
    groups :: ![((Text, Text), Summary)]
  }
  deriving stock (Eq, Show)

-- Bound work across the whole request, including members with no calls.
-- A full final page without a lookahead always reports partial coverage.
readOperationsTx :: [OperationsGrant] -> Tx.Transaction (Either Failure Breakdown)
readOperationsTx grants = runExceptT do
  let ids = [wid | OperationsGrant wid _ <- grants]
  unless (length grants <= 20 && Set.size (Set.fromList ids) == length ids) (throwE Invalid)
  admissions <- ExceptT (Right <$> Index.lookupFirstAdmissionsTx ids)
  members <- forM grants \(OperationsGrant wid owner) -> do
    unless (Map.lookup wid admissions == Just (Right owner)) (throwE Missing)
    let key = unWorkflowId wid
    rows <- fetch (object ["mode" .= ("run" :: Text), "key" .= key, "after" .= ("" :: Text)]) memberSql
    case rows of
      [] -> pure Nothing
      [m]
        | m.assignment == assignmentIdFor key,
          m.workflow == key,
          m.generation == 0,
          m.agent == agentNameText owner.agent,
          m.principal == owner.principal,
          m.runKey == owner.idempotencyKey,
          m.conversation == Nothing,
          m.message == Nothing,
          m.epoch == Nothing ->
            pure (Just m)
      _ -> throwE Invalid
  let selected = mapMaybe id members
  (complete, attempts) <- collect (20 :: Int) selected ""
  let covered = complete && length selected == length members && all (.covered) selected
      rows = map snd attempts
      models = Map.fromListWith (<>) [((provider, row.selectedModel), [row]) | (provider, row) <- attempts]
      operations = Map.fromListWith (+) [((row.workflow, row.operation), 1 :: Integer) | row <- rows, row.phase /= "refused"]
      retries = sum (subtract 1 <$> operations)
  pure (Breakdown (aggregate covered rows) retries (Map.toAscList (aggregate covered <$> models)))
  where
    collect _ [] _ = pure (True, [])
    collect 0 _ _ = pure (False, [])
    collect remaining (m : ms) after = do
      batch <- providerCalls m after
      let keys = map (\(_, row) -> row.attempt) batch
      unless (and (zipWith (<) (after : keys) keys)) (throwE Invalid)
      (complete, more) <- case reverse keys of
        lastKey : _ | length keys == 100 -> collect (remaining - 1) (m : ms) lastKey
        _ -> collect (remaining - 1) ms ""
      pure (complete, batch <> more)

readScope :: KirokuStore -> Scope -> Int -> IO (Either Failure Report)
readScope store scope offset = do
  result <-
    Pool.use
      store.pool
      ( Tx.transaction
          Tx.RepeatableRead
          Tx.Read
          ( runExceptT do
              members <- inventory scope
              let start = max 0 offset
                  ordered = sortOn (\m -> (m.workflow, m.generation, m.assignment)) members
              (summary, page, _) <- foldM readMember (aggregate True [], [], start) ordered
              let report = Report summary (take 100 page) (if length page > 100 then Just (start + 100) else Nothing)
              pure (members, report)
          )
      )
  case result of
    Left _ -> pure (Left Unavailable)
    Right (Left err) -> pure (Left err)
    Right (Right (members, report)) -> do
      verified <- case scope of
        Conversation conversation -> verifySessions store conversation [m | m <- members, m.conversation == Just conversation]
        _ -> pure (Right True)
      pure do
        complete <- verified
        let covered = complete && not (null members) && all (.covered) members
            summary = report.summary
        pure
          report
            { summary =
                summary
                  { inventoryComplete = covered && summary.inventoryComplete,
                    sent = if not covered && summary.sent == Just 0 then Nothing else summary.sent
                  }
            }

-- Consume bounded keyset pages in one repeatable-read transaction. Only the
-- requested detail and aggregate survive a page boundary.
readMember :: (Summary, [Detail], Int) -> Member -> UsageRead (Summary, [Detail], Int)
readMember initial member = loop "" initial
  where
    loop after (summary, detail, skip) = do
      rows <- callsFor member after
      let updated = combine summary (aggregate True rows)
          page = take 101 (detail <> drop skip rows)
          next = (updated, page, max 0 (skip - length rows))
      unless (and (zipWith (<) (after : map (.attempt) rows) (map (.attempt) rows))) (throwE Invalid)
      updated `seq` length page `seq` case reverse rows of
        final : _ | length rows == 100 -> loop final.attempt next
        _ -> pure next

verifySessions :: KirokuStore -> Text -> [Member] -> IO (Either Failure Bool)
verifySessions store conversation members = do
  checks <- forM (Set.toList (Set.fromList [(m.session, m.principal) | m <- members])) \(session, principal) ->
    case session >>= either (const Nothing) Just . parseId of
      Nothing -> pure (Left Invalid)
      Just sid ->
        runStoreIO store (Session.getById shikigamiMemorySpace sid) >>= \case
          Right (Right (Just row)) | row.subjectRef == Just conversation && row.agentId == principal -> pure (Right True)
          Right (Right Nothing) -> pure (Right False)
          Right (Right _) -> pure (Left Invalid)
          _ -> pure (Left Unavailable)
  let turns = sortOn id [(e, m.generation) | m <- members, Just e <- [m.epoch]]
      continuous = case turns of
        (0, 0) : _ -> and (zipWith (\(e, g) next -> next == (e, g + 1) || next == (e + 1, 0)) turns (drop 1 turns))
        _ -> False
  pure ((continuous &&) . and <$> sequence checks)

type UsageRead a = ExceptT Failure Tx.Transaction a

inventory :: Scope -> UsageRead [Member]
inventory scope = do
  case scope of
    Granted wid agent caller _ -> do
      allowed <- original caller agent wid
      unless allowed (throwE Missing)
    _ -> pure ()
  let (key, conversation) = case scope of
        Conversation identifier -> (identifier, True)
        LocalRun wid _ _ -> (unWorkflowId wid, False)
        Granted wid _ _ _ -> (unWorkflowId wid, False)
  roots <- membersFor (if conversation then "conversation" else "run") key
  visit Set.empty roots
  where
    visit _ [] = pure []
    visit seen (m : rest)
      | Set.member m.assignment seen = visit seen rest
      | otherwise = do
          agent <- either (const (throwE Invalid)) pure (mkAgentName m.agent)
          visible <- case scope of
            Granted _ _ caller grants | Set.member (caller, m.agent) grants -> either (const (pure False)) (original caller agent) (checkWorkflowId m.workflow)
            Granted {} -> pure False
            _ -> pure True
          if not visible
            then visit seen rest
            else do
              let expected = maybe (assignmentIdFor m.workflow) (conversationAssignmentIdFor m.workflow) m.message
              unless (expected == m.assignment && not (Text.null m.principal)) (throwE Invalid)
              case scope of
                LocalRun wid owner principal | unWorkflowId wid == m.workflow -> unless (owner == agent && m.principal == principal) (throwE Invalid)
                Granted wid owner _ _ | unWorkflowId wid == m.workflow -> unless (owner == agent) (throwE Invalid)
                _ -> pure ()
              children <- membersFor "children" m.workflow
              (m :) <$> visit (Set.insert m.assignment seen) (children <> rest)

original :: Text -> AgentName -> WorkflowId -> UsageRead Bool
original caller agent wid = ExceptT do
  receipt <- Ledger.lookupRunRequestTx agent wid
  pure case receipt of
    Left _ -> Left Invalid
    Right row -> Right (maybe False (\r -> Ledger.callerAttributionText r.requestedBy == caller) row)

membersFor :: Text -> Text -> UsageRead [Member]
membersFor mode key = collect ""
  where
    collect after = do
      rows <- fetch (object ["mode" .= mode, "key" .= key, "after" .= (after :: Text)]) memberSql
      case reverse rows of
        lastMember : _ | length rows == 100 -> (rows <>) <$> collect (assignmentKeyText lastMember.assignment)
        _ -> pure rows

memberSql :: Text
memberSql =
  """
  SELECT jsonb_build_object('assignment',assignment_id,'workflow',workflow_id,'agent',agent,'principal',principal,
      'runKey',run_key,'parent',parent_id,'conversation',conversation_id,'epoch',epoch,'generation',generation,
      'message',message_id,'session',session_id,'covered',covered)
  FROM shikigami.usage_members
  WHERE assignment_id COLLATE "C" > $1->>'after' AND (($1->>'mode'='run' AND workflow_id=$1->>'key' AND conversation_id IS NULL)
     OR ($1->>'mode'='conversation' AND conversation_id=$1->>'key')
     OR ($1->>'mode'='children' AND parent_id=$1->>'key'))
  ORDER BY assignment_id COLLATE "C" LIMIT 100
  """

fetch :: (FromJSON a) => Value -> Text -> UsageRead [a]
fetch parameters sql = ExceptT do
  rows <- Tx.statement parameters (preparable sql (E.param (E.nonNullable E.jsonb)) (D.rowList (D.column (D.nonNullable D.jsonb))))
  case traverse A.fromJSON rows of
    A.Error _ -> Tx.condemn >> pure (Left Invalid)
    A.Success values -> pure (Right values)

callsFor :: Member -> Text -> UsageRead [Detail]
callsFor member after = map snd <$> providerCalls member after

providerCalls :: Member -> Text -> UsageRead [(Text, Detail)]
providerCalls member after = do
  let parameters = case toJSON member of
        A.Object fields -> A.Object (Keys.insert "after" (A.String after) fields)
        value -> value
  values <- fetch parameters usageSql
  rows <- forM values \value -> case value of
    A.Object fields -> do
      case Keys.lookup "binding" fields of
        Just A.Null -> pure ()
        Just raw | A.Success (_ :: InvocationBinding) <- A.fromJSON raw -> pure ()
        _ -> throwE Invalid
      case Keys.lookup "selection" fields of
        Just A.Null -> pure ()
        Just raw | A.Success (_ :: Calls.Assignment) <- A.fromJSON raw -> pure ()
        _ -> throwE Invalid
      case Keys.lookup "receipt" fields of
        Just A.Null -> pure ()
        Just raw | A.Success (_ :: Calls.SelectionCall) <- A.fromJSON raw -> pure ()
        _ -> throwE Invalid
      case A.fromJSON value of
        A.Success row -> case Keys.lookup "provider" fields of
          Just (A.String provider) | not (Text.null provider) -> pure (provider, row)
          _ -> throwE Invalid
        _ -> throwE Invalid
    _ -> throwE Invalid
  unless (all (valid . snd) rows) (throwE Invalid)
  pure rows
  where
    validObservation (o :: Observation) =
      o.revision == 1
        && maybe True (\r -> maybe False (>= r) o.output) o.reasoning
        && maybe True (\n -> fmap sum (sequence [o.input, o.output, o.cacheRead, o.cacheWrite]) == Just n) o.total
        && maybe
          True
          ( \c ->
              (c.basis == "reported" && null c.reasons || c.basis `elem` ["standard-rate", "resolved-rate"])
                && length c.reasons <= 16
                && all (\r -> not (Text.null r) && Text.length r <= 64 && Text.all (\ch -> ch >= 'A' && ch <= 'Z' || ch >= 'a' && ch <= 'z') r) c.reasons
          )
          o.charge
    valid (row :: Detail) =
      row.ordinal > 0
        && row.workflow == member.workflow
        && row.phase `elem` ["sent", "uncertain", "refused"]
        && not (Text.null row.attempt || Text.null row.operation || Text.null row.selectedModel)
        && maybe True validObservation row.observation

-- Decision attempts mapped to a selection have a single source of truth.
-- Root-only and evidence-only calls have distinct identity namespaces.
usageSql :: Text
usageSql =
  """
  WITH owned AS (
    SELECT attempt_id FROM shikigami.execution_selection_calls WHERE assignment_id=$1->>'assignment'
    UNION
    SELECT r.receipt#>>'{request,attemptId}' FROM shikigami.decision_attempts d
    JOIN shikigami.decision_invocations i ON i.invocation_id=d.invocation_id
    JOIN shikigami.decision_resource_calls r ON r.call_id=d.call_id
    WHERE d.run_id IN ($1->>'workflow',$1->>'runKey') AND i.binding->>'workflowId'=$1->>'workflow'
      AND i.binding->'generation'=$1->'generation' AND r.receipt ? 'assignmentId'
  )
  SELECT CASE WHEN valid THEN jsonb_build_object('workflow',$1->>'workflow','session',$1->>'session',
    'assignment',assignment,'operation',operation,'ordinal',ordinal,'receipt',receipt,'selection',selection,'binding',binding,
    'epoch',$1->'epoch','generation',$1->'generation','message',$1->'message','attempt',attempt,'purpose',purpose,'selectedModel',selected,
    'provider',provider,'observedModel',observed,'phase',phase,'observation',facts) ELSE 'null'::jsonb END
  FROM (
    SELECT c.assignment_id AS assignment,c.operation_id AS operation,'selection:'||c.attempt_id AS attempt,
      CASE WHEN r.call_id IS NOT NULL THEN 'decision' WHEN bg.operation_id IS NOT NULL THEN 'ModelSummary' ELSE COALESCE(op.state#>>'{specification,kind}','ModelTurn') END AS purpose,
      s.state#>>'{selection,descriptor,provider}' AS provider,s.state#>>'{selection,descriptor,modelId}' AS selected,c.state#>>'{outcome,reportedModel}' AS observed,
      CASE c.state#>>'{outcome,phase}' WHEN 'CallTerminal' THEN 'sent' WHEN 'CallRefused' THEN 'refused'
        WHEN 'CallTransportUnknown' THEN 'uncertain'
        ELSE CASE WHEN c.state->'outcome'='null'::jsonb THEN 'uncertain' ELSE 'invalid' END END AS phase,
      o.facts,c.ordinal,c.state AS receipt,s.state AS selection,i.binding,
      c.state#>'{receipt,ordinal}'=to_jsonb(c.ordinal) AND c.state#>>'{receipt,assignmentId}'=c.assignment_id AND c.state#>>'{receipt,request,attemptId}'=c.attempt_id
      AND c.state#>>'{receipt,request,operationId}'=c.operation_id AND s.state#>>'{selection,assignmentId}'=c.assignment_id
      AND (bg.operation_id IS NULL OR (bg.operation_id=c.operation_id AND bg.attempt_id=c.attempt_id AND owner.binding->>'assignmentId'=c.assignment_id AND bg.state#>'{attempt,call}'=c.state->'receipt' AND op.operation_id IS NULL AND r.call_id IS NULL))
      AND (o.facts IS NULL OR (o.owner_id=c.assignment_id AND o.facts=c.state#>'{outcome,observation}'))
      AND (r.call_id IS NULL OR (r.receipt=c.state->'receipt' AND r.preparation_id=d.invocation_id
        AND d.run_id IN ($1->>'workflow',$1->>'runKey') AND i.binding->>'workflowId'=$1->>'workflow'
        AND i.binding->'generation'=$1->'generation' AND i.run_id=d.run_id AND i.binding->>'identity'=d.invocation_id AND i.binding->>'runId'=d.run_id AND i.binding->'model'=d.effective_model)) AS valid
    FROM shikigami.execution_selection_calls c
    JOIN shikigami.execution_selections s USING(assignment_id)
    LEFT JOIN shikigami.usage_observations o ON o.namespace='selection' AND o.attempt_id=c.attempt_id
    LEFT JOIN shikigami.execution_transcript_operations op ON op.operation_id=c.operation_id
    LEFT JOIN shikigami.execution_summary_candidates bg ON bg.attempt_id=c.attempt_id OR bg.operation_id=c.operation_id
    LEFT JOIN shikigami.executions owner ON owner.execution_id=bg.execution_id
    LEFT JOIN shikigami.decision_resource_calls r ON r.receipt#>>'{request,attemptId}'=c.attempt_id
    LEFT JOIN shikigami.decision_attempts d ON d.call_id=r.call_id
    LEFT JOIN shikigami.decision_invocations i ON i.invocation_id=d.invocation_id
    JOIN owned ON owned.attempt_id=c.attempt_id
    UNION ALL
    SELECT NULL,d.invocation_id,CASE WHEN r.call_id IS NULL THEN 'decision:'||d.call_id ELSE 'root:'||(r.receipt->>'attempt') END,
      'decision',d.effective_model->>'provider',d.effective_model->>'modelId',o.facts->>'observedModel',
      CASE WHEN d.terminal IS NULL OR d.terminal->>'terminal'='CallUnknown' THEN 'uncertain'
        WHEN d.terminal->>'terminal' IN ('CallSucceeded','CallFailed') THEN 'sent' ELSE 'invalid' END,o.facts,d.ordinal,NULL,NULL,i.binding,
      i.run_id=d.run_id AND i.binding->>'identity'=d.invocation_id AND i.binding->>'runId'=d.run_id AND i.binding->'model'=d.effective_model
      AND (o.owner_id IS NULL OR o.owner_id=d.run_id)
      AND (r.call_id IS NULL OR (r.preparation_id=d.invocation_id AND r.receipt ? 'root'))
    FROM shikigami.decision_attempts d
    JOIN shikigami.decision_invocations i ON i.invocation_id=d.invocation_id
    LEFT JOIN shikigami.usage_observations o ON o.namespace='decision' AND o.attempt_id=d.call_id
    LEFT JOIN shikigami.decision_resource_calls r ON r.call_id=d.call_id
    WHERE d.run_id IN ($1->>'workflow',$1->>'runKey') AND i.binding->>'workflowId'=$1->>'workflow'
      AND i.binding->'generation'=$1->'generation' AND NOT COALESCE(r.receipt ? 'assignmentId',false)
  ) calls WHERE attempt COLLATE "C" > $1->>'after' ORDER BY attempt COLLATE "C" LIMIT 100
  """
