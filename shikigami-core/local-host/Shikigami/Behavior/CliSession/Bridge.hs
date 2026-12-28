-- | The per-run bridge that turns a vendor CLI session into Baikai model
-- turns (plan 144).
--
-- A model turn for 'cliSessionApi' finds the session holding the tool calls
-- the context answers, delivers their results and waits; or, when no live
-- session holds them, starts one from the whole context. It then waits for
-- what the CLI does next:
--
-- * one or more MCP tool calls, gathered for a short window: the reply
--   carries one 'ToolCall' per call and stops for 'ToolUse';
-- * its final answer: the reply carries that text and stops;
-- * an exit, the turn's deadline, the output bound or an unconfined
--   session: the reply is an error and the session ends.
--
-- The executor then runs each call as an ordinary tool operation and the next
-- turn delivers the results. The CLI process lives across turns, in its own
-- process group, with a cleared environment, an empty working directory and
-- bounded retained output. Ending a session signals the whole group, so a
-- detached descendant cannot outlive it.
module Shikigami.Behavior.CliSession.Bridge
  ( BridgeSettings (..),
    Relay (..),
    defaultBridgeSettings,
    SessionId,
    SessionEvent (..),
    SessionEnd (..),
    renderSessionEnd,
    logSessionEvent,
    BridgeRefusal (..),
    renderBridgeRefusal,
    SessionBridge,
    withCliSessionBridge,
    openCliSessionBridge,
    bridgeVersion,
    cliSessionProvider,
    liveSessions,
  )
where

import Baikai.Content (AssistantContent (..), TextContent (..), ToolCall (..))
import Baikai.Context (Context (..))
import Baikai.Error (BaikaiError, invalidRequest, processError, providerError)
import Baikai.Evidence
  ( CallStatus (CallSucceeded),
    EndpointIdentity (..),
    ModelCallEvidence,
    Observed (Observed),
    TransportKind (TransportSubprocess),
    baseEvidence,
    commitmentDigest,
    configurationDigest,
    newCallId,
    noThinkingRequested,
  )
import Baikai.Evidence.Build (baikaiPackageVersion)
import Baikai.Message (Message (..), ToolResultPayload (..))
import Baikai.Model (Model)
import Baikai.Model qualified as Model
import Baikai.Options (Options)
import Baikai.Options qualified as Options
import Baikai.Provider.Registry (ApiProvider, apiProviderWith)
import Baikai.Response (Response, emptyResponse, errorResponse)
import Baikai.StopReason (StopReason (..))
import Baikai.Stream (liftCompleteToStream)
import Baikai.Tool (Tool)
import Baikai.Usage (Usage (..), zeroUsage)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (Async, async, cancel)
import Control.Concurrent.STM
import Control.Exception (IOException, SomeException, bracket, finally, mask_, try)
import Control.Lens ((&), (.~))
import Control.Monad (forM_, forever, unless, void, when)
import Data.Aeson (Value (..), object, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseMaybe)
import Data.ByteString qualified as ByteString
import Data.ByteString.Char8 qualified as Char8
import Data.Generics.Labels ()
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef, writeIORef)
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, addUTCTime, diffUTCTime, getCurrentTime)
import Data.Vector qualified as Vector
import Network.Socket (Family (AF_UNIX), SockAddr (SockAddrUnix), Socket, SocketType (Stream), accept, bind, close, defaultProtocol, getPeerCredential, listen, socket)
import Numeric (showHex)
import Numeric.Natural (Natural)
import Shikigami.Behavior.CliSession (CliSessionSpec (..), CliVendor (..), cliSessionApi, cliVendorText)
import Shikigami.Behavior.CliSession.Mcp
import Shikigami.Behavior.CliSession.Vendor
import Shikigami.Log qualified as Log
import System.Directory (createDirectory, createDirectoryIfMissing, doesFileExist, getHomeDirectory, listDirectory, removePathForcibly)
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, (</>))
import System.IO (Handle, IOMode (ReadMode), hClose, openBinaryFile)
import System.Posix.Files (createSymbolicLink, setFileMode)
import System.Posix.Process (getProcessID)
import System.Posix.Signals (nullSignal, sigKILL, sigTERM, signalProcess, signalProcessGroup)
import System.Posix.Types (ProcessID)
import System.Posix.User (getRealUserID)
import System.Process
import System.Timeout (timeout)

