{-# LANGUAGE DataKinds #-}

module Shikigami.RepositoryEvidenceFixture
  ( repositoryWorker,
    withRepository,
    advanceBranch,
    removeBranch,
    restoreBranch,
    pauseWorker,
    driveWorker,
    resolutions,
    acquisitions,
    blobCalls,
    activeDirectory,
  )
where

import Control.Concurrent (threadDelay)
import Control.Lens ((&), (.~))
import Control.Monad (unless, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as JSON
import Data.Generics.Labels ()
import Data.IORef (atomicModifyIORef', newIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (StepName (..), WorkflowOutcome (..))
import Keiro.Workflow.Resume (ResumeSummary (..), resumeWorkflowsOnceUpTo)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Shikigami.Agent.Approval (autoApprovePolicy)
import Shikigami.Agent.Approval.Workflow (defaultApprovalWorkflowEnv)
import Shikigami.Agent.Decl (IdentityDecl (..), defaultDelegationBudget)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.RunFailure (agentRunFailureDetail)
import Shikigami.Agent.RunJob (RunJob (..))
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.App.Config (defaultAppConfig)
import Shikigami.Authority qualified as Authority
import Shikigami.Behavior.Run (newBehaviorEnv)
import Shikigami.Capability.Provider (emptyCapabilityRuntime)
import Shikigami.Directory (DirectoryHandle, Lifecycle (Active), PrincipalRecord (..), newDirectoryHandle, refreshDirectory, staticDirectorySource)
import Shikigami.Duration (parseDuration)
import Shikigami.Execution.Policy.Types (defaultHarnessPolicy)
import Shikigami.Flow (DecisionMode (StrictDecisions), FlowDef (..), LifecycleDiagram (..))
import Shikigami.Flow.Builtin (builtinPack)
import Shikigami.Flow.Decision (emptyDecisionServices)
import Shikigami.Flow.Pack (FlowPack (..), PackFlow, composeFlowRegistry, noPackMetrics, repositoryEvidenceFlow)
import Shikigami.Flow.RepositoryEvidence (readRepositoryFile)
import Shikigami.Flow.Routing (RoutingRuntime (..))
import Shikigami.Log qualified as Log
import Shikigami.Output (emptyOutputRegistry)
import Shikigami.Pack.Setting (noPackSettings)
import Shikigami.Repository.Evidence (EvidenceFile (..), EvidenceProvider (..), refusalCode)
import Shikigami.Repository.Evidence.Runtime (EvidenceHost (..))
import Shikigami.RuntimePolicy (DefaultModelRequirement (DefaultModelOptional))
import Shikigami.Sink (GrantSource (StaticGrants), defaultGrantTable)
import Shikigami.Workers.Config (configuredEvidenceHost)
import Shikigami.Workflow.Versioning (LeasedRun (..), shikigamiWorkflowResumeOptions)
import System.Directory (canonicalizePath, createDirectory)
import System.Environment (getExecutablePath)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (hFlush, hGetLine, stdout)
import System.Process (CreateProcess (..), StdStream (CreatePipe), callProcess, proc, readProcess, terminateProcess, waitForProcess, withCreateProcess)
import System.Timeout (timeout)
import Test.Tasty.HUnit (assertFailure, (@?=))

-- | The fixture process uses the worker's configured Git provider, recorded
-- authority and leased entry points. The hook parks after a receipt commits
-- and before Keiro can journal the corresponding step.
repositoryWorker :: String -> String -> FilePath -> FilePath -> IO ()
repositoryWorker mode database source jobFile =
  withStore (defaultConnectionSettings (Text.pack database)) \store -> do
    job <- right =<< JSON.eitherDecodeFileStrict jobFile
    tracer <- noopTracer
    runtime <- newBehaviorEnv
    directory <- activeDirectory
    flows <- right (composeFlowRegistry [builtinPack {flows = [reviewFlow (mode == "denied-path")]}])
    original <- right =<< loadAgent "../packs/flow-pack-examples/agents/repository-review.dhall"
    settings <- case JSON.fromJSON (policy source (if mode == "budget" then 14 else 15)) of
      JSON.Error problem -> fail problem
      JSON.Success configured -> pure configured
    checkedReads <- newIORef (0 :: Int)
    configured <- right =<< configuredEvidenceHost (defaultAppConfig & #repositoryEvidenceSettings .~ Just settings)
    let env = AppEnv (defaultConnectionSettings (Text.pack database)) tracer Nothing (Just store)
        declaration = original & #name .~ job.agentName & #identity .~ Just (IdentityDecl (declarationCoordinate "agent_heartbeat"))
        authorizer = case mode of
          "disabled" -> Authority.denyAll
          "deny-read" -> Authority.authority Authority.DecidedByFixture \principal action -> case action of
            Authority.UseCapability (Authority.InvokeTool tool) _ | Authority.toolNameText tool == "read" -> do
              ordinal <- atomicModifyIORef' checkedReads (\count -> (count + 1, count))
              if ordinal > 0 then pure (Left (Authority.PolicyDenied "fixture denies the remaining files")) else Authority.allowAllForTests.decide principal action
            _ -> Authority.allowAllForTests.decide principal action
          _ -> Authority.allowAllForTests
        deps =
          Agent.AgentRunDeps
            { appEnv = env,
              behaviorEnv = runtime,
              decisions = emptyDecisionServices,
              flows,
              actionAuthority = Authority.recordedIn Log.silentLogger Nothing store.pool authorizer,
              capabilities = emptyCapabilityRuntime,
              workspace = Nothing,
              repositoryEvidence = instrument source <$> configured,
              coordination = Nothing,
              objectives = Nothing,
              packMetrics = const noPackMetrics,
              workspaceCatalog = [],
              agents = [declaration],
              hooks = Agent.defaultAgentRunHooks {Agent.afterStepBody = pauseAtReceipt mode},
              codingAgents = Agent.noCodingAgents,
              declaredTools = Agent.noDeclaredTools,
              outputs = emptyOutputRegistry,
              approvalPolicy = autoApprovePolicy (either (error . show) id (parseDuration 30)),
              approvalWorkflow = defaultApprovalWorkflowEnv,
              runTimeout = either (error . show) id (parseDuration 30),
              harness = defaultHarnessPolicy,
              delegationBudget = defaultDelegationBudget,
              grants = StaticGrants defaultGrantTable,
              directory,
              routing = RoutingRuntime (\_ -> error "no routing in the evidence fixture") (\_ _ _ -> error "no routing in the evidence fixture"),
              packSettings = noPackSettings,
              deliveryPool = Just store.pool,
              logger = Log.silentLogger,
              resolveRunProfile = \_ _ -> fail "no sanctioned profile in the evidence fixture"
            }
    if mode == "resume" || mode == "file"
      then do
        report <- right =<< runAppIO env (resumeWorkflowsOnceUpTo 10 (shikigamiWorkflowResumeOptions env 30) (Agent.agentRunRegistry deps))
        unless (report.completed == 1) (fail ("repository worker did not complete: " <> show report))
      else do
        result <- right =<< Agent.runAgentRunWorkflowLeased deps job
        case result of
          Advanced (Completed (Right _)) | mode `notElem` ["budget", "disabled"] -> pure ()
          Advanced (Completed (Left failure)) | mode == "budget" -> agentRunFailureDetail failure @?= "total-bytes-exceeded"
          Advanced (Completed (Left failure)) | mode == "disabled" -> agentRunFailureDetail failure @?= "repository-evidence-authority-denied"
          _ -> fail ("repository worker did not complete: " <> show result)

reviewFlow :: Bool -> PackFlow
reviewFlow deniedPath =
  repositoryEvidenceFlow
    (FlowDef (declarationCoordinate "repository-review") (LifecycleDiagram "flowchart LR\n Admit --> Read --> Cite" []) [] DefaultModelOptional StrictDecisions)
    (map fst files)
    ( \_ -> do
        results <- traverse (uncurry readRepositoryFile) files
        pure case sequence results of
          Left refusal -> JSON.object ["refusal" .= refusalCode refusal]
          Right evidence -> JSON.object ["references" .= map (.reference) evidence]
    )
  where
    files =
      [ ("builtin-review-first", "reviews/first.md"),
        ("builtin-review-second", if deniedPath then "reviews/raw/private.md" else "reviews/second.md"),
        ("builtin-review-third", if deniedPath then "reviews/raw/missing.md" else "reviews/third.md")
      ]

pauseAtReceipt :: String -> StepName -> IO ()
pauseAtReceipt mode (StepName label) =
  when ((mode == "pin" && label == "repository-evidence-admission") || (mode == "file" && label == "repository-evidence-builtin-review-first")) do
    putStrLn "receipt-committed"
    hFlush stdout
    threadDelay 120_000_000
    fail "fixture worker was not stopped"

instrument :: FilePath -> EvidenceHost -> EvidenceHost
instrument source host =
  host
    { acquire = \locator -> do
        appendFile (source </> "acquisitions") "acquire\n"
        fmap (fmap instrumentProvider) (host.acquire locator)
    }
  where
    instrumentProvider provider =
      provider
        { resolve = \selector -> appendFile (source </> "resolutions") "resolve\n" >> provider.resolve selector,
          readFile = \repository path fileBytes remaining -> appendFile (source </> "blob-calls") "read\n" >> provider.readFile repository path fileBytes remaining
        }

activeDirectory :: IO DirectoryHandle
activeDirectory = do
  directory <- newDirectoryHandle (staticDirectorySource [PrincipalRecord (declarationCoordinate "agent_heartbeat") (declarationCoordinate "heartbeat") Active])
  _ <- right =<< refreshDirectory directory
  pure directory

policy :: FilePath -> Int -> JSON.Value
policy source totalBytes =
  JSON.object
    [ "repositories" .= [JSON.object ["identity" .= identity, "source" .= source]],
      "grants" .= [JSON.object ["agent" .= ("heartbeat" :: Text), "principal" .= ("agent_heartbeat" :: Text), "policy" .= ("review" :: Text)]],
      "policies"
        .= JSON.object
          [ "review"
              .= JSON.object
                [ "repository" .= identity,
                  "ref" .= ("refs/heads/main" :: Text),
                  "allow" .= (["reviews/"] :: [Text]),
                  "deny" .= (["reviews/raw/"] :: [Text]),
                  "limits" .= JSON.object ["files" .= (3 :: Int), "fileBytes" .= (6 :: Int), "totalBytes" .= totalBytes]
                ]
          ]
    ]
  where
    identity = "mori://fixture/review" :: Text

withRepository :: FilePath -> IO (FilePath, Text)
withRepository temporary = do
  source <- canonicalizePath temporary
  git source ["init", "-q", "-b", "main"]
  mapM_ (\name -> writeFile (source </> name) "") ["blob-calls", "resolutions", "acquisitions"]
  createDirectory (source </> "reviews")
  createDirectory (source </> "reviews" </> "raw")
  writeFile (source </> "reviews" </> "first.md") "one\n"
  writeFile (source </> "reviews" </> "second.md") "four\n"
  writeFile (source </> "reviews" </> "third.md") "three\n"
  writeFile (source </> "reviews" </> "raw" </> "private.md") "excluded sentinel"
  revision <- commit source
  writeFile (source </> "reviews" </> "first.md") "worktree-only sentinel"
  pure (source, revision)

advanceBranch :: FilePath -> String -> IO Text
advanceBranch source content = do
  writeFile (source </> "reviews" </> "first.md") content
  revision <- commit source
  writeFile (source </> "reviews" </> "first.md") "second worktree-only sentinel"
  pure revision

commit :: FilePath -> IO Text
commit source = do
  git source ["add", "--", "reviews"]
  git source ["-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null", "-c", "user.name=Evidence", "-c", "user.email=evidence@example.test", "commit", "-qm", "repository review fixture"]
  Text.strip . Text.pack <$> readProcess "git" ["-C", source, "rev-parse", "HEAD"] ""

removeBranch :: FilePath -> IO ()
removeBranch source = git source ["update-ref", "-d", "refs/heads/main"]

restoreBranch :: FilePath -> Text -> IO ()
restoreBranch source revision = git source ["update-ref", "refs/heads/main", Text.unpack revision]

git :: FilePath -> [String] -> IO ()
git source arguments = callProcess "git" (["-C", source] <> arguments)

resolutions, acquisitions, blobCalls :: FilePath -> IO Int
resolutions = countLines "resolutions"
acquisitions = countLines "acquisitions"
blobCalls = countLines "blob-calls"

countLines :: FilePath -> FilePath -> IO Int
countLines file source = length . lines <$> readFile (source </> file)

pauseWorker :: String -> Text -> FilePath -> RunJob -> IO ()
pauseWorker mode database source job = do
  command <- workerCommand mode database source job
  withCreateProcess command {std_out = CreatePipe} \_ output _ handle -> do
    pipe <- maybe (assertFailure "fixture pipe absent") pure output
    ready <- timeout 30_000_000 (hGetLine pipe)
    ready @?= Just "receipt-committed"
    terminateProcess handle
    _ <- waitForProcess handle
    pure ()

driveWorker :: String -> Text -> FilePath -> RunJob -> IO ()
driveWorker mode database source job = do
  command <- workerCommand mode database source job
  withCreateProcess command \_ _ _ handle ->
    timeout 30_000_000 (waitForProcess handle) >>= (@?= Just ExitSuccess)

workerCommand :: String -> Text -> FilePath -> RunJob -> IO CreateProcess
workerCommand mode database source job = do
  executable <- getExecutablePath
  let path = source </> "run-job.json"
  JSON.encodeFile path job
  pure (proc executable ["--repository-evidence-worker", mode, Text.unpack database, source, path])

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure
