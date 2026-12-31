{-# LANGUAGE ViewPatterns #-}

-- | A Danwa server that applies Danwa's rules for a post, over Danwa's own wire
-- types: a body whose ids are not Danwa ids is 400, and an author who has not
-- joined the conversation is 422 @participant_not_active@. A stub that accepts
-- anything hid both for as long as this pack has existed.
module DanwaPack.Fixture.Server
  ( DanwaServer,
    PostedMessage (..),
    newDanwaServer,
    danwaApplication,
    openThread,
    startedConversations,
    postedMessages,
    agentParticipant,
    personParticipant,
    threadConversation,
    threadMessage,
    freshConversation,
    postedMessage,
  )
where

import Danwa.Api.Problem (Problem, problem)
import Danwa.Conversation.Api qualified as Conv
import Danwa.Id (ConversationId, MessageId, ParticipantId, conversationIdText, messageIdText, parseConversationId, parseMessageId, participantIdText)
import Danwa.Message.Api qualified as Msg
import Data.Aeson (FromJSON, ToJSON, eitherDecode, encode)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), fromGregorian)
import Network.HTTP.Types (hContentType, mkStatus, status200, status204, status404)
import Network.Wai (Application, Request, Response, pathInfo, requestMethod, responseLBS, strictRequestBody)

newtype DanwaServer = DanwaServer (IORef Conversations)

data Conversations = Conversations
  { active :: !(Map ConversationId (Set ParticipantId)),
    started :: !Int,
    posted :: ![PostedMessage]
  }

-- | A message the server accepted.
data PostedMessage = PostedMessage
  { conversation :: !Text,
    parent :: !(Maybe Text),
    author :: !Text,
    content :: !Text
  }
  deriving stock (Eq, Show)

newDanwaServer :: IO DanwaServer
newDanwaServer = DanwaServer <$> newIORef Conversations {active = Map.empty, started = 0, posted = []}

-- | Put these participants in 'threadConversation', as a mention does.
openThread :: DanwaServer -> [Text] -> IO ()
openThread (DanwaServer state) participants = do
  members <- either (error . Text.unpack) pure (traverse parseParticipant participants)
  atomicModifyIORef' state \Conversations {active, started, posted} ->
    (Conversations {active = Map.insert (valid parseConversationId threadConversation) (Set.fromList members) active, started, posted}, ())
  where
    parseParticipant value = either (Left . Text.pack) Right (eitherDecode (encode value))

startedConversations :: DanwaServer -> IO Int
startedConversations (DanwaServer state) = (.started) <$> readIORef state

-- | The accepted messages, oldest first.
postedMessages :: DanwaServer -> IO [PostedMessage]
postedMessages (DanwaServer state) = reverse . (.posted) <$> readIORef state

agentParticipant, personParticipant, threadConversation, threadMessage, freshConversation, postedMessage :: Text
agentParticipant = "part_01h455vb4pex5vsknk084sn02q"
personParticipant = "part_01h455vb4pex5vsknk084sn02s"
threadConversation = "conv_01h455vb4pex5vsknk084sn02q"
threadMessage = "msg_01h455vb4pex5vsknk084sn02q"

-- | The id of every conversation the server starts.
freshConversation = "conv_01h455vb4pex5vsknk084sn02s"

-- | The id of every message the server accepts.
postedMessage = "msg_01h455vb4pex5vsknk084sn02s"

danwaApplication :: DanwaServer -> Application
danwaApplication (DanwaServer state) incoming respond =
  respond =<< case (requestMethod incoming, pathInfo incoming) of
    ("POST", ["conversations"]) -> withBody incoming \Conv.StartConversationRequest {Conv.startedBy = startedBy, Conv.kind = kind} -> do
      let conversation = valid parseConversationId freshConversation
      change \Conversations {active, started, posted} -> Conversations {active = Map.insert conversation Set.empty active, started = started + 1, posted}
      pure (ok Conv.ConversationResponse {Conv.conversationId = conversation, Conv.status = "active", Conv.kind = kind, Conv.startedBy = startedBy, Conv.parentConversationId = Nothing})
    ("POST", ["conversations", known -> Just conversation, "participants"]) -> withBody incoming \Conv.JoinConversationRequest {Conv.participantId = participant} -> do
      change \Conversations {active, started, posted} -> Conversations {active = Map.insertWith Set.union conversation (Set.singleton participant) active, started, posted}
      pure (responseLBS status204 [] "")
    ("POST", ["conversations", known -> Just conversation, "messages"]) -> postTo conversation Nothing
    ("POST", ["conversations", known -> Just conversation, "messages", either (const Nothing) Just . parseMessageId -> Just parent, "replies"]) -> postTo conversation (Just parent)
    _ -> pure (responseLBS status404 [] "not found")
  where
    known = either (const Nothing) Just . parseConversationId
    change update = atomicModifyIORef' state \current -> (update current, ())

    postTo :: ConversationId -> Maybe MessageId -> IO Response
    postTo conversation parent = withBody incoming \Msg.PostMessageRequest {Msg.author = author, Msg.content = content} -> do
      accepted <- atomicModifyIORef' state \current@Conversations {active, started, posted} ->
        if Set.member author (Map.findWithDefault Set.empty conversation active)
          then
            let message = PostedMessage {conversation = conversationIdText conversation, parent = messageIdText <$> parent, author = participantIdText author, content}
             in (Conversations {active, started, posted = message : posted}, True)
          else (current, False)
      pure
        if accepted
          then
            ok
              Msg.MessageResponse
                { Msg.messageId = valid parseMessageId postedMessage,
                  Msg.conversationId = conversation,
                  Msg.author = author,
                  Msg.content = content,
                  Msg.postedAt = UTCTime (fromGregorian 2026 6 27) 0,
                  Msg.authorPrincipalId = Nothing,
                  Msg.authorPrincipal = Nothing,
                  Msg.authorAttributionStatus = Nothing
                }
          else refused 422 (problem 422 "participant_not_active" "Message author is not an active conversation participant")

withBody :: (FromJSON body) => Request -> (body -> IO Response) -> IO Response
withBody incoming use =
  eitherDecode <$> strictRequestBody incoming >>= \case
    Left _ -> pure (refused 400 (problem 400 "invalid_request_body" "Invalid JSON request body"))
    Right body -> use body

ok :: (ToJSON body) => body -> Response
ok = responseLBS status200 [(hContentType, "application/json")] . encode

refused :: Int -> Problem -> Response
refused status = responseLBS (mkStatus status "") [(hContentType, "application/problem+json")] . encode

valid :: (Text -> Either Text a) -> Text -> a
valid parse = either (error . Text.unpack) id . parse
