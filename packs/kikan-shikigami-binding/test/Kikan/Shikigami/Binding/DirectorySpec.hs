-- | The Meibo directory source against a stub Shōmei and a stub Meibo that
-- serve the real wire shapes: a client_credentials token, and a Relay
-- connection of @PrincipalView@ pages.
module Kikan.Shikigami.Binding.DirectorySpec (tests) where

import Control.Concurrent (threadDelay)
import Control.Exception (bracket)
import Data.Aeson ((.=))
import Data.Aeson qualified as JSON
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.Int (Int64)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Kikan.Shikigami.Binding (kikanBinding)
import Kikan.Shikigami.Binding.Directory
import Network.HTTP.Types (hAuthorization, hContentType, status200, status401, status404, status503)
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp (testWithApplication)
import Settei (answer, defaultResolveOptions, resolve)
import Settei.Env (envSnapshot, environmentSource)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.App.Config (AppConfig (..), appConfigWith, environmentBindingsWith)
import Shikigami.Directory
import Shikigami.Duration (remainingDuration)
import Shikigami.Flow.Pack (FlowPack (..), packDirectorySources)
import Shikigami.Log qualified as Log
import Shikigami.Pack.Setting (noPackSettings)
import System.Directory (getTemporaryDirectory, removeFile)
import System.IO (hClose, openTempFile)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "meibo directory source"
    [ testCase "the binding registers the meibo mode" $
        fmap (.mode) kikanBinding.directorySources @?= ["meibo"],
      testCase "a listing follows every page and keeps only agents" $
        withMeibo \stub client -> do
          listing <- fetchMeiboListing client >>= either (assertFailure . Text.unpack) pure
          listing.pages @?= 3
          length listing.principals @?= 5
          reverse <$> readIORef stub.requests >>= (@?= [("2", Nothing), ("2", Just "2"), ("2", Just "4")])
          directory <- newDirectoryHandleWith MeiboClientSource (Just 60) (meiboSource client)
          refreshDirectory directory >>= (@?= Right ())
          fmap (.handle) <$> directoryPrincipals directory >>= (@?= fmap declarationCoordinate ["archive", "heartbeat", "pilot-agent"])
          consultLifecycle directory (Just (declarationCoordinate pilotId)) pilotId
            >>= (@?= AllowRun (Just (agent pilotId "pilot-agent" Active)))
          consultLifecycle directory (Just (declarationCoordinate heartbeatId)) heartbeatId
            >>= (@?= SkipRun (agent heartbeatId "heartbeat" Paused) "principal lifecycle is paused")
          consultLifecycle directory (Just (declarationCoordinate "person_01m9")) "person_01m9"
            >>= (@?= UnknownPrincipal "person_01m9")
          readDirectoryStatus directory >>= \case
            Just DirectoryStatus {size = 3, revision = Just "datastore-1@15", source = MeiboClientSource} -> pure ()
            other -> assertFailure ("unexpected status " <> show other),
      testCase "a failed page publishes nothing" $
        withMeibo \stub client -> do
          directory <- newDirectoryHandleWith MeiboClientSource (Just 60) (meiboSource client)
          refreshDirectory directory >>= (@?= Right ())
          before <- readDirectorySnapshot directory
          -- The listing now pauses the pilot, but its second page fails: the
          -- pause must not be published from a partial listing.
          modifyIORef' stub.principals (fmap (pilotLifecycle "paused"))
          modifyIORef' stub.failCursor (const (Just "2"))
          refreshDirectory directory >>= assertLeftContaining "Meibo page 2 answered HTTP 503"
          readDirectorySnapshot directory >>= (@?= before)
          consultLifecycle directory (Just (declarationCoordinate pilotId)) pilotId
            >>= (@?= AllowRun (Just (agent pilotId "pilot-agent" Active)))
          -- The next complete listing publishes the pause.
          modifyIORef' stub.failCursor (const Nothing)
          refreshDirectory directory >>= (@?= Right ())
          consultLifecycle directory (Just (declarationCoordinate pilotId)) pilotId
            >>= (@?= SkipRun (agent pilotId "pilot-agent" Paused) "principal lifecycle is paused"),
      testCase "a broken cursor chain or an unknown agent lifecycle fails the listing" $
        withMeibo \stub client -> do
          modifyIORef' stub.brokenChain (const True)
          fetchMeiboListing client >>= assertLeftContaining "has a next page but no endCursor"
          modifyIORef' stub.brokenChain (const False)
          modifyIORef' stub.principals (fmap (pilotLifecycle "suspended"))
          meiboSource client >>= assertLeftContaining "unknown lifecycle suspended for ",
      testCase "the token is reused across refreshes and renewed once after a 401" $
        withMeibo \stub client -> do
          directory <- newDirectoryHandleWith MeiboClientSource (Just 60) (meiboSource client)
          refreshDirectory directory >>= (@?= Right ())
          refreshDirectory directory >>= (@?= Right ())
          readIORef stub.tokens >>= (@?= 1)
          modifyIORef' stub.revokeIssued (const True)
          refreshDirectory directory >>= (@?= Right ())
          readIORef stub.tokens >>= (@?= 2),
      testCase "a rejected credential fails the refresh without echoing it" $
        withMeiboCredentials "client_id: svcacc_fixture\nclient_secret: wrong-secret\n" \_ client ->
          meiboSource client >>= \case
            Left problem -> do
              problem @?= "Shomei rejected the meibo directory credential"
              assertBool "the secret is not echoed" (not ("wrong-secret" `Text.isInfixOf` problem))
            Right _ -> assertFailure "a rejected credential produced a snapshot",
      testCase "a credentials file without a secret names the key, never a value" $
        case parseClientCredentials "client_id: svcacc_fixture\nscopes: meibo:read\n" of
          Left problem -> do
            problem @?= "the credentials file has no client_secret"
            assertBool "the id is not echoed" (not ("svcacc_fixture" `Text.isInfixOf` problem))
          Right _ -> assertFailure "a credential without a secret was accepted",
      testCase "the registration refuses to start without its settings" do
        started <- meiboDirectorySource.build DirectorySourceContext {logger = Log.silentLogger, settings = noPackSettings}
        either id (const "started") started
          @?= "the meibo directory source needs directory.meibo.base_url, directory.meibo.shomei.base_url, directory.meibo.credentials_file",
      testCase "a configured meibo directory denies new work once its snapshot is stale" $
        withStub fixtureCredentials \stub port credentialsFile -> do
          let base = "http://127.0.0.1:" <> Text.pack (show port)
              config =
                resolvedConfig
                  [ ("SHIKIGAMI_DIRECTORY_MODE", "meibo"),
                    ("SHIKIGAMI_DIRECTORY_MEIBO_BASE_URL", base),
                    ("SHIKIGAMI_DIRECTORY_MEIBO_SHOMEI_BASE_URL", base),
                    ("SHIKIGAMI_DIRECTORY_MEIBO_CREDENTIALS_FILE", Text.pack credentialsFile)
                  ]
          case config.directorySettings of
            DirectoryRegistered {mode = "meibo"} -> pure ()
            other -> assertFailure ("the environment did not select the meibo mode: " <> show other)
          -- The resolved settings, with a sub-second cadence and bound.
          let fast = DirectoryRegistered {mode = "meibo", refreshInterval = remainingDuration 0.05, maxSnapshotAge = Just (remainingDuration 0.3)}
          runtime <-
            startDirectoryWith (packDirectorySources [kikanBinding] config.packSettings) Log.silentLogger (pure ()) fast
              >>= either (assertFailure . Text.unpack) pure
          lifecycleAdmission runtime.handle (Just (declarationCoordinate pilotId)) pilotId >>= (@?= Right (Just pilotId))
          lifecycleAdmission runtime.handle (Just (declarationCoordinate "agent_01m9unknown")) "agent_01m9unknown"
            >>= (@?= Left "unknown principal: agent_01m9unknown")
          -- Meibo becomes unavailable: the retained snapshot admits until it
          -- is older than the bound, then refuses.
          modifyIORef' stub.failCursor (const (Just "first"))
          refreshDirectory runtime.handle >>= assertLeftContaining "Meibo page 1 answered HTTP 503"
          threadDelay 400_000
          lifecycleAdmission runtime.handle (Just (declarationCoordinate pilotId)) pilotId
            >>= assertLeftContaining "directory unavailable: directory snapshot is stale"
          modifyIORef' stub.failCursor (const Nothing)
          refreshDirectory runtime.handle >>= (@?= Right ())
          lifecycleAdmission runtime.handle (Just (declarationCoordinate pilotId)) pilotId >>= (@?= Right (Just pilotId))
    ]

