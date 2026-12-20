-- A declaration split into a fragment: fragments/tools.dhall imports
-- Agent.dhall at an older commit, with that commit's hash. The hash is
-- cleared in the fragment too, or an additive schema change would break it.
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/f6651118e681ce088dadcbebccdf70b8ceb9cbac/Agent.dhall
        sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce

in  A.Agent::{
    , name = "pinned-fragment"
    , behavior = A.Behavior.Skill { path = "skills/pinned" }
    , tools = ./fragments/tools.dhall
    }
