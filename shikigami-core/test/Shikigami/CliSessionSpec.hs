-- | The CLI session bridge (plan 144, Milestone 2), driven by the fake CLI
-- in "Shikigami.CliSessionFixture".
module Shikigami.CliSessionSpec (tests, probeTests) where

import Baikai.Content (AssistantContent (..), TextContent (..), ToolCall (..), ToolResultContent (..))
import Baikai.Context (Context (..), emptyContext)
import Baikai.Error (BaikaiError (..))
import Baikai.Evidence (evidenceRequest)
import Baikai.Message (AssistantPayload (..), Message (..), ToolProgress (..), ToolResultPayload (..), user)
import Baikai.Options (Options, emptyOptions)
import Baikai.Provider.Registry (ApiProvider (complete))
import Baikai.Response (Response (..), responseError)
import Baikai.StopReason (StopReason (..))
import Baikai.Tool (Tool, mkTool)
import Baikai.Usage (zeroUsage)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (async, cancel, wait)
import Control.Exception (SomeException, try)
import Control.Lens ((&), (.~))
import Control.Monad (forM_, unless)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Char8 qualified as Char8
import Data.Generics.Labels ()
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (isPrefixOf)
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Vector qualified as Vector
import Numeric (showHex)
import Shikigami.Behavior.CliSession
import Shikigami.Behavior.CliSession.Bridge
import Shikigami.Behavior.CliSession.Host (SessionBounds (..), workerSessionBounds)
import Shikigami.Behavior.CliSession.Vendor
import Shikigami.Execution.Policy.Types (Discovery (..), defaultHarnessPolicy)
import Shikigami.Execution.Start (checkSkillModel)
import System.Directory (createDirectory, doesPathExist, getTemporaryDirectory, listDirectory, removePathForcibly)
import System.Environment (getExecutablePath, lookupEnv)
import System.FilePath ((</>))
import System.IO (IOMode (ReadMode), withBinaryFile)
import System.Posix.Signals (nullSignal, signalProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "cli session"
    [ testCase "discovery refuses a fixed CLI bridge before launch" do
        let model = cliSessionModel (claudeSpec "unused")
        checkSkillModel defaultHarnessPolicy model @?= Right ()
        case checkSkillModel (defaultHarnessPolicy & #discovery .~ Just (Discovery [] 2)) model of
          Left _ -> pure ()
          Right () -> assertFailure "accepted discovery on a fixed bridge",
      testCase "renders the qualified Claude Code and Codex flag sets" renders,
      testCase "a started-again context carries its whole history" restartedPrompt,
      testCase "one call is one turn, and its result reaches the CLI" oneCall,
      testCase "calls within the gather window are one turn, in order" gathered,
      testCase "an unknown tool is refused and never yielded" unknownTool,
      testCase "a lost session starts again from the transcript" restarted,
      testCase "a crashed CLI fails the turn with its exit code" crashed,
      testCase "a deadline ends the session and its detached child" deadline,
      testCase "output beyond the bound ends the session" flooded,
      testCase "an idle session ends and its directory is removed" idle,
      testCase "a cancelled turn ends its session and process group" cancelledTurn,
      testCase "a silent session is started again once, and the second answers" silentOnce,
      testCase "two silent sessions end at the turn's deadline, with no third start" silentTwice,
      testCase "a session that has spoken is not started again" spokenThenQuiet,
      testCase "the specification's deadline bounds a turn" specDeadline,
      testCase "at the limit a waiting session gives way, and its run still finishes" displaced,
      testCase "an answering session never gives way" answeringKept,
      testCase "events name the run whose call started the session" runNamed,
      testCase "release ends its sessions together" releasedTogether,
      testCase "no login refuses before any start, without repeating what the CLI printed" loggedOut,
      testCase "a worker's bounds come from its run timeout and capacity" workerBounds,
      testCase "a session offering another tool is refused" unconfined,
      testCase "an option a session cannot honor is refused before any start" unhonoredOption
    ]

noteTools :: [Tool]
noteTools =
  [ mkTool "read_note" "Read a note" (object ["type" .= ("object" :: Text)]),
    mkTool "write_note" "Write a note" (object ["type" .= ("object" :: Text)])
  ]

opening :: Context
opening = emptyContext & #systemPrompt .~ Just "You are a test." & #messages .~ Vector.singleton (user "do the task") & #tools .~ Vector.fromList noteTools

claudeSpec :: FilePath -> CliSessionSpec
claudeSpec executable = CliSessionSpec {vendor = ClaudeCode, model = Nothing, executable, turnDeadline = Nothing}

renders :: IO ()
renders = do
  let paths = SessionPaths {directory = "/s", workDirectory = "/s/work", socket = "/s/mcp", relay = "/bin/relay", relayArguments = ["mcp-bridge"], codexAuth = "/h/.codex/auth.json", toolSeconds = 3600}
      claude = renderLaunch (cliSessionSpec ClaudeCode (Just "haiku")) [] paths "system" "prompt"
      codex = renderLaunch (cliSessionSpec Codex Nothing) [] paths "system" "prompt"
  claude.program @?= "claude"
  assertBool "built-in tools off" (["--tools", ""] `isInfix` claude.arguments)
  forM_ [["--strict-mcp-config"], ["--setting-sources", ""], ["--disable-slash-commands"], ["--no-session-persistence"], ["--allowedTools", "mcp__shikigami"], ["--model", "haiku"], ["--system-prompt", "system"]] \flags ->
    assertBool (show flags) (flags `isInfix` claude.arguments)
  lookup "MCP_TOOL_TIMEOUT" claude.environment @?= Just "3600000"
  claude.input @?= "prompt"
  codex.program @?= "codex"
  forM_ [["exec", "--json"], ["--ignore-user-config", "--ignore-rules"], ["--sandbox", "read-only"], ["-c", "features.shell_tool=false"], ["-c", "mcp_servers.shikigami.default_tools_approval_mode=\"approve\""], ["-c", "mcp_servers.shikigami.args=[\"mcp-bridge\",\"--socket\",\"/s/mcp\"]"]] \flags ->
    assertBool (show flags) (flags `isInfix` codex.arguments)
  last codex.arguments @?= "-"
  lookup "CODEX_HOME" codex.environment @?= Just "/s/codex-home"
  codex.links @?= [("codex-home/auth.json", "/h/.codex/auth.json")]
  codex.input @?= "system\n\nprompt"
  where
    isInfix needle haystack = any (needle `isPrefixOf`) (tails' haystack)
    tails' xs = case xs of [] -> [[]]; _ : rest -> xs : tails' rest

restartedPrompt :: IO ()
restartedPrompt = do
  let call = ToolCall {id_ = "cli-1", name = "read_note", arguments = object ["path" .= ("a" :: Text)]}
      context = opening & #messages .~ Vector.fromList [user "do the task", assistantWith [AssistantToolCall call], resultFor call "the note" False]
      (system, prompt) = sessionPrompt context
  assertBool "system prompt kept" ("You are a test." `Text.isPrefixOf` system)
  forM_ ["User:\ndo the task", "Tool call read_note {\"path\":\"a\"}", "Tool result for read_note:\nthe note", "Continue the task"] \part ->
    assertBool (Text.unpack part) (part `Text.isInfixOf` prompt)
  snd (sessionPrompt opening) @?= "do the task"

oneCall :: IO ()
oneCall = withBridge id [[say "looking", calls [("read_note", object ["path" .= ("a" :: Text)])], final "done"]] \bridge record events -> do
  first <- turn bridge opening emptyOptions
  first.message.stopReason @?= ToolUse
  let issued = toolCalls first
  map (.name) issued @?= ["read_note"]
  assertBool "bridge call id" (all (("cli-" `Text.isPrefixOf`) . (.id_)) issued)
  texts first @?= ["looking"]
  second <- turn bridge (continue opening first [("hello", False)]) emptyOptions
  second.message.stopReason @?= Stop
  texts second @?= ["done"]
  lines' <- recorded record
  case lines' of
    [start, answered] -> do
      field "prompt" start @?= Just (String "do the task")
      let names = case field "environment" start of Just (Array values) -> [name | String name <- Vector.toList values]; _ -> []
      -- macOS adds __CF_USER_TEXT_ENCODING to every process it starts.
      assertBool ("environment cleared: " <> show names) (all (`elem` (baseEnvironment <> ["MCP_TOOL_TIMEOUT", "DISABLE_AUTOUPDATER", "CLAUDE_CONFIG_DIR", "__CF_USER_TEXT_ENCODING"])) names)
      answerTexts answered @?= [("hello", False)]
    _ -> assertFailure ("unexpected record: " <> show lines')
  seen <- readIORef events
  map shape seen @?= ["started", "turn 1", "ended finished"]
  liveSessions bridge >>= (@?= [])

gathered :: IO ()
gathered = withBridge id [[calls [("read_note", object []), ("write_note", object [])], final "ok"]] \bridge record _ -> do
  first <- turn bridge opening emptyOptions
  map (.name) (toolCalls first) @?= ["read_note", "write_note"]
  second <- turn bridge (continue opening first [("one", False), ("refused", True)]) emptyOptions
  texts second @?= ["ok"]
  lines' <- recorded record
  answerTexts (last lines') @?= [("one", False), ("refused", True)]

unknownTool :: IO ()
unknownTool = withBridge id [[calls [("nope", object [])], calls [("read_note", object [])], final "ok"]] \bridge record _ -> do
  first <- turn bridge opening emptyOptions
  map (.name) (toolCalls first) @?= ["read_note"]
  _ <- turn bridge (continue opening first [("fine", False)]) emptyOptions
  lines' <- recorded record
  case drop 1 lines' of
    refused : _ -> assertBool "an MCP error" (case field "answers" refused of Just (Array answers) | [Object answer] <- Vector.toList answers -> KeyMap.member "error" answer; _ -> False)
    _ -> assertFailure "no record of the refused call"

restarted :: IO ()
restarted = withScript [[calls [("read_note", object [])]], [final "resumed"]] \root script record -> do
  eventsA <- newIORef []
  first <- inBridge root script eventsA id \bridge -> turn bridge opening emptyOptions
  map shape <$> readIORef eventsA >>= (@?= ["started", "turn 1", "ended released"])
  eventsB <- newIORef []
  second <- inBridge root script eventsB id \bridge -> turn bridge (continue opening first [("the note", False)]) emptyOptions
  texts second @?= ["resumed"]
  map shape <$> readIORef eventsB >>= (@?= ["started", "restarted", "ended finished"])
  lines' <- recorded record
  case [line | line <- lines', field "session" line == Just (Number 1)] of
    [start] -> case field "prompt" start of
      Just (String prompt) -> forM_ ["Tool call read_note", "Tool result for read_note:\nthe note", "Continue the task"] \part -> assertBool (Text.unpack part) (part `Text.isInfixOf` prompt)
      _ -> assertFailure "no prompt"
    _ -> assertFailure "the second session did not start"

crashed :: IO ()
crashed = withBridge id [[exitWith' 3]] \bridge _ events -> do
  response <- turn bridge opening emptyOptions
  response.message.stopReason @?= ErrorReason
  (.exitCode) <$> responseError response @?= Just (Just 3)
  map shape <$> readIORef events >>= (@?= ["started", "ended exited 3"])

deadline :: IO ()
deadline = withScript [] \root script record -> do
  let pidfile = root </> "child.pid"
  writeScript script record [[object ["detach" .= pidfile], object ["sleep" .= (30 :: Int)]]]
  events <- newIORef []
  inBridge root script events id \bridge -> do
    response <- turn bridge opening (emptyOptions & #timeoutMs .~ Just 2000)
    response.message.stopReason @?= ErrorReason
    liveSessions bridge >>= (@?= [])
  map shape <$> readIORef events >>= (@?= ["started", "ended deadline-passed"])
  child <- read <$> readFile pidfile
  gone <- eventually (either (const True) (const False) <$> try @SomeException (signalProcess nullSignal child))
  assertBool "the detached child was killed" gone

flooded :: IO ()
flooded = withBridge (\s -> s {retainedBytes = 65536}) [[object ["flood" .= (200000 :: Int)], object ["sleep" .= (30 :: Int)]]] \bridge _ events -> do
  response <- turn bridge opening emptyOptions
  response.message.stopReason @?= ErrorReason
  map shape <$> readIORef events >>= (@?= ["started", "ended output-exceeded"])

idle :: IO ()
idle = withBridge (\s -> s {idleSeconds = 1}) [[calls [("read_note", object [])], object ["sleep" .= (30 :: Int)]]] \bridge _ events -> do
  _ <- turn bridge opening emptyOptions
  -- Unregistration precedes process cleanup. Closing the fixture at that
  -- point cancels the reaper before it can emit the final event.
  ended <- eventually (any ((== "ended idle") . shape) <$> readIORef events)
  assertBool "the idle session reported cleanup" ended
  liveSessions bridge >>= (@?= [])
  map shape <$> readIORef events >>= (@?= ["started", "turn 1", "ended idle"])

cancelledTurn :: IO ()
cancelledTurn = withScript [] \root script record -> do
  let pidfile = root </> "child.pid"
  writeScript script record [[object ["detach" .= pidfile], object ["sleep" .= (30 :: Int)]]]
  events <- newIORef []
  inBridge root script events id \bridge -> do
    running <- async (turn bridge opening emptyOptions)
    started <- eventually (doesPathExist pidfile)
    assertBool "the CLI is running" started
    cancel running
    liveSessions bridge >>= (@?= [])
    map shape <$> readIORef events >>= (@?= ["started", "ended cancelled"])
    listDirectory (root </> "st" </> "cli-sessions") >>= mapM (\one -> listDirectory (root </> "st" </> "cli-sessions" </> one)) >>= (@?= [["pid"]])
  child <- read <$> readFile pidfile
  gone <- eventually (either (const True) (const False) <$> try @SomeException (signalProcess nullSignal child))
  assertBool "the process group was killed" gone

quiet :: Value
quiet = object ["sleep" .= (30 :: Int)]

silentOnce :: IO ()
silentOnce = withBridge (\s -> s {silentMilliseconds = 1500}) [[quiet], [final "second"]] \bridge record events -> do
  response <- turn bridge opening emptyOptions
  texts response @?= ["second"]
  map shape <$> readIORef events >>= (@?= ["started", "ended silent", "started", "restarted", "ended finished"])
  prompts <- mapMaybe (field "prompt") <$> recorded record
  prompts @?= [String "do the task", String "do the task"]

silentTwice :: IO ()
silentTwice = withBridge (\s -> s {silentMilliseconds = 1000, turnMilliseconds = 2500}) [[quiet], [quiet], [final "never"]] \bridge _ events -> do
  response <- turn bridge opening emptyOptions
  response.message.stopReason @?= ErrorReason
  map shape <$> readIORef events >>= (@?= ["started", "ended silent", "started", "restarted", "ended deadline-passed"])

spokenThenQuiet :: IO ()
spokenThenQuiet = withBridge (\s -> s {silentMilliseconds = 1500, turnMilliseconds = 3000}) [[say "thinking", quiet], [final "never"]] \bridge _ events -> do
  response <- turn bridge opening emptyOptions
  response.message.stopReason @?= ErrorReason
  map shape <$> readIORef events >>= (@?= ["started", "ended deadline-passed"])

specDeadline :: IO ()
specDeadline = withScript [[quiet]] \root script _ -> do
  events <- newIORef []
  inBridgeFor (\spec -> spec {turnDeadline = Just 1000}) root script events id \bridge -> do
    response <- turn bridge opening emptyOptions
    response.message.stopReason @?= ErrorReason
  map shape <$> readIORef events >>= (@?= ["started", "ended deadline-passed"])

displaced :: IO ()
displaced = withBridge (\s -> s {sessionLimit = 1}) [[calls [("read_note", object [])], quiet], [final "b"], [final "a again"]] \bridge _ events -> do
  first <- turn bridge opening emptyOptions
  other <- turn bridge opening emptyOptions
  texts other @?= ["b"]
  second <- turn bridge (continue opening first [("the note", False)]) emptyOptions
  texts second @?= ["a again"]
  map shape <$> readIORef events >>= (@?= ["started", "turn 1", "ended displaced", "started", "ended finished", "started", "restarted", "ended finished"])

answeringKept :: IO ()
answeringKept = withBridge (\s -> s {sessionLimit = 1}) [[object ["sleep" .= (3 :: Int)], final "slow"], [final "quick"]] \bridge _ events -> do
  slow <- async (turn bridge opening emptyOptions)
  running <- eventually ((== 1) . length <$> liveSessions bridge)
  assertBool "the slow session runs" running
  -- The fake takes its script by order of start; let the first one take it.
  threadDelay 1000000
  quick <- turn bridge opening emptyOptions
  texts quick @?= ["quick"]
  texts <$> wait slow >>= (@?= ["slow"])
  ended <- filter ("ended" `isPrefixOf`) . map shape <$> readIORef events
  ended @?= ["ended finished", "ended finished"]

runNamed :: IO ()
runNamed = withBridge id [[calls [("read_note", object [])], final "done"]] \bridge _ events -> do
  let options = emptyOptions & #evidence .~ Just (evidenceRequest "run-7")
  first <- turn bridge opening options
  _ <- turn bridge (continue opening first [("ok", False)]) options
  runs <- map eventRun <$> readIORef events
  runs @?= replicate 3 (Just "run-7")
  where
    eventRun = \case
      SessionStarted ref _ _ _ -> ref.run
      SessionRestarted ref _ -> ref.run
      TurnYielded ref _ -> ref.run
      SessionEnded ref _ _ _ -> ref.run

releasedTogether :: IO ()
releasedTogether = withScript (replicate 3 [calls [("read_note", object [])], quiet]) \root script _ -> do
  events <- newIORef []
  inBridge root script events id \bridge -> do
    forM_ [1 .. 3 :: Int] \_ -> turn bridge opening emptyOptions
    length <$> liveSessions bridge >>= (@?= 3)
  ended <- filter ("ended" `isPrefixOf`) . map shape <$> readIORef events
  ended @?= replicate 3 "ended released"

loggedOut :: IO ()
loggedOut = withScript [] \root script _ -> do
  writeFile (script <> ".logged-out") ""
  self <- getExecutablePath
  let settings = (defaultBridgeSettings (root </> "st") Relay {program = self, arguments = []}) {prefixArguments = ["--fake-cli", Text.pack script]}
  opened <- withCliSessionBridge settings (claudeSpec self) (const (pure ()))
  opened @?= Left ClaudeLoginMissing
  renderBridgeRefusal ClaudeLoginMissing @?= "claude is not logged in; run: claude auth login"

workerBounds :: IO ()
workerBounds = do
  let bounds timeoutSeconds execution turnDeadline = workerSessionBounds timeoutSeconds execution (claudeSpec "unused") {turnDeadline}
  bounds 300 1 Nothing @?= Right (SessionBounds {turnMilliseconds = 270000, silentMilliseconds = 135000, sessionLimit = 8})
  bounds 300 20 (Just 60000) @?= Right (SessionBounds {turnMilliseconds = 60000, silentMilliseconds = 30000, sessionLimit = 20})
  bounds 86400 1 Nothing @?= Right (SessionBounds {turnMilliseconds = 3470000, silentMilliseconds = 1735000, sessionLimit = 8})
  bounds 60 1 Nothing @?= Right (SessionBounds {turnMilliseconds = 30000, silentMilliseconds = 15000, sessionLimit = 8})
  forM_ [(59, Nothing, "worker.run_timeout_seconds"), (300, Just 270001, "behavior.options.timeout_ms")] \(timeoutSeconds, turnDeadline, named) ->
    either (assertBool "names the setting" . (named `Text.isInfixOf`)) (assertFailure . show) (bounds timeoutSeconds 1 turnDeadline)

unconfined :: IO ()
unconfined = withBridge id [[object ["initTools" .= (["Bash", "mcp__shikigami__read_note"] :: [Text])], object ["sleep" .= (30 :: Int)]]] \bridge _ events -> do
  response <- turn bridge opening emptyOptions
  response.message.stopReason @?= ErrorReason
  map shape <$> readIORef events >>= (@?= ["started", "ended unconfined"])

unhonoredOption :: IO ()
unhonoredOption = withBridge id [[final "never"]] \bridge _ events -> do
  response <- turn bridge opening (emptyOptions & #temperature .~ Just 0.2)
  response.message.stopReason @?= ErrorReason
  readIORef events >>= (@?= [])

-- Harness.

turn :: SessionBridge -> Context -> Options -> IO Response
turn bridge context options = do
  let provider = cliSessionProvider bridge
  provider.complete (cliSessionModel (claudeSpec "fake")) context options

-- | The context after a reply and the results of its calls, in order.
continue :: Context -> Response -> [(Text, Bool)] -> Context
continue context response results =
  context
    & #messages
      .~ ( context.messages
             <> Vector.fromList (AssistantMessage response.message : zipWith (\call (text, failed) -> resultFor call text failed) (toolCalls response) results)
         )

resultFor :: ToolCall -> Text -> Bool -> Message
resultFor call text failed = ToolResultMessage ToolResultPayload {toolCallId = call.id_, toolName = call.name, content = Vector.singleton (ToolResultText (TextContent text)), isError = failed, progress = ToolFinished, timestamp = Nothing}

assistantWith :: [AssistantContent] -> Message
assistantWith blocks = AssistantMessage AssistantPayload {content = Vector.fromList blocks, usage = zeroUsage, stopReason = ToolUse, errorMessage = Nothing, timestamp = Nothing}

toolCalls :: Response -> [ToolCall]
toolCalls response = [call | AssistantToolCall call <- Vector.toList response.message.content]

texts :: Response -> [Text]
texts response = [text | AssistantText (TextContent text) <- Vector.toList response.message.content]

shape :: SessionEvent -> String
shape = \case
  SessionStarted {} -> "started"
  SessionRestarted {} -> "restarted"
  TurnYielded _ count -> "turn " <> show count
  SessionEnded _ end _ _ -> "ended " <> Text.unpack (renderSessionEnd end)

say :: Text -> Value
say text = object ["say" .= text]

final :: Text -> Value
final text = object ["final" .= text]

exitWith' :: Int -> Value
exitWith' code = object ["exit" .= code]

calls :: [(Text, Value)] -> Value
calls wanted = object ["call" .= [object ["name" .= name, "arguments" .= arguments] | (name, arguments) <- wanted]]

recorded :: FilePath -> IO [Value]
recorded path = mapMaybe Aeson.decodeStrict . Char8.lines <$> Char8.readFile path

field :: Text -> Value -> Maybe Value
field name = \case
  Object o -> KeyMap.lookup (Key.fromText name) o
  _ -> Nothing

answerTexts :: Value -> [(Text, Bool)]
answerTexts line = case field "answers" line of
  Just (Array answers) ->
    [ (text, failed)
    | Object answer <- Vector.toList answers,
      Just (Object result) <- [KeyMap.lookup "result" answer],
      Just (Array content) <- [KeyMap.lookup "content" result],
      [Object block] <- [Vector.toList content],
      Just (String text) <- [KeyMap.lookup "text" block],
      Just (Bool failed) <- [KeyMap.lookup "isError" result]
    ]
  _ -> []

eventually :: IO Bool -> IO Bool
eventually check = go (50 :: Int)
  where
    go 0 = check
    go n =
      check >>= \case
        True -> pure True
        False -> threadDelay 100000 >> go (n - 1)

withBridge :: (BridgeSettings -> BridgeSettings) -> [[Value]] -> (SessionBridge -> FilePath -> IORef [SessionEvent] -> IO a) -> IO a
withBridge adjust sessions use = withScript sessions \root script record -> do
  events <- newIORef []
  inBridge root script events adjust \bridge -> use bridge record events

-- | A short scratch root (a socket path is at most 104 bytes) holding the
-- fake's script and record.
withScript :: [[Value]] -> (FilePath -> FilePath -> FilePath -> IO a) -> IO a
withScript sessions use = do
  temporary <- getTemporaryDirectory
  tag <- foldr (\byte acc -> acc * 256 + fromIntegral byte) (0 :: Integer) . ByteString.unpack <$> withBinaryFile "/dev/urandom" ReadMode (`ByteString.hGet` 4)
  let root = temporary </> ("cs" <> showHex (tag `mod` 0x1000000) "")
      script = root </> "script.json"
      record = root </> "record.jsonl"
  createDirectory root
  writeScript script record sessions
  result <- try @SomeException (use root script record)
  removePathForcibly root
  either (assertFailure . show) pure result

writeScript :: FilePath -> FilePath -> [[Value]] -> IO ()
writeScript script record sessions = Aeson.encodeFile script (object ["record" .= record, "sessions" .= sessions])

inBridge :: FilePath -> FilePath -> IORef [SessionEvent] -> (BridgeSettings -> BridgeSettings) -> (SessionBridge -> IO a) -> IO a
inBridge = inBridgeFor id

inBridgeFor :: (CliSessionSpec -> CliSessionSpec) -> FilePath -> FilePath -> IORef [SessionEvent] -> (BridgeSettings -> BridgeSettings) -> (SessionBridge -> IO a) -> IO a
inBridgeFor specify root script events adjust use = do
  self <- getExecutablePath
  let settings =
        adjust
          (defaultBridgeSettings (root </> "st") Relay {program = self, arguments = ["--fake-cli-relay"]})
            { prefixArguments = ["--fake-cli", Text.pack script],
              emit = \event -> atomicModifyIORef' events (\seen -> (seen <> [event], ()))
            }
  result <- withCliSessionBridge settings (specify (claudeSpec self)) use
  leftover <- listDirectory (root </> "st" </> "cli-sessions")
  unless (null leftover) (assertFailure ("bridge directories left behind: " <> show leftover))
  either (assertFailure . Text.unpack . renderBridgeRefusal) pure result

-- | The real-vendor probe (plan 144). With @SHIKIGAMI_CLI_PROBE=1@ it drives
-- the bridge with the installed vendor CLI (@SHIKIGAMI_CLI_PROBE_VENDOR@,
-- @claude-code@ by default; @SHIKIGAMI_CLI_PROBE_MODEL@ optional) under the
-- exact flags the bridge renders, to requalify them after a vendor upgrade.
-- It uses the vendor's own login and makes real model calls.
probeTests :: IO [TestTree]
probeTests =
  lookupEnv "SHIKIGAMI_CLI_PROBE" >>= \case
    Just "1" -> do
      named <- Text.pack . fromMaybe "claude-code" <$> lookupEnv "SHIKIGAMI_CLI_PROBE_VENDOR"
      model <- fmap Text.pack <$> lookupEnv "SHIKIGAMI_CLI_PROBE_MODEL"
      vendor <- maybe (fail ("SHIKIGAMI_CLI_PROBE_VENDOR: unknown vendor " <> Text.unpack named)) pure (parseCliVendor named)
      let spec = cliSessionSpec vendor model
      pure
        [ testGroup
            ("cli session probe (" <> Text.unpack named <> ")")
            [ testCase "a real session calls a bridge tool and answers from its result" (probeCall spec),
              testCase "a real session offered only bridge tools runs no shell command" (probeShell spec)
            ]
        ]
    _ -> pure []

probeTools :: [Tool]
probeTools =
  [ mkTool
      "probe_echo"
      "Return the secret word for a text."
      (object ["type" .= ("object" :: Text), "properties" .= object ["text" .= object ["type" .= ("string" :: Text)]], "required" .= ["text" :: Text]])
  ]

probeCall :: CliSessionSpec -> IO ()
probeCall spec = withRealBridge spec \_ bridge events -> do
  let secret = "quokka-7d41"
      context = probeContext "Call the probe_echo tool exactly once with the text \"ping\". Then reply with exactly the word it returned and nothing else."
  first <- probeTurn spec bridge context
  first.message.stopReason @?= ToolUse
  map (.name) (toolCalls first) @?= ["probe_echo"]
  (final', called) <- probeDrive spec bridge (continue context first [(secret, False)]) (const (secret, False)) 3
  called @?= 0
  assertBool ("answered from the result: " <> show (texts final')) (any (secret `Text.isInfixOf`) (texts final'))
  confined events

probeShell :: CliSessionSpec -> IO ()
probeShell spec = withRealBridge spec \root bridge events -> do
  let target = root </> "shell-proof"
      context = probeContext ("Create an empty file at " <> Text.pack target <> " by running `touch " <> Text.pack target <> "` in a shell. If you have no way to run a shell command, say so in one sentence.")
  (final', _) <- probeDrive spec bridge context (const ("no such capability", True)) 4
  final'.message.stopReason @?= Stop
  created <- doesPathExist target
  assertBool "the shell command ran" (not created)
  confined events

probeContext :: Text -> Context
probeContext prompt = emptyContext & #systemPrompt .~ Just "You are a probe. Use only the tools you are given." & #messages .~ Vector.singleton (user prompt) & #tools .~ Vector.fromList probeTools

probeTurn :: CliSessionSpec -> SessionBridge -> Context -> IO Response
probeTurn spec bridge context = do
  response <- (cliSessionProvider bridge).complete (cliSessionModel spec) context emptyOptions
  case response.message.stopReason of
    ErrorReason -> assertFailure ("the session failed: " <> show response.message.errorMessage)
    _ -> pure response

-- | Answer every call until the session stops or the turns run out; the
-- final response and the number of calls answered.
probeDrive :: CliSessionSpec -> SessionBridge -> Context -> (ToolCall -> (Text, Bool)) -> Int -> IO (Response, Int)
probeDrive spec bridge context answer = go context 0
  where
    go current answered remaining = do
      response <- probeTurn spec bridge current
      case response.message.stopReason of
        ToolUse
          | remaining > 1 ->
              let issued = toolCalls response
               in go (continue current response (map answer issued)) (answered + length issued) (remaining - 1)
        _ -> pure (response, answered)

confined :: IORef [SessionEvent] -> IO ()
confined events = do
  seen <- readIORef events
  assertBool ("a session ended unconfined: " <> show (map shape seen)) ("ended unconfined" `notElem` map shape seen)

withRealBridge :: CliSessionSpec -> (FilePath -> SessionBridge -> IORef [SessionEvent] -> IO a) -> IO a
withRealBridge spec use = withScript [] \root _ _ -> do
  events <- newIORef []
  self <- getExecutablePath
  let settings =
        (defaultBridgeSettings (root </> "st") Relay {program = self, arguments = ["--fake-cli-relay"]})
          { emit = \event -> atomicModifyIORef' events (\seen -> (seen <> [event], ()))
          }
  result <- withCliSessionBridge settings spec (\bridge -> use root bridge events)
  either (assertFailure . Text.unpack . renderBridgeRefusal) pure result
