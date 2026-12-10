let AgentPlans =
      https://raw.githubusercontent.com/shinzui/mori-schema/3522f4a51181d73c9c90fc27a7c0838bd29ae95f/extensions/agent-plans/package.dhall
        sha256:0b567808087da1924fb121df044c9432f676bb81305d5373809e3182d054943b

in  AgentPlans.AgentPlansCatalog::{
    , plans =
      [ AgentPlans.ExposedPlan::{
        , kind = AgentPlans.PlanKind.ExecPlan
        , file =
            "docs/plans/8-conversational-agent-loop-bound-to-danwa.md"
        , status = AgentPlans.PlanStatus.InProgress
        , summary = Some
            "The Danwa channel supplies the agent integration. The owner plan retains open verification steps."
        }
      ]
    }
