-- | The @machines@ admin verb (plan 119, Milestone 2): offer, approve and
-- revoke enrolled machines. It is written against 'AdminContext' and names
-- no process configuration, so any distribution composing the pack mounts
-- it (ADR 0129).
module MachinePack.Admin
  ( machinesVerb,
    MachinesCommand (..),
    OfferRequest (..),
    runMachinesCommand,
    offerView,
  )
where

import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy.Char8 qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as Text.IO
import Data.Time (NominalDiffTime, UTCTime, addUTCTime, getCurrentTime)
import MachinePack.Bounds (offerMinutesRange)
import MachinePack.Command.Inspect (runMachinesInspect, runMachinesList)
import MachinePack.Store
import MachinePack.Types
import Options.Applicative
import Shikigami.Execution.Identity (OperationId, operationIdText, parseOperationId)
import Shikigami.Pack.Sdk (AdminContext (..), AdminVerb (..), Transaction, runTransaction)
import Shikigami.Workspace.Value (WorkspaceCoordinate, workspaceCoordinateText)
import System.Exit (ExitCode (..), exitWith)
import System.IO (stderr)
import Text.Read (readMaybe)

data OfferRequest = OfferRequest {name :: !MachineName, minutes :: !Int}
  deriving stock (Eq, Show)

data MachinesCommand
  = Offer !OfferRequest !Bool
  | Approve !MachineName !KeyFingerprint !OperatorLabel !Bool
  | Revoke !MachineName !Bool
  | -- | The explicit base for a transfer away from a machine that is gone.
    Relocate !OperationId !(WorkspaceCoordinate "git-object") !OperatorLabel !Bool
  | -- | A page of machines after a name (plan 123).
    List !(Maybe MachineName) !InspectionLimit
  | -- | One machine and its outstanding work; with a threshold in seconds,
    -- exit 2 when it has been disconnected for longer.
    Inspect !MachineName !(Maybe MachineCommandId) !InspectionLimit !(Maybe NominalDiffTime)
  deriving stock (Eq, Show)

machinesVerb :: AdminVerb
machinesVerb =
  AdminVerb
    { name = "machines",
      parser = info ((\command' context -> runMachinesCommand context command') <$> machinesParser <**> helper) (progDesc "Offer, approve, revoke and inspect enrolled machines, and relocate transfers away from absent ones")
    }

machinesParser :: Parser MachinesCommand
machinesParser =
  subparser
    ( command "offer" (info (offerParser <**> helper) (progDesc "Create a one-time enrollment offer and print its code once"))
        <> command "approve" (info (approveParser <**> helper) (progDesc "Approve a machine whose key fingerprint you compared with its owner"))
        <> command "revoke" (info (revokeParser <**> helper) (progDesc "Revoke a machine; revocation is terminal"))
        <> command "relocate" (info (relocateParser <**> helper) (progDesc "Let a session's transfer away from an unreachable machine start its successor in a new workspace at this commit"))
        <> command "list" (info (listParser <**> helper) (progDesc "Print a page of machines with their connection, as JSON"))
        <> command "inspect" (info (inspectParser <**> helper) (progDesc "Print one machine and its outstanding commands, fences and workspaces, as JSON"))
    )
  where
    offerParser =
      (\name' minutes json -> Offer OfferRequest {name = name', minutes} json)
        <$> option (checked parseMachineName) (long "name" <> metavar "NAME" <> help "The machine's name: 1 to 64 of a-z, 0-9 and -")
        <*> option expiresReader (long "expires-minutes" <> value 15 <> showDefault <> metavar "MINUTES" <> help "How long the code is valid")
        <*> jsonSwitch
    approveParser =
      Approve
        <$> argument (checked parseMachineName) (metavar "NAME")
        <*> option (checked parseKeyFingerprint) (long "fingerprint" <> metavar "HEX" <> help "The key fingerprint the machine printed")
        <*> option (checked parseOperatorLabel) (long "operator" <> metavar "LABEL" <> help "Who approves")
        <*> jsonSwitch
    revokeParser = Revoke <$> argument (checked parseMachineName) (metavar "NAME") <*> jsonSwitch
    relocateParser =
      Relocate
        <$> option (checked parseOperationId) (long "transfer" <> metavar "OPERATION" <> help "The transfer's operation ID, as the session reports it")
        <*> option (checked parseRelocationBase) (long "base" <> metavar "COMMIT" <> help "A full commit ID among the repository's approved revisions")
        <*> option (checked parseOperatorLabel) (long "operator" <> metavar "LABEL" <> help "Who relocates")
        <*> jsonSwitch
    listParser =
      List
        <$> optional (option (checked parseMachineName) (long "after" <> metavar "NAME" <> help "Start after this machine name, the previous page's next"))
        <*> limitOption
        <* jsonSwitch
    inspectParser =
      Inspect
        <$> argument (checked parseMachineName) (metavar "NAME")
        <*> optional (option (checked parseMachineCommandId) (long "unresolved-after" <> metavar "COMMAND" <> help "Start the unresolved commands after this one, the previous page's unresolvedNext"))
        <*> limitOption
        <*> optional (option secondsReader (long "fail-when-disconnected" <> metavar "SECONDS" <> help "Exit 2 when the machine never connected or has been disconnected for longer"))
        <* jsonSwitch
    limitOption = option (eitherReader \raw -> maybe (Left "the limit must be a number") (either (Left . Text.unpack) Right . parseInspectionLimit) (readMaybe raw)) (long "limit" <> value defaultInspectionLimit <> showDefaultWith (show . inspectionLimitRows) <> metavar "N" <> help "At most this many rows, 1 to 100")
    secondsReader = eitherReader \raw -> case readMaybe raw :: Maybe Double of
      Just seconds | seconds >= 0 -> Right (realToFrac seconds)
      _ -> Left "the threshold must be a nonnegative number of seconds"
    jsonSwitch = switch (long "json" <> help "Print one JSON object")
    checked parse = eitherReader (either (Left . Text.unpack) Right . parse . Text.pack)
    expiresReader = eitherReader \raw -> case readMaybe raw of
      Just n | n >= fst offerMinutesRange && n <= snd offerMinutesRange -> Right n
      _ -> Left ("expires-minutes must be in " <> show (fst offerMinutesRange) <> ".." <> show (snd offerMinutesRange))

