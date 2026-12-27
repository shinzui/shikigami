-- | A playbook's gate: what each expectation needs, when the run asks, and
-- what validation refuses (plan 154, M5). The producers of its evidence are
-- tested against real repositories in "Shikigami.LocalHostSpec".
module Shikigami.PlaybookGateSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value (..), toJSON)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.CodingAgent.Types (CodingAgentOutcome (Completed))
import Shikigami.CodingAgent.Types hiding (CodingAgentOutcome (..))
import Shikigami.DeclaredTool.Workflow (ToolRun (..), ToolStepOutcome (..))
import Shikigami.Flow.Acknowledgement (Ack (..))
import Shikigami.Playbook
import Shikigami.Playbook.Gate
import Shikigami.PlaybookHarness
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "playbook gates"
    [ testCase "the example loads, and its gate says when it asks" do
        bundle <- loadBundle "../agents/playbooks/gated-review.dhall" >>= either (assertFailure . show) pure
        renderStepTree bundle
          @?= [ "playbook gated-review",
                "  each-repository  for each repository in run.repositories run review-one",
                "    playbook review-one",
                "      improve  coding agent, 20 min in {{repository}}",
                "      tree-after  probe git status --porcelain in {{repository}}",
                "      branch  probe git rev-parse --verify --quiet {{run.branch}} in {{repository}}",
                "      review  gate, asks on failure: 3 checks"
              ]
        Aeson.fromJSON (toJSON bundle) @?= Aeson.Success bundle,
      testCase "each expectation passes only on what shows it" do
        let facts =
              Map.fromList
                [ ("ok", tool 0 "all fine\n" ""),
                  ("blank", tool 0 " \n\n" "a warning\n"),
                  ("failed", tool 1 "" ""),
                  ("cut", (tool 0 "" "") {cut = Cut}),
                  ("loud", tool 0 "" "ddd config validation errors: 2\n"),
                  ("changes", ChangeFacts ["README.md", "mori/a.dhall"] 0),
                  ("nothing", ChangeFacts [] 0),
                  ("many", ChangeFacts ["README.md"] 1),
                  ("unknown", UnavailableFacts "the change cannot be listed")
                ]
            verdictOf step expect = (evaluateCheck (`Map.lookup` facts) Check {label = "c", step, expect}).verdict
            passes step expect = verdictOf step expect @?= CheckPassed
            fails step expect reason = case verdictOf step expect of
              CheckFailed actual -> assertBool (Text.unpack actual) (reason `Text.isInfixOf` actual && Text.length actual <= 512)
              CheckPassed -> assertFailure (Text.unpack step <> " passed " <> show expect)
        passes "ok" ExitZero
        fails "failed" ExitZero "exited 1"
        fails "cut" ExitZero "cut"
        fails "cut" StdoutEmpty "cut"
        fails "absent" ExitZero "absent left no result"
        fails "changes" ExitZero "left no tool's result"
        passes "blank" StdoutEmpty
        fails "ok" StdoutEmpty "\"all fine\""
        fails "failed" StdoutEmpty "exited 1"
        passes "ok" (OutputLacks ["errors:"])
        fails "loud" (OutputLacks ["absent", "validation errors:"]) "\"validation errors:\""
        fails "failed" (OutputLacks ["x"]) "exited 1"
        fails "cut" (OutputLacks ["x"]) "cut"
        passes "changes" (ChangesWithin ["mori/", "README.md"])
        passes "nothing" (ChangesWithin ["mori/"])
        fails "many" (ChangesWithin ["README.md"]) "1 more files"
        fails "unknown" (ChangesWithin ["README.md"]) "cannot be listed"
        fails "ok" (ChangesWithin ["README.md"]) "left no coding agent's changes",
      testCase "an allowed path is one exact file or a directory's descendants" do
        let within allowed path = (evaluateCheck (const (Just (ChangeFacts [path] 0))) Check {label = "c", step = "s", expect = ChangesWithin allowed}).verdict == CheckPassed
        (within ["README.md"] <$> ["README.md", "README.md.bak", "docs/README.md", "readme.md"]) @?= [True, False, False, False]
        (within ["mori/"] <$> ["mori/a", "mori/b/c", "mori-old/x", "mori", "x/mori/a"]) @?= [True, True, False, False, False],
      testCase "a new marked line fails, a known one does not, whatever changed around it" do
        let before = tool 0 "Scanned 40 files\n" "✗ docs/a.md: broken\n✗ docs/b.md: broken\n"
            check marker current baseline = (evaluateCheck (`Map.lookup` Map.fromList [("before", baseline), ("after", current)]) Check {label = "c", step = "after", expect = NoNewLines {baseline = "before", marker}}).verdict
            sameWith exit = tool exit "Scanned 41 files\n" "  ✗ docs/b.md: broken\n\n✗ docs/a.md: broken  \n"
            same = sameWith 0
        check "✗" same before @?= CheckPassed
        case check "✗" (tool 0 "Scanned 41 files\n✗ docs/c.md: broken\n" "✗ docs/a.md: broken\n✗ docs/b.md: broken\n") before of
          CheckFailed reason -> do
            assertBool (Text.unpack reason) ("docs/c.md" `Text.isInfixOf` reason)
            assertBool (Text.unpack reason) (not ("docs/a.md" `Text.isInfixOf` reason))
          CheckPassed -> assertFailure "the third failure passed"
        -- Without a marker the changed header is a new line too.
        assertBool "header" (check "" same before /= CheckPassed)
        forM_ [(sameWith 2, before), (same, sameWith 2), (same, before {cut = Cut})] \(current, baseline) ->
          assertBool "an incomplete side cannot pass" (check "✗" current baseline /= CheckPassed)
        assertBool "a missing baseline cannot pass" ((evaluateCheck (\name -> if name == "after" then Just same else Nothing) Check {label = "c", step = "after", expect = NoNewLines {baseline = "before", marker = "✗"}}).verdict /= CheckPassed),
      testCase "a reason quotes at most five lines on one line of at most 512 characters" do
        let noisy = Text.unlines [Text.replicate 300 "x" <> "\t" <> Text.pack (show n) | n <- [1 .. 9 :: Int]]
        case (evaluateCheck (const (Just (tool 0 noisy ""))) Check {label = "c", step = "s", expect = StdoutEmpty}).verdict of
          CheckFailed reason -> do
            assertBool (Text.unpack reason) ("and 4 more" `Text.isSuffixOf` reason)
            Text.any (`elem` ("\n\t" :: String)) reason @?= False
            assertBool "bounded" (Text.length reason <= 512)
          CheckPassed -> assertFailure "passed",
      testCase "a gate whose checks pass asks nothing and records every verdict" do
        let (output, seen) = runCanned world (pinned gated) Null
        seen.asks @?= []
        stepField "review" "outcome" output @?= Just "passed"
        stepField "review" "summary" output @?= Just "3 of 3 checks passed: only README.md; tree is clean; branch exists"
        (verdictsOf "review" output) @?= Just [("only README.md", True), ("tree is clean", True), ("branch exists", True)]
        outputField "outcome" output @?= Just "completed"
        (fst <$> seen.steps) @?= ["improve", "tree", "branch", "after"],
      testCase "a failed check asks once, failed checks first, and an approval goes on" do
        let failing = withTools \key -> ToolCompleted (toolRun (if key == "branch" then 1 else 0) "" "")
            (output, seen) = runCanned failing (pinned gated) Null
        case seen.asks of
          [Asked {step, prompt, context}] -> do
            step @?= "playbook-review"
            Text.lines prompt
              @?= [ "Gate review: 1 of 3 checks failed.",
                    "FAILED  branch exists (branch): the command exited 1",
                    "passed  only README.md (improve)",
                    "passed  tree is clean (tree)",
                    "",
                    "Continue after exit 1",
                    "?"
                  ]
            outputField "step" context @?= Just "review"
            (outputField "gate" context >>= outputField "checks" >>= verdicts) @?= Just [("only README.md", True), ("tree is clean", True), ("branch exists", False)]
          other -> assertFailure (show other)
        stepField "review" "outcome" output @?= Just "approved"
        stepField "review" "summary" output @?= Just "approved with 1 of 3 checks failed: branch exists"
        verdictsOf "review" output @?= Just [("only README.md", True), ("tree is clean", True), ("branch exists", False)]
        outputField "outcome" output @?= Just "completed",
      testCase "a decline and a timeout stop the run and keep the verdicts" do
        forM_ [(Declined "not yet", "declined"), (TimedOut, "timed_out")] \(reply, outcome) -> do
          let failing = world {tool = const (ToolCompleted (toolRun 0 " M x\n" "")), answer = const reply}
              (output, seen) = runCanned failing (pinned gated) Null
          length seen.asks @?= 1
          stepField "review" "outcome" output @?= Just outcome
          fmap length (verdictsOf "review" output) @?= Just 3
          outputField "outcome" output @?= Just "stopped"
          (fst <$> seen.steps) @?= ["improve", "tree", "branch"],
      testCase "a gate that always asks does so when everything passes" do
        let (output, seen) = runCanned world (pinned (bundleOf (setup <> [review {ask = Always}]))) Null
        fmap (Text.takeWhile (/= '\n') . (.prompt)) seen.asks @?= ["Gate review: 3 of 3 checks passed."]
        stepField "review" "summary" output @?= Just "approved with 3 of 3 checks passed"
        let (_, bare) = runCanned world (pinned (bundleOf [review {ask = Always, checks = [], prompt = "Look"}])) Null
        fmap (.prompt) bare.asks @?= ["Gate review: no checks.\n\nLook"],
      testCase "evidence that is cut, unverified or from an older journal makes the gate ask" do
        let asks changed = length (snd (runCanned changed (pinned gated) Null)).asks
            withRun edit = world {coding = const (Completed (edit (completed "")))}
            withTool run = withTools (const (ToolCompleted run))
            printing = withTool . toolRun 0 ""
        asks (withRun id) @?= 0
        asks (withRun \run -> run {changeEvidence = Nothing}) @?= 1
        asks (withRun \run -> run {changeEvidence = Just (UnverifiedDelta "no")}) @?= 1
        asks (withRun \run -> run {changes = ChangeSummary {files = [], omitted = 1}}) @?= 1
        asks (withRun \run -> run {changes = ChangeSummary {files = [ChangedFile {path = "src/a", change = Deleted}], omitted = 0}}) @?= 1
        asks (withTool (toolRun 0 "" "") {droppedBytes = 1}) @?= 1
        asks (printing "bad \xFFFD byte") @?= 1
        asks (printing (Text.replicate 262144 "x")) @?= 0
        asks (printing (Text.replicate 262145 "x")) @?= 1
        asks (printing (Text.replicate 131073 "é")) @?= 1,
      testCase "an older coding-agent result decodes without evidence" do
        case toJSON (completed "done") of
          Object fields -> Aeson.fromJSON (Object (KeyMap.delete "changeEvidence" fields)) @?= Aeson.Success ((completed "done") {changeEvidence = Nothing})
          other -> assertFailure (show other),
      testCase "a gate reads the steps of its own item" do
        let bundle =
              Bundle
                { main = "m",
                  playbooks =
                    [ Playbook {name = "m", steps = [ForEach {id = "each", items = Literal ["a", "b"], item = "repo", playbook = "one"}]},
                      Playbook {name = "one", steps = [probe "branch", Gate {id = "review", prompt = "{{repo}}?", checks = [Check {label = "exists", step = "branch", expect = ExitZero}], ask = OnFailure}]}
                    ]
                }
            (_, seen) = runCanned (withTools \key -> ToolCompleted (toolRun (if key == "each.1.branch" then 1 else 0) "" "")) (pinned bundle) Null
        validateBundle bundle @?= []
        fmap (.step) seen.asks @?= ["playbook-each.1.review"],
      testCase "validation refuses a gate that cannot decide" do
        let gate checks = validateBundle (bundleOf (setup <> [review {checks}]))
            check step expect = Check {label = "c", step, expect}
            isInvalid = \case [InvalidExpectation "m" "review" _] -> True; _ -> False
        validateBundle gated @?= []
        gate [] @?= [EmptyGate "m" "review"]
        validateBundle (bundleOf [review {checks = [], ask = Always, prompt = "Look"}]) @?= []
        gate [check "later" ExitZero] @?= [UnknownCheckStep "m" "review" "later"]
        gate [check "tree" NoNewLines {baseline = "gone", marker = ""}] @?= [UnknownCheckStep "m" "review" "gone"]
        gate [check "improve" ExitZero] @?= [CheckKindMismatch "m" "review" "improve"]
        gate [check "tree" (ChangesWithin ["a"])] @?= [CheckKindMismatch "m" "review" "tree"]
        gate [check "tree" NoNewLines {baseline = "improve", marker = ""}] @?= [CheckKindMismatch "m" "review" "improve"]
        forM_
          [ check "tree" (OutputLacks []),
            check "tree" (OutputLacks ["a", ""]),
            check "tree" NoNewLines {baseline = "tree", marker = ""},
            check "tree" NoNewLines {baseline = "branch", marker = "a\nb"},
            check "improve" (ChangesWithin []),
            Check {label = " ", step = "tree", expect = ExitZero},
            Check {label = "a\nb", step = "tree", expect = ExitZero}
          ]
          \bad -> assertBool (show bad) (isInvalid (gate [bad]))
        forM_ ["", "/", "/etc", "a//b", "./a", "a/../b", "..", "a//"] \path ->
          assertBool (Text.unpack path) (isInvalid (gate [check "improve" (ChangesWithin [path])]))
        gate [check "improve" (ChangesWithin ["a/b.c/", ".github/x", "..a"])] @?= []
        validateBundle (bundleOf (setup <> [review {prompt = "{{nothing}}"}])) @?= [UndefinedReference "m" "review" "nothing"]
        assertBool "named" ("m/review" `Text.isInfixOf` renderPlaybookError (EmptyGate "m" "review")),
      testCase "a gated bundle refuses keys that could be confused; an ungated one still loads" do
        let look = Gate {id = "look", prompt = "Look", checks = [], ask = Always}
            both steps = (validateBundle (bundleOf steps), validateBundle (bundleOf (steps <> [look])))
            ambiguous steps = case both steps of
              ([], problems@(_ : _)) -> all (\case AmbiguousStepKey {} -> True; _ -> False) problems
              _ -> False
        assertBool "a dot" (ambiguous [probe "a.b"])
        assertBool "a colon" (ambiguous [probe "a:b"])
        assertBool "one directory name" (ambiguous [probe "a b", probe "a_b"])
        assertBool "letter case" (ambiguous [probe "Fix", probe "fix"])
        assertBool "the proposal's key" (ambiguous [probe "playbook-propose"])
        both [probe "a-b", probe "a_b", probe "fix1", probe "fix2"] @?= ([], [])
        -- each.0.x and each_0_x share an attempt directory name.
        let nested name = Bundle {main = "m", playbooks = [Playbook {name = "m", steps = [ForEach {id = "each", items = Literal ["a"], item = "i", playbook = "one"}, probe name, look]}, Playbook {name = "one", steps = [probe "x"]}]}
        length (validateBundle (nested "each_12_x")) @?= 1
        validateBundle (nested "each_1a_x") @?= []
        validateBundle (nested "each_x") @?= []
    ]
  where
    tool exit stdout stderr = ToolFacts {exit, stdout, stderr, cut = Complete}
    world = canned
    withTools answers = Canned {coding = world.coding, tool = answers, answer = world.answer}
    probe name = Probe {id = name, tool = "git", args = ["status"], deadlineMinutes = 1}
    setup = [CodingAgent {id = "improve", prompt = "Fix", workspace = "", deadlineMinutes = 5, skills = []}, probe "tree", probe "branch"]
    review =
      Gate
        { id = "review",
          prompt = "Continue after {{steps.branch.output}}?",
          checks =
            [ Check {label = "only README.md", step = "improve", expect = ChangesWithin ["README.md"]},
              Check {label = "tree is clean", step = "tree", expect = StdoutEmpty},
              Check {label = "branch exists", step = "branch", expect = ExitZero}
            ],
          ask = OnFailure
        }
    bundleOf steps = Bundle {main = "m", playbooks = [Playbook {name = "m", steps}]}
    gated = bundleOf (setup <> [review, probe "after"])

-- | A step's recorded verdicts, by label.
verdictsOf :: Text -> Value -> Maybe [(Text, Bool)]
verdictsOf key output = stepField key "checks" output >>= verdicts

verdicts :: Value -> Maybe [(Text, Bool)]
verdicts value = case Aeson.fromJSON value of
  Aeson.Success (records :: [Map Text Value]) -> Just [(label, ok) | record <- records, Just (String label) <- [Map.lookup "label" record], Just (Bool ok) <- [Map.lookup "passed" record]]
  Aeson.Error _ -> Nothing
