-- | The @shikigami@ admin command composed with the machine pack.
module Main (main) where

import MachinePack (machinePack)
import Shikigami.Server.Command (runAdminWith)

main :: IO ()
main = runAdminWith [machinePack]
