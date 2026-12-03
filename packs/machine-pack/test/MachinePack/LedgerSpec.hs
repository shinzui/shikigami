-- | The ledger (plan 120, Milestone 3), in a temporary state directory:
-- recovery after a simulated kill, acknowledgement, the provisioned commit,
-- fence monotonicity, corruption, the record bound and the command bound.
module MachinePack.LedgerSpec (tests) where

import Control.Exception (bracket)
import Control.Monad (forM_, replicateM)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Base64 qualified as Base64
import Data.ByteString.Lazy qualified as Lazy
import Data.List qualified as List
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Data.Unique (hashUnique, newUnique)
import MachinePack.Admission
import MachinePack.CommandFixture
import MachinePack.Daemon.Status (DaemonStatus (..), StatusError (..), newStatusRecorder, readDaemonStatus, recordConnection)
import MachinePack.Identity (createIdentity, identityPublicKey, recordEnrolledMachine)
import MachinePack.Ledger
import MachinePack.PolicyFixture
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Repository (repositoryId)
import Shikigami.Workspace.Instructions (mkInstructionBundle)
import Shikigami.Workspace.Value (OutputTruncation (..), workspaceCoordinate)
import System.Directory (createDirectory, doesDirectoryExist, getTemporaryDirectory, removePathForcibly)
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine ledger"
    [ ledgerCase "status reads the identity, the recorded connection and the ledger's counts, never the key, and refuses a corrupt record" \_ root admit -> do
        setFileMode root 0o700
        offer <- newEnrollmentOfferId
        pin <- either (assertFailure . show) pure (parseCertificateFingerprint (Text.replicate 64 "c"))
        created <- either (assertFailure . show) pure =<< createIdentity root offer pin
        machine <- newMachineId
        identity <- either (assertFailure . show) pure =<< recordEnrolledMachine root created machine
        (running, admittedRunning) <- admit
        (answered, admittedAnswered) <- admit
        withLedger root \ledger -> do
          expectRight (recordAdmitted ledger admittedRunning)
          expectRight (recordAdmitted ledger admittedAnswered)
          expectRight (recordReceipt ledger (receiptFor answered CleanedUp))
        -- Without a status record the daemon never connected in this run.
        before <- either (assertFailure . show) pure =<< readDaemonStatus root
        (before.fingerprint, before.gatewayPin, before.connection, before.containment) @?= (keyFingerprint (identityPublicKey identity), pin, NeverConnected, Nothing)
        before.ledger @?= LedgerSummary {inProgress = 1, unacknowledged = 1, acknowledged = 0, fencedWorkspaces = 0}
        recorder <- newStatusRecorder root NoProcessProfile
        session <- newMachineSessionId
        recordConnection recorder (Connected (read "2026-12-03 10:00:00 UTC") session)
        after <- either (assertFailure . show) pure =<< readDaemonStatus root
        (after.connection, after.containment) @?= (Connected (read "2026-12-03 10:00:00 UTC") session, Just NoProcessProfile)
        let encoded = Lazy.toStrict (Aeson.encode after)
        case Aeson.decodeStrict encoded of
          Just (Aeson.Object fields) -> List.sort (map Key.toText (KeyMap.keys fields)) @?= List.sort ["fingerprint", "gatewayPin", "connection", "policyRevision", "containment", "ledger"]
          other -> assertFailure (show other)
        key <- ByteString.readFile (root </> "key")
        forM_ ["BEGIN PRIVATE KEY", Base64.encode key, key] \secret -> assertBool "the key appears in status" (not (secret `ByteString.isInfixOf` encoded))
        let record = root </> "commands" </> Text.unpack (machineCommandIdText running.commandId) </> "admitted.json"
        ByteString.writeFile record "not json"
        readDaemonStatus root >>= \case
          Left (StatusLedger (LedgerCorrupt named)) -> named @?= record
          other -> assertFailure ("expected a corrupt ledger, got " <> show other),
      ledgerCase "an admitted command without a receipt is in progress after a kill" \_ root admit -> do
        (envelope, admitted) <- admit
        withLedger root \ledger -> expectRight (recordAdmitted ledger admitted)
        state <- reopened root
        map (.commandId) state.inProgress @?= [envelope.commandId]
        length state.unacknowledged @?= 0,
      ledgerCase "a receipt is unacknowledged until its ack, which removes the command" \_ root admit -> do
        (envelope, admitted) <- admit
        withLedger root \ledger -> do
          expectRight (recordAdmitted ledger admitted)
          expectRight (recordReceipt ledger (receiptFor envelope CleanedUp))
        state <- reopened root
        map (.commandId) state.unacknowledged @?= [envelope.commandId]
        length state.inProgress @?= 0
        withLedger root \ledger -> do
          expectRight (recordAck ledger envelope.commandId)
          expectRight (recordAck ledger envelope.commandId)
        after <- reopened root
        length after.unacknowledged @?= 0
        gone <- not <$> doesDirectoryExist (root </> "commands" </> Text.unpack (machineCommandIdText envelope.commandId))
        assertBool "the acknowledged command directory is removed" gone,
      ledgerCase "a Provisioned receipt records the workspace's commit" \fixture root admit -> do
        (envelope, admitted) <- admit
        bundle <- either (assertFailure . show) pure (mkInstructionBundle 65536 (repositoryId fixtureRepository) fixture.commitC [])
        withLedger root \ledger -> do
          expectRight (recordAdmitted ledger admitted)
          expectRight (recordReceipt ledger (receiptFor envelope (Provisioned fixture.commitC bundle)))
        state <- reopened root
        Map.lookup envelope.binding.workspace state.provisioned @?= Just fixture.commitC,
      ledgerCase "a fence keeps its maximum and the command that applied it" \fixture root _ -> do
        command <- newMachineCommandId
        withLedger root \ledger -> do
          expectRight (applyFence ledger (Just command) FenceEnvelope {workspace = fixture.first, fencedBelow = revisionAt 5, transfer = fixture.transferT})
          expectRight (applyFence ledger Nothing FenceEnvelope {workspace = fixture.first, fencedBelow = revisionAt 4, transfer = fixture.transferOther})
          fenceOutcomeCommand ledger fixture.first >>= (@?= Just command)
        state <- reopened root
        appliedFence fixture.first state.fences @?= Just AppliedFence {fencedBelow = revisionAt 5, transfer = fixture.transferT}
        withLedger root \ledger -> fenceOutcomeCommand ledger fixture.first >>= (@?= Just command),
      ledgerCase "a truncated receipt is corrupt" \_ root admit -> do
        (envelope, admitted) <- admit
        withLedger root \ledger -> do
          expectRight (recordAdmitted ledger admitted)
          expectRight (recordReceipt ledger (receiptFor envelope CleanedUp))
        let path = root </> "commands" </> Text.unpack (machineCommandIdText envelope.commandId) </> "receipt.json"
        bytes <- ByteString.readFile path
        ByteString.writeFile path (ByteString.take (ByteString.length bytes `div` 2) bytes)
        recoverLedger root >>= expectCorrupt path,
      ledgerCase "a record beyond the bound is refused at write and corrupt on recovery" \_ root admit -> do
        (envelope, admitted) <- admit
        let listed = FilesListed [workspaceCoordinate (Text.pack ("src/file-" <> show n <> ".hs")) | n <- [1 .. 120000 :: Int]] OutputUntruncated
        withLedger root \ledger -> do
          expectRight (recordAdmitted ledger admitted)
          recordReceipt ledger (receiptFor envelope listed) >>= (@?= Left LedgerRecordTooLarge)
        let path = root </> "commands" </> Text.unpack (machineCommandIdText envelope.commandId) </> "receipt.json"
        ByteString.writeFile path (ByteString.replicate (2097152 + 1) 0x20)
        recoverLedger root >>= expectCorrupt path,
      ledgerCase "the command after the bound is LedgerFull" \_ root admit -> do
        withLedger root \ledger -> do
          admitted <- replicateM maxCommands (snd <$> admit)
          forM_ admitted (expectRight . recordAdmitted ledger)
          (_, extra) <- admit
          recordAdmitted ledger extra >>= (@?= Left LedgerFull),
      ledgerCase "a second open of a held ledger is LedgerBusy" \_ root _ ->
        withLedger root \_ ->
          openLedger root >>= \case
            Left problem -> problem @?= LedgerBusy
            Right (other, _) -> closeLedger other >> assertFailure "a second ledger opened"
    ]

