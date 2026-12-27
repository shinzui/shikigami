-- | Assignment admission freezes loaded inputs once. Mutable Skill files,
-- process defaults and provider leases are never consulted to reinterpret an
-- existing execution or its accepted terminal result.
module Shikigami.Execution.Start
  ( SkillAssignment (..),
    SkillInput (..),
    admitSkillExecution,
    checkSkillModel,
    admitWorkspaceSkillExecution,
    admitObjectiveSkillExecution,
    admitObjectiveWorkspaceSkillExecution,
    readExecutionResult,
    readExecutionVerdict,
  )
where

import Baikai.Model qualified as Model
import Data.Aeson (Value)
import Data.Aeson qualified as Aeson
import Data.Generics.Labels ()
import Data.Text qualified as Text
import Effectful (Eff)
import Keiro.Workflow.Types (WorkflowId (..))
import Kioku.Id (SessionId)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEffects)
import Shikigami.Attestation.Resolve (ResolvedProfile)
import Shikigami.Behavior.CliSession (isCliSessionModel)
import Shikigami.Behavior.Input (BehaviorInput)
import Shikigami.Behavior.Run (BehaviorEnv (..))
import Shikigami.Behavior.Skill (SkillDir, SkillManifest (..), loadSkillManifest, skillRequestText)
import Shikigami.Capability.Overlay (ResolvedCapabilitySet)
import Shikigami.Duration (durationTime)
import Shikigami.Execution.Driver (ExecutionDriverResult (..), ExecutionStart (..))
import Shikigami.Execution.Executor (ExecutionRuntime (..), runExecutionStore)
import Shikigami.Execution.Policy (selectContextView)
import Shikigami.Execution.Policy.Types (HarnessPolicy (..))
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.SelectionRuntime (pinnedInputBounds, resolvePinnedEnv)
import Shikigami.Execution.Store qualified as Store
import Shikigami.Execution.Tools (ExecutionToolMenu (..))
import Shikigami.Execution.Transcript
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Objective.Scope (ObjectiveScope)
import Shikigami.Prelude
import Shikigami.Workspace.Instructions (WorkspaceAdmission (..), instructionPrompt)
import System.Timeout (timeout)

data SkillAssignment = SkillAssignment
  { validatedCommit :: !(Maybe [Text]),
    runId :: !WorkflowId,
    agent :: !AgentName,
    identity :: !AgentIdentity,
    sessionId :: !SessionId,
    selection :: !ExecutionSelection,
    sanctionedProfile :: !(Maybe ResolvedProfile),
    capabilities :: !ResolvedCapabilitySet,
    policy :: !(Either Text HarnessPolicy),
    skillDir :: !SkillDir,
    input :: !(IO (Either ExecutionError SkillInput))
  }
  deriving stock (Generic)

data SkillInput = SkillInput
  { request :: !BehaviorInput,
    history :: ![ReplayMessage]
  }
  deriving stock (Generic)

checkSkillModel :: HarnessPolicy -> Model.Model -> Either ExecutionError ()
checkSkillModel policy model =
  when (isJust policy.discovery && isCliSessionModel model) (Left (ExecutionPolicyRefused "tool discovery is unsupported for CLI sessions"))

admitSkillExecution :: ExecutionRuntime -> (ExecutionSnapshot -> IO (Either ExecutionError ExecutionToolMenu)) -> SkillAssignment -> IO (Either ExecutionError ExecutionStart)
admitSkillExecution = admitSkillExecutionWithWorkspace (pure (Right Nothing))

-- | Only the new governed admission branch supplies this trusted loader. Resume
-- reads the retained bundle and never calls the loader or mutable worktree.
admitWorkspaceSkillExecution :: IO (Either ExecutionError WorkspaceAdmission) -> ExecutionRuntime -> (ExecutionSnapshot -> IO (Either ExecutionError ExecutionToolMenu)) -> SkillAssignment -> IO (Either ExecutionError ExecutionStart)
admitWorkspaceSkillExecution load = admitSkillExecutionWithWorkspace (fmap Just <$> load)

admitSkillExecutionWithWorkspace :: IO (Either ExecutionError (Maybe WorkspaceAdmission)) -> ExecutionRuntime -> (ExecutionSnapshot -> IO (Either ExecutionError ExecutionToolMenu)) -> SkillAssignment -> IO (Either ExecutionError ExecutionStart)
admitSkillExecutionWithWorkspace loadWorkspace = admitSkillExecutionWithAdmissions loadWorkspace (pure (Right Nothing))

