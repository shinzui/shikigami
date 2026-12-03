-- | @shikigami-machine@ (plan 119, Milestone 3): enroll this machine with an
-- offer, then hold its session with the gateway.
--
-- The daemon holds no central credential: its role refuses the database
-- connection string, every @kafka.*@ key and every
-- @credentials.providers.*@ key before it starts (ADR 0138).
--
-- @run@ loads the local policy, the approvals file's @machine@ section
-- (ADR 0136), opens the ledger and admits or refuses each command against
-- it (plan 120), and executes admitted commands through the host's
-- local-host backend (plan 121). @reload@ asks the running daemon to load
-- the approvals file again.
module MachinePack.Daemon
  ( machineDaemonRoleInfo,
    DaemonCommand (..),
    runDaemonCommand,
    revokedExitCode,
    unknownKeyExitCode,
    enrollmentExitCode,
    ledgerExitCode,
    LedgerFailure (..),
  )
where

import Control.Concurrent (myThreadId, threadDelay, throwTo)
import Control.Concurrent.MVar (newMVar)
import Control.Concurrent.STM (newTBQueueIO)
import Control.Exception (AsyncException (UserInterrupt), Exception (..), asyncExceptionFromException, asyncExceptionToException, catch, throwIO, try)
import Control.Monad (void)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Text.IO qualified as Text.IO
import Data.Time (getCurrentTime)
import GHC.IO.Handle.Lock (LockMode (..), hTryLock)
import MachinePack.Client
import MachinePack.Daemon.CheckPolicy (PolicySummary (..), checkPolicy, policySummaryValue)
import MachinePack.Daemon.Status (DaemonStatus (..), StatusError (..), StatusRecorder, newStatusRecorder, readDaemonStatus, recordConnection, recordContainment, renderStatusError)
import MachinePack.Durable (publishFile)
import MachinePack.Handler
import MachinePack.Host (Backend, HostEnv (..), logHostEvent, resendUnacknowledged, setSender, withHost)
import MachinePack.Host.Contained (ContainedSettings (..), ContainmentError (..), containedBackend, containmentReadiness)
import MachinePack.Host.Local (LocalHostSettings (..), localHostBackend)
import MachinePack.Identity
import MachinePack.Ledger (Ledger, LedgerError (..), LedgerState (..), closeLedger, openLedger, renderLedgerError)
import MachinePack.Policy (MachinePolicy, PolicyError (..), containmentProfile, loadMachinePolicy, policyRevision, renderPolicyError)
import MachinePack.Protocol (MachineFacts (..), SessionRefusal (..))
import MachinePack.Setting (DaemonSettings (..), daemonSettingsFrom)
import MachinePack.Types hiding (policyRevision)
import Options.Applicative
import Settei.Source (Source)
import Shikigami.App.Config (AppConfig (..), Role (MachineDaemonRole))
import Shikigami.App.Config.Load (usageExitCode, withConfigOptions)
import Shikigami.App.Role (RoleInfo (..))
import Shikigami.Flow.Pack (FlowPack (..))
import Shikigami.Log qualified as Log
import Shikigami.Trust.LocalOperator.Approvals (defaultApprovalsPath)
import Shikigami.Trust.LocalOperator.Approvals qualified as Approvals
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Value (workspaceCoordinateText)
import System.Directory (doesFileExist)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath ((</>))
import System.IO (IOMode (..), hPutStrLn, hSetEcho, stderr, stdin, withFile)
import System.Info qualified as Info
import System.Posix.Process (getProcessID)
import System.Posix.Signals (Handler (Catch), installHandler, sigHUP, sigTERM, signalProcess)
import Text.Read (readMaybe)

