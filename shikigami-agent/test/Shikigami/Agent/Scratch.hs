-- | A temporary directory of one test case's own.
module Shikigami.Agent.Scratch (withScratch) where

import Control.Exception (bracket)
import System.Directory (getTemporaryDirectory, removeDirectoryRecursive)
import System.FilePath ((</>))
import System.Posix.Temp (mkdtemp)

withScratch :: (FilePath -> IO a) -> IO a
withScratch = bracket (getTemporaryDirectory >>= \temporary -> mkdtemp (temporary </> "shikigami-agent-spec-")) removeDirectoryRecursive
