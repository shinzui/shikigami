-- | The local-operator root at a pack site (plan 122, Milestone 1): a run
-- whose workspace lives on another site resolves its grant at that site and
-- installs the site's host instead of opening a worktree here.
module Shikigami.Agent.LocalSiteSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value (Null))
import Data.IORef (IORef, modifyIORef', newIORef, readIORef, writeIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set (Set)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Unique (hashUnique, newUnique)
import Keiro.Workflow (WorkflowId)
import Kiroku.Store.Connection (defaultConnectionSettings)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), IdentityDecl (..), Trigger (..), agentEnablement, codingAgentStepOf, defaultMemoryPolicy)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity)
import Shikigami.Agent.Trust (LightSites (..), lightComposition)
import Shikigami.App (AppEnv (..), noopTracer)
import Shikigami.App.Config (AppConfig (..), defaultAppConfig)
import Shikigami.Authority (denyAll)
import Shikigami.Capability.Declared (ArgumentPattern (..), CliToolDecl (..), ExecutableRef (..), ToolDecl (..), Trailing (..), WorkingDirectoryPolicy (..), mkArgumentWord, mkExecutableName, mkToolName)
import Shikigami.Capability.Overlay (CapabilityId, CapabilityOperationClass (..), mkCapabilityId)
import Shikigami.Capability.Provider (emptyCapabilityRuntime)
import Shikigami.CodingAgent.Types (FailureReason (..))
import Shikigami.CodingAgent.Workflow (CodingAgentStepInput (..))
import Shikigami.Execution.Transcript (ExecutionError (..))
import Shikigami.Output (emptyOutputRegistry)
import Shikigami.Record (memoryRecord)
import Shikigami.Trust.LocalOperator.Approvals (RepositorySelector (..), loadLocalApprovals, selectRepository)
import Shikigami.Trust.LocalOperator.Grant (Interaction (..), LocalGrant, confirmGrant, openGrantStore)
import Shikigami.Trust.Runtime (RunSubject (..), TierComposition (..), TierRefusal, TierRuntime (..), renderTierRefusal)
import Shikigami.Trust.Tier (TrustTier (..))
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Site
import System.Directory (canonicalizePath, createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "local operator at a pack site"
    [ testCase "a run at a pack site installs the site's host and opens nothing here" $ withSite \fixture -> do
        grant <- confirmAtSite fixture (decl ["workspace.read", "workspace.edit"])
        seen <- newIORef Nothing
        resolved <- resolveAt fixture (registration seen) (decl ["workspace.read", "workspace.edit"]) Unattended
        runtime <- either (assertFailure . Text.unpack . renderTierRefusal) pure resolved
        (.site) <$> runtime.grant @?= Just machine
        case runtime.workspace of
          Nothing -> assertFailure "no site host was installed"
          Just host -> host.load undefined >>= \loaded -> either renderLoad (const "loaded") loaded @?= "site sentinel"
        readIORef seen >>= \case
          Just (runId, requested) -> do
            runId @?= knownWorkflowId "run-at-site"
            requested @?= grant.capabilities
          Nothing -> assertFailure "the provider was not asked",
      testCase "an unregistered provider is refused" $ withSite \fixture -> do
        _ <- confirmAtSite fixture (decl ["workspace.read"])
        resolved <- resolveAtWith fixture [] (decl ["workspace.read"]) Unattended
        either renderTierRefusal (const "resolved") resolved @?= renderSiteRefusal (UnregisteredSiteProvider machineProvider),
      testCase "declared tools are refused before anything is asked" $ withSite \fixture -> do
        asked <- newIORef (0 :: Int)
        seen <- newIORef Nothing
        resolved <- resolveAt fixture (registration seen) (decl ["workspace.read"]) {tools = [CliTool cliTool]} (Interactive \_ -> modifyIORef' asked (+ 1) >> pure True)
        either renderTierRefusal (const "resolved") resolved @?= renderSiteRefusal DeclaredToolsOffCentralSite
        readIORef asked >>= (@?= 0),
      testCase "the pack's refusal is named and nothing is installed" $ withSite \fixture -> do
        _ <- confirmAtSite fixture (decl ["workspace.read"])
        let refusing = WorkspaceSiteRegistration {provider = machineProvider, hostFor = \_ _ -> pure (Left "machine mac-b is not enrolled")}
        resolved <- resolveAtWith fixture [refusing] (decl ["workspace.read"]) Unattended
        either renderTierRefusal (const "resolved") resolved @?= renderSiteRefusal (SiteHostRefused machineProvider "machine mac-b is not enrolled"),
      testCase "a step in a repository without a grant is a missing grant, and a declined one is refused" $ withSite \fixture -> do
        coder <- loadAgent "../agents/coding-agent-example.dhall" >>= either (assertFailure . show) pure
        step <- maybe (assertFailure "no coding-agent step") pure (codingAgentStepOf coder.behavior)
        _ <- confirmIn CentralSite fixture coder
        let elsewhere = CodingAgentStepInput {parent = "run-at-site", generation = 0, key = declarationCoordinate "elsewhere", agent = coder.name, identity = compatibilityIdentity coder.name, step, payload = Null, repository = Just "mori://test/other", tools = []}
            failureUnder interaction = do
              runtime <- resolveIn CentralSite fixture [] coder interaction >>= either (assertFailure . Text.unpack . renderTierRefusal) pure
              runner <- runtime.codingAgents elsewhere
              runtime.release
              either pure (const (assertFailure "resolved a runner without a grant")) runner
        failureUnder Unattended >>= \case
          MissingGrant _ -> pure ()
          other -> assertFailure ("expected MissingGrant, got " <> show other)
        failureUnder (Interactive \_ -> pure False) >>= \case
          TierRefused _ -> pure ()
          other -> assertFailure ("expected TierRefused, got " <> show other)
    ]
  where
    renderLoad = \case
      ExecutionPolicyRefused detail -> detail
      other -> Text.pack (show other)

data Fixture = Fixture {checkout :: !FilePath, state :: !FilePath, approvals :: !FilePath}

machineProvider :: SiteProvider
machineProvider = either (error . show) id (parseSiteProvider "machines")

machine :: WorkspaceSite
machine = either (error . show) id (parseWorkspaceSite "machines:mac-b")

-- | A provider that records what it was told and returns a host whose load
-- answers with a sentinel.
registration :: IORef (Maybe (WorkflowId, Set CapabilityId)) -> WorkspaceSiteRegistration
registration seen =
  WorkspaceSiteRegistration
    { provider = machineProvider,
      hostFor = \context target -> do
        case context.root of
          LocalOperatorRoot run -> writeIORef seen (Just (run.runId, context.requested))
          WorkerRoot _ -> pure ()
        pure
          if siteTargetText target == "mac-b"
            then Right SiteHost {host = WorkspaceHost {capabilities = emptyCapabilityRuntime, load = \_ -> pure (Left (ExecutionPolicyRefused "site sentinel"))}, adapters = [], transfers = Nothing}
            else Left "unknown target"
    }

resolveAt :: Fixture -> WorkspaceSiteRegistration -> AgentDecl -> Interaction -> IO (Either TierRefusal TierRuntime)
resolveAt fixture one = resolveAtWith fixture [one]

resolveAtWith :: Fixture -> [WorkspaceSiteRegistration] -> AgentDecl -> Interaction -> IO (Either TierRefusal TierRuntime)
resolveAtWith = resolveIn machine

resolveIn :: WorkspaceSite -> Fixture -> [WorkspaceSiteRegistration] -> AgentDecl -> Interaction -> IO (Either TierRefusal TierRuntime)
resolveIn site fixture registrations declaration interaction = do
  (record, _) <- memoryRecord
  tracer <- noopTracer
  let config = defaultAppConfig {trustTier = LocalOperator, localOperatorApprovalsFile = Just fixture.approvals, localOperatorStateDirectory = Just fixture.state}
      env = AppEnv {connectionSettings = defaultConnectionSettings "postgresql://unused", tracer, metrics = Nothing, store = Nothing}
      subject = RunSubject {agent = declaration, principal = declarationCoordinate "principal_local_maintainer", run = Just (knownWorkflowId "run-at-site"), repository = Just (SelectByPath fixture.checkout), site}
  (lightComposition config LightSites {registrations, appEnv = Just env} emptyOutputRegistry denyAll interaction record).resolve subject

confirmAtSite :: Fixture -> AgentDecl -> IO LocalGrant
confirmAtSite = confirmIn machine

confirmIn :: WorkspaceSite -> Fixture -> AgentDecl -> IO LocalGrant
confirmIn site fixture declaration = do
  approvals <- either (assertFailure . show) pure =<< loadLocalApprovals processCheckoutResolver fixture.approvals
  repository <- either (assertFailure . show) pure =<< selectRepository processCheckoutResolver approvals (SelectByPath fixture.checkout)
  store <- either (assertFailure . show) pure =<< openGrantStore fixture.state
  either (assertFailure . show) pure =<< confirmGrant (\_ -> pure True) store (\_ -> pure (Right ())) site declaration repository

withSite :: (Fixture -> IO a) -> IO a
withSite use = do
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let root = temporary </> ("shikigami-local-site-spec-" <> show unique)
      checkout = root </> "repo"
      state = root </> "state"
  removePathForcibly root
  createDirectoryIfMissing True checkout
  createDirectoryIfMissing True state
  let other = root </> "other"
      git arguments = do
        (code, _, err) <- readProcessWithExitCode "git" arguments ""
        case code of
          ExitSuccess -> pure ()
          ExitFailure _ -> assertFailure ("git failed: " <> err)
  forM_ [checkout, other] \repository -> do
    git ["init", "-q", repository]
    git ["-C", repository, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "--allow-empty", "-m", "initial"]
  schema <- canonicalizePath "../schema/LocalOperator.dhall"
  let approvals = state </> "approvals.dhall"
  -- The approvals file grants the agent here; the tests show that it never
  -- grants at a pack site.
  writeFile approvals $
    unlines
      [ "let L = " <> schema,
        "in  L.Approvals::{",
        "    , repositories = [ L.Repository::{ identity = \"mori://test/repo\", source = Some \"" <> checkout <> "\" }, L.Repository::{ identity = \"mori://test/other\", source = Some \"" <> other <> "\" } ]",
        "    , agents = [ L.AgentApproval::{ agent = \"local-maintainer\", repository = \"mori://test/repo\", capabilities = [ \"workspace.read\", \"workspace.edit\" ] } ]",
        "    }"
      ]
  result <- use Fixture {checkout, state, approvals}
  removePathForcibly root
  pure result

agentName :: AgentName
agentName = either (error . Text.unpack) id (mkAgentName "local-maintainer")

decl :: [Text] -> AgentDecl
decl capabilities =
  AgentDecl
    { name = agentName,
      description = "",
      trigger = Event {eventType = declarationCoordinate "local.maintenance.requested"},
      behavior = Skill {path = declarationCoordinate "agents/skills/local-maintainer"},
      delegates = [],
      execution = Nothing,
      repositoryEvidence = Nothing,
      validatedCommit = Nothing,
      harness = Nothing,
      decisionModels = [],
      delegationBudget = Nothing,
      sanctionedProfile = Nothing,
      capabilityOverlays = either (error . show) id . mkCapabilityId <$> capabilities,
      tools = [],
      outputs = [],
      identity = Just IdentityDecl {principal = declarationCoordinate "principal_local_maintainer"},
      memory = defaultMemoryPolicy,
      enabled = agentEnablement True,
      expertise = [],
      routing = Nothing
    }

cliTool :: CliToolDecl
cliTool =
  CliToolDecl
    { name = either (error . show) id (mkToolName "mori"),
      executable = OnPath (either (error . show) id (mkExecutableName "mori")),
      allow = ArgumentPattern {prefix = [either (error . show) id (mkArgumentWord "path")], trailing = AnyTrailing} :| [],
      workingDirectory = WorkspaceRoot,
      operationClass = Observation,
      limits = Nothing
    }
