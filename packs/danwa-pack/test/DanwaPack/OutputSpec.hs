-- | Dispatch of the Danwa output against a local HTTP stub, with its trace
-- headers.
module DanwaPack.OutputSpec (tests) where

import DanwaPack.Fixture.Dispatch (danwaDispatch, dispatchDanwa, testDanwaService, withTraceHeaders)
import DanwaPack.Outputs
import DanwaPack.Settings (DanwaConfig (..))
import Data.Aeson (Value (..), eitherDecode, encode, object, (.=))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy.Char8 qualified as LBS8
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Network.HTTP.Types (hContentType, status200, status204, status400, status404)
import Network.HTTP.Types.Header (Header)
import Network.Wai (Application, Request, Response, ResponseReceived, pathInfo, requestHeaders, requestMethod, responseLBS, strictRequestBody)
import Network.Wai.Handler.Warp (testWithApplication)
import Shikigami.Agent.DeclarationValue
import Shikigami.Sink
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase, (@?=))

tests :: TestTree
tests = testGroup "Output dispatch" [danwaTests, traceHeaderTests]

-- | A small danwa-compatible HTTP stub for the sink client. It records message request
-- bodies and returns fixed TypeID-shaped ids.
stubDanwaApp :: IORef [Value] -> Application
stubDanwaApp ref req respond =
  case (requestMethod req, pathInfo req) of
    ("POST", ["conversations"]) ->
      respond
        ( responseLBS
            status200
            [(hContentType, "application/json")]
            ( encode
                ( object
                    [ "conversationId" .= ("conv_stub" :: Text),
                      "status" .= ("active" :: Text),
                      "kind" .= ("thread" :: Text),
                      "startedBy" .= ("part_agent_test" :: Text),
                      "parentConversationId" .= ("" :: Text)
                    ]
                )
            )
        )
    ("POST", ["conversations", "conv_stub", "participants"]) ->
      respond (responseLBS status204 [] "")
    ("POST", ["conversations", "conv_stub", "messages"]) ->
      respondMessage ref req "conv_stub" "msg_stub" respond
    ("POST", ["conversations", "conv_target", "messages", "msg_parent", "replies"]) ->
      respondMessage ref req "conv_target" "msg_reply" respond
    _ -> respond (responseLBS status404 [] "not found")

respondMessage :: IORef [Value] -> Request -> Text -> Text -> (Response -> IO ResponseReceived) -> IO ResponseReceived
respondMessage ref req cid mid respond = do
  body <- strictRequestBody req
  case eitherDecode body of
    Right value -> do
      modifyIORef' ref (value :)
      respond
        ( responseLBS
            status200
            [(hContentType, "application/json")]
            ( encode
                ( object
                    [ "messageId" .= mid,
                      "conversationId" .= cid,
                      "author" .= ("part_agent_test" :: Text),
                      "content" .= ("reply text" :: Text),
                      "postedAt" .= ("2026-06-27T00:00:00Z" :: Text)
                    ]
                )
            )
        )
    Left err -> respond (responseLBS status400 [] (LBS8.pack err))

