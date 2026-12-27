-- | Drive the real gated-review bundle using two disposable repositories.
-- Only the external vendor, notification sink and inline output are fixtures.
module Shikigami.CampaignRecoverySpec (tests) where

import Control.Exception (bracket, try)
import Control.Lens ((&), (.~))
import Control.Monad
import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson qualified as A
import Data.ByteString.Lazy qualified as Bytes
import Data.Generics.Labels ()
import Data.IORef
import Data.List (sort)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Effectful qualified
import Keiro.Timer qualified as Timer
import Keiro.Workflow qualified as K
import Keiro.Workflow.Awakeable qualified as Awake
import Keiro.Workflow.Awakeable.Schema qualified as Promises
import Keiro.Workflow.Child qualified as Child
import Keiro.Workflow.Child.Schema qualified as Links
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Shikigami.Agent.Approval qualified as Review
import Shikigami.Agent.Approval.Workflow qualified as Approval
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.RunJob (RunJob (..), runJobWorkflowId)
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.AgentRun.Outcome qualified as Outcome
import Shikigami.AgentWorkflowSpec qualified as Fixture
import Shikigami.App
import Shikigami.Authority (allowAllForTests)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.CodingAgent.Local
import Shikigami.CodingAgent.Types qualified as CodingTypes
import Shikigami.CodingAgent.Workflow qualified as Coding
import Shikigami.DeclaredTool.Local
import Shikigami.DeclaredTool.Workflow qualified as Tool
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Output qualified as Output
import Shikigami.Record (memoryRecord, unspecifiedTier)
import Shikigami.RecoveryBoundary
import Shikigami.Repository (repositoryId)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Grant (Interaction (..), openGrantStore, resolveGrant)
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import Shikigami.Workspace.Local.Adapters (LocalWorkspace (..))
import Shikigami.Workspace.Local.Launcher (hostProcessLauncher)
import Shikigami.Workspace.SiteValue (WorkspaceSite (..))
import System.Directory
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import System.Posix.Temp (mkdtemp)
import System.Process (readProcess)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit

runId :: K.WorkflowId
runId = runJobWorkflowId Fixture.job

reviewKey :: Int -> Text
reviewKey i = "each-repository." <> T.pack (show i) <> ".review"

reviewId :: Int -> Review.ReviewRequestId
reviewId i = Review.reviewRequestIdFor Agent.agentRunWorkflowName runId 0 ("flow-playbook-" <> reviewKey i)

tests :: DatabaseFixture -> IO TestTree
tests database =
  pure $
    testGroup
      "CampaignRecovery"
      [ sample "approved control" [],
        sample "before first answer" [Before],
        sample "after first answer" [After]
      ]
  where
    sample label answers = testCase label $ withShikigamiFreshDatabase database \conn -> do
      let settings = defaultConnectionSettings conn
      temporary <- getTemporaryDirectory
      bracket (mkdtemp (temporary </> "campaign-")) removePathForcibly \root -> do
        tracer <- noopTracer
        let env = AppEnv settings tracer Nothing Nothing
        result <- timeout 90000000 (exercise root env answers)
        result @?= Just ()

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure

run :: AppEnv -> Effectful.Eff AppEffects a -> IO a
run env action = runAppIO env action >>= right

