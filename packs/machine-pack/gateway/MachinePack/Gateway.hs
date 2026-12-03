-- | The machine gateway (plan 119, Milestone 3): the central process enrolled
-- machines connect to.
--
-- It serves one WebSocket route over TLS. Each connection proves possession
-- of a machine key over a fresh challenge before the registry is consulted
-- (ADR 0137), then holds one heartbeating session until the daemon leaves, a
-- newer session supersedes it, the machine is revoked, or the gateway stops.
-- Logs never carry key bytes, nonces, signatures, codes, code digests or
-- certificate material.
module MachinePack.Gateway
  ( machineGatewayRoleInfo,
    runGateway,
    GatewayHooks (..),
    noGatewayHooks,
    GatewayExtension,
    noGatewayExtension,
    machineRoute,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (race, race_)
import Control.Concurrent.MVar (newMVar, withMVar)
import Control.Concurrent.STM (TVar, atomically, modifyTVar', newTVarIO, readTVar, readTVarIO, writeTVar)
import Control.Exception (SomeException, finally, try)
import Control.Monad (forM_, forever, unless, void, when)
import Crypto.Random (getRandomBytes)
import Data.Aeson ((.=))
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (atomicModifyIORef', newIORef, readIORef, writeIORef)
import Data.Map.Strict qualified as Map
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (getCurrentTime)
import Data.X509 (SignedCertificate, encodeSignedObject)
import Data.X509.File (readSignedObject)
import Hasql.Transaction (Transaction)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Transaction (runTransaction)
import MachinePack.Bounds (frameBytes, handshakeSeconds)
import MachinePack.Metrics (SessionTransition (..), countSession)
import MachinePack.Protocol
import MachinePack.Setting (GatewaySettings (..), gatewaySettingsFrom)
import MachinePack.Store
import MachinePack.Types
import Network.HTTP.Types (status404)
import Network.Wai (responseLBS)
import Network.Wai.Handler.Warp qualified as Warp
import Network.Wai.Handler.WarpTLS (runTLS, tlsSettings)
import Network.Wai.Handler.WebSockets (websocketsOr)
import Network.WebSockets qualified as WS
import Options.Applicative (Parser)
import Settei.Source (Source)
import Shikigami.App (AppEnv (..), runAppIO)
import Shikigami.App.Config (AppConfig, Role (MachineGatewayRole))
import Shikigami.App.Config qualified as Config
import Shikigami.App.Config.Load (requireDatabaseUrl, withConfigOptions)
import Shikigami.App.Role (RoleInfo (..))
import Shikigami.Flow.Pack (FlowPack (..), PackMetrics (..))
import Shikigami.Health.Worker (newHeartbeatsWithStaleness, serveProbesWith)
import Shikigami.Inspection.Store (withObservedStore)
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Runtime (registerRuntimeCatalog, runtimeConnectionSettings)
import Shikigami.Telemetry (withRunTelemetry)
import Shikigami.Telemetry.Metrics (recordPackEvent)
import System.Exit (ExitCode (..), exitWith)
import System.IO (hPutStrLn, stderr)
import System.Posix.Unistd (SystemID (..), getSystemID)
import System.Timeout (timeout)

-- | What later plans attach to a session. Plan 122 fills it.
data GatewayHooks = GatewayHooks
  { -- | Sent in 'Welcome'.
    pendingFences :: !(MachineId -> IO [FenceEnvelope]),
    -- | @Just@ the command to acknowledge.
    onReceipt :: !(MachineId -> MachineSessionId -> ReceiptEnvelope -> IO (Maybe MachineCommandId)),
    -- | A fence of 'Welcome' the machine applied, before any other frame.
    onFenceApplied :: !(MachineId -> MachineSessionId -> FenceEnvelope -> IO ()),
    -- | After 'FenceApplied' for every 'Welcome' fence, with the session's
    -- sender. Plan 122 starts command delivery here.
    onSessionStarted :: !(MachineId -> MachineSessionId -> (MachineFrame -> IO ()) -> IO ())
  }

-- | No fences, never acknowledges, ignores receipts, delivers nothing.
noGatewayHooks :: GatewayHooks
noGatewayHooks =
  GatewayHooks
    { pendingFences = const (pure []),
      onReceipt = \_ _ _ -> pure Nothing,
      onFenceApplied = \_ _ _ -> pure (),
      onSessionStarted = \_ _ _ -> pure ()
    }

-- | What a later plan adds to a gateway once its store is open: the session
-- hooks, and work that runs beside the sessions for as long as they are
-- served. The relay (plan 122) is one.
type GatewayExtension = Log.Logger -> AppEnv -> AppConfig -> PackMetrics -> IO (GatewayHooks, IO ())

noGatewayExtension :: GatewayExtension
noGatewayExtension _ _ _ _ = pure (noGatewayHooks, pure ())

-- | The one WebSocket path the gateway serves.
machineRoute :: ByteString
machineRoute = "/machines/v1"

machineGatewayRoleInfo :: GatewayExtension -> [FlowPack] -> RoleInfo
machineGatewayRoleInfo extension packs =
  RoleInfo
    { binaryName = "shikigami-machine-gateway",
      role = MachineGatewayRole,
      packSettings = concatMap (.settings) packs,
      parserInfo =
        withConfigOptions
          "shikigami-machine-gateway"
          "Hold the authenticated sessions of enrolled machines over TLS"
          (pure (runGateway extension))
          (pure [] :: Parser [Source])
    }

-- | Serve until stopped. Every open session is closed with
-- 'ClosedGatewayStopping' on the way out. The extension's background work
-- runs beside the sessions; if it ends, the gateway stops.
runGateway :: GatewayExtension -> AppConfig -> IO ()
runGateway extension config = do
  logger <- Log.newStderrLogger Log.Info
  settings <- case gatewaySettingsFrom config.packSettings of
    Just found -> pure found
    Nothing -> refuse "shikigami-machine-gateway: machines.gateway is required"
  connection <- Config.revealSecretText <$> requireDatabaseUrl "shikigami-machine-gateway" config
  verifyShikigamiMigrations connection
  fingerprint <- certificatePin settings.certificate
  host <- Text.pack . (.nodeName) <$> getSystemID
  instance' <- gatewayInstance host <$> newMachineSessionId
  withRunTelemetry "shikigami.machine-gateway" \tracer keiroMetrics shikigamiMetrics -> do
    -- The pack's counters, on the kernel's pack instrument (plan 123).
    let metrics = PackMetrics (recordPackEvent shikigamiMetrics "machines")
    let connectionSettings = runtimeConnectionSettings logger keiroMetrics connection
    withObservedStore tracer connectionSettings \kiroku _ -> do
      registerRuntimeCatalog kiroku
      let env = AppEnv connectionSettings tracer Nothing (Just kiroku)
      (hooks, background) <- extension logger env config metrics
      state <- newGatewayState
      registry <- newHeartbeatsWithStaleness []
      Log.logInfo logger "machine.gateway.started" ["port" .= settings.port, "instance" .= gatewayInstanceText instance']
      let serve = do
            let warp = Warp.setHost (fromString (Text.unpack settings.bind)) (Warp.setPort settings.port Warp.defaultSettings)
                options = WS.defaultConnectionOptions {WS.connectionMessageDataSizeLimit = WS.SizeLimit (fromIntegral frameBytes), WS.connectionFramePayloadSizeLimit = WS.SizeLimit (fromIntegral frameBytes)}
                application request = websocketsOr options (sessionApp logger metrics env hooks settings fingerprint instance' state (Warp.pauseTimeout request)) (\_ respond -> respond (responseLBS status404 [] "")) request
            runTLS (tlsSettings settings.certificate settings.privateKey) warp application
      serveProbesWith logger config.httpHost (Config.healthPortFor MachineGatewayRole config) kiroku.pool registry (race_ serve background)
        `finally` stopSessions logger env state

-- | The SHA-256 of the leaf certificate's DER bytes.
certificatePin :: FilePath -> IO CertificateFingerprint
certificatePin path = do
  read' <- try @SomeException (readSignedObject path)
  case read' of
    Right (leaf : _) -> pure (certificateFingerprint (encodeSignedObject (leaf :: SignedCertificate)))
    _ -> refuse "shikigami-machine-gateway: the certificate file holds no certificate"

-- Connection state -----------------------------------------------------------------

data GatewayState = GatewayState
  { connections :: !(TVar Int),
    stopping :: !(TVar Bool),
    open :: !(TVar (Map.Map MachineSessionId ()))
  }

newGatewayState :: IO GatewayState
newGatewayState = GatewayState <$> newTVarIO 0 <*> newTVarIO False <*> newTVarIO Map.empty

stopSessions :: Log.Logger -> AppEnv -> GatewayState -> IO ()
stopSessions logger env state = do
  sessions <- atomically do
    writeTVar state.stopping True
    Map.keys <$> readTVar state.open
  now <- getCurrentTime
  forM_ sessions \session -> void (store env (recordSessionClosedTx session ClosedGatewayStopping now))
  Log.logInfo logger "machine.gateway.stopped" ["closed" .= length sessions]

-- One connection -------------------------------------------------------------------

-- | One upgraded connection. @pauseIdle@ stops Warp's idle timeout, which
-- closes a connection quiet for 30 seconds and so would end every session
-- whose heartbeat interval is not shorter. It is called once the session is
-- authenticated; from then two unanswered heartbeats end it. Before that,
-- Warp's timeout and 'handshakeSeconds' both apply.
sessionApp :: Log.Logger -> PackMetrics -> AppEnv -> GatewayHooks -> GatewaySettings -> CertificateFingerprint -> GatewayInstance -> GatewayState -> IO () -> WS.ServerApp
sessionApp logger metrics env hooks settings fingerprint instance' state pauseIdle pending
  | WS.requestPath (WS.pendingRequest pending) /= machineRoute = WS.rejectRequest pending "unknown path"
  | otherwise = do
      admitted <- atomically do
        count <- readTVar state.connections
        if count >= settings.maxSessions
          then pure False
          else writeTVar state.connections (count + 1) >> pure True
      connection <- WS.acceptRequest pending
      if not admitted
        then refuseConnection logger metrics connection NotAccepted "capacity"
        else (handshake logger metrics env hooks settings fingerprint instance' state pauseIdle connection) `finally` atomically (modifyTVar' state.connections (subtract 1))

handshake :: Log.Logger -> PackMetrics -> AppEnv -> GatewayHooks -> GatewaySettings -> CertificateFingerprint -> GatewayInstance -> GatewayState -> IO () -> WS.Connection -> IO ()
handshake logger metrics env hooks settings fingerprint instance' state pauseIdle connection = do
  hello <- receiveWithin BeforeAuthentication
  case hello of
    Just (Hello frame) -> do
      nonce <- sessionNonceFrom <$> getRandomBytes 32
      case nonce of
        Left _ -> refuseConnection logger metrics connection NotAccepted "nonce"
        Right challenge -> do
          send connection BeforeAuthentication (Challenge challenge)
          proof <- receiveWithin BeforeAuthentication
          case proof of
            Just (Proof ProofFrame {signature, code})
              | verifyMachineSignature (presentedKey frame) (sessionMessage challenge (subjectOf frame) fingerprint) signature ->
                  admit frame code
            _ -> refuseConnection logger metrics connection NotAccepted "proof"
    _ -> refuseConnection logger metrics connection NotAccepted "hello"
  where
    receiveWithin phase = do
      received <- timeout (handshakeSeconds * 1000000) (try @SomeException (WS.receiveData connection))
      pure case received of
        Just (Right bytes) -> either (const Nothing) Just (decodeFrame phase (Lazy.toStrict bytes))
        _ -> Nothing
    presentedKey = \case
      ReturningMachine _ key _ -> key
      EnrollingMachine _ key _ -> key
    subjectOf = \case
      ReturningMachine machine _ _ -> SubjectMachine machine
      EnrollingMachine offer _ _ -> SubjectOffer offer
    admit frame code = case frame of
      EnrollingMachine offer key facts -> case code of
        Nothing -> refuseConnection logger metrics connection NotAccepted "enrollment-without-code"
        Just enrollment -> do
          now <- getCurrentTime
          claimed <- store env (claimEnrollmentTx offer (enrollmentCodeDigest enrollment) key facts now)
          case claimed of
            Right record -> do
              Log.logInfo logger "machine.gateway.enrollment.claimed" ["machine" .= record.name]
              refuseConnection logger metrics connection (SessionPendingApproval record.machine) "pending-approval"
            Left _ -> refuseConnection logger metrics connection NotAccepted "enrollment"
      ReturningMachine machine key facts -> do
        session <- newMachineSessionId
        now <- getCurrentTime
        admission <- store env (recordSessionOpenedTx session machine key facts instance' now)
        case admission of
          Right (SessionOpened opened superseded) -> do
            Log.logInfo logger "machine.gateway.session.opened" ["machine" .= machine, "session" .= opened, "superseded" .= superseded]
            countSession metrics OpenedSession
            pauseIdle
            serveSession logger metrics env hooks settings state connection machine opened
          Right SessionKeyUnknown -> refuseConnection logger metrics connection SessionUnknownKey "unknown-key"
          Right (SessionAwaiting id') -> refuseConnection logger metrics connection (SessionPendingApproval id') "pending-approval"
          Right SessionOfRevokedMachine -> refuseConnection logger metrics connection SessionRevoked "revoked"
          Left _ -> refuseConnection logger metrics connection NotAccepted "registry"

-- | The authenticated session: heartbeats, receipts and fences, until a close.
serveSession :: Log.Logger -> PackMetrics -> AppEnv -> GatewayHooks -> GatewaySettings -> GatewayState -> WS.Connection -> MachineId -> MachineSessionId -> IO ()
serveSession logger metrics env hooks settings state connection machine session = do
  atomically (modifyTVar' state.open (Map.insert session ()))
  lock <- newMVar ()
  reason <- newIORef ClosedByDaemon
  sent <- newIORef (0 :: Integer)
  answered <- newIORef (0 :: Integer)
  fences <- hooks.pendingFences machine
  -- Until every fence of 'Welcome' is applied, the session answers nothing
  -- else: no command is sent and no receipt is handled.
  awaiting <- newIORef fences
  let deliver frame = withMVar lock \_ -> send connection Authenticated frame
      interval = heartbeatSecondsNumber settings.heartbeatSeconds
  withMVar lock \_ -> send connection Authenticated (Welcome WelcomeFrame {session, machine, heartbeatSeconds = settings.heartbeatSeconds, fences})
  when (null fences) (hooks.onSessionStarted machine session deliver)
  let heartbeats = forever do
        threadDelay (interval * 1000000)
        open <- store env (sessionIsOpenTx session)
        case open of
          Right (Just ClosedRevoked) -> closeWith reason ClosedRevoked (SessionRefused SessionRevoked)
          Right (Just ClosedSuperseded) -> closeWith reason ClosedSuperseded (SessionRefused SessionSuperseded)
          Right (Just other) -> closeWith reason other (SessionRefused NotAccepted)
          _ -> pure ()
        outstanding <- (-) <$> readIORef sent <*> readIORef answered
        when (outstanding >= 2) do
          Log.logWarn logger "machine.gateway.session.heartbeat-missed" ["machine" .= machine, "session" .= session]
          writeIORef reason ClosedHeartbeatMissed
          ioError (userError "heartbeat missed")
        n <- atomicModifyIORef' sent (\current -> (current + 1, current + 1))
        deliver (Heartbeat (HeartbeatSequence (fromIntegral n)))
      receiving = forever do
        bytes <- WS.receiveData connection
        case decodeFrame Authenticated (Lazy.toStrict bytes) of
          Right (Heartbeat (HeartbeatSequence n)) -> atomicModifyIORef' answered (\current -> (max current (fromIntegral n), ()))
          Right (Receipt envelope) -> do
            pending <- readIORef awaiting
            unless (null pending) (violation "machine.gateway.session.receipt-before-fences")
            acknowledged <- hooks.onReceipt machine session envelope
            forM_ acknowledged (deliver . Ack)
          Right (FenceApplied fence) -> do
            pending <- readIORef awaiting
            if fence `elem` pending
              then do
                hooks.onFenceApplied machine session fence
                let remaining = filter (/= fence) pending
                writeIORef awaiting remaining
                when (null remaining) (hooks.onSessionStarted machine session deliver)
              else do
                -- A fence recorded during the session, which the relay sent
                -- as it was recorded; it is still pending for this machine.
                live <- hooks.pendingFences machine
                unless (null pending && fence `elem` live) (violation "machine.gateway.session.unexpected-fence")
                hooks.onFenceApplied machine session fence
          _ -> do
            writeIORef reason ClosedByDaemon
            ioError (userError "unexpected frame")
      violation event = do
        Log.logWarn logger event ["machine" .= machine, "session" .= session]
        writeIORef reason ClosedByDaemon
        ioError (userError "the machine broke the session's order")
      closeWith ref closeReason frame = do
        writeIORef ref closeReason
        _ <- try @SomeException (deliver frame)
        _ <- try @SomeException (WS.sendClose connection ("closed" :: Text))
        ioError (userError "session closed")
  outcome <- try @SomeException (race heartbeats receiving)
  stoppingNow <- readTVarIO state.stopping
  final <- if stoppingNow then pure ClosedGatewayStopping else readIORef reason
  now <- getCurrentTime
  _ <- store env (recordSessionClosedTx session final now)
  countSession metrics (ClosedSession final)
  atomically (modifyTVar' state.open (Map.delete session))
  Log.logInfo logger "machine.gateway.session.closed" ["machine" .= machine, "session" .= session, "reason" .= sessionCloseReasonText final, "clean" .= either (const False) (const True) outcome]

refuseConnection :: Log.Logger -> PackMetrics -> WS.Connection -> SessionRefusal -> Text -> IO ()
refuseConnection logger metrics connection refusal class' = do
  Log.logInfo logger "machine.gateway.session.refused" ["class" .= class']
  countSession metrics RefusedSession
  _ <- try @SomeException (send connection BeforeAuthentication (SessionRefused refusal))
  _ <- try @SomeException (WS.sendClose connection ("refused" :: Text))
  pure ()

send :: WS.Connection -> FramePhase -> MachineFrame -> IO ()
send connection phase frame = case encodeFrame phase frame of
  Right bytes -> WS.sendTextData connection bytes
  Left err -> ioError (userError ("unencodable frame: " <> show err))

store :: AppEnv -> Transaction (Either MachineStoreError a) -> IO (Either MachineStoreError a)
store env transaction = do
  result <- runAppIO env (runTransaction transaction)
  pure case result of
    Left err -> Left (MachineCorrupt ("store unavailable: " <> Text.pack (show err)))
    Right value -> value

refuse :: Text -> IO a
refuse message = hPutStrLn stderr (Text.unpack message) >> exitWith (ExitFailure 4)
