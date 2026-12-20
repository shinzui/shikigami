-- | Routine agents (EP-9 of MasterPlan 22): what @shikigami-local new@
-- writes is a short, ordinary declaration with the routine defaults.
module Shikigami.Agent.RoutineSpec (tests) where

import Data.List (isInfixOf)
import Data.Text qualified as Text
import Data.Unique (hashUnique, newUnique)
import Shikigami.Agent.Command.Routine (NewRoutine (..), RoutineRefusal (..), renderRoutineRefusal, scaffoldRoutine)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), Trigger (..))
import Shikigami.Agent.Loader (loadAgentPinned)
import Shikigami.Schema.Embedded (embeddedCommit)
import Shikigami.Schema.Load (Loaded (..), refuseNetwork, schemaPinWarnings)
import Shikigami.Schema.TrustRoot (SchemaPath, mkSchemaPath, renderSchemaUrl)
import System.Directory (getTemporaryDirectory, removePathForcibly)
import System.FilePath ((</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "routine agents"
    [ testCase "new writes a short Skill declaration that loads with a manual trigger and no outputs" $ withDirectory \agents -> do
        Right [declaration, skill] <- scaffoldRoutine agents NewRoutine {name = "repo-digest", coder = False, every = Nothing}
        skill @?= agents </> "skills" </> "repo-digest" </> "SKILL.md"
        source <- readFile declaration
        assertBool "at most fifteen lines" (length (lines source) <= 15)
        -- The prelude is shikigami-schema at the embedded commit, with its
        -- hash, and loads with the network refused.
        assertBool
          ("imports the pinned prelude:\n" <> source)
          (Text.unpack (renderSchemaUrl embeddedCommit routine) `isInfixOf` source && "sha256:" `isInfixOf` source)
        loaded <- loadAgentPinned refuseNetwork declaration
        Loaded {value = decl, pins} <- either (assertFailure . show) pure loaded
        schemaPinWarnings pins @?= []
        decl.trigger @?= Manual
        decl.outputs @?= []
        case decl.behavior of
          Skill {} -> pure ()
          other -> assertFailure (show other)
        again <- scaffoldRoutine agents NewRoutine {name = "repo-digest", coder = False, every = Nothing}
        either (const True) (const False) again @?= True,
      testCase "new --coder --every writes a scheduled coding agent" $ withDirectory \agents -> do
        Right [declaration] <- scaffoldRoutine agents NewRoutine {name = "readme-keeper", coder = True, every = Just "*/2 * * * *"}
        loaded <- loadAgentPinned refuseNetwork declaration
        Loaded {value = decl} <- either (assertFailure . show) pure loaded
        case (decl.behavior, decl.trigger) of
          (CodingAgent {}, Schedule {}) -> pure ()
          other -> assertFailure (show other),
      testCase "every routine refusal names the next step" do
        renderRoutineRefusal (AgentNotFound "nope" "/agents") @?= "no routine agent nope in /agents; create it with: shikigami-local new nope"
        renderRoutineRefusal (NotInRepository "/tmp") @?= "/tmp is not inside a Git repository; run from a checkout or pass --in DIR|mori://…"
        renderRoutineRefusal (AgentExists "/agents/x.dhall") @?= "refusing to overwrite /agents/x.dhall; edit it, or pick another name"
    ]

routine :: SchemaPath
routine = either (error . Text.unpack) id (mkSchemaPath "Routine.dhall")

withDirectory :: (FilePath -> IO a) -> IO a
withDirectory action = do
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let directory = temporary </> ("shikigami-routine-test-" <> show unique)
  removePathForcibly directory
  result <- action directory
  removePathForcibly directory
  pure result
