{-# LANGUAGE DataKinds #-}

-- | Danwa's endpoint and credential settings. They keep the keys and
-- environment variables they had in the Kikan binding, so an operator's
-- configuration keeps working. The token is a secret pack setting: never
-- displayed, read only here.
module DanwaPack.Settings
  ( danwaSettings,
    participantKey,
    peersKey,
    danwaPeers,
    DanwaConfig (..),
    DanwaEndpoint (..),
    loadDanwaEndpoint,
  )
where

import Control.Monad (void)
import Danwa.Id (parseParticipantId, participantIdText)
import Data.Aeson (Value (..), withObject, (.:), (.:?))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Parser, parseEither)
import Data.Bifunctor (first)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.Conversation.Peer (Peer (..), PeerDirectory, WakeLimit, defaultWakeLimit, mkPeerDirectory, parseWakeLimit, renderPeerDirectoryProblem)
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate, declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Pack.Sdk (PackSecret, PackSetting (..), PackSettings, SettingDefault (..), SettingShape (..), packSettingSecret, packSettingText, packSettingValue)

baseUrlKey, participantKey, peersKey, tokenKey :: Text
baseUrlKey = "sinks.danwa.base_url"
participantKey = "sinks.danwa.agent_participant"
peersKey = "sinks.danwa.peers"
tokenKey = "credentials.sinks.danwa.token"

danwaSettings :: [PackSetting]
danwaSettings =
  [ text baseUrlKey "SHIKIGAMI_SINKS_DANWA_BASE_URL" "Base URL of the danwa conversation server" "a base URL" "local-danwa" "The local danwa server" "http://localhost:8080",
    text participantKey "SHIKIGAMI_SINKS_DANWA_AGENT_PARTICIPANT" "danwa participant id Shikigami authors messages as" "a Danwa participant id (part_…)" "danwa-agent" "Participant id Shikigami authors messages as" "part_shikigami",
    PackSetting
      { key = peersKey,
        environment = "SHIKIGAMI_SINKS_DANWA_PEERS",
        description = "The agents that take part in Danwa threads: each one's participant and which others it may address",
        expectation = "a mapping with `agents`, from each agent's name to its `participant` (a part_ id no other agent has) and `mayAddress` (names of other agents listed), and an optional `wakeLimit` from 1 to 100",
        shape = JsonSetting,
        whenAbsent = Nothing,
        validate = void . decodePeers
      },
    PackSetting
      { key = tokenKey,
        environment = "SHIKIGAMI_DANWA_TOKEN",
        description = "Bearer token for the danwa output and approval channel",
        expectation = "a non-empty token",
        shape = SecretTextSetting,
        whenAbsent = Nothing,
        validate = nonEmpty "a non-empty token"
      }
  ]
  where
    text key environment description expectation rule reason fallback =
      PackSetting
        { key,
          environment,
          description,
          expectation,
          shape = TextSetting,
          whenAbsent = Just SettingDefault {rule, reason, value = String fallback},
          validate = nonEmpty expectation
        }
    nonEmpty expectation = \case
      String value | not (Text.null (Text.strip value)) -> Right ()
      _ -> Left expectation

-- | The operator's peers, when @sinks.danwa.peers@ is set.
danwaPeers :: PackSettings -> Either Text (Maybe PeerDirectory)
danwaPeers = traverse (first ((peersKey <> ": ") <>) . decodePeers) . packSettingValue peersKey

decodePeers :: Value -> Either Text PeerDirectory
decodePeers value = do
  (limit, peers) <- first Text.pack (parseEither peersParser value)
  first renderPeerDirectoryProblem (mkPeerDirectory limit peers)

-- | An unknown key is refused, so that a misspelt one is not ignored.
peersParser :: Value -> Parser (WakeLimit, [Peer])
peersParser = withObject "peers" \fields -> do
  onlyKeys ["wakeLimit", "agents"] fields
  limit <- fields .:? "wakeLimit" >>= maybe (pure defaultWakeLimit) (checkedBy parseWakeLimit)
  agents <- fields .: "agents"
  peers <- traverse peer (KeyMap.toList agents)
  pure (limit, peers)
  where
    peer (key, value) = flip (withObject "peer") value \fields -> do
      onlyKeys ["participant", "mayAddress"] fields
      agent <- checkedBy mkAgentName (Key.toText key)
      participant <- fields .: "participant" >>= checkedBy parseParticipantId
      mayAddress <- fields .:? "mayAddress"
      pure Peer {agent, participant = declarationCoordinate (participantIdText participant), mayAddress = maybe Set.empty Set.fromList mayAddress}
    onlyKeys known fields = case filter (`notElem` known) (KeyMap.keys fields) of
      [] -> pure ()
      unknown : _ -> fail ("unknown key " <> Key.toString unknown)
    checkedBy :: (a -> Either Text b) -> a -> Parser b
    checkedBy check = either (fail . Text.unpack) pure . check

-- | Where to POST danwa messages, plus the agent participant id used as author.
data DanwaConfig = DanwaConfig
  { baseUrl :: !Text, -- e.g. "http://localhost:8080"
    agentParticipant :: !(DeclarationCoordinate "danwa-participant") -- e.g. "part_..."
  }
  deriving stock (Eq, Show)

-- | What the output, the approval channel and their client are built from.
data DanwaEndpoint = DanwaEndpoint
  { config :: !DanwaConfig,
    peers :: !(Maybe PeerDirectory),
    -- | The credential, never displayed: read with 'packSecretToken'.
    token :: !(Maybe PackSecret)
  }

-- | The validated settings. Both keys have a default; a missing one is the
-- composition's error, reported by name.
loadDanwaEndpoint :: PackSettings -> Either Text DanwaEndpoint
loadDanwaEndpoint settings = do
  baseUrl <- required baseUrlKey
  participant <- required participantKey
  peers <- danwaPeers settings
  pure
    DanwaEndpoint
      { config = DanwaConfig {baseUrl, agentParticipant = declarationCoordinate participant},
        peers,
        token = packSettingSecret tokenKey settings
      }
  where
    required key = maybe (Left ("the Danwa pack needs " <> key)) Right (packSettingText key settings)
