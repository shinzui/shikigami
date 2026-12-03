-- | The daemon's crash-safe ledger (plan 120, Milestone 3; ADR 0138): the
-- fences it applied, the commit each workspace was provisioned at, and the
-- commands it admitted with their receipts until the gateway acknowledges
-- them.
--
-- It shares the state directory of "MachinePack.Identity" and never touches
-- the identity files:
--
-- > <state>/
-- >   ledger.lock                exclusive lock while the daemon runs
-- >   workspaces/<key>.json      fence, transfer, fence command, provisioned commit
-- >   commands/<commandId>/
-- >     admitted.json            the admitted envelope and admittedAt
-- >     receipt.json             the receipt, once produced or refused
-- >     ack                      empty marker once the central side acknowledged
--
-- Every write goes through "MachinePack.Durable". Recovery decodes every
-- record and refuses to start on any it cannot read; it never deletes one.
module MachinePack.Ledger
  ( Ledger,
    LedgerState (..),
    Known (..),
    LedgerError (..),
    renderLedgerError,
    openLedger,
    closeLedger,
    recoverLedger,
    LedgerSummary (..),
    summarizeLedger,
    lookupCommand,
    recordAdmitted,
    recordReceipt,
    recordAck,
    applyFence,
    fenceOutcomeCommand,
    admissionState,
    unacknowledgedReceipts,
    maxCommands,
    maxWorkspaces,
    workspaceKey,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar, newMVar, readMVar)
import Control.Exception (Exception, IOException, catch, throwIO, try)
import Control.Monad (forM, forM_, when)
import Data.Aeson (Value, object, withObject, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, isJust, isNothing)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import GHC.IO.Handle.Lock (LockMode (..), hTryLock)
import MachinePack.Admission (AdmissionState (..), AdmittedCommand, AppliedFence (..), FenceView, emptyFences, raiseFence)
import MachinePack.Bounds (ledgerRecordBytes)
import MachinePack.Durable (isTemporaryName, publishFile, syncDirectory)
import MachinePack.Protocol
import MachinePack.Types (MachineCommandId, MachineId, machineCommandIdText, parseMachineCommandId)
import Numeric.Natural (Natural)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (OperationId)
import Shikigami.StateRevision (StateRevision)
import Shikigami.Workspace.Reference (WorkspaceRef)
import Shikigami.Workspace.Value (WorkspaceCoordinate)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, getFileSize, listDirectory, removeDirectoryRecursive, removeFile)
import System.FilePath (takeExtension, (</>))
import System.IO (Handle, hClose)
import System.IO.Error (isAlreadyInUseError, isDoesNotExistError)
import System.Posix.IO (OpenMode (..), cloexec, closeFd, creat, defaultFileFlags, fdToHandle, openFd)

-- | At most this many command directories; beyond it a new command is
-- 'LedgerFull'.
maxCommands :: Int
maxCommands = 4096

-- | At most this many workspace records.
maxWorkspaces :: Int
maxWorkspaces = 65536

data LedgerError
  = -- | A record that fails to decode, exceeds the bound, names another
    -- command, or a command directory with neither envelope nor receipt.
    LedgerCorrupt !FilePath
  | -- | Another daemon holds the ledger lock.
    LedgerBusy
  | LedgerUnavailable !Text
  | LedgerFull
  | LedgerRecordTooLarge
  deriving stock (Eq, Show)

renderLedgerError :: LedgerError -> Text
renderLedgerError = \case
  LedgerCorrupt path -> "the ledger record " <> Text.pack path <> " cannot be read; move the state directory aside to inspect it"
  LedgerBusy -> "another shikigami-machine holds this state directory's ledger"
  LedgerUnavailable detail -> "the ledger is unavailable: " <> detail
  LedgerFull -> "the ledger holds its maximum number of records"
  LedgerRecordTooLarge -> "the record exceeds the ledger's record bound"

data Known = Unknown | KnownInProgress | KnownWithReceipt !ReceiptEnvelope
  deriving stock (Eq, Show)

data LedgerState = LedgerState
  { fences :: !FenceView,
    provisioned :: !(Map WorkspaceRef (WorkspaceCoordinate "git-object")),
    -- | Admitted, with no receipt.
    inProgress :: ![CommandEnvelope],
    -- | A receipt, with no acknowledgement; the daemon resends these.
    unacknowledged :: ![ReceiptEnvelope]
  }

