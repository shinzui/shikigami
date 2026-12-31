-- | Bounded JSON-over-HTTP for outbound sink clients.
--
-- A process constructs one 'Manager' and shares it through 'HttpEnv'. Requests
-- are authenticated only from the opaque 'TokenSource', redirects are disabled,
-- and both directions are bounded independently of the response timeout.
module Shikigami.Sink.Http
  ( HttpLimits (..),
    HttpEnv (..),
    HttpFailure (..),
    HttpFailureReason (..),
    newSinkManager,
    newTypedClientManager,
    unauthenticatedHttpEnv,
    classifyTypedClientError,
    runTypedClient,
    runTypedClientWithHeaders,
    httpFailureIsPermanent,
    renderHttpFailure,
    postJSONWithHeaders,
    postJSON,
  )
where

import Control.Exception (Exception, SomeAsyncException, SomeException, fromException, throwIO, try)
import Control.Monad ((>=>))
import Data.Aeson (encode)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text qualified as Text
import Network.HTTP.Client
  ( BodyReader,
    Manager,
    ManagerSettings (managerModifyRequest, managerModifyResponse, managerResponseTimeout),
    Request,
    RequestBody (..),
    Response,
    brRead,
    checkResponse,
    method,
    newManager,
    parseRequest,
    redirectCount,
    requestBody,
    requestHeaders,
    responseBody,
    responseStatus,
    responseTimeoutMicro,
    withResponse,
  )
import Network.HTTP.Client.TLS (tlsManagerSettings)
import Network.HTTP.Types.Header (Header, hAuthorization, hContentType)
import Network.HTTP.Types.Status (statusCode)
import Servant.Client
  ( BaseUrl,
    ClientEnv (makeClientRequest),
    ClientError (..),
    ClientM,
    ResponseF (responseStatusCode),
    mkClientEnv,
    parseBaseUrl,
    runClientM,
  )
import Shikigami.App.Config
  ( ByteLimit,
    byteLimitBytes,
  )
import Shikigami.Prelude
import Shikigami.Sink.Auth (CredentialFailure, TokenSource (..), credentialToken, staticTokenSource)
import Shikigami.Sink.Auth.Internal (renderAuthHeader)

-- | Independent encoded-request and streamed-response bounds.
data HttpLimits = HttpLimits
  { requestBytes :: !ByteLimit,
    responseBytes :: !ByteLimit
  }
  deriving stock (Generic, Eq)

-- | The process-lifetime resources and policy for one HTTP sink.
data HttpEnv = HttpEnv
  { manager :: !Manager,
    token :: !(Maybe TokenSource),
    limits :: !HttpLimits
  }

-- | Whether retrying the same request may plausibly repair the failure.
data HttpFailure
  = PermanentHttpFailure !HttpFailureReason
  | TransientHttpFailure !HttpFailureReason
  deriving stock (Eq)

-- | Safe failure facts. No exception text, header value, or response body is
-- retained because any of them may contain a credential or remote-controlled
-- data.
data HttpFailureReason
  = InvalidUrl
  | CredentialUnavailable !CredentialFailure
  | RequestTooLarge !Integer !ByteLimit
  | ResponseTooLarge !ByteLimit
  | UnexpectedStatus !Int
  | InvalidResponse
  | RequestSizeUnknown
  | TransportFailure
  deriving stock (Eq)

instance Show HttpFailure where
  show = Text.unpack . renderHttpFailure

instance Show HttpFailureReason where
  show = Text.unpack . renderHttpFailureReason

-- | Construct the shared TLS-capable manager with a 30-second response timeout.
newSinkManager :: IO Manager
newSinkManager =
  newManager
    tlsManagerSettings
      { managerResponseTimeout = responseTimeoutMicro 30_000_000
      }

-- | Reuse an environment's manager and limits without sending its credential.
unauthenticatedHttpEnv :: HttpEnv -> HttpEnv
unauthenticatedHttpEnv HttpEnv {manager, limits} = HttpEnv {manager, token = Nothing, limits}

-- | Test or map a failure without parsing its rendered prose.
httpFailureIsPermanent :: HttpFailure -> Bool
httpFailureIsPermanent = \case
  PermanentHttpFailure _ -> True
  TransientHttpFailure _ -> False

