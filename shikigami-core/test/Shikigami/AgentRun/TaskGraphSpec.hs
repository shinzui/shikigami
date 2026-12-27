module Shikigami.AgentRun.TaskGraphSpec (tests) where

import Data.Either (isLeft)
import Data.Time (addUTCTime)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Status qualified as S
import Shikigami.AgentRun.TaskGraph
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "task graph"
    [ testCase "simultaneous removal and addition, same time, exact stream and base" do
        let a = graph (path child)
            b = graph (path child {E.generation = 2})
            before = apply Nothing (Snapshot p a)
        Just frame@(Update next base edit) <- pure (change (p, a) b)
        apply before frame @?= Just (next, b)
        apply before (Update next (base + 1) edit) @?= Nothing
        apply before (Update (Position "elsewhere" 2) base edit) @?= Nothing
        apply before (Update next base edit {upsertEdges = []}) @?= Nothing
        apply Nothing frame @?= Nothing,
      testCase "clock alone is silent, generation and uncertain removal replace" do
        let before = (p, graph (path child))
        change before (graph (path child) {E.observedAt = addUTCTime 1 now}) @?= Nothing
        mapM_
          (\after -> change before after @?= Just (Snapshot (Position "one" 2) after))
          [graph single {E.coverage = E.Partial}, graph single {E.root = rotated, E.nodes = [node rotated]}],
      testCase "reject stale terminal, dangling, forked and cyclic evidence" do
        let e = path child
        mapM_
          (assertBool "invalid" . isLeft . project Inspection emptyAliases)
          [single {E.lifecycle = S.Failed, E.coverage = E.Stale}, e {E.nodes = [node root]}, e {E.edges = E.Edge child root : e.edges}, e {E.edges = e.edges <> e.edges}]
        mapM_ (\s -> assertBool "terminal" (terminal (graph single {E.lifecycle = s}))) [S.Succeeded, S.Cancelled, S.Failed],
      testCase "filter private changes before comparison, never recycle aliases" do
        let inspect refs e = either (error . show) id (project Inspection refs e)
            (a, live) = inspect emptyAliases (path child)
            (b, _) = inspect live (path child) {E.nodes = [node root, (node child) {E.reason = "private"}]}
            (_, retired) = inspect live single
            (c, _) = inspect retired (path child)
        change (p, a) b @?= Nothing
        assertBool "alias retired" (a /= c)
    ]
  where
    now = read "2026-01-01 00:00:00 UTC"
    root = E.Key "shikigami.agent-run" "natural" 0
    rotated = root {E.generation = 1}
    child = E.Key "shikigami.approval" "secret" 1
    node k = E.Node k "awaiting" "unknown" Nothing Nothing
    single = E.Explanation S.Running root now E.Complete [node root] []
    path k = single {E.nodes = [node root, node k], E.edges = [E.Edge root k]}
    graph = either (error . show) fst . project Local emptyAliases
    p = Position "one" 1
