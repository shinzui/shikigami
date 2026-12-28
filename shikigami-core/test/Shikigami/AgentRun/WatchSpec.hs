module Shikigami.AgentRun.WatchSpec (tests) where

import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (finally)
import Control.Monad (replicateM_)
import Data.IORef
import Data.Time (UTCTime, addUTCTime)
import Keiro.Wake qualified as Wake
import Shikigami.Agent.Approval (parseReviewRequestId)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Status qualified as S
import Shikigami.AgentRun.TaskGraph qualified as G
import Shikigami.AgentRun.Watch
import Shikigami.Workflow.Identity (knownWorkflowId)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "shared watch"
    [ testCase "stale purges unsent changes and unchanged recovery replaces" $ controlled \send registry ->
        withViewer registry localQueue runId \one -> do
          send (Right initial)
          Just (Deliver G.Snapshot {} False _) <- next one
          send (Right initial {E.coverage = E.Partial})
          send (Right initial {E.coverage = E.Stale, E.lifecycle = S.Failed})
          send (Left E.Unavailable)
          next one >>= (@?= Just Stale)
          send (Right initial {E.coverage = E.Partial})
          Just (Deliver G.Snapshot {} False _) <- next one
          send (Left E.NotRetained)
          next one >>= (@?= Just (Refused E.NotRetained))
          next one >>= (@?= Nothing),
      testCase "terminal overflow signals resync, healthy peer drains and a new viewer starts fresh" $ controlled \send registry -> do
        withViewer registry localQueue runId \fast ->
          withViewer registry (QueueLimits 1 4096 4096) runId \slow -> do
            send (Right initial)
            Just (Deliver (G.Snapshot p _) False _) <- next fast
            send (Right final)
            Just (Deliver (G.Update _ base _) True _) <- next fast
            base @?= p.serial
            next slow >>= (@?= Just Resync)
            next fast >>= (@?= Nothing)
        counts registry >>= (@?= (0, 0))
        withViewer registry localQueue runId \fresh -> do
          send (Right final)
          Just (Deliver G.Snapshot {} True _) <- next fresh
          next fresh >>= (@?= Nothing),
      testCase "expired local hint cannot be delivered or survive a delayed read" $ bounded do
        Right review <- pure (parseReviewRequestId "review_6b5daec0-a9cf-5aed-ae0d-ac6829d015de")
        let limit = addUTCTime 1 now
            approval = E.Key "shikigami.approval" "review_6b5daec0-a9cf-5aed-ae0d-ac6829d015de" 0
            held = initial {E.nodes = initial.nodes <> [E.Node approval "awaiting" "approval pending" (Just limit) (Just (E.InspectReview review))], E.edges = [E.Edge key approval]}
        clock <- newIORef now
        gate <- newEmptyMVar
        let src = source {policy = G.Local, clock = readIORef clock, beforeSample = takeMVar gate, observe = const (pure (Right held))}
        withRegistry (Limits 1 2 1000 2000) src localBudget \registry ->
          withViewer registry localQueue runId \early ->
            withViewer registry localQueue runId \late -> do
              putMVar gate ()
              Just (Deliver _ False (Just deadline)) <- next early
              deadline @?= limit
              writeIORef clock limit
              next early >>= (@?= Just Resync)
              next late >>= (@?= Just Resync),
      testCase "reconnect while live waits for a new read and shares it with its peer" $ controlled \send registry ->
        withViewer registry localQueue runId \peer -> do
          withViewer registry localQueue runId \one -> do
            send (Right initial)
            Just (Deliver G.Snapshot {} False _) <- next one
            Just (Deliver G.Snapshot {} False _) <- next peer
            pure ()
          withViewer registry localQueue runId \two -> do
            timeout 5000 (next two) >>= (@?= Nothing)
            send (Right initial {E.coverage = E.Partial})
            Just (Deliver (G.Snapshot pos graph) False _) <- next two
            Just (Deliver (G.Update nextPos _ _) False _) <- next peer
            nextPos @?= pos
            (G.view graph).coverage @?= E.Partial,
      testCase "missing admission refuses without a graph" $ controlled \send registry ->
        withViewer registry localQueue runId \one -> do
          send (Left E.MissingAdmission)
          next one >>= (@?= Just (Refused E.MissingAdmission)),
      testCase "wake burst and join during a read cause a single later observation" $ bounded do
        channel <- newTQueueIO
        ready <- newEmptyMVar
        replies <- newEmptyMVar
        let signal = Wake.WakeSignal (\_ -> atomically (readTQueue channel) >> pure Wake.WokenByNotify)
            src = source {wake = pure signal, observe = \_ -> putMVar ready () >> takeMVar replies}
        withRegistry (Limits 1 2 20000 5000000) src localBudget \registry ->
          withViewer registry localQueue runId \first -> do
            takeMVar ready
            atomically (replicateM_ 10 (writeTQueue channel ()))
            putMVar replies (Right initial)
            Just (Deliver G.Snapshot {} False _) <- next first
            takeMVar ready
            withViewer registry localQueue runId \peer -> do
              putMVar replies (Right initial)
              takeMVar ready
              timeout 5000 (next peer) >>= (@?= Nothing)
              putMVar replies (Right final)
              Just (Deliver G.Snapshot {} True _) <- next peer
              Just (Deliver G.Update {} True _) <- next first
              pure (),
      testCase "joining during a terminal read gets a fresh terminal snapshot" $ bounded do
        started <- newEmptyMVar
        replies <- newEmptyMVar
        let src = source {observe = \_ -> putMVar started () >> takeMVar replies}
        withRegistry (Limits 1 2 1000 2000) src localBudget \registry ->
          withViewer registry localQueue runId \first -> do
            takeMVar started
            withViewer registry localQueue runId \late -> do
              putMVar replies (Right final)
              Just (Deliver G.Snapshot {} True _) <- next first
              takeMVar started
              counts registry >>= (@?= (1, 1))
              let later = final {E.observedAt = addUTCTime 1 now}
              putMVar replies (Right later)
              Just (Deliver (G.Snapshot _ graph) True _) <- next late
              G.view graph @?= later,
      testCase "cancel joins a blocked read and releases capacity" $ bounded do
        started <- newEmptyMVar
        stopped <- newEmptyMVar
        let src = source {observe = \_ -> (putMVar started () >> atomically retry) `finally` putMVar stopped ()}
        withRegistry localLimits src localBudget \registry -> do
          withViewer registry localQueue runId \_ -> do
            takeMVar started
            withViewer registry localQueue runId \extra -> next extra >>= (@?= Just (Refused E.Unavailable))
          tryTakeMVar stopped >>= (@?= Just ())
          counts registry >>= (@?= (0, 0))
    ]
  where
    now = read "2026-01-01 00:00:00 UTC" :: UTCTime
    runId = knownWorkflowId "natural"
    key = E.Key "shikigami.agent-run" "natural" 0
    initial = E.Explanation S.Running key now E.Complete [E.Node key "running" "running" Nothing Nothing] []
    final = initial {E.lifecycle = S.Cancelled}
    source = Source G.Inspection (const (pure (Right initial))) (pure now) (pure Wake.neverWake) (pure ())
    bounded action = timeout 3000000 action >>= maybe (assertFailure "watch stalled") pure
    controlled action = bounded do
      gate <- newEmptyMVar
      result <- newEmptyMVar
      let src = source {observe = const (takeMVar result), beforeSample = takeMVar gate}
      withRegistry (Limits 1 2 1000 2000) src localBudget (action (\reply -> putMVar result reply >> putMVar gate ()))
