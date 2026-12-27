{-# LANGUAGE DataKinds #-}

-- | Operator requests keep their complete path and never enter native auth.
module Shikigami.Inspection.Operations
  ( operationsApplication,
    Providers (..),
    CommandTarget (..),
    commandTargets,
    GraphProvider,
    graphRead,
    renderContract,
    fileVerifier,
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
import Control.Exception (SomeAsyncException, SomeException, fromException, throwIO, try)
import Control.Monad (unless)
import Control.Monad.IO.Class (liftIO)
import Data.Aeson qualified as A
import Data.ByteString qualified as BS
import Data.ByteString.Builder qualified as Builder
import Data.ByteString.Lazy qualified as Lazy
import Data.IORef
import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time (getCurrentTime)
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Keiro.Ops.Http.Budget qualified as Budget
import Keiro.Ops.Http.Feed qualified as Feed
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
import Shikigami.Flow.Pack (ObservationProvider)
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Live
import Shikigami.Inspection.Operations.Reference (VerifiedRun, ownerTarget)
import Shikigami.Inspection.Settings
import Shikigami.Inspection.TaskGraph (GraphHooks)

-- | A registration is an owner implementation, never an implicit grant.
-- Batch handlers are reads even though their transport method is POST.
data Providers = Providers
  { catalog :: !AgentCatalog,
    directory :: !DirectoryHandle,
    observations :: ![ObservationProvider],
    graphs :: !(Maybe GraphProvider),
    targets :: !(Maybe (Scope -> VerifiedRun -> IO [CommandTarget]))
  }

data CommandTarget = CommandTarget {operation :: !Text, reference :: !Text}
  deriving stock (Eq, Show)

commandTargets :: OperationsSettings -> Providers -> Scope -> VerifiedRun -> IO [CommandTarget]
commandTargets settings providers scope run
  | settings.reads && settings.mutations,
    settings.deployment == scope.deployment,
    permits scope Command (ownerTarget run),
    Just target <- providers.targets =
      target scope run
  | otherwise = pure []

operationsApplication :: InspectionSettings -> Feed.FeedHandle -> Verifier -> GraphHooks -> Providers -> IO Application
operationsApplication native handle verify hooks providers = do
  live <- newLive
  pure (application live native handle verify hooks providers.graphs)

application :: Live -> InspectionSettings -> Feed.FeedHandle -> Verifier -> GraphHooks -> Maybe GraphProvider -> Application
application live native handle verify hooks provider request respond = do
  requestId <- UUID.toASCIIBytes <$> UUID.nextRandom
  let send = respond . mapResponseHeaders ([("X-Request-Id", requestId), ("Cache-Control", "no-store")] <>)
      reject = send . failure
  case native.operations of
    Just settings | settings.reads -> case checkRequest native settings request of
      Left fault -> reject fault
      Right () | requestMethod request == methodOptions -> send (responseLBS status204 [] "")
      Right () | pathInfo request == ["v1", "shikigami", "ops", "ws"] ->
        case provider of
          Nothing -> reject Missing
          Just sample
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
                    | granted scope ReadGraph ->
                        WaiSocket.websocketsOr socketOptions (upgrade live sample hooks native handle scope (revalidate verify headers scope)) (\_ reply -> reply (failure Invalid)) request send
                  Right (Right _) -> reject Forbidden
          _ -> reject Invalid
      Right () | WaiSocket.isWebSocketsReq request -> reject Invalid
      Right () -> do
        result <- Budget.withInspectionAdmission (Feed.handleBudget handle) do
          ready <- newEmptyMVar
          delivered <- newEmptyMVar
          let serveRequest = do
                authenticate verify (credentials request) >>= \case
                  Left fault -> putMVar ready (failure fault) >> takeMVar delivered
                  Right scope -> routes native provider scope request \response -> do
                    bounded <- capture (inspectionLimitInt native.maxResponseBytes) response
                    fresh <- revalidate verify (credentials request) scope
                    putMVar ready (either failure (const bounded) fresh)
                    takeMVar delivered
          withAsync serveRequest \worker -> do
            outcome <- try @SomeException (Budget.withInspectionDeadline (inspectionLimitInt native.readDeadlineSeconds) (race (takeMVar ready) (wait worker)))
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
  case requestBodyLength request of KnownLength 0 -> pure (); _ -> Left Invalid
  unless (rawPathInfo request == T.encodeUtf8 ("/" <> T.intercalate "/" path) && all (`notElem` ["", ".", ".."]) path && BS.null (rawQueryString request)) (Left Invalid)
  unless (all ((`notElem` ["X-Operator", "X-Forwarded-User", "X-Remote-User", "Cookie", "Sec-WebSocket-Protocol"]) . fst) headers) (Left Invalid)
  case origins of
    [] | requestMethod request `elem` [methodGet, methodHead] && path /= ["v1", "shikigami", "ops", "ws"] -> pure ()
    [origin] | origin `elem` map (T.encodeUtf8 . inspectionOriginText) settings.origins -> pure ()
    _ -> Left Forbidden

routes :: InspectionSettings -> Maybe GraphProvider -> Scope -> Application
routes native provider scope =
  serveWithContext
    (Proxy @API)
    (auth :. formatters :. EmptyContext)
    Routes
      { capabilities = \current -> do
          now <- liftIO getCurrentTime
          let limits = Limits (inspectionLimitInt native.maxRequestBytes) (inspectionLimitInt native.maxResponseBytes) (inspectionLimitInt native.maxViews) (inspectionLimitInt native.maxFrameBytes)
              enabled = [ReadGraph | Just _ <- [provider], granted current ReadGraph]
              disabled = [Disabled (operationName op) "unavailable" | op <- [minBound .. maxBound], granted current op, notElem op enabled]
          pure (Ok (Capabilities current.deployment 1 now ("capabilities" : map operationName enabled) ["graph" | ReadGraph <- enabled] limits disabled)),
        graph = \ref current -> case provider of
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
  where
    auth :: AuthHandler Request Scope
    auth = mkAuthHandler (const (pure scope))
    formatters =
      defaultErrorFormatters
        { bodyParserErrorFormatter = \_ _ _ -> serverError Invalid,
          urlParseErrorFormatter = \_ _ _ -> serverError Invalid,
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