exercise :: FilePath -> AppEnv -> [Side] -> IO ()
exercise root env answers = do
  original <- right =<< loadAgent "../agents/playbooks/gated-review-agent.dhall"
  bundle <- makeAbsolute "../agents/playbooks/gated-review.dhall"
  let campaign =
        original
          & #name .~ Fixture.job.agentName
          & #identity .~ Fixture.decl.identity
          & #behavior .~ case original.behavior of
            behavior@Playbook {} -> behavior {bundle = T.pack bundle}
            _ -> error "expected a playbook"
      state = root </> "state"
      launcher = root </> "launch"
      names = ["mori://test/first", "mori://test/second"] :: [Text]
      job = Fixture.job & #triggerPayload .~ object ["repositories" .= names, "branch" .= ("missing-revision" :: Text)]
  runJobWorkflowId job @?= runId
  writeFile launcher script
  setFileMode launcher 0o700
  hosts <- zipWithM (workspace state campaign) names [root </> "first", root </> "second"]
  let host repo = maybe (error ("unexpected repository " <> show repo)) id (repo >>= \name -> lookup name (zip names hosts))
  schedule <- newIORef []
  pending <- newIORef answers
  let driver = withStore env.connectionSettings \store -> do
        behavior <- newBehaviorEnv
        let current = env {store = Just store}
            kind = either (error . show) id (Output.mkOutputKind "fixture.campaign")
            adapter = Output.inlineOutputAdapter kind (const (Right ())) \delivery -> do
              record root ("output-" <> show delivery.ordinal) delivery.result
              pure (Right (Output.OutputReceipt "fixture.campaign" "fixture" "stored"))
            outputs = either (error . show) id (Output.mkOutputRegistry [adapter] (Output.DefaultOutput (Output.OutputDecl kind Null)))
            notifier = Approval.ApprovalNotifier (\_ _ _ _ -> pure ()) \review _ _ request -> do
              record root (T.unpack (Review.reviewRequestIdText review)) request.context
              pure (Right ())
            deps =
              (Fixture.testDepsWithAgents current behavior Agent.defaultAgentRunHooks [campaign])
                { Agent.outputs = outputs,
                  Agent.approvalWorkflow = Approval.ApprovalWorkflowEnv notifier,
                  Agent.codingAgents = \input -> pure (Right (localCodingAgentRunner (LocalCodingAgentConfig launcher launcher) (host input.repository))),
                  Agent.declaredTools = \input -> pure (Right (localDeclaredToolRunner launcher (host input.repository)))
                }
            options = shikigamiWorkflowRunOptions current
            drive :: Effectful.Eff AppEffects a -> IO a
            drive = run current . observe current schedule
            parent = drive (K.runWorkflowWith options Agent.agentRunWorkflowName runId (Agent.agentRunWorkflow deps (Just job)))
            children = run current (Links.lookupChildrenOfParent runId.unWorkflowId Agent.agentRunWorkflowName.unWorkflowName)
            child row = do
              let wid = K.WorkflowId row.childId
                  name = K.WorkflowName row.childName
                  runChild :: (A.ToJSON a) => Effectful.Eff (K.Workflow : AppEffects) a -> IO (K.WorkflowOutcome a)
                  runChild action = drive (Child.runChildWorkflow options name wid action)
              if name == Coding.codingAgentStepWorkflowName
                then void $ runChild (Coding.codingAgentStepWorkflow deps.codingAgents Nothing)
                else
                  if name == Tool.declaredToolStepWorkflowName
                    then void $ runChild (Tool.declaredToolStepWorkflow deps.declaredTools Nothing)
                    else do
                      name @?= Approval.approvalWorkflowName
                      let review = runChild (Approval.approvalWorkflow deps.approvalWorkflow Nothing)
                      review >>= \case
                        K.Completed {} -> pure ()
                        K.Suspended -> do
                          journal <- run current (K.loadStepIndex name wid 0)
                          aid <- right (A.eitherDecode @Awake.AwakeableId (A.encode (journal Map.! "awkid:decision")))
                          readIORef pending >>= mapM_ \side -> writeIORef schedule [Cut side (Journal name wid (K.awakeableStepPrefix <> Awake.awakeableIdText aid))]
                          writeIORef pending []
                          let answer = Awake.signalAwakeable aid (Review.Approved Null)
                          accepted <- drive answer
                          accepted @?= True
                          drive answer >>= (@?= False)
                          void review
                        _ -> assertFailure "approval did not park"
            loop n = do
              assertBool "campaign stalled" (n > 0)
              parent >>= \case
                K.Suspended -> do
                  active <- filter ((== Links.Running) . (.status)) <$> children
                  case active of
                    [row] -> child row
                    _ -> assertFailure ("expected one pending child " <> show (map (.childId) active))
                  loop (n - 1)
                K.Completed (Right _) -> pure ()
                other -> assertFailure (show other)
        loop (16 :: Int)
        run current Promises.countPendingAwakeables >>= (@?= 0)
        rows <- children
        length rows @?= 8
        mapM_ (\row -> row.status @?= Links.ChildCompleted) rows
      resume =
        try @Interrupted driver >>= \case
          Left _ -> resume
          Right () -> pure ()
  resume
  readIORef pending >>= (@?= [])
  readIORef schedule >>= (@?= [])
  driver
  journal <- run env (K.loadStepIndex Agent.agentRunWorkflowName runId 0)
  Map.lookup "run-outcome" journal @?= Just (toJSON (Outcome.playbookOutcome Nothing Nothing 0 2))
  asks <- filter (T.isPrefixOf "review_" . T.pack) <$> listDirectory root
  sort asks @?= sort [T.unpack (Review.reviewRequestIdText (reviewId i)) | i <- [0, 1]]
  attempts <- listDirectory (state </> "attempts")
  length attempts @?= 6
  forM_ attempts \dir -> readFile (state </> "attempts" </> dir </> "launch-count") >>= (@?= "1")
  forM_ [0, 1] \i -> do
    let wid = Coding.codingAgentChildId runId.unWorkflowId 0 (declarationCoordinate (T.dropEnd 6 (reviewKey i) <> "improve"))
    steps <- run env (K.loadStepIndex Coding.codingAgentStepWorkflowName wid 0)
    Right admission <- right (A.eitherDecode @(Either CodingTypes.FailureReason Coding.CodingAgentAdmission) (A.encode (steps Map.! "admit")))
    git admission.root ["rev-list", "--count", T.unpack admission.base <> "..HEAD"] >>= (@?= "1\n")
    git admission.root ["diff", "--name-only", T.unpack admission.base, "HEAD"] >>= (@?= "README.md\n")
  timers <- right =<< run env (Timer.findPendingTimers (Timer.PendingTimerFilter (Just Approval.approvalWorkflowName.unWorkflowName) Nothing) (Timer.PendingTimerPageRequest 50 Nothing))
  map (\row -> (row.timer.processManagerName, row.timer.correlationId)) timers.timers @?= []

