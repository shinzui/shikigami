module Main (main) where

import Data.ByteString.Lazy qualified as Lazy
import Shikigami.Inspection.Operations (renderContract)

main :: IO ()
main = Lazy.putStr renderContract
