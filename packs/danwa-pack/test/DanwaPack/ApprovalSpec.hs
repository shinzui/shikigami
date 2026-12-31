module DanwaPack.ApprovalSpec (tests) where

import DanwaPack.Approval (danwaAsk)
import DanwaPack.Fixture.Dispatch (testDanwaService)
import DanwaPack.Fixture.Server
import DanwaPack.Outputs (danwaApprovalChannel)
import DanwaPack.Settings (DanwaConfig (..))
import Data.Aeson (object, (.=))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.UUID qualified as UUID
import Keiro.Workflow.Awakeable (AwakeableId (..))
import Network.HTTP.Types (Status, status403, status500)
import Network.Wai (Application, responseLBS)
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
        server <- newDanwaServer
        testWithApplication (pure (danwaApplication server)) \port -> do
          notifier <- notifierForDanwa port
          outcome <- (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request
          outcome @?= Right ()
          firstDelivery <- fmap (.content) <$> postedMessages server
          -- Transport may deliver more than once. Each attempt must
          -- name the same review and the same allocation.
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= (@?= Right ())
          posted <- fmap (.content) <$> postedMessages server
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
notifierForDanwa port = approvalNotifier DanwaConfig {baseUrl = localBaseUrl port, agentParticipant = declarationCoordinate agentParticipant}

failingDanwaApplication :: Status -> Application
failingDanwaApplication status _request respond = respond (responseLBS status [] "failure")

localBaseUrl :: Int -> Text
localBaseUrl port = "http://127.0.0.1:" <> Text.pack (show port)

-- | The Danwa channel over this endpoint.
approvalNotifier :: DanwaConfig -> IO ApprovalNotifier
approvalNotifier config = do
  service <- testDanwaService config
  pure (composeApprovalNotifier Log.silentLogger danwaApprovalChannel Nothing [(danwaApprovalChannel, danwaAsk service)])
