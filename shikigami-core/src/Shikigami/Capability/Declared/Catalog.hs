-- | The operator's tools file (EP-3 of MasterPlan 22).
--
-- A declared CLI tool needs no entry here: the operator's one-time grant of
-- the declaration is its authority (ADR 0124). The file holds optional
-- ceilings; when one names a declared tool, the declaration must fit under it
-- (the same executable, every pattern inside a ceiling pattern, and an
-- operation class no higher). MCP server bindings join this file in EP-3 M2;
-- remote (HTTP) bindings in plan 142, under @remoteMcp@. A file written
-- before @remoteMcp@ existed still loads.
module Shikigami.Capability.Declared.Catalog
  ( CliToolCeiling (..),
    ToolCatalog (..),
    emptyToolCatalog,
    defaultToolCatalogPath,
    loadToolCatalog,
    loadToolCatalogPinned,
    ToolResolutionError (..),
    renderToolResolutionError,
    checkDeclaredTools,
    checkMcpRequests,
    stdioMcpOnly,
  )
where

import Data.Foldable (traverse_)
import Data.List (find, nub)
import Data.Text (Text)
import Data.Text qualified as Text
import Dhall (FromDhall)
import Dhall qualified
import GHC.Generics (Generic)
import Shikigami.Capability.Declared
import Shikigami.Capability.Mcp
import Shikigami.Capability.Overlay (CapabilityOperationClass)
import Shikigami.Schema.Load (Loaded (..), RemoteFetch, Resolved (..), decodeResolved, dhallFetch, renderSchemaLoadError, resolveDeclaration)
import System.Directory (XdgDirectory (XdgConfig), doesFileExist, getXdgDirectory)
import System.FilePath ((</>))

data CliToolCeiling = CliToolCeiling
  { name :: !ToolName,
    executable :: !ExecutableRef,
    allow :: ![ArgumentPattern],
    maximumOperationClass :: !CapabilityOperationClass
  }
  deriving stock (Eq, Show, Generic)

instance FromDhall CliToolCeiling

data ToolCatalog = ToolCatalog
  { cli :: ![CliToolCeiling],
    -- | MCP server bindings over stdio (ADR-65).
    mcp :: ![McpBinding],
    -- | MCP server bindings at remote HTTP endpoints (plan 142).
    remoteMcp :: ![RemoteMcpBinding]
  }
  deriving stock (Eq, Show, Generic)

instance FromDhall ToolCatalog

-- | The tools file before remote bindings.
data ToolCatalogV1 = ToolCatalogV1
  { cli :: ![CliToolCeiling],
    mcp :: ![McpBinding]
  }
  deriving stock (Generic)

instance FromDhall ToolCatalogV1

emptyToolCatalog :: ToolCatalog
emptyToolCatalog = ToolCatalog {cli = [], mcp = [], remoteMcp = []}

-- | @$XDG_CONFIG_HOME/shikigami/tools.dhall@.
defaultToolCatalogPath :: IO FilePath
defaultToolCatalogPath = (</> "tools.dhall") <$> getXdgDirectory XdgConfig "shikigami"

-- | A missing file is the empty catalog. A file of the shape before
-- @remoteMcp@ loads with no remote bindings. Every remote binding is
-- validated and server names are unique across both transports.
loadToolCatalog :: FilePath -> IO (Either Text ToolCatalog)
loadToolCatalog path = fmap (.value) <$> loadToolCatalogPinned dhallFetch path

-- | 'loadToolCatalog' with the fetch for other remote imports, returning the
-- shikigami-schema pins the file named. The file is resolved once and
-- decoded against both shapes.
loadToolCatalogPinned :: RemoteFetch -> FilePath -> IO (Either Text (Loaded ToolCatalog))
loadToolCatalogPinned fetch path = do
  exists <- doesFileExist path
  if not exists
    then pure (Right Loaded {value = emptyToolCatalog, pins = []})
    else do
      resolved <- resolveDeclaration fetch path
      pure case resolved of
        Left problem -> Left (doesNotLoad problem)
        Right declaration -> do
          catalog <- case decodeResolved Dhall.auto declaration of
            Right catalog -> checkedCatalog catalog
            Left problem -> case decodeResolved Dhall.auto declaration of
              Right ToolCatalogV1 {cli, mcp} -> checkedCatalog ToolCatalog {cli, mcp, remoteMcp = []}
              Left _ -> Left (doesNotLoad problem)
          pure Loaded {value = catalog, pins = declaration.pins}
  where
    doesNotLoad problem = "the tools file " <> Text.pack path <> " does not load: " <> renderSchemaLoadError problem
    checkedCatalog catalog = do
      traverse_ validateRemoteMcpBinding catalog.remoteMcp
      let servers = ((.server) <$> catalog.mcp) <> ((.server) <$> catalog.remoteMcp)
      case [server | server <- nub servers, length (filter (== server) servers) > 1] of
        server : _ -> Left ("the tools file " <> Text.pack path <> " binds the MCP server " <> mcpServerIdText server <> " more than once")
        [] -> Right catalog

