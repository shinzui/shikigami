-- | Exercise the browser contract using a real admission and the offline
-- publisher. No receipt, preview or authority row is seeded by the client.
module Shikigami.OperationsControlSpec (control) where

import Control.Concurrent.Async (concurrently)
import Control.Concurrent.MVar
import Control.Monad (forM_)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Keiro.Workflow (unWorkflowId, unWorkflowName)
import Keiro.Workflow.Instance (WorkflowStatus (..), upsertInstanceTx)
import Keiro.Workflow.Schema (WorkflowStepRow (..), recordStepTx)
import Kiroku.Store.Connection (KirokuStore (..))
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import OperationsClient qualified as Client
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (ResolvedAgentIdentity (..), compatibilityIdentity, identityText)
import Shikigami.Agent.Run.Key (parseRunKey, runKeyText)
import Shikigami.Agent.RunJob (RunJob (..), RunRouteKind (..), runJobWorkflowId)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.Execution.Identity
import Shikigami.Execution.Resources
import Shikigami.Execution.ResourcesStore qualified as Store
import Shikigami.Inspection.Operations qualified as Operations
import Shikigami.Inspection.Settings
import Shikigami.Record
import Shikigami.StateRevision (revisionNumber)
import Shikigami.Trigger.Enqueue (addressedRunJob)
import System.Directory (renameFile)
import Test.Tasty.HUnit

