{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

module Recovery (recovery) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Exception (Exception, bracket_, finally, throwIO, try)
import Control.Monad
import Data.Aeson
import Data.ByteString.Char8 qualified as B
import Data.IORef
import Data.List (isInfixOf)
import Gateway
import Load (acceptRun)
import Network.HTTP.Client qualified as H
import Network.HTTP.Types
import Network.Wai.Handler.Warp qualified as Warp
import Network.WebSockets qualified as WS
import OperationsClient qualified as Client
import Owner
import Support
import System.Environment
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process

-- Baselines contain private owner facts. Compare them only in memory.
snapshot :: [String] -> IO [[String]]
snapshot = traverse (\table -> sql ("SELECT row_to_json(t)::text FROM " ++ table ++ " t ORDER BY 1"))

prior :: IO a -> IO a
prior action = do
  bin <- getEnv "PRIOR_BIN"
  path <- getEnv "PATH"
  bracket_ (setEnv "PATH" (bin ++ ":" ++ path)) (setEnv "PATH" path) action

dump :: String -> IO ()
dump file = void (run "pg_dump" ["--format=custom", "--file", file])

restore :: String -> String -> IO ()
restore file name = do
  void (run "createdb" [name])
  void (run "pg_restore" ["--exit-on-error", "--single-transaction", "-d", name, file])
  selectDB name

upgrade :: H.Manager -> B.ByteString -> IO ()
upgrade manager token = do
  void (run "createdb" ["predecessor"])
  selectDB "predecessor"
  let tables = ["shikigami.agent_run_requests", "keiro.keiro_workflow_steps", "shikigami.execution_roots", "shikigami.execution_attempts"]
      forbidden = "SELECT count(*) FROM keiro.keiro_workflows WHERE status IN ('running','suspended') AND (workflow_id LIKE '%:%' OR workflow_id LIKE '%#%')"
      resume review rid = do
        void (run "shikigami" ["local", "approvals", "resolve", review])
        void (agent ["--resume", rid])
  native <- secret
  upstream <- free
  (rid, review, ridPublic) <- prior do
    forM_ ["shikigami-server", "shikigami-worker", "shikigami-scheduler", "shikigami-migrate", "shikigami"] \binary -> do
      version <- takeWhile (/= '\n') <$> run binary ["--version"]
      check "wrong prior revision" ("b9f2e8f" `isInfixOf` version)
      putStrLn version
    void (run "shikigami-migrate" ["up"])
    out <- agent ["--payload", "{\"topic\":\"PRIVATE_PROBE_legacy\"}"]
    [key] <- pure [k | ("Run" : k : "waits" : _) <- map words (lines out)]
    [ask] <- pure [k | ("shikigami" : "local" : "approvals" : "resolve" : k : _) <- map words (lines out)]
    publicId <- host manager upstream upstream native False False [] \public _ -> acceptRun manager public token 100
    pure (key, ask, publicId)
  legacyCharge
  void $ sql "INSERT INTO keiro.keiro_workflows(workflow_id,workflow_name,status,completed_at) SELECT workflow_id,workflow_name,'completed',now() FROM keiro.keiro_workflow_steps WHERE step_name='ingest-job' AND result::text LIKE '%account-predecessor%' ON CONFLICT DO NOTHING"
  void $ sql "INSERT INTO keiro.keiro_workflows(workflow_id,workflow_name,status,completed_at) VALUES ('finished:old#1','fixture','completed',now())"
  ["0"] <- sql forbidden
  ["1"] <- sql "SELECT count(*) FROM shikigami.agent_run_requests"
  baseline <- snapshot tables
  dump "old.dump"
  void (run "cp" ["-R", "home", "prior-home"])
  putStrLn "prior quiescent, backup complete"
  restore "old.dump" "upgraded"
  forM_ ["status", "up", "verify", "verify-schema"] \verb -> void (run "shikigami-migrate" [verb])
  before <- run "shikigami-migrate" ["status"]
  void (run "shikigami-migrate" ["up"])
  after <- run "shikigami-migrate" ["status"]
  check "migration repeat" (before == after)
  ["4"] <- sql "SELECT count(*) FROM information_schema.columns WHERE table_schema='keiro' AND (table_name,column_name) IN (('keiro_outbox','enqueue_seq'),('keiro_workflows','stream_share'),('keiro_workflows','incarnation'),('keiro_workflows','awaiting_awakeable_id'))"
  ["completed"] <- sql "SELECT status FROM keiro.keiro_workflows WHERE workflow_id='finished:old#1'"
  ["0"] <- sql "SELECT count(*) FROM shikigami.approval_bindings"
  snapshot tables >>= check "upgrade data changed" . (== baseline)
  host manager upstream upstream native False False [] \public _ -> do
    response <- Client.fetch manager public methodGet ("/agents/heartbeat/runs/" ++ ridPublic) [(hAuthorization, "Bearer " <> token)]
    check "public receipt" (H.responseStatus response == status200)
  resume review rid
  verifyParent rid "succeeded"
  putStrLn "legacy resolver and replay passed"
  restore "old.dump" "rollback"
  snapshot tables >>= check "rollback data changed" . (== baseline)
  home <- getEnv "HOME"
  let vars = ["HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR"]
      change path = forM_ vars (\key -> setEnv key path)
  prior $ bracket_ (change (home ++ "/../prior-home")) (change home) do
    void (run "shikigami-migrate" ["verify-schema"])
    resume review rid
  selectDB "upgraded"
  putStrLn "prior binary, data and approval inbox rollback passed"

recovery :: IO () -> IO ()
recovery scenario = do
  manager <- H.newManager H.defaultManagerSettings
  token <- secret
  setEnv "SHIKIGAMI_API_TOKEN" (B.unpack token)
  upgrade manager token
  scenario
  let tables = ["shikigami.operator_receipts", "shikigami.operator_audit", "shikigami.approval_decisions", "shikigami.execution_roots", "keiro.keiro_workflow_cancellation_receipts", "shikigami.agent_run_requests", "shikigami.execution_attempts"]
  baseline <- snapshot tables
  ["4"] <- sql "SELECT count(*) FROM shikigami.operator_receipts WHERE outcome='final'"
  ["2"] <- sql "SELECT count(DISTINCT event_id) FROM shikigami.approval_decisions"
  ["2"] <- sql "SELECT count(DISTINCT marker_id) FROM keiro.keiro_workflow_cancellation_receipts"
  old <- B.readFile "sessions"
  dump "populated.dump"
  restore "populated.dump" "recovered"
  void (run "shikigami-migrate" ["verify-schema"])
  snapshot tables >>= check "restore owner mismatch" . (== baseline)
  endpoint@(port, _) <- Warp.openFreePort
  upstream <- free
  native <- secret
  nonce <- secret
  configure port upstream native True True []
  keys <- install 4 []
  active <- newIORef keys
  done <- newIORef True
  serve manager endpoint upstream active nonce "" done $ withHost manager port upstream native False do
    let call = request manager port keys
    history <- nodes <$> call "controller" "commands?first=20" Nothing 200
    check "restored controller history" (length history == 2)
    decisions <- nodes <$> call "approver" "commands?first=20" Nothing 200
    check "restored approver history" (length decisions == 2)
    forM_ (B.lines old) \pair -> do
      let bearer = B.drop 1 (B.dropWhile (/= '=') pair)
      reply <- Client.fetch manager port methodPost (base ++ "commands") [(hAuthorization, "Bearer " <> bearer)]
      check "old session" (H.responseStatus reply == status401)
    let probe path = H.responseStatus <$> Client.fetch manager upstream methodGet path [(hAuthorization, "Bearer " <> native)]
    void $ sql "CREATE TABLE keiro.qualification_drift (id bigint)"
    flip finally (void (sql "DROP TABLE keiro.qualification_drift")) do
      await "schema readiness refused" ((== status503) <$> probe "/keiro/ready")
      probe "/keiro/health" >>= check "liveness during drift" . (== status200)
  snapshot tables >>= check "receipt changed at restart" . (== baseline)
  putStrLn "restored receipts, audit, root, two decision events and two cancellation markers match"
  interruptIntent manager
  timerTrial

-- Block only the owner marker table in the disposable cluster. Kill the
-- fixture handle after a durable claim and before the owner can commit.
data Restart = Restart Value String

instance Show Restart where show _ = "fixture restarted"

instance Exception Restart

interruptIntent :: H.Manager -> IO ()
interruptIntent manager = do
  unsetEnv "SHIKIGAMI_INSPECTION"
  rid <- park "interrupted"
  endpoint@(port, _) <- Warp.openFreePort
  upstream <- free
  native <- secret
  nonce <- secret
  key <- secret
  configure port upstream native True True []
  keys <- install 5 [rid]
  active <- newIORef keys
  done <- newIORef True
  let call = requestKey key manager port keys "controller"
      headers = [(hAuthorization, "Bearer " <> (who keys "controller").session), (hOrigin, B.pack (address port))]
      posted body = call "commands" (Just body) 200
  serve manager endpoint upstream active nonce "" done do
    result <- try $ host manager port upstream native True True [] \_ ph -> do
      [_, pending] <- nodes <$> call "approvals" Nothing 200
      preview <- call "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= (field pending "run" :: String)])) 200
      let body = object ["preview" .= (field preview "preview" :: String), "confirm" .= True, "reason" .= String "private-reason"]
      WS.runClientWith "127.0.0.1" port (base ++ "ws") WS.defaultConnectionOptions headers \peer -> do
        WS.sendTextData peer (encode (Client.watchSelection "retained" "approvals" (object [])))
        void (WS.receiveData peer :: IO B.ByteString)
        let gate = run "psql" ["-XAt", "-v", "ON_ERROR_STOP=1", "-c", "BEGIN; LOCK TABLE keiro.keiro_workflow_cancellation_receipts IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(5); ROLLBACK"]
        withAsync gate \_ -> do
          await "owner gate" $ (== ["1"]) <$> sql "SELECT count(*) FROM pg_locks WHERE relation='keiro.keiro_workflow_cancellation_receipts'::regclass AND mode='AccessExclusiveLock' AND granted"
          withAsync (posted body) \_ -> do
            await "cancellation claim" $ (== ["1"]) <$> sql "SELECT count(*) FROM shikigami.operator_receipts WHERE outcome='in_progress' AND claim_ref IS NOT NULL"
            Just pid <- getPid ph
            signalProcess sigKILL pid
            void (waitForProcess ph)
            throwIO (Restart body (field preview "operation"))
    Left (Restart body op) <- pure result
    putStrLn "interrupted after durable claim with live socket"
    withHost manager port upstream native True do
      pending <- call ("commands/" ++ op) Nothing 200
      check "claim lost" (field pending "outcome" == String "in_progress")
      threadDelay 31000000
      restored <- posted body
      check "recovery changed operation" (ident restored == op && field restored "outcome" == String "final")
      posted body >>= check "response replay changed receipt" . (== restored)
      ["5"] <- sql "SELECT count(*) FROM shikigami.operator_receipts WHERE outcome='final'"
      ["4"] <- sql "SELECT count(DISTINCT marker_id) FROM keiro.keiro_workflow_cancellation_receipts"
      putStrLn "reclaimed once, duplicate confirmation preserved receipt"

-- Keep the timer trial isolated from scheduler heartbeats and unrelated
-- due timers. Lose the acknowledgement before taking a logical backup.
timerTrial :: IO ()
timerTrial = do
  void (run "createdb" ["timed"])
  selectDB "timed"
  unsetEnv "SHIKIGAMI_INSPECTION"
  void (run "shikigami-migrate" ["up"])
  out <- agent ["--set", "trust.local_operator.approval_deadline_seconds=2", "--set", "approval.deadline_seconds=2", "--payload", "{\"topic\":\"PRIVATE_PROBE_timeout\"}"]
  check "timer not parked" ("waits for approval" `isInfixOf` out)
  threadDelay 2500000
  replay <- claimTimeout
  ["1"] <- sql "SELECT count(*) FROM shikigami.approval_decisions WHERE answer='timeout'"
  baseline <- snapshot ["shikigami.approval_decisions"]
  dump "timed.dump"
  restore "timed.dump" "timer_recovery"
  replay
  snapshot ["shikigami.approval_decisions"] >>= check "duplicated timer outcome" . (== baseline)
  putStrLn "timer retry returned the original event after restore"
