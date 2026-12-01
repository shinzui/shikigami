-- | MCP server bindings (ADR-65; EP-3 M2 of MasterPlan 22; plan 142).
--
-- The operator's tools file holds each server's transport and the tools it
-- approves, each with its approved description, input schema and operation
-- class. A declaration names only a server and a subset of its approved
-- tools; it is offered as the overlay @mcp.<server>@. The binding's revision
-- digests the whole binding, so a changed schema is a new revision, and an
-- acquisition whose discovered tools differ from the approved ones refuses.
--
-- A server is bound either over stdio ('McpBinding', revision @mcp-v1-@) or
-- at a remote HTTP endpoint ('RemoteMcpBinding', revision @mcp-v2-@). A
-- remote binding names its credentials only by reference; neither the
-- references nor their values enter its revision.
module Shikigami.Capability.Mcp
  ( McpServerId,
    mkMcpServerId,
    mcpServerIdText,
    McpToolName,
    mkMcpToolName,
    mcpToolNameText,
    McpToolRequest (..),
    McpArgument (..),
    ApprovedMcpTool (..),
    McpBinding (..),
    mcpCapabilityId,
    mcpBindingRevisionInput,
    approvedSchema,
    DiscoveredMcpTool (..),
    McpBindingMismatch (..),
    renderMcpBindingMismatch,
    verifyDiscoveredTools,
    DiscoveryStatus (..),
    discoveryStatus,

    -- * Remote bindings
    RemoteMcpProfile (..),
    RemoteMcpLimits (..),
    defaultRemoteMcpLimits,
    CredentialHeader (..),
    RemoteMcpCredentials (..),
    ApprovedRemoteMcpTool (..),
    RemoteMcpBinding (..),
    validateRemoteMcpBinding,
    remoteMcpBindingRevisionInput,
    remoteMcpBindingRevision,
    approvedRemoteSchema,
    approvedRemoteOutputSchema,
    OfferedRemoteTool (..),
    verifyOfferedRemoteTools,
    remoteDiscoveryStatus,
    McpServerBinding (..),
    mcpServerBindingId,
    mcpServerBindingRevision,
    mcpServerBindingToolNames,
  )
where

