-- | Administrative graphs are only ever built with the dedicated inspection
-- store. No credentials or inbox reader enter this module.
module Shikigami.Inspection.TaskGraph (withGraphs, SocketProtocol (..), AttachView, connectionLoop, GraphHooks (..), defaultGraphHooks, GraphStats (..)) where

import Control.Concurrent.Async (race_)
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception (SomeAsyncException, SomeException, bracket, bracket_, catch, evaluate, finally, fromException, throwIO, try)
import Control.Monad (forM_, forever, guard, unless, when)
import Data.Aeson (Value (..), encode, object, toJSON, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Char (isAlphaNum, isAscii)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Sequence (ViewL ((:<)), (|>))
import Data.Sequence qualified as Seq
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as Text
import Data.Time (UTCTime, getCurrentTime)
import Keiro.Ops.Http.Budget qualified as Budget
import Keiro.Ops.Http.Config (defaultAllowedHosts)
import Keiro.Ops.Http.Cors qualified as Cors
import Keiro.Ops.Http.Feed qualified as Feed
import Keiro.Wake qualified as Wake
import Keiro.Workflow.Types (WorkflowId, mkWorkflowId, unWorkflowId)
import Kiroku.Store.Connection (KirokuStore)
import Network.HTTP.Types
import Network.Wai
import Network.Wai.Handler.WebSockets qualified as WaiWS
import Network.WebSockets qualified as WS
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.TaskGraph qualified as G
import Shikigami.AgentRun.Watch qualified as W
import Shikigami.Inspection.Operations.Stats qualified as Stats
import Shikigami.Inspection.Settings

-- Qualification can pause a real sample or write, never replace owner facts.
data GraphHooks = GraphHooks
  { beforeSample :: !(IO ()),
    beforeRead :: !(IO ()),
    beforeSend :: !(Text -> IO ()),
    clock :: !(IO UTCTime),
    notifications :: !Bool
  }

defaultGraphHooks :: GraphHooks
defaultGraphHooks = GraphHooks (pure ()) (pure ()) (const (pure ())) getCurrentTime True

data GraphStats = GraphStats {workers :: !Int, viewers :: !Int, reads :: !Integer, activeReads :: !Int, queued :: !Int, bytes :: !Integer} deriving stock (Eq, Show)

withGraphs :: GraphHooks -> InspectionSettings -> Feed.FeedHandle -> KirokuStore -> (Application -> IO GraphStats -> IO a) -> IO a
withGraphs hooks settings handle store use = do
  stats <- newTVarIO (GraphStats 0 0 0 0 0 0)
  let observe wid =
        bracket_
          (atomically (modifyTVar' stats (\s -> s {reads = s.reads + 1, activeReads = s.activeReads + 1})))
          (atomically (modifyTVar' stats (\s -> s {activeReads = s.activeReads - 1})))
          (hooks.beforeRead >> E.explainRun store wid hooks.clock Nothing)
      source = W.Source G.Inspection observe hooks.clock (if hooks.notifications then Wake.wakeSignalFromStore store else pure Wake.neverWake) hooks.beforeSample
      limits = W.Limits views (views * inspectionLimitInt settings.maxConnections) refresh refresh
      budget = W.Budget \action -> do
        result <- Budget.withInspectionBudget permit deadline do
          Feed.checkFeedSchema handle >>= \case
            Feed.FeedSchemaMatches -> Just <$> action
            _ -> pure Nothing
        pure (either (const Nothing) id result)
  W.withRegistry limits source budget \registry -> do
    let snapshot = do
          (workers, viewers) <- W.counts registry
          s <- readTVarIO stats
          pure s {workers, viewers}
        application req respond
          | requestMethod req /= methodGet = refuse status405 "method"
          | BS.length (rawPathInfo req) + BS.length (rawQueryString req) > cap || any (\(name, value) -> name == hOrigin && BS.length value > cap) (requestHeaders req) = refuse status413 "request_too_large"
          | not (Cors.originAllowed defaultAllowedHosts (map inspectionOriginText settings.allowedOrigins) (isSecure req) (requestHeaders req)) = refuse status403 "origin"
          | not (BS.null (rawQueryString req)) || hasBody req = refuse status400 "invalid_request"
          | otherwise = case pathInfo req of
              ["ws"]
                | WaiWS.isWebSocketsReq req ->
                    WaiWS.websocketsOr options (upgrade settings handle hooks stats registry) (\_ send -> send (failure status400 "upgrade_required")) req respond
              ["runs", raw, "graph"]
                | not (WaiWS.isWebSocketsReq req),
                  Just wid <- runKey cap raw -> do
                    admitted <- Budget.withInspectionAdmission permit do
                      outcome <- safe (Budget.withInspectionDeadline deadline (poll observe wid))
                      let response = case outcome of
                            Nothing -> failure status503 "unavailable"
                            Just (Left _) -> failure status504 "timeout"
                            Just (Right value) -> value
                      Budget.withInspectionDelivery (inspectionLimitInt settings.deliveryDeadlineSeconds) (respond response)
                    either (const (refuse status503 "busy")) pure admitted
              _ -> refuse status400 "invalid_request"
          where
            refuse status code = respond (failure status code)
    use application snapshot
  where
    hasBody req = case requestBodyLength req of
      KnownLength 0 -> False
      _ -> True
    cap = inspectionLimitInt settings.maxRequestBytes
    options = WS.defaultConnectionOptions {WS.connectionFramePayloadSizeLimit = WS.SizeLimit (fromIntegral cap), WS.connectionMessageDataSizeLimit = WS.SizeLimit (fromIntegral cap)}
    views = inspectionLimitInt settings.maxViews
    refresh = inspectionLimitInt settings.refreshMillis * 1000
    permit = Feed.handleBudget handle
    deadline = inspectionLimitInt settings.readDeadlineSeconds
    poll observe wid =
      Feed.checkFeedSchema handle >>= \case
        Feed.FeedSchemaDrift -> pure (failure status409 "schema_drift")
        Feed.FeedSchemaReadFailed -> pure (failure status503 "unavailable")
        Feed.FeedSchemaMatches -> do
          result <- observe wid
          case result >>= G.project G.Inspection G.emptyAliases of
            Left err -> pure (failure (failureStatus err) (reason err))
            Right (graph, _) -> do
              body <- Budget.encodeBounded (inspectionLimitInt settings.maxResponseBytes) (object ["version" .= (1 :: Int), "graph" .= graph])
              pure (maybe (failure status413 "result_too_large") (responseLBS status200 headers) body)

runKey :: Int -> Text -> Maybe WorkflowId
runKey cap raw
  | BS.length (Text.encodeUtf8 raw) <= cap = either (const Nothing) Just (mkWorkflowId raw)
  | otherwise = Nothing

failureStatus :: E.Failure -> Status
failureStatus = \case
  E.MissingAdmission -> status404
  E.NotRetained -> status410
  E.InvalidHistory -> status409
  E.Unavailable -> status503

reason :: E.Failure -> Text
reason = \case
  E.MissingAdmission -> "missing_admission"
  E.NotRetained -> "not_retained"
  E.InvalidHistory -> "invalid_history"
  E.Unavailable -> "unavailable"

headers :: ResponseHeaders
headers = [(hContentType, "application/json"), (hCacheControl, "no-store")]

failure :: Status -> Text -> Response
failure status code = responseLBS status headers (encode (problem code))

problem :: Text -> Value
problem code = object ["version" .= (1 :: Int), "type" .= ("error" :: Text), "code" .= code]

safe :: IO a -> IO (Maybe a)
safe action =
  try action >>= \case
    Right value -> pure (Just value)
    Left (err :: SomeException)
      | Just (_ :: SomeAsyncException) <- fromException err -> throwIO err
      | otherwise -> pure Nothing

upgrade :: InspectionSettings -> Feed.FeedHandle -> GraphHooks -> TVar GraphStats -> W.Registry -> WS.ServerApp
upgrade settings handle hooks stats registry pending = do
  let deliver :: IO a -> IO a
      deliver = Budget.withInspectionDelivery (inspectionLimitInt settings.deliveryDeadlineSeconds)
      reject code label =
        deliver
          ( WS.rejectRequestWith
              pending
              WS.defaultRejectRequest
                { WS.rejectCode = code,
                  WS.rejectMessage = "Inspection refused",
                  WS.rejectHeaders = headers,
                  WS.rejectBody = Lazy.toStrict (encode (problem label))
                }
          )
  slot <- Feed.withFeedConnection handle do
    checked <- safe (Budget.withInspectionBudget (Feed.handleBudget handle) (inspectionLimitInt settings.readDeadlineSeconds) (Feed.checkFeedSchema handle))
    case checked of
      Just (Right Feed.FeedSchemaMatches) -> deliver (WS.acceptRequest pending) >>= connectionLoop Nothing Native settings handle hooks stats registry
      Just (Right Feed.FeedSchemaDrift) -> reject 409 "schema_drift"
      Just (Left Budget.InspectionTimedOut) -> reject 504 "timeout"
      _ -> reject 503 "unavailable"
  maybe (reject 503 "connection_limit") pure slot

data Command = Subscribe !Text !WorkflowId | SubscribeView !Text !Text !Aeson.Object | Unsubscribe !Text | Ping

parseCommand :: Int -> Value -> Maybe Command
parseCommand cap (Object fields) = do
  let get key = KeyMap.lookup key fields
      identifier = do
        String name <- get "id"
        guard (not (T.null name) && T.length name <= 64 && T.all (\c -> isAscii c && (isAlphaNum c || c `elem` ("-_." :: String))) name)
        pure name
  guard (get "version" == Just (Number 1))
  case (get "type", KeyMap.size fields) of
    (Just (String "ping"), 2) -> Just Ping
    (Just (String "unsubscribe"), 3) -> Unsubscribe <$> identifier
    (Just (String "subscribe"), 5) -> do
      String view <- get "view"
      Object filters <- get "filters"
      SubscribeView <$> identifier <*> pure view <*> pure filters
    (Just (String "subscribe"), 4) -> do
      String raw <- get "run"
      Subscribe <$> identifier <*> runKey cap raw
    _ -> Nothing
parseCommand _ _ = Nothing

tag :: Text -> Value -> Value
tag name (Object fields) = Object (KeyMap.insert "id" (String name) fields)
tag _ other = other

control :: Text -> Value
control kind = object ["version" .= (1 :: Int), "type" .= kind]

-- The generation token also distinguishes two uses of one client id.
type Token = TVar Bool

data Packet = Packet {name :: !Text, owner :: !(Maybe Token), final :: !Bool, payload :: !BS.ByteString}

data Queue = Queue {pending :: !(Seq.Seq Packet), flying :: !(Maybe Packet), closed :: !Bool}

emptyQueue :: Queue
emptyQueue = Queue Seq.empty Nothing False

-- Recompute only on purge. A dequeue transfers the reservation to the
-- writer. It is released after delivery, including on cancellation.
data Outbox = Outbox {counters :: !(Maybe Stats.Stats), queue :: !(TVar Queue), totals :: !(TVar GraphStats), capacity :: !Int, byteCap :: !Integer, frameCap :: !Int, used :: !(TVar Integer)}

charge :: Outbox -> Int -> Integer -> STM ()
charge box n size = do
  forM_ box.counters \counter -> do
    Stats.add counter Stats.Queued (toInteger n)
    Stats.add counter Stats.QueuedBytes size
    used <- readTVar box.used
    q <- readTVar box.queue
    Stats.high counter Stats.PeakQueue (toInteger (Seq.length q.pending + fromEnum (isJust q.flying) + n))
    Stats.high counter Stats.PeakBytes (used + size)
  modifyTVar' box.used (+ size)
  modifyTVar' box.totals (\s -> s {queued = s.queued + n, bytes = s.bytes + size})

sizeOf :: Packet -> Integer
sizeOf = toInteger . BS.length . (.payload)

purge :: Outbox -> Token -> STM ()
purge box token = do
  q <- readTVar box.queue
  let (obsolete, rest) = Seq.partition ((== Just token) . (.owner)) q.pending
  forM_ box.counters (\counter -> Stats.add counter Stats.Dropped (toInteger (Seq.length obsolete)))
  charge box (negate (Seq.length obsolete)) (negate (sum (fmap sizeOf obsolete)))
  writeTVar box.queue q {pending = rest}

offer :: Outbox -> Packet -> STM Bool
offer box packet = do
  q <- readTVar box.queue
  size <- readTVar box.used
  if q.closed || Seq.length q.pending + fromEnum (isJust q.flying) >= box.capacity || size + sizeOf packet > box.byteCap || BS.length packet.payload > box.frameCap
    then forM_ box.counters (\counter -> Stats.add counter Stats.Dropped 1) >> pure False
    else do
      charge box 1 (sizeOf packet)
      writeTVar box.queue q {pending = q.pending |> packet}
      pure True

offerControl :: Outbox -> Packet -> STM ()
offerControl box packet = offer box packet >>= \ok -> unless ok (modifyTVar' box.queue (\q -> q {closed = True}))

takePacket :: Feed.FeedHandle -> Outbox -> STM (Maybe Packet)
takePacket handle box = do
  q <- readTVar box.queue
  stop <- Feed.handleClosed handle
  if stop || q.closed
    then pure Nothing
    else case Seq.viewl q.pending of
      Seq.EmptyL -> retry
      packet :< rest -> do
        writeTVar box.queue q {pending = rest, flying = Just packet}
        pure (Just packet)

finish :: Outbox -> Maybe Packet -> STM ()
finish _ Nothing = pure ()
finish box (Just p) = do
  charge box (-1) (negate (sizeOf p))
  modifyTVar' box.queue (\q -> q {flying = Nothing})

-- On overflow erase only this subscription. Its resync notice takes the
-- released space or the whole connection closes. No producer waits on IO.

-- | Both protocols keep the same byte accounting and cancellation path.
-- The operations registry is separately scoped and resolves opaque handles.
type AttachView = (Maybe Value -> IO ()) -> IO (IO ())

data SocketProtocol = Native | Operations !(Text -> Bool) !(Text -> Aeson.Object -> Maybe AttachView)

-- Replacements share the graph writer and all its in-flight reservations.
-- A failed sample invalidates the subscription instead of publishing zero.
replacement :: Outbox -> Text -> Token -> Maybe Value -> IO ()
replacement box name token message = do
  let stop notice = do
        forM_ box.counters (\counter -> Stats.add counter Stats.Resyncs 1)
        purge box token
        offerControl box (Packet name (Just token) True (Lazy.toStrict (encode (tag name notice))))
        writeTVar token False
      ifActive action = atomically (readTVar token >>= \active -> when active action)
  case message of
    Nothing -> ifActive (stop (control "resync"))
    Just value ->
      Budget.encodeBounded box.frameCap (tag name value) >>= \case
        Nothing -> ifActive (stop (problem "frame_too_large"))
        Just body -> do
          payload <- evaluate (Lazy.toStrict body)
          ifActive do
            accepted <- offer box (Packet name (Just token) False payload)
            unless accepted (stop (control "resync"))

sinkFor :: SocketProtocol -> Outbox -> Text -> Token -> W.Sink
sinkFor protocol box name token = W.Sink prepare invalidate
  where
    packet end value = Packet name (Just token) end (Lazy.toStrict (encode (tag name value)))
    invalidate event = do
      active <- readTVar token
      when active do
        purge box token
        let body = case event of
              W.Stale -> control "stale"
              W.Refused why ->
                problem
                  ( case protocol of
                      Native -> reason why
                      Operations _ _ | why == E.Unavailable -> "unavailable"
                      Operations _ _ -> "not_found"
                  )
              W.TooLarge -> problem "frame_too_large"
              _ -> control "resync"
        forM_ box.counters (\counter -> Stats.add counter (if event == W.Stale then Stats.Stale else Stats.Resyncs) 1)
        offerControl box (packet (event /= W.Stale) body)
        when (event /= W.Stale) (writeTVar token False)
    prepare (W.Deliver frame end _) = do
      encoded <- Budget.encodeBounded box.frameCap (tag name (toJSON frame))
      case encoded of
        Nothing -> pure (invalidate W.TooLarge >> pure False)
        Just body -> do
          payload <- evaluate (Lazy.toStrict body)
          pure do
            active <- readTVar token
            if not active
              then pure False
              else do
                accepted <- offer box (Packet name (Just token) end payload)
                unless accepted (invalidate W.Resync)
                pure accepted
    prepare event = pure (invalidate event >> pure False)

connectionLoop :: Maybe Stats.Stats -> SocketProtocol -> InspectionSettings -> Feed.FeedHandle -> GraphHooks -> TVar GraphStats -> W.Registry -> WS.Connection -> IO ()
connectionLoop counters protocol settings handle hooks stats registry connection = do
  box <-
    Outbox counters
      <$> newTVarIO emptyQueue
      <*> pure stats
      <*> pure (inspectionLimitInt settings.maxQueuedFrames)
      <*> pure (toInteger (inspectionLimitInt settings.maxQueuedBytes))
      <*> pure (inspectionLimitInt settings.maxFrameBytes)
      <*> newTVarIO 0
  entries <- newMVar Map.empty
  let deliver :: IO a -> IO a
      deliver = Budget.withInspectionDelivery (inspectionLimitInt settings.deliveryDeadlineSeconds)
      send value = atomically (offerControl box (Packet "" Nothing False (Lazy.toStrict (encode value))))
      remove name expected = modifyMVarMasked_ entries \current -> case Map.lookup name current of
        Just (token, subscription) | maybe True (== token) expected -> do
          atomically (writeTVar token False >> purge box token)
          subscription
          pure (Map.delete name current)
        _ -> pure current
      subscribe name attach = modifyMVarMasked_ entries \current ->
        if Map.member name current || Map.size current >= inspectionLimitInt settings.maxViews
          then send (tag name (problem "subscription_limit")) >> pure current
          else do
            token <- newTVarIO True
            -- Acknowledge id reservation before sampling. A provider can
            -- still reject the selection or fail to produce the first view.
            case protocol of
              Native -> pure ()
              Operations _ _ -> send (tag name (control "ack"))
            attach token >>= \case
              Nothing -> send (tag name (problem "view_limit")) >> pure current
              Just sub -> do
                let modifyCount n = atomically (forM_ counters (\counter -> Stats.add counter Stats.Views n))
                -- A cancelled unsubscribe can restore the old map entry.
                -- Retry its idempotent detach without charging twice.
                counted <- newTVarIO True
                let release =
                      sub `finally` atomically do
                        charged <- readTVar counted
                        when charged do
                          writeTVar counted False
                          forM_ counters (\counter -> Stats.add counter Stats.Views (-1))
                modifyCount 1
                pure (Map.insert name (token, release) current)
      reader = forever do
        message <- WS.receiveDataMessage connection
        let command = case message of
              WS.Text raw _ -> Aeson.decode raw >>= parseCommand (inspectionLimitInt settings.maxRequestBytes)
              _ -> Nothing
        case command of
          Nothing -> send (problem "invalid_request")
          Just Ping -> send (control "pong")
          Just (Unsubscribe name) -> remove name Nothing >> send (tag name (control "unsubscribed"))
          Just (Subscribe name wid) -> case protocol of
            Operations valid _ | not (valid (unWorkflowId wid)) -> send (tag name (problem "invalid_request"))
            _ -> subscribe name (\token -> fmap W.release <$> W.attach registry wid (sinkFor protocol box name token))
          Just (SubscribeView name view filters) -> case protocol of
            Operations _ prepare | Just attach <- prepare view filters -> subscribe name (\token -> Just <$> attach (replacement box name token))
            _ -> send (problem "invalid_request")
      writer = do
        again <- bracket (atomically (takePacket handle box)) (atomically . finish box) \case
          Nothing -> safe (deliver (WS.sendClose connection ("resync" :: Text))) >> pure False
          Just packet -> do
            when packet.final (remove packet.name packet.owner)
            -- A send timeout has no recoverable partial response. Close the
            -- connection without logging a transport exception or payload.
            isJust <$> safe (deliver (hooks.beforeSend packet.name >> WS.sendTextData connection packet.payload))
        when again writer
      cleanup = do
        current <- readMVar entries
        atomically do
          forM_ current \(token, _) -> writeTVar token False
          q <- readTVar box.queue
          used <- readTVar box.used
          charge box (negate (Seq.length q.pending + fromEnum (isJust q.flying))) (negate used)
          writeTVar box.queue emptyQueue {closed = True}
        -- A second cancellation while joining a sampler must not skip
        -- the remaining views owned by this connection.
        foldr (finally . snd) (pure ()) current
  (race_ reader writer `catch` (\(_ :: WS.ConnectionException) -> pure ())) `finally` cleanup
