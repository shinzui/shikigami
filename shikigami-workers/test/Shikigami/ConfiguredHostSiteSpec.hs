-- | The worker at a pack site (plan 122). Repository evidence is read from
-- central Git objects, so a worker refuses at startup to read evidence for
-- a repository whose workspaces a grant places elsewhere (Milestone 1). The
-- worker composes each grant's site once, at start (Milestone 4).
module Shikigami.ConfiguredHostSiteSpec (tests) where

import Baikai.Options (emptyOptions)
import Control.Exception (bracket)
import Control.Lens ((&), (.~))
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Generics.Labels ()
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (getCurrentTime)
import Hasql.Pool qualified as Pool
import Hasql.Pool.Config qualified as Pool.Config
import Kioku.Id (genSessionId)
import Kiroku.Store.Connection (defaultConnectionSettings)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity)
import Shikigami.App (AppEnv (..), noopTracer)
import Shikigami.App.Config (AppConfig, defaultAppConfig)
import Shikigami.Authority (allowAllForTests)
import Shikigami.Behavior.Skill (SkillDir (..))
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Capability.Catalog (capabilitiesForAgent, listCapabilities, lookupCapability)
import Shikigami.Capability.Overlay
import Shikigami.Capability.Provider
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Directory (disabledDirectoryHandle)
import Shikigami.Execution.Coordinate (executionCoordinate)
import Shikigami.Execution.Identity (newExecutionRootId)
import Shikigami.Execution.Policy.Types (RecoveryClass (..), ToolInvoiceCost (..), defaultHarnessPolicy)
import Shikigami.Execution.Selection (defaultBinding, resolveExecutionSelection)
import Shikigami.Execution.SelectionRuntime qualified as Selection
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Transcript (ExecutionError (..))
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Record (ActionRecord (..))
import Shikigami.Repository (repositoryId)
import Shikigami.Repository.Evidence.Settings (EvidenceSettings)
import Shikigami.Workers.Config (configuredEvidenceHost)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.ConfiguredHost (WorkerSites (..), configuredWorkerWorkspaceHost, configuredWorkspaceHostWithTransfers, noWorkerSites)
import Shikigami.Workspace.Settings
import Shikigami.Workspace.Site
import Shikigami.Workspace.Value (workspaceCoordinate, workspaceLocator)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "worker workspace sites"
    [ testCase "evidence for a repository granted at a pack site refuses at startup" do
        result <- configuredEvidenceHost =<< configWith machine
        either id (const "started") result @?= "shikigami-worker: " <> renderSiteRefusal (RepositoryEvidenceOffCentralSite (repositoryId reviewed)),
      testCase "evidence for a central repository still starts" do
        result <- configuredEvidenceHost =<< configWith CentralSite
        case result of
          Right (Just _) -> pure ()
          Right Nothing -> assertFailure "no evidence host"
          Left detail -> assertFailure (Text.unpack detail),
      testCase "an agent granted at a site resolves the site's descriptors and loads there; another keeps the central catalog" $ withOffline \env pool -> do
        let sites = WorkerSites {registrations = [registration (\_ _ -> pure (Right siteHost))], settings = noPackSettings, record = noRecord}
        (host, refusals, _) <- either (assertFailure . Text.unpack) pure =<< configuredWorkerWorkspaceHost sites env pool disabledDirectoryHandle allowAllForTests twoGrants
        map (Text.unpack . fst) [(agentNameText agent, reason) | (agent, reason) <- refusals] @?= []
        central <- either (assertFailure . Text.unpack) pure (configuredWorkspaceHostWithTransfers noWorkerSites env pool disabledDirectoryHandle allowAllForTests twoGrants)
        listCapabilities (capabilitiesForAgent reviewer host.capabilities.catalog) @?= listCapabilities central.capabilities.catalog
        lookupCapability (capabilitiesForAgent heartbeat host.capabilities.catalog) siteDescriptor.capability @?= Just siteDescriptor
        fmap (.descriptor) (resolveDurableAdapter host.capabilities.providers siteDescriptor) @?= Just siteDescriptor
        assignment <- assignmentOf heartbeat
        host.load assignment >>= \result -> either show (const "admitted") result @?= show (ExecutionPolicyRefused "loaded at the site"),
      testCase "a site that refuses at start is returned with its agent, which keeps the central catalog" $ withOffline \env pool -> do
        let sites = WorkerSites {registrations = [registration (\_ _ -> pure (Left "machine mac-b is not enrolled"))], settings = noPackSettings, record = noRecord}
        (host, refusals, _) <- either (assertFailure . Text.unpack) pure =<< configuredWorkerWorkspaceHost sites env pool disabledDirectoryHandle allowAllForTests twoGrants
        refusals @?= [(heartbeat, "the site provider \"machines\" refused: machine mac-b is not enrolled")]
        listCapabilities (capabilitiesForAgent heartbeat host.capabilities.catalog) @?= listCapabilities host.capabilities.catalog
        durableAdapterInstalled host.capabilities.providers siteDescriptor @?= False
    ]

heartbeat :: AgentName
heartbeat = either (error . show) id (mkAgentName "heartbeat")

reviewer :: AgentName
reviewer = either (error . show) id (mkAgentName "reviewer")

