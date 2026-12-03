-- | The session check (plan 119, Milestone 3): the gateway and the daemon as
-- separate processes against a migrated database.
--
-- The gateway's certificate and key under @test/fixtures/@ are test-only:
-- they were made once with the @openssl@ command in
-- docs/operations/machines.md and protect nothing.
module Main (main) where

import Control.Concurrent (forkIO, threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Exception (IOException, SomeException, bracket, try)
import Control.Monad (forM_, forever, void, when)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteArray qualified as ByteArray
import Data.ByteString (ByteString)
import Data.ByteString.Base64 qualified as Base64
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (UTCTime, addUTCTime, diffUTCTime, getCurrentTime)
import Data.X509 (SignedCertificate, encodeSignedObject)
import Data.X509.File (readSignedObject)
import Hasql.Transaction (Transaction)
import Kiroku.Store.Connection (defaultConnectionSettings)
import Kiroku.Store.Transaction (runTransaction)
import MachinePack.Client
import MachinePack.Identity (MachineIdentity (..), identityPublicKey, loadIdentity)
import MachinePack.Protocol
import MachinePack.Store
import MachinePack.Types
import Network.Socket qualified as Socket
import Network.WebSockets qualified as WS
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (Role (MachineDaemonRole), roleForbiddenEnvironment)
import Shikigami.Execution.Identity (parseOperationId)
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase, withShikigamiMigratedSuite)
import Shikigami.StateRevision (parseRevision)
import Shikigami.WorkerSession.Transfer (WorkspaceRef (..))
import Shikigami.Workspace.Value (workspaceCoordinate)
import System.Directory (copyFile, createDirectory, doesFileExist, makeAbsolute)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (Handle, hClose, hGetLine)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import System.Process
import System.Timeout (timeout)
import Test.Tasty (TestTree, defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

main :: IO ()
main = withShikigamiMigratedSuite \fixture -> defaultMain (testGroup "machine-distribution" [sessionCheck fixture])

sessionCheck :: DatabaseFixture -> TestTree
sessionCheck fixture =
  testGroup
    "session check"
    [ testCase "the daemon refuses each forbidden family, and the gateway its missing key" configurationRefusals,
      testCase "enrollment, sessions, refusals, supersession and revocation between processes" (lifecycle fixture),
      testCase "a gateway at its session ceiling refuses another machine" (sessionCeiling fixture),
      testCase "an authenticated session outlives the server's idle timeout" (longSession fixture),
      testCase "the daemon refuses a file without a machine section and reloads its policy" (policyReload fixture),
      testCase "a session's pending fences come first, and an applied one is not sent again" (pendingFencesFirst fixture)
    ]

-- Configuration -----------------------------------------------------------------

configurationRefusals :: IO ()
configurationRefusals = withSystemTempDirectory "machines" \temporary -> do
  pin <- fixturePin
  daemon <- daemonEnvironment temporary GatewayTarget {host = "127.0.0.1", port = 1, fingerprint = pin} (temporary </> "state")
  forM_
    [ ("PG_CONNECTION_STRING", "postgresql://localhost/unused", "database.connection_string"),
      ("SHIKIGAMI_KAFKA_BROKER", "localhost:9092", "kafka.broker"),
      ("ANTHROPIC_API_KEY", "test-only-key", "credentials.providers.anthropic.api_key")
    ]
    \(variable, value, key) -> forM_ [["--check-config"], ["run"]] \arguments -> do
      (exit, _, err) <- readCreateProcessWithExitCode (proc "shikigami-machine" arguments) {env = Just ((variable, value) : daemon)} ""
      exit @?= ExitFailure 4
      assertBool err (key `isInfixOf` err && variable `isInfixOf` err)
  base <- baseEnvironment temporary
  (exit, _, err) <-
    readCreateProcessWithExitCode
      (proc "shikigami-machine-gateway" ["--check-config"])
        { env = Just (base <> [("PG_CONNECTION_STRING", "postgresql://localhost/unused")])
        }
      ""
  exit @?= ExitFailure 4
  assertBool err ("machines.gateway" `isInfixOf` err)

-- The lifecycle -----------------------------------------------------------------

lifecycle :: DatabaseFixture -> IO ()
lifecycle fixture = withShikigamiFreshDatabase fixture \connection -> withSystemTempDirectory "machines" \temporary -> do
  registry <- registryFor connection
  withGateway connection temporary 16 \gateway -> do
    let target = gateway.target
        pin = target.fingerprint
    secrets <- newIORef []
    logs <- newIORef []
    -- An offer, claimed by `enroll` in its own process.
    (nameA, offerA, codeA) <- offer registry "laptop-a"
    let state = temporary </> "state-a"
    daemon <- daemonEnvironment temporary target state
    forM_ (roleForbiddenEnvironment MachineDaemonRole) \variable -> lookup (Text.unpack variable) daemon @?= Nothing
    (enrolled, out, enrollErr) <-
      readCreateProcessWithExitCode
        (proc "shikigami-machine" ["enroll", "--offer", Text.unpack (enrollmentOfferIdText offerA)]) {env = Just daemon}
        (Text.unpack (revealEnrollmentCode codeA) <> "\n")
    enrolled @?= ExitSuccess
    printed <- either (assertFailure . Text.unpack) pure (parseKeyFingerprint (Text.strip (Text.pack out)))
    (claimed, _) <- inspect registry nameA
    claimed.status @?= AwaitingApproval
    claimed.fingerprint @?= Just printed
    identityA <- loadIdentity state >>= either (assertFailure . show) pure
    remember secrets [revealEnrollmentCode codeA, publicKeyText (identityPublicKey identityA), secretText identityA.secret]
    approve registry nameA printed
    -- `run` holds a session.
    withDaemon daemon \first -> do
      sessionA <- eventually 30 (connectedSession registry nameA)
      opened <- getCurrentTime
      -- A second machine whose key the test holds.
      (nameB, machineB, secretB) <- approvedMachine registry "laptop-b"
      remember secrets [publicKeyText (machinePublicKeyFrom secretB), secretText secretB]
      let helloB = ReturningMachine machineB (machinePublicKeyFrom secretB) facts
      -- A proof signed by another key than the one in Hello.
      stranger <- Ed25519.generateSecretKey
      refusedStranger <- withGatewayConnection target \c -> authenticate c pin stranger helloB Nothing
      refusedStranger @?= Right (SessionRefused NotAccepted)
      connectedSession registry nameB >>= (@?= Nothing)
      -- Welcome, two heartbeats, and a replayed proof.
      replayed <- withGatewayConnection target \c -> do
        sendFrame BeforeAuthentication c (Hello helloB)
        nonce <- expectChallenge c
        let proof = Proof ProofFrame {signature = machineSignature secretB (sessionMessage nonce (SubjectMachine machineB) pin), code = Nothing}
        bytes <- either (assertFailure . show) pure (encodeFrame BeforeAuthentication proof)
        remember secrets (nonceTexts nonce <> signatureOf bytes)
        sendFrame BeforeAuthentication c proof
        receiveFrame Authenticated c >>= \case
          Right (Welcome welcome) -> do
            welcome.fences @?= []
            heartbeatSecondsNumber welcome.heartbeatSeconds @?= 5
            welcome.machine @?= machineB
          other -> assertFailure ("expected a welcome, got " <> show other)
        forM_ [1, 2] \expected ->
          receiveFrame Authenticated c >>= \case
            Right (Heartbeat (HeartbeatSequence n)) -> do
              n @?= expected
              sendFrame Authenticated c (Heartbeat (HeartbeatSequence n))
            other -> assertFailure ("expected a heartbeat, got " <> show other)
        pure bytes
      replay <- withGatewayConnection target \c -> do
        sendFrame BeforeAuthentication c (Hello helloB)
        nonce <- expectChallenge c
        remember secrets (nonceTexts nonce)
        WS.sendTextData c replayed
        receiveFrame Authenticated c
      replay @?= Right (SessionRefused NotAccepted)
      -- A wrong enrollment code leaves the offer unclaimed.
      (nameC, offerC, _) <- offer registry "laptop-c"
      wrongCode <- generateEnrollmentCode
      remember secrets [revealEnrollmentCode wrongCode]
      claimer <- Ed25519.generateSecretKey
      wrong <- withGatewayConnection target \c -> authenticate c pin claimer (EnrollingMachine offerC (machinePublicKeyFrom claimer) facts) (Just wrongCode)
      wrong @?= Right (SessionRefused NotAccepted)
      (stillOffered, _) <- inspect registry nameC
      stillOffered.status @?= Offered
      -- An oversized first frame closes the connection with no registry change.
      before <- page registry
      oversized <- try @SomeException $ withGatewayConnection target \c -> do
        WS.sendTextData c (Text.replicate 16385 "x")
        receiveFrame BeforeAuthentication c
      case oversized of
        Right (Right (SessionRefused NotAccepted)) -> pure ()
        Left _ -> pure ()
        Right other -> assertFailure ("expected a refusal or a close, got " <> show other)
      page registry >>= (@?= before)
      -- endSession closes the session; the client reconnects with a fresh Hello.
      logger <- Log.newStderrLogger Log.Warn
      client <- newMachineClient ClientSettings {target, secret = secretB, machine = machineB, facts = pure facts, logger, connection = const (pure ())} refusingHandler
      withAsync client.sessions \_ -> do
        ended <- eventually 15 (connectedSession registry nameB)
        endSession client
        fresh <- eventually 15 (connectedSession registry nameB >>= \s -> pure (if s == Just ended then Nothing else s))
        assertBool "a new session" (fresh /= ended)
        closeReason registry ended >>= (@?= Just ClosedByDaemon)
      -- Heartbeats kept the daemon's session open past three intervals.
      waitUntil (addUTCTime 17 opened)
      connectedSession registry nameA >>= (@?= Just sessionA)
      -- A second `run` on the same state directory meets the held ledger.
      (busy, _, busyErr) <- readCreateProcessWithExitCode (proc "shikigami-machine" ["run"]) {env = Just daemon} ""
      busy @?= ExitFailure 13
      assertBool busyErr ("holds this state directory's ledger" `isInfixOf` busyErr)
      -- The same identity copied to another state directory supersedes the first.
      let copied = temporary </> "state-a-copy"
      createDirectory copied
      setFileMode copied 0o700
      forM_ ["key", "identity.json"] \file -> copyFile (state </> file) (copied </> file)
      daemonCopy <- daemonEnvironment temporary target copied
      withDaemon daemonCopy \second -> do
        _ <- eventually 15 (findLine first "machine.daemon.session.superseded")
        stop first
        closeReason registry sessionA >>= (@?= Just ClosedSuperseded)
        current <- eventually 15 (connectedSession registry nameA >>= \s -> pure (if s == Just sessionA then Nothing else s))
        -- Revocation closes it within one interval; the daemon exits 10.
        revoke registry nameA
        exited <- timeout (12 * 1000000) (waitForProcess second.handle)
        exited @?= Just (ExitFailure 10)
        closeReason registry current >>= (@?= Just ClosedRevoked)
        (revoked, _) <- inspect registry nameA
        revoked.status @?= Revoked
        collect logs second
      collect logs first
    -- A new `run` is refused at once, without backoff.
    started <- getCurrentTime
    (again, _, againErr) <- readCreateProcessWithExitCode (proc "shikigami-machine" ["run"]) {env = Just daemon} ""
    finished <- getCurrentTime
    again @?= ExitFailure 10
    assertBool "refused without backoff" (diffUTCTime finished started < 5)
    -- A fresh key claiming the revoked machine's id is unknown, not revoked.
    impostor <- Ed25519.generateSecretKey
    machineA <- (.machine) . fst <$> inspect registry nameA
    unknown <- withGatewayConnection target \c -> authenticate c pin impostor (ReturningMachine machineA (machinePublicKeyFrom impostor) facts) Nothing
    unknown @?= Right (SessionRefused SessionUnknownKey)
    -- No secret reached a log.
    certificateLines <- certificateBody
    written <- readIORef secrets
    gatewayLines <- readIORef gateway.output
    daemonLines <- readIORef logs
    let logged = gatewayLines <> daemonLines <> [Text.pack enrollErr, Text.pack againErr]
    assertBool "the gateway's log was captured" (any ("machine.gateway.session.opened" `Text.isInfixOf`) gatewayLines)
    assertBool "the daemons' logs were captured" (any ("machine.daemon.session.opened" `Text.isInfixOf`) daemonLines)
    assertBool "codes, nonces, signatures, keys and certificate lines were collected" (length written >= 9 && length certificateLines >= 4)
    forM_ (written <> certificateLines) \secret ->
      assertBool ("a secret reached a log: " <> take 8 (Text.unpack secret)) (not (any (secret `Text.isInfixOf`) logged))

-- The policy --------------------------------------------------------------------

-- | Write an approvals file with a machine section and the given ceilings.
writeApprovals :: FilePath -> String -> IO ()
writeApprovals path ceilings = do
  schema <- makeAbsolute (".." </> ".." </> "schema" </> "LocalOperator.dhall")
  writeFile path ("let L = " <> schema <> " in L.Approvals::{ machine = Some L.Machine::{ containment = L.Containment.NoProcessTools, ceilings = " <> ceilings <> " } }\n")

policyReload :: DatabaseFixture -> IO ()
policyReload fixture = withShikigamiFreshDatabase fixture \connection -> withSystemTempDirectory "machines" \temporary -> do
  registry <- registryFor connection
  withGateway connection temporary 16 \gateway -> do
    (name, offerId, code) <- offer registry "reloading"
    let state = temporary </> "state"
        approvals = temporary </> "local-operator.dhall"
    daemon <- daemonEnvironment temporary gateway.target state
    (enrolled, out, _) <-
      readCreateProcessWithExitCode
        (proc "shikigami-machine" ["enroll", "--offer", Text.unpack (enrollmentOfferIdText offerId)]) {env = Just daemon}
        (Text.unpack (revealEnrollmentCode code) <> "\n")
    enrolled @?= ExitSuccess
    approve registry name =<< either (assertFailure . Text.unpack) pure (parseKeyFingerprint (Text.strip (Text.pack out)))
    -- With no running daemon there is nothing to reload.
    (alone, _, aloneErr) <- readCreateProcessWithExitCode (proc "shikigami-machine" ["reload"]) {env = Just daemon} ""
    alone @?= ExitFailure 3
    assertBool aloneErr ("no running daemon" `isInfixOf` aloneErr)
    -- A file without a machine section is refused before any session.
    schema <- makeAbsolute (".." </> ".." </> "schema" </> "LocalOperator.dhall")
    writeFile approvals ("let L = " <> schema <> " in L.Approvals.default\n")
    (bare, _, bareErr) <- readCreateProcessWithExitCode (proc "shikigami-machine" ["run"]) {env = Just daemon} ""
    bare @?= ExitFailure 2
    lines bareErr @?= ["shikigami-machine: the approvals file has no machine section; add one (docs/user/local-operator.md, \"Serving a machine\")"]
    writeApprovals approvals "L.Ceilings.default"
    withDaemon daemon \running -> do
      _ <- eventually 30 (connectedSession registry name)
      before <- eventually 15 (readRevision state)
      _ <- eventually 15 (findLine running "machine.policy.loaded")
      -- A changed ceiling is a new revision, reported by the daemon.
      writeApprovals approvals "L.Ceilings::{ concurrentCommands = 3 }"
      (reloaded, printed, _) <- readCreateProcessWithExitCode (proc "shikigami-machine" ["reload", "--json"]) {env = Just daemon} ""
      reloaded @?= ExitSuccess
      after <- eventually 15 (readRevision state)
      assertBool "the revision changed" (after /= before)
      Aeson.decodeStrict (Text.Encoding.encodeUtf8 (Text.pack printed)) @?= Just (object ["revision" .= after])
      _ <- eventually 15 (findLine running "machine.policy.reloaded")
      -- A broken file is refused and the revision stays.
      writeFile approvals "this is not dhall\n"
      (broken, _, _) <- readCreateProcessWithExitCode (proc "shikigami-machine" ["reload"]) {env = Just daemon} ""
      broken @?= ExitFailure 2
      readRevision state >>= (@?= Just after)
      logged <- readIORef running.output
      assertBool "no log line names the approvals file" (not (any (Text.pack approvals `Text.isInfixOf`) logged))
  where
    readRevision state = do
      read' <- try @IOException (readFile (state </> "policy-revision"))
      pure (either (const Nothing) (Just . Text.strip . Text.pack) read')

-- The ceiling -------------------------------------------------------------------

sessionCeiling :: DatabaseFixture -> IO ()
sessionCeiling fixture = withShikigamiFreshDatabase fixture \connection -> withSystemTempDirectory "machines" \temporary -> do
  registry <- registryFor connection
  withGateway connection temporary 1 \gateway -> do
    let target = gateway.target
    (_, machineOne, secretOne) <- approvedMachine registry "ceiling-one"
    (_, machineTwo, secretTwo) <- approvedMachine registry "ceiling-two"
    withGatewayConnection target \held -> do
      admitted <- authenticate held target.fingerprint secretOne (ReturningMachine machineOne (machinePublicKeyFrom secretOne) facts) Nothing
      case admitted of
        Right (Welcome _) -> pure ()
        other -> assertFailure ("expected a welcome, got " <> show other)
      refused <- withGatewayConnection target \c -> authenticate c target.fingerprint secretTwo (ReturningMachine machineTwo (machinePublicKeyFrom secretTwo) facts) Nothing
      refused @?= Right (SessionRefused NotAccepted)

-- | 'Welcome' carries the machine's pending fences. Until each is applied the
-- session takes nothing else: an unknown fence closes it and the fence stays
-- pending. A matching 'FenceApplied' records the fence, and the next
-- 'Welcome' no longer carries it.
pendingFencesFirst :: DatabaseFixture -> IO ()
pendingFencesFirst fixture = withShikigamiFreshDatabase fixture \connection -> withSystemTempDirectory "machines" \temporary -> do
  registry <- registryFor connection
  withGateway connection temporary 16 \gateway -> do
    let target = gateway.target
    (_, machine, secret) <- approvedMachine registry "fenced"
    transfer <- either (assertFailure . Text.unpack) pure (parseOperationId "transfer-fenced")
    stranger <- either (assertFailure . Text.unpack) pure (parseOperationId "transfer-unknown")
    below <- either (assertFailure . Text.unpack) pure (parseRevision 2)
    let fence = FenceEnvelope {workspace = WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "fenced-workspace"), fencedBelow = below, transfer}
        unknown = FenceEnvelope {workspace = fence.workspace, fencedBelow = below, transfer = stranger}
        hello = ReturningMachine machine (machinePublicKeyFrom secret) facts
        welcomed c =
          authenticate c target.fingerprint secret hello Nothing >>= \case
            Right (Welcome frame) -> pure frame
            other -> assertFailure ("expected a welcome, got " <> show other)
        -- Read until the gateway closes the connection.
        closed c = do
          ended <- timeout (15 * 1000000) (let loop = try @SomeException (receiveFrame Authenticated c) >>= either (const (pure ())) (either (const (pure ())) (const loop)) in loop)
          ended @?= Just ()
    now <- getCurrentTime
    stored registry (recordPendingFenceTx machine fence now)
    broken <- withGatewayConnection target \c -> do
      frame <- welcomed c
      frame.fences @?= [fence]
      sendFrame Authenticated c (FenceApplied unknown)
      closed c
      pure frame.session
    _ <- eventually 15 (closeReason registry broken)
    closeReason registry broken >>= (@?= Just ClosedByDaemon)
    stored registry (pendingFencesTx machine) >>= (@?= [fence])
    withGatewayConnection target \c -> do
      frame <- welcomed c
      frame.fences @?= [fence]
      sendFrame Authenticated c (FenceApplied fence)
      eventually 15 (stored registry (pendingFencesTx machine) >>= \pending -> pure (if null pending then Just () else Nothing))
    withGatewayConnection target \c -> do
      frame <- welcomed c
      frame.fences @?= []

-- | Warp closes a connection with no activity for 30 to 60 seconds. A
-- session whose heartbeat is longer than that, quiet until its first
-- heartbeat, must still be open to receive and answer it.
longSession :: DatabaseFixture -> IO ()
longSession fixture = withShikigamiFreshDatabase fixture \connection -> withSystemTempDirectory "machines" \temporary -> do
  registry <- registryFor connection
  withGatewayEvery 70 connection temporary 4 \gateway -> do
    let target = gateway.target
    (name, machine, secret) <- approvedMachine registry "long-session"
    withGatewayConnection target \held -> do
      session <-
        authenticate held target.fingerprint secret (ReturningMachine machine (machinePublicKeyFrom secret) facts) Nothing >>= \case
          Right (Welcome welcome) -> pure welcome.session
          other -> assertFailure ("expected a welcome, got " <> show other)
      receiveFrame Authenticated held >>= \case
        Right (Heartbeat sequence') -> sendFrame Authenticated held (Heartbeat sequence')
        other -> assertFailure ("expected a heartbeat, got " <> show other)
      connectedSession registry name >>= (@?= Just session)

-- Processes ---------------------------------------------------------------------

data Gateway = Gateway {target :: !GatewayTarget, output :: !(IORef [Text])}

data Daemon = Daemon {handle :: !ProcessHandle, output :: !(IORef [Text])}

-- | Only what the processes need: the search path that holds the built
-- executables, and nothing else from the developer's shell, so none of
-- 'roleForbiddenEnvironment' reaches the daemon.
baseEnvironment :: FilePath -> IO [(String, String)]
baseEnvironment temporary = do
  inherited <- getEnvironment
  pure ([("HOME", temporary), ("LANG", "C.UTF-8")] <> maybe [] (\path -> [("PATH", path)]) (lookup "PATH" inherited))

-- | The daemon's environment, with an approvals file at
-- @<temporary>/local-operator.dhall@ that hosts nothing and runs no process
-- tools; it is written unless it exists.
daemonEnvironment :: FilePath -> GatewayTarget -> FilePath -> IO [(String, String)]
daemonEnvironment temporary target state = do
  base <- baseEnvironment temporary
  let approvals = temporary </> "local-operator.dhall"
  exists <- doesFileExist approvals
  when (not exists) (writeApprovals approvals "L.Ceilings.default")
  pure $
    base
      <> [ ( "SHIKIGAMI_MACHINES_DAEMON",
             encodeString
               ( object
                   [ "stateDirectory" .= state,
                     "approvals" .= approvals,
                     "gatewayHost" .= target.host,
                     "gatewayPort" .= target.port,
                     "gatewayFingerprint" .= target.fingerprint
                   ]
               )
           )
         ]

withGateway :: Text -> FilePath -> Int -> (Gateway -> IO a) -> IO a
withGateway = withGatewayEvery 5

-- | A gateway that sends a heartbeat every so many seconds.
withGatewayEvery :: Int -> Text -> FilePath -> Int -> (Gateway -> IO a) -> IO a
withGatewayEvery heartbeat connection temporary sessions use = do
  port <- freePort
  health <- freePort
  certificate <- makeAbsolute ("test" </> "fixtures" </> "gateway.crt")
  key <- makeAbsolute ("test" </> "fixtures" </> "gateway.key")
  pin <- fixturePin
  let settings = object ["bind" .= ("127.0.0.1" :: Text), "port" .= port, "certificate" .= certificate, "privateKey" .= key, "heartbeatSeconds" .= heartbeat, "maxSessions" .= sessions]
  base <- baseEnvironment temporary
  let environment =
        base
          <> [ ("PG_CONNECTION_STRING", Text.unpack connection),
               ("SHIKIGAMI_MACHINES_GATEWAY", encodeString settings),
               ("SHIKIGAMI_HEALTH_PORT", show health),
               ("SHIKIGAMI_HTTP_HOST", "127.0.0.1")
             ]
  bracket (spawn "shikigami-machine-gateway" [] environment) halt \(handle, output) -> do
    _ <- eventually 60 (listening port handle)
    use Gateway {target = GatewayTarget {host = "127.0.0.1", port, fingerprint = pin}, output}

withDaemon :: [(String, String)] -> (Daemon -> IO a) -> IO a
withDaemon environment use =
  bracket (spawn "shikigami-machine" ["run"] environment) halt \(handle, output) -> use Daemon {handle, output}

spawn :: FilePath -> [String] -> [(String, String)] -> IO (ProcessHandle, IORef [Text])
spawn executable arguments environment = do
  (_, _, Just err, handle) <- createProcess (proc executable arguments) {env = Just environment, std_in = NoStream, std_out = NoStream, std_err = CreatePipe}
  output <- newIORef []
  _ <- forkIO (drain err output)
  pure (handle, output)

drain :: Handle -> IORef [Text] -> IO ()
drain source sink = do
  _ <- try @IOException (forever (hGetLine source >>= \line -> modifyIORef' sink (<> [Text.pack line])))
  hClose source

halt :: (ProcessHandle, IORef [Text]) -> IO ()
halt (handle, _) = terminateProcess handle >> void (waitForProcess handle)

stop :: Daemon -> IO ()
stop daemon = terminateProcess daemon.handle >> void (waitForProcess daemon.handle)

-- | The process is still running and its port accepts a connection.
listening :: Int -> ProcessHandle -> IO (Maybe ())
listening port handle = do
  exited <- getProcessExitCode handle
  case exited of
    Just code -> assertFailure ("the gateway exited with " <> show code)
    Nothing -> do
      let address = Socket.SockAddrInet (fromIntegral port) (Socket.tupleToHostAddress (127, 0, 0, 1))
      connected <- try @IOException (bracket (Socket.socket Socket.AF_INET Socket.Stream 0) Socket.close (`Socket.connect` address))
      pure (either (const Nothing) Just connected)

freePort :: IO Int
freePort = bracket (Socket.socket Socket.AF_INET Socket.Stream 0) Socket.close \socket -> do
  Socket.bind socket (Socket.SockAddrInet 0 (Socket.tupleToHostAddress (127, 0, 0, 1)))
  fromIntegral <$> Socket.socketPort socket

findLine :: Daemon -> Text -> IO (Maybe Text)
findLine daemon needle = do
  lines' <- readIORef daemon.output
  pure (case filter (needle `Text.isInfixOf`) lines' of found : _ -> Just found; [] -> Nothing)

collect :: IORef [Text] -> Daemon -> IO ()
collect sink daemon = readIORef daemon.output >>= \lines' -> modifyIORef' sink (<> lines')

-- The registry ------------------------------------------------------------------

registryFor :: Text -> IO AppEnv
registryFor connection = do
  tracer <- noopTracer
  pure (AppEnv (defaultConnectionSettings connection) tracer Nothing Nothing)

stored :: (Show e) => AppEnv -> Transaction (Either e a) -> IO a
stored env transaction =
  runAppIO env (runTransaction transaction) >>= \case
    Right (Right value) -> pure value
    Right (Left err) -> assertFailure ("the store refused: " <> show err)
    Left err -> assertFailure ("the store failed: " <> show err)

offer :: AppEnv -> Text -> IO (MachineName, EnrollmentOfferId, EnrollmentCode)
offer env raw = do
  name <- either (assertFailure . show) pure (parseMachineName raw)
  machine <- newMachineId
  offered <- newEnrollmentOfferId
  code <- generateEnrollmentCode
  now <- getCurrentTime
  _ <- stored env (offerEnrollmentTx machine offered name (enrollmentCodeDigest code) now (addUTCTime 900 now))
  pure (name, offered, code)

approve :: AppEnv -> MachineName -> KeyFingerprint -> IO ()
approve env name fingerprint = do
  operator <- either (assertFailure . show) pure (parseOperatorLabel "operator")
  now <- getCurrentTime
  void (stored env (approveMachineTx name fingerprint operator now))

revoke :: AppEnv -> MachineName -> IO ()
revoke env name = getCurrentTime >>= void . stored env . revokeMachineTx name

-- | Offered, claimed with a fresh key, and approved.
approvedMachine :: AppEnv -> Text -> IO (MachineName, MachineId, Ed25519.SecretKey)
approvedMachine env raw = do
  (name, offered, code) <- offer env raw
  secret <- Ed25519.generateSecretKey
  now <- getCurrentTime
  record <- stored env (claimEnrollmentTx offered (enrollmentCodeDigest code) (machinePublicKeyFrom secret) facts now)
  approve env name (keyFingerprint (machinePublicKeyFrom secret))
  pure (name, record.machine, secret)

inspect :: AppEnv -> MachineName -> IO (MachineRecord, ConnectionState)
inspect env name = stored env (inspectMachineTx name) >>= maybe (assertFailure "no such machine") pure

connectedSession :: AppEnv -> MachineName -> IO (Maybe MachineSessionId)
connectedSession env name =
  snd <$> inspect env name >>= \case
    Connected _ session -> pure (Just session)
    _ -> pure Nothing

closeReason :: AppEnv -> MachineSessionId -> IO (Maybe SessionCloseReason)
closeReason env session = stored env (sessionIsOpenTx session)

page :: AppEnv -> IO Lazy.ByteString
page env = Aeson.encode . map fst <$> stored env (inspectMachinePageTx Nothing)

-- Frames and secrets ------------------------------------------------------------

facts :: MachineFacts
facts = MachineFacts {platform = DarwinPlatform, containment = NoProcessProfile, policy = Nothing}

expectChallenge :: WS.Connection -> IO SessionNonce
expectChallenge connection =
  receiveFrame BeforeAuthentication connection >>= \case
    Right (Challenge nonce) -> pure nonce
    other -> assertFailure ("expected a challenge, got " <> show other)

fixturePin :: IO CertificateFingerprint
fixturePin = do
  path <- makeAbsolute ("test" </> "fixtures" </> "gateway.crt")
  readSignedObject path >>= \case
    (leaf :: SignedCertificate) : _ -> pure (certificateFingerprint (encodeSignedObject leaf))
    [] -> assertFailure "the fixture certificate is missing"

-- | The base64 lines of the certificate and key files.
certificateBody :: IO [Text]
certificateBody = do
  files <- traverse (\name -> makeAbsolute ("test" </> "fixtures" </> name) >>= readFile) ["gateway.crt", "gateway.key"]
  pure [Text.pack line | file <- files, line <- lines file, not ("-----" `isInfixOf` line), length line > 16]

remember :: IORef [Text] -> [Text] -> IO ()
remember sink secrets = modifyIORef' sink (<> secrets)

nonceTexts :: SessionNonce -> [Text]
nonceTexts nonce = [encode64 (sessionNonceBytes nonce)]

-- | The signature as the proof frame carried it.
signatureOf :: ByteString -> [Text]
signatureOf bytes = case Aeson.decodeStrict bytes of
  Just (Object frame)
    | Just (Object body) <- KeyMap.lookup "body" frame,
      Just (String signature) <- KeyMap.lookup "signature" body ->
        [signature]
  _ -> []

publicKeyText :: MachinePublicKey -> Text
publicKeyText key = case Aeson.toJSON key of
  String text -> text
  _ -> ""

secretText :: Ed25519.SecretKey -> Text
secretText secret = encode64 (ByteArray.convert secret)

encode64 :: ByteString -> Text
encode64 = Text.Encoding.decodeUtf8 . Base64.encode

encodeString :: Value -> String
encodeString = Text.unpack . Text.Encoding.decodeUtf8 . Lazy.toStrict . Aeson.encode

-- Time --------------------------------------------------------------------------

-- | Poll every 100 milliseconds for up to the given seconds.
eventually :: Int -> IO (Maybe a) -> IO a
eventually seconds probe = go (seconds * 10)
  where
    go remaining = do
      found <- probe
      case found of
        Just value -> pure value
        Nothing
          | remaining <= 0 -> assertFailure ("timed out after " <> show seconds <> " seconds")
          | otherwise -> threadDelay 100000 >> go (remaining - 1)

waitUntil :: UTCTime -> IO ()
waitUntil moment = do
  now <- getCurrentTime
  let remaining = diffUTCTime moment now
  when (remaining > 0) (threadDelay (ceilingMicroseconds remaining))
  where
    ceilingMicroseconds seconds = ceiling (realToFrac seconds * 1000000 :: Double)
