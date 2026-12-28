-- | What a pack's interpreter may import beyond "Shikigami.Flow.Sdk"
-- (docs/adr/0129). This module is the whole of @shikigami-core:pack-sdk@.
--
-- A pack's main library depends on this component; its @bodies@ sublibrary
-- does not. That split is the rule that a flow body reaches the world only
-- through capabilities: 'IOE' and 'Store' are nameable here, where the
-- reviewed interpreter lives, and nowhere a body can see.
--
-- The export list is pinned by a golden file and grows by reviewed additions,
-- each for a consumer that exists: a later plan adds the kernel ports and the
-- kernel modules a moved subsystem needs.
module Shikigami.Pack.Sdk
  ( -- * The run a pack interpreter serves
    FlowRunContext (..),
    RunModel (..),
    PackMetrics (..),
    PackGauge (..),
    WatchdogReport (..),
    WatchdogReader,
    PackObservation (..),
    ObservationKind (..),
    ObservationProvider (..),
    ObservationResult (..),

    -- * Admin verbs
    AdminVerb (..),
    AdminContext (..),
    AppEffects,

    -- * Trigger intake
    ScheduleHook (..),
    ScheduleCandidate (..),
    ScheduledAllowance (..),
    StreamHook (..),
    StreamCandidate (..),
    StreamDisposition (..),
    StreamSkip (..),
    StreamEvaluation (..),
    Transaction,

    -- * Pack settings
    PackSetting (..),
    SettingShape (..),
    SettingDefault (..),
    PackSettings,
    PackSecret,
    packSettingValue,
    packSettingText,
    packSettingSecret,
    revealPackSecret,

    -- * Interpreting a pack capability
    IOE,
    liftIO,
    interpret,
    reinterpret,

    -- * The store
    Store,
    StoreError,
    Error,
    runTransaction,
    runTransactionNoRetry,

    -- * Hosting workspaces at a site (plan 122)
    WorkspaceHost (..),
    CapabilityRuntime (..),
    DurableAdapter (..),
    DurableToolContract (..),
    DispatchContext (..),
    OperationContext (..),
    ExecutionSnapshot,
    ExecutionError (..),
    SkillAssignment (..),
    ExecutionSelection (..),
    durableCapabilityRuntime,
    CapabilityDescriptor (..),
    CapabilityToolDescriptor (..),
    CapabilityOperationClass (..),
    CapabilityId,
    CapabilityRevision,
    mkCapabilityId,
    mkCapabilityRevision,
    capabilityIdText,
    RecoveryClass (..),
    ToolInvoiceCost (..),

    -- * The action record
    ActionRecord (..),
    RecordEvent (..),
    RecordEntry,
    TierLabel,
    mkRecordEntry,
    mkRecordKind,
    mkTierLabel,

    -- * Logging
    Logger,
    logDebug,
    logInfo,
    logWarn,
    logError,
  )
where

import Effectful (IOE, liftIO)
import Effectful.Dispatch.Dynamic (interpret, reinterpret)
import Effectful.Error.Static (Error)
import Hasql.Transaction (Transaction)
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction, runTransactionNoRetry)
import Shikigami.App (AppEffects)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), CapabilityId, CapabilityOperationClass (..), CapabilityRevision, CapabilityToolDescriptor (..), capabilityIdText, mkCapabilityId, mkCapabilityRevision)
import Shikigami.Capability.Provider (CapabilityRuntime (..), DurableAdapter (..), DurableToolContract (..), durableCapabilityRuntime)
import Shikigami.Execution.Policy.Types (RecoveryClass (..), ToolInvoiceCost (..))
import Shikigami.Execution.Runner (DispatchContext (..), OperationContext (..))
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.Start (SkillAssignment (..))
import Shikigami.Execution.Transcript (ExecutionError (..), ExecutionSnapshot)
import Shikigami.Flow.Pack (AdminContext (..), AdminVerb (..), FlowRunContext (..), ObservationKind (..), ObservationProvider (..), ObservationResult (..), PackGauge (..), PackMetrics (..), PackObservation (..), PackSetting (..), PackSettings, RunModel (..), ScheduleCandidate (..), ScheduleHook (..), ScheduledAllowance (..), SettingDefault (..), SettingShape (..), StreamCandidate (..), StreamDisposition (..), StreamEvaluation (..), StreamHook (..), StreamSkip (..), WatchdogReader, WatchdogReport (..), packSettingText, packSettingValue)
import Shikigami.Log (Logger, logDebug, logError, logInfo, logWarn)
import Shikigami.Pack.Setting (PackSecret, packSettingSecret, revealPackSecret)
import Shikigami.Record (ActionRecord (..), RecordEntry, RecordEvent (..), TierLabel, mkRecordEntry, mkRecordKind, mkTierLabel)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
