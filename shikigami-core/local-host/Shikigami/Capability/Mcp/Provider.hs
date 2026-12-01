-- | The construction every @mcp.<server>@ provider shares, whatever its
-- transport (ADR-65; plans 142 and 143).
--
-- A transport supplies only a way to open a Baikai MCP connection under a
-- given request hook. Acquisition then asks the run's authority before every
-- transmission (connect, handshake and each discovery page as
-- @connect_provider@ at the binding's revision, each @tools/call@ as
-- @invoke_tool@ for that tool), lists the server's tools once under the
-- binding's limits, refuses unless the listing matches the approved tools,
-- and binds each requested approved descriptor with Shikumi's single-tool
-- adapter under its native name and the operator's description. Release
-- closes the connection and whatever the transport opened. Nothing is
-- retried: a lost or unfinished call ends the agent's loop and its owner
-- decides what to do.
module Shikigami.Capability.Mcp.Provider
  ( McpHost (..),
    McpTransport (..),
    ApprovedContract (..),
    McpOpened (..),
    leaseMcpTools,
    mcpAuthorityHook,
    appendMcpCalled,
    eraText,
  )
where

import Baikai.Mcp.Client (McpConnection, McpRequestHook (..), SendAttempt (..), SendDecision (..), closeMcp, connectionEra)
import Baikai.Mcp.Client qualified as Client
import Baikai.Mcp.Error (Delivery (..), McpError (..), renderMcpError)
import Baikai.Mcp.Protocol (DrainLimits, Era (..), ProtocolVersion (..))
import Baikai.Mcp.Tool (McpTool (..), McpToolError (..), McpToolResult (..), ToolListing (..), callTool, listTools)
import Control.Exception (bracketOnError)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.List (find)
import Data.Text (Text)
import Data.Time (getCurrentTime)
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Authority (Authority, authorityFailureDetail, connectProviderAction, invokeToolAction)
import Shikigami.Capability.Mcp (McpBindingMismatch, McpServerId, McpToolName, mcpServerIdText, mcpToolNameText, renderMcpBindingMismatch)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), capabilityIdText, capabilityRevisionText)
import Shikigami.Capability.Provider (CapabilityAcquireError (..), CapabilityLease (..), CapabilityRun (..), CapabilityScope (..))
import Shikigami.Record (ActionRecord (..), RecordEvent (..), TierLabel, mkRecordEntry, mkRecordKind)
import Shikumi.Tool (SomeTool)
import Shikumi.Tool.Mcp (McpAdapterError (..), McpInvoke, mcpToolNamed, renderMcpAdapterError)

-- | What a provider needs from its host.
data McpHost = McpHost
  { record :: !ActionRecord,
    tier :: !TierLabel,
    agent :: !AgentName,
    -- | The run's authority, asked before every transmission.
    authority :: !Authority
  }

-- | How one binding reaches its server.
data McpTransport = McpTransport
  { server :: !McpServerId,
    -- | @stdio@ or @http@, as recorded.
    name :: !Text,
    -- | Open a connection whose sends pass the given hook first.
    open :: !(McpRequestHook -> IO (Either Text McpOpened)),
    discovery :: !DrainLimits
  }

-- | An open connection and the transport's own cleanup, run after the
-- connection is closed (for example stopping a local server process).
data McpOpened = McpOpened
  { connection :: !McpConnection,
    stop :: !(IO ())
  }

-- | One requested approved tool as the model will see it.
data ApprovedContract = ApprovedContract
  { tool :: !McpToolName,
    description :: !Text,
    -- | Whether the offered output schema is part of the approved contract.
    -- When it is not, the result is passed through unchecked.
    checksOutput :: !Bool
  }

-- | Ask the run's authority before every send: @tools/call@ as the
-- invocation of its tool, everything else as connecting to the provider.
mcpAuthorityHook :: Authority -> CapabilityScope -> CapabilityDescriptor -> [McpToolName] -> McpRequestHook
mcpAuthorityHook authority' CapabilityScope {principal} descriptor requested = McpRequestHook \attempt -> do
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

