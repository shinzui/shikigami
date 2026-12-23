module Main (main) where

import Shikigami.Agent.ArtifactsSpec qualified as ArtifactsSpec
import Shikigami.Agent.CampaignSpec qualified as CampaignSpec
import Shikigami.Agent.Capability.OneOffSpec qualified as OneOffSpec
import Shikigami.Agent.Capability.WorkspaceSpec qualified as WorkspaceSpec
import Shikigami.Agent.CommandSpec qualified as CommandSpec
import Shikigami.Agent.CompletersSpec qualified as CompletersSpec
import Shikigami.Agent.FrontDoorSpec qualified as FrontDoorSpec
import Shikigami.Agent.LaunchSpec qualified as LaunchSpec
import Shikigami.Agent.LocalSiteSpec qualified as LocalSiteSpec
import Shikigami.Agent.ParkingSpec qualified as ParkingSpec
import Shikigami.Agent.RoutineSpec qualified as RoutineSpec
import Test.Tasty (defaultMain, testGroup)

main :: IO ()
main = defaultMain (testGroup "shikigami-agent" [ArtifactsSpec.tests, ParkingSpec.tests, CampaignSpec.tests, FrontDoorSpec.tests, CompletersSpec.tests, LaunchSpec.tests, CommandSpec.tests, WorkspaceSpec.tests, OneOffSpec.tests, RoutineSpec.tests, LocalSiteSpec.tests])
