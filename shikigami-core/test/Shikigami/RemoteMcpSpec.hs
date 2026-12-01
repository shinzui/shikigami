-- | Remote MCP bindings (plan 142): the operator binding, its revision and
-- catalog codec, and the provider against a loopback 2026-07-28 server.
module Shikigami.RemoteMcpSpec (tests, echoBinding, echoServer, Ran (..), runTool, denying, scope, acquired, refusedAcquire, toolName) where

import Control.Exception (SomeAsyncException, SomeException, fromException, tryJust)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LazyByteString
import Data.Functor ((<&>))
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Effectful (runEff)
import Effectful.Error.Static (runErrorNoCallStack)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Authority (Action (UseCapability), Authority, AuthorityFailure (PolicyDenied), CapabilityOperation (..), DecisionSource (DecidedByFixture), allowAllForTests, authority)
import Shikigami.Capability.Catalog (ExecutionMode (Durable))
import Shikigami.Capability.Declared.Catalog
import Shikigami.Capability.Mcp
import Shikigami.Capability.Mcp.Local (mcpBindingRevision)
import Shikigami.Capability.Mcp.Remote
import Shikigami.Capability.Overlay (CapabilityOperationClass (..), capabilityRevisionText)
import Shikigami.Capability.Provider (CapabilityAcquireError (..), CapabilityLease (..), CapabilityProvider (..), CapabilityRun (..), CapabilityScope (..))
import Shikigami.McpHttpFixture
import Shikigami.Record (ActionRecord, RecordEvent, memoryRecord, unspecifiedTier)
import Shikumi.Error (ShikumiError)
import Shikumi.LLM (runLLM)
import Shikumi.Tool (SomeTool, ToolError, runErasedOutput, someToolDescription, someToolName)
import Shikumi.Tool.Output (ToolOutput (..))
import System.Directory (getTemporaryDirectory, makeAbsolute, removeFile)
import System.Environment (setEnv)
import System.FilePath ((</>))
import System.IO (hClose, openTempFile)
import System.Timeout (timeout)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))
import Prelude

tests :: TestTree
tests =
  testGroup
    "remote MCP bindings"
    [ bindingTests,
      catalogTests,
      providerTests
    ]

