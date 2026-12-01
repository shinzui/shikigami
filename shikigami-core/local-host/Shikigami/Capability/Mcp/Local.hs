-- | The provider of @mcp.<server>@ for a server bound as a local stdio
-- command (ADR-65; plan 143).
--
-- Shikigami starts the bound command in the workspace root with a filtered
-- environment and its own process group, and hands its standard output and
-- input to the released Baikai MCP client
-- (@mori:\/\/shinzui\/baikai\/packages\/baikai-mcp@) as a caller-owned
-- stream. The client launches nothing: it probes with @server/discover@ and
-- falls back to the @initialize@ handshake when the server is handshake-era,
-- so a binding reaches servers of either protocol era. Releasing the lease
-- closes the connection (and so the server's input), then waits briefly for
-- the process and terminates it if it lingers.
--
-- Discovery, verification, the per-send authority check, the single-tool
-- adapter and the @tool.called@ records are shared with remote bindings
-- ("Shikigami.Capability.Mcp.Provider"). A stdio binding approves only the
-- input schema, so its revision ('mcpBindingRevision', @mcp-v1-@) is
-- unchanged and an offered output schema is not enforced.
module Shikigami.Capability.Mcp.Local
  ( mcpDescriptor,
    mcpBindingRevision,
    mcpToolProvider,
    StdioDiscovery (..),
    discoverStdioMcp,
  )
where

import Baikai.Mcp.Client
  ( AttemptPurpose (..),
    McpLimits (..),
    McpRequestHook (..),
    McpStreamConfig (..),
    SendAttempt (..),
    SendDecision (..),
    closeMcp,
    connectMcpStream,
    connectionEra,
    defaultMcpLimits,
    mcpStreamConfig,
  )
import Baikai.Mcp.Error (renderMcpError)
import Baikai.Mcp.Protocol (DrainLimits (..), defaultDrainLimits, implementation)
import Baikai.Mcp.Tool (McpTool (..), RejectedTool (..), ToolListing (..), listTools)
import Baikai.Mcp.Transport.Stream (handleStream)
import Control.Exception (IOException, SomeException, bracketOnError, try)
import Data.Aeson (object, (.=))
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Capability.Mcp
import Shikigami.Capability.Mcp.Provider (ApprovedContract (..), McpHost (..), McpOpened (..), McpTransport (..), eraText, leaseMcpTools)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), CapabilityRevision, CapabilityToolDescriptor (..), mkCapabilityRevision)
import Shikigami.Capability.Provider (CapabilityProvider (..))
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Coordinate (executionCoordinate)
import Shikumi.Tool.Mcp (McpAdapterError (..), renderMcpAdapterError)
import System.Environment (getEnvironment)
import System.IO (hClose)
import System.Process
import System.Timeout (timeout)

-- | The per-request timeout and the number of @tools/list@ pages, as the
-- interim client had them.
requestSeconds :: Int
requestSeconds = 60

discoveryPages :: Int
discoveryPages = 10

-- | How long a released server may take to exit before it is terminated.
exitGraceMicros :: Int
exitGraceMicros = 2000000

stdioDrainLimits :: DrainLimits
stdioDrainLimits = defaultDrainLimits {maxPages = discoveryPages}

-- | Start the bound server for one workspace and connect to it under the
-- given hook. A failure stops the process.
openStdio :: FilePath -> McpBinding -> McpRequestHook -> IO (Either Text McpOpened)
openStdio root binding hook = do
  ambient <- getEnvironment
  let arguments = [case argument of LiteralArgument value -> Text.unpack value; WorkspaceRootArgument -> root | argument <- binding.arguments]
      wanted = ["PATH", "HOME", "USER", "LANG"] <> (Text.unpack <$> binding.environment)
      environment = mapMaybe (\name -> (name,) <$> lookup name ambient) wanted
  spawned <-
    try @IOException
      ( createProcess
          (proc (Text.unpack binding.command) arguments)
            { cwd = Just root,
              env = Just environment,
              std_in = CreatePipe,
              std_out = CreatePipe,
              std_err = NoStream,
              create_group = True,
              close_fds = True
            }
      )
  case spawned of
    Left problem -> pure (Left ("the MCP server " <> mcpServerIdText binding.server <> " did not start: " <> Text.pack (show problem)))
    Right (Just toServer, Just fromServer, _, handle) -> do
      let stop = do
            _ <- try @SomeException (hClose toServer)
            exited <- timeout exitGraceMicros (waitForProcess handle)
            case exited of
              Just _ -> pure ()
              Nothing -> terminateProcess handle >> () <$ try @SomeException (waitForProcess handle)
            () <$ try @SomeException (hClose fromServer)
      bracketOnError (connectMcpStream (streamConfig binding hook) (handleStream fromServer toServer)) (const stop) \case
        Left failure -> stop >> pure (Left ("the MCP server " <> mcpServerIdText binding.server <> " did not connect: " <> renderMcpError failure))
        Right connection -> pure (Right McpOpened {connection, stop})
    Right _ -> pure (Left "the MCP server's pipes were not created")

