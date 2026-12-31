{-# LANGUAGE DataKinds #-}

-- | Posts that wake another agent: the requests they make, what a crash
-- between two of them leaves, and the thread a woken agent reads.
module DanwaPack.PeerPostSpec (tests) where

import DanwaPack.Conversation (danwaChannel, danwaThreadReader)
import DanwaPack.Fixture.Dispatch (DanwaDispatch (..), danwaDispatch, dispatchDanwa, testDanwaService)
import DanwaPack.Fixture.Server
import DanwaPack.Output (DanwaService (..))
import DanwaPack.Outputs
import DanwaPack.Settings (DanwaConfig (..))
import Data.Aeson (Value, object, toJSON, (.=))
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), fromGregorian)
import Network.HTTP.Types (hContentType, status503)
import Network.Wai (Application, Middleware, pathInfo, responseLBS)
import Network.Wai.Handler.Warp (testWithApplication)
import Shikigami.Agent.Conversation.Channel (ConversationChannel (..), InboundMessage (..))
import Shikigami.Agent.Conversation.Peer (Peer (..), PeerDirectory, ThreadMessage (..), ThreadReader (..), defaultWakeLimit, mkPeerDirectory)
import Shikigami.Agent.DeclarationValue (declarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Output (OutputDecl (..))
import Shikigami.Sink (SinkOutcome (..), SinkResult (..))
import Shikigami.Sink.Types (DeliveryGuard (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "posts that wake a peer"
    [ testCase "an answer to the peer's own message is a post and a mention" do
        chat <- newChat [agentParticipant, peer]
        send chat (reply [DanwaMention {participant = declarationCoordinate peer, member = True}]) >>= (@?= Delivered (declarationCoordinate postedMessage))
        requests chat >>= (@?= ["replies", "embellishments"])
        wokenAgents chat.server >>= (@?= [(postedMessage, peer)]),
      -- Danwa drops a mention of a participant that has not joined, and says
      -- nothing.
      testCase "a peer new to the conversation is joined before it is mentioned" do
        chat <- newChat [agentParticipant]
        _ <- send chat (reply [newcomer])
        requests chat >>= (@?= ["participants", "replies", "embellishments"])
        wokenAgents chat.server >>= (@?= [(postedMessage, peer)]),
      testCase "a peer that had joined already is mentioned all the same" do
        chat <- newChat [agentParticipant, peer]
        send chat (reply [newcomer]) >>= (@?= Delivered (declarationCoordinate postedMessage))
        wokenAgents chat.server >>= (@?= [(postedMessage, peer)]),
      testCase "a crash after any request leaves one message, and the retry wakes the peer once" do
        for_ [1 .. 3] \lost -> do
          chat <- newChat [agentParticipant]
          loseAnswer chat lost
          send chat (reply [newcomer]) >>= \case
            Failed _ -> pure ()
            other -> assertFailure ("expected a failure that is tried again, got " <> show other)
          send chat (reply [newcomer]) >>= (@?= Delivered (declarationCoordinate postedMessage))
          length <$> postedMessages chat.server >>= (@?= 1)
          wokenAgents chat.server >>= (@?= [(postedMessage, peer)]),
      testCase "an author Danwa says has not joined is joined, and the post is sent once more" do
        chat <- newChat [peer]
        send chat (reply [DanwaMention {participant = declarationCoordinate peer, member = True}]) >>= (@?= Delivered (declarationCoordinate postedMessage))
        requests chat >>= (@?= ["replies", "participants", "replies", "embellishments"]),
      testCase "other content under the same key is refused for good" do
        chat <- newChat [agentParticipant]
        _ <- send chat (reply [newcomer])
        sendText chat "something else" (reply [newcomer]) >>= (@?= PermanentFailure "danwa answered 409 operation_key_conflict"),
      testCase "a post that wakes nobody is one request, and keeps no key" do
        chat <- newChat [agentParticipant]
        _ <- send chat (reply [])
        _ <- send chat (reply [])
        requests chat >>= (@?= ["replies", "replies"])
        length <$> postedMessages chat.server >>= (@?= 2),
      testCase "a new thread wakes the permitted peers its opening message addresses" do
        chat <- newChat []
        sendAs chat (Just directory) Nothing "@reviewer please look\n@stranger you too" (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing, author = Nothing, mentions = []}) >>= (@?= Delivered (declarationCoordinate postedMessage))
        requests chat >>= (@?= ["conversations", "participants", "participants", "messages", "embellishments"])
        wokenAgents chat.server >>= (@?= [(postedMessage, peer)])
        fmap (.author) <$> postedMessages chat.server >>= (@?= [agentParticipant]),
      testCase "a crash while opening a thread leaves one thread with one message" do
        -- The first two requests open the conversation. Its receipt follows.
        for_ [3 .. 5] \lost -> do
          chat <- newChat []
          receipts <- newReceipts
          let open = sendAs chat (Just directory) (Just receipts) "@reviewer please look" (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing, author = Nothing, mentions = []})
          loseAnswer chat lost
          _ <- open
          open >>= (@?= Delivered (declarationCoordinate postedMessage))
          startedConversations chat.server >>= (@?= 1)
          length <$> postedMessages chat.server >>= (@?= 1)
          wokenAgents chat.server >>= (@?= [(postedMessage, peer)]),
      testCase "the channel marks the author of the answered message as a member and nobody else" do
        let answered = InboundMessage {conversationId = declarationCoordinate threadConversation, messageId = declarationCoordinate threadMessage, parentMessageId = Nothing, author = declarationCoordinate peer, content = "", agentParticipantId = declarationCoordinate agentParticipant, occurredAt = UTCTime (fromGregorian 2026 6 27) 0}
        woken <- case danwaChannel of
          ConversationChannelWithPeers {peerReplyOutput} -> pure (peerReplyOutput answered (peerNamed "reviewer" peer :| [peerNamed "third" personParticipant]))
          ConversationChannel {} -> assertFailure "the channel has no peers"
        (.mentions) <$> decodeDanwaConversationOutput woken.config
          @?= Right [DanwaMention {participant = declarationCoordinate peer, member = True}, DanwaMention {participant = declarationCoordinate personParticipant, member = False}],
      testCase "an output stored before mentions existed reads as one without any" do
        (.mentions) <$> decodeDanwaConversationOutput (object ["topic" .= ("support" :: Text)]) @?= Right []
        toJSON DanwaConversationOutput {topic = "support", thread = Nothing, author = Nothing, mentions = []} @?= object ["topic" .= ("support" :: Text)],
      testCase "the thread reads as its latest messages, oldest first" do
        chat <- newChat [agentParticipant]
        for_ ["one", "two", "three"] \text -> sendText chat text (reply [])
        read' <- withService chat Nothing \service -> (danwaThreadReader service).latest (declarationCoordinate threadConversation) 2
        fmap (.content) <$> read' @?= Right ["two", "three"]
        fmap (declarationCoordinateText . (.author)) <$> read' @?= Right [agentParticipant, agentParticipant]
    ]

data Chat = Chat
  { server :: !DanwaServer,
    -- | The last path segment of each request, newest first.
    seen :: !(IORef [Text]),
    -- | Which request's answer is lost.
    lost :: !(IORef (Maybe Int))
  }

newChat :: [Text] -> IO Chat
newChat members = do
  server <- newDanwaServer
  openThread server members
  Chat server <$> newIORef [] <*> newIORef Nothing

-- | Danwa handles this request, counted from one, and the answer never comes.
loseAnswer :: Chat -> Int -> IO ()
loseAnswer chat number = modifyIORef' chat.lost (const (Just number))

requests :: Chat -> IO [Text]
requests chat = reverse <$> readIORef chat.seen

application :: Chat -> Application
application chat = watched (danwaApplication chat.server)
  where
    watched :: Middleware
    watched app incoming respond = do
      number <- atomicModifyIORef' chat.seen \before -> (lastOf (pathInfo incoming) : before, length before + 1)
      dropped <- atomicModifyIORef' chat.lost \wanted -> if wanted == Just number then (Nothing, True) else (wanted, False)
      app incoming \answer -> respond (if dropped then responseLBS status503 [(hContentType, "text/plain")] "gone" else answer)
    lastOf :: [Text] -> Text
    lastOf path = last ("" : path)

withService :: Chat -> Maybe PeerDirectory -> (DanwaService -> IO a) -> IO a
withService chat peers use =
  testWithApplication (pure (application chat)) \port -> do
    service <- testDanwaService DanwaConfig {baseUrl = "http://localhost:" <> Text.pack (show port), agentParticipant = declarationCoordinate agentParticipant}
    use service {peers}

sendAs :: Chat -> Maybe PeerDirectory -> Maybe DeliveryGuard -> Text -> OutputDecl -> IO SinkOutcome
sendAs chat peers receipts text output =
  withService chat peers \service -> (.outcome) <$> dispatchDanwa (danwaDispatch service) {receipts} output (saying text)

sendText :: Chat -> Text -> OutputDecl -> IO SinkOutcome
sendText chat = sendAs chat Nothing Nothing

send :: Chat -> OutputDecl -> IO SinkOutcome
send chat = sendText chat "your turn"

saying :: Text -> Value
saying text = object ["reply" .= text]

reply :: [DanwaMention] -> OutputDecl
reply mentions =
  danwaConversationOutput
    DanwaConversationOutput
      { topic = "danwa-conversation",
        thread = Just DanwaTarget {conversationId = declarationCoordinate threadConversation, parentMessageId = Just (declarationCoordinate threadMessage)},
        author = Just (declarationCoordinate agentParticipant),
        mentions
      }

newReceipts :: IO DeliveryGuard
newReceipts = do
  kept <- newIORef Map.empty
  pure
    DeliveryGuard
      { lookupReceipt = \key -> Map.lookup (declarationCoordinateText key) <$> readIORef kept,
        recordReceipt = \key value -> modifyIORef' kept (Map.insert (declarationCoordinateText key) value)
      }

peer :: Text
peer = "part_01h455vb4pex5vsknk084sn03a"

newcomer :: DanwaMention
newcomer = DanwaMention {participant = declarationCoordinate peer, member = False}

-- | @heartbeat@, which every dispatch here runs as, may address @reviewer@.
directory :: PeerDirectory
directory = either (error . show) id (mkPeerDirectory defaultWakeLimit [(peerNamed "heartbeat" agentParticipant) {mayAddress = Set.singleton (name "reviewer")}, peerNamed "reviewer" peer])

peerNamed :: Text -> Text -> Peer
peerNamed agent participant = Peer {agent = name agent, participant = declarationCoordinate participant, mayAddress = mempty}

name :: Text -> AgentName
name = either (error . show) id . mkAgentName
