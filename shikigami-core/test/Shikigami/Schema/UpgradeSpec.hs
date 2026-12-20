-- | Plan 147, Milestone 3: repinning a declaration's schema imports, and the
-- value check that says whether a stored grant still applies. Offline.
module Shikigami.Schema.UpgradeSpec (tests) where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as Text.IO
import Data.Time.Clock.POSIX (getPOSIXTime)
import Shikigami.Schema.Embedded (embeddedCommit)
import Shikigami.Schema.Load
import Shikigami.Schema.TrustRoot
import Shikigami.Schema.Upgrade
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, makeAbsolute, removePathForcibly)
import System.FilePath ((</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase)

fixture :: FilePath -> FilePath
fixture name = "test/fixtures/schema-pins/" <> name

plan :: FilePath -> IO UpgradePlan
plan path =
  planUpgrade path >>= \case
    Right result -> pure result
    Left problem -> assertFailure (path <> " did not plan: " <> Text.unpack problem)

comparison :: UpgradePlan -> IO ValueComparison
comparison upgrade = do
  before <- resolveDeclaration refuseNetwork upgrade.file
  after <- resolveUpgraded refuseNetwork upgrade >>= either (assertFailure . Text.unpack . renderSchemaLoadError) pure
  either (assertFailure . Text.unpack . renderSchemaLoadError) pure (compareValues before after)

canonicalUrl :: Text -> Text
canonicalUrl file = renderSchemaUrl embeddedCommit (either (error . Text.unpack) id (mkSchemaPath (Text.unpack file)))

tests :: TestTree
tests =
  testGroup
    "Shikigami.Schema.Upgrade"
    [ testCase "a relative import into schema/ is rewritten to the canonical import, value unchanged" do
        upgrade <- plan (fixture "relative.dhall")
        assertEqual "one import" [2] ((.line) <$> upgrade.imports)
        assertBool "the URL" (canonicalUrl "Agent.dhall" `Text.isInfixOf` upgrade.upgraded)
        assertBool "the hash" ("sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce" `Text.isInfixOf` upgrade.upgraded)
        assertBool "the comment survives" ("-- The baseline" `Text.isInfixOf` upgrade.upgraded)
        comparison upgrade >>= assertEqual "value" ValueUnchanged,
      testCase "an older pin is repinned with its hash kept on its own line" do
        upgrade <- plan (fixture "older.dhall")
        let expected = "let A =\n      " <> canonicalUrl "Agent.dhall" <> "\n        sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce\n"
        assertBool ("layout kept:\n" <> Text.unpack upgrade.upgraded) (expected `Text.isInfixOf` upgrade.upgraded)
        comparison upgrade >>= assertEqual "value" ValueUnchanged,
      testCase "the canonical import is already current" do
        upgrade <- plan (fixture "embedded.dhall")
        assertEqual "no import" [] upgrade.imports
        assertEqual "text" upgrade.original upgrade.upgraded,
      testCase "only the fragment's import is rewritten in a fragment" do
        upgrade <- plan (fixture "fragments/behavior.dhall")
        assertEqual "one import" 1 (length upgrade.imports),
      testCase "a non-schema import is left alone" do
        upgrade <- plan (fixture "other-remote.dhall")
        assertEqual "only the schema import" 1 (length upgrade.imports)
        assertBool "the other import survives" ("https://example.invalid/description.dhall" `Text.isInfixOf` upgrade.upgraded),
      testCase "a local schema that differs from the embedded one changes the value, with a diff" do
        temporary <- getTemporaryDirectory
        stamp <- getPOSIXTime
        let root = temporary </> ("shikigami-schema-upgrade-" <> show (round (stamp * 1000000) :: Integer))
        removePathForcibly root
        let schemaDirectory = root </> "checkout" </> "schema"
            declaration = root </> "agent.dhall"
        createDirectoryIfMissing True schemaDirectory
        embedded <- Text.IO.readFile "../schema/Agent.dhall"
        let drifted = Text.replace "{ description = \"\"" "{ description = \"drifted\"" embedded
        assertBool "the copy drifted" (drifted /= embedded)
        Text.IO.writeFile (schemaDirectory </> "Agent.dhall") drifted
        absolute <- makeAbsolute (schemaDirectory </> "Agent.dhall")
        Text.IO.writeFile declaration $
          Text.unlines
            [ "let A = " <> Text.pack absolute,
              "in  A.Agent::{ name = \"drift\", behavior = A.Behavior.Skill { path = \"skills/drift\" } }"
            ]
        upgrade <- plan declaration
        assertEqual "one import" 1 (length upgrade.imports)
        comparison upgrade >>= \case
          ValueChanged diff -> assertBool ("the diff names the field:\n" <> Text.unpack diff) ("drifted" `Text.isInfixOf` diff)
          other -> assertFailure ("expected a changed value, got " <> show other)
    ]
