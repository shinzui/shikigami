{-# LANGUAGE DataKinds #-}

-- | The daemon's host and its local-host backend (plan 121, Milestone 1),
-- driven through the real handler, host, backend and ledger over a real Git
-- fixture repository, with an in-memory receipt sink and no socket. Every
-- receipt the sink receives must already be in the ledger.
module MachinePack.HostSpec (tests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar (newMVar)
import Control.Concurrent.STM (newTBQueueIO)
import Control.Exception (throwIO)
import Control.Monad (forM, forM_, forever, unless, when)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.ByteString.Char8 qualified as Char8
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (isPrefixOf)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (addUTCTime, getCurrentTime)
import Data.Unique (hashUnique, newUnique)
import MachinePack.Admission (AdmissionState (..), AppliedFence (..), admitCommand, appliedFence)
import MachinePack.Bounds (contentBytes)
import MachinePack.Client (MachineSessionHandler (..))
import MachinePack.CommandFixture (Fixture (..), newFixture, revisionAt)
import MachinePack.Handler
import MachinePack.Host
import MachinePack.Host.Local
import MachinePack.Ledger
import MachinePack.Policy (MachinePolicy)
import MachinePack.PolicyFixture (fixtureRepository, fixtureRoot, loadExpression, withPolicyFixture)
import MachinePack.Protocol
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Claim (ClaimOwner)
import Shikigami.Execution.Identity (OperationId, newAttemptId)
import Shikigami.Log (Level (..), Logger (..))
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (StateRevision)
import Shikigami.Trust.LocalOperator.Approvals (mkRuleName)
import Shikigami.WorkerSession.Transfer (FenceOutcome (..), matchesFence)
import Shikigami.Workspace.GitTypes (GitCandidate (..), GitCommitRequest (..))
import Shikigami.Workspace.Instructions (InstructionBundle, bundleDigest, mkInstructionBundle)
import Shikigami.Workspace.Provider (FileReceipt (..), ReceiptState (..), Replacement (..), contentDigest)
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Value (CapturedBytes, OutputTruncation (..), WorkspaceCoordinate, parseCapturedBytes, workspaceCoordinate, workspaceCoordinateText)
import System.Directory (createDirectory, doesDirectoryExist, doesFileExist, findExecutable, listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import System.Process (readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "MachineHost"
    [ hostCase "provisioning resolves the approved base on the machine and a replay keeps the recorded commit" \setup -> withDaemon setup \h -> do
        before <- sourceState setup
        main' <- git setup.source ["rev-parse", "main"]
        (commit, bundle) <- provisioned h setup.first (selector "main")
        workspaceCoordinateText commit @?= main'
        bundleDigest bundle @?= bundleDigest (bundleFor commit)
        let worktree = worktreeOf setup setup.first
        branch <- git worktree ["symbolic-ref", "--short", "HEAD"]
        assertBool ("the run branch is the agent's: " <> Text.unpack branch) ("shikigami/upgrade-agent/" `Text.isPrefixOf` branch)
        git worktree ["status", "--porcelain"] >>= (@?= "")
        _ <- git worktree ["diff", "--quiet", main']
        -- The branch moves; provisioning the same workspace again keeps the
        -- recorded commit.
        writeSource setup "notes.md" "moved\n" >> commitSource setup "moved"
        (again, _) <- provisioned h setup.first (selector "main")
        again @?= commit
        -- A later command at another base is refused by admission.
        moved <- workspaceCoordinate <$> git setup.source ["rev-parse", "main"]
        run h setup.first (Just moved) (dispatchOf h) (ReadFile (workspaceCoordinate "notes.md") (captured 4096))
          >>= (@?= RefusedByMachine UnknownRepository)
        -- An ancestor of the base, as a partition successor's explicit base.
        first' <- git setup.source ["rev-parse", "main~2"]
        (ancestor, _) <- provisioned h setup.second (selector first')
        workspaceCoordinateText ancestor @?= first'
        -- A commit off the base's history, and an absent one, provision
        -- nothing.
        side <- git setup.source ["rev-parse", "side"]
        forM_ [side, Text.replicate 40 "e"] \exact -> do
          outcome <- run h setup.third Nothing (siteOf h) (Provision (selector exact))
          outcome @?= RefusedByMachine UnknownRepository
        doesDirectoryExist (worktreeOf setup setup.third) >>= (@?= False)
        branches <- git setup.source ["branch", "--list", "shikigami/*"]
        length (Text.lines branches) @?= 2
        state <- admissionState h.ledger h.fixture.here
        Map.member setup.third state.provisioned @?= False
        after <- sourceState setup
        after.status @?= before.status
        after.branch @?= before.branch,
      hostCase "a read, a replace, a replayed frame and a stale digest" \setup -> withDaemon setup \h -> do
        (commit, bundle) <- provisioned h setup.first (selector "main")
        read' <- run h setup.first (Just commit) (dispatchOf h) (ReadFile (workspaceCoordinate "notes.md") (captured 262144))
        digest <- case read' of
          FileRead digest content truncation -> do
            boundedContentBytes content @?= "second\n"
            truncation @?= OutputUntruncated
            digest @?= contentDigest "second\n"
            pure digest
          _ -> assertFailure "not a read"
        replace <- command h setup.first (Just commit) (dispatchOf h) (ReplaceFile Replacement {path = workspaceCoordinate "notes.md", expected = Just digest, content = "third\n"})
        replaced <- outcomeOf h replace
        case replaced of
          FileReplaced receipt -> do
            receipt.state @?= EditApplied
            receipt.result @?= contentDigest "third\n"
            receipt.instructionDigest @?= bundleDigest bundle
          _ -> assertFailure "not a replacement"
        ByteString.readFile (worktreeOf setup setup.first </> "notes.md") >>= (@?= "third\n")
        -- The same frame again: the retained receipt, byte for byte.
        h.handler.onCommand replace
        sentFor h replace.commandId >>= \receipts -> case receipts of
          [first'', second''] -> Aeson.encode (receiptValue first'') @?= Aeson.encode (receiptValue second'')
          _ -> assertFailure ("expected two sends, got " <> show (length receipts))
        retainedCount h replace.commandId >>= (@?= 1)
        stale <- run h setup.first (Just commit) (dispatchOf h) (ReplaceFile Replacement {path = workspaceCoordinate "notes.md", expected = Just digest, content = "fourth\n"})
        case stale of
          FileReplaced receipt -> (receipt.state, receipt.result) @?= (EditRefused, contentDigest "third\n")
          _ -> assertFailure "not a refused replacement"
        ByteString.readFile (worktreeOf setup setup.first </> "notes.md") >>= (@?= "third\n")
        run h setup.first (Just commit) (dispatchOf h) (ReadFile (workspaceCoordinate "missing.md") (captured 4096))
          >>= (@?= RefusedByMachine PathUnavailable),
      hostCase "a file over the capture is cut and marked, and no receipt exceeds the content bound" \setup -> withDaemon setup \h -> do
        (commit, _) <- provisioned h setup.first (selector "main")
        outcome <- run h setup.first (Just commit) (dispatchOf h) (ReadFile (workspaceCoordinate "big.txt") (captured 262144))
        case outcome of
          FileRead _ content truncation -> (ByteString.length (boundedContentBytes content), truncation) @?= (262144, OutputTruncated)
          _ -> assertFailure "not a read"
        listed <- run h setup.first (Just commit) (dispatchOf h) (ListFiles (workspaceCoordinate "") (captured 4096))
        case listed of
          FilesListed paths truncation -> (workspaceCoordinateText <$> paths, truncation) @?= (["AGENTS.md", "big.txt", "notes.md"], OutputUntruncated)
          _ -> assertFailure "not a listing"
        receipts <- readIORef h.sent
        forM_ receipts \receipt -> do
          assertBool "a receipt within the content bound" (validReceipt receipt && outcomeContentBytes receipt.outcome <= contentBytes)
          assertBool "a frame within 2 MiB" (Lazy.length (Aeson.encode (receiptValue receipt)) < 2097152),
      hostCase "status, diff, and a commit a new attempt converges on" \setup -> withDaemon setup \h -> do
        (commit, _) <- provisioned h setup.first (selector "main")
        _ <- run h setup.first (Just commit) (dispatchOf h) (ReplaceFile Replacement {path = workspaceCoordinate "notes.md", expected = Just (contentDigest "second\n"), content = "third\n"})
        -- A new file is part of the status, the diff and the commit.
        _ <- run h setup.first (Just commit) (dispatchOf h) (ReplaceFile Replacement {path = workspaceCoordinate "added.md", expected = Nothing, content = "fresh\n"})
        let both = [workspaceCoordinate "added.md", workspaceCoordinate "notes.md"]
        run h setup.first (Just commit) (dispatchOf h) GitStatus >>= \case
          GitObserved head' changed Nothing -> (head', workspaceCoordinateText <$> changed) @?= (commit, workspaceCoordinateText <$> both)
          other -> assertFailure ("not a status: " <> show (outcomeName other))
        diff <- run h setup.first (Just commit) (dispatchOf h) (GitDiff (captured 32768))
        case diff of
          GitObserved head' changed (Just content) -> do
            (head', changed) @?= (commit, both)
            assertBool "the diff shows the edit" ("+third" `ByteString.isInfixOf` boundedContentBytes content)
            assertBool "the diff shows the new file" ("+fresh" `ByteString.isInfixOf` boundedContentBytes content)
          _ -> assertFailure "not a diff"
        let request = GitCommit GitCommitRequest {expectedParent = commit, message = workspaceCoordinate "Edit the notes"}
        committed <- run h setup.first (Just commit) (dispatchOf h) request
        candidate <- case committed of
          GitCommitted candidate -> pure candidate
          _ -> assertFailure "not a commit"
        let worktree = worktreeOf setup setup.first
        candidate.parent @?= commit
        git worktree ["rev-parse", workspaceCoordinateText candidate.result <> "^{tree}"] >>= (@?= workspaceCoordinateText candidate.tree)
        candidate.paths @?= both
        message <- git worktree ["log", "-1", "--format=%B"]
        assertBool "the commit carries its operation and machine" ("Shikigami-Operation: op-1" `Text.isInfixOf` message && "Shikigami-Machine: " `Text.isInfixOf` message)
        -- A new attempt of the same operation finds the commit.
        attempt <- newAttemptId
        retried <- run h setup.first (Just commit) (ToolDispatch (operationOf h) attempt (ownerOf h) (revisionAt 2)) request
        retried @?= committed
        git worktree ["rev-list", "--count", workspaceCoordinateText commit <> "..HEAD"] >>= (@?= "1"),
      hostCase "a receipt retained and not sent is sent once when the next session opens" \setup -> do
        held <- withDaemon setup \h -> do
          (commit, _) <- provisioned h setup.first (selector "main")
          receipts <- readIORef h.sent
          forM_ receipts \receipt -> h.handler.onAck receipt.commandId
          status <- command h setup.first (Just commit) (dispatchOf h) GitStatus
          atomicModifyIORef' h.holdFor \_ -> (Just status.commandId, ())
          h.handler.onCommand status
          eventually "the receipt is retained" do
            lookupCommand h.ledger status.commandId >>= \case
              KnownWithReceipt _ -> pure True
              _ -> pure False
          threadDelay 200000
          sentFor h status.commandId >>= (@?= [])
          pure status.commandId
        withDaemon setup \h -> do
          session <- newMachineSessionId
          h.handler.onSessionOpened session
          sent' <- readIORef h.sent
          map (.commandId) sent' @?= [held]
          lastResent h >>= (@?= Just 1)
          h.handler.onAck held
          h.handler.onSessionOpened session
          lastResent h >>= (@?= Just 0)
          length <$> readIORef h.sent >>= (@?= 1),
      hostCase "a started command resumes at start without admission, past its deadline, and a corrupt record stops the daemon" \setup -> do
        (machine, pending) <- withDaemon setup \h -> do
          (commit, _) <- provisioned h setup.first (selector "main")
          state <- admissionState h.ledger h.fixture.here
          now <- getCurrentTime
          read' <- command h setup.first (Just commit) (dispatchOf h) (ReadFile (workspaceCoordinate "notes.md") (captured 4096))
          let soon = CommandEnvelope {commandId = read'.commandId, binding = read'.binding, operation = read'.operation, deadline = addUTCTime 1 now, issuedAt = read'.issuedAt}
          admitted <- either (assertFailure . ("not admitted: " <>) . show) pure (admitCommand setup.policy state now soon)
          recordAdmitted h.ledger admitted >>= either (assertFailure . show) pure
          pure (h.fixture.here, soon)
        -- The command's deadline passes while the daemon is down.
        threadDelay 1200000
        let restart resumeWith check = do
              (ledger, recovered) <- either (assertFailure . show) pure =<< openLedger setup.state
              map (.commandId) recovered.inProgress @?= [pending.commandId]
              ran <- newIORef (0 :: Int)
              events <- newIORef []
              fatals <- newIORef []
              queue <- newTBQueueIO 4
              let backend =
                    Backend
                      { containment = NoProcessProfile,
                        run = \_ -> atomicModifyIORef' ran (\n -> (n + 1, ())) >> pure (Finished Unresolved),
                        settle = \_ -> pure (Right ()),
                        resume = resumeWith
                      }
                  env =
                    HostEnv
                      { machine,
                        policy = pure setup.policy,
                        ledger,
                        backend,
                        clock = getCurrentTime,
                        emit = \event -> atomicModifyIORef' events \held -> (held <> [event], ()),
                        fatal = \problem -> atomicModifyIORef' fatals \held -> (held <> [problem], ()),
                        afterRetained = const (pure ())
                      }
              withHost env recovered.inProgress queue \_ -> check ledger
              readIORef ran >>= (@?= 0)
              closeLedger ledger
              (,) <$> readIORef events <*> readIORef fatals
        (events, fatals) <- restart (\_ -> throwIO (RecordCorrupt "process-x/record.json")) \ledger ->
          lookupCommand ledger pending.commandId >>= (@?= KnownInProgress)
        fatals @?= [LedgerCorrupt "process-x/record.json"]
        assertBool "the corrupt record is reported" (RecordCorrupted "process-x/record.json" `elem` events)
        -- A record found corrupt while waiting stops the daemon and leaves
        -- the command in progress, with no receipt to settle it.
        (waitEvents, waitFatals) <- restart (\_ -> pure (Just (throwIO (RecordCorrupt "process-y/record.json")))) \ledger -> do
          threadDelay 300000
          lookupCommand ledger pending.commandId >>= (@?= KnownInProgress)
        waitFatals @?= [LedgerCorrupt "process-y/record.json"]
        assertBool "the corrupt record is reported" (RecordCorrupted "process-y/record.json" `elem` waitEvents)
        _ <- restart (\envelope -> pure (if envelope.commandId == pending.commandId then Just (threadDelay 100000 >> pure (WriteAdmitted True)) else Nothing)) \ledger ->
          eventually "the resumed outcome is the receipt" do
            lookupCommand ledger pending.commandId >>= \case
              KnownWithReceipt receipt -> pure (receipt.outcome == WriteAdmitted True)
              _ -> pure False
        pure (),
      hostCase "nothing uncommitted in the source reaches the worktree, the ledger or a receipt" \setup -> do
        marker <- ("UNCOMMITTED-MARKER-" <>) . show . hashUnique <$> newUnique
        writeSource setup "notes.md" (Text.pack marker <> "\n")
        writeSource setup "untracked.md" (Text.pack marker <> "\n")
        writeSource setup "staged.md" (Text.pack marker <> "\n")
        _ <- git setup.source ["add", "staged.md"]
        before <- sourceState setup
        withDaemon setup \h -> do
          (commit, _) <- provisioned h setup.first (selector "main")
          listed <- run h setup.first (Just commit) (dispatchOf h) (ListFiles (workspaceCoordinate "") (captured 4096))
          case listed of
            FilesListed paths _ -> workspaceCoordinateText <$> paths @?= ["AGENTS.md", "big.txt", "notes.md"]
            _ -> assertFailure "not a listing"
          forM_ ["AGENTS.md", "notes.md", "untracked.md", "staged.md"] \path ->
            run h setup.first (Just commit) (dispatchOf h) (ReadFile (workspaceCoordinate path) (captured 4096))
          _ <- run h setup.first (Just commit) (dispatchOf h) (ReplaceFile Replacement {path = workspaceCoordinate "notes.md", expected = Just (contentDigest "second\n"), content = "edited\n"})
          _ <- run h setup.first (Just commit) (dispatchOf h) GitStatus
          _ <- run h setup.first (Just commit) (dispatchOf h) (GitDiff (captured 32768))
          _ <- run h setup.first (Just commit) (dispatchOf h) (GitCommit GitCommitRequest {expectedParent = commit, message = workspaceCoordinate "Edit"})
          receipts <- readIORef h.sent
          forM_ receipts \receipt -> assertBool "no receipt carries the marker" (not (Char8.pack marker `ByteString.isInfixOf` Lazy.toStrict (Aeson.encode (receiptValue receipt))))
        found <- filesContaining (Char8.pack marker) setup.state
        found @?= []
        after <- sourceState setup
        after @?= before,
      hostCase "a fence answers with a matching proof, makes the old epoch stale, and a retry is answered from the ledger" \setup -> withDaemon setup \h -> do
        (commit, _) <- provisioned h h.fixture.first (selector "main")
        fence' <- command h h.fixture.first (Just commit) (siteOf h) (FenceOwner h.fixture.intentT)
        fenced <- outcomeOf h fence'
        case fenced of
          Fenced (FencedAndSettled proof) -> assertBool "the proof matches the transfer" (matchesFence h.fixture.intentT proof)
          _ -> assertFailure "not fenced"
        state <- admissionState h.ledger h.fixture.here
        ((.fencedBelow) <$> appliedFence h.fixture.first state.fences) @?= Just (revisionAt 4)
        run h h.fixture.first (Just commit) (dispatchOf h) GitStatus
          >>= (@?= RefusedByMachine StaleEpoch)
        retried <- run h h.fixture.first (Just commit) (siteOf h) (FenceOwner h.fixture.intentT)
        retried @?= fenced
        fenceOutcomeCommand h.ledger h.fixture.first >>= (@?= Just fence'.commandId),
      hostCase "process tools are refused, and no hook of the source repository runs" \setup -> do
        let ran = setup.root </> "hook-ran"
        forM_ ["post-checkout", "post-commit", "pre-commit"] \hook -> do
          let path = setup.source </> ".git" </> "hooks" </> hook
          writeFile path ("#!/bin/sh\ntouch " <> ran <> "\n")
          setFileMode path 0o755
        withDaemon setup \h -> do
          (commit, _) <- provisioned h setup.first (selector "main")
          _ <- run h setup.first (Just commit) (dispatchOf h) (ReplaceFile Replacement {path = workspaceCoordinate "notes.md", expected = Just (contentDigest "second\n"), content = "hooked\n"})
          committed <- run h setup.first (Just commit) (dispatchOf h) (GitCommit GitCommitRequest {expectedParent = commit, message = workspaceCoordinate "Edit"})
          case committed of
            GitCommitted _ -> pure ()
            _ -> assertFailure "not a commit"
          rule <- either (assertFailure . Text.unpack) pure (mkRuleName "build")
          input <- either (assertFailure . Text.unpack) pure (mkLaunchInput (Just 60) (Just 4096))
          launch <- command h setup.first (Just commit) (dispatchOf h) (LaunchProcess rule input)
          -- Admission refuses it under this policy; a policy with a process
          -- profile admits it, and the local backend still refuses.
          outcomeOf h launch >>= (@?= RefusedByMachine (OutsidePolicy ProcessClass))
          state <- admissionState h.ledger h.fixture.here
          now <- getCurrentTime
          launched <- command h setup.first (Just commit) (dispatchOf h) (LaunchProcess rule input)
          admitted <- either (assertFailure . ("not admitted: " <>) . show) pure (admitCommand setup.contained state now launched)
          (localHostBackend LocalHostSettings {stateDirectory = setup.state, ledger = h.ledger, machine = h.fixture.here}).run admitted
            >>= finished
            >>= (@?= RefusedByMachine UnqualifiedContainment)
        doesFileExist ran >>= (@?= False),
      testCase "the daemon's sources import no store, database or application module" do
        daemonSources <- map ("daemon/MachinePack" </>) <$> listDirectory "daemon/MachinePack"
        hostSources <- map ("daemon/MachinePack/Host" </>) <$> listDirectory "daemon/MachinePack/Host"
        let sources = filter (".hs" `isSuffixOfPath`) (daemonSources <> hostSources) <> ["../machine-distribution/app/machine/Main.hs"]
        offending <- fmap concat . forM sources $ \source -> do
          text <- Text.Encoding.decodeUtf8 <$> ByteString.readFile source
          pure [(source, line) | line <- Text.lines text, "import " `Text.isPrefixOf` line, forbidden (Text.words line)]
        offending @?= []
    ]
  where
    isSuffixOfPath suffix path = reverse suffix `isPrefixOf` reverse path
    forbidden = \case
      "import" : rest -> case filter (/= "qualified") rest of
        name : _ -> name `elem` ["MachinePack.Store", "Shikigami.App"] || any (`Text.isPrefixOf` name) ["Hasql.", "Kiroku."] || "Store" `Text.isSuffixOf` name
        [] -> False
      _ -> False

-- The fixture -------------------------------------------------------------------------

data Setup = Setup
  { root :: !FilePath,
    source :: !FilePath,
    state :: !FilePath,
    policy :: !MachinePolicy,
    -- | The same, with a systemd process profile and an approved rule.
    contained :: !MachinePolicy,
    first :: !WorkspaceRef,
    second :: !WorkspaceRef,
    third :: !WorkspaceRef
  }

data Harness = Harness
  { fixture :: !Fixture,
    ledger :: !Ledger,
    handler :: !MachineSessionHandler,
    sent :: !(IORef [ReceiptEnvelope]),
    events :: !(IORef [HostEvent]),
    violations :: !(IORef [MachineCommandId]),
    holdFor :: !(IORef (Maybe MachineCommandId))
  }

-- | A fixture repository on @main@ with two commits (an @AGENTS.md@, a
-- @notes.md@ and a 300 KiB @big.txt@) and a @side@ branch off its root, an
-- approvals file hosting it with no process tools, and a state directory.
hostCase :: String -> (Setup -> Assertion) -> TestTree
hostCase name body = testCase name (withSetup body)

withSetup :: (Setup -> Assertion) -> Assertion
withSetup body = withPolicyFixture \policies -> do
  let root = fixtureRoot policies
      source = root </> "repo"
      state = root </> "state"
  createDirectory state
  _ <- git source ["symbolic-ref", "HEAD", "refs/heads/main"]
  forM_ [("user.name", "Fixture"), ("user.email", "fixture@example.invalid"), ("commit.gpgsign", "false")] \(key, value) -> git source ["config", key, value]
  writeFile (source </> "AGENTS.md") "Work carefully.\n"
  writeFile (source </> "notes.md") "first\n"
  _ <- git source ["add", "-A"] >> git source ["commit", "-q", "-m", "first"]
  _ <- git source ["branch", "side"]
  writeFile (source </> "notes.md") "second\n"
  ByteString.writeFile (source </> "big.txt") (Char8.replicate 307200 'x')
  _ <- git source ["add", "-A"] >> git source ["commit", "-q", "-m", "second"]
  _ <- git source ["checkout", "-q", "side"]
  writeFile (source </> "side.md") "side\n"
  _ <- git source ["add", "-A"] >> git source ["commit", "-q", "-m", "side"]
  _ <- git source ["checkout", "-q", "main"]
  policy <-
    loadExpression
      policies
      ( unwords
          [ "L.Approvals::{ repositories = [ L.Repository::{ identity = " <> show fixtureRepository <> ", source = Some checkout, base = \"main\" } ]",
            ", agents = [ L.AgentApproval::{ agent = \"upgrade-agent\", repository = " <> show fixtureRepository <> ", capabilities = [ \"workspace.read\", \"workspace.edit\", \"workspace.git\" ], rules = [] : List L.Rule.Type } ]",
            ", machine = Some L.Machine::{ containment = L.Containment.NoProcessTools, ceilings = L.Ceilings.default } }"
          ]
      )
      >>= either (assertFailure . show) pure
  program <- maybe (assertFailure "no `true` on PATH") pure =<< findExecutable "true"
  contained <-
    loadExpression
      policies
      ( unwords
          [ "L.Approvals::{ repositories = [ L.Repository::{ identity = " <> show fixtureRepository <> ", source = Some checkout, base = \"main\" } ]",
            ", agents = [ L.AgentApproval::{ agent = \"upgrade-agent\", repository = " <> show fixtureRepository <> ", capabilities = [ \"workspace.read\", \"workspace.edit\", \"workspace.git\", \"workspace.exec\" ], rules = [ L.Rule::{ name = \"build\", argv = [ " <> show program <> " ], timeoutSeconds = 900, outputBytes = 1048576 } ] } ]",
            ", machine = Some L.Machine::{ containment = L.Containment.SystemdProcess { properties = \"sha256:" <> replicate 64 'a' <> "\", identities = { first = 61000, count = 100 } }, ceilings = L.Ceilings.default } }"
          ]
      )
      >>= either (assertFailure . show) pure
  body
    Setup
      { root,
        source,
        state,
        policy,
        contained,
        first = WorkspaceRef {provider = workspaceCoordinate "shikigami.machines/1", resource = workspaceCoordinate "run-a"},
        second = WorkspaceRef {provider = workspaceCoordinate "shikigami.machines/1", resource = workspaceCoordinate "run-b"},
        third = WorkspaceRef {provider = workspaceCoordinate "shikigami.machines/1", resource = workspaceCoordinate "run-c"}
      }

-- | Open the ledger and run the handler and host over it, as the daemon's
-- @run@ does, until the action returns.
withDaemon :: Setup -> (Harness -> IO a) -> IO a
withDaemon setup use = do
  fixture <- newFixture
  (ledger, recovered) <- either (assertFailure . show) pure =<< openLedger setup.state
  sent <- newIORef []
  events <- newIORef []
  violations <- newIORef []
  holdFor <- newIORef Nothing
  policyRef <- newIORef setup.policy
  lock <- newMVar ()
  queue <- newTBQueueIO (fromIntegral admittedQueueCapacity)
  let sink receipt = do
        lookupCommand ledger receipt.commandId >>= \case
          KnownWithReceipt retained | retained == receipt -> pure ()
          _ -> atomicModifyIORef' violations \held -> (receipt.commandId : held, ())
        atomicModifyIORef' sent \held -> (held <> [receipt], ())
      handlerEnv =
        HandlerEnv
          { policy = policyRef,
            self = fixture.here,
            ledger,
            lock,
            admitted = queue,
            sendReceipt = sink,
            fatal = \problem -> assertFailure ("ledger error: " <> show problem),
            logger = Logger {minLevel = Error, sink = const (pure ())}
          }
      hostEnv =
        HostEnv
          { machine = fixture.here,
            policy = readIORef policyRef,
            ledger,
            backend = localHostBackend LocalHostSettings {stateDirectory = setup.state, ledger, machine = fixture.here},
            clock = getCurrentTime,
            emit = \event -> atomicModifyIORef' events \held -> (held <> [event], ()),
            fatal = \problem -> assertFailure ("ledger error: " <> show problem),
            -- A held command stops between retaining and sending, as a
            -- daemon killed there would.
            afterRetained = \commandId -> readIORef holdFor >>= \held -> when (held == Just commandId) (forever (threadDelay 1000000))
          }
  result <- withHost hostEnv recovered.inProgress queue \host -> do
    setSender host sink
    let harness = Harness {fixture, ledger, handler = (machineHandler handlerEnv) {onSessionOpened = \session -> () <$ resendUnacknowledged host session}, sent, events, violations, holdFor}
    out <- use harness
    readIORef violations >>= (@?= [])
    pure out
  closeLedger ledger
  pure result

-- Commands --------------------------------------------------------------------------

command :: Harness -> WorkspaceRef -> Maybe (WorkspaceCoordinate "git-object") -> CommandOrigin -> MachineOperation -> IO CommandEnvelope
command h workspace base origin operation = atEpoch h (revisionAt 3) workspace base origin operation

atEpoch :: Harness -> StateRevision "worker-owner" -> WorkspaceRef -> Maybe (WorkspaceCoordinate "git-object") -> CommandOrigin -> MachineOperation -> IO CommandEnvelope
atEpoch h epoch workspace base origin operation = do
  commandId <- newMachineCommandId
  now <- getCurrentTime
  assignment <- either (assertFailure . show) pure (parseAssignmentKey "assignment-1")
  pure
    CommandEnvelope
      { commandId,
        binding =
          CommandBinding
            { machine = h.fixture.here,
              workspace,
              bindingDigest = workspaceCoordinate "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              repository = repositoryId fixtureRepository,
              base,
              assignment,
              principal = h.fixture.agent,
              owner = h.fixture.identity,
              epoch,
              origin
            },
        operation,
        deadline = addUTCTime 3600 now,
        issuedAt = now
      }

-- | A fresh command at epoch 3, through the handler, to its outcome.
run :: Harness -> WorkspaceRef -> Maybe (WorkspaceCoordinate "git-object") -> CommandOrigin -> MachineOperation -> IO MachineOutcome
run h workspace base origin operation = command h workspace base origin operation >>= outcomeOf h

-- | Hand the command to the handler and wait for its receipt.
outcomeOf :: Harness -> CommandEnvelope -> IO MachineOutcome
outcomeOf h envelope = do
  before <- length <$> sentFor h envelope.commandId
  h.handler.onCommand envelope
  eventually "a receipt for the command" ((> before) . length <$> sentFor h envelope.commandId)
  sentFor h envelope.commandId >>= \case
    [] -> assertFailure "no receipt"
    receipts -> pure (last receipts).outcome

provisioned :: Harness -> WorkspaceRef -> BaseSelector -> IO (WorkspaceCoordinate "git-object", InstructionBundle)
provisioned h workspace base =
  command h workspace Nothing (siteOf h) (Provision base) >>= outcomeOf h >>= \case
    Provisioned commit bundle -> pure (commit, bundle)
    other -> assertFailure ("not provisioned: " <> Text.unpack (outcomeName other))

sentFor :: Harness -> MachineCommandId -> IO [ReceiptEnvelope]
sentFor h commandId = filter ((== commandId) . (.commandId)) <$> readIORef h.sent

retainedCount :: Harness -> MachineCommandId -> IO Int
retainedCount h commandId = length . filter retained <$> readIORef h.events
  where
    retained = \case
      ReceiptRetained command' _ _ -> command' == commandId
      _ -> False

lastResent :: Harness -> IO (Maybe Natural)
lastResent h = (\events -> case [count | Resent _ count <- events] of [] -> Nothing; counts -> Just (last counts)) <$> readIORef h.events

dispatchOf :: Harness -> CommandOrigin
dispatchOf h = h.fixture.dispatch (revisionAt 1)

siteOf :: Harness -> CommandOrigin
siteOf h = h.fixture.site

operationOf :: Harness -> OperationId
operationOf h = case h.fixture.site of
  SiteControl operation -> operation
  ToolDispatch operation _ _ _ -> operation

ownerOf :: Harness -> ClaimOwner
ownerOf h = case h.fixture.dispatch (revisionAt 1) of
  ToolDispatch _ _ owner _ -> owner
  SiteControl _ -> error "the fixture's dispatch is a tool dispatch"

selector :: Text -> BaseSelector
selector = either (error . Text.unpack) id . parseBaseSelector

captured :: Integer -> CapturedBytes
captured = either (error . Text.unpack) id . parseCapturedBytes

bundleFor :: WorkspaceCoordinate "git-object" -> InstructionBundle
bundleFor commit = either (error . show) id (mkInstructionBundle 65536 (repositoryId fixtureRepository) commit [(workspaceCoordinate "AGENTS.md", "Work carefully.")])

worktreeOf :: Setup -> WorkspaceRef -> FilePath
worktreeOf setup workspace = hostRoot setup.state </> "worktrees" </> "fixture-repo" </> take 32 (workspaceKey workspace)

-- The source checkout ---------------------------------------------------------------

data SourceState = SourceState {branch :: !Text, status :: !Text}
  deriving stock (Eq, Show)

sourceState :: Setup -> IO SourceState
sourceState setup = SourceState <$> git setup.source ["symbolic-ref", "--short", "HEAD"] <*> git setup.source ["status", "--porcelain"]

writeSource :: Setup -> FilePath -> Text -> IO ()
writeSource setup path text = ByteString.writeFile (setup.source </> path) (Text.Encoding.encodeUtf8 text)

commitSource :: Setup -> Text -> IO ()
commitSource setup message = () <$ (git setup.source ["add", "-A"] >> git setup.source ["commit", "-q", "-m", message])

git :: FilePath -> [Text] -> IO Text
git directory arguments = do
  (code, out, err) <- readProcessWithExitCode "git" ("-C" : directory : (Text.unpack <$> arguments)) ""
  case code of
    ExitSuccess -> pure (Text.strip (Text.pack out))
    ExitFailure _ -> assertFailure ("git " <> unwords (Text.unpack <$> arguments) <> " failed: " <> err)

-- | Every regular file under the directory whose bytes contain the needle.
filesContaining :: ByteString.ByteString -> FilePath -> IO [FilePath]
filesContaining needle directory = do
  entries <- listDirectory directory
  fmap concat . forM entries $ \entry -> do
    let path = directory </> entry
    isDirectory <- doesDirectoryExist path
    if isDirectory
      then filesContaining needle path
      else do
        bytes <- ByteString.readFile path
        pure [path | needle `ByteString.isInfixOf` bytes]

eventually :: String -> IO Bool -> IO ()
eventually label check = go (200 :: Int)
  where
    go 0 = assertFailure label
    go n = check >>= \done -> unless done (threadDelay 25000 >> go (n - 1))

-- | A backend's answer, waiting for a launched process when there is one.
finished :: Execution -> IO MachineOutcome
finished = \case
  Finished outcome -> pure outcome
  Settling wait -> wait
