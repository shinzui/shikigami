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
    standaloneDanwaPack,
    danwaPackName,
  )
where

import DanwaPack.Approval (danwaApprovalChannels)
import DanwaPack.Authority (danwaGrantsAuthority)
import DanwaPack.Conversation (danwaChannel)
import DanwaPack.Output (danwaOutputRegistrations)
import DanwaPack.Settings (danwaSettings)
import Shikigami.Authority.Adapter (AuthorityAdapter)
import Shikigami.Flow.Sdk

danwaPackName :: FlowPackName
danwaPackName = either (error . show) id (parseFlowPackName "danwa")

-- | For a distribution that brings its own authority, or needs none.
danwaPack :: FlowPack
danwaPack = packWith []

-- | For a distribution with no authority service: 'danwaPack' with the
-- @danwa-grants@ authority. Do not compose it beside a real authority.
standaloneDanwaPack :: FlowPack
standaloneDanwaPack = packWith [danwaGrantsAuthority]

packWith :: [AuthorityAdapter] -> FlowPack
packWith authorities =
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
      authorities,
      outputs = danwaOutputRegistrations,
      approvalChannels = danwaApprovalChannels,
      trackerProviders = [],
      conversationChannels = [danwaChannel],
      services = []
    }
