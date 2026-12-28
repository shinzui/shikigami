{-# LANGUAGE MultilineStrings #-}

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

    -- * Inspection (plan 123)
    InspectionLimit,
    parseInspectionLimit,
    defaultInspectionLimit,
    inspectionLimitRows,
    inspectMachineListTx,
    CommandCounts (..),
    UnresolvedCommand (..),
    PendingFence (..),
    ActiveWorkspace (..),
    MachineWork (..),
    inspectMachineWorkTx,

    -- * Commands (plan 122)
    CommandState (..),
    commandStateText,
    CommandStoreError (..),
    commandStoreErrorName,
    EnqueueOutcome (..),
    enqueuedEnvelope,
    SettleOutcome (..),
    CommandRouting,
    CommandView (..),
    CommandPage,
    mkCommandPage,
    defaultCommandPage,
    commandPageRows,
    originKey,
    observeDispatchSites,
    requestDigest,
    workspaceResource,
    commandsChannel,
    enqueueCommandTx,
    deliverableCommandsTx,
    markDeliveredTx,
    settleCommandTx,
    supersedeCommandsTx,
    recordPendingFenceTx,
    Relocation (..),
    parseRelocationBase,
    recordRelocationTx,
    relocationBaseTx,
    transferFenceTx,
    relocateAcrossPartitionTx,
    markFenceAppliedTx,
    pendingFencesTx,
    inspectCommandTx,
    commandClassTx,
    inspectOriginTx,
    unpublishedSettlementsTx,
    markPublishedTx,
  )
where

import Control.Monad (unless, void, when)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT, runExceptT, throwE)
import Data.Aeson (FromJSON (..), ToJSON (..), Value, object, withObject, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Parser, parseEither)
import Data.Map.Strict qualified as Map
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
import MachinePack.Protocol
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.AssignmentKey (AssignmentKey)
import Shikigami.Execution.Identity (AttemptId, OperationId, attemptIdText, operationIdText, parseOperationId)
import Shikigami.StateRevision (StateRevision)
import Shikigami.WorkerSession.Transfer (WorkspaceRef (..))
import Shikigami.Workspace.Process (ProcessRouting)
import Shikigami.Workspace.Value (WorkspaceCoordinate, workspaceCoordinate, workspaceCoordinateText)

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
  | -- | The transfer already has a different explicit base.
    RelocationConflict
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
  RelocationConflict -> "relocation-conflict"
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
--
-- A name whose machine is still 'Offered', and whose every offer expired
-- unclaimed, is offered again: the new offer joins the same machine, which
-- keeps its ID, and the expired offers stay unclaimable. Any other machine
-- with the name refuses with 'NameTaken'.
offerEnrollmentTx :: MachineId -> EnrollmentOfferId -> MachineName -> EnrollmentCodeDigest -> UTCTime -> UTCTime -> Transaction (Either MachineStoreError OfferRecord)
offerEnrollmentTx candidate offer name digest now expiresAt = atomic do
  when (expiresAt <= now) (throwE OfferExpired)
  let args = object ["machine" .= candidate, "offer" .= offer, "name" .= name, "digest" .= enrollmentCodeDigestText digest, "expiresAt" .= expiresAt, "now" .= now]
  inserted <- row "INSERT INTO shikigami.machines (machine_id, name, status) VALUES ($1->>'machine', $1->>'name', 'offered') ON CONFLICT DO NOTHING RETURNING to_jsonb(true)" args
  machine <-
    if isJust inserted
      then pure candidate
      else
        row
          "SELECT to_jsonb(m.machine_id) FROM shikigami.machines m WHERE m.name = $1->>'name' AND m.status = 'offered' \
          \AND NOT EXISTS (SELECT 1 FROM shikigami.machine_enrollments e WHERE e.machine_id = m.machine_id AND (e.claimed_at IS NOT NULL OR e.expires_at > ($1->>'now')::timestamptz)) FOR UPDATE"
          args
          >>= maybe (throwE NameTaken) decoded
  offered <- row "INSERT INTO shikigami.machine_enrollments (offer_id, name, code_digest, expires_at, machine_id) VALUES ($1->>'offer', $1->>'name', $1->>'digest', ($1->>'expiresAt')::timestamptz, $1->>'machine') ON CONFLICT DO NOTHING RETURNING to_jsonb(true)" (withMachine machine args)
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

-- Inspection (plan 123) -----------------------------------------------------------

-- | How many rows an inspection page holds: 1 to 100.
newtype InspectionLimit = InspectionLimit Int
  deriving stock (Eq, Show)

