{-# LANGUAGE DataKinds #-}

-- | The physical steps of the supervised Linux workspace path (plan 121,
-- Milestone 2): contained files, private records, Git objects, the managed
-- process identity, systemd units and the independent collector.
--
-- Every function takes its directories, target, profile or record
-- explicitly and returns a result or a refusal. None takes an application
-- environment, a pool, a transaction or an authority: this sublibrary
-- cannot name the database. The stock adapters interleave these steps with
-- their store transactions and authorization, so the seam is at that
-- granularity; it never merges steps across one of those points, which
-- keeps every crash window the stock path has.
module Shikigami.Workspace.Physical
  ( -- * Workspace directories
    WorkspaceDirectories (..),
    workspaceDirectories,
    workspaceFiles,
    workspaceMetadata,
    workspaceScratch,
    allocateWorkspace,
    allocateWorkspaceWithCheckpoint,
    allocateWorkspaceAt,

    -- * Contained files
    ContainedFile,
    FileError (..),
    withContainedFile,
    withWorkspaceLock,
    readContainedFile,
    readContainedGitBlob,
    containedTargetIdentity,
    replaceContainedFile,
    replaceContainedFileOwned,
    ensurePrivateDirectory,
    checkPrivateDirectory,
    provisionContainedRoot,
    listContainedFiles,
    cleanupContainedRoot,

    -- * Private records
    RecordError (..),
    readPrivateRecord,
    retainPrivateRecord,

    -- * The managed process identity
    ProvisionError (..),
    ManagedIdentity (..),
    ProvisionMarker (..),
    ManagedAccount (..),
    profileAccount,
    managedName,
    managedComment,
    inspectManagedIdentity,
    createManagedIdentity,
    inspectAccount,
    createAccount,
    readProvisionMarker,
    writeProvisionMarker,

    -- * Git
    runWorkspaceGit,
    runWorkspaceGitInput,
    GitEntry (..),
    GitAuthor (..),
    storeBlob,
    storeTree,
    storeFlatTree,
    storeCommit,
    readHead,
    readCommit,
    readFlatTree,
    readBlob,
    publishCommit,
    verifyPublishedCommit,
    changedPaths,
    objectDiff,
    CapturedTree (..),
    captureGitTree,
    materializeCandidate,
    captureTreeAt,
    planIntegration,

    -- * Supervised processes
    SystemdError (..),
    SystemdProfile (..),
    systemdProfileIdentity,
    systemdPropertiesIdentity,
    systemdBootIdentity,
    startCollector,
    startProcess,
    collectorActive,
    stopProcess,
    CollectorError (..),
    runCollector,
    readCollectorReceipt,
    readCollectorIdentity,
    collectorFailed,
  )
where

import Control.Exception (IOException, catch)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as Bytes
import Data.ByteString.Lazy qualified as Lazy
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Encoding
import Data.Text.Encoding.Error (UnicodeException)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.FormatVersion (FormatVersion)
import Shikigami.Prelude
import Shikigami.Workspace.Allocation
import Shikigami.Workspace.Collector
import Shikigami.Workspace.ContainedFile
import Shikigami.Workspace.Git
import Shikigami.Workspace.GitCapture
import Shikigami.Workspace.GitObjects
import Shikigami.Workspace.Integration (planIntegration)
import Shikigami.Workspace.ProcessPolicy
import Shikigami.Workspace.Systemd
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import System.Exit (ExitCode (..))
import System.IO (IOMode (WriteMode), withFile)
import System.Process (CreateProcess (..), StdStream (..), proc, waitForProcess, withCreateProcess)
import System.Timeout (timeout)

-- | A workspace's three private directories: its files, its metadata (the
-- Git object store and private records) and its scratch space.
data WorkspaceDirectories = WorkspaceDirectories
  { files :: !FilePath,
    metadata :: !FilePath,
    scratch :: !FilePath
  }
  deriving stock (Eq, Show)

-- | The directories of a binding's workspace under its storage root.
workspaceDirectories :: WorkspaceBinding -> WorkspaceDirectories
workspaceDirectories binding =
  let root = workspaceLocatorPath binding.storageRoot
   in WorkspaceDirectories
        { files = workspaceFiles root binding,
          metadata = workspaceMetadata root binding,
          scratch = workspaceScratch root binding
        }

