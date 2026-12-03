{-# LANGUAGE DataKinds #-}

-- | The gateway's relay (plan 122, Milestone 2): delivery of queued
-- commands, settlement of receipts, and publication of settled receipts to
-- the executions that dispatched them.
--
-- Each gateway instance holds one @LISTEN shikigami_machine_commands@
-- connection. A notification naming a machine wakes that machine's delivery;
-- a @settled:@ notification wakes publication. Without notifications each
-- loop looks again every @gateway_fallback_seconds@ and never faster. Log
-- events carry the machine name or id and the command id only.
module MachinePack.Relay
  ( relayExtension,
    Relay,
    newRelay,
    relayHooks,
    runRelay,
    runListener,
    runPublication,
    deliveryQueries,
    RelayPublication (..),
    RelayError (..),
    publishMachineReceipt,
  )
where

import Control.Concurrent (forkIO, threadDelay)
import Control.Concurrent.Async (concurrently_, race_)
import Control.Concurrent.STM (TMVar, TVar, atomically, modifyTVar', newEmptyTMVarIO, newTVarIO, readTVar, readTVarIO, takeTMVar, tryPutTMVar)
import Control.Exception (SomeAsyncException, SomeException, bracket, finally, fromException, throwIO, try)
import Control.Monad (forM_, forever, unless, void, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (NominalDiffTime, UTCTime, getCurrentTime)
import Hasql.Connection qualified as Connection
import Hasql.Connection.Settings qualified as Connection.Settings
import Hasql.Notifications (listen, toPgIdentifier, waitForNotifications)
import Hasql.Transaction (Transaction)
import Kiroku.Store.Connection (ConnectionSettingsM (..))
import Kiroku.Store.Transaction (runTransaction)
import MachinePack.Gateway (GatewayExtension, GatewayHooks (..))
import MachinePack.Metrics (countReceipt)
import MachinePack.Protocol
import MachinePack.Setting (RelaySettings (..), relaySettingsFrom)
import MachinePack.Site (machineRevision, refusalMessage, toolOperation)
import MachinePack.Store
import MachinePack.Types
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEnv (..), runAppIO)
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Directory (DirectoryRuntime (..), identityLifecycleAdmission, startDirectory)
import Shikigami.Execution.Coordinate (ToolResultState (..), executionCoordinate, executionCoordinateText)
import Shikigami.Execution.Transcript (OperationOutcome (..), ReplayBlock (..), ToolBinding (..), ToolInvocation (..), ToolOperationInput (..), captureToolOutput)
import Shikigami.Flow.Pack (PackMetrics)
import Shikigami.Log qualified as Log
import Shikigami.WorkerSession.Transfer (FenceOutcome (..))
import Shikigami.Workspace.GitStore qualified as GitStore
import Shikigami.Workspace.Process (ProcessPhase (..))
import Shikigami.Workspace.Protocol (ProcessView (..))
import Shikigami.Workspace.Provider (SiteProcessPhase (..))
import Shikigami.Workspace.Publication (DispatchedTool (..), Publication (..), PublicationError, dispatchedToolRouting, publishToolResult)
import Shikigami.Workspace.Store qualified as Workspace
import Shikigami.Workspace.Types (WorkspaceError)
import Shikumi.Tool (ToolError (..), renderToolError)
import Shikumi.Tool.Output (textToolOutput)
import System.Exit (exitFailure)
import System.Timeout (timeout)

data Relay = Relay
  { logger :: !Log.Logger,
    env :: !AppEnv,
    settings :: !RelaySettings,
    -- | Whether the dispatching identity may still be replayed; publication
    -- reads the model response the tool answered.
    replayAuthority :: !(AgentIdentity -> IO (Either Text ())),
    -- | The delivery wake of each connected session.
    sessions :: !(TVar (Map.Map MachineId (Map.Map MachineSessionId (TMVar ())))),
    publication :: !(TMVar ()),
    queries :: !(TVar Int),
    -- | The pack's counters (plan 123).
    metrics :: !PackMetrics
  }

-- | The relay a gateway runs: its hooks, and the listener and publication
-- beside the sessions. A late receipt is published only for an identity the
-- configured agent directory admits now, as the worker would: a worker
-- run's verified identity, or a local-operator run's compatibility identity
-- when the directory is disabled. The directory refreshes beside the relay.
relayExtension :: GatewayExtension
relayExtension logger env config metrics = do
  DirectoryRuntime {handle, refresher} <-
    startDirectory logger config.directorySettings >>= \case
      Right runtime -> pure runtime
      Left problem -> do
        Log.logError logger "machine.gateway.directory.unavailable" ["reason" .= problem]
        exitFailure
  relay <- newRelay logger env (relaySettingsFrom config.packSettings) (identityLifecycleAdmission handle) metrics
  pure (relayHooks relay, maybe (runRelay relay) (race_ (runRelay relay)) refresher)

newRelay :: Log.Logger -> AppEnv -> RelaySettings -> (AgentIdentity -> IO (Either Text ())) -> PackMetrics -> IO Relay
newRelay logger env settings replayAuthority metrics = do
  sessions <- newTVarIO Map.empty
  publication <- newEmptyTMVarIO
  queries <- newTVarIO 0
  pure Relay {logger, env, settings, replayAuthority, sessions, publication, queries, metrics}

-- | How many delivery queries this relay has run, for the wake bounds.
deliveryQueries :: Relay -> IO Int
deliveryQueries relay = readTVarIO relay.queries

-- | Fences in 'Welcome', receipts settled and acknowledged, and a delivery
-- loop per session once its fences are applied.
relayHooks :: Relay -> GatewayHooks
relayHooks relay =
  GatewayHooks
    { pendingFences = \machine -> either (const []) id <$> commands relay (pendingFencesTx machine),
      onReceipt = receive relay,
      onFenceApplied = applied,
      onSessionStarted = \machine session deliver -> void (forkIO (deliver' machine session deliver))
    }
  where
    -- The row records the fence applied, so no later 'Welcome' sends it.
    applied machine session fence = do
      now <- getCurrentTime
      commands relay (markFenceAppliedTx machine fence now) >>= \case
        Right () -> Log.logInfo relay.logger "machine.relay.fence.applied" ["machine" .= machine, "session" .= session, "workspace" .= fence.workspace, "fencedBelow" .= fence.fencedBelow]
        Left problem -> Log.logWarn relay.logger "machine.relay.fence.unrecorded" ["machine" .= machine, "session" .= session, "reason" .= Text.take 128 (Text.pack (show problem))]
    deliver' machine session deliver =
      try @SomeException (deliveryLoop relay machine session deliver) >>= \case
        Left problem -> Log.logInfo relay.logger "machine.relay.delivery.stopped" ["machine" .= machine, "session" .= session, "reason" .= Text.take 128 (Text.pack (show problem))]
        Right () -> pure ()

-- | The listener and publication, until cancelled.
runRelay :: Relay -> IO ()
runRelay relay = concurrently_ (runListener relay) (runPublication relay)

-- Delivery ---------------------------------------------------------------------------

-- | Send this session what it has not been sent, in enqueue order, until the
-- session closes. A full page is followed at once by the next.
deliveryLoop :: Relay -> MachineId -> MachineSessionId -> (MachineFrame -> IO ()) -> IO ()
deliveryLoop relay machine session deliver = do
  wake <- newEmptyTMVarIO
  -- Fences recorded after 'Welcome', sent once each, before any command.
  sentFences <- newIORef []
  let register = atomically (modifyTVar' relay.sessions (Map.insertWith Map.union machine (Map.singleton session wake)))
      unregister = atomically (modifyTVar' relay.sessions (Map.update (nonEmpty . Map.delete session) machine))
      nonEmpty found = if Map.null found then Nothing else Just found
      loop = do
        open <- store relay (sessionIsOpenTx session)
        case open of
          Right Nothing -> do
            atomically (modifyTVar' relay.queries (+ 1))
            fences <- either (const []) id <$> commands relay (pendingFencesTx machine)
            sent <- readIORef sentFences
            forM_ (filter (`notElem` sent) fences) \fence -> do
              deliver (Fence fence)
              modifyIORef' sentFences (fence :)
              Log.logInfo relay.logger "machine.relay.fence.sent" ["machine" .= machine, "session" .= session, "workspace" .= fence.workspace, "fencedBelow" .= fence.fencedBelow]
            -- A page the store cannot read (an envelope this build cannot
            -- decode, say) delivers nothing and is named, every time.
            page <-
              commands relay (deliverableCommandsTx machine session defaultCommandPage) >>= \case
                Right found -> pure found
                Left problem -> [] <$ Log.logWarn relay.logger "machine.relay.delivery.unavailable" ["machine" .= machine, "error" .= problem]
            forM_ page \envelope -> do
              deliver (Command envelope)
              now <- getCurrentTime
              marked <- commands relay (markDeliveredTx session envelope.commandId now)
              case marked of
                Right () -> Log.logInfo relay.logger "machine.relay.delivered" ["machine" .= machine, "command" .= envelope.commandId]
                Left problem -> Log.logWarn relay.logger "machine.relay.delivery.unmarked" ["machine" .= machine, "command" .= envelope.commandId, "error" .= problem]
            unless (length page == commandPageRows defaultCommandPage) (void (waitFor relay.settings.gatewayFallbackSeconds wake))
            loop
          _ -> pure ()
  bracket register (const unregister) (const loop)

-- Receipts ---------------------------------------------------------------------------

-- | Settle a receipt and acknowledge it after the settlement commits. A
-- partition outcome only the central runtime constructs, and a receipt the
-- store refuses, are not acknowledged, so the daemon keeps them.
receive :: Relay -> MachineId -> MachineSessionId -> ReceiptEnvelope -> IO (Maybe MachineCommandId)
receive relay machine _ envelope = case envelope.outcome of
  Fenced (SupersededAcrossPartition _) -> do
    Log.logWarn relay.logger "machine.relay.forged_partition" ["machine" .= machine, "command" .= envelope.commandId]
    pure Nothing
  _ -> do
    now <- getCurrentTime
    commands relay (settleAndRecord machine envelope now) >>= \case
      Right (NewlySettled state, recorded, class') -> do
        Log.logInfo relay.logger "machine.relay.settled" ["machine" .= machine, "command" .= envelope.commandId, "state" .= commandStateText state]
        forM_ class' \known -> countReceipt relay.metrics known envelope.outcome
        case recorded of
          Just (Right True) -> Log.logInfo relay.logger "machine.relay.effect.recorded" ["machine" .= machine, "command" .= envelope.commandId]
          Just (Left _) -> Log.logWarn relay.logger "machine.relay.effect.mismatch" ["machine" .= machine, "command" .= envelope.commandId]
          _ -> pure ()
        when (state /= CommandUnresolved) (void (atomically (tryPutTMVar relay.publication ())))
        pure (Just envelope.commandId)
      Right (AlreadySettled, _, _) -> pure (Just envelope.commandId)
      Left problem -> do
        Log.logWarn relay.logger "machine.relay.refused" ["machine" .= machine, "command" .= envelope.commandId, "error" .= problem]
        pure Nothing

-- | Settle a command and, in the same transaction, record its effect
-- against what a worker reserved for it: a replacement's receipt, a
-- commit, or a refusal of either. Answers whether an effect was recorded.
-- A receipt that does not answer its reservation still settles the
-- command; the effect stays unsettled, so the workspace admits no other
-- effect until an operator looks. Nothing is recorded for an effect no
-- worker reserved (a local-operator run's) or for an unresolved one.
settleAndRecord :: MachineId -> ReceiptEnvelope -> UTCTime -> Transaction (Either CommandStoreError (SettleOutcome, Maybe (Either WorkspaceError Bool), Maybe OperationClass))
settleAndRecord machine envelope now =
  settleCommandTx machine envelope now >>= \case
    Right (NewlySettled state) -> do
      recorded <- recordEffect envelope
      -- The class the command was enqueued with, for its counter.
      class' <- either (const Nothing) id <$> commandClassTx envelope.commandId
      pure (Right (NewlySettled state, recorded, class'))
    other -> pure ((,Nothing,Nothing) <$> other)

recordEffect :: ReceiptEnvelope -> Transaction (Maybe (Either WorkspaceError Bool))
recordEffect envelope = case (envelope.binding.origin, envelope.outcome) of
  (ToolDispatch _ _ _ _, FileReplaced receipt) -> Just . fmap isJust <$> Workspace.recordSiteFileReceiptTx receipt
  (ToolDispatch operation _ _ _, GitCommitted candidate) -> Just . fmap isJust <$> GitStore.recordSiteGitTx operation (Just candidate)
  -- A commit that found nothing to commit, or a HEAD other than the expected
  -- parent; a status or diff reserved nothing.
  (ToolDispatch operation _ _ _, GitObserved {}) -> Just . fmap isJust <$> GitStore.recordSiteGitTx operation Nothing
  -- A launch's receipt arrives once the process has ended; an unresolved
  -- one stays reserved.
  (ToolDispatch operation _ _ _, ProcessObserved view _)
    | view.phase == ProcessSettled -> Just . fmap isJust <$> Workspace.recordSiteProcessTx operation SiteProcessSettled
    | view.phase == ProcessRefused -> Just . fmap isJust <$> Workspace.recordSiteProcessTx operation SiteProcessRefused
  -- The machine refuses before it changes anything.
  (ToolDispatch operation _ _ _, RefusedByMachine _) -> do
    file <- Workspace.refuseSiteFileTx operation
    git <- GitStore.recordSiteGitTx operation Nothing
    process <- Workspace.recordSiteProcessTx operation SiteProcessRefused
    pure (Just (or <$> sequence [isJust <$> file, isJust <$> git, isJust <$> process]))
  _ -> pure Nothing

-- Publication ---------------------------------------------------------------------------

data RelayPublication
  = -- | A tool command's receipt reached its execution, or waits for the
    -- dispatched attempt to expire.
    ToolPublished !Publication
  | -- | A control command has no execution attempt; it is only marked.
    ControlRecorded
  | -- | Not settled yet, so there is nothing to publish.
    NotSettled
  | AlreadyPublished
  deriving stock (Eq, Show)

data RelayError
  = RelayCommandUnknown
  | RelayStoreUnavailable
  | -- | The command's receipt does not answer a machine-site tool.
    RelayUnanswerable
  | RelayPublicationFailed !PublicationError
  deriving stock (Eq, Show)

-- | Publish one settled command's receipt once: a tool command's through
-- 'publishToolResult', after which it is marked published.
publishMachineReceipt :: AppEnv -> (AgentIdentity -> IO (Either Text ())) -> MachineCommandId -> IO (Either RelayError RelayPublication)
publishMachineReceipt env replayAuthority command =
  runAppIO env (runTransaction (inspectCommandTx command)) >>= \case
    Left _ -> pure (Left RelayStoreUnavailable)
    Right (Left _) -> pure (Left RelayStoreUnavailable)
    Right (Right Nothing) -> pure (Left RelayCommandUnknown)
    Right (Right (Just view))
      | isNothing view.settledAt -> pure (Right NotSettled)
      | isJust view.publishedAt -> pure (Right AlreadyPublished)
      | otherwise -> case (view.envelope.binding.origin, view.outcome) of
          (SiteControl _, _) -> marked ControlRecorded
          (_, Nothing) -> pure (Left RelayUnanswerable)
          (ToolDispatch operationId attemptId claimOwner generation, Just outcome) ->
            dispatchedToolRouting env replayAuthority DispatchedTool {operationId, attemptId, claimOwner, generation, accepts = const True} >>= \case
              Left problem -> pure (Left (RelayPublicationFailed problem))
              Right (routing, tool) -> case answer tool outcome of
                Nothing -> pure (Left RelayUnanswerable)
                Just result ->
                  publishToolResult env routing result >>= \case
                    Left problem -> pure (Left (RelayPublicationFailed problem))
                    Right AwaitingExecutionExpiry -> pure (Right (ToolPublished AwaitingExecutionExpiry))
                    Right published -> marked (ToolPublished published)
  where
    marked result = do
      now <- getCurrentTime
      runAppIO env (runTransaction (markPublishedTx command now)) >>= \case
        Right (Right ()) -> pure (Right result)
        _ -> pure (Left RelayStoreUnavailable)

-- | The tool result a machine-site tool returns for this receipt: the same
-- JSON shape, or the same failure, the waiting tool would have returned.
answer :: ToolOperationInput -> MachineOutcome -> Maybe OperationOutcome
answer tool outcome = do
  (capability, logical) <- machineTool (executionCoordinateText tool.binding.name)
  if tool.binding.revision /= executionCoordinate (capability <> ":" <> machineRevision)
    then Nothing
    else case outcome of
      RefusedByMachine refusal -> Just (failed logical (refusalMessage refusal))
      Unresolved -> Nothing
      _ -> case toolOperation capability logical tool.invocation.arguments of
        Left problem -> Just (failed logical problem)
        Right (_, respond) -> Just case respond outcome of
          Left problem -> failed logical problem
          Right value -> RichToolReturned (captureToolOutput (textToolOutput (Text.Encoding.decodeUtf8 (ByteString.toStrict (Aeson.encode value)))))
  where
    failed logical problem = ToolReturned [TextBlock (renderToolError (ToolRunFailed logical problem))] ToolFailed

-- | The capability and logical tool of a machine-site tool's model-facing name.
machineTool :: Text -> Maybe (Text, Text)
machineTool name = case Text.splitOn "__" name of
  ["overlay", "workspace-read", logical] | logical `elem` ["read", "glob"] -> Just ("workspace.read", logical)
  ["overlay", "workspace-edit", logical] | logical `elem` ["read", "replace"] -> Just ("workspace.edit", logical)
  ["overlay", "workspace-git", logical] | logical `elem` ["status", "diff", "commit"] -> Just ("workspace.git", logical)
  ["overlay", "workspace-exec", "run"] -> Just ("workspace.exec", "run")
  _ -> Nothing

-- | Publish every settled, unpublished command, page by page, on each
-- settlement notification and at least every @gateway_fallback_seconds@.
runPublication :: Relay -> IO ()
runPublication relay = forever do
  page <-
    commands relay (unpublishedSettlementsTx defaultCommandPage) >>= \case
      Right found -> pure found
      Left problem -> [] <$ Log.logWarn relay.logger "machine.relay.publication.unavailable" ["error" .= problem]
  waiting <- fmap or . traverse publishOne $ page
  unless (length page == commandPageRows defaultCommandPage && not waiting) (void (waitFor relay.settings.gatewayFallbackSeconds relay.publication))
  where
    publishOne command =
      publishMachineReceipt relay.env relay.replayAuthority command >>= \case
        Right (ToolPublished AwaitingExecutionExpiry) -> pure True
        Right published -> do
          Log.logInfo relay.logger "machine.relay.published" ["command" .= command, "publication" .= Text.pack (show published)]
          pure False
        Left problem -> do
          Log.logWarn relay.logger "machine.relay.publication.failed" ["command" .= command, "error" .= Text.take 128 (Text.pack (show problem))]
          pure True

-- Notifications ---------------------------------------------------------------------------

-- | Hold the instance's listening connection, waking delivery and
-- publication, and reconnect after every @gateway_fallback_seconds@ when it
-- is lost. The loops do not depend on it.
runListener :: Relay -> IO ()
runListener relay = forever do
  acquired <- Connection.acquire (Connection.Settings.connectionString relay.env.connectionSettings.connString)
  case acquired of
    Left _ -> Log.logWarn relay.logger "machine.relay.listener.unavailable" []
    Right connection ->
      ( do
          listen connection (toPgIdentifier commandsChannel)
          synchronously (waitForNotifications (\_ payload -> notified (Text.Encoding.decodeUtf8Lenient payload)) connection)
      )
        `finally` Connection.release connection
  threadDelay (micro relay.settings.gatewayFallbackSeconds)
  where
    notified payload
      | "settled:" `Text.isPrefixOf` payload = void (atomically (tryPutTMVar relay.publication ()))
      | otherwise = atomically do
          connected <- readTVar relay.sessions
          forM_ (Map.toList connected) \(machine, sessions) ->
            when (machineIdText machine == payload) (forM_ sessions \wake -> void (tryPutTMVar wake ()))

-- Helpers ---------------------------------------------------------------------------------

-- | Run an action and drop a failure of its own, but never a cancellation:
-- a cancelled listener must stop.
synchronously :: IO () -> IO ()
synchronously action =
  try action >>= \case
    Left problem | Just (_ :: SomeAsyncException) <- fromException problem -> throwIO problem
    _ -> pure ()

waitFor :: NominalDiffTime -> TMVar () -> IO (Maybe ())
waitFor seconds wake = timeout (micro seconds) (atomically (takeTMVar wake))

micro :: NominalDiffTime -> Int
micro seconds = ceiling (seconds * 1000000)

-- | A command store call, its refusal named.
commands :: Relay -> Transaction (Either CommandStoreError a) -> IO (Either Text a)
commands relay transaction =
  runAppIO relay.env (runTransaction transaction) >>= \case
    Left _ -> pure (Left "store-unavailable")
    Right (Left problem) -> pure (Left (commandStoreErrorName problem))
    Right (Right value) -> pure (Right value)

store :: Relay -> Transaction (Either MachineStoreError a) -> IO (Either MachineStoreError a)
store relay transaction =
  runAppIO relay.env (runTransaction transaction) >>= \case
    Left err -> pure (Left (MachineCorrupt ("store unavailable: " <> Text.pack (show err))))
    Right value -> pure value