streamConfig :: McpBinding -> McpRequestHook -> McpStreamConfig
streamConfig binding hook =
  (mcpStreamConfig (mcpServerIdText binding.server))
    { streamLimits = defaultMcpLimits {requestTimeout = fromIntegral requestSeconds},
      streamRequestHook = hook,
      streamClientInfo = Just (implementation "shikigami" "1")
    }

-- | @mcp.<server>@ at the binding's revision; the logical tools are the
-- approved remote names.
mcpDescriptor :: McpBinding -> NonEmpty McpToolName -> CapabilityDescriptor
mcpDescriptor binding requested =
  CapabilityDescriptor
    { capability = mcpCapabilityId binding.server,
      revision = mcpBindingRevision binding,
      tools = [CapabilityToolDescriptor {name = executionCoordinate (mcpToolNameText approved.remoteName), operationClass = approved.operationClass} | approved <- binding.tools, approved.remoteName `elem` requested]
    }

-- | @mcp-v1-@ and the digest of the whole binding (ADR-65).
mcpBindingRevision :: McpBinding -> CapabilityRevision
mcpBindingRevision binding = either (error . show) id (mkCapabilityRevision ("mcp-v1-" <> Text.replace ":" "-" (versionedDigest "shikigami.mcp-binding/1" (mcpBindingRevisionInput binding))))

-- | Acquire: start the server in the workspace root, discover once, verify
-- the requested tools against the approved ones and offer them; release:
-- close the connection and stop the server.
mcpToolProvider :: McpHost -> FilePath -> McpBinding -> NonEmpty McpToolName -> CapabilityProvider
mcpToolProvider host root binding requested =
  CapabilityProvider
    { descriptor,
      acquire = leaseMcpTools host transport descriptor contracts verify
    }
  where
    descriptor = mcpDescriptor binding requested
    contracts = [ApprovedContract {tool = tool.remoteName, description = tool.description, checksOutput = False} | tool <- binding.tools, tool.remoteName `elem` requested]
    verify listing = verifyDiscoveredTools binding requested (discoveredTool <$> listing.tools) (rejectedTool <$> listing.rejected)
    transport = McpTransport {server = binding.server, name = "stdio", open = openStdio root binding, discovery = stdioDrainLimits}

discoveredTool :: McpTool -> DiscoveredMcpTool
discoveredTool tool = DiscoveredMcpTool {name = tool.name, inputSchema = tool.inputSchema}

rejectedTool :: RejectedTool -> (Text, Text)
rejectedTool rejected = (maybe "" id rejected.toolName, rejected.reason)

-- | What an operator sees when setting up a binding.
data StdioDiscovery = StdioDiscovery
  { era :: !Text,
    discovered :: ![DiscoveredMcpTool],
    rejected :: ![(Text, Text)]
  }

-- | Start the server as the operator (no run authority), list its tools and
-- stop it. Discovery never calls a tool.
discoverStdioMcp :: FilePath -> McpBinding -> IO (Either Text StdioDiscovery)
discoverStdioMcp root binding =
  bracketOnError (openStdio root binding operatorOnly) (either (const (pure ())) release) \case
    Left problem -> pure (Left problem)
    Right opened -> do
      listed <- listTools opened.connection stdioDrainLimits
      release opened
      pure case listed of
        Left failure -> Left (renderMcpAdapterError (DiscoveryFailed (mcpServerIdText binding.server) failure))
        Right listing ->
          Right
            StdioDiscovery
              { era = eraText (connectionEra opened.connection),
                discovered = discoveredTool <$> listing.tools,
                rejected = rejectedTool <$> listing.rejected
              }
  where
    release opened = closeMcp opened.connection >> opened.stop
    operatorOnly = McpRequestHook \attempt ->
      pure
        if attempt.method == "tools/call" || attempt.purpose == PurposeListen
          then SendDenied "operator discovery does not call tools"
          else SendAllowed []
