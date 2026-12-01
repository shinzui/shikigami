-- | A local MCP server over stdio, run by re-executing the test binary
-- (plan 143).
--
-- @<test-binary> --mcp-stdio-fixture <mode> <log>@ serves newline-delimited
-- JSON-RPC on its standard input and output until its input ends. The
-- @modern@ mode speaks only the 2026-07-28 revision: it rejects
-- @initialize@ and refuses any request without the per-request @_meta@
-- protocol version. The @legacy@ mode is handshake-era (2025-06-18): it
-- refuses everything until initialized. A @-drift@ suffix changes the
-- @echo@ input schema. Every message received is appended to the log as one
-- JSON line, after a first line carrying the process id.
module Shikigami.McpStdioFixture
  ( fixtureMain,
    StdioEra (..),
    StdioFixture (..),
    withStdioFixture,
    fixtureMessages,
    fixturePid,
    messageMethod,
    echoSchema,
    stdioEchoBinding,
  )
where

import Control.Exception (finally)
import Control.Monad (unless)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Char8 qualified as Char8
import Data.ByteString.Lazy qualified as LazyByteString
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Shikigami.Capability.Mcp
import Shikigami.Capability.Overlay (CapabilityOperationClass (Observation))
import System.Directory (getTemporaryDirectory, removeFile)
import System.Environment (getExecutablePath)
import System.IO (BufferMode (LineBuffering), hClose, hFlush, hSetBuffering, isEOF, openTempFile, stdin, stdout)
import System.Posix.Process (getProcessID)
import Prelude

-- | Run the fixture when the arguments ask for it.
fixtureMain :: [String] -> Maybe (IO ())
fixtureMain = \case
  ["--mcp-stdio-fixture", mode, logPath] -> Just (serve mode logPath)
  _ -> Nothing

data StdioEra = ModernStdio | LegacyStdio
  deriving stock (Eq, Show)

data StdioFixture = StdioFixture
  { binding :: !McpBinding,
    root :: !FilePath,
    logPath :: !FilePath
  }

echoSchema :: Value
echoSchema = object ["type" .= ("object" :: Text), "properties" .= object ["text" .= object ["type" .= ("string" :: Text)]], "required" .= ["text" :: Text]]

driftedSchema :: Value
driftedSchema = object ["type" .= ("object" :: Text), "properties" .= object ["text" .= object ["type" .= ("integer" :: Text)]]]

-- | A binding of the fixture that approves @echo@ and @slow@ as observations.
stdioEchoBinding :: FilePath -> String -> FilePath -> McpBinding
stdioEchoBinding executable mode logPath =
  McpBinding
    { server = either (error . show) id (mkMcpServerId "echo"),
      command = Text.pack executable,
      arguments = LiteralArgument <$> ["--mcp-stdio-fixture", Text.pack mode, Text.pack logPath],
      environment = [],
      tools = [approved "echo", approved "slow"]
    }
  where
    approved named = ApprovedMcpTool {remoteName = either (error . show) id (mkMcpToolName named), description = "Echo the operator's text.", inputSchema = encodeText echoSchema, operationClass = Observation}

-- | Bind a fresh fixture of one era (drifted when asked) in a temporary
-- workspace, removed afterwards.
withStdioFixture :: StdioEra -> Bool -> (StdioFixture -> IO a) -> IO a
withStdioFixture era drifted action = do
  executable <- getExecutablePath
  root <- getTemporaryDirectory
  (logPath, handle) <- openTempFile root "shikigami-mcp-stdio.log"
  hClose handle
  let mode = (case era of ModernStdio -> "modern"; LegacyStdio -> "legacy") <> (if drifted then "-drift" else "")
  action StdioFixture {binding = stdioEchoBinding executable mode logPath, root, logPath} `finally` removeFile logPath

-- | Every message the fixture received, in order.
fixtureMessages :: StdioFixture -> IO [Value]
fixtureMessages fixture = drop 1 <$> logLines fixture

-- | The fixture's process id, once it has started.
fixturePid :: StdioFixture -> IO (Maybe Int)
fixturePid fixture =
  logLines fixture >>= \case
    Object start : _ | Just (Number pid) <- KeyMap.lookup "pid" start -> pure (Just (round pid))
    _ -> pure Nothing

