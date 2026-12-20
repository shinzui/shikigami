{-# LANGUAGE OverloadedStrings #-}

-- | The @shikigami-examples@ command: the kernel's planes composed with the
-- examples pack. @agent run@ and the administration plane take the pack; every
-- other plane is the stock one (docs/adr/0145).
module Main (main) where

import Data.Set qualified as Set
import Data.Text qualified as Text
import FlowPack.Examples (examplesPack)
import Shikigami.Agent.Command.FrontDoor (Distribution (..), distributionFrontDoor, runFrontDoor)
import Shikigami.App.Cli (mkProgramName)
import Shikigami.App.Cli.FrontDoor (mkCommandWord)
import Shikigami.Server.Command (packVerbNames, runAdminAs)
import System.Exit (die)

main :: IO ()
main = do
  name <- orDie (mkProgramName "shikigami-examples")
  verbs <- orDie (traverse (mkCommandWord . Text.pack) (packVerbNames examples))
  door <-
    orDie $
      distributionFrontDoor name "Run and operate declared agents with the examples pack" $
        Distribution
          { packs = examples,
            admin = \invoked arguments -> runAdminAs invoked examples arguments,
            packVerbs = Set.fromList verbs
          }
  runFrontDoor door
  where
    examples = [examplesPack]
    orDie = either (die . Text.unpack) pure
