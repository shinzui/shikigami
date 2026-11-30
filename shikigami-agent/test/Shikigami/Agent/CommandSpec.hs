-- | Both one-off executables have a working command line.
--
-- These are smoke tests in the literal sense: they prove each binary's parser is
-- reachable, renders @--help@, names itself, and keeps its documented options.
-- That is exactly the class of breakage a package split causes — an executable
-- wired to the wrong parser, or one whose options were dropped in the move — and
-- it is invisible to the type checker because every parser has the same type.
--
-- They mirror "Shikigami.Workers.CommandSpec" deliberately: an operator who
-- learns the diagnostic modes on a worker binary should not find them missing on
-- a one-off one, and the only way to keep that true across two packages is to
-- assert it in both.
--
-- They run the parser purely with @execParserPure@ rather than executing a built
-- binary, so they are fast and can assert on the rendered help text.
module Shikigami.Agent.CommandSpec (tests) where

import Data.List (isInfixOf)
import Data.Text (Text)
import Data.Text qualified as Text
import Options.Applicative
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Command
  ( RoleInfo (..),
    agentRoles,
    agentRunRoleInfo,
    localRoleInfo,
    runBehaviorRoleInfo,
  )
import Shikigami.Agent.Command.RunBehavior (profileRequirementRefusal)
import Shikigami.Agent.Decl (AgentDecl (..), ProfileRequirement (..), Trigger (..), defaultMemoryPolicy)
import Shikigami.Agent.Decl qualified as Agent
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Preflight (claudeLogin)
import Shikigami.Agent.Trust (WorkspaceArgument (..), parseWorkspaceArgument)
import Shikigami.App.Config (Role (..))
import Shikigami.Attestation.Profile (ProfileId (..), ProfileVersion (..))
import Shikigami.Trigger.Schedule (parseCron)
import System.Exit (ExitCode (ExitSuccess))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

-- | The options every configurable executable offers, whatever its role.
configurationFlags :: [String]
configurationFlags =
  [ "--config",
    "--set",
    "--describe-config",
    "--describe-config-json",
    "--explain-config",
    "--explain-config-json",
    "--check-config"
  ]

tests :: TestTree
tests =
  testGroup
    "one-off command lines"
    [ testCase "preflight reads claude's login from its JSON, which exits 0 either way (FRIC-124)" do
        claudeLogin "{\"loggedIn\": false, \"authMethod\": \"none\"}" @?= Just (False, Nothing)
        claudeLogin "{\"loggedIn\": true, \"loginExpiresAt\": \"2026-12-18T21:59:10.259Z\"}" @?= Just (True, Just "2026-12-18T21:59:10.259Z")
        claudeLogin "Logged in" @?= Nothing,
      testCase "every one-off executable renders --help" $
        mapM_
          ( \info -> do
              let rendered = helpTextOf info
              assertBool
                ((.binaryName) info <> ": --help produced no usage line:\n" <> rendered)
                ("Usage:" `isInfixOf` rendered)
          )
          agentRoles,
      testCase "the two one-off roles are named exactly once each" $
        fmap (.binaryName) agentRoles
          @?= ["shikigami-run-behavior", "shikigami-agent-run", "shikigami-local"],
      testCase "each binary is wired to the role whose requirements it must meet" $
        fmap (.role) agentRoles @?= [RunBehaviorRole, AgentRunRole, LocalRole],
      testCase "every one-off executable offers the same configuration and diagnostic options" $
        mapM_ (`assertHasAll` configurationFlags) agentRoles,
      testCase "every one-off executable reports its version offline" $
        mapM_ assertVersion agentRoles,
      testCase "run-behavior keeps its agent and payload options" $
        assertHasAll runBehaviorRoleInfo ["--agent", "--payload", "--workspace"],
      testCase "agent-run keeps its agent and activity options" $
        assertHasAll agentRunRoleInfo ["--agent", "--from-activity", "--workspace", "--payload", "--no-confirm"],
      testCase "shikigami-local names its grant and record verbs" $
        assertHasAll localRoleInfo ["approvals", "grant", "revoke", "ledger"],
      testCase "a mori:// workspace argument selects an identity and anything else a path" do
        parseWorkspaceArgument "mori://shinzui/fsrs-hs" @?= WorkspaceRepository "mori://shinzui/fsrs-hs"
        parseWorkspaceArgument "../fsrs-hs" @?= WorkspacePath "../fsrs-hs",
      testCase "run-behavior accepts a declaration with no profile" $
        profileRequirementRefusal (testDecl Nothing) @?= Nothing,
      testCase "run-behavior refuses a profile it cannot resolve before dispatch" $
        case profileRequirementRefusal (testDecl (Just requiredProfile)) of
          Nothing -> assertBool "a required profile must be refused" False
          Just refusal -> do
            assertBool "the refusal names the profile" ("sanctioned-review" `Text.isInfixOf` refusal)
            assertBool "the refusal directs the caller to the resolving command" ("shikigami-agent-run" `Text.isInfixOf` refusal)
    ]

testDecl :: Maybe ProfileRequirement -> AgentDecl
testDecl sanctionedProfile =
  AgentDecl
    { name = fixtureAgentName "profile-command-test",
      description = "profile command test",
      trigger = Event {eventType = declarationCoordinate ("test")},
      behavior = Agent.Skill {path = declarationCoordinate ("agents/skills/triage-note")},
      delegates = map fixtureAgentName [],
      delegationBudget = Nothing,
      sanctionedProfile,
      capabilityOverlays = [],
      tools = [],
      outputs = [],
      identity = Nothing,
      memory = defaultMemoryPolicy,
      enabled = agentEnablement (True),
      expertise = [],
      execution = Nothing,
      repositoryEvidence = Nothing,
      harness = Nothing,
      decisionModels = [],
      routing = Nothing
    }

requiredProfile :: ProfileRequirement
requiredProfile =
  ProfileRequirement
    { profileId = ProfileId ("sanctioned-review"),
      version = fmap ProfileVersion (Just "1")
    }

assertHasAll :: RoleInfo -> [String] -> IO ()
assertHasAll info flags =
  let rendered = helpTextOf info
   in mapM_
        ( \flag ->
            assertBool
              ((.binaryName) info <> ": --help does not mention " <> flag <> ":\n" <> rendered)
              (flag `isInfixOf` rendered)
        )
        flags

helpTextOf :: RoleInfo -> String
helpTextOf info =
  case execParserPure defaultPrefs ((.parserInfo) info) ["--help"] of
    Failure failure -> let (message, _) = renderFailure failure ((.binaryName) info) in message
    _ -> ""

assertVersion :: RoleInfo -> IO ()
assertVersion info =
  case execParserPure defaultPrefs ((.parserInfo) info) ["--version"] of
    Failure failure -> do
      let (message, exitCode) = renderFailure failure ((.binaryName) info)
      exitCode @?= ExitSuccess
      assertBool ("version does not name the executable: " <> message) ((.binaryName) info `isInfixOf` message)
    _ -> assertBool "--version did not exit through optparse-applicative" False

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName
