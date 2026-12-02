-- | The smallest MCP server a vendor CLI needs (plan 144), and the stdio
-- relay the CLI runs to reach it.
--
-- One connection carries newline-delimited JSON-RPC, as MCP's stdio
-- transport does. The server answers @initialize@, @ping@ and @tools/list@
-- at once. A @tools/call@ is registered, in arrival order, and answered only
-- when the service's wait returns: the bridge answers it when the executor
-- has run the tool. A @notifications/cancelled@ abandons that wait. Every
-- frame is bounded; a longer one closes the connection.
module Shikigami.Behavior.CliSession.Mcp
  ( Connection (..),
    socketConnection,
    CallAnswer (..),
    McpService (..),
    serveMcpConnection,
    runMcpRelay,
  )
where

import Baikai.Mcp.Protocol (IncomingMessage (..), RequestId, decodeMessage, encodeErrorResponse, encodeResultResponse, invalidParams, methodNotFound, rpcError)
import Baikai.Tool (Tool (..))
import Control.Concurrent.Async (Async, async, cancel, race_)
import Control.Concurrent.MVar (newMVar, withMVar)
import Control.Concurrent.STM (atomically, modifyTVar', newTVarIO, readTVarIO)
import Control.Exception (IOException, SomeException, finally, try)
import Control.Monad (unless)
import Data.Aeson (Object, Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Network.Socket (Family (AF_UNIX), SockAddr (SockAddrUnix), Socket, SocketType (Stream), close, connect, defaultProtocol, socket)
import Network.Socket.ByteString (recv, sendAll)
import System.Exit (ExitCode (..))
import System.IO (BufferMode (NoBuffering), hPutStrLn, hSetBinaryMode, hSetBuffering, stderr, stdin, stdout)

-- | One framed duplex connection.
data Connection = Connection
  { -- | The next frame without its newline; 'Nothing' at the end, on an
    -- error, or past the frame bound.
    receive :: !(IO (Maybe ByteString)),
    send :: !(ByteString -> IO ())
  }

-- | Newline framing over a socket, each frame at most @limit@ bytes. Sends
-- are serialized.
socketConnection :: Int -> Socket -> IO Connection
socketConnection limit sock = do
  buffer <- newIORef ByteString.empty
  lock <- newMVar ()
  let receive = do
        held <- readIORef buffer
        case ByteString.elemIndex 10 held of
          Just at -> do
            writeIORef buffer (ByteString.drop (at + 1) held)
            pure (Just (ByteString.take at held))
          Nothing
            | ByteString.length held > limit -> pure Nothing
            | otherwise ->
                try (recv sock 65536) >>= \case
                  Left (_ :: IOException) -> pure Nothing
                  Right chunk
                    | ByteString.null chunk -> pure Nothing
                    | otherwise -> writeIORef buffer (held <> chunk) >> receive
      send bytes = withMVar lock \_ -> sendAll sock (bytes <> "\n")
  pure Connection {receive, send}

data CallAnswer = CallAnswer
  { text :: !Text,
    isError :: !Bool
  }
  deriving stock (Eq, Show)

data McpService = McpService
  { tools :: ![Tool],
    -- | Register one call to a listed tool, in arrival order. The returned
    -- action waits for its answer.
    call :: !(Text -> Value -> IO (IO CallAnswer))
  }

-- | Serve one connection until it ends. Waiting calls are abandoned when it
-- does.
serveMcpConnection :: Connection -> McpService -> IO ()
serveMcpConnection connection service = do
  waiting <- newTVarIO (Map.empty :: Map.Map RequestId (Async ()))
  let loop =
        connection.receive >>= \case
          Nothing -> pure ()
          Just frame -> handle waiting frame >> loop
  loop `finally` (readTVarIO waiting >>= mapM_ cancel)
  where
    reply request result = connection.send (Lazy.toStrict (Aeson.encode (encodeResultResponse request result)))
    refuse request code message = connection.send (Lazy.toStrict (Aeson.encode (encodeErrorResponse request (rpcError code message))))
    handle waiting frame = case Aeson.decodeStrict frame of
      Nothing -> pure ()
      Just value -> case decodeMessage value of
        Left _ -> pure ()
        Right (IncomingRequest request method params) -> case method of
          "initialize" ->
            reply
              request
              ( KeyMap.fromList
                  [ ("protocolVersion", maybe (String "2025-06-18") id (KeyMap.lookup "protocolVersion" params)),
                    ("capabilities", object ["tools" .= object ["listChanged" .= False]]),
                    ("serverInfo", object ["name" .= ("shikigami" :: Text), "version" .= ("1" :: Text)])
                  ]
              )
          "ping" -> reply request KeyMap.empty
          "tools/list" -> reply request (KeyMap.singleton "tools" (toJSONList (map listed service.tools)))
          "tools/call" -> case (KeyMap.lookup "name" params, maybe (Object KeyMap.empty) id (KeyMap.lookup "arguments" params)) of
            (Just (String name), arguments)
              | any (\tool -> tool.name == name) service.tools -> do
                  wait <- service.call name arguments
                  answering <- async do
                    answer <- wait
                    reply request (answered answer)
                  atomically (modifyTVar' waiting (Map.insert request answering))
            _ -> refuse request invalidParams "unknown tool"
          _ -> refuse request methodNotFound "method not found"
        Right (IncomingNotification "notifications/cancelled" params) -> case KeyMap.lookup "requestId" params >>= resultOf . Aeson.fromJSON of
          Just request -> do
            held <- readTVarIO waiting
            mapM_ cancel (Map.lookup request held)
          Nothing -> pure ()
        Right _ -> pure ()
    resultOf = \case
      Aeson.Success value -> Just value
      Aeson.Error _ -> Nothing
    listed tool = object ["name" .= tool.name, "description" .= tool.description, "inputSchema" .= tool.parameters]
    toJSONList = Array . foldMap pure
    answered answer =
      KeyMap.fromList
        [ ("content", toJSONList [object ["type" .= ("text" :: Text), "text" .= answer.text]]),
          ("isError", Bool answer.isError)
        ] ::
        Object

-- | Copy standard input to the socket and the socket to standard output
-- until either side ends: the MCP server command a vendor CLI runs.
runMcpRelay :: FilePath -> IO ExitCode
runMcpRelay path = do
  sock <- socket AF_UNIX Stream defaultProtocol
  connected <- try (connect sock (SockAddrUnix path))
  case connected of
    Left (_ :: SomeException) -> do
      close sock
      hPutStrLn stderr "mcp-bridge: the session's socket is unavailable"
      pure (ExitFailure 1)
    Right () -> do
      hSetBinaryMode stdin True
      hSetBinaryMode stdout True
      hSetBuffering stdout NoBuffering
      let upstream = do
            chunk <- ByteString.hGetSome stdin 65536
            unless (ByteString.null chunk) (sendAll sock chunk >> upstream)
          downstream = do
            chunk <- recv sock 65536
            unless (ByteString.null chunk) (ByteString.hPut stdout chunk >> downstream)
      _ <- try @SomeException (race_ upstream downstream)
      close sock
      pure ExitSuccess
