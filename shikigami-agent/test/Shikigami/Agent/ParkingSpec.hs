-- | A parked run that waits for its answer (plan 154, M3), under a fake clock.
module Shikigami.Agent.ParkingSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value (Null))
import Data.Aeson qualified as Aeson
import Data.Either (isLeft)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, addUTCTime)
import Shikigami.Agent.Approval.LocalInbox (PendingApproval (..), inspectPendingApproval)
import Shikigami.Agent.Command.Parking
import Shikigami.Agent.Scratch (withScratch)
import Shikigami.Trust.Tier (TrustTier (..))
import System.Directory (createDirectoryIfMissing)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "waiting for an approval"
    [ testCase "an answer found on the fourth drive ends three two-second pauses" do
        (outcome, pauses, drives) <- waiting (repeat (openUntil 3600)) [Right False, Right False, Right False, Right True]
        outcome @?= Progressed
        pauses @?= [2, 2, 2]
        drives @?= 4,
      testCase "an ask nobody answers expires, with ten-second pauses after the first minute" do
        (outcome, pauses, _) <- waiting (repeat (openUntil 125)) (repeat (Right False))
        outcome @?= AskExpired "review_a"
        -- The last pause is cut at the deadline.
        pauses @?= replicate 30 2 <> replicate 6 10 <> [5],
      testCase "an ask already past its deadline is not driven again" do
        (outcome, pauses, drives) <- waiting (repeat (openUntil 0)) (repeat (Right True))
        (outcome, pauses, drives) @?= (AskExpired "review_a", [], 0),
      testCase "a file another terminal just removed drives the run once more" do
        (answered, _, _) <- waiting (openUntil 3600 : repeat (Right Nothing)) [Right False, Right True]
        answered @?= Progressed
        (stuck, _, drives) <- waiting (openUntil 3600 : repeat (Right Nothing)) (repeat (Right False))
        drives @?= 2
        case stuck of
          WaitFailed problem -> assertBool (Text.unpack problem) ("none of its asks" `Text.isInfixOf` problem)
          other -> other @?= WaitFailed "",
      testCase "a failed lookup or a failed child stops the wait with its reason" do
        (lookup', _, drives) <- waiting [Left "cannot read the run's journal"] []
        (lookup', drives) @?= (WaitFailed "cannot read the run's journal", 0)
        (child, _, _) <- waiting (repeat (openUntil 3600)) [Left "the approval did not finish"]
        child @?= WaitFailed "the approval did not finish",
      testCase "the earliest deadline is the one waited on" do
        let ask review seconds = PendingApproval review "Go on?" 6 Null (at seconds) (at 0) "token"
        earliestOf [ask "review_b" 90, ask "review_a" 30, ask "review_c" 60] @?= Just ("review_a", at 30)
        earliestOf [] @?= Nothing,
      testCase "an answered ask is absent, and a broken inbox is an error" $ withScratch \directory -> do
        let inbox = directory </> "approvals"
        missing <- inspectPendingApproval inbox "review_a"
        assertBool "a missing inbox is an error" (isLeft missing)
        createDirectoryIfMissing True inbox
        inspectPendingApproval inbox "review_a" >>= (@?= Right Nothing)
        let ask = PendingApproval "review_a" "Go on?" 6 Null (at 30) (at 0) "token"
        Aeson.encodeFile (inbox </> "review_a.json") ask
        inspectPendingApproval inbox "review_a" >>= (@?= Right (Just ask))
        writeFile (inbox </> "review_a.json") "{"
        broken <- inspectPendingApproval inbox "review_a"
        assertBool "a broken file is an error" (isLeft broken),
      testCase "--wait is refused where no local approval can be waited for" do
        parkProblem ExitWhenParked Contained True @?= Nothing
        parkProblem WaitWhenParked LocalOperator False @?= Nothing
        forM_ [(Contained, False), (MultiTenant, False), (LocalOperator, True)] \(tier, activity) ->
          assertBool (show (tier, activity)) (parkProblem WaitWhenParked tier activity /= Nothing)
        let run arguments = readProcessWithExitCode "shikigami" (["agent", "run", "--agent", "none", "--wait", "--set", "database.connection_string=postgresql://localhost:1/shikigami_unused"] <> arguments) ""
            refuses arguments expected = do
              (code, out, err) <- run arguments
              (code, out) @?= (ExitFailure 1, "")
              assertBool err (expected `isInfixOf` err)
        refuses ["--set", "trust.tier=contained"] "--wait requires --set trust.tier=local-operator"
        refuses ["--set", "trust.tier=local-operator", "--from-activity", "a.json"] "cannot be used with --from-activity"
        refuses ["--set", "trust.tier=local-operator", "--json"] "--json requires --no-confirm"
    ]

at :: Integer -> UTCTime
at seconds = addUTCTime (fromInteger seconds) (read "2026-12-22 08:00:00 UTC")

openUntil :: Integer -> Either Text (Maybe (Text, UTCTime))
openUntil seconds = Right (Just ("review_a", at seconds))

-- | Run the loop on scripted asks and drives; its outcome, its pauses and how
-- often it drove the children.
waiting :: [Either Text (Maybe (Text, UTCTime))] -> [Either Text Bool] -> IO (WaitOutcome, [Int], Int)
waiting asks drives = do
  clock <- newIORef (at 0)
  pauses <- newIORef []
  askScript <- newIORef asks
  driveScript <- newIORef drives
  driven <- newIORef 0
  outcome <-
    awaitAnswer
      Waiting
        { now = readIORef clock,
          pause = \seconds -> modifyIORef' clock (addUTCTime (fromIntegral seconds)) >> modifyIORef' pauses (seconds :),
          earliestAsk = next askScript,
          drive = modifyIORef' driven (+ 1) >> next driveScript
        }
  (outcome,,) <$> (reverse <$> readIORef pauses) <*> readIORef driven

next :: IORef [a] -> IO a
next script =
  readIORef script >>= \case
    [] -> fail "the script ran out"
    value : rest -> value <$ modifyIORef' script (const rest)
