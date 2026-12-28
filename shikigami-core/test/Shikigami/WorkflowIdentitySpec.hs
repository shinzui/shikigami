-- | The workflow ids Shikigami builds (ADR-155).
module Shikigami.WorkflowIdentitySpec (tests) where

import Control.Monad (forM_)
import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Keiro.Workflow.Types (unWorkflowId)
import Shikigami.Workflow.Identity
import Shikigami.Workflow.StepChild
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "workflow identity"
    [ testCase "text from outside is refused when it holds a Keiro delimiter" do
        forM_ ["", "run:1", "run#1"] \raw -> assertBool (show raw) (isLeft (checkWorkflowId raw))
        (unWorkflowId <$> checkWorkflowId "run-1") @?= Right "run-1",
      testCase "a scoped id is readable, and its coordinates are escaped" do
        unWorkflowId (scopedWorkflowId ("mandate" :| []) "daily") @?= "mandate~daily"
        unWorkflowId (scopedWorkflowId ("mandate" :| []) "team:a#1~%") @?= "mandate~team%3Aa%231%7E%25",
      -- Recovering the coordinates also shows that no two share an id.
      testCase "a scoped id gives back its coordinates" $
        forM_ [[one, two, three] | one <- awkward, two <- awkward, three <- awkward] \parts -> case parts of
          [one, two, three] -> workflowIdParts (unWorkflowId (scopedWorkflowId (one :| [two]) three)) @?= parts
          _ -> pure (),
      testCase "a step child gives back its parent, generation and key" $
        forM_ [StepChild {kind, parent, generation, key} | kind <- [minBound ..], parent <- filter (/= "") awkward, generation <- [0, 7], key <- awkward] \child ->
          stepChildOf (unWorkflowId (stepChildId child)) @?= Just child,
      testCase "a step child spawned before Keiro 0.29 is still read" do
        stepChildOf "run-1:coding-agent:2:each.0.fix" @?= Just StepChild {kind = CodingAgentChild, parent = "run-1", generation = 2, key = "each.0.fix"}
        stepChildOf "run-1:declared-tool:0:a:b" @?= Just StepChild {kind = DeclaredToolChild, parent = "run-1", generation = 0, key = "a:b"},
      testCase "another workflow's id is not a step child" $
        forM_ (["review_1", "run-1", "run-1~other~0~key", ":coding-agent:0:key", "run-1:coding-agent:x:key"] :: [Text]) \raw -> stepChildOf raw @?= Nothing
    ]
  where
    awkward = ["", "a", ":", "#", "~", "%", "%3A", "%25", "a~b:c#1", "\955"] :: [Text]
