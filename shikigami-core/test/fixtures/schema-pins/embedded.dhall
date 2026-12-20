-- Pinned to the commit this binary embeds.
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/f6651118e681ce088dadcbebccdf70b8ceb9cbac/Agent.dhall
        sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce

in  A.Agent::{
    , name = "schema-pinned"
    , description = "A declaration that imports shikigami-schema by URL"
    , behavior = A.Behavior.Skill { path = "skills/schema-pinned" }
    , trigger = A.Trigger.Manual
    }
