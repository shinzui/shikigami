-- | The Danwa pack: the one pack that knows Danwa, the conversation service
-- (@mori://shinzui/danwa@).
--
-- The kernel owns the ports (outputs, approval channels, conversation
-- channels); this pack registers the Danwa adapter behind each one. It uses no
-- Kikan service, so any distribution can compose it. The Kikan distribution
-- composes it beside the Kikan binding, which keeps the mapping of
-- @danwa.conversation@ to a Kikan-En action.
module DanwaPack
  ( danwaPack,
    danwaPackName,
  )
where

import DanwaPack.Approval (danwaApprovalChannels)
import DanwaPack.Conversation (danwaChannel)
import DanwaPack.Output (danwaOutputRegistrations)
import DanwaPack.Settings (danwaSettings)
import Shikigami.Flow.Sdk

danwaPackName :: FlowPackName
danwaPackName = either (error . show) id (parseFlowPackName "danwa")

danwaPack :: FlowPack
danwaPack =
  FlowPackWithServices
    { name = danwaPackName,
      flows = [],
      decisionPrograms = [],
      retainedCodecs = [],
      tasks = [],
      settings = danwaSettings,
      triggers = noTriggerHooks,
      adminVerbs = [],
      gauges = [],
      authorities = [],
      outputs = danwaOutputRegistrations,
      approvalChannels = danwaApprovalChannels,
      trackerProviders = [],
      conversationChannels = [danwaChannel],
      services = []
    }
