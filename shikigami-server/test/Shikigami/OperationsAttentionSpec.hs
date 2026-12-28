module Shikigami.OperationsAttentionSpec (resources) where

import Baikai.Options (emptyOptions)
import Control.Monad (forM_)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Data.Time
import Hasql.Transaction (Transaction)
import Keiro.Workflow (unWorkflowId, unWorkflowName)
import Keiro.Workflow.Instance (WorkflowStatus (..), upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Error (StoreError)
import Kiroku.Store.Transaction (runTransaction)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import Network.WebSockets qualified as WS
import OperationsClient qualified as Client
import Shikigami.Agent.Name (agentNameText, mkAgentName)
import Shikigami.Agent.Principal (ResolvedAgentIdentity (..), compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (parseRunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow (StepResult (..))
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Decision.ModelCatalog (modelCatalog)
import Shikigami.Execution.AssignmentKey (assignmentIdFor)
import Shikigami.Execution.Coordinate (executionDigest)
import Shikigami.Execution.Identity
import Shikigami.Execution.Quantity
import Shikigami.Execution.Resources
import Shikigami.Execution.ResourcesStore (allocateRootForWorkflowTx)
import Shikigami.Execution.Selection
import Shikigami.Execution.SelectionStore qualified as Calls
import Shikigami.Execution.Usage qualified as Facts
import Shikigami.Record
import Shikigami.Trigger.Enqueue (addressedRunJob)
import System.Timeout (timeout)
import Test.Tasty.HUnit

-- Real admitted calls share a root. A hidden assignment has its own spend.
resources :: KirokuStore -> Http.Manager -> Int -> Header -> Header -> Header -> Header -> Header -> Assertion
resources store manager port wide narrow denied both reviewOnly = do
  now <- getCurrentTime
  rid <- newExecutionRootId
  let jobFor name = do
        Right agent <- pure (mkAgentName name)
        Right key <- pure (parseRunKey ("account-" <> name))
        pure (addressedRunJob now (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key) {executionRootId = Just rid}
      amount = either (error . show) id . parseResourceAmount
      limits = Map.insert Tokens (Limited (amount 100)) (Map.fromList [(d, ExplicitlyUnbounded) | d <- [minBound .. maxBound]])
      transact :: Transaction a -> IO (Either StoreError a)
      transact action = runStoreIO store (runTransaction action)
      admitRun job = do
        let wid = runJobWorkflowId job
            raw = unWorkflowId wid
            workflow = unWorkflowName agentRunWorkflowName
            step name value = recordStepTx (WorkflowStepRow raw workflow 0 name value now)
            key = runKeyText job.idempotencyKey
            assignment = assignmentIdFor raw
        Right principal <- pure (identityText job.identity)
        Right () <- transact do
          upsertInstanceTx raw workflow 0 WfCompleted Nothing
          step "ingest-job" (toJSON job)
          step "complete" (toJSON (StepProduced ()))
          Facts.recordMember (Facts.Member assignment raw (agentNameText job.agentName) principal (Just key) (unWorkflowId <$> job.parentRunWorkflowId) Nothing Nothing 0 Nothing Nothing True)
        Right kind <- pure (mkRecordKind "run.admitted")
        Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= key]))
        stamp <- getCurrentTime
        Right () <- (postgresRecord store.pool).append (RecordEvent stamp (Just wid) principal unspecifiedTier (Just job.agentName) entry)
        Right catalog <- pure (modelCatalog [])
        Right fallback <- pure (defaultBinding stubModel emptyOptions)
        Right selection <- pure (resolveExecutionSelection assignment catalog (Right fallback) Nothing Nothing Nothing Nothing (Just rid) now)
        Right policy <- pure (Calls.callLimitsFor selection Nothing)
        Right operation <- pure (parseOperationId key)
        attempt <- newAttemptId
        let request = AttemptRequest attempt operation (Map.fromList [(ActiveWork, amount 1), (ModelAttempts, amount 1), (Tokens, amount 50), (CostMicroUsd, amount 0)]) EnforcedCeiling
        Right (Right (Calls.NewCall receipt)) <- transact (Calls.reserveSelectionCallTx selection policy request (executionDigest key) now)
        pure receipt
      terminal count = Calls.RecordedOutcome Calls.CallTerminal (Map.fromList [(Tokens, amount count), (CostMicroUsd, amount 0)]) [] Nothing Nothing Nothing (Just (Facts.Observation 1 (Just (fromInteger count)) (Just 0) (Just 0) (Just 0) Nothing (Just (fromInteger count)) Nothing Nothing))
      fetch auth path = Client.fetch manager port methodGet ("/v1/shikigami/ops" <> path) [auth]
      get auth path = do
        response <- fetch auth path
        Http.responseStatus response @?= status200
        Just (Object fields) <- pure (decode (Http.responseBody response))
        pure fields
      totals fields = do
        Just (Object values) <- pure (Keys.lookup "totals" fields)
        Just (Object measure) <- pure (Keys.lookup "total" values)
        pure (Keys.lookup "sent" values, Keys.lookup "uncertain" values, Keys.lookup "known" measure)
      socket = WS.runClientWith "127.0.0.1" port "/v1/shikigami/ops/ws" WS.defaultConnectionOptions [wide, (hOrigin, "https://ops.example")]
      sample conn name = do
        Just (Just frame) <- timeout 5000000 (decode <$> WS.receiveData conn)
        Just (_, Object body) <- pure (Client.replacement name frame)
        pure body
      subscribe conn name filters = do
        WS.sendTextData conn (encode (Client.watchSelection name name filters))
        Just (Just (Object ack)) <- timeout 5000000 (decode <$> WS.receiveData conn)
        Keys.lookup "type" ack @?= Just (String "ack")
        sample conn name
  parent <- jobFor "accounting"
  let pid = runJobWorkflowId parent
  Right (Right enrolled) <- transact (allocateRootForWorkflowTx rid (CompatibilityAgent parent.agentName) parent.agentName pid Nothing (Envelope limits (addUTCTime 3600 now)))
  enrolled @?= rid
  receipt <- admitRun parent
  Right (Right Accepted) <- transact (Calls.finishSelectionCallTx receipt (Calls.CallOutcome Calls.CallTransportUnknown Map.empty [Tokens, CostMicroUsd] Nothing Nothing Nothing))
  private <- jobFor "private-accounting"
  sibling <- admitRun private {parentRunWorkflowId = Just pid}
  Right (Right Accepted) <- transact (Calls.finishSelectionCallTx sibling (terminal 40))
  page <- get narrow "/runs?agent=accounting"
  Just (Success [Object edge]) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" page)
  Just (Object summary) <- pure (Keys.lookup "node" edge)
  Just (String ref) <- pure (Keys.lookup "id" summary)
  let usage = "/runs/" <> T.unpack ref <> "/usage"
      filters = object ["run" .= ref]
      unknown = (Just Null, Just (Number 1), Just Null)
      settled = (Just (Number 1), Just (Number 0), Just (Number 3))
  fetch denied usage >>= \response -> Http.responseStatus response @?= status404
  initial <- get wide usage
  totals initial >>= (@?= unknown)
  Just (String root) <- pure (Keys.lookup "root" initial)
  let balance = "/roots/" <> T.unpack root <> "/resources"
  before <- get wide balance
  Keys.lookup "unknown" before @?= Just (Number 1)
  forM_ [narrow, denied] \auth -> fetch auth balance >>= \response -> Http.responseStatus response @?= status404
  restricted <- get narrow "/resources"
  Keys.lookup "capacity" restricted @?= Just Null
  totals restricted >>= (@?= unknown)
  socket \conn -> do
    first <- subscribe conn "usage" filters
    totals first >>= (@?= unknown)
    Right (Right Accepted) <- transact (Calls.reconcileSelectionCallTx receipt (terminal 3))
    latest <- sample conn "usage"
    totals latest >>= (@?= settled)
  socket \conn -> subscribe conn "usage" filters >>= totals >>= (@?= settled)
  socket \conn -> do
    fleet <- subscribe conn "resources" (object [])
    Just (Object capacity) <- pure (Keys.lookup "capacity" fleet)
    Keys.lookup "maximum" capacity @?= Just (Number 1)
    totals fleet >>= (@?= (Just (Number 2), Just (Number 0), Just (Number 43)))
  get narrow "/resources" >>= totals >>= (@?= settled)
  final <- get wide balance
  Keys.lookup "unknown" final @?= Just (Number 0)
  Just (Success dimensions) <- pure (fromJSON @[Object] <$> Keys.lookup "dimensions" final)
  length dimensions @?= 6
  [tokens] <- pure (filter ((== Just (String "Tokens")) . Keys.lookup "dimension") dimensions)
  Keys.lookup "remaining" tokens @?= Just (Number 57)
  grouped <- get narrow ("/resources/groups?first=1&run=" <> T.unpack ref)
  Just (Success [Object groupEdge]) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" grouped)
  Just (Object node) <- pure (Keys.lookup "node" groupEdge)
  totals node >>= (@?= settled)

  let attention auth query = get auth ("/attention" <> query)
      nodes fields = do
        Just (Success edges) <- pure (fromJSON @[Object] <$> Keys.lookup "edges" fields)
        traverse (\edge' -> do Just (Object item) <- pure (Keys.lookup "node" edge'); pure item) edges
      sources fields = map (Keys.lookup "source") <$> nodes fields
  fetch reviewOnly "/attention" >>= \response -> Http.responseStatus response @?= status404
  hidden <- attention narrow ""
  exposed <- attention both ""
  restrictedSources <- sources hidden
  fullSources <- sources exposed
  length (filter (== Just (String "review")) fullSources) @?= 1
  filter (/= Just (String "review")) fullSources @?= restrictedSources
  length (filter (== Just (String "site")) restrictedSources) @?= 1
  length (filter (== Just (String "command")) restrictedSources) @?= 1
  rows <- nodes exposed
  assertBool "timed out provider isolated" (any ((== Just (String "stale")) . Keys.lookup "coverage") rows)
  forM_ rows \item -> Keys.lookup "actions" item @?= Just (toJSON ([] :: [Value]))
  firstPage <- attention both "?first=1"
  Just (Object info) <- pure (Keys.lookup "pageInfo" firstPage)
  Just (String cursor) <- pure (Keys.lookup "endCursor" info)
  let continuation = "/attention?after=" <> T.unpack cursor
  fetch narrow continuation >>= \response -> Http.responseStatus response @?= status400
  remaining <- get both continuation
  (++) <$> nodes firstPage <*> nodes remaining >>= (@?= rows)
  full <- attention wide ""
  allRows <- attention wide "?first=100" >>= nodes
  assertBool "absent pack explicitly unavailable" (any (\item -> Keys.lookup "source" item == Just (String "watchdog") && Keys.lookup "coverage" item == Just (String "unavailable")) allRows)
  socket \conn -> subscribe conn "attention" (object []) >>= (@?= full)