-- | Why a private record could not be read.
data RecordError = RecordFile !FileError | RecordUndecodable
  deriving stock (Eq, Show)

-- | A private JSON record in a directory, at most @limit@ bytes; 'Nothing'
-- when it does not exist.
readPrivateRecord :: (FromJSON a) => FilePath -> Text -> Int -> IO (Either RecordError (Maybe a))
readPrivateRecord directory name limit = do
  loaded <- withContainedFile directory name (readContainedFile limit)
  pure do
    bytes <- either (Left . RecordFile) Right loaded
    traverse (either (const (Left RecordUndecodable)) Right . Aeson.eitherDecodeStrict) bytes

-- | Replace a private JSON record atomically, creating it when absent. The
-- previous record is read, at most @limit@ bytes, to replace it exactly.
retainPrivateRecord :: (ToJSON a) => FilePath -> Text -> Int -> a -> IO (Either FileError ())
retainPrivateRecord directory name limit record = do
  replaced <- withContainedFile directory name \file -> do
    previous <- readContainedFile limit file
    case previous of
      Left err -> pure (Left err)
      Right old -> replaceContainedFile directory file old (Lazy.toStrict (Aeson.encode record))
  pure replaced

data ProvisionError = ProvisionRefused | ProvisionUnavailable | ProvisionUnresolved | ProvisionUnsupported
  deriving stock (Eq, Show)

data ManagedIdentity = IdentityMissing | IdentityGroupOnly | IdentityReady
  deriving stock (Eq, Show)

-- | What provisioning retains in the workspace's metadata: the profile it
-- provisions, the two roots it owns and whether it finished.
data ProvisionMarker = ProvisionMarker
  { format :: !(FormatVersion "workspace-provision"),
    fingerprint :: !(WorkspaceCoordinate "provision-fingerprint"),
    filesTarget :: !(WorkspaceCoordinate "file-target"),
    scratchTarget :: !(WorkspaceCoordinate "file-target"),
    ready :: !ProvisionReadiness
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON)

instance FromJSON ProvisionMarker where
  parseJSON = Aeson.genericParseJSON Aeson.defaultOptions {Aeson.rejectUnknownFields = True}

markerName :: Text
markerName = "profile-provision.json"

readProvisionMarker :: FilePath -> IO (Either ProvisionError (Maybe ProvisionMarker))
readProvisionMarker metadata = either (const (Left ProvisionUnresolved)) Right <$> readPrivateRecord metadata markerName 4096

writeProvisionMarker :: FilePath -> ProvisionMarker -> IO (Either ProvisionError ())
writeProvisionMarker metadata marker = either (const (Left ProvisionUnresolved)) Right <$> retainPrivateRecord metadata markerName 4096 marker

-- | A managed system account: its uid, which is also its gid, and the
-- comment that names what it was made for.
data ManagedAccount = ManagedAccount {userId :: !WorkspaceIdentity, comment :: !Text}
  deriving stock (Eq, Show)

-- | The account a stock process profile provisions.
profileAccount :: ProcessProfile -> ManagedAccount
profileAccount profile = ManagedAccount {userId = profile.userId, comment = managedComment profile}

managedName :: ProcessProfile -> Text
managedName = accountName . profileAccount

accountName :: ManagedAccount -> Text
accountName account = "shikigami-ws-" <> Text.pack (show account.userId)

managedComment :: ProcessProfile -> Text
managedComment profile = "shikigami-ws-" <> Text.drop 7 (versionedDigest "shikigami.workspace-provision/1" (toJSON profile))

inspectManagedIdentity :: ProcessProfile -> IO (Either ProvisionError ManagedIdentity)
inspectManagedIdentity = inspectAccount . profileAccount

createManagedIdentity :: IO (Either ProvisionError ()) -> ProcessProfile -> IO (Either ProvisionError ())
createManagedIdentity authorize = createAccount authorize . profileAccount