data DaemonCommand
  = -- | Claim the offer with the code read from standard input.
    Enroll !EnrollmentOfferId
  | -- | Hold sessions until revoked, unknown or interrupted.
    Run
  | -- | Ask the running daemon to load the approvals file again; @--json@
    -- prints the new revision as JSON.
    Reload !Bool
  | -- | Print the properties identity an approvals file declares for this
    -- daemon and whether the machine can contain processes; @--json@ prints
    -- JSON.
    Containment !Bool
  | -- | Print this daemon's identity, connection and ledger counts (plan
    -- 123); @--json@ prints JSON.
    Status !Bool
  | -- | Load an approvals file as @run@ would and summarize it (plan 123);
    -- @--json@ prints JSON.
    CheckPolicy !(Maybe FilePath) !Bool
  deriving stock (Eq, Show)

-- | The gateway answered that the machine is revoked.
revokedExitCode :: Int
revokedExitCode = 10

-- | The gateway knows no machine with this key.
unknownKeyExitCode :: Int
unknownKeyExitCode = 11

-- | Enrollment was answered with anything but a pending approval.
enrollmentExitCode :: Int
enrollmentExitCode = 12

-- | The ledger is corrupt, held by another daemon, or cannot be written.
ledgerExitCode :: Int
ledgerExitCode = 13

-- | The approvals file is refused: no machine section, or invalid.
policyExitCode :: Int
policyExitCode = 2

-- | @reload@ found no running daemon, or it did not take the new policy.
reloadExitCode :: Int
reloadExitCode = 3

-- | @containment@ found a precondition of process containment unmet.
containmentExitCode :: Int
containmentExitCode = 14

-- | Raised in the main thread when a handler meets a ledger error.
newtype LedgerFailure = LedgerFailure LedgerError
  deriving stock (Show)

-- | Asynchronous, so a session's handler of synchronous failures lets it
-- through to 'run', which exits 13; as a synchronous exception it ended only
-- the session, and the daemon reconnected.
instance Exception LedgerFailure where
  toException = asyncExceptionToException
  fromException = asyncExceptionFromException

machineDaemonRoleInfo :: [FlowPack] -> RoleInfo
machineDaemonRoleInfo packs =
  RoleInfo
    { binaryName = "shikigami-machine",
      role = MachineDaemonRole,
      packSettings = concatMap (.settings) packs,
      parserInfo =
        withConfigOptions
          "shikigami-machine"
          "Enroll this machine with a Shikigami gateway and hold its session"
          (maybe missingCommand runDaemonCommand <$> optional commandParser)
          (pure [] :: Parser [Source])
    }

commandParser :: Parser DaemonCommand
commandParser =
  hsubparser
    ( command "enroll" (info (Enroll <$> offerOption) (progDesc "Claim an enrollment offer; the code is read from standard input"))
        <> command "run" (info (pure Run) (progDesc "Hold this machine's session with the gateway"))
        <> command "reload" (info (Reload <$> switch (long "json" <> help "Print the new revision as JSON")) (progDesc "Load the approvals file again in the running daemon"))
        <> command "containment" (info (Containment <$> switch (long "json" <> help "Print JSON")) (progDesc "Print the properties identity for a SystemdProcess approvals section, and check that this machine can contain processes"))
        <> command "status" (info (Status <$> switch (long "json" <> help "Print JSON")) (progDesc "Print this machine's key fingerprint, pinned gateway, last connection, loaded policy and ledger counts, without connecting"))
        <> command "check-policy" (info (CheckPolicy <$> optional (strOption (long "approvals" <> metavar "PATH" <> help "The approvals file; by default the one machines.daemon names")) <*> switch (long "json" <> help "Print JSON")) (progDesc "Load the approvals file as run would, and summarize it without its rules or paths"))
    )
  where
    offerOption = option (eitherReader (either (Left . Text.unpack) Right . parseEnrollmentOfferId . Text.pack)) (long "offer" <> metavar "OFFER_ID" <> help "The offer id printed by `machines offer`")

