{-# LANGUAGE DataKinds #-}

-- | The @danwa.conversation@ output client. It posts the rendered behavior output into
-- an existing danwa conversation when a target is present, or starts a fresh thread for
-- ordinary one-shot runs.
--
-- Danwa's ids are checked before anything is sent: a malformed id is a
-- 'DanwaUsageError' that names where the id came from.
module DanwaPack.Output.Client
  ( DanwaError (..),
    danwaErrorIsPermanent,
    runDanwaWithHeaders,
    postText,
    renderDanwaError,
  )
where

import Control.Exception (IOException, try)
import Control.Monad.Except (catchError, throwError)
import Danwa.Api.Problem qualified as Api
import Danwa.Client qualified as Danwa
import Danwa.Conversation.Api qualified as Conv
import Danwa.Id (ConversationId, MessageId, ParticipantId, conversationIdText, messageIdText, parseConversationId, parseMessageId, parseParticipantId)
import Danwa.Message.Api qualified as Msg
import DanwaPack.Outputs (DanwaConversationOutput (..), DanwaTarget (..))
import DanwaPack.Settings (DanwaConfig (..), participantKey)
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Text (encodeToLazyText)
import Data.Bifunctor (first)
import Data.Text qualified as Text
import Data.Text.Lazy qualified as TL
import Network.HTTP.Types (Header, status204)
import Servant.Client (ClientEnv, ClientError (UnsupportedContentType), ClientM, ResponseF (responseStatusCode))
import Shikigami.Agent.DeclarationValue
import Shikigami.Prelude
import Shikigami.Sink.Http (HttpFailure, httpFailureIsPermanent, renderHttpFailure, runTypedClientWithHeaders)
import Shikigami.Sink.Types (DeliveryGuard (..))

data DanwaError
  = -- | No usable answer from Danwa.
    DanwaHttpError !HttpFailure
  | -- | Danwa answered with one of its declared problems.
    DanwaRefusal !Api.Problem
  | DanwaReceiptFailure !Text
  | -- | The request was never sent.
    DanwaUsageError !Text
  deriving stock (Eq, Show)

renderDanwaError :: DanwaError -> Text
renderDanwaError = \case
  DanwaHttpError failure -> renderHttpFailure failure
  DanwaRefusal Api.Problem {Api.status = status, Api.code = code} -> "danwa answered " <> Text.pack (show status) <> " " <> code
  DanwaReceiptFailure detail -> detail
  DanwaUsageError detail -> detail

-- | Whether sending the same request again cannot help.
danwaErrorIsPermanent :: DanwaError -> Bool
danwaErrorIsPermanent = \case
  DanwaHttpError failure -> httpFailureIsPermanent failure
  DanwaRefusal Api.Problem {Api.status = status, Api.retryable = retryable} -> not (retryable || status >= 500)
  DanwaReceiptFailure _ -> False
  DanwaUsageError _ -> True

-- | One Danwa request, with its declared problems read as errors.
request :: ClientEnv -> [Header] -> ClientM (Api.Result a) -> IO (Either DanwaError a)
request clientEnv headers action =
  runTypedClientWithHeaders headers clientEnv action <&> \case
    Left failure -> Left (DanwaHttpError failure)
    Right answer -> first DanwaRefusal case answer of
      Api.Ok value -> Right value
      Api.BadRequest problem -> Left problem
      Api.NotFound problem -> Left problem
      Api.Conflict problem -> Left problem
      Api.Rejected problem -> Left problem
      Api.Internal problem -> Left problem
      Api.Unavailable problem -> Left problem
      Api.MethodNotAllowed problem -> Left problem
      Api.NotAcceptable problem -> Left problem
      Api.UnsupportedMediaType problem -> Left problem
      Api.Unauthorized problem -> Left problem
      Api.Forbidden problem -> Left problem

-- | Where a message goes, in Danwa's own ids.
data Place = Place
  { conversation :: !ConversationId,
    parent :: !(Maybe MessageId)
  }

-- | Read an id, or say which value is not one.
checked :: Text -> (Text -> Either Text id) -> DeclarationCoordinate a -> Either DanwaError id
checked source parse coordinate =
  first (\problem -> DanwaUsageError (source <> " is not a Danwa id: " <> problem)) (parse (declarationCoordinateText coordinate))

configuredAuthor :: DanwaConfig -> Either DanwaError ParticipantId
configuredAuthor config = checked participantKey parseParticipantId config.agentParticipant

checkedPlace :: DanwaTarget -> Either DanwaError Place
checkedPlace DanwaTarget {conversationId, parentMessageId} =
  Place
    <$> checked "the output's thread.conversationId" parseConversationId conversationId
    <*> traverse (checked "the output's thread.parentMessageId" parseMessageId) parentMessageId

-- | Post the behavior output into danwa, with dispatch-scoped propagation
-- headers. The output's own author speaks; without one, the configured
-- participant does.
--
-- The declared @topic@ is honored only when this opens a /fresh/ thread, and
-- then as the first line of the opening message rather than as a conversation
-- attribute — danwa's domain has no topic to set. A reply into an existing
-- thread ignores it by design: the thread already has its context, and
-- re-announcing the topic on every message would be noise.
--
-- In-band was chosen over rejecting the field at validate time because the field
-- has real declarative value — a human opening the thread sees what it is about
-- — and because rejecting it would invalidate manifests that are otherwise
-- correct. What was not an option was continuing to accept it and do nothing.
runDanwaWithHeaders :: ClientEnv -> [Header] -> DanwaConfig -> Maybe DeliveryGuard -> DanwaConversationOutput -> Value -> IO (Either DanwaError (DeclarationCoordinate "danwa-message"))
runDanwaWithHeaders clientEnv headers config receipts DanwaConversationOutput {topic, thread, author = declared} output =
  withChecked ((,) <$> maybe (configuredAuthor config) (checked "the output's author" parseParticipantId) declared <*> traverse checkedPlace thread) \(author, place) -> case place of
    Just existing -> post clientEnv headers author existing (renderDanwaContent output)
    Nothing -> postToFreshConversation clientEnv headers author receipts (withTopicLine topic (renderDanwaContent output))

withChecked :: Either DanwaError a -> (a -> IO (Either DanwaError b)) -> IO (Either DanwaError b)
withChecked value next = either (pure . Left) next value

-- | Prefix the opening message with the declared topic, if there is one.
--
-- An empty topic contributes nothing rather than an empty bracket, so a
-- declaration that omits it reads exactly as it did before.
withTopicLine :: Text -> Text -> Text
withTopicLine topic content
  | Text.null (Text.strip topic) = content
  | otherwise = "[" <> Text.strip topic <> "]\n" <> content

-- | Open a fresh thread, join the configured agent participant, and post one
-- text message. Unlike the sink path this helper owns no outbox receipt: its
-- caller supplies its own durable idempotency identity in the message body.
postText :: ClientEnv -> DanwaConfig -> Text -> IO (Either DanwaError (DeclarationCoordinate "danwa-message"))
postText clientEnv config content =
  withChecked (configuredAuthor config) \author -> postToFreshConversation clientEnv [] author Nothing content

post :: ClientEnv -> [Header] -> ParticipantId -> Place -> Text -> IO (Either DanwaError (DeclarationCoordinate "danwa-message"))
post clientEnv headers author Place {conversation, parent} content =
  request clientEnv headers (maybe Danwa.postMessage (flip Danwa.replyToMessage) parent conversation body)
    <&> fmap (\Msg.MessageResponse {Msg.messageId = posted} -> declarationCoordinate (messageIdText posted))
  where
    body = Msg.PostMessageRequest {Msg.author = author, Msg.content = content, Msg.authorPrincipalId = Nothing}

postToFreshConversation :: ClientEnv -> [Header] -> ParticipantId -> Maybe DeliveryGuard -> Text -> IO (Either DanwaError (DeclarationCoordinate "danwa-message"))
postToFreshConversation clientEnv headers author receipts content =
  guardedConversation >>= \opened ->
    withChecked opened \conversation -> post clientEnv headers author Place {conversation, parent = Nothing} content
  where
    guardedConversation = case receipts of
      Nothing -> startJoinedConversation clientEnv headers author
      Just deliveryGuard ->
        tryIO ((.lookupReceipt) deliveryGuard (declarationCoordinate "conv")) >>= \case
          Left _ -> pure (Left (DanwaReceiptFailure "danwa conversation receipt lookup failed"))
          Right (Just recorded) -> pure (checked "the recorded conversation receipt" parseConversationId recorded)
          Right Nothing ->
            startJoinedConversation clientEnv headers author >>= \started ->
              withChecked started (rememberConversation deliveryGuard)

    rememberConversation deliveryGuard conversation =
      tryIO ((.recordReceipt) deliveryGuard (declarationCoordinate "conv") (declarationCoordinate (conversationIdText conversation))) <&> \case
        Left _ -> Left (DanwaReceiptFailure "danwa conversation receipt write failed")
        Right () -> Right conversation

tryIO :: IO a -> IO (Either IOException a)
tryIO = try

startJoinedConversation :: ClientEnv -> [Header] -> ParticipantId -> IO (Either DanwaError ConversationId)
startJoinedConversation clientEnv headers author =
  request clientEnv headers (Danwa.startConversation start) >>= \started ->
    withChecked started \Conv.ConversationResponse {Conv.conversationId = conversation} ->
      fmap (const conversation) <$> request clientEnv headers (Danwa.joinConversation conversation join' `catchError` joined)
  where
    start = Conv.StartConversationRequest {Conv.startedBy = author, Conv.kind = "thread", Conv.parentConversationId = Nothing}
    join' = Conv.JoinConversationRequest {Conv.participantId = author, Conv.participantType = "agent"}
    -- Danwa answers a join with a bare 204, which its own client refuses for
    -- having no content type.
    joined = \case
      UnsupportedContentType _ response | responseStatusCode response == status204 -> pure (Api.Ok ())
      failure -> throwError failure

renderDanwaContent :: Value -> Text
renderDanwaContent v = case v of
  Object o -> case KeyMap.lookup "reply" o <|> KeyMap.lookup "summary" o of
    Just (String s) -> s
    _ -> compact v
  String s -> s
  _ -> compact v
  where
    compact = TL.toStrict . encodeToLazyText
