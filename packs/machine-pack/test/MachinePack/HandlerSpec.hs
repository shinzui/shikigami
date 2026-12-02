-- | The daemon's command handler (plan 120, Milestone 4), driven through
-- the client's 'MachineSessionHandler' record with an in-memory receipt
-- sink, a temporary ledger and no socket.
module MachinePack.HandlerSpec (tests) where

import Control.Concurrent.MVar (newMVar)
import Control.Concurrent.STM (atomically, lengthTBQueue, newTBQueueIO)
import Control.Exception (bracket)
import Control.Monad (forM_)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as Char8
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Time (addUTCTime, getCurrentTime)
import Data.Unique (hashUnique, newUnique)
import MachinePack.Client (MachineSessionHandler (..))
import MachinePack.CommandFixture
import MachinePack.Handler
import MachinePack.Ledger
import MachinePack.PolicyFixture
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Log (Level (..), Logger (..))
import Shikigami.Repository (repositoryId)
import Shikigami.Workspace.Instructions (mkInstructionBundle)
import Shikigami.Workspace.Provider (Replacement (..))
import Shikigami.Workspace.Value (workspaceCoordinate)
import System.Directory (createDirectory, getTemporaryDirectory, removePathForcibly)
import System.FilePath ((</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine handler"
    [ handlerCase "a duplicate is admitted once and a recorded receipt is resent" \harness -> do
        envelope <- edit harness "a.txt"
        harness.handler.onCommand envelope
        harness.handler.onCommand envelope
        queued harness >>= (@?= 1)
        sent harness >>= (@?= [])
        let receipt = ReceiptEnvelope {commandId = envelope.commandId, binding = envelope.binding, outcome = CleanedUp}
        expectRight (recordReceipt harness.ledger receipt)
        harness.handler.onCommand envelope
        sent harness >>= (@?= [receipt])
        queued harness >>= (@?= 1),
      handlerCase "a refused command is answered the same way twice and recorded once" \harness -> do
        envelope <- rebindPrincipal harness =<< edit harness "a.txt"
        harness.handler.onCommand envelope
        harness.handler.onCommand envelope
        receipts <- sent harness
        map refusalOf receipts @?= replicate 2 (Just PrincipalNotApproved)
        length <$> unacknowledgedReceipts harness.ledger >>= (@?= 1)
        queued harness >>= (@?= 0),
      handlerCase "a fence delivered first makes a command at the old epoch stale" \harness -> do
        harness.handler.onFence FenceEnvelope {workspace = harness.fixture.first, fencedBelow = revisionAt 4, transfer = harness.fixture.transferT}
        envelope <- edit harness "a.txt"
        harness.handler.onCommand envelope
        refusals harness >>= (@?= [Just StaleEpoch]),
      handlerCase "the third edit with nothing consuming the queue exceeds the ceiling" \harness -> do
        forM_ ["a.txt", "b.txt", "c.txt"] \path -> edit harness path >>= harness.handler.onCommand
        queued harness >>= (@?= 2)
        refusals harness >>= (@?= [Just (CeilingExceeded ConcurrentCommands)]),
      handlerCase "a new session sends nothing" \harness -> do
        session <- newMachineSessionId
        harness.handler.onSessionOpened session
        sent harness >>= (@?= []),
      handlerCase "a reload applies to the next command and keeps earlier admissions" \harness -> do
        edit harness "a.txt" >>= harness.handler.onCommand
        narrowed <- loadShape harness.policies fullShape {entry = Just Entry {capabilities = Set.fromList ["workspace.read"], rules = Set.empty}}
        reloadPolicy harness.env narrowed
        edit harness "b.txt" >>= harness.handler.onCommand
        refusals harness >>= (@?= [Just (OutsidePolicy EditClass)])
        queued harness >>= (@?= 1),
      handlerCase "log lines carry only their allowed attributes and no paths or content" \harness -> do
        envelope <- edit harness "a.txt"
        harness.handler.onCommand envelope
        harness.handler.onCommand envelope
        edit harness "b.txt" >>= rebindPrincipal harness >>= harness.handler.onCommand
        harness.handler.onFence FenceEnvelope {workspace = harness.fixture.first, fencedBelow = revisionAt 4, transfer = harness.fixture.transferT}
        lines' <- reverse <$> readIORef harness.logs
        let events = [(event, KeyMap.keys object) | Just (Aeson.Object object) <- map Aeson.decodeStrict lines', Just (Aeson.String event) <- [KeyMap.lookup "event" object]]
            allowed =
              Map.fromList
                [ ("machine.command.admitted", ["operation.class"]),
                  ("machine.command.refused", ["refusal.kind", "operation.class"]),
                  ("machine.command.duplicate", ["operation.class"]),
                  ("machine.fence.applied", ["epoch"])
                ] ::
                Map Text [Text]
        map fst events @?= ["machine.command.admitted", "machine.command.duplicate", "machine.command.refused", "machine.fence.applied"]
        forM_ events \(event, keys) ->
          Set.fromList (map Key.toText keys) @?= Set.fromList (["ts", "level", "event"] <> Map.findWithDefault [] event allowed)
        forM_ lines' \line -> do
          let text = Char8.unpack line
          assertBool ("a log line names the fixture directory: " <> text) (not (fixtureRoot harness.policies `isInfixOf` text))
          assertBool ("a log line carries replacement content: " <> text) (not ("replacement-secret" `isInfixOf` text))
    ]

data Harness = Harness
  { policies :: !PolicyFixture,
    fixture :: !Fixture,
    ledger :: !Ledger,
    env :: !HandlerEnv,
    handler :: !MachineSessionHandler,
    receipts :: !(IORef [ReceiptEnvelope]),
    logs :: !(IORef [ByteString])
  }

handlerCase :: String -> (Harness -> Assertion) -> TestTree
handlerCase name body = testCase name $ withPolicyFixture \policies -> do
  fixture <- newFixture
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let root = temporary </> ("machine-handler-spec-" <> show unique)
  bracket (createDirectory root) (const (removePathForcibly root)) \_ -> do
    (ledger, _) <- either (assertFailure . show) pure =<< openLedger root
    -- The first workspace is provisioned at C, as admission expects; the
    -- receipt is acknowledged, so only the provisioned commit remains.
    provisioned <- provisioning fixture
    expectRight (recordReceipt ledger provisioned)
    expectRight (recordAck ledger provisioned.commandId)
    policy <- newIORef =<< loadShape policies fullShape
    lock <- newMVar ()
    queue <- newTBQueueIO (fromIntegral admittedQueueCapacity)
    receipts <- newIORef []
    logs <- newIORef []
    let env =
          HandlerEnv
            { policy,
              self = fixture.here,
              ledger,
              lock,
              admitted = queue,
              sendReceipt = \receipt -> atomicModifyIORef' receipts \sent' -> (sent' <> [receipt], ()),
              fatal = \problem -> assertFailure ("ledger error: " <> show problem),
              logger = Logger {minLevel = Debug, sink = \line -> atomicModifyIORef' logs \held -> (line : held, ())}
            }
    body Harness {policies, fixture, ledger, env, handler = machineHandler env, receipts, logs}
    closeLedger ledger
  where
    provisioning fixture = do
      commandId <- newMachineCommandId
      let CommandEnvelope {binding} = envelopeOf fixture (baseScenario fixture fullShape (Provision (selector "HEAD")))
          provisioned = CommandBinding {machine = binding.machine, workspace = fixture.first, bindingDigest = binding.bindingDigest, repository = binding.repository, base = Nothing, assignment = binding.assignment, principal = binding.principal, owner = binding.owner, epoch = binding.epoch, origin = binding.origin}
      bundle <- either (assertFailure . show) pure (mkInstructionBundle 65536 (repositoryId fixtureRepository) fixture.commitC [])
      pure ReceiptEnvelope {commandId, binding = provisioned, outcome = Provisioned fixture.commitC bundle}

-- | A fresh edit in the first workspace whose content must never be logged.
edit :: Harness -> Text -> IO CommandEnvelope
edit harness path = do
  commandId <- newMachineCommandId
  let operation = ReplaceFile Replacement {path = workspaceCoordinate path, expected = Nothing, content = "replacement-secret"}
      CommandEnvelope {binding} = envelopeOf harness.fixture (baseScenario harness.fixture fullShape operation)
  -- The handler reads the real clock.
  now <- getCurrentTime
  pure CommandEnvelope {commandId, binding, operation, deadline = addUTCTime 3600 now, issuedAt = now}

-- | The same command bound to an unapproved principal.
rebindPrincipal :: Harness -> CommandEnvelope -> IO CommandEnvelope
rebindPrincipal harness CommandEnvelope {commandId, binding, operation, deadline, issuedAt} =
  pure
    CommandEnvelope
      { commandId,
        binding = CommandBinding {machine = binding.machine, workspace = binding.workspace, bindingDigest = binding.bindingDigest, repository = binding.repository, base = binding.base, assignment = binding.assignment, principal = harness.fixture.stranger, owner = binding.owner, epoch = binding.epoch, origin = binding.origin},
        operation,
        deadline,
        issuedAt
      }

-- | The refusal each sent receipt carries; 'Nothing' for another outcome.
refusals :: Harness -> IO [Maybe MachineRefusal]
refusals harness = map refusalOf <$> sent harness

refusalOf :: ReceiptEnvelope -> Maybe MachineRefusal
refusalOf receipt = case receipt.outcome of
  RefusedByMachine refusal -> Just refusal
  _ -> Nothing

sent :: Harness -> IO [ReceiptEnvelope]
sent harness = readIORef harness.receipts

queued :: Harness -> IO Int
queued harness = fromIntegral <$> atomically (lengthTBQueue harness.env.admitted)

expectRight :: (Show e) => IO (Either e ()) -> Assertion
expectRight action = action >>= either (assertFailure . ("ledger error: " <>) . show) pure
