-- The declaration that runs agents/playbooks/gated-review.dhall (plan 154).
-- Its coding-agent step uses Claude Code with edit access, and its probes run
-- only the two git commands declared here. Grant the payload's repositories
-- with one answer, then run it:
--
--   shikigami local grants add agents/playbooks/gated-review-agent.dhall \
--     --placement separate-worktree --payload "$payload"
--   shikigami agent run --set trust.tier=local-operator --wait \
--     --agent agents/playbooks/gated-review-agent.dhall --workspace mori://shinzui/fsrs-hs \
--     --payload "$payload"
--
-- where payload={"repositories":["mori://shinzui/fsrs-hs","mori://shinzui/mina"],"branch":"HEAD"}
let A = ../../schema/Agent.dhall

in  A.Agent::{
    , name = "gated-review"
    , behavior =
        A.Behavior.Playbook
          { bundle = "gated-review.dhall"
          , provider = A.CodingAgentProvider.ClaudeCode
          , access = A.WorkspaceAccess.EditWorkspace
          , model = None Text
          , effort = None A.CodingAgentEffort
          }
    , identity = Some { principal = "principal_gated_review" }
    , tools =
      [ A.Tool.CliTool
          A.CliTool::{
          , name = "git"
          , executable = A.ExecutableRef.OnPath "git"
          , allow =
            [ A.pattern [ "status", "--porcelain" ] A.Trailing.NoTrailing
            , A.pattern
                [ "rev-parse", "--verify", "--quiet" ]
                A.Trailing.AnyTrailing
            ]
          }
      ]
    }