-- Both loaders are trusted process resources. Accepted execution recovery reads
-- the frozen snapshot before consulting either loader or mutable configuration.
admitObjectiveSkillExecution :: IO (Either ExecutionError (Maybe ObjectiveScope)) -> ExecutionRuntime -> (ExecutionSnapshot -> IO (Either ExecutionError ExecutionToolMenu)) -> SkillAssignment -> IO (Either ExecutionError ExecutionStart)
admitObjectiveSkillExecution = admitSkillExecutionWithAdmissions (pure (Right Nothing))

admitObjectiveWorkspaceSkillExecution :: IO (Either ExecutionError WorkspaceAdmission) -> IO (Either ExecutionError (Maybe ObjectiveScope)) -> ExecutionRuntime -> (ExecutionSnapshot -> IO (Either ExecutionError ExecutionToolMenu)) -> SkillAssignment -> IO (Either ExecutionError ExecutionStart)
admitObjectiveWorkspaceSkillExecution load = admitSkillExecutionWithAdmissions (fmap Just <$> load)

admitSkillExecutionWithAdmissions :: IO (Either ExecutionError (Maybe WorkspaceAdmission)) -> IO (Either ExecutionError (Maybe ObjectiveScope)) -> ExecutionRuntime -> (ExecutionSnapshot -> IO (Either ExecutionError ExecutionToolMenu)) -> SkillAssignment -> IO (Either ExecutionError ExecutionStart)
admitSkillExecutionWithAdmissions loadWorkspace loadObjectives runtime describe assignment = do
  existing <- owned (Store.inspectExecution execution)
  case existing of
    Left err -> pure (Left err)
    Right (Just _) -> do
      access <- owned (Store.authorizeReplay execution assignment.identity (runtime.replayAuthority assignment.identity))
      case access of
        Left err -> pure (Left err)
        Right permit -> do
          loaded <- owned (Store.loadExecution permit)
          pure do
            (snapshot, _) <- loaded
            unless (snapshot.identity == assignment.identity && snapshot.agent == assignment.agent && snapshot.runId == assignment.runId && snapshot.sessionId == assignment.sessionId && snapshot.selection == assignment.selection) (Left ExecutionIdentityConflict)
            pure (ExecutionStart execution)
    Right Nothing -> do
      manifest <- loadSkillManifest assignment.skillDir
      case manifest of
        Left _ -> pure (Left (ExecutionPolicyRefused "Skill instructions are unavailable or invalid"))
        Right skill -> do
          supplied <- assignment.input
          case supplied of
            Left err -> pure (Left err)
            Right input -> case assignment.policy of
              Left reason -> pure (Left (ExecutionPolicyRefused reason))
              Right policy -> do
                loadedWorkspace <- loadWorkspace
                loadedObjectives <- case loadedWorkspace of
                  Left err -> pure (Left err)
                  Right _ -> fromMaybe (Left (ExecutionPolicyRefused "objective admission exceeded its deadline")) <$> timeout (max 1 (min 30 (floor (durationTime runtime.timeoutSeconds))) * 1000000) loadObjectives
                case (loadedWorkspace, loadedObjectives) of
                  (Left err, _) -> pure (Left err)
                  (_, Left err) -> pure (Left err)
                  (Right workspace, Right objectiveScope) -> do
                    let initial =
                          ExecutionSnapshot
                            { format = V1,
                              executionId = execution,
                              runId = assignment.runId,
                              agent = assignment.agent,
                              identity = assignment.identity,
                              sessionId = assignment.sessionId,
                              selection = assignment.selection,
                              sanctionedProfile = assignment.sanctionedProfile,
                              instructions = SkillInstructions skill.name skill.description skill.body,
                              initialContext = ReplayContext RequestContext (Just (skill.description <> maybe "" (instructionPrompt . (.instructions)) workspace)) (input.history <> [RequestTurn [TextBlock (skillRequestText skill input.request)] Nothing]),
                              capabilities = assignment.capabilities,
                              offeredTools = toJSON ([] :: [Aeson.Value]),
                              policy = policy & #backgroundSummary .~ Nothing & #prefixSummaries .~ Nothing,
                              toolBindings = [],
                              workspace,
                              objectiveScope,
                              inputBounds = Nothing,
                              completion = Nothing
                            }
                    case validateSnapshot initial >> when (isJust workspace) (void (selectContextView policy initial.initialContext)) >> void (Store.payloadReference (toJSON initial)) >> pinnedInputBounds (runtime.selectionRuntime initial) assignment.selection of
                      Left err -> pure (Left err)
                      Right _ | Right (_, selected) <- resolvePinnedEnv (runtime.selectionRuntime initial) assignment.selection, Left err <- checkSkillModel policy selected.model -> pure (Left err)
                      Right bounds -> do
                        authority <- runtime.authorize initial
                        case authority of
                          Left detail -> pure (Left (ExecutionPolicyRefused ("fresh assignment authority refused: " <> Text.take 256 detail)))
                          Right () -> do
                            described <- timeout (max 1 (min 30 (floor (durationTime runtime.timeoutSeconds))) * 1000000) (describe initial)
                            let menu = fromMaybe (Left (ExecutionPolicyRefused "tool menu description exceeded its admission deadline")) described
                            case menu of
                              Left err -> pure (Left err)
                              Right frozen -> do
                                let eligible = case resolvePinnedEnv (runtime.selectionRuntime initial) assignment.selection of
                                      Right (_, env) -> not (isCliSessionModel env.model)
                                      Left _ -> False
                                    frozenPolicy = if eligible then policy else policy & #backgroundSummary .~ Nothing & #prefixSummaries .~ Nothing
                                    selected = initial & #policy .~ frozenPolicy & #inputBounds .~ Just bounds & #offeredTools .~ frozen.offeredTools & #toolBindings .~ frozen.toolBindings
                                admitted <- owned do
                                  requirement <- Store.resolveCompletion selected assignment.validatedCommit
                                  case requirement of
                                    Left err -> pure (Left err)
                                    Right completion -> Store.admitExecution (selected & #completion .~ completion)
                                case admitted of
                                  Right _ -> pure (Right (ExecutionStart execution))
                                  -- Another admission may have won after the initial
                                  -- read. Its frozen snapshot wins even if the file or
                                  -- process configuration changed between attempts.
                                  Left ExecutionIdentityConflict -> admitSkillExecutionWithAdmissions loadWorkspace loadObjectives runtime describe assignment
                                  Left err -> pure (Left err)
  where
    execution = executionIdFor assignment.selection.assignmentId
    owned :: Eff AppEffects (Either ExecutionError a) -> IO (Either ExecutionError a)
    owned = runExecutionStore runtime

-- Read terminal metadata even for task failure, without granting access to
-- the protected reply. The parent only accepts its own admitted child.
readExecutionVerdict :: ExecutionRuntime -> AgentIdentity -> ExecutionStart -> ExecutionDriverResult -> IO (Either ExecutionError (Maybe ValidationDecision))
readExecutionVerdict runtime identity start accepted = do
  metadata <- runExecutionStore runtime (Store.inspectExecution start.executionId)
  pure do
    (state, binding, _) <- metadata >>= maybe (Left ExecutionIdentityConflict) Right
    unless (start.executionId == accepted.executionId && state.executionId == accepted.executionId && binding.identity == identity && state.phase == accepted.phase && state.result == accepted.result && state.failure == accepted.failure) (Left ExecutionIdentityConflict)
    case (state.phase, state.failure, state.verdict) of
      (Succeeded, Nothing, Just decision) | isJust state.result -> Right (Just decision)
      (Failed, Just ExecutionTaskFailed {}, Just decision) | isJust state.result -> Right (Just decision)
      (_, Just ExecutionTaskFailed {}, _) -> Left CorruptReplay
      (phase, _, Nothing) | phase `elem` [Failed, Cancelled, Unresolved] -> Right Nothing
      _ -> Left CorruptReplay

readExecutionResult :: ExecutionRuntime -> AgentIdentity -> ExecutionDriverResult -> IO (Either ExecutionError Value)
readExecutionResult runtime identity accepted = do
  metadata <- owned (Store.inspectExecution accepted.executionId)
  case metadata of
    Right (Just (state, binding, _))
      | binding.identity == identity && state.phase == accepted.phase && state.result == accepted.result && state.failure == accepted.failure ->
          if state.phase /= Succeeded
            then pure (Left (fromMaybe ExecutionCommandRefused state.failure))
            else do
              access <- owned (Store.authorizeReplay accepted.executionId identity (runtime.replayAuthority identity))
              case (access, state.result) of
                (Right permit, Just ref) -> owned (Store.readReplayPayload permit "execution-result" ref)
                (Left err, _) -> pure (Left err)
                _ -> pure (Left CorruptReplay)
    Left err -> pure (Left err)
    _ -> pure (Left ExecutionIdentityConflict)
  where
    owned :: Eff AppEffects (Either ExecutionError a) -> IO (Either ExecutionError a)
    owned = runExecutionStore runtime
