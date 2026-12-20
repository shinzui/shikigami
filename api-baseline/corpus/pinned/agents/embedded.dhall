-- A declaration outside the repository, as `shikigami-local schema pin`
-- prints the import: shikigami-schema at the commit the binary embeds
-- (plan 147). The baseline loads it with the network refused.
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/f6651118e681ce088dadcbebccdf70b8ceb9cbac/Agent.dhall
        sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce

in  A.Agent::{
    , name = "pinned-embedded"
    , description = "Imports Agent.dhall at the embedded commit"
    , behavior = A.Behavior.Skill { path = "skills/pinned" }
    , identity = Some { principal = "principal_pinned" }
    }
