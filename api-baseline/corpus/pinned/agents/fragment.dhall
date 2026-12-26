-- A declaration split into a fragment: fragments/tools.dhall imports
-- Agent.dhall at an older commit, with that commit's hash. The hash is
-- cleared in the fragment too, or an additive schema change would break it.
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/94037686e69a2adc530361b6fdafb1a2336cec4c/Agent.dhall
        sha256:e41d0fa2bedd963fd1dcacf9dfffd5561310c3630fa4586786473ba93e27c42a

in  A.Agent::{
    , name = "pinned-fragment"
    , behavior = A.Behavior.Skill { path = "skills/pinned" }
    , tools = ./fragments/tools.dhall
    }
