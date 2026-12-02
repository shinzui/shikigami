-- | The enrolled-machine registry (plan 119, Milestone 2).
--
-- Every change to @shikigami.machines@, @shikigami.machine_enrollments@ and
-- @shikigami.machine_sessions@ goes through this module. Every change is a
-- conditional transition on the current status under a row lock, every read
-- decodes inside the transaction, and a row that does not decode is
-- 'MachineCorrupt'. Every refusal condemns its transaction. Identities are
-- minted in IO by the caller; nothing is minted in SQL. @revoked@ is
-- terminal: no statement moves a revoked row.
module MachinePack.Store
  ( MachineStoreError (..),
    machineStoreErrorName,
    MachineRecord (..),
    OfferRecord (..),
    OperatorLabel,
    parseOperatorLabel,
    operatorLabelText,
    GatewayInstance,
    gatewayInstance,
    gatewayInstanceText,
    SessionCloseReason (..),
    sessionCloseReasonText,
    SessionAdmission (..),
    offerEnrollmentTx,
    claimEnrollmentTx,
    approveMachineTx,
    revokeMachineTx,
    recordSessionOpenedTx,
    recordSessionClosedTx,
    sessionIsOpenTx,
    inspectMachineTx,
    inspectMachinePageTx,
  )
where

import Control.Monad (unless, when)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT, runExceptT, throwE)
import Data.Aeson (FromJSON (..), ToJSON (..), Value, object, withObject, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Parser, parseEither)
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import MachinePack.Bounds (registryPageRows)
import MachinePack.Protocol (MachineFacts (..))
import MachinePack.Types

-- Errors -----------------------------------------------------------------------

data MachineStoreError
  = NameTaken
  | OfferMissing
  | OfferExpired
  | OfferAlreadyClaimed
  | CodeMismatch
  | KeyAlreadyEnrolled
  | MachineMissing
  | NotAwaitingApproval
  | FingerprintMismatch
  | MachineIsRevoked
  | -- | A row that does not decode; the transaction is condemned.
    MachineCorrupt !Text
  deriving stock (Eq, Show)

-- | The error's stable name, for an operator message and an exit.
machineStoreErrorName :: MachineStoreError -> Text
machineStoreErrorName = \case
  NameTaken -> "name-taken"
  OfferMissing -> "offer-missing"
  OfferExpired -> "offer-expired"
  OfferAlreadyClaimed -> "offer-already-claimed"
  CodeMismatch -> "code-mismatch"
  KeyAlreadyEnrolled -> "key-already-enrolled"
  MachineMissing -> "machine-missing"
  NotAwaitingApproval -> "not-awaiting-approval"
  FingerprintMismatch -> "fingerprint-mismatch"
  MachineIsRevoked -> "machine-revoked"
  MachineCorrupt _ -> "machine-corrupt"

-- Records ----------------------------------------------------------------------

-- | One machine as the registry holds it. The key and its fingerprint are
-- present from the claim on; a revoked offer has neither.
data MachineRecord = MachineRecord
  { machine :: !MachineId,
    name :: !MachineName,
    status :: !MachineStatus,
    fingerprint :: !(Maybe KeyFingerprint),
    publicKey :: !(Maybe MachinePublicKey),
    platform :: !(Maybe Platform),
    containment :: !(Maybe ContainmentProfile),
    policy :: !(Maybe PolicyRevision),
    enrolledAt :: !(Maybe UTCTime),
    revokedAt :: !(Maybe UTCTime)
  }
  deriving stock (Eq, Show)

instance ToJSON MachineRecord where
  toJSON record =
    object
      [ "machineId" .= record.machine,
        "name" .= record.name,
        "status" .= record.status,
        "fingerprint" .= record.fingerprint,
        "platform" .= record.platform,
        "containment" .= record.containment,
        "policy" .= record.policy,
        "enrolledAt" .= record.enrolledAt,
        "revokedAt" .= record.revokedAt
      ]

data OfferRecord = OfferRecord {offer :: !EnrollmentOfferId, machine :: !MachineId, name :: !MachineName, expiresAt :: !UTCTime}
  deriving stock (Eq, Show)

-- | Who approved a machine: 1 to 64 printable characters.
newtype OperatorLabel = OperatorLabel Text
  deriving stock (Eq, Show)

