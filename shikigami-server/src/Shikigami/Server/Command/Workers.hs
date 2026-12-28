-- | Bounded operator inspection and explicitly keyed control commands.
-- The protected accepted session supplies scope; CLI text never supplies a root
-- or delegation grant. Objective providers use the configured authority; absent
-- workspace fencing stays unavailable.
module Shikigami.Server.Command.Workers (runWorkersInspect, runWorkersControl, runWorkersSend, runWorkersInterrupt, executeWorkerControl, workerProvider) where

import Control.Monad (void)
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as Lazy
import Data.ByteString.Lazy.Char8 qualified as LazyChar
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Kiroku.Store.Connection (ConnectionSettings, defaultConnectionSettings)
import Shikigami.Agent.Catalog (AgentCatalog (..))
import Shikigami.Agent.Delegate.Context (DelegateCtx (..))
import Shikigami.Agent.Loader (loadAgentsReport, loadedAgents)
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (AppConfig (..), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Authority (Authority)
import Shikigami.Authority.Adapter (AuthorityAdapter)
import Shikigami.Authority.Configured (buildConfiguredAuthority)
import Shikigami.Directory (DirectoryRuntime (..), DirectorySourceRegistration, DirectorySources (..))
import Shikigami.Directory qualified as Directory
import Shikigami.Execution.Identity (OperationId)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Inspection.Operations (WorkerProvider (..), WorkerReview (..))
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Objective.Runtime qualified as Objectives
import Shikigami.StateRevision (StateRevision)
import Shikigami.WorkerSession.Capability
import Shikigami.WorkerSession.Handoff (HandoffReview (..), TransferServices (..))
import Shikigami.WorkerSession.Input (maximumSessionCapacity)
import Shikigami.WorkerSession.Position (MessagePosition)
import Shikigami.WorkerSession.Store qualified as Store
import Shikigami.WorkerSession.Types
import Shikigami.WorkerSession.Workflow (SessionRuntime (..))
import Shikigami.Workflow.Identity (scopedWorkflowId)
import Shikigami.Workspace.TransferClient (configuredWorkspaceTransfers)
import System.Exit (die)

runWorkersInspect :: Text -> MessagePosition -> Int -> Bool -> AppConfig -> IO ()
runWorkersInspect key after limit _asJson config = do
  env <- environment "workers inspect" config
  result <- runAppIO env (Store.inspectSessionPage (workerSessionId key) after limit)
  case result of
    Right (Right (Just page)) -> LazyChar.putStrLn (Aeson.encode page)
    Right (Right Nothing) -> die "worker session was not found"
    _ -> die "worker session inspection was refused; verify the catalog and page bounds"

runWorkersSend :: [AuthorityAdapter] -> [DirectorySourceRegistration] -> Text -> OperationId -> StateRevision "worker-session" -> StateRevision "worker-owner" -> FilePath -> AppConfig -> IO ()
runWorkersSend authorities registrations session key revision epoch path config = do
  instruction <- readInstruction path
  runWorkersControl authorities registrations key (SendWorker (workerSessionId session) revision epoch instruction) config

runWorkersInterrupt :: [AuthorityAdapter] -> [DirectorySourceRegistration] -> Text -> OperationId -> StateRevision "worker-session" -> StateRevision "worker-owner" -> Text -> FilePath -> AppConfig -> IO ()
runWorkersInterrupt authorities registrations session key revision epoch assignment path config = do
  instruction <- readInstruction path
  checkedAssignment <- either (die . Text.unpack) pure (parseAssignmentId assignment)
  runWorkersControl authorities registrations key (InterruptWorker (workerSessionId session) revision epoch checkedAssignment instruction) config

runWorkersControl :: [AuthorityAdapter] -> [DirectorySourceRegistration] -> OperationId -> WorkerCommand -> AppConfig -> IO ()
runWorkersControl authorities registrations key command config = do
  env <- environment "workers control" config
  directory <- Directory.startDirectoryWith (DirectorySources {registrations, settings = config.packSettings}) Log.silentLogger (pure ()) config.directorySettings >>= either (const (die "worker control directory unavailable")) pure
  authorizer <- buildConfiguredAuthority authorities Log.silentLogger config >>= either (die . Text.unpack) pure
  scope <- loadWorkerScope env directory.handle authorizer (sessionOf command) >>= maybe (die "accepted worker admission is unavailable") pure
  agents <- loadedAgents <$> loadAgentsReport config.agentsDirectory
  let configured = Objectives.coordinationHost env config.objectiveSettings directory.handle authorizer agents config.delegationBudget (config.workspaceSettings >>= configuredWorkspaceTransfers)
      host = bindHost configured scope
  result <- executeWorkerControl host authorizer scope key command
  case result of
    Right reply -> LazyChar.putStrLn (Aeson.encode reply)
    Left _ -> die "worker command refused; fresh parent authority and any required objective/workspace providers must be configured"

-- A recorded session supplies its own exact scope. Neither client can
-- create a new task, change the parent identity or mint another root.
loadWorkerScope :: AppEnv -> Directory.DirectoryHandle -> Authority -> WorkerSessionId -> IO (Maybe CoordinationScope)
loadWorkerScope env directory authorizer session = do
  admitted <- runAppIO env do
    Store.inspectSession session >>= \case
      Right (Just (_, binding)) ->
        Store.authorizeSession session binding.parentIdentity (authorizeAdmissionRead authorizer (Directory.identityLifecycleAdmission directory) session binding) >>= \case
          Right access -> Store.loadAdmission access
          Left err -> pure (Left err)
      Right Nothing -> pure (Left SessionMissing)
      Left err -> pure (Left err)
  pure do
    Right (Right admission) <- pure admitted
    memory <- admission.context.sessionId
    let run = CoordinatorRun (scopedWorkflowId ("operator-workers" :| []) session.value) admission.context.identity memory admission.context.executionRootId admission.context.executionPermissions
    pure (CoordinationScope V1 run admission.scope.parent admission.delegator admission.context [WorkerSlot admission.scope.workerKey admission.worker admission.identity admission.objective (Just session)] maximumSessionCapacity admission.maximumAssignments admission.mailboxLimit)

bindHost :: CoordinationHost -> CoordinationScope -> CoordinationHost
bindHost configured scope = CoordinationHost configured.services authority
  where
    run = scope.run
    authority = CoordinationAuthority (\requested -> pure (if requested == run then Right (Just scope) else Left "foreign control scope")) (\requested pinned -> pure (if requested == run && pinned == scopeFingerprint scope then Right scope else Left "control scope unavailable"))

-- The inspection runtime supplies its own bounded mutation pool. The
-- outcome is read back from the session owner's retained evidence.
workerProvider :: [AuthorityAdapter] -> Directory.DirectoryHandle -> AgentCatalog -> AppConfig -> ConnectionSettings -> IO (Maybe WorkerProvider)
workerProvider adapters directory catalog config connection = do
  authority <- buildConfiguredAuthority adapters Log.silentLogger config
  tracer <- noopTracer
  let workspaces = config.workspaceSettings >>= configuredWorkspaceTransfers
      dispatch authorizer store key review = do
        let env = AppEnv connection tracer Nothing (Just store)
            configured = Objectives.coordinationHost env config.objectiveSettings directory authorizer (Map.elems catalog.declarations) config.delegationBudget workspaces
        loadWorkerScope env directory authorizer review.session >>= \case
          Nothing -> pure ()
          Just scope -> do
            let host = bindHost configured scope
            void $ runAppIO env do
              resolveGrant host authorizer scope.run (Just (scopeFingerprint scope)) >>= \case
                Right (Just grant) -> case review.transfer of
                  Nothing -> void (executeCommand host authorizer grant key (CancelWorker review.session review.revision review.epoch))
                  Just transfer -> void (executeReviewedHandoff host authorizer grant key (HandoffReview review.session review.revision review.epoch transfer))
                _ -> pure ()
  pure (either (const Nothing) (Just . WorkerProvider (isJust workspaces) . dispatch) authority)

-- | Qualified hosts use the exact same owner as Flow and Skill calls. The
-- CLI composition uses real objective and configured process-fencing providers.
executeWorkerControl :: CoordinationHost -> Authority -> CoordinationScope -> OperationId -> WorkerCommand -> IO (Either SessionError WorkerReply)
executeWorkerControl host authorizer scope key command = do
  result <- runAppIO host.services.sessions.appEnv do
    resolveGrant host authorizer scope.run (Just (scopeFingerprint scope)) >>= \case
      Right (Just grant) -> executeCommand host authorizer grant key command
      Right Nothing -> pure (Left SessionOwnerRefused)
      Left err -> pure (Left err)
  pure (either (const (Left SessionStorageUnavailable)) id result)

environment :: Text -> AppConfig -> IO AppEnv
environment label config = do
  connection <- revealSecretText <$> requireDatabaseUrl label config
  verifyShikigamiMigrations connection
  tracer <- noopTracer
  pure (AppEnv (defaultConnectionSettings connection) tracer Nothing Nothing)

readInstruction :: FilePath -> IO WorkerInstruction
readInstruction path = do
  bytes <- Lazy.readFile path
  if Lazy.length bytes > 1048576
    then die "worker instruction exceeds 1 MiB"
    else
      either (const (die "invalid closed worker instruction JSON")) pure (Aeson.eitherDecode bytes)

sessionOf :: WorkerCommand -> WorkerSessionId
sessionOf = \case
  FindWorker {} -> error "operator find requires an authoritative objective association"
  SendWorker {sessionId} -> sessionId
  InspectWorker {sessionId} -> sessionId
  ReadWorkerEvents {sessionId} -> sessionId
  ReadWorkerResult {sessionId} -> sessionId
  InterruptWorker {sessionId} -> sessionId
  CancelWorker {sessionId} -> sessionId
  TransferWorker {sessionId} -> sessionId
  ReconcileWorker {sessionId} -> sessionId
  IntegrateWorkerEvents {sessionId} -> sessionId
  ReconcileWorkerCheckpoint {sessionId} -> sessionId
