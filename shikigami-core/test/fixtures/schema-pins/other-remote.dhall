-- Imports a remote file that is not shikigami-schema.
let A = ../../../../schema/Agent.dhall

let extra = https://example.invalid/description.dhall

in  A.Agent::{
    , name = "schema-pinned"
    , description = extra
    , behavior = A.Behavior.Skill { path = "skills/schema-pinned" }
    }
