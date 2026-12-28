-- | The identity of a child workflow that runs one step of an agent run: a
-- coding agent or a declared tool.
--
-- The id names the parent run, its generation and the call-site key, so a
-- replayed parent finds the child it spawned. Runs admitted before Keiro 0.29
-- joined those parts with colons. 'stepChildOf' still reads that form, and
-- 'replayEarlierStepChild' returns the outcome such a run already journaled.
module Shikigami.Workflow.StepChild
  ( StepChildKind (..),
    StepChild (..),
    stepChildId,
    stepChildOf,
    stepChildRun,
    replayEarlierStepChild,
  )
where

import Control.Applicative ((<|>))
import Control.Monad (guard)
import Data.Aeson (FromJSON, Value (Object))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Effectful (Eff, IOE, (:>))
import Effectful.Exception (throwIO)
import Keiro.Workflow (Workflow, WorkflowId, currentRunGeneration, currentWorkflow)
import Keiro.Workflow.Schema (lookupStepResult)
import Keiro.Workflow.Types (childStepPrefix)
import Kiroku.Store.Effect (Store)
import Shikigami.Workflow.Identity (checkWorkflowId, scopedWorkflowId, workflowIdParts)
import Text.Read (readMaybe)

data StepChildKind = CodingAgentChild | DeclaredToolChild
  deriving stock (Bounded, Enum, Eq, Show)

data StepChild = StepChild
  { kind :: !StepChildKind,
    -- | The parent workflow's id.
    parent :: !Text,
    generation :: !Int,
    key :: !Text
  }
  deriving stock (Eq, Show)

stepChildId :: StepChild -> WorkflowId
stepChildId child = scopedWorkflowId (child.parent :| [kindText child.kind, generationText child]) child.key

-- | Read a child id back, in the current form or the earlier colon form.
stepChildOf :: Text -> Maybe StepChild
stepChildOf identifier = current <|> earlier
  where
    current = case workflowIdParts identifier of
      [parent, marker, generation, key] -> do
        kind <- listToMaybe [kind | kind <- [minBound ..], kindText kind == marker]
        child kind parent generation key
      _ -> Nothing
    earlier = listToMaybe (mapMaybe colons [minBound ..])
    colons kind = do
      let (parent, rest) = Text.breakOn (":" <> kindText kind <> ":") identifier
      (generation, key) <- Text.breakOn ":" <$> Text.stripPrefix (":" <> kindText kind <> ":") rest
      child kind parent generation =<< Text.stripPrefix ":" key
    child kind parent generation key = do
      guard (not (Text.null parent))
      number <- readMaybe (Text.unpack generation)
      pure StepChild {kind, parent, generation = number, key}

-- | The agent run a child id belongs to.
stepChildRun :: Text -> Maybe WorkflowId
stepChildRun identifier = stepChildOf identifier >>= either (const Nothing) Just . checkWorkflowId . (.parent)

-- | Run the dispatch, unless this run journaled the same child under its
-- earlier id. Nothing writes that label any more, so every replay decides the
-- same way. Keiro cannot resume the earlier child itself, so one without a
-- result is an error; launching its work a second time is never the answer.
replayEarlierStepChild :: (Workflow :> es, Store :> es, IOE :> es, FromJSON a) => StepChild -> Eff es a -> Eff es a
replayEarlierStepChild child dispatch = do
  (name, parent) <- currentWorkflow
  generation <- currentRunGeneration
  let recorded = lookupStepResult name parent generation
  recorded (label <> ":result") >>= \case
    Just stored -> maybe (refuse "has a recorded result that cannot be used") pure (completed stored)
    Nothing -> recorded label >>= maybe dispatch (const (refuse "did not finish"))
  where
    label = childStepPrefix <> earlierId
    earlierId = Text.intercalate ":" [child.parent, kindText child.kind, generationText child, child.key]
    completed = \case
      Object fields | Just value <- KeyMap.lookup "ok" fields, Aeson.Success outcome <- Aeson.fromJSON value -> Just outcome
      _ -> Nothing
    refuse problem = throwIO (userError (Text.unpack ("step child " <> earlierId <> " started before the Keiro 0.29 upgrade and " <> problem <> "; cancel this run and start it again")))

kindText :: StepChildKind -> Text
kindText = \case
  CodingAgentChild -> "coding-agent"
  DeclaredToolChild -> "declared-tool"

generationText :: StepChild -> Text
generationText child = Text.pack (show child.generation)
