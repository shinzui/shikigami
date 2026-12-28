-- | A playbook run is checked in full before its first step, and asks once for
-- everything it lacks (plan 154, M4).
module Shikigami.Agent.CampaignSpec (tests) where

import Control.Monad (forM_, when)
import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Keiro.Workflow (WorkflowId)
import Shikigami.Agent.Command.PlaybookAdmission
import Shikigami.Agent.Decl (AgentDecl (..))
import Shikigami.Agent.Loader (loadAgentFile)
import Shikigami.Agent.Preflight
import Shikigami.Agent.Scratch (withScratch)
import Shikigami.Capability.Overlay (mkCapabilityId)
import Shikigami.Playbook (Bundle (..), PinnedPlaybook (..), pinPlaybook)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Grant
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Site (WorkspaceSite (..))
import System.Directory (canonicalizePath, createDirectoryIfMissing, doesDirectoryExist, listDirectory, makeAbsolute)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (CreateProcess (..), proc, readCreateProcessWithExitCode, readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "campaign preflight"
    [ testCase "an unattended run refuses every missing grant with one command" $ withCampaign \campaign -> do
        refused <- admit campaign Unattended Map.empty (campaign.payload [campaign.a, campaign.b, campaign.a])
        problems <- either pure (const (assertFailure "admitted without grants")) refused
        let shown = Text.unlines problems
        assertBool (Text.unpack shown) (Text.count "shikigami local grants add" shown == 1)
        -- The run's own repository is not in the payload, so it needs --in.
        assertBool (Text.unpack shown) (all (`Text.isInfixOf` shown) ["--payload '", "--in " <> Text.pack campaign.home, "file://" <> Text.pack campaign.a, "file://" <> Text.pack campaign.b])
        nothingOpened campaign,
      testCase "one yes grants the run's repository and every target, and the checked bundle runs" $ withCampaign \campaign -> do
        asked <- newIORef (0 :: Int)
        let ask request = modifyIORef' asked (+ 1) >> assertBool (Text.unpack request) ("repositories 3" `Text.isInfixOf` request) >> pure True
        admitted <- admit campaign (Interactive ask) Map.empty (campaign.payload [campaign.a, campaign.b])
        readIORef asked >>= (@?= 1)
        case admitted of
          Right (ReadyToRun proposal load) -> do
            -- This bundle never reflects, so nothing can be proposed.
            proposal @?= Nothing
            loaded <- load campaign.run campaign.bundle
            fmap (.bundle.main) loaded @?= Right "two-repo-review"
            other <- load campaign.run "/elsewhere/bundle.dhall"
            assertBool "another bundle is refused for this run" (either (const True) (const False) other)
            unrelated <- load (knownWorkflowId "another-run") campaign.bundle
            fmap (.bundle.main) unrelated @?= Right "two-repo-review"
          Right NothingToCheck -> assertFailure "the run was not checked"
          Left problems -> assertFailure (show problems)
        again <- admit campaign Unattended Map.empty (campaign.payload [campaign.a, campaign.b])
        assertBool "granted now" (either (const False) (const True) again)
        nothingOpened campaign,
      testCase "a no grants nothing, and a hard failure is reported before any question" $ withCampaign \campaign -> do
        declined <- admit campaign (Interactive \_ -> pure False) Map.empty (campaign.payload [campaign.a])
        either (const True) (const False) declined @?= True
        campaign.host.store.list >>= (@?= Right [])
        let never _ = assertFailure "asked although the run cannot start" >> pure False
        refused <- admit campaign (Interactive never) Map.empty (campaign.payload [campaign.a, campaign.state </> "absent"])
        either (const True) (const False) refused @?= True,
      testCase "a dirty or held in-place checkout blocks the run and names its fix" $ withCampaign \campaign -> do
        forM_ [(campaign.home, SeparateWorktree), (campaign.a, InPlace)] \(path, placement) -> grantOn campaign path placement
        readiness <- checks campaign (campaign.payload [campaign.a]) (Just campaign.run)
        (renderCheck <$> readiness.blockers) @?= []
        writeFile (campaign.a </> "edited") "x"
        dirty <- checks campaign (campaign.payload [campaign.a]) (Just campaign.run)
        case dirty.blockers of
          [Check {problem = Just Problem {detail, fix}}] -> do
            assertBool (Text.unpack detail) ("uncommitted changes" `Text.isInfixOf` detail)
            assertBool (Text.unpack fix) (Text.pack campaign.a `Text.isInfixOf` fix)
          other -> assertFailure (show other)
        dirty.missing @?= [],
      testCase "an approvals entry that is too narrow is never replaced by a stored grant" $ withCampaign \campaign -> do
        grantOn campaign campaign.home SeparateWorktree
        grantOn campaign campaign.a SeparateWorktree
        schema <- makeAbsolute "../schema/LocalOperator.dhall"
        overlay <- either (assertFailure . show) pure (mkCapabilityId "workspace.edit")
        let file = campaign.state </> "approvals.dhall"
            wider = campaign.decl {capabilityOverlays = [overlay]} :: AgentDecl
        writeFile file ("let L = " <> schema <> " in L.Approvals::{ repositories = [ L.Repository::{ identity = \"mori://test/a\", source = Some \"" <> campaign.a <> "\" } ], agents = [ L.AgentApproval::{ agent = \"two-repo-review\", repository = \"mori://test/a\" } ] }")
        approvals <- loadLocalApprovals processCheckoutResolver file >>= either (assertFailure . show) pure
        readiness <- playbookRunChecks campaign.host {approvals} wider campaign.pinned (campaign.payload [campaign.a]) (Just (SelectByPath campaign.home)) Nothing
        case readiness.blockers of
          [Check {label, problem = Just _}] -> assertBool (Text.unpack label) ("mori://test/a" `Text.isInfixOf` label)
          other -> assertFailure (show other)
        -- Only the run's own repository could be confirmed.
        length readiness.missing @?= 1,
      testCase "a journaled admission is not checked again, and a changed declaration is refused" $ withCampaign \campaign -> do
        let journal entries = Map.fromList entries
            payload = campaign.payload [campaign.a]
        replayed <- admit campaign Unattended (journal [("playbook-admission", Null)]) payload
        case replayed of
          Right NothingToCheck -> pure ()
          _ -> assertFailure "a recorded admission was checked again"
        let changed = campaign.decl {description = "edited since"}
            never _ = assertFailure "asked for a conflicting declaration" >> pure False
        refused <- admit campaign (Interactive never) (journal [("lookup-agent", toJSON (Just changed))]) payload
        case refused of
          Left [problem] -> assertBool (Text.unpack problem) ("changed since this run started" `Text.isInfixOf` problem)
          _ -> assertFailure "a conflicting declaration was admitted"
        same <- admit campaign (Interactive \_ -> pure True) (journal [("lookup-agent", toJSON (Just campaign.decl))]) payload
        assertBool "an interrupted start is checked and admitted" (either (const False) (const True) same),
      testCase "the proposal note follows the grant on the bundle's repository" $ withCampaign \campaign -> do
        let reflecting repository = PinnedPlaybook {bundle = reflectingBundle, file = campaign.bundle, repository, relative = "bundle.dhall"}
            proposalFor pinned = (.proposal) <$> playbookRunChecks campaign.host campaign.decl pinned (campaign.payload []) (Just (SelectByPath campaign.home)) Nothing
        outside <- proposalFor (reflecting Nothing)
        outside @?= Just (KeptInReportOnly "the bundle is not in a Git repository")
        ungranted <- proposalFor (reflecting (Just campaign.b))
        case ungranted of
          Just (KeptInReportOnly reason) -> assertBool (Text.unpack reason) ("--placement separate-worktree" `Text.isInfixOf` reason)
          other -> assertFailure (show other)
        grantOn campaign campaign.b SeparateWorktree
        proposalFor (reflecting (Just campaign.b)) >>= \case
          Just (ProposedOnRunBranch _) -> pure ()
          other -> assertFailure (show other)
        grantOn campaign campaign.b InPlace
        proposalFor (reflecting (Just campaign.b)) >>= \case
          Just (CommittedInPlace _) -> pure ()
          other -> assertFailure (show other)
        proposalFor (reflecting (Just "/nonexistent")) >>= \case
          Just (ProposalUnavailable _) -> pure ()
          other -> assertFailure (show other),
      testCase "grants add refuses a piped confirmation, and doctor names the ungranted repository" $ withCampaign \campaign -> do
        let payload = LazyChar8.unpack (Aeson.encode (campaign.payload [campaign.a, campaign.b]))
            local arguments input = do
              inherited <- getEnvironment
              let isolated = [("XDG_CONFIG_HOME", campaign.state), ("XDG_STATE_HOME", campaign.state)]
              readCreateProcessWithExitCode (proc "shikigami-local" (arguments <> ["--set", "trust.local_operator.state_dir=" <> campaign.state, "--set", "database.connection_string=host=" <> campaign.state <> " dbname=absent connect_timeout=1"])) {cwd = Just campaign.home, env = Just (isolated <> filter (\(key, _) -> key `notElem` map fst isolated) inherited)} input
        forM_ [("-", payload <> "\n"), (payload, "y\n")] \(argument, input) -> do
          (code, _, err) <- local ["grants", "add", campaign.host.declaration, "--payload", argument] input
          code @?= ExitFailure 1
          assertBool err ("on a terminal" `isInfixOf` err)
        campaign.host.store.list >>= (@?= Right [])
        (none, _, noneErr) <- local ["grants", "add", campaign.host.declaration, "--payload", "{\"repositories\":[]}"] ""
        none @?= ExitFailure 1
        assertBool noneErr ("names no repository" `isInfixOf` noneErr)
        forM_ [campaign.home, campaign.a] \path -> grantOn campaign path SeparateWorktree
        (doctor, out, _) <- local ["doctor", "--agent-only", "--agent", campaign.host.declaration, "--payload", payload] ""
        doctor @?= ExitFailure 1
        assertBool out (("FAIL  two-repo-review: granted on file://" <> campaign.b) `isInfixOf` out)
        assertBool out (("ok    two-repo-review: granted on file://" <> campaign.a) `isInfixOf` out)
        nothingOpened campaign
    ]
  where
    reflectingBundle = case Aeson.fromJSON (object ["main" .= ("m" :: Text), "playbooks" .= [object ["name" .= ("m" :: Text), "steps" .= [object ["tag" .= ("Reflect" :: Text), "id" .= ("r" :: Text), "prompt" .= ("p" :: Text), "workspace" .= ("" :: Text)]]]]]) of
      Aeson.Success bundle -> bundle :: Bundle
      Aeson.Error problem -> error problem

data Campaign = Campaign
  { home :: !FilePath,
    a :: !FilePath,
    b :: !FilePath,
    state :: !FilePath,
    host :: !PreflightHost,
    decl :: !AgentDecl,
    bundle :: !FilePath,
    pinned :: !PinnedPlaybook,
    run :: !WorkflowId,
    payload :: !([FilePath] -> Value)
  }

admit :: Campaign -> Interaction -> Map Text Value -> Value -> IO (Either [Text] PlaybookAdmission)
admit campaign interaction journal payload =
  admitPlaybookRun campaign.host interaction (\_ -> pure (Right ())) campaign.decl PlaybookRun {runId = campaign.run, payload, repository = Just (SelectByPath campaign.home), journal}

checks :: Campaign -> Value -> Maybe WorkflowId -> IO PlaybookReadiness
checks campaign payload = playbookRunChecks campaign.host campaign.decl campaign.pinned payload (Just (SelectByPath campaign.home))

grantOn :: Campaign -> FilePath -> WorkspacePlacement -> IO ()
grantOn campaign path placement = do
  repository <- selectRepository processCheckoutResolver campaign.host.approvals (SelectByPath path) >>= either (assertFailure . show) pure
  confirmGrant (\_ -> pure True) campaign.host.store (\_ -> pure (Right ())) CentralSite campaign.decl (withPlacement placement repository) >>= either (assertFailure . show) (const (pure ()))

-- | A check opens no worktree and takes no lock.
nothingOpened :: Campaign -> IO ()
nothingOpened campaign = forM_ ["worktrees", "locks"] \name -> do
  exists <- doesDirectoryExist (campaign.state </> name)
  when exists (listDirectory (campaign.state </> name) >>= (@?= []))

-- | The two-repository example over three fresh repositories, with an empty
-- approvals file and grant store of its own.
withCampaign :: (Campaign -> IO a) -> IO a
withCampaign use = withScratch \scratch -> do
  root <- canonicalizePath scratch
  let repository name = do
        let path = root </> name
        forM_ [["init", "-q", "-b", "main", path], ["-C", path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "--allow-empty", "-m", "initial"]] \arguments -> do
          (code, _, err) <- readProcessWithExitCode "git" arguments ""
          when (code /= ExitSuccess) (assertFailure err)
        pure path
      state = root </> "state"
  createDirectoryIfMissing True state
  home <- repository "home"
  a <- repository "a"
  b <- repository "b"
  declaration <- makeAbsolute "../agents/playbooks/two-repo-review-agent.dhall"
  decl <- loadAgentFile declaration >>= either (assertFailure . show) pure
  bundle <- canonicalizePath "../agents/playbooks/two-repo-review.dhall"
  store <- openGrantStore state >>= either (assertFailure . show) pure
  let host = PreflightHost {approvals = emptyApprovals, store, stateDirectory = state, declaration}
      payload targets = object ["repositories" .= targets, "focus" .= ("x" :: Text)]
      run = knownWorkflowId "campaign-run"
  pinned <- pinPlaybook bundle >>= either (assertFailure . show) pure
  use Campaign {home, a, b, state, host, decl, bundle, pinned, run, payload}
