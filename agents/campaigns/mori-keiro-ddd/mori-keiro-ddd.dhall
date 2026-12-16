-- The mori keiro and DDD adoption campaign (kikan plan 58). Grant it in place
-- on each repository, then:
--
--   shikigami-agent-run --set trust.tier=local-operator \
--     --agent agents/campaigns/mori-keiro-ddd/mori-keiro-ddd.dhall \
--     --workspace mori://shinzui/meibo \
--     --payload '{"repos":["shinzui/meibo"],"focus":"bootstrap"}'
let A = ../../../schema/Agent.dhall

in  A.Agent::{
    , name = "mori-keiro-ddd"
    , identity = Some { principal = "principal_mori_keiro_ddd" }
    , behavior =
        A.Behavior.Playbook
          { bundle = "playbook.dhall"
          , provider = A.CodingAgentProvider.ClaudeCode
          , access = A.WorkspaceAccess.EditWorkspace
          , model = Some "claude-opus-5-5"
          , effort = Some A.CodingAgentEffort.EffortHigh
          }
    , tools = ./tools.dhall
    }
