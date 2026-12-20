-- | The local plane's completers ("Shikigami.Agent.Command.Completers").
module Shikigami.Agent.CompletersSpec (tests) where

import Control.Concurrent (threadDelay)
import Control.Exception (bracket)
import Control.Monad (forM_)
import Data.List (isInfixOf, isPrefixOf)
import GHC.Clock (getMonotonicTimeNSec)
import Options.Applicative.Types (runCompleter)
import Shikigami.Agent.Command.Completers
import System.Directory (createDirectory, createDirectoryIfMissing, findExecutable, getTemporaryDirectory, removePathForcibly)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Posix.Files (createNamedPipe, createSymbolicLink)
import System.Posix.Temp (mkdtemp)
import System.Process (env, proc, readCreateProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "Completers"
    [ testCase "routine agents are offered by name and filtered by prefix" $ withAgents ["nightly-triage", "release-notes"] \agents -> do
        routineAgentCandidates agents "" >>= (@?= ["nightly-triage", "release-notes"])
        routineAgentCandidates agents "ni" >>= (@?= ["nightly-triage"]),
      testCase "a directory, a dangling link and a FIFO are not offered, and nothing blocks" $ withAgents ["nightly"] \agents -> do
        createDirectory (agents </> "nest.dhall")
        createSymbolicLink "/nonexistent/agent.dhall" (agents </> "dangling.dhall")
        createNamedPipe (agents </> "pipe.dhall") 0o600
        createSymbolicLink (agents </> "nightly.dhall") (agents </> "linked.dhall")
        (elapsed, offered) <- timed (runCompleter (bounded (routineAgentCandidates agents)) "")
        offered @?= ["linked", "nightly"]
        assertBool ("took " <> show elapsed <> " ms") (elapsed < defaultCompletionBudget.deadlineMilliseconds),
      testCase "a missing directory offers nothing" $ withAgents [] \agents ->
        routineAgentCandidates (agents </> "absent") "" >>= (@?= []),
      testCase "a listing past the deadline offers nothing, at the deadline" do
        (elapsed, offered) <- timed (runCompleter (bounded (\_ -> threadDelay 5000000 >> pure ["late"])) "")
        offered @?= []
        assertBool ("took " <> show elapsed <> " ms") (elapsed < 1000),
      testCase "a listing that throws offers nothing" $
        runCompleter (bounded (\_ -> ioError (userError "unreadable"))) "" >>= (@?= []),
      testCase "five hundred agents are cut at two hundred" $ withAgents [show n | n <- [100 .. 599 :: Int]] \agents -> do
        offered <- runCompleter (bounded (routineAgentCandidates agents)) ""
        length offered @?= defaultCompletionBudget.candidateLimit,
      testCase "a path completes as declaration files and directories" $ withAgents ["nightly"] \agents -> do
        createDirectoryIfMissing True (agents </> "campaigns")
        writeFile (agents </> "notes.txt") ""
        offered <- routineAgentCandidates agents (agents <> "/")
        offered @?= [agents </> "campaigns/", agents </> "nightly.dhall"],
      testCase "waiting asks are offered by review id" $ withAgents [] \inbox -> do
        forM_ ["01ma-first.json", "01mb-second.json", "notes.txt"] \name -> writeFile (inbox </> name) ""
        pendingApprovalCandidates inbox "01ma" >>= (@?= ["01ma-first"]),
      testCase "shikigami local run ni offers nightly-triage, and the trace keeps no typed word" $ withAgents ["nightly-triage", "release-notes"] \agents -> do
        let config = takeConfig agents
            traceFile = config </> "trace.jsonl"
        frontDoor <- findExecutable "shikigami" >>= maybe (fail "Cabal must supply the built shikigami") pure
        inherited <- filter (\(key, _) -> not ("SHIKIGAMI_" `isPrefixOf` key) && key /= "XDG_CONFIG_HOME") <$> getEnvironment
        let request typed = ["--bash-completion-index", "3"] <> concatMap (\word -> ["--bash-completion-word", word]) ["shikigami", "local", "run", typed]
            environment = ("XDG_CONFIG_HOME", config) : ("SHIKIGAMI_COMPLETION_TRACE", traceFile) : inherited
        (exit, out, _) <- readCreateProcessWithExitCode (proc frontDoor (request "ni")) {env = Just environment} ""
        (exit, lines out) @?= (ExitSuccess, ["nightly-triage"])
        _ <- readCreateProcessWithExitCode (proc frontDoor (request "tok3n-secret")) {env = Just environment} ""
        traced <- readFile traceFile
        length (lines traced) @?= 4
        assertBool traced ("\"routeWords\":[\"local\"]" `isInfixOf` traced && "\"completer\":\"routine-agent\"" `isInfixOf` traced)
        assertBool traced (not ("tok3n" `isInfixOf` traced) && not ("\"ni\"" `isInfixOf` traced))
    ]
  where
    bounded = offlineCompleter "test" defaultCompletionBudget
    -- withAgents makes <config>/shikigami/agents.
    takeConfig agents = iterate (</> "..") agents !! 2

timed :: IO a -> IO (Int, a)
timed action = do
  started <- getMonotonicTimeNSec
  result <- action
  finished <- getMonotonicTimeNSec
  pure (fromIntegral ((finished - started) `div` 1000000), result)

-- | A fresh @<config>/shikigami/agents@ holding these agents' declarations.
withAgents :: [String] -> (FilePath -> IO a) -> IO a
withAgents names action = do
  temporary <- getTemporaryDirectory
  -- Tasty runs cases concurrently, so each case has its own directory.
  bracket (mkdtemp (temporary </> "shikigami-completers-spec-")) removePathForcibly \config -> do
    let agents = config </> "shikigami" </> "agents"
    createDirectoryIfMissing True agents
    forM_ names \name -> writeFile (agents </> name <> ".dhall") "{=}"
    action agents
