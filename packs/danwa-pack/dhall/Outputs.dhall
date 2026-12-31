-- The Danwa output: a typed helper that renders the JSON configuration of the
-- danwa.conversation kind. The Danwa pack owns it with the adapter. A
-- declaration that uses it loads only where a composition includes the pack.
--
--   let D = ../../danwa-pack/dhall/Outputs.dhall
--   in  A.Agent::{ ..., outputs = [ D.danwaConversation { topic = "support" } ] }
let A = ../../../schema/Agent.dhall

-- A post into a fresh Danwa thread whose opening line is the topic. Text/show
-- escapes exactly what JSON needs.
let danwaConversation =
      \(o : { topic : Text }) ->
        { kind = "danwa.conversation"
        , config = "{\"topic\":" ++ Text/show o.topic ++ "}"
        }
        : A.Output

in  { danwaConversation }
