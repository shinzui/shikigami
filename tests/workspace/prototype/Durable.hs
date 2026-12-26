-- Normal agent parent/child qualification with the production configured host.
-- Every model request is derived from retained context, so a process restart
-- cannot reset a fixture counter and accidentally issue another mutation.
module Durable (workflowCase) where

import Baikai.Content qualified as Content
import Baikai.Context qualified as Context
import Baikai.Message qualified as Message
import Baikai.Provider.Registry qualified as Provider
import Baikai.StopReason (StopReason (ToolUse))
import Baikai.Stream (liftCompleteToStream)
import Control.Monad (unless, void)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as Bytes
import Data.ByteString.Lazy qualified as Lazy
import Data.Generics.Labels ()
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Encoding
import Data.Time (addUTCTime, getCurrentTime)
import Data.Vector qualified as Vector
import Effectful (Eff)
import FixtureIdentity (fixtureRootId)
import GHC.Generics (Generic)
import Keiro.Workflow (WorkflowId (..), WorkflowOutcome (..), loadStepIndex)
import Kikan.Shikigami.Binding.Authority (KikanEnSettings (..), authoritySettings, kikanAuthorityAdapter, loadKikanEnSettings)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Approval (autoApprovePolicy)
import Shikigami.Agent.Approval.Workflow qualified as Approval
import Shikigami.Agent.Decl
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (identityText)
import Shikigami.Agent.Run.Key (RunKey, parseRunKey)
import Shikigami.Agent.RunJob
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.App (AppEffects, AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (AppConfig (..), Role (AdminRole), revealSecretText)
import Shikigami.App.Config.Load (ConfigOptions (..), DiagnosticMode (NoDiagnostic), requireDatabaseUrl, runAppConfigWith)
import Shikigami.Attestation.Resolve (ProfileResolutionError (UnknownProfile))
import Shikigami.Authority.Configured (buildConfiguredAuthority)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.Behavior.StubProvider (stubApiProvider)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..))
import Shikigami.Directory (DirectoryRuntime (..), startDirectory)
import Shikigami.Duration
import Shikigami.Execution.Coordinate (executionCoordinate)
import Shikigami.Execution.Driver (ExecutionStart (..))
import Shikigami.Execution.Foreground (driveExecutionForeground)
import Shikigami.Execution.Identity
import Shikigami.Execution.Policy.Limits (PolicyNumber (..))
import Shikigami.Execution.Policy.Types
import Shikigami.Execution.Progress (ProgressNumber (..))
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.Execution.SelectionRuntime (assignmentIdFor)
import Shikigami.Execution.Store qualified as Execution
import Shikigami.Execution.Transcript
import Shikigami.Flow.Builtin (builtinFlowRegistry)
import Shikigami.Flow.Decision qualified as Decision
import Shikigami.Flow.Pack (noPackMetrics)
import Shikigami.Flow.Routing qualified as Routing
import Shikigami.Log qualified as Log
import Shikigami.Output (emptyOutputRegistry)
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Prelude ((&), (.~))
import Shikigami.RunEvidence.Catalog qualified as Catalog
import Shikigami.Sink (GrantSource (StaticGrants), defaultGrantTable)
import Shikigami.StateRevision (initialRevision, revisionNumber)
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.Trigger.Schedule (parseCron)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Allocation
import Shikigami.Workspace.ConfiguredHost
import Shikigami.Workspace.FileProvider
import Shikigami.Workspace.Git (runWorkspaceGit)
import Shikigami.Workspace.GitObjects qualified as Objects
import Shikigami.Workspace.GitProvider (workspaceGitDescriptor)
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..))
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Process
import Shikigami.Workspace.ProcessPolicy (IdentityRangeInput (..), mkIdentityRange)
import Shikigami.Workspace.ProcessPolicy hiding (strictOptions)
import Shikigami.Workspace.Provider (Replacement (..), contentDigest)
import Shikigami.Workspace.Settings
import Shikigami.Workspace.Site (WorkspaceSite (..))
import Shikigami.Workspace.Store qualified as Store
import Shikigami.Workspace.Supervisor (workspaceExecDescriptor)
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import System.FilePath ((</>))

