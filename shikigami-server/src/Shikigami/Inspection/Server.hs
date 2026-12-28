-- | Durable inspection in the server; consumer-local metrics stay in workers.
module Shikigami.Inspection.Server (withServerInspection) where

import Kiroku.Metrics (KirokuMetrics)
import Kiroku.Store.Connection (ConnectionSettings, KirokuStore)
import Shikigami.Agent.Catalog (AgentCatalog)
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Directory (DirectoryHandle)
import Shikigami.Flow.Pack (ObservationProvider, SiteReader, WatchdogReader)
import Shikigami.Inspection.Operations.Reference (newReferences)
import Shikigami.Inspection.Runtime (ServerInputs (..), defaultGraphHooks, withServerOperations)
import Shikigami.Log qualified as Log

withServerInspection :: AgentCatalog -> DirectoryHandle -> [ObservationProvider] -> [SiteReader] -> [WatchdogReader] -> AppConfig -> Log.Logger -> ConnectionSettings -> KirokuStore -> KirokuMetrics -> IO a -> IO a
withServerInspection catalog directory observations sites watchdogs config logger settings store metrics action = do
  references <- newReferences
  withServerOperations ServerInputs {catalog, directory, observations, sites, watchdogs, references} defaultGraphHooks config.inspection logger settings store metrics (const action)
