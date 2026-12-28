module Kikan.RepositoryEvidenceSpec (tests) where

import Auth.Biscuit (toPublic)
import Control.Lens ((&), (.~))
import Data.Aeson ((.=))
import Data.Aeson qualified as JSON
import Data.Aeson.KeyMap qualified as Keys
import Data.Generics.Labels ()
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Data.Time (addUTCTime, getCurrentTime)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime, utcTimeToPOSIXSeconds)
import Data.Vector qualified as Vector
import En.Biscuit.Grant (Audience (..), EnGrant (..), RequestId (..))
import En.Biscuit.Keys (parseSigningKeyText, renderIssuerKeySetText, singleKey)
import En.Biscuit.Mint (MintConfig (..), MintedGrant (..), mintObjectGrantWithExpiry)
import En.Check (CheckDecision (Allowed))
import En.Revision (ConsistencyToken (..), SchemaHash (..))
import En.Schema (ObjectType (..), RelationName (..))
import En.Tuple (ObjectRef (..), Subject (SubjectId))
import FlowPack.Examples (examplesPack)
import Hasql.Pool qualified as Pool
import Keiro.Workflow (WorkflowOutcome (..))
import Kikan.En.Action qualified as En
import Kikan.OutputDeliverySpec (withEvidenceRunBase)
import Kikan.Shikigami.Binding.Authority (kikanAuthorityAdapter)
import Kiroku.Store.Connection (withStore)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types (hAuthorization, hCacheControl, hContentType, status200, status202, status404)
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp (testWithApplication)
import Pgmq qualified
import Servant.Health (ProbeVerdict (Healthy))
import Shikigami.Agent.Catalog (AgentCatalog (..))
import Shikigami.Agent.Decl (AgentDecl (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.RunJob (RunJob (..), runJobWorkflowId)
import Shikigami.Agent.Workflow qualified as Agent
import Shikigami.AgentRun.Api (AgentRunAccepted (..), AgentRunStatus (..), RepositoryEvidenceView (..))
import Shikigami.AgentRun.Status (deriveRunStatus)
import Shikigami.App (AppEnv (..))
import Shikigami.App.Config (HttpAuthSettings (AuthBearer), defaultAppConfig, opaqueSecretText)
import Shikigami.Authority (Authority, observeDecisions, recordedIn)
import Shikigami.Authority.Adapter (AuthorityAdapter (..), AuthorityContext (..))
import Shikigami.Directory qualified as Directory
import Shikigami.Flow.Pack (composeFlowRegistry)
import Shikigami.Log qualified as Log
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Shikigami.Output (emptyOutputRegistry)
import Shikigami.Pack.Setting (packSettingsWithSecrets)
import Shikigami.RunJobs (decodeRunJob)
import Shikigami.Server.App (shikigamiApplication)
import Shikigami.Server.Boot (newServerEnvWith)
import Shikigami.Trigger.Enqueue (ensureRunQueue, runQueueName)
import Shikigami.Workers.Config (configuredEvidenceHost)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workflow.Versioning (LeasedRun (..))
import System.Directory (canonicalizePath, createDirectory)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (callProcess)
import Test.Tasty (TestTree)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testCase "RepositoryEvidence HTTP replay and configured Kikan authority authorize exact committed reads" $
    withSystemTempDirectory "kikan-repository-evidence" \directory ->
      withEvidenceRunBase fixture \base env pool ->
        withConfiguredAuthority \authorizer requests -> do
          source <- canonicalizePath directory
          prepareRepository source
          declaration <- right =<< loadAgent "../flow-pack-examples/agents/repository-review.dhall"
          directoryHandle <-
            Directory.newDirectoryHandle $
              Directory.staticDirectorySource [Directory.PrincipalRecord (declarationCoordinate "agent_repository_review") (declarationCoordinate "repository-review") Directory.Active]
          _ <- right =<< Directory.refreshDirectory directoryHandle
          settings <- jsonResult (JSON.fromJSON (evidenceConfig source))
          host <- right =<< configuredEvidenceHost (defaultAppConfig & #repositoryEvidenceSettings .~ Just settings)
          flows <- right (composeFlowRegistry [examplesPack])
          let deps =
                base
                  & #flows .~ flows
                  & #agents .~ [declaration]
                  & #outputs .~ emptyOutputRegistry
                  & #directory .~ directoryHandle
                  & #repositoryEvidence .~ host
                  & #actionAuthority .~ recordedIn Log.silentLogger Nothing pool authorizer
              catalog = AgentCatalog (Map.singleton declaration.name declaration) 0
          _ <- right =<< ensureRunQueue pool
          withStore env.connectionSettings \store -> do
            let authorized =
                  defaultAppConfig & #httpAuth .~ AuthBearer (opaqueSecretText "fixture-run-reader-token") (declarationCoordinate "fixture-caller")
                server =
                  newServerEnvWith env.tracer authorized pool Log.silentLogger catalog directoryHandle (pure Healthy) (pure Healthy)
                    & #readRunStatus .~ deriveRunStatus store
            testWithApplication (pure (shikigamiApplication server)) \port -> do
              manager <- Http.newManager Http.defaultManagerSettings
              let request method urlSuffix value = do
                    prepared <- Http.parseRequest ("http://127.0.0.1:" <> show port <> urlSuffix)
                    Http.httpLbs prepared {Http.method = method, Http.requestHeaders = [(hContentType, "application/json"), (hAuthorization, "Bearer fixture-run-reader-token")], Http.requestBody = Http.RequestBodyLBS (JSON.encode value)} manager
                  route = "/agents/repository-review/runs"
                  input = JSON.object ["idempotencyKey" .= ("evidence-example" :: Text), "payload" .= JSON.object ["ref" .= ("refs/heads/ignored" :: Text), "path" .= ("reviews/raw/private.md" :: Text), "fileBytes" .= (9000 :: Int)]]
              first <- request "POST" route input
              second <- request "POST" route input
              Http.responseStatus first @?= status202
              accepted <- right (JSON.eitherDecode (Http.responseBody first)) :: IO AgentRunAccepted
              repeated <- right (JSON.eitherDecode (Http.responseBody second)) :: IO AgentRunAccepted
              repeated.runId @?= accepted.runId
              messages <- right =<< Pool.use pool (Pgmq.readMessage (Pgmq.ReadMessage runQueueName 60 (Just 2) Nothing))
              job <- case Vector.toList messages of
                [Pgmq.Message {Pgmq.body = Pgmq.MessageBody value}] -> right (decodeRunJob value)
                _ -> assertFailure "duplicate acceptance enqueued multiple jobs"
              runJobWorkflowId job @?= knownWorkflowId accepted.runId
              result <- right =<< Agent.runAgentRunWorkflowLeased deps (job {repository = Just "mori://other/unapproved"})
              case result of
                Advanced (Completed (Right _)) -> pure ()
                _ -> assertFailure (show result)
              response <- request "GET" (route <> "/" <> Text.unpack accepted.runId) JSON.Null
              Http.responseStatus response @?= status200
              view <- right (JSON.eitherDecode (Http.responseBody response)) :: IO AgentRunStatus
              view.status @?= "succeeded"
              case view.repositoryEvidence of
                Just (RepositoryEvidenceView (JSON.Object fields)) -> do
                  Keys.lookup "files" fields @?= Just (JSON.toJSON (3 :: Int))
                  Keys.lookup "bytes" fields @?= Just (JSON.toJSON (15 :: Int))
                  assertBool "only the approved committed source is cited" ("sha256:2c8b08da5ce60398e1f19af0e5dccc744df274b826abe585eaba68c525434806" `Text.isInfixOf` Text.pack (show fields))
                  assertBool "the worktree file and denied content were private" (not ("sentinel" `Text.isInfixOf` Text.pack (show fields)))
                _ -> assertFailure "metadata missing from HTTP response"
              resources <- requests
              map En.actionTag resources @?= concatMap (\_ -> ["connect_capability", "invoke_capability_tool"]) [1 :: Int .. 4]
              let invocations = [En.canonicalResourceText (En.actionResource action) | action <- resources, En.actionTag action == "invoke_capability_tool"]
              case invocations of
                [resolve, one, two, three] -> do
                  assertBool "a distinct exact resolve action" ("/resolve" `Text.isSuffixOf` resolve)
                  assertBool "the three file invocations use the same pinned policy" (one == two && two == three && "/read" `Text.isSuffixOf` one)
                _ -> assertFailure "evidence actions did not reach the configured adapter"

withConfiguredAuthority :: (Authority -> IO [En.AgentAction] -> IO a) -> IO a
withConfiguredAuthority use = do
  -- Public synthetic fixture key. The stub signs the exact requested action.
  (keyId, key) <- right (parseSigningKeyText "1:a2c4ead323536b925f3488ee83e0888b79c2761405ca7c0c9a018c7c1905eecc")
  observed <- newIORef []
  let stub request respond = case Wai.pathInfo request of
        ["oauth", "token"] ->
          respond $
            Wai.responseLBS status200 [(hContentType, "application/json"), (hCacheControl, "no-store"), ("Pragma", "no-cache")] $
              JSON.encode (JSON.object ["access_token" .= ("fixture-access-token" :: Text), "token_type" .= ("Bearer" :: Text), "expires_in" .= (60 :: Int), "scope" .= ("kikan-en:authorize-agent-action" :: Text)])
        ["v1", "agent-actions", "authorize"] -> do
          lookup hAuthorization (Wai.requestHeaders request) @?= Just "Bearer fixture-access-token"
          wire <- right . JSON.eitherDecode @En.AuthorizeActionRequest =<< Wai.strictRequestBody request
          modifyIORef' observed (<> [wire.action])
          now <- getCurrentTime
          let wholeSecond = posixSecondsToUTCTime (fromInteger (floor (utcTimeToPOSIXSeconds now)))
              expiry = addUTCTime 30 wholeSecond
              grant =
                EnGrant
                  { subject = SubjectId (ObjectRef (ObjectType "agent") (En.agentPrincipalText wire.principal)),
                    permission = RelationName (En.actionOperation wire.action),
                    object = ObjectRef (ObjectType (En.actionObjectType wire.action)) (En.actionObjectId wire.action),
                    consistencyToken = ConsistencyToken "fixture-snapshot",
                    schemaHash = SchemaHash "fixture-schema",
                    expiresAt = expiry,
                    audience = Audience "shikigami",
                    requestId = Just (RequestId (En.requestIdText wire.requestId)),
                    revocationId = Nothing
                  }
          minted <- right =<< mintObjectGrantWithExpiry (MintConfig {issuerSecretKey = key, issuerKeyId = keyId, defaultTtl = 30, now = pure now}) expiry Allowed grant
          proof <- right (En.mkDecisionProof (decodeUtf8 minted.token))
          checkedAt <- right (En.mkConsistencyToken "fixture-snapshot")
          respondJson respond (En.IssuedActionProof {proof, expiresAt = minted.expiresAt, revocationIds = [], checkedAt})
        _ -> respond (Wai.responseLBS status404 [] "")
      respondJson respond value = respond (Wai.responseLBS status200 [(hContentType, "application/json")] (JSON.encode value))
  testWithApplication (pure stub) \port -> do
    let address = JSON.String ("http://127.0.0.1:" <> Text.pack (show port))
        settings =
          packSettingsWithSecrets
            [ ("authorization.actions.kikan_en.base_url", address),
              ("authorization.actions.shomei.base_url", address),
              ("authorization.actions.shomei.client_id", JSON.String "fixture-worker"),
              ("authorization.actions.en.issuer_public_keys", JSON.String (renderIssuerKeySetText (singleKey keyId (toPublic key)))),
              ("authorization.actions.en.schema_hashes", JSON.String "fixture-schema"),
              ("authorization.actions.caller_id", JSON.String "fixture-worker")
            ]
            [("credentials.authorization.actions.shomei.client_secret", "fixture-secret")]
    authorizer <- right =<< kikanAuthorityAdapter.build (AuthorityContext Log.silentLogger settings)
    let diagnose _ _ = either (assertFailure . show) (const (pure ()))
    use (observeDecisions diagnose authorizer) (readIORef observed)

evidenceConfig :: FilePath -> JSON.Value
evidenceConfig source =
  JSON.object
    [ "repositories" .= [JSON.object ["identity" .= repo, "source" .= source]],
      "policies"
        .= JSON.object
          [ "review"
              .= JSON.object
                [ "repository" .= repo,
                  "ref" .= ("refs/heads/main" :: Text),
                  "allow" .= (["reviews/"] :: [Text]),
                  "deny" .= (["reviews/raw/"] :: [Text]),
                  "limits" .= JSON.object ["files" .= (3 :: Int), "fileBytes" .= (6 :: Int), "totalBytes" .= (15 :: Int)]
                ]
          ],
      "grants" .= [JSON.object ["agent" .= ("repository-review" :: Text), "principal" .= ("agent_repository_review" :: Text), "policy" .= ("review" :: Text)]]
    ]
  where
    repo = "mori://fixture/review" :: Text

prepareRepository :: FilePath -> IO ()
prepareRepository root = do
  let git args = callProcess "git" (["-C", root] <> args)
      reviews = root </> "reviews"
  git ["init", "-q", "-b", "main"]
  createDirectory reviews
  createDirectory (reviews </> "raw")
  writeFile (reviews </> "first.md") "one\n"
  writeFile (reviews </> "second.md") "four\n"
  writeFile (reviews </> "third.md") "three\n"
  writeFile (reviews </> "raw" </> "private.md") "excluded sentinel"
  git ["add", "--", "reviews"]
  git ["-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null", "-c", "user.name=Evidence", "-c", "user.email=evidence@example.test", "commit", "-qm", "committed evidence"]
  writeFile (reviews </> "first.md") "not the committed bytes, sentinel"

jsonResult :: JSON.Result a -> IO a
jsonResult = \case
  JSON.Error err -> assertFailure err
  JSON.Success value -> pure value

right :: (Show e) => Either e a -> IO a
right = either (assertFailure . show) pure