data WorkspaceRecord = WorkspaceRecord
  { fence :: !(Maybe AppliedFence),
    fenceCommand :: !(Maybe MachineCommandId),
    commit :: !(Maybe (WorkspaceCoordinate "git-object"))
  }

data CommandRecord = CommandRecord {envelope :: !(Maybe CommandEnvelope), receipt :: !(Maybe ReceiptEnvelope)}

data Memory = Memory {workspaces :: !(Map WorkspaceRef WorkspaceRecord), commands :: !(Map MachineCommandId CommandRecord)}

-- | The open ledger: its root, the held lock and the recovered records.
data Ledger = Ledger !FilePath !Handle !(MVar Memory)

-- Opening and recovery -------------------------------------------------------------

-- | Take the lock, then recover.
openLedger :: FilePath -> IO (Either LedgerError (Ledger, LedgerState))
openLedger root = do
  prepared <- try do
    createDirectoryIfMissing False (root </> "workspaces")
    createDirectoryIfMissing False (root </> "commands")
  case prepared of
    Left (problem :: IOException) -> pure (Left (LedgerUnavailable (Text.pack (show problem))))
    Right () ->
      acquireLock (root </> "ledger.lock") lockAttempts >>= \case
        Left problem -> pure (Left problem)
        Right handle ->
          recoverMemory root >>= \case
            Left problem -> hClose handle >> pure (Left problem)
            Right memory -> do
              cell <- newMVar memory
              pure (Right (Ledger root handle cell, stateOf memory))

-- | Attempts at the lock, 20 ms apart: one second of grace.
lockAttempts :: Int
lockAttempts = 50

-- | Take the exclusive lock. The descriptor is close-on-exec, so a spawned
-- process never keeps it after its exec. A child between fork and exec
-- still holds it for a moment, so contention is retried for one second
-- before it is 'LedgerBusy'. A second open in this process meets GHC's own
-- file lock, which is contention too.
acquireLock :: FilePath -> Int -> IO (Either LedgerError Handle)
acquireLock path remaining = do
  attempt <- try do
    fd <- openFd path ReadWrite defaultFileFlags {creat = Just 0o600, cloexec = True}
    handled <- try (fdToHandle fd)
    case handled of
      Left (problem :: IOException) -> closeFd fd >> if isAlreadyInUseError problem then pure Nothing else throwIO problem
      Right handle -> do
        locked <- hTryLock handle ExclusiveLock
        if locked then pure (Just handle) else Nothing <$ hClose handle
  case attempt of
    Left (problem :: IOException) -> pure (Left (LedgerUnavailable (Text.pack (show problem))))
    Right (Just handle) -> pure (Right handle)
    Right Nothing
      | remaining <= 1 -> pure (Left LedgerBusy)
      | otherwise -> threadDelay 20000 >> acquireLock path (remaining - 1)

-- | Release the lock. A kill releases it as well.
closeLedger :: Ledger -> IO ()
closeLedger (Ledger _ handle _) = hClose handle

-- | Recover without the lock: remove leftover temporary files, prune
-- acknowledged commands, and decode everything else.
recoverLedger :: FilePath -> IO (Either LedgerError LedgerState)
recoverLedger root = fmap stateOf <$> recoverMemory root

recoverMemory :: FilePath -> IO (Either LedgerError Memory)
recoverMemory root = guarded do
  workspaceFiles <- listing (root </> "workspaces")
  workspaceRecords <- fmap catMaybes $ forM workspaceFiles \name -> do
    let path = root </> "workspaces" </> name
    if isTemporaryName name
      then Nothing <$ removeFile path
      else
        if takeExtension name /= ".json"
          then corrupt path
          else Just <$> (readRecord path >>= either (const (corrupt path)) pure . decodeWorkspace)
  commandNames <- listing (root </> "commands")
  commandRecords <- fmap catMaybes $ forM commandNames \name -> do
    let directory = root </> "commands" </> name
    identity <- either (const (corrupt directory)) pure (parseMachineCommandId (Text.pack name))
    files <- listDirectory directory
    forM_ (filter isTemporaryName files) \file -> removeFile (directory </> file)
    acknowledged <- doesFileExist (directory </> "ack")
    envelope' <- optionalRecord (directory </> "admitted.json") (decodeAdmitted identity)
    receipt' <- optionalRecord (directory </> "receipt.json") (decodeReceipt identity)
    if acknowledged
      then do
        -- A crash between the marker and the removal: finish the removal.
        forM_ receipt' \acked -> forgetCleanedWorkspace root acked
        removeDirectoryRecursive directory
        syncDirectory (root </> "commands")
        pure Nothing
      else do
        when (isNothing envelope' && isNothing receipt') (corrupt directory)
        pure (Just (identity, CommandRecord {envelope = envelope', receipt = receipt'}))
  pure Memory {workspaces = Map.fromList workspaceRecords, commands = Map.fromList commandRecords}
  where
    listing directory = do
      exists <- doesDirectoryExist directory
      if exists then listDirectory directory else pure []
    optionalRecord path decode = do
      exists <- doesFileExist path
      if exists then Just <$> (readRecord path >>= either (const (corrupt path)) pure . decode) else pure Nothing

