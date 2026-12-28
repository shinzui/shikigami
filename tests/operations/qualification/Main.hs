{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Main where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (concurrently_)
import Control.Exception
import Control.Monad
import Data.Aeson
import Data.ByteString.Char8 qualified as B
import Data.ByteString.Lazy qualified as L
import Data.IORef
import Data.Text qualified as T
import Gateway hiding (role)
import Network.HTTP.Client qualified as H
import Network.HTTP.Types
import Network.Wai.Handler.Warp qualified as Warp
import Network.WebSockets qualified as WS
import OperationsClient qualified as Client
import Owner (lateChild, verifyParent, withOwners)
import System.Environment
import System.IO
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process
import System.Timeout

import Data.List (isInfixOf)
import Load (loadTrials)
import Recovery (recovery)
import Support
import System.Directory

exercise :: H.Manager -> Int -> Keys -> IO ()
exercise manager port keys = do
  capabilities <- Client.discover manager port (who keys "viewer").session
  check "deployment" (capabilities.deployment == "qualification")
  let call = request manager port keys
  first <- call "viewer" "runs?first=1" Nothing 200
  [row] <- pure (nodes first)
  let ref = ident row
  _ <- call "viewer" "runs/batch" (Just (object ["ids" .= [ref]])) 200
  _ <- call "viewer" "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= ref])) 404
  _ <- call "viewer" ("runs/" ++ ref ++ "/graph") Nothing 200
  let headers = [(hAuthorization, "Bearer " <> (who keys "viewer").session), (hOrigin, B.pack (address port))]
  let connect = WS.runClientWith "127.0.0.1" port (base ++ "ws") WS.defaultConnectionOptions headers \peer -> do
        WS.sendTextData peer (encode (Client.subscribe "probe" (T.pack ref)))
        Just ack <- decode <$> WS.receiveData peer
        check "socket ack" (field ack "type" == String "ack")
        Just snapshot <- decode <$> WS.receiveData peer
        Just _ <- pure (Client.advance Nothing snapshot)
        WS.sendClose peer ("done" :: B.ByteString)
  result <- timeout 8000000 (connect >> connect)
  check "socket recovery" (result == Just ())

command :: Call -> String -> String -> String -> IO String
command call principal action ref = do
  putStrLn action
  preview <- call principal "commands/preview" (Just (object ["kind" .= action, "target" .= ref])) 200
  let op = field preview "operation" :: String
      confirmation = object ["preview" .= (field preview "preview" :: String), "confirm" .= True, "reason" .= String "private-reason"]
  void (call principal "commands" (Just confirmation) 200)
  -- Discard the confirmation. Rediscover by subject without a key or preview.
  history <- nodes <$> call principal "commands?first=20" Nothing 200
  check "lost command" (length (filter ((== op) . ident) history) == 1)
  saved <- call principal ("commands/" ++ op) Nothing 200
  check "command receipt" (field saved "kind" == action && field saved "outcome" == String "final")
  when (action == "cancel-run") do
    let outcomes = map (\x -> field x "status" :: String) (field saved "targets")
    check "descendant cancellation" (outcomes == ["cancelled", "cancelled", "already-terminal"])
  pure op

perimeter :: H.Manager -> Int -> Int -> Keys -> IO ()
perimeter manager port upstream keys = do
  let auth = (hAuthorization, "Bearer " <> (who keys "viewer").session)
      probe p path hs code = do
        reply <- Client.fetch manager p methodGet path hs
        check ("perimeter " ++ show code) (statusCode (H.responseStatus reply) == code)
        when (code == 421) (check "Host problem" ("host_not_allowed" `B.isInfixOf` L.toStrict (H.responseBody reply)))
      caps = base ++ "capabilities"
  probe port caps [] 401
  probe port caps [auth, (hOrigin, "https://other.invalid")] 403
  probe port caps [auth, ("X-Subject", "forged")] 403
  probe port caps [auth, ("X-Deployment", "other")] 403
  probe port "/keiro/ready" [auth] 404
  probe upstream caps [(hHost, "other.invalid")] 421
  probe upstream caps [auth] 401
  probe port caps [(hAuthorization, "Bearer " <> (who keys "viewer").bearer)] 401

browser :: Int -> B.ByteString -> IORef Bool -> IO ()
browser port nonce done = do
  chrome <- getEnv "CHROME"
  dir <- getCurrentDirectory
  version <- run chrome ["--version"]
  putStrLn (take 90 (takeWhile (/= '\n') version))
  let args = ["--headless", "--disable-gpu", "--no-proxy-server", "--disable-background-timer-throttling", "--disable-renderer-backgrounding", "--no-first-run", "--no-default-browser-check", "--disable-background-networking", "--disable-sync", "--disable-extensions", "--user-data-dir=" ++ dir ++ "/chrome", address port ++ base ++ B.unpack nonce]
  withFile "browser.log" WriteMode $ \out -> withFile "/dev/null" ReadMode $ \input ->
    withCreateProcess (proc chrome args) {std_in = UseHandle input, std_out = UseHandle out, std_err = UseHandle out} \_ _ _ ph -> do
      let waitBrowser = do
            exited <- getProcessExitCode ph
            check ("browser stopped " ++ show exited) (exited == Nothing)
            complete <- readIORef done
            unless complete (threadDelay 100000 >> waitBrowser)
      timeout 45000000 waitBrowser >>= check "browser cookie, batch and socket" . (== Just ())

hurl :: Int -> Keys -> IO ()
hurl port keys = do
  dir <- getCurrentDirectory
  B.writeFile "sessions" $ B.unlines [B.pack label <> "=" <> (who keys name).session | (label, name) <- [("operator", "viewer"), ("reviewer", "reviewer"), ("receipts", "controller"), ("auditor", "auditor")]]
  void (run "bash" ["web/run.sh", address port, dir ++ "/sessions", address port])

revocation :: H.Manager -> Int -> IORef Keys -> Keys -> IO ()
revocation manager port active keys = do
  let reviewer = who keys "reviewer"
      headers = [(hAuthorization, "Bearer " <> reviewer.session), (hOrigin, B.pack (address port))]
  Just () <- timeout 6000000 $ WS.runClientWith "127.0.0.1" port (base ++ "ws") WS.defaultConnectionOptions headers \peer -> do
    WS.sendTextData peer (encode (Client.watchSelection "inbox" "approvals" (object [])))
    Just ack <- decode <$> WS.receiveData peer
    check "review subscription" (field ack "type" == String "ack")
    -- Leave one complete frame unread during session withdrawal.
    atomicModifyIORef' active (\xs -> (filter (/= reviewer) xs, ()))
    let closed = do
          frame <- WS.receiveData peer :: IO L.ByteString
          Just v <- pure (decode frame)
          Just _ <- pure (Client.replacement "approvals" v)
          void (WS.receiveData peer :: IO L.ByteString)
          fail "a revoked session received new data"
    closed `catch` (\(_ :: WS.ConnectionException) -> pure ())
  reply <- Client.fetch manager port methodGet (base ++ "approvals") [(hAuthorization, "Bearer " <> reviewer.session)]
  check "revoked session admitted" (H.responseStatus reply == status401)
  void (Client.discover manager port (who keys "viewer").session)

served :: H.Manager -> String -> IO a -> IO a
served manager program action = withRole manager program (const action)

withRole :: H.Manager -> String -> (ProcessHandle -> IO a) -> IO a
withRole manager program action = do
  port <- free
  let args = ["--set", "agents.directory=agents/proof", "--set", "health.port=" ++ show port]
      ready path =
        ( do
            answer <- Client.fetch manager port methodGet path []
            pure (H.responseStatus answer == status200)
        )
          `catch` (\(_ :: H.HttpException) -> pure False)
  putStrLn program
  runRole program args \ph -> do
    forM_ ["/health/live", "/health/ready"] \path -> await (program ++ path) (ready path)
    action ph

-- Lose one actual update. Discard it without advancing the projection,
-- then require a fresh stream to agree with the independent HTTP read.
lostInbox :: Int -> Keys -> Call -> IO () -> IO ()
lostInbox port keys call decide = do
  let headers = [(hAuthorization, "Bearer " <> (who keys "approver").session), (hOrigin, B.pack (address port))]
      replacement peer = do
        Just frame <- decode <$> WS.receiveData peer
        Just (_, body) <- pure (Client.replacement "approvals" frame)
        pure (map ident (nodes body))
      connect action = WS.runClientWith "127.0.0.1" port (base ++ "ws") WS.defaultConnectionOptions headers \peer -> do
        WS.sendTextData peer (encode (Client.watchSelection "inbox" "approvals" (object [])))
        Just ack <- decode <$> WS.receiveData peer
        check "inbox ack" (field ack "type" == String "ack")
        fresh <- replacement peer
        _ <- action peer fresh
        WS.sendClose peer ("done" :: B.ByteString)
  Just () <- timeout 15000000 do
    connect \peer initial -> do
      check "initial review count" (length initial == 4)
      decide
      void (WS.receiveData peer :: IO L.ByteString)
    connect \_ current -> do
      polled <- map ident . nodes <$> call "approver" "approvals" Nothing 200
      check "inbox recovery" (current == polled && length current == 3)
  putStrLn "dropped approval update recovered by replacement and poll"

data WorkerInterrupted = WorkerInterrupted String

instance Show WorkerInterrupted where show _ = "worker interrupted after approval"

instance Exception WorkerInterrupted

interruptWorker :: H.Manager -> Call -> Value -> IO String
interruptWorker manager call approval = do
  result <- try $ withRole manager "shikigami-worker" \ph -> do
    op <- command call "approver" "approve-review" (ident approval)
    Just pid <- getPid ph
    signalProcess sigKILL pid
    void (waitForProcess ph)
    throwIO (WorkerInterrupted op)
  Left (WorkerInterrupted op) <- pure result
  putStrLn "worker stopped after accepted decision"
  pure op

auditOutage :: Call -> Value -> IO ()
auditOutage call pending = do
  ticket <- call "approver" "commands/preview" (Just (object ["kind" .= String "approve-review", "target" .= ident pending])) 200
  let body = object ["preview" .= (field ticket "preview" :: String), "confirm" .= True, "reason" .= String "private-reason"]
      gate = run "psql" ["-XAt", "-v", "ON_ERROR_STOP=1", "-c", "BEGIN; LOCK TABLE shikigami.operator_audit IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(4); ROLLBACK"]
  concurrently_ gate do
    await "audit storage" $ (== ["1"]) <$> sql "SELECT count(*) FROM pg_locks WHERE relation='shikigami.operator_audit'::regclass AND mode='AccessExclusiveLock' AND granted"
    void (call "approver" "commands" (Just body) 503)
  ["0", "0"] <- sql "SELECT count(*) FROM shikigami.operator_receipts UNION ALL SELECT count(*) FROM shikigami.approval_decisions"
  putStrLn "unavailable audit rolled back approval and receipt"

scenario :: IO ()
scenario = do
  putStrLn "migrations"
  forM_ ["up", "verify", "verify-schema", "up"] \verb -> void (run "shikigami-migrate" [verb])
  putStrLn "parked review"
  local <- park "local"
  rid <- park "approval"
  second <- park "cancellation"
  _ <- park "retained"
  manager <- H.newManager H.defaultManagerSettings
  token <- secret
  setEnv "SHIKIGAMI_API_TOKEN" (B.unpack token)
  endpoint@(port, _) <- Warp.openFreePort
  upstream <- free
  native <- secret
  nonce <- secret
  html <- L.readFile "web/browser.html"
  active <- newIORef []
  configure port upstream native True True []
  done <- newIORef False
  withOwners \settle -> serve manager endpoint upstream active nonce html done do
    initial <- install 1 [second]
    writeIORef active initial
    putStrLn "read only"
    withHost manager port upstream native False do
      perimeter manager port upstream initial
      let readOnly = request manager port initial
      void (readOnly "expired" "capabilities" Nothing 401)
      bracket_ (renameFile "policy" "offline") (renameFile "offline" "policy") $
        void (readOnly "viewer" "capabilities" Nothing 503)
      [_, _, item, _] <- nodes <$> readOnly "controller" "approvals" Nothing 200
      void (readOnly "controller" "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= (field item "run" :: String)])) 404)
      ["0"] <- sql "SELECT count(*) FROM shikigami.operator_receipts"
      exercise manager port initial
      revocation manager port active initial
      putStrLn "browser"
      browser port nonce done
    putStrLn "revoked controller"
    withdrawn <- install 2 []
    writeIORef active withdrawn
    withHost manager port upstream native True do
      retired <- Client.fetch manager upstream methodGet (base ++ "capabilities") [(hAuthorization, "Bearer " <> (who initial "viewer").bearer)]
      check "superseded bearer" (H.responseStatus retired == status401)
      let call = request manager port withdrawn
      [_, _, item, _] <- nodes <$> call "controller" "approvals" Nothing 200
      void (call "controller" "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= (field item "run" :: String)])) 404)
      ["0"] <- sql "SELECT count(*) FROM shikigami.operator_receipts"
      pure ()
    keys <- install 3 (second : map ("private-trace-" ++) ["coordinator", "one", "two", "three", "four", "hidden", "late"])
    writeIORef active keys
    putStrLn "supervision"
    withHost manager port upstream native True do
      let call = request manager port keys
      [pending, _, _, _] <- nodes <$> call "approver" "approvals" Nothing 200
      [coordinator] <- nodes <$> call "controller" "runs?agent=coordinator" Nothing 200
      preview <- call "controller" "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= ident coordinator])) 200
      lateChild
      void (call "controller" "commands" (Just (object ["preview" .= (field preview "preview" :: String), "confirm" .= True, "reason" .= String "private-reason"])) 409)
      ["7"] <- sql "SELECT count(*) FROM keiro.keiro_workflows WHERE workflow_id LIKE 'private-trace-%' AND status='suspended'"
      ["0"] <- sql "SELECT count(*) FROM shikigami.operator_receipts"
      putStrLn "stale tree refused"
      auditOutage call pending
      lostInbox port keys call (void (command call "approver" "approve-review" (ident pending)))
      unsetEnv "SHIKIGAMI_INSPECTION"
      void (agent ["--resume", local])
      verifyParent local "succeeded"
      putStrLn "local owner succeeded"
    (op, cursor) <- served manager "shikigami-scheduler" $ withHost manager port upstream native True do
      exercise manager port keys
      let call = request manager port keys
          inbox name = nodes <$> call name "approvals" Nothing 200
      [approval, _, _] <- inbox "approver"
      unsetEnv "SHIKIGAMI_INSPECTION"
      decision <- interruptWorker manager call approval
      served manager "shikigami-worker" do
        [cancel, _] <- inbox "controller"
        void (command call "controller" "cancel-run" (field cancel "run"))
        let findRun name = do
              [runRow] <- nodes <$> call "controller" ("runs?agent=" ++ name) Nothing 200
              pure ("runs/" ++ ident runRow)
        root <- findRun "controlled"
        detail <- call "controller" root Nothing 200
        [target] <- pure [field candidate "reference" :: String | candidate <- field detail "commands", field candidate "operation" == String "stop-root"]
        void (command call "controller" "stop-root" target)
        void (call "approver" ("commands/" ++ decision) Nothing 200)
        trace <- findRun "coordinator"
        page <- call "controller" (trace ++ "/relations?first=2") Nothing 200
        let rows = nodes page
            relationCursor = field (field page "pageInfo") "endCursor"
        more <- call "controller" (trace ++ "/relations?first=2&after=" ++ relationCursor) Nothing 200
        check "relation continuation" (not (null (nodes more)) && all (`notElem` rows) (nodes more))
        child : _ <- pure [ref | item <- rows, Just ref <- [field item "run" :: Maybe String]]
        void (call "controller" ("runs/" ++ child ++ "/evidence") Nothing 200)
        charged <- findRun "accounting"
        let measure = field <$> call "controller" (charged ++ "/usage") Nothing 200 <*> pure "totals"
        before <- measure
        check "missing uncertain charge" (field before "uncertain" == Number 1)
        settle
        after <- measure
        check "late settlement" (field after "uncertain" == Number 0 && field (field after "total") "known" == Number 3)
        putStrLn "resume"
        await "worker parent completion" do
          parent <- call "approver" ("runs/" ++ field approval "run") Nothing 200
          let verdict = field (field parent "run") "lifecycle" :: Value
          pure (verdict == String "failed")
        verifyParent rid "failed"
        putStrLn "worker rejected unregistered output"
        fleet <- call "viewer" "runs?first=1" Nothing 200
        pure (decision, field (field fleet "pageInfo") "endCursor" :: String)
    putStrLn "receipt recovery"
    replica <- free
    serveReplica manager replica native keys op cursor
  where
    serveReplica manager replica native keys op cursor = do
      endpoint@(port, _) <- Warp.openFreePort
      active <- newIORef keys
      done <- newIORef True
      nonce <- secret
      serve manager endpoint replica active nonce "" done $ withHost manager port replica native False do
        let call = request manager port keys
        stale <- call "viewer" ("runs?first=1&after=" ++ cursor) Nothing 400
        check "expired cursor" (field stale "code" == String "invalid_cursor")
        void (call "viewer" "runs?first=1" Nothing 200)
        receipt <- call "approver" ("commands/" ++ op) Nothing 200
        check "second replica receipt" (ident receipt == op)
        hurl port keys
        putStrLn "Hurl passed"

servedFor :: String -> (IO () -> IO ())
servedFor name action = H.newManager H.defaultManagerSettings >>= \manager -> served manager name action

main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  [mode, profile, rev, bin] <- getArgs
  harness <- lookupEnv "OPERATIONS_HARNESS"
  versions <- forM ["shikigami-server", "shikigami-migrate", "shikigami-worker", "shikigami-scheduler", "shikigami"] \program -> do
    path <- findExecutable program
    check "role missing" (path == Just (bin ++ "/" ++ program))
    version <- run program ["--version"]
    let label = take 100 (takeWhile (/= '\n') version)
    putStrLn label
    check "mixed package revisions" (profile == "development" || take 7 rev `isInfixOf` label)
    pure label
  check "mode" (mode `elem` ["smoke", "load", "recovery"])
  let report ok = do
        L.putStr (encode (object ["candidate" .= rev, "harness" .= harness, "profile" .= profile, "mode" .= mode, "versions" .= versions, "passed" .= ok, "productionQualified" .= False]))
        putStrLn ""
  let trial = case mode of
        "load" -> loadTrials (servedFor "shikigami-worker")
        "recovery" -> recovery scenario
        _ -> scenario
  (database trial >> scanLogs) `onException` report False
  report True

scanLogs :: IO ()
scanLogs = do
  keys <- B.lines <$> B.readFile "canaries"
  let probes = ["PRIVATE_PROBE", "private-reason"] ++ keys
  forM_ ["shikigami-server.log", "shikigami-worker.log", "shikigami-scheduler.log"] \path -> do
    exists <- doesFileExist path
    when exists do
      content <- B.readFile path
      check ("credential in " ++ path) (not (any (\probe -> B.isInfixOf probe content) probes))
  putStrLn "role log canaries absent"
