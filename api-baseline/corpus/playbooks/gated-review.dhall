-- Review two repositories in turn and ask the operator only when a check fails
-- (plan 154). For each repository in the run's payload, a coding agent makes
-- one sentence of README.md clearer; two probes then look at the worktree, and
-- a gate decides from their results and from the agent's committed change.
--
--   payload: { "repositories": ["mori://shinzui/fsrs-hs", "mori://shinzui/mina"], "branch": "HEAD" }
--
-- `branch` names a Git revision that must exist in each repository. Name one
-- that does not to see the gate ask.
let P = ../../../schema/Playbook.dhall

in  { main = "gated-review"
    , playbooks =
      [ { name = "gated-review"
        , steps =
          [ P.Step.ForEach
              { id = "each-repository"
              , items = P.Items.FromPayload "repositories"
              , item = "repository"
              , playbook = "review-one"
              }
          ]
        }
      , { name = "review-one"
        , steps =
          [ P.Step.CodingAgent
              { id = "improve"
              , prompt =
                  "This worktree is {{repository}}. Find one sentence of README.md that is unclear and make it clearer without changing what it says. Change no other file and do not build anything."
              , workspace = "{{repository}}"
              , deadlineMinutes = 20
              , skills = [] : List Text
              }
          , P.Step.ProbeIn
              { id = "tree-after"
              , tool = "git"
              , args = [ "status", "--porcelain" ]
              , deadlineMinutes = 1
              , workspace = "{{repository}}"
              }
          , P.Step.ProbeIn
              { id = "branch"
              , tool = "git"
              , args = [ "rev-parse", "--verify", "--quiet", "{{run.branch}}" ]
              , deadlineMinutes = 1
              , workspace = "{{repository}}"
              }
          , P.gate
              "review"
              "Continue after reviewing the change in {{repository}}?"
              [ { label = "improve changed only README.md"
                , step = "improve"
                , expect = P.Expectation.ChangesWithin [ "README.md" ]
                }
              , { label = "tree is clean"
                , step = "tree-after"
                , expect = P.Expectation.StdoutEmpty
                }
              , { label = "branch exists"
                , step = "branch"
                , expect = P.Expectation.ExitZero
                }
              ]
          ]
        }
      ]
    }
    : P.Bundle
