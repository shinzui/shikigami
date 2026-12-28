{-# LANGUAGE DataKinds #-}

-- | The relayed command store on PostgreSQL (plan 122, Milestone 2):
-- convergence on the origin, delivery per session, settlement of receipts,
-- supersession, publication bookkeeping, revocation and fences.
module MachinePack.CommandStoreSpec (tests) where

import Control.Monad (forM)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Data.Time (UTCTime, addUTCTime, diffUTCTime, getCurrentTime)
import MachinePack.CommandFixture (Fixture (..), newFixture, revisionAt)
import MachinePack.Metrics (machineGauges)
import MachinePack.Protocol
import MachinePack.Registry
import MachinePack.Store
import MachinePack.Types
import Shikigami.App (AppEnv, runAppIO)
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Identity (AttemptId, newAttemptId)
import Shikigami.Flow.Pack (PackGauge (..))
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (StateRevision)
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Value (workspaceCoordinate)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "machine commands"
    [ testCase "an enqueue converges on its origin, and another request under it conflicts" $ withMachine fixture \env machine _ -> do
        f <- newFixture
        first' <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        expectStored env (enqueueCommandTx first' Nothing) >>= (@?= Enqueued first')
        ToolDispatch op attempt _ _ <- pure first'.binding.origin
        let sites aid pairs = transact env (observeDispatchSites aid f.identity pairs)
        sites first'.binding.assignment [(op, attempt)] >>= (@?= Just [op])
        different <- newAttemptId
        sites first'.binding.assignment [(op, different)] >>= (@?= Just [])
        Right otherAssignment <- pure (parseAssignmentKey "foreign")
        sites otherAssignment [(op, attempt)] >>= (@?= Nothing)
        sites first'.binding.assignment (replicate 33 (op, attempt)) >>= (@?= Nothing)
        -- A redelivered dispatch builds a fresh envelope: new ID, later issue.
        fresh <- newMachineCommandId
        let again = first' {commandId = fresh, issuedAt = at 5, deadline = at 905} :: CommandEnvelope
        expectStored env (enqueueCommandTx again Nothing) >>= (@?= AlreadyEnqueued first')
        let other = again {operation = GitDiff f.captured} :: CommandEnvelope
        transact env (enqueueCommandTx other Nothing) >>= (@?= Left (CommandRequestConflict first'.commandId)),
      testCase "a command is delivered once per session, redelivered on a new one, and never on a closed one" $ withMachine fixture \env machine secret -> do
        f <- newFixture
        command <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        _ <- expectStored env (enqueueCommandTx command Nothing)
        one <- openSession env machine secret 10
        expectStored env (deliverableCommandsTx machine one defaultCommandPage) >>= (@?= [command])
        expectStored env (markDeliveredTx one command.commandId (at 11))
        expectStored env (deliverableCommandsTx machine one defaultCommandPage) >>= (@?= [])
        two <- openSession env machine secret 20
        expectStored env (deliverableCommandsTx machine two defaultCommandPage) >>= (@?= [command])
        transact env (markDeliveredTx one command.commandId (at 21)) >>= (@?= Left CommandNotDeliverable)
        expectStored env (markDeliveredTx two command.commandId (at 22))
        Just view <- expectStored env (inspectCommandTx command.commandId)
        (view.state, view.session, view.deliveredAt) @?= (CommandDelivered, Just two, Just (at 22)),
      testCase "a receipt settles once, the same one is acknowledged again, and a different or foreign one is refused" $ withMachine fixture \env machine _ -> do
        f <- newFixture
        command <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        _ <- expectStored env (enqueueCommandTx command Nothing)
        let observed = GitObserved f.commitC [] Nothing
            receipt = ReceiptEnvelope {commandId = command.commandId, binding = command.binding, outcome = observed}
        transact env (settleCommandTx machine ReceiptEnvelope {commandId = command.commandId, binding = withEpoch (revisionAt 4) command.binding, outcome = observed} (at 30)) >>= (@?= Left CommandReceiptMismatch)
        transact env (settleCommandTx f.elsewhere receipt (at 30)) >>= (@?= Left CommandReceiptMismatch)
        expectStored env (settleCommandTx machine receipt (at 30)) >>= (@?= NewlySettled CommandSettled)
        expectStored env (settleCommandTx machine receipt (at 31)) >>= (@?= AlreadySettled)
        transact env (settleCommandTx machine ReceiptEnvelope {commandId = command.commandId, binding = command.binding, outcome = GitObserved f.commitD [] Nothing} (at 32)) >>= (@?= Left CommandReceiptConflict)
        Just view <- expectStored env (inspectCommandTx command.commandId)
        (view.state, view.outcome, view.settledAt) @?= (CommandSettled, Just observed, Just (at 30)),
      testCase "an unresolved receipt settles later, a refusal is terminal, and both are published once" $ withMachine fixture \env machine _ -> do
        f <- newFixture
        uncertain <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        refused <- envelopeFor f machine f.second (revisionAt 3) GitStatus 0
        _ <- expectStored env (enqueueCommandTx uncertain Nothing)
        _ <- expectStored env (enqueueCommandTx refused Nothing)
        let receiptOf command outcome = ReceiptEnvelope {commandId = command.commandId, binding = command.binding, outcome}
        expectStored env (settleCommandTx machine (receiptOf uncertain Unresolved) (at 30)) >>= (@?= NewlySettled CommandUnresolved)
        expectStored env (unpublishedSettlementsTx defaultCommandPage) >>= (@?= [])
        expectStored env (settleCommandTx machine (receiptOf uncertain (GitObserved f.commitC [] Nothing)) (at 40)) >>= (@?= NewlySettled CommandSettled)
        expectStored env (settleCommandTx machine (receiptOf refused (RefusedByMachine StaleEpoch)) (at 41)) >>= (@?= NewlySettled CommandRefused)
        expectStored env (unpublishedSettlementsTx defaultCommandPage) >>= (@?= [uncertain.commandId, refused.commandId])
        expectStored env (markPublishedTx uncertain.commandId (at 50))
        expectStored env (markPublishedTx uncertain.commandId (at 51))
        expectStored env (unpublishedSettlementsTx defaultCommandPage) >>= (@?= [refused.commandId])
        Just view <- expectStored env (inspectCommandTx uncertain.commandId)
        view.publishedAt @?= Just (at 50),
      testCase "supersession leaves later epochs, and a late receipt is kept for accounting" $ withMachine fixture \env machine secret -> do
        f <- newFixture
        old <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        current <- envelopeFor f machine f.first (revisionAt 4) (GitDiff f.captured) 1
        elsewhere <- envelopeFor f machine f.second (revisionAt 3) GitStatus 2
        mapM_ (\command -> expectStored env (enqueueCommandTx command Nothing)) [old, current, elsewhere]
        expectStored env (supersedeCommandsTx f.first (revisionAt 4)) >>= (@?= 1)
        session <- openSession env machine secret 10
        expectStored env (deliverableCommandsTx machine session defaultCommandPage) >>= (@?= [current, elsewhere])
        let late = ReceiptEnvelope {commandId = old.commandId, binding = old.binding, outcome = GitObserved f.commitC [] Nothing}
        expectStored env (settleCommandTx machine late (at 30)) >>= (@?= NewlySettled CommandSuperseded)
        expectStored env (settleCommandTx machine late (at 31)) >>= (@?= AlreadySettled)
        Just view <- expectStored env (inspectCommandTx old.commandId)
        view.state @?= CommandSuperseded
        expectStored env (unpublishedSettlementsTx defaultCommandPage) >>= (@?= [old.commandId]),
      testCase "a revoked machine refuses new commands and retries, and its rows stay readable" $ withMachine fixture \env machine _ -> do
        f <- newFixture
        command <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        _ <- expectStored env (enqueueCommandTx command Nothing)
        let receipt = ReceiptEnvelope {commandId = command.commandId, binding = command.binding, outcome = Unresolved}
        _ <- expectStored env (settleCommandTx machine receipt (at 30))
        Just (record, _) <- inspectByMachine env machine
        _ <- expectStored env (revokeMachineTx record.name (at 40))
        transact env (enqueueCommandTx command Nothing) >>= (@?= Left (CommandRefusedFor MachineRevoked))
        fresh <- envelopeFor f machine f.second (revisionAt 3) GitStatus 1
        transact env (enqueueCommandTx fresh Nothing) >>= (@?= Left (CommandRefusedFor MachineRevoked))
        Just view <- expectStored env (inspectCommandTx command.commandId)
        view.state @?= CommandUnresolved
        unknown <- newMachineId
        transact env (enqueueCommandTx CommandEnvelope {commandId = fresh.commandId, binding = onMachine unknown fresh.binding, operation = fresh.operation, deadline = fresh.deadline, issuedAt = fresh.issuedAt} Nothing) >>= (@?= Left CommandMachineUnknown),
      testCase "a pending fence is listed until it is applied, and recording it again converges" $ withMachine fixture \env machine _ -> do
        f <- newFixture
        let fence = FenceEnvelope {workspace = f.first, fencedBelow = revisionAt 4, transfer = f.transferT}
        expectStored env (recordPendingFenceTx machine fence (at 10))
        expectStored env (recordPendingFenceTx machine fence (at 11))
        expectStored env (pendingFencesTx machine) >>= (@?= [fence])
        expectStored env (markFenceAppliedTx machine fence (at 20))
        expectStored env (pendingFencesTx machine) >>= (@?= []),
      testCase "inspection counts commands by state, pages the unresolved ones, and lists pending fences and active workspaces" $ withMachine fixture \env machine secret -> do
        f <- newFixture
        delivered <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        uncertain <- envelopeFor f machine f.first (revisionAt 3) (GitDiff f.captured) 1
        settled <- envelopeFor f machine f.second (revisionAt 3) GitStatus 2
        refused <- envelopeFor f machine f.second (revisionAt 3) (GitDiff f.captured) 3
        queued <- envelopeFor f machine f.first (revisionAt 4) GitStatus 4
        superseded <- envelopeFor f machine f.second (revisionAt 3) GitStatus 5
        mapM_ (\command -> expectStored env (enqueueCommandTx command Nothing)) [delivered, uncertain, settled, refused, queued, superseded]
        session <- openSession env machine secret 10
        expectStored env (markDeliveredTx session delivered.commandId (at 11))
        let receiptOf command outcome = ReceiptEnvelope {commandId = command.commandId, binding = command.binding, outcome}
        _ <- expectStored env (settleCommandTx machine (receiptOf uncertain Unresolved) (at 12))
        _ <- expectStored env (settleCommandTx machine (receiptOf settled (GitObserved f.commitC [] Nothing)) (at 13))
        _ <- expectStored env (settleCommandTx machine (receiptOf refused (RefusedByMachine StaleEpoch)) (at 14))
        expectStored env (supersedeCommandsTx f.second (revisionAt 4)) >>= (@?= 1)
        expectStored env (recordPendingFenceTx machine FenceEnvelope {workspace = f.first, fencedBelow = revisionAt 5, transfer = f.transferT} (at 15))
        one <- either (assertFailure . show) pure (parseInspectionLimit 1)
        firstPage <- expectStored env (inspectMachineWorkTx machine Nothing one)
        firstPage.commands @?= CommandCounts {queued = 1, delivered = 1, settled = 1, refused = 1, unresolved = 1, superseded = 1}
        map (\c -> (c.commandId, c.state, c.operationClass)) firstPage.unresolved @?= [(delivered.commandId, CommandDelivered, GitClass)]
        firstPage.unresolvedNext @?= Just delivered.commandId
        map (\fence -> (fence.workspace, fence.fencedBelow)) firstPage.pendingFences @?= [(f.first, revisionAt 5)]
        -- The superseded workspace has nothing unsettled; the other is at its newest epoch.
        map (\w -> (w.workspace, w.epoch)) firstPage.workspaces @?= [(f.first, revisionAt 4)]
        secondPage <- expectStored env (inspectMachineWorkTx machine firstPage.unresolvedNext one)
        map (.commandId) secondPage.unresolved @?= [uncertain.commandId]
        secondPage.unresolvedNext @?= Nothing
        -- A corrupt envelope among the unsettled commands refuses the whole read.
        _ <- sql env "UPDATE shikigami.machine_commands SET envelope = '{}'::jsonb WHERE state = 'queued'"
        corrupt <- transact env (inspectMachineWorkTx machine Nothing defaultInspectionLimit)
        assertBool (show corrupt) (case corrupt of Left (CorruptCommandRow _) -> True; _ -> False),
      testCase "the machine list pages by name with a cursor, and the limit is bounded" $ withRegistry fixture \env -> do
        mapM_ (\name -> approveFixture env name) ["list-a", "list-b", "list-c"]
        two <- either (assertFailure . show) pure (parseInspectionLimit 2)
        (page, next) <- expectStored env (inspectMachineListTx Nothing two)
        map (machineNameText . (.name) . fst) page @?= ["list-a", "list-b"]
        machineNameText <$> next @?= Just "list-b"
        (rest, after) <- expectStored env (inspectMachineListTx next two)
        map (machineNameText . (.name) . fst) rest @?= ["list-c"]
        after @?= Nothing
        map (fmap inspectionLimitRows) [parseInspectionLimit 0, parseInspectionLimit 100, parseInspectionLimit 101] @?= [Left "the limit must be 1 to 100", Right 100, Left "the limit must be 1 to 100"],
      testCase "each gauge reads its level, and the oldest disconnection is zero once every machine is connected" $ withRegistry fixture \env -> do
        let levels = fmap Map.fromList $ forM machineGauges \gauge ->
              runAppIO env (gauge.sample noPackSettings) >>= \case
                Right (Right (Just value)) -> pure (gauge.name, value)
                other -> assertFailure (Text.unpack gauge.name <> ": " <> either show show other)
            near expected actual = assertBool (show (expected, actual)) (abs (actual - expected) <= 60)
            ageOf time = do
              now <- getCurrentTime
              pure (floor (diffUTCTime now time) :: Int64)
        empty <- levels
        empty @?= Map.fromList [(name', 0) | name' <- ["sessions.open", "machines.enrolled", "machines.disconnected", "machines.disconnected.oldest_seconds", "commands.queued", "commands.delivered", "commands.unresolved", "fences.pending"]]
        (a, secretA) <- approveFixture env "gauge-a"
        (b, secretB) <- approveFixture env "gauge-b"
        -- Two enrolled machines never connected: their age is since enrollment.
        neverConnected <- levels
        (neverConnected Map.! "machines.enrolled", neverConnected Map.! "machines.disconnected") @?= (2, 2)
        near <$> ageOf (at 20) <*> pure (neverConnected Map.! "machines.disconnected.oldest_seconds") >>= id
        sessionA <- openSession env a.machine secretA 30
        sessionB <- openSession env b.machine secretB 40
        _ <- expectStored env (recordSessionClosedTx sessionB ClosedByDaemon (at 50))
        oneGone <- levels
        (oneGone Map.! "sessions.open", oneGone Map.! "machines.disconnected") @?= (1, 1)
        near <$> ageOf (at 50) <*> pure (oneGone Map.! "machines.disconnected.oldest_seconds") >>= id
        _ <- openSession env b.machine secretB 60
        f <- newFixture
        queued <- envelopeFor f a.machine f.first (revisionAt 3) GitStatus 0
        delivered <- envelopeFor f a.machine f.first (revisionAt 3) (GitDiff f.captured) 1
        uncertain <- envelopeFor f a.machine f.second (revisionAt 3) GitStatus 2
        mapM_ (\command -> expectStored env (enqueueCommandTx command Nothing)) [queued, delivered, uncertain]
        expectStored env (markDeliveredTx sessionA delivered.commandId (at 70))
        _ <- expectStored env (settleCommandTx a.machine ReceiptEnvelope {commandId = uncertain.commandId, binding = uncertain.binding, outcome = Unresolved} (at 71))
        expectStored env (recordPendingFenceTx a.machine FenceEnvelope {workspace = f.first, fencedBelow = revisionAt 4, transfer = f.transferT} (at 72))
        connected <- levels
        connected
          @?= Map.fromList
            [ ("sessions.open", 2),
              ("machines.enrolled", 2),
              ("machines.disconnected", 0),
              ("machines.disconnected.oldest_seconds", 0),
              ("commands.queued", 1),
              ("commands.delivered", 1),
              ("commands.unresolved", 1),
              ("fences.pending", 1)
            ],
      testCase "the origin key and request digest ignore the envelope's ID and times" do
        f <- newFixture
        machine <- newMachineId
        command <- envelopeFor f machine f.first (revisionAt 3) GitStatus 0
        attempt <- newAttemptId
        let retried = (command.binding {origin = withAttempt attempt command.binding.origin} :: CommandBinding)
        assertBool "a new attempt is a new origin" (originKey retried.origin /= originKey command.binding.origin)
        requestDigest command.binding command.operation @?= requestDigest command.binding command.operation
        assertBool "the operation is digested" (requestDigest command.binding GitStatus /= requestDigest command.binding (GitDiff f.captured))
        mkCommandPage 0 @?= Left "a command page holds 1 to 64 rows"
        commandPageRows <$> mkCommandPage 64 @?= Right 64
        mkCommandPage 65 @?= Left "a command page holds 1 to 64 rows"
    ]

withEpoch :: StateRevision "worker-owner" -> CommandBinding -> CommandBinding
withEpoch epoch b = CommandBinding {machine = b.machine, workspace = b.workspace, bindingDigest = b.bindingDigest, repository = b.repository, base = b.base, assignment = b.assignment, principal = b.principal, owner = b.owner, epoch, origin = b.origin}

onMachine :: MachineId -> CommandBinding -> CommandBinding
onMachine machine b = CommandBinding {machine, workspace = b.workspace, bindingDigest = b.bindingDigest, repository = b.repository, base = b.base, assignment = b.assignment, principal = b.principal, owner = b.owner, epoch = b.epoch, origin = b.origin}

-- | The same dispatch by another attempt.
withAttempt :: AttemptId -> CommandOrigin -> CommandOrigin
withAttempt attempt = \case
  ToolDispatch operation _ owner generation -> ToolDispatch operation attempt owner generation
  SiteControl operation -> SiteControl operation

-- | An enrolled machine with its key.
withMachine :: DatabaseFixture -> (AppEnv -> MachineId -> Ed25519.SecretKey -> IO a) -> IO a
withMachine fixture use = withRegistry fixture \env -> do
  (record, secret) <- approveFixture env "relay-a"
  use env record.machine secret

openSession :: AppEnv -> MachineId -> Ed25519.SecretKey -> Int -> IO MachineSessionId
openSession env machine secret seconds = do
  session <- newMachineSessionId
  instance' <- gatewayInstance "central" <$> newMachineSessionId
  expectStored env (recordSessionOpenedTx session machine (machinePublicKeyFrom secret) facts instance' (at seconds)) >>= \case
    SessionOpened _ _ -> pure session
    other -> assertFailure ("session refused: " <> show other)

inspectByMachine :: AppEnv -> MachineId -> IO (Maybe (MachineRecord, ConnectionState))
inspectByMachine env machine = do
  page <- expectStored env (inspectMachinePageTx Nothing)
  pure case filter (\(record, _) -> record.machine == machine) page of
    [found] -> Just found
    _ -> Nothing

-- | A Git status dispatched by a fresh attempt; @offset@ orders the
-- enqueue times.
envelopeFor :: Fixture -> MachineId -> WorkspaceRef -> StateRevision "worker-owner" -> MachineOperation -> Int -> IO CommandEnvelope
envelopeFor f machine workspace epoch operation offset = do
  commandId <- newMachineCommandId
  attempt <- newAttemptId
  pure
    CommandEnvelope
      { commandId,
        binding =
          CommandBinding
            { machine,
              workspace,
              bindingDigest = workspaceCoordinate "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              repository = repositoryId "mori://fixture/repo",
              base = Just f.commitC,
              assignment = either (error . show) id (parseAssignmentKey "assignment-1"),
              principal = f.agent,
              owner = f.identity,
              epoch,
              origin = withAttempt attempt (f.dispatch (revisionAt 1))
            },
        operation,
        deadline = addUTCTime 900 (issued offset),
        issuedAt = issued offset
      }
  where
    issued :: Int -> UTCTime
    issued = at