bindingTests :: TestTree
bindingTests =
  testGroup
    "binding"
    [ testCase "a credential-bearing, non-loopback http or mutating binding is refused" do
        validateRemoteMcpBinding (echoBinding "https://mcp.example.com/mcp") @?= Right ()
        validateRemoteMcpBinding (echoBinding "http://127.0.0.1:9/mcp") @?= Right ()
        refusedWith "must not embed credentials" (validateRemoteMcpBinding (echoBinding "https://user:sentinel-secret@mcp.example.com/mcp"))
        refusedWith "must use https" (validateRemoteMcpBinding (echoBinding "http://mcp.example.com/mcp"))
        refusedWith "must be an Observation" (validateRemoteMcpBinding (echoBinding "https://mcp.example.com/mcp") {tools = [(approvedEcho echoSchema) {operationClass = IdempotentMutation}]})
        refusedWith "environment variable name" (validateRemoteMcpBinding (echoBinding "https://mcp.example.com/mcp") {credentials = RemoteMcpCredentials {bearer = Just "not a name", headers = []}})
        refusedWith "between 1 and" (validateRemoteMcpBinding (echoBinding "https://mcp.example.com/mcp") {limits = defaultRemoteMcpLimits {discoveryPages = 0}})
        case validateRemoteMcpBinding (echoBinding "https://user:sentinel-secret@mcp.example.com/mcp") of
          Left problem -> assertBool "the refusal repeats no credential" (not ("sentinel-secret" `Text.isInfixOf` problem))
          Right () -> assertFailure "expected a refusal",
      testCase "the remote revision covers endpoint, profile, limits and contracts but not credentials" do
        let base = echoBinding "https://mcp.example.com/mcp"
            revision = capabilityRevisionText . remoteMcpBindingRevision
        assertBool "prefix" ("mcp-v2-" `Text.isPrefixOf` revision base)
        assertBool "endpoint" (revision base /= revision base {endpoint = "https://other.example.com/mcp"})
        assertBool "profile" (revision base /= revision base {profile = ModernOnly})
        assertBool "limits" (revision base /= revision base {limits = defaultRemoteMcpLimits {requestSeconds = 5}})
        assertBool "input schema" (revision base /= revision base {tools = [approvedEcho (object ["type" .= ("object" :: Text)])]})
        assertBool "output schema" (revision base /= revision base {tools = [(approvedEcho echoSchema) {outputSchema = Just "{\"type\":\"object\"}"}]})
        revision base {credentials = RemoteMcpCredentials {bearer = Just "OTHER_TOKEN", headers = [CredentialHeader {name = "X-Api-Key", reference = "KEY"}]}} @?= revision base,
      testCase "an existing stdio binding keeps its revision" do
        capabilityRevisionText (mcpBindingRevision stdioBinding) @?= stdioRevision,
      testCase "discovery must offer each requested tool once with the approved schemas" do
        let binding = echoBinding "https://mcp.example.com/mcp"
            offered schema output = OfferedRemoteTool {name = "echo", inputSchema = schema, outputSchema = output}
            extra = OfferedRemoteTool {name = "delete_everything", inputSchema = object [], outputSchema = Nothing}
            verify = verifyOfferedRemoteTools binding (toolName "echo" :| [])
        verify [offered echoSchema Nothing, extra] [] @?= Right ()
        verify [extra] [] @?= Left (ApprovedToolMissing (toolName "echo"))
        verify [offered echoSchema Nothing, offered echoSchema Nothing] [] @?= Left (ApprovedToolOfferedTwice (toolName "echo"))
        verify [offered (object []) Nothing] [] @?= Left (ApprovedSchemaChanged (toolName "echo"))
        verify [offered echoSchema (Just (object []))] [] @?= Left (ApprovedOutputSchemaChanged (toolName "echo"))
        verify [] [("echo", "invalid x-mcp-header")] @?= Left (ApprovedToolRejected (toolName "echo") "invalid x-mcp-header")
        verifyOfferedRemoteTools binding (toolName "delete_everything" :| []) [extra] [] @?= Left (RequestedToolNotApproved (toolName "delete_everything")),
      testCase "only a Skill hosts a remote binding" do
        let request = McpToolRequest {server = serverId "echo", tools = toolName "echo" :| []}
        stdioMcpOnly "a coding agent" [(RemoteServer (echoBinding "https://mcp.example.com/mcp"), request)]
          @?= Left (RemoteMcpUnsupportedForHost "a coding agent" (serverId "echo"))
        fmap (fmap snd) (stdioMcpOnly "a Flow" [(StdioServer stdioBinding, request)]) @?= Right [request]
    ]