record :: FilePath -> FilePath -> Value -> IO ()
record root key payload = do
  let path = root </> key
  appendFile (root </> "calls") (key <> "\n")
  doesFileExist path >>= \case
    True -> Bytes.readFile path >>= (@?= A.encode payload)
    False -> Bytes.writeFile path (A.encode payload)

git :: FilePath -> [String] -> IO String
git repo args = readProcess "git" (["-C", repo] <> args) ""

workspace :: FilePath -> AgentDecl -> Text -> FilePath -> IO LocalWorkspace
workspace state agent name repo = do
  createDirectory repo
  writeFile (repo </> "README.md") "Initial.\n"
  forM_ [["init", "-q", "-b", "main"], ["config", "user.name", "Fixture"], ["config", "user.email", "fixture@example.invalid"], ["add", "README.md"], ["-c", "commit.gpgsign=false", "commit", "-qm", "chore: create fixture"]] (void . git repo)
  (logbook, _) <- memoryRecord
  Just program <- resolveProgram "git"
  store <- right =<< openGrantStore state
  let local = testLocalRepository (repositoryId name) "HEAD" repo SeparateWorktree
  grant <- right =<< resolveGrant (Interactive (\_ -> pure True)) emptyApprovals store (\_ -> pure (Right ())) CentralSite agent local
  pure (LocalWorkspace state agent.name (declarationCoordinate "principal_local_maintainer") local grant allowAllForTests logbook unspecifiedTier hostProcessLauncher program)

script :: String
script =
  unlines
    [ "#!/bin/sh",
      "set -eu",
      "if [ \"$1\" = unattended ]; then file=$6; else file=$7; fi",
      "printf 1 >> \"$(dirname \"$file\")/launch-count\"",
      "if [ \"$1\" = unattended ]; then",
      "  printf 'Clearer.\\n' > README.md",
      "  echo '{\"outcome\":\"ran\",\"exitCode\":0}'",
      "else",
      "  out=$7; err=$9; shift 10; status=0",
      "  \"$@\" >\"$out\" 2>\"$err\" || status=$?",
      "  printf '{\"exitCode\":%d,\"timedOut\":false,\"droppedBytes\":0,\"elapsedMs\":1}\\n' \"$status\"",
      "fi"
    ]
