{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultiWayIf #-}

-- | The daemon's host (plan 121, Milestone 1): it executes admitted
-- commands on a bounded pool, retains every receipt in the ledger before it
-- is sent, resends unacknowledged receipts when a session opens, and
-- re-executes at start what was admitted without a receipt.
--
-- Commands for one workspace run one at a time. Under that lock every
-- command re-reads the workspace's fence and its deadline before any
-- effect. Fencing and write admission are answered here; every other
-- operation goes to the 'Backend'.
module MachinePack.Host
  ( HostEnv (..),
    Backend (..),
    Execution (..),
    RecordCorrupt (..),
    HostEvent (..),
    logHostEvent,
    Host,
    withHost,
    setSender,
    resendUnacknowledged,
    executeAdmitted,
    outcomeName,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (mapConcurrently_, replicateConcurrently_, withAsync)
import Control.Concurrent.STM (TBQueue, TVar, atomically, check, modifyTVar', newTVarIO, readTBQueue, readTVar)
import Control.Exception (Exception, SomeAsyncException, SomeException, bracket_, fromException, throwIO, try)
import Control.Monad (forM, forever)
import Data.Aeson (toJSON, (.=))
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Maybe (catMaybes)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Time (UTCTime)
import MachinePack.Admission (AdmissionState (..), AdmittedCommand, AppliedFence (..), admitCommand, appliedFence)
import MachinePack.Ledger
import MachinePack.Policy (MachinePolicy)
import MachinePack.Protocol
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Log qualified as Log
import Shikigami.Trust.LocalOperator.Approvals (MachineCeilings (..), commandConcurrencyNumber)
import Shikigami.WorkerSession.Input (providerReceiptFor)
import Shikigami.WorkerSession.Transfer (FenceOutcome (..), FenceProof (..), TransferIntent (..), transferFingerprint)
import Shikigami.Workspace.Reference (WorkspaceRef)

data HostEnv = HostEnv
  { machine :: !MachineId,
    -- | The current policy; recovery admits again under it.
    policy :: !(IO MachinePolicy),
    ledger :: !Ledger,
    backend :: !Backend,
    clock :: !(IO UTCTime),
    emit :: !(HostEvent -> IO ()),
    -- | A ledger that cannot retain a receipt stops the daemon.
    fatal :: !(LedgerError -> IO ()),
    -- | Runs after a receipt is retained and before it is sent. The daemon
    -- passes a no-op; a test stops the host there.
    afterRetained :: !(MachineCommandId -> IO ())
  }

-- | How a machine performs the workspace operations its containment allows.
data Backend = Backend
  { containment :: !ContainmentProfile,
    -- | Every operation but 'FenceOwner' and 'AdmitWrite'. Must be
    -- idempotent: recovery runs it again for a command without a receipt.
    -- It runs under the workspace's lock; a launch returns 'Settling' so
    -- that the wait for its process happens after the lock is released.
    run :: !(AdmittedCommand -> IO Execution),
    -- | Settle every running process of the workspace before a fence.
    settle :: !(WorkspaceRef -> IO (Either Text ())),
    -- | At start, for a command admitted without a receipt: the wait for
    -- the effect it already started (a launched process), or 'Nothing' when
    -- it started none and runs again. A resumed command is never admitted
    -- or launched again; its settled outcome becomes its receipt, even
    -- after its deadline. Throws 'RecordCorrupt' for a record that does not
    -- decode.
    resume :: !(CommandEnvelope -> IO (Maybe (IO MachineOutcome)))
  }

-- | A backend's durable record of a started effect that does not decode.
-- The daemon stops on it, as on a corrupt ledger record: relaunching could
-- run a command twice.
newtype RecordCorrupt = RecordCorrupt FilePath
  deriving stock (Show)

instance Exception RecordCorrupt

-- | A backend's answer under the workspace lock: an outcome, or the wait
-- that produces it, which the host runs after releasing the lock so other
-- commands for the workspace (an observation, a cancellation, a fence) can
-- proceed meanwhile.
data Execution = Finished !MachineOutcome | Settling !(IO MachineOutcome)

-- | What the host reports. None carries a path, content or argument.
data HostEvent
  = ReceiptRetained !MachineCommandId !OperationClass !Text
  | ReceiptSent !MachineCommandId
  | HostRefused !MachineCommandId !OperationClass !MachineRefusal
  | ExecutionFailed !MachineCommandId !OperationClass
  | LedgerFailed !MachineCommandId
  | Resent !MachineSessionId !Natural
  | Recovered !Natural
  | -- | A backend record that does not decode, by its local path.
    RecordCorrupted !FilePath
  deriving stock (Eq, Show)

logHostEvent :: Log.Logger -> HostEvent -> IO ()
logHostEvent logger = \case
  ReceiptRetained command class' outcome -> Log.logInfo logger "machine.host.receipt_retained" ["command" .= command, "operation.class" .= class', "outcome" .= outcome]
  ReceiptSent command -> Log.logInfo logger "machine.host.receipt_sent" ["command" .= command]
  HostRefused command class' refusal -> Log.logInfo logger "machine.host.refused" ["command" .= command, "operation.class" .= class', "refusal" .= refusal]
  ExecutionFailed command class' -> Log.logWarn logger "machine.host.execution_failed" ["command" .= command, "operation.class" .= class']
  LedgerFailed command -> Log.logError logger "machine.host.ledger_failed" ["command" .= command]
  Resent session count -> Log.logInfo logger "machine.host.resent" ["session" .= session, "count" .= count]
  Recovered count -> Log.logInfo logger "machine.host.recovered" ["count" .= count]
  RecordCorrupted path -> Log.logError logger "machine.host.record_corrupt" ["path" .= path]