-- | What the ledger holds, by count (plan 123).
data LedgerSummary = LedgerSummary
  { -- | Admitted, no receipt yet.
    inProgress :: !Natural,
    -- | A receipt retained, no acknowledgement.
    unacknowledged :: !Natural,
    -- | Acknowledged, and not yet removed.
    acknowledged :: !Natural,
    fencedWorkspaces :: !Natural
  }
  deriving stock (Eq, Show)

instance Aeson.ToJSON LedgerSummary where
  toJSON summary = object ["inProgress" .= summary.inProgress, "unacknowledged" .= summary.unacknowledged, "acknowledged" .= summary.acknowledged, "fencedWorkspaces" .= summary.fencedWorkspaces]

-- | Count the ledger's records without the lock and without changing
-- anything, so it is safe beside a running daemon. A record that does not
-- decode is 'LedgerCorrupt', as in recovery. A command directory the
-- daemon is still writing (neither record yet) counts as in progress, and
-- one it removes meanwhile is skipped.
summarizeLedger :: FilePath -> IO (Either LedgerError LedgerSummary)
summarizeLedger root = guarded do
  workspaceFiles <- filter (not . isTemporaryName) <$> listing (root </> "workspaces")
  fenced <- forM workspaceFiles \name -> do
    let path = root </> "workspaces" </> name
    when (takeExtension name /= ".json") (corrupt path)
    vanishing False do
      (_, record) <- readRecord path >>= either (const (corrupt path)) pure . decodeWorkspace
      pure (isJust record.fence)
  commandNames <- listing (root </> "commands")
  kinds <- forM commandNames \name -> do
    let directory = root </> "commands" </> name
    identity <- either (const (corrupt directory)) pure (parseMachineCommandId (Text.pack name))
    vanishing Nothing do
      acknowledged <- doesFileExist (directory </> "ack")
      _ <- present (directory </> "admitted.json") (decodeAdmitted identity)
      receipt' <- present (directory </> "receipt.json") (decodeReceipt identity)
      pure (Just if acknowledged then CountedAcknowledged else if isJust receipt' then CountedUnacknowledged else CountedInProgress)
  let count kind = fromIntegral (length (filter (== Just kind) kinds))
  pure LedgerSummary {inProgress = count CountedInProgress, unacknowledged = count CountedUnacknowledged, acknowledged = count CountedAcknowledged, fencedWorkspaces = fromIntegral (length (filter id fenced))}
  where
    listing directory = do
      exists <- doesDirectoryExist directory
      if exists then listDirectory directory else pure []
    present path decode = do
      exists <- doesFileExist path
      if exists then Just <$> (readRecord path >>= either (const (corrupt path)) pure . decode) else pure Nothing
    -- A file or directory the running daemon removed meanwhile.
    vanishing fallback action =
      try action >>= \case
        Left (problem :: IOException) | isDoesNotExistError problem -> pure fallback
        Left problem -> throwIO problem
        Right found -> pure found

data Counted = CountedInProgress | CountedUnacknowledged | CountedAcknowledged
  deriving stock (Eq)

stateOf :: Memory -> LedgerState
stateOf memory =
  LedgerState
    { fences = fenceViewOf memory,
      provisioned = provisionedOf memory,
      inProgress = [envelope | CommandRecord {envelope = Just envelope, receipt = Nothing} <- Map.elems memory.commands],
      unacknowledged = [receipt | CommandRecord {receipt = Just receipt} <- Map.elems memory.commands]
    }

fenceViewOf :: Memory -> FenceView
fenceViewOf memory =
  foldr
    raiseFence
    emptyFences
    [FenceEnvelope {workspace, fencedBelow = applied.fencedBelow, transfer = applied.transfer} | (workspace, WorkspaceRecord {fence = Just applied}) <- Map.toList memory.workspaces]

provisionedOf :: Memory -> Map WorkspaceRef (WorkspaceCoordinate "git-object")
provisionedOf memory = Map.mapMaybe (.commit) memory.workspaces

-- Reading ---------------------------------------------------------------------------------

lookupCommand :: Ledger -> MachineCommandId -> IO Known
lookupCommand (Ledger _ _ cell) identity = do
  memory <- readMVar cell
  pure case Map.lookup identity memory.commands of
    Nothing -> Unknown
    Just CommandRecord {receipt = Just receipt} -> KnownWithReceipt receipt
    Just _ -> KnownInProgress

-- | The fence 'FenceOwner' command whose receipt holds the outcome of the
-- workspace's applied fence.
fenceOutcomeCommand :: Ledger -> WorkspaceRef -> IO (Maybe MachineCommandId)
fenceOutcomeCommand (Ledger _ _ cell) workspace = do
  memory <- readMVar cell
  pure (Map.lookup workspace memory.workspaces >>= (.fenceCommand))

-- | What admission reads. @inFlight@ counts admitted commands of any class
-- without a receipt.
admissionState :: Ledger -> MachineId -> IO AdmissionState
admissionState (Ledger _ _ cell) machine = do
  memory <- readMVar cell
  pure
    AdmissionState
      { machine,
        fences = fenceViewOf memory,
        inFlight = fromIntegral (length [() | CommandRecord {envelope = Just _, receipt = Nothing} <- Map.elems memory.commands]),
        provisioned = provisionedOf memory
      }

unacknowledgedReceipts :: Ledger -> IO [ReceiptEnvelope]
unacknowledgedReceipts (Ledger _ _ cell) = do
  memory <- readMVar cell
  pure [receipt | CommandRecord {receipt = Just receipt} <- Map.elems memory.commands]

-- Writing ---------------------------------------------------------------------------------

-- | Record an admitted command before it runs. An id already recorded is
-- left as it is.
recordAdmitted :: Ledger -> AdmittedCommand -> IO (Either LedgerError ())
recordAdmitted (Ledger root _ cell) admitted = modifyMVar cell \memory -> do
  let envelope = admitted.envelope
      identity = envelope.commandId
  if Map.member identity memory.commands
    then pure (memory, Right ())
    else
      if Map.size memory.commands >= maxCommands
        then pure (memory, Left LedgerFull)
        else case admittedRecord admitted.admittedAt envelope of
          Left problem -> pure (memory, Left problem)
          Right bytes ->
            guarded' memory do
              let directory = commandDirectory root identity
              createDirectoryIfMissing False directory
              syncDirectory (root </> "commands")
              publishFile directory "admitted.json" bytes
              pure memory {commands = Map.insert identity CommandRecord {envelope = Just envelope, receipt = Nothing} memory.commands}

-- | Record a receipt, produced or refused. A 'Provisioned' receipt first
-- records the workspace's commit, so no later command is admitted against
-- a workspace whose provisioning receipt is missing.
recordReceipt :: Ledger -> ReceiptEnvelope -> IO (Either LedgerError ())
recordReceipt (Ledger root _ cell) receipt = modifyMVar cell \memory -> do
  let identity = receipt.commandId
      existing = Map.lookup identity memory.commands
  if isNothing existing && Map.size memory.commands >= maxCommands
    then pure (memory, Left LedgerFull)
    else case receiptRecord receipt of
      Left problem -> pure (memory, Left problem)
      Right bytes -> do
        provisioned' <- case receipt.outcome of
          Provisioned commit' _ -> updateWorkspace root memory receipt.binding.workspace \record -> record {commit = Just commit'}
          _ -> pure (Right memory)
        case provisioned' of
          Left problem -> pure (memory, Left problem)
          Right withCommit ->
            guarded' memory do
              let directory = commandDirectory root identity
              createDirectoryIfMissing False directory
              syncDirectory (root </> "commands")
              publishFile directory "receipt.json" bytes
              let record = maybe CommandRecord {envelope = Nothing, receipt = Just receipt} (\r -> r {receipt = Just receipt}) existing
              pure withCommit {commands = Map.insert identity record withCommit.commands}

