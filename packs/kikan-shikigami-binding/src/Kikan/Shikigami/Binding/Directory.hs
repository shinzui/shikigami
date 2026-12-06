{-# LANGUAGE DataKinds #-}

-- | The Meibo principal directory source (ADR-0142).
--
-- Meibo is the Kikan directory of principals (C14). This source refreshes the
-- kernel's lifecycle snapshot from Meibo's HTTP API with a @meibo:read@
-- service token from Shōmei. It is a narrow projection, as the file source is:
-- it decodes only @principal_id@, @kind@, @handle@ and @lifecycle@ from each
-- @PrincipalView@, plus @source_position@ and @datastore_id@ for an operator's
-- revision label, and depends on no Meibo package.
--
-- One refresh lists every principal through @GET /v1/principals@, following
-- the Relay connection to its last page, and keeps the agents. A failed page,
-- a malformed node, a broken cursor chain or a token failure fails the whole
-- candidate: the kernel never publishes part of a listing, and keeps serving
-- the last complete snapshot until its freshness bound expires.
--
-- The client credential is read from an owner-only file of @key: value@ lines
-- at each token request, so rotating it needs no restart. Neither the secret
-- nor the bearer token ever reaches an error, a log line or a 'Show'.
module Kikan.Shikigami.Binding.Directory
  ( -- * Registration
    meiboDirectorySource,
    meiboDirectoryMode,
    meiboDirectorySettings,
    meiboBaseUrlKey,
    meiboShomeiBaseUrlKey,
    meiboCredentialsFileKey,

    -- * The client
    MeiboSettings (..),
    loadMeiboSettings,
    MeiboClient,
    newMeiboClient,
    meiboSource,
    MeiboListing (..),
    MeiboPrincipal (..),
    fetchMeiboListing,
    listingRevision,
    agentRecords,

    -- * Credentials
    ClientCredentials,
    parseClientCredentials,
  )
where

import Control.Exception (IOException, SomeAsyncException, SomeException, fromException, throwIO, try)
import Data.Aeson (FromJSON (..), Value (String), withObject, (.!=), (.:), (.:?))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.Either (isRight)
import Data.IORef (IORef, atomicWriteIORef, newIORef, readIORef)
import Data.Int (Int64)
import Data.List (nub)
import Data.Maybe (isNothing, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error qualified as TE
import Data.Time (UTCTime, addUTCTime, getCurrentTime)
import Network.HTTP.Client qualified as HTTP
import Network.HTTP.Client.TLS (newTlsManager)
import Network.HTTP.Types (hAccept, hAuthorization, statusCode)
import Servant.Client (ClientEnv, mkClientEnv, parseBaseUrl)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Directory
  ( DirectorySource,
    DirectorySourceContext (..),
    DirectorySourceKind (MeiboClientSource),
    DirectorySourceRegistration (..),
    Lifecycle (..),
    PrincipalRecord (..),
    directoryViewAt,
  )
import Shikigami.Pack.Sdk (PackSetting (..), PackSettings, SettingShape (..), packSettingText)
import Shomei.Client qualified as Shomei
import Shomei.OAuth.Result (OAuthResult (..), TokenSuccess (..))
import Shomei.Servant.OAuth (TokenResponse (..))

-- ── Registration ────────────────────────────────────────────────────────────

-- | The @directory.mode@ value that selects this source.
meiboDirectoryMode :: Text
meiboDirectoryMode = "meibo"

-- | The registration the Kikan binding contributes. The kernel owns the
-- refresh cadence and the freshness bound (@directory.*@); this source owns
-- only the fetch.
meiboDirectorySource :: DirectorySourceRegistration
meiboDirectorySource =
  DirectorySourceRegistration
    { mode = meiboDirectoryMode,
      kind = MeiboClientSource,
      build = \DirectorySourceContext {settings} ->
        case loadMeiboSettings settings of
          Left problem -> pure (Left problem)
          Right loaded -> fmap meiboSource <$> newMeiboClient loaded
    }

meiboBaseUrlKey, meiboShomeiBaseUrlKey, meiboCredentialsFileKey :: Text
meiboBaseUrlKey = "directory.meibo.base_url"
meiboShomeiBaseUrlKey = "directory.meibo.shomei.base_url"
meiboCredentialsFileKey = "directory.meibo.credentials_file"

-- | The settings the binding declares for the source. Each is optional to the
-- loader, so a distribution executable that reads no Meibo starts;
-- @directory.mode=meibo@ then requires all three ('loadMeiboSettings').
meiboDirectorySettings :: [PackSetting]
meiboDirectorySettings =
  [ text meiboBaseUrlKey "SHIKIGAMI_DIRECTORY_MEIBO_BASE_URL" "Base URL of Meibo's HTTP API, read by the meibo directory source" "an http(s) base URL" baseUrl,
    text meiboShomeiBaseUrlKey "SHIKIGAMI_DIRECTORY_MEIBO_SHOMEI_BASE_URL" "Base URL of the Shomei issuer whose /oauth/token grants the meibo:read client_credentials token" "an http(s) base URL" baseUrl,
    text meiboCredentialsFileKey "SHIKIGAMI_DIRECTORY_MEIBO_CREDENTIALS_FILE" "Path to an owner-only file of key: value lines holding the Shomei client_id and client_secret; read at each token request" "a non-empty file path" nonEmpty
  ]
  where
    text key environment description expectation check =
      PackSetting
        { key,
          environment,
          description,
          expectation,
          shape = TextSetting,
          whenAbsent = Nothing,
          validate = \case
            String value -> if check value then Right () else Left expectation
            _ -> Left expectation
        }
    nonEmpty value = not (Text.null (Text.strip value))
    baseUrl value = isRight (parseBaseUrl (Text.unpack value))

-- | Where the source reads from. @pageSize@ is Meibo's page maximum in
-- production; tests use a small one to exercise paging.
data MeiboSettings = MeiboSettings
  { baseUrl :: !Text,
    shomeiBaseUrl :: !Text,
    credentialsFile :: !FilePath,
    pageSize :: !Int
  }
  deriving stock (Eq, Show)

-- | All three settings, or the keys that are unset. Never prints a value.
loadMeiboSettings :: PackSettings -> Either Text MeiboSettings
loadMeiboSettings settings =
  case (fetch meiboBaseUrlKey, fetch meiboShomeiBaseUrlKey, fetch meiboCredentialsFileKey) of
    (Just baseUrl, Just shomeiBaseUrl, Just credentials) ->
      Right MeiboSettings {baseUrl, shomeiBaseUrl, credentialsFile = Text.unpack credentials, pageSize = meiboMaxPageSize}
    _ ->
      Left
        ( "the meibo directory source needs "
            <> Text.intercalate ", " [key | key <- [meiboBaseUrlKey, meiboShomeiBaseUrlKey, meiboCredentialsFileKey], isNothing (fetch key)]
        )
  where
    fetch key = packSettingText key settings

-- | Meibo clamps @first@ to 100.
meiboMaxPageSize :: Int
meiboMaxPageSize = 100

-- ── Credentials ─────────────────────────────────────────────────────────────

-- | A Shōmei client credential. No 'Show': the secret is used only by the
-- Basic-auth encoder of the token request.
data ClientCredentials = ClientCredentials
  { clientId :: !Text,
    clientSecret :: !Text
  }

-- | Read @client_id@ and @client_secret@ from @key: value@ lines. Blank lines,
-- @#@ comments and other keys are ignored. A value is its first
-- whitespace-delimited word, because the file is often Shōmei's own
-- registration output, which follows the secret with a note such as
-- @(shown once - store it now, it cannot be retrieved)@; neither an id nor a
-- secret contains whitespace. An error names the missing key, never a value.
parseClientCredentials :: Text -> Either Text ClientCredentials
parseClientCredentials contents =
  case (lookup "client_id" entries, lookup "client_secret" entries) of
    (Just clientId, Just clientSecret)
      | not (Text.null clientId) && not (Text.null clientSecret) -> Right ClientCredentials {clientId, clientSecret}
    (identifier, secret) ->
      Left ("the credentials file has no " <> Text.intercalate " or " ([key | (key, Nothing) <- [("client_id", nonEmpty identifier), ("client_secret", nonEmpty secret)]]))
  where
    entries =
      [ (Text.strip key, firstWord (Text.drop 1 rest))
      | line <- Text.lines contents,
        let stripped = Text.strip line,
        not (Text.null stripped),
        not ("#" `Text.isPrefixOf` stripped),
        let (key, rest) = Text.breakOn ":" stripped,
        not (Text.null rest)
      ]
    nonEmpty = \case
      Just value | not (Text.null value) -> Just value
      _ -> Nothing
    firstWord value = case Text.words value of
      word : _ -> word
      [] -> ""

readClientCredentials :: FilePath -> IO (Either Text ClientCredentials)
readClientCredentials path =
  try @IOException (BS.readFile path) >>= \case
    Left _ -> pure (Left ("could not read the meibo credentials file " <> Text.pack path))
    Right bytes -> pure (prefix (parseClientCredentials (TE.decodeUtf8With TE.lenientDecode bytes)))
  where
    prefix = either (\problem -> Left (problem <> " (" <> Text.pack path <> ")")) Right

-- ── The client ──────────────────────────────────────────────────────────────

-- | A bearer token and when it stops being worth sending.
data CachedToken = CachedToken
  { bearer :: !Text,
    renewAfter :: !UTCTime
  }

data MeiboClient = MeiboClient
  { settings :: !MeiboSettings,
    manager :: !HTTP.Manager,
    principalsRequest :: !HTTP.Request,
    requestToken :: !(IO (Either Text CachedToken)),
    token :: !(IORef (Maybe CachedToken))
  }

-- | Validate the URLs once, at start, and share one TLS-capable manager.
newMeiboClient :: MeiboSettings -> IO (Either Text MeiboClient)
newMeiboClient settings =
  case (parseBaseUrl (Text.unpack settings.shomeiBaseUrl), HTTP.parseRequest (Text.unpack (Text.dropWhileEnd (== '/') settings.baseUrl <> "/v1/principals"))) of
    (Right shomeiBase, Just principalsRequest) -> do
      manager <- newTlsManager
      token <- newIORef Nothing
      let shomei = mkClientEnv manager shomeiBase
      pure (Right MeiboClient {settings, manager, principalsRequest, requestToken = clientCredentialsToken shomei settings.credentialsFile, token})
    _ -> pure (Left "invalid Meibo or Shomei base URL for the meibo directory source")

-- | Fetch exactly the @meibo:read@ scope. The secret is consumed only by
-- Shōmei's Basic-auth encoder and never placed in an error or log value.
clientCredentialsToken :: ClientEnv -> FilePath -> IO (Either Text CachedToken)
clientCredentialsToken shomei path =
  readClientCredentials path >>= \case
    Left problem -> pure (Left problem)
    Right ClientCredentials {clientId, clientSecret} -> do
      requested <- getCurrentTime
      Shomei.oauthToken shomei clientId clientSecret ["meibo:read"] >>= \case
        Left _ -> pure (Left "Shomei token transport failed")
        Right (OAuthSuccess TokenSuccess {tokenBody = TokenResponse {accessToken, expiresIn}}) ->
          -- Renew a little early so a token never expires between the check
          -- and Meibo's verification of it.
          pure (Right CachedToken {bearer = accessToken, renewAfter = addUTCTime (fromIntegral (max 0 (expiresIn - tokenMarginSeconds))) requested})
        Right OAuthBadRequest {} -> pure (Left "Shomei rejected the meibo:read client_credentials request")
        Right OAuthAuthenticationFailed {} -> pure (Left "Shomei rejected the meibo directory credential")
        Right OAuthNotFound {} -> pure (Left "Shomei token endpoint was not found")
        Right OAuthInternal {} -> pure (Left "Shomei token service failed")
        Right OAuthUnavailable {} -> pure (Left "Shomei token service is unavailable")

tokenMarginSeconds :: Int
tokenMarginSeconds = 30

-- | A cached token while it is fresh, otherwise a new one.
currentToken :: MeiboClient -> IO (Either Text CachedToken)
currentToken client = do
  now <- getCurrentTime
  readIORef client.token >>= \case
    Just cached | now < cached.renewAfter -> pure (Right cached)
    _ -> renewToken client

renewToken :: MeiboClient -> IO (Either Text CachedToken)
renewToken client = do
  atomicWriteIORef client.token Nothing
  client.requestToken >>= \case
    Left problem -> pure (Left problem)
    Right fresh -> do
      atomicWriteIORef client.token (Just fresh)
      pure (Right fresh)

-- | The kernel 'DirectorySource': one complete listing, stamped with the time
-- the listing began, validated by the kernel before anything is published.
--
-- An unexpected synchronous exception is a failed refresh, never a dead
-- refresh loop; cancellation still propagates.
meiboSource :: MeiboClient -> DirectorySource
meiboSource client = do
  started <- getCurrentTime
  try @SomeException (fetchMeiboListing client) >>= \case
    Left failure
      | Just (_ :: SomeAsyncException) <- fromException failure -> throwIO failure
      | otherwise -> pure (Left "the Meibo listing failed unexpectedly")
    Right (Left problem) -> pure (Left problem)
    Right (Right listing) -> pure (agentRecords listing >>= directoryViewAt started (listingRevision listing))

-- ── The listing ─────────────────────────────────────────────────────────────

-- | The fields of Meibo's @PrincipalView@ this source reads.
data MeiboPrincipal = MeiboPrincipal
  { principalId :: !Text,
    kind :: !Text,
    handle :: !Text,
    lifecycle :: !Text,
    sourcePosition :: !(Maybe Int64),
    datastoreId :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

instance FromJSON MeiboPrincipal where
  parseJSON = withObject "PrincipalView" \object ->
    MeiboPrincipal
      <$> object .: "principal_id"
      <*> object .: "kind"
      <*> object .: "handle"
      <*> object .: "lifecycle"
      <*> object .:? "source_position"
      <*> object .:? "datastore_id"

-- | Every principal of one complete listing, in Meibo's order, and how many
-- pages it took.
data MeiboListing = MeiboListing
  { principals :: ![MeiboPrincipal],
    pages :: !Int
  }
  deriving stock (Eq, Show)

data Page = Page
  { nodes :: ![MeiboPrincipal],
    hasNextPage :: !Bool,
    endCursor :: !(Maybe Text)
  }

instance FromJSON Page where
  parseJSON = withObject "Connection_PrincipalView" \object -> do
    edges <- object .: "edges"
    nodes <- traverse (withObject "Edge_PrincipalView" (.: "node")) edges
    pageInfo <- object .: "pageInfo"
    (hasNextPage, endCursor) <- withObject "PageInfo" (\info -> (,) <$> info .: "hasNextPage" <*> info .:? "endCursor" .!= Nothing) pageInfo
    pure Page {nodes, hasNextPage, endCursor}

-- | Follow the connection from its first page to its last. Any failure fails
-- the whole listing.
fetchMeiboListing :: MeiboClient -> IO (Either Text MeiboListing)
fetchMeiboListing client = go 1 Nothing Set.empty []
  where
    go :: Int -> Maybe Text -> Set.Set Text -> [[MeiboPrincipal]] -> IO (Either Text MeiboListing)
    go number cursor seen collected
      | number > meiboMaxPages = pure (Left ("Meibo listing exceeded " <> Text.pack (show meiboMaxPages) <> " pages"))
      | otherwise =
          fetchPage client number cursor >>= \case
            Left problem -> pure (Left problem)
            Right Page {nodes, hasNextPage, endCursor}
              | not hasNextPage -> pure (Right MeiboListing {principals = concat (reverse (nodes : collected)), pages = number})
              | otherwise -> case endCursor of
                  Nothing -> pure (Left ("Meibo page " <> Text.pack (show number) <> " has a next page but no endCursor"))
                  Just next
                    | next `Set.member` seen || Just next == cursor -> pure (Left ("Meibo page " <> Text.pack (show number) <> " repeated a cursor"))
                    | otherwise -> go (number + 1) (Just next) (Set.insert next seen) (nodes : collected)

-- | A bound on one listing: 100,000 principals at Meibo's page size.
meiboMaxPages :: Int
meiboMaxPages = 1000

-- | One page. A 401 renews the token once, because a token can be revoked or
-- rotated before its stated expiry.
fetchPage :: MeiboClient -> Int -> Maybe Text -> IO (Either Text Page)
fetchPage client number cursor = attempt True =<< currentToken client
  where
    attempt _ (Left problem) = pure (Left problem)
    attempt retry (Right CachedToken {bearer}) = do
      let request =
            HTTP.setQueryString
              (("first", Just (TE.encodeUtf8 (Text.pack (show client.settings.pageSize)))) : [("cursor", Just (TE.encodeUtf8 value)) | Just value <- [cursor]])
              client.principalsRequest
                { HTTP.requestHeaders = [(hAuthorization, "Bearer " <> TE.encodeUtf8 bearer), (hAccept, "application/json")]
                }
      try @HTTP.HttpException (HTTP.httpLbs request client.manager) >>= \case
        Left failure -> pure (Left ("Meibo page " <> label <> " was unreachable: " <> transportFailure failure))
        Right response -> case statusCode (HTTP.responseStatus response) of
          200 -> pure (either (\problem -> Left ("Meibo page " <> label <> " was malformed: " <> Text.pack problem)) Right (Aeson.eitherDecode (HTTP.responseBody response)))
          401 | retry -> attempt False =<< renewToken client
          code -> pure (Left ("Meibo page " <> label <> " answered HTTP " <> Text.pack (show code)))
    label = Text.pack (show number)

-- | A transport failure without the request, whose rendering would include
-- the bearer header.
transportFailure :: HTTP.HttpException -> Text
transportFailure = \case
  HTTP.HttpExceptionRequest _ content -> Text.take 200 (Text.pack (show content))
  HTTP.InvalidUrlException _ reason -> Text.pack reason

-- | The agents of a listing, as kernel records. Other kinds are not subjects
-- of agent lifecycle and are left out; an agent with an unknown lifecycle
-- fails the listing rather than silently disappearing.
agentRecords :: MeiboListing -> Either Text [PrincipalRecord]
agentRecords listing = do
  datastores <- pure (nub (mapMaybe (.datastoreId) listing.principals))
  case datastores of
    (_ : _ : _) -> Left "Meibo listing spans more than one datastore"
    _ -> traverse record [principal | principal <- listing.principals, principal.kind == "agent"]
  where
    record principal = do
      lifecycle <- case principal.lifecycle of
        "active" -> Right Active
        "paused" -> Right Paused
        "deactivated" -> Right Deactivated
        other -> Left ("unknown lifecycle " <> other <> " for " <> principal.principalId)
      pure PrincipalRecord {principalId = declarationCoordinate principal.principalId, handle = declarationCoordinate principal.handle, lifecycle}

-- | An operator's revision label: the datastore and the newest principal
-- event position in the listing. Pausing or reactivating any principal
-- advances it. It is not the kernel's semantic snapshot version.
listingRevision :: MeiboListing -> Maybe Text
listingRevision listing =
  case mapMaybe (.sourcePosition) listing.principals of
    [] -> Nothing
    positions ->
      Just (maybe "" (<> "@") (firstDatastore listing.principals) <> Text.pack (show (maximum positions)))
  where
    firstDatastore = foldr (\principal found -> maybe found Just principal.datastoreId) Nothing
