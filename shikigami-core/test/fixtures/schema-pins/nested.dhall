-- Its fragment pins an older commit (the nested-hash case).
let A =
      https://raw.githubusercontent.com/shinzui/shikigami-schema/0e69a1b17bfaba966565b4d9441512193fc1033a/Agent.dhall
        sha256:7aaf41775e4a020e1a0b61f8da9fd87adcd52eeea904c5f1d33756492866b7ce

in  A.Agent::{
    , name = "schema-pinned"
    , description = "A declaration that imports shikigami-schema by URL"
    , behavior = ./fragments/behavior.dhall
    , trigger = A.Trigger.Manual
    }
