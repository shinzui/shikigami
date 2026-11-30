let S = ../../../schema/Agent.dhall

in  S.Agent::{
    , name = "repository-review"
    , description = "Cite three committed files at the run's pinned repository revision."
    , trigger = S.Trigger.Schedule { cron = "0 9 * * 1" }
    , behavior = S.Behavior.Flow { name = "repository-review" }
    , identity = Some { principal = "agent_repository_review" }
    , repositoryEvidence = Some "review"
    }
