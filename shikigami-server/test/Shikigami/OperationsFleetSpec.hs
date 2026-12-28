-- | The database seed uses the action owner. All observations go over HTTP.
module Shikigami.OperationsFleetSpec (discoverRun) where

import Control.Monad (forM_, when)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time
import Keiro.Workflow (unWorkflowId, unWorkflowName)
import Keiro.Workflow.Instance (WorkflowStatus (..), upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import OperationsClient qualified as Client
import Relay.Pagination
import Relay.Pagination.Conformance
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..))
import Shikigami.Agent.Workflow (StepResult (..))
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.RequestKey (parseRequestKey)
import Shikigami.Record
import Shikigami.Trigger.Enqueue (addressedRunJob, ensureRunQueue)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Test.Tasty.HUnit

data Summary = Summary !Text !Text !(Maybe Text) deriving stock (Eq, Show)

instance FromJSON Summary where
  parseJSON = withObject "summary" \item -> Summary <$> item .: "id" <*> item .: "retention" <*> item .:? "activity"

discoverRun :: KirokuStore -> Http.Manager -> Int -> Header -> Header -> Text -> IO (Text, IO (IO ()))
discoverRun store manager port auth other raw = do
  let path = "/v1/shikigami/ops/runs"
      fetch credential suffix = Client.fetch manager port methodGet (path <> suffix) [credential]
      readPage page = do
        let forward = page.direction == Forward
            query = (if forward then "?first=" else "?last=") <> show page.pageSize <> maybe "" (\c -> (if forward then "&after=" else "&before=") <> T.unpack (cursorToText c)) page.cursor
        response <- fetch auth query
        Http.responseStatus response @?= status200
        lookup "X-Coverage" (Http.responseHeaders response) @?= Just "admissions-and-own-receipts"
        assertBool "observed at" (any ((== "X-Observed-At") . fst) (Http.responseHeaders response))
        let body = Lazy.toStrict (Http.responseBody response)
        forM_ [T.encodeUtf8 raw, "PRIVATE_GRAPH", "private-admission", "private-principal"] \secret ->
          assertBool "no internal identity" (not (BS.isInfixOf secret body))
        either fail pure (eitherDecodeStrict' @(Connection Summary) body)
      batch credential refs content = do
        request <- Http.parseRequest ("http://127.0.0.1:" <> show port <> path <> "/batch")
        Http.httpLbs request {Http.method = methodPost, Http.requestHeaders = [credential, (hContentType, content)], Http.requestBody = Http.RequestBodyLBS (encode (object ["ids" .= (refs :: [Text])]))} manager
  initial <- readPage (PageRequest 20 Forward Nothing)
  [Summary ref "retained" (Just "waiting")] <- pure (map (.node) initial.edges)
  found <- fetch auth ("/" <> T.unpack ref)
  Http.responseStatus found @?= status200
  Just detail@(Object fields) <- pure (decode (Http.responseBody found))
  Keys.lookup "commands" fields @?= Just (toJSON ([] :: [Text]))
  Keys.lookup "graphAvailable" fields @?= Just (Bool True)
  let unknown = "run_00000000-0000-0000-0000-000000000000"
  forM_ [auth, other] \credential -> do
    result <- batch credential [ref, ref, unknown] "application/json"
    Http.responseStatus result @?= status200
    Just (Object parts) <- pure (decode (Http.responseBody result))
    Keys.lookup "runs" parts @?= Just (toJSON [detail | credential == auth])
    Just (Success (missing :: [Text])) <- pure (fromJSON <$> Keys.lookup "missing" parts)
    missing @?= ([unknown] <> [ref | credential == other])
  forM_ [[], replicate 101 ref, ["batch"]] \bad -> batch auth bad "application/json" >>= \response -> Http.responseStatus response @?= status400
  invalid <- batch auth [ref] "text/plain"
  Http.responseStatus invalid @?= status415
  Http.responseBody invalid @?= ""
  let tied = UTCTime (fromGregorian 2024 1 1) 0
      seed agent i = do
        Right name <- pure (mkAgentName agent)
        Right kind <- pure (mkRecordKind "run.admitted")
        Right entry <- pure (mkRecordEntry kind (object ["trigger" .= String "schedule"]))
        Right () <- (postgresRecord store.pool).append (RecordEvent tied (Just (knownWorkflowId ("private-admission-" <> T.pack (show i)))) "private-principal" unspecifiedTier (Just name) entry)
        pure ()
  forM_ [1 .. 7 :: Int] (seed "portable-note")
  seed "hidden-agent" (8 :: Int)
  seed "portable-note" (8 :: Int)
  allRows <- readPage (PageRequest 20 Forward Nothing)
  length allRows.edges @?= 8
  let key (Summary identifier _ _) = identifier
  report <- checkConformance (defaultConformanceConfig 3) key readPage (map (.node) allRows.edges)
  assertBool (T.unpack (renderConformanceReport report)) (conformancePassed report)
  Just cursor <- pure allRows.pageInfo.startCursor
  stolen <- fetch other ("?first=1&after=" <> T.unpack (cursorToText cursor))
  Http.responseStatus stolen @?= status400
  Just (Object problem) <- pure (decode (Http.responseBody stolen))
  Keys.lookup "code" problem @?= Just (String "invalid_cursor")
  wrong <- fetch auth ("?activity=waiting&first=1&after=" <> T.unpack (cursorToText cursor))
  Http.responseStatus wrong @?= status400
  let overview credential suffix = Client.fetch manager port methodGet ("/v1/shikigami/ops/overview" <> suffix) [credential]
      check suffix total waiting = checkActivity suffix total waiting waiting
      checkActivity suffix total active waiting coverage = do
        response <- overview auth suffix
        Http.responseStatus response @?= status200
        Just (Object summary) <- pure (decode (Http.responseBody response))
        Keys.lookup "total" summary @?= Just (Number total)
        Keys.lookup "active" summary @?= Just (Number active)
        Keys.lookup "waiting" summary @?= Just (Number waiting)
        Keys.lookup "coverage" summary @?= Just (String coverage)
      complete = "admissions-and-own-receipts"
  overview other "" >>= \response -> Http.responseStatus response @?= status404
  check "" 8 1 complete
  check "?until=2024-01-01T00:00:00Z" 0 0 complete
  check "?from=2024-01-01T00:00:00Z&until=2024-01-01T00:00:01Z" 7 0 complete
  check "?agent=hidden-agent" 0 0 complete
  check "?objective=unknown" 0 0 complete
  check "?agent=portable-note&activity=waiting&lifecycle=running" 1 1 complete
  forM_ ["?activity=missing", "?trigger=private", "?lifecycle=none", "?from=x", "?until=2024-01-01T00:00:00Z&from=2024-01-01T00:00:00Z"] \query -> do
    response <- fetch auth query
    Http.responseStatus response @?= status422
    lookup hContentType (Http.responseHeaders response) @?= Just "application/problem+json"
    Just (Object issue) <- pure (decode (Http.responseBody response))
    Keys.lookup "code" issue @?= Just (String "invalid_filter")
  let afterCompletion = do
        finish <- admitBetweenPages store manager port auth
        forM_ [20, 40 .. 120 :: Int] \count -> check "?lifecycle=succeeded" (fromIntegral count) 0 "partial"
        check "?lifecycle=succeeded" 122 0 complete
        start <- getCurrentTime
        forM_ [1 .. 6 :: Int] \_ -> checkActivity "?activity=executing" 0 0 0 "partial"
        checkActivity "?activity=executing" 1 1 0 complete
        elapsed <- flip diffUTCTime start <$> getCurrentTime
        putStrLn ("Seven overview scans with 121 newer completed workflows took " <> show elapsed)
        pure finish
  pure (ref, afterCompletion)

-- Seed a real retained HTTP request. Install the corresponding workflow
-- through its owner while a client still holds the original page cursors.
admitBetweenPages :: KirokuStore -> Http.Manager -> Int -> Header -> IO (IO ())
admitBetweenPages store manager port auth = do
  Right agent <- pure (mkAgentName "portable-note")
  Right _ <- ensureRunQueue store.pool
  let identity = compatibilityIdentity agent
      enqueue name = do
        Right key <- pure (parseRequestKey name)
        now <- getCurrentTime
        let job = addressedRunJob now identity agent AgentWorkflowRoute (object []) (Ledger.httpRunKey agent key)
        Right (Ledger.Accepted receipt) <- Ledger.acceptRunRequest store.pool job key (Ledger.callerAttribution "alice")
        pure (receipt, job)
      fetch suffix = Client.fetch manager port methodGet ("/v1/shikigami/ops/runs" <> suffix) [auth]
      page = do
        response <- fetch "?first=20"
        Http.responseStatus response @?= status200
        either fail pure (eitherDecode @(Connection Summary) (Http.responseBody response))
  (receipt, job) <- enqueue "pending-first"
  _ <- enqueue "pending-second"
  before <- page
  newer : pending : older : _ <- pure before.edges
  Summary ref "pending" Nothing <- pure pending.node
  found <- fetch ("/" <> T.unpack ref)
  Just (Object fields) <- pure (decode (Http.responseBody found))
  Keys.lookup "commands" fields @?= Just (toJSON ([] :: [Value]))
  Keys.lookup "graphAvailable" fields @?= Just (Bool False)
  fetch ("/" <> T.unpack ref <> "/graph") >>= \response -> Http.responseStatus response @?= status404
  let install status (row :: Ledger.RunRequestRow, input :: RunJob) = do
        let workflow = unWorkflowName agentRunWorkflowName
            wid = unWorkflowId row.runId
        stamp <- getCurrentTime
        Right () <-
          runStoreIO
            store
            ( runTransaction do
                upsertInstanceTx wid workflow 0 status Nothing
                let step name value = recordStepTx WorkflowStepRow {workflowId = wid, workflowName = workflow, generation = 0, stepName = name, result = value, recordedAt = stamp}
                step "ingest-job" (toJSON input)
                when (status == WfCompleted) (step "complete" (toJSON (StepProduced ())))
            )
        Right kind <- pure (mkRecordKind "run.admitted")
        Right principal <- pure (identityText identity)
        Right entry <- pure (mkRecordEntry kind (object ["trigger" .= String "event", "idempotencyKey" .= runKeyText input.idempotencyKey]))
        admitted <- getCurrentTime
        Right () <- (postgresRecord store.pool).append (RecordEvent admitted (Just row.runId) principal unspecifiedTier (Just agent) entry)
        pure ()
  install WfRunning (receipt, job)
  forM_ [("?first=1&after=", newer.cursor), ("?last=1&before=", older.cursor)] \(query, key) -> do
    result <- fetch (query <> T.unpack (cursorToText key))
    Http.responseStatus result @?= status400
    Just (Object issue) <- pure (decode (Http.responseBody result))
    Keys.lookup "code" issue @?= Just (String "invalid_cursor")
  fetch ("/" <> T.unpack ref) >>= \response -> Http.responseStatus response @?= status404
  fresh <- page
  length fresh.edges @?= length before.edges
  [current] <- pure [key | Summary key "retained" (Just "executing") <- map (.node) fresh.edges]
  assertBool "admission replaces the pending handle" (current /= ref)
  length [() | Summary _ "pending" _ <- map (.node) fresh.edges] @?= 1
  -- Both the expired pending binding and the live admission are still
  -- cached. UUID ordering must never decide which one a refresh reuses.
  forM_ [1 .. 8 :: Int] \_ -> page >>= \again -> again @?= fresh
  Ledger.lookupRunRequest store.pool agent receipt.runId >>= (@?= Right (Just receipt))
  forM_ [1 .. 121 :: Int] \i -> enqueue ("completed-" <> T.pack (show i)) >>= install WfCompleted
  -- Finish the old active run between the first and final shared samples.
  pure do
    stamp <- getCurrentTime
    let workflow = unWorkflowName agentRunWorkflowName
        wid = unWorkflowId receipt.runId
    Right () <-
      runStoreIO
        store
        ( runTransaction do
            recordStepTx (WorkflowStepRow wid workflow 0 "complete" (toJSON (StepProduced ())) stamp)
            upsertInstanceTx wid workflow 0 WfCompleted Nothing
        )
    pure ()