-- | The relay program a CLI runs as its MCP server, and its leading
-- arguments: @shikigami-local mcp-bridge@ in production.
data Relay = Relay
  { program :: !FilePath,
    arguments :: ![Text]
  }
  deriving stock (Eq, Show)

data BridgeSettings = BridgeSettings
  { -- | Session directories go under @<stateDirectory>/cli-sessions@.
    stateDirectory :: !FilePath,
    relay :: !Relay,
    -- | Arguments before the vendor's own; a test's fake CLI reads them.
    prefixArguments :: ![Text],
    -- | How long a turn waits for more calls after the first.
    gatherMilliseconds :: !Int,
    -- | A session with no turn waiting ends after this long.
    idleSeconds :: !Int,
    -- | No session lives longer.
    sessionSeconds :: !Int,
    -- | A session whose standard output exceeds this ends.
    retainedBytes :: !Int,
    emit :: !(SessionEvent -> IO ())
  }

defaultBridgeSettings :: FilePath -> Relay -> BridgeSettings
defaultBridgeSettings stateDirectory relay =
  BridgeSettings
    { stateDirectory,
      relay,
      prefixArguments = [],
      gatherMilliseconds = 150,
      idleSeconds = 900,
      sessionSeconds = 3600,
      retainedBytes = 4 * 1048576,
      emit = \_ -> pure ()
    }

type SessionId = Text

-- | What the bridge reports. None carries prompt, output or argument text.
data SessionEvent
  = -- | Session, vendor, vendor version, model.
    SessionStarted !SessionId !CliVendor !Text !(Maybe Text)
  | -- | A session started again from the transcript, and why.
    SessionRestarted !SessionId !Text
  | -- | A turn that yielded this many tool calls.
    TurnYielded !SessionId !Int
  | -- | How it ended and the standard-output bytes it produced.
    SessionEnded !SessionId !SessionEnd !Int
  deriving stock (Eq, Show)

data SessionEnd
  = Finished
  | Exited !Int
  | VendorFailed
  | DeadlinePassed
  | OutputExceeded
  | -- | The vendor offered a tool other than the bridge's, or used one.
    Unconfined
  | Idle
  | Released
  deriving stock (Eq, Show)

renderSessionEnd :: SessionEnd -> Text
renderSessionEnd = \case
  Finished -> "finished"
  Exited code -> "exited " <> Text.pack (show code)
  VendorFailed -> "vendor-failed"
  DeadlinePassed -> "deadline-passed"
  OutputExceeded -> "output-exceeded"
  Unconfined -> "unconfined"
  Idle -> "idle"
  Released -> "released"

logSessionEvent :: Log.Logger -> SessionEvent -> IO ()
logSessionEvent logger = \case
  SessionStarted session vendor version model -> Log.logInfo logger "behavior.cli_session.started" ["session" .= session, "vendor" .= cliVendorText vendor, "version" .= version, "model" .= model]
  SessionRestarted session reason -> Log.logInfo logger "behavior.cli_session.restarted" ["session" .= session, "reason" .= reason]
  TurnYielded session calls -> Log.logInfo logger "behavior.cli_session.turn" ["session" .= session, "calls" .= calls]
  SessionEnded session end bytes -> Log.logInfo logger "behavior.cli_session.ended" ["session" .= session, "reason" .= renderSessionEnd end, "bytes" .= bytes]

data BridgeRefusal
  = ExecutableUnavailable !FilePath
  | SocketPathTooLong !FilePath
  | CodexLoginMissing !FilePath
  deriving stock (Eq, Show)