-- | Mark a receipt acknowledged and remove its directory. An unknown or
-- already pruned id is accepted. A 'CleanedUp' receipt also removes its
-- workspace's record.
recordAck :: Ledger -> MachineCommandId -> IO (Either LedgerError ())
recordAck (Ledger root _ cell) identity = modifyMVar cell \memory ->
  case Map.lookup identity memory.commands of
    Nothing -> pure (memory, Right ())
    Just record -> guarded' memory do
      let directory = commandDirectory root identity
      publishFile directory "ack" ByteString.empty
      forM_ record.receipt (forgetCleanedWorkspace root)
      removeDirectoryRecursive directory
      syncDirectory (root </> "commands")
      let cleaned = case record.receipt of
            Just ReceiptEnvelope {binding, outcome = CleanedUp} -> Map.delete binding.workspace memory.workspaces
            _ -> memory.workspaces
      pure memory {workspaces = cleaned, commands = Map.delete identity memory.commands}

-- | Raise a workspace's fence. A lower or equal fence writes nothing. The
-- command is the 'FenceOwner' whose receipt holds the outcome, or 'Nothing'
-- for a fence from a @Welcome@ or a @Fence@ frame.
applyFence :: Ledger -> Maybe MachineCommandId -> FenceEnvelope -> IO (Either LedgerError ())
applyFence (Ledger root _ cell) command fence = modifyMVar cell \memory -> do
  let current = Map.lookup fence.workspace memory.workspaces >>= (.fence)
  if maybe False (\applied -> applied.fencedBelow >= fence.fencedBelow) current
    then pure (memory, Right ())
    else do
      updated <- updateWorkspace root memory fence.workspace \record ->
        record {fence = Just AppliedFence {fencedBelow = fence.fencedBelow, transfer = fence.transfer}, fenceCommand = command}
      pure (either (const memory) id updated, () <$ updated)

