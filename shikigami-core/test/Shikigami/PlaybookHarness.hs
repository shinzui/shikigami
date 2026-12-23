-- | A playbook run with canned coding agents, declared tools and answers, and
-- a record of everything the interpreter asked for.
module Shikigami.PlaybookHarness
  ( Canned (..),
    canned,
    Seen (..),
    Asked (..),
    runCanned,
    pinned,
    completed,
    toolRun,
    outputField,
    stepField,
  )
where

import Data.Aeson (Value (..))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Foldable (toList)
import Data.Text (Text)
import Effectful (runPureEff)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.State.Static.Local (modify, runState)
import Keiro.Workflow (StepName (..))
import Shikigami.Agent.Approval (ApprovalRequest (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.CodingAgent.Types
import Shikigami.DeclaredTool.Workflow (ToolRun (..), ToolStepOutcome (..))
import Shikigami.Flow.Acknowledgement (Ack (..), Acknowledgement (..))
import Shikigami.Flow.Capability (Memory (..))
import Shikigami.Flow.CodingAgent (CodingAgent (..))
import Shikigami.Flow.DeclaredTool (DeclaredTool (..))
import Shikigami.Playbook
import Shikigami.Playbook.Run (PlaybookAgent (..), runPlaybook)

-- | The world's answers, by step key.
data Canned = Canned
  { coding :: !(Text -> CodingAgentOutcome),
    tool :: !(Text -> ToolStepOutcome),
    answer :: !(Text -> Ack)
  }

-- | Every agent and tool succeeds with nothing to say, and every ask is approved.
canned :: Canned
canned =
  Canned
    { coding = const (Completed (completed "")),
      tool = const (ToolCompleted (toolRun 0 "" "")),
      answer = const (Acknowledged Null)
    }

-- | One acknowledgement the run parked for.
data Asked = Asked {step :: !Text, prompt :: !Text, context :: !Value}
  deriving stock (Eq, Show)

-- | What the interpreter requested, in order.
data Seen = Seen
  { -- | Each step's key and the repository it named, if any.
    steps :: ![(Text, Maybe Text)],
    asks :: ![Asked],
    remembered :: !Int
  }
  deriving stock (Eq, Show)

runCanned :: Canned -> PinnedPlaybook -> Value -> (Value, Seen)
runCanned Canned {coding, tool, answer} playbook payload =
  runPureEff
    . runState Seen {steps = [], asks = [], remembered = 0}
    . interpret (\_ -> \case RunCodingAgentStep elsewhere key _ _ -> let name = declarationCoordinateText key in saw name elsewhere >> pure (coding name))
    . interpret (\_ -> \case RunToolStep elsewhere key _ -> let name = declarationCoordinateText key in saw name elsewhere >> pure (tool name))
    . interpret (\_ -> \case AwaitAcknowledgement label request -> ask label request; AwaitAcknowledgementWithin label _ request -> ask label request)
    . interpret (\_ -> \case Recall {} -> pure []; Remember {} -> modify (\seen -> seen {remembered = seen.remembered + 1}) >> pure (error "no test reads a memory id"))
    $ runPlaybook PlaybookAgent {provider = ClaudeCode, access = EditWorkspace, model = Nothing, effort = Nothing} playbook payload
  where
    saw name elsewhere = modify (\seen -> (seen :: Seen) {steps = seen.steps <> [(name, elsewhere)]})
    ask (StepName label) ApprovalRequest {prompt, context} = do
      modify (\seen -> seen {asks = seen.asks <> [Asked {step = label, prompt, context}]})
      pure (answer label)

pinned :: Bundle -> PinnedPlaybook
pinned bundle = PinnedPlaybook {bundle, file = "bundle.dhall", repository = Nothing, relative = "bundle.dhall"}

completed :: Text -> CompletedRun
completed finalMessage = CompletedRun {exit = 0, changes = ChangeSummary {files = [], omitted = 0}, result = Unchanged "abc", finalMessage, evidence = Nothing, changeEvidence = Just VerifiedDelta}

toolRun :: Int -> Text -> Text -> ToolRun
toolRun exit stdout stderr = ToolRun {exit, stdout, stderr, droppedBytes = 0, elapsedMs = 0}

outputField :: Text -> Value -> Maybe Value
outputField name = \case
  Object fields -> KeyMap.lookup (Key.fromText name) fields
  _ -> Nothing

-- | A field of one step's record in the run's result.
stepField :: Text -> Text -> Value -> Maybe Value
stepField key name output = case outputField "steps" output of
  Just (Array records) | found : _ <- [record | record <- toList records, outputField "key" record == Just (String key)] -> outputField name found
  _ -> Nothing
