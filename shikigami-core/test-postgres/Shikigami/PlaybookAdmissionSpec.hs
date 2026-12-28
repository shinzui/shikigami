-- | The bundle a playbook run executes is the one its command checked (plan
-- 154, M4): a file edited after the check cannot redirect the run, and a
-- replay needs no file at all.
module Shikigami.PlaybookAdmissionSpec (tests) where

import Control.Exception (SomeException, throwIO, try)
import Data.Aeson (Value (..), toJSON)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (addUTCTime, getCurrentTime)
import Keiro.Workflow (loadStepIndex, unWorkflowId)
import Keiro.Workflow qualified as Keiro
import Keiro.Workflow.Child (runChildWorkflow)
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.RunJob (runJobWorkflowId)
import Shikigami.Agent.Workflow (AgentRunDeps (..), AgentRunHooks (..), agentRunWorkflowName, defaultAgentRunHooks, runAgentRunWorkflow)
import Shikigami.AgentWorkflowSpec (decl, job, testDepsWithAgents)
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.CodingAgent.Types
import Shikigami.CodingAgent.Workflow
import Shikigami.Flow.CodingAgent (codingAgentKey)
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Playbook (PinnedPlaybook (..), pinPlaybook)
import Shikigami.Process.Attempt (AttemptResult (..))
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import System.Directory (getTemporaryDirectory, makeAbsolute, removeDirectoryRecursive, removeFile)
import System.FilePath ((</>))
import System.Posix.Temp (mkdtemp)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests databaseFixture =
  testGroup
    "playbook admission"
    [ testCase "the checked bundle runs though its file changed, and replays after its file is gone" $
        withShikigamiFreshDatabase databaseFixture \connStr ->
          withStore (defaultConnectionSettings connStr) \_ -> do
            tracer <- noopTracer
            behaviorEnv <- newBehaviorEnv
            attempts <- newIORef []
            directory <- getTemporaryDirectory >>= \temporary -> mkdtemp (temporary </> "shikigami-playbook-admission-")
            schema <- makeAbsolute "../schema/Playbook.dhall"
            let file = directory </> "bundle.dhall"
                write target = writeFile file (bundleFile schema target)
                appEnv = AppEnv {connectionSettings = defaultConnectionSettings connStr, tracer, metrics = Nothing, store = Nothing}
                campaign = decl {behavior = Playbook {bundle = Text.pack file, provider = ClaudeCode, access = ReadOnly, model = Nothing, effort = Nothing}} :: AgentDecl
                runId = runJobWorkflowId job
                deps hooks = (testDepsWithAgents appEnv behaviorEnv hooks [campaign]) {codingAgents = fixedCodingAgentRunner (recordingRunner attempts)}
                run hooks = runAgentRunWorkflow (deps hooks) job
                steps = runAppIO appEnv (loadStepIndex agentRunWorkflowName runId 0) >>= either (assertFailure . show) pure
                drive key = runAppIO appEnv (runChildWorkflow (shikigamiWorkflowRunOptions appEnv) codingAgentStepWorkflowName (codingAgentChildId (unWorkflowId runId) 0 (codingAgentKey key)) (codingAgentStepWorkflow (fixedCodingAgentRunner (recordingRunner attempts)) Nothing))
            write "mori://test/a"
            checked <- pinPlaybook file >>= either (assertFailure . show) pure
            write "mori://test/b"
            -- The command dies after the declaration is journaled and before
            -- the bundle is: the run is not admitted yet.
            interrupted <- try @SomeException (run defaultAgentRunHooks {loadPlaybook = \_ _ -> throwIO (userError "stop before admission")})
            assertBool "the first start was interrupted" (either (const True) (const False) interrupted)
            before <- steps
            Map.member "lookup-agent" before @?= True
            Map.member "playbook-admission" before @?= False
            started <- run defaultAgentRunHooks {loadPlaybook = \asking path -> pure (if asking == runId && path == file then Right checked else Left ["not the checked bundle"])}
            suspended started
            admitted <- steps
            Map.lookup "playbook-admission" admitted @?= Just (toJSON (Right checked :: Either [Text] PinnedPlaybook))
            removeFile file
            drive "fix" >>= \case
              Right (Keiro.Completed outcome) -> outcomeLabel outcome @?= "completed"
              other -> assertFailure (show (void' other))
            -- From here on the ordinary loader would fail: only the journal is read.
            finished <- run defaultAgentRunHooks
            finished' <- completed finished
            replayed <- run defaultAgentRunHooks >>= completed
            replayed @?= finished'
            readIORef attempts >>= (@?= [Just "mori://test/a"])
            removeDirectoryRecursive directory
    ]
  where
    void' :: (Functor f) => Either e (f a) -> Either () (f ())
    void' = either (const (Left ())) (Right . (() <$))
    suspended = \case
      Right Keiro.Suspended -> pure ()
      other -> assertFailure ("expected the run to await its child, got " <> show (void' other))
    completed = \case
      Right (Keiro.Completed (Right result)) -> pure (toJSON result)
      other -> assertFailure ("the run did not complete: " <> show (void' other))

bundleFile :: FilePath -> Text -> String
bundleFile schema target =
  unlines
    [ "let P = " <> schema,
      "in  { main = \"m\"",
      "    , playbooks = [ { name = \"m\", steps = [ P.Step.CodingAgent { id = \"fix\", prompt = \"Look\", workspace = " <> show target <> ", deadlineMinutes = 5, skills = [] : List Text } ] } ]",
      "    } : P.Bundle"
    ]

-- | Records the repository of each attempt and launches nothing.
recordingRunner :: IORef [Maybe Text] -> CodingAgentRunner
recordingRunner attempts =
  CodingAgentRunner
    { admit = \CodingAgentStepInput {key, step, parent, generation, repository} -> do
        now <- getCurrentTime
        atomicModifyIORef' attempts (\seen -> (seen <> [repository], ()))
        pure
          ( Right
              CodingAgentAdmission
                { step,
                  child = unWorkflowId (codingAgentChildId parent generation key),
                  repository = maybe "" id repository,
                  root = "/nonexistent",
                  branch = "fixture",
                  base = "0000000",
                  deadline = addUTCTime 60 now,
                  attemptDirectory = "/nonexistent",
                  skills = [],
                  claudeSettings = Nothing,
                  providerArgs = [],
                  toolLines = []
                }
          ),
      attempt = \_ -> pure (Collected Null),
      settle = \_ _ -> pure (Completed CompletedRun {exit = 0, changes = ChangeSummary [] 0, result = Unchanged "0000000", finalMessage = "done", evidence = Nothing, changeEvidence = Just VerifiedDelta})
    }
