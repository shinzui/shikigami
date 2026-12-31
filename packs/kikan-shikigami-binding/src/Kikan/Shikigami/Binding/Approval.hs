{-# LANGUAGE DataKinds #-}

-- | Human-visible approval asks over Shikigami's authenticated outbound clients.
module Kikan.Shikigami.Binding.Approval
  ( kikanApprovalChannels,
    kizashiChannel,
    kizashiAsk,
    renderApprovalMessage,
  )
where

import Data.Bifunctor (first)
import Kikan.Shikigami.Binding.Output (KikanServices (..), loadKikanServices)
import Kikan.Shikigami.Binding.Output.Config (KizashiConfig (..))
import Kikan.Shikigami.Binding.Output.Http (KikanHttp (..))
import Kikan.Shikigami.Binding.Output.Kizashi (KizashiError (..), postSignal, renderKizashiError)
import Kikan.Shikigami.Binding.Output.Wire (CreateSignalReq (..))
import Kikan.Shikigami.Binding.Outputs (Priority (High), SignalType (AgentRequest), kizashiApprovalChannel)
import Shikigami.Agent.Approval
  ( ApprovalChannel,
    reviewRequestIdText,
  )
import Shikigami.Agent.Approval.Workflow (ApprovalNotificationError (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Approval.Channel (ApprovalChannelAdapter (..), ApprovalChannelRegistration (..), renderApprovalMessage)
import Shikigami.Sink.Http (httpFailureIsPermanent)

kizashiChannel :: ApprovalChannel
kizashiChannel = kizashiApprovalChannel

-- | Asks go through Kizashi only with @approval.channel=kizashi@: the Danwa
-- pack registers the preferred channel. The opaque awakeable token is sent
-- only in the ask; structured logs retain the stable review id instead.
kikanApprovalChannels :: [ApprovalChannelRegistration]
kikanApprovalChannels =
  [ ApprovalChannelRegistration {channel = kizashiChannel, preferred = False, build = \context -> fmap kizashiAsk <$> loadKikanServices context}
  ]

-- | Post the ask as a Kizashi agent request to the default recipient.
kizashiAsk :: KikanServices -> ApprovalChannelAdapter
kizashiAsk services = ApprovalChannelAdapter \reviewId awakeableId deadline request ->
  (() <$) . first classifyKizashi
    <$> postSignal
      services.http.kizashi
      services.kizashi
      CreateSignalReq
        { actor = "shikigami",
          recipient = declarationCoordinateText services.kizashi.defaultRecipient,
          source = "shinzui/shikigami",
          signalType = AgentRequest,
          intent = renderApprovalMessage reviewId awakeableId deadline request,
          priority = High,
          importance = 100,
          contextTags = [reviewRequestIdText reviewId]
        }

classifyKizashi :: KizashiError -> ApprovalNotificationError
classifyKizashi failure = case failure of
  KizashiHttpError httpFailure
    | httpFailureIsPermanent httpFailure -> PermanentNotification (renderKizashiError failure)
    | otherwise -> TransientNotification (renderKizashiError failure)
  KizashiDecodeError _ -> PermanentNotification "kizashi response decode failure"