parseOperatorLabel :: Text -> Either Text OperatorLabel
parseOperatorLabel value
  | Text.null value || Text.length value > 64 = Left "operator label must be 1 to 64 characters"
  | Text.any (\c -> c < ' ' || c == '\DEL') value = Left "operator label allows no control characters"
  | otherwise = Right (OperatorLabel value)

operatorLabelText :: OperatorLabel -> Text
operatorLabelText (OperatorLabel value) = value

-- | The gateway process that holds a session: @<hostname>/<UUIDv7 minted at
-- gateway start>@.
newtype GatewayInstance = GatewayInstance Text
  deriving stock (Eq, Show)

gatewayInstance :: Text -> MachineSessionId -> GatewayInstance
gatewayInstance host minted = GatewayInstance (Text.take 200 host <> "/" <> machineSessionIdText minted)

gatewayInstanceText :: GatewayInstance -> Text
gatewayInstanceText (GatewayInstance value) = value

data SessionCloseReason = ClosedSuperseded | ClosedRevoked | ClosedHeartbeatMissed | ClosedByDaemon | ClosedGatewayStopping
  deriving stock (Eq, Show, Enum, Bounded)

sessionCloseReasonText :: SessionCloseReason -> Text
sessionCloseReasonText = \case
  ClosedSuperseded -> "superseded"
  ClosedRevoked -> "revoked"
  ClosedHeartbeatMissed -> "heartbeat-missed"
  ClosedByDaemon -> "daemon-closed"
  ClosedGatewayStopping -> "gateway-stopping"

parseSessionCloseReason :: Text -> Either Text SessionCloseReason
parseSessionCloseReason value = case filter ((== value) . sessionCloseReasonText) [minBound .. maxBound] of
  [found] -> Right found
  _ -> Left "unknown session close reason"

-- | What the gateway may do with an authenticated session. Only a key that
-- matches the stored key learns the machine's status.
data SessionAdmission
  = -- | The new session, and the one it superseded.
    SessionOpened !MachineSessionId !(Maybe MachineSessionId)
  | -- | No such machine, or its stored key differs.
    SessionKeyUnknown
  | -- | The key matches a machine awaiting approval.
    SessionAwaiting !MachineId
  | -- | The key matches a revoked machine.
    SessionOfRevokedMachine
  deriving stock (Eq, Show)

-- Transactions -------------------------------------------------------------------

-- | Insert an 'Offered' machine and its offer in one transaction.
offerEnrollmentTx :: MachineId -> EnrollmentOfferId -> MachineName -> EnrollmentCodeDigest -> UTCTime -> UTCTime -> Transaction (Either MachineStoreError OfferRecord)
offerEnrollmentTx machine offer name digest now expiresAt = atomic do
  when (expiresAt <= now) (throwE OfferExpired)
  let args = object ["machine" .= machine, "offer" .= offer, "name" .= name, "digest" .= enrollmentCodeDigestText digest, "expiresAt" .= expiresAt]
  inserted <- row "INSERT INTO shikigami.machines (machine_id, name, status) VALUES ($1->>'machine', $1->>'name', 'offered') ON CONFLICT DO NOTHING RETURNING to_jsonb(true)" args
  unless (isJust inserted) (throwE NameTaken)
  offered <- row "INSERT INTO shikigami.machine_enrollments (offer_id, name, code_digest, expires_at, machine_id) VALUES ($1->>'offer', $1->>'name', $1->>'digest', ($1->>'expiresAt')::timestamptz, $1->>'machine') ON CONFLICT DO NOTHING RETURNING to_jsonb(true)" args
  unless (isJust offered) (throwE (MachineCorrupt "enrollment offer collision"))
  pure OfferRecord {offer, machine, name, expiresAt}

