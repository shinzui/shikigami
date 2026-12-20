module Main (main) where

import Shikigami.Server.Command (runAdmin)

-- | @shikigami-admin@: the administrative, validation, enqueue, and test-stub commands.
main :: IO ()
main = runAdmin
