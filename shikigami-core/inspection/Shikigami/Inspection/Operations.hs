{-# LANGUAGE DataKinds #-}

-- | Operator requests keep their complete path and never enter native auth.
module Shikigami.Inspection.Operations
  ( operationsApplication,
    measuredApplication,
    Providers (..),
    WorkerProvider (..),
    WorkerReview (..),
    CommandTarget (..),
    commandTargets,
    GraphProvider,
    graphRead,
    renderContract,
    fileVerifier,
    publishRootGrants,
    Verifier,
    Operation (..),
    Target (..),
    Scope,
    permits,
    Fault (..),
  )
where

import Control.Concurrent.Async (race, wait, withAsync)
import Control.Concurrent.MVar
import Control.Concurrent.STM (atomically)
import Control.Exception (SomeAsyncException, SomeException, fromException, throwIO, try)
import Control.Monad (unless, when)
import Control.Monad.IO.Class (liftIO)
import Data.Aeson qualified as A
import Data.ByteString qualified as BS
import Data.ByteString.Builder qualified as Builder
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef
import Data.Maybe (isJust)
import Data.Proxy (Proxy (..))
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time (getCurrentTime)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Keiro.Ops.Http.Budget qualified as Budget
import Keiro.Ops.Http.Config (defaultAllowedHosts)
import Keiro.Ops.Http.Cors (hostGuard)
import Keiro.Ops.Http.Feed qualified as Feed
import Kiroku.Store.Connection (KirokuStore)
import Network.HTTP.Types
import Network.Wai
import Network.Wai.Handler.WebSockets qualified as WaiSocket
import Network.WebSockets qualified as WS
import Servant.Server hiding (Unauthorized, respond)
import Servant.Server.Experimental.Auth (AuthHandler, mkAuthHandler)
import Shikigami.Agent.Catalog (AgentCatalog)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.Directory (DirectoryHandle)
import Shikigami.Flow.Pack (ObservationProvider, SiteReader, WatchdogReader)
import Shikigami.Inspection.Operations.Agents qualified as Agents
import Shikigami.Inspection.Operations.Approvals qualified as Approvals
import Shikigami.Inspection.Operations.Attention qualified as Attention
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Commands qualified as Commands
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Control qualified as Control
import Shikigami.Inspection.Operations.Fleet qualified as Fleet
import Shikigami.Inspection.Operations.Live
import Shikigami.Inspection.Operations.Publication (publishRootGrants)
import Shikigami.Inspection.Operations.Reference (References, RunReference, VerifiedRun, ownerTarget)
import Shikigami.Inspection.Operations.Relations qualified as Relations
import Shikigami.Inspection.Operations.Resources qualified as Resources
import Shikigami.Inspection.Operations.ReviewControl qualified as ReviewControl
import Shikigami.Inspection.Operations.Stats qualified as Stats
import Shikigami.Inspection.Operations.Timeline qualified as Activity
import Shikigami.Inspection.Operations.Worker (WorkerProvider (..), WorkerReview (..))
import Shikigami.Inspection.Settings
import Shikigami.Inspection.TaskGraph (GraphHooks (..))

-- | A registration is an owner implementation, never an implicit grant.
-- Batch handlers are reads even though their transport method is POST.
data Providers = Providers
  { catalog :: !AgentCatalog,
    directory :: !DirectoryHandle,
    observations :: ![ObservationProvider],
    sites :: ![SiteReader],
    watchdogs :: ![WatchdogReader],
    inventory :: !(Maybe (References, KirokuStore)),
    graphs :: !(Maybe GraphProvider),
    workers :: !(Maybe WorkerProvider),
    control :: !(Maybe (KirokuStore, Budget.InspectionBudget))
  }

controlSource :: OperationsSettings -> Providers -> Maybe Control.Source
controlSource settings providers
  | settings.reads && settings.mutations, Just (refs, _) <- providers.inventory, Just (writer, _) <- providers.control = Just (Control.Source refs writer providers.workers)
  | otherwise = Nothing

commandTargets :: OperationsSettings -> Providers -> Scope -> [(RunReference, VerifiedRun)] -> IO [(RunReference, [CommandTarget])]
commandTargets settings providers scope runs
  | isJust (controlSource settings providers),
    settings.deployment == scope.deployment,
    Just (_, store) <- providers.inventory =
      Control.targets providers.workers store scope (filter (permits scope Command . ownerTarget . snd) runs)
  | otherwise = pure []

operationsApplication :: InspectionSettings -> Feed.FeedHandle -> Verifier -> GraphHooks -> Providers -> IO Application
operationsApplication native handle verify hooks providers = do
  counters <- Stats.new
  measuredApplication counters native handle verify hooks providers

measuredApplication :: Stats.Stats -> InspectionSettings -> Feed.FeedHandle -> Verifier -> GraphHooks -> Providers -> IO Application
measuredApplication counters native handle verify hooks providers = do
  live <- newLive counters
  catalog <- Agents.newCatalog hooks.clock providers.catalog providers.directory
  inventory <- traverse (Fleet.newSource hooks.clock) providers.inventory
  relations <- traverse (Relations.newSource hooks.clock providers.graphs providers.sites) providers.inventory
  attention <- traverse (Attention.newSource (isJust (native.operations >>= (\s -> controlSource s providers))) hooks.clock providers.observations providers.watchdogs) providers.inventory
  resources <- traverse (Resources.newSource hooks.clock) providers.inventory
  activity <- traverse (Activity.newSource hooks.clock) providers.inventory
  history <- Commands.newHistory hooks.clock (snd <$> providers.inventory)
  pure (hostGuard defaultAllowedHosts (application live native handle verify hooks providers catalog inventory relations resources attention activity history))

application :: Live -> InspectionSettings -> Feed.FeedHandle -> Verifier -> GraphHooks -> Providers -> Agents.Catalog -> Maybe Fleet.Source -> Maybe Relations.Source -> Maybe Resources.Source -> Maybe Attention.Source -> Maybe Activity.Source -> Commands.History -> Application
application live native handle verify hooks providers catalog inventory relations resources attention activity history request respond = do
  requestId <- UUID.toASCIIBytes <$> UUID.nextRandom
  let send response = do
        let code = statusCode (responseStatus response)
        atomically do
          when (code `elem` [401, 403]) (Stats.add (countersOf live) Stats.Denied 1)
          when (code == 429) (Stats.add (countersOf live) Stats.Overload 1)
          when (pathInfo request == ["v1", "shikigami", "ops", "audit"] && code >= 500) (Stats.add (countersOf live) Stats.AuditUnavailable 1)
          when (mutationPath request && code >= 500) (Stats.add (countersOf live) Stats.CommandUnavailable 1)
        respond (mapResponseHeaders ([("X-Request-Id", requestId), ("Cache-Control", "no-store")] <>) response)
      reject = send . failure
  case native.operations of
    Just settings | settings.reads -> case checkRequest native settings request of
      Left fault -> reject fault
      Right () | requestMethod request == methodOptions -> send (responseLBS status204 [] "")
      Right () | pathInfo request == ["v1", "shikigami", "ops", "ws"] ->
        case (providers.graphs, inventory) of
          (Nothing, Nothing) -> reject Missing
          (sample, _)
            | requestMethod request == methodGet,
              WaiSocket.isWebSocketsReq request -> do
                let headers = credentials request
                    cap = fromIntegral (inspectionLimitInt native.maxRequestBytes)
                    socketOptions =
                      WS.defaultConnectionOptions
                        { WS.connectionFramePayloadSizeLimit = WS.SizeLimit cap,
                          WS.connectionMessageDataSizeLimit = WS.SizeLimit cap
                        }
                checked <- Budget.withInspectionBudget (Feed.handleBudget handle) (inspectionLimitInt native.readDeadlineSeconds) (authenticate verify headers)
                case checked of
                  Left _ -> reject Busy
                  Right (Left fault) -> reject fault
                  Right (Right scope)
                    | (isJust sample && granted scope ReadGraph) || (isJust inventory && (granted scope ListRuns || Relations.enabled scope || Resources.enabled scope || Approvals.enabled scope || Attention.enabled scope)) ->
                        WaiSocket.websocketsOr socketOptions (upgrade live sample inventory relations resources attention catalog hooks native handle scope (revalidate verify headers scope)) (\_ reply -> reply (failure Invalid)) request send
                  Right (Right _) -> reject Forbidden
          _ -> reject Invalid
      Right () | WaiSocket.isWebSocketsReq request -> reject Invalid
      Right () -> do
        let (budget, deadline) = case providers.control of
              Just (_, capacity) | mutationPath request -> (capacity, inspectionLimitInt native.mutationDeadlineSeconds)
              _ -> (Feed.handleBudget handle, inspectionLimitInt native.readDeadlineSeconds)
        result <- Budget.withInspectionAdmission budget $ Stats.counted (countersOf live) (if mutationPath request then Stats.Commands else Stats.Reads) do
          ready <- newEmptyMVar
          delivered <- newEmptyMVar
          let serveRequest = do
                authenticate verify (credentials request) >>= \case
                  Left fault -> putMVar ready (failure fault) >> takeMVar delivered
                  Right scope -> routes native settings providers catalog inventory relations resources attention activity history scope request \response -> do
                    bounded <- capture (inspectionLimitInt native.maxResponseBytes) response
                    fresh <- revalidate verify (credentials request) scope
                    putMVar ready (either failure (const bounded) fresh)
                    takeMVar delivered
          withAsync serveRequest \worker -> do
            outcome <- try @SomeException (Budget.withInspectionDeadline deadline (race (takeMVar ready) (wait worker)))
            case outcome of
              Left err | Just (_ :: SomeAsyncException) <- fromException err -> throwIO err
              Left _ -> reject Internal
              Right (Left _) -> reject Unavailable
              Right (Right (Right _)) -> reject Internal
              Right (Right (Left response)) -> Budget.withInspectionDelivery (inspectionLimitInt native.deliveryDeadlineSeconds) do
                result <- send response
                putMVar delivered result
                wait worker
        either (const (reject Busy)) pure result
    _ -> reject Missing

credentials :: Request -> [BS.ByteString]
credentials request = [value | (name, value) <- requestHeaders request, name == hAuthorization]

checkRequest :: InspectionSettings -> OperationsSettings -> Request -> Either Fault ()
checkRequest native settings request = do
  let headers = requestHeaders request
      origins = [value | (name, value) <- headers, name == "Origin"]
      path = pathInfo request
      maximumBytes = inspectionLimitInt native.maxRequestBytes
      size = BS.length (rawPathInfo request) + BS.length (rawQueryString request) + sum (map (BS.length . snd) headers)
  unless (size <= maximumBytes && case requestBodyLength request of KnownLength n -> n <= fromIntegral maximumBytes; ChunkedBody -> False) (Left TooLarge)
  let batch = batchPath path && requestMethod request == methodPost
      query = queryString request
      keys = map fst query
      filters = ["agent", "trigger", "objective", "lifecycle", "activity", "from", "until"]
      pages = ["first", "last", "after", "before"]
      allowed = case path of
        ["v1", "shikigami", "ops", name] | name `elem` ["commands", "audit"] -> pages <> ["from", "until"]
        ["v1", "shikigami", "ops", "runs", _, collection] | collection `elem` ["relations", "timeline", "evidence"] -> pages
        ["v1", "shikigami", "ops", "resources", "groups"] -> pages <> ["run"]
        ["v1", "shikigami", "ops", name] | name `elem` ["attention", "approvals"] -> pages
        ["v1", "shikigami", "ops", "agents"] -> pages
        ["v1", "shikigami", "ops", "overview"] -> filters
        ["v1", "shikigami", "ops", "runs"] -> pages <> filters
        _ -> []
      paging =
        not (null allowed)
          && requestMethod request == methodGet
          && all (\(key, value) -> key `elem` allowed && isJust value) query
          && length keys == Set.size (Set.fromList keys)
  let mutation = mutationPath request
      idempotency = [value | (name, value) <- headers, name == "Idempotency-Key"]
  unless (not mutation || settings.mutations) (Left Missing)
  unless
    ( not mutation || case reverse path of
        "commands" : _ -> length idempotency == 1
        _ -> null idempotency
    )
    (Left Invalid)
  unless (batch || mutation || case requestBodyLength request of KnownLength 0 -> True; _ -> False) (Left Invalid)
  unless (rawPathInfo request == T.encodeUtf8 ("/" <> T.intercalate "/" path) && all (`notElem` ["", ".", ".."]) path && (BS.null (rawQueryString request) || paging)) (Left Invalid)
  unless (all ((`notElem` ["X-Operator", "X-Forwarded-User", "X-Remote-User", "Cookie", "Sec-WebSocket-Protocol"]) . fst) headers) (Left Invalid)
  case origins of
    [] | batch || requestMethod request `elem` [methodGet, methodHead] && path /= ["v1", "shikigami", "ops", "ws"] -> pure ()
    [origin] | origin `elem` map (T.encodeUtf8 . inspectionOriginText) settings.origins -> pure ()
    _ -> Left Forbidden

mutationPath :: Request -> Bool
mutationPath request = requestMethod request == methodPost && pathInfo request `elem` [["v1", "shikigami", "ops", "commands"], ["v1", "shikigami", "ops", "commands", "preview"]]

batchPath :: [T.Text] -> Bool
batchPath ["v1", "shikigami", "ops", domain, "batch"] = domain `elem` ["agents", "runs", "commands", "approvals"]
batchPath _ = False

routes :: InspectionSettings -> OperationsSettings -> Providers -> Agents.Catalog -> Maybe Fleet.Source -> Maybe Relations.Source -> Maybe Resources.Source -> Maybe Attention.Source -> Maybe Activity.Source -> Commands.History -> Scope -> Application
routes native settings providers catalog inventory relations resources attention activity history scope request =
  serveWithContext
    (Proxy @API)
    (auth :. formatters :. EmptyContext)
    Routes
      { capabilities = \current -> do
          now <- liftIO getCurrentTime
          let limits = Limits (inspectionLimitInt native.maxRequestBytes) (inspectionLimitInt native.maxResponseBytes) (inspectionLimitInt native.maxViews) (inspectionLimitInt native.maxFrameBytes)
              enabled = filter (granted current) ([ListAgents, ReadAgent] <> [ReadGraph | isJust providers.graphs] <> [op | isJust inventory, op <- [ListRuns, ReadRun] <> [ReadRelations | Relations.enabled current] <> [ReadEvidence | Activity.enabled current] <> [ReadReview | Approvals.enabled current] <> [ReadAttention | Attention.enabled current] <> Resources.operations current <> Commands.enabled current <> [DecideReview | isJust (controlSource settings providers), ReviewControl.enabled current] <> [Command | isJust (controlSource settings providers), eligible current] <> [ReadOverview | granted current ListRuns]])
              disabled = [Disabled (operationName op) "unavailable" | op <- [minBound .. maxBound], granted current op, notElem op enabled]
          pure (Ok (Capabilities current.deployment 1 now ("capabilities" : map operationName enabled) (["graph" | ReadGraph <- enabled] <> ["fleet" | ListRuns <- enabled] <> ["overview" | ReadOverview <- enabled] <> ["relations" | ReadRelations <- enabled] <> ["attention" | ReadAttention <- enabled] <> ["approvals" | ReadReview <- enabled] <> [name | ReadUsage <- enabled, name <- ["usage", "resources"]]) limits disabled)),
        history = Commands.handlers history (controlSource settings providers),
        catalog = Agents.handlers (isJust inventory) catalog,
        overview = Fleet.overview inventory catalog,
        fleet = Fleet.handlers inventory (isJust providers.graphs) (commandTargets settings providers),
        listApprovals = \current page -> liftIO (Approvals.list (Attention.approvals <$> attention) current page),
        getApproval = \key current -> liftIO (Approvals.detail (Attention.approvals <$> attention) key current),
        batchGetApprovals = \current ids -> liftIO (Approvals.batch (Attention.approvals <$> attention) current ids),
        listAttention = \current page -> liftIO (Attention.list attention current page),
        getUsage = \ref current -> liftIO (Resources.snapshot resources current (Just ref)),
        getResources = \current -> liftIO (Resources.snapshot resources current Nothing),
        getRootResources = \ref current -> liftIO (Resources.balances resources current ref),
        listUsageGroups = \current target page -> liftIO (Resources.groups resources current target page),
        listTimeline = \ref current page -> liftIO (Activity.list activity Timeline ref current page),
        listEvidence = \ref current page -> liftIO (Activity.list activity Evidence ref current page),
        listRelations = \ref current page -> case relations of
          Nothing -> pure (PageFault Missing (snd (problem Missing)))
          Just provider -> liftIO (Relations.list provider current ref page),
        graph = \ref current -> case providers.graphs of
          Just sample | granted current ReadGraph -> do
            result <- liftIO (sample current ref)
            pure
              ( case result >>= Graph.project Graph.Inspection Graph.emptyAliases of
                  Right (view, _) -> Ok (runGraph view)
                  Left E.Unavailable -> refuse Unavailable
                  Left E.InvalidHistory -> refuse Internal
                  Left _ -> refuse Missing
              )
          _ -> pure (refuse Missing)
      }
    request
  where
    auth :: AuthHandler Request Scope
    auth = mkAuthHandler (const (pure scope))
    formatters =
      defaultErrorFormatters
        { bodyParserErrorFormatter = \_ _ _ -> serverError Invalid,
          -- A failed capture must not outrank the literal batch route's
          -- method, media type or negotiation failure.
          urlParseErrorFormatter = \_ _ _ ->
            if batchPath (pathInfo request)
              then serverError Missing
              else serverError Invalid,
          headerParseErrorFormatter = \_ _ _ -> serverError Invalid,
          notFoundErrorFormatter = const (serverError Missing)
        }

serverError :: Fault -> ServerError
serverError fault = ServerError (statusCode status) (T.unpack body.title) (A.encode body) headers
  where
    (status, body) = problem fault
    headers = [(hContentType, "application/problem+json")] <> [("WWW-Authenticate", "Bearer") | fault == Unauthorized]

failure :: Fault -> Response
failure fault = responseLBS (fst (problem fault)) err.errHeaders err.errBody
  where
    err = serverError fault

-- Materialize only the capped bytes before revalidation and delivery.
capture :: Int -> Response -> IO Response
capture limit response = do
  let (status, headers, stream) = responseToStream response
  chunks <- newIORef (limit, [])
  stream \body ->
    body
      ( \builder -> do
          (remaining, parts) <- readIORef chunks
          let bytes = Lazy.take (fromIntegral remaining + 1) (Builder.toLazyByteString builder)
              left = remaining - fromIntegral (Lazy.length bytes)
          left `seq` writeIORef chunks (left, bytes : parts)
      )
      (pure ())
  (remaining, parts) <- readIORef chunks
  pure (if remaining < 0 then failure TooLarge else responseLBS status headers (mconcat (reverse parts)))
