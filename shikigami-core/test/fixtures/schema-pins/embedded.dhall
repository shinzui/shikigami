-- Pinned to the commit this binary embeds.
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/94037686e69a2adc530361b6fdafb1a2336cec4c/Agent.dhall
        sha256:e41d0fa2bedd963fd1dcacf9dfffd5561310c3630fa4586786473ba93e27c42a

in  A.Agent::{
    , name = "schema-pinned"
    , description = "A declaration that imports shikigami-schema by URL"
    , behavior = A.Behavior.Skill { path = "skills/schema-pinned" }
    , trigger = A.Trigger.Manual
    }
