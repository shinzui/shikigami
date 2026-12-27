module Shikigami.AgentRun.ApiSpec (tests) where

import Data.Aeson (encode, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.Either (isLeft)
import Data.OpenApi (validateToJSON)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), fromGregorian)
import Shikigami.AgentRun.Api
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.Objective.Reference (ObjectiveAssociation (..))
import Shikigami.Objective.Types (parseObjectiveAssignmentId, parseObjectiveId)
import Test.Tasty
import Test.Tasty.HUnit

tests :: TestTree
tests =
  testGroup
    "agent-run wire contract"
    [ testCase "an objective selector roundtrips and satisfies its schema" do
        let reference = ObjectiveAssociation (either (error . show) id (parseObjectiveId "shikigami_objective_01h455vb4pex5vsknk084sn02q")) (either (error . show) id (parseObjectiveAssignmentId "worker-a"))
            associated = AgentRunRequest (key "associated") (object []) (Just reference)
        Aeson.eitherDecode (encode associated) @?= Right associated
        validateToJSON associated @?= [],
      testCase "HTTP request keys preserve valid strings and reject invalid input" do
        mapM_
          ( \value -> do
              Aeson.eitherDecode (encode value) @?= Right (key value)
              encode (key value) @?= encode value
              Aeson.eitherDecode (encode (AgentRunRequest (key value) (object []) Nothing)) @?= Right (AgentRunRequest (key value) (object []) Nothing)
          )
          [" ", "a:http:b", "日本", Text.replicate 200 "x"]
        mapM_
          ( \value -> do
              assertBool "factory refuses invalid key" (isLeft (parseRequestKey value))
              assertBool "wire refuses invalid key" (case Aeson.eitherDecode (encode value) :: Either String RequestKey of Left _ -> True; _ -> False)
          )
          ["", "line\nkey", Text.replicate 201 "x"],
      testCase "history rows have a stable wire shape" $
        encode (RunRequestView "run" "key" (UTCTime (fromGregorian 2026 10 25) 0) "caller" "accepted")
          @?= "{\"acceptedAt\":\"2026-10-25T00:00:00Z\",\"disposition\":\"accepted\",\"idempotencyKey\":\"key\",\"requestedBy\":\"caller\",\"runId\":\"run\"}",
      statusTests,
      testCase "RepositoryEvidence metadata is an optional object on the status wire" do
        let repo = object ["repository" .= ("mori://example/review" :: Text.Text), "revision" .= Text.replicate 40 "a"]
            reference = object ["repository" .= repo, "path" .= ("review.md" :: Text.Text), "digest" .= ("sha256:" <> Text.replicate 64 "a")]
            readReceipt = object ["generation" .= (0 :: Int), "site" .= ("example-review" :: Text.Text), "outcome" .= ("read" :: Text.Text), "bytes" .= (4 :: Int), "reference" .= reference]
            metadata = object ["pin" .= object ["repository" .= repo, "policyDigest" .= ("sha256:" <> Text.replicate 64 "b")], "files" .= (1 :: Int), "bytes" .= (4 :: Int), "reads" .= [readReceipt]]
            view =
              AgentRunStatus
                "run"
                "heartbeat"
                "failed"
                Nothing
                Nothing
                Nothing
                Nothing
                Nothing
                Nothing
                Nothing
                (Just (RepositoryEvidenceView metadata))
                (Just (RunOutcomeView 1 "playbook" (Just "work") (Just "repos.0.gate") 1 0 Nothing))
                Nothing
        Aeson.eitherDecode (encode view) @?= Right view
        mapM_
          ( \v -> do
              Aeson.eitherDecode (encode v) @?= Right v
              validateToJSON v @?= []
          )
          [view {outcome = o, usage = u} | o <- [Nothing, view.outcome], u <- [Nothing, Just (Usage.aggregate True [])]],
      testCase "an independent usage extension does not change the decoded outcome" do
        let status outcome = AgentRunStatus "run" "heartbeat" "succeeded" Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing outcome Nothing
            check view = do
              Aeson.Object fields <- pure (Aeson.toJSON view)
              Aeson.eitherDecode (encode view) @?= Right view
              Keys.member "usage" fields @?= False
              let extended = view {usage = Just (Usage.aggregate True [])}
              Aeson.eitherDecode (encode extended) @?= Right extended
              validateToJSON extended @?= []
        check (status Nothing)
        check (status (Just (RunOutcomeView 1 "playbook" Nothing Nothing 1 0 Nothing))),
      testCase "workspace facts are bounded even on failed tasks" do
        let check = ValidationCheckView "build" (Just 1) False
            validation checks = ValidationView "mori://fixture/repo" (Text.replicate 40 "a") Nothing Nothing Nothing checks
            outcome checks = RunOutcomeView 1 "validated_commit" (Just "work") Nothing 0 0 (Just (validation checks))
        Aeson.eitherDecode (encode (outcome [check])) @?= Right (outcome [check])
        validateToJSON (outcome [check]) @?= []
        null (validateToJSON (validation [])) @?= False
        null (validateToJSON (validation (replicate 17 check))) @?= False
        null (validateToJSON (ValidationCheckView "build" (Just 256) False)) @?= False,
      testCase "request bytes are stable" $
        encode request @?= "{\"idempotencyKey\":\"key\",\"payload\":{}}",
      testCase "acceptance bytes are stable" $
        encode accepted @?= "{\"acceptedAt\":\"2026-10-25T00:00:00Z\",\"agentName\":\"heartbeat\",\"idempotencyKey\":\"key\",\"runId\":\"heartbeat:http:key\",\"status\":\"accepted\"}",
      testCase "wire bodies satisfy the published schemas" do
        validateToJSON request @?= []
        validateToJSON accepted @?= []
    ]
  where
    request = AgentRunRequest (key "key") (object []) Nothing
    accepted = AgentRunAccepted "heartbeat:http:key" "heartbeat" "key" "accepted" (UTCTime (fromGregorian 2026 10 25) 0)

