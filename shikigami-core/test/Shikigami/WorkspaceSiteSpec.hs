-- | The workspace-site port (plan 122, Milestone 1). A central binding and
-- admission must encode to exactly the bytes they had before bindings
-- carried a site, and keep their digest ([ADR 0011]).
--
-- The fixtures under @test/fixtures/workspace-site/@ were captured from the
-- code before the change, by running this suite with
-- @SHIKIGAMI_CAPTURE_SITE_GOLDEN=1@. Never recapture them after the change:
-- that would make the test prove nothing.
module Shikigami.WorkspaceSiteSpec (tests) where

import Control.Lens ((&), (.~))
import Control.Monad (when)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.Either (isLeft)
import Data.Generics.Labels ()
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..))
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Identity (executionRootIdText)
import Shikigami.Fixture.ExecutionIdentity (fixtureOperationId, fixtureRootId)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (parseRevision)
import Shikigami.WorkerSession.Input (parseProviderReceipt, workerCommitmentFor)
import Shikigami.WorkerSession.Transfer (FenceOutcome (..), FenceProof (..), HandoffProof (..), PartitionProof (..))
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.SiteValue
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

tests :: TestTree
tests =
  testGroup
    "workspace site"
    [ testCase "a central binding and admission keep their bytes and digest" do
        (binding, admission) <- centralFixtures
        capture <- (== Just "1") <$> lookupEnv "SHIKIGAMI_CAPTURE_SITE_GOLDEN"
        when capture do
          Lazy.writeFile (fixtures </> "central-binding.json") (Aeson.encode binding)
          ByteString.writeFile (fixtures </> "central-binding.digest") (Text.Encoding.encodeUtf8 (workspaceCoordinateText (workspaceBindingDigest binding)))
          Lazy.writeFile (fixtures </> "central-admission.json") (Aeson.encode admission)
        bindingBytes <- Lazy.readFile (fixtures </> "central-binding.json")
        digest <- ByteString.readFile (fixtures </> "central-binding.digest")
        admissionBytes <- Lazy.readFile (fixtures </> "central-admission.json")
        Aeson.encode binding @?= bindingBytes
        Text.Encoding.encodeUtf8 (workspaceCoordinateText (workspaceBindingDigest binding)) @?= digest
        Aeson.encode admission @?= admissionBytes
        Aeson.eitherDecode bindingBytes @?= Right binding
        Aeson.eitherDecode admissionBytes @?= Right admission,
      testCase "a pack site is written and restored, and a central one is omitted" do
        (binding, admission) <- centralFixtures
        site <- right (parseWorkspaceSite "machines:mac-b")
        let remote = binding & #site .~ site
            remoteAdmission = admission & #site .~ site & #bindingDigest .~ workspaceBindingDigest remote
        Aeson.toJSON site @?= Aeson.object ["provider" .= ("machines" :: Text.Text), "target" .= ("mac-b" :: Text.Text)]
        Aeson.eitherDecode (Aeson.encode remote) @?= Right remote
        Aeson.eitherDecode (Aeson.encode remoteAdmission) @?= Right remoteAdmission
        assertBool "a pack site changes the binding digest" (workspaceBindingDigest remote /= workspaceBindingDigest binding)
        assertBool "the central binding carries no site key" (not ("\"site\"" `ByteString.isInfixOf` Lazy.toStrict (Aeson.encode binding)))
        assertBool "an admission names the binding's site" (matchesWorkspaceAdmission remote remoteAdmission && not (matchesWorkspaceAdmission binding remoteAdmission)),
      testCase "sites parse within their bounds" do
        parseWorkspaceSite "central" @?= Right CentralSite
        workspaceSiteText <$> parseWorkspaceSite "machines:mac-b" @?= Right "machines:mac-b"
        let provider32 = Text.replicate 32 "a"
            target64 = Text.replicate 64 "b"
        workspaceSiteText <$> parseWorkspaceSite (provider32 <> ":" <> target64) @?= Right (provider32 <> ":" <> target64)
        parseSiteProvider (Text.replicate 33 "a") @?= Left InvalidSiteProvider
        parseSiteTarget (Text.replicate 65 "b") @?= Left InvalidSiteTarget
        mapM_ (\bad -> parseSiteProvider bad @?= Left InvalidSiteProvider) ["", "-machines", "machines-", "Machines", "mach_ines", "mächines"]
        mapM_ (\bad -> parseSiteTarget bad @?= Left InvalidSiteTarget) ["", "Mac", "mac b", "mac/b"]
        mapM_ (\bad -> parseWorkspaceSite bad @?= Left InvalidSiteSyntax) ["", "machines", "a:b:c"]
        Aeson.eitherDecode "\"machines:mac-b\"" @?= parseWorkspaceSiteEither "machines:mac-b"
        assertBool "an object with an extra key is refused" (isLeft (Aeson.eitherDecode @WorkspaceSite "{\"provider\":\"machines\",\"target\":\"mac-b\",\"x\":1}")),
      testCase "fence outcomes keep their encodings and a partition proof round-trips" do
        Aeson.encode FenceUnresolved @?= "{\"tag\":\"FenceUnresolved\"}"
        Aeson.encode FenceConflict @?= "{\"tag\":\"FenceConflict\"}"
        Aeson.encode FenceUnavailable @?= "{\"tag\":\"FenceUnavailable\"}"
        mapM_ (\outcome -> Aeson.eitherDecode (Aeson.encode outcome) @?= Right outcome) [FenceUnresolved, FenceConflict, FenceUnavailable]
        pending <- right (parseProviderReceipt "machine-fence:1")
        epoch <- right (parseRevision 3)
        successorEpoch <- right (parseRevision 4)
        let proof =
              PartitionProof
                { format = V1,
                  workspace = WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "old"),
                  operationId = fixtureOperationId "transfer",
                  fingerprint = workerCommitmentFor "test" (Aeson.String "transfer"),
                  oldEpoch = epoch,
                  newEpoch = successorEpoch,
                  pendingFence = pending,
                  explicitBase = workspaceCoordinate (Text.replicate 40 "c"),
                  successor = WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "new")
                }
        Aeson.eitherDecode (Aeson.encode (SupersededAcrossPartition proof)) @?= Right (SupersededAcrossPartition proof)
        -- A settled handoff keeps its fence proof's bytes, so objective
        -- commands recorded before relocation existed still decode; a
        -- relocated one is tagged.
        let fence =
              FenceProof
                { format = V1,
                  workspace = proof.workspace,
                  operationId = proof.operationId,
                  fingerprint = proof.fingerprint,
                  oldEpoch = epoch,
                  newEpoch = successorEpoch,
                  receipt = pending
                }
        Aeson.encode (SettledHandoff fence) @?= Aeson.encode fence
        Aeson.eitherDecode (Aeson.encode fence) @?= Right (SettledHandoff fence)
        Aeson.eitherDecode (Aeson.encode (RelocatedHandoff proof)) @?= Right (RelocatedHandoff proof)
    ]

