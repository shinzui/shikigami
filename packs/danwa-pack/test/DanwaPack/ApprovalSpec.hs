module DanwaPack.ApprovalSpec (tests) where

import DanwaPack.Approval (danwaAsk)
import DanwaPack.Fixture.Dispatch (testDanwaService)
import DanwaPack.Outputs (danwaApprovalChannel)
import DanwaPack.Settings (DanwaConfig (..))
import Data.Aeson (Value, eitherDecode, encode, object, (.:), (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy.Char8 qualified as LazyByteString
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.UUID qualified as UUID
import Keiro.Workflow.Awakeable (AwakeableId (..))
import Network.HTTP.Types (Status, hContentType, status200, status204, status403, status404, status500)
import Network.Wai (Application, pathInfo, requestMethod, responseLBS, strictRequestBody)
import Network.Wai.Handler.Warp (testWithApplication)
import Shikigami.Agent.Approval (ApprovalRequest (..), ReviewRequestId, parseReviewRequestId, reviewDetailPath)
import Shikigami.Agent.Approval.Workflow (ApprovalNotificationError (..), ApprovalNotifier (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Approval.Channel (composeApprovalNotifier)
import Shikigami.Duration (parseDuration)
import Shikigami.Log qualified as Log
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "ApprovalNotification"
    [ testCase "Danwa notifier opens a thread and posts the human-visible ask" do
        messages <- newIORef []
        testWithApplication (pure (danwaApplication messages)) \port -> do
          let danwaConfig = DanwaConfig {baseUrl = localBaseUrl port, agentParticipant = (declarationCoordinate "part_agent_test")}
          notifier <- approvalNotifier danwaConfig
          outcome <- (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request
          outcome @?= Right ()
          firstDelivery <- readIORef messages
          -- Transport may deliver more than once. Each attempt must
          -- name the same review and the same allocation.
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= (@?= Right ())
          posted <- readIORef messages
          posted @?= firstDelivery <> firstDelivery
          assertBool "both deliveries link to the same operator review" (length (filter (Text.isInfixOf (reviewDetailPath reviewId)) posted) == 2)
          assertBool "Danwa receives the review id" (any (Text.isInfixOf "review_a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4") posted)
          assertBool "Danwa receives the opaque token" (any (Text.isInfixOf awakeableToken) posted),
      testCase "Danwa notifier classifies retryable and permanent HTTP failures" do
        testWithApplication (pure (failingDanwaApplication status500)) \transientPort -> do
          notifier <- notifierForDanwa transientPort
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= \case
            Left TransientNotification {} -> pure ()
            other -> assertFailure ("expected transient Danwa failure, got " <> show other)
        testWithApplication (pure (failingDanwaApplication status403)) \permanentPort -> do
          notifier <- notifierForDanwa permanentPort
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= \case
            Left PermanentNotification {} -> pure ()
            other -> assertFailure ("expected permanent Danwa failure, got " <> show other)
    ]

reviewId :: ReviewRequestId
reviewId = (either (error . show) id (parseReviewRequestId "review_a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4"))

awakeableId :: AwakeableId
awakeableId = AwakeableId (maybe (error "invalid approval test UUID") id (UUID.fromText awakeableToken))

awakeableToken :: Text
awakeableToken = "123e4567-e89b-42d3-a456-426614174000"

request :: ApprovalRequest
request =
  ApprovalRequest
    { prompt = "Approve heartbeat sink?",
      context = object ["run" .= ("heartbeat:test" :: Text)],
      channel = danwaApprovalChannel
    }

notifierForDanwa :: Int -> IO ApprovalNotifier
notifierForDanwa port = approvalNotifier DanwaConfig {baseUrl = localBaseUrl port, agentParticipant = declarationCoordinate "part_agent_test"}

danwaApplication :: IORef [Text] -> Application
danwaApplication messages request' respond =
  case (requestMethod request', pathInfo request') of
    ("POST", ["conversations"]) ->
      respond
        ( responseLBS
            status200
            [(hContentType, "application/json")]
            "{\"conversationId\":\"conv_stub\",\"status\":\"active\",\"kind\":\"thread\",\"startedBy\":\"part_agent_test\",\"parentConversationId\":\"\"}"
        )
    ("POST", ["conversations", "conv_stub", "participants"]) -> respond (responseLBS status204 [] "")
    ("POST", ["conversations", "conv_stub", "messages"]) -> do
      body <- strictRequestBody request'
      case eitherDecode @Value body of
        Right value -> do
          modifyIORef' messages (extractContent value :)
          respond
            ( responseLBS
                status200
                [(hContentType, "application/json")]
                "{\"messageId\":\"msg_stub\",\"conversationId\":\"conv_stub\",\"author\":\"part_agent_test\",\"content\":\"approval\",\"postedAt\":\"2026-08-23T00:00:00Z\"}"
            )
        Left err -> respond (responseLBS status500 [] (LazyByteString.pack err))
    _ -> respond (responseLBS status404 [] "not found")

failingDanwaApplication :: Status -> Application
failingDanwaApplication status _request respond = respond (responseLBS status [] "failure")

extractContent :: Value -> Text
extractContent value =
  case eitherDecode (encode value) of
    Right (PostBody content) -> content
    Left _ -> ""

newtype PostBody = PostBody Text

instance Aeson.FromJSON PostBody where
  parseJSON = Aeson.withObject "PostBody" (fmap PostBody . (.: "content"))

localBaseUrl :: Int -> Text
localBaseUrl port = "http://127.0.0.1:" <> Text.pack (show port)

-- | The Danwa channel over this endpoint.
approvalNotifier :: DanwaConfig -> IO ApprovalNotifier
approvalNotifier config = do
  service <- testDanwaService config
  pure (composeApprovalNotifier Log.silentLogger danwaApprovalChannel Nothing [(danwaApprovalChannel, danwaAsk service)])