data Host = Host
  { env :: !HostEnv,
    busy :: !(TVar (Set.Set WorkspaceRef)),
    sender :: !(IORef (ReceiptEnvelope -> IO ()))
  }

-- | Re-execute the commands admitted without a receipt, in admission
-- order, then run the pool over the queue (as many workers as the policy's
-- concurrent-command ceiling) while the action runs. Until 'setSender', a
-- receipt is retained and not sent; 'resendUnacknowledged' sends it.
withHost :: HostEnv -> [CommandEnvelope] -> TBQueue AdmittedCommand -> (Host -> IO a) -> IO a
withHost env inProgress queue action = do
  busy <- newTVarIO Set.empty
  sender <- newIORef (\_ -> pure ())
  let host = Host {env, busy, sender}
  resumed <- recover host inProgress
  policy <- env.policy
  let workers = max 1 (fromIntegral (commandConcurrencyNumber policy.ceilings.concurrentCommands))
  withAsync (mapConcurrently_ id resumed) \_ ->
    withAsync (replicateConcurrently_ workers (forever (atomically (readTBQueue queue) >>= process host))) \_ -> action host

setSender :: Host -> (ReceiptEnvelope -> IO ()) -> IO ()
setSender host = writeIORef host.sender

-- | Send every retained receipt without an acknowledgement. The daemon's
-- @onSessionOpened@ calls it; nothing else resends.
resendUnacknowledged :: Host -> MachineSessionId -> IO Natural
resendUnacknowledged host session = do
  receipts <- unacknowledgedReceipts host.env.ledger
  send <- readIORef host.sender
  mapM_ send receipts
  let count = fromIntegral (length receipts)
  host.env.emit (Resent session count)
  pure count