updateWorkspace :: FilePath -> Memory -> WorkspaceRef -> (WorkspaceRecord -> WorkspaceRecord) -> IO (Either LedgerError Memory)
updateWorkspace root memory workspace change = do
  let existing = Map.lookup workspace memory.workspaces
      record = change (maybe WorkspaceRecord {fence = Nothing, fenceCommand = Nothing, commit = Nothing} id existing)
  if isNothing existing && Map.size memory.workspaces >= maxWorkspaces
    then pure (Left LedgerFull)
    else case boundedBytes (encodeWorkspace workspace record) of
      Left problem -> pure (Left problem)
      Right bytes -> guarded do
        publishFile (root </> "workspaces") (workspaceKey workspace <> ".json") bytes
        pure memory {workspaces = Map.insert workspace record memory.workspaces}

forgetCleanedWorkspace :: FilePath -> ReceiptEnvelope -> IO ()
forgetCleanedWorkspace root = \case
  ReceiptEnvelope {binding, outcome = CleanedUp} -> do
    let path = root </> "workspaces" </> (workspaceKey binding.workspace <> ".json")
    exists <- doesFileExist path
    when exists do
      removeFile path
      syncDirectory (root </> "workspaces")
  _ -> pure ()

-- Records -----------------------------------------------------------------------------------

-- | The file name of a workspace's record: the hexadecimal part of its
-- versioned digest.
workspaceKey :: WorkspaceRef -> FilePath
workspaceKey workspace =
  let digest = versionedDigest "shikigami.machine-workspace-key/1" workspace
   in Text.unpack (Text.takeWhileEnd (/= ':') digest)

commandDirectory :: FilePath -> MachineCommandId -> FilePath
commandDirectory root identity = root </> "commands" </> Text.unpack (machineCommandIdText identity)

admittedRecord :: UTCTime -> CommandEnvelope -> Either LedgerError ByteString
admittedRecord admittedAt envelope = do
  frame <- either (const (Left LedgerRecordTooLarge)) Right (encodeFrame Authenticated (Command envelope))
  value <- maybe (Left LedgerRecordTooLarge) Right (Aeson.decodeStrict frame :: Maybe Value)
  boundedBytes (object ["format" .= (1 :: Int), "admittedAt" .= admittedAt, "frame" .= value])

receiptRecord :: ReceiptEnvelope -> Either LedgerError ByteString
receiptRecord receipt = do
  frame <- either (const (Left LedgerRecordTooLarge)) Right (encodeFrame Authenticated (Receipt receipt))
  when (ByteString.length frame > ledgerRecordBytes) (Left LedgerRecordTooLarge)
  pure frame

