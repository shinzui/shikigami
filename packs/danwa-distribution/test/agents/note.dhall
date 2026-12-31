-- A skill with no output of its own, for the worker's tests.
let A = ../../../../schema/Agent.dhall

in  A.Agent::{
    , name = "note"
    , trigger = A.Trigger.Event { eventType = "test.note" }
    , behavior =
        A.Behavior.Skill
          { path = "packs/danwa-distribution/test/agents/skills/note" }
    }
