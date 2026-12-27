-- | The built @shikigami@ front door, run as a process.
--
-- External routes are pointed at small shell scripts named like the plane
-- binaries, through @SHIKIGAMI_LIBEXEC@: each prints the name it was invoked
-- under and its arguments. That proves the execution contract without making
-- this package's tests build the server.
module Shikigami.Agent.FrontDoorSpec (tests) where

import Control.Exception (bracket)
import Control.Monad (replicateM_)
import Data.Aeson (Value (..))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List (isInfixOf, isPrefixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time (getCurrentTime)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId (..))
import Kioku.Id (genSessionId, idText)
import Kioku.Session qualified as Session
import Kioku.Session.Domain (StartSessionData (..))
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Command.FrontDoor (Distribution (..), distributionFrontDoor, stockFrontDoor, stockLegacyVerbs)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity, resolveAgentIdentity, resolvedIdentityText)
import Shikigami.Agent.RunJob (RunRouteKind (..))
import Shikigami.AgentRun.Ledger qualified as Ledger
import Shikigami.AgentRun.RequestKey (parseRequestKey)
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Cli (executableNameString, mkProgramName, programNameString)
import Shikigami.App.Cli.FrontDoor (FrontDoor, Resolution (..), commandWordText, frontDoorRoutes, mkCommandWord, resolve)
import Shikigami.Behavior.Run (BehaviorEnv (..), newBehaviorEnv)
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Execution.AssignmentKey (assignmentIdFor, conversationAssignmentIdFor)
import Shikigami.Execution.Coordinate (executionDigest)
import Shikigami.Execution.Identity qualified as Identity
import Shikigami.Execution.Quantity (parseResourceAmount)
import Shikigami.Execution.Resources qualified as R
import Shikigami.Execution.Selection qualified as Selection
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Usage qualified as Facts
import Shikigami.Memory.Access (agentActor, shikigamiMemorySpace, shikigamiWriteContext)
import Shikigami.Memory.Scope (agentScope)
import Shikigami.Migrations.TestSupport (withShikigamiMigratedDatabase)
import Shikigami.Record (ActionRecord (..), RecordEvent (..), mkRecordEntry, mkRecordKind, postgresRecord, unspecifiedTier)
import Shikigami.RunEvidence.Catalog qualified as Catalog
import Shikigami.Trigger.Enqueue (addressedRunJob, ensureRunQueue)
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
    [ distributionTests,
      testCase "the stock table builds, with five planes and the 27 pinned legacy verbs" do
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
      testCase "the agent plane's commands answer help with no sibling executable" $ withFakes \run ->
        mapM_
          ( \command -> do
              (exit, out, _) <- run [("SHIKIGAMI_LIBEXEC", ""), ("PATH", "")] ["agent", command, "--help"]
              exit @?= ExitSuccess
              assertBool out (("Usage: shikigami agent " <> command <> " ") `isPrefixOf` out)
          )
          ["run", "behavior", "launch"],
      testCase "each native agent command applies its own role's configuration" $ withFakes \_ -> do
        frontDoor <- findExecutable "shikigami" >>= maybe (fail "Cabal must supply the built shikigami") pure
        let cleared = Just [("HOME", "/nonexistent"), ("XDG_CONFIG_HOME", "/nonexistent"), ("PATH", "/usr/bin:/bin")]
            checkConfig command = readCreateProcessWithExitCode (proc frontDoor ["agent", command, "--agent", "x", "--check-config"]) {env = cleared} ""
        -- The one-off behavior runner needs nothing; the durable runner needs
        -- a database and says so under the name the person typed.
        (behaviorExit, _, _) <- checkConfig "behavior"
        behaviorExit @?= ExitSuccess
        (runExit, runOut, runErr) <- checkConfig "run"
        runExit @?= ExitFailure 4
        assertBool (runOut <> runErr) ("shikigami agent run: database.connection_string is required" `isInfixOf` (runOut <> runErr)),
      testCase "a completion request past an external plane reaches its binary, rewritten" $ withFakes \run -> do
        (exit, out, _) <- run [] (completion 3 ["shikigami", "admin", "runs", "sh"])
        exit @?= ExitSuccess
        lines out
          @?= [ "invoked=shikigami admin",
                "arg=--bash-completion-index",
                "arg=2",
                "arg=--bash-completion-word",
                "arg=shikigami admin",
                "arg=--bash-completion-word",
                "arg=runs",
                "arg=--bash-completion-word",
                "arg=sh"
              ],
      testCase "usage completes offline on both owner routes" $ withFakes \run ->
        mapM_
          ( \owner -> do
              (exit, out, _) <- run [] (completion 3 ["shikigami", "local", owner, "us"])
              exit @?= ExitSuccess
              words out `sameSet` ["usage"]
          )
          ["runs", "conversations"],
      testCase "usage agrees across local processes, original HTTP ownership, rotation and epochs" $ withFakes \run ->
        withShikigamiMigratedDatabase \connection -> withStore (defaultConnectionSettings connection) \store -> do
          now <- getCurrentTime
          tracer <- noopTracer
          let app = AppEnv (defaultConnectionSettings connection) tracer Nothing Nothing
              readReport owner key report = do
                let invoke flags = run [("PG_CONNECTION_STRING", Text.unpack connection)] (["local", owner, "usage", Text.unpack key] <> flags)
                (exit, out, err) <- invoke ["--json"]
                assertBool err (exit == ExitSuccess)
                Aeson.eitherDecode (LazyChar8.pack out) @?= Right (Aeson.toJSON report)
                (code, body, _) <- invoke []
                code @?= ExitSuccess
                assertBool body ("Tokens  140 (2/" `isInfixOf` body)
          _ <- right =<< right =<< runAppIO app Catalog.registerProjectionCatalog
          agent <- right (mkAgentName "heartbeat")
          identity <- right (resolveAgentIdentity (compatibilityIdentity agent))
          let principal = resolvedIdentityText identity
          _ <- right =<< ensureRunQueue store.pool
          key <- right (parseRequestKey "usage")
          let job = addressedRunJob now (compatibilityIdentity agent) agent AgentWorkflowRoute (Aeson.object []) (Ledger.httpRunKey agent key)
          Ledger.Accepted accepted <- right =<< Ledger.acceptRunRequest store.pool job key (Ledger.callerAttribution "owner")
          let wid = accepted.runId
              rid = wid.unWorkflowId
              assignment = assignmentIdFor rid
          kind <- right (mkRecordKind "run.admitted")
          entry <- right (mkRecordEntry kind (Aeson.object []))
          _ <- right =<< (postgresRecord store.pool).append (RecordEvent now (Just wid) principal unspecifiedTier (Just agent) entry)
          base <- newBehaviorEnv
          catalog <- right (modelCatalog [])
          operation <- right (Identity.parseOperationId "turn")
          one <- right (parseResourceAmount 1)
          let register member = right =<< runStoreIO store (runTransaction (Facts.recordMember member))
              reserve owner = do
                selection <- right (Selection.resolveExecutionSelection owner catalog (Selection.defaultBinding base.model base.options) Nothing Nothing Nothing Nothing Nothing now)
                attempt <- Identity.newAttemptId
                let request = R.AttemptRequest attempt operation (Map.fromList [(R.ActiveWork, one), (R.ModelAttempts, one)]) R.AdmittedUnknownUsage
                Calls.NewCall receipt <- right =<< right =<< runStoreIO store (Calls.reserveSelectionCall selection (Calls.CallLimits Nothing Nothing Nothing Nothing Nothing) request (executionDigest "model") now)
                pure receipt
              outcome count =
                Calls.RecordedOutcome
                  Calls.CallTerminal
                  Map.empty
                  [R.Tokens, R.CostMicroUsd]
                  Nothing
                  Nothing
                  Nothing
                  (fmap (\n -> Facts.Observation 1 (Just n) (Just 0) (Just 0) (Just 0) Nothing (Just n) Nothing Nothing) count)
              finish receipt count = do
                R.Accepted <- right =<< right =<< runStoreIO store (Calls.finishSelectionCall receipt (outcome count))
                pure ()
          register (Facts.Member assignment rid "heartbeat" principal (Just rid) Nothing Nothing Nothing 0 Nothing Nothing True)
          first <- reserve assignment
          R.Accepted <- right =<< right =<< runStoreIO store (runTransaction (Calls.finishSelectionCallTx first (outcome (Just 999)) <* Tx.condemn))
          rolledBack <- right =<< Usage.readRunUsage store wid 0
          rolledBack.summary.uncertain @?= 1
          rolledBack.summary.sent @?= Nothing
          finish first (Just 100)
          reserve assignment >>= \r -> finish r (Just 40)
          reserve assignment >>= \r -> finish r Nothing
          report <- right =<< Usage.readRunUsage store wid 0
          report.summary.total @?= Usage.Measurement (Just 140) 2 3
          allowed <- right =<< Usage.readAuthorizedUsage store (Set.singleton ("owner", "heartbeat")) "owner" agent wid
          allowed @?= Just report.summary
          readReport "runs" rid report
          replicateM_ 98 (reserve assignment >>= \r -> finish r Nothing)
          page <- right =<< Usage.readRunUsage store wid 0
          page.next @?= Just 100
          length page.attempts @?= 100
          lastPage <- right =<< Usage.readRunUsage store wid 100
          lastPage.next @?= Nothing
          lastPage.summary @?= page.summary
          page.summary.total @?= Usage.Measurement (Just 140) 2 101
          Set.size (Set.fromList (map (.attempt) (page.attempts <> lastPage.attempts))) @?= 101
          (exit, output, err) <- run [("PG_CONNECTION_STRING", Text.unpack connection)] ["local", "runs", "usage", Text.unpack rid, "--offset", "100", "--json"]
          assertBool err (exit == ExitSuccess)
          Aeson.eitherDecode (LazyChar8.pack output) @?= Right (Aeson.toJSON lastPage)
          let turn previous epoch workflow message tokens = do
                sid <- genSessionId
                let start = StartSessionData {sessionId = sid, memorySpaceId = shikigamiMemorySpace, actorPrincipal = agentActor identity, ownerPrincipal = Nothing, agentId = principal, focus = "conversation", scope = agentScope identity, subjectRef = Just "conv", previousSessionId = previous, parentSessionId = Nothing, delegationDepth = 0, startedAt = now}
                    owner = conversationAssignmentIdFor workflow message
                _ <- right =<< right =<< runAppIO app (Session.startWithContext (shikigamiWriteContext identity) start)
                register (Facts.Member owner workflow "heartbeat" principal Nothing Nothing (Just "conv") (Just epoch) 0 (Just message) (Just (idText sid)) True)
                reserve owner >>= \r -> finish r (Just tokens)
                pure sid
          sid <- turn Nothing 0 "original" "first" 100
          _ <- turn (Just sid) 1 "reopened" "second" 40
          conversation <- right =<< Usage.readConversationUsage store "conv" 0
          conversation.summary.inventoryComplete @?= True
          conversation.summary.total @?= Usage.Measurement (Just 140) 2 2
          readReport "conversations" "conv" conversation
          -- Two turns refer to the same parent workflow. A shared child is visited once.
          let gap = conversationAssignmentIdFor "original" "after-gap"
              child = assignmentIdFor "delegate"
          register (Facts.Member gap "original" "heartbeat" principal Nothing Nothing (Just "conv") (Just 0) 2 (Just "after-gap") (Just (idText sid)) True)
          register (Facts.Member child "delegate" "heartbeat" principal (Just "delegate") (Just "original") Nothing Nothing 0 Nothing Nothing True)
          reserve child >>= \r -> finish r (Just 1)
          partial <- right =<< Usage.readConversationUsage store "conv" 0
          partial.summary.inventoryComplete @?= False
          partial.summary.total @?= Usage.Measurement (Just 141) 3 3,
      testCase "the standalone local executable also completes each inspection verb offline" do
        binary <- findExecutable "shikigami-local" >>= maybe (fail "missing shikigami-local") pure
        mapM_
          ( \(owner, verb) -> do
              (exit, out, err) <- readCreateProcessWithExitCode (proc binary (completion 2 ["shikigami-local", owner, take 2 verb])) {env = Just []} ""
              assertBool err (exit == ExitSuccess)
              words out `sameSet` [verb]
          )
          [("runs", "watch"), ("runs", "explain"), ("runs", "usage"), ("conversations", "usage")],
      testCase "watch completes offline without listing run ids" $ withFakes \run -> do
        (exit, out, _) <- run [] (completion 3 ["shikigami", "local", "runs", "wa"])
        exit @?= ExitSuccess
        words out `sameSet` ["watch"]
        (_, ids, _) <- run [] (completion 4 ["shikigami", "local", "runs", "watch", ""])
        words ids `sameSet` ["--json", "-h", "--help"],
      testCase "run explanations complete offline" $ withFakes \run -> do
        (exit, out, _) <- run [] (completion 3 ["shikigami", "local", "runs", "ex"])
        exit @?= ExitSuccess
        words out `sameSet` ["explain"],
      testCase "a completion request past the local plane is answered by its real parser" $ withFakes \run -> do
        (exit, out, _) <- run [] (completion 2 ["shikigami", "local", "ru"])
        exit @?= ExitSuccess
        words out `sameSet` ["run", "runs"],
      testCase "the front door completes the planes itself" $ withFakes \run -> do
        (_, out, _) <- run [] (completion 1 ["shikigami", "a"])
        lines out @?= ["agent", "admin", "api"],
      testCase "a plane that is not installed completes nothing and exits 0" $ withFakes \run -> do
        (exit, out, err) <- run [("SHIKIGAMI_LIBEXEC", ""), ("PATH", "")] (completion 2 ["shikigami", "api", "ru"])
        (exit, out, err) @?= (ExitSuccess, "", ""),
      testCase "completions SHELL and the built-in script option print the same script" $ withFakes \run -> do
        (_, viaVerb, _) <- run [] ["completions", "bash"]
        (_, viaOption, _) <- run [] ["--bash-completion-script", "/elsewhere/shikigami"]
        viaVerb @?= viaOption
        assertBool viaVerb ("_shikigami_completions" `isInfixOf` viaVerb),
      testCase "each script is valid syntax for its shell, where the shell is installed" $ withFakes \run ->
        mapM_
          ( \(shell, checker, flags) -> do
              (_, script, _) <- run [] ["completions", shell]
              found <- findExecutable checker
              case found of
                Nothing -> putStrLn ("skipped: " <> checker <> " is not installed")
                Just path -> do
                  (exit, _, err) <- readCreateProcessWithExitCode (proc path flags) script
                  assertBool (shell <> ": " <> err) (exit == ExitSuccess)
          )
          [("bash", "bash", ["-n"]), ("zsh", "zsh", ["-n"]), ("fish", "fish", ["--no-execute"])],
      testCase "a simulated Tab in bash offers run and runs" $ withFakes \run -> do
        (_, script, _) <- run [] ["completions", "bash"]
        frontDoor <- findExecutable "shikigami" >>= maybe (fail "Cabal must supply the built shikigami") pure
        let simulate =
              unlines
                [ "shikigami() { " <> show frontDoor <> " \"$@\"; }",
                  script,
                  "COMP_WORDS=(shikigami local ru); COMP_CWORD=2; _shikigami_completions",
                  "printf '%s\\n' \"${COMPREPLY[@]}\""
                ]
        (exit, out, err) <- readCreateProcessWithExitCode (proc "bash" ["-c", simulate]) ""
        assertBool err (exit == ExitSuccess)
        words out `sameSet` ["run", "runs"],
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

-- | A completion request in protocol form.
completion :: Int -> [String] -> [String]
completion index words' = ["--bash-completion-index", show index] <> concatMap (\word -> ["--bash-completion-word", word]) words'

sameSet :: [String] -> [String] -> IO ()
sameSet actual expected = sort actual @?= sort expected

-- | Run the built front door with fake plane binaries in @SHIKIGAMI_LIBEXEC@.
withFakes :: (([(String, String)] -> [String] -> IO (ExitCode, String, String)) -> IO a) -> IO a
withFakes action = do
  temporary <- getTemporaryDirectory
  -- Tasty runs cases concurrently, so each case has its own directory.
  bracket (mkdtemp (temporary </> "shikigami-front-door-spec-")) removePathForcibly \directory -> do
    mapM_ (fake directory) [("shikigami-admin", 0), ("shikigami-client", 0), ("shikigami-migrate", 7)]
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

-- | A distribution's table, built with a stand-in administration command that
-- records the name and arguments it ran under.
distributionTests :: TestTree
distributionTests =
  testGroup
    "distribution"
    [ testCase "the admin plane runs the distribution's command under the plane name" do
        (door, ran) <- distribution
        recorded <- ran (resolve door ["admin", "x"])
        recorded @?= Just ("dist admin", ["x"]),
      testCase "a stock legacy verb and a pack verb run it under the root name with every argument" do
        (door, ran) <- distribution
        stock <- ran (resolve door ["validate", "x"])
        stock @?= Just ("dist", ["validate", "x"])
        pack <- ran (resolve door ["--json", "machines", "list"])
        pack @?= Just ("dist", ["--json", "machines", "list"]),
      testCase "agent run is the distribution's native command" do
        (door, _) <- distribution
        case resolve door ["agent", "run", "--help"] of
          RunNative name _ arguments -> (programNameString name, arguments) @?= ("dist agent run", ["--help"])
          other -> assertFailure ("agent run did not resolve natively: " <> describe other),
      testCase "the inherited planes resolve as the stock ones, under the distribution's name" do
        (door, _) <- distribution
        mapM_
          ( \arguments ->
              describe (resolve door arguments) @?= renamed (describe (resolve stockFrontDoor arguments))
          )
          [["local", "runs", "list"], ["agent", "behavior", "--help"], ["api", "health"], ["db", "status"], ["lcoal"]],
      testCase "a pack verb named like a plane is refused" do
        verbs <- either (assertFailure . show) pure (traverse mkCommandWord ["local"])
        name <- either (assertFailure . show) pure (mkProgramName "dist")
        case distributionFrontDoor name "A distribution" Distribution {packs = [], admin = \_ _ -> pure (), packVerbs = Set.fromList verbs} of
          Left refusal -> assertBool (show refusal) ("local" `isInfixOf` show refusal)
          Right _ -> assertFailure "a pack verb named local was accepted"
    ]
  where
    distribution :: IO (FrontDoor, Resolution -> IO (Maybe (String, [String])))
    distribution = do
      record <- newIORef Nothing
      verbs <- either (assertFailure . show) pure (traverse mkCommandWord ["machines"])
      name <- either (assertFailure . show) pure (mkProgramName "dist")
      door <-
        either (assertFailure . show) pure $
          distributionFrontDoor name "A distribution" Distribution {packs = [], admin = \invoked arguments -> writeIORef record (Just (programNameString invoked, arguments)), packVerbs = Set.fromList verbs}
      let ran = \case
            RunNative invoked command arguments -> writeIORef record Nothing >> command invoked arguments >> readIORef record
            other -> assertFailure ("not a native command: " <> describe other)
      pure (door, ran)
    renamed = unwords . map (\word -> if word == "shikigami" then "dist" else word) . words

-- | A resolution without its command, for comparison.
describe :: Resolution -> String
describe = \case
  RunNative name _ arguments -> unwords ("native" : words (programNameString name) <> arguments)
  RunExternal name executable arguments -> unwords ("external" : executableNameString executable : words (programNameString name) <> arguments)
  ShowHelp path -> unwords ("help" : map (show . commandWordText) path)
  Refuse refusal -> "refuse " <> show refusal
  ShowVersion -> "version"
  ReportVersions _ -> "versions"
  PrintCompletions _ -> "completions"
  _ -> "other"

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure
