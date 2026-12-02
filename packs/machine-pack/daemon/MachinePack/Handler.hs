-- | The daemon's command handler (plan 120, Milestone 4): it admits or
-- refuses each command against the local policy, records the decision in
-- the ledger, and hands admitted commands to the executor queue. It never
-- executes anything; plan 121's executor pool consumes the queue.
module MachinePack.Handler
  ( HandlerEnv (..),
    machineHandler,
    reloadPolicy,
    admittedQueueCapacity,
  )
where

import Control.Concurrent.MVar (MVar, withMVar)
import Control.Concurrent.STM (TBQueue, atomically, isFullTBQueue, writeTBQueue)
import Data.Aeson ((.=))
import Data.IORef (IORef, readIORef, writeIORef)
import Data.Text (Text)
import Data.Time (getCurrentTime)
import MachinePack.Admission (AdmittedCommand, admitCommand)
import MachinePack.Client (MachineSessionHandler (..))
import MachinePack.Ledger
import MachinePack.Policy (MachinePolicy)
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Log qualified as Log

data HandlerEnv = HandlerEnv
  { -- | Swapped by 'reloadPolicy' under the lock.
    policy :: !(IORef MachinePolicy),
    self :: !MachineId,
    ledger :: !Ledger,
    -- | Held for a whole decision, so two commands cannot both see room
    -- under a ceiling.
    lock :: !(MVar ()),
    -- | Consumed by plan 121's executor pool.
    admitted :: !(TBQueue AdmittedCommand),
    sendReceipt :: !(ReceiptEnvelope -> IO ()),
    -- | A ledger error stops the daemon: a corrupt ledger is never worked
    -- around.
    fatal :: !(LedgerError -> IO ()),
    logger :: !Log.Logger
  }

-- | The ledger's command bound: 'LedgerFull' refuses before the queue could
-- fill, so a write never blocks.
admittedQueueCapacity :: Int
admittedQueueCapacity = maxCommands

machineHandler :: HandlerEnv -> MachineSessionHandler
machineHandler env =
  MachineSessionHandler
    { onSessionOpened = const (pure ()),
      onCommand = withMVar env.lock . const . decide env,
      onFence = \fence -> withMVar env.lock \_ -> do
        ledgerStep env (applyFence env.ledger Nothing fence)
        Log.logInfo env.logger "machine.fence.applied" ["epoch" .= fence.fencedBelow],
      onAck = ledgerStep env . recordAck env.ledger
    }

decide :: HandlerEnv -> CommandEnvelope -> IO ()
decide env envelope =
  lookupCommand env.ledger envelope.commandId >>= \case
    KnownWithReceipt receipt -> env.sendReceipt receipt
    KnownInProgress -> Log.logInfo env.logger "machine.command.duplicate" ["operation.class" .= operationClass envelope.operation]
    Unknown -> do
      policy <- readIORef env.policy
      state <- admissionState env.ledger env.self
      now <- getCurrentTime
      case admitCommand policy state now envelope of
        Left refusal -> refuse refusal
        Right command -> do
          full <- atomically (isFullTBQueue env.admitted)
          if full
            then refuse (CeilingExceeded ConcurrentCommands)
            else
              recordAdmitted env.ledger command >>= \case
                Left LedgerFull -> refuse (CeilingExceeded ConcurrentCommands)
                Left problem -> env.fatal problem
                Right () -> do
                  atomically (writeTBQueue env.admitted command)
                  Log.logInfo env.logger "machine.command.admitted" ["operation.class" .= operationClass envelope.operation]
  where
    refuse refusal = do
      let receipt = ReceiptEnvelope {commandId = envelope.commandId, binding = envelope.binding, outcome = RefusedByMachine refusal}
      Log.logInfo env.logger "machine.command.refused" ["refusal.kind" .= refusalKind refusal, "operation.class" .= operationClass envelope.operation]
      recordReceipt env.ledger receipt >>= \case
        -- A full ledger cannot retain the refusal; it is sent unrecorded.
        Left LedgerFull -> env.sendReceipt receipt {outcome = RefusedByMachine (CeilingExceeded ConcurrentCommands)}
        Left problem -> env.fatal problem
        Right () -> env.sendReceipt receipt

-- | Swap the policy under the handler's lock, so no admission sees half a
-- change. Commands admitted before keep their admission.
reloadPolicy :: HandlerEnv -> MachinePolicy -> IO ()
reloadPolicy env next = withMVar env.lock \_ -> writeIORef env.policy next

ledgerStep :: HandlerEnv -> IO (Either LedgerError ()) -> IO ()
ledgerStep env action = action >>= either env.fatal pure

refusalKind :: MachineRefusal -> Text
refusalKind = \case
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
