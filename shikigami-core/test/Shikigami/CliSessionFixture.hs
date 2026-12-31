-- | A fake vendor CLI for the session bridge tests (plan 144), run by
-- re-executing the test binary.
--
-- @<test-binary> --fake-cli <script> <vendor arguments…>@ behaves like
-- Claude Code under the bridge's flags: it reads its prompt on standard
-- input, starts the MCP server its @--mcp-config@ names, lists the tools,
-- prints a stream-json @init@ event naming them, then follows its script.
-- @<test-binary> --fake-cli <script> --version@ prints a version line, and
-- @… auth status@ succeeds unless a @.logged-out@ file sits beside the
-- script, and
-- @<test-binary> --fake-cli-relay --socket <path>@ is the bridge's relay.
--
-- The script is JSON: @{"record": path, "sessions": [[step…]…]}@. Each
-- start of the fake takes the next session's steps (a counter file sits
-- beside the script) and appends one JSON line to the record: its prompt,
-- arguments, environment names and working directory. A step is one of
-- @{"say": text}@, @{"call": [{"name": …, "arguments": …}…]}@ (sends every
-- call, waits for every answer, records them), @{"final": text}@,
-- @{"exit": code}@, @{"sleep": seconds}@, @{"flood": bytes}@,
-- @{"detach": pidfile}@ (starts a @sleep@ in its own process group's
-- shadow) and @{"initTools": [names]}@ (the tools its @init@ event names).
module Shikigami.CliSessionFixture
  ( cliSessionFixtureMain,
  )
where

import Control.Concurrent (threadDelay)
import Control.Monad (forM, forM_, when)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Char8 qualified as Char8
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Vector qualified as Vector
import Shikigami.Behavior.CliSession.Mcp (runMcpRelay)
import System.Directory (doesFileExist, getCurrentDirectory)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..), exitWith)
import System.IO
import System.Process

cliSessionFixtureMain :: [String] -> Maybe (IO ())
cliSessionFixtureMain = \case
  ["--fake-cli-relay", "--socket", path] -> Just (runMcpRelay path >>= exitWith)
  ("--fake-cli" : _ : ["--version"]) -> Just (putStrLn "fake-cli 1.0")
  ("--fake-cli" : script : ["auth", "status"]) -> Just do
    putStrLn "someone@example.com"
    refused <- doesFileExist (script <> ".logged-out")
    exitWith (if refused then ExitFailure 1 else ExitSuccess)
  ("--fake-cli" : script : arguments) -> Just (fakeSession script arguments)
  _ -> Nothing