catalogTests :: TestTree
catalogTests =
  testGroup
    "tools file"
    [ testCase "a tools file written before remote bindings still loads" do
        schema <- toolsSchema
        loaded <-
          withDhall
            ( "let T = "
                <> schema
                <> " in { cli = [] : List T.CliToolCeiling, mcp = [ { server = \"git\", command = \"/bin/false\", arguments = [] : List T.McpArgument, environment = [] : List Text, tools = [] : List T.ApprovedMcpTool } ] }"
            )
            loadToolCatalog
        case loaded of
          Right catalog -> ((.server) <$> catalog.mcp, length catalog.remoteMcp) @?= ([serverId "git"], 0)
          Left problem -> assertFailure (Text.unpack problem),
      testCase "a remote binding loads with its defaults and a credential-bearing endpoint is refused" do
        schema <- toolsSchema
        let catalog endpoint' =
              "let T = "
                <> schema
                <> " let A = "
                <> Text.replace "Tools.dhall" "Agent.dhall" schema
                <> " in T.Catalog::{ remoteMcp = [ T.RemoteMcpBinding::{ server = \"echo\", endpoint = \""
                <> endpoint'
                <> "\", credentials = T.RemoteMcpCredentials::{ bearer = Some \"ECHO_TOKEN\" }, tools = [ { remoteName = \"echo\", description = \"Echo.\", inputSchema = \"{}\", outputSchema = None Text, operationClass = A.OperationClass.Observation } ] } ] }"
        loaded <- withDhall (catalog "https://mcp.example.com/mcp") loadToolCatalog
        case loaded of
          Right parsed -> case parsed.remoteMcp of
            [binding] -> (binding.profile, binding.limits, binding.credentials.bearer) @?= (Auto, defaultRemoteMcpLimits, Just "ECHO_TOKEN")
            other -> assertFailure ("expected one remote binding, got " <> show other)
          Left problem -> assertFailure (Text.unpack problem)
        refused <- withDhall (catalog "https://me:sentinel-secret@mcp.example.com/mcp") loadToolCatalog
        case refused of
          Left problem -> do
            assertBool (Text.unpack problem) ("must not embed credentials" `Text.isInfixOf` problem)
            assertBool "no credential in the refusal" (not ("sentinel-secret" `Text.isInfixOf` problem))
          Right _ -> assertFailure "expected the credential-bearing endpoint to be refused",
      testCase "a server bound over both transports is refused" do
        schema <- toolsSchema
        loaded <-
          withDhall
            ( "let T = "
                <> schema
                <> " in T.Catalog::{ mcp = [ { server = \"echo\", command = \"/bin/false\", arguments = [] : List T.McpArgument, environment = [] : List Text, tools = [] : List T.ApprovedMcpTool } ], remoteMcp = [ T.RemoteMcpBinding::{ server = \"echo\", endpoint = \"https://mcp.example.com/mcp\", tools = [] : List T.ApprovedRemoteMcpTool } ] }"
            )
            loadToolCatalog
        either (\problem -> assertBool (Text.unpack problem) ("more than once" `Text.isInfixOf` problem)) (const (assertFailure "expected a refusal")) loaded
    ]

