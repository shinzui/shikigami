-- The baseline: the same declaration with a relative import.
let A = ../../../../schema/Agent.dhall

in  A.Agent::{
    , name = "schema-pinned"
    , description = "A declaration that imports shikigami-schema by URL"
    , behavior = A.Behavior.Skill { path = "skills/schema-pinned" }
    , trigger = A.Trigger.Manual
    }