statusTests :: TestTree
statusTests = testGroup "lifecycle bytes and schema" [testCase label (check (Text.pack label) literal) | (label, literal) <- vectors]
  where
    check status literal = do
      let failure = if status == "failed" then Just (RunFailureView "behavior_failed" "failed") else Nothing
          view = AgentRunStatus "run" "heartbeat" status Nothing Nothing Nothing Nothing Nothing Nothing failure Nothing Nothing Nothing
      encode view @?= literal
      validateToJSON view @?= []
    vectors =
      [ ("accepted", "{\"acceptedAt\":null,\"agentName\":\"heartbeat\",\"completedAt\":null,\"failure\":null,\"runId\":\"run\",\"sessionId\":null,\"startedAt\":null,\"status\":\"accepted\",\"summary\":null,\"trigger\":null}"),
        ("running", "{\"acceptedAt\":null,\"agentName\":\"heartbeat\",\"completedAt\":null,\"failure\":null,\"runId\":\"run\",\"sessionId\":null,\"startedAt\":null,\"status\":\"running\",\"summary\":null,\"trigger\":null}"),
        ("succeeded", "{\"acceptedAt\":null,\"agentName\":\"heartbeat\",\"completedAt\":null,\"failure\":null,\"runId\":\"run\",\"sessionId\":null,\"startedAt\":null,\"status\":\"succeeded\",\"summary\":null,\"trigger\":null}"),
        ("failed", "{\"acceptedAt\":null,\"agentName\":\"heartbeat\",\"completedAt\":null,\"failure\":{\"kind\":\"behavior_failed\",\"reason\":\"failed\"},\"runId\":\"run\",\"sessionId\":null,\"startedAt\":null,\"status\":\"failed\",\"summary\":null,\"trigger\":null}"),
        ("cancelled", "{\"acceptedAt\":null,\"agentName\":\"heartbeat\",\"completedAt\":null,\"failure\":null,\"runId\":\"run\",\"sessionId\":null,\"startedAt\":null,\"status\":\"cancelled\",\"summary\":null,\"trigger\":null}")
      ]

key :: Text.Text -> RequestKey
key = either (error . show) id . parseRequestKey
