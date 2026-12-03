{-# LANGUAGE DataKinds #-}

-- | The local-host backend (plan 121, Milestone 1): provisioning, reads,
-- edits and Git in a separate worktree per workspace, on every platform.
-- Process tools and integration are refused.
--
-- A workspace's worktree is made by @git worktree add@ from the commit its
-- base names in the hosted repository's object store, on the branch
-- @shikigami/<agent>/<key>@ under @<state>/host/worktrees/@. It has its own
-- index, so nothing the operator changed but did not commit reaches it.
-- Every Git invocation disables hooks, the file-system monitor and commit
-- signing, so no program the policy did not admit runs.
module MachinePack.Host.Local
  ( LocalHostSettings (..),
    localHostBackend,
    machineGitOptions,
    hostRoot,
  )
where

import Control.Exception (IOException, try)
import Data.ByteString qualified as ByteString
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import MachinePack.Admission (AdmissionState (..), AdmittedCommand)
import MachinePack.Bounds (contentBytes)
import MachinePack.Durable (publishFile)
import MachinePack.Host (Backend (..), Execution (..))
import MachinePack.Ledger (Ledger, admissionState, workspaceKey)
import MachinePack.Policy (HostedRepository (..))
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (operationIdText)
import Shikigami.Trust.LocalOperator.Approvals (WorkspacePlacement (SeparateWorktree))
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..))
import Shikigami.Workspace.Instructions (bundleDigest, mkInstructionBundle)
import Shikigami.Workspace.Launch (worktreeRoot, worktreeRootPath)
import Shikigami.Workspace.Local.Steps
import Shikigami.Workspace.Local.Worktree (GitOptions (..), RunWorktree (..), WorktreeAt (..), WorktreeError (..), openWorktreeAt, repositoryDirectory)
import Shikigami.Workspace.Provider (FileReceipt (..), ReceiptState (..), Replacement (..), contentDigest)
import Shikigami.Workspace.Value (capturedBytesNumber, outputTruncation, workspaceCoordinate, workspaceCoordinateText)
import System.Directory (createDirectoryIfMissing, removePathForcibly)
import System.FilePath ((</>))

data LocalHostSettings = LocalHostSettings
  { stateDirectory :: !FilePath,
    ledger :: !Ledger,
    machine :: !MachineId
  }

-- | Hooks, the file-system monitor and commit signing off.
machineGitOptions :: GitOptions
machineGitOptions = GitOptions ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "commit.gpgsign=false"]

-- | Where the host keeps worktrees and instruction digests, apart from the
-- ledger's files.
hostRoot :: FilePath -> FilePath
hostRoot stateDirectory = stateDirectory </> "host"

-- | The largest file a read loads to digest it.
readableBytes :: Int
readableBytes = 64 * 1048576

localHostBackend :: LocalHostSettings -> Backend
localHostBackend settings =
  Backend
    { containment = NoProcessProfile,
      run = fmap Finished . runLocal settings,
      -- Nothing the local-host backend starts outlives its command.
      resume = const (pure Nothing),
      settle = \_ -> pure (Right ())
    }

