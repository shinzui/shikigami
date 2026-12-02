-- | @shikigami-machine@ (plan 119, Milestone 3): enroll this machine with an
-- offer, then hold its session with the gateway.
--
-- The daemon holds no central credential: its role refuses the database
-- connection string, every @kafka.*@ key and every
-- @credentials.providers.*@ key before it starts (ADR 0138). In this
-- delivery it performs no workspace operation and refuses every command.
module MachinePack.Daemon
  ( machineDaemonRoleInfo,
    DaemonCommand (..),
    runDaemonCommand,
    revokedExitCode,
    unknownKeyExitCode,
    enrollmentExitCode,
  )
where

import Control.Concurrent (myThreadId, throwTo)
import Control.Exception (AsyncException (UserInterrupt), catch, throwIO)
import Data.Aeson ((.=))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as Text.IO
import MachinePack.Client
import MachinePack.Identity
import MachinePack.Protocol (MachineFacts (..), SessionRefusal (..))
import MachinePack.Setting (DaemonSettings (..), daemonSettingsFrom)
import MachinePack.Types
import Options.Applicative
import Settei.Source (Source)
import Shikigami.App.Config (AppConfig (..), Role (MachineDaemonRole))
import Shikigami.App.Config.Load (usageExitCode, withConfigOptions)
import Shikigami.App.Role (RoleInfo (..))
import Shikigami.Flow.Pack (FlowPack (..))
import Shikigami.Log qualified as Log
import System.Exit (ExitCode (..), exitWith)
import System.IO (hPutStrLn, hSetEcho, stderr, stdin)
import System.Info qualified as Info
import System.Posix.Signals (Handler (Catch), installHandler, sigTERM)

data DaemonCommand
  = -- | Claim the offer with the code read from standard input.
    Enroll !EnrollmentOfferId
  | -- | Hold sessions until revoked, unknown or interrupted.
    Run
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
    )
  where
    offerOption = option (eitherReader (either (Left . Text.unpack) Right . parseEnrollmentOfferId . Text.pack)) (long "offer" <> metavar "OFFER_ID" <> help "The offer id printed by `machines offer`")

-- | Reached only without a diagnostic flag: @--check-config@ alone needs no
-- command, but acting does.
missingCommand :: AppConfig -> IO ()
missingCommand _ = refuse usageExitCode "a command is required: enroll or run"

runDaemonCommand :: DaemonCommand -> AppConfig -> IO ()
runDaemonCommand daemonCommand config = do
  settings <- maybe (refuse 4 "machines.daemon is required") pure (daemonSettingsFrom config.packSettings)
  logger <- Log.newStderrLogger Log.Info
  let target = GatewayTarget {host = settings.gatewayHost, port = settings.gatewayPort, fingerprint = settings.gatewayFingerprint}
  case daemonCommand of
    Enroll offer -> enroll logger settings target offer
    Run -> run logger settings target

enroll :: Log.Logger -> DaemonSettings -> GatewayTarget -> EnrollmentOfferId -> IO ()
enroll logger settings target offer = do
  hSetEcho stdin False `catch` \(_ :: IOError) -> pure ()
  code <- either (refuse enrollmentExitCode . ("the enrollment code is malformed: " <>)) pure . parseEnrollmentCode . Text.strip =<< Text.IO.getLine
  identity <- either (refuse 4 . identityErrorText) pure =<< createIdentity settings.stateDirectory offer settings.gatewayFingerprint
  Text.IO.putStrLn (keyFingerprintText (keyFingerprint (identityPublicKey identity)))
  answer <- enrollMachine target identity.secret offer code (localFacts Nothing)
  case answer of
    Right (SessionPendingApproval machine) -> do
      _ <- either (refuse 4 . identityErrorText) pure =<< recordEnrolledMachine settings.stateDirectory identity machine
      Log.logInfo logger "machine.daemon.enrolled" ["machine" .= machine]
    Right refusal -> refuse enrollmentExitCode ("the gateway refused the enrollment: " <> Text.pack (show refusal))
    Left reason -> refuse enrollmentExitCode ("the enrollment failed: " <> reason)

run :: Log.Logger -> DaemonSettings -> GatewayTarget -> IO ()
run logger settings target = do
  identity <- either (refuse 4 . identityErrorText) pure =<< loadIdentity settings.stateDirectory
  machine <- case identity.subject of
    MachineSubject machine -> pure machine
    OfferSubject _ -> refuse 4 "this machine's enrollment was never answered; enroll again with a fresh state directory"
  if identity.gatewayFingerprint /= settings.gatewayFingerprint
    then refuse 4 "machines.daemon.gatewayFingerprint differs from the one pinned at enrollment; re-enroll to trust another gateway"
    else pure ()
  client <- newMachineClient ClientSettings {target, secret = identity.secret, machine, facts = pure (localFacts Nothing), logger} refusingHandler
  main' <- myThreadId
  _ <- installHandler sigTERM (Catch (throwTo main' UserInterrupt)) Nothing
  Log.logInfo logger "machine.daemon.started" ["machine" .= machine]
  stopped <-
    (Just <$> client.sessions) `catch` \case
      UserInterrupt -> pure Nothing
      other -> throwIO other
  case stopped of
    Nothing -> Log.logInfo logger "machine.daemon.stopped" ["machine" .= machine]
    Just StoppedRevoked -> refuse revokedExitCode "the gateway answered that this machine is revoked"
    Just StoppedUnknownKey -> refuse unknownKeyExitCode "the gateway knows no machine with this key"

localFacts :: Maybe PolicyRevision -> MachineFacts
localFacts policy = MachineFacts {platform, containment = NoProcessProfile, policy}
  where
    platform = case Info.os of
      "linux" -> LinuxPlatform
      "darwin" -> DarwinPlatform
      _ -> OtherPlatform

refuse :: Int -> Text -> IO a
refuse code message = do
  hPutStrLn stderr ("shikigami-machine: " <> Text.unpack message)
  exitWith (ExitFailure code)
