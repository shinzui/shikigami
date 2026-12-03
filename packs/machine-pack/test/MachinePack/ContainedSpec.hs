{-# LANGUAGE DataKinds #-}

-- | The contained backend's translation of an approved rule into the
-- command a contained process runs (plan 121, Milestone 3). Containment
-- itself needs a Linux guest and is qualified by @run-apple.sh --machine@.
module MachinePack.ContainedSpec (tests) where

import Control.Exception (bracket)
import Data.Either (isLeft)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Data.Unique (hashUnique, newUnique)
import MachinePack.Host.Contained (ruleCommand)
import MachinePack.Protocol (mkLaunchInput)
import MachinePack.Types (CeilingKind (..), MachineRefusal (..), OperationClass (..))
import Shikigami.Trust.LocalOperator.Approvals (ApprovedRule (..), mkLaunchDeadline, mkOutputLimit, mkRuleName, resolveProgram)
import Shikigami.Workspace.Process (ProcessCommand (..))
import Shikigami.Workspace.ProcessPolicy (ProcessImage, ProcessImageInput (..), mkProcessImage)
import Shikigami.Workspace.Value
import System.Directory (canonicalizePath, createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import System.FilePath (takeDirectory, (</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "contained backend"
    [ testCase "a rule's program under the image runs at its path inside the image" $ withImage \image root -> do
        rule <- approved (root </> "bin" </> "probe") ["validate"] ["PATH", "HOME"]
        input <- either (assertFailure . Text.unpack) pure (mkLaunchInput 30 2048)
        case ruleCommand image profile [("PATH", "/usr/bin"), ("HOME", "/home/operator"), ("SECRET", "x")] rule input of
          Left refusal -> assertFailure (show refusal)
          Right command -> do
            workspaceCoordinateText command.executable @?= "/bin/probe"
            map workspaceCoordinateText command.arguments @?= ["validate"]
            workspaceCoordinateText command.directory @?= ""
            Map.toList (Map.mapKeys workspaceCoordinateText (Map.map workspaceCoordinateText command.environment)) @?= [("HOME", "/home/operator"), ("PATH", "/usr/bin")]
            processSecondsNumber command.timeoutSeconds @?= 30
            processOutputBytesNumber command.outputBytes @?= 2048
            command.profile @?= profile,
      testCase "a program outside the image, or an environment a contained process may not have, is refused" $ withImage \image root -> do
        input <- either (assertFailure . Text.unpack) pure (mkLaunchInput 30 2048)
        outside <- approved (takeDirectory root </> "elsewhere") [] []
        fmap (const ()) (ruleCommand image profile [] outside input) @?= Left (OutsidePolicy ProcessClass)
        secret <- approved (root </> "bin" </> "probe") [] ["SECRET"]
        fmap (const ()) (ruleCommand image profile [("SECRET", "x")] secret input) @?= Left (OutsidePolicy ProcessClass),
      testCase "a launch longer than a contained process may run is refused" $ withImage \image root -> do
        rule <- approved (root </> "bin" </> "probe") [] []
        input <- either (assertFailure . Text.unpack) pure (mkLaunchInput 3601 2048)
        let refused = ruleCommand image profile [] rule input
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