runMachinesCommand :: AdminContext -> MachinesCommand -> IO ()
runMachinesCommand context = \case
  Offer request json -> do
    machine <- newMachineId
    offer <- newEnrollmentOfferId
    code <- generateEnrollmentCode
    now <- getCurrentTime
    let expiresAt = addUTCTime (fromIntegral (request.minutes * 60)) now
    record <- store context (offerEnrollmentTx machine offer request.name (enrollmentCodeDigest code) now expiresAt)
    -- The only place the code is ever printed.
    emit json (offerView record code) ("offered " <> machineNameText record.name <> ": code " <> revealEnrollmentCode code <> " (offer " <> enrollmentOfferIdText record.offer <> ", expires " <> Text.pack (show expiresAt) <> ")")
  Approve name fingerprint operator json -> do
    now <- getCurrentTime
    record <- store context (approveMachineTx name fingerprint operator now)
    emit json (Aeson.toJSON record) ("approved " <> machineNameText record.name)
  Revoke name json -> do
    now <- getCurrentTime
    record <- store context (revokeMachineTx name now)
    emit json (Aeson.toJSON record) ("revoked " <> machineNameText record.name)
  Relocate transfer base operator json -> do
    now <- getCurrentTime
    relocation <- store context (recordRelocationTx transfer base operator now)
    emit json (Aeson.toJSON relocation) ("relocated " <> operationIdText transfer <> " to " <> workspaceCoordinateText relocation.base)
  List after limit -> runMachinesList after limit context
  Inspect name after limit threshold -> runMachinesInspect name after limit threshold context

-- | The offer as printed: the code appears here and nowhere else.
offerView :: OfferRecord -> EnrollmentCode -> Value
offerView record code =
  object
    [ "machine" .= record.name,
      "machineId" .= record.machine,
      "offerId" .= record.offer,
      "code" .= revealEnrollmentCode code,
      "expiresAt" .= (record.expiresAt :: UTCTime)
    ]

store :: AdminContext -> Transaction (Either MachineStoreError a) -> IO a
store AdminContext {runStore} transaction = do
  result <- runStore (runTransaction transaction)
  case result of
    Left _ -> failWith 1 "the machine registry is unavailable"
    Right (Left err) -> failWith 2 ("machines: " <> machineStoreErrorName err)
    Right (Right found) -> pure found

emit :: Bool -> Value -> Text -> IO ()
emit json document line
  | json = Lazy.putStrLn (Aeson.encode document)
  | otherwise = Text.IO.putStrLn line

failWith :: Int -> Text -> IO a
failWith code message = Text.IO.hPutStrLn stderr message >> exitWith (ExitFailure code)
