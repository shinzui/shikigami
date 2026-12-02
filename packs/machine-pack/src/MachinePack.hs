-- | The machine pack (MasterPlan 21, ADR 0135): enrolled machines that run
-- governed workspace operations through an outbound daemon.
--
-- The pack value carries the two machine settings. Plan 119's later
-- milestones add the enrollment verbs; plan 122 adds the workspace site
-- registration. The gateway and the daemon are role code in the pack's
-- @gateway@ and @daemon@ sublibraries, which this library never imports.
module MachinePack (machinePack) where

import MachinePack.Setting (daemonSetting, gatewaySetting)
import Shikigami.Flow.Sdk

machinePack :: FlowPack
machinePack =
  FlowPack
    { name = either (error . show) id (parseFlowPackName "machines"),
      flows = [],
      decisionPrograms = [],
      retainedCodecs = [],
      tasks = [],
      settings = [gatewaySetting, daemonSetting],
      triggers = noTriggerHooks,
      adminVerbs = [],
      gauges = [],
      authorities = [],
      outputs = [],
      approvalChannels = [],
      trackerProviders = [],
      conversationChannels = []
    }
