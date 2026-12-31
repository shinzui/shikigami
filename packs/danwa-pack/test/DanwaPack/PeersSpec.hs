-- | @sinks.danwa.peers@: what it refuses, and whom an agent it lists speaks as.
module DanwaPack.PeersSpec (tests) where

import DanwaPack.Fixture.Dispatch (danwaDispatch, dispatchDanwa, testDanwaService)
import DanwaPack.Fixture.Server
import DanwaPack.Output (DanwaService (..))
import DanwaPack.Outputs
import DanwaPack.Settings (DanwaConfig (..), danwaPeers, danwaSettings, peersKey)
import Data.Aeson (Value, object, (.=))
import Data.Aeson.Key (fromText)
import Data.Aeson.Types (Pair)
import Data.Either (isLeft)
import Data.Foldable (for_)
import Data.Text (Text)
import Data.Text qualified as Text
import Network.Wai.Handler.Warp (testWithApplication)
import Shikigami.Agent.Conversation.Peer (Peer (..), PeerDirectory, directoryPeers, directoryWakeLimit, wakeLimitCount)
import Shikigami.Agent.DeclarationValue (declarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Pack.Setting (PackSetting (..), noPackSettings, packSettingsFromList)
import Shikigami.Sink (SinkOutcome (Delivered), SinkResult (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "danwa peers"
    [ testCase "a directory reads its agents, participants and limit" do
        peers <- directoryOf (setting ["wakeLimit" .= (3 :: Int)] [("heartbeat", mentioned, ["reviewer"]), ("reviewer", personParticipant, [])])
        wakeLimitCount (directoryWakeLimit peers) @?= 3
        [(agentNameText peer.agent, declarationCoordinateText peer.participant) | peer <- directoryPeers peers] @?= [("heartbeat", mentioned), ("reviewer", personParticipant)],
      testCase "the limit is six when it is not given, and no setting means no directory" do
        peers <- directoryOf (setting [] [("heartbeat", mentioned, [])])
        wakeLimitCount (directoryWakeLimit peers) @?= 6
        (() <$) <$> danwaPeers noPackSettings @?= Right Nothing,
      testCase "an unusable setting is refused when a process starts" do
        validate <- case [candidate.validate | candidate <- danwaSettings, candidate.key == peersKey] of
          [found] -> pure found
          other -> assertFailure ("expected one peers setting, found " <> show (length other))
        validate (setting [] [("heartbeat", mentioned, [])]) @?= Right ()
        for_
          [ setting [] [],
            setting ["wakeLimit" .= (0 :: Int)] [("heartbeat", mentioned, [])],
            setting ["wakeLimit" .= (101 :: Int)] [("heartbeat", mentioned, [])],
            setting ["wakeLimits" .= (6 :: Int)] [("heartbeat", mentioned, [])],
            setting [] [("heartbeat", "part_shikigami", [])],
            setting [] [("heartbeat", mentioned, ["heartbeat"])],
            setting [] [("heartbeat", mentioned, ["nobody"])],
            setting [] [("heartbeat", mentioned, []), ("reviewer", mentioned, [])]
          ]
          \refused -> assertBool (show refused) (isLeft (validate refused)),
      testCase "a listed agent opens a thread as its own participant" do
        peers <- directoryOf (setting [] [("heartbeat", mentioned, [])])
        openedBy (Just peers) >>= (@?= [mentioned]),
      testCase "an agent that is not listed speaks as the configured participant" do
        peers <- directoryOf (setting [] [("reviewer", mentioned, [])])
        openedBy (Just peers) >>= (@?= [agentParticipant])
        openedBy Nothing >>= (@?= [agentParticipant])
    ]

-- | Not the participant the deployment is configured with.
mentioned :: Text
mentioned = "part_01h455vb4pex5vsknk084sn03a"

setting :: [Pair] -> [(Text, Text, [Text])] -> Value
setting others agents =
  object (others <> ["agents" .= object [fromText agent .= object ["participant" .= participant, "mayAddress" .= addressees] | (agent, participant, addressees) <- agents]])

directoryOf :: Value -> IO PeerDirectory
directoryOf value =
  danwaPeers (packSettingsFromList [(peersKey, value)]) `orFail` \case
    Just peers -> pure peers
    Nothing -> assertFailure "the setting was not read"
  where
    orFail result next = either (assertFailure . Text.unpack) next result

-- | Who authored the thread that @heartbeat@ opened.
openedBy :: Maybe PeerDirectory -> IO [Text]
openedBy peers = do
  server <- newDanwaServer
  testWithApplication (pure (danwaApplication server)) \port -> do
    service <- testDanwaService DanwaConfig {baseUrl = "http://localhost:" <> Text.pack (show port), agentParticipant = declarationCoordinate agentParticipant}
    result <- dispatchDanwa (danwaDispatch service {peers}) (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing, author = Nothing, mentions = []}) (object ["reply" .= ("hello" :: Text)])
    result.outcome @?= Delivered (declarationCoordinate postedMessage)
  fmap (.author) <$> postedMessages server
