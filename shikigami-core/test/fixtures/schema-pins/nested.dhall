-- Its fragment pins an older commit (the nested-hash case).
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/f6651118e681ce088dadcbebccdf70b8ceb9cbac/Agent.dhall
        sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce

in  A.Agent::{
    , name = "schema-pinned"
    , description = "A declaration that imports shikigami-schema by URL"
    , behavior = ./fragments/behavior.dhall
    , trigger = A.Trigger.Manual
    }
