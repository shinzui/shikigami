{-# LANGUAGE DataKinds #-}

-- | Agents that address each other: how many times they may wake each other
-- before a person writes again, and what a woken agent is told.
module Shikigami.ConversationRoundSpec (tests) where

import Control.Concurrent.Async (mapConcurrently)
import Control.Exception (try)
import Control.Lens ((&), (.~))
import Data.Aeson (Value (..), object, toJSON, withObject, (.!=), (.:), (.:?), (.=))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseEither)
import Data.Foldable (for_, toList)
import Data.Generics.Labels ()
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef, writeIORef)
import Data.List (sort)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), addUTCTime, fromGregorian, getCurrentTime)
import Keiro.Integration.Event (decodeJsonIntegrationEvent)
import Keiro.Outbox (OutboxRow (..), listOutbox)
import Keiro.Workflow.Types (unWorkflowId)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Conversation qualified as Conversation
import Shikigami.Agent.Conversation.Channel (ConversationChannel (..), ConversationChannels, InboundMessage (..), mkConversationChannels, openThreadReaders, withChannelPeers)
import Shikigami.Agent.Conversation.Inspection (ConversationView (..), LaneView (..), ReplyView (..), RoundView (..), inspectConversation)
import Shikigami.Agent.Conversation.Lane (Lane (..), LaneScope (..))
import Shikigami.Agent.Conversation.Peer
import Shikigami.Agent.Conversation.Round (Reservation (..), WakeDecision (..), reserveWakes)
import Shikigami.Agent.Decl (AgentDecl (..))
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate, declarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Agent.Workflow (SinkIntent (..))
import Shikigami.AgentWorkflowSpec (conversationDecl, drainConversationResumes, secondConversationDecl, withLaneEnv)
import Shikigami.App (AppEnv, runAppIO)
import Shikigami.App.Config (mkByteLimit)
import Shikigami.Behavior.Error (TransientBehaviorFailure (..))
import Shikigami.Behavior.Input (BehaviorInput (..))
import Shikigami.Behavior.Run (withProgramTasks)
import Shikigami.Fixture.Conversation (fixtureChannel, fixtureEventType)
import Shikigami.Fixture.RawOutput (rawOutput)
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Output (OutputDecl (..))
import Shikigami.Output.Registration (AdapterContext (..))
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Program.Task (ProgramTask (..))
import Shikigami.Sink.Http (HttpLimits (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests databaseFixture =
  testGroup
    "conversation rounds"
    [ testCase "agents that always address each other stop at the limit, and a person starts them again" $
        withChat databaseFixture everyone \chat -> do
          say chat person "m-1" 0 "please settle this" [first']
          replies <- exchange chat
          -- Three wakes, then a fourth reply that wakes nobody.
          assertEqual "who answered, and whom each reply woke" [("heartbeat", ["second"]), ("second", ["heartbeat"]), ("heartbeat", ["second"]), ("second", [])] replies
          say chat person "m-2" 100 "go on" [first']
          again <- exchange chat
          assertEqual "a new round has its own three" ["second", "heartbeat", "second"] (concatMap snd again)
          decided <- readIORef chat.events
          assertEqual "each refusal is told once" [(1, "second"), (2, "second")] [(event.round, agentNameText event.lane.agent) | event@Conversation.PeerWakesDecided {decision = WakeLimitReached} <- reverse decided],
      testCase "two agents mentioned in one message share a round" $
        withChat databaseFixture everyone \chat -> do
          say chat person "m-1" 0 "both of you" [first', second']
          replies <- exchange chat
          assertEqual "three wakes between them" 3 (length (concatMap snd replies))
          assertEqual "one round" [1] . Set.toList . Set.fromList =<< (fmap (.round) . decisions <$> readIORef chat.events),
      testCase "a repeat after the wakes were counted uses no more, and the names that were stored" $
        withChat databaseFixture everyone \chat -> do
          -- The step was interrupted between counting and storing the reply.
          let message = messageFrom person "m-1" 0 "hello" first'
          reserve chat firstLane message SpeakerPerson [second'] >>= (@?= Reservation {decision = WakesGranted (pure second'.agent), round = 1, repeated = False})
          -- The operator then took the permission away.
          narrowed <- chat `withPeers` directory [first' {mayAddress = mempty}, second']
          deliver narrowed message
          posted narrowed >>= (@?= [("heartbeat", ["second"])])
          -- Two are left of three.
          reserve chat secondLane (messageFrom first' "m-2" 1 "" second') (SpeakerAgent first'.agent) [first'] >>= (@?= WakesGranted (pure first'.agent)) . (.decision)
          reserve chat secondLane (messageFrom first' "m-3" 2 "" second') (SpeakerAgent first'.agent) [first'] >>= (@?= WakesGranted (pure first'.agent)) . (.decision)
          reserve chat secondLane (messageFrom first' "m-4" 3 "" second') (SpeakerAgent first'.agent) [first'] >>= (@?= WakeLimitReached) . (.decision),
      testCase "replies counted at the same time never pass the limit" $
        withChat databaseFixture everyone \chat -> do
          reserved <- mapConcurrently (\n -> reserve chat firstLane (messageFrom second' ("m-" <> Text.pack (show n)) 0 "" first') (SpeakerAgent second'.agent) [second']) [1 .. 12 :: Int]
          length [() | Reservation {decision = WakesGranted _} <- reserved] @?= 3,
      testCase "a round opens for a later message from a person and for nothing else" $
        withChat databaseFixture everyone \chat -> do
          let roundOf lane message speaker = (.round) <$> reserve chat lane message speaker []
          -- An agent opened the conversation, so round 1 has no opener.
          roundOf secondLane (messageFrom first' "a-1" 5 "" second') (SpeakerAgent first'.agent) >>= (@?= 1)
          roundOf firstLane (messageFrom person "p-1" 1 "" first') SpeakerPerson >>= (@?= 2)
          roundOf secondLane (messageFrom person "p-1" 1 "" second') SpeakerPerson >>= (@?= 2)
          roundOf firstLane (messageFrom person "p-0" 0 "" first') SpeakerPerson >>= (@?= 2)
          roundOf firstLane (messageFrom second' "a-2" 9 "" first') (SpeakerAgent second'.agent) >>= (@?= 2)
          roundOf firstLane (messageFrom person "p-2" 2 "" first') SpeakerPerson >>= (@?= 3)
          roundOf firstLane (messageFrom person "p-1" 1 "" first') SpeakerPerson >>= (@?= 2),
      testCase "a reply that would pass the limit wakes none of its peers" $
        withChat databaseFixture everyone \chat -> do
          let third = Peer {agent = second'.agent, participant = second'.participant, mayAddress = mempty}
          (.decision) <$> reserve chat firstLane (messageFrom person "m-1" 0 "" first') SpeakerPerson [second', third] >>= (@?= WakesGranted (toNames [second', third]))
          (.decision) <$> reserve chat firstLane (messageFrom second' "m-2" 1 "" first') (SpeakerAgent second'.agent) [second', third] >>= (@?= WakeLimitReached)
          (.decision) <$> reserve chat firstLane (messageFrom second' "m-3" 2 "" first') (SpeakerAgent second'.agent) [second'] >>= (@?= WakesGranted (toNames [second'])),
      testCase "a woken peer is told who wrote, whom it may address, and what was said before" $
        withChat databaseFixture everyone \chat -> do
          say chat person "m-1" 0 (Text.replicate 2001 "q") [first']
          _ <- exchange chat
          payloads <- reverse <$> readIORef chat.payloads
          case payloads of
            Object opening : Object woken : _ -> do
              KeyMap.lookup "from" opening @?= Just (object ["kind" .= ("person" :: Text)])
              KeyMap.lookup "thread" opening @?= Just (toJSON ([] :: [Value]))
              KeyMap.lookup "from" woken @?= Just (object ["kind" .= ("agent" :: Text), "name" .= ("heartbeat" :: Text)])
              KeyMap.lookup "mayAddress" woken @?= Just (toJSON ["heartbeat" :: Text])
              KeyMap.lookup "thread" woken @?= Just (toJSON [object ["messageId" .= ("m-1" :: Text), "from" .= object ["kind" .= ("person" :: Text)], "content" .= Text.replicate 2000 "q", "postedAt" .= at 0]])
            other -> assertFailure ("expected objects, got " <> show (length other)),
      testCase "a thread longer than the limit is cut to its latest messages" $
        withChat databaseFixture everyone \chat -> do
          for_ [1 .. 30] \n -> post chat (messageFrom person ("old-" <> Text.pack (show n)) (n - 40) "" first')
          say chat person "m-1" 0 "now" [first']
          deliverNext chat
          readIORef chat.payloads >>= \case
            [Object fields] -> fmap (parseEither (traverse (withObject "entry" (.: "messageId")))) (threadOf fields) @?= Just (Right ["old-" <> Text.pack (show n) | n <- [11 .. 30 :: Int]])
            other -> assertFailure ("expected one turn, got " <> show (length other)),
      testCase "a thread that cannot be read delays the turn and posts nothing" $
        withChat databaseFixture everyone \chat -> do
          writeIORef chat.unreadable True
          let message = messageFrom person "m-1" 0 "hello" first'
          post chat message
          -- The run queue keeps the message on this exception.
          try (Conversation.runConversationTurn chat.env (declOf first'.agent) message) >>= \case
            Left (TransientBehaviorFailure detail) -> assertBool (Text.unpack detail) ("the chat is down" `Text.isInfixOf` detail)
            Right other -> assertFailure ("expected a failure the queue retries, got " <> show other)
          posted chat >>= (@?= [])
          writeIORef chat.unreadable False
          advanced <- drainConversationResumes chat.appEnv chat.env
          assertBool "the resume worker finishes the turn" (advanced > 0)
          deliver chat message
          posted chat >>= (@?= [("heartbeat", ["second"])]),
      testCase "an operator sees the lanes, the round and why the exchange stopped" $
        withChat databaseFixture everyone \chat -> do
          let look = runAppIO chat.appEnv (runTransaction (inspectConversation chatConversation)) >>= either (assertFailure . show) pure
          look >>= (@?= Nothing)
          say chat person "m-1" 0 "a private question" [first']
          _ <- exchange chat
          view <- look >>= maybe (assertFailure "the conversation has lanes") pure
          [(agentNameText lane.agent, unWorkflowId lane.workflowId, lane.epoch) | lane <- view.lanes]
            @?= [("heartbeat", "conversation~conv_thread_1", 0), ("second", "conversation-agent~conv_thread_1~second~e0", 0)]
          view.round @?= Just RoundView {number = 1, wakesUsed = 3, openedBy = Just "m-1", openedAt = Just (at 0)}
          [(reply.agent, reply.decision, reply.addressed) | reply <- view.replies]
            @?= [("second", "limit_reached", ["heartbeat"]), ("heartbeat", "granted", ["second"]), ("second", "granted", ["heartbeat"]), ("heartbeat", "granted", ["second"])]
          assertBool "no message text" (not ("private" `Text.isInfixOf` Text.pack (show (toJSON view)))),
      testCase "a name the operator did not allow wakes nobody and is told" $
        withChat databaseFixture everyone \chat -> do
          writeIORef chat.script (const "@nobody help\n@heartbeat me")
          say chat person "m-1" 0 "hello" [first']
          exchange chat >>= (@?= [("heartbeat", [])])
          events <- readIORef chat.events
          sort [event.named | event@Conversation.AddressNotPermitted {} <- events] @?= ["heartbeat", "nobody"],
      testCase "without a directory nothing is added and nobody is woken" $
        withChat databaseFixture Nothing \chat -> do
          writeIORef chat.script (const "@second hello")
          say chat person "m-1" 0 "hello" [first']
          exchange chat >>= (@?= [("heartbeat", [])])
          readIORef chat.payloads >>= \case
            [Object fields] -> assertBool "the payload is as before" (not (any (`KeyMap.member` fields) ["from", "mayAddress", "thread"]))
            other -> assertFailure ("expected one turn, got " <> show (length other))
    ]
  where
    everyone = directory [first', second']
    toNames peers = case (.agent) <$> peers of
      name : names -> foldl (<>) (pure name) (pure <$> names)
      [] -> error "no peers"
    threadOf fields = case KeyMap.lookup "thread" fields of
      Just (Array entries) -> Just (toList entries)
      _ -> Nothing
    decisions events = [event | event@Conversation.PeerWakesDecided {} <- events]

-- | A conversation service that keeps its thread and its mentions in memory.
data Chat = Chat
  { appEnv :: !AppEnv,
    env :: !Conversation.ConversationEnv,
    thread :: !(IORef [ThreadMessage]),
    unreadable :: !(IORef Bool),
    -- | Mentions that no agent has answered, oldest first.
    waiting :: !(IORef [InboundMessage]),
    -- | What an agent answers to a payload.
    script :: !(IORef (Value -> Text)),
    -- | Newest first.
    payloads :: !(IORef [Value]),
    -- | Newest first.
    events :: !(IORef [Conversation.ConversationEvent])
  }

withChat :: DatabaseFixture -> Maybe PeerDirectory -> (Chat -> IO ()) -> IO ()
withChat databaseFixture peers use =
  withLaneEnv databaseFixture \appEnv laneEnv -> do
    thread <- newIORef []
    unreadable <- newIORef False
    waiting <- newIORef []
    script <- newIORef addressEveryone
    payloads <- newIORef []
    events <- newIORef []
    let answer _ payload = do
          modifyIORef' payloads (payload :)
          reply <- ($ payload) <$> readIORef script
          pure (Right (object ["reply" .= reply]))
        env =
          laneEnv
            { Conversation.behaviorEnv = withProgramTasks (const (Just ProgramTask {name = "noop-summary", parse = Right . (.payload), run = answer})) laneEnv.behaviorEnv,
              Conversation.observe = \event -> modifyIORef' events (event :)
            }
    Chat {appEnv, env, thread, unreadable, waiting, script, payloads, events} `withPeers` peers >>= use

-- | Addresses whomever the payload says may be addressed.
addressEveryone :: Value -> Text
addressEveryone payload = Text.unlines ["@" <> name <> " your turn" | name <- either error id (parseEither (withObject "payload" (\fields -> fields .:? "mayAddress" .!= [])) payload)]

withPeers :: Chat -> Maybe PeerDirectory -> IO Chat
withPeers chat peers = do
  channels <- opened
  pure chat {env = chat.env & #channels .~ channels}
  where
    opened :: IO ConversationChannels
    opened = case mkConversationChannels [channel] >>= withChannelPeers noPackSettings of
      Left problem -> assertFailure (Text.unpack problem)
      Right channels -> openThreadReaders context channels >>= either (assertFailure . Text.unpack) pure
    context = AdapterContext {logger = Log.silentLogger, settings = noPackSettings, httpLimits = HttpLimits {requestBytes = limit, responseBytes = limit}}
    limit = either (error . show) id (mkByteLimit 65536)
    channel =
      ConversationChannelWithPeers
        { name = "fixture-chat",
          eventType = fixtureEventType,
          decodeMessage = fixtureChannel.decodeMessage,
          replyOutput = \message -> replyTo message [],
          peerDirectory = const (Right peers),
          peerReplyOutput = \message woken -> replyTo message [agentNameText peer.agent | peer <- toList woken],
          threadReader = \_ ->
            pure . Right $ ThreadReader \_ count ->
              readIORef chat.unreadable >>= \case
                True -> pure (Left "the chat is down")
                False -> Right . reverse . take count <$> readIORef chat.thread
        }
    replyTo message woken =
      rawOutput
        "danwa.conversation"
        [ "topic" .= ("fixture-conversation" :: Text),
          "thread" .= object ["conversationId" .= message.conversationId, "parentMessageId" .= message.messageId],
          "mentions" .= (woken :: [Text])
        ]

directory :: [Peer] -> Maybe PeerDirectory
directory = either (error . show) Just . mkPeerDirectory limit
  where
    limit = either (error . Text.unpack) id (parseWakeLimit 3)

first', second', person :: Peer
first' = Peer {agent = conversationDecl.name, participant = declarationCoordinate "p1", mayAddress = Set.singleton secondConversationDecl.name}
second' = Peer {agent = secondConversationDecl.name, participant = declarationCoordinate "p2", mayAddress = Set.singleton conversationDecl.name}
-- Never in a directory: only the participant matters.
person = Peer {agent = conversationDecl.name, participant = declarationCoordinate "someone", mayAddress = mempty}

firstLane, secondLane :: Lane
firstLane = Lane {conversationId = chatConversation, agent = first'.agent, scope = ConversationLane, epoch = 0}
secondLane = Lane {conversationId = chatConversation, agent = second'.agent, scope = AgentLane, epoch = 0}

chatConversation :: DeclarationCoordinate "conversation"
chatConversation = declarationCoordinate "conv_thread_1"

declOf :: AgentName -> AgentDecl
declOf name = if name == second'.agent then secondConversationDecl else conversationDecl

at :: Int -> UTCTime
at seconds = addUTCTime (fromIntegral seconds) (UTCTime (fromGregorian 2026 6 27) 0)

messageFrom :: Peer -> Text -> Int -> Text -> Peer -> InboundMessage
messageFrom author messageId seconds content addressee =
  InboundMessage
    { conversationId = chatConversation,
      messageId = declarationCoordinate messageId,
      parentMessageId = Nothing,
      author = author.participant,
      content,
      agentParticipantId = addressee.participant,
      occurredAt = at seconds
    }

post :: Chat -> InboundMessage -> IO ()
post chat message = modifyIORef' chat.thread (ThreadMessage {messageId = message.messageId, author = message.author, content = message.content, postedAt = message.occurredAt} :)

-- | Post one message that mentions these agents.
say :: Chat -> Peer -> Text -> Int -> Text -> [Peer] -> IO ()
say chat author messageId seconds content addressees = do
  post chat (messageFrom author messageId seconds content author)
  modifyIORef' chat.waiting (<> [messageFrom author messageId seconds content addressee | addressee <- addressees])

deliver :: Chat -> InboundMessage -> IO ()
deliver chat message =
  Conversation.runConversationTurn chat.env (declOf addressee) message >>= either (assertFailure . ("the turn should succeed, got " <>) . show) (const (pure ()))
  where
    addressee = if message.agentParticipantId == second'.participant then second'.agent else first'.agent

deliverNext :: Chat -> IO ()
deliverNext chat =
  atomicModifyIORef' chat.waiting (\case message : rest -> (rest, Just message); [] -> ([], Nothing)) >>= maybe (assertFailure "nobody is mentioned") (deliver chat)

-- | Answer mentions until none is left. Returns each answer's agent and the
-- agents it woke.
exchange :: Chat -> IO [(Text, [Text])]
exchange chat = go (0 :: Int)
  where
    go turns
      | turns > 20 = assertFailure "the exchange did not end"
      | otherwise =
          readIORef chat.waiting >>= \case
            [] -> pure []
            message : _ -> do
              before <- length <$> posted chat
              deliverNext chat
              drop before <$> posted chat >>= \case
                [(agent, woken)] -> do
                  let author = if agent == agentNameText second'.agent then second' else first'
                      name = "r-" <> declarationCoordinateText message.messageId <> "-" <> agent
                      seconds = 1 + round (realToFrac @_ @Double (diff message.occurredAt))
                  say chat author name seconds "your turn" [peer | peer <- [first', second'], agentNameText peer.agent `elem` woken]
                  ((agent, woken) :) <$> go (turns + 1)
                other -> assertFailure ("expected one reply, got " <> show other)
    diff time = fromEnum' time - fromEnum' (at 0)
    fromEnum' (UTCTime day seconds) = fromIntegral (fromEnum day) * 86400 + seconds

-- | Every reply in the outbox, oldest first: its agent and whom it mentions.
posted :: Chat -> IO [(Text, [Text])]
posted chat = do
  rows <- runAppIO chat.appEnv (listOutbox "shinzui/shikigami") >>= either (assertFailure . show) pure
  traverse reply rows
  where
    reply OutboxRow {event} = case decodeJsonIntegrationEvent event of
      Right SinkIntent {agent, output = OutputDecl {config}} -> either assertFailure (pure . (agentNameText agent,)) (parseEither (withObject "output" (.: "mentions")) config)
      Left problem -> assertFailure (show problem)

reserve :: Chat -> Lane -> InboundMessage -> Speaker -> [Peer] -> IO Reservation
reserve chat lane message speaker addressed = do
  now <- getCurrentTime
  limit <- either (assertFailure . Text.unpack) pure (parseWakeLimit 3)
  runAppIO chat.appEnv (runTransaction (reserveWakes limit lane message speaker addressed now)) >>= either (assertFailure . show) pure
