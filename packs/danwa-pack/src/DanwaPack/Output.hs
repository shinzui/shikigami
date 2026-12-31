{-# LANGUAGE DataKinds #-}

-- | The @danwa.conversation@ output adapter, delivered through the kernel's
-- outbox.
module DanwaPack.Output
  ( DanwaService (..),
    loadDanwaService,
    danwaOutputRegistrations,
    danwaConversationAdapter,
  )
where

import Control.Monad (void)
import DanwaPack.Output.Client (DanwaError, danwaErrorIsPermanent, renderDanwaContent, renderDanwaError, runDanwaWithHeaders)
import DanwaPack.Outputs
import DanwaPack.Settings (DanwaConfig (..), DanwaEndpoint (..), loadDanwaEndpoint)
import Data.Aeson (Value (Null))
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Servant.Client (ClientEnv, mkClientEnv, parseBaseUrl)
import Shikigami.Agent.Conversation.Peer (Peer (..), PeerDirectory, ProposedAddress (..), addressedPeers, peerForAgent)
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName)
import Shikigami.Output
import Shikigami.Output.Registration (AdapterContext (..), OutputRegistration (..))
import Shikigami.Sink.Auth (packSecretToken, staticTokenSource)
import Shikigami.Sink.Http (newTypedClientManager)
import Shikigami.Sink.Types

-- | The endpoint and the client the output and the approval channel share. The
-- client owns a dedicated manager, so its request hook cannot authenticate
-- another host.
data DanwaService = DanwaService
  { client :: !ClientEnv,
    config :: !DanwaConfig,
    peers :: !(Maybe PeerDirectory)
  }

-- | Build the client once, at start. Refuses an unparseable base URL.
loadDanwaService :: AdapterContext -> IO (Either Text DanwaService)
loadDanwaService AdapterContext {settings, httpLimits} = case loadDanwaEndpoint settings of
  Left problem -> pure (Left problem)
  Right DanwaEndpoint {config, peers, token} -> case parseBaseUrl (Text.unpack config.baseUrl) of
    Nothing -> pure (Left "sinks.danwa.base_url is not a valid base URL")
    Just base -> do
      manager <- newTypedClientManager httpLimits (staticTokenSource . packSecretToken <$> token)
      pure (Right DanwaService {client = mkClientEnv manager base, config, peers})

danwaOutputRegistrations :: [OutputRegistration]
danwaOutputRegistrations =
  [ OutputRegistration
      { kind = danwaConversationKind,
        validate = void . decodeDanwaConversationOutput,
        defaultConfig = Nothing,
        preferredDefault = False,
        build = \context -> fmap danwaConversationAdapter <$> loadDanwaService context
      }
  ]

danwaConversationAdapter :: DanwaService -> OutputAdapter
danwaConversationAdapter service =
  OutputAdapter
    { kind = danwaConversationKind,
      validate = void . decodeDanwaConversationOutput,
      route =
        DeliverByOutbox
          OutboxRoute
            { address = const Null,
              target = \config _ -> target <$> decodeDanwaConversationOutput config,
              dispatch = \delivery -> either (pure . PermanentFailure) (dispatch delivery) (decodeDanwaConversationOutput delivery.config)
            }
    }
  where
    target DanwaConversationOutput {topic, thread} = maybe topic (\DanwaTarget {conversationId} -> declarationCoordinateText conversationId) thread :| []
    dispatch delivery config =
      either danwaFailure (Delivered . declarationCoordinate . declarationCoordinateText)
        <$> runDanwaWithHeaders service.client delivery.traceHeaders (speaking service delivery.agent) delivery.receipts (waking service delivery.agent delivery.result config) delivery.result

-- | An agent the operator lists speaks as its own participant. Any other speaks
-- as the configured one.
speaking :: DanwaService -> AgentName -> DanwaConfig
speaking DanwaService {config, peers} agent = case peers >>= (`peerForAgent` agent) of
  Just peer -> config {agentParticipant = declarationCoordinate (declarationCoordinateText peer.participant)}
  Nothing -> config

-- | A new thread wakes the peers its opening message addresses. A reply's
-- mentions were decided, and counted, before it was sent.
waking :: DanwaService -> AgentName -> Value -> DanwaConversationOutput -> DanwaConversationOutput
waking DanwaService {peers} agent result output = case (output.thread, peers) of
  (Nothing, Just directory) ->
    output
      { mentions =
          [ DanwaMention {participant = declarationCoordinate (declarationCoordinateText peer.participant), member = False}
          | Permitted peer <- addressedPeers directory agent (renderDanwaContent result)
          ]
      }
  _ -> output

danwaFailure :: DanwaError -> SinkOutcome
danwaFailure failure
  | danwaErrorIsPermanent failure = PermanentFailure (renderDanwaError failure)
  | otherwise = Failed (renderDanwaError failure)