-- | Bind a key to an offer and move its machine to 'AwaitingApproval'. A
-- repeated claim with the same code and key returns the existing record.
claimEnrollmentTx :: EnrollmentOfferId -> EnrollmentCodeDigest -> MachinePublicKey -> MachineFacts -> UTCTime -> Transaction (Either MachineStoreError MachineRecord)
claimEnrollmentTx offer digest key facts now = atomic do
  let fingerprint = keyFingerprint key
      args =
        object
          [ "offer" .= offer,
            "fingerprint" .= fingerprint,
            "key" .= hexText (machinePublicKeyBytes key),
            "platform" .= facts.platform,
            "containment" .= facts.containment,
            "policy" .= facts.policy,
            "now" .= now
          ]
  offerRow <- row "SELECT jsonb_build_object('digest', code_digest, 'expiresAt', expires_at, 'claimed', claimed_at IS NOT NULL, 'machine', machine_id) FROM shikigami.machine_enrollments WHERE offer_id = $1->>'offer' FOR UPDATE" args >>= maybe (throwE OfferMissing) pure
  (storedDigest, expiresAt, claimed, machine) <- decodedWith offerRow \value -> flip (withObject "offer") value \fields ->
    (,,,) <$> fields .: "digest" <*> fields .: "expiresAt" <*> fields .: "claimed" <*> fields .: "machine"
  unless (storedDigest == enrollmentCodeDigestText digest) (throwE CodeMismatch)
  record <- lockMachine (object ["machine" .= (machine :: MachineId)]) "machine_id = $1->>'machine'" >>= maybe (throwE (MachineCorrupt "offer without machine")) pure
  when (record.status == Revoked) (throwE MachineIsRevoked)
  if claimed
    then
      if record.fingerprint == Just fingerprint
        then pure record
        else throwE OfferAlreadyClaimed
    else do
      when (expiresAt <= now) (throwE OfferExpired)
      unless (record.status == Offered) (throwE (MachineCorrupt "unclaimed offer for a machine that is not offered"))
      taken <- row "SELECT to_jsonb(true) FROM shikigami.machines WHERE key_fingerprint = $1->>'fingerprint'" args
      when (isJust taken) (throwE KeyAlreadyEnrolled)
      execute "UPDATE shikigami.machines SET status = 'awaiting-approval', key_fingerprint = $1->>'fingerprint', public_key = decode($1->>'key', 'hex'), platform = $1->>'platform', containment = $1->'containment', policy_revision = $1->>'policy' WHERE machine_id = $1->>'machine' AND status = 'offered'" (withMachine machine args)
      execute "UPDATE shikigami.machine_enrollments SET claimed_at = ($1->>'now')::timestamptz WHERE offer_id = $1->>'offer' AND claimed_at IS NULL" args
      lockMachine (object ["machine" .= machine]) "machine_id = $1->>'machine'" >>= maybe (throwE (MachineCorrupt "claimed machine vanished")) pure

-- | Move a machine awaiting approval, whose key has exactly this fingerprint,
-- to 'Enrolled'.
approveMachineTx :: MachineName -> KeyFingerprint -> OperatorLabel -> UTCTime -> Transaction (Either MachineStoreError MachineRecord)
approveMachineTx name fingerprint operator now = atomic do
  let args = object ["name" .= name, "operator" .= operatorLabelText operator, "now" .= now]
  record <- lockMachine args "name = $1->>'name'" >>= maybe (throwE MachineMissing) pure
  when (record.status == Revoked) (throwE MachineIsRevoked)
  unless (record.status == AwaitingApproval) (throwE NotAwaitingApproval)
  unless (record.fingerprint == Just fingerprint) (throwE FingerprintMismatch)
  execute "UPDATE shikigami.machines SET status = 'enrolled', enrolled_at = ($1->>'now')::timestamptz WHERE name = $1->>'name' AND status = 'awaiting-approval'" args
  execute "UPDATE shikigami.machine_enrollments SET approved_by = $1->>'operator', approved_at = ($1->>'now')::timestamptz WHERE machine_id = $1->>'machine'" (withMachine record.machine args)
  lockMachine args "name = $1->>'name'" >>= maybe (throwE (MachineCorrupt "approved machine vanished")) pure

-- | Move any machine that is not revoked to 'Revoked' and close its open
-- session. Revoking a revoked machine returns it unchanged.
revokeMachineTx :: MachineName -> UTCTime -> Transaction (Either MachineStoreError MachineRecord)
revokeMachineTx name now = atomic do
  let args = object ["name" .= name, "now" .= now]
  record <- lockMachine args "name = $1->>'name'" >>= maybe (throwE MachineMissing) pure
  if record.status == Revoked
    then pure record
    else do
      execute "UPDATE shikigami.machines SET status = 'revoked', revoked_at = ($1->>'now')::timestamptz WHERE name = $1->>'name' AND status <> 'revoked'" args
      execute "UPDATE shikigami.machine_sessions SET closed_at = ($1->>'now')::timestamptz, close_reason = 'revoked' WHERE machine_id = $1->>'machine' AND closed_at IS NULL" (withMachine record.machine args)
      lockMachine args "name = $1->>'name'" >>= maybe (throwE (MachineCorrupt "revoked machine vanished")) pure

