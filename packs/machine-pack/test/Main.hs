-- | The machine pack's own tests: the shared vocabulary, the wire protocol,
-- the pack value with its settings, and the registry and its admin verb on
-- PostgreSQL.
module Main (main) where

import MachinePack.AdminSpec qualified as AdminSpec
import MachinePack.AdmissionSpec qualified as AdmissionSpec
import MachinePack.CommandStoreSpec qualified as CommandStoreSpec
import MachinePack.ContainedSpec qualified as ContainedSpec
import MachinePack.HandlerSpec qualified as HandlerSpec
import MachinePack.HostSpec qualified as HostSpec
import MachinePack.LedgerSpec qualified as LedgerSpec
import MachinePack.MetricsSpec qualified as MetricsSpec
import MachinePack.PackSpec qualified as PackSpec
import MachinePack.PolicySpec qualified as PolicySpec
import MachinePack.ProtocolSpec qualified as ProtocolSpec
import MachinePack.RelaySpec qualified as RelaySpec
import MachinePack.StoreSpec qualified as StoreSpec
import MachinePack.TypesSpec qualified as TypesSpec
import Shikigami.Migrations.TestSupport (withShikigamiMigratedSuite)
import Test.Tasty (defaultMain, testGroup)

main :: IO ()
main =
  withShikigamiMigratedSuite \databaseFixture ->
    defaultMain
      ( testGroup
          "machine-pack"
          [ TypesSpec.tests,
            ProtocolSpec.tests,
            PackSpec.tests,
            MetricsSpec.tests,
            PolicySpec.tests,
            AdmissionSpec.tests,
            LedgerSpec.tests,
            HandlerSpec.tests,
            HostSpec.tests,
            ContainedSpec.tests,
            StoreSpec.tests databaseFixture,
            CommandStoreSpec.tests databaseFixture,
            RelaySpec.tests databaseFixture,
            AdminSpec.tests databaseFixture
          ]
      )
