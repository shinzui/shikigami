{-# LANGUAGE TemplateHaskell #-}

-- | Shared native administrative authority.
module Shikigami.Inspection.Catalog (inspectionHooks, loadInspectionHooks) where

import Control.Monad (unless)
import Data.FileEmbed (embedFile, makeRelativeToProject)
import Data.Text qualified as Text
import Keiro.Ops (AppHooks (..), emptyAppHooks, loadServiceTopology, serviceTopologyBytes)
import Keiro.Ops.Embed (OpsAuditConfig (..))
import Keiro.Projection.Catalog.Operations (projectionCatalogOperations)
import Paths_shikigami_core (getDataFileName)
import Shikigami.Inspection.Aggregates (aggregateCatalog, topologyAggregateCatalog)
import Shikigami.RunEvidence.Catalog qualified as Evidence

inspectionHooks :: AppHooks
inspectionHooks =
  emptyAppHooks
    { replayAudit = Just (OpsAuditConfig Evidence.auditTargets),
      projectionCatalog = Just (projectionCatalogOperations Evidence.validatedProjectionCatalog),
      aggregates = Just aggregateCatalog
    }

-- The installed bytes must belong to this build, and every generated selector
-- must have a reviewed display before the browser listener can open.
loadInspectionHooks :: IO AppHooks
loadInspectionHooks = do
  path <- getDataFileName "shikigami.topology.json"
  document <- loadServiceTopology path >>= either (fail . ("Shikigami inspection topology: " <>) . Text.unpack) pure
  unless (serviceTopologyBytes document == $(makeRelativeToProject "data/shikigami.topology.json" >>= embedFile)) $
    fail "Shikigami inspection topology differs from the installed build"
  catalog <- either (fail . Text.unpack) pure topologyAggregateCatalog
  pure inspectionHooks {aggregates = Just catalog, serviceTopology = Just document}