data ToolResolutionError
  = DuplicateToolDeclaration !ToolName
  | ExecutableNotFound !ToolName !ExecutableRef
  | ExecutableDiffersFromCeiling !ToolName
  | PatternOutsideCeiling !ToolName !ArgumentPattern
  | OperationClassAboveCeiling !ToolName !CapabilityOperationClass !CapabilityOperationClass
  | ToolsUnsupportedForBehavior !Text
  | ToolsUnsupportedForTier !Text
  | ToolCatalogUnavailable !Text
  | UncataloguedMcpServer !McpServerId
  | McpToolNotApproved !McpServerId !McpToolName
  | -- | A remote MCP binding requested by a host that runs only stdio servers.
    RemoteMcpUnsupportedForHost !Text !McpServerId
  deriving stock (Eq, Show)

renderToolResolutionError :: ToolResolutionError -> Text
renderToolResolutionError = \case
  DuplicateToolDeclaration tool -> "the tool " <> toolNameText tool <> " is declared twice"
  ExecutableNotFound tool executable -> "the executable " <> executableRefText executable <> " of " <> toolNameText tool <> " is not found"
  ExecutableDiffersFromCeiling tool -> toolNameText tool <> " names another executable than the operator ceiling"
  PatternOutsideCeiling tool pattern' -> toolNameText tool <> " pattern [" <> renderPattern pattern' <> "] is outside the operator ceiling"
  OperationClassAboveCeiling tool declared bound -> toolNameText tool <> " declares " <> Text.pack (show declared) <> " above the ceiling's " <> Text.pack (show bound)
  ToolsUnsupportedForBehavior behavior -> "declared tools are not supported for " <> behavior <> " agents"
  ToolsUnsupportedForTier tier -> "declared tools need trust.tier=local-operator; this run is " <> tier
  ToolCatalogUnavailable detail -> detail
  UncataloguedMcpServer server -> "no MCP server " <> mcpServerIdText server <> " is bound in the operator's tools file"
  McpToolNotApproved server tool -> "the tools file does not approve " <> mcpToolNameText tool <> " of MCP server " <> mcpServerIdText server
  RemoteMcpUnsupportedForHost host server -> "the MCP server " <> mcpServerIdText server <> " is bound at a remote endpoint, which " <> host <> " does not support; remote MCP tools run only in a Skill"

-- | Each requested MCP tool is approved in its server's binding, over
-- either transport.
checkMcpRequests :: ToolCatalog -> [McpToolRequest] -> Either ToolResolutionError [(McpServerBinding, McpToolRequest)]
checkMcpRequests ToolCatalog {mcp, remoteMcp} = traverse \request -> case find (\binding -> mcpServerBindingId binding == request.server) bindings of
  Nothing -> Left (UncataloguedMcpServer request.server)
  Just binding -> case [tool | tool <- foldr (:) [] request.tools, tool `notElem` mcpServerBindingToolNames binding] of
    tool : _ -> Left (McpToolNotApproved request.server tool)
    [] -> Right (binding, request)
  where
    bindings = (StdioServer <$> mcp) <> (RemoteServer <$> remoteMcp)

-- | The stdio bindings, for a host that cannot run a remote one; a remote
-- binding is refused by name rather than silently dropped.
stdioMcpOnly :: Text -> [(McpServerBinding, McpToolRequest)] -> Either ToolResolutionError [(McpBinding, McpToolRequest)]
stdioMcpOnly host = traverse \case
  (StdioServer binding, request) -> Right (binding, request)
  (RemoteServer binding, _) -> Left (RemoteMcpUnsupportedForHost host binding.server)

-- | The declaration's tools are distinct and each fits any ceiling of its name.
checkDeclaredTools :: ToolCatalog -> [CliToolDecl] -> Either ToolResolutionError ()
checkDeclaredTools ToolCatalog {cli} tools = do
  let names = (.name) <$> tools
  case [tool | tool <- names, length (filter (== tool) names) > 1] of
    duplicate : _ -> Left (DuplicateToolDeclaration duplicate)
    [] -> pure ()
  mapM_ fits (nub tools)
  where
    fits tool = case find (\bound -> bound.name == tool.name) cli of
      Nothing -> Right ()
      Just bound
        | bound.executable /= tool.executable -> Left (ExecutableDiffersFromCeiling tool.name)
        | tool.operationClass > bound.maximumOperationClass -> Left (OperationClassAboveCeiling tool.name tool.operationClass bound.maximumOperationClass)
        | otherwise -> case [p | p <- foldr (:) [] tool.allow, not (any (patternWithin p) bound.allow)] of
            outside : _ -> Left (PatternOutsideCeiling tool.name outside)
            [] -> Right ()
