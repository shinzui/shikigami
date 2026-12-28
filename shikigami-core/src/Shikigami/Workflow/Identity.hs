-- | How Shikigami builds and admits workflow ids.
--
-- Keiro 0.28 made 'WorkflowId' and 'WorkflowName' abstract. An id may not hold
-- @:@ or @#@, because Keiro uses both to delimit the names it derives from an
-- id, and it parks a stored instance whose id does. Every id Shikigami mints
-- comes from here, so one module owns the encoding (ADR-155).
module Shikigami.Workflow.Identity
  ( -- * Text from outside this process
    checkWorkflowId,
    checkWorkflowName,
    awakeableOwner,
    parseWorkflowId,
    parseWorkflowName,

    -- * Text this program chose
    knownWorkflowId,
    knownWorkflowName,

    -- * Ids made of several coordinates
    scopedWorkflowId,
    workflowIdParts,
  )
where

import Data.Aeson.Types (Parser)
import Data.Bifunctor (first)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Stack (HasCallStack)
import Keiro.Workflow.Awakeable.Schema (AwakeableRow (..))
import Keiro.Workflow.Types (WorkflowId, WorkflowName, mkWorkflowDefinitionName, mkWorkflowId)

checkWorkflowId :: Text -> Either Text WorkflowId
checkWorkflowId = first (Text.pack . show) . mkWorkflowId

-- | Declared names keep their dots and hyphens.
checkWorkflowName :: Text -> Either Text WorkflowName
checkWorkflowName = first (Text.pack . show) . mkWorkflowDefinitionName

-- | The workflow that waits on an awakeable. Keiro parks an owner whose stored
-- id it refuses, so nothing may append to that journal.
awakeableOwner :: AwakeableRow -> Either Text (WorkflowName, WorkflowId)
awakeableOwner row = (,) <$> checkWorkflowName row.ownerWorkflowName <*> checkWorkflowId row.ownerWorkflowId

parseWorkflowId :: Text -> Parser WorkflowId
parseWorkflowId = either (fail . Text.unpack) pure . checkWorkflowId

parseWorkflowName :: Text -> Parser WorkflowName
parseWorkflowName = either (fail . Text.unpack) pure . checkWorkflowName

-- | For a literal, or for text whose construction already excludes the
-- delimiters, such as a rendered UUID. Never for text read from a caller, a
-- database or a document.
knownWorkflowId :: (HasCallStack) => Text -> WorkflowId
knownWorkflowId = either (error . Text.unpack) id . checkWorkflowId

knownWorkflowName :: (HasCallStack) => Text -> WorkflowName
knownWorkflowName = either (error . Text.unpack) id . checkWorkflowName

-- | A scope and its coordinates, joined by @~@. Each coordinate is escaped, so
-- different coordinates never share an id and 'workflowIdParts' recovers them.
scopedWorkflowId :: NonEmpty Text -> Text -> WorkflowId
scopedWorkflowId leading final =
  -- Total: escaping removes both delimiters and the joint makes it nonempty.
  knownWorkflowId (Text.intercalate "~" (map escape (NonEmpty.toList leading <> [final])))

workflowIdParts :: Text -> [Text]
workflowIdParts = map unescape . Text.splitOn "~"

escape :: Text -> Text
escape = Text.concatMap \case
  '%' -> "%25"
  ':' -> "%3A"
  '#' -> "%23"
  '~' -> "%7E"
  other -> Text.singleton other

-- The escapes hold no escape themselves once @%25@ is undone last.
unescape :: Text -> Text
unescape = Text.replace "%25" "%" . Text.replace "%7E" "~" . Text.replace "%23" "#" . Text.replace "%3A" ":"
