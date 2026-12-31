let A = ../../../schema/Agent.dhall

let D = ../../../packs/danwa-pack/dhall/Outputs.dhall
in  A.Agent::{
    , name = "heartbeat"
    , behavior =
        A.Behavior.ShikumiProgram
          { task = "noop-summary"
          , preferEnrichment = False
          , grounding = None Text
          }
    , trigger = A.Trigger.Schedule { cron = "* * * * *" }
    , outputs = [ D.danwaConversation { topic = "support" } ]
    }