parseInspectionLimit :: Int -> Either Text InspectionLimit
parseInspectionLimit rows'
  | rows' >= 1 && rows' <= 100 = Right (InspectionLimit rows')
  | otherwise = Left "the limit must be 1 to 100"

defaultInspectionLimit :: InspectionLimit
defaultInspectionLimit = InspectionLimit 20

inspectionLimitRows :: InspectionLimit -> Int
inspectionLimitRows (InspectionLimit rows') = rows'

-- | At most the limit of machines ordered by name, after the cursor, and the
-- cursor of the next page when there is one.
inspectMachineListTx :: Maybe MachineName -> InspectionLimit -> Transaction (Either MachineStoreError ([(MachineRecord, ConnectionState)], Maybe MachineName))
inspectMachineListTx after limit = atomic do
  found <- rows (inspectionProjection <> " WHERE ($1->>'after') IS NULL OR m.name > $1->>'after' ORDER BY m.name LIMIT ($1->>'limit')::int") (object ["after" .= after, "limit" .= (inspectionLimitRows limit + 1)])
  decodedPage <- traverse (`decodedWith` parseInspection) found
  let page = take (inspectionLimitRows limit) decodedPage
      next = if length decodedPage > inspectionLimitRows limit then (.name) . fst <$> lastOf page else Nothing
  pure (page, next)
  where
    lastOf = \case
      [] -> Nothing
      xs -> Just (last xs)

-- | How many of a machine's commands are in each state.
data CommandCounts = CommandCounts
  { queued :: !Natural,
    delivered :: !Natural,
    settled :: !Natural,
    refused :: !Natural,
    unresolved :: !Natural,
    superseded :: !Natural
  }
  deriving stock (Eq, Show)

instance ToJSON CommandCounts where
  toJSON counts = object ["queued" .= counts.queued, "delivered" .= counts.delivered, "settled" .= counts.settled, "refused" .= counts.refused, "unresolved" .= counts.unresolved, "superseded" .= counts.superseded]

-- | A command the central side has not settled: delivered, or answered
-- 'Unresolved'. Never its operation or receipt.
data UnresolvedCommand = UnresolvedCommand
  { commandId :: !MachineCommandId,
    operationClass :: !OperationClass,
    state :: !CommandState,
    issuedAt :: !UTCTime
  }
  deriving stock (Eq, Show)

instance ToJSON UnresolvedCommand where
  toJSON command = object ["commandId" .= command.commandId, "operationClass" .= command.operationClass, "state" .= commandStateText command.state, "issuedAt" .= command.issuedAt]

-- | A fence recorded for the machine that it has not applied.
data PendingFence = PendingFence
  { workspace :: !WorkspaceRef,
    fencedBelow :: !(StateRevision "worker-owner"),
    recordedAt :: !UTCTime
  }
  deriving stock (Eq, Show)

instance ToJSON PendingFence where
  toJSON fence = object ["workspace" .= workspaceResource fence.workspace, "fencedBelow" .= fence.fencedBelow, "recordedAt" .= fence.recordedAt]

-- | A workspace with unsettled commands, at the newest epoch they carry.
data ActiveWorkspace = ActiveWorkspace
  { workspace :: !WorkspaceRef,
    assignment :: !AssignmentKey,
    epoch :: !(StateRevision "worker-owner")
  }
  deriving stock (Eq, Show)

instance ToJSON ActiveWorkspace where
  toJSON active = object ["workspace" .= workspaceResource active.workspace, "assignment" .= active.assignment, "epoch" .= active.epoch]

-- | A machine's outstanding work: counts, never envelopes or receipts.
data MachineWork = MachineWork
  { commands :: !CommandCounts,
    -- | Oldest first, at most the limit.
    unresolved :: ![UnresolvedCommand],
    unresolvedNext :: !(Maybe MachineCommandId),
    -- | At most 100.
    pendingFences :: ![PendingFence],
    -- | From unsettled commands, at most 100.
    workspaces :: ![ActiveWorkspace]
  }
  deriving stock (Eq, Show)

instance ToJSON MachineWork where
  toJSON work = object ["commands" .= work.commands, "unresolved" .= work.unresolved, "unresolvedNext" .= work.unresolvedNext, "pendingFences" .= work.pendingFences, "workspaces" .= work.workspaces]

-- | One machine's outstanding work. The unresolved list is keyset-paged on
-- the command ID, which is time-ordered. A corrupt envelope refuses the
-- whole read.
inspectMachineWorkTx :: MachineId -> Maybe MachineCommandId -> InspectionLimit -> Transaction (Either CommandStoreError MachineWork)
inspectMachineWorkTx machine after limit = atomic do
  let args = object ["machine" .= machine, "after" .= after, "limit" .= (inspectionLimitRows limit + 1), "bound" .= inspectionBound]
  countRow <- row "SELECT coalesce(jsonb_object_agg(state, n), '{}'::jsonb) FROM (SELECT state, count(*) AS n FROM shikigami.machine_commands WHERE machine_id = $1->>'machine' GROUP BY state) c" args
  counted <- maybe (pure Map.empty) commandDecoded countRow
  let count state' = Map.findWithDefault 0 (commandStateText state') (counted :: Map.Map Text Natural)
      commands = CommandCounts {queued = count CommandQueued, delivered = count CommandDelivered, settled = count CommandSettled, refused = count CommandRefused, unresolved = count CommandUnresolved, superseded = count CommandSuperseded}
  unresolvedRows <-
    rows
      "SELECT jsonb_build_object('commandId', command_id, 'class', operation_class, 'state', state, 'issuedAt', enqueued_at) FROM shikigami.machine_commands \
      \WHERE machine_id = $1->>'machine' AND state IN ('delivered', 'unresolved') AND (($1->>'after') IS NULL OR command_id > $1->>'after') ORDER BY command_id LIMIT ($1->>'limit')::int"
      args
  unresolvedPage <- traverse (`commandDecodedWith` parseUnresolved) unresolvedRows
  let unresolved = take (inspectionLimitRows limit) unresolvedPage
      unresolvedNext = if length unresolvedPage > inspectionLimitRows limit then (.commandId) <$> lastMaybe unresolved else Nothing
  fenceRows <- rows "SELECT jsonb_build_object('fence', fence, 'recordedAt', recorded_at) FROM shikigami.machine_fences WHERE machine_id = $1->>'machine' AND applied_at IS NULL ORDER BY recorded_at, workspace_resource, fenced_below LIMIT ($1->>'bound')::int" args
  pendingFences <- traverse (`commandDecodedWith` parsePending) fenceRows
  workspaceRows <-
    rows
      "SELECT envelope FROM (SELECT DISTINCT ON (workspace_resource) workspace_resource, envelope FROM shikigami.machine_commands \
      \WHERE machine_id = $1->>'machine' AND state IN ('queued', 'delivered', 'unresolved') \
      \ORDER BY workspace_resource, (envelope->'binding'->>'epoch')::bigint DESC, enqueued_at DESC) w ORDER BY workspace_resource LIMIT ($1->>'bound')::int"
      args
  workspaces <- traverse (fmap active . (`commandDecodedWith` parseCommand)) workspaceRows
  pure MachineWork {commands, unresolved, unresolvedNext, pendingFences, workspaces}
  where
    inspectionBound = 100 :: Int
    lastMaybe = \case
      [] -> Nothing
      xs -> Just (last xs)
    parseUnresolved = withObject "unresolved command" \fields -> do
      commandId <- fields .: "commandId"
      operationClass <- fields .: "class"
      state <- fields .: "state" >>= either (fail . Text.unpack) pure . parseCommandState
      issuedAt <- fields .: "issuedAt"
      pure UnresolvedCommand {commandId, operationClass, state, issuedAt}
    parsePending = withObject "pending fence" \fields -> do
      fence <- fields .: "fence" >>= parseFence
      recordedAt <- fields .: "recordedAt"
      pure PendingFence {workspace = fence.workspace, fencedBelow = fence.fencedBelow, recordedAt}
    active envelope = ActiveWorkspace {workspace = envelope.binding.workspace, assignment = envelope.binding.assignment, epoch = envelope.binding.epoch}

-- Commands ---------------------------------------------------------------------

-- | Where a relayed command stands. Nothing moves on time alone: absence is
-- 'CommandQueued' or 'CommandDelivered'.
--
-- > CommandQueued     -> CommandDelivered | CommandSuperseded | CommandSettled | CommandRefused | CommandUnresolved
-- > CommandDelivered  -> CommandDelivered (another session) | CommandSettled | CommandRefused | CommandUnresolved | CommandSuperseded
-- > CommandUnresolved -> CommandSettled | CommandRefused   (a later retained receipt)
--
-- 'CommandSuperseded' keeps its state, and a late receipt is kept for
-- accounting only. 'CommandSettled' and 'CommandRefused' are terminal.
data CommandState
  = CommandQueued
  | CommandDelivered
  | CommandSettled
  | CommandRefused
  | CommandUnresolved
  | CommandSuperseded
  deriving stock (Eq, Show, Enum, Bounded)

commandStateText :: CommandState -> Text
commandStateText = \case
  CommandQueued -> "queued"
  CommandDelivered -> "delivered"
  CommandSettled -> "settled"
  CommandRefused -> "refused"
  CommandUnresolved -> "unresolved"
  CommandSuperseded -> "superseded"

parseCommandState :: Text -> Either Text CommandState
parseCommandState value = case filter ((== value) . commandStateText) [minBound .. maxBound] of
  [found] -> Right found
  _ -> Left "unknown command state"

data CommandStoreError
  = -- | The origin already names a command with a different request.
    CommandRequestConflict !MachineCommandId
  | -- | 'MachineRevoked' for a revoked machine.
    CommandRefusedFor !MachineRefusal
  | -- | No enrolled machine has this ID.
    CommandMachineUnknown
  | -- | The session is not the machine's open session.
    CommandNotDeliverable
  | CommandUnknown
  | -- | A receipt whose binding is not the command's, or from another machine.
    CommandReceiptMismatch
  | -- | A different receipt for a command that already has one; the first is kept.
    CommandReceiptConflict
  | -- | A row that does not decode; the transaction is condemned (ADR 0101).
    CorruptCommandRow !Text
  deriving stock (Eq, Show)

commandStoreErrorName :: CommandStoreError -> Text
commandStoreErrorName = \case
  CommandRequestConflict _ -> "command-request-conflict"
  CommandRefusedFor _ -> "command-refused"
  CommandMachineUnknown -> "command-machine-unknown"
  CommandNotDeliverable -> "command-not-deliverable"
  CommandUnknown -> "command-unknown"
  CommandReceiptMismatch -> "command-receipt-mismatch"
  CommandReceiptConflict -> "command-receipt-conflict"
  CorruptCommandRow _ -> "command-corrupt"

data EnqueueOutcome
  = Enqueued !CommandEnvelope
  | -- | The stored envelope, with its original ID, deadline and issue time.
    AlreadyEnqueued !CommandEnvelope
  deriving stock (Eq, Show)

-- | The envelope to wait on, whichever way the enqueue went.
enqueuedEnvelope :: EnqueueOutcome -> CommandEnvelope
enqueuedEnvelope = \case
  Enqueued envelope -> envelope
  AlreadyEnqueued envelope -> envelope

data SettleOutcome
  = -- | The receipt is now retained, and the command is in this state.
    NewlySettled !CommandState
  | -- | The same receipt again; acknowledge it again.
    AlreadySettled
  deriving stock (Eq, Show)

-- | What publication needs for a tool command: the execution, identity,
-- input digest and next work, as the supervisor retains them.
type CommandRouting = ProcessRouting

data CommandView = CommandView
  { envelope :: !CommandEnvelope,
    state :: !CommandState,
    session :: !(Maybe MachineSessionId),
    outcome :: !(Maybe MachineOutcome),
    routing :: !(Maybe CommandRouting),
    enqueuedAt :: !UTCTime,
    deliveredAt :: !(Maybe UTCTime),
    settledAt :: !(Maybe UTCTime),
    publishedAt :: !(Maybe UTCTime)
  }
  deriving stock (Eq, Show)

-- | 1 to 64 rows.
newtype CommandPage = CommandPage Int
  deriving stock (Eq, Show)

mkCommandPage :: Int -> Either Text CommandPage
mkCommandPage rows'
  | rows' >= 1 && rows' <= 64 = Right (CommandPage rows')
  | otherwise = Left "a command page holds 1 to 64 rows"

defaultCommandPage :: CommandPage
defaultCommandPage = CommandPage 16

commandPageRows :: CommandPage -> Int
commandPageRows (CommandPage rows') = rows'

-- | Read only the binding of the exact dispatched attempt. Site control,
-- unrelated assignments and other owners cannot supply the relation.
observeDispatchSites :: AssignmentKey -> AgentIdentity -> [(OperationId, AttemptId)] -> Transaction (Maybe [OperationId])
observeDispatchSites assignment owner pairs
  | length pairs > 32 = pure Nothing
  | null pairs = pure (Just [])
  | otherwise = do
      let input (op, attempt) = object ["key" .= dispatchKey op attempt, "operation" .= op, "attempt" .= attempt]
          params = object ["pairs" .= map input pairs, "assignment" .= assignment, "owner" .= owner]
      matches <-
        Tx.statement
          params
          ( preparable
              """
              SELECT pair->>'operation',
                COALESCE(c.envelope#>'{binding,assignment}'=$1->'assignment'
                AND c.envelope#>'{binding,owner}'=$1->'owner'
                AND c.envelope#>>'{binding,machine}'=c.machine_id
                AND c.envelope#>>'{binding,origin,kind}'='tool-dispatch'
                AND c.envelope#>'{binding,origin,operationId}'=pair->'operation'
                AND c.envelope#>'{binding,origin,attemptId}'=pair->'attempt',false)
              FROM jsonb_array_elements($1->'pairs') pair JOIN shikigami.machine_commands c
                ON c.origin_key=pair->>'key' LIMIT 32
              """
              (E.param (E.nonNullable E.jsonb))
              (D.rowList ((,) <$> D.column (D.nonNullable D.text) <*> D.column (D.nonNullable D.bool)))
          )
      pure (traverse matched matches)
  where
    matched (key, True) = either (const Nothing) Just (parseOperationId key)
    matched _ = Nothing

dispatchKey :: OperationId -> AttemptId -> Text
dispatchKey operation attempt = "dispatch/" <> operationIdText operation <> "/" <> attemptIdText attempt

-- | The convergence key: the operation and attempt of a dispatch, the
-- operation of a control command.
originKey :: CommandOrigin -> Text
originKey = \case
  ToolDispatch operation attempt _ _ -> dispatchKey operation attempt
  SiteControl operation -> "control/" <> operationIdText operation

-- | Over the binding and the operation only, so a redelivered dispatch that
-- built a fresh envelope converges; the command ID, deadline and issue time
-- are excluded.
requestDigest :: CommandBinding -> MachineOperation -> Text
requestDigest binding operation = versionedDigest "shikigami.machine-command-request/1" (object ["binding" .= bindingValue binding, "operation" .= operationValue operation])

-- | The workspace a command acts on, as the fence and supersession tables key it.
workspaceResource :: WorkspaceRef -> Text
workspaceResource ref = workspaceCoordinateText ref.provider <> "/" <> workspaceCoordinateText ref.resource

-- | @LISTEN@ on this channel: a payload is a machine ID when a command is
-- enqueued, and @settled:<command ID>@ when one settles.
commandsChannel :: Text
commandsChannel = "shikigami_machine_commands"

type Commands = ExceptT CommandStoreError Transaction

-- | Enqueue a command, converging on its origin. A revoked machine refuses
-- and nothing changes.
enqueueCommandTx :: CommandEnvelope -> Maybe CommandRouting -> Transaction (Either CommandStoreError EnqueueOutcome)
enqueueCommandTx envelope routing = atomic do
  let binding = envelope.binding
      args =
        object
          [ "command" .= envelope.commandId,
            "machine" .= binding.machine,
            "key" .= originKey binding.origin,
            "digest" .= requestDigest binding envelope.operation,
            "envelope" .= commandValue envelope,
            "enqueuedAt" .= envelope.issuedAt,
            "resource" .= workspaceResource binding.workspace,
            "class" .= operationClass envelope.operation,
            "routing" .= routing
          ]
  status <- row "SELECT to_jsonb(status) FROM shikigami.machines WHERE machine_id = $1->>'machine' FOR SHARE" args >>= traverse commandDecoded
  case status of
    Just Revoked -> throwE (CommandRefusedFor MachineRevoked)
    Just Enrolled -> pure ()
    _ -> throwE CommandMachineUnknown
  inserted <-
    row
      "INSERT INTO shikigami.machine_commands (command_id, machine_id, origin_key, request_digest, envelope, state, enqueued_at, workspace_resource, operation_class, routing) \
      \VALUES ($1->>'command', $1->>'machine', $1->>'key', $1->>'digest', $1->'envelope', 'queued', ($1->>'enqueuedAt')::timestamptz, $1->>'resource', $1->>'class', NULLIF($1->'routing', 'null'::jsonb)) \
      \ON CONFLICT (origin_key) DO NOTHING RETURNING to_jsonb(true)"
      args
  case inserted of
    Just _ -> do
      notify (machineIdText binding.machine)
      pure (Enqueued envelope)
    Nothing -> do
      existing <- row "SELECT jsonb_build_object('digest', request_digest, 'envelope', envelope) FROM shikigami.machine_commands WHERE origin_key = $1->>'key' FOR UPDATE" args >>= maybe (throwE (CorruptCommandRow "origin conflict without a row")) pure
      (storedDigest, stored) <- commandDecodedWith existing (withObject "command" \fields -> (,) <$> fields .: "digest" <*> (fields .: "envelope" >>= parseCommand))
      if storedDigest == requestDigest binding envelope.operation
        then pure (AlreadyEnqueued stored)
        else throwE (CommandRequestConflict stored.commandId)

-- | The machine's commands that this session has not been sent, in enqueue
-- order: queued ones, and delivered ones last sent on another session.
-- Never a superseded one.
deliverableCommandsTx :: MachineId -> MachineSessionId -> CommandPage -> Transaction (Either CommandStoreError [CommandEnvelope])
deliverableCommandsTx machine session page = atomic do
  found <-
    rows
      "SELECT envelope FROM shikigami.machine_commands WHERE machine_id = $1->>'machine' AND (state = 'queued' OR (state = 'delivered' AND session_id IS DISTINCT FROM $1->>'session')) \
      \ORDER BY enqueued_at, command_id LIMIT ($1->>'limit')::int"
      (object ["machine" .= machine, "session" .= session, "limit" .= commandPageRows page])
  traverse (`commandDecodedWith` parseCommand) found

-- | Record that a command was sent on this session. Refused unless the
-- session is its machine's open session; a command that settled meanwhile
-- is left as it is.
markDeliveredTx :: MachineSessionId -> MachineCommandId -> UTCTime -> Transaction (Either CommandStoreError ())
markDeliveredTx session command now = atomic do
  let args = object ["session" .= session, "command" .= command, "now" .= now]
  open <- row "SELECT to_jsonb(true) FROM shikigami.machine_commands c JOIN shikigami.machine_sessions s ON s.machine_id = c.machine_id WHERE c.command_id = $1->>'command' AND s.session_id = $1->>'session' AND s.closed_at IS NULL" args
  unless (isJust open) (throwE CommandNotDeliverable)
  execute "UPDATE shikigami.machine_commands SET state = 'delivered', session_id = $1->>'session', delivered_at = ($1->>'now')::timestamptz WHERE command_id = $1->>'command' AND state IN ('queued', 'delivered')" args

-- | Retain a receipt from this machine. A receipt whose binding differs from
-- the command's is refused and the row is unchanged.
settleCommandTx :: MachineId -> ReceiptEnvelope -> UTCTime -> Transaction (Either CommandStoreError SettleOutcome)
settleCommandTx machine receipt now = atomic do
  let args = object ["command" .= receipt.commandId, "receipt" .= receiptValue receipt, "now" .= now, "refusal" .= refusalOf receipt.outcome]
  found <- row "SELECT jsonb_build_object('envelope', envelope, 'state', state, 'receipt', receipt) FROM shikigami.machine_commands WHERE command_id = $1->>'command' FOR UPDATE" args >>= maybe (throwE CommandUnknown) pure
  (stored, state, retained) <- commandDecodedWith found (withObject "command" \fields -> (,,) <$> (fields .: "envelope" >>= parseCommand) <*> (fields .: "state" >>= either (fail . Text.unpack) pure . parseCommandState) <*> (fields .:? "receipt" >>= traverse parseReceipt))
  unless (stored.binding == receipt.binding && receipt.binding.machine == machine) (throwE CommandReceiptMismatch)
  let same = fmap (.outcome) retained == Just receipt.outcome
      next = case receipt.outcome of
        RefusedByMachine _ -> CommandRefused
        Unresolved -> CommandUnresolved
        _ -> CommandSettled
      settle target = do
        execute
          "UPDATE shikigami.machine_commands SET state = $1->>'state', receipt = $1->'receipt', refusal = NULLIF($1->'refusal', 'null'::jsonb), \
          \settled_at = CASE WHEN $1->>'state' IN ('settled', 'refused') THEN ($1->>'now')::timestamptz ELSE NULL END WHERE command_id = $1->>'command'"
          (withState target args)
        when (target `elem` [CommandSettled, CommandRefused]) (notify ("settled:" <> machineCommandIdText receipt.commandId))
        pure (NewlySettled target)
  case state of
    _ | same -> pure AlreadySettled
    CommandQueued -> settle next
    CommandDelivered -> settle next
    CommandUnresolved -> settle next
    CommandSuperseded
      | isJust retained -> throwE CommandReceiptConflict
      | otherwise -> do
          execute "UPDATE shikigami.machine_commands SET receipt = $1->'receipt', settled_at = ($1->>'now')::timestamptz WHERE command_id = $1->>'command' AND receipt IS NULL" args
          pure (NewlySettled CommandSuperseded)
    CommandSettled -> throwE CommandReceiptConflict
    CommandRefused -> throwE CommandReceiptConflict
  where
    refusalOf = \case
      RefusedByMachine refusal -> Just refusal
      _ -> Nothing
    withState target = \case
      Aeson.Object fields -> Aeson.Object (KeyMap.insert "state" (toJSON (commandStateText target)) fields)
      other -> other

-- | Supersede the workspace's unsettled commands below this epoch.
supersedeCommandsTx :: WorkspaceRef -> StateRevision "worker-owner" -> Transaction (Either CommandStoreError Int)
supersedeCommandsTx workspace epoch = atomic do
  changed <-
    rows
      "UPDATE shikigami.machine_commands SET state = 'superseded' WHERE workspace_resource = $1->>'resource' AND state IN ('queued', 'delivered') \
      \AND (envelope->'binding'->>'epoch')::bigint < ($1->>'epoch')::bigint RETURNING to_jsonb(command_id)"
      (object ["resource" .= workspaceResource workspace, "epoch" .= epoch])
  pure (length changed)

-- | Record a fence for the machine to apply before anything else, and wake
-- its open session, which sends it at once.
recordPendingFenceTx :: MachineId -> FenceEnvelope -> UTCTime -> Transaction (Either CommandStoreError ())
recordPendingFenceTx machine fence now = atomic do
  execute
    "INSERT INTO shikigami.machine_fences (workspace_resource, machine_id, fenced_below, transfer_operation_id, fence, recorded_at) \
    \VALUES ($1->>'resource', $1->>'machine', ($1->>'below')::bigint, $1->>'transfer', $1->'fence', ($1->>'now')::timestamptz) ON CONFLICT DO NOTHING"
    (fenceArgs machine fence now)
  notify (machineIdText machine)

-- | An operator's explicit base for a transfer away from a machine that is
-- gone (plan 122): the successor works in a new workspace at this commit.
data Relocation = Relocation
  { transfer :: !OperationId,
    base :: !(WorkspaceCoordinate "git-object"),
    operator :: !OperatorLabel,
    recordedAt :: !UTCTime
  }
  deriving stock (Eq, Show)

instance ToJSON Relocation where
  toJSON relocation = object ["transfer" .= operationIdText relocation.transfer, "base" .= workspaceCoordinateText relocation.base, "operator" .= operatorLabelText relocation.operator, "recordedAt" .= relocation.recordedAt]

-- | A full commit ID, never a reference: the successor's machine provisions
-- exactly this commit, and only if its approved base reaches it.
parseRelocationBase :: Text -> Either Text (WorkspaceCoordinate "git-object")
parseRelocationBase raw
  | Text.length raw `elem` [40, 64] && Text.all (\c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) raw = Right (workspaceCoordinate raw)
  | otherwise = Left "the base must be a full lowercase commit ID"

-- | Record the base. The same base again converges; another is refused.
recordRelocationTx :: OperationId -> WorkspaceCoordinate "git-object" -> OperatorLabel -> UTCTime -> Transaction (Either MachineStoreError Relocation)
recordRelocationTx transfer base operator now = atomic do
  let args = object ["transfer" .= operationIdText transfer, "base" .= workspaceCoordinateText base, "operator" .= operatorLabelText operator, "now" .= now]
  execute
    "INSERT INTO shikigami.machine_relocations (transfer_operation_id, base, operator, recorded_at) \
    \VALUES ($1->>'transfer', $1->>'base', $1->>'operator', ($1->>'now')::timestamptz) ON CONFLICT DO NOTHING"
    args
  found <- row "SELECT jsonb_build_object('base', base, 'operator', operator, 'recordedAt', recorded_at) FROM shikigami.machine_relocations WHERE transfer_operation_id = $1->>'transfer'" args
  stored <- maybe (throwE (MachineCorrupt "the relocation was not recorded")) pure found
  (storedBase, storedOperator, recordedAt) <- decodedWith stored (withObject "relocation" \fields -> (,,) <$> fields .: "base" <*> fields .: "operator" <*> fields .: "recordedAt")
  unless (storedBase == workspaceCoordinateText base) (throwE RelocationConflict)
  recorded <- either (throwE . MachineCorrupt) pure (parseOperatorLabel storedOperator)
  pure Relocation {transfer, base, operator = recorded, recordedAt}

-- | The explicit base recorded for this transfer, if any.
relocationBaseTx :: OperationId -> Transaction (Either CommandStoreError (Maybe (WorkspaceCoordinate "git-object")))
relocationBaseTx transfer = atomic do
  found <- row "SELECT to_jsonb(base) FROM shikigami.machine_relocations WHERE transfer_operation_id = $1->>'transfer'" (object ["transfer" .= operationIdText transfer])
  traverse (\value -> workspaceCoordinate <$> commandDecoded value) found

-- | The pending fence recorded for this transfer, once it was relocated.
transferFenceTx :: OperationId -> Transaction (Either CommandStoreError (Maybe FenceEnvelope))
transferFenceTx transfer = atomic do
  found <- row "SELECT fence FROM shikigami.machine_fences WHERE transfer_operation_id = $1->>'transfer' ORDER BY recorded_at LIMIT 1" (object ["transfer" .= operationIdText transfer])
  traverse (`commandDecodedWith` parseFence) found

-- | The machine's half of a partition transfer, in one transaction: the
-- fence it applies before anything else when it returns, and the former
-- owner's unsettled commands superseded. Both converge on a retry.
relocateAcrossPartitionTx :: MachineId -> FenceEnvelope -> UTCTime -> Transaction (Either CommandStoreError Int)
relocateAcrossPartitionTx machine fence now = atomic do
  execute
    "INSERT INTO shikigami.machine_fences (workspace_resource, machine_id, fenced_below, transfer_operation_id, fence, recorded_at) \
    \VALUES ($1->>'resource', $1->>'machine', ($1->>'below')::bigint, $1->>'transfer', $1->'fence', ($1->>'now')::timestamptz) ON CONFLICT DO NOTHING"
    (fenceArgs machine fence now)
  changed <-
    rows
      "UPDATE shikigami.machine_commands SET state = 'superseded' WHERE workspace_resource = $1->>'resource' AND state IN ('queued', 'delivered') \
      \AND (envelope->'binding'->>'epoch')::bigint < ($1->>'epoch')::bigint RETURNING to_jsonb(command_id)"
      (object ["resource" .= workspaceResource fence.workspace, "epoch" .= fence.fencedBelow])
  notify (machineIdText machine)
  pure (length changed)

markFenceAppliedTx :: MachineId -> FenceEnvelope -> UTCTime -> Transaction (Either CommandStoreError ())
markFenceAppliedTx machine fence now = atomic do
  execute
    "UPDATE shikigami.machine_fences SET applied_at = ($1->>'now')::timestamptz WHERE workspace_resource = $1->>'resource' AND machine_id = $1->>'machine' AND fenced_below = ($1->>'below')::bigint AND applied_at IS NULL"
    (fenceArgs machine fence now)

-- | The machine's fences not yet applied, oldest first; sent in 'Welcome'.
pendingFencesTx :: MachineId -> Transaction (Either CommandStoreError [FenceEnvelope])
pendingFencesTx machine = atomic do
  found <- rows "SELECT fence FROM shikigami.machine_fences WHERE machine_id = $1->>'machine' AND applied_at IS NULL ORDER BY recorded_at, workspace_resource, fenced_below" (object ["machine" .= machine])
  traverse (`commandDecodedWith` parseFence) found

-- | The operation class a command was enqueued with.
commandClassTx :: MachineCommandId -> Transaction (Either CommandStoreError (Maybe OperationClass))
commandClassTx command = atomic do
  found <- row "SELECT to_jsonb(operation_class) FROM shikigami.machine_commands WHERE command_id = $1->>'command'" (object ["command" .= command])
  traverse commandDecoded found

inspectCommandTx :: MachineCommandId -> Transaction (Either CommandStoreError (Maybe CommandView))
inspectCommandTx command = inspectWhere "command_id = $1->>'command'" (object ["command" .= command])

-- | The command that converged on this origin, if one was enqueued.
inspectOriginTx :: CommandOrigin -> Transaction (Either CommandStoreError (Maybe CommandView))
inspectOriginTx origin = inspectWhere "origin_key = $1->>'key'" (object ["key" .= originKey origin])

inspectWhere :: Text -> Value -> Transaction (Either CommandStoreError (Maybe CommandView))
inspectWhere condition args = atomic do
  found <-
    row
      ( "SELECT jsonb_build_object('envelope', envelope, 'state', state, 'session', session_id, 'receipt', receipt, 'routing', routing, \
        \'enqueuedAt', enqueued_at, 'deliveredAt', delivered_at, 'settledAt', settled_at, 'publishedAt', published_at) \
        \FROM shikigami.machine_commands WHERE "
          <> condition
      )
      args
  traverse (`commandDecodedWith` parseView) found
  where
    parseView = withObject "command" \fields -> do
      envelope <- fields .: "envelope" >>= parseCommand
      state <- fields .: "state" >>= either (fail . Text.unpack) pure . parseCommandState
      session <- fields .:? "session"
      outcome <- fields .:? "receipt" >>= traverse (fmap (.outcome) . parseReceipt)
      routing <- fields .:? "routing"
      enqueuedAt <- fields .: "enqueuedAt"
      deliveredAt <- fields .:? "deliveredAt"
      settledAt <- fields .:? "settledAt"
      publishedAt <- fields .:? "publishedAt"
      pure CommandView {envelope, state, session, outcome, routing, enqueuedAt, deliveredAt, settledAt, publishedAt}

-- | Settled, refused or late-superseded commands not yet published, oldest first.
unpublishedSettlementsTx :: CommandPage -> Transaction (Either CommandStoreError [MachineCommandId])
unpublishedSettlementsTx page = atomic do
  found <- rows "SELECT to_jsonb(command_id) FROM shikigami.machine_commands WHERE published_at IS NULL AND settled_at IS NOT NULL ORDER BY settled_at, command_id LIMIT ($1->>'limit')::int" (object ["limit" .= commandPageRows page])
  traverse commandDecoded found

-- | Idempotent.
markPublishedTx :: MachineCommandId -> UTCTime -> Transaction (Either CommandStoreError ())
markPublishedTx command now = atomic do
  execute "UPDATE shikigami.machine_commands SET published_at = ($1->>'now')::timestamptz WHERE command_id = $1->>'command' AND settled_at IS NOT NULL AND published_at IS NULL" (object ["command" .= command, "now" .= now])

fenceArgs :: MachineId -> FenceEnvelope -> UTCTime -> Value
fenceArgs machine fence now = object ["fence" .= fenceValue fence, "machine" .= machine, "resource" .= workspaceResource fence.workspace, "below" .= fence.fencedBelow, "transfer" .= fence.transfer, "now" .= now]

notify :: Text -> Commands ()
notify payload = void (row "SELECT '{}'::jsonb FROM (SELECT pg_notify($1->>'channel', $1->>'payload')) n" (object ["channel" .= commandsChannel, "payload" .= payload]))

commandDecoded :: (FromJSON a) => Value -> Commands a
commandDecoded value = commandDecodedWith value parseJSON

commandDecodedWith :: Value -> (Value -> Parser a) -> Commands a
commandDecodedWith value parser = either (throwE . CorruptCommandRow . Text.pack) pure (parseEither parser value)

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
atomic :: ExceptT e Transaction a -> Transaction (Either e a)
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

row :: Text -> Value -> ExceptT e Transaction (Maybe Value)
row sql value = lift (Tx.statement value (preparable sql (E.param (E.nonNullable E.jsonb)) (D.rowMaybe (D.column (D.nonNullable D.jsonb)))))

rows :: Text -> Value -> ExceptT e Transaction [Value]
rows sql value = lift (Tx.statement value (preparable sql (E.param (E.nonNullable E.jsonb)) (D.rowList (D.column (D.nonNullable D.jsonb)))))

execute :: Text -> Value -> ExceptT e Transaction ()
execute sql value = lift (Tx.statement value (preparable sql (E.param (E.nonNullable E.jsonb)) D.noResult))