-- | Admit an authenticated session for an enrolled machine holding this key,
-- superseding its open session. Any other case changes nothing.
recordSessionOpenedTx :: MachineSessionId -> MachineId -> MachinePublicKey -> MachineFacts -> GatewayInstance -> UTCTime -> Transaction (Either MachineStoreError SessionAdmission)
recordSessionOpenedTx session machine key facts instance' now = atomic do
  let args =
        object
          [ "session" .= session,
            "machine" .= machine,
            "instance" .= gatewayInstanceText instance',
            "platform" .= facts.platform,
            "containment" .= facts.containment,
            "policy" .= facts.policy,
            "now" .= now
          ]
  found <- lockMachine args "machine_id = $1->>'machine'"
  case found of
    Just record | record.publicKey == Just key -> case record.status of
      Enrolled -> do
        superseded <- row "UPDATE shikigami.machine_sessions SET closed_at = ($1->>'now')::timestamptz, close_reason = 'superseded' WHERE machine_id = $1->>'machine' AND closed_at IS NULL RETURNING to_jsonb(session_id)" args >>= traverse decoded
        execute "INSERT INTO shikigami.machine_sessions (session_id, machine_id, gateway_instance, opened_at) VALUES ($1->>'session', $1->>'machine', $1->>'instance', ($1->>'now')::timestamptz)" args
        execute "UPDATE shikigami.machines SET platform = $1->>'platform', containment = $1->'containment', policy_revision = $1->>'policy' WHERE machine_id = $1->>'machine' AND status = 'enrolled'" args
        pure (SessionOpened session superseded)
      AwaitingApproval -> pure (SessionAwaiting machine)
      Revoked -> pure SessionOfRevokedMachine
      Offered -> throwE (MachineCorrupt "an offered machine holds a key")
    _ -> pure SessionKeyUnknown

-- | Close a session. Idempotent: a closed session keeps its first reason.
recordSessionClosedTx :: MachineSessionId -> SessionCloseReason -> UTCTime -> Transaction (Either MachineStoreError ())
recordSessionClosedTx session reason now = atomic do
  let args = object ["session" .= session, "reason" .= sessionCloseReasonText reason, "now" .= now]
  execute "UPDATE shikigami.machine_sessions SET closed_at = ($1->>'now')::timestamptz, close_reason = $1->>'reason' WHERE session_id = $1->>'session' AND closed_at IS NULL" args

-- | 'Nothing' while the session is open; the reason once it is closed.
sessionIsOpenTx :: MachineSessionId -> Transaction (Either MachineStoreError (Maybe SessionCloseReason))
sessionIsOpenTx session = atomic do
  found <- row "SELECT jsonb_build_object('reason', close_reason) FROM shikigami.machine_sessions WHERE session_id = $1->>'session'" (object ["session" .= session])
  reason <- maybe (throwE (MachineCorrupt "unknown machine session")) (`decodedWith` withObject "session" (.:? "reason")) found
  traverse (either (throwE . MachineCorrupt) pure . parseSessionCloseReason) reason

inspectMachineTx :: MachineName -> Transaction (Either MachineStoreError (Maybe (MachineRecord, ConnectionState)))
inspectMachineTx name = atomic do
  found <- row (inspectionProjection <> " WHERE m.name = $1->>'name'") (object ["name" .= name])
  traverse (\value -> decodedWith value parseInspection) found

-- | At most 'registryPageRows' machines ordered by name, after the cursor.
inspectMachinePageTx :: Maybe MachineName -> Transaction (Either MachineStoreError [(MachineRecord, ConnectionState)])
inspectMachinePageTx after = atomic do
  found <- rows (inspectionProjection <> " WHERE ($1->>'after') IS NULL OR m.name > $1->>'after' ORDER BY m.name LIMIT ($1->>'limit')::int") (object ["after" .= after, "limit" .= registryPageRows])
  traverse (`decodedWith` parseInspection) found

-- Row projections and decoding -----------------------------------------------------

machineProjection :: Text
machineProjection =
  "jsonb_build_object('machine', m.machine_id, 'name', m.name, 'status', m.status, 'fingerprint', m.key_fingerprint, \
  \'publicKey', encode(m.public_key, 'hex'), 'platform', m.platform, 'containment', m.containment, 'policy', m.policy_revision, \
  \'enrolledAt', m.enrolled_at, 'revokedAt', m.revoked_at)"

