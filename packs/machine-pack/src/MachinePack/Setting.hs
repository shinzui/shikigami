-- | The machine pack's settings: the gateway's and the daemon's (plan 119),
-- and the relay's four bounds (plan 122).
--
-- The first two are JSON values decoded strictly; an executable composed with the pack accepts the keys and any
-- other executable refuses them as unknown. The gateway role requires
-- @machines.gateway@ and the daemon role requires @machines.daemon@
-- ('Shikigami.App.Config.roleRequiredKeys').
module MachinePack.Setting
  ( machinesGatewayKey,
    machinesDaemonKey,
    gatewaySetting,
    daemonSetting,
    GatewaySettings (..),
    DaemonSettings (..),
    gatewaySettingsFrom,
    daemonSettingsFrom,

    -- * The relay (plan 122)
    RelaySettings (..),
    relaySettings,
    relaySettingsFrom,
    defaultRelaySettings,
  )
where

import Control.Monad (unless, when)
import Data.Aeson (FromJSON (..), Result (..), Value (..), fromJSON, withObject, (.!=), (.:), (.:?))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (NominalDiffTime)
import MachinePack.Bounds (maxSessionsRange)
import MachinePack.Protocol (HeartbeatSeconds, parseHeartbeatSeconds)
import MachinePack.Types (CertificateFingerprint)
import Shikigami.Pack.Sdk (PackSetting (..), PackSettings, SettingDefault (..), SettingShape (..), packSettingText, packSettingValue)
import System.FilePath (isAbsolute)
import Text.Read (readMaybe)

machinesGatewayKey :: Text
machinesGatewayKey = "machines.gateway"

machinesDaemonKey :: Text
machinesDaemonKey = "machines.daemon"

-- | Where the gateway listens and which certificate it serves.
data GatewaySettings = GatewaySettings
  { -- | The interface to listen on, e.g. @0.0.0.0@.
    bind :: !Text,
    -- | 1..65535, default 8443.
    port :: !Int,
    -- | Absolute path to the PEM certificate.
    certificate :: !FilePath,
    -- | Absolute path to the PEM private key (mode 0600).
    privateKey :: !FilePath,
    -- | Default 30.
    heartbeatSeconds :: !HeartbeatSeconds,
    -- | 1..1024, default 256.
    maxSessions :: !Int
  }
  deriving stock (Eq, Show)

instance FromJSON GatewaySettings where
  parseJSON = withObject "machines.gateway" \fields -> do
    unless (all (`elem` ["bind", "port", "certificate", "privateKey", "heartbeatSeconds", "maxSessions"]) (KeyMap.keys fields)) (fail "unknown machines.gateway field")
    bind <- fields .:? "bind" .!= "0.0.0.0"
    port <- fields .:? "port" .!= 8443
    certificate <- fields .: "certificate"
    privateKey <- fields .: "privateKey"
    heartbeat <- fields .:? "heartbeatSeconds" .!= 30
    heartbeatSeconds <- either (fail . Text.unpack) pure (parseHeartbeatSeconds heartbeat)
    maxSessions <- fields .:? "maxSessions" .!= 256
    when (Text.null bind) (fail "bind is empty")
    when (port < 1 || port > 65535) (fail "port outside 1..65535")
    unless (isAbsolute certificate && isAbsolute privateKey) (fail "certificate and privateKey must be absolute paths")
    when (maxSessions < fst maxSessionsRange || maxSessions > snd maxSessionsRange) (fail "maxSessions outside its admitted range")
    pure GatewaySettings {bind, port, certificate, privateKey, heartbeatSeconds, maxSessions}

-- | Where the daemon keeps its state and which gateway it trusts.
data DaemonSettings = DaemonSettings
  { -- | Absolute; mode 0700.
    stateDirectory :: !FilePath,
    -- | The local-operator approvals file; the default is
    -- @$XDG_CONFIG_HOME/shikigami/local-operator.dhall@.
    approvals :: !(Maybe FilePath),
    gatewayHost :: !Text,
    gatewayPort :: !Int,
    -- | SHA-256 of the gateway's DER certificate.
    gatewayFingerprint :: !CertificateFingerprint,
    -- | The immutable process image installed with the daemon, as JSON
    -- (@rootDirectory@, @rootIdentity@, @environmentExecutable@,
    -- @deadlineExecutable@, @collectorExecutable@). The daemon decodes it,
    -- and requires it, when the approvals declare @SystemdProcess@.
    processImage :: !(Maybe Value)
  }
  deriving stock (Eq, Show)

instance FromJSON DaemonSettings where
  parseJSON = withObject "machines.daemon" \fields -> do
    unless (all (`elem` ["stateDirectory", "approvals", "gatewayHost", "gatewayPort", "gatewayFingerprint", "processImage"]) (KeyMap.keys fields)) (fail "unknown machines.daemon field")
    stateDirectory <- fields .: "stateDirectory"
    approvals <- fields .:? "approvals"
    gatewayHost <- fields .: "gatewayHost"
    gatewayPort <- fields .:? "gatewayPort" .!= 8443
    gatewayFingerprint <- fields .: "gatewayFingerprint"
    processImage <- fields .:? "processImage"
    unless (isAbsolute stateDirectory) (fail "stateDirectory must be an absolute path")
    unless (maybe True isAbsolute approvals) (fail "approvals must be an absolute path")
    when (Text.null gatewayHost) (fail "gatewayHost is empty")
    when (gatewayPort < 1 || gatewayPort > 65535) (fail "gatewayPort outside 1..65535")
    pure DaemonSettings {stateDirectory, approvals, gatewayHost, gatewayPort, gatewayFingerprint, processImage}

