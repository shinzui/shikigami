-- | How the local approval inbox is shown: one bounded line per waiting ask,
-- and one ask in full. Nothing here prints a 'PendingApproval' through its
-- JSON instance, which holds the token that resolves it.
module Shikigami.Agent.Command.Approvals
  ( -- * Many asks
    renderPendingLine,
    askSummary,
    pendingValue,

    -- * One ask
    AskingRun (..),
    askingRun,
    renderAsk,
    askValue,

    -- * Untrusted text
    printable,
  )
where

import Control.Exception (SomeException, try)
import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LazyByteString
import Data.Char (isControl)
import Data.Foldable (toList)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time.Format.ISO8601 (iso8601Show)
import Keiro.Workflow (WorkflowId, WorkflowName, loadStepIndex, unWorkflowId, unWorkflowName)
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (parseReviewRequestId)
import Shikigami.Agent.Approval.LocalInbox (PendingApproval (..))
import Shikigami.Agent.Command.Artifacts (RunArtifact, artifactValue, renderArtifact)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.App.Config (AppConfig (..), revealSecretText)
import Shikigami.Approval.Observation (approvalParent)

-- | The review id, the deadline and the first nonblank line of the prompt, at
-- most 160 characters, with the prompt's size when there is more to read.
renderPendingLine :: PendingApproval -> Text
renderPendingLine ask =
  ask.reviewId
    <> "  until "
    <> Text.pack (iso8601Show ask.deadline)
    <> "  "
    <> askSummary ask

-- | The first nonblank line of the prompt and, when there is more to read,
-- its size and the command that shows it.
askSummary :: PendingApproval -> Text
askSummary ask =
  shown
    <> (if shown == Text.strip ask.prompt then "" else " (" <> number ask.promptBytes <> " bytes; shikigami local approvals show " <> ask.reviewId <> ")")
  where
    shown = firstLine ask

firstLine :: PendingApproval -> Text
firstLine ask = case filter (not . Text.null) (Text.strip <$> Text.lines ask.prompt) of
  line : _ -> Text.take 160 (Text.map (\c -> if isControl c then ' ' else c) line)
  [] -> ""

-- | One waiting ask as a JSON object, without its token.
pendingValue :: PendingApproval -> Value
pendingValue ask =
  object
    [ "reviewId" .= ask.reviewId,
      "askedAt" .= ask.askedAt,
      "deadline" .= ask.deadline,
      "promptBytes" .= ask.promptBytes,
      "firstLine" .= firstLine ask,
      "context" .= ask.context
    ]

-- | Which workflow asked, when that can be read.
data AskingRun
  = AskedBy !WorkflowName !WorkflowId
  | NoAssociation
  | DatabaseUnreachable
  deriving stock (Eq, Show)

-- | Look the asking workflow up. An unconfigured or unreachable database is an
-- answer, not a failure: the ask itself is a file. An asking agent run comes
-- with its journaled step index, which names its artifacts.
askingRun :: AppConfig -> Text -> IO (AskingRun, Map Text Value)
askingRun config reviewId = case (parseReviewRequestId reviewId, revealSecretText <$> config.databaseUrl) of
  (Left _, _) -> pure (NoAssociation, Map.empty)
  (_, Nothing) -> pure unreachable
  (_, Just "") -> pure unreachable
  (Right review, Just connection) ->
    either (const unreachable) id <$> try @SomeException (withStore (defaultConnectionSettings connection) (look review))
  where
    unreachable = (DatabaseUnreachable, Map.empty)
    look review store =
      runStoreIO store (runTransaction (approvalParent review)) >>= \case
        Right (Just (name, identifier)) -> do
          steps <- if name == agentRunWorkflowName then runStoreIO store (loadStepIndex name identifier 0) else pure (Right Map.empty)
          pure (AskedBy name identifier, either (const Map.empty) id steps)
        Right Nothing -> pure (NoAssociation, Map.empty)
        Left _ -> pure unreachable

renderAskingRun :: AskingRun -> Text
renderAskingRun = \case
  AskedBy name identifier
    | name == agentRunWorkflowName -> "run " <> unWorkflowId identifier
    | otherwise -> "run unknown: asked by workflow " <> unWorkflowName name <> " " <> unWorkflowId identifier
  NoAssociation -> "run unknown: no workflow is recorded for this ask"
  DatabaseUnreachable -> "run unknown: database unreachable"

-- | One ask in full: its prompt, its context, the run that asked, the kept
-- answers of the item it is about and the command that answers it.
renderAsk :: PendingApproval -> AskingRun -> Either Text [RunArtifact] -> Text
renderAsk ask run artifacts =
  Text.unlines $
    [ printable ask.prompt,
      "",
      "context " <> printable (indented 0 ask.context),
      renderAskingRun run
    ]
      <> either (\problem -> ["artifacts unavailable: " <> printable problem]) (fmap (("artifact " <>) . printable . renderArtifact)) artifacts
      <> [ "asked " <> Text.pack (iso8601Show ask.askedAt) <> ", until " <> Text.pack (iso8601Show ask.deadline),
           "resolve with: shikigami local approvals resolve " <> ask.reviewId
         ]

askValue :: PendingApproval -> AskingRun -> Either Text [RunArtifact] -> Value
askValue ask run artifacts =
  object
    [ "reviewId" .= ask.reviewId,
      "askedAt" .= ask.askedAt,
      "deadline" .= ask.deadline,
      "promptBytes" .= ask.promptBytes,
      "prompt" .= ask.prompt,
      "context" .= ask.context,
      "run" .= case run of
        AskedBy name identifier | name == agentRunWorkflowName -> Just (unWorkflowId identifier)
        _ -> Nothing,
      "runNote" .= renderAskingRun run,
      "artifacts" .= either (const []) (fmap artifactValue) artifacts,
      "artifactsNote" .= either Just (const Nothing) artifacts
    ]

-- | Text an agent or a tool wrote, safe to print: control characters other
-- than line breaks and tabs, which could move the cursor or hide a line of the
-- ask, become replacement characters.
printable :: Text -> Text
printable = Text.map (\c -> if isControl c && c /= '\n' && c /= '\t' then '\xFFFD' else c)

-- | JSON with two-space indentation.
indented :: Int -> Value -> Text
indented depth = \case
  Aeson.Object fields
    | not (null fields) -> block "{" "}" [compact (Aeson.String (Key.toText key)) <> ": " <> indented (depth + 1) value | (key, value) <- KeyMap.toAscList fields]
  Aeson.Array values
    | not (null values) -> block "[" "]" (indented (depth + 1) <$> toList values)
  value -> compact value
  where
    pad n = Text.replicate (2 * n) " "
    block open close entries = open <> "\n" <> Text.intercalate ",\n" ((pad (depth + 1) <>) <$> entries) <> "\n" <> pad depth <> close
    compact value = Text.Encoding.decodeUtf8Lenient (LazyByteString.toStrict (Aeson.encode value))

number :: Int -> Text
number = Text.pack . show
