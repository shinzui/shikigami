{-# LANGUAGE OverloadedStrings #-}

-- | @shikigami-danwa-consume-events@: queues a run for each mention Danwa
-- publishes.
module Main (main) where

import KafkaIntake.Role (ConsumerName (..), consumeEventsRoleInfo)
import Packs (packs)
import Shikigami.Workers.Command (runRole)
import Shikigami.Workers.Shutdown (withGracefulShutdown)

main :: IO ()
main = withGracefulShutdown (runRole (consumeEventsRoleInfo name packs))
  where
    name = ConsumerName {binary = "shikigami-danwa-consume-events", telemetryService = "shikigami-danwa.consume-events"}