pilotId, heartbeatId, archiveId :: Text
pilotId = "agent_01m942hhgpeqzb38xvanmmythk"
heartbeatId = "agent_01m9000000000000heartbeat"
archiveId = "agent_01m90000000000000archive"

agent :: Text -> Text -> Lifecycle -> PrincipalRecord
agent identifier name lifecycle = PrincipalRecord {principalId = declarationCoordinate identifier, handle = declarationCoordinate name, lifecycle}

-- | Five principals in Meibo's handle order: three agents among a person
-- and a team. Page size two makes three pages.
fixturePrincipals :: [JSON.Value]
fixturePrincipals =
  [ node archiveId "agent" "archive" "deactivated" 11,
    node "person_01m9" "person" "ayumi" "active" 3,
    node heartbeatId "agent" "heartbeat" "paused" 15,
    node pilotId "agent" "pilot-agent" "active" 12,
    node "team_01m9" "team" "platform" "active" 4
  ]

node :: Text -> Text -> Text -> Text -> Int64 -> JSON.Value
node identifier kind name lifecycle position =
  JSON.object
    [ "principal_id" .= identifier,
      "kind" .= kind,
      "handle" .= name,
      "display_name" .= name,
      "avatar" .= JSON.object ["kind" .= ("none" :: Text)],
      "lifecycle" .= lifecycle,
      "profile" .= JSON.object [],
      "source_position" .= position,
      "datastore_id" .= ("datastore-1" :: Text)
    ]

