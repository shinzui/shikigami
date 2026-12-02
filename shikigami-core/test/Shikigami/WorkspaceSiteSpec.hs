-- | The workspace-site port (plan 122, Milestone 1). A central binding and
-- admission must encode to exactly the bytes they had before bindings
-- carried a site, and keep their digest ([ADR 0011]).
--
-- The fixtures under @test/fixtures/workspace-site/@ were captured from the
-- code before the change, by running this suite with
-- @SHIKIGAMI_CAPTURE_SITE_GOLDEN=1@. Never recapture them after the change:
-- that would make the test prove nothing.
module Shikigami.WorkspaceSiteSpec (tests) where

import Control.Monad (when)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Keiro.Workflow.Types (WorkflowId (..))
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..))
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Identity (executionRootIdText)
import Shikigami.Fixture.ExecutionIdentity (fixtureRootId)
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (parseRevision)
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Reference (WorkspaceRef (..))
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
        Aeson.eitherDecode admissionBytes @?= Right admission
    ]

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
      request = WorkspaceRequest (WorkflowId "run") Nothing (fixtureRootId "root") owner owner epoch
      binding = WorkspaceBinding identifier request (WorkspaceRef (workspaceCoordinate "shikigami.workspace/1") (workspaceCoordinate "resource")) (repositoryId "mori://fixture/repo") (workspaceCoordinate (Text.replicate 40 "a")) (workspaceCoordinate "policy-1") (workspaceLocator "/private/workspaces") (workspaceLocator "/operator/source")
  bundle <- right (mkInstructionBundle 65536 binding.repository binding.base [(workspaceCoordinate "AGENTS.md", "fixture policy")])
  let admission = WorkspaceAdmission binding.workspace (workspaceBindingDigest binding) request.runId assignment request.rootId owner epoch bundle (Just nativeFilePolicy)
  pure (binding, admission)

right :: (Show e) => Either e a -> IO a
right = either (\err -> assertFailure (show err) >> fail "unreachable") pure
