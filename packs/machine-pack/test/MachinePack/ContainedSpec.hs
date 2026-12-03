{-# LANGUAGE DataKinds #-}

-- | The contained backend's translation of an approved rule into the
-- command a contained process runs (plan 121, Milestone 3). Containment
-- itself needs a Linux guest and is qualified by @run-apple.sh --machine@.
module MachinePack.ContainedSpec (tests) where

import Control.Exception (bracket, try)
import Data.Either (isLeft)
import Data.Map.Strict qualified as Map
import Data.Maybe (isNothing)
import Data.Text qualified as Text
import Data.Time (addUTCTime)
import Data.Unique (hashUnique, newUnique)
import MachinePack.Admission (Launch (..))
import MachinePack.Host (RecordCorrupt (..))
import MachinePack.Host.Contained (abandonedLaunch, loadRecord, markCancelled, processDirectory, ruleCommand)
import MachinePack.Types (CeilingKind (..), MachineRefusal (..), OperationClass (..))
import Shikigami.Execution.Identity (parseOperationId)
import Shikigami.Trust.LocalOperator.Approvals (ApprovedRule (..), mkLaunchDeadline, mkOutputLimit, mkRuleName, resolveProgram)
import Shikigami.Workspace.Process (ProcessCommand (..))
import Shikigami.Workspace.ProcessPolicy (ProcessImage, ProcessImageInput (..), mkProcessImage)
import Shikigami.Workspace.Value
import System.Directory (canonicalizePath, createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import System.FilePath (takeDirectory, (</>))
import System.Posix.Files (setFileMode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "contained backend"
    [ testCase "a rule's program under the image runs at its path inside the image, with the image's environment" $ withImage \image root -> do
        rule <- approved (root </> "bin" </> "probe") ["validate"] ["PATH", "HOME"]
        let input = Launch {seconds = 30, outputBytes = 2048}
        case ruleCommand image profile rule input of
          Left refusal -> assertFailure (show refusal)
          Right command -> do
            workspaceCoordinateText command.executable @?= "/bin/probe"
            map workspaceCoordinateText command.arguments @?= ["validate"]
            workspaceCoordinateText command.directory @?= ""
            Map.toList (Map.mapKeys workspaceCoordinateText (Map.map workspaceCoordinateText command.environment)) @?= [("HOME", "/scratch"), ("PATH", "/bin")]
            processSecondsNumber command.timeoutSeconds @?= 30
            processOutputBytesNumber command.outputBytes @?= 2048
            command.profile @?= profile,
      testCase "a program outside the image, or an environment a contained process may not have, is refused" $ withImage \image root -> do
        let input = Launch {seconds = 30, outputBytes = 2048}
        outside <- approved (takeDirectory root </> "elsewhere") [] []
        fmap (const ()) (ruleCommand image profile outside input) @?= Left (OutsidePolicy ProcessClass)
        secret <- approved (root </> "bin" </> "probe") [] ["SECRET"]
        fmap (const ()) (ruleCommand image profile secret input) @?= Left (OutsidePolicy ProcessClass),
      testCase "a launch without a directory has no record, and an unreadable record is corrupt" $ withImage \_ root -> do
        operation <- either (assertFailure . Text.unpack) pure (parseOperationId "op-record")
        let metadata = takeDirectory root </> "metadata"
        createDirectoryIfMissing True metadata
        loadRecord metadata operation >>= assertBool "no record" . isNothing
        let directory = processDirectory metadata operation
        createDirectoryIfMissing True directory
        setFileMode directory 0o700
        writeFile (directory </> "record.json") "{\"not\": \"a record\"}"
        corrupt <- try (loadRecord metadata operation)
        case corrupt of
          Left (RecordCorrupt path) -> path @?= directory </> "record.json"
          Right _ -> assertFailure "an unreadable record was read",
      testCase "cancellation leaves the marker the collector settles a cancelled launch by, once" $ withImage \_ root -> do
        operation <- either (assertFailure . Text.unpack) pure (parseOperationId "op-cancel")
        let directory = processDirectory (takeDirectory root </> "metadata") operation
        createDirectoryIfMissing True directory
        setFileMode directory 0o700
        markCancelled directory >>= (@?= Right ())
        readFile (directory </> "cancel") >>= (@?= "1\n")
        markCancelled directory >>= (@?= Right ())
        writeFile (directory </> "cancel") "other\n"
        markCancelled directory >>= assertBool "other content is refused" . isLeft,
      testCase "a launch without collector evidence is abandoned after a reboot or a minute past its deadline, never before" $ do
        let deadline = read "2026-12-03 08:00:00 UTC"
            boot = Just (workspaceCoordinate "boot-a")
            other = Just (workspaceCoordinate "boot-b")
            at seconds = addUTCTime seconds deadline
        abandonedLaunch (at (-30)) boot boot deadline @?= False
        abandonedLaunch (at 59) boot boot deadline @?= False
        abandonedLaunch (at 61) boot boot deadline @?= True
        abandonedLaunch (at (-30)) other boot deadline @?= True
        abandonedLaunch (at (-30)) Nothing boot deadline @?= False,
      testCase "a launch longer than a contained process may run is refused" $ withImage \image root -> do
        rule <- approved (root </> "bin" </> "probe") [] []
        let input = Launch {seconds = 3601, outputBytes = 2048}
        let refused = ruleCommand image profile rule input
        assertBool "refused" (isLeft refused)
        fmap (const ()) refused @?= Left (CeilingExceeded ProcessSeconds)
    ]
  where
    profile = workspaceCoordinate ("sha256:" <> Text.replicate 64 "b")

-- | An image rooted in a fresh directory holding @bin/probe@ and @elsewhere@,
-- the second outside the image's root by name only.
withImage :: (ProcessImage -> FilePath -> IO a) -> IO a
withImage use = do
  temporary <- getTemporaryDirectory >>= canonicalizePath
  unique <- hashUnique <$> newUnique
  let base = temporary </> ("contained-spec-" <> show unique)
      root = base </> "image"
  bracket (pure base) removePathForcibly \_ -> do
    createDirectoryIfMissing True (root </> "bin")
    writeFile (root </> "bin" </> "probe") ""
    writeFile (base </> "elsewhere") ""
    image <-
      either (assertFailure . Text.unpack) pure $
        mkProcessImage
          ProcessImageInput
            { rootDirectory = workspaceLocator root,
              rootIdentity = workspaceCoordinate ("sha256:" <> Text.replicate 64 "a"),
              environmentExecutable = workspaceLocator "/usr/bin/env",
              deadlineExecutable = workspaceLocator "/usr/libexec/deadline",
              collectorExecutable = workspaceLocator "/usr/libexec/collector"
            }
    use image root

approved :: FilePath -> [Text.Text] -> [Text.Text] -> IO ApprovedRule
approved path arguments inherit = do
  program <- maybe (assertFailure ("no program at " <> path)) pure =<< resolveProgram (Text.pack path)
  name <- either (assertFailure . Text.unpack) pure (mkRuleName "validate")
  deadline <- either (assertFailure . Text.unpack) pure (mkLaunchDeadline 600)
  outputLimit <- either (assertFailure . Text.unpack) pure (mkOutputLimit 65536)
  pure ApprovedRule {name, program, arguments, inherit, deadline, outputLimit}
