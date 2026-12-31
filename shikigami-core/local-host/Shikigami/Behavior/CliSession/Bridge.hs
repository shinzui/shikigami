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
--
-- One bridge may serve many runs at once (plan 183). A turn finds its session
-- by the call ids it answers, so runs never share one. A turn that is
-- cancelled ends its session, a session that stays silent is started again
-- once, and live sessions have a limit.
module Shikigami.Behavior.CliSession.Bridge
  ( BridgeSettings (..),
    Relay (..),
    defaultBridgeSettings,
    SessionId,
    SessionRef (..),
    SessionEvent (..),
    SessionEnd (..),
    renderSessionEnd,
    sessionEndLabel,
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
    EvidenceRequest (runId),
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
import Control.Concurrent.Async (Async, async, asyncWithUnmask, cancel, mapConcurrently_)
import Control.Concurrent.STM
import Control.Exception (IOException, SomeException, bracket, finally, mask, mask_, onException, try)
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
import Data.List (find, sortOn)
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
    -- | The longest one turn may take, over both of its starts. The call's
    -- own @timeoutMs@ and the specification's deadline apply when shorter.
    turnMilliseconds :: !Int,
    -- | A session that has sent nothing in a turn for this long is ended,
    -- and the turn starts once more from its context.
    silentMilliseconds :: !Int,
    -- | Live sessions at once. A start beyond it ends the session that has
    -- waited longest for a tool result; one that is answering is never ended.
    sessionLimit :: !Int,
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
      turnMilliseconds = 3600000,
      silentMilliseconds = 3600000,
      sessionLimit = 8,
      retainedBytes = 4 * 1048576,
      emit = \_ -> pure ()
    }

type SessionId = Text

