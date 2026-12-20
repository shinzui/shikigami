module Main (main) where

import Shikigami.Agent.Command.FrontDoor (runFrontDoor, stockFrontDoor)

-- | @shikigami@: the front door over every plane.
main :: IO ()
main = runFrontDoor stockFrontDoor