renderBridgeRefusal :: BridgeRefusal -> Text
renderBridgeRefusal = \case
  ExecutableUnavailable path -> "cannot run " <> Text.pack path <> " --version; install the vendor CLI and log in"
  SocketPathTooLong path -> "the session socket path " <> Text.pack path <> " is too long; choose a shorter state directory"
  CodexLoginMissing path -> "no Codex login at " <> Text.pack path <> "; run: codex login"

data SessionBridge = SessionBridge
  { settings :: !BridgeSettings,
    spec :: !CliSessionSpec,
    root :: !FilePath,
    version :: !Text,
    codexAuth :: !FilePath,
    sessions :: !(TVar (Map.Map SessionId Session))
  }

data Session = Session
  { sessionId :: !SessionId,
    directory :: !FilePath,
    started :: !UTCTime,
    signals :: !(TQueue Signal),
    open :: !(TVar (Map.Map Text (TMVar CallAnswer))),
    said :: !(TVar [Text]),
    busy :: !(TVar Bool),
    lastActive :: !(TVar UTCTime),
    ended :: !(TVar (Maybe SessionEnd)),
    output :: !(IORef Int),
    process :: !ProcessHandle,
    group :: !(Maybe ProcessID),
    workers :: !(IORef [Async ()])
  }

data Signal
  = Arrived !Text !Text !Value
  | Said !Text
  | Concluded !Text !Usage
  | Stopped !SessionEnd

-- | Check the vendor CLI, run the action with a bridge, then end every
-- session it started.
withCliSessionBridge :: BridgeSettings -> CliSessionSpec -> (SessionBridge -> IO a) -> IO (Either BridgeRefusal a)
withCliSessionBridge settings spec action =
  bracket
    (openCliSessionBridge settings spec)
    (either (\_ -> pure ()) snd)
    (either (pure . Left) (fmap Right . action . fst))

-- | Check the vendor CLI and open a bridge, with the action that releases
-- it: it ends every live session and removes the bridge's directory. A
-- directory left by a process that died is removed, and its sessions'
-- process groups killed, at the next open.
openCliSessionBridge :: BridgeSettings -> CliSessionSpec -> IO (Either BridgeRefusal (SessionBridge, IO ()))
openCliSessionBridge settings spec = do
  let sessionsRoot = settings.stateDirectory </> "cli-sessions"
  createDirectoryIfMissing True sessionsRoot
  sweepAbandoned sessionsRoot
  self <- getProcessID
  tag <- randomHex 3
  -- Short names: a Unix socket path is at most 104 bytes on macOS.
  let root = sessionsRoot </> ("b" <> Text.unpack tag)
      longestSocket = root </> "s01234567" </> "mcp"
  codexAuth <- maybe ((</> ".codex") <$> getHomeDirectory) pure =<< lookupEnv "CODEX_HOME"
  version <- vendorVersion settings spec
  loginPresent <- case spec.vendor of
    Codex -> doesFileExist (codexAuth </> "auth.json")
    ClaudeCode -> pure True
  case () of
    _
      | length longestSocket > 100 -> pure (Left (SocketPathTooLong longestSocket))
      | Nothing <- version -> pure (Left (ExecutableUnavailable spec.executable))
      | not loginPresent -> pure (Left (CodexLoginMissing (codexAuth </> "auth.json")))
      | Just found <- version -> mask_ do
          createDirectory root
          setFileMode root 0o700
          writeFile (root </> "pid") (show self)
          sessions <- newTVarIO Map.empty
          let bridge = SessionBridge {settings, spec, root, version = found, codexAuth = codexAuth </> "auth.json", sessions}
          sweeping <- async (reaper bridge)
          let release = do
                cancel sweeping
                held <- readTVarIO sessions
                mapM_ (\session -> endSession bridge session Released) (Map.elems held)
                removePathForcibly root
          pure (Right (bridge, release))

-- | The vendor's version line, as the bridge found it at open.
bridgeVersion :: SessionBridge -> Text
bridgeVersion bridge = bridge.version

-- | The live sessions, for a test or a status line.
liveSessions :: SessionBridge -> IO [SessionId]
liveSessions bridge = Map.keys <$> readTVarIO bridge.sessions

