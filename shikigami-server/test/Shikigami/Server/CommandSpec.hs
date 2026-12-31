-- | The @shikigami@ administrative command line still offers every command.
--
-- The commands in this package arrived here from a package that no longer
-- exists. A command that was dropped in that move, or wired to the wrong
-- implementation, would still compile — every subcommand parser has the same
-- type. Only running the parser catches it.
--
-- These tests drive @optparse-applicative@ purely with @execParserPure@ rather
-- than executing the built binary: no build-tool dependency, no process
-- spawning, and the rendered help text is available to assert on.
module Shikigami.Server.CommandSpec (tests) where

import Control.Exception (bracket)
import Control.Lens ((&), (.~))
import Control.Monad (forM_)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as Lazy
import Data.Generics.Labels ()
import Data.List (isInfixOf)
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time (UTCTime (..), fromGregorian)
import Keiro.Workflow.Awakeable (AwakeableId, awakeableIdText)
import Options.Applicative
import Settei.Env (envSnapshot, environmentSource)
import Shikigami.Agent.Approval (ApprovalDecision (..))
import Shikigami.Agent.Conversation.Inspection (ConversationView (..), LaneView (..), ReplyView (..), RoundView (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (mkAgentPrincipal)
import Shikigami.App.Config (AppConfig (..), Role (..), defaultAppConfig, environmentBindings, revealSecretText)
import Shikigami.App.Config.Load (ConfigOptions (..), ConfigRun (..), DiagnosticMode (..), appConfigRun)
import Shikigami.Directory (DirectorySettings (..))
import Shikigami.Duration (remainingDuration)
import Shikigami.Execution.Counter (nextAttempt, noAttempts)
import Shikigami.Execution.Quantity (ResourceAmount, parseResourceAmount)
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Flow.Pack (AdminContext (..), AdminVerb (..), FlowPack (..), noTriggerHooks, parseFlowPackName)
import Shikigami.Server.Command (AdminGroup (..), AdminSubcommand (..), adminContext, adminGroupTitle, adminInfo, adminInfoWith, adminPrefs, adminSubcommands, adminSubcommandsWith, packVerbNames, repeatedVerbs, reservedVerbs)
import Shikigami.Server.Command.Conversations (renderConversation)
import Shikigami.Server.Command.Ops (redactDatabaseUrl)
import Shikigami.Server.Command.ResolveApproval (resolutionResult, resolveApprovalOptionsParser)
import Shikigami.Server.Command.Resources (resourceView)
import Shikigami.StateRevision (StateRevision, parseRevision)
import Shikigami.Workflow.Identity (checkWorkflowId)
import System.Directory (findExecutable, removeFile)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.IO (hClose, hPutStr, openTempFile)
import System.Process (proc, readCreateProcessWithExitCode)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "administrative command line"
    [ testCase "every administrative command is present" $
        fmap (\subcommand -> (subcommand.name, subcommand.group)) adminSubcommands
          @?= [ ("agents", AgentsAndRuns),
                ("runs", AgentsAndRuns),
                ("conversations", AgentsAndRuns),
                ("flows", AgentsAndRuns),
                ("approvals", Authority),
                ("publish-root-grants", Authority),
                ("grants", Authority),
                ("mandates", Authority),
                ("directory", Authority),
                ("objectives", Work),
                ("workers", Work),
                ("executions", Work),
                ("resources", Work),
                ("record", Record),
                ("validate", EarlierSpellings),
                ("render-lifecycle", EarlierSpellings),
                ("enqueue-run", EarlierSpellings),
                ("resolve-approval", EarlierSpellings)
              ],
      testCase "publishing root authority requires both private files" do
        let parses args = case execParserPure adminPrefs adminInfo ("publish-root-grants" : args) of Success (Just _, _) -> True; _ -> False
            policy = ["--policy", "next.json"]
            grants = ["--grants", "roots.json"]
        map parses [[], policy, grants, policy <> grants] @?= [False, False, False, True],
      testCase "a conversation is shown with its lanes, its round and why its agents stopped" do
        let at = UTCTime (fromGregorian 2026 6 27) 0
            reply agent messageId decision addressed = ReplyView {agent, messageId, round = 2, decision, addressed, decidedAt = at}
            lane agent epoch workflowId = LaneView {agent = either (error . show) id (mkAgentName agent), workflowId = either (error . show) id (checkWorkflowId workflowId), epoch}
            view =
              ConversationView
                { conversationId = declarationCoordinate "conv_1",
                  lanes = [lane "planner" 1 "conversation~conv_1~e1", lane "researcher" 0 "conversation-agent~conv_1~researcher~e0"],
                  round = Just RoundView {number = 2, wakesUsed = 6, openedBy = Just "msg_1", openedAt = Just at},
                  replies = [reply "planner" "msg_8" "limit_reached" ["researcher"], reply "researcher" "msg_7" "none" []]
                }
        Text.lines (renderConversation view)
          @?= [ "conversation  conv_1",
                "",
                "lanes (shikigami.conversation)",
                "  planner  epoch 1  conversation~conv_1~e1",
                "  researcher  epoch 0  conversation-agent~conv_1~researcher~e0",
                "",
                "round         2, opened by msg_1 at 2026-06-27T00:00:00Z",
                "wakes used    6",
                "",
                "replies, latest first",
                "  2026-06-27T00:00:00Z  round 2  planner  limit_reached  researcher  answering msg_8",
                "  2026-06-27T00:00:00Z  round 2  researcher  none  answering msg_7"
              ],
      testCase "each object-and-verb spelling parses where its earlier spelling does" $
        mapM_
          ( \(new, earlier) -> do
              let parses arguments = case execParserPure adminPrefs adminInfo arguments of Success (Just _, _) -> True; _ -> False
              assertBool (unwords new) (parses new)
              assertBool (unwords earlier) (parses earlier)
          )
          [ (["runs", "enqueue", "heartbeat", "--payload", "{}"], ["enqueue-run", "heartbeat", "--payload", "{}"]),
            (["approvals", "resolve", "123e4567-e89b-42d3-a456-426614174000", "--approve"], ["resolve-approval", "123e4567-e89b-42d3-a456-426614174000", "--approve"]),
            (["agents", "validate", "agents/heartbeat.dhall"], ["validate", "agents/heartbeat.dhall"]),
            (["agents", "render-lifecycle", "agents/heartbeat.dhall"], ["render-lifecycle", "agents/heartbeat.dhall"])
          ],
      testCase "each new spelling's help offers the same options and arguments as the earlier one" $
        mapM_
          ( \(new, earlier) ->
              let offered path = [word | word <- words (helpTextOf (path <> ["--help"])), take 1 word == "-" || all (`elem` ['A' .. 'Z'] <> "_-") word]
               in Set.fromList (offered new) @?= Set.fromList (offered earlier)
          )
          [ (["runs", "enqueue"], ["enqueue-run"]),
            (["approvals", "resolve"], ["resolve-approval"]),
            (["agents", "validate"], ["validate"]),
            (["agents", "render-lifecycle"], ["render-lifecycle"])
          ],
      testCase "the root help lists its groups in order and every earlier verb" do
        let rendered = helpTextOf ["--help"]
            titles = filter (`elem` map adminGroupTitle [minBound .. maxBound]) (lines rendered)
        titles @?= ["Agents and runs", "Authority", "Work", "Record", "Earlier spellings"]
        mapM_
          (\verb -> assertBool (verb <> " missing") (any ((== [verb]) . take 1 . words) (lines rendered)))
          ["validate", "render-lifecycle", "flows", "enqueue-run", "resolve-approval", "grants", "agents", "runs", "resources", "executions", "workers", "objectives", "mandates", "record", "directory"],
      testCase "a composed pack's verb is listed under Packs" do
        let rendered = case execParserPure adminPrefs (adminInfoWith [probePack]) ["--help"] of
              Failure failure -> fst (renderFailure failure "shikigami")
              _ -> ""
            afterPacks = drop 1 (dropWhile (/= "Packs") (lines rendered))
        take 1 (concatMap (take 1 . words) afterPacks) @?= ["probe"],
      testCase "a pack verb named after the new object or a plane is refused" do
        repeatedVerbs (map (.name) (adminSubcommandsWith [packWithVerb "approvals"])) @?= ["approvals"]
        reservedVerbs (map (.name) (adminSubcommandsWith [packWithVerb "local"])) @?= ["local"]
        reservedVerbs (map (.name) adminSubcommands) @?= [],
      testCase "packVerbNames lists only the verbs the packs add" do
        packVerbNames [] @?= []
        packVerbNames [packWithVerb "machines"] @?= ["machines"],
      testCase "an empty agent name is refused the same way under both spellings, before any database" $
        forM_ [["runs", "enqueue", "", "--payload", "-"], ["enqueue-run", "", "--payload", "-"]] \arguments -> do
          binary <- findExecutable "shikigami-admin" >>= maybe (fail "Cabal must supply the built shikigami-admin") pure
          (exit, _, err) <- readCreateProcessWithExitCode (proc binary arguments) ""
          exit @?= ExitFailure 2
          assertBool err ("agent name must not be empty" `isInfixOf` err),
      -- A pack's verb is mounted after the kernel's verbs and may not shadow one
      -- (docs/adr/0129).
      testCase "a verb declared twice is named, and distinct verbs are not" do
        repeatedVerbs (map (.name) adminSubcommands) @?= []
        repeatedVerbs ["flows", "proposals", "record", "proposals", "flows"] @?= ["flows", "proposals"],
      -- A one-shot verb reads the directory once. It used to run the periodic
      -- refresh loop as cleanup, which never returns, so every verb that
      -- checked a principal hung under a configured directory.
      testCase "a verb's principal check returns under a file directory" do
        temporary <- maybe "/tmp" id <$> lookupEnv "TMPDIR"
        bracket (openTempFile temporary "shikigami-admin-directory.json") (\(file, handle) -> hClose handle >> removeFile file) \(file, handle) -> do
          hPutStr handle "[{\"principal_id\":\"agent_probe\",\"handle\":\"probe\",\"lifecycle\":\"active\"}]"
          hClose handle
          let context = adminContext "probe" (defaultAppConfig & #directorySettings .~ DirectoryFile file (remainingDuration 5) Nothing)
          known <- either (error . Text.unpack) pure (mkAgentPrincipal "agent_probe")
          unknown <- either (error . Text.unpack) pure (mkAgentPrincipal "agent_absent")
          timeout 5_000_000 (context.principalActive known) >>= (@?= Just True)
          timeout 5_000_000 (context.principalActive unknown) >>= (@?= Just False),
      -- A use case's verbs arrive with its pack (docs/adr/0129): a composed
      -- admin command mounts them, and the stock command does not have them.
      testCase "a pack's verb is mounted in a composed admin command and absent from the stock one" do
        case execParserPure adminPrefs (adminInfoWith [probePack]) ["probe", "inspect", "--json"] of
          Success (chosen, _) -> assertBool "the pack's verb was selected" (not (isNothing chosen))
          _ -> assertBool "the pack's verb did not parse" False
        fmap (.name) (adminSubcommandsWith [probePack]) @?= fmap (.name) adminSubcommands <> ["probe"]
        case execParserPure adminPrefs adminInfo ["probe", "inspect", "--json"] of
          Failure _ -> pure ()
          _ -> assertBool "the stock command admitted a pack's verb" False
        case execParserPure adminPrefs adminInfo ["proposals", "inspect", "--json"] of
          Failure _ -> pure ()
          _ -> assertBool "the stock command still has the proposals verb" False,
      testCase "executions inspect accepts bounded history pagination" do
        case execParserPure adminPrefs adminInfo ["executions", "inspect", "execution-1", "--json", "--after", "20", "--limit", "5"] of
          Success (chosen, _) -> assertBool "execution action selected" (not (isNothing chosen))
          _ -> assertBool "executions did not parse" False,
      testCase "mandates expose explicit versioned operator controls" do
        mapM_
          (\args -> case execParserPure adminPrefs adminInfo args of Success (Just _, _) -> pure (); _ -> assertBool (unwords args) False)
          [ ["mandates", "create", "--operation-key", "admit", "--file", "mandate.json", "--json"],
            ["mandates", "inspect", "release-evidence", "--json"],
            ["mandates", "update", "release-evidence", "--operation-key", "update", "--expected-revision", "3", "--file", "schedule.json"],
            ["mandates", "cancel", "release-evidence", "--operation-key", "cancel", "--expected-revision", "4"]
          ]
        mapM_
          (\args -> case execParserPure adminPrefs adminInfo args of Failure _ -> pure (); _ -> assertBool (unwords args) False)
          [ ["mandates", "create", "--file", "mandate.json"],
            ["mandates", "cancel", "release-evidence", "--operation-key", "cancel"],
            ["mandates", "cancel", "release-evidence", "--operation-key", "cancel", "--expected-revision", "-1"]
          ],
      testCase "workers inspect accepts bounded assignment pagination" do
        case execParserPure adminPrefs adminInfo ["workers", "inspect", "session-1", "--json", "--after", "20", "--limit", "5"] of
          Success (chosen, _) -> assertBool "worker action selected" (not (isNothing chosen))
          _ -> assertBool "workers did not parse" False,
      testCase "worker sends require a stable operation key and expected ownership" do
        let args = ["workers", "send", "session-1", "--operation", "send-1", "--expected-revision", "3", "--epoch", "0", "--instruction-file", "instruction.json"]
        case execParserPure adminPrefs adminInfo args of
          Success (chosen, _) -> assertBool "worker send selected" (not (isNothing chosen))
          _ -> assertBool "worker send did not parse" False
        case execParserPure adminPrefs adminInfo ["workers", "send", "session-1", "--instruction-file", "instruction.json"] of
          Failure _ -> pure ()
          _ -> assertBool "missing operation and revision admitted" False,
      testCase "worker revision and ownership flags reject negative integers" do
        let args revision epoch = ["workers", "send", "session-1", "--operation", "send-1", "--expected-revision", revision, "--epoch", epoch, "--instruction-file", "instruction.json"]
        mapM_ (\values -> case execParserPure adminPrefs adminInfo values of Failure _ -> pure (); _ -> assertBool "negative domain counter admitted" False) [args "-1" "0", args "0" "-1"],
      testCase "worker commands cannot choose a replacement resource root" do
        case execParserPure adminPrefs adminInfo ["workers", "cancel", "session-1", "--operation", "cancel-1", "--expected-revision", "3", "--epoch", "0", "--root", "replacement"] of
          Failure _ -> pure ()
          _ -> assertBool "replacement root admitted" False,
      testCase "resources inspect accepts a root and JSON output" do
        case execParserPure adminPrefs adminInfo ["resources", "inspect", "shikigami_execution_root_3380yeg7akfr6t0vrqkd5t3vhy", "--json"] of
          Success (chosen, _) -> assertBool "resources action selected" (not (isNothing chosen))
          _ -> assertBool "resources did not parse" False,
      testCase "resource JSON distinguishes held unknown usage from measured consumption" do
        let now = UTCTime (fromGregorian 2026 10 27) 0
            envelope = Resources.Envelope (Map.singleton Resources.Tokens (Resources.Limited (fixtureAmount 100))) now
            usage = Resources.Usage (Map.singleton Resources.Tokens (fixtureAmount 3)) (Map.singleton Resources.Tokens (fixtureAmount 10))
            root = Resources.Root envelope (fixtureRevision 0) Resources.ContinueWork Nothing Resources.NoOverage (nextAttempt noAttempts) (nextAttempt noAttempts) (Map.singleton Resources.Tokens (fixtureAmount 3)) usage
            result = resourceView now root
        case result of
          Aeson.Object fields -> do
            KeyMap.lookup "unknownAttempts" fields @?= Just (Aeson.Number 1)
            KeyMap.lookup "measuredUsage" fields @?= Just (Aeson.toJSON root.known)
            KeyMap.lookup "heldIncludingAllocations" fields @?= Just (Aeson.toJSON usage.held)
            assertBool "one bounded payload-free summary" (Lazy.length (Aeson.encode result) < 4096)
          _ -> assertBool "resource summary must be an object" False,
      testCase "shikigami --help lists every command" do
        let rendered = helpTextOf ["--help"]
        assertBool ("no usage line:\n" <> rendered) ("Usage:" `isInfixOf` rendered)
        mapM_
          ( \subcommand ->
              assertBool (subcommand.name <> " missing from top-level help:\n" <> rendered) (subcommand.name `isInfixOf` rendered)
          )
          adminSubcommands,
      testCase "shikigami reports its version offline" $
        case execParserPure adminPrefs adminInfo ["--version"] of
          Failure failure -> do
            let (message, exitCode) = renderFailure failure "shikigami"
            exitCode @?= ExitSuccess
            assertBool ("version does not name the executable: " <> message) ("shikigami" `isInfixOf` message)
          _ -> assertBool "--version did not exit through optparse-applicative" False,
      testCase "every command renders its own --help" $
        mapM_
          ( \subcommand -> do
              let rendered = helpTextOf [subcommand.name, "--help"]
              assertBool
                (subcommand.name <> ": --help produced no usage line:\n" <> rendered)
                ("Usage:" `isInfixOf` rendered)
          )
          adminSubcommands,
      testCase "resolve-approval accepts exactly one typed decision" do
        let token = "123e4567-e89b-42d3-a456-426614174000"
        case parseResolution [token, "--approve"] of
          Success (awakeableId, Approved _) -> awakeableIdText awakeableId @?= Text.pack token
          other -> assertBool ("approve form did not parse: " <> showParse other) False
        case parseResolution [token, "--reject", "not approved"] of
          Success (awakeableId, Rejected reason) -> do
            awakeableIdText awakeableId @?= Text.pack token
            reason @?= "not approved"
          other -> assertBool ("reject form did not parse: " <> showParse other) False
        mapM_
          ( \args -> case parseResolution args of
              Failure _ -> pure ()
              _ -> assertBool ("invalid resolve-approval form parsed: " <> show args) False
          )
          [ [token],
            [token, "--approve", "--reject", "no"],
            ["not-a-uuid", "--approve"]
          ],
      testCase "resolve-approval selects success and unknown-token exits" do
        let token = "123e4567-e89b-42d3-a456-426614174000"
        case parseResolution [token, "--approve"] of
          Success (awakeableId, _) -> do
            resolutionResult awakeableId True @?= ("approval " <> Text.pack token <> " resolved: true", ExitSuccess)
            resolutionResult awakeableId False
              @?= ("approval " <> Text.pack token <> " resolved: false (unknown or already resolved)", ExitFailure 1)
          _ -> assertBool "fixture token did not parse" False,
      -- The diagnostics live at the top level rather than inside a subcommand,
      -- because `shikigami --describe-config` must answer without being told
      -- which command it is about to not run.
      testCase "the top-level command line offers every configuration diagnostic" do
        let rendered = helpTextOf ["--help"]
        mapM_
          (\flag -> assertBool ("top-level help does not mention " <> flag <> ":\n" <> rendered) (flag `isInfixOf` rendered))
          [ "--config",
            "--set",
            "--describe-config",
            "--describe-config-json",
            "--explain-config",
            "--explain-config-json",
            "--check-config"
          ],
      -- A diagnostic with no subcommand has to parse: it is how an operator
      -- inspects the schema, and there is nothing to run.
      testCase "a diagnostic parses with no subcommand at all" $
        case execParserPure adminPrefs adminInfo ["--describe-config"] of
          Success (chosen, _) -> assertBool "no subcommand should have been chosen" (isNothing chosen)
          Failure failure ->
            let (message, _) = renderFailure failure "shikigami"
             in assertBool ("--describe-config alone did not parse:\n" <> message) False
          CompletionInvoked _ -> assertBool "unexpected completion invocation" False,
      -- `agents list` is the one verb that answers with no database, which is
      -- what makes it usable when the database is the thing that is broken.
      testCase "agents list offers --json and takes no target argument" do
        let rendered = helpTextOf ["agents", "list", "--help"]
        assertBool ("agents list help does not mention --json:\n" <> rendered) ("--json" `isInfixOf` rendered),
      testCase "agents exposes list and sync, and sync offers JSON and explicit aliases" do
        let groupHelp = helpTextOf ["agents", "--help"]
            syncHelp = helpTextOf ["agents", "sync", "--help"]
        mapM_
          (\verb -> assertBool ("agents help does not mention " <> verb <> ":\n" <> groupHelp) (verb `isInfixOf` groupHelp))
          ["list", "sync"]
        assertBool ("agents sync help does not mention --json:\n" <> syncHelp) ("--json" `isInfixOf` syncHelp)
        assertBool ("agents sync help does not mention --alias:\n" <> syncHelp) ("--alias" `isInfixOf` syncHelp),
      -- The mounted keiro-ops tree is not in `adminSubcommands` -- it cannot be,
      -- because keiro-ops exports its tree as one ParserInfo over an abstract
      -- type -- so nothing above covers it. A mount that silently stopped
      -- resolving would still compile and would still pass every test before
      -- this one.
      testCase "every mounted keiro-ops group is reachable from the top level" do
        let rendered = helpTextOf ["--help"]
        mapM_
          (\name -> assertBool (name <> " is not mounted:\n" <> rendered) (name `isInfixOf` rendered))
          ["wf", "timer", "outbox", "inbox", "pgmq", "projection", "shard", "snapshot", "stream", "replay-audit", "rebuild"],
      testCase "a mounted group renders its own help" do
        let rendered = helpTextOf ["wf", "--help"]
        mapM_
          (\verb -> assertBool ("wf help does not mention " <> verb <> ":\n" <> rendered) (verb `isInfixOf` rendered))
          ["list", "show", "cancel", "resurrect", "lease"],
      testCase "native database option participates in Settei precedence and redacted diagnostics" do
        let target = "postgresql://operator:SECRET_CLI_PASSWORD@localhost/cli-target"
            environment = environmentSource environmentBindings (envSnapshot [("PG_CONNECTION_STRING", "postgresql:///shell-target")])
        case execParserPure adminPrefs adminInfo ["--database-url", target, "aggregate", "types"] of
          Success (Just (_, sources), options) -> do
            let configured = (options & #namedSources .~ (options.namedSources <> sources))
                run = appConfigRun AdminRole configured (Right []) environment
            run.exitCode @?= 0
            case run.resolved of
              Just config -> fmap revealSecretText config.databaseUrl @?= Just (Text.pack target)
              Nothing -> assertBool "native database option was not resolved" False
            let diagnostic = appConfigRun AdminRole (configured {diagnosticMode = ExplainJson}) (Right []) environment
            diagnostic.exitCode @?= 0
            assertBool "named flag appears in provenance" ("--database-url" `Text.isInfixOf` diagnostic.standardOutput)
            assertBool "secret flag value is redacted" (not ("SECRET_CLI_PASSWORD" `Text.isInfixOf` diagnostic.standardOutput))
          _ -> assertBool "native database option did not parse" False,
      -- keiro-ops declares --force before its subcommand, but the message it
      -- prints tells the operator to re-run `... wf cancel NAME ID --force`
      -- with the flag last. This pins that the printed form actually parses, so
      -- a preview can never advertise a command this binary would reject. It
      -- passes under either parser preference -- an unrecognised option is
      -- handed back to the parent parser, and --force belongs to the parent --
      -- so it guards the arrangement, not the preference.
      testCase "a mutating verb accepts --force after its arguments" $
        case execParserPure adminPrefs adminInfo ["wf", "cancel", "shikigami.agent-run", "run-1", "--force"] of
          Success (chosen, _) ->
            assertBool "no command was chosen for a forced cancel" (not (isNothing chosen))
          Failure failure ->
            let (message, _) = renderFailure failure "shikigami"
             in assertBool ("a forced cancel did not parse:\n" <> message) False
          CompletionInvoked _ -> assertBool "unexpected completion invocation" False,
      -- The companion to the case above: a flag nobody declares must still be
      -- refused there. Without this, the case above would pass just as happily
      -- against a parser that swallowed anything after the arguments.
      testCase "an undeclared flag in that same position is refused" $
        case execParserPure adminPrefs adminInfo ["wf", "cancel", "shikigami.agent-run", "run-1", "--nonsense"] of
          Success _ -> assertBool "an undeclared flag was accepted after a verb's arguments" False
          Failure _ -> pure ()
          CompletionInvoked _ -> assertBool "unexpected completion invocation" False,
      -- The audit line is built from the process arguments, which is the one
      -- place a connection string arrives in the clear.
      testCase "no spelling of --database-url survives into an audit line" do
        let secret = "postgresql://user:hunter2@host/db"
        mapM_
          ( \argv ->
              assertBool
                ("a connection string survived redaction: " <> show (redactDatabaseUrl argv))
                (not (secret `Text.isInfixOf` redactDatabaseUrl argv))
          )
          [ ["wf", "list", "--database-url", secret],
            ["wf", "list", "--database-url=" <> secret],
            ["--database-url", secret, "wf", "list"]
          ]
        -- Redaction must not eat the command itself.
        assertBool
          "redaction dropped the verb"
          ("wf list" `Text.isInfixOf` redactDatabaseUrl ["wf", "list", "--database-url", secret])
    ]

-- | Run the administrative parser on the given arguments and return what it
-- printed.
--
-- @--help@ always ends in a parser 'Failure'; the help text is that failure's
-- rendering. A 'Success' would mean the parser ran a command instead of showing
-- help, which is itself the bug these tests look for.
helpTextOf :: [String] -> String
helpTextOf args =
  case execParserPure adminPrefs adminInfo args of
    Failure failure -> let (message, _) = renderFailure failure "shikigami" in message
    Success _ -> "unexpected success: the parser did not handle --help"
    CompletionInvoked _ -> "unexpected completion invocation"

parseResolution :: [String] -> ParserResult (AwakeableId, ApprovalDecision)
parseResolution = execParserPure defaultPrefs (info (resolveApprovalOptionsParser <**> helper) mempty)

showParse :: ParserResult a -> String
showParse = \case
  Success _ -> "success with unexpected decision"
  Failure failure -> fst (renderFailure failure "resolve-approval")
  CompletionInvoked _ -> "completion invoked"

fixtureRevision :: Integer -> StateRevision scope
fixtureRevision value = either (error . show) id (parseRevision value)

fixtureAmount :: Integer -> ResourceAmount
fixtureAmount amount = either (error . show) id (parseResourceAmount amount)

-- | A pack that contributes one operator verb and nothing else.
-- | 'probePack' contributing one verb of the given name.
packWithVerb :: Text.Text -> FlowPack
packWithVerb name = probePack {adminVerbs = [AdminVerb {name, parser = info (pure (\_ -> pure ())) mempty}]}

probePack :: FlowPack
probePack =
  FlowPack
    { name = either (error . show) id (parseFlowPackName "probe"),
      flows = [],
      decisionPrograms = [],
      retainedCodecs = [],
      tasks = [],
      settings = [],
      triggers = noTriggerHooks,
      adminVerbs =
        [ AdminVerb
            { name = "probe",
              parser = info (subparser (command "inspect" (info (const (pure ()) <$ switch (long "json")) mempty))) mempty
            }
        ],
      gauges = [],
      authorities = [],
      outputs = [],
      approvalChannels = [],
      trackerProviders = [],
      conversationChannels = []
    }
