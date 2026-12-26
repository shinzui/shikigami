{-# LANGUAGE DataKinds #-}

-- | The parent journals only bounded facts from the behavior owner.
module Shikigami.AgentRun.Outcome
  ( outcomePatch,
    OutcomeContract (..),
    RunOutcome (..),
    StopCause (..),
    stopCauseText,
    playbookOutcome,
  )
where

import Data.Aeson ((.:), (.=))
import Data.Aeson qualified as JSON
import Data.Char (isControl)
import Data.Text qualified as Text
import Keiro.Workflow (PatchId (..))
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude hiding ((.=))

outcomePatch :: PatchId
outcomePatch = PatchId "shikigami-run-outcome-v1"

data OutcomeContract = PlaybookContract
  deriving stock (Eq, Show)

instance ToJSON OutcomeContract where
  toJSON PlaybookContract = JSON.object ["format" .= (1 :: Int), "mode" .= ("playbook" :: Text)]

instance FromJSON OutcomeContract where
  parseJSON value
    | value == toJSON PlaybookContract = pure PlaybookContract
    | otherwise = fail "unsupported outcome contract"

data StopCause = Work | Environment deriving stock (Eq, Show)

stopCauseText :: StopCause -> Text
stopCauseText Work = "work"
stopCauseText Environment = "environment"

data RunOutcome = RunOutcome
  { format :: !(FormatVersion "run-outcome"),
    stoppedBy :: !(Maybe StopCause),
    stoppingStep :: !(Maybe Text),
    passedGates :: !Int,
    overriddenGates :: !Int
  }
  deriving stock (Eq, Show, Generic)

playbookOutcome :: Maybe StopCause -> Maybe Text -> Int -> Int -> RunOutcome
playbookOutcome cause key = RunOutcome V1 cause (Text.take 1024 . Text.filter (not . isControl) <$> key)

instance ToJSON RunOutcome where
  toJSON result =
    JSON.object
      [ "format" .= result.format,
        "mode" .= ("playbook" :: Text),
        "stoppedBy" .= fmap stopCauseText result.stoppedBy,
        "stoppingStep" .= result.stoppingStep,
        "passedGates" .= result.passedGates,
        "overriddenGates" .= result.overriddenGates
      ]

instance FromJSON RunOutcome where
  parseJSON = JSON.withObject "RunOutcome" \o -> do
    version <- o .: "format"
    mode <- o .: "mode"
    reason <- o .: "stoppedBy"
    cause <- case reason :: Maybe Text of
      Just "work" -> pure (Just Work)
      Just "environment" -> pure (Just Environment)
      Nothing -> pure Nothing
      _ -> fail "unknown stop cause"
    key <- o .: "stoppingStep"
    passed <- o .: "passedGates"
    overridden <- o .: "overriddenGates"
    unless
      ( mode == ("playbook" :: Text)
          && all (\n -> n >= 0 && n <= 1000000) [passed, overridden]
          && maybe (cause /= Just Work) (\k -> isJust cause && not (Text.null k) && Text.length k <= 1024 && not (Text.any isControl k)) key
      )
      (fail "invalid playbook outcome")
    pure (RunOutcome version cause key passed overridden)
