module Shikigami.InspectionSocketSpec (tests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async qualified as Async
import Control.Concurrent.MVar
import Control.Concurrent.STM (atomically, check)
import Control.Exception (bracket, finally, try)
import Control.Monad (forM_, void, when)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Data.Time (getCurrentTime)
import Effectful (liftIO)
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Keiro.Ops.Http.Feed qualified as Feed
import Keiro.Ops.Http.Protocol qualified as Protocol
import Keiro.Ops.Http.Views (Item (..), View (..))
import Keiro.Workflow (WorkflowJournalEvent (..), appendJournalEntry)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Observability (KirokuEvent (..), SubscriptionGroupContext (..))
import Kiroku.Store.Subscription.Types (SubscriptionName (..))
import Kiroku.Store.Types (GlobalPosition (..))
import Network.HTTP.Types
import Network.Socket qualified as Socket
import Network.WebSockets qualified as WebSocket
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.TaskGraph qualified as G
import Shikigami.Inspection.Runtime (GraphHooks (..), GraphStats (..), InspectionRuntime (..), defaultGraphHooks)
import Shikigami.Inspection.Settings (InspectionSettings (..))
import Shikigami.InspectionHttpSpec (Parked (..), Result (..), field, graphPath, inspectionLimit, profile, readCredential, request, withFixture, withGraphsFixture, withParked)
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import System.Directory (doesFileExist)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase)

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "administrative inspection sockets"
    [ testCase "run graph sockets share one sample, repair a dropped update, and drain the terminal verdict" do
        gate <- newEmptyMVar
        now <- getCurrentTime
        let hooks = defaultGraphHooks {clock = pure now, notifications = False, beforeSample = takeMVar gate}
        withGraphsFixture fixture ((profile False) {refreshMillis = inspectionLimit 10}) hooks \runtime store manager connection ->
          withParked connection \parked -> do
            let poll = (.value) <$> request manager runtime.port methodGet (graphPath parked) [(hAuthorization, readCredential)] ""
                watch client = send client (watchRun "a" parked)
                sample = putMVar gate ()
                inspect refs = do
                  Right explanation <- E.explainRun store (knownWorkflowId parked.runId) (pure now) Nothing
                  Right result <- pure (G.project G.Inspection refs explanation)
                  pure result
                readFrame client = do
                  frame <- receive client
                  forM_ [parked.review, "inspectReview", "PRIVATE_GRAPH", "/approvals/", "approvalToken"] \secret ->
                    assertBool "private data in socket" (not (secret `Text.isInfixOf` Text.decodeUtf8 (Lazy.toStrict (Aeson.encode frame))))
                  pure frame
            assertEqual "no initial graph work" (GraphStats 0 0 0 0 0 0) =<< runtime.graphStats
            assertEqual "idle feed" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds
            before <- poll
            example parked "get" before
            (initial, refs) <- inspect G.emptyAliases
            socket runtime "/shikigami/ws" \peer -> do
              (streamId, previous) <- socket runtime "/shikigami/ws" \other -> do
                mapM_ watch [peer, other]
                waitGraphs runtime 1 2
                assertEqual "two sockets and no native driver" (Feed.FeedStats 0 2 False) =<< Feed.feedStats runtime.feeds
                sample
                first <- readFrame peer
                assertType "snapshot" first
                example parked "snapshot" first
                assertEqual "join uses same observation" first =<< readFrame other
                assertEqual "initial poll matches" (field "graph" before) (field "graph" first)
                assertEqual "one poll and one owner sample" 2 . (.reads) =<< runtime.graphStats
                Just (String streamId) <- pure (field "stream" first)
                let position = G.Position streamId 1
                parked.resolve
                sample
                update <- readFrame peer
                assertType "update" update
                example parked "update" update
                assertEqual "discarded by other peer" update =<< readFrame other
                (latest, _) <- inspect refs
                Just expected@(G.Update next base edits) <- pure (G.change (position, initial) latest)
                Object fields <- pure (Aeson.toJSON expected)
                assertEqual "entire delta matches restricted projection" (Object (KeyMap.insert "id" (String "a") fields)) update
                assertEqual "sequence gap requires replacement" Nothing (G.apply (Just (position, initial)) (G.Update next (base + 1) edits))
                Just rebuilt <- pure (G.apply (Just (position, initial)) expected)
                assertEqual "exact reconstruction" latest (snd rebuilt)
                pure (streamId, rebuilt)
              waitGraphs runtime 1 1
              current <- poll
              assertEqual "peer equals GET" (Just (Aeson.toJSON (snd previous))) (field "graph" current)
              socket runtime "/shikigami/ws" \fresh -> do
                watch fresh
                waitGraphs runtime 1 2
                sample
                replacement <- readFrame fresh
                assertType "snapshot" replacement
                assertEqual "same live stream" (Just (String streamId)) (field "stream" replacement)
                assertEqual "fresh replacement" (field "graph" current) (field "graph" replacement)
                assertEqual "new read after reconnect" 5 . (.reads) =<< runtime.graphStats
                parked.resume
                sample
                terminal <- readFrame peer
                assertEqual "both viewers drain terminal" terminal =<< readFrame fresh
                assertEqual "fresh terminal" (Just (String "succeeded")) (field "lifecycle" terminal)
                waitGraphs runtime 0 0
            await "connection slots returned" (waitStats runtime (Feed.FeedStats 0 0 False))
            assertEqual "no queued or in-flight bytes" (GraphStats 0 0 6 0 0 0) =<< runtime.graphStats,
      testCase "run graph overflow resynchronizes a stalled writer while the peer and workflow finish" do
        gate <- newEmptyMVar
        started <- newEmptyMVar
        release <- newEmptyMVar
        let slow name = when (name == "slow") (void (tryPutMVar started ()) >> readMVar release)
            hooks = defaultGraphHooks {notifications = False, beforeSample = takeMVar gate, beforeSend = slow}
            settings = (profile False) {refreshMillis = inspectionLimit 10, maxQueuedFrames = inspectionLimit 2, maxConcurrentReads = inspectionLimit 1, deliveryDeadlineSeconds = inspectionLimit 10}
        withGraphsFixture fixture settings hooks \runtime _ manager connection ->
          withParked connection \parked ->
            socket runtime "/shikigami/ws" \blocked ->
              socket runtime "/shikigami/ws" \healthy -> do
                send blocked (watchRun "slow" parked)
                send healthy (watchRun "fast" parked)
                waitGraphs runtime 1 2
                putMVar gate ()
                await "first frame in flight" (takeMVar started)
                receive healthy >>= assertType "snapshot"
                native <- request manager runtime.port methodGet "/keiro/aggregate/types" [(hAuthorization, readCredential)] ""
                assertEqual "writer holds no read permit" status200 native.status
                parked.resolve
                putMVar gate ()
                receive healthy >>= assertType "update"
                await "one pending and one in flight" (waitQueue runtime 2)
                parked.resume
                putMVar gate ()
                terminal <- receive healthy
                assertEqual "unblocked workflow" (Just (String "succeeded")) (field "lifecycle" terminal)
                putMVar release ()
                receive blocked >>= assertType "snapshot"
                resync <- receive blocked
                example parked "resync" resync
                send blocked (watchRun "slow" parked)
                waitGraphs runtime 1 1
                putMVar gate ()
                latest <- receive blocked
                assertType "snapshot" latest
                assertEqual "recovered terminal" (Just (String "succeeded")) (field "graph" latest >>= field "lifecycle")
                waitGraphs runtime 0 0,
      testCase "run graph schema drift invalidates pending data until an unchanged fresh snapshot" do
        gate <- newEmptyMVar
        let hooks = defaultGraphHooks {beforeSample = takeMVar gate, notifications = False}
        withGraphsFixture fixture ((profile False) {refreshMillis = inspectionLimit 20, maxViews = inspectionLimit 1}) hooks \runtime store _ connection ->
          withParked connection \parked ->
            socket runtime "/shikigami/ws" \client -> do
              let sample = putMVar gate ()
                  ddl sql = Pool.use store.pool (Session.script sql) >>= either (fail . show) pure
                  unsubscribe = object ["version" .= (1 :: Int), "type" .= ("unsubscribe" :: Text), "id" .= ("a" :: Text)]
                  subscribeA = send client (watchRun "a" parked)
              subscribeA
              sample
              first <- receive client
              assertType "snapshot" first
              subscribeA
              receive client >>= assertType "error"
              send client (watchRun "over" parked)
              receive client >>= assertType "error"
              socket runtime "/shikigami/ws" \extra -> do
                send extra (watchRun "b" parked {runId = "another-run"})
                denied <- receive extra
                assertEqual "distinct views are capped" (Just (String "view_limit")) (field "code" denied)
              ddl "CREATE TABLE keiro.graph_schema_drift (id bigint)"
              sample
              receive client >>= assertType "stale"
              ddl "DROP TABLE keiro.graph_schema_drift"
              sample
              recovered <- receive client
              assertType "snapshot" recovered
              assertEqual "live alias" (field "graph" first >>= field "edges") (field "graph" recovered >>= field "edges")
              forM_ [1 .. 3 :: Int] \_ -> do
                send client unsubscribe
                receive client >>= assertType "unsubscribed"
                waitGraphs runtime 0 0
                subscribeA
                sample
                receive client >>= assertType "snapshot"
              send client unsubscribe
              receive client >>= assertType "unsubscribed"
              quiet <- runtime.graphStats
              threadDelay 100000
              assertEqual "no idle reads" quiet.reads . (.reads) =<< runtime.graphStats,
      testCase "run graph and native feeds share read and upgrade capacity in both directions" do
        entered <- newEmptyMVar
        gate <- newEmptyMVar
        let delay = putMVar entered () >> readMVar gate
            settings = (profile False) {maxConcurrentReads = inspectionLimit 1, maxConnections = inspectionLimit 1}
        withGraphsFixture fixture settings defaultGraphHooks {beforeRead = delay} \runtime _ manager connection ->
          withParked connection \parked -> do
            let fetch path headers = request manager runtime.port methodGet path ((hAuthorization, readCredential) : headers) ""
                upgrade = [(hConnection, "Upgrade"), (hUpgrade, "websocket"), ("Sec-WebSocket-Version", "13"), ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")]
                blocked = View "graph-admission" Protocol.Workflows (liftIO (delay >> fail "unreachable"))
                checkUpgrade code path headers = fetch path (upgrade <> headers) >>= assertEqual path code . (.status)
            checkUpgrade status403 "/shikigami/ws" [(hOrigin, "https://foreign.example")]
            checkUpgrade status403 "/shikigami/ws" (replicate 2 (hOrigin, "https://ops.example"))
            checkUpgrade status401 "/shikigami/ws" [(hAuthorization, readCredential)]
            checkUpgrade status400 "/shikigami/ws?scope=local" []
            request manager runtime.port methodGet "/shikigami/ws" upgrade "" >>= assertEqual "missing bearer" status401 . (.status)
            socket runtime "/keiro/ws" \_ -> checkUpgrade status503 "/shikigami/ws" []
            await "native disconnect" (waitStats runtime (Feed.FeedStats 0 0 False))
            Async.withAsync (Feed.acquireDriver runtime.feeds blocked) \driver -> do
              await "native permit" (takeMVar entered)
              fetch (graphPath parked) [] >>= assertEqual "poll refused" status503 . (.status)
              checkUpgrade status503 "/shikigami/ws" []
              Async.cancel driver
            socket runtime "/shikigami/ws" \client -> do
              send client (watchRun "a" parked)
              await "graph permit" (takeMVar entered)
              fetch "/keiro/aggregate/types" [] >>= assertEqual "native refused" status503 . (.status)
              parked.resolve
              putMVar gate ()
              receive client >>= assertType "snapshot"
              fetch "/keiro/aggregate/types" [] >>= assertEqual "permit returned" status200 . (.status)
              checkUpgrade status503 "/keiro/ws" [],
      testCase "run graph protocol bounds input, rejects scope and reports large frames without losing GET" do
        let settings = (profile False) {maxFrameBytes = inspectionLimit 256, maxRequestBytes = inspectionLimit 256}
        withGraphsFixture fixture settings defaultGraphHooks \runtime _ manager connection ->
          withParked connection \parked -> do
            socket runtime "/shikigami/ws" \client -> do
              Object valid <- pure (watchRun "a" parked)
              forM_ [KeyMap.insert "scope" (String "local") valid, KeyMap.insert "version" (Number 2) valid, KeyMap.insert "run" (String "a:b") valid, KeyMap.insert "id" (String (Text.replicate 65 "a")) valid] \invalid -> do
                send client (Object invalid)
                receive client >>= example parked "error"
              send client (Object valid)
              refusal <- receive client
              assertEqual "bounded refusal" (Just (String "frame_too_large")) (field "code" refusal)
              send client (object ["type" .= ("ping" :: Text), "version" .= (1 :: Int)])
              receive client >>= assertType "pong"
              result <- request manager runtime.port methodGet (graphPath parked) [(hAuthorization, readCredential)] ""
              assertEqual "independent poll" status200 result.status
            closed <-
              try @WebSocket.ConnectionException
                ( socket runtime "/shikigami/ws" \client -> do
                    send client (String (Text.replicate 4096 "x"))
                    await "oversize closes connection" (WebSocket.receiveData client :: IO Lazy.ByteString)
                )
            assertBool "no unbounded input" (case closed of Left _ -> True; _ -> False)
            await "oversize released" (waitStats runtime (Feed.FeedStats 0 0 False)),
      testCase "run graph delivery deadline releases an unresponsive socket and its in-flight reservation" do
        blocked <- newEmptyMVar
        let settings = (profile False) {deliveryDeadlineSeconds = inspectionLimit 1}
            hooks = defaultGraphHooks {beforeSend = const (takeMVar blocked)}
        withGraphsFixture fixture settings hooks \runtime _ _ connection ->
          withParked connection \parked -> do
            socket runtime "/shikigami/ws" \client -> do
              send client (watchRun "stalled" parked)
              await "charged blocked writer" (waitQueue runtime 1)
              await "delivery expired" (waitStats runtime (Feed.FeedStats 0 0 False))
            waitGraphs runtime 0 0
            stats <- runtime.graphStats
            assertEqual "in-flight released" (0, 0) (stats.queued, stats.bytes),
      testCase "run graph polling bounds SQL contention and a path with hundreds of children" do
        let settings = (profile False) {refreshMillis = inspectionLimit 100}
        withGraphsFixture fixture settings defaultGraphHooks \runtime store manager connection ->
          withParked connection \parked -> do
            let sql text = Pool.use store.pool (Session.script text) >>= either (fail . show) pure
                get = request manager runtime.port methodGet (graphPath parked) [(hAuthorization, readCredential)] ""
            Async.withAsync (sql "BEGIN; LOCK TABLE shikigami.action_record IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(2); COMMIT") \held -> do
              sql "DO $$ BEGIN FOR i IN 1..200 LOOP IF EXISTS (SELECT FROM pg_locks WHERE relation = 'shikigami.action_record'::regclass AND mode='AccessExclusiveLock' AND granted) THEN RETURN; END IF; PERFORM pg_sleep(0.005); END LOOP; RAISE EXCEPTION 'missing lock'; END $$"
              refused <- get
              assertEqual "bounded lock refusal" status503 refused.status
              Async.wait held
            sql "INSERT INTO keiro.keiro_workflow_children (child_id,child_name,parent_id,parent_name,await_step,status) SELECT 'PRIVATE_CHILD_' || i,'fixture',parent_id,parent_name,'ignored','running' FROM keiro.keiro_workflow_children CROSS JOIN generate_series(1,300) AS i WHERE child_name='shikigami.approval'"
            socket runtime "/shikigami/ws" \client -> do
              send client (watchRun "a" parked)
              frame <- receive client
              assertEqual "page overflow is partial" (Just (String "Partial")) (field "graph" frame >>= field "coverage")
              assertBool "no extra child" (not ("PRIVATE_CHILD" `Text.isInfixOf` Text.decodeUtf8 (Lazy.toStrict (Aeson.encode frame))))
              count <- (.reads) <$> runtime.graphStats
              threadDelay 550000
              after <- (.reads) <$> runtime.graphStats
              assertBool (show (count, after)) (after > count && after <= count + 6)
              parked.resolve
              parked.resume
              let untilDone = do
                    update <- receive client
                    if field "lifecycle" update == Just (String "succeeded") || (field "graph" update >>= field "lifecycle") == Just (String "succeeded") then pure () else untilDone
              await "ordinary workflow finishes under repeated reads" untilDone,
      testCase "run graph shutdown interrupts an admitted read and joins the real socket" do
        ready <- newEmptyMVar
        held <- newEmptyMVar
        retained <- newEmptyMVar
        let hooks = defaultGraphHooks {beforeRead = putMVar ready () >> takeMVar held}
        withGraphsFixture fixture (profile False) hooks \runtime _ _ connection ->
          withParked connection \parked -> do
            client <- Async.async (socket runtime "/shikigami/ws" \ws -> send ws (watchRun "a" parked) >> drain ws)
            putMVar retained (runtime, client)
            await "graph read" (takeMVar ready)
        (runtime, client) <- takeMVar retained
        void (await "client shutdown" (Async.waitCatch client)) `finally` Async.cancel client
        assertEqual "closed registry" (GraphStats 0 0 1 0 0 0) =<< runtime.graphStats
        assertEqual "closed feed" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds,
      testCase "authenticated clients share one canonical view, preserve refusals and reconnect from a fresh snapshot" $
        withFixture fixture ((profile False) {maxViews = inspectionLimit 1, maxQueuedFrames = inspectionLimit 2}) \runtime _ store _ manager -> do
          assertEqual "idle mount has no driver or wake cursor" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds
          now <- getCurrentTime
          void (runStoreIO store (appendJournalEntry (knownWorkflowName "inspection") (knownWorkflowId "one") (StepRecorded "start" Null now)) >>= either (fail . show) pure)
          socket runtime "/keiro/ws?client=one" \one -> do
            assertEqual "open idle socket does not poll" (Feed.FeedStats 0 1 False) =<< Feed.feedStats runtime.feeds
            socket runtime "/keiro/ws" \two -> do
              forM_ [one, two] \connection -> send connection (subscribe "workflows") >> receive connection >>= assertType "snapshot"
              assertEqual "canonical view is shared" (Feed.FeedStats 1 2 True) =<< Feed.feedStats runtime.feeds
              forM_ [1 .. 5 :: Int] \_ -> send one (object ["type" .= ("ping" :: Text)]) >> receive one >>= assertType "pong"
              send one (object ["type" .= ("subscribe" :: Text), "feed" .= ("workflows" :: Text), "workflow_name" .= ("other" :: Text)])
              refused <- receive one
              assertEqual "old subscription survives capacity refusal" (Just (String "too_many_views")) (field "code" refused)
              void (runStoreIO store (appendJournalEntry (knownWorkflowName "inspection") (knownWorkflowId "one") (WorkflowCompleted now)) >>= either (fail . show) pure)
              update <- receive one
              assertType "update" update
              assertEqual "both clients see the same observation" update =<< receive two
              polled <- request manager runtime.port methodGet "/keiro/wf/inspect/list?limit=100" [(hAuthorization, readCredential)] ""
              assertEqual "native poll and live feed carry the same lifecycle" (field "items" polled.value) (field "changed" update)
              forM_ [one, two] \connection -> send connection (object ["type" .= ("unsubscribe" :: Text), "feed" .= ("workflows" :: Text)]) >> receive connection >>= assertType "unsubscribed"
              assertEqual "last unsubscribe joins the wake owner" (Feed.FeedStats 0 2 False) =<< Feed.feedStats runtime.feeds
          await "all disconnected clients release admission" (waitStats runtime (Feed.FeedStats 0 0 False))
          socket runtime "/keiro/ws" \connection -> do
            send connection (subscribe "workflows")
            fresh <- receive connection
            assertType "snapshot" fresh
            assertBool "reconnect observes completed truth" (field "items" fresh /= Just (Aeson.toJSON ([] :: [Value]))),
      testCase "all three native first-page feeds are mounted and unknown additive input is a typed refusal" $
        withFixture fixture (profile False) \runtime _ _ _ manager ->
          socket runtime "/keiro/ws" \connection -> do
            forM_ [("workflows", "/keiro/wf/inspect/list"), ("timers", "/keiro/timer/pending/list"), ("projection_groups", "/keiro/projection/status")] \(feed, path) -> do
              send connection (subscribe feed)
              snapshot <- receive connection
              assertType "snapshot" snapshot
              assertEqual "native feed name" (Just (String feed)) (field "feed" snapshot)
              polled <- request manager runtime.port methodGet path [(hAuthorization, readCredential)] ""
              assertEqual "first page uses the native HTTP representation" (field "items" polled.value) (field "items" snapshot)
            send connection (subscribe "unknown")
            unknown <- receive connection
            assertEqual "unknown feed code" (Just (String "unknown_feed")) (field "code" unknown)
            send connection (object ["type" .= ("subscribe" :: Text), "feed" .= ("timers" :: Text), "unknown_filter" .= True])
            invalid <- receive connection
            assertEqual "unknown filter code" (Just (String "invalid_subscription")) (field "code" invalid),
      testCase "upgrade authentication, Origin, connection capacity and joined handle close are real listener behavior" $
        withFixture fixture ((profile False) {maxConnections = inspectionLimit 1}) \runtime _ _ _ manager -> do
          let upgrade = [(hConnection, "Upgrade"), (hUpgrade, "websocket"), ("Sec-WebSocket-Version", "13"), ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")]
          denied <- request manager runtime.port methodGet "/keiro/ws" upgrade ""
          assertEqual "upgrade is authenticated before allocation" status401 denied.status
          forbidden <- request manager runtime.port methodGet "/keiro/ws" (upgrade <> [(hAuthorization, readCredential), (hOrigin, "https://foreign.example")]) ""
          assertEqual "upgrade preserves native Origin policy" status403 forbidden.status
          socket runtime "/keiro/ws" \connection -> do
            full <- request manager runtime.port methodGet "/keiro/ws" (upgrade <> [(hAuthorization, readCredential)]) ""
            assertEqual "socket admission is bounded" status503 full.status
            Feed.closeFeedHandle runtime.feeds
            receive connection >>= assertType "goodbye"
          assertEqual "close joins every socket and driver" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds,
      testCase "active refresh checks schema again and refuses drift without fabricating an empty snapshot" $
        withFixture fixture ((profile False) {refreshMillis = inspectionLimit 50}) \runtime _ store _ _ ->
          socket runtime "/keiro/ws" \connection -> do
            send connection (subscribe "timers")
            receive connection >>= assertType "snapshot"
            Pool.use store.pool (Session.script "CREATE TABLE keiro.shikigami_feed_drift (id bigint)") >>= either (fail . show) pure
            refusal <- receive connection
            assertEqual "refresh reports a read failure" (Just (String "read_failed")) (field "code" refusal),
      testCase "Kiroku metrics retain their snapshot subscription protocol on the bounded authenticated transport" $
        withFixture fixture ((profile False) {refreshMillis = inspectionLimit 100}) \runtime _ _ _ _ ->
          socket runtime "/kiroku/ws/metrics" \connection -> do
            receive connection >>= assertType "snapshot"
            send connection (object ["type" .= ("unsubscribe_metrics" :: Text)])
            send connection (object ["type" .= ("ping" :: Text)])
            receiveType "pong" connection
            silent <- timeout 250000 (WebSocket.receiveData connection :: IO Lazy.ByteString)
            assertEqual "unsubscribe stops periodic delivery" Nothing silent
            send connection (object ["type" .= ("subscribe_metrics" :: Text)])
            receive connection >>= assertType "snapshot",
      testCase "PGMQ's real queue feed is poll-authoritative and reconnects with its native metrics snapshot" $
        withFixture fixture (profile False) \runtime _ store _ _ -> do
          ensureRunQueue store.pool >>= either (fail . show) pure
          forM_ [1 .. 2 :: Int] \_ -> socket runtime "/pgmq/ws" \connection -> do
            send connection (object ["type" .= ("subscribe" :: Text), "queue" .= ("shikigami_run_jobs" :: Text)])
            snapshot <- receive connection
            assertType "snapshot" snapshot
            assertEqual "poll-only profile never claims LISTEN acknowledgement" (Just (Bool False)) (field "push" snapshot),
      testCase "HTTP reads and native feed initialization share admission while serving writes keep their own pool" $
        withFixture fixture ((profile False) {maxConcurrentReads = inspectionLimit 1}) \runtime _ store _ manager -> do
          entered <- newEmptyMVar
          cleaned <- newEmptyMVar
          gate <- newEmptyMVar
          let blocked = View "inspection-shared-admission" Protocol.Workflows (liftIO ((putMVar entered () >> takeMVar gate) `finally` putMVar cleaned ()))
          Async.withAsync (Feed.acquireDriver runtime.feeds blocked) \initializing -> do
            await "feed read admitted" (takeMVar entered)
            busy <- request manager runtime.port methodGet "/keiro/aggregate/types" [(hAuthorization, readCredential)] ""
            assertEqual "HTTP does not bypass feed admission" status503 busy.status
            now <- getCurrentTime
            written <- runStoreIO store (appendJournalEntry (knownWorkflowName "inspection-progress") (knownWorkflowId "one") (StepRecorded "write" Null now))
            assertBool "serving write progresses while inspection is occupied" (case written of Right _ -> True; _ -> False)
            Async.cancel initializing
            await "cancelled initialization joined its reader" (takeMVar cleaned)
          assertEqual "cancelled initialization releases view and wake owner" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds
          healthy <- request manager runtime.port methodGet "/keiro/aggregate/types" [(hAuthorization, readCredential)] ""
          assertEqual "native admission is available after cancellation" status200 healthy.status,
      testCase "host shutdown joins clients from every mounted protocol before its fixture releases stores" do
        clients <- newIORef []
        retained <- newIORef Nothing
        ( do
            withFixture fixture (profile False) \runtime _ store _ _ -> do
              writeIORef retained (Just runtime)
              ensureRunQueue store.pool >>= either (fail . show) pure
              forM_ [("/keiro/ws", Just (subscribe "workflows")), ("/kiroku/ws/metrics", Nothing), ("/pgmq/ws", Just (object ["type" .= ("subscribe" :: Text), "queue" .= ("shikigami_run_jobs" :: Text)]))] \(path, initial) -> do
                ready <- newEmptyMVar
                client <-
                  Async.async
                    ( socket runtime path \connection -> do
                        maybe (pure ()) (send connection) initial
                        receive connection >>= assertType "snapshot"
                        putMVar ready ()
                        drain connection
                    )
                modifyIORef' clients (client :)
                await "native protocol is active before host return" (takeMVar ready)
              assertEqual "Keiro socket is active at the host boundary" 1 . (.activeConnections) =<< Feed.feedStats runtime.feeds
              assertEqual "Kiroku socket is active at the host boundary" 1 =<< atomically runtime.metricsConnections
            readIORef clients >>= mapM_ (\client -> void (await "native client was joined by host shutdown" (Async.waitCatch client)))
            readIORef retained >>= \case
              Nothing -> assertFailure "missing host observation"
              Just runtime -> do
                assertEqual "closed host retains no driver, client or wake owner" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds
                assertEqual "closed metrics host retains no client" 0 =<< atomically runtime.metricsConnections
          )
          `finally` (readIORef clients >>= mapM_ Async.cancel),
      testCase "a real non-reading TCP metrics client expires and returns native admission" $
        withFixture fixture ((profile False) {deliveryDeadlineSeconds = inspectionLimit 1, maxFrameBytes = inspectionLimit 1048576, maxQueuedBytes = inspectionLimit 2097152}) \runtime _ store _ manager -> do
          -- Exercise the native collector with a large but permitted snapshot.
          forM_ [1 .. 128 :: Int] \index ->
            maybe (assertFailure "collector callback missing") ($ KirokuEventSubscriptionStarted (SubscriptionName (Text.pack (show index) <> Text.replicate 4096 "s")) (GlobalPosition 0) NonGroup) store.eventHandler
          ready <- newEmptyMVar
          release <- newEmptyMVar
          Async.withAsync
            ( smallReceiveSocket
                runtime
                "/kiroku/ws/metrics"
                ( \connection -> do
                    putMVar ready ()
                    forM_ [1 .. 64 :: Int] (\_ -> send connection (object ["type" .= ("subscribe_metrics" :: Text)]))
                    takeMVar release
                )
            )
            \client ->
              ( do
                  await "slow client handshake" (takeMVar ready)
                  active <- atomically runtime.metricsConnections
                  assertEqual "native metrics socket is admitted" 1 active
                  await "slow delivery releases its native connection slot" (atomically (runtime.metricsConnections >>= check . (== 0)))
                  healthy <- request manager runtime.port methodGet "/kiroku/metrics" [(hAuthorization, readCredential)] ""
                  assertEqual "the listener remains useful after slow socket cancellation" status200 healthy.status
                  putMVar release ()
                  void (await "client joined" (Async.waitCatch client))
              )
                `finally` void (tryPutMVar release ()),
      testCase "native metrics frames cannot escape the outgoing byte cap" $
        withFixture fixture ((profile False) {maxFrameBytes = inspectionLimit 512, maxQueuedBytes = inspectionLimit 1024}) \runtime _ _ _ manager -> do
          result <- try @WebSocket.ConnectionException (socket runtime "/kiroku/ws/metrics" receive)
          assertBool "oversized native snapshot closes before any payload frame" (case result of Left _ -> True; _ -> False)
          await "oversized connection returned admission" (atomically (runtime.metricsConnections >>= check . (== 0)))
          healthy <- request manager runtime.port methodGet "/kiroku/metrics" [(hAuthorization, readCredential)] ""
          assertEqual "HTTP retains its independent response budget" status200 healthy.status,
      testCase "native metrics reject oversized incoming socket messages and join their sampler" $
        withFixture fixture ((profile False) {maxRequestBytes = inspectionLimit 128}) \runtime _ _ _ _ -> do
          result <-
            try @WebSocket.ConnectionException
              ( socket runtime "/kiroku/ws/metrics" \connection -> do
                  receive connection >>= assertType "snapshot"
                  send connection (object ["type" .= ("ping" :: Text), "oversized" .= Text.replicate 1024 "x"])
                  await "oversized input closes the socket" (drain connection)
              )
          assertBool "input cap terminates the actual connection" (case result of Left _ -> True; _ -> False)
          await "oversized input returned admission" (atomically (runtime.metricsConnections >>= check . (== 0))),
      testCase "a slow native subscriber receives overflow before surviving deltas and resynchronizes from a snapshot" $
        withFixture fixture ((profile False) {refreshMillis = inspectionLimit 10, maxQueuedFrames = inspectionLimit 2, maxQueuedBytes = inspectionLimit 1024, maxFrameBytes = inspectionLimit 512}) \runtime _ _ _ _ -> do
          source <- newIORef (0 :: Int)
          let item value = Item "one" (String "one") (object ["value" .= value])
              view = View "inspection-controlled" Protocol.Workflows (liftIO do stamp <- getCurrentTime; value <- readIORef source; pure (stamp, [item value], Nothing))
          driver <- Feed.acquireDriver runtime.feeds view >>= either (fail . show) pure
          ( do
              slow <- Feed.subscribe driver
              void (await "initial driver snapshot" (atomically (Feed.nextFrame slow)))
              forM_ [1 .. 5] \value -> do
                writeIORef source value
                await "bounded driver refresh" (atomically do snapshot <- Feed.driverSnapshot driver; case snapshot of Protocol.Snapshot {sequence} -> check (sequence == fromIntegral value); _ -> check False)
              overflow <- await "overflow notice" (atomically (Feed.nextFrame slow))
              case overflow of
                Protocol.ErrorFrame Protocol.QueueOverflow _ _ -> pure ()
                _ -> assertFailure "overflow was hidden from the slow subscriber"
              latest <- Feed.subscribe driver
              frame <- await "replacement snapshot" (atomically (Feed.nextFrame latest))
              case frame of
                Protocol.Snapshot {sequence, items} -> do
                  assertEqual "snapshot resumes at the authoritative sequence" 5 sequence
                  assertEqual "snapshot replaces lost deltas" [object ["value" .= (5 :: Int)]] items
                _ -> assertFailure "recovery did not begin from a complete snapshot"
              Feed.unsubscribe driver latest
              Feed.unsubscribe driver slow
            )
            `finally` Feed.releaseDriver runtime.feeds view,
      testCase "a retiring view keeps its slot until cancellation cleanup has joined" $
        withFixture fixture ((profile False) {refreshMillis = inspectionLimit 10, maxViews = inspectionLimit 1}) \runtime _ _ _ _ -> do
          blocked <- newIORef False
          entered <- newEmptyMVar
          cleanupEntered <- newEmptyMVar
          cleanupGate <- newEmptyMVar
          never <- newEmptyMVar
          let view =
                View
                  "inspection-retiring"
                  Protocol.Workflows
                  ( liftIO do
                      active <- readIORef blocked
                      if active then (putMVar entered () >> takeMVar never) `finally` (putMVar cleanupEntered () >> takeMVar cleanupGate) else pure ()
                      stamp <- getCurrentTime
                      pure (stamp, [], Nothing)
                  )
          driver <- Feed.acquireDriver runtime.feeds view >>= either (fail . show) pure
          _ <- Feed.subscribe driver
          writeIORef blocked True
          await "refresh entered" (takeMVar entered)
          Async.withAsync (Feed.releaseDriver runtime.feeds view) \release ->
            ( do
                await "retirement cleanup entered" (takeMVar cleanupEntered)
                refused <- Feed.acquireDriver runtime.feeds view
                assertBool "retiring slot cannot be replaced" (case refused of Left Feed.FeedRetiring -> True; _ -> False)
                assertEqual "retiring view remains charged" (Feed.FeedStats 1 0 True) =<< Feed.feedStats runtime.feeds
                writeIORef blocked False
                putMVar cleanupGate ()
                await "retirement joined" (Async.wait release)
            )
              `finally` void (tryPutMVar cleanupGate ())
          assertEqual "last cleanup releases the slot and cursor" (Feed.FeedStats 0 0 False) =<< Feed.feedStats runtime.feeds
    ]

socket :: InspectionRuntime -> String -> (WebSocket.Connection -> IO a) -> IO a
socket runtime path = WebSocket.runClientWith "127.0.0.1" runtime.port path WebSocket.defaultConnectionOptions [(hAuthorization, readCredential), (hOrigin, "https://ops.example")]

subscribe :: Text -> Value
subscribe feed = object ["type" .= ("subscribe" :: Text), "feed" .= feed]

send :: WebSocket.Connection -> Value -> IO ()
send connection = WebSocket.sendTextData connection . Aeson.encode

receive :: WebSocket.Connection -> IO Value
receive connection = do
  bytes <- await "WebSocket frame" (WebSocket.receiveData connection :: IO Lazy.ByteString)
  either (\problem -> assertFailure problem >> fail "invalid frame") pure (Aeson.eitherDecode bytes)

receiveType :: Text -> WebSocket.Connection -> IO ()
receiveType expected connection = do
  frame <- receive connection
  if field "type" frame == Just (String expected) then pure () else receiveType expected connection

assertType :: Text -> Value -> IO ()
assertType expected frame = assertEqual "native frame type" (Just (String expected)) (field "type" frame)

await :: String -> IO a -> IO a
await label action = timeout 7000000 action >>= maybe (assertFailure (label <> " timed out") >> fail "timeout") pure

waitStats :: InspectionRuntime -> Feed.FeedStats -> IO ()
waitStats runtime expected = do
  observed <- Feed.feedStats runtime.feeds
  if observed == expected then pure () else threadDelay 1000 >> waitStats runtime expected

-- A real peer with a tiny receive window makes native output hit backpressure;
-- the callback deliberately never reads a WebSocket payload.
smallReceiveSocket :: InspectionRuntime -> String -> (WebSocket.Connection -> IO a) -> IO a
smallReceiveSocket runtime path action = do
  addresses <- Socket.getAddrInfo Nothing (Just "127.0.0.1") (Just (show runtime.port))
  case addresses of
    [] -> fail "loopback address unavailable"
    address : _ -> bracket (Socket.socket (Socket.addrFamily address) Socket.Stream Socket.defaultProtocol) Socket.close \peer -> do
      Socket.setSocketOption peer Socket.RecvBuffer 1024
      Socket.connect peer (Socket.addrAddress address)
      WebSocket.runClientWithSocket peer "127.0.0.1" path WebSocket.defaultConnectionOptions [(hAuthorization, readCredential), (hOrigin, "https://ops.example")] action

drain :: WebSocket.Connection -> IO ()
drain connection = (WebSocket.receiveData connection :: IO Lazy.ByteString) >> drain connection

watchRun :: Text -> Parked -> Value
watchRun name parked = object ["version" .= (1 :: Int), "id" .= name, "type" .= ("subscribe" :: Text), "run" .= parked.runId]

waitGraphs :: InspectionRuntime -> Int -> Int -> IO ()
waitGraphs runtime workers viewers = await "graph workers and viewers" loop
  where
    loop = do
      stats <- runtime.graphStats
      if stats.workers == workers && stats.viewers == viewers then pure () else threadDelay 1000 >> loop

waitQueue :: InspectionRuntime -> Int -> IO ()
waitQueue runtime n = do
  stats <- runtime.graphStats
  if stats.queued == n then pure () else threadDelay 1000 >> waitQueue runtime n

-- Match actual listener output, preserving aliases, relationships and
-- sequences. Independent assertions above check exact clocks and stream ids.
example :: Parked -> Aeson.Key -> Value -> IO ()
example parked name actual = do
  let file = "api-baseline/corpus/inspection-graphs.json"
  here <- doesFileExist file
  corpus <- Aeson.eitherDecodeFileStrict (if here then file else "../" <> file) >>= either fail pure
  Just expected <- pure (field name corpus)
  assertEqual ("graph protocol example " <> show name) expected (normalize actual)
  where
    normalize (String value) | value == parked.runId = String "run"
    normalize (Object fields) = Object (KeyMap.mapWithKey clean fields)
    normalize (Array items) = Array (fmap normalize items)
    normalize value = value
    clean "deadline" (String _) = String "deadline"
    clean "observedAt" (String _) = String "observed"
    clean "stream" (String _) = String "stream"
    clean _ value = normalize value
