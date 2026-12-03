{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultiWayIf #-}

-- | The contained backend (plan 121, Milestone 3): on a Linux machine whose
-- approvals declare 'Approvals.SystemdProcess', workspaces are private
-- copies under the state directory, owned by a managed account from the
-- policy's identity range, and approved commands run as transient systemd
-- units with the deadline guard in front and an independent output
-- collector, all through the database-free steps of
-- @shikigami-workers:physical@.
--
-- A workspace's directories are @<state>/host/contained/<key>@: @files@
-- (the checkout the process sees as @/workspace@), @metadata@ (the private
-- object store, with one directory per launched process) and @scratch@.
-- A launch's record is written before anything starts and is never launched
-- twice; its process is observed outside the workspace lock until the
-- collector proves descendant settlement.
module MachinePack.Host.Contained
  ( ContainedSettings (..),
    ContainmentError (..),
    containedBackend,
    containmentReadiness,
    containedRoot,
    ruleCommand,
    containedEnvironment,
    loadRecord,
    processDirectory,
    markCancelled,
    abandonedLaunch,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Exception (IOException, catch, throwIO, try)
import Control.Monad (forM, unless)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.List (isPrefixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (UTCTime, addUTCTime, getCurrentTime)
import MachinePack.Admission (AdmissionState (..), AdmittedCommand, Launch (..))
import MachinePack.Bounds (contentBytes)
import MachinePack.Durable (publishFile)
import MachinePack.Host (Backend (..), Execution (..), RecordCorrupt (..))
import MachinePack.Host.Local (machineGitOptions)
import MachinePack.Ledger (Ledger, admissionState, workspaceKey)
import MachinePack.Policy (HostedRepository (..))
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Identity (OperationId)
import Shikigami.Trust.LocalOperator.Approvals (ApprovedRule (..), programPathText, ruleNameText)
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..))
import Shikigami.Workspace.Instructions (bundleDigest, mkInstructionBundle)
import Shikigami.Workspace.Local.Steps (instructionFilesAt, reachableFrom)
import Shikigami.Workspace.Local.Worktree (gitWith)
import Shikigami.Workspace.Physical
import Shikigami.Workspace.Process
import Shikigami.Workspace.ProcessPolicy (IdentityRange, ProcessImage, ProcessImageInput (..), processImageInput)
import Shikigami.Workspace.Protocol (ProcessView (..))
import Shikigami.Workspace.Provider (FileReceipt (..), ReceiptState (..), Replacement (..), contentDigest)
import Shikigami.Workspace.Reference (WorkspaceRef)
import Shikigami.Workspace.Types (AllocationState (..), WorkspaceError (..))
import Shikigami.Workspace.Value
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, doesPathExist, listDirectory, pathIsSymbolicLink, removePathForcibly)
import System.FilePath ((</>))
import System.Info qualified as Platform
import System.Posix.User (getEffectiveUserID)

data ContainedSettings = ContainedSettings
  { stateDirectory :: !FilePath,
    ledger :: !Ledger,
    machine :: !MachineId,
    -- | The immutable image the daemon was installed with: the process
    -- root and the environment, deadline and collector helpers.
    image :: !ProcessImage,
    -- | The policy's systemd properties identity, which the compiled
    -- properties must match.
    properties :: !(WorkspaceCoordinate "process-properties"),
    -- | The policy's range of managed account ids.
    identities :: !IdentityRange,
    -- | Told the step and the error's constructor when an operation ends
    -- 'Unresolved'; neither names a path or content.
    report :: !(Text -> Text -> IO ())
  }

-- | Why the machine cannot contain processes. The daemon refuses to start.
data ContainmentError
  = NotLinux
  | NotRoot
  | SystemdUnavailable
  | CgroupUnavailable
  | PropertiesMismatch
  deriving stock (Eq, Show)

-- | Where contained workspaces live, apart from the ledger's files.
containedRoot :: FilePath -> FilePath
containedRoot stateDirectory = stateDirectory </> "host" </> "contained"

