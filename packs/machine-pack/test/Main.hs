-- | The machine pack's own tests: the shared vocabulary, the wire protocol
-- and the pack value with its settings.
module Main (main) where

import MachinePack.PackSpec qualified as PackSpec
import MachinePack.ProtocolSpec qualified as ProtocolSpec
import MachinePack.TypesSpec qualified as TypesSpec
import Test.Tasty (defaultMain, testGroup)

main :: IO ()
main =
  defaultMain
    ( testGroup
        "machine-pack"
        [ TypesSpec.tests,
          ProtocolSpec.tests,
          PackSpec.tests
        ]
    )