nodeId :: JSON.Value -> Text
nodeId = \case
  JSON.Object fields | Just (JSON.String identifier) <- KeyMap.lookup "principal_id" fields -> identifier
  _ -> ""

-- | Set the pilot's lifecycle, leaving every other principal unchanged.
pilotLifecycle :: Text -> JSON.Value -> JSON.Value
pilotLifecycle lifecycle = \case
  JSON.Object fields
    | nodeId (JSON.Object fields) == pilotId -> JSON.Object (KeyMap.insert "lifecycle" (JSON.String lifecycle) fields)
  other -> other

-- ── The stub ───────────────────────────────────────────────────────────────

data Stub = Stub
  { principals :: !(IORef [JSON.Value]),
    -- | Answer 503 for this cursor; @first@ names the first page.
    failCursor :: !(IORef (Maybe Text)),
    -- | Claim a next page without a cursor.
    brokenChain :: !(IORef Bool),
    -- | Treat every token issued so far as revoked.
    revokeIssued :: !(IORef Bool),
    tokens :: !(IORef Int),
    requests :: !(IORef [(Text, Maybe Text)])
  }

fixtureCredentials :: Text
fixtureCredentials = "client_id: svcacc_fixture\nclient_secret: fixture-secret (shown once - store it now, it cannot be retrieved)\nscopes: meibo:read\n"

withMeibo :: (Stub -> MeiboClient -> IO a) -> IO a
withMeibo = withMeiboCredentials fixtureCredentials

withMeiboCredentials :: Text -> (Stub -> MeiboClient -> IO a) -> IO a
withMeiboCredentials credentials use =
  withStub credentials \stub port credentialsFile -> do
    let base = "http://127.0.0.1:" <> Text.pack (show port)
    client <- newMeiboClient MeiboSettings {baseUrl = base, shomeiBaseUrl = base, credentialsFile, pageSize = 2} >>= either (assertFailure . Text.unpack) pure
    use stub client

withStub :: Text -> (Stub -> Int -> FilePath -> IO a) -> IO a
withStub credentials use = do
  stub <- Stub <$> newIORef fixturePrincipals <*> newIORef Nothing <*> newIORef False <*> newIORef False <*> newIORef 0 <*> newIORef []
  bracket (writeCredentials credentials) removeFile \credentialsFile ->
    testWithApplication (pure (application stub)) \port -> use stub port credentialsFile

writeCredentials :: Text -> IO FilePath
writeCredentials credentials = do
  directory <- getTemporaryDirectory
  (path, handle) <- openTempFile directory "meibo.credentials"
  BS.hPut handle (TE.encodeUtf8 credentials)
  hClose handle
  pure path

