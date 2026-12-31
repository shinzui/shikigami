{-# LANGUAGE DataKinds #-}

-- | Human-visible approval asks posted as Danwa messages.
module DanwaPack.Approval
  ( danwaApprovalChannels,
    danwaAsk,
  )
where

import DanwaPack.Output (DanwaService (..), loadDanwaService)
import DanwaPack.Output.Client (DanwaError (..), postText, renderDanwaError)
import DanwaPack.Outputs (danwaApprovalChannel)
import Data.Bifunctor (bimap)
import Shikigami.Agent.Approval.Workflow (ApprovalNotificationError (..))
import Shikigami.Approval.Channel (ApprovalChannelAdapter (..), ApprovalChannelRegistration (..), renderApprovalMessage)
import Shikigami.Sink.Http (httpFailureIsPermanent)

-- | Danwa is the preferred channel: a composition that sets no
-- @approval.channel@ asks through it. The opaque awakeable token is sent only
-- in the ask; structured logs retain the stable review id instead.
danwaApprovalChannels :: [ApprovalChannelRegistration]
danwaApprovalChannels =
  [ApprovalChannelRegistration {channel = danwaApprovalChannel, preferred = True, build = \context -> fmap danwaAsk <$> loadDanwaService context}]

-- | Post the ask as a Danwa message.
danwaAsk :: DanwaService -> ApprovalChannelAdapter
danwaAsk service = ApprovalChannelAdapter \reviewId awakeableId deadline request ->
  bimap classifyDanwa (const ()) <$> postText service.client service.config (renderApprovalMessage reviewId awakeableId deadline request)

classifyDanwa :: DanwaError -> ApprovalNotificationError
classifyDanwa failure = case failure of
  DanwaHttpError httpFailure
    | httpFailureIsPermanent httpFailure -> PermanentNotification (renderDanwaError failure)
    | otherwise -> TransientNotification (renderDanwaError failure)
  DanwaReceiptFailure _ -> PermanentNotification "danwa receipt failure"
  DanwaUsageError _ -> PermanentNotification "danwa usage failure"
