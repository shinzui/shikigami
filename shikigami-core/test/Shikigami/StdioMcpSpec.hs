-- | Stdio MCP bindings over the Baikai stream client (plan 143): one
-- provider reaches a modern-only and a handshake-era server, keeps the
-- approved-tool verification, the model-visible text and the records, and
-- stops the server it started.
module Shikigami.StdioMcpSpec (tests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (async, cancel, waitCatch)
import Control.Exception (SomeException, try)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Authority (Action (UseCapability), Authority, CapabilityOperation (InvokeTool), allowAllForTests)
import Shikigami.Capability.Mcp (DiscoveredMcpTool (..))
import Shikigami.Capability.Mcp.Local (StdioDiscovery (..), discoverStdioMcp, mcpToolProvider)
import Shikigami.Capability.Mcp.Provider (McpHost (..))
import Shikigami.Capability.Provider (CapabilityLease (..), CapabilityProvider (..))
import Shikigami.McpStdioFixture
import Shikigami.Record (ActionRecord, memoryRecord, unspecifiedTier)
import Shikigami.RemoteMcpSpec (Ran (..), acquired, denying, refusedAcquire, runTool, scope, toolName)
import Shikumi.Tool (someToolDescription, someToolName)
import Shikumi.Tool.Output (textToolOutput)
import System.Posix.Signals (signalProcess)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase, (@?=))
import Prelude