application :: Stub -> Wai.Application
application stub request respond =
  case Wai.pathInfo request of
    ["oauth", "token"] -> do
      body <- Wai.strictRequestBody request
      -- Base64 of svcacc_fixture:fixture-secret: the first word of the
      -- secret line, without the note that follows it.
      let basic = "Basic c3ZjYWNjX2ZpeHR1cmU6Zml4dHVyZS1zZWNyZXQ="
          form = BS.toStrict body
      if lookup hAuthorization (Wai.requestHeaders request) == Just basic
        && "grant_type=client_credentials" `BS.isInfixOf` form
        && ("scope=meibo%3Aread" `BS.isInfixOf` form || "scope=meibo:read" `BS.isInfixOf` form)
        then do
          issued <- atomicModifyIORef' stub.tokens (\n -> (n + 1, n + 1))
          modifyIORef' stub.revokeIssued (const False)
          respond (oauth status200 [] (JSON.object ["access_token" .= tokenFor issued, "token_type" .= ("Bearer" :: Text), "expires_in" .= (300 :: Int), "scope" .= ("meibo:read" :: Text)]))
        else respond (oauth status401 [("WWW-Authenticate", "Basic realm=\"shomei\"")] (JSON.object ["error" .= ("invalid_client" :: Text), "error_description" .= ("client authentication failed" :: Text)]))
    ["v1", "principals"] -> do
      issued <- readIORef stub.tokens
      revoked <- readIORef stub.revokeIssued
      let query = Wai.queryString request
          first = maybe "" (TE.decodeUtf8 . maybe "" id) (lookup "first" query)
          cursor = TE.decodeUtf8 <$> (lookup "cursor" query >>= id)
      if revoked || lookup hAuthorization (Wai.requestHeaders request) /= Just ("Bearer " <> TE.encodeUtf8 (tokenFor issued))
        then respond (json status401 (JSON.object ["error" .= ("unauthorized" :: Text)]))
        else do
          modifyIORef' stub.requests ((first, cursor) :)
          failing <- readIORef stub.failCursor
          broken <- readIORef stub.brokenChain
          everyone <- readIORef stub.principals
          let size = either (const 20) fst (readInt first)
              offset = maybe 0 (either (const 0) fst . readInt) cursor
              served = take size (drop offset everyone)
              next = offset + length served
              more = next < length everyone
          if failing == Just (maybe "first" id cursor)
            then respond (json status503 (JSON.object ["error" .= ("store unavailable" :: Text)]))
            else
              respond . json status200 $
                JSON.object
                  [ "edges" .= [JSON.object ["node" .= principal, "cursor" .= Text.pack (show (offset + i))] | (i, principal) <- zip [1 :: Int ..] served],
                    "pageInfo"
                      .= JSON.object
                        ( ["hasNextPage" .= (more || broken)]
                            <> ["endCursor" .= Text.pack (show next) | more, not broken]
                        )
                  ]
    _ -> respond (Wai.responseLBS status404 [] "")
  where
    tokenFor issued = "fixture-token-" <> Text.pack (show issued)
    json status value = Wai.responseLBS status [(hContentType, "application/json")] (JSON.encode value)
    -- Shōmei's token endpoint sends these on every response, and its client
    -- requires them.
    oauth status extra value = Wai.responseLBS status ([(hContentType, "application/json"), ("Cache-Control", "no-store"), ("Pragma", "no-cache")] <> extra) (JSON.encode value)
    readInt raw = case reads (Text.unpack raw) of
      [(value, "")] -> Right (value :: Int, ())
      _ -> Left ()

resolvedConfig :: [(Text, Text)] -> AppConfig
resolvedConfig variables =
  case answer (resolve defaultResolveOptions [source] (appConfigWith meiboDirectorySettings)) of
    Left failure -> error ("the meibo settings did not resolve: " <> show failure)
    Right config -> config
  where
    bindings = either (error . Text.unpack) id (environmentBindingsWith meiboDirectorySettings)
    source = environmentSource bindings (envSnapshot variables)

assertLeftContaining :: Text -> Either Text a -> IO ()
assertLeftContaining expected = \case
  Left problem -> assertBool ("expected " <> show expected <> " in " <> show problem) (expected `Text.isInfixOf` problem)
  Right _ -> assertFailure ("expected a failure containing " <> show expected)
