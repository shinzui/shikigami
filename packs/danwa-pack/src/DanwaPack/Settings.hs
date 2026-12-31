{-# LANGUAGE DataKinds #-}

-- | Danwa's endpoint and credential settings. They keep the keys and
-- environment variables they had in the Kikan binding, so an operator's
-- configuration keeps working. The token is a secret pack setting: never
-- displayed, read only here.
module DanwaPack.Settings
  ( danwaSettings,
    participantKey,
    DanwaConfig (..),
    DanwaEndpoint (..),
    loadDanwaEndpoint,
  )
where

import Data.Aeson (Value (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate, declarationCoordinate)
import Shikigami.Pack.Sdk (PackSecret, PackSetting (..), PackSettings, SettingDefault (..), SettingShape (..), packSettingSecret, packSettingText)

baseUrlKey, participantKey, tokenKey :: Text
baseUrlKey = "sinks.danwa.base_url"
participantKey = "sinks.danwa.agent_participant"
tokenKey = "credentials.sinks.danwa.token"

danwaSettings :: [PackSetting]
danwaSettings =
  [ text baseUrlKey "SHIKIGAMI_SINKS_DANWA_BASE_URL" "Base URL of the danwa conversation server" "a base URL" "local-danwa" "The local danwa server" "http://localhost:8080",
    text participantKey "SHIKIGAMI_SINKS_DANWA_AGENT_PARTICIPANT" "danwa participant id Shikigami authors messages as" "a Danwa participant id (part_…)" "danwa-agent" "Participant id Shikigami authors messages as" "part_shikigami",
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

-- | Where to POST danwa messages, plus the agent participant id used as author.
data DanwaConfig = DanwaConfig
  { baseUrl :: !Text, -- e.g. "http://localhost:8080"
    agentParticipant :: !(DeclarationCoordinate "danwa-participant") -- e.g. "part_..."
  }
  deriving stock (Eq, Show)

-- | What the output, the approval channel and their client are built from.
data DanwaEndpoint = DanwaEndpoint
  { config :: !DanwaConfig,
    -- | The credential, never displayed: read with 'packSecretToken'.
    token :: !(Maybe PackSecret)
  }

-- | The validated settings. Both keys have a default; a missing one is the
-- composition's error, reported by name.
loadDanwaEndpoint :: PackSettings -> Either Text DanwaEndpoint
loadDanwaEndpoint settings = do
  baseUrl <- required baseUrlKey
  participant <- required participantKey
  pure
    DanwaEndpoint
      { config = DanwaConfig {baseUrl, agentParticipant = declarationCoordinate participant},
        token = packSettingSecret tokenKey settings
      }
  where
    required key = maybe (Left ("the Danwa pack needs " <> key)) Right (packSettingText key settings)