providerTests :: TestTree
providerTests =
  testGroup
    "provider"
    [ testCase "an approved observation is discovered over two pages and called once with the operator's credential" do
        withToken \token -> withMcpFixture (echoServer (Just token)) \fixture -> do
          (record, events) <- memoryRecord
          let binding = (echoBinding fixture.url) {credentials = RemoteMcpCredentials {bearer = Just tokenVariable, headers = []}}
          lease <- acquired (remoteMcpToolProvider (host record allowAllForTests) binding (toolName "echo" :| []))
          (someToolName <$> lease.tools) @?= ["echo"]
          (someToolDescription <$> lease.tools) @?= ["Echo the operator's text."]
          [echo] <- pure lease.tools
          output <- runTool echo (object ["text" .= ("hello" :: Text)])
          case output of
            Output ToolOutput {structuredContent} -> structuredContent @?= Just (object ["echoed" .= ("hello" :: Text)])
            other -> assertFailure ("expected a structured result, got " <> show other)
          _ <- lease.release
          seen <- fixture.requests
          toolMethods seen @?= ["server/discover", "tools/list", "tools/list", "tools/call"]
          ((.cursor) <$> seen) @?= [Nothing, Nothing, Just "page-1", Nothing]
          [called] <- pure [request | request <- seen, request.method == "tools/call"]
          (called.target, called.arguments) @?= (Just "echo", Just (object ["text" .= ("hello" :: Text)]))
          assertBool "every request carries the credential" (all (\request -> request.authorization == Just ("Bearer " <> Text.Encoding.encodeUtf8 token)) seen)
          recorded <- events
          assertNoSecret token recorded
          length recorded @?= 2,
      testCase "a credential the server rejects refuses acquisition after its first request" do
        withToken \token -> withMcpFixture (echoServer (Just "rotated-token-c41e")) \fixture -> do
          (record, events) <- memoryRecord
          let binding = (echoBinding fixture.url) {credentials = RemoteMcpCredentials {bearer = Just tokenVariable, headers = []}}
          result <- (remoteMcpToolProvider (host record allowAllForTests) binding (toolName "echo" :| [])).acquire scope
          refusal result
          seen <- fixture.requests
          toolMethods seen @?= ["server/discover"]
          (.authorization) <$> seen @?= [Just ("Bearer " <> Text.Encoding.encodeUtf8 token)]
          events >>= assertNoSecret token,
      testCase "a denied connect sends nothing" do
        withMcpFixture (echoServer Nothing) \fixture -> do
          (record, events) <- memoryRecord
          result <- (remoteMcpToolProvider (host record (denying \_ -> True)) (echoBinding fixture.url) (toolName "echo" :| [])).acquire scope
          refusal result
          fixture.requests >>= (@?= [])
          events >>= \recorded -> length recorded @?= 1,
      testCase "a grant revoked before the second page stops discovery" do
        withMcpFixture (echoServer Nothing) \fixture -> do
          (record, _) <- memoryRecord
          decided <- newIORef (0 :: Int)
          let revoking = authority DecidedByFixture \principal action -> do
                count <- atomicModifyIORef' decided (\n -> (n + 1, n + 1))
                if count > 2 then pure (Left (PolicyDenied "grant revoked")) else allowAllForTests.decide principal action
          result <- (remoteMcpToolProvider (host record revoking) (echoBinding fixture.url) (toolName "echo" :| [])).acquire scope
          refusal result
          seen <- fixture.requests
          toolMethods seen @?= ["server/discover", "tools/list"],
      testCase "a denied invocation reaches no tool" do
        withMcpFixture (echoServer Nothing) \fixture -> do
          (record, _) <- memoryRecord
          let invokeDenied = denying \case
                UseCapability (InvokeTool _) _ -> True
                _ -> False
          lease <- acquired (remoteMcpToolProvider (host record invokeDenied) (echoBinding fixture.url) (toolName "echo" :| []))
          [echo] <- pure lease.tools
          output <- runTool echo (object ["text" .= ("hello" :: Text)])
          case output of
            Thrown _ -> pure ()
            other -> assertFailure ("expected the call to end the loop, got " <> show other)
          _ <- lease.release
          seen <- fixture.requests
          assertBool "no tools/call" ("tools/call" `notElem` toolMethods seen),
      testCase "schema drift, a missing approved tool and a missing credential refuse" do
        withMcpFixture (echoServer Nothing) {pages = [[fixtureTool "echo" (object ["type" .= ("object" :: Text), "properties" .= object []])]]} \fixture -> do
          (record, _) <- memoryRecord
          drifted <- (remoteMcpToolProvider (host record allowAllForTests) (echoBinding fixture.url) (toolName "echo" :| [])).acquire scope
          refusedAcquire "schema changed" drifted
        withMcpFixture (echoServer Nothing) {pages = [[fixtureTool "other" (object [])]]} \fixture -> do
          (record, _) <- memoryRecord
          missing <- (remoteMcpToolProvider (host record allowAllForTests) (echoBinding fixture.url) (toolName "echo" :| [])).acquire scope
          refusedAcquire "not offered" missing
        withMcpFixture (echoServer Nothing) \fixture -> do
          (record, _) <- memoryRecord
          let binding = (echoBinding fixture.url) {credentials = RemoteMcpCredentials {bearer = Just "SHIKIGAMI_TEST_REMOTE_MCP_UNSET", headers = []}}
          unresolved <- (remoteMcpToolProvider (host record allowAllForTests) binding (toolName "echo" :| [])).acquire scope
          refusedAcquire "is not set" unresolved
          fixture.requests >>= (@?= []),
      testCase "a timed-out, oversize or contract-breaking result ends the loop after one call" do
        let once server' binding' = withMcpFixture server' \fixture -> do
              (record, _) <- memoryRecord
              lease <- acquired (remoteMcpToolProvider (host record allowAllForTests) (binding' fixture.url) (toolName "echo" :| []))
              [echo] <- pure lease.tools
              output <- runTool echo (object ["text" .= ("hello" :: Text)])
              _ <- lease.release
              seen <- fixture.requests
              length [() | request <- seen, request.method == "tools/call"] @?= 1
              case output of
                Thrown _ -> pure ()
                other -> assertFailure ("expected the call to end the loop, got " <> show other)
            limited limits' url' = (echoBinding url') {limits = limits'}
        once (echoServer Nothing) {callDelay = 2500000} (limited defaultRemoteMcpLimits {requestSeconds = 1})
        once (echoServer Nothing) {call = \_ _ -> pure (structuredResult (object ["echoed" .= Text.replicate 8192 "x"]))} (limited defaultRemoteMcpLimits {maxResponseBytes = 4096})
        once (echoServer Nothing) {pages = [[(fixtureTool "echo" echoSchema) {outputSchema = Just echoOutput}]], call = \_ _ -> pure (structuredResult (object ["echoed" .= (3 :: Int)]))} \url' -> (echoBinding url') {tools = [(approvedEcho echoSchema) {outputSchema = Just (encoded echoOutput)}]},
      testCase "a tool error stays visible to the model" do
        withMcpFixture (echoServer Nothing) {call = \_ _ -> pure (object ["content" .= [object ["type" .= ("text" :: Text), "text" .= ("no such text" :: Text)]], "isError" .= True])} \fixture -> do
          (record, _) <- memoryRecord
          lease <- acquired (remoteMcpToolProvider (host record allowAllForTests) (echoBinding fixture.url) (toolName "echo" :| []))
          [echo] <- pure lease.tools
          output <- runTool echo (object ["text" .= ("hello" :: Text)])
          _ <- lease.release
          case output of
            Output _ -> pure ()
            Failed _ -> pure ()
            other -> assertFailure ("expected a visible tool error, got " <> show other),
      testCase "cancelling a call in flight returns promptly and the lease still releases" do
        withMcpFixture (echoServer Nothing) {callDelay = 5000000} \fixture -> do
          (record, _) <- memoryRecord
          lease <- acquired (remoteMcpToolProvider (host record allowAllForTests) (echoBinding fixture.url) (toolName "echo" :| []))
          [echo] <- pure lease.tools
          cancelled <- timeout 300000 (runTool echo (object ["text" .= ("hello" :: Text)]))
          case cancelled of
            Nothing -> pure ()
            Just other -> assertFailure ("expected the call to be cancelled, got " <> show other)
          released <- timeout 2000000 lease.release
          released @?= Just (Right ())
    ]

-- ---------------------------------------------------------------------------
-- Fixtures

echoSchema :: Value
echoSchema = object ["type" .= ("object" :: Text), "properties" .= object ["text" .= object ["type" .= ("string" :: Text)]], "required" .= ["text" :: Text]]

echoOutput :: Value
echoOutput = object ["type" .= ("object" :: Text), "properties" .= object ["echoed" .= object ["type" .= ("string" :: Text)]], "required" .= ["echoed" :: Text]]

-- | A server offering @echo@ on the first page and an unapproved tool on the second.
echoServer :: Maybe Text -> FixtureServer
echoServer token =
  defaultFixtureServer
    { pages = [[fixtureTool "echo" echoSchema], [fixtureTool "delete_everything" (object ["type" .= ("object" :: Text)])]],
      call = \_ arguments -> pure (structuredResult (object ["echoed" .= textOf arguments])),
      requiredBearer = Text.Encoding.encodeUtf8 <$> token
    }
  where
    textOf = \case
      Object fields -> maybe Null id (KeyMap.lookup "text" fields)
      _ -> Null

approvedEcho :: Value -> ApprovedRemoteMcpTool
approvedEcho schema = ApprovedRemoteMcpTool {remoteName = toolName "echo", description = "Echo the operator's text.", inputSchema = encoded schema, outputSchema = Nothing, operationClass = Observation}

echoBinding :: Text -> RemoteMcpBinding
echoBinding endpoint' =
  RemoteMcpBinding
    { server = serverId "echo",
      endpoint = endpoint',
      profile = Auto,
      credentials = RemoteMcpCredentials {bearer = Nothing, headers = []},
      limits = defaultRemoteMcpLimits {connectSeconds = 5, requestSeconds = 5},
      tools = [approvedEcho echoSchema]
    }

stdioBinding :: McpBinding
stdioBinding = McpBinding {server = serverId "git", command = "/bin/false", arguments = [LiteralArgument "--repository", WorkspaceRootArgument], environment = [], tools = [ApprovedMcpTool {remoteName = toolName "git_status", description = "git_status", inputSchema = "{\"type\":\"object\"}", operationClass = Observation}]}

-- | The revision 'stdioBinding' had before remote bindings existed.
stdioRevision :: Text
stdioRevision = "mcp-v1-sha256-4f3c17e2d273f999eed8c7de242a0654ed9f05c0bec9626be723784923b89438"

tokenVariable :: Text
tokenVariable = "SHIKIGAMI_TEST_REMOTE_MCP_TOKEN"

withToken :: (Text -> IO a) -> IO a
withToken action = do
  let token = "sentinel-token-7f3a"
  setEnv (Text.unpack tokenVariable) (Text.unpack token)
  action token

host :: ActionRecord -> Authority -> RemoteMcpHost
host record authority' = RemoteMcpHost {record, tier = unspecifiedTier, agent = either (error . show) id (mkAgentName "remote-echo"), authority = authority', resolver = environmentCredentials}

