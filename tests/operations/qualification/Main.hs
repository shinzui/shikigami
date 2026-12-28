{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Main where

import Control.Concurrent (threadDelay)
import Control.Exception
import Control.Monad
import Data.Aeson
import Data.Aeson.Types (parseMaybe)
import Data.ByteString.Char8 qualified as B
import Data.ByteString.Lazy qualified as L
import Data.IORef
import Data.List (find, isInfixOf)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Gateway hiding (role)
import Network.HTTP.Client qualified as H
import Network.HTTP.Types
import Network.Socket qualified as N
import Network.Wai.Handler.Warp qualified as Warp
import Network.WebSockets qualified as WS
import OperationsClient qualified as Client
import Owner (verifyParent, withOwners)
import System.Directory
import System.Environment
import System.Exit
import System.IO
import System.Process
import System.Timeout

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label)

secret :: IO B.ByteString
secret = UUID.toASCIIBytes <$> UUID.nextRandom

run :: String -> [String] -> IO String
run name args = do
  outcome <- timeout 60000000 (readProcessWithExitCode name args "")
  case outcome of
    Just (ExitSuccess, out, _) -> pure out
    _ -> fail ("failed executable " ++ name)

role :: String -> [String] -> IO a -> IO a
role binary args action = withFile (binary ++ ".log") AppendMode \logfile ->
  withCreateProcess (proc binary args) {std_in = NoStream, std_out = UseHandle logfile, std_err = UseHandle logfile} \_ _ _ ph -> do
    result <- action
    exited <- getProcessExitCode ph
    check (binary ++ " stopped") (exited == Nothing)
    pure result

await :: String -> IO Bool -> IO ()
await label condition = do
  let loop = condition >>= \ready -> unless ready (threadDelay 100000 >> loop)
  timeout 20000000 loop >>= check ("timeout " ++ label) . (== Just ())

free :: IO Int
free = bracket Warp.openFreePort (N.close . snd) (pure . fst)

sql :: String -> IO [String]
sql statement = lines <$> run "psql" ["-XAt", "-v", "ON_ERROR_STOP=1", "-c", statement]

database :: IO a -> IO a
database action = do
  dir <- getCurrentDirectory
  let sock = dir ++ "/socket"
  version <- run "initdb" ["--version"]
  check "PostgreSQL 18 required" (" 18." `isInfixOf` version)
  setEnv "PGHOST" sock
  setEnv "PGDATABASE" "postgres"
  setEnv "DATABASE_URL" ("host=" ++ sock ++ " dbname=postgres")
  setEnv "PG_CONNECTION_STRING" ("host=" ++ sock ++ " dbname=postgres")
  void (run "initdb" ["-D", "db", "--auth-local=trust", "--auth-host=reject", "--encoding=UTF8", "--no-locale"])
  let pg args = void (run "pg_ctl" (["-D", "db", "-w"] ++ args))
  bracket_ (pg ["start", "-l", "pg.log", "-o", "-k " ++ sock ++ " -h ''"]) (pg ["stop", "-m", "fast"]) action

type Keys = [Login]

who :: Keys -> String -> Login
who keys label = case find ((== label) . roleName) keys of
  Just entry -> entry
  Nothing -> error "missing session"
  where
    roleName (Login name _ _) = name

install :: Int -> [String] -> IO Keys
install rev runs = do
  now <- getCurrentTime
  let expires = addUTCTime 900 now
      reader = ["agents.list", "agents.read", "overview.read", "runs.read", "runs.list", "graph.read", "relations.read", "usage.read", "evidence.read", "attention.read"] :: [Text]
      writer = reader ++ ["commands.submit", "receipts.read"]
      users = [("viewer", reader), ("reviewer", ["runs.read", "reviews.read"]), ("controller", writer ++ ["reviews.read"]), ("approver", writer ++ ["reviews.read", "reviews.decide"]), ("auditor", ["audit.read"])]
      doc entry = object ["deployment" .= String "qualification", "revision" .= rev, entry]
  keys <- forM users \(name, _) -> Login name <$> secret <*> secret
  let operator (name, rights) =
        object
          [ "subject" .= name,
            "token" .= B.unpack (who keys name) . bearer,
            "operations" .= rights,
            "expires" .= expires,
            "restrictions" .= object ["agent" .= (if name == "viewer" then String "portable-note" else Null), "repository" .= Null, "objective" .= Null, "run" .= Null]
          ]
  roots <- sql "SELECT root_id FROM shikigami.execution_root_origins ORDER BY root_id"
  let grant entry = ["subject" .= String "controller", "expires" .= expires, entry]
  encodeFile "policy.next" (doc ("operators" .= map operator users))
  encodeFile
    "assignments"
    ( object
        [ "deployment" .= String "qualification",
          "revision" .= rev,
          "roots" .= [object (grant ("root" .= rid)) | rid <- roots, rev /= 2],
          "runs" .= [object (("command" .= String "cancel-run") : grant ("run" .= rid)) | rid <- runs]
        ]
    )
  void $ run "shikigami" ["admin", "publish-root-grants", "--policy", "policy.next", "--grants", "assignments"]
  renameFile "policy.next" "policy"
  pure keys

