-- Plans a piece of work in a Danwa thread, and asks researcher for facts.
-- Load it with its peer and set sinks.danwa.peers (docs/user/danwa-agents.md).
let A = ../../../../schema/Agent.dhall

let D = ../../../danwa-pack/dhall/Outputs.dhall

in  A.Agent::{
    , name = "planner"
    , trigger = A.Trigger.Event { eventType = "danwa.message-addressed-to-agent" }
    , behavior =
        A.Behavior.Skill
          { path = "packs/danwa-distribution/agents/peers/skills/planner" }
    , outputs = [ D.danwaConversation { topic = "release planning" } ]
    }
