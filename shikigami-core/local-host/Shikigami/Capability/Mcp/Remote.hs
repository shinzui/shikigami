-- | The provider of @mcp.<server>@ for a server bound at a remote HTTP
-- endpoint (ADR-65; plan 142).
--
-- Acquisition connects through the released Baikai MCP client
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
    McpConnection,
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
import Baikai.Mcp.Client qualified as Client
import Baikai.Mcp.Error (Delivery (..), McpError (..), renderMcpError)
import Baikai.Mcp.Protocol (DrainLimits (..), Era (..), ProtocolVersion (..), implementation)
import Baikai.Mcp.Tool (McpTool (..), McpToolError (..), McpToolResult (..), RejectedTool (..), ToolListing (..), callTool, listTools)
import Control.Exception (bracketOnError)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.CaseInsensitive qualified as CI
import Data.List (find)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (getCurrentTime)
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Authority (Authority, authorityFailureDetail, connectProviderAction, invokeToolAction)
import Shikigami.Capability.Mcp
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), CapabilityToolDescriptor (..), capabilityIdText, capabilityRevisionText)
import Shikigami.Capability.Provider (CapabilityAcquireError (..), CapabilityLease (..), CapabilityProvider (..), CapabilityRun (..), CapabilityScope (..))
import Shikigami.Execution.Coordinate (executionCoordinate)
import Shikigami.Record (ActionRecord (..), RecordEvent (..), TierLabel, mkRecordEntry, mkRecordKind)
import Shikumi.Tool (SomeTool)
import Shikumi.Tool.Mcp (McpAdapterError (..), McpInvoke, mcpToolNamed, renderMcpAdapterError)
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

-- | Ask the run's authority before every send: @tools/call@ as the
-- invocation of its tool, everything else as connecting to the provider.
authorityHook :: Authority -> CapabilityScope -> CapabilityDescriptor -> [McpToolName] -> McpRequestHook
authorityHook authority' CapabilityScope {principal} descriptor requested = McpRequestHook \attempt -> do
  let capability = capabilityIdText descriptor.capability
      revision = capabilityRevisionText descriptor.revision
      action
        | attempt.method == "tools/call" = case attempt.target of
            Just tool | tool `elem` (mcpToolNameText <$> requested) -> invokeToolAction capability revision tool
            _ -> Left "the call names no requested approved tool"
        | otherwise = connectProviderAction capability revision
  case action of
    Left problem -> pure (SendDenied problem)
    Right decided ->
      authority'.decide principal decided >>= \case
        Right _ -> pure (SendAllowed [])
        Left failure -> pure (SendDenied (authorityFailureDetail failure))

-- | Acquire: connect, discover once, verify against the binding and offer
-- the requested approved tools; release: close the connection.
remoteMcpToolProvider :: RemoteMcpHost -> RemoteMcpBinding -> NonEmpty McpToolName -> CapabilityProvider
remoteMcpToolProvider host binding requested =
  CapabilityProvider
    { descriptor,
      acquire = \scope -> case credentialHook host.resolver binding of
        Left problem -> refuse scope problem
        Right credentials -> do
          let config = remoteServerConfig binding (authorityHook host.authority scope descriptor approvedNames <> credentials)
          bracketOnError (connectMcp config) (either (const (pure ())) closeMcp) \case
            Left failure -> refuse scope ("connect: " <> renderMcpError failure)
            Right connection -> do
              listed <- listTools connection (remoteDrainLimits binding)
              case listed of
                Left failure -> closeMcp connection >> refuse scope (renderMcpAdapterError (DiscoveryFailed (mcpServerIdText binding.server) failure))
                Right listing -> case verifyOfferedRemoteTools binding requested (offeredTool <$> listing.tools) (rejectedTool <$> listing.rejected) of
                  Left mismatch -> closeMcp connection >> refuse scope (renderMcpBindingMismatch mismatch)
                  Right () -> case traverse (bindTool scope connection listing) approved of
                    Left problem -> closeMcp connection >> refuse scope (renderMcpAdapterError problem)
                    Right tools -> do
                      appendCalled host binding scope "-" (object ["decision" .= ("admitted" :: Text), "phase" .= ("acquire" :: Text), "era" .= eraText (connectionEra connection)])
                      pure (Right CapabilityLease {descriptor, tools, release = closeMcp connection >> pure (Right ())})
    }
  where
    descriptor = remoteMcpDescriptor binding requested
    approved = [tool | tool <- binding.tools, tool.remoteName `elem` requested]
    approvedNames = (.remoteName) <$> approved
    refuse scope problem = do
      appendCalled host binding scope "-" (object ["decision" .= ("refused" :: Text), "reason" .= problem])
      pure (Left (CapabilityAcquireError problem))
    bindTool :: CapabilityScope -> McpConnection -> ToolListing -> ApprovedRemoteMcpTool -> Either McpAdapterError SomeTool
    bindTool scope connection listing tool = do
      let native = mcpToolNameText tool.remoteName
      offered <- maybe (Left (InvalidPublicName native "the server no longer offers it")) Right (find (\candidate -> candidate.name == native) listing.tools)
      mcpToolNamed native offered {description = Just tool.description, title = Nothing} (invoke scope connection native)
    invoke :: CapabilityScope -> McpConnection -> Text -> McpInvoke
    invoke scope connection native call = do
      result <- callTool connection call
      appendCalled host binding scope native case result of
        Right (Client.McpCompleted completed) -> object ["decision" .= ("admitted" :: Text), "outcome" .= ("completed" :: Text), "isError" .= completed.isError]
        Right (Client.McpUnfinished _) -> object ["decision" .= ("admitted" :: Text), "outcome" .= ("unfinished" :: Text)]
        Left failure -> object (["decision" .= ("admitted" :: Text), "outcome" .= ("failed" :: Text)] <> toolFailure failure)
      pure result