-- | Reached only without a diagnostic flag: @--check-config@ alone needs no
-- command, but acting does.
missingCommand :: AppConfig -> IO ()
missingCommand _ = refuse usageExitCode "a command is required: enroll, run, reload, containment, status or check-policy"

runDaemonCommand :: DaemonCommand -> AppConfig -> IO ()
runDaemonCommand (Containment json) _ = printContainment json
runDaemonCommand (CheckPolicy approvals json) config = do
  -- The daemon's settings are optional here: they name the default file
  -- and the state directory whose running revision to compare with.
  let settings = daemonSettingsFrom config.packSettings
  path <- maybe (maybe defaultApprovalsPath approvalsPath settings) pure approvals
  printPolicyCheck json =<< checkPolicy path ((.stateDirectory) <$> settings)
runDaemonCommand daemonCommand config = do
  settings <- maybe (refuse 4 "machines.daemon is required") pure (daemonSettingsFrom config.packSettings)
  logger <- Log.newStderrLogger Log.Info
  let target = GatewayTarget {host = settings.gatewayHost, port = settings.gatewayPort, fingerprint = settings.gatewayFingerprint}
  case daemonCommand of
    Enroll offer -> enroll logger settings target offer
    Run -> run logger settings target
    Reload json -> reload settings json
    Status json -> printStatus settings json
    CheckPolicy _ _ -> pure ()
    Containment _ -> pure ()

-- | @status@: read only the state directory.
printStatus :: DaemonSettings -> Bool -> IO ()
printStatus settings json =
  readDaemonStatus settings.stateDirectory >>= \case
    Left problem@(StatusLedger _) -> refuse ledgerExitCode (renderStatusError problem)
    Left problem -> refuse 4 (renderStatusError problem)
    Right status
      | json -> ByteString.putStr (Lazy.toStrict (Aeson.encode status) <> "\n")
      | otherwise -> do
          Text.IO.putStrLn ("fingerprint " <> keyFingerprintText status.fingerprint)
          Text.IO.putStrLn ("gateway " <> certificateFingerprintText status.gatewayPin)
          Text.IO.putStrLn ("connection " <> connectionText status.connection)
          Text.IO.putStrLn ("policy " <> maybe "none" policyRevisionText status.policyRevision)
          Text.IO.putStrLn ("ledger " <> Text.Encoding.decodeUtf8 (Lazy.toStrict (Aeson.encode status.ledger)))
  where
    connectionText = \case
      NeverConnected -> "never-connected"
      Connected since _ -> "connected since " <> Text.pack (show since)
      Disconnected since _ -> "disconnected since " <> Text.pack (show since)

-- | @check-policy@: exit 0 with the summary, or 1 with the refusal.
printPolicyCheck :: Bool -> Either Text PolicySummary -> IO ()
printPolicyCheck json = \case
  Right summary
    | json -> ByteString.putStr (Lazy.toStrict (Aeson.encode (policySummaryValue summary)) <> "\n")
    | otherwise -> do
        Text.IO.putStrLn ("valid " <> policyRevisionText summary.policyRevision)
        case summary.runningRevision of
          Just running | running /= summary.policyRevision -> Text.IO.putStrLn ("reload required: the daemon runs " <> policyRevisionText running)
          _ -> pure ()
  Left problem -> do
    if json
      then ByteString.putStr (Lazy.toStrict (Aeson.encode (Aeson.object ["valid" .= False, "error" .= problem])) <> "\n")
      else hPutStrLn stderr ("shikigami-machine: " <> Text.unpack problem)
    exitWith (ExitFailure 1)

-- | What a @SystemdProcess@ section needs, and whether @run@ would contain
-- processes here. It reads nothing but the role's configuration check.
printContainment :: Bool -> IO ()
printContainment json = do
  (properties, failed) <- containmentReadiness
  let check = maybe "ready" containmentCheckText failed
  if json
    then Text.IO.putStrLn (Text.Encoding.decodeUtf8 (Lazy.toStrict (Aeson.encode (Aeson.object ["properties" .= properties, "check" .= check]))))
    else do
      Text.IO.putStrLn ("properties " <> workspaceCoordinateText properties)
      Text.IO.putStrLn ("check " <> check)
  maybe (pure ()) (const (exitWith (ExitFailure containmentExitCode))) failed

