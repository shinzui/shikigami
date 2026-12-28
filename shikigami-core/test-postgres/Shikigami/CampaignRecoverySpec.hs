-- | Drive the real gated-review bundle using two disposable repositories.
-- Only the external vendor, notification sink and inline output are fixtures.
module Shikigami.CampaignRecoverySpec (tests) where

import Control.Concurrent (threadDelay)
import Control.Exception (bracket, try)
import Control.Lens ((&), (.~))
import Control.Monad
import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson qualified as A
import Data.Aeson.KeyMap qualified as Fields
import Data.ByteString.Lazy qualified as Bytes
import Data.Generics.Labels ()
import Data.IORef
import Data.List (isPrefixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (addUTCTime, getCurrentTime)
import Effectful qualified
import Keiro.Timer qualified as Timer
import Keiro.Workflow qualified as K
import Keiro.Workflow.Awakeable qualified as Awake
import Keiro.Workflow.Awakeable.Schema qualified as Promises
import Keiro.Workflow.Child qualified as Child
import Keiro.Workflow.Child.Schema qualified as Links
import Keiro.Workflow.Sleep (runWorkflowTimerWorker)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Kioku.Id (idText)
import Kioku.Memory qualified as Memory
import Kioku.Memory.ReadModel (MemoryRow (..))
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Shikigami.Agent.Approval qualified as Review
import Shikigami.Agent.Approval.Workflow qualified as Approval
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Run (AgentRunResult (..))
import Shikigami.Agent.RunJob (RunJob (..), runJobWorkflowId)
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.AgentRun.Outcome qualified as Outcome
import Shikigami.AgentRun.Status qualified as Status
import Shikigami.AgentWorkflowSpec qualified as Fixture
import Shikigami.App
import Shikigami.Authority (allowAllForTests, denyAll)
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.CodingAgent.Local
import Shikigami.CodingAgent.Types qualified as CodingTypes
import Shikigami.CodingAgent.Workflow qualified as Coding
import Shikigami.DeclaredTool.Local
import Shikigami.DeclaredTool.Workflow qualified as Tool
import Shikigami.Duration (remainingDuration)
import Shikigami.Memory.Access (shikigamiMemorySpace)
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Output qualified as Output
import Shikigami.Process.Attempt (AttemptResult (..), UncertainReason (..))
import Shikigami.Record (memoryRecord, unspecifiedTier)
import Shikigami.RecoveryBoundary
import Shikigami.Repository (repositoryId)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Grant (Interaction (..), openGrantStore, resolveGrant)
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import Shikigami.Workflow.Versioning (shikigamiWorkflowRunOptions)
import Shikigami.Workspace.Local.Adapters (LocalWorkspace (..))
import Shikigami.Workspace.Local.Launcher (hostProcessLauncher)
import Shikigami.Workspace.SiteValue (WorkspaceSite (..))
import System.Directory
import System.Environment (lookupEnv)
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

data Scenario = Approve | Passing | Decline | Expire | Revoked | Lost | Stranded Int deriving stock (Show, Eq)

reviewName :: Int -> FilePath
reviewName = T.unpack . Review.reviewRequestIdText . reviewId

parentStep :: Text -> Point
parentStep = Journal Agent.agentRunWorkflowName runId

codingId :: Int -> K.WorkflowId
codingId i = Coding.codingAgentChildId (unWorkflowId runId) 0 (declarationCoordinate (stepKey i "improve"))

stepKey :: Int -> Text -> Text
stepKey i label = "each-repository." <> T.pack (show i) <> "." <> label

-- The two journal writes surrounding each child have different owners.
-- Registration precedes the parent spawn record. Completion and the parent's
-- result wake are separate, with the link and wake committed together.
matrix :: [(String, Point)]
matrix =
  [("contract", parentStep "outcome-contract"), ("bundle", parentStep "playbook-admission"), ("recall", parentStep "recall-playbook-learnings")]
    <> concatMap repository [0, 1]
    <> [ ("verdict", parentStep "run-outcome"),
         ("outputs", parentStep "resolve-outputs"),
         ("sinks", parentStep "dispatch-sinks"),
         ("inline", External outputKey),
         ("delivery", parentStep "deliver-outputs"),
         ("learning", parentStep "record"),
         ("session", parentStep "complete"),
         ("finish", parentStep "record-finish"),
         ("terminal", parentStep K.completedStepName)
       ]
  where
    repository i =
      let prefix = show i <> "-"
          tool label = Tool.declaredToolChildId (unWorkflowId runId) 0 (declarationCoordinate (stepKey i label))
          child label name wid ingest body =
            [ (prefix <> label <> "-" <> key, point)
            | (key, point) <-
                [("spawn", parentStep (Child.childSpawnStepName wid)), ("input", Journal name wid ingest)]
                  <> body (Journal name wid)
                  <> [("done", Journal name wid K.completedStepName), ("wake", parentStep (Child.childResultStepName wid))]
            ]
          launched wid settlement step =
            [ ("admit", step "admit"),
              ("intent", Intent wid),
              ("effect", Effect wid),
              ("receipt", step "attempt")
            ]
              <> settlement
              <> [("settle", step "settle")]
          probe label = child (T.unpack label) Tool.declaredToolStepWorkflowName (tool label) "ingest-declared-tool-step" (launched (tool label) [])
          review = Review.approvalWorkflowId (reviewId i)
       in child
            "coding"
            Coding.codingAgentStepWorkflowName
            (codingId i)
            "ingest-coding-agent-step"
            (launched (codingId i) [("commit", Commit (codingId i))])
            <> probe "tree-after"
            <> probe "branch"
            <> child
              "review"
              Approval.approvalWorkflowName
              review
              "ingest-approval"
              ( \step ->
                  [("token", step "awkid:decision"), ("ask", External (reviewName i)), ("notification", step "notify"), ("answer", Answer review)]
              )

tests :: DatabaseFixture -> IO TestTree
tests database = do
  full <- (== Just "1") <$> lookupEnv "SHIKIGAMI_CAMPAIGN_FULL"
  let answer i = Answer (Review.approvalWorkflowId (reviewId i))
      controls =
        [ sample "approved control" Approve [],
          sample "passing without ask" Passing [],
          sample "two restarts" Approve [Cut Before (answer 0), Cut After (answer 1)],
          sample "declined" Decline [],
          sample "timeout" Expire [],
          sample "revoked" Revoked [],
          sample "lost mutation receipt" Lost [],
          ledgerMutation
        ]
      adversity =
        [ sample "decline after signal" Decline [Cut After (answer 0)],
          sample "timeout before propagation" Expire [Cut Before (parentStep (Child.childResultStepName (Review.approvalWorkflowId (reviewId 0))))],
          sample "revocation before admission journal" Revoked [Cut Before (Journal Coding.codingAgentStepWorkflowName (codingId 0) "admit")],
          sample "lost mutation before journal" Lost [Cut Before (Journal Coding.codingAgentStepWorkflowName (codingId 0) "attempt")]
        ]
      cases =
        [ sample (label <> " " <> show side) (scenario side target) [Cut side target]
        | (label, target) <- matrix,
          full || label `elem` ["0-review-answer", "inline"],
          side <- [Before, After]
        ]
  pure (testGroup "CampaignRecovery" (controls <> cases <> (if full then adversity else [])))
  where
    scenario After (Intent wid) = Stranded (if wid == codingId 0 then 0 else if wid == codingId 1 then 3 else if "each-repository.0" `T.isInfixOf` unWorkflowId wid then index wid else 3 + index wid)
    scenario _ _ = Approve
    index wid = if "tree-after" `T.isSuffixOf` unWorkflowId wid then 1 else 2
    sample label scenario' cuts = testCase label $ withShikigamiFreshDatabase database \conn -> do
      let settings = defaultConnectionSettings conn
      temporary <- getTemporaryDirectory
      bracket (mkdtemp (temporary </> "campaign-")) removePathForcibly \root -> do
        tracer <- noopTracer
        let env = AppEnv settings tracer Nothing Nothing
        schedule <- newIORef cuts
        progress <- newIORef "starting"
        result <- timeout 90000000 (exercise root env scenario' schedule progress)
        when (result == Nothing) do
          lastStep <- readIORef progress
          remaining <- readIORef schedule
          assertFailure (lastStep <> " pending " <> show remaining)

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure

run :: AppEnv -> Effectful.Eff AppEffects a -> IO a
run env action = runAppIO env action >>= right

exercise :: FilePath -> AppEnv -> Scenario -> Schedule -> IORef String -> IO ()
exercise root env scenario schedule progress = do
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
      job = Fixture.job & #triggerPayload .~ object ["repositories" .= names, "branch" .= (if scenario == Passing then "HEAD" else "missing-revision" :: Text)]
  runJobWorkflowId job @?= runId
  writeFile launcher script
  setFileMode launcher 0o700
  hosts <- zipWithM (workspace state campaign) names [root </> "first", root </> "second"]
  let host repo = maybe (error ("unexpected repository " <> show repo)) id (repo >>= \name -> lookup name (zip names hosts))
  let succeeds = scenario `elem` [Approve, Passing]
      (childCount, reviewCount, commitCount, launchCount) = case scenario of
        Approve -> (8, 2, 2, 6)
        Passing -> (6, 0, 2, 6)
        Decline -> (4, 1, 1, 3)
        Expire -> (4, 1, 1, 3)
        Revoked -> (1, 0, 0, 0)
        Lost -> (1, 0, 0, 1)
        Stranded n -> (n + 1 + n `div` 3, n `div` 3, (n + 2) `div` 3, n)
      expectedReviews = [0 .. reviewCount - 1]
      coding :: Coding.CodingAgentRunners
      coding input = do
        let local = host input.repository
            chosen = if scenario == Revoked then local {authority = denyAll} else local
            real = localCodingAgentRunner (LocalCodingAgentConfig launcher launcher) chosen
        pure
          ( Right
              real
                { Coding.attempt = \a -> do
                    when (scenario == Lost) (writeFile (a.attemptDirectory </> "lose") "")
                    aroundAttempt schedule a.child a.attemptDirectory a.deadline (real.attempt a),
                  Coding.settle = \a result -> do
                    let point = Commit (knownWorkflowId a.child)
                        count n = git a.root ["rev-list", "--count", T.unpack a.base <> "..HEAD"] >>= (@?= n)
                    at schedule Before point (count "0\n")
                    outcome <- real.settle a result
                    at schedule After point (count "1\n")
                    pure outcome
                }
          )
      tools :: Tool.DeclaredToolRunners
      tools input = do
        let real = localDeclaredToolRunner launcher (host input.repository)
        pure (Right real {Tool.attempt = \a -> aroundAttempt schedule a.child a.attemptDirectory a.deadline (real.attempt a)})
      uncertain name wid reason = do
        journal <- run env (K.loadStepIndex name wid 0)
        Map.lookup "attempt" journal @?= Just (toJSON (GaveUp reason :: AttemptResult Value))
  originalCuts <- readIORef schedule
  let driver = withStore env.connectionSettings \store -> do
        behavior <- newBehaviorEnv
        let current = env {store = Just store}
            kind = either (error . show) id (Output.mkOutputKind "fixture.campaign")
            adapter = Output.inlineOutputAdapter kind (const (Right ())) \delivery -> do
              delivery.run @?= runId
              delivery.ordinal @?= 0
              record schedule root outputKey delivery.result
              pure (Right (Output.OutputReceipt "fixture.campaign" "fixture" "stored"))
            outputs = either (error . show) id (Output.mkOutputRegistry [adapter] (Output.DefaultOutput (Output.OutputDecl kind Null)))
            notifier = Approval.ApprovalNotifier (\_ _ _ _ -> pure ()) \review token _ request -> do
              journal <- run current (K.loadStepIndex Approval.approvalWorkflowName (Review.approvalWorkflowId review) 0)
              assertBool "notify sent a different token" (Map.lookup "awkid:decision" journal == Just (toJSON token))
              record schedule root (T.unpack (Review.reviewRequestIdText review)) request.context
              pure (Right ())
            deps =
              (Fixture.testDepsWithAgents current behavior Agent.defaultAgentRunHooks [campaign])
                { Agent.outputs = outputs,
                  Agent.approvalPolicy = Review.autoApprovePolicy (remainingDuration (if scenario == Expire then 1 else 900)),
                  Agent.approvalWorkflow = Approval.ApprovalWorkflowEnv notifier,
                  Agent.codingAgents = coding,
                  Agent.declaredTools = tools
                }
            options = shikigamiWorkflowRunOptions current
            drive :: Effectful.Eff AppEffects a -> IO a
            drive = run current . observe current schedule
            parent = drive (K.runWorkflowWith options Agent.agentRunWorkflowName runId (Agent.agentRunWorkflow deps (Just job)))
            children = run current (Links.lookupChildrenOfParent (unWorkflowId runId) (unWorkflowName Agent.agentRunWorkflowName))
            child row = do
              writeIORef progress (T.unpack row.childId)
              let wid = knownWorkflowId row.childId
                  name = knownWorkflowName row.childName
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
                          armAnswer schedule name wid (K.awakeableStepPrefix <> Awake.awakeableIdText aid)
                          let decision = if scenario == Decline then Review.Rejected "declined" else Review.Approved Null
                          if scenario == Expire
                            then do
                              threadDelay 1100000
                              now <- getCurrentTime
                              fired <- drive (runWorkflowTimerWorker Nothing now Review.approvalTimeoutFireAction)
                              assertBool "the deadline was delivered" (isJust fired)
                            else drive (Awake.signalAwakeable aid decision) >>= (@?= True)
                          drive (Awake.signalAwakeable aid decision) >>= (@?= False)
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
                K.Completed (Right AgentRunResult {sessionId, recordedMemId}) | succeeds -> do
                  Just mid <- pure recordedMemId
                  memories <- run current (Memory.getRowsBySession shikigamiMemorySpace sessionId) >>= right
                  map (.memoryId) memories @?= [idText mid]
                K.Completed (Left _) | not succeeds -> pure ()
                other -> assertFailure (show other)
        loop (16 :: Int)
        run current Promises.countPendingAwakeables >>= (@?= 0)
        rows <- children
        length rows @?= childCount
        mapM_ (\row -> row.status @?= Links.ChildCompleted) rows
      resume =
        try @Interrupted driver >>= \case
          Left (Interrupted cut) -> do
            writeIORef progress "interruption confirmed"
            witness env cut
            resume
          Right () -> pure ()
  resume
  readIORef schedule >>= (@?= [])
  let readJournal = run env (K.loadStepIndex Agent.agentRunWorkflowName runId 0)
  journal <- readJournal
  driver
  readJournal >>= (@?= journal)
  let stop = case scenario of
        Approve -> Nothing
        Passing -> Nothing
        Revoked -> Just (Outcome.Environment, stepKey 0 "improve")
        Lost -> Just (Outcome.Work, stepKey 0 "improve")
        Stranded n -> Just (Outcome.Work, stepKey (n `div` 3) (["improve", "tree-after", "branch"] !! (n `mod` 3)))
        _ -> Just (Outcome.Work, reviewKey 0)
      overridden = case scenario of Approve -> 2; Stranded n -> n `div` 3; _ -> 0
      expected = Outcome.playbookOutcome (fst <$> stop) (snd <$> stop) (if scenario == Passing then 2 else 0) overridden
  Map.lookup "run-outcome" journal @?= Just (toJSON expected)
  Map.member "complete" journal @?= succeeds
  Map.member "deliver-outputs" journal @?= succeeds
  withStore env.connectionSettings \store -> do
    Just view <- right =<< Status.deriveRunStatus store job.agentName runId
    view.outcome @?= Just expected
    view.lifecycle @?= if succeeds then Status.Succeeded else Status.Failed
  let output = outputKey
      visible = map reviewName expectedReviews <> [output | succeeds]
      repeated =
        [key | Cut After (External key) <- originalCuts]
          <> [output | Cut Before target <- originalCuts, target == parentStep "deliver-outputs"]
          <> [reviewName i | Cut Before (Journal _ wid "notify") <- originalCuts, i <- expectedReviews, Review.approvalWorkflowId (reviewId i) == wid]
  checkVisible root visible
  received <- doesFileExist (root </> "calls")
  calls <- if received then lines <$> readFile (root </> "calls") else pure []
  sort calls @?= sort (visible <> repeated)
  forM_ expectedReviews \i -> do
    let wid = Review.approvalWorkflowId (reviewId i)
    steps <- run env (K.loadStepIndex Approval.approvalWorkflowName wid 0)
    aid <- decode (steps Map.! "awkid:decision")
    -- Even a restart that missed the original signal acknowledgement must
    -- refuse a conflicting second resolution.
    run env (Awake.signalAwakeable aid (Review.Rejected "duplicate")) >>= (@?= False)
    let decision = case scenario of Decline -> Review.Rejected "declined"; Expire -> Review.TimedOut; _ -> Review.Approved Null
    Map.lookup (K.awakeableStepPrefix <> Awake.awakeableIdText aid) steps @?= Just (toJSON decision)
    context <- readJson (root </> reviewName i)
    field "step" context @?= String (reviewKey i)
    checkGate False (field "gate" context)
  when succeeds do
    result <- readJson (root </> output)
    steps <- decode @[Value] (field "steps" result)
    let gates = [step | step <- steps, field "checks" step /= Null]
    map (field "key") gates @?= map (String . reviewKey) [0, 1]
    forM_ gates (checkGate (scenario == Passing))
  present <- doesDirectoryExist (state </> "attempts")
  attempts <- if present then listDirectory (state </> "attempts") else pure []
  case scenario of
    Stranded n -> do
      let (i, kind) = n `divMod` 3
          key = stepKey i (if kind == 1 then "tree-after" else "branch")
          tool = Tool.declaredToolChildId (unWorkflowId runId) 0 (declarationCoordinate key)
      if kind == 0
        then uncertain Coding.codingAgentStepWorkflowName (codingId i) IntentWithoutLaunch
        else uncertain Tool.declaredToolStepWorkflowName tool IntentWithoutLaunch
    Lost -> do
      uncertain Coding.codingAgentStepWorkflowName (codingId 0) LauncherGoneWithoutResult
      journal' <- run env (K.loadStepIndex Coding.codingAgentStepWorkflowName (codingId 0) 0)
      Right admission <- decode @(Either CodingTypes.FailureReason Coding.CodingAgentAdmission) (journal' Map.! "admit")
      git admission.root ["rev-list", "--count", T.unpack admission.base <> "..HEAD"] >>= (@?= "0\n")
      readFile (admission.root </> "README.md") >>= (@?= "Clearer.\n")
    _ -> pure ()
  let stranded = case scenario of Stranded {} -> 1; _ -> 0
  length attempts @?= launchCount + stranded
  launches <- forM attempts \dir -> do
    let path = state </> "attempts" </> dir
    doesFileExist (path </> "intent.json") >>= (@?= True)
    launched <- doesFileExist (path </> "launch-count")
    when launched do
      readFile (path </> "launch-count") >>= (@?= "1")
      receipt <- Bytes.readFile (path </> "envelope.json")
      if scenario == Lost then receipt @?= Bytes.empty else void (right (A.eitherDecode @Value receipt))
    pure launched
  length (filter id launches) @?= launchCount
  forM_ [0 .. commitCount - 1] \i -> do
    let wid = codingId i
    steps <- run env (K.loadStepIndex Coding.codingAgentStepWorkflowName wid 0)
    Right admission <- right (A.eitherDecode @(Either CodingTypes.FailureReason Coding.CodingAgentAdmission) (A.encode (steps Map.! "admit")))
    git admission.root ["rev-list", "--count", T.unpack admission.base <> "..HEAD"] >>= (@?= "1\n")
    CodingTypes.Completed completed <- decode @CodingTypes.CodingAgentOutcome (steps Map.! "settle")
    headCommit <- T.strip . T.pack <$> git admission.root ["rev-parse", "HEAD"]
    completed.result @?= CodingTypes.Committed headCommit
    git admission.root ["diff", "--name-only", T.unpack admission.base, "HEAD"] >>= (@?= "README.md\n")
  timers <- right =<< run env (Timer.findPendingTimers (Timer.PendingTimerFilter (Just (unWorkflowName Approval.approvalWorkflowName)) Nothing) (Timer.PendingTimerPageRequest 50 Nothing))
  map (\row -> (row.timer.processManagerName, row.timer.correlationId)) timers.timers @?= []

-- Adjacent journal cuts also bracket the non-journal writes. Inspect their
-- owners from a new driver after the old pool has closed.
witness :: AppEnv -> Cut -> IO ()
witness env (Cut side (Journal name wid key)) = do
  let children = [(n, w) | (_, Journal n w label) <- matrix, "ingest-" `T.isPrefixOf` label]
      link (n, w) = run env (Links.lookupChild (unWorkflowId w) (unWorkflowName n))
      predecessors = "recall-playbook-learnings" : map (Child.childResultStepName . snd) children
  when (name == Agent.agentRunWorkflowName) do
    forM_ (zip predecessors children) \(prior, target@(_, w)) -> do
      when (key == prior && side == After) (link target >>= (@?= Nothing))
      when (key == Child.childSpawnStepName w) (link target >>= \row -> fmap (.status) row @?= Just Links.Running)
      when (key == Child.childResultStepName w) do
        row <- link target
        fmap (.status) row @?= Just (if side == Before then Links.Running else Links.ChildCompleted)
  when (name == Approval.approvalWorkflowName) do
    let checkTimers n = do
          page <- right =<< run env (Timer.findPendingTimers (Timer.PendingTimerFilter (Just (unWorkflowName name)) (Just (unWorkflowId wid))) (Timer.PendingTimerPageRequest 5 Nothing))
          length page.timers @?= n
    when (key == "notify" && side == After) (checkTimers 0)
    when (K.awakeableStepPrefix `T.isPrefixOf` key) do
      checkTimers 1
      journal <- run env (K.loadStepIndex name wid 0)
      aid <- decode (journal Map.! "awkid:decision")
      Just row <- run env (Promises.lookupAwakeable (Awake.awakeableIdToUuid aid))
      row.status @?= if side == Before then Promises.Pending else Promises.Completed
    when (key == K.completedStepName) (checkTimers 0)
witness _ _ = pure ()

outputKey :: FilePath
outputKey = "output-" <> T.unpack (unWorkflowId runId) <> "-0"

visibleEffects :: FilePath -> IO [FilePath]
visibleEffects root = sort . filter (\f -> any (`isPrefixOf` f) ["review_", "output-"]) <$> listDirectory root

checkVisible :: FilePath -> [FilePath] -> IO ()
checkVisible root expected = visibleEffects root >>= (@?= sort expected)

ledgerMutation :: TestTree
ledgerMutation = testCase "duplicate effects and conflicting callbacks are detected" do
  temporary <- getTemporaryDirectory
  bracket (mkdtemp (temporary </> "effect-")) removePathForcibly \root -> do
    schedule <- newIORef []
    let write = record schedule root outputKey
    write Null
    write Null
    checkVisible root [outputKey]
    conflict <- try @HUnitFailure (write (Bool False))
    assertBool "conflict accepted" (either (const True) (const False) conflict)
    copyFile (root </> outputKey) (root </> (outputKey <> ".duplicate"))
    mutation <- try @HUnitFailure (checkVisible root [outputKey])
    assertBool "second visible output accepted" (either (const True) (const False) mutation)

-- A logical receipt can be returned twice, but its content may not change.
record :: Schedule -> FilePath -> FilePath -> Value -> IO ()
record schedule root key payload = do
  let path = root </> key
  at schedule Before (External key) (doesFileExist path >>= (@?= False))
  appendFile (root </> "calls") (key <> "\n")
  exists <- doesFileExist path
  unless exists (Bytes.writeFile path (A.encode payload))
  readJson path >>= (@?= payload)
  at schedule After (External key) (readJson path >>= (@?= payload))

readJson :: FilePath -> IO Value
readJson path = Bytes.readFile path >>= right . A.eitherDecode

decode :: (A.FromJSON a) => Value -> IO a
decode = right . A.eitherDecode . A.encode

field :: A.Key -> Value -> Value
field key (Object fields) = maybe Null id (Fields.lookup key fields)
field _ _ = Null

checkGate :: Bool -> Value -> IO ()
checkGate passed value = do
  checks <- decode @[Value] (field "checks" value)
  map (field "label") checks @?= map String ["improve changed only README.md", "tree is clean", "branch exists"]
  map (field "passed") checks @?= map Bool [True, True, passed]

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
      "dir=$(dirname \"$file\")",
      "printf 1 >> \"$dir/launch-count\"",
      "hold() {",
      "  if [ -f \"$dir/stop\" ] && [ \"$(cat \"$dir/stop\")\" = \"$1\" ]; then",
      "    touch \"$dir/blocked\"",
      "    n=0; while [ ! -f \"$dir/release\" ]; do n=$((n+1)); [ $n -lt 2000 ] || exit 3; sleep 0.01; done",
      "  fi",
      "}",
      "hold Before",
      "if [ \"$1\" = unattended ]; then",
      "  printf 'Clearer.\\n' > README.md",
      "  touch \"$dir/effect\"; hold After",
      "  if [ -f \"$dir/lose\" ]; then exit 0; fi",
      "  echo '{\"outcome\":\"ran\",\"exitCode\":0}'",
      "else",
      "  out=$7; err=$9; shift 10; status=0",
      "  \"$@\" >\"$out\" 2>\"$err\" || status=$?",
      "  touch \"$dir/effect\"; hold After",
      "  printf '{\"exitCode\":%d,\"timedOut\":false,\"droppedBytes\":0,\"elapsedMs\":1}\\n' \"$status\"",
      "fi"
    ]
