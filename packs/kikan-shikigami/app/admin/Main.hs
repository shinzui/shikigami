-- | The @kikan-shikigami@ command: the kernel's planes composed with the
-- distribution's packs. @agent run@ takes the packs; the administration plane
-- takes them and the Kikan service stubs, which are administration verbs only.
-- Every other plane is the stock one (docs/adr/0145).
module Main (main) where

import Data.Set qualified as Set
import Data.Text qualified as Text
import Kikan.Shikigami.Stub (stubsPack)
import Packs (packs)
import Shikigami.Agent.Command.FrontDoor (Distribution (..), distributionFrontDoor, runFrontDoor)
import Shikigami.App.Cli (mkProgramName)
import Shikigami.App.Cli.FrontDoor (mkCommandWord)
import Shikigami.Server.Command (packVerbNames, runAdminAs)
import System.Exit (die)

main :: IO ()
main = do
  name <- orDie (mkProgramName "kikan-shikigami")
  verbs <- orDie (traverse (mkCommandWord . Text.pack) (packVerbNames adminPacks))
  door <-
    orDie $
      distributionFrontDoor name "Run and operate declared agents with the Kikan services" $
        Distribution
          { packs,
            admin = \invoked arguments -> runAdminAs invoked adminPacks arguments,
            packVerbs = Set.fromList verbs
          }
  runFrontDoor door
  where
    adminPacks = packs <> [stubsPack]
    orDie = either (die . Text.unpack) pure
