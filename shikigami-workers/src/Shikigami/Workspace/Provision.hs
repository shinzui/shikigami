{-# LANGUAGE DataKinds #-}

-- | Coupled pre-model provisioning. Reservations and prepared receipts survive
-- interruption; neither expiry nor a failed acknowledgement allocates a new uid.
module Shikigami.Workspace.Provision
  ( ProvisionError (..),
    ManagedIdentity (..),
    ProvisionRuntime (..),
    ProvisionBackend (..),
    nativeProvisionBackend,
    provisionWorkspaceProfile,
  )
where

import Control.Exception (Exception, IOException, catch, throwIO)
import Data.Generics.Labels ()
import Hasql.Transaction (Transaction)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Principal (identityText)
import Shikigami.App (AppEnv, runAppIO)
import Shikigami.Authority (Authority)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (operationIdFromNonEmpty)
import Shikigami.Execution.Resources qualified as Resources
import Shikigami.Execution.ResourcesStore qualified as Roots
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Physical
import Shikigami.Workspace.ProcessPolicy
import Shikigami.Workspace.ProcessProfileStore
import Shikigami.Workspace.Profile (profileStorageSafe, retainedSystemdProfile)
import Shikigami.Workspace.Provider (workspaceProvisionAction)
import Shikigami.Workspace.Store qualified as Store
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value

data ProvisionRuntime = ProvisionRuntime
  { appEnv :: !AppEnv,
    authorizer :: !Authority,
    current :: !(IO (Either Text ())),
    backend :: !ProvisionBackend
  }
  deriving stock (Generic)

data ProvisionBackend = ProvisionBackend
  { bootIdentity :: !(IO (Either SystemdError (WorkspaceCoordinate "boot-id"))),
    inspectIdentity :: !(ProcessProfile -> IO (Either ProvisionError ManagedIdentity)),
    createIdentity :: !(IO (Either ProvisionError ()) -> ProcessProfile -> IO (Either ProvisionError ())),
    tree :: !(Int -> Bool -> ContainedFile -> IO (Either FileError ())),
    afterReady :: !(IO ())
  }
  deriving stock (Generic)

newtype ProvisionAbort = ProvisionAbort ProvisionError deriving stock (Show)

instance Exception ProvisionAbort

nativeProvisionBackend :: ProvisionBackend
nativeProvisionBackend = ProvisionBackend systemdBootIdentity inspectManagedIdentity createManagedIdentity provisionContainedRoot (pure ())

provisionWorkspaceProfile :: ProvisionRuntime -> WorkspaceBinding -> WorkspaceAdmission -> ProcessPolicy -> IdentityRange -> IO (Either ProvisionError ProcessProfile)
provisionWorkspaceProfile runtime binding admission policy pool = protect do
  boot <- runtime.backend.bootIdentity >>= either (const (abort ProvisionUnsupported)) pure
  checkCurrent runtime binding
  (profile, state) <- transact runtime (reserveProcessProfileTx binding (bundleDigest admission.instructions) policy pool) >>= either (const (abort ProvisionRefused)) pure
  _ <- retainedSystemdProfile profile >>= either (const (abort ProvisionUnsupported)) pure
  unless (profileStorageSafe binding profile) (abort ProvisionRefused)
  needFile =<< checkPrivateDirectory (workspaceLocatorPath binding.storageRoot)
  let metadata = workspaceMetadata (workspaceLocatorPath binding.storageRoot) binding
  needFile =<< checkPrivateDirectory metadata
  locked <-
    withWorkspaceLock metadata $
      Right <$> do
        checkCurrent runtime binding
        available <- transact runtime (Store.checkWorkspaceOperationTx binding admission.owner admission.epoch (operationIdFromNonEmpty ('w' :| "orkspace-profile-admission")))
        either (const (abort ProvisionRefused)) pure available
        files <- withContainedFile (workspaceFiles (workspaceLocatorPath binding.storageRoot) binding) ".shikigami-profile-target" \filesRoot ->
          Right <$> do
            scratch <- withContainedFile (workspaceScratch (workspaceLocatorPath binding.storageRoot) binding) ".shikigami-profile-target" \scratchRoot ->
              Right <$> provisionRoots runtime binding admission profile state boot metadata filesRoot scratchRoot
            either (const (abort ProvisionUnresolved)) pure scratch
        either (const (abort ProvisionUnresolved)) pure files
  either (const (abort ProvisionUnresolved)) pure locked

provisionRoots :: ProvisionRuntime -> WorkspaceBinding -> WorkspaceAdmission -> ProcessProfile -> ProfileState -> WorkspaceCoordinate "boot-id" -> FilePath -> ContainedFile -> ContainedFile -> IO ProcessProfile
provisionRoots runtime binding admission profile state boot metadata files scratch = do
  filesTarget <- containedTargetIdentity files >>= either (const (abort ProvisionRefused)) (pure . workspaceCoordinate)
  scratchTarget <- containedTargetIdentity scratch >>= either (const (abort ProvisionRefused)) (pure . workspaceCoordinate)
  action <- either (const (abort ProvisionRefused)) pure (workspaceProvisionAction binding admission profile boot filesTarget scratchTarget)
  principal <- either (const (abort ProvisionRefused)) pure (identityText admission.owner)
  let authorize = protect do
        checkCurrent runtime binding
        runtime.authorizer.decide (declarationCoordinate principal) action >>= either (const (abort ProvisionRefused)) (const (pure ()))
        checkCurrent runtime binding
      fresh = authorize >>= either abort pure
      expected = ProvisionMarker V1 (workspaceCoordinate (versionedDigest "shikigami.workspace-provision/1" (toJSON profile))) filesTarget scratchTarget ProvisionPending
  fresh
  marker <- readMarker metadata
  forM_ marker \old -> unless (old == expected || old == (expected & #ready .~ ProvisionReady)) (abort ProvisionUnresolved)
  identity <- runtime.backend.inspectIdentity profile >>= either abort pure
  case (state, marker) of
    (ProfileReady, Just old) | (provisionReady old.ready) && identity == IdentityReady -> pure profile
    (ProfileReady, _) -> abort ProvisionUnresolved
    (ProfileReserved, Just old) | provisionReady old.ready && identity == IdentityReady -> do
      fresh
      transact runtime (readyProcessProfileTx binding profile) >>= either (const (abort ProvisionUnresolved)) pure
      pure profile
    (ProfileReserved, _) -> do
      when (isNothing marker && identity /= IdentityMissing) (abort ProvisionRefused)
      runtime.backend.tree (workspaceIdentityNumber profile.userId) False files >>= either (const (abort ProvisionRefused)) pure
      runtime.backend.tree (workspaceIdentityNumber profile.userId) False scratch >>= either (const (abort ProvisionRefused)) pure
      when (isNothing marker) (fresh >> writeMarker metadata expected)
      runtime.backend.createIdentity authorize profile >>= either abort pure
      fresh
      runtime.backend.tree (workspaceIdentityNumber profile.userId) True files >>= either (const (abort ProvisionUnresolved)) pure
      fresh
      runtime.backend.tree (workspaceIdentityNumber profile.userId) True scratch >>= either (const (abort ProvisionUnresolved)) pure
      fresh
      writeMarker metadata (expected & #ready .~ ProvisionReady)
      runtime.backend.afterReady
      transact runtime (readyProcessProfileTx binding profile) >>= either (const (abort ProvisionUnresolved)) pure
      pure profile

checkCurrent :: ProvisionRuntime -> WorkspaceBinding -> IO ()
checkCurrent runtime binding = do
  runtime.current >>= either (const (abort ProvisionRefused)) pure
  root <- runAppIO runtime.appEnv (Roots.inspectRoot binding.request.rootId) >>= either (const (abort ProvisionUnavailable)) (either (const (abort ProvisionRefused)) pure)
  now <- getCurrentTime
  either (const (abort ProvisionRefused)) pure (Resources.checkRoot now root.revision root)
  transact runtime (Store.checkWorkspaceOwnerTx binding binding.request.owner binding.request.epoch) >>= either (const (abort ProvisionRefused)) pure

readMarker :: FilePath -> IO (Maybe ProvisionMarker)
readMarker metadata = readProvisionMarker metadata >>= either abort pure

writeMarker :: FilePath -> ProvisionMarker -> IO ()
writeMarker metadata marker = writeProvisionMarker metadata marker >>= either abort pure

transact :: ProvisionRuntime -> Transaction a -> IO a
transact runtime action = runAppIO runtime.appEnv (runTransaction action) >>= either (const (abort ProvisionUnavailable)) pure

needFile :: Either FileError () -> IO ()
needFile = either (const (abort ProvisionUnavailable)) pure

abort :: ProvisionError -> IO a
abort = throwIO . ProvisionAbort

protect :: IO a -> IO (Either ProvisionError a)
protect work = catch (catch (Right <$> work) (\(ProvisionAbort err) -> pure (Left err))) (\(_ :: IOException) -> pure (Left ProvisionUnresolved))
