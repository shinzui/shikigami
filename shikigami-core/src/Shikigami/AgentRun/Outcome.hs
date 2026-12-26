{-# LANGUAGE DataKinds #-}

-- | The parent journals only bounded facts from the behavior owner.
module Shikigami.AgentRun.Outcome
  ( outcomePatch,
    OutcomeContract (..),
    RunOutcome (..),
    StopCause (..),
    stopCauseText,
    playbookOutcome,
    workspaceOutcome,
  )
where

import Data.Aeson ((.:), (.:?), (.=))
import Data.Aeson qualified as JSON
import Data.Char (isControl)
import Data.Text qualified as Text
import Keiro.Workflow (PatchId (..))
import Shikigami.Execution.Transcript (RuleResult (..), ValidationDecision (..), validValidationRules)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude hiding ((.=))
import Shikigami.Workspace.GitTypes (validGitObject)
import Shikigami.Workspace.Validation (satisfied)
import Shikigami.Workspace.Value (workspaceCoordinateText)

outcomePatch :: PatchId
outcomePatch = PatchId "shikigami-run-outcome-v1"

data OutcomeContract = PlaybookContract | WorkspaceContract
  deriving stock (Eq, Show)

instance ToJSON OutcomeContract where
  toJSON WorkspaceContract = JSON.object ["format" .= (1 :: Int), "mode" .= ("validated_commit" :: Text)]
  toJSON PlaybookContract = JSON.object ["format" .= (1 :: Int), "mode" .= ("playbook" :: Text)]

instance FromJSON OutcomeContract where
  parseJSON value
    | value == toJSON WorkspaceContract = pure WorkspaceContract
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
    overriddenGates :: !Int,
    workspace :: !(Maybe ValidationDecision)
  }
  deriving stock (Eq, Show, Generic)

playbookOutcome :: Maybe StopCause -> Maybe Text -> Int -> Int -> RunOutcome
playbookOutcome cause key passed overridden = RunOutcome V1 cause (Text.take 1024 . Text.filter (not . isControl) <$> key) passed overridden Nothing

workspaceOutcome :: Bool -> ValidationDecision -> RunOutcome
workspaceOutcome ok decision = RunOutcome V1 (if ok then Nothing else Just Work) Nothing 0 0 (Just decision)

instance ToJSON RunOutcome where
  toJSON result =
    JSON.object $
      [ "format" .= result.format,
        "mode" .= (if isJust result.workspace then "validated_commit" else "playbook" :: Text),
        "stoppedBy" .= fmap stopCauseText result.stoppedBy,
        "stoppingStep" .= result.stoppingStep,
        "passedGates" .= result.passedGates,
        "overriddenGates" .= result.overriddenGates
      ]
        <> maybe [] (\decision -> ["workspace" .= decision]) result.workspace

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
    workspace <- o .:? "workspace"
    case workspace of
      Just decision -> do
        let ids = [decision.commit, decision.parent, decision.tree]
            validRule rule = (not rule.passed || (rule.exitCode == Just 0 && isJust decision.commit)) && maybe True (\code -> code >= 0 && code <= 255) rule.exitCode
        unless
          ( mode == "validated_commit"
              && cause /= Just Environment
              && (isJust cause || satisfied decision)
              && isNothing key
              && passed == 0
              && overridden == 0
              && decision.revision >= 0
              && validGitObject decision.base
              && not (Text.null decision.repository)
              && Text.length decision.repository <= 256
              && not (Text.any isControl decision.repository)
              && (all isNothing ids || all (maybe False (validGitObject . workspaceCoordinateText)) ids)
              && validValidationRules (map (.rule) decision.checks)
              && all validRule decision.checks
          )
          (fail "invalid validation outcome")
      Nothing ->
        unless
          ( mode == ("playbook" :: Text)
              && all (\n -> n >= 0 && n <= 1000000) [passed, overridden]
              && maybe (cause /= Just Work) (\k -> isJust cause && not (Text.null k) && Text.length k <= 1024 && not (Text.any isControl k)) key
          )
          (fail "invalid playbook outcome")
    pure (RunOutcome version cause key passed overridden workspace)