-- | In admission order: a command whose effect already started resumes its
-- wait; any other is admitted again and runs its locked part. Returns the
-- waits, which run beside the pool so a long process does not hold the
-- session back.
recover :: Host -> [CommandEnvelope] -> IO [IO ()]
recover host inProgress = do
  waits <- forM inProgress \envelope -> do
    let class' = operationClass envelope.operation
    try (host.env.backend.resume envelope) >>= \case
      Left (RecordCorrupt path) -> Nothing <$ corrupt host path
      Right (Just wait) -> pure (Just (complete host envelope class' (Settling wait)))
      Right Nothing -> do
        policy <- host.env.policy
        state <- admissionState host.env.ledger host.env.machine
        now <- host.env.clock
        -- The command already counts as in flight; it is admitted again,
        -- not added.
        case admitCommand policy AdmissionState {machine = state.machine, fences = state.fences, inFlight = 0, provisioned = state.provisioned} now envelope of
          Left refusal -> Nothing <$ finish host envelope class' (RefusedByMachine refusal)
          Right command ->
            start host command >>= \case
              Finished outcome -> Nothing <$ finish host envelope class' outcome
              settling -> pure (Just (complete host envelope class' settling))
  host.env.emit (Recovered (fromIntegral (length inProgress)))
  pure (catMaybes waits)

process :: Host -> AdmittedCommand -> IO ()
process host command = start host command >>= complete host command.envelope command.operationClass

-- | The command's part under its workspace lock.
start :: Host -> AdmittedCommand -> IO Execution
start host command = do
  let envelope = command.envelope
      workspace = envelope.binding.workspace
  exclusively host workspace do
    state <- admissionState host.env.ledger host.env.machine
    now <- host.env.clock
    let stale = case appliedFence workspace state.fences of
          Just applied -> envelope.binding.epoch < applied.fencedBelow && not command.retriedFence
          Nothing -> False
    if
      | stale -> pure (Finished (RefusedByMachine StaleEpoch))
      | envelope.deadline <= now -> pure (Finished (RefusedByMachine DeadlinePassed))
      | otherwise -> guarded host envelope command.operationClass (executeLocked host.env command)

-- | Wait for a settling command outside the lock, then retain and send its
-- receipt.
complete :: Host -> CommandEnvelope -> OperationClass -> Execution -> IO ()
complete host envelope class' execution = do
  outcome <- case execution of
    Finished outcome -> pure outcome
    Settling wait ->
      guarded host envelope class' (Finished <$> wait) >>= \case
        Finished outcome -> pure outcome
        Settling hold -> hold
  finish host envelope class' outcome

-- | A failed execution is 'Unresolved'. A corrupt backend record stops the
-- daemon and holds its command with no receipt: the record stays for the
-- operator, and the command is examined again at the next start.
guarded :: Host -> CommandEnvelope -> OperationClass -> IO Execution -> IO Execution
guarded host envelope class' work =
  try work >>= \case
    Right execution -> pure execution
    Left (problem :: SomeException)
      | Just (_ :: SomeAsyncException) <- fromException problem -> throwIO problem
      | Just (RecordCorrupt path) <- fromException problem -> do
          corrupt host path
          pure (Settling untilStopped)
      | otherwise -> do
          host.env.emit (ExecutionFailed envelope.commandId class')
          pure (Finished Unresolved)

-- | Never returns; 'withHost' cancels it when the daemon stops.
untilStopped :: IO MachineOutcome
untilStopped = forever (threadDelay maxBound)

corrupt :: Host -> FilePath -> IO ()
corrupt host path = do
  host.env.emit (RecordCorrupted path)
  host.env.fatal (LedgerCorrupt path)

-- | Retain, then send.
finish :: Host -> CommandEnvelope -> OperationClass -> MachineOutcome -> IO ()
finish host envelope class' outcome = do
  let receipt = ReceiptEnvelope {commandId = envelope.commandId, binding = envelope.binding, outcome}
  recordReceipt host.env.ledger receipt >>= \case
    Left problem -> do
      host.env.emit (LedgerFailed envelope.commandId)
      host.env.fatal problem
    Right () -> do
      host.env.emit (ReceiptRetained envelope.commandId class' (outcomeName outcome))
      case outcome of
        RefusedByMachine refusal -> host.env.emit (HostRefused envelope.commandId class' refusal)
        _ -> pure ()
      host.env.afterRetained envelope.commandId
      send <- readIORef host.sender
      send receipt
      host.env.emit (ReceiptSent envelope.commandId)

exclusively :: Host -> WorkspaceRef -> IO a -> IO a
exclusively host workspace =
  bracket_
    (atomically (readTVar host.busy >>= check . not . Set.member workspace >> modifyTVar' host.busy (Set.insert workspace)))
    (atomically (modifyTVar' host.busy (Set.delete workspace)))

-- | One admitted command to its outcome, including the wait for a launched
-- process.
executeAdmitted :: HostEnv -> AdmittedCommand -> IO MachineOutcome
executeAdmitted env command =
  executeLocked env command >>= \case
    Finished outcome -> pure outcome
    Settling wait -> wait

executeLocked :: HostEnv -> AdmittedCommand -> IO Execution
executeLocked env command = case command.envelope.operation of
  FenceOwner intent -> Finished <$> fence env command intent
  AdmitWrite _ -> pure (Finished (WriteAdmitted True))
  _ -> env.backend.run command

-- | Settle the workspace, retain the fence, and answer with its proof. A
-- retry for the transfer that set the fence is answered with the outcome
-- its first command retained.
fence :: HostEnv -> AdmittedCommand -> TransferIntent -> IO MachineOutcome
fence env command intent = do
  retained <-
    if command.retriedFence
      then
        fenceOutcomeCommand env.ledger binding.workspace >>= \case
          Just earlier
            | earlier /= command.envelope.commandId ->
                lookupCommand env.ledger earlier >>= \case
                  KnownWithReceipt receipt -> pure (Just receipt.outcome)
                  _ -> pure Nothing
          _ -> pure Nothing
      else pure Nothing
  case retained of
    Just outcome -> pure outcome
    Nothing
      | intent.workspace /= binding.workspace || intent.oldEpoch /= binding.epoch || intent.newEpoch <= intent.oldEpoch -> pure (RefusedByMachine MalformedCommand)
      | otherwise ->
          env.backend.settle binding.workspace >>= \case
            Left _ -> pure (Fenced FenceUnresolved)
            Right () ->
              applyFence env.ledger (Just command.envelope.commandId) FenceEnvelope {workspace = intent.workspace, fencedBelow = intent.newEpoch, transfer = intent.operationId} >>= \case
                Left problem -> env.fatal problem >> pure Unresolved
                Right () ->
                  pure
                    ( Fenced
                        ( FencedAndSettled
                            FenceProof
                              { format = V1,
                                workspace = intent.workspace,
                                operationId = intent.operationId,
                                fingerprint = transferFingerprint intent,
                                oldEpoch = intent.oldEpoch,
                                newEpoch = intent.newEpoch,
                                receipt = providerReceiptFor "shikigami.machine-fence/1" (toJSON (binding.bindingDigest, intent))
                              }
                        )
                    )
  where
    binding = command.envelope.binding

-- | The outcome's constructor, for logs.
outcomeName :: MachineOutcome -> Text
outcomeName = \case
  Provisioned _ _ -> "provisioned"
  FileRead {} -> "file-read"
  FilesListed _ _ -> "files-listed"
  FileReplaced _ -> "file-replaced"
  ProcessObserved _ _ -> "process-observed"
  GitObserved {} -> "git-observed"
  GitCommitted _ -> "git-committed"
  Integrated _ _ -> "integrated"
  Fenced _ -> "fenced"
  WriteAdmitted _ -> "write-admitted"
  CleanedUp -> "cleaned-up"
  RefusedByMachine _ -> "refused"
  Unresolved -> "unresolved"
