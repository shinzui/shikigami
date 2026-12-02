-- | @shikigami-machine@: the machine daemon (plan 119). It enrolls this
-- machine and holds its session; it holds no central credential.
module Main (main) where

import MachinePack (machinePack)
import MachinePack.Daemon (machineDaemonRoleInfo)
import Shikigami.App.Role (runRole)

main :: IO ()
main = runRole (machineDaemonRoleInfo [machinePack])
