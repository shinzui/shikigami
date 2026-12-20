-- | The built @shikigami@ front door, run as a process.
--
-- External routes are pointed at small shell scripts named like the plane
-- binaries, through @SHIKIGAMI_LIBEXEC@: each prints the name it was invoked
-- under and its arguments. That proves the execution contract without making
-- this package's tests build the server.
module Shikigami.Agent.FrontDoorSpec (tests) where

import Control.Exception (bracket)
import Data.Aeson (Value (..))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.List (isInfixOf, isPrefixOf)
import Shikigami.Agent.Command.FrontDoor (stockFrontDoor, stockLegacyVerbs)
import Shikigami.App.Cli.FrontDoor (commandWordText, frontDoorRoutes)
import System.Directory (findExecutable, getTemporaryDirectory, removePathForcibly)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import System.Posix.Temp (mkdtemp)
import System.Process (env, proc, readCreateProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "FrontDoor"
    [ testCase "the stock table builds, with five planes and the 27 pinned legacy verbs" do
        map (commandWordText . fst) (foldr (:) [] (frontDoorRoutes stockFrontDoor)) @?= ["local", "agent", "admin", "api", "db"]
        length stockLegacyVerbs @?= 27,
      testCase "--help lists the five planes" $ withFakes \run -> do
        (exit, out, _) <- run [] ["--help"]
        exit @?= ExitSuccess
        mapM_ (\plane -> assertBool plane (("\n  " <> plane <> " ") `isInfixOf` out)) ["local", "agent", "admin", "api", "db"],
      testCase "a plane executes its binary under the extended name" $ withFakes \run -> do
        (exit, out, _) <- run [] ["admin", "a", "b"]
        exit @?= ExitSuccess
        lines out @?= ["invoked=shikigami admin", "arg=a", "arg=b"],
      testCase "a group's leaf is reached under every word typed" $ withFakes \run -> do
        (_, out, _) <- run [] ["agent", "run", "--agent", "x"]
        lines out @?= ["invoked=shikigami agent run", "arg=--agent", "arg=x"],
      testCase "a legacy verb reaches the administration binary under the root name" $ withFakes \run -> do
        (_, out, _) <- run [] ["validate", "x"]
        lines out @?= ["invoked=shikigami", "arg=validate", "arg=x"],
      testCase "options before a legacy verb are forwarded unchanged" $ withFakes \run -> do
        (_, out, _) <- run [] ["--json", "wf", "list"]
        lines out @?= ["invoked=shikigami", "arg=--json", "arg=wf", "arg=list"],
      testCase "a mistyped plane is refused with a suggestion" $ withFakes \run -> do
        (exit, _, err) <- run [] ["lcoal"]
        exit @?= ExitFailure 2
        assertBool err ("Did you mean 'local'?" `isInfixOf` err),
      testCase "a missing plane binary exits 127 and names it" $ withFakes \run -> do
        (exit, _, err) <- run [("SHIKIGAMI_LIBEXEC", ""), ("PATH", "")] ["api", "health"]
        exit @?= ExitFailure 127
        assertBool err ("shikigami-client was not found" `isInfixOf` err)
        assertBool err ("shikigami-client package" `isInfixOf` err),
      testCase "the local plane runs in process under its plane name" $ withFakes \run -> do
        (exit, out, _) <- run [] ["local", "--help"]
        exit @?= ExitSuccess
        assertBool out ("Usage: shikigami local " `isPrefixOf` out),
      testCase "the plane's exit status is the front door's" $ withFakes \run -> do
        (exit, _, _) <- run [] ["db", "status"]
        exit @?= ExitFailure 7,
      testCase "version reports each part and fails on a revision that differs" $ withFakes \run -> do
        (exit, out, _) <- run [("PATH", "/usr/bin:/bin")] ["version", "--json"]
        case Aeson.decode (LazyChar8.pack out) of
          Just (Object report) -> do
            KeyMap.lookup "name" report @?= Just (String "shikigami")
            case KeyMap.lookup "parts" report of
              Just (Array parts) -> do
                let admin = [part | Object part <- foldr (:) [] parts, KeyMap.lookup "executable" part == Just (String "shikigami-admin")]
                map (KeyMap.lookup "revision") admin @?= [Just (String "fake123")]
                assertBool out ("\"installed\":false" `isInfixOf` out)
              _ -> assertFailure out
            -- A Cabal build has a revision, so the fakes' revision differs.
            case KeyMap.lookup "revision" report of
              Just (String _) -> exit @?= ExitFailure 1
              _ -> exit @?= ExitSuccess
          _ -> assertFailure ("not a JSON object: " <> out)
    ]

-- | Run the built front door with fake plane binaries in @SHIKIGAMI_LIBEXEC@.
withFakes :: (([(String, String)] -> [String] -> IO (ExitCode, String, String)) -> IO a) -> IO a
withFakes action = do
  temporary <- getTemporaryDirectory
  -- Tasty runs cases concurrently, so each case has its own directory.
  bracket (mkdtemp (temporary </> "shikigami-front-door-spec-")) removePathForcibly \directory -> do
    mapM_ (fake directory) [("shikigami-admin", 0), ("shikigami-client", 0), ("shikigami-migrate", 7), ("shikigami-agent-run", 0)]
    frontDoor <- findExecutable "shikigami" >>= maybe (fail "Cabal must supply the built shikigami") pure
    inherited <- filter (\(key, _) -> not ("SHIKIGAMI_" `isPrefixOf` key)) <$> getEnvironment
    action \overrides arguments -> do
      let environment = overrides <> filter (\(key, _) -> key `notElem` map fst overrides) (("SHIKIGAMI_LIBEXEC", directory) : inherited)
      readCreateProcessWithExitCode (proc frontDoor arguments) {env = Just environment} ""
  where
    fake directory (name, status :: Int) = do
      let path = directory </> name
      writeFile path $
        unlines
          [ "#!/bin/sh",
            "if [ \"$1\" = --version ]; then echo '" <> name <> " v0.0.0 (fake123)'; exit 0; fi",
            "printf 'invoked=%s\\n' \"${SHIKIGAMI_INVOKED_AS-unset}\"",
            "for argument in \"$@\"; do printf 'arg=%s\\n' \"$argument\"; done",
            "exit " <> show status
          ]
      setFileMode path 0o755
