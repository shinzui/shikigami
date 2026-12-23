-- | Checking a playbook run before its first step (plan 154, M4).
--
-- A new local run pins its bundle once, checks every repository that bundle
-- and payload can name, asks for all missing grants with one answer, and hands
-- the same pinned bundle to the run's @playbook-admission@ step. A run whose
-- admission is already journaled is not checked again: its journal decides.
module Shikigami.Agent.Command.PlaybookAdmission
  ( PlaybookRun (..),
    PlaybookAdmission (..),
    admitPlaybookRun,
    renderBatchFailure,
  )
where

import Data.Aeson (Value)
import Data.Aeson qualified as Aeson
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (WorkflowId (..))
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.Preflight (PlaybookReadiness (..), PreflightHost (..), ProposalDisposition, passed, playbookRunChecks, renderCheck)
import Shikigami.Playbook (PinnedPlaybook, pinPlaybook)
import Shikigami.Repository (repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals (RepositorySelector)
import Shikigami.Trust.LocalOperator.Grant (BatchGrantFailure (..), GrantRefusal (OperatorDeclined), Interaction (..), LocalGrant, confirmGrants, renderGrantRefusal)

-- | The run a check is for, as its journaled job has it.
data PlaybookRun = PlaybookRun
  { runId :: !WorkflowId,
    payload :: !Value,
    repository :: !(Maybe RepositorySelector),
    -- | The run's step index, empty for a new run.
    journal :: !(Map Text Value)
  }

data PlaybookAdmission
  = -- | Not a playbook, or a run whose admission is journaled.
    NothingToCheck
  | -- | Every repository is ready. The loader gives the checked bundle to this
    -- run's admission step, refuses that run any other bundle, and loads other
    -- runs' bundles as usual.
    ReadyToRun !(Maybe ProposalDisposition) !(WorkflowId -> FilePath -> IO (Either [Text] PinnedPlaybook))

-- | Check a local run, asking at most once. A refusal names every problem with
-- its fix; nothing is granted unless all other checks pass.
admitPlaybookRun :: PreflightHost -> Interaction -> (LocalGrant -> IO (Either Text ())) -> AgentDecl -> PlaybookRun -> IO (Either [Text] PlaybookAdmission)
admitPlaybookRun host interaction recordGrant loaded run
  | Map.member "playbook-admission" run.journal = pure (Right NothingToCheck)
  | otherwise = case resolvedDeclaration of
      Left problem -> pure (Left [problem])
      Right decl -> case decl.behavior of
        Playbook {bundle} -> do
          let path = Text.unpack bundle
          pinPlaybook path >>= \case
            Left problems -> pure (Left problems)
            Right pinned -> do
              let check = playbookRunChecks host decl pinned run.payload run.repository (Just run.runId)
                  ready readiness = Right (ReadyToRun readiness.proposal (checkedLoader path pinned))
              readiness <- check
              case (readiness.blockers, NonEmpty.nonEmpty readiness.missing, interaction) of
                (blockers@(_ : _), _, _) -> pure (Left (renderCheck <$> blockers))
                ([], Nothing, _) -> pure (ready readiness)
                ([], Just missing, Unattended) ->
                  pure (Left (["no stored grant for this declaration on " <> Text.intercalate ", " (repositoryIdText . (.identity) <$> NonEmpty.toList missing)] <> maybe [] (\repair -> ["confirm all of them once in a terminal with: " <> repair]) readiness.repair))
                ([], Just missing, Interactive ask) ->
                  confirmGrants ask host.store recordGrant decl missing >>= \case
                    Left failure -> pure (Left (renderBatchFailure failure))
                    Right _ -> do
                      -- The answer may have taken a while: check again.
                      again <- check
                      pure case filter (not . passed) again.checks of
                        [] -> ready again
                        failed -> Left (renderCheck <$> failed)
        _ -> pure (Right NothingToCheck)
  where
    -- An interrupted start may have journaled the declaration already.
    resolvedDeclaration = case Map.lookup "lookup-agent" run.journal of
      Nothing -> Right loaded
      Just value -> case Aeson.fromJSON value of
        Aeson.Success (Just journaled)
          | journaled == loaded -> Right journaled
          | otherwise -> Left "the declaration changed since this run started; restore it, or start a new run"
        Aeson.Success Nothing -> Right loaded
        Aeson.Error problem -> Left ("the run's journaled declaration is unreadable: " <> Text.pack problem)
    checkedLoader path pinned asking wanted
      | asking /= run.runId = pinPlaybook wanted
      | wanted == path = pure (Right pinned)
      | otherwise = pure (Left ["the run's bundle " <> Text.pack wanted <> " is not the checked one, " <> Text.pack path])

renderBatchFailure :: BatchGrantFailure -> [Text]
renderBatchFailure failure = case failure.reason of
  OperatorDeclined -> ["the operator declined; nothing was granted"]
  reason ->
    [maybe "" (\target -> repositoryIdText target <> ": ") failure.failedTarget <> renderGrantRefusal reason]
      <> [ "granted before the failure: " <> Text.intercalate ", " (repositoryIdText . (.repository) <$> failure.stored) <> "; repeating the command asks only for the rest"
         | not (null failure.stored)
         ]