runLocal :: LocalHostSettings -> AdmittedCommand -> IO MachineOutcome
runLocal settings command = case envelope.operation of
  Provision _ -> provision
  ReadFile path captured -> inWorktree \root ->
    checkedPath root (workspaceCoordinateText path) >>= \case
      Left _ -> pure (RefusedByMachine PathUnavailable)
      Right relative ->
        readWorktreeFile root readableBytes relative >>= \case
          Left _ -> pure (RefusedByMachine PathUnavailable)
          Right bytes -> do
            let limit = bound captured
            pure case boundedContent (ByteString.take limit bytes) of
              Right content -> FileRead (contentDigest (Text.Encoding.decodeUtf8Lenient bytes)) content (outputTruncation (ByteString.length bytes > limit))
              Left _ -> Unresolved
  ListFiles prefix captured -> inWorktree \root ->
    listWorktreeFiles machineGitOptions root (workspaceCoordinateText prefix) (bound captured) >>= \case
      Left _ -> pure Unresolved
      Right (names, more) -> pure (FilesListed (workspaceCoordinate <$> names) (outputTruncation more))
  ReplaceFile replacement -> dispatched \operationId attemptId generation -> inWorktree \root ->
    checkedPath root (workspaceCoordinateText replacement.path) >>= \case
      Left _ -> pure (RefusedByMachine PathUnavailable)
      Right relative ->
        retainedInstructions >>= \case
          Nothing -> pure Unresolved
          Just instructionDigest -> do
            let wanted = Text.Encoding.encodeUtf8 replacement.content
            replaceWorktreeFile digestText root relative (workspaceCoordinateText <$> replacement.expected) wanted >>= \case
              Left _ -> pure Unresolved
              Right result ->
                pure
                  ( FileReplaced
                      FileReceipt
                        { operationId,
                          attemptId,
                          generation,
                          fingerprint = workspaceCoordinate (versionedDigest "shikigami.machine-replacement/1" (binding.bindingDigest, operationId, replacement)),
                          bindingDigest = binding.bindingDigest,
                          instructionDigest = workspaceCoordinate instructionDigest,
                          path = replacement.path,
                          target = workspaceCoordinate (Text.pack relative),
                          expected = replacement.expected,
                          result = case result of
                            ReplaceConflict current -> workspaceCoordinate (maybe (digestText ByteString.empty) id current)
                            _ -> contentDigest replacement.content,
                          state = case result of
                            ReplaceConflict _ -> EditRefused
                            _ -> EditApplied
                        }
                  )
  GitStatus -> inWorktree \root -> observed root Nothing
  GitDiff captured -> inWorktree \root ->
    worktreeDiff machineGitOptions root (bound captured) >>= \case
      Left _ -> pure Unresolved
      Right (bytes, _) -> either (const (pure Unresolved)) (observed root . Just) (boundedContent bytes)
  GitCommit request -> dispatched \operationId _ _ -> inWorktree \root ->
    commitWorktree
      machineGitOptions
      root
      CommitRequest
        { expectedParent = workspaceCoordinateText request.expectedParent,
          message = workspaceCoordinateText request.message,
          operation = operationIdText operationId,
          trailers = [("Shikigami-Agent", agentNameText binding.principal), ("Shikigami-Machine", machineIdText settings.machine)]
        }
      >>= \case
        Left _ -> pure Unresolved
        Right (Committed result) -> pure (GitCommitted GitCandidate {parent = workspaceCoordinate result.parent, tree = workspaceCoordinate result.tree, result = workspaceCoordinate result.commit, paths = workspaceCoordinate <$> result.paths})
        -- Not committed: the machine reports what it sees instead.
        Right (ParentMoved _) -> observed root Nothing
        Right (NothingToCommit _) -> observed root Nothing
  Cleanup -> do
    let path = worktreesRoot </> repositoryDirectory repository.identity </> Text.unpack key
        worktree = RunWorktree {repository = repository.identity, source = repository.source, root = worktreeRoot path, branch = "", base = "", placement = SeparateWorktree, suffix = key}
    removeWorktree machineGitOptions worktree >>= \case
      Left _ -> pure Unresolved
      Right () -> do
        removePathForcibly instructionsFile
        pure CleanedUp
  LaunchProcess _ _ -> pure (RefusedByMachine UnqualifiedContainment)
  ObserveProcess -> pure (RefusedByMachine UnqualifiedContainment)
  CancelProcess -> pure (RefusedByMachine UnqualifiedContainment)
  Integrate _ -> pure (RefusedByMachine (OutsidePolicy IntegrationClass))
  -- The host answers these itself.
  FenceOwner _ -> pure (RefusedByMachine MalformedCommand)
  AdmitWrite _ -> pure (RefusedByMachine MalformedCommand)
  where
    envelope = command.envelope
    binding = envelope.binding
    repository = command.repository
    key = Text.pack (take 32 (workspaceKey binding.workspace))
    worktreesRoot = hostRoot settings.stateDirectory </> "worktrees"
    instructionsDirectory = hostRoot settings.stateDirectory </> "instructions"
    instructionsFile = instructionsDirectory </> workspaceKey binding.workspace
    digestText = workspaceCoordinateText . contentDigest . Text.Encoding.decodeUtf8Lenient
    bound captured = fromIntegral (min (capturedBytesNumber captured) (fromIntegral contentBytes))
    worktreeAt base = WorktreeAt {stateDirectory = hostRoot settings.stateDirectory, agent = binding.principal, key, repository = repository.identity, source = repository.source, base, git = machineGitOptions}

    -- A tool's receipt carries its dispatch's coordinates; a site-control
    -- origin cannot ask for one.
    dispatched use = case binding.origin of
      ToolDispatch operationId attemptId _ generation -> use operationId attemptId generation
      SiteControl _ -> pure (RefusedByMachine MalformedCommand)

    -- Every command after provisioning carries the provisioned commit.
    inWorktree use = case binding.base of
      Nothing -> pure (RefusedByMachine MalformedCommand)
      Just commit ->
        openWorktreeAt (worktreeAt (workspaceCoordinateText commit)) >>= \case
          Left _ -> pure Unresolved
          Right worktree -> use (worktreeRootPath worktree.root)

    observed root diff =
      worktreeStatus machineGitOptions root >>= \case
        Left _ -> pure Unresolved
        Right status -> pure (GitObserved (workspaceCoordinate status.head) (workspaceCoordinate <$> status.changed) diff)

    retainedInstructions =
      try (ByteString.readFile instructionsFile) >>= \case
        Left (_ :: IOException) -> pure Nothing
        Right held -> pure (either (const Nothing) Just (Text.Encoding.decodeUtf8' held))

    -- A replay reopens at the recorded commit and never resolves the
    -- selector again. An exact commit other than the entry's base must be
    -- that base or one of its ancestors in the machine's object store.
    provision = do
      state <- admissionState settings.ledger settings.machine
      chosen <- case (Map.lookup binding.workspace state.provisioned, command.explicitBase, envelope.operation) of
        (Just recorded, _, _) -> pure (Right (workspaceCoordinateText recorded))
        (Nothing, Just exact, _) ->
          reachableFrom machineGitOptions repository.source repository.base (workspaceCoordinateText exact) >>= \case
            Right True -> pure (Right (workspaceCoordinateText exact))
            _ -> pure (Left UnknownRepository)
        (Nothing, Nothing, Provision selector) -> pure (Right (baseSelectorText selector))
        _ -> pure (Left MalformedCommand)
      case chosen of
        Left refusal -> pure (RefusedByMachine refusal)
        Right base ->
          openWorktreeAt (worktreeAt base) >>= \case
            Left (BaseUnresolvable _) -> pure (RefusedByMachine UnknownRepository)
            Left _ -> pure Unresolved
            Right worktree ->
              instructionFilesAt machineGitOptions (worktreeRootPath worktree.root) worktree.base >>= \case
                Left _ -> pure Unresolved
                Right files -> case mkInstructionBundle 65536 repository.identity (workspaceCoordinate worktree.base) [(workspaceCoordinate name, text) | (name, text) <- files] of
                  Left _ -> pure (RefusedByMachine (CeilingExceeded OutputBytes))
                  Right bundle -> do
                    createDirectoryIfMissing True instructionsDirectory
                    publishFile instructionsDirectory (workspaceKey binding.workspace) (Text.Encoding.encodeUtf8 (workspaceCoordinateText (bundleDigest bundle)))
                    pure (Provisioned (workspaceCoordinate worktree.base) bundle)