agent :: [String] -> IO String
agent args = run "shikigami" (["agent", "run", "--set", "trust.tier=local-operator", "--set", "approval.require_outputs=local.report", "--agent", "agents/proof/portable-note.dhall"] ++ args)

park :: String -> IO String
park label = do
  out <- agent ["--payload", "{\"topic\":\"PRIVATE_PROBE_" ++ label ++ "\"}"]
  [rid] <- pure [key | ("Run" : key : "waits" : _) <- map words (lines out)]
  pure rid

type Call = String -> String -> Maybe Value -> Int -> IO Value

request :: H.Manager -> Int -> Keys -> Call
request manager port keys label path body code = do
  target <- H.parseRequest (address port ++ base ++ path)
  let headers = [(hAuthorization, "Bearer " <> (who keys label) . session), (hOrigin, B.pack (address port)), (hContentType, "application/json")]
  key <- secret
  response <- H.httpLbs target {H.method = maybe methodGet (const methodPost) body, H.requestHeaders = headers ++ [("Idempotency-Key", key) | path == "commands"], H.redirectCount = 0, H.requestBody = H.RequestBodyLBS (maybe "" encode body)} manager
  let bytes = L.toStrict (H.responseBody response)
      actual = statusCode (H.responseStatus response)
  check (label ++ " " ++ takeWhile (\c -> c /= '/' && c /= '?') path ++ " expected " ++ show code ++ " received " ++ show actual) (actual == code)
  check "sensitive wire data" (all (\needle -> not (needle `B.isInfixOf` bytes)) (["PRIVATE_PROBE", "private-reason", "awakeableId"] ++ map (. bearer) keys))
  maybe (fail "malformed reply") pure (decode (H.responseBody response))

field :: (FromJSON a) => Value -> Key -> a
field value key = maybe (error ("missing " ++ show key)) id (parseMaybe (withObject "response" (.: key)) value)

nodes :: Value -> [Value]
nodes page = map (\edge -> field edge "node") (field page "edges")

ident :: Value -> String
ident row = field row "id"

withHost :: H.Manager -> Int -> Int -> B.ByteString -> Bool -> IO a -> IO a
withHost manager port upstream native writes action = do
  dir <- getCurrentDirectory
  public <- free
  let origins = [address port]
      settings =
        object
          [ "host" .= String "127.0.0.1",
            "port" .= upstream,
            "readToken" .= B.unpack native,
            "allowedOrigins" .= origins,
            "operations" .= object ["deployment" .= String "qualification", "reads" .= True, "mutations" .= writes, "origins" .= origins, "grantsFile" .= (dir ++ "/policy")]
          ]
  setEnv "SHIKIGAMI_INSPECTION" (B.unpack (L.toStrict (encode settings)))
  role "shikigami-server" ["--host", "127.0.0.1", "--port", show public, "--set", "agents.directory=agents/proof", "--set", "http.auth.mode=bearer"] do
    let ready p path headers =
          ( do
              response <- Client.fetch manager p methodGet path headers
              pure (H.responseStatus response == status200)
          )
            `catch` (\(_ :: H.HttpException) -> pure False)
    await "public readiness" (ready public "/health/ready" [])
    forM_ ["/keiro/health", "/keiro/ready"] \path -> await path (ready upstream path [(hAuthorization, "Bearer " <> native)])
    action

exercise :: H.Manager -> Int -> Keys -> IO ()
exercise manager port keys = do
  capabilities <- Client.discover manager port (who keys "viewer") . session
  check "deployment" (capabilities . deployment == "qualification")
  let call = request manager port keys
  first <- call "viewer" "runs?first=1" Nothing 200
  [row] <- pure (nodes first)
  let ref = ident row
  _ <- call "viewer" "runs/batch" (Just (object ["ids" .= [ref]])) 200
  _ <- call "viewer" "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= ref])) 404
  _ <- call "viewer" ("runs/" ++ ref ++ "/graph") Nothing 200
  let headers = [(hAuthorization, "Bearer " <> (who keys "viewer") . session), (hOrigin, B.pack (address port))]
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
  let auth = (hAuthorization, "Bearer " <> (who keys "viewer") . session)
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
  probe port caps [(hAuthorization, "Bearer " <> (who keys "viewer") . bearer)] 401