boundedBytes :: Value -> Either LedgerError ByteString
boundedBytes value =
  let bytes = Lazy.toStrict (Aeson.encode value)
   in if ByteString.length bytes > ledgerRecordBytes then Left LedgerRecordTooLarge else Right bytes

decodeAdmitted :: MachineCommandId -> ByteString -> Either Text CommandEnvelope
decodeAdmitted identity bytes = do
  value <- maybe (Left "not JSON") Right (Aeson.decodeStrict bytes)
  (format, frame) <- first' (parseEither (withObject "admitted" \fields -> (,) <$> fields .: "format" <*> fields .: "frame") value)
  when (format /= (1 :: Int)) (Left "unknown format")
  _ <- first' (parseEither (withObject "admitted" \fields -> fields .: "admittedAt" :: Parser UTCTime) value)
  case decodeFrame Authenticated (Lazy.toStrict (Aeson.encode (frame :: Value))) of
    Right (Command envelope) | envelope.commandId == identity -> Right envelope
    Right _ -> Left "not this command"
    Left problem -> Left (Text.pack (show problem))

decodeReceipt :: MachineCommandId -> ByteString -> Either Text ReceiptEnvelope
decodeReceipt identity bytes = case decodeFrame Authenticated bytes of
  Right (Receipt receipt) | receipt.commandId == identity -> Right receipt
  Right _ -> Left "not this command's receipt"
  Left problem -> Left (Text.pack (show problem))

encodeWorkspace :: WorkspaceRef -> WorkspaceRecord -> Value
encodeWorkspace workspace record =
  object
    ( ["format" .= (1 :: Int), "workspace" .= workspace]
        <> maybe [] (\applied -> ["fencedBelow" .= applied.fencedBelow, "transfer" .= applied.transfer]) record.fence
        <> maybe [] (\command -> ["fenceCommand" .= command]) record.fenceCommand
        <> maybe [] (\commit' -> ["provisioned" .= commit']) record.commit
    )

decodeWorkspace :: ByteString -> Either Text (WorkspaceRef, WorkspaceRecord)
decodeWorkspace bytes = do
  value <- maybe (Left "not JSON") Right (Aeson.decodeStrict bytes)
  first' $ flip parseEither value $ withObject "workspace record" \fields -> do
    format <- fields .: "format"
    when (format /= (1 :: Int)) (fail "unknown format")
    workspace <- fields .: "workspace"
    fencedBelow <- fields .:? "fencedBelow" :: Parser (Maybe (StateRevision "worker-owner"))
    transfer <- fields .:? "transfer" :: Parser (Maybe OperationId)
    fence' <- case (fencedBelow, transfer) of
      (Just below, Just by) -> pure (Just AppliedFence {fencedBelow = below, transfer = by})
      (Nothing, Nothing) -> pure Nothing
      _ -> fail "a fence needs both its level and its transfer"
    fenceCommand <- fields .:? "fenceCommand"
    commit' <- fields .:? "provisioned"
    when (isJust fenceCommand && isNothing fence') (fail "a fence command without a fence")
    pure (workspace, WorkspaceRecord {fence = fence', fenceCommand, commit = commit'})

first' :: Either String a -> Either Text a
first' = either (Left . Text.pack) Right

-- | Read a record, refusing one larger than the bound before reading it.
readRecord :: FilePath -> IO ByteString
readRecord path = do
  size <- getFileSize path
  if size > fromIntegral ledgerRecordBytes then corrupt path else ByteString.readFile path

-- Failures ------------------------------------------------------------------------------------

-- | Raised inside recovery and caught by 'guarded'.
newtype LedgerCorruption = LedgerCorruption FilePath
  deriving stock (Show)

instance Exception LedgerCorruption

corrupt :: FilePath -> IO a
corrupt path = throwIO (LedgerCorruption path)

-- | Run an action, turning a corrupt record into 'LedgerCorrupt' and any
-- other I/O failure into 'LedgerUnavailable'.
guarded :: IO a -> IO (Either LedgerError a)
guarded action =
  (Right <$> action)
    `catch` (\(LedgerCorruption path) -> pure (Left (LedgerCorrupt path)))
    `catch` (\(problem :: IOException) -> pure (Left (LedgerUnavailable (Text.pack (show problem)))))

guarded' :: Memory -> IO Memory -> IO (Memory, Either LedgerError ())
guarded' memory action =
  guarded action >>= \case
    Right updated -> pure (updated, Right ())
    Left problem -> pure (memory, Left problem)
