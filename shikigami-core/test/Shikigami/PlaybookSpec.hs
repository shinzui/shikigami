-- | The playbook format and its checked loader (EP-4 of MasterPlan 22).
module Shikigami.PlaybookSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.List (nub)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text qualified as Text
import Effectful (runPureEff)
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.State.Static.Local (execState, modify, runState)
import Shikigami.Agent.Approval (ApprovalRequest (..))
import Shikigami.CodingAgent.Types (ChangeEvidence (..), ChangeSummary (..), ChangedFile (..), CodingAgentOutcome (..), CodingAgentProvider (ClaudeCode), CompletedRun (..), FailureReason (..), FileChange (Modified), ResultCommit (..), WorkspaceAccess (EditWorkspace))
import Shikigami.DeclaredTool.Workflow (ToolRun (..), ToolStepOutcome (..))
import Shikigami.Flow.Acknowledgement (Ack (..), Acknowledgement (..))
import Shikigami.Flow.Capability (Memory (..))
import Shikigami.Flow.CodingAgent (CodingAgent (..), unavailableCodingAgent)
import Shikigami.Flow.DeclaredTool (DeclaredTool (..), unavailableDeclaredTool)
import Shikigami.Playbook
import Shikigami.Playbook.Run (PlaybookAgent (..), Reflection (..), parseReflection, runPlaybook, stoppedByEnvironment)
import Shikigami.PlaybookHarness (Canned (..), Seen (..), canned, completed, outputField, pinned, runCanned, stepField)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "playbooks"
    [ testCase "the example bundle loads and prints its step tree" do
        loaded <- loadBundle "../agents/playbooks/two-repo-review.dhall"
        bundle <- either (assertFailure . show) pure loaded
        take 2 (renderStepTree bundle) @?= ["playbook two-repo-review", "  each-repository  for each repository in run.repositories run review-one"],
      testCase "validation names the step for every kind of error" do
        let step = CodingAgent {id = "fix", prompt = "Fix {{repo}}", workspace = "", deadlineMinutes = 5, skills = []}
            bundle =
              Bundle
                { main = "a",
                  playbooks =
                    [ Playbook {name = "a", steps = [RunPlaybook {id = "to-b", playbook = "b"}, RunPlaybook {id = "missing", playbook = "nowhere"}, step]},
                      Playbook {name = "b", steps = [RunPlaybook {id = "back", playbook = "a"}]}
                    ]
                }
        validateBundle bundle @?= [PlaybookCycle ["a", "b", "a"], UnknownSubPlaybook "a" "missing" "nowhere", UndefinedReference "a" "fix" "repo"]
        validateBundle bundle {main = "z"} @?= [UnknownMainPlaybook "z"],
      testCase "an item variable is visible inside its playbook, and run parameters everywhere" do
        let bundle =
              Bundle
                { main = "m",
                  playbooks =
                    [ Playbook {name = "m", steps = [ForEach {id = "each", items = Literal ["x", "y"], item = "repo", playbook = "one"}]},
                      Playbook {name = "one", steps = [CodingAgent {id = "fix", prompt = "Fix {{repo}} for {{run.focus}}", workspace = "{{repo}}", deadlineMinutes = 5, skills = []}]}
                    ]
                }
        validateBundle bundle @?= [],
      testCase "templates render run parameters and item variables" do
        renderTemplate (Map.fromList [("focus", "docs")]) (Map.fromList [("repo", "mina")]) "In {{repo}}, fix {{ run.focus }}." @?= "In mina, fix docs."
        templateReferences "a {{x}} b {{run.y}}" @?= ["x", "run.y"],
      testCase "{{learnings}} is always defined" do
        validateBundle Bundle {main = "m", playbooks = [Playbook {name = "m", steps = [Reflect {id = "r", prompt = "Given {{learnings}}", workspace = ""}]}]} @?= [],
      testCase "step-sourced items need an earlier step and never name a workspace" do
        let fanOut source = ForEach {id = "each", items = FromStep {step = source, at = "/packages", key = "name"}, item = "package", playbook = "one"}
            tool = Tool {id = "packages", tool = "mori", args = ["registry", "show"], deadlineMinutes = 1}
            inner workspace = Playbook {name = "one", steps = [CodingAgent {id = "fix", prompt = "Look at {{package}} ({{package.path}})", workspace, deadlineMinutes = 5, skills = []}]}
            bundle steps workspace = Bundle {main = "m", playbooks = [Playbook {name = "m", steps}, inner workspace]}
        validateBundle (bundle [tool, fanOut "packages"] "") @?= []
        validateBundle (bundle [fanOut "packages", tool] "") @?= [UnknownSourceStep "m" "each" "packages"]
        validateBundle (bundle [tool, fanOut "packages"] "{{package.path}}") @?= [ObservedWorkspace "one" "fix" "package.path"],
      testCase "steps.ID.output names an earlier step and never a workspace" do
        let probe = Tool {id = "probe", tool = "git", args = ["status"], deadlineMinutes = 1}
            fix workspace = CodingAgent {id = "fix", prompt = "Status: {{steps.probe.output}} ({{steps.probe.summary}})", workspace, deadlineMinutes = 5, skills = []}
            bundle steps = Bundle {main = "m", playbooks = [Playbook {name = "m", steps}]}
        validateBundle (bundle [probe, fix ""]) @?= []
        validateBundle (bundle [fix "", probe]) @?= [UndefinedReference "m" "fix" "steps.probe.output", UndefinedReference "m" "fix" "steps.probe.summary"]
        validateBundle (bundle [probe, fix "{{steps.probe.output}}"]) @?= [ObservedWorkspace "m" "fix" "steps.probe.output"],
      testCase "a reflection is the last JSON line with learnings, bounded" do
        let message = "I looked.\n{\"learnings\": [\"a\", \"b\", \"c\", \"d\"], \"playbookSuggestion\": \"" <> Text.replicate 5000 "x" <> "\"}\n"
        fmap (.learnings) (parseReflection message) @?= Just ["a", "b", "c"]
        fmap (fmap Text.length . (.suggestion)) (parseReflection message) @?= Just (Just 4096)
        parseReflection "no json here" @?= Nothing
        parseReflection "{\"learnings\": [], \"playbookSuggestion\": null}" @?= Just Reflection {learnings = [], suggestion = Nothing},
      testCase "a stop names whether the machine or the work stopped it" do
        -- The harness's coding agents and declared tools are unavailable:
        -- a step that never started stops the run by its environment, and
        -- the agent run records no learning for it (FRIC-104).
        let run :: Ack -> [PlaybookStep] -> Value
            run answer steps =
              runPureEff
                . unavailableCodingAgent
                . unavailableDeclaredTool
                . interpret (\_ -> \case AwaitAcknowledgement {} -> pure answer; AwaitAcknowledgementWithin {} -> pure answer)
                . interpret (\_ -> \case Recall {} -> pure []; Remember {} -> error "nothing is remembered without learnings")
                $ runPlaybook
                  PlaybookAgent {provider = ClaudeCode, access = EditWorkspace, model = Nothing, effort = Nothing}
                  PinnedPlaybook {bundle = Bundle {main = "m", playbooks = [Playbook {name = "m", steps}]}, file = "bundle.dhall", repository = Nothing, relative = "bundle.dhall"}
                  Null
            stoppedBy output = case output of Object fields -> KeyMap.lookup "stoppedBy" fields; _ -> Nothing
            gate = Approval {id = "gate", prompt = "Continue?"}
            probe = Probe {id = "probe", tool = "git", args = ["status"], deadlineMinutes = 1}
            coder = CodingAgent {id = "fix", prompt = "Fix it", workspace = "", deadlineMinutes = 5, skills = []}
            oversized = CodingAgent {id = "fix", prompt = Text.replicate 270000 "x", workspace = "", deadlineMinutes = 5, skills = []}
        stoppedBy (run (Acknowledged Null) [gate]) @?= Just Null
        stoppedBy (run (Declined "not now") [gate]) @?= Just (String "work")
        stoppedBy (run (Acknowledged Null) [gate, probe]) @?= Just (String "environment")
        stoppedBy (run (Acknowledged Null) [coder]) @?= Just (String "environment")
        stoppedBy (run (Acknowledged Null) [oversized]) @?= Just (String "environment")
        fmap stoppedByEnvironment [run (Declined "no") [gate], run (Acknowledged Null) [probe]] @?= [False, True],
      testCase "a ProbeIn or ToolIn step runs in its rendered workspace, a Probe or Tool in the run's" do
        -- Each item of a multi-repository run probes and checks its own
        -- repository, not the run's workspace.
        let workspaces :: [Value] -> [PlaybookStep] -> [Maybe Text.Text]
            workspaces repos body =
              reverse
                . runPureEff
                . execState []
                . unavailableCodingAgent
                . interpret (\_ -> \case RunToolStep elsewhere _ _ -> modify (elsewhere :) >> pure (ToolCompleted ToolRun {exit = 0, stdout = "", stderr = "", droppedBytes = 0, elapsedMs = 0}))
                . interpret (\_ -> \case AwaitAcknowledgement {} -> pure (Acknowledged Null); AwaitAcknowledgementWithin {} -> pure (Acknowledged Null))
                . interpret (\_ -> \case Recall {} -> pure []; Remember {} -> error "nothing is remembered without learnings")
                $ runPlaybook
                  PlaybookAgent {provider = ClaudeCode, access = EditWorkspace, model = Nothing, effort = Nothing}
                  PinnedPlaybook
                    { bundle =
                        Bundle
                          { main = "m",
                            playbooks =
                              [ Playbook {name = "m", steps = [ForEach {id = "each", items = FromPayload "repos", item = "repo", playbook = "one"}]},
                                Playbook {name = "one", steps = body}
                              ]
                          },
                      file = "bundle.dhall",
                      repository = Nothing,
                      relative = "bundle.dhall"
                    }
                  (Object (KeyMap.singleton "repos" (Array (foldMap pure repos))))
            perRepository =
              [ ProbeIn {id = "start", tool = "git", args = ["rev-parse", "HEAD"], deadlineMinutes = 1, workspace = "{{repo}}"},
                ToolIn {id = "check", tool = "nix", args = ["develop"], deadlineMinutes = 1, workspace = "{{repo}}"},
                Probe {id = "here", tool = "git", args = ["status"], deadlineMinutes = 1}
              ]
        workspaces [String "mori://x/a", String "mori://x/b"] perRepository
          @?= [Just "mori://x/a", Just "mori://x/a", Nothing, Just "mori://x/b", Just "mori://x/b", Nothing]
        validateBundle Bundle {main = "m", playbooks = [Playbook {name = "m", steps = [Probe {id = "p", tool = "git", args = [], deadlineMinutes = 1}, ProbeIn {id = "q", tool = "git", args = [], deadlineMinutes = 1, workspace = "{{steps.p.output}}"}]}]}
          @?= [ObservedWorkspace "m" "q" "steps.p.output"],
      testCase "a coding agent that exits nonzero stops the run before the step after it" do
        -- An expired login ended the select step with exit 1, and its error
        -- became the selection a gate asked the operator to approve (FRIC-124).
        let run :: Int -> (Value, [Text.Text])
            run exit =
              runPureEff
                . runState []
                . interpret (\_ -> \case RunCodingAgentStep {} -> pure (Completed CompletedRun {exit, changes = ChangeSummary {files = [], omitted = 0}, result = Unchanged "abc", finalMessage = "\nFailed to authenticate: this login reached its time limit\nthen: resume", evidence = Nothing, changeEvidence = Just VerifiedDelta}))
                . unavailableDeclaredTool
                . interpret (\_ -> \case AwaitAcknowledgement _ request -> modify ((request.prompt :: Text.Text) :) >> pure (Acknowledged Null); AwaitAcknowledgementWithin _ _ request -> modify ((request.prompt :: Text.Text) :) >> pure (Acknowledged Null))
                . interpret (\_ -> \case Recall {} -> pure []; Remember {} -> error "nothing is remembered without learnings")
                $ runPlaybook
                  PlaybookAgent {provider = ClaudeCode, access = EditWorkspace, model = Nothing, effort = Nothing}
                  PinnedPlaybook {bundle = Bundle {main = "m", playbooks = [Playbook {name = "m", steps = [select, review]}]}, file = "bundle.dhall", repository = Nothing, relative = "bundle.dhall"}
                  Null
            select = CodingAgent {id = "select", prompt = "Select", workspace = "", deadlineMinutes = 5, skills = []}
            review = Approval {id = "review", prompt = "Run {{steps.select.output}}?"}
            field name output = case output of Object fields -> KeyMap.lookup name fields; _ -> Nothing
        let (failed, asked) = run 1
        asked @?= []
        field "stoppedBy" failed @?= Just (String "work")
        field "summary" failed @?= Just (String "select: the coding agent exited 1: Failed to authenticate: this login reached its time limit")
        snd (run 0) @?= ["Run \nFailed to authenticate: this login reached its time limit\nthen: resume?"],
      testCase "a parsed suggestion stays in the result whatever became of the proposal" do
        let bundle = Bundle {main = "m", playbooks = [Playbook {name = "m", steps = [ForEach {id = "each", items = Literal ["a", "b"], item = "repo", playbook = "one"}]}, Playbook {name = "one", steps = [Reflect {id = "learn", prompt = "Reflect", workspace = ""}]}]}
            reflection = "{\"learnings\": [\"l\"], \"playbookSuggestion\": \"probe first\"}"
            held = (pinned bundle) {repository = Just "/repo"}
            propose outcome = runCanned canned {coding = \key -> if key == "playbook-propose" then outcome else Completed (completed reflection)} held Null
            verdict output = outputField "proposal" output >>= outputField "outcome"
            changed = Completed (completed "") {changes = ChangeSummary {files = [ChangedFile "bundle.dhall" Modified], omitted = 0}, result = Committed "def"}
            suggestions = Just (toJSON [object ["step" .= (key :: Text.Text), "text" .= ("probe first" :: Text.Text)] | key <- ["each.0.learn", "each.1.learn"]])
        forM_
          [ (Failed (MissingGrant "no stored grant"), "skipped"),
            (Failed (TierRefused "no stored grant"), "failed"),
            (Failed (WorkspaceUnavailable "locked"), "failed"),
            (changed, "proposed")
          ]
          \(outcome, expected) -> do
            let (output, seen) = propose outcome
            verdict output @?= Just (String expected)
            outputField "suggestions" output @?= suggestions
            fst <$> seen.steps @?= ["each.0.learn", "each.1.learn", "playbook-propose"]
        let (outside, _) = runCanned canned {coding = const (Completed (completed reflection))} (pinned bundle) Null
        verdict outside @?= Just (String "skipped")
        outputField "suggestions" outside @?= suggestions,
      testCase "an unparsed reflection points at its kept answer, and a missing grant stops an ordinary step" do
        let bundle step = pinned Bundle {main = "m", playbooks = [Playbook {name = "m", steps = [step]}]}
            (unparsed, _) = runCanned canned (bundle Reflect {id = "learn", prompt = "Reflect", workspace = ""}) Null
            (refused, _) = runCanned canned {coding = const (Failed (MissingGrant "no stored grant"))} (bundle CodingAgent {id = "fix", prompt = "Fix", workspace = "", deadlineMinutes = 5, skills = []}) Null
        case stepField "learn" "summary" unparsed of
          Just (String summary) -> assertBool (Text.unpack summary) ("--artifacts" `Text.isInfixOf` summary)
          other -> assertFailure (show other)
        outputField "outcome" refused @?= Just (String "stopped"),
      testCase "a workspace may not name anything a run observes, whatever outer name it shadows" do
        let tool = Tool {id = "list", tool = "mori", args = [], deadlineMinutes = 1}
            fix workspace = Playbook {name = "one", steps = [CodingAgent {id = "fix", prompt = "Fix", workspace, deadlineMinutes = 5, skills = []}]}
            nested outer inner workspace =
              Bundle
                { main = "m",
                  playbooks =
                    [ Playbook {name = "m", steps = [ForEach {id = "outer", items = FromPayload "repos", item = outer, playbook = "mid"}]},
                      Playbook {name = "mid", steps = [tool, ForEach {id = "inner", items = FromStep {step = "list", at = "", key = "name"}, item = inner, playbook = "one"}]},
                      fix workspace
                    ]
                }
            payload = object ["repos" .= (["a"] :: [Text.Text])]
        -- The inner item shadows the payload's.
        bundleRepositories (nested "repo" "repo" "{{repo}}") payload @?= Left [ObservedWorkspace "one" "fix" "repo"]
        bundleRepositories (nested "repo" "repo" "{{repo.path}}") payload @?= Left [ObservedWorkspace "one" "fix" "repo.path"]
        -- An observed item's field could supply the outer dotted name.
        bundleRepositories (nested "package.repo" "package" "{{package.repo}}") payload @?= Left [ObservedWorkspace "one" "fix" "package.repo"]
        bundleRepositories (nested "repo" "package" "{{learnings}}") payload @?= Left [ObservedWorkspace "one" "fix" "learnings"]
        -- A static outer binding survives an observed loop beneath it.
        bundleRepositories (nested "repo" "package" "{{repo}}") payload @?= Right ["a"],
      testCase "the enumerated repositories are the ones a run works in, in first-use order" do
        let step name workspace = CodingAgent {id = name, prompt = "Fix", workspace, deadlineMinutes = 5, skills = []}
            check name workspace = ProbeIn {id = name, tool = "git", args = ["status"], deadlineMinutes = 1, workspace}
            bundle =
              Bundle
                { main = "m",
                  playbooks =
                    [ Playbook {name = "m", steps = [step "own" "", RunPlaybook {id = "call", playbook = "sibling"}, ForEach {id = "wave", items = FromPayload "waves", item = "repo", playbook = "each"}, step "focus" "{{run.extra}}"]},
                      Playbook {name = "sibling", steps = [check "look" "mori://test/z"]},
                      Playbook {name = "each", steps = [check "look" "{{repo}}", ForEach {id = "pair", items = Literal ["{{repo}}", "mori://test/a"], item = "other", playbook = "leaf"}]},
                      Playbook {name = "leaf", steps = [step "fix" "{{other}}", step "again" "{{repo}}"]}
                    ]
                }
            payload = object ["waves" .= [toJSON ("mori://test/b" :: Text.Text), toJSON ("mori://test/a" :: Text.Text), toJSON (3 :: Int)], "extra" .= ("mori://test/c" :: Text.Text)]
            visited = nub (mapMaybe snd . (.steps) . snd $ runCanned canned (pinned bundle) payload)
        bundleRepositories bundle payload @?= Right visited
        take 3 visited @?= ["mori://test/z", "mori://test/b", "{{repo}}"]
        bundleRepositories bundle (object ["waves" .= ([] :: [Text.Text])]) @?= Left [UnresolvedWorkspace "m" "focus" "run.extra"],
      testCase "the corpus campaign names each repository of its payload once" do
        bundle <- loadBundle "../api-baseline/corpus/playbooks/keiro-modernization.dhall" >>= either (assertFailure . show) pure
        let repos = ["mori://shinzui/kizashi", "mori://shinzui/koyomi", "mori://shinzui/kizashi"] :: [Text.Text]
        bundleRepositories bundle (object ["repos" .= repos]) @?= Right ["mori://shinzui/kizashi", "mori://shinzui/koyomi"]
        bundleReflects bundle @?= True
        review <- loadBundle "../agents/playbooks/two-repo-review.dhall" >>= either (assertFailure . show) pure
        bundleReflects review @?= False
    ]
