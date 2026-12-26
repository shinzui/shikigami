-- A declaration outside the repository, as `shikigami-local schema pin`
-- prints the import: shikigami-schema at the commit the binary embeds
-- (plan 147). The baseline loads it with the network refused.
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/94037686e69a2adc530361b6fdafb1a2336cec4c/Agent.dhall
        sha256:e41d0fa2bedd963fd1dcacf9dfffd5561310c3630fa4586786473ba93e27c42a

in  A.Agent::{
    , name = "pinned-embedded"
    , description = "Imports Agent.dhall at the embedded commit"
    , behavior = A.Behavior.Skill { path = "skills/pinned" }
    , identity = Some { principal = "principal_pinned" }
    }
