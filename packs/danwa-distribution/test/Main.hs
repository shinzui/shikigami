-- | What this distribution composes, and what its worker refuses at start.
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Exception (bracket)
import Control.Monad (unless, void)
import Data.List (isInfixOf)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as Text.IO
import Packs (packs)
import Shikigami.Authority.Adapter (AuthorityAdapter (..))
import Shikigami.Flow.Pack (FlowPack (..), flowPackNameText)
import Shikigami.Migrations.TestSupport (withShikigamiFreshDatabase, withShikigamiMigratedSuite)
import System.Directory (createDirectoryIfMissing, listDirectory, makeAbsolute, removePathForcibly)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), withFile)
import System.Posix.Files (setFileMode)
import System.Posix.Process (getProcessID)
import System.Posix.Signals (sigTERM, signalProcess)
import System.Posix.Temp (mkdtemp)
import System.Process (CreateProcess (..), StdStream (UseHandle), getPid, getProcessExitCode, proc, readCreateProcessWithExitCode, terminateProcess, waitForProcess, withCreateProcess)
import System.Timeout (timeout)
import Test.Tasty (defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

main :: IO ()
main = withShikigamiMigratedSuite \fixture ->
  defaultMain
    ( testGroup
        "danwa-distribution"
        [ testCase "it composes the Danwa pack alone, with danwa-grants as its one authority" do
            (flowPackNameText . (.name) <$> packs) @?= ["danwa"]
            ((.mode) <$> concatMap (.authorities) packs) @?= ["danwa-grants"],
          testCase "the worker refuses to start with the Kikan authority" $ withShikigamiFreshDatabase fixture \connection -> do
            (code, out, err) <-
              readCreateProcessWithExitCode
                (proc "shikigami-danwa-worker" ["--agents", "agents", "--set", "authorization.actions.mode=kikan"]) {env = Just [("PG_CONNECTION_STRING", Text.unpack connection)]}
                ""
            assertBool ("it exited with an error: " <> show code) (code /= ExitSuccess)
            assertBool (out <> err) ("authorization.actions.mode=kikan names an authority this executable does not compose (registered: danwa-grants)" `isInfixOf` (out <> err)),
          testCase "a contained worker refuses a vendor CLI and names the tier" $ withShikigamiFreshDatabase fixture \connection -> withStandIn "exit 0" \root -> do
            (code, said) <- refusedWorker connection root "contained"
            code @?= ExitFailure 1
            assertBool said ("behavior.provider=claude-code runs only under the local-operator tier (this worker is contained); set trust.tier=local-operator" `isInfixOf` said),
          testCase "a worker without a login refuses, and does not repeat what the CLI printed" $ withShikigamiFreshDatabase fixture \connection -> withStandIn "echo someone@example.com; echo someone@example.com >&2; exit 1" \root -> do
            (code, said) <- refusedWorker connection root "local-operator"
            code @?= ExitFailure 1
            assertBool said ("claude is not logged in; run: claude auth login" `isInfixOf` said)
            assertBool said (not ("someone@example.com" `isInfixOf` said)),
          testCase "a local-operator worker answers a queued skill through the vendor CLI" $ withShikigamiFreshDatabase fixture \connection -> withStandIn "exit 0" (answered connection)
        ]
    )

-- | A directory with a stand-in @claude@: a shell script that answers
-- @--version@, runs the given commands for @auth status@, and otherwise
-- reads its prompt and answers it at once. The directory is short, because a
-- socket path is at most 104 bytes.
withStandIn :: Text -> (FilePath -> IO a) -> IO a
withStandIn login = bracket create removePathForcibly
  where
    create = do
      root <- mkdtemp "/tmp/skw"
      Text.IO.writeFile (root </> "claude") $
        Text.unlines
          [ "#!/bin/sh",
            "case \"$1\" in",
            "  --version) echo 'stand-in 1.0'; exit 0;;",
            "  auth) " <> login <> ";;",
            "esac",
            "cat > /dev/null",
            "echo '{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[]}'",
            "echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"a note from the stand-in\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}'"
          ]
      setFileMode (root </> "claude") 0o700
      pure root

