-- | Process-lifetime HTTP fixtures for pure test dependency builders.
--
-- Production constructs these resources explicitly during boot. Several older
-- workflow fixtures intentionally remain pure because hundreds of tests vary
-- only journal dependencies; this module allocates one token-less manager for
-- those fixtures and keeps the unsafe boundary isolated and non-exported from
-- the library.
module Kikan.Shikigami.Binding.Fixture.SinkHttp
  ( testHttpEnv,
    testHttpLimits,
    testSinkHttp,
  )
where

import Kikan.Shikigami.Binding.Output.Http (KikanHttp (..))
import Shikigami.App.Config (mkByteLimit)
import Shikigami.Sink.Http (HttpEnv (..), HttpLimits (..), newSinkManager)
import System.IO.Unsafe (unsafePerformIO)

testHttpLimits :: HttpLimits
testHttpLimits =
  HttpLimits
    { requestBytes = limit,
      responseBytes = limit
    }
  where
    limit = either (error . show) id (mkByteLimit 8_388_608)

-- | Token-less shared clients.
testSinkHttp :: KikanHttp
testSinkHttp = unsafePerformIO do
  manager <- newSinkManager
  let env = HttpEnv {manager, token = Nothing, limits = testHttpLimits}
  pure KikanHttp {kawa = env, kizashi = env, kanmon = env}
{-# NOINLINE testSinkHttp #-}

testHttpEnv :: HttpEnv
testHttpEnv = testSinkHttp.kawa
