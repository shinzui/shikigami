{-# LANGUAGE ViewPatterns #-}

-- | A Danwa server that applies Danwa's rules for a post, over Danwa's own wire
-- types. A stub that accepts anything hid several of them.
--
-- * A body whose ids are not Danwa ids is 400.
-- * An author who has not joined the conversation is 422
--   @participant_not_active@, and a second join of one participant is 422
--   @command_rejected@.
-- * A repeated operation key returns the first message, or 409
--   @operation_key_conflict@ when the content differs.
-- * A mention wakes only a participant that had joined as an agent, once per
--   message. Any other is dropped without an error.
module DanwaPack.Fixture.Server
  ( DanwaServer,
    PostedMessage (..),
    newDanwaServer,
    danwaApplication,
    openThread,
    startedConversations,
    postedMessages,
    wokenAgents,
    agentParticipant,
    personParticipant,
    threadConversation,
    threadMessage,
    freshConversation,
    postedMessage,
  )
where

import Control.Monad (join)
import Danwa.Api.Problem (Problem, problem)
import Danwa.Conversation.Api qualified as Conv
import Danwa.Embellishment.Api qualified as Emb
import Danwa.Embellishment.ReadModel (EmbellishmentTarget (EmbellishmentTargetMessage))
import Danwa.Id (ConversationId, MessageId, ParticipantId, conversationIdText, messageIdText, parseConversationId, parseEmbellishmentId, parseMessageId, parseParticipantId, participantIdText)
import Danwa.Message.Api qualified as Msg
import Data.Aeson (FromJSON, ToJSON, Value (Null), eitherDecode, encode, object, withObject, (.:), (.=))
import Data.Aeson.Types (parseEither)
import Data.Bifunctor (bimap)
import Data.ByteString.Char8 qualified as ByteString
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), fromGregorian)
import Network.HTTP.Types (hContentType, mkStatus, status200, status204, status404)
import Network.Wai (Application, Request, Response, pathInfo, queryString, requestMethod, responseLBS, strictRequestBody)

newtype DanwaServer = DanwaServer (IORef Conversations)

data Conversations = Conversations
  { -- | Who has joined each conversation, and as which type.
    active :: !(Map ConversationId (Map ParticipantId Text)),
    started :: !Int,
    -- | Newest first.
    accepted :: ![Accepted],
    -- | The message and the agent, newest first.
    woken :: ![(MessageId, ParticipantId)]
  }