containmentCheckText :: ContainmentError -> Text
containmentCheckText = \case
  NotLinux -> "not-linux"
  NotRoot -> "not-root"
  SystemdUnavailable -> "systemd-unavailable"
  CgroupUnavailable -> "cgroup-unavailable"
  PropertiesMismatch -> "properties-mismatch"

enroll :: Log.Logger -> DaemonSettings -> GatewayTarget -> EnrollmentOfferId -> IO ()
enroll logger settings target offer = do
  hSetEcho stdin False `catch` \(_ :: IOError) -> pure ()
  code <- either (refuse enrollmentExitCode . ("the enrollment code is malformed: " <>)) pure . parseEnrollmentCode . Text.strip =<< Text.IO.getLine
  identity <- either (refuse 4 . identityErrorText) pure =<< createIdentity settings.stateDirectory offer settings.gatewayFingerprint
  Text.IO.putStrLn (keyFingerprintText (keyFingerprint (identityPublicKey identity)))
  answer <- enrollMachine target identity.secret offer code (localFacts NoProcessProfile Nothing)
  case answer of
    Right (SessionPendingApproval machine) -> do
      _ <- either (refuse 4 . identityErrorText) pure =<< recordEnrolledMachine settings.stateDirectory identity machine
      Log.logInfo logger "machine.daemon.enrolled" ["machine" .= machine]
    Right refusal -> refuse enrollmentExitCode ("the gateway refused the enrollment: " <> Text.pack (show refusal))
    Left reason -> refuse enrollmentExitCode ("the enrollment failed: " <> reason)

-- | The backend the policy's containment calls for, chosen at start: the
-- local-host backend for @NoProcessTools@, the contained backend for
-- @SystemdProcess@. A machine that declares @SystemdProcess@ and cannot
-- contain processes refuses to start; it never falls back.
chooseBackend :: Log.Logger -> DaemonSettings -> Ledger -> MachineId -> MachinePolicy -> IO Backend
chooseBackend logger settings ledger machine policy = case policy.containment of
  Approvals.NoProcessTools -> pure (localHostBackend LocalHostSettings {stateDirectory = settings.stateDirectory, ledger, machine})
  Approvals.SystemdProcess properties identities -> do
    image <- case Aeson.fromJSON <$> settings.processImage of
      Nothing -> refuse policyExitCode "the approvals declare SystemdProcess, so machines.daemon.processImage is required"
      Just (Aeson.Error problem) -> refuse policyExitCode ("machines.daemon.processImage is not a process image: " <> Text.pack problem)
      Just (Aeson.Success image) -> pure image
    containedBackend ContainedSettings {stateDirectory = settings.stateDirectory, ledger, machine, image, properties, identities, report = \step reason -> Log.logWarn logger "machine.host.contained.unresolved" ["step" .= step, "reason" .= reason]} >>= \case
      Right backend -> pure backend
      Left problem -> do
        Log.logError logger "machine.host.containment_unavailable" ["check" .= containmentCheckText problem]
        refuse containmentExitCode ("the approvals declare SystemdProcess, and this machine cannot contain processes: " <> containmentCheckText problem <> "; run `shikigami-machine containment`")

