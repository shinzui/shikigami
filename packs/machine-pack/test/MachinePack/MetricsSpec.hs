-- | The pack's counters (plan 123, Milestone 2): every attribute key is one
-- of five, and every value is a short label from a closed set, whatever
-- the refusal, outcome or close reason carried.
module MachinePack.MetricsSpec (tests) where

import Control.Monad (forM_)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Text qualified as Text
import MachinePack.Metrics
import MachinePack.Protocol (MachineOutcome (..))
import MachinePack.Store (SessionCloseReason)
import MachinePack.Types (CeilingKind, MachineRefusal (..), OperationClass, operationClassText)
import Shikigami.Flow.Pack (PackMetrics (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine metrics"
    [ testCase "session and receipt counters carry only bounded labels from closed sets" do
        recorded <- newIORef []
        let metrics = PackMetrics \event attributes -> modifyIORef' recorded ((event, attributes) :)
        forM_ ([OpenedSession, RefusedSession] <> [ClosedSession reason | reason <- [minBound .. maxBound :: SessionCloseReason]]) (countSession metrics)
        forM_ [minBound .. maxBound :: OperationClass] \class' ->
          forM_ (outcomes <> map RefusedByMachine refusals) (countReceipt metrics class')
        events <- readIORef recorded
        forM_ events \(event, attributes) -> do
          assertBool (Text.unpack event) (event `elem` ["session", "receipt", "refusal"])
          forM_ attributes \(key, value) -> do
            assertBool (Text.unpack key) (key `elem` ["transition", "reason", "operation.class", "outcome", "refusal.kind"])
            assertBool (Text.unpack value) (Text.length value < 32 && value `elem` labels)
        -- Each refusal counts a receipt and a refusal; nothing else counts one.
        length [() | ("refusal", _) <- events] @?= length refusals * length [minBound .. maxBound :: OperationClass],
      testCase "a ceiling refusal renders only its kind" do
        forM_ [minBound .. maxBound :: CeilingKind] \kind -> refusalKindLabel (CeilingExceeded kind) @?= "ceiling-exceeded"
        forM_ [minBound .. maxBound :: OperationClass] \class' -> refusalKindLabel (OutsidePolicy class') @?= "outside-policy"
    ]
  where
    refusals =
      [OutsidePolicy class' | class' <- [minBound .. maxBound]]
        <> [CeilingExceeded kind | kind <- [minBound .. maxBound]]
        <> [WrongMachine, StaleEpoch, UnknownRepository, PrincipalNotApproved, UnqualifiedContainment, DeadlinePassed, MalformedCommand, MachineRevoked, PathUnavailable]
    -- The outcomes built without fixtures; 'outcomeKindLabel' is total over
    -- the rest by construction.
    outcomes = [CleanedUp, Unresolved, WriteAdmitted True, WriteAdmitted False]
    labels =
      ["opened", "closed", "refused", "superseded", "revoked", "heartbeat-missed", "daemon-closed", "gateway-stopping"]
        <> map operationClassText [minBound .. maxBound]
        <> ["provisioned", "file-read", "files-listed", "file-replaced", "process-observed", "git-observed", "git-committed", "integrated", "fenced", "write-admitted", "cleaned-up", "unresolved"]
        <> ["outside-policy", "wrong-machine", "stale-epoch", "unknown-repository", "principal-not-approved", "unqualified-containment", "ceiling-exceeded", "deadline-passed", "malformed-command", "machine-revoked", "path-unavailable"]
