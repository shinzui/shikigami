-- | The one pack list every executable of this distribution composes.
module Packs (packs) where

import DanwaPack (standaloneDanwaPack)
import Shikigami.Flow.Sdk (FlowPack)

packs :: [FlowPack]
packs = [standaloneDanwaPack]
