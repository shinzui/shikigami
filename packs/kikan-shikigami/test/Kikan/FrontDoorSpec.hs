-- | The built @kikan-shikigami@ command, run as a process: the stock planes
-- under the distribution's name, with @agent run@ and the administration plane
-- composed with its packs.
module Kikan.FrontDoorSpec (tests) where

import Data.List (isInfixOf, isPrefixOf)
import Packs (packs)
import Shikigami.Authority.Adapter (AuthorityAdapter (..))
import Shikigami.Flow.Pack (FlowPack (..))
import System.Directory (findExecutable)
import System.Exit (ExitCode (..))
import System.Process (proc, readCreateProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "front door"
    [ testCase "--help lists the five planes" do
        (exit, out, _) <- run ["--help"]
        exit @?= ExitSuccess
        mapM_ (\plane -> assertBool plane (("\n  " <> plane <> " ") `isInfixOf` out)) ["local", "agent", "admin", "api", "db"],
      testCase "the administration plane and a pack verb's earlier spelling both answer help" do
        (adminExit, _, _) <- run ["admin", "--help"]
        adminExit @?= ExitSuccess
        (exit, out, _) <- run ["machines", "--help"]
        exit @?= ExitSuccess
        assertBool out ("Usage: kikan-shikigami machines" `isPrefixOf` out),
      testCase "agent run is composed with the packs, so it offers their sites" do
        (exit, out, _) <- run ["agent", "run", "--help"]
        exit @?= ExitSuccess
        assertBool out ("Usage: kikan-shikigami agent run" `isPrefixOf` out)
        assertBool out ("--site" `isInfixOf` out),
      testCase "an earlier spelling and its plane spelling agree" do
        earlier <- run ["validate", heartbeat]
        plane <- run ["admin", "agents", "validate", heartbeat]
        earlier @?= plane
        let (exit, _, _) = earlier
        exit @?= ExitSuccess,
      -- The danwa-grants authority would let a deployment here post to Danwa
      -- without asking Kikan-En, so no composed pack may register it.
      testCase "Kikan-En is the only authority a composed pack registers" do
        ((.mode) <$> concatMap (.authorities) packs) @?= ["kikan"]
    ]
  where
    heartbeat = "../../agents/heartbeat.dhall"
    run arguments = do
      binary <- findExecutable "kikan-shikigami" >>= maybe (fail "Cabal must supply the built kikan-shikigami") pure
      readCreateProcessWithExitCode (proc binary arguments) ""