-- | A session and the run whose call started it, as that call named it in
-- its evidence request.
data SessionRef = SessionRef
  { session :: !SessionId,
    run :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

-- | What the bridge reports. None carries prompt, output or argument text.
data SessionEvent
  = -- | Session, vendor, vendor version, model.
    SessionStarted !SessionRef !CliVendor !Text !(Maybe Text)
  | -- | A session started again from the transcript, and why.
    SessionRestarted !SessionRef !Text
  | -- | A turn that yielded this many tool calls.
    TurnYielded !SessionRef !Int
  | -- | How it ended, the standard-output bytes it produced and its age in
    -- seconds.
    SessionEnded !SessionRef !SessionEnd !Int !Int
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
  | -- | Its turn was cancelled from outside.
    Cancelled
  | -- | It sent nothing for the silent bound.
    Silent
  | -- | Another session needed its place.
    Displaced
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
  Cancelled -> "cancelled"
  Silent -> "silent"
  Displaced -> "displaced"

-- | 'renderSessionEnd' without the exit code: a closed set of words, for a
-- metric's label.
sessionEndLabel :: SessionEnd -> Text
sessionEndLabel = \case
  Exited _ -> "exited"
  end -> renderSessionEnd end

logSessionEvent :: Log.Logger -> SessionEvent -> IO ()
logSessionEvent logger = \case
  SessionStarted ref vendor version model -> Log.logInfo logger "behavior.cli_session.started" (identity ref <> ["vendor" .= cliVendorText vendor, "version" .= version, "model" .= model])
  SessionRestarted ref reason -> Log.logInfo logger "behavior.cli_session.restarted" (identity ref <> ["reason" .= reason])
  TurnYielded ref calls -> Log.logInfo logger "behavior.cli_session.turn" (identity ref <> ["calls" .= calls])
  SessionEnded ref end bytes age -> Log.logInfo logger "behavior.cli_session.ended" (identity ref <> ["reason" .= renderSessionEnd end, "bytes" .= bytes, "seconds" .= age])
  where
    identity ref = ["session" .= ref.session, "run_id" .= ref.run]

data BridgeRefusal
  = ExecutableUnavailable !FilePath
  | SocketPathTooLong !FilePath
  | CodexLoginMissing !FilePath
  | ClaudeLoginMissing
  deriving stock (Eq, Show)

renderBridgeRefusal :: BridgeRefusal -> Text
renderBridgeRefusal = \case
  ExecutableUnavailable path -> "cannot run " <> Text.pack path <> " --version; install the vendor CLI and log in"
  SocketPathTooLong path -> "the session socket path " <> Text.pack path <> " is too long; choose a shorter state directory"
  ClaudeLoginMissing -> "claude is not logged in; run: claude auth login"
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
  { ref :: !SessionRef,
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
    ClaudeCode -> maybe (pure True) (const (claudeLoggedIn settings spec)) version
  case () of
    _
      | length longestSocket > 100 -> pure (Left (SocketPathTooLong longestSocket))
      | Nothing <- version -> pure (Left (ExecutableUnavailable spec.executable))
      | not loginPresent ->
          pure . Left $ case spec.vendor of
            Codex -> CodexLoginMissing (codexAuth </> "auth.json")
            ClaudeCode -> ClaudeLoginMissing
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
                mapConcurrently_ (\session -> endSession bridge session Released) (Map.elems held)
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
      -- Masked from the moment a session is this turn's: whatever stops the
      -- turn, a cancellation included, ends the session it was waiting for.
      mask \restore -> do
        let await live = restore (awaitTurn bridge live model options begun deadline (Just silentAt)) `onException` endSession bridge live Cancelled
            again =
              start (Just "the session was silent") >>= \case
                Left problem -> failed begun problem
                Right live -> finished =<< (restore (awaitTurn bridge live model options begun deadline Nothing) `onException` endSession bridge live Cancelled)
            finished = maybe (failed begun (providerError "the CLI session was silent")) pure
        matched <- atomically (deliver answers)
        session <- maybe (start Nothing) (pure . Right) matched
        case session of
          Left problem -> failed begun problem
          Right live -> await live >>= maybe again pure
      where
        start = startSession bridge context options
        limit = minimum (bridge.settings.turnMilliseconds : maybe [] pure bridge.spec.turnDeadline <> maybe [] pure (Options.timeoutMs options))
        deadline = after limit
        silentAt = after bridge.settings.silentMilliseconds
        after milliseconds = addUTCTime (fromIntegral milliseconds / 1000) begun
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
          writeTVar session.busy True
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

-- | Start a session from the whole context. The reason, when given, is why an
-- earlier one was given up. Runs masked, so that a cancelled start leaves
-- no process outside the bridge's map.
startSession :: SessionBridge -> Context -> Options -> Maybe Text -> IO (Either BaikaiError Session)
startSession bridge context options again = do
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
      ref = SessionRef {session = sessionId, run = (.runId) <$> Options.evidence options}
      restarted = case again of
        Just _ -> again
        Nothing -> if any isAssistant (Vector.toList context.messages) then Just "started from the transcript" else Nothing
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
  inherited <- inheritedEnvironment launch.inherit
  let environment = inherited <> [(Text.unpack name, Text.unpack value) | (name, value) <- launch.environment]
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
      let session = Session {ref, directory, started = now, signals, open, said, busy, lastActive, ended, output, process = handle, group, workers}
      spawnedWorkers <-
        sequence
          [ worker (feed input launch.input),
            worker (acceptCalls (Vector.toList context.tools) session listener `finally` close listener),
            worker (readOutput bridge session out handle),
            worker (drain err)
          ]
      writeIORef workers spawnedWorkers
      displaced <- atomically (admit session)
      ( do
          mapM_ (\other -> tearDown bridge other Displaced) displaced
          bridge.settings.emit (SessionStarted ref bridge.spec.vendor bridge.version bridge.spec.model)
          forM_ restarted (bridge.settings.emit . SessionRestarted ref)
        )
        `onException` endSession bridge session Cancelled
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
    worker action = asyncWithUnmask \unmask -> unmask action
    -- Take a place, ending as many waiting sessions as the limit asks for.
    -- Choosing and claiming them is one transaction, so two starts never
    -- choose the same one and no turn can be delivered to it meanwhile.
    admit session = do
      held <- readTVar bridge.sessions
      waiting <- filterWaiting (Map.elems held)
      let excess = Map.size held + 1 - bridge.settings.sessionLimit
          chosen = take excess (map snd (sortOn fst waiting))
      forM_ chosen \other -> claimEnd bridge other Displaced
      modifyTVar' bridge.sessions (Map.insert session.ref.session session)
      pure chosen
    filterWaiting held = do
      seen <- traverse (\other -> (,,other) <$> readTVar other.busy <*> readTVar other.lastActive) held
      pure [(active, other) | (False, active, other) <- seen]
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

-- | Wait for what the session does next and answer the turn with it. Given a
-- time by which the session must have sent something, 'Nothing' means that it
-- had not, and that it was ended.
awaitTurn :: SessionBridge -> Session -> Model -> Options -> UTCTime -> UTCTime -> Maybe UTCTime -> IO (Maybe Response)
awaitTurn bridge session model options begun turnEnd silentAt = do
  let sessionEnd = addUTCTime (fromIntegral bridge.settings.sessionSeconds) session.started
      deadline = min sessionEnd turnEnd
  response <- case silentAt of
    Just bound
      | bound < deadline ->
          arrival bound >>= \case
            Nothing -> Nothing <$ endSession bridge session Silent
            Just signal -> Just <$> handle deadline signal
    _ -> Just <$> next deadline
  now <- getCurrentTime
  atomically do
    writeTVar session.busy False
    writeTVar session.lastActive now
  pure response
  where
    arrival bound = do
      now <- getCurrentTime
      timeout (max 0 (floor (realToFrac (diffUTCTime bound now) * 1000000 :: Double))) (atomically (readTQueue session.signals))
    next deadline = arrival deadline >>= maybe (end DeadlinePassed "the CLI session's turn deadline passed") (handle deadline)
    handle deadline = \case
      Said text -> do
        atomically (modifyTVar' session.said (text :))
        next deadline
      Arrived callId name arguments -> do
        calls <- gather [(callId, name, arguments)]
        texts <- atomically (readTVar session.said <* writeTVar session.said [])
        bridge.settings.emit (TurnYielded session.ref (length calls))
        respond
          ToolUse
          ( map (AssistantText . TextContent) (reverse texts)
              <> [AssistantToolCall ToolCall {id_ = callId', name = name', arguments = arguments'} | (callId', name', arguments') <- calls]
          )
          zeroUsage
      Concluded text usage -> do
        atomically (writeTVar session.said [])
        endSession bridge session Finished
        respond Stop [AssistantText (TextContent text)] usage
      Stopped reason -> end reason ("the CLI session ended: " <> renderSessionEnd reason)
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
      evidence <- responseEvidence bridge model options begun now session.ref.session
      pure
        ( emptyResponse
            & #message . #content .~ Vector.fromList blocks
            & #message . #stopReason .~ stop
            & #message . #usage .~ usage
            & #message . #timestamp .~ Just now
            & #model .~ model
            & #api .~ cliSessionApi
            & #provider .~ cliVendorText bridge.spec.vendor
            & #responseId .~ Just session.ref.session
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
  first <- atomically (claimEnd bridge session reason)
  when first (tearDown bridge session reason)

-- | Take a session out of the bridge. 'True' for the one caller that must
-- then tear it down.
claimEnd :: SessionBridge -> Session -> SessionEnd -> STM Bool
claimEnd bridge session reason =
  readTVar session.ended >>= \case
    Just _ -> pure False
    Nothing -> do
      writeTVar session.ended (Just reason)
      modifyTVar' bridge.sessions (Map.delete session.ref.session)
      pure True

tearDown :: SessionBridge -> Session -> SessionEnd -> IO ()
tearDown bridge session reason = do
  forM_ session.group \pid -> void (try @SomeException (signalProcessGroup sigTERM pid))
  _ <- timeout 5000000 (try @SomeException (waitForProcess session.process))
  forM_ session.group \pid -> void (try @SomeException (signalProcessGroup sigKILL pid))
  readIORef session.workers >>= mapM_ cancel
  removePathForcibly session.directory
  bytes <- readIORef session.output
  now <- getCurrentTime
  bridge.settings.emit (SessionEnded session.ref reason bytes (floor (diffUTCTime now session.started)))

-- | End sessions idle or past their lifetime.
reaper :: SessionBridge -> IO ()
reaper bridge = forever do
  threadDelay (max 200000 (min 30000000 (bridge.settings.idleSeconds * 500000)))
  now <- getCurrentTime
  held <- readTVarIO bridge.sessions
  forM_ (Map.elems held) \session -> do
    -- Checking and claiming is one transaction, so a turn that arrives
    -- meanwhile either keeps its session or starts another.
    mask_ do
      claimed <- atomically do
        busy <- readTVar session.busy
        active <- readTVar session.lastActive
        let reason
              | diffUTCTime now session.started > fromIntegral bridge.settings.sessionSeconds = Just DeadlinePassed
              | not busy && diffUTCTime now active > fromIntegral bridge.settings.idleSeconds = Just Idle
              | otherwise = Nothing
        case reason of
          Nothing -> pure Nothing
          Just end -> (\first -> if first then Just end else Nothing) <$> claimEnd bridge session end
      forM_ claimed (tearDown bridge session)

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

-- | Whether Claude Code has a login, asked with the environment a session
-- gets. What it prints can name an account, so it is dropped.
claudeLoggedIn :: BridgeSettings -> CliSessionSpec -> IO Bool
claudeLoggedIn settings spec = do
  environment <- inheritedEnvironment claudeInherits
  result <- timeout 15000000 (try @SomeException (readCreateProcessWithExitCode (proc spec.executable (map Text.unpack (settings.prefixArguments <> ["auth", "status"]))) {env = Just environment} ""))
  pure case result of
    Just (Right (ExitSuccess, _, _)) -> True
    _ -> False

inheritedEnvironment :: [Text] -> IO [(String, String)]
inheritedEnvironment extra = do
  ambient <- getEnvironment
  pure [(name, value) | name <- map Text.unpack (baseEnvironment <> extra), Just value <- [lookup name ambient]]

randomHex :: Int -> IO Text
randomHex count = do
  bytes <- bracket (openBinaryFile "/dev/urandom" ReadMode) hClose (`ByteString.hGet` count)
  pure (Text.pack (concatMap (\byte -> let h = showHex byte "" in if length h == 1 then '0' : h else h) (ByteString.unpack bytes)))

latency :: UTCTime -> UTCTime -> Int
latency begun now = floor (diffUTCTime now begun * 1000)
