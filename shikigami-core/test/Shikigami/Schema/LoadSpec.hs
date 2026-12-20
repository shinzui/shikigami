-- | Plan 147, Milestone 2: a declaration that imports shikigami-schema by its
-- published URL loads from the embedded schema, offline, whatever commit it
-- names. Every case loads with 'refuseNetwork', so a pass cannot come from
-- the network.
module Shikigami.Schema.LoadSpec (tests) where

import Data.List (isInfixOf)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Dhall.Core (Expr (..), Import (..), ImportHashed (..), ImportType (..), URL)
import Dhall.Parser qualified as Parser
import Shikigami.Agent.Decl (AgentDecl)
import Shikigami.Agent.Loader (LoadError (..), loadAgentPinned)
import Shikigami.Schema.Embedded (embeddedCommit, embeddedFiles)
import Shikigami.Schema.Load
import Shikigami.Schema.TrustRoot
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase)

fixture :: FilePath -> FilePath
fixture name = "test/fixtures/schema-pins/" <> name

olderCommit :: SchemaCommit
olderCommit = commitOf "c3863fe869eb4dc27d20fe949b6d2cad6d08f081"

commitOf :: Text -> SchemaCommit
commitOf = either (error . Text.unpack) id . mkSchemaCommit

pathOf :: FilePath -> SchemaPath
pathOf = either (error . Text.unpack) id . mkSchemaPath

load :: FilePath -> IO (Either LoadError (Loaded AgentDecl))
load = loadAgentPinned refuseNetwork . fixture

loaded :: FilePath -> IO (Loaded AgentDecl)
loaded name =
  load name >>= \case
    Right result -> pure result
    Left (LoadError message) -> assertFailure (name <> " did not load: " <> Text.unpack message)

failure :: FilePath -> IO Text
failure name =
  load name >>= \case
    Left (LoadError message) -> pure message
    Right _ -> assertFailure (name <> " loaded, but it should not")

tests :: TestTree
tests =
  testGroup
    "Shikigami.Schema"
    [ trustRootTests,
      embeddedTests,
      testGroup
        "Load"
        [ testCase "an import at the embedded commit loads to the relative-import value, with no notice" do
            relative <- loaded "relative.dhall"
            embedded <- loaded "embedded.dhall"
            assertEqual "value" relative.value embedded.value
            assertEqual "pins" [embeddedCommit] ((.url.commit) <$> embedded.pins)
            assertEqual "warnings" [] (schemaPinWarnings embedded.pins),
          testCase "an older commit loads to the same value, with one notice naming both commits" do
            relative <- loaded "relative.dhall"
            older <- loaded "older.dhall"
            assertEqual "value" relative.value older.value
            assertEqual
              "warnings"
              [SchemaPinWarning {file = fixture "older.dhall", pinned = olderCommit, embedded = embeddedCommit}]
              (schemaPinWarnings older.pins)
            let rendered = Text.unlines (renderSchemaPinWarning <$> schemaPinWarnings older.pins)
            assertBool "names the pinned commit" (schemaCommitText olderCommit `Text.isInfixOf` rendered)
            assertBool "names the embedded commit" (schemaCommitText embeddedCommit `Text.isInfixOf` rendered)
            assertBool "says how to repin" ("shikigami-local schema upgrade" `Text.isInfixOf` rendered),
          testCase "a local fragment pinned to an older commit, with that commit's hash, loads" do
            relative <- loaded "relative.dhall"
            nested <- loaded "nested.dhall"
            assertEqual "value" relative.value nested.value
            assertEqual
              "the fragment's pin is reported against the fragment"
              [olderCommit]
              ((.pinned) <$> schemaPinWarnings nested.pins)
            assertBool
              "the notice names the fragment"
              (all (("fragments/behavior.dhall" `isInfixOf`) . (.file)) (schemaPinWarnings nested.pins)),
          testCase "a declaration for a newer schema fails with Dhall's error, both commits and upgrade shikigami" do
            message <- failure "newer-field.dhall"
            assertBool "keeps Dhall's type error" ("fieldFromTheFuture" `Text.isInfixOf` message)
            assertBool "names the pinned commit" (schemaCommitText olderCommit `Text.isInfixOf` message)
            assertBool "names the embedded commit" (schemaCommitText embeddedCommit `Text.isInfixOf` message)
            assertBool "says upgrade shikigami" ("upgrade shikigami" `Text.isInfixOf` message),
          testCase "a schema file the binary does not embed fails naming both commits" do
            resolved <- resolveDeclaration refuseNetwork (fixture "not-embedded.dhall")
            case resolved of
              Left err@NotEmbedded {url} -> do
                assertEqual "path" (pathOf "Future.dhall") url.path
                let message = renderSchemaLoadError err
                assertBool "names the pinned commit" (schemaCommitText olderCommit `Text.isInfixOf` message)
                assertBool "names the embedded commit" (schemaCommitText embeddedCommit `Text.isInfixOf` message)
                assertBool "says upgrade shikigami" ("upgrade shikigami" `Text.isInfixOf` message)
              Left other -> assertFailure ("expected NotEmbedded, got " <> show other)
              Right _ -> assertFailure "not-embedded.dhall resolved",
          testCase "any other remote import still goes to the fetch, which refuses it offline" do
            message <- failure "other-remote.dhall"
            assertBool
              ("names the refused URL: " <> Text.unpack message)
              ("network refused: https://example.invalid/description.dhall" `Text.isInfixOf` message),
          testCase "a schema file's own relative import chains to the embedded copy" do
            routine <- loaded "routine.dhall"
            assertEqual "warnings" [] (schemaPinWarnings routine.pins),
          testCase "embeddedHash is the hash dhall prints for the published file" do
            -- `dhall hash` of Agent.dhall at the embedded commit.
            hash <- embeddedHash (pathOf "Agent.dhall")
            assertEqual
              "Agent.dhall"
              (Right "sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce")
              (either (Left . renderSchemaLoadError) Right hash)
        ]
    ]

