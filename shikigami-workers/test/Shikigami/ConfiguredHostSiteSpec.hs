-- | The worker at a pack site (plan 122, Milestone 1): repository evidence is
-- read from central Git objects, so a worker refuses at startup to read
-- evidence for a repository whose workspaces a grant places elsewhere.
module Shikigami.ConfiguredHostSiteSpec (tests) where

import Control.Lens ((&), (.~))
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Generics.Labels ()
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.App.Config (AppConfig, defaultAppConfig)
import Shikigami.Repository (repositoryId)
import Shikigami.Repository.Evidence.Settings (EvidenceSettings)
import Shikigami.Workers.Config (configuredEvidenceHost)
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
          Left detail -> assertFailure (Text.unpack detail)
    ]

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