run :: Log.Logger -> DaemonSettings -> GatewayTarget -> IO ()
run logger settings target = do
  identity <- either (refuse 4 . identityErrorText) pure =<< loadIdentity settings.stateDirectory
  machine <- case identity.subject of
    MachineSubject machine -> pure machine
    OfferSubject _ -> refuse 4 "this machine's enrollment was never answered; enroll again with a fresh state directory"
  if identity.gatewayFingerprint /= settings.gatewayFingerprint
    then refuse 4 "machines.daemon.gatewayFingerprint differs from the one pinned at enrollment; re-enroll to trust another gateway"
    else pure ()
  approvals <- approvalsPath settings
  initial <- either (refuse policyExitCode . renderPolicyError) pure =<< loadMachinePolicy processCheckoutResolver approvals
  (ledger, recovered) <-
    openLedger settings.stateDirectory >>= \case
      Right opened -> pure opened
      Left problem -> do
        logLedgerError logger problem
        refuse ledgerExitCode (renderLedgerError problem)
  backend <- chooseBackend logger settings ledger machine initial
  pid <- getProcessID
  publishFile settings.stateDirectory "daemon.pid" (Text.Encoding.encodeUtf8 (Text.pack (show pid)))
  recordRevision settings initial
  recorder <- newStatusRecorder settings.stateDirectory (containmentProfile initial)
  Log.logInfo logger "machine.policy.loaded" ["revision" .= policyRevision initial]
  current <- newIORef initial
  lock <- newMVar ()
  queue <- newTBQueueIO (fromIntegral admittedQueueCapacity)
  main' <- myThreadId
  let env client =
        HandlerEnv
          { policy = current,
            self = machine,
            ledger,
            lock,
            admitted = queue,
            sendReceipt = client.sendReceipt,
            fatal = throwTo main' . LedgerFailure,
            logger
          }
      facts = do
        policy <- readIORef current
        pure (localFacts (containmentProfile policy) (Just (policyRevision policy)))
  let hostEnv =
        HostEnv
          { machine,
            policy = readIORef current,
            ledger,
            backend,
            clock = getCurrentTime,
            emit = logHostEvent logger,
            fatal = throwTo main' . LedgerFailure,
            afterRetained = const (pure ())
          }
  stopped <- withHost hostEnv recovered.inProgress queue \host -> do
    let handlerFor client = (machineHandler (env client)) {onSessionOpened = void . resendUnacknowledged host}
    client <- newMachineClient ClientSettings {target, secret = identity.secret, machine, facts, logger, connection = recordConnection recorder} handlerFor
    setSender host client.sendReceipt
    _ <- installHandler sigTERM (Catch (throwTo main' UserInterrupt)) Nothing
    _ <- installHandler sigHUP (Catch (reloadRunning logger settings approvals recorder (env client) client)) Nothing
    Log.logInfo logger "machine.daemon.started" ["machine" .= machine]
    (Right <$> client.sessions)
      `catch` ( \case
                  UserInterrupt -> pure (Left Nothing)
                  other -> throwIO other
              )
      `catch` (\(LedgerFailure problem) -> pure (Left (Just problem)))
  closeLedger ledger
  case stopped of
    Left Nothing -> Log.logInfo logger "machine.daemon.stopped" ["machine" .= machine]
    Left (Just problem) -> do
      logLedgerError logger problem
      refuse ledgerExitCode (renderLedgerError problem)
    Right StoppedRevoked -> refuse revokedExitCode "the gateway answered that this machine is revoked"
    Right StoppedUnknownKey -> refuse unknownKeyExitCode "the gateway knows no machine with this key"

-- | The SIGHUP handler: load the approvals file again. A refused file keeps
-- the old policy. A new policy is swapped under the handler's lock, then the
-- session ends so the next Hello carries the new facts.
reloadRunning :: Log.Logger -> DaemonSettings -> FilePath -> StatusRecorder -> HandlerEnv -> MachineClient -> IO ()
reloadRunning logger settings approvals recorder env client = do
  previous <- readIORef env.policy
  loadMachinePolicy processCheckoutResolver approvals >>= \case
    Left problem ->
      Log.logWarn logger "machine.policy.reload-refused" ["revision" .= policyRevision previous, "reason" .= policyErrorKind problem]
    Right next -> do
      reloadPolicy env next
      recordRevision settings next
      recordContainment recorder (containmentProfile next)
      Log.logInfo logger "machine.policy.reloaded" ["previous" .= policyRevision previous, "revision" .= policyRevision next]
      endSession client
  where
    policyErrorKind = \case
      NoMachineSection -> "no-machine-section" :: Text
      ApprovalsInvalid _ -> "approvals-invalid"

-- | @reload@: check the file here, then signal the daemon that holds this
-- state directory's ledger and wait for it to report the new revision.
reload :: DaemonSettings -> Bool -> IO ()
reload settings json = do
  approvals <- approvalsPath settings
  next <- either (refuse policyExitCode . renderPolicyError) pure =<< loadMachinePolicy processCheckoutResolver approvals
  let state = settings.stateDirectory
      noDaemon :: IO a
      noDaemon = refuse reloadExitCode ("no running daemon for " <> Text.pack state)
  pidText <- try (ByteString.readFile (state </> "daemon.pid"))
  pid <- case pidText of
    Right bytes | Just pid <- readMaybe (Text.unpack (Text.Encoding.decodeUtf8Lenient bytes)) -> pure pid
    Right _ -> noDaemon
    Left (_ :: IOError) -> noDaemon
  held <- lockHeld (state </> "ledger.lock")
  if held then pure () else noDaemon
  signalProcess sigHUP pid
  let expected = policyRevisionText (policyRevision next)
      wait :: Int -> IO Bool
      wait 0 = pure False
      wait remaining = do
        recorded <- try @IOError (ByteString.readFile (state </> "policy-revision"))
        case recorded of
          Right bytes | Text.Encoding.decodeUtf8Lenient bytes == expected -> pure True
          _ -> threadDelay 100000 >> wait (remaining - 1)
  reloaded <- wait 100
  if reloaded
    then
      if json
        then ByteString.putStr (Lazy.toStrict (Aeson.encode (Aeson.object ["revision" .= expected])) <> "\n")
        else Text.IO.putStrLn ("reloaded " <> expected)
    else refuse reloadExitCode "the daemon did not report the new policy within 10 seconds; see its log for machine.policy.reload-refused"
  where
    -- The daemon holds the lock while it runs; taking it here means none does.
    lockHeld path = do
      exists <- doesFileExist path
      if not exists
        then pure False
        else withFile path ReadWriteMode \handle -> not <$> hTryLock handle ExclusiveLock

approvalsPath :: DaemonSettings -> IO FilePath
approvalsPath settings = maybe defaultApprovalsPath pure settings.approvals

recordRevision :: DaemonSettings -> MachinePolicy -> IO ()
recordRevision settings policy =
  publishFile settings.stateDirectory "policy-revision" (Text.Encoding.encodeUtf8 (policyRevisionText (policyRevision policy)))

logLedgerError :: Log.Logger -> LedgerError -> IO ()
logLedgerError logger = \case
  LedgerCorrupt path -> Log.logError logger "machine.ledger.corrupt" ["path" .= path]
  problem -> Log.logError logger "machine.ledger.error" ["kind" .= kind problem]
  where
    kind = \case
      LedgerCorrupt _ -> "corrupt" :: Text
      LedgerBusy -> "busy"
      LedgerUnavailable _ -> "unavailable"
      LedgerFull -> "full"
      LedgerRecordTooLarge -> "record-too-large"

localFacts :: ContainmentProfile -> Maybe PolicyRevision -> MachineFacts
localFacts containment policy = MachineFacts {platform, containment, policy}
  where
    platform = case Info.os of
      "linux" -> LinuxPlatform
      "darwin" -> DarwinPlatform
      _ -> OtherPlatform

refuse :: Int -> Text -> IO a
refuse code message = do
  hPutStrLn stderr ("shikigami-machine: " <> Text.unpack message)
  exitWith (ExitFailure code)