inspectionProjection :: Text
inspectionProjection =
  "SELECT jsonb_build_object('record', "
    <> machineProjection
    <> ", 'session', (SELECT jsonb_build_object('session', s.session_id, 'openedAt', s.opened_at, 'closedAt', s.closed_at) \
       \FROM shikigami.machine_sessions s WHERE s.machine_id = m.machine_id ORDER BY s.opened_at DESC, s.session_id DESC LIMIT 1)) \
       \FROM shikigami.machines m"

lockMachine :: Value -> Text -> Checked (Maybe MachineRecord)
lockMachine args predicate = do
  found <- row ("SELECT " <> machineProjection <> " FROM shikigami.machines m WHERE " <> predicate <> " FOR UPDATE") args
  traverse (`decodedWith` parseMachineRecord) found

parseMachineRecord :: Value -> Parser MachineRecord
parseMachineRecord = withObject "machine row" \fields -> do
  machine <- fields .: "machine"
  name <- fields .: "name"
  status <- fields .: "status"
  fingerprint <- fields .:? "fingerprint"
  keyHex <- fields .:? "publicKey"
  publicKey <- traverse (\hex -> either (fail . Text.unpack) pure (parseHex 32 hex >>= parseMachinePublicKey)) keyHex
  platform <- fields .:? "platform"
  containment <- fields .:? "containment"
  policy <- fields .:? "policy"
  enrolledAt <- fields .:? "enrolledAt"
  revokedAt <- fields .:? "revokedAt"
  unless (fmap keyFingerprint publicKey == fingerprint) (fail "the stored fingerprint does not match the stored key")
  case status of
    Offered -> when (isJust publicKey) (fail "an offered machine holds a key")
    AwaitingApproval -> unless (isJust publicKey) (fail "a claimed machine holds no key")
    Enrolled -> unless (isJust publicKey && isJust enrolledAt) (fail "an enrolled machine lacks its key or time")
    Revoked -> unless (isJust revokedAt) (fail "a revoked machine lacks its time")
  pure MachineRecord {machine, name, status, fingerprint, publicKey, platform, containment, policy, enrolledAt, revokedAt}

parseInspection :: Value -> Parser (MachineRecord, ConnectionState)
parseInspection = withObject "machine inspection" \fields -> do
  record <- fields .: "record" >>= parseMachineRecord
  newest <- fields .:? "session"
  state <- case newest of
    Nothing -> pure NeverConnected
    Just value -> flip (withObject "session row") value \session -> do
      identity <- session .: "session"
      openedAt <- session .: "openedAt"
      closedAt <- session .:? "closedAt"
      pure case closedAt of
        Nothing -> Connected openedAt identity
        Just at -> Disconnected at identity
  pure (record, state)

-- Transaction plumbing --------------------------------------------------------------

type Checked = ExceptT MachineStoreError Transaction

-- | Run a checked transaction; every refusal condemns it.
atomic :: Checked a -> Transaction (Either MachineStoreError a)
atomic action = do
  result <- runExceptT action
  case result of
    Left _ -> Tx.condemn
    Right _ -> pure ()
  pure result

decoded :: (FromJSON a) => Value -> Checked a
decoded value = decodedWith value parseJSON

-- | The arguments with the machine's ID under @machine@.
withMachine :: MachineId -> Value -> Value
withMachine machine = \case
  Aeson.Object fields -> Aeson.Object (KeyMap.insert "machine" (toJSON machine) fields)
  other -> other

decodedWith :: Value -> (Value -> Parser a) -> Checked a
decodedWith value parser = either (throwE . MachineCorrupt . Text.pack) pure (parseEither parser value)

row :: Text -> Value -> Checked (Maybe Value)
row sql value = lift (Tx.statement value (preparable sql (E.param (E.nonNullable E.jsonb)) (D.rowMaybe (D.column (D.nonNullable D.jsonb)))))

rows :: Text -> Value -> Checked [Value]
rows sql value = lift (Tx.statement value (preparable sql (E.param (E.nonNullable E.jsonb)) (D.rowList (D.column (D.nonNullable D.jsonb)))))

execute :: Text -> Value -> Checked ()
execute sql value = lift (Tx.statement value (preparable sql (E.param (E.nonNullable E.jsonb)) D.noResult))