gatewaySetting :: PackSetting
gatewaySetting =
  PackSetting
    { key = machinesGatewayKey,
      environment = "SHIKIGAMI_MACHINES_GATEWAY",
      description = "The machine gateway: bind address, port, TLS certificate and key, heartbeat seconds and session ceiling",
      expectation = "a JSON object with certificate and privateKey (absolute paths) and optional bind, port, heartbeatSeconds and maxSessions",
      shape = JsonSetting,
      whenAbsent = Nothing,
      validate = \value -> case fromJSON value of
        Success (_ :: GatewaySettings) -> Right ()
        Error err -> Left ("not a machines.gateway object: " <> Text.pack err)
    }

daemonSetting :: PackSetting
daemonSetting =
  PackSetting
    { key = machinesDaemonKey,
      environment = "SHIKIGAMI_MACHINES_DAEMON",
      description = "The machine daemon: state directory, approvals file, gateway host and port, and the pinned gateway certificate fingerprint",
      expectation = "a JSON object with stateDirectory, gatewayHost and gatewayFingerprint and optional approvals, gatewayPort and processImage",
      shape = JsonSetting,
      whenAbsent = Nothing,
      validate = \value -> case fromJSON value of
        Success (_ :: DaemonSettings) -> Right ()
        Error err -> Left ("not a machines.daemon object: " <> Text.pack err)
    }

-- | The value was validated once at start, so a failure here reads as unset.
gatewaySettingsFrom :: PackSettings -> Maybe GatewaySettings
gatewaySettingsFrom settings = case fromJSON <$> packSettingValue machinesGatewayKey settings of
  Just (Success configured) -> Just configured
  _ -> Nothing

daemonSettingsFrom :: PackSettings -> Maybe DaemonSettings
daemonSettingsFrom settings = case fromJSON <$> packSettingValue machinesDaemonKey settings of
  Just (Success configured) -> Just configured
  _ -> Nothing

-- | How long the relay waits, and how often its loops look again when no
-- notification arrives. Each is bounded so that no loop polls faster than
-- the contract allows.
data RelaySettings = RelaySettings
  { -- | 1..3600, default 120: how long a remote tool, or provisioning,
    -- waits for a receipt.
    waitSeconds :: !NominalDiffTime,
    -- | 1..86400, default 900: a command's deadline after it is issued.
    commandSeconds :: !NominalDiffTime,
    -- | 5..60, default 5: the gateway's delivery and publication fallback.
    gatewayFallbackSeconds :: !NominalDiffTime,
    -- | 2..60, default 2: a waiting tool's fallback re-read.
    adapterFallbackSeconds :: !NominalDiffTime
  }
  deriving stock (Eq, Show)

defaultRelaySettings :: RelaySettings
defaultRelaySettings = RelaySettings {waitSeconds = 120, commandSeconds = 900, gatewayFallbackSeconds = 5, adapterFallbackSeconds = 2}

-- | One bounded whole number of seconds.
data RelayBound = RelayBound
  { key :: !Text,
    environment :: !Text,
    description :: !Text,
    low :: !Int,
    high :: !Int,
    fallback :: !Int
  }

waitBound, commandBound, gatewayFallbackBound, adapterFallbackBound :: RelayBound
waitBound = RelayBound "machines.relay.wait_seconds" "SHIKIGAMI_MACHINES_RELAY_WAIT_SECONDS" "How long a remote workspace tool, or provisioning, waits for a machine's receipt" 1 3600 120
commandBound = RelayBound "machines.relay.command_seconds" "SHIKIGAMI_MACHINES_RELAY_COMMAND_SECONDS" "A machine command's deadline after it is issued" 1 86400 900
gatewayFallbackBound = RelayBound "machines.relay.gateway_fallback_seconds" "SHIKIGAMI_MACHINES_RELAY_GATEWAY_FALLBACK_SECONDS" "How often the gateway delivers and publishes when no notification arrives" 5 60 5
adapterFallbackBound = RelayBound "machines.relay.adapter_fallback_seconds" "SHIKIGAMI_MACHINES_RELAY_ADAPTER_FALLBACK_SECONDS" "How often a waiting remote tool re-reads its command when no notification arrives" 2 60 2

-- | The four @machines.relay.*@ settings.
relaySettings :: [PackSetting]
relaySettings = setting <$> [waitBound, commandBound, gatewayFallbackBound, adapterFallbackBound]
  where
    setting bound =
      PackSetting
        { key = bound.key,
          environment = bound.environment,
          description = bound.description,
          expectation = range bound,
          shape = TextSetting,
          whenAbsent = Just SettingDefault {rule = "default", reason = "the relay's contract default", value = String (Text.pack (show bound.fallback))},
          validate = \case
            String text | Just _ <- boundedSeconds bound text -> Right ()
            _ -> Left ("not " <> range bound)
        }
    range bound = "whole seconds from " <> Text.pack (show bound.low) <> " to " <> Text.pack (show bound.high)

-- | Each value was validated at start; an absent or unreadable one keeps
-- its default.
relaySettingsFrom :: PackSettings -> RelaySettings
relaySettingsFrom settings =
  RelaySettings
    { waitSeconds = seconds waitBound,
      commandSeconds = seconds commandBound,
      gatewayFallbackSeconds = seconds gatewayFallbackBound,
      adapterFallbackSeconds = seconds adapterFallbackBound
    }
  where
    seconds bound = fromIntegral (maybe bound.fallback id (packSettingText bound.key settings >>= boundedSeconds bound))

boundedSeconds :: RelayBound -> Text -> Maybe Int
boundedSeconds bound text = case readMaybe (Text.unpack (Text.strip text)) of
  Just value | value >= bound.low && value <= bound.high -> Just value
  _ -> Nothing
