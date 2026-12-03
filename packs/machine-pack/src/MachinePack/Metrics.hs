-- | The machine pack's gauges and counters (plan 123, Milestone 2).
--
-- Gauges are levels a worker composing the pack samples every fifteen
-- seconds, each one aggregate query. Counters are events the gateway
-- records. Every attribute value comes from a total function over a closed
-- sum and drops its payload, so no machine name, identifier, path or error
-- text reaches an attribute; a machine's own age is read through
-- @machines list@, never exported.
module MachinePack.Metrics
  ( machineGauges,
    SessionTransition (..),
    countSession,
    countReceipt,
    operationClassLabel,
    refusalKindLabel,
    outcomeKindLabel,
  )
where

import Data.Int (Int64)
import Data.Text (Text)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import MachinePack.Protocol (MachineOutcome (..))
import MachinePack.Store (SessionCloseReason, sessionCloseReasonText)
import MachinePack.Types (MachineRefusal (..), OperationClass, operationClassText)
import Shikigami.Pack.Sdk (PackGauge (..), PackMetrics (..), runTransactionNoRetry)

-- | The pack's eight levels.
machineGauges :: [PackGauge]
machineGauges =
  [ gauge "sessions.open" "SELECT count(*) FROM shikigami.machine_sessions WHERE closed_at IS NULL",
    gauge "machines.enrolled" "SELECT count(*) FROM shikigami.machines WHERE status = 'enrolled'",
    gauge "machines.disconnected" ("SELECT count(*) FROM shikigami.machines m WHERE " <> disconnected),
    -- Since the newest session closed, or since enrollment when none ever
    -- opened; 0 when every enrolled machine is connected.
    gauge
      "machines.disconnected.oldest_seconds"
      ( "SELECT coalesce(max(extract(epoch FROM now() - coalesce((SELECT max(s.closed_at) FROM shikigami.machine_sessions s WHERE s.machine_id = m.machine_id), m.enrolled_at)))::bigint, 0) \
        \FROM shikigami.machines m WHERE "
          <> disconnected
      ),
    gauge "commands.queued" "SELECT count(*) FROM shikigami.machine_commands WHERE state = 'queued'",
    gauge "commands.delivered" "SELECT count(*) FROM shikigami.machine_commands WHERE state = 'delivered'",
    gauge "commands.unresolved" "SELECT count(*) FROM shikigami.machine_commands WHERE state = 'unresolved'",
    gauge "fences.pending" "SELECT count(*) FROM shikigami.machine_fences WHERE applied_at IS NULL"
  ]
  where
    disconnected = "m.status = 'enrolled' AND NOT EXISTS (SELECT 1 FROM shikigami.machine_sessions s WHERE s.machine_id = m.machine_id AND s.closed_at IS NULL)"
    gauge name sql =
      PackGauge
        { name,
          sample = \_ -> Right . Just <$> runTransactionNoRetry (level sql)
        }

level :: Text -> Transaction Int64
level sql = Tx.statement () (preparable sql E.noParams (D.singleRow (D.column (D.nonNullable D.int8))))

-- | A session's opening, closing or refusal at the gateway.
data SessionTransition = OpenedSession | ClosedSession !SessionCloseReason | RefusedSession
  deriving stock (Eq, Show)

-- | Event @session@ with @transition@, and @reason@ when closed.
countSession :: PackMetrics -> SessionTransition -> IO ()
countSession metrics = \case
  OpenedSession -> metrics.count "session" [("transition", "opened")]
  ClosedSession reason -> metrics.count "session" [("transition", "closed"), ("reason", sessionCloseReasonText reason)]
  RefusedSession -> metrics.count "session" [("transition", "refused")]

-- | Event @receipt@ with @operation.class@ and @outcome@; a refusal also
-- counts event @refusal@ with its kind.
countReceipt :: PackMetrics -> OperationClass -> MachineOutcome -> IO ()
countReceipt metrics class' outcome = do
  metrics.count "receipt" [("operation.class", operationClassLabel class'), ("outcome", outcomeKindLabel outcome)]
  case outcome of
    RefusedByMachine refusal -> metrics.count "refusal" [("operation.class", operationClassLabel class'), ("refusal.kind", refusalKindLabel refusal)]
    _ -> pure ()

operationClassLabel :: OperationClass -> Text
operationClassLabel = operationClassText

-- | The refusal's kind alone: a ceiling's kind and a class are dropped.
refusalKindLabel :: MachineRefusal -> Text
refusalKindLabel = \case
  OutsidePolicy _ -> "outside-policy"
  WrongMachine -> "wrong-machine"
  StaleEpoch -> "stale-epoch"
  UnknownRepository -> "unknown-repository"
  PrincipalNotApproved -> "principal-not-approved"
  UnqualifiedContainment -> "unqualified-containment"
  CeilingExceeded _ -> "ceiling-exceeded"
  DeadlinePassed -> "deadline-passed"
  MalformedCommand -> "malformed-command"
  MachineRevoked -> "machine-revoked"
  PathUnavailable -> "path-unavailable"

outcomeKindLabel :: MachineOutcome -> Text
outcomeKindLabel = \case
  Provisioned {} -> "provisioned"
  FileRead {} -> "file-read"
  FilesListed {} -> "files-listed"
  FileReplaced {} -> "file-replaced"
  ProcessObserved {} -> "process-observed"
  GitObserved {} -> "git-observed"
  GitCommitted {} -> "git-committed"
  Integrated {} -> "integrated"
  Fenced {} -> "fenced"
  WriteAdmitted {} -> "write-admitted"
  CleanedUp -> "cleaned-up"
  RefusedByMachine {} -> "refused"
  Unresolved -> "unresolved"