control :: KirokuStore -> InspectionSettings -> (InspectionSettings -> (Int -> Assertion) -> Assertion) -> Assertion
control store native serve = do
  Just settings <- pure native.operations
  let config = native {operations = Just settings {mutations = True}}
      path = settings.grantsFile
      staging = path <> ".stage"
      grants = path <> ".roots"
  now <- getCurrentTime
  rid <- newExecutionRootId
  Right agent <- pure (mkAgentName "controlled")
  Right key <- pure (parseRunKey "controlled")
  let job = (addressedRunJob now (compatibilityIdentity agent) agent AgentWorkflowRoute (object []) key) {executionRootId = Just rid}
      wid = runJobWorkflowId job
      workflow = unWorkflowName agentRunWorkflowName
      envelope = Envelope (Map.fromList [(d, ExplicitlyUnbounded) | d <- [minBound .. maxBound]]) (addUTCTime 3600 now)
  Right principal <- pure (identityText job.identity)
  Right (Right allocated) <-
    runStoreIO
      store
      ( runTransaction do
          upsertInstanceTx (unWorkflowId wid) workflow 0 WfRunning Nothing
          recordStepTx (WorkflowStepRow (unWorkflowId wid) workflow 0 "ingest-job" (toJSON job) now)
          Store.allocateRootForWorkflowTx rid (CompatibilityAgent agent) agent wid Nothing envelope
      )
  allocated @?= rid
  Right kind <- pure (mkRecordKind "run.admitted")
  Right entry <- pure (mkRecordEntry kind (object ["idempotencyKey" .= runKeyText key, "root" .= rid]))
  stamp <- getCurrentTime
  Right () <- (postgresRecord store.pool).append (RecordEvent stamp (Just wid) principal unspecifiedTier (Just agent) entry)
  manager <- Http.newManager Http.defaultManagerSettings
  let issue = UUID.toASCIIBytes <$> UUID.nextRandom
      operator subject token permissions = object ["subject" .= (subject :: Text), "token" .= T.decodeUtf8 token, "expires" .= addUTCTime 600 now, "operations" .= (permissions :: [Text]), "restrictions" .= object ["agent" .= Null, "repository" .= Null, "objective" .= Null, "run" .= Null]]
      policy revision operators roots = do
        let document field = object ["deployment" .= settings.deployment, "revision" .= (revision :: Int), field]
        encodeFile staging (document ("operators" .= (operators :: [Value])))
        encodeFile grants (document ("roots" .= (roots :: [Value])))
        Operations.publishRootGrants store config staging grants
      ordinary = ["runs.read", "runs.list", "attention.read"]
      rights = "commands.submit" : "receipts.read" : ordinary
      rootGrant = object ["subject" .= String "supervisor", "root" .= rid, "expires" .= addUTCTime 300 now]
      bearer token = (hAuthorization, "Bearer " <> token)
      origin = (hOrigin, "https://ops.example")
      keyHeader = ("Idempotency-Key", "incident-1")
      base = "/v1/shikigami/ops/"
      fetch port token suffix = Client.fetch manager port methodGet (base <> suffix) [bearer token]
      post port token suffix headers body = do
        req <- Http.parseRequest ("http://127.0.0.1:" <> show port <> base <> suffix)
        Http.httpLbs req {Http.method = methodPost, Http.requestHeaders = bearer token : (hContentType, "application/json") : headers, Http.requestBody = Http.RequestBodyLBS (encode (body :: Value))} manager
      expect code request = do
        response <- request
        Http.responseStatus response @?= code
        let bytes = Lazy.toStrict (Http.responseBody response)
        forM_ [T.encodeUtf8 (executionRootIdText rid), "private incident", "incident-1", "incarnation"] \secret -> assertBool "private control data" (not (BS.isInfixOf secret bytes))
        Just (Object body) <- pure (decode (Http.responseBody response))
        pure body
      check code request = expect code request >> pure ()
      readRoot = do
        Right (Right state) <- runStoreIO store (runTransaction (Store.inspectRootTx rid))
        pure (state.cancelled, revisionNumber state.revision)
      reviewBody target = object ["kind" .= String "stop-root", "target" .= (target :: Text)]
      submission ref = object ["preview" .= (ref :: Text), "confirm" .= True, "reason" .= String "private incident"]
      targetFor port token = do
        page <- expect status200 (fetch port token "runs?agent=controlled")
        Just (Success [Object edge]) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" page)
        Just (Object row) <- pure (Keys.lookup "node" edge)
        Just (String run) <- pure (Keys.lookup "id" row)
        detail <- expect status200 (fetch port token ("runs/" <> T.unpack run))
        Just (Success [Object target]) <- pure (fromJSON @[Value] <$> Keys.lookup "commands" detail)
        Keys.lookup "operation" target @?= Just (String "stop-root")
        Just (String ref) <- pure (Keys.lookup "reference" target)
        pure ref
  first <- issue
  other <- issue
  let operators = [operator "supervisor" first rights, operator "other-supervisor" other rights]
  policy 6 operators [rootGrant] >>= (@?= True)
  renameFile staging path
  before@(_, revision) <- readRoot
  serve native \port -> check status404 (post port first "commands/preview" [origin] (reviewBody "disabled"))
  serve config \port -> do
    target <- targetFor port first
    let review token headers = post port token "commands/preview" headers (reviewBody target)
    check status403 (review first [])
    check status404 (review other [origin])
    reviewed <- expect status200 (review first [origin])
    Keys.lookup "affected" reviewed @?= Just (Number 1)
    Just (String ref) <- pure (Keys.lookup "preview" reviewed)
    let send = post port first "commands" [origin, keyHeader] (submission ref)
    check status400 (post port first "commands" [origin] (submission ref))
    check status400 (post port first "commands" [origin, keyHeader, keyHeader] (submission ref))
    check status404 (post port other "commands" [origin, keyHeader] (submission ref))
    -- A duplicate replacement must roll back retirement, including its
    -- revision. The same next number can then retire every active grant.
    policy 7 operators [rootGrant, rootGrant] >>= (@?= False)
    check status200 (review first [origin])
    policy 7 [] [] >>= (@?= True)
    -- Even the still-active old file cannot spend a revoked preview.
    check status404 send
    policy 6 operators [rootGrant] >>= (@?= False)
    readRoot >>= (@?= before)
  fresh <- issue
  observer <- issue
  policy 8 [operator "supervisor" fresh rights, operator "observer" observer ordinary] [rootGrant] >>= (@?= True)
  renameFile staging path
  resultRef <- newEmptyMVar
  serve config \port -> do
    target <- targetFor port fresh
    reviewed <- expect status200 (post port fresh "commands/preview" [origin] (reviewBody target))
    Just (String ref) <- pure (Keys.lookup "preview" reviewed)
    Just (String operation) <- pure (Keys.lookup "operation" reviewed)
    let send = post port fresh "commands" [origin, keyHeader] (submission ref)
        lookupResult = fetch port fresh ("commands/" <> T.unpack operation)
    check status404 lookupResult
    check status400 (post port fresh "commands" [origin, keyHeader] (object ["preview" .= ref, "confirm" .= False, "reason" .= String "no"]))
    check status400 (post port fresh "commands" [origin, keyHeader] (object ["preview" .= ref, "confirm" .= True, "reason" .= String "no", "actor" .= String "forged"]))
    readRoot >>= (@?= before)
    -- Discard both replies. Only a new receipt read can establish success.
    _ <- concurrently send send
    receipt <- expect status200 lookupResult
    Keys.lookup "id" receipt @?= Just (String operation)
    Keys.lookup "outcome" receipt @?= Just (String "final")
    expect status200 send >>= (@?= receipt)
    check status409 (post port fresh "commands" [origin, ("Idempotency-Key", "incident-2")] (submission ref))
    check status404 (fetch port fresh "audit")
    check status404 (fetch port observer ("commands/" <> T.unpack operation))
    let attention credential = do
          result <- expect status200 (fetch port credential "attention?first=100")
          Just (Success edges) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" result)
          pure [row | Object edge <- edges, Just (Object row) <- [Keys.lookup "node" edge], Keys.lookup "reason" row == Just (String "stop-root-final")]
    attention observer >>= (@?= [])
    attention fresh >>= \items -> length items @?= 1
    putMVar resultRef operation
  operation <- takeMVar resultRef
  readRoot >>= (@?= (StopWork, revision + 1))
  reader <- issue
  policy 9 [operator "supervisor" reader ["receipts.read"]] [] >>= (@?= True)
  renameFile staging path
  serve native \port -> do
    check status404 (fetch port reader "audit")
    check status401 (fetch port fresh "commands")
    check status200 (fetch port reader ("commands/" <> T.unpack operation))
    history <- expect status200 (fetch port reader "commands")
    Just (Success [Object _]) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" history)
    pure ()
  readRoot >>= (@?= (StopWork, revision + 1))
