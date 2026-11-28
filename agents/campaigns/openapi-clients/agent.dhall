let A = ../../../schema/Agent.dhall

in  A.Agent::{
    , name = "openapi-client-campaign"
    , identity = Some { principal = "principal_openapi_client_campaign" }
    , behavior = A.Behavior.Flow { name = "run-declared-tool" }
    , tools =
      [ A.Tool.CliTool
          A.CliTool::{
          , name = "openapi-client-campaign"
          , executable = A.ExecutableRef.OnPath "openapi-client-campaign"
          , allow = [ A.pattern [ "apply" ] (A.Trailing.AtMostTrailing 1) ]
          , operationClass = A.OperationClass.IrreversibleEmission
          }
      ]
    }
