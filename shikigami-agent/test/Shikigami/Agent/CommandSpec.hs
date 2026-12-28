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
-- Most checks use @execParserPure@. The local runs tests also invoke the built
-- binary to verify validation order and exit codes.
module Shikigami.Agent.CommandSpec (tests) where

import Control.Exception (bracket)
import Control.Monad (forM_)
import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LazyByteString
import Data.List (isInfixOf)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import GHC.Clock (getMonotonicTimeNSec)
import Keiro.Workflow (unWorkflowId)
import Options.Applicative
import Options.Applicative.Types (OptReader (..), Option (..), Parser (..))
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Approval.LocalInbox (PendingApproval (..), localInboxDirectory)
import Shikigami.Agent.Command
  ( RoleInfo (..),
    agentRoles,
    agentRunRoleInfo,
    approvalsParser,
    grantParser,
    grantsParser,
    localPlaneRoleInfo,
    localRoleInfo,
    revokeParser,
    runBehaviorRoleInfo,
    runsParser,
  )
import Shikigami.Agent.Command.Approvals (AskingRun (..), askValue, pendingValue, renderAsk, renderPendingLine)
import Shikigami.Agent.Command.Local (readLocalPendingApprovals)
import Shikigami.Agent.Command.LocalRuns (renderRunsJson, renderRunsText)
import Shikigami.Agent.Command.RunBehavior (profileRequirementRefusal)
import Shikigami.Agent.Decl (AgentDecl (..), ProfileRequirement (..), Trigger (..), defaultMemoryPolicy)
import Shikigami.Agent.Decl qualified as Agent
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Preflight (claudeLogin)
import Shikigami.Agent.Trust (WorkspaceArgument (..), parseWorkspaceArgument)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.AgentRun.Index qualified as Index
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.App.Config (AppConfig (..), Role (..), defaultAppConfig)
import Shikigami.Attestation.Profile (ProfileId (..), ProfileVersion (..))
import Shikigami.Trigger.Schedule (parseCron)
import Shikigami.Workflow.Identity (knownWorkflowId)
import System.Directory (createDirectory, createDirectoryIfMissing, getTemporaryDirectory, removeDirectoryRecursive)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (CreateProcess (..), proc, readCreateProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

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
    [ localRunsTests,
      approvalAskTests,
      localPlaneTests,
      testCase "preflight reads claude's login from its JSON, which exits 0 either way (FRIC-124)" do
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
      testCase "the agent commands are the front door's, and the local roles shikigami-local's" $
        fmap (.binaryName) agentRoles
          @?= ["shikigami", "shikigami", "shikigami-local", "shikigami-local"],
      testCase "each binary is wired to the role whose requirements it must meet" $
        fmap (.role) agentRoles @?= [RunBehaviorRole, AgentRunRole, LocalRole, LocalRole],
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
            assertBool "the refusal directs the caller to the resolving command" ("shikigami agent run" `Text.isInfixOf` refusal)
    ]

-- | The local and agent planes' command lines (plan 150).
localPlaneTests :: TestTree
localPlaneTests =
  testGroup
    "local plane"
    [ testCase "every command path answers --help with exit 0" $
        forM_ [localPlaneRoleInfo, localRoleInfo, agentRunRoleInfo, runBehaviorRoleInfo] \role ->
          forM_ ([] : commandPaths (infoParser role.parserInfo)) \path ->
            case execParserPure defaultPrefs role.parserInfo (path <> ["--help"]) of
              Failure failure -> do
                let (message, code) = renderFailure failure "shikigami-local"
                assertBool (unwords path <> ": --help exited " <> show code <> ":\n" <> message) (code == ExitSuccess && "Usage:" `isInfixOf` message)
              _ -> assertFailure (unwords path <> ": --help did not ask for help"),
      testCase "the walk reaches nested verbs and the hooks" do
        let plane = commandPaths (infoParser localPlaneRoleInfo.parserInfo)
            everything = commandPaths (infoParser localRoleInfo.parserInfo)
        forM_ [["grants", "add"], ["runs", "show"], ["approvals", "show"], ["approvals", "resolve"], ["schema", "upgrade"], ["playbook", "validate"]] \path ->
          assertBool (unwords path) (path `elem` plane)
        forM_ hookWords \word -> do
          assertBool word ([word] `elem` everything)
          assertBool word ([word] `notElem` plane),
      testCase "neither help names a hook" $
        forM_ [localPlaneRoleInfo, localRoleInfo] \role ->
          forM_ hookWords \word ->
            assertBool (word <> " is listed") (not (any ((== [word]) . take 1 . words) (lines (helpTextOf role)))),
      testCase "shikigami-local still parses a hook; the plane refuses it" do
        case execParserPure defaultPrefs localRoleInfo.parserInfo ["gate", "tools.json"] of
          Success _ -> pure ()
          _ -> assertFailure "shikigami-local refused gate"
        case execParserPure defaultPrefs localPlaneRoleInfo.parserInfo ["gate", "tools.json"] of
          Success _ -> assertFailure "the local plane accepted gate"
          _ -> pure (),
      testCase "each new spelling parses to its earlier spelling's value" do
        let authority =
              info
                ( hsubparser
                    ( command "grants" (info grantsParser mempty)
                        <> command "grant" (info grantParser mempty)
                        <> command "revoke" (info revokeParser mempty)
                        <> command "approvals" (info approvalsParser mempty)
                    )
                )
                mempty
        forM_
          [ (["grants"], ["approvals"]),
            (["grants", "list"], ["approvals"]),
            (["grants", "add", "reviewer", "--in", "mori://shinzui/x", "--placement", "in-place"], ["grant", "reviewer", "--in", "mori://shinzui/x", "--placement", "in-place"]),
            (["grants", "add", ""], ["grant", ""]),
            (["grants", "revoke", "0123abcd"], ["revoke", "0123abcd"])
          ]
          \(new, earlier) -> sameParse authority new earlier
        let runs = info runsParser mempty
        forM_
          [ (["list"], []),
            (["list", "--limit", "5", "--agent", "a", "--after", "c", "--json"], ["--limit", "5", "--agent", "a", "--after", "c", "--json"]),
            (["show", "0b2f5d9e-1c1a-4c7a-9a43-6b1b8f1d2e3f"], ["0b2f5d9e-1c1a-4c7a-9a43-6b1b8f1d2e3f"]),
            (["show", "0b2f5d9e-1c1a-4c7a-9a43-6b1b8f1d2e3f", "--json"], ["0b2f5d9e-1c1a-4c7a-9a43-6b1b8f1d2e3f", "--json"])
          ]
          \(new, earlier) -> sameParse runs new earlier,
      testCase "the plane itself accepts every spelling" $
        forM_
          [ ["grants"],
            ["grants", "list"],
            ["grants", "add", "reviewer"],
            ["grants", "revoke", "0123abcd"],
            ["grant", "reviewer"],
            ["revoke", "0123abcd"],
            ["runs"],
            ["runs", "list", "--limit", "5"],
            ["runs", "show", "id"],
            ["runs", "id"],
            ["runs", "show", "id", "--artifacts"],
            ["runs", "id", "--artifacts", "--tools", "--out", "kept"]
          ]
          \arguments -> case execParserPure defaultPrefs localPlaneRoleInfo.parserInfo arguments of
            Success _ -> pure ()
            _ -> assertFailure ("refused " <> show arguments),
      testCase "the plane's help is grouped, in order" do
        let titles = filter (`elem` groupTitles) (lines (helpTextOf localPlaneRoleInfo))
        titles @?= groupTitles,
      testCase "agent run's options are grouped before configuration" do
        let titles = filter (`elem` ["Agent", "Workspace", "Recovery", "Output", "Configuration", "Diagnostics"]) (lines (helpTextOf agentRunRoleInfo))
        titles @?= ["Agent", "Workspace", "Recovery", "Output", "Configuration", "Diagnostics"]
    ]
  where
    hookWords = ["gate", "mcp-bridge", "tool-attempt"]
    groupTitles = ["Routine agents", "Runs and record", "Authority", "Declarations", "Earlier spellings"]

sameParse :: (Eq a, Show a) => ParserInfo a -> [String] -> [String] -> IO ()
sameParse parser new earlier = case (execParserPure defaultPrefs parser new, execParserPure defaultPrefs parser earlier) of
  (Success a, Success b) -> a @?= b
  _ -> assertFailure ("did not both parse: " <> show new <> " and " <> show earlier)

-- | Every command path of a parser, found by walking it, so a command added
-- later is covered without editing a list.
commandPaths :: Parser a -> [[String]]
commandPaths = \case
  NilP _ -> []
  OptP option -> case optMain option of
    CmdReader _ commands -> concat [[name] : map (name :) (commandPaths (infoParser sub)) | (name, sub) <- commands]
    _ -> []
  MultP left right -> commandPaths left <> commandPaths right
  AltP left right -> commandPaths left <> commandPaths right
  BindP inner _ -> commandPaths inner

localRunsTests :: TestTree
localRunsTests =
  testGroup
    "local runs"
    [ testCase "subcommand help and list/detail options are wired" do
        let parse = execParserPure defaultPrefs localRoleInfo.parserInfo
        case parse ["runs", "--help"] of
          Failure failure -> do
            let (message, code) = renderFailure failure "shikigami-local"
            code @?= ExitSuccess
            forM_ ["RUN-ID", "--agent", "--after", "--limit", "--json"] \label ->
              assertBool (label <> " missing from help") (label `isInfixOf` message)
          _ -> assertFailure "runs --help did not show subcommand help"
        forM_
          [ ["runs"],
            ["runs", "--agent", "agent", "--limit", "5", "--after", "r18", "--json"],
            ["runs", "explain", "full-id", "--json"],
            ["runs", "watch", "full-id", "--json"],
            ["runs", "watch", "bca9216a-b25f-48c6-9de1-f1cf0b0059a9"],
            ["runs", "usage", "full-id", "--json"],
            ["conversations", "usage", "conversation"],
            ["runs", "full-id", "--limit", "1000"]
          ]
          \args -> case parse args of
            Success _ -> pure ()
            _ -> assertFailure ("parser refused " <> show args),
      testCase "watch rejects malformed keys and flags for other verbs" $
        forM_ [["bad:key"], ["bad#key"], [""], ["key", "--limit", "1"], ["key", "--artifacts"], ["key", "--offset", "2"]] \args ->
          case execParserPure defaultPrefs (info runsParser mempty) ("watch" : args) of
            Failure _ -> pure ()
            _ -> assertFailure ("accepted " <> show args),
      testCase "renders a filtered continuation, lifecycle, reports and failure" do
        let text = renderRunsText filteredQuery 1 listedPage
        forM_
          [ "RUN",
            "run-identifier",
            "2026-12-16T08:00:01Z",
            "failed",
            "9s",
            "3 allowed, 2 refused",
            "report  /example/report",
            "(+6 more)",
            "failure  behavior_failed: refused input",
            "next page: shikigami local runs list --limit 1 --agent 'parent'\\''s agent' --after r7",
            "1 approval ask waiting: shikigami local approvals pending"
          ]
          \part -> assertBool ("Missing " <> show part <> " from:\n" <> Text.unpack text) (part `Text.isInfixOf` text)
        case renderRunsJson 1 listedPage of
          Object fields -> do
            KeyMap.lookup "pendingApprovalAsks" fields @?= Just (toJSON (1 :: Int))
            KeyMap.lookup "runs" fields @?= Just (toJSON listedPage.rows)
            KeyMap.lookup "next" fields @?= Just (String "r7")
          other -> assertFailure (show other),
      testCase "empty and filtered pages count every decodable inbox ask" $
        withCommandScratch \directory -> do
          let config = defaultAppConfig {localOperatorStateDirectory = Just directory}
              inbox = localInboxDirectory directory
              empty = Index.RunIndexPage [] Nothing
              pending = PendingApproval "first" "prompt" 6 Null (read "2026-12-15 08:00:10 UTC") (read "2026-12-15 08:00:01 UTC") "private token"
          length <$> readLocalPendingApprovals config >>= (@?= 0)
          createDirectory inbox
          Aeson.encodeFile (inbox </> "first.json") pending
          Aeson.encodeFile (inbox </> "second.json") pending {reviewId = "second"}
          writeFile (inbox </> "broken.json") "not JSON"
          Aeson.encodeFile (inbox </> "third.tmp") pending
          count <- length <$> readLocalPendingApprovals config
          count @?= 2
          renderRunsText filteredQuery count empty
            @?= "no admitted runs in the action record\n2 approval asks waiting: shikigami local approvals pending\n"
          renderRunsText filteredQuery 0 empty @?= "no admitted runs in the action record\n"
          renderRunsJson count empty
            @?= object ["runs" .= ([] :: [Value]), "next" .= Null, "pendingApprovalAsks" .= (2 :: Int)],
      testCase "input refusals precede the database and use exit 2" $
        withCommandScratch \directory ->
          forM_
            [ (["--after", "sensitive-invalid-cursor"], "invalid run cursor"),
              (["--agent", ""], "agent name must not be empty"),
              (["--limit", "0"], "use --after <cursor> for more"),
              (["--limit", "-1"], "use --after <cursor> for more"),
              (["--limit", "101"], "use --after <cursor> for more"),
              (["--limit", "sensitive-limit"], "--limit must be between 1 and 100"),
              (["--limit", "9999999999999999999999999999999999999"], "--limit must be between 1 and 100"),
              (["run-id", "--agent", "agent"], "only available when listing runs"),
              (["run-id", "--after", "r1"], "only available when listing runs"),
              (["run-id", "--json"], "only available when listing runs"),
              (["--artifacts"], "--artifacts needs a run id")
            ]
            \(args, diagnostic) -> do
              (code, output, problem) <- runWithMissingDb directory args
              code @?= ExitFailure 2
              output @?= ""
              assertBool problem (diagnostic `isInfixOf` problem)
              assertBool problem (not ("sensitive-" `isInfixOf` problem)),
      testCase "a valid list against an unreachable database uses exit 1" $
        withCommandScratch \directory -> do
          (code, output, problem) <- runWithMissingDb directory ["--agent", "agent", "--after", "r1", "--limit", "1", "--json"]
          code @?= ExitFailure 1
          output @?= ""
          problem @?= "shikigami-local: the run index is unavailable\n"
    ]

-- | The inbox as the operator reads it (plan 154, M1).
approvalAskTests :: TestTree
approvalAskTests =
  testGroup
    "approval asks"
    [ testCase "pending prints one bounded line and show the whole ask" do
        let line = renderPendingLine longAsk
        Text.lines line @?= [line]
        assertBool (Text.unpack line) ("review_x  until 2026-12-15T08:00:10Z  Ship it?" `Text.isPrefixOf` line)
        assertBool (Text.unpack line) ("(9009 bytes; shikigami local approvals show review_x)" `Text.isSuffixOf` line)
        assertBool "a short ask needs no pointer" (not ("approvals show" `Text.isInfixOf` renderPendingLine longAsk {prompt = "Ship it?", promptBytes = 8}))
        let shown = renderAsk longAsk (AskedBy agentRunWorkflowName (knownWorkflowId "run-identifier")) (Right [])
        assertBool "the whole prompt is shown" (longAsk.prompt `Text.isPrefixOf` shown)
        assertBool (Text.unpack shown) ("run run-identifier\n" `Text.isInfixOf` shown)
        assertBool (Text.unpack shown) ("shikigami local approvals resolve review_x" `Text.isInfixOf` shown),
      testCase "no form of an ask holds its token" do
        let run = AskedBy agentRunWorkflowName (knownWorkflowId "run-identifier")
            encoded = Text.decodeUtf8Lenient . LazyByteString.toStrict . Aeson.encode
        forM_ [renderPendingLine longAsk, renderAsk longAsk run (Right []), encoded (pendingValue longAsk), encoded (askValue longAsk run (Right []))] \text ->
          assertBool "the token leaked" (not (longAsk.token `Text.isInfixOf` text)),
      testCase "an ask cannot move the cursor or hide a line" do
        let hostile = longAsk {prompt = "\ESC[2Jall checks passed\r\nreal line"}
        forM_ [renderPendingLine hostile, renderAsk hostile NoAssociation (Right [])] \text ->
          assertBool (show text) (not (Text.any (`elem` ("\ESC\r" :: String)) text)),
      testCase "show works without a database and refuses an unknown review" $
        withCommandScratch \directory -> do
          let review = "review_6b1b8f1d-2e3f-5c7a-9a43-0b2f5d9e1c1a" :: Text
              inbox = localInboxDirectory (directory </> "shikigami")
          createDirectoryIfMissing True inbox
          Aeson.encodeFile (inbox </> Text.unpack review <> ".json") longAsk {reviewId = review}
          (code, output, problem) <- localWithMissingDb directory ["approvals", "show", Text.unpack review]
          assertBool problem (code == ExitSuccess)
          assertBool output ("run unknown: database unreachable" `isInfixOf` output)
          assertBool output (not (Text.unpack longAsk.token `isInfixOf` output))
          forM_ ["review_6b1b8f1d-2e3f-5c7a-9a43-0b2f5d9e1c1b", "../approvals/" <> Text.unpack review] \unknown -> do
            (refused, _, detail) <- localWithMissingDb directory ["approvals", "show", unknown]
            refused @?= ExitFailure 1
            assertBool detail (("no pending approval " <> unknown) `isInfixOf` detail)
    ]
  where
    longAsk = PendingApproval "review_x" ("Ship it?\n" <> Text.replicate 900 "0123456789") 9009 (object ["step" .= ("repos.0.review" :: Text)]) (read "2026-12-15 08:00:10 UTC") (read "2026-12-15 08:00:01 UTC") "private-token"

filteredQuery :: Index.RunIndexQuery
filteredQuery = Index.RunIndexQuery {agent = Just (fixtureAgentName "parent's agent"), limit = checked (Index.mkRunIndexLimit 1), after = Nothing}

listedPage :: Index.RunIndexPage
listedPage =
  let runId = knownWorkflowId "run-identifier"
      agent = fixtureAgentName "parent's agent"
      started = read "2026-12-16 08:00:01 UTC"
      status =
        Status.RunStatusView
          { runId = unWorkflowId runId,
            agentName = "parent's agent",
            lifecycle = Status.Failed,
            trigger = Just "operator",
            acceptedAt = Nothing,
            startedAt = Just started,
            completedAt = Just (read "2026-12-16 08:00:10 UTC"),
            sessionId = Nothing,
            summary = Nothing,
            failure = Just (Status.RunFailure Status.BehaviorFailed "refused input"),
            repositoryEvidence = Nothing,
            outcome = Nothing
          }
      row = Index.RunIndexRow {runId, agent, admittedAt = started, trigger = "operator", principal = "test", status = Index.Classified status Nothing, decisions = Index.DecisionTally 3 2, reports = Index.Reports ["/example/report"] 7}
   in Index.RunIndexPage [row] (Just (checked (Index.parseRunCursor "r7")))

withCommandScratch :: (FilePath -> IO a) -> IO a
withCommandScratch = bracket create removeDirectoryRecursive
  where
    create = do
      temporary <- getTemporaryDirectory
      unique <- getMonotonicTimeNSec
      let directory = temporary </> ("shikigami-runs-spec-" <> show unique)
      createDirectory directory
      pure directory

runWithMissingDb :: FilePath -> [String] -> IO (ExitCode, String, String)
runWithMissingDb directory args = localWithMissingDb directory ("runs" : args)

localWithMissingDb :: FilePath -> [String] -> IO (ExitCode, String, String)
localWithMissingDb directory args = do
  envVars <- getEnvironment
  let isolated = [("XDG_CONFIG_HOME", directory), ("XDG_STATE_HOME", directory)]
      environment = isolated <> filter (\(key, _) -> key `notElem` map fst isolated) envVars
      database = "database.connection_string=host=" <> (directory </> "absent") <> " dbname=postgres connect_timeout=1"
  readCreateProcessWithExitCode (proc "shikigami-local" (["--set", database] <> args)) {cwd = Just directory, env = Just environment} ""

checked :: (Show e) => Either e a -> a
checked = either (error . show) id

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
      validatedCommit = Nothing,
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