denying :: (Action -> Bool) -> Authority
denying refused = authority DecidedByFixture \principal action ->
  if refused action then pure (Left (PolicyDenied "fixture denial")) else allowAllForTests.decide principal action

scope :: CapabilityScope
scope = CapabilityScope {runId = OneOffRun "remote-mcp-test", principal = declarationCoordinate "principal_test", mode = Durable}

acquired :: CapabilityProvider -> IO CapabilityLease
acquired provider =
  provider.acquire scope >>= \case
    Right lease -> pure lease
    Left (CapabilityAcquireError problem) -> assertFailure ("acquisition refused: " <> Text.unpack problem) >> error "unreachable"

refusal :: Either CapabilityAcquireError CapabilityLease -> IO ()
refusal = \case
  Left _ -> pure ()
  Right _ -> assertFailure "expected the acquisition to be refused"

refusedAcquire :: Text -> Either CapabilityAcquireError CapabilityLease -> IO ()
refusedAcquire expected = \case
  Left (CapabilityAcquireError problem) -> assertBool (Text.unpack problem) (expected `Text.isInfixOf` problem)
  Right _ -> assertFailure ("expected a refusal mentioning " <> Text.unpack expected)

refusedWith :: Text -> Either Text () -> IO ()
refusedWith expected = \case
  Left problem -> assertBool (Text.unpack problem) (expected `Text.isInfixOf` problem)
  Right () -> assertFailure ("expected a refusal mentioning " <> Text.unpack expected)

