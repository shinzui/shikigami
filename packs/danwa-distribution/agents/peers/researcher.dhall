-- Answers questions of fact in a Danwa thread, and asks planner about the plan.
-- Load it with its peer and set sinks.danwa.peers (docs/user/danwa-agents.md).
let A = ../../../../schema/Agent.dhall

let D = ../../../danwa-pack/dhall/Outputs.dhall

in  A.Agent::{
    , name = "researcher"
    , trigger = A.Trigger.Event { eventType = "danwa.message-addressed-to-agent" }
    , behavior =
        A.Behavior.Skill
          { path = "packs/danwa-distribution/agents/peers/skills/researcher" }
    , outputs = [ D.danwaConversation { topic = "release planning" } ]
    }
