-- | @shikigami-machine status@ (plan 123, Milestone 1): what this machine's
-- daemon is, whom it trusts, and what its ledger holds, read from the state
-- directory without connecting to the gateway or changing anything.
--
-- The running daemon keeps a small advisory record, @status.json@, of its
-- last connection state and its containment profile, rewritten by atomic
-- publication on each session transition and policy load. A missing record
-- reads as never connected, with no containment. The loaded policy
-- revision is the @policy-revision@ file @reload@ already waits on.
module MachinePack.Daemon.Status
  ( DaemonStatus (..),
    StatusError (..),
    renderStatusError,
    readDaemonStatus,
    readRunningRevision,
    StatusRecorder,
    newStatusRecorder,
    recordConnection,
    recordContainment,
  )
where

import Control.Concurrent.MVar (MVar, modifyMVar_, newMVar)
import Control.Exception (IOException, try)
import Data.Aeson (ToJSON (..), Value (String), object, withObject, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Types (parseEither, parseMaybe)
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import MachinePack.Durable (publishFile)
import MachinePack.Identity (IdentityError, MachineIdentity (..), identityErrorText, identityPublicKey, loadIdentity)
import MachinePack.Ledger (LedgerError, LedgerSummary, renderLedgerError, summarizeLedger)
import MachinePack.Types
import System.FilePath ((</>))
import System.IO.Error (isDoesNotExistError)

data DaemonStatus = DaemonStatus
  { fingerprint :: !KeyFingerprint,
    -- | The gateway certificate pinned at enrollment.
    gatewayPin :: !CertificateFingerprint,
    -- | The last state the running daemon recorded.
    connection :: !ConnectionState,
    -- | The policy the running daemon loaded, if one has run.
    policyRevision :: !(Maybe PolicyRevision),
    containment :: !(Maybe ContainmentProfile),
    ledger :: !LedgerSummary
  }
  deriving stock (Eq, Show)

instance ToJSON DaemonStatus where
  toJSON status =
    object
      [ "fingerprint" .= status.fingerprint,
        "gatewayPin" .= status.gatewayPin,
        "connection" .= status.connection,
        "policyRevision" .= status.policyRevision,
        "containment" .= status.containment,
        "ledger" .= status.ledger
      ]

data StatusError
  = StatusIdentity !IdentityError
  | StatusLedger !LedgerError
  | -- | The daemon's status record does not decode.
    StatusRecordCorrupt
  deriving stock (Eq, Show)

renderStatusError :: StatusError -> Text
renderStatusError = \case
  StatusIdentity problem -> identityErrorText problem
  StatusLedger problem -> renderLedgerError problem
  StatusRecordCorrupt -> "the daemon's status.json cannot be read; it is rewritten when the daemon next connects"

-- | Read the identity, the advisory status record, the loaded revision and
-- the ledger's counts. Never prints or returns the secret key.
readDaemonStatus :: FilePath -> IO (Either StatusError DaemonStatus)
readDaemonStatus state =
  loadIdentity state >>= \case
    Left problem -> pure (Left (StatusIdentity problem))
    Right identity ->
      readRecord state >>= \case
        Left problem -> pure (Left problem)
        Right (connection, containment) -> do
          revision <- readRunningRevision state
          summarizeLedger state >>= \case
            Left problem -> pure (Left (StatusLedger problem))
            Right ledger ->
              pure
                ( Right
                    DaemonStatus
                      { fingerprint = keyFingerprint (identityPublicKey identity),
                        gatewayPin = identity.gatewayFingerprint,
                        connection,
                        policyRevision = revision,
                        containment,
                        ledger
                      }
                )

-- | The revision the running daemon last loaded, from @policy-revision@.
readRunningRevision :: FilePath -> IO (Maybe PolicyRevision)
readRunningRevision state = do
  found <- try @IOException (ByteString.readFile (state </> "policy-revision"))
  pure case found of
    Right bytes -> parseMaybe Aeson.parseJSON (String (Text.strip (Text.Encoding.decodeUtf8Lenient bytes)))
    Left _ -> Nothing

readRecord :: FilePath -> IO (Either StatusError (ConnectionState, Maybe ContainmentProfile))
readRecord state = do
  found <- try (ByteString.readFile (state </> statusFile))
  pure case found of
    Left problem
      | isDoesNotExistError problem -> Right (NeverConnected, Nothing)
      | otherwise -> Left StatusRecordCorrupt
    Right bytes -> case Aeson.eitherDecodeStrict bytes >>= parseEither decodeRecord of
      Right decoded -> Right decoded
      Left _ -> Left StatusRecordCorrupt
  where
    decodeRecord = withObject "status record" \fields -> do
      format <- fields .: "format"
      if format /= (1 :: Int) then fail "unknown format" else pure ()
      (,) <$> fields .: "connection" <*> fields .:? "containment"

statusFile :: FilePath
statusFile = "status.json"

-- | The running daemon's writer of @status.json@. Each change rewrites the
-- whole record under one lock.
data StatusRecorder = StatusRecorder !FilePath !(MVar (ConnectionState, ContainmentProfile))

-- | Start a run: not yet connected in this run, with this containment.
newStatusRecorder :: FilePath -> ContainmentProfile -> IO StatusRecorder
newStatusRecorder state containment = do
  cell <- newMVar (NeverConnected, containment)
  let recorder = StatusRecorder state cell
  publish state (NeverConnected, containment)
  pure recorder

recordConnection :: StatusRecorder -> ConnectionState -> IO ()
recordConnection (StatusRecorder state cell) connection = modifyMVar_ cell \(_, containment) -> do
  publish state (connection, containment)
  pure (connection, containment)

recordContainment :: StatusRecorder -> ContainmentProfile -> IO ()
recordContainment (StatusRecorder state cell) containment = modifyMVar_ cell \(connection, _) -> do
  publish state (connection, containment)
  pure (connection, containment)

-- | Advisory: a failed write is ignored, and the next transition writes it.
publish :: FilePath -> (ConnectionState, ContainmentProfile) -> IO ()
publish state (connection, containment) = do
  let document = object ["format" .= (1 :: Int), "connection" .= connection, "containment" .= containment]
  _ <- try @IOException (publishFile state statusFile (Lazy.toStrict (Aeson.encode (document :: Value))))
  pure ()
