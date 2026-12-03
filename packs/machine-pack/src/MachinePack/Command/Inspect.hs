-- | The @machines list@ and @machines inspect@ admin verbs (plan 123,
-- Milestone 1). Both only read: the registry, each machine's connection,
-- and counts and identities of its outstanding work. Neither prints an
-- enrollment code, a public key, a policy body, a command's operation or a
-- receipt. Both always print one JSON object.
module MachinePack.Command.Inspect
  ( runMachinesList,
    runMachinesInspect,
    machinesListDocument,
    machinesInspectDocument,
    machineView,
    disconnectedExitCode,
  )
where

import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy.Char8 qualified as Lazy
import Data.Text (Text)
import Data.Text.IO qualified as Text.IO
import Data.Time (NominalDiffTime, UTCTime, diffUTCTime, getCurrentTime)
import MachinePack.Store
import MachinePack.Types
import Shikigami.Pack.Sdk (AdminContext (..), Transaction, runTransaction)
import System.Exit (ExitCode (..), exitWith)
import System.IO (stderr)

-- | One page of machines, ordered by name, and the cursor of the next.
runMachinesList :: Maybe MachineName -> InspectionLimit -> AdminContext -> IO ()
runMachinesList after limit context = Lazy.putStrLn . Aeson.encode =<< machinesListDocument after limit context

-- | What @list@ prints.
machinesListDocument :: Maybe MachineName -> InspectionLimit -> AdminContext -> IO Value
machinesListDocument after limit context = do
  (page, next) <- read' context (inspectMachineListTx after limit) machineStoreErrorName
  pure (object ["machines" .= map (uncurry machineView) page, "next" .= next])

-- | One machine and its outstanding work. With a threshold, exits 2 after
-- printing when the machine never connected or has been disconnected for
-- longer.
runMachinesInspect :: MachineName -> Maybe MachineCommandId -> InspectionLimit -> Maybe NominalDiffTime -> AdminContext -> IO ()
runMachinesInspect name after limit threshold context = do
  (document, connection) <- machinesInspectDocument name after limit context
  Lazy.putStrLn (Aeson.encode document)
  now <- getCurrentTime
  case disconnectedExitCode threshold now connection of
    ExitSuccess -> pure ()
    code -> exitWith code

-- | What @inspect@ prints, and the machine's connection. An unknown name
-- exits 1 with @machine not found@.
machinesInspectDocument :: MachineName -> Maybe MachineCommandId -> InspectionLimit -> AdminContext -> IO (Value, ConnectionState)
machinesInspectDocument name after limit context = do
  found <- read' context (inspectMachineTx name) machineStoreErrorName
  (record, connection) <- maybe (failWith 1 "machine not found") pure found
  work <- read' context (inspectMachineWorkTx record.machine after limit) commandStoreErrorName
  pure (object ["machine" .= machineView record connection, "work" .= work], connection)

-- | The registry's view of a machine, without its public key.
machineView :: MachineRecord -> ConnectionState -> Value
machineView record connection =
  object
    [ "name" .= record.name,
      "status" .= record.status,
      "fingerprint" .= record.fingerprint,
      "platform" .= record.platform,
      "containment" .= record.containment,
      "policyRevision" .= record.policy,
      "connection" .= connection,
      "enrolledAt" .= record.enrolledAt,
      "revokedAt" .= record.revokedAt
    ]

-- | 2 when a threshold is given and the machine never connected, or has
-- been disconnected for longer than it; 0 otherwise.
disconnectedExitCode :: Maybe NominalDiffTime -> UTCTime -> ConnectionState -> ExitCode
disconnectedExitCode threshold now connection = case (threshold, connection) of
  (Nothing, _) -> ExitSuccess
  (Just _, NeverConnected) -> ExitFailure 2
  (Just limit, Disconnected since _) | diffUTCTime now since > limit -> ExitFailure 2
  _ -> ExitSuccess

read' :: AdminContext -> Transaction (Either e a) -> (e -> Text) -> IO a
read' AdminContext {runStore} transaction name = do
  result <- runStore (runTransaction transaction)
  case result of
    Left _ -> failWith 1 "the machine registry is unavailable"
    Right (Left err) -> failWith 1 ("machines: " <> name err)
    Right (Right found) -> pure found

failWith :: Int -> Text -> IO a
failWith code message = Text.IO.hPutStrLn stderr message >> exitWith (ExitFailure code)
