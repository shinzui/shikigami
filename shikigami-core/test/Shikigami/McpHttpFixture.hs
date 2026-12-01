-- | A loopback MCP server speaking the 2026-07-28 Streamable HTTP revision,
-- for exercising remote MCP bindings (plan 142).
--
-- It answers @server/discover@, serves @tools/list@ in the pages it is given
-- (the cursor of page @n@ is @page-n@), and answers @tools/call@ through a
-- scripted handler. Every request is recorded with its method, tool name,
-- cursor, arguments and @Authorization@ header. When a bearer token is
-- required, a request without it is refused with 401.
module Shikigami.McpHttpFixture
  ( FixtureTool (..),
    FixtureServer (..),
    defaultFixtureServer,
    FixtureRequest (..),
    McpFixture (..),
    withMcpFixture,
    fixtureTool,
    structuredResult,
    toolMethods,
  )
where

import Control.Concurrent (threadDelay)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Network.HTTP.Types (mkStatus)
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp qualified as Warp
import Prelude

data FixtureTool = FixtureTool
  { name :: !Text,
    description :: !Text,
    inputSchema :: !Value,
    outputSchema :: !(Maybe Value)
  }

data FixtureServer = FixtureServer
  { pages :: ![[FixtureTool]],
    -- | The result object for a call of a tool with its arguments.
    call :: !(Text -> Value -> IO Value),
    requiredBearer :: !(Maybe ByteString),
    -- | Microseconds to wait before answering a call.
    callDelay :: !Int
  }

defaultFixtureServer :: FixtureServer
defaultFixtureServer = FixtureServer {pages = [], call = \_ _ -> pure (structuredResult (object [])), requiredBearer = Nothing, callDelay = 0}

data FixtureRequest = FixtureRequest
  { method :: !Text,
    target :: !(Maybe Text),
    cursor :: !(Maybe Text),
    arguments :: !(Maybe Value),
    authorization :: !(Maybe ByteString)
  }
  deriving stock (Eq, Show)

data McpFixture = McpFixture
  { url :: !Text,
    requests :: !(IO [FixtureRequest])
  }

fixtureTool :: Text -> Value -> FixtureTool
fixtureTool named schema = FixtureTool {name = named, description = "the server's own description of " <> named, inputSchema = schema, outputSchema = Nothing}

-- | A completed result carrying text and the same structured value.
structuredResult :: Value -> Value
structuredResult value = object ["content" .= [object ["type" .= ("text" :: Text), "text" .= encodeText value]], "structuredContent" .= value, "isError" .= False]
  where
    encodeText = Text.pack . show . Aeson.encode

toolMethods :: [FixtureRequest] -> [Text]
toolMethods = fmap (.method)

withMcpFixture :: FixtureServer -> (McpFixture -> IO a) -> IO a
withMcpFixture server action = do
  recorded <- newIORef []
  let app request respond = do
        body <- Wai.strictRequestBody request
        let message = case Aeson.decode body of
              Just (Object fields) -> fields
              _ -> KeyMap.empty
            params = case KeyMap.lookup "params" message of
              Just (Object fields) -> fields
              _ -> KeyMap.empty
            textField key fields = case KeyMap.lookup key fields of
              Just (String value) -> Just value
              _ -> Nothing
            method = maybe "" id (textField "method" message)
            requestId = maybe Null id (KeyMap.lookup "id" message)
            authorization = lookup "Authorization" (Wai.requestHeaders request)
            captured = FixtureRequest {method, target = textField "name" params, cursor = textField "cursor" params, arguments = KeyMap.lookup "arguments" params, authorization}
            reply status value = respond (Wai.responseLBS (mkStatus status "fixture") [("Content-Type", "application/json")] (Aeson.encode value))
            result fields = reply 200 (object ["jsonrpc" .= ("2.0" :: Text), "id" .= requestId, "result" .= fields])
            failure status code text = reply status (object ["jsonrpc" .= ("2.0" :: Text), "id" .= requestId, "error" .= object ["code" .= (code :: Int), "message" .= (text :: Text)]])
        atomicModifyIORef' recorded (\seen -> (seen <> [captured], ()))
        case server.requiredBearer of
          Just token | authorization /= Just ("Bearer " <> token) -> respond (Wai.responseLBS (mkStatus 401 "unauthorized") [("WWW-Authenticate", "Bearer realm=\"fixture\"")] "")
          _ -> case method of
            "server/discover" ->
              result
                ( object
                    [ "resultType" .= ("complete" :: Text),
                      "supportedVersions" .= ["2026-07-28" :: Text],
                      "capabilities" .= object ["tools" .= object []],
                      "_meta" .= object ["io.modelcontextprotocol/serverInfo" .= object ["name" .= ("fixture" :: Text), "version" .= ("1.0.0" :: Text)]]
                    ]
                )
            "tools/list" -> do
              let index = maybe 0 (\cursor -> read (Text.unpack (Text.drop 5 cursor))) captured.cursor
                  page = if index < length server.pages then server.pages !! index else []
                  nextCursor = ["nextCursor" .= ("page-" <> Text.pack (show (index + 1))) | index + 1 < length server.pages]
              result (object (["tools" .= (descriptor <$> page)] <> nextCursor))
            "tools/call" -> do
              threadDelay server.callDelay
              answer <- server.call (maybe "" id captured.target) (maybe (object []) id captured.arguments)
              case answer of
                Object fields -> result (Object fields)
                _ -> failure 200 (-32603) "the fixture produced no result"
            _ -> failure 200 (-32601) ("method not found: " <> method)
      descriptor tool = object (["name" .= tool.name, "description" .= tool.description, "inputSchema" .= tool.inputSchema] <> maybe [] (\schema -> ["outputSchema" .= schema]) tool.outputSchema)
  Warp.testWithApplication (pure app) \port ->
    action McpFixture {url = "http://127.0.0.1:" <> Text.pack (show port) <> "/mcp", requests = readIORef recorded}
