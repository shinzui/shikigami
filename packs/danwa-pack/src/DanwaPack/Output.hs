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
import DanwaPack.Output.Client (DanwaError (..), renderDanwaError, runDanwaWithHeaders)
import DanwaPack.Outputs
import DanwaPack.Settings (DanwaConfig (..), DanwaEndpoint (..), loadDanwaEndpoint)
import Data.Aeson (Value (Null))
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Servant.Client (ClientEnv, mkClientEnv, parseBaseUrl)
import Shikigami.Agent.DeclarationValue
import Shikigami.Output
import Shikigami.Output.Registration (AdapterContext (..), OutputRegistration (..))
import Shikigami.Sink.Auth (packSecretToken, staticTokenSource)
import Shikigami.Sink.Http (httpFailureIsPermanent, newTypedClientManager, renderHttpFailure)
import Shikigami.Sink.Types

-- | The endpoint and the client the output and the approval channel share. The
-- client owns a dedicated manager, so its request hook cannot authenticate
-- another host.
data DanwaService = DanwaService
  { client :: !ClientEnv,
    config :: !DanwaConfig
  }

-- | Build the client once, at start. Refuses an unparseable base URL.
loadDanwaService :: AdapterContext -> IO (Either Text DanwaService)
loadDanwaService AdapterContext {settings, httpLimits} = case loadDanwaEndpoint settings of
  Left problem -> pure (Left problem)
  Right DanwaEndpoint {config, token} -> case parseBaseUrl (Text.unpack config.baseUrl) of
    Nothing -> pure (Left "sinks.danwa.base_url is not a valid base URL")
    Just base -> do
      manager <- newTypedClientManager httpLimits (staticTokenSource . packSecretToken <$> token)
      pure (Right DanwaService {client = mkClientEnv manager base, config})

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
        <$> runDanwaWithHeaders service.client delivery.traceHeaders service.config delivery.identity delivery.receipts config delivery.result

danwaFailure :: DanwaError -> SinkOutcome
danwaFailure failure = case failure of
  DanwaHttpError httpFailure
    | httpFailureIsPermanent httpFailure -> PermanentFailure (renderHttpFailure httpFailure)
    | otherwise -> Failed (renderHttpFailure httpFailure)
  DanwaReceiptFailure _ -> Failed (renderDanwaError failure)
  DanwaUsageError _ -> PermanentFailure (renderDanwaError failure)
