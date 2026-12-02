-- | @shikigami-machine-gateway@: holds the sessions of enrolled machines over
-- TLS (plan 119). Stopped by SIGTERM, it closes every open session first.
module Main (main) where

import MachinePack (machinePack)
import MachinePack.Gateway (machineGatewayRoleInfo)
import MachinePack.Relay (relayExtension)
import Shikigami.App.Role (runRole)
import Shikigami.Workers.Shutdown (withGracefulShutdown)

main :: IO ()
main = withGracefulShutdown (runRole (machineGatewayRoleInfo relayExtension [machinePack]))
