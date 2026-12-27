-- | Declared CLI tools (EP-3 of MasterPlan 22): the pure pattern and ceiling
-- rules, the declaration's codecs, and the host runner driven with ordinary
-- executables.
module Shikigami.DeclaredToolsSpec (tests) where

import Data.Aeson (Value (..), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as Bytes
import Data.ByteString.Lazy qualified as LazyByteString
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Shikigami.Agent.Decl (AgentDecl (..), requestedOverlays)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Loader (loadAgent)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Capability.Catalog (ExecutionMode (Durable))
import Shikigami.Capability.Declared
import Shikigami.Capability.Declared.Catalog
import Shikigami.Capability.Declared.Gate
import Shikigami.Capability.Declared.Local
import Shikigami.Capability.Mcp
import Shikigami.Capability.Mcp.Local (mcpBindingRevision)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), CapabilityOperationClass (..), capabilityIdText)
import Shikigami.Capability.Provider (CapabilityRun (..), CapabilityScope (..))
import Shikigami.Execution.Coordinate (executionIdentity)
import Shikigami.Execution.Identity (parseOperationId)
import Shikigami.Execution.ResultPage qualified as Page
import Shikigami.Record (memoryRecord, unspecifiedTier)
import Shikigami.Trust.LocalOperator.Approvals (resolveProgram)
import Shikigami.Workspace.Local.Launcher (hostProcessLauncher)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "declared tools"
    [ testCase "pages reproduce retained UTF-8, including escaped text, without repairing lost suffixes" do
        let raw = Text.replicate 4093 "x" <> Text.replicate 1500 "雪\n\"" <> "TAIL"
            capture = Page.capture (Text.Encoding.encodeUtf8 raw) (Just 13)
            retained = Page.retain (executionIdentity "execution:test") (either (error . show) id (parseOperationId "operation:test")) Page.Stdout capture
            collect :: Page.Page -> IO Text
            collect page = do
              assertBool "truncated forever" (not page.complete)
              case page.next of
                Nothing -> pure page.text
                Just cursor -> do
                  Just next <- pure (Page.resume cursor retained)
                  next.start @?= page.end
                  (page.text <>) <$> collect next
        Just first <- pure (Page.page 4096 retained 0)
        first.end @?= 4093
        collect first >>= (@?= raw)
        let cut = Bytes.pack [97, 0xe9, 0x9b]
        (Page.capture cut (Just 1)).encoding @?= Page.CutCharacter
        (Page.capture cut (Just 0)).encoding @?= Page.InvalidEncoding
        (Page.capture (Bytes.pack [255]) (Just 1)).encoding @?= Page.InvalidEncoding
        let large = Page.capture (Text.Encoding.encodeUtf8 (Text.replicate 200000 "雪\n")) (Just 2)
            (out, err) = Page.fitCapturePair large large
        assertBool "escaped streams leave room for the receipt" (LazyByteString.length (Aeson.encode (out, err)) < 1048576)
        out.droppedBytes @?= Just (2 + fromIntegral (large.capturedBytes - Bytes.length (Text.Encoding.encodeUtf8 out.body)))
        assertBool "retention limit is permanent loss" (out.droppedBytes > Just 2)
        Page.prefix 4096 (Text.replicate 4094 "a") @?= Text.replicate 4094 "a",
      testCase "a pattern admits its prefix and the trailing words it allows" do
        matchesPattern (pat ["registry", "show"] AnyTrailing) ["registry", "show", "shinzui/keiro"] @?= True
        matchesPattern (pat ["docket", "status"] NoTrailing) ["docket", "status"] @?= True
        matchesPattern (pat ["docket", "status"] NoTrailing) ["docket", "status", "--all"] @?= False
        matchesPattern (pat ["path"] (AtMostTrailing 1)) ["path", "a", "b"] @?= False
        matchesPattern (pat ["registry", "show"] AnyTrailing) ["registry", "list"] @?= False,
      testCase "a narrower pattern lies within a wider one, never the reverse" do
        patternWithin (pat ["registry", "show"] AnyTrailing) (pat ["registry"] AnyTrailing) @?= True
        patternWithin (pat ["registry"] AnyTrailing) (pat ["registry", "show"] AnyTrailing) @?= False
        patternWithin (pat ["path", "x"] NoTrailing) (pat ["path"] (AtMostTrailing 1)) @?= True
        patternWithin (pat ["path"] AnyTrailing) (pat ["path"] (AtMostTrailing 3)) @?= False,
      testCase "an argument vector outside every declared pattern is refused" do
        decideCliArguments mori ["registry", "show", "shinzui/keiro"] @?= Right ()
        either (Left . renderCliRefusal) Right (decideCliArguments mori ["registry", "list"]) @?= Left "arguments outside declared patterns for mori",
      testCase "the operator ceiling bounds a tool of its name and leaves the others alone" do
        checkDeclaredTools emptyToolCatalog [mori, mina] @?= Right ()
        checkDeclaredTools (catalogWith (ceiling' ["path"] Observation)) [mori, mina] @?= Left (PatternOutsideCeiling (name' "mori") (pat ["registry", "show"] AnyTrailing))
        checkDeclaredTools (catalogWith (bound (OnPath (exe "mori")) [pat ["registry"] AnyTrailing, pat ["path"] AnyTrailing] Observation)) [mori] @?= Right ()
        checkDeclaredTools (catalogWith (bound (OnPath (exe "other")) [pat ["registry"] AnyTrailing, pat ["path"] AnyTrailing] Observation)) [mori] @?= Left (ExecutableDiffersFromCeiling (name' "mori"))
        checkDeclaredTools (catalogWith (ceiling' ["registry"] Observation)) [tool "mori" (OnPath (exe "mori")) (pat ["registry", "show"] AnyTrailing :| []) IdempotentMutation Nothing] @?= Left (OperationClassAboveCeiling (name' "mori") IdempotentMutation Observation)
        checkDeclaredTools emptyToolCatalog [mori, mori] @?= Left (DuplicateToolDeclaration (name' "mori")),
      testCase "checked words refuse what a declaration may not say" do
        either (const True) (const False) (mkToolName "Mori") @?= True
        either (const True) (const False) (mkExecutableName "bin/mori") @?= True
        either (const True) (const False) (mkArgumentWord "a\nb") @?= True
        either (const True) (const False) (mkCallTimeout 601) @?= True,
      testCase "repo-inventory decodes, requests cli.mori and cli.mina, and keeps its tools in the journal" do
        loaded <- loadAgent "../agents/repo-inventory.dhall"
        decl <- either (assertFailure . show) pure loaded
        (.name) <$> cliTools decl.tools @?= [name' "mori", name' "mina"]
        capabilityIdText <$> requestedOverlays decl @?= ["cli.mori", "cli.mina", "mcp.git"]
        (mcpServerIdText . (.server)) <$> mcpRequests decl.tools @?= ["git"]
        Aeson.decode (Aeson.encode decl) @?= Just decl,
      testCase "a declaration without tools keeps its journal bytes" do
        loaded <- loadAgent "../agents/local-maintainer.dhall"
        decl <- either (assertFailure . show) pure loaded
        case Aeson.toJSON decl of
          Object fields -> KeyMap.member "tools" fields @?= False
          _ -> assertFailure "not an object",
      testCase "the revision changes with a pattern and the located executable" do
        Just echo <- resolveProgram "/bin/echo"
        Just cat <- resolveProgram "/bin/cat"
        let revision tool program = (cliToolDescriptor tool program).revision
        assertBool "pattern" (revision mori echo /= revision (tool "mori" (OnPath (exe "mori")) (pat ["path"] AnyTrailing :| []) Observation Nothing) echo)
        assertBool "executable" (revision mori echo /= revision mori cat)
        revision mori echo @?= revision mori echo,
      testCase "the runner runs an admitted call with no shell and records both decisions" do
        (record, events) <- memoryRecord
        let echoTool = tool "mori" (atPath "/bin/echo") (pat ["registry", "show"] AnyTrailing :| []) Observation Nothing
        Right [located] <- locateCliTools [echoTool]
        let host = CliToolHost {record, tier = unspecifiedTier, agent = agentName, root = "/tmp", launcher = hostProcessLauncher, host = "skill"}
        admitted <- runCliTool host scope located ["registry", "show", "$HOME;", "x"]
        refused <- runCliTool host scope located ["registry", "list"]
        case admitted of
          Right (Object fields) -> KeyMap.lookup "stdout" fields @?= Just (String "registry show $HOME; x\n")
          other -> assertFailure (show other)
        refused @?= Left "arguments outside declared patterns for mori"
        recorded <- events
        length recorded @?= 2,
      testCase "the runner ends a call at its deadline and bounds its output" do
        (record, _) <- memoryRecord
        let host = CliToolHost {record, tier = unspecifiedTier, agent = agentName, root = "/tmp", launcher = hostProcessLauncher, host = "skill"}
            limited = CallLimits {timeoutSeconds = either (error . show) id (mkCallTimeout 1), outputBytes = either (error . show) id (mkCallOutputLimit 1024)}
        Right [sleeper] <- locateCliTools [tool "sleep" (atPath "/bin/sleep") (pat [] AnyTrailing :| []) Observation (Just limited)]
        Right [yes] <- locateCliTools [tool "yes" (atPath "/usr/bin/yes") (pat [] AnyTrailing :| []) Observation (Just limited)]
        slept <- runCliTool host scope sleeper ["30"]
        case slept of
          Right (Object fields) -> KeyMap.lookup "timedOut" fields @?= Just (Bool True)
          other -> assertFailure (show other)
        flooded <- runCliTool host scope yes []
        case flooded of
          Right (Object fields) -> KeyMap.lookup "truncated" fields @?= Just (Bool True)
          other -> assertFailure (show other),
      testCase "discovered MCP tools must match the approved ones; extra tools are ignored" do
        let requested = mcpName "git_status" :| [mcpName "git_log"]
            offered = [DiscoveredMcpTool "git_status" statusSchema, DiscoveredMcpTool "git_log" logSchema, DiscoveredMcpTool "git_commit" statusSchema]
        verifyDiscoveredTools gitBinding requested offered [] @?= Right ()
        verifyDiscoveredTools gitBinding requested (take 1 offered) [] @?= Left (ApprovedToolMissing (mcpName "git_log"))
        verifyDiscoveredTools gitBinding requested [DiscoveredMcpTool "git_status" logSchema, DiscoveredMcpTool "git_log" logSchema] [] @?= Left (ApprovedSchemaChanged (mcpName "git_status"))
        verifyDiscoveredTools gitBinding requested (offered <> take 1 offered) [] @?= Left (ApprovedToolOfferedTwice (mcpName "git_status"))
        verifyDiscoveredTools gitBinding requested (drop 1 offered) [("git_status", "inputSchema must have type object")] @?= Left (ApprovedToolRejected (mcpName "git_status") "inputSchema must have type object")
        verifyDiscoveredTools gitBinding (mcpName "git_commit" :| []) offered [] @?= Left (RequestedToolNotApproved (mcpName "git_commit"))
        discoveryStatus gitBinding (DiscoveredMcpTool "git_commit" statusSchema) @?= NotApproved,
      testCase "an MCP request needs its server bound and its tools approved" do
        let catalog = ToolCatalog {cli = [], mcp = [gitBinding], remoteMcp = []}
            request tools = McpToolRequest {server = mcpServer "git", tools}
        fmap (fmap snd) (checkMcpRequests catalog [request (mcpName "git_status" :| [])]) @?= Right [request (mcpName "git_status" :| [])]
        fmap (const ()) (checkMcpRequests catalog [request (mcpName "git_commit" :| [])]) @?= Left (McpToolNotApproved (mcpServer "git") (mcpName "git_commit"))
        fmap (const ()) (checkMcpRequests emptyToolCatalog [request (mcpName "git_status" :| [])]) @?= Left (UncataloguedMcpServer (mcpServer "git")),
      testCase "the binding's revision changes with an approved schema" do
        let changed = McpBinding {server = mcpServer "git", command = "/bin/false", arguments = [LiteralArgument "--repository", WorkspaceRootArgument], environment = [], tools = [approved "git_status" logSchema, approved "git_log" logSchema]}
        assertBool "schema" (mcpBindingRevision gitBinding /= mcpBindingRevision changed)
        mcpBindingRevision gitBinding @?= mcpBindingRevision gitBinding,
      testCase "the gate parses one plain command and refuses everything a shell would combine or expand" do
        parseSimpleCommand "mori registry show 'shinzui/keiro'" @?= Right ["mori", "registry", "show", "shinzui/keiro"]
        parseSimpleCommand "mina docket \"status\"" @?= Right ["mina", "docket", "status"]
        parseSimpleCommand "mori registry show x | sh" @?= Left CompoundCommand
        parseSimpleCommand "mori registry show x; gh pr list" @?= Left CompoundCommand
        parseSimpleCommand "mori path > out" @?= Left Redirection
        parseSimpleCommand "mori path $(gh auth token)" @?= Left Expansion
        parseSimpleCommand "mori path `id`" @?= Left Substitution
        parseSimpleCommand "mori path \"$HOME\"" @?= Left Expansion
        parseSimpleCommand "mori path 'open" @?= Left UnterminatedQuote
        parseSimpleCommand "   " @?= Left EmptyCommand,
      testCase "the gate admits exactly the declared tools" do
        let gated = GatedTools {cli = [mori], mcp = [McpToolRequest {server = mcpServer "git", tools = mcpName "git_status" :| []}]}
        decideGatedCall gated (ShellCall "mori registry show shinzui/keiro") @?= Right "cli.mori"
        decideGatedCall gated (ShellCall "mori registry list") @?= Left (ArgumentsOutsidePatterns "mori")
        decideGatedCall gated (ShellCall "gh pr list") @?= Left (UndeclaredExecutable "gh")
        decideGatedCall gated (NamedToolCall "mcp__git__git_status") @?= Right "mcp.git"
        decideGatedCall gated (NamedToolCall "mcp__git__git_commit") @?= Left (UndeclaredTool "mcp__git__git_commit")
        decideGatedCall gated (NamedToolCall "Write") @?= Left (UndeclaredTool "Write"),
      testCase "Claude Code is configured with the gate hook and only the requested servers; Codex with enabled tools" do
        Aeson.encode (claudeHookSettings "'gate' t.json") @?= "{\"hooks\":{\"PreToolUse\":[{\"hooks\":[{\"command\":\"'gate' t.json\",\"type\":\"command\"}],\"matcher\":\"Bash|mcp__.*\"}]}}"
        Aeson.encode (claudeMcpConfig "/w" [("SECRET", "x")] [gitBinding]) @?= "{\"mcpServers\":{\"git\":{\"args\":[\"--repository\",\"/w\"],\"command\":\"/bin/false\",\"env\":{}}}}"
        codexMcpArguments "/w" [(gitBinding, McpToolRequest {server = mcpServer "git", tools = mcpName "git_status" :| []})]
          @?= ["-c", "mcp_servers.git.command=\"/bin/false\"", "-c", "mcp_servers.git.args=[\"--repository\",\"/w\"]", "-c", "mcp_servers.git.enabled_tools=[\"git_status\"]"]
    ]
  where
    scope = CapabilityScope {runId = OneOffRun "declared-tools-test", principal = declarationCoordinate "principal_test", mode = Durable}
    agentName = either (error . show) id (mkAgentName "repo-inventory")

atPath :: Text -> ExecutableRef
atPath = either (error . show) id . mkAtPath

pat :: [Text] -> Trailing -> ArgumentPattern
pat prefix trailing = ArgumentPattern {prefix = word <$> prefix, trailing}
  where
    word = either (error . show) id . mkArgumentWord

name' :: Text -> ToolName
name' = either (error . show) id . mkToolName

exe :: Text -> ExecutableName
exe = either (error . show) id . mkExecutableName

tool :: Text -> ExecutableRef -> NonEmpty ArgumentPattern -> CapabilityOperationClass -> Maybe CallLimits -> CliToolDecl
tool named executable allow operationClass limits = CliToolDecl {name = name' named, executable, allow, workingDirectory = WorkspaceRoot, operationClass, limits}

mori :: CliToolDecl
mori = tool "mori" (OnPath (exe "mori")) (pat ["registry", "show"] AnyTrailing :| [pat ["path"] AnyTrailing]) Observation Nothing

mina :: CliToolDecl
mina = tool "mina" (OnPath (exe "mina")) (pat ["docket", "status"] NoTrailing :| []) Observation Nothing

bound :: ExecutableRef -> [ArgumentPattern] -> CapabilityOperationClass -> CliToolCeiling
bound executable allow maximumOperationClass = CliToolCeiling {name = name' "mori", executable, allow, maximumOperationClass}

ceiling' :: [Text] -> CapabilityOperationClass -> CliToolCeiling
ceiling' prefix = bound (OnPath (exe "mori")) [pat prefix AnyTrailing]

catalogWith :: CliToolCeiling -> ToolCatalog
catalogWith limit = ToolCatalog {cli = [limit], mcp = [], remoteMcp = []}

mcpName :: Text -> McpToolName
mcpName = either (error . show) id . mkMcpToolName

mcpServer :: Text -> McpServerId
mcpServer = either (error . show) id . mkMcpServerId

statusSchema :: Value
statusSchema = Aeson.object ["type" .= ("object" :: Text), "title" .= ("statusArguments" :: Text)]

logSchema :: Value
logSchema = Aeson.object ["type" .= ("object" :: Text), "title" .= ("logArguments" :: Text)]

approved :: Text -> Value -> ApprovedMcpTool
approved remote schema = ApprovedMcpTool {remoteName = mcpName remote, description = remote, inputSchema = Text.Encoding.decodeUtf8 (LazyByteString.toStrict (Aeson.encode schema)), operationClass = Observation}

gitBinding :: McpBinding
gitBinding = McpBinding {server = mcpServer "git", command = "/bin/false", arguments = [LiteralArgument "--repository", WorkspaceRootArgument], environment = [], tools = [approved "git_status" statusSchema, approved "git_log" logSchema]}
