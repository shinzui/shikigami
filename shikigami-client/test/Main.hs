module Main (main) where

import Data.List (isInfixOf, isPrefixOf)
import Options.Applicative
import Shikigami.AgentRun.Api qualified as Run
import Shikigami.Client.Command (clientInfo, clientSubcommands, outcomeLines)
import Shikigami.Client.ConfigSpec qualified as ConfigSpec
import Shikigami.Client.Invocation (invokedAsVariable, invokedProgramName, wellFormedProgramName)
import System.Environment (getProgName, lookupEnv, setEnv)
import System.Exit (ExitCode (..))
import Test.Tasty (TestTree, defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

main :: IO ()
main = defaultMain (testGroup "shikigami-client" [commandTests, ConfigSpec.tests])

-- | The client binary's command line is reachable and complete.
--
-- The client's endpoint functions are derived from the served route type, so a
-- mismatch there is a compile error and needs no test. What compilation does not
-- catch is a subcommand that was never wired into the parser, which is what
-- these cases cover.
commandTests :: TestTree
commandTests =
  testGroup
    "command line"
    [ testCase "typed outcome distinguishes unmet rules from approved exceptions" do
        let evidence = Run.ValidationView "repository" "base" Nothing Nothing Nothing [Run.ValidationCheckView "build" (Just 1) False]
        outcomeLines (Run.RunOutcomeView 1 "validated_commit" (Just "work") Nothing 0 0 (Just evidence)) @?= ["repository   repository", "base         base", "check        build unmet (exit 1)"]
        outcomeLines (Run.RunOutcomeView 1 "playbook" Nothing Nothing 1 2 Nothing) @?= ["gates        1 passed, 2 overridden"],
      testCase "global token is accepted and help never supplies its default" do
        case execParserPure defaultPrefs (clientInfo "shikigami-client") ["--token", "test-token-value", "agents", "show", "heartbeat"] of
          Success _ -> pure ()
          _ -> assertBool "token option rejected" False
        assertBool "token option missing" ("--token" `isInfixOf` helpTextOf ["--help"]),
      testCase "version and static diagnostics are available without a command" do
        assertBool "version prefix missing" ("shikigami-client v0.1.0.0" `isInfixOf` helpTextOf ["--version"])
        case execParserPure defaultPrefs (clientInfo "shikigami-client") ["--describe-config"] of
          Success _ -> pure ()
          _ -> assertBool "standalone diagnostic rejected" False,
      testCase "the client offers a health command" $
        fmap fst (clientSubcommands "shikigami-client") @?= ["health", "agents", "runs"],
      testCase "shikigami-client --help lists every command" do
        let rendered = helpTextOf ["--help"]
        assertBool ("no usage line:\n" <> rendered) ("Usage:" `isInfixOf` rendered)
        mapM_
          (\(name, _) -> assertBool (name <> " missing from help:\n" <> rendered) (name `isInfixOf` rendered))
          (clientSubcommands "shikigami-client"),
      testCase "a failing parse rendered under shikigami api names shikigami api" do
        case execParserPure defaultPrefs (clientInfo "shikigami api") ["runs", "show"] of
          Failure failure -> do
            let (message, code) = renderFailure failure "shikigami api"
            assertBool message (any ("Usage: shikigami api runs show" `isPrefixOf`) (lines message))
            code @?= ExitFailure 2
          _ -> assertBool "runs show with no agent parsed" False,
      testCase "the invoked name is taken when well formed, and the variable is removed" do
        setEnv invokedAsVariable "shikigami api"
        invokedProgramName "shikigami-client" >>= (@?= "shikigami api")
        lookupEnv invokedAsVariable >>= (@?= Nothing)
        setEnv invokedAsVariable "shikigami api\nrm -rf"
        own <- getProgName
        invokedProgramName "shikigami-client" >>= (@?= (if wellFormedProgramName own then own else "shikigami-client"))
        lookupEnv invokedAsVariable >>= (@?= Nothing),
      testCase "a program name is one to four lower-case words of at most 64 characters" do
        map wellFormedProgramName ["shikigami", "shikigami api", "kikan-shikigami admin runs show", "a b c d e", "", "Shikigami", "shikigami  api", " shikigami", replicate 65 'a']
          @?= [True, True, True, False, False, False, False, False, False],
      testCase "health takes a server URL" do
        let rendered = helpTextOf ["health", "--help"]
        assertBool ("health help does not mention --server:\n" <> rendered) ("--server" `isInfixOf` rendered)
    ]

helpTextOf :: [String] -> String
helpTextOf args =
  case execParserPure defaultPrefs (clientInfo "shikigami-client") args of
    Failure failure -> let (message, _) = renderFailure failure "shikigami-client" in message
    Success _ -> "unexpected success: the parser did not handle --help"
    CompletionInvoked _ -> "unexpected completion invocation"
