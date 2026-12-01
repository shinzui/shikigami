-- | The provider of @mcp.<server>@ for a server bound at a remote HTTP
-- endpoint (ADR-65; plan 142).
--
-- Acquisition uses the construction shared with stdio bindings
-- ("Shikigami.Capability.Mcp.Provider"). It connects through the released
-- Baikai MCP client
-- (@mori:\/\/shinzui\/baikai\/packages\/baikai-mcp@), lists the server's
-- tools once under the binding's page, count, byte and time limits, and
-- refuses unless every requested tool is approved, offered exactly once and
-- offered with exactly the approved input and output schemas. Each approved
-- descriptor is bound with Shikumi's single-tool adapter under its native
-- name, which the common overlay registry then names @overlay__mcp-<server>__…@.
-- The model sees the operator's description, never the server's.
--
-- Every transmission passes a request hook that asks the run's authority
-- afresh: connect, handshake and every discovery page as @connect_provider@
-- at the binding's revision, and every @tools/call@ (continuations included)
-- as @invoke_tool@ for that tool. A denial sends nothing. Credentials are
-- added after the authority hook, from environment variables the binding
-- names, and only to the endpoint's own origin; a granted HTTP request never
-- authorizes a tool. Nothing is retried: a lost or unfinished call ends the
-- agent's loop and its owner decides what to do.
module Shikigami.Capability.Mcp.Remote
  ( RemoteMcpHost (..),
    environmentCredentials,
    remoteMcpDescriptor,
    remoteMcpToolProvider,
    remoteServerConfig,
    remoteDrainLimits,
    RemoteDiscovery (..),
    discoverRemoteMcp,
  )
where

import Baikai.Mcp.Auth (CredentialRef (..), CredentialResolver (..), StaticCredentials (..), secret, staticCredentialHook)
import Baikai.Mcp.Client
  ( AttemptPurpose (..),
    McpLimits (..),
    McpProfile (..),
    McpRequestHook (..),
    McpServerConfig (..),
    SendAttempt (..),
    SendDecision (..),
    closeMcp,
    connectMcp,
    connectionEra,
    defaultMcpLimits,
    mcpServerConfig,
  )
import Baikai.Mcp.Error (renderMcpError)
import Baikai.Mcp.Protocol (DrainLimits (..), implementation)
import Baikai.Mcp.Tool (McpTool (..), RejectedTool (..), ToolListing (..), listTools)
import Control.Exception (bracketOnError)
import Data.Aeson (object, (.=))
import Data.CaseInsensitive qualified as CI
import Data.Functor ((<&>))
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Shikigami.Agent.Name (AgentName)
import Shikigami.Authority (Authority)
import Shikigami.Capability.Mcp
import Shikigami.Capability.Mcp.Provider (ApprovedContract (..), McpHost (..), McpOpened (..), McpTransport (..), appendMcpCalled, eraText, leaseMcpTools)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), CapabilityToolDescriptor (..))
import Shikigami.Capability.Provider (CapabilityAcquireError (..), CapabilityProvider (..))
import Shikigami.Execution.Coordinate (executionCoordinate)
import Shikigami.Record (ActionRecord (..), TierLabel)
import Shikumi.Tool.Mcp (McpAdapterError (..), renderMcpAdapterError)
import System.Environment (lookupEnv)

-- | What a remote provider needs from its host.
data RemoteMcpHost = RemoteMcpHost
  { record :: !ActionRecord,
    tier :: !TierLabel,
    agent :: !AgentName,
    -- | The run's authority, asked before every transmission.
    authority :: !Authority,
    resolver :: !CredentialResolver
  }

-- | Resolve a credential reference as the environment variable of that name,
-- read on every request so a rotated value applies to the next one.
environmentCredentials :: CredentialResolver
environmentCredentials = CredentialResolver \reference -> do
  value <- lookupEnv (Text.unpack reference.refName)
  pure case value of
    Just found | not (null found) -> Right (secret (Text.Encoding.encodeUtf8 (Text.pack found)))
    _ -> Left ("the environment variable " <> reference.refName <> " is not set")

-- | @mcp.<server>@ at the remote binding's revision; the logical tools are
-- the requested approved native names.
remoteMcpDescriptor :: RemoteMcpBinding -> NonEmpty McpToolName -> CapabilityDescriptor
remoteMcpDescriptor binding requested =
  CapabilityDescriptor
    { capability = mcpCapabilityId binding.server,
      revision = remoteMcpBindingRevision binding,
      tools = [CapabilityToolDescriptor {name = executionCoordinate (mcpToolNameText approved.remoteName), operationClass = approved.operationClass} | approved <- binding.tools, approved.remoteName `elem` requested]
    }