parseWorkspaceSiteEither :: Text.Text -> Either String WorkspaceSite
parseWorkspaceSiteEither = either (Left . show) Right . parseWorkspaceSite

fixtures :: FilePath
fixtures = "test" </> "fixtures" </> "workspace-site"

centralFixtures :: IO (WorkspaceBinding, WorkspaceAdmission)
centralFixtures = do
  let suffix = Text.drop (Text.length "shikigami_execution_root_") (executionRootIdText (fixtureRootId "workspace-site"))
  identifier <- right (parseWorkspaceId ("shikigami_workspace_" <> suffix))
  agent <- right (mkAgentName "worker")
  epoch <- right (parseRevision 3)
  assignment <- right (parseAssignmentKey "assignment")
  let owner = CompatibilityIdentity agent
      request = WorkspaceRequest (knownWorkflowId "run") Nothing (fixtureRootId "root") owner owner epoch
      binding = WorkspaceBinding identifier request (WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "resource")) (repositoryId "mori://fixture/repo") (workspaceCoordinate (Text.replicate 40 "a")) (workspaceCoordinate "policy-1") (workspaceLocator "/private/workspaces") (workspaceLocator "/operator/source") CentralSite
  bundle <- right (mkInstructionBundle 65536 binding.repository binding.base [(workspaceCoordinate "AGENTS.md", "fixture policy")])
  let admission = WorkspaceAdmission binding.workspace (workspaceBindingDigest binding) request.runId assignment request.rootId owner epoch bundle (Just nativeFilePolicy) CentralSite
  pure (binding, admission)

right :: (Show e) => Either e a -> IO a
right = either (\err -> assertFailure (show err) >> fail "unreachable") pure