-- | Acquire: open the transport under the authority hook, discover once,
-- verify the listing and offer the approved tools. Every failure releases
-- what was opened and is recorded as a refusal.
leaseMcpTools ::
  McpHost ->
  McpTransport ->
  CapabilityDescriptor ->
  [ApprovedContract] ->
  (ToolListing -> Either McpBindingMismatch ()) ->
  CapabilityScope ->
  IO (Either CapabilityAcquireError CapabilityLease)
leaseMcpTools host transport descriptor approved verify scope =
  bracketOnError (transport.open (mcpAuthorityHook host.authority scope descriptor ((.tool) <$> approved))) (either (const (pure ())) release) \case
    Left problem -> refuse problem
    Right opened -> do
      listed <- listTools opened.connection transport.discovery
      case listed of
        Left failure -> release opened >> refuse (renderMcpAdapterError (DiscoveryFailed (mcpServerIdText transport.server) failure))
        Right listing -> case verify listing of
          Left mismatch -> release opened >> refuse (renderMcpBindingMismatch mismatch)
          Right () -> case traverse (bindTool opened.connection listing) approved of
            Left problem -> release opened >> refuse (renderMcpAdapterError problem)
            Right tools -> do
              appendMcpCalled host transport scope "-" (object ["decision" .= ("admitted" :: Text), "phase" .= ("acquire" :: Text), "era" .= eraText (connectionEra opened.connection)])
              pure (Right CapabilityLease {descriptor, tools, release = release opened >> pure (Right ())})
  where
    release opened = closeMcp opened.connection >> opened.stop
    refuse problem = do
      appendMcpCalled host transport scope "-" (object ["decision" .= ("refused" :: Text), "reason" .= problem])
      pure (Left (CapabilityAcquireError problem))
    bindTool :: McpConnection -> ToolListing -> ApprovedContract -> Either McpAdapterError SomeTool
    bindTool connection listing contract = do
      let native = mcpToolNameText contract.tool
      offered <- maybe (Left (InvalidPublicName native "the server no longer offers it")) Right (find (\candidate -> candidate.name == native) listing.tools)
      let bound = offered {description = Just contract.description, title = Nothing, outputSchema = if contract.checksOutput then offered.outputSchema else Nothing}
      mcpToolNamed native bound (invoke connection native)
    invoke :: McpConnection -> Text -> McpInvoke
    invoke connection native call = do
      result <- callTool connection call
      appendMcpCalled host transport scope native case result of
        Right (Client.McpCompleted completed) -> object ["decision" .= ("admitted" :: Text), "outcome" .= ("completed" :: Text), "isError" .= completed.isError]
        Right (Client.McpUnfinished _) -> object ["decision" .= ("admitted" :: Text), "outcome" .= ("unfinished" :: Text)]
        Left failure -> object (["decision" .= ("admitted" :: Text), "outcome" .= ("failed" :: Text)] <> toolFailure failure)
      pure result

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

-- | Append a @tool.called@ entry. Argument values are never recorded.
appendMcpCalled :: McpHost -> McpTransport -> CapabilityScope -> Text -> Value -> IO ()
appendMcpCalled host transport CapabilityScope {runId, principal} name detail = do
  at <- getCurrentTime
  let payload = case detail of
        Object fields -> Object (KeyMap.union fields (KeyMap.fromList [("tool", Aeson.toJSON ("mcp." <> mcpServerIdText transport.server)), ("remote", Aeson.toJSON name), ("host", Aeson.toJSON ("skill" :: Text)), ("transport", Aeson.toJSON transport.name), ("arguments", Aeson.toJSON ([] :: [Text]))]))
        other -> other
      run = case runId of
        WorkflowRun workflowId -> Just workflowId
        OneOffRun _ -> Nothing
  case mkRecordKind "tool.called" of
    Right kind | Right entry <- mkRecordEntry kind payload -> () <$ host.record.append RecordEvent {at, run, principal = declarationCoordinateText principal, tier = host.tier, agent = Just host.agent, entry}
    _ -> pure ()