-- | A bounded, secret-free diagnostic suitable for sink outcomes and logs.
renderHttpFailure :: HttpFailure -> Text
renderHttpFailure = \case
  PermanentHttpFailure reason -> "permanent HTTP failure: " <> renderHttpFailureReason reason
  TransientHttpFailure reason -> "transient HTTP failure: " <> renderHttpFailureReason reason

renderHttpFailureReason :: HttpFailureReason -> Text
renderHttpFailureReason = \case
  InvalidUrl -> "invalid URL"
  CredentialUnavailable failure -> "credential unavailable: " <> Text.pack (show failure)
  RequestTooLarge actual limit ->
    "request body is "
      <> Text.pack (show actual)
      <> " bytes; limit is "
      <> Text.pack (show (byteLimitBytes limit))
  ResponseTooLarge limit ->
    "response body exceeds " <> Text.pack (show (byteLimitBytes limit)) <> " bytes"
  UnexpectedStatus code -> "unexpected status " <> Text.pack (show code)
  InvalidResponse -> "invalid response"
  RequestSizeUnknown -> "request body size is unknown"
  TransportFailure -> "transport error"

-- | POST one encoded JSON value with additional non-authentication headers.
--
-- Caller headers cannot replace @content-type@ or @authorization@. A configured
-- credential source fails closed before URL parsing or network IO. All remote
-- exceptions collapse to a stable transport category.
postJSONWithHeaders :: (ToJSON a) => HttpEnv -> [Header] -> Text -> a -> IO (Either HttpFailure LBS.ByteString)
postJSONWithHeaders env extraHeaders url body = do
  let encoded = encode body
      requestLimit = (.requestBytes) ((.limits) env)
      actualBytes = toInteger (LBS.length encoded)
  if actualBytes > toInteger (byteLimitBytes requestLimit)
    then pure (Left (PermanentHttpFailure (RequestTooLarge actualBytes requestLimit)))
    else
      resolveHeaders ((.token) env) extraHeaders >>= \case
        Left failure -> pure (Left (TransientHttpFailure (CredentialUnavailable failure)))
        Right headers -> do
          parsed <- trySynchronous (parseRequest (Text.unpack url)) :: IO (Either SomeException Request)
          case parsed of
            Left _ -> pure (Left (PermanentHttpFailure InvalidUrl))
            Right request -> execute env encoded headers request

-- | 'postJSONWithHeaders' without caller-supplied headers.
postJSON :: (ToJSON a) => HttpEnv -> Text -> a -> IO (Either HttpFailure LBS.ByteString)
postJSON env = postJSONWithHeaders env []

resolveHeaders :: Maybe TokenSource -> [Header] -> IO (Either CredentialFailure [Header])
resolveHeaders source extraHeaders =
  case source of
    Nothing -> pure (Right baseHeaders)
    Just TokenSource {fetchToken} -> fmap (fmap (\value -> (hAuthorization, renderAuthHeader value) : baseHeaders)) fetchToken
  where
    baseHeaders = (hContentType, "application/json") : filter callerHeaderAllowed extraHeaders

callerHeaderAllowed :: Header -> Bool
callerHeaderAllowed (name, _) = name /= hAuthorization && name /= hContentType

execute :: HttpEnv -> LBS.ByteString -> [Header] -> Request -> IO (Either HttpFailure LBS.ByteString)
execute env encoded headers request = do
  result <-
    trySynchronous
      ( withResponse configured ((.manager) env) \response -> do
          bounded <- readBounded ((.responseBytes) ((.limits) env)) (responseBody response)
          pure case bounded of
            Left failure -> Left failure
            Right responseBytes' -> classifyResponse response responseBytes'
      ) ::
      IO (Either SomeException (Either HttpFailure LBS.ByteString))
  pure case result of
    Left _ -> Left (TransientHttpFailure TransportFailure)
    Right answer -> answer
  where
    configured =
      request
        { method = "POST",
          requestBody = RequestBodyLBS encoded,
          requestHeaders = headers,
          redirectCount = 0,
          checkResponse = \_ _ -> pure ()
        }