fakeSession :: FilePath -> [String] -> IO ()
fakeSession scriptPath arguments = do
  hSetBuffering stdout LineBuffering
  prompt <- Text.Encoding.decodeUtf8 <$> ByteString.getContents
  script <- either (fail . ("fake-cli script: " <>)) pure =<< Aeson.eitherDecodeFileStrict scriptPath
  let counterPath = scriptPath <> ".count"
  counted <- doesFileExist counterPath
  index <- if counted then read <$> readFile' counterPath else pure (0 :: Int)
  writeFile counterPath (show (index + 1))
  let sessions = arrayAt "sessions" script
      steps = case drop index sessions of
        Array current : _ -> Vector.toList current
        _ -> []
      record = case KeyMap.lookup "record" script of
        Just (String path) -> Text.unpack path
        _ -> "/dev/null"
  environment <- getEnvironment
  directory <- getCurrentDirectory
  appendLine record (object ["session" .= index, "prompt" .= prompt, "arguments" .= arguments, "environment" .= map fst environment, "directory" .= directory])
  (command, commandArguments) <- serverCommand arguments
  (Just toServer, Just fromServer, _, _) <- createProcess (proc command commandArguments) {std_in = CreatePipe, std_out = CreatePipe}
  hSetBuffering toServer LineBuffering
  nextId <- newIORef (1 :: Int)
  let request method params = do
        rid <- readIORef nextId
        modifyIORef' nextId (+ 1)
        sendTo toServer (object ["jsonrpc" .= ("2.0" :: Text), "id" .= rid, "method" .= (method :: Text), "params" .= params])
        pure rid
      awaitAll wanted = go Map.empty
        where
          go seen
            | all (`Map.member` seen) wanted = pure seen
            | otherwise = do
                line <- Char8.hGetLine fromServer
                case Aeson.decodeStrict line of
                  Just (Object message) | Just (Number rid) <- KeyMap.lookup "id" message -> go (Map.insert (round rid :: Int) (Object message) seen)
                  _ -> go seen
  initialized <- request "initialize" (object ["protocolVersion" .= ("2025-06-18" :: Text), "capabilities" .= object [], "clientInfo" .= object ["name" .= ("fake-cli" :: Text), "version" .= ("1" :: Text)]])
  _ <- awaitAll [initialized]
  sendTo toServer (object ["jsonrpc" .= ("2.0" :: Text), "method" .= ("notifications/initialized" :: Text)])
  listing <- request "tools/list" (object [])
  listed <- awaitAll [listing]
  let names = case Map.lookup listing listed of
        Just (Object message) | Just (Object result) <- KeyMap.lookup "result" message, Just (Array tools) <- KeyMap.lookup "tools" result -> [name | Object tool <- Vector.toList tools, Just (String name) <- [KeyMap.lookup "name" tool]]
        _ -> []
      initTools = case steps of
        Object step : _ | Just (Array tools) <- KeyMap.lookup "initTools" step -> [name | String name <- Vector.toList tools]
        _ -> map ("mcp__shikigami__" <>) names
  emit (object ["type" .= ("system" :: Text), "subtype" .= ("init" :: Text), "tools" .= initTools])
  forM_ steps \case
    Object step
      | Just (String text) <- KeyMap.lookup "say" step ->
          emit (object ["type" .= ("assistant" :: Text), "message" .= object ["content" .= [object ["type" .= ("text" :: Text), "text" .= text]]]])
      | Just (Array calls) <- KeyMap.lookup "call" step -> do
          ids <- forM (Vector.toList calls) \case
            Object call -> request "tools/call" (object ["name" .= fromMaybe Null (KeyMap.lookup "name" call), "arguments" .= fromMaybe (object []) (KeyMap.lookup "arguments" call)])
            _ -> request "tools/call" (object [])
          answers <- awaitAll ids
          appendLine record (object ["answers" .= map (\rid -> fromMaybe Null (Map.lookup rid answers)) ids])
      | Just (String text) <- KeyMap.lookup "final" step -> do
          emit (object ["type" .= ("result" :: Text), "subtype" .= ("success" :: Text), "is_error" .= False, "result" .= text, "usage" .= object ["input_tokens" .= (10 :: Int), "output_tokens" .= (5 :: Int)]])
          exitWith ExitSuccess
      | Just (Number code) <- KeyMap.lookup "exit" step -> exitWith (if code == 0 then ExitSuccess else ExitFailure (round code))
      | Just (Number seconds) <- KeyMap.lookup "sleep" step -> threadDelay (round (seconds * 1000000))
      | Just (Number bytes) <- KeyMap.lookup "flood" step -> do
          let line = Char8.replicate 1023 'x'
          forM_ [1 .. (round bytes `div` 1024 + 1) :: Int] \_ -> Char8.putStrLn line
      | Just (String pidfile) <- KeyMap.lookup "detach" step -> do
          (_, _, _, child) <- createProcess (proc "sleep" ["600"]) {std_in = NoStream, std_out = NoStream, std_err = NoStream}
          pid <- getPid child
          writeFile (Text.unpack pidfile) (maybe "" show pid)
    _ -> pure ()
  where
    emit value = Char8.putStrLn (Lazy.toStrict (Aeson.encode value)) >> hFlush stdout
    sendTo handle value = Char8.hPutStrLn handle (Lazy.toStrict (Aeson.encode value)) >> hFlush handle
    appendLine path value = when (path /= "/dev/null") (Char8.appendFile path (Lazy.toStrict (Aeson.encode value) <> "\n"))
    arrayAt key o = case KeyMap.lookup key o of
      Just (Array values) -> Vector.toList values
      _ -> []

-- | The @shikigami@ server's command from the @--mcp-config@ file.
serverCommand :: [String] -> IO (FilePath, [String])
serverCommand arguments = case dropWhile (/= "--mcp-config") arguments of
  _ : path : _ -> do
    config <- either fail pure =<< Aeson.eitherDecodeFileStrict path
    case config of
      Object root
        | Just (Object servers) <- KeyMap.lookup "mcpServers" root,
          Just (Object server) <- KeyMap.lookup "shikigami" servers,
          Just (String command) <- KeyMap.lookup "command" server,
          Just (Array values) <- KeyMap.lookup "args" server ->
            pure (Text.unpack command, [Text.unpack value | String value <- Vector.toList values])
      _ -> fail "fake-cli: the MCP config names no shikigami server"
  _ -> fail "fake-cli: no --mcp-config"
