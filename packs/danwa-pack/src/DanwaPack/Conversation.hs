{-# LANGUAGE DataKinds #-}

-- | The Danwa conversation channel: Danwa's public
-- addressed-message events start and continue the kernel's conversation loop,
-- and each reply is a @danwa.conversation@ output under the message it answers.
--
-- An agent converses through Danwa by declaring
-- @Trigger.Event { eventType = "danwa.message-addressed-to-agent" }@; a
-- distribution's event consumer reads the topic Danwa publishes them on
-- (@danwa.message-addressed.v1@).
module DanwaPack.Conversation
  ( AddressedMessage (..),
    addressedMessageEventType,
    danwaChannel,
    danwaThreadReader,
    inboundMessage,
  )
where

import DanwaPack.Output (DanwaService (..), loadDanwaService)
import DanwaPack.Output.Client (latestMessages, renderDanwaError)
import DanwaPack.Outputs (DanwaConversationOutput (..), DanwaMention (..), DanwaTarget (..), danwaConversationOutput)
import DanwaPack.Settings (danwaPeers)
import Data.Aeson (withObject, (.:), (.=))
import Data.Aeson qualified as Aeson
import Data.Bifunctor (first)
import Data.Foldable (toList)
import Data.Text qualified as Text
import Shikigami.Agent.Conversation.Channel (ConversationChannel (..), InboundMessage (..))
import Shikigami.Agent.Conversation.Peer (Peer (..), ThreadReader (..))
import Shikigami.Agent.DeclarationValue
import Shikigami.Prelude hiding ((.=))

-- | Danwa's public message-addressed payload.
--
-- This mirrors the public `danwa.message-addressed-to-agent` contract. It
-- deliberately does not expose or depend on Danwa's private event store, read
-- models, outbox table, or database schema.
data AddressedMessage = AddressedMessage
  { conversationId :: !(DeclarationCoordinate "danwa-conversation"),
    messageId :: !(DeclarationCoordinate "danwa-message"),
    parentMessageId :: !(Maybe (DeclarationCoordinate "danwa-message")),
    author :: !(DeclarationCoordinate "danwa-participant"),
    content :: !Text,
    agentParticipantId :: !(DeclarationCoordinate "danwa-participant"),
    embellishmentId :: !(DeclarationCoordinate "danwa-embellishment"),
    mentionedBy :: !(DeclarationCoordinate "danwa-participant"),
    occurredAt :: !UTCTime
  }
  deriving stock (Eq, Show)

instance ToJSON AddressedMessage where
  toJSON msg =
    Aeson.object
      [ "conversationId" .= (.conversationId) msg,
        "messageId" .= (.messageId) msg,
        "parentMessageId" .= (.parentMessageId) msg,
        "author" .= (.author) msg,
        "content" .= (.content) msg,
        "agentParticipantId" .= (.agentParticipantId) msg,
        "embellishmentId" .= (.embellishmentId) msg,
        "mentionedBy" .= (.mentionedBy) msg,
        "occurredAt" .= (.occurredAt) msg
      ]

instance FromJSON AddressedMessage where
  parseJSON =
    withObject "AddressedMessage" \o ->
      AddressedMessage
        <$> o .: "conversationId"
        <*> o .: "messageId"
        <*> o .: "parentMessageId"
        <*> o .: "author"
        <*> o .: "content"
        <*> o .: "agentParticipantId"
        <*> o .: "embellishmentId"
        <*> o .: "mentionedBy"
        <*> o .: "occurredAt"

addressedMessageEventType :: Text
addressedMessageEventType = "danwa.message-addressed-to-agent"

-- | The channel the pack registers.
danwaChannel :: ConversationChannel
danwaChannel =
  ConversationChannelWithPeers
    { name = "danwa",
      eventType = addressedMessageEventType,
      decodeMessage = \payload -> case Aeson.fromJSON payload of
        Aeson.Success addressed -> Right (inboundMessage addressed)
        Aeson.Error problem -> Left ("not a Danwa addressed message: " <> Text.take 256 (Text.pack problem)),
      replyOutput = danwaConversationOutput . replyTo,
      peerReplyOutput = \message peers ->
        danwaConversationOutput
          (replyTo message)
            { mentions =
                -- Whoever wrote the message has posted here, so it has joined.
                [ DanwaMention {participant = retag peer.participant, member = peer.participant == message.author}
                | peer <- toList peers
                ]
            },
      peerDirectory = danwaPeers,
      threadReader = fmap (fmap danwaThreadReader) . loadDanwaService
    }

-- | A reply under the message it answers. Whoever was addressed answers: the
-- mention made that participant a member of the conversation.
replyTo :: InboundMessage -> DanwaConversationOutput
replyTo message =
  DanwaConversationOutput
    { topic = "danwa-conversation",
      thread = Just DanwaTarget {conversationId = retag message.conversationId, parentMessageId = Just (retag message.messageId)},
      author = Just (retag message.agentParticipantId),
      mentions = []
    }

danwaThreadReader :: DanwaService -> ThreadReader
danwaThreadReader service = ThreadReader \conversation count -> first renderDanwaError <$> latestMessages service.client conversation count

retag :: DeclarationCoordinate a -> DeclarationCoordinate b
retag = declarationCoordinate . declarationCoordinateText

-- | The kernel's view of an addressed message. Danwa's embellishment and
-- mention ids stay on Danwa's side: the conversation loop needs neither.
inboundMessage :: AddressedMessage -> InboundMessage
inboundMessage addressed =
  InboundMessage
    { conversationId = retag addressed.conversationId,
      messageId = retag addressed.messageId,
      parentMessageId = retag <$> addressed.parentMessageId,
      author = retag addressed.author,
      content = addressed.content,
      agentParticipantId = retag addressed.agentParticipantId,
      occurredAt = addressed.occurredAt
    }
