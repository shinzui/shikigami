-- | The process-lifetime HTTP clients of the Kikan outputs and channels.
-- They share one bounded manager and keep separate token sources.
module Kikan.Shikigami.Binding.Output.Http
  ( KikanHttp (..),
    newKikanHttp,
  )
where

import Kikan.Shikigami.Binding.Settings (ServiceEndpoints (..))
import Shikigami.Sink.Auth (packSecretToken, staticTokenSource)
import Shikigami.Sink.Http (HttpEnv (..), HttpLimits, newSinkManager)

data KikanHttp = KikanHttp
  { kawa :: !HttpEnv,
    kizashi :: !HttpEnv,
    kanmon :: !HttpEnv
  }

-- | Build the clients once, at start.
newKikanHttp :: HttpLimits -> ServiceEndpoints -> IO KikanHttp
newKikanHttp limits endpoints = do
  manager <- newSinkManager
  let env secret = HttpEnv {manager, token = staticTokenSource . packSecretToken <$> secret, limits}
  pure KikanHttp {kawa = env endpoints.kawaToken, kizashi = env endpoints.kizashiToken, kanmon = env endpoints.kanmonToken}