-- | The client configuration of a binding under the given request hook.
remoteServerConfig :: RemoteMcpBinding -> McpRequestHook -> McpServerConfig
remoteServerConfig binding hook =
  (mcpServerConfig (mcpServerIdText binding.server) binding.endpoint)
    { profile = case binding.profile of
        Auto -> McpAuto
        ModernOnly -> McpModernOnly
        LegacyStreamableHttp -> McpLegacyStreamableHttp
        LegacyHttpSse -> McpLegacyHttpSse,
      limits =
        defaultMcpLimits
          { maxResponseBytes = bytes,
            maxFrameBytes = min bytes defaultMcpLimits.maxFrameBytes,
            requestTimeout = fromIntegral binding.limits.requestSeconds,
            connectTimeout = fromIntegral binding.limits.connectSeconds
          },
      requestHook = hook,
      clientInfo = Just (implementation "shikigami" "1")
    }
  where
    bytes = fromIntegral binding.limits.maxResponseBytes

remoteDrainLimits :: RemoteMcpBinding -> DrainLimits
remoteDrainLimits binding =
  DrainLimits
    { maxPages = fromIntegral binding.limits.discoveryPages,
      maxItems = fromIntegral binding.limits.discoveryTools,
      maxBytes = fromIntegral binding.limits.discoveryBytes,
      maxElapsed = fromIntegral binding.limits.discoverySeconds
    }

credentialHook :: CredentialResolver -> RemoteMcpBinding -> Either Text McpRequestHook
credentialHook resolver binding =
  staticCredentialHook
    binding.endpoint
    resolver
    StaticCredentials
      { bearer = CredentialRef <$> binding.credentials.bearer,
        headers = [(CI.mk (Text.Encoding.encodeUtf8 header.name), CredentialRef header.reference) | header <- binding.credentials.headers]
      }

-- | Acquire: connect, discover once, verify against the binding and offer
-- the requested approved tools; release: close the connection.
remoteMcpToolProvider :: RemoteMcpHost -> RemoteMcpBinding -> NonEmpty McpToolName -> CapabilityProvider
remoteMcpToolProvider host binding requested =
  CapabilityProvider
    { descriptor,
      acquire = \scope -> case credentialHook host.resolver binding of
        Left problem -> do
          appendMcpCalled shared (transport (\_ -> pure (Left problem))) scope "-" (object ["decision" .= ("refused" :: Text), "reason" .= problem])
          pure (Left (CapabilityAcquireError problem))
        Right credentials ->
          leaseMcpTools shared (transport (connect credentials)) descriptor contracts verify scope
    }
  where
    descriptor = remoteMcpDescriptor binding requested
    shared = McpHost {record = host.record, tier = host.tier, agent = host.agent, authority = host.authority}
    contracts = [ApprovedContract {tool = tool.remoteName, description = tool.description, checksOutput = True} | tool <- binding.tools, tool.remoteName `elem` requested]
    verify listing = verifyOfferedRemoteTools binding requested (offeredTool <$> listing.tools) (rejectedTool <$> listing.rejected)
    transport open = McpTransport {server = binding.server, name = "http", open, discovery = remoteDrainLimits binding}
    connect credentials hook =
      connectMcp (remoteServerConfig binding (hook <> credentials)) <&> \case
        Left failure -> Left ("connect: " <> renderMcpError failure)
        Right connection -> Right McpOpened {connection, stop = pure ()}

offeredTool :: McpTool -> OfferedRemoteTool
offeredTool tool = OfferedRemoteTool {name = tool.name, inputSchema = tool.inputSchema, outputSchema = tool.outputSchema}

rejectedTool :: RejectedTool -> (Text, Text)
rejectedTool rejected = (maybe "" id rejected.toolName, rejected.reason)

-- | What an operator sees when setting up a binding.
data RemoteDiscovery = RemoteDiscovery
  { era :: !Text,
    offered :: ![OfferedRemoteTool],
    descriptions :: ![(Text, Text)],
    rejected :: ![(Text, Text)]
  }

-- | Connect as the operator (no run authority) and list the server's tools.
discoverRemoteMcp :: CredentialResolver -> RemoteMcpBinding -> IO (Either Text RemoteDiscovery)
discoverRemoteMcp resolver binding = case credentialHook resolver binding of
  Left problem -> pure (Left problem)
  Right credentials ->
    bracketOnError (connectMcp (remoteServerConfig binding (operatorOnly <> credentials))) (either (const (pure ())) closeMcp) \case
      Left failure -> pure (Left ("connect: " <> renderMcpError failure))
      Right connection -> do
        listed <- listTools connection (remoteDrainLimits binding)
        closeMcp connection
        pure case listed of
          Left failure -> Left (renderMcpAdapterError (DiscoveryFailed (mcpServerIdText binding.server) failure))
          Right listing ->
            Right
              RemoteDiscovery
                { era = eraText (connectionEra connection),
                  offered = offeredTool <$> listing.tools,
                  descriptions = mapMaybe (\tool -> (tool.name,) <$> tool.description) listing.tools,
                  rejected = rejectedTool <$> listing.rejected
                }
  where
    -- Discovery is listing only; a tool call is never sent from here.
    operatorOnly = McpRequestHook \attempt ->
      pure
        if attempt.method == "tools/call" || attempt.purpose == PurposeListen
          then SendDenied "operator discovery does not call tools"
          else SendAllowed []
