-- | Compile a consumer using exactly the record shape from api-baseline-v1.
-- Adding a strict field to that constructor is a source break even when the
-- exported names only grow. Keep this literal independent of current packs.
module ApiBaseline.Check.FlowPackV1 (v1PackFindings) where

import ApiBaseline.Types (Finding (..), Severity (..))
import Shikigami.Flow.Sdk (FlowPack (..), flowPackNameText, noTriggerHooks, parseFlowPackName)

v1PackFindings :: [Finding]
v1PackFindings = case parseFlowPackName "v1-consumer" of
  Left _ -> [Finding Breaking "the v1 example pack name was refused"]
  Right name ->
    let pack =
          FlowPack
            { name,
              flows = [],
              decisionPrograms = [],
              retainedCodecs = [],
              tasks = [],
              settings = [],
              triggers = noTriggerHooks,
              adminVerbs = [],
              gauges = [],
              authorities = [],
              outputs = [],
              approvalChannels = [],
              trackerProviders = [],
              conversationChannels = []
            }
     in [ Finding Breaking "the v1 pack must retain its identity and register no extra services"
        | flowPackNameText pack.name /= "v1-consumer" || not (null pack.workspaceSites && null pack.directorySources)
        ]
