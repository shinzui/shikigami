{-# LANGUAGE RecordWildCards #-}

module Shikigami.LocalHostSpec (tests) where

import Control.Exception (SomeException, try)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as LazyByteString
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Text.IO qualified as TextIO
import Data.Time (getCurrentTime)
import Data.Unique (hashUnique, newUnique)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), Trigger (..), defaultMemoryPolicy)
import Shikigami.Agent.DeclarationValue (agentEnablement, declarationCoordinate)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity)
import Shikigami.Authority (allowAllForTests)
import Shikigami.CodingAgent.Local (LocalCodingAgentConfig (..), localCodingAgentRunner)
import Shikigami.CodingAgent.Types
import Shikigami.CodingAgent.Workflow (CodingAgentAdmission (..), CodingAgentRunner (..), CodingAgentStepInput (..))
import Shikigami.DeclaredTool.Local (ToolAttemptResult (..), localDeclaredToolRunner)
import Shikigami.DeclaredTool.Workflow (DeclaredToolAdmission (..), DeclaredToolRunner (..), ToolRun (..), ToolStepOutcome (..))
import Shikigami.Playbook qualified as Playbook
import Shikigami.PlaybookHarness (Canned (..), Seen (..), canned, pinned, runCanned)
import Shikigami.Process.Attempt (AttemptResult (..))
import Shikigami.Record (memoryRecord, unspecifiedTier)
import Shikigami.Repository (repositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Grant (BatchGrantFailure (..), GrantRefusal (..), GrantStore (list), Interaction (..), confirmGrant, confirmGrants, openGrantStore, renderGrantRequests, requestedGrant, resolveGrant)
import Shikigami.Trust.LocalOperator.Host (openLocalRun)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Launch
import Shikigami.Workspace.Local.Adapters (LocalWorkspace (..), editTool, gitTool)
import Shikigami.Workspace.Local.Launcher (hostProcessLauncher)
import Shikigami.Workspace.Local.Worktree
import Shikigami.Workspace.SiteValue (WorkspaceSite (..))
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, getTemporaryDirectory, removePathForcibly, renameFile)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Posix.Files (createSymbolicLink, fileMode, getFileStatus, intersectFileModes)
import System.Posix.Signals (nullSignal, signalProcess)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "local host"
    [ testCase "a command past its deadline is ended with its whole process group" $ withDirectory \root -> do
        sh <- maybe (assertFailure "no sh" >> undefined) pure =<< resolveProgram "sh"
        result <- hostProcessLauncher.launch (request sh root ["-c", "sleep 30 & echo $! > child; sleep 30"] 1 65536)
        case result of
          Right LaunchResult {outcome} -> outcome @?= DeadlineExpired
          Left refusal -> assertFailure (show refusal)
        child <- read <$> readFile (root </> "child")
        survived <- try @SomeException (signalProcess nullSignal child)
        assertBool "the detached descendant was killed with its group" (either (const True) (const False) survived),
      testCase "a coding agent's whole answer is kept beside its envelope, and the journal keeps its start" $ withRepository \repo state -> do
        (runner, admission) <- admitted repo state "long"
        let answer = Text.replicate 4000 "0123456789"
        settled <- runner.settle admission (Collected (claudeEnvelope answer))
        case settled of
          Completed CompletedRun {finalMessage} -> finalMessage @?= Text.take 16384 answer
          other -> assertFailure (show other)
        TextIO.readFile (admission.attemptDirectory </> "final-message.md") >>= (@?= answer)
        mode <- fileMode <$> getFileStatus (admission.attemptDirectory </> "final-message.md")
        intersectFileModes mode 0o077 @?= 0
        _ <- runner.settle admission (Collected (claudeEnvelope (Text.replicate 1048577 "x")))
        cut <- TextIO.readFile (admission.attemptDirectory </> "final-message.md")
        last (Text.lines cut) @?= "[cut at 1 MiB; 1 bytes omitted]",
      testCase "an answer that cannot be kept does not fail its step" $ withRepository \repo state -> do
        (runner, admission) <- admitted repo state "unkept"
        createDirectoryIfMissing True (admission.attemptDirectory </> "final-message.md" </> "in-the-way")
        settled <- runner.settle admission (Collected (claudeEnvelope "Done."))
        case settled of
          Completed CompletedRun {finalMessage} -> finalMessage @?= "Done."
          other -> assertFailure (show other),
      testCase "a coding step's committed change is listed whole, and only a complete list satisfies a gate" $ withRepository \repo state -> do
        let run command = gitIn repo command >>= either (assertFailure . Text.unpack) (const (pure ()))
        createDirectoryIfMissing True (repo </> "src")
        writeFile (repo </> "src/lib.txt") (unlines (replicate 20 "the same line"))
        writeFile (repo </> "README.md") "hello\n"
        run ["add", "-A"] >> run ["commit", "-q", "-m", "files"]
        let step key act = do
              (runner, admission) <- admitted repo state key
              () <- act admission.root
              outcome <- runner.settle admission (Collected (claudeEnvelope "Done."))
              decoded <- decodedAgain outcome
              case decoded of
                Completed completedRun -> pure (admission, completedRun, decoded)
                other -> assertFailure (show other)
            asksFor outcome allowed = gateAsks canned {coding = const outcome} (Playbook.CodingAgent {id = "s", prompt = "p", workspace = "", deadlineMinutes = 1, skills = []}) (Playbook.ChangesWithin allowed)
            paths completedRun = (.path) <$> completedRun.changes.files
        (_, none, same) <- step "nothing" \_ -> pure ()
        (none.changes, none.changeEvidence) @?= (ChangeSummary [] 0, Just VerifiedDelta)
        asksFor same ["mori/"] @?= 0
        -- A rename into an allowed directory still shows where it came from.
        (_, moved, movedOutcome) <- step "rename" \root -> createDirectoryIfMissing True (root </> "mori") >> renameFile (root </> "src/lib.txt") (root </> "mori/lib.txt")
        paths moved @?= ["mori/lib.txt", "src/lib.txt"]
        moved.changeEvidence @?= Just VerifiedDelta
        asksFor movedOutcome ["mori/"] @?= 1
        asksFor movedOutcome ["mori/", "src/lib.txt"] @?= 0
        (_, similar, similarOutcome) <- step "similar" \root -> writeFile (root </> "README.mdx") "x"
        paths similar @?= ["README.mdx"]
        asksFor similarOutcome ["README.md"] @?= 1
        (_, odd', oddOutcome) <- step "odd-name" \root -> writeFile (root </> "a\tb é.txt") "x"
        paths odd' @?= ["a\tb é.txt"]
        asksFor oddOutcome ["a\tb é.txt"] @?= 0
        (_, many, manyOutcome) <- step "many" \root -> mapM_ (\n -> writeFile (root </> ("f" <> show (n :: Int))) "x") [1 .. 201]
        (length many.changes.files, many.changes.omitted) @?= (200, 1)
        asksFor manyOutcome ["f1"] @?= 1
        -- The journaled result decides again, whatever the files are now.
        asksFor similarOutcome ["README.mdx"] @?= 0,
      testCase "a change that cannot be established is reported as unverified" $ withRepository \repo state -> do
        let settledWith admission runner = do
              outcome <- runner.settle admission (Collected (claudeEnvelope "Done.")) >>= decodedAgain
              case outcome of
                Completed completedRun -> do
                  gateAsks canned {coding = const outcome} (Playbook.CodingAgent {id = "s", prompt = "p", workspace = "", deadlineMinutes = 1, skills = []}) (Playbook.ChangesWithin ["a"]) @?= 1
                  pure completedRun
                other -> assertFailure (show other)
            unverified wanted completedRun = case completedRun.changeEvidence of
              Just (UnverifiedDelta reason) -> assertBool (Text.unpack reason) (wanted `Text.isInfixOf` reason)
              other -> assertFailure (show other)
        (runner, admission) <- admitted repo state "bad-base"
        settledWith (rebased "0123456789012345678901234567890123456789" admission) runner >>= unverified "cannot be listed"
        -- A commit that fails is not reported as one.
        (blockedRunner, blocked) <- admitted repo state "blocked"
        writeFile (blocked.root </> "a") "x"
        Right index <- gitIn blocked.root ["rev-parse", "--git-path", "index.lock"]
        writeFile (blocked.root </> Text.unpack index) ""
        stuck <- settledWith blocked blockedRunner
        stuck.result @?= Unchanged blocked.base
        unverified "could not be staged" stuck
        removePathForcibly (blocked.root </> Text.unpack index)
        _ <- gitIn blocked.root ["checkout", "-q", "-b", "elsewhere"]
        settledWith blocked blockedRunner >>= unverified "no longer on branch",
      testCase "a tool's captured streams decide a gate only when they are whole" $ withRepository \repo state -> do
        local <- fixtureWorkspace repo state
        let runner = localDeclaredToolRunner "/nonexistent" local
            attempts = state </> "tool-attempt"
            settledWith dropped out err = do
              removePathForcibly attempts
              createDirectoryIfMissing True attempts
              mapM_ (ByteString.writeFile (attempts </> "stdout.log")) out
              mapM_ (ByteString.writeFile (attempts </> "stderr-tool.log")) err
              now <- getCurrentTime
              let admission = DeclaredToolAdmission {child = "run:declared-tool:0:s", tool = "cli.git", program = "/usr/bin/git", arguments = [], root = repo, deadline = now, outputLimit = 262144, attemptDirectory = attempts}
              runner.settle admission (Collected (Aeson.toJSON ToolAttemptResult {exitCode = Just 0, timedOut = False, droppedBytes = dropped, elapsedMs = 1})) >>= decodedAgain
            lacks outcome = gateAsks canned {tool = const outcome} (Playbook.Probe {id = "s", tool = "git", args = [], deadlineMinutes = 1}) (Playbook.OutputLacks ["forbidden"])
            full = ByteString.replicate 262144 120
        settledWith 0 (Just full) (Just "") >>= \outcome -> lacks outcome @?= 0
        settledWith 0 (Just "fine") (Just "forbidden") >>= \outcome -> lacks outcome @?= 1
        -- One byte over, reported by the launcher or found in the log.
        settledWith 1 (Just full) (Just "") >>= \outcome -> lacks outcome @?= 1
        settledWith 0 (Just (full <> "forbidden")) (Just "") >>= \outcome -> do
          lacks outcome @?= 1
          case outcome of
            ToolCompleted toolRun' -> toolRun'.droppedBytes @?= 9
            other -> assertFailure (show other)
        settledWith 0 (Just "\xff") (Just "") >>= \outcome -> lacks outcome @?= 1
        mapM_
          ( \(out, err) ->
              settledWith 0 out err >>= \case
                ToolFailed reason -> assertBool (Text.unpack reason) ("cannot be read" `Text.isInfixOf` reason)
                other -> assertFailure (show other)
          )
          [(Nothing, Just ""), (Just "", Nothing)],
      testCase "output beyond the bound is counted, not kept" $ withDirectory \root -> do
        sh <- maybe (assertFailure "no sh" >> undefined) pure =<< resolveProgram "sh"
        result <- hostProcessLauncher.launch (request sh root ["-c", "head -c 10485760 /dev/zero | tr '\\\\0' a"] 60 1024)
        case result of
          Right LaunchResult {outcome, stdout} -> do
            outcome @?= Exited ExitSuccess
            Text.length stdout.text @?= 1024
            stdout.dropped @?= 10485760 - 1024
          Left refusal -> assertFailure (show refusal),
      testCase "the environment is cleared except the base set and inherited names" $ withDirectory \root -> do
        sh <- maybe (assertFailure "no sh" >> undefined) pure =<< resolveProgram "sh"
        Right LaunchResult {stdout} <- hostProcessLauncher.launch (request sh root ["-c", "echo ${PGHOST:-absent}"] 10 1024)
        Text.strip stdout.text @?= "absent",
      testCase "a separate worktree is derived from the run and reopened, and a conflict is refused" $ withRepository \repo state -> do
        let repository = localRepo repo SeparateWorktree
        first' <- openRunWorktree state agent (knownWorkflowId "run-a") repository
        again <- openRunWorktree state agent (knownWorkflowId "run-a") repository
        other <- openRunWorktree state agent (knownWorkflowId "run-b") repository
        case (first', again, other) of
          (Right one, Right two, Right three) -> do
            two @?= one
            assertBool "the branch names the agent and run suffix" ("shikigami/local-maintainer/" `Text.isPrefixOf` one.branch)
            assertBool "another run gets another worktree" (three.root /= one.root)
          problem -> assertFailure (show problem)
        -- A root that moved to another branch is refused, never reset.
        Right opened <- pure first'
        _ <- gitIn (worktreeRootPath opened.root) ["checkout", "-q", "-b", "elsewhere"]
        openRunWorktree state agent (knownWorkflowId "run-a") repository >>= \case
          Left WorktreeConflict {} -> pure ()
          other' -> assertFailure ("expected a conflict, got " <> show other'),
      testCase "one run holds a separate worktree in each of two repositories" $ withRepository \repoA state -> withRepository \repoB _ -> do
        Right inA <- openRunWorktree state agent (knownWorkflowId "run-a") (testLocalRepository (repositoryId "mori://test/a") "HEAD" repoA SeparateWorktree)
        Right inB <- openRunWorktree state agent (knownWorkflowId "run-a") (testLocalRepository (repositoryId "mori://test/b") "HEAD" repoB SeparateWorktree)
        assertBool "two roots" (inA.root /= inB.root)
        assertBool "suffixes differ by repository" (inA.suffix /= inB.suffix),
      testCase "replace applies, replays idempotently and refuses unsafe paths and stale reads" $ withRepository \repo state -> do
        local <- fixtureWorkspace repo state
        Right worktree <- openRunWorktree state agent (knownWorkflowId "run-a") (localRepo repo SeparateWorktree)
        let call tool input = editTool local (knownWorkflowId "run-a") worktree tool input
            replace path expected content = call "replace" (object ["path" .= (path :: Text), "expected" .= (expected :: Text), "content" .= (content :: Text)])
        Right created <- replace "docs/NOTES.md" "" "first\n"
        field "changed" created @?= Just (Bool True)
        Right replayed <- replace "docs/NOTES.md" "" "first\n"
        field "changed" replayed @?= Just (Bool False)
        stale <- replace "docs/NOTES.md" "" "second\n"
        assertBool "a stale expected digest is refused" (isLeft' stale)
        Right readBack <- call "read" (object ["path" .= ("docs/NOTES.md" :: Text)])
        Just (String digest) <- pure (field "contentDigest" readBack)
        Right _ <- replace "docs/NOTES.md" digest "second\n"
        mapM_
          (\path -> replace path "" "x" >>= assertBool ("refused: " <> Text.unpack path) . isLeft')
          ["../outside", "/etc/passwd", ".git/config", "a/../../b"]
        createSymbolicLink "/tmp" (worktreeRootPath worktree.root </> "linked")
        replace "linked/escape.txt" "" "x" >>= assertBool "a symbolic link is refused" . isLeft',
      testCase "a diff shows a new file; commit refuses a stale parent and records the run in its trailers" $ withRepository \repo state -> do
        local <- fixtureWorkspace repo state
        Right worktree <- openRunWorktree state agent (knownWorkflowId "run-a") (localRepo repo SeparateWorktree)
        let git' tool input = gitTool local (knownWorkflowId "run-a") worktree tool input
        Right _ <- editTool local (knownWorkflowId "run-a") worktree "replace" (object ["path" .= ("README.md" :: Text), "expected" .= ("" :: Text), "content" .= ("hello\n" :: Text)])
        Right status <- git' "status" (object [])
        Just (String parent) <- pure (field "head" status)
        -- A new file is in the diff.
        Right diff <- git' "diff" (object [])
        Just (String shown) <- pure (field "diff" diff)
        assertBool "the diff shows the new file" ("+hello" `Text.isInfixOf` shown)
        stale <- git' "commit" (object ["message" .= ("docs: add readme" :: Text), "expectedParent" .= ("0000000" :: Text)])
        assertBool "a stale parent is refused" (isLeft' stale)
        Right committed <- git' "commit" (object ["message" .= ("docs: add readme" :: Text), "expectedParent" .= parent])
        Just (String commit) <- pure (field "commit" committed)
        Right trailers <- gitIn (worktreeRootPath worktree.root) ["log", "-1", "--format=%(trailers:key=Shikigami-Run,valueonly)", commit]
        trailers @?= "run-a"
        again <- git' "commit" (object ["message" .= ("docs: nothing" :: Text), "expectedParent" .= commit])
        assertBool "nothing to commit is refused" (isLeft' again),
      testCase "a run works under the placement its grant holds, not the repository entry's" $ withRepository \repo state -> do
        (record, _) <- memoryRecord
        store <- either (fail . show) pure =<< openGrantStore state
        grant <- either (fail . show) pure =<< confirmGrant (\_ -> pure True) store (\_ -> pure (Right ())) CentralSite fixtureDecl (localRepo repo InPlace)
        openLocalRun state record fixtureDecl allowAllForTests grant (localRepo repo SeparateWorktree) (knownWorkflowId "run-a") >>= \case
          Right (local, worktree) -> do
            worktree.placement @?= InPlace
            worktree.root @?= worktreeRoot repo
            local.repository.placement @?= InPlace
            releaseRunWorktree state (knownWorkflowId "run-a") worktree
          Left problem -> assertFailure (Text.unpack problem),
      testCase "in place needs a clean tree and admits one run at a time" $ withRepository \repo state -> do
        let repository = localRepo repo InPlace
        Right held <- openRunWorktree state agent (knownWorkflowId "run-a") repository
        held.root @?= worktreeRoot repo
        writeFile (repo </> "edited-by-the-run.txt") "x"
        openRunWorktree state agent (knownWorkflowId "run-a") repository >>= \case
          Right reopened -> reopened.base @?= held.base
          other -> assertFailure ("the holder may reopen the tree it dirtied: " <> show other)
        openRunWorktree state agent (knownWorkflowId "run-b") repository >>= \case
          Left CheckoutLocked {} -> pure ()
          other -> assertFailure ("expected a lock refusal, got " <> show other)
        releaseRunWorktree state (knownWorkflowId "run-a") held
        openRunWorktree state agent (knownWorkflowId "run-b") repository >>= (@?= Left CheckoutDirty),
      testCase "inspecting an in-place checkout finds what a run would, and changes nothing" $ withRepository \repo state -> do
        let repository = localRepo repo InPlace
            inspect = inspectInPlace state
        Right head' <- gitIn repo ["rev-parse", "HEAD"]
        inspect Nothing repository >>= (@?= Right (ReadyToOpen "main" head'))
        doesDirectoryExist (state </> "locks") >>= (@?= False)
        Right held <- openRunWorktree state agent (knownWorkflowId "run-a") repository
        writeFile (repo </> "edited.txt") "x"
        inspect (Just (knownWorkflowId "run-a")) repository >>= (@?= Right (HeldByRun "main" head'))
        inspect (Just (knownWorkflowId "run-b")) repository >>= (@?= Left (CheckoutLocked "run-a"))
        inspect Nothing repository >>= (@?= Left (CheckoutLocked "run-a"))
        releaseRunWorktree state (knownWorkflowId "run-a") held
        inspect Nothing repository >>= (@?= Left CheckoutDirty)
        removePathForcibly (repo </> "edited.txt")
        _ <- gitIn repo ["checkout", "-q", "--detach"]
        inspect Nothing repository >>= (@?= Left DetachedHead),
      testCase "one answer grants several repositories, and a repeated batch asks only for the rest" $ withDirectory \state -> do
        store <- either (fail . show) pure =<< openGrantStore state
        asked <- newIORef []
        recorded <- newIORef []
        let named name = testLocalRepository (repositoryId ("mori://test/" <> name)) "HEAD" ("/repos/" <> Text.unpack name)
            repositories = named "a" SeparateWorktree :| [named "b" InPlace, named "a" SeparateWorktree, named "c" SeparateWorktree]
            ask yes request = modifyIORef' asked (<> [request]) >> pure yes
            record failing grant
              | repositoryIdText grant.repository == failing = pure (Left "disk full")
              | otherwise = modifyIORef' recorded (<> [repositoryIdText grant.repository]) >> pure (Right ())
            stored = either (fail . show) (pure . length) =<< store.list
        declined <- confirmGrants (ask False) store (record "") fixtureDecl repositories
        either (.reason) (const (GrantUnavailable "granted")) declined @?= OperatorDeclined
        stored >>= (@?= 0)
        partial <- confirmGrants (ask True) store (record "mori://test/c") fixtureDecl repositories
        case partial of
          Left BatchGrantFailure {stored = done, failedTarget, reason} -> do
            (repositoryIdText . (.repository) <$> done) @?= ["mori://test/a", "mori://test/b"]
            failedTarget @?= Just (repositoryId "mori://test/c")
            reason @?= GrantUnavailable "disk full"
          Right _ -> assertFailure "the third grant was not recorded"
        modifyIORef' asked (const [])
        Right granted <- confirmGrants (ask True) store (record "") fixtureDecl repositories
        ((\grant -> (repositoryIdText grant.repository, grant.placement)) <$> NonEmpty.toList granted) @?= [("mori://test/a", SeparateWorktree), ("mori://test/b", InPlace), ("mori://test/c", SeparateWorktree)]
        readIORef asked >>= \case
          [request] -> do
            assertBool (Text.unpack request) ("mori://test/c" `Text.isInfixOf` request)
            assertBool (Text.unpack request) (not ("mori://test/a" `Text.isInfixOf` request))
          other -> assertFailure (show other)
        readIORef recorded >>= (@?= ["mori://test/a", "mori://test/b", "mori://test/c"])
        -- Nothing is missing now, so nothing is asked.
        _ <- confirmGrants (\_ -> assertFailure "asked again") store (record "") fixtureDecl repositories
        let request = renderGrantRequests (requestedGrant fixtureDecl <$> (named "a" SeparateWorktree :| [named "b" InPlace]))
        assertBool (Text.unpack request) (all (`Text.isInfixOf` request) ["repositories 2", "mori://test/a (/repos/a), separate worktree", "mori://test/b (/repos/b), in place"])
        Text.count "budget" request @?= 1
    ]
  where
    request sh root arguments seconds bytes =
      LaunchRequest
        { program = sh,
          arguments,
          directory = worktreeRoot root,
          inherit = [],
          deadline = either (error . Text.unpack) id (mkLaunchDeadline seconds),
          outputLimit = either (error . Text.unpack) id (mkOutputLimit bytes)
        }

agent :: AgentName
agent = either (error . Text.unpack) id (mkAgentName "local-maintainer")

-- | An allow-all, in-memory-recorded workspace over a test repository.
fixtureWorkspace :: FilePath -> FilePath -> IO LocalWorkspace
fixtureWorkspace repo state = do
  (record, _) <- memoryRecord
  git <- maybe (assertFailure "no git" >> undefined) pure =<< resolveProgram "git"
  approvals <- either (fail . show) pure =<< pure (Right emptyApprovals :: Either String LocalApprovals)
  store <- either (fail . show) pure =<< openGrantStore state
  grant <- either (fail . show) pure =<< resolveGrant (Interactive (\_ -> pure True)) approvals store (\_ -> pure (Right ())) CentralSite fixtureDecl (localRepo repo SeparateWorktree)
  pure
    LocalWorkspace
      { stateDirectory = state,
        agent,
        principal = declarationCoordinate "principal_local_maintainer",
        repository = localRepo repo SeparateWorktree,
        grant,
        authority = allowAllForTests,
        record,
        tier = unspecifiedTier,
        launcher = hostProcessLauncher,
        git
      }

-- | A coding-agent step admitted in a fresh run worktree, and its runner.
-- | How many times a gate over one canned step asks.
gateAsks :: Canned -> Playbook.PlaybookStep -> Playbook.Expectation -> Int
gateAsks world source expect =
  length (snd (runCanned world (pinned bundle) Null)).asks
  where
    bundle = Playbook.Bundle {main = "m", playbooks = [Playbook.Playbook {name = "m", steps = [source, Playbook.Gate {id = "g", prompt = "?", checks = [Playbook.Check {label = "c", step = "s", expect}], ask = Playbook.OnFailure}]}]}

rebased :: Text -> CodingAgentAdmission -> CodingAgentAdmission
rebased commit CodingAgentAdmission {base = _, ..} = CodingAgentAdmission {base = commit, ..}

-- | An outcome as a replay reads it from the journal.
decodedAgain :: (Aeson.ToJSON a, Aeson.FromJSON a) => a -> IO a
decodedAgain value = either assertFailure pure (Aeson.eitherDecode (Aeson.encode value))

admitted :: FilePath -> FilePath -> Text -> IO (CodingAgentRunner, CodingAgentAdmission)
admitted repo state key = do
  workspace <- fixtureWorkspace repo state
  let runner = localCodingAgentRunner LocalCodingAgentConfig {launcher = "/nonexistent", gate = "/nonexistent"} workspace
      requested =
        CodingAgentStep
          { provider = ClaudeCode,
            prompt = checked (mkCodingAgentPrompt "Fix it"),
            access = EditWorkspace,
            model = Nothing,
            effort = Nothing,
            deadlineMinutes = checked (mkDeadlineMinutes 5),
            skills = []
          }
  admission <-
    runner.admit CodingAgentStepInput {parent = "run-settle", generation = 0, key = declarationCoordinate key, agent, identity = compatibilityIdentity agent, step = requested, payload = Null, repository = Nothing, tools = []}
      >>= either (assertFailure . show) pure
  pure (runner, admission)
  where
    checked = either (error . Text.unpack) id

claudeEnvelope :: Text -> Value
claudeEnvelope answer =
  object
    [ "outcome" .= ("ran" :: Text),
      "exitCode" .= (0 :: Int),
      "stdout" .= Text.Encoding.decodeUtf8Lenient (LazyByteString.toStrict (Aeson.encode [object ["type" .= ("result" :: Text), "result" .= answer]]))
    ]

fixtureDecl :: AgentDecl
fixtureDecl =
  AgentDecl
    { name = agent,
      description = "",
      trigger = Event {eventType = declarationCoordinate "local.maintenance.requested"},
      behavior = Skill {path = declarationCoordinate "agents/skills/local-maintainer"},
      delegates = [],
      execution = Nothing,
      repositoryEvidence = Nothing,
      validatedCommit = Nothing,
      harness = Nothing,
      decisionModels = [],
      delegationBudget = Nothing,
      sanctionedProfile = Nothing,
      capabilityOverlays = [],
      tools = [],
      outputs = [],
      identity = Nothing,
      memory = defaultMemoryPolicy,
      enabled = agentEnablement True,
      expertise = [],
      routing = Nothing
    }

field :: Text -> Value -> Maybe Value
field name = \case
  Object o -> KeyMap.lookup (Key.fromText name) o
  _ -> Nothing

isLeft' :: Either a b -> Bool
isLeft' = either (const True) (const False)

localRepo :: FilePath -> WorkspacePlacement -> LocalRepository
localRepo = testLocalRepository (repositoryId "mori://test/local-host") "HEAD"

withDirectory :: (FilePath -> IO a) -> IO a
withDirectory use = do
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let root = temporary </> ("shikigami-local-host-spec-" <> show unique)
  removePathForcibly root
  createDirectoryIfMissing True root
  result <- use root
  removePathForcibly root
  pure result

withRepository :: (FilePath -> FilePath -> IO a) -> IO a
withRepository use = withDirectory \root -> do
  let repo = root </> "repo"
      state = root </> "state"
  createDirectoryIfMissing True repo
  mapM_
    (\arguments -> gitIn repo arguments >>= either (assertFailure . Text.unpack) (const (pure ())))
    [["init", "-q", "-b", "main"], ["config", "user.email", "test@example.invalid"], ["config", "user.name", "Test"], ["commit", "-q", "--allow-empty", "-m", "initial"]]
  use repo state