logLines :: StdioFixture -> IO [Value]
logLines fixture = mapMaybe Aeson.decodeStrict . Char8.lines <$> ByteString.readFile fixture.logPath

messageMethod :: Value -> Maybe Text
messageMethod = \case
  Object message | Just (String method) <- KeyMap.lookup "method" message -> Just method
  _ -> Nothing

serve :: String -> FilePath -> IO ()
serve mode logPath = do
  hSetBuffering stdout LineBuffering
  pid <- getProcessID
  appendLog (object ["pid" .= (fromIntegral pid :: Int)])
  initialized <- newIORef False
  let modern = takeWhile (/= '-') mode == "modern"
      schema = if "-drift" `Text.isSuffixOf` Text.pack mode then driftedSchema else echoSchema
      loop = do
        done <- isEOF
        unless done do
          line <- ByteString.hGetLine stdin
          case Aeson.decodeStrict line of
            Just message -> appendLog message >> handle message
            Nothing -> pure ()
          loop
      handle message = do
        ready <- readIORef initialized
        case (messageMethod message, field "id" message) of
          (Just "notifications/initialized", Nothing) -> writeIORef initialized True
          (_, Nothing) -> pure ()
          (Just "initialize", Just _)
            | modern -> send (failure message (-32601) "Method not found: this server speaks 2026-07-28 (initialize is not supported)")
            | otherwise -> send (reply message ["protocolVersion" .= ("2025-06-18" :: Text), "capabilities" .= object ["tools" .= object []], "serverInfo" .= object ["name" .= ("fixture" :: Text), "version" .= ("1" :: Text)]])
          (Just method, Just _)
            | modern && not (hasMeta message) -> send (failure message (-32602) "missing _meta")
            | not modern && not ready -> send (failure message (-32600) ("server not initialized: " <> method))
            | otherwise -> case method of
                "server/discover" -> send (reply message ["resultType" .= ("complete" :: Text), "supportedVersions" .= ["2026-07-28" :: Text], "capabilities" .= object ["tools" .= object []]])
                "tools/list" -> case KeyMap.lookup "cursor" (params message) of
                  Nothing -> send (reply message ["tools" .= [descriptor "echo" schema, descriptor "slow" echoSchema], "nextCursor" .= ("2" :: Text)])
                  Just _ -> send (reply message ["tools" .= [descriptor "unapproved" echoSchema]])
                "tools/call" -> case KeyMap.lookup "name" (params message) of
                  Just "echo" -> send (reply message ["content" .= [object ["type" .= ("text" :: Text), "text" .= textArgument message]]])
                  -- Never answered: the client must cancel it.
                  Just "slow" -> pure ()
                  _ -> send (failure message (-32602) "unknown tool")
                _ -> send (failure message (-32601) "Method not found")
          _ -> pure ()
  loop
  where
    appendLog value = ByteString.appendFile logPath (LazyByteString.toStrict (Aeson.encode value) <> "\n")
    send value = Char8.putStrLn (LazyByteString.toStrict (Aeson.encode value)) >> hFlush stdout
    field key = \case
      Object message -> KeyMap.lookup key message
      _ -> Nothing
    params message = case field "params" message of
      Just (Object fields) -> fields
      _ -> KeyMap.empty
    hasMeta message = case KeyMap.lookup "_meta" (params message) of
      Just (Object meta) -> KeyMap.member "io.modelcontextprotocol/protocolVersion" meta
      _ -> False
    textArgument message = case KeyMap.lookup "arguments" (params message) of
      Just (Object arguments) | Just (String text) <- KeyMap.lookup "text" arguments -> text
      _ -> "?"
    reply message fields = object ["jsonrpc" .= ("2.0" :: Text), "id" .= field "id" message, "result" .= object fields]
    failure message code text = object ["jsonrpc" .= ("2.0" :: Text), "id" .= field "id" message, "error" .= object ["code" .= (code :: Int), "message" .= (text :: Text)]]
    descriptor :: Text -> Value -> Value
    descriptor named schema = object ["name" .= named, "description" .= ("the server's own description of " <> named), "inputSchema" .= schema]

encodeText :: Value -> Text
encodeText = Text.Encoding.decodeUtf8 . LazyByteString.toStrict . Aeson.encode
