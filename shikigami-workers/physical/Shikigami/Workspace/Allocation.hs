-- | Trusted allocation only. The private provider root must be operator-owned
-- and inaccessible to workspace processes. No tool may select these paths.
module Shikigami.Workspace.Allocation (allocateWorkspace, allocateWorkspaceWithCheckpoint, allocateWorkspaceAt, workspaceFiles, workspaceMetadata, workspaceScratch) where

import Control.Exception (IOException, catch)
import Data.Aeson qualified as Aeson
import Data.ByteString.Char8 qualified as Char8
import Data.ByteString.Lazy qualified as Lazy
import Data.Text qualified as Text
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.WorkerSession.Transfer (WorkspaceRef (..))
import Shikigami.Workspace.ContainedFile (FileError (FileUnavailable), ensurePrivateDirectory)
import Shikigami.Workspace.Git (runWorkspaceGit)
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import System.Directory
import System.Exit (ExitCode (..))
import System.FilePath (isAbsolute, (</>))

workspaceFiles :: FilePath -> WorkspaceBinding -> FilePath
workspaceFiles root binding = root </> Text.unpack (workspaceCoordinateText binding.workspace.resource) </> "files"

workspaceMetadata :: FilePath -> WorkspaceBinding -> FilePath
workspaceMetadata root binding = root </> Text.unpack (workspaceCoordinateText binding.workspace.resource) </> "metadata"

workspaceScratch :: FilePath -> WorkspaceBinding -> FilePath
workspaceScratch root binding = root </> Text.unpack (workspaceCoordinateText binding.workspace.resource) </> "scratch"

-- | Populate a fresh staging directory and atomically publish it. Interrupted
-- staging directories are never exposed or reused. A duplicate publication
-- verifies the retained marker and cannot reset already accepted edits.
-- The caller must reserve in Store first and mark ready only after this returns.
allocateWorkspace :: FilePath -> WorkspaceBinding -> AllocationState -> IO (Either WorkspaceError ())
allocateWorkspace = allocateWorkspaceWithCheckpoint (pure ())

-- | Fault-injection boundary after the private copy is complete and before it
-- becomes visible. An asynchronous worker interruption leaves only staging.
allocateWorkspaceWithCheckpoint :: IO () -> FilePath -> WorkspaceBinding -> AllocationState -> IO (Either WorkspaceError ())
allocateWorkspaceWithCheckpoint checkpoint root binding state
  | root /= workspaceLocatorPath binding.storageRoot || binding.workspace.provider /= workspaceCoordinate "shikigami.workspace/1" = pure (Left WorkspaceAllocationRefused)
  | otherwise =
      allocateWorkspaceAt
        checkpoint
        root
        (workspaceCoordinateText binding.workspace.resource)
        (workspaceLocatorPath binding.source)
        (workspaceCoordinateText binding.base)
        (Aeson.toJSON (versionedDigest "shikigami.workspace-allocation/1" (Aeson.toJSON binding)))
        state

-- | Allocate the workspace @resource@ under @root@: a private bare copy of
-- @source@'s objects in @metadata@, @base@ checked out in @files@, and an
-- empty @scratch@. @receipt@ identifies the allocation; a duplicate verifies
-- it and never resets the files. The machine daemon calls this directly,
-- with no central binding.
allocateWorkspaceAt :: IO () -> FilePath -> Text.Text -> FilePath -> Text.Text -> Aeson.Value -> AllocationState -> IO (Either WorkspaceError ())
allocateWorkspaceAt checkpoint root resource sourcePath base receipt state = catch work (\(_ :: IOException) -> pure (Left WorkspaceAllocationRefused))
  where
    destination = root </> Text.unpack resource
    marker = "allocation.json"
    work
      | root == "/" || sourcePath == "/" || not (isAbsolute root) || not (safeResource resource) = pure (Left WorkspaceAllocationRefused)
      | otherwise = do
          canonical <- canonicalizePath root
          source <- canonicalizePath sourcePath
          if canonical /= root || source /= sourcePath || root == source || Text.pack (source <> "/") `Text.isPrefixOf` Text.pack (root <> "/")
            then pure (Left WorkspaceAllocationRefused)
            else do
              createDirectoryIfMissing True root
              private <- ensurePrivateDirectory root
              case private of
                Left _ -> pure (Left WorkspaceAllocationRefused)
                Right () -> do
                  exists <- doesPathExist destination
                  if exists then verify else if state == Ready then pure (Left WorkspaceAllocationRefused) else populate
    verify = do
      linked <- pathIsSymbolicLink destination
      markerLinked <- pathIsSymbolicLink (destination </> marker)
      if linked || markerLinked
        then pure (Left WorkspaceAllocationRefused)
        else do
          actual <- Aeson.decode <$> Lazy.readFile (destination </> marker)
          pure (if actual == Just receipt then Right () else Left WorkspaceBindingConflict)
    populate = do
      -- Verify the exact object type before allocating any mutable repository.
      (status, kind, _) <- git ["-C", sourcePath, "cat-file", "-t", Text.unpack base]
      if status /= ExitSuccess || kind /= "commit\n"
        then pure (Left WorkspaceAllocationRefused)
        else do
          nonce <- UUID.toText <$> UUID.nextRandom
          let staging = root </> ("staging-" <> Text.unpack nonce)
              metadata = staging </> "metadata"
              files = staging </> "files"
              scratch = staging </> "scratch"
          createDirectory staging
          (cloned, _, _) <- git ["clone", "--bare", "--no-hardlinks", "--dissociate", "--", sourcePath, metadata]
          privateMetadata <- if cloned == ExitSuccess then ensurePrivateDirectory metadata else pure (Left FileUnavailable)
          if cloned /= ExitSuccess || privateMetadata /= Right ()
            then pure (Left WorkspaceAllocationRefused)
            else do
              createDirectory files
              createDirectory scratch
              scratchPrivate <- ensurePrivateDirectory scratch
              (checked, _, _) <- git ["--git-dir=" <> metadata, "--work-tree=" <> files, "checkout", "--force", "--detach", Text.unpack base]
              if checked /= ExitSuccess || scratchPrivate /= Right ()
                then pure (Left WorkspaceAllocationRefused)
                else do
                  checkpoint
                  Lazy.writeFile (staging </> marker) (Aeson.encode receipt)
                  catch (renameDirectory staging destination >> pure (Right ())) (\(_ :: IOException) -> verify)
    safeResource value = not (Text.null value) && Text.length value <= 128 && Text.all (\c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) value
    git args = runWorkspaceGit root 65536 args >>= pure . either (const (ExitFailure 1, "", "")) (\bytes -> (ExitSuccess, Char8.unpack bytes, ""))
