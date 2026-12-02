-- | The machine pack's two settings (plan 119). Both are JSON values decoded
-- strictly; an executable composed with the pack accepts the keys and any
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
  )
where

import Control.Monad (unless, when)
import Data.Aeson (FromJSON (..), Result (..), fromJSON, withObject, (.!=), (.:), (.:?))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Text (Text)
import Data.Text qualified as Text
import MachinePack.Bounds (maxSessionsRange)
import MachinePack.Protocol (HeartbeatSeconds, parseHeartbeatSeconds)
import MachinePack.Types (CertificateFingerprint)
import Shikigami.Pack.Sdk (PackSetting (..), PackSettings, SettingShape (..), packSettingValue)
import System.FilePath (isAbsolute)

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
    gatewayFingerprint :: !CertificateFingerprint
  }
  deriving stock (Eq, Show)

instance FromJSON DaemonSettings where
  parseJSON = withObject "machines.daemon" \fields -> do
    unless (all (`elem` ["stateDirectory", "approvals", "gatewayHost", "gatewayPort", "gatewayFingerprint"]) (KeyMap.keys fields)) (fail "unknown machines.daemon field")
    stateDirectory <- fields .: "stateDirectory"
    approvals <- fields .:? "approvals"
    gatewayHost <- fields .: "gatewayHost"
    gatewayPort <- fields .:? "gatewayPort" .!= 8443
    gatewayFingerprint <- fields .: "gatewayFingerprint"
    unless (isAbsolute stateDirectory) (fail "stateDirectory must be an absolute path")
    unless (maybe True isAbsolute approvals) (fail "approvals must be an absolute path")
    when (Text.null gatewayHost) (fail "gatewayHost is empty")
    when (gatewayPort < 1 || gatewayPort > 65535) (fail "gatewayPort outside 1..65535")
    pure DaemonSettings {stateDirectory, approvals, gatewayHost, gatewayPort, gatewayFingerprint}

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
      expectation = "a JSON object with stateDirectory, gatewayHost and gatewayFingerprint and optional approvals and gatewayPort",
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
