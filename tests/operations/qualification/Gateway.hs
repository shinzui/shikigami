{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- Loopback-only test gateway. Login is a one-use browser fixture. Neither
-- a session id nor the caller's routing headers are forwarded upstream.
module Gateway (Login (..), serve, address, base) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, race_, withAsync)
import Control.Monad (forever)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.IORef
import Data.List (find)
import qualified Network.HTTP.Client as H
import Network.HTTP.Types
import qualified Network.Socket as N
import qualified Network.Wai as W
import qualified Network.Wai.Handler.Warp as Warp
import Network.Wai.Handler.WebSockets (isWebSocketsReq, websocketsOr)
import qualified Network.WebSockets as WS

data Login = Login {role :: String, session :: B.ByteString, bearer :: B.ByteString} deriving (Eq)

address :: Int -> String
address port = "http://127.0.0.1:" ++ show port

base :: String
base = "/v1/shikigami/ops/"

serve :: H.Manager -> (Int, N.Socket) -> Int -> IORef [Login] -> B.ByteString -> L.ByteString -> IORef Bool -> IO a -> IO a
serve manager (port, socket) upstream active nonce html done action = do
  used <- newIORef False
  refused <- newIORef False
  let origin = B.pack (address port)
      app req respond = do
        let path = W.rawPathInfo req
            headers = W.requestHeaders req
            values key = [v | (k, v) <- headers, k == key]
            deny code = respond (W.responseLBS code [(hCacheControl, "no-store")] "")
            socketRequest = isWebSocketsReq req
            match login =
              (values hAuthorization, values hCookie)
                `elem` [(["Bearer " <> login.session], []), ([], ["ops=" <> login.session])]
            originOk = case values hOrigin of
              [] -> not socketRequest && (W.requestMethod req == methodGet || null (values hCookie))
              [o] -> o == origin
              _ -> False
        logins <- readIORef active
        if values hHost /= [B.pack ("127.0.0.1:" ++ show port)]
          then deny (mkStatus 421 "Misdirected Request")
          else
            if path == B.pack base <> nonce && W.requestMethod req == methodGet
              then do
                putStrLn "browser login request"
                previous <- atomicModifyIORef' used (\old -> (True, old))
                case find ((== "viewer") . role) logins of
                  Just login
                    | not previous ->
                        respond $
                          W.responseLBS
                            status200
                            [ (hContentType, "text/html"),
                              (hCacheControl, "no-store"),
                              ("Referrer-Policy", "no-referrer"),
                              ("Set-Cookie", "ops=" <> login.session <> "; HttpOnly; SameSite=Strict; Path=/v1/shikigami/ops/")
                            ]
                            html
                  _ -> deny status404
              else
                if path == B.pack base <> nonce && W.requestMethod req == methodPost && values hOrigin == [origin]
                  then do
                    case find match logins of
                      Just login | login.role == "viewer" -> case W.rawQueryString req of
                        "" -> readIORef refused >>= writeIORef done >> deny status204
                        stage | stage `elem` ["?phase=login", "?phase=batch", "?phase=socket"] -> B.putStrLn ("browser " <> stage) >> deny status204
                        _ -> deny status400
                      _ -> deny status403
                  else
                    if not (B.pack base `B.isPrefixOf` path) || B.any (`elem` ("%\\." :: String)) path
                      then deny status404
                      else
                        if values hOrigin == ["null"] && path == B.pack base <> "commands/preview"
                          then writeIORef refused True >> deny status403
                          else
                            if not originOk || any (not . null . values) ["X-Operator", "X-Subject", "X-Deployment", "X-Forwarded-User"]
                              then deny status403
                              else case find match logins of
                                Nothing | not (null (values hAuthorization ++ values hCookie)) -> deny status401
                                login -> do
                                  let upstreamAuth = maybe [] (\who -> [(hAuthorization, "Bearer " <> who.bearer)]) login
                                      allowed = filter (\(name, _) -> name `elem` [hOrigin, hContentType, "Idempotency-Key"]) headers
                                      current = maybe (pure True) (\who -> elem who <$> readIORef active) login
                                      relay incoming = WS.runClientWith
                                        "127.0.0.1"
                                        upstream
                                        (base ++ "ws")
                                        WS.defaultConnectionOptions
                                        (upstreamAuth ++ [(hOrigin, origin)])
                                        $ \backend -> do
                                          browser <- WS.acceptRequest incoming
                                          let forward a b = forever $ do
                                                message <- WS.receiveDataMessage a
                                                valid <- current
                                                if valid then WS.sendDataMessage b message else WS.sendClose b ("expired" :: B.ByteString)
                                              watch = do
                                                threadDelay 50000
                                                valid <- current
                                                if valid then watch else WS.sendClose browser ("expired" :: B.ByteString)
                                          race_ watch (race_ (forward browser backend) (forward backend browser))
                                  if socketRequest
                                    then
                                      if login == Nothing || path /= B.pack base <> "ws" || W.rawQueryString req /= ""
                                        then deny status403
                                        else websocketsOr WS.defaultConnectionOptions relay (\_ reply -> reply (W.responseLBS status400 [] "")) req respond
                                    else case W.requestBodyLength req of
                                      W.KnownLength size | size <= 65536 && W.requestMethod req `elem` [methodGet, methodPost] -> do
                                        body <- W.strictRequestBody req
                                        target <- H.parseRequest (address upstream)
                                        answer <-
                                          H.httpLbs
                                            target
                                              { H.path = path,
                                                H.queryString = W.rawQueryString req,
                                                H.method = W.requestMethod req,
                                                H.requestHeaders = upstreamAuth ++ allowed,
                                                H.requestBody = H.RequestBodyLBS body,
                                                H.redirectCount = 0
                                              }
                                            manager
                                        let safe = filter (\(k, _) -> k `elem` [hContentType, hCacheControl, "X-Request-Id", "X-Observed-At", "X-Coverage", hRetryAfter]) (H.responseHeaders answer)
                                        valid <- current
                                        if valid then respond (W.responseLBS (H.responseStatus answer) safe (H.responseBody answer)) else deny status401
                                      _ -> deny status413
  withAsync (Warp.runSettingsSocket (Warp.setOnException (\_ _ -> pure ()) Warp.defaultSettings) socket app) $ \server -> link server >> action