-- | How a leased tool ended outside a model loop.
data Ran
  = -- | An error that ends the agent's loop.
    Thrown !Text
  | -- | A tool error the model reads.
    Failed !ToolError
  | Output !ToolOutput
  deriving stock (Show)

runTool :: SomeTool -> Value -> IO Ran
runTool tool arguments =
  tryJust synchronous (runEff (runErrorNoCallStack @ShikumiError (runLLM (runErasedOutput tool arguments)))) <&> \case
    Left exception -> Thrown (Text.pack (show exception))
    Right (Left problem) -> Thrown (Text.pack (show problem))
    Right (Right (Left problem)) -> Failed problem
    Right (Right (Right output)) -> Output output
  where
    synchronous exception = case fromException @SomeAsyncException exception of
      Just _ -> Nothing
      Nothing -> Just (exception :: SomeException)

assertNoSecret :: Text -> [RecordEvent] -> IO ()
assertNoSecret token recorded = assertBool "the record holds no credential" (not (Text.unpack token `isInfixOf` show recorded))

encoded :: Value -> Text
encoded = Text.Encoding.decodeUtf8 . LazyByteString.toStrict . Aeson.encode

toolName :: Text -> McpToolName
toolName = either (error . show) id . mkMcpToolName

serverId :: Text -> McpServerId
serverId = either (error . show) id . mkMcpServerId

toolsSchema :: IO Text
toolsSchema = Text.pack <$> makeAbsolute (".." </> "schema" </> "Tools.dhall")

withDhall :: Text -> (FilePath -> IO a) -> IO a
withDhall source action = do
  directory <- getTemporaryDirectory
  (path, handle) <- openTempFile directory "tools.dhall"
  hClose handle
  writeFile path (Text.unpack source)
  result <- action path
  removeFile path
  pure result
