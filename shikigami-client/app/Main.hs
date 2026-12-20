module Main (main) where

import Control.Monad (join)
import Options.Applicative (defaultPrefs)
import Shikigami.Client.Command (clientInfo)
import Shikigami.Client.Invocation (execParserNamed, invokedProgramName)
import System.Environment (getArgs)

-- | @shikigami-client@ (or @shikigami api@): call a running shikigami server
-- through the typed client.
main :: IO ()
main = do
  name <- invokedProgramName "shikigami-client"
  arguments <- getArgs
  join (execParserNamed name defaultPrefs (clientInfo name) arguments)