-- | How far the account's system user and group exist, read through
-- @getent@. Entries that exist but do not match the account are refused.
inspectAccount :: ManagedAccount -> IO (Either ProvisionError ManagedIdentity)
inspectAccount account = guarded do
  let uid = Text.pack (show account.userId)
      name = accountName account
      lookupEntry kind selected = do
        found <- command "/usr/bin/getent" [kind, Text.unpack selected]
        pure case found of
          Right (ExitFailure 2, Right body) | Text.null body -> Right Nothing
          Right (ExitSuccess, Right body) -> Right (Just (Text.splitOn ":" (Text.strip body)))
          Left err -> Left err
          _ -> Left ProvisionUnavailable
  entries <- sequence <$> traverse (uncurry lookupEntry) [("passwd", uid), ("passwd", name), ("group", uid), ("group", name)]
  case entries of
    Left err -> pure (Left err)
    Right [userById, userByName, groupById, groupByName] -> do
      let validUser = case userById of
            Just [actual, _, user, group, comment, home, shell] -> actual == name && user == uid && group == uid && comment == account.comment && home == "/var/empty" && shell == "/usr/sbin/nologin"
            _ -> False
          validGroup = case groupById of Just [actual, _, group, members] -> actual == name && group == uid && Text.null members; _ -> False
      if all isNothing [userById, userByName, groupById, groupByName]
        then pure (Right IdentityMissing)
        else
          if isNothing userById && isNothing userByName && validGroup && groupById == groupByName
            then pure (Right IdentityGroupOnly)
            else
              if validUser && validGroup && userById == userByName && groupById == groupByName
                then do
                  groups <- command "/usr/bin/id" ["-G", Text.unpack name]
                  pure case groups of
                    Right (ExitSuccess, Right listed) | Text.words listed == [uid] -> Right IdentityReady
                    Left err -> Left err
                    _ -> Left ProvisionRefused
                else pure (Left ProvisionRefused)
    Right _ -> pure (Left ProvisionUnresolved)

-- | Create the account's group, then its user, each only after @authorize@
-- passes, until 'inspectAccount' reports it ready.
createAccount :: IO (Either ProvisionError ()) -> ManagedAccount -> IO (Either ProvisionError ())
createAccount authorize account = guarded do
  let uid = show account.userId
      name = Text.unpack (accountName account)
      effect executable arguments = do
        allowed <- authorize
        case allowed of
          Left err -> pure (Left err)
          Right () -> do
            ran <- command executable arguments
            pure case ran of
              Right (ExitSuccess, _) -> Right ()
              Left err -> Left err
              _ -> Left ProvisionUnresolved
      step check action = do
        state <- inspectAccount account
        case state of
          Left err -> pure (Left err)
          Right current | check current -> action
          Right _ -> pure (Right ())
  created <-
    step (== IdentityMissing) (effect "/usr/sbin/groupadd" ["--gid", uid, name])
      `andThen` step (== IdentityGroupOnly) (effect "/usr/sbin/useradd" ["--system", "--uid", uid, "--gid", uid, "--no-create-home", "--no-user-group", "--home-dir", "/var/empty", "--shell", "/usr/sbin/nologin", "--comment", Text.unpack account.comment, name])
  case created of
    Left err -> pure (Left err)
    Right () -> do
      final <- inspectAccount account
      pure case final of
        Right IdentityReady -> Right ()
        Left err -> Left err
        Right _ -> Left ProvisionUnresolved
  where
    andThen first second = first >>= either (pure . Left) (const second)

-- | Run a system command with a fixed environment and no input, keeping at
-- most 4096 bytes of its output, within five seconds.
command :: FilePath -> [String] -> IO (Either ProvisionError (ExitCode, Either UnicodeException Text))
command executable arguments = do
  result <- timeout 5000000 $ withFile "/dev/null" WriteMode \sink ->
    withCreateProcess ((proc executable arguments) {env = Just [("PATH", "/usr/bin:/bin"), ("LANG", "C")], close_fds = True, std_in = NoStream, std_out = CreatePipe, std_err = UseHandle sink}) \_ output _ process -> case output of
      Nothing -> pure (Left ProvisionUnavailable)
      Just handle -> do
        bytes <- Bytes.hGet handle 4097
        if Bytes.length bytes > 4096
          then pure (Left ProvisionUnresolved)
          else do
            status <- waitForProcess process
            pure (Right (status, Encoding.decodeUtf8' bytes))
  pure (fromMaybe (Left ProvisionUnresolved) result)

guarded :: IO (Either ProvisionError a) -> IO (Either ProvisionError a)
guarded work = catch work (\(_ :: IOException) -> pure (Left ProvisionUnresolved))