-- | The compiled properties identity an approvals file declares for this
-- daemon, and the first precondition this machine fails, if any.
containmentReadiness :: IO (WorkspaceCoordinate "process-properties", Maybe ContainmentError)
containmentReadiness = do
  compiled <- systemdPropertiesIdentity
  failed <-
    if Platform.os /= "linux"
      then pure (Just NotLinux)
      else do
        uid <- getEffectiveUserID
        boot <- systemdBootIdentity
        cgroup <- doesFileExist "/sys/fs/cgroup/cgroup.controllers"
        pure
          if
            | uid /= 0 -> Just NotRoot
            | Left _ <- boot -> Just SystemdUnavailable
            | not cgroup -> Just CgroupUnavailable
            | otherwise -> Nothing
  pure (compiled, failed)

-- | The preconditions the stock supervisor has: Linux, root, a systemd boot
-- identity, a writable cgroup v2 hierarchy and the policy's properties.
containedBackend :: ContainedSettings -> IO (Either ContainmentError Backend)
containedBackend settings = do
  (compiled, failed) <- containmentReadiness
  if
    | Just problem <- failed -> pure (Left problem)
    | compiled /= settings.properties -> pure (Left PropertiesMismatch)
    | otherwise -> do
        accounts <- newMVar ()
        pure
          ( Right
              Backend
                { containment = SystemdCgroupV2 settings.properties,
                  run = runContained settings accounts,
                  settle = settleWorkspace settings,
                  resume = resumeContained settings
                }
          )

-- Workspace layout ---------------------------------------------------------------

data Layout = Layout {root :: !FilePath, key :: !Text, directories :: !WorkspaceDirectories}

layout :: ContainedSettings -> CommandEnvelope -> Layout
layout settings envelope =
  let root = containedRoot settings.stateDirectory
      key = Text.pack (workspaceKey envelope.binding.workspace)
      workspace = root </> Text.unpack key
   in Layout {root, key, directories = WorkspaceDirectories {files = workspace </> "files", metadata = workspace </> "metadata", scratch = workspace </> "scratch"}}

-- | The workspace's managed account: its uid is reserved in
-- @<root>/accounts/<key>@ before the account is created and is reused on
-- every retry.
data Account = Account {uid :: !Int, account :: !ManagedAccount}

-- The largest file a read or an edit loads to digest it: the contained
-- file layer's ceiling for model reads. A larger file is refused as an
-- output ceiling; asking for more refused every read and edit.
readableBytes :: Int
readableBytes = 1048576

-- | A refused contained read or edit.
fileRefusal :: FileError -> MachineRefusal
fileRefusal = \case
  FileTooLarge -> CeilingExceeded OutputBytes
  _ -> PathUnavailable

