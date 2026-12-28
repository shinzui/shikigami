-- | The machine pack (MasterPlan 21, ADR 0135): enrolled machines that run
-- governed workspace operations through an outbound daemon.
--
-- The pack value carries the two machine settings and the @machines@ admin
-- verb, and the @machines@ workspace site (plan 122). The gateway and the daemon are role code in the pack's
-- @gateway@ and @daemon@ sublibraries, which this library never imports.
module MachinePack (machinePack) where

import MachinePack.Admin (machinesVerb)
import MachinePack.Metrics (machineGauges)
import MachinePack.Setting (daemonSetting, gatewaySetting, relaySettings)
import MachinePack.Site (machinesSite)
import MachinePack.Store (observeDispatchSites)
import Shikigami.Flow.Sdk

machinePack :: FlowPack
machinePack =
  FlowPackWithServices
    { name = either (error . show) id (parseFlowPackName "machines"),
      flows = [],
      decisionPrograms = [],
      retainedCodecs = [],
      tasks = [],
      settings = [gatewaySetting, daemonSetting] <> relaySettings,
      triggers = noTriggerHooks,
      adminVerbs = [machinesVerb],
      gauges = machineGauges,
      authorities = [],
      outputs = [],
      approvalChannels = [],
      trackerProviders = [],
      conversationChannels = [],
      services = [WorkspaceSiteService machinesSite, ExecutionSiteService observeDispatchSites]
    }
