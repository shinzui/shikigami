module Shikigami.OperationsTraceSpec (traceDelegations) where

import Control.Monad (forM_)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (getCurrentTime)
import Hasql.Pool qualified as Pool
import Keiro.Workflow (unWorkflowId, unWorkflowName)
import Keiro.Workflow.Child (childResultStepName, childSpawnStepName)
import Keiro.Workflow.Child.Schema (registerChildTx)
import Keiro.Workflow.Instance (WorkflowStatus (..), markInstanceSuspendedAwaitingTraced, upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import OperationsClient qualified as Client
import Relay.Pagination
import Relay.Pagination.Conformance
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (parseRunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), TriggerKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.Migrations.TestSupport (preparedExecutions)
import Shikigami.Record
import Shikigami.Trigger.Enqueue (addressedRunJob)
import Test.Tasty.HUnit

data Link = Link !Text !Text !(Maybe Bool) deriving stock (Eq, Show)

instance FromJSON Link where
  parseJSON = withObject "delegation" \row -> do
    String "delegation" <- row .: "kind"
    String "root" <- row .: "source"
    Link <$> row .: "destination" <*> row .: "run" <*> row .: "blocking"

-- The same transaction timestamp deliberately ties all five children.
-- The last sibling belongs to another repository.
traceDelegations :: Bool -> KirokuStore -> Http.Manager -> Int -> Header -> Assertion
traceDelegations local store manager port auth = do
  stamp <- getCurrentTime
  let input name = do
        Right agent <- pure (mkAgentName name)
        Right key <- pure (parseRunKey ("private-trace-" <> name))
        let job = addressedRunJob stamp (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key
        pure job {repository = Just (if name == "hidden" then "other" else "scope")}
  parent <- input "coordinator"
  let pid = runJobWorkflowId parent
      workflow = unWorkflowName agentRunWorkflowName
      step wid name value = recordStepTx (WorkflowStepRow (unWorkflowId wid) workflow 0 name value stamp)
      seed job = do
        let wid = runJobWorkflowId job
        upsertInstanceTx (unWorkflowId wid) workflow 0 WfRunning Nothing
        step wid "ingest-job" (toJSON job)
  children <-
    traverse
      ( \name -> do
          job <- input name
          pure job {parentRunWorkflowId = Just pid, triggerKind = TriggeredByDelegation}
      )
      ["one", "two", "three", "four", "hidden"]
  Right () <-
    runStoreIO
      store
      ( runTransaction do
          seed parent
          forM_ children \child -> do
            let wid = runJobWorkflowId child
            registerChildTx (unWorkflowId wid) workflow (unWorkflowId pid) workflow (childResultStepName wid)
            seed child
            step pid (childSpawnStepName wid) (toJSON ())
      )
  now <- getCurrentTime
  forM_ (parent : children) \job -> do
    Right kind <- pure (mkRecordKind "run.admitted")
    Right principal <- pure (identityText job.identity)
    Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= runKeyText job.idempotencyKey]))
    Right () <- (postgresRecord store.pool).append (RecordEvent now (Just (runJobWorkflowId job)) principal unspecifiedTier (Just job.agentName) entry)
    pure ()
  firstChild : _ <- pure children
  let trace flag = do
        Right () <- runStoreIO store (markInstanceSuspendedAwaitingTraced flag agentRunWorkflowName pid 0 (childResultStepName (runJobWorkflowId firstChild)))
        pure ()
      fetch suffix = Client.fetch manager port methodGet ("/v1/shikigami/ops/runs" <> suffix) [auth]
  trace True
  overview <- fetch "?trigger=event"
  Just (Object page) <- pure (decode (Http.responseBody overview))
  Just (Success [Object only]) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" page)
  Just (Object summary) <- pure (Keys.lookup "node" only)
  Just (String ref) <- pure (Keys.lookup "id" summary)
  let path = "/" <> T.unpack ref <> "/relations"
      readPage request = do
        let forward = request.direction == Forward
            query = (if forward then "?first=" else "?last=") <> show request.pageSize <> maybe "" (\c -> (if forward then "&after=" else "&before=") <> T.unpack (cursorToText c)) request.cursor
        response <- fetch (path <> query)
        Http.responseStatus response @?= status200
        let body = Lazy.toStrict (Http.responseBody response)
        forM_ ["private-trace", "hidden", "scope"] \secret -> assertBool "private link escaped" (not (BS.isInfixOf secret body))
        either fail pure (eitherDecodeStrict' @(Connection Link) body)
      key (Link _ target _) = target
      counts = do
        Right values <- Pool.use store.pool (traverse preparedExecutions ["keiro-workflow-batch-v1", "SELECT 1 FROM keiro.keiro_workflow_steps"])
        pure values
  before <- counts
  initial <- readPage (PageRequest 99 Forward Nothing)
  after <- counts
  zipWith (-) after before @?= if local then [5, 20] else [0, 0]
  fetch (path <> "?first=100") >>= \response -> Http.responseStatus response @?= status400
  let rows = map (.node) initial.edges
  length rows @?= 4
  length [() | Link _ _ (Just True) <- rows] @?= 1
  report <- checkConformance (defaultConformanceConfig 2) key readPage rows
  assertBool (T.unpack (renderConformanceReport report)) (conformancePassed report)
  forM_ rows \(Link alias target _) -> do
    fetch ("/" <> T.unpack target) >>= \response -> Http.responseStatus response @?= status200
    fetch ("/" <> T.unpack alias) >>= \response -> Http.responseStatus response @?= status400
  trace False
  Just cursor <- pure initial.pageInfo.startCursor
  fetch (path <> "?first=1&after=" <> T.unpack (cursorToText cursor)) >>= \response -> Http.responseStatus response @?= status400
  updated <- readPage (PageRequest 20 Forward Nothing)
  [waiting | Link _ _ waiting <- map (.node) updated.edges] @?= replicate 4 Nothing