import Data.Aeson (FromJSON (..), ToJSON (..), Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Char (isAlphaNum, isAsciiLower, isAsciiUpper, isDigit)
import Data.List (find, nub, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Dhall (FromDhall (..))
import Dhall qualified
import GHC.Generics (Generic)
import Network.URI (URI (..), URIAuth (..), parseAbsoluteURI)
import Numeric.Natural (Natural)
import Shikigami.Capability.Overlay (CapabilityId, CapabilityOperationClass (..), CapabilityRevision, mkCapabilityId, mkCapabilityRevision)
import Shikigami.Decision.Contract (versionedDigest)

-- | @[a-z][a-z0-9-]{0,31}@, the suffix of @mcp.<server>@.
newtype McpServerId = McpServerId Text
  deriving stock (Eq, Ord, Show)

mkMcpServerId :: Text -> Either Text McpServerId
mkMcpServerId value = case Text.uncons value of
  Just (first', rest) | isAsciiLower first', Text.length value <= 32, Text.all (\c -> isAsciiLower c || isDigit c || c == '-') rest -> Right (McpServerId value)
  _ -> Left ("MCP server id \"" <> value <> "\" must match [a-z][a-z0-9-]{0,31}")

mcpServerIdText :: McpServerId -> Text
mcpServerIdText (McpServerId value) = value

-- | The server's own tool name: @[A-Za-z0-9_.-]{1,64}@.
newtype McpToolName = McpToolName Text
  deriving stock (Eq, Ord, Show)

mkMcpToolName :: Text -> Either Text McpToolName
mkMcpToolName value
  | not (Text.null value) && Text.length value <= 64 && Text.all (\c -> (isAlphaNum c && c < '\x80') || c `elem` ['_', '.', '-']) value = Right (McpToolName value)
  | otherwise = Left ("MCP tool name \"" <> value <> "\" must match [A-Za-z0-9_.-]{1,64}")

mcpToolNameText :: McpToolName -> Text
mcpToolNameText (McpToolName value) = value

-- | What a declaration asks for: approved tools of one cataloged server.
data McpToolRequest = McpToolRequest
  { server :: !McpServerId,
    tools :: !(NonEmpty McpToolName)
  }
  deriving stock (Eq, Ord, Show, Generic)

-- | A server argument: literal, or the run's workspace path, substituted only
-- at acquisition so the revision does not depend on any one run.
data McpArgument
  = LiteralArgument !Text
  | WorkspaceRootArgument
  deriving stock (Eq, Ord, Show, Generic)

data ApprovedMcpTool = ApprovedMcpTool
  { remoteName :: !McpToolName,
    description :: !Text,
    -- | The approved input schema, as JSON text.
    inputSchema :: !Text,
    operationClass :: !CapabilityOperationClass
  }
  deriving stock (Eq, Show, Generic)

data McpBinding = McpBinding
  { server :: !McpServerId,
    -- | The absolute path of the server executable (stdio transport).
    command :: !Text,
    arguments :: ![McpArgument],
    -- | Environment variable names passed through by name; values are never stored.
    environment :: ![Text],
    tools :: ![ApprovedMcpTool]
  }
  deriving stock (Eq, Show, Generic)

mcpCapabilityId :: McpServerId -> CapabilityId
mcpCapabilityId server = either (error . show) id (mkCapabilityId ("mcp." <> mcpServerIdText server))

-- | What the binding's revision digests: the binding with each schema
-- canonicalized and the tools sorted by name (ADR-65).
mcpBindingRevisionInput :: McpBinding -> Value
mcpBindingRevisionInput McpBinding {server, command, arguments, environment, tools} =
  object
    [ "server" .= mcpServerIdText server,
      "command" .= command,
      "arguments" .= (renderArgument <$> arguments),
      "environment" .= environment,
      "tools" .= [object ["remoteName" .= mcpToolNameText tool.remoteName, "description" .= tool.description, "inputSchema" .= approvedSchema tool, "operationClass" .= tool.operationClass] | tool <- sortOn (.remoteName) tools]
    ]
  where
    renderArgument = \case
      LiteralArgument value -> object ["literal" .= value]
      WorkspaceRootArgument -> object ["workspaceRoot" .= True]

-- | The approved schema as JSON, or the empty object when the text is not JSON.
approvedSchema :: ApprovedMcpTool -> Value
approvedSchema tool = maybe (object []) id (Aeson.decodeStrict (Text.Encoding.encodeUtf8 tool.inputSchema))

data DiscoveredMcpTool = DiscoveredMcpTool
  { name :: !Text,
    inputSchema :: !Value
  }
  deriving stock (Eq, Show)

data McpBindingMismatch
  = ApprovedToolMissing !McpToolName
  | ApprovedSchemaChanged !McpToolName
  | RequestedToolNotApproved !McpToolName
  | -- | The server offers the approved tool under the same name more than once.
    ApprovedToolOfferedTwice !McpToolName
  | ApprovedOutputSchemaChanged !McpToolName
  | -- | The client refused the server's descriptor of an approved tool.
    ApprovedToolRejected !McpToolName !Text
  deriving stock (Eq, Show)

renderMcpBindingMismatch :: McpBindingMismatch -> Text
renderMcpBindingMismatch = \case
  ApprovedToolMissing tool -> "approved tool " <> mcpToolNameText tool <> " is not offered by the server"
  ApprovedSchemaChanged tool -> "approved tool " <> mcpToolNameText tool <> " schema changed"
  RequestedToolNotApproved tool -> "tool " <> mcpToolNameText tool <> " is not approved in the binding"
  ApprovedToolOfferedTwice tool -> "approved tool " <> mcpToolNameText tool <> " is offered more than once"
  ApprovedOutputSchemaChanged tool -> "approved tool " <> mcpToolNameText tool <> " output schema changed"
  ApprovedToolRejected tool reason -> "approved tool " <> mcpToolNameText tool <> " has a descriptor the client refuses: " <> Text.take 200 reason

-- | Every requested tool is approved, offered exactly once, accepted by the
-- client, and offered with exactly the approved input schema. Unapproved
-- tools the server offers are ignored. The second list names tools the
-- client refused, with its reason.
verifyDiscoveredTools :: McpBinding -> NonEmpty McpToolName -> [DiscoveredMcpTool] -> [(Text, Text)] -> Either McpBindingMismatch ()
verifyDiscoveredTools binding requested discovered rejected = mapM_ check requested
  where
    check tool = case find (\approved -> approved.remoteName == tool) binding.tools of
      Nothing -> Left (RequestedToolNotApproved tool)
      Just approved -> case ([offered | offered <- discovered, offered.name == mcpToolNameText tool], lookup (mcpToolNameText tool) rejected) of
        (_, Just reason) -> Left (ApprovedToolRejected tool reason)
        ([], Nothing) -> Left (ApprovedToolMissing tool)
        ([offered], Nothing)
          | offered.inputSchema == approvedSchema approved -> Right ()
          | otherwise -> Left (ApprovedSchemaChanged tool)
        (_, Nothing) -> Left (ApprovedToolOfferedTwice tool)

data DiscoveryStatus = Approved | ApprovedSchemaDiffers | NotApproved
  deriving stock (Eq, Show)

discoveryStatus :: McpBinding -> DiscoveredMcpTool -> DiscoveryStatus
discoveryStatus binding offered = case find (\approved -> mcpToolNameText approved.remoteName == offered.name) binding.tools of
  Nothing -> NotApproved
  Just approved
    | approvedSchema approved == offered.inputSchema -> Approved
    | otherwise -> ApprovedSchemaDiffers

-- ---------------------------------------------------------------------------
-- Remote bindings (plan 142)

-- | How the client picks a protocol era. 'Auto' probes the 2026-07-28
-- revision and falls back to the handshake-era Streamable HTTP transport;
-- the deprecated HTTP+SSE transport is used only when chosen.
data RemoteMcpProfile = Auto | ModernOnly | LegacyStreamableHttp | LegacyHttpSse
  deriving stock (Eq, Ord, Show, Generic, Enum, Bounded)

-- | Finite ceilings for one acquisition and each call.
data RemoteMcpLimits = RemoteMcpLimits
  { connectSeconds :: !Natural,
    requestSeconds :: !Natural,
    maxResponseBytes :: !Natural,
    discoveryPages :: !Natural,
    discoveryTools :: !Natural,
    discoveryBytes :: !Natural,
    discoverySeconds :: !Natural
  }
  deriving stock (Eq, Show, Generic)

defaultRemoteMcpLimits :: RemoteMcpLimits
defaultRemoteMcpLimits =
  RemoteMcpLimits
    { connectSeconds = 30,
      requestSeconds = 60,
      maxResponseBytes = 4 * 1024 * 1024,
      discoveryPages = 10,
      discoveryTools = 512,
      discoveryBytes = 4 * 1024 * 1024,
      discoverySeconds = 60
    }

-- | A header whose value is the environment variable named by @reference@.
data CredentialHeader = CredentialHeader
  { name :: !Text,
    reference :: !Text
  }
  deriving stock (Eq, Show, Generic)

-- | Credential references, resolved from the host environment on every send.
-- Values are never stored, recorded or digested.
data RemoteMcpCredentials = RemoteMcpCredentials
  { -- | Sent as @Authorization: Bearer <value>@.
    bearer :: !(Maybe Text),
    headers :: ![CredentialHeader]
  }
  deriving stock (Eq, Show, Generic)

data ApprovedRemoteMcpTool = ApprovedRemoteMcpTool
  { remoteName :: !McpToolName,
    description :: !Text,
    -- | The approved input schema, as JSON text.
    inputSchema :: !Text,
    -- | The approved output schema, as JSON text, when the server declares one.
    outputSchema :: !(Maybe Text),
    operationClass :: !CapabilityOperationClass
  }
  deriving stock (Eq, Show, Generic)

data RemoteMcpBinding = RemoteMcpBinding
  { server :: !McpServerId,
    -- | The MCP endpoint: @https://@, or @http://@ on a loopback host. It
    -- must not embed credentials.
    endpoint :: !Text,
    profile :: !RemoteMcpProfile,
    credentials :: !RemoteMcpCredentials,
    limits :: !RemoteMcpLimits,
    tools :: ![ApprovedRemoteMcpTool]
  }
  deriving stock (Eq, Show, Generic)

-- | Refuse a binding Shikigami will not connect: a credential-bearing,
-- non-HTTPS or malformed endpoint, out-of-range limits, a malformed
-- credential reference, duplicate or non-observation tools, or a schema
-- that is not JSON.
validateRemoteMcpBinding :: RemoteMcpBinding -> Either Text ()
validateRemoteMcpBinding RemoteMcpBinding {server, endpoint, credentials, limits, tools} = do
  let label = "the remote MCP server " <> mcpServerIdText server
  uri <- maybe (Left (label <> " endpoint is not an absolute URL")) Right (parseAbsoluteURI (Text.unpack endpoint))
  authority' <- maybe (Left (label <> " endpoint has no host")) Right uri.uriAuthority
  unless' (null authority'.uriUserInfo) (label <> " endpoint must not embed credentials")
  unless' (null uri.uriFragment) (label <> " endpoint must not have a fragment")
  case uri.uriScheme of
    "https:" -> Right ()
    "http:" | loopback authority'.uriRegName -> Right ()
    "http:" -> Left (label <> " endpoint must use https (plain http only on a loopback host)")
    _ -> Left (label <> " endpoint must use https")
  within "connectSeconds" limits.connectSeconds 120
  within "requestSeconds" limits.requestSeconds 600
  within "maxResponseBytes" limits.maxResponseBytes (16 * 1024 * 1024)
  within "discoveryPages" limits.discoveryPages 32
  within "discoveryTools" limits.discoveryTools 4096
  within "discoveryBytes" limits.discoveryBytes (16 * 1024 * 1024)
  within "discoverySeconds" limits.discoverySeconds 300
  mapM_ reference (maybe [] pure credentials.bearer <> ((.reference) <$> credentials.headers))
  let names = (.remoteName) <$> tools
  unless' (length (nub names) == length names) (label <> " approves a tool twice")
  mapM_ tool tools
  where
    unless' ok problem = if ok then Right () else Left problem
    loopback host = host `elem` ["localhost", "127.0.0.1", "[::1]"]
    within field value ceiling'
      | value >= 1 && value <= ceiling' = Right ()
      | otherwise = Left ("the remote MCP server " <> mcpServerIdText server <> " limit " <> field <> " must be between 1 and " <> Text.pack (show ceiling'))
    reference name = case Text.uncons name of
      Just (first', rest)
        | (isAsciiUpper first' || isAsciiLower first' || first' == '_') && Text.all (\c -> isAsciiUpper c || isAsciiLower c || isDigit c || c == '_') rest -> Right ()
      _ -> Left ("the credential reference \"" <> name <> "\" of " <> mcpServerIdText server <> " must be an environment variable name")
    tool approved = do
      let named = mcpToolNameText approved.remoteName
      unless' (approved.operationClass == Observation) ("remote MCP tool " <> named <> " must be an Observation; remote mutations are not supported")
      unless' (isObject (decodeText approved.inputSchema)) ("remote MCP tool " <> named <> " inputSchema is not a JSON object")
      case approved.outputSchema of
        Nothing -> Right ()
        Just output -> unless' (decodeText output /= Nothing) ("remote MCP tool " <> named <> " outputSchema is not JSON")
    isObject = \case
      Just (Aeson.Object _) -> True
      _ -> False

decodeText :: Text -> Maybe Value
decodeText = Aeson.decodeStrict . Text.Encoding.encodeUtf8

-- | The approved input schema as JSON, or the empty object when the text is not JSON.
approvedRemoteSchema :: ApprovedRemoteMcpTool -> Value
approvedRemoteSchema tool = maybe (object []) id (decodeText tool.inputSchema)

approvedRemoteOutputSchema :: ApprovedRemoteMcpTool -> Maybe Value
approvedRemoteOutputSchema tool = tool.outputSchema >>= decodeText

-- | What a remote binding's revision digests: the server, endpoint, profile,
-- limits and approved tool contracts, never the credentials.
remoteMcpBindingRevisionInput :: RemoteMcpBinding -> Value
remoteMcpBindingRevisionInput RemoteMcpBinding {server, endpoint, profile, limits, tools} =
  object
    [ "server" .= mcpServerIdText server,
      "transport" .= ("http" :: Text),
      "endpoint" .= endpoint,
      "profile" .= Text.pack (show profile),
      "limits"
        .= object
          [ "connectSeconds" .= limits.connectSeconds,
            "requestSeconds" .= limits.requestSeconds,
            "maxResponseBytes" .= limits.maxResponseBytes,
            "discoveryPages" .= limits.discoveryPages,
            "discoveryTools" .= limits.discoveryTools,
            "discoveryBytes" .= limits.discoveryBytes,
            "discoverySeconds" .= limits.discoverySeconds
          ],
      "tools"
        .= [ object
               [ "remoteName" .= mcpToolNameText tool.remoteName,
                 "description" .= tool.description,
                 "inputSchema" .= approvedRemoteSchema tool,
                 "outputSchema" .= approvedRemoteOutputSchema tool,
                 "operationClass" .= tool.operationClass
               ]
           | tool <- sortOn (.remoteName) tools
           ]
    ]

-- | @mcp-v2-@ and the digest of the binding's public contract.
remoteMcpBindingRevision :: RemoteMcpBinding -> CapabilityRevision
remoteMcpBindingRevision binding = either (error . show) id (mkCapabilityRevision ("mcp-v2-" <> Text.replace ":" "-" (versionedDigest "shikigami.mcp-remote-binding/1" (remoteMcpBindingRevisionInput binding))))

-- | A descriptor a remote server offered, reduced to what the binding pins.
data OfferedRemoteTool = OfferedRemoteTool
  { name :: !Text,
    inputSchema :: !Value,
    outputSchema :: !(Maybe Value)
  }
  deriving stock (Eq, Show)

-- | Every requested tool is approved and offered exactly once with exactly
-- the approved input and output schemas, and the client accepted its
-- descriptor. Unapproved tools the server offers are ignored.
verifyOfferedRemoteTools :: RemoteMcpBinding -> NonEmpty McpToolName -> [OfferedRemoteTool] -> [(Text, Text)] -> Either McpBindingMismatch ()
verifyOfferedRemoteTools binding requested offered rejected = mapM_ check requested
  where
    check tool = case find (\approved -> approved.remoteName == tool) binding.tools of
      Nothing -> Left (RequestedToolNotApproved tool)
      Just approved -> case ([candidate | candidate <- offered, candidate.name == mcpToolNameText tool], lookup (mcpToolNameText tool) rejected) of
        (_, Just reason) -> Left (ApprovedToolRejected tool reason)
        ([], Nothing) -> Left (ApprovedToolMissing tool)
        ([single], Nothing)
          | single.inputSchema /= approvedRemoteSchema approved -> Left (ApprovedSchemaChanged tool)
          | single.outputSchema /= approvedRemoteOutputSchema approved -> Left (ApprovedOutputSchemaChanged tool)
          | otherwise -> Right ()
        (_, Nothing) -> Left (ApprovedToolOfferedTwice tool)

remoteDiscoveryStatus :: RemoteMcpBinding -> OfferedRemoteTool -> DiscoveryStatus
remoteDiscoveryStatus binding offered = case find (\approved -> mcpToolNameText approved.remoteName == offered.name) binding.tools of
  Nothing -> NotApproved
  Just approved
    | approvedRemoteSchema approved == offered.inputSchema && approvedRemoteOutputSchema approved == offered.outputSchema -> Approved
    | otherwise -> ApprovedSchemaDiffers

-- | One cataloged server, bound over either transport.
data McpServerBinding
  = StdioServer !McpBinding
  | RemoteServer !RemoteMcpBinding
  deriving stock (Eq, Show)

mcpServerBindingId :: McpServerBinding -> McpServerId
mcpServerBindingId = \case
  StdioServer binding -> binding.server
  RemoteServer binding -> binding.server

-- | The remote revision; a stdio binding's revision lives with its host
-- ("Shikigami.Capability.Mcp.Local").
mcpServerBindingRevision :: McpServerBinding -> Maybe CapabilityRevision
mcpServerBindingRevision = \case
  StdioServer _ -> Nothing
  RemoteServer binding -> Just (remoteMcpBindingRevision binding)

mcpServerBindingToolNames :: McpServerBinding -> [McpToolName]
mcpServerBindingToolNames = \case
  StdioServer binding -> (.remoteName) <$> binding.tools
  RemoteServer binding -> (.remoteName) <$> binding.tools

checked :: (b -> Either Text a) -> Dhall.Decoder b -> Dhall.Decoder a
checked parse Dhall.Decoder {extract = readBase, expected} =
  Dhall.Decoder
    { extract = \expression -> case Dhall.toMonadic (readBase expression) of
        Left problem -> Dhall.fromMonadic (Left problem)
        Right value -> either Dhall.extractError pure (parse value),
      expected
    }

instance FromDhall McpServerId where autoWith _ = checked mkMcpServerId Dhall.strictText

instance FromDhall McpToolName where autoWith _ = checked mkMcpToolName Dhall.strictText

instance FromDhall McpArgument

instance FromDhall ApprovedMcpTool

instance FromDhall McpBinding

instance FromDhall RemoteMcpProfile

instance FromDhall RemoteMcpLimits

instance FromDhall CredentialHeader

instance FromDhall RemoteMcpCredentials

instance FromDhall ApprovedRemoteMcpTool

instance FromDhall RemoteMcpBinding

data McpToolRequestDhall = McpToolRequestDhall {server :: !McpServerId, tools :: ![McpToolName]}
  deriving stock (Generic)

instance FromDhall McpToolRequestDhall

instance FromDhall McpToolRequest where
  autoWith options = checked fromDhallForm (autoWith options)
    where
      fromDhallForm McpToolRequestDhall {server, tools} = case tools of
        first' : rest -> Right McpToolRequest {server, tools = first' :| rest}
        [] -> Left ("the MCP request for " <> mcpServerIdText server <> " names no tool")

instance ToJSON McpServerId where toJSON = toJSON . mcpServerIdText

instance FromJSON McpServerId where parseJSON = Aeson.withText "McpServerId" (either (fail . Text.unpack) pure . mkMcpServerId)

instance ToJSON McpToolName where toJSON = toJSON . mcpToolNameText

instance FromJSON McpToolName where parseJSON = Aeson.withText "McpToolName" (either (fail . Text.unpack) pure . mkMcpToolName)

instance ToJSON McpToolRequest

instance FromJSON McpToolRequest