-- | Heartbeat's grant is at @machines:mac-b@, the reviewer's is central.
twoGrants :: WorkspaceSettings
twoGrants =
  WorkspaceSettings
    (workspaceLocator "/private/workspaces")
    [WorkspaceRepository (repositoryId reviewed) (workspaceLocator "/operator/review") [WorkspaceRevision base (workspaceCoordinate ("sha256:" <> Text.replicate 64 "b"))] base (workspaceCoordinate "policy-1") [workspaceCoordinate ""] []]
    [ WorkspaceGrant heartbeat (declarationCoordinate "agent_heartbeat") (repositoryId reviewed) Nothing machine,
      WorkspaceGrant reviewer (declarationCoordinate "agent_reviewer") (repositoryId reviewed) Nothing CentralSite
    ]
    Nothing
  where
    base = workspaceCoordinate (Text.replicate 40 "a")

registration :: (SiteContext -> SiteTarget -> IO (Either Text SiteHost)) -> WorkspaceSiteRegistration
registration hostFor = WorkspaceSiteRegistration {provider = either (error . show) id (parseSiteProvider "machines"), hostFor}

-- | The site's own revision of workspace.edit.
siteDescriptor :: CapabilityDescriptor
siteDescriptor =
  CapabilityDescriptor
    { capability = either (error . show) id (mkCapabilityId "workspace.edit"),
      revision = either (error . show) id (mkCapabilityRevision "site-1"),
      tools = [CapabilityToolDescriptor (executionCoordinate "replace") IdempotentMutation]
    }

siteHost :: SiteHost
siteHost =
  SiteHost
    { host = WorkspaceHost {capabilities = either (error . Text.unpack) id (durableCapabilityRuntime [adapter]), load = \_ -> pure (Left (ExecutionPolicyRefused "loaded at the site"))},
      adapters = [adapter],
      transfers = Nothing
    }
  where
    adapter = DurableAdapter siteDescriptor [DurableToolContract (executionCoordinate "replace") "Replace a file at the site." (Aeson.object ["type" .= ("object" :: Text)]) IdempotentEffect NoInvoiceCost] (\_ _ _ -> pure (Left (ExecutionPolicyRefused "no dispatch in this test")))

noRecord :: ActionRecord
noRecord = ActionRecord {append = \_ -> pure (Right ())}

-- | Composition reads nothing from PostgreSQL, so its environment and pool
-- point at a database that does not exist.
withOffline :: (AppEnv -> Pool.Pool -> IO a) -> IO a
withOffline use = do
  tracer <- noopTracer
  let connection = "host=/nonexistent dbname=shikigami_no_such_database"
  bracket
    (Pool.acquire (Pool.Config.settings [Pool.Config.staticConnectionSettings (fromString (Text.unpack connection)), Pool.Config.size 1, Pool.Config.acquisitionTimeout 1]))
    Pool.release
    (use (AppEnv (defaultConnectionSettings connection) tracer Nothing Nothing))

assignmentOf :: AgentName -> IO SkillAssignment
assignmentOf agent = do
  now <- getCurrentTime
  root <- newExecutionRootId
  session <- genSessionId
  selection <- either (assertFailure . show) pure (resolveExecutionSelection (Selection.assignmentIdFor "worker-run") (either (error . show) id (modelCatalog [])) (defaultBinding stubModel emptyOptions) Nothing Nothing Nothing Nothing (Just root) now)
  pure (SkillAssignment Nothing (knownWorkflowId "worker-run") agent (compatibilityIdentity agent) session selection Nothing emptyResolvedCapabilitySet (Right defaultHarnessPolicy) (SkillDir "fixture") (fail "composition cannot call a model"))

reviewed :: Text
reviewed = "mori://fixture/review"

machine :: WorkspaceSite
machine = either (error . show) id (parseWorkspaceSite "machines:mac-b")

configWith :: WorkspaceSite -> IO AppConfig
configWith site = do
  evidence <- either fail pure (Aeson.eitherDecode @EvidenceSettings (Aeson.encode evidenceJson))
  let base = workspaceCoordinate (Text.replicate 40 "a")
      agent = either (error . show) id (mkAgentName "heartbeat")
      workspace =
        WorkspaceSettings
          (workspaceLocator "/private/workspaces")
          [WorkspaceRepository (repositoryId reviewed) (workspaceLocator "/operator/review") [WorkspaceRevision base (workspaceCoordinate ("sha256:" <> Text.replicate 64 "b"))] base (workspaceCoordinate "policy-1") [workspaceCoordinate ""] []]
          [WorkspaceGrant agent (declarationCoordinate "agent_heartbeat") (repositoryId reviewed) Nothing site]
          Nothing
  pure (defaultAppConfig & #workspaceSettings .~ Just workspace & #repositoryEvidenceSettings .~ Just evidence)
  where
    evidenceJson =
      Aeson.object
        [ "grants" .= [Aeson.object ["agent" .= ("heartbeat" :: Text), "principal" .= ("agent_heartbeat" :: Text), "policy" .= ("review" :: Text)]],
          "policies"
            .= Aeson.object
              [ "review"
                  .= Aeson.object
                    [ "repository" .= reviewed,
                      "ref" .= ("refs/heads/main" :: Text),
                      "allow" .= (["reviews/"] :: [Text]),
                      "limits" .= Aeson.object ["files" .= (3 :: Int), "fileBytes" .= (6 :: Int), "totalBytes" .= (12 :: Int)]
                    ]
              ]
        ]