runContained :: ContainedSettings -> MVar () -> AdmittedCommand -> IO Execution
runContained settings accounts command = case envelope.operation of
  Provision _ -> Finished <$> provision
  ReadFile path captured -> finished $ withAccount \_ ->
    withContainedFile dirs.files (workspaceCoordinateText path) (readContainedFile readableBytes) >>= \case
      Right (Just bytes) -> do
        let limit = bound captured
        pure case boundedContent (ByteString.take limit bytes) of
          Right content -> FileRead (contentDigest (Text.Encoding.decodeUtf8Lenient bytes)) content (outputTruncation (ByteString.length bytes > limit))
          Left _ -> Unresolved
      Right Nothing -> pure (RefusedByMachine PathUnavailable)
      Left problem -> pure (RefusedByMachine (fileRefusal problem))
  ListFiles prefix captured -> finished $ withAccount \owner ->
    withContainedFile dirs.files anchorName (listContainedFiles owner.uid) >>= \case
      Left problem -> unresolved "list" problem
      Right entries -> do
        let wanted = workspaceCoordinateText prefix
            names = sort [name | (name, _) <- entries, Text.null wanted || wanted == name || (wanted <> "/") `Text.isPrefixOf` name || (Text.isSuffixOf "/" wanted && wanted `Text.isPrefixOf` name)]
            limit = bound captured
            kept = keepWithin limit names
        pure (FilesListed (workspaceCoordinate <$> kept) (outputTruncation (length kept < length names)))
  ReplaceFile replacement -> finished $ dispatched \operationId attemptId generation -> withAccount \owner ->
    retainedInstructions >>= \case
      Nothing -> unresolved "instructions" ("missing" :: Text)
      Just instructionDigest -> do
        let wanted = Text.Encoding.encodeUtf8 replacement.content
            path = workspaceCoordinateText replacement.path
        applied <- withContainedFile dirs.files path \file -> do
          current <- readContainedFile readableBytes file
          case current of
            Left problem -> pure (Left problem)
            Right old -> do
              let currentDigest = contentDigest . Text.Encoding.decodeUtf8Lenient <$> old
              if currentDigest /= replacement.expected && old /= Just wanted
                then pure (Right (Just (fromMaybe (contentDigest "") currentDigest)))
                else
                  if old == Just wanted
                    then pure (Right Nothing)
                    else fmap (const Nothing) <$> replaceContainedFileOwned owner.uid dirs.files file old wanted
        pure case applied of
          Left problem -> RefusedByMachine (fileRefusal problem)
          Right conflict ->
            FileReplaced
              FileReceipt
                { operationId,
                  attemptId,
                  generation,
                  fingerprint = workspaceCoordinate (versionedDigest "shikigami.machine-replacement/1" (binding.bindingDigest, operationId, replacement)),
                  bindingDigest = binding.bindingDigest,
                  instructionDigest,
                  path = replacement.path,
                  target = workspaceCoordinate (workspaceCoordinateText replacement.path),
                  expected = replacement.expected,
                  result = fromMaybe (contentDigest replacement.content) conflict,
                  state = maybe EditApplied (const EditRefused) conflict
                }
  GitStatus -> finished $ withAccount \owner -> observed owner Nothing
  GitDiff captured -> finished $ withAccount \owner ->
    snapshot owner >>= \case
      Left problem -> unresolved "snapshot" problem
      Right (_, headTree, captured') ->
        objectDiff dirs.metadata headTree captured'.tree >>= \case
          Left problem -> unresolved "diff" problem
          Right bytes -> either (const (pure Unresolved)) (observed owner . Just) (boundedContent (ByteString.take (bound captured) bytes))
  GitCommit request -> finished $ dispatched \operationId _ _ -> withAccount \owner ->
    snapshot owner >>= \case
      Left problem -> unresolved "snapshot" problem
      Right (headCommit, headTree, captured')
        | headCommit /= request.expectedParent -> observed owner Nothing
        | captured'.tree == headTree -> observed owner Nothing
        | otherwise -> do
            now <- getCurrentTime
            changed <- changedPaths dirs.metadata headTree captured'.tree
            committed <- storeCommit dirs.metadata headCommit captured'.tree author now operationId request.message
            case (changed, committed) of
              (Right paths, Right result) ->
                publishCommit dirs.metadata headCommit result >>= \case
                  Right () -> pure (GitCommitted GitCandidate {parent = headCommit, tree = captured'.tree, result, paths})
                  Left problem -> unresolved "publish-commit" problem
              (Left problem, _) -> unresolved "changed-paths" problem
              (_, Left problem) -> unresolved "store-commit" problem
  Integrate _ -> pure (Finished (RefusedByMachine (OutsidePolicy IntegrationClass)))
  Cleanup -> do
    settled <- settleWorkspace settings binding.workspace
    case settled of
      Left _ -> pure (Finished Unresolved)
      Right () -> do
        removePathForcibly (lay.root </> Text.unpack lay.key)
        removePathForcibly instructionsFile
        pure (Finished CleanedUp)
  LaunchProcess _ _ -> dispatched' \operationId attemptId generation claimOwner -> withAccount' \owner -> launch owner operationId attemptId generation claimOwner
  ObserveProcess -> dispatched' \operationId _ _ _ ->
    readRecord operationId >>= \case
      Nothing -> pure (Finished (RefusedByMachine PathUnavailable))
      Just record -> Finished <$> view record
  -- The private cancellation marker precedes the stop request, as in the
  -- supervisor: the collector reads it to settle the launch as cancelled.
  CancelProcess -> dispatched' \operationId _ _ _ ->
    readRecord operationId >>= \case
      Nothing -> pure (Finished (RefusedByMachine PathUnavailable))
      Just record ->
        markCancelled (processDirectory dirs.metadata operationId) >>= \case
          Left problem -> Finished <$> unresolved "cancel-marker" problem
          Right () -> do
            _ <- stopProcess record
            pure (Settling (awaitSettled record))
  -- The host answers these itself.
  FenceOwner _ -> pure (Finished (RefusedByMachine MalformedCommand))
  AdmitWrite _ -> pure (Finished (RefusedByMachine MalformedCommand))
  where
    envelope = command.envelope
    binding = envelope.binding
    repository = command.repository
    lay = layout settings envelope
    dirs = lay.directories
    anchorName = ".shikigami-git-target"
    instructionsDirectory = containedRoot settings.stateDirectory </> "instructions"
    instructionsFile = instructionsDirectory </> Text.unpack lay.key
    accountFile = containedRoot settings.stateDirectory </> "accounts" </> Text.unpack lay.key
    bound captured = fromIntegral (min (capturedBytesNumber captured) (fromIntegral contentBytes))
    author = GitAuthor {name = workspaceCoordinate (agentNameText binding.principal), email = workspaceCoordinate (agentNameText binding.principal <> "@" <> machineIdText settings.machine <> ".machine.invalid")}
    finished = fmap Finished

    keepWithin limit = go 0
      where
        go _ [] = []
        go used (name : rest)
          | used + Text.length name + 1 > limit = []
          | otherwise = name : go (used + Text.length name + 1) rest

    dispatched use = case binding.origin of
      ToolDispatch operationId attemptId _ generation -> use operationId attemptId generation
      SiteControl _ -> pure (RefusedByMachine MalformedCommand)

    dispatched' use = case binding.origin of
      ToolDispatch operationId attemptId claimOwner generation -> use operationId attemptId generation claimOwner
      SiteControl _ -> pure (Finished (RefusedByMachine MalformedCommand))

    -- Every command after provisioning needs the workspace's account.
    withAccount use =
      readAccount >>= \case
        Nothing -> pure (RefusedByMachine MalformedCommand)
        Just owner -> use owner
    withAccount' use =
      readAccount >>= \case
        Nothing -> pure (Finished (RefusedByMachine MalformedCommand))
        Just owner -> use owner

    readAccount = do
      held <- try (ByteString.readFile accountFile)
      pure case held of
        Left (_ :: IOException) -> Nothing
        Right bytes -> case reads (Text.unpack (Text.Encoding.decodeUtf8Lenient bytes)) of
          [(uid, _)] -> Just Account {uid, account = accountFor uid}
          _ -> Nothing

    accountFor uid = ManagedAccount {userId = either (error . Text.unpack) id (parseWorkspaceIdentity uid), comment = "shikigami-ws-" <> Text.take 24 lay.key}

    -- The lowest id of the range no other workspace holds, reserved before
    -- the account exists and reused on retry.
    reserveAccount =
      readAccount >>= \case
        Just owner -> pure (Right owner)
        Nothing -> withMVar accounts \() -> do
          let directory = containedRoot settings.stateDirectory </> "accounts"
          createDirectoryIfMissing True directory
          held <- listDirectory directory
          taken <- fmap catMaybes . forM held $ \name -> do
            bytes <- ByteString.readFile (directory </> name)
            pure case reads (Text.unpack (Text.Encoding.decodeUtf8Lenient bytes)) of
              [(uid :: Int, _)] -> Just uid
              _ -> Nothing
          let first = workspaceIdentityNumber settings.identities.firstId
              lastId = workspaceIdentityNumber settings.identities.lastId
          case filter (`notElem` taken) [first .. lastId] of
            uid : _ -> do
              publishFile directory (Text.unpack lay.key) (Text.Encoding.encodeUtf8 (Text.pack (show uid)))
              pure (Right Account {uid, account = accountFor uid})
            [] -> pure (Left (CeilingExceeded ConcurrentCommands))

    retainedInstructions =
      try (ByteString.readFile instructionsFile) >>= \case
        Left (_ :: IOException) -> pure Nothing
        Right held -> pure (either (const Nothing) (Just . workspaceCoordinate) (Text.Encoding.decodeUtf8' held))

    -- HEAD, its tree, and the files captured as a tree.
    snapshot owner = do
      headCommit <- readHead dirs.metadata
      target <- withContainedFile dirs.files anchorName containedTargetIdentity
      case (headCommit, target) of
        (Right commit, Right identity) ->
          readCommit dirs.metadata commit >>= \case
            Left problem -> pure (Left problem)
            Right (headTree, _) -> do
              captured <- captureTreeAt lay.root dirs.files dirs.metadata owner.uid (workspaceCoordinate identity) (\_ -> pure (Right ()))
              pure ((commit,headTree,) <$> captured)
        _ -> pure (Left WorkspaceAllocationRefused)

    observed owner diff =
      snapshot owner >>= \case
        Left problem -> unresolved "snapshot" problem
        Right (commit, headTree, captured) ->
          changedPaths dirs.metadata headTree captured.tree >>= \case
            Left problem -> unresolved "changed-paths" problem
            Right paths -> pure (GitObserved commit paths diff)

    -- A replay reuses the recorded commit; an exact commit other than the
    -- entry's base must be reachable from it in the machine's object store.
    provision = do
      state <- admissionState settings.ledger settings.machine
      chosen <- case (Map.lookup binding.workspace state.provisioned, command.explicitBase, envelope.operation) of
        (Just recorded, _, _) -> pure (Right (workspaceCoordinateText recorded))
        (Nothing, Just exact, _) ->
          reachableFrom machineGitOptions repository.source repository.base (workspaceCoordinateText exact) >>= \case
            Right True -> pure (Right (workspaceCoordinateText exact))
            _ -> pure (Left UnknownRepository)
        (Nothing, Nothing, Provision selector) ->
          gitWith machineGitOptions repository.source ["rev-parse", "--verify", "--end-of-options", baseSelectorText selector <> "^{commit}"] >>= \case
            Right commit -> pure (Right commit)
            Left _ -> pure (Left UnknownRepository)
        _ -> pure (Left MalformedCommand)
      case chosen of
        Left refusal -> pure (RefusedByMachine refusal)
        Right commit -> do
          allocated <- allocateWorkspaceAt (pure ()) lay.root lay.key repository.source commit (Aeson.toJSON (versionedDigest "shikigami.machine-allocation/1" (binding.workspace, repository.identity, commit))) Reserved
          reserved <- reserveAccount
          case (allocated, reserved) of
            (Left problem, _) -> unresolved "allocate" problem
            (_, Left refusal) -> pure (RefusedByMachine refusal)
            (Right (), Right owner) ->
              createAccount (pure (Right ())) owner.account >>= \case
                Left problem -> unresolved "account" problem
                Right () -> do
                  owned <- traverse (\directory -> withContainedFile directory anchorName (provisionContainedRoot owner.uid True)) [dirs.files, dirs.scratch]
                  instructions <- instructionFilesAt machineGitOptions dirs.metadata commit
                  case (sequence owned, instructions) of
                    (Right _, Right files) -> case mkInstructionBundle 65536 repository.identity (workspaceCoordinate commit) [(workspaceCoordinate name, text) | (name, text) <- files] of
                      Left _ -> pure (RefusedByMachine (CeilingExceeded OutputBytes))
                      Right bundle -> do
                        createDirectoryIfMissing True instructionsDirectory
                        publishFile instructionsDirectory (Text.unpack lay.key) (Text.Encoding.encodeUtf8 (workspaceCoordinateText (bundleDigest bundle)))
                        pure (Provisioned (workspaceCoordinate commit) bundle)
                    (Left problem, _) -> unresolved "own-directories" problem
                    (_, Left problem) -> unresolved "instructions" problem

    -- Report the step and the error's constructor only: a shown error may
    -- carry a path.
    unresolved :: (Show e) => Text -> e -> IO MachineOutcome
    unresolved step problem = do
      settings.report step (Text.takeWhile (/= ' ') (Text.pack (show problem)))
      pure Unresolved

    processDirectoryFor = processDirectory dirs.metadata
    readRecord = loadRecord dirs.metadata

    profileFor owner = processProfile settings.image owner.uid

    -- Write the record, start the collector, wait for it, start the
    -- command; a record already present is observed, never relaunched.
    launch owner operationId attemptId generation claimOwner =
      readRecord operationId >>= \case
        Just record -> pure (Settling (awaitSettled record))
        Nothing -> case (command.rule, command.launch) of
          (Just rule, Just input) -> do
            profile <- profileFor owner
            identity <- systemdProfileIdentity profile
            boot <- systemdBootIdentity
            instructions <- retainedInstructions
            now <- getCurrentTime
            case (ruleCommand settings.image identity rule input, boot, instructions) of
              (Left refusal, _, _) -> pure (Finished (RefusedByMachine refusal))
              (Right processCommand, Right bootId, Just instructionDigest) -> do
                let deadline = min envelope.deadline (addUTCTime (fromIntegral input.seconds) now)
                    fingerprint = workspaceCoordinate (versionedDigest "shikigami.machine-process/1" (binding.bindingDigest, operationId, attemptId, processCommand))
                    record =
                      ProcessRecord
                        { operationId,
                          attemptId,
                          claimOwner,
                          generation,
                          bindingDigest = binding.bindingDigest,
                          instructionDigest,
                          fingerprint,
                          command = processCommand,
                          deadline,
                          unit = processUnit operationId fingerprint,
                          bootId = Just bootId,
                          invocationId = Nothing,
                          phase = ProcessLaunchRequested,
                          receipt = Nothing,
                          routing = Nothing
                        }
                    directory = processDirectoryFor operationId
                createDirectoryIfMissing True directory
                _ <- ensurePrivateDirectory directory
                retainPrivateRecord directory "record.json" 262144 record >>= \case
                  Left problem -> Finished <$> unresolved "launch-record" problem
                  Right () -> do
                    collector <- startCollector profile directory record
                    ready <- waitReady directory (100 :: Int)
                    started <- case (collector, ready) of
                      (Right (), True) -> startProcess profile dirs.files dirs.scratch directory record
                      _ -> pure (Left SystemdUncertain)
                    pure case started of
                      Right () -> Settling (awaitSettled record)
                      -- The record stays; an observation reports what the
                      -- collector proves, and nothing launches it again.
                      Left _ -> Finished (unresolvedView record)
              _ -> pure (Finished Unresolved)
          _ -> pure (Finished (RefusedByMachine (OutsidePolicy ProcessClass)))

    waitReady directory remaining = do
      ready <- withContainedFile directory "ready" (readContainedFile 2)
      case ready of
        Right (Just "1\n") -> pure True
        Right Nothing | remaining > 0 -> threadDelay 50000 >> waitReady directory (remaining - 1)
        _ -> pure False

    awaitSettled = awaitProcess dirs.metadata
    view = processView dirs.metadata
    unresolvedView = unresolvedProcess

-- Launch records ---------------------------------------------------------------------

-- | Record that a launch was cancelled, in its private directory, before
-- its unit is stopped. Writing it again is a no-op; any other content there
-- is refused.
markCancelled :: FilePath -> IO (Either FileError ())
markCancelled directory =
  withContainedFile directory "cancel" \file ->
    readContainedFile 16 file >>= \case
      Left problem -> pure (Left problem)
      Right Nothing -> replaceContainedFile directory file Nothing "1\n"
      Right (Just bytes) | bytes == "1\n" -> pure (Right ())
      Right (Just _) -> pure (Left FilePathRefused)

-- | A launch's private directory under the workspace's metadata.
processDirectory :: FilePath -> OperationId -> FilePath
processDirectory metadata operationId = metadata </> Text.unpack ("process-" <> Text.drop 7 (versionedDigest "shikigami.machine-process-directory/1" operationId))

-- | A launch's record, 'Nothing' when it never launched. A record that does
-- not read or decode throws 'RecordCorrupt': the command may have started,
-- so it is never launched again.
-- | A launch's record. An absent launch directory means no launch was
-- written; anything there that is not a readable record, a symbolic link
-- included, is corrupt.
loadRecord :: FilePath -> OperationId -> IO (Maybe ProcessRecord)
loadRecord metadata operationId = do
  let directory = processDirectory metadata operationId
  link <- pathIsSymbolicLink directory `catch` \(_ :: IOError) -> pure False
  present <- doesPathExist directory
  if not link && not present
    then pure Nothing
    else
      readPrivateRecord directory "record.json" 262144 >>= \case
        Right loaded -> pure loaded
        Left _ -> throwIO (RecordCorrupt (directory </> "record.json"))

-- | The process a resumed command waits for: a 'LaunchProcess' whose record
-- exists. Anything else runs again.
resumeContained :: ContainedSettings -> CommandEnvelope -> IO (Maybe (IO MachineOutcome))
resumeContained settings envelope = case (envelope.operation, envelope.binding.origin) of
  (LaunchProcess _ _, ToolDispatch operationId _ _ _) -> do
    let metadata = (layout settings envelope).directories.metadata
    fmap (awaitProcess metadata) <$> loadRecord metadata operationId
  _ -> pure Nothing

-- | Observe every second until the process settles or is unresolved.
awaitProcess :: FilePath -> ProcessRecord -> IO MachineOutcome
awaitProcess metadata record = do
  outcome <- processView metadata record
  case outcome of
    ProcessObserved current _ | current.phase == ProcessRunning -> threadDelay 1000000 >> awaitProcess metadata record
    _ -> pure outcome

-- | The current view: settled with its receipt and bounded output, running,
-- or unresolved when the collector failed. A process without collector
-- evidence is unresolved once it belongs to an earlier boot (the machine
-- restarted under it) or its deadline is more than a minute past: its
-- collector never started or was lost, and nothing will settle it.
processView :: FilePath -> ProcessRecord -> IO MachineOutcome
processView metadata record = do
  let directory = processDirectory metadata record.operationId
  readCollectorReceipt directory record >>= \case
    Right (Just receipt) | receipt.descendantsEmpty == DescendantsSettled -> do
      out <- readOutput directory "stdout" record
      err <- readOutput directory "stderr" record
      pure (ProcessObserved (viewOf record ProcessSettled (Just receipt)) (boundedOutput (processOutputBytesNumber record.command.outputBytes) out err))
    Right (Just _) -> pure (unresolvedProcess record)
    Right Nothing ->
      collectorFailed directory >>= \case
        Right False -> do
          now <- getCurrentTime
          boot <- either (const Nothing) Just <$> systemdBootIdentity
          pure
            if abandonedLaunch now boot record.bootId record.deadline
              then unresolvedProcess record
              else ProcessObserved (viewOf record ProcessRunning Nothing) noOutput
        _ -> pure (unresolvedProcess record)
    Left _ -> pure (unresolvedProcess record)

readOutput :: FilePath -> Text -> ProcessRecord -> IO ByteString.ByteString
readOutput directory name record =
  withContainedFile directory name (readContainedFile (processOutputBytesNumber record.command.outputBytes)) >>= \case
    Right (Just bytes) -> pure bytes
    _ -> pure ByteString.empty

-- | Whether a launch without collector evidence can no longer settle: it
-- was launched in another boot than the current one, or its deadline is
-- more than a minute past (the collector's own watchdog ends 40 seconds
-- after it). A boot that cannot be read decides nothing.
abandonedLaunch :: UTCTime -> Maybe (WorkspaceCoordinate "boot-id") -> Maybe (WorkspaceCoordinate "boot-id") -> UTCTime -> Bool
abandonedLaunch now current launched deadline = earlierBoot || addUTCTime 60 deadline < now
  where
    earlierBoot = case (current, launched) of
      (Just here, Just there) -> here /= there
      _ -> False

unresolvedProcess :: ProcessRecord -> MachineOutcome
unresolvedProcess record = ProcessObserved (viewOf record ProcessUnresolved Nothing) noOutput

viewOf :: ProcessRecord -> ProcessPhase -> Maybe ProcessReceipt -> ProcessView
viewOf record phase receipt = ProcessView {operationId = record.operationId, attemptId = record.attemptId, generation = record.generation, bindingDigest = record.bindingDigest, phase, receipt}

-- | Stop every launched process of the workspace that has not settled and
-- wait until the collector proves each settled, bounded by the latest of
-- their deadlines plus the collector's watchdog.
settleWorkspace :: ContainedSettings -> WorkspaceRef -> IO (Either Text ())
settleWorkspace settings workspace = do
  let metadata = containedRoot settings.stateDirectory </> workspaceKey workspace </> "metadata"
  exists <- doesDirectoryExist metadata
  if not exists
    then pure (Right ())
    else do
      names <- filter ("process-" `isPrefixOf`) <$> listDirectory metadata
      records <- fmap catMaybes . forM names $ \name ->
        readPrivateRecord (metadata </> name) "record.json" 262144 >>= \case
          Right loaded -> pure ((name,) <$> loaded)
          Left _ -> throwIO (RecordCorrupt (metadata </> name </> "record.json"))
      open <- fmap catMaybes . forM records $ \(name, record :: ProcessRecord) ->
        readCollectorReceipt (metadata </> name) record >>= \case
          Right (Just _) -> pure Nothing
          _ -> pure (Just (name, record))
      mapM_ (stopProcess . snd) open
      now <- getCurrentTime
      let limit = maximum (now : [addUTCTime (fromIntegral (processSecondsNumber record.command.timeoutSeconds) + 30) record.deadline | (_, record) <- open])
      waitAll metadata limit open
  where
    waitAll metadata limit open = do
      remaining <- fmap catMaybes . forM open $ \(name, record) ->
        readCollectorReceipt (metadata </> name) record >>= \case
          Right (Just receipt) | receipt.descendantsEmpty == DescendantsSettled -> pure Nothing
          _ -> pure (Just (name, record))
      now <- getCurrentTime
      if
        | null remaining -> pure (Right ())
        | now > limit -> pure (Left "a process did not settle")
        | otherwise -> threadDelay 1000000 >> waitAll metadata limit remaining

-- | The systemd profile of a workspace's account under the image.
processProfile :: ProcessImage -> Int -> IO SystemdProfile
processProfile image uid = do
  let input = processImageInput image
      identity = either (error . Text.unpack) id (parseWorkspaceIdentity uid)
  pure
    SystemdProfile
      { rootDirectory = input.rootDirectory,
        rootIdentity = input.rootIdentity,
        environmentExecutable = input.environmentExecutable,
        deadlineExecutable = input.deadlineExecutable,
        collectorExecutable = input.collectorExecutable,
        userId = identity,
        groupId = identity
      }

-- | An approved rule as the command a contained process runs. Its program
-- must lie under the image root, where the process sees it at the same
-- path relative to the root; its environment is the rule's inherited names
-- among those a contained process may have, read from the daemon's
-- environment; its timeout and output bound are the admitted input.
-- | The environment a contained process may have, with the values it has
-- inside the image: the image's @/bin@, and @/scratch@, the workspace's
-- only writable place besides its files. A rule's @inherit@ names which of
-- them it gets; the daemon's own environment never reaches the process.
containedEnvironment :: [(Text, Text)]
containedEnvironment = [("PATH", "/bin"), ("HOME", "/scratch"), ("TMPDIR", "/scratch"), ("LANG", "C.UTF-8"), ("LC_ALL", "C.UTF-8")]

ruleCommand :: ProcessImage -> WorkspaceCoordinate "process-profile" -> ApprovedRule -> Launch -> Either MachineRefusal ProcessCommand
ruleCommand image profile rule input = do
  let imageRoot = Text.pack (workspaceLocatorPath (processImageInput image).rootDirectory)
      program = programPathText rule.program
  executable <- maybe (Left (OutsidePolicy ProcessClass)) Right (Text.stripPrefix imageRoot program >>= \rest -> if "/" `Text.isPrefixOf` rest then Just rest else Nothing)
  seconds <- either (const (Left (CeilingExceeded ProcessSeconds))) Right (parseProcessSeconds (fromIntegral input.seconds))
  bytes <- either (const (Left (CeilingExceeded OutputBytes))) Right (parseProcessOutputBytes (fromIntegral input.outputBytes))
  let allowed = map fst containedEnvironment
      inherited = Map.fromList [(workspaceCoordinate name, workspaceCoordinate value) | (name, value) <- containedEnvironment, name `elem` rule.inherit]
      processCommand =
        ProcessCommand
          { rule = workspaceCoordinate (ruleNameText rule.name),
            profile,
            executable = workspaceCoordinate executable,
            arguments = workspaceCoordinate <$> rule.arguments,
            directory = workspaceCoordinate "",
            environment = inherited,
            timeoutSeconds = seconds,
            outputBytes = bytes
          }
  unless (all (`elem` allowed) rule.inherit) (Left (OutsidePolicy ProcessClass))
  unless (validProcessCommand processCommand) (Left (OutsidePolicy ProcessClass))
  pure processCommand
