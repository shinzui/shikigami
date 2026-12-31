{-# LANGUAGE OverloadedStrings #-}

-- | The @shikigami-danwa@ command: the kernel's planes composed with the
-- Danwa pack (docs/adr/0145).
module Main (main) where

import Data.Set qualified as Set
import Data.Text qualified as Text
import Packs (packs)
import Shikigami.Agent.Command.FrontDoor (Distribution (..), distributionFrontDoor, runFrontDoor)
import Shikigami.App.Cli (mkProgramName)
import Shikigami.App.Cli.FrontDoor (mkCommandWord)
import Shikigami.Server.Command (packVerbNames, runAdminAs)
import System.Exit (die)

main :: IO ()
main = do
  name <- orDie (mkProgramName "shikigami-danwa")
  verbs <- orDie (traverse (mkCommandWord . Text.pack) (packVerbNames packs))
  door <-
    orDie $
      distributionFrontDoor name "Run and operate declared agents in Danwa threads" $
        Distribution
          { packs,
            admin = \invoked arguments -> runAdminAs invoked packs arguments,
            packVerbs = Set.fromList verbs
          }
  runFrontDoor door
  where
    orDie = either (die . Text.unpack) pure