-- | A temporary state directory, and fresh admitted edits in the first
-- workspace under the full policy.
ledgerCase :: String -> (Fixture -> FilePath -> IO (CommandEnvelope, AdmittedCommand) -> Assertion) -> TestTree
ledgerCase name body = testCase name $ withPolicyFixture \policies -> do
  fixture <- newFixture
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let root = temporary </> ("machine-ledger-spec-" <> show unique)
  bracket (createDirectory root) (const (removePathForcibly root)) \_ -> do
    policy <- loadShape policies fullShape
    let admit = do
          commandId <- newMachineCommandId
          let scenario = baseScenario fixture fullShape (ReadFile (workspaceCoordinate "README.md") fixture.captured)
              CommandEnvelope {binding, operation, deadline, issuedAt} = envelopeOf fixture scenario
              envelope = CommandEnvelope {commandId, binding, operation, deadline, issuedAt}
              state = AdmissionState {machine = fixture.here, fences = emptyFences, inFlight = 0, provisioned = Map.fromList [(fixture.first, fixture.commitC)]}
          admitted <- either (assertFailure . ("admission refused: " <>) . show) pure (admitCommand policy state fixture.clock envelope)
          pure (envelope, admitted)
    body fixture root admit

withLedger :: FilePath -> (Ledger -> IO a) -> IO a
withLedger root use =
  openLedger root >>= \case
    Left problem -> assertFailure ("open failed: " <> show problem)
    Right (ledger, _) -> do
      result <- use ledger
      closeLedger ledger
      pure result

reopened :: FilePath -> IO LedgerState
reopened root =
  openLedger root >>= \case
    Left problem -> assertFailure ("reopen failed: " <> show problem)
    Right (ledger, state) -> closeLedger ledger >> pure state

receiptFor :: CommandEnvelope -> MachineOutcome -> ReceiptEnvelope
receiptFor envelope outcome = ReceiptEnvelope {commandId = envelope.commandId, binding = envelope.binding, outcome}

expectRight :: (Show e) => IO (Either e ()) -> Assertion
expectRight action = action >>= either (assertFailure . ("ledger error: " <>) . show) pure

expectCorrupt :: FilePath -> Either LedgerError a -> Assertion
expectCorrupt path = \case
  Left (LedgerCorrupt named) -> named @?= path
  Left other -> assertFailure ("expected LedgerCorrupt, got " <> show other)
  Right _ -> assertFailure "expected LedgerCorrupt, recovery succeeded"
