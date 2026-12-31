{-# LANGUAGE DataKinds #-}

-- | The configuration of the @danwa.conversation@ output: the public @outputs@
-- sublibrary of the Danwa pack. It depends on the flow SDK only, so a pack's
-- flow bodies can build a Danwa output.
--
-- A declaration names a Danwa output as an 'OutputDecl': a kind and a JSON
-- configuration. This module is the typed form of that configuration and the
-- one place that converts between the two. The configuration also /directs/ the
-- post, by naming the @thread@ it replies in and its @author@. The kernel never reads it; the
-- adapter does.
module DanwaPack.Outputs
  ( danwaConversationKind,
    danwaApprovalChannel,
    DanwaConversationOutput (..),
    DanwaTarget (..),
    DanwaMention (..),
    danwaConversationOutput,
    decodeDanwaConversationOutput,
    danwaOutputErrors,
    inThread,
  )
where

import Data.Aeson (Value (..), object, withObject, (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseEither)
import Data.Text qualified as Text
import Shikigami.Agent.DeclarationValue
import Shikigami.Flow.Sdk (ApprovalChannel, OutputDecl (..), OutputKind, mkApprovalChannel, mkOutputKind, outputKindText)
import Shikigami.Prelude hiding ((.=))

danwaConversationKind :: OutputKind
danwaConversationKind = either (error . Text.unpack) id (mkOutputKind "danwa.conversation")

-- | The pack's approval channel, by name: a body that must ask through Danwa
-- names it; any other ask names the composition's configured channel.
danwaApprovalChannel :: ApprovalChannel
danwaApprovalChannel = either (error . Text.unpack) id (mkApprovalChannel "danwa")

-- | A concrete Danwa thread target. A parent message id means "reply under
-- that message"; absent parent means "post a top-level message in the
-- conversation".
data DanwaTarget = DanwaTarget
  { conversationId :: !(DeclarationCoordinate "danwa-conversation"),
    parentMessageId :: !(Maybe (DeclarationCoordinate "danwa-message"))
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | An agent the post wakes, by mentioning it on the posted message.
data DanwaMention = DanwaMention
  { participant :: !(DeclarationCoordinate "danwa-participant"),
    -- | Whether it is known to have joined the conversation. Danwa drops a
    -- mention of anyone else without an error, so the post joins them first.
    member :: !Bool
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | A Danwa post: into @thread@ when it is set, otherwise into a fresh
-- thread whose opening line is the topic.
data DanwaConversationOutput = DanwaConversationOutput
  { topic :: !Text,
    thread :: !(Maybe DanwaTarget),
    -- | The Danwa participant who speaks. Absent means the participant this
    -- deployment is configured with, @sinks.danwa.agent_participant@.
    author :: !(Maybe (DeclarationCoordinate "danwa-participant")),
    -- | Agents to wake. Usually none.
    mentions :: ![DanwaMention]
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON DanwaConversationOutput where
  toJSON DanwaConversationOutput {topic, thread, author, mentions} =
    object (["topic" .= topic] <> ["thread" .= value | Just value <- [thread]] <> ["author" .= value | Just value <- [author]] <> ["mentions" .= mentions | not (null mentions)])

instance FromJSON DanwaConversationOutput where
  parseJSON = withObject "danwa.conversation" \fields ->
    DanwaConversationOutput <$> (fromMaybe "" <$> fields .:? "topic") <*> fields .:? "thread" <*> fields .:? "author" <*> (fromMaybe [] <$> fields .:? "mentions")

danwaConversationOutput :: DanwaConversationOutput -> OutputDecl
danwaConversationOutput = OutputDecl danwaConversationKind . Aeson.toJSON

-- | Read the output's configuration as its typed form.
decodeDanwaConversationOutput :: Value -> Either Text DanwaConversationOutput
decodeDanwaConversationOutput config = case parseEither Aeson.parseJSON config of
  Left problem -> Left ("output " <> outputKindText danwaConversationKind <> ": " <> Text.pack problem)
  Right value -> Right value

-- | What no runtime can fix in a Danwa output's configuration: it does not
-- decode. Any other output has no errors here.
danwaOutputErrors :: OutputDecl -> [Text]
danwaOutputErrors OutputDecl {kind, config}
  | kind == danwaConversationKind = either pure (const []) (decodeDanwaConversationOutput config)
  | otherwise = []

-- | Post a Danwa output into this thread. Any other output is returned
-- unchanged.
inThread :: DanwaTarget -> OutputDecl -> OutputDecl
inThread target decl@OutputDecl {kind, config}
  | kind == danwaConversationKind, Object fields <- config = OutputDecl {kind, config = Object (KeyMap.insert "thread" (Aeson.toJSON target) fields)}
  | otherwise = decl
