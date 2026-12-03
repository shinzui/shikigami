{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}

-- | The machine daemon's contained backend in a disposable Linux guest (plan
-- 121, Milestone 3). It drives the daemon's real handler, host, ledger and
-- contained backend in one process as root, as @MachinePack.HostSpec@ does on
-- macOS with the local-host backend, over a fixture repository and the native
-- payload of the workspace image. No gateway or PostgreSQL is involved.
module Machine (machineCase) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (newMVar)
import Control.Concurrent.STM (newTBQueueIO)
import Control.Monad (forM_, unless, void)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as Bytes
import Data.Char (isHexDigit)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (addUTCTime, getCurrentTime)
import MachinePack.Client (MachineSessionHandler (..))
import MachinePack.Handler (HandlerEnv (..), machineHandler)
import MachinePack.Host (Backend, HostEnv (..), setSender, withHost)
import MachinePack.Host.Contained (ContainedSettings (..), ContainmentError (..), containedBackend)
import MachinePack.Ledger (Ledger, LedgerState (..), closeLedger, lookupCommand, openLedger)
import MachinePack.Ledger qualified as Ledger
import MachinePack.Policy (MachinePolicy, loadMachinePolicy, renderPolicyError)
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..), mkAgentPrincipal)
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Claim (parseClaimOwner)
import Shikigami.Execution.Identity (OperationId, newAttemptId, parseOperationId)
import Shikigami.Log (Level (..), Logger (..))
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (advanceRevision, initialRevision)
import Shikigami.Trust.LocalOperator.Approvals (RuleName)
import Shikigami.Trust.LocalOperator.Approvals qualified as Approvals
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..))
import Shikigami.Workspace.Instructions (InstructionBundle)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Physical (systemdPropertiesIdentity)
import Shikigami.Workspace.Process (ProcessPhase (..), ProcessReceipt (..), ProcessTermination (..))
import Shikigami.Workspace.ProcessPolicy (ProcessImage)
import Shikigami.Workspace.Protocol (ProcessView (..))
import Shikigami.Workspace.Provider (FileReceipt (..), ReceiptState (..), Replacement (..), contentDigest)
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Value
import System.Directory (createDirectory, createDirectoryIfMissing, doesDirectoryExist, listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (hPutStrLn, stderr)
import System.Posix.Files (fileOwner, getFileStatus)
import System.Process (readProcessWithExitCode)

-- | @machineCase prefix schema imageFile@ runs every case and prints one
-- line per case and a final count; any failure stops the arm.
machineCase :: FilePath -> FilePath -> FilePath -> IO ()
machineCase prefix schema imageFile = do
  image <- either fail pure =<< Aeson.eitherDecodeFileStrict' @ProcessImage imageFile
  let root = prefix </> "machine"
      source = root </> "repo"
      state = root </> "state"
  createDirectoryIfMissing True source
  createDirectory state
  fixtureRepository source
  properties <- systemdPropertiesIdentity
  policy <- approvals root schema source (prefix </> "root" </> "bin" </> "probe") (workspaceCoordinateText properties)
  identities <- case policy.containment of
    Approvals.SystemdProcess _ range -> pure range
    Approvals.NoProcessTools -> fail "the fixture policy declares no process tools"
  machine <- newMachineId
  let settingsFor ledger = ContainedSettings {stateDirectory = state, ledger, machine, image, properties, identities, report = \step reason -> hPutStrLn stderr ("unresolved " <> Text.unpack step <> ": " <> Text.unpack reason)}
      -- One daemon life: open the ledger, recover, run, stop. Stopping
      -- cancels the pool as a killed daemon would; contained processes keep
      -- running under systemd.
      awaitClockStep = do
        (code, _, _) <- readProcessWithExitCode "/usr/bin/timeout" ["40", prefix </> "root" </> "bin" </> "probe", "--await-clock-step"] ""
        unless (code == ExitSuccess) (fail "no guest clock step was observed")
      daemon :: (Harness -> IO a) -> IO a
      daemon use = do
        (ledger, recovered) <- either (fail . show) pure =<< openLedger state
        backend <- either (fail . ("containment unavailable: " <>) . show) pure =<< containedBackend (settingsFor ledger)
        result <- withDaemon policy machine ledger recovered.inProgress backend use
        closeLedger ledger
        pure result
      space = WorkspaceRef {provider = workspaceCoordinate "shikigami.machines/1", resource = workspaceCoordinate "machine-fixture"}
  do
    (ledger, _) <- either (fail . show) pure =<< openLedger state
    wrong <- containedBackend (settingsFor ledger) {properties = workspaceCoordinate ("sha256:" <> Text.replicate 64 "0")}
    closeLedger ledger
    case wrong of
      Left PropertiesMismatch -> pure ()
      _ -> fail "a policy with other properties was not refused"
  (commit, files, down) <- daemon \h -> do
    pass "the contained backend starts as root with systemd, cgroup v2 and the policy's properties, and refuses other properties"
    commit <-
      run h space Nothing site (Provision (either (error . Text.unpack) id (parseBaseSelector "main"))) >>= \case
        Provisioned commit (_ :: InstructionBundle) -> pure commit
        other -> unexpected "not provisioned" other
    -- The root also holds the backend's accounts/ and instructions/.
    workspaces <- filter (\name -> length name == 64 && all isHexDigit name) <$> listDirectory (state </> "host" </> "contained")
    files <- case workspaces of
      [key] -> pure (state </> "host" </> "contained" </> key </> "files")
      _ -> fail "not one contained workspace"
    owner <- fileOwner <$> getFileStatus files
    unless (owner >= 61000 && owner < 61100) (fail "the files are not owned by a reserved account")
    pass "contained provisioning resolves the base and hands the private copy to a reserved account"

    dispatch <- dispatchFor "op-edit"
    run h space (Just commit) dispatch (ReplaceFile Replacement {path = workspaceCoordinate "src/notes.md", expected = Just (contentDigest "first\n"), content = "edited\n"}) >>= \case
      FileReplaced receipt | receipt.state == EditApplied -> pure ()
      other -> unexpected "the edit was not applied" other
    validated <- launch h space commit "op-validate" 120
    expectSettled "validation" ProcessExited validated >>= \(exitCode, stdout) -> do
      unless (exitCode == Just 0) (fail ("validation exited " <> show exitCode))
      unless (stdout == "validated upgrade\n") (fail "validation output differs")
    run h space (Just commit) dispatch (GitCommit GitCommitRequest {expectedParent = commit, message = workspaceCoordinate "Edit notes"}) >>= \case
      GitCommitted candidate | candidate.parent == commit -> pure ()
      other -> unexpected "no commit on the provisioned base" other
    pass "a contained edit, a supervised validation with bounded output and a Git commit settle in order"

    setMode h space commit "slow"
    held <- dispatchFor "op-held"
    launched <- envelope h space (Just commit) held (LaunchProcess validateRule (launchInput 120))
    h.handler.onCommand launched
    observeUntil h space commit held ProcessRunning
    cancelled <- run h space (Just commit) held CancelProcess
    void (expectSettled "cancellation" ProcessCancelled cancelled)
    receiptOf h launched.commandId >>= void . expectSettled "the held launch" ProcessCancelled
    pass "a held contained command is observed running, and cancellation settles it and its launch"

    expired <- launch h space commit "op-expired" 3
    void (expectSettled "the expired launch" ProcessTimedOut expired)
    pass "a launch past its local deadline settles as timed out"

    -- A short launch is running when the daemon stops.
    downOrigin <- dispatchFor "op-down"
    down <- envelope h space (Just commit) downOrigin (LaunchProcess validateRule (launchInput 4))
    h.handler.onCommand down
    observeUntil h space commit downOrigin ProcessRunning
    pure (commit, files, down)

  -- Its deadline passes while no daemon runs.
  threadDelay 6000000
  (restarted, before) <- daemon \h -> do
    retained h down.commandId >>= void . expectSettled "the launch whose deadline passed while stopped" ProcessTimedOut
    pass "a launch whose deadline passes while the daemon is stopped settles as timed out at the next start"
    before <- launchCount h space commit
    -- A long launch is running when the daemon stops again. The guest's
    -- clock is stepped every thirty seconds (FRIC-24), which correctly
    -- expires a deadline guard; start just after a step.
    awaitClockStep
    origin <- dispatchFor "op-restart"
    restarted <- envelope h space (Just commit) origin (LaunchProcess validateRule (launchInput 120))
    h.handler.onCommand restarted
    observeUntil h space commit origin ProcessRunning
    pure (restarted, before)

  daemon \h -> do
    -- The restarted daemon resumes the wait without launching; releasing
    -- the original command settles it.
    release <- dispatchFor "op-release"
    run h space (Just commit) release (ReplaceFile Replacement {path = workspaceCoordinate "src/release-command", expected = Nothing, content = "1\n"}) >>= \case
      FileReplaced receipt | receipt.state == EditApplied -> pure ()
      _ -> fail "the release was not written"
    retained h restarted.commandId >>= void . expectSettled "the resumed launch" ProcessExited
    after <- launchCount h space commit
    unless (after == before <> "1") (fail "the resumed command was launched again")
    pass "a daemon restarted under a running command resumes its wait, never relaunches it, and retains its settled receipt"

    run h space (Just commit) site Cleanup >>= \case
      CleanedUp -> pure ()
      _ -> fail "cleanup was refused"
    gone <- not <$> doesDirectoryExist files
    unless gone (fail "the workspace remains after cleanup")
    pass "cleanup settles the workspace and removes its private copy"
  putStrLn "Contained machine backend passed (8 cases)."
  where
    site = SiteControl (operationNamed "op-site")
    pass label = putStrLn ("PASS " <> label)

-- The fixture -------------------------------------------------------------------------

-- | A repository on @main@ with @AGENTS.md@ and the payload's inputs: @src/mode@
-- names its mode and @src/dependency.txt@ the dependency it validates.
fixtureRepository :: FilePath -> IO ()
fixtureRepository source = do
  _ <- git source ["init", "-q", "-b", "main"]
  forM_ [("user.name", "Fixture"), ("user.email", "fixture@example.invalid"), ("commit.gpgsign", "false")] \(key, value) -> git source ["config", key, value]
  createDirectoryIfMissing True (source </> "src")
  writeFile (source </> "AGENTS.md") "Work carefully.\n"
  writeFile (source </> "src" </> "mode") "complete\n"
  writeFile (source </> "src" </> "dependency.txt") "new dependency\n"
  writeFile (source </> "src" </> "notes.md") "first\n"
  void (git source ["add", "-A"])
  void (git source ["commit", "-q", "-m", "fixture"])

git :: FilePath -> [String] -> IO String
git directory arguments = do
  (code, out, err) <- readProcessWithExitCode "git" ("-C" : directory : arguments) ""
  case code of
    ExitSuccess -> pure out
    ExitFailure _ -> fail ("git " <> unwords arguments <> ": " <> err)

-- | A @SystemdProcess@ approvals file over the fixture repository, approving
-- @upgrade-agent@ with every workspace capability and the payload as rule
-- @validate@.
approvals :: FilePath -> FilePath -> FilePath -> FilePath -> Text -> IO MachinePolicy
approvals root schema source probe properties = do
  let path = root </> "local-operator.dhall"
  writeFile path . unlines $
    [ "let L = " <> schema,
      "in  L.Approvals::{ repositories = [ L.Repository::{ identity = \"mori://fixture/repo\", source = Some " <> show source <> ", base = \"main\" } ]",
      ", agents = [ L.AgentApproval::{ agent = \"upgrade-agent\", repository = \"mori://fixture/repo\", capabilities = [ \"workspace.read\", \"workspace.edit\", \"workspace.git\", \"workspace.exec\" ], rules = [ L.Rule::{ name = \"validate\", argv = [ " <> show probe <> ", \"validate\" ], timeoutSeconds = 300, outputBytes = 262144 } ] } ]",
      ", machine = Some L.Machine::{ containment = L.Containment.SystemdProcess { properties = " <> show properties <> ", identities = { first = 61000, count = 100 } }, ceilings = L.Ceilings.default // { concurrentCommands = 4 } } }"
    ]
  either (fail . Text.unpack . renderPolicyError) pure =<< loadMachinePolicy processCheckoutResolver path

-- The daemon ----------------------------------------------------------------------------

data Harness = Harness
  { machine :: !MachineId,
    ledger :: !Ledger,
    handler :: !MachineSessionHandler,
    sent :: !(IORef [ReceiptEnvelope])
  }

-- | The handler and host over the ledger, as the daemon's @run@ wires them,
-- with a receipt sink that refuses a receipt the ledger does not hold yet.
withDaemon :: MachinePolicy -> MachineId -> Ledger -> [CommandEnvelope] -> Backend -> (Harness -> IO a) -> IO a
withDaemon policy machine ledger inProgress backend use = do
  sent <- newIORef []
  current <- newIORef policy
  lock <- newMVar ()
  queue <- newTBQueueIO 16
  let sink receipt = do
        lookupCommand ledger receipt.commandId >>= \case
          Ledger.KnownWithReceipt held | held == receipt -> pure ()
          _ -> fail "a receipt reached the session before the ledger held it"
        atomicModifyIORef' sent \held -> (held <> [receipt], ())
      -- The handler's admissions and refusals, at Info, on standard error.
      handlerLog = Logger {minLevel = Info, sink = Bytes.hPutStr stderr . (<> "\n")}
      handlerEnv =
        HandlerEnv
          { policy = current,
            self = machine,
            ledger,
            lock,
            admitted = queue,
            sendReceipt = sink,
            fatal = \problem -> hPutStrLn stderr ("handler fatal " <> show problem) >> fail (show problem),
            logger = handlerLog
          }
      hostEnv =
        HostEnv
          { machine,
            policy = readIORef current,
            ledger,
            backend,
            clock = getCurrentTime,
            -- Host events go to standard error, the fixture's private
            -- machine.log; a fatal error is reported there before the worker
            -- thread that met it fails.
            emit = \event -> hPutStrLn stderr ("host " <> show event),
            fatal = \problem -> hPutStrLn stderr ("host fatal " <> show problem) >> fail (show problem),
            afterRetained = const (pure ())
          }
  withHost hostEnv inProgress queue \host -> do
    setSender host sink
    use Harness {machine, ledger, handler = machineHandler handlerEnv, sent}

-- Commands ------------------------------------------------------------------------------

operationNamed :: Text -> OperationId
operationNamed name = either (error . Text.unpack) id (parseOperationId name)

dispatchFor :: Text -> IO CommandOrigin
dispatchFor name = do
  attempt <- newAttemptId
  owner <- either (fail . Text.unpack) pure (parseClaimOwner "worker-1")
  -- A claimed attempt's generation is always past the initial one.
  pure (ToolDispatch (operationNamed name) attempt owner (advanceRevision initialRevision))

envelope :: Harness -> WorkspaceRef -> Maybe (WorkspaceCoordinate "git-object") -> CommandOrigin -> MachineOperation -> IO CommandEnvelope
envelope h workspace base origin operation = do
  commandId <- newMachineCommandId
  now <- getCurrentTime
  assignment <- either (fail . Text.unpack) pure (parseAssignmentKey "assignment-1")
  principal <- either (fail . Text.unpack) pure (mkAgentName "upgrade-agent")
  identity <- either (fail . Text.unpack) pure (mkAgentPrincipal "agent_upgrade")
  pure
    CommandEnvelope
      { commandId,
        binding =
          CommandBinding
            { machine = h.machine,
              workspace,
              bindingDigest = workspaceCoordinate "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              repository = repositoryId "mori://fixture/repo",
              base,
              assignment,
              principal,
              owner = VerifiedIdentity identity,
              epoch = initialRevision,
              origin
            },
        operation,
        deadline = addUTCTime 3600 now,
        issuedAt = now
      }

-- | A fresh command, through the handler, to its receipt's outcome.
run :: Harness -> WorkspaceRef -> Maybe (WorkspaceCoordinate "git-object") -> CommandOrigin -> MachineOperation -> IO MachineOutcome
run h workspace base origin operation = do
  command <- envelope h workspace base origin operation
  h.handler.onCommand command
  receiptOf h command.commandId

-- | The first receipt for a command, waiting up to three minutes.
receiptOf :: Harness -> MachineCommandId -> IO MachineOutcome
receiptOf h commandId = go (1800 :: Int)
  where
    go 0 = fail "no receipt for a command"
    go n =
      filter ((== commandId) . (.commandId)) <$> readIORef h.sent >>= \case
        receipt : _ -> pure receipt.outcome
        [] -> threadDelay 100000 >> go (n - 1)

-- | The outcome the ledger retains for a command, waiting up to three
-- minutes. A resumed command's receipt may be retained before the session's
-- sender is set, so the ledger is the witness.
retained :: Harness -> MachineCommandId -> IO MachineOutcome
retained h commandId = go (1800 :: Int)
  where
    go 0 = fail "no retained receipt for a command"
    go n =
      lookupCommand h.ledger commandId >>= \case
        Ledger.KnownWithReceipt receipt -> pure receipt.outcome
        _ -> threadDelay 100000 >> go (n - 1)

-- | The payload's launch counter: one @1@ per launch in a non-complete mode.
launchCount :: Harness -> WorkspaceRef -> WorkspaceCoordinate "git-object" -> IO Bytes.ByteString
launchCount h workspace commit = do
  origin <- dispatchFor "op-count"
  run h workspace (Just commit) origin (ReadFile (workspaceCoordinate "src/launch-count") (either (error . Text.unpack) id (parseCapturedBytes 64))) >>= \case
    FileRead _ content _ -> pure (boundedContentBytes content)
    _ -> fail "the launch count was not read"

validateRule :: RuleName
validateRule = either (error . Text.unpack) id (Approvals.mkRuleName "validate")

launchInput :: Integer -> LaunchInput
launchInput seconds = either (error . Text.unpack) id (mkLaunchInput (Just (fromInteger seconds)) (Just 65536))

launch :: Harness -> WorkspaceRef -> WorkspaceCoordinate "git-object" -> Text -> Integer -> IO MachineOutcome
launch h workspace commit name seconds = do
  origin <- dispatchFor name
  run h workspace (Just commit) origin (LaunchProcess validateRule (launchInput seconds))

setMode :: Harness -> WorkspaceRef -> WorkspaceCoordinate "git-object" -> Text -> IO ()
setMode h workspace commit mode = do
  origin <- dispatchFor "op-mode"
  run h workspace (Just commit) origin (ReplaceFile Replacement {path = workspaceCoordinate "src/mode", expected = Just (contentDigest "complete\n"), content = mode <> "\n"}) >>= \case
    FileReplaced receipt | receipt.state == EditApplied -> pure ()
    _ -> fail "the mode was not replaced"

-- | Observe a launched operation until it reaches a phase.
observeUntil :: Harness -> WorkspaceRef -> WorkspaceCoordinate "git-object" -> CommandOrigin -> ProcessPhase -> IO ()
observeUntil h workspace commit origin phase = go (300 :: Int)
  where
    go 0 = fail "the process never reached the expected phase"
    go n =
      run h workspace (Just commit) origin ObserveProcess >>= \case
        ProcessObserved view _ | view.phase == phase -> pure ()
        ProcessObserved _ _ -> threadDelay 200000 >> go (n - 1)
        _ -> fail "the observation was refused"

-- | A settled view with the expected termination, its exit status and stdout.
expectSettled :: String -> ProcessTermination -> MachineOutcome -> IO (Maybe Int, Bytes.ByteString)
expectSettled label termination = \case
  ProcessObserved view output
    | view.phase == ProcessSettled,
      Just receipt <- view.receipt -> do
        unless (receipt.termination == termination) $
          fail (label <> " settled as " <> show receipt.termination <> " with exit status " <> show (processExitStatusNumber <$> receipt.exitCode) <> " and stderr " <> show (Bytes.take 512 (boundedContentBytes output.stderr.bytes)))
        unless (outputBytes output <= 65536) (fail (label <> " output exceeds its bound"))
        pure (processExitStatusNumber <$> receipt.exitCode, boundedContentBytes output.stdout.bytes)
  ProcessObserved view _ -> fail (label <> " did not settle: " <> show view.phase)
  _ -> fail (label <> " was refused")
  where
    outputBytes output = Bytes.length (boundedContentBytes output.stdout.bytes) + Bytes.length (boundedContentBytes output.stderr.bytes)

-- | Fail naming the outcome the machine answered instead.
unexpected :: String -> MachineOutcome -> IO a
unexpected label outcome = fail (label <> ": " <> Text.unpack (Text.Encoding.decodeUtf8Lenient (Bytes.toStrict (Aeson.encode (outcomeValue outcome)))))
