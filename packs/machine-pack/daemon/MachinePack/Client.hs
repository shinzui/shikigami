-- | The daemon's side of a gateway session (plan 119, Milestone 3).
--
-- A session is one TLS connection whose server certificate must hash to the
-- pinned fingerprint (no certificate authority or host name is consulted;
-- the pin replaces both), one WebSocket on 'gatewayRoute' over it, and the
-- challenge-response of ADR 0137. 'MachineClient' runs sessions back to back,
-- backing off between them, until the gateway answers that the machine is
-- revoked or its key unknown.
module MachinePack.Client
  ( -- * Running sessions
    MachineSessionHandler (..),
    MachineClient (sendReceipt, sessions),
    SessionStop (..),
    ClientSettings (..),
    newMachineClient,
    endSession,
    refusingHandler,

    -- * One connection
    GatewayTarget (..),
    gatewayRoute,
    withGatewayConnection,
    sendFrame,
    receiveFrame,
    authenticate,
    enrollMachine,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (race)
import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Concurrent.STM
  ( TBQueue,
    TVar,
    atomically,
    newTBQueueIO,
    newTVarIO,
    peekTBQueue,
    readTBQueue,
    readTVarIO,
    writeTBQueue,
    writeTVar,
  )
import Control.Exception (Exception (..), SomeAsyncException, SomeException, bracket, finally, throwIO, try)
import Control.Monad (forM_, forever, void)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson ((.=))
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (getCurrentTime)
import Data.X509 (CertificateChain (..), encodeSignedObject)
import Data.X509.Validation (FailedReason (..))
import MachinePack.Bounds (backoffSecondsRange, frameBytes, handshakeSeconds, receiptQueueDepth)
import MachinePack.Protocol
import MachinePack.Types
import Network.Socket qualified as Socket
import Network.TLS qualified as TLS
import Network.WebSockets qualified as WS
import Network.WebSockets.Stream qualified as Stream
import Shikigami.Log qualified as Log
import System.Random (randomRIO)
import System.Timeout (timeout)

-- | What the daemon does with a session's traffic. Callbacks run on the
-- receive loop: they record and enqueue, and never wait on the gateway.
data MachineSessionHandler = MachineSessionHandler
  { -- | After the 'Welcome' fences are applied. Plan 121 resends its
    -- unacknowledged receipts here.
    onSessionOpened :: !(MachineSessionId -> IO ()),
    onCommand :: !(CommandEnvelope -> IO ()),
    onFence :: !(FenceEnvelope -> IO ()),
    onAck :: !(MachineCommandId -> IO ())
  }

-- | Why 'sessions' returned. An interruption is an exception instead.
data SessionStop = StoppedRevoked | StoppedUnknownKey
  deriving stock (Eq, Show)

data MachineClient = MachineClient
  { -- | Enqueue a receipt; blocks only while 'receiptQueueDepth' receipts wait.
    sendReceipt :: !(ReceiptEnvelope -> IO ()),
    -- | Run sessions until revoked or unknown; an interruption propagates.
    sessions :: !(IO SessionStop),
    closeCurrent :: !(TVar (Maybe (IO ())))
  }

-- | Where the gateway is and the certificate it must present.
data GatewayTarget = GatewayTarget {host :: !Text, port :: !Int, fingerprint :: !CertificateFingerprint}

data ClientSettings = ClientSettings
  { target :: !GatewayTarget,
    secret :: !Ed25519.SecretKey,
    machine :: !MachineId,
    -- | Read at every 'Hello', so a reloaded policy revision reaches the
    -- next session.
    facts :: !(IO MachineFacts),
    logger :: !Log.Logger,
    -- | Told when a session opens and when it closes; the daemon records it
    -- for @shikigami-machine status@ (plan 123).
    connection :: !(ConnectionState -> IO ())
  }

-- | The one WebSocket path the gateway serves.
gatewayRoute :: String
gatewayRoute = "/machines/v1"

-- | A client that hands each session's traffic to the handler built from it.
newMachineClient :: ClientSettings -> (MachineClient -> MachineSessionHandler) -> IO MachineClient
newMachineClient settings handlerFor = do
  queue <- newTBQueueIO (fromIntegral receiptQueueDepth)
  closeCurrent <- newTVarIO Nothing
  let client =
        MachineClient
          { sendReceipt = atomically . writeTBQueue queue,
            sessions = runSessions settings (handlerFor client) queue closeCurrent,
            closeCurrent
          }
  pure client

-- | Close the current session, if any, with a normal WebSocket close.
-- 'sessions' reconnects after the initial backoff with a fresh 'Hello'.
endSession :: MachineClient -> IO ()
endSession client = readTVarIO client.closeCurrent >>= sequence_

-- | Opens nothing, and answers every command with 'MalformedCommand'.
refusingHandler :: MachineClient -> MachineSessionHandler
refusingHandler client =
  MachineSessionHandler
    { onSessionOpened = const (pure ()),
      onCommand = \envelope ->
        client.sendReceipt
          ReceiptEnvelope {commandId = envelope.commandId, binding = envelope.binding, outcome = RefusedByMachine MalformedCommand},
      onFence = const (pure ()),
      onAck = const (pure ())
    }

-- Sessions -----------------------------------------------------------------------

data SessionEnd = EndedRefused !SessionRefusal | EndedAfterWelcome | EndedBeforeWelcome !Text

runSessions :: ClientSettings -> MachineSessionHandler -> TBQueue ReceiptEnvelope -> TVar (Maybe (IO ())) -> IO SessionStop
runSessions settings handler queue closeCurrent = loop initial
  where
    (initial, ceiling') = backoffSecondsRange
    loop backoff = do
      ended <- either (EndedBeforeWelcome . Text.pack . displayException) id <$> trySync (oneSession settings handler queue closeCurrent)
      atomically (writeTVar closeCurrent Nothing)
      case ended of
        EndedRefused SessionRevoked -> stop "revoked" StoppedRevoked
        EndedRefused SessionUnknownKey -> stop "unknown-key" StoppedUnknownKey
        EndedRefused SessionSuperseded -> do
          Log.logWarn settings.logger "machine.daemon.session.superseded" ["machine" .= settings.machine, "note" .= ("another daemon holds this identity" :: Text)]
          retry backoff
        EndedRefused (SessionPendingApproval _) -> refused "pending-approval" >> retry backoff
        EndedRefused NotAccepted -> refused "not-accepted" >> retry backoff
        EndedAfterWelcome -> retry initial
        EndedBeforeWelcome reason -> do
          Log.logWarn settings.logger "machine.daemon.session.failed" ["machine" .= settings.machine, "reason" .= reason]
          retry backoff
    stop class' result = do
      Log.logWarn settings.logger "machine.daemon.session.refused" ["machine" .= settings.machine, "class" .= (class' :: Text)]
      pure result
    refused class' = Log.logInfo settings.logger "machine.daemon.session.refused" ["machine" .= settings.machine, "class" .= (class' :: Text)]
    retry backoff = do
      delay <- randomRIO (0, backoff * 1000000)
      Log.logInfo settings.logger "machine.daemon.session.reconnecting" ["machine" .= settings.machine, "afterMilliseconds" .= (delay `div` 1000)]
      threadDelay delay
      loop (min ceiling' (backoff * 2))

oneSession :: ClientSettings -> MachineSessionHandler -> TBQueue ReceiptEnvelope -> TVar (Maybe (IO ())) -> IO SessionEnd
oneSession settings handler queue closeCurrent =
  withGatewayConnection settings.target \connection -> do
    let key = machinePublicKeyFrom settings.secret
    facts <- settings.facts
    answer <- authenticate connection settings.target.fingerprint settings.secret (ReturningMachine settings.machine key facts) Nothing
    case answer of
      Left reason -> pure (EndedBeforeWelcome reason)
      Right (SessionRefused refusal) -> pure (EndedRefused refusal)
      Right (Welcome welcome) -> do
        lock <- newMVar ()
        let send = sendLocked lock connection
        forM_ welcome.fences \fence -> handler.onFence fence >> send (FenceApplied fence)
        handler.onSessionOpened welcome.session
        atomically (writeTVar closeCurrent (Just (void (trySync (WS.sendClose connection ("end" :: Text))))))
        Log.logInfo settings.logger "machine.daemon.session.opened" ["machine" .= settings.machine, "session" .= welcome.session]
        settings.connection . (`Connected` welcome.session) =<< getCurrentTime
        let silence = 3 * heartbeatSecondsNumber welcome.heartbeatSeconds
        -- Recorded however the session ends, an interruption included.
        finished <- race (receiving connection send silence) (sending send) `finally` (settings.connection . (`Disconnected` welcome.session) =<< getCurrentTime)
        Log.logInfo settings.logger "machine.daemon.session.closed" ["machine" .= settings.machine, "session" .= welcome.session]
        pure (either id id finished)
      Right other -> pure (EndedBeforeWelcome ("unexpected " <> frameTag other))
  where
    receiving connection send silence = do
      received <- timeout (silence * 1000000) (trySync (receiveFrame Authenticated connection))
      case received of
        Nothing -> ended "silence"
        Just (Left problem) -> ended ("receive-failed: " <> Text.pack (takeWhile (/= '\n') (displayException problem)))
        Just (Right frame) -> case frame of
          Right (Heartbeat sequence') -> send (Heartbeat sequence') >> receiving connection send silence
          Right (Command envelope) -> handler.onCommand envelope >> receiving connection send silence
          Right (Ack command) -> handler.onAck command >> receiving connection send silence
          Right (Fence fence) -> handler.onFence fence >> send (FenceApplied fence) >> receiving connection send silence
          Right (SessionRefused refusal) -> pure (EndedRefused refusal)
          Right other -> ended ("unexpected-frame: " <> frameTag other)
          Left _ -> ended "frame-invalid"
    -- Why a session ended, never a frame's content.
    ended reason = do
      Log.logInfo settings.logger "machine.daemon.session.ended" ["machine" .= settings.machine, "reason" .= Text.take 160 reason]
      pure EndedAfterWelcome
    sending send = forever do
      receipt <- atomically (peekTBQueue queue)
      send (Receipt receipt)
      void (atomically (readTBQueue queue))

sendLocked :: MVar () -> WS.Connection -> MachineFrame -> IO ()
sendLocked lock connection frame = withMVar lock \_ -> sendFrame Authenticated connection frame

-- One connection -----------------------------------------------------------------

-- | Open TLS to the gateway, refusing any certificate but the pinned one, and
-- run a WebSocket client on 'gatewayRoute' over it.
withGatewayConnection :: GatewayTarget -> (WS.Connection -> IO a) -> IO a
withGatewayConnection target action = do
  let hints = Socket.defaultHints {Socket.addrSocketType = Socket.Stream}
  addresses <- Socket.getAddrInfo (Just hints) (Just (Text.unpack target.host)) (Just (show target.port))
  address <- case addresses of
    found : _ -> pure found
    [] -> throwIO (userError "the gateway host does not resolve")
  bracket (Socket.openSocket address) Socket.close \socket -> do
    Socket.connect socket (Socket.addrAddress address)
    let hooks = TLS.defaultClientHooks {TLS.onServerCertificate = pinned target.fingerprint}
        params = (TLS.defaultParamsClient (Text.unpack target.host) "") {TLS.clientHooks = hooks}
    context <- TLS.contextNew socket params
    TLS.handshake context
    stream <- Stream.makeStream (receiveTls context) (maybe (pure ()) (TLS.sendData context))
    let options = WS.defaultConnectionOptions {WS.connectionMessageDataSizeLimit = WS.SizeLimit (fromIntegral frameBytes), WS.connectionFramePayloadSizeLimit = WS.SizeLimit (fromIntegral frameBytes)}
    WS.runClientWithStream stream (Text.unpack target.host) gatewayRoute options [] action
      `finally` (void (trySync (TLS.bye context)) >> void (trySync (Stream.close stream)))
  where
    receiveTls context = do
      bytes <- TLS.recvData context
      pure (if ByteString.null bytes then Nothing else Just bytes)

-- | Accept exactly the certificate whose DER bytes hash to the pin.
pinned :: CertificateFingerprint -> TLS.OnServerCertificate
pinned pin _ _ _ (CertificateChain chain) = pure case chain of
  leaf : _
    | certificateFingerprint (encodeSignedObject leaf) == pin -> []
    | otherwise -> [CacheSaysNo "the gateway certificate does not match the pinned fingerprint"]
  [] -> [EmptyChain]

sendFrame :: FramePhase -> WS.Connection -> MachineFrame -> IO ()
sendFrame phase connection frame = case encodeFrame phase frame of
  Right bytes -> WS.sendTextData connection bytes
  Left err -> throwIO (userError ("unencodable frame: " <> show err))

receiveFrame :: FramePhase -> WS.Connection -> IO (Either FrameError MachineFrame)
receiveFrame phase connection = decodeFrame phase . Lazy.toStrict <$> (WS.receiveData connection :: IO Lazy.ByteString)

-- | Send 'Hello', answer the 'Challenge', and return the gateway's next
-- frame: 'Welcome' or 'SessionRefused'.
authenticate :: WS.Connection -> CertificateFingerprint -> Ed25519.SecretKey -> HelloFrame -> Maybe EnrollmentCode -> IO (Either Text MachineFrame)
authenticate connection pin secret hello code = do
  sendFrame BeforeAuthentication connection (Hello hello)
  challenge <- within (receiveFrame BeforeAuthentication connection)
  case challenge of
    Just (Right (Challenge nonce)) -> do
      let message = sessionMessage nonce (subjectOf hello) pin
      sendFrame BeforeAuthentication connection (Proof ProofFrame {signature = machineSignature secret message, code})
      answer <- within (receiveFrame Authenticated connection)
      pure case answer of
        Just (Right frame) -> Right frame
        Just (Left err) -> Left ("undecodable answer: " <> Text.pack (show err))
        Nothing -> Left "no answer to the proof"
    Just (Right (SessionRefused refusal)) -> pure (Right (SessionRefused refusal))
    Just (Right other) -> pure (Left ("unexpected " <> frameTag other))
    Just (Left err) -> pure (Left ("undecodable challenge: " <> Text.pack (show err)))
    Nothing -> pure (Left "no challenge")
  where
    within = timeout (handshakeSeconds * 1000000)
    subjectOf = \case
      ReturningMachine machine _ _ -> SubjectMachine machine
      EnrollingMachine offer _ _ -> SubjectOffer offer

-- | Claim an offer: one connection, answered with 'SessionPendingApproval'
-- on success.
enrollMachine :: GatewayTarget -> Ed25519.SecretKey -> EnrollmentOfferId -> EnrollmentCode -> MachineFacts -> IO (Either Text SessionRefusal)
enrollMachine target secret offer code facts =
  withGatewayConnection target \connection -> do
    answer <- authenticate connection target.fingerprint secret (EnrollingMachine offer (machinePublicKeyFrom secret) facts) (Just code)
    pure case answer of
      Right (SessionRefused refusal) -> Right refusal
      Right other -> Left ("unexpected " <> frameTag other)
      Left reason -> Left reason

-- | Catch a synchronous exception; let an interruption through.
trySync :: IO a -> IO (Either SomeException a)
trySync action = do
  result <- try action
  case result of
    Left err | Just (_ :: SomeAsyncException) <- fromException err -> throwIO err
    other -> pure other