-- | The Baikai provider for 'cliSessionApi'. Each @complete@ is one turn.
cliSessionProvider :: SessionBridge -> ApiProvider
cliSessionProvider bridge =
  apiProviderWith cliSessionApi (liftCompleteToStream (completeTurn bridge)) (completeTurn bridge)

completeTurn :: SessionBridge -> Model -> Context -> Options -> IO Response
completeTurn bridge model context options = do
  begun <- getCurrentTime
  case unhonored options of
    Just option -> failed begun (invalidRequest ("a CLI session cannot honor " <> option))
    Nothing -> do
      let results = trailingResults context
          answers = map (\payload -> (payload.toolCallId, CallAnswer (resultText payload) payload.isError)) results
      matched <- atomically (deliver answers)
      session <- case matched of
        Just session -> pure (Right session)
        Nothing -> startSession bridge context
      case session of
        Left problem -> failed begun problem
        Right live -> awaitTurn bridge live model options begun
  where
    failed begun problem = do
      now <- getCurrentTime
      pure (errorResponse model now (latency begun now) problem)
    -- Deliver to the session holding every answered call, if one does.
    deliver [] = pure Nothing
    deliver answers = do
      held <- readTVar bridge.sessions
      candidates <- traverse (\session -> (session,) <$> readTVar session.open) (Map.elems held)
      case find (\(_, open) -> all ((`Map.member` open) . fst) answers) candidates of
        Nothing -> pure Nothing
        Just (session, open) -> do
          forM_ answers \(callId, answer) -> forM_ (Map.lookup callId open) \slot -> putTMVar slot answer
          writeTVar session.open (foldr (Map.delete . fst) open answers)
          pure (Just session)

-- | Options a session cannot honor are refused, never dropped. The output
-- ceiling is not among them: the retained-output bound stands in for it.
unhonored :: Options -> Maybe Text
unhonored options
  | isJust (Options.responseFormat options) = Just "a response format"
  | isJust (Options.temperature options) = Just "a temperature"
  | isJust (Options.thinking options) = Just "a thinking level"
  | isJust (Options.topP options) = Just "top-p"
  | isJust (Options.seed options) = Just "a seed"
  | not (null (Options.stopSequences options)) = Just "stop sequences"
  | otherwise = Nothing

-- | The tool results after the context's last assistant message.
trailingResults :: Context -> [ToolResultPayload]
trailingResults context = reverse (go (reverse (Vector.toList context.messages)))
  where
    go = \case
      ToolResultMessage payload : rest -> payload : go rest
      _ -> []

