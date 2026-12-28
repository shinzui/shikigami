-- | Durable inspection in the server; consumer-local metrics stay in workers.
module Shikigami.Inspection.Server (withServerInspection) where

import Kiroku.Metrics (KirokuMetrics)
import Kiroku.Store.Connection (ConnectionSettings, KirokuStore)
import Network.Wai (Middleware)
import Shikigami.Agent.Catalog (AgentCatalog)
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Authority.Adapter (AuthorityAdapter)
import Shikigami.Directory (DirectoryHandle)
import Shikigami.Flow.Pack (ObservationProvider, SiteReader, WatchdogReader)
import Shikigami.Inspection.Operations.Reference (newReferences)
import Shikigami.Inspection.Runtime (ServerInputs (..), defaultGraphHooks, withServerOperations)
import Shikigami.Inspection.Settings (InspectionSettings (..), OperationsSettings (..))
import Shikigami.Log qualified as Log
import Shikigami.Server.Command.Workers (workerProvider)

withServerInspection :: Middleware -> [AuthorityAdapter] -> AgentCatalog -> DirectoryHandle -> [ObservationProvider] -> [SiteReader] -> [WatchdogReader] -> AppConfig -> Log.Logger -> ConnectionSettings -> KirokuStore -> KirokuMetrics -> IO a -> IO a
withServerInspection monitor authorities catalog directory observations sites watchdogs config logger settings store metrics action = do
  references <- newReferences
  workers <- case config.inspection >>= (.operations) of
    Just options | options.mutations && options.reads -> workerProvider authorities directory catalog config settings
    _ -> pure Nothing
  withServerOperations ServerInputs {monitor, workers, catalog, directory, observations, sites, watchdogs, references} defaultGraphHooks config.inspection logger settings store metrics (const action)
