let A = ../../../../schema/Agent.dhall

in  A.Agent::{
    , name = "invalid-validated-commit"
    , validatedCommit = Some [ "validate", "validate" ]
    , trigger = A.Trigger.Event { eventType = "test.duplicate" }
    , behavior = A.Behavior.Skill { path = "agents/skills/triage-note" }
    , capabilityOverlays = [ "workspace.exec", "workspace.git" ]
    }
