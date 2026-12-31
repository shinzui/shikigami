-- | A vendor coding CLI (Claude Code or Codex) as the model of a Skill run
-- (plan 144).
--
-- The CLI does the reasoning; every action it takes is a Shikigami tool call.
-- Its built-in tools are switched off and the run's frozen tool menu is served
-- to it over MCP by a per-run bridge in the @local-host@ sublibrary
-- ("Shikigami.Behavior.CliSession.Bridge"). Each MCP call the CLI makes ends
-- one model turn whose reply is that call, so authority, the action record,
-- attempts and receipts apply to it exactly as to an HTTP model's call.
--
-- This module is the pure half: the vendor, what a run asks of it, and the
-- Baikai 'Model' whose 'Api' tag routes a request to the bridge. It starts no
-- process and speaks no MCP.
module Shikigami.Behavior.CliSession
  ( CliVendor (..),
    cliVendorText,
    parseCliVendor,
    CliSessionSpec (..),
    cliSessionSpec,
    cliSessionApi,
    cliSessionModel,
    isCliSessionModel,
  )
where

import Baikai.Api (Api (Custom))
import Baikai.Model (Model, emptyModel)
import Baikai.Model qualified as Model
import Control.Lens ((&), (.~))
import Data.Generics.Labels ()
import Data.Maybe (fromMaybe)
import Data.Text (Text)

data CliVendor = ClaudeCode | Codex
  deriving stock (Eq, Ord, Show, Bounded, Enum)

-- | The name an operator writes in @behavior.provider@.
cliVendorText :: CliVendor -> Text
cliVendorText = \case
  ClaudeCode -> "claude-code"
  Codex -> "codex"

parseCliVendor :: Text -> Maybe CliVendor
parseCliVendor = \case
  "claude-code" -> Just ClaudeCode
  "codex" -> Just Codex
  _ -> Nothing

-- | What a run asks of a vendor CLI. No credential: the CLI uses its own
-- login.
data CliSessionSpec = CliSessionSpec
  { vendor :: !CliVendor,
    -- | The vendor's default model when 'Nothing'.
    model :: !(Maybe Text),
    executable :: !FilePath,
    -- | The longest one model turn may take, in milliseconds.
    turnDeadline :: !(Maybe Int)
  }
  deriving stock (Eq, Show)

-- | A specification with the vendor's own executable name, found on @PATH@.
cliSessionSpec :: CliVendor -> Maybe Text -> CliSessionSpec
cliSessionSpec vendor model =
  CliSessionSpec
    { vendor,
      model,
      executable = case vendor of
        ClaudeCode -> "claude"
        Codex -> "codex",
      turnDeadline = Nothing
    }

-- | The API tag the bridge's provider answers for.
cliSessionApi :: Api
cliSessionApi = Custom "shikigami.cli-session/1"

-- | The model a run pins. Its id is the vendor's model name, or @default@
-- when the vendor chooses; its provider is the vendor's name. The context
-- window and output ceiling are the figures a reservation needs when a run
-- has a finite token budget; the CLI enforces neither.
cliSessionModel :: CliSessionSpec -> Model
cliSessionModel spec =
  emptyModel
    & #modelId .~ fromMaybe "default" spec.model
    & #name .~ (cliVendorText spec.vendor <> " " <> fromMaybe "default" spec.model)
    & #api .~ cliSessionApi
    & #provider .~ cliVendorText spec.vendor
    & #contextWindow .~ 200000
    & #maxOutputTokens .~ 32000

isCliSessionModel :: Model -> Bool
isCliSessionModel model = Model.api model == cliSessionApi
