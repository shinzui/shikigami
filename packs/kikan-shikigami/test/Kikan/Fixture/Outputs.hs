-- | The output registry the distribution composes: the Kikan binding's
-- adapters and the Danwa pack's, with no default output.
module Kikan.Fixture.Outputs (distributionOutputs) where

import DanwaPack.Fixture.Dispatch (testDanwaService)
import DanwaPack.Output (danwaConversationAdapter)
import DanwaPack.Settings (DanwaConfig)
import Data.Text qualified as Text
import Kikan.Shikigami.Binding.Output (KikanServices, kikanOutputAdapters)
import Shikigami.Output (DefaultOutput (NoDefaultOutput), OutputRegistry, mkOutputRegistry)

distributionOutputs :: KikanServices -> DanwaConfig -> IO OutputRegistry
distributionOutputs services danwa = do
  service <- testDanwaService danwa
  either (fail . Text.unpack) pure (mkOutputRegistry (danwaConversationAdapter service : kikanOutputAdapters services) NoDefaultOutput)
