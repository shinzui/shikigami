module Shikigami.OperationsFixture (tests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.MVar
import Control.Exception (try)
import Control.Monad (forM_, when)
import Data.Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as Text
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Hasql.Pool qualified as Pool
import Keiro.Ops.Http qualified as Ops
import Keiro.Ops.Http.Budget qualified as Budget
import Kiroku.Store.Connection (ConnectionSettingsM (poolSize), KirokuStore (pool), defaultConnectionSettings)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import Network.Wai.Handler.Warp (testWithApplication)
import Network.WebSockets qualified as WS
import OperationsClient qualified as Client
import Shikigami.Agent.Catalog (AgentCatalog (..))
import Shikigami.Agent.Decl (AgentDecl (..), declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.App (noopTracer)
import Shikigami.Directory qualified as Directory
import Shikigami.Flow.Pack qualified as Pack
import Shikigami.Inspection.Operations qualified as Operations
import Shikigami.Inspection.Operations.Reference qualified as Ref
import Shikigami.Inspection.Runtime (GraphHooks (..), InspectionRuntime (..), ServerInputs (..), defaultGraphHooks, inspectionFeedConfig, inspectionHttpConfig, withServerOperations)
import Shikigami.Inspection.Settings
import Shikigami.Inspection.Store (withObservedStore)
import Shikigami.InspectionHttpSpec (Parked (..), inspectionLimit, profile, readCredential, withParked)
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture, preparedExecutions, withShikigamiFreshDatabase)
import Shikigami.OperationsApprovalsSpec qualified as Approvals
import Shikigami.OperationsAttentionSpec qualified as Attention
import Shikigami.OperationsControlSpec qualified as Control
import Shikigami.OperationsFleetSpec qualified as Fleet
import Shikigami.OperationsHistorySpec qualified as History
import Shikigami.OperationsTraceSpec qualified as Trace
import Shikigami.Runtime (registerRuntimeCatalog)
import Shikigami.Workflow.Identity (knownWorkflowId)
import System.Directory (doesFileExist, renameFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (callProcess)
import System.Timeout (timeout)
import Test.Tasty
import Test.Tasty.HUnit

data Host = Loopback | Mounted deriving stock (Eq, Show)

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "operations"
    [ testCase "standalone examples and sequence gaps" do
        root <- doesFileExist "contracts/operations/v1/openapi.json"
        let path = (if root then "" else "../") <> "contracts/operations/v1/"
        Just (_ :: Client.Capabilities) <- decodeFileStrict (path <> "capabilities.json")
        Just (Object examples) <- decodeFileStrict (path <> "socket.json")
        Just (Success [subscribe, _, snapshot, update, _, _]) <- pure (fromJSON <$> Keys.lookup "observe" examples)
        subscribe @?= Client.subscribe "panel" "run_52e32ba0-0d67-48c9-8824-6d44b5758044"
        Just pos@(Client.Position stream _) <- pure (Client.advance Nothing snapshot)
        Client.advance (Just pos) update @?= Just (Client.Position stream 2)
        Client.advance (Just (Client.Position stream 3)) update @?= Nothing
        Client.advance Nothing update @?= Nothing
        forM_ ["fleet", "overview", "relations", "usage", "resources", "attention", "approvals"] \view -> do
          Just (Success [_, _, sample]) <- pure (fromJSON <$> Keys.lookup (Key.fromText view) examples)
          Just _ <- pure (Client.replacement view sample)
          Client.replacement "unknown" sample @?= Nothing,
      testCase "scoped capabilities on loopback" (scenario fixture Loopback),
      testCase "scoped capabilities on inspection" (scenario fixture Mounted)
    ]

scenario :: DatabaseFixture -> Host -> Assertion
scenario fixture host = withSystemTempDirectory "operator" \dir -> do
  let native = (profile False) {refreshMillis = inspectionLimit 200}
      path = dir <> "/grants"
      settings = OperationsSettings "test" path True False native.allowedOrigins
      config = native {operations = Just settings}
  first <- UUID.toASCIIBytes <$> UUID.nextRandom
  second <- UUID.toASCIIBytes <$> UUID.nextRandom
  receiptToken <- UUID.toASCIIBytes <$> UUID.nextRandom
  auditor <- UUID.toASCIIBytes <$> UUID.nextRandom
  traceToken <- UUID.toASCIIBytes <$> UUID.nextRandom
  historyToken <- UUID.toASCIIBytes <$> UUID.nextRandom
  wide <- UUID.toASCIIBytes <$> UUID.nextRandom
  both <- UUID.toASCIIBytes <$> UUID.nextRandom
  narrow <- UUID.toASCIIBytes <$> UUID.nextRandom
  reviewer <- UUID.toASCIIBytes <$> UUID.nextRandom
  reviewOnly <- UUID.toASCIIBytes <$> UUID.nextRandom
  now <- getCurrentTime
  let entry subject token seconds permissions =
        object
          [ "subject" .= (subject :: Text),
            "token" .= Text.decodeUtf8 token,
            "expires" .= addUTCTime seconds now,
            "operations" .= (permissions :: [Text]),
            "restrictions" .= object ["agent" .= String "portable-note", "repository" .= Null, "objective" .= Null, "run" .= Null]
          ]
      alice = entry "alice" first 300 ["graph.read", "runs.list", "runs.read", "agents.list", "agents.read", "overview.read"]
      bob = entry "bob" second 300 ["commands.submit", "runs.list"]
      publish deployment revision operators = do
        encodeFile (path <> ".new") (object ["deployment" .= (deployment :: Text), "revision" .= (revision :: Int), "operators" .= operators])
        renameFile (path <> ".new") path
      unrestricted subject token permission = case entry subject token 300 [permission] of
        Object fields -> Object (Keys.insert "restrictions" (object ["agent" .= Null, "repository" .= Null, "objective" .= Null, "run" .= Null]) fields)
        _ -> error "expected an operator"
      traceGrant who token extra = case entry who token 300 (["runs.list", "runs.read", "relations.read"] <> extra) of
        Object fields -> Object (Keys.insert "restrictions" (object ["agent" .= Null, "repository" .= String "scope", "objective" .= Null, "run" .= Null]) fields)
        _ -> error "expected an operator"
      spending subject token agent extra = case entry subject token 300 (["runs.read", "runs.list", "usage.read", "roots.read", "capacity.read", "attention.read", "evidence.read", "receipts.read"] <> extra) of
        Object fields -> Object (Keys.insert "restrictions" (object ["agent" .= agent, "repository" .= Null, "objective" .= Null, "run" .= Null]) fields)
        _ -> error "expected an operator"
  publish "test" 1 [alice, bob, spending "wide" wide Null [], spending "narrow" narrow (String "accounting") [], spending "both" both (String "accounting") ["reviews.read"], traceGrant "trace" traceToken [], traceGrant "history" historyToken ["evidence.read"], unrestricted "owner" receiptToken "receipts.read", unrestricted "auditor" auditor "audit.read", entry "review-only" reviewOnly 300 ["reviews.read", "runs.read"], entry "reviewer" reviewer 300 ["relations.read", "runs.read", "graph.read", "reviews.read", "evidence.read", "attention.read"]]
  atRoot <- doesFileExist "agents/proof/portable-note.dhall"
  let load declaration = loadAgent ((if atRoot then "" else "../") <> declaration) >>= either (assertFailure . show) pure
  note <- load "agents/proof/portable-note.dhall"
  hiddenAgent <- load "agents/heartbeat.dhall"
  let catalog = AgentCatalog (Map.fromList [(decl.name, decl) | decl <- [note, hiddenAgent]]) 0
      record lifecycle = Directory.PrincipalRecord (declarationCoordinate "agent_01h000000000000000portable") (declarationCoordinate "other-handle") lifecycle
  current <- newIORef Directory.Active
  directory <- Directory.newDirectoryHandle (readIORef current >>= \state -> Directory.staticDirectorySource [record state])
  refs <- Ref.newReferences
  verify <- Operations.fileVerifier config settings
  withShikigamiFreshDatabase fixture \connection -> do
    tracer <- noopTracer
    withObservedStore tracer (defaultConnectionSettings connection) {poolSize = 1} \store metrics -> do
      registerRuntimeCatalog store
      blocked <- newEmptyMVar
      release <- newEmptyMVar
      offset <- newIORef 0
      let hooks = defaultGraphHooks {clock = addUTCTime <$> readIORef offset <*> getCurrentTime, beforeSend = \name -> when (name == "held") (putMVar blocked () >> takeMVar release)}
          observers = [Pack.ObservationProvider (\wid -> pure (Pack.Observed [Pack.PackObservation wid kind now | kind <- [Pack.MachineWait, Pack.PendingReview, Pack.PendingReview, Pack.CommandOutcome]])), Pack.ObservationProvider (\_ -> threadDelay 600000 >> pure (Pack.Observed []))]
          providers = Operations.Providers catalog directory observers [] [] (Just (refs, store)) (Just (Operations.graphRead refs store)) Nothing Nothing
          inputs = ServerInputs id catalog directory observers [] [] Nothing refs
          serve credential use = case host of
            Mounted -> withServerOperations inputs hooks (Just config) Log.silentLogger (defaultConnectionSettings connection) store metrics \case
              Nothing -> assertFailure "inspection did not start"
              Just runtime -> use runtime.port
            Loopback -> do
              Ops.withFeedHandle (inspectionHttpConfig config) (inspectionFeedConfig config) store \handle -> do
                let testHost config' providers' = testWithApplication (Operations.operationsApplication config' handle verify hooks providers')
                testHost native providers \port -> do
                  manager <- Http.newManager Http.defaultManagerSettings
                  disabled <- Client.fetch manager port methodGet "/v1/shikigami/ops/capabilities" [(hAuthorization, "Bearer " <> first)]
                  Http.responseStatus disabled @?= status404
                testHost config providers {Operations.graphs = Nothing} \port -> do
                  manager <- Http.newManager Http.defaultManagerSettings
                  caps <- Client.discover manager port credential
                  caps.disabled @?= [("graph.read", "unavailable")]
                  caps.feeds @?= ["fleet", "overview"]
                testHost config providers use
          firstPage manager port = do
            page <- Client.fetch manager port methodGet "/v1/shikigami/ops/agents?first=1" [(hAuthorization, "Bearer " <> first)]
            Http.responseStatus page @?= status200
            Just (Object fields) <- pure (decode (Http.responseBody page))
            Just (Object info) <- pure (Keys.lookup "pageInfo" fields)
            Just (String cursor) <- pure (Keys.lookup "endCursor" info)
            pure cursor
          rejectCursor manager port cursor = do
            page <- Client.fetch manager port methodGet ("/v1/shikigami/ops/agents?first=1&after=" <> T.unpack cursor) [(hAuthorization, "Bearer " <> first)]
            Http.responseStatus page @?= status400
            Just (Object fields) <- pure (decode (Http.responseBody page))
            Keys.lookup "code" fields @?= Just (String "invalid_cursor")
      retainedEvents <- newEmptyMVar
      priorCursor <- newEmptyMVar
      serve first \port -> do
        manager <- Http.newManager Http.defaultManagerSettings
        cursor <- firstPage manager port
        writeIORef offset 121
        rejectCursor manager port cursor
        writeIORef offset 0
        firstPage manager port >>= putMVar priorCursor
      serve first \port -> do
        manager <- Http.newManager Http.defaultManagerSettings
        takeMVar priorCursor >>= rejectCursor manager port
        let url = "/v1/shikigami/ops/capabilities"
            auth = (hAuthorization, "Bearer " <> first)
            fetch = Client.fetch manager port methodGet url
            expect status headers = do
              response <- fetch headers
              Http.responseStatus response @?= status
              let bytes = Lazy.toStrict (Http.responseBody response)
              assertBool "no secret in response" (not (any (`BS.isInfixOf` bytes) [first, second]))
              assertBool "request id" (any ((== "X-Request-Id") . fst) (Http.responseHeaders response))
              lookup hContentType (Http.responseHeaders response) @?= Just "application/problem+json"
              Just (Object fields) <- pure (decode (Http.responseBody response))
              Keys.lookup "status" fields @?= Just (toJSON (statusCode status))
        a <- Client.discover manager port first
        b <- Client.discover manager port second
        a.deployment @?= "test"
        a.feeds @?= ["graph", "fleet", "overview"]
        b.feeds @?= ["fleet"]
        a.disabled @?= []
        b.disabled @?= [("commands.submit", "unavailable")]
        forM_ [[], [auth, auth], [(hAuthorization, readCredential)]] (expect status401)
        expect status403 [auth, ("Origin", "https://foreign.invalid")]
        expect status400 [auth, ("X-Operator", "bob")]
        forM_ [url, "/v1/shikigami/ops/ws"] \path -> do
          foreignHost <- Client.fetch manager port methodGet path [(hHost, "foreign.invalid"), auth]
          statusCode (Http.responseStatus foreignHost) @?= 421
          assertBool "reject before verification or upgrade" ("host_not_allowed" `BS.isInfixOf` Lazy.toStrict (Http.responseBody foreignHost))
        when (host == Mounted) do
          forM_ ["/shikigami/ops/capabilities", "/shikigami/ops/v1/capabilities", "/v2/shikigami/ops/capabilities"] \alias ->
            forM_ [auth, (hAuthorization, readCredential)] \credential -> do
              bad <- Client.fetch manager port methodGet alias [credential]
              Http.responseStatus bad @?= status404
          nativeResponse <- Client.fetch manager port methodGet "/keiro/health" [auth]
          Http.responseStatus nativeResponse @?= status401
        response <- fetch [auth]
        Just (Object fields) <- pure (decode (Http.responseBody response))
        fromJSON @Client.Capabilities (Object (Keys.insert "added" Null fields)) @?= fromJSON (Object fields)
        forM_ [Keys.delete "limits" fields, Keys.insert "major" (Number 2) fields] \bad ->
          case fromJSON @Client.Capabilities (Object bad) of
            Error _ -> pure ()
            Success _ -> assertFailure "incompatible capabilities decoded"
        let lifecycle expected available = do
              page <- Client.fetch manager port methodGet "/v1/shikigami/ops/agents" [auth]
              Http.responseStatus page @?= status200
              Just (Object body) <- pure (decode (Http.responseBody page))
              Just (Success [Object edge]) <- pure (fromJSON <$> Keys.lookup "edges" body)
              Just (Object item) <- pure (Keys.lookup "node" edge)
              Keys.lookup "name" item @?= Just (String "portable-note")
              Keys.lookup "recentRuns" item @?= Just (String "/v1/shikigami/ops/runs?agent=portable-note")
              Keys.lookup "directory" item @?= Just (String expected)
              Keys.lookup "admissionAvailable" item @?= Just (Bool available)
              Just (String key) <- pure (Keys.lookup "id" item)
              let url' = "/v1/shikigami/ops/agents/" <> T.unpack key
              detail <- Client.fetch manager port methodGet url' [auth]
              decode (Http.responseBody detail) @?= Just (Object item)
              denied <- Client.fetch manager port methodGet url' [(hAuthorization, "Bearer " <> second)]
              Http.responseStatus denied @?= status404
              pure key
        agent <- lifecycle "unavailable" False
        Right () <- Directory.refreshDirectory directory
        lifecycle "current" True >>= (@?= agent)
        writeIORef current Directory.Paused
        Right () <- Directory.refreshDirectory directory
        lifecycle "current" False >>= (@?= agent)
        root <- doesFileExist "tests/operations/run.sh"
        let bearer token = (hAuthorization, "Bearer " <> token)
        History.history store manager port (bearer receiptToken) (bearer auditor) auth
        BS.writeFile (dir <> "/secrets") ("operator=" <> first <> "\nreceipts=" <> receiptToken <> "\nauditor=" <> auditor <> "\nreviewer=" <> reviewer <> "\n")
        Right aliceScope <- verify (snd auth)
        Right bobScope <- verify ("Bearer " <> second)
        withParked connection \parked -> do
          let wid = knownWorkflowId parked.runId
          callProcess "bash" [(if root then "" else "../") <> "tests/operations/run.sh", "http://127.0.0.1:" <> show port, dir <> "/secrets"]
          (discovered, afterCompletion) <- Fleet.discoverRun store manager port auth (hAuthorization, "Bearer " <> second) parked.runId
          Right ref <- Ref.issueRun refs store aliceScope Operations.ReadGraph wid
          let raw = Ref.referenceText ref
          raw @?= discovered
          assertBool "round trip" (Ref.parseReference raw == Just ref)
          assertBool "reserved segment" (Ref.parseReference "batch" == Nothing)
          let resolve scope = Ref.resolveRun refs store scope Operations.ReadGraph ref
          Right owner <- resolve aliceScope
          Ref.ownerId owner @?= wid
          Operations.commandTargets settings providers aliceScope [(ref, owner)] >>= assertBool "no control links" . null
          resolve bobScope >>= \case
            Left Operations.Missing -> pure ()
            _ -> assertFailure "another credential used the run handle"
          let graphPath = "/v1/shikigami/ops/runs/" <> T.unpack raw <> "/graph"
              poll headers = Client.fetch manager port methodGet graphPath headers
              visible = Keys.delete "observedAt"
          result <- poll [auth]
          Http.responseStatus result @?= status200
          Just (Object graph) <- pure (decode (Http.responseBody result))
          denied <- poll [(hAuthorization, "Bearer " <> second)]
          Http.responseStatus denied @?= status404
          hidden <- Client.fetch manager port methodGet "/v1/shikigami/ops/runs/run_00000000-0000-0000-0000-000000000000/graph" [auth]
          Http.responseStatus hidden @?= status404
          Http.responseBody hidden @?= Http.responseBody denied
          forM_ [(methodPut, [auth, (hOrigin, "https://ops.example")], status405), (methodGet, [auth, (hAccept, "text/html")], status406)] \(method, headers, expected) -> do
            rejected <- Client.fetch manager port method graphPath headers
            Http.responseStatus rejected @?= expected
            Http.responseBody rejected @?= ""
          let connect credential = WS.runClientWith "127.0.0.1" port "/v1/shikigami/ops/ws" WS.defaultConnectionOptions [credential, (hOrigin, "https://ops.example")]
              socket = connect auth
              decodeFrame secrets conn = do
                Just bytes <- timeout 3000000 (WS.receiveData conn :: IO Lazy.ByteString)
                let rawFrame = Text.decodeUtf8 (Lazy.toStrict bytes)
                forM_ (secrets <> [parked.runId, parked.review, "PRIVATE_GRAPH", "inspectReview"]) \secret ->
                  assertBool "private graph identifier" (not (T.isInfixOf secret rawFrame))
                either fail pure (eitherDecode @Value bytes)
              readFrame = decodeFrame ["shikigami.approval"]
              frameType conn kind = do
                Object frame <- readFrame conn
                Keys.lookup "type" frame @?= Just (String kind)
              watch conn = do
                WS.sendTextData conn (encode (Client.subscribe "panel" raw))
                frameType conn "ack"
                initial <- readFrame conn
                Object frame <- pure initial
                Just (Object view) <- pure (Keys.lookup "graph" frame)
                visible view @?= visible graph
                Just position <- pure (Client.advance Nothing initial)
                pure position
              watchSelection conn view = do
                WS.sendTextData conn (encode (Client.watchSelection view view (object ["activity" .= String "waiting"])))
                frameType conn "ack"
              replacement conn view = do
                frame <- readFrame conn
                Just (position, Object body) <- pure (Client.replacement view frame)
                let endpoint = if view == "fleet" then "runs" else "overview"
                fresh <- Client.fetch manager port methodGet ("/v1/shikigami/ops/" <> endpoint <> "?activity=waiting") [auth]
                Just (Object currentBody) <- pure (decode (Http.responseBody fresh))
                visible body @?= visible currentBody
                pure (position, body)
          socket \panel -> do
            WS.sendTextData panel (encode (Client.watchSelection "bad" "fleet" (object ["subject" .= String "bob"])))
            frameType panel "error"
            watchSelection panel "overview"
            (initial, _) <- replacement panel "overview"
            socket \joined -> do
              watchSelection joined "overview"
              (shared, _) <- replacement joined "overview"
              initial @?= shared
              writeIORef current Directory.Active
              Right () <- Directory.refreshDirectory directory
              changed@(_, body) <- replacement joined "overview"
              Keys.lookup "availableAgents" body @?= Just (Number 1)
              replacement panel "overview" >>= (@?= changed)
            writeIORef current Directory.Paused
            Right () <- Directory.refreshDirectory directory
            (_, paused) <- replacement panel "overview"
            Keys.lookup "availableAgents" paused @?= Just (Number 0)
          connect (hAuthorization, "Bearer " <> second) \limited -> do
            WS.sendTextData limited (encode (Client.watchSelection "bad" "overview" (object [])))
            frameType limited "error"
            watchSelection limited "fleet"
            frame <- readFrame limited
            Just _ <- pure (Client.replacement "fleet" frame)
            pure ()
          socket \peer -> do
            firstPosition <- watch peer
            WS.sendTextData peer (encode (Client.subscribe "panel" raw))
            frameType peer "error"
            socket \other -> do
              watch other >>= (@?= firstPosition)
              WS.sendTextData other (encode (object ["version" .= Number 1, "type" .= String "unsubscribe", "id" .= String "panel"]))
              frameType other "unsubscribed"
            let reviewAuth = (hAuthorization, "Bearer " <> reviewer)
                readReview = decodeFrame []
                reviewPoll = do
                  response' <- poll [reviewAuth]
                  Http.responseStatus response' @?= status200
                  Just (Object graph') <- pure (decode (Http.responseBody response'))
                  pure (visible graph')
                follow conn = do
                  WS.sendTextData conn (encode (Client.subscribe "panel" raw))
                  frameType conn "ack"
                  initial <- readReview conn
                  Object fields' <- pure initial
                  Just (Object view) <- pure (Keys.lookup "graph" fields')
                  reviewPoll >>= (@?= visible view)
                  Just position <- pure (Client.advance Nothing initial)
                  pure position
            let lookupInbox credential suffix = Client.fetch manager port methodGet ("/v1/shikigami/ops/approvals" <> suffix) [credential]
                batchInbox credential key = do
                  request <- Http.parseRequest ("http://127.0.0.1:" <> show port <> "/v1/shikigami/ops/approvals/batch")
                  result <- Http.httpLbs request {Http.method = methodPost, Http.requestHeaders = [credential, (hContentType, "application/json")], Http.requestBody = Http.RequestBodyLBS (encode (object ["ids" .= [key, key]]))} manager
                  Http.responseStatus result @?= status200
                  pure (decode @Value (Http.responseBody result))
            inbox <- lookupInbox reviewAuth ""
            Http.responseStatus inbox @?= status200
            Just page@(Object inboxFields) <- pure (decode (Http.responseBody inbox))
            Just (Success [Object inboxEdge]) <- pure (fromJSON <$> Keys.lookup "edges" inboxFields)
            Just row@(Object reviewFields) <- pure (Keys.lookup "node" inboxEdge)
            Just key@(String identifier) <- pure (Keys.lookup "id" reviewFields)
            let suffix = "/" <> T.unpack identifier
                missing = Just (object ["approvals" .= ([] :: [Value]), "missing" .= [key]])
            Keys.lookup "run" reviewFields @?= Just (String raw)
            Keys.lookup "canDecide" reviewFields @?= Just (Bool False)
            forM_ [parked.runId, parked.review, "PRIVATE_GRAPH", "Deliver the"] \secret ->
              assertBool "review data leaked" (not (Text.encodeUtf8 secret `BS.isInfixOf` Lazy.toStrict (encode row)))
            lookupInbox auth suffix >>= \r -> Http.responseStatus r @?= status404
            batchInbox auth key >>= (@?= missing)
            lookupInbox reviewAuth suffix >>= \r -> decode (Http.responseBody r) @?= Just row
            batchInbox reviewAuth key >>= (@?= Just (object ["approvals" .= [row], "missing" .= ([] :: [Value])]))
            connect reviewAuth \inboxPeer -> do
              WS.sendTextData inboxPeer (encode (Client.watchSelection "reviews" "approvals" (object [])))
              frameType inboxPeer "ack"
              frame <- readReview inboxPeer
              Just (_, sample) <- pure (Client.replacement "approvals" frame)
              sample @?= page
            advisory <- Client.fetch manager port methodGet "/v1/shikigami/ops/attention" [reviewAuth]
            assertBool "review episode links to detail" (Text.encodeUtf8 identifier `BS.isInfixOf` Lazy.toStrict (Http.responseBody advisory))
            let relationPage credential = Client.fetch manager port methodGet ("/v1/shikigami/ops/runs/" <> T.unpack raw <> "/relations") [credential]
            relationPage auth >>= \response -> Http.responseStatus response @?= status404
            connect reviewAuth \relations -> do
              let readRelations = do
                    frame <- readReview relations
                    Just (_, page@(Object body)) <- pure (Client.replacement "relations" frame)
                    fresh <- relationPage reviewAuth
                    Http.responseStatus fresh @?= status200
                    decode (Http.responseBody fresh) @?= Just page
                    Just (Success (edges :: [Value])) <- pure (fromJSON <$> Keys.lookup "edges" body)
                    pure edges
              WS.sendTextData relations (encode (Client.watchSelection "trace" "relations" (object ["run" .= raw])))
              frameType relations "ack"
              edges <- readRelations
              original <- reviewPoll
              Just (Success (graphEdges :: [Value])) <- pure (fromJSON <$> Keys.lookup "edges" original)
              let nodes = [node | Object item <- edges, Just (Object node) <- [Keys.lookup "node" item]]
                  waits = [node | node <- nodes, Keys.lookup "blocking" node == Just (Bool True)]
              length waits @?= length graphEdges
              assertBool "review wait present" (any ((== Just (String "approval")) . Keys.lookup "kind") waits)
              assertBool "recorded activity is distinct from waiting" (any ((== Just Null) . Keys.lookup "blocking") nodes)
              forM_ nodes \node -> Keys.lookup "run" node @?= Just Null
              connect reviewAuth \observer -> do
                prior@(Client.Position stream _) <- follow observer
                assertBool "distinct scoped streams" (prior /= firstPosition)
                parked.resolve
                lookupInbox reviewAuth suffix >>= \r -> Http.responseStatus r @?= status404
                batchInbox reviewAuth key >>= (@?= missing)
                dropped <- readReview observer
                Just next <- pure (Client.advance (Just prior) dropped)
                assertBool "review state advanced" (next /= prior)
                connect reviewAuth \fresh -> do
                  restored@(Client.Position currentStream _) <- follow fresh
                  currentStream @?= stream
                  restored @?= next
                unchanged <- poll [auth]
                Just (Object following) <- pure (decode (Http.responseBody unchanged))
                visible following @?= visible graph
                WS.sendTextData peer (encode (object ["version" .= Number 1, "type" .= String "ping"]))
                -- A transient read refusal can race a ping. Discard the
                -- view on stale and require both the full replacement and
                -- pong. No protected change may reach this subscriber.
                let pong = object ["version" .= Number 1, "type" .= String "pong"]
                    stale = object ["version" .= Number 1, "type" .= String "stale", "id" .= String "panel"]
                nextFrame <- readFrame peer
                if nextFrame /= stale
                  then nextFrame @?= pong
                  else do
                    pair <- sequence [readFrame peer, readFrame peer]
                    [Object restored] <- pure (filter (/= pong) pair)
                    Keys.lookup "id" restored @?= Just (String "panel")
                    Just (Object latest) <- pure (Keys.lookup "graph" restored)
                    visible latest @?= visible graph
                    Just _ <- pure (Client.advance Nothing (Object restored))
                    pure ()
              changed <- readRelations
              assertBool "the review wait changed after resolution" (changed /= edges)
            WS.sendTextData peer (encode (object ["version" .= Number 1, "type" .= String "unsubscribe", "id" .= String "panel"]))
            frameType peer "unsubscribed"
            watchSelection peer "fleet"
            (_, waiting) <- replacement peer "fleet"
            Just (Success [_ :: Value]) <- pure (fromJSON <$> Keys.lookup "edges" waiting)
            parked.resume
            (_, finished) <- replacement peer "fleet"
            Keys.lookup "edges" finished @?= Just (toJSON ([] :: [Value]))
            WS.sendTextData peer (encode (object ["version" .= Number 1, "type" .= String "unsubscribe", "id" .= String "fleet"]))
            frameType peer "unsubscribed"
            finish <- afterCompletion
            -- Both subscribers follow one scan past the 100-key boundary.
            -- Only loopback uses the instrumented connection. The production
            -- mount must leave this writer pool untouched.
            let counts = do
                  Right values <- Pool.use store.pool (traverse preparedExecutions ["keiro-workflow-batch-v1", "SELECT a.seq, a.at, a.run_id", "FROM shikigami.agent_run_requests"])
                  pure values
                watchCompleted conn = do
                  WS.sendTextData conn (encode (Client.watchSelection "churn" "overview" (object ["lifecycle" .= String "succeeded"])))
                  frameType conn "ack"
                sample conn total = do
                  frame <- readFrame conn
                  Just (position, Object body) <- pure (Client.replacement "overview" frame)
                  Keys.lookup "total" body @?= Just (toJSON (total :: Int))
                  Keys.lookup "coverage" body @?= Just (String (if total == 123 then "admissions-and-own-receipts" else "partial"))
                  pure position
                detach conn = do
                  WS.sendTextData conn (encode (object ["version" .= Number 1, "type" .= String "unsubscribe", "id" .= String "churn"]))
                  frameType conn "unsubscribed"
            before <- counts
            socket \joined -> do
              watchCompleted peer
              _ <- sample peer 20
              watchCompleted joined
              finish
              forM_ [40, 60, 80, 100, 120, 123] \total -> do
                position <- sample peer total
                sample joined total >>= (@?= position)
              detach joined
              detach peer
            afterDetach <- counts
            -- Seven scans, six previous selections (the last takes two
            -- workflow chunks), one pending lane and six pending rechecks.
            zipWith (-) afterDetach before @?= if host == Loopback then [14, 13, 20] else [0, 0, 0]
            threadDelay 500000
            counts >>= (@?= afterDetach)
            Trace.traceDelegations (host == Loopback) store manager port (bearer traceToken) (bearer historyToken) >>= putMVar retainedEvents
            Attention.resources store manager port (bearer wide) (bearer narrow) auth (bearer both) (bearer reviewOnly)
            socket \heldGraph -> socket \held -> do
              WS.sendTextData heldGraph (encode (Client.subscribe "held" raw))
              frameType heldGraph "ack"
              Just () <- timeout 3000000 (takeMVar blocked)
              WS.sendTextData held (encode (Client.watchSelection "held" "overview" (object [])))
              frameType held "ack"
              Just () <- timeout 3000000 (takeMVar blocked)
              published <- getCurrentTime
              publish "test" 2 []
              putMVar release ()
              putMVar release ()
              forM_ [heldGraph, held, peer] \conn -> do
                closed <- timeout 2000000 (try @WS.ConnectionException (WS.receiveDataMessage conn))
                case closed of
                  Just (Left _) -> pure ()
                  _ -> assertFailure "revoked subscription delivered data or remained active"
              elapsed <- diffUTCTime <$> getCurrentTime <*> pure published
              assertBool "revocation bound" (elapsed < 2)
          short <- UUID.toASCIIBytes <$> UUID.nextRandom
          long <- UUID.toASCIIBytes <$> UUID.nextRandom
          elapsed <- flip diffUTCTime now <$> getCurrentTime
          let permissions = ["agents.list", "runs.list", "overview.read"]
              open token = connect (hAuthorization, "Bearer " <> token)
              startOverview conn = do
                WS.sendTextData conn (encode (Client.watchSelection "overview" "overview" (object ["activity" .= String "waiting"])))
                frameType conn "ack"
                initial <- readFrame conn
                Just (position, _) <- pure (Client.replacement "overview" initial)
                pure position
          publish "test" 3 [entry "short" short (elapsed + 2) permissions, entry "long" long 300 permissions]
          open long \retained -> open short \expiring -> do
            pos <- startOverview retained
            otherPos <- startOverview expiring
            assertBool "distinct subjects have distinct streams" (pos /= otherPos)
            let waitForClose =
                  try @WS.ConnectionException (WS.receiveDataMessage expiring) >>= \case
                    Left _ -> pure ()
                    Right _ -> waitForClose
            Just () <- timeout 3500000 waitForClose
            writeIORef current Directory.Active
            Right () <- Directory.refreshDirectory directory
            let seeActive = do
                  next <- readFrame retained
                  Just (_, Object active) <- pure (Client.replacement "overview" next)
                  when (Keys.lookup "availableAgents" active /= Just (Number 1)) seeActive
            timeout 3000000 seeActive >>= (@?= Just ())
        expect status401 [auth]
        publish "test" 4 [entry "other" first 300 ["graph.read", "runs.list", "runs.read", "agents.list", "agents.read", "overview.read"]]
        expect status503 [auth]
        publish "test" 1 [alice]
        expect status503 [auth]
        publish "other" 3 [alice]
        expect status503 [auth]
        publish "test" 3 [alice, entry "native" (BS.drop 7 readCredential) 300 []]
        expect status503 [auth]
        publish "test" 4 [entry "alice" first (-1) []]
        expect status401 [auth]
        BS.writeFile path "{"
        expect status503 [auth]

      -- Reopen with new credentials. Retired tokens stay retired.
      discovery <- UUID.toASCIIBytes <$> UUID.nextRandom
      reader <- UUID.toASCIIBytes <$> UUID.nextRandom
      publish "test" 5 [entry "alice" discovery 300 ["graph.read", "runs.list", "runs.read", "agents.list", "agents.read", "overview.read"], traceGrant "history" reader ["evidence.read"]]
      serve discovery \port -> do
        manager <- Http.newManager Http.defaultManagerSettings
        takeMVar retainedEvents >>= Trace.reopen manager port (hAuthorization, "Bearer " <> reader)

      let controlHost active use = case host of
            Mounted -> withServerOperations inputs hooks (Just active) Log.silentLogger (defaultConnectionSettings connection) store metrics \case
              Nothing -> assertFailure "inspection did not start"
              Just runtime -> use runtime.port
            Loopback -> do
              let http = inspectionHttpConfig active
              capacity <- Budget.newInspectionBudget http.inspectionLimits
              Ops.withOpsInspectionPool http.inspectionLimits (defaultConnectionSettings connection) \writer -> do
                Ops.withFeedHandle http (inspectionFeedConfig active) store \handle ->
                  testWithApplication (Operations.operationsApplication active handle verify hooks providers {Operations.control = Just (store {pool = writer}, capacity)}) use
      Control.control store config controlHost
      Approvals.decisions connection store config controlHost
