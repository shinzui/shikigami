-- | Starting and stopping the HTTP server process.
--
-- Everything with a lifetime is created here and nowhere else: the probe
-- checks (which hold failure-onset state), the environment handlers read, and
-- the listening socket. Handlers receive what they need through
-- 'Shikigami.Server.Seam.ServerEnv' rather than creating resources per request.
--
-- This process serves the public HTTP API and refreshes the lifecycle cache.
-- It starts no queue
-- workers, no stream consumers, and no schedulers — those are separate
-- executables in @shikigami-workers@, and keeping them separate is what lets an
-- operator scale, restart, or roll out the API independently of the background
-- loops.
module Shikigami.Server.Boot
  ( runServerMain,
    runServerMainWith,
    runServer,
    runServerWith,
    newServerEnv,
    newServerEnvWith,
  )
where

import Control.Concurrent.Async (link, withAsync)
import Control.Lens ((&), (.~))
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Generics.Labels ()
import Data.Map.Strict qualified as Map
import Data.String (fromString)
import Data.Text qualified as Text
import Hasql.Pool (Pool)
import Keiro.Telemetry (keiroInstrumentationLibrary, newKeiroMetrics)
import Kiroku.Store.Connection qualified as StoreConnection
import Network.Wai (Application)
import Network.Wai.Handler.Warp qualified as Warp
import OpenTelemetry.Instrumentation.Wai (newOpenTelemetryWaiMiddleware')
import OpenTelemetry.Metric qualified as Metric
import OpenTelemetry.Trace.Core (Tracer)
import Options.Applicative (execParser)
import Servant.Health (ProbeCheck)
import Shikigami.Agent.Catalog (AgentCatalog (..), catalogFromReport)
import Shikigami.Agent.Loader (loadAgentsLoud)
import Shikigami.AgentRun.Status (RunStatusFailure (..), deriveRunStatus)
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.App.Config (AppConfig (..), HttpAuthSettings (..), Role (ServerRole), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl, runAppConfigWith)
import Shikigami.Directory qualified as Directory
import Shikigami.Flow.Builtin (builtinPack)
import Shikigami.Flow.Pack (FlowPack (..), composeFlowRegistryOrExit, packDirectorySources, packObservations, packSiteReaders, packWatchdogs)
import Shikigami.Health.Handler (mkHealthChecks)
import Shikigami.Inspection.Server (withServerInspection)
import Shikigami.Inspection.Store (withObservedStore)
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Objective.Tracker.Runtime qualified as TrackerRuntime
import Shikigami.Objective.Tracker.Types (TrackerError (TrackerUnavailable))
import Shikigami.Runtime (registerRuntimeCatalog, runtimeConnectionSettings)
import Shikigami.Server.App (exceptionBoundary, shikigamiApplication)
import Shikigami.Server.Config (ServerConfig (..), serverConfigFrom, serverParserInfo)
import Shikigami.Server.RequestLog (includeProductionRequest, requestLogMiddleware)
import Shikigami.Server.Seam (ServerEnv (..))
import Shikigami.Server.Telemetry (ServerTelemetry (..), boundedTelemetryMiddleware, operationsMiddleware, withServerTelemetry)
import Shikigami.Sink.Http (HttpLimits (..))
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import System.Posix.Signals (Handler (CatchOnce), installHandler, keyboardSignal, softwareTermination)

-- | The @shikigami-server@ executable, start to finish.
--
-- Parse, resolve configuration, then serve. Nothing with a lifetime is created
-- before 'runAppConfig' returns, so @--check-config@ and both
-- @--describe-config@ forms complete without binding a socket.
runServerMain :: IO ()
runServerMain = runServerMainWith []

-- | A server composed with flow packs (plan 135, M4): it accepts their
-- settings and opens objective tracker connections through the providers they
-- install. The stock server composes none.
runServerMainWith :: [FlowPack] -> IO ()
runServerMainWith packs = do
  options <- execParser serverParserInfo
  config <- runAppConfigWith (concatMap (.settings) packs) ServerRole options
  runServerWith packs config

-- | Build the environment handlers read, creating the stateful probe checks once.
--
-- The pool is passed in rather than opened here because it has a lifetime:
-- 'runServer' brackets it around the whole serving loop, so it is closed on
-- shutdown instead of being leaked by whoever happened to build the environment.
newServerEnv :: Tracer -> StoreConnection.KirokuStore -> AppConfig -> Log.Logger -> AgentCatalog -> Directory.DirectoryHandle -> IO ServerEnv
newServerEnv tracer store config logger catalog directory = do
  let pool = StoreConnection.pool store
  (livenessCheck, readinessCheck) <- mkHealthChecks pool
  pure (newServerEnvWith tracer config pool logger catalog directory livenessCheck readinessCheck & #readRunStatus .~ deriveRunStatus store & #readRunUsage .~ Usage.readAuthorizedUsage store config.usageGrants & #store .~ Just store)

-- | Build the environment with probe checks supplied by the caller.
--
-- Exists for the probe conformance test, which has to be able to fail liveness
-- and readiness independently. Both probe routes have the same handler type, so
-- an umbrella record that swapped them would still compile; only a request that
-- fails one check and not the other catches it, and that requires injecting the
-- checks from outside.
newServerEnvWith :: Tracer -> AppConfig -> Pool -> Log.Logger -> AgentCatalog -> Directory.DirectoryHandle -> ProbeCheck -> ProbeCheck -> ServerEnv
newServerEnvWith tracer config pool logger catalog directory livenessCheck readinessCheck =
  ServerEnv
    { config = serverConfigFrom config,
      appConfig = config,
      tracer,
      pool,
      store = Nothing,
      readRunUsage = \_ _ _ -> pure (Right Nothing),
      readRunStatus = \_ _ -> pure (Left RunStatusStoreUnavailable),
      logger,
      catalog,
      directory,
      liveness = livenessCheck,
      trackerProvider = \_ -> pure (Left TrackerUnavailable),
      readiness = readinessCheck
    }

-- | Bind the socket and serve until the process is stopped.
--
-- The connection pool is opened before the listener and closed after it, because
-- readiness pings PostgreSQL through the same pool the rest of the process uses.
-- Opening it here rather than inside a handler is what lets a probe report
-- \"the database is unreachable\" instead of \"this request could not get a
-- connection\".
--
-- The startup line goes to stderr so that it survives being piped, and names
-- both the bound address and the probe paths an operator will point a health
-- check at.
runServer :: AppConfig -> IO ()
runServer = runServerWith []

runServerWith :: [FlowPack] -> AppConfig -> IO ()
runServerWith packs config = do
  logger <- Log.newStderrLogger Log.Info
  _ <- composeFlowRegistryOrExit logger "shikigami-server" (builtinPack : packs)
  connStr <- revealSecretText <$> requireDatabaseUrl "shikigami-server" config
  Log.logInfo logger "server.auth.mode" ["mode" .= (case config.httpAuth of AuthDisabled -> "disabled"; AuthBearer {} -> "bearer" :: Text.Text)]
  case config.httpAuth of
    AuthDisabled | config.httpHost `notElem` ["127.0.0.1", "localhost", "::1"] -> Log.logWarn logger "server.auth.disabled" []
    _ -> pure ()
  verifyShikigamiMigrations connStr
  report <- loadAgentsLoud logger config.agentsDirectory config.agentsStrict (const (pure ()))
  let catalog = catalogFromReport report
  Log.logInfo logger "server.catalog.loaded" ["loaded" .= Map.size catalog.declarations, "failed" .= catalog.failedManifests]
  directoryRuntime <- Directory.startDirectoryWith (packDirectorySources packs config.packSettings) logger (pure ()) config.directorySettings >>= either (ioError . userError . Text.unpack) pure
  let serverConfig = serverConfigFrom config
  withServerTelemetry \telemetry@ServerTelemetry {tracer = serverTracer} -> do
    meter <- Metric.getMeter telemetry.meterProvider keiroInstrumentationLibrary
    metrics <- newKeiroMetrics meter
    let settings = runtimeConnectionSettings logger (Just metrics) connStr
    withObservedStore serverTracer settings \st storeMetrics -> do
      registerRuntimeCatalog st
      ensureRunQueue (StoreConnection.pool st) >>= either (const (ioError (userError "The run-job queue could not be reconciled."))) pure
      TrackerRuntime.withTrackerProviders (concatMap (.trackerProviders) packs) (HttpLimits config.httpRequestMaxBytes config.httpResponseMaxBytes) config.trackerSettings \available -> do
        providers <- either (const (ioError (userError "Invalid objective tracker provider configuration"))) pure available
        initial <- newServerEnv serverTracer st config logger catalog directoryRuntime.handle
        let env = initial & #trackerProvider .~ TrackerRuntime.providerFor providers config.trackerSettings
        application <- serverApplication telemetry env
        Log.logInfo
          logger
          "server.listening"
          [ "host" .= (.host) serverConfig,
            "port" .= (.port) serverConfig,
            "probes" .= (["/health/live", "/health/ready"] :: [Text.Text])
          ]
        opsMeter <- Metric.getMeter telemetry.meterProvider "shikigami.operations"
        instrument <- newOpenTelemetryWaiMiddleware' telemetry.tracerProvider opsMeter
        let monitor = operationsMiddleware instrument (requestLogMiddleware (const True))
        withServerInspection monitor (concatMap (.authorities) packs) catalog directoryRuntime.handle (packObservations (builtinPack : packs)) (packSiteReaders (builtinPack : packs)) (packWatchdogs (builtinPack : packs) config.packSettings (Map.elems catalog.declarations)) config logger settings st storeMetrics do
          case directoryRuntime.refresher of
            Nothing -> Warp.runSettings (warpSettings serverConfig) application
            Just refresh -> withAsync refresh \thread -> do
              link thread
              Warp.runSettings (warpSettings serverConfig) application

serverApplication :: ServerTelemetry -> ServerEnv -> IO Application
serverApplication ServerTelemetry {tracerProvider, meterProvider} env = do
  meter <- Metric.getMeter meterProvider "hs-opentelemetry-instrumentation-wai"
  otelMiddleware <- newOpenTelemetryWaiMiddleware' tracerProvider meter
  pure
    ( boundedTelemetryMiddleware
        otelMiddleware
        ( requestLogMiddleware
            includeProductionRequest
            (exceptionBoundary (shikigamiApplication env))
        )
    )

warpSettings :: ServerConfig -> Warp.Settings
warpSettings serverConfig =
  Warp.setInstallShutdownHandler installShutdownHandlers
    . Warp.setGracefulShutdownTimeout (Just 30)
    . Warp.setPort ((.port) serverConfig)
    . Warp.setHost (fromString (Text.unpack ((.host) serverConfig)))
    $ Warp.defaultSettings

-- | Close the listener on either conventional graceful process signal.
-- Warp then drains in-flight requests before 'runSettings' returns, allowing
-- the enclosing telemetry bracket to flush and shut providers down.
installShutdownHandlers :: IO () -> IO ()
installShutdownHandlers closeListener = do
  _ <- installHandler softwareTermination (CatchOnce closeListener) Nothing
  _ <- installHandler keyboardSignal (CatchOnce closeListener) Nothing
  pure ()