startSession :: SessionBridge -> Context -> IO (Either BaikaiError Session)
startSession bridge context = do
  sessionId <- ("s" <>) <$> randomHex 4
  now <- getCurrentTime
  let directory = bridge.root </> Text.unpack sessionId
      paths =
        SessionPaths
          { directory,
            workDirectory = directory </> "work",
            socket = directory </> "mcp",
            relay = bridge.settings.relay.program,
            relayArguments = bridge.settings.relay.arguments,
            codexAuth = bridge.codexAuth,
            toolSeconds = bridge.settings.sessionSeconds
          }
      (instructions, prompt) = sessionPrompt context
      launch = renderLaunch bridge.spec bridge.settings.prefixArguments paths instructions prompt
      restarted = any isAssistant (Vector.toList context.messages)
  createDirectory directory
  setFileMode directory 0o700
  createDirectory paths.workDirectory
  forM_ launch.files \(name, bytes) -> ByteString.writeFile (directory </> name) bytes
  forM_ launch.links \(link, target) -> do
    createDirectoryIfMissing True (takeDirectory (directory </> link))
    createSymbolicLink target (directory </> link)
  listener <- socket AF_UNIX Stream defaultProtocol
  bind listener (SockAddrUnix paths.socket)
  listen listener 4
  ambient <- getEnvironment
  let inherited = [(name, value) | name <- map Text.unpack (baseEnvironment <> launch.inherit), Just value <- [lookup name ambient]]
      environment = inherited <> [(Text.unpack name, Text.unpack value) | (name, value) <- launch.environment]
      processSpec =
        (proc launch.program (map Text.unpack launch.arguments))
          { cwd = Just paths.workDirectory,
            env = Just environment,
            std_in = CreatePipe,
            std_out = CreatePipe,
            std_err = CreatePipe,
            create_group = True,
            close_fds = True
          }
  spawned <- try (createProcess processSpec)
  case spawned of
    Right (Just input, Just out, Just err, handle) -> do
      group <- getPid handle
      forM_ group \pid -> writeFile (directory </> "pgid") (show pid)
      signals <- newTQueueIO
      open <- newTVarIO Map.empty
      said <- newTVarIO []
      busy <- newTVarIO True
      lastActive <- newTVarIO now
      ended <- newTVarIO Nothing
      output <- newIORef 0
      workers <- newIORef []
      let session = Session {sessionId, directory, started = now, signals, open, said, busy, lastActive, ended, output, process = handle, group, workers}
      spawnedWorkers <-
        sequence
          [ async (feed input launch.input),
            async (acceptCalls (Vector.toList context.tools) session listener `finally` close listener),
            async (readOutput bridge session out handle),
            async (drain err)
          ]
      writeIORef workers spawnedWorkers
      atomically (modifyTVar' bridge.sessions (Map.insert sessionId session))
      bridge.settings.emit (SessionStarted sessionId bridge.spec.vendor bridge.version bridge.spec.model)
      when restarted (bridge.settings.emit (SessionRestarted sessionId "started from the transcript"))
      pure (Right session)
    Right _ -> do
      close listener
      removePathForcibly directory
      pure (Left (providerError "the CLI session's pipes are unavailable"))
    Left (_ :: IOException) -> do
      close listener
      removePathForcibly directory
      pure (Left (providerError ("cannot start " <> Text.pack launch.program)))
  where
    isAssistant = \case
      AssistantMessage _ -> True
      _ -> False
    feed handle bytes = void (try @IOException (ByteString.hPut handle bytes >> hClose handle))
    drain handle = do
      chunk <- try @IOException (ByteString.hGetSome handle 65536)
      case chunk of
        Right bytes | not (ByteString.null bytes) -> drain handle
        _ -> pure ()

-- | Accept the relay's connections from this user only and serve MCP on
-- each.
acceptCalls :: [Tool] -> Session -> Socket -> IO ()
acceptCalls tools session listener = do
  self <- getRealUserID
  forever do
    (connection, _) <- accept listener
    (_, peer, _) <- getPeerCredential connection
    if peer == Just (fromIntegral self)
      then void (async (serve connection `finally` close connection))
      else close connection
  where
    serve connection = do
      framed <- socketConnection 4194304 connection
      serveMcpConnection framed McpService {tools, call = register}
    register name arguments = do
      callId <- ("cli-" <>) <$> randomHex 8
      slot <- newEmptyTMVarIO
      atomically do
        modifyTVar' session.open (Map.insert callId slot)
        writeTQueue session.signals (Arrived callId name arguments)
      pure (atomically (readTMVar slot))

-- | Wait for what the session does next and answer the turn with it.
awaitTurn :: SessionBridge -> Session -> Model -> Options -> UTCTime -> IO Response
awaitTurn bridge session model options begun = do
  atomically (writeTVar session.busy True)
  let sessionEnd = addUTCTime (fromIntegral bridge.settings.sessionSeconds) session.started
      deadline = maybe sessionEnd (\ms -> min sessionEnd (addUTCTime (fromIntegral ms / 1000) begun)) (Options.timeoutMs options)
  response <- next deadline
  now <- getCurrentTime
  atomically do
    writeTVar session.busy False
    writeTVar session.lastActive now
  pure response
  where
    next deadline = do
      now <- getCurrentTime
      arrived <- timeout (max 0 (floor (realToFrac (diffUTCTime deadline now) * 1000000 :: Double))) (atomically (readTQueue session.signals))
      case arrived of
        Nothing -> end DeadlinePassed "the CLI session's turn deadline passed"
        Just (Said text) -> do
          atomically (modifyTVar' session.said (text :))
          next deadline
        Just (Arrived callId name arguments) -> do
          calls <- gather [(callId, name, arguments)]
          texts <- atomically (readTVar session.said <* writeTVar session.said [])
          bridge.settings.emit (TurnYielded session.sessionId (length calls))
          respond
            ToolUse
            ( map (AssistantText . TextContent) (reverse texts)
                <> [AssistantToolCall ToolCall {id_ = callId', name = name', arguments = arguments'} | (callId', name', arguments') <- calls]
            )
            zeroUsage
        Just (Concluded text usage) -> do
          atomically (writeTVar session.said [])
          endSession bridge session Finished
          respond Stop [AssistantText (TextContent text)] usage
        Just (Stopped reason) -> end reason ("the CLI session ended: " <> renderSessionEnd reason)
    end reason message = do
      endSession bridge session reason
      now <- getCurrentTime
      pure
        ( errorResponse model now (latency begun now) case reason of
            Exited code -> processError code message
            _ -> providerError message
        )
    -- More calls arriving within the window join this turn, in order.
    gather calls = do
      more <- timeout (bridge.settings.gatherMilliseconds * 1000) (atomically (readTQueue session.signals))
      case more of
        Just (Arrived callId name arguments) -> gather (calls <> [(callId, name, arguments)])
        Just (Said text) -> atomically (modifyTVar' session.said (text :)) >> gather calls
        Just other -> atomically (unGetTQueue session.signals other) >> pure calls
        Nothing -> pure calls
    respond stop blocks usage = do
      now <- getCurrentTime
      evidence <- responseEvidence bridge model options begun now session.sessionId
      pure
        ( emptyResponse
            & #message . #content .~ Vector.fromList blocks
            & #message . #stopReason .~ stop
            & #message . #usage .~ usage
            & #message . #timestamp .~ Just now
            & #model .~ model
            & #api .~ cliSessionApi
            & #provider .~ cliVendorText bridge.spec.vendor
            & #responseId .~ Just session.sessionId
            & #latencyMs .~ latency begun now
            & #evidence .~ evidence
        )

-- | Evidence, when the caller asked for it, in the shape the stub provider
-- builds: no thinking controls, a subprocess transport and the vendor's
-- version.
responseEvidence :: SessionBridge -> Model -> Options -> UTCTime -> UTCTime -> SessionId -> IO (Maybe ModelCallEvidence)
responseEvidence bridge model options begun now session = case Options.evidence options of
  Nothing -> pure Nothing
  Just request -> do
    callId <- newCallId
    let requestEnvelope = object ["provider" .= Model.provider model, "model" .= Model.modelId model, "session" .= session]
        terminal =
          baseEvidence
            request
            callId
            EndpointIdentity
              { provider = cliVendorText bridge.spec.vendor,
                api = "shikigami.cli-session/1",
                transport = TransportSubprocess,
                endpoint = Nothing,
                baikaiVersion = baikaiPackageVersion,
                implementationVersion = Just bridge.version
              }
            (Model.modelId model)
            noThinkingRequested
            begun
            now
            CallSucceeded
            (commitmentDigest requestEnvelope)
            (configurationDigest requestEnvelope)
            & #responseCommitment .~ Observed (commitmentDigest (object ["session" .= session]))
    pure (Just terminal)

-- | Read the vendor's event stream into signals, within the output bound;
-- at its end, report the exit.
readOutput :: SessionBridge -> Session -> Handle -> ProcessHandle -> IO ()
readOutput bridge session out handle = do
  pending <- newIORef ByteString.empty
  lastMessage <- newIORef ""
  let signal = atomically . writeTQueue session.signals
      loop = do
        chunk <- try @IOException (ByteString.hGetSome out 65536)
        case chunk of
          Right bytes | not (ByteString.null bytes) -> do
            total <- atomicModifyIORef' session.output (\seen -> (seen + ByteString.length bytes, seen + ByteString.length bytes))
            if total > bridge.settings.retainedBytes
              then signal (Stopped OutputExceeded)
              else do
                held <- readIORef pending
                let (complete, rest) = splitLines (held <> bytes)
                writeIORef pending rest
                stop <- or <$> traverse (event signal lastMessage) complete
                unless stop loop
          _ -> do
            code <- waitForProcess handle
            signal (Stopped (exitEnd code))
  loop
  where
    exitEnd = \case
      ExitSuccess -> Exited 0
      ExitFailure code -> Exited code
    splitLines bytes =
      let parts = Char8.split '\n' bytes
       in (filter (not . ByteString.null) (init parts), last parts)
    -- True when the session must stop reading.
    event signal lastMessage line = case Aeson.decodeStrict line of
      Nothing -> pure False
      Just value -> case bridge.spec.vendor of
        ClaudeCode -> claudeEvent signal value
        Codex -> codexEvent signal lastMessage value
    claudeEvent :: (Signal -> IO ()) -> Value -> IO Bool
    claudeEvent signal value = case field "type" value of
      Just "system"
        | field "subtype" value == Just "init",
          Just tools <- parseMaybe (Aeson.withObject "init" (.: "tools")) value,
          not (all (Text.isPrefixOf ("mcp__" <> mcpServerName <> "__")) (tools :: [Text])) ->
            signal (Stopped Unconfined) >> pure True
      Just "assistant" -> do
        forM_ (claudeTexts value) (signal . Said)
        pure False
      Just "result"
        | parseMaybe (Aeson.withObject "result" (.: "is_error")) value == Just False ->
            signal (Concluded (fromMaybe "" (field "result" value)) (claudeUsage value)) >> pure False
        | otherwise -> signal (Stopped VendorFailed) >> pure True
      _ -> pure False
    codexEvent :: (Signal -> IO ()) -> IORef Text -> Value -> IO Bool
    codexEvent signal lastMessage value = case field "type" value of
      Just kind | kind `elem` ["item.started", "item.completed"] -> case item value of
        Just ("agent_message", text) | kind == "item.completed" -> do
          writeIORef lastMessage text
          signal (Said text)
          pure False
        Just (itemKind, _)
          | itemKind `elem` ["command_execution", "file_change", "web_search"] -> signal (Stopped Unconfined) >> pure True
        _ -> pure False
      Just "turn.completed" -> do
        final <- readIORef lastMessage
        signal (Concluded final (codexUsage value))
        pure False
      Just "turn.failed" -> signal (Stopped VendorFailed) >> pure True
      _ -> pure False
    field :: Text -> Value -> Maybe Text
    field name = parseMaybe (Aeson.withObject "event" (.: fromText name))
    fromText = Key.fromText
    item :: Value -> Maybe (Text, Text)
    item = parseMaybe (Aeson.withObject "event" \o -> o .: "item" >>= Aeson.withObject "item" \i -> (,) <$> i .: "type" <*> (fromMaybe "" <$> i .:? "text"))
    claudeTexts value = fromMaybe [] do
      blocks <- parseMaybe (Aeson.withObject "assistant" \o -> o .: "message" >>= Aeson.withObject "message" (.: "content")) value
      pure [text | Object block <- blocks, KeyMap.lookup "type" block == Just (String "text"), Just (String text) <- [KeyMap.lookup "text" block]]
    count name usage = fromMaybe 0 (parseMaybe (Aeson.withObject "usage" (.: name)) usage) :: Natural
    usageOf key value = fromMaybe (Object KeyMap.empty) (parseMaybe (Aeson.withObject "event" (.: key)) value)
    claudeUsage value =
      let usage = usageOf "usage" value
       in tokens (count "input_tokens" usage) (count "output_tokens" usage) (count "cache_read_input_tokens" usage) (count "cache_creation_input_tokens" usage)
    codexUsage value =
      let usage = usageOf "usage" value
          cached = count "cached_input_tokens" usage
       in tokens (count "input_tokens" usage - min cached (count "input_tokens" usage)) (count "output_tokens" usage) cached 0
    tokens input output cacheRead cacheWrite =
      zeroUsage {inputTokens = input, outputTokens = output, cacheReadTokens = cacheRead, cacheWriteTokens = cacheWrite, totalTokens = input + output + cacheRead + cacheWrite}

-- | End a session once: signal its process group, then kill it, stop its
-- workers, remove its directory and report.
endSession :: SessionBridge -> Session -> SessionEnd -> IO ()
endSession bridge session reason = mask_ do
  first <- atomically do
    current <- readTVar session.ended
    case current of
      Just _ -> pure False
      Nothing -> do
        writeTVar session.ended (Just reason)
        modifyTVar' bridge.sessions (Map.delete session.sessionId)
        pure True
  when first do
    forM_ session.group \pid -> void (try @SomeException (signalProcessGroup sigTERM pid))
    _ <- timeout 5000000 (try @SomeException (waitForProcess session.process))
    forM_ session.group \pid -> void (try @SomeException (signalProcessGroup sigKILL pid))
    readIORef session.workers >>= mapM_ cancel
    removePathForcibly session.directory
    bytes <- readIORef session.output
    bridge.settings.emit (SessionEnded session.sessionId reason bytes)

-- | End sessions idle or past their lifetime.
reaper :: SessionBridge -> IO ()
reaper bridge = forever do
  threadDelay (max 200000 (min 30000000 (bridge.settings.idleSeconds * 500000)))
  now <- getCurrentTime
  held <- readTVarIO bridge.sessions
  forM_ (Map.elems held) \session -> do
    (busy, active) <- atomically ((,) <$> readTVar session.busy <*> readTVar session.lastActive)
    if diffUTCTime now session.started > fromIntegral bridge.settings.sessionSeconds
      then endSession bridge session DeadlinePassed
      else when (not busy && diffUTCTime now active > fromIntegral bridge.settings.idleSeconds) (endSession bridge session Idle)

-- | Remove the directories of bridges whose process is gone, killing the
-- process groups their sessions recorded.
sweepAbandoned :: FilePath -> IO ()
sweepAbandoned sessionsRoot = do
  entries <- listDirectory sessionsRoot
  forM_ entries \entry -> do
    let directory = sessionsRoot </> entry
    owner <- try @SomeException (read <$> readFile (directory </> "pid"))
    alive <- case owner of
      Right (pid :: Int) -> either (const False) (const True) <$> try @SomeException (signalProcess nullSignal (fromIntegral pid))
      Left _ -> pure False
    unless alive do
      sessionDirectories <- either (const []) id <$> try @SomeException (listDirectory directory)
      forM_ sessionDirectories \session -> do
        recorded <- try @SomeException (read <$> readFile (directory </> session </> "pgid"))
        forM_ (either (const Nothing) Just recorded) \(pgid :: Int) -> void (try @SomeException (signalProcessGroup sigKILL (fromIntegral pgid)))
      removePathForcibly directory

-- | The vendor's version line, or 'Nothing' when it cannot be run.
vendorVersion :: BridgeSettings -> CliSessionSpec -> IO (Maybe Text)
vendorVersion settings spec = do
  result <- timeout 15000000 (try @SomeException (readProcessWithExitCode spec.executable (map Text.unpack (settings.prefixArguments <> ["--version"])) ""))
  pure case result of
    Just (Right (ExitSuccess, out, _)) | not (null (words out)) -> Just (Text.take 128 (Text.strip (Text.pack out)))
    _ -> Nothing

randomHex :: Int -> IO Text
randomHex count = do
  bytes <- bracket (openBinaryFile "/dev/urandom" ReadMode) hClose (`ByteString.hGet` count)
  pure (Text.pack (concatMap (\byte -> let h = showHex byte "" in if length h == 1 then '0' : h else h) (ByteString.unpack bytes)))

latency :: UTCTime -> UTCTime -> Int
latency begun now = floor (diffUTCTime now begun * 1000)
