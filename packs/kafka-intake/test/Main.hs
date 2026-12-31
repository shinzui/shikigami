module Main (main) where

import KafkaIntake.RoleSpec qualified as RoleSpec
import Test.Tasty (defaultMain)

main :: IO ()
main = defaultMain RoleSpec.tests