classifyResponse :: Response body -> LBS.ByteString -> Either HttpFailure LBS.ByteString
classifyResponse response bytes
  | code >= 200 && code < 300 = Right bytes
  | otherwise = Left (classifyStatus code)
  where
    code = statusCode (responseStatus response)

readBounded :: ByteLimit -> BodyReader -> IO (Either HttpFailure LBS.ByteString)
readBounded limit = go 0 []
  where
    maximumBytes = byteLimitBytes limit

    go total chunks reader = do
      chunk <- brRead reader
      if BS.null chunk
        then pure (Right (LBS.fromChunks (reverse chunks)))
        else do
          let next = total + BS.length chunk
          if next > maximumBytes
            then pure (Left (PermanentHttpFailure (ResponseTooLarge limit)))
            else go next (chunk : chunks) reader

classifyStatus :: Int -> HttpFailure
classifyStatus code
  | code `elem` [408, 425, 429] = TransientHttpFailure (UnexpectedStatus code)
  | code >= 500 && code < 600 = TransientHttpFailure (UnexpectedStatus code)
  | otherwise = PermanentHttpFailure (UnexpectedStatus code)

-- | Convert servant-client failures without retaining its request, response
-- body, arbitrary headers, or exception rendering.
classifyTypedClientError :: ClientError -> HttpFailure
classifyTypedClientError = \case
  FailureResponse _ response -> classifyStatus (statusCode (responseStatusCode response))
  DecodeFailure _ response -> unreadable response
  UnsupportedContentType _ response -> unreadable response
  InvalidContentTypeHeader response -> unreadable response
  ConnectionError wrapped -> classifyTypedClientException wrapped
  where
    -- An API that declares its error bodies makes the client read them. A proxy
    -- in front of it answers 503 in its own format, which must stay a 503.
    unreadable response
      | code >= 400 = classifyStatus code
      | otherwise = PermanentHttpFailure InvalidResponse
      where
        code = statusCode (responseStatusCode response)