tests :: TestTree
tests =
  testGroup
    "stdio MCP bindings"
    [ testCase "a handshake-era server is reached after its probe and returns the same text as before" do
        withStdioFixture LegacyStdio False \fixture -> do
          (record, events) <- memoryRecord
          lease <- acquired (provider record allowAllForTests fixture)
          (someToolName <$> lease.tools) @?= ["echo"]
          (someToolDescription <$> lease.tools) @?= ["Echo the operator's text."]
          [echo] <- pure lease.tools
          output <- runTool echo (object ["text" .= ("hello" :: Text)])
          case output of
            Output value -> value @?= textToolOutput "hello"
            other -> assertFailure ("expected the text result, got " <> show other)
          _ <- lease.release
          methods <- requestMethods fixture
          take 2 methods @?= ["server/discover", "initialize"]
          length (filter (== "tools/call") methods) @?= 1
          recorded <- map (Text.pack . show . Aeson.encode) <$> events
          assertBool (show recorded) (any ("legacy 2025-06-18" `Text.isInfixOf`) recorded),
      testCase "a modern-only server is reached without initialize and every request carries _meta" do
        withStdioFixture ModernStdio False \fixture -> do
          (record, events) <- memoryRecord
          lease <- acquired (provider record allowAllForTests fixture)
          [echo] <- pure lease.tools
          output <- runTool echo (object ["text" .= ("hello" :: Text)])
          case output of
            Output value -> value @?= textToolOutput "hello"
            other -> assertFailure ("expected the text result, got " <> show other)
          _ <- lease.release
          messages <- fixtureMessages fixture
          let requests = filter (isJust . field "id") messages
          assertBool "no initialize" ("initialize" `notElem` mapMaybe messageMethod messages)
          assertBool "every request carries _meta" (all hasMeta requests)
          [called] <- pure [message | message <- requests, messageMethod message == Just "tools/call"]
          (field "params" called >>= field "name") @?= Just (String "echo")
          (field "params" called >>= field "arguments") @?= Just (object ["text" .= ("hello" :: Text)])
          recorded <- map (Text.pack . show . Aeson.encode) <$> events
          assertBool (show recorded) (any ("modern 2026-07-28" `Text.isInfixOf`) recorded),
      testCase "a drifted approved schema is refused at acquisition in both eras and the server stops" do
        mapM_
          ( \era -> withStdioFixture era True \fixture -> do
              (record, _) <- memoryRecord
              result <- (provider record allowAllForTests fixture).acquire scope
              refusedAcquire "schema changed" result
              assertStopped fixture
              methods <- requestMethods fixture
              assertBool (show era <> " sent no call") ("tools/call" `notElem` methods)
          )
          [ModernStdio, LegacyStdio],
      testCase "a denied invocation sends no call" do
        withStdioFixture ModernStdio False \fixture -> do
          (record, _) <- memoryRecord
          let invokeDenied = denying \case
                UseCapability (InvokeTool _) _ -> True
                _ -> False
          lease <- acquired (provider record invokeDenied fixture)
          [echo] <- pure lease.tools
          output <- runTool echo (object ["text" .= ("hello" :: Text)])
          case output of
            Thrown _ -> pure ()
            other -> assertFailure ("expected the call to end the loop, got " <> show other)
          _ <- lease.release
          methods <- requestMethods fixture
          assertBool "no tools/call" ("tools/call" `notElem` methods),
      testCase "a cancelled call is cancelled at the server and release stops the process" do
        withStdioFixture ModernStdio False \fixture -> do
          (record, _) <- memoryRecord
          lease <- (provider' record allowAllForTests fixture ("slow" :| [])).acquire scope >>= either (\_ -> assertFailure "acquisition refused" >> error "unreachable") pure
          [slow] <- pure lease.tools
          running <- async (runTool slow (object ["text" .= ("hello" :: Text)]))
          threadDelay 300000
          cancel running
          _ <- waitCatch running
          released <- timeout 5000000 lease.release
          released @?= Just (Right ())
          methods <- mapMaybe messageMethod <$> fixtureMessages fixture
          assertBool (show methods) ("notifications/cancelled" `elem` methods)
          assertStopped fixture,
      testCase "operator discovery lists both eras without calling a tool" do
        mapM_
          ( \(era, expected) -> withStdioFixture era False \fixture -> do
              discovered <- discoverStdioMcp fixture.root fixture.binding >>= either (\problem -> assertFailure (Text.unpack problem) >> error "unreachable") pure
              assertBool (Text.unpack discovered.era) (expected `Text.isPrefixOf` discovered.era)
              ((.name) <$> discovered.discovered) @?= ["echo", "slow", "unapproved"]
              methods <- requestMethods fixture
              assertBool "no tools/call" ("tools/call" `notElem` methods)
              assertStopped fixture
          )
          [(ModernStdio, "modern"), (LegacyStdio, "legacy")]
    ]

provider :: ActionRecord -> Authority -> StdioFixture -> CapabilityProvider
provider record authority' fixture = provider' record authority' fixture ("echo" :| [])

provider' :: ActionRecord -> Authority -> StdioFixture -> NonEmpty Text -> CapabilityProvider
provider' record authority' fixture requested =
  mcpToolProvider
    McpHost {record, tier = unspecifiedTier, agent = either (error . show) id (mkAgentName "stdio-echo"), authority = authority'}
    fixture.root
    fixture.binding
    (toolName <$> requested)

requestMethods :: StdioFixture -> IO [Text]
requestMethods fixture = mapMaybe messageMethod . filter (isJust . field "id") <$> fixtureMessages fixture

field :: Aeson.Key -> Value -> Maybe Value
field key = \case
  Object fields -> KeyMap.lookup key fields
  _ -> Nothing

hasMeta :: Value -> Bool
hasMeta message = case field "params" message >>= field "_meta" of
  Just (Object meta) -> KeyMap.member "io.modelcontextprotocol/protocolVersion" meta
  _ -> False

-- | The fixture process has exited (signal 0 reaches no process).
assertStopped :: StdioFixture -> IO ()
assertStopped fixture = do
  started <- fixturePid fixture
  case started of
    Nothing -> assertFailure "the fixture never started"
    Just pid -> do
      probe <- try @SomeException (signalProcess 0 (fromIntegral pid))
      assertEqual "the server process was stopped" True (either (const True) (const False) probe)
