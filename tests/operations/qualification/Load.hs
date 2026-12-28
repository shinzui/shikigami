{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

module Load (loadTrials, acceptRun) where

import Control.Concurrent
import Control.Concurrent.Async
import Control.Monad
import Data.Aeson
import Data.ByteString.Char8 qualified as B
import Data.ByteString.Lazy qualified as L
import Data.IORef
import Data.List (sort)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import GHC.Clock
import Gateway hiding (role)
import Network.HTTP.Client qualified as H
import Network.HTTP.Types
import Network.Wai.Handler.Warp qualified as Warp
import Network.WebSockets qualified as WS
import OperationsClient qualified as Client
import Owner (seedLoad, withOwners)
import Support
import System.Environment
import System.Process
import System.Timeout

timed :: IO a -> IO (Double, a)
timed action = do
  start <- getMonotonicTimeNSec
  result <- action
  end <- getMonotonicTimeNSec
  pure (fromIntegral (end - start) / 1e6, result)

percentile :: Int -> [Double] -> Double
percentile p xs = sort xs !! ((p * length xs - 1) `div` 100)

distribution :: [Double] -> Value
distribution [] = Null
distribution xs = object ["n" .= length xs, "p50ms" .= percentile 50 xs, "p95ms" .= percentile 95 xs, "p99ms" .= percentile 99 xs]

emit :: Value -> IO ()
emit = B.putStrLn . L.toStrict . encode

acceptRun :: H.Manager -> Int -> B.ByteString -> Int -> IO String
acceptRun manager public token ix = do
  target <- H.parseRequest (address public ++ "/agents/heartbeat/runs")
  let body = object ["idempotencyKey" .= ("benchmark-" ++ show ix), "payload" .= object ["task" .= String "hello"]]
  reply <- H.httpLbs target {H.method = methodPost, H.requestHeaders = [(hAuthorization, "Bearer " <> token), (hContentType, "application/json")], H.requestBody = H.RequestBodyLBS (encode body)} manager
  check ("admission " ++ show (H.responseStatus reply)) (H.responseStatus reply == status202)
  Just result <- pure (decode (H.responseBody reply))
  pure (field result "runId")

job :: H.Manager -> Int -> B.ByteString -> Int -> IO Double
job manager public token ix = fmap fst $ timed do
  rid <- acceptRun manager public token ix
  await "workflow" do
    reply <- Client.fetch manager public methodGet ("/agents/heartbeat/runs/" ++ rid) [(hAuthorization, "Bearer " <> token)]
    check "public run status" (H.responseStatus reply == status200)
    Just result <- pure (decode (H.responseBody reply))
    let state = field result "status" :: String
    check "workflow failed" (state `notElem` ["failed", "cancelled"])
    pure (state == "succeeded")

-- Test a real session through the gateway. Retain one slow receiver under
-- overload. Always wait for both initial observations before timing jobs.
observe :: H.Manager -> Int -> Keys -> Bool -> IORef Int -> IO a -> IO a
observe _ port keys slow bytes action = watch "controller" "overview" False $ watch "approver" "approvals" slow action
  where
    watch name other stalled next = do
      let headers = [(hAuthorization, "Bearer " <> (who keys name).session), (hOrigin, B.pack (address port))]
      WS.runClientWith "127.0.0.1" port (base ++ "ws") WS.defaultConnectionOptions headers \peer -> do
        let receive = do
              frame <- WS.receiveData peer
              atomicModifyIORef' bytes (\n -> (n + B.length frame, ()))
              Just value <- pure (decodeStrict frame)
              pure value
            subscribe :: Text -> IO ()
            subscribe view = do
              WS.sendTextData peer (encode (Client.watchSelection view view (object [])))
              let waitFor = do
                    frame <- receive
                    case field frame "type" :: Text of
                      "ack" -> waitFor
                      "replacement" | field frame "view" == view -> do
                        Just _ <- pure (Client.replacement view frame)
                        pure ()
                      "replacement" -> waitFor
                      _ -> fail "invalid load subscription"
              Just () <- timeout 8000000 waitFor
              pure ()
        mapM_ subscribe ["fleet", other]
        result <- if stalled then next else withAsync (forever receive) \reader -> link reader >> next
        WS.sendClose peer ("done" :: B.ByteString)
        pure result

blocked :: H.Manager -> Int -> Keys -> IO Int
blocked manager port keys = do
  let lock = void $ run "psql" ["-XAt", "-v", "ON_ERROR_STOP=1", "-c", "BEGIN; LOCK TABLE shikigami.operator_audit IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(3); ROLLBACK"]
      blast = do
        await "audit lock" $ (== ["1"]) <$> sql "SELECT count(*) FROM pg_locks WHERE relation='shikigami.operator_audit'::regclass AND mode='AccessExclusiveLock' AND granted"
        let hs = [(hAuthorization, "Bearer " <> (who keys "auditor").session)]
        codes <- replicateConcurrently 16 (statusCode . H.responseStatus <$> Client.fetch manager port methodGet (base ++ "audit?first=1") hs)
        check ("overload " ++ show codes) (429 `elem` codes && all (`elem` [429, 503, 504]) codes)
        pure (length codes)
  snd <$> concurrently lock blast

metrics :: IO Value
metrics = do
  logLines <- B.lines <$> B.readFile "shikigami-server.log"
  let reports = mapMaybe decodeStrict (filter ("operations.metrics" `B.isInfixOf`) logLines)
  check "no operations metrics" (not (null reports))
  let lastReport = last reports
      values = field lastReport "counters" :: Value
      metric key = field values key :: Int
  check "no final sample" (field lastReport "final" == Bool True)
  emit values
  check "unreleased slots" (all ((== 0) . metric) ["Reads", "Commands", "Connections", "Views", "Queued", "QueuedBytes"])
  check "queue exceeded" (metric "PeakQueue" <= 8 && metric "PeakBytes" <= 1048576)
  pure values

dbReads :: IO Integer
dbReads = do
  [hits] <- sql "SELECT blks_hit+blks_read FROM pg_stat_database WHERE datname=current_database()"
  pure (read hits)

loadTrials :: (IO () -> IO ()) -> IO ()
loadTrials worker = do
  void (run "createdb" ["seed"])
  selectDB "seed"
  void (run "shikigami-migrate" ["up"])
  withOwners \_ -> pure ()
  rid <- park "benchmark"
  seedLoad
  nativeKey <- secret
  configure 8091 8092 nativeKey True True []
  keys <- install 1 [rid]
  token <- secret
  setEnv "SHIKIGAMI_API_TOKEN" (B.unpack token)
  manager <- H.newManager H.defaultManagerSettings
  let trial :: Int -> String -> IO (Double, Double, [Double])
      trial roundNo arm = do
        let db = arm ++ show roundNo
            active = arm `elem` ["capacity", "overload"]
            overload = arm == "overload"
            enabled = arm /= "disabled"
            limits = ["maxConnections" .= Number 2, "maxViews" .= Number 2, "maxConcurrentReads" .= Number 4, "refreshMillis" .= Number 500, "maxQueuedFrames" .= Number 4, "readDeadlineSeconds" .= Number 1, "statementTimeoutMillis" .= Number 800]
        putStrLn db
        selectDB "postgres"
        void (run "createdb" ["-T", "seed", db])
        selectDB db
        unsetEnv "SHIKIGAMI_INSPECTION"
        endpoint@(port, _) <- Warp.openFreePort
        upstream <- free
        native <- secret
        nonce <- secret
        logins <- newIORef keys
        done <- newIORef True
        bytes <- newIORef 0
        ref <- newEmptyMVar
        worker $ serve manager endpoint upstream logins nonce "" done $ host manager port upstream native True enabled limits \public ph -> do
          let group ix = mapConcurrently (job manager public token) [ix .. ix + 3]
              call = request manager port keys
          void (group 0)
          let withLive = if active then observe manager port keys overload bytes else id
          withLive do
            preview <-
              if not active
                then pure (pure ([], []))
                else do
                  [pending] <- nodes <$> call "approver" "approvals" Nothing 200
                  let body = object ["kind" .= String "approve-review", "target" .= ident pending]
                  pure do
                    reviews <- replicateM 12 do
                      threadDelay 350000
                      timed (call "approver" "commands/preview" (Just body) 200)
                    let ticket = snd (last reviews)
                        submit = object ["preview" .= (field ticket "preview" :: String), "confirm" .= True, "reason" .= String "private-reason"]
                    (latency, receipt) <- timed (call "approver" "commands" (Just submit) 200)
                    history <- nodes <$> call "approver" "commands?first=5" Nothing 200
                    check "decision lost under load" (map ident history == [ident receipt] && field receipt "outcome" == String "final")
                    pure (map fst reviews, [latency])
            Just pid <- getPid ph
            let sample = do
                  rss <- read <$> run "ps" ["-o", "rss=", "-p", show pid] :: IO Int
                  [count] <- sql "SELECT count(*) FROM pg_stat_activity WHERE datname=current_database()"
                  pure (rss, read count :: Int)
                jobs = timed (concat <$> mapM group [4, 8 .. 24])
                io = if overload then blocked manager port keys else pure 0
            before <- dbReads
            ((elapsed, samples), (((previews, confirmations), refusals), resident)) <- concurrently jobs (concurrently (concurrently (if overload then threadDelay 3500000 >> preview else preview) io) (replicateM 10 (threadDelay 500000 >> sample)))
            after <- dbReads
            when (roundNo == 3 && arm == "capacity") do
              -- Hold the same live scopes across two complete selection TTLs.
              replicateM_ 2 do
                page <- call "controller" "runs?first=1" Nothing 200
                let cursor = field (field page "pageInfo") "endCursor"
                threadDelay 121000000
                stale <- call "controller" ("runs?first=1&after=" ++ cursor) Nothing 400
                check "selection retained after expiry" (field stale "code" == String "invalid_cursor")
                void (call "controller" "runs?first=1" Nothing 200)
                putStrLn "expired selection recovered"
            putMVar ref (elapsed, samples, previews, confirmations, refusals, maximum (map fst resident), maximum (map snd resident), after - before)
        (elapsed, samples, previews, confirmations, refusals, rss, connections, blocks) <- takeMVar ref
        when active do
          ["1"] <- sql "SELECT count(*) FROM shikigami.operator_receipts WHERE outcome='final'"
          ["1"] <- sql "SELECT count(*) FROM shikigami.approval_decisions"
          pure ()
        counters <- if enabled then metrics else pure Null
        when active $ check "refresh periods" ((field counters "Refreshes" :: Int) >= 20)
        transferred <- readIORef bytes
        let rate = 24000 / elapsed
        emit (object ["arm" .= arm, "round" .= roundNo, "workflow" .= distribution samples, "preview" .= distribution previews, "workflowsPerSecond" .= rate, "maxServerKiB" .= rss, "maxDbConnections" .= connections, "confirmMs" .= confirmations, "blocks" .= blocks, "refusals" .= refusals, "receivedBytes" .= transferred])
        pure (rate, percentile 95 samples, confirmations)
  verdicts <- forM [1 .. 3 :: Int] \i -> do
    (rate, latency, _) <- trial i "disabled"
    void (trial i "idle")
    (tested, p95, capacity) <- trial i "capacity"
    (_, _, overload) <- trial i "overload"
    emit (object ["round" .= i, "throughputRatio" .= (tested / rate), "latencyRatio" .= (p95 / latency)])
    pure (tested >= 0.90 * rate && p95 <= 1.2 * latency, capacity ++ overload)
  emit (object ["confirmations" .= distribution (concatMap snd verdicts)])
  check "paired workflow budget" (all fst verdicts)