-- | The worker with the stand-in as its model. The relay only has to exist:
-- the stand-in never starts it.
worker :: Text -> FilePath -> String -> IO CreateProcess
worker connection root tier = do
  repository <- makeAbsolute "../.."
  ambient <- getEnvironment
  pid <- getProcessID
  let settings = ["trust.tier=" <> tier, "behavior.provider=claude-code", "behavior.executable=" <> (root </> "claude"), "health.port=" <> show (20000 + toInteger pid `mod` 20000)]
  pure
    (proc "shikigami-danwa-worker" (concatMap (\setting -> ["--set", setting]) settings))
      { cwd = Just repository,
        env = Just (standInEnvironment connection root ambient)
      }

standInEnvironment :: Text -> FilePath -> [(String, String)] -> [(String, String)]
standInEnvironment connection root ambient =
  [("PG_CONNECTION_STRING", Text.unpack connection), ("SHIKIGAMI_AGENTS_DIRECTORY", "packs/danwa-distribution/test/agents"), ("SHIKIGAMI_LOCAL", root </> "claude"), ("XDG_RUNTIME_DIR", root), ("XDG_STATE_HOME", root </> "state"), ("XDG_CONFIG_HOME", root </> "config")]
    <> [(name, value) | (name, value) <- ambient, name `elem` ["PATH", "HOME", "USER", "TMPDIR", "LANG", "LC_ALL"]]

refusedWorker :: Text -> FilePath -> String -> IO (ExitCode, String)
refusedWorker connection root tier = do
  process <- worker connection root tier
  finished <- timeout 60000000 (readCreateProcessWithExitCode process "")
  maybe (assertFailure "the worker kept running") (\(code, out, err) -> pure (code, out <> err)) finished

answered :: Text -> FilePath -> IO ()
answered connection root = do
  createDirectoryIfMissing True (root </> "state")
  process <- worker connection root "local-operator"
  let logFile = root </> "worker.log"
      logged = Text.IO.readFile logFile
      expect what holds = go (300 :: Int)
        where
          go 0 = logged >>= \seen -> assertFailure (what <> "\n" <> Text.unpack seen)
          go n = do
            seen <- logged
            unless (holds seen) (threadDelay 100000 >> go (n - 1))
      linesWith event = filter (("\"" <> event <> "\"") `Text.isInfixOf`) . Text.lines
  code <- withFile logFile WriteMode \sink ->
    withCreateProcess process {std_out = UseHandle sink, std_err = UseHandle sink} \_ _ _ handle -> do
      expect "the worker did not start its bridge" (not . null . linesWith "worker.cli_session.enabled")
      (queued, _, problem) <- readCreateProcessWithExitCode (proc "shikigami-danwa" ["admin", "runs", "enqueue", "note", "--key", "note-1"]) {cwd = process.cwd, env = process.env} ""
      (queued, problem) @?= (ExitSuccess, "")
      expect "the session did not end" (not . null . linesWith "behavior.cli_session.ended")
      sessions <- filter ("behavior.cli_session." `Text.isInfixOf`) . Text.lines <$> logged
      let runs = map (Text.takeWhile (/= '"') . snd . Text.breakOnEnd "\"run_id\":\"") sessions
          run = Text.unpack (mconcat (take 1 runs))
          shown = (\(_, out, err) -> out <> err) <$> readCreateProcessWithExitCode (proc "shikigami-danwa" ["admin", "runs", "show", "shikigami.agent-run", run, "--json"]) {cwd = process.cwd, env = process.env} ""
          complete (0 :: Int) = shown >>= assertFailure . ("the run did not complete\n" <>)
          complete n = do
            seen <- shown
            unless ("\"lifecycle\":{\"failure\":null,\"status\":\"succeeded\"}" `isInfixOf` seen) (threadDelay 500000 >> complete (n - 1))
      runs @?= replicate 2 (Text.pack run)
      complete 40
      (_, steps, _) <- readCreateProcessWithExitCode (proc "psql" [Text.unpack connection, "-At", "-c", "select count(*) from shikigami.execution_payloads where body::text like '%a note from the stand-in%'"]) ""
      assertBool ("the execution transcript holds the reply: " <> steps) (steps /= "0\n" && not (null steps))
      stillRunning <- getProcessExitCode handle
      stillRunning @?= Nothing
      getPid handle >>= mapM_ (signalProcess sigTERM)
      stopped <- timeout 20000000 (waitForProcess handle)
      maybe (terminateProcess handle >> void (waitForProcess handle) >> assertFailure "SIGTERM did not stop the worker") pure stopped
  code @?= ExitSuccess
  listDirectory (root </> "shikigami" </> "cli-sessions") >>= (@?= [])
