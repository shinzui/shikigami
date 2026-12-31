{-# LANGUAGE DataKinds #-}

-- | Dispatch one Danwa output through the real adapter, as the run that
-- enqueues it and the publisher that delivers it would, with token-less
-- clients at a stub's port.
module DanwaPack.Fixture.Dispatch
  ( testDanwaService,
    unreachableDanwa,
    testHttpLimits,
    DanwaDispatch (..),
    danwaDispatch,
    withTraceHeaders,
    dispatchDanwa,
  )
where

import DanwaPack.Fixture.Server qualified as Server
import DanwaPack.Output (DanwaService (..), danwaConversationAdapter)
import DanwaPack.Settings (DanwaConfig (..))
import Data.Aeson (Value)
import Data.Text qualified as Text
import Network.HTTP.Types.Header (Header)
import Servant.Client (mkClientEnv, parseBaseUrl)
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity, compatibilityIdentity)
import Shikigami.App.Config (mkByteLimit)
import Shikigami.Directory (disabledDirectoryHandle)
import Shikigami.Log qualified as Log
import Shikigami.Output (OutputDecl (..), outboxRouteOf)
import Shikigami.Sink (GrantSource (StaticGrants), defaultGrantTable, dispatchOutbox)
import Shikigami.Sink.Coordinate (parseSinkSession, zeroSinkOrdinal)
import Shikigami.Sink.Http (HttpLimits (..), newTypedClientManager)
import Shikigami.Sink.Types (AddressInput (..), DeliveryGuard, OutboxDelivery (..), OutboxRoute (..), SinkResult)

testHttpLimits :: HttpLimits
testHttpLimits = HttpLimits {requestBytes = limit, responseBytes = limit}
  where
    limit = either (error . show) id (mkByteLimit 8_388_608)

-- | A token-less client at this configuration's base URL.
testDanwaService :: DanwaConfig -> IO DanwaService
testDanwaService config = do
  manager <- newTypedClientManager testHttpLimits Nothing
  base <- maybe (error "testDanwaService: invalid Danwa base URL") pure (parseBaseUrl (Text.unpack config.baseUrl))
  pure DanwaService {client = mkClientEnv manager base, config, peers = Nothing}

-- | Port 1 is not listening; a case that accidentally reaches Danwa fails
-- loudly rather than quietly succeeding against a real one.
unreachableDanwa :: DanwaConfig
unreachableDanwa = DanwaConfig {baseUrl = "http://localhost:1", agentParticipant = declarationCoordinate Server.agentParticipant}

data DanwaDispatch = DanwaDispatch
  { service :: !DanwaService,
    identity :: !AgentIdentity,
    grants :: !GrantSource,
    traceHeaders :: ![Header],
    receipts :: !(Maybe DeliveryGuard)
  }

-- | @heartbeat@, statically granted @danwa.conversation@.
danwaDispatch :: DanwaService -> DanwaDispatch
danwaDispatch service =
  DanwaDispatch
    { service,
      identity = compatibilityIdentity (either (error . show) id (mkAgentName "heartbeat")),
      grants = StaticGrants defaultGrantTable,
      traceHeaders = [],
      receipts = Nothing
    }

withTraceHeaders :: [Header] -> DanwaDispatch -> DanwaDispatch
withTraceHeaders traceHeaders DanwaDispatch {service, identity, grants, receipts} = DanwaDispatch {service, identity, grants, traceHeaders, receipts}

dispatchDanwa :: DanwaDispatch -> OutputDecl -> Value -> IO SinkResult
dispatchDanwa DanwaDispatch {service, identity, grants, traceHeaders, receipts} output result =
  dispatchOutbox
    disabledDirectoryHandle
    grants
    route
    OutboxDelivery
      { identity,
        agent = either (error . show) id (mkAgentName "heartbeat"),
        runId = either (error . show) id (parseSinkSession "kioku_session_01kvxa7d2cezhs874g3n8dfgme"),
        ordinal = zeroSinkOrdinal,
        occurredAt = Nothing,
        kind = output.kind,
        config = output.config,
        address = route.address AddressInput {config = output.config, activity = Nothing, result},
        result,
        traceHeaders,
        receipts,
        logger = Log.silentLogger
      }
  where
    route = maybe (error "the Danwa adapter delivers by outbox") id (outboxRouteOf (danwaConversationAdapter service))
