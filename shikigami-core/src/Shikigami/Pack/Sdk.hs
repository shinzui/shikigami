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
    ExecutionSnapshot,
    ExecutionError (..),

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
import Shikigami.Capability.Provider (CapabilityRuntime (..), DurableAdapter (..), DurableToolContract (..))
import Shikigami.Execution.Runner (DispatchContext (..))
import Shikigami.Execution.Transcript (ExecutionError (..), ExecutionSnapshot)
import Shikigami.Flow.Pack (AdminContext (..), AdminVerb (..), FlowRunContext (..), PackGauge (..), PackMetrics (..), PackSetting (..), PackSettings, RunModel (..), ScheduleCandidate (..), ScheduleHook (..), ScheduledAllowance (..), SettingDefault (..), SettingShape (..), StreamCandidate (..), StreamDisposition (..), StreamEvaluation (..), StreamHook (..), StreamSkip (..), packSettingText, packSettingValue)
import Shikigami.Log (Logger, logDebug, logError, logInfo, logWarn)
import Shikigami.Pack.Setting (PackSecret, packSettingSecret, revealPackSecret)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