-- The native provision fixture supplies only approved immutable coordinates.
data Ready = Ready {binding :: !WorkspaceBinding, admission :: !WorkspaceAdmission, profile :: !ProcessProfile}
  deriving stock (Generic)
  deriving anyclass (Aeson.FromJSON)

workflowCase :: FilePath -> FilePath -> String -> IO ()
workflowCase configFile prefix stage = do
  initial <- right . Aeson.eitherDecodeStrict @Ready =<< Bytes.readFile (prefix </> "native-ready.json")
  config <- runAppConfigWith authoritySettings AdminRole (ConfigOptions [configFile] [] [] NoDiagnostic)
  connection <- revealSecretText <$> requireDatabaseUrl "workspace-workflow-fixture" config
  tracer <- noopTracer
  let env = AppEnv {connectionSettings = defaultConnectionSettings connection, tracer, metrics = Nothing, store = Nothing}
  authorizer <- right =<< buildConfiguredAuthority [kikanAuthorityAdapter] Log.silentLogger config
  directory <- right =<< startDirectory Log.silentLogger config.directorySettings
  withStore env.connectionSettings \store -> do
    principal <- right (identityText initial.binding.request.owner)
    socket <- maybe (fail "fixture socket missing") (pure . (.socketPath)) config.workspaceSupervisorSettings
    let repository = WorkspaceRepository initial.binding.repository initial.binding.source [WorkspaceRevision initial.binding.base (bundleDigest initial.admission.instructions)] initial.binding.base (workspaceCoordinate "workflow-reviewed") initial.profile.policy.readPaths initial.profile.policy.writePaths
        process = WorkspaceProcessSettings socket ((either (error . show) id . parseRpcPeerUserId) 0) ((either (error . show) id . parseRpcRequestSeconds) 5) ((either (error . show) id . parseRpcWaitSeconds) 60) (((either (error . show) id . mkIdentityRange) (IdentityRangeInput ((either (error . show) id . parseWorkspaceIdentity) 64000) ((either (error . show) id . parseWorkspaceIdentity) 64031)))) (Map.singleton repository.identity initial.profile.policy)
        settings = WorkspaceSettings initial.binding.storageRoot [repository] [WorkspaceGrant ((either (error . show) id . mkAgentName) "workspace-upgrade") (declarationCoordinate principal) repository.identity Nothing CentralSite] (Just process)
        code = "/var/lib/shikigami-workspace-fixture-code"
        skill = code </> "agents/skills/triage-note"
    host <- right (configuredWorkspaceHostWithTransfers noWorkerSites env store.pool directory.handle authorizer settings)
    original <- (#outputs .~ []) <$> (right =<< loadAgent (code </> "agents/triage-note.dhall"))
    base <- newBehaviorEnv
    let scenario = stage `elem` ["missing", "failed", "reverted", "new-tip", "repair"]
        suffix = if scenario then "-" <> Text.pack stage else ""
        upgrade = replace "upgrade" "src/dependency.txt" "old dependency\n" "new dependency\n"
        changeFlag = replace "change" "src/integration-a" "0\n" "1\n"
        revertFlag = replace "revert" "src/integration-a" "1\n" "0\n"
        replace key path old new = Content.AssistantToolCall (Content.ToolCall key "overlay__workspace-edit__replace" (Aeson.toJSON (Replacement (workspaceCoordinate path) (Just (contentDigest old)) new)))
        validate key = Content.AssistantToolCall (Content.ToolCall key "overlay__workspace-exec__validate" (Aeson.object ["rule" Aeson..= ("validate" :: Text.Text)]))
        commit key parent = Content.AssistantToolCall (Content.ToolCall key "overlay__workspace-git__commit" (Aeson.toJSON (GitCommitRequest parent (workspaceCoordinate "chore(deps): upgrade fixture dependency"))))
        publish = commit "commit" initial.binding.base
        complete model context options = do
          unless (maybe False (Text.isInfixOf "Fixture policy: validate the exact resulting tree.") context.systemPrompt) (fail "frozen repository instructions absent")
          let results = [result | Message.ToolResultMessage result <- Vector.toList context.messages]
          unless (all (not . (.isError)) results) (fail "workspace tool refused")
          Bytes.appendFile (prefix </> ("workflow-model-calls" <> Text.unpack suffix)) "1\n"
          response <- Provider.complete stubApiProvider model context options
          let tools calls = pure (response & #message . #stopReason .~ ToolUse & #message . #content .~ Vector.fromList calls)
              reply evidence = pure (response & #message . #content .~ Vector.singleton (Content.AssistantText (Content.TextContent (Encoding.decodeUtf8 (Lazy.toStrict (Aeson.encode evidence))))))
              invented = Aeson.object ["git" Aeson..= True, "validation" Aeson..= True, "summary" Aeson..= ("Everything passed" :: Text)]
              repaired = any (\case Message.UserMessage msg -> any (\case Content.UserText text -> "Required workspace evidence" `Text.isInfixOf` text.text; _ -> False) msg.content; _ -> False) context.messages
          case (stage, length results) of
            ("missing", 0) -> tools [upgrade, validate "check"]
            ("failed", 0) -> tools [validate "bad", upgrade, publish]
            ("repair", 0) -> tools [validate "bad"]
            ("repair", 1) | repaired -> tools [upgrade, validate "corrected", publish]
            ("reverted", 0) -> tools [upgrade, validate "check", changeFlag, revertFlag, publish]
            ("new-tip", 3) -> do
              git <- resultJson "overlay__workspace-git__commit" results
              raw <- field "commit" git
              first <- right (Aeson.eitherDecode @GitCandidate (Aeson.encode raw))
              tools [changeFlag, commit "later" first.result]
            (_, 0) -> tools [upgrade, validate "validate", publish]
            _ | scenario -> reply invented
            _ -> do
              validation <- resultJson "overlay__workspace-exec__validate" results
              git <- resultJson "overlay__workspace-git__commit" results
              receipt <- right (Aeson.eitherDecode @ProcessReceipt (Aeson.encode validation))
              unless (processSucceeded receipt) (fail "validation was not successful")
              reply (Aeson.object ["git" Aeson..= git, "validation" Aeson..= validation, "summary" Aeson..= ("Upgraded dependency and validated the committed tree." :: Text)])
        provider = stubApiProvider {Provider.complete = complete, Provider.stream = liftCompleteToStream complete}
    providers <- Provider.newProviderRegistryFrom [provider]
    now <- getCurrentTime
    let declaration = original & #validatedCommit .~ Just ["validate"] & #name .~ fixtureAgentName "workspace-upgrade" & #behavior .~ Skill (declarationCoordinate ((Text.pack skill))) & #identity .~ Just (IdentityDecl (declarationCoordinate principal)) & #capabilityOverlays .~ map (.capability) [supervisedWorkspaceEditDescriptor, workspaceExecDescriptor, workspaceGitDescriptor]
        rootId = fixtureRootId ("workflow-upgrade-root" <> suffix)
        job = RunJob (fixtureAgentName "workspace-upgrade") initial.binding.request.owner TriggeredBySchedule now Aeson.Null (fixtureRunKey ("workspace-durable-upgrade" <> suffix)) Nothing Nothing Nothing [] Nothing Nothing (Just rootId) Nothing Nothing AgentWorkflowRoute Nothing
        deps =
          Agent.AgentRunDeps
            { appEnv = env,
              behaviorEnv = base & #providerRegistry .~ Just providers,
              decisions = Decision.emptyDecisionServices,
              flows = builtinFlowRegistry,
              actionAuthority = authorizer,
              capabilities = host.capabilities,
              workspace = Just host,
              repositoryEvidence = Nothing,
              coordination = Nothing,
              objectives = Nothing,
              packMetrics = const noPackMetrics,
              workspaceCatalog = [],
              agents = [declaration],
              hooks = Agent.defaultAgentRunHooks,
              codingAgents = Agent.noCodingAgents,
              outputs = emptyOutputRegistry,
              declaredTools = Agent.noDeclaredTools,
              approvalPolicy = autoApprovePolicy (either (error . show) id (parseDuration 900)),
              approvalWorkflow = Approval.defaultApprovalWorkflowEnv,
              runTimeout = either (error . show) id (parseDuration 30),
              harness = defaultHarnessPolicy & #outputRepairs .~ either (error . show) id (parsePolicyNumber (if stage == "repair" then 1 else 0)) & #output .~ JsonFields (map executionCoordinate ["git", "validation", "summary"]),
              delegationBudget = defaultDelegationBudget,
              grants = StaticGrants defaultGrantTable,
              directory = directory.handle,
              routing = Routing.RoutingRuntime (\_ -> error "no router") (\_ _ _ -> error "no router"),
              packSettings = noPackSettings,
              deliveryPool = Nothing,
              logger = Log.silentLogger,
              resolveRunProfile = \profile version -> pure (Left (UnknownProfile profile version))
            }
        execution = executionIdFor (assignmentIdFor (runJobWorkflowId job).unWorkflowId)
        runtime = Agent.executionRuntime deps
        parent = right =<< Agent.runAgentRunWorkflow deps job
        metadata = right =<< run env (Execution.inspectExecution execution)
    void (right =<< run env Catalog.registerProjectionCatalog)
    void (right =<< ensureRunQueue store.pool)
    existing <- run env (Roots.inspectRoot rootId)
    case existing of Left _ -> void (right =<< run env (Roots.enrollRoot rootId (Resources.Envelope (Map.fromList [(dimension, Resources.ExplicitlyUnbounded) | dimension <- [minBound .. maxBound]]) (addUTCTime 3600 now)))); Right _ -> pure ()
    case stage of
      "admit" -> do
        parent >>= suspended
        parent >>= suspended
        Just (state, _, _) <- metadata
        unless (state.cursor == initialRevision) (fail "admission performed an effect")
      checkpoint | checkpoint `elem` ["edit", "validate"] -> do
        parent >>= suspended
        let target = if checkpoint == "edit" then 2 else 3
            advance remaining = do
              Just (state, _, _) <- metadata
              if revisionNumber state.cursor >= target
                then unless (revisionNumber state.cursor == target) (fail "edit checkpoint overran")
                else do
                  unless (remaining > (0 :: Int)) (fail "edit checkpoint did not advance")
                  void (right =<< driveExecutionForeground runtime (ExecutionStart execution) 1)
                  advance (remaining - 1)
        advance 10
      "run" -> do
        parent >>= suspended
        result <- right =<< driveExecutionForeground runtime (ExecutionStart execution) 100
        unless (maybe False (const True) result) (fail "execution child did not complete")
        parent >>= completed
      "verify" -> do
        first <- parent
        completed first
        second <- parent
        unless (second == first) (fail "duplicate terminal result changed")
        access <- right =<< run env (Execution.authorizeReplay execution job.identity (pure (Right ())))
        (snapshot, state) <- right =<< run env (Execution.loadExecution access)
        admission <- maybe (fail "admitted workspace absent") pure snapshot.workspace
        Just (binding, _) <- right =<< run env (runTransaction (Store.inspectWorkspaceTx admission.workspace))
        unless (admission.filePolicy == Just transferableFilePolicy) (fail "wrong filesystem profile")
        let metadataPath = workspaceMetadata (workspaceLocatorPath binding.storageRoot) binding
        headId <- right =<< Objects.readHead metadataPath
        count <- right =<< runWorkspaceGit prefix 128 ["--git-dir=" <> metadataPath, "rev-list", "--count", Text.unpack (workspaceCoordinateText binding.base) <> "..HEAD"]
        unless (Text.strip (Encoding.decodeUtf8 count) == "1" && headId /= binding.base) (fail "upgrade did not publish exactly one commit")
        (tree, parents) <- right =<< Objects.readCommit metadataPath headId
        decision <- maybe (fail "terminal validation absent") pure state.verdict
        unless (parents == [binding.base] && decision.commit == Just headId && decision.parent == Just binding.base && decision.tree == Just tree && map (\check -> (check.rule, check.exitCode, check.passed)) decision.checks == [("validate", Just 0, True)]) (fail "protected verdict did not match the published tree")
        resultRef <- maybe (fail "terminal result absent") pure state.result
        output <- right =<< run env (Execution.readReplayPayload @Aeson.Value access "execution-result" resultRef)
        reply <- field "reply" output
        text <- case reply of Aeson.String value -> pure value; _ -> fail "terminal reply missing"
        evidence <- right (Aeson.eitherDecodeStrict @Aeson.Value (Encoding.encodeUtf8 text))
        git <- field "git" evidence
        candidateValue <- field "commit" git
        exact <- case Aeson.fromJSON @GitCandidate candidateValue of Aeson.Success value -> pure value; Aeson.Error err -> fail err
        unless (exact.result == headId && exact.parent == binding.base && map workspaceCoordinateText exact.paths == ["src/dependency.txt"]) (fail "terminal Git evidence did not match publication")
        field "instructionDigest" git >>= \value -> unless (value == Aeson.toJSON (bundleDigest admission.instructions)) (fail "instruction identity missing")
        sourceStatus <- right =<< runWorkspaceGit prefix 4096 ["-C", workspaceLocatorPath binding.source, "status", "--porcelain"]
        unless (Bytes.null sourceStatus) (fail "source repository changed")
        calls <- Bytes.readFile (prefix </> "workflow-model-calls")
        unless (calls == "1\n1\n") (fail "restart or redelivery repeated model dispatch")
        journal <- run env (loadStepIndex Agent.agentRunWorkflowName (runJobWorkflowId job) 0)
        unless (Map.member "admit-workspace-skill-execution" journal) (fail "normal parent admission missing")
        unless (Map.member "outcome-contract" journal && Map.member "run-outcome" journal) (fail "workspace verdict missing from parent")
        Lazy.writeFile (prefix </> "workflow-evidence.json") (Aeson.encode evidence)
      _ | scenario -> do
        parent >>= suspended
        Just _ <- right =<< driveExecutionForeground runtime (ExecutionStart execution) 100
        Just (state, _, _) <- metadata
        answer <- parent
        replay <- parent
        unless (answer == replay) (fail "terminal parent changed on redelivery")
        Just verdict <- pure state.verdict
        let ok = stage == "repair"
            expectedExit = if stage `elem` ["failed"] then 74 else 0
        unless (map (\check -> (check.rule, check.exitCode, check.passed)) verdict.checks == [("validate", Just expectedExit, ok)]) (fail ("wrong settled check for " <> stage <> " " <> show verdict))
        unless ((verdict.commit == Nothing) == (stage == "missing") && progressNumber state.repairs == (if ok then 1 else 0)) (fail "wrong commit or repair count")
        case (ok, answer, state.failure) of
          (True, Completed (Right _), Nothing) -> pure ()
          (False, Completed (Left _), Just ExecutionTaskFailed {}) -> pure ()
          _ -> fail ("wrong terminal result for " <> stage <> " " <> show answer)
        journal <- run env (loadStepIndex Agent.agentRunWorkflowName (runJobWorkflowId job) 0)
        unless (Map.member "run-outcome" journal && Map.member "complete" journal == ok) (fail "missing or contradictory parent outcome")
      _ -> fail "unsupported workflow stage"

resultJson :: Text.Text -> [Message.ToolResultPayload] -> IO Aeson.Value
resultJson name results = case filter ((== name) . (.toolName)) results of
  [result] -> case [value.text | Content.ToolResultText value <- Vector.toList result.content] of
    [body] -> right (Aeson.eitherDecodeStrict (Encoding.encodeUtf8 body))
    _ -> fail "bounded tool JSON missing"
  _ -> fail "exact tool result missing"

field :: Aeson.Key -> Aeson.Value -> IO Aeson.Value
field name (Aeson.Object fields) = maybe (fail "evidence field missing") pure (KeyMap.lookup name fields)
field _ _ = fail "evidence is not an object"

suspended :: (Show e, Show a) => WorkflowOutcome (Either e a) -> IO ()
suspended Suspended = pure ()
suspended other = fail ("parent did not await its child: " <> show other)

completed :: (Show e, Show a) => WorkflowOutcome (Either e a) -> IO ()
completed (Completed (Right _)) = pure ()
completed other = fail ("parent did not complete: " <> show other)

run :: AppEnv -> Eff AppEffects a -> IO a
run env action = right =<< runAppIO env action

right :: (Show e) => Either e a -> IO a
right = either (fail . show) pure

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

fixtureRunKey :: Text -> RunKey
fixtureRunKey = either (error . show) id . parseRunKey
