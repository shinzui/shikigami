-- | The watchdog as a flow pack: one advisory sweep per scheduled tick over
-- active work, read-only, with no authority to intervene (ADR-118).
--
-- The pack contributes the @watchdog-sweep@ flow and its drift assessment
-- program, the @watchdog@ setting, a schedule hook that funds each tick from
-- the operator's allowance (ADR-119), the @watchdog@ operator verbs and the
-- sweep-age gauge.
module FlowPack.Watchdog (watchdogPack) where

import Data.Maybe (isJust)
import FlowPack.Watchdog.Admission (watchdogScheduleHook)
import FlowPack.Watchdog.Command (watchdogVerb)
import FlowPack.Watchdog.Inspection
import FlowPack.Watchdog.Ledger qualified as Ledger
import FlowPack.Watchdog.Program.Drift (driftProgram)
import FlowPack.Watchdog.Runtime (sweepAgeGauge, watchdogSweepFlow)
import FlowPack.Watchdog.Setting (watchdogSetting, watchdogSettingsFrom)
import FlowPack.Watchdog.Settings (WatchdogSettings (..))
import FlowPack.Watchdog.Store qualified as Store
import FlowPack.Watchdog.Types (episodeIdText)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), Trigger (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Duration (remainingDuration)
import Shikigami.Flow.Sdk
import Shikigami.Flow.Sdk.Program
import Shikigami.Pack.Sdk (PackSettings, WatchdogReader, WatchdogReport (..))
import Shikigami.Trigger.Schedule (cronExpressionText, parseCron)

watchdogPack :: FlowPack
watchdogPack =
  FlowPackWithServices
    { name = either (error . show) id (parseFlowPackName "watchdog"),
      flows = [watchdogSweepFlow],
      decisionPrograms = [SomeProgram driftProgram],
      retainedCodecs = [retainedCodec driftProgram],
      tasks = [],
      settings = [watchdogSetting],
      triggers = noTriggerHooks {schedule = Just watchdogScheduleHook},
      adminVerbs = [watchdogVerb],
      gauges = [sweepAgeGauge],
      authorities = [],
      outputs = [],
      approvalChannels = [],
      trackerProviders = [],
      conversationChannels = [],
      services = [WatchdogService observeWatchdog]
    }

-- Use the same clock grace as the operator command. A failed or unfinished
-- attempt does not move the last completed sweep's deadline.
observeWatchdog :: PackSettings -> [AgentDecl] -> WatchdogReader
observeWatchdog settings declarations now =
  case (watchdogSettingsFrom settings, [agent.trigger | agent <- declarations, Flow {name} <- [agent.behavior], name == declarationCoordinate "watchdog-sweep"]) of
    (Just policy, [Schedule {cron}]) | Right schedule <- parseCron (cronExpressionText cron) -> do
      inspection <- Store.inspectWatchdog policy.principal policy.scope
      episodes <- Store.listEpisodes policy.principal policy.scope (EpisodeFilter True Nothing) Nothing 100
      pure case (inspection, episodes) of
        (Right view, Right rows) ->
          let verdict = overdueVerdict schedule (remainingDuration 60) now view.lastCompletedSweep
              overdue = case verdict of SweepOverdue at -> Just at; _ -> Nothing
              complete = isJust (view.coverage >>= (.lastPassCompletedAt)) && fromIntegral (length rows) == view.openEpisodes && verdict == SweepFresh
              findings = [(episodeIdText row.episodeId, Ledger.kindText row.kind, row.openedAt) | row <- rows]
           in Just (WatchdogReport ((.openedAt) <$> view.latestAttempt) (view.lastCompletedSweep >>= (.completedAt)) overdue complete findings)
        _ -> Nothing
    _ -> pure Nothing
