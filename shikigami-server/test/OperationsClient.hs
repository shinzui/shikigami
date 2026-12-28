-- | Frozen first consumer. No server types or domain codecs.
module OperationsClient (Event (..), Capabilities (..), discover, fetch, Position (..), advance, subscribe, watchSelection, replacement) where

import Control.Monad (unless)
import Data.Aeson
import Data.Aeson.Types (Parser, parseMaybe)
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Time (UTCTime)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types

data Capabilities = Capabilities
  { deployment :: !Text,
    serverTime :: !UTCTime,
    operations :: ![Text],
    feeds :: ![Text],
    limits :: !(Int, Int, Int, Int),
    disabled :: ![(Text, Text)]
  }
  deriving stock (Eq, Show)

instance FromJSON Capabilities where
  parseJSON = withObject "capabilities" \fields -> do
    major <- fields .: "major"
    unless (major == (1 :: Int)) (fail "unsupported operations major")
    sizes <- fields .: "limits"
    limits <- (,,,) <$> sizes .: "requestBytes" <*> sizes .: "responseBytes" <*> sizes .: "subscriptions" <*> sizes .: "frameBytes"
    actions <- fields .: "disabled"
    disabled <- traverse (\item -> (,) <$> item .: "operation" <*> item .: "reason") actions
    Capabilities <$> fields .: "deployment" <*> fields .: "serverTime" <*> fields .: "operations" <*> fields .: "feeds" <*> pure limits <*> pure disabled

fetch :: Http.Manager -> Int -> Method -> String -> RequestHeaders -> IO (Http.Response Lazy.ByteString)
fetch manager port method path headers = do
  request <- Http.parseRequest ("http://127.0.0.1:" <> show port <> path)
  Http.httpLbs request {Http.method = method, Http.requestHeaders = headers, Http.redirectCount = 0} manager

discover :: Http.Manager -> Int -> ByteString -> IO Capabilities
discover manager port token = do
  response <- fetch manager port methodGet "/v1/shikigami/ops/capabilities" [(hAuthorization, "Bearer " <> token)]
  unless (Http.responseStatus response == status200) (fail "discovery failed")
  either fail pure (eitherDecode (Http.responseBody response))

data Position = Position !Text !Integer deriving stock (Eq, Show)

-- A failed advance invalidates the local view. A fresh snapshot may
-- legitimately have a different stream or start above sequence one.
advance :: Maybe Position -> Value -> Maybe Position
advance previous =
  parseMaybe
    ( withObject "graph frame" \fields -> do
        version <- fields .: "version"
        unless (version == (1 :: Int)) (fail "wrong version")
        stream <- fields .: "stream"
        serial <- fields .: "sequence"
        unless (serial > 0) (fail "invalid sequence")
        kind <- fields .: "type"
        case kind :: Text of
          "snapshot" -> do
            graph <- fields .: "graph"
            _ <- graph .: "nodes" :: Parser [Value]
            pure (Position stream serial)
          "update" -> do
            base <- fields .: "base"
            unless (previous == Just (Position stream base) && serial == base + 1) (fail "resync required")
            pure (Position stream serial)
          _ -> fail "expected a graph frame"
    )

watchSelection :: Text -> Text -> Value -> Value
watchSelection name view filters = object ["version" .= Number 1, "type" .= String "subscribe", "id" .= name, "view" .= view, "filters" .= filters]

replacement :: Text -> Value -> Maybe (Position, Value)
replacement view =
  parseMaybe
    ( withObject "replacement" \fields -> do
        version <- fields .: "version"
        kind <- fields .: "type"
        actual <- fields .: "view"
        coverage <- fields .: "coverage"
        _ <- fields .: "observedAt" :: Parser UTCTime
        stream <- fields .: "stream"
        serial <- fields .: "sequence"
        let labels = if view `elem` ["relations", "attention", "approvals", "usage", "resources"] then ["complete", "partial"] else ["partial", "admissions-and-own-receipts" :: Text]
        unless (version == (1 :: Int) && kind == ("replacement" :: Text) && actual == view && serial > 0 && coverage `elem` labels) (fail "invalid replacement")
        body <- fields .: "body"
        case view of
          name | name `elem` ["usage", "resources"] -> do
            summary <- body .: "totals"
            _ <- summary .: "sent" :: Parser (Maybe Integer)
            _ <- summary .: "uncertain" :: Parser Integer
            _ <- body .: "runs" :: Parser Int
            pure ()
          "overview" -> do
            _ <- body .: "total" :: Parser Int
            pure ()
          name | name `elem` ["fleet", "relations", "attention", "approvals"] -> do
            _ <- body .: "edges" :: Parser [Value]
            pure ()
          _ -> fail "unknown view"
        pure (Position stream serial, Object body)
    )

subscribe :: Text -> Text -> Value
subscribe name ref = object ["version" .= Number 1, "type" .= String "subscribe", "id" .= name, "run" .= ref]

data Event = Event {eventId :: !Text, source :: !Text, kind :: !Text, state :: !Text, uncertain :: !Bool}
  deriving stock (Eq, Show)

instance FromJSON Event where
  parseJSON = withObject "retained event" \row -> do
    (_ :: Maybe Text) <- row .: "at"
    Event <$> row .: "eventId" <*> row .: "source" <*> row .: "kind" <*> row .: "state" <*> row .: "uncertain"