-- | Run one generated servant-client action (a service binding's typed
-- client, Danwa's for one) while catching both servant errors and the
-- private policy exceptions that manager hooks may throw before http-client has
-- entered its own exception wrapper.
runTypedClient :: ClientEnv -> ClientM a -> IO (Either HttpFailure a)
runTypedClient clientEnv action =
  trySynchronous (runClientM action clientEnv) <&> \case
    Left wrapped -> Left (classifyTypedClientException wrapped)
    Right (Left failure) -> Left (classifyTypedClientError failure)
    Right (Right value) -> Right value

-- | Run one generated servant-client action with dispatch-scoped W3C trace
-- headers.
--
-- The 'ClientEnv' override is local to this call, so concurrent deliveries
-- cannot leak context into one another. Only the two W3C propagation headers
-- are accepted; authentication remains owned by the host-scoped manager hook.
runTypedClientWithHeaders :: [Header] -> ClientEnv -> ClientM a -> IO (Either HttpFailure a)
runTypedClientWithHeaders extraHeaders clientEnv =
  runTypedClient
    clientEnv
      { makeClientRequest = \baseUrl request -> do
          outgoing <- makeClientRequest clientEnv baseUrl request
          pure
            outgoing
              { requestHeaders =
                  traceHeaders
                    <> filter ((`notElem` traceHeaderNames) . fst) (requestHeaders outgoing)
              }
      }
  where
    traceHeaders = filter ((`elem` traceHeaderNames) . fst) extraHeaders
    traceHeaderNames = ["traceparent", "tracestate"]

classifyTypedClientException :: SomeException -> HttpFailure
classifyTypedClientException wrapped =
  case fromException wrapped of
    Just (TypedClientCredentialUnavailable failure) -> TransientHttpFailure (CredentialUnavailable failure)
    Just (TypedClientRequestTooLarge actual limit) -> PermanentHttpFailure (RequestTooLarge actual limit)
    Just (TypedClientResponseTooLarge limit) -> PermanentHttpFailure (ResponseTooLarge limit)
    Just TypedClientRequestSizeUnknown -> PermanentHttpFailure RequestSizeUnknown
    Nothing -> TransientHttpFailure TransportFailure

-- | Convert only synchronous failures. Workflow cancellation and process-level
-- asynchronous exceptions must remain able to stop an in-flight sink request.
trySynchronous :: IO value -> IO (Either SomeException value)
trySynchronous action =
  try action >>= \case
    Left failure ->
      case fromException failure :: Maybe SomeAsyncException of
        Just _ -> throwIO failure
        Nothing -> pure (Left failure)
    Right value -> pure (Right value)

data TypedClientFailure
  = TypedClientCredentialUnavailable !CredentialFailure
  | TypedClientRequestTooLarge !Integer !ByteLimit
  | TypedClientResponseTooLarge !ByteLimit
  | TypedClientRequestSizeUnknown

instance Show TypedClientFailure where
  show = \case
    TypedClientCredentialUnavailable failure -> "typed client credential unavailable: " <> show failure
    TypedClientRequestTooLarge actual limit -> "typed client request is " <> show actual <> " bytes; limit is " <> show (byteLimitBytes limit)
    TypedClientResponseTooLarge limit -> "typed client response exceeds " <> show (byteLimitBytes limit) <> " bytes"
    TypedClientRequestSizeUnknown -> "typed client request size is unknown"

instance Exception TypedClientFailure

newTypedManager :: HttpLimits -> Maybe TokenSource -> IO Manager
newTypedManager httpLimits source =
  newManager
    baseSettings
      { managerResponseTimeout = responseTimeoutMicro 30_000_000,
        managerModifyRequest = managerModifyRequest baseSettings >=> configureTypedRequest httpLimits source,
        managerModifyResponse = managerModifyResponse baseSettings >=> boundTypedResponse ((.responseBytes) httpLimits)
      }
  where
    baseSettings = tlsManagerSettings

-- | The same bounded, non-redirecting policy for another process-owned typed
-- client. One credential scope owns each manager; a client never supplies a
-- serialized header or inherits a token for another endpoint.
newTypedClientManager :: HttpLimits -> Maybe TokenSource -> IO Manager
newTypedClientManager = newTypedManager

configureTypedRequest :: HttpLimits -> Maybe TokenSource -> Request -> IO Request
configureTypedRequest httpLimits source request = do
  checkedBody <- checkTypedRequestBody ((.requestBytes) httpLimits) (requestBody request)
  headers <- case source of
    Nothing -> pure (filter ((/= hAuthorization) . fst) (requestHeaders request))
    Just TokenSource {fetchToken} ->
      fetchToken >>= \case
        Left failure -> throwIO (TypedClientCredentialUnavailable failure)
        Right bearer -> pure ((hAuthorization, renderAuthHeader bearer) : filter ((/= hAuthorization) . fst) (requestHeaders request))
  pure
    request
      { requestBody = checkedBody,
        requestHeaders = headers,
        redirectCount = 0
      }

checkTypedRequestBody :: ByteLimit -> RequestBody -> IO RequestBody
checkTypedRequestBody limit body = case body of
  RequestBodyLBS bytes -> checked (toInteger (LBS.length bytes)) body
  RequestBodyBS bytes -> checked (toInteger (BS.length bytes)) body
  RequestBodyBuilder size _ -> checked (toInteger size) body
  RequestBodyStream size _ -> checked (toInteger size) body
  RequestBodyStreamChunked _ -> throwIO TypedClientRequestSizeUnknown
  RequestBodyIO build -> build >>= checkTypedRequestBody limit
  where
    checked actual original
      | actual > toInteger (byteLimitBytes limit) = throwIO (TypedClientRequestTooLarge actual limit)
      | otherwise = pure original

boundTypedResponse :: ByteLimit -> Response BodyReader -> IO (Response BodyReader)
boundTypedResponse limit response = do
  totalRef <- newIORef 0
  let original = responseBody response
      bounded = do
        chunk <- brRead original
        total <- readIORef totalRef
        let next = total + BS.length chunk
        if next > byteLimitBytes limit
          then throwIO (TypedClientResponseTooLarge limit)
          else writeIORef totalRef next >> pure chunk
  pure response {responseBody = bounded}
