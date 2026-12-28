{-# LANGUAGE BlockArguments #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Support where

import Control.Concurrent (threadDelay)
import Control.Exception
import Control.Monad
import Data.Aeson
import Data.Aeson.Types (Pair, parseMaybe)
import Data.ByteString.Char8 qualified as B
import Data.ByteString.Lazy qualified as L
import Data.List (find, isInfixOf)
import Data.Text (Text)
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Gateway hiding (role)
import Network.HTTP.Client qualified as H
import Network.HTTP.Types
import Network.Socket qualified as N
import Network.Wai.Handler.Warp qualified as Warp
import OperationsClient qualified as Client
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
role binary args action = runRole binary args (const action)

runRole :: String -> [String] -> (ProcessHandle -> IO a) -> IO a
runRole binary args action = withFile (binary ++ ".log") AppendMode \logfile ->
  withCreateProcess (proc binary args) {std_in = NoStream, std_out = UseHandle logfile, std_err = UseHandle logfile} \_ _ _ ph -> do
    result <- action ph
    exited <- getProcessExitCode ph
    check (binary ++ " stopped") (exited == Nothing)
    terminateProcess ph
    stopped <- timeout 35000000 (waitForProcess ph)
    check (binary ++ " shutdown") (stopped /= Nothing)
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
  selectDB "postgres"
  void (run "initdb" ["-D", "db", "--auth-local=trust", "--auth-host=reject", "--encoding=UTF8", "--no-locale"])
  let pg args = void (run "pg_ctl" (["-D", "db", "-w"] ++ args))
  bracket_ (pg ["start", "-l", "pg.log", "-o", "-k " ++ sock ++ " -h ''"]) (pg ["stop", "-m", "fast"]) action

selectDB :: String -> IO ()
selectDB name = do
  sock <- getEnv "PGHOST"
  setEnv "PGDATABASE" name
  forM_ ["DATABASE_URL", "PG_CONNECTION_STRING"] \key -> setEnv key ("host=" ++ sock ++ " dbname=" ++ name)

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
      users = [("viewer", reader), ("expired", reader), ("reviewer", ["runs.read", "reviews.read"]), ("controller", writer ++ ["reviews.read"]), ("approver", writer ++ ["reviews.read", "reviews.decide"]), ("auditor", ["audit.read"])]
      doc entry = object ["deployment" .= String "qualification", "revision" .= rev, entry]
  keys <- forM users \(name, _) -> Login name <$> secret <*> secret
  let operator (name, rights) =
        object
          [ "subject" .= name,
            "token" .= B.unpack (who keys name).bearer,
            "operations" .= rights,
            "expires" .= (if name == "expired" then addUTCTime (-10) now else expires),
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
  B.appendFile "canaries" (B.unlines (concatMap (\login -> [login.bearer, login.session]) keys))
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
  key <- secret
  requestKey key manager port keys label path body code

requestKey :: B.ByteString -> H.Manager -> Int -> Keys -> Call
requestKey key manager port keys label path body code = do
  target <- H.parseRequest (address port ++ base ++ path)
  let headers = [(hAuthorization, "Bearer " <> (who keys label).session), (hOrigin, B.pack (address port)), (hContentType, "application/json")]
  response <- H.httpLbs target {H.method = maybe methodGet (const methodPost) body, H.requestHeaders = headers ++ [("Idempotency-Key", key) | path == "commands"], H.redirectCount = 0, H.requestBody = H.RequestBodyLBS (maybe "" encode body)} manager
  let bytes = L.toStrict (H.responseBody response)
      actual = statusCode (H.responseStatus response)
  check (label ++ " " ++ takeWhile (\c -> c /= '/' && c /= '?') path ++ " expected " ++ show code ++ " received " ++ show actual) (actual == code)
  check "sensitive wire data" (all (\needle -> not (needle `B.isInfixOf` bytes)) (["PRIVATE_PROBE", "private-reason", "awakeableId"] ++ map (.bearer) keys))
  maybe (fail "malformed reply") pure (decode (H.responseBody response))

field :: (FromJSON a) => Value -> Key -> a
field value key = maybe (error ("missing " ++ show key)) id (parseMaybe (withObject "response" (.: key)) value)

nodes :: Value -> [Value]
nodes page = map (\edge -> field edge "node") (field page "edges")

ident :: Value -> String
ident row = field row "id"

withHost :: H.Manager -> Int -> Int -> B.ByteString -> Bool -> IO a -> IO a
withHost manager port upstream native writes action = host manager port upstream native writes True [] (\_ _ -> action)

configure :: Int -> Int -> B.ByteString -> Bool -> Bool -> [Pair] -> IO ()
configure port upstream native writes enabled limits = do
  dir <- getCurrentDirectory
  B.appendFile "canaries" (native <> "\n")
  let origins = [address port]
      settings =
        object $
          limits
            ++ [ "host" .= String "127.0.0.1",
                 "port" .= upstream,
                 "readToken" .= B.unpack native,
                 "allowedOrigins" .= origins,
                 "operations" .= object ["deployment" .= String "qualification", "reads" .= True, "mutations" .= writes, "origins" .= origins, "grantsFile" .= (dir ++ "/policy")]
               ]
  if not enabled then unsetEnv "SHIKIGAMI_INSPECTION" else setEnv "SHIKIGAMI_INSPECTION" (B.unpack (L.toStrict (encode settings)))

host :: H.Manager -> Int -> Int -> B.ByteString -> Bool -> Bool -> [Pair] -> (Int -> ProcessHandle -> IO a) -> IO a
host manager port upstream native writes enabled limits action = do
  public <- free
  configure port upstream native writes enabled limits
  runRole "shikigami-server" ["--host", "127.0.0.1", "--port", show public, "--set", "agents.directory=agents/proof", "--set", "http.auth.mode=bearer"] \ph -> do
    let ready p path headers =
          ( do
              response <- Client.fetch manager p methodGet path headers
              pure (H.responseStatus response == status200)
          )
            `catch` (\(_ :: H.HttpException) -> pure False)
    await "public readiness" (ready public "/health/ready" [])
    when enabled $ forM_ ["/keiro/health", "/keiro/ready"] \path -> await path (ready upstream path [(hAuthorization, "Bearer " <> native)])
    action public ph