embeddedTests :: TestTree
embeddedTests =
  testGroup
    "Embedded"
    [ testCase "embeds exactly the schema files, without the Mori registration" do
        assertEqual
          "paths"
          (pathOf <$> ["Agent.dhall", "LocalOperator.dhall", "Playbook.dhall", "Routine.dhall", "Tools.dhall", "outputs/Local.dhall"])
          (Map.keys embeddedFiles),
      testCase "every embedded file resolves offline from its canonical URL" do
        hashes <- traverse embeddedHash (Map.keys embeddedFiles)
        case [renderSchemaLoadError problem | Left problem <- hashes] of
          [] -> pure ()
          problems -> assertFailure (Text.unpack (Text.unlines problems))
    ]

trustRootTests :: TestTree
trustRootTests =
  testGroup
    "TrustRoot"
    [ testCase "parses and renders the canonical URL" do
        let text = renderSchemaUrl olderCommit (pathOf "outputs/Local.dhall")
        assertEqual "round trip" (Just SchemaUrl {commit = olderCommit, path = pathOf "outputs/Local.dhall"}) (parseSchemaUrl =<< urlOf text),
      testCase "recognizes nothing but the published repository over HTTPS" do
        let commit = schemaCommitText olderCommit
            rejected =
              [ "http://raw.githubusercontent.com/shinzui/shikigami-schema/" <> commit <> "/Agent.dhall",
                "https://raw.githubusercontent.com/shinzui/shikigami-schema-x/" <> commit <> "/Agent.dhall",
                "https://raw.githubusercontent.com/shinzui/shikigami/" <> commit <> "/schema/Agent.dhall",
                "https://raw.githubusercontent.com/other/shikigami-schema/" <> commit <> "/Agent.dhall",
                "https://example.com/shinzui/shikigami-schema/" <> commit <> "/Agent.dhall",
                "https://raw.githubusercontent.com/shinzui/shikigami-schema/main/Agent.dhall",
                "https://raw.githubusercontent.com/shinzui/shikigami-schema/" <> Text.toUpper commit <> "/Agent.dhall",
                "https://raw.githubusercontent.com/shinzui/shikigami-schema/" <> commit <> "/README.md",
                "https://raw.githubusercontent.com/shinzui/shikigami-schema/" <> commit <> "/Agent.dhall?x=1"
              ]
        assertEqual "rejected" [] [url | url <- rejected, Just _ <- [parseSchemaUrl =<< urlOf url]],
      testCase "a commit is 40 lowercase hexadecimal characters" do
        assertBool "valid" (either (const False) (const True) (mkSchemaCommit (schemaCommitText olderCommit)))
        assertBool "short" (either (const True) (const False) (mkSchemaCommit "c3863fe"))
    ]

urlOf :: Text -> Maybe URL
urlOf text = case Parser.exprFromText "url" text of
  Right (Embed Import {importHashed = ImportHashed {importType = Remote url}}) -> Just url
  Right (Note _ (Embed Import {importHashed = ImportHashed {importType = Remote url}})) -> Just url
  _ -> Nothing
