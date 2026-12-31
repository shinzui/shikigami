-- Answers a mention in a Danwa thread. The built-in noop-summary task calls
-- no model, so this agent needs no provider key. A mention is answered in its
-- own thread; a run started by hand opens a thread on the topic below.
let A = ../../../schema/Agent.dhall

let D = ../../danwa-pack/dhall/Outputs.dhall

in  A.Agent::{
    , name = "greeter"
    , trigger = A.Trigger.Event { eventType = "danwa.message-addressed-to-agent" }
    , behavior =
        A.Behavior.ShikumiProgram
          { task = "noop-summary"
          , preferEnrichment = False
          , grounding = None Text
          }
    , outputs = [ D.danwaConversation { topic = "greetings" } ]
    }
