-- | @shikigami-agent-run@ composed with the machine pack, so a
-- local-operator run can place its workspace on an enrolled machine with
-- @--site machines:NAME@ (plan 122, Milestone 3).
module Main (main) where

import MachinePack (machinePack)
import Shikigami.Agent.Command (agentRunRoleInfoWith, runRole)

main :: IO ()
main = runRole (agentRunRoleInfoWith [machinePack])