danwaTests :: TestTree
danwaTests =
  testGroup
    "DanwaConversation"
    [ -- A reply ignores the declared topic on purpose: the thread already has
      -- its context, and re-announcing it on every message would be noise.
      testCase "targeted reply posts through danwa and returns Delivered msg id" do
        ref <- newIORef []
        testWithApplication (pure (stubDanwaApp ref)) \port -> do
          let cfg = DanwaConfig {baseUrl = testBaseUrl port, agentParticipant = (declarationCoordinate "part_agent_test")}
              target = Just DanwaTarget {conversationId = (declarationCoordinate "conv_target"), parentMessageId = Just (declarationCoordinate "msg_parent")}
              sink = (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing})
          service <- testDanwaService cfg
          r <- dispatchDanwa (danwaDispatch service) (maybe id inThread target sink) (object ["reply" .= ("reply text" :: Text)])
          (.outcome) r @?= Delivered (declarationCoordinate "msg_reply")
          reqs <- readIORef ref
          assertEqual "one danwa message recorded" 1 (length reqs)
          postedContent reqs @?= Just "reply text",
      -- danwa has no conversation topic to set, so a declared topic becomes the
      -- first line of the opening message. Before this, it was accepted and
      -- discarded.
      testCase "untargeted sink starts a conversation and opens with the declared topic" do
        ref <- newIORef []
        testWithApplication (pure (stubDanwaApp ref)) \port -> do
          let cfg = DanwaConfig {baseUrl = testBaseUrl port, agentParticipant = (declarationCoordinate "part_agent_test")}
              sink = (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing})
          service <- testDanwaService cfg
          r <- dispatchDanwa (danwaDispatch service) sink (object ["summary" .= ("fresh thread text" :: Text)])
          (.outcome) r @?= Delivered (declarationCoordinate "msg_stub")
          reqs <- readIORef ref
          assertEqual "one danwa message recorded" 1 (length reqs)
          postedContent reqs @?= Just "[support]\nfresh thread text",
      testCase "a declaration with no topic is denied before opening an unaddressable thread" do
        ref <- newIORef []
        testWithApplication (pure (stubDanwaApp ref)) \port -> do
          let cfg = DanwaConfig {baseUrl = testBaseUrl port, agentParticipant = (declarationCoordinate "part_agent_test")}
              sink = (danwaConversationOutput DanwaConversationOutput {topic = "", thread = Nothing})
          service <- testDanwaService cfg
          result <- dispatchDanwa (danwaDispatch service) sink (object ["summary" .= ("fresh thread text" :: Text)])
          case (.outcome) result of
            AuthorizationFailed reason -> assertBool "the missing exact target is explicit" ("invalid coordinates" `Text.isInfixOf` reason)
            other -> assertFailure ("expected fail-closed authorization, got " <> show other)
          reqs <- readIORef ref
          reqs @?= []
    ]

traceHeaderTests :: TestTree
traceHeaderTests =
  testGroup
    "traceparent"
    [ testCase "danwa receives only the generated W3C trace headers" do
        headers <- newIORef []
        messages <- newIORef []
        testWithApplication (pure (captureHeaders headers (stubDanwaApp messages))) \port -> do
          let cfg = DanwaConfig {baseUrl = testBaseUrl port, agentParticipant = (declarationCoordinate "part_agent_test")}
              target = Just DanwaTarget {conversationId = (declarationCoordinate "conv_target"), parentMessageId = Just (declarationCoordinate "msg_parent")}
              sink = (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing})
          service <- testDanwaService cfg
          _ <- dispatchDanwa (withTraceHeaders sampleTraceHeaders (danwaDispatch service)) (maybe id inThread target sink) sampleOutput
          assertCapturedTraceHeaders headers
    ]

sampleTraceHeaders :: [Header]
sampleTraceHeaders =
  [ ("traceparent", "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"),
    ("tracestate", "shikigami=test")
  ]

captureHeaders :: IORef [[Header]] -> Application -> Application
captureHeaders headers app request respond = do
  modifyIORef' headers (requestHeaders request :)
  app request respond

assertCapturedTraceHeaders :: IORef [[Header]] -> IO ()
assertCapturedTraceHeaders headers = do
  requests <- readIORef headers
  assertBool "the sink issued at least one HTTP request" (not (null requests))
  mapM_ assertOne requests
  where
    assertOne requestHeaders' = do
      lookup "traceparent" requestHeaders' @?= lookup "traceparent" sampleTraceHeaders
      lookup "tracestate" requestHeaders' @?= lookup "tracestate" sampleTraceHeaders

-- | The @content@ of the single message the danwa stub recorded.
postedContent :: [Value] -> Maybe Text
postedContent = \case
  [Object o] -> case KeyMap.lookup "content" o of
    Just (String s) -> Just s
    _ -> Nothing
  _ -> Nothing

sampleOutput :: Data.Aeson.Value
sampleOutput = object ["summary" .= ("heartbeat ok" :: Text), "activity_ref" .= ("activity://act_seed" :: Text)]

testBaseUrl :: Int -> Text
testBaseUrl port = "http://localhost:" <> Text.pack (show port)
