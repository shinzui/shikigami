{-# LANGUAGE DataKinds #-}

-- | Capture inputs only after exact admission and settlement. This module is
-- not a capability adapter and cannot publish a commit or grant a process fence.
module Shikigami.Workspace.GitCapture (CapturedTree (..), captureGitTree, captureTreeAt, materializeCandidate) where

import Control.Exception (IOException, catch)
import Control.Monad (foldM)
import Data.ByteString qualified as Bytes
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Prelude (Generic)
import Shikigami.Workspace.Allocation (workspaceFiles, workspaceMetadata)
import Shikigami.Workspace.ContainedFile
import Shikigami.Workspace.GitObjects
import Shikigami.Workspace.ProcessPolicy
import Shikigami.Workspace.Systemd (systemdBootIdentity)
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value
import System.Directory (createDirectory, createDirectoryIfMissing)
import System.FilePath (takeDirectory, (</>))
import System.Posix.Files (setFileMode)
import System.Timeout (timeout)

data CapturedTree = CapturedTree {target :: !(WorkspaceCoordinate "file-target"), tree :: !(WorkspaceCoordinate "git-object"), paths :: !([WorkspaceCoordinate "relative-path"])}
  deriving stock (Eq, Generic)

-- The caller holds the workspace lock and settled-process barrier throughout,
-- and has obtained fresh whole-tree C13 for expectedTarget. The path callback
-- enforces the frozen scoped instruction/operator policy before content reads.
-- V1 requires whole-tree read scope; changed paths still need separate write
-- admission before a commit is planned or HEAD can be published.
captureGitTree :: WorkspaceBinding -> ProcessProfile -> WorkspaceCoordinate "file-target" -> (WorkspaceCoordinate "relative-path" -> IO (Either WorkspaceError ())) -> IO (Either WorkspaceError CapturedTree)
captureGitTree binding profile expectedTarget admitPath
  | not (validProcessProfile profile && profile.bindingDigest == workspaceBindingDigest binding && processPolicyIdentity profile.policy == binding.policyRevision && workspaceCoordinate "" `elem` profile.policy.readPaths) = pure (Left WorkspaceAllocationRefused)
  | otherwise =
      captureTreeAt
        (workspaceLocatorPath binding.storageRoot)
        (workspaceFiles (workspaceLocatorPath binding.storageRoot) binding)
        (workspaceMetadata (workspaceLocatorPath binding.storageRoot) binding)
        (workspaceIdentityNumber profile.userId)
        expectedTarget
        admitPath

-- | Capture the files under @files@, owned by @uid@, as a flat tree in the
-- object store @metadata@, both private under @root@. The files root must
-- still be @expectedTarget@ before and after; @admitPath@ admits each path
-- before its content is read. The machine daemon calls this directly.
captureTreeAt :: FilePath -> FilePath -> FilePath -> Int -> WorkspaceCoordinate "file-target" -> (WorkspaceCoordinate "relative-path" -> IO (Either WorkspaceError ())) -> IO (Either WorkspaceError CapturedTree)
captureTreeAt storage files metadataPath uid expectedTarget admitPath = catch bounded (\(_ :: IOException) -> pure refused)
  where
    bounded = maybe refused id <$> timeout 60000000 capture
    capture = do
      host <- systemdBootIdentity
      case host of
        Left _ -> pure refused
        Right _ -> do
          root <- checkPrivateDirectory storage
          metadata <- checkPrivateDirectory metadataPath
          case root >> metadata of
            Left _ -> pure refused
            Right () -> flatten <$> withContainedFile files ".shikigami-git-target" (\anchor -> Right <$> captureRoot anchor)
    captureRoot anchor = do
      before <- containedTargetIdentity anchor
      if before /= Right (workspaceCoordinateText expectedTarget)
        then pure refused
        else do
          listed <- listContainedFiles uid anchor
          case listed of
            Left _ -> pure refused
            Right entries -> do
              allowed <- sequence <$> traverse (admitPath . workspaceCoordinate . fst) entries
              case allowed of
                Left err -> pure (Left err)
                Right _ -> do
                  objects <- foldM readEntry (Right (0, [])) entries
                  case objects of
                    Left err -> pure (Left err)
                    Right (_, blobs) -> do
                      after <- withContainedFile files ".shikigami-git-target" containedTargetIdentity
                      if after /= before
                        then pure refused
                        else do
                          tree <- storeFlatTree metadataPath (reverse blobs)
                          pure ((\object -> CapturedTree expectedTarget object (map (workspaceCoordinate . fst) entries)) <$> tree)
    readEntry (Left err) _ = pure (Left err)
    readEntry (Right (total, previous)) (path, executable) = do
      captured <- withContainedFile files path (readContainedGitBlob (min 16777216 (67108864 - total)))
      case captured of
        Right (Just bytes) | total + Bytes.length bytes <= 67108864 -> do
          blob <- storeBlob metadataPath bytes
          pure do
            object <- blob
            pure (total + Bytes.length bytes, GitEntry (workspaceCoordinate path) (if executable then GitExecutable else GitRegular) object : previous)
        _ -> pure refused
    flatten value = either (const refused) id value
    refused = Left WorkspaceAllocationRefused

-- The operation directory is supervisor-private. Create the candidate once
-- from verified objects, never via worktree checkout, hooks or filters. A
-- partial copy is unusable and cannot be reused by a subsequent launch.
materializeCandidate :: FilePath -> FilePath -> WorkspaceCoordinate "git-object" -> IO (Either WorkspaceError ())
materializeCandidate metadata directory tree = catch bounded (\(_ :: IOException) -> pure refused)
  where
    root = directory </> "candidate"
    refused = Left WorkspaceAllocationRefused
    bounded =
      maybe refused id
        <$> timeout
          60000000
          ( do
              private <- checkPrivateDirectory directory
              case private of
                Left _ -> pure refused
                Right () -> do
                  entries <- readFlatTree metadata tree
                  case entries of
                    Left _ -> pure refused
                    Right files -> do
                      createDirectory root
                      copied <- foldM copy (Right 0) files
                      case copied of
                        Left _ -> pure refused
                        Right _ -> do
                          setFileMode root 0o555
                          pure (Right ())
          )
    copy (Left err) _ = pure (Left err)
    copy (Right total) entry = do
      blob <- readBlob metadata (min 16777216 (67108864 - total)) entry.objectId
      case blob of
        Right bytes | total + Bytes.length bytes <= 67108864 -> do
          let path = root </> Text.unpack (workspaceCoordinateText entry.name)
              prepare dir
                | dir == root = pure ()
                | otherwise = do
                    prepare (takeDirectory dir)
                    createDirectoryIfMissing False dir
                    setFileMode dir 0o755
          prepare (takeDirectory path)
          Bytes.writeFile path bytes
          setFileMode path (if entry.mode == GitExecutable then 0o555 else 0o444)
          pure (Right (total + Bytes.length bytes))
        _ -> pure (Left WorkspaceAllocationRefused)