data Accepted = Accepted
  { messageId :: !MessageId,
    operationKey :: !(Maybe Text),
    message :: !PostedMessage,
    author :: !ParticipantId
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
newDanwaServer = DanwaServer <$> newIORef Conversations {active = Map.empty, started = 0, accepted = [], woken = []}

-- | Put these agents in 'threadConversation', as a mention does.
openThread :: DanwaServer -> [Text] -> IO ()
openThread (DanwaServer state) participants =
  atomicModifyIORef' state \current ->
    (current {active = Map.insert (valid parseConversationId threadConversation) (Map.fromList [(valid parseParticipantId participant, "agent") | participant <- participants]) current.active}, ())

startedConversations :: DanwaServer -> IO Int
startedConversations (DanwaServer state) = (.started) <$> readIORef state

-- | The accepted messages, oldest first.
postedMessages :: DanwaServer -> IO [PostedMessage]
postedMessages (DanwaServer state) = reverse . fmap (.message) . (.accepted) <$> readIORef state

-- | The agents that mentions woke, each with the message that did, oldest
-- first.
wokenAgents :: DanwaServer -> IO [(Text, Text)]
wokenAgents (DanwaServer state) = reverse . fmap (bimap messageIdText participantIdText) . (.woken) <$> readIORef state

agentParticipant, personParticipant, threadConversation, threadMessage, freshConversation, postedMessage :: Text
agentParticipant = "part_01h455vb4pex5vsknk084sn02q"
personParticipant = "part_01h455vb4pex5vsknk084sn02s"
threadConversation = "conv_01h455vb4pex5vsknk084sn02q"
threadMessage = "msg_01h455vb4pex5vsknk084sn02q"

-- | The id of every conversation the server starts.
freshConversation = "conv_01h455vb4pex5vsknk084sn02s"

-- | The id of the first message the server accepts.
postedMessage = "msg_01h455vb4pex5vsknk084sn02s"

-- | The id of the message accepted after this many others.
messageNumber :: Int -> MessageId
messageNumber earlier = valid parseMessageId (Text.dropEnd 2 postedMessage <> Text.pack [digit (place `div` 32), digit (place `mod` 32)])
  where
    place = 2 * 32 + 25 + earlier
    digit = Text.index "0123456789abcdefghjkmnpqrstvwxyz"

danwaApplication :: DanwaServer -> Application
danwaApplication (DanwaServer state) incoming respond =
  respond =<< case (requestMethod incoming, pathInfo incoming) of
    ("POST", ["conversations"]) -> withBody incoming \Conv.StartConversationRequest {Conv.startedBy = startedBy, Conv.kind = kind} -> do
      let conversation = valid parseConversationId freshConversation
      change \current -> (current {active = Map.insert conversation Map.empty current.active, started = current.started + 1}, ())
      pure (ok Conv.ConversationResponse {Conv.conversationId = conversation, Conv.status = "active", Conv.kind = kind, Conv.startedBy = startedBy, Conv.parentConversationId = Nothing})
    ("POST", ["conversations", known -> Just conversation, "participants"]) -> withBody incoming \Conv.JoinConversationRequest {Conv.participantId = participant, Conv.participantType = kind} ->
      change \current ->
        if Map.member participant (membersOf conversation current)
          then (current, refused 422 (problem 422 "command_rejected" "Command not valid in the current state"))
          else (current {active = Map.insertWith Map.union conversation (Map.singleton participant kind) current.active}, responseLBS status204 [] "")
    ("GET", ["conversations", known -> Just conversation, "messages"]) -> latest conversation <$> readIORef state
    ("POST", ["conversations", known -> Just conversation, "messages"]) -> postTo conversation Nothing
    ("POST", ["conversations", known -> Just conversation, "messages", knownMessage -> Just parent, "replies"]) -> postTo conversation (Just parent)
    ("POST", ["conversations", known -> Just conversation, "messages", knownMessage -> Just message, "embellishments"]) -> withBody incoming (mention conversation message)
    _ -> pure (responseLBS status404 [] "not found")
  where
    known = either (const Nothing) Just . parseConversationId
    knownMessage = either (const Nothing) Just . parseMessageId
    change :: (Conversations -> (Conversations, a)) -> IO a
    change = atomicModifyIORef' state
    membersOf conversation current = Map.findWithDefault Map.empty conversation current.active

    postTo :: ConversationId -> Maybe MessageId -> IO Response
    postTo conversation parent = withBody incoming \(Msg.PostMessageRequestWithOptions author content _ _ operationKey) -> change \current ->
      let message = PostedMessage {conversation = conversationIdText conversation, parent = messageIdText <$> parent, author = participantIdText author, content}
          new = Accepted {messageId = messageNumber (length current.accepted), operationKey, message, author}
          answer entry = ok Msg.MessageResponse {Msg.messageId = entry.messageId, Msg.conversationId = conversation, Msg.author = author, Msg.content = content, Msg.postedAt = postedTime, Msg.authorPrincipalId = Nothing, Msg.authorPrincipal = Nothing, Msg.authorAttributionStatus = Nothing}
       in case [entry | isJust operationKey, entry <- current.accepted, entry.operationKey == operationKey] of
            entry : _
              | entry.message == message -> (current, answer entry)
              | otherwise -> (current, refused 409 (problem 409 "operation_key_conflict" "Operation key already has another request"))
            []
              | Map.member author (membersOf conversation current) -> (current {accepted = new : current.accepted}, answer new)
              | otherwise -> (current, refused 422 (problem 422 "participant_not_active" "Message author is not an active conversation participant"))

    mention conversation message Emb.AddMessageEmbellishmentRequest {Emb.kind = kind, Emb.addedBy = addedBy, Emb.payload = payload} = change \current ->
      let wakes =
            [ (message, recipient)
            | kind == "mention",
              Right recipient <- [parseEither (withObject "mention" (.: "agentParticipantId")) payload],
              Map.lookup recipient (membersOf conversation current) == Just "agent",
              (message, recipient) `notElem` current.woken
            ]
          target = Emb.EmbellishmentResponse {Emb.embellishmentId = valid parseEmbellishmentId "emb_01h455vb4pex5vsknk084sn02q", Emb.target = EmbellishmentTargetMessage message, Emb.kind = kind, Emb.addedBy = addedBy, Emb.payload = payload}
       in (current {woken = wakes <> current.woken}, ok target)

    -- Oldest first, as Danwa lists its last messages.
    latest conversation current =
      ok (object ["edges" .= [object ["cursor" .= messageIdText entry.messageId, "node" .= view entry] | entry <- reverse (take count inConversation)], "pageInfo" .= object ["hasNextPage" .= False, "hasPreviousPage" .= (length inConversation > count), "startCursor" .= Null, "endCursor" .= Null]])
      where
        count = maybe 20 (read . ByteString.unpack) (join (lookup "last" (queryString incoming)))
        inConversation = [entry | entry <- current.accepted, entry.message.conversation == conversationIdText conversation]
        view entry = Msg.MessageView {Msg.messageId = entry.messageId, Msg.author = entry.author, Msg.content = entry.message.content, Msg.postedAt = postedTime, Msg.authorPrincipalId = Nothing, Msg.authorPrincipal = Nothing, Msg.authorAttributionStatus = Nothing}

    postedTime = UTCTime (fromGregorian 2026 6 27) 0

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