browser :: Int -> B.ByteString -> IORef Bool -> IO ()
browser port nonce done = do
  chrome <- getEnv "CHROME"
  dir <- getCurrentDirectory
  let args = ["--headless", "--no-first-run", "--no-default-browser-check", "--disable-background-networking", "--disable-sync", "--disable-extensions", "--user-data-dir=" ++ dir ++ "/chrome", address port ++ base ++ B.unpack nonce]
  withFile "browser.log" WriteMode $ \out -> withCreateProcess (proc chrome args) {std_in = NoStream, std_out = UseHandle out, std_err = UseHandle out} \_ _ _ _ ->
    await "browser cookie, batch and socket" (readIORef done)

hurl :: Int -> Keys -> IO ()
hurl port keys = do
  dir <- getCurrentDirectory
  B.writeFile "sessions" $ B.unlines [B.pack label <> "=" <> (who keys name) . session | (label, name) <- [("operator", "viewer"), ("reviewer", "reviewer"), ("receipts", "controller"), ("auditor", "auditor")]]
  void (run "bash" ["web/run.sh", address port, dir ++ "/sessions", address port])

revocation :: H.Manager -> Int -> IORef Keys -> Keys -> IO ()
revocation manager port active keys = do
  let reviewer = who keys "reviewer"
      headers = [(hAuthorization, "Bearer " <> reviewer . session), (hOrigin, B.pack (address port))]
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
  reply <- Client.fetch manager port methodGet (base ++ "approvals") [(hAuthorization, "Bearer " <> reviewer . session)]
  check "revoked session admitted" (H.responseStatus reply == status401)
  void (Client.discover manager port (who keys "viewer") . session)

served :: H.Manager -> String -> IO a -> IO a
served manager program action = do
  port <- free
  let args = ["--set", "agents.directory=agents/proof", "--set", "health.port=" ++ show port]
      ready path =
        ( do
            answer <- Client.fetch manager port methodGet path []
            pure (H.responseStatus answer == status200)
        )
          `catch` (\(_ :: H.HttpException) -> pure False)
  putStrLn program
  role program args do
    forM_ ["/health/live", "/health/ready"] \path -> await (program ++ path) (ready path)
    action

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
  dir <- getCurrentDirectory
  let setting =
        object
          [ "host" .= String "127.0.0.1",
            "port" .= upstream,
            "readToken" .= B.unpack native,
            "allowedOrigins" .= [address port],
            "operations" .= object ["deployment" .= String "qualification", "reads" .= True, "mutations" .= True, "origins" .= [address port], "grantsFile" .= (dir ++ "/policy")]
          ]
  setEnv "SHIKIGAMI_INSPECTION" (B.unpack (L.toStrict (encode setting)))

  done <- newIORef False
  withOwners \settle -> serve manager endpoint upstream active nonce html done do
    initial <- install 1 [second]
    writeIORef active initial
    putStrLn "read only"
    withHost manager port upstream native False do
      perimeter manager port upstream initial
      exercise manager port initial
      revocation manager port active initial
      putStrLn "browser"
      browser port nonce done
    putStrLn "revoked controller"
    withdrawn <- install 2 []
    writeIORef active withdrawn
    withHost manager port upstream native True do
      let call = request manager port withdrawn
      [_, _, item, _] <- nodes <$> call "controller" "approvals" Nothing 200
      void (call "controller" "commands/preview" (Just (object ["kind" .= String "cancel-run", "target" .= (field item "run" :: String)])) 404)
      ["0"] <- sql "SELECT count(*) FROM shikigami.operator_receipts"
      pure ()
    keys <- install 3 [second]
    writeIORef active keys
    putStrLn "supervision"
    withHost manager port upstream native True do
      let call = request manager port keys
      [pending, _, _, _] <- nodes <$> call "approver" "approvals" Nothing 200
      void (command call "approver" "approve-review" (ident pending))
      unsetEnv "SHIKIGAMI_INSPECTION"
      void (agent ["--resume", local])
      verifyParent local "succeeded"
      putStrLn "local owner succeeded"
    (op, cursor) <- served manager "shikigami-scheduler" $ served manager "shikigami-worker" $ withHost manager port upstream native True do
      exercise manager port keys
      let call = request manager port keys
          inbox name = nodes <$> call name "approvals" Nothing 200
      [approval, _, _] <- inbox "approver"
      decision <- command call "approver" "approve-review" (ident approval)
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

main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  [mode, profile, rev, bin] <- getArgs
  versions <- forM ["shikigami-server", "shikigami-migrate", "shikigami-worker", "shikigami-scheduler", "shikigami"] \program -> do
    path <- findExecutable program
    check "role missing" (path == Just (bin ++ "/" ++ program))
    version <- run program ["--version"]
    let label = take 100 (takeWhile (/= '\n') version)
    putStrLn label
    check "mixed package revisions" (profile == "development" || take 7 rev `isInfixOf` label)
    pure label
  check "mode" (mode == "smoke")
  let report ok = do
        L.putStr (encode (object ["candidate" .= rev, "profile" .= profile, "mode" .= mode, "versions" .= versions, "passed" .= ok, "productionQualified" .= False]))
        putStrLn ""
  database scenario `onException` report False
  report True
