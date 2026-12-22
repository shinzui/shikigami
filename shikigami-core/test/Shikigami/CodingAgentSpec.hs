module Shikigami.CodingAgentSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Either (isLeft, isRight)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), addUTCTime, fromGregorian)
import Shikigami.Agent.Decl (AgentDecl (..), codingAgentStepOf)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Principal (compatibilityIdentity)
import Shikigami.CodingAgent.Local (commitSubject, finalMessageOf)
import Shikigami.CodingAgent.Types
import Shikigami.CodingAgent.Workflow (CodingAgentStepInput (..))
import Shikigami.Process.Attempt
import Shikigami.Record (memoryRecord)
import Shikigami.Repository (repositoryId)
import Shikigami.Trust.LocalOperator.Approvals (LocalRepository (..), WorkspacePlacement (SeparateWorktree), testLocalRepository)
import Shikigami.Trust.LocalOperator.Grant (GrantRefusal (..), grantDigest, renderGrantRefusal)
import Shikigami.Trust.LocalOperator.Host (LocalOperatorPaths (..), grantFailure, queuedCodingAgents)
import Shikigami.Workspace.SiteValue (WorkspaceSite (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "CodingAgent"
    [ testCase "checked values refuse what the declaration may not say" do
        isLeft (mkCodingAgentPrompt "   ") @?= True
        isRight (mkCodingAgentPrompt "add a Haddock comment") @?= True
        -- One keiro-upgrade edge's guidance is 65 KB (FRIC-125).
        isRight (mkCodingAgentPrompt (Text.replicate 262144 "x")) @?= True
        isLeft (mkCodingAgentPrompt (Text.replicate 262145 "x")) @?= True
        isLeft (mkDeadlineMinutes 0) @?= True
        isLeft (mkDeadlineMinutes 721) @?= True
        isRight (mkDeadlineMinutes 720) @?= True
        isLeft (mkVendorModelId "") @?= True
        isLeft (mkVendorModelId "two words") @?= True,
      testCase "the example declaration decodes to a CodingAgent step and round-trips" do
        loaded <- loadAgent "../agents/coding-agent-example.dhall"
        case loaded of
          Left problem -> assertFailure (show problem)
          Right decl -> do
            fmap (.provider) (codingAgentStepOf decl.behavior) @?= Just ClaudeCode
            fmap (.access) (codingAgentStepOf decl.behavior) @?= Just EditWorkspace
            Aeson.decode (Aeson.encode decl) @?= Just decl,
      testGroup
        "recovery"
        [ testCase "a complete result is collected even with the launcher alive" $
            recoverAttempt (facts (Just intent) (Just record) (Envelope envelope) LauncherRunning 0) @?= Collect envelope,
          testCase "a live launcher inside the deadline is reattached" $
            recoverAttempt (facts (Just intent) (Just record) NoEnvelope LauncherRunning 0) @?= Reattach record,
          testCase "a live launcher past the deadline plus grace overran" $
            recoverAttempt (facts (Just intent) (Just record) NoEnvelope LauncherRunning 7200) @?= GiveUp LauncherOverran,
          testCase "an intent without a launch record is uncertain, never relaunched" $
            recoverAttempt (facts (Just intent) Nothing NoEnvelope LauncherAbsent 0) @?= GiveUp IntentWithoutLaunch,
          testCase "a gone launcher without a result is uncertain" $
            recoverAttempt (facts (Just intent) (Just record) NoEnvelope LauncherGone 0) @?= GiveUp LauncherGoneWithoutResult,
          testCase "a gone launcher with a partial result is unreadable" $
            recoverAttempt (facts (Just intent) (Just record) PartialEnvelope LauncherGone 0) @?= GiveUp UnreadableResult,
          testCase "nothing attempted launches fresh" $
            recoverAttempt (facts Nothing Nothing NoEnvelope LauncherAbsent 0) @?= (LaunchFresh :: RecoveryDecision Value)
        ],
      testCase "a worker's queued runner refuses what it cannot resolve before opening anything" do
        loaded <- loadAgent "../agents/coding-agent-example.dhall"
        decl <- either (assertFailure . show) pure loaded
        let paths = LocalOperatorPaths {approvalsFile = "/nonexistent/approvals.dhall", stateDirectory = "/nonexistent/state"}
            input repository agent =
              CodingAgentStepInput {parent = "run-q", generation = 0, key = declarationCoordinate "behavior", agent, identity = compatibilityIdentity agent, step = maybe (error "no step") id (codingAgentStepOf decl.behavior), payload = Aeson.Null, repository, tools = []}
            refusal = \case
              Left reason -> pure reason
              Right _ -> assertFailure "resolved a runner"
        (record, _) <- memoryRecord
        unnamed <- refusal =<< queuedCodingAgents paths record [decl] (input Nothing decl.name)
        case unnamed of
          WorkspaceUnavailable _ -> pure ()
          other -> assertFailure ("expected WorkspaceUnavailable, got " <> show other)
        unknown <- refusal =<< queuedCodingAgents paths record [] (input (Just "mori://shinzui/mina") decl.name)
        case unknown of
          TierRefused _ -> pure ()
          other -> assertFailure ("expected TierRefused, got " <> show other),
      testCase "the final message is read from Claude's event list and from Codex's event lines" do
        let envelope out = object ["outcome" .= ("ran" :: Text), "stdout" .= (out :: Text)]
            claude = "[{\"type\":\"system\"},{\"type\":\"result\",\"result\":\"Added one comment.\"}]"
            codex = "{\"type\":\"thread.started\"}\n{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"Reading.\"}}\n{\"type\":\"item.completed\",\"item\":{\"type\":\"command_execution\"}}\n{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"Created the file.\"}}\n{\"type\":\"turn.completed\"}\n"
        finalMessageOf (envelope claude) @?= "Added one comment."
        finalMessageOf (envelope codex) @?= "Created the file."
        finalMessageOf (envelope "plain text\nlast line\n") @?= "last line",
      testCase "a change is committed under the subject the agent proposed, or one naming its step" do
        let subject = commitSubject "keiro-modernization" "repos.0.modernize.blueprint-plans.1.apply"
        subject "Done.\n\nCommit: feat(deps): move to the Keiro 0.24 cohort\n" @?= "feat(deps): move to the Keiro 0.24 cohort"
        subject "**Commit:** `fix(server)!: map a compaction conflict to 503`\n{\"ok\": true}" @?= "fix(server)!: map a compaction conflict to 503"
        subject "Commit: first: one\nCommit: docs: the last one wins" @?= "docs: the last one wins"
        subject "Commit: moved the cohort" @?= "chore(keiro-modernization): repos.0.modernize.blueprint-plans.1.apply"
        subject ("Commit: feat: " <> Text.replicate 100 "x") @?= "chore(keiro-modernization): repos.0.modernize.blueprint-plans.1.apply"
        subject "no proposal" @?= "chore(keiro-modernization): repos.0.modernize.blueprint-plans.1.apply"
        commitSubject "a" "" "" @?= "chore(a): coding-agent step",
      testCase "outcomes keep their codec" do
        let outcome = Uncertain UncertainRun {reason = LauncherGoneWithoutResult, uncommitted = ChangeSummary [ChangedFile "src/A.hs" Modified] 0, launcherPid = Just 42}
        Aeson.decode (Aeson.encode outcome) @?= Just outcome
        outcomeLabel outcome @?= ("uncertain" :: Text)
        let missing = Failed (MissingGrant "no stored grant for this declaration on mori://test/a")
        Aeson.decode (Aeson.encode missing) @?= Just missing
        -- A journal written before MissingGrant holds the same refusal as a
        -- TierRefused, which stays a failure.
        Aeson.decode "{\"tag\":\"Failed\",\"contents\":{\"tag\":\"TierRefused\",\"contents\":\"no stored grant for this declaration on mori://test/a\"}}"
          @?= Just (Failed (TierRefused "no stored grant for this declaration on mori://test/a")),
      testCase "only an absent grant is a missing grant" do
        decl <- loadAgent "../agents/coding-agent-example.dhall" >>= either (assertFailure . show) pure
        let repository = testLocalRepository (repositoryId "mori://test/a") "HEAD" "/repo" SeparateWorktree
            refusal = NoStoredGrant (grantDigest decl repository) repository.identity CentralSite
        grantFailure refusal @?= MissingGrant (renderGrantRefusal refusal)
        forM_ [OperatorDeclined, RequestExceedsApproval mempty, GrantUnavailable "broken"] \other ->
          grantFailure other @?= TierRefused (renderGrantRefusal other)
    ]
  where
    start = UTCTime (fromGregorian 2026 11 15) 0
    intent = AttemptIntent {at = start}
    record = LaunchRecord {pid = 4242, startedAt = "Sun Nov 15 10:00:00 2026"}
    envelope = object ["outcome" .= ("ran" :: Text), "exitCode" .= (0 :: Int)]
    facts :: Maybe AttemptIntent -> Maybe LaunchRecord -> EnvelopeState Value -> LauncherState -> Integer -> AttemptFacts Value
    facts i l e state seconds =
      AttemptFacts {intent = i, launch = l, envelope = e, launcher = state, now = addUTCTime (fromInteger seconds) start, deadline = addUTCTime 1200 start}
