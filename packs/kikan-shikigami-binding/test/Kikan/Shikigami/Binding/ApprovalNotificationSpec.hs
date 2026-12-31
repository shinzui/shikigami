module Kikan.Shikigami.Binding.ApprovalNotificationSpec (tests) where

import Data.Aeson (eitherDecode, object, (.=))
import Data.ByteString.Lazy.Char8 qualified as LazyByteString
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.UUID qualified as UUID
import Keiro.Workflow.Awakeable (AwakeableId (..))
import Kikan.Shikigami.Binding.Approval (kizashiAsk, kizashiChannel, renderApprovalMessage)
import Kikan.Shikigami.Binding.Fixture.OutboxDispatch (unreachableServices)
import Kikan.Shikigami.Binding.Output (KikanServices (..))
import Kikan.Shikigami.Binding.Output.Config (KizashiConfig (..))
import Kikan.Shikigami.Binding.Output.Wire qualified as Wire
import Kikan.Shikigami.Binding.Outputs (Priority (..), SignalType (..))
import Network.HTTP.Types (Status, hContentType, status200, status403, status500)
import Network.Wai (Application, responseLBS, strictRequestBody)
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
    [ testCase "rendered ask is bounded and carries both identities and CLI forms" do
        let message =
              renderApprovalMessage
                reviewId
                awakeableId
                (either (error . show) id (parseDuration 60))
                request {prompt = Text.replicate 2_000 "p"}
        mapM_
          (\fragment -> assertBool ("missing approval message fragment: " <> Text.unpack fragment) (fragment `Text.isInfixOf` message))
          [ "Review: review_a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4",
            reviewDetailPath reviewId,
            awakeableToken,
            "Deadline: 60 seconds",
            "--approve",
            "--reject \"reason\"",
            "…"
          ]
        assertBool "approval message stays bounded" (Text.length message < 4_000),
      testCase "Kizashi notifier emits AgentRequest and classifies HTTP/decode failures" do
        requests <- newIORef []
        testWithApplication (pure (kizashiApplication status200 requests)) \successPort -> do
          let notifier = notifierForKizashi successPort
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= (@?= Right ())
          posted <- readIORef requests
          case posted of
            [Wire.CreateSignalReq {Wire.signalType, Wire.priority, Wire.intent, Wire.contextTags}] -> do
              signalType @?= AgentRequest
              priority @?= High
              assertBool "Kizashi request carries review id" ("review_a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4" `Text.isInfixOf` intent && "review_a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4" `elem` contextTags)
              assertBool "Kizashi request carries opaque token" (awakeableToken `Text.isInfixOf` intent)
            other -> assertFailure ("expected one Kizashi request, got " <> show other)
        testWithApplication (pure (kizashiApplication status500 requests)) \transientPort -> do
          let notifier = notifierForKizashi transientPort
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= \case
            Left TransientNotification {} -> pure ()
            other -> assertFailure ("expected transient notification failure, got " <> show other)
        testWithApplication (pure (kizashiApplication status403 requests)) \permanentPort -> do
          let notifier = notifierForKizashi permanentPort
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= \case
            Left PermanentNotification {} -> pure ()
            other -> assertFailure ("expected permanent notification failure, got " <> show other)
        testWithApplication (pure invalidKizashiApplication) \invalidPort -> do
          let notifier = notifierForKizashi invalidPort
          (.postAsk) notifier reviewId awakeableId (either (error . show) id (parseDuration 60)) request >>= \case
            Left PermanentNotification {} -> pure ()
            other -> assertFailure ("expected permanent decode failure, got " <> show other)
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
      channel = kizashiChannel
    }

notifierForKizashi :: Int -> ApprovalNotifier
notifierForKizashi port =
  composeApprovalNotifier Log.silentLogger kizashiChannel Nothing [(kizashiChannel, kizashiAsk unreachableServices {kizashi})]
  where
    kizashi = KizashiConfig {baseUrl = localBaseUrl port, defaultRecipient = (declarationCoordinate "recipient:test")}

kizashiApplication :: Status -> IORef [Wire.CreateSignalReq] -> Application
kizashiApplication status requests request' respond = do
  body <- strictRequestBody request'
  case eitherDecode @Wire.CreateSignalReq body of
    Left err -> respond (responseLBS status500 [] (LazyByteString.pack err))
    Right value -> do
      modifyIORef' requests (value :)
      if status == status200
        then respond (responseLBS status200 [(hContentType, "application/json")] "{\"signalId\":\"sig_stub\",\"lifecycleState\":\"active\"}")
        else respond (responseLBS status [] "failure")

invalidKizashiApplication :: Application
invalidKizashiApplication request' respond = do
  _ <- strictRequestBody request'
  respond (responseLBS status200 [(hContentType, "application/json")] "not-json")

localBaseUrl :: Int -> Text
localBaseUrl port = "http://127.0.0.1:" <> Text.pack (show port)
