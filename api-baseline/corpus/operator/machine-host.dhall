-- An approvals file a machine operator writes for a shikigami-machine daemon
-- (docs/user/local-operator.md, "Serving a machine"; ADR 0136): one
-- repository, one agent, and a machine section that hosts no process tools.
let L = ../../../schema/LocalOperator.dhall

in  L.Approvals::{
    , repositories = [ L.Repository::{ identity = "mori://shinzui/fsrs-hs" } ]
    , agents =
      [ L.AgentApproval::{
        , agent = "local-maintainer"
        , repository = "mori://shinzui/fsrs-hs"
        , capabilities = [ "workspace.read", "workspace.edit", "workspace.git" ]
        }
      ]
    , machine = Some L.Machine::{ containment = L.Containment.NoProcessTools }
    }
