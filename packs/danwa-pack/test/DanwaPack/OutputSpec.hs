-- | Dispatch of the Danwa output against a local HTTP stub, with its trace
-- headers.
module DanwaPack.OutputSpec (tests) where

import DanwaPack.Fixture.Dispatch (danwaDispatch, dispatchDanwa, testDanwaService, withTraceHeaders)
import DanwaPack.Fixture.Server
import DanwaPack.Outputs
import DanwaPack.Settings (DanwaConfig (..))
import Data.Aeson (Value, object, (.=))
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Network.HTTP.Types.Header (Header)
import Network.Wai (Application, requestHeaders)
import Network.Wai.Handler.Warp (testWithApplication)
import Shikigami.Agent.DeclarationValue
import Shikigami.Output (OutputDecl)
import Shikigami.Sink
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests = testGroup "Output dispatch" [danwaTests, traceHeaderTests]

danwaTests :: TestTree
danwaTests =
  testGroup
    "DanwaConversation"
    [ -- A reply ignores the declared topic on purpose: the thread already has
      -- its context, and re-announcing it on every message would be noise.
      testCase "targeted reply posts through danwa and returns Delivered msg id" do
        (outcome, server) <- deliver (`openThread` [agentParticipant]) id (inThread thread support) (object ["reply" .= ("reply text" :: Text)])
        outcome @?= Delivered (declarationCoordinate postedMessage)
        postedMessages server >>= (@?= [PostedMessage {conversation = threadConversation, parent = Just threadMessage, author = agentParticipant, content = "reply text"}]),
      -- danwa has no conversation topic to set, so a declared topic becomes the
      -- first line of the opening message. Before this, it was accepted and
      -- discarded.
      testCase "untargeted sink starts a conversation, joins it, and opens with the declared topic" do
        (outcome, server) <- deliver nobody id support (object ["summary" .= ("fresh thread text" :: Text)])
        outcome @?= Delivered (declarationCoordinate postedMessage)
        postedMessages server >>= (@?= [PostedMessage {conversation = freshConversation, parent = Nothing, author = agentParticipant, content = "[support]\nfresh thread text"}]),
      testCase "a declaration with no topic is denied before opening an unaddressable thread" do
        (outcome, server) <- deliver nobody id (danwaConversationOutput DanwaConversationOutput {topic = "", thread = Nothing, author = Nothing, mentions = []}) (object ["summary" .= ("fresh thread text" :: Text)])
        case outcome of
          AuthorizationFailed reason -> assertBool "the missing exact target is explicit" ("invalid coordinates" `Text.isInfixOf` reason)
          other -> assertFailure ("expected fail-closed authorization, got " <> show other)
        startedConversations server >>= (@?= 0),
      testCase "the output's author speaks instead of the configured participant" do
        (outcome, server) <- deliver (`openThread` [mentionedParticipant]) id (inThread thread (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing, author = Just (declarationCoordinate mentionedParticipant), mentions = []})) sampleOutput
        outcome @?= Delivered (declarationCoordinate postedMessage)
        fmap (.author) <$> postedMessages server >>= (@?= [mentionedParticipant]),
      testCase "an author who has not joined is refused for good, with Danwa's reason" do
        (outcome, server) <- deliver (`openThread` [personParticipant]) id (inThread thread support) sampleOutput
        outcome @?= PermanentFailure "danwa answered 422 participant_not_active"
        postedMessages server >>= (@?= []),
      testCase "the placeholder participant fails naming the setting, and sends nothing" do
        (outcome, server) <- deliver nobody (const "part_shikigami") support sampleOutput
        case outcome of
          PermanentFailure reason -> assertBool (Text.unpack reason) ("sinks.danwa.agent_participant is not a Danwa id" `Text.isPrefixOf` reason)
          other -> assertFailure ("expected a permanent failure, got " <> show other)
        startedConversations server >>= (@?= 0),
      testCase "a thread that is not a Danwa id fails naming the field, and sends nothing" do
        (outcome, server) <- deliver nobody id (inThread DanwaTarget {conversationId = declarationCoordinate "conv_target", parentMessageId = Nothing} support) sampleOutput
        case outcome of
          PermanentFailure reason -> assertBool (Text.unpack reason) ("the output's thread.conversationId is not a Danwa id" `Text.isPrefixOf` reason)
          other -> assertFailure ("expected a permanent failure, got " <> show other)
        postedMessages server >>= (@?= [])
    ]

support :: OutputDecl
support = danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing, author = Nothing, mentions = []}

-- | A second agent, which this deployment is not configured with.
mentionedParticipant :: Text
mentionedParticipant = "part_01h455vb4pex5vsknk084sn03a"

thread :: DanwaTarget
thread = DanwaTarget {conversationId = declarationCoordinate threadConversation, parentMessageId = Just (declarationCoordinate threadMessage)}

nobody :: DanwaServer -> IO ()
nobody _ = pure ()

-- | Deliver one output to a prepared server, as the configured participant.
deliver :: (DanwaServer -> IO ()) -> (Text -> Text) -> OutputDecl -> Value -> IO (SinkOutcome, DanwaServer)
deliver prepare participant output result = do
  server <- newDanwaServer
  prepare server
  testWithApplication (pure (danwaApplication server)) \port -> do
    service <- testDanwaService (danwaAt port) {agentParticipant = declarationCoordinate (participant agentParticipant)}
    delivered <- dispatchDanwa (danwaDispatch service) output result
    pure ((.outcome) delivered, server)

danwaAt :: Int -> DanwaConfig
danwaAt port = DanwaConfig {baseUrl = testBaseUrl port, agentParticipant = declarationCoordinate agentParticipant}

traceHeaderTests :: TestTree
traceHeaderTests =
  testGroup
    "traceparent"
    [ testCase "danwa receives only the generated W3C trace headers" do
        headers <- newIORef []
        server <- newDanwaServer
        openThread server [agentParticipant]
        testWithApplication (pure (captureHeaders headers (danwaApplication server))) \port -> do
          service <- testDanwaService (danwaAt port)
          _ <- dispatchDanwa (withTraceHeaders sampleTraceHeaders (danwaDispatch service)) (inThread thread support) sampleOutput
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

sampleOutput :: Value
sampleOutput = object ["summary" .= ("heartbeat ok" :: Text), "activity_ref" .= ("activity://act_seed" :: Text)]

testBaseUrl :: Int -> Text
testBaseUrl port = "http://localhost:" <> Text.pack (show port)