offeredTool :: McpTool -> OfferedRemoteTool
offeredTool tool = OfferedRemoteTool {name = tool.name, inputSchema = tool.inputSchema, outputSchema = tool.outputSchema}

rejectedTool :: RejectedTool -> (Text, Text)
rejectedTool rejected = (maybe "" id rejected.toolName, rejected.reason)

eraText :: Era -> Text
eraText = \case
  Modern (ProtocolVersion version) -> "modern " <> version
  Legacy (ProtocolVersion version) -> "legacy " <> version

-- | A credential-free account of a failed call and whether it may have run.
toolFailure :: McpToolError -> [(Aeson.Key, Value)]
toolFailure = \case
  ToolRequestFailed failure -> ["reason" .= renderMcpError failure, "delivery" .= deliveryText failure.delivery]
  ToolDescriptorDrift failure -> ["reason" .= ("descriptor drift: " <> renderMcpError failure), "delivery" .= deliveryText failure.delivery]
  ToolArgumentsUnmirrorable why -> ["reason" .= why, "delivery" .= deliveryText NotSent]
  ToolOutputViolatesSchema _ _ -> ["reason" .= ("the output violates its declared schema" :: Text), "delivery" .= deliveryText Answered]
  ToolOutputUnverifiable why _ -> ["reason" .= ("the output could not be checked: " <> why), "delivery" .= deliveryText Answered]
  ToolResultMalformed why -> ["reason" .= ("malformed result: " <> why), "delivery" .= deliveryText Uncertain]
  where
    deliveryText :: Delivery -> Text
    deliveryText = \case
      NotSent -> "not-sent"
      Answered -> "answered"
      Uncertain -> "uncertain"

appendCalled :: RemoteMcpHost -> RemoteMcpBinding -> CapabilityScope -> Text -> Value -> IO ()
appendCalled host binding CapabilityScope {runId, principal} name detail = do
  at <- getCurrentTime
  let payload = case detail of
        Object fields -> Object (KeyMap.union fields (KeyMap.fromList [("tool", Aeson.toJSON ("mcp." <> mcpServerIdText binding.server)), ("remote", Aeson.toJSON name), ("host", Aeson.toJSON ("skill" :: Text)), ("transport", Aeson.toJSON ("http" :: Text)), ("arguments", Aeson.toJSON ([] :: [Text]))]))
        other -> other
      run = case runId of
        WorkflowRun workflowId -> Just workflowId
        OneOffRun _ -> Nothing
  case mkRecordKind "tool.called" of
    Right kind | Right entry <- mkRecordEntry kind payload -> () <$ host.record.append RecordEvent {at, run, principal = declarationCoordinateText principal, tier = host.tier, agent = Just host.agent, entry}
    _ -> pure ()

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
